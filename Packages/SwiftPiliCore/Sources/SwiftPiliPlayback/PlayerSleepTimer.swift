import Foundation
import MediaPlayer
import Observation
import UIKit

public enum PlayerSleepTimerOption: Equatable, Hashable, Identifiable, Sendable {
	case off
	case endOfVideo
	case minutes(Int)

	public static let minutePresets: [Int] = [15, 30, 60]

	public var id: String {
		switch self {
		case .off: "off"
		case .endOfVideo: "endOfVideo"
		case .minutes(let minutes): "minutes-\(minutes)"
		}
	}

	public static func options(allowsEndOfVideo: Bool) -> [PlayerSleepTimerOption] {
		var result: [PlayerSleepTimerOption] = [.off]
		if allowsEndOfVideo {
			result.append(.endOfVideo)
		}
		result.append(contentsOf: minutePresets.map(Self.minutes))
		return result
	}

	public var label: String {
		switch self {
		case .off:
			return String(localized: "Off")
		case .endOfVideo:
			return String(localized: "End of Current Video")
		case .minutes(15):
			return String(localized: "15 Minutes")
		case .minutes(30):
			return String(localized: "30 Minutes")
		case .minutes(60):
			return String(localized: "60 Minutes")
		case .minutes(let minutes):
			return String(format: String(localized: "%lld Minutes"), Int64(minutes))
		}
	}
}

public enum PlayerSleepTimerExpiryReason: Equatable, Sendable {
	case countdown
	case endOfVideo
}

public enum PlayerSleepTimerPolicy {
	public static func shouldCloseSessionOnExpiry(
		hasActiveMiniPlayer: Bool,
		applicationState: UIApplication.State,
		isPiPActive: Bool
	) -> Bool {
		hasActiveMiniPlayer || applicationState != .active || isPiPActive
	}

	public static func formattedRemainingTime(seconds: Int) -> String {
		let clamped = max(0, seconds)
		let minutes = clamped / 60
		let secs = clamped % 60
		return String(format: "%02d:%02d", minutes, secs)
	}
}

@MainActor
@Observable
public final class PlayerSleepTimer {
	public private(set) var option: PlayerSleepTimerOption = .off
	public private(set) var remainingSeconds: Int?

	@ObservationIgnored private var deadline: ContinuousClock.Instant?
	@ObservationIgnored private var countdownTask: Task<Void, Never>?
	@ObservationIgnored private var timerGeneration: UInt64 = 0

	public init() {}

	public var isActive: Bool { option != .off }

	public var menuBadge: String? {
		switch option {
		case .off:
			return nil
		case .endOfVideo:
			return String(localized: "End of Video")
		case .minutes:
			guard let remainingSeconds else { return nil }
			return PlayerSleepTimerPolicy.formattedRemainingTime(seconds: remainingSeconds)
		}
	}

	public static func shouldCloseSessionOnExpiry(
		hasActiveMiniPlayer: Bool,
		applicationState: UIApplication.State,
		isPiPActive: Bool
	) -> Bool {
		PlayerSleepTimerPolicy.shouldCloseSessionOnExpiry(
			hasActiveMiniPlayer: hasActiveMiniPlayer,
			applicationState: applicationState,
			isPiPActive: isPiPActive
		)
	}

	public func select(
		_ newOption: PlayerSleepTimerOption,
		allowsEndOfVideo: Bool = true,
		now: ContinuousClock.Instant = .now,
		onCountdownExpired: @escaping @MainActor () -> Void
	) {
		let resolvedOption: PlayerSleepTimerOption =
			(!allowsEndOfVideo && newOption == .endOfVideo) ? .off : newOption
		timerGeneration &+= 1
		let generation = timerGeneration
		countdownTask?.cancel()
		countdownTask = nil
		deadline = nil
		option = resolvedOption

		switch resolvedOption {
		case .off, .endOfVideo:
			remainingSeconds = nil
		case .minutes(let minutes):
			let totalSeconds = max(1, minutes * 60)
			remainingSeconds = totalSeconds
			deadline = now.advanced(by: .seconds(totalSeconds))
			countdownTask = Task { @MainActor [weak self] in
				while !Task.isCancelled {
					guard let self, self.timerGeneration == generation, let deadline = self.deadline else {
						return
					}
					let remaining = Self.ceilSeconds(ContinuousClock.Instant.now.duration(to: deadline))
					let sleepSeconds: Int
					if UIApplication.shared.applicationState != .active {
						sleepSeconds = max(1, min(remaining, 30))
					} else {
						sleepSeconds = 1
					}
					try? await Task.sleep(for: .seconds(sleepSeconds))
					guard !Task.isCancelled, self.timerGeneration == generation else {
						return
					}
					if self.reconcile(now: .now, onCountdownExpired: onCountdownExpired) {
						return
					}
				}
			}
		}
	}

	@discardableResult
	public func reconcile(
		now: ContinuousClock.Instant = .now,
		onCountdownExpired: @escaping @MainActor () -> Void
	) -> Bool {
		guard case .minutes = option, let deadline else { return false }
		let remaining = Self.ceilSeconds(now.duration(to: deadline))
		if remaining <= 0 {
			cancel()
			onCountdownExpired()
			return true
		}
		if remainingSeconds != remaining {
			remainingSeconds = remaining
		}
		return false
	}

	public func cancel() {
		timerGeneration &+= 1
		countdownTask?.cancel()
		countdownTask = nil
		deadline = nil
		if option != .off {
			option = .off
		}
		if remainingSeconds != nil {
			remainingSeconds = nil
		}
	}

	public func clearEndOfVideoIfUnsupported() {
		if option == .endOfVideo {
			cancel()
		}
	}

	@discardableResult
	public func consumeEndOfVideoIfArmed() -> Bool {
		guard option == .endOfVideo else { return false }
		cancel()
		return true
	}

	public static func ceilSeconds(_ duration: Duration) -> Int {
		let (seconds, attoseconds) = duration.components
		if seconds < 0 || (seconds == 0 && attoseconds <= 0) {
			return 0
		}
		let extra: Int64 = attoseconds > 0 ? 1 : 0
		return Int(clamping: seconds + extra)
	}
}

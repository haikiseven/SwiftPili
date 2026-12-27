import AVFoundation
import SwiftPiliFoundation

@MainActor
public enum PlayerAudioSessionActivation {
	public static func configure() throws {
		try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
	}

	public static func activate() throws {
		try AVAudioSession.sharedInstance().setActive(true)
	}

	public static func configureAndActivate() throws {
		try configure()
		try activate()
	}
}

public enum PlayerAudioSessionEvent: Equatable, Sendable {
	case interruptionBegan
	case interruptionEnded(shouldResume: Bool)
	case oldDeviceUnavailable
	case mediaServicesReset

	public static func interruption(type: UInt?, options: UInt?) -> Self? {
		guard let type, let value = AVAudioSession.InterruptionType(rawValue: type) else { return nil }
		switch value {
		case .began: return .interruptionBegan
		case .ended:
			return .interruptionEnded(shouldResume: AVAudioSession.InterruptionOptions(
				rawValue: options ?? 0
			).contains(.shouldResume))
		@unknown default: return nil
		}
	}

	public static func route(reason: UInt?) -> Self? {
		guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return nil }
		return .oldDeviceUnavailable
	}
}

public struct PlayerAudioSessionPolicy {
	public struct InterruptionResumeContext {
		public let systemPausedIntent: Bool
		public let terminal: Bool
		public let pendingMediaReset: Bool
		public let applicationActive: Bool
		public let allowsBackgroundPlayback: Bool

		public init(
			systemPausedIntent: Bool,
			terminal: Bool,
			pendingMediaReset: Bool,
			applicationActive: Bool,
			allowsBackgroundPlayback: Bool
		) {
			self.systemPausedIntent = systemPausedIntent
			self.terminal = terminal
			self.pendingMediaReset = pendingMediaReset
			self.applicationActive = applicationActive
			self.allowsBackgroundPlayback = allowsBackgroundPlayback
		}

		public var eligible: Bool {
			systemPausedIntent && !terminal && !pendingMediaReset
				&& (applicationActive || allowsBackgroundPlayback)
		}
	}

	public private(set) var interrupted = false
	public private(set) var needsActivation = false
	public private(set) var requiresUserPlay = false

	public init() {}

	public var suppressesPlayback: Bool { interrupted || needsActivation || requiresUserPlay }

	public mutating func beginInterruption() {
		interrupted = true
		needsActivation = true
	}

	public mutating func requireActivation() {
		needsActivation = true
	}

	public mutating func requireUserPlay() {
		requiresUserPlay = true
	}

	public mutating func reset() {
		interrupted = false
		needsActivation = true
		requiresUserPlay = true
	}

	public mutating func endInterruption(
		shouldResume: Bool,
		context: InterruptionResumeContext,
		activate: () throws -> Void
	) -> Bool {
		guard interrupted else { return false }
		interrupted = false
		if !shouldResume { requiresUserPlay = true }
		guard shouldResume, context.eligible, !requiresUserPlay else { return false }
		return authorizePlayback(activate: activate)
	}

	public mutating func authorizePlayback(activate: () throws -> Void) -> Bool {
		if needsActivation {
			do { try activate() } catch { return false }
		}
		interrupted = false
		needsActivation = false
		requiresUserPlay = false
		return true
	}
}

public struct PlayerMediaResetRecovery<Source> {
	public struct LoadCompletion: Sendable {
		public let generation: Int
		public let owner: PlayerOwnerLease?
		public let resetID: UUID?

		public init(generation: Int, owner: PlayerOwnerLease?, resetID: UUID?) {
			self.generation = generation
			self.owner = owner
			self.resetID = resetID
		}
	}

	public struct Request {
		public let id: UUID
		public let owner: PlayerOwnerLease
		public let source: Source
		public var opening = false
		public var loadGeneration: Int?

		public init(
			id: UUID,
			owner: PlayerOwnerLease,
			source: Source,
			opening: Bool = false,
			loadGeneration: Int? = nil
		) {
			self.id = id
			self.owner = owner
			self.source = source
			self.opening = opening
			self.loadGeneration = loadGeneration
		}
	}

	public private(set) var request: Request?

	public init() {}

	public mutating func admit(owner: PlayerOwnerLease, source: Source) {
		request = Request(id: UUID(), owner: owner, source: source)
	}

	public mutating func begin(owner: PlayerOwnerLease?) -> Request? {
		guard var current = request, current.owner == owner, !current.opening else { return nil }
		current.opening = true
		request = current
		return current
	}

	public func accepts(_ id: UUID, owner: PlayerOwnerLease?) -> Bool {
		request?.id == id && request?.owner == owner
	}

	public mutating func bind(_ id: UUID, loadGeneration: Int) {
		guard request?.id == id else { return }
		request?.loadGeneration = loadGeneration
	}

	public func allowsLoadCompletion(
		_ completion: LoadCompletion,
		currentGeneration: Int,
		currentOwner: PlayerOwnerLease?
	) -> Bool {
		guard completion.generation == currentGeneration,
			  completion.owner == nil || completion.owner == currentOwner else { return false }
		guard let id = completion.resetID else { return true }
		return accepts(id, owner: currentOwner)
			&& request?.opening == true
			&& request?.loadGeneration == completion.generation
	}

	@discardableResult
	public mutating func settlePreOpenFailure(
		_ completion: LoadCompletion,
		currentGeneration: Int,
		currentOwner: PlayerOwnerLease?,
		retryable: Bool
	) -> Bool {
		guard allowsLoadCompletion(
			completion, currentGeneration: currentGeneration, currentOwner: currentOwner
		) else { return false }
		if completion.resetID != nil {
			if retryable { settle(loadGeneration: completion.generation, succeeded: false) } else {
				request = nil
			}
		}
		return true
	}

	public mutating func settle(loadGeneration: Int, succeeded: Bool) {
		guard request?.opening == true, request?.loadGeneration == loadGeneration else { return }
		if succeeded { request = nil } else {
			request?.opening = false
			request?.loadGeneration = nil
		}
	}

	public mutating func invalidate() { request = nil }
}

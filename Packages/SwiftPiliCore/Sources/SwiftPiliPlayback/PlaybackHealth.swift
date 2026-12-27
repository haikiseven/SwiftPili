import Foundation

public enum PlaybackTerminalState: String, Equatable, Sendable {
	case active
	case ended
	case terminalFailure
	case stopped

	public var isTerminal: Bool { self != .active }
	public var isNaturalEnd: Bool { self == .ended }
}

public enum PlaybackReplayPolicy {
	public static let canonicalOrigin: TimeInterval = 0

	public static func allows(from terminalState: PlaybackTerminalState) -> Bool {
		terminalState == .ended
	}
}

public struct PlaybackSignals: Equatable {
	public var position: TimeInterval
	public var clockAdvancing: Bool
	public var framesAdvancing: Bool
	public var framesProven: Bool
	public var dataFlowing: Bool
	public var hasVideoTrack: Bool
	public var hasStartedPlaying: Bool = true
	public var hasBufferedRunway: Bool = false
	public var decoderLivenessOwnedByBackend: Bool = false
	public var elapsedSinceStart: TimeInterval
	public var terminalState: PlaybackTerminalState = .active

	public init(
		position: TimeInterval,
		clockAdvancing: Bool,
		framesAdvancing: Bool,
		framesProven: Bool,
		dataFlowing: Bool,
		hasVideoTrack: Bool,
		hasStartedPlaying: Bool = true,
		hasBufferedRunway: Bool = false,
		decoderLivenessOwnedByBackend: Bool = false,
		elapsedSinceStart: TimeInterval,
		terminalState: PlaybackTerminalState = .active
	) {
		self.position = position
		self.clockAdvancing = clockAdvancing
		self.framesAdvancing = framesAdvancing
		self.framesProven = framesProven
		self.dataFlowing = dataFlowing
		self.hasVideoTrack = hasVideoTrack
		self.hasStartedPlaying = hasStartedPlaying
		self.hasBufferedRunway = hasBufferedRunway
		self.decoderLivenessOwnedByBackend = decoderLivenessOwnedByBackend
		self.elapsedSinceStart = elapsedSinceStart
		self.terminalState = terminalState
	}
}

public func hasProvenBufferedRunway(
	contentAhead: TimeInterval?,
	floor: TimeInterval
) -> Bool {
	guard let contentAhead, contentAhead.isFinite else { return false }
	return contentAhead >= floor
}

public enum PlaybackFault: String, Equatable {
	case deadDecoder
	case stalledPipeline
	case starvedInput
}

extension PlaybackSignals {
	public var isStartup: Bool { position < 0.5 }

	public static let startupGracePeriod: TimeInterval = 5
	public static let statsWarmUp: TimeInterval = 15

	public var suppressionReason: String? {
		switch terminalState {
		case .active:
			break
		case .ended:
			return "terminal/ended"
		case .terminalFailure:
			return "terminal/failure"
		case .stopped:
			return "terminal/stopped"
		}
		if !hasStartedPlaying, elapsedSinceStart < Self.startupGracePeriod {
			return "startup-grace"
		}
		if clockAdvancing {
			if decoderLivenessOwnedByBackend { return "clock-ok/backend-owns-liveness" }
			if !hasVideoTrack { return "clock-ok/audio-only" }
			if !framesProven { return "clock-ok/frames-never-proven" }
			if framesAdvancing { return "clock-ok/frames-advancing" }
			if elapsedSinceStart <= Self.statsWarmUp { return "clock-ok/stats-cold" }
			return nil
		}
		if !dataFlowing, !hasBufferedRunway { return nil }
		if framesAdvancing { return "frozen-clock/frames-advancing" }
		if hasBufferedRunway {
			if framesProven || !hasVideoTrack { return "frozen-clock/runway-veto" }
			if elapsedSinceStart <= Self.statsWarmUp { return "frozen-clock/runway-warmup" }
		}
		if !hasStartedPlaying { return "frozen-clock/priming" }
		return nil
	}
}

public struct RecoveryBudget: Equatable {
	public static let maxCDNSwitches = 3
	public static let maxDecoderReloads = 2
	public static let samePositionWindow: TimeInterval = 5
	public static let clearOfStallDistance: TimeInterval = 15

	public private(set) var cdnSwitches = 0
	public private(set) var decoderReloads = 0
	public private(set) var stallStreak = 0

	public static let maxStreamRetries = 6
	public static let streamRecoveryDuration: TimeInterval = 120
	public static let streamStableDuration: TimeInterval = 15
	public private(set) var streamRetries = 0
	public private(set) var streamStartedAt: TimeInterval?
	private var streamSuspendedAt: TimeInterval?
	private var streamStableSince: TimeInterval?
	private var streamLastProgressAt: TimeInterval?

	public init() {}

	public mutating func beginStreamRecovery(at now: TimeInterval) {
		if streamStartedAt == nil {
			streamStartedAt = now
			streamSuspendedAt = nil
		} else {
			resumeStreamRecovery(at: now)
		}
		interruptStreamStability()
	}
	public mutating func suspendStreamRecovery(at now: TimeInterval) {
		guard streamStartedAt != nil, streamSuspendedAt == nil else { return }
		streamSuspendedAt = now
	}
	public mutating func resumeStreamRecovery(at now: TimeInterval) {
		guard let suspendedAt = streamSuspendedAt, let start = streamStartedAt else { return }
		streamStartedAt = start + max(0, now - suspendedAt)
		streamSuspendedAt = nil
	}
	public func streamRemaining(at now: TimeInterval) -> TimeInterval {
		guard let start = streamStartedAt else { return Self.streamRecoveryDuration }
		let effectiveNow = streamSuspendedAt ?? now
		return max(0, Self.streamRecoveryDuration - (effectiveNow - start))
	}
	public mutating func spendStreamRetry(at now: TimeInterval) -> Bool {
		guard streamStartedAt != nil, streamRemaining(at: now) > 0,
			  streamRetries < Self.maxStreamRetries else { return false }
		streamRetries += 1
		return true
	}
	public func streamRetryDelay(jitter: Double, retryAfter: TimeInterval?) -> TimeInterval {
		let schedule: [TimeInterval] = [1, 2, 4, 8, 12, 12]
		let base = schedule[min(streamRetries, schedule.count - 1)]
		return max(base * min(1.2, max(0.8, jitter)), retryAfter ?? 0)
	}
	public mutating func interruptStreamStability() {
		streamStableSince = nil
		streamLastProgressAt = nil
	}
	public mutating func noteStreamProgress(at now: TimeInterval) -> Bool {
		guard streamStartedAt != nil else { return false }
		if let last = streamLastProgressAt, now - last > 2 { streamStableSince = nil }
		if streamStableSince == nil { streamStableSince = now }
		streamLastProgressAt = now
		guard let start = streamStableSince, now - start >= Self.streamStableDuration else { return false }
		clearStreamRecovery()
		return true
	}
	public mutating func clearStreamRecovery() {
		streamRetries = 0
		streamStartedAt = nil
		streamSuspendedAt = nil
		interruptStreamStability()
	}

	private var lastStallPosition: TimeInterval = -1000
	private var lastDecoderReloadPosition: TimeInterval = -1000

	public var canSwitchCDN: Bool { cdnSwitches < Self.maxCDNSwitches }

	public mutating func spendCDNSwitch() -> Bool {
		guard canSwitchCDN else { return false }
		cdnSwitches += 1
		return true
	}

	public mutating func refundCDNSwitch() {
		cdnSwitches = max(0, cdnSwitches - 1)
	}

	public mutating func spendDecoderReload(at position: TimeInterval) -> Bool {
		guard decoderReloads < Self.maxDecoderReloads else { return false }
		decoderReloads += 1
		lastDecoderReloadPosition = position
		return true
	}

	public mutating func refundDecoderReloadsIfMovedClear(at position: TimeInterval) -> Bool {
		guard decoderReloads > 0,
			  abs(position - lastDecoderReloadPosition) > Self.clearOfStallDistance
		else { return false }
		decoderReloads = 0
		return true
	}

	public mutating func recordStall(at position: TimeInterval) -> Int {
		stallStreak = abs(position - lastStallPosition) < Self.samePositionWindow
			? stallStreak + 1
			: 1
		lastStallPosition = position
		return stallStreak
	}

	public func hasMovedClear(of position: TimeInterval) -> Bool {
		abs(position - lastStallPosition) > Self.clearOfStallDistance
	}

	public mutating func clearStallStreak() { stallStreak = 0 }

	public var summary: String {
		"cdn:\(cdnSwitches)/\(Self.maxCDNSwitches) dec:\(decoderReloads)/\(Self.maxDecoderReloads) stall:\(stallStreak)"
	}
}

public func classifyPlayback(_ s: PlaybackSignals) -> PlaybackFault? {
	guard !s.terminalState.isTerminal else { return nil }

	if !s.hasStartedPlaying, s.elapsedSinceStart < PlaybackSignals.startupGracePeriod {
		return nil
	}

	if s.clockAdvancing {
		guard !s.decoderLivenessOwnedByBackend,
			  s.hasVideoTrack,
			  s.framesProven,
			  !s.framesAdvancing,
			  s.elapsedSinceStart > PlaybackSignals.statsWarmUp
		else { return nil }
		return .deadDecoder
	}

	if !s.dataFlowing, !s.hasBufferedRunway { return .starvedInput }

	if s.framesAdvancing { return nil }

	if s.hasBufferedRunway,
	   s.framesProven || !s.hasVideoTrack
		   || s.elapsedSinceStart <= PlaybackSignals.statsWarmUp {
		return nil
	}

	return s.hasStartedPlaying ? .stalledPipeline : nil
}

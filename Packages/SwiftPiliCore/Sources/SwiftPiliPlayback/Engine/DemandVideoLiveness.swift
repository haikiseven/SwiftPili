import Foundation

public enum DemandLivenessMode: String, Sendable, Equatable, Hashable {
	case vod
	case live
	case offline
}

public enum DemandLivenessAppState: String, Sendable, Equatable, Hashable {
	case active
	case inactive
	case background
}

public enum DemandLivenessIntent: String, Sendable, Equatable, Hashable {
	case playing
	case userPaused
	case systemPaused
}

public enum DemandLivenessSeekPhase: String, Sendable, Equatable, Hashable {
	case settled
	case seeking
	case preroll
}

public enum DemandLivenessLifecycle: String, Sendable, Equatable, Hashable {
	case settled
	case foregroundSettling
	case backgroundNoPiP
	case backgroundObservedPiP
}

public enum DemandLivenessRenderer: String, Sendable, Equatable, Hashable {
	case ready
	case backPressure
	case failed
	case needsFlush

	public var isHealthy: Bool { self == .ready }
}

public enum DemandLivenessEOF: String, Sendable, Equatable, Hashable {
	case notEOF
	case finiteEOFDrained
	case liveOpenEnded
}

public enum DemandLivenessSuppression: String, Sendable, Equatable, Hashable {
	case noVideoTrack
	case notReady
	case buffering
	case paused
	case startup
	case seeking
	case lifecycleSettling
	case backgroundWithoutObservedPiP
	case outputProgress
	case rendererBlocked
	case finiteEOF
	case terminal
	case generationChanged
	case invalidWindow
	case alreadyEmitted
}

public enum DemandLivenessDiagnostic: String, Sendable, Equatable, Hashable {
	case inputStarvation
	case rendererOnlyLoss
	case lowFrameRate
	case callbackWithoutOutput
	case outputProgress
}

public enum DemandLivenessSourceIdentity: Sendable, Equatable, Hashable {
	case vod(aid: Int, cid: Int, quality: Int, source: String)
	case live(roomID: Int, quality: Int)
	case offline(aid: Int, cid: Int, quality: Int)

	public var mode: DemandLivenessMode {
		switch self {
		case .vod: .vod
		case .live: .live
		case .offline: .offline
		}
	}
}

public struct DemandVideoLivenessContext: Sendable, Equatable {
	public let source: DemandLivenessSourceIdentity
	public let ownerLeaseGeneration: UInt64
	public let appState: DemandLivenessAppState
	public let intent: DemandLivenessIntent
	public let canAutoRevive: Bool
	public let lifecycle: DemandLivenessLifecycle
	public let observedPiPLease: Bool
	public let seek: DemandLivenessSeekPhase
	public let terminalState: PlaybackTerminalState

	public init(
		source: DemandLivenessSourceIdentity,
		ownerLeaseGeneration: UInt64 = 0,
		appState: DemandLivenessAppState = .active,
		intent: DemandLivenessIntent = .playing,
		canAutoRevive: Bool = true,
		lifecycle: DemandLivenessLifecycle = .settled,
		observedPiPLease: Bool = false,
		seek: DemandLivenessSeekPhase = .settled,
		terminalState: PlaybackTerminalState = .active
	) {
		self.source = source
		self.ownerLeaseGeneration = ownerLeaseGeneration
		self.appState = appState
		self.intent = intent
		self.canAutoRevive = canAutoRevive
		self.lifecycle = lifecycle
		self.observedPiPLease = observedPiPLease
		self.seek = seek
		self.terminalState = terminalState
	}
}

public struct DemandLivenessInputDelta: Sendable, Equatable {
	public var videoPacketsDequeued: Int = 0
	public var submittedPackets: Int = 0
	public var consumedVideoSeconds: TimeInterval = 0
	public var bytesRead: Int64 = 0
	public var pumpCalls: Int = 0
	public var ingestedPackets: Int = 0
	public var emptyPump: Bool = false
	public var segmentProgress: Bool = false

	public init(
		videoPacketsDequeued: Int = 0,
		submittedPackets: Int = 0,
		consumedVideoSeconds: TimeInterval = 0,
		bytesRead: Int64 = 0,
		pumpCalls: Int = 0,
		ingestedPackets: Int = 0,
		emptyPump: Bool = false,
		segmentProgress: Bool = false
	) {
		self.videoPacketsDequeued = videoPacketsDequeued
		self.submittedPackets = submittedPackets
		self.consumedVideoSeconds = consumedVideoSeconds
		self.bytesRead = bytesRead
		self.pumpCalls = pumpCalls
		self.ingestedPackets = ingestedPackets
		self.emptyPump = emptyPump
		self.segmentProgress = segmentProgress
	}
}

public struct DemandLivenessOutputDelta: Sendable, Equatable {
	public var successfulCallbacks: Int = 0
	public var outputFrames: Int = 0
	public var outputPTSAdvanced: Bool = false
	public var outputPTSDelta: TimeInterval?

	public init(
		successfulCallbacks: Int = 0,
		outputFrames: Int = 0,
		outputPTSAdvanced: Bool = false,
		outputPTSDelta: TimeInterval? = nil
	) {
		self.successfulCallbacks = successfulCallbacks
		self.outputFrames = outputFrames
		self.outputPTSAdvanced = outputPTSAdvanced
		self.outputPTSDelta = outputPTSDelta
	}
}

public enum DemandLivenessPTSObservation: Sendable, Equatable {
	case invalid
	case noProgress
	case advanced(delta: TimeInterval?)
}

public struct DemandLivenessPTSProgress: Sendable, Equatable {
	public private(set) var highWaterMark: TimeInterval?

	public init() {
		highWaterMark = nil
	}

	public mutating func reset() {
		highWaterMark = nil
	}

	public mutating func observe(_ pts: TimeInterval) -> DemandLivenessPTSObservation {
		guard pts.isFinite else { return .invalid }
		guard let previous = highWaterMark else {
			highWaterMark = pts
			return .advanced(delta: nil)
		}
		guard pts > previous + 1e-6 else { return .noProgress }
		let delta = pts - previous
		guard delta.isFinite, delta > 0 else { return .noProgress }
		highWaterMark = pts
		return .advanced(delta: delta)
	}
}

public struct DemandLivenessDeliveryDelta: Sendable, Equatable {
	public var admittedFrames: Int = 0
	public var presentedFrames: Int = 0
	public var admittedPTSAdvanced: Bool = false
	public var presentedPTSAdvanced: Bool = false
	public var renderer: DemandLivenessRenderer = .ready
	public var displayClockAdvanced: Bool = false

	public init(
		admittedFrames: Int = 0,
		presentedFrames: Int = 0,
		admittedPTSAdvanced: Bool = false,
		presentedPTSAdvanced: Bool = false,
		renderer: DemandLivenessRenderer = .ready,
		displayClockAdvanced: Bool = false
	) {
		self.admittedFrames = admittedFrames
		self.presentedFrames = presentedFrames
		self.admittedPTSAdvanced = admittedPTSAdvanced
		self.presentedPTSAdvanced = presentedPTSAdvanced
		self.renderer = renderer
		self.displayClockAdvanced = displayClockAdvanced
	}
}

public struct DemandLivenessWindow: Sendable, Equatable {
	public let windowIndex: UInt64
	public let durationSeconds: TimeInterval
	public let sessionGeneration: UInt64
	public let ownerGeneration: UInt64
	public let ownerLeaseGeneration: UInt64
	public let source: DemandLivenessSourceIdentity
	public let appState: DemandLivenessAppState
	public let intent: DemandLivenessIntent
	public let lifecycle: DemandLivenessLifecycle
	public let seek: DemandLivenessSeekPhase
	public let isReady: Bool
	public let isBuffering: Bool
	public let hasVideoTrack: Bool
	public let canAutoRevive: Bool
	public let startupElapsedSeconds: TimeInterval
	public let input: DemandLivenessInputDelta
	public let output: DemandLivenessOutputDelta
	public let delivery: DemandLivenessDeliveryDelta
	public let mediaTimeDelta: TimeInterval
	public let renderedContentDelta: TimeInterval
	public let compressedRunwaySeconds: TimeInterval
	public let decodedRunwaySeconds: TimeInterval
	public let audioRunwaySeconds: TimeInterval
	public let eof: DemandLivenessEOF
	public let observedPiPLease: Bool
	public let terminalState: PlaybackTerminalState
	public let expectedFramePeriodSeconds: TimeInterval?

	public init(
		windowIndex: UInt64,
		durationSeconds: TimeInterval,
		sessionGeneration: UInt64,
		ownerGeneration: UInt64,
		ownerLeaseGeneration: UInt64 = 0,
		source: DemandLivenessSourceIdentity,
		appState: DemandLivenessAppState = .active,
		intent: DemandLivenessIntent = .playing,
		lifecycle: DemandLivenessLifecycle = .settled,
		seek: DemandLivenessSeekPhase = .settled,
		isReady: Bool = true,
		isBuffering: Bool = false,
		hasVideoTrack: Bool = true,
		canAutoRevive: Bool = true,
		startupElapsedSeconds: TimeInterval = .infinity,
		input: DemandLivenessInputDelta = DemandLivenessInputDelta(),
		output: DemandLivenessOutputDelta = DemandLivenessOutputDelta(),
		delivery: DemandLivenessDeliveryDelta = DemandLivenessDeliveryDelta(),
		mediaTimeDelta: TimeInterval = 0,
		renderedContentDelta: TimeInterval = 0,
		compressedRunwaySeconds: TimeInterval = 0,
		decodedRunwaySeconds: TimeInterval = 0,
		audioRunwaySeconds: TimeInterval = 0,
		eof: DemandLivenessEOF = .notEOF,
		observedPiPLease: Bool = false,
		expectedFramePeriodSeconds: TimeInterval? = nil,
		terminalState: PlaybackTerminalState = .active
	) {
		self.windowIndex = windowIndex
		self.durationSeconds = durationSeconds
		self.sessionGeneration = sessionGeneration
		self.ownerGeneration = ownerGeneration
		self.ownerLeaseGeneration = ownerLeaseGeneration
		self.source = source
		self.appState = appState
		self.intent = intent
		self.lifecycle = lifecycle
		self.seek = seek
		self.isReady = isReady
		self.isBuffering = isBuffering
		self.hasVideoTrack = hasVideoTrack
		self.canAutoRevive = canAutoRevive
		self.startupElapsedSeconds = startupElapsedSeconds
		self.input = input
		self.output = output
		self.delivery = delivery
		self.mediaTimeDelta = mediaTimeDelta
		self.renderedContentDelta = renderedContentDelta
		self.compressedRunwaySeconds = compressedRunwaySeconds
		self.decodedRunwaySeconds = decodedRunwaySeconds
		self.audioRunwaySeconds = audioRunwaySeconds
		self.eof = eof
		self.observedPiPLease = observedPiPLease
		self.terminalState = terminalState
		self.expectedFramePeriodSeconds = expectedFramePeriodSeconds
	}
}

public struct DemandVideoLivenessPolicy: Sendable, Equatable {
	public var observationWindowSeconds: TimeInterval = 1
	public var minimumConsecutiveSilentWindows: Int = 3
	public var minimumSilentSpanSeconds: TimeInterval = 3
	public var startupGraceSeconds: TimeInterval = 5
	public var expectedFramePeriodMultiplier: TimeInterval = 2

	public static let provisional = Self()

	public init(
		observationWindowSeconds: TimeInterval = 1,
		minimumConsecutiveSilentWindows: Int = 3,
		minimumSilentSpanSeconds: TimeInterval = 3,
		startupGraceSeconds: TimeInterval = 5,
		expectedFramePeriodMultiplier: TimeInterval = 2
	) {
		self.observationWindowSeconds = observationWindowSeconds
		self.minimumConsecutiveSilentWindows = minimumConsecutiveSilentWindows
		self.minimumSilentSpanSeconds = minimumSilentSpanSeconds
		self.startupGraceSeconds = startupGraceSeconds
		self.expectedFramePeriodMultiplier = expectedFramePeriodMultiplier
	}

	public func requiredSilentWindows(expectedFramePeriodSeconds: TimeInterval?) -> Int {
		let minimumWindows = max(1, minimumConsecutiveSilentWindows)
		let window = observationWindowSeconds.isFinite && observationWindowSeconds > 0
			? observationWindowSeconds
			: 1
		let minimumSpan = Self.finiteNonNegative(minimumSilentSpanSeconds)
		let baselineProduct = Double(minimumWindows) * window
		let baselineSpan = max(
			minimumSpan,
			baselineProduct
		)
		let stablePeriod = expectedFramePeriodSeconds.flatMap { period in
			period.isFinite && period > 0 ? period : nil
		}
		var span = baselineSpan
		if let stablePeriod {
			let extensionSpan = Self.finiteNonNegative(expectedFramePeriodMultiplier)
				* stablePeriod
			span = extensionSpan.isFinite ? max(baselineSpan, extensionSpan) : .infinity
		}
		return max(minimumWindows, Self.safeCeilToInt(span / window - 1e-9))
	}

	private static func finiteNonNegative(_ value: TimeInterval) -> TimeInterval {
		guard value.isFinite else { return 0 }
		return max(0, value)
	}

	private static func safeCeilToInt(_ value: TimeInterval) -> Int {
		guard value.isFinite else { return Int.max }
		guard value < Double(Int.max) else { return Int.max }
		return max(0, Int(ceil(value)))
	}
}

public enum DemandLivenessState: Sendable, Equatable {
	case idle
	case warmup
	case observing(consecutiveSilentWindows: Int)
	case emitted(sessionGeneration: UInt64, ownerGeneration: UInt64)
}

public enum DemandLivenessDecision: Sendable, Equatable {
	case hold(reason: DemandLivenessSuppression)
	case observe(consecutiveSilentWindows: Int)
	case diagnostic(DemandLivenessDiagnostic)
	case emit(fault: MediaRuntimeFault)
}

public struct DemandLivenessStep: Sendable, Equatable {
	public let state: DemandLivenessState
	public let decision: DemandLivenessDecision
}

public struct DemandVideoSilentNoOutputDetector: Sendable, Equatable {
	private struct Identity: Sendable, Equatable {
		let sessionGeneration: UInt64
		let ownerGeneration: UInt64
		let ownerLeaseGeneration: UInt64
		let source: DemandLivenessSourceIdentity
	}

	public private(set) var state: DemandLivenessState = .idle
	private var identity: Identity?
	private var lastWindowIndex: UInt64?

	public mutating func reset() {
		state = .idle
		identity = nil
		lastWindowIndex = nil
	}

	public mutating func observe(
		_ window: DemandLivenessWindow,
		policy: DemandVideoLivenessPolicy = .provisional
	) -> DemandLivenessStep {
		let currentIdentity = Identity(
			sessionGeneration: window.sessionGeneration,
			ownerGeneration: window.ownerGeneration,
			ownerLeaseGeneration: window.ownerLeaseGeneration,
			source: window.source
		)

		guard isComplete(window, policy: policy) else {
			state = .idle
			identity = currentIdentity
			lastWindowIndex = window.windowIndex
			return step(.hold(reason: .invalidWindow))
		}

		if let identity, identity != currentIdentity {
			state = .idle
			self.identity = currentIdentity
			lastWindowIndex = window.windowIndex
			return step(.hold(reason: .generationChanged))
		}
		self.identity = currentIdentity

		if let lastWindowIndex {
			guard lastWindowIndex != UInt64.max,
				  window.windowIndex == lastWindowIndex + 1 else {
				state = .idle
				self.lastWindowIndex = window.windowIndex
				return step(.hold(reason: .invalidWindow))
			}
		}
		lastWindowIndex = window.windowIndex

		if case .emitted = state {
			return step(.hold(reason: .alreadyEmitted))
		}
		guard window.hasVideoTrack else {
			state = .idle
			return step(.hold(reason: .noVideoTrack))
		}
		guard window.isReady else {
			state = .warmup
			return step(.hold(reason: .notReady))
		}
		guard !window.isBuffering else {
			state = .idle
			return step(.hold(reason: .buffering))
		}
		guard window.intent == .playing, window.canAutoRevive else {
			state = .idle
			return step(.hold(reason: .paused))
		}
		guard window.seek == .settled else {
			state = .idle
			return step(.hold(reason: .seeking))
		}
		guard lifecycleAllowsObservation(window) else {
			state = .idle
			switch window.lifecycle {
			case .backgroundNoPiP:
				return step(.hold(reason: .backgroundWithoutObservedPiP))
			case .settled:
				return step(.hold(reason: .lifecycleSettling))
			case .foregroundSettling, .backgroundObservedPiP:
				return step(.hold(reason: .lifecycleSettling))
			}
		}
		guard !window.terminalState.isTerminal else {
			state = .idle
			return step(.hold(reason: .terminal))
		}
		guard window.eof != .finiteEOFDrained else {
			state = .idle
			return step(.hold(reason: .finiteEOF))
		}
		guard startupHasSettled(window, policy: policy) else {
			state = .warmup
			return step(.hold(reason: .startup))
		}

		let consumed = window.input.videoPacketsDequeued > 0
			&& window.input.consumedVideoSeconds.isFinite
			&& window.input.consumedVideoSeconds > 0
		guard consumed else {
			state = .idle
			return step(.diagnostic(.inputStarvation))
		}

		let outputProgress = window.output.outputFrames > 0
			&& window.output.outputPTSAdvanced
		if outputProgress {
			state = .observing(consecutiveSilentWindows: 0)
			if window.delivery.admittedFrames <= 0
					|| window.delivery.presentedFrames <= 0 {
				return step(.diagnostic(.rendererOnlyLoss))
			}
			return step(.diagnostic(.outputProgress))
		}

		if window.output.outputFrames > 0 {
			state = .idle
			return step(.diagnostic(.callbackWithoutOutput))
		}

		guard window.delivery.renderer.isHealthy else {
			state = .idle
			return step(.hold(reason: .rendererBlocked))
		}

		let silent: Int
		if case .observing(let previous) = state {
			silent = previous == Int.max ? Int.max : previous + 1
		} else {
			silent = 1
		}
		let required = policy.requiredSilentWindows(
			expectedFramePeriodSeconds: window.expectedFramePeriodSeconds
		)
		if silent >= required {
			let fault = makeFault(window: window, silentWindows: silent)
			state = .emitted(
				sessionGeneration: window.sessionGeneration,
				ownerGeneration: window.ownerGeneration
			)
			return step(.emit(fault: fault))
		}

		state = .observing(consecutiveSilentWindows: silent)
		if required > max(1, policy.minimumConsecutiveSilentWindows) {
			return step(.diagnostic(.lowFrameRate))
		}
		return step(.observe(consecutiveSilentWindows: silent))
	}

	private func step(_ decision: DemandLivenessDecision) -> DemandLivenessStep {
		DemandLivenessStep(state: state, decision: decision)
	}

	private func isComplete(
		_ window: DemandLivenessWindow,
		policy: DemandVideoLivenessPolicy
	) -> Bool {
		guard window.durationSeconds.isFinite,
			  window.durationSeconds > 0,
			  policy.observationWindowSeconds.isFinite,
			  policy.observationWindowSeconds > 0
		else { return false }
		let tolerance = max(0.05, policy.observationWindowSeconds * 0.1)
		guard tolerance.isFinite else { return false }
		return abs(window.durationSeconds - policy.observationWindowSeconds) <= tolerance
	}

	private func lifecycleAllowsObservation(_ window: DemandLivenessWindow) -> Bool {
		switch window.appState {
		case .active:
			return window.lifecycle == .settled
		case .inactive:
			return false
		case .background:
			return window.lifecycle == .backgroundObservedPiP
				&& window.observedPiPLease
		}
	}

	private func startupHasSettled(
		_ window: DemandLivenessWindow,
		policy: DemandVideoLivenessPolicy
	) -> Bool {
		guard policy.startupGraceSeconds.isFinite else { return false }
		guard policy.startupGraceSeconds > 0 else { return true }
		if window.startupElapsedSeconds == .infinity { return true }
		guard window.startupElapsedSeconds.isFinite,
			  window.startupElapsedSeconds >= 0 else { return false }
		return window.startupElapsedSeconds >= policy.startupGraceSeconds
	}

	private func makeFault(
		window: DemandLivenessWindow,
		silentWindows: Int
	) -> MediaRuntimeFault {
		let pts = window.output.outputPTSDelta.map {
			String(format: "%.3f", $0)
		} ?? "none"
		let details =
			"windows=\(silentWindows) span=\(String(format: "%.1f", Double(silentWindows) * window.durationSeconds)) " +
			"dq=\(max(0, window.input.videoPacketsDequeued)) " +
			"sub=\(max(0, window.input.submittedPackets)) " +
			"sec=\(String(format: "%.3f", max(0, window.input.consumedVideoSeconds))) " +
			"out=\(max(0, window.output.outputFrames)) pts=\(pts) " +
			"vRun=\(String(format: "%.2f", max(0, window.decodedRunwaySeconds)))"
		return MediaRuntimeFault(
			subsystem: .videoDecoder,
			stage: .liveness,
			classification: .silentNoOutput,
			recoverability: .automaticSourceAwareReopen,
			sessionGeneration: window.sessionGeneration,
			ownerGeneration: window.ownerGeneration,
			ownerLeaseGeneration: window.ownerLeaseGeneration,
			diagnostics: MediaRuntimeFaultDiagnostics(
				status: nil,
				label: "silentNoOutput",
				details: details
			)
		)
	}
}

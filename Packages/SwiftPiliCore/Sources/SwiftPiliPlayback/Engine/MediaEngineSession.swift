import CoreVideo
import Foundation
import UIKit

@MainActor
public final class EnginePiPSeekRequest {
	public let interval: TimeInterval
	public let ownerGeneration: UInt64
	public let currentAdmission: @MainActor @Sendable () -> Bool
	public let settlement: @MainActor @Sendable (Bool) -> Void
	public var didSettle = false

	public init(
		interval: TimeInterval,
		ownerGeneration: UInt64,
		currentAdmission: @escaping @MainActor @Sendable () -> Bool,
		settlement: @escaping @MainActor @Sendable (Bool) -> Void
	) {
		self.interval = interval
		self.ownerGeneration = ownerGeneration
		self.currentAdmission = currentAdmission
		self.settlement = settlement
	}

	public var isCurrent: Bool { !didSettle && currentAdmission() }

	public func finish(success: Bool) {
		guard !didSettle else { return }
		didSettle = true
		settlement(success)
	}
}

public enum DemandVideoCandidateProvenance: Equatable, Sendable {
	case suspendEdge(readGeneration: UInt64)
	case postSuspend(readGeneration: UInt64)
	case positioned(readGeneration: UInt64)
	case forwardPositioned(MediaVideoForwardReceipt)
}

@MainActor
public final class DecodeLaneGate {
	public var isHeld = false
	public var waiters: [CheckedContinuation<Void, Never>] = []

	public var isHeldForScheduling: Bool { isHeld }

	public func acquire() async {
		if !isHeld {
			isHeld = true
			return
		}
		await withCheckedContinuation { continuation in
			waiters.append(continuation)
		}
	}

	public func release() {
		guard isHeld else { return }
		if let next = waiters.first {
			waiters.removeFirst()
			next.resume()
		} else {
			isHeld = false
		}
	}
}

public struct FlowGapStage {
	public var last: ContinuousClock.Instant?
	public var windowCount = 0
	public var windowMaxGapMs = 0

	public mutating func note(now: ContinuousClock.Instant, stallMs: Int) -> Int? {
		defer { last = now }
		windowCount += 1
		guard let last else { return nil }
		let gap = Int(last.duration(to: now) / .milliseconds(1))
		if gap > windowMaxGapMs { windowMaxGapMs = gap }
		return gap >= stallMs ? gap : nil
	}

	public func windowField(now: ContinuousClock.Instant) -> String {
		if windowCount > 0 { return "\(windowCount)/\(windowMaxGapMs)ms" }
		guard let last else { return "0(-)" }
		return "0(idle \(Int(last.duration(to: now) / .milliseconds(1)))ms)"
	}

	public mutating func resetWindow() {
		windowCount = 0
		windowMaxGapMs = 0
	}

	public mutating func resetAll() {
		last = nil
		resetWindow()
	}
}

@MainActor
public final class MediaEngineSession: MediaEnginePresentation, AudioPullSource, EnginePiPTransportDelegate, WarmPreparationTransactionHost {
	public enum EnginePCM {
		public static let sampleRate: Double = 48_000
		public static let channelCount: Int = 2
		public static let aacOutputQuantumSeconds: TimeInterval = 1024.0 / sampleRate
	}

	/// 0.3 s normally; video enhancement may raise it (memory-bounded) so the worker has slack.
	public var videoPresentLeadSeconds: TimeInterval {
		(videoRender as? SampleBufferVideoRenderer)?.preferredPresentLeadSeconds ?? 0.3
	}
	public var videoFrameQueueHighWater: TimeInterval { max(0.4, videoPresentLeadSeconds + 0.15) }
	public let displayResyncEpsilonSeconds: TimeInterval = 0.25
	public let displayDriftResyncSeconds: TimeInterval = 0.08
	public var lastDisplayResyncPresentationTime: TimeInterval = -1
	public var lastDisplayPresentationOffset: TimeInterval?
	public var lastDisplayPinGeneration: Int?
	public var audioOutputDisplayHold: (generation: Int, time: TimeInterval)?

	public var onEvent: (@MainActor @Sendable (MediaSessionEvent) -> Void)?
	public var audioOutputStateChangeHandler: (@MainActor () -> Void)?
	public var onPresentationFailure:
		(@MainActor @Sendable (DemandPresentationFailure, Int?) -> Void)?
	public var onPiPTransportEvent:
		(@MainActor @Sendable (EnginePiPTransportEvent) -> Void)?
	public var onPiPSkipRequest: (@MainActor @Sendable (EnginePiPSeekRequest) -> Void)?

	public let diagnostics: any MediaEngineDiagnostics
	public let tracing: any MediaEngineTracing
	public let demux: any MediaDemuxing
	public let warmVideoPreparationDeadline: Duration
	public var videoDecoder: any MediaVideoDecoding
	public let videoDecoderFactory: (@MainActor @Sendable () -> any MediaVideoDecoding)?
	public var videoDecoderWasRetired = false
	public var videoDecoderHasNativeSession = false
	public var videoDecoderRepairTask: Task<Bool, Never>?
	public var nextVideoDecoderRepairID: UInt64 = 0
	public var activeVideoDecoderRepairID: UInt64?
	public var videoDecoderRepairAttempted = false
	public var pipVideoResumeTask: Task<Bool, Never>?
	public var nextPiPVideoResumeID: UInt64 = 0
	public var activePiPVideoResumeID: UInt64?
	public static let maxOutstandingVideoDecoderRetirements = 2
	public var outstandingVideoDecoderRetirements: [ObjectIdentifier: UInt64] = [:]
	public var nextVideoDecoderRetirementID: UInt64 = 0
	public var videoDecoderRetirementAdmissionFailureCount = 0
	public var videoDecoderRetirementCompletionCount = 0
	public struct VideoDecoderOpeningState {
		public let decoder: any MediaVideoDecoding
		public var retirementNeeded = false
		public var retirementRequested = false
		public var openCompleted = false
	}
	public var openingVideoDecoders: [ObjectIdentifier: VideoDecoderOpeningState] = [:]
	public let audioDecoder: any MediaAudioDecoding
	public let videoRender: any MediaVideoPresentation
	public let audioRender: any MediaAudioRendering

	public var clock = MediaClock()
	public var pausedRunwayRefreshTask: Task<Void, Never>?
	public var nextPausedRunwayRefreshID: UInt64 = 0
	public var activePausedRunwayRefreshID: UInt64?
	public var videoPacketQueue = ContentSecondQueue(highWater: 20, lowWater: 4)
	public var audioPacketQueue = ContentSecondQueue(highWater: 20, lowWater: 4)
	public var videoPackets = PacketRingBuffer()
	public var audioPackets = PacketRingBuffer()
	public var residualVideoPackets = PacketRingBuffer()
	public var residualAudioPackets = PacketRingBuffer()
	public var suspendedVideoGOP: [MediaPacket] = []
	public var suspendedVideoGOPContentSeconds: TimeInterval = 0
	public var suspendedVideoGOPBytes = 0
	public var suspendedVideoGOPProvenance: DemandVideoCandidateProvenance?
	public var suspendedVideoSupplyMemorySuppressed = false
	public var nextVideoReadGeneration: UInt64 = 0
	public var videoReadBytes = 0
	public static let suspendedVideoGOPMaxContentSeconds: TimeInterval = 8
	public static let suspendedVideoGOPMaxBytes = 16 * 1024 * 1024
	public static let suspendedVideoWindowMaxContentSeconds: TimeInterval = 16
	public static let suspendedVideoWindowMaxBytes = 48 * 1024 * 1024
	public static let videoContinuityAnchorToleranceSeconds: TimeInterval = 0.05
	public var isCollectingWarmVideoRunUp = false
	public var nextVideoContinuityCandidateGeneration: UInt64 = 0
	public var warmVideoCandidateAuthorities: [MediaVideoContinuityCandidateAuthority] = []
	public enum WarmVideoCandidateDisposition: Equatable, Sendable {
		case bracketingPreRoll
		case nearFutureImageHold(notBeforePTS: TimeInterval)
		case positionedFutureImageHold(MediaVideoForwardReceipt)
		case requiresPositioning

		public var futureNotBeforePTS: TimeInterval? {
			switch self {
			case .nearFutureImageHold(let value): value
			case .positionedFutureImageHold(let receipt): receipt.anchorPTS
			case .bracketingPreRoll, .requiresPositioning: nil
			}
		}

		public var diagnosticName: String {
			switch self {
			case .bracketingPreRoll:
				"bracketing-pre-roll"
			case .nearFutureImageHold:
				"near-future-image-hold"
			case .positionedFutureImageHold:
				"positioned-future-image-hold"
			case .requiresPositioning:
				"requires-positioning"
			}
		}
	}

	public struct WarmVideoImageHoldSnapshot: Equatable, Sendable {
		public let runID: UInt64
		public let token: DemandVideoSuspendToken
		public let sessionGeneration: UInt64
		public let engineGeneration: Int
		public let ownerGeneration: UInt64
		public let candidateAuthorityGeneration: UInt64
		public let candidateProvenance: DemandVideoCandidateProvenance
		public let notBeforePTS: TimeInterval
		public let candidateTailPTS: TimeInterval
		public let foregroundFetchBytes: Int
		public var rateRevision: UInt64
		public var renderGeneration: Int?
		public var hasReachedAudioDueTime: Bool
	}

	public static let suspendedVideoTargetAheadSeconds: TimeInterval = 1.0
	public var activeWarmVideoImageHold: WarmVideoImageHoldSnapshot?
	public var warmVideoImageHoldRefreshTask: Task<Void, Never>?
	public var nextWarmVideoImageHoldRefreshID: UInt64 = 0
	public var activeWarmVideoImageHoldRefreshID: UInt64?
	public var playbackRateRevision: UInt64 = 0
	public var videoContinuationGeneration: UInt64 = 0
	public var activeVideoSuspendToken: DemandVideoSuspendToken?
	public var isVideoLaneWarmSuspended = false {
		didSet { if isVideoLaneWarmSuspended { invalidateSourceWaitBudget() } }
	}
	public var isVideoLanePreparedForForeground = false
	public var isPreparingWarmVideoLane = false {
		didSet { if isPreparingWarmVideoLane { invalidateSourceWaitBudget() } }
	}
	public var videoDecodeLaneOwners = 0
	public let directVideoDecodeLane = DecodeLaneGate()
	public var audioDecodeLaneOwners = 0
	public let directAudioDecodeLane = DecodeLaneGate()
	public let warmPreparationTransaction: WarmPreparationTransaction
	public var isDecodingWarmVideoCandidate = false
	public var suspendedVideoFault: MediaRuntimeFault?
	public var terminalVideoPreparationFailure: DemandPresentationFailure?
	public var warmVideoPreparationLedger = WarmVideoPreparationLedger()
	public var warmVideoSubmissionsWithoutOutput = 0
	public var videoContinuityTopology: MediaVideoContinuityTopology = .unsupported
	public static let warmVideoDecoderRepairLimit = 1
	public static let warmVideoNoOutputSubmissionLimit = 64
	public static let warmVideoDirectContentSpanLimit: TimeInterval = 12
	public static let warmVideoDirectWallLimit: Duration = .seconds(5)
	public static let warmVideoDirectNoProgressLimit = 3

	public typealias WarmVideoPreparationRun = WarmVideoPreparationRunLedger.Run

	public typealias WarmVideoPreparationAttempt = WarmVideoPreparationLedger.Attempt

	public struct WarmVideoPreparationDiagnostics: Equatable {
		public let runID: UInt64
		public let target: TimeInterval
		public var phases: [String]
		public let decoderOpenMs: Int
		public let firstDecodeAwaitMs: Int?
		public let totalDecodeWallMs: Int
		public let decodedFrames: Int
		public let prerollFramesDropped: Int
		public let targetFramesBanked: Int
		public let decodeBursts: Int
		public let demuxWaitMs: Int
		public let schedulingWaitMs: Int
		public var presentationProofCallbackMs: Int?
		public var preparedToProofMs: Int?
		public let firstOutputMs: Int?
		public let initialFloorDrops: Int
		public let movingFloorDrops: Int
		public let pumps: Int
		public let submittedPackets: Int
		public let finalTarget: TimeInterval
		public let totalPreparationMs: Int
		public let attemptID: UInt64?
		public let outcome: String
		public let beforeDecoderOpenMs: Int?
		public let bankedFramesExpired: Int
		public let quiesceWaitMs: Int
		public let decoderTiming: WarmVideoDecoderTimingObservation?
	}

	public struct WarmVideoDecoderTimingObservation: Equatable {
		public let segmentID: Int
		public let selectionAttemptID: UInt64?
		public let decoderIdentity: ObjectIdentifier
		public var snapshot: MediaVideoDecodeTimingSnapshot?
	}

	public struct WarmVideoDecoderTimingOwner {
		public let runID: UInt64
		public var observation: WarmVideoDecoderTimingObservation
		public var reporter: (any MediaVideoDecodeTimingReporting)?
	}

	public var activeWarmDiagnostics: WarmVideoPreparationDiagnosticsState?
	public var lastWarmVideoPreparationDiagnostics: WarmVideoPreparationDiagnostics?
	public struct WarmDiagnosticProofIdentity {
		public let run: WarmVideoPreparationRun
		public let attemptID: UInt64?
		public let preparedAt: ContinuousClock.Instant
		public var renderGeneration: Int?
		public var floor: TimeInterval
	}
	public var warmDiagnosticProofIdentity: WarmDiagnosticProofIdentity?

	public struct WarmVideoPreparationDiagnosticsState {
		public let runID: UInt64
		public let target: TimeInterval
		public let startedAt: ContinuousClock.Instant
		public var phases: [String] = []
		public var decoderOpenTime: Duration = .zero
		public var firstDecodeAwaitMs: Int?
		public var totalDecodeTime: Duration = .zero
		public var decodedFrames = 0
		public var prerollFramesDropped = 0
		public var targetFramesBanked = 0
		public var decodeBursts = 0
		public var demuxWaitTime: Duration = .zero
		public var schedulingWaitTime: Duration = .zero
		public var firstDecodeStartedAt: ContinuousClock.Instant?
		public var firstOutputMs: Int?
		public var initialFloorDrops = 0
		public var movingFloorDrops = 0
		public var pumps = 0
		public var submittedPackets = 0
		public var attemptID: UInt64?
		public var beforeDecoderOpenMs: Int?
		public var bankedFramesExpired = 0
		public var quiesceWaitTime: Duration = .zero
		public var decoderTimingOwner: WarmVideoDecoderTimingOwner?
	}

	public let nominalZeroDurationVideoSeconds: TimeInterval = 1.0 / 30.0
	public let nominalZeroDurationAudioSeconds: TimeInterval = 1024.0 / 48_000.0
	public var zeroDurationPacketsNormalized = 0
	public var pendingVideoFrames: [MediaVideoFrame] = []
	public var pendingVideoContentSeconds: TimeInterval = 0
	public let audioTimelineBuffer = AudioTimelinePCMSupply(
		defaultSampleRate: EnginePCM.sampleRate,
		defaultChannels: EnginePCM.channelCount,
		timelineEpsilon: EnginePCM.aacOutputQuantumSeconds
	)
	public var subtitlePCMTap: AudioPCMSubtitleTap?

	public nonisolated var audioSupply: any AudioSupplySource { audioTimelineBuffer }
	public var hasAudioTrack = false
	public var supplyLoopTask: Task<Void, Never>?
	public var supplyLoopWake: CheckedContinuation<Void, Never>?
	public var supplyLoopWakePending = false
	public var isFillingQueues = false
	public var nextQueueFillTraceID: UInt64 = 0
	public var lastFillProducedPackets = false
	public var decodeTask: Task<Void, Never>?
	public var audioDecodeTask: Task<Void, Never>?
	public var nextVideoDecodeOperationID: UInt64 = 0
	public var activeVideoDecodeOperationID: UInt64?
	public var nextAudioDecodeOperationID: UInt64 = 0
	public var activeAudioDecodeOperationID: UInt64?
	public var lifecycleSerialTask: Task<Void, Never>?
	public var lifecycleOperationID: UInt64?
	public var activeOpenTask: Task<Void, Never>?
	public var nextLifecycleOperationID: UInt64 = 0
	public var generation = 0 {
		didSet {
			audioRender.revokeAudioMaintenancePermission()
			invalidateSourceWaitBudget()
			usefulPrimarySamples.removeAll()
			unresolvedPrimaryTransportFailure = nil
			renderedAudioOutput = nil
		}
	}
	public var seekFirstPacketLogged = true
	public struct PiPEventBindingToken: Equatable, Sendable {
		public let generation: UInt64
	}

	public var nextPiPEventBindingGeneration: UInt64 = 0
	public var activePiPEventBindingToken: PiPEventBindingToken?
	public var isAutomaticPiPEnabled = false
	public var activeOwnerGeneration: UInt64 = 0
	public var activeStartupTraceToken: MediaEngineTraceID?
	public var runtimeFaultedGeneration: Int?
	public var publishedRuntimeFaultGeneration: Int?
	public var observedPiPLeaseChangeHandler: (@MainActor @Sendable (Bool) -> Void)?
	public var pipNativeTransitionHandler: (@MainActor @Sendable (DemandPiPNativeTransition) -> Void)?
	public var pipRestoreRequestHandler: (@MainActor @Sendable (UInt64) -> Void)?
	public var nextPiPTransportOperationID: UInt64 = 0
	public struct PiPPresentationContinuitySnapshot: Equatable {
		public let sessionGeneration: UInt64
		public let ownerGeneration: UInt64
		public let bindingGeneration: UInt64
		public let mediaTime: TimeInterval
		public let displayClockSeconds: TimeInterval
		public let videoDecoderOpened: Bool
		public let presentationProgress: DemandPresentationProgressWitness
		public let rendererHealth: DemandPresentationHealth
	}

	public var pendingPiPPresentationSnapshot: PiPPresentationContinuitySnapshot?
	public var presentationProofHandler: (@MainActor @Sendable (DemandPresentationSample) -> Void)?
	public var hasObservedPiPLease = false
	public var videoDecoderOpened = false
	public var audioDecoderOpened = false
	public var lastVideoDecoderOpenError: String?
	public var lastAudioDecoderOpenError: String?
	public var lastAudioDecodeError: String?
	public var audioDecodePacketsSubmitted = 0
	public var audioDecodePCMFramesProduced = 0
	public let videoDecodeBurstLimit = 8
	public let audioDecodeBurstLimit = 64
	public static let audioPrimeNoPCMProgressBurstLimit = 4
	public let audioPCMTargetSeconds: TimeInterval = 4
	public let primeVideoContentBudget: TimeInterval = 0.5
	public let runtimePassThroughVideoContentHWM: TimeInterval = 1.0
	public let minTrackFillRoom: TimeInterval = 0.05
	public let supplyLowWaterFraction: TimeInterval = 0.5
	public let supplyStallBackoffNanos: UInt64 = 20_000_000
	public let pumpCallBudgetCapSeconds: TimeInterval = 1.0

	// MARK: - incremental ingest

	public let packetRelay = DemuxPacketRelay()
	public var relayDrainCount = 0
	public var videoStarvedSince: ContinuousClock.Instant?
	public var bufferingForVideoStarvation = false
	public let videoPixelFrameBudgetBytes: Int = 120 * 1024 * 1024
	public let minPassThroughVideoPackets = 4
	public let maxPassThroughVideoPacketsAbsolute = 16
	public let defaultVideoFrameWidth = 1920
	public let defaultVideoFrameHeight = 1080
	public var knownVideoFrameWidth = 0
	public var knownVideoFrameHeight = 0
	public var holdsPassThroughVideo = false
	public var videoEnqueueCap: TimeInterval?
	public let primeProgressLogInterval: TimeInterval = 0.5
	public var isBuffering = false {
		didSet { if isBuffering { invalidateSourceWaitBudget() } }
	}
	public struct SessionSeekTransaction {
		public private(set) var activeToken: MediaAudioSeekToken?
		public private(set) var prepared: MediaEngineSeekPreparation?
		public private(set) var isInFlight = false

		public mutating func begin(token: MediaAudioSeekToken) {
			activeToken = token
			prepared = nil
			isInFlight = true
		}

		public mutating func markPrepared(_ preparation: MediaEngineSeekPreparation) {
			guard activeToken == preparation.token else { return }
			prepared = preparation
		}

		public mutating func finishCommitGate() {
			isInFlight = false
		}

		public mutating func clear() {
			activeToken = nil
			prepared = nil
			isInFlight = false
		}
	}

	public struct AudioEOFDrainState {
		public var isDraining = false
		public var emptiedAt: ContinuousClock.Instant?
		public var playoutDeadline: ContinuousClock.Instant?
		public var wakeTask: Task<Void, Never>?

		public mutating func reset() {
			isDraining = false
			emptiedAt = nil
			playoutDeadline = nil
			wakeTask?.cancel()
			wakeTask = nil
		}
	}

	public var hasEmittedEnded = false
	public var demuxReachedEOF = false
	public var audioEOFDrain = AudioEOFDrainState()
	public var audioDrainingToEnd: Bool { audioEOFDrain.isDraining }
	public var seekTransaction = SessionSeekTransaction()
	public var isSeekInFlight: Bool { seekTransaction.isInFlight }
	public var pausedCaptureSeekPreparationReceipt: UUID?
	public var activeSeekToken: MediaAudioSeekToken? { seekTransaction.activeToken }
	public var preparedSeek: MediaEngineSeekPreparation? { seekTransaction.prepared }
	public var consecutiveVideoPresentErrorCount = 0

	public func beginSeekTransaction(token: MediaAudioSeekToken) {
		seekTransaction.begin(token: token)
		invalidateSourceWaitBudget()
		subtitlePCMTap?.notifyDiscontinuity(reason: .seek, targetPTS: nil)
	}

	public func clearSeekTransaction() {
		seekTransaction.clear()
	}
	public var outputMediaFloor: TimeInterval = 0 {
		didSet {
			(videoRender as? SampleBufferVideoRenderer)?.updateDemandPresentationFloor(outputMediaFloor)
		}
	}
	public var openDemuxAnchorSeconds: TimeInterval?
	public let outputMediaFloorEpsilon: TimeInterval = 1e-9
	public var videoDecodeFrontierPTS: TimeInterval?
	public var audioDecodeFrontierPTS: TimeInterval?

	public var staleVideoOutputRejectionCount = 0
	public var staleVideoOutputRejectionMinPTS: TimeInterval?
	public var staleVideoOutputRejectionMaxPTS: TimeInterval?

	public var isReady = false {
		didSet { if !isReady { invalidateSourceWaitBudget() } }
	}
	public var isPlaying = false {
		didSet {
			if !isPlaying {
				invalidateSourceWaitBudget()
			}
		}
	}
	public var activeSourceWaitBudget: MediaSourceWaitBudget?
	public var sourceObservationEpoch: UInt64 = 1
	public struct UsefulPrimarySample {
		public let acceptedAU: MediaSourceAcceptedAU
		public let acceptedAt: TimeInterval
		public let elapsed: TimeInterval
	}
	public var usefulPrimarySamples: [MediaTrackKind: [UsefulPrimarySample]] = [:]
	public var presentedVideoFrameCount = 0
	public var decodedVideoFrameCount = 0
	public var decodedVideoFPS: Double = 0
	public var presentedVideoFPS: Double = 0
	public var droppedPrerollVideoFrameCount = 0

	// MARK: Seek / resume-open fast preroll (task 10-03-demand-seek-long-preroll)

	public typealias VideoPrerollClassifierFactory = @Sendable (String?, Data) -> (any VideoPrerollSampleClassifying)?
	public let seekFastPrerollEnabled: Bool
	public let videoPrerollClassifierFactory: VideoPrerollClassifierFactory
	public var videoPrerollClassifier: (any VideoPrerollSampleClassifying)?
	public var videoPrerollClassifierDecoder: ObjectIdentifier?
	public var videoPrerollCodec: String?
	public var prerollBatchingActive = false
	public var activePrerollStats: SeekPrerollStats?
	public var activePrerollStatsGeneration: Int?
	public var prerollAnomalyBaseline: (decoder: ObjectIdentifier, counters: VideoDecodeAnomalyCounters)?
	public var lastPrerollStats: SeekPrerollStats?
	public var seekPhaseStopwatch: SeekPhaseStopwatch?
	public var pendingVideoFrameCount: Int { pendingVideoFrames.count }
	public var decodedAudioFrameCount = 0
	public var droppedPrerollAudioFrameCount = 0
	public var trimmedPrerollAudioSampleFrameCount = 0
	public var pulledAudioFrameCount = 0
	public var audioTimelineAdjustmentLogCount = 0
	public var audioDecodeTimingLogCount = 0
	public var videoLivenessContext: DemandVideoLivenessContext?
	public var videoLivenessDetector = DemandVideoSilentNoOutputDetector()
	public let videoLivenessPolicy = DemandVideoLivenessPolicy.provisional
	public var videoLivenessStartupUptime: TimeInterval = 0
	public var videoLivenessWindowIndex: UInt64 = 0
	public var videoLivenessPacketDurations = RollingTimeIntervalWindow()
	public var videoLivenessOutputPeriods = RollingTimeIntervalWindow()
	public var videoLivenessPTSProgress = DemandLivenessPTSProgress()
	public var pipeWindowVideoPacketsDequeued = 0
	public var pipeWindowVideoPacketsSubmitted = 0
	public var pipeWindowVideoInputSeconds = 0.0
	public var pipeWindowVideoBytesRead: Int64 = 0
	public var pipeWindowVideoPacketsIngested = 0
	public var pipeWindowVideoOutputFrames = 0
	public var pipeWindowVideoOutputPTSAdvanced = false
	public var pipeWindowVideoOutputPTSDelta: TimeInterval?
	public var pipeWindowVideoCallbacks = 0
	public var pipeWindowRendererAdmitted = 0
	public var pipeWindowRendererPTSAdvanced = false
	public var pipeWindowRendererBlocked = false
	public var pipeWindowRendererFailed = false
	public var insertedAudioTimelineGapSampleFrameCount: Int {
		audioTimelineBuffer.insertedGapFrameCount
	}
	public var droppedAudioTimelineOverlapSampleFrameCount: Int {
		audioTimelineBuffer.droppedOverlapFrameCount
	}
	public var bytesRead: Int64 = 0
	public var networkByteCounter = MediaNetworkByteCounter()
	public var totalVideoPacketsIngested = 0
	public var totalAudioPacketsIngested = 0
	public var totalVideoPacketsDequeued = 0
	public var totalVideoPacketsSubmitted = 0
	public var totalVideoInputContentSecondsConsumed: TimeInterval = 0
	public var totalVideoOutputPTSAdvanced = false

	public var pipeWindowStartUptime: TimeInterval = 0
	public var pipeWindowStartMediaTime: TimeInterval = 0
	public var pipeWindowDecodeFrames = 0
	public var pipeWindowPresentFrames = 0
	public var pipeWindowPresentCalls = 0
	public var pipeWindowPumps = 0
	public var pipeWindowParks = 0
	public var pipeWindowWakes = 0
	public var pipeWindowNotDue = 0
	public var pipeWindowNotReady = 0

	public var pipeStickyFields: [String: String] = [:]
	public var pipeWindowIndex = 0
	public var wasCapturingLastWindow = false
	public var lastAudioCallbackCount = 0
	public var lastAudioRenderedFrameCount = 0

	public var flowIngestV = FlowGapStage()
	public var flowIngestA = FlowGapStage()
	public var flowDecInV = FlowGapStage()
	public var flowDecOutV = FlowGapStage()
	public var flowPresentV = FlowGapStage()
	public var flowClock = FlowGapStage()
	public var flowPCM = FlowGapStage()
	public var flowWindowMaxPacketAgeMs = 0
	public var flowWindowMaxDecodeMs = 0
	public var flowLastIngestVideoPTS: TimeInterval = -1
	public var flowLastIngestAudioPTS: TimeInterval = -1
	public var lastPresentBurstLogAt: TimeInterval = 0
	public let flowStallThresholdMs = 700

	public var usesSyntheticSilenceClock: Bool {
		!hasAudioTrack && audioRender.reportsRenderedContent
	}

	public var drivesAudioClockPipeline: Bool {
		(hasAudioTrack && audioDecoderOpened) || usesSyntheticSilenceClock
	}

	public var usesAudioMasterForVideo: Bool {
		drivesAudioClockPipeline
	}

	public var mediaTime: TimeInterval { clock.mediaTime }
	public var runtimeGeneration: UInt64 { UInt64(max(0, generation)) }
	public var duration: TimeInterval { clock.duration }
	public var unresolvedPrimaryTransportFailure: StreamTransportFailure?
	public struct RenderedAudioOutput {
		public let sessionGeneration: UInt64
		public let ownerGeneration: UInt64
		public let position: TimeInterval
	}
	public var renderedAudioOutput: RenderedAudioOutput?

	public var cachedVideoRunway: MediaCachedTrackContentAhead = .empty
	public var cachedAudioRunway: MediaCachedTrackContentAhead = .empty
	public var cachedRunwayEpoch: UInt64 = 0
	public var multiConnectionQuiet = false
	public let multiConnectionQuietGate = MultiConnectionQuietGate()
	public var hasMultiConnectionHelpers = false
	public var lastMultiConnectionPlaybackPosition: TimeInterval?
	public let helperTelemetry = MultiConnectionTelemetryRefresh()

	public var equalizerConfiguration: PlayerEqualizerConfiguration {
		get { audioRender.equalizerConfiguration }
		set { audioRender.equalizerConfiguration = newValue }
	}
	public var equalizerStatus: PlayerEqualizerStatus { audioRender.equalizerStatus }
	public var videoEnhancementConfiguration: VideoEnhancementConfiguration {
		get { (videoRender as? SampleBufferVideoRenderer)?.videoEnhancementConfiguration ?? .disabled }
		set { (videoRender as? SampleBufferVideoRenderer)?.videoEnhancementConfiguration = newValue }
	}
	public var videoEnhancementTelemetry: VideoEnhancementTelemetry {
		(videoRender as? SampleBufferVideoRenderer)?.videoEnhancementTelemetry
			?? VideoEnhancementTelemetry()
	}
	public var audioMaintenanceAdmission: (@MainActor () -> AudioMaintenancePermit?)? {
		didSet { audioRender.revokeAudioMaintenancePermission() }
	}
	public func revokeAudioMaintenancePermission() { audioRender.revokeAudioMaintenancePermission() }

	public func admitAudioMaintenanceResume() -> AudioMaintenancePermit? {
		guard isReady, isPlaying, !hasEmittedEnded,
			  runtimeFaultedGeneration != generation, activeOwnerGeneration != 0 else { return nil }
		if isVideoLaneWarmSuspended {
			guard let token = activeVideoSuspendToken,
				  token.sessionGeneration == runtimeGeneration,
				  token.ownerGeneration == activeOwnerGeneration else { return nil }
		}
		return audioMaintenanceAdmission?()
	}

	public var playbackRate: Float {
		get { clock.playbackRate }
		set {
			let previousRate = clock.playbackRate
			clock.setPlaybackRate(newValue)
			updateMultiConnectionPlayback()
			audioRender.playbackRate = newValue
			playbackRateRevision &+= 1
			if playbackRateRevision == 0 { playbackRateRevision = 1 }
			if !admitsSourceWaitBudget {
				invalidateSourceWaitBudget()
			} else if newValue > previousRate, let reserve = pipelineRunway {
				let now = ProcessInfo.processInfo.systemUptime
				activeSourceWaitBudget?.tighten(
					reserve: reserve, rate: newValue,
					sampledAt: now, usefulLatency: usefulPrimaryLatency(at: now)
				)
			}
			if var hold = activeWarmVideoImageHold {
				hold.rateRevision = playbackRateRevision
				activeWarmVideoImageHold = hold
			}
			if isReady {
				applyPipelineDemand()
				requestSupplyWake()
				scheduleAudioDecodeIfNeeded()
			}
		}
	}

	public var effectiveDisplayRate: Float {
		guard isPlaying, !isBuffering, !isSeekInFlight, !isVideoLaneWarmSuspended else { return 0 }
		if drivesAudioClockPipeline {
			switch audioRender.outputAvailability {
			case .available, .fillOnly: break
			case .stopped, .pending, .unavailable: return 0
			}
		}
		return max(0, clock.playbackRate)
	}

	public var audioPresentationMediaTime: TimeInterval {
		sampleAudioPresentation().mediaTime
	}

	public func sampleAudioPresentation() -> MediaAudioPresentationSnapshot {
		MediaAudioPresentationSnapshot(
			contentTime: clock.mediaTime,
			timing: drivesAudioClockPipeline ? audioRender.presentationTiming : .logical
		)
	}

	public var videoPresentationDueTime: TimeInterval {
		audioPresentationMediaTime + videoPresentLeadSeconds
	}

	public var videoHost: UIViewController { videoRender.hostViewController }

	public var lastPresentNotReadyLogAt: TimeInterval = 0
	public var presentFeedArmed = false

	public func renderedAudioOutputPosition(ownerGeneration: UInt64) -> TimeInterval? {
		guard isReady, isPlaying, !isSeekInFlight,
			  audioRender.outputAvailability == .available,
			  let output = renderedAudioOutput,
			  output.sessionGeneration == runtimeGeneration, output.ownerGeneration == ownerGeneration,
			  activeOwnerGeneration == ownerGeneration else { return nil }
		return output.position
	}

	public func transportEngineError(_ error: any Error, stage: StreamTransportFailure.Stage) -> MediaEngineError {
		if let failure = StreamTransportFailure.preserving(error, stage: stage) {
			return .transportFailed(failure.stamped(backend: activeOwnerGeneration, session: runtimeGeneration))
		}
		return error as? MediaEngineError ?? .demuxFailed(error.localizedDescription)
	}

	public func retainedPipelineHealth(
		backendGeneration: UInt64
	) -> RetainedPipelineHealth {
		guard activeOwnerGeneration == backendGeneration else {
			return RetainedPipelineHealth(
				backendGeneration: activeOwnerGeneration,
				state: .requiresRecovery(.staleGeneration)
			)
		}
		guard isReady, runtimeFaultedGeneration == nil else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.transportNotReady)
			)
		}
		guard !isBuffering else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.transportNotReady)
			)
		}
		guard !hasEmittedEnded else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.terminal)
			)
		}
		guard !isSeekInFlight else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.seekInFlight)
			)
		}
		guard videoDecoderOpened, !hasAudioTrack || audioDecoderOpened else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.missingResources)
			)
		}
		guard isPlaying else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .pausedReady
			)
		}
		guard supplyLoopTask != nil, !drivesAudioClockPipeline || audioRender.isRunning else {
			return RetainedPipelineHealth(
				backendGeneration: backendGeneration,
				state: .requiresRecovery(.missingProducer)
			)
		}
		return RetainedPipelineHealth(
			backendGeneration: backendGeneration,
			state: .playingWithProducer
		)
	}

	public init(
		demux: any MediaDemuxing,
		videoDecoder: any MediaVideoDecoding,
		videoDecoderFactory: (@MainActor @Sendable () -> any MediaVideoDecoding)? = nil,
		audioDecoder: any MediaAudioDecoding,
		videoRender: any MediaVideoPresentation,
		audioRender: any MediaAudioRendering,
		warmVideoPreparationDeadline: Duration = .seconds(5),
		seekFastPreroll: Bool,
		videoPrerollClassifierFactory: @escaping VideoPrerollClassifierFactory,
		diagnostics: any MediaEngineDiagnostics,
		tracing: any MediaEngineTracing
	) {
		self.tracing = tracing
		self.diagnostics = diagnostics
		self.seekFastPrerollEnabled = seekFastPreroll
		self.videoPrerollClassifierFactory = videoPrerollClassifierFactory
		self.demux = demux
		self.warmVideoPreparationDeadline = warmVideoPreparationDeadline
		self.warmPreparationTransaction = WarmPreparationTransaction(
			progressWindow: warmVideoPreparationDeadline, directWindow: Self.warmVideoDirectWallLimit,
			diagnostics: diagnostics
		)
		self.videoDecoder = videoDecoder
		self.videoDecoderFactory = videoDecoderFactory
		self.audioDecoder = audioDecoder
		self.videoRender = videoRender
		self.audioRender = audioRender
		audioRender.audioMaintenanceAdmission = { [weak self] in self?.admitAudioMaintenanceResume() }
		audioRender.setOutputStateChangeHandler { [weak self] in self?.audioOutputStateDidChange() }
		self.packetRelay.setWake { [weak self] in
			Task { @MainActor [weak self] in
				self?.drainRelayedPackets()
			}
		}
	}

	public func open(_ request: MediaOpenRequest) async {
		pausedCaptureSeekPreparationReceipt = nil
		helperTelemetry.invalidate(.parked)
		multiConnectionQuietGate.setParked(true)
		cancelWarmVideoImageHoldRefresh()
		supersedeWarmVideoPreparationRun()
		cancelPausedRunwayRefresh()
		cancelSupplyLoop()
		cancelDecode()
		clearPiPEventSource()
		generation &+= 1
		let gen = generation
		stopPipeline(emitPaused: false)
		retireCurrentVideoDecoderWithoutWaiting()

		activeOpenTask?.cancel()
		activeOpenTask = nil
		nextLifecycleOperationID &+= 1
		let operationID = nextLifecycleOperationID
		let predecessor = lifecycleSerialTask
		let operation = Task { @MainActor [weak self] in
			await predecessor?.value
			guard let self,
				  !Task.isCancelled,
				  self.isCurrentGeneration(gen) else {
				return
			}
			defer { self.finishLifecycleOperation(operationID, isOpen: true) }
			await self.performOpen(request, generation: gen)
		}
		lifecycleOperationID = operationID
		lifecycleSerialTask = operation
		activeOpenTask = operation
		await operation.value
	}

	public func performOpen(_ request: MediaOpenRequest, generation gen: Int) async {
		await closeEngineResources()
		guard isCurrentGeneration(gen), !Task.isCancelled else { return }

		multiConnectionQuietGate.setParked(false)
		hasMultiConnectionHelpers = !request.alternateVideoURLs.isEmpty || !request.alternateAudioURLs.isEmpty
		lastMultiConnectionPlaybackPosition = nil
		helperTelemetry.invalidate(hasMultiConnectionHelpers ? .pending : .notConfigured)
		activeOwnerGeneration = request.ownerGeneration
		activeStartupTraceToken = request.startupTraceToken
		runtimeFaultedGeneration = nil
		publishedRuntimeFaultGeneration = nil
		bindPiPEventSource()
		setPresentationProofHandler(presentationProofHandler)
		clock.reset(start: request.startPosition, duration: 0)
		clock.setPlaybackRate(request.preferredRate)
		audioRender.playbackRate = request.preferredRate
		let hwm = max(request.packetQueueHighWater, 2)
		videoPacketQueue = ContentSecondQueue(
			highWater: hwm,
			lowWater: max(hwm * 0.2, 0.5)
		)
		audioPacketQueue = ContentSecondQueue(
			highWater: hwm,
			lowWater: max(hwm * 0.2, 0.5)
		)
		videoPackets = []
		audioPackets = []
		residualVideoPackets = []
		residualAudioPackets = []
		resetCachedRunway()
		resetVideoContinuationState()
		clearPendingVideoFrames()
		clearPendingPCM()
		subtitlePCMTap?.notifyDiscontinuity(reason: .streamReset, targetPTS: request.startPosition)
		pendingPiPPresentationSnapshot = nil
		resetOutputMediaFloor(to: request.startPosition)
		if outputMediaFloor > outputMediaFloorEpsilon {
			beginPrerollStats(context: .open, generation: gen)
		} else {
			activePrerollStats = nil
			activePrerollStatsGeneration = nil
		}
		hasAudioTrack = request.audioURL != nil
		isReady = false
		isPlaying = false
		isBuffering = false
		hasEmittedEnded = false
		demuxReachedEOF = false
		audioEOFDrain.reset()
		clearSeekTransaction()
		consecutiveVideoPresentErrorCount = 0
		videoDecoderOpened = false
		videoDecoderRepairAttempted = false
		audioDecoderOpened = false
		lastVideoDecoderOpenError = nil
		lastAudioDecoderOpenError = nil
		lastAudioDecodeError = nil
		audioDecodePacketsSubmitted = 0
		audioDecodePCMFramesProduced = 0
		resetSessionCounters()
		let openNetworkCounter = networkByteCounter
		resetVideoLivenessState(resetStartup: true)
		resetFlowGapTracking()
		resetDisplayTimeline(to: clock.mediaTime)

		tracing.mark(.demandOpenStarted, token: request.startupTraceToken)
		diagnostics.log(
			"[PathA] session open video=\(request.videoURL.host ?? "?") " +
			"audio=\(request.audioURL?.host ?? "none") start=\(String(format: "%.1f", request.startPosition)) " +
			"hwm=\(String(format: "%.0f", hwm))s " +
			"primeV=\(String(format: "%.1f", primeVideoContentBudget))s " +
			"launchA=\(String(format: "%.3f", requiredAudioLaunchContentSeconds))s " +
			"pixelBudgetMB=\(videoPixelFrameBudgetBytes / (1024 * 1024))"
		)

		do {
			await demux.setPacketRelay(packetRelay)
			await demux.setMultiConnectionQuiet(multiConnectionQuiet)
			var demuxRequest = request
			demuxRequest.multiConnectionQuietGate = multiConnectionQuietGate
			demuxRequest.networkByteCounter = openNetworkCounter
			try await demux.open(demuxRequest)
			tracing.mark(.demandDemuxOpenDone, token: request.startupTraceToken)
			guard isCurrentGeneration(gen) else { return }
			let anchor = await demux.initialOpenAnchorSeconds
			openDemuxAnchorSeconds = anchor
			var effectiveStartPosition = request.startPosition
			if let maxLead = request.snapToKeyframeMaxLead,
			   let anchor,
			   request.startPosition > DemandDASHRouteResume.minimumPosition,
			   request.startPosition >= anchor,
			   request.startPosition - anchor <= maxLead {
				effectiveStartPosition = anchor
				clock.reset(start: anchor, duration: 0)
				resetOutputMediaFloor(to: anchor)
				resetDisplayTimeline(to: anchor)
				subtitlePCMTap?.notifyDiscontinuity(reason: .streamReset, targetPTS: anchor)
				activePrerollStats = nil
				activePrerollStatsGeneration = nil
				diagnostics.log(
					"[PathA] history resume snapped to keyframe target=\(String(format: "%.2f", request.startPosition))s " +
					"anchor=\(String(format: "%.2f", anchor))s"
				)
			}
			let demuxProvidesAudio = await demux.providesAudioTrack
			videoContinuityTopology = await demux.videoContinuityTopology
			hasAudioTrack = request.audioURL != nil || demuxProvidesAudio
			await openVideoDecoderIfNeeded(expectedGeneration: gen)
			guard isCurrentGeneration(gen) else { return }
			await openAudioDecoderIfNeeded()
			guard isCurrentGeneration(gen) else { return }
			Task { [weak self] in
				guard let self, self.isCurrentGeneration(gen) else { return }
				self.audioRender.prewarmHardwareGraph()
			}
			let d = await demux.duration
			clock.setDuration(d)
			if !hasAudioTrack {
				audioTimelineBuffer.configureSyntheticSilence(
					enabled: audioRender.reportsRenderedContent,
					startPTS: effectiveStartPosition,
					duration: d
				)
				diagnostics.log(
					"[PathA] video-only stream configured syntheticSilence=" +
					"\(audioRender.reportsRenderedContent ? 1 : 0) duration=\(String(format: "%.1f", d))s"
				)
			}
			updatePiPPlaybackState()
			let priming = try await primeOpenLaunchReserve(generation: gen)
			guard isCurrentGeneration(gen) else { return }
			let primingFailure: (SeekPrimingFailure, SeekPrimingGate)?
			switch priming {
			case .superseded:
				return
			case .ready(let gate):
				primingFailure = nil
				if gate.passCount > 1 {
					diagnostics.log(
						"[PathA] open priming completed after \(gate.passCount) " +
						"passes: \(gate.diagnosticSummary)"
					)
				}
			case .failed(let failure, let gate):
				primingFailure = (failure, gate)
			}
			logPrerollSuppression(context: "open")
			finishPrerollStats(generation: gen, token: nil)
			if let fault = await decoderReadinessFault(generation: gen) {
				guard isCurrentGeneration(gen) else { return }
				diagnostics.log("[PathA] open fails closed: \(fault)")
				onEvent?(.failed(.decodeFailed(fault)))
				return
			}
			guard isCurrentGeneration(gen) else { return }
			let readiness = launchReadiness
			guard readiness.video, readiness.audio else {
				if diagnostics.isCapturing {
					let audioDiagnostics = await audioDecoder.decodeDiagnostics()
					guard isCurrentGeneration(gen) else { return }
					diagnostics.log(
						"[PathA] launch reserve unavailable " +
						"video=\(readiness.video ? 1 : 0) audio=\(readiness.audio ? 1 : 0) " +
						"hasAudio=\(hasAudioTrack ? 1 : 0) " +
						"vOpen=\(videoDecoderOpened ? 1 : 0) aOpen=\(audioDecoderOpened ? 1 : 0) " +
						"pendingV=\(pendingVideoFrames.count) " +
						"pcm=\(String(format: "%.3f", pendingAudioContentSeconds)) " +
						"launchA=\(String(format: "%.3f", requiredAudioLaunchContentSeconds)) " +
						"vQ=\(String(format: "%.3f", videoPacketQueue.contentSeconds)) " +
						"aQ=\(String(format: "%.3f", audioPacketQueue.contentSeconds)) " +
						"vRes=\(residualVideoPackets.count) aRes=\(residualAudioPackets.count) " +
						"eof=\(demuxReachedEOF ? 1 : 0) " +
						"audioStatus=\(audioDiagnostics.status.rawValue) " +
						"audioOSStatus=\(audioDiagnostics.converterStatus.map(String.init) ?? "-") " +
						"audioCB=\(audioDiagnostics.inputCallbackRequests) " +
						"audioWait=\(audioDiagnostics.inputCallbackAskedForMore ? 1 : 0) " +
						"audioPendAU=\(audioDiagnostics.pendingAccessUnits) " +
						"audioErr=\(lastAudioDecodeError == nil ? 0 : 1) " +
						"audioPacketsSubmitted=\(audioDecodePacketsSubmitted) " +
						"audioFramesProduced=\(audioDecodePCMFramesProduced) " +
						"priming=\(primingFailure.map { "\($0.0.rawValue) \($0.1.diagnosticSummary)" } ?? "ready")"
					)
				}
				publishRuntimeFault(
					launchReserveFault(
						videoReady: readiness.video,
						audioReady: readiness.audio,
						primingFailure: primingFailure?.0
					),
					generation: gen,
					mayBeLocalPresentationDebt: false
				)
				return
			}
			isReady = true
			videoLivenessStartupUptime = ProcessInfo.processInfo.systemUptime
			diagnostics.log({
				let maxV = maxPassThroughVideoPackets()
				let frameBytes = estimatedVideoFrameBytes()
				return "[PathA] prime done vPkts=\(videoPacketCount) aPkts=\(audioPacketCount) " +
					"vDepth=\(String(format: "%.2f", videoPacketQueue.contentSeconds))s " +
					"aDepth=\(String(format: "%.2f", audioPacketQueue.contentSeconds))s " +
					"pendingV=\(pendingVideoFrameCount) pcm=\(String(format: "%.2f", pendingAudioContentSeconds))s " +
					"decodedV=\(decodedVideoFrameCount) duration=\(String(format: "%.1f", d))s " +
					"cap video packets \(maxV) (≈\(frameBytes * maxV / (1024 * 1024))MB)" +
					(holdsPassThroughVideo ? " passThrough=1" : "")
			}())
			tracing.mark(.demandPrimeDone, token: request.startupTraceToken)
			onEvent?(.ready(duration: d))
		} catch {
			guard isCurrentGeneration(gen) else { return }
			onEvent?(.failed(transportEngineError(error, stage: .mediaOpen)))
		}
	}

	public func play() {
		guard isReady else { return }
		if hasEmittedEnded, clock.isAtEnd { return }
		guard !isVideoLaneWarmSuspended,
			  !isPreparingWarmVideoLane,
			  terminalVideoPreparationFailure == nil else {
			diagnostics.log(
				"[PathA][continuation] generic play ignored while video lane is owned"
			)
			return
		}
		multiConnectionQuietGate.setParked(false)
		cancelPausedRunwayRefresh()
		isPlaying = true
		isBuffering = false
		updateMultiConnectionPlayback()
		resetVideoLivenessState(resetStartup: false)
		resetFlowGapTracking()
		updatePiPPlaybackState()
		diagnostics.log(
			"[PathA] session play start mediaTime=\(String(format: "%.2f", clock.mediaTime)) " +
			"rate=\(String(format: "%.2f", clock.playbackRate)) " +
			"vPkts=\(videoPacketCount) aPkts=\(audioPacketCount) " +
			"pcm=\(String(format: "%.2f", pendingAudioContentSeconds))s"
		)
		onEvent?(.playing)
		tracing.mark(.demandPlayStarted, token: activeStartupTraceToken)
		startAudioRenderIfNeeded(reconcileAuthorizedOutput: true)
		tracing.mark(.demandAudioGraphReady, token: activeStartupTraceToken)
		applyPipelineDemand()
		resetPipeInstrumentWindow()
		armPresentFeedIfNeeded()
		presentDueVideoFrames()
		startSupplyLoop()
		scheduleVideoDecodeIfNeeded()
		scheduleAudioDecodeIfNeeded()
		if !hasAudioTrack, !drivesAudioClockPipeline {
			startVideoTailDrainIfNeeded()
		}
	}

	public func resumeAudioWhileVideoSuspended(_ token: DemandVideoSuspendToken) -> Bool {
		guard isReady, !hasEmittedEnded, isVideoLaneWarmSuspended,
			  activeVideoSuspendToken == token,
			  token.sessionGeneration == runtimeGeneration,
			  token.ownerGeneration == activeOwnerGeneration else { return false }
		cancelPausedRunwayRefresh()
		isPlaying = true
		isBuffering = false
		resetFlowGapTracking()
		updatePiPPlaybackState()
		onEvent?(.playing)
		startAudioRenderIfNeeded(reconcileAuthorizedOutput: true)
		applyPipelineDemand()
		startSupplyLoop()
		scheduleAudioDecodeIfNeeded()
		return true
	}

	public func pause() {
		let wasSeekingAtEntry = isSeekInFlight
		revokeAudioMaintenancePermission()
		helperTelemetry.invalidateKeepingValue()
		cancelWarmVideoImageHoldRefresh()
		activeWarmVideoImageHold = nil
		if !isVideoLaneWarmSuspended {
			activeVideoSuspendToken = nil
		}
		if isSeekInFlight {
			generation &+= 1
			if let token = activeSeekToken {
				audioRender.abortSeekTransition(token)
			}
			discardSeekPreparedContent()
			clearSeekTransaction()
		}
		audioEOFDrain.reset()
		isPlaying = false
		isBuffering = false
		resetVideoLivenessState(resetStartup: false)
		resetFlowGapTracking()
		updatePiPPlaybackState()
		disarmPresentFeed()
		applyDisplayPlayback(rate: 0)
		if isReady, videoDecoderOpened, !hasEmittedEnded, !wasSeekingAtEntry,
		   pausedCaptureSeekPreparationReceipt == nil,
		   !isVideoLaneWarmSuspended, !isPreparingWarmVideoLane,
		   !hasObservedPiPLease {
			(videoRender as? SampleBufferVideoRenderer)?.capturePausedPresentationImage()
		}
		if wasSeekingAtEntry {
			audioRender.stop()
		} else {
			audioRender.pause()
		}
		cancelSupplyLoop()
		cancelDecode()
		onEvent?(.paused)
		startPausedRunwayRefreshIfNeeded()
	}

	public func parkForReuse() -> Bool {
		guard isReady, !isSeekInFlight, !hasEmittedEnded,
			  !isVideoLaneWarmSuspended, !isPreparingWarmVideoLane,
			  activeWarmVideoImageHold == nil,
			  runtimeFaultedGeneration == nil else {
			return false
		}
		helperTelemetry.invalidate(.parked)
		multiConnectionQuietGate.setParked(true)
		isPlaying = false
		isBuffering = false
		resetVideoLivenessState(resetStartup: false)
		resetFlowGapTracking()
		updatePiPPlaybackState()
		disarmPresentFeed()
		applyDisplayPlayback(rate: 0)
		audioRender.pause()
		cancelPausedRunwayRefresh()
		cancelSupplyLoop()
		cancelDecode()
		let parkedGeneration = generation
		nextLifecycleOperationID &+= 1
		let operationID = nextLifecycleOperationID
		let predecessor = lifecycleSerialTask
		let operation = Task { @MainActor [weak self] in
			await predecessor?.value
			guard let self else { return }
			defer { self.finishLifecycleOperation(operationID, isOpen: false) }
			guard self.isCurrentGeneration(parkedGeneration),
				  !self.isPlaying else { return }
			await self.demux.retireLiveStreams()
		}
		lifecycleOperationID = operationID
		lifecycleSerialTask = operation
		return true
	}

	public func adoptOwnerGeneration(_ generation: UInt64) {
		pausedCaptureSeekPreparationReceipt = nil
		(videoRender as? SampleBufferVideoRenderer)?.retireNonWarmPresentationImage()
		revokeAudioMaintenancePermission()
		let releasedImageHold = activeWarmVideoImageHold != nil
		cancelWarmVideoImageHoldRefresh()
		activeWarmVideoImageHold = nil
		if releasedImageHold {
			clearVideoTrackQueues()
			resetCachedRunway(video: true, audio: false)
			videoRender.flush()
			if !isVideoLaneWarmSuspended {
				activeVideoSuspendToken = nil
			}
		}
		activeOwnerGeneration = generation
		if releasedImageHold { requestSupplyWake() }
	}

	public func stop() {
		pausedCaptureSeekPreparationReceipt = nil
		helperTelemetry.invalidate(.parked)
		multiConnectionQuietGate.setParked(true)
		cancelPausedRunwayRefresh()
		cancelSupplyLoop()
		cancelDecode()
		disarmPresentFeed()
		clearPiPEventSource()
		pendingPiPPresentationSnapshot = nil
		activeOpenTask?.cancel()
		activeOpenTask = nil
		generation &+= 1
		activeOwnerGeneration = 0
		activeStartupTraceToken = nil
		runtimeFaultedGeneration = nil
		publishedRuntimeFaultGeneration = nil
		clearSeekTransaction()
		consecutiveVideoPresentErrorCount = 0
		retireCurrentVideoDecoderWithoutWaiting()
		stopPipeline(emitPaused: false)
		videoDecoderOpened = false
		audioDecoderOpened = false
		isBuffering = false
		hasEmittedEnded = false
		demuxReachedEOF = false
		audioEOFDrain.reset()
		resetSessionCounters()
		resetVideoContinuationState()
		resetVideoLivenessState(resetStartup: true)
		resetFlowGapTracking()
		resetOutputMediaFloor(to: 0)
		clearPendingVideoFrames()
		clearPendingPCM()
		subtitlePCMTap?.notifyDiscontinuity(reason: .sessionStopped, targetPTS: nil)
		enqueueResourceClose()
		videoRender.invalidate()
		clock.reset()
		clearDisplayOutputContinuity()
		isReady = false
	}

	private func resetSessionCounters() {
		holdsPassThroughVideo = false
		knownVideoFrameWidth = 0
		knownVideoFrameHeight = 0
		videoEnqueueCap = nil
		presentedVideoFrameCount = 0
		decodedVideoFrameCount = 0
		decodedVideoFPS = 0
		presentedVideoFPS = 0
		decodedAudioFrameCount = 0
		pulledAudioFrameCount = 0
		bytesRead = 0
		networkByteCounter = MediaNetworkByteCounter()
		totalVideoPacketsIngested = 0
		totalAudioPacketsIngested = 0
		totalVideoPacketsDequeued = 0
		totalVideoPacketsSubmitted = 0
		totalVideoInputContentSecondsConsumed = 0
		totalVideoOutputPTSAdvanced = false
	}

	private func closeEngineResources() async {
		await demux.close()
		retireCurrentVideoDecoderWithoutWaiting()
		await audioDecoder.close()
	}

	private func enqueueResourceClose() {
		nextLifecycleOperationID &+= 1
		let operationID = nextLifecycleOperationID
		let predecessor = lifecycleSerialTask
		let operation = Task { @MainActor [weak self] in
			await predecessor?.value
			guard let self else { return }
			defer { self.finishLifecycleOperation(operationID, isOpen: false) }
			await self.closeEngineResources()
		}
		lifecycleOperationID = operationID
		lifecycleSerialTask = operation
	}

	private func finishLifecycleOperation(_ operationID: UInt64, isOpen: Bool) {
		guard lifecycleOperationID == operationID else { return }
		lifecycleOperationID = nil
		lifecycleSerialTask = nil
		if isOpen {
			activeOpenTask = nil
		}
	}

	public func isCurrentGeneration(_ gen: Int) -> Bool {
		gen == generation && runtimeFaultedGeneration != gen
	}

	public static func isExpectedCancelledPumpExit(
		_ error: MediaEngineError,
		taskWasCancelled: Bool
	) -> Bool {
		guard taskWasCancelled else { return false }
		if case .stopped = error { return true }
		return false
	}

	public func publishRuntimeFault(
		_ fault: MediaRuntimeFault,
		generation gen: Int,
		mayBeLocalPresentationDebt: Bool = true
	) {
		guard gen == generation,
			  publishedRuntimeFaultGeneration != gen else { return }
		if let orphanedEngineGeneration = warmPreparationTransaction.orphan?.engineGeneration,
		   orphanedEngineGeneration == gen {
			return
		}
		let isLocalSuspendedVideoFault = mayBeLocalPresentationDebt && DemandVideoFaultLocalityPolicy
			.isLocalPresentationDebt(
				subsystem: fault.subsystem,
				videoLaneIsWarmSuspended: isVideoLaneWarmSuspended,
				hasObservedPiPLease: hasObservedPiPLease,
				appIsBackgrounded: videoLivenessContext?.appState == .background
			)
		if isLocalSuspendedVideoFault {
			guard suspendedVideoFault == nil else { return }
			let owningWarmAttempt = warmVideoPreparationLedger.currentAttempt.flatMap {
				isPreparingWarmVideoLane && isCurrentWarmVideoPreparationAttempt($0) ? $0 : nil
			}
			suspendedVideoFault = fault
			cancelVideoDecode(clearHandle: false)
			if fault.subsystem == .videoDecoder {
				videoDecoderOpened = false
				videoDecoderRepairAttempted = false
				diagnostics.log(
					"[PathA][continuation] video decoder closed under PiP lease " +
						"vbuf=n/a queued=\(videoPackets.count) " +
						"pending=\(pendingVideoFrames.count) source-reopen=0"
				)
			}
			if let attempt = owningWarmAttempt {
				diagnostics.log(
					"[PathA][continuation] warm attempt fault " +
					"token=\(attempt.token.generation) attempt=\(attempt.id) " +
					"stage=\(fault.stage.rawValue) " +
					"class=\(fault.classification.rawValue)"
				)
				return
			}
			let stamped = fault.stamped(
				sessionGeneration: UInt64(max(0, gen)),
				ownerGeneration: activeOwnerGeneration
			)
			diagnostics.log(
				"[PathA][continuation] suspended video debt " +
				"stage=\(stamped.stage.rawValue) class=\(stamped.classification.rawValue) " +
				"session=\(stamped.sessionGeneration)"
			)
			onEvent?(.runtimeFault(stamped))
			return
		}
		let pictureHandoff: RuntimeFaultPictureHandoff? =
			mayBeLocalPresentationDebt && isReady && activeOwnerGeneration != 0
				&& (fault.subsystem == .videoDecoder || fault.subsystem == .videoRenderer)
				&& fault.recoverability.isAutomatic
				&& !isSeekInFlight && pausedCaptureSeekPreparationReceipt == nil
				&& !isVideoLaneWarmSuspended && !isPreparingWarmVideoLane
				&& !hasObservedPiPLease ? .currentVideoFault : nil
		publishedRuntimeFaultGeneration = gen
		runtimeFaultedGeneration = gen
		cancelPausedRunwayRefresh()
		cancelSupplyLoop()
		cancelDecode()
		disarmPresentFeed()
		isPlaying = false
		isBuffering = false
		isReady = false
		stopPipeline(emitPaused: false, pictureHandoff: pictureHandoff)
		let stamped = fault.stamped(
			sessionGeneration: UInt64(max(0, gen)),
			ownerGeneration: activeOwnerGeneration
		)
		diagnostics.log(
			"[PathA] runtime fault subsystem=\(stamped.subsystem.rawValue) " +
			"stage=\(stamped.stage.rawValue) class=\(stamped.classification.rawValue) " +
			"recovery=\(stamped.recoverability.rawValue) " +
			"session=\(stamped.sessionGeneration) owner=\(stamped.ownerGeneration) " +
			stamped.diagnostics.summary
		)
		onEvent?(.runtimeFault(stamped))
	}

	public var hasLocalPresentationFault: Bool {
		suspendedVideoFault != nil
			&& runtimeFaultedGeneration == nil
			&& isReady
			&& (isPlaying || isVideoLaneWarmSuspended)
	}

	public func setScaleMode(_ mode: VideoScaleMode) {
		videoRender.setScaleMode(mode)
	}

	public func setPresentationCornerRadius(_ radius: CGFloat) {
		videoRender.setPresentationCornerRadius(radius)
	}

	public func setAudioVolume(_ volume: Float) {
		audioRender.volume = max(0, min(volume, 1))
	}

	public func setAudioMuted(_ muted: Bool) {
		audioRender.isMuted = muted
	}

	public func setSubtitlePCMTap(_ tap: AudioPCMSubtitleTap?) {
		if let previous = subtitlePCMTap, previous !== tap {
			previous.setOnStreamActivated(nil)
		}
		subtitlePCMTap = tap
		guard let tap else { return }
		tap.setOnStreamActivated { [weak supply = audioTimelineBuffer] activatedTap in
			guard let supply else { return }
			let chunks = supply.snapshotUnreadMonoChunks(maxSeconds: 12.0)
			if !chunks.isEmpty {
				activatedTap.seedChunks(chunks)
			}
		}
		if tap.isActive {
			let chunks = audioTimelineBuffer.snapshotUnreadMonoChunks(maxSeconds: 12.0)
			if !chunks.isEmpty {
				tap.seedChunks(chunks)
			}
		}
	}

	public var audioOutputAvailability: MediaAudioOutputAvailability { audioRender.outputAvailability }

	public func setAudioOutputStateChangeHandler(_ handler: (@MainActor () -> Void)?) {
		audioOutputStateChangeHandler = handler
	}

	public func reconcileAudioOutputForAuthorizedPlayback() -> Bool {
		guard isReady, isPlaying, !hasEmittedEnded,
			  runtimeFaultedGeneration != generation,
			  !isSeekInFlight, activeSeekToken == nil, preparedSeek == nil else { return false }
		startAudioRenderIfNeeded(reconcileAuthorizedOutput: true)
		return true
	}

	private func audioOutputStateDidChange() {
		audioOutputStateChangeHandler?()
		guard isReady, !hasEmittedEnded,
			  runtimeFaultedGeneration != generation,
			  !isSeekInFlight, activeSeekToken == nil, preparedSeek == nil,
			  !isVideoLaneWarmSuspended, !isPreparingWarmVideoLane else { return }
		let rate = effectiveDisplayRate
		applyDisplayPlayback(rate: rate)
		if rate > 0, effectiveDisplayRate > 0 { presentDueVideoFrames() }
	}

	private enum RuntimeFaultPictureHandoff {
		case currentVideoFault
	}

	private func stopPipeline(
		emitPaused: Bool,
		pictureHandoff: RuntimeFaultPictureHandoff? = nil
	) {
		revokeAudioMaintenancePermission()
		helperTelemetry.invalidate(.parked)
		multiConnectionQuietGate.setParked(true)
		isPlaying = false
		isBuffering = false
		audioEOFDrain.reset()
		consecutiveVideoPresentErrorCount = 0
		disarmPresentFeed()
		resetDisplayTimeline(to: audioPresentationMediaTime)
		audioRender.stop()
		if case .currentVideoFault? = pictureHandoff,
		   let renderer = videoRender as? SampleBufferVideoRenderer {
			renderer.flushForRuntimeFaultPictureHandoff()
		} else {
			videoRender.flush()
		}
		audioRender.flush()
		clearPacketBuffers()
		clearPendingVideoFrames()
		clearPendingPCM()
		subtitlePCMTap?.notifyDiscontinuity(reason: .sessionStopped, targetPTS: nil)
		if emitPaused {
			onEvent?(.paused)
		}
	}
}

public struct PacketRingBuffer: Sequence, ExpressibleByArrayLiteral {
	private var storage: [MediaPacket?] = []
	private var head: Int = 0
	public private(set) var count: Int = 0

	public init() {}

	public init(arrayLiteral elements: MediaPacket...) {
		guard !elements.isEmpty else { return }
		var capacity = 16
		while capacity < elements.count {
			capacity &<<= 1
		}
		storage = [MediaPacket?](repeating: nil, count: capacity)
		for (index, element) in elements.enumerated() {
			storage[index] = element
		}
		count = elements.count
	}

	public var isEmpty: Bool { count == 0 }
	public var underestimatedCount: Int { count }
	public var first: MediaPacket? { count > 0 ? storage[head] : nil }

	public mutating func append(_ packet: MediaPacket) {
		if count == storage.count {
			grow()
		}
		storage[(head + count) & (storage.count - 1)] = packet
		count += 1
	}

	@discardableResult
	public mutating func removeFirst() -> MediaPacket {
		precondition(count > 0, "Cannot removeFirst from empty PacketRingBuffer")
		let packet = storage[head]!
		storage[head] = nil
		head = (head + 1) & (storage.count - 1)
		count -= 1
		if count == 0 {
			head = 0
		}
		return packet
	}

	private mutating func grow() {
		let oldCapacity = storage.count
		let newCapacity = Swift.max(16, oldCapacity * 2)
		var newStorage = [MediaPacket?](repeating: nil, count: newCapacity)
		if count > 0 {
			let mask = oldCapacity - 1
			for i in 0..<count {
				newStorage[i] = storage[(head + i) & mask]
			}
		}
		storage = newStorage
		head = 0
	}

	public struct Iterator: IteratorProtocol {
		private let storage: [MediaPacket?]
		private let mask: Int
		private var index: Int
		private var remaining: Int

		fileprivate init(storage: [MediaPacket?], head: Int, count: Int) {
			self.storage = storage
			self.mask = storage.count - 1
			self.index = head
			self.remaining = count
		}

		public mutating func next() -> MediaPacket? {
			guard remaining > 0 else { return nil }
			let element = storage[index]
			index = (index + 1) & mask
			remaining -= 1
			return element
		}
	}

	public func makeIterator() -> Iterator {
		Iterator(storage: storage, head: head, count: count)
	}
}

public struct RollingTimeIntervalWindow {
	private static let capacity = 32
	private var storage: [TimeInterval] = []
	private var writeIndex = 0

	public var count: Int { storage.count }

	public mutating func append(_ value: TimeInterval) {
		if storage.count < Self.capacity {
			if storage.isEmpty {
				storage.reserveCapacity(Self.capacity)
			}
			storage.append(value)
		} else {
			storage[writeIndex] = value
			writeIndex = (writeIndex + 1) & (Self.capacity - 1)
		}
	}

	public mutating func removeAll() {
		storage.removeAll(keepingCapacity: true)
		writeIndex = 0
	}

	public func appendPositiveFinite(into target: inout [TimeInterval]) {
		for value in storage where value.isFinite && value > 0 {
			target.append(value)
		}
	}
}

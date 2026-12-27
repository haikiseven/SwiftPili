import CoreMedia
import CoreVideo
import Foundation
import SwiftPiliFoundation

// MARK: - Shared value types (engine-local; not app policy)

public enum MediaTrackKind: String, Sendable {
	case video
	case audio
}

public struct DemandDASHRouteResume: Sendable {
	public static let minimumPosition: TimeInterval = 0.5

	public let startAt: TimeInterval
	public let track: MediaTrackKind
	public let failedHost: String?

	public init(startAt: TimeInterval, track: MediaTrackKind, failedHost: String? = nil) {
		self.startAt = startAt
		self.track = track
		self.failedHost = failedHost
	}
}

public struct MediaVideoCodedDimensions: Sendable {
	public let width: Int32
	public let height: Int32

	public init?(width: Int, height: Int) {
		guard width > 0, height > 0,
			  let width = Int32(exactly: width), let height = Int32(exactly: height) else {
			return nil
		}
		self.width = width
		self.height = height
	}
}

public struct MediaVideoTrackConfiguration: Sendable {
	public let codec: String
	public let config: Data
	public let codedDimensions: MediaVideoCodedDimensions?
	public var extensionAtoms: [String: Data] = [:]
}

public struct MediaAudioPacketTiming: Sendable, Equatable {
	public let ptsTicks: Int64
	public let dtsTicks: Int64
	public let durationTicks: UInt32
	public let trackTimescale: UInt32
	public let effectiveTimescale: Double
}

public struct MediaAudioDecodeTiming: Sendable, Equatable {
	public let packet: MediaAudioPacketTiming
	public let decodedInputFrames: Int
	public let resampledOutputFrames: Int
	public let decoderInputSampleRate: Double
	public let decoderOutputSampleRate: Double
}

public struct MediaPacket: @unchecked Sendable {
	public var track: MediaTrackKind
	public var pts: TimeInterval
	public var dts: TimeInterval?
	public var duration: TimeInterval
	public var data: Data
	public var isKeyframe: Bool
	public var pixelBuffer: CVPixelBuffer? = nil
	public var pcmSampleRate: Double? = nil
	public var pcmChannelCount: Int? = nil
	public var audioTiming: MediaAudioPacketTiming? = nil
	public var emittedAt: ContinuousClock.Instant? = nil
	public var sourcePrimaryObservation: MediaSourcePrimaryObservation?
	public var containerSampleIndex: Int? = nil
	public var containerFragmentSequence: UInt32? = nil
	public var containerSampleOffset: Int? = nil
}

public struct MediaVideoFrame {
	public var pts: TimeInterval
	public var duration: TimeInterval
	public var pixelBuffer: CVPixelBuffer
}

public struct MediaAudioFrame: Sendable {
	public var pts: TimeInterval
	public var duration: TimeInterval
	public var sampleRate: Double
	public var channelCount: Int
	public var pcm: Data
	public var decodeTiming: MediaAudioDecodeTiming? = nil
}

public enum DemandLiveSourceKind: String, Sendable {
	case hlsFMP4
	case progressiveFMP4
	case hlsMPEGTS
	case httpFLV
}

public struct DemandLiveSource: Sendable {
	public let kind: DemandLiveSourceKind
	public let ownerLease: PlayerOwnerLease?
	public let hlsTSBackupPlaylistURL: URL?

	public init(
		kind: DemandLiveSourceKind,
		ownerLease: PlayerOwnerLease? = nil,
		hlsTSBackupPlaylistURL: URL? = nil
	) {
		self.kind = kind
		self.ownerLease = ownerLease
		self.hlsTSBackupPlaylistURL = hlsTSBackupPlaylistURL
	}
}

public struct MediaOpenRequest: Sendable {
	public var videoURL: URL
	public var audioURL: URL?
	public var headers: [String: String]
	public var startPosition: TimeInterval
	public var preferredRate: Float
	public var packetQueueHighWater: TimeInterval
	public var preferHardwareVideo: Bool
	public var ownerGeneration: UInt64 = 0
	public var startupTraceToken: MediaEngineTraceID? = nil
	public let liveSource: DemandLiveSource?
	public var alternateVideoURLs: [URL] = []
	public var alternateAudioURLs: [URL] = []
	public var readAheadSeconds: TimeInterval?
	public var multiConnectionPolicy: MultiConnectionPolicy?
	public var multiConnectionQuietGate: MultiConnectionQuietGate?
	public var networkByteCounter: MediaNetworkByteCounter?
	public var videoBootstrapIdentity: MediaBootstrapIdentity?
	public var audioBootstrapIdentity: MediaBootstrapIdentity?
	public var snapToKeyframeMaxLead: TimeInterval? = nil

	public init(
		videoURL: URL,
		audioURL: URL? = nil,
		headers: [String: String] = [:],
		startPosition: TimeInterval = 0,
		preferredRate: Float = 1,
		packetQueueHighWater: TimeInterval = 12,
		preferHardwareVideo: Bool = true,
		ownerGeneration: UInt64 = 0,
		startupTraceToken: MediaEngineTraceID? = nil,
		liveSource: DemandLiveSource? = nil,
		alternateVideoURLs: [URL] = [],
		alternateAudioURLs: [URL] = [],
		readAheadSeconds: TimeInterval? = nil,
		multiConnectionPolicy: MultiConnectionPolicy? = nil,
		multiConnectionQuietGate: MultiConnectionQuietGate? = nil,
		networkByteCounter: MediaNetworkByteCounter? = nil,
		videoBootstrapIdentity: MediaBootstrapIdentity? = nil,
		audioBootstrapIdentity: MediaBootstrapIdentity? = nil,
		snapToKeyframeMaxLead: TimeInterval? = nil
	) {
		self.videoURL = videoURL
		self.audioURL = audioURL
		self.headers = headers
		self.startPosition = startPosition
		self.preferredRate = preferredRate
		self.packetQueueHighWater = packetQueueHighWater
		self.preferHardwareVideo = preferHardwareVideo
		self.ownerGeneration = ownerGeneration
		self.startupTraceToken = startupTraceToken
		self.liveSource = liveSource
		self.alternateVideoURLs = alternateVideoURLs
		self.alternateAudioURLs = alternateAudioURLs
		self.readAheadSeconds = readAheadSeconds
		self.multiConnectionPolicy = multiConnectionPolicy
		self.multiConnectionQuietGate = multiConnectionQuietGate
		self.networkByteCounter = networkByteCounter
		self.videoBootstrapIdentity = videoBootstrapIdentity
		self.audioBootstrapIdentity = audioBootstrapIdentity
		self.snapToKeyframeMaxLead = snapToKeyframeMaxLead
	}
}

public enum MediaRuntimeFaultSubsystem: String, Sendable, Equatable, Hashable {
	case videoDecoder
	case audioDecoder
	case demux
	case videoRenderer
	case audioRenderer
}

public enum MediaRuntimeFaultStage: String, Sendable, Equatable, Hashable {
	case open
	case decodeSubmission
	case decodeCallback
	case liveness
	case pump
	case render
	case seekPriming
}

public enum MediaRuntimeFaultClassification: String, Sendable, Equatable, Hashable {
	case invalidSession
	case malfunction
	case badData
	case unsupportedFormat
	case input
	case silentNoOutput
	case unknown
}

public enum MediaRuntimeFaultRecoverability: String, Sendable, Equatable, Hashable {
	case automaticSourceAwareReopen
	case manualRetry

	public var isAutomatic: Bool {
		self == .automaticSourceAwareReopen
	}
}

public struct MediaRuntimeFaultDiagnostics: Sendable, Equatable, Hashable {
	public let status: Int32?
	public let label: String
	public let details: String

	public init(status: Int32? = nil, label: String, details: String = "") {
		self.status = status
		let safe = label.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
		self.label = String((safe.isEmpty ? "fault" : safe).prefix(32))
		let safeDetails = details.filter {
			$0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ||
				$0 == "=" || $0 == "." || $0 == "," || $0 == ":" || $0 == " "
		}
		self.details = String(safeDetails.prefix(192))
	}

	public var summary: String {
		let statusSummary = status.map(String.init) ?? "none"
		let detailSummary = details.isEmpty ? "" : " details=\(details)"
		return "status=\(statusSummary) label=\(label)\(detailSummary)"
	}
}

public struct MediaRuntimeFault: Error, Sendable, Equatable, Hashable, LocalizedError {
	public let subsystem: MediaRuntimeFaultSubsystem
	public let stage: MediaRuntimeFaultStage
	public let classification: MediaRuntimeFaultClassification
	public let recoverability: MediaRuntimeFaultRecoverability
	public let sessionGeneration: UInt64
	public let ownerGeneration: UInt64
	public let ownerLeaseGeneration: UInt64
	public let diagnostics: MediaRuntimeFaultDiagnostics

	public init(
		subsystem: MediaRuntimeFaultSubsystem,
		stage: MediaRuntimeFaultStage,
		classification: MediaRuntimeFaultClassification,
		recoverability: MediaRuntimeFaultRecoverability,
		sessionGeneration: UInt64 = 0,
		ownerGeneration: UInt64 = 0,
		ownerLeaseGeneration: UInt64 = 0,
		diagnostics: MediaRuntimeFaultDiagnostics
	) {
		self.subsystem = subsystem
		self.stage = stage
		self.classification = classification
		self.recoverability = recoverability
		self.sessionGeneration = sessionGeneration
		self.ownerGeneration = ownerGeneration
		self.ownerLeaseGeneration = ownerLeaseGeneration
		self.diagnostics = diagnostics
	}

	public var isRecoveryWorthy: Bool {
		recoverability.isAutomatic
	}

	public func stamped(sessionGeneration: UInt64, ownerGeneration: UInt64) -> Self {
		Self(
			subsystem: subsystem,
			stage: stage,
			classification: classification,
			recoverability: recoverability,
			sessionGeneration: sessionGeneration,
			ownerGeneration: ownerGeneration,
			ownerLeaseGeneration: ownerLeaseGeneration,
			diagnostics: diagnostics
		)
	}

	public var errorDescription: String? {
		"MediaEngine runtime fault: \(subsystem.rawValue)/\(stage.rawValue) " +
			"class=\(classification.rawValue) recovery=\(recoverability.rawValue) " +
			"session=\(sessionGeneration) owner=\(ownerGeneration) \(diagnostics.summary)"
	}
}

extension SeekPrimingFailure {
	public var faultClassification: MediaRuntimeFaultClassification {
		switch self {
		case .endOfStreamBeforeTarget, .inputStarved:
			return .input
		case .pipelineStalled, .prerollBudgetExhausted:
			return .silentNoOutput
		}
	}

	public var faultRecoverability: MediaRuntimeFaultRecoverability {
		.automaticSourceAwareReopen
	}

	public func faultSubsystem(shortTrackIsAudio: Bool) -> MediaRuntimeFaultSubsystem {
		switch self {
		case .endOfStreamBeforeTarget, .inputStarved:
			return .demux
		case .pipelineStalled, .prerollBudgetExhausted:
			return shortTrackIsAudio ? .audioDecoder : .videoDecoder
		}
	}
}

public enum MediaDemuxFailureKind: Sendable, Equatable {
	case liveMapChangedReloadRequired
	case stickyFMP4InputRejection
	case terminalLiveInputRejection
}

public enum MediaEngineError: Error, Sendable, LocalizedError {
	public static let liveMapChangedReloadRequiredDiagnostic =
		"HLS map changed; live reload required"

	case notImplemented(String)
	case unsupportedLiveSource(DemandLiveSource, ownerGeneration: UInt64, diagnostic: String)
	case demuxFailed(String)
	case transportFailed(StreamTransportFailure)
	case fMP4InputRejected(String)
	case liveInputRejected(String)
	case decodeFailed(String)
	case renderFailed(String)
	case stopped

	public var demuxFailureKind: MediaDemuxFailureKind? {
		if case .fMP4InputRejected = self { return .stickyFMP4InputRejection }
		if case .liveInputRejected = self { return .terminalLiveInputRejection }
		guard case .demuxFailed(let diagnostic) = self else { return nil }
		guard diagnostic == Self.liveMapChangedReloadRequiredDiagnostic else {
			return nil
		}
		return .liveMapChangedReloadRequired
	}

	public var isHostIndependent: Bool {
		switch self {
		case .decodeFailed, .renderFailed, .notImplemented, .unsupportedLiveSource:
			return true
		case .demuxFailed, .transportFailed, .fMP4InputRejected, .liveInputRejected, .stopped:
			return false
		}
	}

	public var errorDescription: String? {
		switch self {
		case .notImplemented(let s): return "MediaEngine: not implemented — \(s)"
		case .unsupportedLiveSource(let source, _, let diagnostic):
			return "MediaEngine unsupported live source kind=\(source.kind.rawValue): \(diagnostic)"
		case .transportFailed(let failure): return failure.localizedDescription
		case .demuxFailed(let s): return "MediaEngine demux: \(s)"
		case .fMP4InputRejected(let s): return "MediaEngine fMP4 input rejected: \(s)"
		case .liveInputRejected(let s): return "MediaEngine live input rejected: \(s)"
		case .decodeFailed(let s): return "MediaEngine decode: \(s)"
		case .renderFailed(let s): return "MediaEngine render: \(s)"
		case .stopped: return "MediaEngine: stopped"
		}
	}
}

// MARK: - Demux

public enum MediaVideoContinuityTopology: String, Equatable, Sendable {
	case splitTrack
	case muxedCurrentGOP
	case localFileIndex
	case unsupported
}

public enum MediaVideoContinuityUnsupportedReason: String, Equatable, Sendable {
	case topology
	case unavailable
}

public enum MediaDemuxIOInterruptResult: String, Equatable, Sendable {
	case interrupted
	case noActiveOperation
	case unsupported
}

public struct MediaVideoContinuityContentInterval: Equatable, Sendable {
	public let start: TimeInterval
	public let end: TimeInterval

	public init?(start: TimeInterval, end: TimeInterval) {
		guard start.isFinite, end.isFinite, end >= start else { return nil }
		self.start = start
		self.end = end
	}
}

public struct MediaVideoForwardRequest: Sendable {
	public let target: TimeInterval
	public let playbackRate: Double
	public let wallAllowance: Duration
	public let maximumCompressedBytes: Int
	public let maximumContentSpan: TimeInterval
}

public struct MediaVideoForwardReceipt: Equatable, Sendable {
	public let id: UUID
	public let readerMutationGeneration: UInt64
	public let anchorPTS: TimeInterval
	public let referenceStart: Int
	public let referenceEnd: Int
	public let contentInterval: MediaVideoContinuityContentInterval
	public let sampledTarget: TimeInterval
	public let maximumLead: TimeInterval
	public let playbackRate: Double
	public let selectionFetchBytes: Int
}

public enum MediaVideoForwardOutcome: Sendable {
	case notSelected
	case positioned(MediaVideoForwardReceipt)
}

public struct MediaVideoContinuityBatch: @unchecked Sendable {
	public let readerMutationGeneration: UInt64
	public let readGeneration: UInt64
	public let packets: [MediaPacket]
	public let compressedByteCount: Int
	public let contentInterval: MediaVideoContinuityContentInterval?
	public let contentFrontier: TimeInterval?
	public let reachedEOF: Bool
	public let madeProgress: Bool
	public var forwardReceipt: MediaVideoForwardReceipt?
	public var fetchedByteCount: Int = 0
	public var forwardReferenceExhausted: Bool = false
}

public enum MediaVideoContinuityBatchOutcome: @unchecked Sendable {
	case supported(MediaVideoContinuityBatch)
	case unsupported(MediaVideoContinuityUnsupportedReason)
}

public struct MediaVideoContinuityCandidateAuthority: Equatable, Sendable {
	public let generation: UInt64
	public let anchorPTS: TimeInterval
	public let firstDTS: TimeInterval?
	public let endPTS: TimeInterval
	public let packetCount: Int
	public let byteCount: Int
	public let startsWithSyncSample: Bool

	public var decodeAnchorTime: TimeInterval {
		firstDTS ?? anchorPTS
	}
}

public struct MediaBufferDisplaySample: Sendable {
	public let position: TimeInterval
	public let videoPresent: Bool
	public let audioPresent: Bool
	public let videoWarmSuspended: Bool
	public let videoEnd: TimeInterval?
	public let audioEnd: TimeInterval?
	public let bufferedThrough: TimeInterval?
}

public protocol MediaDemuxing: AnyObject, Sendable {
	func open(_ request: MediaOpenRequest) async throws
	var duration: TimeInterval { get async }
	func pump(contentBudget: TimeInterval) async throws -> [MediaPacket]
	func pump(videoBudget: TimeInterval, audioBudget: TimeInterval) async throws -> [MediaPacket]
	func pump(
		videoBudget: TimeInterval, audioBudget: TimeInterval,
		sourceWaitBudget: MediaSourceWaitBudget?
	) async throws -> [MediaPacket]
	var isEOF: Bool { get async }
	var providesAudioTrack: Bool { get async }
	var initialOpenAnchorSeconds: TimeInterval? { get async }
	var videoContinuityTopology: MediaVideoContinuityTopology { get async }
	func prepareVideoContinuity(at mediaTime: TimeInterval) async throws -> Bool
	func prepareForwardVideoContinuity(
		_ request: MediaVideoForwardRequest
	) async throws -> MediaVideoForwardOutcome
	func prepareEarlierVideoContinuity(
		before excludedAnchorPTS: TimeInterval
	) async throws -> Bool
	func pumpPositionedVideoContinuity(
		readGeneration: UInt64,
		contentBudget: TimeInterval
	) async throws -> MediaVideoContinuityBatchOutcome
	func seek(to mediaTime: TimeInterval) async throws
	func close() async

	func setPacketRelay(_ relay: DemuxPacketRelay?) async

	func codec(for kind: MediaTrackKind) async -> String?

	func videoTrackConfiguration() async -> MediaVideoTrackConfiguration?

	func formatConfig(for kind: MediaTrackKind) async -> Data

	func retireLiveStreams() async

	func interruptActiveIO() async -> MediaDemuxIOInterruptResult

	func cachedContentAhead() async -> MediaCachedContentAhead

	func multiConnectionTelemetry() async -> MultiConnectionTelemetry
	func setMultiConnectionQuiet(_ quiet: Bool) async
	func updateMultiConnectionPlayback(position: TimeInterval, rate: Float) async
	func cancelMultiConnectionPrefetching() async

	var measuresCachedContentAhead: Bool { get }
}

extension MediaDemuxing {
	public func multiConnectionTelemetry() async -> MultiConnectionTelemetry { .unsupported }
	public var providesAudioTrack: Bool { false }
	public var initialOpenAnchorSeconds: TimeInterval? { nil }
	public var videoContinuityTopology: MediaVideoContinuityTopology { .unsupported }
	public func prepareVideoContinuity(at _: TimeInterval) async throws -> Bool { false }
	public func prepareEarlierVideoContinuity(before _: TimeInterval) async throws -> Bool { false }
	public func prepareForwardVideoContinuity(
		_: MediaVideoForwardRequest
	) async throws -> MediaVideoForwardOutcome { .notSelected }
	public func pumpPositionedVideoContinuity(
		readGeneration: UInt64,
		contentBudget: TimeInterval
	) async throws -> MediaVideoContinuityBatchOutcome {
		_ = readGeneration
		_ = contentBudget
		return .unsupported(.topology)
	}

	public func retireLiveStreams() async {}

	public func interruptActiveIO() async -> MediaDemuxIOInterruptResult {
		.unsupported
	}

	public func pump(videoBudget: TimeInterval, audioBudget: TimeInterval) async throws -> [MediaPacket] {
		try await pump(contentBudget: max(videoBudget, audioBudget))
	}

	public func pump(
		videoBudget: TimeInterval, audioBudget: TimeInterval,
		sourceWaitBudget: MediaSourceWaitBudget?
	) async throws -> [MediaPacket] {
		try await pump(videoBudget: videoBudget, audioBudget: audioBudget)
	}

	public func setPacketRelay(_ relay: DemuxPacketRelay?) async {
		_ = relay
	}

	public func videoTrackConfiguration() async -> MediaVideoTrackConfiguration? { nil }

	public func codec(for kind: MediaTrackKind) async -> String? {
		_ = kind
		return nil
	}

	public func formatConfig(for kind: MediaTrackKind) async -> Data {
		_ = kind
		return Data()
	}
}

// MARK: - Decode

public enum MediaVideoFormat: @unchecked Sendable {
	case description(CMFormatDescription)
	case codecConfig(
		codec: String?,
		config: Data,
		codedDimensions: MediaVideoCodedDimensions? = nil,
		extensionAtoms: [String: Data] = [:]
	)
}

public protocol MediaVideoDecoding: AnyObject, Sendable {
	var debugSessionID: UInt64 { get }

	func open(formatHint: Data?) async throws

	func open(format: MediaVideoFormat) async throws
	func decode(_ packet: MediaPacket) async throws -> [MediaVideoFrame]
	func decodePrerollBatch(
		_ batch: [VideoPrerollSubmission],
		keepOutput: @escaping @Sendable (TimeInterval, TimeInterval) -> Bool
	) async throws -> VideoPrerollBatchResult
	var decodeAnomalyCounters: VideoDecodeAnomalyCounters { get }
	func flush() async
	func close() async
}

public struct VideoPrerollSubmission: @unchecked Sendable {
	public var packet: MediaPacket
	public var action: VideoPrerollSampleAction
}

public struct VideoPrerollBatchResult {
	public var keptFrames: [MediaVideoFrame] = []
	public var outputPTS: [TimeInterval] = []
	public var discardedFrames = 0
	public var submitted = 0
	public var skipped = 0
	public var truncated = 0
	public var truncatedBytes = 0

	public mutating func noteOutput(_ frame: MediaVideoFrame, keep: Bool) {
		outputPTS.append(frame.pts)
		if keep {
			keptFrames.append(frame)
		} else {
			discardedFrames += 1
		}
	}
}

extension MediaVideoDecoding {
	public var debugSessionID: UInt64 { 0 }

	public var decodeAnomalyCounters: VideoDecodeAnomalyCounters { VideoDecodeAnomalyCounters() }

	public func decodePrerollBatch(
		_ batch: [VideoPrerollSubmission],
		keepOutput: @escaping @Sendable (TimeInterval, TimeInterval) -> Bool
	) async throws -> VideoPrerollBatchResult {
		try await sequentialPrerollBatch(batch, keepOutput: keepOutput)
	}

	public func sequentialPrerollBatch(
		_ batch: [VideoPrerollSubmission],
		keepOutput: @escaping @Sendable (TimeInterval, TimeInterval) -> Bool
	) async throws -> VideoPrerollBatchResult {
		var result = VideoPrerollBatchResult()
		for item in batch {
			var packet = item.packet
			switch item.action {
			case .skip:
				result.skipped += 1
				continue
			case .truncate(let byteCount):
				if byteCount > 0, byteCount < packet.data.count {
					result.truncatedBytes += packet.data.count - byteCount
					packet.data = Data(packet.data.prefix(byteCount))
				}
				result.truncated += 1
			case .submit:
				break
			}
			result.submitted += 1
			for frame in try await decode(packet) {
				result.noteOutput(frame, keep: keepOutput(frame.pts, frame.duration))
			}
		}
		return result
	}

	public func open(format: MediaVideoFormat) async throws {
		switch format {
		case .description:
			throw MediaEngineError.notImplemented(
				"\(type(of: self)) cannot open from a CMFormatDescription"
			)
		case .codecConfig(_, let config, _, _):
			try await open(formatHint: config.isEmpty ? nil : config)
		}
	}
}

public protocol MediaAudioDecoding: AnyObject, Sendable {
	func open(formatHint: Data?) async throws
	func open(codec: String?, formatHint: Data?) async throws
	func decode(_ packet: MediaPacket) async throws -> [MediaAudioFrame]
	func decodeDiagnostics() async -> MediaAudioDecodeDiagnostics
	func flush() async
	func close() async
}

public enum MediaAudioDecodeStatus: String, Sendable, Equatable {
	case unavailable
	case idle
	case producedPCM
	case inputConsumedNoPCM
	case waitingForInput
	case drained
	case converterError
}

public struct MediaAudioDecodeDiagnostics: Sendable, Equatable {
	public let status: MediaAudioDecodeStatus
	public let converterStatus: Int32?
	public let inputPacketConsumed: Bool
	public let outputFrames: Int
	public let inputCallbackRequests: Int
	public let inputCallbackAskedForMore: Bool
	public let pendingAccessUnits: Int
	public let noPCMReturns: Int

	public static let unavailable = MediaAudioDecodeDiagnostics(
		status: .unavailable,
		converterStatus: nil,
		inputPacketConsumed: false,
		outputFrames: 0,
		inputCallbackRequests: 0,
		inputCallbackAskedForMore: false,
		pendingAccessUnits: 0,
		noPCMReturns: 0
	)
}

extension MediaAudioDecoding {
	public func open(codec: String?, formatHint: Data?) async throws {
		_ = codec
		try await open(formatHint: formatHint)
	}

	public func decodeDiagnostics() async -> MediaAudioDecodeDiagnostics {
		.unavailable
	}
}

// MARK: - Render

@MainActor
public protocol MediaVideoRendering: AnyObject {
	var demandLivenessRenderer: DemandLivenessRenderer { get }
	func setScaleMode(_ mode: VideoScaleMode)
	func present(_ frame: MediaVideoFrame) throws
	func setDisplayPlayback(rate: Float, mediaTime: TimeInterval)
	func enqueuedAheadSeconds(from mediaTime: TimeInterval) -> TimeInterval
	func flush()
	func invalidate()
}

extension MediaVideoRendering {
	public var demandLivenessRenderer: DemandLivenessRenderer { .ready }

	public func enqueuedAheadSeconds(from mediaTime: TimeInterval) -> TimeInterval {
		_ = mediaTime
		return 0
	}

	public func setDisplayPlayback(rate: Float, mediaTime: TimeInterval) {
		_ = rate
		_ = mediaTime
	}
}

public enum MediaAudioOutputAvailability: Sendable, Equatable {
	case stopped
	case fillOnly
	case pending
	case available
	case unavailable
}

@MainActor
public protocol MediaAudioRendering: AnyObject {
	var equalizerConfiguration: PlayerEqualizerConfiguration { get set }
	var equalizerStatus: PlayerEqualizerStatus { get }
	var audioMaintenanceAdmission: (@MainActor () -> AudioMaintenancePermit?)? { get set }
	func awaitAudioMaintenanceSettlement() async
	func revokeAudioMaintenancePermission()
	var isRunning: Bool { get }
	var outputAvailability: MediaAudioOutputAvailability { get }
	var hasPendingOutput: Bool { get }
	func setOutputStateChangeHandler(_ handler: (@MainActor @Sendable () -> Void)?)
	func reconcileOutputForAuthorizedPlayback() throws
	var playbackRate: Float { get set }
	var volume: Float { get set }
	var isMuted: Bool { get set }
	var launchReserveContentSeconds: TimeInterval { get }
	var seekTransitionReserveContentSeconds: TimeInterval { get }
	var ringBufferedSeconds: TimeInterval { get }
	var presentationTiming: MediaAudioPresentationTiming { get }
	var contentTimePresentationOffset: TimeInterval { get }
	func start(source: AudioPullSource) throws
	func pause()
	func stop()

	func prewarmHardwareGraph()

	func beginSeekTransition(source: AudioPullSource) -> MediaAudioSeekToken
	func prepareSeekTransition(
		_ token: MediaAudioSeekToken,
		source: AudioPullSource
	) -> MediaAudioSeekPreparation
	func commitSeekTransition(_ token: MediaAudioSeekToken) async -> Bool
	func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?
	) async -> Bool
	func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?,
		beforeGateRelease: (@MainActor @Sendable () -> Void)?
	) async -> Bool
	func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?,
		resumesPlayback: Bool,
		resumeAdmission: @escaping @MainActor () -> AudioMaintenancePermit?,
		beforeGateRelease: (@MainActor @Sendable () -> Void)?
	) async -> Bool
	func abortSeekTransition(_ token: MediaAudioSeekToken)

	func flush()

	var reportsRenderedContent: Bool { get }
}

public struct MediaAudioSeekToken: Hashable, Sendable {
	public let generation: UInt64
}

public struct MediaAudioSeekPreparation: Sendable, Equatable {
	public let token: MediaAudioSeekToken
	public let stagedContentSeconds: TimeInterval
	public let isReady: Bool
}

extension MediaAudioRendering {
	public var equalizerConfiguration: PlayerEqualizerConfiguration {
		get { .defaults }
		set { _ = newValue }
	}
	public var equalizerStatus: PlayerEqualizerStatus { .unsupported("No native EQ output") }
	public var audioMaintenanceAdmission: (@MainActor () -> AudioMaintenancePermit?)? {
		get { nil }
		set { _ = newValue }
	}
	public func awaitAudioMaintenanceSettlement() async {}
	public func revokeAudioMaintenancePermission() {}

	public var outputAvailability: MediaAudioOutputAvailability { isRunning ? .available : .stopped }
	public func setOutputStateChangeHandler(_: (@MainActor @Sendable () -> Void)?) {}
	public func reconcileOutputForAuthorizedPlayback() throws {}

	public var reportsRenderedContent: Bool { true }
	public var presentationTiming: MediaAudioPresentationTiming { .logical }
	public var contentTimePresentationOffset: TimeInterval { presentationTiming.contentTimeOffset }
	public var launchReserveContentSeconds: TimeInterval { 0 }
	public var seekTransitionReserveContentSeconds: TimeInterval {
		launchReserveContentSeconds
	}
	public var ringBufferedSeconds: TimeInterval { 0 }

	public func prewarmHardwareGraph() {}

	public func pause() {
		stop()
	}

	public func beginSeekTransition(source: AudioPullSource) -> MediaAudioSeekToken {
		_ = source
		return MediaAudioSeekToken(generation: 0)
	}

	public func prepareSeekTransition(
		_ token: MediaAudioSeekToken,
		source: AudioPullSource
	) -> MediaAudioSeekPreparation {
		_ = source
		return MediaAudioSeekPreparation(
			token: token,
			stagedContentSeconds: 0,
			isReady: true
		)
	}

	public func commitSeekTransition(_ token: MediaAudioSeekToken) async -> Bool {
		_ = token
		return true
	}

	public func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?
	) async -> Bool {
		guard isAuthorized?() ?? true else { return false }
		let committed = await commitSeekTransition(token)
		guard committed else { return false }
		guard isAuthorized?() ?? true else {
			abortSeekTransition(token)
			return false
		}
		return true
	}

	public func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?,
		beforeGateRelease: (@MainActor @Sendable () -> Void)?
	) async -> Bool {
		let committed = await commitSeekTransition(token, isAuthorized: isAuthorized)
		if committed {
			beforeGateRelease?()
		}
		return committed
	}

	public func commitSeekTransition(
		_ token: MediaAudioSeekToken,
		isAuthorized: (@MainActor @Sendable () -> Bool)?,
		resumesPlayback: Bool,
		resumeAdmission: @escaping @MainActor () -> AudioMaintenancePermit?,
		beforeGateRelease: (@MainActor @Sendable () -> Void)?
	) async -> Bool {
		await commitSeekTransition(token, isAuthorized: isAuthorized, beforeGateRelease: beforeGateRelease)
	}

	public func abortSeekTransition(_ token: MediaAudioSeekToken) {
		_ = token
	}
}

public struct AudioPresentationTiming: Sendable, Equatable {
	public static func contentTimeOffset(
		processingLatencySeconds: TimeInterval,
		appliedRate: Float,
		isActive: Bool,
		isBypassed: Bool
	) -> TimeInterval {
		guard isActive, !isBypassed,
			  processingLatencySeconds.isFinite, processingLatencySeconds > 0,
			  appliedRate.isFinite, appliedRate > 0 else {
			return 0
		}
		let offset = processingLatencySeconds * TimeInterval(appliedRate)
		return offset.isFinite ? max(0, offset) : 0
	}

	public static func presentationMediaTime(
		mediaTime: TimeInterval,
		contentTimeOffset: TimeInterval
	) -> TimeInterval {
		let safeMediaTime = mediaTime.isFinite ? max(0, mediaTime) : 0
		let safeOffset = contentTimeOffset.isFinite ? max(0, contentTimeOffset) : 0
		return max(0, safeMediaTime - safeOffset)
	}
}

@MainActor
public protocol AudioPullSource: AnyObject {
	func pullPCM(
		frameCount: Int,
		sampleRate: Double,
		channels: Int,
		into buffer: UnsafeMutablePointer<Float>
	) -> AudioRendererPull

	func renderedContentDidAdvance(bySeconds seconds: TimeInterval)

	nonisolated var audioSupply: any AudioSupplySource { get }

	func audioSupplyDidReport(_ report: AudioFeederPullReport)
}

extension AudioPullSource {
	public func renderedContentDidAdvance(bySeconds seconds: TimeInterval) {
		_ = seconds
	}

	public func audioSupplyDidReport(_ report: AudioFeederPullReport) {}
}

// MARK: - Session events (backend translates → PlayerStateEvent)

public enum MediaSessionEvent: Sendable {
	case ready(duration: TimeInterval)
	case buffering
	case playing
	case paused
	case ended
	case failed(MediaEngineError)
	case runtimeFault(MediaRuntimeFault)
	case tick(mediaTime: TimeInterval, duration: TimeInterval, buffered: TimeInterval)
	case buffered(TimeInterval)
}

public struct MediaFrameRateSample: Sendable, Equatable {
	public var decodedFPS: Double
	public var presentedFPS: Double

	public static func calculate(
		decodedFrames: Int,
		presentedFrames: Int,
		elapsed: TimeInterval
	) -> MediaFrameRateSample? {
		guard elapsed.isFinite, elapsed > 0 else { return nil }
		return MediaFrameRateSample(
			decodedFPS: Double(max(0, decodedFrames)) / elapsed,
			presentedFPS: Double(max(0, presentedFrames)) / elapsed
		)
	}
}

public struct MediaEngineStats: Sendable, Equatable {
	public var multiConnection = MultiConnectionTelemetry.unsupported
	public var bytesRead: Int64
	public var networkBytesReceived: Int64
	public var videoPackets: Int
	public var videoPacketsDequeued: Int
	public var videoPacketsSubmitted: Int
	public var videoInputContentSecondsConsumed: TimeInterval
	public var audioPackets: Int
	public var pendingVideoFrames: Int
	public var pendingPCMSeconds: TimeInterval
	public var mediaTime: TimeInterval
	public var bufferedTime: TimeInterval
	public var isBuffering: Bool
	public var decodedVideoFrames: Int
	public var presentedVideoFrames: Int
	public var videoOutputPTSAdvanced: Bool
	public var decodedVideoFPS: Double
	public var presentedVideoFPS: Double
	public var videoWidth: Int
	public var videoHeight: Int
	public var pulledAudioFrames: Int

	public static let zero = MediaEngineStats(
		bytesRead: 0,
		networkBytesReceived: 0,
		videoPackets: 0,
		videoPacketsDequeued: 0,
		videoPacketsSubmitted: 0,
		videoInputContentSecondsConsumed: 0,
		audioPackets: 0,
		pendingVideoFrames: 0,
		pendingPCMSeconds: 0,
		mediaTime: 0,
		bufferedTime: 0,
		isBuffering: false,
		decodedVideoFrames: 0,
		presentedVideoFrames: 0,
		videoOutputPTSAdvanced: false,
		decodedVideoFPS: 0,
		presentedVideoFPS: 0,
		videoWidth: 0,
		videoHeight: 0,
		pulledAudioFrames: 0
	)
}

public struct MediaEngineSeekPreparation: Sendable, Equatable {
	public let token: MediaAudioSeekToken
	public let target: TimeInterval
	public let stagedContentSeconds: TimeInterval
	public let isReady: Bool

	public init(
		token: MediaAudioSeekToken,
		target: TimeInterval,
		stagedContentSeconds: TimeInterval,
		isReady: Bool
	) {
		self.token = token
		self.target = target
		self.stagedContentSeconds = stagedContentSeconds
		self.isReady = isReady
	}
}

@MainActor
public protocol MediaEngining: AnyObject {
	var onEvent: (@MainActor @Sendable (MediaSessionEvent) -> Void)? { get set }
	var mediaTime: TimeInterval { get }
	var duration: TimeInterval { get }
	var bufferedTime: TimeInterval { get }
	var isReady: Bool { get }
	var isPlaying: Bool { get }
	var runtimeGeneration: UInt64 { get }
	var playbackRate: Float { get set }
	var stats: MediaEngineStats { get }

	func open(_ request: MediaOpenRequest) async
	func play()
	func pause()
	func prepareSeek(to time: TimeInterval) async -> MediaEngineSeekPreparation
	func commitPreparedSeek(
		_ preparation: MediaEngineSeekPreparation,
		isAuthorized: (@MainActor @Sendable () -> Bool)?
	) async -> Bool
	func abortPreparedSeek(_ preparation: MediaEngineSeekPreparation)
	func seek(to time: TimeInterval) async -> Bool
	func stop()
	func setScaleMode(_ mode: VideoScaleMode)
}

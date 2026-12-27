import CoreImage
import CoreVideo
import Foundation
import SwiftPiliFoundation
import UIKit

public enum PlayerStillFrameCapture {
	private static let context = CIContext(options: [.cacheIntermediates: false])

	public nonisolated static func image(from pixelBuffer: CVPixelBuffer, mirrored: Bool) -> CGImage? {
		var image = CIImage(cvPixelBuffer: pixelBuffer)
		if mirrored { image = image.oriented(.upMirrored) }
		return context.createCGImage(
			image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
		)
	}

	public nonisolated static func mirrored(_ image: CGImage) -> CGImage? {
		context.createCGImage(CIImage(cgImage: image).oriented(.upMirrored), from: CGRect(
			x: 0, y: 0, width: image.width, height: image.height
		))
	}
}

public struct DisplayedFrameCaptureSource: @unchecked Sendable {
	public let pixelBuffer: CVPixelBuffer
	public let displayScale: CGFloat

	public init(pixelBuffer: CVPixelBuffer, displayScale: CGFloat) {
		self.pixelBuffer = pixelBuffer
		self.displayScale = displayScale
	}
}

public enum PlayerStateEvent: Sendable {
	case readyToPlay
	case buffering
	case bufferFinished
	case paused
	case playedToTheEnd
	case error(any Error)
}

public enum PlayerBackendPiPTransportEdge: Sendable, Equatable {
	case transportIntent(
		operation: UInt64,
		playing: Bool,
		backendGeneration: UInt64,
		sessionGeneration: UInt64,
		pipBindingGeneration: UInt64?,
		ownerLeaseGeneration: UInt64
	)
	case seekSettled(
		operation: UInt64,
		position: TimeInterval,
		backendGeneration: UInt64,
		sessionGeneration: UInt64,
		pipBindingGeneration: UInt64?,
		ownerLeaseGeneration: UInt64
	)
}

public struct PlayerTrackInfo: Sendable {
	public let name: String
	public let naturalSize: CGSize

	public init(name: String, naturalSize: CGSize) {
		self.name = name
		self.naturalSize = naturalSize
	}
}

public struct PlayerDynamicStats: Sendable {
	public var displayFPS: Double
	public var videoBitrate: Int
	public var audioBitrate: Int
	public var bytesRead: Int64
	public var networkBytesReceived: Int64
	public var multiConnection = MultiConnectionTelemetry.unsupported
	public var droppedVideoFrameCount: Int32 = 0
	public var droppedVideoPacketCount: Int32 = 0

	public init(
		displayFPS: Double,
		videoBitrate: Int,
		audioBitrate: Int,
		bytesRead: Int64,
		networkBytesReceived: Int64,
		multiConnection: MultiConnectionTelemetry = .unsupported,
		droppedVideoFrameCount: Int32 = 0,
		droppedVideoPacketCount: Int32 = 0
	) {
		self.displayFPS = displayFPS
		self.videoBitrate = videoBitrate
		self.audioBitrate = audioBitrate
		self.bytesRead = bytesRead
		self.networkBytesReceived = networkBytesReceived
		self.multiConnection = multiConnection
		self.droppedVideoFrameCount = droppedVideoFrameCount
		self.droppedVideoPacketCount = droppedVideoPacketCount
	}
}

public func bindingDeliveryRunway(
	video: TimeInterval?,
	audio: TimeInterval?
) -> TimeInterval? {
	switch (video, audio) {
	case let (video?, audio?): min(video, audio)
	case let (video?, nil): video
	case let (nil, audio?): audio
	case (nil, nil): nil
	}
}

@MainActor
public protocol PlayerBackend: AnyObject {
	// MARK: - Lifecycle
	func load(
		url: URL, audioURL: URL?, headers: [String: String],
		startPosition: TimeInterval, playbackRate: Float, hardwareDecode: Bool,
		networkCaching: TimeInterval, maxBuffer: TimeInterval,
		preferNativeVideoToolbox: Bool, alternateVideoURLs: [URL],
		alternateAudioURLs: [URL], readAheadSeconds: TimeInterval?,
		multiConnectionPolicy: MultiConnectionPolicy?, liveSource: DemandLiveSource?
	)

	func refreshMultiConnectionTelemetry()
	func setMultiConnectionQuiet(_ quiet: MultiConnectionQuiet)

	func stop()

	func parkForReuse() -> Bool

	var hasParkedSession: Bool { get }

	func setStartupTraceToken(_ token: StartupTrace.Token?)

	// MARK: - Transport

	func play()
	func pause()
	func seek(to time: TimeInterval, completion: (@MainActor @Sendable (Bool) -> Void)?)

	var isReadyToPlay: Bool { get }
	var isPlaying: Bool { get }
	var retainedPipelineHealth: RetainedPipelineHealth { get }

	func confirmRetainedLiveness(within timeout: TimeInterval) async -> Bool
	var runtimeGeneration: UInt64 { get }

	var pendingSeekTarget: TimeInterval? { get }

	var openedAtPosition: TimeInterval { get }

	// MARK: - Properties

	var currentTime: TimeInterval { get }
	var duration: TimeInterval { get }
	var playableTime: TimeInterval { get }
	var bufferDisplaySample: MediaBufferDisplaySample? { get }

	var bufferedContentAhead: TimeInterval? { get }

	var bufferedPipelineAhead: TimeInterval? { get }

	var videoDeliveryRunway: TimeInterval? { get }

	var seekLaunchReserve: TimeInterval { get }

	var equalizerConfiguration: PlayerEqualizerConfiguration { get set }
	var equalizerStatus: PlayerEqualizerStatus { get }
	var videoEnhancementConfiguration: VideoEnhancementConfiguration { get set }
	var videoEnhancementTelemetry: VideoEnhancementTelemetry { get }
	var audioMaintenanceAdmission: (@MainActor () -> AudioMaintenancePermit?)? { get set }
	func revokeAudioMaintenancePermission()
	var supportsSystemSubtitleGeneration: Bool { get }
	func setSubtitlePCMTap(_ tap: AudioPCMSubtitleTap?)
	func snapshotUpcomingAudioForHaptics(maxSeconds: TimeInterval) -> [AudioPCMSubtitleChunk]

	var playbackRate: Float { get set }
	var effectivePlaybackRate: Float { get }
	var volume: Float { get set }
	var isMuted: Bool { get set }

	// MARK: - Rendering

	var renderViewController: UIViewController? { get }

	func currentDisplayedFrameForTransition() -> UIImage?
	func currentDisplayedFrameCaptureSource() -> DisplayedFrameCaptureSource?
	func currentAmbientPixelBufferSource() -> DisplayedFrameCaptureSource?
	/// Unfiltered thumbnail for image-only sampling and GIF previews.
	func currentAmbientSampleImage(targetSize: CGSize) -> UIImage?
	/// Full-resolution still of the frame currently on screen.
	func captureStillFrame(mirrored: Bool) async -> CGImage?

	func setScaleMode(_ mode: VideoScaleMode)
	func setDemandPresentationCornerRadius(_ radius: CGFloat)

	// MARK: - PiP

	var isPiPActive: Bool { get }
	var hasObservedPiPLease: Bool { get }
	func startPiP()
	func stopPiP()
	func noteDemandPiPEnvironmentWillResignActive()
	func abandonDemandPiPStart()
	func reconcileDemandPiPPresentationAfterActivation(
		renderGeneration: Int
	) async -> Bool
	func setObservedPiPLeaseChangeHandler(
		_ handler: (@MainActor @Sendable (Bool) -> Void)?
	)

	func setPiPTransportEdgeHandler(
		_ handler: (@MainActor @Sendable (PlayerBackendPiPTransportEdge) -> Void)?
	)
	func applyPlaybackContinuationConfiguration(
		_ configuration: PlaybackContinuationConfiguration
	) -> PlaybackContinuationApplyResult

	// MARK: Demand presentation continuity

	var demandPresentationSessionGeneration: UInt64 { get }
	var demandPiPBindingGeneration: UInt64 { get }
	var demandPresentationHealth: DemandPresentationHealth { get }
	func warmSuspendDemandVideoLane() -> DemandVideoSuspensionResult
	func retainAudioAfterDemandVideoFailure() -> DemandVideoSuspendToken?
	var audioOutputAvailability: MediaAudioOutputAvailability { get }
	func setAudioOutputStateChangeHandler(_ handler: (@MainActor () -> Void)?)
	func reconcileAudioOutputForAuthorizedPlayback() -> Bool
	func prepareDemandVideoLaneForForeground(
		_ token: DemandVideoSuspendToken
	) async -> DemandVideoLanePreparationResult
	func resumeDemandVideoLane(
		_ token: DemandVideoSuspendToken,
		renderGeneration: Int
	) async -> Bool
	func restoreDemandInlinePresentation(renderGeneration: Int) async -> Bool
	func flushAndPrimeDemandRenderer(renderGeneration: Int) -> Bool
	func recreateDemandVideoDecoder() async -> Bool
	func noteDemandInlineAttachment(
		renderGeneration: Int,
		isVisible: Bool,
		boundsUsable: Bool
	)
	func refreshDemandPresentationImageHold()
	func setDemandPresentationProofHandler(
		_ handler: (@MainActor @Sendable (DemandPresentationSample) -> Void)?
	)
	func setDemandPresentationFailureHandler(
		_ handler: (@MainActor @Sendable (DemandPresentationFailure, Int?) -> Void)?
	)
	func setDemandPiPNativeTransitionHandler(
		_ handler: (@MainActor @Sendable (DemandPiPNativeTransition) -> Void)?
	)
	func setDemandPiPRestoreRequestHandler(
		_ handler: (@MainActor @Sendable (UInt64) -> Void)?
	)
	func completeDemandPiPRestore(token: UInt64, success: Bool)
	func forceRetireDemandPiP()

	// MARK: - Info

	func videoTracks() -> [PlayerTrackInfo]
	var dynamicInfo: PlayerDynamicStats? { get }
	func thumbnailAtCurrentTime() async -> UIImage?

	func invalidateFrameStats()

	func updateDemandVideoLivenessContext(_ context: DemandVideoLivenessContext?)

	// MARK: - Events

	var onStateChanged: (@MainActor @Sendable (PlayerStateEvent) -> Void)? { get set }
	func setFirstVideoFrameHandler(
		_ handler: (@MainActor @Sendable (_ generation: UInt64) -> Void)?
	)
	func setRuntimeFaultHandler(
		_ handler: (@MainActor @Sendable (MediaRuntimeFault) -> Void)?
	)
	var onTickWithGeneration: (@MainActor @Sendable (_ currentTime: TimeInterval, _ totalTime: TimeInterval, _ generation: UInt64, _ startupTraceToken: StartupTrace.Token?) -> Void)? { get set }
	var onBufferChanged: (@MainActor @Sendable (_ consumeTime: TimeInterval) -> Void)? { get set }
}

extension PlayerBackend {
	public var effectivePlaybackRate: Float {
		isPlaying ? playbackRate : 0
	}

	public func captureStillFrame(mirrored: Bool) async -> CGImage? {
		guard let source = currentDisplayedFrameCaptureSource() else { return nil }
		return PlayerStillFrameCapture.image(from: source.pixelBuffer, mirrored: mirrored)
	}

	public var equalizerConfiguration: PlayerEqualizerConfiguration {
		get { .defaults }
		set { _ = newValue }
	}
	public var equalizerStatus: PlayerEqualizerStatus { .unsupported("This backend does not support EQ") }
	public var videoEnhancementConfiguration: VideoEnhancementConfiguration {
		get { .disabled }
		set { _ = newValue }
	}
	public var videoEnhancementTelemetry: VideoEnhancementTelemetry {
		.bypassed(reason: "libVLC unsupported")
	}
	public var audioMaintenanceAdmission: (@MainActor () -> AudioMaintenancePermit?)? {
		get { nil }
		set { _ = newValue }
	}
	public func revokeAudioMaintenancePermission() {}
	public var supportsSystemSubtitleGeneration: Bool { false }
	public func setSubtitlePCMTap(_: AudioPCMSubtitleTap?) {}
	public func snapshotUpcomingAudioForHaptics(maxSeconds: TimeInterval) -> [AudioPCMSubtitleChunk] {
		_ = maxSeconds
		return []
	}

	public var bufferDisplaySample: MediaBufferDisplaySample? { nil }

	public func currentDisplayedFrameForTransition() -> UIImage? { nil }
	public func currentDisplayedFrameCaptureSource() -> DisplayedFrameCaptureSource? { nil }
	public func currentAmbientPixelBufferSource() -> DisplayedFrameCaptureSource? { nil }
	public func currentAmbientSampleImage(targetSize: CGSize) -> UIImage? {
		_ = targetSize
		return nil
	}

	public func setDemandPresentationCornerRadius(_ radius: CGFloat) {
		_ = radius
	}

	public func setFirstVideoFrameHandler(
		_: (@MainActor @Sendable (UInt64) -> Void)?
	) {}

	public func setRuntimeFaultHandler(
		_: (@MainActor @Sendable (MediaRuntimeFault) -> Void)?
	) {}

	public func updateDemandVideoLivenessContext(_: DemandVideoLivenessContext?) {}

	public var hasObservedPiPLease: Bool { false }

	public func setObservedPiPLeaseChangeHandler(
		_: (@MainActor @Sendable (Bool) -> Void)?
	) {}

	public func noteDemandPiPEnvironmentWillResignActive() {}
	public func abandonDemandPiPStart() {}
	public func reconcileDemandPiPPresentationAfterActivation(
		renderGeneration: Int
	) async -> Bool { true }

	public func setPiPTransportEdgeHandler(
		_: (@MainActor @Sendable (PlayerBackendPiPTransportEdge) -> Void)?
	) {}

	public func applyPlaybackContinuationConfiguration(
		_: PlaybackContinuationConfiguration
	) -> PlaybackContinuationApplyResult {
		.unchanged(hostRevision: 0)
	}

	public var demandPresentationSessionGeneration: UInt64 { 0 }
	public var demandPiPBindingGeneration: UInt64 { 0 }
	public var demandPresentationHealth: DemandPresentationHealth { .missingSurface }
	public func warmSuspendDemandVideoLane() -> DemandVideoSuspensionResult { .unsupported }
	public func retainAudioAfterDemandVideoFailure() -> DemandVideoSuspendToken? { nil }
	public var audioOutputAvailability: MediaAudioOutputAvailability { .stopped }
	public func setAudioOutputStateChangeHandler(_: (@MainActor () -> Void)?) {}
	public func reconcileAudioOutputForAuthorizedPlayback() -> Bool { false }
	public func prepareDemandVideoLaneForForeground(
		_: DemandVideoSuspendToken
	) async -> DemandVideoLanePreparationResult {
		.failed(.unsupportedVideoContinuity)
	}
	public func resumeDemandVideoLane(
		_: DemandVideoSuspendToken,
		renderGeneration _: Int
	) async -> Bool { false }
	public func restoreDemandInlinePresentation(renderGeneration _: Int) async -> Bool { false }
	public func flushAndPrimeDemandRenderer(renderGeneration _: Int) -> Bool { false }
	public func recreateDemandVideoDecoder() async -> Bool { false }
	public func noteDemandInlineAttachment(
		renderGeneration _: Int,
		isVisible _: Bool,
		boundsUsable _: Bool
	) {}
	public func refreshDemandPresentationImageHold() {}
	public func setDemandPresentationProofHandler(
		_: (@MainActor @Sendable (DemandPresentationSample) -> Void)?
	) {}
	public func setDemandPresentationFailureHandler(
		_: (@MainActor @Sendable (DemandPresentationFailure, Int?) -> Void)?
	) {}
	public func setDemandPiPNativeTransitionHandler(
		_: (@MainActor @Sendable (DemandPiPNativeTransition) -> Void)?
	) {}
	public func setDemandPiPRestoreRequestHandler(
		_: (@MainActor @Sendable (UInt64) -> Void)?
	) {}
	public func completeDemandPiPRestore(token _: UInt64, success _: Bool) {}
	public func forceRetireDemandPiP() { stopPiP() }
}

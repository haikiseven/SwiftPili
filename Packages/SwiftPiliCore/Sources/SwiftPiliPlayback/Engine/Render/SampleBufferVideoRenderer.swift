import AVFoundation
import AVKit
import CoreImage
import CoreMedia
import CoreVideo
import SwiftPiliFoundation
import UIKit

private func finitePresentationIntervalEnd(
	start: TimeInterval,
	duration: TimeInterval
) -> TimeInterval? {
	guard start.isFinite, duration.isFinite, duration > 0 else {
		return nil
	}
	let end = start + duration
	return end.isFinite ? end : nil
}

public struct DemandRendererSurfaceReadiness: Equatable, Sendable {
	public let isInWindow: Bool
	public let boundsUsable: Bool
	public let displayLayerReady: Bool

	public init(isInWindow: Bool, boundsUsable: Bool, displayLayerReady: Bool) {
		self.isInWindow = isInWindow
		self.boundsUsable = boundsUsable
		self.displayLayerReady = displayLayerReady
	}

	public var provesDisplayReadiness: Bool {
		isInWindow && boundsUsable && displayLayerReady
	}
}

public enum DemandInlinePresentationAdoption: Equatable, Sendable {
	case adopted
	case needsFlush
	case rendererFailed
	case missingSurface
}

public enum DemandFramePresentationResult {
	case enqueued
	case waitingOnEnhancement
	case blockedOnASBD
	case recoveredNeedsRefeed
	case terminalFault(MediaRuntimeFault)
}

@MainActor
public final class SampleBufferVideoRenderer: NSObject, MediaVideoPresentation, MediaPiPLeaseEventSource, @preconcurrency AVPictureInPictureControllerDelegate {
	private static var nextDebugRendererID: UInt64 = 0

	public let hostViewController: UIViewController
	private let displayView: SampleBufferDisplayView
	private let presentationHoldView: PresentationImageHoldView
	private let synchronizer = AVSampleBufferRenderSynchronizer()
	private var demandOutputFloor: TimeInterval = 0
	private lazy var thumbnailContext = CIContext()
	private var cachedVideoFormatDescription: CMVideoFormatDescription?
	private var lastPublishedFormatDescription: CMVideoFormatDescription?
	private var lastPublishedNominalFrameRate: Float = 0
	public var onVideoFormatDescriptionChanged: (@MainActor @Sendable (_ formatDescription: CMVideoFormatDescription, _ nominalFrameRate: Float) -> Void)?
	private let hostSurfaceView: SampleBufferHostView
	private var presentedFrames = PresentedFrameHistory()
	private var latestAmbientPixelBuffer: CVPixelBuffer? { presentedFrames.latest }
	private var isRendererAttached = false
	public private(set) var debugRendererID: UInt64
	public private(set) var presentCount = 0
	private var scaleMode: VideoScaleMode = .fit
	private var presentationCornerRadius: CGFloat = 0
	private var pipController: AVPictureInPictureController?
	private let pipPlaybackDelegate = EnginePiPPlaybackDelegate()
	private var pipLeaseChangeHandler: (@MainActor @Sendable (Bool) -> Void)?
	private var pipNativeTransitionHandler: (@MainActor @Sendable (DemandPiPNativeEvent) -> Void)?
	private var pipRestoreRequestHandler: (@MainActor @Sendable (UInt64) -> Void)?
	private var nextPiPRestoreToken: UInt64 = 0
	private var pendingPiPRestoreCompletions: [UInt64: (Bool) -> Void] = [:]
	private var pipLeaseState = EnginePiPLeaseState()
	public private(set) var isPiPActive = false
	public private(set) var pipStartAttempted = false
	private var pipStartPending = false
	public private(set) var displayRate: Float = 0
	public private(set) var lastDisplayMediaTime: TimeInterval = 0
	public private(set) var flushCount = 0
	public private(set) var lastEnqueuedPTS: TimeInterval?
	private var presentationProgressSerial: UInt64 = 0
	private var lastPresentationProgressUptime: TimeInterval?
	private let mediaTimescale: CMTimeScale = 60_000
	private var consecutiveRendererFaultCount = 0
	private static let terminalRendererFaultThreshold = 3
	private var hasTerminalRendererFault: Bool {
		consecutiveRendererFaultCount >= Self.terminalRendererFaultThreshold
	}
	private var mediaDataWhenReadyHandler: (() -> Void)?
	private var isRequestingMediaData = false
	private var didLogFirstEnqueueDisplaySnapshot = false
	private var isWarmSuspended = false
	private var inlineRenderGeneration = 0
	private var inlineHostVisible = false
	private var inlineBoundsUsable = false
	private struct PresentationProofState: Equatable {
		private(set) var isAwaiting = false
		private(set) var candidatePTS: TimeInterval?
		private(set) var minimumFramePTS: TimeInterval?

		mutating func arm(minimumFramePTS: TimeInterval? = nil) {
			isAwaiting = true
			candidatePTS = nil
			self.minimumFramePTS = minimumFramePTS
		}

		mutating func clear() {
			isAwaiting = false
			candidatePTS = nil
			minimumFramePTS = nil
		}

		mutating func clearCandidate() {
			candidatePTS = nil
		}

		mutating func clearCandidateAndFloor() {
			clearCandidate()
			minimumFramePTS = nil
		}

		mutating func observe(
			framePTS: TimeInterval,
			frameDuration: TimeInterval,
			hostIsVisible: Bool,
			hostBoundsUsable: Bool,
			surfaceReadiness: DemandRendererSurfaceReadiness,
			rendererHealthy: Bool,
			isWarmSuspended: Bool
		) -> (firstPTS: TimeInterval, proofPTS: TimeInterval)? {
			guard isAwaiting,
				  !isWarmSuspended,
				  hostIsVisible,
				  hostBoundsUsable,
				  surfaceReadiness.isInWindow,
				  surfaceReadiness.boundsUsable,
				  rendererHealthy,
				  framePTS.isFinite,
				  frameDuration.isFinite,
				  frameDuration > 0,
				  finitePresentationIntervalEnd(
					  start: framePTS,
					  duration: frameDuration
				  ) != nil,
				  minimumFramePTS.map({
					  framePTS + 1e-9 >= $0
				  }) ?? true else {
				return nil
			}
			guard let firstPTS = candidatePTS else {
				candidatePTS = framePTS
				return nil
			}
			guard abs(framePTS - firstPTS) > 1e-9,
				  surfaceReadiness.provesDisplayReadiness else {
				return nil
			}
			isAwaiting = false
			candidatePTS = nil
			return (firstPTS, framePTS)
		}
	}
	private var presentationProofState = PresentationProofState()
	private var presentationProofFloor: TimeInterval?
	private var presentationProofHandler: (@MainActor @Sendable (Int, TimeInterval, Bool) -> Void)?
	private enum PresentationImageHoldOrigin: Equatable {
		case paused
		case warmSuspension
		case runtimeFaultHandoff
	}
	private struct PresentationImageHoldState: Equatable {
		let id: UInt64
		let capturedRenderGeneration: Int
		var origin: PresentationImageHoldOrigin
		var renderGeneration: Int?
	}
	private var presentationImageHoldState: PresentationImageHoldState?
	private var retainedPresentationPixelBuffer: CVPixelBuffer?
	private var nextPresentationImageHoldID: UInt64 = 0
	private var presentationImageHoldSurfaceLossLogCount = 0
	private struct PresentationHoldRecoveryOperation: Equatable, Sendable {
		let id: UInt64
		let holdID: UInt64
		let rendererID: ObjectIdentifier
	}
	private var presentationHoldRecoveryOperation: PresentationHoldRecoveryOperation?
	private var nextHoldRecoveryOperationID: UInt64 = 0
	private weak var lastPresentationWindow: UIWindow?
	private var lastPresentationSurfaceBounds: CGSize = .zero

	public var presentationProgressWitness: DemandPresentationProgressWitness {
		DemandPresentationProgressWitness(
			serial: presentationProgressSerial,
			lastProgressUptime: lastPresentationProgressUptime
		)
	}

	public var currentPresentationRenderGeneration: Int {
		inlineRenderGeneration
	}

	private static func allocateDebugRendererID() -> UInt64 {
		nextDebugRendererID &+= 1
		if nextDebugRendererID == 0 {
			nextDebugRendererID = 1
		}
		return nextDebugRendererID
	}

	public override init() {
		debugRendererID = Self.allocateDebugRendererID()
		let view = SampleBufferDisplayView(frame: .zero)
		view.backgroundColor = .clear
		view.isOpaque = false
		view.sampleBufferLayer.backgroundColor = UIColor.clear.cgColor
		let holdView = PresentationImageHoldView(frame: .zero)
		holdView.backgroundColor = .clear
		holdView.isOpaque = false
		holdView.sampleBufferLayer.backgroundColor = UIColor.clear.cgColor
		holdView.isHidden = true
		holdView.isUserInteractionEnabled = false
		let surfaceHost = SampleBufferHostView(displayView: view, holdView: holdView)
		let vc = SampleBufferHostViewController(surfaceView: surfaceHost)
		hostSurfaceView = surfaceHost
		hostViewController = vc
		displayView = view
		presentationHoldView = holdView
		super.init()
		applyScaleMode()
		attachSynchronizerIfNeeded()
		synchronizer.setRate(0, time: .zero)
		displayRate = 0
		lastDisplayMediaTime = 0
		displayView.onPresentationSurfaceChanged = { [weak self] in
			self?.presentationSurfaceGeometryDidChange()
		}
	}

	// MARK: - PiP

	@discardableResult
	public func startPiP() -> Bool {
		pipStartAttempted = true
		guard !pipStartPending else {
			PlayerLog.log("[PathA] PiP start already pending — awaiting native outcome")
			return true
		}
		guard pipLeaseChangeHandler != nil, pipPlaybackDelegate.hasTransportDelegate else {
			PlayerLog.log(
				"[PathA] PiP disabled — observed lease/transport bridge unavailable"
			)
			return false
		}
		guard AVPictureInPictureController.isPictureInPictureSupported() else {
			PlayerLog.log("[PathA] PiP not supported on this device/simulator")
			return false
		}
		if pipController == nil {
			preparePiPControllerIfPossible()
		}
		guard let pipController else {
			PlayerLog.log("[PathA] PiP controller unavailable for ASBD layer")
			return false
		}
		guard pipController.isPictureInPicturePossible else {
			PlayerLog.log("[PathA] PiP not possible yet (no window or media)")
			return false
		}
		guard !isPiPActive else { return true }
		pipStartPending = true
		pipController.startPictureInPicture()
		PlayerLog.log("[PathA] PiP start requested — awaiting didStart")
		return true
	}

	public func abandonPendingPiPStart() {
		guard pipStartPending, !isPiPActive else { return }
		let oldController = pipController
		oldController?.stopPictureInPicture()
		oldController?.delegate = nil
		pipPlaybackDelegate.bind(to: nil)
		pipController = nil
		let leaseWasObservedDuringCancellation = pipLeaseState.isActive || isPiPActive
		if leaseWasObservedDuringCancellation {
			pipLeaseChangeHandler?(false)
		}
		pipLeaseState.reset()
		isPiPActive = false
		pipStartPending = false
		pipStartAttempted = false
		if pipLeaseChangeHandler != nil, pipPlaybackDelegate.hasTransportDelegate {
			preparePiPControllerIfPossible()
		}
		PlayerLog.log("[PathA] PiP pending start abandoned — controller identity retired")
	}

	public func stopPiP() {
		pipController?.stopPictureInPicture()
		PlayerLog.log("[PathA] PiP stop requested — awaiting didStop")
	}

	public func setPiPNativeTransitionHandler(
		_ handler: (@MainActor @Sendable (DemandPiPNativeEvent) -> Void)?
	) {
		pipNativeTransitionHandler = handler
	}

	public func setPiPRestoreRequestHandler(
		_ handler: (@MainActor @Sendable (UInt64) -> Void)?
	) {
		pipRestoreRequestHandler = handler
		if handler == nil {
			let pending = pendingPiPRestoreCompletions.values
			pendingPiPRestoreCompletions.removeAll()
			for completion in pending {
				completion(false)
			}
		}
	}

	public func completePiPRestore(token: UInt64, success: Bool) {
		guard let completion = pendingPiPRestoreCompletions.removeValue(forKey: token) else {
			return
		}
		logPiPSurfaceBoundary(
			"restoreCompletion token=\(token) success=\(success ? 1 : 0)"
		)
		completion(success)
	}

	public func setPiPLeaseChangeHandler(
		_ handler: (@MainActor @Sendable (Bool) -> Void)?
	) {
		pipLeaseChangeHandler = handler
		if handler == nil {
			let oldController = pipController
			oldController?.delegate = nil
			pipPlaybackDelegate.bind(to: nil)
			pipController = nil
			pipLeaseState.reset()
			isPiPActive = false
			pipStartAttempted = false
			pipStartPending = false
		} else if pipController == nil, pipPlaybackDelegate.hasTransportDelegate {
			preparePiPControllerIfPossible()
		}
	}

	public func setPiPTransportDelegate(_ delegate: (any EnginePiPTransportDelegate)?) {
		pipPlaybackDelegate.transportDelegate = delegate
		if delegate != nil, pipLeaseChangeHandler != nil, pipController == nil {
			preparePiPControllerIfPossible()
		}
	}

	public func updatePiPPlaybackState(
		currentTime: TimeInterval,
		duration: TimeInterval,
		isPlaying: Bool
	) {
		pipPlaybackDelegate.update(
			currentTime: currentTime,
			duration: duration,
			isPlaying: isPlaying
		)
		#if !os(tvOS)
		if #available(iOS 15.0, *) {
			pipController?.canStartPictureInPictureAutomaticallyFromInline = isPlaying
		}
		#endif
		pipController?.invalidatePlaybackState()
	}

	public var allowsAutomaticPiPFromInline: Bool {
		#if !os(tvOS)
		if #available(iOS 15.0, *), let pipController {
			return pipController.canStartPictureInPictureAutomaticallyFromInline
		}
		#endif
		return pipPlaybackDelegate.isPlaying
	}

	private func preparePiPControllerIfPossible() {
		guard pipLeaseChangeHandler != nil,
			  pipPlaybackDelegate.hasTransportDelegate else {
			return
		}
		pipController?.delegate = nil
		pipController = nil
		if #available(iOS 15.0, *) {
			let contentSource = AVPictureInPictureController.ContentSource(
				sampleBufferDisplayLayer: displayView.sampleBufferLayer,
				playbackDelegate: pipPlaybackDelegate
			)
			let controller = AVPictureInPictureController(contentSource: contentSource)
			#if !os(tvOS)
			controller.canStartPictureInPictureAutomaticallyFromInline = pipPlaybackDelegate.isPlaying
			#endif
			controller.delegate = self
			pipController = controller
			pipPlaybackDelegate.bind(to: controller)
		}
	}

	private func applyPiPLeaseEvent(
		_ event: EnginePiPLeaseEvent,
		controller: AVPictureInPictureController?
	) {
		guard pipLeaseChangeHandler != nil else { return }
		if let controller, pipController !== controller {
			return
		}
		guard pipLeaseState.apply(event) else { return }
		isPiPActive = pipLeaseState.isActive
		pipLeaseChangeHandler?(pipLeaseState.isActive)
		PlayerLog.log(
			"[PathA] PiP observed lease active=" +
			(pipLeaseState.isActive ? "1" : "0") +
			" event=" + event.rawValue
		)
	}

	// MARK: - AVPictureInPictureControllerDelegate

	public func pictureInPictureControllerWillStartPictureInPicture(
		_ pictureInPictureController: AVPictureInPictureController
	) {
		guard pipController === pictureInPictureController else { return }
		pipNativeTransitionHandler?(.willStart)
	}

	public func pictureInPictureControllerDidStartPictureInPicture(
		_ pictureInPictureController: AVPictureInPictureController
	) {
		guard pipController === pictureInPictureController else { return }
		pipStartPending = false
		pipStartAttempted = false
		pipNativeTransitionHandler?(.didStart)
		applyPiPLeaseEvent(.didStart, controller: pictureInPictureController)
	}

	public func pictureInPictureController(
		_ pictureInPictureController: AVPictureInPictureController,
		failedToStartPictureInPictureWithError error: Error
	) {
		guard pipController === pictureInPictureController else { return }
		pipStartPending = false
		pipStartAttempted = false
		PlayerLog.log("[PathA] PiP failed to start: \(error.localizedDescription)")
		pipNativeTransitionHandler?(.failedToStart)
		applyPiPLeaseEvent(.failedToStart, controller: pictureInPictureController)
	}

	public func pictureInPictureControllerWillStopPictureInPicture(
		_ pictureInPictureController: AVPictureInPictureController
	) {
		guard pipController === pictureInPictureController else { return }
		logPiPSurfaceBoundary("nativeWillStop")
		pipNativeTransitionHandler?(.willStop)
	}

	public func pictureInPictureControllerDidStopPictureInPicture(
		_ pictureInPictureController: AVPictureInPictureController
	) {
		guard pipController === pictureInPictureController else { return }
		pipStartPending = false
		pipStartAttempted = false
		logPiPSurfaceBoundary("nativeDidStop")
		pipNativeTransitionHandler?(.didStop)
		applyPiPLeaseEvent(.didStop, controller: pictureInPictureController)
	}

	public func pictureInPictureController(
		_ pictureInPictureController: AVPictureInPictureController,
		restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
	) {
		guard pipController === pictureInPictureController,
			  pipRestoreRequestHandler != nil else {
			completionHandler(false)
			return
		}
		enqueuePiPRestore(completionHandler)
	}

	private func enqueuePiPRestore(_ completionHandler: @escaping (Bool) -> Void) {
		guard let pipRestoreRequestHandler else {
			completionHandler(false)
			return
		}
		nextPiPRestoreToken &+= 1
		if nextPiPRestoreToken == 0 { nextPiPRestoreToken = 1 }
		let token = nextPiPRestoreToken
		pendingPiPRestoreCompletions[token] = completionHandler
		logPiPSurfaceBoundary("restoreDelegate token=\(token)")
		pipRestoreRequestHandler(token)
	}

	public func setScaleMode(_ mode: VideoScaleMode) {
		scaleMode = mode
		applyScaleMode()
	}

	private func logPiPSurfaceBoundary(_ edge: String) {
		guard PlayerLog.isCapturing else { return }

		func describe(_ view: UIView) -> String {
			let bounds = view.bounds
			let presentationFrame = view.layer.presentation()?.frame
			let presentation = presentationFrame.map {
				"p=\(Int($0.minX.rounded())),\(Int($0.minY.rounded()))"
					+ "-\(Int($0.width.rounded()))x\(Int($0.height.rounded()))"
			} ?? "p=-"
			return "b=\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded()))"
				+ " w=\(view.window != nil ? 1 : 0)"
				+ " hidden=\(view.isHidden ? 1 : 0)"
				+ " alpha=\(view.alpha > 0.001 ? 1 : 0)"
				+ " mask=\(view.layer.masksToBounds ? 1 : 0)"
				+ " r=\(Int(view.layer.cornerRadius.rounded()))"
				+ " super=\(view.superview.map { String(describing: type(of: $0)) } ?? "-")"
				+ " \(presentation)"
		}

		PlayerLog.log(
			"[Surface][PiPTrace] \(edge) "
				+ "sameRoot=\(hostViewController.view === displayView ? 1 : 0) "
				+ "source{\(describe(displayView))} "
				+ "host{\(describe(hostViewController.view))} "
				+ "hold{\(describe(presentationHoldView))}"
		)
	}

	public func setPresentationCornerRadius(_ radius: CGFloat) {
		let radius = max(0, radius)
		let views: [UIView] = [hostViewController.view, displayView, presentationHoldView]
		for view in views {
			view.layer.cornerRadius = radius
			view.layer.cornerCurve = .continuous
			view.layer.masksToBounds = radius > 0
			view.clipsToBounds = radius > 0
		}
		hostSurfaceView.setNeedsLayout()
		guard presentationCornerRadius != radius else { return }
		presentationCornerRadius = radius
		logPiPSurfaceBoundary("mask radius=\(Int(radius.rounded()))")
		PlayerLog.log(
			"[Surface] PiP source mask radius=\(Int(radius.rounded())) " +
				"host=\(hostViewController.view.layer.masksToBounds ? 1 : 0) " +
				"display=\(displayView.layer.masksToBounds ? 1 : 0) " +
				"hold=\(presentationHoldView.layer.masksToBounds ? 1 : 0)"
		)
	}

	// MARK: - Presentation horizon

	private var maxEnqueuedPresentationEnd: TimeInterval = 0

	public func enqueuedAheadSeconds(from mediaTime: TimeInterval) -> TimeInterval {
		guard mediaTime.isFinite else { return 0 }
		let horizon = maxEnqueuedPresentationEnd.isFinite ? maxEnqueuedPresentationEnd : 0
		return max(0, horizon - max(0, mediaTime))
	}

	public var videoEnhancementConfiguration: VideoEnhancementConfiguration = .disabled

	public var videoEnhancementTelemetry: VideoEnhancementTelemetry {
		.bypassed(reason: "Unsupported")
	}

	public var preferredPresentLeadSeconds: TimeInterval { 0.3 }

	public func prewarmEnhancementIfNeeded(with _: MediaVideoFrame) {}

	public func setDisplayPlayback(rate: Float, mediaTime: TimeInterval) {
		let native = displayView.sampleBufferLayer.sampleBufferRenderer
		let rendererFault = native.status == .failed || native.requiresFlushToResumeDecoding
		if rendererFault { maxEnqueuedPresentationEnd = 0 }
		attachSynchronizerIfNeeded()
		let safeRate = rate.isFinite ? max(0, rate) : 0
		let pinned = mediaTime.isFinite ? max(0, mediaTime) : 0
		let pinTime = CMTime(seconds: pinned, preferredTimescale: mediaTimescale)
		synchronizer.setRate(safeRate, time: pinTime)
		displayRate = safeRate
		lastDisplayMediaTime = pinned
	}

	public func present(_ frame: MediaVideoFrame) throws {
		try validatePresentationFrame(frame)
		attachSynchronizerIfNeeded()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		_ = recoverFaultedRenderer(renderer)
		switch try enqueueSingleFrame(frame, renderer: renderer, isMidpoint: false) {
		case .enqueued: return
		case .blocked: throw MediaEngineError.renderFailed("ASBD not ready for more media data")
		case .rendererFault: throw MediaEngineError.renderFailed("ASBD fault during presentation")
		}
	}

	public var canPreviewPausedFrame: Bool {
		displayView.sampleBufferLayer.sampleBufferRenderer.isReadyForMoreMediaData
	}

	public func previewPausedFrame(_ frame: MediaVideoFrame) throws {
		try validatePresentationFrame(frame)
		attachSynchronizerIfNeeded()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		_ = recoverFaultedRenderer(renderer)
		guard renderer.isReadyForMoreMediaData else {
			throw MediaEngineError.renderFailed("Paused preview renderer is busy")
		}
		renderer.enqueue(try Self.makeImmediateImageSampleBuffer(pixelBuffer: frame.pixelBuffer))
		presentedFrames.showImmediately(frame.pixelBuffer)
	}

	public func updateDemandPresentationFloor(_ floor: TimeInterval) {
		guard floor.isFinite, floor != demandOutputFloor else { return }
		demandOutputFloor = floor
	}

	private func validatePresentationFrame(_ frame: MediaVideoFrame) throws {
		guard finitePresentationIntervalEnd(start: frame.pts, duration: frame.duration) != nil,
			  presentationProofFloor.map({ frame.pts + 1e-9 >= $0 }) ?? true else {
			throw MediaEngineError.renderFailed("frame below current presentation floor")
		}
	}

	private enum NativeFrameAdmission {
		case enqueued
		case blocked
		case rendererFault
	}

	@discardableResult
	private func recoverFaultedRenderer(_ renderer: AVSampleBufferVideoRenderer) -> Bool {
		guard renderer.status == .failed || renderer.requiresFlushToResumeDecoding else { return false }
		maxEnqueuedPresentationEnd = 0
		presentedFrames.removeAll()
		renderer.flush()
		flushCount += 1
		consecutiveRendererFaultCount = 0
		presentationProofState.clearCandidate()
		return true
	}

	private func recordRendererFault(
		_ renderer: AVSampleBufferVideoRenderer,
		reason: String
	) -> DemandFramePresentationResult {
		consecutiveRendererFaultCount += 1
		guard hasTerminalRendererFault else { return .recoveredNeedsRefeed }
		let code = (renderer.error as NSError?)?.code ?? 0
		let fault = MediaRuntimeFault(
			subsystem: .videoRenderer,
			stage: .render,
			classification: .malfunction,
			recoverability: .automaticSourceAwareReopen,
			diagnostics: MediaRuntimeFaultDiagnostics(
				status: Int32(code),
				label: "asbd-fault",
				details: "\(reason) count=\(consecutiveRendererFaultCount)"
			)
		)
		return .terminalFault(fault)
	}

	private func enqueueSingleFrame(
		_ frame: MediaVideoFrame,
		renderer: AVSampleBufferVideoRenderer,
		isMidpoint: Bool,
		sampleDurationOverride: TimeInterval? = nil,
		commitsProgress: Bool? = nil
	) throws -> NativeFrameAdmission {
		let shouldCommitProgress = commitsProgress ?? !isMidpoint
		guard !recoverFaultedRenderer(renderer) else { return .rendererFault }
		let isReadyForMoreMediaData = renderer.isReadyForMoreMediaData
		guard isReadyForMoreMediaData else { return .blocked }
		let naturalSize = CVImageBufferGetDisplaySize(frame.pixelBuffer)
		if naturalSize.width > 0, naturalSize.height > 0 {
			hostSurfaceView.updateVideoNaturalSize(naturalSize)
		}
		let sample = try makeEnqueuedSampleBuffer(
			pixelBuffer: frame.pixelBuffer,
			pts: frame.pts,
			duration: sampleDurationOverride ?? frame.duration,
			timescale: mediaTimescale
		)

		renderer.enqueue(sample)
		guard !recoverFaultedRenderer(renderer) else { return .rendererFault }
		if shouldCommitProgress { consecutiveRendererFaultCount = 0 }
		presentedFrames.append(frame.pixelBuffer, pts: frame.pts, now: displayClockSeconds)
		guard shouldCommitProgress else {
			return .enqueued
		}
		if let end = finitePresentationIntervalEnd(start: frame.pts, duration: frame.duration) {
			maxEnqueuedPresentationEnd = max(maxEnqueuedPresentationEnd, end)
		}
		presentCount += 1
		lastEnqueuedPTS = frame.pts
		presentationProgressSerial &+= 1
		if presentationProgressSerial == 0 { presentationProgressSerial = 1 }
		lastPresentationProgressUptime = ProcessInfo.processInfo.systemUptime
		if presentationProofState.isAwaiting {
			reduceAndPublishPresentationProof(
				framePTS: frame.pts,
				frameDuration: frame.duration,
				surfaceReadiness: currentPresentationSurfaceReadiness(),
				rendererHealthy: renderer.status != .failed
					&& !renderer.requiresFlushToResumeDecoding,
				expectedHoldID: presentationImageHoldState?.id
			)
		}
		if !isMidpoint, !didLogFirstEnqueueDisplaySnapshot {
			didLogFirstEnqueueDisplaySnapshot = true
			let surfaceReadiness = currentPresentationSurfaceReadiness()
			let displayReady = surfaceReadiness.displayLayerReady ? "1" : "0"
			let status = String(
				String(describing: renderer.status)
					.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
					.prefix(32)
			)
			let safePTS = frame.pts.isFinite ? max(0, frame.pts) : 0
			PlayerLog.log(
				"[PathA] ASBD first enqueue display rendererID=\(debugRendererID) " +
				"pts=\(String(format: "%.3f", safePTS)) status=\(status) " +
				"readyBefore=\(isReadyForMoreMediaData ? 1 : 0) " +
				"readyAfter=\(renderer.isReadyForMoreMediaData ? 1 : 0) " +
				"readyDisplayAfter=\(displayReady) " +
				"surfaceWindow=\(surfaceReadiness.isInWindow ? 1 : 0) " +
				"surfaceBounds=\(surfaceReadiness.boundsUsable ? 1 : 0) " +
				"requiresFlushAfter=\(renderer.requiresFlushToResumeDecoding ? 1 : 0)"
			)
		}
		return .enqueued
	}

	public var displayClockSeconds: TimeInterval {
		CMTimeGetSeconds(synchronizer.currentTime())
	}

	public var isReadyForMoreMediaData: Bool {
		attachSynchronizerIfNeeded()
		guard !hasTerminalRendererFault else { return false }
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
			return true
		}
		return renderer.isReadyForMoreMediaData
	}

	public var demandPresentationHealth: DemandPresentationHealth {
		attachSynchronizerIfNeeded()
		if isWarmSuspended { return .warmSuspended }
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if renderer.requiresFlushToResumeDecoding { return .needsFlush }
		if renderer.status == .failed { return .rendererFailed }
		let surfaceReadiness = currentPresentationSurfaceReadiness()
		guard inlineHostVisible, inlineBoundsUsable,
			  surfaceReadiness.isInWindow,
			  surfaceReadiness.boundsUsable else {
			return .missingSurface
		}
		return .attachedButUnproven
	}

	public var pipPresentationHealth: DemandPresentationHealth {
		attachSynchronizerIfNeeded()
		if isWarmSuspended { return .warmSuspended }
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if renderer.requiresFlushToResumeDecoding { return .needsFlush }
		if renderer.status == .failed { return .rendererFailed }
		let ready: Bool
		if #available(iOS 17.4, *) {
			ready = displayView.sampleBufferLayer.isReadyForDisplay
		} else {
			ready = renderer.status == .rendering
		}
		return ready ? .attachedButUnproven : .missingSurface
	}

	public func currentDisplayedFrameCaptureSource() -> DisplayedFrameCaptureSource? {
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		let pixelBuffer = frontmostNonWarmPresentationPixelBuffer()
			?? renderer.displayedPixelBuffer()
			?? (isWarmSuspended ? nil : presentedFrames.displayed(at: displayClockSeconds))
		guard let pixelBuffer else { return nil }
		return DisplayedFrameCaptureSource(
			pixelBuffer: pixelBuffer,
			displayScale: max(resolvedDisplayScale(), 1)
		)
	}

	private func resolvedDisplayScale() -> CGFloat {
		if let windowScale = displayView.window?.windowScene?.screen.scale, windowScale > 0 {
			return windowScale
		}
		return displayView.traitCollection.displayScale > 0 ? displayView.traitCollection.displayScale : 2
	}

	public func currentDisplayedImage() -> UIImage? {
		guard let source = currentDisplayedFrameCaptureSource() else { return nil }
		let image = CIImage(cvPixelBuffer: source.pixelBuffer)
		let extent = image.extent.integral
		guard extent.width > 0, extent.height > 0 else { return nil }
		let maxDimension: CGFloat = 640
		let scale = min(1, maxDimension / max(extent.width, extent.height))
		let scaled = scale < 1
			? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
			: image
		let cgImage = thumbnailContext.createCGImage(scaled, from: scaled.extent.integral)
		guard let cgImage else {
			return nil
		}
		return UIImage(
			cgImage: cgImage,
			scale: source.displayScale,
			orientation: .up
		)
	}

	public func currentAmbientPixelBufferSource() -> DisplayedFrameCaptureSource? {
		if let held = frontmostNonWarmPresentationPixelBuffer() {
			return DisplayedFrameCaptureSource(pixelBuffer: held, displayScale: 1)
		}
		guard !isWarmSuspended, let latestAmbientPixelBuffer else { return nil }
		// AVFoundation only exposes the displayed buffer at rate zero. While playing,
		// sample the last frame accepted by the renderer without pausing the clock.
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		let displayed = displayRate == 0 ? renderer.displayedPixelBuffer() : nil
		return DisplayedFrameCaptureSource(pixelBuffer: displayed ?? latestAmbientPixelBuffer, displayScale: 1)
	}

	public func setPresentationProofHandler(
		_ handler: (@MainActor @Sendable (Int, TimeInterval, Bool) -> Void)?
	) {
		presentationProofHandler = handler
	}

	public func noteInlineAttachment(
		renderGeneration: Int,
		isVisible: Bool,
		boundsUsable: Bool
	) {
		let wasUsable = inlineHostVisible && inlineBoundsUsable
		let generationChanged = inlineRenderGeneration != renderGeneration
		inlineRenderGeneration = renderGeneration
		inlineHostVisible = isVisible
		inlineBoundsUsable = boundsUsable
		let isUsable = isVisible && boundsUsable
		if !isUsable {
			presentationProofState.clear()
		} else if generationChanged || !wasUsable {
			presentationProofState.arm(minimumFramePTS: presentationProofFloor)
		}
		if isUsable,
		   isWarmSuspended || presentationImageHoldState?.origin == .paused
			   || presentationImageHoldState?.origin == .runtimeFaultHandoff {
			_ = renderPresentationImageHoldIfNeeded(
				renderGeneration: renderGeneration
			)
		}
	}

	public func warmSuspendPresentation(mediaTime: TimeInterval) {
		guard !isWarmSuspended else { return }
		stopRequestingMediaData()
		setDisplayPlayback(rate: 0, mediaTime: mediaTime)
		captureDisplayedPresentationImage(origin: .warmSuspension)
		isWarmSuspended = true
		presentationProofState.clear()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		maxEnqueuedPresentationEnd = 0
		presentedFrames.removeAll()
		renderer.flush(
			removingDisplayedImage: false,
			completionHandler: nil
		)
		flushCount += 1
	}

	public func capturePausedPresentationImage() {
		guard displayRate == 0, !isWarmSuspended,
			  presentationImageHoldState?.origin != .warmSuspension,
			  presentationImageHoldState?.origin != .runtimeFaultHandoff else {
			return
		}
		captureDisplayedPresentationImage(origin: .paused)
		guard presentationImageHoldState?.origin == .paused,
			  retainedPresentationPixelBuffer != nil else { return }
		presentationProofState.arm(minimumFramePTS: presentationProofFloor)
	}

	public func retireNonWarmPresentationImage() {
		guard let state = presentationImageHoldState,
			  state.origin != .warmSuspension else { return }
		clearPresentationImageHold()
	}

	@discardableResult
	public func flushAndPrimePresentation(
		renderGeneration: Int,
		mediaTime: TimeInterval,
		mediaFloor: TimeInterval? = nil
	) -> Bool {
		attachSynchronizerIfNeeded()
		stopRequestingMediaData()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		let generationChanged = inlineRenderGeneration != renderGeneration
		if generationChanged
			|| renderer.status == .failed
			|| renderer.requiresFlushToResumeDecoding {
			maxEnqueuedPresentationEnd = 0
			presentedFrames.removeAll()
			renderer.flush()
			flushCount += 1
			consecutiveRendererFaultCount = 0
		}
		inlineRenderGeneration = renderGeneration
		let floor = mediaFloor ?? mediaTime
		guard floor.isFinite, mediaTime.isFinite else { return false }
		presentationProofFloor = max(0, floor)
		if inlineHostVisible && inlineBoundsUsable {
			presentationProofState.arm(minimumFramePTS: presentationProofFloor)
		} else {
			presentationProofState.clear()
		}
		didLogFirstEnqueueDisplaySnapshot = false
		setDisplayPlayback(rate: 0, mediaTime: mediaTime)
		return renderer.status != .failed
	}

	@discardableResult
	public func reconcilePiPPresentation(
		mediaTime: TimeInterval,
		rate: Float
	) -> Bool {
		attachSynchronizerIfNeeded()
		guard mediaTime.isFinite else { return false }
		stopRequestingMediaData()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		let pinned = max(0, mediaTime)
		synchronizer.setRate(0, time: CMTime(
			seconds: pinned,
			preferredTimescale: mediaTimescale
		))
		displayRate = 0
		lastDisplayMediaTime = pinned
		maxEnqueuedPresentationEnd = 0
		presentedFrames.removeAll()
		renderer.flush()
		flushCount += 1
		consecutiveRendererFaultCount = 0
		presentationProofState.clearCandidateAndFloor()
		presentationProofFloor = nil
		didLogFirstEnqueueDisplaySnapshot = false
		let safeRate = rate.isFinite ? max(0, rate) : 0
		setDisplayPlayback(rate: safeRate, mediaTime: pinned)
		return renderer.status != .failed
	}

	@discardableResult
	public func resumePiPPresentation(
		renderGeneration: Int,
		mediaTime: TimeInterval,
		rate: Float,
		mediaFloor: TimeInterval? = nil
	) -> Bool {
		attachSynchronizerIfNeeded()
		guard mediaTime.isFinite else { return false }
		stopRequestingMediaData()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		guard renderer.status != .failed,
			  !renderer.requiresFlushToResumeDecoding else {
			return false
		}
		inlineRenderGeneration = renderGeneration
		if let mediaFloor, mediaFloor.isFinite {
			presentationProofFloor = max(0, mediaFloor)
		}
		presentationProofState.clear()
		isWarmSuspended = false
		didLogFirstEnqueueDisplaySnapshot = false
		setDisplayPlayback(
			rate: rate.isFinite ? max(0, rate) : 0,
			mediaTime: mediaTime
		)
		return true
	}

	public func resumePresentation(
		renderGeneration: Int,
		mediaTime: TimeInterval,
		rate: Float,
		mediaFloor: TimeInterval? = nil
	) -> Bool {
		guard inlineHostVisible, inlineBoundsUsable else {
			return false
		}
		_ = renderPresentationImageHoldIfNeeded(
			renderGeneration: renderGeneration
		)
		guard flushAndPrimePresentation(
			renderGeneration: renderGeneration,
			mediaTime: mediaTime,
			mediaFloor: mediaFloor ?? mediaTime
		) else {
			return false
		}
		isWarmSuspended = false
		setDisplayPlayback(rate: rate, mediaTime: mediaTime)
		return true
	}

	@discardableResult
	public func adoptInlinePresentation(
		renderGeneration: Int,
		mediaTime: TimeInterval,
		rate: Float,
		mediaFloor: TimeInterval? = nil
	) -> DemandInlinePresentationAdoption {
		guard inlineHostVisible, inlineBoundsUsable else {
			return .missingSurface
		}
		attachSynchronizerIfNeeded()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if renderer.requiresFlushToResumeDecoding {
			return .needsFlush
		}
		if renderer.status == .failed {
			return .rendererFailed
		}
		inlineRenderGeneration = renderGeneration
		let floor = mediaFloor ?? mediaTime
		guard floor.isFinite, mediaTime.isFinite else { return .missingSurface }
		presentationProofFloor = max(0, floor)
		presentationProofState.arm(minimumFramePTS: presentationProofFloor)
		isWarmSuspended = false
		didLogFirstEnqueueDisplaySnapshot = false
		_ = renderPresentationImageHoldIfNeeded(
			renderGeneration: renderGeneration
		)
		setDisplayPlayback(rate: rate, mediaTime: mediaTime)
		return .adopted
	}

	public var demandLivenessRenderer: DemandLivenessRenderer {
		attachSynchronizerIfNeeded()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if renderer.requiresFlushToResumeDecoding {
			return .needsFlush
		}
		if renderer.status == .failed {
			return .failed
		}
		return renderer.isReadyForMoreMediaData ? .ready : .backPressure
	}

	// MARK: - Path A redesign step 3: ASBD-pull present feed

	private var wantsNativeMediaDataRequest: Bool {
		mediaDataWhenReadyHandler != nil
	}

	private func syncNativeMediaDataRequest() {
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if wantsNativeMediaDataRequest {
			guard !isRequestingMediaData else { return }
			attachSynchronizerIfNeeded()
			isRequestingMediaData = true
			renderer.requestMediaDataWhenReady(on: DispatchQueue.main) { [weak self] in
				MainActor.assumeIsolated {
					self?.handleNativeMediaDataWhenReady()
				}
			}
		} else {
			guard isRequestingMediaData else { return }
			isRequestingMediaData = false
			renderer.stopRequestingMediaData()
		}
	}

	private func handleNativeMediaDataWhenReady() {
		guard isRequestingMediaData else { return }
		mediaDataWhenReadyHandler?()
		syncNativeMediaDataRequest()
	}

	public func requestMediaDataWhenReady(_ handler: @escaping () -> Void) {
		attachSynchronizerIfNeeded()
		mediaDataWhenReadyHandler = handler
		syncNativeMediaDataRequest()
	}

	public func stopRequestingMediaData() {
		mediaDataWhenReadyHandler = nil
		syncNativeMediaDataRequest()
	}

	public func flush() {
		retireNonWarmPresentationImage()
		flushActivePresentation { $0.flush() }
	}

	public func flushForRuntimeFaultPictureHandoff() {
		guard displayRate == 0, !isWarmSuspended, !isPiPActive,
			  presentationImageHoldState?.origin != .warmSuspension else {
			flush()
			return
		}
		if frontmostNonWarmPresentationPixelBuffer() != nil,
		   var state = presentationImageHoldState {
			state.origin = .runtimeFaultHandoff
			presentationImageHoldState = state
		} else {
			captureDisplayedPresentationImage(origin: .runtimeFaultHandoff)
			if presentationImageHoldState?.origin != .runtimeFaultHandoff {
				retireNonWarmPresentationImage()
			}
		}
		_ = renderPresentationImageHoldIfNeeded(
			renderGeneration: inlineRenderGeneration
		)
		flushActivePresentation {
			$0.flush(removingDisplayedImage: false, completionHandler: nil)
		}
	}

	private func flushActivePresentation(
		_ flushRenderer: (AVSampleBufferVideoRenderer) -> Void
	) {
		stopRequestingMediaData()
		consecutiveRendererFaultCount = 0
		let current = synchronizer.currentTime()
		let currentSeconds = CMTimeGetSeconds(current)
		let pinTime: CMTime
		if current.isValid, current.isNumeric, currentSeconds.isFinite {
			pinTime = current
			lastDisplayMediaTime = max(0, currentSeconds)
		} else {
			pinTime = CMTime(seconds: lastDisplayMediaTime, preferredTimescale: mediaTimescale)
		}
		synchronizer.setRate(0, time: pinTime)
		displayRate = 0
		maxEnqueuedPresentationEnd = 0
		presentedFrames.removeAll()
		flushRenderer(displayView.sampleBufferLayer.sampleBufferRenderer)
		flushCount += 1
		presentationProofState.clearCandidateAndFloor()
		presentationProofFloor = nil
		lastPresentationProgressUptime = nil
	}

	public func invalidate() {
		stopPiP()
		updatePiPPlaybackState(currentTime: 0, duration: 0, isPlaying: false)
		stopRequestingMediaData()
		clearPresentationImageHold()
		synchronizer.setRate(0, time: .zero)
		displayRate = 0
		lastDisplayMediaTime = 0
		consecutiveRendererFaultCount = 0
		maxEnqueuedPresentationEnd = 0
		presentedFrames.removeAll()
		cachedVideoFormatDescription = nil
		lastPublishedFormatDescription = nil
		lastPublishedNominalFrameRate = 0
		displayView.sampleBufferLayer.sampleBufferRenderer.flush(
			removingDisplayedImage: true,
			completionHandler: nil
		)
		presentCount = 0
		flushCount = 0
		lastEnqueuedPTS = nil
		lastPresentationProgressUptime = nil
		didLogFirstEnqueueDisplaySnapshot = false
		pipStartAttempted = false
		pipStartPending = false
		if pipLeaseState.isActive {
			pipLeaseState.reset()
			isPiPActive = false
			pipLeaseChangeHandler?(false)
		}
		pipController?.delegate = nil
		pipPlaybackDelegate.bind(to: nil)
		pipController = nil
		pipLeaseState.reset()
		isPiPActive = false
		pipLeaseChangeHandler = nil
		pipNativeTransitionHandler = nil
		setPiPRestoreRequestHandler(nil)
		pipPlaybackDelegate.transportDelegate = nil
		isWarmSuspended = false
		inlineHostVisible = false
		inlineBoundsUsable = false
		presentationProofState.clear()
		presentationProofFloor = nil
		presentationProofHandler = nil
		lastPresentationWindow = nil
		lastPresentationSurfaceBounds = .zero
	}

	// MARK: - Helpers

	private func attachSynchronizerIfNeeded() {
		guard !isRendererAttached else { return }
		synchronizer.addRenderer(displayView.sampleBufferLayer)
		isRendererAttached = true
	}

	@discardableResult
	private func reduceAndPublishPresentationProof(
		framePTS: TimeInterval,
		frameDuration: TimeInterval,
		surfaceReadiness: DemandRendererSurfaceReadiness,
		rendererHealthy: Bool,
		expectedHoldID: UInt64? = nil
	) -> Bool {
		if let hold = presentationImageHoldState {
			guard expectedHoldID == hold.id else { return false }
		} else if expectedHoldID != nil {
			return false
		}
		guard let proof = presentationProofState.observe(
			framePTS: framePTS,
			frameDuration: frameDuration,
			hostIsVisible: inlineHostVisible,
			hostBoundsUsable: inlineBoundsUsable,
			surfaceReadiness: surfaceReadiness,
			rendererHealthy: rendererHealthy,
			isWarmSuspended: isWarmSuspended
		) else {
			return false
		}
		let safeFirstPTS = max(0, proof.firstPTS)
		let safePTS = max(0, proof.proofPTS)
		PlayerLog.log(
			"[PathA][continuation] presentation proof " +
				"rendererID=\(debugRendererID) render=\(inlineRenderGeneration) " +
				"firstPTS=\(String(format: "%.3f", safeFirstPTS)) " +
				"proofPTS=\(String(format: "%.3f", safePTS)) " +
				"floor=\(presentationProofFloor.map { String(format: "%.3f", $0) } ?? "n/a") " +
				"displayReady=1 surfaceWindow=1 surfaceBounds=1"
		)
		if let hold = presentationImageHoldState,
		   expectedHoldID == hold.id {
			let releasedHoldID = hold.id
			clearPresentationImageHold(expectedID: releasedHoldID)
			PlayerLog.log(
				"[PathA][continuation] presentation image hold released=1 " +
					"reason=proof render=\(inlineRenderGeneration) " +
					"hold=\(releasedHoldID)"
			)
		}
		presentationProofHandler?(
			inlineRenderGeneration,
			framePTS,
			true
		)
		return true
	}

	private func currentPresentationSurfaceReadiness()
		-> DemandRendererSurfaceReadiness {
		let boundsUsable = displayView.bounds.width > 1
			&& displayView.bounds.height > 1
		let isInWindow = displayView.window != nil
			&& !displayView.isHidden
			&& displayView.alpha > 0.001
		let readyForDisplay: Bool?
		if #available(iOS 17.4, *) {
			readyForDisplay = displayView.sampleBufferLayer.isReadyForDisplay
		} else {
			readyForDisplay = nil
		}
		let displayLayerReady = Self.resolveDisplayLayerReadiness(
			readyForDisplay: readyForDisplay,
			fallbackRendererStatus:
				displayView.sampleBufferLayer.sampleBufferRenderer.status
		)
		return DemandRendererSurfaceReadiness(
			isInWindow: isInWindow,
			boundsUsable: boundsUsable,
			displayLayerReady: displayLayerReady
		)
	}

	private func presentationSurfaceGeometryDidChange() {
		let currentWindow = displayView.window
		let currentBounds = displayView.bounds.size
		let windowChanged = lastPresentationWindow !== currentWindow
		let boundsChanged = lastPresentationSurfaceBounds != currentBounds
		if windowChanged || boundsChanged
			|| currentWindow == nil
			|| currentBounds.width <= 1
			|| currentBounds.height <= 1 {
			presentationProofState.clearCandidate()
		}
		lastPresentationWindow = currentWindow
		lastPresentationSurfaceBounds = currentBounds
	}

	public static func resolveDisplayLayerReadiness(
		readyForDisplay: Bool?,
		fallbackRendererStatus: AVQueuedSampleBufferRenderingStatus
	) -> Bool {
		if let readyForDisplay { return readyForDisplay }
		return fallbackRendererStatus == .rendering
	}

	private func applyScaleMode() {
		let gravity: AVLayerVideoGravity
		switch scaleMode {
		case .fit:
			gravity = .resizeAspect
		case .fill:
			gravity = .resizeAspectFill
		case .stretch:
			gravity = .resize
		}
		displayView.sampleBufferLayer.videoGravity = gravity
		presentationHoldView.sampleBufferLayer.videoGravity = gravity
		hostSurfaceView.updateScaleMode(scaleMode)
	}

	private func frontmostNonWarmPresentationPixelBuffer() -> CVPixelBuffer? {
		guard let state = presentationImageHoldState,
			  state.origin != .warmSuspension,
			  state.renderGeneration == inlineRenderGeneration,
			  let pixelBuffer = retainedPresentationPixelBuffer,
			  inlineHostVisible, inlineBoundsUsable,
			  !presentationHoldView.isHidden,
			  presentationHoldView.window != nil,
			  presentationHoldView.alpha > 0.001,
			  presentationHoldView.bounds.width > 1,
			  presentationHoldView.bounds.height > 1 else { return nil }
		let renderer = presentationHoldView.sampleBufferLayer.sampleBufferRenderer
		guard renderer.status != .failed,
			  !renderer.requiresFlushToResumeDecoding else { return nil }
		return pixelBuffer
	}

	private func captureDisplayedPresentationImage(
		origin: PresentationImageHoldOrigin
	) {
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		let captureRate = String(format: "%.3f", displayRate)
		let rateZero = displayRate == 0 ? 1 : 0
		guard let displayed = renderer.displayedPixelBuffer() else {
			if origin == .warmSuspension,
			   var state = presentationImageHoldState,
			   state.origin == .paused,
			   retainedPresentationPixelBuffer != nil {
				state.origin = .warmSuspension
				presentationImageHoldState = state
			}
			PlayerLog.log(
				"[PathA][continuation] presentation image hold captured=0 " +
					"render=\(inlineRenderGeneration) rate=\(captureRate) " +
					"rateZero=\(rateZero)"
			)
			return
		}

		if var state = presentationImageHoldState,
		   state.origin == .paused,
		   let retained = retainedPresentationPixelBuffer,
		   retained === displayed {
			state.origin = origin
			presentationImageHoldState = state
			return
		}

		clearPresentationImageHold()
		nextPresentationImageHoldID &+= 1
		if nextPresentationImageHoldID == 0 { nextPresentationImageHoldID = 1 }
		let state = PresentationImageHoldState(
			id: nextPresentationImageHoldID,
			capturedRenderGeneration: inlineRenderGeneration,
			origin: origin,
			renderGeneration: nil
		)
		presentationImageHoldState = state
		retainedPresentationPixelBuffer = displayed
		presentationHoldView.isHidden = true
		PlayerLog.log(
			"[PathA][continuation] presentation image hold captured=1 " +
				"render=\(inlineRenderGeneration) hold=\(state.id) " +
				"rate=\(captureRate) rateZero=\(rateZero)"
		)
	}

	public func refreshPresentationImageHold() {
		_ = renderPresentationImageHoldIfNeeded(
			renderGeneration: inlineRenderGeneration
		)
	}

	private func presentationHoldSurfaceHealth() -> (failed: Bool, requiresFlush: Bool) {
		let renderer = presentationHoldView.sampleBufferLayer.sampleBufferRenderer
		return (
			renderer.status == .failed,
			renderer.requiresFlushToResumeDecoding
		)
	}

	@discardableResult
	private func renderPresentationImageHoldIfNeeded(
		renderGeneration: Int
	) -> Bool {
		guard var state = presentationImageHoldState,
			  let pixelBuffer = retainedPresentationPixelBuffer,
			  inlineHostVisible,
			  inlineBoundsUsable else {
			return false
		}
		let holdHealth = presentationHoldSurfaceHealth()
		let holdSurfaceIsLive = !holdHealth.failed && !holdHealth.requiresFlush
		if !holdSurfaceIsLive,
		   !presentationHoldView.isHidden,
		   presentationImageHoldSurfaceLossLogCount < 8 {
			presentationImageHoldSurfaceLossLogCount += 1
			PlayerLog.log(
				"[PathA][continuation] presentation image hold surface lost " +
					"render=\(renderGeneration) hold=\(state.id) " +
					"failed=\(holdHealth.failed ? 1 : 0) " +
					"needsFlush=\(holdHealth.requiresFlush ? 1 : 0) " +
					"— re-enqueueing"
			)
		}
		if state.renderGeneration == renderGeneration,
		   !presentationHoldView.isHidden,
		   holdSurfaceIsLive {
			return true
		}
		if state.renderGeneration != nil,
		   state.renderGeneration != renderGeneration,
		   !presentationHoldView.isHidden,
		   holdSurfaceIsLive {
			state.renderGeneration = renderGeneration
			presentationImageHoldState = state
			return true
		}
		let renderer = presentationHoldView.sampleBufferLayer.sampleBufferRenderer
		let preflightHealth = presentationHoldSurfaceHealth()
		if preflightHealth.failed || preflightHealth.requiresFlush {
			guard presentationHoldRecoveryOperation == nil else { return false }
			nextHoldRecoveryOperationID &+= 1
			let operation = PresentationHoldRecoveryOperation(
				id: nextHoldRecoveryOperationID,
				holdID: state.id,
				rendererID: ObjectIdentifier(renderer)
			)
			presentationHoldRecoveryOperation = operation
			renderer.flush(removingDisplayedImage: false) { [weak self] in
				DispatchQueue.main.async {
					MainActor.assumeIsolated {
						self?.completeHoldRecoveryAfterFlush(operation: operation)
					}
				}
			}
			return false
		}
		do {
			let sample = try Self.makeImmediateImageSampleBuffer(
				pixelBuffer: pixelBuffer
			)
			guard renderer.status != .failed,
				  !renderer.requiresFlushToResumeDecoding,
				  renderer.isReadyForMoreMediaData else {
				return false
			}
			renderer.enqueue(sample)
			guard renderer.status != .failed,
				  !renderer.requiresFlushToResumeDecoding else {
				return false
			}
			state.renderGeneration = renderGeneration
			presentationImageHoldState = state
			presentationHoldView.isHidden = false
			PlayerLog.log(
				"[PathA][continuation] presentation image hold displayed=1 " +
					"render=\(renderGeneration) hold=\(state.id)"
			)
			return true
		} catch {
			PlayerLog.log(
				"[PathA][continuation] presentation image hold render failed " +
					"render=\(renderGeneration)"
			)
			return false
		}
	}

	private func completeHoldRecoveryAfterFlush(
		operation: PresentationHoldRecoveryOperation
	) {
		guard presentationHoldRecoveryOperation == operation else { return }
		presentationHoldRecoveryOperation = nil
		guard var state = presentationImageHoldState,
			  state.id == operation.holdID,
			  let pixelBuffer = retainedPresentationPixelBuffer,
			  inlineHostVisible,
			  inlineBoundsUsable else {
			return
		}
		let renderer = presentationHoldView.sampleBufferLayer.sampleBufferRenderer
		guard ObjectIdentifier(renderer) == operation.rendererID else { return }
		let renderGeneration = inlineRenderGeneration
		guard renderer.status != .failed,
			  !renderer.requiresFlushToResumeDecoding,
			  renderer.isReadyForMoreMediaData else {
			PlayerLog.log(
				"[PathA][debug] hold recovery completion blocked " +
					"failed=\(renderer.status == .failed) " +
					"needsFlush=\(renderer.requiresFlushToResumeDecoding) " +
					"ready=\(renderer.isReadyForMoreMediaData)"
			)
			return
		}
		do {
			let sample = try Self.makeImmediateImageSampleBuffer(
				pixelBuffer: pixelBuffer
			)
			renderer.enqueue(sample)
			guard renderer.status != .failed,
				  !renderer.requiresFlushToResumeDecoding else {
				return
			}
			state.renderGeneration = renderGeneration
			presentationImageHoldState = state
			presentationHoldView.isHidden = false
			PlayerLog.log(
				"[PathA][continuation] presentation image hold displayed=1 " +
					"render=\(renderGeneration) hold=\(state.id)"
			)
		} catch {
			PlayerLog.log(
				"[PathA][continuation] presentation image hold render failed " +
					"render=\(renderGeneration)"
			)
		}
	}

	private func clearPresentationImageHold(expectedID: UInt64? = nil) {
		guard let state = presentationImageHoldState,
			  expectedID == nil || state.id == expectedID else {
			return
		}
		presentationHoldView.sampleBufferLayer.sampleBufferRenderer.flush(
			removingDisplayedImage: true,
			completionHandler: nil
		)
		presentationHoldView.isHidden = true
		presentationImageHoldState = nil
		retainedPresentationPixelBuffer = nil
		presentationHoldRecoveryOperation = nil
	}

	private func makeEnqueuedSampleBuffer(
		pixelBuffer: CVPixelBuffer,
		pts: TimeInterval,
		duration: TimeInterval,
		timescale: CMTimeScale
	) throws -> CMSampleBuffer {
		let formatDescription: CMVideoFormatDescription
		let formatChanged: Bool
		if let cached = cachedVideoFormatDescription,
		   CMVideoFormatDescriptionMatchesImageBuffer(cached, imageBuffer: pixelBuffer) {
			formatDescription = cached
			formatChanged = false
		} else {
			var created: CMVideoFormatDescription?
			let fdStatus = CMVideoFormatDescriptionCreateForImageBuffer(
				allocator: kCFAllocatorDefault,
				imageBuffer: pixelBuffer,
				formatDescriptionOut: &created
			)
			guard fdStatus == noErr, let created else {
				throw MediaEngineError.renderFailed(
					"CMVideoFormatDescriptionCreateForImageBuffer status=\(fdStatus)"
				)
			}
			cachedVideoFormatDescription = created
			formatDescription = created
			formatChanged = true
		}
		let nominalFrameRate: Float = (duration.isFinite && duration > 0) ? Float(1.0 / duration) : 0
		let frameRateChanged = nominalFrameRate > 0 && abs(nominalFrameRate - lastPublishedNominalFrameRate) > 0.25
		if formatChanged || lastPublishedFormatDescription == nil || frameRateChanged {
			lastPublishedFormatDescription = formatDescription
			if nominalFrameRate > 0 {
				lastPublishedNominalFrameRate = nominalFrameRate
			}
			onVideoFormatDescriptionChanged?(formatDescription, lastPublishedNominalFrameRate)
		}
		return try Self.makeSampleBuffer(
			pixelBuffer: pixelBuffer,
			formatDescription: formatDescription,
			pts: pts,
			duration: duration,
			timescale: timescale
		)
	}

	public static func makeSampleBuffer(
		pixelBuffer: CVPixelBuffer,
		pts: TimeInterval,
		duration: TimeInterval,
		timescale: CMTimeScale
	) throws -> CMSampleBuffer {
		var formatDesc: CMVideoFormatDescription?
		let fdStatus = CMVideoFormatDescriptionCreateForImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescriptionOut: &formatDesc
		)
		guard fdStatus == noErr, let formatDescription = formatDesc else {
			throw MediaEngineError.renderFailed(
				"CMVideoFormatDescriptionCreateForImageBuffer status=\(fdStatus)"
			)
		}
		return try makeSampleBuffer(
			pixelBuffer: pixelBuffer,
			formatDescription: formatDescription,
			pts: pts,
			duration: duration,
			timescale: timescale
		)
	}

	private static func makeSampleBuffer(
		pixelBuffer: CVPixelBuffer,
		formatDescription: CMVideoFormatDescription,
		pts: TimeInterval,
		duration: TimeInterval,
		timescale: CMTimeScale
	) throws -> CMSampleBuffer {
		let ptsCM = CMTime(seconds: max(0, pts), preferredTimescale: timescale)
		let durCM = CMTime(seconds: max(duration, 0.001), preferredTimescale: timescale)
		var timing = CMSampleTimingInfo(
			duration: durCM,
			presentationTimeStamp: ptsCM,
			decodeTimeStamp: .invalid
		)
		var sampleBuffer: CMSampleBuffer?
		let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescription: formatDescription,
			sampleTiming: &timing,
			sampleBufferOut: &sampleBuffer
		)
		guard sbStatus == noErr, let sample = sampleBuffer else {
			throw MediaEngineError.renderFailed(
				"CMSampleBufferCreateReadyWithImageBuffer status=\(sbStatus)"
			)
		}
		assert(CMTIME_IS_VALID(ptsCM))
		return sample
	}

	public static func makeImmediateImageSampleBuffer(
		pixelBuffer: CVPixelBuffer
	) throws -> CMSampleBuffer {
		var formatDesc: CMVideoFormatDescription?
		let fdStatus = CMVideoFormatDescriptionCreateForImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescriptionOut: &formatDesc
		)
		guard fdStatus == noErr, let formatDescription = formatDesc else {
			throw MediaEngineError.renderFailed(
				"CMVideoFormatDescriptionCreateForImageBuffer hold status=\(fdStatus)"
			)
		}

		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: 30),
			presentationTimeStamp: .zero,
			decodeTimeStamp: .invalid
		)
		var sampleBuffer: CMSampleBuffer?
		let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescription: formatDescription,
			sampleTiming: &timing,
			sampleBufferOut: &sampleBuffer
		)
		guard sbStatus == noErr, let sample = sampleBuffer else {
			throw MediaEngineError.renderFailed(
				"CMSampleBufferCreateReadyWithImageBuffer hold status=\(sbStatus)"
			)
		}
		guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
			sample,
			createIfNecessary: true
		) as? [NSMutableDictionary],
		let attachment = attachments.first else {
			throw MediaEngineError.renderFailed(
				"sample attachment unavailable for presentation hold"
			)
		}
		attachment[kCMSampleAttachmentKey_DisplayImmediately] = true
		return sample
	}
}

// MARK: - Demand frame presentation

extension SampleBufferVideoRenderer {
	public func presentDemandFrame(
		_ frame: MediaVideoFrame,
		mediaTime _: TimeInterval,
		playbackRate _: Double,
		onEnhancementWake _: @escaping @MainActor () -> Void
	) throws -> DemandFramePresentationResult {
		try validatePresentationFrame(frame)
		guard frame.pts + 1e-9 >= demandOutputFloor else {
			throw MediaEngineError.renderFailed("frame below current Demand output floor")
		}
		attachSynchronizerIfNeeded()
		let renderer = displayView.sampleBufferLayer.sampleBufferRenderer
		if hasTerminalRendererFault {
			return recordRendererFault(renderer, reason: "ASBD terminal fault")
		}
		if recoverFaultedRenderer(renderer) {
			return recordRendererFault(renderer, reason: "ASBD fault before enqueue")
		}
		switch try enqueueSingleFrame(frame, renderer: renderer, isMidpoint: false) {
		case .enqueued:
			return .enqueued
		case .blocked:
			return .blockedOnASBD
		case .rendererFault:
			return recordRendererFault(renderer, reason: "ASBD fault on original frame")
		}
	}
}

@MainActor
private final class SampleBufferHostViewController: UIViewController {
	private let surfaceView: SampleBufferHostView

	init(surfaceView: SampleBufferHostView) {
		self.surfaceView = surfaceView
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func loadView() {
		view = surfaceView
	}
}

@MainActor
public final class SampleBufferHostView: UIView {
	private weak var displayView: SampleBufferDisplayView?
	private weak var holdView: PresentationImageHoldView?
	private var videoNaturalSize: CGSize?
	private var scaleMode: VideoScaleMode = .fit

	public init(displayView: SampleBufferDisplayView, holdView: PresentationImageHoldView) {
		self.displayView = displayView
		self.holdView = holdView
		super.init(frame: .zero)
		backgroundColor = .clear
		isOpaque = false
		addSubview(displayView)
		addSubview(holdView)
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError() }

	public func updateVideoNaturalSize(_ size: CGSize) {
		guard size.width > 0, size.height > 0 else { return }
		if let current = videoNaturalSize,
		   abs(current.width - size.width) < 0.5,
		   abs(current.height - size.height) < 0.5 {
			return
		}
		videoNaturalSize = size
		setNeedsLayout()
		if window != nil { layoutIfNeeded() }
	}

	public func updateScaleMode(_ mode: VideoScaleMode) {
		guard scaleMode != mode else { return }
		scaleMode = mode
		setNeedsLayout()
	}

	public override func layoutSubviews() {
		super.layoutSubviews()
		let targetFrame: CGRect
		if scaleMode == .fit, let natural = videoNaturalSize,
		   natural.width > 0, natural.height > 0,
		   bounds.width > 0, bounds.height > 0 {
			let fitted = AVMakeRect(aspectRatio: natural, insideRect: bounds)
			let windowScale = window?.windowScene?.screen.scale ?? 0
			let traitScale = traitCollection.displayScale
			let scale = max(windowScale > 0 ? windowScale : (traitScale > 0 ? traitScale : 2), 1)
			let minX = (fitted.minX * scale).rounded() / scale
			let minY = (fitted.minY * scale).rounded() / scale
			let maxX = (fitted.maxX * scale).rounded() / scale
			let maxY = (fitted.maxY * scale).rounded() / scale
			targetFrame = CGRect(
				x: minX,
				y: minY,
				width: max(0, maxX - minX),
				height: max(0, maxY - minY)
			)
		} else {
			targetFrame = bounds
		}
		let hasVideo = videoNaturalSize != nil
		if let displayView {
			if displayView.frame != targetFrame { displayView.frame = targetFrame }
			let opaque = hasVideo && displayView.layer.cornerRadius <= 0
			if displayView.isOpaque != opaque {
				displayView.isOpaque = opaque
				let bg: UIColor = opaque ? .black : .clear
				displayView.backgroundColor = bg
				displayView.sampleBufferLayer.backgroundColor = bg.cgColor
			}
		}
		if let holdView, holdView.frame != targetFrame {
			holdView.frame = targetFrame
		}
	}
}

@MainActor
public final class SampleBufferDisplayView: UIView {
	public var onPresentationSurfaceChanged: (() -> Void)?

	public override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

	public override func didMoveToWindow() {
		super.didMoveToWindow()
		onPresentationSurfaceChanged?()
	}

	public override func layoutSubviews() {
		super.layoutSubviews()
		onPresentationSurfaceChanged?()
	}

	public var sampleBufferLayer: AVSampleBufferDisplayLayer {
		// swiftlint:disable:next force_cast
		layer as! AVSampleBufferDisplayLayer
	}
}

@MainActor
public final class PresentationImageHoldView: UIView {
	public override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

	public var sampleBufferLayer: AVSampleBufferDisplayLayer {
		// swiftlint:disable:next force_cast
		layer as! AVSampleBufferDisplayLayer
	}
}

public enum EnginePiPLeaseEvent: String, Sendable, Equatable {
	case didStart
	case didStop
	case failedToStart
}

extension EnginePiPLeaseEvent {
	public var nativeTransition: DemandPiPNativeEvent {
		switch self {
		case .didStart: .didStart
		case .didStop: .didStop
		case .failedToStart: .failedToStart
		}
	}
}

public struct EnginePiPLeaseState: Sendable, Equatable {
	public private(set) var isActive = false

	public init() {}

	public mutating func apply(_ event: EnginePiPLeaseEvent) -> Bool {
		let next = event == .didStart
		guard next != isActive else { return false }
		isActive = next
		return true
	}

	public mutating func reset() {
		isActive = false
	}
}

public enum EnginePiPTransportEvent: Sendable, Equatable {
	case transportIntent(
		operation: UInt64,
		playing: Bool,
		sessionGeneration: UInt64,
		pipBindingGeneration: UInt64?,
		ownerLeaseGeneration: UInt64
	)
	case seekSettled(
		operation: UInt64,
		position: TimeInterval,
		sessionGeneration: UInt64,
		pipBindingGeneration: UInt64?,
		ownerLeaseGeneration: UInt64
	)
}

@MainActor
public final class EnginePiPTransportCompletion {
	private let handler: () -> Void
	private var didComplete = false

	public init(_ handler: @escaping () -> Void) {
		self.handler = handler
	}

	public func complete() {
		guard !didComplete else { return }
		didComplete = true
		handler()
	}
}

@MainActor
public protocol EnginePiPTransportDelegate: AnyObject {
	func setPlayingFromPiP(_ playing: Bool)
	func skipFromPiP(
		by interval: TimeInterval,
		completion: EnginePiPTransportCompletion
	)
}

@MainActor
public final class EnginePiPPlaybackDelegate: NSObject, @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
	public private(set) var currentTime: TimeInterval = 0
	public private(set) var duration: TimeInterval = 0
	public private(set) var isPaused = true
	public var isPlaying: Bool { !isPaused }
	public weak var transportDelegate: (any EnginePiPTransportDelegate)?
	private weak var currentController: AVPictureInPictureController?

	public var hasTransportDelegate: Bool { transportDelegate != nil }

	public func bind(to controller: AVPictureInPictureController?) {
		currentController = controller
	}

	private func accepts(_ controller: AVPictureInPictureController) -> Bool {
		currentController === controller
	}

	public func update(currentTime: TimeInterval, duration: TimeInterval, isPlaying: Bool) {
		self.currentTime = max(0, currentTime.isFinite ? currentTime : 0)
		self.duration = max(0, duration.isFinite ? duration : 0)
		isPaused = !isPlaying
	}

	public var playbackTimeRange: CMTimeRange {
		guard duration > 0 else {
			return CMTimeRange(start: .zero, duration: .positiveInfinity)
		}
		return CMTimeRange(
			start: .zero,
			duration: CMTime(seconds: duration, preferredTimescale: 600)
		)
	}

	public func pictureInPictureController(
		_ pictureInPictureController: AVPictureInPictureController,
		setPlaying playing: Bool
	) {
		guard accepts(pictureInPictureController) else { return }
		transportDelegate?.setPlayingFromPiP(playing)
	}

	public func pictureInPictureControllerTimeRangeForPlayback(
		_ pictureInPictureController: AVPictureInPictureController
	) -> CMTimeRange {
		playbackTimeRange
	}

	public func pictureInPictureControllerIsPlaybackPaused(
		_ pictureInPictureController: AVPictureInPictureController
	) -> Bool {
		isPaused
	}

	public func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
		_ pictureInPictureController: AVPictureInPictureController
	) -> Bool {
		guard accepts(pictureInPictureController) else { return true }
		return false
	}

	public func pictureInPictureController(
		_ pictureInPictureController: AVPictureInPictureController,
		didTransitionToRenderSize newRenderSize: CMVideoDimensions
	) {
		_ = newRenderSize
	}

	public func pictureInPictureController(
		_ pictureInPictureController: AVPictureInPictureController,
		skipByInterval skipInterval: CMTime,
		completion completionHandler: @escaping () -> Void
	) {
		guard accepts(pictureInPictureController) else {
			completionHandler()
			return
		}
		let seconds = CMTimeGetSeconds(skipInterval)
		guard seconds.isFinite else {
			PlayerLog.log("[PathA] PiP skip ignored — invalid interval")
			completionHandler()
			return
		}
		guard let transportDelegate else {
			PlayerLog.log("[PathA] PiP skip ignored — transport unavailable")
			completionHandler()
			return
		}
		transportDelegate.skipFromPiP(
			by: seconds,
			completion: EnginePiPTransportCompletion(completionHandler)
		)
	}
}

import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite(.serialized)
@MainActor
struct PlayerForegroundTests {
	private let configuration = PlaybackContinuationConfiguration(
		backgroundAudioEnabled: true, pictureInPictureEnabled: true
	)

	private func fence(_ epoch: UInt64, render: Int = 1) -> DemandPresentationFence {
		DemandPresentationFence(
			lifecycleEpoch: epoch, ownerKey: "vod", ownerLeaseGeneration: 1,
			source: .vod(aid: 1, cid: 2, quality: 80, source: "ugc"),
			backendGeneration: 3, sessionGeneration: 4, renderGeneration: render,
			pipBindingGeneration: 5
		)
	}

	@Test func lockWithoutNativePiPStartsAudioOnlyContinuation() {
		var state = LifecycleRecoveryCoordinator()
		let old = fence(state.ensureDemandPresentationEpoch())
		_ = state.reducePresentation(.pipDidStart(fence: old))
		let lock = fence(state.beginDemandPresentationEpoch())
		let effects = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: false, fence: lock, userWantsPlaying: true
		))
		#expect(effects == [.warmSuspendVideoLane(lock)])
		#expect(state.presentationPhase.fence == lock)
		#expect(state.reducePresentation(.pipDidStop(fence: old)).isEmpty)
		let token = DemandVideoSuspendToken(generation: 1, sessionGeneration: 4, audioPosition: 5, ownerGeneration: 3)
		_ = state.reducePresentation(.videoLaneSuspended(fence: lock, token: token))
		let unlock = fence(lock.lifecycleEpoch, render: 2)
		#expect(state.reducePresentation(.didBecomeActive(fence: unlock)) == [.prepareVideoLaneForForeground(unlock, token)])
		#expect(state.reducePresentation(.videoLanePrepared(fence: unlock, token: token)) == [.attachInline(unlock)])
		#expect(state.reducePresentation(.inlineAttached(fence: unlock)) == [.resumeVideoLane(unlock, token)])
	}

	@Test func lateAutomaticPiPStartAbandonedOnUnlockRestoresAfterAttachment() {
		var state = LifecycleRecoveryCoordinator()
		let lock = fence(state.beginDemandPresentationEpoch())
		_ = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: false, fence: lock, userWantsPlaying: true
		))
		let token = DemandVideoSuspendToken(generation: 1, sessionGeneration: 4, audioPosition: 5, ownerGeneration: 3)
		_ = state.reducePresentation(.videoLaneSuspended(fence: lock, token: token))
		_ = state.reducePresentation(.pipWillStart(fence: lock))
		let unlock = fence(lock.lifecycleEpoch, render: 2)
		_ = state.reducePresentation(.foregroundTransitionBegan(fence: lock))
		#expect(state.reducePresentation(.pipStartAbandoned(fence: unlock)) == [.abandonPiPStart(unlock), .attachInline(unlock)])
		_ = state.reducePresentation(.didBecomeActive(fence: unlock))
		#expect(state.reducePresentation(.inlineAttached(fence: lock)).isEmpty)
		#expect(state.reducePresentation(.inlineAttached(fence: unlock)) == [.restoreInlinePresentation(unlock)])
		#expect(state.reducePresentation(.pipDidStart(fence: lock)).isEmpty)
		let proof = DemandPresentationProof(fence: unlock, mediaTime: 6, rendererReady: true)
		#expect(state.reducePresentation(.presentationProved(proof)) == [.settlePresentation(proof)])
	}

	@Test func nativeStopBeforeRestoreDelegateKeepsAttachedGeneration() {
		var state = LifecycleRecoveryCoordinator()
		let active = fence(state.beginDemandPresentationEpoch())
		_ = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: true, fence: active, userWantsPlaying: true
		))
		_ = state.reducePresentation(.didBecomeActive(fence: active))
		let inline = fence(active.lifecycleEpoch, render: 2)
		#expect(state.reducePresentation(.pipDidStop(fence: inline)) == [.attachInline(inline)])
		#expect(state.reducePresentation(.inlineAttached(fence: inline)) == [.restoreInlinePresentation(inline)])
		let late = fence(active.lifecycleEpoch, render: 3)
		#expect(state.reducePresentation(.restoreInlineRequested(fence: late, completionToken: 8)) ==
			[.completeAVKitRestore(token: 8, success: true)])
		#expect(state.presentationPhase.fence == inline)
	}

	@Test func unlockReattachesSurfaceDetachedDuringPiPStop() {
		var state = LifecycleRecoveryCoordinator()
		let lock = fence(state.beginDemandPresentationEpoch())
		_ = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: true, fence: lock, userWantsPlaying: true
		))
		let inline = fence(lock.lifecycleEpoch, render: 2)
		_ = state.reducePresentation(.restoreInlineRequested(fence: inline, completionToken: 9))
		#expect(state.reducePresentation(.inlineAttached(fence: inline)) == [.completeAVKitRestore(token: 9, success: true)])
		_ = state.reducePresentation(.inlineDetached(fence: inline))
		#expect(state.reducePresentation(.pipDidStop(fence: inline)).isEmpty)
		#expect(state.reducePresentation(.didBecomeActive(fence: inline)) == [.attachInline(inline)])
		#expect(state.reducePresentation(.inlineAttached(fence: inline)) == [.restoreInlinePresentation(inline)])
		#expect(state.reducePresentation(.inlineAttached(fence: inline)).isEmpty)
	}

	@Test func secondLockRetiresPendingRestoreAndIgnoresItsAttachment() {
		var state = LifecycleRecoveryCoordinator()
		let active = fence(state.beginDemandPresentationEpoch())
		_ = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: true, fence: active, userWantsPlaying: true
		))
		let inline = fence(active.lifecycleEpoch, render: 2)
		#expect(state.reducePresentation(.restoreInlineRequested(fence: inline, completionToken: 1)) == [.attachInline(inline)])
		#expect(state.reducePresentation(.restoreInlineRequested(fence: inline, completionToken: 2)) ==
			[.completeAVKitRestore(token: 2, success: false)])
		let next = fence(state.beginDemandPresentationEpoch(), render: 2)
		#expect(state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: true, fence: next, userWantsPlaying: true
		)) == [.completeAVKitRestore(token: 1, success: false)])
		#expect(state.reducePresentation(.inlineAttached(fence: inline)).isEmpty)
		#expect(state.presentationPhase == .pipActive(next))
		#expect(state.reducePresentation(.restoreInlineRequested(fence: inline, completionToken: 3)) ==
			[.completeAVKitRestore(token: 3, success: false)])
		state.markPlaybackEnded()
		#expect(state.reducePresentation(.restoreInlineRequested(fence: next, completionToken: 4)) ==
			[.completeAVKitRestore(token: 4, success: false)])
	}

	@Test func pauseDuringPreparationWaitsForExplicitPlay() {
		var state = LifecycleRecoveryCoordinator()
		let lock = fence(state.beginDemandPresentationEpoch())
		_ = state.reducePresentation(.didEnterBackground(
			configuration: configuration, observedPiPLease: false, fence: lock, userWantsPlaying: true
		))
		let token = DemandVideoSuspendToken(generation: 1, sessionGeneration: 4, audioPosition: 5, ownerGeneration: 3)
		_ = state.reducePresentation(.videoLaneSuspended(fence: lock, token: token))
		#expect(state.reducePresentation(.foregroundTransitionBegan(fence: lock)) == [.prepareVideoLaneForForeground(lock, token)])
		_ = state.reducePresentation(.transportSuppressed(fence: lock))
		_ = state.reducePresentation(.videoLanePrepared(fence: lock, token: token))
		let unlock = fence(lock.lifecycleEpoch, render: 2).with(userWantsPlaying: false)
		#expect(state.reducePresentation(.didBecomeActive(fence: unlock)) == [.attachPausedInline(unlock)])
		#expect(state.reducePresentation(.inlineAttached(fence: unlock)).isEmpty)
		let play = unlock.with(userWantsPlaying: true)
		let effects = state.reducePresentation(.explicitPlayRequested(fence: play))
		#expect(effects == [.resumeVideoLane(play.with(playAfterResume: true), token)])
	}

	#if targetEnvironment(simulator)
	@Test(arguments: [false, true])
	func inlineRestoreResumesSuspendedVideoAndAudio(outputStopped: Bool) async throws {
		let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
		let audio = EngineAudioRenderer()
		audio.preferHardwareGraph = false
		// The simulator's default renderer has no native presentation proof callback.
		let session = MediaEngineSession(
			demux: PathAAdaptiveDemuxer(), videoDecoder: VideoToolboxDecoder(),
			videoDecoderFactory: { VideoToolboxDecoder() }, audioDecoder: AudioToolboxAudioDecoder(),
			videoRender: SampleBufferVideoRenderer(), audioRender: audio,
			seekFastPreroll: true, videoPrerollClassifierFactory: { VideoSampleDependencyClassifier(codec: $0, config: $1) },
			diagnostics: PlayerLogMediaEngineDiagnostics(), tracing: StartupTraceMediaEngineTracing()
		)
		let backend = DemandPacedPlayerBackend(session: session, byteStore: nil)
		defer { backend.stop() }
		let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
		window.rootViewController = backend.renderViewController
		window.isHidden = false
		defer { window.isHidden = true }
		backend.onStateChanged = { event in if case .error(let error) = event { Issue.record("backend error \(error)") } }
		backend.load(url: dir.appendingPathComponent("reverse-video.mp4"), audioURL: dir.appendingPathComponent("reverse-audio.mp4"),
					 headers: [:], startPosition: 0, playbackRate: 1, hardwareDecode: true,
					 networkCaching: 0, maxBuffer: 5, preferNativeVideoToolbox: true)
		for _ in 0..<400 where !backend.isReadyToPlay { try await Task.sleep(for: .milliseconds(25)) }
		try #require(backend.isReadyToPlay)
		backend.noteDemandInlineAttachment(renderGeneration: 1, isVisible: true, boundsUsable: true)
		backend.play()
		for _ in 0..<120 where session.stats.presentedVideoFrames < 2 { try await Task.sleep(for: .milliseconds(25)) }
		try #require(session.stats.presentedVideoFrames >= 2)
		guard case .suspended = backend.warmSuspendDemandVideoLane() else {
			Issue.record("Video did not suspend on lock")
			return
		}
		try await Task.sleep(for: .milliseconds(300))
		if outputStopped {
			audio.pause()
			try #require(backend.isPlaying && !audio.isRunning)
			try await restoreStoppedOutput(backend)
		}
		let unlockedAt = backend.currentTime
		var resumedFrame: DemandPresentationSample?
		backend.setDemandPresentationProofHandler { sample in
			if sample.renderGeneration == 2 && sample.rendererReady { resumedFrame = sample }
		}
		backend.noteDemandInlineAttachment(renderGeneration: 2, isVisible: true, boundsUsable: true)
		let stale = await backend.restoreDemandInlinePresentation(renderGeneration: 1)
		#expect(!stale)
		let restored = await backend.restoreDemandInlinePresentation(renderGeneration: 2)
		try #require(restored)
		let stillSuspended = session.isVideoLaneWarmSuspended
		#expect(!stillSuspended)
		for _ in 0..<120 where resumedFrame == nil || backend.currentTime <= unlockedAt {
			try await Task.sleep(for: .milliseconds(25))
		}
		#expect(backend.currentTime > unlockedAt)
		#expect(try #require(resumedFrame).mediaTime >= unlockedAt - 0.05)
	}

	private func restoreStoppedOutput(_ backend: DemandPacedPlayerBackend) async throws {
		let vm = PlayerViewModel.shared
		let original = (vm.activeBackend, vm.activeBackendKind, vm.routeOwnership.ownerKey, vm.playbackIntent)
		let status = (vm.playbackTerminalState, vm.terminalOpenFailure, vm.error, vm.audioSessionPolicy, vm.nativeAudioRepairAttempt)
		defer {
			(vm.activeBackend, vm.activeBackendKind, vm.routeOwnership.ownerKey, vm.playbackIntent) = original
			(vm.playbackTerminalState, vm.terminalOpenFailure, vm.error, vm.audioSessionPolicy, vm.nativeAudioRepairAttempt) = status
		}
		vm.activeBackend = backend
		vm.activeBackendKind = .demandPaced
		vm.routeOwnership.ownerKey = "lock-screen-audio"
		vm.playbackIntent = .playing
		vm.playbackTerminalState = .active
		vm.terminalOpenFailure = false
		vm.error = nil
		vm.audioSessionPolicy = PlayerAudioSessionPolicy()
		vm.handleNativeAudioOutputChange(onActivation: true)
		for _ in 0..<40 where backend.audioOutputAvailability == .stopped {
			try await Task.sleep(for: .milliseconds(25))
		}
		let output = backend.audioOutputAvailability
		try #require(output == .fillOnly || output == .available)
	}
	#endif
}

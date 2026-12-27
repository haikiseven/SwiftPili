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
	// Use the device renderer to check fresh frame delivery on a real UIKit surface.
	private func playbackSession(audio: EngineAudioRenderer) -> MediaEngineSession {
		MediaEngineSession(
			demux: PathAAdaptiveDemuxer(), videoDecoder: VideoToolboxDecoder(),
			videoDecoderFactory: { VideoToolboxDecoder() }, audioDecoder: AudioToolboxAudioDecoder(),
			videoRender: SampleBufferVideoRenderer(), audioRender: audio,
			seekFastPreroll: true, videoPrerollClassifierFactory: { VideoSampleDependencyClassifier(codec: $0, config: $1) },
			diagnostics: PlayerLogMediaEngineDiagnostics(), tracing: StartupTraceMediaEngineTracing()
		)
	}

	private func loadFixture(_ backend: DemandPacedPlayerBackend) async throws {
		let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
		backend.onStateChanged = { event in if case .error(let error) = event { Issue.record("backend error \(error)") } }
		backend.load(url: dir.appendingPathComponent("reverse-video.mp4"), audioURL: dir.appendingPathComponent("reverse-audio.mp4"),
					 headers: [:], startPosition: 0, playbackRate: 1, hardwareDecode: true,
					 networkCaching: 0, maxBuffer: 5, preferNativeVideoToolbox: true)
		for _ in 0..<400 where !backend.isReadyToPlay { try await Task.sleep(for: .milliseconds(25)) }
		try #require(backend.isReadyToPlay)
	}

	@Test func unlockRepairsLostContainerAndLeaseOnTheCurrentStageOnly() async throws {
		let player = PlayerViewModel.shared
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let viewport = PlayerViewportController()
		let target = PlayerViewportTarget()
		target.controller = viewport
		window.rootViewController = viewport
		window.isHidden = false
		let audio = EngineAudioRenderer()
		audio.preferHardwareGraph = false
		let session = playbackSession(audio: audio)
		let backend = DemandPacedPlayerBackend(session: session, byteStore: nil)
		let original = (player.activeBackend, player.activeBackendKind, player.currentURL, player.routeOwnership.ownerKey)
		let state = (player.playerGeneration, player.lifecycleRecovery, player.demandPresentationLiveness, player.showControls)
		let route = player.routeOwnership
		let ownership = (route.ownerLeaseGeneration, route.activeSceneID, route.surfaceAuthority, route.activeSurfaceLease)
		let transport = (player.playbackTerminalState, player.error, player.terminalOpenFailure, player.playbackIntent, player.isFullscreen)
		let attachment = (player.renderAttachment, player.renderAttachmentSurfaceLease)
		defer {
			viewport.detach()
			window.isHidden = true
			backend.stop()
			(player.activeBackend, player.activeBackendKind, player.currentURL, route.ownerKey) = original
			(player.playerGeneration, player.lifecycleRecovery, player.demandPresentationLiveness, player.showControls) = state
			(route.ownerLeaseGeneration, route.activeSceneID, route.surfaceAuthority, route.activeSurfaceLease) = ownership
			(player.playbackTerminalState, player.error, player.terminalOpenFailure, player.playbackIntent, player.isFullscreen) = transport
			(player.renderAttachment, player.renderAttachmentSurfaceLease) = attachment
		}
		player.activeBackend = backend
		player.activeBackendKind = .demandPaced
		player.currentURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/reverse-video.mp4")
		player.playbackTerminalState = .active
		player.playbackIntent = .pausedByUser
		player.error = nil
		player.terminalOpenFailure = false
		player.isFullscreen = false
		player.renderAttachment = nil
		player.renderAttachmentSurfaceLease = nil
		route.surfaceAuthority = PlayerSurfaceAuthority()
		route.activeSurfaceLease = nil
		let owner = route.claimOwnership(owner: "unlock-stage", sceneID: nil).lease
		let input = PlayerStageInput(
			owner: owner.owner, surfaceRole: .inline, viewportTarget: target, verticalPagingGestureSink: nil,
			liveQualityControl: nil, container: .inlineSafeArea, pageNavigationActions: nil, showsAnimeOptions: false,
			fullscreenViewportAspect: nil, inlineViewportSize: CGSize(width: 390, height: 260), inlineCornerRadius: 0,
			isInlinePortraitImmersive: false, fullscreenSafeAreaInsets: nil, screenLease: owner, presentationReceipt: nil,
			fullscreenHostIdentity: nil, placeholderCoverURL: nil, showsLoadingIndicator: false, endedRecommendations: [],
			onSelectEndedRecommendation: nil, appSceneID: nil, playerColorScheme: .dark, stageContrast: .standard,
			verticalSizeClass: .regular, reduceMotion: true, reduceTransparency: false, motion: .current,
			session: PlayerStageSession(display: PlayerGestureDisplay())
		)
		func apply() {
			viewport.apply(input.makeConfiguration(), environment: .init(), animated: false, disablesAnimations: true)
			viewport.view.layoutIfNeeded()
		}
		apply()
		for _ in 0..<50 where player.activeSurfaceLease == nil { await Task.yield() }
		apply()
		await Task.yield()
		let container = try #require(player.renderAttachment as? PlayerContainerView)
		let renderer = try #require(backend.renderViewController)
		try #require(container.presentationSnapshot.isVisible)
		let generation = player.playerGeneration
		player.synchronizeForegroundEnvironment()
		#expect(player.playerGeneration == generation)
		let display = try #require(renderer.view.subviews.compactMap { $0 as? SampleBufferDisplayView }.first)
		display.removeFromSuperview()
		player.synchronizeForegroundEnvironment()
		#expect(display.window === window && display.superview === renderer.view)
		renderer.view.removeFromSuperview()
		player.synchronizeForegroundEnvironment()
		#expect(renderer.view.superview === container)
		container.removeFromSuperview()
		player.synchronizeForegroundEnvironment()
		#expect(container.superview === viewport.stage.media && renderer.view.window === window)
		container.removeFromSuperview()
		apply()
		#expect(container.superview === viewport.stage.media)
		container.unbind()
		player.synchronizeForegroundEnvironment()
		#expect(player.renderAttachment === container && renderer.view.superview === container)
		player.invalidateSurfaceSlot(reason: "lost while locked")
		apply()
		player.synchronizeForegroundEnvironment()
		apply()
		#expect(viewport.view.isUserInteractionEnabled)
		#expect(player.hasUsableRenderAttachment(forRole: .inline, ownerLease: owner))
		#expect(!backend.isPlaying && player.playbackIntent == .pausedByUser)
		try await loadFixture(backend)
		apply()
		player.playbackIntent = .playing
		backend.play()
		for _ in 0..<120 where session.stats.presentedVideoFrames < 2 { try await Task.sleep(for: .milliseconds(25)) }
		try #require(session.stats.presentedVideoFrames >= 2)
		let current = try #require(player.renderAttachment as? PlayerContainerView)
		guard case .suspended = backend.warmSuspendDemandVideoLane() else {
			Issue.record("Video did not suspend on lock")
			return
		}
		current.removeFromSuperview()
		try await Task.sleep(for: .milliseconds(250))
		let unlockedAt = backend.currentTime
		player.synchronizeForegroundEnvironment()
		let restoredGeneration = player.playerGeneration
		var resumedFrame: DemandPresentationSample?
		backend.setDemandPresentationProofHandler { sample in
			if sample.renderGeneration == restoredGeneration && sample.rendererReady { resumedFrame = sample }
		}
		let restored = await backend.restoreDemandInlinePresentation(renderGeneration: restoredGeneration)
		try #require(restored)
		for _ in 0..<120 where resumedFrame == nil { try await Task.sleep(for: .milliseconds(25)) }
		#expect(try #require(resumedFrame).mediaTime >= unlockedAt - 0.05)
		#expect(renderer.view.window === window && viewport.view.isUserInteractionEnabled)
		backend.pause()
		_ = player.handoffSurfaceSlot(ownerLease: owner, to: .fullscreen)
		player.synchronizeForegroundEnvironment()
		#expect(player.activeSurfaceLease?.role == .fullscreen && player.renderAttachment == nil)
		player.invalidateSurfaceSlot(reason: "owner left")
		_ = route.claimOwnership(owner: "different-video", sceneID: nil)
		player.synchronizeForegroundEnvironment()
		#expect(player.activeSurfaceLease == nil && player.renderAttachment == nil)
	}

	@Test(arguments: [false, true])
	func inlineRestoreResumesSuspendedVideoAndAudio(outputStopped: Bool) async throws {
		let audio = EngineAudioRenderer()
		audio.preferHardwareGraph = false
		let session = playbackSession(audio: audio)
		let backend = DemandPacedPlayerBackend(session: session, byteStore: nil)
		defer { backend.stop() }
		let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
		window.rootViewController = backend.renderViewController
		window.isHidden = false
		defer { window.isHidden = true }
		try await loadFixture(backend)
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

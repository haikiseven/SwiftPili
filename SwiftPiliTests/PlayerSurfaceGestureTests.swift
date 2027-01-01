import Testing
import UIKit
@testable import SwiftPili

@Suite(.serialized)
@MainActor
struct PlayerSurfaceGestureTests {
	@Test func pagingProjectionDropsStoppedAndStaleMotion() {
		var motion = PlayerPagingMotion()
		motion.record(180, at: 1)
		motion.record(140, at: 1.05)
		#expect(motion.projected(-40) < -300)
		motion.record(140, at: 1.25)
		#expect(motion.projected(-40) == -40)
		motion.record(185, at: 1.30)
		#expect(motion.projected(5) > 300)
	}

	@Test func nativePagingRebindRetiresOnlyChangedRecognizer() throws {
		let stage = UIView()
		let sink = PlayerVerticalPagingCoordinator()
		let paging = PlayerStagePagingInput()
		let lease = PlayerSurfaceLease(ownerLease: .init(owner: "vod", generation: 1), token: 1, role: .inline)
		func bind(overlay: Bool, generation: Int) {
			paging.bind(.init(id: ObjectIdentifier(sink), lease: lease, generation: generation,
							  overlay: overlay, reserve: overlay ? 0 : 24, send: { _ in }), to: stage)
		}
		bind(overlay: false, generation: 1)
		let recognizer = try #require(stage.gestureRecognizers?.first)
		#expect(!recognizer.cancelsTouchesInView)
		bind(overlay: false, generation: 1)
		#expect(stage.gestureRecognizers?.count == 1)
		bind(overlay: true, generation: 2)
		#expect(!recognizer.cancelsTouchesInView && !recognizer.delaysTouchesBegan)
		let button = UIButton()
		let label = UILabel()
		button.addSubview(label)
		stage.addSubview(button)
		#expect(!PlayerStagePagingInput.accepts(label, in: stage))
		#expect(PlayerStagePagingInput.accepts(stage, in: stage))
		paging.detach()
		#expect(recognizer.view == nil)
	}

	private typealias Session = PlayerSurfaceGestureSession

	private func start(x: CGFloat = 100) -> Session {
		let session = Session()
		session.begin(at: CGPoint(x: x, y: 80), canHold: { false }, onHold: {})
		return session
	}

	@Test func firstIntentWinsAndOnlyCommittedGesturesBlockDismissal() {
		let session = start()
		session.move(.init(width: 24, height: 0), portrait: false, paging: nil, canSeek: true)
		#expect(!session.ownsTouch)
		session.move(.init(width: 30, height: 25), portrait: false, paging: nil, canSeek: true)
		#expect(session.phase == .tracking)
		session.move(.init(width: -31, height: 25), portrait: false, paging: nil, canSeek: true)
		#expect(session.ownsTouch && session.phase == .seek)
		session.move(.init(width: 0, height: 100), portrait: false, paging: nil, canSeek: true)
		#expect(!session.engageHold(if: true))
		#expect(session.end(.zero, predictedHeight: nil) == .seek)
		#expect(!session.ownsTouch)

		let live = start()
		live.move(.init(width: 25, height: 0), portrait: false, paging: nil, canSeek: false)
		#expect(live.end(.zero, predictedHeight: nil) == .rejected)
	}

	@Test func holdDriftAndReleaseBoundaries() {
		#expect(Session.holdDelay == .milliseconds(200))
		let session = start()
		session.move(.init(width: 0, height: 29), portrait: false, paging: nil, canSeek: true)
		#expect(!session.engageHold(if: false))
		#expect(session.engageHold(if: true))
		session.move(.init(width: 100, height: 0), portrait: false, paging: nil, canSeek: true)
		#expect(session.cancel() == .hold)
		#expect(session.cancel() == .idle)
		let drift = start()
		drift.move(.init(width: 0, height: 30), portrait: false, paging: nil, canSeek: true)
		#expect(!drift.engageHold(if: true))
		#expect(drift.end(.init(width: 0, height: 25), predictedHeight: nil) == .rejected)
		#expect(start().end(.init(width: 24, height: 0), predictedHeight: nil) == .tracking)
	}

	@Test func portraitEdgeHorizontalRejectionAndDismissFallback() {
		let edge = start(x: 28)
		edge.move(.init(width: 2, height: -2), portrait: true, paging: nil, canSeek: true)
		#expect(edge.end(.zero, predictedHeight: nil) == .rejected)
		let portrait = start(x: 29)
		portrait.move(.init(width: 2, height: -2), portrait: true, paging: nil, canSeek: true)
		portrait.move(.init(width: 0, height: -28), portrait: true, paging: nil, canSeek: true)
		#expect(portrait.phase == .tracking)
		portrait.move(.init(width: 0, height: -29), portrait: true, paging: nil, canSeek: true)
		#expect(portrait.cancel() == .dismiss)
		let horizontal = start()
		horizontal.move(.init(width: -30, height: 1), portrait: true, paging: nil, canSeek: true)
		#expect(horizontal.cancel() == .rejected)
	}

	@Test func pagingForwardsBothDirectionsAndOriginalPredictionOnce() {
		for sign in [CGFloat(-1), CGFloat(1)] {
			let sink = PlayerVerticalPagingCoordinator()
			var events: [CGFloat] = []
			sink.install(.init(begin: { events.append(0); return true }, change: { events.append($0) },
							   end: { events += [$0, $1] }, cancel: { events.append(999) }))
			let session = start()
			session.move(.init(width: 1, height: sign * 29), portrait: true, paging: sink, canSeek: true)
			session.move(.init(width: 80, height: sign * 45), portrait: true, paging: sink, canSeek: true)
			#expect(session.end(.init(width: 80, height: sign * 42), predictedHeight: -sign * 93) == .page)
			#expect(session.cancel() == .idle)
			#expect(events == [0, sign * 29, sign * 45, sign * 42, -sign * 93])
		}
	}

	@Test func overlayCancelsOriginalSinkAndRejectedBeginDoesNotRetry() {
		let sink = PlayerVerticalPagingCoordinator()
		var begins = 0, cancels = 0
		sink.install(.init(begin: { begins += 1; return begins == 1 }, change: { _ in },
						   end: { _, _ in Issue.record("Unexpected end") }, cancel: { cancels += 1 }))
		let session = Session()
		session.beginOverlay(at: .init(x: 90, y: 100))
		session.move(.init(width: 1, height: 40), portrait: true, paging: sink, canSeek: false)
		#expect(session.cancel() == .page)
		session.beginOverlay(at: .init(x: 90, y: 100))
		for dy in [CGFloat(40), CGFloat(50)] {
			session.move(.init(width: 1, height: dy), portrait: true, paging: sink, canSeek: false)
		}
		#expect(session.cancel() == .rejected)
		#expect(begins == 2 && cancels == 1)
	}

	@Test func pinchSuppressesTapAndHoldAndLatchesOneTransition() {
		let session = start()
		#expect(session.pinch(scale: 1.03, immersive: false, pureView: false) == nil)
		#expect(session.phase == .tracking)
		#expect(session.pinch(scale: 1.18, immersive: false, pureView: false) == nil)
		#expect(!session.engageHold(if: true))
		#expect(session.pinch(scale: 1.19, immersive: false, pureView: false) == .enterImmersive)
		#expect(session.cancel() == .rejected)
		#expect(session.pinch(scale: 1.3, immersive: true, pureView: false) == nil)
		session.endPinch()
		#expect(session.pinch(scale: 1.3, immersive: true, pureView: false) == .enterPureView)
		session.endPinch()
		#expect(session.pinch(scale: 1.3, immersive: true, pureView: true) == nil)
		#expect(session.pinch(scale: 0.84, immersive: true, pureView: true) == nil)
		#expect(session.pinch(scale: 0.83, immersive: true, pureView: true) == .exitPureView)
		session.endPinch()
		#expect(session.pinch(scale: 0.83, immersive: true, pureView: false) == .collapse)
	}

	@Test func smallPinchFreezesActiveDragUntilReleaseWithoutLosingCleanup() {
		let session = start()
		let delta = CGSize(width: 50, height: 0)
		#expect(session.move(delta, portrait: false, paging: nil, canSeek: true) == .seek)
		#expect(session.pinch(scale: 1.06, immersive: false, pureView: false) == nil)
		session.endPinch()
		#expect(session.move(.zero, portrait: false, paging: nil, canSeek: true) == nil)
		#expect(session.end(.zero, predictedHeight: nil) == .seek)
		session.begin(at: .zero, canHold: { false }, onHold: {})
		#expect(session.move(delta, portrait: false, paging: nil, canSeek: true) == .seek)
		#expect(session.cancel() == .seek)
	}

	@Test func rapidSkipsRespectZonesTimeAndMediaChanges() {
		let load = Load()
		let session = Session(loadGeneration: { load.generation })
		defer { _ = session.cancel() }
		var position = 87.0
		var pauses = 0
		func tap(_ x: CGFloat, _ time: Double) {
			session.tap(portrait: false, zone: .resolve(x: x, width: 300), now: time, skip: { forward in
				let old = position
				position = min(100, max(0, old + (forward ? 10 : -10)))
				return position - old
			}, candidate: { nil }, single: { _ in Issue.record("Unexpected single tap") }, double: { pauses += 1 })
		}
		tap(10, 0)
		tap(275, 0.1)
		#expect(position == 87 && pauses == 0)
		tap(255, 0.2)
		tap(260, 0.65)
		#expect(position == 100 && session.skipped == 13)
		tap(255, 0.8)
		#expect(position == 100 && session.skipped == 13)
		tap(50, 0.9)
		#expect(position == 100)
		tap(65, 1)
		#expect(position == 90 && session.skipped == -10)
		tap(65, 1.51)
		#expect(position == 90)
		tap(65, 1.6)
		#expect(position == 80 && session.skipped == -10)
		load.generation += 1
		tap(65, 1.7)
		#expect(position == 80)
		tap(150, 1.8)
		tap(130, 1.9)
		#expect(pauses == 1 && position == 80)
	}

	#if targetEnvironment(simulator)
	@Test func speedHoldRestoresOnlyItsOwnPlaybackRate() throws {
		let player = PlayerViewModel.shared
		let engine = DemandMediaEngineAssembly.makeDemandBringUp()
		let backend = DemandPacedPlayerBackend(session: engine, byteStore: nil)
		let prefs = UserDefaults.standard
		let keys = [PlaybackRateOptions.holdKey, PlaybackRateOptions.maximumKey]
		let saved = keys.map { prefs.object(forKey: $0) }
		let original = (player.activeBackend, player.activeBackendKind, player.mode, player.isPlaying,
						player.playbackRate, player.session.rateHold, player.pendingSeekTarget)
		defer {
			(player.activeBackend, player.activeBackendKind, player.mode, player.isPlaying,
			 player.playbackRate, player.session.rateHold, player.pendingSeekTarget) = original
			for (key, value) in zip(keys, saved) { prefs.set(value, forKey: key) }
			backend.stop()
		}
		player.activeBackend = backend
		player.activeBackendKind = .demandPaced
		player.mode = .offline
		player.isPlaying = true
		player.pendingSeekTarget = nil
		player.session.rateHold = nil
		prefs.set(3, forKey: PlaybackRateOptions.maximumKey)
		prefs.set(1.75, forKey: PlaybackRateOptions.holdKey)
		player.playbackRate = 1.25
		let surface = UUID()
		player.beginHoldFastForward(mount: surface)
		#expect(player.playbackRate == 1.75 && player.isHoldFastForwarding)
		#expect(!player.endHoldFastForward(mount: UUID()))
		#expect(player.endHoldFastForward(mount: surface))
		#expect(player.playbackRate == 1.25)
		player.playbackRate = 2.5
		player.beginHoldFastForward(mount: surface)
		#expect(!player.isHoldFastForwarding && player.playbackRate == 2.5)
		prefs.set(0, forKey: PlaybackRateOptions.holdKey)
		player.playbackRate = 1
		player.beginHoldFastForward(mount: surface)
		#expect(!player.isHoldFastForwarding && player.playbackRate == 1)
	}

	@Test(arguments: [false, true])
	func releasingSeekBarAtEndFinishesWithoutPrimingTheTail(paused: Bool) async throws {
		let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
		let video = dir.appendingPathComponent("reverse-video.mp4")
		let engine = DemandMediaEngineAssembly.makeDemandBringUp()
		(engine.audioRender as? EngineAudioRenderer)?.preferHardwareGraph = false
		let backend = DemandPacedPlayerBackend(session: engine, byteStore: nil)
		let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
		window.rootViewController = backend.renderViewController
		window.isHidden = false
		defer { backend.stop(); window.isHidden = true }
		backend.load(url: video, audioURL: dir.appendingPathComponent("reverse-audio.mp4"),
					 headers: [:], startPosition: 0, playbackRate: 1, hardwareDecode: true,
					 networkCaching: 0, maxBuffer: 5, preferNativeVideoToolbox: true)
		for _ in 0..<400 where !backend.isReadyToPlay { try await Task.sleep(for: .milliseconds(25)) }
		try #require(backend.isReadyToPlay && backend.duration > 5)
		if paused { backend.pause() } else { backend.play() }
		let vm = PlayerViewModel.shared
		let original = (vm.activeBackend, vm.activeBackendKind, vm.mode, vm.currentURL, vm.routeOwnership.ownerKey)
		let clock = (vm.duration, vm.mediaTime, vm.settledSeekDisplaySample, vm.nearEndDisplayTime, vm.pendingSeekTarget)
		let state = (vm.playbackIntent, vm.isPlaying, vm.isBuffering, vm.playbackTerminalState, vm.unavailability, vm.error)
		let resume = (vm.lastSeekRequest, vm.durableResumeTarget, vm.durableResumeArmedFrom, vm.durableResumeArmedAtWall)
		let presentation = (vm.lifecycleRecovery, vm.demandPresentationLiveness, vm.showControls, vm.session.playbackOrder)
		let advance = (vm.onPlaybackEnded, vm.hasExternalPlaybackEndedCallback)
		let callbacks = (vm.lastDisplayUpdate, vm.lastOnPlayAt, vm.hasRenderedFirstFrame, vm.terminalOpenFailure)
		defer {
			vm.cancelEndedAutoAdvance()
			(vm.onPlaybackEnded, vm.hasExternalPlaybackEndedCallback) = advance
			vm.hideControlsTask?.cancel()
			vm.pendingSeekTask?.cancel()
			vm.pendingSeekTask = nil
			(vm.activeBackend, vm.activeBackendKind, vm.mode, vm.currentURL, vm.routeOwnership.ownerKey) = original
			(vm.duration, vm.mediaTime, vm.settledSeekDisplaySample, vm.nearEndDisplayTime, vm.pendingSeekTarget) = clock
			(vm.playbackIntent, vm.isPlaying, vm.isBuffering, vm.playbackTerminalState, vm.unavailability, vm.error) = state
			(vm.lastSeekRequest, vm.durableResumeTarget, vm.durableResumeArmedFrom, vm.durableResumeArmedAtWall) = resume
			(vm.lifecycleRecovery, vm.demandPresentationLiveness, vm.showControls, vm.session.playbackOrder) = presentation
			(vm.lastDisplayUpdate, vm.lastOnPlayAt, vm.hasRenderedFirstFrame, vm.terminalOpenFailure) = callbacks
		}
		vm.activeBackend = backend
		vm.activeBackendKind = .demandPaced
		vm.mode = .offline
		vm.currentURL = video
		vm.routeOwnership.ownerKey = "seek-bar-end"
		vm.duration = backend.duration
		vm.mediaTime = 0
		vm.playbackIntent = paused ? .pausedByUser : .playing
		vm.isPlaying = !paused
		vm.playbackTerminalState = .active
		vm.terminalOpenFailure = false
		vm.session.playbackOrder = paused ? .pauseAtEnd : .playNext
		vm.onPlaybackEnded = { Issue.record("Unexpected advance before the countdown") }
		vm.unavailability = nil
		vm.error = nil
		vm.showControls = true
		vm.setupBackendCallbacks()
		let handleState = backend.onStateChanged
		var endings = 0
		backend.onStateChanged = { event in
			if case .playedToTheEnd = event { endings += 1 }
			handleState?(event)
		}
		backend.setRuntimeFaultHandler { fault in Issue.record("Unexpected seek fault: \(fault.diagnostics.summary)") }
		let display = PlayerGestureDisplay()
		let strip = SeekStripRuntime.Session(
			runtime: SeekStripRuntime(), player: vm, owner: vm.ownerKey, isCurrentOwner: true,
			gestureDisplay: display, chromeInsets: .zero, controlAnimation: nil, highEnergyBarEnabled: false,
			loadingDisplayModeRaw: "", speedCapsulePersistenceRaw: "", legacyShowNetworkSpeed: false
		)
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 320, height: 24))
		bar.configure(strip.plan(active: true, scale: 2).bar())
		bar.scrub(to: 0, upward: 0, timestamp: 1)
		bar.scrub(to: 360, upward: 0, timestamp: 1.05)
		#expect(display.seekValue == vm.duration && !vm.playbackEnded)
		bar.cancelDrag()
		#expect(!vm.playbackEnded && backend.pendingSeekTarget == nil)
		if paused {
			bar.scrub(to: 0, upward: 0, timestamp: 1.2)
			bar.scrub(to: 320, upward: 0, timestamp: 1.25)
			bar.finishDrag(at: 160, timestamp: 1.3)
			#expect(!vm.playbackEnded && backend.pendingSeekTarget != nil)
		}
		bar.scrub(to: 0, upward: 0, timestamp: 2)
		bar.finishDrag(at: 360, timestamp: 2.05)
		#expect(vm.playbackEnded && !vm.isBuffering && !vm.isPlaying)
		#expect(backend.pendingSeekTarget == nil && vm.pendingSeekTarget == nil)
		bar.tap(at: 320)
		for _ in 0..<40 where !paused && vm.endedAutoAdvance == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect((vm.endedAutoAdvance != nil) == !paused)
		#expect(endings == 1)
		backend.onTickWithGeneration?(1, backend.duration, backend.runtimeGeneration, nil)
		backend.onStateChanged?(.error(MediaEngineError.decodeFailed("late seek error")))
		#expect(vm.backend === backend && vm.playbackEnded)
		#expect(vm.mediaTime == vm.duration)
		#expect(vm.displayTime == vm.duration && !backend.isPlaying)
		#expect(!display.isSeeking && vm.showControls && vm.error == nil)
	}

	@Test func subsecondClipKeepsIntermediateBarTargetsBeforeTheEnd() {
		let display = PlayerGestureDisplay()
		display.scrub(fraction: 0.75, duration: 0.5)
		#expect(display.seekValue == 0.375)
		display.scrub(fraction: 1, duration: 0.5)
		#expect(display.seekValue == 0.5)
	}

	@Test func pausedOfflineSkipsCoalesceAndStopAtMediaBounds() async throws {
		let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
		let video = dir.appendingPathComponent("reverse-video.mp4")
		let engine = DemandMediaEngineAssembly.makeDemandBringUp()
		(engine.audioRender as? EngineAudioRenderer)?.preferHardwareGraph = false
		let backend = DemandPacedPlayerBackend(session: engine, byteStore: nil)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = backend.renderViewController
		window.isHidden = false
		defer { backend.stop(); window.isHidden = true }
		backend.load(url: video, audioURL: dir.appendingPathComponent("reverse-audio.mp4"),
					 headers: [:], startPosition: 0, playbackRate: 1, hardwareDecode: true,
					 networkCaching: 0, maxBuffer: 5, preferNativeVideoToolbox: true)
		for _ in 0..<400 where !backend.isReadyToPlay { try await Task.sleep(for: .milliseconds(25)) }
		try #require(backend.isReadyToPlay && backend.duration > 5)
		backend.pause()
		let vm = PlayerViewModel.shared
		let original = (vm.activeBackend, vm.activeBackendKind, vm.mode, vm.currentURL)
		let clock = (vm.duration, vm.mediaTime, vm.settledSeekDisplaySample, vm.nearEndDisplayTime, vm.pendingSeekTarget)
		let state = (vm.playbackIntent, vm.isPlaying, vm.isBuffering, vm.playbackTerminalState, vm.unavailability)
		let resume = (vm.lastSeekRequest, vm.durableResumeTarget, vm.durableResumeArmedFrom, vm.durableResumeArmedAtWall)
		defer {
			vm.pendingSeekTask?.cancel()
			vm.pendingSeekTask = nil
			(vm.activeBackend, vm.activeBackendKind, vm.mode, vm.currentURL) = original
			(vm.duration, vm.mediaTime, vm.settledSeekDisplaySample, vm.nearEndDisplayTime, vm.pendingSeekTarget) = clock
			(vm.playbackIntent, vm.isPlaying, vm.isBuffering, vm.playbackTerminalState, vm.unavailability) = state
			(vm.lastSeekRequest, vm.durableResumeTarget, vm.durableResumeArmedFrom, vm.durableResumeArmedAtWall) = resume
		}
		vm.activeBackend = backend
		vm.activeBackendKind = .demandPaced
		vm.mode = .offline
		vm.currentURL = video
		vm.duration = backend.duration
		vm.mediaTime = 0
		vm.pendingSeekTarget = nil
		vm.nearEndDisplayTime = nil
		vm.playbackIntent = .pausedByUser
		vm.isPlaying = false
		vm.playbackTerminalState = .active
		vm.unavailability = nil
		let session = Session()
		defer { _ = session.cancel() }
		func tap(_ zone: Session.TapZone) {
			session.tap(portrait: false, zone: zone, skip: { vm.skipByTap($0 ? 5 : -5) },
						candidate: { nil }, single: { _ in Issue.record("Unexpected single tap") },
						double: { Issue.record("Unexpected play/pause") })
		}
		tap(.forward)
		tap(.forward)
		#expect(vm.pendingSeekTarget == 5)
		tap(.forward)
		let end = vm.duration - backend.seekLaunchReserve
		#expect(vm.pendingSeekTarget == end && session.skipped == end)
		for _ in 0..<200 where vm.isSeekInFlight { try await Task.sleep(for: .milliseconds(25)) }
		#expect(!vm.isSeekInFlight && !backend.isPlaying && abs(backend.currentTime - end) < 0.25)
		tap(.back)
		tap(.back)
		tap(.back)
		#expect(vm.pendingSeekTarget == 0)
		#expect(vm.skipByTap(-5) == 0)
		for _ in 0..<200 where vm.isSeekInFlight { try await Task.sleep(for: .milliseconds(25)) }
		#expect(!vm.isSeekInFlight && !backend.isPlaying && backend.currentTime < 0.25)
	}
	#endif

	@Test func dragBreaksSkipStreak() {
		let session = Session()
		defer { _ = session.cancel() }
		var count = 0
		func tap() {
			session.tap(portrait: false, zone: .forward, skip: { _ in count += 1; return 10 },
						candidate: { nil }, single: { _ in }, double: { Issue.record("Unexpected play/pause") })
		}
		tap()
		tap()
		session.begin(at: .zero, canHold: { false }, onHold: {})
		session.move(.init(width: 60, height: 0), portrait: false, paging: nil, canSeek: true)
		_ = session.end(.zero, predictedHeight: nil)
		tap()
		#expect(count == 1 && session.skipped == nil)
	}

	@Test func singleTapPresentsTheCandidateCapturedAtRelease() async {
		let session = Session()
		let bullet = HitDanmakuBullet(
			elem: .init(id: 1, progress: 5, mode: 1, fontSize: 24, color: 0xffffff,
						midHash: "", content: "moving", idStr: "1"),
			displayText: "moving", anchorRectInOverlay: CGRect(x: 120, y: 80, width: 60, height: 24)
		)
		var current: HitDanmakuBullet? = bullet
		var presented: [HitDanmakuBullet?] = []
		session.tap(portrait: true, candidate: { current }, single: { presented.append($0) },
					double: { Issue.record("Unexpected double tap") })
		current = nil
		#expect(presented.isEmpty)
		await session.tapTask?.value
		#expect(presented == [bullet])
		#expect(session.tapTask == nil)
	}

	@MainActor private final class Load {
		var generation = 1
	}

	@Test func sameOwnerNewLoadStartsFreshTapInsteadOfDouble() async {
		let load = Load()
		let session = Session(loadGeneration: { load.generation })
		var hits = 0
		var singles: [Int] = []
		func tap() {
			session.tap(portrait: true, candidate: { hits += 1; return nil },
						single: { [generation = load.generation] _ in singles.append(generation) },
						double: { Issue.record("Double tap crossed a video load") })
		}
		tap()
		let first = session.tapTask
		load.generation += 1
		tap()
		#expect(first?.isCancelled == true)
		await session.tapTask?.value
		#expect(hits == 2 && singles == [2])
	}

	@Test func sameOwnerNewLoadDropsDelayedSingleWithoutSecondTap() async {
		let load = Load()
		let session = Session(loadGeneration: { load.generation })
		session.tap(portrait: true, candidate: { nil },
					single: { _ in Issue.record("Stale single tap fired") },
					double: { Issue.record("Unexpected double tap") })
		load.generation += 1
		await session.tapTask?.value
		#expect(session.tapTask == nil)
	}

	@Test func doubleTapConsumesPendingSingleWithoutRetestingDanmaku() async {
		#expect(Session.tapDelay(portrait: true) == .milliseconds(220))
		#expect(Session.tapDelay(portrait: false) == .milliseconds(280))
		let session = Session()
		var hits = 0, doubles = 0
		func tap() {
			session.tap(portrait: true, candidate: { hits += 1; return nil },
						single: { _ in Issue.record("Cancelled single tap fired") }, double: { doubles += 1 })
		}
		tap()
		let pending = session.tapTask
		tap()
		#expect(pending?.isCancelled == true)
		await pending?.value
		#expect(hits == 1 && doubles == 1)
		tap()
		_ = session.cancel()
		tap()
		_ = session.cancel()
		#expect(hits == 3 && doubles == 1)
	}

	@Test func verticalHardwareUpdatesAreThrottledExceptAtEndpoints() {
		let session = start()
		session.move(.init(width: 0, height: -36), portrait: false, paging: nil, canSeek: false)
		#expect(session.phase == .tracking)
		session.move(.init(width: 0, height: -37), portrait: false, paging: nil, canSeek: false)
		#expect(session.phase == .adjust)
		#expect(session.shouldApplyAdjustment(0.5))
		#expect(!session.shouldApplyAdjustment(0.501))
		#expect(session.shouldApplyAdjustment(0.5 + 1.0 / 256))
		#expect(session.shouldApplyAdjustment(1))
		#expect(session.shouldApplyAdjustment(1))
		#expect(session.cancel() == .adjust)
	}

	@Test func detachRetiresOriginalContactAndPinchOnce() {
		let surface = PlayerSurfaceGestureView(frame: .zero)
		var cancellations = 0, pinchEnds = 0, replacements = 0
		surface.configure(leadingReserve: 0, usesPagingDrag: false) { event in
			switch event {
			case .cancelled: cancellations += 1
			case .pinchEnded: pinchEnds += 1
			default: break
			}
		}
		surface.receive(.began(.zero))
		surface.receive(.pinch(1), beginsPinch: true)
		surface.configure(leadingReserve: 0, usesPagingDrag: false) { _ in replacements += 1 }
		surface.receive(.moved(.zero))
		surface.detach()
		surface.detach()
		#expect(!surface.isUserInteractionEnabled)
		#expect(cancellations == 1 && pinchEnds == 1)
		surface.configure(leadingReserve: 0, usesPagingDrag: false) { _ in replacements += 1 }
		surface.receive(.ended(.zero, .zero))
		surface.receive(.pinch(1.2))
		surface.receive(.pinchEnded)
		#expect(replacements == 0)
		surface.receive(.began(.zero))
		surface.receive(.ended(.zero, .zero))
		surface.detach()
		#expect(replacements == 2)
	}

	@Test func pagingTakeoverCancelsContactButPreservesPinch() {
		let surface = PlayerSurfaceGestureView(frame: .zero)
		var cancellations = 0, pinchEnds = 0
		surface.configure(leadingReserve: 0, usesPagingDrag: false) { event in
			if case .cancelled = event { cancellations += 1 }
			if case .pinchEnded = event { pinchEnds += 1 }
		}
		surface.receive(.began(.zero))
		surface.receive(.pinch(1), beginsPinch: true)
		surface.configure(leadingReserve: 0, usesPagingDrag: true) { _ in Issue.record("Stale callback") }
		surface.receive(.cancelled)
		#expect(cancellations == 1 && pinchEnds == 0)
		surface.receive(.pinchEnded)
		#expect(pinchEnds == 1)
	}

	@Test func cancelledCandidateCannotReplaceNewTap() async {
		let session = Session()
		var singles = 0
		session.tap(portrait: true, candidate: {
			_ = session.cancel()
			session.tap(portrait: true, candidate: { nil }, single: { _ in singles += 1 },
						double: { Issue.record("Unexpected double") })
			return nil
		}, single: { _ in Issue.record("Stale tap") }, double: { Issue.record("Unexpected double") })
		await session.tapTask?.value
		#expect(singles == 1 && session.tapTask == nil)
	}

	@Test func stageTouchMirrorsReservedEdgeAndDetachesOnce() throws {
		let stage = PlayerStageTouchView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
		var cancellations = 0
		stage.semanticContentAttribute = .forceLeftToRight
		stage.bind(leadingReserve: 24, usesPagingDrag: false, enabled: true) {
			if case .cancelled = $0 { cancellations += 1 }
		}
		stage.layoutIfNeeded()
		let surface = try #require(stage.subviews.first as? PlayerSurfaceGestureView)
		let left = CGPoint(x: 10, y: 50)
		let right = CGPoint(x: 310, y: 50)
		#expect(stage.hitTest(left, with: nil) == nil)
		#expect(stage.hitTest(right, with: nil) === surface)
		stage.semanticContentAttribute = .forceRightToLeft
		stage.setNeedsLayout()
		stage.layoutIfNeeded()
		#expect(stage.hitTest(left, with: nil) === surface)
		#expect(stage.hitTest(right, with: nil) == nil)
		surface.receive(.began(left))
		stage.bind(leadingReserve: 0, usesPagingDrag: false, enabled: false) { _ in
			Issue.record("Disabled stage received input")
		}
		stage.detach()
		#expect(cancellations == 1)
		#expect(stage.hitTest(left, with: nil) == nil)
	}

	@Test func nativeSurfaceLeavesControlsAndReservedEdgeAlone() throws {
		let stage = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
		let surface = PlayerSurfaceGestureView(frame: CGRect(x: 24, y: 0, width: 296, height: 180))
		let button = UIButton(frame: CGRect(x: 50, y: 10, width: 44, height: 44))
		stage.addSubview(surface)
		stage.addSubview(button)
		surface.configure(leadingReserve: 24, usesPagingDrag: false, send: { _ in })
		#expect(stage.hitTest(CGPoint(x: 20, y: 20), with: nil) === stage)
		#expect(stage.hitTest(CGPoint(x: 60, y: 20), with: nil) === button)
		#expect(stage.hitTest(CGPoint(x: 100, y: 20), with: nil) === surface)
		let recognizers = try #require(surface.gestureRecognizers)
		#expect(recognizers.count == 2)
		#expect(recognizers.allSatisfy { $0.isEnabled && !$0.cancelsTouchesInView && !$0.delaysTouchesEnded })
		surface.configure(leadingReserve: 24, usesPagingDrag: true, send: { _ in })
		#expect(recognizers.allSatisfy { $0.isEnabled == ($0 is UIPinchGestureRecognizer) })
		surface.detach()
		#expect(recognizers.allSatisfy { !$0.isEnabled })
	}
}

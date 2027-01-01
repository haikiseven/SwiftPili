import SwiftUI
import UIKit
import Observation

@MainActor
final class LiveRouteController: UIViewController, UIKitCollectionControllable {
	private let roomID: Int
	private let position: PlayerRoutePosition?
	private let model = LiveRoomViewModel()
	private let state = LiveRoomStageState()
	private let target = PlayerViewportTarget()
	private let session = PlayerStageSession(display: PlayerGestureDisplay())
	private let stage = LiveRoomStageController()
	private let chrome = PlayerDetailChromeController()
	private let backdrop = PlayerAmbientArtworkView()
	private let topSafeAreaBar = UIView()
	private let loadingCurtain = UIView()
	private let loadingSpinner = UIActivityIndicatorView(style: .large)
	private let loadingBackButton = LiveRoomGlassButton()
	private var revealFallbackTask: Task<Void, Never>?
	private var revealedStage = false
	private let screenID = UUID()
	private let handoff = NativeShellHandoff()
	private var input: NativeRouteInput?
	private let routeBinder = ObservationBinder<RouteSnapshot?>()
	private var applyGeneration = 0
	private var hostActive = true
	private var appeared = false
	private var previousImmersive: Bool?
	private var previousAspect: Int?
	private var hiddenStatus = false
	private var usesDarkStatusBar = false
	private var showsBlackTopSafeArea = false
	private var isImmersive = false

	private struct RouteSnapshot {
		let input: NativeRouteInput
		let env: AppServiceEnvironment
		let resolved: (LiveRoomStageBinding, Animation?, Int?)
		let active: Bool
		let context: PlayerScreenPresentationContext?
		let source: PlayerAmbientSource?
		let handoffTarget: HandoffTarget?
		let fullscreen: Bool
		let covered: Bool
		let animate: Bool
	}

	init(roomID: Int, position: PlayerRoutePosition?) {
		self.roomID = roomID
		self.position = position
		super.init(nibName: nil, bundle: nil)
		model.seedCachedGeometry(roomID: roomID)
	}

	required init?(coder: NSCoder) { fatalError() }
	override var prefersStatusBarHidden: Bool {
		hiddenStatus || DuoAdaptiveStatusBarController.shared.hidesStatus(for: self)
	}
	override var preferredStatusBarStyle: UIStatusBarStyle {
		usesDarkStatusBar ? .darkContent : DuoAdaptiveStatusBarController.shared.style(for: self)
	}
	override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		overrideUserInterfaceStyle = .dark
		view.backgroundColor = .black
		backdrop.isUserInteractionEnabled = false
		backdrop.frame = view.bounds
		view.addSubview(backdrop)
		topSafeAreaBar.backgroundColor = .black
		topSafeAreaBar.isUserInteractionEnabled = false
		topSafeAreaBar.accessibilityElementsHidden = true
		topSafeAreaBar.isHidden = true
		view.addSubview(topSafeAreaBar)
		addChild(stage)
		stage.view.frame = view.bounds
		view.addSubview(stage.view)
		stage.didMove(toParent: self)

		loadingCurtain.backgroundColor = .black
		loadingCurtain.frame = view.bounds
		loadingCurtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		loadingSpinner.color = .white.withAlphaComponent(0.85)
		loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
		loadingCurtain.addSubview(loadingSpinner)
		loadingBackButton.configure(
			icon: NavigationButtonStyle.back,
			weight: .bold,
			accessibility: String(localized: "Back"),
			reduceTransparency: UIAccessibility.isReduceTransparencyEnabled
		)
		loadingBackButton.addAction(UIAction { [weak self] _ in
			guard let self else { return }
			if let dismiss = self.input?.nativeDismiss { dismiss() }
			else { self.input?.coordinator.goBack() }
		}, for: .touchUpInside)
		loadingBackButton.translatesAutoresizingMaskIntoConstraints = false
		loadingCurtain.addSubview(loadingBackButton)
		NSLayoutConstraint.activate([
			loadingSpinner.centerXAnchor.constraint(equalTo: loadingCurtain.centerXAnchor),
			loadingSpinner.centerYAnchor.constraint(equalTo: loadingCurtain.centerYAnchor),
			loadingBackButton.leadingAnchor.constraint(equalTo: loadingCurtain.safeAreaLayoutGuide.leadingAnchor, constant: 16),
			loadingBackButton.topAnchor.constraint(equalTo: loadingCurtain.safeAreaLayoutGuide.topAnchor, constant: 6),
			loadingBackButton.widthAnchor.constraint(equalToConstant: 44),
			loadingBackButton.heightAnchor.constraint(equalToConstant: 44),
		])
		view.addSubview(loadingCurtain)
		if model.hasResolvedInitialOrientation {
			revealedStage = true
			loadingCurtain.isHidden = true
		} else {
			loadingSpinner.startAnimating()
			revealFallbackTask = Task { @MainActor [weak self] in
				try? await Task.sleep(for: .milliseconds(750))
				guard !Task.isCancelled, let self, !self.revealedStage else { return }
				self.revealStage(animated: !UIAccessibility.isReduceMotionEnabled)
			}
		}
	}

	private func revealStage(animated: Bool) {
		guard !revealedStage else { return }
		revealedStage = true
		revealFallbackTask?.cancel()
		revealFallbackTask = nil
		loadingSpinner.stopAnimating()
		guard animated && view.window != nil else {
			loadingCurtain.isHidden = true
			loadingCurtain.alpha = 0
			return
		}
		UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
			self.loadingCurtain.alpha = 0
		} completion: { [weak self] _ in
			self?.loadingCurtain.isHidden = true
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		DuoAdaptiveStatusBarController.shared.refresh(host: self)
		backdrop.frame = view.bounds
		let pane = VideoDetailLayoutMetrics.singlePane(in: view, division: view.activeDivision)
		if isImmersive {
			topSafeAreaBar.isHidden = true
			stage.view.frame = pane ?? view.bounds
		} else {
			let top = hiddenStatus ? 0 : view.safeAreaInsets.top
			let bottom = view.safeAreaInsets.bottom
			let horizontalInsets: UIEdgeInsets = (pane == nil && !view.usesFoldingDetailLayout)
				? UIEdgeInsets(top: 0, left: view.safeAreaInsets.left, bottom: 0, right: view.safeAreaInsets.right)
				: .zero
			let frame = pane ?? view.bounds.inset(by: horizontalInsets)
			topSafeAreaBar.isHidden = !showsBlackTopSafeArea || top <= 0
			if !topSafeAreaBar.isHidden {
				topSafeAreaBar.frame = CGRect(x: frame.minX, y: 0, width: frame.width, height: top)
			}
			stage.view.frame = frame.inset(by: UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0))
		}
	}

	private var boundInWindow = false

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		resumeRouteObservation()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		appeared = true
		DuoAdaptiveStatusBarController.shared.register(host: self)
		resumeRouteObservation()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		appeared = false
		boundInWindow = false
		DuoAdaptiveStatusBarController.shared.unregister(host: self)
		handoff.detach()
		routeBinder.suspend()
		if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
			Task { @MainActor [weak self] in
				guard let self, self.parent == nil, self.viewIfLoaded?.window == nil else { return }
				self.tearDown()
			}
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard hostActive != environment.isActive else { return }
		hostActive = environment.isActive
		refresh()
	}

	func bind(_ input: NativeRouteInput) {
		self.input = input
		loadViewIfNeeded()
		refresh()
	}

	private func resumeRouteObservation() {
		guard input != nil else { return }
		if routeBinder.isSuspended {
			routeBinder.resume(forceApply: true)
		} else if !routeBinder.isActive || (!boundInWindow && view.window != nil) {
			refresh()
		}
	}

	private func refresh() {
		guard input != nil else { return }
		if routeBinder.isActive {
			if !routeBinder.isSuspended {
				routeBinder.invalidate(forceApply: true)
			}
			return
		}
		routeBinder.start(
			derive: { [weak self] in
				guard let self else { return nil }
				return self.deriveRouteSnapshot()
			},
			apply: { [weak self] snapshot, _ in
				guard let self, let snapshot else { return }
				self.applyRouteSnapshot(snapshot)
			}
		)
	}

	private func deriveRouteSnapshot() -> RouteSnapshot? {
		guard let input else { return nil }
		var env = input.environment
		let resolvedSurface = DetailSurfacePolicy.resolve(windowColorScheme: env.colorScheme)
		env.appSurface = resolvedSurface.surface
		env.colorScheme = resolvedSurface.colorScheme
		let coordinator = input.coordinator
		let dismiss = input.nativeDismiss ?? { coordinator.goBack() }
		let player = PlayerViewModel.shared
		var route = LiveNativeRoute(roomID: roomID, routePosition: position, viewModel: model,
			stageState: state, viewportTarget: target, playbackSession: session,
			environment: env, coordinator: coordinator, motion: input.motion)
		route.hostActive = hostActive
		route.onBack = dismiss
		let resolved = route.resolve()
		let active = route.isActiveLiveRoute
		let ownsPlayback = active && route.ownsPlayback
		let context = ownsPlayback ? player.presentationContext(screenID: screenID, lease: model.playerOwnerLease,
			route: .live(roomID), position: position, source: .live(roomID: roomID)) : nil
		let source = CinematicBackdrop(coverURL: model.roomInfo?.coverURL(for: .roomPoster),
			player: player, ownerLease: model.playerOwnerLease, isRouteActive: active).sourceForDisplay
		let activity = ownsPlayback && roomID > 0
			? HandoffTarget.live(roomID: roomID, title: model.roomInfo?.title ?? "") : nil
		let binding = resolved.0
		let immersive = binding.outer.standard == nil
		let ready = active && !player.isFullscreenPresentationActive && !player.isFullscreen && state.viewport != nil
			&& view.window != nil && !stage.view.bounds.isEmpty
		let orientationResolved = model.hasResolvedInitialOrientation
		if ownsPlayback, player.isCurrentPresentationSource(lease: model.playerOwnerLease, source: .live(roomID: roomID)),
		   let aspect = DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) {
			LiveRoomGeometryCache.shared.record(
				roomID: roomID,
				isPortrait: player.portraitPropagation.hasValidVideoGeometry ? player.isPortraitContent : (model.isPortraitHint ?? false),
				aspectRatio: aspect
			)
		}
		let animate = ready && appeared && revealedStage && orientationResolved && transitionCoordinator == nil
			&& previousImmersive == immersive && resolved.1 != nil
			&& previousAspect != resolved.2 && !input.motion.reducesGeometry
		previousImmersive = ready ? immersive : nil
		previousAspect = resolved.2
		let ownsScene = player.matchesScene(env.appSceneID)
		return RouteSnapshot(
			input: input,
			env: env,
			resolved: resolved,
			active: active,
			context: context,
			source: source,
			handoffTarget: activity,
			fullscreen: ownsScene && player.isFullscreen,
			covered: ownsScene && player.isFullscreenPresentationActive,
			animate: animate
		)
	}

	private func applyRouteSnapshot(_ snapshot: RouteSnapshot) {
		boundInWindow = view.window != nil
		applyGeneration &+= 1
		let token = applyGeneration
		let input = snapshot.input
		let env = snapshot.env
		let coordinator = input.coordinator
		let dismiss = input.nativeDismiss ?? { coordinator.goBack() }
		let player = PlayerViewModel.shared
		// Read fast-changing portrait controls outside the route's observation scope.
		let controls = LiveRoomPortraitController.Playback(player)
		let (binding, _, _) = snapshot.resolved
		let active = snapshot.active
		let context = snapshot.context
		let source = snapshot.source
		let handoffTarget = snapshot.handoffTarget
		let fullscreen = snapshot.fullscreen
		let covered = snapshot.covered
		let animate = snapshot.animate
		let immersive = binding.outer.standard == nil
		let wide = binding.outer.standard?.wide == true
		let isLight = env.colorScheme == .light && !immersive
		overrideUserInterfaceStyle = isLight ? .light : .dark
		view.backgroundColor = isLight ? .systemBackground : .black
		showsBlackTopSafeArea = isLight && !wide && !fullscreen
		if isImmersive != immersive {
			isImmersive = immersive
			view.setNeedsLayout()
		}
		if animate { stage.view.layoutIfNeeded() }
		stage.updateRoom(binding, controls: controls, environment: env, coordinator: coordinator,
						 dismiss: dismiss)
		stage.applyPlayback(binding.playback, target: target) { viewport, configuration in
			viewport.apply(configuration, environment: env, animated: animate,
						   disablesAnimations: input.motion.reducesGeometry)
		}
		if animate {
			UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.9,
						   initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.stage.view.layoutIfNeeded()
			}
		}
		if immersive { stage.portrait?.observePlayback(player) }
		if let flags = input.liveFlags {
			let ownsTouch = binding.playback?.ownsTouch == true
			Task { @MainActor [weak self] in
				guard self?.applyGeneration == token else { return }
				if flags.immersive != immersive { flags.immersive = immersive }
				if flags.ownsTouch != ownsTouch { flags.ownsTouch = ownsTouch }
			}
		}
		let showsBackdrop = (!immersive || !binding.outer.immersiveFillsFrame) && (immersive || env.appSurface == .cinematic)
		backdrop.isHidden = !showsBackdrop
		backdrop.showBackdrop(source: showsBackdrop ? source : nil,
			style: immersive ? .fullscreen(portrait: true) : .cinematic(safeTop: view.safeAreaInsets.top, playerHeight: nil),
			animateChanges: active, reduceTransparency: env.effectiveReduceTransparency,
			increasedContrast: env.effectiveColorSchemeContrast == .increased, reduceMotion: env.effectiveReduceMotion)
		stage.view.isUserInteractionEnabled = !covered
		stage.view.accessibilityElementsHidden = covered
		let nextHidden = fullscreen || immersive
		let nextDarkStatus = isLight && wide && !nextHidden
		if hiddenStatus != nextHidden || usesDarkStatusBar != nextDarkStatus {
			hiddenStatus = nextHidden
			usesDarkStatusBar = nextDarkStatus
			view.setNeedsLayout()
			setNeedsStatusBarAppearanceUpdate()
		} else {
			view.setNeedsLayout()
		}
		if !revealedStage && model.hasResolvedInitialOrientation && state.viewport != nil {
			stage.view.layoutIfNeeded()
			revealStage(animated: !input.motion.reducesGeometry)
		}
		if let context {
			chrome.attach(to: self)
			chrome.update(.init(presentation: context, navigation: coordinator, sceneID: env.appSceneID,
								liveRoom: model, fullscreen: fullscreen, presentationActive: covered))
		} else { chrome.detach() }
		handoff.update(appeared && view.window != nil ? handoffTarget : nil, on: self)
	}

	func tearDown() {
		guard input != nil else { return }
		revealFallbackTask?.cancel()
		revealFallbackTask = nil
		input = nil
		previousImmersive = nil
		previousAspect = nil
		applyGeneration &+= 1
		routeBinder.stop()
		handoff.detach()
		chrome.detach()
		backdrop.detach()
		stage.dismantleRoom()
	}
}

@MainActor
struct LiveNativeRoute {
	let roomID: Int
	let routePosition: PlayerRoutePosition?
	let viewModel: LiveRoomViewModel
	let stageState: LiveRoomStageState
	let viewportTarget: PlayerViewportTarget
	let playbackSession: PlayerStageSession
	let environment: AppServiceEnvironment
	let coordinator: AppCoordinator
	let motion: AppMotionPreferences
	var hostActive = true
	var onBack: (@MainActor () -> Void)? = nil

	private var player: PlayerViewModel { PlayerViewModel.shared }

	fileprivate var isActiveLiveRoute: Bool {
		hostActive && coordinator.isActivePlayerRoute(.live(roomID), position: routePosition)
	}

	private var roomAvailability: LiveRoomAvailability {
		viewModel.roomAvailability
	}

	private var isRoomOffline: Bool { roomAvailability.isOffline }

	private func stagePresentation(size: CGSize) -> LiveRoomStageState.Presentation {
		stageState.presentation(roomID: roomID, model: viewModel, player: player,
								regular: stageState.viewport?.regularWidth == true, size: size,
								offline: isRoomOffline)
	}

	private var playerPageNavigation: PlayerPageNavigationActions {
		PlayerPageNavigationActions(
			onBack: {
				if let onBack { onBack() } else { coordinator.goBack() }
			}, onHome: { coordinator.goHome() },
			onDownload: nil, onReport: nil, pageOwnsInlineNavigation: true
		)
	}

	fileprivate var ownsPlayback: Bool {
		guard let lease = viewModel.playerOwnerLease else { return false }
		return player.isCurrentOwner(lease, in: environment.appSceneID)
	}

	private var isCurrentRoomPlaybackUnavailable: Bool {
		guard ownsPlayback, player.mode == .live else { return false }
		return (player.error ?? player.videoPresentationFailureMessage) != nil
	}

	func resolve() -> (LiveRoomStageBinding, Animation?, Int?) {
		let viewport = stageState.viewport
		let fallbackBounds = WindowMetricsFallback.currentBounds
		let fallbackInsets = AppWindowMetrics.safeAreaInsets
		let size = viewport?.size ?? CGSize(
			width: max(0, fallbackBounds.width - fallbackInsets.left - fallbackInsets.right),
			height: max(0, fallbackBounds.height - fallbackInsets.top - fallbackInsets.bottom)
		)
		let presentation = stagePresentation(size: size)
		let input = environment.authManager.isLoggedIn
		let transport = viewModel.streamUnavailable == nil && viewModel.error == nil
			&& !isCurrentRoomPlaybackUnavailable
		let outer = stageState.outerLayout(
			size: size, insets: viewport?.containerInsets ?? fallbackInsets,
			window: viewport?.insets ?? fallbackInsets, windowHeight: viewport?.windowHeight ?? fallbackBounds.height,
			presentation: presentation, player: player, hasInfo: viewModel.roomInfo != nil,
			offline: isRoomOffline, loggedIn: input, transport: transport,
			division: viewport?.division, horizontalDivision: viewport?.horizontalDivision,
			rtl: viewport?.rtl ?? false,
			folding: viewport?.folding ?? false,
			duoCoverBleedRatio: PlayerStagePreferences.shared.snapshot.duoCoverBleedRatio,
			fallbackAspectRatio: viewModel.cachedAspectRatio
		)
		return inlineContent(outer: outer, viewportReady: viewport != nil, currentSource: presentation.currentSource,
							 hasInput: input, hasTransport: transport)
	}

	private func inlineContent(outer: LiveRoomStageState.OuterLayout, viewportReady: Bool, currentSource: Bool,
							   hasInput: Bool, hasTransport: Bool) -> (LiveRoomStageBinding, Animation?, Int?) {
		let layout = outer.standard
		let immersive = layout == nil
		let wide = layout?.wide == true
		let liveAspectKey = (currentSource ? DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) : nil)
			.map { Int(($0 * 100).rounded()) }
		let liveAspectAnimation: Animation? = (!immersive
			&& DetailDepartureHeightFreezePolicy.allowsInlineHeightAnimation(
				isActiveRoute: isActiveLiveRoute,
				isWideLayout: wide,
				isFullscreenPresentationActive: player.isFullscreenPresentationActive,
				isFullscreen: player.isFullscreen
			))
			? motion.animation(normal: .snappy(duration: 0.22))
			: nil
		let radius = wide ? DetailStageLayout.playerCornerRadius : 0
		let playback = viewportReady && isActiveLiveRoute && ownsPlayback && !PlayerDetailSurfacePolicy.hostOwnsInlineSurface(
			player: player, lease: viewModel.playerOwnerLease
		) ? inlinePlayer(size: outer.frame.size, immersive: immersive, hostChrome: outer.chrome, radius: radius) : nil

		return (LiveRoomStageBinding(
			roomID: roomID, routePosition: routePosition, viewModel: viewModel, player: player,
			state: stageState, active: isActiveLiveRoute && !player.isFullscreenPresentationActive,
			roomAvailability: roomAvailability, outer: outer, navigation: playerPageNavigation,
			hasInput: hasInput, hasTransport: hasTransport, target: viewportTarget, playback: playback
		), liveAspectAnimation, liveAspectKey)
	}

	private func inlinePlayer(size: CGSize, immersive: Bool, hostChrome: LiveHostChromeExtent,
							  radius: CGFloat) -> PlayerViewportController.Configuration {
		PlayerStageInput(
			owner: PlayerViewModel.liveOwner(roomID), surfaceRole: .inline,
			viewportTarget: viewportTarget, verticalPagingGestureSink: nil,
			liveQualityControl: stageState.inlineQuality(roomID: roomID, position: routePosition,
													   room: viewModel, player: player,
													   coordinator: coordinator, immersive: immersive),
			container: immersive ? .inlineFullBleed(hostChromeTop: hostChrome.top,
												   hostChromeBottom: hostChrome.bottom,
												   hostOwnsTransportRow: true) : .inlineSafeArea,
			pageNavigationActions: immersive ? nil : playerPageNavigation,
			showsAnimeOptions: false, fullscreenViewportAspect: nil,
			inlineViewportSize: size, inlineCornerRadius: radius, isInlinePortraitImmersive: false,
			fullscreenSafeAreaInsets: nil, screenLease: viewModel.playerOwnerLease,
			presentationReceipt: nil, fullscreenHostIdentity: nil,
			placeholderCoverURL: viewModel.roomInfo?.coverURL(for: .roomPoster),
			showsLoadingIndicator: !isRoomOffline && viewModel.streamUnavailable == nil && viewModel.error == nil,
			endedRecommendations: [], onSelectEndedRecommendation: nil,
			appSceneID: environment.appSceneID, playerColorScheme: environment.colorScheme,
			stageContrast: environment.effectiveColorSchemeContrast, verticalSizeClass: environment.verticalSizeClass,
			reduceMotion: environment.effectiveReduceMotion,
			reduceTransparency: environment.effectiveReduceTransparency,
			motion: motion, session: playbackSession
		).makeConfiguration()
	}
}

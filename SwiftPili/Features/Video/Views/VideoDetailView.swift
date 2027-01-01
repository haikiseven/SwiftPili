import Observation
import SwiftData
import SwiftUI
import UIKit

final class VideoDetailViewportView: UIView {
	var report: ((CGSize) -> Void)?
	private var delivered: CGSize?
	private var pending: Task<Void, Never>?

	override func didMoveToWindow() {
		super.didMoveToWindow()
		invalidate()
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard report != nil, window != nil, pending == nil, bounds.size != delivered else { return }
		pending = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self else { return }
			pending = nil
			guard let window, let report,
				  let size = Self.acceptedSize(bounds.size, window: window.bounds.size),
				  size != delivered else { return }
			delivered = size
			report(size)
		}
	}

	static func acceptedSize(_ size: CGSize, window: CGSize) -> CGSize? {
		guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return nil }
		// The window and the detail column can rotate in different layout passes.
		if window.width > 1, window.height > 1 {
			let rotated = abs(size.width - window.height) < 1 && abs(size.height - window.width) < 1
			let height = rotated ? window.width : window.height
			guard size.height >= height * 0.78 else { return nil }
		}
		return CGSize(width: size.width.rounded(), height: size.height.rounded())
	}

	func invalidate() {
		pending?.cancel()
		pending = nil
		delivered = nil
	}
}

@MainActor
struct VideoDetailStageConfiguration {
	let slotWidth: CGFloat?
	let slotHeight: CGFloat
	let paging: PortraitDragOffsetBox?
	let session: PortraitImmersiveFeedSession?
	let stageSize: CGSize
	let avatarURL: @MainActor (VideoID) -> String
	let navigation: PlayerDetailInlineNavigationOverlay?
	let target: PlayerViewportTarget
	let configuration: PlayerViewportController.Configuration?
	let mode: VideoDetailSurfaceView.Mode
	let radius: CGFloat
	let motion: AppMotionPreferences

	static func make(
		lifecycle: VideoRouteLifecycle,
		player: PlayerViewModel,
		isImmersiveStage: Bool,
		stageSize: CGSize,
		isWideLayout: Bool,
		wideVideoSize: @autoclosure () -> CGSize,
		containerWidth: @autoclosure () -> CGFloat,
		playerVideoHeight: @autoclosure () -> CGFloat,
		cornerRadius: CGFloat,
		isActiveVideoRoute: Bool,
		hostOwnsInlineSurface: @autoclosure () -> Bool,
		placeholderCoverURL: @autoclosure () -> String?,
		hasInlineExitChrome: @escaping @MainActor () -> Bool,
		playerPageNavigation: @autoclosure () -> PlayerPageNavigationActions,
		immersivePagingSink: @autoclosure () -> PlayerVerticalPagingCoordinator?,
		immersivePagingNeighboursReachable: @autoclosure () -> Bool,
		avatarURL: @escaping @MainActor (VideoID) -> String,
		handleSelectEndedRecommendation: @escaping (PlayerEndedRecommendation) -> Void,
		playbackSceneID: @autoclosure () -> UUID?,
		playbackColorScheme: @autoclosure () -> ColorScheme,
		playbackContrast: @autoclosure () -> ColorSchemeContrast,
		playbackVerticalSizeClass: @autoclosure () -> UserInterfaceSizeClass?,
		playbackReduceMotion: @autoclosure () -> Bool,
		commentReduceTransparency: @autoclosure () -> Bool,
		motion: AppMotionPreferences
	) -> Self {
		let viewModel = lifecycle.viewModel
		let screenOwner = lifecycle.screenOwner
		let viewportTarget = lifecycle.viewportTarget
		let compactCoverInsets = (!isImmersiveStage && !isWideLayout)
			? lifecycle.canvas.coverPlayerInsets(bleedRatio: PlayerStagePreferences.shared.snapshot.duoCoverBleedRatio)
			: .zero
		let compactInsetSum = compactCoverInsets.left + compactCoverInsets.right
		let compactWidth = max(0, containerWidth() - compactInsetSum)
		let slotWidth: CGFloat? = if isImmersiveStage {
			stageSize.width
		} else if isWideLayout {
			wideVideoSize().width
		} else if compactInsetSum > 0 {
			compactWidth
		} else {
			nil
		}
		let slotHeight = isImmersiveStage ? stageSize.height : playerVideoHeight()
		let viewportSize = isImmersiveStage
			? stageSize
			: CGSize(
				width: isWideLayout ? wideVideoSize().width : compactWidth,
				height: playerVideoHeight()
			)
		let effectiveCornerRadius: CGFloat = isImmersiveStage ? 0 : cornerRadius
		let outgoingStill = !isActiveVideoRoute ? player.outgoingRouteStill(for: screenOwner) : nil
		let surface: VideoDetailSurfaceView.Mode = isActiveVideoRoute
			? (hostOwnsInlineSurface() ? .hosted : .live)
			: outgoingStill.map(VideoDetailSurfaceView.Mode.still) ?? .cover(placeholderCoverURL())
		let navigation = isImmersiveStage ? nil : PlayerDetailInlineNavigationOverlay(
			player: player,
			isActiveRoute: isActiveVideoRoute,
			hasInlineExitChrome: hasInlineExitChrome,
			cornerRadius: effectiveCornerRadius,
			actions: playerPageNavigation()
		)
		let awaitingManualPlay = viewModel.isAwaitingManualPlay
		let startDeferred: (@MainActor () -> Void)? = awaitingManualPlay ? { @MainActor [weak viewModel] in
			guard let viewModel else { return }
			viewModel.startDeferredPlayback()
		} : nil
		let configuration: PlayerViewportController.Configuration?
		if surface == .live {
			configuration = VideoDetailPlayerConfigurationInput(
				owner: screenOwner, viewportTarget: viewportTarget,
				verticalPagingGestureSink: immersivePagingSink(),
				pageNavigationActions: playerPageNavigation(),
				inlineViewportSize: viewportSize, inlineCornerRadius: effectiveCornerRadius,
				isInlinePortraitImmersive: isImmersiveStage,
				screenLease: viewModel.playerLease, placeholderCoverURL: placeholderCoverURL(),
				showsLoadingIndicator: !awaitingManualPlay && viewModel.error == nil && viewModel.unavailability == nil,
				onStartDeferredPlayback: startDeferred,
				relatedVideos: viewModel.relatedVideos,
				onSelectEndedRecommendation: handleSelectEndedRecommendation,
				appSceneID: playbackSceneID(), playerColorScheme: playbackColorScheme(),
				stageContrast: playbackContrast(), verticalSizeClass: playbackVerticalSizeClass(),
				reduceMotion: playbackReduceMotion(), reduceTransparency: commentReduceTransparency(),
				motion: motion, session: lifecycle.playbackSession
			).makeConfiguration()
		} else {
			configuration = nil
		}
		return Self(slotWidth: slotWidth, slotHeight: slotHeight,
					paging: isImmersiveStage ? lifecycle.immersiveDragOffsetBox : nil,
					session: isImmersiveStage && immersivePagingNeighboursReachable() ? lifecycle.immersiveFeedSession : nil,
					stageSize: stageSize, avatarURL: avatarURL,
					navigation: navigation, target: viewportTarget, configuration: configuration, mode: surface,
					radius: effectiveCornerRadius, motion: motion)
	}
}

@MainActor
private struct VideoStageUpdate {
	let environment: AppServiceEnvironment
	let disablesAnimations: Bool
	let animated: Bool
	let animate: (@escaping () -> Void) -> Void
}

@MainActor
final class VideoRouteController: UIViewController, UIKitCollectionControllable {
	private let target: VideoRouteTarget
	private let position: PlayerRoutePosition?
	private let lifecycle: VideoRouteLifecycle
	private var binding: VideoDetailView?
	private var layout: VideoDetailLayoutController?
	private let chrome = PlayerDetailChromeController()
	private let handoff = NativeShellHandoff()
	private let dismissal = PresentationDismissGestureGate.ProbeView()
	private var batch: VideoDetailBatchPresenter?
	private let routeBinder = ObservationBinder<RouteSnapshot?>()
	private var appeared = false
	private var hostActive = true
	private var hidesStatus = false
	private var usesDarkStatusBar = false
	private var previous: Geometry?
	private var resolved: VideoDetailView?
	private var refreshing = false

	private struct RouteSnapshot {
		let detail: VideoDetailView
		let state: VideoDetailStageState
		let context: VideoStageUpdate
		let covered: Bool
		let isSceneFullscreen: Bool
		let presentation: PlayerScreenPresentationContext?
		let navActions: PlayerPageNavigationActions?
		let handoffTarget: HandoffTarget?
		let request: VideoDetailView.BatchRequest?
	}

	convenience init(target: VideoRouteTarget, position: PlayerRoutePosition) {
		self.init(target: target, position: position, lifecycle: VideoDetailView.makeLifecycle(target: target))
	}

	fileprivate init(target: VideoRouteTarget, position: PlayerRoutePosition?, lifecycle: VideoRouteLifecycle) {
		self.target = target
		self.position = position
		self.lifecycle = lifecycle
		super.init(nibName: nil, bundle: nil)
		navigationItem.largeTitleDisplayMode = .never
	}

	required init?(coder: NSCoder) { fatalError() }
	override var prefersStatusBarHidden: Bool {
		hidesStatus || DuoAdaptiveStatusBarController.shared.hidesStatus(for: self)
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
		view.tintColor = .label
		dismissal.isUserInteractionEnabled = false
		view.addSubview(dismissal)
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self,
								 UITraitDisplayScale.self, UITraitPreferredContentSizeCategory.self]) {
			(owner: VideoRouteController, _: UITraitCollection) in owner.refresh()
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		resumeRouteObservation()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		appeared = true
		DuoAdaptiveStatusBarController.shared.register(host: self)
		if routeBinder.isSuspended || !routeBinder.isActive {
			resumeRouteObservation()
		} else {
			handoff.update(resolved?.handoffTarget, on: self)
		}
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		appeared = false
		layout?.endInlineScrollCondensing()
		DuoAdaptiveStatusBarController.shared.unregister(host: self)
		handoff.detach()
		routeBinder.suspend()
		if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
			// Defer fallback teardown so navigation didShow / presentationControllerDidDismiss
			// can commit the route change and hand playback off to the in-app mini-player first.
			Task { @MainActor [weak self] in
				guard let self, self.parent == nil, self.viewIfLoaded?.window == nil else { return }
				self.tearDown()
			}
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		DuoAdaptiveStatusBarController.shared.refresh(host: self)
		guard let layout else { return }
		let region = view.activeDivision
		let pane = VideoDetailLayoutMetrics.singlePane(in: view, division: region)
		layout.view.frame = pane ?? view.bounds
		layout.view.clipsToBounds = pane != nil
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: pane == nil ? view.playerSafeInsets : layout.view.safeAreaInsets,
													   rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft,
													   folding: view.usesFoldingDetailLayout)
		let divided = VideoDetailLayoutMetrics.DividedViewport(view: view, division: region)
		// Commit the measured pane with the same fold and inset sample. The
		// deferred measurement still reports keyboard changes.
		if canvas.folding, !layout.view.bounds.isEmpty {
			var metrics = lifecycle.containerMetrics
			metrics.update(size: layout.view.bounds.size, isRegularWidth: view.traitCollection.horizontalSizeClass == .regular,
						   divided: divided != nil)
			if lifecycle.containerMetrics != metrics { lifecycle.containerMetrics = metrics }
		}
		if lifecycle.canvas != canvas { lifecycle.canvas = canvas }
		if lifecycle.dividedStage != divided { lifecycle.dividedStage = divided }
		let hover = VideoDetailLayoutMetrics.HoverSplit(bounds: view.bounds, safeArea: view.safeAreaInsets, division: region)
		if lifecycle.hoverSplit != hover {
			lifecycle.hoverSplit = hover
		}
		if DeviceCapability.requiresPadTopSafeAreaGuard, let window = view.window {
			let origin = view.convert(view.bounds, to: window).minY
			let gap = max(0, window.safeAreaInsets.top - max(origin, view.safeAreaInsets.top))
			if abs(layout.additionalSafeAreaInsets.top - gap) > 0.5 {
				layout.additionalSafeAreaInsets.top = gap
			}
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		let active = environment.isActive && environment.isTabSelected
		guard active != hostActive else { return }
		hostActive = active
		guard binding != nil else { return }
		lifecycle.hostActive = active
		refresh()
	}

	func bind(_ input: NativeRouteInput) {
		bind(VideoDetailView(motion: input.motion, target: target, lifecycle: lifecycle,
							 routePosition: position, coordinator: input.coordinator,
							 environment: input.environment, nativeDismiss: input.nativeDismiss))
	}

	fileprivate func bind(_ detail: VideoDetailView) {
		binding = detail
		lifecycle.onInlineScroll = { [weak self] in self?.trackInlineScroll() }
		if lifecycle.hostActive != hostActive { lifecycle.hostActive = hostActive }
		loadViewIfNeeded()
		if layout == nil {
			// Detachment retires the column, its slot probe and ambient artwork.
			let child = VideoDetailLayoutController()
			child.onScrollSettled = { [weak self] in self?.syncCompactInlineIfNeeded() }
			layout = child
			addChild(child)
			child.view.frame = view.bounds
			view.addSubview(child.view)
			child.didMove(toParent: self)
		}
		refresh()
	}

	private struct Geometry {
		let size: CGSize
		let presentation: DetailStagePresentation?
		let immersive: Bool
		let height: CGFloat
		let active: Bool
	}

	private func stageUpdate(_ state: VideoDetailStageState, covered: Bool) -> VideoStageUpdate {
		let detail = state.comments.detail
		let next = Geometry(size: lifecycle.containerMetrics.containerSize,
							presentation: state.comments.wide ? detail.stagePresentation : nil,
							immersive: state.immersive, height: state.stage.slotHeight, active: state.comments.active)
		let old = previous
		previous = next
		let enabled = appeared && !covered && !detail.motion.reducesGeometry && transitionCoordinator == nil
		var duration: TimeInterval = 0
		if enabled, let old, old.size == next.size {
			if old.active != next.active { duration = 0.2 }
			else if next.active && old.presentation != next.presentation { duration = 0.45 }
			else if next.active && old.immersive != next.immersive { duration = 0.32 }
			else if old.height != next.height && (next.presentation != nil ||
				DetailDepartureHeightFreezePolicy.allowsInlineHeightAnimation(
					isActiveRoute: next.active, isWideLayout: false,
					isFullscreenPresentationActive: covered, isFullscreen: detail.player.isFullscreen)) {
				duration = 0.32
			}
		}
		return VideoStageUpdate(environment: detail.environment, disablesAnimations: !enabled,
								animated: duration > 0) { changes in
			guard duration > 0 else { changes(); return }
			UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.93,
						   initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction],
						   animations: changes)
		}
	}

	private func resumeRouteObservation() {
		guard binding != nil, layout != nil else { return }
		if routeBinder.isSuspended {
			routeBinder.resume(forceApply: true)
		} else if !routeBinder.isActive {
			refresh()
		}
	}

	private func refresh() {
		guard binding != nil, layout != nil else { return }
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
		guard var detail = binding, let layout else { return nil }
		// Player callbacks can outlive the environment that installed them.
		detail.nativeDismiss = { [weak self, weak layout] in
			guard let self, let layout, self.layout === layout,
				  let current = self.binding, current.isActiveVideoRoute else { return }
			current.dismissRoute()
		}
		let resolvedSurface = DetailSurfacePolicy.resolve(windowColorScheme: detail.environment.colorScheme)
		detail.environment.colorScheme = resolvedSurface.colorScheme
		detail.environment.appSurface = resolvedSurface.surface
		let traits = traitCollection
		if traits.horizontalSizeClass != .unspecified {
			detail.environment.horizontalSizeClass = traits.horizontalSizeClass == .regular ? .regular : .compact
		}
		if traits.verticalSizeClass != .unspecified {
			detail.environment.verticalSizeClass = traits.verticalSizeClass == .compact ? .compact : .regular
		}
		if traits.displayScale > 0 { detail.environment.displayScale = traits.displayScale }
		detail.environment.dynamicTypeSize = DynamicTypeSize(traits.preferredContentSizeCategory) ?? .large
		resolved = detail
		let nested = refreshing
		refreshing = true
		defer { refreshing = nested }
		lifecycle.prepareCommentTransfer(toWide: detail.isWideLayout, stageVisible: detail.stagePresentation == .stage)
		let player = detail.player
		let ownsScene = player.matchesScene(detail.playbackSceneID)
		let covered = ownsScene && player.isFullscreenPresentationActive
		let isSceneFullscreen = ownsScene && player.isFullscreen
		let radius = detail.showsWideChrome ? DetailStageLayout.playerCornerRadius : 0
		let state = VideoDetailStageState(detail, cornerRadius: radius)
		let context = stageUpdate(state, covered: covered)
		let presentation = detail.presentationContext
		let navActions = presentation == nil ? nil : detail.playerPageNavigation
		let handoffTarget = appeared ? detail.handoffTarget : nil
		return RouteSnapshot(
			detail: detail,
			state: state,
			context: context,
			covered: covered,
			isSceneFullscreen: isSceneFullscreen,
			presentation: presentation,
			navActions: navActions,
			handoffTarget: handoffTarget,
			request: lifecycle.batchDownload
		)
	}

	private func applyRouteSnapshot(_ snapshot: RouteSnapshot) {
		guard let layout else { return }
		let detail = snapshot.detail
		let isStandardLight = detail.environment.colorScheme == .light && !snapshot.state.immersive
		overrideUserInterfaceStyle = isStandardLight ? .light : .dark
		view.backgroundColor = isStandardLight ? .systemBackground : .black
		// Apply imperative UI updates outside withObservationTracking so child views
		// (player seek bar, transport time, artwork, comments) cannot leak high-frequency
		// observable reads or synchronous mutations back into the route's observation scope.
		layout.update(snapshot.state, context: snapshot.context)
		layout.view.isUserInteractionEnabled = !snapshot.covered
		layout.view.accessibilityElementsHidden = snapshot.covered
		isModalInPresentation = snapshot.state.stage.configuration?.ownsTouch == true
		dismissal.setHeld(snapshot.state.comments.active, policy: .videoDetailBrowsing)
		let hidden = snapshot.isSceneFullscreen || snapshot.state.immersive
		let nextDarkStatus = isStandardLight && detail.isWideLayout && !hidden
		if hidesStatus != hidden || usesDarkStatusBar != nextDarkStatus {
			hidesStatus = hidden
			usesDarkStatusBar = nextDarkStatus
			setNeedsStatusBarAppearanceUpdate()
			navigationController?.setNeedsStatusBarAppearanceUpdate()
		}
		if let presentation = snapshot.presentation, let actions = snapshot.navActions {
			chrome.attach(to: self)
			chrome.update(.init(presentation: presentation, navigation: detail.coordinator,
								sceneID: detail.playbackSceneID, fullscreen: snapshot.isSceneFullscreen,
								presentationActive: snapshot.covered, actions: actions))
		} else { chrome.detach() }
		handoff.update(snapshot.handoffTarget, on: self)
		let request = snapshot.request
		if batch?.id != request?.presentation.id {
			batch?.finish()
			batch = request.map { VideoDetailBatchPresenter(id: $0.presentation.id) }
		}
		if let request { batch?.bind(detail: detail, request: request) }
	}

	// Follows a compact scroll without the page refresh: only the stage height and the
	// insets derived from it change, and they track the finger without animation.
	private func trackInlineScroll() {
		guard let detail = resolved, let layout else { return }
		// A write made by the refresh itself is applied once the refresh has finished.
		guard !refreshing else {
			Task { @MainActor [weak self] in self?.trackInlineScroll() }
			return
		}
		guard detail.isActiveVideoRoute, !detail.isWideLayout else { return refresh() }
		let immersive = detail.rendersFullBleedImmersiveStage
		let radius = detail.showsWideChrome ? DetailStageLayout.playerCornerRadius : 0
		let column = detail.columnLayout
		let drawerTop = detail.compactCommentsOverlayConfiguration.topInset + detail.lifecycle.canvas.top
		if !immersive && !detail.hostOwnsInlineSurface && !detail.player.isFullscreen {
			let insets = detail.compactCoverPlayerInsets
			let insetSum = insets.left + insets.right
			let compactWidth = max(0, detail.containerWidth - insetSum)
			let slotWidth: CGFloat? = insetSum > 0 ? compactWidth : nil
			let slotHeight = detail.playerVideoHeight
			let viewportSize = CGSize(width: compactWidth, height: slotHeight)
			if layout.trackInlineGeometry(
				target: detail.lifecycle.viewportTarget,
				slotWidth: slotWidth,
				slotHeight: slotHeight,
				viewportSize: viewportSize,
				radius: radius,
				restoringInline: detail.player.isPiPRestoringInline,
				column: column,
				drawerTop: drawerTop
			) {
				if let old = previous {
					previous = Geometry(size: old.size, presentation: old.presentation, immersive: old.immersive,
										height: slotHeight, active: old.active)
				}
				detail.cacheCompactHeight()
				return
			}
		}
		let stage = detail.stageConfiguration(immersive: immersive, cornerRadius: radius)
		if let old = previous {
			previous = Geometry(size: old.size, presentation: old.presentation, immersive: old.immersive,
								height: stage.slotHeight, active: old.active)
		}
		let player = detail.player
		let covered = player.matchesScene(detail.playbackSceneID) && player.isFullscreenPresentationActive
		let enabled = appeared && !covered && !detail.motion.reducesGeometry && transitionCoordinator == nil
		let context = VideoStageUpdate(environment: detail.environment, disablesAnimations: !enabled,
									   animated: false) { changes in changes() }
		layout.track(stage, column: column, drawerTop: drawerTop, context: context)
		detail.cacheCompactHeight()
	}

	private func syncCompactInlineIfNeeded() {
		guard let layout else { return }
		layout.endInlineScrollCondensing()
		guard let detail = resolved, layout.consumeCompactInlineSync(),
			  !refreshing, detail.isActiveVideoRoute, !detail.isWideLayout else { return }
		let immersive = detail.rendersFullBleedImmersiveStage
		let radius = detail.showsWideChrome ? DetailStageLayout.playerCornerRadius : 0
		let stage = detail.stageConfiguration(immersive: immersive, cornerRadius: radius)
		let context = VideoStageUpdate(environment: detail.environment, disablesAnimations: true,
									   animated: false) { changes in changes() }
		layout.track(stage, column: detail.columnLayout,
					 drawerTop: detail.compactCommentsOverlayConfiguration.topInset + detail.lifecycle.canvas.top,
					 context: context)
	}

	func tearDown() {
		guard let layout else { return }
		self.layout = nil
		binding = nil
		resolved = nil
		lifecycle.onInlineScroll = nil
		routeBinder.stop()
		appeared = false
		lifecycle.hostActive = false
		previous = nil
		handoff.detach()
		dismissal.setHeld(false, policy: .videoDetailBrowsing)
		lifecycle.commentPresentation.cancelPendingAction()
		lifecycle.replyPresentation.cancelPendingAction()
		lifecycle.commentLinkLifetime.invalidate()
		lifecycle.composer.cancelSend()
		lifecycle.composer.collapse()
		chrome.detach()
		batch?.finish()
		batch = nil
		layout.willMove(toParent: nil)
		layout.detach()
		layout.view.removeFromSuperview()
		layout.removeFromParent()
		isModalInPresentation = false
		if hidesStatus {
			hidesStatus = false
			setNeedsStatusBarAppearanceUpdate()
		}
	}
}

private final class VideoDetailLayoutController: UIViewController {
	private final class Canvas: UIView {
		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			let hit = super.hitTest(point, with: event)
			return hit === self ? nil : hit
		}
	}

	private let stage = VideoDetailStageController()
	private let topSafeAreaBar = UIView()
	private let column = VideoDetailColumnController()
	private let backdrop = PlayerAmbientArtworkView()
	private let measurement = PlayerDetailMeasurement.Probe()
	private var translation: SystemTranslationHostController?
	private var wideComments: VideoWideCommentsController?
	private var wide = false
	private var showsBlackTopSafeArea = false
	private var playlist: VideoDetailPlaylistView?
	private let composerScrim = VideoDetailComposerDismissScrimView(frame: .zero)
	private let drawerArea = Canvas()
	private var drawer: CommentDrawerViewController?
	private let feedback = ContentLinkFeedbackController()
	private let threadLinks = ContentLinkLifetime()
	private var drawerTop: CGFloat = 0
	private let pageController = VideoDetailErrorController()
	private let viewport = VideoDetailViewportView()
	private var origin = CGPoint.zero
	private var width: CGFloat?
	private var height: CGFloat = 0

	override func loadView() { view = Canvas() }

	override func viewDidLoad() {
		super.viewDidLoad()
		for layer in [backdrop, measurement] as [UIView] {
			layer.isUserInteractionEnabled = false
			layer.accessibilityElementsHidden = true
			layer.frame = view.bounds
			layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.addSubview(layer)
		}
		viewport.isUserInteractionEnabled = false
		viewport.accessibilityElementsHidden = true
		viewport.frame = view.bounds
		viewport.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(viewport)
		addChild(column)
		view.addSubview(column.view)
		column.didMove(toParent: self)
		topSafeAreaBar.backgroundColor = .black
		topSafeAreaBar.isUserInteractionEnabled = false
		topSafeAreaBar.accessibilityElementsHidden = true
		topSafeAreaBar.isHidden = true
		view.addSubview(topSafeAreaBar)
		drawerArea.clipsToBounds = true
		view.addSubview(drawerArea)
		stage.overrideUserInterfaceStyle = .dark
		addChild(stage)
		view.addSubview(stage.view)
		stage.didMove(toParent: self)
		addChild(pageController)
		let overlay = pageController.view!
		overlay.isUserInteractionEnabled = false
		overlay.frame = view.bounds
		overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(overlay)
		pageController.didMove(toParent: self)
		view.addSubview(composerScrim)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		layoutStage()
	}

	private func layoutStage() {
		wideComments?.updatePanelPosition()
		let top = wide ? view.safeAreaInsets.top : 0
		let columnFrame = view.bounds.inset(by: UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0))
		if column.view.frame != columnFrame { column.view.frame = columnFrame }
		if topSafeAreaBar.isHidden == showsBlackTopSafeArea { topSafeAreaBar.isHidden = !showsBlackTopSafeArea }
		if showsBlackTopSafeArea {
			topSafeAreaBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.safeAreaInsets.top)
		}
		if composerScrim.frame != view.bounds { composerScrim.frame = view.bounds }
		if let playlist {
			let safe = view.safeAreaLayoutGuide.layoutFrame
			let size = playlist.sizeThatFits(safe.size)
			let capsule = CGRect(x: safe.minX, y: safe.maxY - size.height, width: safe.width, height: size.height)
			if playlist.frame != capsule { playlist.frame = capsule }
		}
		let drawer = CGRect(x: 0, y: drawerTop, width: view.bounds.width, height: max(0, view.bounds.height - drawerTop))
		if drawerArea.frame != drawer { drawerArea.frame = drawer }
		let w = width ?? view.bounds.width
		let rtl = wide && view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let x = rtl ? view.bounds.width - origin.x - w : origin.x
		let frame = CGRect(x: x, y: top + origin.y, width: w, height: height)
		if stage.view.frame != frame { stage.view.frame = frame }
	}

	var onScrollSettled: (() -> Void)? {
		didSet {
			if isViewLoaded { column.setOnScrollSettled(onScrollSettled) }
		}
	}
	private var pendingCompactInlineSync = false

	func consumeCompactInlineSync() -> Bool {
		let pending = pendingCompactInlineSync
		pendingCompactInlineSync = false
		return pending
	}

	func endInlineScrollCondensing() {
		stage.setInlineScrollCondensing(false)
	}

	private func layoutTrackedInlineStage() {
		let top = wide ? view.safeAreaInsets.top : 0
		if drawer != nil {
			let nextDrawer = CGRect(x: 0, y: drawerTop, width: view.bounds.width,
									height: max(0, view.bounds.height - drawerTop))
			if drawerArea.frame != nextDrawer { drawerArea.frame = nextDrawer }
		}
		let w = width ?? view.bounds.width
		let rtl = wide && view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let x = rtl ? view.bounds.width - origin.x - w : origin.x
		let frame = CGRect(x: x, y: top + origin.y, width: w, height: height)
		if stage.view.frame != frame { stage.view.frame = frame }
	}

	func update(_ page: VideoDetailStageState, context: VideoStageUpdate) {
		loadViewIfNeeded()
		let detail = page.comments.detail
		wide = page.comments.wide
		let regular = detail.sizeClass == .regular
		measurement.bind(PlayerDetailMeasurement(
			fullscreen: detail.player.isFullscreenPresentationActive, active: page.comments.active,
			publish: { [lifecycle = detail.lifecycle] size in
				guard !lifecycle.canvas.folding else { return }
				var metrics = lifecycle.containerMetrics
				metrics.update(size: size, isRegularWidth: regular, divided: lifecycle.dividedStage != nil)
				if lifecycle.containerMetrics != metrics { lifecycle.containerMetrics = metrics }
			}, wide: wide, publishDocked: { [lifecycle = detail.lifecycle] docked in
				if lifecycle.containerMetrics.isKeyboardDocked != docked {
					lifecycle.containerMetrics.updateKeyboardDocked(docked)
				}
			}
		))
		updateBackdrop(page, context: context)
		let isLightStandard = context.environment.colorScheme == .light && !page.immersive
		showsBlackTopSafeArea = isLightStandard && !wide
		column.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
		page.configureColumn(column)
		column.setHasTranslucentBackdrop(!backdrop.isHidden)
		column.setOnScrollSettled(onScrollSettled)
		pendingCompactInlineSync = false
		if !wide { removeWideComments() }
		updateDrawer(page, environment: context.environment)
		if wide { updateWideComments(detail, context: context) }
		composerScrim.update(composer: page.comments.detail.lifecycle.composer, isActive: page.dismissComposer)
		if page.playlist.queue != nil, playlist == nil {
			let overlay = VideoDetailPlaylistView(frame: .zero)
			view.insertSubview(overlay, belowSubview: composerScrim)
			playlist = overlay
		}
		if let playlist { page.playlist.apply(to: playlist, context: context) }
		viewport.report = page.report
		if page.report == nil { viewport.invalidate() }
		else { viewport.setNeedsLayout() }
		origin = page.origin
		width = page.stage.slotWidth
		height = page.stage.slotHeight
		if context.disablesAnimations || stage.view.window == nil {
			UIView.performWithoutAnimation { self.layoutStage() }
		} else {
			context.animate { self.layoutStage() }
		}
		stage.setInlineScrollCondensing(false)
		detail.lifecycle.pagingStage = stage
		stage.update(page.stage, context: context)
		updateTranslation(page)
		pageController.bind(page.comments, context: context)
	}

	// The scroll-dependent subset of `update`; nothing here diffs the page.
	func trackInlineGeometry(
		target: PlayerViewportTarget,
		slotWidth: CGFloat?,
		slotHeight: CGFloat,
		viewportSize: CGSize,
		radius: CGFloat,
		restoringInline: Bool,
		column layout: VideoDetailColumnController.Layout,
		drawerTop top: CGFloat
	) -> Bool {
		guard isViewLoaded else { return false }
		guard let syncedCompact = stage.trackInlineGeometry(
			target: target,
			viewportSize: viewportSize,
			radius: radius,
			restoringInline: restoringInline
		) else { return false }
		if syncedCompact { pendingCompactInlineSync = true }
		width = slotWidth
		height = slotHeight
		drawerTop = top
		UIView.performWithoutAnimation { self.layoutTrackedInlineStage() }
		column.applyGeometry(layout)
		return true
	}

	func track(_ configuration: VideoDetailStageConfiguration, column layout: VideoDetailColumnController.Layout,
			   drawerTop top: CGFloat, context: VideoStageUpdate) {
		guard isViewLoaded else { return }
		width = configuration.slotWidth
		height = configuration.slotHeight
		drawerTop = top
		UIView.performWithoutAnimation { self.layoutStage() }
		stage.trackGeometry(configuration, context: context)
		column.applyGeometry(layout)
	}

	private func updateBackdrop(_ page: VideoDetailStageState, context: VideoStageUpdate) {
		let env = context.environment
		let showBackdrop = env.appSurface == .cinematic && !page.immersive && page.backdropSource != nil
		backdrop.isHidden = !showBackdrop
		backdrop.showBackdrop(source: showBackdrop ? page.backdropSource : nil,
			style: .cinematic(safeTop: view.safeAreaInsets.top, playerHeight: page.backdropHeight),
			animateChanges: page.comments.active && !context.disablesAnimations,
			reduceTransparency: env.effectiveReduceTransparency,
			increasedContrast: env.effectiveColorSchemeContrast == .increased, reduceMotion: env.effectiveReduceMotion)
	}

	private func updateTranslation(_ page: VideoDetailStageState) {
		guard let configuration = page.stage.configuration,
			  let lease = page.comments.model.playerLease,
			  page.comments.detail.player.isCurrentOwner(lease) else {
			removeTranslation()
			return
		}
		let child: SystemTranslationHostController
		if let translation {
			child = translation
		} else {
			// Only the system translation task needs a SwiftUI environment.
			let next = SystemTranslationHostController()
			translation = next
			addChild(next)
			next.view.frame = .zero
			view.addSubview(next.view)
			next.didMove(toParent: self)
			child = next
		}
		child.update(configuration: configuration, immersive: page.immersive,
					 sceneID: page.comments.detail.playbackSceneID)
	}

	private func removeTranslation() {
		guard let translation else { return }
		translation.willMove(toParent: nil)
		translation.view.removeFromSuperview()
		translation.removeFromParent()
		self.translation = nil
	}

	private func updateWideComments(_ detail: VideoDetailView, context: VideoStageUpdate) {
		let panel: VideoWideCommentsController
		if let wideComments {
			panel = wideComments
		} else {
			panel = VideoWideCommentsController()
			wideComments = panel
			addChild(panel)
			panel.mount(in: view)
			panel.didMove(toParent: self)
		}
		panel.update(detail, animate: context.animate)
	}

	private func removeWideComments() {
		guard let wideComments else { return }
		wideComments.willMove(toParent: nil)
		wideComments.detach()
		wideComments.view.removeFromSuperview()
		wideComments.removeFromParent()
		self.wideComments = nil
	}

	private func updateDrawer(_ page: VideoDetailStageState, environment: AppServiceEnvironment) {
		guard let config = page.drawer else { removeDrawer(); return }
		drawerTop = page.drawerTop
		drawerArea.isHidden = page.immersive
		drawerArea.isUserInteractionEnabled = !page.immersive
		drawerArea.accessibilityElementsHidden = page.immersive
		let host: CommentDrawerViewController
		if let drawer {
			host = drawer
		} else {
			guard config.isPresented else { return }
			drawerArea.frame = CGRect(x: 0, y: drawerTop, width: view.bounds.width,
									  height: max(0, view.bounds.height - drawerTop))
			host = CommentDrawerViewController()
			drawer = host
			host.mountDrawer(in: self, container: drawerArea)
			drawerArea.layoutIfNeeded()
		}
		let detail = page.comments.detail
		let stack = page.drawerContent.map {
			CommentReplyStack(content: $0, reducesMotion: detail.motion.reducesGeometry,
				environment: CommentFeedContext().environment(environment, coordinator: detail.coordinator),
				parentLink: environment.contentLinkContext, defersLinks: environment.contentLinkDefersToParent,
				threadLinks: threadLinks, presentsThreadUndo: true)
		}
		host.update(config, stack: stack)
		if config.isPresented && !page.immersive {
			feedback.mount(on: host, notices: environment.appNoticeCenter ?? .shared,
						   links: detail.coordinator.contentLinks, context: threadLinks.capture(), bottomPadding: 64)
		} else { feedback.detach() }
	}

	private func removeDrawer() {
		guard let drawer else { return }
		self.drawer = nil
		threadLinks.invalidate()
		feedback.detach()
		drawer.unmountDrawer()
	}

	func detach() {
		stage.setInlineScrollCondensing(false)
		measurement.detach()
		removeTranslation()
		removeWideComments()
		backdrop.detach()
		composerScrim.update(composer: nil, isActive: false)
		playlist?.reset()
		removeDrawer()
		column.detach()
		viewport.report = nil
		viewport.invalidate()
		pageController.detachPage()
		stage.detach()
	}
}

final class VideoDetailStageController: UIViewController {
	fileprivate func update(_ stage: VideoDetailStageConfiguration, context: VideoStageUpdate) {
		updateNeighbours(session: stage.session, size: stage.stageSize, avatarURL: stage.avatarURL,
						 scale: context.environment.displayScale)
		updatePresentation(stage, context: context)
	}

	fileprivate func setInlineScrollCondensing(_ active: Bool) {
		probe.isInlineScrollCondensing = active
		viewport?.setInlineScrollCondensing(active)
	}

	fileprivate func trackInlineGeometry(
		target: PlayerViewportTarget,
		viewportSize: CGSize,
		radius: CGFloat,
		restoringInline: Bool
	) -> Bool? {
		guard isViewLoaded,
			  let viewport,
			  self.target === target,
			  target.controller === viewport,
			  placeholder.mode == .live,
			  viewportSize.width > 0,
			  viewportSize.height > 0 else { return nil }
		let collapsed = PlayerViewportController.Layout.isCollapsed(viewportSize)
		guard viewport.canTrackInlineGeometry(collapsed: collapsed, viewportHeight: viewportSize.height) else { return nil }
		probe.isInlineScrollCondensing = true
		probe.cornerRadius = radius
		let nextLayout = PlayerViewportController.Layout.resolve(
			immersive: false,
			portraitImmersive: false,
			aspect: viewportSize.width / viewportSize.height,
			dragOffset: 0,
			inlineRadius: radius,
			restoringInline: restoringInline
		)
		viewport.applyInlineGeometry(nextLayout)
		return viewport.needsCompactInlineSync(for: viewportSize.height)
	}

	fileprivate func trackGeometry(_ stage: VideoDetailStageConfiguration, context: VideoStageUpdate) {
		let disabled = context.disablesAnimations
		if self.target !== stage.target || placeholder.mode != stage.mode {
			update(target: stage.target, mode: stage.mode, navigation: stage.navigation,
				   radius: stage.radius, duration: 0)
		} else {
			probe.cornerRadius = stage.radius
		}
		if let configuration = stage.configuration, let viewport, stage.target.controller === viewport {
			if viewport.canApplyGeometryOnly(for: configuration) {
				viewport.applyGeometryOnly(configuration)
			} else {
				viewport.apply(configuration, environment: context.environment,
							   animated: false, disablesAnimations: disabled)
			}
		}
		if stage.session?.reducer.phase == .dragging { return }
		let offset = stage.session?.reducer.offset ?? 0
		let immersive = stage.paging != nil
		if !immersive { view.layer.removeAnimation(forKey: "bounds.origin") }
		UIView.performWithoutAnimation { self.positionPages(offset: offset, immersive: immersive) }
	}

	private func updatePresentation(_ stage: VideoDetailStageConfiguration, context: VideoStageUpdate) {
		let motion = stage.motion
		let duration = motion.reducesGeometry ? AppMotionPolicy.duration(
			for: .control, reduceMotion: motion.reduceMotion, prefersCrossFade: motion.prefersCrossFade
		) : 0.2
		let disabled = context.disablesAnimations
		update(target: stage.target, mode: stage.mode, navigation: stage.navigation,
			   radius: stage.radius, duration: disabled ? 0 : duration)
		if let configuration = stage.configuration, let viewport, stage.target.controller === viewport {
			viewport.apply(configuration, environment: context.environment,
						   animated: context.animated,
						   disablesAnimations: disabled)
		}

		// During a drag the gesture moves this stage directly. Avoid observing
		// every translation in the route and rebuilding its column and comments.
		if stage.session?.reducer.phase == .dragging { return }
		let offset = stage.session?.reducer.offset ?? 0
		let immersive = stage.paging != nil
		if !immersive { view.layer.removeAnimation(forKey: "bounds.origin") }
		UIView.performWithoutAnimation { self.positionPages(offset: offset, immersive: immersive) }
	}

	struct Neighbour {
		let offset: CGFloat
		let size: CGSize
		let budget: CGSize
		let url: String
		let metadata: PortraitPagerCoverView.Metadata
	}

	func updateNeighbours(session: PortraitImmersiveFeedSession?, size: CGSize,
						  avatarURL: @MainActor (VideoID) -> String, scale: CGFloat) {
		guard let session else { return updateNeighbours([], scale: scale) }
		let reducer = session.reducer
		let height = reducer.containerHeight > 0 ? reducer.containerHeight : size.height
		guard height.isFinite, height > 0 else { return updateNeighbours([], scale: scale) }
		let pages: [Neighbour] = [(reducer.previousIndex, -height), (reducer.nextIndex, height)].compactMap { index, offset in
			guard let index, let entry = session.entry(at: index) else { return nil }
			let preview = entry.target.preview
			let portrait = preview.aspectRatioHint.map { $0 < 0.95 } ?? preview.isPortraitHint ?? true
			return .init(offset: offset, size: size, budget: reducer.coverResolutionBudget,
						 url: preview.coverSource.url(preferring: portrait ? .mobileVariant : .desktop),
						 metadata: .init(title: preview.title, owner: preview.ownerName,
										 avatar: avatarURL(entry.target.videoID), showsDock: true))
		}
		updateNeighbours(pages, scale: scale)
	}

	private var covers: [Bool: PortraitPagerCoverView] = [:]

	func positionPages(offset: CGFloat, immersive: Bool) {
		view.clipsToBounds = immersive
		let origin = immersive && offset.isFinite ? -offset : 0
		guard view.bounds.origin.y != origin else { return }
		view.bounds.origin.y = origin
		probe.scheduleGeometryReport()
	}

	func updateNeighbours(_ pages: [Neighbour], scale: CGFloat) {
		// The stage already follows the drag and its animated return.
		for previous in [true, false] {
			guard let page = pages.first(where: { ($0.offset < 0) == previous }) else {
				let cover = covers.removeValue(forKey: previous)
				cover?.detach()
				cover?.removeFromSuperview()
				continue
			}
			let cover = covers[previous] ?? PortraitPagerCoverView(frame: .zero)
			if cover.superview == nil {
				covers[previous] = cover
				cover.accessibilityElementsHidden = true
				view.insertSubview(cover, at: 0)
			}
			cover.frame = CGRect(origin: CGPoint(x: 0, y: page.offset), size: page.size)
			cover.configure(url: page.url, pageSize: page.size, budget: page.budget,
							scale: scale, metadata: page.metadata)
		}
	}

	private final class StageView: UIView {
		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			let hit = super.hitTest(point, with: event)
			return hit === self ? nil : hit
		}
	}

	private let probe = InlineSlotProbeView(cornerRadius: 0)
	private let inlineNavigation = PlayerDetailNavigationView(frame: .zero)
	private let placeholder = VideoDetailSurfaceView(frame: .zero)
	private var viewport: PlayerViewportController?
	private weak var target: PlayerViewportTarget?

	override func loadView() { view = StageView() }

	override func viewDidLoad() {
		super.viewDidLoad()
		for layer in [probe, placeholder] as [UIView] {
			layer.frame = view.bounds
			layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.addSubview(layer)
		}
		probe.isUserInteractionEnabled = false
		inlineNavigation.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(inlineNavigation)
		NSLayoutConstraint.activate([
			inlineNavigation.topAnchor.constraint(equalTo: view.topAnchor),
			inlineNavigation.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			inlineNavigation.trailingAnchor.constraint(equalTo: view.trailingAnchor)
		])
	}

	func update(target: PlayerViewportTarget, mode: VideoDetailSurfaceView.Mode,
				navigation: PlayerDetailInlineNavigationOverlay?,
				radius: CGFloat, duration: TimeInterval) {
		loadViewIfNeeded()
		probe.cornerRadius = radius
		probe.scheduleGeometryReport()
		if let navigation, mode == .live || mode == .hosted {
			inlineNavigation.bind(navigation)
		} else {
			inlineNavigation.detach()
		}
		let interactive = mode == .live || (mode == .hosted && navigation?.isActiveRoute == true)
		view.isUserInteractionEnabled = interactive
		view.accessibilityElementsHidden = !interactive
		if self.target !== target || mode != .live { removeViewport() }
		if mode == .live, viewport == nil {
			let child = PlayerViewportController()
			addChild(child)
			child.view.frame = CGRect(origin: .zero, size: view.bounds.size)
			child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.insertSubview(child.view, belowSubview: placeholder)
			child.didMove(toParent: self)
			viewport = child
			self.target = target
			target.controller = child
		}
		placeholder.apply(mode, radius: radius, duration: duration)
	}

	private func removeViewport() {
		guard let viewport else { return }
		viewport.willMove(toParent: nil)
		if target?.controller === viewport { target?.controller = nil }
		viewport.viewIfLoaded?.removeFromSuperview()
		viewport.removeFromParent()
		self.viewport = nil
		target = nil
	}

	func detach() {
		updateNeighbours([], scale: 1)
		inlineNavigation.detach()
		removeViewport()
		probe.removeFromSuperview()
		placeholder.reset()
	}
}

final class VideoDetailSurfaceView: UIView {
	enum Mode: Equatable {
		case live, hosted, cover(String?), still(UIImage)

		private var fadeState: Int {
			switch self {
			case .live, .hosted: 0
			case .cover: 1
			case .still: 2
			}
		}

		func fades(to next: Mode) -> Bool { fadeState != next.fadeState }
	}

	private let artwork = UIView()
	private let cover = UIKitCoverBoxView(frame: .zero)
	private let still = PlayerStageArtworkView(frame: .zero)
	private(set) var mode: Mode?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		layer.cornerCurve = .continuous
		clipsToBounds = true
		artwork.backgroundColor = .black
		addSubview(artwork)
		cover.configureStyle(cornerRadius: 0, scrim: .none, showsBorder: false)
		cover.backgroundColor = .black
		cover.imageView.backgroundColor = .black
		artwork.addSubview(cover)
		artwork.addSubview(still)
	}

	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		artwork.frame = bounds
		cover.frame = artwork.bounds
		still.frame = artwork.bounds
		updateCover()
	}

	private func updateCover() {
		guard case .cover(let url?) = mode, !url.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
		cover.setCover(request: UIKitCoverPipeline.request(urlString: url, drawnBox: bounds.size,
			displayMode: .entire, scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)))
	}

	func apply(_ next: Mode, radius: CGFloat, duration: TimeInterval) {
		layer.cornerRadius = radius
		let canFade = window != nil && duration > 0 && UIView.areAnimationsEnabled
		if !canFade || mode != next { layer.removeAnimation(forKey: "surface") }
		guard mode != next else { return }
		if let mode, mode.fades(to: next), canFade {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = duration
			fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
			layer.add(fade, forKey: "surface")
		}
		mode = next
		artwork.alpha = next == .live ? 0 : 1
		cover.isHidden = true
		still.isHidden = true
		cover.resetCover()
		still.detach()
		switch next {
		case .live, .hosted: break
		case .still(let image):
			still.isHidden = false
			still.showStill(image, blackGround: true)
		case .cover(let url):
			cover.isHidden = url?.isEmpty != false
			updateCover()
		}
	}

	func reset() {
		layer.removeAnimation(forKey: "surface")
		mode = nil
		artwork.alpha = 0
		cover.resetCover()
		still.detach()
	}
}


@MainActor
private struct VideoDetailStageState {
	let playlist: VideoPlaylistConfiguration
	let dismissComposer: Bool
	let configureColumn: @MainActor (VideoDetailColumnController) -> Void
	let drawer: CommentDrawerConfiguration?
	let drawerContent: CommentReplyContent?
	let drawerTop: CGFloat
	let immersive: Bool
	let stage: VideoDetailStageConfiguration
	let origin: CGPoint
	let report: ((CGSize) -> Void)?
	let comments: VideoDetailPageState
	let backdropHeight: CGFloat
	let backdropSource: PlayerAmbientSource?

	init(_ detail: VideoDetailView, cornerRadius: CGFloat) {
		comments = VideoDetailPageState(detail)
		playlist = detail.playlistConfiguration
		dismissComposer = detail.showsWideChrome && detail.stagePresentation == .stage
			&& detail.lifecycle.showThread == nil && detail.lifecycle.composer.isExpanded
		let player = detail.player
		let isImmersiveStage = detail.rendersFullBleedImmersiveStage
		immersive = isImmersiveStage
		backdropHeight = detail.expandedInlineVideoHeight
		let coveredByFullscreen = player.matchesScene(detail.playbackSceneID) && player.isFullscreenPresentationActive
		let artwork = CinematicBackdrop(coverURL: detail.placeholderCoverURL, player: player,
			ownerLease: detail.viewModel.playerLease, isRouteActive: comments.active && !coveredByFullscreen)
		backdropSource = (isImmersiveStage || coveredByFullscreen || detail.environment.appSurface != .cinematic)
			? nil : artwork.sourceForDisplay
		configureColumn = detail.columnUpdate(immersive: isImmersiveStage)
		let compact = detail.isWideLayout ? nil : detail.compactCommentsOverlayConfiguration
		drawer = compact?.drawer(
			reducesMotion: detail.motion.reducesGeometry,
			interfaceStyle: detail.environment.colorScheme == .dark ? .dark : .light
		)
		drawerTop = (compact?.topInset ?? 0) + detail.lifecycle.canvas.top
		drawerContent = compact?.presentation.isPresented == true ? compact?.destination() : nil
		stage = detail.stageConfiguration(immersive: isImmersiveStage, cornerRadius: cornerRadius)
		let suspended = detail.isWideLayout || detail.isKeyboardDocked || player.fullscreenDanmakuComposerPresented ||
			(DeviceCapability.supportsOrientationLock && player.isFullscreenPresentationActive)
		origin = CGPoint(
			x: detail.showsWideChrome ? detail.stageGeometry.playerOriginX
				: (!detail.isWideLayout && !isImmersiveStage ? detail.compactCoverPlayerInsets.left : 0),
			y: detail.showsWideChrome ? DetailStageLayout.topMargin(for: detail.stagePresentation)
				: (!detail.isWideLayout && !isImmersiveStage ? detail.lifecycle.canvas.top : 0)
		)
		if suspended { report = nil }
		else { report = { size in detail.updateImmersiveViewportSize(size) } }
	}
}

@MainActor
private struct VideoDetailPageState {
	let model: VideoDetailViewModel
	let presentation: CommentZoomPresentation
	let wide: Bool
	let wideMounted: Bool
	let threadPresented: Bool
	let immersive: Bool
	let target: Int?
	let panelWidth: CGFloat?
	let pagerInset: CGFloat
	let motion: AppMotionPreferences
	let active: Bool
	let routeIsActive: @MainActor () -> Bool
	let activate: @MainActor () async -> Void
	let sceneActive: Bool
	let detail: VideoDetailView
	let videoID: VideoID

	init(_ detail: VideoDetailView) {
		self.detail = detail
		model = detail.viewModel
		presentation = detail.lifecycle.commentPresentation
		wide = detail.isWideLayout
		wideMounted = detail.showsWideChrome
		threadPresented = detail.lifecycle.showThread != nil
		immersive = detail.showsInRoutePortraitImmersive
		target = detail.lifecycle.commentTargetRpid
		panelWidth = wideMounted ? detail.stageGeometry.panelWidth : nil
		pagerInset = detail.pagerBottomInset
		motion = detail.motion
		active = detail.isActiveVideoRoute
		routeIsActive = { detail.isActiveVideoRoute }
		activate = { await detail.activateIfNeeded(settlesNavigationAdmission: true) }
		sceneActive = detail.isSceneActive
		videoID = detail.videoID
	}
}

final class VideoDetailErrorController: UIViewController {
	private let toastOverlay = VideoDetailToastOverlay(frame: .zero)

	override func loadView() { view = toastOverlay }

	let highlight = CommentHighlight()
	private var revision: UInt64 = 0
	private var observedPage: VideoDetailPageState?

	fileprivate func bind(_ page: VideoDetailPageState, context: VideoStageUpdate) {
		let detail = page.detail
		if page.active {
			detail.lifecycle.partsPage.update(host: self, environment: context.environment,
											  summaryEnabled: detail.aiVideoSummaryEnabled)
		} else {
			detail.lifecycle.partsPage.detach(from: self)
		}
		let activityChanged = observedPage?.active != page.active
		observePage(page, animated: !context.disablesAnimations)
		bindPlayback()
		bindRoute(active: page.active, activate: page.activate)
		// A pending comment can predate activation without changing immersive state.
		bindDetail(rearm: activityChanged)
	}
	private var observedCid: Int?
	struct PlaybackState: Equatable {
		var url: URL?
		var rendered = false
		var fullscreen = false
		var aid: Int?
		var cid: Int?
		var detailCid: Int?
		var queue: PlaybackQueueContext?
		var failure: PlayerViewModel.FullscreenDanmakuFailure?
		var related: [String] = []
		var sceneActive = false
		var videoID: VideoID?
		var source: VideoDetailViewModel.CommentSource?

		func needsLiveSync(from old: Self) -> Bool {
			(old.fullscreen && !fullscreen) || (!old.sceneActive && sceneActive)
				|| aid != old.aid || cid != old.cid
		}
	}

	private weak var playbackModel: VideoDetailViewModel?
	private var playbackState: PlaybackState?
	private var playbackRevision: UInt64 = 0
	private var detailState: VideoDetailView.ImmersiveState?
	private var trackedDetail: VideoDetailView.ImmersiveState?
	private weak var detailModel: VideoDetailViewModel?
	private var detailRevision: UInt64 = 0
	private var commentSequence: UInt64?
	private(set) var navigationTask: Task<Void, Never>?

	private func cancelNavigation() {
		navigationTask?.cancel()
		navigationTask = nil
		commentSequence = nil
	}

	func updateNavigation(sequence: UInt64?, active: Bool, perform: @escaping @MainActor () async -> Void) {
		guard active else {
			cancelNavigation()
			return
		}
		// Consuming the request clears it before the comment lookup finishes.
		guard let sequence, sequence != commentSequence else { return }
		commentSequence = sequence
		navigationTask?.cancel()
		navigationTask = Task {
			guard !Task.isCancelled else { return }
			await perform()
		}
	}

	fileprivate func bindDetail(rearm: Bool = false) {
		guard !hidden, let page = observedPage else { return }
		page.detail.cacheCompactHeight()
		if !rearm, detailModel === page.model, trackedDetail == page.detail.immersiveState { return }
		detailModel = page.model
		detailRevision &+= 1
		let token = detailRevision
		let (next, sequence) = withObservationTracking {
			(page.detail.immersiveState, page.detail.coordinator.pendingCommentNavigation?.sequence)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.detailRevision == token else { return }
				self.bindDetail(rearm: true)
			}
		}
		trackedDetail = next
		updateNavigation(sequence: sequence, active: page.routeIsActive(),
						 perform: page.detail.handlePendingCommentNavigationIfNeeded)
		guard next != detailState else { return }
		Task { @MainActor [weak self] in
			guard let self, self.detailRevision == token, let current = self.observedPage else { return }
			let previous = self.detailState
			self.detailState = next
			guard current.routeIsActive() else { return }
			self.applyImmersiveChanges(current.detail, from: previous, to: next)
		}
	}

	fileprivate func bindPlayback(rearm: Bool = false) {
		guard !hidden, let page = observedPage else { return }
		if playbackModel !== page.model {
			playbackState = nil
			playbackModel = page.model
		} else if !rearm, let last = playbackState, last.sceneActive == page.sceneActive,
				  last.videoID == page.videoID { return }
		observePlayback()
	}

	private func observePlayback() {
		guard !hidden, let page = observedPage else { return }
		playbackRevision &+= 1
		let token = playbackRevision
		let player = PlayerViewModel.shared
		let next = withObservationTracking {
			PlaybackState(url: player.currentURL, rendered: player.hasRenderedFirstFrame,
						  fullscreen: player.isFullscreen, aid: player.currentAid, cid: player.currentCid,
						  detailCid: page.model.currentCid, queue: player.playbackQueue,
						  failure: player.fullscreenVODDanmakuSendFailure,
						  related: page.model.relatedVideos.map(\.bvid),
						  sceneActive: page.sceneActive, videoID: page.videoID, source: page.model.currentCommentSource)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.playbackRevision == token else { return }
				self.observePlayback()
			}
		}
		guard let old = playbackState else { playbackState = next; return }
		guard old != next else { return }
		// Keep the last delivered state until the current page update has finished.
		Task { @MainActor [weak self] in
			guard let self, self.playbackRevision == token, let current = self.observedPage else { return }
			guard current.model === self.playbackModel, current.detail.lifecycle.viewModel === current.model,
				  current.detail.videoID == next.videoID, current.model.currentCommentSource == next.source else { return }
			self.playbackState = next
			self.handlePlaybackChanges(current.detail, old, next)
		}
	}
	private var hidden = false
	private var requestedRoute: Bool?
	private var appliedRoute: Bool?
	private(set) var activationTask: Task<Void, Never>?
	private(set) var transitionTask: Task<Void, Never>?

	func updateRoute(active: Bool, changed: @escaping @MainActor (Bool, Bool) -> Void,
					 activate: @escaping @MainActor () async -> Void,
					 settle: @escaping @MainActor () async -> Void) {
		guard !hidden, requestedRoute != active else { return }
		cancelRouteTasks()
		requestedRoute = active
		// Defer state writes beyond the page update. Only applied edges count as departures.
		activationTask = Task { [weak self] in
			guard !Task.isCancelled, let self else { return }
			if let page = self.observedPage, page.routeIsActive() != active {
				self.requestedRoute = nil
				self.bindRoute(active: page.routeIsActive(), activate: page.activate)
				return
			}
			let previous = self.appliedRoute
			self.appliedRoute = active
			if previous != active {
				changed(previous ?? active, active)
			}
			guard active, !Task.isCancelled else { return }
			let page = self.observedPage
			self.transitionTask = Task {
				guard !Task.isCancelled else { return }
				await settle()
			}
			await (page?.activate ?? activate)()
		}
	}

	private func cancelRouteTasks() {
		activationTask?.cancel()
		transitionTask?.cancel()
		activationTask = nil
		transitionTask = nil
		requestedRoute = nil
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if let scene = view.window?.windowScene { owningScene = scene }
		guard hidden else { return }
		if let transition = transitionCoordinator, transition.isInteractive,
		   transition.animate(alongsideTransition: nil, completion: { [weak self] context in
			   guard !context.isCancelled, let self, self.viewIfLoaded?.window != nil else { return }
			   self.resumeVisibleDetail()
		   }) { return }
		resumeVisibleDetail()
	}

	private func resumeVisibleDetail() {
		guard hidden else { return }
		hidden = false
		deferredRelease = false
		bindPlayback(rearm: true)
		bindDetail()
		if let page = observedPage {
			observePage(page, animated: false)
			bindRoute(active: page.routeIsActive(), activate: page.activate)
			if page.model.commentFeedback.failure == nil {
				Self.recoverComments(model: page.model, requestedVideoID: page.videoID)
			}
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		leavePage()
	}

	private var deferredRelease = false

	private func leavePage() {
		guard !hidden else { return }
		hidden = true
		revision &+= 1
		highlight.cancel()
		toastOverlay.reset()
		retire()
		finishDrag()
		if let lifecycle = observedPage?.detail.lifecycle,
		   case .settling(let settlement) = lifecycle.immersiveFeedSession.reducer.phase {
			lifecycle.immersiveFeedSession.reducer.abandonSettlement(token: settlement.token)
			lifecycle.immersiveDragOffsetBox.y = 0
		}
		detailRevision &+= 1
		detailState = nil
		trackedDetail = nil
		detailModel = nil
		cancelNavigation()
		playbackRevision &+= 1
		cancelRouteTasks()
		if let page = observedPage {
			if appliedRoute == true && !page.routeIsActive() {
				handleRouteActivationChange(page.detail, oldActive: true, active: false)
			}
			handleRootDisappear(page.detail)
		}
		appliedRoute = nil
	}

	static func rootMessage(_ toast: ToastMessage?, panelOwnsToast: Bool,
							compactPresented: Bool) -> ToastMessage? {
		guard !panelOwnsToast, !compactPresented, toast?.style != .error else { return nil }
		return toast
	}

	fileprivate func bindRoute(active: Bool, activate: @escaping @MainActor () async -> Void) {
		updateRoute(active: active, changed: { [weak self] old, next in
			guard let self, let page = self.observedPage else { return }
			self.handleRouteActivationChange(page.detail, oldActive: old, active: next)
		}, activate: activate, settle: { [weak self] in
			guard let page = self?.observedPage, page.routeIsActive(),
				  !page.detail.lifecycle.isRouteTransitionSettled else { return }
			if !page.detail.motion.reducesGeometry {
				try? await Task.sleep(for: .milliseconds(280))
			}
			guard !Task.isCancelled, let current = self?.observedPage,
				  current.detail.lifecycle.screenOwner == page.detail.lifecycle.screenOwner, current.routeIsActive() else { return }
			current.detail.lifecycle.isRouteTransitionSettled = true
		})
	}

	private func applyImmersiveChanges(_ detail: VideoDetailView, from old: VideoDetailView.ImmersiveState?, to next: VideoDetailView.ImmersiveState) {
		guard let old else {
			if next.portrait != nil { detail.syncPortraitFullscreenContext() }
			return
		}
		let modeChanged = old.immersive != next.immersive
		let leaseChanged = old.lease != next.lease
		if modeChanged || leaseChanged { detail.syncInlinePortraitImmersiveBinding() }
		if modeChanged || leaseChanged || (next.portrait != nil && old.portrait != next.portrait) {
			detail.syncPortraitFullscreenContext()
		}
		if modeChanged {
			if next.immersive {
				detail.syncImmersiveFeedSessionForEntry()
				detail.triggerImmersiveRefillIfNeeded(forceSmallPool: true)
			} else {
				detail.lifecycle.immersiveDragOffsetBox.y = 0
			}
		}
		if old.aspect != next.aspect { detail.syncInlineScrollOffsetAfterAspectChange() }
		if modeChanged || leaseChanged || old.index != next.index { detail.syncImmersiveEpisodeNavigationCallbacks() }
		if leaseChanged || old.aspect != next.aspect { detail.applyModeDPortraitFullscreenIfNeeded() }
	}

	private func handlePlaybackChanges(_ detail: VideoDetailView, _ old: PlaybackState, _ next: PlaybackState) {
		if old.source != next.source {
			let source = next.source
			detail.lifecycle.composer.collapseImmediatelyIfSourceCleared(source)
			if let showThread = detail.lifecycle.showThread,
			   showThread.type != 1
				|| showThread.oid != source?.aid
				|| detail.lifecycle.composer.replyCommentSource != source {
				detail.lifecycle.commentPresentation.cancelPendingAction()
				detail.lifecycle.replyPresentation.cancelPendingAction()
				detail.lifecycle.replyPresentation.isPresented = false
				detail.lifecycle.showThread = nil
				detail.lifecycle.composer.replyCommentSource = nil
				detail.lifecycle.replyPresentation.anchors.sourceProvider = nil
			}
		}
		if old.videoID != next.videoID {
			detail.lifecycle.userCollapsedImmersiveVideoID = nil
			detail.lifecycle.isDescriptionExpanded = false
			detail.lifecycle.composer.cancelSend()
			detail.lifecycle.composer.collapse()
			detail.lifecycle.composer.clearDraft(in: detail.lifecycle.viewModel)
		}
		let changedPart = old.detailCid != nil && next.detailCid != nil && old.detailCid != next.detailCid
		if detail.isActiveVideoRoute {
			if old.related != next.related {
				detail.ensureImmersiveFeedSessionInitialized()
				detail.lifecycle.immersiveFeedSession.ingestRelatedVideos(detail.lifecycle.viewModel.relatedVideos)
				detail.prewarmAdjacentImmersiveCovers()
			}
			if next.needsLiveSync(from: old) { detail.syncVideoDetailWithLivePlayerIfNeeded() }
			if old.fullscreen != next.fullscreen || old.related != next.related {
				detail.syncImmersiveEpisodeNavigationCallbacks()
			}
		}
		if old.queue != next.queue { handlePlaybackQueueChange(detail) }
		if changedPart {
			detail.syncPortraitFullscreenContext()
			detail.syncImmersiveEpisodeNavigationCallbacks()
		}
		if changedPart || (detail.isActiveVideoRoute && (old.url != next.url || old.rendered != next.rendered)) {
			detail.applyModeDPortraitFullscreenIfNeeded()
		}
		if old.failure != next.failure, !detail.player.isFullscreen,
		   let message = detail.player.takeFullscreenDanmakuFailure(ownerLease: detail.lifecycle.viewModel.playerLease) {
			detail.lifecycle.viewModel.showToast(message, style: .error)
		}
	}

	private func handleRouteActivationChange(_ detail: VideoDetailView, oldActive: Bool, active: Bool) {
		if active {
			detail.lifecycle.frozenDepartureImmersiveActive = nil
			if detail.lifecycle.lastActivePlayerVideoHeight != nil { detail.lifecycle.lastActivePlayerVideoHeight = nil }
			if detail.lifecycle.lastActiveExpandedVideoHeight != nil { detail.lifecycle.lastActiveExpandedVideoHeight = nil }
			_ = detail.claimPlayerLeaseIfNeeded()
			detail.ensureImmersiveFeedSessionInitialized()
			detail.installPlaylistSelectionHandlerIfNeeded()
			detail.syncInlinePortraitImmersiveBinding()
			detail.syncPortraitFullscreenContext()
			detail.syncImmersiveEpisodeNavigationCallbacks()
			detail.applyModeDPortraitFullscreenIfNeeded()
			if detail.showsInRoutePortraitImmersive {
				detail.triggerImmersiveRefillIfNeeded(forceSmallPool: true)
			}
		} else {
			if oldActive {
				detail.lifecycle.viewModel.cacheCompletedScreenData()
			}
			if oldActive, !detail.isWideLayout {
				detail.lifecycle.frozenDepartureImmersiveActive = detail.lifecycle.isPortraitImmersiveStageActive
				detail.lifecycle.lastActivePlayerVideoHeight = detail.lifecycle.pageOffsetStore.lastActivePlayerVideoHeight
					?? detail.computedPlayerVideoHeight
				detail.lifecycle.lastActiveExpandedVideoHeight = detail.lifecycle.pageOffsetStore.lastActiveExpandedVideoHeight
					?? detail.computedExpandedInlineVideoHeight
			}
			detail.lifecycle.downloadRequestSerial &+= 1
			detail.lifecycle.batchDownload = nil
			detail.clearImmersiveEpisodeNavigationCallbacksIfOwned()
			detail.clearPlaylistSelectionHandlerIfOwned()
			detail.clearInlinePortraitImmersiveBindingIfOwned()
			detail.clearPortraitFullscreenContextIfOwned()
			if oldActive {
				detail.lifecycle.depart()
			}
			detail.coordinator.cancelVideoNavigation(detail.routeVideoID)
		}
	}

	private func handlePlaybackQueueChange(_ detail: VideoDetailView) {
		if detail.hasOwnedVideoDetailQueue {
			detail.installPlaylistSelectionHandlerIfNeeded()
		}
		if detail.player.activeDrawerQueue == nil && detail.player.activePlaylistQueue == nil {
			detail.lifecycle.partsPage.dismissPlaylist()
		}
		guard detail.isActiveVideoRoute else { return }
		detail.lifecycle.immersiveFeedSession.syncPlaybackQueue(detail.player.activePlaylistQueue)
		detail.syncImmersiveViewportReducerMetrics()
		detail.prewarmAdjacentImmersiveCovers()
		detail.syncImmersiveEpisodeNavigationCallbacks()
	}

	private func handleRootDisappear(_ detail: VideoDetailView) {
		detail.lifecycle.downloadRequestSerial &+= 1
		detail.clearImmersiveEpisodeNavigationCallbacksIfOwned()
		detail.clearPlaylistSelectionHandlerIfOwned()
		detail.lifecycle.batchDownload = nil
		detail.lifecycle.partsPage.dismissPlaylist()
		detail.lifecycle.partsPage.dismissVideoActions()
		let liveScene = view.window?.windowScene ?? owningScene
		let sceneActive = liveScene.map { $0.activationState == .foregroundActive } ?? detail.isSceneActive
		// During an interactive pop UIKit can hide this child before didShow commits
		// the route. Keep its lease until detachPage so the mini player can claim it.
		// A cancelled pop or temporary cover clears deferredRelease on reappearance.
		guard sceneActive, !detail.isActiveVideoRoute else {
			deferredRelease = true
			return
		}
		detail.coordinator.cancelVideoNavigation(detail.routeVideoID)
		releasePagePlayback(detail)
	}

	private func releasePagePlayback(_ detail: VideoDetailView) {
		detail.clearInlinePortraitImmersiveBindingIfOwned()
		detail.clearPortraitFullscreenContextIfOwned()
		detail.lifecycle.viewModel.releasePlayback()
	}

	private weak var owningScene: UIWindowScene?
	private weak var pagingSink: PlayerVerticalPagingCoordinator?
	private var dragLease: PlayerOwnerLease?

	private var pagingDetail: VideoDetailView? {
		guard !hidden, let page = observedPage, isCurrent(page, cid: observedCid),
			  page.detail.immersivePagingNeighboursReachable,
			  let lease = page.model.playerLease, PlayerViewModel.shared.isCurrentOwner(lease) else { return nil }
		return page.detail
	}

	private func bindPaging(_ sink: PlayerVerticalPagingCoordinator) {
		guard pagingSink !== sink else { return }
		pagingSink = sink
		sink.install(.init(
			canPagePrevious: { [weak self] in
				self?.pagingDetail?.lifecycle.immersiveFeedSession.reducer.previousIndex != nil
			},
			begin: { [weak self] in
				guard let self, let detail = pagingDetail, detail.beginImmersivePagingDrag() else { return false }
				dragLease = detail.lifecycle.viewModel.playerLease
				return true
			},
			change: { [weak self] translation in
				guard let self, let lease = dragLease, let detail = pagingDetail,
					  detail.lifecycle.viewModel.playerLease == lease else { return }
				detail.updateImmersivePagingDrag(translation)
			},
			end: { [weak self] translation, predicted in
				self?.finishDrag(translation: translation, predicted: predicted)
			},
			cancel: { [weak self] in self?.finishDrag() }
		))
	}

	private func finishDrag(translation: CGFloat? = nil, predicted: CGFloat = 0) {
		guard let lease = dragLease else { return }
		dragLease = nil
		guard let detail = observedPage?.detail, detail.lifecycle.viewModel.playerLease == lease else { return }
		if let translation, pagingDetail != nil {
			detail.endImmersivePagingDrag(translation, predicted)
		} else {
			detail.cancelImmersivePagingDrag()
		}
	}

	fileprivate func isCurrent(_ page: VideoDetailPageState, cid: Int?) -> Bool {
		page.routeIsActive() && page.detail.lifecycle.viewModel === page.model
			&& page.detail.videoID == page.videoID && page.model.currentCid == cid
	}

	fileprivate func observePage(_ page: VideoDetailPageState, animated: Bool = true) {
		observedPage = page
		guard !hidden else { return }
		bindPaging(page.detail.lifecycle.immersivePagingCoordinator)
		revision &+= 1
		let token = revision
		let (toast, presented, cid, panelOwnsToast) = withObservationTracking {
			(page.model.toast, page.presentation.isPresented, page.model.currentCid,
			 page.wideMounted && !page.threadPresented && page.detail.stagePresentation == .stage)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.revision == token, let page = self.observedPage else { return }
				self.observePage(page)
			}
		}
		observedCid = cid
		update(model: page.model, toast: toast, active: page.active) { [weak self] in
			self?.isCurrent(page, cid: cid) == true
		}
		let visible = page.active && (page.wide ? page.wideMounted : presented)
		highlight.update(visible ? page.target : nil, wide: page.wide, reveal: { [weak self] target in
			guard let detail = self?.observedPage?.detail else { return }
			if target != nil && detail.isWideLayout {
				detail.setStagePresentation(.stage)
			}
			detail.lifecycle.highlightedCommentRpid = target
		}, expire: { [weak self] target in
			guard let detail = self?.observedPage?.detail, detail.lifecycle.commentTargetRpid == target else { return }
			detail.lifecycle.highlightedCommentRpid = nil
			detail.lifecycle.commentTargetRpid = nil
		})
		let message = Self.rootMessage(page.active ? toast : nil, panelOwnsToast: panelOwnsToast,
									   compactPresented: !page.wide && !page.immersive && presented)
		toastOverlay.update(message, panelWidth: page.panelWidth,
							immersiveInset: page.immersive ? page.pagerInset : nil,
							motion: page.motion, animated: animated)
	}

	func detachPage() {
		observedPage?.detail.lifecycle.partsPage.detach(from: self)
		leavePage()
		if deferredRelease, let detail = observedPage?.detail {
			deferredRelease = false
			detail.coordinator.cancelVideoNavigation(detail.routeVideoID)
			releasePagePlayback(detail)
		}
		observedPage?.detail.lifecycle.pagingStage = nil
		playbackState = nil
		playbackModel = nil
		revision &+= 1
		observedPage = nil
		observedCid = nil
	}

	private weak var alert: UIAlertController?
	private var current: (@MainActor () -> Bool)?
	private var lastID: UUID?
	private(set) var pending: Task<Void, Never>?

	func update(model: VideoDetailViewModel, toast: ToastMessage?, active: Bool,
				isCurrent: @escaping @MainActor () -> Bool) {
		if !active || current?() == false { retire() }
		guard let toast, toast.style == .error else {
			pending?.cancel()
			pending = nil
			return
		}
		guard lastID != toast.id else { return }
		lastID = toast.id
		guard active else { return }
		current = isCurrent
		pending?.cancel()
		pending = Task { [weak self, weak model] in
			// Wait out a competing sheet without consuming a newer toast.
			for _ in 0..<24 {
				guard !Task.isCancelled, let self, let model, isCurrent(), model.toast?.id == toast.id else { return }
				if self.viewIfLoaded?.window != nil, self.presentedViewController == nil,
				   self.alert?.presentingViewController == nil, self.transitionCoordinator == nil {
					let alert = UIAlertController(title: String(localized: "Operation Failed"),
												  message: toast.text, preferredStyle: .alert)
					alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
					self.present(alert, animated: true)
					if alert.presentingViewController != nil {
						self.alert = alert
						if isCurrent(), model.toast?.id == toast.id { model.toast = nil }
					}
					return
				}
				try? await Task.sleep(for: .milliseconds(150))
			}
		}
	}

	func retire() {
		pending?.cancel()
		pending = nil
		current = nil
		alert?.dismiss(animated: false)
		alert = nil
	}
}

enum DetailDepartureHeightFreezePolicy {
	static func resolvedHeight(
		isWideLayout: Bool,
		wideHeight: CGFloat,
		isActiveRoute: Bool,
		frozenStateHeight: CGFloat?,
		cachedActiveHeight: CGFloat?,
		computedHeight: CGFloat
	) -> CGFloat {
		if isWideLayout { return wideHeight }
		if !isActiveRoute, let frozen = frozenStateHeight ?? cachedActiveHeight {
			return frozen
		}
		return computedHeight
	}

	static func allowsInlineHeightAnimation(
		isActiveRoute: Bool,
		isWideLayout: Bool,
		isFullscreenPresentationActive: Bool,
		isFullscreen: Bool
	) -> Bool {
		isActiveRoute
			&& !isWideLayout
			&& !isFullscreenPresentationActive
			&& !isFullscreen
	}

	static func shouldDeferRelatedGrid(
		isCompact: Bool,
		hasVideos: Bool,
		isTransitionSettled: Bool
	) -> Bool {
		hasVideos && isCompact && !isTransitionSettled
	}
}

@MainActor
private final class VideoDetailBatchPresenter: NSObject, UIAdaptivePresentationControllerDelegate {
	let id: UUID
	private let session = BatchDownloadSession()
	private var revision = 0
	private var detail: VideoDetailView?

	init(id: UUID) { self.id = id }

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard presentationController.presentedViewController === session.navigation else { return }
		finish()
	}

	func finish(animated: Bool = false) {
		revision &+= 1
		let lifecycle = detail?.lifecycle
		detail = nil
		let nav = session.navigation
		nav.presentationController?.delegate = nil
		session.tearDown()
		if let presenter = nav.presentingViewController, presenter.presentedViewController === nav,
		   !nav.isBeingDismissed {
			presenter.dismiss(animated: animated)
		}
		if let lifecycle, lifecycle.batchDownload?.presentation.id == id {
			lifecycle.batchDownload = nil
		}
	}

	func bind(detail: VideoDetailView, request: VideoDetailView.BatchRequest) {
		guard !session.finished, request.presentation.id == id else { return }
		self.detail = detail
		observeDownload()
	}

	// Keep progress observation scoped to the sheet.
	private func observeDownload() {
		guard let detail, let request = detail.lifecycle.batchDownload,
			  request.presentation.id == id, !session.finished else { return }
		revision &+= 1
		let token = revision
		withObservationTracking {
			update(detail: detail, request: request)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.revision == token else { return }
				self.observeDownload()
			}
		}
	}

	private func update(detail: VideoDetailView, request: VideoDetailView.BatchRequest) {
		let valid = detail.actionIsCurrent(for: request.aid)
		let current = {
			valid() && detail.lifecycle.batchDownload?.presentation.id == request.presentation.id &&
				detail.lifecycle.partsPage.actionRevision == request.actionRevision &&
				detail.lifecycle.downloadRequestSerial == request.serial &&
				(detail.lifecycle.viewModel.currentCid ?? detail.lifecycle.viewModel.videoInfo?.cid) == request.cid &&
				request.account == AccountManager.shared.identityRevision &&
				request.generation == AuthManager.shared.sessionGeneration
		}
		guard current(), let host = detail.lifecycle.partsPage.host, let window = host.viewIfLoaded?.window else {
			finish()
			return
		}
		let nav = session.navigation
		guard !nav.isBeingDismissed else { return }
		nav.overrideUserInterfaceStyle = detail.lifecycle.partsPage.style
		let ids = Set(request.presentation.items.map(\.id))
		let catalog = DownloadCatalog.shared(for: detail.environment.modelContext)
		let inputs = BatchDownloadSession.Inputs(
			snapshots: catalog.items.compactMap { ids.contains($0.id) ? $0.fileSnapshot : nil },
			active: DownloadManager.shared.active.map { ($0.id, $0.fraction) },
			identity: AccountManager.shared.identityRevision
		)
		session.update(request.presentation, inputs: inputs, isCurrent: current, onEnqueued: { count in
			guard current() else { return }
			detail.lifecycle.viewModel.showToast(String(format: String(localized: "Added %lld downloads"), count),
									   style: .progress)
		}, onCancel: { [weak self] in self?.finish(animated: true) })
		guard nav.presentingViewController == nil else { return }
		guard host.presentedViewController == nil, host.libraryNavigationOwner?.presentedViewController == nil,
			  detail.lifecycle.partsPage.sheet.root == nil else { finish(); return }
		let regular = PageNavigationSheet.usesRegularSizing(width: window.traitCollection.horizontalSizeClass,
			supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation)
		nav.modalPresentationStyle = regular ? .formSheet : .pageSheet
		if !regular { nav.sheetPresentationController?.detents = [.medium(), .large()] }
		nav.sheetPresentationController?.prefersGrabberVisible = true
		nav.presentationController?.delegate = self
		host.present(nav, animated: true)
		if nav.presentingViewController == nil { finish() }
	}
}

/// One instance per navigation occurrence, including repeated pushes of the same video.
@MainActor
@Observable
final class VideoRouteLifecycle {
	var hostActive = true
	let screenOwner = "vod-detail-\(UUID().uuidString)"
	var activePlaylistTarget: VideoRouteTarget?
	let viewModel: VideoDetailViewModel
	let viewportTarget = PlayerViewportTarget()
	let playbackSession = PlayerStageSession(display: PlayerGestureDisplay())

	var isRouteTransitionSettled: Bool
	var isDescriptionExpanded = false
	var installedImmersiveEpisodeCallbacks = false
	var lastActivePlayerVideoHeight: CGFloat?
	var lastActiveExpandedVideoHeight: CGFloat?

	let commentPresentation = CommentZoomPresentation()
	let commentReadingPosition = VideoCommentReadingPosition()
	@ObservationIgnored private var previousWide: Bool?
	@ObservationIgnored private var previousStageVisible = false

	func prepareCommentTransfer(toWide wide: Bool, stageVisible: Bool) {
		defer {
			previousWide = wide
			previousStageVisible = wide && stageVisible
		}
		guard let previousWide, previousWide != wide else { return }
		if wide, dividedStage == nil, commentPresentation.isPresented {
			stageController.transition(to: .stage, isWideLayout: true, motion: .current)
		}
		let lineage = viewModel.commentListReceipt?.lineage
		commentReadingPosition.capture(lineage: lineage, wide: wide)
		if !wide, previousStageVisible, showThread != nil || composer.isExpanded ||
			commentReadingPosition.restoredID(lineage: lineage) != nil {
			commentPresentation.isPresented = true
		}
	}
	let replyPresentation = CommentZoomPresentation()
	let composer = VideoCommentComposerState()
	var batchDownload: VideoDetailView.BatchRequest?
	let partsPage = VideoDetailPartsPage()
	var showThread: CommentThreadTarget?
	var commentTargetRpid: Int?
	var highlightedCommentRpid: Int?
	var downloadRequestSerial: UInt64 = 0
	let pageOffsetStore = VideoDetailView.PageOffsetStore()
	var lastCondenseFlipAt: CFTimeInterval = 0
	// Scroll writes arrive every frame, so the offset stays out of page observation.
	// Tracking applies the dependent geometry directly; other writers request a page refresh.
	@ObservationIgnored private(set) var inlineScrollOffset: CGFloat = 0
	@ObservationIgnored var onInlineScroll: (@MainActor () -> Void)?
	private(set) var inlineScrollRevision = 0

	func trackInlineScrollOffset(_ offset: CGFloat) {
		inlineScrollOffset = offset
		onInlineScroll?()
	}

	func setInlineScrollOffset(_ offset: CGFloat) {
		inlineScrollOffset = offset
		inlineScrollRevision &+= 1
	}

	var isPortraitImmersiveStageActive: Bool
	var userCollapsedImmersiveVideoID: VideoID?
	let immersiveFeedSession = PortraitImmersiveFeedSession()
	let immersiveDragOffsetBox = PortraitDragOffsetBox()
	@ObservationIgnored weak var pagingStage: VideoDetailStageController?
	let immersivePagingCoordinator = PlayerVerticalPagingCoordinator()
	var immersiveViewportSize: CGSize = WindowMetricsFallback.currentBounds.size
	var hasInitializedImmersiveSession = false
	var frozenDepartureImmersiveActive: Bool?
	var containerMetrics = PlayerDetailContainerMetrics()
	var canvas = VideoDetailLayoutMetrics.Canvas()
	var dividedStage: VideoDetailLayoutMetrics.DividedViewport?
	var hoverSplit: VideoDetailLayoutMetrics.HoverSplit?
	let stageController = DetailStageController()
	let commentLinkLifetime = ContentLinkLifetime()
	let presentationScreenID = UUID()
	var detailScrollToTopTick = 0
	var suppressCompactScrollWritebackUntil: CFTimeInterval = 0

	init(
		viewModel: VideoDetailViewModel,
		isRouteTransitionSettled: Bool = false,
		isPortraitImmersiveStageActive: Bool = false
	) {
		self.isPortraitImmersiveStageActive = isPortraitImmersiveStageActive
		self.isRouteTransitionSettled = isRouteTransitionSettled
		self.viewModel = viewModel
	}

	func claimPlayback() -> PlayerOwnerLease {
		let player = PlayerViewModel.shared
		if let existing = viewModel.playerLease, player.isCurrentOwner(existing) {
			return existing
		}
		player.endForeignOwnerForRouteActivation(incomingOwner: screenOwner)
		let lease = player.claimOwnerLease(owner: screenOwner)
		viewModel.adoptPlayerLease(lease)
		return lease
	}

	// A covered page can return with the same playback session.
	func depart() {
		viewModel.revokeLoadForRouteDeparture()
		PlayerViewModel.shared.pauseForRouteDeparture(lease: viewModel.playerLease)
	}

}

@MainActor
private struct VideoDetailPlayerConfigurationInput {
	let owner: String
	let viewportTarget: PlayerViewportTarget
	let verticalPagingGestureSink: PlayerVerticalPagingCoordinator?
	let pageNavigationActions: PlayerPageNavigationActions
	let inlineViewportSize: CGSize
	let inlineCornerRadius: CGFloat
	let isInlinePortraitImmersive: Bool
	let screenLease: PlayerOwnerLease?
	let placeholderCoverURL: String?
	let showsLoadingIndicator: Bool
	let onStartDeferredPlayback: (@MainActor () -> Void)?
	let relatedVideos: [VideoCard]
	let onSelectEndedRecommendation: (PlayerEndedRecommendation) -> Void
	let appSceneID: UUID?
	let playerColorScheme: ColorScheme
	let stageContrast: ColorSchemeContrast
	let verticalSizeClass: UserInterfaceSizeClass?
	let reduceMotion: Bool
	let reduceTransparency: Bool
	let motion: AppMotionPreferences
	let session: PlayerStageSession

	private var endedRecommendations: [PlayerEndedRecommendation] {
		relatedVideos.prefix(3).compactMap { video in
			guard !video.bvid.isEmpty else { return nil }
			return PlayerEndedRecommendation(
				id: video.bvid,
				bvid: video.bvid,
				title: video.title,
				authorName: video.owner.name,
				coverURL: video.pic.isEmpty ? nil : video.pic,
				durationSeconds: video.duration > 0 ? video.duration : nil
			)
		}
	}

	func makeConfiguration() -> PlayerViewportController.Configuration {
		PlayerStageInput(
			owner: owner, surfaceRole: .inline, viewportTarget: viewportTarget,
			verticalPagingGestureSink: verticalPagingGestureSink, liveQualityControl: nil,
			container: .inlineSafeArea, pageNavigationActions: pageNavigationActions,
			showsAnimeOptions: false, fullscreenViewportAspect: nil,
			inlineViewportSize: inlineViewportSize, inlineCornerRadius: inlineCornerRadius,
			isInlinePortraitImmersive: isInlinePortraitImmersive, fullscreenSafeAreaInsets: nil,
			screenLease: screenLease, presentationReceipt: nil, fullscreenHostIdentity: nil,
			placeholderCoverURL: placeholderCoverURL,
			showsLoadingIndicator: showsLoadingIndicator,
			onStartDeferredPlayback: onStartDeferredPlayback,
			endedRecommendations: endedRecommendations,
			onSelectEndedRecommendation: onSelectEndedRecommendation,
			appSceneID: appSceneID, playerColorScheme: playerColorScheme,
			stageContrast: stageContrast, verticalSizeClass: verticalSizeClass,
			reduceMotion: reduceMotion, reduceTransparency: reduceTransparency,
			motion: motion, session: session
		).makeConfiguration()
	}
}

@MainActor
struct VideoDetailView {
	@MainActor
	struct BatchRequest {
		let serial: UInt64
		let actionRevision: Int
		let aid: Int
		let cid: Int
		let presentation: BatchDownloadPresentation
		let account = AccountManager.shared.identityRevision
		let generation = AuthManager.shared.sessionGeneration
	}

	final class PageOffsetStore {
		var offsets: [Int: CGFloat] = [:]
		var lastActivePlayerVideoHeight: CGFloat?
		var lastActiveExpandedVideoHeight: CGFloat?
	}

	let motion: AppMotionPreferences
	let target: VideoRouteTarget
	let lifecycle: VideoRouteLifecycle
	var screenOwner: String { lifecycle.screenOwner }
	var viewModel: VideoDetailViewModel { lifecycle.viewModel }

	fileprivate var playbackSceneID: UUID? { environment.appSceneID }
	fileprivate var playbackColorScheme: ColorScheme { environment.colorScheme }
	fileprivate var playbackContrast: ColorSchemeContrast { environment.effectiveColorSchemeContrast }
	fileprivate var playbackVerticalSizeClass: UserInterfaceSizeClass? { environment.verticalSizeClass }
	fileprivate var playbackReduceMotion: Bool { environment.effectiveReduceMotion }
	fileprivate var aiVideoSummaryEnabled: Bool { PlayerStagePreferences.shared.snapshot.summaryEnabled }
	let routePosition: PlayerRoutePosition?

	let coordinator: AppCoordinator
	var environment: AppServiceEnvironment
	var nativeDismiss: (@MainActor () -> Void)? = nil

	func dismissRoute() {
		if let nativeDismiss { nativeDismiss() }
		else { coordinator.goBack() }
	}

	var commentSurface: AppSurface { environment.appSurface }
	var commentReduceTransparency: Bool { environment.effectiveReduceTransparency }
	var sizeClass: UserInterfaceSizeClass? { environment.horizontalSizeClass }
	var isSceneActive: Bool { environment.isSceneActive }
	private var openURL: OpenURLAction { environment.openURL }
	private var contentLinkContext: ContentLinkContext? { environment.contentLinkContext }

	static func makeLifecycle(target: VideoRouteTarget) -> VideoRouteLifecycle {
		let cachedSnapshot = VideoDetailReactivationPolicy.retainsScreenData
			? VideoDetailScreenDataCache.snapshot(for: target.videoID)
			: nil
		let cachedPage: VideoInfo.VideoPage? = cachedSnapshot.flatMap { snap in
			let cid = snap.cid ?? snap.info.cid
			return snap.info.pages?.first(where: { $0.cid == cid })
		}
		let resolvedInitialAspect = cachedPage?.dimension?.effectiveAspectRatio
			?? cachedSnapshot?.info.dimension?.effectiveAspectRatio
			?? target.preview.aspectRatioHint
		let resolvedInitialPortrait = cachedPage?.dimension?.isPortrait
			?? cachedSnapshot?.info.dimension?.isPortrait
			?? target.preview.isPortraitHint
			?? false
		let initialImmersive = PortraitImmersiveStagePolicy.shouldEnterOnInitialOpen(
			mode: PlayerPlaybackPreferences.portraitVideoMode,
			isWideLayout: false,
			usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
			aspectRatio: resolvedInitialAspect,
			isPortraitFallback: resolvedInitialPortrait
		)
		return VideoRouteLifecycle(
			viewModel: VideoDetailViewModel(
				prehydratedSnapshot: cachedSnapshot,
				initialAspectRatioHint: resolvedInitialAspect
			),
			isRouteTransitionSettled: cachedSnapshot != nil,
			isPortraitImmersiveStageActive: initialImmersive
		)
	}

	var player: PlayerViewModel { PlayerViewModel.shared }
	var routeVideoID: VideoID { target.videoID }
	var activeTarget: VideoRouteTarget { lifecycle.activePlaylistTarget ?? target }
	var videoID: VideoID { activeTarget.videoID }

	var isActiveVideoRoute: Bool {
		lifecycle.hostActive && coordinator.isActivePlayerRoute(.video(routeVideoID), position: routePosition)
	}

	var showsInRoutePortraitImmersive: Bool {
		lifecycle.hoverSplit == nil && !isWideLayout && isActiveVideoRoute && lifecycle.isPortraitImmersiveStageActive
	}

	var rendersFullBleedImmersiveStage: Bool {
		guard !isWideLayout, lifecycle.hoverSplit == nil else { return false }
		if isActiveVideoRoute {
			return lifecycle.isPortraitImmersiveStageActive
		}
		return lifecycle.frozenDepartureImmersiveActive ?? lifecycle.isPortraitImmersiveStageActive
	}

	var immersiveStageSize: CGSize {
		if lifecycle.immersiveViewportSize.width > 1, lifecycle.immersiveViewportSize.height > 1 {
			return lifecycle.immersiveViewportSize
		}
		return WindowMetricsFallback.currentBounds.size
	}

	var immersivePagingNeighboursReachable: Bool {
		PortraitPagingPolicy.allowsVerticalPaging(
			on: .onlineDetail,
			isImmersiveStage: showsInRoutePortraitImmersive,
			itemCount: lifecycle.immersiveFeedSession.entries.count
		) && !player.isFullscreenPresentationActive && !player.fullscreenDanmakuComposerPresented
	}

	var immersivePagingSink: PlayerVerticalPagingCoordinator? {
		immersivePagingNeighboursReachable ? lifecycle.immersivePagingCoordinator : nil
	}

	var activeFloatingPlaylistQueue: PlaybackQueueContext? {
		guard isActiveVideoRoute,
			  !player.isFullscreen,
			  let queue = player.activePlaylistQueue else {
			return nil
		}
		if let lease = viewModel.playerLease {
			return player.isCurrentOwner(lease) ? queue : nil
		}
		if let currentItem = queue.currentItem,
		   currentItem.originScreenRoute == .video(videoID) {
			return queue
		}
		return player.currentOwnerLease == nil ? queue : nil
	}

	var containerWidth: CGFloat { lifecycle.containerMetrics.containerWidth }
	private var dividedStage: VideoDetailLayoutMetrics.DividedViewport? {
		sizeClass == .regular ? lifecycle.dividedStage : nil
	}
	var isWideLayout: Bool {
		lifecycle.hoverSplit == nil &&
			(dividedStage != nil || lifecycle.containerMetrics.isWideLayout(isRegularWidth: sizeClass == .regular))
	}
	var usesCompactPhoneActions: Bool { lifecycle.containerMetrics.usesCompactPhoneActions }
	var wideContainerHeight: CGFloat { lifecycle.containerMetrics.wideContainerHeight }
	var isKeyboardDocked: Bool { lifecycle.containerMetrics.isKeyboardDocked }
	var stagePresentation: DetailStagePresentation {
		dividedStage == nil ? lifecycle.stageController.presentation : .stage
	}
	var showsWideChrome: Bool { isWideLayout }
	var pageWidth: CGFloat { lifecycle.containerMetrics.pageWidth }
	var pagerBottomInset: CGFloat { lifecycle.canvas.bottom }

	var stageGeometry: DetailStageLayout.Geometry {
		if let dividedStage {
			return dividedStage.geometry
		}
		return lifecycle.canvas.geometry(for: lifecycle.stageController, width: pageWidth, height: wideContainerHeight)
	}

	fileprivate var wideVideoSize: CGSize { stageGeometry.playerSize }

	fileprivate var compactCoverPlayerInsets: UIEdgeInsets {
		guard !isWideLayout else { return .zero }
		return lifecycle.canvas.coverPlayerInsets(bleedRatio: PlayerStagePreferences.shared.snapshot.duoCoverBleedRatio)
	}

	fileprivate var usesCoverSideRail: Bool {
		!isWideLayout && !rendersFullBleedImmersiveStage
			&& lifecycle.canvas.usesCoverSideRail(mode: PlayerStagePreferences.shared.snapshot.duoCoverPlayerMode)
	}

	var compactBaseWidth: CGFloat {
		let fallbackBounds = WindowMetricsFallback.currentBounds
		let raw = containerWidth > 0 ? containerWidth : min(fallbackBounds.width, fallbackBounds.height)
		let insets = compactCoverPlayerInsets
		return max(0, raw - insets.left - insets.right)
	}

	var metadataAspectRatioHint: CGFloat? {
		if viewModel.matchesLoadedVideo(videoID), let info = viewModel.videoInfo {
			let activePage: VideoInfo.VideoPage? = if let cid = viewModel.currentCid {
				info.pages?.first(where: { $0.cid == cid })
			} else {
				nil
			}
			return activePage?.dimension?.effectiveAspectRatio
				?? info.dimension?.effectiveAspectRatio
				?? activeTarget.preview.aspectRatioHint
		}
		return activeTarget.preview.aspectRatioHint
	}

	var effectiveInlineAspectRatio: CGFloat? {
		let fallback = metadataAspectRatioHint
		if playerShapeIsCurrent {
			return DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) ?? fallback
		}
		return fallback
	}

	var effectiveInlineAspectRatioKey: Int? {
		effectiveInlineAspectRatio.map { Int(($0 * 100).rounded()) }
	}

	var resolvedPortraitHint: Bool {
		DeviceCapability.usesCompactPortraitVideoFraming
			&& (playerShapeIsCurrent ? player.isPortraitContent : metadataPortraitHint)
	}

	var currentDetailScrollOffset: CGFloat {
		// Only non-scroll writers are observed.
		_ = lifecycle.inlineScrollRevision
		return lifecycle.inlineScrollOffset
	}

	private struct CompactHeightSnapshot: Equatable {
		let playerHeight: CGFloat
		let expandedHeight: CGFloat
	}

	fileprivate var computedExpandedInlineVideoHeight: CGFloat {
		if isWideLayout { return wideVideoSize.height }
		if let hover = lifecycle.hoverSplit { return hover.playerHeight }
		let base = compactBaseWidth
		return DetailPlayerGeometry.expandedVideoHeight(
			containerWidth: base,
			primaryColumnWidth: nil,
			containerHeight: lifecycle.containerMetrics.restingHeight,
			topSafeArea: lifecycle.canvas.top,
			videoAspectRatio: effectiveInlineAspectRatio,
			isPortraitFallback: resolvedPortraitHint
		)
	}

	fileprivate var computedPlayerVideoHeight: CGFloat {
		if isWideLayout { return wideVideoSize.height }
		if let hover = lifecycle.hoverSplit { return hover.playerHeight }
		let base = compactBaseWidth
		let shapeIsCurrent = playerShapeIsCurrent
		let isCommentsCondensed = lifecycle.commentPresentation.isPresented && shapeIsCurrent && player.inlineCondensed
		return DetailPlayerGeometry.dynamicInlineVideoHeight(
			containerWidth: base,
			primaryColumnWidth: nil,
			containerHeight: lifecycle.containerMetrics.restingHeight,
			topSafeArea: lifecycle.canvas.top,
			videoAspectRatio: effectiveInlineAspectRatio,
			isPortraitFallback: resolvedPortraitHint,
			scrollOffset: currentDetailScrollOffset,
			isManuallyCondensed: shapeIsCurrent && player.inlineCondensed,
			isManualLockActive: isCommentsCondensed
		)
	}

	private var activeCompactHeightSnapshot: CompactHeightSnapshot? {
		guard isActiveVideoRoute, !isWideLayout else { return nil }
		return CompactHeightSnapshot(
			playerHeight: computedPlayerVideoHeight,
			expandedHeight: computedExpandedInlineVideoHeight
		)
	}

	var expandedInlineVideoHeight: CGFloat {
		DetailDepartureHeightFreezePolicy.resolvedHeight(
			isWideLayout: isWideLayout,
			wideHeight: wideVideoSize.height,
			isActiveRoute: isActiveVideoRoute,
			frozenStateHeight: lifecycle.lastActiveExpandedVideoHeight,
			cachedActiveHeight: lifecycle.pageOffsetStore.lastActiveExpandedVideoHeight,
			computedHeight: computedExpandedInlineVideoHeight
		)
	}

	var playerVideoHeight: CGFloat {
		DetailDepartureHeightFreezePolicy.resolvedHeight(
			isWideLayout: isWideLayout,
			wideHeight: wideVideoSize.height,
			isActiveRoute: isActiveVideoRoute,
			frozenStateHeight: lifecycle.lastActivePlayerVideoHeight,
			cachedActiveHeight: lifecycle.pageOffsetStore.lastActivePlayerVideoHeight,
			computedHeight: computedPlayerVideoHeight
		)
	}

	var playerShapeIsCurrent: Bool {
		guard viewModel.matchesLoadedVideo(videoID), let aid = viewModel.videoInfo?.aid else { return false }
		return player.ownerKey == screenOwner
			&& player.mode == .vod
			&& player.currentAid == aid
			&& (viewModel.currentCid == nil || player.currentCid == viewModel.currentCid)
	}

	var metadataPortraitHint: Bool {
		guard DeviceCapability.usesCompactPortraitVideoFraming else { return false }
		if viewModel.matchesLoadedVideo(videoID), let info = viewModel.videoInfo {
			guard let cid = viewModel.currentCid, cid != info.cid,
				  let page = info.pages?.first(where: { $0.cid == cid }) else {
				return info.dimension?.isPortrait ?? activeTarget.preview.isPortraitHint ?? false
			}
			return (page.dimension?.isPortrait ?? info.dimension?.isPortrait ?? activeTarget.preview.isPortraitHint)
				?? false
		}
		return activeTarget.preview.isPortraitHint ?? false
	}


	private var playerAreaHeight: CGFloat {
		if !isWideLayout, let hover = lifecycle.hoverSplit {
			return hover.contentStartOffset
		}
		return DetailPlayerGeometry.pinnedHeaderHeight(videoHeight: playerVideoHeight, isFullscreen: false)
	}

	private var detailContentTopInset: CGFloat {
		playerAreaHeight + DetailPlayerGeometry.contentTopGap
	}

	private var expandedDetailContentTopInset: CGFloat {
		if !isWideLayout, let hover = lifecycle.hoverSplit {
			return hover.contentStartOffset + DetailPlayerGeometry.contentTopGap
		}
		return DetailPlayerGeometry.pinnedHeaderHeight(
			videoHeight: expandedInlineVideoHeight,
			isFullscreen: false
		) + DetailPlayerGeometry.contentTopGap
	}

	fileprivate var hostOwnsInlineSurface: Bool {
		PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: viewModel.playerLease)
	}

	var hasUsableInlinePlayerChrome: Bool {
		guard isActiveVideoRoute, viewModel.error == nil, viewModel.unavailability == nil,
			  player.unavailability == nil else {
			return false
		}
		return PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
			player: player,
			lease: viewModel.playerLease,
			expectedMode: .vod
		)
	}

	var presentationContext: PlayerScreenPresentationContext? {
		guard isActiveVideoRoute else { return nil }
		let source: PlayerPresentationSource? = if let aid = viewModel.videoInfo?.aid,
			let cid = viewModel.currentCid {
			.vod(aid: aid, cid: cid, source: .ugc)
		} else {
			nil
		}
		return player.presentationContext(
			screenID: lifecycle.presentationScreenID, lease: viewModel.playerLease,
			route: .video(routeVideoID), position: routePosition,
			source: source
		)
	}

	fileprivate struct PortraitContextSyncFingerprint: Equatable {
		let lease: PlayerOwnerLease?
		let isActiveRoute: Bool
		let isInRouteImmersiveStage: Bool
		let aid: Int?
		let bvid: String?
		let currentCid: Int?
		let pagesCount: Int
		let seasonEpisodeCount: Int
		let title: String
		let upMid: Int?
		let upName: String
		let upAvatarURL: String?
		let isFollowing: Bool?
		let isLiked: Bool
		let likeCount: Int?
		let isCoined: Bool
		let userCoinCount: Int
		let statCoinCount: Int?
		let maxCoins: Int
		let isFavorited: Bool
		let favoriteCount: Int?
		let replyCount: Int?
		let shareCount: Int?
		let hasShared: Bool
		let commentsClosed: Bool
	}

	private var portraitContextSyncFingerprint: PortraitContextSyncFingerprint? {
		guard isActiveVideoRoute else { return nil }
		let info = viewModel.matchesLoadedVideo(videoID) ? viewModel.videoInfo : nil
		return PortraitContextSyncFingerprint(
			lease: viewModel.playerLease,
			isActiveRoute: isActiveVideoRoute,
			isInRouteImmersiveStage: showsInRoutePortraitImmersive,
			aid: info?.aid,
			bvid: info?.bvid,
			currentCid: viewModel.currentCid,
			pagesCount: info?.pages?.count ?? 0,
			seasonEpisodeCount: info?.ugcSeason?.allEpisodes.count ?? 0,
			title: info?.title ?? activeTarget.preview.title,
			upMid: info?.owner.mid,
			upName: info?.owner.name ?? activeTarget.preview.ownerName,
			upAvatarURL: info?.owner.face,
			isFollowing: viewModel.isFollowingUp,
			isLiked: viewModel.isLiked,
			likeCount: info?.stat.like,
			isCoined: viewModel.isCoined,
			userCoinCount: viewModel.coinCount,
			statCoinCount: info?.stat.coin,
			maxCoins: viewModel.maxCoins,
			isFavorited: viewModel.isFavorited,
			favoriteCount: info?.stat.favorite,
			replyCount: info != nil ? max(viewModel.commentTotal, info?.stat.reply ?? 0) : nil,
			shareCount: info?.stat.share,
			hasShared: viewModel.hasShared,
			commentsClosed: viewModel.commentsClosed
		)
	}

	fileprivate var placeholderCoverURL: String? {
		let prefersPortraitVariant: Bool = if showsInRoutePortraitImmersive {
			if let aspect = effectiveInlineAspectRatio {
				aspect < 0.95
			} else {
				activeTarget.preview.isPortraitHint ?? true
			}
		} else {
			resolvedPortraitHint
		}
		if prefersPortraitVariant,
		   let mobile = activeTarget.preview.coverSource.mobileVariantURL,
		   !mobile.isEmpty {
			return mobile
		}
		if viewModel.matchesLoadedVideo(videoID), let pic = viewModel.videoInfo?.pic, !pic.isEmpty {
			return pic
		}
		let preferredKind: PortraitPagingCoverSource.Kind = prefersPortraitVariant ? .mobileVariant : .desktop
		let preview = activeTarget.preview.coverSource.url(preferring: preferredKind)
		if !preview.isEmpty { return preview }
		let desktopFallback = activeTarget.preview.coverSource.desktopURL
		if !desktopFallback.isEmpty { return desktopFallback }
		if let pic = viewModel.videoInfo?.pic, !pic.isEmpty { return pic }
		return nil
	}

	fileprivate var playerPageNavigation: PlayerPageNavigationActions {
		PlayerPageNavigationActions(
			onBack: {
				guard isActiveVideoRoute else { return }
				dismissRoute()
			},
			onHome: {
				guard isActiveVideoRoute else { return }
				coordinator.goHome()
			},
			onDownload: viewModel.videoInfo.map { info in { offerDownload(info) } },
			onReport: viewModel.videoInfo.map { info in { presentReport(info) } },
			pageOwnsInlineNavigation: true,
			onHideVideo: viewModel.videoInfo.map { info in { hideCurrentVideoAndExit(info) } },
			onBlockOwner: viewModel.videoInfo.flatMap { info in
				info.owner.mid > 0 ? { blockCurrentOwnerAndExit(info) } : nil
			}
		)
	}

	private func hideCurrentVideoAndExit(_ info: VideoInfo) {
		guard isActiveVideoRoute, viewModel.videoInfo?.aid == info.aid,
			  viewModel.matchesLoadedVideo(videoID) else { return }
		let store = LocalContentFilterStore.shared
		let added = store.blockVideo(
			aid: info.aid,
			bvid: info.bvid,
			title: info.title,
			ownerName: info.owner.name
		)
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		let aid = info.aid
		let bvid = info.bvid
		ContentFilterUndoToastCenter.shared.show(
			message: String(localized: "Hidden video locally"),
			systemImage: "eye.slash"
		) {
			if let added {
				store.unblockVideo(id: added.id)
			} else {
				store.unblockVideo(aid: aid, bvid: bvid)
			}
		}
		viewModel.stopPlaybackForLocalFilterExit()
		dismissRoute()
	}

	private func blockCurrentOwnerAndExit(_ info: VideoInfo) {
		guard isActiveVideoRoute, viewModel.videoInfo?.aid == info.aid,
			  viewModel.matchesLoadedVideo(videoID) else { return }
		let mid = info.owner.mid
		guard mid > 0 else { return }
		let trimmed = info.owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
		let displayName = trimmed.isEmpty ? "UID \(mid)" : trimmed
		let store = LocalContentFilterStore.shared
		_ = store.blockUP(mid: mid, name: displayName, face: info.owner.face)
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		ContentFilterUndoToastCenter.shared.show(
			message: String(format: String(localized: "Locally blocked UP \"%@\""), displayName),
			systemImage: "person.slash"
		) {
			store.unblockUP(mid: mid)
		}
		viewModel.stopPlaybackForLocalFilterExit()
		dismissRoute()
	}

	func setStagePresentation(_ next: DetailStagePresentation) {
		guard dividedStage == nil else { return }
		lifecycle.stageController.transition(to: next, isWideLayout: isWideLayout, motion: motion)
	}

	private func handleStageScroll(_ offset: CGFloat) {
		guard dividedStage == nil else { return }
		lifecycle.stageController.handleScroll(
			offset: offset,
			isWideLayout: showsWideChrome,
			motion: motion,
			logTag: "Stage"
		)
	}

	fileprivate var handoffTarget: HandoffTarget? {
		guard isActiveVideoRoute else { return nil }
		let info = viewModel.matchesLoadedVideo(videoID) ? viewModel.videoInfo : nil
		let bvid: String?
		let aid: Int?
		if let info {
			bvid = info.bvid
			aid = info.aid
		} else {
			switch videoID {
			case .bvid(let value):
				bvid = value
				aid = nil
			case .aid(let value):
				bvid = nil
				aid = value
			}
		}
		let title = info?.title ?? activeTarget.preview.title
		return .video(bvid: bvid, aid: aid, title: title)
	}

	fileprivate func cacheCompactHeight() {
		guard let snapshot = activeCompactHeightSnapshot else { return }
		lifecycle.pageOffsetStore.lastActivePlayerVideoHeight = snapshot.playerHeight
		lifecycle.pageOffsetStore.lastActiveExpandedVideoHeight = snapshot.expandedHeight
	}

	fileprivate struct ImmersiveState: Equatable {
		let portrait: PortraitContextSyncFingerprint?
		let immersive: Bool
		let aspect: Int?
		let lease: PlayerOwnerLease?
		let index: Int
	}

	fileprivate var immersiveState: ImmersiveState {
		ImmersiveState(portrait: portraitContextSyncFingerprint, immersive: showsInRoutePortraitImmersive,
					   aspect: effectiveInlineAspectRatioKey, lease: viewModel.playerLease,
					   index: lifecycle.immersiveFeedSession.reducer.currentIndex)
	}


	private var supportsImmersiveFeedEpisodeFallback: Bool {
		guard isActiveVideoRoute,
			  let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease),
			  player.playbackQueue == nil,
			  !lifecycle.immersiveFeedSession.isBackedByPlaybackQueue else {
			return false
		}
		return showsInRoutePortraitImmersive || (player.isFullscreen && player.isPortraitContent)
	}

	func syncImmersiveEpisodeNavigationCallbacks() {
		guard supportsImmersiveFeedEpisodeFallback else {
			clearImmersiveEpisodeNavigationCallbacksIfOwned()
			return
		}
		let hasPrevious = lifecycle.immersiveFeedSession.reducer.previousIndex != nil
		let hasNext = lifecycle.immersiveFeedSession.reducer.nextIndex != nil
		player.onPreviousEpisode = hasPrevious ? { stepImmersiveFeed(by: -1) } : nil
		player.onNextEpisode = hasNext ? { stepImmersiveFeed(by: 1) } : nil
		lifecycle.installedImmersiveEpisodeCallbacks = hasPrevious || hasNext
	}

	fileprivate func clearImmersiveEpisodeNavigationCallbacksIfOwned() {
		guard lifecycle.installedImmersiveEpisodeCallbacks else { return }
		lifecycle.installedImmersiveEpisodeCallbacks = false
		guard let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease),
			  player.playbackQueue == nil else {
			return
		}
		player.onPreviousEpisode = nil
		player.onNextEpisode = nil
	}

	private func stepImmersiveFeed(by offset: Int) {
		guard supportsImmersiveFeedEpisodeFallback, offset != 0 else { return }
		let targetIndex = lifecycle.immersiveFeedSession.reducer.currentIndex + offset
		guard let entry = lifecycle.immersiveFeedSession.entry(at: targetIndex) else { return }
		var next = lifecycle.immersiveFeedSession.reducer
		next.syncItems(count: lifecycle.immersiveFeedSession.entries.count, currentIndex: targetIndex)
		lifecycle.immersiveFeedSession.reducer = next
		lifecycle.immersiveDragOffsetBox.y = 0
		player.portraitPureViewEnabled = false
		activateImmersivePagedEntry(entry)
		syncImmersiveEpisodeNavigationCallbacks()
	}

	fileprivate func handleSelectEndedRecommendation(_ recommendation: PlayerEndedRecommendation) {
		let nextTarget: VideoRouteTarget? = if let matched = viewModel.relatedVideos.first(where: { $0.bvid == recommendation.bvid }) {
			VideoDetailRouteTargetFactory.relatedTarget(for: matched).withoutZoom
		} else {
			VideoRouteTarget.make(
				bvid: recommendation.bvid,
				aid: nil,
				title: recommendation.title,
				coverURL: recommendation.coverURL ?? "",
				ownerName: recommendation.authorName,
				durationSeconds: recommendation.durationSeconds ?? 0
			)?.withoutZoom
		}
		guard let nextTarget else { return }

		if isActiveVideoRoute, player.isFullscreen || lifecycle.isPortraitImmersiveStageActive {
			switchToRecommendedVideoInline(nextTarget)
			return
		}
		coordinator.navigateToVideo(nextTarget)
	}



	fileprivate var columnLayout: VideoDetailColumnController.Layout {
		let hasPlaylist = activeFloatingPlaylistQueue != nil
		if isWideLayout {
			return .init(presentation: stagePresentation, geometry: stageGeometry,
						 containerHeight: wideContainerHeight, bottomInset: pagerBottomInset,
						 hasPlaylist: hasPlaylist)
		}
		let sideRail = usesCoverSideRail
		return .init(compactTop: lifecycle.canvas.top, expandedInset: expandedDetailContentTopInset,
					 visibleInset: detailContentTopInset, bottomInset: pagerBottomInset,
					 hasPlaylist: hasPlaylist,
					 compactSideInsets: sideRail ? compactCoverPlayerInsets : .zero,
					 usesCoverSideRail: sideRail)
	}

	private var relatedState: UIKitVideoRelatedState {
		let infoMatches = viewModel.matchesLoadedVideo(videoID) && viewModel.videoInfo != nil
		if !infoMatches && !viewModel.isLoading && viewModel.error != nil {
			return .empty
		}
		let columnCount = pageWidth >= VideoDetailLayoutMetrics.compactCapsuleMinimumWidth ? 3 : 2
		let placeholderCount = isWideLayout ? 4 : columnCount * 2
		let videos = infoMatches ? viewModel.relatedVideos : []
		if videos.isEmpty {
			return (viewModel.isLoading || !infoMatches) ? .placeholder(count: placeholderCount) : .empty
		}
		if DetailDepartureHeightFreezePolicy.shouldDeferRelatedGrid(
			isCompact: !isWideLayout,
			hasVideos: true,
			isTransitionSettled: lifecycle.isRouteTransitionSettled
		) {
			return .placeholder(count: placeholderCount)
		}
		return .content(videos)
	}

	private func buildHeaderSnapshot(
		horizontalInset: CGFloat, presentation: DetailStagePresentation?
	) -> (rows: [UIKitVideoDetailHeaderRow], payload: UIKitVideoDetailHeaderPayload) {
		let info: VideoInfo? = viewModel.matchesLoadedVideo(videoID) ? viewModel.videoInfo : nil
		guard let info else {
			if !viewModel.isLoading, let message = viewModel.error {
				let row = UIKitVideoDetailHeaderRow.unavailable(
					symbolName: viewModel.unavailability?.symbolName ?? "exclamationmark.triangle",
					title: viewModel.unavailability != nil
						? String(localized: "Unavailable")
						: String(localized: "Couldn't Load"),
					message: message,
					isRetryable: viewModel.unavailability?.isRetryable ?? true
				)
				return ([row], UIKitVideoDetailHeaderPayload(
					info: nil, cid: 0, staff: [], desc: "", descLinks: [:],
					musicTags: [], normalTags: [], canChooseTwoCoins: false
				))
			}
			let row = UIKitVideoDetailHeaderRow.skeleton(
				previewTitle: activeTarget.preview.title,
				previewOwnerName: activeTarget.preview.ownerName
			)
			return ([row], UIKitVideoDetailHeaderPayload(
				info: nil, cid: 0, staff: [], desc: "", descLinks: [:],
				musicTags: [], normalTags: [], canChooseTwoCoins: false
			))
		}

		let cid = viewModel.currentCid ?? info.cid
		let aiResult = aiVideoSummaryEnabled
			? VideoAISummaryStore.shared.summary(bvid: info.bvid, cid: cid)
			: nil
		let hasDesc = !info.desc.isEmpty && info.desc != "-"
		let canExpand = hasDesc || !info.title.isEmpty || !viewModel.tags.isEmpty

		var rows: [UIKitVideoDetailHeaderRow] = []

		let hero = presentation == .hero
		let collection = info.ugcSeason.flatMap { VideoCollectionSummary(season: $0, aid: info.aid, cid: cid) }
		let title = UIKitVideoTitleStatsCell.Model(
			title: info.title,
			canExpand: canExpand,
			isExpanded: lifecycle.isDescriptionExpanded,
			playsText: String(localized: "\(FormatUtils.viewCount(info.stat.view)) plays"),
			danmakuText: String(localized: "\(FormatUtils.viewCount(info.stat.danmaku)) danmaku"),
			onlineText: viewModel.onlineCount.flatMap { $0.isEmpty ? nil : String(localized: "\($0) watching") },
			timeAgoText: FormatUtils.timeAgo(from: info.pubdate),
			aiSummarySectionCount: aiResult?.outline.count,
			horizontalInset: horizontalInset, showsTitle: !hero,
			collection: collection
		)

		let creator = UIKitVideoCreatorActionsCell.Model(
			videoKey: "\(info.aid)-\(info.bvid)",
			ownerMid: info.owner.mid,
			ownerName: info.owner.name,
			ownerAvatarURL: info.owner.face,
			isFollowing: viewModel.isFollowingUp,
			isFollowMutating: lifecycle.partsPage.requests.following,
			likeCount: info.stat.like,
			coinCount: info.stat.coin,
			favoriteCount: info.stat.favorite,
			shareCount: info.stat.share,
			isLiked: viewModel.isLiked,
			isDisliked: viewModel.isDisliked,
			isCoined: viewModel.isCoined,
			isFavorited: viewModel.isFavorited,
			hasShared: viewModel.hasShared,
			isInWatchLater: viewModel.isInWatchLater,
			compactActions: usesCompactPhoneActions,
			horizontalInset: horizontalInset,
			presentation: presentation,
			singleRow: presentation != nil && UIKitVideoCreatorActionsCell.fitsSingleRow(
				width: stageGeometry.columnWidth,
				inset: horizontalInset,
				hero: hero,
				accessibilityCategory: UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
			),
			hidesInlineActions: presentation == nil && usesCoverSideRail,
			heroTitle: hero ? title : nil,
			commentCount: hero && !viewModel.commentsClosed ? info.stat.reply : nil
		)
		rows = hero ? [.creatorActions(creator), .titleStats(title)] : [.titleStats(title), .creatorActions(creator)]

		let staff = info.staff ?? []
		if staff.count >= 2 {
			rows.append(.jointCreators(
				staffSignature: staff,
				horizontalInset: horizontalInset
			))
		}

		let tagSource = viewModel.currentTagSource
		let musicTags = viewModel.tags.filter(\.isMusic).map { tag in
			(tag: tag, destination: viewModel.musicDestination(for: tag, source: tagSource))
		}
		let normalTags = viewModel.tags.filter { !$0.isMusic }
		if lifecycle.isDescriptionExpanded && (hasDesc || !viewModel.tags.isEmpty) {
			rows.append(.description(
				descSignature: info.desc,
				descLinks: info.descLinks,
				musicTags: musicTags.map {
					UIKitVideoDetailHeaderRow.MusicTagSignature(
						tagID: $0.tag.id,
						tagName: $0.tag.tagName,
						destination: $0.destination
					)
				},
				tags: normalTags.map(UIKitVideoDetailHeaderRow.TagSignature.init),
				horizontalInset: horizontalInset
			))
		}

		if presentation == nil, !viewModel.commentsClosed {
			let rawComments: [CommentResult.CommentItem] = if !viewModel.hotCommentPreviews.isEmpty {
				viewModel.hotCommentPreviews
			} else {
				Array((viewModel.cachedPreviewComments?.items ?? []).prefix(2))
			}
			let showsLoadingSkeleton = rawComments.isEmpty
				&& (viewModel.isLoadingComments || viewModel.commentsAwaitingInitialResponse)
			rows.append(.hotComments(.init(
				comments: rawComments,
				total: max(info.stat.reply, viewModel.commentTotal),
				isLoading: showsLoadingSkeleton,
				loadFailed: rawComments.isEmpty && viewModel.commentFeedback.failure != nil,
				horizontalInset: horizontalInset
			)))
		}

		let payload = UIKitVideoDetailHeaderPayload(
			info: info,
			cid: cid,
			staff: staff,
			desc: info.desc,
			descLinks: info.descLinks,
			musicTags: musicTags,
			normalTags: normalTags,
			canChooseTwoCoins: (viewModel.maxCoins - viewModel.coinCount) >= 2
		)
		return (rows, payload)
	}

	fileprivate func stageConfiguration(immersive: Bool, cornerRadius: CGFloat) -> VideoDetailStageConfiguration {
		VideoDetailStageConfiguration.make(
			lifecycle: lifecycle,
			player: player,
			isImmersiveStage: immersive,
			stageSize: immersiveStageSize,
			isWideLayout: isWideLayout,
			wideVideoSize: wideVideoSize,
			containerWidth: containerWidth,
			playerVideoHeight: playerVideoHeight,
			cornerRadius: cornerRadius,
			isActiveVideoRoute: isActiveVideoRoute,
			hostOwnsInlineSurface: hostOwnsInlineSurface,
			placeholderCoverURL: placeholderCoverURL,
			hasInlineExitChrome: { hasUsableInlinePlayerChrome },
			playerPageNavigation: playerPageNavigation,
			immersivePagingSink: immersivePagingSink,
			immersivePagingNeighboursReachable: immersivePagingNeighboursReachable,
			avatarURL: immersiveAvatarURL(for:),
			handleSelectEndedRecommendation: handleSelectEndedRecommendation,
			playbackSceneID: playbackSceneID,
			playbackColorScheme: playbackColorScheme,
			playbackContrast: playbackContrast,
			playbackVerticalSizeClass: playbackVerticalSizeClass,
			playbackReduceMotion: playbackReduceMotion,
			commentReduceTransparency: commentReduceTransparency,
			motion: motion
		)
	}

	func columnUpdate(immersive: Bool) -> @MainActor (VideoDetailColumnController) -> Void {
		guard isSceneActive else { return { $0.suspendForBackground() } }
		let layout = columnLayout
		let snapshot = buildHeaderSnapshot(horizontalInset: layout.horizontalInset, presentation: layout.presentation)
		let summary = aiVideoSummaryEnabled ? snapshot.payload.info.map {
			VideoDetailColumnController.Summary(bvid: $0.bvid, cid: snapshot.payload.cid, upMid: $0.owner.mid)
		} : nil
		let related = relatedState
		let cover = CoverPresentationStore.shared.presentation
		let commentsPresented = !isWideLayout && lifecycle.commentPresentation.isPresented
		let scrollToTop = lifecycle.detailScrollToTopTick
		let actions = UIKitVideoDetailActions(
			onToggleDescription: {
				lifecycle.isDescriptionExpanded.toggle()
			},
			onOpenAISummary: { info, cid in
				guard isActiveVideoRoute, aiVideoSummaryEnabled else { return }
				lifecycle.partsPage.presentSummary(info: info, initialCid: cid, coordinator: coordinator)
			},
			onOpenUser: { mid in
				guard mid > 0 else { return }
				if let owner = viewModel.videoInfo?.owner, owner.mid == mid {
					UserSpaceSeedCache.seedProfile(mid: mid, name: owner.name, face: owner.face)
				} else if let staff = viewModel.videoInfo?.staff?.first(where: { $0.mid == mid }) {
					UserSpaceSeedCache.seedProfile(mid: mid, name: staff.name, face: staff.face)
				}
				coordinator.navigate(to: .userSpace(mid))
			},
			onToggleFollow: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.follow, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					await model.toggleFollowUp()
				}
			},
			onToggleLike: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.like, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					await model.toggleLike()
				}
			},
			onToggleDislike: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.dislike, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					await model.toggleDislike()
				}
			},
			onTripleCombo: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.triple, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					_ = await model.performTripleCombo()
				}
			},
			onCoin: { count in
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.coin, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					await model.addCoin(multiply: count)
				}
			},
			onPresentFavorite: {
				guard let info = snapshot.payload.info else { return }
				presentFavorites(info)
			},
			onLongPressFavorite: {
				guard let info = snapshot.payload.info else { return }
				presentFavorites(info, forcePicker: true)
			},
			onShare: { info in
				prepareShareCard(info)
			},
			onToggleWatchLater: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.requests.start(.watchLater, current: actionIsCurrent(for: aid)) { [model = viewModel] in
					await model.toggleWatchLater()
				}
			},
			onOpenURL: { url in
				coordinator.handle(url: url, context: contentLinkContext)
			},
			onSelectMusic: { dest in
				guard let info = snapshot.payload.info else { return }
				presentMusic(dest, aid: info.aid)
			},
			onSelectTag: { tag in
				if let jump = tag.jumpUrl, jump.hasPrefix("http"),
				   let url = URL(string: jump.httpsURL) {
					openURL(url)
				} else {
					coordinator.navigate(to: .search(.all, keyword: tag.tagName))
				}
			},
			onOpenPartsSheet: {
				guard let aid = snapshot.payload.info?.aid else { return }
				lifecycle.partsPage.presentParts(model: viewModel, current: actionIsCurrent(for: aid))
			},
			onOpenSeasonSheet: {
				guard let info = viewModel.videoInfo, let season = info.ugcSeason else { return }
				lifecycle.partsPage.present(source: .season(season, currentAid: info.aid, currentCid: viewModel.currentCid,
												  owner: info.owner.name)) { selection in
					guard case .episode(let episode) = selection else { return }
					switchToSeasonEpisodeInline(episode, season: season, fallbackOwnerName: info.owner.name)
				}
			},
			onOpenComments: openComments,
			onRetry: retryDetail
		)
		return { controller in
			controller.update(
				layout: layout, commentsPresented: commentsPresented, immersive: immersive, summary: summary,
				scrollToTop: scrollToTop, rows: snapshot.rows, payload: snapshot.payload,
				related: related, cover: cover, actions: actions,
				onScroll: layout.presentation == nil ? handleCompactDetailScroll : handleStageScroll,
				onHeroHeight: { height in
					guard stagePresentation == .hero, isWideLayout else { return }
					lifecycle.stageController.updateHeroBarHeight(height, motion: motion)
				},
				onSelect: { coordinator.navigateToVideo($0) }
			)
		}
	}


	fileprivate var playlistConfiguration: VideoPlaylistConfiguration {
		let wide = isWideLayout
		// The playlist view already occupies the safe area, unlike the player.
		var playlistColumn = wide ? stageGeometry : nil
		if dividedStage != nil {
			playlistColumn?.columnOriginX = stagePresentation == .stage ? DetailStageLayout.outerMargin : 0
		}
		let visible = !isKeyboardDocked && (wide || !rendersFullBleedImmersiveStage)
		let queue = visible ? activeFloatingPlaylistQueue : nil
		return VideoPlaylistConfiguration(queue: queue, isPlaying: { queue != nil && player.isPlaying },
										column: playlistColumn,
										motion: motion, comments: wide ? nil : lifecycle.commentPresentation) {
			guard let queue, activeFloatingPlaylistQueue == queue, !isKeyboardDocked,
				  isWideLayout || (!lifecycle.commentPresentation.isPresented && !rendersFullBleedImmersiveStage)
			else { return }
			lifecycle.partsPage.presentPlaylist(player: player)
		}
	}
}

@MainActor
private struct VideoPlaylistConfiguration {
	let queue: PlaybackQueueContext?
	let isPlaying: () -> Bool
	let column: DetailStageLayout.Geometry?
	let motion: AppMotionPreferences
	let comments: CommentZoomPresentation?
	let tap: () -> Void

	func apply(to view: VideoDetailPlaylistView, context: VideoStageUpdate) {
		view.isUserInteractionEnabled = queue != nil
		view.column = column
		let env = context.environment
		let accent = env.resolve(Color.biliAccent)
		let opaque = env.effectiveReduceTransparency
		let animated = !context.disablesAnimations
		view.observeComments(queue == nil ? nil : comments, isPlaying: isPlaying) { view, presented, playing in
			view.update(presented ? nil : queue, playing: playing, motion: motion,
						accent: accent, opaque: opaque, animated: animated, tap: tap)
		}
	}

}

final class VideoDetailPlaylistView: UIView {
	let button = FloatingPlaylistButton(frame: .zero)
	var column: DetailStageLayout.Geometry? {
		didSet {
			if column?.columnOriginX != oldValue?.columnOriginX || column?.columnWidth != oldValue?.columnWidth {
				setNeedsLayout()
			}
		}
	}

	private func capsuleFrame(width: CGFloat) -> CGRect {
		let leading = column?.columnOriginX ?? 16
		let available = max(0, width - leading - 16)
		let limit = column.map { min(440, max(260, $0.columnWidth)) } ?? available
		let fitted = button.sizeThatFits(CGSize(width: min(available, limit), height: .greatestFiniteMagnitude))
		let size = CGSize(width: min(available, limit, fitted.width), height: fitted.height)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		return CGRect(origin: CGPoint(x: rtl ? width - leading - size.width : leading, y: 0), size: size)
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let bottom = column == nil ? 10 : DetailStageLayout.outerMargin
		return CGSize(width: size.width, height: capsuleFrame(width: size.width).height + bottom)
	}
	private var queue: PlaybackQueueContext?
	private var reduced = false
	private var revision = 0
	private var render: ((VideoDetailPlaylistView, Bool, Bool) -> Void)?
	private var readPlaying: (() -> Bool)?

	func observeComments(_ comments: CommentZoomPresentation?,
						 isPlaying: @escaping () -> Bool,
						 render: @escaping (VideoDetailPlaylistView, Bool, Bool) -> Void) {
		readPlaying = isPlaying
		self.render = render
		track(comments)
	}

	private func track(_ comments: CommentZoomPresentation?) {
		revision &+= 1
		let token = revision
		let state = withObservationTracking {
			let presented = comments?.isPresented == true
			return (presented: presented, playing: !presented && readPlaying?() == true)
		} onChange: { [weak self, weak comments] in
			Task { @MainActor in
				guard let self, self.revision == token else { return }
				self.track(comments)
			}
		}
		render?(self, state.presented, state.playing)
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(button)
		reset()
	}

	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		let frame = capsuleFrame(width: bounds.width)
		if button.bounds.size != frame.size { button.bounds.size = frame.size }
		let center = CGPoint(x: frame.midX, y: frame.midY)
		if button.center != center { button.center = center }
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	func update(_ next: PlaybackQueueContext?, playing: Bool, motion: AppMotionPreferences,
				accent: UIColor, opaque: Bool, animated: Bool, tap: @escaping () -> Void) {
		let visible = next != nil
		let changed = visible != (queue != nil)
		let switched = visible && !changed && queue?.currentItem?.id != next?.currentItem?.id
		let reduce = motion.reducesGeometry
		let animate = animated && window != nil && UIView.areAnimationsEnabled
		let duration = reduce ? AppMotionPolicy.duration(for: .control, reduceMotion: motion.reduceMotion,
														 prefersCrossFade: motion.prefersCrossFade) : 0.3
		if next != queue { button.cancelTracking(with: nil) }
		queue = next
		button.accessibilityElementsHidden = !visible
		button.isUserInteractionEnabled = visible
		if let next {
			if switched && animate {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = duration
				button.layer.add(fade, forKey: "playlistItem")
			}
			button.configure(queue: next, isPlaying: playing, accent: accent,
							 reduceMotion: motion.reduceMotion, reduceTransparency: opaque, onTap: tap)
		} else {
			button.layer.removeAnimation(forKey: "playlistItem")
			button.reset()
		}
		guard changed || reduced != reduce || !animate else { return }
		reduced = reduce
		let offset = CGAffineTransform(translationX: 0, y: button.intrinsicContentSize.height)
		if reduce || !animate {
			button.layer.removeAnimation(forKey: "transform")
			button.transform = .identity
		} else if visible && button.alpha == 0 && button.layer.animation(forKey: "opacity") == nil {
			button.transform = offset
		}
		let changes = { [button] in
			button.alpha = visible ? 1 : 0
			button.transform = visible || reduce ? .identity : offset
		}
		if !animate {
			button.layer.removeAllAnimations()
			UIView.performWithoutAnimation(changes)
		} else if reduce {
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
						   animations: changes)
		} else {
			UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
						   options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
		}
	}

	func reset() {
		revision &+= 1
		readPlaying = nil
		render = nil
		queue = nil
		button.layer.removeAllAnimations()
		button.cancelTracking(with: nil)
		button.reset()
		button.alpha = 0
		button.transform = .identity
		button.isUserInteractionEnabled = false
	}
}

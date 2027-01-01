import Observation
import SwiftUI
import UIKit

struct BangumiActivationTaskID: Hashable {
	let isActive: Bool
	let seasonId: Int
	let historyEpisode: BangumiHistoryEpisode?
}

enum BangumiErrorAlert: Equatable {
	case operation(String)
	case episode(String)

	static func resolve(toast: ToastMessage?, error: String?, hasEpisodes: Bool) -> Self? {
		if let toast, toast.style == .error { return .operation(toast.text) }
		if hasEpisodes, let error { return .episode(error) }
		return nil
	}
}

@MainActor
@Observable
final class BangumiDetailPageState {
	let seasonId: Int
	let historyEpisode: BangumiHistoryEpisode?
	let routePosition: PlayerRoutePosition?
	let viewModel = BangumiViewModel()
	let episodePresenter = BangumiEpisodePresenter()
	var containerMetrics = PlayerDetailContainerMetrics()
	var canvas = VideoDetailLayoutMetrics.Canvas()
	var dividedStage: VideoDetailLayoutMetrics.DividedViewport?
	var hoverSplit: VideoDetailLayoutMetrics.HoverSplit?
	var effectiveStagePresentation: DetailStagePresentation {
		dividedStage == nil ? stageController.presentation : .stage
	}

	func usesWideLayout(regular: Bool) -> Bool {
		hoverSplit == nil && regular &&
			(dividedStage != nil || containerMetrics.isWideLayout(isRegularWidth: regular))
	}

	@ObservationIgnored private var previousWide: Bool?

	func prepareCommentTransfer(toWide wide: Bool) {
		defer { previousWide = wide }
		guard previousWide == true, !wide else { return }
		if episodePresenter.replies.target != nil || viewModel.commentComposer.isExpanded {
			episodePresenter.openComments()
		}
	}
	let viewportTarget = PlayerViewportTarget()
	let stageSession = PlayerStageSession(display: PlayerGestureDisplay())
	let stageController = DetailStageController()
	let threadLinks = ContentLinkLifetime()
	let presentationScreenID = UUID()
	private(set) var activeSeasonId: Int
	private(set) var episodePicks = 0
	var isDescExpanded = false

	init(seasonId: Int, routePosition: PlayerRoutePosition?, historyEpisode: BangumiHistoryEpisode?) {
		self.seasonId = seasonId
		self.routePosition = routePosition
		self.historyEpisode = historyEpisode
		activeSeasonId = seasonId
	}

	func isActive(_ coordinator: AppCoordinator) -> Bool {
		coordinator.isActivePlayerRoute(.bangumi(seasonId), position: routePosition)
	}

	func presentationContext(_ coordinator: AppCoordinator) -> PlayerScreenPresentationContext? {
		guard isActive(coordinator) else { return nil }
		let source: PlayerPresentationSource? = if let aid = viewModel.currentEpisodeAid,
			let episode = viewModel.selectedEpisode,
			let cid = episode.cid {
			.vod(aid: aid, cid: cid, source: .pgc(epId: episode.id))
		} else {
			nil
		}
		return PlayerViewModel.shared.presentationContext(
			screenID: presentationScreenID, lease: viewModel.playerLease,
			route: .bangumi(seasonId), position: routePosition,
			source: source
		)
	}

	private var activeHistoryEpisode: BangumiHistoryEpisode? {
		activeSeasonId == seasonId ? historyEpisode : nil
	}

	func switchToSeason(_ targetSeasonId: Int) {
		guard targetSeasonId != activeSeasonId else { return }
		episodePresenter.cancel()
		viewModel.clearTransientFeedback()
		isDescExpanded = false
		viewModel.commentComposer.collapse()
		episodePresenter.resetComments(changingSeason: true)
		activeSeasonId = targetSeasonId
	}

	var canDownload: Bool {
		viewModel.season.map { !BatchDownloadSelectionState.items(from: $0).isEmpty } ?? false
	}

	func navigation(_ coordinator: AppCoordinator) -> PlayerPageNavigationActions {
		episodePresenter.navigation(coordinator: coordinator, originalSeason: seasonId, position: routePosition,
									season: activeSeasonId, model: viewModel, canDownload: canDownload)
	}

	func offerBatchDownload() {
		episodePresenter.requestDownload(season: activeSeasonId, source: viewModel)
	}

	func lifecycle(_ coordinator: AppCoordinator) -> BangumiRouteLifecycle {
		var lifecycle = episodePresenter.lifecycle(
			model: viewModel, coordinator: coordinator, position: routePosition,
			originalSeason: seasonId, season: activeSeasonId, history: activeHistoryEpisode,
			onPick: { [weak self] in self?.episodePicks &+= 1 }
		)
		lifecycle.pageState = self
		return lifecycle
	}
}

@Observable
final class BangumiPresentationFlags {
	var ownsTouch = false
	var showsNotice = false
}

@MainActor
final class BangumiRouteController: UIViewController, UIKitCollectionControllable {
	private let page: BangumiDetailPageState
	private var column = BangumiDetailColumn.Host(style: .dark)
	private let lifecycle = BangumiRouteLifecycle.Host()
	private let source = PlayerViewportTarget.Source()
	private let chrome = PlayerDetailChromeController()
	private let backdrop = PlayerAmbientArtworkView()
	private let topSafeAreaBar = UIView()
	private let handoff = NativeShellHandoff()
	private let translation = SystemTranslationHostController()
	private var input: NativeRouteInput?
	private let routeBinder = ObservationBinder<RouteSnapshot?>()
	private var applyGeneration = 0
	private var active = true
	private var fullscreen = false
	private var usesDarkStatusBar = false
	private var showsBlackTopSafeArea = false
	private var picks = 0

	private struct RouteSnapshot {
		let input: NativeRouteInput
		let env: AppServiceEnvironment
		let layout: BangumiRouteLifecycle.Host.PageLayout
		let detail: BangumiDetailColumn
		let animate: Bool
		let stage: PlayerViewportController.Configuration?
		let covered: Bool
		let isSceneFullscreen: Bool
		let notice: Bool
		let lifecycleHost: BangumiRouteLifecycle
		let presentationContext: PlayerScreenPresentationContext?
		let navActions: PlayerPageNavigationActions?
		let backdropSource: PlayerAmbientSource?
		let handoffTarget: HandoffTarget?
		let episodePicks: Int
	}

	init(seasonID: Int, episode: BangumiHistoryEpisode?, position: PlayerRoutePosition?) {
		page = BangumiDetailPageState(seasonId: seasonID, routePosition: position, historyEpisode: episode)
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError() }
	override var prefersStatusBarHidden: Bool {
		fullscreen || DuoAdaptiveStatusBarController.shared.hidesStatus(for: self)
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
		view.addSubview(backdrop)
		topSafeAreaBar.backgroundColor = .black
		topSafeAreaBar.isUserInteractionEnabled = false
		topSafeAreaBar.accessibilityElementsHidden = true
		topSafeAreaBar.isHidden = true
		view.addSubview(topSafeAreaBar)
		translation.view.isUserInteractionEnabled = false
		translation.view.accessibilityElementsHidden = true
		for child: UIViewController in [column, lifecycle, translation] {
			addChild(child)
			view.addSubview(child.view)
			child.didMove(toParent: self)
		}
		translation.view.frame = .zero
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (owner: BangumiRouteController, _: UITraitCollection) in
			owner.refresh()
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		DuoAdaptiveStatusBarController.shared.refresh(host: self)
		backdrop.frame = view.bounds
		let top = fullscreen ? 0 : view.safeAreaInsets.top
		let pane = fullscreen ? nil : VideoDetailLayoutMetrics.singlePane(in: view, division: view.activeDivision)
		let frame = pane ?? view.bounds
		topSafeAreaBar.isHidden = !showsBlackTopSafeArea || top <= 0
		if !topSafeAreaBar.isHidden {
			topSafeAreaBar.frame = CGRect(x: frame.minX, y: 0, width: frame.width, height: top)
		}
		column.view.frame = frame.inset(by: UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0))
		lifecycle.view.frame = frame
		column.view.clipsToBounds = pane != nil
		lifecycle.view.clipsToBounds = pane != nil
	}

	private var boundInWindow = false

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		resumeRouteObservation()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		DuoAdaptiveStatusBarController.shared.register(host: self)
		resumeRouteObservation()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		boundInWindow = false
		routeBinder.suspend()
		DuoAdaptiveStatusBarController.shared.unregister(host: self)
		handoff.detach()
		if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
			Task { @MainActor [weak self] in
				guard let self, self.parent == nil, self.viewIfLoaded?.window == nil else { return }
				self.tearDown()
			}
		}
	}

	func bind(_ input: NativeRouteInput) {
		self.input = input
		loadViewIfNeeded()
		if column.parent == nil {
			// dismantle() permanently removes the slot probe and scroll delegate.
			column = BangumiDetailColumn.Host(style: .dark)
			addChild(column)
			view.insertSubview(column.view, belowSubview: lifecycle.view)
			column.didMove(toParent: self)
			view.setNeedsLayout()
		}
		refresh()
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard active != environment.isActive else { return }
		active = environment.isActive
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
		env.colorScheme = resolvedSurface.colorScheme
		env.appSurface = resolvedSurface.surface
		let coordinator = input.coordinator
		let motion = input.motion
		let player = PlayerViewModel.shared
		let config = BangumiPageConfiguration(pageState: page, stageEnvironment: env,
			coordinator: coordinator, sizeClass: traitCollection.horizontalSizeClass == .regular ? .regular : .compact,
			motion: motion)
		page.prepareCommentTransfer(toWide: config.isWideLayout)
		let layout = BangumiRouteLifecycle.Host.pageLayout(page, wide: config.isWideLayout)
		let detail = config.column(layout)
		let animate = active && view.window != nil && !motion.reducesGeometry
		let stage: PlayerViewportController.Configuration? = detail.mode == .live
			? page.makeStageConfiguration(layout: layout, coordinator: coordinator,
										  environment: env, motion: motion)
			: nil
		let ownsScene = player.matchesScene(env.appSceneID)
		let covered = ownsScene && player.isFullscreenPresentationActive
		let isSceneFullscreen = ownsScene && player.isFullscreen
		let notice = active && page.isActive(coordinator) && !covered && config.showsNotice
		let lifecycleHost = config.bangumiRouteLifecycle(layout)
		let presentationContext = active ? page.presentationContext(coordinator) : nil
		let navActions = presentationContext == nil ? nil : page.navigation(coordinator)
		let artwork = CinematicBackdrop(coverURL: page.placeholderCoverURL, player: player,
			ownerLease: page.viewModel.playerLease, isRouteActive: page.isActive(coordinator))
		let backdropSource = artwork.sourceForDisplay
		let handoffTarget = active && view.window != nil ? config.handoffTarget : nil
		let episodePicks = page.episodePicks
		return RouteSnapshot(
			input: input,
			env: env,
			layout: layout,
			detail: detail,
			animate: animate,
			stage: stage,
			covered: covered,
			isSceneFullscreen: isSceneFullscreen,
			notice: notice,
			lifecycleHost: lifecycleHost,
			presentationContext: presentationContext,
			navActions: navActions,
			backdropSource: backdropSource,
			handoffTarget: handoffTarget,
			episodePicks: episodePicks
		)
	}

	private func applyRouteSnapshot(_ snapshot: RouteSnapshot) {
		boundInWindow = view.window != nil
		applyGeneration &+= 1
		let token = applyGeneration
		let input = snapshot.input
		let env = snapshot.env
		let coordinator = input.coordinator
		let layout = snapshot.layout
		let detail = snapshot.detail
		let animate = snapshot.animate
		let covered = snapshot.covered
		let isSceneFullscreen = snapshot.isSceneFullscreen
		let isLight = env.colorScheme == .light
		let cinematic = env.appSurface == .cinematic
		let wide = detail.state.presentation != nil
		overrideUserInterfaceStyle = isLight ? .light : .dark
		view.backgroundColor = isLight ? .systemBackground : .black
		showsBlackTopSafeArea = isLight && !wide && !isSceneFullscreen
		topSafeAreaBar.isHidden = !showsBlackTopSafeArea || isSceneFullscreen || view.safeAreaInsets.top <= 0
		column.update(detail.state, viewport: detail.viewport, actions: detail.actions,
					  target: detail.target, mode: detail.mode, navigation: detail.navigation,
					  style: isLight ? .light : .dark, cinematic: cinematic, reduced: env.effectiveReduceTransparency,
					  animated: animate, duration: animate ? 0.2 : 0)
		if let stage = snapshot.stage {
			page.bindStage(source, stage: stage, environment: env, animated: animate,
						   disablesAnimations: !animate)
			translation.update(configuration: stage, immersive: false, sceneID: env.appSceneID,
							   admits: { stage.input.active && !stage.input.casting })
			isModalInPresentation = stage.ownsTouch
		} else {
			source.disconnect()
			translation.clear()
			isModalInPresentation = false
		}
		if let flags = input.bangumiFlags {
			let notice = snapshot.notice
			let ownsTouch = isModalInPresentation
			Task { @MainActor [weak self] in
				guard self?.applyGeneration == token else { return }
				if flags.ownsTouch != ownsTouch { flags.ownsTouch = ownsTouch }
				if flags.showsNotice != notice { flags.showsNotice = notice }
			}
		}
		lifecycle.bind(snapshot.lifecycleHost) { overlay, host in
			overlay.applyNative(host, environment: env)
		}
		column.view.isUserInteractionEnabled = !covered
		column.view.accessibilityElementsHidden = covered
		lifecycle.view.isUserInteractionEnabled = !covered
		lifecycle.view.accessibilityElementsHidden = covered
		let nextDarkStatus = isLight && wide && !isSceneFullscreen
		if fullscreen != isSceneFullscreen || usesDarkStatusBar != nextDarkStatus {
			fullscreen = isSceneFullscreen
			usesDarkStatusBar = nextDarkStatus
			setNeedsStatusBarAppearanceUpdate()
			view.setNeedsLayout()
		}
		if let context = snapshot.presentationContext, let actions = snapshot.navActions {
			chrome.attach(to: self)
			chrome.update(.init(presentation: context, navigation: coordinator, sceneID: env.appSceneID,
								fullscreen: fullscreen, presentationActive: covered,
								actions: actions))
		} else { chrome.detach() }
		backdrop.isHidden = !cinematic || snapshot.backdropSource == nil
		backdrop.showBackdrop(source: cinematic ? snapshot.backdropSource : nil,
			style: .cinematic(safeTop: view.safeAreaInsets.top, playerHeight: layout.size.height),
			animateChanges: animate, reduceTransparency: env.effectiveReduceTransparency,
			increasedContrast: env.effectiveColorSchemeContrast == .increased, reduceMotion: env.effectiveReduceMotion)
		handoff.update(snapshot.handoffTarget, on: self)
		if picks != snapshot.episodePicks {
			picks = snapshot.episodePicks
			if active { UISelectionFeedbackGenerator().selectionChanged() }
		}
	}

	func tearDown() {
		guard input != nil else { return }
		input = nil
		applyGeneration &+= 1
		routeBinder.stop()
		handoff.detach()
		chrome.detach()
		lifecycle.detach()
		source.disconnect()
		column.willMove(toParent: nil)
		column.dismantle()
		column.view.removeFromSuperview()
		column.removeFromParent()
		isModalInPresentation = false
		backdrop.detach()
		translation.clear()
	}
}

private extension BangumiStageOverlay {
	func applyNative(_ host: BangumiRouteLifecycle.Host, environment: AppServiceEnvironment) {
		let view = host.stage
		view.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
		view.setBannerColumn(wide ? geometry : nil)
		let composer = model.commentComposer
		let intercept = panelVisible && composer.isExpanded
			&& presenter.replies.target == nil
		view.setDismissAction(intercept ? { composer.collapse() } : nil)

		let episode = (model.showContinueBanner && (wide || !presenter.comments.isPresented)) ? model.resumeEpisode : nil
		if let episode {
			let id = episode.id
			view.banner.configure(title: episode.displayTitle, cinematic: environment.appSurface == .cinematic,
								  reduced: environment.effectiveReduceTransparency,
								  onResume: { presenter.perform(.resume(id), season: season, source: model) },
								  onDismiss: {
									  guard model.resumeEpisode?.id == id else { return }
									  model.dismissContinueBanner()
								  })
		} else {
			view.banner.detach()
		}
		let stack = comments.map {
			CommentReplyStack(
				content: $0, reducesMotion: reduceMotion,
				environment: context.feed.environment(environment, coordinator: context.coordinator),
				parentLink: environment.contentLinkContext, defersLinks: environment.contentLinkDefersToParent,
				threadLinks: links, presentsThreadUndo: true
			)
		}
		if wide, let stack {
			let navigation = host.mountReplies()
			DetailCompanionPanel.style(view.panel,
										  cinematic: environment.appSurface == .cinematic,
										  reduced: environment.effectiveReduceTransparency)
			navigation.apply(stack)
		} else {
			host.updateCompactComments(top: drawerTop, stack: stack, reduceMotion: reduceMotion)
		}
		view.showToast(model.visibleToast, reduceMotion: reduceMotion)
		let bannerVisible = episode != nil
		let nextPanel = BangumiRouteLifecycle.Host.PanelLayoutKey(
			width: geometry.panelWidth, visible: panelVisible, docked: docked
		)
		let panelChanged = host.lastPanelLayout != nextPanel
		let bannerChanged = host.lastBannerVisible != bannerVisible
		guard panelChanged || bannerChanged else { return }
		host.lastPanelLayout = nextPanel
		host.lastBannerVisible = bannerVisible
		view.setNeedsLayout()
		if view.window != nil {
			view.layoutIfNeeded()
		}
		if bannerChanged {
			view.transitionBanner(visible: bannerVisible, reduceMotion: reduceMotion)
		}
		guard panelChanged else { return }
		let duration: TimeInterval = (reduceMotion || view.window == nil) ? 0 : 0.22
		if duration > 0 {
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { [self] in
				view.placePanel(width: geometry.panelWidth, visible: panelVisible,
								docked: docked, reduceMotion: reduceMotion)
				view.layoutIfNeeded()
			}
		} else {
			view.placePanel(width: geometry.panelWidth, visible: panelVisible,
							docked: docked, reduceMotion: reduceMotion)
			if view.window != nil {
				view.layoutIfNeeded()
			}
		}
	}
}

@MainActor
private struct BangumiPageConfiguration {
	let pageState: BangumiDetailPageState
	let stageEnvironment: AppServiceEnvironment
	let coordinator: AppCoordinator
	let sizeClass: UserInterfaceSizeClass?
	let motion: AppMotionPreferences
	private var reduceTransparency: Bool { stageEnvironment.effectiveReduceTransparency }
	private var commentContext: CommentPresentationContext.Values {
		.init(coordinator: coordinator, reducesMotion: motion.reducesGeometry, feed: CommentFeedContext())
	}
	private var viewModel: BangumiViewModel { pageState.viewModel }
	private var activeSeasonId: Int { pageState.activeSeasonId }
	private var episodePresenter: BangumiEpisodePresenter { pageState.episodePresenter }
	private var showThread: CommentThreadTarget? { episodePresenter.replies.target }
	private var commentPresentation: CommentZoomPresentation { episodePresenter.comments }
	private var replyPresentation: CommentZoomPresentation { episodePresenter.replies.presentation }
	private var player: PlayerViewModel { PlayerViewModel.shared }
	var isWideLayout: Bool {
		pageState.usesWideLayout(regular: sizeClass == .regular)
	}
	private var stagePresentation: DetailStagePresentation { pageState.effectiveStagePresentation }
	private var commentsVisible: Bool {
		isWideLayout ? stagePresentation == .stage
			: commentPresentation.isPresented
	}

	private var isActiveBangumiRoute: Bool {
		pageState.isActive(coordinator)
	}

	private var hasInlineExitChrome: Bool {
		guard isActiveBangumiRoute, viewModel.error == nil else { return false }
		return PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
			player: player,
			lease: viewModel.playerLease,
			expectedMode: .vod
		)
	}

	private var playerPageNavigation: PlayerPageNavigationActions {
		pageState.navigation(coordinator)
	}

	private var safeAreaBottom: CGFloat {
		pageState.canvas.bottom
	}

	private var isInlineCommentInputEligible: Bool {
		AuthManager.shared.isLoggedIn && !viewModel.commentsClosed && viewModel.currentCommentSource != nil
			&& viewModel.commentComposer.account == AuthManager.shared.sessionGeneration
	}

	private var showsCommentInput: Bool {
		showThread == nil && isInlineCommentInputEligible
			&& commentsVisible
	}

	var handoffTarget: HandoffTarget? {
		guard isActiveBangumiRoute, activeSeasonId > 0 else { return nil }
		let title = viewModel.season?.title ?? ""
		let epId = viewModel.selectedEpisode?.id ?? viewModel.selectedEpisodeId
		return .bangumi(seasonId: activeSeasonId, epId: epId, title: title)
	}

	var showsNotice: Bool {
		commentsVisible && (!isWideLayout || showThread != nil)
	}

	func bangumiRouteLifecycle(_ layout: BangumiRouteLifecycle.Host.PageLayout) -> BangumiRouteLifecycle {
		var route = pageState.lifecycle(coordinator)
		route.regularWidth = sizeClass == .regular
		route.linkFeedback = ContentLinkFeedback(
			controller: coordinator.contentLinks, scopeID: pageState.threadLinks.id,
			bottomPadding: 0, reducesMotion: motion.reducesGeometry
		)
		route.overlay = BangumiStageOverlay(
			model: viewModel, presenter: episodePresenter, season: activeSeasonId,
			geometry: layout.viewport.geometry, wide: layout.wide,
			presentation: stagePresentation, reduceMotion: motion.reducesGeometry,
			docked: pageState.containerMetrics.isKeyboardDocked,
			drawerTop: pageState.hoverSplit?.contentStartOffset ?? layout.size.height,
			comments: (layout.wide || commentPresentation.isPresented)
				? commentReplyRegion(isWide: layout.wide) : nil,
			context: commentContext, links: pageState.threadLinks
		)
		return route
	}

	// MARK: - Layout (the VOD detail page's structure)


	private var commentSurfaceHeader: CommentSheetListHeader {
		let model = viewModel
		let source = model.currentCommentSource
		return CommentSheetListHeader(
			total: model.commentTotal,
			sortSelection: model.commentsClosed ? nil : model.commentSort,
			anchors: commentPresentation.anchors,
			onSelectSort: { sort in
				guard viewModel === model, model.currentCommentSource == source,
					  let request = model.prepareCommentSort(sort, from: source) else { return }
				model.startCommentRequest(request)
			},
			onClose: closeComments, style: .drawer
		)
	}

	// MARK: - Stage and comment presentation

	private func setStagePresentation(_ next: DetailStagePresentation) {
		guard pageState.dividedStage == nil else { return }
		pageState.stageController.transition(to: next, isWideLayout: isWideLayout, motion: motion)
	}

	private func handleStageScroll(_ offset: CGFloat) {
		guard pageState.dividedStage == nil else { return }
		pageState.stageController.handleScroll(
			offset: offset,
			isWideLayout: isWideLayout,
			motion: motion,
			logTag: "BangumiStage"
		)
	}

	private func openComments() {
		if isWideLayout { setStagePresentation(.stage) }
		episodePresenter.openComments(for: viewModel)
	}

	private func closeComments() {
		episodePresenter.closeComments(for: viewModel)
	}

	private func closeCommentThread() {
		episodePresenter.closeThread()
	}

	private func commentReplyRegion(isWide: Bool) -> CommentReplyContent {
		let target = showThread
		let season = activeSeasonId
		let source = viewModel.currentCommentSource
		return CommentReplyContent(
			presentation: replyPresentation,
			root: commentsSection(isWide: isWide),
			destination: target.map { target in
				CommentReplyDestination(
					target: target, header: .init(isWideLayout: isWide, anchors: replyPresentation.anchors,
												 onBack: closeCommentThread, onClose: closeComments),
					retainedStore: viewModel.threadStore(for: target),
					isCurrent: {
						isActiveBangumiRoute && activeSeasonId == season && source?.aid == target.oid
							&& viewModel.currentCommentSource == source
							&& replyPresentation.isPresented && showThread?.id == target.id
					}
				)
			},
			ownsKeyboardSafeArea: !isWide,
			onDismissed: { episodePresenter.replies.finishDismissal(target?.id) }
		)
	}

	// MARK: - Column

	func column(_ layout: BangumiRouteLifecycle.Host.PageLayout) -> BangumiDetailColumn {
		let season = activeSeasonId
		let presentation = layout.wide ? stagePresentation : nil
		let page = BangumiEpisodePageState(mainEpisodes: viewModel.season?.episodes ?? [],
			extraSections: viewModel.extraSections, selectedEpisodeId: viewModel.selectedEpisodeId)
		let state = BangumiDetailColumnState(model: viewModel, seasonID: season, presentation: presentation,
			loggedIn: AuthManager.shared.isLoggedIn, canDownload: pageState.canDownload,
			expanded: pageState.isDescExpanded, episodes: page)
		let actions = BangumiDetailColumn.Actions(
			onOffset: handleStageScroll,
			onHeroHeight: { pageState.stageController.updateHeroBarHeight($0) },
			onSeason: pageState.switchToSeason,
			onEpisodes: { episodePresenter.open(season: season, source: viewModel) },
			onDownload: pageState.offerBatchDownload,
			onComments: openComments,
			onRetry: { episodePresenter.perform(.retry, season: season, source: viewModel) },
			onToggleSynopsis: { pageState.isDescExpanded.toggle() },
			onFollow: { episodePresenter.perform(.follow, season: season, source: viewModel) },
			onStatus: { episodePresenter.perform(.status($0), season: season, source: viewModel) },
			onUnfollow: { episodePresenter.perform(.unfollow, season: season, source: viewModel) }
		)
		let radius = layout.radius
		let size = layout.size
		let mode = pageState.surfaceMode(coordinator)
		let navigation = PlayerDetailInlineNavigationOverlay(
			player: player, isActiveRoute: isActiveBangumiRoute,
			hasInlineExitChrome: { hasInlineExitChrome }, scrimHeight: size.height,
			cornerRadius: radius, actions: playerPageNavigation)
		return BangumiDetailColumn(state: state, viewport: layout.viewport, actions: actions,
								   target: pageState.viewportTarget, mode: mode, navigation: navigation)
	}

	// MARK: - Comments (keyed to the playing episode)

	private func commentsSection(isWide: Bool) -> CommentReplyRoot {
		let model = viewModel
		let source = model.commentListSource
		let requestSource = model.currentCommentSource
		let receipt = model.commentListReceipt
		let feedItems = commentFeedItems(model: model, source: source)
		let footer = commentFooter(
			model: model,
			requestSource: requestSource,
			receipt: receipt,
			visibleCount: feedItems.count
		)
		let config = UIKitCommentFeedConfiguration(
			headerItems: commentHeaderItems(isWide: isWide, model: model, source: requestSource),
			items: feedItems,
			nativeFooter: footer.native,
			footerFingerprint: footer.fingerprint,
			skeletonCount: isEmptyInitialCommentLoad(model: model) ? 6 : 0,
			showsItemDividers: true,
			dividerLeadingInset: 48,
			itemSpacing: AppSpacing.l,
			headerSpacing: isWide ? AppSpacing.s : 0,
			horizontalInset: AppSpacing.l,
			topInset: AppSpacing.s,
			bottomClearance: (isInlineCommentInputEligible ? 120 : 0) + (isWide ? 0 : safeAreaBottom),
			ignoresBottomSafeArea: false,
			showsScrollIndicators: false,
			keyboardDismissMode: .interactive,
			thresholdOffset: 4,
			onRefresh: {
				guard viewModel === model,
					  let request = model.prepareCommentRefresh(from: requestSource) else { return false }
				await model.performCommentRequest(request)
				return false
			},
			onWillDisplayItemAt: { _ in
				guard viewModel === model,
					  model.currentCommentSource == requestSource,
					  let request = model.prepareMoreComments(from: receipt) else { return }
				model.startCommentRequest(request)
			}
		)
		let season = activeSeasonId
		let episode = model.selectedEpisodeId
		func composer() -> CommentFeedPageController.Composer? {
			guard showsCommentInput else { return nil }
			return model.commentComposer.configuration(
				bezelAware: !isWide, reduceTransparency: reduceTransparency, animated: !motion.reducesGeometry,
				isCurrent: {
					viewModel === model && activeSeasonId == season && model.selectedEpisodeId == episode
						&& requestSource != nil && model.currentCommentSource == requestSource && isInlineCommentInputEligible
				}, isVisible: { showsCommentInput && isWide == isWideLayout }
			) { request in
				var failure: (CommentSendFailure, BiliError?)?
				let rpid = await model.postComment(message: request.message, root: request.target,
												   parent: request.target, pictures: request.pictures) { kind, err in
					failure = (kind, err)
				}
				if rpid != nil { return .accepted }
				if let failure { return .sendFailed(failure.0, failure.1) }
				return .failed(nil)
			}
		}
		return CommentReplyRoot(config: config, header: isWide ? nil : commentSurfaceHeader, composer: composer) {
			source != nil && model.currentCommentSource == source && showThread == nil
		}
	}

	private func commentHeaderItems(
		isWide: Bool,
		model: BangumiViewModel,
		source: BangumiViewModel.CommentListSource?
	) -> [UIKitCommentFeedItem] {
		guard isWide else { return [] }
		let fingerprint = BangumiCommentHeaderFingerprint(
			cinematic: stageEnvironment.appSurface == .cinematic,
			commentTotal: model.commentTotal,
			commentsClosed: model.commentsClosed,
			commentSort: model.commentSort,
			sourceAid: source?.aid,
			sourceRevision: source?.revision
		)
		return [
			UIKitCommentFeedItem(
				id: "bangumi-comment-header",
				fingerprint: fingerprint,
				nativeView: {
					DetailCommentChrome.header(
						total: fingerprint.commentTotal,
						selection: fingerprint.commentsClosed ? nil : fingerprint.commentSort,
						cinematic: fingerprint.cinematic, isSeason: true
					) { sort in
						guard viewModel === model, model.currentCommentSource == source,
							  let request = model.prepareCommentSort(sort, from: source) else { return }
						model.startCommentRequest(request)
					}
				}
			)
		]
	}

	private func isEmptyInitialCommentLoad(model: BangumiViewModel) -> Bool {
		if model.season == nil {
			return model.isLoading || model.error == nil
		}
		return !model.commentsClosed && model.comments.isEmpty
			&& (model.isLoadingComments
				|| (!model.commentFeedback.hasLoaded && model.commentFeedback.failure == nil && model.isLoading))
	}

	private func commentFeedItems(
		model: BangumiViewModel,
		source: BangumiViewModel.CommentListSource?
	) -> [UIKitCommentFeedItem] {
		guard model.season != nil, !model.commentsClosed else { return [] }
		let extra = AnyHashableSendable(BangumiCommentRowFingerprint(
			sourceAid: source?.aid,
			sourceRevision: source?.revision,
			sort: model.commentSort
		))
		let visibleComments = CommentDisplayPipeline.visibleComments(from: model.comments, upMid: nil)
		return visibleComments.map { comment in
			UIKitCommentFeedItem(comment: comment, extraFingerprint: extra, nativeRow: {
				commentRow(comment, source: source)
			})
		}
	}

	private func commentFooter(
		model: BangumiViewModel,
		requestSource: BangumiViewModel.CommentListSource?,
		receipt: BangumiViewModel.CommentListReceipt?,
		visibleCount: Int
	) -> (native: (@MainActor () -> UIView)?, fingerprint: AnyHashableSendable?) {
		if model.season == nil {
			guard let error = model.error, !model.isLoading else { return (nil, nil) }
			let seasonID = activeSeasonId
			return ({
				DetailCommentChrome.unavailable(
					title: String(localized: "Couldn't Load"), message: error,
					symbol: "exclamationmark.triangle", retryable: true
				) {
					guard viewModel === model, activeSeasonId == seasonID, model.season == nil,
						  !model.isLoading, model.error == error else { return }
					episodePresenter.perform(.retry, season: seasonID, source: model)
				}
			}, AnyHashableSendable(BangumiCommentFooterFingerprint.seasonError(seasonID, error)))
		}
		if model.commentsClosed {
			return ({ CommentLoadFeedbackView.closed(top: 58) }, AnyHashableSendable(BangumiCommentFooterFingerprint.closed))
		}
		if isEmptyInitialCommentLoad(model: model) { return (nil, nil) }
		let needsFilterMore = CommentDisplayPipeline.shouldShowFilterLoadMore(
			rawCount: model.comments.count,
			visibleCount: visibleCount,
			closed: model.commentsClosed,
			hasMore: model.commentsHaveMore,
			isLoading: model.isLoadingComments
		) && receipt != nil
		if !model.isLoadingComments, model.commentFeedback.failure == nil, !model.comments.isEmpty, !needsFilterMore {
			if visibleCount == 0 {
				return (
					{ CommentLoadFeedbackView.closed("No visible comments", symbol: "line.3.horizontal.decrease.circle", top: 76) },
					AnyHashableSendable(BangumiCommentFooterFingerprint.filteredEmpty)
				)
			}
			return (nil, nil)
		}
		let feedbackView = CommentLoadFeedbackView(
			feedback: model.commentFeedback,
			isLoading: model.isLoadingComments,
			isEmpty: model.comments.isEmpty,
			hasMore: model.commentsHaveMore,
			showsMoreButton: needsFilterMore
		) {
			guard viewModel === model else { return }
			let liveSource = model.currentCommentSource
			let liveReceipt = model.commentListReceipt
			if needsFilterMore, let request = model.prepareMoreComments(from: liveReceipt) {
				model.startCommentRequest(request)
			} else {
				model.retryComments(source: liveSource, receipt: liveReceipt)
			}
		}
		let fingerprint = BangumiCommentFooterFingerprint.feedback(
			hasLoaded: model.commentFeedback.hasLoaded,
			failureCode: BangumiCommentFooterFingerprint.failureCode(model.commentFeedback.failure),
			isLoading: model.isLoadingComments,
			isEmpty: model.comments.isEmpty,
			hasMore: model.commentsHaveMore,
			showsMoreButton: needsFilterMore,
			sourceAid: requestSource?.aid,
			sourceRevision: requestSource?.revision,
			receiptLineage: receipt?.lineage
		)
		return ({ feedbackView.makeView() }, AnyHashableSendable(fingerprint))
	}

	private func commentRow(
		_ comment: CommentResult.CommentItem,
		source: BangumiViewModel.CommentListSource?
	) -> CommentRowView {
		let model = viewModel
		let account = BangumiPreviewAccount.current
		let season = activeSeasonId
		let current = {
			isActiveBangumiRoute && activeSeasonId == season && viewModel === model
				&& model.season?.seasonId == season && model.currentCommentSource == source
		}
		return CommentRowView(
			comment: comment,
			upMid: nil,
			onReply: { target in
				guard current(), showsCommentInput, model.admitsComment(target, from: source) else { return }
				model.commentComposer.open(replyingTo: target)
			},
			onViewThread: { root in
				guard current(), model.admitsComment(root, from: source) else { return }
				let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root)
				presentCommentThread(target)
			},
			onOpenReply: { root, rpid in
				guard current(), model.admitsComment(root, from: source) else { return }
				let target = CommentThreadTarget(
					oid: source?.aid ?? 0, type: 1, root: root, highlightRpid: rpid
				)
				presentCommentThread(target)
			},
			onImageTap: { item in
				guard model.admitsComment(comment, from: source) else { return }
				episodePresenter.showPreview(item, source: model, account: account)
			},
			onDelete: {
				guard model.admitsComment(comment, from: source) else { return }
				model.removeComment(rpid: comment.rpid)
				model.showToast(String(localized: "Comment deleted"), style: .success)
			}
		)
	}

	private func presentCommentThread(_ target: CommentThreadTarget) {
		coordinator.contentLinks.cancel()
		viewModel.commentComposer.collapse()
		episodePresenter.openThread(target)
	}
}

private struct BangumiCommentHeaderFingerprint: Hashable, Sendable {
	let cinematic: Bool
	let commentTotal: Int
	let commentsClosed: Bool
	let commentSort: CommentSort
	let sourceAid: Int?
	let sourceRevision: UInt64?
}

private struct BangumiCommentRowFingerprint: Hashable, Sendable {
	let sourceAid: Int?
	let sourceRevision: UInt64?
	let sort: CommentSort
}

private enum BangumiCommentFooterFingerprint: Hashable, Sendable {
	case seasonError(Int, String)
	case closed
	case filteredEmpty
	case feedback(
		hasLoaded: Bool,
		failureCode: Int?,
		isLoading: Bool,
		isEmpty: Bool,
		hasMore: Bool,
		showsMoreButton: Bool,
		sourceAid: Int?,
		sourceRevision: UInt64?,
		receiptLineage: UUID?
	)

	static func failureCode(_ failure: CommentLoadFeedback.Failure?) -> Int? {
		switch failure {
		case nil: nil
		case .initial: 0
		case .refresh: 1
		case .pagination: 2
		}
	}
}

@MainActor
struct BangumiRouteLifecycle {
	let source: AnyObject
	let readActivation: @MainActor () -> BangumiActivationTaskID
	let readAccount: @MainActor () -> AnyHashable
	let onAccount: @MainActor () -> Void
	let onDepart: @MainActor () -> Void
	let onActivate: @MainActor () async -> Void
	let onDisappearAction: @MainActor () -> Void
	var pageState: BangumiDetailPageState? = nil
	var feedbackModel: BangumiViewModel? = nil
	var episodePresenter: BangumiEpisodePresenter? = nil
	var onEpisode: @MainActor (PGCSeasonInfo.Episode) -> Void = { _ in }
	var playback: BangumiPlayerSync? = nil
	var overlay: BangumiStageOverlay? = nil
	var linkFeedback: ContentLinkFeedback? = nil
	var downloadFeed = BatchDownloadFeed()
	var regularWidth = false

	final class Host: UIViewController {
		struct PageLayout {
			let wide: Bool
			let size: CGSize
			let radius: CGFloat
			let aspectKey: Int?
			let viewport: BangumiDetailColumn.Viewport
		}

		static func pageLayout(_ state: BangumiDetailPageState, wide: Bool) -> PageLayout {
			let metrics = state.containerMetrics
			let containerWidth = metrics.containerWidth
			let divided = wide ? state.dividedStage : nil
			let geometry = divided?.geometry ?? state.canvas.geometry(
				for: state.stageController, width: metrics.pageWidth, height: metrics.restingHeight
			)
			let player = PlayerViewModel.shared
			let viewModel = state.viewModel
			let playerShapeIsCurrent: Bool = {
				guard let aid = viewModel.currentEpisodeAid,
					  let episode = viewModel.selectedEpisode,
					  let cid = episode.cid else { return false }
				return player.isCurrentPresentationSource(
					lease: viewModel.playerLease, source: .vod(aid: aid, cid: cid, source: .pgc(epId: episode.id))
				)
			}()
			let effectiveInlineAspectRatio = playerShapeIsCurrent
				? DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) : nil
			let coverMode = PlayerStagePreferences.shared.snapshot.duoCoverPlayerMode
			let coverInsets = wide
				? .zero
				: state.canvas.coverPlayerInsets(bleedRatio: coverMode.bleedRatio)
			let usesSideRail = !wide && state.hoverSplit == nil && state.canvas.usesCoverSideRail(mode: coverMode)
			let compactInlineWidth = max(0, containerWidth - coverInsets.left - coverInsets.right)
			let playerVideoHeight: CGFloat = {
				if wide { return geometry.playerSize.height }
				if let hover = state.hoverSplit { return hover.playerHeight }
				let fallbackBounds = WindowMetricsFallback.currentBounds
				let base = compactInlineWidth > 0
					? compactInlineWidth
					: min(fallbackBounds.width, fallbackBounds.height)
				let isPortraitFallback = DeviceCapability.usesCompactPortraitVideoFraming
					&& playerShapeIsCurrent && player.isPortraitContent
				if playerShapeIsCurrent && player.inlineCondensed {
					return DetailPlayerGeometry.dynamicInlineVideoHeight(
						containerWidth: base,
						primaryColumnWidth: nil,
						containerHeight: metrics.restingHeight,
						topSafeArea: state.canvas.top,
						videoAspectRatio: effectiveInlineAspectRatio,
						isPortraitFallback: isPortraitFallback,
						isManuallyCondensed: true,
						isManualLockActive: true
					)
				}
				return DetailPlayerGeometry.expandedVideoHeight(
					containerWidth: base,
					primaryColumnWidth: nil,
					containerHeight: metrics.restingHeight,
					topSafeArea: state.canvas.top,
					videoAspectRatio: effectiveInlineAspectRatio,
					isPortraitFallback: isPortraitFallback
				)
			}()

			let playerAreaHeight = (!wide ? state.hoverSplit?.contentStartOffset : nil)
				?? DetailPlayerGeometry.pinnedHeaderHeight(
					videoHeight: playerVideoHeight, isFullscreen: false
				)
			return PageLayout(
				wide: wide,
				size: CGSize(width: wide ? geometry.playerSize.width : compactInlineWidth, height: playerVideoHeight),
				radius: wide ? DetailStageLayout.playerCornerRadius : 0,
				aspectKey: effectiveInlineAspectRatio.map { Int(($0 * 100).rounded()) },
				viewport: .init(
					playerAreaHeight: playerAreaHeight, geometry: geometry,
					restingHeight: metrics.restingHeight, bottomSafeArea: state.canvas.bottom,
					commentsPresented: !wide && state.episodePresenter.comments.isPresented,
					compactPlayerInsets: coverInsets,
					usesCoverSideRail: usesSideRail
				)
			)
		}

		struct PanelLayoutKey: Equatable {
			let width: CGFloat
			let visible: Bool
			let docked: Bool
		}

		let stage = BangumiStageOverlayView()
		var lastPanelLayout: PanelLayoutKey?
		var lastBannerVisible: Bool?
		private var linkPage: ContentLinkFeedbackController?

		func updateLinkFeedback(_ feedback: ContentLinkFeedback?) {
			guard let feedback else {
				guard let page = linkPage else { return }
				page.update(nil)
				page.willMove(toParent: nil)
				page.viewIfLoaded?.removeFromSuperview()
				page.removeFromParent()
				linkPage = nil
				return
			}
			if let linkPage {
				linkPage.update(feedback)
				return
			}
			let page = ContentLinkFeedbackController()
			linkPage = page
			addChild(page)
			page.view.frame = stage.bounds
			page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			stage.addSubview(page.view)
			page.didMove(toParent: self)
			page.update(feedback)
		}
		var replies: CommentReplyNavigationController?
		private(set) var drawer: CommentDrawerViewController?
		private var drawerTop: NSLayoutConstraint?

		private var viewportTask: Task<Void, Never>?
		// The stage can leave its window before teardown or while fullscreen covers it.
		private weak var owningScene: UIWindowScene?

		override func loadView() {
			view = stage
			stage.trackDivisionLayout()
		}

		@objc private func sceneActivated(_ notification: Notification) {
			guard let scene = notification.object as? UIWindowScene, scene === stage.window?.windowScene else { return }
			scheduleViewport()
			observeDownload()
			presentFeedback()
		}

		override func viewDidLayoutSubviews() {
			super.viewDidLayoutSubviews()
			scheduleViewport()
		}

		override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
			super.viewWillTransition(to: size, with: coordinator)
			coordinator.animate(alongsideTransition: nil) { [weak self] _ in
				self?.scheduleViewport()
			}
		}

		private func scheduleViewport() {
			guard client?.pageState != nil, viewportTask == nil else { return }
			viewportTask = Task { @MainActor [weak self] in
				guard !Task.isCancelled, let self else { return }
				viewportTask = nil
				guard let client, let state = client.pageState,
					  let window = stage.window, window.windowScene?.activationState == .foregroundActive,
					  client.readActivation().isActive,
					  !PlayerViewModel.shared.isFullscreenPresentationActive
				else { return }
				let overlap = PlayerDetailMeasurement.keyboardOverlap(in: stage)
				guard let size = VideoDetailViewportView.acceptedSize(stage.bounds.size, window: window.bounds.size)
				else { return }
				var metrics = state.containerMetrics
				let region = stage.activeDivision
				let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: stage.playerSafeInsets,
															   rtl: stage.effectiveUserInterfaceLayoutDirection == .rightToLeft,
															   folding: stage.usesFoldingDetailLayout)
				if state.canvas != canvas { state.canvas = canvas }
				let divided = client.regularWidth ? VideoDetailLayoutMetrics.DividedViewport(view: stage, division: region) : nil
				metrics.update(size: size, isRegularWidth: client.regularWidth, divided: divided != nil)
				let wasWide = state.usesWideLayout(regular: client.regularWidth)
				if state.dividedStage != divided { state.dividedStage = divided }
				let hover = VideoDetailLayoutMetrics.HoverSplit(bounds: stage.bounds, safeArea: stage.safeAreaInsets,
																 division: region)
				if state.hoverSplit != hover { state.hoverSplit = hover }
				let wide = hover == nil && (divided != nil || metrics.isWideLayout(isRegularWidth: client.regularWidth))
				if wide && divided == nil && !wasWide && state.episodePresenter.comments.isPresented {
					state.stageController.transition(to: .stage, isWideLayout: true, motion: .current)
				}
				metrics.updateKeyboardDocked(wide && overlap > 40)
				if metrics != state.containerMetrics { state.containerMetrics = metrics }
			}
		}

		func updateCompactComments(top: CGFloat, stack: CommentReplyStack?, reduceMotion: Bool) {
			removeReplies()
			guard let presenter = client?.episodePresenter, let model = client?.feedbackModel else { return }
			let intent = presenter.comments
			let shown = intent.isPresented
			guard shown || drawer != nil else { return }
			// Wait for the matching content instead of opening an empty navigation stack.
			guard !shown || stack != nil else { return }
			let current = mountDrawer(top: top)
			current.update(.init(
				presentation: intent, isPresented: shown,
				allowsInteractiveDismissal: presenter.replies.target == nil,
				reducesMotion: reduceMotion, interfaceStyle: stage.overrideUserInterfaceStyle,
				onPresentationChanged: { _ in },
				onDismissed: { [weak self, weak current, weak presenter, weak model] in
					guard let self, let current, self.drawer === current,
						  let presenter, self.client?.episodePresenter === presenter,
						  let model, self.client?.feedbackModel === model,
						  !presenter.comments.isPresented else { return }
					model.commentComposer.collapse()
					presenter.commentsDismissed()
				}
			), stack: shown ? stack : nil)
		}

		func mountDrawer(top: CGFloat) -> CommentDrawerViewController {
			if let drawer {
				drawerTop?.constant = top
				return drawer
			}
			removeReplies()
			let controller = CommentDrawerViewController()
			addChild(controller)
			let content = controller.view!
			content.clipsToBounds = true
			content.translatesAutoresizingMaskIntoConstraints = false
			stage.insertSubview(content, belowSubview: stage.banner)
			let inset = content.topAnchor.constraint(equalTo: stage.safeAreaLayoutGuide.topAnchor, constant: top)
			let leadingAnchor = stage.isDuoCoverDisplay ? stage.leadingAnchor : stage.safeAreaLayoutGuide.leadingAnchor
			let trailingAnchor = stage.isDuoCoverDisplay ? stage.trailingAnchor : stage.safeAreaLayoutGuide.trailingAnchor
			NSLayoutConstraint.activate([
				inset, content.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
				content.leadingAnchor.constraint(equalTo: leadingAnchor),
				content.trailingAnchor.constraint(equalTo: trailingAnchor)
			])
			drawerTop = inset
			drawer = controller
			controller.didMove(toParent: self)
			stage.layoutIfNeeded()
			return controller
		}

		func removeDrawer() {
			guard let drawer else { return }
			self.drawer = nil
			drawer.willMove(toParent: nil)
			drawer.teardown()
			drawer.viewIfLoaded?.removeFromSuperview()
			drawer.removeFromParent()
			drawerTop = nil
		}

		func mountReplies() -> CommentReplyNavigationController {
			removeDrawer()
			if let replies { return replies }
			let navigation = CommentReplyNavigationController()
			navigation.usesPanelWidth = true
			addChild(navigation)
			stage.panel.isHidden = false
			DetailCompanionPanel.embed(navigation.view, in: stage.panel)
			navigation.didMove(toParent: self)
			replies = navigation
			return navigation
		}

		func removeReplies() {
			guard let replies else { return }
			stage.panel.endEditing(true)
			replies.willMove(toParent: nil)
			replies.retire()
			replies.viewIfLoaded?.removeFromSuperview()
			replies.removeFromParent()
			self.replies = nil
			stage.panel.isHidden = true
		}
		fileprivate(set) var client: BangumiRouteLifecycle?
		private let playbackObserver = BangumiPlayerSync.Observer()
		private var visible = false
		private var previous: BangumiActivationTaskID?
		private var account: AnyHashable?
		private var activation: Task<Void, Never>?
		private weak var feedbackAlert: UIAlertController?

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			owningScene = stage.window?.windowScene ?? owningScene
			scheduleViewport()
			observeDownload()
			presentFeedback()
		}

		func presentFeedback() {
			guard visible, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive, let client,
				  client.readActivation().isActive, let model = client.feedbackModel,
				  let feedback = BangumiErrorAlert.resolve(
					toast: model.toast, error: model.error, hasEpisodes: !model.allEpisodes.isEmpty
				  ) else { return }
			if let feedbackAlert, !feedbackAlert.isBeingDismissed { return }
			if let transition = transitionCoordinator {
				let registered = transition.animate(alongsideTransition: nil) { [weak self] _ in
					DispatchQueue.main.async { [weak self] in self?.presentFeedback() }
				}
				if registered { return }
			}
			var ancestor: UIViewController? = self
			while let controller = ancestor {
				if let modal = controller.presentedViewController {
					if modal.isBeingDismissed {
						modal.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
							if !context.isCancelled { self?.presentFeedback() }
						}
					}
					return
				}
				ancestor = controller.parent
			}
			let title: String
			let message: String
			switch feedback {
			case .operation(let text):
				title = String(localized: "Operation Failed")
				message = text
			case .episode(let text):
				title = String(localized: "Unavailable")
				message = text
			}
			let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
			alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self] _ in
				DispatchQueue.main.async { self?.presentFeedback() }
			})
			present(alert, animated: true)
			guard alert.presentingViewController != nil else { return }
			feedbackAlert = alert
			switch feedback {
			case .operation: model.toast = nil
			case .episode: model.error = nil
			}
		}
		private var generation = 0

		override func viewWillAppear(_ animated: Bool) {
			super.viewWillAppear(animated)
			owningScene = stage.window?.windowScene ?? owningScene
			guard !visible else { return }
			visible = true
			observe()
		}

		override func viewDidDisappear(_ animated: Bool) {
			super.viewDidDisappear(animated)
			// Presenting fullscreen must not release the active inline owner.
			guard client?.readActivation().isActive != true else { return }
			stop()
		}

		func bind(_ next: BangumiRouteLifecycle,
				  updateOverlay: @MainActor (BangumiStageOverlay, Host) -> Void = { _, _ in }) {
			if let client, client.source !== next.source || client.episodePresenter !== next.episodePresenter {
				let resume = visible
				detach()
				visible = resume
			}
			if client == nil {
				NotificationCenter.default.addObserver(self, selector: #selector(sceneActivated(_:)),
					name: UIScene.didActivateNotification, object: nil)
			}
			client = next
			scheduleViewport()
			if let playback = next.playback {
				playbackObserver.bind(playback)
			} else {
				playbackObserver.detach()
			}
			next.episodePresenter?.bind(self, client: next)
			// The presenter captures season and history when SwiftUI binds the client.
			if visible, previous != next.readActivation() {
				scheduleRefresh()
			}
			if let overlay = next.overlay {
				updateOverlay(overlay, self)
			} else {
				removeDrawer()
				removeReplies()
				stage.setDismissAction(nil)
			}
			updateLinkFeedback(next.linkFeedback)
		}

		func detach() {
			NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
			viewportTask?.cancel()
			viewportTask = nil
			updateLinkFeedback(nil)
			removeDrawer()
			removeReplies()
			stage.setDismissAction(nil)
			stage.banner.detach()
			stage.showToast(nil, reduceMotion: true)
			playbackObserver.detach()
			client?.episodePresenter?.unbind(self)
			stop()
			client = nil
		}

		private func stop() {
			guard visible else { return }
			visible = false
			downloadGeneration &+= 1
			client?.episodePresenter?.cancel(from: self)
			feedbackAlert?.dismiss(animated: false)
			feedbackAlert = nil
			generation &+= 1
			activation?.cancel()
			activation = nil
			let departed = previous?.isActive == true && client?.readActivation().isActive == false
			previous = nil
			account = nil
			if departed { client?.onDepart() }
			if let scene = stage.window?.windowScene ?? owningScene,
			   scene.activationState != .foregroundActive { return }
			client?.onDisappearAction()
		}

		private func scheduleRefresh() {
			let token = generation
			Task { @MainActor [weak self] in
				guard let self, generation == token else { return }
				observe()
			}
		}

		private var downloadGeneration = 0

		private func observeDownload() {
			downloadGeneration &+= 1
			guard visible, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
				  let client, client.readActivation().isActive, let presenter = client.episodePresenter else { return }
			let token = downloadGeneration
			let pending = withObservationTracking {
				presenter.requests.presentation.map { ($0.id, client.downloadFeed.inputs(for: $0.items)) }
			} onChange: { [weak self] in
				Task { @MainActor [weak self] in
					guard let self, self.downloadGeneration == token else { return }
					self.observeDownload()
				}
			}
			if let (id, inputs) = pending {
				presenter.showDownload(id, inputs: inputs)
			}
		}

		private func observe() {
			guard visible, let client else { return }
			generation &+= 1
			let token = generation
			let (id, current, selectedSeason) = withObservationTracking {
				if let model = client.feedbackModel {
					_ = model.toast
					if model.error != nil {
						// An episode error becomes presentable once episodes arrive.
						_ = model.allEpisodes.isEmpty
					}
				}
				return (client.readActivation(), client.readAccount(), client.pageState?.activeSeasonId)
			} onChange: { [weak self] in
				Task { @MainActor [weak self] in
					guard let self, self.generation == token else { return }
					self.observe()
				}
			}
			if account != current {
				if account != nil { client.episodePresenter?.dismissPreview(from: self) }
				account = current
				client.onAccount()
			}
			// Observation can fire before the new season's callbacks are bound.
			if id.isActive, let selectedSeason, selectedSeason != id.seasonId {
				activation?.cancel()
				activation = nil
				return
			}
			if previous != id { observeDownload() }
			if id.isActive {
				scheduleViewport()
				presentFeedback()
			}
			guard previous != id || (id.isActive && activation == nil) else { return }
			let wasActive = previous?.isActive == true
			previous = id
			activation?.cancel()
			activation = nil
			guard id.isActive else {
				client.episodePresenter?.cancel(from: self)
				if wasActive { client.onDepart() }
				return
			}
			activation = Task { @MainActor [weak self] in
				guard !Task.isCancelled, let latest = self?.client,
					  latest.readActivation() == id else { return }
				if let state = latest.pageState, state.activeSeasonId != id.seasonId {
					self?.activation = nil
					return
				}
				await latest.onActivate()
			}
		}
	}
}

extension BangumiDetailPageState {
	var placeholderCoverURL: String? {
		let url = viewModel.selectedEpisode?.cover ?? viewModel.season?.cover
		return url?.isEmpty == false ? url : nil
	}

	func surfaceMode(_ coordinator: AppCoordinator) -> VideoDetailSurfaceView.Mode {
		let player = PlayerViewModel.shared
		if isActive(coordinator) {
			return PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: viewModel.playerLease)
				? .hosted : .live
		}
		return player.outgoingRouteStill(for: PlayerViewModel.pgcOwner(activeSeasonId))
			.map(VideoDetailSurfaceView.Mode.still) ?? .cover(placeholderCoverURL)
	}

	func makeStageConfiguration(
		layout: BangumiRouteLifecycle.Host.PageLayout, coordinator: AppCoordinator,
		environment: AppServiceEnvironment, motion: AppMotionPreferences
	) -> PlayerViewportController.Configuration {
		let awaitingManualPlay = viewModel.isAwaitingManualPlay
		let startDeferred: (@MainActor () -> Void)? = awaitingManualPlay ? { @MainActor [weak viewModel] in
			guard let viewModel else { return }
			viewModel.startDeferredPlayback()
		} : nil
		return BangumiPlayerStageInput(
			owner: PlayerViewModel.pgcOwner(activeSeasonId), viewportTarget: viewportTarget,
			pageNavigationActions: navigation(coordinator),
			inlineViewportSize: layout.size, inlineCornerRadius: layout.radius, screenLease: viewModel.playerLease,
			placeholderCoverURL: placeholderCoverURL,
			showsLoadingIndicator: !awaitingManualPlay && viewModel.error == nil,
			onStartDeferredPlayback: startDeferred,
			appSceneID: environment.appSceneID, playerColorScheme: environment.colorScheme,
			stageContrast: environment.effectiveColorSchemeContrast, verticalSizeClass: environment.verticalSizeClass,
			reduceMotion: environment.effectiveReduceMotion,
			reduceTransparency: environment.effectiveReduceTransparency, motion: motion, session: stageSession
		).makeConfiguration()
	}

	func bindStage(
		_ source: PlayerViewportTarget.Source, stage: PlayerViewportController.Configuration,
		environment: AppServiceEnvironment, animated: Bool, disablesAnimations: Bool
	) {
		viewportTarget.bind(source) { controller in
			controller.apply(stage, environment: environment, animated: animated, disablesAnimations: disablesAnimations)
		}
	}
}

@MainActor
struct BangumiPlayerStageInput {
	let owner: String
	let viewportTarget: PlayerViewportTarget
	let pageNavigationActions: PlayerPageNavigationActions?
	let inlineViewportSize: CGSize
	let inlineCornerRadius: CGFloat
	let screenLease: PlayerOwnerLease?
	let placeholderCoverURL: String?
	let showsLoadingIndicator: Bool
	let onStartDeferredPlayback: (@MainActor () -> Void)?
	let appSceneID: UUID?
	let playerColorScheme: ColorScheme
	let stageContrast: ColorSchemeContrast
	let verticalSizeClass: UserInterfaceSizeClass?
	let reduceMotion: Bool
	let reduceTransparency: Bool
	let motion: AppMotionPreferences
	let session: PlayerStageSession

	func makeConfiguration() -> PlayerViewportController.Configuration {
		PlayerStageInput(
			owner: owner, surfaceRole: .inline, viewportTarget: viewportTarget,
			verticalPagingGestureSink: nil, liveQualityControl: nil, container: .inlineSafeArea,
			pageNavigationActions: pageNavigationActions, showsAnimeOptions: true,
			fullscreenViewportAspect: nil,
			inlineViewportSize: inlineViewportSize, inlineCornerRadius: inlineCornerRadius,
			isInlinePortraitImmersive: false, fullscreenSafeAreaInsets: nil,
			screenLease: screenLease, presentationReceipt: nil, fullscreenHostIdentity: nil,
			placeholderCoverURL: placeholderCoverURL, showsLoadingIndicator: showsLoadingIndicator,
			onStartDeferredPlayback: onStartDeferredPlayback,
			endedRecommendations: [], onSelectEndedRecommendation: nil,
			appSceneID: appSceneID, playerColorScheme: playerColorScheme, stageContrast: stageContrast,
			verticalSizeClass: verticalSizeClass, reduceMotion: reduceMotion,
			reduceTransparency: reduceTransparency, motion: motion, session: session
		).makeConfiguration()
	}
}

struct BangumiPlaybackSnapshot {
	let currentCid: Int?
	let isFullscreen: Bool
	let danmakuSendFailure: PlayerViewModel.FullscreenDanmakuFailure?
	let commentSourceRevision: UInt64
}

struct BangumiPlayerSync {
	// The player is shared; the detail model identifies the variable observation source.
	let source: AnyObject
	let read: @MainActor () -> BangumiPlaybackSnapshot
	let onSync: @MainActor () -> Void
	let onDanmakuFailure: @MainActor () -> Void
	let onCommentSourceChanged: @MainActor () -> Void

	@MainActor final class Observer {
		private var client: BangumiPlayerSync?
		private var previous: BangumiPlaybackSnapshot?
		private var generation = 0

		func bind(_ client: BangumiPlayerSync) {
			if self.client?.source !== client.source { detach() }
			self.client = client
			if previous == nil { observe() }
		}

		func detach() {
			generation &+= 1
			client = nil
			previous = nil
		}

		private func observe() {
			guard let client else { return }
			let token = generation
			let next = withObservationTracking {
				client.read()
			} onChange: { [weak self] in
				Task { @MainActor [weak self] in
					guard let self, self.generation == token else { return }
					self.observe()
				}
			}
			// Re-arm before callbacks: syncing an episode can change the comment source.
			let old = previous
			previous = next
			guard let old else { return }
			if old.currentCid != next.currentCid || (old.isFullscreen && !next.isFullscreen) {
				client.onSync()
			}
			guard generation == token else { return }
			if old.danmakuSendFailure != next.danmakuSendFailure { client.onDanmakuFailure() }
			guard generation == token else { return }
			if old.commentSourceRevision != next.commentSourceRevision { client.onCommentSourceChanged() }
		}
	}
}

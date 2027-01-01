import Observation
import SwiftData
import SwiftUI
import UIKit

@MainActor
final class RootShellController: UIViewController {
	private let modelContainer: ModelContainer
	private let session: AppSceneSession
	private var sessions = ShellTabSessions()
	private var tabs = ShellTabController()
	private let overlay = ShellOverlayController()
	private let coverAnchor = DetailCoverAnchor()
	private var liveFlags = LivePresentationFlags()
	private var bangumiFlags = BangumiPresentationFlags()
	private var lastAccount: UInt64?
	private var lastAuthGeneration: UUID?
	private var lastCoverRoot: DetailRouteOccurrence?
	private var lastBottomInset: CGFloat = 0
	private var verticalBar = false
	private var lastTabsKey: TabsUpdateKey?
	private var lastOverlayKey: OverlayUpdateKey?
	private var lastCoverKey: CoverUpdateKey?
	private let binder = ObservationBinder<Snapshot>()
	private var detached = false

	private struct TraitFingerprint: Equatable {
		let horizontalSizeClass: UserInterfaceSizeClass?
		let verticalSizeClass: UIUserInterfaceSizeClass
		let colorScheme: ColorScheme
		let displayScale: CGFloat
		let layoutDirection: UITraitEnvironmentLayoutDirection
		let dynamicTypeSize: DynamicTypeSize
		let accessibilityContrast: UIAccessibilityContrast
		let reduceTransparency: Bool
		let darkerSystemColors: Bool
		let voiceOver: Bool
		let reducesMotion: Bool
		let isSceneActive: Bool
	}

	private struct TabsUpdateKey: Equatable {
		let bottomTabs: [SidebarSelection]
		let account: UInt64
		let authGen: UUID
		let selection: SidebarSelection
		let navigationRevision: UInt64
		let scrollTick: Int
		let refreshTick: Int
		let shellRevision: UInt64
		let projectionHeld: Bool
		let layout: AppSceneSession.ShellLayout
		let bottomInset: CGFloat
		let covers: CoverPresentation
		let traits: TraitFingerprint
		let isLoggedIn: Bool
	}

	private struct OverlayUpdateKey: Equatable {
		let account: UInt64
		let authGen: UUID
		let shellRevision: UInt64
		let activeDetailRoute: Route?
		let hasBottomChrome: Bool
		let showsMini: Bool
		let covered: Bool
		let blocked: Bool
		let layout: AppSceneSession.ShellLayout
		let bottomInset: CGFloat
		let covers: CoverPresentation
		let traits: TraitFingerprint
	}

	private struct CoverUpdateKey: Equatable {
		let navigationRevision: UInt64
		let generation: Int
		let cycle: UInt64
		let account: UInt64
		let authGen: UUID
		let coverPresented: Bool
		let coverRoot: DetailRouteOccurrence?
		let coverLinksID: UUID?
		let coverPushed: [DetailRouteOccurrence]
		let scrollTick: Int
		let covers: CoverPresentation
		let isFullscreen: Bool
		let liveImmersive: Bool
		let bangumiShowsNotice: Bool
		let activePlayerDestination: PlayerRouteDestination?
		let traits: TraitFingerprint
	}

	private struct Snapshot {
		let bottomTabs: [SidebarSelection]
		let account: UInt64
		let authGen: UUID
		let shellSelection: SidebarSelection
		let navigationRevision: UInt64
		let shellRevision: UInt64
		let scrollTick: Int
		let refreshTick: Int
		let activeDetailRoute: Route?
		let activePlayerDestination: PlayerRouteDestination?
		let hasBottomChrome: Bool
		let projectionHeld: Bool
		let layout: AppSceneSession.ShellLayout
		let cover: AppSceneSession.DetailCover
		let coverPresented: Bool
		let coverRoot: DetailRouteOccurrence?
		let coverLinks: ContentLinkLifetime?
		let coverPushed: [DetailRouteOccurrence]
		let tint: Color?
		let covers: CoverPresentation
		let isFullscreen: Bool
		let liveImmersive: Bool
		let bangumiShowsNotice: Bool
		let isLoggedIn: Bool
	}

	init(modelContainer: ModelContainer, session: AppSceneSession) {
		self.modelContainer = modelContainer
		self.session = session
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	#if canImport(UIKit, _version: 9127.0.85)
	@available(iOS 27.1, *)
	override var childForPreferredVerticalBarBehavior: UIViewController? { tabs }
	#endif

	override var childForStatusBarHidden: UIViewController? { tabs }
	override var childForStatusBarStyle: UIViewController? { tabs }
	override var childForHomeIndicatorAutoHidden: UIViewController? { tabs }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground

		coverAnchor.isUserInteractionEnabled = false
		coverAnchor.frame = view.bounds
		coverAnchor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		coverAnchor.onPresentationStateChanged = { [weak self] in
			guard let self else { return }
			let blocksRoot = self.coverAnchor.blocksRootInteraction
			self.tabs.view.isUserInteractionEnabled = !blocksRoot
			self.tabs.view.accessibilityElementsHidden = blocksRoot
			self.refresh()
		}
		view.addSubview(coverAnchor)

		mountTabs(tabs)

		addChild(overlay)
		overlay.view.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(overlay.view)
		NSLayoutConstraint.activate([
			overlay.view.topAnchor.constraint(equalTo: view.topAnchor),
			overlay.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		constrainOverlay(to: tabs)
		overlay.didMove(toParent: self)

		registerForTraitChanges([
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitUserInterfaceStyle.self,
			UITraitDisplayScale.self,
			UITraitAccessibilityContrast.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitLayoutDirection.self,
		]) { (self: Self, _) in
			self.session.syncShellWidthIfAttached(
				self.traitCollection.horizontalSizeClass,
				supportsSidebar: self.traitCollection.userInterfaceIdiom == .pad
			)
			self.refresh()
		}
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *) {
			// The system can move its bar between edges without a size-class
			// change. Sample the new safe area and edge together during layout.
			registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (root: RootShellController, _) in
				root.view.setNeedsLayout()
				root.tabs.viewIfLoaded?.setNeedsLayout()
			}
		}
		#endif
		for name in [
			UIAccessibility.reduceMotionStatusDidChangeNotification,
			UIAccessibility.reduceTransparencyStatusDidChangeNotification,
			UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
			UIAccessibility.voiceOverStatusDidChangeNotification,
		] {
			NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged),
												   name: name, object: nil)
		}
		session.onActivityChanged = { [weak self] in self?.refresh() }
		lastBottomInset = max(0, view.safeAreaInsets.bottom)
		verticalBar = traitCollection.shellUsesVerticalBar
		startBinder()
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncBarLayout()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		syncBarLayout()
	}

	@objc private func accessibilityChanged() {
		refresh()
	}

	private func syncBarLayout() {
		let inset = max(0, view.safeAreaInsets.bottom)
		let vertical = traitCollection.shellUsesVerticalBar
		guard inset.isFinite, abs(inset - lastBottomInset) > 0.5 || verticalBar != vertical else { return }
		lastBottomInset = inset
		verticalBar = vertical
		refresh()
	}

	private func constrainOverlay(to controller: ShellTabController) {
		// The overlay is a sibling of the tabs. Its inherited safe area alone
		// doesn't include a sidebar or a vertical tab bar on either edge.
		let frame: UILayoutGuide
		if #available(iOS 26.0, *) {
			frame = controller.contentLayoutGuide
		} else {
			frame = controller.view.safeAreaLayoutGuide
		}
		NSLayoutConstraint.activate([
			overlay.view.leftAnchor.constraint(equalTo: frame.leftAnchor),
			overlay.view.rightAnchor.constraint(equalTo: frame.rightAnchor),
		])
	}

	private func mountTabs(_ controller: ShellTabController) {
		controller.onSelectionCommitted = { [weak self] in
			self?.refresh()
		}
		controller.onPlayerTransitionStateChanged = { [weak self] in
			self?.refresh()
		}
		controller.onHorizontalSizeClassChanged = { [weak self] in
			guard let self else { return }
			self.session.syncShellWidthIfAttached(
				self.traitCollection.horizontalSizeClass,
				supportsSidebar: self.traitCollection.userInterfaceIdiom == .pad
			)
			self.refresh()
		}
		addChild(controller)
		controller.view.frame = view.bounds
		controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		if overlay.viewIfLoaded?.superview === view {
			view.insertSubview(controller.view, belowSubview: overlay.view)
		} else {
			view.addSubview(controller.view)
		}
		controller.didMove(toParent: self)
	}

	private func replaceTabs() {
		tabs.detach()
		tabs.willMove(toParent: nil)
		tabs.viewIfLoaded?.removeFromSuperview()
		tabs.removeFromParent()
		sessions = ShellTabSessions()
		let next = ShellTabController()
		tabs = next
		mountTabs(next)
		constrainOverlay(to: next)
		setNeedsStatusBarAppearanceUpdate()
	}

	private func makeEnvironment(account: UInt64, linkContext: ContentLinkContext) -> AppServiceEnvironment {
		var env = AppServiceEnvironment()
		env.appSceneID = session.id
		env.appNoticeCenter = session.notices
		env.modelContext = modelContainer.mainContext
		env.applyUIKitTraits(traitCollection)
		env.isSceneActive = session.isSceneActive
		env.contentLinkContext = linkContext
		let session = self.session
		env.openURL = OpenURLAction { url in
			session.openPresentedURL(url, account: account, context: linkContext)
		}
		return env
	}

	private func startBinder() {
		binder.start(
			derive: { [unowned self] in
				self.deriveSnapshot()
			},
			apply: { [weak self] snapshot, _ in
				guard let self, !self.detached, self.isViewLoaded else { return }
				self.applySnapshot(snapshot)
			}
		)
	}

	private func refresh() {
		guard !detached, isViewLoaded else { return }
		if binder.isObserving {
			binder.invalidate(forceApply: true)
		} else {
			startBinder()
		}
	}

	private func deriveSnapshot() -> Snapshot {
		let trace = FeedPerformanceSignposts.start("ShellDerive")
		defer { FeedPerformanceSignposts.finish("ShellDerive", trace) }
		let account = AccountManager.shared.identityRevision
		let authGen = AuthManager.shared.sessionGeneration
		let isLoggedIn = AuthManager.shared.isLoggedIn
		let coordinator = session.coordinator
		let shellSelection = coordinator.shellSelection
		let navigationRevision = coordinator.contentLinkNavigationRevision
		let scrollTick = coordinator.scrollToTopTick
		let refreshTick = coordinator.refreshTick
		let activeDetailRoute = coordinator.activeDetailRoute
		let activePlayerDestination = coordinator.activePlayerDestination
		let hasBottomChrome = session.hasBottomChrome
		let detailPresentation = session.detailPresentation
		let shellRevision = detailPresentation.shellRevision
		let projectionHeld = detailPresentation.projectionHeld
		var layout = session.shellLayout(fallbackRegularWidth: traitCollection.horizontalSizeClass == .regular)
		layout.verticalBar = verticalBar
		let cover = session.detailCover(account: account, sidebar: layout.sidebar)
		let coverPresented = cover.presented.wrappedValue
		let coverRoot = cover.root
		let coverLinks = detailPresentation.coverLinks
		let coverPushed = coverRoot.map { cover.path(for: $0).wrappedValue } ?? []
		let tint = AccentStore.shared.navigationTint
		let covers = CoverPresentationStore.shared.presentation
		let isFullscreen = PlayerViewModel.existingShared.map {
			$0.isFullscreen && $0.matchesScene(session.id)
		} ?? false
		let liveImmersive = liveFlags.immersive
		let bangumiShowsNotice = bangumiFlags.showsNotice
		return Snapshot(
			bottomTabs: session.bottomTabs.visible,
			account: account, authGen: authGen, shellSelection: shellSelection,
			navigationRevision: navigationRevision, shellRevision: shellRevision,
			scrollTick: scrollTick, refreshTick: refreshTick,
			activeDetailRoute: activeDetailRoute, activePlayerDestination: activePlayerDestination,
			hasBottomChrome: hasBottomChrome, projectionHeld: projectionHeld,
			layout: layout, cover: cover, coverPresented: coverPresented,
			coverRoot: coverRoot, coverLinks: coverLinks, coverPushed: coverPushed,
			tint: tint, covers: covers, isFullscreen: isFullscreen,
			liveImmersive: liveImmersive, bangumiShowsNotice: bangumiShowsNotice, isLoggedIn: isLoggedIn
		)
	}

	private func applySnapshot(_ snapshot: Snapshot) {
		let trace = FeedPerformanceSignposts.start("ShellApply")
		defer { FeedPerformanceSignposts.finish("ShellApply", trace) }
		let motion = AppMotionPreferences.current
		let rootLinkContext = session.rootLinks.capture()

		if let prevAccount = lastAccount, let prevAuth = lastAuthGeneration,
		   prevAccount != snapshot.account || prevAuth != snapshot.authGen {
			replaceTabs()
			lastTabsKey = nil
			lastOverlayKey = nil
			lastCoverKey = nil
		}
		lastAccount = snapshot.account
		lastAuthGeneration = snapshot.authGen

		if lastCoverRoot != snapshot.coverRoot {
			lastCoverRoot = snapshot.coverRoot
			liveFlags = LivePresentationFlags()
			bangumiFlags = BangumiPresentationFlags()
		}

		let desiredTint = snapshot.tint.map { UIColor($0) }
		if view.tintColor != desiredTint { view.tintColor = desiredTint }

		let env = makeEnvironment(account: snapshot.account, linkContext: rootLinkContext)
		let traits = TraitFingerprint(
			horizontalSizeClass: env.horizontalSizeClass,
			verticalSizeClass: traitCollection.verticalSizeClass,
			colorScheme: env.colorScheme,
			displayScale: traitCollection.displayScale,
			layoutDirection: traitCollection.layoutDirection,
			dynamicTypeSize: env.dynamicTypeSize,
			accessibilityContrast: traitCollection.accessibilityContrast,
			reduceTransparency: env.effectiveReduceTransparency,
			darkerSystemColors: UIAccessibility.isDarkerSystemColorsEnabled,
			voiceOver: UIAccessibility.isVoiceOverRunning,
			reducesMotion: motion.reducesGeometry,
			isSceneActive: env.isSceneActive
		)
		let tabsKey = TabsUpdateKey(
			bottomTabs: snapshot.bottomTabs,
			account: snapshot.account, authGen: snapshot.authGen, selection: snapshot.shellSelection,
			navigationRevision: snapshot.navigationRevision,
			scrollTick: snapshot.scrollTick, refreshTick: snapshot.refreshTick,
			shellRevision: snapshot.shellRevision, projectionHeld: snapshot.projectionHeld,
			layout: snapshot.layout, bottomInset: lastBottomInset, covers: snapshot.covers,
			traits: traits, isLoggedIn: snapshot.isLoggedIn
		)
		if lastTabsKey != tabsKey {
			lastTabsKey = tabsKey
			tabs.update(
				session: session, account: snapshot.account, showsSidebar: snapshot.layout.sidebar,
				sessions: sessions, environment: env, motion: motion, bottom: lastBottomInset
			)
		}
		let blocksRoot = coverAnchor.blocksRootInteraction
		tabs.view.isUserInteractionEnabled = !blocksRoot
		tabs.view.accessibilityElementsHidden = blocksRoot

		let rootCovered = snapshot.coverPresented
			|| blocksRoot
			|| snapshot.activePlayerDestination != nil
			|| tabs.isPoppingPlayerPage
		let overlayKey = OverlayUpdateKey(
			account: snapshot.account, authGen: snapshot.authGen, shellRevision: snapshot.shellRevision,
			activeDetailRoute: snapshot.activeDetailRoute, hasBottomChrome: snapshot.hasBottomChrome,
			showsMini: snapshot.coverRoot == nil, covered: rootCovered, blocked: blocksRoot,
			layout: snapshot.layout, bottomInset: lastBottomInset, covers: snapshot.covers, traits: traits
		)
		if lastOverlayKey != overlayKey {
			lastOverlayKey = overlayKey
			let rootOverlay = ShellOverlayMount(
				session: session, links: rootLinkContext, layout: snapshot.layout,
				activeDetailRoute: snapshot.activeDetailRoute,
				bottomChrome: snapshot.hasBottomChrome, showsMini: snapshot.coverRoot == nil,
				covered: rootCovered, blocked: blocksRoot, motion: motion
			)
			rootOverlay.bind(overlay, environment: env)
		}

		let coverKey = CoverUpdateKey(
			navigationRevision: snapshot.cover.request.input.navigationRevision,
			generation: snapshot.cover.request.generation, cycle: snapshot.cover.cycle,
			account: snapshot.account, authGen: snapshot.authGen, coverPresented: snapshot.coverPresented,
			coverRoot: snapshot.coverRoot, coverLinksID: snapshot.coverLinks?.id, coverPushed: snapshot.coverPushed,
			scrollTick: snapshot.scrollTick, covers: snapshot.covers, isFullscreen: snapshot.isFullscreen,
			liveImmersive: snapshot.liveImmersive, bangumiShowsNotice: snapshot.bangumiShowsNotice,
			activePlayerDestination: snapshot.activePlayerDestination, traits: traits
		)
		if lastCoverKey != coverKey {
			lastCoverKey = coverKey
			let stack: DetailCoverStack?
			let coverEnv: AppServiceEnvironment
			if snapshot.coverPresented, let root = snapshot.coverRoot, let links = snapshot.coverLinks {
				let coordinator = session.coordinator
				let top = snapshot.coverPushed.last ?? root
				let player = PlayerScreenRoute(route: top.route)
				let active = player.map { coordinator.isActivePlayerRoute($0, position: top.position) } ?? false
				let isLive = if case .live? = player { true } else { false }
				let isBangumi = if case .bangumi? = player { true } else { false }
				let guardsContent = if case .video? = player { true } else { isBangumi }
				let hidesStatus = active && ((isLive && snapshot.liveImmersive) || snapshot.isFullscreen)
				let linkContext = links.capture()
				let coverOverlay = ShellOverlayMount(
					session: session, links: linkContext, layout: nil,
					activeDetailRoute: top.route, bangumiNotice: isBangumi && snapshot.bangumiShowsNotice,
					bottomChrome: false, showsMini: true,
					covered: snapshot.activePlayerDestination != nil, blocked: false, motion: motion
				)
				stack = DetailCoverStack(
					cover: snapshot.cover, path: [root] + snapshot.coverPushed, motion: motion,
					scrollTick: snapshot.scrollTick, covers: snapshot.covers,
					live: isLive ? liveFlags : nil, bangumi: isBangumi ? bangumiFlags : nil,
					overlay: coverOverlay, hidesStatus: hidesStatus,
					guardsContent: active && guardsContent,
					identity: .init(account: snapshot.authGen, context: ObjectIdentifier(modelContainer.mainContext))
				)
				coverEnv = makeEnvironment(account: snapshot.account, linkContext: linkContext)
			} else {
				stack = nil
				coverEnv = env
			}
			coverAnchor.update(stack, environment: coverEnv, animated: true)
		}
	}

	func detach() {
		guard !detached else { return }
		detached = true
		binder.stop()
		session.onActivityChanged = nil
		for name in [
			UIAccessibility.reduceMotionStatusDidChangeNotification,
			UIAccessibility.reduceTransparencyStatusDidChangeNotification,
			UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
			UIAccessibility.voiceOverStatusDidChangeNotification,
		] {
			NotificationCenter.default.removeObserver(self, name: name, object: nil)
		}
		coverAnchor.onPresentationStateChanged = nil
		coverAnchor.update(nil, environment: AppServiceEnvironment(), animated: false)
		overlay.detach()
		tabs.detach()
	}
}

@MainActor
struct DetailCoverStack {
	let cover: AppSceneSession.DetailCover
	let path: [DetailRouteOccurrence]
	let motion: AppMotionPreferences
	let scrollTick: Int
	let covers: CoverPresentation
	let live: LivePresentationFlags?
	let bangumi: BangumiPresentationFlags?
	let overlay: ShellOverlayMount
	let hidesStatus: Bool
	let guardsContent: Bool
	struct Identity: Equatable {
		let account: UUID
		let context: ObjectIdentifier
	}
	let identity: Identity
}

@MainActor
struct ShellOverlayMount {
	let session: AppSceneSession
	let links: ContentLinkContext
	let layout: AppSceneSession.ShellLayout?
	var activeDetailRoute: Route? = nil
	var bangumiNotice = false
	let bottomChrome: Bool
	let showsMini: Bool
	let covered: Bool
	let blocked: Bool
	let motion: AppMotionPreferences

	func bind(_ controller: ShellOverlayController, environment: AppServiceEnvironment) {
		let mini: MiniPlayerStageView.Configuration? = showsMini ? .shell(
			top: layout?.miniPlayerTop ?? 52,
			bottom: layout?.miniPlayerBottom(hasBottomChrome: bottomChrome) ?? 20,
			margin: layout?.miniPlayerMargin ?? 16, covered: covered, sceneID: session.id,
			environment: environment, motion: motion
		) : nil
		let noticePadding: CGFloat
		switch (layout?.sidebar, activeDetailRoute) {
		case (false, .momentDetail), (nil, .momentDetail): noticePadding = 74
		case (false, .commentThread), (nil, .commentThread): noticePadding = 64
		default: noticePadding = bangumiNotice ? 64 : layout?.noticePadding ?? 0
		}
		controller.bind(session: session, links: links, mini: mini,
						noticePadding: noticePadding,
						undoPadding: layout?.undoToastBottom(hasBottomChrome: bottomChrome),
						blocked: blocked, reduceTransparency: environment.effectiveReduceTransparency,
						reduceMotion: motion.reducesGeometry)
	}
}

final class ShellOverlayController: UIViewController {
	private final class OverlayView: UIView {
		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			let hit = super.hitTest(point, with: event)
			return hit === self ? nil : hit
		}
	}

	private let feedback = ContentLinkFeedbackController()
	private var undo: ContentFilterUndoToastHost?
	private var miniPlayer: MiniPlayerStageView?

	override func loadView() { view = OverlayView() }

	func bind(session: AppSceneSession, links: ContentLinkContext, mini: MiniPlayerStageView.Configuration?,
			  noticePadding: CGFloat, undoPadding: CGFloat?, blocked: Bool, reduceTransparency: Bool,
			  reduceMotion: Bool) {
		loadViewIfNeeded()
		if let undoPadding {
			let host = undo ?? ContentFilterUndoToastHost(center: .shared)
			if undo == nil {
				undo = host
				host.translatesAutoresizingMaskIntoConstraints = false
				view.insertSubview(host, at: 0)
				let safe = view.safeAreaLayoutGuide
				NSLayoutConstraint.activate([
					host.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
					host.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
					host.topAnchor.constraint(equalTo: safe.topAnchor),
					host.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
				])
			}
			host.isUserInteractionEnabled = !blocked
			host.accessibilityElementsHidden = blocked
			host.configure(bottomPadding: undoPadding, reduceTransparency: reduceTransparency, reduceMotion: reduceMotion)
		} else {
			removeUndo()
		}
		if let mini {
			let stage = miniPlayer ?? MiniPlayerStageView()
			if miniPlayer == nil {
				miniPlayer = stage
				stage.frame = view.bounds
				stage.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				view.addSubview(stage)
			}
			stage.configure(mini, coordinator: session.coordinator)
		} else {
			removeMini()
		}
		feedback.mountRoot(on: self, notices: session.notices, links: session.coordinator.contentLinks,
						   context: links, bottomPadding: noticePadding)
	}

	private func removeUndo() {
		undo?.dismantle()
		undo?.removeFromSuperview()
		undo = nil
	}

	private func removeMini() {
		miniPlayer?.reset()
		miniPlayer?.removeFromSuperview()
		miniPlayer = nil
	}

	func detach() {
		feedback.detach()
		removeMini()
		removeUndo()
	}
}

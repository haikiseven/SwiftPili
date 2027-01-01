import SwiftData
import SwiftUI
import UIKit

@MainActor
protocol NativePageInput {
	var host: UIKitHostEnvironment { get }
	func makePage() -> NativePage<Self>
}

typealias ShellRootPage = NativePage<ShellRootInput>

@MainActor
struct ShellRootInput: NativePageInput {
	let coordinator: AppCoordinator
	let environment: AppServiceEnvironment
	let history: MineHistorySession
	let motion: AppMotionPreferences
	let bottomInset: CGFloat
	let tab: AppTab
	let selected: Bool
	let scrollTick: Int
	var refreshTick: Int = 0
	var bottomTabs: BottomTabs = .shared

	var host: UIKitHostEnvironment {
		.init(isActive: environment.isSceneActive, isTabSelected: selected, sceneID: environment.appSceneID,
			  scrollToTopTick: scrollTick, refreshTick: refreshTick,
			  bottomSafeAreaInset: bottomInset,
			  keyboardDismissMode: tab == .search ? .interactive : .onDrag)
	}

	func makePage() -> ShellRootPage {
		return switch tab {
		case .home: HomeRootPage.make(self)
		case .dynamics: DynamicsRootPage.make(self)
		case .live: LiveRootPage.make(self)
		case .mine: MineRootPage.make(self)
		case .search: SearchRootPage.make(self)
		}
	}
}

@MainActor
final class NativePage<Input: NativePageInput> {
	let controller: any UIKitCollectionControllable
	private var configure: ((Input) -> Void)?

	init<Controller: UIKitCollectionControllable>(_ controller: Controller,
												  update: @escaping (Controller, Input) -> Void) {
		self.controller = controller
		configure = { update(controller, $0) }
	}

	func apply(_ input: Input, initial: Bool = false) {
		guard let configure else { return }
		controller.applyHostEnvironment(input.host)
		configure(input)
		if !initial { controller.didFinishHostUpdate() }
	}

	func detach() {
		guard configure != nil else { return }
		configure = nil
		controller.tearDown()
	}
}

/// Keep the Mine page full-width for top scroll-edge coordination.
private final class WideMineColumn: UIViewController {
	let page: UIViewController

	init(page: UIViewController) {
		self.page = page
		super.init(nibName: nil, bundle: nil)
		navigationItem.largeTitleDisplayMode = .never
		LegacyBarAppearance.applyTransparentScrollEdge(to: navigationItem)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemGroupedBackground
		view.trackDivisionLayout()
		addChild(page)
		page.view.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(page.view)
		NSLayoutConstraint.activate([
			page.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			page.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			page.view.topAnchor.constraint(equalTo: view.topAnchor),
			page.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		if let mine = page as? MinePageController {
			setContentScrollView(mine.tableView, for: [.top, .bottom])
		}
		page.didMove(toParent: self)
	}
}

/// Route chrome shared by the shell stacks and the detail cover stack.
@MainActor
enum NativeRouteChrome {
	static func title(for route: Route) -> String? {
		switch route {
		case .search: return String(localized: "Search")
		case .messages: return String(localized: "Messages")
		case .downloads: return String(localized: "Downloads")
		case .musicInfo: return String(localized: "Music")
		case .chat(_, let name, _): return name
		case .momentDetail: return String(localized: "Moment")
		case .commentThread: return String(localized: "Thread")
		case .articleReader: return String(localized: "Article")
		default: return nil
		}
	}

	static func hidesBottomBar(for route: Route) -> Bool {
		switch route {
		case .chat, .momentDetail, .commentThread, .articleReader, .offlinePlayer, .offlinePager, .liveRoom,
			 .bangumiDetail, .bangumiHistory, .videoDetail:
			return true
		default: return false
		}
	}

	/// Player routes hide the navigation bar and own the status bar.
	static func isPlayer(_ route: Route) -> Bool { PlayerScreenRoute(route: route) != nil }

	static func isPlayerPage(_ controller: UIViewController?) -> Bool {
		controller is OfflinePlayerSessionController || controller is LiveRouteController
			|| controller is BangumiRouteController || controller is VideoRouteController
	}
}

/// The sidebar owns a content-only stack. Player and detail routes are
/// presented by the scene's independent cover and must never be pushed here.
@MainActor
final class SidebarStackDriver: NSObject, UINavigationControllerDelegate {
	private struct RootBindKey: Equatable {
		let tab: AppTab
		let selected: Bool
		let isSceneActive: Bool
		let bottomInset: CGFloat
		let scrollTick: Int
		let refreshTick: Int
		let reducesMotion: Bool
		let covers: CoverPresentation
		let horizontalSizeClass: UserInterfaceSizeClass?
		let colorScheme: ColorScheme
		let dynamicTypeSize: DynamicTypeSize
		let reduceTransparency: Bool
	}

	private struct EntryBindKey: Equatable {
		let route: Route
		let isSceneActive: Bool
		let bottomInset: CGFloat
		let scrollTick: Int
		let reducesMotion: Bool
		let covers: CoverPresentation
		let horizontalSizeClass: UserInterfaceSizeClass?
		let colorScheme: ColorScheme
		let dynamicTypeSize: DynamicTypeSize
		let reduceTransparency: Bool
	}

	private typealias Reconciler = RouteStackReconciler<Route, EntryBindKey, AppSceneSession.ShellPathRequest>

	private let reconciler = Reconciler()
	private var needsMount = false
	var libraryRoot: Route? { reconciler.entries.first?.route }
	var isTransitioningFromPlayerPage: Bool { reconciler.isTransitioningFromPlayerPage }
	var hidesTabBarForVisibleController: Bool { reconciler.hidesTabBarForVisibleController(in: navigation) }
	func hidesTabBar(for controller: UIViewController) -> Bool { reconciler.hidesTabBar(for: controller) }
	var onPlayerTransitionStateChanged: (() -> Void)? {
		didSet { reconciler.onPlayerTransitionStateChanged = onPlayerTransitionStateChanged }
	}

	func movePages(to target: SidebarStackDriver) {
		guard let navigation, !reconciler.isReturning, !target.reconciler.isReturning,
			  !reconciler.isApplying, !target.reconciler.isApplying,
			  navigation.topViewController === reconciler.entries.last?.controller else { return }
		handoffBinder.detach()
		target.handoffBinder.detach()
		request = nil
		target.request = nil
		reconciler.moveEntries(to: target.reconciler, from: navigation, prefix: prefixController)
		target.needsMount = true
	}

	private var tabRoot: ShellRootPage?
	private var lastRootBindKey: RootBindKey?
	private var mineColumn: WideMineColumn?
	private var preservedPrefix: [UIViewController] = []
	private var lastObservedCount = 0
	private var poppedUnmanagedInCurrentTurn = false
	private var prefixController: UIViewController? { mineColumn ?? tabRoot?.controller }
	private var controllers: [UIViewController] {
		reconciler.allControllers(prefix: prefixController, preservedPrefix: preservedPrefix)
	}
	private weak var session: AppSceneSession?
	private weak var navigation: UINavigationController?
	private var request: AppSceneSession.ShellPathRequest?
	private var hidesRootBar = false
	private let handoffBinder = RouteStackHandoffBinder()

	func consumeRecentUnmanagedPop() -> Bool {
		defer { poppedUnmanagedInCurrentTurn = false }
		return poppedUnmanagedInCurrentTurn
	}

	func clearPreservedPrefix() {
		preservedPrefix.removeAll()
	}

	func bind(_ nav: UINavigationController, session: AppSceneSession, row: SidebarDestination,
			  request: AppSceneSession.ShellPathRequest, path: [Route], environment: AppServiceEnvironment,
			  motion: AppMotionPreferences, bottom: CGFloat, downloads: DownloadsRouteState) {
		guard request.selection == .row(row) else { return }
		sync(nav, session: session, root: nil, request: request, routes: [row.root] + path,
			 environment: environment, motion: motion, bottom: bottom, downloads: downloads)
	}

	func bind(_ nav: UINavigationController, session: AppSceneSession, tab: AppTab, history: MineHistorySession,
			  request: AppSceneSession.ShellPathRequest, path: [Route], environment: AppServiceEnvironment,
			  motion: AppMotionPreferences, bottom: CGFloat, downloads: DownloadsRouteState) {
		guard request.selection == .tab(tab) else { return }
		session.syncScrollTick()
		let selected = session.coordinator.shellSelection == request.selection
		let input = ShellRootInput(coordinator: session.coordinator, environment: environment, history: history,
								   motion: motion, bottomInset: bottom, tab: tab,
								   selected: selected, scrollTick: session.scrollTick(for: request.selection),
								   refreshTick: session.refreshTick(for: request.selection),
								   bottomTabs: session.bottomTabs)
		sync(nav, session: session, root: input, request: request, routes: path,
			 environment: environment, motion: motion, bottom: bottom, downloads: downloads)
	}

	private func sync(_ nav: UINavigationController, session: AppSceneSession, root: ShellRootInput?,
					  request: AppSceneSession.ShellPathRequest, routes: [Route], environment: AppServiceEnvironment,
					  motion: AppMotionPreferences, bottom: CGFloat, downloads: DownloadsRouteState) {
		if navigation !== nav {
			navigation = nav
			nav.delegate = self
			nav.loadViewIfNeeded()
			NativeShellPopGesture.attach(to: nav)
		}
		if reconciler.deferIfNeeded(in: nav, hasMountedControllers: !nav.viewControllers.isEmpty, action: {
			[weak self, weak nav, weak session] in
			guard let self, let nav, let session, session.detailPresentation.shellRevision == request.shellRevision else { return }
			self.sync(nav, session: session, root: root, request: request, routes: routes,
					  environment: environment, motion: motion, bottom: bottom, downloads: downloads)
		}) {
			return
		}
		let occurrences: [DetailRouteOccurrence]
		if case .tab(let tab) = request.selection {
			occurrences = NavigationProjection.compactOccurrences(from: request.origin, tab: tab)
		} else {
			occurrences = []
		}
		let newRoot = root != nil && tabRoot == nil
		let currentCovers = CoverPresentationStore.shared.presentation
		let hasTabRoot = root != nil || tabRoot != nil

		let desired: [Reconciler.DesiredItem] = routes.enumerated().map { index, route in
			let currentScrollTick: Int
			if case .search = route, !hasTabRoot, index == 0 {
				currentScrollTick = session.scrollTick(for: request.selection)
			} else {
				currentScrollTick = 0
			}
			let entryKey = EntryBindKey(
				route: route,
				isSceneActive: environment.isSceneActive,
				bottomInset: bottom,
				scrollTick: currentScrollTick,
				reducesMotion: motion.reducesGeometry,
				covers: currentCovers,
				horizontalSizeClass: environment.horizontalSizeClass,
				colorScheme: environment.colorScheme,
				dynamicTypeSize: environment.dynamicTypeSize,
				reduceTransparency: environment.effectiveReduceTransparency
			)
			let position = occurrences.indices.contains(index) ? occurrences[index].position : nil
			return Reconciler.DesiredItem(
				key: route,
				route: route,
				bindKey: entryKey,
				resolveDestination: {
					if route == .downloads {
						return .downloads(downloads)
					}
					return NativeRouteDestination.stackPage(route, parent: environment.contentLinkContext,
															position: position)
				},
				makeInput: { destination, _, _ in
					NativeRouteInput(destination: destination, coordinator: session.coordinator,
									 environment: environment, motion: motion, bottomInset: bottom,
									 scrollTick: currentScrollTick,
									 covers: currentCovers)
				},
				attachNativeDismiss: { [weak self, weak nav, weak session] input, controller, idx in
					let depth = idx + (hasTabRoot ? 1 : 0)
					input.nativeDismiss = { [weak self, weak nav, weak controller, weak session] in
						// A retained page can regain the top position after a native pop.
						// Use the driver's committed path, never a stale captured origin
						// or a newer coordinator path that has not been bound to UIKit yet.
						guard let self, let nav, let session, let controller, self.navigation === nav,
							  self.session === session, let current = self.request, !self.reconciler.isReturning,
							  nav.topViewController === controller, self.reconciler.entries.last?.controller === controller,
							  nav.viewIfLoaded?.window != nil, nav.presentedViewController == nil,
							  !nav.isBeingDismissed, !controller.isMovingFromParent,
							  depth > 0, current.origin.count == depth, nav.transitionCoordinator == nil else { return }
						_ = session.applyShellReturn(Array(current.origin.prefix(depth - 1)), request: current)
					}
				}
			)
		}

		let result = reconciler.reconcile(
			in: nav,
			prefixController: { self.prefixController },
			preservedPrefix: { self.preservedPrefix },
			prefixChanged: newRoot || needsMount,
			desired: desired,
			motion: motion,
			managesTabBar: true,
			shouldAnimate: { _, _, _ in
				!self.needsMount && nav.viewIfLoaded?.window != nil && nav.presentedViewController == nil
					&& !nav.isBeingDismissed && !motion.reducesGeometry && !nav.viewControllers.isEmpty
			},
			detachRetiredInReverse: false,
			beforeMutation: {
				self.session = session
				self.request = request
				// Only a regular-width iPad needs a root bar for sidebar controls.
				self.hidesRootBar = root != nil && !ShellNavigationPolicy.showsSidebar(
					isPad: DeviceCapability.supportsSidebarNavigation,
					isRegularWidth: environment.horizontalSizeClass == .regular
				)
				if newRoot || self.needsMount {
					self.preservedPrefix.removeAll()
				}
				if let root {
					let page = self.tabRoot ?? root.makePage()
					self.tabRoot = page
					if newRoot {
						page.controller.navigationItem.largeTitleDisplayMode = .never
						if root.tab == .mine {
							self.mineColumn = WideMineColumn(page: page.controller)
							if root.selected { self.mineColumn?.loadViewIfNeeded() }
						} else {
							page.controller.title = NSLocalizedString(root.tab.titleKey, comment: "")
						}
					}
					if self.reconciler.entries.isEmpty, !desired.isEmpty, self.preservedPrefix.isEmpty,
					   let rootVC = self.prefixController, nav.viewControllers.count > 1,
					   nav.viewControllers.first === rootVC {
						self.preservedPrefix = Array(nav.viewControllers.dropFirst())
					}
					let rootKey = RootBindKey(
						tab: root.tab, selected: root.selected,
						isSceneActive: root.environment.isSceneActive,
						bottomInset: root.bottomInset, scrollTick: root.scrollTick, refreshTick: root.refreshTick,
						reducesMotion: root.motion.reducesGeometry, covers: currentCovers,
						horizontalSizeClass: root.environment.horizontalSizeClass,
						colorScheme: root.environment.colorScheme,
						dynamicTypeSize: root.environment.dynamicTypeSize,
						reduceTransparency: root.environment.effectiveReduceTransparency
					)
					if newRoot || self.lastRootBindKey != rootKey {
						self.lastRootBindKey = rootKey
						page.apply(root)
					}
				}
			}
		)
		guard let result else { return }
		needsMount = false
		if reconciler.entries.isEmpty { preservedPrefix.removeAll() }
		lastObservedCount = nav.viewControllers.count
		if (!result.didMutateStack || !result.didAnimate), let top = nav.topViewController {
			reconciler.updateNavigationBar(
				in: nav,
				showing: top,
				animated: false,
				prefixController: prefixController,
				hidesRootBar: hidesRootBar,
				updatesStatusBar: true,
				managesTabBar: true
			)
		}
		updateHandoff()
	}

	func historySource(id: UUID) -> UIView? {
		guard reconciler.entries.isEmpty, let mine = tabRoot?.controller as? MinePageController else { return nil }
		return mine.historyZoomSource(id: id)
	}

	private func updateHandoff() {
		let baseCount = 1 + preservedPrefix.count
		guard let entry = reconciler.entries.last, let request, let session,
			  session.coordinator.shellSelection == request.selection,
			  request.origin.count == controllers.count - baseCount,
			  navigation?.topViewController === entry.controller,
			  navigation?.viewIfLoaded?.window != nil else {
			handoffBinder.detach()
			return
		}
		handoffBinder.bind(destination: entry.destination, controller: entry.controller)
	}

	func navigationController(_ navigationController: UINavigationController,
							  animationControllerFor operation: UINavigationController.Operation,
							  from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
		reconciler.animationController(in: navigationController, operation: operation, from: fromVC, to: toVC)
	}

	func navigationController(_ navigationController: UINavigationController,
							  interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning)
		-> (any UIViewControllerInteractiveTransitioning)? {
		reconciler.interactionController(for: animationController)
	}

	func navigationController(_ nav: UINavigationController, willShow controller: UIViewController, animated: Bool) {
		guard nav === navigation else { return }
		if !reconciler.isApplying,
		   nav.viewControllers.count >= controllers.count,
		   nav.viewControllers.count < lastObservedCount {
			poppedUnmanagedInCurrentTurn = true
			Task { @MainActor [weak self] in self?.poppedUnmanagedInCurrentTurn = false }
		}
		reconciler.handleWillShow(
			controller,
			in: nav,
			animated: animated,
			prefixController: prefixController,
			preservedPrefix: preservedPrefix,
			currentToken: request,
			hidesRootBar: hidesRootBar,
			updatesStatusBar: true,
			managesTabBar: true
		)
	}

	func navigationController(_ nav: UINavigationController, didShow controller: UIViewController, animated: Bool) {
		guard nav === navigation else { return }
		let expectedCount = controllers.count
		let baseCount = 1 + preservedPrefix.count
		let currentPreserved = preservedPrefix
		reconciler.handleDidShow(
			controller,
			in: nav,
			prefixController: prefixController,
			preservedPrefix: currentPreserved,
			hidesRootBar: hidesRootBar,
			updatesStatusBar: true,
			managesTabBar: true,
			detachRetiredInReverse: false,
			commitNativePop: { [weak self] origin, remainingCount in
				guard let self, let session = self.session else { return false }
				let kept = max(0, remainingCount - baseCount)
				let path = Array(origin.origin.prefix(kept))
				guard origin.origin.count == expectedCount - baseCount else { return false }
				if session.applyShellReturn(path, request: origin)
					|| session.matchesCurrentShellPath(path, request: origin) {
					// A second native pop can arrive before the next observed shell update,
					// and a tab re-tap can clear coordinator state during UIKit's popToRoot.
					self.request = session.shellPathRequest(for: origin.selection, account: origin.account)
					return true
				}
				return false
			},
			onSettled: { [weak self] in
				guard let self else { return }
				if self.reconciler.entries.isEmpty { self.preservedPrefix.removeAll() }
				self.lastObservedCount = nav.viewControllers.count
				self.updateHandoff()
			}
		)
		if !reconciler.isApplying, controller === nav.topViewController {
			lastObservedCount = nav.viewControllers.count
		}
	}

	func detach() {
		handoffBinder.detach()
		request = nil
		preservedPrefix.removeAll()
		lastObservedCount = 0
		poppedUnmanagedInCurrentTurn = false
		if let navigation {
			if navigation.delegate === self { navigation.delegate = nil }
			NativeShellPopGesture.detach(from: navigation)
		}
		navigation = nil
		session = nil
		reconciler.detachAll(inReverse: true)
		tabRoot?.detach()
		tabRoot = nil
		mineColumn = nil
	}
}

@MainActor
enum LegacyBarAppearance {
	/// Before iOS 26 a tab bar turns fully transparent when UIKit finds no scroll view under it,
	/// so both appearances get the standard blur.
	static func applyTabBar(_ tabBar: UITabBar) {
		let appearance = UITabBarAppearance()
		appearance.configureWithDefaultBackground()
		if appearance.backgroundEffect == nil {
			appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
		}
		tabBar.standardAppearance = appearance
		tabBar.scrollEdgeAppearance = appearance
		tabBar.isTranslucent = true
	}

	static func applyNavigationBar(_ navigationBar: UINavigationBar) {
		let appearance = UINavigationBarAppearance()
		appearance.configureWithDefaultBackground()
		if appearance.backgroundEffect == nil {
			appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
		}
		navigationBar.standardAppearance = appearance
		navigationBar.scrollEdgeAppearance = appearance
		navigationBar.compactAppearance = appearance
		navigationBar.compactScrollEdgeAppearance = appearance
		navigationBar.isTranslucent = true
	}

	/// On iOS 18 grouped lists rest on their own background at the top and show the bar material once scrolled.
	static func applyTransparentScrollEdge(to navigationItem: UINavigationItem) {
		if #unavailable(iOS 26.0) {
			let transparent = UINavigationBarAppearance()
			transparent.configureWithTransparentBackground()
			navigationItem.scrollEdgeAppearance = transparent
			navigationItem.compactScrollEdgeAppearance = transparent
		}
	}
}

@MainActor
final class ShellTabSessions {
	@MainActor
	final class Stack {
		private final class StackNavigationController: UINavigationController {
			override func viewDidLoad() {
				super.viewDidLoad()
				view.backgroundColor = .systemBackground
				if #unavailable(iOS 26.0) {
					LegacyBarAppearance.applyNavigationBar(navigationBar)
				}
				NativeShellPopGesture.reassertIfAttached(to: self)
			}

			override var childForStatusBarHidden: UIViewController? {
				NativeRouteChrome.isPlayerPage(topViewController) ? topViewController : super.childForStatusBarHidden
			}

			override var childForStatusBarStyle: UIViewController? {
				topViewController ?? super.childForStatusBarStyle
			}

			override var childForHomeIndicatorAutoHidden: UIViewController? {
				topViewController ?? super.childForHomeIndicatorAutoHidden
			}
		}

		let controller: UINavigationController = StackNavigationController()
		let driver = SidebarStackDriver()
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
	}
	private(set) var stacks: [SidebarSelection: Stack] = [:]
	weak var owner: ShellTabController?

	func stack(_ selection: SidebarSelection) -> Stack {
		if let stack = stacks[selection] { return stack }
		let stack = Stack()
		stacks[selection] = stack
		return stack
	}

	func moveLibraryPages(toSidebar: Bool, coordinator: AppCoordinator) {
		let mine = SidebarSelection.tab(.mine)
		if toSidebar {
			guard coordinator.stack(for: .mine).isEmpty, let source = stacks[mine],
				  let row = SidebarDestination.myContent.first(where: { $0.root == source.driver.libraryRoot })
			else { return }
			source.driver.movePages(to: stack(.row(row)).driver)
		} else if coordinator.selectedTab == .mine,
				  let row = SidebarDestination.selected(tab: .mine, stack: coordinator.stack(for: .mine)),
				  let source = stacks[.row(row)], source.driver.libraryRoot == row.root {
			source.driver.movePages(to: stack(mine).driver)
		}
	}

	func retire(_ selection: SidebarSelection) {
		guard let stack = stacks.removeValue(forKey: selection) else { return }
		stack.history.cancelPending()
		stack.downloads.zoomSession.reset()
		stack.driver.detach()
	}
}

final class ShellTabController: UITabBarController, UITabBarControllerDelegate {
	func detailZoomSource(for route: Route) -> UIView? {
		guard let id = route.zoomSourceID, let sessions, sessions.owner === self,
			  let stack = sessions.stacks.values.first(where: { $0.controller === selectedViewController })
		else { return nil }
		if let top = stack.controller.topViewController,
		   let view = top.resolveZoomTransitionSource(for: id) {
			return view
		}
		return stack.driver.historySource(id: id)
	}

	override var childForStatusBarHidden: UIViewController? {
		selectedViewController ?? super.childForStatusBarHidden
	}

	override var childForStatusBarStyle: UIViewController? {
		selectedViewController ?? super.childForStatusBarStyle
	}

	override var childForHomeIndicatorAutoHidden: UIViewController? {
		selectedViewController ?? super.childForHomeIndicatorAutoHidden
	}

	private let accessory = NativeTabAccessoryDriver()
	let profile = NativeSidebarProfile()
	let profileSheet = PageNavigationSheet()
	private var sessions: ShellTabSessions?
	private var sidebarMode: Bool?
	private var lastSelected: SidebarSelection?
	private var lastSceneActive: Bool?
	private var boundOrigins: [SidebarSelection: [Route]] = [:]
	private var catalog: [UITab] = []
	private var compactOrder: [SidebarSelection] = []
	private var expandedOnce = false
	private var synchronizing = false
	private var select: ((SidebarSelection) -> Void)?
	private var bindStack: ((SidebarSelection, ShellTabSessions.Stack) -> Void)?
	private let focusBinder = ObservationBinder<Set<AppTab>>()
	var onSelectionCommitted: (() -> Void)?
	var onHorizontalSizeClassChanged: (() -> Void)?
	var onPlayerTransitionStateChanged: (() -> Void)?

	var isPoppingPlayerPage: Bool {
		sessions?.stacks.values.contains { $0.driver.isTransitioningFromPlayerPage } ?? false
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		delegate = self
		sidebar.delegate = self
		customizationIdentifier = "SwiftPili.root.tabs"
		if #unavailable(iOS 26.0) {
			LegacyBarAppearance.applyTabBar(tabBar)
		}
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: ShellTabController, _) in
			controller.onHorizontalSizeClassChanged?()
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if #unavailable(iOS 26.0) { accessory.layoutOverlay() }
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		// A phone can switch from a bottom bar to a vertical bar without a change
		// to the tab catalog. Use the traits of this controller in this scene.
		if #available(iOS 26.0, *) {
			let minimize = ShellNavigationPolicy.minimizesTabs(
				idiom: traitCollection.userInterfaceIdiom,
				width: traitCollection.horizontalSizeClass,
				verticalBar: traitCollection.shellUsesVerticalBar
			)
			let behavior: UITabBarController.MinimizeBehavior = minimize ? .onScrollDown : .automatic
			if tabBarMinimizeBehavior != behavior { tabBarMinimizeBehavior = behavior }
		}
	}

	func update(session: AppSceneSession, account: UInt64, showsSidebar: Bool, sessions: ShellTabSessions,
				environment: AppServiceEnvironment, motion: AppMotionPreferences, bottom: CGFloat) {
		loadViewIfNeeded()
		synchronizing = true
		defer { synchronizing = false }
		let revision = session.detailPresentation.shellRevision
		if sessions.owner !== self {
			sessions.owner?.detach()
			sessions.owner = self
		}
		self.sessions = sessions
		select = { [weak session] selection in
			session?.selectShell(selection, account: account, sidebar: showsSidebar, shellRevision: revision)
		}
		let supportsSidebar = DeviceCapability.supportsSidebarNavigation || showsSidebar
		bindStack = { [weak self, weak session, weak profile] selection, stack in
			guard let self, let session else { return }
			if case .row = selection, !showsSidebar, !self.compactOrder.contains(selection) { return }
			let request = session.shellPathRequest(for: selection, account: account)
			self.boundOrigins[selection] = request.origin
			let path = supportsSidebar ? NavigationProjection.contentStack(from: request.origin) : request.origin
			let nav = stack.controller
			stack.driver.onPlayerTransitionStateChanged = { [weak self] in
				self?.onPlayerTransitionStateChanged?()
			}
			switch selection {
			case .row(let row):
				stack.driver.bind(nav, session: session, row: row, request: request, path: path,
								  environment: environment, motion: motion, bottom: bottom, downloads: stack.downloads)
			case .tab(let tab):
				stack.driver.bind(nav, session: session, tab: tab, history: stack.history, request: request,
								  path: path, environment: environment, motion: motion, bottom: bottom,
								  downloads: stack.downloads)
			}
			if showsSidebar, let owner = nav.viewControllers.first { profile?.install(on: owner) }
		}
		let previousMode = sidebarMode
		sidebarMode = showsSidebar
		let nextOrder = showsSidebar ? session.bottomTabs.visible : session.bottomTabs.compact(including: session.coordinator.shellSelection)
		let orderChanged = nextOrder != compactOrder
		compactOrder = nextOrder
		if previousMode == nil {
			mode = supportsSidebar ? .tabSidebar : .tabBar
			let make: (SidebarSelection) -> UIViewController = { [weak self, weak session] selection in
				guard let self, let sessions = self.sessions else { return UIViewController() }
				let stack = sessions.stack(selection)
				if selection == session?.coordinator.shellSelection || self.boundOrigins[selection] != nil {
					self.bindStack?(selection, stack)
				}
				return stack.controller
			}
			catalog = NativeTabCatalog.make(sidebar: supportsSidebar, controller: make)
			if !supportsSidebar {
				catalog += SidebarDestination.myContent.map { row in
					UITab(title: NSLocalizedString(row.titleKey, comment: ""), image: UIImage(systemName: row.systemImage),
						  identifier: row.id) { _ in make(.row(row)) }
				}
			}
		} else if previousMode != showsSidebar {
			if !showsSidebar { profile.detach() }
			sessions.moveLibraryPages(toSidebar: showsSidebar, coordinator: session.coordinator)
		}
		if orderChanged || previousMode != showsSidebar {
			let compact = nextOrder.compactMap { NativeTabCatalog.tab(for: $0, in: catalog) }
			if !supportsSidebar, let search = compact.first(where: { $0 is UISearchTab }) {
				search.preferredPlacement = compact.last === search ? .automatic : .movable
			}
			if supportsSidebar {
				for tab in catalog {
					guard case .row(let row) = NativeTabCatalog.selection(for: tab) else { continue }
					let title = showsSidebar ? "" : NSLocalizedString(row.titleKey, comment: "")
					if tab.title != title { tab.title = title }
				}
				compactTabIdentifiers = compact.map(\.identifier)
			}
			expandedOnce = expandedOnce || showsSidebar
			let next = supportsSidebar && expandedOnce ? catalog : compact
			if !tabs.elementsEqual(next, by: { $0 === $1 }) { setTabs(next, animated: false) }
			if #unavailable(iOS 26.0) { LegacyBarAppearance.applyTabBar(tabBar) }
		}
		if showsSidebar {
			profile.update(on: self, perform: { [weak self, weak session] action in
				guard let self, let session, session.acceptsShellUpdate(account: account) else { return }
				self.openProfileAction(action, coordinator: session.coordinator, environment: environment)
			}) { [weak self, weak session] in
				guard let self, let session, session.acceptsShellUpdate(account: account) else { return }
				if environment.authManager.isLoggedIn {
					let mine = SidebarSelection.tab(.mine)
					if session.coordinator.shellSelection == mine,
					   let stack = self.sessions?.stacks[mine] {
						if session.coordinator.stack(for: .mine).isEmpty {
							if stack.controller.viewControllers.count > 1 {
								stack.controller.popToRootViewController(animated: !motion.reducesGeometry)
								return
							}
						} else {
							stack.driver.clearPreservedPrefix()
						}
					}
					self.select?(mine)
					self.onSelectionCommitted?()
				} else {
					session.coordinator.presentLogin()
				}
			}
		}
		let targetSelection = session.coordinator.shellSelection
		if let target = NativeTabCatalog.tab(for: targetSelection, in: tabs),
		   target !== selectedTab {
			if let stack = sessions.stacks[targetSelection], boundOrigins[targetSelection] == nil {
				bindStack?(targetSelection, stack)
			}
			selectedTab = target
		}
		if !focusBinder.isObserving {
			focusBinder.start(derive: { FocusFilterState.shared.hiddenTabs }, apply: { [weak self] hidden, _ in
				self?.applyFocusHiddenTabs(hidden)
			})
		} else {
			applyFocusHiddenTabs(FocusFilterState.shared.hiddenTabs)
		}
		let selection = session.coordinator.shellSelection
		if let target = NativeTabCatalog.tab(for: selection, in: tabs), target !== selectedTab {
			if let stack = sessions.stacks[selection], boundOrigins[selection] == nil {
				bindStack?(selection, stack)
			}
			selectedTab = target
		}
		let modeChanged = previousMode != nil && previousMode != showsSidebar
		let sceneActivityChanged = lastSceneActive != nil && lastSceneActive != environment.isSceneActive
		lastSceneActive = environment.isSceneActive
		let previousSelection = lastSelected
		lastSelected = selection
		for (key, stack) in sessions.stacks {
			let bound = boundOrigins[key]
			let origin = session.shellPathRequest(for: key, account: account).origin
			let needsBind: Bool
			if key == selection || key == previousSelection {
				needsBind = true
			} else if let bound {
				needsBind = modeChanged || sceneActivityChanged || bound != origin
			} else {
				needsBind = !origin.isEmpty
			}
			if needsBind {
				bindStack?(key, stack)
			}
		}
		syncSelectedStackTabBar(animated: false)
		accessory.update(on: self, session: session, account: account, motion: motion)
	}

	private func syncSelectedStackTabBar(animated: Bool) {
		guard let sessions,
			  let nav = selectedViewController as? UINavigationController,
			  let stack = sessions.stacks.values.first(where: { $0.controller === nav }) else { return }
		let isSidebarRegular = mode == .tabSidebar && traitCollection.horizontalSizeClass == .regular
		let shouldHide = !isSidebarRegular && stack.driver.hidesTabBarForVisibleController
		if isTabBarHidden != shouldHide {
			setTabBarHidden(shouldHide, animated: animated)
		}
	}

	/// Hides Focus-filtered root tabs and moves off a tab that just became hidden.
	private func applyFocusHiddenTabs(_ hidden: Set<AppTab>) {
		for tab in tabs {
			guard case .tab(let item)? = NativeTabCatalog.selection(for: tab) else { continue }
			let hide = hidden.contains(item)
			if tab.isHidden != hide { tab.isHidden = hide }
		}
		guard let selected = selectedTab, selected.isHidden,
			  let fallback = NativeTabCatalog.tab(for: .tab(.mine), in: tabs) else { return }
		if let sessions, boundOrigins[.tab(.mine)] == nil {
			bindStack?(.tab(.mine), sessions.stack(.tab(.mine)))
		}
		selectedTab = fallback
		syncSelectedStackTabBar(animated: false)
		select?(.tab(.mine))
		if !synchronizing { onSelectionCommitted?() }
	}

	func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
		guard !synchronizing, tabBarController === self,
			  let key = NativeTabCatalog.selection(for: tab),
			  let sessions, boundOrigins[key] == nil else { return true }
		let stack = sessions.stack(key)
		bindStack?(key, stack)
		return true
	}

	func tabBarController(_ tabBarController: UITabBarController, didSelectTab tab: UITab, previousTab: UITab?) {
		guard !synchronizing, tabBarController === self, let key = NativeTabCatalog.selection(for: tab),
			  NativeTabCatalog.tab(for: key, in: tabs) === tab else { return }
		if let sessions, boundOrigins[key] == nil {
			bindStack?(key, sessions.stack(key))
		}
		if tab === previousTab,
		   let stack = sessions?.stacks[key],
		   stack.driver.consumeRecentUnmanagedPop() {
			syncSelectedStackTabBar(animated: false)
			return
		}
		syncSelectedStackTabBar(animated: false)
		select?(key)
		onSelectionCommitted?()
	}

	func detach() {
		delegate = nil
		sidebar.delegate = nil
		catalog.removeAll()
		compactOrder.removeAll()
		expandedOnce = false
		lastSelected = nil
		lastSceneActive = nil
		boundOrigins.removeAll()
		profileSheet.dismiss(animated: false)
		focusBinder.stop()
		select = nil
		bindStack = nil
		onSelectionCommitted = nil
		onHorizontalSizeClassChanged = nil
		onPlayerTransitionStateChanged = nil
		accessory.detach()
		profile.detach()
		if let sessions, sessions.owner === self {
			for selection in Array(sessions.stacks.keys) { sessions.retire(selection) }
			sessions.owner = nil
		}
		sessions = nil
	}
}

/// A pop reveals the previous page without a dimming layer or opacity animation.
/// UIKit still owns the navigation bar, gesture admission and stack callbacks.
@MainActor
final class ShellPopAnimator: NSObject, UIViewControllerAnimatedTransitioning {
	private weak var pan: UIPanGestureRecognizer?
	private var interaction: UIPercentDrivenInteractiveTransition?

	static func make(in navigation: UINavigationController, operation: UINavigationController.Operation,
					 from: UIViewController, to: UIViewController) -> ShellPopAnimator? {
		guard operation == .pop, from.preferredTransition == nil, to.preferredTransition == nil else { return nil }
		// Only drive our custom full-screen pan gesture; standard edge/content pops stay on UIKit's native
		// animator so Liquid Glass UITabBar and UINavigationBar track the finger seamlessly.
		guard let fullScreen = NativeShellPopGesture.activeFullScreenPopGesture(for: navigation),
			  fullScreen.state == .began || fullScreen.state == .changed else {
			return nil
		}
		return ShellPopAnimator(pan: fullScreen)
	}

	init(pan: UIPanGestureRecognizer? = nil) {
		self.pan = pan
		super.init()
	}

	func interactionController() -> UIPercentDrivenInteractiveTransition? {
		guard let pan else { return nil }
		if let interaction { return interaction }
		let driver = UIPercentDrivenInteractiveTransition()
		driver.completionCurve = .easeOut
		interaction = driver
		pan.addTarget(self, action: #selector(track(_:)))
		if pan.state == .ended || pan.state == .cancelled || pan.state == .failed {
			Task { @MainActor [weak self, weak pan] in
				guard let self, let pan else { return }
				self.track(pan)
			}
		}
		return driver
	}

	@objc private func track(_ sender: UIPanGestureRecognizer) {
		guard let interaction, let view = sender.view else { return }
		let sign: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
		let progress = min(1, max(0, sign * sender.translation(in: view).x / max(1, view.bounds.width)))
		switch sender.state {
		case .changed:
			interaction.update(progress)
		case .ended:
			let velocity = sign * sender.velocity(in: view).x
			let finish = velocity > 650 || (velocity > -350 && progress >= 0.4)
			if finish { interaction.finish() } else { interaction.cancel() }
		case .cancelled, .failed:
			interaction.cancel()
		default: break
		}
	}

	func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
		0.32
	}

	func animateTransition(using context: any UIViewControllerContextTransitioning) {
		guard let outgoing = context.view(forKey: .from), let incoming = context.view(forKey: .to),
			  let destination = context.viewController(forKey: .to) else {
			context.completeTransition(false)
			return
		}
		let container = context.containerView
		let frame = context.finalFrame(for: destination)
		let bounds = frame.isEmpty ? container.bounds : frame
		let distance = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -bounds.width : bounds.width
		let start = outgoing.center
		let end = CGPoint(x: bounds.midX, y: bounds.midY)

		UIView.performWithoutAnimation {
			incoming.isHidden = false
			incoming.alpha = 1
			incoming.transform = .identity
			incoming.frame = bounds
			container.insertSubview(incoming, belowSubview: outgoing)
			incoming.layoutIfNeeded()
			incoming.center.x = end.x - distance * 0.25
		}
		let curve: UIView.AnimationOptions = context.isInteractive ? .curveLinear : .curveEaseInOut
		UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: curve) {
			incoming.center = end
			outgoing.center.x = start.x + distance
		} completion: { _ in
			let completed = !context.transitionWasCancelled
			if !completed {
				incoming.removeFromSuperview()
				outgoing.center = start
			} else {
				incoming.center = end
			}
			context.completeTransition(completed)
		}
	}

	func animationEnded(_ transitionCompleted: Bool) {
		pan?.removeTarget(self, action: #selector(track(_:)))
		interaction = nil
	}
}

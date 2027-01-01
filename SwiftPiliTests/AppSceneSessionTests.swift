import Observation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor @Observable
private final class SceneTestAccount {
	var revision: UInt64 = 1
}

@MainActor
struct AppSceneSessionTests {
	@Test func failedStorageOpenCanRetryAndConcurrentScenesShareOneContainer() async throws {
		let bootstrap = AppStorageBootstrap()
		enum Failure: Error { case unavailable }
		await #expect(throws: Failure.unavailable) {
			_ = try await bootstrap.container { throw Failure.unavailable }
		}
		async let first = bootstrap.container { try AppStorageContainer.makeInMemoryModelContainer() }
		async let second = bootstrap.container { try AppStorageContainer.makeInMemoryModelContainer() }
		let (a, b) = try await (first, second)
		#expect(a === b)
		#expect(AppStorageContainer.isInMemory(a))
		let next = try await bootstrap.container { throw Failure.unavailable }
		#expect(next === a)
	}

	@Test func onlyPhoneDisplayChangesRefreshOrientationPolicy() {
		func traits(_ idiom: UIUserInterfaceIdiom, _ width: UIUserInterfaceSizeClass,
					_ height: UIUserInterfaceSizeClass) -> UITraitCollection {
			UITraitCollection {
				$0.userInterfaceIdiom = idiom
				$0.horizontalSizeClass = width
				$0.verticalSizeClass = height
			}
		}
		let cover = traits(.phone, .compact, .regular)
		let widePhone = traits(.phone, .regular, .compact)
		let inner = traits(.phone, .regular, .regular)
		#expect(AppOrientation.lockPolicyChanged(from: widePhone, to: inner))
		#expect(AppOrientation.lockPolicyChanged(from: inner, to: cover))
		#expect(!AppOrientation.lockPolicyChanged(from: cover, to: widePhone))
		#expect(!AppOrientation.lockPolicyChanged(from: traits(.pad, .compact, .regular),
												  to: traits(.pad, .regular, .regular)))
	}

	@Test func routeEnvironmentKeepsWindowAndLinkOverridesLocal() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let origin = ContentLinkLifetime()
		let sceneID = UUID()
		var root = AppServiceEnvironment()
		root.appSceneID = sceneID
		root.modelContext = store.mainContext
		root.contentLinkContext = origin.capture()
		root.applyUIKitTraits(UITraitCollection(horizontalSizeClass: .regular))
		var detail = root
		detail.appSurface = .cinematic
		detail.contentLinkContext = nil
		detail.applyUIKitTraits(UITraitCollection(horizontalSizeClass: .compact))
		#expect(root.horizontalSizeClass == .regular && detail.horizontalSizeClass == .compact)
		#expect(root.contentLinkContext?.presentationID == origin.id)
		#expect(root.appSurface == .standard)
		#expect(detail.modelContext === store.mainContext)
		#expect(detail.appSceneID == sceneID)
		let other = AppServiceEnvironment()
		#expect(other.appSceneID == nil && other.contentLinkContext == nil)
	}

	@Test func nativeTabsDistinguishProgrammaticSelectionAndRetireOldController() throws {
		let scene = session()
		scene.attach(account: 1)
		let sessions = ShellTabSessions()
		let first = ShellTabController()
		let replacement = ShellTabController()
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		env.horizontalSizeClass = .compact
		func update(_ tabs: ShellTabController) {
			tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
						environment: env, motion: .current, bottom: 0)
		}
		defer { first.detach(); replacement.detach(); scene.detach() }
		update(first)
		scene.coordinator.select(.tab(.search))
		let tick = scene.coordinator.scrollToTopTick
		update(first)
		let search = try #require(first.selectedTab)
		#expect(NativeTabCatalog.selection(for: search) == .tab(.search))
		update(first)
		#expect(scene.coordinator.scrollToTopTick == tick)
		first.tabBarController(first, didSelectTab: search, previousTab: search)
		#expect(scene.coordinator.scrollToTopTick == tick + 1)
		update(replacement)
		let active = sessions.stack(.tab(.search))
		first.detach()
		first.tabBarController(first, didSelectTab: search, previousTab: search)
		#expect(sessions.owner === replacement && sessions.stack(.tab(.search)) === active)
		#expect(scene.coordinator.scrollToTopTick == tick + 1)
	}

	@Test(arguments: [AppTab.home, .dynamics, .live, .mine, .search])
	func compactSidebarRestoresRootNavigationBarAfterPop(tab: AppTab) throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		environment.horizontalSizeClass = .compact
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		let selection = SidebarSelection.tab(tab)
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)
		func bind(_ path: [Route]) {
			scene.coordinator.updateShellStack(path, for: selection, hidingDetail: false)
			driver.bind(nav, session: scene, tab: tab, history: history,
						request: scene.shellPathRequest(for: selection, account: 1), path: path,
						environment: environment, motion: .current, bottom: 0, downloads: downloads)
		}

		bind([])
		let root = try #require(nav.topViewController)
		#expect(nav.isNavigationBarHidden)

		bind([.myBangumi])
		#expect(nav.viewControllers.count == 2 && nav.viewControllers.first === root)
		#expect(!nav.isNavigationBarHidden)

		bind([])
		#expect(nav.viewControllers.count == 1 && nav.topViewController === root)
		#expect(nav.isNavigationBarHidden)
	}

	@Test func detailTransitionMenuAppliesToNewPagesWithMatchingCovers() throws {
		final class Source: UIViewController, ZoomTransitionSourceProviding {
			let token = UUID()
			func zoomTransitionSourceView(for token: UUID) -> UIView? { token == self.token ? view : nil }
		}
		let defaults = UserDefaults.standard
		let key = DetailTransitionStyle.storageKey
		let saved = defaults.object(forKey: key)
		defer { defaults.set(saved, forKey: key) }
		defaults.removeObject(forKey: key)
		#expect(DetailTransitionStyle.current == .edgeSwipe)
		#expect(SettingsSearchCatalog.search("Zoom").contains { $0.id == "appearance.detailTransition" })
		#expect(SettingsSearchCatalog.search("侧滑").contains { $0.id == "appearance.detailTransition" })
		let settings = SettingsCategoryController(screen: .category(.appearanceLayout))
		defer { settings.tearDown() }
		let row = try #require(settings.appearanceSections().flatMap(\.rows).first {
			$0.title == String(localized: "Detail Page Transition")
		})
		guard case .menu(let choices) = row.control else { Issue.record("Missing transition menu"); return }
		try #require(choices.count == 2)
		#expect(choices[0].selected && !choices[1].selected)

		let scene = session()
		scene.attach(account: 1)
		let driver = SidebarStackDriver()
		defer { driver.detach(); scene.detach() }
		let nav = UINavigationController()
		let downloads = DownloadsRouteState()
		let history = MineHistorySession()
		let selection = SidebarSelection.tab(.home)
		var environment = AppServiceEnvironment()
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		environment.modelContext = store.mainContext
		environment.horizontalSizeClass = .compact
		func bind(_ path: [Route], reduced: Bool = false) {
			scene.coordinator.updateShellStack(path, for: selection, hidingDetail: false)
			driver.bind(nav, session: scene, tab: .home, history: history,
						request: scene.shellPathRequest(for: selection, account: 1), path: path,
						environment: environment, motion: .init(reduceMotion: reduced, prefersCrossFade: false),
						bottom: 0, downloads: downloads)
		}
		bind([])
		let root = try #require(nav.topViewController)
		let source = Source()
		root.addChild(source)
		source.didMove(toParent: root)
		let route = Route.liveRoom(777, zoom: .init(id: source.token))
		bind([route])
		try #require(nav.viewControllers.count == 2)
		#expect(nav.topViewController?.preferredTransition == nil)
		choices[1].select()
		#expect(DetailTransitionStyle.current == .zoom)
		#expect(nav.topViewController?.preferredTransition == nil)
		bind([])
		bind([route])
		#expect(nav.topViewController?.preferredTransition != nil)
		bind([])
		bind([route], reduced: true)
		#expect(nav.topViewController?.preferredTransition == nil)
		bind([])
		bind([.liveRoom(777, zoom: .init(id: UUID()))])
		#expect(nav.topViewController?.preferredTransition == nil)
		choices[0].select()
		#expect(DetailTransitionStyle.current == .edgeSwipe)
		defaults.set("unknown", forKey: key)
		#expect(DetailTransitionStyle.current == .edgeSwipe)
	}

	@Test(arguments: [false, true])
	func interactivePopCanCancelAndFinish(offline: Bool) async throws {
		guard !AppMotionPreferences.current.reducesGeometry else { return }
		final class TestPan: UIPanGestureRecognizer {
			var offset: CGFloat = 0
			override func translation(in view: UIView?) -> CGPoint { CGPoint(x: offset, y: 0) }
			override func velocity(in view: UIView?) -> CGPoint { .zero }
			func advance(to next: UIGestureRecognizer.State) { state = next }
		}
		final class InteractiveDriver: NSObject, UINavigationControllerDelegate {
			let base = SidebarStackDriver()
			let pan: TestPan
			init(pan: TestPan) { self.pan = pan }
			func navigationController(_ nav: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
									  from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
				operation == .pop && (pan.state == .began || pan.state == .changed) ? ShellPopAnimator(pan: pan) : nil
			}
			func navigationController(_ nav: UINavigationController,
									  interactionControllerFor animator: any UIViewControllerAnimatedTransitioning)
				-> (any UIViewControllerInteractiveTransitioning)? {
				(animator as? ShellPopAnimator)?.interactionController()
			}
			func navigationController(_ nav: UINavigationController, willShow vc: UIViewController, animated: Bool) {
				base.navigationController(nav, willShow: vc, animated: animated)
			}
			func navigationController(_ nav: UINavigationController, didShow vc: UIViewController, animated: Bool) {
				base.navigationController(nav, didShow: vc, animated: animated)
			}
		}
		let window = UIWindow(windowScene: try await activeMessageTestScene(needsKeyWindow: true))
		let nav = UINavigationController()
		let testPan = TestPan()
		let driver = InteractiveDriver(pan: testPan)
		nav.delegate = driver
		let root = UIViewController()
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let route = Route.offlinePlayer("missing")
		coordinator.navigate(to: route)
		let session = OfflinePlayerSession(pagingContext: .single("missing"),
			routePosition: coordinator.playerRoutePosition(for: route), coordinator: coordinator,
			downloads: [], regularWidth: false)
		let target = PlayerViewportTarget()
		let detail = offline ? OfflinePlayerSessionController(session: session, target: target) : UIViewController()
		root.view.backgroundColor = .systemBackground
		detail.view.backgroundColor = .systemBackground
		nav.setViewControllers([root, detail], animated: false)
		window.rootViewController = nav
		window.isHidden = false
		nav.view.addGestureRecognizer(testPan)
		defer {
			window.isHidden = true
			nav.delegate = nil
			(detail as? OfflinePlayerSessionController)?.tearDown()
			withExtendedLifetime(driver) {}
		}
		try await Task.sleep(for: .milliseconds(120))
		let original = detail.view.frame
		for cancel in [true, false] {
			let pan = testPan
			pan.offset = 0
			pan.advance(to: .began)
			nav.popViewController(animated: true)
			try await Task.sleep(for: .milliseconds(70))
			#expect(nav.transitionCoordinator?.isInteractive == true)
			let sign: CGFloat = nav.view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
			pan.offset = nav.view.bounds.width * sign * 0.6
			pan.advance(to: .changed)
			try await Task.sleep(for: .milliseconds(70))
			#expect(abs((nav.transitionCoordinator?.percentComplete ?? 0) - 0.6) < 0.02)
			if offline {
				#expect(!session.departing)
				#expect(detail.view.isUserInteractionEnabled)
			}
			pan.advance(to: cancel ? .cancelled : .ended)
			try await Task.sleep(for: .milliseconds(550))
			#expect(nav.transitionCoordinator == nil)
			#expect(nav.topViewController === (cancel ? detail : root), "Cancelled: \(cancel)")
			#expect(nav.topViewController?.view.frame == original)
			if offline && cancel {
				#expect(!session.departing)
				#expect(detail.view.isUserInteractionEnabled)
				#expect(!detail.view.accessibilityElementsHidden)
				#expect(target.controller?.parent === detail)
				#expect(nav.isNavigationBarHidden)
			} else if offline {
				#expect(target.controller == nil)
			}
		}
	}

	@Test func popKeepsBackgroundBrightnessStable() async throws {
		guard !AppMotionPreferences.current.reducesGeometry else { return }
		final class AnimatorDelegate: NSObject, UINavigationControllerDelegate {
			func navigationController(_ nav: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
									  from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
				operation == .pop ? ShellPopAnimator() : nil
			}
		}
		let scene = try await activeMessageTestScene(needsKeyWindow: true)
		let window = UIWindow(windowScene: scene)
		window.windowLevel = .normal + 1
		let nav = UINavigationController()
		let delegate = AnimatorDelegate()
		nav.delegate = delegate
		defer {
			window.isHidden = true
			nav.delegate = nil
			withExtendedLifetime(delegate) {}
		}
		// Verify custom ShellPopAnimator never applies a dimming veil over matching backgrounds.
		let root = UIViewController()
		let next = UIViewController()
		window.rootViewController = nav
		window.isHidden = false
		for style in [UIUserInterfaceStyle.light, .dark] {
			window.overrideUserInterfaceStyle = style
			let color: UIColor = .systemBackground
			root.view.backgroundColor = color
			next.view.backgroundColor = color
			nav.setViewControllers([root, next], animated: false)
			try await Task.sleep(for: .milliseconds(400))
			let started = CACurrentMediaTime()
			nav.popViewController(animated: true)
			#expect(nav.transitionCoordinator != nil)
			let format = UIGraphicsImageRendererFormat()
			format.scale = 1
			format.preferredRange = .standard
			let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
			var samples: [Int] = []
			while CACurrentMediaTime() - started < 0.65 {
				let image = renderer.image { _ in
					window.drawHierarchy(in: window.bounds.offsetBy(dx: -12, dy: -320), afterScreenUpdates: false)
				}
				if let data = image.cgImage?.dataProvider?.data, let pointer = CFDataGetBytePtr(data) {
					samples.append(Int(pointer[0]))
				}
				try await Task.sleep(for: .milliseconds(12))
			}
			#expect(nav.topViewController === root)
			#expect(samples.count >= 3)
			#expect((samples.max() ?? 255) - (samples.min() ?? 0) <= 2)
		}
	}

	@Test func compactChatProfileCanReturnTwiceBeforeShellRefresh() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		environment.horizontalSizeClass = .compact
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let selection = SidebarSelection.tab(.search)
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)
		func bind() {
			let request = scene.shellPathRequest(for: selection, account: 1)
			driver.bind(nav, session: scene, tab: .search, history: history, request: request,
						path: request.origin, environment: environment, motion: .current,
						bottom: 0, downloads: downloads)
		}
		let chat = Route.chat(talkerId: 123, name: "Test", face: nil)
		scene.coordinator.navigate(to: .messages)
		scene.coordinator.navigate(to: chat)
		bind()
		let conversation = try #require(nav.topViewController as? MessageCenterController)
		#expect(!conversation.hidesBottomBarWhenPushed)
		#expect(driver.hidesTabBar(for: conversation))
		conversation.beginAppearanceTransition(true, animated: false)
		conversation.endAppearanceTransition()
		let avatar = try #require(conversation.navigationItem.rightBarButtonItem?.customView as? UIButton)
		avatar.sendActions(for: .touchUpInside)
		#expect(scene.coordinator.stack(for: .search) == [.messages, chat, .userSpace(123)])
		bind()
		nav.delegate = nil
		func back() throws {
			nav.popViewController(animated: false)
			let top = try #require(nav.topViewController)
			driver.navigationController(nav, willShow: top, animated: false)
			driver.navigationController(nav, didShow: top, animated: false)
		}
		try back()
		#expect(nav.topViewController === conversation)
		#expect(scene.coordinator.stack(for: .search) == [.messages, chat])
		// A cancelled swipe must leave the conversation and the next back action intact.
		let center = try #require(nav.viewControllers.dropFirst().first as? MessageCenterController)
		driver.navigationController(nav, willShow: center, animated: true)
		driver.navigationController(nav, didShow: conversation, animated: true)
		#expect(nav.topViewController === conversation)
		try back()
		#expect(scene.coordinator.stack(for: .search) == [.messages])
		#expect(nav.viewControllers.count == 2)
		center.notificationNavigation.open(.init(tab: .system, model: MessageCenterViewModel()),
										   from: center, coordinator: scene.coordinator)
		#expect(nav.viewControllers.count == 3)
		try back()
		#expect(nav.topViewController === center)
		try back()
		#expect(scene.coordinator.stack(for: .search).isEmpty)
		#expect(nav.viewControllers.count == 1)
	}

	@Test func wideMinePreservesNativeSettingsAndReadableColumn() throws {
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		let selection = SidebarSelection.tab(.mine)
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)
		func bind(_ inset: CGFloat) {
			driver.bind(nav, session: scene, tab: .mine, history: history,
						request: scene.shellPathRequest(for: selection, account: 1), path: [],
						environment: .init(), motion: .current, bottom: inset, downloads: downloads)
		}
		bind(0)
		let root = try #require(nav.viewControllers.first)
		let mine = try #require(root.children.first as? MinePageController)
		root.view.frame = CGRect(x: 0, y: 0, width: ReadableWidth.form + 200, height: 900)
		root.view.layoutIfNeeded()
		mine.view.layoutIfNeeded()
		#expect(mine.view.frame == root.view.bounds)
		#expect(root.contentScrollView(for: .top) === mine.tableView)
		#expect(mine.additionalSafeAreaInsets.left == 0 && mine.additionalSafeAreaInsets.right == 0)
		let settings = UIViewController()
		nav.pushViewController(settings, animated: false)
		bind(80)
		#expect(nav.topViewController === settings)
		nav.popViewController(animated: false)
		#expect(nav.topViewController === root && scene.coordinator.stack(for: .mine).isEmpty)
		#expect(mine.libraryNavigationOwner === root)
	}

	@Test func nativeSidebarPreservesRootAndCommitsOnlyFinishedPops() throws {
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let row = try #require(SidebarDestination.myContent.first { $0.root == .myBangumi })
		let selection = SidebarSelection.row(row)
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)
		let stack: [Route] = [.favoriteDetail(42, "Test")]
		scene.coordinator.updateShellStack(stack, for: selection, hidingDetail: false)
		func bind() {
			let request = scene.shellPathRequest(for: selection, account: 1)
			driver.bind(nav, session: scene, row: row, request: request,
						path: NavigationProjection.contentStack(from: request.origin),
						environment: .init(), motion: .current, bottom: 0, downloads: DownloadsRouteState())
		}
		bind()
		let root = try #require(nav.viewControllers.first)
		let detail = try #require(nav.topViewController)
		bind()
		#expect(nav.viewControllers.count == 2 && nav.viewControllers.first === root)
		#expect(nav.topViewController === detail)
		nav.delegate = nil
		nav.setViewControllers([root], animated: false)
		driver.navigationController(nav, willShow: root, animated: true)
		nav.setViewControllers([root, detail], animated: false)
		driver.navigationController(nav, didShow: detail, animated: true)
		#expect(scene.coordinator.sidebarRowStack(for: row) == stack)
		nav.setViewControllers([root], animated: false)
		driver.navigationController(nav, willShow: root, animated: true)
		driver.navigationController(nav, didShow: root, animated: true)
		#expect(scene.coordinator.sidebarRowStack(for: row).isEmpty)
		bind()
		#expect(nav.viewControllers.count == 1 && nav.topViewController === root)
	}

	@Test func nativeSidebarRejectsRetiredReturn() throws {
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let row = try #require(SidebarDestination.myContent.first { $0.root == .myBangumi })
		let selection = SidebarSelection.row(row)
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)
		let path: [Route] = [.favoriteDetail(42, "Test")]
		scene.coordinator.updateShellStack(path, for: selection, hidingDetail: false)
		driver.bind(nav, session: scene, row: row, request: scene.shellPathRequest(for: selection, account: 1),
					path: path, environment: .init(), motion: .current, bottom: 0, downloads: DownloadsRouteState())
		let root = try #require(nav.viewControllers.first)
		let detail = try #require(nav.topViewController)
		nav.delegate = nil
		nav.setViewControllers([root], animated: false)
		driver.navigationController(nav, willShow: root, animated: true)
		scene.coordinator.select(.tab(.home))
		driver.navigationController(nav, didShow: root, animated: true)
		#expect(scene.coordinator.sidebarRowStack(for: row) == path)
		#expect(nav.topViewController === detail)
	}

	@Test func pushedPagesPreserveInputAndRetireLibraryChildren() throws {
		let nav = AppCoordinator(playbackHookProvider: { nil })
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		func input(_ destination: NativeRouteDestination, bottom: CGFloat = 34) -> NativeRouteInput {
			.init(destination: destination, coordinator: nav, environment: env, motion: .current,
				  bottomInset: bottom, scrollTick: 3, covers: CoverPresentationStore.shared.presentation)
		}
		let search = input(.search(.article, "initial"))
		let page = search.makePage()
		defer { page.detach() }
		page.apply(search, initial: true)
		let bar = try #require(page.controller.navigationItem.titleView as? UISearchBar)
		#expect(bar.text == "initial")
		bar.text = "draft"
		page.apply(input(search.destination, bottom: 86))
		#expect(bar.text == "draft")
		let chat = input(.chat(1, "test", nil))
		#expect(chat.host.keyboardDismissMode == .interactive)
		let library = input(.library(.myBangumi))
		let host = library.makePage()
		host.apply(library, initial: true)
		let child = try #require(host.controller.children.first as? MyBangumiPageController)
		host.apply(input(library.destination, bottom: 86))
		#expect(child.parent === host.controller)
		host.detach()
		host.apply(library)
		#expect(child.parent == nil && host.controller.children.isEmpty)
	}

	@Test func shellOverlaysTransferMiniAndPassThroughEmptySpace() throws {
		let scene = session()
		let root = ShellOverlayController()
		let detail = ShellOverlayController()
		let coverLinks = ContentLinkLifetime()
		func bind(_ controller: ShellOverlayController, showingDetail: Bool) {
			let isRoot = controller === root
			let mini = MiniPlayerStageView.Configuration.shell(
				top: 52, bottom: isRoot ? 68 : 20, margin: isRoot ? 12 : 16, covered: false,
				sceneID: scene.id, environment: .init(), motion: .current)
			controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
			controller.bind(session: scene, links: (isRoot ? scene.rootLinks : coverLinks).capture(),
							mini: isRoot && showingDetail ? nil : mini, noticePadding: isRoot ? 54 : 0,
							undoPadding: isRoot ? 74 : nil, blocked: isRoot && showingDetail,
							reduceTransparency: false, reduceMotion: true)
			controller.view.layoutIfNeeded()
		}
		bind(root, showingDetail: false)
		let first = try #require(root.view.subviews.compactMap { $0 as? MiniPlayerStageView }.first)
		let undo = try #require(root.view.subviews.compactMap { $0 as? ContentFilterUndoToastHost }.first)
		bind(root, showingDetail: false)
		#expect(root.children.count == 1 && root.view.subviews.last === root.children.first?.view)
		#expect(first.superview === root.view && first.frame == root.view.bounds)
		#expect(root.view.hitTest(CGPoint(x: 60, y: 160), with: nil) == nil)
		bind(root, showingDetail: true)
		bind(detail, showingDetail: true)
		#expect(first.superview == nil && !undo.isUserInteractionEnabled)
		#expect(detail.view.subviews.contains { $0 is MiniPlayerStageView })
		#expect(!detail.view.subviews.contains { $0 is ContentFilterUndoToastHost })
		detail.detach()
		bind(root, showingDetail: false)
		#expect(undo.isUserInteractionEnabled && root.view.subviews.last === root.children.first?.view)
		root.detach()
		root.detach()
		#expect(root.children.isEmpty && root.view.subviews.isEmpty && detail.view.subviews.isEmpty)
	}

	@Test func tabFactoriesKeepNativeControllersAndRetireOnce() throws {
		let nav = AppCoordinator(playbackHookProvider: { nil })
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		for tab in AppTab.allCases {
			let input = ShellRootInput(coordinator: nav, environment: env, history: MineHistorySession(),
									   motion: .current, bottomInset: 52, tab: tab, selected: false, scrollTick: 3)
			let page = input.makePage()
			switch tab {
			case .home: #expect(page.controller is HomePageController)
			case .dynamics: #expect(page.controller is DynamicsPageController)
			case .live: #expect(page.controller is LiveListPageController)
			case .mine: #expect(page.controller is MinePageController)
			case .search: #expect(page.controller is SearchPageController)
			}
			#expect(input.host.keyboardDismissMode == (tab == .search ? .interactive : .onDrag))
			#expect(!input.host.isTabSelected && input.host.bottomSafeAreaInset == 52)
			let original = page.controller
			page.apply(input, initial: true)
			page.apply(input)
			#expect(page.controller === original)
			page.detach()
			page.detach()
			page.apply(input)
		}
	}

	@Test func aFoldOutsideTheVisiblePaneCannotProduceAnInvertedFrame() throws {
		let safe = CGRect(x: 30, y: 310, width: 800, height: 550)
		let above = CGRect(x: 0, y: 30, width: 900, height: 28)
		let below = above.offsetBy(dx: 0, dy: 1_050)
		#expect(DetailSplitPolicy.horizontalPanes(in: safe, division: above) == nil)
		#expect(DetailSplitPolicy.horizontalPanes(in: safe, division: below) == nil)
		let centered = above.offsetBy(dx: 0, dy: 535)
		let panes = try #require(DetailSplitPolicy.horizontalPanes(in: safe, division: centered))
		#expect(safe.contains(panes.primary) && safe.contains(panes.companion))
		#expect(panes.primary.maxY == centered.minY)
		#expect(panes.companion.minY == centered.maxY)
	}

	@Test func divisionChangesInvalidateOnlyTheirOwnWindowWithoutResizing() {
		let frame = CGRect(x: 0, y: 0, width: 835, height: 669)
		let window = DivisionTrackingWindow(frame: frame)
		let sibling = UIWindow(frame: frame)
		let receiver = UIView(frame: frame)
		let other = UIView(frame: frame)
		window.addSubview(receiver)
		sibling.addSubview(other)
		receiver.updateTraitsIfNeeded()
		other.updateTraitsIfNeeded()
		var changes = 0
		var otherChanges = 0
		receiver.trackDivisionLayout { changes += 1 }
		other.trackDivisionLayout { otherChanges += 1 }
		let book = CGRect(x: 397, y: 0, width: 40, height: 669)
		let tabletop = CGRect(x: 0, y: 315, width: 835, height: 40)
		func publish(_ division: CGRect?) {
			window.publishDivisionChange(division)
			window.updateTraitsIfNeeded()
			receiver.updateTraitsIfNeeded()
			other.updateTraitsIfNeeded()
		}
		publish(nil)
		#expect(changes == 0)
		publish(book)
		#expect(changes == 1)
		publish(book)
		#expect(changes == 1)
		publish(book.offsetBy(dx: 20, dy: 0))
		publish(tabletop)
		publish(nil)
		#expect(changes == 4)
		#expect(otherChanges == 0)
		#expect(receiver.bounds.size == frame.size)
	}

	@Test func divisionTracksFoldRotationAndFlatteningInOneLayoutPass() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = DivisionTrackingWindow(windowScene: scene)
		let root = UIViewController()
		@MainActor final class Pose { var division: CGRect? }
		let pose = Pose()
		window.startTrackingDivision { _ in pose.division }
		window.rootViewController = root
		window.isHidden = false
		defer { window.isHidden = true }
		window.layoutIfNeeded()
		let size = root.view.bounds.size
		var changes: [CGRect?] = []
		root.view.trackDivisionLayout { changes.append(pose.division) }
		func layout() {
			window.updateConstraintsIfNeeded()
			window.layoutIfNeeded()
			window.updateTraitsIfNeeded()
			root.view.updateTraitsIfNeeded()
		}
		let vertical = CGRect(x: size.width / 2 - 20, y: 0, width: 40, height: size.height)
		let horizontal = CGRect(x: 0, y: size.height / 2 - 20, width: size.width, height: 40)
		pose.division = vertical
		window.setNeedsUpdateConstraints()
		layout()
		#expect(changes == [vertical])
		pose.division = horizontal
		window.setNeedsLayout()
		layout()
		window.setNeedsLayout()
		layout()
		#expect(changes == [vertical, horizontal])
		pose.division = nil
		window.setNeedsUpdateConstraints()
		layout()
		#expect(changes == [vertical, horizontal, nil])
		#expect(root.view.bounds.size == size)
	}

	@Test func changingWindowsWithDifferentFirstDivisionsInvalidatesTheMovedView() {
		let frame = CGRect(x: 0, y: 0, width: 835, height: 669)
		let first = DivisionTrackingWindow(frame: frame)
		let second = DivisionTrackingWindow(frame: frame)
		first.publishDivisionChange(CGRect(x: 397, y: 0, width: 40, height: 669))
		second.publishDivisionChange(CGRect(x: 0, y: 315, width: 835, height: 40))
		first.updateTraitsIfNeeded()
		second.updateTraitsIfNeeded()
		let receiver = UIView(frame: frame)
		first.addSubview(receiver)
		receiver.updateTraitsIfNeeded()
		var changed = false
		receiver.trackDivisionLayout { changed = true }
		second.addSubview(receiver)
		receiver.updateTraitsIfNeeded()
		#expect(changed)
		#expect(receiver.window === second)
	}

	@Test func appearanceUpdatesOnlyAttachedWindows() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		defaults.set("dark", forKey: AppearanceMode.storageKey)
		let first = UIWindow(frame: .zero)
		let second = UIWindow(frame: .zero)
		let probe = AppSceneWindowView(session: session(), defaults: defaults)
		first.addSubview(probe)
		second.addSubview(AppSceneWindowView(session: session(), defaults: defaults))
		#expect(first.overrideUserInterfaceStyle == .dark)
		#expect(second.overrideUserInterfaceStyle == .dark)
		defaults.set("light", forKey: AppearanceMode.storageKey)
		NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
		probe.stop()
		for _ in 0..<100 where second.overrideUserInterfaceStyle != .light { await Task.yield() }
		#expect(first.overrideUserInterfaceStyle == .dark)
		#expect(second.overrideUserInterfaceStyle == .light)
		defaults.set("system", forKey: AppearanceMode.storageKey)
		NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
		for _ in 0..<100 where second.overrideUserInterfaceStyle != .unspecified { await Task.yield() }
		#expect(second.overrideUserInterfaceStyle == .unspecified)
	}

	@Test func commentSeekRejectsOtherWindowsAndInvalidTimes() throws {
		let scene = session()
		let url = try #require(URL(string: "swiftpili://seek/14.5"))
		#expect(scene.commentSeekTarget(url, playerScene: scene.id, duration: 30) == 14.5)
		#expect(scene.commentSeekTarget(url, playerScene: UUID(), duration: 30) == nil)
		#expect(scene.commentSeekTarget(url, playerScene: scene.id, duration: 14.5) == nil)
		for value in ["-1", "nan", "inf", "1e90"] {
			let invalid = try #require(URL(string: "swiftpili://seek/\(value)"))
			#expect(scene.commentSeekTarget(invalid, playerScene: scene.id, duration: 30) == nil)
		}
	}

	@Test func shellReturnRejectsOldTabsAndReplacedPaths() {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		let nav = scene.coordinator
		nav.navigate(to: .history)
		let first = scene.shellPathRequest(for: .tab(.home), account: 1)
		nav.select(.tab(.mine))
		#expect(!scene.applyShellReturn([], request: first))
		nav.select(.tab(.home))
		nav.navigate(to: .userSpace(8))
		nav.goBack()
		#expect(!scene.applyShellReturn([], request: first))
		let current = scene.shellPathRequest(for: .tab(.home), account: 1)
		#expect(!scene.applyShellReturn([.favorites], request: current))
		#expect(nav.stack(for: .home) == [.history])
		#expect(scene.applyShellReturn([], request: current))
		#expect(nav.stack(for: .home).isEmpty)
	}

	@Test func reselectScrollTickIsScopedToTheSelectedRoot() throws {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		let row = try #require(SidebarDestination.myContent.first)
		func select(_ selection: SidebarSelection) {
			scene.selectShell(selection, account: 1, sidebar: true,
							  shellRevision: scene.detailPresentation.shellRevision)
		}
		for _ in 0..<12 { select(.tab(.home)) }
		#expect(scene.scrollTick(for: .tab(.home)) == 12)
		for tab in AppTab.allCases where tab != .home {
			select(.tab(tab))
			#expect(scene.scrollTick(for: .tab(tab)) == 0)
		}
		select(.row(row))
		#expect(scene.scrollTick(for: .row(row)) == 0)
		select(.row(row))
		#expect(scene.scrollTick(for: .row(row)) == 13)
		select(.tab(.home))
		#expect(scene.scrollTick(for: .tab(.home)) == 12)
		scene.coordinator.handleTabReselect(.home)
		scene.syncScrollTick()
		#expect(scene.scrollTick(for: .tab(.live)) == 0)
		#expect(scene.scrollTick(for: .tab(.home)) == 14)
	}

	@Test(arguments: [true, false])
	func retainedWebCloseUsesCommittedPathAfterPop(rebind: Bool) async throws {
		let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: windowScene)
		let scene = session()
		let stack = ShellTabSessions.Stack()
		let nav = stack.controller
		scene.attach(account: 1)
		scene.coordinator.select(.tab(.search))
		defer {
			window.isHidden = true
			window.rootViewController = nil
			stack.driver.detach()
			scene.detach()
		}
		let store = try AppStorageContainer.makeInMemoryModelContainer()
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		env.horizontalSizeClass = .compact
		func bind() {
			let request = scene.shellPathRequest(for: .tab(.search), account: 1)
			stack.driver.bind(nav, session: scene, tab: .search, history: stack.history,
							  request: request, path: request.origin, environment: env,
							  motion: .init(reduceMotion: true, prefersCrossFade: false),
							  bottom: 0, downloads: stack.downloads)
		}
		let web = Route.inAppWeb(try #require(URL(string: "about:blank")))
		scene.coordinator.navigate(to: web)
		if rebind { bind() }
		scene.coordinator.navigate(to: .downloads)
		bind()
		let controller = try #require(nav.viewControllers.dropLast().last as? InAppWebPageController)
		window.rootViewController = nav
		window.isHidden = false
		nav.view.layoutIfNeeded()
		// UIKit reports the initial appearance on a subsequent run-loop pass.
		// Exercise the real delegate, including its path revision after didShow.
		let deadline = ContinuousClock.now + .seconds(3)
		repeat {
			try await Task.sleep(for: .milliseconds(10))
		} while (nav.topViewController?.viewIfLoaded?.window == nil || nav.transitionCoordinator != nil
				 || nav.topViewController?.isMovingToParent == true) && ContinuousClock.now < deadline
		try #require(nav.popViewController(animated: false) != nil)
		while (nav.transitionCoordinator != nil || controller.viewIfLoaded?.window == nil
			   || scene.coordinator.activeDetailRoute != web),
			  ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		try #require(nav.topViewController === controller && scene.coordinator.activeDetailRoute == web)
		if rebind { bind() }
		let toolbar = try #require(controller.view.subviews.compactMap { $0 as? UIToolbar }.first)
		let close = try #require(toolbar.items?.last?.primaryAction)
		UIButton().sendAction(close)
		#expect(scene.coordinator.stack(for: .search).isEmpty)
		scene.coordinator.navigate(to: .history)
		UIButton().sendAction(close)
		#expect(scene.coordinator.stack(for: .search) == [.history])
	}

	@Test(.serialized, arguments: [true, false])
	func padResizeKeepsNativeTabsAndHistory(startWide: Bool) async throws {
		let windowScene = try await activeMessageTestScene()
		guard windowScene.traitCollection.userInterfaceIdiom == .pad else { return }
		let window = UIWindow(windowScene: windowScene)
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		let row = try #require(SidebarDestination.myContent.first { $0.root == .history })
		scene.coordinator.select(.row(row))
		window.rootViewController = tabs
		defer {
			tabs.detach()
			probe.stop()
			window.isHidden = true
			window.rootViewController = nil
		}
		func resize(wide: Bool) {
			tabs.traitOverrides.horizontalSizeClass = wide ? .regular : .compact
			env.horizontalSizeClass = wide ? .regular : .compact
			scene.updateShellWidth(wide ? .regular : .compact, probe: probe, supportsSidebar: true)
			UIView.performWithoutAnimation {
				tabs.update(session: scene, account: 1, showsSidebar: wide, sessions: sessions,
							environment: env, motion: .current, bottom: 0)
				window.isHidden = false
				window.layoutIfNeeded()
			}
		}
		resize(wide: startWide)
		let original = tabs.tabs
		let nav = try #require(tabs.selectedViewController as? UINavigationController)
		let history = try #require(nav.topViewController as? LibraryPageHostController)
		let search = try #require(history.navigationItem.searchController)
		search.searchBar.text = "iPad"
		for wide in [!startWide, startWide, !startWide, startWide] {
			resize(wide: wide)
			await Task.yield()
			for tab in original {
				#expect(tabs.tab(forIdentifier: tab.identifier) === tab)
			}
			let current = try #require(tabs.selectedViewController as? UINavigationController)
			#expect(current.topViewController === history)
			#expect(history.navigationItem.searchController?.searchBar.text == "iPad")
			#expect(current.viewControllers.count == (wide ? 1 : 2))
			if !wide {
				let visible = try #require(tabs.compactTabIdentifiers)
				let searchID = try #require(tabs.tabs.last).identifier
				#expect(visible == AppTab.browse.map(\.sidebarCustomizationID)
						+ [AppTab.mine.sidebarCustomizationID, searchID])
				#expect(tabs.tabBar.items?.count == 5)
				for id in visible {
					let tab = try #require(tabs.tab(forIdentifier: id))
					#expect(tab.viewController?.parent === tabs)
				}
			}
		}
	}

	@Test func padResizeKeepsActiveEpisodeAndCover() async throws {
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		defer { probe.stop() }
		let row = try #require(SidebarDestination.myContent.first { $0.root == .history })
		let selection = SidebarSelection.row(row)
		scene.coordinator.select(selection)
		scene.coordinator.updateShellStack([.videoDetail(.aid(542))], for: selection, hidingDetail: false)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		let state = scene.detailPresentation
		let root = try #require(state.coverRoot)
		let player = try #require(scene.coordinator.activePlayerDestination)
		let cycle = state.coverCycle
		let generation = state.generation
		for width in [UIUserInterfaceSizeClass.compact, .regular, .compact] {
			scene.updateShellWidth(width, probe: probe, supportsSidebar: true)
			await Task.yield()
			#expect(state.coverPresented && state.coverRoot == root)
			#expect(state.coverCycle == cycle && state.generation == generation)
			#expect(scene.coordinator.activePlayerDestination == player)
			#expect(scene.projectedShellStack(for: scene.coordinator.shellSelection, account: 1,
											  sidebar: width == .regular).allSatisfy { RouteColumn.of($0) == .content })
		}
		let request = scene.detailReturnRequest(account: 1, sidebar: false)
		#expect(scene.returnDetail(.edge(root), request: request))
		#expect(scene.coordinator.stack(for: .mine) == [.history])
	}

	@Test func returningFromDetailAfterAnotherStackChangesUsesCurrentNavigationRevision() async throws {
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		defer { scene.detach(probe: probe) }
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		scene.coordinator.navigate(to: .articleReader(41))
		for _ in 0..<100 where !scene.detailPresentation.isVisible { await Task.yield() }
		let original = scene.detailCover(account: 1, sidebar: true)
		let root = try #require(original.root)
		scene.coordinator.updateShellStack([.history], for: .tab(.mine), hidingDetail: false)
		let updated = scene.detailCover(account: 1, sidebar: true)
		#expect(updated.root == root && updated.cycle == original.cycle)
		#expect(updated.request.input.navigationRevision != original.request.input.navigationRevision)
		#expect(!scene.returnDetail(.edge(root), request: original.request))
		#expect(scene.returnDetail(.edge(root), request: updated.request))
		#expect(scene.coordinator.detailNavigation == nil)
		#expect(scene.coordinator.stack(for: .mine) == [.history])
	}

	@Test func detailSubscriptionFollowsWindowAndRetiresQueuedChanges() async {
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		scene.coordinator.navigate(to: .articleReader(41))
		let detail = scene.detailPresentation
		for _ in 0..<100 where !detail.isVisible { await Task.yield() }
		#expect(detail.isVisible && detail.navigation == scene.coordinator.detailNavigation)
		scene.coordinator.navigate(to: .userSpace(19))
		scene.updateShellWidth(.compact, probe: probe, supportsSidebar: true)
		await Task.yield()
		#expect(detail.usesDetailCover == true)
		#expect(detail.navigation == scene.coordinator.detailNavigation && detail.projectionHeld)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		#expect(detail.isVisible)
		scene.coordinator.navigate(to: .articleReader(42))
		scene.updateAccount(2)
		await Task.yield()
		#expect(!detail.isVisible && detail.navigation == nil)
		scene.coordinator.navigate(to: .articleReader(43))
		scene.detach(probe: probe)
		await Task.yield()
		#expect(detail.usesDetailCover == nil)
		#expect(!detail.isVisible && !detail.projectionHeld)
	}

	private let intents = AppIntentNavigationBridge()
	private let login = FullscreenLoginHandoff()

	private func session(inspect: @escaping (AppCoordinator) -> Void = { _ in },
						 refresh: @escaping (Bool) async -> Void = { _ in },
						 load: @escaping () async -> Void = {}, clear: @escaping () -> Void = {}) -> AppSceneSession {
		AppSceneSession(coordinator: AppCoordinator(playbackHookProvider: { nil }), intents: intents,
						login: login, inspect: inspect, refresh: refresh, loadBlocklist: load, clearHome: clear)
	}

	@Test func accountObservationRetiresWithItsWindow() async {
		let account = SceneTestAccount()
		var clears = 0
		let scene = AppSceneSession(
			coordinator: AppCoordinator(playbackHookProvider: { nil }), intents: intents, login: login,
			inspect: { _ in }, refresh: { _ in }, loadBlocklist: {},
			clearHome: { clears += 1 }, currentAccount: { account.revision }
		)
		scene.attach(account: account.revision)
		#expect(scene.acceptsShellUpdate(account: 1))
		scene.coordinator.navigate(to: .history)
		account.revision = 2
		#expect(!scene.acceptsShellUpdate(account: 1))
		for _ in 0..<100 where clears == 0 { await Task.yield() }
		#expect(clears == 1 && scene.coordinator.stack(for: .home).isEmpty)
		#expect(scene.acceptsShellUpdate(account: 2))
		#expect(!scene.acceptsShellUpdate(account: 1))
		account.revision = 3
		scene.detach()
		#expect(!scene.acceptsShellUpdate(account: 3))
		await Task.yield()
		#expect(clears == 1)
		scene.attach(account: account.revision)
		defer { scene.detach() }
		#expect(clears == 2)
		scene.coordinator.navigate(to: .history)
		await Task.yield()
		#expect(clears == 2 && scene.coordinator.stack(for: .home) == [.history])
	}

	@Test func inactiveWindowsLeaveIntentPendingUntilActivation() async throws {
		var inspected = 0
		let first = session(inspect: { _ in inspected += 1 })
		let second = session()
		defer { first.detach(); second.detach() }
		first.attach(account: 1)
		second.attach(account: 1)
		first.setActivity(active: true, key: false)
		second.setActivity(active: false, key: true)
		intents.enqueue(try #require(URL(string: "swiftpili://favorites")))
		await Task.yield()
		#expect(intents.pendingURL != nil && inspected == 0)
		first.setActivity(active: true, key: true)
		first.setActivity(active: true, key: true)
		#expect(first.coordinator.selectedTab == .mine)
		#expect(first.coordinator.stack(for: .mine) == [.favorites])
		#expect(second.coordinator.selectedTab == .home && second.coordinator.stack(for: .home).isEmpty)
		#expect(second.coordinator.stack(for: .mine).isEmpty)
		#expect(inspected == 1 && intents.pendingURL == nil)
		first.setActivity(active: false, key: false)
		second.setActivity(active: true, key: true)
		intents.enqueue(try #require(URL(string: "swiftpili://history")))
		for _ in 0..<100 where intents.pendingURL != nil { await Task.yield() }
		#expect(second.coordinator.stack(for: .mine) == [.history])
	}

	@Test func loginReturnsToItsOriginatingWindow() async {
		let first = session(), second = session()
		defer { first.detach(); second.detach() }
		first.attach(account: 1)
		second.attach(account: 1)
		first.setActivity(active: true, key: true)
		login.arm(sceneID: second.id)
		login.release()
		for _ in 0..<5 { await Task.yield() }
		#expect(first.coordinator.loginPresentation == nil && login.isReady)
		second.setActivity(active: true, key: false)
		#expect(second.coordinator.loginPresentation != nil && !login.isReady)
		second.detach()
		login.arm(sceneID: second.id)
		login.release()
		await Task.yield()
		#expect(login.isReady)
	}

	@Test func navigationCommandsOnlyAffectTheFocusedWindow() {
		let first = session(), second = session()
		defer { first.detach(); second.detach() }
		first.attach(account: 1)
		second.attach(account: 1)
		first.setActivity(active: true, key: true)
		second.setActivity(active: true, key: false)
		#expect(!second.handleNavigationCommand(.selectTab(3)))
		#expect(first.handleNavigationCommand(.selectTab(3)))
		#expect(first.coordinator.selectedTab == .live && second.coordinator.selectedTab == .home)
		#expect(!first.handleNavigationCommand(.togglePlayPause))
		first.setActivity(active: false, key: true)
		#expect(!first.handleNavigationCommand(.openSearch))
		second.setActivity(active: true, key: true)
		#expect(second.handleNavigationCommand(.openSearch))
		#expect(!first.coordinator.consumeSearchFocus())
		#expect(second.coordinator.consumeSearchFocus())
		#expect(!second.coordinator.consumeSearchFocus())
		second.detach()
		#expect(!second.handleNavigationCommand(.navigateBack))
	}

	@Test func delayedSearchFocusExpiresWhenTheRouteOrAccountChanges() {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		scene.setActivity(active: true, key: true)
		#expect(scene.handleNavigationCommand(.selectTab(5)))
		scene.coordinator.navigate(to: .history)
		scene.coordinator.goBack()
		#expect(!scene.coordinator.consumeSearchFocus())
		#expect(scene.handleNavigationCommand(.openSearch))
		scene.updateAccount(2)
		scene.coordinator.select(.tab(.search))
		#expect(!scene.coordinator.consumeSearchFocus())
	}

	@Test func sidebarProfilePreservesTheAvatarAndRetiresTheOldAction() throws {
		let button = NavigationProfileButton(.sidebar)
		var taps = 0
		button.configure(title: "First", url: nil) { taps += 10 }
		button.configure(title: String(repeating: "Author ", count: 10), url: nil) { taps += 1 }
		let avatar = try #require(button.subviews.first { $0 is UIImageView && $0.layer.cornerRadius == 28 })
		let title = try #require(button.subviews.compactMap { $0 as? UILabel }.first { $0.text == button.accessibilityLabel })
		for rtl in [false, true] {
			button.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
			button.frame = CGRect(x: 0, y: 0, width: 180, height: button.intrinsicContentSize.height)
			button.setNeedsLayout()
			button.layoutIfNeeded()
			#expect(avatar.frame.size == CGSize(width: 56, height: 56))
			#expect(avatar.frame.minX == (rtl ? 124 : 0))
			#expect(title.frame.width == 112 && !avatar.frame.intersects(title.frame))
			#expect(button.bounds.contains(title.frame))
		}
		button.sendActions(for: .touchUpInside)
		button.reset()
		button.sendActions(for: .touchUpInside)
		#expect(taps == 1 && button.accessibilityLabel == nil)
	}

	@Test func invalidatedCoverStopsBlockingRootBeforeDismissal() {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		let root = ContentLinkLifetime()
		let cover = ContentLinkLifetime()
		let previous = cover.capture()
		scene.rootDidAppear(root.capture())
		scene.coverDidAppear(previous)
		#expect(!scene.acceptsLink(root.capture(), account: 1))
		cover.invalidate()
		#expect(!scene.acceptsLink(previous, account: 1))
		#expect(scene.acceptsLink(root.capture(), account: 1))
		#expect(!scene.acceptsLink(root.capture(), account: 2))
	}

	@Test func retiringOldCoverPreservesCurrentLinkRequest() throws {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach(); scene.coordinator.contentLinks.cancel() }
		let root = ContentLinkLifetime(), old = ContentLinkLifetime(), next = ContentLinkLifetime()
		let retired = old.capture()
		scene.rootDidAppear(root.capture())
		scene.coverDidAppear(retired)
		scene.coverDidAppear(next.capture())
		#expect(!scene.acceptsLink(retired, account: 1))
		#expect(!scene.acceptsLink(root.capture(), account: 1))
		let url = try #require(URL(string: "https://b23.tv/AbCdEfG"))
		try #require(BiliURLParser.localResult(url) == nil)
		scene.openPresentedURL(url, account: 1, context: next.capture())
		let pending = try #require(scene.coordinator.contentLinks.presentation?.id)
		let other = session()
		other.attach(account: 1)
		defer { other.detach() }
		let otherRoot = ContentLinkLifetime()
		other.rootDidAppear(otherRoot.capture())
		scene.openPresentedURL(url, account: 1, context: otherRoot.capture())
		scene.openPresentedURL(url, account: 1, context: root.capture())
		scene.openPresentedURL(url, account: 2, context: next.capture())
		#expect(scene.coordinator.contentLinks.presentation?.id == pending)
		scene.retireLinks(old)
		scene.coordinator.openContentURL(url, context: retired)
		#expect(scene.coordinator.contentLinks.presentation?.id == pending)
		#expect(scene.acceptsLink(next.capture(), account: 1))
		#expect(!scene.acceptsLink(next.capture(), account: 2))
		scene.retireLinks(next)
		#expect(scene.coordinator.contentLinks.presentation == nil)
		#expect(scene.acceptsLink(root.capture(), account: 1))
	}

	@Test func contentIntentWaitsForCurrentRoot() throws {
		let scene = session()
		defer { scene.detach() }
		let url = try #require(URL(string: "https://www.bilibili.com/unknown-page"))
		try #require(BiliURLParser.parse(url) == nil)
		scene.attach(account: 1)
		intents.enqueue(url)
		scene.setActivity(active: true, key: true)
		#expect(intents.pendingURL == url)
		let lifetime = ContentLinkLifetime()
		let stale = lifetime.capture()
		lifetime.invalidate()
		scene.rootDidAppear(stale)
		#expect(intents.pendingURL == url)
		scene.rootDidAppear(lifetime.capture())
		#expect(intents.pendingURL == nil)
		#expect(scene.coordinator.rootLinkContext?.isCurrent() == true)
		scene.coordinator.contentLinks.cancel()
	}

	@Test func replacementWindowWaitsForItsOwnFirstActivation() {
		var inspections = 0
		let scene = session(inspect: { _ in inspections += 1 })
		let old = AppSceneWindowView(session: scene)
		let next = AppSceneWindowView(session: scene)
		defer { next.stop() }
		scene.attach(account: 1, probe: old)
		scene.setActivity(active: true, key: true, probe: old)
		scene.attach(account: 2, probe: next)
		old.stop()
		scene.setActivity(active: true, key: false, probe: next)
		#expect(inspections == 1)
		scene.setActivity(active: true, key: true, probe: next)
		scene.setActivity(active: true, key: true, probe: next)
		#expect(inspections == 2)
	}

	@Test func sceneURLSynchronizesAccountBeforeNavigationAndInvalidatesEarlyLinks() async throws {
		let account = SceneTestAccount()
		let scene = AppSceneSession(
			coordinator: AppCoordinator(playbackHookProvider: { nil }), intents: intents, login: login,
			inspect: { _ in }, refresh: { _ in }, loadBlocklist: {},
			clearHome: {}, currentAccount: { account.revision }
		)
		defer { scene.detach() }
		let history = try #require(URL(string: "swiftpili://history"))
		let early = scene.rootLinks.capture()
		scene.openSceneURL(history, account: 1)
		scene.attach(account: 1)
		#expect(early.isCurrent() && scene.coordinator.stack(for: .mine) == [.history])
		account.revision = 2
		scene.openSceneURL(history, account: 2)
		scene.openSceneURL(try #require(URL(string: "swiftpili://downloads")), account: 1)
		#expect(!early.isCurrent() && scene.acceptsShellUpdate(account: 2))
		await Task.yield()
		#expect(scene.coordinator.stack(for: .mine) == [.history])
	}

	@Test func rootLinksSurviveProbeReplacementAndExpireAcrossAccounts() {
		let scene = session()
		let old = AppSceneWindowView(session: scene)
		let current = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: old)
		scene.mountRootLinks(from: old)
		let first = scene.rootLinks.capture()
		#expect(scene.acceptsLink(first, account: 1))
		scene.attach(account: 1, probe: current)
		scene.mountRootLinks(from: current)
		old.stop()
		#expect(scene.acceptsLink(first, account: 1))
		scene.updateAccount(2)
		let second = scene.rootLinks.capture()
		#expect(!first.isCurrent() && scene.acceptsLink(second, account: 2))
		scene.mountRootLinks(from: old)
		#expect(scene.acceptsLink(second, account: 2))
		current.stop()
		#expect(!second.isCurrent() && scene.coordinator.rootLinkContext == nil)
	}

	@Test func replacementProbeRejectsStaleDetachAndNotifications() throws {
		let scene = session()
		let old = AppSceneWindowView(session: scene), new = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: old)
		scene.attach(account: 1, probe: new)
		old.stop()
		defer { new.stop() }
		intents.enqueue(try #require(URL(string: "swiftpili://history")))
		scene.setActivity(active: true, key: true, probe: old)
		#expect(intents.pendingURL != nil)
		scene.setActivity(active: true, key: true, probe: new)
		#expect(scene.coordinator.stack(for: .mine) == [.history])
	}

	@Test func accountChangeResetsOnceAndQueuesFreshUnreadWork() async {
		var refreshed: [Bool] = []
		var resets = 0
		var loads = 0
		var release: CheckedContinuation<Void, Never>?
		let scene = session(refresh: { force in
			refreshed.append(force)
			if refreshed.count == 1 { await withCheckedContinuation { release = $0 } }
		}, load: { loads += 1 }, clear: { resets += 1 })
		defer { scene.detach() }
		scene.attach(account: 1)
		scene.setActivity(active: true, key: true)
		for _ in 0..<100 where release == nil || loads == 0 { await Task.yield() }
		scene.coordinator.navigate(to: .history)
		scene.updateAccount(2)
		scene.updateAccount(2)
		#expect(scene.coordinator.stack(for: .home).isEmpty && resets == 1)
		#expect(refreshed == [true])
		release?.resume()
		for _ in 0..<100 where refreshed.count < 2 || loads < 2 { await Task.yield() }
		#expect(refreshed == [true, true] && loads == 2)
		scene.setActivity(active: false, key: false)
		scene.setActivity(active: true, key: true)
		for _ in 0..<100 where refreshed.count < 3 { await Task.yield() }
		#expect(refreshed == [true, true, false])
	}

	@Test func editedPhoneTabsRetainNavigationAndCanOpenLibraryRows() throws {
		guard !DeviceCapability.supportsSidebarNavigation else { return }
		let suite = "tabs.\(UUID())"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let prefs = BottomTabs(defaults: defaults)
		let scene = AppSceneSession(coordinator: AppCoordinator(playbackHookProvider: { nil }), intents: intents,
									login: login, bottomTabs: prefs, inspect: { _ in }, refresh: { _ in }, loadBlocklist: {}, clearHome: {})
		scene.attach(account: 1)
		let tabs = ShellTabController()
		let stacks = ShellTabSessions()
		defer { tabs.detach(); scene.detach() }
		var env = AppServiceEnvironment()
		let store = try AppStorageContainer.makeInMemoryModelContainer()
		env.modelContext = store.mainContext
		func update() {
			tabs.update(session: scene, account: 1, showsSidebar: false, sessions: stacks,
						environment: env, motion: .current, bottom: 0)
		}
		scene.coordinator.select(.tab(.mine))
		update()
		let mine = try #require(tabs.selectedViewController as? UINavigationController)
		let nested = UIViewController()
		mine.pushViewController(nested, animated: false)
		let row = try #require(SidebarDestination.myContent.first { $0.root == .favorites })
		prefs.save([.tab(.search), .row(row), .tab(.mine), .tab(.home)])
		update()
		#expect(tabs.tabs.compactMap(NativeTabCatalog.selection) == prefs.visible)
		#expect(tabs.selectedViewController === mine && mine.topViewController === nested)
		let favorite = try #require(NativeTabCatalog.tab(for: .row(row), in: tabs.tabs))
		#expect(tabs.tabBarController(tabs, shouldSelectTab: favorite))
		let previous = tabs.selectedTab
		tabs.selectedTab = favorite
		tabs.tabBarController(tabs, didSelectTab: favorite, previousTab: previous)
		update()
		#expect(scene.coordinator.shellSelection == .row(row))
		#expect((tabs.selectedViewController as? UINavigationController)?.topViewController is LibraryPageHostController)
		scene.coordinator.select(.tab(.mine))
		prefs.save([.tab(.home), .tab(.mine), .row(row)])
		update()
		#expect(tabs.selectedViewController === mine && mine.topViewController === nested)
		scene.coordinator.select(.tab(.search))
		update()
		#expect(tabs.selectedTab is UISearchTab)
		scene.coordinator.select(.tab(.mine))
		update()
		#expect(tabs.tabs.count == 3 && tabs.selectedViewController === mine)
	}

	@Test func shellSelectionRejectsRetiredWindowsAndAccounts() {
		let scene = session()
		let old = AppSceneWindowView(session: scene)
		let next = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: old)
		scene.updateShellWidth(.compact, probe: old, supportsSidebar: true)
		let stale = scene.detailPresentation.shellRevision
		scene.attach(account: 1, probe: next)
		defer { next.stop() }
		old.stop()
		scene.selectShell(.tab(.search), account: 1, sidebar: false, shellRevision: stale)
		#expect(scene.coordinator.shellSelection == .tab(.home))
		scene.updateAccount(2)
		let current = scene.detailPresentation.shellRevision
		scene.selectShell(.tab(.search), account: 1, sidebar: false, shellRevision: current)
		#expect(scene.coordinator.shellSelection == .tab(.home))
		scene.selectShell(.tab(.mine), account: 2, sidebar: false, shellRevision: current)
		#expect(scene.coordinator.shellSelection == .tab(.mine))
	}

	@Test(arguments: [false, true])
	func inactiveFavoritesReturnToTheirSidebarRowAfterExpanding(popDetail: Bool) throws {
		let scene = session()
		let sibling = session()
		let probe = AppSceneWindowView(session: scene)
		let otherProbe = AppSceneWindowView(session: sibling)
		scene.attach(account: 1, probe: probe)
		sibling.attach(account: 1, probe: otherProbe)
		defer { probe.stop(); otherProbe.stop() }
		let row = try #require(SidebarDestination.myContent.first { $0.root == .favorites })
		let detail = Route.favoriteDetail(42, "First")
		let otherPath: [Route] = [.favorites, .favoriteDetail(99, "Other")]
		sibling.updateShellWidth(.compact, probe: otherProbe, supportsSidebar: true)
		sibling.coordinator.select(.tab(.mine))
		sibling.coordinator.updateShellStack(otherPath, for: .tab(.mine), hidingDetail: false)
		let otherReturn = sibling.shellPathRequest(for: .tab(.mine), account: 1)

		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		scene.coordinator.select(.row(row))
		scene.coordinator.updateShellStack([detail], for: .row(row), hidingDetail: false)
		scene.updateShellWidth(.compact, probe: probe, supportsSidebar: true)
		#expect(scene.coordinator.stack(for: .mine) == [.favorites, detail])
		let compactReturn = scene.shellPathRequest(for: .tab(.mine), account: 1)
		if popDetail { #expect(scene.applyShellReturn([.favorites], request: compactReturn)) }
		scene.selectShell(.tab(.home), account: 1, sidebar: false, shellRevision: scene.detailPresentation.shellRevision)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		#expect(scene.coordinator.shellSelection == .tab(.home))
		#expect(scene.coordinator.stack(for: .mine).isEmpty)
		#expect(!scene.applyShellReturn([], request: compactReturn))
		scene.selectShell(.row(row), account: 1, sidebar: true, shellRevision: scene.detailPresentation.shellRevision)
		#expect(scene.coordinator.shellSelection == .row(row))
		let expected: [Route] = popDetail ? [] : [detail]
		#expect(scene.coordinator.sidebarRowStack(for: row) == expected)

		#expect(!sibling.shellLayout(fallbackRegularWidth: true).sidebar)
		#expect(sibling.coordinator.shellSelection == .tab(.mine))
		#expect(sibling.coordinator.stack(for: .mine) == otherPath)
		#expect(sibling.applyShellReturn([.favorites], request: otherReturn))
		#expect(scene.coordinator.sidebarRowStack(for: row) == expected)
	}

	@Test func expandingKeepsIndependentBackgroundFavoritesPaths() throws {
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		defer { probe.stop() }
		let row = try #require(SidebarDestination.myContent.first { $0.root == .favorites })
		let wide: [Route] = [.favoriteDetail(42, "Sidebar")]
		let narrow: [Route] = [.favorites, .favoriteDetail(17, "Tab")]
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		scene.coordinator.updateShellStack(wide, for: .row(row), hidingDetail: false)
		scene.updateShellWidth(.compact, probe: probe, supportsSidebar: true)
		scene.coordinator.updateShellStack(narrow, for: .tab(.mine), hidingDetail: false)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		#expect(scene.coordinator.shellSelection == .tab(.home))
		#expect(scene.coordinator.sidebarRowStack(for: row) == wide)
		#expect(scene.coordinator.stack(for: .mine) == narrow)
	}

	@Test func phoneWidthChangesKeepCurrentPathAndPendingPop() {
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		defer { probe.stop() }
		scene.updateShellWidth(.compact, probe: probe, supportsSidebar: false)
		let selection = SidebarSelection.tab(.mine)
		scene.coordinator.select(selection)
		let path: [Route] = [.favorites, .userSpace(12)]
		scene.coordinator.updateShellStack(path, for: selection, hidingDetail: false)
		let pending = scene.shellPathRequest(for: selection, account: 1)
		let links = scene.coordinator.contentLinkNavigationRevision
		let revision = scene.detailPresentation.shellRevision
		for width in [UIUserInterfaceSizeClass.regular, .compact, .regular] {
			scene.updateShellWidth(width, probe: probe, supportsSidebar: false)
			#expect(scene.coordinator.shellSelection == selection)
			#expect(scene.coordinator.stack(for: .mine) == path)
			#expect(scene.detailPresentation.shellRevision == revision)
			#expect(scene.coordinator.contentLinkNavigationRevision == links)
		}
		#expect(scene.applyShellReturn([.favorites], request: pending))
		#expect(scene.coordinator.stack(for: .mine) == [.favorites])
	}

	@Test func verticalBarUsesLocalTraitsAndFreesBottomSpace() {
		#expect(ShellNavigationPolicy.minimizesTabs(idiom: .phone, width: .compact, verticalBar: false))
		#expect(!ShellNavigationPolicy.minimizesTabs(idiom: .phone, width: .compact, verticalBar: true))
		#expect(!ShellNavigationPolicy.minimizesTabs(idiom: .phone, width: .regular, verticalBar: false))
		#expect(!ShellNavigationPolicy.minimizesTabs(idiom: .pad, width: .compact, verticalBar: false))
		let bottom = AppSceneSession.ShellLayout(sidebar: false)
		let side = AppSceneSession.ShellLayout(sidebar: false, verticalBar: true)
		#expect(side.noticePadding < bottom.noticePadding)
		#expect(side.miniPlayerBottom(hasBottomChrome: false) < bottom.miniPlayerBottom(hasBottomChrome: false))
		#expect(side.undoToastBottom(hasBottomChrome: true) > side.undoToastBottom(hasBottomChrome: false))
	}

	@Test func sidebarWidthChangesPreserveRoutesAndIgnoreRetiredWindows() throws {
		let scene = session()
		let old = AppSceneWindowView(session: scene)
		let current = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: old)
		defer { current.stop() }
		let coordinator = scene.coordinator
		let row = try #require(SidebarDestination.myContent.first)
		coordinator.select(.row(row))
		coordinator.updateShellStack([.userSpace(12)], for: .row(row), hidingDetail: false)
		scene.updateShellWidth(.regular, probe: old, supportsSidebar: true)
		scene.attach(account: 1, probe: current)
		old.stop()
		let revision = coordinator.contentLinkNavigationRevision
		scene.updateShellWidth(.compact, probe: old, supportsSidebar: true)
		scene.updateShellWidth(.unspecified, probe: current, supportsSidebar: true)
		#expect(coordinator.shellSelection == .row(row) && coordinator.contentLinkNavigationRevision == revision)
		let beforeFold = scene.shellPathRequest(for: .tab(row.parentTab), account: 1)
		let wide = scene.shellLayout(fallbackRegularWidth: false)
		let wideRevision = scene.detailPresentation.shellRevision
		#expect(wide.sidebar && wide.miniPlayerBottom(hasBottomChrome: true) == 20)
		#expect(wide.undoToastBottom(hasBottomChrome: true) == 24)
		scene.updateShellWidth(.compact, probe: current, supportsSidebar: true)
		let narrow = scene.shellLayout(fallbackRegularWidth: true)
		#expect(!narrow.sidebar && narrow.noticePadding == 54)
		#expect(narrow.miniPlayerBottom(hasBottomChrome: false) == 68)
		#expect(narrow.miniPlayerBottom(hasBottomChrome: true) == 120)
		#expect(narrow.undoToastBottom(hasBottomChrome: false) == 74)
		#expect(narrow.undoToastBottom(hasBottomChrome: true) == 128)
		scene.selectShell(.tab(.search), account: 1, sidebar: wide.sidebar, shellRevision: wideRevision)
		scene.selectShell(.row(row), account: 1, sidebar: narrow.sidebar, shellRevision: scene.detailPresentation.shellRevision)
		#expect(coordinator.shellSelection == .tab(row.parentTab))
		#expect(!scene.applyShellReturn([], request: beforeFold))
		#expect(coordinator.stack(for: row.parentTab) == [row.root, .userSpace(12)])
		let folded = coordinator.contentLinkNavigationRevision
		#expect(folded != revision)
		scene.updateShellWidth(.compact, probe: current, supportsSidebar: true)
		#expect(coordinator.contentLinkNavigationRevision == folded)
		scene.updateShellWidth(.regular, probe: current, supportsSidebar: true)
		scene.selectShell(.tab(.search), account: 1, sidebar: true, shellRevision: wideRevision)
		#expect(coordinator.shellSelection == .row(row))
		#expect(coordinator.shellStack(for: .row(row), hidingDetail: false) == [.userSpace(12)])
	}

	@Test func shellPositionsUseTheOriginatingStack() throws {
		let nav = AppCoordinator(playbackHookProvider: { nil })
		let row = try #require(SidebarDestination.myContent.first)
		let route = Route.liveRoom(123)
		nav.updateShellStack([route], for: .tab(.home), hidingDetail: false)
		nav.updateShellStack([.userSpace(12), route], for: .row(row), hidingDetail: false)
		nav.select(.row(row))
		#expect(nav.playerRoutePosition(for: route, in: .tab(.home)) == .init(tab: .home, sidebarID: nil, depth: 0))
		#expect(nav.playerRoutePosition(for: route, in: .row(row)) == .init(tab: row.parentTab, sidebarID: row.id, depth: 2))
	}

	@Test func shellProjectionProtectsCoveredStacksAndReselectsIndependently() throws {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let row = try #require(SidebarDestination.myContent.first)
		for selection in [SidebarSelection.tab(.home), .row(row)] {
			coordinator.select(selection)
			#expect(coordinator.shellSelection == selection)
			let path: [Route] = [.userSpace(12), .articleReader(42)]
			coordinator.updateShellStack(path, for: selection, hidingDetail: false)
			#expect(coordinator.shellStack(for: selection, hidingDetail: true) == [.userSpace(12)])
			coordinator.updateShellStack([], for: selection, hidingDetail: true)
			#expect(coordinator.shellStack(for: selection, hidingDetail: false) == path)
			coordinator.select(selection)
			#expect(coordinator.shellStack(for: selection, hidingDetail: false).isEmpty)
			let previous = coordinator.scrollToTopTick
			coordinator.select(selection)
			#expect(coordinator.scrollToTopTick == previous + 1)
		}
	}

	@Test func legacyBarAppearancePreservesDefaultBlurForScrollEdge() throws {
		let tabBar = UITabBar()
		LegacyBarAppearance.applyTabBar(tabBar)
		#expect(tabBar.isTranslucent)
		let tabScrollEdge = try #require(tabBar.scrollEdgeAppearance)
		#expect(tabScrollEdge.backgroundEffect != nil)
		#expect(tabBar.standardAppearance.backgroundEffect != nil)

		let navBar = UINavigationBar()
		LegacyBarAppearance.applyNavigationBar(navBar)
		#expect(navBar.isTranslucent)
		let navScrollEdge = try #require(navBar.scrollEdgeAppearance)
		#expect(navScrollEdge.backgroundEffect != nil)
		#expect(navBar.standardAppearance.backgroundEffect != nil)
		#expect(navBar.compactAppearance?.backgroundEffect != nil)
		#expect(navBar.compactScrollEdgeAppearance?.backgroundEffect != nil)
	}

	@Test func sidebarProfileButtonMountsRemoteAvatarWithoutExclusivityCrash() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		defer {
			window.isHidden = true
			window.rootViewController = nil
		}
		let button = NavigationProfileButton(.sidebar)
		button.configure(title: "Haiki", url: "https://i0.hdslb.com/bfs/face/member/noface.jpg", onTap: {})
		host.view.addSubview(button)
		button.frame = CGRect(x: 0, y: 0, width: 220, height: 72)
		button.layoutIfNeeded()
		#expect(button.window === window)
		button.reset()
	}

	@Test func shellAndStandalonePagesUseOpaqueBackgroundsToPreventGhosting() throws {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		env.horizontalSizeClass = .regular
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		tabs.update(session: scene, account: 1, showsSidebar: true, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		defer { tabs.detach() }

		#expect(tabs.view.backgroundColor == .systemBackground)
		let homeStack = sessions.stack(.tab(.home))
		homeStack.controller.loadViewIfNeeded()
		#expect(homeStack.controller.view.backgroundColor == .systemBackground)

		let libraryHost = LibraryPageHostController()
		libraryHost.loadViewIfNeeded()
		#expect(libraryHost.view.backgroundColor == .systemBackground)

		let favorites = FavoritesPageController(coordinator: scene.coordinator)
		favorites.loadViewIfNeeded()
		#expect(favorites.view.backgroundColor == .systemBackground)
		favorites.tearDown()

		let downloads = DownloadsPageController()
		downloads.loadViewIfNeeded()
		#expect(downloads.view.backgroundColor == .systemBackground)

		let search = SearchPageController(model: SearchViewModel(), coordinator: scene.coordinator)
		search.loadViewIfNeeded()
		#expect(search.view.backgroundColor == .systemBackground)
		search.tearDown()
	}

	@Test func shellTabSelectionCommitsSynchronouslyAcrossSidebarRows() throws {
		let scene = session()
		scene.attach(account: 1)
		defer { scene.detach() }
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		env.horizontalSizeClass = .regular
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		var commitCount = 0
		tabs.onSelectionCommitted = { commitCount += 1 }
		let sidebar = UIDevice.current.userInterfaceIdiom == .pad
		tabs.update(session: scene, account: 1, showsSidebar: sidebar, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		defer { tabs.detach() }

		let dynamicsTab = try #require(NativeTabCatalog.tab(for: .tab(.dynamics), in: tabs.tabs))
		tabs.tabBarController(tabs, didSelectTab: dynamicsTab, previousTab: tabs.selectedTab)
		#expect(scene.coordinator.shellSelection == .tab(.dynamics))
		#expect(commitCount == 1)

		guard sidebar else {
			for row in SidebarDestination.myContent {
				#expect(NativeTabCatalog.tab(for: .row(row), in: tabs.tabs) == nil)
			}
			return
		}
		for row in SidebarDestination.myContent {
			let tab = try #require(NativeTabCatalog.tab(for: .row(row), in: tabs.tabs))
			let previous = tabs.selectedTab
			tabs.selectedTab = tab
			tabs.tabBarController(tabs, didSelectTab: tab, previousTab: previous)
			#expect(scene.coordinator.shellSelection == .row(row))
			#expect(tabs.selectedViewController === sessions.stack(.row(row)).controller)
		}
	}

	@Test func settingsContainerSupportsRegularPadSplitAndConditionalBottomClearance() {
		let padRegular = UITraitCollection { traits in
			traits.userInterfaceIdiom = .pad
			traits.horizontalSizeClass = .regular
			traits.verticalSizeClass = .regular
		}
		let phoneLandscape = UITraitCollection { traits in
			traits.userInterfaceIdiom = .phone
			traits.horizontalSizeClass = .regular
			traits.verticalSizeClass = .compact
		}
		let padCompact = UITraitCollection { traits in
			traits.userInterfaceIdiom = .pad
			traits.horizontalSizeClass = .compact
			traits.verticalSizeClass = .regular
		}

		#expect(SettingsScaffoldingMetrics.bottomClearance(for: padRegular) == 0)
		#expect(SettingsScaffoldingMetrics.bottomClearance(for: padCompact) == SettingsScaffoldingMetrics.floatingTabBarClearance)
		#expect(SettingsScaffoldingMetrics.bottomClearance(for: phoneLandscape) == SettingsScaffoldingMetrics.floatingTabBarClearance)
	}

	@Test func detailCoverAnchorDoesNotBlockRootWhenPresentationIsBlockedByAnotherModal() async throws {
		let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: windowScene)
		let root = UIViewController()
		window.rootViewController = root
		window.makeKeyAndVisible()
		defer {
			root.dismiss(animated: false)
			window.isHidden = true
			window.rootViewController = nil
		}

		let blockingModal = UIViewController()
		root.present(blockingModal, animated: false)

		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		defer { scene.detach(probe: probe) }

		let anchor = DetailCoverAnchor()
		root.view.addSubview(anchor)
		#expect(!anchor.blocksRootInteraction)

		scene.coordinator.navigate(to: .articleReader(77))
		for _ in 0..<40 where !scene.detailPresentation.isVisible { await Task.yield() }
		let cover = scene.detailCover(account: 1, sidebar: true)
		let links = try #require(scene.detailPresentation.coverLinks)
		let rootOccurrence = try #require(cover.root)
		let overlay = ShellOverlayMount(
			session: scene, links: links.capture(), layout: nil, activeDetailRoute: rootOccurrence.route,
			bottomChrome: false, showsMini: false, covered: false, blocked: false, motion: .current
		)
		let stack = DetailCoverStack(
			cover: cover, path: [rootOccurrence], motion: .current, scrollTick: 0,
			covers: CoverPresentationStore.shared.presentation, live: nil, bangumi: nil,
			overlay: overlay, hidesStatus: false, guardsContent: false,
			identity: .init(account: UUID(), context: ObjectIdentifier(root))
		)
		anchor.update(stack, environment: AppServiceEnvironment(), animated: false)
		await Task.yield()
		await Task.yield()

		#expect(root.presentedViewController === blockingModal)
		#expect(!anchor.blocksRootInteraction)
		await withCheckedContinuation { continuation in
			root.dismiss(animated: false) { continuation.resume() }
		}
		let deadline = ContinuousClock.now + .seconds(3)
		while !anchor.blocksRootInteraction, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(anchor.blocksRootInteraction)
		#expect(root.presentedViewController is DetailCoverNavigationController)
		anchor.update(nil, environment: .init(), animated: false)
	}

	@Test func playerMatchesScenePreventsCrossWindowFullscreenLockout() {
		let player = PlayerViewModel.shared
		let savedScene = player.activeSceneID
		defer { player.activeSceneID = savedScene }

		let windowA = UUID()
		let windowB = UUID()
		player.activeSceneID = windowA
		#expect(player.matchesScene(windowA))
		#expect(!player.matchesScene(windowB))
		#expect(player.matchesScene(nil))

		player.activeSceneID = nil
		#expect(player.matchesScene(windowA))
		#expect(player.matchesScene(windowB))
	}

	@Test func sceneActivityDefaultsActiveUntilAttached() {
		let scene = session()
		var changes = 0
		scene.onActivityChanged = { changes += 1 }
		#expect(scene.isSceneActive)
		// Activity reports are ignored before the window attaches.
		scene.setActivity(active: false, key: false)
		#expect(scene.isSceneActive && changes == 0)
		scene.attach(account: 1)
		#expect(!scene.isSceneActive && changes == 0)
		scene.setActivity(active: true, key: true)
		#expect(scene.isSceneActive && changes == 1)
		scene.detach()
		#expect(scene.isSceneActive && changes == 1)
	}

	@Test func activityChangeNotifiesOncePerActiveFlip() {
		let scene = session()
		var changes = 0
		scene.onActivityChanged = { changes += 1 }
		scene.attach(account: 1)
		defer { scene.detach() }
		scene.setActivity(active: false, key: true)
		#expect(changes == 0)
		scene.setActivity(active: true, key: true)
		#expect(changes == 1 && scene.isSceneActive)
		scene.setActivity(active: true, key: true)
		#expect(changes == 1)
		scene.setActivity(active: true, key: false)
		#expect(changes == 1 && scene.isSceneActive)
		scene.setActivity(active: false, key: false)
		#expect(changes == 2 && !scene.isSceneActive)
		scene.setActivity(active: false, key: false)
		scene.setActivity(active: false, key: true)
		#expect(changes == 2 && !scene.isSceneActive)
	}

	@Test func detailCoverAnchorDismissesCleanlyWhileChildPresentationIsInFlight() async throws {
		let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: windowScene)
		let root = UIViewController()
		window.rootViewController = root
		window.isHidden = false
		defer {
			root.dismiss(animated: false)
			window.isHidden = true
			window.rootViewController = nil
		}

		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		scene.attach(account: 1, probe: probe)
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		defer { scene.detach(probe: probe) }

		let anchor = DetailCoverAnchor()
		root.view.addSubview(anchor)

		scene.coordinator.navigate(to: .articleReader(88))
		for _ in 0..<40 where !scene.detailPresentation.isVisible { await Task.yield() }
		let cover = scene.detailCover(account: 1, sidebar: true)
		let links = try #require(scene.detailPresentation.coverLinks)
		let rootOccurrence = try #require(cover.root)
		let overlay = ShellOverlayMount(
			session: scene, links: links.capture(), layout: nil, activeDetailRoute: rootOccurrence.route,
			bottomChrome: false, showsMini: false, covered: false, blocked: false, motion: .current
		)
		let stack = DetailCoverStack(
			cover: cover, path: [rootOccurrence], motion: .current, scrollTick: 0,
			covers: CoverPresentationStore.shared.presentation, live: nil, bangumi: nil,
			overlay: overlay, hidesStatus: false, guardsContent: false,
			identity: .init(account: UUID(), context: ObjectIdentifier(root))
		)
		anchor.update(stack, environment: AppServiceEnvironment(), animated: false)
		let presentDeadline = ContinuousClock.now + .seconds(3)
		while !anchor.blocksRootInteraction, ContinuousClock.now < presentDeadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		let coverNav = try #require(root.presentedViewController as? DetailCoverNavigationController)

		// Present a child modal inside the detail cover and start dismissing it right as the cover dismisses.
		let child = UIViewController()
		coverNav.present(child, animated: false)
		coverNav.dismiss(animated: true)
		anchor.update(nil, environment: .init(), animated: true)

		let dismissDeadline = ContinuousClock.now + .seconds(3)
		while anchor.blocksRootInteraction || root.presentedViewController != nil,
			  ContinuousClock.now < dismissDeadline {
			try await Task.sleep(for: .milliseconds(20))
		}
		#expect(!anchor.blocksRootInteraction)
		#expect(root.presentedViewController == nil)
	}

	@Test func padRegularToCompactTraitChangeFoldsSidebarRowSynchronouslyWithoutMoreController() async throws {
		let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		guard windowScene.traitCollection.userInterfaceIdiom == .pad else { return }
		let window = UIWindow(windowScene: windowScene)
		let scene = session()
		let probe = AppSceneWindowView(session: scene)
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let row = try #require(SidebarDestination.myContent.first { $0.root == .history })
		scene.coordinator.select(.row(row))
		window.rootViewController = tabs
		window.addSubview(probe)
		window.traitOverrides.horizontalSizeClass = .regular
		window.isHidden = false
		defer {
			probe.stop()
			tabs.detach()
			window.isHidden = true
			window.rootViewController = nil
		}

		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		env.horizontalSizeClass = .regular
		scene.updateShellWidth(.regular, probe: probe, supportsSidebar: true)
		tabs.onHorizontalSizeClassChanged = {
			scene.syncShellWidthIfAttached(tabs.traitCollection.horizontalSizeClass, supportsSidebar: true)
			var nextEnv = AppServiceEnvironment()
			nextEnv.modelContext = store.mainContext
			nextEnv.horizontalSizeClass = tabs.traitCollection.horizontalSizeClass == .regular ? .regular : .compact
			tabs.update(session: scene, account: 1,
						showsSidebar: tabs.traitCollection.horizontalSizeClass == .regular,
						sessions: sessions, environment: nextEnv, motion: .current, bottom: 0)
		}
		tabs.update(session: scene, account: 1, showsSidebar: true, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		window.layoutIfNeeded()
		#expect(scene.coordinator.shellSelection == .row(row))

		window.traitOverrides.horizontalSizeClass = .compact
		window.layoutIfNeeded()
		await Task.yield()

		#expect(scene.coordinator.shellSelection == .tab(.mine))
		#expect(tabs.selectedViewController !== tabs.moreNavigationController)
		let selectedNav = try #require(tabs.selectedViewController as? UINavigationController)
		#expect(selectedNav.topViewController is LibraryPageHostController)
	}

	@Test func shellPopAnimatorDefersStandardPopToNativeUIKit() {
		let root = UIViewController()
		let detail = UIViewController()
		detail.hidesBottomBarWhenPushed = true
		let nav = UINavigationController(rootViewController: root)
		nav.pushViewController(detail, animated: false)
		NativeShellPopGesture.attach(to: nav)
		defer { NativeShellPopGesture.detach(from: nav) }

		// Without an active custom full-screen pan gesture, UIKit's native pop animator must run.
		let animator = ShellPopAnimator.make(in: nav, operation: .pop, from: detail, to: root)
		#expect(animator == nil)
	}

	@Test func nativeShellPopGestureAttachesOnUnloadedNavigationController() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		environment.horizontalSizeClass = .compact
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let selection = SidebarSelection.tab(.search)
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)

		#expect(!nav.isViewLoaded)
		let request = scene.shellPathRequest(for: selection, account: 1)
		driver.bind(nav, session: scene, tab: .search, history: history, request: request,
					path: request.origin, environment: environment, motion: .current,
					bottom: 0, downloads: downloads)

		#expect(nav.isViewLoaded)
		let pop = try #require(nav.interactivePopGestureRecognizer)
		#expect(pop.isEnabled)
		#expect(pop.delegate != nil)
		let hasFullScreenPan = (nav.view.gestureRecognizers ?? []).contains { recognizer in
			type(of: recognizer) == UIPanGestureRecognizer.self && recognizer.delegate != nil
		}
		#expect(hasFullScreenPan)
	}

	@Test func compactTabBarUsesSetTabBarHiddenInsteadOfHidesBottomBarWhenPushed() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		environment.horizontalSizeClass = .compact
		let scene = session()
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let tabs = UITabBarController()
		tabs.mode = .tabBar
		tabs.viewControllers = [nav]
		tabs.selectedViewController = nav
		let selection = SidebarSelection.tab(.search)
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		scene.coordinator.select(selection)

		func bind() {
			let request = scene.shellPathRequest(for: selection, account: 1)
			driver.bind(nav, session: scene, tab: .search, history: history, request: request,
						path: request.origin, environment: environment, motion: .current,
						bottom: 0, downloads: downloads)
		}

		bind()
		#expect(!tabs.isTabBarHidden)

		scene.coordinator.navigate(to: .articleReader(99))
		bind()
		let article = try #require(nav.topViewController as? ArticleReaderPageController)
		#expect(!article.hidesBottomBarWhenPushed)
		#expect(driver.hidesTabBar(for: article))
		#expect(tabs.isTabBarHidden)

		scene.coordinator.goBack()
		bind()
		#expect(!tabs.isTabBarHidden)
	}

	@Test func reselectingTabDuringNativePopToRootDoesNotSnapBackOrPopTwice() async throws {
		let scene = session()
		let store = try AppStorageContainer.makeInMemoryModelContainer()
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		scene.attach(account: 1)
		defer { scene.detach() }
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		var committed = 0
		tabs.onSelectionCommitted = {
			committed += 1
			tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
						environment: env, motion: .current, bottom: 0)
		}
		tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		defer { tabs.detach() }

		let mineTab = try #require(NativeTabCatalog.tab(for: .tab(.mine), in: tabs.tabs))
		tabs.selectedTab = mineTab
		scene.coordinator.select(.tab(.mine))
		scene.coordinator.navigate(to: .history)
		tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
					environment: env, motion: .current, bottom: 0)

		let stack = sessions.stack(.tab(.mine))
		let nav = stack.controller
		let root = try #require(nav.viewControllers.first)
		#expect(nav.viewControllers.count == 2)

		// Simulate UIKit's real tab re-tap order: native popToRoot begins (willShow),
		// then didSelectTab clears coordinator stack, then native pop completes (didShow).
		nav.delegate?.navigationController?(nav, willShow: root, animated: true)
		tabs.tabBarController(tabs, didSelectTab: mineTab, previousTab: mineTab)
		#expect(scene.coordinator.stack(for: .mine).isEmpty)

		let beforeCount = committed
		nav.setViewControllers([root], animated: false)
		nav.delegate?.navigationController?(nav, didShow: root, animated: true)
		for _ in 0..<5 { await Task.yield() }

		#expect(nav.viewControllers == [root])
		#expect(nav.topViewController === root)
		#expect(committed == beforeCount)
	}

	@Test func unmanagedMinePushPreservesBackStackAndSkipsSpuriousScrollToTop() async throws {
		let scene = session()
		let store = try AppStorageContainer.makeInMemoryModelContainer()
		var env = AppServiceEnvironment()
		env.modelContext = store.mainContext
		scene.attach(account: 1)
		defer { scene.detach() }
		let tabs = ShellTabController()
		let sessions = ShellTabSessions()
		tabs.onSelectionCommitted = {
			tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
						environment: env, motion: .current, bottom: 0)
		}
		tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		defer { tabs.detach() }

		let mineTab = try #require(NativeTabCatalog.tab(for: .tab(.mine), in: tabs.tabs))
		tabs.selectedTab = mineTab
		scene.coordinator.select(.tab(.mine))
		tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
					environment: env, motion: .current, bottom: 0)

		let stack = sessions.stack(.tab(.mine))
		let nav = stack.controller
		let root = try #require(nav.viewControllers.first)
		let settings = UIViewController()
		nav.pushViewController(settings, animated: false)
		nav.delegate?.navigationController?(nav, willShow: settings, animated: false)
		nav.delegate?.navigationController?(nav, didShow: settings, animated: false)
		#expect(nav.viewControllers == [root, settings])

		// Opening a coordinator route from pushed Settings preserves Settings in the back stack.
		scene.coordinator.navigate(to: .userSpace(42))
		tabs.update(session: scene, account: 1, showsSidebar: false, sessions: sessions,
					environment: env, motion: .current, bottom: 0)
		#expect(nav.viewControllers.count == 3)
		#expect(nav.viewControllers[0] === root)
		#expect(nav.viewControllers[1] === settings)

		// Returning from UserSpace lands back on Settings.
		nav.delegate?.navigationController?(nav, willShow: settings, animated: false)
		nav.setViewControllers([root, settings], animated: false)
		nav.delegate?.navigationController?(nav, didShow: settings, animated: false)
		#expect(scene.coordinator.stack(for: .mine).isEmpty)
		#expect(nav.viewControllers == [root, settings])

		// Tapping Mine tab while UIKit pops Settings to root must not bump scrollToTopTick.
		let tickBefore = scene.coordinator.scrollToTopTick
		nav.setViewControllers([root], animated: false)
		nav.delegate?.navigationController?(nav, willShow: root, animated: false)
		nav.delegate?.navigationController?(nav, didShow: root, animated: false)
		tabs.tabBarController(tabs, didSelectTab: mineTab, previousTab: mineTab)
		#expect(scene.coordinator.scrollToTopTick == tickBefore)
	}
}

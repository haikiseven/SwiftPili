import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@Suite("Route & Navigation Projection")
struct RouteTests {
	@MainActor @Test func bottomBarEditingPersistsAndKeepsRequiredTabs() throws {
		let suite = "tabs.\(UUID())"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let prefs = BottomTabs(defaults: defaults)
		let editor = BottomTabsController(preferences: prefs)
		let table = try #require(editor.tableView)
		#expect(prefs.visible == BottomTabs.standard)
		#expect(editor.tableView(table, editingStyleForRowAt: .init(row: 0, section: 0)) == .none)
		#expect(editor.tableView(table, editingStyleForRowAt: .init(row: 0, section: 1)) == .none)
		editor.tableView(table, commit: .delete, forRowAt: .init(row: 1, section: 0))
		editor.tableView(table, commit: .insert, forRowAt: .init(row: 1, section: 1))
		let favorites = try #require(SidebarDestination.myContent.first { $0.root == .favorites })
		#expect(prefs.visible.contains(.row(favorites)))
		editor.tableView(table, moveRowAt: .init(row: 3, section: 0), to: .init(row: 0, section: 0))
		#expect(BottomTabs(defaults: defaults).visible.first == .row(favorites))
		prefs.save([.tab(.home), .tab(.mine), .row(favorites)])
		editor.tableView(table, commit: .delete, forRowAt: .init(row: 2, section: 0))
		#expect(prefs.visible.count == 3)
		#expect(prefs.compact(including: .tab(.search)).last == .tab(.search))
		#expect(!prefs.visible.contains(.tab(.search)))
		editor.tableView(table, didSelectRowAt: .init(row: 0, section: 2))
		#expect(BottomTabs(defaults: defaults).visible == BottomTabs.standard)
		defaults.set(["root-tab.home", "root-tab.mine", "root-tab.mine"], forKey: BottomTabs.key)
		prefs.reload()
		#expect(prefs.visible == BottomTabs.standard)
	}

	@MainActor
	@Test(arguments: [false, true])
	func nativeRootTabsRoundTripWithSearch(sidebar: Bool) {
		let tabs = NativeTabCatalog.make(sidebar: sidebar) { _ in UIViewController() }
		let roots = tabs.filter {
			if case .tab = NativeTabCatalog.selection(for: $0) { return true }
			return false
		}
		let expected: [SidebarSelection] = [
			.tab(.home), .tab(.dynamics), .tab(.live), .tab(.mine), .tab(.search)
		]
		let controller = UITabBarController()
		controller.mode = sidebar ? .tabSidebar : .tabBar
		controller.setTabs(tabs, animated: false)
		controller.loadViewIfNeeded()
		#expect(controller.tabs.count == tabs.count)
		#expect(roots.count == expected.count)
		#expect(roots.last is UISearchTab)
		for (tab, selection) in zip(roots, expected) {
			#expect(NativeTabCatalog.selection(for: tab) == selection)
			#expect(NativeTabCatalog.tab(for: selection, in: tabs) === tab)
		}
	}

	@MainActor
	@Test
	func nativeSidebarRowsPresentTheirOwnControllers() throws {
		var pages: [SidebarSelection: UIViewController] = [:]
		let tabs = NativeTabCatalog.make(sidebar: true) { selection in
			let page = UINavigationController(rootViewController: UIViewController())
			pages[selection] = page
			return page
		}
		let controller = UITabBarController()
		controller.mode = .tabSidebar
		controller.setTabs(tabs, animated: false)
		controller.loadViewIfNeeded()
		let rows = SidebarDestination.myContent.map(SidebarSelection.row)
		for selection in rows + [.tab(.mine)] + rows.reversed() {
			let tab = try #require(NativeTabCatalog.tab(for: selection, in: tabs))
			if selection == .tab(.mine) { #expect(tab.preferredPlacement == .sidebarOnly) }
			controller.selectedTab = tab
			let page = try #require(pages[selection])
			#expect(controller.selectedTab === tab)
			#expect(controller.selectedViewController === page)
		}
	}

	@MainActor
	@Test func padLibraryShortcutsCanBeEditedWithoutChangingCompactTabs() {
		let tabs = NativeTabCatalog.make(sidebar: true) { _ in UIViewController() }
		let shortcuts = tabs.filter { $0.preferredPlacement == .default }
		#expect(shortcuts.map(\.identifier) == [
			"sidebar.history", "sidebar.watchLater", "sidebar.favorites", "sidebar.downloads",
		])
		let optional = tabs.filter { $0.preferredPlacement == .optional }
		#expect(optional.map(\.identifier) == ["sidebar.myBangumi", "sidebar.following"])
		for tab in shortcuts + optional {
			#expect(tab.image != nil)
			#expect(!(tab.accessibilityLabel ?? tab.title).isEmpty)
		}
		let compact = NativeTabCatalog.make(sidebar: false) { _ in UIViewController() }
		#expect(compact.compactMap(NativeTabCatalog.selection(for:)) == [
			.tab(.home), .tab(.dynamics), .tab(.live), .tab(.mine), .tab(.search),
		])
	}

	@MainActor
	@Test
	func nativeTabCatalogRejectsUnknownTab() {
		let tab = UITab(title: "Unknown", image: nil, identifier: "unknown") { _ in UIViewController() }
		#expect(NativeTabCatalog.selection(for: tab) == nil)
	}

	#if targetEnvironment(simulator)
	@MainActor
	@Test(arguments: [false, true])
	func sidebarSearchReusesRootAndRejectsCrossTabPop(switchTabDuringPop: Bool) throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let scene = AppSceneSession(coordinator: coordinator, intents: AppIntentNavigationBridge(),
									login: FullscreenLoginHandoff(), inspect: { _ in }, refresh: { _ in },
									loadBlocklist: {}, clearHome: {})
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		let history = MineHistorySession()
		let downloads = DownloadsRouteState()
		let selection = SidebarSelection.tab(.search)
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		coordinator.select(selection)

		func bind() {
			let request = scene.shellPathRequest(for: selection, account: 1)
			driver.bind(nav, session: scene, tab: .search, history: history, request: request,
						path: NavigationProjection.contentStack(from: request.origin),
						environment: environment, motion: .current, bottom: 0, downloads: downloads)
		}

		bind()
		let root = try #require(nav.topViewController as? SearchPageController)
		let path: [Route] = [.userSpace(11), .userSpace(22)]
		coordinator.navigate(to: path[0])
		bind()
		try #require(nav.viewControllers.count == 2)
		#expect(nav.viewControllers.first === root)
		let first = try #require(nav.topViewController)
		coordinator.navigate(to: path[1])
		bind()
		try #require(nav.viewControllers.count == 3)
		#expect(nav.viewControllers.first === root)
		#expect(nav.viewControllers[1] === first)
		#expect(nav.topViewController !== first)

		nav.delegate = nil
		nav.setViewControllers([root, first], animated: false)
		driver.navigationController(nav, willShow: first, animated: true)
		if switchTabDuringPop {
			coordinator.select(.tab(.home))
			coordinator.navigate(to: .userSpace(33))
		}
		driver.navigationController(nav, didShow: first, animated: true)
		if switchTabDuringPop {
			#expect(coordinator.stack(for: .search) == path)
			#expect(coordinator.stack(for: .home) == [.userSpace(33)])
			return
		}

		#expect(coordinator.stack(for: .search) == [path[0]])
		bind()
		#expect(nav.viewControllers.first === root)
		#expect(nav.topViewController === first)
		nav.setViewControllers([root], animated: false)
		driver.navigationController(nav, willShow: root, animated: true)
		driver.navigationController(nav, didShow: root, animated: true)
		#expect(coordinator.stack(for: .search).isEmpty)
		bind()
		#expect(nav.viewControllers.count == 1)
		#expect(nav.topViewController === root)
	}

	@MainActor
	@Test("Compact community controllers hide the tab bar and present localized titles")
	func compactCommunityControllers() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self,
									   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		var environment = AppServiceEnvironment()
		environment.modelContext = store.mainContext
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let scene = AppSceneSession(coordinator: coordinator, intents: AppIntentNavigationBridge(),
									login: FullscreenLoginHandoff(), inspect: { _ in }, refresh: { _ in },
									loadBlocklist: {}, clearHome: {})
		let driver = SidebarStackDriver()
		let nav = UINavigationController()
		scene.attach(account: 1)
		defer { driver.detach(); scene.detach() }
		let selection = SidebarSelection.tab(.search)
		coordinator.select(selection)
		for route in try communityRoutes() { coordinator.navigate(to: route) }

		// Bind off-window and detach before yielding to any page loading tasks.
		let request = scene.shellPathRequest(for: selection, account: 1)
		driver.bind(nav, session: scene, tab: .search, history: MineHistorySession(), request: request,
					path: request.origin,
					environment: environment, motion: .current, bottom: 0, downloads: DownloadsRouteState())
		let pages = Array(nav.viewControllers.dropFirst())
		try #require(pages.count == 3)
		#expect(pages[0] is ArticleReaderPageController)
		#expect(pages[1] is MomentDetailPageController)
		#expect(pages[2] is CommentThreadPageController)
		let titles = [String(localized: "Article"), String(localized: "Moment"), String(localized: "Thread")]
		for (page, title) in zip(pages, titles) {
			#expect(!page.hidesBottomBarWhenPushed, "Tab bar visibility must be driven by setTabBarHidden, not hidesBottomBarWhenPushed")
			#expect(driver.hidesTabBar(for: page), "Expected hidden tab bar for \(title)")
			#expect(page.navigationItem.title == title)
		}
	}
	#endif

	@MainActor
	@Test("Native content destinations preserve route values and the messages parent")
	func nativeContentRouteMapping() {
		let id = UUID()
		let parent = ContentLinkContext(
			presentationID: id, lifetimeIDs: [id], revisions: [id: 3], isCurrent: { true }
		)
		let library: [(Route, LibraryDestination.Page)] = [
			(.favorites, .favorites),
			(.myBangumi, .myBangumi),
			(.history, .history),
			(.watchLater, .watchLater),
			(.following(mid: 42), .people(.following, 42)),
			(.followers(mid: 73), .people(.followers, 73)),
			(.favoriteDetail(12, "Swift", isSeason: true), .detail(12, "Swift", isSeason: true))
		]
		for (route, expected) in library {
			guard case .library(let page)? = NativeRouteDestination.content(route, parent: nil) else {
				Issue.record("Expected a library destination for \(route)")
				continue
			}
			#expect(page == expected)
		}

		let search = Route.search(.video, keyword: "Metal")
		guard case .search(.video, "Metal")? = NativeRouteDestination.content(search, parent: nil) else {
			Issue.record("Expected video search with the original keyword")
			return
		}
		guard case .userSpace(99, _)? = NativeRouteDestination.content(.userSpace(99), parent: nil) else {
			Issue.record("Expected user space for mid 99")
			return
		}
		guard case .downloads(_)? = NativeRouteDestination.content(.downloads, parent: nil) else {
			Issue.record("Expected downloads")
			return
		}
		guard case .messages(let context)? = NativeRouteDestination.content(.messages, parent: parent) else {
			Issue.record("Expected messages")
			return
		}
		#expect(context?.stateKey == parent.stateKey)
	}

	@MainActor
	@Test("Detail routes have no native content destination")
	func nativeContentRejectsDetailRoutes() throws {
		let routes: [Route] = [
			.videoDetail(.bvid("BV1test")), .liveRoom(777), .bangumiDetail(42),
			.offlinePlayer("local"), .chat(talkerId: 99, name: "Swift", face: nil)
		]
		for route in routes + (try communityRoutes()) {
			#expect(NativeRouteDestination.content(route, parent: nil) == nil, "Unexpected content for \(route)")
		}
	}

	@MainActor
	@Test("Compact stack destinations preserve article, moment and comment thread targets")
	func nativeCommunityStackMapping() throws {
		for route in try communityRoutes() {
			let destination = try #require(NativeRouteDestination.stackPage(route, parent: nil))
			switch (route, destination) {
			case (.articleReader(let expected), .article(let id, _)):
				#expect(id == expected)
			case (.momentDetail(let expected), .moment(let id)):
				#expect(id == expected)
			case (.commentThread(let expected), .thread(let target)):
				#expect(target == expected)
			default:
				Issue.record("Unexpected stack destination for \(route)")
			}
		}
	}

	@MainActor
	@Test("Compact live and offline routes preserve their factory positions")
	func nativePlayerStackMappingWithPosition() throws {
		let position = PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 2)
		for live in [Route.liveRoom(777), .liveRoom(777, zoom: .init(id: UUID()))] {
			#expect(NativeRouteDestination.stackPage(live, parent: nil) == nil)
			guard case let .live(room, origin)? = NativeRouteDestination.stackPage(live, parent: nil, position: position) else {
				Issue.record("Expected live destination for \(live)")
				continue
			}
			#expect(room == 777)
			#expect(origin == position)
		}

		let pager = try #require(OfflinePortraitPagingContext(
			items: [.init(downloadID: "local", preview: .init(title: "First")),
					.init(downloadID: "next", preview: .init(title: "Second"))],
			selectedID: "next"
		))
		let zoom = RouteZoomSource(id: UUID())
		#expect(NativeRouteDestination.stackPage(.offlinePlayer(""), parent: nil, position: position) == nil)
		#expect(NativeRouteDestination.stackPage(.offlinePager(.single("")), parent: nil, position: position) == nil)
		let routes: [(Route, OfflinePortraitPagingContext)] = [
			(.offlinePlayer("local"), .single("local")),
			(.offlinePlayer("local", zoom: zoom), .single("local")),
			(.offlinePager(pager), pager),
			(.offlinePager(pager, zoom: zoom), pager),
		]
		for (route, expected) in routes {
			#expect(NativeRouteDestination.stackPage(route, parent: nil) == nil)
			guard case let .offline(context, source)? = NativeRouteDestination.stackPage(route, parent: nil, position: position) else {
				Issue.record("Expected offline destination for \(route)")
				continue
			}
			#expect(context == expected)
			#expect(source == position)
		}
	}

	@MainActor
	@Test("Compact bangumi preserves position and history while wide layouts keep it in detail")
	func bangumiStackMappingAndWideIsolation() {
		let episode = BangumiHistoryEpisode(
			id: 73, aid: 101, cid: 202, progress: 125, duration: 1440,
			account: .init(mid: "303", identityRevision: 4, sessionGeneration: UUID())
		)
		let position = PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 2)
		let zoom = RouteZoomSource(id: UUID())
		let cases: [(Route, BangumiHistoryEpisode?)] = [
			(.bangumiDetail(42), nil),
			(.bangumiDetail(42, zoom: zoom), nil),
			(.bangumiHistory(42, episode: episode), episode),
			(.bangumiHistory(42, episode: episode, zoom: zoom), episode),
		]
		for (route, expected) in cases {
			let stack: [Route] = [.history, .userSpace(10), route]

			#expect(NavigationProjection.compactOccurrences(from: stack, tab: .mine).map(\.route) == stack)

			#expect(NavigationProjection.contentStack(from: stack) == [.history, .userSpace(10)])
			#expect(NavigationProjection.activeDetailRoute(from: stack) == route)
			#expect(NativeRouteDestination.content(route, parent: nil) == nil)
			#expect(NativeRouteDestination.stackPage(route, parent: nil) == nil)
			guard case let .bangumi(season, history, origin)? = NativeRouteDestination.stackPage(
				route, parent: nil, position: position
			) else {
				Issue.record("Expected bangumi destination for \(route)")
				continue
			}
			#expect(season == 42)
			#expect(origin == position)
			#expect(history == expected)
			if expected != nil {
				#expect(history?.resumeLookup == .resume(125))
			}
		}
	}

	@MainActor
	@Test("Live routes use the compact stack and remain wide detail destinations")
	func zoomedLiveRouteWideIsolation() {
		for live in [Route.liveRoom(777), .liveRoom(777, zoom: .init(id: UUID()))] {
			let stack: [Route] = [.history, live]

			#expect(NavigationProjection.compactOccurrences(from: stack, tab: .mine).map(\.route) == stack)

			#expect(NavigationProjection.contentStack(from: stack) == [.history])
			#expect(NavigationProjection.activeDetailRoute(from: stack) == live)
		}
	}

	@Test("Zoomed offline routes preserve their zoom source on the compact stack")
	func zoomedOfflineRouteRemainsCompact() {
		let zoom = RouteZoomSource(id: UUID())
		for route in [Route.offlinePlayer("local", zoom: zoom), .offlinePager(.single("next"), zoom: zoom)] {
			#expect(route.zoomSourceID == zoom.id)
			#expect(NavigationProjection.compactOccurrences(from: [.downloads, route], tab: .mine).map(\.route) == [.downloads, route])
		}
		#expect(Route.liveRoom(777, zoom: zoom).zoomSourceID == zoom.id)
	}

	@MainActor
	@Test("A quoted poll refreshes its parent even when both post IDs are unchanged")
	func quotedPollFingerprint() throws {
		func item(joined: Int) throws -> DynamicFeedResult.DynamicItem {
			try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"parent","orig":{"id_str":"source","modules":{"module_dynamic":{
			  "additional":{"vote":{"vote_id":42,"desc":"Poll","join_num":\(joined),"end_time":123,"choice_cnt":2}}
			}}}}
			""".utf8))
		}
		let before = try item(joined: 1)
		let after = try item(joined: 2)
		#expect(before.id == after.id)
		#expect(before.pollConfiguration == nil)
		#expect(after.pollConfigurations == [.init(id: 42, title: "Poll", joinNum: 2, endTime: 123,
												   choiceCount: 2, ownerID: "source")])
		#expect(DynamicsItemFingerprint(before) != DynamicsItemFingerprint(after))
	}

	@Test("NavigationProjection.project handles empty, content-only, and mixed stacks")
	func navigationProjectionProject() {
		#expect(NavigationProjection.project([]) == .empty)

		let contentOnly: [Route] = [.favorites, .userSpace(42)]
		#expect(NavigationProjection.project(contentOnly) == NavigationProjection(
			contentStack: [.favorites, .userSpace(42)],
			detail: nil
		))

		let video1 = Route.videoDetail(.bvid("BV1xx411c7mD"))
		let video2 = Route.videoDetail(.aid(100))
		let mixed: [Route] = [.favorites, video1, .userSpace(7), video2]
		#expect(NavigationProjection.project(mixed) == NavigationProjection(
			contentStack: [.favorites, .userSpace(7)],
			detail: video2
		))
	}

	private func communityRoutes() throws -> [Route] {
		let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":777,"oid":123,"mid":8888,"rcount":5,"like":10,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"Swift","avatar":""},"content":{"message":"Root"}}
		""".utf8))
		return [
			.articleReader(17), .momentDetail("123"),
			.commentThread(.init(oid: 123, type: 17, upMid: 8888, highlightRpid: 778, root: root))
		]
	}

	@Test("Compact native details stay in the prefix but stop the iPad content stack")
	func compactNativeDetailPrefix() throws {
		let music = try #require(MusicReference(musicID: "123"))
		let nativeDetails: [Route] = [
			.chat(talkerId: 99, name: "Swift", face: nil),
			.musicInfo(MusicDestination(reference: music)),
			.inAppWeb(URL(string: "https://www.bilibili.com/")!),
			.offlinePlayer("local", zoom: .init(id: UUID())),
			.offlinePager(.single("next"))
		]
		for detail in nativeDetails + (try communityRoutes()) {
			let stack: [Route] = [.history, detail, .userSpace(10)]
			#expect(NavigationProjection.compactOccurrences(from: stack, tab: .mine).map(\.route) == stack)

			#expect(NavigationProjection.contentStack(from: stack) == [.history])
		}
	}

	@MainActor
	@Test("Compact playback preserves positions and all subsequent routes")
	func compactPlaybackBoundary() throws {
		let prefix: [Route] = [.history] + (try communityRoutes())
		let video = Route.videoDetail(.aid(1))
		let stack = prefix + [video, .userSpace(10), video]
		let pages = NavigationProjection.compactOccurrences(from: stack, tab: .mine)
		#expect(pages.map(\.route) == stack)
		for index in [prefix.count, prefix.count + 2] {
			let page = pages[index]
			guard case let .video(target, position)? = NativeRouteDestination.stackPage(
				page.route, parent: nil, position: page.position
			) else { Issue.record("Missing video page"); return }
			#expect(Route.videoDetail(target) == video)
			#expect(position.depth == index)
			#expect(position.sidebarID == "sidebar.history")
		}
	}

	@Test("NavigationProjection.contentStack stops at the first detail route")
	func navigationProjectionContentStackPrefix() {
		let video = Route.videoDetail(.aid(1))
		let stack: [Route] = [.history, .userSpace(10), video, .userSpace(20), .liveRoom(99)]
		#expect(NavigationProjection.contentStack(from: stack) == [.history, .userSpace(10)])
		#expect(NavigationProjection.contentStack(from: [video, .userSpace(10)]).isEmpty)
	}

	@Test("Detail suffix keeps intervening content and absolute depths for repeated videos")
	func mixedDetailSuffix() {
		let video = Route.videoDetail(.aid(456))
		let user = Route.userSpace(99)
		let stack: [Route] = [.history, .userSpace(10), video, user, video, .favorites]
		let suffix = Array(NavigationProjection.compactOccurrences(from: stack, tab: .mine).dropFirst(2))
		#expect(suffix == [
			DetailRouteOccurrence(route: video, position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 2)),
			DetailRouteOccurrence(route: user, position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 3)),
			DetailRouteOccurrence(route: video, position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 4)),
			DetailRouteOccurrence(route: .favorites, position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.history", depth: 5)),
		])
	}

	@MainActor
	@Test("Detail returns reject stale requests and preserve the content prefix")
	func detailSuffixReturn() {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let scene = AppSceneSession(coordinator: coordinator, intents: AppIntentNavigationBridge(),
									login: FullscreenLoginHandoff(), inspect: { _ in }, refresh: { _ in },
									loadBlocklist: {}, clearHome: {})
		scene.attach(account: 1)
		defer { scene.detach() }
		let selection = SidebarSelection.tab(.search)
		coordinator.select(selection)
		let prefix: [Route] = [.userSpace(11), .userSpace(22)]
		let video = Route.videoDetail(.aid(456))
		for route in prefix + [video] {
			coordinator.navigate(to: route)
		}
		let stale = scene.shellPathRequest(for: selection, account: 1)
		coordinator.navigate(to: .userSpace(33))
		#expect(!scene.applyShellReturn(prefix, request: stale))
		let current = scene.shellPathRequest(for: selection, account: 1)
		#expect(current.origin == prefix + [video, .userSpace(33)])
		#expect(scene.applyShellReturn(prefix, request: current))
		#expect(scene.shellPathRequest(for: selection, account: 1).origin == prefix)
	}

	@MainActor
	@Test("Compact returns validate repeated player positions and preserve community routes")
	func compactCommunityReturn() throws {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let scene = AppSceneSession(coordinator: coordinator, intents: AppIntentNavigationBridge(),
									login: FullscreenLoginHandoff(), inspect: { _ in }, refresh: { _ in },
									loadBlocklist: {}, clearHome: {})
		scene.attach(account: 1)
		defer { scene.detach() }
		let selection = SidebarSelection.tab(.search)
		coordinator.select(selection)
		let prefix = try communityRoutes()
		let video = Route.videoDetail(.aid(456))
		let stack = prefix + [video, .articleReader(18), video]
		for route in stack {
			coordinator.navigate(to: route)
			if case .videoDetail(let target) = route {
				coordinator.settleVideoNavigation(target.videoID)
			}
		}

		let request = scene.shellPathRequest(for: selection, account: 1)
		try #require(request.origin == stack)
		let suffix = Array(NavigationProjection.compactOccurrences(from: stack, tab: .search).dropFirst(prefix.count))
		try #require(suffix.count == 3)
		#expect(suffix.map(\.position.depth) == [3, 4, 5])
		#expect(!scene.applyShellReturn(stack, request: request))
		#expect(!scene.applyShellReturn([suffix[2].route], request: request))
		#expect(coordinator.stack(for: .search) == stack)
		#expect(scene.applyShellReturn(prefix + [suffix[0].route], request: request))
		#expect(!scene.applyShellReturn(prefix, request: request))
		let current = scene.shellPathRequest(for: selection, account: 1)
		#expect(current.origin == prefix + [video])
		#expect(scene.applyShellReturn(prefix, request: current))
		#expect(coordinator.stack(for: .search) == prefix)
	}

	@Test("NavigationProjection.activeDetailRoute returns tail detail route only")
	func navigationProjectionActiveDetailRoute() {
		let video = Route.videoDetail(.aid(5))
		#expect(NavigationProjection.activeDetailRoute(from: []) == nil)
		#expect(NavigationProjection.activeDetailRoute(from: [.favorites]) == nil)
		#expect(NavigationProjection.activeDetailRoute(from: [.favorites, video]) == video)
		#expect(NavigationProjection.activeDetailRoute(from: [video, .userSpace(12)]) == nil)
	}

	@Test("DetailNavigation extracts root and nested detail path with accurate positions")
	func detailNavigationExtraction() {
		#expect(DetailNavigation(stack: [], tab: .home, sidebarID: nil) == nil)
		#expect(DetailNavigation(stack: [.favorites, .userSpace(1)], tab: .mine, sidebarID: nil) == nil)

		let video = Route.videoDetail(.bvid("BV1test"))
		let user = Route.userSpace(99)
		let live = Route.liveRoom(777)
		let stack: [Route] = [.favorites, video, user, live]

		let detailNav = DetailNavigation(stack: stack, tab: .mine, sidebarID: "sidebar.favorites")
		#expect(detailNav != nil)
		#expect(detailNav?.root == DetailRouteOccurrence(
			route: video,
			position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 1)
		))
		#expect(detailNav?.path == [
			DetailRouteOccurrence(
				route: video,
				position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 1)
			),
			DetailRouteOccurrence(
				route: user,
				position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 2)
			),
			DetailRouteOccurrence(
				route: live,
				position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 3)
			),
		])
	}

	@Test("SidebarDestination.folded and unfolded round-trip for all myContent rows")
	func sidebarDestinationFoldAndUnfold() {
		let nested: [Route] = [.userSpace(123), .videoDetail(.aid(456))]

		for row in SidebarDestination.myContent {
			let folded = SidebarDestination.folded(row, rowStack: nested)
			#expect(folded.first == row.root)
			#expect(Array(folded.dropFirst()) == nested)

			let unfolded = SidebarDestination.unfolded(tab: row.parentTab, stack: folded)
			#expect(unfolded?.row == row)
			#expect(unfolded?.rowStack == nested)
			#expect(SidebarDestination.selected(tab: row.parentTab, stack: folded) == row)
		}

		// Wrong parent tab or non-sidebar root must not unfold.
		let favoritesRow = SidebarDestination.myContent[0]
		let foldedFavorites = SidebarDestination.folded(favoritesRow, rowStack: nested)
		#expect(SidebarDestination.unfolded(tab: .home, stack: foldedFavorites) == nil)
		#expect(SidebarDestination.unfolded(tab: .mine, stack: []) == nil)
		#expect(SidebarDestination.unfolded(tab: .mine, stack: [.messages]) == nil)
	}

	@Test("ShellNavigationPolicy only shows sidebar on regular-width iPad")
	func shellNavigationPolicy() {
		#expect(ShellNavigationPolicy.showsSidebar(isPad: true, isRegularWidth: true) == true)
		#expect(ShellNavigationPolicy.showsSidebar(isPad: true, isRegularWidth: false) == false)
		#expect(ShellNavigationPolicy.showsSidebar(isPad: false, isRegularWidth: true) == false)
		#expect(ShellNavigationPolicy.showsSidebar(isPad: false, isRegularWidth: false) == false)
	}

	@Test("Dynamics empty feedback matches the feed selection and has no action")
	@MainActor
	func dynamicsEmptyFeedback() throws {
		let moments = String(localized: "No Moments")
		let following = String(localized: "Posts from people you follow will appear here.")
		let cases: [(DynamicFeedSelection, String, String)] = [
			(.category(.all), moments, following),
			(.people(authorMID: nil), moments, following),
			(.people(authorMID: 42), moments, String(localized: "No dynamics from this person yet.")),
			(.category(.bangumi), String(localized: "No Anime Updates"),
			 String(localized: "Follow some anime and their updates will appear here.")),
			(.category(.article), String(localized: "No Articles"),
			 String(localized: "Articles from people you follow will appear here.")),
		]
		let traits = UITraitCollection(preferredContentSizeCategory: .large)
		for (selection, title, detail) in cases {
			let state = DynamicsEmptyFeedbackState.empty(selection)
			let config = try #require(state.makeConfiguration(onAction: {}))
			#expect(config.image != nil)
			#expect(config.text == title, "Selection: \(selection)")
			#expect(config.secondaryText == detail, "Selection: \(selection)")
			#expect(config.button.title == nil)
			#expect(config.buttonProperties.primaryAction == nil)
			#expect(state.inlineHeight(for: 320, traits: traits) >= 260)
		}
	}

	@Test("Dynamics sign-in invokes its action and errors preserve caller-supplied anime hints")
	@MainActor
	func dynamicsSignInAndErrorFeedback() throws {
		var signIns = 0
		let signIn = try #require(DynamicsEmptyFeedbackState.signIn.makeConfiguration(onAction: { signIns += 1 }))
		#expect(signIn.text == String(localized: "Sign In Required"))
		#expect(signIn.secondaryText == String(localized: "Sign in to view dynamics."))
		#expect(signIn.button.title == String(localized: "Sign In"))
		let action = try #require(signIn.buttonProperties.primaryAction)
		#expect(signIns == 0)
		UIButton().sendAction(action)
		#expect(signIns == 1)

		let hint = String(localized: "This usually means the account isn't following any anime yet.")
		let message = "HTTP 503\n\(hint)"
		let error = try #require(DynamicsEmptyFeedbackState.error(message).makeConfiguration(onAction: {}))
		#expect(error.secondaryText == message)
	}

	@Test("Reusing a dynamics cell for empty and none clears the retry action")
	@MainActor
	func dynamicsFeedbackCellReuse() throws {
		let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 320, height: 260))
		var retries = 0
		cell.contentConfiguration = DynamicsEmptyFeedbackState.error("HTTP 503").makeConfiguration { retries += 1 }
		let error = try #require(cell.contentConfiguration as? UIContentUnavailableConfiguration)
		#expect(error.text == String(localized: "Couldn't Load Feed"))
		#expect(error.secondaryText == "HTTP 503")
		#expect(error.button.title == String(localized: "Retry"))
		let retry = try #require(error.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		#expect(retries == 1)

		cell.contentConfiguration = DynamicsEmptyFeedbackState.empty(.category(.all)).makeConfiguration {}
		let empty = try #require(cell.contentConfiguration as? UIContentUnavailableConfiguration)
		#expect(empty.text == String(localized: "No Moments"))
		#expect(empty.secondaryText == String(localized: "Posts from people you follow will appear here."))
		#expect(empty.button.title == nil)
		#expect(empty.buttonProperties.primaryAction == nil)
		#expect(retries == 1)

		cell.contentConfiguration = DynamicsEmptyFeedbackState.none.makeConfiguration {}
		#expect(cell.contentConfiguration == nil)
		#expect(retries == 1)
	}

	@Test("Dynamics feedback reserves a minimum height and grows for long errors on narrow screens")
	@MainActor
	func dynamicsFeedbackInlineHeight() {
		let traits = UITraitCollection(preferredContentSizeCategory: .large)
		let narrow: CGFloat = 280
		#expect(DynamicsEmptyFeedbackState.none.inlineHeight(for: narrow, traits: traits) == 0)
		#expect(DynamicsEmptyFeedbackState.signIn.inlineHeight(for: narrow, traits: traits) >= 260)

		let short = DynamicsEmptyFeedbackState.error("HTTP 503")
		let long = DynamicsEmptyFeedbackState.error(String(repeating: "The feed service is temporarily unavailable. ", count: 20))
		let shortHeight = short.inlineHeight(for: narrow, traits: traits)
		let narrowHeight = long.inlineHeight(for: narrow, traits: traits)
		#expect(shortHeight >= 260)
		#expect(narrowHeight > shortHeight)
		#expect(narrowHeight > long.inlineHeight(for: 600, traits: traits))
	}
}

@Suite("Bilibili Link Parsing & Resolution")
struct BiliLinkParsingTests {
	@MainActor
	@Test func rootToastReplacementReusesHostAndClearsRetiringViews() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		let page = ContentLinkFeedbackController()
		let notices = AppNoticeCenter()
		let links = ContentLinkController()
		let lifetime = ContentLinkLifetime()
		defer {
			page.detach()
			window.isHidden = true
		}
		func mount() {
			page.mountRoot(on: host, notices: notices, links: links,
						   context: lifetime.capture(), bottomPadding: 0)
		}
		func banners() -> [NativeToastView] {
			page.view.subviews.compactMap { $0 as? NativeToastView }
		}
		mount()
		notices.show("Loading", style: .progress)
		let id = try #require(notices.messageHostID)
		mount()
		let first = try #require(banners().first)
		for text in ["Second", "Third"] {
			notices.show(text, style: .success)
			#expect(notices.messageHostID == id)
			mount()
		}
		#expect(first.superview == nil)
		#expect(banners().count <= 2)
		let latest = try #require(banners().last)
		mount()
		#expect(banners().last === latest)
		page.detach()
		#expect(banners().isEmpty)
	}

	@MainActor
	@Test("Link feedback follows the presenting scope and ignores stale cancellation")
	func scopedLinkFeedback() throws {
		let controller = ContentLinkController()
		let parent = ContentLinkLifetime()
		let child = ContentLinkLifetime()
		defer { withExtendedLifetime((parent, child)) {} }
		let origin = parent.capture().joining(child.capture(), presentsFeedback: false)
		let page = ContentLinkFeedbackController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
		func feedback(_ scope: UUID, padding: CGFloat = 0) -> ContentLinkFeedback {
			ContentLinkFeedback(controller: controller, scopeID: scope, bottomPadding: padding, reducesMotion: true)
		}
		func descendants(_ view: UIView) -> [UIView] {
			[view] + view.subviews.flatMap(descendants)
		}
		func cancelButton() throws -> UIButton {
			try #require(descendants(page.view).compactMap { $0 as? UIButton }.first)
		}

		// Cancel both short links synchronously before the resolver gets a main-actor turn.
		let url = URL(string: "https://b23.tv/AbCdEfG")!
		defer { controller.cancel() }
		controller.open(url, context: origin) { _ in Issue.record("Unexpected navigation") }
		page.update(feedback(child.id))
		#expect(page.view.subviews.isEmpty)
		let first = feedback(parent.id)
		#expect(first.current?.status == .loading)
		page.update(first)
		page.view.layoutIfNeeded()
		let capsule = try #require(page.view.subviews.first)
		let button = try cancelButton()
		#expect(capsule.bounds.height >= 40 && capsule.bounds.width <= page.view.bounds.width - 2 * AppSpacing.l)
		#expect(button.accessibilityLabel == String(localized: "Cancel"))
		#expect(descendants(capsule).contains { ($0 as? UIActivityIndicatorView)?.isAnimating == true })
		#expect(page.view.hitTest(CGPoint(x: 10, y: 10), with: nil) == nil)
		let bottom = capsule.frame.maxY
		page.update(feedback(parent.id, padding: 54))
		page.view.layoutIfNeeded()
		#expect(page.view.subviews.count == 1 && page.view.subviews.first === capsule)
		#expect(abs(capsule.frame.maxY - (bottom - 54)) < 1)

		controller.open(url, context: origin) { _ in Issue.record("Unexpected navigation") }
		let replacement = try #require(controller.presentation)
		#expect(first.current == nil)
		button.sendActions(for: .primaryActionTriggered)
		#expect(controller.presentation == replacement)
		page.update(feedback(parent.id))
		let newButton = try cancelButton()
		#expect(newButton !== button)
		newButton.sendActions(for: .primaryActionTriggered)
		#expect(controller.presentation == nil)
		page.update(nil)
		#expect(page.view.subviews.isEmpty)
	}

	@MainActor
	@Test("Link alerts offer retry only for failures and original pages only for web schemes")
	func contentLinkAlertActions() throws {
		let page = ContentLinkFeedbackController()
		var state = ContentLinkController.Presentation(id: UUID(), scopeID: UUID(), status: .loading,
													   pageURL: URL(string: "https://b23.tv/AbCdEfG")!)
		#expect(page.makeAlert(for: state) == nil)
		state.status = .failed("Offline")
		let failure = try #require(page.makeAlert(for: state))
		#expect(failure.title == String(localized: "Unable to Open Link"))
		#expect(failure.message == "Offline")
		#expect(failure.actions.compactMap(\.title) == [
			String(localized: "Retry"), String(localized: "Open Original Page"), String(localized: "Cancel")
		])
		state.status = .unsupported
		let web = try #require(page.makeAlert(for: state))
		#expect(web.title == String(localized: "Link Unavailable"))
		#expect(web.message == String(localized: "This link cannot be opened in SwiftPili."))
		#expect(web.actions.compactMap(\.title) == [String(localized: "Open Original Page"), String(localized: "Cancel")])
		state.pageURL = URL(string: "bilibili://unknown")!
		let custom = try #require(page.makeAlert(for: state))
		#expect(custom.actions.count == 1 && custom.actions.first?.style == .cancel)
	}

	@MainActor
	@Test("Link alerts wait for other presentations and detach without cancelling a replacement")
	func contentLinkAlertTransition() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let page = ContentLinkFeedbackController()
		let controller = ContentLinkController()
		let lifetime = ContentLinkLifetime()
		let url = URL(string: "bilibili://unknown-feature/123")!
		func waitUntil(_ ready: @MainActor () -> Bool) async throws {
			let deadline = ContinuousClock.now + .seconds(2)
			while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
			try #require(ready())
		}
		func request() {
			controller.open(url, context: lifetime.capture()) { _ in Issue.record("Unexpected navigation") }
			page.update(ContentLinkFeedback(controller: controller, scopeID: lifetime.id,
											bottomPadding: 0, reducesMotion: true))
		}
		window.rootViewController = page
		window.isHidden = false
		defer {
			page.update(nil)
			controller.cancel()
			window.isHidden = true
		}
		try await waitUntil { page.viewIfLoaded?.window != nil && page.transitionCoordinator == nil }
		let blocker = UIAlertController(title: "Other", message: nil, preferredStyle: .alert)
		page.present(blocker, animated: false)
		request()
		request()
		let replacement = try #require(controller.presentation)
		#expect(page.presentedViewController === blocker)
		blocker.dismiss(animated: false)
		try await waitUntil { page.presentedViewController is UIAlertController && page.presentedViewController !== blocker }
		let alert = try #require(page.presentedViewController)
		#expect(alert.title == String(localized: "Link Unavailable"))
		page.update(nil)
		try await waitUntil { page.presentedViewController == nil }
		#expect(controller.presentation == replacement)
	}

	@Test("Video URLs with query parameters resolve natively instead of failing")
	func videoURLsWithQueryParamsResolveNatively() {
		let withQueries = URL(
			string: "https://www.bilibili.com/video/BV1xx411c7mD?p=2&t=30&spmid=333.1007&share_copy=hi&from=search"
		)!
		#expect(BiliURLParser.localResult(withQueries) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let schemeWithQuery = URL(string: "bilibili://video/BV1xx411c7mD?from=share&t=12")!
		#expect(BiliURLParser.localResult(schemeWithQuery) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let shortVideoPath = URL(string: "https://www.bilibili.com/s/video/av170001?p=3")!
		#expect(BiliURLParser.localResult(shortVideoPath) == .native(.videoDetail(.aid(170001))))

		let festivalURL = URL(string: "https://www.bilibili.com/festival/2025?bvid=bv1xx411c7mD")!
		#expect(BiliURLParser.localResult(festivalURL) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let listURL = URL(string: "https://www.bilibili.com/list/watchlater?bvid=BV1xx411c7mD")!
		#expect(BiliURLParser.localResult(listURL) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let mediaListPath = URL(string: "https://www.bilibili.com/medialist/play/ml12345/BV1xx411c7mD")!
		#expect(BiliURLParser.localResult(mediaListPath) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let mediaListQuery = URL(string: "https://www.bilibili.com/medialist/play/ml12345?aid=456789")!
		#expect(BiliURLParser.localResult(mediaListQuery) == .native(.videoDetail(.aid(456789))))
	}

	@Test("Shortener paths reject false-positive BV/AID codes and resolve valid direct IDs")
	func shortenerPathValidation() {
		let falsePositiveBV = URL(string: "https://b23.tv/bv3K9xQ")!
		#expect(BiliLinkResolver.resolve(url: falsePositiveBV) == .needsRedirect(falsePositiveBV))
		#expect(BiliURLParser.localResult(falsePositiveBV) == nil)

		let numericShortCode = URL(string: "https://b23.tv/123456")!
		#expect(BiliLinkResolver.resolve(url: numericShortCode) == .needsRedirect(numericShortCode))

		let epShortLink = URL(string: "https://b23.tv/ep123456")!
		#expect(BiliLinkResolver.resolve(url: epShortLink) == .needsRedirect(epShortLink))

		let validBVShort = URL(string: "https://b23.tv/BV1xx411c7mD")!
		#expect(BiliURLParser.localResult(validBVShort) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

		let validAVShort = URL(string: "https://acg.tv/av170001")!
		#expect(BiliURLParser.localResult(validAVShort) == .native(.videoDetail(.aid(170001))))

		let validSeasonShort = URL(string: "https://b23.tv/ss34430")!
		#expect(BiliURLParser.localResult(validSeasonShort) == .native(.bangumiDetail(34430)))

		for domain in ["b23.tv", "bili2233.cn", "acg.tv", "bili22.cn", "bili23.cn", "bili33.cn"] {
			let shortURL = URL(string: "https://\(domain)/AbCdEfG")!
			#expect(BiliLinkHostPolicy.isShortener(shortURL.host) == true)
			#expect(BiliURLParser.handlesContent(shortURL) == true)
			#expect(BiliLinkResolver.resolve(url: shortURL) == .needsRedirect(shortURL))
		}
	}

	@Test("Major Bilibili web paths resolve to native destinations")
	func bilibiliWebPaths() {
		let bangumiSS = URL(string: "https://www.bilibili.com/bangumi/play/ss34430")!
		#expect(BiliURLParser.parse(bangumiSS) == .bangumiDetail(34430))

		let searchAll = URL(string: "https://search.bilibili.com/all?from_source=webcommentline_search&keyword=SwiftUI")!
		#expect(BiliURLParser.parse(searchAll) == .search(.all, keyword: "SwiftUI"))

		let searchVideo = URL(string: "https://search.bilibili.com/video?keyword=Metal")!
		#expect(BiliURLParser.parse(searchVideo) == .search(.video, keyword: "Metal"))

		let searchUser = URL(string: "https://search.bilibili.com/upuser?keyword=Bilibili")!
		#expect(BiliURLParser.parse(searchUser) == .search(.user, keyword: "Bilibili"))

		let mobileSearch = URL(string: "https://m.bilibili.com/search?keyword=iPad")!
		#expect(BiliURLParser.parse(mobileSearch) == .search(.all, keyword: "iPad"))

		let mobileDynamic = URL(string: "https://m.bilibili.com/dynamic/987654321")!
		#expect(BiliURLParser.parse(mobileDynamic) == .momentDetail("987654321"))

		let webDynamic = URL(string: "https://www.bilibili.com/dynamic/987654321")!
		#expect(BiliURLParser.parse(webDynamic) == .momentDetail("987654321"))

		let tDynamic = URL(string: "https://t.bilibili.com/987654321")!
		#expect(BiliURLParser.parse(tDynamic) == .momentDetail("987654321"))

		let opus = URL(string: "https://www.bilibili.com/opus/987654321")!
		#expect(BiliURLParser.parse(opus) == .momentDetail("987654321"))

		let articleUpper = URL(string: "https://www.bilibili.com/read/CV123456")!
		#expect(BiliURLParser.parse(articleUpper) == .articleReader(123456))

		let articleMobilePath = URL(string: "https://www.bilibili.com/read/mobile/123456")!
		#expect(BiliURLParser.parse(articleMobilePath) == .articleReader(123456))

		let articleMobileQuery = URL(string: "https://www.bilibili.com/read/mobile?id=123456")!
		#expect(BiliURLParser.parse(articleMobileQuery) == .articleReader(123456))

		let liveH5 = URL(string: "https://live.bilibili.com/h5/21452505")!
		#expect(BiliURLParser.parse(liveH5) == .liveRoom(21452505))
	}

	@Test("Case-insensitive bilibili:// deep links parse all supported hosts")
	func bilibiliCustomSchemeParsing() {
		#expect(BiliURLParser.parse(URL(string: "bilibili://video/av123")!) == .videoDetail(.aid(123)))
		#expect(BiliURLParser.parse(URL(string: "BILIBILI://video/bv1xx411c7mD")!) == .videoDetail(.bvid("BV1xx411c7mD")))
		#expect(BiliURLParser.parse(URL(string: "bilibili://video/170001")!) == .videoDetail(.aid(170001)))
		#expect(BiliURLParser.parse(URL(string: "bilibili://live/21452505")!) == .liveRoom(21452505))
		#expect(BiliURLParser.parse(URL(string: "bilibili://space/42")!) == .userSpace(42))
		#expect(BiliURLParser.parse(URL(string: "bilibili://author/42")!) == .userSpace(42))
		#expect(BiliURLParser.parse(URL(string: "bilibili://user/42")!) == .userSpace(42))
		#expect(BiliURLParser.parse(URL(string: "bilibili://opus/detail/888999")!) == .momentDetail("888999"))
		#expect(BiliURLParser.parse(URL(string: "bilibili://following/detail/888999")!) == .momentDetail("888999"))
		#expect(BiliURLParser.parse(URL(string: "bilibili://dt/888999")!) == .momentDetail("888999"))
		#expect(BiliURLParser.parse(URL(string: "bilibili://article/cv654")!) == .articleReader(654))
		#expect(BiliURLParser.parse(URL(string: "bilibili://read/654")!) == .articleReader(654))
		#expect(BiliURLParser.parse(URL(string: "bilibili://bangumi/season/34430")!) == .bangumiDetail(34430))
		#expect(BiliURLParser.parse(URL(string: "bilibili://pgc/season/34430")!) == .bangumiDetail(34430))
		#expect(BiliURLParser.parse(URL(string: "bilibili://search?keyword=Swift")!) == .search(.all, keyword: "Swift"))

		let browserVideo = URL(
			string: "bilibili://browser?url=https%3A%2F%2Fwww.bilibili.com%2Fvideo%2FBV1xx411c7mD"
		)!
		#expect(BiliURLParser.parse(browserVideo) == .videoDetail(.bvid("BV1xx411c7mD")))

		let browserActivity = URL(
			string: "bilibili://browser?url=https%3A%2F%2Fwww.bilibili.com%2Fblackboard%2Factivity.html"
		)!
		#expect(
			BiliURLParser.localResult(browserActivity)
				== .native(.inAppWeb(URL(string: "https://www.bilibili.com/blackboard/activity.html")!))
		)
	}

	@Test("Unknown Bilibili HTTP(S) URLs open directly in InAppWebView; unmapped custom schemes remain unsupported")
	func unknownBilibiliWebRoutesToInAppWeb() {
		let activity = URL(string: "https://www.bilibili.com/blackboard/activity-xyz.html?spm_id_from=333.1")!
		#expect(
			BiliURLParser.localResult(activity)
				== .native(.inAppWeb(URL(string: "https://www.bilibili.com/blackboard/activity-xyz.html")!))
		)

		let bangumiEP = URL(string: "https://www.bilibili.com/bangumi/play/ep123456")!
		#expect(BiliURLParser.localResult(bangumiEP) == .native(.inAppWeb(bangumiEP)))

		let unmappedScheme = URL(string: "bilibili://unknown-feature/123")!
		#expect(BiliURLParser.localResult(unmappedScheme) == .unsupported(unmappedScheme))
	}

	@Test("ArticleContentParser preserves anchor links and UIKitDynamicRichTextBuilder strips CJK punctuation")
	func richTextAndArticleLinkExtraction() {
		let html = #"<div id="read-article-holder"><p>See <a href="https://www.bilibili.com/video/BV1xx411c7mD">this video</a> now.</p><figure><img src="https://i0.hdslb.com/bfs/article/sample.jpg"></figure></div>"#
		let parsed = ArticleContentParser.parseIndexed(pageHTML: html)
		#expect(parsed.blocks.count == 2)
		#expect(parsed.indexedBlocks.count == 2)
		#expect(parsed.imageURLs == [URL(string: "https://i0.hdslb.com/bfs/article/sample.jpg")!])
		#expect(parsed.indexedBlocks.first?.imageIndex == nil)
		#expect(parsed.indexedBlocks.last?.imageIndex == 0)
		if case .paragraph(let attributed) = parsed.blocks.first {
			#expect(String(attributed.characters) == "See this video now.")
			let links = attributed.runs.compactMap { $0.link }
			#expect(links == [URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")!])
		} else {
			Issue.record("Expected paragraph block")
		}

		let inline = UIKitDynamicRichTextBuilder.inlineLinks(
			in: "点击链接https://b23.tv/abc123。或者看（https://www.bilibili.com/video/BV1xx411c7mD）！"
		)
		#expect(inline["https://b23.tv/abc123"] == URL(string: "https://b23.tv/abc123"))
		#expect(
			inline["https://www.bilibili.com/video/BV1xx411c7mD"]
				== URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")
		)
	}

	@Test("ClipboardLinkDetector supports shortener share links")
	func clipboardShortenerDetection() {
		let shareText = "【测试视频】 https://b23.tv/AbCdEfG"
		let suggestion = ClipboardLinkDetector.suggestion(for: shareText)
		#expect(suggestion?.action == .shortLink(URL(string: "https://b23.tv/AbCdEfG")!))
	}

	@Test("Clipboard link detection supports off, prompt, and direct open modes safely")
	@MainActor
	func clipboardDetectionModes() throws {
		let suite = "clipboard-mode-test-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }

		// Missing or invalid stored values safely fall back to .off
		#expect(ClipboardLinkDetector.mode(in: defaults) == .off)
		defaults.set(true, forKey: ClipboardLinkDetector.settingsKey)
		#expect(ClipboardLinkDetector.mode(in: defaults) == .off)
		defaults.set("invalid_value", forKey: ClipboardLinkDetector.settingsKey)
		#expect(ClipboardLinkDetector.mode(in: defaults) == .off)

		let link = "https://www.bilibili.com/video/BV1xx411c7mD"

		// Off mode does not read clipboard
		let offCoordinator = AppCoordinator()
		var readCount = 0
		offCoordinator.inspectClipboardForLink(changeCount: 1, defaults: defaults) {
			readCount += 1
			return link
		}
		#expect(readCount == 0)
		#expect(offCoordinator.clipboardSuggestion == nil)

		// Prompt mode populates clipboardSuggestion without navigating
		ClipboardLinkDetector.setMode(.prompt, in: defaults)
		let promptCoordinator = AppCoordinator()
		promptCoordinator.inspectClipboardForLink(changeCount: 1, defaults: defaults) { link }
		#expect(promptCoordinator.clipboardSuggestion != nil)
		#expect(promptCoordinator.stack(for: .home).isEmpty)

		// Direct mode skips when blocked by modal, then navigates once when clear
		ClipboardLinkDetector.setMode(.direct, in: defaults)
		let directCoordinator = AppCoordinator()
		directCoordinator.inspectClipboardForLink(changeCount: 1, defaults: defaults, isBlockedByModal: true) { link }
		#expect(directCoordinator.stack(for: .home).isEmpty)
		#expect(directCoordinator.clipboardSuggestion == nil)

		directCoordinator.inspectClipboardForLink(changeCount: 1, defaults: defaults, isBlockedByModal: false) { link }
		#expect(directCoordinator.clipboardSuggestion == nil)
		#expect(directCoordinator.stack(for: .home).count == 1)

		// Same content with a new changeCount does not re-navigate
		directCoordinator.inspectClipboardForLink(changeCount: 2, defaults: defaults, isBlockedByModal: false) { link }
		#expect(directCoordinator.stack(for: .home).count == 1)
	}

	@Test("MusicCoverAspectPolicy, MusicDestination, MusicDetail, and MusicRecommendVideo support square covers, copy helpers, and in-app routes")
	func musicDetailCoverCopyAndNavigationHelpers() throws {
		#expect(!MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 500, height: 500)))
		#expect(!MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 400, height: 600)))
		#expect(MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 1280, height: 720)))

		let ref = try #require(MusicReference(musicID: "MA406539453952182640", originAid: 12345, originCid: 67890))
		let dest = MusicDestination(reference: ref, titleSeed: "发现《安和桥》")
		#expect(dest.cleanedTitleSeed == "安和桥")
		#expect(dest.originVideoID == .aid(12345))

		let detailJSON = """
		{
		  "music_title": "安和桥",
		  "origin_artist_list": "宋冬野",
		  "mv_aid": 0,
		  "mv_bvid": "",
		  "mv_cover": "http://i0.hdslb.com/bfs/station_src/music_metadata/cover.jpg",
		  "album": "安和桥北",
		  "listen_pv": 3034546224,
		  "music_rank": "热歌榜NO.14",
		  "artists_list": [{"mid": 0, "name": "宋冬野", "face": "", "identity": "演唱者"}]
		}
		""".data(using: .utf8)!
		let detail = try JSONDecoder().decode(MusicDetail.self, from: detailJSON)
		#expect(detail.cleanTitle == "安和桥")
		#expect(detail.artistText == "宋冬野")
		#expect(detail.formattedArtistAndTitle == "宋冬野 - 安和桥")
		#expect(detail.inAppSearchKeyword == "安和桥 宋冬野")
		#expect(detail.cleanRank == "热歌榜NO.14")
		#expect(detail.listenPv == 3034546224)
		#expect(detail.mvVideoID == nil)
		#expect(detail.displayArtists.first?.cleanIdentity == "演唱者")

		let videoJSON = """
		{
		  "aid": 114770116156321,
		  "bvid": "BV1CcgrzFEMQ",
		  "cid": 30769217843,
		  "cover": "http://i2.hdslb.com/bfs/archive/sample.jpg",
		  "title": " 《安和桥》现场版 ",
		  "mid": 9666167,
		  "up_nick_name": "VV音乐局",
		  "play": 1062598,
		  "danmu": 1388,
		  "duration": 251,
		  "label": "人气飙升"
		}
		""".data(using: .utf8)!
		let video = try JSONDecoder().decode(MusicRecommendVideo.self, from: videoJSON)
		#expect(video.videoID == .bvid("BV1CcgrzFEMQ"))
		#expect(video.cleanTitle == "《安和桥》现场版")
		#expect(video.cleanOwnerName == "VV音乐局")
		#expect(video.coverURL == "https://i2.hdslb.com/bfs/archive/sample.jpg")
		#expect(video.cleanBadgeLabel == "人气飙升")
	}

	@MainActor
	@Test("Dynamics feed keeps readable columns and extracts media summaries")
	func dynamicsWaterfallLayoutAndSummaryExtraction() throws {
		#expect(DynamicsWaterfallCollectionLayout.columnCount(for: 393, isAccessibilityCategory: false) == 1)
		#expect(DynamicsWaterfallCollectionLayout.columnCount(for: 440, isAccessibilityCategory: false) == 1)
		#expect(DynamicsWaterfallCollectionLayout.columnCount(for: 768, isAccessibilityCategory: false) == 2)
		#expect(DynamicsWaterfallCollectionLayout.columnCount(for: 1024, isAccessibilityCategory: false) == 3)
		#expect(DynamicsWaterfallCollectionLayout.columnCount(for: 393, isAccessibilityCategory: true) == 1)

		#expect(abs(DynamicsWaterfallSummary.clampAspectRatio(width: 900, height: 1200) - 1.3333) < 0.01)
		#expect(DynamicsWaterfallSummary.clampAspectRatio(width: 400, height: 2000) == 1.35)
		#expect(DynamicsWaterfallSummary.clampAspectRatio(width: 2000, height: 400) == 0.65)
		#expect(DynamicsWaterfallSummary.clampAspectRatio(width: nil, height: nil) == 1.0)

		let drawJSON = """
		{
		  "id_str": "987654321",
		  "type": "DYNAMIC_TYPE_DRAW",
		  "modules": {
		    "module_author": {"mid": 42, "name": "画师A", "face": "http://i0.hdslb.com/bfs/face/a.jpg"},
		    "module_dynamic": {
		      "desc": {"text": "今日份摸鱼速涂"},
		      "major": {
		        "type": "MAJOR_TYPE_DRAW",
		        "draw": {
		          "items": [
		            {"src": "http://i0.hdslb.com/bfs/album/1.jpg", "width": 1000, "height": 1300},
		            {"src": "http://i0.hdslb.com/bfs/album/2.jpg", "width": 1000, "height": 1000}
		          ]
		        }
		      }
		    },
		    "module_stat": {"like": {"count": 128, "status": true}, "comment": {"count": 19}}
		  }
		}
		""".data(using: .utf8)!
		let drawItem = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: drawJSON)
		let summary = DynamicsWaterfallSummary.extract(from: drawItem)
		#expect(summary.postID == "987654321")
		#expect(summary.coverURL == "https://i0.hdslb.com/bfs/album/1.jpg")
		#expect(abs(summary.coverAspectRatio - 1.3) < 0.001)
		#expect(summary.topBadge == .photoCount(2))
		#expect(summary.bodyText == "今日份摸鱼速涂")
		#expect(summary.authorName == "画师A")
		#expect(summary.authorMID == 42)
		#expect(summary.fallbackLikeCount == 128)
		#expect(summary.fallbackLiked == true)
	}

	@Test("VideoEpisodeDrawerDisplayMode computes adaptive grid columns and filters parts by number or title")
	func videoEpisodeDrawerDisplayModeHelpers() throws {
		let shortPagesJSON = """
		[
		  {"cid": 1, "page": 1, "part": "01", "duration": 120},
		  {"cid": 2, "page": 2, "part": "02", "duration": 130}
		]
		""".data(using: .utf8)!
		let shortPages = try JSONDecoder().decode([VideoInfo.VideoPage].self, from: shortPagesJSON)
		#expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: shortPages, isRegularWidth: false) == 4)
		#expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: shortPages, isRegularWidth: true) == 5)

		let longPagesJSON = """
		[
		  {"cid": 10, "page": 1, "part": "第一章 Swift 并发基础与 Actor 模型", "duration": 900},
		  {"cid": 20, "page": 2, "part": "第二章 Structured Concurrency 实战", "duration": 1020}
		]
		""".data(using: .utf8)!
		let longPages = try JSONDecoder().decode([VideoInfo.VideoPage].self, from: longPagesJSON)
		#expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: longPages, isRegularWidth: false) == 2)
		#expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: longPages, isRegularWidth: true) == 3)
		#expect(VideoEpisodeDrawerDisplayMode.matchesPart(longPages[0], query: "P1"))
		#expect(VideoEpisodeDrawerDisplayMode.matchesPart(longPages[1], query: "Structured"))
		#expect(!VideoEpisodeDrawerDisplayMode.matchesPart(longPages[0], query: "Structured"))
		#expect(VideoEpisodeDrawerDisplayMode.list.next == .grid)
		#expect(VideoEpisodeDrawerDisplayMode.grid.next == .list)
	}

	@MainActor
	@Test("MomentForwardRow formattedForwardText highlights @mentions and falls back cleanly")
	func momentForwardFormattedText() throws {
		let nodesJSON = """
		[
		  {"type": "RICH_TEXT_NODE_TYPE_TEXT", "text": "转发动态 "},
		  {"type": "RICH_TEXT_NODE_TYPE_AT", "text": "@测试UP主"},
		  {"type": "RICH_TEXT_NODE_TYPE_TEXT", "text": "：支持一下"}
		]
		""".data(using: .utf8)!
		let nodes = try JSONDecoder().decode([DynamicRichContent.Node].self, from: nodesJSON)
		let formatted = MomentForwardRow.formattedForwardText(rawText: nil, nodes: nodes)
		#expect(formatted != nil)
		#expect(String(formatted!.characters) == "转发动态 @测试UP主：支持一下")

		let plain = MomentForwardRow.formattedForwardText(rawText: "  纯文本转发  ", nodes: nil)
		#expect(plain != nil)
		#expect(String(plain!.characters) == "纯文本转发")

		let empty = MomentForwardRow.formattedForwardText(rawText: "   ", nodes: [])
		#expect(empty == nil)
	}

	@MainActor
	@Test("Moment detail metadata, archive stats, full-width single image layout, and commentThread route")
	func momentDetailEditorialRefinements() throws {
		let detailJSON = """
		{
		  "id_str": "1029384756",
		  "modules": {
		    "module_author": {
		      "name": "测试UP",
		      "face": "https://i0.hdslb.com/bfs/face/member/noface.jpg",
		      "mid": 8888,
		      "following": true,
		      "pub_ts": 1700000000,
		      "pub_location_text": "IP属地：上海",
		      "pub_action": "投稿了视频"
		    },
		    "module_dynamic": {
		      "desc": {"text": "这是一段动态详情正文"},
		      "major": {
		        "type": "MAJOR_TYPE_ARCHIVE",
		        "archive": {
		          "aid": "123",
		          "bvid": "BV1xx411c7mD",
		          "title": "测试视频标题",
		          "cover": "https://i0.hdslb.com/bfs/archive/sample.jpg",
		          "duration_text": "05:20",
		          "stat": {"play": "12.8万", "danmaku": "642"}
		        }
		      }
		    }
		  }
		}
		""".data(using: .utf8)!
		let item = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: detailJSON)
		let author = try #require(item.modules?.moduleAuthor)
		#expect(author.following == true)
		#expect(author.pubLocationText == "IP属地：上海")
		#expect(author.pubAction == "投稿了视频")
		let footer = try #require(author.detailMetaFooterText)
		#expect(footer.contains("IP属地：上海"))
		#expect(!footer.contains("\u{00B7}"))

		let archive = try #require(item.modules?.moduleDynamic?.major?.archive)
		let statSub = try #require(archive.formattedStatSubtitle)
		#expect(statSub.contains("12.8万"))
		#expect(statSub.contains("642"))
		#expect(!statSub.contains("\u{00B7}"))

		let feedLayout = UIKitDynamicDrawGridView.computeLayout(
			count: 1,
			firstPixelSize: CGSize(width: 1200, height: 900),
			availableWidth: 390,
			maxWidth: nil,
			fullWidthSingleImage: false
		)
		let detailLayout = UIKitDynamicDrawGridView.computeLayout(
			count: 1,
			firstPixelSize: CGSize(width: 1200, height: 900),
			availableWidth: 390,
			maxWidth: nil,
			fullWidthSingleImage: true
		)
		#expect(feedLayout.frames[0].width <= 320)
		#expect(detailLayout.frames[0].width == 390)
		#expect(detailLayout.frames[0].height == 293)

		let vm = MomentDetailViewModel()
		vm.item = item
		#expect(vm.copyableBodyText == "这是一段动态详情正文")
		#expect(MomentDetailViewModel.shareURL(for: "1029384756")?.absoluteString == "https://t.bilibili.com/1029384756")

		let commentJSON = """
		{
		  "rpid": 777,
		  "oid": 123,
		  "mid": 8888,
		  "rcount": 5,
		  "count": 5,
		  "like": 10,
		  "ctime": 1700000000,
		  "member": {"mid": "8888", "uname": "测试UP", "avatar": ""},
		  "content": {"message": "置顶评论"}
		}
		""".data(using: .utf8)!
		let rootComment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: commentJSON)
		let route = Route.commentThread(CommentThreadRouteTarget(
			oid: 123, type: 1, upMid: 8888, highlightRpid: nil, root: rootComment
		))
		#expect(!route.requiresCoverCloseButton)
		#expect(RouteColumn.of(route) == .detail)
	}
}

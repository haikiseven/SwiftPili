import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native Mine page")
struct MinePageTests {
	@Test(arguments: [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityMedium])
	func coldProfileKeepsShortcutsInPlace(size: UIContentSizeCategory) async throws {
		let model = MineViewModel()
		let page = MinePageController(model: model, coordinator: AppCoordinator())
		page.applyHostEnvironment(.init(isTabSelected: false))
		page.traitOverrides.preferredContentSizeCategory = size
		page.configure(signedIn: true, hasAccounts: true, sidebar: false)
		let window = UIWindow(windowScene: try await activeMessageTestScene())
		window.rootViewController = page
		window.isHidden = false
		defer { page.tearDown(); window.isHidden = true; window.rootViewController = nil }
		window.layoutIfNeeded()
		let table = page.tableView
		let path = IndexPath(row: 0, section: 1)
		table.layoutIfNeeded()
		let shortcuts = try #require(table.cellForRow(at: path))
		let profile = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		let spinner = try #require(profile.contentView.subviews.compactMap { $0 as? UIActivityIndicatorView }.first)
		#expect(spinner.isAnimating)
		let initial = table.rectForRow(at: path).minY - table.contentOffset.y
		model.isLoading = true
		try await Task.sleep(for: .milliseconds(50))
		table.layoutIfNeeded()
		#expect(abs(table.rectForRow(at: path).minY - table.contentOffset.y - initial) < 1)
		let mid = Int(AuthManager.shared.dedeUserID ?? "") ?? 42
		let data = try JSONSerialization.data(withJSONObject: [
			"mid": mid, "name": "Alice", "face": "", "level": 6,
			"sign": size == .large ? "Hello" : String(repeating: "今天的旅行和拍摄记录", count: 6)
		])
		model.userInfo = try JSONDecoder().decode(UserInfo.self, from: data)
		model.isLoading = false
		for _ in 0..<50 where spinner.isAnimating {
			try await Task.sleep(for: .milliseconds(10))
		}
		table.layoutIfNeeded()
		#expect(!spinner.isAnimating)
		#expect(table.cellForRow(at: path) === shortcuts)
		let loaded = table.rectForRow(at: path).minY - table.contentOffset.y
		#expect(abs(loaded - initial) < 1, "Shortcuts moved from \(initial) to \(loaded)")
	}


	@Test func recentHistoryDetectsChangesWithoutANewPlaybackEvent() throws {
		func row(_ changes: [String: Any]) throws -> HistoryResult.HistoryItem {
			var fields: [String: Any] = ["kid": 1, "title": "Episode", "progress": 12, "view_at": 100]
			fields.merge(changes) { _, new in new }
			return try JSONDecoder().decode(HistoryResult.HistoryItem.self, from: JSONSerialization.data(withJSONObject: fields))
		}
		let original = try row([:])
		#expect(try original == row([:]))
		for change in [["author_name": "UP"], ["duration": 120], ["covers": ["cover"]], ["show_title": "Series"]] as [[String: Any]] {
			let updated = try row(change)
			#expect(original.id == updated.id && original != updated)
		}
	}

	@Test func pendingHistoryReservesTheLoadedRowAndHidesReusedContent() throws {
		let cell = MineHistoryCell(style: .default, reuseIdentifier: "history")
		func height() -> CGFloat {
			cell.contentView.systemLayoutSizeFitting(CGSize(width: 340, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
		}
		cell.configure(nil)
		let reserved = height()
		#expect(!cell.isUserInteractionEnabled && cell.accessibilityElementsHidden)
		let data = Data(#"{"kid":1,"title":"Episode","duration":100,"progress":30,"history":{"business":"archive","bvid":"BV1xx411c7mD"}}"#.utf8)
		let item = try JSONDecoder().decode(HistoryResult.HistoryItem.self, from: data)
		cell.configure(item)
		#expect(abs(height() - reserved) < 1)
		#expect(!cell.accessibilityElementsHidden && cell.cover.superview != nil)
		cell.prepareForReuse()
		cell.configure(nil)
		#expect(cell.accessibilityValue == nil && cell.accessibilityElementsHidden)
		cell.configure(item)
		#expect(cell.contentView.alpha == 1 && !cell.accessibilityElementsHidden)
	}

	@Test func unresolvedProfileEndsWithRetryAndEmptyHistory() async throws {
		guard !AuthManager.shared.isLoggedIn else { return }
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		page.loadViewIfNeeded()
		page.configure(signedIn: true, hasAccounts: true, sidebar: false)
		let window = UIWindow(windowScene: try await activeMessageTestScene())
		window.rootViewController = page
		window.isHidden = false
		defer { page.tearDown(); window.isHidden = true; window.rootViewController = nil }
		window.layoutIfNeeded()
		let table = page.tableView
		let historyTable = page.view.subviews.compactMap { $0 as? UITableView }.first { $0 !== table && !$0.isHidden } ?? table
		let historySection = historyTable === table ? 2 : 0
		for _ in 0..<50 where historyTable.numberOfRows(inSection: historySection) != 1 {
			try await Task.sleep(for: .milliseconds(10))
		}
		table.layoutIfNeeded()
		let cell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		#expect(cell.accessoryType == .disclosureIndicator)
		#expect(historyTable.numberOfRows(inSection: historySection) == 1)
		page.configure(signedIn: false, hasAccounts: true, sidebar: false)
		table.layoutIfNeeded()
		#expect(!(table.cellForRow(at: IndexPath(row: 0, section: 0)) is MineProfileCell))
	}

	@Test func settingsPreserveSidebarPreference() async throws {
		let scene = try await activeMessageTestScene()
		guard scene.traitCollection.userInterfaceIdiom == .pad else { return }
		let window = UIWindow(windowScene: scene)
		let tabs = UITabBarController()
		tabs.mode = .tabSidebar
		let nav = UINavigationController(rootViewController: UIViewController())
		tabs.tabs = [UITab(title: String(localized: "Mine"), image: UIImage(systemName: "person.fill"),
						   identifier: "mine") { _ in nav }]
		window.rootViewController = tabs
		window.isHidden = false
		defer { window.isHidden = true; window.rootViewController = nil }
		window.layoutIfNeeded()
		for hidden in [false, true] {
			UIView.performWithoutAnimation { tabs.sidebar.isHidden = hidden }
			let settings = MinePageSettingsContainer(SettingsHubPageController(style: .insetGrouped)
				.searchable(placeholder: String(localized: "Search settings")))
			UIView.performWithoutAnimation {
				nav.pushViewController(settings, animated: false)
				window.layoutIfNeeded()
			}
			await Task.yield()
			window.layoutIfNeeded()
			#expect(tabs.sidebar.isHidden == hidden)
			UIView.performWithoutAnimation { _ = nav.popViewController(animated: false) }
			window.layoutIfNeeded()
			#expect(tabs.sidebar.isHidden == hidden)
		}
	}

	@Test func padSettingsStayCenteredSingleColumnAcrossWidths() throws {
		let hub = SettingsHubPageController(style: .insetGrouped)
		let settings = MinePageSettingsContainer(hub)
		settings.traitOverrides.horizontalSizeClass = .regular
		settings.traitOverrides.verticalSizeClass = .regular
		for width: CGFloat in [1024, 834, 560] {
			settings.view.frame = CGRect(x: 0, y: 0, width: width, height: 1100)
			settings.view.setNeedsLayout()
			settings.view.layoutIfNeeded()
			#expect(hub.view.frame == settings.view.bounds)
			#expect(settings.contentScrollView(for: .top) === hub.tableView)
			#expect(hub.additionalSafeAreaInsets.left == 0 && hub.additionalSafeAreaInsets.right == 0)
		}
	}

	@Test func widePadSeparatesRecentHistoryAndRestoresCompactSections() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.traitOverrides.horizontalSizeClass = .regular
		page.traitOverrides.verticalSizeClass = .regular
		guard page.traitCollection.userInterfaceIdiom == .pad else { return }
		page.loadViewIfNeeded()
		page.configure(signedIn: true, hasAccounts: true, sidebar: true)
		let history = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first { $0 !== page.tableView })
		page.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
		page.layoutTables(division: nil)
		#expect(!history.isHidden && history.numberOfSections == 1)
		#expect(page.tableView.numberOfSections == 3)
		page.view.frame.size.width = 560
		page.layoutTables(division: nil)
		#expect(history.isHidden && page.tableView.numberOfSections == 4)
		page.configure(signedIn: false, hasAccounts: true, sidebar: true)
		page.view.frame.size.width = 1024
		page.layoutTables(division: nil)
		#expect(history.isHidden && page.tableView.numberOfSections == 2)
	}

	@Test func dividedPanesReachThePageEdgesInsideTheHardwareSafeArea() throws {
		let host = UIViewController()
		host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 80)
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 951, height: 669))
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer { window.isHidden = true }
		host.addChild(page)
		page.view.frame = host.view.bounds
		host.view.addSubview(page.view)
		page.didMove(toParent: host)
		page.configure(signedIn: false, hasAccounts: true, sidebar: false)
		window.layoutIfNeeded()
		let division = CGRect(x: 475, y: 0, width: 36, height: 669)
		page.layoutTables(division: division)
		let other = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first { $0 !== page.tableView })
		let bounds = page.view.bounds
		#expect(page.view.safeAreaInsets.right >= 80)
		#expect(page.tableView.frame.minX == bounds.minX && page.tableView.frame.maxX == division.minX)
		#expect(other.frame.minX == division.maxX && other.frame.maxX == bounds.maxX,
				"The outer pane keeps its side margin only when it touches the page edge")
	}

	@Test func unfoldedTablesReturnToOneListWithoutLosingDestinations() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 80))
		page.configure(signedIn: false, hasAccounts: true, sidebar: false)
		page.view.frame = CGRect(x: 0, y: 0, width: 800, height: 580)
		page.layoutTables(division: CGRect(x: 390, y: 0, width: 20, height: 580))
		let other = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first { $0 !== page.tableView })
		#expect(page.tableView.numberOfSections == 1)
		#expect(other.numberOfSections == 2)
		#expect(!other.isHidden && !other.scrollsToTop)
		#expect(other.contentInset.bottom == 80)
		#expect(page.tableView.tableHeaderView?.bounds.height == AppSpacing.xl)
		#expect(other.tableHeaderView?.bounds.height == AppSpacing.xl)
		page.view.frame.size.width = 350
		page.layoutTables(division: nil)
		#expect(other.isHidden)
		#expect(page.tableView.numberOfSections == 3)
		#expect(page.tableView.numberOfRows(inSection: 2) == 2)
		page.configure(signedIn: false, hasAccounts: true, sidebar: true)
		#expect(page.tableView.tableHeaderView == nil)
	}

	@Test func settingsSearchLinesUpWithTheGroupedRows() throws {
		let hub = SettingsHubPageController(style: .insetGrouped).searchable(placeholder: "Search settings")
		defer { hub.tearDown() }
		let settings = MinePageSettingsContainer(hub)
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
		window.rootViewController = UINavigationController(rootViewController: settings)
		window.makeKeyAndVisible()
		defer { window.isHidden = true }
		#expect(settings.navigationItem.searchController == nil)
		for width: CGFloat in [1024, 744, 390] {
			window.frame.size.width = width
			window.layoutIfNeeded()
			hub.tableView.layoutIfNeeded()
			let field = hub.searchBar.searchTextField
			let frame = field.convert(field.bounds, to: hub.tableView)
			let cell = try #require(hub.tableView.visibleCells.first)
			let row = cell.convert(cell.bounds, to: hub.tableView)
			#expect(abs(frame.minX - row.minX) < 1, "Search starts with the rows at \(width) pt")
			#expect(abs(frame.maxX - row.maxX) < 1, "Search ends with the rows at \(width) pt")
		}
	}

	@Test func singleColumnSpansTheFullWidth() {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		for width: CGFloat in [900, 900, 350] {
			page.view.frame = CGRect(x: 0, y: 0, width: width, height: 700)
			page.viewDidLayoutSubviews()
			#expect(page.tableView.frame == page.view.bounds)
			#expect(page.additionalSafeAreaInsets.left == 0 && page.additionalSafeAreaInsets.right == 0)
		}
	}

	@Test func dividedMineSeparatesProfileAndHistory() throws {
		let safe = CGRect(x: 10, y: 0, width: 780, height: 580)
		let division = CGRect(x: 425, y: 0, width: 22, height: 580)
		let panes = try #require(MinePageController.panes(safe: safe, division: division, rtl: false))
		#expect(panes.primary.maxX == division.minX)
		#expect(panes.companion.minX == division.maxX)
		#expect(panes.primary.minY == 12)
		#expect(MinePageController.panes(safe: safe, division: division, rtl: true)?.primary == panes.companion)
		#expect(MinePageController.panes(safe: safe, division: nil, rtl: false) == nil)
		for loggedIn in [true, false] {
			let sections = MinePageController.sections(signedIn: loggedIn, hasAccounts: false,
				sidebar: false, accessible: false, historyCount: 3)
			let split = MinePageController.splitIndex(sections)
			#expect(sections[split].first == (loggedIn ? .history(0) : .shortcut(.downloads)))
		}
	}

	@Test func bottomInsetOnlyAddsMissingAccessoryHeight() {
		typealias Inset = CollectionBottomInset
		#expect(Inset.additional(required: 86, safeArea: 34, applied: 0) == 52)
		#expect(Inset.additional(required: 86, safeArea: 86, applied: 52) == 52)
		#expect(Inset.additional(required: 34, safeArea: 86, applied: 52) == 0)
		#expect(Inset.additional(required: 0, safeArea: 34, applied: 0) == 0)
		#expect(Inset.additional(required: .infinity, safeArea: 34, applied: 0) == 0)
	}

	@Test func historyMountRoutesLatestSourceOnce() throws {
		let session = MineHistorySession()
		var routes: [UUID] = []
		let frame = CGRect(x: 12, y: 40, width: 96, height: 54)
		session.prepare(frame: frame) { routes.append($0) }
		let first = try #require(session.source)
		session.prepare(frame: frame) { routes.append($0) }
		let latest = try #require(session.source)
		session.mounted(first.id)
		session.mounted(latest.id)
		session.mounted(latest.id)
		#expect(routes == [latest.id])
		#expect(session.source?.id == latest.id)
		#expect(session.source?.frame == frame)
	}

	@Test func historyMountCancelledOnTabExitAndTeardown() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		let session = MineHistorySession()
		page.historySession = session
		var count = 0
		session.prepare(frame: CGRect(x: 0, y: 0, width: 96, height: 54)) { _ in count += 1 }
		let first = try #require(session.source)
		page.applyHostEnvironment(.init(isTabSelected: false))
		page.applyHostEnvironment(.init(isTabSelected: true))
		session.mounted(first.id)
		session.prepare(frame: CGRect(x: 0, y: 0, width: 96, height: 54)) { _ in count += 1 }
		let second = try #require(session.source)
		page.tearDown()
		session.mounted(second.id)
		#expect(count == 0)
	}

	@Test("Signed-out users still have downloads and can reopen saved accounts")
	func signedOut() {
		let rows = MinePageController.sections(signedIn: false, hasAccounts: true, sidebar: false, accessible: false, historyCount: 6)
		#expect(rows == [[.destination(.login)], [.shortcut(.downloads)], [.destination(.accounts), .destination(.settings)]])
		let compact = MinePageController.sections(signedIn: false, hasAccounts: false, sidebar: true, accessible: false, historyCount: 0)
		#expect(compact == [[.destination(.login)], [.destination(.settings)]])
	}

	@Test("Recent history stops at three and sidebar shortcuts do not appear twice")
	func content() {
		let rows = MinePageController.sections(signedIn: true, hasAccounts: true, sidebar: false, accessible: false, historyCount: 9)
		#expect(rows == [[.profile], [.grid], [.history(0), .history(1), .history(2)],
						 [.destination(.accounts), .destination(.settings)], [.logout]])
		let wide = MinePageController.sections(signedIn: true, hasAccounts: true, sidebar: true, accessible: false, historyCount: 0)
		#expect(wide[1] == [.emptyHistory])
		#expect(!wide.flatMap { $0 }.contains(.grid))
		let large = MinePageController.sections(signedIn: true, hasAccounts: true, sidebar: false, accessible: true, historyCount: 0)
		#expect(large[1] == MineQuickAccessItem.allCases.map(MinePageController.Row.shortcut))
	}

	@Test("Native rows route to external destinations only while visible and selected")
	func routing() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		page.applyHostEnvironment(.init())
		let table = page.tableView
		var routes: [MineDestination] = []
		page.onDestination = { routes.append($0) }
		page.configure(signedIn: false, hasAccounts: true, sidebar: true)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		page.tableView(table, didSelectRowAt: .init(row: 0, section: 0))
		page.tableView(table, didSelectRowAt: .init(row: 0, section: 1))
		page.tableView(table, didSelectRowAt: .init(row: 1, section: 1))
		#expect(routes == [.login, .accounts, .settings])
		#expect(page.refreshControl != nil && table.scrollsToTop)
		page.applyHostEnvironment(.init(isTabSelected: false, scrollToTopTick: 2))
		#expect(!table.scrollsToTop)
		let login = IndexPath(row: 0, section: 0)
		page.tableView(table, didSelectRowAt: login)
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		page.applyHostEnvironment(.init())
		page.tableView(table, didSelectRowAt: login)
		page.tearDown()
		page.tableView(table, didSelectRowAt: login)
		#expect(routes == [.login, .accounts, .settings])
		#expect(page.onDestination == nil && !table.scrollsToTop)
	}

	@Test("Mine pushes native pages and stale completions cannot pop another destination")
	func nativeDestinations() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		let nav = UINavigationController(rootViewController: page)
		nav.loadViewIfNeeded()
		page.configure(signedIn: false, hasAccounts: true, sidebar: true)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		let table = page.tableView
		page.tableView(table, didSelectRowAt: .init(row: 0, section: 0))
		let login = try #require(nav.topViewController as? LoginPageController)
		let finish = try #require(login.onLogin)
		finish()
		#expect(nav.topViewController === page)
		page.tableView(table, didSelectRowAt: .init(row: 0, section: 1))
		let accounts = try #require(nav.topViewController as? AccountSwitcherController)
		finish()
		#expect(nav.topViewController === accounts)
		accounts.onSwitch?()
		#expect(nav.topViewController === page)
		page.tableView(table, didSelectRowAt: .init(row: 1, section: 1))
		let settings = try #require(nav.topViewController as? MinePageSettingsContainer)
		settings.loadViewIfNeeded()
		let hub = try #require(settings.children.first as? SettingsHubPageController)
		settings.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
		for left: CGFloat in [0, 280, 380, 0] {
			settings.additionalSafeAreaInsets.left = left
			settings.view.setNeedsLayout()
			settings.view.layoutIfNeeded()
			#expect(hub.view.frame == settings.view.bounds)
			#expect(hub.additionalSafeAreaInsets.left == 0 && hub.additionalSafeAreaInsets.right == 0)
		}
		settings.view.frame = CGRect(x: 0, y: 0, width: 600, height: 768)
		settings.additionalSafeAreaInsets.left = 0
		settings.view.setNeedsLayout()
		settings.view.layoutIfNeeded()
		let narrowSafe = settings.view.safeAreaLayoutGuide.layoutFrame
		#expect(hub.view.frame == settings.view.bounds)
		#expect(hub.additionalSafeAreaInsets.left == 0)
		#expect(hub.additionalSafeAreaInsets.right == 0)
		#expect(narrowSafe.width == 600)
		#expect(!settings.view.clipsToBounds)
		#expect(settings.contentScrollView(for: .top) === hub.tableView)
		#expect(hub.view.backgroundColor == UIColor.systemGroupedBackground)
	}

	@Test("Logout is destructive only inside a confirmation anchored to the table, not a reusable cell")
	func logout() throws {
		let page = MinePageController(model: MineViewModel(), coordinator: AppCoordinator())
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 80))
		page.configure(signedIn: true, hasAccounts: true, sidebar: true)
		let table = page.tableView
		let path = IndexPath(row: 0, section: 3)
		let alert = page.logoutDialog(at: path)
		#expect(alert.title == String(localized: "Sign out of current account?"))
		#expect(alert.preferredStyle == .actionSheet)
		#expect(alert.actions.map(\.style) == [.destructive, .cancel])
		#expect(alert.actions.first?.title == String(localized: "Logout"))
		if let anchor = alert.popoverPresentationController {
			#expect(anchor.sourceView === table)
			#expect(anchor.sourceRect == table.rectForRow(at: path))
		}
		#expect(table.adjustedContentInset.bottom >= 80)
		page.tearDown()
	}

	@Test("Edit belongs to the navigation owner and is retired on sign-out, tab change and teardown")
	func navigation() throws {
		let model = MineViewModel()
		let mid = Int(AuthManager.shared.dedeUserID ?? "") ?? 42
		let data = try JSONSerialization.data(withJSONObject: ["mid": mid, "name": "Alice", "face": ""])
		model.userInfo = try JSONDecoder().decode(UserInfo.self, from: data)
		let page = MinePageController(model: model, coordinator: AppCoordinator())
		let owner = UIViewController()
		let other = UIBarButtonItem()
		owner.navigationItem.rightBarButtonItem = other
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		defer { page.tearDown() }
		page.configure(signedIn: true, hasAccounts: true, sidebar: false)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		let first = try #require(owner.navigationItem.rightBarButtonItem)
		#expect(first.accessibilityLabel == String(localized: "Edit Profile"))
		#expect(owner.navigationItem.title == String(localized: "Mine"))
		#expect(owner.navigationItem.largeTitleDisplayMode == .never)
		#expect(page.navigationItem.rightBarButtonItem == nil)
		page.applyHostEnvironment(.init())
		#expect(owner.navigationItem.rightBarButtonItems == [first, other])
		page.applyHostEnvironment(.init(isTabSelected: false))
		#expect(!first.isEnabled && owner.navigationItem.rightBarButtonItems == [other])
		page.applyHostEnvironment(.init())
		let second = try #require(owner.navigationItem.rightBarButtonItem)
		#expect(second !== first && second !== other)
		page.configure(signedIn: false, hasAccounts: true, sidebar: false)
		#expect(!second.isEnabled && owner.navigationItem.rightBarButtonItems == [other])
		page.configure(signedIn: true, hasAccounts: true, sidebar: true)
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		page.configure(signedIn: true, hasAccounts: true, sidebar: false)
		#expect(owner.navigationItem.rightBarButtonItems == [other])
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		#expect(owner.navigationItem.rightBarButtonItems?.count == 2)
		page.tearDown()
		#expect(owner.navigationItem.rightBarButtonItems == [other])
	}

	@Test("The stats row has two actions; the shortcut grid keeps route order")
	func controls() {
		var opened: [Route] = []
		let stats = MinePageContent.stats(nil) { opened.append($0) }
		for case let button as UIControl in stats.subviews { button.sendActions(for: .touchUpInside) }
		#expect(opened == [.following(mid: nil), .followers(mid: nil)])
		opened.removeAll()
		let shortcuts = MinePageContent.shortcuts { opened.append($0) }
		for case let button as UIButton in shortcuts.subviews { button.sendActions(for: .touchUpInside) }
		#expect(opened == MineQuickAccessItem.allCases.map(\.route))
	}
	@Test func profileCombinesIdentityAndStatsWithIndependentActions() throws {
		let data = Data(#"{"mid":42,"name":"白昼放映室","face":"","sign":"记录日常，也分享喜欢的电影。","level":5,"coins":72}"#.utf8)
		let user = try JSONDecoder().decode(UserInfo.self, from: data)
		let stats = UserStatResult(following: 123, follower: 18400, dynamicCount: 252)
		for size in [UIContentSizeCategory.large, .accessibilityLarge] {
			var space = false
			var routes: [Route] = []
			let traits = UITraitCollection(preferredContentSizeCategory: size)
			let edit = UIButton(type: .system)
			edit.setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
			let view = try #require(MinePageContent.profile(user, stats: stats, traits: traits, edit: edit,
				open: { space = true }, navigate: { routes.append($0) }) as? UIStackView)
			let top = try #require(view.arrangedSubviews.first as? UIStackView)
			let identity = try #require(top.arrangedSubviews.first as? UIControl)
			let counts = try #require(view.arrangedSubviews.last as? UIStackView)
			identity.sendActions(for: .touchUpInside)
			for case let button as UIControl in counts.arrangedSubviews { button.sendActions(for: .touchUpInside) }
			#expect(space && routes == [.following(mid: nil), .followers(mid: nil)])
			let fitted = view.systemLayoutSizeFitting(CGSize(width: 306, height: 0), withHorizontalFittingPriority: .required,
													 verticalFittingPriority: .fittingSizeLevel)
			view.frame = CGRect(origin: .zero, size: fitted)
			view.layoutIfNeeded()
			#expect(top.frame.maxY < counts.frame.minY && identity.frame.maxX <= edit.frame.minX)
			Attachment.record(UIGraphicsImageRenderer(bounds: view.bounds).pngData {
				view.layer.render(in: $0.cgContext)
			}, named: "Profile-\(size.rawValue).png")
		}
	}

	@Test("Mine shortcuts switch to matching custom bottom tabs instead of pushing duplicates")
	func shortcutSwitchesToCustomBottomTab() throws {
		let suite = "MinePageTests.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let downloads = try #require(SidebarDestination.myContent.first { $0.root == .downloads })
		let prefs = BottomTabs(defaults: defaults)
		prefs.save([.tab(.home), .row(downloads), .tab(.mine)])

		let coordinator = AppCoordinator()
		coordinator.select(.tab(.mine))
		let page = MinePageController(model: MineViewModel(), coordinator: coordinator, bottomTabs: prefs)
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		page.configure(signedIn: false, hasAccounts: false, sidebar: false)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		page.tableView.layoutIfNeeded()
		page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
		#expect(coordinator.shellSelection == .row(downloads))
		#expect(coordinator.stack(for: .mine).isEmpty)

		prefs.save([.tab(.home), .tab(.dynamics), .tab(.mine)])
		coordinator.select(.tab(.mine))
		page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
		#expect(coordinator.shellSelection == .tab(.mine))
		#expect(coordinator.stack(for: .mine) == [.downloads])
	}
}

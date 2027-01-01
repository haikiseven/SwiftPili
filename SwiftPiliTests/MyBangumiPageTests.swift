import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("My Bangumi UIKit page")
struct MyBangumiPageTests {
	@Test func libraryHostUpdatesInsetAndRestoresOnlyOwnedNavigationFields() throws {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let host = LibraryPageHostController()
		let nav = UINavigationController(rootViewController: host)
		host.navigationItem.largeTitleDisplayMode = .always
		func bind(_ bottom: CGFloat) {
			host.bind(page: .myBangumi, auth: .shared, accounts: .shared,
					  navigation: coordinator, bottom: bottom) {}
		}
		bind(0)
		defer { host.detach() }
		let child = try #require(host.children.first as? MyBangumiPageController)
		let grid = try #require(child.view.subviews.compactMap { $0 as? UICollectionView }.first)
		child.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		child.view.layoutIfNeeded()
		let baseline = grid.contentInset.bottom
		host.applyHostEnvironment(.init(bottomSafeAreaInset: 80))
		child.view.layoutIfNeeded()
		let updated = grid.contentInset.bottom
		#expect(updated == 82 && updated > baseline)
		host.navigationItem.title = "Updated"
		bind(80)
		child.view.layoutIfNeeded()
		#expect(host.children.first === child && grid.contentInset.bottom == updated)
		bind(0)
		child.view.layoutIfNeeded()
		#expect(grid.contentInset.bottom == baseline)
		host.detach()
		#expect(nav.topViewController === host)
		#expect(host.navigationItem.title == "Updated")
		#expect(host.navigationItem.largeTitleDisplayMode == .always)
	}

	@Test func libraryHostRejectsStaleDismissAfterCoordinatorRebind() throws {
		let host = LibraryPageHostController()
		let nav = UINavigationController(rootViewController: host)
		let first = AppCoordinator(playbackHookProvider: { nil })
		let second = AppCoordinator(playbackHookProvider: { nil })
		var calls: [Int] = []
		func bind(_ coordinator: AppCoordinator, _ value: Int) {
			host.bind(page: .detail(5, "Collection", isSeason: false), auth: .shared,
					  accounts: .shared, navigation: coordinator, bottom: 34) { calls.append(value) }
		}
		bind(first, 1)
		defer { host.detach() }
		let old = try #require(host.children.first as? FavoriteDetailPageController)
		let stale = try #require(old.onDismiss)
		bind(second, 2)
		let current = try #require(host.children.first as? FavoriteDetailPageController)
		bind(second, 3)
		stale()
		current.onDismiss?()
		#expect(nav.topViewController === host && old.parent == nil)
		#expect(old.onDismiss == nil && calls == [3])
	}

	@Test func libraryHostRetainsPageAndRejectsCoveredOrReplacedDismissals() throws {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let host = LibraryPageHostController()
		let nav = UINavigationController(rootViewController: host)
		host.navigationItem.title = "Library"
		host.navigationItem.largeTitleDisplayMode = .always
		var dismissals = 0
		func bind(_ page: LibraryDestination.Page, bottom: CGFloat = 0) {
			host.bind(page: page, auth: .shared, accounts: .shared, navigation: coordinator,
					  bottom: bottom) { dismissals += 1 }
		}
		let detail = LibraryDestination.Page.detail(5, "Collection", isSeason: false)
		bind(detail)
		let first = try #require(host.children.first as? FavoriteDetailPageController)
		let close = try #require(first.onDismiss)
		bind(detail, bottom: 80)
		#expect(host.children.count == 1 && host.children.first === first)
		nav.pushViewController(UIViewController(), animated: false)
		close()
		#expect(dismissals == 0)
		nav.popViewController(animated: false)
		close()
		#expect(dismissals == 1)
		bind(.myBangumi)
		close()
		#expect(dismissals == 1 && first.parent == nil)
		#expect(host.navigationItem.title == String(localized: "My Bangumi"))
		#expect(host.navigationItem.largeTitleDisplayMode == .never)
		host.detach()
		host.detach()
		#expect(host.children.isEmpty && host.navigationItem.title == "Library")
		#expect(host.navigationItem.largeTitleDisplayMode == .always)
	}

	@Test func librarySessionRetiresOldDetailBeforeReusingHost() throws {
		let nav = AppCoordinator(playbackHookProvider: { nil })
		let session = LibraryPageSession()
		func make(_ page: LibraryDestination.Page) -> UIViewController {
			let identity = LibraryPageSession.Identity(page: page, account: AccountManager.shared.identityRevision,
													   login: AuthManager.shared.sessionGeneration)
			return session.make(identity, auth: .shared, accounts: .shared, navigation: nav)
		}
		let detail = try #require(make(.detail(5, "Collection", isSeason: false)) as? FavoriteDetailPageController)
		var dismissals = 0
		session.update(detail, bottomInset: 34) { dismissals += 1 }
		let oldClose = try #require(detail.onDismiss)
		session.detach(detail)
		let replacement = make(.myBangumi)
		defer { session.detach(replacement) }
		session.update(replacement, bottomInset: 0) { dismissals += 1 }
		session.detach(detail)
		oldClose()
		#expect(replacement is MyBangumiPageController)
		#expect(detail.onDismiss == nil && dismissals == 0)
	}

	private typealias Item = BangumiFollowResult.FollowedBangumi
	private enum Failure: LocalizedError {
		case offline
		var errorDescription: String? { "offline" }
	}

	@Test("Native category and status controls keep the other selection and restart at page one")
	func controls() async throws {
		var requests: [String] = []
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: {
			mid, category, filter, page, size in
			requests.append("\(mid):\(category.rawValue):\(filter.rawValue):\(page):\(size)")
			return .init(list: [Item(seasonId: category.rawValue)], total: 1)
		})
		let page = MyBangumiPageController(model: model) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let views = page.view.subviews
		let categories = try #require(views.compactMap { $0 as? PillBarView<BangumiFollowCategory> }.first)
		let grid = try #require(views.compactMap { $0 as? UICollectionView }.first)
		let refresh = try #require(grid.refreshControl)
		#expect(views.contains { $0 is PillBarView<MyBangumiStatusFilter> })
		let drama = try #require(categories.viewWithTag(1) as? UIButton)
		#expect(model.category == .anime)
		page.select(category: .anime, filter: .watching)
		await page.loadTask?.value
		#expect(grid.numberOfItems(inSection: 0) == 1)
		drama.sendActions(for: .touchUpInside)
		#expect(model.items.isEmpty)
		await page.loadTask?.value
		#expect(model.category == .drama)
		#expect(model.statusFilter == .watching)
		#expect(model.items.map(\.seasonId) == [2])
		drama.sendActions(for: .touchUpInside)
		#expect(page.loadTask == nil)
		refresh.sendActions(for: .valueChanged)
		await page.loadTask?.value
		#expect(requests == ["42:1:2:1:24", "42:2:2:1:24", "42:2:2:1:24"])
	}

	@Test("First-page failure offers native retry, and signed-out pages never fetch")
	func initialFeedback() async throws {
		var calls = 0
		let fetch: MyBangumiViewModel.Fetch = { _, _, _, _, _ in
			calls += 1
			if calls == 1 { throw Failure.offline }
			return .init(list: [], total: 0)
		}
		let guest = MyBangumiViewModel(mid: nil, isCurrent: { true }, syncCenter: .init(), fetch: fetch)
		await guest.loadInitial()
		#expect(calls == 0)
		#expect(!guest.hasMore)
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: fetch)
		let page = MyBangumiPageController(model: model) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		await model.loadInitial()
		let failure = page.feedbackConfiguration()
		#expect(failure.secondaryText == "offline")
		#expect(failure.button.title == String(localized: "Retry"))
		let retry = try #require(failure.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		await page.loadTask?.value
		#expect(calls == 2)
		#expect(model.error == nil)
		#expect(page.feedbackConfiguration().text == String(localized: "No Followed Titles"))
	}

	@Test("The last five rows prefetch; a failed page keeps rows, pauses auto-load and retries without duplicates")
	func paging() async throws {
		var pages: [Int] = []
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: {
			_, _, _, number, _ in
			pages.append(number)
			if number == 1 { return .init(list: (1...24).map { Item(seasonId: $0) }, total: 25) }
			if pages.count == 2 { throw Failure.offline }
			return .init(list: [Item(seasonId: 24), Item(seasonId: 25), Item(seasonId: 25)], total: 25)
		})
		let page = MyBangumiPageController(model: model) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		await model.loadInitial()
		let cell = UICollectionViewCell(frame: .zero)
		page.collectionView(grid, willDisplay: cell, forItemAt: .init(row: 18, section: 0))
		#expect(page.loadTask == nil)
		for index in 19...23 { page.collectionView(grid, willDisplay: cell, forItemAt: .init(row: index, section: 0)) }
		await page.loadTask?.value
		#expect(model.items.count == 24)
		#expect(page.footerState == .error(message: "offline", retryTitle: String(localized: "Retry")))
		await model.loadMoreIfNeeded(currentItem: Item(seasonId: 24))
		#expect(pages == [1, 2])
		await model.loadMore()
		#expect(pages == [1, 2, 2])
		#expect(model.items.map(\.seasonId) == Array(1...25))
		#expect(!model.hasMore)
		#expect(page.footerState == .none)
	}

	@Test("An older page cannot replace a new category or leave the next page busy")
	func latePage() async {
		weak var owner: MyBangumiViewModel?
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: {
			_, category, _, page, _ in
			if page == 1 {
				let offset = category == .anime ? 0 : 100
				return .init(list: (1...24).map { Item(seasonId: offset + $0) }, total: 25)
			}
			if category == .anime {
				#expect(owner?.isLoadingMore == true)
				owner?.select(category: .drama, filter: .watched)
				await owner?.loadInitial(force: true)
				return .init(list: [Item(seasonId: 25)], total: 25)
			}
			return .init(list: [Item(seasonId: 125)], total: 25)
		})
		owner = model
		await model.loadInitial()
		await model.loadMore()
		#expect(!model.isLoadingMore)
		#expect(model.items.map(\.seasonId) == Array(101...124))
		await model.loadMore()
		#expect(model.items.map(\.seasonId) == Array(101...125))
	}

	@Test("A refresh failure preserves existing rows and the footer retries page one")
	func refreshRetry() async throws {
		var pages: [Int] = []
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: {
			_, _, _, number, _ in
			pages.append(number)
			if pages.count == 2 { throw Failure.offline }
			return .init(list: (1...24).map { Item(seasonId: $0) }, total: 25)
		})
		let page = MyBangumiPageController(model: model) { _ in }
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		page.view.layoutIfNeeded()
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		await model.loadInitial()
		await model.loadInitial(force: true)
		#expect(model.failedPage == 1)
		#expect(grid.numberOfItems(inSection: 0) == 24)
		grid.layoutIfNeeded()
		grid.setContentOffset(CGPoint(x: 0, y: max(0, grid.contentSize.height - grid.bounds.height)), animated: false)
		grid.layoutIfNeeded()
		let footer = try #require(grid.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter)
			.first as? MineFeedFooterView)
		let stack = try #require(footer.subviews.compactMap { $0 as? UIStackView }.first)
		let retry = try #require(stack.arrangedSubviews.compactMap { $0 as? UIButton }.first)
		retry.sendActions(for: .touchUpInside)
		await page.loadTask?.value
		#expect(pages == [1, 1, 1])
		#expect(model.error == nil)
	}

	@Test("A concurrent unfollow wins over an older page and adjusts its total once")
	func inFlightSync() async {
		let center = BangumiFollowSyncCenter()
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: center, fetch: {
			_, _, _, page, _ in
			if page == 1 { return .init(list: (1...24).map { Item(seasonId: $0) }, total: 25) }
			center.publish(.init(seasonId: 7, isFollowed: false, status: nil, category: .anime, summary: nil))
			return .init(list: [Item(seasonId: 25)], total: 25)
		})
		await model.loadInitial()
		await model.loadMore()
		#expect(model.totalCount == 24)
		#expect(model.items.map(\.seasonId) == (1...25).filter { $0 != 7 })
	}

	@Test("Row actions set or clear episode preference before routing and expose a separate checked menu")
	func rowInteractions() async throws {
		let current = Item(seasonId: 7, title: "A", newEpShow: "Ep 9", progressText: "Ep 3", followStatus: 2,
						   badge: "VIP", lastEpId: 71)
		let other = Item(seasonId: 8, title: "B", lastEpId: 0)
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), fetch: { _, _, _, _, _ in
			.init(list: [current, other], total: 2)
		})
		let jump = BangumiEpisodeJumpRequest()
		var routes: [Route] = []
		var episodes: [Int?] = []
		let page = MyBangumiPageController(model: model, jump: jump) { route in
			routes.append(route)
			episodes.append(jump.peekPreferredEpisodeId(forSeasonId: 7))
		}
		page.loadViewIfNeeded()
		await model.loadInitial()
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		page.view.layoutIfNeeded()
		let cell = try #require(grid.cellForItem(at: .init(item: 0, section: 0)) as? MyBangumiCell)
		#expect(cell.menuButton.showsMenuAsPrimaryAction)
		let menu = try #require(cell.menuButton.menu)
		#expect(menu.children.first is UIDeferredMenuElement)
		let actions = page.menuActions(for: current)
		let group = try #require(actions.first as? UIMenu)
		let statuses = group.children.compactMap { $0 as? UIAction }
		#expect(statuses.map(\.title) == BangumiFollowStatus.allCases.map(\.label))
		#expect(statuses.filter { $0.state == .on }.map(\.title) == [BangumiFollowStatus.watching.label])
		let unfollow = try #require(actions.last as? UIAction)
		#expect(unfollow.attributes.contains(.destructive))
		cell.openButton.sendActions(for: .primaryActionTriggered)
		page.openSeason(other)
		#expect(routes == [.bangumiDetail(7), .bangumiDetail(8)])
		#expect(episodes == [71, nil])
		cell.prepareForReuse()
		#expect(cell.menuButton.menu == nil)
		cell.openButton.sendActions(for: .primaryActionTriggered)
		page.tearDown()
		page.openSeason(current)
		#expect(routes.count == 2)
	}

	@Test("Status and unfollow sync preserve jump metadata and remove titles outside the active filter")
	func followChanges() async {
		let center = BangumiFollowSyncCenter()
		let item = Item(seasonId: 3, title: "A", progressText: "Ep 3", followStatus: 2, badge: "VIP", lastEpId: 37)
		var changes: [BangumiFollowStatus?] = []
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: center, notices: .init(),
									   fetch: { _, _, _, _, _ in .init(list: [item], total: 1) },
									   changeFollow: { id, status in
			#expect(id == 3)
			changes.append(status)
		})
		await model.loadInitial()
		await model.updateStatus(for: item, to: .watched)
		#expect(model.items.first?.followStatus == 3)
		#expect(model.items.first?.lastEpId == 37)
		#expect(model.items.first?.badge == "VIP")
		model.select(category: .anime, filter: .watching)
		await model.loadInitial()
		center.publish(.init(seasonId: 3, isFollowed: false, status: nil, category: .drama, summary: nil))
		#expect(model.items == [item])
		await model.updateStatus(for: item, to: .watched)
		#expect(model.items.isEmpty)
		#expect(model.totalCount == 0)
		center.publish(.init(seasonId: 3, isFollowed: true, status: .watching, category: .anime, summary: item))
		#expect(model.totalCount == 1)
		await model.unfollow(item)
		#expect(changes == [.watched, .watched, nil])
		#expect(model.items.isEmpty)
		#expect(model.totalCount == 0)
	}

	@Test("Account changes reject stale reads, writes and notices")
	func accountScope() async {
		var current = true
		let center = BangumiFollowSyncCenter()
		let notices = AppNoticeCenter()
		let item = Item(seasonId: 1)
		let model = MyBangumiViewModel(mid: 42, isCurrent: { current }, syncCenter: center, notices: notices,
									   fetch: { _, _, _, _, _ in
			current = false
			return .init(list: [item], total: 1)
		}, changeFollow: { _, _ in current = false })
		await model.loadInitial()
		#expect(model.items.isEmpty)
		#expect(!model.isLoading)
		current = true
		let observer = MyBangumiViewModel(mid: 43, isCurrent: { true }, syncCenter: center)
		await model.updateStatus(for: item, to: .watching)
		#expect(observer.items.isEmpty)
		#expect(notices.message == nil)
		#expect(notices.alert == nil)
	}

	@Test("A status edit reconfigures only its own row")
	func statusEditReconfiguresOneRow() async throws {
		let list = (1...3).map { Item(seasonId: $0, title: "T\($0)", followStatus: 2) }
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(), notices: .init(),
									   fetch: { _, _, _, _, _ in .init(list: list, total: 3) },
									   changeFollow: { _, _ in })
		let page = MyBangumiPageController(model: model) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		await model.loadInitial()
		page.view.layoutIfNeeded()
		func menu(_ row: Int) -> UIMenu? {
			(grid.cellForItem(at: IndexPath(row: row, section: 0)) as? MyBangumiCell)?.menuButton.menu
		}
		let before = (0..<3).map(menu)
		#expect(before.allSatisfy { $0 != nil })
		await model.updateStatus(for: list[1], to: .watched)
		#expect(model.items[1].followStatus == 3)
		let after = (0..<3).map(menu)
		#expect(after[0] === before[0] && after[2] === before[2])
		#expect(after[1] !== before[1])
	}
	@Test func postersReflowWithoutLosingProgressOrTheMenu() async throws {
		let titles = ["穿越漫长的夏天", "黎明之前", "归途", "远方来信", "夜航", "山与海"]
		let items = titles.enumerated().map { index, title in
			Item(seasonId: index + 1, title: title, newEpShow: "更新至第 12 集",
				 progressText: index.isMultiple(of: 2) ? "看到第 3 集" : nil, followStatus: 2, badge: index == 0 ? "会员" : nil)
		}
		let model = MyBangumiViewModel(mid: 42, isCurrent: { true }, syncCenter: .init(),
			fetch: { _, _, _, _, _ in .init(list: items, total: items.count) })
		let page = MyBangumiPageController(model: model) { _ in }
		defer { page.tearDown() }
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		await model.loadInitial()
		var lastWidth: CGFloat = 0
		for width: CGFloat in [390, 834] {
			page.view.frame = CGRect(x: 0, y: 0, width: width, height: 758)
			page.view.layoutIfNeeded()
			grid.layoutIfNeeded()
			let first = try #require(grid.cellForItem(at: IndexPath(item: 0, section: 0)) as? MyBangumiCell)
			let second = try #require(grid.cellForItem(at: IndexPath(item: 1, section: 0)) as? MyBangumiCell)
			#expect(first.frame.minY == second.frame.minY && first.frame.maxX < second.frame.minX)
			#expect(first.frame.width > lastWidth)
			lastWidth = first.frame.width
			first.layoutIfNeeded()
			#expect(abs(first.zoomCoverView.bounds.height - first.bounds.width * 4 / 3) < 2)
			#expect(first.openButton.accessibilityLabel?.contains("看到第 3 集") == true)
			#expect(first.menuButton.menu != nil)
			installOfflineSampleCovers(in: grid)
			Attachment.record(UIGraphicsImageRenderer(bounds: page.view.bounds).pngData {
				page.view.layer.render(in: $0.cgContext)
			}, named: "MyBangumi-\(Int(width)).png")
		}
	}

}

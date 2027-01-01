import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native live section container")
struct LiveListPageTests {
	@Test func roomGridReservesActualDivisionWithTrailingNavigation() throws {
		let bounds = CGRect(x: 0, y: 0, width: 951 - 84, height: 670)
		let division = CGRect(x: 455.5, y: 0, width: 40, height: 670)
		for rtl in [false, true] {
			let panes = try #require(LiveFeedCollectionViewController.Panes(bounds: bounds, division: division, rtl: rtl))
			#expect(panes.leading == (rtl ? 349.5 : 433.5))
			#expect(panes.trailing == (rtl ? 433.5 : 349.5))
			#expect(panes.leading + panes.trailing + panes.gap + 32 == bounds.width)
		}
	}

	@Test(arguments: [320, 390, 744, 1024])
	func channelHeaderKeepsAreaBrowserAvailable(width: Int) throws {
		let header = LiveListHeader(frame: .zero)
		let parent = LiveParentArea(id: 1, name: "Games", list: [.init(id: 2, parentId: 1, name: "Strategy")])
		var presentations = 0
		header.onShowAreas = { presentations += 1 }
		header.configure(section: .recommended, areas: [parent], loggedIn: true)
		let primary = try #require(header.arrangedSubviews.first as? UIStackView)
		let all = try #require(primary.arrangedSubviews.last as? UIButton)
		let row = try #require(header.arrangedSubviews.last as? UIStackView)
		#expect(row.isHidden)
		header.configure(section: .area(parentID: 1, areaID: 2, name: "Strategy"), areas: [parent], loggedIn: true)
		let size = header.systemLayoutSizeFitting(CGSize(width: CGFloat(width), height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		header.frame.size = size
		header.layoutIfNeeded()
		#expect(!all.isHidden && all.bounds.width >= 44 && all.bounds.height >= 44)
		#expect(!row.isHidden && row.bounds.height >= 44)
		let menu = try #require(row.arrangedSubviews.first as? UIButton)
		#expect(menu.menu?.children.count == 2)
		all.sendActions(for: .touchUpInside)
		#expect(presentations == 1)
	}

	@Test("Chat observation applies the mode limit and ignores queued updates from an old room")
	func chatObservation() async throws {
		let first = LiveRoomViewModel()
		let second = LiveRoomViewModel()
		first.chatMessages = (0..<230).map { ChatMessage(uname: "A", text: String($0)) }
		let chat = LiveChatTableViewController(mode: .standard(isWide: false))
		chat.bind(first, mode: .standard(isWide: false)) { _ in }
		let table = try #require(chat.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITableView }.first)
		#expect(table.numberOfRows(inSection: 0) == 200)
		chat.bind(first, mode: .immersive) { _ in }
		#expect(table.numberOfRows(inSection: 0) == 80)
		first.chatMessages = []
		second.chatMessages = [ChatMessage(uname: "B", text: "1")]
		chat.bind(second, mode: .immersive) { _ in }
		second.chatMessages.append(ChatMessage(uname: "B", text: "2"))
		for _ in 0..<100 where table.numberOfRows(inSection: 0) != 2 { await Task.yield() }
		#expect(table.numberOfRows(inSection: 0) == 2)
		second.chatMessages = []
		chat.unbind()
		await Task.yield()
		#expect(table.numberOfRows(inSection: 0) == 2)
	}

	private func card(_ room: Int) throws -> LiveListResult.LiveCard {
		try JSONDecoder().decode(LiveListResult.LiveCard.self, from: Data("{\"roomid\":\(room)}".utf8))
	}

	private func area(_ id: Int) -> LiveSection { .area(parentID: id, areaID: 0, name: "Area \(id)") }

	private func current(_ page: LiveListPageController) throws -> LiveFeedCollectionViewController {
		try #require(page.children.compactMap { $0 as? LiveFeedCollectionViewController }.first { !$0.view.isHidden })
	}

	@Test("The three retained lists pin recommendations and evict the least recently visited area")
	func retention() throws {
		let model = LiveListViewModel()
		for section in [.recommended, area(1), area(2), area(3)] {
			let state = model.state(for: section)
			state.hasLoadedPage = true
			state.hasMore = false
			state.cards = [try card(42)]
		}
		var rooms: [Int] = []
		let page = LiveListPageController(model: model, isLoggedIn: { false }) { rooms.append($0) }
		page.applyHostEnvironment(.init())
		let recommended = try current(page)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		page.view.layoutIfNeeded()
		if !UIAccessibility.isReduceTransparencyEnabled {
			let fade = try #require(recommended.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
			#expect(fade.frame.height == ScrollTopFade.maxHeight && fade.opacity == 0)
		}
		#expect(recommended.collectionView.refreshControl != nil)
		page.select(area(1))
		let first = try current(page)
		page.select(area(2))
		let second = try current(page)
		page.select(area(1))
		#expect(try current(page) === first)
		page.select(area(3))
		#expect(second.parent == nil && first.parent === page && recommended.parent === page)
		#expect(page.children.count == 3)
		#expect(!recommended.collectionView.scrollsToTop)
		let path = IndexPath(item: 0, section: 0)
		recommended.didSelectItem(at: path)
		#expect(rooms.isEmpty)
		page.select(.recommended)
		#expect(try current(page) === recommended)
		recommended.didSelectItem(at: path)
		#expect(rooms == [42])
		page.applyHostEnvironment(.init(isTabSelected: false))
		#expect(!recommended.collectionView.scrollsToTop)
		recommended.didSelectItem(at: path)
		#expect(rooms == [42])
		page.tearDown()
		#expect(page.children.isEmpty)
	}

	@Test("Selection renders once immediately and keeps observing the selected feed")
	func selectionObservation() async throws {
		let model = LiveListViewModel()
		let section = area(1)
		let state = model.state(for: section)
		state.hasLoadedPage = true
		state.hasMore = false
		let page = LiveListPageController(model: model, isLoggedIn: { false }) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }

		page.select(section)
		let list = try current(page).collectionView
		let feedback = try #require(list.backgroundView)
		#expect(page.pageTask == nil)
		for _ in 0..<10 { await Task.yield() }
		#expect(list.backgroundView === feedback)

		state.cards = [try card(42)]
		for _ in 0..<100 where list.backgroundView != nil { await Task.yield() }
		#expect(list.backgroundView == nil)
		#expect(list.numberOfItems(inSection: 0) == 1)
	}

	@Test("A late initial load cannot replace a new section; returning to the cancelled section retries")
	func rapidSwitch() async throws {
		var pending: CheckedContinuation<LiveListViewModel.Page, Never>?
		let first = area(1), second = area(2)
		var calls: [LiveSection] = []
		let model = LiveListViewModel(fetchPage: { _, section in
			calls.append(section)
			if calls.count == 1 { return await withCheckedContinuation { pending = $0 } }
			return ([try card(2)], false)
		})
		let page = LiveListPageController(model: model, isLoggedIn: { false }) { _ in }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		page.select(first)
		let old = try #require(page.pageTask)
		for _ in 0..<100 where pending == nil { await Task.yield() }
		let continuation = try #require(pending)
		page.select(second)
		continuation.resume(returning: ([try card(1)], false))
		let stale = await old.value
		_ = await page.pageTask?.value
		#expect(!stale && model.liveCards.map(\.id) == [2])
		#expect(!model.state(for: first).isLoading && !model.state(for: first).hasLoadedPage)
		page.select(first)
		_ = await page.pageTask?.value
		#expect(calls == [first, second, first])
	}

	@Test("Sign-out hides follows; empty sections retain refresh and follow-specific feedback")
	func emptyAndSignOut() throws {
		let model = LiveListViewModel()
		model.state(for: .follows).hasLoadedPage = true
		var loggedIn = false
		let page = LiveListPageController(model: model, isLoggedIn: { loggedIn }) { _ in }
		page.applyHostEnvironment(.init())
		defer { page.tearDown() }
		page.select(.follows)
		#expect(model.section == .recommended)
		let initial = try current(page)
		#expect(initial.collectionView.numberOfItems(inSection: 0) >= 6)
		loggedIn = true
		page.select(.follows)
		let list = try current(page).collectionView
		let view = try #require(list.backgroundView as? UIContentUnavailableView)
		let config: any UIContentConfiguration = view.configuration
		#expect((config as? UIContentUnavailableConfiguration)?.text == String(localized: "No Followed Streamers"))
		#expect(list.refreshControl != nil)
	}

	@Test("A retry action belongs to one failed request, not the next section")
	func failureReceipt() async throws {
		var calls = 0
		let model = LiveListViewModel(fetchPage: { _, _ in
			calls += 1
			if calls == 1 { throw URLError(.notConnectedToInternet) }
			return ([try card(7), try card(7)], true)
		})
		_ = await model.load()
		let page = LiveListPageController(model: model, isLoggedIn: { true }) { _ in }
		page.applyHostEnvironment(.init())
		defer { page.tearDown() }
		let list = try current(page).collectionView
		let view = try #require(list.backgroundView as? UIContentUnavailableView)
		let config: any UIContentConfiguration = view.configuration
		let retry = try #require((config as? UIContentUnavailableConfiguration)?.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		UIButton().sendAction(retry)
		_ = await page.pageTask?.value
		#expect(calls == 2 && model.liveCards.map(\.id) == [7])
		page.select(.follows)
		_ = await page.pageTask?.value
		UIButton().sendAction(retry)
		#expect(page.pageTask == nil && calls == 3)
	}

	@Test("Failed refresh keeps existing rows; successful retry replaces them and resets pagination")
	func refresh() async throws {
		var pages: [Int] = []
		let model = LiveListViewModel(fetchPage: { page, _ in
			pages.append(page)
			if pages.count == 3 { throw URLError(.timedOut) }
			return ([try card(pages.count)], true)
		})
		_ = await model.load()
		_ = await model.load()
		_ = await model.refresh()
		let failure = try #require(model.loadFailure)
		#expect(failure.retriesRefresh && model.canRetry(failure))
		#expect(model.liveCards.map(\.id) == [1, 2])
		_ = await model.refresh()
		#expect(model.liveCards.map(\.id) == [4])
		#expect(!model.canRetry(failure) && model.paginationAdmissionCursor == "page:2")
		#expect(pages == [1, 2, 1, 1])
	}
}

import SwiftData
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native search page")
struct SearchPageTests {
	@Test func reorderingTabsKeepsTheSelectedButtonVisible() async throws {
		let bar = PillBarView<Int>(frame: CGRect(x: 0, y: 0, width: 220, height: 52))
		var entries = (0..<10).map { UIKitPillBar<Int>.Entry(id: $0, title: "Channel " + String($0)) }
		let scroll = try #require(bar.subviews.compactMap { $0 as? UIScrollView }.first)
		bar.layoutIfNeeded()
		bar.configure(entries: entries, selection: 0, style: .sectionTabs) { _ in }
		bar.layoutIfNeeded()
		entries.append(entries.removeFirst())
		bar.configure(entries: entries, selection: 0, style: .sectionTabs) { _ in }
		bar.layoutIfNeeded()
		await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
		#expect(scroll.contentSize.width > bar.bounds.width)
		#expect(abs(scroll.contentOffset.x + scroll.bounds.width - scroll.contentSize.width) < 1)
		scroll.contentOffset.x = 80
		bar.configure(entries: entries, selection: 0, style: .sectionTabs) { _ in }
		bar.layoutIfNeeded()
		#expect(abs(scroll.contentOffset.x - 80) < 1)
	}

	@Test func geometryChangesShareOnePendingRefresh() async throws {
		let results = SearchResultsCollectionViewController()
		results.loadViewIfNeeded()
		defer { results.tearDown() }
		results.traitsDidChange()
		let pending = try #require(results.geometryTask)
		results.contentWidthDidChange(from: 390, to: 460)
		results.traitsDidChange()
		#expect(results.geometryTask == pending && !pending.isCancelled)
		await pending.value
		#expect(results.geometryTask == nil)
		results.traitsDidChange()
		let later = try #require(results.geometryTask)
		#expect(later != pending)
		await later.value
	}

	@Test func typingAnotherQueryResetsScrolledSuggestions() throws {
		let page = SearchSuggestionsTableViewController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 230)
		let table = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
		func render(_ query: String) throws {
			let data = try JSONSerialization.data(withJSONObject: (0..<24).map { ["value": query + String($0)] })
			let rows = try JSONDecoder().decode([SearchSuggestion].self, from: data)
			page.update(suggestions: rows, isVisible: true, bottomSafeAreaInset: 0,
						onSelectSuggestion: { _ in }, onFillSuggestion: { _ in })
			page.view.layoutIfNeeded()
			table.layoutIfNeeded()
		}
		try render("apple")
		table.contentOffset.y = 210
		try render("apple")
		#expect(table.contentOffset.y > 150)
		try render("banana")
		#expect(abs(table.contentOffset.y + table.adjustedContentInset.top) < 1)
	}


	@Test func inlineSearchAndSuggestionsStayOnTheSameSide() {
		let safe = CGRect(x: 14, y: 42, width: 892, height: 570)
		let fold = CGRect(x: 460, y: 0, width: 28, height: 669)
		let flat = SearchPageController.searchColumn(in: safe, division: nil, rtl: false)
		#expect(flat.width == ReadableWidth.feed && flat.midX == safe.midX)
		let left = SearchPageController.searchColumn(in: safe, division: fold, rtl: false)
		let right = SearchPageController.searchColumn(in: safe, division: fold, rtl: true)
		#expect(left.minX == safe.minX && left.maxX == fold.minX)
		#expect(right.minX == fold.maxX && right.maxX == safe.maxX)
	}

	@Test func dividedSearchUsesBothPanesWithoutMirroredMargins() {
		let width: CGFloat = 951 - 84 - 32
		let fold = CGRect(x: 455.5 - 16, y: 0, width: 40, height: 700)
		let margins = HomeFeedMargins(width: width, division: fold)
		for rtl in [false, true] {
			for count in [2, 4] {
				let group = margins.searchGroup(width: width, count: count, height: 44, rtl: rtl)
				let widths = group.subitems.map { $0.layoutSize.widthDimension.dimension }
				#expect(widths.count == count)
				let left = (rtl ? Array(widths.reversed()) : widths).prefix(count / 2).reduce(0, +)
				let gap = count == 4 ? AppSpacing.column : 0
				#expect(left + gap == fold.minX - (margins.spacing - fold.width) / 2)
				#expect(widths.reduce(0, +) + 2 * gap + margins.spacing == width)
			}
		}
	}

	@Test(arguments: [288, 358, 434, 708])
	func historyTargetsFitAndWrap(width: Int) throws {
		let words = ["A", "猫", "一段足够长的搜索词用来检查窄屏自动换行和边距", "Swift", "视频", "B"]
		for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge] {
			let traits = UITraitCollection(preferredContentSizeCategory: size)
			let layout = SearchKeywordFlowView.measureLayout(keywords: words, maxWidth: CGFloat(width), traitCollection: traits)
			#expect(layout.frames.count == words.count)
			for frame in layout.frames {
				#expect(frame.width >= SearchKeywordFlowView.minPillHeight && frame.height >= SearchKeywordFlowView.minPillHeight)
				#expect(frame.minX >= 0 && frame.maxX <= CGFloat(width))
			}
			for (a, b) in zip(layout.frames, layout.frames.dropFirst()) {
				#expect(b.minX - a.maxX >= AppSpacing.s || b.minY - a.maxY >= AppSpacing.s)
			}
			let last = try #require(layout.frames.last)
			#expect(last.maxY == layout.totalHeight)
		}
	}

	@Test func trendingLayoutRespectsDivisionAndLargeText() {
		typealias Idle = SearchIdleCollectionViewController
		#expect(Idle.trendingColumns(width: 740, divided: false, accessibility: false) == 2)
		#expect(Idle.trendingColumns(width: 740, divided: true, accessibility: false) == 2)
		#expect(Idle.trendingColumns(width: 390, divided: false, accessibility: true) == 1)
		#expect(Idle.trendingColumns(width: 300, divided: false, accessibility: false) == 1)
	}

	@Test func narrowSearchControlsLeaveLargeTextAvailableToResults() throws {
		let page = SearchPageController(model: SearchViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
		let bar = try #require(page.view.subviews.compactMap { $0 as? UISearchBar }.first)
		page.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
		page.view.layoutIfNeeded()
		#expect(bar.maximumContentSizeCategory == .accessibilityLarge)
		#expect(page.view.maximumContentSizeCategory == nil)
		page.view.frame = CGRect(x: 0, y: 0, width: 834, height: 1210)
		page.view.layoutIfNeeded()
		#expect(bar.maximumContentSizeCategory == nil)
	}

	@Test func dismissingSuggestionsImmediatelyRemovesStaleText() throws {
		let controller = SearchSuggestionsTableViewController()
		let rows = try JSONDecoder().decode([SearchSuggestion].self, from: Data(#"[{"value":"Swift"}]"#.utf8))
		func render(_ rows: [SearchSuggestion]) {
			controller.update(suggestions: rows, isVisible: !rows.isEmpty, bottomSafeAreaInset: 0,
							  onSelectSuggestion: { _ in }, onFillSuggestion: { _ in })
		}
		render(rows)
		let table = try #require(controller.view.subviews.compactMap { $0 as? UITableView }.first)
		#expect(table.numberOfRows(inSection: 0) == 1)
		render([])
		#expect(table.numberOfRows(inSection: 0) == 0)
		#expect(!table.scrollsToTop)
	}

	@Test func changingNavigationPlacementKeepsOneFieldAndDraft() throws {
		let page = SearchPageController(model: SearchViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 760)
		page.additionalSafeAreaInsets = .init(top: 50, left: 12, bottom: 0, right: 34)
		let field = try #require(page.view.subviews.compactMap { $0 as? UISearchBar }.first)
		field.text = "draft"
		let idle = try #require(page.children.compactMap { $0 as? SearchIdleCollectionViewController }.first)
		let results = try #require(page.children.compactMap { $0 as? SearchResultsCollectionViewController }.first)
		for inBar in [true, true, false] {
			page.placeSearchInNavigationBar(inBar)
			page.view.layoutIfNeeded()
			#expect((page.navigationItem.titleView === field) == inBar)
			#expect(field.text == "draft")
			let frame = idle.view.convert(idle.view.bounds, to: page.view)
			let safe = page.view.safeAreaLayoutGuide.layoutFrame
			// Coordinate conversion at 3x can differ by a few floating point ULPs.
			let expectedTop = inBar ? safe.minY : field.frame.maxY
			#expect(abs(frame.minY - expectedTop) < 0.001)
			#expect(frame.minX == safe.minX && frame.maxX == safe.maxX)
			let idleFade = idle.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first
			let resultsFade = results.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first
			if !UIAccessibility.isReduceTransparencyEnabled {
				#expect((idleFade != nil) == !inBar)
				#expect(resultsFade != nil)
				if let idleFade { #expect(idleFade.frame.height == ScrollTopFade.maxHeight) }
			}
		}
	}

	@Test("Repeated host updates preserve pending search input")
	func repeatedHostUpdatesPreserveInput() throws {
		let model = SearchViewModel(initialType: .article)
		let page = SearchPageController(model: model, coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.applyHostEnvironment(.init())
		let bar = try #require(page.view.subviews.compactMap { $0 as? UISearchBar }.first)
		bar.text = "pending"
		page.applyHostEnvironment(.init())
		#expect(bar.text == "pending")
		page.applyHostEnvironment(.init(scrollToTopTick: 1))
		#expect(bar.text == "pending")
	}

	@Test("History updates keep the search field and controllers mounted; teardown detaches the delegate")
	func historyAndInput() throws {
		let model = SearchViewModel(initialType: .article)
		let store = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let context = store.mainContext
		let page = SearchPageController(model: model, coordinator: AppCoordinator(), initialKeyword: "initial",
										modelContext: context)
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 20))
		let bar = try #require(page.view.subviews.compactMap { $0 as? UISearchBar }.first)
		let idle = try #require(page.children.compactMap { $0 as? SearchIdleCollectionViewController }.first)
		let list = try #require(idle.view.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(bar.text == "initial")
		#expect(model.selectedType == .article)
		context.insert(SearchHistoryItem(keyword: "first"))
		try context.save()
		#expect(page.history == ["first"])
		#expect(list.numberOfItems(inSection: 0) == 1)
		page.searchBar(bar, textDidChange: "draft")
		page.clearHistory()
		#expect(list.numberOfItems(inSection: 0) == 0)
		#expect(model.keyword == "draft")
		#expect(page.children.count == 2)
		#expect(bar.delegate === page)
		page.tearDown()
		#expect(bar.delegate == nil)
		#expect(page.children.isEmpty)
		context.insert(SearchHistoryItem(keyword: "later"))
		try context.save()
		#expect(page.history.isEmpty)
		page.searchBar(bar, textDidChange: "ignored")
		#expect(model.keyword == "draft")
	}

	@Test("Pages load newest twenty and share a clear that also removes hidden and pending rows")
	func historyInitialLoadAndClearAll() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let context = store.mainContext
		for index in 0..<25 {
			context.insert(SearchHistoryItem(keyword: String(index), searchedAt: Date(timeIntervalSince1970: Double(index))))
		}
		try context.save()
		let coordinator = AppCoordinator()
		let root = SearchPageController(model: SearchViewModel(), coordinator: coordinator, modelContext: context)
		let pushed = SearchPageController(model: SearchViewModel(), coordinator: coordinator, modelContext: context)
		root.loadViewIfNeeded()
		pushed.loadViewIfNeeded()
		defer {
			root.tearDown()
			pushed.tearDown()
		}
		#expect(root.history == (5...24).reversed().map { String($0) })
		context.insert(SearchHistoryItem(keyword: "pending"))
		pushed.clearHistory()
		#expect(root.history.isEmpty)
		#expect(pushed.history.isEmpty)
		try context.save()
		let remaining = try context.fetchCount(FetchDescriptor<SearchHistoryItem>())
		#expect(remaining == 0)
	}

	@Test("Cancel restores the submitted query; clear invalidates its generation and resets filters")
	func cancelAndClear() throws {
		let model = SearchViewModel(initialType: .user)
		model.keyword = "submitted"
		_ = model.prepareSearch(modelContext: nil)
		_ = model.prepareTypeChange(to: .video)
		_ = model.prepareFilterChange(duration: .under10)
		let generation = model.resultGeneration
		let page = SearchPageController(model: model, coordinator: AppCoordinator())
		page.loadViewIfNeeded()
		let bar = try #require(page.view.subviews.compactMap { $0 as? UISearchBar }.first)
		page.searchBar(bar, textDidChange: "new draft")
		page.searchBarCancelButtonClicked(bar)
		#expect(model.keyword == "submitted")
		#expect(model.isCurrentResult(generation: generation))
		#expect(model.duration == .under10)
		let clear = try #require(bar.searchTextField.rightView as? UIButton)
		clear.sendActions(for: .touchUpInside)
		#expect(!model.isCurrentResult(generation: generation))
		#expect(model.prepareLoadMore(generation: generation) == nil)
		#expect(model.keyword.isEmpty && !model.hasSearched && !model.hasActiveVideoFilters)
		#expect(model.selectedType == .user)
		page.tearDown()
	}

	@Test(arguments: [288, 390])
	func filterOptionsReflowWithTextSize(width: Int) throws {
		let page = SearchVideoFilterController(draft: .init()) { _ in }
		page.view.frame = CGRect(x: 0, y: 0, width: width, height: 640)
		let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
		let stack = try #require(scroll.subviews.compactMap { $0 as? UIStackView }.first)
		for category in [UIContentSizeCategory.large, .accessibilityExtraExtraLarge] {
			page.traitOverrides.preferredContentSizeCategory = category
			page.view.updateTraitsIfNeeded()
			page.view.layoutIfNeeded()
			for group in stack.arrangedSubviews where !(group is UILabel) {
				let frames = group.subviews.compactMap { ($0 as? UIButton)?.frame }
				#expect(!frames.isEmpty)
				for frame in frames {
					#expect(frame.width >= 44 && frame.height >= 44)
					#expect(frame.minX >= 0 && frame.maxX <= group.bounds.width)
				}
				for (a, b) in zip(frames, frames.dropFirst()) {
					#expect(b.minY - a.maxY >= 8 || b.minX - a.maxX >= 8 || a.minX - b.maxX >= 8)
				}
			}
		}
	}

	@Test func failedSearchRetainsQueryAndRetriesOnlyTheFailedPage() async throws {
		let model = SearchViewModel(initialType: .user)
		model.keyword = "Ada"
		let initial = try #require(model.prepareSearch(modelContext: nil))
		await model.perform(initial) { _, _ in throw URLError(.notConnectedToInternet) }
		let failure = try #require(model.loadFailure)
		#expect(!model.isSearching && !model.hasResults && failure.firstPage)
		model.keyword = "unsent"
		let retry = try #require(model.prepareRetry(failure))
		#expect(model.prepareRetry(failure) == nil)
		await model.perform(retry) { query, page in
			#expect(query.term == "Ada" && query.type == .user && page == 1)
			return .typed(try JSONDecoder().decode(SearchResult.self, from: Data(
				#"{"result":[{"mid":3,"uname":"Ada"}]}"#.utf8
			)))
		}
		#expect(model.loadFailure == nil && model.results.count == 1)
		let next = try #require(model.prepareLoadMore(generation: model.resultGeneration))
		await model.perform(next) { _, _ in throw URLError(.timedOut) }
		let tailFailure = try #require(model.loadFailure)
		#expect(!tailFailure.firstPage && model.results.count == 1)
		#expect(model.prepareLoadMore(generation: model.resultGeneration) == nil)
		let tailRetry = try #require(model.prepareRetry(tailFailure))
		await model.perform(tailRetry) { query, page in
			#expect(query.term == "Ada" && query.type == .user && page == 2)
			return .typed(try JSONDecoder().decode(SearchResult.self, from: Data(
				#"{"result":[{"mid":3,"uname":"Ada"},{"mid":5,"uname":"Ada 2"}]}"#.utf8
			)))
		}
		#expect(model.results.compactMap(\.item.mid) == [3, 5])
		#expect(model.loadFailure == nil && !model.isSearching)
		#expect(model.prepareRetry(tailFailure) == nil)
	}

	@Test func lateFailuresAndCancelledSearchesDoNotOfferRetry() async throws {
		let model = SearchViewModel()
		model.keyword = "old"
		let initial = try #require(model.prepareSearch(modelContext: nil))
		await model.perform(initial) { _, _ in
			model.clearSearch()
			throw URLError(.timedOut)
		}
		#expect(!model.hasSearched && model.loadFailure == nil)
		model.keyword = "new"
		let next = try #require(model.prepareSearch(modelContext: nil))
		await model.perform(next) { _, _ in throw CancellationError() }
		#expect(!model.isSearching && model.loadFailure == nil)
	}

	@Test("Filter edits remain local until Done, and Reset preserves the video order")
	func filterSheet() throws {
		let model = SearchViewModel()
		model.keyword = "test"
		_ = model.prepareSearch(modelContext: nil)
		_ = model.prepareFilterChange(videoOrder: .pubdate)
		let initialGeneration = model.resultGeneration
		var submissions = 0
		let page = SearchVideoFilterController(draft: .init(model)) { draft in
			submissions += 1
			_ = draft.apply(to: model)
		}
		page.loadViewIfNeeded()
		page.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
		page.view.layoutIfNeeded()
		let scroll = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first)
		let stack = try #require(scroll.subviews.compactMap { $0 as? UIStackView }.first)
		let groups = stack.arrangedSubviews.filter { !($0 is UILabel) }
		#expect(groups.count == 3)
		for group in groups {
			let buttons = group.subviews.compactMap { $0 as? UIButton }
			let button = try #require(buttons.dropFirst().first)
			button.sendActions(for: .touchUpInside)
		}
		#expect(page.draft.count == 3)
		#expect(submissions == 0 && !model.hasActiveVideoFilters)
		#expect(model.resultGeneration == initialGeneration)
		let done = try #require(page.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(done)
		#expect(submissions == 1 && model.hasActiveVideoFilters)
		#expect(!model.isCurrentResult(generation: initialGeneration))
		let reset = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(reset)
		#expect(submissions == 2 && !model.hasActiveVideoFilters)
		#expect(model.videoOrder == .pubdate)
	}

	@Test("Every tab exposes only its own sort options and video filters")
	func tabFilters() throws {
		let model = SearchViewModel()
		let bar = SearchFilterBar()
		let buttons = bar.arrangedSubviews.compactMap { $0 as? UIButton }
		let order = try #require(buttons.first)
		let filter = try #require(buttons.last)
		for type in SearchType.allCases {
			_ = model.prepareTypeChange(to: type)
			bar.configure(model)
			let count: Int = switch type {
			case .all, .video: SearchVideoOrder.allCases.count
			case .article: SearchArticleOrder.allCases.count
			case .user: SearchUserOrder.allCases.count
			default: 0
			}
			#expect(bar.isHidden == (count == 0))
			#expect((order.menu?.children.count ?? 0) == count)
			#expect(filter.isHidden == (type != .video && type != .all))
		}
	}

	@Test("An off-window page follows sibling saves and clears until teardown")
	func historyAcrossContexts() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let page = SearchPageController(model: SearchViewModel(), coordinator: AppCoordinator(), modelContext: store.mainContext)
		page.loadViewIfNeeded()
		let writer = ModelContext(store)
		let model = SearchViewModel()
		model.keyword = " swift "
		_ = model.prepareSearch(modelContext: writer)
		try writer.save()
		#expect(page.history == ["swift"])

		for item in try writer.fetch(FetchDescriptor<SearchHistoryItem>()) {
			writer.delete(item)
		}
		try writer.save()
		#expect(page.history.isEmpty)
		page.tearDown()
		writer.insert(SearchHistoryItem(keyword: "later"))
		try writer.save()
		#expect(page.history.isEmpty)
	}

	@Test("A different container's save does not refetch pending history")
	func historyIgnoresOtherContainers() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let other = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let page = SearchPageController(model: SearchViewModel(), coordinator: AppCoordinator(), modelContext: store.mainContext)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		store.mainContext.insert(SearchHistoryItem(keyword: "pending"))
		other.mainContext.insert(SearchHistoryItem(keyword: "unrelated"))
		try other.mainContext.save()
		#expect(page.history.isEmpty)
		try store.mainContext.save()
		#expect(page.history == ["pending"])
	}

	@Test("SwiftData search history keeps one entry per normalized term")
	func historyStorage() throws {
		let store = try ModelContainer(for: SearchHistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
		let model = SearchViewModel()
		for text in [" swift  ", "video", "swift"] {
			model.keyword = text
			_ = model.prepareSearch(modelContext: store.mainContext)
		}
		let query = FetchDescriptor<SearchHistoryItem>(sortBy: [SortDescriptor(\.searchedAt, order: .reverse)])
		let keywords = try store.mainContext.fetch(query).map(\.keyword)
		#expect(keywords == ["swift", "video"])
	}

	@Test("A later page with the first video-carrying user card keeps the rows already laid out; a new query re-decides")
	func userSectionLayoutIsFixedPerQuery() throws {
		func user(_ index: Int, videos: Bool = false) -> SearchResultItemData {
			let video = SearchRepresentativeVideoData(
				id: "v\(index)", title: "Video", sources: .absent, durationSeconds: 60, playCount: 1, routeTarget: nil
			)
			return .init(id: "u\(index)", kind: .user(.init(
				mid: index, uname: "User \(index)", avatarURL: "", officialVerifyType: nil, officialVerifyDesc: nil,
				fans: 1, videos: 1, usign: "", isLive: false, representativeVideos: videos ? [video] : []
			)))
		}
		let actions = SearchResultsActions(
			isCurrentResult: { _ in true }, onLoadMore: { _ in }, onSelectVideo: { _ in }, onSelectLiveRoom: { _ in },
			onSelectUser: { _ in }, onSelectBangumi: { _ in }, onSelectArticle: { _ in }, onSwitchToType: { _ in }
		)
		let series = UUID()
		func config(_ items: [SearchResultItemData], generation: UInt64, loading: Bool = false,
					failure: SearchViewModel.LoadFailure? = nil) -> SearchResultsConfiguration {
			.init(searchType: .user, generation: generation, buckets: [], items: items, snapshotRevision: UInt64(items.count),
				  isSearching: loading, coverPresentation: CoverPresentationStore.shared.presentation, actions: actions,
				  failure: failure, resultSeries: series)
		}
		let results = SearchResultsCollectionViewController()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		window.rootViewController = results
		window.isHidden = false
		defer { results.tearDown(); window.isHidden = true }
		let firstPage = (0..<20).map { user($0) }
		results.update(config(firstPage, generation: 1))
		window.layoutIfNeeded()
		let collection = results.collectionView
		collection.layoutIfNeeded()
		let paths = collection.indexPathsForVisibleItems.sorted()
		#expect(!paths.isEmpty)
		let frames = paths.map { collection.layoutAttributesForItem(at: $0)?.frame }
		#expect(!results.sectionHasRepresentativeVideos(for: .user))

		results.update(config(firstPage, generation: 1, loading: true))
		#expect(results.dataSource?.snapshot().itemIdentifiers.last == .loadingFooter)
		let failure = SearchViewModel.LoadFailure(message: "offline", firstPage: false)
		results.update(config(firstPage, generation: 1, failure: failure))
		#expect(results.dataSource?.snapshot().itemIdentifiers.last == .retryFooter(failure.id))
		results.update(config(firstPage, generation: 1, loading: true))
		results.update(config(firstPage + (20..<40).map { user($0, videos: $0 == 25) }, generation: 1))
		window.layoutIfNeeded()
		collection.layoutIfNeeded()
		#expect(!results.sectionHasRepresentativeVideos(for: .user))
		#expect(paths.map { collection.layoutAttributesForItem(at: $0)?.frame } == frames)
		#expect(results.dataSource?.snapshot().numberOfItems == 40 && results.currentSections == [.results])

		results.update(config([user(0, videos: true), user(1)], generation: 2))
		#expect(results.sectionHasRepresentativeVideos(for: .user))
	}
}

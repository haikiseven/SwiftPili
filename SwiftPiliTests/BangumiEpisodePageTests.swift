import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Bangumi episode selector and drawer")
struct BangumiEpisodePageTests {
	private typealias State = BangumiEpisodePageState

	private func episode(_ id: Int, title: String? = nil, subtitle: String? = nil,
						 cover: String? = nil, badge: String? = nil) -> PGCSeasonInfo.Episode {
		.init(id: id, aid: id * 10, cid: id * 100, bvid: nil, title: title ?? String(id),
			  longTitle: subtitle, cover: cover, badge: badge, skip: nil)
	}

	private var main: [PGCSeasonInfo.Episode] {
		[episode(1, subtitle: "  Pilot  ", cover: "//test.invalid/image", badge: " VIP ")]
			+ (2...8).map { episode($0) }
	}

	private var extras: [BangumiViewModel.ExtraSection] {
		[.init(id: "empty", title: "Empty", episodes: []),
		 .init(id: "bonus", title: "Bonus", episodes: [episode(10), episode(11, title: "SP", badge: " HD ")])]
	}

	@Test func selectorUsesSectionRelativeProgressAndSkipsEmptyGroups() throws {
		let state = try #require(State(mainEpisodes: main, extraSections: extras, selectedEpisodeId: 11))
		#expect(state.sections.map(\.id) == ["main", "extra-bonus"])
		#expect(state.section.id == "extra-bonus")
		#expect(state.selector.sectionTitle == "Bonus")
		#expect(state.selector.progressBadge == "2/2")
		#expect(state.selector.durationText == "HD")
		#expect(state.selector.currentItemTitle == "SP")
		#expect(state.snapshot(mode: .list, regular: false).activeID == "11")
		let fallback = try #require(State(mainEpisodes: [], extraSections: extras, selectedEpisodeId: 999))
		#expect(fallback.selector.progressBadge == "1/2")
		let snapshot = fallback.snapshot(mode: .grid, regular: false)
		#expect(snapshot.activeID == nil)
		#expect(snapshot.rows.allSatisfy { !$0.item.isCurrent })
		#expect(State(mainEpisodes: [], extraSections: [], selectedEpisodeId: nil) == nil)
	}

	@Test func searchPreservesCoverLayoutOriginalEpisodeAndScrollContext() throws {
		var state = try #require(State(mainEpisodes: main, extraSections: [], selectedEpisodeId: 7))
		#expect(state.canSearch)
		let all = state.snapshot(mode: .grid, regular: false)
		state.search(" pILot ")
		let pilot = state.snapshot(mode: .grid, regular: false)
		#expect(pilot.rows.map(\.item.isCurrent) == [false])
		#expect(pilot.rows.first?.item.kind == .seasonEpisode(badge: "第1话", title: "Pilot", metaText: "VIP",
															 coverURL: "https://test.invalid/image", durationText: nil))
		state.search(" 第7话 ")
		let filtered = state.snapshot(mode: .grid, regular: true)
		#expect(filtered.columns == 3)
		#expect(state.snapshot(mode: .grid, regular: false).columns == 2)
		#expect(filtered.rows.count == 1)
		let row = try #require(filtered.rows.first)
		#expect(row.episode.cid == 700)
		#expect(row.item.id == filtered.activeID)
		#expect(row.item.isCurrent)
		#expect(row.item.kind == .seasonEpisode(badge: "第7话", title: "第7话", metaText: "第7话",
											   coverURL: nil, durationText: nil))
		#expect(filtered.contextKey != all.contextKey)
		#expect(filtered.contextKey == pilot.contextKey)
		#expect(filtered.contextKey != state.snapshot(mode: .list, regular: true).contextKey)
		state.search("")
		#expect(state.snapshot(mode: .grid, regular: false).contextKey == all.contextKey)
	}

	@Test func textOnlyRowsAdaptToSubtitlesAndClearHiddenSearch() throws {
		let episodes = [episode(1, subtitle: "Intro", cover: " ", badge: " Free ")] + Array(main.dropFirst())
		var state = try #require(State(mainEpisodes: episodes, extraSections: extras, selectedEpisodeId: 1))
		let initial = state.snapshot(mode: .grid, regular: false)
		#expect(initial.columns == 2)
		#expect(initial.rows.first?.item.kind == .part(badge: "第1话", title: "第1话 Intro", subtitle: "Intro",
													 showsGridSubtitle: true, durationText: "Free"))
		state.search("missing")
		state.selectSection("unknown")
		#expect(state.snapshot(mode: .grid, regular: false).rows.isEmpty)
		state.selectSection("extra-bonus")
		#expect(!state.canSearch)
		#expect(state.query.isEmpty)
		state.search("missing")
		let bonus = state.snapshot(mode: .grid, regular: false)
		#expect(bonus.rows.map(\.item.id) == ["10", "11"])
		#expect(bonus.activeID == nil)
		#expect(bonus.contextKey != initial.contextKey)
		#expect(bonus.columns == 4)
		#expect(state.snapshot(mode: .grid, regular: true).columns == 5)
	}

	@Test func nativeSearchAndModeRefreshDispatchFilteredEpisodeOnlyOnce() throws {
		let state = try #require(State(mainEpisodes: main, extraSections: extras, selectedEpisodeId: 11))
		let page = BangumiEpisodePageController()
		var modes: [VideoEpisodeDrawerDisplayMode] = []
		var choices: [Int] = []
		page.update(state: state, mode: .list, canDownload: true, onMode: { modes.append($0) },
					onFinish: { _ in Issue.record("Stale callback") })
		page.loadViewIfNeeded()
		#expect(page.navigationItem.searchController == nil)
		page.selectSection("main")
		let child = try #require(page.children.first as? VideoEpisodeCollectionViewController)
		let grid = try #require(child.view.subviews.compactMap { $0 as? UICollectionView }.first)
		let empty = try #require(page.view.subviews.compactMap { $0 as? UIContentUnavailableView }.first)
		let search = try #require(page.navigationItem.searchController)
		search.searchBar.text = "missing"
		page.updateSearchResults(for: search)
		#expect(!empty.isHidden)
		search.searchBar.text = "6"
		page.updateSearchResults(for: search)
		page.toggleMode()
		#expect(modes == [.grid])
		page.update(state: state, mode: .grid, canDownload: true, onMode: { _ in }) { result in
			guard case .select(let episode) = result else { Issue.record("Expected selection"); return }
			choices.append(episode.id)
		}
		#expect(empty.isHidden)
		#expect(grid.numberOfItems(inSection: 0) == 1)
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
		page.requestDownload()
		#expect(choices == [6])
	}

	@Test func currentEpisodeClosesWithoutReplayAndShortSectionRemovesSearch() throws {
		let state = try #require(State(mainEpisodes: main, extraSections: extras, selectedEpisodeId: 11))
		let page = BangumiEpisodePageController()
		page.loadViewIfNeeded()
		var closes = 0
		page.update(state: state, mode: .list, canDownload: false, onMode: { _ in }) { result in
			guard case .close = result else { Issue.record("Unexpected action"); return }
			closes += 1
		}
		#expect(page.navigationItem.rightBarButtonItems?.count == 1)
		page.requestDownload()
		page.selectSection("main")
		let search = try #require(page.navigationItem.searchController)
		search.searchBar.text = "missing"
		page.updateSearchResults(for: search)
		page.selectSection("extra-bonus")
		#expect(page.title == "Bonus")
		#expect(page.navigationItem.searchController == nil)
		let child = try #require(page.children.first as? VideoEpisodeCollectionViewController)
		let grid = try #require(child.view.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(grid.numberOfItems(inSection: 0) == 2)
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 1, section: 0))
		#expect(closes == 1)
	}

	@Test func downloadFinishesOnceAndDisablesFurtherActions() throws {
		let state = try #require(State(mainEpisodes: main, extraSections: [], selectedEpisodeId: nil))
		let page = BangumiEpisodePageController()
		var requests = 0
		page.update(state: state, mode: .list, canDownload: true, onMode: { _ in Issue.record("Late mode change") }) { result in
			guard case .download = result else { Issue.record("Expected download"); return }
			requests += 1
		}
		page.loadViewIfNeeded()
		#expect(page.navigationItem.rightBarButtonItems?.last?.accessibilityIdentifier == "bangumi.episodes.batchDownload")
		page.requestDownload()
		page.requestDownload()
		page.toggleMode()
		#expect(requests == 1)
		#expect(page.navigationItem.searchController?.searchResultsUpdater == nil)
	}

	@Test func nativeSelectorMeasuresAndRebindsIndependentActions() throws {
		let state = try #require(State(mainEpisodes: main, extraSections: [], selectedEpisodeId: 2))
		let row = BangumiEpisodePageRow()
		var taps: [String] = []
		row.configure(model: state.selector, onBatchDownload: { taps.append("download") }, onOpen: { taps.append("open") })
		row.frame.size = row.sizeThatFits(CGSize(width: 320, height: 0))
		row.layoutIfNeeded()
		let stack = try #require(row.subviews.compactMap { $0 as? UIStackView }.first)
		let button = try #require(stack.arrangedSubviews.compactMap { $0 as? UIButton }.first)
		let bar = try #require(stack.arrangedSubviews.first as? UIKitVideoDockedEpisodeBar)
		let open = try #require(bar.subviews.compactMap { $0 as? UIButton }.first)
		#expect(button.accessibilityIdentifier == "bangumi.batchDownload")
		#expect(button.bounds.height >= 44)
		#expect(bar.bounds.width > button.bounds.width)
		button.sendActions(for: .touchUpInside)
		open.sendActions(for: .touchUpInside)
		row.configure(model: state.selector, onBatchDownload: nil, onOpen: { taps.append("updated") })
		#expect(button.isHidden)
		button.sendActions(for: .touchUpInside)
		open.sendActions(for: .touchUpInside)
		row.reset()
		open.sendActions(for: .touchUpInside)
		#expect(taps == ["download", "open", "updated"])
	}
}

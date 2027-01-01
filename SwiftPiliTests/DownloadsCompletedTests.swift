import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Downloads completed library")
struct DownloadsCompletedTests {
	private let presentation = CoverPresentation(aspect: .sixteenByNine, display: .fill)

	private func video(_ id: Int, bvid: String = "BV1", owner: Int = 7, season: Int? = nil, bytes: Int64? = nil) -> DownloadedVideo {
		DownloadedVideo(aid: 1, bvid: bvid, cid: id, title: "Course - P\(id)", coverURL: "",
						ownerName: "UP \(owner)", durationSeconds: 100, qualityCode: 80, qualityLabel: "1080P",
						codecs: "", folderName: "test-\(id)", hasSeparateAudio: false, fileSizeBytes: bytes ?? Int64(id * 100),
						addedAt: Date(timeIntervalSince1970: Double(id)), ownerMid: owner, isBangumi: season != nil,
						seasonId: season, seasonTitle: season == nil ? nil : "Show", partIndex: id, partTitle: "Lesson \(id)")
	}

	private func list(_ items: [DownloadedVideo], mode: DownloadBrowseMode = .all, query: String = "",
					  broken: Set<String> = [], selection: DownloadBatchSelectionState? = nil,
					  exporting: Bool = false, expanded: Set<String> = [], active: Bool = false,
					  hasExports: Bool = false) -> DownloadsCompletedList {
		let completed = DownloadsView.filterAndSort(items, query: query, sort: .recentlyAdded)
		return DownloadsCompletedList(completed: completed, mode: mode, sort: .recentlyAdded, broken: broken,
									  selection: selection, exporting: exporting, uploaders: expanded, series: expanded,
									  searching: !query.isEmpty, hasActive: active, hasExports: hasExports)
	}

	@Test func uploaderSelectionExcludesArchiveAndPreservesQueueOrder() throws {
		let a = video(1), b = video(2), episode = video(3, bvid: "ep3", season: 20)
		let items = [a, b, episode]
		let collapsed = list(items, mode: .byUploader, broken: [b.id])
		#expect(collapsed.selectableIDs == [b.id, a.id])
		#expect(collapsed.rows.count == 2)
		#expect(collapsed.rows.first?.canPlayQueue == true)
		#expect(collapsed.rows.last?.kind == .archive)
		#expect(collapsed.playable.map(\.id) == [episode.id, a.id])
		var selection = DownloadBatchSelectionState()
		selection.toggle(a.id)
		let partial = list(items, mode: .byUploader, selection: selection, expanded: ["mid:7"])
		#expect(partial.rows.map(\.selection) == [false, false, true, nil])
		let header = try #require(partial.rows.first)
		guard case .group(let key, let members) = header.kind else {
			Issue.record("Expected uploader header")
			return
		}
		#expect(partial.groups[key]?.map(\.id) == [b.id, a.id])
		#expect(partial.queueTitles[key] == "UP 7")
		selection.toggleGroup(members.map(\.id))
		#expect(selection.orderedIDs == [a.id, b.id])
		#expect(selection.playableSelectedVideos(from: items, brokenIDs: [b.id]).map(\.id) == [a.id])
		let selected = list(items, mode: .byUploader, selection: selection)
		#expect(selected.rows.first?.selection == true)
		#expect(selected.rows.first?.canPlayQueue == false)
		selection.toggleGroup(members.map(\.id))
		#expect(selection.isEmpty)
	}

	@Test func seriesKeepsEpisodeOrderAndGroupsDoNotShareGridLinesWithChildren() throws {
		let a = video(1), b = video(2), single = video(3, bvid: "BV2"), episode = video(4, bvid: "ep4", season: 20)
		b.resumePositionSeconds = 25
		let items = [b, single, a, episode]
		let collapsed = list(items, mode: .series)
		#expect(collapsed.selectableIDs == [episode.id, a.id, b.id])
		#expect(DownloadsCompletedList.lines(collapsed.rows, columns: 2).map(\.count) == [2])
		let expanded = list(items, mode: .series, broken: [a.id, b.id], expanded: ["bvid:BV1"])
		#expect(expanded.rows.suffix(2).map(\.title) == ["P1 Lesson 1", "P2 Lesson 2"])
		#expect(expanded.rows.last?.progress == 0.25)
		#expect(expanded.rows.last?.endsGroup == true)
		let group = try #require(expanded.rows.first(where: { $0.expanded }))
		#expect(group.missing == 2)
		#expect(!group.canPlayQueue)
		#expect(DownloadsCompletedList.lines(expanded.rows, columns: 2).map(\.count) == [1, 1, 1, 1])
		let filtered = list(items, mode: .series, query: "Lesson 1")
		#expect(filtered.empty == .series)
		#expect(filtered.selectableIDs.isEmpty)
		#expect(filtered.playable.map(\.id) == [a.id])
	}

	@Test func emptyStatesRespectActiveTasksExportsAndArchive() {
		#expect(list([]).empty == .downloads)
		#expect(list([], active: true).empty == nil)
		#expect(list([], hasExports: true).empty == nil)
		#expect(list([], query: "other", hasExports: true).empty == .matches)
		let archive = list([video(3, bvid: "ep3", season: 20)], mode: .byUploader)
		#expect(archive.empty == .uploaders)
		#expect(archive.rows.map(\.kind) == [.archive])
		#expect(archive.selectableIDs.isEmpty)
	}

	@Test func deletionRevalidatesIdentityLockAndMissingState() {
		let a = video(1), b = video(2), c = video(3), d = video(4), unconfirmed = video(5)
		let request = DownloadsDeletion(scope: .missing, files: [a, b, c, d].map(\.fileSnapshot), title: "", action: "")
		let replaced = video(2)
		replaced.addedAt = Date(timeIntervalSince1970: 123)
		let current = [a, replaced, c, d, unconfirmed]
		let broken: Set<String> = [a.id, b.id, c.id, unconfirmed.id]
		let targets = request.targets(in: current, broken: broken, locked: { $0 == c.id })
		#expect(targets.map(\.id) == [a.id])
		let selected = DownloadsDeletion(scope: .selected, files: request.files, title: "", action: "")
		#expect(selected.targets(in: current, broken: broken, locked: { $0 == c.id }).map(\.id) == [a.id, d.id])
	}

	@Test func filteredGroupDeletionCannotIncludeHiddenSiblings() throws {
		let a = video(1), b = video(2)
		let filtered = list([a, b], mode: .byUploader, query: "Lesson 2")
		let header = try #require(filtered.rows.first)
		guard case .group(let key, let members) = header.kind else {
			Issue.record("Expected filtered uploader")
			return
		}
		let request = DownloadsDeletion(scope: .group(key), files: members, title: "", action: "")
		#expect(request.targets(in: [a, b], broken: [], locked: { _ in false }).map(\.id) == [b.id])
	}

	@Test func reuseBetweenGroupAndVideoRestoresLayout() throws {
		let a = video(1), b = video(2)
		let single = try #require(list([a]).rows.first)
		let group = try #require(list([a, b], mode: .byUploader).rows.first)
		let card = DownloadsCompletedCard()
		func render(_ row: DownloadsCompletedRow) -> CGFloat {
			card.configure(row, presentation: presentation, accent: .systemPink)
			let size = card.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
			card.frame = CGRect(origin: .zero, size: size)
			card.layoutIfNeeded()
			return size.height
		}
		let normal = render(single)
		let grouped = render(group)
		#expect(normal > 0 && grouped > 0)
		let disclosure = card.disclosure
		#expect(render(single) == normal)
		#expect(card.hitTest(CGPoint(x: 18, y: normal / 2), with: nil) === card.primary)
		card.detach()
		#expect(render(group) == grouped)
		#expect(card.disclosure === disclosure && !disclosure.isHidden)
	}

	@Test func cardReuseRemovesMenusAndRebindsActions() throws {
		let a = video(1), b = video(2)
		let card = DownloadsCompletedCard()
		var events: [DownloadsRowAction] = []
		card.onAction = { _, action in events.append(action) }
		for state in [list([a]), list([a], exporting: true), list([a], broken: [a.id])] {
			let row = try #require(state.rows.first)
			card.configure(row, presentation: presentation, accent: .systemPink)
			let actions = try #require(card.more.menu?.children as? [UIAction])
			#expect(actions.count == 4)
			#expect(actions[1].attributes.contains(.disabled) == !row.canExport)
			#expect(actions.last?.attributes.contains(.destructive) == true)
		}
		card.primary.sendActions(for: .touchUpInside)
		let group = try #require(list([a, b], mode: .byUploader).rows.first)
		card.configure(group, presentation: presentation, accent: .systemPink)
		let menu = try #require(card.more.menu)
		#expect(menu.children.contains { $0.title == String(localized: "Play Queue") })
		#expect(menu.children.contains { $0.title == String(localized: "View Personal Space") })
		card.primary.sendActions(for: .touchUpInside)
		var selection = DownloadBatchSelectionState()
		selection.selectAll([a.id, b.id])
		let selecting = try #require(list([a, b], mode: .byUploader, selection: selection).rows.first)
		card.configure(selecting, presentation: presentation, accent: .systemPink)
		#expect(card.more.menu == nil && card.more.isHidden)
		#expect(card.primary.accessibilityTraits.contains(.selected))
		card.primary.sendActions(for: .touchUpInside)
		card.check.sendActions(for: .touchUpInside)
		card.detach()
		card.primary.sendActions(for: .touchUpInside)
		#expect(events == [.open, .expand, .expand, .select])
	}

	@Test func wideLineUsesLibrarySpacingAndResetsForExpandedGroup() throws {
		let items = [video(1), video(2)]
		let cell = DownloadsLineCell(style: .default, reuseIdentifier: nil)
		let width: CGFloat = 712
		func render(_ rows: [DownloadsCompletedRow], columns: Int) -> [DownloadsCompletedCard] {
			cell.configure(rows, columns: columns, presentation: presentation, accent: .systemPink) { _, _, _ in }
			let size = cell.systemLayoutSizeFitting(CGSize(width: width, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
			cell.frame = CGRect(origin: .zero, size: size)
			cell.layoutIfNeeded()
			return cell.contentView.subviews.compactMap { $0 as? DownloadsCompletedCard }
		}
		let cards = render(list(items).rows, columns: 2).sorted { $0.frame.minX < $1.frame.minX }
		let first = try #require(cards.first), second = try #require(cards.last)
		#expect(cards.count == 2)
		#expect(second.frame.minX - first.frame.maxX == AppSpacing.m)
		#expect(first.frame.minY == AppSpacing.compactRow)
		let expanded = list(items, mode: .series, expanded: ["bvid:BV1"])
		let header = try #require(expanded.rows.first)
		let child = try #require(expanded.rows.last)
		let top = try #require(render([header], columns: 1).first)
		#expect(top.frame.width == width)
		#expect(top.layer.maskedCorners.contains(.layerMinXMaxYCorner))
		let bottom = try #require(render([child], columns: 1).first)
		#expect(bottom.frame.minY == AppSpacing.compactRow)
		#expect(bottom.layer.maskedCorners.contains(.layerMinXMaxYCorner))
		#expect(bottom.layer.maskedCorners.contains(.layerMinXMinYCorner))
	}

	@Test(arguments: [270, 375])
	func renderExpandedGroupWithMissingFile(width: Int) throws {
		let items = [video(1), video(2), video(3)]
		let library = list(items, mode: .series, broken: [items[1].id], expanded: ["bvid:BV1"])
		let sample = UIView()
		sample.backgroundColor = .systemBackground
		sample.traitOverrides.preferredContentSizeCategory = width == 270 ? .accessibilityLarge : .large
		sample.updateTraitsIfNeeded()
		var y: CGFloat = 0
		for row in library.rows {
			if y > 0 { y += DownloadsView.gridVerticalHalfGap * 2 }
			let card = DownloadsCompletedCard()
			sample.addSubview(card)
			card.updateTraitsIfNeeded()
			card.configure(row, presentation: presentation, accent: .systemPink)
			let size = card.sizeThatFits(CGSize(width: CGFloat(width), height: .greatestFiniteMagnitude))
			card.frame = CGRect(origin: CGPoint(x: 0, y: y), size: size)
			card.layoutIfNeeded()
			if !card.redownload.isHidden {
				#expect(card.redownload.bounds.width >= 44 && card.redownload.bounds.height >= 44)
				#expect(!card.redownload.frame.intersects(card.more.frame))
			}
			#expect(card.layer.borderWidth == 0)
			if row.missing > 0 {
				#expect(card.primary.accessibilityLabel?.contains(String(localized: "Missing files")) == true)
				if row.isChild && width == 375 {
					let line = card.metadata
					let needed = line.sizeThatFits(CGSize(width: line.bounds.width, height: .greatestFiniteMagnitude))
					#expect(needed.height <= ceil(line.font.lineHeight) + 1)
				}
			}
			if row.isGroup {
				#expect(card.primary.bounds.height >= 44)
				#expect(card.layer.cornerRadius == 0)
				#expect(card.more.menu != nil)
				let arrow = card.disclosure.convert(card.disclosure.bounds, to: card)
				#expect(!arrow.isEmpty && !arrow.intersects(card.more.frame))
				let warning = card.missing
				let singleLine = warning.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
				#expect(warning.bounds.width + 1 >= singleLine.width)
				#expect(warning.bounds.height <= ceil(singleLine.height) + 1)
			}
			y += size.height
		}
		#expect(sample.subviews.count == 4)
		sample.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: y)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(bounds: sample.bounds, format: format).pngData { sample.layer.render(in: $0.cgContext) }
		Attachment.record(image, named: "Downloads-Series-\(width).png")
	}

	@Test func searchAppearsBeforeTheDownloadListLoads() {
		let toolbar = DownloadsToolbar()
		let owner = UIViewController()
		toolbar.install(on: owner)
		#expect(owner.navigationItem.searchController != nil)
		#expect(owner.navigationItem.rightBarButtonItems?.isEmpty ?? true)
		toolbar.remove()
		#expect(owner.navigationItem.searchController == nil)
	}

	@Test func emptyDownloadsShowOnlyAvailableActions() {
		let toolbar = DownloadsToolbar()
		let owner = UIViewController()
		for pause in [false, true, false] {
			toolbar.configure(.init(selecting: false, canSelect: false, allSelected: false, canPlay: false,
									sort: nil, hasMissing: false, canPause: pause, canResume: false), query: "")
			toolbar.install(on: owner)
			let ids = owner.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) ?? []
			#expect(ids == (pause ? ["downloads.more"] : []))
		}
		toolbar.remove()
	}

	@Test func storageChangeUpdatesMenuWithoutReplacingSearchOrActions() throws {
		let search = LibraryNavigationSearch()
		let toolbar = DownloadsToolbar(navigationSearch: search)
		let owner = UIViewController()
		toolbar.configure(.init(selecting: false, canSelect: true, allSelected: false, canPlay: true,
								sort: .title, hasMissing: false, canPause: false, canResume: false, canManageStorage: true), query: "video")
		toolbar.install(on: owner)
		defer { toolbar.remove() }
		let more = try #require(owner.navigationItem.rightBarButtonItems?.first)
		toolbar.updateStorageSubtitle("2 GB", query: "video")
		#expect(owner.navigationItem.searchController === search.controller)
		#expect(search.controller.searchBar.text == "video")
		#expect(more === owner.navigationItem.rightBarButtonItems?.first)
		#expect((more.menu?.children.last as? UIAction)?.subtitle == "2 GB")
	}

	@Test func toolbarSwitchesModesAndDetachesOnlyOwnedItems() throws {
		let toolbar = DownloadsToolbar()
		let owner = UIViewController()
		let item = owner.navigationItem
		toolbar.configure(.init(selecting: false, canSelect: true, allSelected: false, canPlay: false,
								sort: .title, hasMissing: true, canPause: true, canResume: true), query: "UP")
		toolbar.install(on: owner)
		#expect(item.searchController?.searchBar.text == "UP")
		#expect(item.preferredSearchBarPlacement == .stacked)
		let originalSearch = try #require(item.searchController)
		toolbar.install(on: nil)
		#expect(item.searchController === originalSearch)
		#expect(item.rightBarButtonItems?.last?.isEnabled == false)
		let menu = try #require(item.rightBarButtonItems?.first?.menu)
		#expect(menu.children.count == 4)
		let sort = try #require(menu.children.compactMap { $0 as? UIMenu }.first)
		#expect(sort.children.compactMap { $0 as? UIAction }.filter { $0.state == .on }.map(\.title) == [DownloadSortOption.title.label])
		#expect((menu.children.last as? UIAction)?.attributes.contains(.destructive) == true)
		toolbar.configure(.init(selecting: true, canSelect: false, allSelected: false, canPlay: false,
								sort: .title, hasMissing: true, canPause: true, canResume: true), query: "UP")
		toolbar.install(on: owner)
		#expect(item.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) == ["downloads.doneSelecting"])
		let foreign = UIBarButtonItem()
		item.rightBarButtonItems?.append(foreign)
		toolbar.remove()
		#expect(item.searchController == nil)
		#expect(item.rightBarButtonItems == [foreign])
	}

	private final class WindowRoot: UIViewController {
		var onAppear: (() -> Void)?

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			let completion = onAppear
			onAppear = nil
			completion?()
		}
	}

	@Test func browseModesStayBelowSearchWhenScrollingAndCollapseWithEmptyLibrary() throws {
		let page = DownloadsPageController()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 900, height: 530)
		page.additionalSafeAreaInsets = UIEdgeInsets(top: 110, left: 270, bottom: 0, right: 0)
		let table = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
		func render(_ videos: [DownloadedVideo]) {
			page.configure(list: list(videos), tasks: [],
						   metrics: .init(offlineBytes: 0, completedCount: videos.count, availableBytes: nil),
						   browseMode: .all, exports: .init(status: nil, artifacts: [], savingID: nil),
						   summary: nil, notice: nil, bottomClearance: 0, presentation: presentation, accent: .systemBlue)
			page.view.layoutIfNeeded()
		}
		render((1...20).map { video($0) })
		#expect(!page.exportProgress.isViewLoaded && page.exportProgress.parent == nil)
		#expect(!page.view.subviews.contains { $0 is NativeToastView })
		#expect(table.tableHeaderView?.subviews.contains { $0 is UIContentUnavailableView } == false)
		let safe = page.view.safeAreaLayoutGuide.layoutFrame
		let bar = page.mode.convert(page.mode.bounds, to: page.view)
		#expect(!page.mode.isHidden && bar.minY == safe.minY && bar.height >= 44)
		#expect(bar.minX >= safe.minX && bar.maxX <= safe.maxX && bar.maxY == table.frame.minY)
		table.contentOffset.y = 160
		#expect(page.mode.convert(page.mode.bounds, to: page.view) == bar)
		render([])
		#expect(page.mode.isHidden && table.frame.minY == safe.minY)
		#expect(table.tableHeaderView?.subviews.contains { $0 is UIContentUnavailableView } == true)
		render([video(1)])
		#expect(table.tableHeaderView?.subviews.contains { $0 is UIContentUnavailableView } == false)
	}

	@Test func pageRoutesCurrentRowAndDisconnectsOnTeardown() async throws {
		let item = video(1)
		let page = DownloadsPageController()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = WindowRoot()
		window.rootViewController = host
		await withCheckedContinuation { continuation in
			host.onAppear = { continuation.resume() }
			window.isHidden = false
		}
		defer {
			page.willMove(toParent: nil)
			page.beginAppearanceTransition(false, animated: false)
			page.view.removeFromSuperview()
			page.endAppearanceTransition()
			page.removeFromParent()
			window.isHidden = true
			window.rootViewController = nil
		}
		host.addChild(page)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 780)
		page.beginAppearanceTransition(true, animated: false)
		host.view.addSubview(page.view)
		page.didMove(toParent: host)
		page.endAppearanceTransition()
		let table = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
		try #require(table.window === window)
		var actions: [DownloadsRowAction] = []
		page.onRow = { _, action, _ in actions.append(action) }
		func render(selecting: Bool) {
			page.configure(list: list([item], selection: selecting ? DownloadBatchSelectionState() : nil), tasks: [],
						   metrics: .init(offlineBytes: 100, completedCount: 1, availableBytes: nil), browseMode: .all,
						   exports: .init(status: nil, artifacts: [], savingID: nil),
						   summary: selecting ? .init(selectedCount: 0, playableCount: 0, selectedBytes: 0) : nil,
						   notice: nil, bottomClearance: 58, presentation: presentation, accent: .systemPink)
			page.view.layoutIfNeeded()
			table.layoutIfNeeded()
		}
		func firstCard() throws -> DownloadsCompletedCard {
			let cell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
			return try #require(cell.contentView.subviews.compactMap { $0 as? DownloadsCompletedCard }.first)
		}
		render(selecting: false)
		#expect(page.view.backgroundColor == .systemBackground)
		for mode in [DownloadBrowseMode.all, .byUploader] {
			let library = [video(1, bytes: 452_000_000), video(2, owner: 8, bytes: 618_000_000), video(3, owner: 9, bytes: 530_000_000)]
			for (index, video) in library.enumerated() {
				video.title = ["在京都等一场雪", "调色课 02｜怎样拍出清透自然的日常影像", "从东京到镰仓，沿着海岸线坐一趟江之电"][index]
				video.ownerName = ["冬日手记", "光影研究所", "沿途放映室"][index]
				video.durationSeconds = [823, 1264, 957][index]
			}
			library[1].resumePositionSeconds = 516
			page.configure(list: list(library, mode: mode), tasks: [],
						   metrics: .init(offlineBytes: 1_600_000_000, completedCount: 3, availableBytes: 32_500_000_000), browseMode: mode,
						   exports: .init(status: nil, artifacts: [], savingID: nil),
						   summary: nil, notice: nil, bottomClearance: 58, presentation: presentation, accent: .systemPink)
			page.view.layoutIfNeeded()
			table.layoutIfNeeded()
			// Capture the shared tab indicator after its selection animation settles.
			try await Task.sleep(for: .milliseconds(500))
			installOfflineSampleCovers(in: page.view)
			let format = UIGraphicsImageRendererFormat()
			format.scale = 1
			let image = UIGraphicsImageRenderer(bounds: page.view.bounds, format: format).pngData {
				page.view.layer.render(in: $0.cgContext)
			}
			Attachment.record(image, named: mode == .all ? "Downloads-Library.png" : "Downloads-Uploaders.png")
		}
		render(selecting: false)
		#expect(page.mode.superview === page.view && page.mode.frame.maxY == table.frame.minY)
		#expect(!page.mode.isHidden && page.active.isHidden && page.batch.isHidden)
		let baseline = table.contentInset.bottom
		try firstCard().primary.sendActions(for: .touchUpInside)
		render(selecting: true)
		#expect(!page.batch.isHidden)
		#expect(table.contentInset.bottom >= baseline + page.batch.bounds.height)
		let selected = try firstCard()
		selected.primary.sendActions(for: .touchUpInside)
		page.tearDown()
		selected.primary.sendActions(for: .touchUpInside)
		#expect(actions == [.open, .select])
		#expect(table.dataSource == nil)
		#expect(page.exportProgress.parent == nil)
	}

	@Test func seriesResumeHintAndInlineMissingRedownload() throws {
		let p1 = video(1), p2 = video(2), p3 = video(3)
		p1.resumePositionSeconds = 98
		p2.resumePositionSeconds = 42
		let series = list([p1, p2, p3], mode: .series)
		let groupRow = try #require(series.rows.first)
		#expect(groupRow.resumeEpisodeHint == String(format: String(localized: "Resume P%d"), 2))
		#expect(DownloadsPageModel.preferredSeriesResumeEpisode(in: [p1, p2, p3])?.id == p2.id)

		p2.resumePositionSeconds = 99
		let nextSeries = list([p1, p2, p3], mode: .series)
		#expect(nextSeries.rows.first?.resumeEpisodeHint == String(format: String(localized: "Next P%d"), 3))
		#expect(DownloadsPageModel.preferredSeriesResumeEpisode(in: [p1, p2, p3])?.id == p3.id)

		let card = DownloadsCompletedCard()
		var events: [DownloadsRowAction] = []
		card.onAction = { _, action in events.append(action) }
		let brokenRow = try #require(list([p1], broken: [p1.id]).rows.first)
		card.configure(brokenRow, presentation: presentation, accent: .systemPink)
		#expect(!card.redownload.isHidden)
		card.redownload.sendActions(for: .touchUpInside)
		#expect(events == [.redownload])
	}
}

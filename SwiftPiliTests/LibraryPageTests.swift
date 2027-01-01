import Foundation
import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
func waitForFolderTransition(_ form: UINavigationController) async {
	guard let transition = form.transitionCoordinator else { return }
	await withCheckedContinuation { continuation in
		if !transition.animate(alongsideTransition: nil, completion: { _ in continuation.resume() }) {
			continuation.resume()
		}
	}
}

@MainActor
func presentTestFolderForm(_ root: UIViewController) async throws -> UIWindow? {
	let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
	guard scene.traitCollection.userInterfaceIdiom == .pad else { return nil }
	let window = UIWindow(windowScene: scene)
	let host = UIViewController()
	host.traitOverrides.horizontalSizeClass = .regular
	window.rootViewController = host
	window.isHidden = false
	host.presentFolderSheet(root)
	let form = try #require(host.presentedViewController as? UINavigationController)
	await waitForFolderTransition(form)
	return window
}

@MainActor
@Suite("Library page UIKit state")
struct LibraryPageTests {
	@MainActor
	@Observable
	fileprivate final class IncomingHistory: LibraryPageSource {
		var items: [MineLibraryCardItem] = []
		@ObservationIgnored var reads: [Int] = []
		@ObservationIgnored var loads = 0
		var page: LibraryPage {
			reads.append(items.count)
			return LibraryPage(
				sections: [.init(id: "history", title: nil, items: items)],
				state: items.isEmpty ? .skeletons(6) : .content(.none),
				loadingTitle: "History", query: "", onSearch: { _ in },
				toolbar: .history(paused: false, updating: false, canClear: !items.isEmpty, toggle: {}, clear: {}),
				notice: nil, error: nil, clearError: {}, onRetry: {}, onSelectItem: { _ in }, makeMenu: { _, _, _ in nil }
			)
		}
		func loadOnAppearance() async {
			loads += 1
			guard items.isEmpty else { return }
			for i in 1...2 {
				items.append(.init(id: .string("\(i)"), title: "Item \(i)", sources: .init(widescreen: ""),
								   duration: 180, subtitle: nil))
				await Task.yield()
			}
		}
		func refresh() async {}
		func clearNotice(_ id: UUID) {}
	}

	@Test func animatedEntryKeepsTheFirstLayoutUntilHistoryIsVisible() async throws {
		let scene = try await activeMessageTestScene()
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let root = UIViewController()
		let navigation = UINavigationController(rootViewController: root)
		window.rootViewController = navigation
		window.makeKeyAndVisible()
		let deadline = ContinuousClock.now + .seconds(3)
		while root.viewIfLoaded?.window == nil && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		let source = IncomingHistory()
		let page = LibraryPageController(source: source)
		defer { page.tearDown(); window.isHidden = true; previous?.makeKey() }
		page.applyHostEnvironment(.init())
		navigation.pushViewController(page, animated: true)
		while source.items.count != 2 && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(5))
		}
		#expect(source.items.count == 2)
		if navigation.transitionCoordinator != nil { #expect(source.reads == [0]) }
		await waitForFolderTransition(navigation)
		while source.reads.last != 2 && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(5))
		}
		#expect(source.reads == [0, 2])
		let feed = try #require(page.children.first as? MineLibraryRowFeedController)
		#expect(feed.collectionView.numberOfItems(inSection: 0) == 2)
		navigation.popViewController(animated: false)
		#expect(navigation.topViewController === root)
	}

	@Test func cancelledPopLeavesCoveredLibraryIdleAndReconcilesIncomingRows() async throws {
		final class Pop: NSObject, UINavigationControllerDelegate {
			let interaction = UIPercentDrivenInteractiveTransition()
			func navigationController(_ nav: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
									  from: UIViewController, to: UIViewController) -> UIViewControllerAnimatedTransitioning? {
				operation == .pop ? ShellPopAnimator() : nil
			}
			func navigationController(_ nav: UINavigationController, interactionControllerFor animator: UIViewControllerAnimatedTransitioning)
				-> UIViewControllerInteractiveTransitioning? { interaction }
		}
		let scene = try await activeMessageTestScene()
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let parent = IncomingHistory()
		let child = IncomingHistory()
		let root = LibraryPageController(source: parent)
		let detail = LibraryPageController(source: child)
		let nav = UINavigationController(rootViewController: root)
		let pop = Pop()
		window.rootViewController = nav
		window.makeKeyAndVisible()
		defer {
			nav.delegate = nil
			detail.tearDown()
			root.tearDown()
			window.isHidden = true
			previous?.makeKey()
		}
		for _ in 0..<200 where parent.reads.last != 2 { try await Task.sleep(for: .milliseconds(10)) }
		try #require(parent.loads == 1 && parent.reads.last == 2)
		nav.pushViewController(detail, animated: false)
		for _ in 0..<200 where child.reads.last != 2 { try await Task.sleep(for: .milliseconds(10)) }
		try #require(child.reads.last == 2)
		let reads = parent.reads
		nav.delegate = pop
		nav.popViewController(animated: true)
		try #require(nav.transitionCoordinator?.isInteractive == true)
		pop.interaction.update(0.35)
		// UIKit starts the animator on the next layout pass.
		for _ in 0..<30 where root.view.window == nil { try await Task.sleep(for: .milliseconds(10)) }
		try #require(root.view.window === window && nav.transitionCoordinator?.isInteractive == true)
		child.items.append(.init(id: .string("3"), title: "Later", sources: .init(widescreen: ""), duration: 90, subtitle: nil))
		try await Task.sleep(for: .milliseconds(80))
		#expect(child.reads.last == 2)
		#expect(parent.reads == reads && parent.loads == 1)
		pop.interaction.cancel()
		await waitForFolderTransition(nav)
		for _ in 0..<200 where child.reads.last != 3 { try await Task.sleep(for: .milliseconds(10)) }
		#expect(nav.topViewController === detail && child.reads.last == 3)
		#expect(parent.reads == reads && parent.loads == 1)
		nav.delegate = nil
		nav.popViewController(animated: true)
		await waitForFolderTransition(nav)
		for _ in 0..<200 where parent.loads == 1 { try await Task.sleep(for: .milliseconds(10)) }
		#expect(nav.topViewController === root && parent.loads == 2)
	}

	@Test func folderSelectionToolbarFollowsSelectionAndRestoresBottomInset() async throws {
		let model = FavoriteDetailViewModel(mediaID: 0, title: "Saved")
		let page = FavoriteDetailPageController(model: model, coordinator: AppCoordinator())
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 42))
		defer { page.tearDown() }
		let stack = try #require(page.view.subviews.compactMap { $0 as? UIStackView }.first)
		let list = try #require(page.children.first as? LibraryPageController)
		let feed = try #require(list.children.first as? MineLibraryRowFeedController)
		#expect(!stack.arrangedSubviews.contains { $0 is FavoriteSelectionBar })
		for active in [true, false, true, false] {
			model.isSelecting = active
			for _ in 0..<50 where stack.arrangedSubviews.contains(where: { $0 is FavoriteSelectionBar }) != active {
				await Task.yield()
			}
			#expect(stack.arrangedSubviews.filter { $0 is FavoriteSelectionBar }.count == (active ? 1 : 0))
			#expect(feed.additionalSafeAreaInsets.bottom == (active ? 0 : 42))
		}
	}

	@Test func favoriteLoadingShelvesFitTheCoverAtDifferentWidths() async throws {
		let scene = try await activeMessageTestScene()
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		let page = FavoritesCollectionViewController()
		host.addChild(page)
		host.view.addSubview(page.view)
		page.didMove(toParent: host)
		defer { page.tearDown(); window.isHidden = true }
		let presentation = CoverPresentation(aspect: .sixteenByNine, display: .fill)
		page.update(.init(rows: [], placeholderCount: 4, placeholderLabel: "Loading", isMutating: false,
						  previewGeneration: 0, coverPresentation: presentation, onNeedPreview: { _ in }, onRetryPreview: nil, onNearEnd: nil,
						  onOpenFolder: { _ in }, onSelectVideo: { _ in }, onRequestEdit: nil, onRequestUnsubscribe: nil, onRequestDelete: { _ in }))
		for width: CGFloat in [360, 740, 320] {
			page.view.frame = CGRect(x: 0, y: 0, width: width, height: 720)
			page.view.layoutIfNeeded()
			await Task.yield()
			page.collectionView.layoutIfNeeded()
			let cell = try #require(page.collectionView.cellForItem(at: .init(item: 0, section: 0)))
			let shelf = try #require(cell.contentView.subviews.first { $0.clipsToBounds && !$0.subviews.isEmpty })
			let cover = try #require(shelf.subviews.first?.subviews.first)
			#expect(cover.bounds.width > 0)
			#expect(cover.bounds.height == presentation.height(forWidth: cover.bounds.width))
			#expect(abs(cell.bounds.height - shelf.frame.maxY - 12) < 1)
			#expect(cell.accessibilityLabel == "Loading")
		}
	}

	@Test func unsubscribingInDetailPreservesOtherPagesAndRejectsLateResponses() async throws {
		let coordinator = AppCoordinator()
		let page = FavoritesPageController(coordinator: coordinator, resolveOwner: { 42 })
		defer { page.tearDown() }
		let list = try #require(coordinator.favoriteLists.allObjects.first)
		let detail = FavoriteDetailViewModel(mediaID: 2, isSeason: true)
		let child = FavoriteDetailPageController(model: detail, coordinator: coordinator)
		defer { child.tearDown() }
		list.selectedTab = .collected
		await list.loadCollectedPage(replacing: true) { _, _ in
			.init(list: [.init(id: 1, title: "First")], count: 3, hasMore: true)
		}
		await list.loadCollectedPage(replacing: false) { _, _ in
			.init(list: [.init(id: 2, title: "Season", type: 21), .init(id: 3, title: "Last")], count: 3, hasMore: false)
		}
		let change = try #require(detail.onLibraryChange)
		change(.unsubscribed(id: 2, isSeason: false))
		#expect(list.collectedFolders.count == 3)
		await list.loadCollectedPage(replacing: true) { _, _ in
			change(.unsubscribed(id: 2, isSeason: true))
			return .init(list: [.init(id: 2, title: "Late", type: 21)], count: 1, hasMore: false)
		}
		#expect(list.folderRows.map(\.id) == [1, 3])
		#expect(list.hasLoadedCollected && !list.isLoadingCollected)
	}

	@Test func changedFoldersDropOnlyAffectedPreviewsAndIgnoreLateImages() async throws {
		let list = FavoritesViewModel(resolveOwner: { 42 })
		let media = try shelfPreviews()
		await list.reloadFolders { _ in (1...3).map { .init(id: $0, title: "Folder", mediaCount: 1) } }
		for id in 1...3 {
			await list.loadPreviewIfNeeded(for: id) { _, _ in
				.init(info: nil, medias: media, hasMore: false)
			}?.value
		}
		list.apply(.contents([1, 2]))
		#expect(list.folderRows.map(\.needsPreview) == [true, true, false])
		#expect(list.folderRows[0].previews.isEmpty && !list.folderRows[2].previews.isEmpty)
		let stale = list.loadPreviewIfNeeded(for: 1) { _, _ in
			list.apply(.contents([1]))
			await list.loadPreviewIfNeeded(for: 1) { _, _ in
				.init(info: nil, medias: [], hasMore: false)
			}?.value
			return .init(info: nil, medias: media, hasMore: false)
		}
		await stale?.value
		#expect(list.folderRows[0].previews.isEmpty && !list.folderRows[0].needsPreview)
	}

	@Test(arguments: [true, false])
	func favoriteSearchOnlyShowsOneAction(loginRequired: Bool) async throws {
		let coordinator = AppCoordinator()
		let page = FavoritesPageController(coordinator: coordinator, resolveOwner: {
			if loginRequired { throw BiliError.authRequired }
			throw BiliError.apiError(code: -500, message: "offline")
		})
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		let bar = UISearchBar()
		bar.text = "query"
		page.searchBarSearchButtonClicked(bar)
		func messages(_ view: UIView) -> Int {
			guard !view.isHidden else { return 0 }
			if view is UIContentUnavailableView { return 1 }
			return view.subviews.reduce(0) { $0 + messages($1) }
		}
		for _ in 0..<50 where messages(page.view) == 0 {
			try await Task.sleep(for: .milliseconds(10))
		}
		let list = try #require(coordinator.favoriteLists.allObjects.first)
		#expect(list.needsLogin == loginRequired && !list.isSearching)
		#expect(messages(page.view) == 1)
		#expect(page.children.contains { $0 is LibraryPageController && !$0.view.isHidden })
	}

	@Test func duplicateFoldersAndDelayedSubscriptionPages() async throws {
		let model = FavoritesViewModel(resolveOwner: { 42 })
		let folders: [FavoriteFolderResult.FavoriteFolder] = [
			.init(id: 1, title: "Original"), .init(id: 2, title: "Second"), .init(id: 1, title: "Repeated")
		]
		await model.reloadFolders { _ in folders }
		#expect(model.folderRows.map(\.folder.title) == ["Original", "Second"])
		let manager = ManageFavoriteFoldersController(model: model)
		manager.loadViewIfNeeded()
		#expect(manager.collectionView.numberOfItems(inSection: 0) == 2)

		model.selectedTab = .collected
		await model.loadCollectedPage(replacing: true) { _, _ in .init(list: folders, count: 4, hasMore: true) }
		#expect(model.collectedFolders.map(\.id) == [1, 2])
		await model.loadCollectedPage(replacing: false) { _, page in
			#expect(page == 2)
			await model.loadCollectedPage(replacing: true) { _, refreshedPage in
				#expect(refreshedPage == 1)
				return .init(list: [.init(id: 3, title: "Fresh")], count: 1, hasMore: false)
			}
			return .init(list: [.init(id: 4, title: "Old")], count: 4, hasMore: true)
		}
		#expect(model.collectedFolders.map(\.id) == [3])
		#expect(model.hasLoadedCollected && !model.isLoadingCollected && !model.collectedHasMore)
	}

	@Test func searchStaysStackedThroughWidthChangesAndRestoresTheHost() {
		let owner = UIViewController()
		let item = owner.navigationItem
		let original = item.preferredSearchBarPlacement
		let originalHides = item.hidesSearchBarWhenScrolling
		let originalContext = owner.definesPresentationContext
		let search = LibraryNavigationSearch()
		search.controller.searchBar.text = "草稿"
		for width in [UIUserInterfaceSizeClass.regular, .compact, .regular] {
			owner.traitOverrides.horizontalSizeClass = width
			owner.updateTraitsIfNeeded()
			search.install(on: owner)
			#expect(owner.definesPresentationContext)
			#expect(item.preferredSearchBarPlacement == .stacked)
			#expect(!item.hidesSearchBarWhenScrolling)
			#expect(item.searchController === search.controller)
			#expect(item.searchController?.searchBar.text == "草稿")
		}
		search.remove()
		#expect(item.searchController == nil)
		#expect(item.preferredSearchBarPlacement == original)
		#expect(item.hidesSearchBarWhenScrolling == originalHides)
		#expect(owner.definesPresentationContext == originalContext)
	}

	@Test func historyMetadataKeepsTimestampAndProgressWithoutDuplicateLines() throws {
		let json = """
		[
		  {"kid":1,"title":"  Episode 1  ","show_title":" Series ","history":{"business":"pgc"},
		   "badge":"  ","duration":120,"progress":60,"view_at":1700000000},
		  {"kid":2,"title":"B","author_name":" B ","view_at":1700000000,"progress":-1,"duration":50},
		  {"kid":3,"title":"Episode 2","show_title":"  ","author_name":" UP ","history":{"business":"pgc"}}
		]
		"""
		let items = try JSONDecoder().decode([HistoryResult.HistoryItem].self, from: Data(json.utf8))
		let episode = FullHistoryPage.card(for: items[0], menuEnabled: true)
		let viewed = FormatUtils.timeAgo(from: 1_700_000_000)
		#expect(episode.title == "Episode 1" && episode.subtitle == "Series")
		#expect(episode.statusBadge == HistoryItemKind.bangumi.label && episode.footer == .text(viewed))
		#expect(episode.watchProgress == 0.5 && episode.isSelectable && episode.allowsSwipeDelete)
		#expect(episode.trailingMenuAccessibilityLabel?.contains("Episode 1") == true)
		let finished = FullHistoryPage.card(for: items[1], menuEnabled: false)
		#expect(finished.subtitle == viewed && finished.footer == .none)
		#expect(finished.watchProgress == 1 && !finished.isTrailingMenuEnabled && !finished.allowsSwipeDelete)
		let missingSeries = FullHistoryPage.card(for: items[2], menuEnabled: true)
		#expect(missingSeries.subtitle == "UP" && missingSeries.footer == .none && missingSeries.watchProgress == nil)
	}

	@Test func watchLaterRowsPreserveActionsAndUnavailableState() throws {
		let json = """
		[
		  {"aid":1,"title":" Test ","pic":"","owner":{"mid":1,"name":" UP ","face":""},
		   "duration":200,"progress":50,"stat":{"view":100,"danmaku":0,"reply":0,"favorite":0,"coin":0,"share":0,"like":0}},
		  {"aid":2,"title":"Gone","pic":"","owner":{"mid":2,"name":"Gone","face":""},"state":-1}
		]
		"""
		let items = try JSONDecoder().decode([WatchLaterResult.WatchLaterItem].self, from: Data(json.utf8))
		let video = WatchLaterPage.card(for: items[0], menuEnabled: false)
		#expect(video.title == "Test" && video.subtitle == "UP" && video.footer == .stats(play: 100, danmaku: 0))
		#expect(video.watchProgress == 0.25 && video.isSelectable && !video.isTrailingMenuEnabled)
		let gone = WatchLaterPage.card(for: items[1], menuEnabled: true)
		#expect(gone.isUnavailable && !gone.isSelectable && gone.statusBadge == String(localized: "Unavailable"))
		#expect(gone.allowsSwipeDelete && gone.isTrailingMenuEnabled && gone.subtitle == nil)
		#expect(gone.trailingMenuAccessibilityLabel?.contains("Gone") == true)
	}

	@Test func pausedHistoryAdaptsToLargeTypeAndGuardsResume() throws {
		let bar = LibraryPageHistoryBar()
		var count = 0
		func configure(paused: Bool, updating: Bool) {
			bar.configure(.init(kind: .video, paused: paused, updating: updating,
								onSelect: { _ in }, onResume: { count += 1 }, onContinue: {}), accent: .systemPink)
		}
		bar.traitOverrides.preferredContentSizeCategory = .large
		bar.updateTraitsIfNeeded()
		configure(paused: true, updating: false)
		let banner = try #require(bar.arrangedSubviews.last as? UIStackView)
		let resume = try #require(banner.arrangedSubviews.last as? UIButton)
		#expect(!banner.isHidden && banner.axis == .horizontal)
		resume.sendActions(for: .touchUpInside)
		bar.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
		bar.updateTraitsIfNeeded()
		configure(paused: true, updating: true)
		#expect(banner.axis == .vertical && !resume.isEnabled)
		resume.sendActions(for: .touchUpInside)
		configure(paused: false, updating: false)
		#expect(banner.isHidden)
		resume.sendActions(for: .touchUpInside)
		#expect(count == 1)
	}

	@Test(arguments: [320, 390, 730])
	func favoriteShelfLayout(width: Int) throws {
		let data = Data(#"[{"id":1,"type":2,"title":"从拍摄到剪辑，记录山间日落的完整过程","upper":{"name":"山川影像"}},{"id":2,"type":2,"title":"胶片摄影的色彩与光线","upper":{"name":"小满"}},{"id":3,"type":2,"title":"如何选择旅行镜头","upper":{"name":"一枚镜头"}}]"#.utf8)
		let items = try JSONDecoder().decode([FavoriteContentResult.FavoriteMedia].self, from: data)
		let cell = FavoriteFolderShelfCell(frame: CGRect(x: 0, y: 0, width: width, height: 280))
		cell.contentView.backgroundColor = .systemBackground
		cell.configure(row: .init(folder: .init(id: 1, title: "周末旅行与风光摄影的拍摄灵感", mediaCount: 3, attr: 1),
								  previews: items, isPreviewLoaded: true),
					   containerWidth: CGFloat(width), coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
					   onOpenFolder: {}, onSelectVideo: { _ in })
		let size = cell.contentView.systemLayoutSizeFitting(CGSize(width: CGFloat(width), height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		cell.frame.size = size
		cell.layoutIfNeeded()
		let header = try #require(cell.contentView.subviews.compactMap { $0 as? UIButton }.first)
		let previews = try #require(cell.contentView.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(header.frame.maxY < previews.frame.minY)
		#expect(header.frame.height >= 44)
		let row = try #require(header.subviews.compactMap { $0 as? UIStackView }.first)
		let arrow = try #require(row.arrangedSubviews.last as? UIImageView)
		#expect(abs(arrow.bounds.width - arrow.intrinsicContentSize.width) < 1)
		#expect(abs(arrow.frame.maxX - row.bounds.width) < 1)
		#expect(previews.frame.height > 0)
		let image = UIGraphicsImageRenderer(bounds: cell.bounds).pngData { cell.layer.render(in: $0.cgContext) }
		Attachment.record(image, named: "Favorites-\(width).png")
	}

	@Test func favoriteShelfHeadingClearsPrivateCollectionMetadataOnReuse() throws {
		let cell = FavoriteFolderShelfCell(frame: CGRect(x: 0, y: 0, width: 320, height: 132))
		let cover = CoverPresentation(aspect: .sixteenByNine, display: .fill)
		var opened = 0
		func bind(_ folder: FavoriteFolderResult.FavoriteFolder) {
			cell.configure(row: .init(folder: folder, previews: [], isPreviewLoaded: true),
						   containerWidth: 320, coverPresentation: cover,
						   onOpenFolder: { opened = folder.id }, onSelectVideo: { _ in })
		}
		bind(.init(id: 1, title: "Private season", mediaCount: 3, attr: 1, type: 21))
		let button = try #require(cell.contentView.subviews.compactMap { $0 as? UIButton }.first)
		let label = try #require(button.accessibilityLabel)
		#expect(label.contains(String(localized: "Private Folder")))
		#expect(label.contains(String(localized: "Collection")))
		#expect(label.contains(String(format: String(localized: "%lld items"), 3)))
		#expect(button.accessibilityTraits.contains(.header))
		cell.prepareForReuse()
		bind(.init(id: 2, title: "New"))
		#expect(button.accessibilityLabel == "New")
		button.sendActions(for: .touchUpInside)
		#expect(opened == 2)
	}

	@Test func favoritePreviewKeepsBadgeInsideTheCoverOnReuse() throws {
		let data = Data(#"[{"id":9,"type":2,"title":"Saved","duration":125,"upper":{"name":"Author"}},{"id":10,"type":2,"title":"Next"}]"#.utf8)
		let items = try JSONDecoder().decode([FavoriteContentResult.FavoriteMedia].self, from: data)
		let cell = FavoriteShelfPreviewCell(frame: CGRect(x: 0, y: 0, width: 144, height: 156))
		let presentation = CoverPresentation(aspect: .sixteenByNine, display: .fill)
		let badge = try #require(cell.contentView.subviews.compactMap { $0 as? UIKitDurationBadge }.first)
		for height: CGFloat in [81, 96] {
			cell.configure(item: items[0], cardWidth: 144, cardHeight: height, coverPresentation: presentation)
			cell.layoutIfNeeded()
			#expect(!badge.isHidden && abs(badge.frame.maxY - height + 4) < 1)
			cell.prepareForReuse()
		}
		cell.configure(item: items[1], cardWidth: 144, cardHeight: 81, coverPresentation: presentation)
		cell.layoutIfNeeded()
		#expect(badge.isHidden && cell.accessibilityLabel?.contains("Author") == false)
	}

	@Test func favoritePreviewAndDetailRefreshMetadataForSameResource() throws {
		let data = Data(#"[{"id":9,"type":2,"title":"Saved","attr":1,"upper":{"name":" "}},{"id":9,"type":2,"title":"Saved","upper":{"name":"Author"},"cnt_info":{"play":0}}]"#.utf8)
		let items = try JSONDecoder().decode([FavoriteContentResult.FavoriteMedia].self, from: data)
		let cover = CoverPresentation(aspect: .sixteenByNine, display: .fill)
		let rows = items.map { FavoriteFolderRowData(folder: .init(id: 1, title: "Folder"),
													  previews: [$0], isPreviewLoaded: true) }
		#expect(rows[0].hasVisualDifference(from: rows[1]))
		let cell = FavoriteShelfPreviewCell(frame: .zero)
		cell.configure(item: items[0], cardWidth: 144, cardHeight: 81, coverPresentation: cover)
		#expect(cell.accessibilityTraits.contains(.notEnabled))
		cell.configure(item: items[1], cardWidth: 144, cardHeight: 81, coverPresentation: cover)
		#expect(!cell.accessibilityTraits.contains(.notEnabled))
		#expect(cell.accessibilityLabel?.contains("Author") == true)
		let cards = items.map { FavoriteDetailPageController.card($0, owned: true, busy: false, selection: nil) }
		#expect(cards[0].subtitle == nil)
		#expect(cards[0].footer == .none)
		#expect(cards[1].footer == .stats(play: 0, danmaku: nil))
	}

	@Test func shelfUsesSafeWidthForBothSidebarDirections() {
		for left: CGFloat in [0, 68] {
			let safe = UIEdgeInsets(top: 20, left: left, bottom: 16, right: 68 - left)
			#expect(FavoritesCollectionViewController.shelfWidth(bounds: 800, safe: safe) == 732)
		}
	}

	@Test func libraryAndDownloadsKeepEqualColumnsAroundOffsetDivision() {
		let safe = CGRect(x: 20, y: 0, width: 760, height: 650)
		for x: CGFloat in [362, 426] {
			let division = CGRect(x: x, y: 0, width: 12, height: 650)
			let frame = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: division, gap: 12).frame
			#expect(frame.midX == division.midX)
			#expect(frame.minX >= safe.minX + 20)
			#expect(frame.maxX <= safe.maxX - 20)
		}
		let normal = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: nil, gap: 12).frame
		#expect(normal.width == 720 && normal.midX == safe.midX)
		let wide = CGRect(x: 379, y: 0, width: 42, height: 650)
		let split = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: wide, gap: 12)
		#expect(split.columns == 2 && split.gap == 42)
		#expect(split.controlsFrame(rtl: false).maxX == wide.minX)
		#expect(split.controlsFrame(rtl: true).minX == wide.maxX)
		#expect(split.controlsFrame(rtl: false).width == split.controlsFrame(rtl: true).width)
		let crease = CGRect(x: 400, y: 0, width: 0, height: 650)
		let compact = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: crease, gap: 12)
		#expect(compact.columns == 2 && compact.gap == 12)
		let largeText = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: crease,
												  gap: 12, minimumCard: 400)
		#expect(largeText.columns == 1 && largeText.frame.maxX < crease.minX)
		for x: CGFloat in [150, 608] {
			let hinge = CGRect(x: x, y: 0, width: 42, height: 650)
			let narrow = LibraryRowDivision.resolve(safe: safe, contentWidth: 720, division: hinge, gap: 12)
			#expect(narrow.columns == 1 && !narrow.frame.intersects(hinge))
			#expect(narrow.controlsFrame(rtl: false) == narrow.frame)
			#expect(narrow.controlsFrame(rtl: true) == narrow.frame)
		}
	}

	@Test("History and Watch Later own distinct search drafts and install refresh only for standalone lists")
	func standaloneSources() throws {
		let coordinator = AppCoordinator()
		let sources: [any LibraryPageSource] = [FullHistoryPage(coordinator: coordinator), WatchLaterPage(coordinator: coordinator)]
		for source in sources {
			let controller = LibraryPageController(source: source)
			let navigation = UINavigationController(rootViewController: controller)
			navigation.loadViewIfNeeded()
			controller.applyHostEnvironment(.init())
			let search = try #require(controller.navigationItem.searchController?.searchBar)
			#expect(controller.navigationItem.preferredSearchBarPlacement == .stacked)
			#expect(!controller.navigationItem.hidesSearchBarWhenScrolling)
			let feed = try #require(controller.children.first as? MineLibraryRowFeedController)
			#expect(feed.collectionView.refreshControl != nil)
			#expect(source.page.query.isEmpty)
			controller.searchBar(search, textDidChange: "  draft  ")
			#expect(source.page.query == "  draft  ")
			controller.searchBarCancelButtonClicked(search)
			#expect(source.page.query.isEmpty)
			controller.tearDown()
			#expect(controller.navigationItem.searchController == nil)
			#expect(search.delegate == nil)
		}
		let embedded = LibraryPageController()
		embedded.applyHostEnvironment(.init())
		let feed = try #require(embedded.children.first as? MineLibraryRowFeedController)
		#expect(feed.collectionView.refreshControl == nil)
		embedded.tearDown()
	}

	@Test("One load per appearance; a detached page cannot start queued work")
	func pageTaskLifetime() async throws {
		let tasks = LibraryPageTasks()
		var loads = 0
		tasks.appear { loads += 1 }
		tasks.appear { loads += 10 }
		try await Task.sleep(for: .milliseconds(30))
		#expect(loads == 1)
		tasks.disappear()
		tasks.appear { loads += 1 }
		try await Task.sleep(for: .milliseconds(30))
		#expect(loads == 2)
		tasks.disappear()
		tasks.appear { loads += 10 }
		tasks.cancel()
		await Task.yield()
		#expect(loads == 2)
	}

	@Test("Only the newest toast expires, and re-rendering does not replace its timer")
	func noticeIdentity() async throws {
		let tasks = LibraryPageTasks()
		let current = UUID()
		var cleared: [UUID] = []
		tasks.updateNotice(UUID()) { cleared.append($0) }
		tasks.updateNotice(current) { cleared.append($0) }
		tasks.updateNotice(current) { _ in Issue.record("Timer restarted") }
		try await Task.sleep(for: .milliseconds(2200))
		#expect(cleared == [current])
		tasks.cancel()
	}

	@Test("Folder search waits for submit and the page leaves unrelated navigation controls intact")
	func folderNavigation() throws {
		let model = FavoriteDetailViewModel(mediaID: 1, title: "Folder")
		let page = FavoriteDetailPageController(model: model, coordinator: AppCoordinator())
		let owner = UIViewController()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		let item = owner.navigationItem
		let search = try #require(item.searchController)
		let buttons = try #require(item.rightBarButtonItems)
		#expect(item.title == "Folder")
		#expect(item.preferredSearchBarPlacement == .stacked)
		#expect(buttons.count == 3)
		#expect(buttons[1].accessibilityIdentifier == "favoriteDetail.playAll")
		#expect(!buttons[1].isEnabled)
		#expect(buttons.last?.menu?.children.count == FavoriteDetailViewModel.SortOrder.allCases.count)
		search.searchBar.text = "草稿"
		page.searchBar(search.searchBar, textDidChange: "草稿")
		#expect(model.activeKeyword == nil)
		#expect(!model.isLoading)
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 34))
		#expect(item.searchController === search)
		#expect(search.searchBar.text == "草稿")
		let other = UIBarButtonItem()
		item.rightBarButtonItems?.append(other)
		page.tearDown()
		#expect(item.searchController == nil)
		#expect(item.rightBarButtonItems == [other])
	}

	@Test("Season search filters locally, trims text, clears on cancel and omits sorting")
	func seasonNavigation() throws {
		let model = FavoriteDetailViewModel(mediaID: 2, title: "Season", isSeason: true)
		let page = FavoriteDetailPageController(model: model, coordinator: AppCoordinator())
		let navigation = UINavigationController(rootViewController: page)
		navigation.loadViewIfNeeded()
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let search = try #require(page.navigationItem.searchController?.searchBar)
		#expect(page.navigationItem.rightBarButtonItems?.count == 2)
		page.searchBar(search, textDidChange: "  合集  ")
		#expect(model.activeKeyword == "合集")
		#expect(!model.isLoading)
		page.searchBarCancelButtonClicked(search)
		#expect(model.activeKeyword == nil)
	}

	@Test("Multi-select keeps unavailable videos removable but excludes nonvideos and clears marks on reuse")
	func favoriteSelectionCells() throws {
		let data = Data(#"[{"id":9,"title":"Valid","type":2},{"id":8,"title":"Gone","attr":1,"type":2},{"id":8,"title":"Other","type":12}]"#.utf8)
		let items = try JSONDecoder().decode([FavoriteContentResult.FavoriteMedia].self, from: data)
		let selected = Set([items[1].resourceKey])
		let cards = items.map { FavoriteDetailPageController.card($0, owned: true, busy: false, selection: selected) }
		#expect(cards.map(\.isSelectable) == [true, true, false])
		#expect(cards.map(\.selectionMark) == [false, true, false])
		#expect(cards.allSatisfy { !$0.hasTrailingMenu && !$0.allowsSwipeDelete })
		#expect(cards[1].isUnavailable)
		let cell = UIKitRowVideoCell(frame: .zero)
		cards[1].configureSelection(on: cell)
		#expect(cell.accessories.count == 1)
		#expect(cell.accessibilityTraits.contains(.selected))
		cards[2].configureSelection(on: cell)
		#expect(!cell.accessibilityTraits.contains(.selected))
		#expect(cell.accessibilityTraits.contains(.notEnabled))
		let normal = FavoriteDetailPageController.card(items[1], owned: true, busy: false, selection: nil)
		normal.configureSelection(on: cell)
		#expect(cell.accessories.isEmpty)
		#expect(cell.accessibilityTraits == .button)
		#expect(!normal.isSelectable && normal.hasTrailingMenu && normal.allowsSwipeDelete)
		let busy = FavoriteDetailPageController.card(items[0], owned: true, busy: true, selection: selected)
		#expect(!busy.isSelectable)
		let other = FavoriteDetailPageController.card(items[1], owned: false, busy: false, selection: nil)
		#expect(!other.hasTrailingMenu && !other.allowsSwipeDelete)
	}

	private func detailButton(_ id: String, in view: UIView) -> UIButton? {
		if view.accessibilityIdentifier == "favoriteDetail.\(id)" { return view as? UIButton }
		for child in view.subviews {
			if let button = detailButton(id, in: child) { return button }
		}
		return nil
	}

	@Test("Partition updates retain controls and an empty active partition can return to All")
	func favoritePartitionBar() throws {
		let bar = FavoritePartitionBar()
		var tid: Int?
		bar.onSelect = { tid = $0 }
		let values = [FavoritePartitionCount(tid: 42, name: "Music", count: 5)]
		bar.configure(values, selected: 0, enabled: true)
		let music = try #require(detailButton("partition.42", in: bar))
		music.sendActions(for: .touchUpInside)
		#expect(tid == 42)
		bar.configure(values, selected: 42, enabled: false)
		#expect(detailButton("partition.42", in: bar) === music)
		#expect(!music.isEnabled && music.accessibilityTraits.contains(.selected))
		bar.configure([], selected: 42, enabled: true)
		#expect(!bar.isHidden)
		let all = try #require(detailButton("partition.0", in: bar))
		all.sendActions(for: .touchUpInside)
		#expect(tid == 0)
		bar.configure([], selected: 0, enabled: true)
		#expect(bar.isHidden)
	}

	@Test("Selection toolbar admits removal only for unavailable selections and blocks actions while busy")
	func favoriteSelectionToolbar() throws {
		let bar = FavoriteSelectionBar()
		bar.frame = CGRect(x: 0, y: 0, width: 320, height: 160)
		bar.update(total: 2, selected: 1, hasPlayable: false, busy: false)
		bar.layoutIfNeeded()
		let remove = try #require(detailButton("remove", in: bar))
		let playable = try ["move", "copy", "later"].map { id in try #require(detailButton(id, in: bar)) }
		#expect(playable.allSatisfy { !$0.isEnabled })
		#expect(remove.isEnabled)
		bar.update(total: 2, selected: 2, hasPlayable: true, busy: false)
		#expect(playable.allSatisfy { $0.isEnabled })
		#expect(detailButton("toggleAll", in: bar)?.configuration?.title == String(localized: "Deselect All"))
		bar.update(total: 2, selected: 2, hasPlayable: true, busy: true)
		#expect(!remove.isEnabled && playable.allSatisfy { !$0.isEnabled })
		#expect(detailButton("organize", in: bar)?.isEnabled == false)
	}

	@Test("Folder states distinguish initial, retry, footer, empty, and incomplete local search")
	func favoriteDetailStates() {
		func state(rows: Bool = false, initial: Bool = false, loading: Bool = false, error: String? = nil,
				   keyword: String? = nil, more: Bool = false) -> LibraryPageState {
			.favoriteDetail(hasRows: rows, initial: initial, loading: loading, error: error, keyword: keyword, canContinue: more)
		}
		#expect(state(initial: true, loading: true) == .skeletons(6))
		#expect(state(error: "retry", keyword: "a") == .failure("retry"))
		#expect(state(rows: true, loading: true) == .content(.loading))
		#expect(state(rows: true, error: "retry").footer == .error(message: "retry", retryTitle: String(localized: "Retry")))
		#expect(state(keyword: "a", more: true) == .continueLoading)
		#expect(state(keyword: "a") == .noResults("a"))
		#expect(state() == .folderEmpty)
	}

	@Test("History updates search live and removes only its own controls")
	func historyNavigation() throws {
		let owner = UIViewController()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		let page = LibraryPageController()
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		var query = "initial"
		func render(paused: Bool) {
			page.configurePage(
				title: "History", query: query, onSearch: { query = $0 },
				toolbar: .history(paused: paused, updating: paused, canClear: !paused, toggle: {}, clear: {}),
				notice: nil, error: nil, clearError: {}
			)
		}
		render(paused: false)
		let item = owner.navigationItem
		let search = try #require(item.searchController)
		#expect(search.searchBar.text == "initial")
		#expect(item.rightBarButtonItems?.count == 2)
		#expect(item.rightBarButtonItems?.allSatisfy { $0.image != nil } == true)
		#expect(item.rightBarButtonItems?.allSatisfy(\.isEnabled) == true)
		search.searchBar.delegate?.searchBar?(search.searchBar, textDidChange: "UP 主")
		#expect(query == "UP 主")
		render(paused: true)
		#expect(item.searchController === search)
		let more = try #require(item.rightBarButtonItems?.first)
		#expect(item.rightBarButtonItems?.last?.isEnabled == false)
		#expect(more.isEnabled)
		let actions = more.menu?.children.compactMap { $0 as? UIAction } ?? []
		#expect(actions.map(\.title) == [String(localized: "Watch Statistics"), String(localized: "Clear History")])
		#expect(actions.last?.attributes.contains(.disabled) == true)
		search.searchBar.delegate?.searchBarCancelButtonClicked?(search.searchBar)
		#expect(query.isEmpty)
		let other = UIBarButtonItem()
		item.rightBarButtonItems?.append(other)
		page.tearDown()
		#expect(item.searchController == nil)
		#expect(item.rightBarButtonItems == [other])
	}

	@Test("Embedded results leave the existing search and buttons alone")
	func embeddedResultsNavigation() {
		let owner = UIViewController()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		let search = UISearchController(searchResultsController: nil)
		let button = UIBarButtonItem()
		owner.navigationItem.searchController = search
		owner.navigationItem.rightBarButtonItem = button
		let page = LibraryPageController()
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		page.tearDown()
		#expect(owner.navigationItem.searchController === search)
		#expect(owner.navigationItem.rightBarButtonItem === button)
	}

	@Test("Watch Later keeps cleanup independent of filtered playback", arguments: [true, false])
	func watchLaterNavigation(hasWatched: Bool) throws {
		let page = LibraryPageController()
		let navigation = UINavigationController(rootViewController: page)
		navigation.loadViewIfNeeded()
		page.configurePage(
			title: "Later", query: "missing", onSearch: { _ in },
			toolbar: .watchLater(canPlay: false, canManage: true, hasWatched: hasWatched,
								 play: {}, removeWatched: {}, clear: {}),
			notice: nil, error: nil, clearError: {}
		)
		let buttons = try #require(page.navigationItem.rightBarButtonItems)
		#expect(buttons.last?.accessibilityIdentifier == "watchLater.playAll")
		#expect(buttons.last?.isEnabled == false)
		#expect(buttons.first?.isEnabled == true)
		let actions = try #require(buttons.first?.menu?.children.compactMap { $0 as? UIAction })
		#expect(actions.first?.attributes.contains(.disabled) == !hasWatched)
		#expect(actions.last?.attributes.contains(.destructive) == true)
		page.tearDown()
	}

	@Test("Folder picker retries loading and submits once, dropping stale success", arguments: [true, false])
	func pickerRetryAndSave(changeAccount: Bool) async throws {
		var attempts = 0
		var submitted: [Int] = []
		var current = true
		var saved = false
		let picker = FavoriteFolderPickerController(
			isCurrent: { current },
			load: {
				attempts += 1
				if attempts == 1 { throw URLError(.notConnectedToInternet) }
				return [.init(id: 0, title: "Invalid"), .init(id: 42, title: "Private", mediaCount: 7, attr: 3)]
			},
			save: { id in
				submitted.append(id)
				if changeAccount { current = false }
			},
			onSaved: { saved = true }
		)
		let navigation = UINavigationController(rootViewController: picker)
		picker.loadViewIfNeeded()
		await picker.work?.value
		let failure = try #require(picker.contentUnavailableConfiguration as? UIContentUnavailableConfiguration)
		let retry = try #require(failure.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		await picker.work?.value
		#expect(picker.contentUnavailableConfiguration == nil)
		#expect(picker.tableView(picker.tableView, numberOfRowsInSection: 0) == 1)
		let path = IndexPath(row: 0, section: 0)
		let cell = picker.tableView(picker.tableView, cellForRowAt: path)
		let content = try #require(cell.contentConfiguration as? UIListContentConfiguration)
		#expect(content.text == "Private")
		#expect(content.image != nil)
		#expect((cell.accessoryView as? UIImageView)?.image != nil)
		picker.tableView(picker.tableView, didSelectRowAt: path)
		picker.tableView(picker.tableView, didSelectRowAt: path)
		#expect(navigation.isModalInPresentation)
		#expect(!picker.tableView.allowsSelection)
		await picker.work?.value
		#expect(submitted == [42])
		#expect(saved == !changeAccount)
		#expect(!navigation.isModalInPresentation)
		#expect(picker.tableView.allowsSelection)
	}

	@Test("Destination picker excludes the source and still offers creation when empty", arguments: [true, false])
	func destinationPicker(hasOtherFolder: Bool) async throws {
		var current = true
		var submitted: [Int] = []
		let picker = FavoriteFolderPickerController(
			title: String(localized: "Move to Folder"),
			destination: .init(sourceID: 42, create: { _, _, _ in throw CancellationError() }),
			isCurrent: { current },
			load: {
				var folders: [FavoriteFolderResult.FavoriteFolder] = [
					.init(id: 0, title: "Invalid"), .init(id: 42, title: "Source"),
				]
				if hasOtherFolder { folders.append(.init(id: 55, title: "Other")) }
				return folders
			},
			save: { id in
				submitted.append(id)
				if submitted.count == 1 { throw CancellationError() }
			}
		)
		picker.loadViewIfNeeded()
		await picker.work?.value
		let table = picker.tableView!
		#expect(picker.title == String(localized: "Move to Folder"))
		#expect(picker.contentUnavailableConfiguration == nil)
		#expect(picker.numberOfSections(in: table) == 2)
		#expect(picker.tableView(table, numberOfRowsInSection: 1) == (hasOtherFolder ? 1 : 0))
		#expect((picker.tableView(table, titleForFooterInSection: 0) == nil) == hasOtherFolder)
		let create = picker.tableView(table, cellForRowAt: .init(row: 0, section: 0))
		#expect(create.accessoryType == .disclosureIndicator)
		picker.useCreatedFolder(.init(id: 42, title: "Source"))
		#expect(picker.work == nil)
		picker.useCreatedFolder(.init(id: 55, title: "New"))
		await picker.work?.value
		#expect(submitted == [55])
		#expect(picker.tableView(table, numberOfRowsInSection: 1) == 1)
		let path = IndexPath(row: 0, section: 1)
		let first = picker.tableView(table, cellForRowAt: path)
		#expect((first.contentConfiguration as? UIListContentConfiguration)?.text == "New")
		picker.tableView(table, didSelectRowAt: path)
		await picker.work?.value
		#expect(submitted == [55, 55])
		current = false
		picker.useCreatedFolder(.init(id: 88, title: "Stale"))
		#expect(picker.work == nil)
		#expect(picker.tableView(table, numberOfRowsInSection: 1) == 1)
	}

	@Test("Detail editor uses the current folder snapshot and prevents double submission")
	func detailEditorSubmission() async throws {
		var submitted = 0
		let editor = FavoriteFolderEditorController(
			mode: .edit(.init(id: 42, title: "  Videos  ", attr: 3, intro: "  Notes\n")),
			isCurrent: { true },
			save: { title, intro, privacy in
				submitted += 1
				#expect(title == "Videos")
				#expect(intro == "Notes")
				#expect(privacy)
				throw CancellationError()
			}
		)
		let navigation = UINavigationController(rootViewController: editor)
		editor.loadViewIfNeeded()
		#expect(editor.prefillTask == nil)
		let action = try #require(editor.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(action)
		UIButton().sendAction(action)
		#expect(navigation.isModalInPresentation)
		await editor.saveTask?.value
		#expect(submitted == 1)
		#expect(!navigation.isModalInPresentation)
		#expect(editor.navigationItem.rightBarButtonItem?.isEnabled == true)
	}

	@Test("Wide iPad folder forms keep the manager and editor in one window and unlock after saving")
	func folderManagerForm() async throws {
		let manager = ManageFavoriteFoldersController(model: FavoritesViewModel())
		guard let window = try await presentTestFolderForm(manager) else { return }
		defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true }
		let form = try #require(manager.navigationController)
		#expect(form.modalPresentationStyle == .formSheet)
		#expect(form.sheetPresentationController?.prefersGrabberVisible != true)
		#expect(form.sheetPresentationController?.detents.contains { $0.identifier == .medium } != true)
		let originalSize = form.preferredContentSize
		let editor = FavoriteFolderEditorController(
			mode: .edit(.init(id: 42, title: "Videos", attr: 3, intro: "")),
			isCurrent: { true }, save: { _, _, _ in nil }
		)
		manager.presentFolderSheet(editor)
		await waitForFolderTransition(form)
		try #require(form.topViewController === editor)
		#expect(form.presentedViewController == nil)
		#expect(form.preferredContentSize.width == originalSize.width)
		#expect(form.preferredContentSize.height < originalSize.height)
		let save = try #require(editor.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(save)
		await editor.saveTask?.value
		await waitForFolderTransition(form)
		#expect(!form.isModalInPresentation)
		#expect(form.topViewController === manager)
		#expect(form.preferredContentSize == originalSize)
	}

	@Test("Creating a destination returns to the picker before submitting once")
	func destinationEditorForm() async throws {
		var submitted: [Int] = []
		let picker = FavoriteFolderPickerController(
			destination: .init(sourceID: 1, create: { title, _, _ in .init(id: 42, title: title) }),
			isCurrent: { true }, load: { [] },
			save: { submitted.append($0); throw CancellationError() }
		)
		guard let window = try await presentTestFolderForm(picker) else { return }
		defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true }
		let form = try #require(picker.navigationController)
		await picker.work?.value
		let path = IndexPath(row: 0, section: 0)
		picker.tableView(picker.tableView, didSelectRowAt: path)
		await waitForFolderTransition(form)
		let editor = try #require(form.topViewController as? FavoriteFolderEditorController)
		let cell = try #require(editor.tableView.cellForRow(at: path))
		let field = try #require(cell.contentView.subviews.compactMap { $0 as? UITextField }.first)
		field.text = "Destination"
		field.sendActions(for: .editingChanged)
		let save = try #require(editor.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(save)
		await editor.saveTask?.value
		await waitForFolderTransition(form)
		await picker.work?.value
		#expect(form.topViewController === picker)
		#expect(submitted == [42])
		#expect(!form.isModalInPresentation)
		#expect(picker.tableView.allowsSelection)
	}

	@Test("Favorites installs chrome on the navigation stack entry, not its embedded child")
	func favoritesNavigationOwner() throws {
		let owner = UIViewController()
		let container = UIViewController()
		let coordinator = AppCoordinator()
		let prepared = LibraryNavigationSearch()
		_ = prepared.controller.searchBar.searchTextField
		coordinator.preparedLibrarySearch = prepared
		let page = FavoritesPageController(coordinator: coordinator)
		#expect(coordinator.preparedLibrarySearch == nil)
		owner.addChild(container)
		owner.view.addSubview(container.view)
		container.didMove(toParent: owner)
		container.addChild(page)
		container.view.addSubview(page.view)
		page.didMove(toParent: container)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		#expect(container.navigationItem.searchController == nil)
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		#expect(page.navigationItem.searchController == nil)
		#expect(owner.navigationItem.searchController === prepared.controller)
		#expect(coordinator.takeLibrarySearch().controller !== prepared.controller)
		#expect(owner.navigationItem.preferredSearchBarPlacement == .stacked)
		#expect(owner.definesPresentationContext)
		#expect(owner.navigationItem.rightBarButtonItems?.count == 2)
		let other = UIBarButtonItem()
		owner.navigationItem.rightBarButtonItems?.append(other)
		page.tearDown()
		#expect(owner.navigationItem.searchController == nil)
		#expect(owner.navigationItem.rightBarButtonItems == [other])
	}

	@Test("Create validates trimmed titles, and default folders omit the privacy switch")
	func favoriteEditorFields() throws {
		let model = FavoritesViewModel()
		let editor = FavoriteFolderEditorController(mode: .create, model: model)
		editor.loadViewIfNeeded()
		#expect(editor.numberOfSections(in: editor.tableView) == 2)
		let cell = editor.tableView(editor.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
		let field = try #require(cell.contentView.subviews.compactMap { $0 as? UITextField }.first)
		let save = try #require(editor.navigationItem.rightBarButtonItem)
		#expect(!save.isEnabled)
		field.text = "   \n"
		field.sendActions(for: .editingChanged)
		#expect(!save.isEnabled)
		field.text = "  New  "
		field.sendActions(for: .editingChanged)
		#expect(save.isEnabled)
		let edit = FavoriteFolderEditorController(
			mode: .edit(.init(id: 1, title: "Default", attr: 1, intro: "")), model: model
		)
		edit.loadViewIfNeeded()
		#expect(edit.numberOfSections(in: edit.tableView) == 1)
		#expect(edit.prefillTask == nil)
	}

	@Test("Late description prefill respects typing and dismissal", arguments: ["empty", "typed", "dismissed"])
	func favoriteEditorPrefill(scenario: String) async throws {
		let editor = FavoriteFolderEditorController(
			mode: .edit(.init(id: 42, title: "Videos", attr: 2)), model: FavoritesViewModel(),
			fetchIntro: { id in
				#expect(id == 42)
				return "server"
			}
		)
		editor.loadViewIfNeeded()
		#expect(editor.navigationItem.rightBarButtonItem?.isEnabled == false)
		let cell = editor.tableView(editor.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
		let intro = try #require(cell.contentView.subviews.compactMap { $0 as? UITextView }.first)
		if scenario == "typed" {
			intro.text = "draft"
			editor.textViewDidChange(intro)
		} else if scenario == "dismissed" {
			editor.beginAppearanceTransition(true, animated: false)
			editor.endAppearanceTransition()
			editor.beginAppearanceTransition(false, animated: false)
			editor.endAppearanceTransition()
		}
		await editor.prefillTask?.value
		#expect(intro.text == (scenario == "typed" ? "draft" : scenario == "empty" ? "server" : ""))
		#expect(editor.navigationItem.rightBarButtonItem?.isEnabled == (scenario != "dismissed"))
	}

	@Test("A missing description blocks saving until retry confirms an empty description")
	func favoriteEditorMissingIntro() async throws {
		var attempts = 0
		var submitted: [String] = []
		let editor = FavoriteFolderEditorController(
			mode: .edit(.init(id: 42, title: "Videos", attr: 2)),
			isCurrent: { true },
			fetchIntro: { _ in
				attempts += 1
				return attempts == 1 ? nil : ""
			},
			save: { _, intro, _ in
				submitted.append(intro)
				throw CancellationError()
			}
		)
		editor.loadViewIfNeeded()
		let save = try #require(editor.navigationItem.rightBarButtonItem)
		await editor.prefillTask?.value
		#expect(!save.isEnabled)
		let retry = try #require(editor.navigationItem.rightBarButtonItem?.primaryAction)
		#expect(retry.title == String(localized: "Retry"))
		UIButton().sendAction(retry)
		await editor.prefillTask?.value
		#expect(attempts == 2)
		#expect(save.isEnabled)
		let submit = try #require(save.primaryAction)
		UIButton().sendAction(submit)
		await editor.saveTask?.value
		#expect(submitted == [""])
	}

	@Test("A failed prefill offers retry instead of sending a blank description")
	func favoriteEditorFailedPrefill() async throws {
		let editor = FavoriteFolderEditorController(
			mode: .edit(.init(id: 42, title: "Videos", attr: 2)), model: FavoritesViewModel(),
			fetchIntro: { _ in throw URLError(.notConnectedToInternet) }
		)
		editor.loadViewIfNeeded()
		let save = try #require(editor.navigationItem.rightBarButtonItem)
		await editor.prefillTask?.value
		#expect(!save.isEnabled)
		#expect(editor.navigationItem.rightBarButtonItem?.title == String(localized: "Retry"))
	}

	@Test("Reorder publishes to the parent before dismissal and supersedes an older reload")
	func favoriteFolderOrder() async throws {
		let model = FavoritesViewModel(resolveOwner: { 42 })
		let initial: [FavoriteFolderResult.FavoriteFolder] = [.init(id: 1, title: "A"), .init(id: 2, title: "B")]
		await model.reloadFolders { _ in initial }
		let manager = ManageFavoriteFoldersController(model: model)
		manager.loadViewIfNeeded()
		#expect(manager.collectionView.numberOfItems(inSection: 0) == 2)
		await model.reloadFolders { _ in
			try await model.performSortFolders(ids: [2, 1]) { ids in
				#expect(ids == [2, 1])
				#expect(model.isMutating)
			}
			return initial
		}
		#expect(!model.isMutating)
		#expect(model.folderRows.map(\.folder.id) == [2, 1])
		do {
			try await model.performSortFolders(ids: [1, 2]) { _ in throw URLError(.notConnectedToInternet) }
			Issue.record("Expected the failed sort to throw")
		} catch {
			#expect(!model.isMutating)
			#expect(model.folders.map(\.id) == [2, 1])
		}
	}

	@Test func favoriteOwnerRequiresAValidAndConsistentSession() async throws {
		let restored = LibraryReadSession(accountID: nil, cookieID: "42", hasSession: true)
		let owner = try await restored.favoriteOwner { SessionIdentity(isLogin: true, mid: 42) }
		let endpoint = try UserAPI.favoritesEndpoint(mid: owner)
		#expect(endpoint.params == ["up_mid": "42"])
		#expect(throws: BiliError.self) { try UserAPI.favoritesEndpoint(mid: 0) }
		let current = LibraryReadSession(accountID: "42", cookieID: "42", hasSession: true)
		let fast = try await current.favoriteOwner { throw CancellationError() }
		#expect(fast == 42)
		for session in [
			LibraryReadSession(accountID: "42", cookieID: "42", hasSession: false),
			LibraryReadSession(accountID: "42", cookieID: "7", hasSession: true),
			LibraryReadSession(accountID: "0", cookieID: "7", hasSession: true)
		] {
			await #expect(throws: BiliError.self) {
				try await session.favoriteOwner { SessionIdentity(isLogin: true, mid: 42) }
			}
		}
	}

	@Test func favoritesRequireLoginWithoutRequestingInvalidOwner() async {
		let model = FavoritesViewModel(resolveOwner: { throw BiliError.authRequired })
		await model.reloadFolders { _ in
			Issue.record("A signed-out request must not hit the folders endpoint")
			return []
		}
		#expect(model.needsLogin && model.loadError == nil)
		let active = FavoritesViewModel(resolveOwner: { 42 })
		await active.reloadFolders { _ in throw BiliError.apiError(code: -400, message: "Invalid input") }
		#expect(!active.needsLogin && active.loadError != nil)
		await active.reloadFolders { _ in throw BiliError.apiError(code: -101, message: "Expired") }
		#expect(active.needsLogin && active.loadError == nil)
	}

	@Test func watchLaterOffersLoginForExpiredSessions() async throws {
		let coordinator = AppCoordinator()
		let source = WatchLaterPage(coordinator: coordinator) {
			throw BiliError.apiError(code: -101, message: "Expired")
		}
		await source.loadOnAppearance()
		let page = source.page
		#expect(page.state == .loginRequired)
		let feedback = try #require(page.state.configuration(traits: UITraitCollection(), onAction: page.onRetry))
		#expect(feedback.button.title == String(localized: "Log In"))
		let login = try #require(feedback.buttonProperties.primaryAction)
		UIButton().sendAction(login)
		#expect(coordinator.loginPresentation != nil)
	}

	@Test("Favorites folders share skeleton, failure, and tab-specific empty states")
	func favoritesStates() throws {
		#expect(
			LibraryPageState.favorites(
				tab: .created, isEmpty: true, initial: true, error: nil
			) == .skeletons(4)
		)
		#expect(
			LibraryPageState.favorites(
				tab: .created, isEmpty: true, initial: false, error: nil
			) == .folders(.created)
		)
		#expect(
			LibraryPageState.favorites(
				tab: .collected, isEmpty: true, initial: false, error: nil
			) == .folders(.collected)
		)

		let failure = LibraryPageState.favorites(
			tab: .created, isEmpty: true, initial: false, error: "offline"
		)
		guard case .failure(let message) = failure else {
			Issue.record("Expected a shared failure state")
			return
		}
		#expect(message == "offline")
	}

	@Test("Favorite search uses skeletons, search empty state, and feed footer states")
	func favoriteSearchStates() {
		#expect(
			LibraryPageState.favoriteSearch(
				keyword: "swift", isEmpty: true, initial: true, loadingMore: false, error: nil
			) == .skeletons(6)
		)
		#expect(
			LibraryPageState.favoriteSearch(
				keyword: "swift", isEmpty: true, initial: false, loadingMore: false, error: nil
			) == .noResults("swift")
		)
		#expect(
			LibraryPageState.favoriteSearch(
				keyword: "swift", isEmpty: false, initial: false, loadingMore: true, error: nil
			) == .content(.loading)
		)

		let error = LibraryPageState.favoriteSearch(
			keyword: "swift", isEmpty: false, initial: false, loadingMore: false, error: "timeout"
		)
		guard case .content(.error(let message, let retryTitle)) = error else {
			Issue.record("Expected a feed footer error")
			return
		}
		#expect(message == "timeout")
		#expect(retryTitle == String(localized: "Retry"))
	}

	@Test("History distinguishes initial loading, filtered no results, continuation, and empty")
	func historyStates() {
		#expect(
			LibraryPageState.history(
				hasItems: false, hasVisibleItems: false, query: "",
				loaded: false, loading: true, hasMore: true, error: nil
			) == .skeletons(6)
		)
		#expect(
			LibraryPageState.history(
				hasItems: true, hasVisibleItems: false, query: "missing",
				loaded: true, loading: false, hasMore: false, error: nil
			) == .noResults("missing")
		)
		#expect(
			LibraryPageState.history(
				hasItems: false, hasVisibleItems: false, query: "",
				loaded: true, loading: false, hasMore: true, error: nil
			) == .continueLoading
		)
		#expect(
			LibraryPageState.history(
				hasItems: false, hasVisibleItems: false, query: "",
				loaded: true, loading: false, hasMore: false, error: nil
			) == .historyEmpty
		)

		let error = LibraryPageState.history(
			hasItems: true, hasVisibleItems: true, query: "",
			loaded: true, loading: false, hasMore: true, error: "page failed"
		)
		guard case .content(.error(let message, _)) = error else {
			Issue.record("Expected a content-preserving history footer error")
			return
		}
		#expect(message == "page failed")
	}

	@Test("Watch Later keeps empty and search states in the shared feedback layer")
	func watchLaterStates() {
		#expect(
			LibraryPageState.watchLater(
				hasItems: false, hasVisibleItems: false, query: "",
				loaded: false, busy: true, error: nil
			) == .skeletons(6)
		)
		#expect(
			LibraryPageState.watchLater(
				hasItems: false, hasVisibleItems: false, query: "",
				loaded: true, busy: false, error: nil
			) == .watchLaterEmpty
		)
		#expect(
			LibraryPageState.watchLater(
				hasItems: true, hasVisibleItems: false, query: "missing",
				loaded: true, busy: false, error: nil
			) == .noResults("missing")
		)

		let error = LibraryPageState.watchLater(
			hasItems: true, hasVisibleItems: true, query: "",
			loaded: true, busy: false, error: "network"
		)
		guard case .content(.error(let message, _)) = error else {
			Issue.record("Expected a content-preserving Watch Later footer error")
			return
		}
		#expect(message == "network")
	}

	@Test("Shared feedback exposes retry action and clears itself for feed content")
	func feedbackConfiguration() throws {
		var retries = 0
		let failure = try #require(
			LibraryPageState.failure("server")
				.configuration(traits: UITraitCollection(), onAction: { retries += 1 })
		)
		#expect(failure.text == String(localized: "Load Failed"))
		#expect(failure.secondaryText == "server")
		#expect(failure.button.title == String(localized: "Retry"))
		let action = try #require(failure.buttonProperties.primaryAction)
		UIButton().sendAction(action)
		#expect(retries == 1)

		#expect(
			LibraryPageState.content(.none)
				.configuration(traits: UITraitCollection(), onAction: {}) == nil
		)
	}

	private func shelfPreviews() throws -> [FavoriteContentResult.FavoriteMedia] {
		let data = Data(#"[{"id":1,"type":2,"title":"A","upper":{"name":"U"}},{"id":2,"type":2,"title":"B","upper":{"name":"U"}},{"id":3,"type":2,"title":"C","upper":{"name":"U"}}]"#.utf8)
		return try JSONDecoder().decode([FavoriteContentResult.FavoriteMedia].self, from: data)
	}

	@Test("Favorites shelves keep one height through loading, failure and arrival; profile shelves stay compact")
	func favoriteShelfHeightIgnoresPreviewOutcome() throws {
		let items = try shelfPreviews()
		let cover = CoverPresentation(aspect: .sixteenByNine, display: .fill)
		func height(_ row: FavoriteFolderRowData, reserves: Bool) -> CGFloat {
			let cell = FavoriteFolderShelfCell(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
			cell.configure(row: row, containerWidth: 390, coverPresentation: cover, onOpenFolder: {},
						   onSelectVideo: { _ in }, onRetryPreview: {}, reservesShelfHeight: reserves)
			return cell.contentView.systemLayoutSizeFitting(CGSize(width: 390, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
		}
		let folder = FavoriteFolderResult.FavoriteFolder(id: 1, title: "Folder", mediaCount: 3)
		let loading = FavoriteFolderRowData(folder: folder, previews: [], isPreviewLoaded: false)
		let failed = FavoriteFolderRowData(folder: folder, previews: [], isPreviewLoaded: false, isPreviewFailed: true)
		let loaded = FavoriteFolderRowData(folder: folder, previews: items, isPreviewLoaded: true)
		let reserved = height(loading, reserves: true)
		#expect(abs(height(failed, reserves: true) - reserved) < 0.5)
		#expect(abs(height(loaded, reserves: true) - reserved) < 0.5)
		let empty = FavoriteFolderResult.FavoriteFolder(id: 2, title: "Empty", mediaCount: 0)
		let emptyLoading = height(.init(folder: empty, previews: [], isPreviewLoaded: false), reserves: true)
		#expect(abs(emptyLoading - height(.init(folder: empty, previews: [], isPreviewLoaded: true), reserves: true)) < 0.5)
		#expect(emptyLoading < reserved)
		#expect(height(failed, reserves: false) < height(loading, reserves: false))
	}

	@Test("A preview arrival reconfigures only its own folder and leaves every row in place")
	func favoritePreviewArrivalTouchesOneFolder() async throws {
		let items = try shelfPreviews()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 1200)
		let controller = FavoritesCollectionViewController()
		let navigation = UINavigationController(rootViewController: controller)
		window.rootViewController = navigation
		window.isHidden = false
		defer { controller.tearDown(); window.isHidden = true }
		func update(_ rows: [FavoriteFolderRowData]) {
			controller.update(FavoritesCollectionConfig(
				rows: rows, placeholderCount: 0, placeholderLabel: "", isMutating: false, previewGeneration: 0,
				coverPresentation: .init(aspect: .sixteenByNine, display: .fill), onNeedPreview: { _ in },
				onRetryPreview: { _ in }, onNearEnd: nil, onOpenFolder: { _ in }, onSelectVideo: { _ in },
				onRequestEdit: nil, onRequestUnsubscribe: nil, onRequestDelete: { _ in }
			))
		}
		// Exercise real list layout with both visible and hidden lock symbols.
		let folders = (1...3).map {
			FavoriteFolderResult.FavoriteFolder(id: $0, title: "Folder \($0)", mediaCount: 3, attr: $0 % 2)
		}
		var rows = folders.map { FavoriteFolderRowData(folder: $0, previews: [], isPreviewLoaded: false) }
		update(rows)
		window.layoutIfNeeded()
		let collection = controller.collectionView
		let paths = (0..<3).map { IndexPath(item: $0, section: 0) }
		func header(_ path: IndexPath) throws -> UIButton {
			let cell = try #require(collection.cellForItem(at: path))
			return try #require(cell.contentView.subviews.compactMap { $0 as? UIButton }.first)
		}
		let frames = paths.map { collection.cellForItem(at: $0)?.frame }
		#expect(frames.allSatisfy { $0 != nil })
		for path in paths {
			let button = try header(path)
			#expect(controller.actionAnchor(for: folders[path.item].id) === button)
		}
		#expect(controller.actionAnchor(for: -1) == nil)
		for (index, row) in [
			(1, FavoriteFolderRowData(folder: folders[1], previews: items, isPreviewLoaded: true)),
			(2, FavoriteFolderRowData(folder: folders[2], previews: [], isPreviewLoaded: false, isPreviewFailed: true)),
		] {
			for path in paths { try header(path).accessibilityLabel = "untouched" }
			rows[index] = row
			update(rows)
			collection.layoutIfNeeded()
			for path in paths {
				let label = try header(path).accessibilityLabel
				#expect((label == "untouched") == (path.item != index))
			}
			window.layoutIfNeeded()
			#expect(paths.map { collection.cellForItem(at: $0)?.frame } == frames)
		}

		await Task.yield()
		let first = try header(paths[0])
		let label = folders[0].title
		navigation.pushViewController(UIViewController(), animated: false)
		window.layoutIfNeeded()
		#expect(controller.view.window == nil)
		first.accessibilityLabel = "covered"
		controller.traitsDidChange()
		try await Task.sleep(for: .milliseconds(30))
		#expect(first.accessibilityLabel == "covered")
		navigation.popViewController(animated: false)
		window.layoutIfNeeded()
		for _ in 0..<50 where first.accessibilityLabel == "covered" {
			try await Task.sleep(for: .milliseconds(10))
		}
		let restored = try header(paths[0])
		#expect(restored.accessibilityLabel?.contains(label) == true)
	}

	@Test("Swipe-enabled library list keeps pagination footer below items instead of pinning over visible rows")
	func swipeHistoryListFooterIsNotPinnedOverRows() throws {
		let feed = MineLibraryRowFeedController()
		defer { feed.tearDown() }
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		window.rootViewController = feed
		window.makeKeyAndVisible()
		let items = (0..<12).map { index in
			MineLibraryCardItem(
				id: .string("row-\(index)"),
				title: "History Item \(index)",
				sources: VideoCoverSources(widescreen: ""),
				duration: 180,
				subtitle: "Creator \(index)",
				footer: .text("1h ago"),
				allowsSwipeDelete: true,
				swipeDeleteTitle: "Delete"
			)
		}
		feed.updateSectioned(MineLibrarySectionedFeedConfig(
			sections: [MineLibraryRowSection(id: "history", title: nil, items: items)],
			placeholderCount: 0,
			placeholderLabel: "",
			footerState: .loading,
			coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
			onNearEndAppear: nil,
			onFooterAction: nil,
			onSelectItem: { _ in },
			makeTrailingMenu: nil,
			makeContextMenu: nil,
			onSwipeDelete: { _ in }
		))
		window.layoutIfNeeded()
		feed.collectionView.layoutIfNeeded()

		let lastItemPath = IndexPath(item: items.count - 1, section: 0)
		let lastItemAttributes = try #require(feed.collectionView.layoutAttributesForItem(at: lastItemPath))
		let footerAttributes = try #require(feed.collectionView.layoutAttributesForSupplementaryElement(
			ofKind: UICollectionView.elementKindSectionFooter,
			at: IndexPath(item: 0, section: 0)
		))
		#expect(footerAttributes.frame.minY >= lastItemAttributes.frame.maxY - 1)
		window.isHidden = true
	}
}

import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite(.serialized)
struct DynamicsPageTests {
	@Test func removingPostAboveViewportKeepsCurrentCardInPlace() throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		defer { feed.tearDown() }
		let cv = feed.collectionView
		let ids = Array(1...180)
		try update(feed, ids: ids, revision: 1, header: peopleHeader(selectedMID: nil))
		cv.contentOffset.y = feed.restingTopContentOffsetY + 900
		cv.layoutIfNeeded()
		let anchor = try readingAnchor(feed, section: 1)
		try #require(anchor.item > 1)
		try update(feed, ids: Array(ids.dropFirst()), revision: 2, header: peopleHeader(selectedMID: nil))
		let frame = try #require(cv.layoutAttributesForItem(at: IndexPath(item: anchor.item - 1, section: 1)))
		#expect(abs(frame.frame.minY - cv.contentOffset.y - anchor.distance) < 1)
		try update(feed, ids: Array(ids.dropFirst(2)), revision: 3, header: peopleHeader(selectedMID: nil), groupID: 42)
		#expect(abs(cv.contentOffset.y - feed.restingTopContentOffsetY) < 1)
	}


	@Test func authorPrecedesMediaAndText() throws {
		let items = try feedItems([1, 2, 3, 4], publishedAt: 1_798_110_000)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		for style in [UIUserInterfaceStyle.light, .dark] {
			let window = UIWindow(windowScene: scene)
			window.overrideUserInterfaceStyle = style
			let owner = UIViewController()
			window.rootViewController = owner
			window.isHidden = false
			defer { window.isHidden = true }
			let sample = UIView()
			owner.view.addSubview(sample)
			sample.updateTraitsIfNeeded()
			try #require(sample.traitCollection.userInterfaceStyle == style)
			sample.backgroundColor = .systemBackground
			let columns = DynamicsWaterfallCollectionLayout.columns(width: 390, division: nil, accessibility: false)
			var y: CGFloat = 8
			for (i, item) in items.enumerated() {
				let media = i == 0
				let summary = DynamicsWaterfallSummary(
					postID: item.idStr, primaryTarget: .post, coverURL: media ? "" : nil,
					coverAspectRatio: 0.7, topBadge: media ? .photoCount(3) : nil,
					bottomDuration: nil, repostHeader: nil, headlineText: media ? "山里的第一场雪" : nil,
					bodyText: ["周末的徒步记录", "明晚八点见！", "最近在整理旅行照片，发现好多当时没注意到的小细节。你们会怎么整理相册？", "刚下过雨，今天的晚霞特别漂亮。"][i],
					pollTitle: nil, authorName: ["山间来信", "小岛日记", "阿远", "云边"][i],
					authorFace: nil, authorMID: 1, fallbackLikeCount: 32, fallbackLiked: false, commentCount: 0)
				let cell = UIKitDynamicWaterfallCardCell(frame: .zero)
				sample.addSubview(cell)
				cell.updateTraitsIfNeeded()
				let frames = DynamicsWaterfallMetrics.computeLayout(summary: summary, columnWidth: columns.width, traits: cell.traitCollection)
				#expect(frames.authorFrame.maxY <= frames.coverFrame.minY)
				#expect(frames.bodyFrame.minY >= frames.coverFrame.maxY)
				#expect(frames.bodyFrame.maxY <= frames.totalHeight)
				cell.frame = CGRect(x: columns.origins[0], y: y, width: columns.width, height: frames.totalHeight)
				cell.configure(item: item, summary: summary, frames: frames, columnWidth: columns.width,
							   interactionStore: nil, actions: .init())
				cell.layoutIfNeeded()
				y = cell.frame.maxY + DynamicsWaterfallCollectionLayout.rowSpacing
			}
			sample.frame = CGRect(x: 0, y: 0, width: 390, height: y)
			sample.layoutIfNeeded()
			let format = UIGraphicsImageRendererFormat()
			format.scale = 1
			let image = UIGraphicsImageRenderer(bounds: sample.bounds, format: format).pngData {
				sample.layer.render(in: $0.cgContext)
			}
			Attachment.record(image, named: style == .dark ? "Dynamics-Dark.png" : "Dynamics-Light.png")
		}
	}

	@Test func compactFeedKeepsOneReadingColumn() {
		for width: CGFloat in [358, 390, 466, 620] {
			let columns = DynamicsWaterfallCollectionLayout.columns(width: width, division: nil, accessibility: false)
			#expect(columns.origins == [16])
			#expect(columns.width == width - 32)
		}
	}

	@Test func partialWindowUsesWiderPaneOnly() {
		for x in [76, 420] {
			let fold = CGRect(x: CGFloat(x), y: 0, width: 24, height: 640)
			for accessibility in [false, true] {
				let columns = DynamicsWaterfallCollectionLayout.columns(width: 520, division: fold, accessibility: accessibility)
				#expect(columns.origins.count == 1)
				for origin in columns.origins {
					#expect(origin >= 10 && origin + columns.width <= 510)
					#expect(origin + columns.width <= fold.minX || origin >= fold.maxX)
				}
			}
		}
	}

	@Test func waterfallKeepsCardsOnEitherSideOfDivision() {
		let fold = CGRect(x: 438, y: 0, width: 24, height: 680)
		for accessibility in [false, true] {
			let columns = DynamicsWaterfallCollectionLayout.columns(width: 920, division: fold, accessibility: accessibility)
			#expect(columns.origins.count == 2)
			for x in columns.origins {
				#expect(x + columns.width <= fold.minX || x >= fold.maxX)
				#expect(x >= 12 && x + columns.width <= 908)
			}
		}
	}

	private let first = RelationTag(tagid: 1, name: String(repeating: "Group", count: 16), count: 10)
	private let second = RelationTag(tagid: 2, name: "Other", count: 1)

	private func render(_ page: DynamicsPageController, _ tab: DynamicsPrimaryTab, compact: Bool = true, reduceTransparency: Bool = true) {
		page.render(.init(
			activeTab: tab, showsCompose: compact, tags: tab == .all ? [first, second] : [],
			selectedTag: first, loading: false, showsSort: tab == .all,
			onSelectTab: { _ in }, onSelectGroup: { _ in }, onCompose: {}
		), accent: .systemPink, reduceTransparency: reduceTransparency)
		page.view.layoutIfNeeded()
	}

	@Test func dynamicsFeedTopFadeFollowsReduceTransparency() throws {
		let page = DynamicsPageController()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		render(page, .all, compact: true, reduceTransparency: false)
		let feed = try #require(page.activeFeed)
		let fade = try #require(feed.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
		#expect(fade.frame.height == ScrollTopFade.maxHeight && fade.opacity == 0)
		feed.collectionView.contentOffset.y = ScrollTopFade.maxHeight - feed.collectionView.adjustedContentInset.top
		#expect(abs(fade.opacity - 1) < 0.01)
		render(page, .all, compact: true, reduceTransparency: true)
		#expect(fade.superlayer == nil)
	}

	@Test func navigationComposeFollowsWidthAndAccount() throws {
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		nav.loadViewIfNeeded()
		let page = DynamicsPageController()
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		let model = DynamicsViewModel()
		let picker = DynamicsFollowingPickerState(recent: .init(), following: .init(), selectedMID: nil)
		let session = DynamicsPageAccount(loggedIn: true, generation: UUID(), revision: 1)
		page.updateAccount(session, model: model, picker: picker)
		render(page, .all, compact: false)
		let button = try #require(owner.navigationItem.rightBarButtonItem)
		#expect(owner.navigationItem.rightBarButtonItems?.count == 2)
		#expect(page.navigationItem.rightBarButtonItem == nil)
		render(page, .all)
		#expect(owner.navigationItem.rightBarButtonItem == nil)
		render(page, .article, compact: false)
		#expect(owner.navigationItem.rightBarButtonItem === button)
		#expect(owner.navigationItem.rightBarButtonItems?.count == 1)
		page.updateAccount(.init(loggedIn: false, generation: UUID(), revision: 2), model: model, picker: picker)
		render(page, .article, compact: false)
		#expect(owner.navigationItem.rightBarButtonItem == nil)
		page.updateAccount(session, model: model, picker: picker)
		render(page, .all, compact: false)
		let unrelated = UIBarButtonItem()
		owner.navigationItem.rightBarButtonItem = unrelated
		page.tearDown()
		#expect(owner.navigationItem.rightBarButtonItem === unrelated)
	}

	@Test func switchingRetainsScrollAndRestrictsInteraction() throws {
		let page = DynamicsPageController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		page.applyHostEnvironment(.init(isTabSelected: true, scrollToTopTick: 2))
		render(page, .all)
		let all = try #require(page.activeFeed)
		#expect(page.children.count == 1)
		let items = try (1...30).map { id in
			try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"\(id)","modules":{"module_author":{"mid":1,"name":"A"},
			"module_dynamic":{"desc":{"text":"Post \(id)"}}}}
			""".utf8))
		}
		all.update(
			snapshot: .init(items: items, itemsRevision: 1,
							peopleHeader: nil, feedback: .none, showsPaginationSpinner: false, placeholderCount: 0),
			interactionStore: MomentInteractionStore(logTag: "DynamicsPageTests"),
			actions: .init(
				onRefresh: { false }, onNearEndAppear: {}, onOpenPost: { _ in }, onOpenProfile: { _ in },
				onOpenVideo: { _ in }, onOpenArticle: { _ in }, onOpenLiveRoom: { _ in }, onImageTap: { _ in },
				onRepost: { _ in }, onComment: { _ in }, onLike: { _ in },
				peopleHeaderActions: .init(onSelectAll: {}, onSelect: { _ in }, onMore: {}, onLoadMore: {}, onRetry: {}),
				onRetry: {}, onSignIn: {}
			), onOpenURL: { _ in }
		)
		all.collectionView.layoutIfNeeded()
		try #require(all.collectionView.contentSize.height > all.collectionView.bounds.height + 210)
		all.collectionView.contentOffset.y = 210
		render(page, .article)
		let article = try #require(page.activeFeed)
		#expect(article !== all)
		#expect(!all.collectionView.scrollsToTop && article.collectionView.scrollsToTop)
		#expect(all.view.accessibilityElementsHidden && !all.view.isUserInteractionEnabled)
		#expect(!article.view.accessibilityElementsHidden && article.view.isUserInteractionEnabled)
		page.applyHostEnvironment(.init(isTabSelected: true, scrollToTopTick: 3))
		render(page, .article)
		render(page, .all)
		#expect(page.children.count == 2)
		#expect(page.activeFeed === all)
		#expect(all.collectionView.contentOffset.y == 210)
		page.applyHostEnvironment(.init(isTabSelected: false, scrollToTopTick: 3))
		render(page, .all)
		#expect(!all.collectionView.scrollsToTop && !article.collectionView.scrollsToTop)
		page.tearDown()
		#expect(page.children.isEmpty && page.activeFeed == nil)
	}

	@Test func phoneComposeRemainsInlineAcrossFold() {
		#expect(DynamicsPageHeader.inlineCompose(idiom: .phone, regular: false))
		#expect(DynamicsPageHeader.inlineCompose(idiom: .phone, regular: true))
		#expect(DynamicsPageHeader.inlineCompose(idiom: .pad, regular: false))
		#expect(!DynamicsPageHeader.inlineCompose(idiom: .pad, regular: true))
	}

	@Test func narrowHeaderKeepsControlsReachable() throws {
		let page = DynamicsPageController()
		page.view.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
		render(page, .all)
		let row = try #require(page.view.subviews.compactMap { $0 as? UIStackView }.first)
		let compose = try #require(row.arrangedSubviews.first { $0.accessibilityIdentifier == "dynamics.compose" })
		let filter = try #require(row.arrangedSubviews.first { $0.accessibilityIdentifier == "dynamics.filter" } as? UIButton)
		#expect(compose.frame.width >= 44 && compose.frame.maxX <= row.bounds.width)
		#expect(compose.frame.height >= 44 && filter.frame.height >= 44)
		#expect(filter.frame.width == filter.frame.height && !filter.frame.intersects(compose.frame))
		#expect(filter.menu?.children.count == 2)
		let menu = filter.menu
		render(page, .all)
		#expect(filter.menu === menu)
		#expect((row.arrangedSubviews.first?.frame.width ?? 0) > 80)
		#expect((page.activeFeed?.view.frame.height ?? 0) > 0)
		render(page, .article, compact: false)
		#expect(compose.isHidden && filter.isHidden)
		page.tearDown()
	}

	@Test func newerGroupWinsEvenWhenPreviousRequestFinishesLast() async {
		let store = DynamicsFollowGroupStore()
		var updates: [Set<Int>?] = []
		await store.selectTag(first, fetch: { _, _ in
			await store.selectTag(second, fetch: { _, _ in [22] }) { updates.append($0) }
			return [11]
		}) { updates.append($0) }
		#expect(updates == [Set([22])])
		#expect(store.selectedTag?.tagid == second.tagid)
		#expect(!store.isLoadingMembers)
		await store.selectTag(first, fetch: { _, _ in
			store.reset()
			return [11]
		}) { updates.append($0) }
		#expect(updates.count == 1 && store.selectedTag == nil)
	}

	@Test func failedSecondPageDoesNotCommitPartialMembers() async {
		let store = DynamicsFollowGroupStore()
		var visible: Set<Int>?
		await store.selectTag(second, fetch: { _, _ in [22] }) { visible = $0 }
		await store.selectTag(first, fetch: { _, page in
			if page == 1 { return Array(0..<50) }
			throw URLError(.timedOut)
		}) { visible = $0 }
		#expect(visible == [22] && store.selectedTag?.tagid == second.tagid)
		await store.selectTag(first, fetch: { _, _ in [42] }) { visible = $0 }
		#expect(visible == [42])
		await store.selectTag(nil) { visible = $0 }
		#expect(visible == nil && !store.isLoadingMembers)
	}

	// MARK: - Waterfall layout incremental prepare

	private func waterfallWindow() throws -> UIWindow {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		window.isHidden = false
		return window
	}

	private func makeWaterfall(
		_ model: WaterfallTestModel, in window: UIWindow, width: CGFloat = 390
	) -> WaterfallTestHarness {
		let layout = DynamicsWaterfallCollectionLayout()
		layout.provider = DynamicsWaterfallCollectionLayout.MetricsProvider(
			sectionIdentifier: { section in
				model.sections.indices.contains(section) ? model.sections[section].kind : nil
			},
			peopleHeaderHeight: { model.headerHeight },
			itemHeight: { indexPath, _ in model.height(model.ids[indexPath.item]) },
			itemsIdentity: {
				DynamicsWaterfallCollectionLayout.MetricsProvider.ItemsIdentity(ids: model.ids, heightEpoch: model.epoch)
			},
			itemHeightForID: { id, _ in model.height(id) },
			skeletonHeight: { _, _ in 200 },
			feedbackHeight: { _ in 300 }
		)
		let collectionView = UICollectionView(
			frame: CGRect(x: 0, y: 0, width: width, height: 800), collectionViewLayout: layout
		)
		collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
		let dataSource = WaterfallTestDataSource(model: model)
		collectionView.dataSource = dataSource
		window.addSubview(collectionView)
		collectionView.reloadData()
		collectionView.layoutIfNeeded()
		return WaterfallTestHarness(collectionView: collectionView, layout: layout, dataSource: dataSource)
	}

	private func waterfallFrames(_ harness: WaterfallTestHarness) -> [CGRect?] {
		let cv = harness.collectionView
		return (0..<cv.numberOfSections).flatMap { section in
			(0..<cv.numberOfItems(inSection: section)).map {
				harness.layout.layoutAttributesForItem(at: IndexPath(item: $0, section: section))?.frame
			}
		}
	}

	private func visibleIndexPaths(_ harness: WaterfallTestHarness) -> [IndexPath] {
		let size = harness.layout.collectionViewContentSize
		let all = harness.layout.layoutAttributesForElements(in: CGRect(origin: .zero, size: size)) ?? []
		return all.map(\.indexPath).sorted()
	}

	/// Compares the live layout with a brand new layout prepared from scratch for the same model.
	private func expectMatchesFullRebuild(
		_ harness: WaterfallTestHarness, _ model: WaterfallTestModel, in window: UIWindow
	) {
		let reference = makeWaterfall(model, in: window, width: harness.collectionView.bounds.width)
		defer { reference.collectionView.removeFromSuperview() }
		#expect(!reference.layout.lastPrepareWasIncremental)
		#expect(waterfallFrames(harness) == waterfallFrames(reference))
		#expect(harness.layout.collectionViewContentSize == reference.layout.collectionViewContentSize)
		#expect(visibleIndexPaths(harness) == visibleIndexPaths(reference))
	}

	@Test func waterfallAppendLaysOutOnlyTheTailAndMatchesFullRebuild() throws {
		let window = try waterfallWindow()
		let model = WaterfallTestModel(count: 20)
		model.hasHeader = true
		model.hasFooter = true
		let harness = makeWaterfall(model, in: window)
		let before = waterfallFrames(harness)
		let entire = harness.layout.layoutAttributesForElements(in: .infinite) ?? []
		#expect(Set(entire.map(\.indexPath)).count == before.count)
		#expect(entire.count == before.count)
		let outside = CGRect(x: 0, y: 1e30, width: 500, height: 1e30)
		#expect(harness.layout.layoutAttributesForElements(in: outside)?.isEmpty == true)

		// A page arrives and the spinner goes away in the same update.
		model.ids += (20..<40).map { "p\($0)" }
		model.hasFooter = false
		harness.collectionView.performBatchUpdates {
			harness.collectionView.deleteSections([2])
			harness.collectionView.insertItems(at: (20..<40).map { IndexPath(item: $0, section: 1) })
		}
		harness.collectionView.layoutIfNeeded()
		#expect(harness.layout.lastPrepareWasIncremental)
		#expect(Array(waterfallFrames(harness).prefix(before.count - 1)) == Array(before.prefix(before.count - 1)))
		expectMatchesFullRebuild(harness, model, in: window)

		// The spinner comes back without new items: still incremental, footer placed below the new tail.
		model.hasFooter = true
		harness.collectionView.performBatchUpdates { harness.collectionView.insertSections([2]) }
		harness.collectionView.layoutIfNeeded()
		#expect(harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// Another append on top of an incremental pass.
		model.ids += ["p40", "p41", "p42"]
		harness.collectionView.performBatchUpdates {
			harness.collectionView.insertItems(at: (40..<43).map { IndexPath(item: $0, section: 1) })
		}
		harness.collectionView.layoutIfNeeded()
		#expect(harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)
		harness.collectionView.removeFromSuperview()
	}

	@Test func waterfallNonAppendChangesFallBackToFullRebuild() throws {
		let window = try waterfallWindow()
		let model = WaterfallTestModel(count: 24)
		model.hasHeader = true
		let harness = makeWaterfall(model, in: window)
		let cv = harness.collectionView

		func append(_ id: String) {
			model.ids.append(id)
			let section = model.hasHeader ? 1 : 0
			cv.performBatchUpdates { cv.insertItems(at: [IndexPath(item: model.ids.count - 1, section: section)]) }
			cv.layoutIfNeeded()
		}

		// An existing item's height input changes (signalled by the epoch) alongside an append.
		model.heights["p3"] = 410
		model.epoch &+= 1
		append("p100")
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// Deletion of the first item.
		model.ids.removeFirst()
		cv.performBatchUpdates { cv.deleteItems(at: [IndexPath(item: 0, section: 1)]) }
		cv.layoutIfNeeded()
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// Reorder of two items.
		model.ids.swapAt(0, 1)
		cv.performBatchUpdates { cv.moveItem(at: IndexPath(item: 0, section: 1), to: IndexPath(item: 1, section: 1)) }
		cv.layoutIfNeeded()
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// The header height changes without an explicit invalidation.
		model.headerHeight += 30
		append("p101")
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// The header disappears.
		model.hasHeader = false
		model.ids.append("p102")
		cv.performBatchUpdates {
			cv.deleteSections([0])
			cv.insertItems(at: [IndexPath(item: model.ids.count - 1, section: 0)])
		}
		cv.layoutIfNeeded()
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// Bounds width change.
		cv.frame.size.width = 700
		cv.layoutIfNeeded()
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// Explicit invalidation, even with an unchanged model.
		harness.layout.invalidateLayout()
		cv.layoutIfNeeded()
		#expect(!harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)

		// A plain append is still incremental afterwards.
		append("p103")
		#expect(harness.layout.lastPrepareWasIncremental)
		expectMatchesFullRebuild(harness, model, in: window)
		cv.removeFromSuperview()
	}

	// MARK: - Reading position

	private func feedItems(_ ids: [Int], publishedAt: Int = 0) throws -> [DynamicFeedResult.DynamicItem] {
		try ids.map { id in
			try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"\(id)","modules":{"module_author":{"mid":1,"name":"A","pub_ts":\(max(0, publishedAt - id * 4260))},
			"module_dynamic":{"desc":{"text":"Post \(id)"}}}}
			""".utf8))
		}
	}

	private func peopleHeader(selectedMID: Int?) -> DynamicsPeopleHeaderState {
		DynamicsPeopleHeaderState(
			people: [], selectedMID: selectedMID, selectedPerson: nil, viewingPersonName: nil,
			isLoading: false, hasLoaded: true, hasMore: false, failure: nil, usesAccessibilityLayout: false
		)
	}

	private func update(
		_ feed: DynamicsFeedCollectionViewController, ids: [Int], revision: UInt64,
		header: DynamicsPeopleHeaderState? = nil, spinner: Bool = false,
		payload: [DynamicFeedResult.DynamicItem]? = nil,
		groupID: Int? = nil,
		openVideo: @escaping (VideoRouteTarget) -> Void = { _ in }
	) throws {
		let items = try payload ?? feedItems(ids)
		feed.update(
			snapshot: .init(groupID: groupID, items: items, itemsRevision: revision,
							peopleHeader: header, feedback: .none, showsPaginationSpinner: spinner,
							placeholderCount: 0),
			interactionStore: MomentInteractionStore(logTag: "DynamicsPageTests"),
			actions: .init(
				onRefresh: { false }, onNearEndAppear: {}, onOpenPost: { _ in }, onOpenProfile: { _ in },
				onOpenVideo: openVideo, onOpenArticle: { _ in }, onOpenLiveRoom: { _ in }, onImageTap: { _ in },
				onRepost: { _ in }, onComment: { _ in }, onLike: { _ in },
				peopleHeaderActions: .init(onSelectAll: {}, onSelect: { _ in }, onMore: {}, onLoadMore: {}, onRetry: {}),
				onRetry: {}, onSignIn: {}
			), onOpenURL: { _ in }
		)
		feed.collectionView.layoutIfNeeded()
	}

	private func hostedFeed(in window: UIWindow) -> DynamicsFeedCollectionViewController {
		let feed = DynamicsFeedCollectionViewController()
		window.rootViewController = feed
		feed.view.layoutIfNeeded()
		return feed
	}

	/// The earliest visible item of the items section and its distance from the top of the viewport.
	private func readingAnchor(
		_ feed: DynamicsFeedCollectionViewController, section: Int
	) throws -> (item: Int, distance: CGFloat) {
		let cv = feed.collectionView
		let visible = cv.collectionViewLayout.layoutAttributesForElements(in: cv.bounds) ?? []
		let first = try #require(visible.filter { $0.indexPath.section == section }.min { $0.indexPath.item < $1.indexPath.item })
		return (first.indexPath.item, first.frame.minY - cv.contentOffset.y)
	}

	@Test func prependedCountRecognisesOnlyInsertionsAbove() {
		let old = ["a", "b", "c"]
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["x", "a", "b", "c"]) == 1)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["x", "y", "a", "c"]) == 2)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["a", "b", "c", "d"]) == nil)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["x", "b", "c"]) == nil)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["x", "a", "c", "b"]) == nil)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["x", "a", "b", "c", "z"]) == nil)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: old, to: ["b", "a", "c"]) == nil)
		#expect(DynamicsFeedCollectionViewController.prependedCount(from: [], to: ["a"]) == nil)
	}

	@Test func backgroundPrependKeepsReadingPositionButSelectionJumpsToTop() throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		let cv = feed.collectionView
		// Short text-only posts need enough rows to scroll on wide, multi-column displays.
		let base = Array(1...180)
		try update(feed, ids: base, revision: 1, header: peopleHeader(selectedMID: nil))
		try #require(cv.contentSize.height > cv.bounds.height + 1600)
		cv.contentOffset.y = feed.restingTopContentOffsetY + 900
		cv.layoutIfNeeded()
		let anchor = try readingAnchor(feed, section: 1)

		// New posts arrive above while reading: the anchored card stays where it was on screen.
		try update(feed, ids: [181, 182, 183] + base, revision: 2, header: peopleHeader(selectedMID: nil))
		#expect(cv.contentOffset.y > feed.restingTopContentOffsetY + 40)
		let moved = try #require(cv.layoutAttributesForItem(at: IndexPath(item: anchor.item + 3, section: 1)))
		#expect(abs(moved.frame.minY - cv.contentOffset.y - anchor.distance) < 0.5)
		let settled = cv.contentOffset
		for _ in 0..<3 {
			cv.setNeedsLayout()
			cv.layoutIfNeeded()
		}
		#expect(cv.contentOffset == settled)

		// Picking an UP owner is a different dataset even if it happens to look like a prepend.
		try update(feed, ids: [184, 181, 182, 183] + base, revision: 3, header: peopleHeader(selectedMID: 7))
		#expect(abs(cv.contentOffset.y - feed.restingTopContentOffsetY) < 0.5)

		// A different list (for example a group filter) still returns to the top.
		cv.contentOffset.y = feed.restingTopContentOffsetY + 900
		cv.layoutIfNeeded()
		try update(feed, ids: Array(200...260), revision: 4, header: peopleHeader(selectedMID: 7))
		#expect(abs(cv.contentOffset.y - feed.restingTopContentOffsetY) < 0.5)
		feed.tearDown()
	}

	@Test func invisibleFeedDoesNotPreparePrefetchRequests() {
		let feed = DynamicsFeedCollectionViewController()
		feed.prefetchCoordinator.capacityForScene = { _ in 1 }
		var prepared = 0
		func request() {
			feed.prefetchCoordinator.prefetch(at: [IndexPath(item: 0, section: 0)], in: feed.collectionView) { _ in
				prepared += 1
				return []
			}
		}
		feed.applyHostEnvironment(.init(isActive: false))
		request()
		feed.applyHostEnvironment(.init(isActive: true, isTabSelected: false))
		request()
		#expect(prepared == 0)
		feed.applyHostEnvironment(.init())
		request()
		#expect(prepared == 1)
		feed.prefetchCoordinator.capacityForScene = { _ in 0 }
		request()
		#expect(prepared == 1)
		feed.tearDown()
	}

	@Test func fixturePostsSurviveFilterChangesAfterLoading() {
		let model = DynamicsViewModel()
		let posts = PerformanceFixture.makeDynamicsItems(count: 12)
		model.replaceFeed(with: posts)
		let original = model.items.map(\.idStr)
		#expect(original.count == posts.count)
		model.activeFollowGroupMIDs = [20_001]
		#expect(model.items.map(\.idStr) == ["fixture-dyn-1"])
		model.activeFollowGroupMIDs = nil
		#expect(model.items.map(\.idStr) == original)
	}

	@Test func paginationPreservesFiltersAcrossDuplicatePagesAndDeletion() throws {
		let model = DynamicsViewModel()
		let page = try feedItems([100, 101, 101, 102])
		model.replaceFeed(with: Array(page.prefix(2)))
		let revision = model.itemsRevision
		model.appendFeed(Array(page.prefix(3)))
		#expect(model.itemsRevision == revision)
		model.activeFollowGroupMIDs = [7]
		#expect(model.items.isEmpty)
		model.appendFeed(Array(page.suffix(2)))
		#expect(model.items.isEmpty)
		model.activeFollowGroupMIDs = [1]
		#expect(model.items.compactMap(\.idStr) == ["100", "101", "102"])
		model.removeDeletedMoment(id: "101")
		model.appendFeed([page[2]])
		#expect(model.items.compactMap(\.idStr) == ["100", "102", "101"])
		model.replaceFeed(with: [page[2]])
		#expect(model.items.compactMap(\.idStr) == ["101"])
	}

	@Test func originalAuthorBlockAppliesInsideAnAllowedRepost() throws {
		let post = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
		{"id_str":"44","modules":{"module_author":{"mid":1}},"orig":{"modules":{"module_author":{"mid":2}}}}
		""".utf8))
		#expect(DynamicsFeedFilter(local: .empty, blocked: [], allowed: [1]).includes(post))
		#expect(!DynamicsFeedFilter(local: .empty, blocked: [2], allowed: [1]).includes(post))
		#expect(!DynamicsFeedFilter(local: .empty, blocked: [], allowed: [2]).includes(post))
	}

	@Test func directPlayReturnsToTheSameCoverAfterAnAppend() throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		defer { feed.tearDown(); window.isHidden = true }
		let video = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
		{"id_str":"44","modules":{"module_author":{"mid":1},"module_dynamic":{"major":{"archive":{
		"aid":"77","bvid":"BV1xx411c7mD","title":"Local sample","cover":"file:///missing.jpg"}}}}}
		""".utf8))
		var zoomID: UUID?
		try update(feed, ids: [], revision: 1, payload: [video]) { zoomID = $0.zoomSourceID }
		let cell = try #require(feed.collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
								as? UIKitDynamicWaterfallCardCell)
		func playButton(in view: UIView) -> UIButton? {
			if let button = view as? UIButton, button.accessibilityLabel == String(localized: "Play Video") {
				return button
			}
			return view.subviews.lazy.compactMap { playButton(in: $0) }.first
		}
		let button = try #require(playButton(in: cell))
		try #require(!button.isHidden)
		button.sendActions(for: .touchUpInside)
		let token = try #require(zoomID)
		#expect(feed.zoomTransitionSourceView(for: token) === cell.zoomCoverView)
		try update(feed, ids: [], revision: 2, payload: [video, video] + feedItems([45]))
		#expect(feed.collectionView.numberOfItems(inSection: 0) == 2)
		#expect(feed.zoomTransitionSourceView(for: token) === cell.zoomCoverView)
		try update(feed, ids: [45], revision: 3)
		#expect(feed.zoomTransitionSourceView(for: token) == nil)
	}

	@Test func footerOnlyChangesKeepTheSameVisibleCardAndFrame() throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		defer { feed.tearDown() }
		let posts = try feedItems(Array(1...40))
		try update(feed, ids: [], revision: 1, payload: posts)
		let cv = feed.collectionView
		let path = IndexPath(item: 0, section: 0)
		let first = try #require(cv.cellForItem(at: path))
		let frame = first.frame
		for spinner in [true, false] {
			try update(feed, ids: [], revision: 1, spinner: spinner, payload: posts)
			#expect(cv.numberOfSections == (spinner ? 2 : 1))
			#expect(cv.cellForItem(at: path) === first)
			#expect(first.frame == frame)
		}
	}

	@Test func feedPaginationAppendMatchesFullRebuild() throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		let cv = feed.collectionView
		let layout = try #require(cv.collectionViewLayout as? DynamicsWaterfallCollectionLayout)
		let posts = try feedItems(Array(1...50))
		try update(feed, ids: [], revision: 1, spinner: true, payload: Array(posts.prefix(30)))
		let section = 0
		let before = (0..<30).map { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: section))?.frame }

		try update(feed, ids: [], revision: 2, spinner: false, payload: posts)
		#expect(layout.lastPrepareWasIncremental)
		let appended = (0..<50).map { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: section))?.frame }
		let contentSize = cv.contentSize
		#expect(Array(appended.prefix(30)) == before)

		layout.invalidateLayout()
		cv.layoutIfNeeded()
		#expect(!layout.lastPrepareWasIncremental)
		let rebuilt = (0..<50).map { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: section))?.frame }
		#expect(rebuilt == appended)
		#expect(cv.contentSize == contentSize)
		feed.tearDown()
	}

	@Test func resizedCardsMatchFreshLayoutAcrossWrappingThresholds() throws {
		let traits = UITraitCollection(preferredContentSizeCategory: .large)
		let summary = DynamicsWaterfallSummary(
			postID: "1", primaryTarget: .post, coverURL: nil, coverAspectRatio: 1, topBadge: nil,
			bottomDuration: nil, repostHeader: nil, headlineText: "周末的徒步记录",
			bodyText: "A trail through the woods and back", pollTitle: nil, authorName: "A",
			authorFace: nil, authorMID: 1, fallbackLikeCount: 0, fallbackLiked: false, commentCount: 0)
		var previous: DynamicsWaterfallMetrics.LayoutFrames?
		for width: CGFloat in [480, 440, 330, 318, 219, 148, 391, 460] {
			let metrics = DynamicsWaterfallMetrics.captureFontMetrics(columnWidth: width, traits: traits)
			let next = DynamicsWaterfallMetrics.computeLayout(summary: summary, metrics: metrics, previous: previous)
			let fresh = DynamicsWaterfallMetrics.computeLayout(summary: summary, metrics: metrics)
			#expect(next.totalHeight == fresh.totalHeight)
			#expect(next.headlineFrame == fresh.headlineFrame && next.bodyFrame == fresh.bodyFrame)
			previous = next
		}
	}

	@Test func revisedPostWithSameIDUpdatesPrewarmedTextAndHeight() async throws {
		let window = try waterfallWindow()
		let feed = hostedFeed(in: window)
		defer { feed.tearDown(); window.isHidden = true }
		let list = feed.collectionView
		let path = IndexPath(item: 0, section: 0)
		let first = try feedItems([31])
		let text = String(repeating: "正文更新后应该重新计算高度。", count: 35)
		let edited = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
		{"id_str":"31","modules":{"module_author":{"mid":1,"name":"A","pub_ts":0},
		"module_dynamic":{"desc":{"text":"\(text)"}}}}
		""".utf8))
		await DynamicsWaterfallPrewarmCache.prewarm(first)
		try update(feed, ids: [31], revision: 1, payload: first)
		let before = try #require(list.layoutAttributesForItem(at: path)?.frame)
		await DynamicsWaterfallPrewarmCache.prewarm([edited])
		#expect(DynamicsWaterfallPrewarmCache.summary(for: edited.payloadRevision)?.bodyText == text)
		try update(feed, ids: [31], revision: 2, payload: [edited])
		let after = try #require(list.layoutAttributesForItem(at: path)?.frame)
		#expect(after.height > before.height)
		let cell = try #require(list.cellForItem(at: path))
		func containsEditedText(_ view: UIView) -> Bool {
			(view as? UILabel)?.text == text || view.subviews.contains(where: containsEditedText)
		}
		#expect(containsEditedText(cell))
		// A different window may still be showing the previous response.
		try update(feed, ids: [31], revision: 3, payload: first)
		#expect(list.layoutAttributesForItem(at: path)?.frame == before)
	}
}

@MainActor
private final class WaterfallTestModel {
	var ids: [String]
	var heights: [String: CGFloat] = [:]
	var epoch: UInt64 = 0
	var headerHeight: CGFloat = 96
	var hasHeader = false
	var hasFooter = false

	init(count: Int) {
		ids = (0..<count).map { "p\($0)" }
	}

	var sections: [(kind: String, count: Int)] {
		var result: [(kind: String, count: Int)] = []
		if hasHeader { result.append(("peopleHeader", 1)) }
		if !ids.isEmpty { result.append(("items", ids.count)) }
		if hasFooter { result.append(("footer", 1)) }
		return result
	}

	func height(_ id: String) -> CGFloat {
		if let height = heights[id] { return height }
		let number = Int(id.dropFirst()) ?? 0
		return CGFloat(140 + (number * 37) % 120)
	}
}

@MainActor
private final class WaterfallTestDataSource: NSObject, UICollectionViewDataSource {
	let model: WaterfallTestModel

	init(model: WaterfallTestModel) {
		self.model = model
	}

	func numberOfSections(in collectionView: UICollectionView) -> Int { model.sections.count }

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		model.sections[section].count
	}

	func collectionView(
		_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
	) -> UICollectionViewCell {
		collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
	}
}

@MainActor
private struct WaterfallTestHarness {
	let collectionView: UICollectionView
	let layout: DynamicsWaterfallCollectionLayout
	let dataSource: WaterfallTestDataSource
}

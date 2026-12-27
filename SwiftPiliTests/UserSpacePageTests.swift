import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite(.serialized)
struct UserSpacePageTests {
	@Test func membershipIsRemovedOnMetadataReuse() throws {
		let cell = UIKitUserSpaceMetadataCell(frame: .zero)
		cell.configure(model: .init(mid: 1, summary: "UID 1", horizontalInset: 16, membership: "VIP"))
		let label = try #require(cell.contentView.subviews.compactMap { $0 as? UILabel }.first)
		#expect(label.accessibilityLabel == "UID 1, VIP")
		#expect(label.attributedText?.string.contains("\u{fffc}") == true)
		cell.configure(model: .init(mid: 2, summary: "UID 2", horizontalInset: 16))
		#expect(label.accessibilityLabel == "UID 2")
		#expect(label.attributedText?.string == "UID 2")
	}

	@Test func narrowBioSupportsExpansionAndLargeType() throws {
		let cell = UIKitUserSpaceBioCell(frame: CGRect(x: 0, y: 0, width: 220, height: 160))
		cell.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
		let sign = String(repeating: "个人简介 ", count: 15)
		cell.configure(model: .init(isPlaceholder: false, sign: sign, isExpanded: false, horizontalInset: 16),
					   onToggle: {})
		func height() -> CGFloat {
			cell.contentView.systemLayoutSizeFitting(
				CGSize(width: 220, height: 0), withHorizontalFittingPriority: .required,
				verticalFittingPriority: .fittingSizeLevel
			).height
		}
		let collapsed = height()
		cell.setExpanded(true, animated: false)
		#expect(height() > collapsed)
		cell.setExpanded(false, animated: false)
		#expect(height() == collapsed)
	}

	@Test func tabScrollSurvivesStatsRefreshButRefocusesAfterResizing() {
		func viewport(mid: Int = 1, tab: UserSpaceTab = .video, width: CGFloat = 300,
					  content: CGFloat = 520) -> SpaceTabViewport {
			SpaceTabViewport(mid: mid, tabs: UserSpaceTab.allCases, selection: tab,
							 width: width, contentWidth: content,
							 selectedFrame: CGRect(x: 170, y: 0, width: 88, height: 44))
		}
		let previous = viewport()
		#expect(viewport().restoredOffset(from: previous, offset: 150) == 150)
		#expect(viewport().restoredOffset(from: previous, offset: 230) == 220)
		#expect(viewport(width: 240).restoredOffset(from: previous, offset: 150) == nil)
		#expect(viewport(content: 700).restoredOffset(from: previous, offset: 150) == nil)
		#expect(viewport(mid: 2).restoredOffset(from: previous, offset: 150) == nil)
		#expect(viewport(tab: .likes).restoredOffset(from: previous, offset: 150) == nil)
	}

	@Test func profileStatisticsKeepBothLinesVisible() throws {
		for size in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
			let traits = UITraitCollection(preferredContentSizeCategory: size)
			let stat = SpaceStatistic(title: "关注", value: "5689.3万", traits: traits)
			stat.frame.size = stat.intrinsicContentSize
			stat.layoutIfNeeded()
			let stack = try #require(stat.subviews.first as? UIStackView)
			#expect(stack.arrangedSubviews.count == 2)
			#expect(stat.bounds.height >= 44)
			#expect(stat.bounds.insetBy(dx: -0.5, dy: -0.5).contains(stack.frame))
			for label in stack.arrangedSubviews {
				#expect(label.bounds.width + 0.5 >= label.intrinsicContentSize.width)
			}
		}
	}

	@Test func spaceStatsUseWidestFittingOriginalSpacing() {
		let widths: [CGFloat] = [44, 58, 60, 58]
		#expect(SpaceStatsLayout.spacing(available: 304, widths: widths) == 28)
		#expect(SpaceStatsLayout.spacing(available: 286, widths: widths) == 22)
		#expect(SpaceStatsLayout.spacing(available: 285, widths: widths) == 16)
		#expect(SpaceStatsLayout.spacing(available: 200, widths: widths) == 16)
		#expect(SpaceStatsLayout.spacing(available: 218, widths: Array(widths.prefix(3))) == 28)
	}

	private let page = UserSpacePage(
		identity: .capture(mid: 12345), viewModel: UserSpaceViewModel(), relation: UserSpaceRelationModel()
	)

	@Test func routeStateKeepsModelsAndValidatesHandoff() {
		let state = UserSpaceRouteState(mid: 12345)
		let initial = state.page
		#expect(state.page.viewModel === initial.viewModel)
		#expect(state.page.relation === initial.relation)
		#expect(state.title.isEmpty)
		#expect(state.handoff == .userSpace(mid: 12345, name: initial.viewModel.userInfo?.name ?? ""))
		#expect(UserSpaceRouteState(mid: 0).handoff == nil)
	}

	@Test func routeObservationRearmsAndDropsQueuedUpdatesAfterTeardown() async {
		let state = UserSpaceRouteState(mid: 12345)
		let controller = UserSpacePageController()
		var tabs: [UserSpaceTab] = []
		controller.observeRoute(state) { _, page, _, _ in
			tabs.append(page.viewModel.selectedTab)
		}
		func drainMainQueue() async {
			await withCheckedContinuation { continuation in
				DispatchQueue.main.async { continuation.resume() }
			}
		}
		let model = state.page.viewModel
		model.selectedTab = .video
		await drainMainQueue()
		model.selectedTab = .dynamic
		await drainMainQueue()
		model.selectedTab = .favorite
		controller.tearDown()
		await drainMainQueue()
		#expect(tabs == [.home, .video, .dynamic])
	}

	private func feedTrigger() throws -> UserSpaceFeedTrigger {
		let trigger: UserSpaceFeedTrigger? = if case .feed(let value) = page.content { value } else { nil }
		return try #require(trigger)
	}

	private func makeActions() -> UserSpaceFeedActions {
		UserSpaceFeedActions(
			onInlineTitleChange: { _ in }, onSelectVideo: { _ in }, onNavigate: { _ in },
			onOpenURL: { _ in }, onPreviewImages: { _ in }, onCommentDynamic: { _ in },
			onRepostDynamic: { _ in }, onSelectDynamicFilter: { _ in }, isOwnProfile: false,
			interactionStore: MomentInteractionStore(logTag: "UserSpacePageTests"),
			onToggleFollow: {}, onUnblock: {}, onUnblockLocally: {}, onOpenCollections: {}
		)
	}

	@Test func interactionsFollowPageIdentityAndTeardown() throws {
		let controller = UserSpacePageController()
		defer { controller.tearDown() }
		controller.loadViewIfNeeded()
		func update(_ target: UserSpacePage) {
			controller.updatePage(target, content: .failure, ownProfile: false, comments: .init(),
								  parentLink: nil, defersLinks: false, reducesMotion: false, onTitle: { _ in })
		}
		update(page)
		let initial = try #require(controller.interactions)
		update(page)
		#expect(controller.interactions === initial)
		let next = UserSpacePage(identity: .capture(mid: page.mid + 1), viewModel: page.viewModel,
								 relation: page.relation)
		update(next)
		let replacement = try #require(controller.interactions)
		#expect(replacement !== initial)
		controller.tearDown()
		#expect(controller.interactions == nil)
	}

	@Test func pageLoadsFollowAppearanceAndModelIdentity() throws {
		let controller = UserSpacePageController()
		defer { controller.tearDown() }
		controller.loadViewIfNeeded()
		let actions = makeActions()
		controller.update(page: page, content: .failure, actions: actions)
		#expect(controller.spaceTask == nil && controller.relationTask == nil)
		controller.beginAppearanceTransition(true, animated: false)
		controller.endAppearanceTransition()
		let space = try #require(controller.spaceTask)
		let relation = try #require(controller.relationTask)
		controller.update(page: page, content: .failure, actions: actions)
		#expect(controller.spaceTask == space && controller.relationTask == relation)

		let next = UserSpacePage(identity: page.identity, viewModel: page.viewModel, relation: UserSpaceRelationModel())
		controller.update(page: next, content: .failure, actions: actions)
		let replacement = try #require(controller.relationTask)
		#expect(relation.isCancelled && !replacement.isCancelled)
		#expect(controller.spaceTask == space && !space.isCancelled)
		controller.beginAppearanceTransition(false, animated: false)
		controller.endAppearanceTransition()
		#expect(space.isCancelled && replacement.isCancelled)
		controller.beginAppearanceTransition(true, animated: false)
		controller.endAppearanceTransition()
		let resumed = try #require(controller.spaceTask)
		let resumedRelation = try #require(controller.relationTask)
		#expect(!resumed.isCancelled && !resumedRelation.isCancelled)
		controller.tearDown()
		#expect(resumed.isCancelled && resumedRelation.isCancelled)
	}

	@Test func failureReplacesFeedAndRecoveryRestoresHostSettings() throws {
		let controller = UserSpacePageController()
		let navigation = UINavigationController(rootViewController: controller)
		navigation.loadViewIfNeeded()
		defer { controller.tearDown() }
		controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		let actions = makeActions()
		controller.applyHostEnvironment(.init(bottomSafeAreaInset: 12, onRefresh: { false }))
		controller.update(page: page, content: page.content, actions: actions)
		let first = try #require(controller.children.first as? UserSpaceFeedCollectionViewController)
		let menu = try #require(controller.navigationItem.rightBarButtonItem)
		#expect(menu.customView is UIButton)
		#expect(first.collectionView.refreshControl != nil)
		page.viewModel.selectedTab = .video
		page.viewModel.attemptedVideos = true
		controller.update(page: page, content: page.content, actions: actions)
		#expect(controller.children.count == 1 && controller.children.first === first)

		controller.update(page: page, content: .failure, actions: actions)
		#expect(controller.navigationItem.rightBarButtonItem == nil)
		#expect(first.parent == nil && first.view.superview == nil)
		let scroll = try #require(controller.view.subviews.first as? UIScrollView)
		#expect(scroll.contentInset.bottom == 12)
		#expect(scroll.subviews.contains { $0 is UIContentUnavailableView })
		controller.applyHostEnvironment(.init(bottomSafeAreaInset: 24, keyboardDismissMode: .interactive))
		controller.update(page: page, content: .failure, actions: actions)
		#expect(controller.children.isEmpty && controller.view.subviews.count == 1)
		#expect(scroll.superview === controller.view && scroll.contentInset.bottom == 24)

		controller.update(page: page, content: page.content, actions: actions)
		let restored = try #require(controller.children.first as? UserSpaceFeedCollectionViewController)
		#expect(controller.navigationItem.rightBarButtonItem === menu)
		#expect(scroll.superview == nil && restored !== first)
		#expect(restored.collectionView.keyboardDismissMode == .interactive)
		#expect(restored.collectionView.refreshControl == nil)
		controller.tearDown()
		#expect(controller.navigationItem.rightBarButtonItem == nil)
		#expect(controller.children.isEmpty && controller.view.subviews.isEmpty)
	}

	@Test func cachedProfileRetainsCompletePagesAndServerCursor() throws {
		let mid = 81726354
		let user = try JSONDecoder().decode(UserInfo.self, from: Data("""
		{"mid":\(mid),"name":"Cached","face":""}
		""".utf8))
		let videos = (1...30).map { id in
			UserVideoResult.UserVideoItem(aid: id, bvid: nil, title: "Video \(id)", pic: nil,
										  length: "1:00", play: nil, comment: nil, created: nil, description: nil)
		}
		let moments = try (1...20).map { id in
			try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"post-\(id)"}
			""".utf8))
		}
		let folders = (1...15).map { FavoriteFolderResult.FavoriteFolder(id: $0, title: "Folder \($0)") }
		UserSpaceSeedCache.store(.init(
			mid: mid, userInfo: user, relationStat: nil, upStat: nil, userVideos: videos, totalVideoCount: 40,
			videosHaveMore: true, userDynamics: moments, dynamicOffset: "continue-here", dynamicsHasMore: true,
			userFavorites: folders, hiddenTabs: [], loadedCoins: true, loadedLikes: true, loadedBangumi: true,
			userCoins: [], userLikes: [], userBangumi: [], fetchedAt: .now
		))
		let restored = UserSpaceViewModel(initialMid: mid)
		#expect(restored.userVideos.map(\.aid) == Array(1...30))
		#expect(restored.videoPage == 2 && restored.videosHaveMore)
		#expect(restored.userDynamics.count == 20 && restored.dynamicOffset == "continue-here")
		#expect(restored.userFavorites.count == 15)
	}

	@Test func userVideoSearchDiscardsLatePagesAndDuplicateEntries() async throws {
		let model = UserSpaceViewModel()
		let generation = model.loadGeneration
		let fresh = try JSONDecoder().decode(UserVideoResult.self, from: Data("""
		{"list":{"vlist":[{"aid":2,"title":"New"},{"aid":2,"title":"Duplicate"}]},"page":{"count":3}}
		""".utf8))
		let old = try JSONDecoder().decode(UserVideoResult.self, from: Data("""
		{"list":{"vlist":[{"aid":1,"title":"Old"}]},"page":{"count":1}}
		""".utf8))
		model.submittedVideoQuery = "Old"
		await model.fetchVideos(mid: 10, generation: generation, replaceExisting: true) { _, _, _, _ in
			model.submittedVideoQuery = "New"
			await model.fetchVideos(mid: 10, generation: generation, replaceExisting: true) { _, page, _, keyword in
				#expect(page == 1 && keyword == "New")
				return fresh
			}
			return old
		}
		#expect(model.userVideos.map(\.title) == ["New"])
		#expect(model.totalVideoCount == 3)
		#expect(model.videosHaveMore && !model.isLoadingVideos)
		await model.fetchVideos(mid: 10, generation: generation, replaceExisting: false) { _, page, _, _ in
			#expect(page == 2)
			return fresh
		}
		#expect(model.userVideos.map(\.aid) == [2])
		#expect(!model.videosHaveMore)
	}

	@Test func draftDoesNotReconfigureSearchAndTabFailureStaysInline() throws {
		let model = page.viewModel
		model.selectedTab = .video
		let initial = try feedTrigger()
		model.videoSearchQuery = "pin"
		let draft = try feedTrigger()
		#expect(initial == draft)
		#expect(!draft.needsRefresh(.submissionFilter, from: initial, dynamicsChanged: false))

		model.submittedVideoQuery = model.videoSearchQuery
		let submitted = try feedTrigger()
		#expect(submitted.needsRefresh(.submissionFilter, from: draft, dynamicsChanged: false))
		model.videoOrder = .click
		let sorted = try feedTrigger()
		#expect(sorted.needsRefresh(.submissionFilter, from: submitted, dynamicsChanged: false))
		model.attemptedVideos = true
		model.videosLoadFailed = true
		let failed = try feedTrigger()
		let videoCells = failed.buildSections(viewModel: model, videoCols: 2, posterCols: 3).flatMap { $0.1 }
		#expect(videoCells == [.submissionFilter, .feedback(.videosFailed)])
		model.showsArticles = true
		model.attemptedArticles = true
		let articles = try feedTrigger()
		#expect(articles.needsRefresh(.submissionFilter, from: failed, dynamicsChanged: false))
		let articleCells = articles.buildSections(viewModel: model, videoCols: 2, posterCols: 3).flatMap { $0.1 }
		#expect(articleCells == [.submissionFilter, .feedback(.articlesEmpty)])
	}

	@Test func menuSeparatesLocalAndAccountActions() throws {
		let button = UserSpacePageMenuButton(type: .system)
		func configure(loggedIn: Bool, own: Bool = false, blocked: Bool = false, busy: Bool = false) -> [UIMenu] {
			let identity = UserSpaceViewModel.LoadIdentity(
				mid: page.mid, identityRevision: 1, isLoggedIn: loggedIn, sessionGeneration: page.identity.sessionGeneration
			)
			let target = UserSpacePage(identity: identity, viewModel: page.viewModel, relation: page.relation)
			button.configure(page: target, state: .init(
				identity: identity, isOwnProfile: own, locallyBlocked: blocked, blocked: blocked, blockingBusy: busy
			))
			return button.menu?.children.compactMap { $0 as? UIMenu } ?? []
		}

		let own = configure(loggedIn: true, own: true)
		#expect(button.showsMenuAsPrimaryAction && button.state == .normal)
		#expect(own.map { $0.children.count } == [2])
		let guest = configure(loggedIn: false)
		#expect(guest.map { $0.children.count } == [2, 1])
		let local = try #require(guest.last?.children.first as? UIAction)
		#expect(local.attributes.contains(.destructive))
		let busy = configure(loggedIn: true, busy: true)
		#expect(busy.map { $0.children.count } == [2, 1, 1, 1])
		#expect(busy[2].children.first is UIDeferredMenuElement)
		let account = try #require(busy.last?.children.first as? UIAction)
		#expect(account.attributes.contains([.disabled, .destructive]))
		let blocked = configure(loggedIn: true, blocked: true)
		let unblock = try #require(blocked.last?.children.first as? UIAction)
		#expect(!unblock.attributes.contains(.destructive) && !unblock.attributes.contains(.disabled))
		let menu = button.menu
		_ = configure(loggedIn: true, blocked: true)
		#expect(button.menu === menu)
	}

	@Test func staleSessionCannotChangeDynamicFilter() {
		let oldIdentity = UserSpaceViewModel.LoadIdentity(
			mid: page.mid, identityRevision: page.identity.identityRevision,
			isLoggedIn: page.identity.isLoggedIn, sessionGeneration: UUID()
		)
		let stale = UserSpacePage(identity: oldIdentity, viewModel: page.viewModel, relation: page.relation)
		page.viewModel.dynamicsHasMore = false
		stale.selectDynamicFilter(.photos)
		#expect(page.viewModel.dynamicFilter == .all)
		page.selectDynamicFilter(.photos)
		#expect(page.viewModel.dynamicFilter == .photos)
	}

	@Test func statsRowSettlesBeforeTheFrameThatFollowsATabSwitch() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let model = page.viewModel
		let feed = UserSpaceFeedCollectionViewController(mid: page.mid, viewModel: model)
		window.rootViewController = feed
		window.isHidden = false
		defer { feed.tearDown(); window.isHidden = true }
		let actions = makeActions()
		let list = feed.collectionView
		func statistics() -> [CGRect] {
			var found: [CGRect] = []
			func visit(_ view: UIView) {
				if view is SpaceStatistic { found.append(view.convert(view.bounds, to: list)) }
				view.subviews.forEach(visit)
			}
			visit(list)
			return found.sorted { $0.minX < $1.minX }
		}
		func settled() -> [CGRect] {
			list.visibleCells.forEach { $0.setNeedsLayout() }
			list.layoutIfNeeded()
			return statistics()
		}
		model.selectedTab = .home
		feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: actions)
		window.layoutIfNeeded()
		let initial = statistics()
		#expect(initial.count >= 2 && initial == settled())

		model.selectedTab = .favorite
		feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: actions)
		// UIKit runs one layout pass before it renders the next frame.
		list.layoutIfNeeded()
		let first = statistics()
		#expect(first.count >= 2 && first == settled())
		#expect(first == initial)
	}

	@Test func headerKeepsItsFramesWhenLeavingAHomeTabWithMoments() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let model = page.viewModel
		model.userDynamics = try (0..<3).map { index in
			try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"space-\(index)","modules":{"module_author":{"mid":12345,"name":"Author"},
			"module_dynamic":{"desc":{"text":"Body \(index)"}}}}
			""".utf8))
		}
		let feed = UserSpaceFeedCollectionViewController(mid: page.mid, viewModel: model)
		window.rootViewController = feed
		window.isHidden = false
		defer { feed.tearDown(); window.isHidden = true }
		let actions = makeActions()
		let list = feed.collectionView
		func header() -> [CGRect] {
			list.indexPathsForVisibleItems.filter { $0.section == 0 }.sorted()
				.compactMap { list.cellForItem(at: $0)?.frame }
		}
		model.selectedTab = .home
		feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: actions)
		window.layoutIfNeeded()
		try await Task.sleep(for: .milliseconds(50))
		list.layoutIfNeeded()
		let initial = header()
		#expect(initial.count == 3)
		let original = try #require(list.cellForItem(at: IndexPath(item: 2, section: 0)))
		func statistics(_ view: UIView) -> [SpaceStatistic] {
			if let stat = view as? SpaceStatistic { return [stat] }
			return view.subviews.flatMap { statistics($0) }
		}
		let controls = statistics(original)
		#expect(!controls.isEmpty)

		model.selectedTab = .favorite
		feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: actions)
		// UIKit runs one layout pass before it renders the next frame.
		list.layoutIfNeeded()
		let first = header()
		try await Task.sleep(for: .milliseconds(50))
		list.layoutIfNeeded()
		#expect(first == initial)
		#expect(first == header())
		#expect(list.cellForItem(at: IndexPath(item: 2, section: 0)) === original)
		#expect(statistics(original).elementsEqual(controls, by: { $0 === $1 }))
		for tab in [UserSpaceTab.home, .dynamic, .favorite, .home] {
			model.selectedTab = tab
			feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: actions)
			list.layoutIfNeeded()
			#expect(header() == initial)
			#expect(list.cellForItem(at: IndexPath(item: 2, section: 0)) === original)
		}
	}

	@Test func submissionSearchDelegatesToNativeNavigationSearchControllerAndShowsEmptyState() throws {
		func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
		let model = page.viewModel
		model.selectedTab = .video
		model.attemptedVideos = true
		model.userVideos = []
		let trigger = try feedTrigger()

		let cell = SpaceSubmissionCell(frame: CGRect(x: 0, y: 0, width: 375, height: 60))
		var opened = 0
		cell.configure(trigger, model: model, openCollections: {}, openSearch: { opened += 1 })
		cell.layoutIfNeeded()
		let toggle = try #require(descendants(cell).compactMap { $0 as? UIButton }.first {
			$0.accessibilityIdentifier == "userSpace.videoSearchToggle"
		})
		toggle.sendActions(for: .touchUpInside)
		#expect(opened == 1)

		let controller = UserSpacePageController()
		let nav = UINavigationController(rootViewController: controller)
		defer { controller.tearDown(); _ = nav }
		controller.loadViewIfNeeded()
		controller.update(page: page, content: .feed(trigger), actions: makeActions())
		#expect(controller.navigationItem.searchController == nil)

		controller.openVideoSearch()
		let searchController = try #require(controller.navigationItem.searchController)
		#expect(searchController.searchBar.placeholder == String(localized: "Search creator's videos"))

		controller.searchBarCancelButtonClicked(searchController.searchBar)
		#expect(controller.navigationItem.searchController == nil)

		model.submittedVideoQuery = "不存在的关键词"
		let emptyTrigger = try feedTrigger()
		let sections = emptyTrigger.buildSections(viewModel: model, videoCols: 2, posterCols: 3)
		let footerItems = sections.first(where: { $0.0 == .footer })?.1
		#expect(footerItems == [.feedback(.videosSearchEmpty)])
	}

	@Test func scrollSettlementResubmitsSkippedVisibleFavoriteFolderPreviews() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let model = page.viewModel
		let folder = try JSONDecoder().decode(FavoriteFolderResult.FavoriteFolder.self, from: Data("""
		{"id":9001,"fid":9001,"mid":12345,"title":"Watchlist","media_count":3}
		""".utf8))
		model.selectedTab = .favorite
		model.userFavorites = [folder]
		let feed = UserSpaceFeedCollectionViewController(mid: page.mid, viewModel: model)
		window.rootViewController = feed
		window.isHidden = false
		defer { feed.tearDown(); window.isHidden = true }

		// Simulate rapid scrolling when the folder cell first binds.
		let scroll = feed.collectionView
		feed.prefetchCoordinator.beginDragging(scroll)
		var target = CGPoint(x: 0, y: 1200)
		feed.prefetchCoordinator.willEndDragging(scroll, velocity: CGPoint(x: 0, y: 4.5), target: target)
		#expect(feed.prefetchCoordinator.fastScroll)

		feed.update(mid: page.mid, viewModel: model, trigger: try feedTrigger(), actions: makeActions())
		window.layoutIfNeeded()
		scroll.layoutIfNeeded()
		#expect(feed.previewTasks[folder.id] == nil)

		// Settling scroll clears fastScroll and kicks off preview loading for visible folders.
		feed.scrollViewDidEndDecelerating(scroll)
		#expect(!feed.prefetchCoordinator.fastScroll)
		#expect(feed.previewTasks[folder.id] != nil)
	}
}

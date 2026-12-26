import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct VideoDetailCommentsHostTests {
	@Test func hiddenWideCommentsReconcileWhenReturningToStage() async throws {
		let model = VideoDetailViewModel()
		let route = VideoRouteLifecycle(viewModel: model)
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		model.videoInfo = try JSONDecoder().decode(VideoInfo.self, from: Data("""
		{"bvid":"BV1xx411c7mD","aid":123,"cid":888,"title":"Test Video","pic":"","desc":"","duration":120,
		"pubdate":1700000000,"owner":{"mid":1,"name":"UP","face":""},
		"stat":{"view":10,"danmaku":0,"reply":2,"favorite":0,"coin":0,"share":0,"like":0}}
		""".utf8))
		model.commentsHaveMore = false
		let target = VideoRouteTarget(videoID: .aid(123))
		coordinator.navigate(to: .videoDetail(target))
		let position = try #require(coordinator.activePlayerDestination?.position)
		let detail = VideoDetailView(motion: .current, target: target, lifecycle: route,
									 routePosition: position, coordinator: coordinator, environment: .init())
		let panel = VideoWideCommentsController()
		let parent = UIViewController()
		parent.view.frame = CGRect(x: 0, y: 0, width: 1200, height: 900)
		parent.addChild(panel)
		panel.mount(in: parent.view)
		panel.didMove(toParent: parent)
		defer { panel.detach() }
		func show(_ mode: DetailStagePresentation) {
			route.stageController.transition(to: mode, isWideLayout: true, motion: .current)
			panel.update(detail, animate: { $0() })
		}
		show(.hero)
		let nav = try #require(panel.children.compactMap { $0 as? CommentReplyNavigationController }.first)
		#expect(nav.viewControllers.isEmpty)
		show(.stage)
		let page = try #require(nav.viewControllers.first as? CommentFeedPageController)
		#expect(page.feed.orderedItemIDs.isEmpty)
		show(.hero)
		model.comments = PerformanceFixture.makeCommentItems(count: 2)
		for _ in 0..<10 { await Task.yield() }
		#expect(page.feed.orderedItemIDs.isEmpty)
		show(.stage)
		#expect(nav.viewControllers.first === page)
		#expect(page.feed.orderedItemIDs.count == 2)
		#expect(panel.view.isUserInteractionEnabled)
	}

	@Test func commentPagesKeepThePrefixUntilADeletionOrReplacement() throws {
		let feed = UIKitCommentFeedViewController()
		feed.view.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
		feed.view.layoutIfNeeded()
		defer { feed.tearDown() }
		let model = VideoDetailViewModel()
		let comments = PerformanceFixture.makeCommentItems(count: 35)
		func render(loading: Bool) {
			let rows = UIKitCommentFeedConfiguration.Rows(
				series: model.commentSeries, comments: model.comments, extra: .init(1),
				makeRow: { CommentRowView(comment: $0) }
			)
			var config = UIKitCommentFeedConfiguration(rows: rows, showsItemDividers: true)
			if loading { config.nativeFooter = { UIActivityIndicatorView() } }
			feed.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
		}
		model.comments = Array(comments.prefix(20))
		let initial = model.commentSeries
		render(loading: false)
		render(loading: true)
		#expect(feed.currentSections == [.items, .footer])
		model.publishCommentAppend(comments)
		render(loading: false)
		#expect(initial == model.commentSeries && feed.currentSections == [.items])
		#expect(feed.dataSource?.snapshot().numberOfItems == 35)
		model.removeComment(rpid: comments[10].rpid)
		render(loading: false)
		#expect(initial != model.commentSeries)
		#expect(feed.itemByID[.init(comments[10].rpid)] == nil)
		model.comments = Array(comments.reversed())
		render(loading: false)
		#expect(feed.orderedItemIDs == comments.reversed().map { AnyHashableSendable($0.rpid) })
	}

	@Test func openingThreadPreservesRootCommentAcrossHostReplacement() throws {
		let position = VideoCommentReadingPosition()
		let lineage = UUID()
		let feed = UIKitCommentFeedViewController()
		feed.view.frame = CGRect(x: 0, y: 0, width: 360, height: 300)
		feed.view.layoutIfNeeded()
		let items = (1...50).map { id in
			UIKitCommentFeedItem(id: id, fingerprint: id, nativeView: {
				let label = UILabel()
				label.text = "Comment \(id)"
				return label
			})
		}
		feed.apply(config: .init(items: items), environment: .init(), externalBottomSafeAreaInset: 0)
		let list = feed.collectionView
		list.layoutIfNeeded()
		list.contentOffset.y = 480
		list.layoutIfNeeded()
		let first = try #require(list.indexPathsForVisibleItems.min())
		let expected = try #require(feed.dataSource?.itemIdentifier(for: first))
		position.bind(feed, lineage: lineage, wide: true)
		position.captureBeforeThread(lineage: lineage)
		let anchor = try #require(position.restoredID(lineage: lineage))
		#expect(expected == .item(anchor))

		let drawer = UIKitCommentFeedViewController()
		position.bind(drawer, lineage: lineage, wide: false)
		#expect(position.restoredID(lineage: lineage) == anchor)
		let refreshed = UUID()
		position.bind(drawer, lineage: refreshed, wide: false)
		#expect(position.restoredID(lineage: refreshed) == nil)
		#expect(position.restoredID(lineage: lineage) == nil)
	}

	@Test func nativePortraitNoticesPreferInjectedCenterThenEnvironment() {
		typealias Mount = PortraitFullscreenCommentsSheet.NativeMount
		let injected = AppNoticeCenter()
		let fallback = AppNoticeCenter()
		var values = AppServiceEnvironment()
		#expect(Mount.noticeCenterForPage(nil, values: values) === AppNoticeCenter.shared)
		values.appNoticeCenter = fallback
		#expect(Mount.noticeCenterForPage(nil, values: values) === fallback)
		#expect(Mount.noticeCenterForPage(injected, values: values) === injected)
	}

	@Test func nativePortraitMountReusesDrawerAndDetaches() {
		let parent = UIViewController()
		let mount = PortraitFullscreenCommentsSheet.NativeMount()
		mount.mount(in: parent, container: parent.view)
		mount.mount(in: parent, container: parent.view)
		#expect(parent.children.count == 1)
		#expect(mount.controller.parent === parent)
		let feedback = mount.controller.children.compactMap { $0 as? ContentLinkFeedbackController }
		#expect(feedback.count == 1)
		mount.tearDown()
		mount.tearDown()
		#expect(parent.children.isEmpty)
		#expect(mount.controller.viewIfLoaded?.superview == nil)
		#expect(feedback.first?.parent == nil)
	}

	@Test func portraitNavigationIsOneShotAndBoundToClosingVideo() {
		let state = PortraitFullscreenCommentsSheet.DrawerState()
		state.queue(.userSpace(42), for: 1)
		#expect(state.takeRoute(for: 1) == .userSpace(42))
		#expect(state.takeRoute(for: 1) == nil)
		state.queue(.userSpace(42), for: 1)
		#expect(state.takeRoute(for: 2) == nil)
		state.queue(.userSpace(42), for: 2)
		state.cancelNavigation()
		#expect(state.takeRoute(for: 2) == nil)
	}

	@Test func portraitDrawerOnlyNotifiesForChangesWithinSession() {
		typealias Signals = PortraitFullscreenCommentsSheet.DrawerSession.Signals
		let initial = Signals(source: nil, count: 2, expanded: false, seek: nil)
		let next = Signals(source: nil, count: 3, expanded: true, seek: 12)
		var expansions = 0
		var notifications = 0
		var seeks: [TimeInterval?] = []
		for previous in [nil, initial, next, nil] as [Signals?] {
			next.deliverChanges(from: previous, expand: { expansions += 1 },
								notifyCount: { notifications += 1 }, seekChanged: { seeks.append($0) })
		}
		#expect(expansions == 1)
		#expect(notifications == 1)
		#expect(seeks == [12])
	}

	@Test func highlightCancelsOnReplacementAndDetach() async {
		let page = VideoDetailErrorController()
		var changes: [Int?] = []
		func select(_ id: Int) {
			page.highlight.update(id, wide: false, reveal: { changes.append($0) },
								  expire: { changes.append($0) })
		}
		select(1)
		let first = page.highlight.task
		select(2)
		let second = page.highlight.task
		page.detachPage()
		await first?.value
		await second?.value
		#expect(first?.isCancelled == true)
		#expect(second?.isCancelled == true)
		#expect(changes.isEmpty)
	}

	@Test func rootToastYieldsToCommentsAndErrorAlert() {
		let toast = ToastMessage(text: "Posted", style: .success)
		let error = ToastMessage(text: "Failed", style: .error)
		let root = VideoDetailErrorController.rootMessage
		#expect(root(toast, false, false) == toast)
		#expect(root(toast, true, false) == nil)
		#expect(root(toast, false, true) == nil)
		#expect(root(error, false, false) == nil)
	}

	@Test func compactDrawerRecoversOnlyForCurrentPresentation() async {
		let presentation = CommentZoomPresentation()
		let composer = VideoCommentComposerState()
		let lifetime = ContentLinkLifetime()
		var recoveries = 0
		func changed(_ presented: Bool) -> Task<Void, Never>? {
			VideoDetailView.compactDrawerChanged(
				presented, presentation: presentation, lifetime: lifetime, composer: composer
			) { recoveries += 1 }
		}

		presentation.isPresented = true
		let first = changed(true)
		composer.isExpanded = true
		presentation.isPresented = false
		_ = changed(false)
		#expect(!composer.isExpanded)

		presentation.isPresented = true
		composer.isExpanded = true
		let reopened = changed(true)
		_ = changed(false)
		#expect(composer.isExpanded)
		await first?.value
		await reopened?.value
		#expect(recoveries == 1)
	}

	@Test func rootToastRelayoutKeepsPlayerInteractive() {
		let overlay = VideoDetailToastOverlay(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
		overlay.semanticContentAttribute = .forceLeftToRight
		let message = ToastMessage(text: "Posted", style: .success)
		overlay.update(message, panelWidth: 300, immersiveInset: nil, motion: .current, animated: false)
		overlay.layoutIfNeeded()
		let toast = overlay.toast
		#expect(toast.center.x == 650 - DetailStageLayout.outerMargin)
		#expect(abs(toast.frame.maxY - (600 - DetailStageLayout.outerMargin)) < 0.000001)
		#expect(overlay.hitTest(toast.center, with: nil) == nil)

		overlay.update(message, panelWidth: nil, immersiveInset: 34, motion: .current, animated: false)
		overlay.layoutIfNeeded()
		#expect(toast.center.x == 400)
		#expect(abs(toast.frame.maxY - 434) < 0.000001)
		#expect(toast.alpha == 1)
		overlay.reset()
		#expect(toast.alpha == 0)
		#expect(toast.transform == .identity)
	}

	@Test func scrimReleasesPlayerAfterDismissalAndDetach() {
		let view = VideoDetailComposerDismissScrim.ScrimView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
		let point = CGPoint(x: 160, y: 90)
		let composer = VideoCommentComposerState()
		view.composer = composer
		#expect(view.hitTest(point, with: nil) == nil)
		composer.isExpanded = true
		#expect(view.hitTest(point, with: nil) === view)
		view.dismissComposer()
		#expect(!composer.isExpanded)
		#expect(view.hitTest(point, with: nil) == nil)

		composer.isExpanded = true
		view.composer = nil
		view.dismissComposer()
		#expect(composer.isExpanded)
		#expect(view.hitTest(point, with: nil) == nil)
	}
}

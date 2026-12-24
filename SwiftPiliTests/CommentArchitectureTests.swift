import Foundation
import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Observable
fileprivate final class CommentArchCounterBox {
	var value = 0
}

@MainActor
@Suite("Comment Architecture & Lifecycle", .serialized)
struct CommentArchitectureTests {
	private func makeComment(rpid: Int, mid: Int = 1001, message: String = "hello") throws -> CommentResult.CommentItem {
		try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":\(rpid),"oid":500,"mid":\(mid),"rcount":0,"like":0,"ctime":1700000000,
		 "member":{"mid":"\(mid)","uname":"User\(mid)","avatar":""},"content":{"message":"\(message)"}}
		""".utf8))
	}

	@Test func observationBinderStartResetsSuspendedStateAndResumeRecoversUpdates() async {
		let box = CommentArchCounterBox()
		let binder = ObservationBinder<Int>()
		var observed: [Int] = []

		binder.start(derive: { box.value }, apply: { value, _ in observed.append(value) })
		#expect(observed == [0])
		#expect(binder.isActive && !binder.isSuspended && binder.isObserving)

		binder.suspend()
		#expect(binder.isActive && binder.isSuspended && !binder.isObserving)

		box.value = 1
		await Task.yield()
		await Task.yield()
		#expect(observed == [0])

		binder.resume(forceApply: true)
		#expect(!binder.isSuspended && binder.isObserving)
		#expect(observed == [0, 1])

		box.value = 2
		for _ in 0..<20 where observed.last != 2 { await Task.yield() }
		#expect(observed == [0, 1, 2])

		// Calling start() on a suspended binder must never leave it permanently suspended.
		binder.suspend()
		#expect(binder.isSuspended)
		box.value = 3
		binder.start(derive: { box.value }, apply: { value, _ in observed.append(value) })
		#expect(!binder.isSuspended && binder.isObserving)
		#expect(observed.last == 3)

		box.value = 4
		for _ in 0..<20 where observed.last != 4 { await Task.yield() }
		#expect(observed.last == 4)
		binder.stop()
	}

	@Test func commentFeedStoreRespectsCursorEndRollsBackFailedSortAndRetainsThreadStores() async throws {
		let item1 = try makeComment(rpid: 101, message: "first")
		let item2 = try makeComment(rpid: 102, message: "second")
		var failSort = false
		let store = CommentFeedStore(defaultSort: .top) { _, sort, _ async throws(BiliError) in
			if sort == .latest && failSort {
				throw .apiError(code: -500, message: "boom")
			}
			return CommentResult(
				replies: [item1, item2],
				page: .init(count: 2, num: 1, size: 20),
				cursorIsEnd: true
			)
		}
		store.bind(source: .init(oid: 500, type: 1, key: "v1"))
		await store.loadInitial()?.value

		#expect(store.comments.map(\.rpid) == [101, 102])
		#expect(store.total == 2)
		#expect(!store.hasMore)

		// Failed sort switch must restore previous sort and rows instead of stranding empty.
		failSort = true
		await store.switchSort(to: .latest)?.value
		#expect(store.sort == .top)
		#expect(store.comments.map(\.rpid) == [101, 102])

		// Removal syncs total count cleanly.
		store.removeComment(rpid: 101)
		#expect(store.comments.map(\.rpid) == [102])
		#expect(store.total == 1)

		// Retained thread stores survive reopen for the same source and clear on rebind.
		let target = CommentThreadTarget(oid: 500, type: 1, root: item2)
		let firstThread = store.threadStore(for: target)
		let secondThread = store.threadStore(for: target)
		#expect(firstThread === secondThread)

		store.bind(source: .init(oid: 501, type: 1, key: "v2"))
		let reboundThread = store.threadStore(for: target)
		#expect(reboundThread !== firstThread)
	}

	@Test func commentDisplayPipelineAppliesCollapseAndHideConsistently() throws {
		let store = LocalContentFilterStore.shared
		let originalCollapse = store.collapseFilteredComments
		let originalEnabled = store.isEnabled
		let keyword = "zz_pipeline_unique_keyword_9981"
		let added = store.addCommentKeyword(keyword)
		defer {
			if let added { store.removeCommentKeyword(id: added.id) }
			store.collapseFilteredComments = originalCollapse
			store.isEnabled = originalEnabled
		}
		store.isEnabled = true

		let matched = try makeComment(rpid: 201, message: "contains \(keyword) text")
		let clean = try makeComment(rpid: 202, message: "normal comment")

		store.collapseFilteredComments = true
		let collapsedDecision = CommentDisplayPipeline.decision(for: matched, upMid: nil)
		if case .collapsedLocal = collapsedDecision {} else {
			Issue.record("Expected .collapsedLocal when collapseFilteredComments is enabled")
		}
		#expect(CommentDisplayPipeline.visibleComments(from: [matched, clean], upMid: nil).map(\.rpid) == [201, 202])

		store.collapseFilteredComments = false
		#expect(CommentDisplayPipeline.decision(for: matched, upMid: nil).isHidden)
		#expect(CommentDisplayPipeline.visibleComments(from: [matched, clean], upMid: nil).map(\.rpid) == [202])

		// Bypass ignores local filter.
		#expect(!CommentDisplayPipeline.decision(for: matched, upMid: nil, bypassContentFilter: true).isHidden)

		#expect(CommentDisplayPipeline.shouldShowFilterLoadMore(
			rawCount: 20, visibleCount: 2, closed: false, hasMore: true, isLoading: false
		))
		#expect(!CommentDisplayPipeline.shouldShowFilterLoadMore(
			rawCount: 20, visibleCount: 6, closed: false, hasMore: true, isLoading: false
		))
	}

	@Test func singleDraftComposerSupportsRateLimitCooldownAndDeliveryCheck() async {
		let composer = SingleDraftCommentComposer()
		composer.open()
		composer.text = "hello"

		var sendCount = 0
		let nextOutcome: SingleDraftCommentComposer.Outcome = .sendFailed(
			.rateLimited,
			.httpError(statusCode: 429, retryAfter: 45)
		)
		func makeConfig() -> CommentFeedPageController.Composer {
			composer.configuration(
				bezelAware: false,
				reduceTransparency: false,
				animated: false,
				isCurrent: { true },
				isVisible: { true },
				post: { _ in
					sendCount += 1
					return nextOutcome
				}
			)
		}

		makeConfig().panel.onSend()
		for _ in 0..<40 where composer.sendFeedback == nil { await Task.yield() }
		#expect(sendCount == 1)
		#expect(composer.sendFeedback?.failure == .rateLimited)
		#expect(composer.sendCooldown.isWaiting())

		// Cooldown blocks another immediate send.
		makeConfig().panel.onSend()
		await Task.yield()
		#expect(sendCount == 1)

		// Unconfirmed receipt requires explicit delivery check before resending.
		let second = SingleDraftCommentComposer()
		second.open()
		second.text = "ambiguous"
		var secondSends = 0
		let secondConfig = {
			second.configuration(
				bezelAware: false,
				reduceTransparency: false,
				animated: false,
				isCurrent: { true },
				isVisible: { true },
				post: { _ in
					secondSends += 1
					return .sendFailed(.unconfirmed, nil)
				}
			)
		}
		secondConfig().panel.onSend()
		for _ in 0..<40 where !second.needsDeliveryCheck { await Task.yield() }
		#expect(secondSends == 1)
		#expect(second.needsDeliveryCheck)
		#expect(secondConfig().panel.onCheckDelivery != nil)

		secondConfig().panel.onSend()
		await Task.yield()
		#expect(secondSends == 1)

		second.acknowledgeDeliveryCheck()
		#expect(!second.needsDeliveryCheck)
		#expect(second.sendFeedback == nil)
	}

	@Test func composerOverlayMountsAsChildInRouteHostWithoutGlobalModalPresentation() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		defer { window.isHidden = true; previous?.makeKey() }
		let routeVC = UIViewController()
		let nav = UINavigationController(rootViewController: routeVC)
		let childVC = UIViewController()
		routeVC.addChild(childVC)
		routeVC.view.addSubview(childVC.view)
		childVC.view.frame = routeVC.view.bounds
		childVC.didMove(toParent: routeVC)

		window.rootViewController = nav
		window.makeKeyAndVisible()
		window.layoutIfNeeded()

		let slot = CommentComposerDockSlot()
		let anchor = CommentKeyboardAccessoryPresenter.AnchorView(dockSlot: slot)
		childVC.view.addSubview(anchor)
		anchor.frame = CGRect(x: 0, y: 780, width: 390, height: 48)
		window.layoutIfNeeded()

		anchor.update(isPresented: true, maxWidth: 600)

		#expect(nav.presentedViewController == nil)
		#expect(routeVC.presentedViewController == nil)
		#expect(anchor.overlayController?.parent === routeVC)
		#expect(anchor.overlayController?.isMountedInHost == true)

		anchor.tearDown()
		#expect(anchor.overlayController?.isMountedInHost == false)
	}

	@Test func pageNavigationSheetDismissThenRunsWhenUnpresented() {
		let sheet = PageNavigationSheet()
		var ran = false
		sheet.dismissThen { ran = true }
		#expect(ran)
	}

	@Test func videoRevokeLoadForRouteDeparturePreservesCommentSourceForRecovery() throws {
		let model = VideoDetailViewModel()
		let info = try JSONDecoder().decode(VideoInfo.self, from: Data("""
		{
		  "bvid": "BV1xx411c7mD",
		  "aid": 777,
		  "cid": 888,
		  "title": "Test Video",
		  "pic": "",
		  "desc": "",
		  "duration": 120,
		  "pubdate": 1700000000,
		  "owner": { "mid": 1, "name": "UP", "face": "" },
		  "stat": { "view": 10, "danmaku": 0, "reply": 5, "favorite": 0, "coin": 0, "share": 0, "like": 0 },
		  "pages": []
		}
		""".utf8))
		let id = VideoID.bvid("BV1xx411c7mD")
		model.loadedID = id
		model.videoInfo = info
		model.commentMetadataSource = .init(videoID: id, aid: 777, generation: model.commentSourceGeneration)
		model.isLoading = true

		model.revokeLoadForRouteDeparture()

		#expect(!model.isLoading)
		#expect(model.hasCommentSource(for: id))
		let source = try #require(model.currentCommentSource)
		#expect(source.aid == 777)
		#expect(model.prepareCommentRequest(purpose: .initial, from: source) != nil)
	}

	@Test func commentFeedStoreRecordsNetworkCancellationFailureInsteadOfInfiniteSkeleton() async {
		let store = CommentFeedStore(defaultSort: .top) { _, _, _ async throws(BiliError) in
			throw .network(URLError(.cancelled))
		}
		store.bind(source: .init(oid: 900, type: 1, key: "net-cancel"))
		await store.loadInitial()?.value

		#expect(!store.isLoading)
		#expect(store.feedback.failure == .initial)
		#expect(!store.showsSkeletons)
	}

	@Test func composerOverlayUnconditionallyDismissesEvenWhenInteractionGuardIsFalse() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		defer { window.isHidden = true; previous?.makeKey() }
		let routeVC = UIViewController()
		let nav = UINavigationController(rootViewController: routeVC)
		window.rootViewController = nav
		window.makeKeyAndVisible()
		window.layoutIfNeeded()

		let slot = CommentComposerDockSlot()
		let anchor = CommentKeyboardAccessoryPresenter.AnchorView(dockSlot: slot)
		routeVC.view.addSubview(anchor)
		anchor.frame = CGRect(x: 0, y: 760, width: 390, height: 48)
		window.layoutIfNeeded()

		var collapsed = 0
		let panel = CommentComposerPanelView()
		panel.apply(CommentComposerPanelConfiguration(
			text: "", pictures: [], placeholder: "", replyBanner: nil,
			isSending: false, sendError: nil, sendFeedback: nil, cooldownDeadline: nil,
			focusCommand: nil, autoFocusOnAppear: false, reduceTransparency: false,
			uploadScope: nil, isInteractionCurrent: { false }, savedSelection: nil,
			readPictures: { [] }, onTextChange: { _ in }, onPicturesChange: { _ in },
			onSelectionChange: { _ in }, onCancelReply: nil,
			onCollapse: { collapsed += 1 }, onSend: {}, onCheckDelivery: nil
		))
		slot.attach(panel)
		anchor.update(isPresented: true, maxWidth: 600)

		let overlay = try #require(anchor.overlayController)
		#expect(overlay.isMountedInHost)

		// Even though isInteractionCurrent() is false, collapsing from overlay must succeed.
		panel.requestCollapseFromOverlay()
		#expect(collapsed == 1)

		// Animated dismissal must immediately disable scrim/overlay interaction before completion.
		anchor.update(isPresented: false, maxWidth: 600)
		#expect(!overlay.view.isUserInteractionEnabled)
		anchor.tearDown()
	}

	@Test func commentDrawerMountsWhenStackArrivesAfterInitialNilUpdate() throws {
		let drawer = CommentDrawerViewController()
		let presentation = CommentZoomPresentation()
		presentation.isPresented = true
		let config = CommentDrawerConfiguration(
			presentation: presentation,
			isPresented: true,
			allowsInteractiveDismissal: true,
			reducesMotion: true,
			interfaceStyle: .light,
			onPresentationChanged: { _ in },
			onDismissed: {}
		)

		drawer.update(config, stack: nil)
		#expect(drawer.host == nil)

		let root = CommentReplyRoot(config: .init(), linksCurrent: { true })
		let stack = CommentReplyStack(
			content: CommentReplyContent(
				presentation: CommentZoomPresentation(),
				root: root,
				destination: nil,
				ownsKeyboardSafeArea: true,
				onDismissed: {}
			),
			reducesMotion: true,
			environment: .init(),
			parentLink: nil,
			defersLinks: false,
			threadLinks: ContentLinkLifetime()
		)
		drawer.update(config, stack: stack)
		#expect(drawer.host != nil)
		drawer.teardown()
	}
}

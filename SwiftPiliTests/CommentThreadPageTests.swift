import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native comment thread page")
struct CommentThreadPageTests {
	private func comment(_ id: Int, mid: Int = 8888, uname: String = "Author", avatar: String = "") throws -> CommentResult.CommentItem {
		try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":\(id),"oid":123,"mid":\(mid),"rcount":1,"like":0,"ctime":1700000000,
		 "member":{"mid":"\(mid)","uname":"\(uname)","avatar":"\(avatar)"},"content":{"message":"Body"}}
		""".utf8))
	}

	@Test func nativeThreadRouteConfiguresAndTearsDownPage() throws {
		let target = CommentThreadRouteTarget(oid: 123, type: 17, upMid: nil,
											  highlightRpid: nil, root: try comment(51))
		let input = NativeRouteInput(destination: .thread(target),
									 coordinator: AppCoordinator(playbackHookProvider: { nil }),
									 environment: .init(), motion: .current, bottomInset: 34,
									 scrollTick: 0, covers: CoverPresentationStore.shared.presentation)
		let route = input.makePage()
		let page = try #require(route.controller as? CommentThreadPageController)
		route.apply(input, initial: true)
		#expect(page.feed.config.keyboardDismissMode == .interactive)
		let host = try #require(page.view.subviews.compactMap { $0 as? ContentFilterUndoToastHost }.first)
		route.detach()
		#expect(host.superview == nil)
	}

	@Test func localDraftBelongsToOneThread() {
		let page = CommentThreadPageController()
		defer { page.tearDown() }
		let id = CommentThreadTarget.Identity(oid: 123, type: 17, rootRpid: 51)
		let first = page.localStore(for: id)
		first.commentText = "draft"
		#expect(page.localStore(for: id) === first)
		let next = page.localStore(for: .init(oid: 123, type: 17, rootRpid: 52))
		#expect(next !== first && next.commentText.isEmpty)
	}

	@Test func redisplayKeepsDraftAndUndoHostButUpdatesLinks() throws {
		let page = CommentThreadPageController()
		let target = CommentThreadTarget(oid: 123, type: 17, root: try comment(51))
		let input = CommentThreadPageController.Input(target: target)
		var opens: [String] = []
		let url = try #require(URL(string: "https://example.org"))
		page.display(input, environment: .init(openURL: { _ in opens.append("first") }), animated: false)
		let store = page.localStore(for: target.id)
		store.commentText = "draft"
		let host = try #require(page.view.subviews.compactMap { $0 as? ContentFilterUndoToastHost }.first)
		page.feed.hostEnvironment.openURL?(url)
		let next = CommentFeedEnvironment(snapshot: .init(colorScheme: .dark, horizontalSizeClass: .regular),
										  openURL: { _ in opens.append("next") })
		page.display(input, environment: next, animated: true)
		page.feed.hostEnvironment.openURL?(url)
		#expect(opens == ["first", "next"])
		#expect(page.localStore(for: target.id) === store && store.commentText == "draft")
		#expect(page.feed.config.keyboardDismissMode == .interactive)
		#expect(page.view.subviews.filter { $0 is ContentFilterUndoToastHost }.count == 1)
		#expect(host.superview === page.view)
		CommentPresentationBridge<CommentThreadPageController>.dismantleUIViewController(page, coordinator: ())
		#expect(host.superview == nil)
	}

	@Test func embeddedUndoRespectsPresenterAndCommittedExit() throws {
		let page = CommentThreadPageController()
		defer { page.tearDown() }
		let session = CommentThreadNavigationSession()
		let target = CommentThreadTarget(oid: 123, type: 17, root: try comment(51))
		var input = CommentThreadPageController.Input(target: target, isStandalonePage: false,
													  navigationSession: session, presentsUndo: false)
		page.display(input, environment: .init(), animated: false)
		#expect(!page.view.subviews.contains { $0 is ContentFilterUndoToastHost })
		input.presentsUndo = true
		page.display(input, environment: .init(), animated: false)
		let host = try #require(page.view.subviews.compactMap { $0 as? ContentFilterUndoToastHost }.first)
		session.end()
		page.display(input, environment: .init(), animated: false)
		#expect(host.superview == nil)
	}

	@Test func reusedRowForwardsCurrentActionsButCannotDeleteReplacementReply() async throws {
		let context = CommentThreadStore.Context(oid: 123, root: try comment(51), type: 17)
		let result = CommentResult(replies: [try comment(52)], page: .init(count: 1, num: nil, size: nil), cursorIsEnd: true)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in result }))
		await store.loadMore(in: context)
		let page = CommentThreadPageController()
		var profiles: [String] = []
		func update(_ name: String) {
			let content = CommentThreadContent(thread: store, threadContext: context, onAvatarTap: { _ in profiles.append(name) })
			page.update(content, environment: .init())
		}
		update("old")
		let (first, make) = try reviewedRow(page.feed)
		let row = make()
		update("new")
		row.onAvatarTap?(8888)
		let refresh = try #require(store.prepareRefresh(in: context))
		await store.perform(refresh)
		row.onDelete?()
		row.onAvatarTap?(8888)
		update("latest")
		let (latest, makeLatest) = try reviewedRow(page.feed)
		#expect(latest.needsUpdate(from: first))
		let replacement = makeLatest()
		replacement.onAvatarTap?(8888)
		page.tearDown()
		replacement.onAvatarTap?(8888)
		replacement.onDelete?()
		#expect(profiles == ["new", "latest"])
		#expect(store.replies.map(\.rpid) == [52])
	}

	@Test func defaultAvatarTapSeedsProfileCollapsesComposerAndNavigates() async throws {
		let replyMid = 771122
		let replyFace = "https://i0.hdslb.com/bfs/face/seed_test.jpg"
		let root = try comment(61, mid: 1001, uname: "RootUser")
		let reply = try comment(62, mid: replyMid, uname: "ReplyUser", avatar: replyFace)
		let context = CommentThreadStore.Context(oid: 123, root: root, type: 1)
		let result = CommentResult(replies: [reply], page: .init(count: 1, num: nil, size: nil), cursorIsEnd: true)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in result }))
		await store.loadMore(in: context)

		let app = AppCoordinator(playbackHookProvider: { nil })
		let editor = CommentThreadEditor()
		editor.focus.request()
		var expansionChanges: [Bool] = []
		let page = CommentThreadPageController()
		defer { page.tearDown() }
		let content = CommentThreadContent(
			thread: store,
			threadContext: context,
			onComposerExpansionChanged: { expansionChanges.append($0) },
			editor: editor
		)
		page.update(content, environment: .init(coordinator: app))

		let (first, make) = try reviewedRow(page.feed)
		let row = make()
		row.onAvatarTap?(replyMid)

		#expect(!editor.isExpanded)
		#expect(expansionChanges == [false])
		#expect(app.stack(for: app.selectedTab) == [.userSpace(replyMid)])
		let seed = try #require(UserSpaceSeedCache.profileSeed(for: replyMid))
		#expect(seed.name == "ReplyUser")
		#expect(seed.face == replyFace)
	}

	@Test func embeddedThreadNavigationKeepsReplyPresentationOpen() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let nav = CommentReplyNavigationController()
		window.rootViewController = nav
		window.isHidden = false
		defer {
			CommentPresentationBridge<CommentReplyNavigationController>.dismantleUIViewController(nav, coordinator: ())
			window.isHidden = true
		}

		let replyMid = 882233
		let replyFace = "https://i0.hdslb.com/bfs/face/embedded_seed.jpg"
		let rootComment = try comment(71, mid: 2001, uname: "RootAuthor")
		let reply = try comment(72, mid: replyMid, uname: "ThreadReplyAuthor", avatar: replyFace)
		let target = CommentThreadTarget(oid: 456, type: 1, root: rootComment)
		let storeContext = CommentThreadStore.Context(oid: 456, root: rootComment, type: 1)
		let result = CommentResult(replies: [reply], page: .init(count: 1, num: nil, size: nil), cursorIsEnd: true)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in result }))
		await store.loadMore(in: storeContext)

		let app = AppCoordinator(playbackHookProvider: { nil })
		let intent = CommentZoomPresentation()
		intent.isPresented = true
		let links = ContentLinkLifetime()
		let root = CommentReplyRoot(config: .init(), linksCurrent: { true })
		let destination = CommentReplyDestination(
			target: target,
			header: .init(isWideLayout: false, anchors: intent.anchors, onBack: {}, onClose: {}),
			retainedStore: store,
			isCurrent: { intent.isPresented }
		)
		let content = CommentReplyContent(presentation: intent, root: root, destination: destination, onDismissed: {})
		nav.apply(.init(content: content, reducesMotion: true, environment: .init(coordinator: app),
						parentLink: nil, defersLinks: false, threadLinks: links))

		let threadPage = try #require(nav.topViewController as? CommentThreadPageController)
		let (_, make) = try reviewedRow(threadPage.feed)
		make().onAvatarTap?(replyMid)

		#expect(intent.isPresented)
		#expect(nav.topViewController === threadPage)
		#expect(app.stack(for: app.selectedTab) == [.userSpace(replyMid)])
		let seed = try #require(UserSpaceSeedCache.profileSeed(for: replyMid))
		#expect(seed.name == "ThreadReplyAuthor")
		#expect(seed.face == replyFace)

		let linkURL = try #require(URL(string: "https://space.bilibili.com/99001"))
		threadPage.feed.hostEnvironment.openURL?(linkURL)
		#expect(intent.isPresented)
		#expect(nav.topViewController === threadPage)
		#expect(app.stack(for: app.selectedTab) == [.userSpace(replyMid), .userSpace(99001)])
	}
}

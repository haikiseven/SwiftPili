import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native dynamic comment sheet")
struct DynamicCommentPageTests {
	private let source = DynamicCommentSession.Source(dynamicID: "42", oid: 123, type: 12)
	private let actions = DynamicCommentPageState.Actions(close: {}, openProfile: { _ in }, preview: { _ in }, cancelLinks: {})

	private func fixture() throws -> DynamicCommentSession {
		let item = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":51,"oid":123,"mid":8888,"rcount":2,"like":0,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
		""".utf8))
		let result = CommentResult(replies: [item], page: .init(count: 1, num: nil, size: nil), cursorIsEnd: true)
		return DynamicCommentSession(source: source) { _, _, _ in result }
	}

	@Test func commentSourceUsesBasicIDAndKeepsDynamicIdentity() throws {
		func resolve(_ basic: String) throws -> DynamicCommentSession.Source? {
			let item = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
			{"id_str":"42","basic":\(basic)}
			""".utf8))
			return DynamicCommentPageState.source(for: item)
		}
		let article = try resolve(#"{"comment_id_str":"123","comment_type":12}"#)
		#expect(article == source)
		let fallback = try resolve(#"{"comment_id_str":"123"}"#)
		#expect(fallback?.type == 17)
		for id in ["", "invalid", "0", "-1"] {
			let invalid = try resolve("{\"comment_id_str\":\"\(id)\"}")
			#expect(invalid == nil)
		}
	}

	@Test func rootReusesNativeControllerAndRetiresEditorForClosedThread() async throws {
		let session = DynamicCommentSession(source: source) { (_, _, _) async throws(BiliError) -> CommentResult in
			throw .apiError(code: 12002, message: "closed")
		}
		var loggedIn = false
		let state = DynamicCommentPageState(session: session, isLoggedIn: { loggedIn })
		let nav = CommentReplyNavigationController()
		defer { nav.retire() }
		let links = ContentLinkLifetime()
		func render() {
			nav.apply(.init(content: state.content(upMid: nil, animated: false, actions: actions), reducesMotion: true,
							environment: .init(), parentLink: nil, defersLinks: false, threadLinks: links))
		}
		render()
		let page = try #require(nav.topViewController as? DynamicCommentPageController)
		#expect(page.dock == nil)
		#expect(page.feed.config.keyboardDismissMode == .interactive)
		loggedIn = true
		render()
		let dock = try #require(page.dock)
		state.draft.open()
		state.draft.text = "Draft"
		for _ in 0..<50 where dock.panel.textView.text != "Draft" { await Task.yield() }
		#expect(page.dock === dock && dock.panel.textView.text == "Draft")
		await session.start()?.value
		render()
		#expect(session.closed && nav.topViewController === page)
		#expect(page.dock == nil && page.feed.orderedItemIDs.isEmpty)
	}

	@Test func nativeRowOpensHighlightedReplyAndRejectsEventsAfterRefresh() async throws {
		let session = try fixture()
		await session.start()?.value
		let state = DynamicCommentPageState(session: session, isLoggedIn: { true })
		var profiles: [Int] = []
		var cancelled = 0
		var preview: ImagePreviewItem?
		let handlers = DynamicCommentPageState.Actions(close: {}, openProfile: { profiles.append($0) },
													   preview: { preview = $0 }, cancelLinks: { cancelled += 1 })
		func content() -> CommentReplyContent { state.content(upMid: 8888, animated: false, actions: handlers) }
		let root = content().root
		let page = try #require(root.make() as? DynamicCommentPageController)
		defer { page.tearDown() }
		root.update(page, .init())
		let (_, make) = try reviewedRow(page.feed)
		let row = make()
		#expect(row.upMid == 8888)
		row.onAvatarTap?(8888)
		let image = ImagePreviewItem(urls: [], index: 0)
		row.onImageTap?(image)
		#expect(profiles == [8888] && preview == image)
		row.onReply?(row.comment)
		#expect(state.draft.isExpanded && state.draft.replyTarget?.rpid == 51)
		state.draft.text = "Keep"
		row.onOpenReply?(row.comment, 52)
		let thread = try #require(content().destination)
		#expect(!root.linksCurrent() && thread.isCurrent() && cancelled == 1)
		#expect(thread.target.oid == 123 && thread.target.type == 12 && thread.target.highlightRpid == 52)
		#expect(!state.draft.isExpanded && state.draft.text == "Keep")
		thread.header.onBack()
		#expect(root.linksCurrent() && !thread.isCurrent())
		await session.refresh()?.value
		row.onDelete?()
		row.onViewThread?(row.comment)
		row.onReply?(row.comment)
		#expect(session.comments.count == 1 && state.replies.target == nil && !state.draft.isExpanded)
	}

	@Test func onlyCurrentRootRetiresNestedRoute() async throws {
		let navigation = DynamicCommentNavigation()
		func makePage() throws -> DynamicCommentPageController {
			let content = navigation.content(source: source, upMid: nil, animated: false, actions: actions)
			return try #require(content.root.make() as? DynamicCommentPageController)
		}
		let old = try makePage()
		let current = try makePage()
		let session = try fixture()
		await session.start()?.value
		let comment = try #require(session.comments.first)
		navigation.open(.init(oid: source.oid, type: source.type, root: comment, highlightRpid: nil))
		old.tearDown()
		#expect(navigation.replies.presentation.isPresented)
		current.tearDown()
		#expect(!navigation.replies.presentation.isPresented && navigation.replies.target == nil)
	}

	@Test func rootObservesLoadsAndReusedRowsUseCurrentPageActions() async throws {
		let session = try fixture()
		let state = DynamicCommentPageState(session: session, isLoggedIn: { true })
		let nav = CommentReplyNavigationController()
		let links = ContentLinkLifetime()
		var events: [String] = []
		func render(_ label: String) {
			let actions = DynamicCommentPageState.Actions(close: {}, openProfile: { _ in events.append(label) },
														 preview: nil, cancelLinks: {})
			let content = state.content(upMid: nil, animated: false, actions: actions)
			nav.apply(.init(content: content, reducesMotion: true, environment: .init(),
							parentLink: nil, defersLinks: false, threadLinks: links))
		}
		render("old")
		let page = try #require(nav.topViewController as? DynamicCommentPageController)
		await session.start()?.value
		for _ in 0..<100 where page.feed.orderedItemIDs.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
		let (_, make) = try reviewedRow(page.feed)
		let row = make()
		render("current")
		row.onAvatarTap?(8888)
		row.onViewThread?(row.comment)
		let previous = try #require(state.content(upMid: nil, animated: false, actions: actions).destination)
		previous.header.onBack()
		row.onViewThread?(row.comment)
		let next = try #require(state.content(upMid: nil, animated: false, actions: actions).destination)
		previous.header.onBack()
		#expect(!previous.isCurrent() && next.isCurrent())
		next.header.onBack()
		nav.retire()
		row.onAvatarTap?(8888)
		row.onViewThread?(row.comment)
		row.onReply?(row.comment)
		row.onDelete?()
		#expect(events == ["current"] && state.replies.target == nil)
		#expect(!state.draft.isExpanded && session.comments.count == 1)
	}
}

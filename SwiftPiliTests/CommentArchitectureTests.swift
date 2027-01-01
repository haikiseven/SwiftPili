import Foundation
import Observation
import os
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
	@Test func repeatedAdjacentEmotesInCommentRowRenderAsDistinctAttachments() throws {
		let json = """
		{
			"rpid": 999111,
			"oid": 500,
			"mid": 1001,
			"rcount": 0,
			"like": 0,
			"ctime": 1700000000,
			"member": {"mid": "1001", "uname": "Tester", "avatar": ""},
			"content": {
				"message": "[doge][doge][doge]",
				"emote": {
					"[doge]": {
						"text": "[doge]",
						"url": "https://i0.hdslb.com/bfs/emote/test_doge.png",
						"meta": {"size": 1, "alias": "doge"}
					}
				}
			}
		}
		"""
		let item = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
		let row = NativeCommentRow(configuration: NativeCommentCellConfiguration(
			row: CommentRowView(comment: item, bypassContentFilter: true),
			openURL: { _ in },
			openProfile: { _ in }
		))
		row.frame = CGRect(x: 0, y: 0, width: 360, height: 120)
		row.layoutIfNeeded()

		func findEmoteLabel(in view: UIView) -> UILabel? {
			if let label = view as? UILabel,
			   let attr = label.attributedText,
			   attr.string.contains("\u{FFFC}") {
				return label
			}
			for sub in view.subviews {
				if let found = findEmoteLabel(in: sub) { return found }
			}
			return nil
		}

		let label = try #require(findEmoteLabel(in: row))
		let attributed = try #require(label.attributedText)
		#expect(attributed.length == 3)
		var attachments: [NSTextAttachment] = []
		attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
			#expect(range.length == 1)
			if let att = value as? NSTextAttachment {
				attachments.append(att)
			}
		}
		#expect(attachments.count == 3)
		#expect(attachments[0] !== attachments[1] && attachments[1] !== attachments[2])
		let width = label.sizeThatFits(CGSize(width: 360, height: 100)).width
		let singleWidth = attachments[0].bounds.width
		#expect(width >= singleWidth * 2.5)
	}

	@Test func unclosedBracketBeforeEmoteDoesNotSwallowFollowingEmotes() throws {
		let json = """
		{
			"rpid": 999112,
			"oid": 500,
			"mid": 1001,
			"rcount": 0,
			"like": 0,
			"ctime": 1700000001,
			"member": {"mid": "1001", "uname": "Tester", "avatar": ""},
			"content": {
				"message": "[测试 [doge][doge]",
				"emote": {
					"[doge]": {
						"text": "[doge]",
						"url": "https://i0.hdslb.com/bfs/emote/test_doge.png",
						"meta": {"size": 1, "alias": "doge"}
					}
				}
			}
		}
		"""
		let item = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
		let row = NativeCommentRow(configuration: NativeCommentCellConfiguration(
			row: CommentRowView(comment: item, bypassContentFilter: true),
			openURL: { _ in },
			openProfile: { _ in }
		))
		row.frame = CGRect(x: 0, y: 0, width: 360, height: 120)
		row.layoutIfNeeded()

		func findEmoteLabel(in view: UIView) -> UILabel? {
			if let label = view as? UILabel,
			   let attr = label.attributedText,
			   attr.string.contains("\u{FFFC}") {
				return label
			}
			for sub in view.subviews {
				if let found = findEmoteLabel(in: sub) { return found }
			}
			return nil
		}

		let label = try #require(findEmoteLabel(in: row))
		let attributed = try #require(label.attributedText)
		#expect(attributed.string == "[测试 \u{FFFC}\u{FFFC}")
		var attachments: [NSTextAttachment] = []
		attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
			if let att = value as? NSTextAttachment {
				#expect(range.length == 1)
				attachments.append(att)
			}
		}
		#expect(attachments.count == 2)
		#expect(attachments[0] !== attachments[1])
	}

	@Test(arguments: [CommentSort.top, .latest])
	func uninitializedVideoCommentPageRetriesInTheSameOrder(sort: CommentSort) async throws {
		let raw = Data(#"{"code":0,"data":{"page":{"num":0,"size":0,"count":0,"acount":0},"mode":0,"replies":null}}"#.utf8)
		let invalid = try #require(JSONDecoder().decode(BiliResponse<CommentResult>.self, from: raw).data)
		let recovered = try JSONDecoder().decode(CommentResult.self, from: Data("""
		{"page":{"num":1,"size":20,"count":3},"replies":[
			{"rpid":101,"mid":17,"rcount":2,"member":{"mid":"17","uname":"User","avatar":""},"content":{"message":"Root"}}
		]}
		""".utf8))
		let calls = OSAllocatedUnfairLock(initialState: [String]())
		let result = try await CommentAPI.getComments(oid: 98271, sort: sort.apiValue, authentication: .anonymous) { endpoint, policy in
			calls.withLock { $0.append(endpoint.path) }
			#expect(policy == .isolated)
			#expect(endpoint.params["oid"] == "98271")
			if endpoint.path == "/x/v2/reply" {
				#expect(endpoint.params["sort"] == String(sort.apiValue))
				return recovered
			}
			#expect(endpoint.params["mode"] == (sort == .top ? "3" : "2"))
			return invalid
		}
		#expect(calls.withLock { $0 } == ["/x/v2/reply/wbi/main", "/x/v2/reply"])
		#expect(result.repliesWithPinned.map(\.rpid) == [101])
		#expect(result.page?.count == 3 && result.nextPage == nil)
	}

	@Test func missingVideoCommentPayloadOnBothEndpointsAllowsRetry() async throws {
		let missing = try JSONDecoder().decode(CommentResult.self, from: Data("{}".utf8))
		let calls = OSAllocatedUnfairLock(initialState: [String]())
		do {
			_ = try await CommentAPI.getComments(oid: 98272) { endpoint, _ in
				calls.withLock { $0.append(endpoint.path) }
				return missing
			}
			Issue.record("An invalid response was published as an empty comment list")
		} catch {
			guard case .decodingFailed = error else { throw error }
		}
		#expect(calls.withLock { $0 } == ["/x/v2/reply/wbi/main", "/x/v2/reply"])
		let item = try makeComment(rpid: 102)
		let retry = try await CommentAPI.getComments(oid: 98272) { endpoint, _ in
			#expect(endpoint.path == "/x/v2/reply/wbi/main")
			return CommentResult(replies: [item])
		}
		#expect(retry.replies?.first?.rpid == item.rpid)
	}

	@Test func validEmptyPinnedAndLaterPagesDoNotSwitchCommentEndpoints() async throws {
		let pinned = try makeComment(rpid: 103)
		let empty = CommentResult(replies: nil, page: .init(count: 0, num: 1, size: 20))
		for result in [empty, CommentResult(topReplies: [pinned]), CommentResult(cursorIsEnd: true)] {
			let response = try await CommentAPI.getComments(oid: 98273) { endpoint, _ in
				#expect(endpoint.path == "/x/v2/reply/wbi/main")
				return result
			}
			#expect(response.repliesWithPinned.map(\.rpid) == result.repliesWithPinned.map(\.rpid))
		}
		let terminal = try await CommentAPI.getComments(oid: 98274, page: .wbi(number: 2, offset: "opaque")) { endpoint, _ in
			#expect(endpoint.path == "/x/v2/reply/wbi/main")
			return CommentResult(replies: [pinned], cursorNextOffset: "opaque", cursorIsEnd: false)
		}
		#expect(terminal.nextPage == nil)
	}

	@Test(arguments: [12002, 12061])
	func closedVideoCommentsDoNotTriggerFallback(code: Int) async throws {
		do {
			_ = try await CommentAPI.getComments(oid: 98275) { (endpoint, _) async throws(BiliError) in
				#expect(endpoint.path == "/x/v2/reply/wbi/main")
				throw .apiError(code: code, message: "Closed")
			}
			Issue.record("A closed comment section was treated as open")
		} catch {
			#expect(VideoDetailViewModel.isClosedCommentsError(error))
		}
	}

	@Test func twoListsForSameVideoRetainSeparateOffsetsThroughFailedSortAndRetry() async throws {
		let first = try makeComment(rpid: 101)
		let second = try makeComment(rpid: 102)
		func list(_ offset: String, failOnce: Bool) -> CommentFeedStore {
			let attempts = OSAllocatedUnfairLock(initialState: 0)
			let store = CommentFeedStore(defaultSort: .top) { source, sort, page async throws(BiliError) in
				try await CommentAPI.getComments(oid: source.oid, sort: sort.apiValue, page: page) {
					(endpoint, _) async throws(BiliError) in
					if sort == .latest { throw .network(URLError(.timedOut)) }
					#expect(endpoint.path == "/x/v2/reply/wbi/main")
					guard let value = endpoint.params["pagination_str"] else {
						return CommentResult(replies: [first], topReplies: [first], cursorNextOffset: offset, cursorIsEnd: false)
					}
					let decoded = try? JSONDecoder().decode([String: String].self, from: Data(value.utf8))
					#expect(decoded?["offset"] == offset)
					if failOnce, attempts.withLock({ $0 += 1; return $0 }) == 1 {
						throw .network(URLError(.timedOut))
					}
					return CommentResult(replies: [first, second], cursorNextOffset: "unused", cursorIsEnd: true)
				}
			}
			store.bind(source: .init(oid: 89123))
			return store
		}
		let a = list(#"{"type":3,"direction":1}"#, failOnce: true)
		let b = list("second+/=", failOnce: false)
		await a.loadInitial()?.value
		await b.loadInitial()?.value
		#expect(a.comments.first?.isPinned == true && a.comments.count == 1)
		await a.switchSort(to: .latest)?.value
		#expect(a.sort == .top && a.feedback.failure == .refresh)
		await a.loadMore()?.value
		#expect(a.feedback.failure == .pagination && a.comments.count == 1)
		await b.loadMore()?.value
		await a.retry()?.value
		for store in [a, b] {
			#expect(store.comments.map(\.rpid) == [101, 102])
			#expect(store.comments.first?.isPinned == true)
			#expect(!store.hasMore && store.loadMore() == nil)
		}
	}

	@Test func cursorEndOnAnEmptySecondPagePreservesTheFirstThread() async throws {
		let first = try JSONDecoder().decode(CommentResult.self, from: Data("""
		{"cursor":{"all_count":3,"is_end":false,"pagination_reply":{"next_offset":"after-root"}},
		 "replies":[{"rpid":320,"mid":1,"rcount":2,"member":{"mid":"1","uname":"User","avatar":""},"content":{"message":"Root"}}]}
		""".utf8))
		let store = CommentFeedStore(defaultSort: .top) { source, sort, page async throws(BiliError) in
			try await CommentAPI.getComments(oid: source.oid, sort: sort.apiValue, page: page) { endpoint, _ in
				#expect(endpoint.path == "/x/v2/reply/wbi/main")
				return page == .first ? first : CommentResult(replies: nil, cursorIsEnd: true)
			}
		}
		store.bind(source: .init(oid: 320))
		await store.loadInitial()?.value
		#expect(store.page == .wbi(number: 2, offset: "after-root"))
		await store.loadMore()?.value
		#expect(store.comments.map(\.rpid) == [320] && store.total == 3)
		#expect(store.feedback.failure == nil && !store.hasMore)
	}

	@Test func legacyPageNumbersStayOnFallbackUntilRefresh() async throws {
		let row = try makeComment(rpid: 321)
		let auth = UserAPI.RelationMutationAuthentication.makeForTesting(csrf: "fixture", cookie: "fixture=article")
		let calls = OSAllocatedUnfairLock(initialState: [String]())
		let request: CommentAPI.ListRequest = { (endpoint, policy) async throws(BiliError) in
			#expect(endpoint.headers == auth.headers && policy == .isolated)
			calls.withLock { $0.append(endpoint.params["pn"] ?? "wbi") }
			guard let number = endpoint.params["pn"].flatMap(Int.init) else {
				throw .network(URLError(.timedOut))
			}
			#expect(endpoint.path == "/x/v2/reply" && endpoint.params["type"] == "12")
			#expect(endpoint.params["pagination_str"] == nil)
			return CommentResult(replies: [row], page: .init(count: 23, num: number, size: 20))
		}
		let first = try await CommentAPI.getComments(oid: 82, type: 12, authentication: .account(auth), request: request)
		let page = try #require(first.nextPage)
		let last = try await CommentAPI.getComments(oid: 82, type: 12, page: page, authentication: .account(auth), request: request)
		#expect(last.nextPage == nil)
		_ = try await CommentAPI.getComments(oid: 82, type: 12, authentication: .account(auth), request: request)
		#expect(calls.withLock { $0 } == ["wbi", "1", "2", "wbi", "1"])
	}

	@Test func cancelledFirstPageDoesNotStartLegacyRequest() async {
		do {
			_ = try await CommentAPI.getComments(oid: 9123) { (endpoint, _) async throws(BiliError) in
				#expect(endpoint.path == "/x/v2/reply/wbi/main")
				throw .network(URLError(.cancelled))
			}
			Issue.record("Cancellation must reach the original list")
		} catch {
			#expect(error.isCancellation)
		}
	}

	@Test func publicReplyCheckFindsServerIDWithoutDecodingProfileOrText() async throws {
		let response = Data(#"{"code":0,"data":{"rpid_str":"9007199254740993"}}"#.utf8)
		let sent = try JSONDecoder().decode(BiliResponse<PostCommentResult>.self, from: response)
		let id = try #require(sent.data?.rpid)
		#expect(id == 9_007_199_254_740_993)
		let visibility = await CommentAPI.lookupVisibility(rpid: id, root: 123) { page, size, _ in
			switch (page, size) {
			case (1, 49):
				return Data(#"{"code":0,"data":{"page":{"count":42,"size":20,"num":1},"replies":[{"rpid":200}]}}"#.utf8)
			case (3, 20):
				return Data(#"{"code":0,"data":{"page":{"num":3},"replies":[{"rpid":201}]}}"#.utf8)
			case (2, 20):
				return Data(#"{"code":0,"data":{"page":{"num":2},"replies":[{"rpid":"9007199254740993","member":null}]}}"#.utf8)
			default:
				Issue.record("Unexpected reply page or page size")
				return nil
			}
		}
		#expect(visibility == .visible)
	}

	@Test func publicReplyCheckDoesNotInferModerationFromMissingPagesOrEmptyReplies() async {
		let partial = await CommentAPI.lookupVisibility(rpid: 888, root: 123) { page, _, _ in
			#expect([1, 10, 9].contains(page))
			return Data(#"{"code":0,"data":{"page":{"count":200,"size":20},"replies":[{"rpid":100}]}}"#.utf8)
		}
		#expect(partial == .unknown)
		let missing = await CommentAPI.lookupVisibility(rpid: 888, root: 123) { _, _, _ in
			Data(#"{"code":0,"data":{"page":{"count":0},"replies":null}}"#.utf8)
		}
		#expect(missing == .notFound)
		let failed = await CommentAPI.lookupVisibility(rpid: 888, root: 123) { _, _, _ in
			Data(#"{"code":-412,"data":{"replies":[{"rpid":888}]}}"#.utf8)
		}
		#expect(failed == .unknown)
		for result in [partial, missing, failed] {
			let outcome = await CommentVisibilityChecker.probe(delays: [0, 0, 0], isCurrent: { true }) { result }
			var message: String?
			CommentVisibilityChecker.report(outcome, afterPosting: true) { text, _ in message = text }
			#expect(message == String(localized: "Comment posted. Public visibility is not yet confirmed."))
		}
	}

	@Test func olderIDsDoNotEndCursorSearchAndPinnedRepliesAreRecognized() async {
		let visibility = await CommentAPI.lookupVisibility(rpid: 888, root: nil) { page, _, offset in
			if page == 1 {
				return Data(#"{"code":0,"data":{"replies":[{"rpid":1}],"cursor":{"pagination_reply":{"next_offset":"next"}}}}"#.utf8)
			}
			#expect(page == 2 && offset == "next")
			return Data(#"{"code":0,"data":{"top_replies":[{"rpid":50,"replies":[{"rpid_str":"888"}]}]}}"#.utf8)
		}
		#expect(visibility == .visible)
	}

	@Test func topLevelVisibilityFallsBackToDirectRootLookupWhenAnonymousMainTruncates() async {
		let truncatedMain: @Sendable (Int, Int, String?) async -> Data? = { _, _, _ in
			Data(#"{"code":0,"data":{"replies":[{"rpid":1},{"rpid":2},{"rpid":3}],"cursor":{"is_end":true}}}"#.utf8)
		}
		let visible = await CommentAPI.lookupVisibility(rpid: 888, root: nil, fetch: truncatedMain) {
			Data(#"{"code":0,"data":{"root":{"rpid_str":"888"}}}"#.utf8)
		}
		#expect(visible == .visible)

		let missing = await CommentAPI.lookupVisibility(rpid: 888, root: nil, fetch: truncatedMain) {
			Data(#"{"code":12006,"message":"没有该评论"}"#.utf8)
		}
		#expect(missing == .notFound)

		let shadowed = await CommentAPI.lookupVisibility(rpid: 888, root: nil, fetch: truncatedMain) {
			Data(#"{"code":12022,"message":"已经被删除了"}"#.utf8)
		}
		#expect(shadowed == .notFound)

		let blocked = await CommentAPI.lookupVisibility(rpid: 888, root: nil, fetch: truncatedMain) {
			Data(#"{"code":-412,"message":"blocked"}"#.utf8)
		}
		#expect(blocked == .unknown)
	}

	@Test func visibilityRetriesOnlyTheLookupAndStopsAtProofOrRevocation() async {
		var checks = 0
		let outcome = await CommentVisibilityChecker.probe(delays: [0, 0, 0], isCurrent: { true }) {
			checks += 1
			return checks == 1 ? .notFound : .visible
		}
		#expect(outcome == .visible && checks == 2)
		var current = true
		let retired = await CommentVisibilityChecker.probe(delays: [0, 0], isCurrent: { current }) {
			current = false
			return .visible
		}
		CommentVisibilityChecker.report(retired, afterPosting: true) { _, _ in
			Issue.record("A check that no longer belongs to the active account must not show a notice")
		}
		#expect(retired == .unavailable)
	}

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

	@Test func rapidSortFailureKeepsOriginalFeedAndCursor() async throws {
		let item = try makeComment(rpid: 101, message: "first")
		let requests = CommentArchCounterBox()
		let store = CommentFeedStore(defaultSort: .top) { _, _, _ async throws(BiliError) in
			requests.value += 1
			if requests.value > 1 { throw .apiError(code: -500, message: "offline") }
			return CommentResult(replies: [item], cursorIsEnd: true)
		}
		store.bind(source: .init(oid: 500, type: 1, key: "v1"))
		await store.loadInitial()?.value
		let receipt = try #require(store.receipt)
		let first = try #require(store.prepareSort(.latest))
		let second = try #require(store.prepareSort(.top))
		await store.perform(second)
		await store.perform(first)
		#expect(requests.value == 2)
		#expect(store.comments.map(\.rpid) == [101])
		#expect(store.sort == .top && store.receipt == receipt && !store.hasMore)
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

		let config = CommentAIFilterConfiguration(
			mode: .hideCompletely, foundationModelsRefinerEnabled: false,
			rules: .init(customContentKeywords: [keyword])
		)
		let engine = CommentAIFilterEngine(isEnabledOverride: { true }, configOverride: { config })
		#expect(engine.shouldHide(matched, upMid: nil))
		#expect(CommentDisplayPipeline.visibleComments(
			from: [matched, clean], upMid: nil, aiEngine: engine
		).map(\.rpid) == [201, 202])
		#expect(CommentDisplayPipeline.visibleComments(
			from: [matched, clean], upMid: nil, bypassContentFilter: true, aiEngine: engine
		).map(\.rpid) == [202])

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

	@Test func videoPrehydratedSnapshotAndEnsureCommentSourceRecoverDeadlockedRefresh() throws {
		let info = try JSONDecoder().decode(VideoInfo.self, from: Data("""
		{
		  "bvid": "BV1xx411c7mD",
		  "aid": 778,
		  "cid": 889,
		  "title": "Cached Video",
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
		let snapshot = VideoDetailScreenDataSnapshot(
			id: id,
			accountSession: AuthManager.shared.sessionGeneration,
			fetchedAt: .now,
			info: info,
			cid: 889,
			related: [],
			tags: nil
		)
		let model = VideoDetailViewModel(prehydratedSnapshot: snapshot)

		#expect(model.hasCommentSource(for: id))
		#expect(model.prepareCommentRefresh(from: model.currentCommentSource) != nil)

		// Simulate a stranded nil commentMetadataSource while videoInfo & loadedID remain valid.
		model.commentMetadataSource = nil
		#expect(!model.hasCommentSource(for: id))
		let recovered = try #require(model.ensureCommentSource(for: id))
		#expect(recovered.aid == 778)
		#expect(model.prepareCommentRefresh(from: recovered) != nil)
	}

	@Test func commentThreadPrepareRetryFallsBackToRefreshWhenEmpty() async throws {
		let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{
		  "rpid": 1001,
		  "oid": 778,
		  "type": 1,
		  "mid": 2,
		  "root": 0,
		  "parent": 0,
		  "count": 3,
		  "rcount": 3,
		  "like": 0,
		  "ctime": 1700000000,
		  "member": { "mid": "2", "uname": "User", "avatar": "" },
		  "content": { "message": "hello" }
		}
		""".utf8))
		let emptyResult = try JSONDecoder().decode(CommentResult.self, from: Data("""
		{ "page": { "num": 1, "size": 20, "count": 0 }, "replies": [] }
		""".utf8))
		var requestedPages: [Int] = []
		let store = CommentThreadStore(requests: .init(getReplies: { _, page in
			requestedPages.append(page)
			return emptyResult
		}))
		let context = CommentThreadStore.Context(oid: 778, root: root, type: 1)
		let request = try #require(store.prepareRetry(in: context))
		_ = await store.perform(request)
		#expect(requestedPages == [1])
		#expect(store.loadFeedback.hasLoaded)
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

	@Test func delayedPostCommentAbortsWithoutWritingWhenSessionSwitches() async throws {
		let switched = OSAllocatedUnfairLock(initialState: false)
		let dispatches = OSAllocatedUnfairLock(initialState: 0)
		let capturedAuth = UserAPI.RelationMutationAuthentication.makeForTesting(
			csrf: "csrf_account_a",
			cookie: "SESSDATA=sess_a; bili_jct=csrf_account_a; DedeUserID=1001"
		)
		let stub901 = try JSONDecoder().decode(PostCommentResult.self, from: Data(#"{"rpid":901}"#.utf8))
		let stub902 = try JSONDecoder().decode(PostCommentResult.self, from: Data(#"{"rpid":902}"#.utf8))

		var caughtError: BiliError?
		do {
			_ = try await CommentAPI.postComment(
				oid: 100,
				message: "hello from A",
				authentication: capturedAuth,
				isSessionCurrent: { !switched.withLock { $0 } },
				prepare: {
					try? await Task.sleep(for: .milliseconds(20))
					switched.withLock { $0 = true }
					return ("wet_token", "gaia_bin")
				},
				dispatch: { (_, _) async throws(BiliError) in
					dispatches.withLock { $0 += 1 }
					return stub901
				}
			)
		} catch let error as BiliError {
			caughtError = error
		}

		#expect(dispatches.withLock { $0 } == 0)
		#expect(caughtError?.isCancellation == true)

		let sent = OSAllocatedUnfairLock<(BiliEndpoint?, BiliAPIClient.CookiePolicy?)>(initialState: (nil, nil))
		let ok = try await CommentAPI.postComment(
			oid: 100,
			message: "still A",
			authentication: capturedAuth,
			isSessionCurrent: { true },
			prepare: { ("wet_token", "gaia_bin") },
			dispatch: { (endpoint, policy) async throws(BiliError) in
				sent.withLock { $0 = (endpoint, policy) }
				return stub902
			}
		)
		let (sentEndpoint, sentPolicy) = sent.withLock { $0 }
		#expect(ok.rpid == 902)
		#expect(sentPolicy == .isolated)
		#expect(sentEndpoint?.params["csrf"] == "csrf_account_a")
		#expect(sentEndpoint?.headers["Cookie"] == "SESSDATA=sess_a; bili_jct=csrf_account_a; DedeUserID=1001")
	}

	@Test func reviewFilterRestoresPreviouslyHiddenFirstReply() async throws {
		let filter = LocalContentFilterStore.shared
		let enabled = filter.isEnabled
		let collapse = filter.collapseFilteredComments
		let word = "reviewfilter-unique-swiftpili-27"
		let added = filter.addCommentKeyword(word)
		defer {
			if let added { filter.removeCommentKeyword(id: added.id) }
			filter.collapseFilteredComments = collapse
			filter.isEnabled = enabled
		}
		filter.isEnabled = true
		filter.collapseFilteredComments = false
		let first = try makeComment(rpid: 815, message: word)
		let second = try makeComment(rpid: 816, message: "other reply")
		let root = try makeComment(rpid: 811, message: "root")
		let context = CommentThreadStore.Context(oid: 500, root: root, type: 1)
		let result = CommentResult(replies: [first, second], page: .init(count: 2, num: 1, size: 20))
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in result }))
		await store.loadMore(in: context)
		let page = CommentThreadPageController()
		defer { page.tearDown() }
		let content = CommentThreadContent(thread: store, threadContext: context)
		page.update(content, environment: .init())
		try #require(page.feed.orderedItemIDs == [.init(816)])
		filter.collapseFilteredComments = true
		page.update(content, environment: .init())
		for _ in 0..<20 where page.feed.config.rows?.comments.count != 2 { await Task.yield() }
		try #require(page.feed.config.rows?.comments.map(\.rpid) == [815, 816])
		#expect(page.feed.orderedItemIDs == [.init(815), .init(816)])
	}

	@Test func pinnedCommentsDecodeFromTopUpperAndLegacyUpperTopWhenTopRepliesMissing() throws {
		let wbiPayload = Data(#"""
		{
			"top": {
				"admin": null,
				"upper": {
					"rpid": 328318014704,
					"mid": 151970835,
					"ctime": 1798400081,
					"like": 0,
					"rcount": 0,
					"content": {"message": "UP pinned", "emote": [], "jump_url": []},
					"member": {"mid": 151970835, "uname": "NplusXD", "avatar": "https://i0.hdslb.com/a.jpg", "user_sailing": ""}
				}
			},
			"top_replies": null,
			"replies": [
				{
					"rpid": 328547214432,
					"mid": 24875629,
					"ctime": 1798400082,
					"like": 0,
					"rcount": 0,
					"content": {"message": "first reply"},
					"member": {"mid": "24875629", "uname": "trytodupe", "avatar": "https://i0.hdslb.com/b.jpg"}
				},
				{
					"rpid": 328308063712,
					"mid": 482320539,
					"ctime": 1798400083,
					"like": 0,
					"rcount": 2,
					"content": {"message": "second reply"},
					"member": {"mid": "482320539", "uname": "user2", "avatar": "https://i0.hdslb.com/c.jpg"}
				}
			],
			"cursor": {"all_count": 5, "is_end": true, "pagination_reply": {}}
		}
		"""#.utf8)
		let wbi = try JSONDecoder().decode(CommentResult.self, from: wbiPayload)
		#expect(wbi.repliesWithPinned.map(\.rpid) == [328318014704, 328547214432, 328308063712])
		#expect(wbi.repliesWithPinned.first?.isPinned == true)

		let legacyPayload = Data(#"""
		{
			"upper": {
				"mid": 151970835,
				"top": {
					"rpid": 328318014704,
					"mid": 151970835,
					"ctime": 1798400081,
					"like": 0,
					"rcount": 0,
					"content": {"message": "legacy pinned"},
					"member": {"mid": "151970835", "uname": "NplusXD", "avatar": "https://i0.hdslb.com/a.jpg"}
				}
			},
			"replies": [
				{
					"rpid": 328547214432,
					"mid": 24875629,
					"ctime": 1798400082,
					"like": 0,
					"rcount": 0,
					"content": {"message": "reply"},
					"member": {"mid": "24875629", "uname": "trytodupe", "avatar": "https://i0.hdslb.com/b.jpg"}
				}
			]
		}
		"""#.utf8)
		let legacy = try JSONDecoder().decode(CommentResult.self, from: legacyPayload)
		#expect(legacy.repliesWithPinned.map(\.rpid) == [328318014704, 328547214432])
		#expect(legacy.repliesWithPinned.first?.isPinned == true)
	}

	@Test func commentFeedStoreRemoveCommentSyncsPendingSortRollback() async throws {
		let rows = [try makeComment(rpid: 101, message: "one"), try makeComment(rpid: 102, message: "two")]
		let store = CommentFeedStore(
			defaultSort: .top,
			loader: { (_, sort, _) async throws(BiliError) -> CommentResult in
				if sort == .latest { throw BiliError.apiError(code: -1, message: "offline") }
				return CommentResult(replies: rows, page: .init(count: 2, num: 1, size: 20))
			}
		)
		store.bind(source: .init(oid: 100, type: 1))
		let initial = try #require(store.prepareRequest(purpose: .initial))
		_ = await store.perform(initial)
		try #require(store.comments.map(\.rpid) == [101, 102])
		let sortReq = try #require(store.prepareSort(.latest))
		store.removeComment(rpid: 101)
		_ = await store.perform(sortReq)
		#expect(store.sort == .top)
		#expect(store.comments.map(\.rpid) == [102])
		#expect(store.total == 1)
	}
}

@MainActor
func reviewedRow(_ feed: UIKitCommentFeedViewController) throws -> (UIKitCommentFeedItem, @MainActor () -> CommentRowView) {
	let id = try #require(feed.orderedItemIDs.first)
	let item = try #require(feed.itemByID[id])
	let comment = try #require(item.comment)
	let rows = try #require(feed.config.rows)
	return (item, { rows.makeRow(comment) })
}

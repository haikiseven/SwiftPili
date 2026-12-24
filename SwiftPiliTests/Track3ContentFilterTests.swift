import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("Track 3: Local Content Filter, Cloud Import & Undo Toast")
struct Track3ContentFilterTests {
	@Test func commentResultsDeduplicatePinnedAndPagedReplies() async throws {
		func comment(_ id: Int) throws -> CommentResult.CommentItem {
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":1,"like":0,"ctime":1700000000,
			 "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
			""".utf8))
		}
		let first = try comment(1)
		let second = try comment(2)
		let third = try comment(3)
		let initial = CommentResult(replies: [first, second, first], topReplies: [second, second]).repliesWithPinned
		#expect(initial.map(\.rpid) == [2, 1])
		#expect(initial.map(\.isPinned) == [true, false])
		let page = try await FeedCollectionPolicy.appendingAgainstRetainedIDs(
			existing: initial, incoming: [first, third, second, third], id: { $0.rpid }
		)
		#expect(page.rows.map(\.rpid) == [2, 1, 3])
		#expect(page.accepted.map(\.rpid) == [3])
	}

	@Test func malformedVideoMetadataNeverOverflows() throws {
		let cover = "https://i0.hdslb.com/image.jpg"
		#expect(cover.biliResized(toPixel: CGSize(width: CGFloat.infinity, height: 90)) == cover)
		#expect(cover.biliResized(toPixel: CGSize(width: 160, height: CGFloat.greatestFiniteMagnitude)) == cover)
		#expect(cover.biliResized(toPixel: CGSize(width: 160, height: 90)) == cover + "@160w_90h.webp")
		let hidden = try JSONDecoder().decode(SteinEdgeInfo.HiddenVar.self, from: Data("""
		{"value":"Infinity","type":1e100}
		""".utf8))
		#expect(hidden.value == 0 && hidden.type == nil)
		#expect(FormatUtils.parseDurationSeconds("1:02:03") == 3723)
		#expect(FormatUtils.parseDurationSeconds("\(Int.max)") == Int.max)
		#expect(FormatUtils.parseDurationSeconds("\(Int.max):0") == 0)
		#expect(FormatUtils.parseDurationSeconds("\(Int.max):0:0") == 0)
		#expect(FormatUtils.parseDurationSeconds("1:\(Int.max)") == 0)
		#expect(FormatUtils.timeAgo(from: .min) == "—")
		let malformed = try JSONDecoder().decode(SearchRepresentativeVideo.self, from: Data("""
		{"duration":"\(Int.max):59","play":"1e309万"}
		""".utf8))
		#expect(malformed.durationSeconds == 0)
		#expect(malformed.play == nil)
		let video = try JSONDecoder().decode(SearchRepresentativeVideo.self, from: Data("""
		{"duration":"2:30","play":"1.25万"}
		""".utf8))
		#expect(video.durationSeconds == 150)
		#expect(video.play == 12500)
	}

	private struct IsolatedStoreEnv {
		let store: LocalContentFilterStore
		let url: URL
		let suiteName: String
		let defaults: UserDefaults

		func cleanup() {
			defaults.removePersistentDomain(forName: suiteName)
			try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
		}
	}

	@MainActor
	private static func makeIsolatedStore() throws -> IsolatedStoreEnv {
		let id = UUID().uuidString
		let suiteName = "com.swiftpili.tests.contentfilter.\(id)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent("SwiftPiliContentFilterTests-\(id)", isDirectory: true)
			.appendingPathComponent("rules.json", isDirectory: false)
		let store = LocalContentFilterStore(
			storageURL: url,
			userDefaults: defaults,
			keyPrefix: "test_lcf_\(id)",
			observesCloudBlocklist: false
		)
		return IsolatedStoreEnv(store: store, url: url, suiteName: suiteName, defaults: defaults)
	}

	@Test("Persistence saves and reloads all 4 rule sets and settings across store instances")
	@MainActor
	func persistenceRoundtripAcrossInstances() throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }

		let store = env.store
		#expect(store.isEnabled == true)
		#expect(store.collapseFilteredComments == false)

		#expect(store.blockUP(mid: 12345, name: "SpamUP", face: "https://example.com/a.jpg") == true)
		let blockedVideo = store.blockVideo(
			aid: 9988,
			bvid: "BV1ab411c7mD",
			title: "Clickbait",
			ownerName: "Someone"
		)
		#expect(blockedVideo != nil)
		#expect(store.addTitleKeyword("clickbait", isRegex: false) != nil)
		#expect(store.addCommentKeyword("promo\\d+", isRegex: true) != nil)
		store.collapseFilteredComments = true

		store.markSessionDisliked(aid: 777, bvid: "BV1Session777")
		#expect(store.isSessionDisliked(aid: 777, bvid: nil) == true)

		let reloaded = LocalContentFilterStore(
			storageURL: env.url,
			userDefaults: env.defaults,
			keyPrefix: "test_lcf_reloaded_\(UUID().uuidString)",
			observesCloudBlocklist: false
		)
		#expect(reloaded.isEnabled == true)
		#expect(reloaded.collapseFilteredComments == true)
		#expect(reloaded.blockedUPs.count == 1)
		#expect(reloaded.blockedUPs.first?.mid == 12345)
		#expect(reloaded.blockedUPs.first?.name == "SpamUP")
		#expect(reloaded.blockedVideos.count == 1)
		#expect(reloaded.blockedVideos.first?.bvid == "BV1ab411c7mD")
		#expect(reloaded.titleKeywords.count == 1)
		#expect(reloaded.titleKeywords.first?.pattern == "clickbait")
		#expect(reloaded.commentKeywords.count == 1)
		#expect(reloaded.commentKeywords.first?.isRegex == true)
		#expect(reloaded.isSessionDisliked(aid: 777, bvid: "BV1Session777") == false)
	}

	@Test("UP, video, title keyword (plain & regex), and enable switch filtering behavior")
	@MainActor
	func videoFilteringMatchingAndPrimaryToggle() throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store

		store.blockUP(mid: 500, name: "BlockedCreator")
		store.blockVideo(aid: 42, bvid: "bv1Xx411c7mD", title: "Hidden Clip", ownerName: "Other")
		let plainRule = try #require(store.addTitleKeyword("SPOILER", isRegex: false))
		_ = store.addTitleKeyword(#"ep\s*\d+\s*leak"#, isRegex: true)

		#expect(store.shouldHideVideo(
			aid: 1, bvid: "BV1ok", mid: 500, title: "Normal", includeCloudBlocklist: false
		))
		#expect(store.shouldHideVideo(
			aid: 42, bvid: nil, mid: 1, title: "Normal", includeCloudBlocklist: false
		))
		#expect(store.shouldHideVideo(
			aid: nil, bvid: "BV1Xx411c7mD", mid: 1, title: "Normal", includeCloudBlocklist: false
		))
		#expect(store.shouldHideVideo(
			aid: 2, bvid: "BV2", mid: 2, title: "Major spoiler ahead", includeCloudBlocklist: false
		))
		#expect(store.shouldHideVideo(
			aid: 3, bvid: "BV3", mid: 3, title: "EP 12 Leak Breakdown", includeCloudBlocklist: false
		))
		#expect(!store.shouldHideVideo(
			aid: 4, bvid: "BV4", mid: 4, title: "SwiftUI Tutorial", includeCloudBlocklist: false
		))

		store.toggleTitleKeyword(id: plainRule.id, isEnabled: false)
		#expect(!store.shouldHideVideo(
			aid: 2, bvid: "BV2", mid: 2, title: "Major spoiler ahead", includeCloudBlocklist: false
		))

		store.markSessionDisliked(aid: 99, bvid: nil)
		store.isEnabled = false
		#expect(!store.shouldHideVideo(
			aid: 1, bvid: "BV1ok", mid: 500, title: "EP 12 Leak", includeCloudBlocklist: false
		))
		#expect(store.shouldHideVideo(
			aid: 99, bvid: nil, mid: 1, title: "Normal", includeCloudBlocklist: false
		))
	}

	@Test("Comment plain & regex filtering, invalid regex graceful handling, and collapsible toggle")
	@MainActor
	func commentFilteringAndInvalidRegexHandling() throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store

		#expect(LocalContentFilterStore.validateRegex("[unclosed(") != nil)
		#expect(LocalContentFilterStore.validateRegex(#"free\s+coins"#) == nil)

		store.blockUP(mid: 888, name: "TrollUser")
		_ = store.addCommentKeyword("scam", isRegex: false)
		_ = store.addCommentKeyword(#"free\s+coins"#, isRegex: true)
		_ = store.addCommentKeyword("[unclosed(", isRegex: true)

		let upReason = store.matchComment(mid: 888, content: "hello", includeCloudBlocklist: false)
		#expect(upReason == .blockedUP(mid: 888, name: "TrollUser"))
		let plainReason = store.matchComment(mid: 1, content: "Total SCAM link", includeCloudBlocklist: false)
		#expect(plainReason == .commentKeyword(pattern: "scam"))
		let regexReason = store.matchComment(mid: 1, content: "Claim Free   Coins now", includeCloudBlocklist: false)
		#expect(regexReason == .commentKeyword(pattern: #"free\s+coins"#))
		#expect(store.matchComment(mid: 1, content: "Great video, thanks!", includeCloudBlocklist: false) == nil)

		#expect(store.collapseFilteredComments == false)
		#expect(store.shouldHideCommentCompletely(mid: 888, content: "hello", includeCloudBlocklist: false) == true)
		#expect(store.shouldHideCommentCompletely(
			mid: 1, content: "Total SCAM link", includeCloudBlocklist: false
		) == true)

		store.collapseFilteredComments = true
		#expect(store.shouldHideCommentCompletely(mid: 888, content: "hello", includeCloudBlocklist: false) == false)
		#expect(store.matchComment(mid: 888, content: "hello", includeCloudBlocklist: false) != nil)
	}

	@Test("Cloud danmaku filter decoding and bulk import into local filter rules")
	@MainActor
	func cloudDanmakuFilterDecodingAndImport() throws {
		let json = Data(
			"""
			{
			  "rule": [
			    { "id": 101, "mid": 999, "type": 0, "filter": "剧透", "comment": "no spoilers" },
			    { "id": 102, "mid": 999, "type": 1, "filter": "^刷屏+$", "comment": "" },
			    { "id": 103, "mid": 999, "type": 2, "filter": "ab12cd34", "comment": "user hash" }
			  ]
			}
			""".utf8
		)
		let decoded = try JSONDecoder().decode(CloudDanmakuFilterResult.self, from: json)
		let rules = try #require(decoded.rule)
		#expect(rules.count == 3)
		#expect(rules[0].kind == .keyword)
		#expect(rules[0].isImportableAsKeywordRule == true)
		#expect(rules[1].kind == .regex)
		#expect(rules[1].isRegex == true)
		#expect(rules[2].kind == .userHash)
		#expect(rules[2].isImportableAsKeywordRule == false)

		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store

		let added = store.importCloudDanmakuFilters(rules, target: .both)
		#expect(added == 4)
		#expect(store.commentKeywords.count == 2)
		#expect(store.titleKeywords.count == 2)
		#expect(store.hasKeywordRule(pattern: "剧透", isRegex: false, in: .both))
		#expect(store.hasKeywordRule(pattern: "^刷屏+$", isRegex: true, in: .both))

		let secondImport = store.importCloudDanmakuFilters(rules, target: .both)
		#expect(secondImport == 0)
	}

	@Test("JSON export and import roundtrip supports merge deduplication and full restore")
	@MainActor
	func jsonExportImportRoundtrip() throws {
		let envA = try Self.makeIsolatedStore()
		let envB = try Self.makeIsolatedStore()
		defer {
			envA.cleanup()
			envB.cleanup()
		}

		envA.store.blockUP(mid: 11, name: "UP Eleven")
		envA.store.blockVideo(aid: 22, bvid: "BV1Export22", title: "Exported Video", ownerName: "UP Eleven")
		_ = envA.store.addTitleKeyword("clickbait", isRegex: false)
		_ = envA.store.addCommentKeyword(#"spam\d+"#, isRegex: true)
		envA.store.collapseFilteredComments = true

		let data = try envA.store.exportJSONData()

		envB.store.blockUP(mid: 11, name: "UP Eleven")
		envB.store.blockUP(mid: 33, name: "Existing Local UP")

		let summary = try envB.store.importJSONData(data, merge: true)
		#expect(summary.addedUPs == 0)
		#expect(summary.addedVideos == 1)
		#expect(summary.addedTitleKeywords == 1)
		#expect(summary.addedCommentKeywords == 1)
		#expect(summary.totalAdded == 3)
		#expect(envB.store.blockedUPs.count == 2)
		#expect(envB.store.shouldHideVideo(
			aid: 22, bvid: nil, mid: 1, title: "X", includeCloudBlocklist: false
		))
		#expect(envB.store.matchComment(mid: 1, content: "spam99", includeCloudBlocklist: false) != nil)

		_ = try envB.store.importJSONData(data, merge: false)
		#expect(envB.store.blockedUPs.count == 1)
		#expect(envB.store.blockedUPs.first?.mid == 11)
		#expect(envB.store.collapseFilteredComments == true)
	}

	@Test("Undo toast lifecycle restores blocked state, auto-dismisses, and never contains middle dot")
	@MainActor
	func undoToastLifecycleAndNoMiddleDot() async throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store
		let toastCenter = ContentFilterUndoToastCenter()

		store.blockUP(mid: 404, name: "NoisyUP")
		#expect(store.isUPBlockedLocally(404) == true)

		let firstToast = toastCenter.show(
			message: "已本地屏蔽 UP「NoisyUP」",
			undoLabel: "撤销",
			systemImage: "person.slash",
			duration: .seconds(4)
		) {
			store.unblockUP(mid: 404)
		}

		#expect(toastCenter.currentToast == firstToast)
		#expect(!firstToast.message.contains("\u{00B7}"))
		#expect(!firstToast.undoLabel.contains("\u{00B7}"))

		toastCenter.performUndo()
		#expect(toastCenter.currentToast == nil)
		#expect(store.isUPBlockedLocally(404) == false)

		let sanitized = toastCenter.show(
			message: "已标记不感兴趣\u{00B7}撤销",
			undoLabel: "撤销",
			duration: .milliseconds(80)
		) {}
		#expect(!sanitized.message.contains("\u{00B7}"))
		#expect(toastCenter.currentToast != nil)

		try await Task.sleep(for: .milliseconds(160))
		#expect(toastCenter.currentToast == nil)
	}

	@Test("Native undo capsule respects padding, passes through outside touches and exposes message before action")
	@MainActor
	func undoToastNativeLayoutAndDismissal() throws {
		let center = ContentFilterUndoToastCenter()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = ContentFilterUndoToastHost(center: center)
		host.frame = CGRect(x: 0, y: 0, width: 768, height: 600)
		host.configure(bottomPadding: 92, reduceTransparency: true, reduceMotion: true)
		window.addSubview(host)
		defer { host.removeFromSuperview(); center.dismiss() }
		#expect(host.hitTest(CGPoint(x: 100, y: 100), with: nil) == nil)
		let item = center.show(message: "Hidden locally", undoLabel: "Restore") {
			Issue.record("Dragging must not perform undo")
		}
		host.layoutIfNeeded()
		let capsule = try #require(host.subviews.compactMap { $0 as? ContentFilterUndoCapsule }.first)
		#expect(capsule.frame.width == 420)
		#expect(capsule.frame.midX == host.bounds.midX)
		#expect(capsule.frame.maxY == 508)
		#expect(host.hitTest(CGPoint(x: 20, y: 490), with: nil) == nil)
		#expect(host.hitTest(capsule.center, with: nil) != nil)
		let elements = try #require(capsule.accessibilityElements)
		#expect(elements.count == 2)
		#expect((elements.first as? UILabel)?.text == item.message)
		let undo = try #require(elements.last as? UIButton)
		#expect(undo.accessibilityLabel == item.undoLabel)
		#expect(undo.accessibilityTraits.contains(.button))
		host.frame.size.width = 320
		host.configure(bottomPadding: 16, reduceTransparency: false, reduceMotion: true)
		host.layoutIfNeeded()
		#expect(capsule.frame.width == 320 - 2 * AppSpacing.l)
		#expect(capsule.frame.maxY == 584)
		#expect(capsule.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer } == true)
		capsule.endDrag(translation: CGPoint(x: 0, y: -40))
		capsule.endDrag(translation: CGPoint(x: 100, y: 18))
		#expect(center.currentToast == item)
		capsule.endDrag(translation: CGPoint(x: 0, y: 19))
		#expect(center.currentToast == nil)
		#expect(host.hitTest(capsule.center, with: nil) == nil)
	}

	@Test("A single native host owns undo; detached and replaced controls cannot consume a newer toast")
	@MainActor
	func undoToastHostHandoffAndReplacement() throws {
		let center = ContentFilterUndoToastCenter()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let root = ContentFilterUndoToastHost(center: center)
		let overlay = ContentFilterUndoToastHost(center: center)
		for host in [root, overlay] { host.frame = CGRect(x: 0, y: 0, width: 390, height: 700) }
		defer { root.removeFromSuperview(); overlay.removeFromSuperview(); center.dismiss() }
		var calls: [String] = []
		let first = center.show(message: "First") { calls.append("first") }
		#expect(center.activeHostID == nil)
		window.addSubview(root)
		#expect(center.activeHostID == root.id)
		window.addSubview(overlay)
		#expect(center.activeHostID == overlay.id)
		#expect(root.subviews.isEmpty)
		let detached = try #require(overlay.subviews.first as? ContentFilterUndoCapsule)
		let stale = try #require(detached.accessibilityElements?.last as? UIButton)
		overlay.removeFromSuperview()
		#expect(center.activeHostID == root.id)
		stale.sendActions(for: .primaryActionTriggered)
		#expect(center.currentToast == first)
		let replaced = try #require(root.subviews.first as? ContentFilterUndoCapsule)
		let second = center.show(message: "Second") { calls.append("second") }
		replaced.endDrag(translation: CGPoint(x: 0, y: 32))
		(replaced.accessibilityElements?.last as? UIButton)?.sendActions(for: .primaryActionTriggered)
		#expect(center.currentToast == second)
		let active = try #require(root.subviews.first as? ContentFilterUndoCapsule)
		let undo = try #require(active.accessibilityElements?.last as? UIButton)
		undo.sendActions(for: .primaryActionTriggered)
		undo.sendActions(for: .primaryActionTriggered)
		#expect(calls == ["second"])
		#expect(center.currentToast == nil)
		root.dismantle()
		center.show(message: "After teardown") { Issue.record("Retired host") }
		#expect(center.activeHostID == nil)
	}

	@Test("Undo restoration works for session cloud dislike and local video hide")
	@MainActor
	func undoRestorationForDislikeAndHiddenVideo() throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store
		let toastCenter = ContentFilterUndoToastCenter()

		store.markSessionDisliked(aid: 1001, bvid: "BV1Dislike1001")
		#expect(store.shouldHideVideo(
			aid: 1001, bvid: "BV1Dislike1001", mid: 1, title: "Title", includeCloudBlocklist: false
		))
		toastCenter.show(message: "已标记不感兴趣", undoLabel: "撤销") {
			store.unmarkSessionDisliked(aid: 1001, bvid: "BV1Dislike1001")
		}
		toastCenter.performUndo()
		#expect(!store.shouldHideVideo(
			aid: 1001, bvid: "BV1Dislike1001", mid: 1, title: "Title", includeCloudBlocklist: false
		))

		let added = try #require(store.blockVideo(aid: 2002, bvid: "BV1Hide2002", title: "Hide Me"))
		#expect(store.shouldHideVideo(
			aid: 2002, bvid: "BV1Hide2002", mid: 1, title: "Hide Me", includeCloudBlocklist: false
		))
		toastCenter.show(message: "已本地屏蔽该视频", undoLabel: "撤销") {
			store.unblockVideo(id: added.id)
		}
		toastCenter.performUndo()
		#expect(!store.shouldHideVideo(
			aid: 2002, bvid: "BV1Hide2002", mid: 1, title: "Hide Me", includeCloudBlocklist: false
		))
	}

	@Test("Observer notifications fire synchronously on rule mutation and stop when owner deallocates")
	@MainActor
	func observerNotificationsAndWeakCleanup() throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let store = env.store

		final class Spy {
			var count = 0
		}

		weak var weakSpy: Spy?
		do {
			let spy = Spy()
			weakSpy = spy
			store.addObserver(spy) { owner in
				owner.count += 1
			}

			store.blockUP(mid: 77, name: "ObservedUP")
			#expect(spy.count == 1)

			store.unblockUP(mid: 77)
			#expect(spy.count == 2)
		}

		#expect(weakSpy == nil)
		store.blockUP(mid: 78, name: "AfterDealloc")
		#expect(store.isUPBlockedLocally(78))
	}

	@Test("Deferred disk load compiles rules asynchronously and merges early mutations")
	@MainActor
	func deferredDiskLoadMergesEarlyMutations() async throws {
		let env = try Self.makeIsolatedStore()
		defer { env.cleanup() }
		let writer = env.store
		writer.blockUP(mid: 111, name: "DiskUP")
		_ = writer.addTitleKeyword(#"click\s*bait"#, isRegex: true)

		let deferred = LocalContentFilterStore(
			storageURL: env.url,
			userDefaults: env.defaults,
			keyPrefix: "test_lcf_deferred_\(UUID().uuidString)",
			observesCloudBlocklist: false,
			deferDiskLoad: true
		)
		final class Observer { var count = 0 }
		let observer = Observer()
		deferred.addObserver(observer) { $0.count += 1 }
		deferred.blockUP(mid: 222, name: "EarlyUP")

		await deferred.ensureLoaded()
		deferred.waitForPendingIO()

		#expect(deferred.isUPBlockedLocally(111))
		#expect(deferred.isUPBlockedLocally(222))
		#expect(deferred.shouldHideVideo(
			aid: 1, bvid: nil, mid: 1, title: "Total Click Bait", includeCloudBlocklist: false
		))
		#expect(observer.count >= 2)
	}
}

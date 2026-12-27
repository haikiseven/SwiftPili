import Foundation
import Observation
import Testing
import SwiftPiliFoundation

@MainActor
@Observable
private final class ObservedCounter {
	var count = 0
	var label = "initial"
}

@Suite("SwiftPiliFoundation")
struct SwiftPiliFoundationTests {

	@MainActor
	private func settle() async {
		for _ in 0..<4 {
			await Task.yield()
		}
	}

	@Test("ObservationBinder coalesces mutations, skips equal snapshots, and suspends/resumes")
	@MainActor
	func observationBinderLifecycle() async throws {
		let model = ObservedCounter()
		let binder = ObservationBinder<Int>()
		var applied: [(Int, Int?)] = []

		binder.start(
			derive: { model.count },
			apply: { next, previous in
				applied.append((next, previous))
			}
		)

		#expect(binder.isObserving)
		try #require(applied.count == 1)
		#expect(applied[0].0 == 0)
		#expect(applied[0].1 == nil)

		// Unrelated property change should not fire when count stays 0.
		model.label = "changed"
		await settle()
		#expect(applied.count == 1)

		// Coalesce multiple updates in the same turn.
		model.count = 1
		model.count = 2
		await settle()
		try #require(applied.count == 2)
		#expect(applied[1].0 == 2)
		#expect(applied[1].1 == 0)

		// Suspend suppresses observation until resume.
		binder.suspend()
		#expect(!binder.isObserving)
		model.count = 5
		await settle()
		#expect(applied.count == 2)

		binder.resume()
		#expect(binder.isObserving)
		try #require(applied.count == 3)
		#expect(applied[2].0 == 5)
		#expect(applied[2].1 == 2)

		binder.stop()
		#expect(!binder.isActive)
	}

	@Test("BiliGaiaVerifier presenter hook and voucher detection")
	@MainActor
	func gaiaVerifierPresenterHook() async {
		let payload = Data("{\"code\":0,\"data\":{\"v_voucher\":\"voucher_abc_123\"}}".utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: payload) == "voucher_abc_123")

		let emptyPayload = Data("{\"code\":0,\"data\":{}}".utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: emptyPayload) == nil)

		var captured: (gt: String, challenge: String, token: String)?
		let verifier = BiliGaiaVerifier { gt, challenge, token in
			captured = (gt, challenge, token)
			return CaptchaValidation(token: token, challenge: challenge, validate: "val")
		}
		#expect(verifier.captchaPresenter != nil)

		let result = await verifier.captchaPresenter?("gt_1", "chal_1", "tok_1")
		#expect(captured?.gt == "gt_1")
		#expect(captured?.challenge == "chal_1")
		#expect(captured?.token == "tok_1")
		#expect(result?.validate == "val")
		#expect(result?.seccode == "val|jordan")

		// Without presenter, verify returns nil safely without hitting network.
		let noPresenterVerifier = BiliGaiaVerifier()
		let skipped = await noPresenterVerifier.verify(vVoucher: "voucher_none")
		#expect(skipped == nil)
	}

	@Test("LocalContentFilterStore default storage URL and keyword filtering")
	@MainActor
	func localContentFilterStoreBehavior() {
		let url = LocalContentFilterStore.defaultStorageURL()
		#if os(tvOS)
		#expect(url.pathComponents.contains("Caches"))
		#else
		#expect(url.path.contains("Application Support"))
		#endif
		#expect(url.lastPathComponent == "local_content_filter_v1.json")

		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("SwiftPiliFoundationTests-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }

		let suiteName = "SwiftPiliFoundationTests.filter.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suiteName)!
		defer { defaults.removePersistentDomain(forName: suiteName) }

		let storeURL = tempDir.appendingPathComponent("filter.json")
		let store = LocalContentFilterStore(
			storageURL: storeURL,
			userDefaults: defaults,
			keyPrefix: "test_filter",
			observesCloudBlocklist: false,
			deferDiskLoad: false
		)
		store.addTitleKeyword("spoiler", isRegex: false)
		#expect(store.snapshot.matchesTitle("Massive SPOILER ahead"))
		#expect(!store.snapshot.matchesTitle("Normal video title"))
	}

	@Test("SponsorBlockModels colorHex, server endpoints, and segment properties")
	func sponsorBlockModelsBehavior() {
		#expect(SponsorCategory.sponsor.colorHex == 0x00d400)
		#expect(SponsorCategory.selfpromo.colorHex == 0xffff00)
		#expect(SponsorCategory.poiHighlight.colorHex == 0xff1684)
		#expect(SponsorCategory.sponsor.defaultAction == .skip)
		#expect(SponsorCategory.intro.defaultAction == .manual)
		#expect(SponsorCategory.filler.defaultAction == .disabled)

		let endpoint = SponsorBlockServerChoice.endpoint(for: "bsb.prts.cc/")
		#expect(endpoint?.absoluteString == "https://bsb.prts.cc")
		#expect(SponsorBlockServerChoice.migrate(legacyAddress: "https://bsb.prts.cc/") == .primary)

		let lease = PlayerOwnerLease(owner: "vod-bvid=BV1xx411c7mD", generation: 1)
		let source = SponsorBlockSource(
			playback: .init(owner: lease, videoID: "BV1xx411c7mD", cid: 12345),
			server: URL(string: "https://bsb.prts.cc")!
		)
		let segment = SponsorSegment(
			uuid: "seg-1",
			serverUUID: "srv-1",
			source: source,
			category: .sponsor,
			actionType: .skip,
			start: 10,
			end: 25,
			videoDuration: 120,
			locked: false,
			votes: 3,
			cid: "12345"
		)
		#expect(segment.duration == 15)
		#expect(!segment.isPOI)
	}

	@Test("TVSearchHistoryStore storage URL, deduplication, cap, and reload")
	@MainActor
	func tvSearchHistoryStoreBehavior() {
		let defaultURL = TVSearchHistoryStore.defaultStorageURL()
		#if os(tvOS)
		#expect(defaultURL.pathComponents.contains("Caches"))
		#else
		#expect(defaultURL.path.contains("Application Support"))
		#endif
		#expect(defaultURL.lastPathComponent == "tv_search_history_v1.json")

		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("SwiftPiliFoundationTests-Search-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }
		let storeURL = tempDir.appendingPathComponent("history.json")

		let store = TVSearchHistoryStore(storageURL: storeURL, maxEntries: 3)
		store.record("  swift  ")
		store.record("uikit")
		store.record("tvos")
		store.record("swift")
		#expect(store.keywords == ["swift", "tvos", "uikit"])

		store.record("danmaku")
		#expect(store.keywords == ["danmaku", "swift", "tvos"])

		let reloaded = TVSearchHistoryStore(storageURL: storeURL, maxEntries: 3)
		#expect(reloaded.keywords == ["danmaku", "swift", "tvos"])

		reloaded.remove("swift")
		#expect(reloaded.keywords == ["danmaku", "tvos"])

		reloaded.clear()
		#expect(reloaded.entries.isEmpty)
	}

	@Test("BiliLinkResolver resolves BVIDs, URLs, shorteners, and strips tracking query items")
	func biliLinkResolverBehavior() {
		let bvRes = BiliLinkResolver.resolve(text: "check out BV1xx411c7mD right now")
		#expect(bvRes == .resolved(.video(.bvid("BV1xx411c7mD")), sanitized: nil))

		let videoURL = URL(string: "https://www.bilibili.com/video/av170001?spm_id_from=333.1007&p=2")!
		let urlRes = BiliLinkResolver.resolve(url: videoURL)
		if case .resolved(.video(.aid(170001)), let sanitized) = urlRes {
			#expect(sanitized?.absoluteString == "https://www.bilibili.com/video/av170001?p=2")
		} else {
			Issue.record("Expected video aid resolution, got \(urlRes)")
		}

		let liveRes = BiliLinkResolver.resolve(url: URL(string: "https://live.bilibili.com/21452505")!)
		#expect(liveRes == .resolved(.liveRoom(21452505), sanitized: URL(string: "https://live.bilibili.com/21452505")!))

		let bangumiRes = BiliLinkResolver.resolve(url: URL(string: "https://www.bilibili.com/bangumi/play/ss28231")!)
		#expect(bangumiRes == .resolved(.bangumi(28231), sanitized: URL(string: "https://www.bilibili.com/bangumi/play/ss28231")!))

		let shortURL = URL(string: "https://b23.tv/abcXYZ")!
		#expect(BiliLinkResolver.resolve(url: shortURL) == .needsRedirect(shortURL))
	}

	@Test("DanmakuCommandCardParser decodes #VOTE# and #GRADE# command messages")
	func danmakuCommandCardParsing() throws {
		var voteWriter = ProtobufWriter()
		voteWriter.varint(1, 9001)
		voteWriter.string(4, "#VOTE#")
		voteWriter.string(5, "Fallback question")
		voteWriter.varint(6, 12_500)
		voteWriter.string(9, #"{"vote_id":42,"vote_type":1,"question":"Best codec?","cnt":10,"duration":5000,"my_vote":0,"options":[{"idx":1,"desc":"HEVC","cnt":6},{"idx":2,"desc":"AV1","cnt":4}]}"#)
		voteWriter.string(10, "dm-vote-42")

		let voteCard = try voteWriter.data.withUnsafeBytes { raw in
			try DanmakuCommandCardParser.decodeCommandMessage(raw)
		}
		#expect(voteCard != nil)
		#expect(voteCard?.id == "dm-vote-42")
		#expect(voteCard?.startSeconds == 12.5)
		#expect(voteCard?.durationSeconds == 5.0)
		if case .vote(let vote) = voteCard?.payload {
			#expect(vote.voteId == 42)
			#expect(vote.question == "Best codec?")
			#expect(vote.options.count == 2)
			#expect(!vote.hasVoted)
		} else {
			Issue.record("Expected vote payload")
		}

		let voted = voteCard?.applyingVote(optionIdx: 2)
		if case .vote(let updatedVote) = voted?.payload {
			#expect(updatedVote.hasVoted)
			#expect(updatedVote.myVote == 2)
			#expect(updatedVote.options[1].count == 5)
		} else {
			Issue.record("Expected updated vote payload")
		}

		var gradeWriter = ProtobufWriter()
		gradeWriter.varint(1, 9002)
		gradeWriter.string(4, "#GRADE#")
		gradeWriter.varint(6, 30_000)
		gradeWriter.string(9, #"{"grade_id":77,"msg":"Rate this episode","avg_score":8.0,"count":4,"mid_score":0,"duration":6000}"#)

		let gradeCard = try gradeWriter.data.withUnsafeBytes { raw in
			try DanmakuCommandCardParser.decodeCommandMessage(raw)
		}
		#expect(gradeCard != nil)
		#expect(gradeCard?.id == "9002")
		#expect(gradeCard?.startSeconds == 30.0)
		#expect(gradeCard?.durationSeconds == 6.0)
		if case .grade(let grade) = gradeCard?.payload {
			#expect(grade.gradeId == 77)
			#expect(grade.title == "Rate this episode")
			#expect(grade.averageScore == 8.0)
			#expect(!grade.hasGraded)
		} else {
			Issue.record("Expected grade payload")
		}

		let graded = gradeCard?.applyingGrade(score: 10)
		if case .grade(let updatedGrade) = graded?.payload {
			#expect(updatedGrade.hasGraded)
			#expect(updatedGrade.myStars == 5)
			#expect(updatedGrade.count == 5)
			#expect(updatedGrade.averageScore == 8.4)
		} else {
			Issue.record("Expected updated grade payload")
		}
	}

	@Test func commentVisibilityMatchesIOSUnconfirmedSemantics() async {
		// Incomplete top-level pagination without reaching end must return .unknown (not .notFound/hidden).
		let incomplete = await CommentAPI.lookupVisibility(
			rpid: 500,
			root: nil,
			fetch: { page, _, _ in
				Data(#"{"code":0,"data":{"replies":[{"rpid":400}],"cursor":{"is_end":false,"pagination_reply":{"next_offset":"p\#(page + 1)"}}}}"#.utf8)
			},
			fetchRoot: { nil }
		)
		#expect(incomplete == .unknown)

		// Deep reply thread with > 3 pages where target is not in first/last pages returns .unknown.
		let deepReply = await CommentAPI.lookupVisibility(
			rpid: 500,
			root: 100,
			fetch: { page, _, _ in
				Data(#"{"code":0,"data":{"replies":[{"rpid":\#(page * 10)}],"page":{"num":\#(page),"size":20,"count":100}}}"#.utf8)
			}
		)
		#expect(deepReply == .unknown)

		// Matching reply ID confirms .visible.
		let found = await CommentAPI.lookupVisibility(
			rpid: 500,
			root: nil,
			fetch: { _, _, _ in
				Data(#"{"code":0,"data":{"replies":[{"rpid":500}],"cursor":{"is_end":true}}}"#.utf8)
			}
		)
		#expect(found == .visible)
	}
}

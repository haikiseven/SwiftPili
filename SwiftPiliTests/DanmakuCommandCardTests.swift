import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("In-video Interactive Polls & Ratings")
struct DanmakuCommandCardTests {
	@MainActor @Test func emptyCardStoreDoesNotSubscribeToPlaybackTime() {
		let store = PlayerCommandCardStore(dependencies: .init(isEnabled: { true }))
		var reads = 0
		func time() -> TimeInterval {
			reads += 1
			return 10
		}
		let current = store.activeCard(at: time())
		#expect(current == nil && reads == 0)
	}

	private static func encodeVarint(_ value: UInt64) -> Data {
		var out = Data()
		var n = value
		while true {
			if n < 0x80 {
				out.append(UInt8(n))
				return out
			}
			out.append(UInt8((n & 0x7F) | 0x80))
			n >>= 7
		}
	}

	private static func encodeStringField(_ field: UInt64, _ value: String) -> Data {
		var out = encodeVarint((field << 3) | 2)
		let utf8 = Data(value.utf8)
		out.append(encodeVarint(UInt64(utf8.count)))
		out.append(utf8)
		return out
	}

	private static func encodeVarintField(_ field: UInt64, _ value: UInt64) -> Data {
		var out = encodeVarint(field << 3)
		out.append(encodeVarint(value))
		return out
	}

	private static func encodeMessageField(_ field: UInt64, _ payload: Data) -> Data {
		var out = encodeVarint((field << 3) | 2)
		out.append(encodeVarint(UInt64(payload.count)))
		out.append(payload)
		return out
	}

	private static func makeCommandDm(
		id: Int64,
		command: String,
		content: String,
		progressMs: Int64,
		extra: String,
		idStr: String
	) -> Data {
		var msg = Data()
		msg.append(encodeVarintField(1, UInt64(bitPattern: id)))
		msg.append(encodeStringField(4, command))
		msg.append(encodeStringField(5, content))
		msg.append(encodeVarintField(6, UInt64(bitPattern: progressMs)))
		msg.append(encodeStringField(9, extra))
		msg.append(encodeStringField(10, idStr))
		return msg
	}

	@Test("Decodes #VOTE# and #GRADE# commandDms from DmWebViewReply, ignores malformed/unsupported commands, and sorts by time")
	func decodesVoteAndGradeCommandDms() throws {
		let voteExtra = """
		{"vote_id":90123,"vote_type":1,"question":"更喜欢哪一版？","cnt":120,"duration":9000,"my_vote":0,"options":[{"idx":2,"desc":"B方案","cnt":70,"has_self_def":false},{"idx":1,"desc":"A方案","cnt":50,"has_self_def":true}]}
		"""
		let gradeExtra = """
		{"grade_id":5544,"msg":"这波操作打几分","avg_score":8.6,"count":400,"mid_score":0,"duration":6000}
		"""
		var reply = Data()
		reply.append(Self.encodeVarintField(1, 0))
		// Put grade earlier in timeline, vote later, plus an unsupported #ATTENTION# and a broken JSON #VOTE#.
		reply.append(Self.encodeMessageField(9, Self.makeCommandDm(
			id: 101, command: "#VOTE#", content: "fallback", progressMs: 25_000, extra: voteExtra, idStr: "101"
		)))
		reply.append(Self.encodeMessageField(9, Self.makeCommandDm(
			id: 102, command: "#ATTENTION#", content: "关注", progressMs: 5_000, extra: "{}", idStr: "102"
		)))
		reply.append(Self.encodeMessageField(9, Self.makeCommandDm(
			id: 103, command: "#VOTE#", content: "broken", progressMs: 10_000, extra: "{bad json", idStr: "103"
		)))
		reply.append(Self.encodeMessageField(9, Self.makeCommandDm(
			id: 104, command: "#GRADE#", content: "", progressMs: 12_000, extra: gradeExtra, idStr: "104"
		)))

		let metadata = try DanmakuMetadataDecoder.decode(reply)
		#expect(metadata.commandCards.count == 2)

		let first = metadata.commandCards[0]
		#expect(first.id == "104")
		#expect(first.startSeconds == 12)
		#expect(first.durationSeconds == 6)
		if case .grade(let grade) = first.payload {
			#expect(grade.gradeId == 5544)
			#expect(grade.title == "这波操作打几分")
			#expect(grade.averageScore == 8.6)
			#expect(grade.count == 400)
			#expect(!grade.hasGraded)
		} else {
			Issue.record("Expected grade card first")
		}

		let second = metadata.commandCards[1]
		#expect(second.id == "101")
		#expect(second.startSeconds == 25)
		#expect(second.durationSeconds == 9)
		if case .vote(let vote) = second.payload {
			#expect(vote.voteId == 90123)
			#expect(vote.voteType == 1)
			#expect(vote.question == "更喜欢哪一版？")
			#expect(vote.totalCount == 120)
			#expect(vote.options.map(\.idx) == [1, 2])
			#expect(vote.options[0].hasSelfDef == true)
			#expect(!vote.hasVoted)
		} else {
			Issue.record("Expected vote card second")
		}
	}

	private final class SubmissionBox: @unchecked Sendable {
		var shouldFailVote = false
		var submittedVotes: [(Int, Int, Int64, Int)] = []
		var submittedGrades: [(Int, Int, Int64, Int)] = []
	}

	@Test("Store supports vote/grade submission with dwell extension, login guard, rollback on error, and per-video dismiss")
	@MainActor
	func storeLifecycleSubmitAndDismiss() async throws {
		var loggedIn = false
		var enabled = true
		let box = SubmissionBox()

		let voteCard = DanmakuCommandCard(
			id: "v1",
			startSeconds: 10,
			durationSeconds: 6,
			payload: .vote(.init(
				voteId: 777,
				voteType: 0,
				question: "选哪个？",
				totalCount: 10,
				myVote: 0,
				options: [
					.init(idx: 1, desc: "左", count: 6, hasSelfDef: false),
					.init(idx: 2, desc: "右", count: 4, hasSelfDef: false),
				]
			))
		)
		let gradeCard = DanmakuCommandCard(
			id: "g1",
			startSeconds: 30,
			durationSeconds: 5,
			payload: .grade(.init(
				gradeId: 888,
				title: "打个分",
				averageScore: 8.0,
				count: 10,
				myScore: 0
			))
		)

		let store = PlayerCommandCardStore(dependencies: .init(
			fetchMetadata: { _, _ in
				DanmakuMetadata(state: 0, pageSeconds: 360, totalSegments: 1, specialURLs: [], commandCards: [voteCard, gradeCard])
			},
			submitVote: { aid, cid, _, _, vote, optionIdx in
				if box.shouldFailVote { throw BiliError.apiError(code: -400, message: "bad vote") }
				box.submittedVotes.append((aid, cid, vote.voteId, optionIdx))
			},
			submitGrade: { aid, cid, _, gradeId, score in
				box.submittedGrades.append((aid, cid, gradeId, score))
			},
			isLoggedIn: { loggedIn },
			isEnabled: { enabled }
		))

		store.prepare(aid: 100, cid: 200, waitForDanmakuMetadata: false)
		for _ in 0..<40 where store.cards.isEmpty {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(store.cards.count == 2)
		#expect(store.activeCard(at: 9.5) == nil)
		#expect(store.activeCard(at: 11.0)?.id == "v1")

		// Logged out vote shows transient error without modifying card state.
		store.submitVote(cardID: "v1", optionIdx: 2, at: 15.0)
		#expect(store.errorNotice?.cardID == "v1")
		if case .vote(let v)? = store.activeCard(at: 15.0)?.payload {
			#expect(!v.hasVoted)
		}

		// Failed vote rolls back optimistic update.
		loggedIn = true
		box.shouldFailVote = true
		store.submitVote(cardID: "v1", optionIdx: 2, at: 15.0)
		for _ in 0..<40 where store.submittingID != nil {
			try await Task.sleep(for: .milliseconds(10))
		}
		if case .vote(let v)? = store.activeCard(at: 15.0)?.payload {
			#expect(!v.hasVoted && v.totalCount == 10)
		}
		#expect(store.errorNotice?.message == "bad vote")

		// Successful vote updates counts, marks myVote, and extends dwell +5s past 15s -> 20s.
		box.shouldFailVote = false
		store.submitVote(cardID: "v1", optionIdx: 2, at: 15.0)
		for _ in 0..<40 where store.submittingID != nil {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(box.submittedVotes.count == 1)
		#expect(store.activeCard(at: 18.5)?.id == "v1")
		if case .vote(let v)? = store.activeCard(at: 18.5)?.payload {
			#expect(v.myVote == 2 && v.totalCount == 11 && v.options[1].count == 5)
		}

		// Dismissing suppresses re-showing even when seeking back into the window.
		store.dismiss("v1")
		#expect(store.activeCard(at: 12.0) == nil)

		// Grading 5 stars = 10 points updates average ((8*10 + 10) / 11 = 8.2) and extends dwell.
		store.submitGrade(cardID: "g1", score: 10, at: 34.0)
		for _ in 0..<40 where store.submittingID != nil {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(box.submittedGrades.count == 1)
		#expect(store.activeCard(at: 37.0)?.id == "g1")
		if case .grade(let g)? = store.activeCard(at: 37.0)?.payload {
			#expect(g.myScore == 10 && g.myStars == 5 && g.count == 11 && abs(g.averageScore - 8.2) < 0.05)
		}

		// Preference toggle disables display immediately, independent of regular danmaku.
		enabled = false
		store.notePreferenceChanged()
		#expect(store.activeCard(at: 37.0) == nil)
	}

	@MainActor @Test func unrelatedPreferenceNotificationDoesNotInvalidateOrDuplicateFetch() {
		let box = SubmissionBox()
		let store = PlayerCommandCardStore(dependencies: .init(
			fetchMetadata: { _, _ in
				box.submittedVotes.append((0, 0, 0, 0))
				return DanmakuMetadata(state: 0, pageSeconds: nil, totalSegments: nil, specialURLs: [], commandCards: [])
			},
			isEnabled: { true }
		))
		store.prepare(aid: 100, cid: 200, waitForDanmakuMetadata: true)
		let revBefore = store.preferenceRevision
		store.notePreferenceChanged()
		#expect(store.preferenceRevision == revBefore)
		#expect(box.submittedVotes.isEmpty)
	}

	@Test("Overlay layout uses compact top-right pill across all viewports and yields when controls are visible")
	func overlayLayoutAdaptsAcrossViewports() {
		let insets = PlayerChromeInsets(top: 0, bottom: 0, horizontal: 0)
		let phoneInline = CommandCardOverlayLayout.resolve(
			viewportSize: CGSize(width: 393, height: 221),
			isFullscreen: false,
			isPortraitImmersive: false,
			portraitPureViewEnabled: false,
			showControls: false,
			isPlaybackEnded: false,
			hasActiveSubtitle: false,
			hasDualSubtitle: false,
			chromeInsets: insets
		)
		#expect(phoneInline.isCompactPill == true)
		#expect(!phoneInline.isHiddenForControls)
		#expect(phoneInline.topPadding == 10)

		let padStageWithControls = CommandCardOverlayLayout.resolve(
			viewportSize: CGSize(width: 744, height: 418),
			isFullscreen: false,
			isPortraitImmersive: false,
			portraitPureViewEnabled: false,
			showControls: true,
			isPlaybackEnded: false,
			hasActiveSubtitle: true,
			hasDualSubtitle: false,
			chromeInsets: insets
		)
		#expect(padStageWithControls.isCompactPill == true)
		#expect(padStageWithControls.isHiddenForControls == true)

		let landscapeFullscreen = CommandCardOverlayLayout.resolve(
			viewportSize: CGSize(width: 852, height: 393),
			isFullscreen: true,
			isPortraitImmersive: false,
			portraitPureViewEnabled: false,
			showControls: false,
			isPlaybackEnded: false,
			hasActiveSubtitle: true,
			hasDualSubtitle: true,
			chromeInsets: PlayerChromeInsets(top: 0, bottom: 21, horizontal: 44)
		)
		#expect(landscapeFullscreen.isCompactPill == true)
		#expect(!landscapeFullscreen.isHiddenForControls)
		#expect(landscapeFullscreen.trailingPadding >= 56)
		#expect(landscapeFullscreen.topPadding == 16)

		let landscapeWithControls = CommandCardOverlayLayout.resolve(
			viewportSize: CGSize(width: 852, height: 393),
			isFullscreen: true,
			isPortraitImmersive: false,
			portraitPureViewEnabled: false,
			showControls: true,
			isPlaybackEnded: false,
			hasActiveSubtitle: false,
			hasDualSubtitle: false,
			chromeInsets: PlayerChromeInsets(top: 0, bottom: 21, horizontal: 44)
		)
		#expect(landscapeWithControls.isHiddenForControls == true)

		let portraitImmersive = CommandCardOverlayLayout.resolve(
			viewportSize: CGSize(width: 393, height: 852),
			isFullscreen: false,
			isPortraitImmersive: true,
			portraitPureViewEnabled: false,
			showControls: true,
			isPlaybackEnded: false,
			hasActiveSubtitle: false,
			hasDualSubtitle: false,
			chromeInsets: PlayerChromeInsets(top: 59, bottom: 34, horizontal: 0)
		)
		#expect(portraitImmersive.isCompactPill == true)
		#expect(!portraitImmersive.isHiddenForControls)
		#expect(portraitImmersive.topPadding == 117)
	}
}

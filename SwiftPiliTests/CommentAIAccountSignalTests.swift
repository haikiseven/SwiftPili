import CoreGraphics
import Foundation
import Testing
@testable import SwiftPili

@Suite("AI account signals")
struct CommentAIAccountSignalTests {
	private func comment(
		_ text: String,
		rpid: Int = 1,
		oid: Int = 10,
		type: Int = 1,
		mid: Int = 3632316305902216,
		uname: String = "鱼不肥鱼要吃",
		sign: String = "",
		level: Int? = nil,
		vipType: Int? = nil,
		vipStatus: Int? = nil,
		officialVerifyType: Int? = nil,
		hasEmote: Bool = false
	) throws -> CommentResult.CommentItem {
		var member: [String: Any] = [
			"mid": "\(mid)",
			"uname": uname,
			"avatar": "https://example.com/a.jpg",
			"sign": sign
		]
		if let level {
			member["level_info"] = ["current_level": level]
		}
		if let vipType, let vipStatus {
			member["vip"] = ["vipType": vipType, "vipStatus": vipStatus]
		}
		if let officialVerifyType {
			member["official_verify"] = ["type": officialVerifyType]
		}
		var content: [String: Any] = ["message": text]
		if hasEmote {
			content["emote"] = ["[doge]": ["text": "[doge]", "url": "https://example.com/doge.png"]]
		}
		let data = try JSONSerialization.data(withJSONObject: [
			"rpid": rpid, "oid": oid, "type": type, "mid": mid, "content": content, "ctime": 1700000000,
			"like": 0, "rcount": 0, "member": member
		])
		return try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
	}

	private func makeSolidImage(
		width: Int = 32,
		height: Int = 32,
		fill: (UInt8, UInt8, UInt8, UInt8),
		centerRectFill: (UInt8, UInt8, UInt8, UInt8)? = nil
	) throws -> CGImage {
		var pixels = [UInt8](repeating: 0, count: width * height * 4)
		for y in 0..<height {
			for x in 0..<width {
				let inCenter = x >= width / 4 && x < (width * 3) / 4 && y >= height / 4 && y < (height * 3) / 4
				let c = (inCenter ? centerRectFill : nil) ?? fill
				let idx = (y * width + x) * 4
				pixels[idx] = c.0
				pixels[idx + 1] = c.1
				pixels[idx + 2] = c.2
				pixels[idx + 3] = c.3
			}
		}
		let colorSpace = CGColorSpaceCreateDeviceRGB()
		let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
		let context = try #require(CGContext(
			data: &pixels,
			width: width,
			height: height,
			bitsPerComponent: 8,
			bytesPerRow: width * 4,
			space: colorSpace,
			bitmapInfo: bitmapInfo
		))
		return try #require(context.makeImage())
	}

	@MainActor @Test func repeatedSignalsStayInsideOneCommentAreaAndRespectExemptions() throws {
		let engine = CommentAIFilterEngine()
		let oid = 12500
		let signal = "回复 @虞下月华饭望舒 :我都犯过好多次了……这次就先不记下了，罚你两个token，下次注意一下。awa"
		for i in 1...4 {
			let sample = try comment(signal, rpid: oid + i, oid: oid)
			_ = engine.assess(sample, upMid: nil, currentUser: nil)
		}
		let same = try comment("谢谢", rpid: oid + 5, oid: oid)
		let other = try comment("谢谢", rpid: oid + 6, oid: oid + 1)
		let article = try comment("谢谢", rpid: oid + 7, oid: oid, type: 12)
		#expect(engine.assess(same, upMid: nil, currentUser: nil).matches(engine.config))
		#expect(!engine.assess(other, upMid: nil, currentUser: nil).matches(engine.config))
		#expect(!engine.assess(article, upMid: oid + 100, currentUser: nil).matches(engine.config))
		#expect(engine.assess(same, upMid: same.mid, currentUser: nil).score == 0)
		#expect(engine.assess(same, upMid: nil, currentUser: String(same.mid)).score == 0)
	}

	@Test("LLM vocabulary and roleplay stage directions together reach the standard threshold")
	func textSignals() throws {
		let a = CommentAIHeuristicScorer.score(
			comment: try comment("回复 @虞下月华饭望舒 :我都犯过好多次了……这次就先不记下了，罚你两个token，下次注意一下。awa"),
			upMid: nil, currentUserMid: nil
		).score
		let b = CommentAIHeuristicScorer.score(
			comment: try comment("比把鱼抓进缸里更重要的是喂鱼吃饱饭。（拍肚皮）"),
			upMid: nil, currentUserMid: nil
		).score
		#expect(a >= 45)
		#expect(b >= 30)
		#expect(a + b / 2 >= CommentAIFilterSensitivity.standard.threshold)
	}

	@Test("Ordinary tech comments, parenthetical jokes, version numbers, and pinyin usernames avoid false positives")
	func avoidsFalsePositives() throws {
		let techComment = try comment(
			"4090显存24G跑1.5倍量化和2.0微调，算力确实够用（不过冬天能当暖气）（狗头），这不是bug而是特性****哈哈",
			mid: 1001,
			uname: "xiao_ai_robot",
			sign: "折腾显卡和猫主人",
			level: 5
		)
		let techResult = CommentAIHeuristicScorer.score(comment: techComment, upMid: nil, currentUserMid: nil)
		#expect(techResult.score < CommentAIFilterSensitivity.strict.threshold)

		let petMention = try comment(
			"@小明同学 这只猫的主人真好，02:15 笑死我了",
			mid: 1002,
			uname: "小明的猫",
			level: 4
		)
		let petResult = CommentAIHeuristicScorer.score(comment: petMention, upMid: nil, currentUserMid: nil)
		#expect(petResult.score == 0)

		let blueAvatarHuman = try comment(
			"蓝色背景真好看，01:20 那里绷不住了",
			mid: 1003,
			uname: "看海的蓝鲸",
			level: 5,
			vipType: 2,
			vipStatus: 1,
			hasEmote: true
		)
		let blueAvatar = CommentAIAvatarBlueResult(totalBlueRatio: 0.55, chromaticBlueRatio: 0.80, tier: .strong)
		let humanResult = CommentAIHeuristicScorer.score(
			comment: blueAvatarHuman,
			upMid: nil,
			currentUserMid: nil,
			avatarBlue: blueAvatar
		)
		#expect(humanResult.score < CommentAIFilterSensitivity.strict.threshold)
	}

	@Test("General AI prompt leaks, structured essays, lowercase UP recap, and empty-bio low-level boosts are detected")
	func detectsGeneralAIComments() throws {
		let promptLeak = try comment(
			"作为一个大语言模型，我无法直接观看视频内容，但根据标题，我认为主要体现在以下几个方面。",
			mid: 2001,
			uname: "普通路人甲",
			level: 3
		)
		let leakScore = CommentAIHeuristicScorer.score(comment: promptLeak, upMid: nil, currentUserMid: nil)
		#expect(leakScore.score >= CommentAIFilterSensitivity.lenient.threshold)

		let essay = try comment(
			"""
			综上所述，up主分析得很透彻，讲得非常清晰：
			1. **核心逻辑**：不仅结构严密，而且干货满满。
			2. **现实意义**：一方面发人深省，另一方面值得我们思考。
			总而言之，非常值得一看，欢迎在评论区讨论！
			""",
			mid: 2002,
			uname: "bili_98765432",
			sign: "",
			level: 1
		)
		let essayScore = CommentAIHeuristicScorer.score(comment: essay, upMid: nil, currentUserMid: nil)
		#expect(essayScore.score >= CommentAIFilterSensitivity.lenient.threshold)
		#expect(essayScore.reasons.contains { $0.contains("transition") || $0.contains("过渡") || $0.contains("Markdown") })

		// Disabling essay structure suppresses formulaic essay points while preserving persona leak detection.
		var personaOnlyRules = CommentAIFilterRuleSet.default
		personaOnlyRules.essayStructureEnabled = false
		let essayDisabled = CommentAIHeuristicScorer.score(
			comment: essay, upMid: nil, currentUserMid: nil, rules: personaOnlyRules
		)
		let leakStillCaught = CommentAIHeuristicScorer.score(
			comment: promptLeak, upMid: nil, currentUserMid: nil, rules: personaOnlyRules
		)
		#expect(essayDisabled.score < CommentAIFilterSensitivity.standard.threshold)
		#expect(leakStillCaught.score >= CommentAIFilterSensitivity.standard.threshold)

		let ownerLink = try comment(
			"这个视频好有意思 @张三",
			mid: 2003,
			uname: "张三的鲸",
			level: 2
		)
		let ownerScore = CommentAIHeuristicScorer.score(comment: ownerLink, upMid: nil, currentUserMid: nil)
		#expect(ownerScore.score >= CommentAIFilterSensitivity.standard.threshold)
	}

	@Test("Legacy rule JSON without essayStructureEnabled decodes backward-compatibly and borderline scales with threshold")
	func legacyDecodingAndDynamicBorderline() throws {
		let legacyJSON = Data("""
		{"accountIdentityEnabled":true,"avatarBlueEnabled":false,"textPersonaEnabled":false,"lowLevelBoostEnabled":true,"customAccountKeywords":[],"customContentKeywords":[]}
		""".utf8)
		let decoded = try JSONDecoder().decode(CommentAIFilterRuleSet.self, from: legacyJSON)
		#expect(decoded.essayStructureEnabled == false)
		#expect(decoded.avatarBlueEnabled == false)

		let strictRange = CommentAIAssessment.borderlineRange(for: CommentAIFilterSensitivity.strict.threshold)
		let lenientRange = CommentAIAssessment.borderlineRange(for: CommentAIFilterSensitivity.lenient.threshold)
		#expect(strictRange.contains(42))
		#expect(!strictRange.contains(75))
		#expect(lenientRange.contains(75))
		#expect(!lenientRange.contains(35))
	}

	@Test("Whale-blue analyzer distinguishes DeepSeek cobalt logo on white from cyan sky and warm portraits")
	func whaleBluePaletteClassification() throws {
		// White background with DeepSeek cobalt-blue (#4D6BFE) center emblem -> strong
		let deepSeekLogo = try makeSolidImage(fill: (250, 250, 252, 255), centerRectFill: (77, 107, 254, 255))
		let logoResult = CommentAIAvatarAnalyzer.classifyWhaleBlue(cgImage: deepSeekLogo)
		#expect(logoResult.tier == .strong)

		// Cyan/turquoise sky (#40D0E8, hue ~189°) -> none
		let cyanSky = try makeSolidImage(fill: (64, 208, 232, 255))
		let cyanResult = CommentAIAvatarAnalyzer.classifyWhaleBlue(cgImage: cyanSky)
		#expect(cyanResult.tier == .none)

		// Warm orange/skin portrait -> none
		let warmImage = try makeSolidImage(fill: (230, 165, 120, 255))
		#expect(CommentAIAvatarAnalyzer.classifyWhaleBlue(cgImage: warmImage).tier == .none)
	}

	@MainActor @Test func refinerRescuesBorderlineHiddenCommentsAndSyncsAuthorScores() async throws {
		let config = CommentAIFilterConfiguration(
			mode: .hideCompletely,
			sensitivity: .standard,
			foundationModelsRefinerEnabled: true
		)
		let engine = CommentAIFilterEngine(
			refiner: { input in
				let blended = CommentAIFoundationRefiner.blendScore(stage1: input.stage1.score, modelScore: 5)
				return CommentAIAssessment(score: blended, reasons: ["On-device model: 真人讨论"], stage: .refined)
			},
			canUseRefiner: { true },
			isEnabledOverride: { true },
			configOverride: { config }
		)

		// Score lands in standard borderline-above-threshold range (58...74):
		// transitions (+18) + Markdown (+20) + numbered list (+18) + single recap >= 70 chars (+8) -> 64.
		let borderline1 = try comment(
			"总的来说，值得注意的是，这个算法设计很有启发，具体如下：\n1. **核心思路**：把高频路径拆出来单独缓存。\n2. **权衡取舍**：降低了主线程抖动，整体实现非常克制。",
			rpid: 9001,
			oid: 777,
			mid: 5555,
			uname: "普通用户",
			level: 3
		)
		let borderline2 = try comment(
			"换句话说，值得注意的是，这一步其实还可以进一步简化：\n1. **内存占用**：控制缓存上限避免暴涨。\n2. **维护成本**：结构清晰方便后续排查问题，很有启发。",
			rpid: 9003,
			oid: 777,
			mid: 5555,
			uname: "普通用户",
			level: 3
		)
		let sibling = try comment("赞同楼上", rpid: 9002, oid: 777, mid: 5555, uname: "普通用户", level: 3)
		let initialVisible = engine.visibleComments(from: [borderline1, borderline2, sibling], upMid: nil)
		let stage1 = try #require(engine.assessment(for: borderline1, upMid: nil))
		#expect(stage1.score >= config.effectiveThreshold)
		#expect(stage1.isBorderline(for: config))
		#expect(!initialVisible.contains(where: { $0.rpid == borderline1.rpid }))
		// Two borderline comments from the same author also temporarily hide the clean sibling via authorScores.
		#expect(!initialVisible.contains(where: { $0.rpid == sibling.rpid }))

		// Wait briefly for the async mock refiner to rescue both borderline comments and sync authorScores.
		for _ in 0..<25 {
			if engine.assessment(for: borderline1, upMid: nil)?.stage == .refined,
			   engine.assessment(for: borderline2, upMid: nil)?.stage == .refined {
				break
			}
			try await Task.sleep(for: .milliseconds(10))
		}

		let afterRefined = try #require(engine.assessment(for: borderline1, upMid: nil))
		#expect(afterRefined.stage == .refined)
		#expect(!afterRefined.matches(config))
		let rescuedVisible = engine.visibleComments(from: [borderline1, borderline2, sibling], upMid: nil)
		#expect(rescuedVisible.contains(where: { $0.rpid == borderline1.rpid }))
		#expect(rescuedVisible.contains(where: { $0.rpid == borderline2.rpid }))
		#expect(rescuedVisible.contains(where: { $0.rpid == sibling.rpid }))
	}

	@MainActor @Test func hiddenRefinementWaitsForLastInteraction() async throws {
		let config = CommentAIFilterConfiguration(
			mode: .hideCompletely, sensitivity: .lenient,
			rules: .init(avatarBlueEnabled: false, customContentKeywords: ["candidate"])
		)
		let engine = CommentAIFilterEngine(
			refiner: { _ in .init(score: 5, reasons: [], stage: .refined) },
			canUseRefiner: { true }, isEnabledOverride: { true }, configOverride: { config }
		)
		let item = try comment("candidate", uname: "普通用户")
		engine.beginInteractionDeferral()
		engine.beginInteractionDeferral()
		#expect(CommentDisplayPipeline.visibleComments(from: [item], upMid: nil, aiEngine: engine).isEmpty)
		engine.endInteractionDeferral()
		try await Task.sleep(for: .milliseconds(50))
		#expect(engine.assessment(for: item, upMid: nil)?.stage == .heuristic)
		engine.endInteractionDeferral()
		for _ in 0..<50 {
			if engine.assessment(for: item, upMid: nil)?.stage == .refined { break }
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(!engine.shouldHide(item, upMid: nil))
	}

	@MainActor @Test func returningAuthorKeepsRecentScoresAfterCacheTurnover() throws {
		let config = CommentAIFilterConfiguration(
			mode: .hideCompletely, foundationModelsRefinerEnabled: false,
			rules: .init(customContentKeywords: ["candidate"])
		)
		let engine = CommentAIFilterEngine(isEnabledOverride: { true }, configOverride: { config })
		func add(_ id: Int, _ mid: Int, _ message: String = "ok") throws {
			_ = engine.assessment(for: try comment(message, rpid: id, mid: mid, uname: "普通用户"), upMid: nil)
		}
		// Evict the first comment while several recent replies share the same author.
		for id in 1...1995 { try add(id, id + 100) }
		for id in 1996...2001 { try add(id, 2095) }
		try add(2002, 101, "candidate")
		try add(2003, 101, "candidate")
		for id in 2004...2008 { try add(id, id + 100) }
		let sibling = try comment("ok", rpid: 2009, mid: 101, uname: "普通用户")
		#expect(engine.shouldHide(sibling, upMid: nil))
	}

	@MainActor @Test func repeatedLowScoreCommentsDoNotTriggerThreadAggregation() throws {
		let engine = CommentAIFilterEngine(
			isEnabledOverride: { true },
			configOverride: { CommentAIFilterConfiguration(sensitivity: .standard) }
		)
		// Six normal tech comments each scoring ~14 ("显存") should never accumulate into a false AI flag.
		for i in 1...6 {
			let tech = try comment("这张卡显存频率挺高的第\(i)条", rpid: 8000 + i, oid: 888, mid: 6666, uname: "硬件玩家", level: 4)
			let result = engine.assess(tech, upMid: nil, currentUser: nil)
			#expect(!result.matches(engine.config))
		}
	}

	@Test("Space info decodes ban and dispute notice, card falls back to spacesta")
	func spaceTags() throws {
		let info = try JSONDecoder().decode(UserInfo.self, from: Data("""
		{"mid":1,"name":"a","face":"f","silence":1,"sys_notice":{"content":"争议"}}
		""".utf8))
		#expect(info.isBanned)
		#expect(info.notice == "争议")
		let plain = try JSONDecoder().decode(UserInfo.self, from: Data(#"{"mid":1,"name":"a","face":"f","silence":0,"sys_notice":{}}"#.utf8))
		#expect(!plain.isBanned)
		#expect(plain.notice == nil)
		let card = try JSONDecoder().decode(UserCardResult.self, from: Data(#"{"card":{"mid":"1","name":"a","face":"f","spacesta":-2}}"#.utf8))
		#expect(UserInfo(card: card).isBanned)
	}
}

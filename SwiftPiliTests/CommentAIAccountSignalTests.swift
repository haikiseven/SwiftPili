import Foundation
import Testing
@testable import SwiftPili

@Suite("AI account signals")
struct CommentAIAccountSignalTests {
	private func comment(_ text: String, rpid: Int = 1, oid: Int = 10, type: Int = 1) throws -> CommentResult.CommentItem {
		let data = try JSONSerialization.data(withJSONObject: [
			"rpid": rpid, "oid": oid, "type": type, "mid": 3632316305902216, "content": ["message": text], "ctime": 1700000000,
			"like": 0, "rcount": 0,
			"member": ["mid": "3632316305902216", "uname": "鱼不肥鱼要吃", "avatar": "https://example.com/a.jpg"]
		])
		return try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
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
		#expect(!engine.assess(article, upMid: nil, currentUser: nil).matches(engine.config))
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

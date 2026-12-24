import Foundation

struct DanmakuCommandCard: Equatable, Sendable, Identifiable {
	struct VoteOption: Equatable, Sendable, Identifiable {
		let idx: Int
		let desc: String
		let count: Int
		let hasSelfDef: Bool

		var id: Int { idx }
	}

	struct Vote: Equatable, Sendable {
		let voteId: Int64
		let voteType: Int
		let question: String
		let totalCount: Int
		let myVote: Int
		let options: [VoteOption]

		var hasVoted: Bool { myVote > 0 }
	}

	struct Grade: Equatable, Sendable {
		let gradeId: Int64
		let title: String
		let averageScore: Double
		let count: Int
		let myScore: Int

		var hasGraded: Bool { myScore > 0 }
		/// Bilibili grade scores are even numbers 2, 4, 6, 8, 10 for 1 to 5 stars.
		var myStars: Int { max(0, min(5, myScore / 2)) }
	}

	enum Payload: Equatable, Sendable {
		case vote(Vote)
		case grade(Grade)
	}

	static let defaultDurationSeconds: TimeInterval = 8
	static let gradeStarScores = [2, 4, 6, 8, 10]

	let id: String
	let startSeconds: TimeInterval
	let durationSeconds: TimeInterval
	let payload: Payload

	var endSeconds: TimeInterval { startSeconds + durationSeconds }

	var title: String {
		switch payload {
		case .vote(let vote): vote.question
		case .grade(let grade): grade.title
		}
	}

	var dedupeKey: String {
		switch payload {
		case .vote(let vote): "vote:\(vote.voteId)"
		case .grade(let grade): "grade:\(grade.gradeId)"
		}
	}

	func applyingVote(optionIdx: Int) -> DanmakuCommandCard {
		guard case .vote(let vote) = payload, !vote.hasVoted,
			  vote.options.contains(where: { $0.idx == optionIdx }) else { return self }
		let updatedOptions = vote.options.map { option in
			VoteOption(
				idx: option.idx,
				desc: option.desc,
				count: option.idx == optionIdx ? option.count + 1 : option.count,
				hasSelfDef: option.hasSelfDef
			)
		}
		let sum = updatedOptions.reduce(0) { $0 + $1.count }
		return DanmakuCommandCard(
			id: id,
			startSeconds: startSeconds,
			durationSeconds: durationSeconds,
			payload: .vote(Vote(
				voteId: vote.voteId,
				voteType: vote.voteType,
				question: vote.question,
				totalCount: max(vote.totalCount + 1, sum),
				myVote: optionIdx,
				options: updatedOptions
			))
		)
	}

	func applyingGrade(score: Int) -> DanmakuCommandCard {
		guard case .grade(let grade) = payload, !grade.hasGraded,
			  Self.gradeStarScores.contains(score) else { return self }
		let nextCount = grade.count + 1
		let weighted = (grade.averageScore * Double(grade.count) + Double(score)) / Double(nextCount)
		let rounded = (weighted * 10).rounded() / 10
		return DanmakuCommandCard(
			id: id,
			startSeconds: startSeconds,
			durationSeconds: durationSeconds,
			payload: .grade(Grade(
				gradeId: grade.gradeId,
				title: grade.title,
				averageScore: rounded,
				count: nextCount,
				myScore: score
			))
		)
	}
}

enum DanmakuCommandCardParser {
	private static let voteCommands: Set<String> = ["#VOTE#", "VIDEO_VOTE_MSG"]
	private static let gradeCommands: Set<String> = ["#GRADE#", "GRADE_MSG", "VIDEO_GRADE_MSG"]

	static func decodeCommandMessage(
		_ raw: UnsafeRawBufferPointer
	) throws(DanmakuDecodeError) -> DanmakuCommandCard? {
		var cursor = DanmakuWireCursor(raw)
		var id: Int64 = 0
		var command = ""
		var content = ""
		var progressMs: Int64 = 0
		var extra = ""
		var idStr = ""

		while !cursor.isAtEnd {
			let (field, wire) = try cursor.readTag()
			switch (field, wire) {
			case (1, .varint):
				id = Int64(bitPattern: try cursor.readVarint())
			case (4, .lengthDelimited):
				command = try cursor.readString()
			case (5, .lengthDelimited):
				content = try cursor.readString()
			case (6, .varint):
				progressMs = Int64(bitPattern: try cursor.readVarint())
			case (9, .lengthDelimited):
				extra = try cursor.readString()
			case (10, .lengthDelimited):
				idStr = try cursor.readString()
			default:
				try cursor.skip(wire)
			}
		}

		let normalized = command.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
		guard !extra.isEmpty else { return nil }
		let resolvedID = idStr.isEmpty ? (id != 0 ? String(id) : "") : idStr
		let startSeconds = max(0, TimeInterval(progressMs) / 1_000)

		if voteCommands.contains(normalized) {
			return parseVote(extra: extra, fallbackContent: content, dmid: resolvedID, startSeconds: startSeconds)
		}
		if gradeCommands.contains(normalized) {
			return parseGrade(extra: extra, fallbackContent: content, dmid: resolvedID, startSeconds: startSeconds)
		}
		return nil
	}

	private static func parseVote(
		extra: String,
		fallbackContent: String,
		dmid: String,
		startSeconds: TimeInterval
	) -> DanmakuCommandCard? {
		guard let data = extra.data(using: .utf8),
			  let dto = try? JSONDecoder().decode(VoteExtra.self, from: data),
			  dto.voteId > 0 else { return nil }
		let options: [DanmakuCommandCard.VoteOption] = dto.options.compactMap { raw in
			let text = raw.desc.trimmingCharacters(in: .whitespacesAndNewlines)
			guard raw.idx > 0, !text.isEmpty else { return nil }
			return DanmakuCommandCard.VoteOption(
				idx: raw.idx,
				desc: text,
				count: max(0, raw.cnt),
				hasSelfDef: raw.hasSelfDef
			)
		}.sorted { $0.idx < $1.idx }
		guard !options.isEmpty else { return nil }

		let question = (dto.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			? fallbackContent
			: dto.question).trimmingCharacters(in: .whitespacesAndNewlines)
		guard !question.isEmpty else { return nil }

		let duration = dto.durationMs > 0
			? TimeInterval(dto.durationMs) / 1_000
			: DanmakuCommandCard.defaultDurationSeconds
		let optionSum = options.reduce(0) { $0 + $1.count }
		let validMyVote = options.contains(where: { $0.idx == dto.myVote }) ? dto.myVote : 0
		let cardID = dmid.isEmpty ? "vote-\(dto.voteId)" : dmid

		return DanmakuCommandCard(
			id: cardID,
			startSeconds: startSeconds,
			durationSeconds: duration,
			payload: .vote(.init(
				voteId: dto.voteId,
				voteType: dto.voteType,
				question: question,
				totalCount: max(dto.cnt, optionSum),
				myVote: validMyVote,
				options: options
			))
		)
	}

	private static func parseGrade(
		extra: String,
		fallbackContent: String,
		dmid: String,
		startSeconds: TimeInterval
	) -> DanmakuCommandCard? {
		guard let data = extra.data(using: .utf8),
			  let dto = try? JSONDecoder().decode(GradeExtra.self, from: data),
			  dto.gradeId > 0 else { return nil }
		let title = (dto.msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			? fallbackContent
			: dto.msg).trimmingCharacters(in: .whitespacesAndNewlines)
		let resolvedTitle = title.isEmpty ? String(localized: "Rate this video") : title
		let duration = dto.durationMs > 0
			? TimeInterval(dto.durationMs) / 1_000
			: DanmakuCommandCard.defaultDurationSeconds
		let validMyScore = DanmakuCommandCard.gradeStarScores.contains(dto.midScore) ? dto.midScore : 0
		let cardID = dmid.isEmpty ? "grade-\(dto.gradeId)" : dmid

		return DanmakuCommandCard(
			id: cardID,
			startSeconds: startSeconds,
			durationSeconds: duration,
			payload: .grade(.init(
				gradeId: dto.gradeId,
				title: resolvedTitle,
				averageScore: dto.avgScore.isFinite ? max(0, min(10, dto.avgScore)) : 0,
				count: max(0, dto.count),
				myScore: validMyScore
			))
		)
	}

	private struct VoteExtra: Decodable {
		let voteId: Int64
		let voteType: Int
		let question: String
		let cnt: Int
		let durationMs: Int64
		let myVote: Int
		let options: [VoteOptionExtra]

		enum CodingKeys: String, CodingKey {
			case voteId = "vote_id"
			case voteType = "vote_type"
			case question, cnt, duration, options
			case myVote = "my_vote"
		}

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: CodingKeys.self)
			voteId = Self.decodeInt64(c, .voteId) ?? 0
			voteType = Self.decodeInt(c, .voteType) ?? 0
			question = (try? c.decodeIfPresent(String.self, forKey: .question)) ?? ""
			cnt = Self.decodeInt(c, .cnt) ?? 0
			durationMs = Self.decodeInt64(c, .duration) ?? 0
			myVote = Self.decodeInt(c, .myVote) ?? 0
			options = (try? c.decodeIfPresent([VoteOptionExtra].self, forKey: .options)) ?? []
		}

		private static func decodeInt64(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64? {
			if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
			if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(s) }
			return nil
		}

		private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
			if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
			if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
			return nil
		}
	}

	private struct VoteOptionExtra: Decodable {
		let idx: Int
		let desc: String
		let cnt: Int
		let hasSelfDef: Bool

		enum CodingKeys: String, CodingKey {
			case idx, desc, cnt
			case optIdx = "opt_idx"
			case optDesc = "opt_desc"
			case hasSelfDef = "has_self_def"
		}

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: CodingKeys.self)
			idx = (try? c.decodeIfPresent(Int.self, forKey: .idx))
				?? (try? c.decodeIfPresent(Int.self, forKey: .optIdx))
				?? 0
			desc = (try? c.decodeIfPresent(String.self, forKey: .desc))
				?? (try? c.decodeIfPresent(String.self, forKey: .optDesc))
				?? ""
			cnt = (try? c.decodeIfPresent(Int.self, forKey: .cnt)) ?? 0
			if let b = try? c.decodeIfPresent(Bool.self, forKey: .hasSelfDef) {
				hasSelfDef = b
			} else if let n = try? c.decodeIfPresent(Int.self, forKey: .hasSelfDef) {
				hasSelfDef = n != 0
			} else {
				hasSelfDef = false
			}
		}
	}

	private struct GradeExtra: Decodable {
		let gradeId: Int64
		let msg: String
		let avgScore: Double
		let count: Int
		let midScore: Int
		let durationMs: Int64

		enum CodingKeys: String, CodingKey {
			case gradeId = "grade_id"
			case msg, title, count, duration
			case avgScore = "avg_score"
			case midScore = "mid_score"
		}

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: CodingKeys.self)
			gradeId = Self.decodeInt64(c, .gradeId) ?? 0
			msg = (try? c.decodeIfPresent(String.self, forKey: .msg))
				?? (try? c.decodeIfPresent(String.self, forKey: .title))
				?? ""
			if let d = try? c.decodeIfPresent(Double.self, forKey: .avgScore) {
				avgScore = d
			} else if let s = try? c.decodeIfPresent(String.self, forKey: .avgScore), let d = Double(s) {
				avgScore = d
			} else {
				avgScore = 0
			}
			count = Self.decodeInt(c, .count) ?? 0
			midScore = Self.decodeInt(c, .midScore) ?? 0
			durationMs = Self.decodeInt64(c, .duration) ?? 0
		}

		private static func decodeInt64(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64? {
			if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
			if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(s) }
			return nil
		}

		private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
			if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
			if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
			return nil
		}
	}
}

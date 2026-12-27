import Foundation

// MARK: - Video Cloud Dislike ("Not Interested")

extension VideoAPI {
	/// `dislike = true` sends "1" (not interested); `false` sends "2" (revert).
	@discardableResult
	public static func dislikeArchive(
		aid: Int?,
		bvid: String?,
		dislike: Bool = true
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		var params: [String: String] = [
			"dislike": dislike ? "1" : "2",
			"csrf": csrf,
		]
		if let aid, aid > 0 {
			params["aid"] = String(aid)
		} else if let trimmed = bvid?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
			params["bvid"] = trimmed
		} else {
			throw .apiError(code: -400, message: "Missing video identifier")
		}

		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/web-interface/archive/dislike",
				method: .post,
				params: params
			),
			type: EmptyResult.self
		)
	}
}

// MARK: - Cloud Danmaku Filter Models

public struct CloudDanmakuFilterResult: Decodable, Sendable {
	public let rule: [CloudDanmakuFilterRule]?

	enum CodingKeys: String, CodingKey {
		case rule
	}

	public init(rule: [CloudDanmakuFilterRule]?) {
		self.rule = rule
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		rule = try container.decodeIfPresent([CloudDanmakuFilterRule].self, forKey: .rule)
	}
}

public struct CloudDanmakuFilterRule: Decodable, Sendable, Identifiable, Hashable {
	public enum RuleKind: Int, Sendable, Hashable {
		case keyword = 0
		case regex = 1
		case userHash = 2
	}

	public let id: Int
	public let mid: Int?
	public let type: Int
	public let filter: String
	public let comment: String?
	public let ctime: Int?
	public let mtime: Int?

	public var kind: RuleKind? { RuleKind(rawValue: type) }
	public var isRegex: Bool { type == RuleKind.regex.rawValue }
	public var isImportableAsKeywordRule: Bool {
		type == RuleKind.keyword.rawValue || type == RuleKind.regex.rawValue
	}

	public init(
		id: Int,
		mid: Int? = nil,
		type: Int,
		filter: String,
		comment: String? = nil,
		ctime: Int? = nil,
		mtime: Int? = nil
	) {
		self.id = id
		self.mid = mid
		self.type = type
		self.filter = filter
		self.comment = comment
		self.ctime = ctime
		self.mtime = mtime
	}

	enum CodingKeys: String, CodingKey {
		case id, mid, type, filter, comment, ctime, mtime
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		if let intID = try? container.decode(Int.self, forKey: .id) {
			id = intID
		} else if let strID = try? container.decode(String.self, forKey: .id), let parsed = Int(strID) {
			id = parsed
		} else {
			id = 0
		}
		if let intMid = try? container.decodeIfPresent(Int.self, forKey: .mid) {
			mid = intMid
		} else if let strMid = try? container.decodeIfPresent(String.self, forKey: .mid) {
			mid = Int(strMid)
		} else {
			mid = nil
		}
		if let intType = try? container.decode(Int.self, forKey: .type) {
			type = intType
		} else if let strType = try? container.decode(String.self, forKey: .type), let parsed = Int(strType) {
			type = parsed
		} else {
			type = 0
		}
		filter = (try? container.decode(String.self, forKey: .filter)) ?? ""
		comment = try? container.decodeIfPresent(String.self, forKey: .comment)
		ctime = try? container.decodeIfPresent(Int.self, forKey: .ctime)
		mtime = try? container.decodeIfPresent(Int.self, forKey: .mtime)
	}
}

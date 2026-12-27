import Foundation

public enum DanmakuAPI {
	public static func metadata(oid: Int, pid: Int? = nil) async throws(BiliError) -> DanmakuSegmentResponse {
		var params: [String: String] = ["type": "1", "oid": String(oid)]
		if let pid, pid > 0 { params["pid"] = String(pid) }
		let (body, response) = try await BiliAPIClient.shared.requestRawResponse(
			BiliEndpoint(path: "/x/v2/dm/web/view", params: params)
		)
		return DanmakuSegmentResponse(
			status: response.statusCode,
			contentType: response.value(forHTTPHeaderField: "Content-Type"), body: body
		)
	}

	public static func segment(oid: Int, segmentIndex: Int) async throws(BiliError) -> DanmakuSegmentResponse {
		let (body, response) = try await BiliAPIClient.shared.requestRawResponse(
			BiliEndpoint(
				path: "/x/v2/dm/web/seg.so",
				params: [
					"type": "1",
					"oid": String(oid),
					"segment_index": String(segmentIndex)
				]
			)
		)
		return DanmakuSegmentResponse(
			status: response.statusCode,
			contentType: response.value(forHTTPHeaderField: "Content-Type"),
			body: body
		)
	}

	public static func postDanmaku(
		oid: Int,
		bvid: String,
		message: String,
		progress: Int,
		mode: Int = 1,
		color: Int = 16_777_215,
		fontSize: Int = 25
	) async throws(BiliError) -> PostDanmakuResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/dm/post",
				method: .post,
				params: [
					"type": "1",
					"oid": String(oid),
					"bvid": bvid,
					"msg": message,
					"progress": String(progress),
					"mode": String(mode),
					"color": String(color),
					"fontsize": String(fontSize),
					"pool": "0",
					"rnd": String(Int(Date().timeIntervalSince1970 * 1_000_000)),
					"csrf": csrf,
				]
			),
			type: PostDanmakuResult.self
		)
	}

	public static func getUserFilters() async throws(BiliError) -> [CloudDanmakuFilterRule] {
		guard AuthManager.shared.isLoggedIn else { throw .authRequired }
		let result = try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/dm/filter/user"),
			type: CloudDanmakuFilterResult.self
		)
		return result.rule ?? []
	}

	public static func likeDanmaku(
		cid: Int,
		dmid: String,
		like: Bool = true
	) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/dm/thumbup/add",
				method: .post,
				params: [
					"oid": String(cid),
					"dmid": dmid,
					"op": like ? "1" : "2",
					"platform": "web_player",
					"csrf": csrf,
				]
			),
			type: EmptyResult.self
		)
	}

	public static func reportDanmaku(
		cid: Int,
		dmid: String,
		reason: Int
	) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		let clampedReason = min(12, max(1, reason))
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/dm/report/add",
				method: .post,
				params: [
					"cid": String(cid),
					"dmid": dmid,
					"reason": String(clampedReason),
					"csrf": csrf,
				]
			),
			type: EmptyResult.self
		)
	}

	public static func addUserFilterEndpoint(
		type: CloudDanmakuFilterRule.RuleKind,
		filter: String,
		csrf: String
	) -> BiliEndpoint {
		BiliEndpoint(
			path: "/x/dm/filter/user/add",
			method: .post,
			params: [
				"type": String(type.rawValue),
				"filter": filter.trimmingCharacters(in: .whitespacesAndNewlines),
				"csrf": csrf,
			]
		)
	}

	public static func addUserFilter(
		type: CloudDanmakuFilterRule.RuleKind,
		filter: String
	) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else {
			throw .apiError(code: -400, message: "Empty filter")
		}
		_ = try await BiliAPIClient.shared.request(
			addUserFilterEndpoint(type: type, filter: trimmed, csrf: csrf),
			type: EmptyResult.self
		)
	}

	public static func deleteUserFilterEndpoint(id: Int, csrf: String) -> BiliEndpoint {
		BiliEndpoint(
			path: "/x/dm/filter/user/del",
			method: .post,
			params: [
				"ids": String(id),
				"csrf": csrf,
			]
		)
	}

	public static func submitCommandVote(
		aid: Int,
		cid: Int,
		progressMs: Int,
		dmid: String,
		vote: DanmakuCommandCard.Vote,
		optionIdx: Int
	) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		let option = vote.options.first { $0.idx == optionIdx }
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/dm/command/vote/post",
				method: .post,
				params: [
					"aid": String(aid),
					"cid": String(cid),
					"progress": String(max(1, progressMs)),
					"vote_id": String(vote.voteId),
					"vote_type": String(vote.voteType),
					"cmd_id_str": dmid,
					"option_id": String(optionIdx),
					"has_self_def": option?.hasSelfDef == true ? "1" : "0",
					"polaris_app_id": "100",
					"polaris_platform": "5",
					"csrf": csrf,
				],
				headers: ["Referer": "https://www.bilibili.com/video/av\(aid)/"]
			),
			type: EmptyResult.self
		)
	}

	public static func submitCommandGrade(
		aid: Int,
		cid: Int,
		progressMs: Int,
		gradeId: Int64,
		score: Int
	) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/dm/command/grade/post",
				method: .post,
				params: [
					"aid": String(aid),
					"cid": String(cid),
					"progress": String(max(1, progressMs)),
					"grade_id": String(gradeId),
					"grade_score": String(score),
					"csrf": csrf,
				],
				headers: ["Referer": "https://www.bilibili.com/video/av\(aid)/"]
			),
			type: EmptyResult.self
		)
	}

	public static func deleteUserFilter(id: Int) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		guard id > 0 else {
			throw .apiError(code: -400, message: "Invalid filter ID")
		}
		_ = try await BiliAPIClient.shared.request(
			deleteUserFilterEndpoint(id: id, csrf: csrf),
			type: EmptyResult.self
		)
	}
}

public struct PostDanmakuResult: Decodable, Sendable {
	public let dmid: Int?
	public let dmidStr: String?

	public var resolvedID: Int64? {
		if let dmid, dmid > 0 { return Int64(dmid) }
		guard let dmidStr, let parsed = Int64(dmidStr), parsed > 0 else { return nil }
		return parsed
	}

	enum CodingKeys: String, CodingKey {
		case dmid
		case dmidStr = "dmid_str"
	}
}

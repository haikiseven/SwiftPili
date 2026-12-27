import Foundation
import os

public enum CommentAPI {
	private struct WbiFallbackKey: Hashable, Sendable {
		let oid: Int
		let type: Int
		let sort: Int
	}

	private struct WbiFallbackState: Sendable {
		let nextPage: Int
		let nextOffset: String?
		let isEnd: Bool
		let totalCount: Int?
	}

	private static let wbiFallbackCache = OSAllocatedUnfairLock<[WbiFallbackKey: WbiFallbackState]>(initialState: [:])

	private static func encodePaginationStr(offset: String?) -> String? {
		guard let offset, !offset.isEmpty,
			  let data = try? JSONSerialization.data(withJSONObject: ["offset": offset]),
			  let json = String(data: data, encoding: .utf8) else {
			return nil
		}
		return json
	}
	public enum ListAuthentication: Sendable {
		case shared
		case anonymous
		case account(UserAPI.RelationMutationAuthentication)

		public var headers: [String: String] {
			if case .account(let authentication) = self { return authentication.headers }
			return [:]
		}

		public var cookiePolicy: BiliAPIClient.CookiePolicy {
			if case .shared = self { return .shared }
			return .isolated
		}
	}

	public static func getComments(
		oid: Int,
		type: Int = 1,
		sort: Int = 0,
		pn: Int = 1,
		ps: Int = 20,
		authentication: ListAuthentication = .shared
	) async throws(BiliError) -> CommentResult {
		let fallbackKey = WbiFallbackKey(oid: oid, type: type, sort: sort)
		if pn >= 2, let state = wbiFallbackCache.withLock({ $0[fallbackKey] }), state.nextPage == pn {
			if state.isEnd || state.nextOffset == nil || state.nextOffset?.isEmpty == true {
				return CommentResult(
					replies: [],
					page: state.totalCount.map { CommentResult.CommentPage(count: $0, num: pn, size: ps) },
					cursorNextOffset: nil,
					cursorIsEnd: true
				)
			}
			return try await fetchWbiMainComments(
				oid: oid, type: type, sort: sort, pn: pn, ps: ps,
				offset: state.nextOffset, authentication: authentication, fallbackKey: fallbackKey
			)
		}

		do {
			let result = try await BiliAPIClient.shared.request(
				BiliEndpoint(
					path: "/x/v2/reply",
					params: [
						"oid": String(oid),
						"type": String(type),
						"sort": String(sort),
						"pn": String(pn),
						"ps": String(ps),
					],
					headers: authentication.headers
				),
				type: CommentResult.self,
				cookiePolicy: authentication.cookiePolicy
			)
			if pn == 1 {
				wbiFallbackCache.withLock { _ = $0.removeValue(forKey: fallbackKey) }
			}
			return result
		} catch {
			guard pn == 1, !error.isCancellation, !Task.isCancelled else { throw error }
			if case .apiError(let code, _) = error, code == 12002 || code == 12061 {
				throw error
			}
			PlayerLog.log("[CommentAPI] /x/v2/reply failed (\(error)), falling back to /x/v2/reply/wbi/main")
			return try await fetchWbiMainComments(
				oid: oid, type: type, sort: sort, pn: 1, ps: ps,
				offset: nil, authentication: authentication, fallbackKey: fallbackKey
			)
		}
	}

	private static func fetchWbiMainComments(
		oid: Int,
		type: Int,
		sort: Int,
		pn: Int,
		ps: Int,
		offset: String?,
		authentication: ListAuthentication,
		fallbackKey: WbiFallbackKey
	) async throws(BiliError) -> CommentResult {
		var params: [String: String] = [
			"oid": String(oid),
			"type": String(type),
			"mode": sort == 0 ? "2" : "3",
			"ps": String(ps),
			"web_location": "1315875",
		]
		if let paginationStr = encodePaginationStr(offset: offset) {
			params["pagination_str"] = paginationStr
		}
		let result = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/reply/wbi/main",
				params: params,
				headers: authentication.headers
			),
			type: CommentResult.self,
			cookiePolicy: authentication.cookiePolicy
		)
		let nextState = WbiFallbackState(
			nextPage: pn + 1,
			nextOffset: result.cursorNextOffset,
			isEnd: result.cursorIsEnd ?? ((result.replies ?? []).isEmpty),
			totalCount: result.page?.count
		)
		wbiFallbackCache.withLock { cache in
			if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
			cache[fallbackKey] = nextState
		}
		return result
	}

	public static func getReplies(
		oid: Int,
		rootID: Int,
		type: Int = 1,
		pn: Int = 1,
		ps: Int = 20
	) async throws(BiliError) -> CommentResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/reply/reply",
				params: [
					"oid": String(oid),
					"type": String(type),
					"root": String(rootID),
					"pn": String(pn),
					"ps": String(ps),
				],

			),
			type: CommentResult.self
		)
	}

	public static func postComment(
		oid: Int,
		message: String,
		type: Int = 1,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		authentication: UserAPI.RelationMutationAuthentication? = nil
	) async throws(BiliError) -> PostCommentResult {
		var params: [String: String] = [
			"oid": String(oid),
			"type": String(type),
			"message": message,
		]
		if authentication == nil {
			guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
			params["csrf"] = csrf
		}
		if let root { params["root"] = String(root) }
		if let parent { params["parent"] = String(parent) }
		if !pictures.isEmpty {
			guard let data = try? JSONSerialization.data(withJSONObject: pictures.map(\.asJSONObject)),
				  let json = String(data: data, encoding: .utf8) else {
				throw .apiError(code: -1, message: "Failed to encode comment pictures")
			}
			params["pictures"] = json
		}

		let path = "/x/v2/reply/add"
		if let authentication {
			return try await BiliAPIClient.shared.request(
				authentication.post(path: path, params: params),
				type: PostCommentResult.self,
				cookiePolicy: .isolated
			)
		}
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: path, method: .post, params: params),
			type: PostCommentResult.self
		)
	}

	public static func likeComment(
		oid: Int,
		type: Int,
		rpid: Int,
		like: Bool
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/reply/action",
				method: .post,
				params: [
					"oid": String(oid), "type": String(type),
					"rpid": String(rpid), "action": like ? "1" : "0",
					"csrf": csrf,
				]
			),
			type: EmptyResult.self
		)
	}

	public static func hateComment(
		oid: Int,
		type: Int,
		rpid: Int,
		hate: Bool
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/reply/hate",
				method: .post,
				params: [
					"oid": String(oid), "type": String(type),
					"rpid": String(rpid), "action": hate ? "1" : "0",
					"csrf": csrf,
				]
			),
			type: EmptyResult.self
		)
	}

	public static let reportReasons: [(code: Int, label: String)] = [
		(1, String(localized: "Spam")),
		(2, String(localized: "Pornography")),
		(3, String(localized: "Flooding")),
		(4, String(localized: "Provocation")),
		(5, String(localized: "Spoiler")),
		(7, String(localized: "Personal attack")),
		(8, String(localized: "Irrelevant")),
		(0, String(localized: "Other")),
	]

	public static func deleteComment(
		oid: Int,
		type: Int,
		rpid: Int
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/v2/reply/del", method: .post, params: [
				"oid": String(oid), "type": String(type),
				"rpid": String(rpid), "csrf": csrf,
			]),
			type: EmptyResult.self
		)
	}

	public static func reportComment(
		oid: Int,
		type: Int,
		rpid: Int,
		reason: Int,
		content: String = ""
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		var params: [String: String] = [
			"oid": String(oid), "type": String(type),
			"rpid": String(rpid), "reason": String(reason),
			"csrf": csrf,
			// Bilibili's /x/v2/reply/report endpoint expects these client metadata fields.
			"gaia_source": "main_h5",
			"scene": "main",
			"platform": "android",
			"add_blacklist": "0",
		]
		if !content.isEmpty { params["content"] = content }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/v2/reply/report", method: .post, params: params),
			type: EmptyResult.self
		)
	}

	public static func getEmotePanel() async throws(BiliError) -> EmotePanelResult {
		let panel = try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/emote/user/panel/web", params: ["business": "reply"]),
			type: EmotePanelResult.self
		)
		if panel.packages?.contains(where: { $0.emote?.isEmpty == false }) == true {
			return panel
		}
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/emote/package", params: ["business": "reply", "ids": "1"]),
			type: EmotePanelResult.self
		)
	}

	public enum CommentVisibility: Equatable, Sendable {
		case visible
		case notFound
		case unknown
	}

	public static func checkCommentVisibleAnonymously(
		oid: Int,
		rpid: Int,
		root: Int? = nil,
		type: Int = 1,
		access: ExperimentalAccessReceipt,
		operation: ExperimentalAccessPermit? = nil
	) async -> CommentVisibility {
		let permission = VerificationPermission(access: access, operation: operation)
		guard permission.isValid else { return .unknown }
		var rootFetcher: (@Sendable () async -> Data?)?
		if root == nil {
			rootFetcher = {
				await fetchListAnonymously(
					oid: oid, type: type, root: rpid, pn: 1, ps: 5, offset: nil, permission: permission
				)
			}
		}
		return await lookupVisibility(
			rpid: rpid,
			root: root,
			fetch: { page, size, offset in
				await fetchListAnonymously(
					oid: oid, type: type, root: root, pn: page, ps: size, offset: offset, permission: permission
				)
			},
			fetchRoot: rootFetcher
		)
	}

	private struct VisibilityReplyID: Decodable {
		let value: Int?

		enum CodingKeys: String, CodingKey {
			case rpid
			case rpidStr = "rpid_str"
		}

		init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			if let rpid = try? container.decode(Int.self, forKey: .rpid), rpid > 0 {
				value = rpid
			} else if let str = try? container.decode(String.self, forKey: .rpidStr), let parsed = Int(str), parsed > 0 {
				value = parsed
			} else {
				value = nil
			}
		}
	}

	private struct VisibilityCursor: Decodable {
		struct PaginationReply: Decodable {
			let nextOffset: String?
			enum CodingKeys: String, CodingKey {
				case nextOffset = "next_offset"
			}
		}

		let isEnd: Bool?
		let paginationReply: PaginationReply?

		enum CodingKeys: String, CodingKey {
			case isEnd = "is_end"
			case paginationReply = "pagination_reply"
		}
	}

	private struct VisibilityPage: Decodable {
		struct Reply: Decodable {
			let id: Int?
			let replies: [VisibilityReplyID]?

			enum CodingKeys: CodingKey { case replies }

			init(from decoder: any Decoder) throws {
				id = try VisibilityReplyID(from: decoder).value
				let container = try decoder.container(keyedBy: CodingKeys.self)
				replies = try? container.decode([VisibilityReplyID].self, forKey: .replies)
			}
		}

		let replies: [Reply]?
		let topReplies: [Reply]?
		let page: CommentResult.CommentPage?
		let cursor: VisibilityCursor?

		enum CodingKeys: String, CodingKey {
			case replies, page, cursor
			case topReplies = "top_replies"
		}

		func contains(_ rpid: Int) -> Bool {
			func matches(_ reply: Reply) -> Bool {
				reply.id == rpid || reply.replies?.contains(where: { $0.value == rpid }) == true
			}
			return replies?.contains(where: matches) == true || topReplies?.contains(where: matches) == true
		}
	}

	private struct VisibilityRootPage: Decodable {
		let root: VisibilityReplyID?
	}

	public static func lookupVisibility(
		rpid: Int,
		root: Int?,
		fetch: @Sendable (Int, Int, String?) async -> Data?,
		fetchRoot: (@Sendable () async -> Data?)? = nil
	) async -> CommentVisibility {
		guard rpid > 0, root.map({ $0 > 0 }) ?? true else { return .unknown }
		func read(_ page: Int, _ size: Int, offset: String? = nil) async -> VisibilityPage? {
			guard !Task.isCancelled, let data = await fetch(page, size, offset), !Task.isCancelled,
				  let result = try? JSONDecoder().decode(BiliResponse<VisibilityPage>.self, from: data),
				  result.code == 0 else { return nil }
			return result.data
		}

		if root != nil {
			guard let first = await read(1, 49) else { return .unknown }
			if first.contains(rpid) { return .visible }
			guard let count = first.page?.count, count >= 0 else { return .unknown }
			guard count > 0 else { return .notFound }
			let size = first.page?.size ?? first.replies?.count ?? 0
			guard size > 0 else { return .unknown }
			let last = 1 + (count - 1) / size
			// Check the tail for recent replies. A miss never proves a moderation decision.
			for page in stride(from: last, through: max(2, last - 1), by: -1) {
				guard let result = await read(page, size), result.page?.num.map({ $0 == page }) != false else {
					return .unknown
				}
				if result.contains(rpid) { return .visible }
			}
			return last <= 3 ? .notFound : .unknown
		}

		func probeTopLevelRoot() async -> CommentVisibility? {
			guard let fetchRoot, !Task.isCancelled, let data = await fetchRoot(), !Task.isCancelled,
				  let result = try? JSONDecoder().decode(BiliResponse<VisibilityRootPage>.self, from: data) else {
				return nil
			}
			if result.code == 0 {
				return result.data?.root?.value == rpid ? .visible : .notFound
			}
			if result.code == 12006 || result.code == 12022 {
				return .notFound
			}
			return .unknown
		}

		var offset: String?
		var reachedEnd = false
		for page in 1...3 {
			guard let result = await read(page, 30, offset: offset) else {
				return await probeTopLevelRoot() ?? .unknown
			}
			if result.contains(rpid) { return .visible }
			if result.cursor?.isEnd == true {
				reachedEnd = true
				break
			}
			guard let next = result.cursor?.paginationReply?.nextOffset, !next.isEmpty, next != offset else {
				break
			}
			offset = next
		}
		if let direct = await probeTopLevelRoot() {
			return direct
		}
		return reachedEnd ? .notFound : .unknown
	}

	private struct VerificationPermission: Sendable {
		let access: ExperimentalAccessReceipt
		let operation: ExperimentalAccessPermit?
		var isValid: Bool {
			!Task.isCancelled && access.feature == .commentTools && access.isValid
				&& operation?.isValid != false && ExperimentalSettingsPolicy.isAllowed(.commentTools)
		}
	}

	private static func fetchListAnonymously(
		oid: Int,
		type: Int,
		root: Int?,
		pn: Int,
		ps: Int,
		offset: String?,
		permission: VerificationPermission
	) async -> Data? {
		guard permission.isValid else { return nil }
		var comps: URLComponents
		if let root {
			comps = URLComponents(string: "https://api.bilibili.com/x/v2/reply/reply")!
			comps.queryItems = [
				URLQueryItem(name: "oid", value: String(oid)),
				URLQueryItem(name: "type", value: String(type)),
				URLQueryItem(name: "pn", value: String(pn)),
				URLQueryItem(name: "ps", value: String(ps)),
				URLQueryItem(name: "root", value: String(root)),
			]
		} else {
			var rawParams: [String: String] = [
				"oid": String(oid),
				"type": String(type),
				"mode": "2",
				"ps": String(ps),
				"web_location": "1315875",
			]
			if let paginationStr = encodePaginationStr(offset: offset) {
				rawParams["pagination_str"] = paginationStr
			}
			guard let signed = try? await WBISigner.shared.sign(
				params: rawParams,
				includeAntiRiskParams: true
			) else { return nil }
			guard permission.isValid else { return nil }
			comps = URLComponents(string: "https://api.bilibili.com/x/v2/reply/wbi/main")!
			comps.percentEncodedQuery = BiliQueryEncoding.encode(signed)
		}
		guard permission.isValid, let url = comps.url else { return nil }

		var request = URLRequest(url: url)
		for (key, value) in BiliAPIClient.defaultWebHeaders {
			request.setValue(value, forHTTPHeaderField: key)
		}
		let deviceCookies = BuvidManager.deviceCookies(for: url)
		if let cookieHeader = HTTPCookie.requestHeaderFields(with: deviceCookies)["Cookie"],
		   !cookieHeader.isEmpty {
			request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
		}

		let config = URLSessionConfiguration.ephemeral
		config.httpShouldSetCookies = false
		config.httpCookieAcceptPolicy = .never
		let session = URLSession(configuration: config)
		defer { session.finishTasksAndInvalidate() }

		do {
			guard permission.isValid else { return nil }
			let (data, response) = try await session.data(for: request)
			guard permission.isValid, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
				return nil
			}
			return data
		} catch {
			guard permission.isValid else { return nil }
			PlayerLog.log("[CommentAPI] anonymous visibility fetch failed: \(error)")
			return nil
		}
	}
}

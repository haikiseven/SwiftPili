import Foundation

enum CommentAPI {
	private static func encodePaginationStr(offset: String?) -> String? {
		guard let offset, !offset.isEmpty,
			  let data = try? JSONSerialization.data(withJSONObject: ["offset": offset]),
			  let json = String(data: data, encoding: .utf8) else {
			return nil
		}
		return json
	}

	enum ListAuthentication: Sendable {
		case shared
		case anonymous
		case account(UserAPI.RelationMutationAuthentication)

		var headers: [String: String] {
			if case .account(let authentication) = self { return authentication.headers }
			return [:]
		}

		var cookiePolicy: BiliAPIClient.CookiePolicy {
			if case .shared = self { return .shared }
			return .isolated
		}
	}

	typealias ListRequest = @Sendable (BiliEndpoint, BiliAPIClient.CookiePolicy) async throws(BiliError) -> CommentResult

	static func getComments(
		oid: Int,
		type: Int = 1,
		sort: Int = 0,
		page: CommentListPage = .first,
		ps: Int = 20,
		authentication: ListAuthentication = .shared,
		request: ListRequest = { (endpoint, policy) async throws(BiliError) in
			try await BiliAPIClient.shared.request(endpoint, type: CommentResult.self, cookiePolicy: policy)
		}
	) async throws(BiliError) -> CommentResult {
		let common = ["oid": String(oid), "type": String(type), "ps": String(ps)]
		let offset: String?
		switch page {
		case .first: offset = nil
		case .wbi(_, let value): offset = value
		case .legacy:
			return try await legacyComments(common, sort: sort, number: page.number, authentication: authentication, request: request)
		}

		var params = common
		params["mode"] = sort == 0 ? "2" : "3"
		params["web_location"] = "1315875"
		params["pagination_str"] = encodePaginationStr(offset: offset)
		do throws(BiliError) {
			let endpoint = BiliEndpoint(path: "/x/v2/reply/wbi/main", params: params, headers: authentication.headers)
			var result = try await request(endpoint, authentication.cookiePolicy)
			if page == .first { try validateFirstPage(result) }
			let next = result.cursorNextOffset
			if result.cursorIsEnd == false, next?.isEmpty != false {
				throw invalidPage("Nonterminal WBI comment page has no next offset")
			}
			if result.cursorIsEnd != true, let next, !next.isEmpty, next != offset {
				result.nextPage = .wbi(number: page.number + 1, offset: next)
			} else {
				result.nextPage = nil
			}
			return result
		} catch {
			// Page numbers cannot resume a WBI cursor. Only a new list can change endpoints.
			guard page == .first, !Task.isCancelled, !error.isCancellation else { throw error }
			if case .apiError(let code, _) = error, code == 12002 || code == 12061 { throw error }
			PlayerLog.log("[CommentAPI] WBI first page failed (\(error)), trying /x/v2/reply")
			return try await legacyComments(common, sort: sort, number: 1, authentication: authentication, request: request)
		}
	}

	private static func legacyComments(
		_ common: [String: String], sort: Int, number: Int,
		authentication: ListAuthentication, request: ListRequest
	) async throws(BiliError) -> CommentResult {
		var params = common
		params["sort"] = String(sort)
		params["pn"] = String(number)
		let endpoint = BiliEndpoint(path: "/x/v2/reply", params: params, headers: authentication.headers)
		var result = try await request(endpoint, authentication.cookiePolicy)
		if number == 1 { try validateFirstPage(result) }
		result.nextPage = result.replies?.isEmpty == false ? .legacy(number + 1) : nil
		if let count = result.page?.count, count > 0, let size = result.page?.size, size > 0,
		   (count - 1) / size < number {
			result.nextPage = nil
		}
		return result
	}

	private static func validateFirstPage(_ result: CommentResult) throws(BiliError) {
		if result.replies?.isEmpty == false || result.topReplies?.isEmpty == false { return }
		if result.cursorIsEnd == true { return }
		if let page = result.page, page.num == 1, (page.size ?? 0) > 0 { return }
		throw invalidPage("Missing pagination for empty comments")
	}

	private static func invalidPage(_ reason: String) -> BiliError {
		.decodingFailed(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: reason)))
	}

	static func getReplies(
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

	static func aidToBvid(_ aid: Int) -> String? {
		guard aid > 0 else { return nil }
		let table = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")
		let xorCode: UInt64 = 23_442_827_791_579
		let maxAid: UInt64 = 1 << 51
		let base: UInt64 = 58
		var chars: [Character] = Array("BV1000000000")
		var tmp = (maxAid | UInt64(aid)) ^ xorCode
		var idx = chars.count - 1
		while tmp > 0 && idx >= 3 {
			chars[idx] = table[Int(tmp % base)]
			tmp /= base
			idx -= 1
		}
		chars.swapAt(3, 9)
		chars.swapAt(4, 7)
		return String(chars)
	}

	static func commentReferer(oid: Int, type: Int) -> String {
		switch type {
		case 1:
			if let bvid = aidToBvid(oid) {
				return "https://www.bilibili.com/video/\(bvid)/"
			}
			return "https://www.bilibili.com/video/av\(oid)/"
		case 12:
			return "https://www.bilibili.com/read/cv\(oid)"
		case 17:
			return "https://t.bilibili.com/\(oid)"
		case 11:
			return "https://t.bilibili.com/"
		default:
			return BiliAPIClient.defaultReferer
		}
	}

	static let webLocaleJSON = #"{"always_translate":false,"c_locale":{"language":"zh","script":"Hans"}}"#

	static func postCommentEndpoint(
		oid: Int,
		message: String,
		type: Int = 1,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		csrf: String? = nil,
		webEnvToken: String? = nil,
		gaiaMetadataBin: String? = nil,
		interactionLog: String? = nil,
		authentication: UserAPI.RelationMutationAuthentication? = nil
	) throws(BiliError) -> BiliEndpoint {
		var params: [String: String] = [
			"oid": String(oid),
			"type": String(type),
			"message": message,
			"plat": "1",
			"gaia_source": "main_web",
			"statistics": #"{"appId":100,"platform":5}"#,
		]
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
		let referer = commentReferer(oid: oid, type: type)
		var signedQuery: [String: String] = ["x-bili-locale-json": webLocaleJSON]
		if let interactionLog, !interactionLog.isEmpty {
			signedQuery["dm_img_list"] = interactionLog
		}
		let unsignedQuery: [String: String] = webEnvToken.flatMap { $0.isEmpty ? nil : ["b_wet": $0] } ?? [:]
		var extraHeaders: [String: String] = [:]
		if let gaiaMetadataBin, !gaiaMetadataBin.isEmpty {
			extraHeaders["x-bili-metadata-gaia-bin"] = gaiaMetadataBin
		}
		if let authentication {
			return authentication.post(
				path: path,
				params: params,
				referer: referer,
				queryParams: signedQuery,
				signType: .wbi,
				unsignedQueryParams: unsignedQuery,
				extraHeaders: extraHeaders
			)
		}
		guard let token = csrf ?? AuthManager.shared.biliJct else { throw .authRequired }
		params["csrf"] = token
		extraHeaders["Referer"] = referer
		return BiliEndpoint(
			path: path,
			method: .post,
			params: params,
			queryParams: signedQuery,
			unsignedQueryParams: unsignedQuery,
			signType: .wbi,
			headers: extraHeaders
		)
	}

	static func postComment(
		oid: Int,
		message: String,
		type: Int = 1,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		authentication: UserAPI.RelationMutationAuthentication? = nil,
		expectedSessionGeneration: UUID? = nil
	) async throws(BiliError) -> PostCommentResult {
		let resolvedAuth: UserAPI.RelationMutationAuthentication
		if let authentication {
			resolvedAuth = authentication
		} else {
			guard let captured = await MainActor.run(body: { UserAPI.RelationMutationAuthentication.captureCurrent() }) else {
				throw .authRequired
			}
			resolvedAuth = captured
		}
		let capturedSession = expectedSessionGeneration ?? resolvedAuth.sessionGeneration
		return try await postComment(
			oid: oid,
			message: message,
			type: type,
			root: root,
			parent: parent,
			pictures: pictures,
			authentication: resolvedAuth,
			isSessionCurrent: {
				await MainActor.run {
					AuthManager.shared.isLoggedIn && AuthManager.shared.sessionGeneration == capturedSession
				}
			},
			prepare: {
				await BuvidManager.bootstrapNetworkIdentity()
				async let bWet = BuvidManager.generateWebEnvToken()
				async let gaiaBin = BuvidManager.gaiaMetadataHeaderValue(maxWaitSeconds: 4.0)
				return await (bWet, gaiaBin)
			},
			dispatch: { (endpoint, cookiePolicy) async throws(BiliError) in
				try await BiliAPIClient.shared.request(
					endpoint,
					type: PostCommentResult.self,
					cookiePolicy: cookiePolicy
				)
			}
		)
	}

	static func postComment(
		oid: Int,
		message: String,
		type: Int = 1,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		authentication: UserAPI.RelationMutationAuthentication,
		isSessionCurrent: @Sendable () async -> Bool,
		prepare: @Sendable () async -> (String?, String?),
		dispatch: @Sendable (BiliEndpoint, BiliAPIClient.CookiePolicy) async throws(BiliError) -> PostCommentResult
	) async throws(BiliError) -> PostCommentResult {
		let (envToken, gaiaHeader) = await prepare()
		let sessionStillCurrent = await isSessionCurrent()
		guard sessionStillCurrent, !Task.isCancelled else {
			throw .network(URLError(.cancelled))
		}
		let endpoint = try postCommentEndpoint(
			oid: oid,
			message: message,
			type: type,
			root: root,
			parent: parent,
			pictures: pictures,
			webEnvToken: envToken,
			gaiaMetadataBin: gaiaHeader,
			interactionLog: BuvidManager.makeCommentInteractionLog(),
			authentication: authentication
		)
		let result = try await dispatch(endpoint, .isolated)
		if let action = result.successAction, action != 0 {
			PlayerLog.log(
				"[CommentAPI] reply/add rpid=\(result.rpid ?? 0) success_action=\(action) toast=\(result.successToast ?? "")"
			)
		}
		return result
	}

	static func likeComment(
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
					"statistics": #"{"appId":100,"platform":5}"#,
					"csrf": csrf,
				],
				headers: ["Referer": commentReferer(oid: oid, type: type)]
			),
			type: EmptyResult.self
		)
	}

	static func hateComment(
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
					"statistics": #"{"appId":100,"platform":5}"#,
					"csrf": csrf,
				],
				headers: ["Referer": commentReferer(oid: oid, type: type)]
			),
			type: EmptyResult.self
		)
	}

	static let reportReasons: [(code: Int, label: String)] = [
		(1, String(localized: "Spam")),
		(2, String(localized: "Pornography")),
		(3, String(localized: "Flooding")),
		(4, String(localized: "Provocation")),
		(5, String(localized: "Spoiler")),
		(7, String(localized: "Personal attack")),
		(8, String(localized: "Irrelevant")),
		(0, String(localized: "Other")),
	]

	static func deleteComment(
		oid: Int,
		type: Int,
		rpid: Int
	) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v2/reply/del",
				method: .post,
				params: [
					"oid": String(oid), "type": String(type),
					"rpid": String(rpid), "csrf": csrf,
				],
				headers: ["Referer": commentReferer(oid: oid, type: type)]
			),
			type: EmptyResult.self
		)
	}

	static func reportComment(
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

	static func getEmotePanel() async throws(BiliError) -> EmotePanelResult {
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

	enum CommentVisibility: Equatable, Sendable {
		case visible
		case notFound
		case unknown
	}

	static func checkCommentVisibleAnonymously(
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

	// A public lookup needs only reply IDs. Missing profile or content fields must not drop a match.
	private struct VisibilityPage: Decodable {
		struct Reply: Decodable {
			let id: Int?
			let replies: [CommentReplyID]?

			enum CodingKeys: CodingKey { case replies }

			init(from decoder: any Decoder) throws {
				id = try CommentReplyID(from: decoder).value
				let container = try decoder.container(keyedBy: CodingKeys.self)
				replies = try? container.decode([CommentReplyID].self, forKey: .replies)
			}
		}

		struct TopContainer: Decodable {
			let admin: Reply?
			let upper: Reply?
			let vote: Reply?
		}

		struct UpperContainer: Decodable {
			let top: Reply?
		}

		let replies: [Reply]?
		let topReplies: [Reply]?
		let top: TopContainer?
		let upper: UpperContainer?
		let page: CommentResult.CommentPage?
		let cursor: CommentResult.CursorInfo?

		enum CodingKeys: String, CodingKey {
			case replies, page, cursor, top, upper
			case topReplies = "top_replies"
		}

		func contains(_ rpid: Int) -> Bool {
			func matches(_ reply: Reply) -> Bool {
				reply.id == rpid || reply.replies?.contains(where: { $0.value == rpid }) == true
			}
			let pinned = [top?.admin, top?.upper, top?.vote, upper?.top].compactMap { $0 }
			return replies?.contains(where: matches) == true
				|| topReplies?.contains(where: matches) == true
				|| pinned.contains(where: matches)
		}
	}

	private struct VisibilityRootPage: Decodable {
		let root: CommentReplyID?
	}

	static func lookupVisibility(
		rpid: Int, root: Int?,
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
		request.setValue(commentReferer(oid: oid, type: type), forHTTPHeaderField: "Referer")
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

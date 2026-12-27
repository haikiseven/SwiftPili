import Foundation

enum DynamicAPI {
	typealias AttachmentPicture =
		DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicDesc.RichTextNode.Picture

	static func getFeed(
		type: String? = "all",
		hostMID: Int? = nil,
		offset: String = "",
		page: Int = 1
	) async throws(BiliError) -> DynamicFeedResult {
		var params: [String: String] = [
			"page": String(page),
			"features": "itemOpusStyle",
		]
		if let hostMID {
			params["host_mid"] = String(hostMID)
		} else {
			params["type"] = type ?? "all"
		}
		if !offset.isEmpty {
			params["offset"] = offset
		}

		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/feed/all",
				params: params,
				signType: .wbi
			),
			type: DynamicFeedResult.self
		)
	}

	static func getFollowingPeoplePortal() async throws(BiliError) -> DynamicPortalResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/portal",
				params: ["up_list_more": "1", "web_location": "333.1365"]
			),
			type: DynamicPortalResult.self
		)
	}

	static func getFollowingPeopleUpdates(
		offset: String
	) async throws(BiliError) -> DynamicFollowingUpdatePage {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/uplist",
				params: [
					"offset": offset,
					"platform": "web",
					"web_location": "333.1365",
				]
			),
			type: DynamicFollowingUpdatePage.self
		)
	}

	static func getDetail(dynamicId: String) async throws(BiliError) -> DynamicDetailResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/detail",
				params: ["id": dynamicId, "features": "itemOpusStyle"],
				signType: .wbi
			),
			type: DynamicDetailResult.self
		)
	}

	static func getPictures(
		attachmentID: String
	) async throws(BiliError) -> [AttachmentPicture] {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/detail/pic",
				params: ["id": attachmentID, "web_location": "333.1368"]
			),
			type: [AttachmentPicture].self
		)
	}

	static func getForwardList(dynamicId: String, offset: String = "") async throws(BiliError) -> DynamicForwardResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/detail/forward",
				params: ["id": dynamicId, "offset": offset],
				signType: .wbi
			),
			type: DynamicForwardResult.self
		)
	}

	static func getReactionList(dynamicId: String, offset: String = "") async throws(BiliError) -> DynamicReactionResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/polymer/web-dynamic/v1/detail/reaction",
				params: ["id": dynamicId, "offset": offset, "web_location": "333.1369"],
				signType: .wbi
			),
			type: DynamicReactionResult.self
		)
	}

	static func likeDynamic(dynamicId: String, up: Int) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/dynamic_like/v1/dynamic_like/thumb",
				method: .post,
				params: [
					"dynamic_id": dynamicId,
					"up": String(up),
					"csrf_token": csrf,
					"csrf": csrf,
				],
				baseURL: "https://api.vc.bilibili.com"
			),
			type: EmptyResult.self
		)
	}

	static func repostDynamic(dynamicId: String, content: String) async throws(BiliError) -> EmptyResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/dynamic_repost/v1/dynamic_repost/repost",
				method: .post,
				params: [
					"dynamic_id": dynamicId,
					"content": content.isEmpty ? "转发动态" : content,
					"csrf_token": csrf,
					"csrf": csrf,
				],
				baseURL: "https://api.vc.bilibili.com"
			),
			type: EmptyResult.self
		)
	}

	static func buildCreateMomentDynReq(
		text: String,
		pictures: [ComposedPicture] = [],
		mentions: [String: Int] = [:]
	) -> String {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let contents = buildRichContents(trimmed, mentions: mentions)
		var payload: [String: Any] = [
			"content": ["contents": contents],
			"scene": pictures.isEmpty ? 1 : 2,
		]
		if !pictures.isEmpty {
			payload["pics"] = pictures.map { pic -> [String: Any] in
				[
					"img_src": pic.imgSrc,
					"img_width": Int(pic.width.rounded()),
					"img_height": Int(pic.height.rounded()),
					"img_size": max(1.0, (pic.width * pic.height) / 10_000.0),
				]
			}
		}
		guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
			  let json = String(data: data, encoding: .utf8) else {
			return "{\"content\":{\"contents\":[{\"raw_text\":\"\(trimmed.jsonEscaped)\",\"type\":1,\"biz_id\":\"\"}]},\"scene\":1}"
		}
		return json
	}

	private static func buildRichContents(_ text: String, mentions: [String: Int]) -> [[String: Any]] {
		guard !text.isEmpty else { return [] }
		guard !mentions.isEmpty, text.contains("@") else {
			return [["raw_text": text, "type": 1, "biz_id": ""]]
		}
		let orderedNames = mentions.keys.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
		guard !orderedNames.isEmpty else {
			return [["raw_text": text, "type": 1, "biz_id": ""]]
		}
		var result: [[String: Any]] = []
		var plainBuffer = ""
		var cursor = text.startIndex

		func flushPlain() {
			guard !plainBuffer.isEmpty else { return }
			result.append(["raw_text": plainBuffer, "type": 1, "biz_id": ""])
			plainBuffer.removeAll(keepingCapacity: true)
		}

		while cursor < text.endIndex {
			if text[cursor] == "@" {
				let afterAt = text.index(after: cursor)
				var matched: (name: String, mid: Int, next: String.Index, raw: String)?
				for name in orderedNames {
					guard let end = text.index(afterAt, offsetBy: name.count, limitedBy: text.endIndex),
						  text[afterAt..<end] == name else { continue }
					if end == text.endIndex {
						matched = (name, mentions[name]!, end, "@\(name) ")
						break
					}
					if text[end] == " " {
						let afterSpace = text.index(after: end)
						matched = (name, mentions[name]!, afterSpace, "@\(name) ")
						break
					}
				}
				if let matched {
					flushPlain()
					result.append([
						"raw_text": matched.raw,
						"type": 2,
						"biz_id": String(matched.mid),
					])
					cursor = matched.next
					continue
				}
			}
			plainBuffer.append(text[cursor])
			cursor = text.index(after: cursor)
		}
		flushPlain()
		return result
	}

	static func createMoment(
		text: String,
		pictures: [ComposedPicture] = [],
		mentions: [String: Int] = [:]
	) async throws(BiliError) -> CreateDynamicResult {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		await BuvidManager.bootstrapNetworkIdentity()
		var headers: [String: String] = ["Referer": "https://t.bilibili.com/"]
		if let gaiaBin = await BuvidManager.gaiaMetadataHeaderValue(maxWaitSeconds: 4.0) {
			headers["x-bili-metadata-gaia-bin"] = gaiaBin
		}
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/dynamic/feed/create/dyn",
				method: .post,
				params: [
					"dyn_req": buildCreateMomentDynReq(text: text, pictures: pictures, mentions: mentions),
					"csrf": csrf,
				],
				headers: headers
			),
			type: CreateDynamicResult.self
		)
	}

	static func deleteDynamic(dynamicId: String) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/dynamic_svr/v1/dynamic_svr/rm_dynamic",
				method: .post,
				params: [
					"dynamic_id": dynamicId,
					"csrf_token": csrf,
					"csrf": csrf,
				],
				baseURL: "https://api.vc.bilibili.com"
			),
			type: EmptyResult.self
		)
	}
}

enum MomentDraftStore {
	private static let keyPrefix = "swiftpili_moment_draft_"
	private static let mentionsKeyPrefix = "swiftpili_moment_draft_mentions_"

	static func accountScope() -> String {
		AuthManager.shared.dedeUserID ?? "guest"
	}

	static func load(
		accountScope: String = accountScope(),
		defaults: UserDefaults = .standard
	) -> String {
		defaults.string(forKey: keyPrefix + accountScope) ?? ""
	}

	static func validatedMentions(_ mentions: [String: Int], in text: String) -> [String: Int] {
		guard !mentions.isEmpty, !text.isEmpty else { return [:] }
		return mentions.filter { name, mid in
			!name.isEmpty && mid > 0 && text.contains("@\(name)")
		}
	}

	static func loadMentions(
		for text: String,
		accountScope: String = accountScope(),
		defaults: UserDefaults = .standard
	) -> [String: Int] {
		guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  let data = defaults.data(forKey: mentionsKeyPrefix + accountScope),
			  let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
			return [:]
		}
		return validatedMentions(decoded, in: text)
	}

	static func saveMentions(
		_ mentions: [String: Int],
		for text: String,
		accountScope: String = accountScope(),
		defaults: UserDefaults = .standard
	) {
		let key = mentionsKeyPrefix + accountScope
		let valid = validatedMentions(mentions, in: text)
		if valid.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
			defaults.removeObject(forKey: key)
		} else if let data = try? JSONEncoder().encode(valid) {
			defaults.set(data, forKey: key)
		}
	}

	static func save(
		_ text: String,
		accountScope: String = accountScope(),
		defaults: UserDefaults = .standard
	) {
		let key = keyPrefix + accountScope
		if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
			defaults.removeObject(forKey: key)
			defaults.removeObject(forKey: mentionsKeyPrefix + accountScope)
		} else {
			defaults.set(text, forKey: key)
		}
	}

	static func clear(
		accountScope: String = accountScope(),
		defaults: UserDefaults = .standard
	) {
		defaults.removeObject(forKey: keyPrefix + accountScope)
		defaults.removeObject(forKey: mentionsKeyPrefix + accountScope)
	}
}

@MainActor
final class MomentDeletionSyncCenter {
	static let shared = MomentDeletionSyncCenter()

	private struct Entry {
		weak var owner: AnyObject?
		let handler: @MainActor (String) -> Void
	}

	private var observers: [ObjectIdentifier: Entry] = [:]

	func addObserver<Owner: AnyObject>(
		_ owner: Owner,
		handler: @escaping @MainActor (Owner, String) -> Void
	) {
		pruneDeadObservers()
		let key = ObjectIdentifier(owner)
		observers[key] = Entry(owner: owner) { [weak owner] dynamicId in
			guard let owner else { return }
			handler(owner, dynamicId)
		}
	}

	func removeObserver(_ owner: AnyObject) {
		observers.removeValue(forKey: ObjectIdentifier(owner))
	}

	func publishDeleted(dynamicId: String) {
		pruneDeadObservers()
		let activeHandlers = observers.values.map(\.handler)
		for handler in activeHandlers {
			handler(dynamicId)
		}
	}

	private func pruneDeadObservers() {
		observers = observers.filter { $0.value.owner != nil }
	}
}

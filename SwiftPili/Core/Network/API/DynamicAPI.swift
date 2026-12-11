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
        pictures: [ComposedPicture] = []
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let contents: [[String: Any]] = trimmed.isEmpty
            ? []
            : [[
                "raw_text": trimmed,
                "type": 1,
                "biz_id": "",
            ]]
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

    static func createMoment(
        text: String,
        pictures: [ComposedPicture] = []
    ) async throws(BiliError) -> CreateDynamicResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/dynamic/feed/create/dyn",
                method: .post,
                params: [
                    "dyn_req": buildCreateMomentDynReq(text: text, pictures: pictures),
                    "csrf": csrf,
                ]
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

    static func accountScope() -> String {
        AuthManager.shared.dedeUserID ?? "guest"
    }

    static func load(
        accountScope: String = accountScope(),
        defaults: UserDefaults = .standard
    ) -> String {
        defaults.string(forKey: keyPrefix + accountScope) ?? ""
    }

    static func save(
        _ text: String,
        accountScope: String = accountScope(),
        defaults: UserDefaults = .standard
    ) {
        let key = keyPrefix + accountScope
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(text, forKey: key)
        }
    }

    static func clear(
        accountScope: String = accountScope(),
        defaults: UserDefaults = .standard
    ) {
        defaults.removeObject(forKey: keyPrefix + accountScope)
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

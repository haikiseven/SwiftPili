import Foundation

enum UserAPI {
    static func getUserInfo(mid: Int) async throws(BiliError) -> UserInfo {
        do {
            return try await BiliAPIClient.shared.request(
                BiliEndpoint(path: "/x/space/wbi/acc/info", params: ["mid": String(mid)]),
                type: UserInfo.self
            )
        } catch where error.isRiskControlRejection {
            PlayerLog.log(
                "[UserAPI] acc/info risk-controlled (\(error)) — falling back to card for mid \(mid)"
            )
            return try await getUserCard(mid: mid)
        }
    }

    private static func getUserCard(mid: Int) async throws(BiliError) -> UserInfo {
        let result = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/web-interface/card",
                params: ["mid": String(mid), "photo": "true"],
                signType: .none
            ),
            type: UserCardResult.self
        )
        return UserInfo(card: result)
    }

    static func getHistory(
        cursor: HistoryResult.HistoryCursor = .initial,
        ps: Int = 20,
        kind: HistoryItemKind = .all
    ) async throws(BiliError) -> HistoryResult {
        let feed: String = switch kind {
        case .all, .bangumi: "all"
        case .video, .live, .article: kind.rawValue
        }
        var params = [
            "max": String(cursor.max), "view_at": String(cursor.viewAt), "ps": String(ps), "type": feed,
        ]
        if let business = cursor.business, !business.isEmpty {
            params["business"] = business
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/web-interface/history/cursor",
                params: params,
                signType: .none
            ),
            type: HistoryResult.self
        )
    }

    static func getHistoryPaused() async throws(BiliError) -> Bool {
        let data = try await BiliAPIClient.shared.requestRaw(
            BiliEndpoint(path: "/x/v2/history/shadow", signType: .none)
        )
        struct ShadowResponse: Decodable {
            let code: Int
            let message: String?
            let data: Bool?
        }
        let decoded: ShadowResponse
        do {
            decoded = try JSONDecoder().decode(ShadowResponse.self, from: data)
        } catch {
            throw .decodingFailed(error)
        }
        guard decoded.code == 0 else {
            throw .apiError(code: decoded.code, message: decoded.message ?? "failed")
        }
        return decoded.data ?? false
    }

    static func setHistoryPaused(_ paused: Bool) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/shadow/set",
                method: .post,
                params: [
                    "switch": paused ? "true" : "false",
                    "csrf": csrf,
                ],
                signType: .none
            ),
            type: EmptyResult.self
        )
    }

    static func deleteHistoryItem(kid: Int, business: String = "archive") async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/delete",
                method: .post,
                params: ["kid": "\(business)_\(kid)", "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func clearHistory() async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/clear",
                method: .post,
                params: ["csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func getMyInfo() async throws(BiliError) -> UserInfo {
        try await BiliAPIClient.shared.request(BiliEndpoint(path: "/x/space/myinfo"), type: UserInfo.self)
    }

    static func followingQueryParams(
        mid: Int,
        pn: Int = 1,
        ps: Int = 20,
        orderType: String = ""
    ) -> [String: String] {
        var params: [String: String] = [
            "vmid": String(mid),
            "pn": String(pn),
            "ps": String(ps),
        ]
        let trimmedOrderType = orderType.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOrderType.isEmpty {
            params["order_type"] = trimmedOrderType
        }
        return params
    }

    static func searchFollowingsQueryParams(
        mid: Int,
        name: String,
        pn: Int = 1,
        ps: Int = 50
    ) -> [String: String] {
        [
            "vmid": String(mid),
            "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "pn": String(pn),
            "ps": String(ps),
        ]
    }

    static func getFollowing(
        mid: Int,
        pn: Int = 1,
        ps: Int = 20,
        orderType: String = ""
    ) async throws(BiliError) -> FollowingResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/followings",
                params: followingQueryParams(mid: mid, pn: pn, ps: ps, orderType: orderType)
            ),
            type: FollowingResult.self
        )
    }

    static func searchFollowings(
        mid: Int,
        name: String,
        pn: Int = 1,
        ps: Int = 50
    ) async throws(BiliError) -> FollowingResult {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return FollowingResult(list: [], total: 0)
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/followings/search",
                params: searchFollowingsQueryParams(mid: mid, name: trimmedName, pn: pn, ps: ps)
            ),
            type: FollowingResult.self
        )
    }

    static func getFollowers(mid: Int, pn: Int = 1, ps: Int = 20) async throws(BiliError) -> FollowingResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/fans",
                params: ["vmid": String(mid), "pn": String(pn), "ps": String(ps), "order": "desc"]
            ),
            type: FollowingResult.self
        )
    }

    static func getWatchLater(ps: Int = 20) async throws(BiliError) -> WatchLaterResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/v2/history/toview/web", params: ["ps": String(ps)]),
            type: WatchLaterResult.self
        )
    }

    // MARK: - Profile editing

    static func updateUsername(_ name: String) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/member/web/update",
                method: .post,
                params: ["uname": name, "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func updateSignature(_ sign: String) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/member/web/sign/update",
                method: .post,
                params: ["user_sign": sign, "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    // MARK: - Following groups (relation tags, 关注分组)

    static func getRelationTags() async throws(BiliError) -> [RelationTag] {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/relation/tags"),
            type: [RelationTag].self
        )
    }

    static func getRelationTagMembers(tagid: Int, pn: Int = 1, ps: Int = 20) async throws(BiliError) -> [FollowingResult.FollowingItem] {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/tag",
                params: ["tagid": String(tagid), "pn": String(pn), "ps": String(ps)]
            ),
            type: [FollowingResult.FollowingItem].self
        )
    }

    static func getUserRelationTags(fid: Int) async throws(BiliError) -> [String: String] {
        struct Status: Decodable { let code: Int }
        let endpoint = BiliEndpoint(path: "/x/relation/tag/user", params: ["fid": String(fid)])
        let raw = try await BiliAPIClient.shared.requestRaw(endpoint)
        do {
            let code = try JSONDecoder().decode(Status.self, from: raw).code
            let response = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
            guard code == 0 else {
                let message = (response?["message"] as? String) ?? (response?["msg"] as? String) ?? ""
                throw BiliError.apiError(code: code, message: message)
            }
            guard let members = response?["data"] as? [String: String],
                  members.keys.allSatisfy({ Int($0) != nil }) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [], debugDescription: "Missing or invalid following group membership"
                ))
            }
            return members
        } catch let error as BiliError {
            throw error
        } catch { throw .decodingFailed(error) }
    }

    static func createRelationTag(name: String) async throws(BiliError) -> RelationTagCreated {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/tag/create",
                method: .post,
                params: ["tag": name, "csrf": csrf]
            ),
            type: RelationTagCreated.self
        )
    }

    @discardableResult
    static func renameRelationTag(tagID: Int, name: String) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tagID > 0, !trimmedName.isEmpty else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/tag/update",
                method: .post,
                params: [
                    "tagid": String(tagID),
                    "name": trimmedName,
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    @discardableResult
    static func deleteRelationTag(tagID: Int) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        guard tagID > 0 else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/tag/del",
                method: .post,
                params: [
                    "tagid": String(tagID),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func setRelationTags(mids: [Int], tagids: [Int]) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/tags/addUsers",
                method: .post,
                params: [
                    "fids": mids.map(String.init).joined(separator: ","),
                    "tagids": (tagids.isEmpty ? [0] : tagids).map(String.init).joined(separator: ","),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func getUserCoinVideos(mid: Int) async throws(BiliError) -> [SpaceArchive] {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/space/coin/video",
                params: ["vmid": String(mid)]
            ),
            type: [SpaceArchive].self
        )
    }

    static func getUserLikeVideos(mid: Int) async throws(BiliError) -> SpaceLikeResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/space/like/video",
                params: ["vmid": String(mid)]
            ),
            type: SpaceLikeResult.self
        )
    }

    static func getUserArticles(mid: Int, pn: Int = 1, ps: Int = 20) async throws(BiliError) -> UserArticlesResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/space/wbi/article",
                params: [
                    "mid": String(mid),
                    "pn": String(pn),
                    "ps": String(ps),
                    "sort": "publish_time",
                ]
            ),
            type: UserArticlesResult.self
        )
    }

    static func addToWatchLater(aid: Int) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/toview/add",
                method: .post,
                params: ["aid": String(aid), "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func removeFromWatchLater(aid: Int) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/toview/del",
                method: .post,
                params: ["aid": String(aid), "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func removeWatchedFromWatchLater() async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/toview/del",
                method: .post,
                params: ["viewed": "true", "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func clearWatchLater() async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v2/history/toview/clear",
                method: .post,
                params: ["csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func getFavorites(
        mid: Int
    ) async throws(BiliError) -> FavoriteFolderResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/created/list-all",
                params: ["up_mid": String(mid), "type": "2"]
            ),
            type: FavoriteFolderResult.self
        )
    }

    static func getCollectedFavoriteFolders(
        upMid: Int,
        pn: Int = 1,
        ps: Int = 20
    ) async throws(BiliError) -> FavoriteFolderResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/collected/list",
                params: [
                    "up_mid": String(upMid),
                    "pn": String(pn),
                    "ps": String(ps),
                    "platform": "web",
                ]
            ),
            type: FavoriteFolderResult.self
        )
    }

    struct CollectedSeasonContentPayload: Decodable, Sendable {
        let info: SeasonInfo?
        let medias: [SeasonMedia]?
        let hasMore: Bool?

        struct SeasonInfo: Decodable, Sendable {
            let id: Int?
            let mid: Int?
            let attr: Int?
            let title: String?
            let mediaCount: Int?
            let intro: String?
            let upper: FavoriteContentResult.FavoriteMedia.Upper?

            enum CodingKeys: String, CodingKey {
                case id, mid, attr, title, intro, upper
                case mediaCount = "media_count"
            }
        }

        struct SeasonMedia: Decodable, Sendable {
            let id: Int
            let type: Int?
            let attr: Int?
            let title: String
            let cover: String?
            let intro: String?
            let page: Int?
            let duration: Int?
            let dimension: VideoInfo.Dimension?
            let upper: FavoriteContentResult.FavoriteMedia.Upper?
            let cntInfo: FavoriteContentResult.FavoriteMedia.CntInfo?
            let bvid: String?

            enum CodingKeys: String, CodingKey {
                case id, type, attr, title, cover, intro, page, duration, dimension, upper, bvid
                case cntInfo = "cnt_info"
            }
        }

        enum CodingKeys: String, CodingKey {
            case info, medias
            case hasMore = "has_more"
        }

        func normalized(pn: Int, ps: Int) -> FavoriteContentResult {
            let normalizedInfo = info.map { raw in
                FavoriteContentResult.FolderInfo(
                    id: raw.id,
                    mid: raw.mid ?? raw.upper?.mid,
                    attr: raw.attr,
                    title: raw.title,
                    mediaCount: raw.mediaCount,
                    intro: raw.intro
                )
            }
            let normalizedMedias = medias?.map { raw in
                FavoriteContentResult.FavoriteMedia(
                    id: raw.id,
                    type: raw.type ?? 2,
                    attr: raw.attr,
                    title: raw.title,
                    cover: raw.cover,
                    intro: raw.intro,
                    page: raw.page,
                    duration: raw.duration,
                    dimension: raw.dimension,
                    upper: raw.upper,
                    cntInfo: raw.cntInfo,
                    bvid: raw.bvid
                )
            }
            let resolvedHasMore = UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: hasMore,
                mediaCountInPage: normalizedMedias?.count ?? 0,
                page: pn,
                pageSize: ps,
                totalMediaCount: normalizedInfo?.mediaCount
            )
            return FavoriteContentResult(
                info: normalizedInfo,
                medias: normalizedMedias,
                hasMore: resolvedHasMore
            )
        }
    }

    private struct FavoritePartitionsPayload: Decodable, Sendable {
        let items: [FavoritePartitionCount]

        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode([FavoritePartitionCount].self) {
                items = list
            } else {
                items = []
            }
        }
    }

    private struct FavoriteResourceIDsPayload: Decodable, Sendable {
        let items: [FavoriteResourceBrief]

        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode([FavoriteResourceBrief].self) {
                items = list
            } else {
                items = []
            }
        }
    }

    static let favoriteBatchChunkSize = 30
    static let favoriteBatchThrottle: Duration = .milliseconds(180)

    static func chunkFavoriteAIDs(
        _ aids: [Int],
        chunkSize: Int = favoriteBatchChunkSize
    ) -> [[Int]] {
        let normalizedSize = max(1, chunkSize)
        var seen = Set<Int>()
        var uniqueValid: [Int] = []
        uniqueValid.reserveCapacity(aids.count)
        for aid in aids where aid > 0 {
            if seen.insert(aid).inserted {
                uniqueValid.append(aid)
            }
        }
        guard !uniqueValid.isEmpty else { return [] }
        var chunks: [[Int]] = []
        chunks.reserveCapacity((uniqueValid.count + normalizedSize - 1) / normalizedSize)
        var index = 0
        while index < uniqueValid.count {
            let end = min(index + normalizedSize, uniqueValid.count)
            chunks.append(Array(uniqueValid[index ..< end]))
            index = end
        }
        return chunks
    }

    static func runChunkedFavoriteAIDs(
        _ aids: [Int],
        chunkSize: Int = favoriteBatchChunkSize,
        throttle: Duration = favoriteBatchThrottle,
        onChunkComplete: (@Sendable (Int, Int) async -> Void)? = nil,
        perform: @Sendable ([Int]) async throws(BiliError) -> Void
    ) async throws(BiliError) {
        let chunks = chunkFavoriteAIDs(aids, chunkSize: chunkSize)
        guard !chunks.isEmpty else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        let total = chunks.reduce(0) { $0 + $1.count }
        var completed = 0
        for (index, chunk) in chunks.enumerated() {
            if Task.isCancelled {
                throw .network(URLError(.cancelled))
            }
            try await perform(chunk)
            completed += chunk.count
            if let onChunkComplete {
                await onChunkComplete(completed, total)
            }
            if index + 1 < chunks.count, throttle > .zero {
                do {
                    try await Task.sleep(for: throttle)
                } catch {
                    throw .network(URLError(.cancelled))
                }
            }
        }
    }

    static func matchCreatedFavoriteFolder(
        in folders: [FavoriteFolderResult.FavoriteFolder],
        title: String,
        isPrivate: Bool
    ) -> FavoriteFolderResult.FavoriteFolder? {
        let trimmedTarget = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return nil }
        let matchingTitle = folders.filter {
            $0.id > 0 && $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedTarget
        }
        guard !matchingTitle.isEmpty else { return nil }
        let matchingPrivacy = matchingTitle.filter { $0.isPrivate == isPrivate }
        let pool = matchingPrivacy.isEmpty ? matchingTitle : matchingPrivacy
        return pool.max(by: { $0.id < $1.id })
    }

    static func resolveCollectedSeasonHasMore(
        explicitHasMore: Bool?,
        mediaCountInPage: Int,
        page: Int,
        pageSize: Int,
        totalMediaCount: Int?
    ) -> Bool {
        if let explicitHasMore { return explicitHasMore }
        return mediaCountInPage >= pageSize && page * pageSize < (totalMediaCount ?? Int.max)
    }

    static func formatFavoriteResources(aids: [Int]) -> String {
        aids.filter { $0 > 0 }.map { "\($0):2" }.joined(separator: ",")
    }

    static func getFavoriteContent(
        mediaId: Int,
        pn: Int = 1,
        ps: Int = 20,
        keyword: String? = nil,
        order: String = "mtime",
        tid: Int = 0,
        searchAllFolders: Bool = false
    ) async throws(BiliError) -> FavoriteContentResult {
        var params = [
            "media_id": String(mediaId),
            "pn": String(pn),
            "ps": String(ps),
            "order": order,
            "platform": "web",
        ]
        if tid > 0 {
            params["tid"] = String(tid)
        }
        if let keyword, !keyword.isEmpty {
            params["keyword"] = keyword
            params["type"] = searchAllFolders ? "1" : "0"
        } else if searchAllFolders {
            params["type"] = "1"
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/v3/fav/resource/list", params: params),
            type: FavoriteContentResult.self
        )
    }

    static func getCollectedSeasonContent(
        seasonId: Int,
        pn: Int = 1,
        ps: Int = 20
    ) async throws(BiliError) -> FavoriteContentResult {
        let payload = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/space/fav/season/list",
                params: [
                    "season_id": String(seasonId),
                    "pn": String(pn),
                    "ps": String(ps),
                ]
            ),
            type: CollectedSeasonContentPayload.self
        )
        return payload.normalized(pn: pn, ps: ps)
    }

    static func getFavoritePartitions(
        mediaId: Int,
        upMid: Int? = nil
    ) async throws(BiliError) -> [FavoritePartitionCount] {
        var params = ["media_id": String(mediaId)]
        if let upMid, upMid > 0 {
            params["up_mid"] = String(upMid)
        }
        let payload = try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/v3/fav/resource/partition", params: params),
            type: FavoritePartitionsPayload.self
        )
        return payload.items.filter { $0.count > 0 }
    }

    static func getFavoriteResourceIDs(
        mediaId: Int
    ) async throws(BiliError) -> [FavoriteResourceBrief] {
        guard mediaId > 0 else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        let payload = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/resource/ids",
                params: [
                    "media_id": String(mediaId),
                    "platform": "web",
                ]
            ),
            type: FavoriteResourceIDsPayload.self
        )
        return payload.items
    }

    static func createFavoriteFolder(
        title: String,
        intro: String = "",
        isPrivate: Bool
    ) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        var params = [
            "title": title,
            "privacy": isPrivate ? "1" : "0",
            "csrf": csrf,
        ]
        let trimmedIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIntro.isEmpty {
            params["intro"] = trimmedIntro
        }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/add",
                method: .post,
                params: params
            ),
            type: EmptyResult.self
        )
    }

    static func createFavoriteFolderReturningFolder(
        title: String,
        intro: String = "",
        isPrivate: Bool
    ) async throws(BiliError) -> FavoriteFolderResult.FavoriteFolder {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        var params = [
            "title": trimmedTitle,
            "privacy": isPrivate ? "1" : "0",
            "csrf": csrf,
        ]
        if !trimmedIntro.isEmpty {
            params["intro"] = trimmedIntro
        }
        let created = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/add",
                method: .post,
                params: params
            ),
            type: FavoriteFolderCreateResponse.self
        )
        if let folder = created.resolvedFolder(
            fallbackTitle: trimmedTitle,
            fallbackIntro: trimmedIntro,
            fallbackIsPrivate: isPrivate
        ) {
            return folder
        }
        guard let mid = AuthManager.shared.dedeUserID.flatMap(Int.init), mid > 0 else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        let refreshed = try await getFavorites(mid: mid)
        if let matched = matchCreatedFavoriteFolder(
            in: refreshed.list ?? [],
            title: trimmedTitle,
            isPrivate: isPrivate
        ) {
            return matched
        }
        throw .apiError(code: -1, message: String(localized: "Operation Failed"))
    }

    static func editFavoriteFolder(
        mediaId: Int,
        title: String,
        intro: String,
        isPrivate: Bool
    ) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/edit",
                method: .post,
                params: [
                    "media_id": String(mediaId),
                    "title": title,
                    "intro": intro,
                    "privacy": isPrivate ? "1" : "0",
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func deleteFavoriteFolder(mediaId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/del",
                method: .post,
                params: ["media_ids": String(mediaId), "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func uncollectFavoriteFolder(mediaId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/unfav",
                method: .post,
                params: ["media_id": String(mediaId), "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func uncollectFavoriteSeason(seasonId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/season/unfav",
                method: .post,
                params: [
                    "season_id": String(seasonId),
                    "platform": "web",
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func sortFavoriteFolders(orderedIds: [Int]) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/folder/sort",
                method: .post,
                params: [
                    "sort": orderedIds.map(String.init).joined(separator: ","),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func removeFavoriteResource(aid: Int, mediaId: Int) async throws(BiliError) {
        try await batchRemoveFavoriteResources(aids: [aid], mediaId: mediaId)
    }

    static func batchRemoveFavoriteResources(aids: [Int], mediaId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        let resources = formatFavoriteResources(aids: aids)
        guard !resources.isEmpty, mediaId > 0 else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/resource/batch-del",
                method: .post,
                params: [
                    "resources": resources,
                    "media_id": String(mediaId),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func batchRemoveFavoriteResourcesChunked(
        aids: [Int],
        mediaId: Int,
        chunkSize: Int = favoriteBatchChunkSize,
        throttle: Duration = favoriteBatchThrottle,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async throws(BiliError) {
        try await runChunkedFavoriteAIDs(
            aids,
            chunkSize: chunkSize,
            throttle: throttle,
            onChunkComplete: onProgress
        ) { (chunk: [Int]) async throws(BiliError) in
            try await batchRemoveFavoriteResources(aids: chunk, mediaId: mediaId)
        }
    }

    enum FavoriteTransfer: String, Sendable {
        case copy, move
    }

    static func transferFavoriteResource(
        aid: Int,
        sourceMediaId: Int,
        targetMediaId: Int,
        sourceOwnerMid: Int,
        operation: FavoriteTransfer
    ) async throws(BiliError) {
        try await batchTransferFavoriteResources(
            aids: [aid],
            sourceMediaId: sourceMediaId,
            targetMediaId: targetMediaId,
            sourceOwnerMid: sourceOwnerMid,
            operation: operation
        )
    }

    static func batchTransferFavoriteResources(
        aids: [Int],
        sourceMediaId: Int,
        targetMediaId: Int,
        sourceOwnerMid: Int,
        operation: FavoriteTransfer
    ) async throws(BiliError) {
        guard let account = AuthManager.shared.dedeUserID.flatMap(Int.init), account > 0,
              let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        let resources = formatFavoriteResources(aids: aids)
        guard !resources.isEmpty, sourceMediaId > 0, targetMediaId > 0, sourceOwnerMid > 0,
              sourceMediaId != targetMediaId else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        var params = [
            "resources": resources,
            "src_media_id": String(sourceMediaId),
            "tar_media_id": String(targetMediaId),
            "platform": "web",
            "csrf": csrf,
        ]
        if operation == .copy { params["mid"] = String(sourceOwnerMid) }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/v3/fav/resource/\(operation.rawValue)", method: .post, params: params),
            type: EmptyResult.self
        )
    }

    static func batchTransferFavoriteResourcesChunked(
        aids: [Int],
        sourceMediaId: Int,
        targetMediaId: Int,
        sourceOwnerMid: Int,
        operation: FavoriteTransfer,
        chunkSize: Int = favoriteBatchChunkSize,
        throttle: Duration = favoriteBatchThrottle,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async throws(BiliError) {
        try await runChunkedFavoriteAIDs(
            aids,
            chunkSize: chunkSize,
            throttle: throttle,
            onChunkComplete: onProgress
        ) { (chunk: [Int]) async throws(BiliError) in
            try await batchTransferFavoriteResources(
                aids: chunk,
                sourceMediaId: sourceMediaId,
                targetMediaId: targetMediaId,
                sourceOwnerMid: sourceOwnerMid,
                operation: operation
            )
        }
    }

    static func cleanInvalidFavoriteResources(mediaId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        guard mediaId > 0 else {
            throw .apiError(code: -1, message: String(localized: "Operation Failed"))
        }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/v3/fav/resource/clean",
                method: .post,
                params: [
                    "media_id": String(mediaId),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func getStat() async throws(BiliError) -> UserStatResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(path: "/x/web-interface/nav/stat"),
            type: UserStatResult.self
        )
    }

    private static func modifyRelation(mid: Int, act: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/modify",
                method: .post,
                params: [
                    "fid": String(mid),
                    "act": String(act),
                    "csrf": csrf,
                ],

            ),
            type: EmptyResult.self
        )
    }

    static func follow(mid: Int) async throws(BiliError) {
        try await modifyRelation(mid: mid, act: 1)
    }

    static func unfollow(mid: Int) async throws(BiliError) {
        try await modifyRelation(mid: mid, act: 2)
    }

    static let blockedUsersPageSize = 50

    static func getBlacklist(
        pn: Int = 1, ps: Int = UserAPI.blockedUsersPageSize
    ) async throws(BiliError) -> BlacklistResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation/blacks",
                params: ["pn": String(pn), "ps": String(ps)]
            ),
            type: BlacklistResult.self
        )
    }

    static func getRelation(
        mid: Int, authentication: RelationMutationAuthentication? = nil
    ) async throws(BiliError) -> RelationResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/relation", params: ["fid": String(mid)], headers: authentication?.headers ?? [:]
            ),
            type: RelationResult.self,
            cookiePolicy: authentication == nil ? .shared : .isolated
        )
    }
}

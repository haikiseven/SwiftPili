import Foundation

enum PGCAPI {
    static func getSeason(seasonId: Int, episodeId: Int? = nil) async throws(BiliError) -> PGCSeasonInfo {
        let params = episodeId.map { ["ep_id": String($0)] } ?? ["season_id": String(seasonId)]
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/view/web/season", params: params, signType: .none
            ),
            type: PGCSeasonInfo.self
        )
    }

    static func getClipInfo(epId: Int, cid: Int) async -> [(label: String, start: Double, end: Double)] {
        do {
            let data = try await BiliAPIClient.shared.requestRaw(
                BiliEndpoint(
                    path: "/pgc/player/web/v2/playurl",
                    params: [
                        "ep_id": String(epId), "cid": String(cid),
                        "qn": "64", "fnval": "16", "fnver": "0",
                    ]
                )
            )
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = json["result"] as? [String: Any],
                  let business = (result["play_view_business_info"] ?? result["playViewBusinessInfo"]) as? [String: Any],
                  let clips = (business["clip_info"] ?? business["clipInfo"]) as? [[String: Any]],
                  !clips.isEmpty
            else {
                PlayerLog.log("[PGCAPI] v2 playurl: no clip_info for ep\(epId)")
                return []
            }
            let segments = clips.compactMap { clip -> (label: String, start: Double, end: Double)? in
                let type = ((clip["clip_type"] ?? clip["clipType"]) as? String) ?? ""
                guard let start = (clip["start"] as? NSNumber)?.doubleValue,
                      let end = (clip["end"] as? NSNumber)?.doubleValue,
                      end > start else { return nil }
                return (label: type.contains("ED") ? "ED" : "OP", start: start, end: end)
            }
            PlayerLog.log("[PGCAPI] v2 playurl clip_info for ep\(epId): \(segments.map { "\($0.label) \(Int($0.start))-\(Int($0.end))" }.joined(separator: ", "))")
            return segments
        } catch {
            PlayerLog.log("[PGCAPI] ⚠️ v2 playurl clip_info probe failed for ep\(epId): \(error)")
            return []
        }
    }

    static func getPlayURL(
        epId: Int,
        cid: Int,
        quality: Int,
        fnval: Int
    ) async throws(BiliError) -> PlayURLResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/player/web/playurl",
                params: [
                    "ep_id": String(epId),
                    "cid": String(cid),
                    "qn": String(quality),
                    "fnval": String(fnval),
                    "fourk": "1",
                ]
            ),
            type: PlayURLResult.self
        )
    }

    static func getFollowedBangumi(
        mid: Int,
        type: Int = 1,
        followStatus: Int = 0,
        pn: Int = 1,
        ps: Int = 30
    ) async throws(BiliError) -> BangumiFollowResult {
        var params: [String: String] = [
            "type": String(type),
            "vmid": String(mid),
            "pn": String(pn),
            "ps": String(ps),
        ]
        if followStatus > 0 {
            params["follow_status"] = String(followStatus)
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/space/bangumi/follow/list",
                params: params
            ),
            type: BangumiFollowResult.self
        )
    }

    static func getUserStatus(seasonId: Int) async throws(BiliError) -> PGCSeasonInfo.UserStatus {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/view/web/season/user/status",
                params: ["season_id": String(seasonId)]
            ),
            type: PGCSeasonInfo.UserStatus.self
        )
    }

    static func followSeason(seasonId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/web/follow/add",
                method: .post,
                params: [
                    "season_id": String(seasonId),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func unfollowSeason(seasonId: Int) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/web/follow/del",
                method: .post,
                params: [
                    "season_id": String(seasonId),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }

    static func updateFollowStatus(
        seasonId: Int,
        status: BangumiFollowStatus
    ) async throws(BiliError) {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        _ = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/web/follow/status/update",
                method: .post,
                params: [
                    "season_id": String(seasonId),
                    "status": String(status.rawValue),
                    "csrf": csrf,
                ]
            ),
            type: EmptyResult.self
        )
    }
}

enum BangumiFollowStatus: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case wantToWatch = 1
    case watching = 2
    case watched = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .wantToWatch: String(localized: "Want to Watch")
        case .watching: String(localized: "Watching")
        case .watched: String(localized: "Watched")
        }
    }

    var systemImage: String {
        switch self {
        case .wantToWatch: "bookmark.fill"
        case .watching: "play.circle.fill"
        case .watched: "checkmark.circle.fill"
        }
    }
}

enum BangumiFollowCategory: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case anime = 1
    case drama = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .anime: String(localized: "Anime")
        case .drama: String(localized: "Drama & Film")
        }
    }

    static func category(forSeasonType seasonType: Int?) -> BangumiFollowCategory {
        // Bilibili season_type: 1 = anime, 4 = guochuang -> anime(1); 2/3/5/7 = movies/docs/drama/variety -> drama(2)
        switch seasonType {
        case 1, 4, nil:
            return .anime
        default:
            return .drama
        }
    }
}

struct BangumiFollowSyncEvent: Equatable, Sendable {
    let seasonId: Int
    let isFollowed: Bool
    let status: BangumiFollowStatus?
    let category: BangumiFollowCategory
    let summary: BangumiFollowResult.FollowedBangumi?
}

@MainActor
final class BangumiFollowSyncCenter {
    static let shared = BangumiFollowSyncCenter()

    private struct Entry {
        weak var owner: AnyObject?
        let handler: @MainActor (BangumiFollowSyncEvent) -> Void
    }

    private var observers: [ObjectIdentifier: Entry] = [:]

    func addObserver<Owner: AnyObject>(
        _ owner: Owner,
        handler: @escaping @MainActor (Owner, BangumiFollowSyncEvent) -> Void
    ) {
        pruneDeadObservers()
        let key = ObjectIdentifier(owner)
        observers[key] = Entry(owner: owner) { [weak owner] event in
            guard let owner else { return }
            handler(owner, event)
        }
    }

    func removeObserver(_ owner: AnyObject) {
        observers.removeValue(forKey: ObjectIdentifier(owner))
    }

    func publish(_ event: BangumiFollowSyncEvent) {
        pruneDeadObservers()
        let activeHandlers = observers.values.map(\.handler)
        for handler in activeHandlers {
            handler(event)
        }
    }

    private func pruneDeadObservers() {
        observers = observers.filter { $0.value.owner != nil }
    }
}

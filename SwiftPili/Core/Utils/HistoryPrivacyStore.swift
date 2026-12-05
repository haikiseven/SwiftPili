import Foundation
import Observation

enum HistoryItemKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all = ""
    case video = "archive"
    case bangumi = "pgc"
    case live = "live"
    case article = "article"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: String(localized: "All")
        case .video: String(localized: "Videos")
        case .bangumi: String(localized: "Anime")
        case .live: String(localized: "Live")
        case .article: String(localized: "Articles")
        }
    }

    static func from(business: String) -> HistoryItemKind {
        switch business.lowercased() {
        case "pgc": return .bangumi
        case "live": return .live
        case "article", "article-list": return .article
        default: return .video
        }
    }
}

enum HistoryItemRouting {
    enum Destination: Equatable, Sendable {
        case video(VideoRouteTarget)
        case bangumi(seasonId: Int, episodeId: Int?)
        case liveRoom(Int)
        case article(Int)
    }

    static func coverSources(for item: HistoryResult.HistoryItem) -> VideoCoverSources {
        item.kind == .video ? VideoCoverSources(widescreen: item.coverURL) : .singleUnclassified(item.coverURL)
    }

    private static func articleID(for item: HistoryResult.HistoryItem) -> Int? {
        item.historyBusiness == "article-list" ? item.history?.cid : (item.history?.oid ?? item.kid)
    }

    private static func bangumiSeasonID(for item: HistoryResult.HistoryItem) -> Int? {
        if let uri = item.uri, let url = URL(string: uri),
           case .bangumiDetail(let seasonID, _) = BiliURLParser.parse(url), seasonID > 0 {
            return seasonID
        }
        // PGC rows store the season in kid and the episode's archive in history.oid.
        return item.kid > 0 ? item.kid : nil
    }

    static func destination(for item: HistoryResult.HistoryItem) -> Destination? {
        switch item.kind {
        case .bangumi:
            guard let seasonId = bangumiSeasonID(for: item) else { return nil }
            let episodeId = item.history?.epid.flatMap { $0 > 0 ? $0 : nil }
            return .bangumi(seasonId: seasonId, episodeId: episodeId)

        case .live:
            let roomId = item.history?.oid ?? item.kid
            guard roomId > 0 else { return nil }
            return .liveRoom(roomId)

        case .article:
            guard let cvid = articleID(for: item), cvid > 0 else { return nil }
            return .article(cvid)

        case .all, .video:
            guard let target = VideoRouteTarget.make(
                bvid: item.bvid,
                aid: item.history?.oid ?? item.kid,
                title: item.title,
                coverURL: item.coverURL,
                ownerName: item.authorName,
                durationSeconds: item.duration
            ) else { return nil }
            return .video(target)
        }
    }

    @MainActor
    static func open(
        _ item: HistoryResult.HistoryItem,
        in coordinator: AppCoordinator,
        account: BlocklistManager.AccountSource?,
        zoom: RouteZoomSource = .none
    ) {
        guard let account, account == BlocklistManager.AccountSource.capture(),
              let destination = destination(for: item) else { return }
        switch destination {
        case .video(let target):
            coordinator.navigateToVideo(zoom.id.map(target.opening(from:)) ?? target)
        case .bangumi(let seasonId, let episodeId):
            if let episodeId {
                let episode = BangumiHistoryEpisode(
                    id: episodeId, aid: item.history?.oid, cid: item.history?.cid,
                    progress: item.progress, duration: item.duration, account: account
                )
                coordinator.navigate(to: .bangumiHistory(seasonId, episode: episode, zoom: zoom))
            } else {
                _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                coordinator.navigate(to: .bangumiDetail(seasonId, zoom: zoom))
            }
        case .liveRoom(let roomId):
            coordinator.navigate(to: .liveRoom(roomId, zoom: zoom))
        case .article(let cvid):
            coordinator.navigate(to: .articleReader(cvid))
        }
    }

    static func shareURL(for item: HistoryResult.HistoryItem) -> URL? {
        switch item.kind {
        case .bangumi:
            if let epid = item.history?.epid, epid > 0 {
                return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epid)")
            }
            guard let sid = bangumiSeasonID(for: item) else { return nil }
            return URL(string: "https://www.bilibili.com/bangumi/play/ss\(sid)")
        case .live:
            let roomId = item.history?.oid ?? item.kid
            return roomId > 0 ? URL(string: "https://live.bilibili.com/\(roomId)") : nil
        case .article:
            guard let cvid = articleID(for: item), cvid > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/read/cv\(cvid)")
        case .all, .video:
            if let bvid = item.bvid {
                return URL(string: "https://www.bilibili.com/video/\(bvid)")
            }
            let aid = item.history?.oid ?? item.kid
            return aid > 0 ? URL(string: "https://www.bilibili.com/video/av\(aid)") : nil
        }
    }
}

@MainActor
@Observable
final class HistoryPrivacyStore {
    nonisolated static let defaultsKey = "history_recording_paused"
    static let shared = HistoryPrivacyStore()

    private(set) var isPaused: Bool
    private(set) var isUpdating = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isPaused = defaults.bool(forKey: Self.defaultsKey)
    }

    nonisolated static var isRecordingPausedLocally: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    func applyLocalState(_ paused: Bool) {
        isPaused = paused
        defaults.set(paused, forKey: Self.defaultsKey)
    }

    func syncFromCloud() async {
        guard AuthManager.shared.isLoggedIn else { return }
        do {
            let cloudPaused = try await UserAPI.getHistoryPaused()
            applyLocalState(cloudPaused)
        } catch {
            PlayerLog.log("[HistoryPrivacy] cloud sync failed: \(error)")
        }
    }

    @discardableResult
    func setPaused(_ paused: Bool) async -> Bool {
        guard !isUpdating else { return false }
        let previous = isPaused
        applyLocalState(paused)

        guard AuthManager.shared.isLoggedIn else {
            return true
        }

        isUpdating = true
        defer { isUpdating = false }
        do {
            try await UserAPI.setHistoryPaused(paused)
            return true
        } catch {
            applyLocalState(previous)
            PlayerLog.log("[HistoryPrivacy] setPaused(\(paused)) failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
            return false
        }
    }
}

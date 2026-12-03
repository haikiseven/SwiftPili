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

    static func destination(for item: HistoryResult.HistoryItem) -> Destination? {
        switch item.kind {
        case .bangumi:
            let seasonId = item.history?.oid ?? item.kid
            guard seasonId > 0 else { return nil }
            let episodeId = item.history?.epid.flatMap { $0 > 0 ? $0 : nil }
            return .bangumi(seasonId: seasonId, episodeId: episodeId)

        case .live:
            let roomId = item.history?.oid ?? item.kid
            guard roomId > 0 else { return nil }
            return .liveRoom(roomId)

        case .article:
            let cvid = item.history?.oid ?? item.kid
            guard cvid > 0 else { return nil }
            return .article(cvid)

        case .all, .video:
            guard let target = VideoRouteTarget.make(
                bvid: item.bvid,
                aid: item.history?.oid ?? item.kid,
                title: item.title,
                coverURL: item.cover,
                ownerName: item.authorName,
                durationSeconds: item.duration
            ) else { return nil }
            return .video(target)
        }
    }

    static func shareURL(for item: HistoryResult.HistoryItem) -> URL? {
        switch item.kind {
        case .bangumi:
            if let epid = item.history?.epid, epid > 0 {
                return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epid)")
            }
            let sid = item.history?.oid ?? item.kid
            return sid > 0 ? URL(string: "https://www.bilibili.com/bangumi/play/ss\(sid)") : nil
        case .live:
            let roomId = item.history?.oid ?? item.kid
            return roomId > 0 ? URL(string: "https://live.bilibili.com/\(roomId)") : nil
        case .article:
            let cvid = item.history?.oid ?? item.kid
            return cvid > 0 ? URL(string: "https://www.bilibili.com/read/cv\(cvid)") : nil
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

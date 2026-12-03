import CoreSpotlight
import Foundation
import SwiftUI

enum HandoffTarget: Equatable, Hashable, Sendable {
    case video(bvid: String?, aid: Int?, title: String)
    case bangumi(seasonId: Int, epId: Int?, title: String)
    case live(roomID: Int, title: String)
    case article(cvid: Int, title: String)
    case userSpace(mid: Int, name: String)

    var isValid: Bool {
        route != nil
    }

    var activityTitle: String {
        switch self {
        case .video(_, _, let title):
            Self.trimmedNonEmpty(title) ?? String(localized: "Video")
        case .bangumi(_, _, let title):
            Self.trimmedNonEmpty(title) ?? String(localized: "Anime")
        case .live(_, let title):
            Self.trimmedNonEmpty(title) ?? String(localized: "Live")
        case .article(_, let title):
            Self.trimmedNonEmpty(title) ?? String(localized: "Article")
        case .userSpace(_, let name):
            Self.trimmedNonEmpty(name) ?? String(localized: "User Space")
        }
    }

    var webpageURL: URL? {
        switch self {
        case .video(let bvid, let aid, _):
            if let cleaned = Self.normalizedBVID(bvid) {
                return URL(string: "https://www.bilibili.com/video/\(cleaned)")
            }
            if let aid, aid > 0 {
                return URL(string: "https://www.bilibili.com/video/av\(aid)")
            }
            return nil

        case .bangumi(let seasonId, let epId, _):
            if let epId, epId > 0 {
                return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epId)")
            }
            guard seasonId > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/bangumi/play/ss\(seasonId)")

        case .live(let roomID, _):
            guard roomID > 0 else { return nil }
            return URL(string: "https://live.bilibili.com/\(roomID)")

        case .article(let cvid, _):
            guard cvid > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/read/cv\(cvid)")

        case .userSpace(let mid, _):
            guard mid > 0 else { return nil }
            return URL(string: "https://space.bilibili.com/\(mid)")
        }
    }

    var userInfo: [String: String] {
        typealias Key = HandoffActivityManager.UserInfoKey
        var payload: [String: String] = [:]
        switch self {
        case .video(let bvid, let aid, let title):
            payload[Key.kind] = HandoffActivityManager.KindValue.video
            if let cleaned = Self.normalizedBVID(bvid) {
                payload[Key.bvid] = cleaned
            }
            if let aid, aid > 0 {
                payload[Key.aid] = String(aid)
            }
            if let cleanedTitle = Self.trimmedNonEmpty(title) {
                payload[Key.title] = cleanedTitle
            }

        case .bangumi(let seasonId, let epId, let title):
            payload[Key.kind] = HandoffActivityManager.KindValue.bangumi
            if seasonId > 0 {
                payload[Key.seasonId] = String(seasonId)
            }
            if let epId, epId > 0 {
                payload[Key.epId] = String(epId)
            }
            if let cleanedTitle = Self.trimmedNonEmpty(title) {
                payload[Key.title] = cleanedTitle
            }

        case .live(let roomID, let title):
            payload[Key.kind] = HandoffActivityManager.KindValue.live
            if roomID > 0 {
                payload[Key.roomId] = String(roomID)
            }
            if let cleanedTitle = Self.trimmedNonEmpty(title) {
                payload[Key.title] = cleanedTitle
            }

        case .article(let cvid, let title):
            payload[Key.kind] = HandoffActivityManager.KindValue.article
            if cvid > 0 {
                payload[Key.cvid] = String(cvid)
            }
            if let cleanedTitle = Self.trimmedNonEmpty(title) {
                payload[Key.title] = cleanedTitle
            }

        case .userSpace(let mid, let name):
            payload[Key.kind] = HandoffActivityManager.KindValue.userSpace
            if mid > 0 {
                payload[Key.mid] = String(mid)
            }
            if let cleanedName = Self.trimmedNonEmpty(name) {
                payload[Key.title] = cleanedName
            }
        }
        return payload
    }

    var route: Route? {
        switch self {
        case .video(let bvid, let aid, let title):
            guard let target = VideoRouteTarget.make(
                bvid: Self.normalizedBVID(bvid),
                aid: aid,
                title: Self.trimmedNonEmpty(title) ?? ""
            ) else { return nil }
            return .videoDetail(target)

        case .bangumi(let seasonId, _, _):
            guard seasonId > 0 else { return nil }
            return .bangumiDetail(seasonId)

        case .live(let roomID, _):
            guard roomID > 0 else { return nil }
            return .liveRoom(roomID)

        case .article(let cvid, _):
            guard cvid > 0 else { return nil }
            return .articleReader(cvid)

        case .userSpace(let mid, _):
            guard mid > 0 else { return nil }
            return .userSpace(mid)
        }
    }

    fileprivate static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    fileprivate static func normalizedBVID(_ raw: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(raw),
              trimmed.count > 2,
              trimmed.prefix(2).lowercased() == "bv" else { return nil }
        let body = trimmed.dropFirst(2)
        guard body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "BV" + body
    }
}

enum HandoffActivityManager {
    static let activityType = "com.swiftpili.browse"

    enum UserInfoKey {
        static let kind = "kind"
        static let bvid = "bvid"
        static let aid = "aid"
        static let seasonId = "seasonId"
        static let epId = "epId"
        static let roomId = "roomId"
        static let cvid = "cvid"
        static let mid = "mid"
        static let title = "title"
    }

    enum KindValue {
        static let video = "video"
        static let bangumi = "bangumi"
        static let live = "live"
        static let article = "article"
        static let userSpace = "userSpace"
    }

    nonisolated static func configure(_ activity: NSUserActivity, for target: HandoffTarget) {
        let payload = target.userInfo
        activity.title = target.activityTitle
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.webpageURL = target.webpageURL
        activity.userInfo = payload
        activity.requiredUserInfoKeys = Set(payload.keys)
    }

    nonisolated static func makeUserActivity(for target: HandoffTarget) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType)
        configure(activity, for: target)
        return activity
    }

    nonisolated static func parseUserInfo(_ userInfo: [AnyHashable: Any]) -> HandoffTarget? {
        guard let kind = stringValue(userInfo[UserInfoKey.kind])?.lowercased() else { return nil }
        let title = stringValue(userInfo[UserInfoKey.title]) ?? ""

        switch kind {
        case KindValue.video:
            let bvid = HandoffTarget.normalizedBVID(stringValue(userInfo[UserInfoKey.bvid]))
            let aid = positiveIntValue(userInfo[UserInfoKey.aid])
            guard bvid != nil || aid != nil else { return nil }
            return .video(bvid: bvid, aid: aid, title: title)

        case KindValue.bangumi:
            guard let seasonId = positiveIntValue(userInfo[UserInfoKey.seasonId]) else { return nil }
            let epId = positiveIntValue(userInfo[UserInfoKey.epId])
            return .bangumi(seasonId: seasonId, epId: epId, title: title)

        case KindValue.live:
            guard let roomID = positiveIntValue(userInfo[UserInfoKey.roomId]) else { return nil }
            return .live(roomID: roomID, title: title)

        case KindValue.article:
            guard let cvid = positiveIntValue(userInfo[UserInfoKey.cvid]) else { return nil }
            return .article(cvid: cvid, title: title)

        case KindValue.userSpace.lowercased():
            guard let mid = positiveIntValue(userInfo[UserInfoKey.mid]) else { return nil }
            return .userSpace(mid: mid, name: title)

        default:
            return nil
        }
    }

    nonisolated static func target(from activity: NSUserActivity) -> HandoffTarget? {
        guard activity.activityType == activityType,
              let userInfo = activity.userInfo else { return nil }
        return parseUserInfo(userInfo)
    }

    nonisolated static func route(from activity: NSUserActivity) -> Route? {
        guard activity.activityType == activityType
            || activity.activityType == NSUserActivityTypeBrowsingWeb else {
            return nil
        }
        if let parsed = target(from: activity), let route = parsed.route {
            return route
        }
        if let webpageURL = activity.webpageURL,
           let route = BiliURLParser.parse(webpageURL) {
            return route
        }
        return nil
    }

    @MainActor
    @discardableResult
    static func handleContinueUserActivity(
        _ activity: NSUserActivity,
        coordinator: AppCoordinator
    ) -> Bool {
        if activity.activityType == CSSearchableItemActionType {
            guard let route = SpotlightIndexManager.shared.route(forSpotlightActivity: activity) else {
                return false
            }
            coordinator.navigate(to: route)
            return true
        }

        if let handoffTarget = target(from: activity),
           case .bangumi(let seasonId, let epId, _) = handoffTarget {
            if let epId, epId > 0 {
                BangumiEpisodeJumpRequest.shared.request(seasonId: seasonId, episodeId: epId)
            } else {
                BangumiEpisodeJumpRequest.shared.clear()
            }
        }

        guard let route = route(from: activity) else { return false }
        coordinator.navigate(to: route)
        return true
    }

    // MARK: - Private Parsing Helpers

    private nonisolated static func stringValue(_ raw: Any?) -> String? {
        if let string = raw as? String {
            return HandoffTarget.trimmedNonEmpty(string)
        }
        if !(raw is Bool), let number = raw as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private nonisolated static func positiveIntValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int {
            return value > 0 ? value : nil
        }
        if !(raw is Bool), let number = raw as? NSNumber {
            let value = number.intValue
            return value > 0 ? value : nil
        }
        if let string = raw as? String,
           let trimmed = HandoffTarget.trimmedNonEmpty(string),
           trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
           let value = Int(trimmed),
           value > 0 {
            return value
        }
        return nil
    }
}

private struct BiliHandoffActivityModifier: ViewModifier {
    let target: HandoffTarget?

    private var activeTarget: HandoffTarget? {
        guard let target, target.isValid else { return nil }
        return target
    }

    func body(content: Content) -> some View {
        content.userActivity(HandoffActivityManager.activityType, element: activeTarget) { currentTarget, activity in
            HandoffActivityManager.configure(activity, for: currentTarget)
        }
    }
}

extension View {
    func biliHandoffActivity(_ target: HandoffTarget?) -> some View {
        modifier(BiliHandoffActivityModifier(target: target))
    }
}

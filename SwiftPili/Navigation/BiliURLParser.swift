import Foundation

enum BiliURLParser {
    static func parse(_ url: URL) -> Route? {
        switch url.scheme?.lowercased() {
        case "bilibili":
            return parseBiliScheme(url)
        case "swiftpili":
            return parseSwiftPiliScheme(url)
        default:
            break
        }
        if case .resolved(let target, _) = BiliLinkResolver.resolve(url: url) {
            return target.route
        }
        return nil
    }

    private static func parseSwiftPiliScheme(_ url: URL) -> Route? {
        let host = url.host()?.lowercased()
        let parts = url.path.split(separator: "/").map(String.init)
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        func queryValue(_ names: String...) -> String? {
            for name in names {
                if let value = queryItems.first(where: { $0.name.lowercased() == name })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        switch host {
        case "downloads", "download":
            return .downloads
        case "watchlater", "watch-later":
            return .watchLater
        case "favorites", "fav":
            return .favorites
        case "history":
            return .history
        case "mybangumi", "my-bangumi", "bangumi-follow":
            return .myBangumi
        case "search":
            return .search(.all, keyword: queryValue("q", "keyword", "word"))
        case "video":
            let raw = parts.first ?? queryValue("bvid", "aid", "id")
            guard let id = raw.flatMap(parseVideoID) else { return nil }
            return .videoDetail(id)
        case "bangumi", "pgc":
            let raw = parts.first ?? queryValue("season_id", "id")
            guard let raw else { return nil }
            if let sid = BiliLinkResolver.parsedPrefixedID(raw, prefix: "ss")
                ?? (Int(raw).flatMap { $0 > 0 ? $0 : nil }) {
                return .bangumiDetail(sid)
            }
            return nil
        case "live":
            let raw = parts.first ?? queryValue("room_id", "id")
            guard let raw, let roomID = Int(raw), roomID > 0 else { return nil }
            return .liveRoom(roomID)
        case "open":
            guard let raw = queryValue("url", "text") else { return nil }
            if case .resolved(let target, _) = BiliLinkResolver.resolve(text: raw) {
                return target.route
            }
            if let parsed = URL(string: raw), parsed.scheme?.lowercased() != "swiftpili" {
                return parse(parsed)
            }
            return nil
        default:
            return nil
        }
    }

    static func unwrappedSwiftPiliOpenURL(from url: URL) -> URL? {
        guard url.scheme?.lowercased() == "swiftpili",
              url.host()?.lowercased() == "open" else { return nil }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let raw = queryItems.first(where: {
            let key = $0.name.lowercased()
            return key == "url" || key == "text"
        })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if case .needsRedirect(let shortURL) = BiliLinkResolver.resolve(text: raw) {
            return shortURL
        }
        return URL(string: raw)
    }

    static func isSwiftPiliClipboardCommand(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "swiftpili" && url.host()?.lowercased() == "clipboard"
    }

    static func unwrappedBrowserURL(from url: URL) -> URL? {
        guard url.scheme?.lowercased() == "bilibili",
              url.host()?.lowercased() == "browser" else { return nil }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let raw = queryItems.first(where: { $0.name.lowercased() == "url" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else { return nil }
        let normalized = raw.hasPrefix("//") ? "https:" + raw : raw
        guard let inner = URL(string: normalized) ?? URL(string: normalized, encodingInvalidCharacters: true),
              BiliLinkHostPolicy.isSupportedScheme(inner.scheme) else { return nil }
        return inner
    }

    private static func parseBiliScheme(_ url: URL) -> Route? {
        let host = url.host()?.lowercased()
        let parts = url.path.split(separator: "/").map(String.init)
        let pathID = parts.first
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        func queryValue(_ names: String...) -> String? {
            for name in names {
                if let value = queryItems.first(where: { $0.name.lowercased() == name })?.value,
                   !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        switch host {
        case "video":
            let rawID = pathID ?? queryValue("bvid", "aid", "avid")
            guard let id = rawID.flatMap(parseVideoID) else { return nil }
            return .videoDetail(id)
        case "live":
            let rawID = pathID ?? queryValue("room_id", "roomid", "id")
            guard let id = rawID, let roomID = Int(id), roomID > 0 else { return nil }
            return .liveRoom(roomID)
        case "space", "author", "user":
            let rawID = pathID ?? queryValue("mid", "uid", "vmid")
            guard let id = rawID, let mid = Int(id), mid > 0 else { return nil }
            return .userSpace(mid)
        case "opus", "dt":
            let candidate = (parts.first?.lowercased() == "detail" ? parts.dropFirst().first : parts.first)
                ?? queryValue("id", "dyn_id")
            guard let id = candidate, BiliLinkResolver.isPositiveNumericID(id) else { return nil }
            return .momentDetail(id)
        case "following":
            let candidate: String? = if parts.count >= 2, parts[0].lowercased() == "detail" {
                parts[1]
            } else if parts.count == 1 {
                parts[0]
            } else {
                queryValue("id", "dyn_id")
            }
            guard let id = candidate, BiliLinkResolver.isPositiveNumericID(id) else { return nil }
            return .momentDetail(id)
        case "article", "read":
            let rawID = pathID ?? queryValue("id", "cvid")
            guard let raw = rawID else { return nil }
            if let cvid = BiliLinkResolver.parsedPrefixedID(raw, prefix: "cv") {
                return .articleReader(cvid)
            }
            if let cvid = Int(raw), cvid > 0 {
                return .articleReader(cvid)
            }
            return nil
        case "bangumi", "pgc":
            if let rawSeason = queryValue("season_id", "seasonid"),
               let sid = BiliLinkResolver.parsedPrefixedID(rawSeason, prefix: "ss")
                   ?? (Int(rawSeason).flatMap { $0 > 0 ? $0 : nil }) {
                return .bangumiDetail(sid)
            }
            if parts.count >= 2, parts[0].lowercased() == "season",
               let sid = Int(parts[1]), sid > 0 {
                return .bangumiDetail(sid)
            }
            if parts.count >= 2, parts[0].lowercased() == "play",
               let sid = BiliLinkResolver.parsedPrefixedID(parts[1], prefix: "ss") {
                return .bangumiDetail(sid)
            }
            if parts.count == 1,
               let sid = BiliLinkResolver.parsedPrefixedID(parts[0], prefix: "ss")
                   ?? (Int(parts[0]).flatMap { $0 > 0 ? $0 : nil }) {
                return .bangumiDetail(sid)
            }
            return nil
        case "downloads", "download":
            return .downloads
        case "search":
            guard let keyword = queryValue("keyword", "word", "q")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !keyword.isEmpty else { return nil }
            return .search(.all, keyword: keyword)
        case "browser":
            guard let inner = unwrappedBrowserURL(from: url) else { return nil }
            switch BiliLinkResolver.resolve(url: inner) {
            case .resolved(let target, _):
                return target.route
            case .needsRedirect:
                return nil
            case .none:
                return .inAppWeb(BiliLinkSanitizer.sanitize(inner))
            }
        default:
            return nil
        }
    }

    private static func parseVideoID(_ raw: String) -> VideoID? {
        if let bvid = BiliLinkResolver.normalizedBVID(raw) {
            return .bvid(bvid)
        }
        if let aid = BiliLinkResolver.parsedAID(raw, allowBareNumeric: true) {
            return .aid(aid)
        }
        return nil
    }
}

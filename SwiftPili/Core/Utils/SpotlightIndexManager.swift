import CoreSpotlight
import Foundation
import Observation
import UniformTypeIdentifiers

enum SpotlightTarget: Equatable, Hashable, Sendable {
    case video(VideoID)
    case bangumi(seasonId: Int, epId: Int?)
    case download(id: String)
    case user(mid: Int)
    case live(roomID: Int)
    case article(cvid: Int)
}

struct SpotlightVideoItem: Equatable, Hashable, Sendable {
    let bvid: String?
    let aid: Int?
    let title: String
    let subtitle: String?
    let keywords: [String]
    let durationSeconds: Int?
    let contentModificationDate: Date?

    init(
        bvid: String?,
        aid: Int?,
        title: String,
        subtitle: String? = nil,
        keywords: [String] = [],
        durationSeconds: Int? = nil,
        contentModificationDate: Date? = nil
    ) {
        self.bvid = bvid
        self.aid = aid
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.durationSeconds = durationSeconds
        self.contentModificationDate = contentModificationDate
    }

    init(videoInfo: VideoInfo) {
        self.init(
            bvid: videoInfo.bvid,
            aid: videoInfo.aid,
            title: videoInfo.title,
            subtitle: videoInfo.owner.name,
            keywords: [videoInfo.owner.name, videoInfo.bvid],
            durationSeconds: videoInfo.duration > 0 ? videoInfo.duration : nil,
            contentModificationDate: videoInfo.pubdate > 0
                ? Date(timeIntervalSince1970: TimeInterval(videoInfo.pubdate))
                : nil
        )
    }
}

struct SpotlightUserItem: Equatable, Hashable, Sendable {
    let mid: Int
    let name: String
    let bio: String?

    init(mid: Int, name: String, bio: String? = nil) {
        self.mid = mid
        self.name = name
        self.bio = bio
    }

    init(userInfo: UserInfo) {
        self.init(mid: userInfo.mid, name: userInfo.name, bio: userInfo.sign)
    }
}

@MainActor
@Observable
final class SpotlightIndexManager {
    enum Domain: String, CaseIterable, Sendable {
        case downloads = "com.swiftpili.downloads"
        case watchLater = "com.swiftpili.watchlater"
        case history = "com.swiftpili.history"
        case videos = "com.swiftpili.videos"
        case users = "com.swiftpili.users"
    }

    nonisolated static let defaultsKey = "spotlight_indexing_enabled"
    nonisolated static let maxItemsPerDomain = 60
    nonisolated private static let identifierPrefix = "swiftpili:"

    static let shared = SpotlightIndexManager()

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.defaultsKey)
            if !isEnabled, oldValue, clearsIndexOnDisable {
                Task { await clearAllIndexes() }
            }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clearsIndexOnDisable: Bool

    init(
        defaults: UserDefaults = .standard,
        clearsIndexOnDisable: Bool? = nil
    ) {
        self.defaults = defaults
        self.clearsIndexOnDisable = clearsIndexOnDisable ?? (defaults === UserDefaults.standard)
        if defaults.object(forKey: Self.defaultsKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
    }

    // MARK: - Pure Identifier Encoding & Decoding

    nonisolated static func uniqueIdentifier(for target: SpotlightTarget) -> String? {
        switch target {
        case .video(.bvid(let raw)):
            guard let normalized = normalizedBVIDToken(raw) else { return nil }
            return "\(identifierPrefix)video:\(normalized)"
        case .video(.aid(let aid)):
            guard aid > 0 else { return nil }
            return "\(identifierPrefix)video:av\(aid)"
        case .bangumi(let seasonId, let epId):
            guard seasonId > 0 else { return nil }
            if let epId, epId > 0 {
                return "\(identifierPrefix)bangumi:\(seasonId):\(epId)"
            }
            return "\(identifierPrefix)bangumi:\(seasonId)"
        case .download(let id):
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return "\(identifierPrefix)download:\(trimmed)"
        case .user(let mid):
            guard mid > 0 else { return nil }
            return "\(identifierPrefix)user:\(mid)"
        case .live(let roomID):
            guard roomID > 0 else { return nil }
            return "\(identifierPrefix)live:\(roomID)"
        case .article(let cvid):
            guard cvid > 0 else { return nil }
            return "\(identifierPrefix)article:\(cvid)"
        }
    }

    nonisolated static func videoIdentifier(bvid: String?, aid: Int?) -> String? {
        if let bvid, let normalized = normalizedBVIDToken(bvid) {
            return uniqueIdentifier(for: .video(.bvid(normalized)))
        }
        if let aid, aid > 0 {
            return uniqueIdentifier(for: .video(.aid(aid)))
        }
        return nil
    }

    nonisolated static func bangumiIdentifier(seasonId: Int, epId: Int? = nil) -> String? {
        uniqueIdentifier(for: .bangumi(seasonId: seasonId, epId: epId))
    }

    nonisolated static func downloadIdentifier(id: String) -> String? {
        uniqueIdentifier(for: .download(id: id))
    }

    nonisolated static func userIdentifier(mid: Int) -> String? {
        uniqueIdentifier(for: .user(mid: mid))
    }

    nonisolated static func liveIdentifier(roomID: Int) -> String? {
        uniqueIdentifier(for: .live(roomID: roomID))
    }

    nonisolated static func articleIdentifier(cvid: Int) -> String? {
        uniqueIdentifier(for: .article(cvid: cvid))
    }

    nonisolated static func historyItemTarget(for item: HistoryResult.HistoryItem) -> SpotlightTarget? {
        guard let destination = HistoryItemRouting.destination(for: item) else { return nil }
        switch destination {
        case .video(let target):
            return .video(target.videoID)
        case .bangumi(let seasonId, let episodeId):
            return .bangumi(seasonId: seasonId, epId: episodeId)
        case .liveRoom(let roomId):
            return .live(roomID: roomId)
        case .article(let cvid):
            return .article(cvid: cvid)
        }
    }

    nonisolated static func historyItemIdentifier(for item: HistoryResult.HistoryItem) -> String? {
        historyItemTarget(for: item).flatMap(uniqueIdentifier(for:))
    }

    nonisolated static func parseIdentifier(_ identifier: String) -> SpotlightTarget? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        let remainder = identifier.dropFirst(identifierPrefix.count)
        guard let separatorIndex = remainder.firstIndex(of: ":") else { return nil }
        let kind = remainder[..<separatorIndex]
        let payload = String(remainder[remainder.index(after: separatorIndex)...])
        guard !payload.isEmpty else { return nil }

        switch kind {
        case "video":
            if let bvid = normalizedBVIDToken(payload) {
                return .video(.bvid(bvid))
            }
            if let aid = parsedAVToken(payload) {
                return .video(.aid(aid))
            }
            return nil

        case "bangumi":
            let parts = payload.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 1, let seasonId = positiveASCIIInt(parts[0]) {
                return .bangumi(seasonId: seasonId, epId: nil)
            }
            if parts.count == 2,
               let seasonId = positiveASCIIInt(parts[0]),
               let epId = positiveASCIIInt(parts[1]) {
                return .bangumi(seasonId: seasonId, epId: epId)
            }
            return nil

        case "download":
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .download(id: trimmed)

        case "user":
            guard let mid = positiveASCIIInt(payload) else { return nil }
            return .user(mid: mid)

        case "live":
            guard let roomID = positiveASCIIInt(payload) else { return nil }
            return .live(roomID: roomID)

        case "article":
            guard let cvid = positiveASCIIInt(payload) else { return nil }
            return .article(cvid: cvid)

        default:
            return nil
        }
    }

    nonisolated static func route(for target: SpotlightTarget) -> Route? {
        switch target {
        case .video(.bvid(let bvid)):
            guard let normalized = normalizedBVIDToken(bvid) else { return nil }
            return .videoDetail(.bvid(normalized))
        case .video(.aid(let aid)):
            guard aid > 0 else { return nil }
            return .videoDetail(.aid(aid))
        case .bangumi(let seasonId, _):
            guard seasonId > 0 else { return nil }
            return .bangumiDetail(seasonId)
        case .download(let id):
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .offlinePlayer(trimmed)
        case .user(let mid):
            guard mid > 0 else { return nil }
            return .userSpace(mid)
        case .live(let roomID):
            guard roomID > 0 else { return nil }
            return .liveRoom(roomID)
        case .article(let cvid):
            guard cvid > 0 else { return nil }
            return .articleReader(cvid)
        }
    }

    nonisolated static func route(forIdentifier identifier: String) -> Route? {
        parseIdentifier(identifier).flatMap(route(for:))
    }

    nonisolated static func parseActivity(_ activity: NSUserActivity) -> SpotlightTarget? {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else { return nil }
        return parseIdentifier(identifier)
    }

    nonisolated static func contentURL(for target: SpotlightTarget) -> URL? {
        switch target {
        case .video(.bvid(let bvid)):
            guard let normalized = normalizedBVIDToken(bvid) else { return nil }
            return URL(string: "https://www.bilibili.com/video/\(normalized)")
        case .video(.aid(let aid)):
            guard aid > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/video/av\(aid)")
        case .bangumi(let seasonId, let epId):
            if let epId, epId > 0 {
                return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epId)")
            }
            guard seasonId > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/bangumi/play/ss\(seasonId)")
        case .download:
            return nil
        case .user(let mid):
            guard mid > 0 else { return nil }
            return URL(string: "https://space.bilibili.com/\(mid)")
        case .live(let roomID):
            guard roomID > 0 else { return nil }
            return URL(string: "https://live.bilibili.com/\(roomID)")
        case .article(let cvid):
            guard cvid > 0 else { return nil }
            return URL(string: "https://www.bilibili.com/read/cv\(cvid)")
        }
    }

    nonisolated static func shouldIndexHistory(
        spotlightEnabled: Bool,
        historyPaused: Bool
    ) -> Bool {
        spotlightEnabled && !historyPaused
    }

    nonisolated static func capped<T>(_ items: [T], limit: Int = maxItemsPerDomain) -> [T] {
        guard limit > 0 else { return [] }
        return items.count <= limit ? items : Array(items.prefix(limit))
    }

    func route(forSpotlightActivity activity: NSUserActivity) -> Route? {
        guard let target = Self.parseActivity(activity) else { return nil }
        if case .bangumi(let seasonId, let epId) = target {
            if let epId, epId > 0 {
                BangumiEpisodeJumpRequest.shared.request(seasonId: seasonId, episodeId: epId)
            } else {
                BangumiEpisodeJumpRequest.shared.clear()
            }
        }
        return Self.route(for: target)
    }

    // MARK: - Indexing API

    func indexVideos(
        _ videos: [SpotlightVideoItem],
        domain: Domain = .videos,
        replaceDomain: Bool = false
    ) async {
        guard isEnabled else { return }
        let records = Self.deduplicatedCapped(videos.compactMap { item in
            Self.makeVideoRecord(item, domain: domain)
        })
        await Self.performIndexing(records: records, replaceDomain: replaceDomain ? domain : nil)
    }

    func indexVideos(
        _ videos: [VideoInfo],
        domain: Domain = .videos,
        replaceDomain: Bool = false
    ) async {
        await indexVideos(
            videos.map(SpotlightVideoItem.init(videoInfo:)),
            domain: domain,
            replaceDomain: replaceDomain
        )
    }

    func indexUsers(_ users: [SpotlightUserItem], replaceDomain: Bool = false) async {
        guard isEnabled else { return }
        let records = Self.deduplicatedCapped(users.compactMap(Self.makeUserRecord))
        await Self.performIndexing(records: records, replaceDomain: replaceDomain ? .users : nil)
    }

    func indexDownloadedVideos(
        _ videos: [DownloadedVideo],
        replaceDomain: Bool = false
    ) async {
        guard isEnabled else { return }
        let sorted = videos.sorted { $0.addedAt > $1.addedAt }
        let records = Self.deduplicatedCapped(sorted.compactMap(Self.makeDownloadRecord))
        await Self.performIndexing(records: records, replaceDomain: replaceDomain ? .downloads : nil)
    }

    func scheduleIndexDownloadedVideo(_ video: DownloadedVideo) {
        guard isEnabled else { return }
        guard let record = Self.makeDownloadRecord(video) else { return }
        Task {
            await Self.performIndexing(records: [record], replaceDomain: nil)
        }
    }

    func indexHistoryItems(
        _ items: [HistoryResult.HistoryItem],
        replaceDomain: Bool = false
    ) async {
        guard Self.shouldIndexHistory(
            spotlightEnabled: isEnabled,
            historyPaused: HistoryPrivacyStore.shared.isPaused
        ) else {
            return
        }
        let records = Self.deduplicatedCapped(items.compactMap(Self.makeHistoryRecord))
        await Self.performIndexing(records: records, replaceDomain: replaceDomain ? .history : nil)
    }

    func indexWatchLaterItems(
        _ items: [WatchLaterResult.WatchLaterItem],
        replaceDomain: Bool = true
    ) async {
        guard isEnabled else { return }
        let records = Self.deduplicatedCapped(items.compactMap(Self.makeWatchLaterRecord))
        await Self.performIndexing(records: records, replaceDomain: replaceDomain ? .watchLater : nil)
    }

    func removeItem(identifier: String) async {
        await removeItems(identifiers: [identifier])
    }

    func removeItems(identifiers: [String]) async {
        let valid = identifiers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !valid.isEmpty else { return }
        await Self.deleteSearchableItems(withIdentifiers: valid)
    }

    func clearDomain(_ domain: Domain) async {
        await Self.deleteSearchableItems(withDomainIdentifiers: [domain.rawValue])
    }

    func clearAllIndexes() async {
        await Self.deleteAllSearchableItems()
    }

    // MARK: - Record Construction

    private enum ContentKind: Sendable {
        case video
        case user
        case article

        nonisolated var utType: UTType {
            switch self {
            case .video: .movie
            case .user: .item
            case .article: .text
            }
        }
    }

    private struct IndexRecord: Sendable {
        let uniqueIdentifier: String
        let domainIdentifier: String
        let contentKind: ContentKind
        let title: String
        let contentDescription: String?
        let keywords: [String]
        let durationSeconds: Int?
        let contentURL: URL?
        let contentModificationDate: Date?
        let expirationDate: Date?
    }

    private nonisolated static func makeVideoRecord(
        _ item: SpotlightVideoItem,
        domain: Domain
    ) -> IndexRecord? {
        let title = trimmedNonEmpty(item.title) ?? ""
        guard !title.isEmpty else { return nil }
        let target: SpotlightTarget
        if let bvid = item.bvid.flatMap(normalizedBVIDToken) {
            target = .video(.bvid(bvid))
        } else if let aid = item.aid, aid > 0 {
            target = .video(.aid(aid))
        } else {
            return nil
        }
        guard let identifier = uniqueIdentifier(for: target) else { return nil }
        let subtitle = trimmedNonEmpty(item.subtitle)
        let extraKeywords = item.keywords + [subtitle, item.bvid].compactMap { $0 }
        return IndexRecord(
            uniqueIdentifier: identifier,
            domainIdentifier: domain.rawValue,
            contentKind: .video,
            title: title,
            contentDescription: subtitle,
            keywords: buildKeywords(base: [title], extras: extraKeywords),
            durationSeconds: item.durationSeconds.flatMap { $0 > 0 ? $0 : nil },
            contentURL: contentURL(for: target),
            contentModificationDate: item.contentModificationDate,
            expirationDate: defaultExpirationDate(for: domain)
        )
    }

    private nonisolated static func makeUserRecord(_ item: SpotlightUserItem) -> IndexRecord? {
        let name = trimmedNonEmpty(item.name) ?? ""
        guard item.mid > 0, !name.isEmpty else { return nil }
        let target = SpotlightTarget.user(mid: item.mid)
        guard let identifier = uniqueIdentifier(for: target) else { return nil }
        let bio = trimmedNonEmpty(item.bio)
        return IndexRecord(
            uniqueIdentifier: identifier,
            domainIdentifier: Domain.users.rawValue,
            contentKind: .user,
            title: name,
            contentDescription: bio ?? String(localized: "User Space"),
            keywords: buildKeywords(base: [name], extras: [bio, String(item.mid), String(localized: "User Space")].compactMap { $0 }),
            durationSeconds: nil,
            contentURL: contentURL(for: target),
            contentModificationDate: nil,
            expirationDate: defaultExpirationDate(for: .users)
        )
    }

    private static func makeDownloadRecord(_ video: DownloadedVideo) -> IndexRecord? {
        let title = trimmedNonEmpty(video.title) ?? ""
        guard !title.isEmpty,
              let identifier = downloadIdentifier(id: video.id) else { return nil }
        let owner = trimmedNonEmpty(video.ownerName)
        let seasonTitle = trimmedNonEmpty(video.resolvedSeasonTitle)
        let subtitleParts = [
            seasonTitle ?? owner,
            String(localized: "Offline"),
            trimmedNonEmpty(video.qualityLabel),
        ].compactMap { $0 }
        let description = subtitleParts.isEmpty ? String(localized: "Downloaded") : subtitleParts.joined(separator: " · ")

        let webTarget: SpotlightTarget? = if video.resolvedIsBangumi, let seasonId = video.seasonId, seasonId > 0 {
            .bangumi(seasonId: seasonId, epId: video.epId)
        } else if let bvid = normalizedBVIDToken(video.bvid) {
            .video(.bvid(bvid))
        } else if video.aid > 0 {
            .video(.aid(video.aid))
        } else {
            nil
        }

        return IndexRecord(
            uniqueIdentifier: identifier,
            domainIdentifier: Domain.downloads.rawValue,
            contentKind: .video,
            title: title,
            contentDescription: description,
            keywords: buildKeywords(
                base: [title],
                extras: [
                    owner,
                    seasonTitle,
                    trimmedNonEmpty(video.bvid),
                    String(localized: "Downloads"),
                    String(localized: "Offline"),
                ].compactMap { $0 }
            ),
            durationSeconds: video.durationSeconds > 0 ? video.durationSeconds : nil,
            contentURL: webTarget.flatMap(contentURL(for:)),
            contentModificationDate: video.addedAt,
            expirationDate: .distantFuture
        )
    }

    private nonisolated static func makeWatchLaterRecord(
        _ item: WatchLaterResult.WatchLaterItem
    ) -> IndexRecord? {
        guard !item.isUnavailable else { return nil }
        let title = trimmedNonEmpty(item.title) ?? ""
        guard !title.isEmpty else { return nil }
        let target: SpotlightTarget
        if let bvid = item.bvid.flatMap(normalizedBVIDToken) {
            target = .video(.bvid(bvid))
        } else if item.aid > 0 {
            target = .video(.aid(item.aid))
        } else {
            return nil
        }
        guard let identifier = uniqueIdentifier(for: target) else { return nil }
        let owner = trimmedNonEmpty(item.owner?.name)
        let watchLaterLabel = String(localized: "Watch Later")
        let description = [owner, watchLaterLabel].compactMap { $0 }.joined(separator: " · ")
        return IndexRecord(
            uniqueIdentifier: identifier,
            domainIdentifier: Domain.watchLater.rawValue,
            contentKind: .video,
            title: title,
            contentDescription: description,
            keywords: buildKeywords(
                base: [title],
                extras: [owner, item.bvid, watchLaterLabel].compactMap { $0 }
            ),
            durationSeconds: item.duration.flatMap { $0 > 0 ? $0 : nil },
            contentURL: contentURL(for: target),
            contentModificationDate: nil,
            expirationDate: defaultExpirationDate(for: .watchLater)
        )
    }

    private nonisolated static func makeHistoryRecord(
        _ item: HistoryResult.HistoryItem
    ) -> IndexRecord? {
        let title = trimmedNonEmpty(item.title) ?? ""
        guard !title.isEmpty,
              let target = historyItemTarget(for: item),
              let identifier = uniqueIdentifier(for: target) else { return nil }

        let author = trimmedNonEmpty(item.authorName)
        let historyLabel = String(localized: "Watch History")
        let description = [author, historyLabel].compactMap { $0 }.joined(separator: " · ")
        let kind: ContentKind = switch target {
        case .article: .article
        case .user: .user
        case .video, .bangumi, .download, .live: .video
        }

        return IndexRecord(
            uniqueIdentifier: identifier,
            domainIdentifier: Domain.history.rawValue,
            contentKind: kind,
            title: title,
            contentDescription: description,
            keywords: buildKeywords(
                base: [title],
                extras: [author, item.bvid, item.badge, historyLabel].compactMap { $0 }
            ),
            durationSeconds: item.duration > 0 ? item.duration : nil,
            contentURL: contentURL(for: target),
            contentModificationDate: item.viewAt > 0
                ? Date(timeIntervalSince1970: TimeInterval(item.viewAt))
                : nil,
            expirationDate: defaultExpirationDate(for: .history)
        )
    }

    private nonisolated static func deduplicatedCapped(_ records: [IndexRecord]) -> [IndexRecord] {
        var seen: Set<String> = []
        var unique: [IndexRecord] = []
        unique.reserveCapacity(min(records.count, maxItemsPerDomain))
        for record in records {
            if seen.insert(record.uniqueIdentifier).inserted {
                unique.append(record)
                if unique.count >= maxItemsPerDomain { break }
            }
        }
        return unique
    }

    private nonisolated static func defaultExpirationDate(for domain: Domain) -> Date {
        switch domain {
        case .downloads:
            .distantFuture
        case .watchLater, .history, .videos, .users:
            Date().addingTimeInterval(30 * 24 * 60 * 60)
        }
    }

    private nonisolated static func buildKeywords(base: [String], extras: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in base + extras + ["Bilibili", "SwiftPili"] {
            guard let cleaned = trimmedNonEmpty(raw) else { continue }
            let folded = cleaned.lowercased()
            if seen.insert(folded).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    // MARK: - Token Parsing Helpers

    private nonisolated static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func normalizedBVIDToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 2,
              trimmed.prefix(2).lowercased() == "bv" else { return nil }
        let body = trimmed.dropFirst(2)
        guard body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "BV" + body
    }

    private nonisolated static func parsedAVToken(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 2,
              trimmed.prefix(2).lowercased() == "av" else { return nil }
        return positiveASCIIInt(trimmed.dropFirst(2))
    }

    private nonisolated static func positiveASCIIInt<S: StringProtocol>(_ raw: S) -> Int? {
        guard !raw.isEmpty,
              raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(raw),
              value > 0 else { return nil }
        return value
    }

    // MARK: - CoreSpotlight Bridge

    private nonisolated static func makeSearchableItem(from record: IndexRecord) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: record.contentKind.utType)
        attributes.title = record.title
        attributes.displayName = record.title
        attributes.contentDescription = record.contentDescription
        attributes.keywords = record.keywords
        if let duration = record.durationSeconds, duration > 0 {
            attributes.duration = NSNumber(value: duration)
        }
        attributes.contentURL = record.contentURL
        attributes.contentModificationDate = record.contentModificationDate

        let item = CSSearchableItem(
            uniqueIdentifier: record.uniqueIdentifier,
            domainIdentifier: record.domainIdentifier,
            attributeSet: attributes
        )
        item.expirationDate = record.expirationDate
        return item
    }

    private nonisolated static func performIndexing(
        records: [IndexRecord],
        replaceDomain: Domain?
    ) async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        if let replaceDomain {
            await deleteSearchableItems(withDomainIdentifiers: [replaceDomain.rawValue])
        }
        guard !records.isEmpty else { return }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let items = records.map(makeSearchableItem(from:))
                CSSearchableIndex.default().indexSearchableItems(items) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            PlayerLog.log("[Spotlight] index failed count=\(records.count): \(error.localizedDescription)")
        }
    }

    private nonisolated static func deleteSearchableItems(withIdentifiers identifiers: [String]) async {
        guard !identifiers.isEmpty, CSSearchableIndex.isIndexingAvailable() else { return }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            PlayerLog.log("[Spotlight] delete identifiers failed: \(error.localizedDescription)")
        }
    }

    private nonisolated static func deleteSearchableItems(withDomainIdentifiers domains: [String]) async {
        guard !domains.isEmpty, CSSearchableIndex.isIndexingAvailable() else { return }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: domains) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            PlayerLog.log("[Spotlight] delete domains failed: \(error.localizedDescription)")
        }
    }

    private nonisolated static func deleteAllSearchableItems() async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                CSSearchableIndex.default().deleteAllSearchableItems { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            PlayerLog.log("[Spotlight] clear all failed: \(error.localizedDescription)")
        }
    }
}

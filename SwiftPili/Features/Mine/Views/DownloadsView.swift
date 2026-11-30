import SwiftData
import SwiftUI
import UIKit

// MARK: - Browse Mode & Sort Options

enum DownloadBrowseMode: String, CaseIterable, Identifiable, Sendable {
    case all
    case byUploader
    case series

    static let storageKey = "downloads_browse_mode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: String(localized: "All Videos")
        case .byUploader: String(localized: "By Uploader")
        case .series: String(localized: "Series & Multi-Part")
        }
    }

    var systemImage: String {
        switch self {
        case .all: "film.stack"
        case .byUploader: "person.2"
        case .series: "rectangle.stack"
        }
    }
}

enum DownloadSortOption: String, CaseIterable, Identifiable, Sendable {
    case recentlyAdded
    case largestSize
    case title
    case watchProgress

    static let storageKey = "downloads_sort_option"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently Added")
        case .largestSize: String(localized: "Largest Size")
        case .title: String(localized: "Title")
        case .watchProgress: String(localized: "Watch Progress")
        }
    }
}

// MARK: - Grouping Models

struct DownloadUploaderGroup: Identifiable {
    let id: String
    let ownerMid: Int?
    let ownerName: String
    let ownerAvatarURL: String?
    let videos: [DownloadedVideo]
    let totalBytes: Int64
    let latestAddedAt: Date
    let brokenCount: Int
    let maxWatchedFraction: Double?
}

struct DownloadUploaderGroupingResult {
    let groups: [DownloadUploaderGroup]
    let bangumiItems: [DownloadedVideo]
}

struct DownloadSeriesGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let coverURL: String
    let episodes: [DownloadedVideo]
    let totalBytes: Int64
    let latestAddedAt: Date
    let brokenCount: Int
    let isBangumiSeason: Bool
    let seasonId: Int?
    let maxWatchedFraction: Double?

    init(
        id: String,
        title: String,
        subtitle: String?,
        coverURL: String,
        episodes: [DownloadedVideo],
        totalBytes: Int64,
        latestAddedAt: Date,
        brokenCount: Int,
        isBangumiSeason: Bool,
        seasonId: Int? = nil,
        maxWatchedFraction: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.coverURL = coverURL
        self.episodes = episodes
        self.totalBytes = totalBytes
        self.latestAddedAt = latestAddedAt
        self.brokenCount = brokenCount
        self.isBangumiSeason = isBangumiSeason
        self.seasonId = seasonId
        self.maxWatchedFraction = maxWatchedFraction
    }
}

enum DownloadDisplayEntry: Identifiable {
    case single(DownloadedVideo)
    case series(DownloadSeriesGroup)

    var id: String {
        switch self {
        case .single(let item): "single:\(item.id)"
        case .series(let group): "series:\(group.id)"
        }
    }

    var sortDate: Date {
        switch self {
        case .single(let item): item.addedAt
        case .series(let group): group.latestAddedAt
        }
    }

    var sortBytes: Int64 {
        switch self {
        case .single(let item): item.fileSizeBytes
        case .series(let group): group.totalBytes
        }
    }

    var sortTitle: String {
        switch self {
        case .single(let item): item.title
        case .series(let group): group.title
        }
    }

    var sortWatchProgress: Double {
        switch self {
        case .single(let item): item.watchedFraction ?? -1
        case .series(let group): group.maxWatchedFraction ?? -1
        }
    }
}

// MARK: - Batch Selection & Storage Metrics

struct DownloadBatchSelectionState: Equatable, Sendable {
    private(set) var orderedIDs: [String] = []
    private var idSet: Set<String> = []

    var count: Int { orderedIDs.count }
    var isEmpty: Bool { orderedIDs.isEmpty }
    var selectedIDs: Set<String> { idSet }

    func contains(_ id: String) -> Bool {
        idSet.contains(id)
    }

    func allSelected(in candidateIDs: [String]) -> Bool {
        guard !candidateIDs.isEmpty else { return false }
        return candidateIDs.allSatisfy { idSet.contains($0) }
    }

    func selectedCount(in candidateIDs: [String]) -> Int {
        candidateIDs.reduce(into: 0) { count, id in
            if idSet.contains(id) { count += 1 }
        }
    }

    mutating func toggle(_ id: String) {
        if idSet.remove(id) != nil {
            orderedIDs.removeAll { $0 == id }
        } else {
            idSet.insert(id)
            orderedIDs.append(id)
        }
    }

    mutating func toggleGroup(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        if allSelected(in: ids) {
            let removeSet = Set(ids)
            idSet.subtract(removeSet)
            orderedIDs.removeAll { removeSet.contains($0) }
        } else {
            for id in ids where idSet.insert(id).inserted {
                orderedIDs.append(id)
            }
        }
    }

    mutating func selectAll(_ ids: [String]) {
        for id in ids where idSet.insert(id).inserted {
            orderedIDs.append(id)
        }
    }

    mutating func deselectAll() {
        orderedIDs.removeAll()
        idSet.removeAll()
    }

    mutating func prune(validIDs: Set<String>) {
        idSet.formIntersection(validIDs)
        orderedIDs.removeAll { !idSet.contains($0) }
    }

    func selectedVideos(from downloads: [DownloadedVideo]) -> [DownloadedVideo] {
        guard !orderedIDs.isEmpty else { return [] }
        let byID = Dictionary(downloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return orderedIDs.compactMap { byID[$0] }
    }

    func playableSelectedVideos(
        from downloads: [DownloadedVideo],
        brokenIDs: Set<String>
    ) -> [DownloadedVideo] {
        selectedVideos(from: downloads).filter { !brokenIDs.contains($0.id) }
    }

    func totalSelectedBytes(from downloads: [DownloadedVideo]) -> Int64 {
        selectedVideos(from: downloads).reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
    }
}

struct OfflineStorageOverviewMetrics: Equatable, Sendable {
    let offlineBytes: Int64
    let completedCount: Int
    let availableBytes: Int64?

    var offlineFraction: Double {
        let used = max(Int64(0), offlineBytes)
        guard used > 0 else { return 0 }
        guard let availableBytes, availableBytes > 0 else { return 1 }
        let total = Double(used) + Double(availableBytes)
        guard total > 0 else { return 0 }
        return min(1.0, max(0.03, Double(used) / total))
    }
}

// MARK: - Silent Metadata Backfill

@MainActor
final class OfflineMetadataBackfill {
    static let shared = OfflineMetadataBackfill()

    private var attemptedVideoKeys: Set<String> = []
    private var isRunning = false

    private init() {}

    func resetSessionAttempts() {
        attemptedVideoKeys.removeAll()
    }

    @discardableResult
    func backfillIfNeeded(
        items: [DownloadedVideo],
        context: ModelContext,
        forceRetry: Bool = false
    ) async -> Int {
        guard !isRunning else { return 0 }
        if forceRetry {
            attemptedVideoKeys.removeAll()
        }
        isRunning = true
        defer { isRunning = false }
        var localAttempted = attemptedVideoKeys
        let updated = await Self.run(
            items: items,
            context: context,
            attemptedKeys: &localAttempted,
            maxConcurrency: 2,
            throttleNanoseconds: 120_000_000,
            isOffline: {
                PlayerViewModel.resolvedDownloadNetworkPath()?.satisfied == false
            },
            fetchVideoInfo: { videoID in
                try await VideoAPI.getVideoInfo(id: videoID)
            }
        )
        attemptedVideoKeys.formUnion(localAttempted)
        return updated
    }

    @discardableResult
    static func run(
        items: [DownloadedVideo],
        context: ModelContext,
        attemptedKeys: inout Set<String>,
        maxConcurrency: Int = 2,
        throttleNanoseconds: UInt64 = 120_000_000,
        isOffline: @Sendable () -> Bool = { false },
        fetchVideoInfo: @escaping @Sendable (VideoID) async throws -> VideoInfo
    ) async -> Int {
        guard !isOffline() else { return 0 }
        let candidates = items.filter(\.needsUploaderMetadataBackfill)
        guard !candidates.isEmpty else { return 0 }

        var groupedByVideoKey: [String: (videoID: VideoID, rows: [DownloadedVideo])] = [:]
        var orderedKeys: [String] = []
        for item in candidates {
            guard let target = videoLookupTarget(for: item),
                  !attemptedKeys.contains(target.key) else { continue }
            if groupedByVideoKey[target.key] == nil {
                groupedByVideoKey[target.key] = (target.videoID, [item])
                orderedKeys.append(target.key)
            } else {
                groupedByVideoKey[target.key]?.rows.append(item)
            }
        }
        guard !orderedKeys.isEmpty else { return 0 }

        let batchSize = max(1, maxConcurrency)
        var updatedRows = 0
        var offset = 0

        while offset < orderedKeys.count {
            guard !Task.isCancelled, !isOffline() else { break }
            let end = min(offset + batchSize, orderedKeys.count)
            let slice = Array(orderedKeys[offset..<end])
            offset = end

            let requests: [(key: String, videoID: VideoID)] = slice.compactMap { key in
                guard let entry = groupedByVideoKey[key] else { return nil }
                return (key, entry.videoID)
            }

            let outcomes = await withTaskGroup(
                of: (String, Result<VideoInfo, Error>).self,
                returning: [(String, Result<VideoInfo, Error>)].self
            ) { group in
                for request in requests {
                    group.addTask {
                        do {
                            let info = try await fetchVideoInfo(request.videoID)
                            return (request.key, .success(info))
                        } catch {
                            return (request.key, .failure(error))
                        }
                    }
                }
                var collected: [(String, Result<VideoInfo, Error>)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected
            }

            var hitConnectivityFailure = false
            var batchMutated = false
            for (key, outcome) in outcomes {
                switch outcome {
                case .success(let info):
                    attemptedKeys.insert(key)
                    guard let rows = groupedByVideoKey[key]?.rows else { continue }
                    for row in rows where apply(info: info, to: row) {
                        updatedRows += 1
                        batchMutated = true
                    }
                case .failure(let error):
                    if error is CancellationError {
                        return updatedRows
                    }
                    if isOfflineError(error) {
                        hitConnectivityFailure = true
                    } else {
                        attemptedKeys.insert(key)
                    }
                }
            }

            if batchMutated {
                try? context.save()
            }
            if hitConnectivityFailure {
                break
            }
            if offset < orderedKeys.count, throttleNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: throttleNanoseconds)
            }
        }

        return updatedRows
    }

    private static func videoLookupTarget(for item: DownloadedVideo) -> (key: String, videoID: VideoID)? {
        let trimmedBvid = item.bvid.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBvid.isEmpty, !trimmedBvid.hasPrefix("ep") {
            return ("bv:\(trimmedBvid)", .bvid(trimmedBvid))
        }
        if item.aid > 0 {
            return ("av:\(item.aid)", .aid(item.aid))
        }
        return nil
    }

    private static func apply(info: VideoInfo, to row: DownloadedVideo) -> Bool {
        var changed = false
        if info.owner.mid > 0, row.ownerMid != info.owner.mid {
            row.ownerMid = info.owner.mid
            changed = true
        }
        let face = info.owner.face.trimmingCharacters(in: .whitespacesAndNewlines)
        if !face.isEmpty, row.ownerAvatarURL != face {
            row.ownerAvatarURL = face
            changed = true
        }
        let ownerName = info.owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ownerName.isEmpty, row.ownerName != ownerName {
            row.ownerName = ownerName
            changed = true
        }
        if row.isBangumi != false {
            row.isBangumi = false
            changed = true
        }
        if let pages = info.pages, let matchedPage = pages.first(where: { $0.cid == row.cid }) {
            if matchedPage.page > 0, row.partIndex != matchedPage.page {
                row.partIndex = matchedPage.page
                changed = true
            }
            let part = matchedPage.part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty, row.partTitle != part {
                row.partTitle = part
                changed = true
            }
        }
        return changed
    }

    private static func isOfflineError(_ error: Error) -> Bool {
        if let biliError = error as? BiliError, case .network(let underlying) = biliError {
            return isOfflineError(underlying)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            let offlineCodes: Set<Int> = [
                URLError.notConnectedToInternet.rawValue,
                URLError.networkConnectionLost.rawValue,
                URLError.cannotFindHost.rawValue,
                URLError.cannotConnectToHost.rawValue,
                URLError.dnsLookupFailed.rawValue,
                URLError.dataNotAllowed.rawValue,
                URLError.internationalRoamingOff.rawValue,
            ]
            if offlineCodes.contains(nsError.code) { return true }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isOfflineError(underlying)
        }
        return false
    }
}

// MARK: - DownloadsView

struct DownloadsView: View {
    @Query(sort: \DownloadedVideo.addedAt, order: .reverse)
    var downloads: [DownloadedVideo]
    @Environment(AppCoordinator.self) var coordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var sizeClass

    @AppStorage(DownloadBrowseMode.storageKey)
    private var browseModeRaw: String = DownloadBrowseMode.all.rawValue
    @AppStorage(DownloadSortOption.storageKey)
    private var sortOptionRaw: String = DownloadSortOption.recentlyAdded.rawValue

    @State private var search = ""
    @State var expandedGroupIDs: Set<String> = []
    @State var expandedUploaderIDs: Set<String> = []
    @State var isSelectionMode = false
    @State var batchSelection = DownloadBatchSelectionState()
    @State private var availableCapacityBytes: Int64?

    @State private var showCleanMissingConfirm = false
    @State private var showBatchDeleteConfirm = false
    @State var pendingGroupDelete: DownloadSeriesGroup?
    @State var pendingUploaderDelete: DownloadUploaderGroup?
    @State private var notice: ToastMessage?
    @State private var invalidDownloadID: String?
    @State private var activeError: ActiveErrorPresentation?
    @State var brokenIDs: Set<String> = []
    let manager = DownloadManager.shared
    let exports = DownloadExportCoordinator.shared
    @State var exportRequest: ExportPresentation?
    @State var saveRequest: ExportSavePresentation?
    @State var exportError: String?
    @State var mutationRequest: ExportMutationPresentation?
    @State private var containerWidth: CGFloat = FeedWidth.fullContainerSeed

    static let gridHorizontalHalfGap: CGFloat = AppSpacing.m / 2
    static let gridVerticalHalfGap: CGFloat = AppSpacing.xs
    static let trailingMenuTitleInset: CGFloat = 36
    private static let maximumContentWidth: CGFloat = LibraryRowMetrics.maximumContentWidth

    struct ExportPresentation: Identifiable {
        let id = UUID()
        let source: DownloadExportSource
    }
    struct ExportSavePresentation: Identifiable {
        let id: UUID
        let fileURL: URL
    }
    struct ExportMutationPresentation {
        let downloadID: String
        let folderName: String
        let addedAt: Date
        let redownload: Bool
    }
    struct ActiveErrorPresentation {
        let downloadID: String
        let message: String
    }

    var browseMode: DownloadBrowseMode {
        DownloadBrowseMode(rawValue: browseModeRaw) ?? .all
    }

    private var browseModeBinding: Binding<DownloadBrowseMode> {
        Binding(
            get: { browseMode },
            set: { browseModeRaw = $0.rawValue }
        )
    }

    var sortOption: DownloadSortOption {
        DownloadSortOption(rawValue: sortOptionRaw) ?? .recentlyAdded
    }

    private var sortOptionBinding: Binding<DownloadSortOption> {
        Binding(
            get: { sortOption },
            set: { sortOptionRaw = $0.rawValue }
        )
    }

    private var usesSidebarLayout: Bool {
        ShellNavigationPolicy.showsSidebar(
            isPad: DeviceCapability.supportsPadDetailSplit,
            isRegularWidth: sizeClass == .regular
        )
    }

    private var query: String {
        search.trimmingCharacters(in: .whitespaces)
    }

    private var filtered: [DownloadedVideo] {
        Self.filterAndSort(downloads, query: query, sort: sortOption)
    }

    private var storageMetrics: OfflineStorageOverviewMetrics {
        OfflineStorageOverviewMetrics(
            offlineBytes: downloads.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
            completedCount: downloads.count,
            availableBytes: availableCapacityBytes
        )
    }

    private var backfillTaskKey: String {
        downloads
            .filter(\.needsUploaderMetadataBackfill)
            .map(\.id)
            .sorted()
            .joined(separator: "|")
    }

    private var storageTaskKey: Int64 {
        downloads.reduce(Int64(downloads.count)) { $0 &+ $1.fileSizeBytes }
    }

    // MARK: - Pure Filtering, Sorting & Grouping

    static func filterAndSort(
        _ items: [DownloadedVideo],
        query: String,
        sort: DownloadSortOption
    ) -> [DownloadedVideo] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = items
        if !trimmedQuery.isEmpty {
            result = result.filter { item in
                item.title.localizedCaseInsensitiveContains(trimmedQuery)
                    || item.ownerName.localizedCaseInsensitiveContains(trimmedQuery)
                    || (item.seasonTitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || (item.partTitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
            }
        }
        return sortVideos(result, by: sort)
    }

    static func sortVideos(
        _ items: [DownloadedVideo],
        by sort: DownloadSortOption
    ) -> [DownloadedVideo] {
        switch sort {
        case .recentlyAdded:
            return items.sorted { $0.addedAt > $1.addedAt }
        case .largestSize:
            return items.sorted {
                if $0.fileSizeBytes != $1.fileSizeBytes {
                    return $0.fileSizeBytes > $1.fileSizeBytes
                }
                return $0.addedAt > $1.addedAt
            }
        case .title:
            return items.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .watchProgress:
            return items.sorted {
                let lhs = $0.watchedFraction ?? -1
                let rhs = $1.watchedFraction ?? -1
                if lhs != rhs {
                    return lhs > rhs
                }
                return $0.addedAt > $1.addedAt
            }
        }
    }

    static func normalizedGroupKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func buildUploaderGroups(
        from items: [DownloadedVideo],
        sort: DownloadSortOption,
        brokenIDs: Set<String>
    ) -> DownloadUploaderGroupingResult {
        var realCreatorItems: [DownloadedVideo] = []
        var bangumiItems: [DownloadedVideo] = []
        for item in items {
            if item.resolvedIsBangumi {
                bangumiItems.append(item)
            } else {
                realCreatorItems.append(item)
            }
        }

        // Unify legacy items lacking ownerMid with backfilled items sharing the same normalized ownerName.
        var midsByNormalizedName: [String: Set<Int>] = [:]
        for item in realCreatorItems {
            let nameKey = normalizedGroupKey(item.ownerName)
            if !nameKey.isEmpty, let mid = item.ownerMid, mid > 0 {
                midsByNormalizedName[nameKey, default: []].insert(mid)
            }
        }
        let uniqueMidByName: [String: Int] = midsByNormalizedName.compactMapValues { mids in
            mids.count == 1 ? mids.first : nil
        }

        var buckets: [String: [DownloadedVideo]] = [:]
        for item in realCreatorItems {
            let nameKey = normalizedGroupKey(item.ownerName)
            let bucketKey: String
            if let mid = item.ownerMid, mid > 0 {
                bucketKey = "mid:\(mid)"
            } else if !nameKey.isEmpty, let matchedMid = uniqueMidByName[nameKey] {
                bucketKey = "mid:\(matchedMid)"
            } else if !nameKey.isEmpty {
                bucketKey = "name:\(nameKey)"
            } else {
                bucketKey = "unknown"
            }
            buckets[bucketKey, default: []].append(item)
        }

        var groups: [DownloadUploaderGroup] = buckets.map { key, groupItems in
            let ordered = sortVideos(groupItems, by: sort)
            let byRecency = groupItems.sorted { $0.addedAt > $1.addedAt }
            let resolvedMid = byRecency.compactMap { ($0.ownerMid ?? 0) > 0 ? $0.ownerMid : nil }.first
            let resolvedName = byRecency
                .map { $0.ownerName.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? String(localized: "Unknown Uploader")
            let resolvedAvatar = byRecency
                .compactMap { $0.ownerAvatarURL?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
            let totalBytes = ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
            let latestAddedAt = ordered.map(\.addedAt).max() ?? .distantPast
            let brokenCount = ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) }
            let maxWatched = ordered.compactMap(\.watchedFraction).max()
            return DownloadUploaderGroup(
                id: key,
                ownerMid: resolvedMid,
                ownerName: resolvedName,
                ownerAvatarURL: resolvedAvatar,
                videos: ordered,
                totalBytes: totalBytes,
                latestAddedAt: latestAddedAt,
                brokenCount: brokenCount,
                maxWatchedFraction: maxWatched
            )
        }

        switch sort {
        case .recentlyAdded:
            groups.sort {
                if $0.latestAddedAt != $1.latestAddedAt {
                    return $0.latestAddedAt > $1.latestAddedAt
                }
                return $0.ownerName.localizedStandardCompare($1.ownerName) == .orderedAscending
            }
        case .largestSize:
            groups.sort {
                if $0.totalBytes != $1.totalBytes {
                    return $0.totalBytes > $1.totalBytes
                }
                return $0.latestAddedAt > $1.latestAddedAt
            }
        case .title:
            groups.sort {
                $0.ownerName.localizedStandardCompare($1.ownerName) == .orderedAscending
            }
        case .watchProgress:
            groups.sort {
                let lhs = $0.maxWatchedFraction ?? -1
                let rhs = $1.maxWatchedFraction ?? -1
                if lhs != rhs {
                    return lhs > rhs
                }
                return $0.latestAddedAt > $1.latestAddedAt
            }
        }

        return DownloadUploaderGroupingResult(
            groups: groups,
            bangumiItems: sortVideos(bangumiItems, by: sort)
        )
    }

    static func buildSeriesGroups(
        from items: [DownloadedVideo],
        sort: DownloadSortOption,
        brokenIDs: Set<String>
    ) -> [DownloadSeriesGroup] {
        var nonBangumiByBvid: [String: [DownloadedVideo]] = [:]
        var bangumiItems: [DownloadedVideo] = []

        for item in items {
            if item.resolvedIsBangumi {
                bangumiItems.append(item)
            } else if !item.bvid.isEmpty {
                nonBangumiByBvid[item.bvid, default: []].append(item)
            }
        }

        var groups: [DownloadSeriesGroup] = []

        for (bvid, parts) in nonBangumiByBvid where parts.count > 1 {
            let ordered = sortMultiPartEpisodes(parts)
            let groupTitle = multiPartSeriesTitle(from: ordered)
            let owner = ordered.first?.ownerName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            groups.append(
                DownloadSeriesGroup(
                    id: "bvid:\(bvid)",
                    title: groupTitle,
                    subtitle: owner.isEmpty ? nil : owner,
                    coverURL: ordered.first?.coverURL ?? "",
                    episodes: ordered,
                    totalBytes: ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
                    latestAddedAt: ordered.map(\.addedAt).max() ?? .distantPast,
                    brokenCount: ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) },
                    isBangumiSeason: false,
                    seasonId: nil,
                    maxWatchedFraction: ordered.compactMap(\.watchedFraction).max()
                )
            )
        }

        var seasonIDsByTitle: [String: Set<Int>] = [:]
        for item in bangumiItems {
            let titleKey = normalizedGroupKey(item.resolvedSeasonTitle ?? item.ownerName)
            if !titleKey.isEmpty, let seasonId = item.seasonId, seasonId > 0 {
                seasonIDsByTitle[titleKey, default: []].insert(seasonId)
            }
        }
        let uniqueSeasonIDByTitle: [String: Int] = seasonIDsByTitle.compactMapValues { ids in
            ids.count == 1 ? ids.first : nil
        }

        var bangumiBuckets: [String: [DownloadedVideo]] = [:]
        for item in bangumiItems {
            let titleKey = normalizedGroupKey(item.resolvedSeasonTitle ?? item.ownerName)
            let key: String
            if let seasonId = item.seasonId, seasonId > 0 {
                key = "seasonId:\(seasonId)"
            } else if !titleKey.isEmpty, let matchedSeasonID = uniqueSeasonIDByTitle[titleKey] {
                key = "seasonId:\(matchedSeasonID)"
            } else if !titleKey.isEmpty {
                key = "season:\(titleKey)"
            } else {
                key = "season:ep:\(item.id)"
            }
            bangumiBuckets[key, default: []].append(item)
        }

        for (key, episodes) in bangumiBuckets {
            let ordered = sortBangumiEpisodes(episodes)
            let resolvedSeasonId = ordered.compactMap { ($0.seasonId ?? 0) > 0 ? $0.seasonId : nil }.first
            let resolvedTitle = ordered
                .compactMap(\.resolvedSeasonTitle)
                .first ?? String(localized: "Bangumi")
            groups.append(
                DownloadSeriesGroup(
                    id: key,
                    title: resolvedTitle,
                    subtitle: nil,
                    coverURL: ordered.first?.coverURL ?? "",
                    episodes: ordered,
                    totalBytes: ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
                    latestAddedAt: ordered.map(\.addedAt).max() ?? .distantPast,
                    brokenCount: ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) },
                    isBangumiSeason: true,
                    seasonId: resolvedSeasonId,
                    maxWatchedFraction: ordered.compactMap(\.watchedFraction).max()
                )
            )
        }

        switch sort {
        case .recentlyAdded:
            groups.sort { $0.latestAddedAt > $1.latestAddedAt }
        case .largestSize:
            groups.sort {
                if $0.totalBytes != $1.totalBytes {
                    return $0.totalBytes > $1.totalBytes
                }
                return $0.latestAddedAt > $1.latestAddedAt
            }
        case .title:
            groups.sort {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .watchProgress:
            groups.sort {
                let lhs = $0.maxWatchedFraction ?? -1
                let rhs = $1.maxWatchedFraction ?? -1
                if lhs != rhs {
                    return lhs > rhs
                }
                return $0.latestAddedAt > $1.latestAddedAt
            }
        }

        return groups
    }

    static func buildDisplayEntries(
        from items: [DownloadedVideo],
        sort: DownloadSortOption,
        brokenIDs: Set<String>,
        groupSeries: Bool
    ) -> [DownloadDisplayEntry] {
        guard groupSeries else {
            return sortVideos(items, by: sort).map { .single($0) }
        }

        let seriesGroups = buildSeriesGroups(from: items, sort: sort, brokenIDs: brokenIDs)
        var multiEpisodeGroups: [DownloadSeriesGroup] = []
        var groupedItemIDs: Set<String> = []
        for group in seriesGroups where group.episodes.count > 1 {
            multiEpisodeGroups.append(group)
            groupedItemIDs.formUnion(group.episodes.map(\.id))
        }

        var entries: [DownloadDisplayEntry] = multiEpisodeGroups.map { .series($0) }
        for item in items where !groupedItemIDs.contains(item.id) {
            entries.append(.single(item))
        }

        switch sort {
        case .recentlyAdded:
            entries.sort { $0.sortDate > $1.sortDate }
        case .largestSize:
            entries.sort {
                if $0.sortBytes != $1.sortBytes {
                    return $0.sortBytes > $1.sortBytes
                }
                return $0.sortDate > $1.sortDate
            }
        case .title:
            entries.sort {
                $0.sortTitle.localizedStandardCompare($1.sortTitle) == .orderedAscending
            }
        case .watchProgress:
            entries.sort {
                if $0.sortWatchProgress != $1.sortWatchProgress {
                    return $0.sortWatchProgress > $1.sortWatchProgress
                }
                return $0.sortDate > $1.sortDate
            }
        }
        return entries
    }

    static func sortMultiPartEpisodes(_ episodes: [DownloadedVideo]) -> [DownloadedVideo] {
        episodes.sorted { lhs, rhs in
            let lhsPart = resolvedPartIndex(for: lhs)
            let rhsPart = resolvedPartIndex(for: rhs)
            switch (lhsPart, rhsPart) {
            case let (l?, r?) where l != r:
                return l < r
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame {
                    return titleOrder == .orderedAscending
                }
                return lhs.cid < rhs.cid
            }
        }
    }

    static func sortBangumiEpisodes(_ episodes: [DownloadedVideo]) -> [DownloadedVideo] {
        episodes.sorted { lhs, rhs in
            let lhsEp = resolvedBangumiEpId(for: lhs)
            let rhsEp = resolvedBangumiEpId(for: rhs)
            if let l = lhsEp, let r = rhsEp, l != r {
                return l < r
            }
            let lhsNum = extractedBangumiEpisodeNumber(from: lhs.title)
            let rhsNum = extractedBangumiEpisodeNumber(from: rhs.title)
            if let l = lhsNum, let r = rhsNum, l != r {
                return l < r
            }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.cid < rhs.cid
        }
    }

    static func resolvedPartIndex(for item: DownloadedVideo) -> Int? {
        if let explicit = item.partIndex, explicit > 0 {
            return explicit
        }
        return extractedPartNumber(from: item.title)
    }

    static func resolvedBangumiEpId(for item: DownloadedVideo) -> Int? {
        if let epId = item.epId, epId > 0 {
            return epId
        }
        if item.bvid.hasPrefix("ep"), let parsed = Int(item.bvid.dropFirst(2)), parsed > 0 {
            return parsed
        }
        return nil
    }

    private static func extractedPartNumber(from title: String) -> Int? {
        for marker in [" - P", " (P"] {
            if let range = title.range(of: marker, options: .backwards) {
                let tail = title[range.upperBound...]
                let digits = tail.prefix(while: \.isNumber)
                if let value = Int(digits), value > 0 {
                    return value
                }
            }
        }
        return nil
    }

    private static func extractedBangumiEpisodeNumber(from title: String) -> Double? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let suffix: Substring
        if let dashRange = trimmed.range(of: " - ", options: .backwards) {
            suffix = trimmed[dashRange.upperBound...]
        } else {
            suffix = trimmed[...]
        }
        let s = String(suffix)
        let patterns = [
            #"第\s*(\d+(?:\.\d+)?)\s*[话集話]"#,
            #"(?i)(?:EP|E)\s*(\d+(?:\.\d+)?)"#,
            #"^(\d+(?:\.\d+)?)\b"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               match.numberOfRanges > 1,
               let numRange = Range(match.range(at: 1), in: s),
               let value = Double(s[numRange]) {
                return value
            }
        }
        return nil
    }

    private static func multiPartSeriesTitle(from episodes: [DownloadedVideo]) -> String {
        guard let firstTitle = episodes.first?.title else { return "" }
        if let range = firstTitle.range(of: " - P", options: .backwards) {
            let prefix = firstTitle[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        if let range = firstTitle.range(of: " (P", options: .backwards) {
            let prefix = firstTitle[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        return firstTitle
    }

    static func episodeShortTitle(for item: DownloadedVideo, in group: DownloadSeriesGroup) -> String {
        if !group.isBangumiSeason {
            let partNumber = resolvedPartIndex(for: item)
            let trimmedPart = item.partTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let partNumber, !trimmedPart.isEmpty {
                return "P\(partNumber) \(trimmedPart)"
            }
            if !trimmedPart.isEmpty {
                return trimmedPart
            }
        }
        let prefixWithDash = "\(group.title) - "
        if item.title.hasPrefix(prefixWithDash) {
            let suffix = String(item.title.dropFirst(prefixWithDash.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty { return suffix }
        }
        let prefixWithParen = "\(group.title) ("
        if item.title.hasPrefix(prefixWithParen), item.title.hasSuffix(")") {
            let inner = String(item.title.dropFirst(prefixWithParen.count).dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { return inner }
        }
        return item.title
    }

    // MARK: - Cover & Badge Helpers

    static func coverWidth(columnWidth: CGFloat?, isRegularWidth: Bool) -> CGFloat {
        let cardWidth = columnWidth.map { max(0, $0 - Self.gridHorizontalHalfGap * 2 - AppSpacing.m * 2) }
        return LibraryRowMetrics.coverWidth(
            columnWidth: cardWidth,
            isRegularWidth: isRegularWidth
        )
    }

    static func coverHeight(for width: CGFloat) -> CGFloat {
        CoverPresentationStore.shared.presentation.height(forWidth: width)
    }

    func coverWidth(columnWidth: CGFloat?) -> CGFloat {
        Self.coverWidth(columnWidth: columnWidth, isRegularWidth: sizeClass == .regular)
    }

    func coverHeight(for width: CGFloat) -> CGFloat {
        Self.coverHeight(for: width)
    }

    // MARK: - Body

    var body: some View {
        let completed = filtered
        let currentQuery = query
        let playable = completed.filter { !brokenIDs.contains($0.id) }
        let uploaderResult = Self.buildUploaderGroups(
            from: completed,
            sort: sortOption,
            brokenIDs: brokenIDs
        )
        let seriesGroups = Self.buildSeriesGroups(
            from: completed,
            sort: sortOption,
            brokenIDs: brokenIDs
        )
        let selectableVisibleIDs = visibleSelectableIDs(
            completed: completed,
            uploaderResult: uploaderResult,
            seriesGroups: seriesGroups
        )

        return downloadsMainShell(
            completed: completed,
            playable: playable,
            uploaderResult: uploaderResult,
            seriesGroups: seriesGroups,
            selectableVisibleIDs: selectableVisibleIDs,
            query: currentQuery
        )
        .modifier(DownloadsPresentationModifier(
            downloads: downloads,
            brokenCount: brokenIDs.count,
            selectedDeleteCount: batchSelection.count,
            selectedDeleteBytes: batchSelection.totalSelectedBytes(from: downloads),
            invalidDownloadID: $invalidDownloadID,
            activeError: $activeError,
            exportRequest: $exportRequest,
            saveRequest: $saveRequest,
            exportError: $exportError,
            mutationRequest: $mutationRequest,
            showCleanMissingConfirm: $showCleanMissingConfirm,
            showBatchDeleteConfirm: $showBatchDeleteConfirm,
            pendingGroupDelete: $pendingGroupDelete,
            pendingUploaderDelete: $pendingUploaderDelete,
            onRedownload: { redownload($0) },
            onRequestDelete: { requestMutation($0, redownload: false) },
            onRetryActive: { manager.retry(id: $0) },
            onCompleteExternalSave: { exports.completeExternalSave(id: $0) },
            onSettleMutation: { settleMutation() },
            onCleanMissing: { cleanMissingFiles() },
            onBatchDelete: { deleteSelectedItems() },
            onDeleteSeriesGroup: { deleteSeriesGroup($0) },
            onDeleteUploaderGroup: { deleteUploaderGroup($0) }
        ))
        .task(id: downloads.map(\.fileSnapshot)) { await refreshMissingFiles() }
        .task(id: storageTaskKey) { await refreshAvailableCapacity() }
        .task(id: backfillTaskKey) { await runSilentMetadataBackfill(forceRetry: false) }
        .onChange(of: downloads.map(\.id)) { _, nextIDs in
            let valid = Set(nextIDs)
            batchSelection.prune(validIDs: valid)
            if nextIDs.isEmpty, isSelectionMode {
                isSelectionMode = false
            }
        }
    }

    private func downloadsMainShell(
        completed: [DownloadedVideo],
        playable: [DownloadedVideo],
        uploaderResult: DownloadUploaderGroupingResult,
        seriesGroups: [DownloadSeriesGroup],
        selectableVisibleIDs: [String],
        query: String
    ) -> some View {
        downloadsScrollContent(
            completed: completed,
            uploaderResult: uploaderResult,
            seriesGroups: seriesGroups,
            query: query
        )
        .appAmbientBrowseBackground()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search downloads")
        .modifier(DownloadsToolbarModifier(
            canPlayAll: !playable.isEmpty,
            hasDownloads: !downloads.isEmpty,
            hasSelectableVisible: !selectableVisibleIDs.isEmpty,
            allVisibleSelected: batchSelection.allSelected(in: selectableVisibleIDs),
            brokenCount: brokenIDs.count,
            isSelectionMode: $isSelectionMode,
            sortOption: sortOptionBinding,
            onPlayAll: {
                if let first = playable.first {
                    open(first, in: playable, queueTitle: String(localized: "Downloads"))
                }
            },
            onToggleSelectAll: {
                if batchSelection.allSelected(in: selectableVisibleIDs) {
                    batchSelection.deselectAll()
                } else {
                    batchSelection.selectAll(selectableVisibleIDs)
                }
            },
            onExitSelectionMode: {
                exitSelectionMode()
            },
            onCleanMissing: {
                showCleanMissingConfirm = true
            }
        ))
        .overlay(alignment: .bottom) {
            bottomOverlayContent
        }
        .task(id: notice?.id) {
            let noticeID = notice?.id
            guard noticeID != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, notice?.id == noticeID { notice = nil }
        }
    }

    @ViewBuilder
    private var bottomOverlayContent: some View {
        let bottomClearance = usesSidebarLayout ? AppSpacing.m : SettingsScaffoldingMetrics.floatingTabBarClearance
        VStack(spacing: AppSpacing.s) {
            if let notice {
                ToastView(message: notice)
                    .padding(.horizontal)
            }
            if isSelectionMode {
                DownloadsBatchSelectionBar(
                    selectedCount: batchSelection.count,
                    playableCount: batchSelection.playableSelectedVideos(
                        from: downloads,
                        brokenIDs: brokenIDs
                    ).count,
                    selectedBytes: batchSelection.totalSelectedBytes(from: downloads),
                    onPlaySelected: { playSelectedItems() },
                    onDeleteSelected: { showBatchDeleteConfirm = true }
                )
                .padding(.horizontal, AppSpacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, bottomClearance)
        .animation(.easeInOut(duration: 0.2), value: isSelectionMode)
    }

    private func visibleSelectableIDs(
        completed: [DownloadedVideo],
        uploaderResult: DownloadUploaderGroupingResult,
        seriesGroups: [DownloadSeriesGroup]
    ) -> [String] {
        switch browseMode {
        case .all:
            return completed.map(\.id)
        case .byUploader:
            return uploaderResult.groups.flatMap { $0.videos.map(\.id) }
        case .series:
            return seriesGroups.flatMap { $0.episodes.map(\.id) }
        }
    }

    // MARK: - Shared UI Primitives

    static func downloadRowCover(
        coverURL: String,
        width: CGFloat,
        height: CGFloat,
        durationSeconds: Int? = nil,
        watchedFraction: Double? = nil
    ) -> some View {
        ZStack(alignment: .bottomTrailing) {
            VideoCoverImage(
                sources: VideoCoverSources(widescreen: coverURL),
                width: width
            )
            .videoCoverFrame(cornerRadius: AppRadius.thumbnail)

            if let watchedFraction {
                CoverWatchProgressBar(
                    progress: watchedFraction,
                    width: width,
                    height: height
                )
            }

            if let durationSeconds, durationSeconds > 0 {
                Text(FormatUtils.duration(durationSeconds))
                    .appFont(.overlayBadge, monospacedDigit: true)
                    .fontWeight(.medium)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        .black.opacity(0.72),
                        in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
                    )
                    .foregroundStyle(.white)
                    .padding(5)
            }
        }
    }

    func downloadRowCover(
        coverURL: String,
        width: CGFloat,
        height: CGFloat,
        durationSeconds: Int? = nil,
        watchedFraction: Double? = nil
    ) -> some View {
        Self.downloadRowCover(
            coverURL: coverURL,
            width: width,
            height: height,
            durationSeconds: durationSeconds,
            watchedFraction: watchedFraction
        )
    }

    static func rowMenuButton<MenuContent: View>(
        @ViewBuilder actions: () -> MenuContent
    ) -> some View {
        Menu {
            actions()
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.callout)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.secondary)
                .padding(.top, AppSpacing.m - 2)
                .padding(.trailing, AppSpacing.m - 2)
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Download actions"))
    }

    func rowMenuButton<MenuContent: View>(
        @ViewBuilder actions: () -> MenuContent
    ) -> some View {
        Self.rowMenuButton(actions: actions)
    }

    static func qualityBadge(_ label: String) -> some View {
        Text(label)
            .appFont(.overlayBadge)
            .fontWeight(.semibold)
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                AccentStore.shared.badgeFill,
                in: RoundedRectangle(cornerRadius: AppRadius.badge, style: .continuous)
            )
    }

    func qualityBadge(_ label: String) -> some View {
        Self.qualityBadge(label)
    }

    static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func byteString(_ bytes: Int64) -> String {
        Self.byteString(bytes)
    }

    // MARK: - Actions & Navigation

    func open(
        _ item: DownloadedVideo,
        in shown: [DownloadedVideo],
        queueTitle: String? = nil,
        zoom: RouteZoomSource = .none
    ) {
        guard item.fileSnapshot.filesExist else {
            brokenIDs.insert(item.id)
            invalidDownloadID = item.id
            return
        }
        brokenIDs.remove(item.id)
        let sequence = shown.compactMap { candidate -> OfflinePortraitPagingItem? in
            guard !brokenIDs.contains(candidate.id) else { return nil }
            return OfflinePortraitPagingItem(
                downloadID: candidate.id,
                preview: .init(
                    title: candidate.title,
                    coverURL: candidate.coverURL,
                    ownerName: candidate.ownerName,
                    durationSeconds: candidate.durationSeconds
                )
            )
        }
        if let context = OfflinePortraitPagingContext(
            items: sequence,
            selectedID: item.id,
            queueTitle: queueTitle
        ) {
            coordinator.navigate(to: .offlinePager(context, zoom: zoom))
        } else {
            coordinator.navigate(to: .offlinePlayer(item.id, zoom: zoom))
        }
    }

    func switchBrowseMode(to mode: DownloadBrowseMode) {
        withAnimation(.easeInOut(duration: 0.2)) {
            browseModeRaw = mode.rawValue
        }
    }

    private func exitSelectionMode() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isSelectionMode = false
            batchSelection.deselectAll()
        }
    }

    private func playSelectedItems() {
        let playable = batchSelection.playableSelectedVideos(from: downloads, brokenIDs: brokenIDs)
        guard let first = playable.first else { return }
        let title = String(format: String(localized: "Selected Videos (%lld)"), playable.count)
        exitSelectionMode()
        open(first, in: playable, queueTitle: title)
    }

    private func deleteSelectedItems() {
        let targets = batchSelection.selectedVideos(from: downloads)
        var removedCount = 0
        for item in targets {
            if !exports.sourceIsLocked(downloadID: item.id), manager.delete(item) {
                brokenIDs.remove(item.id)
                removedCount += 1
            }
        }
        exitSelectionMode()
        if removedCount > 0 {
            notice = ToastMessage(
                text: String(format: String(localized: "Removed %lld downloads"), removedCount),
                style: .success
            )
        }
    }

    private func refreshMissingFiles() async {
        let snapshots = downloads.map(\.fileSnapshot)
        guard let valid = try? await DownloadFileSnapshot.validSnapshots(in: snapshots),
              !Task.isCancelled, downloads.map(\.fileSnapshot) == snapshots else { return }
        brokenIDs = Set(snapshots.filter { !valid.contains($0) }.map(\.id))
    }

    private func refreshAvailableCapacity() async {
        let capacity = await Task.detached(priority: .utility) {
            DownloadStore.availableCapacityForImportantUsage()
        }.value
        guard !Task.isCancelled else { return }
        availableCapacityBytes = capacity
    }

    private func runSilentMetadataBackfill(forceRetry: Bool) async {
        await OfflineMetadataBackfill.shared.backfillIfNeeded(
            items: downloads,
            context: modelContext,
            forceRetry: forceRetry
        )
    }

    private func cleanMissingFiles() {
        let brokenItems = downloads.filter { brokenIDs.contains($0.id) }
        var removedCount = 0
        for item in brokenItems {
            if !exports.sourceIsLocked(downloadID: item.id), manager.delete(item) {
                brokenIDs.remove(item.id)
                removedCount += 1
            }
        }
        if removedCount > 0 {
            notice = ToastMessage(
                text: String(format: String(localized: "Removed %d missing downloads"), removedCount),
                style: .success
            )
        }
    }

    private func deleteSeriesGroup(_ group: DownloadSeriesGroup) {
        var removedCount = 0
        for item in group.episodes {
            if !exports.sourceIsLocked(downloadID: item.id), manager.delete(item) {
                brokenIDs.remove(item.id)
                removedCount += 1
            }
        }
        expandedGroupIDs.remove(group.id)
        if removedCount > 0 {
            notice = ToastMessage(text: String(localized: "Removed"), style: .success)
        }
    }

    private func deleteUploaderGroup(_ group: DownloadUploaderGroup) {
        var removedCount = 0
        for item in group.videos {
            if !exports.sourceIsLocked(downloadID: item.id), manager.delete(item) {
                brokenIDs.remove(item.id)
                removedCount += 1
            }
        }
        expandedUploaderIDs.remove(group.id)
        if removedCount > 0 {
            notice = ToastMessage(text: String(localized: "Removed"), style: .success)
        }
    }
}

// MARK: - Scroll Content & Sections

private extension DownloadsView {
    func downloadsScrollContent(
        completed: [DownloadedVideo],
        uploaderResult: DownloadUploaderGroupingResult,
        seriesGroups: [DownloadSeriesGroup],
        query: String
    ) -> some View {
        let horizontalMargin = FeedColumnPolicy.horizontalMargin(for: containerWidth)
        let hasVisibleActive = query.isEmpty
            ? !manager.active.isEmpty
            : manager.active.contains {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.ownerName.localizedCaseInsensitiveContains(query)
            }
        let showsCompletedHeader = hasVisibleActive
            || exports.activeJob != nil
            || !exports.artifacts.isEmpty
        let extraSelectionPadding: CGFloat = isSelectionMode ? 84 : 0
        let bottomPadding = (usesSidebarLayout ? 0 : SettingsScaffoldingMetrics.floatingTabBarClearance)
            + extraSelectionPadding

        return ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                if !downloads.isEmpty || !manager.active.isEmpty {
                    DownloadsStorageOverviewBar(metrics: storageMetrics)
                        .padding(.horizontal, horizontalMargin)
                }

                DownloadsExportSectionView(
                    horizontalMargin: horizontalMargin,
                    saveToFiles: presentSaveToFiles
                )
                ActiveDownloadsSectionView(
                    query: query,
                    horizontalMargin: horizontalMargin
                ) { error in
                    activeError = error
                }

                if !downloads.isEmpty {
                    DownloadsBrowseModeBar(selection: browseModeBinding)
                        .padding(.horizontal, horizontalMargin)
                }

                DownloadsEmptyStateView(
                    query: query,
                    hasCompleted: !completed.isEmpty
                )

                if !completed.isEmpty {
                    completedContentSection(
                        completed: completed,
                        uploaderResult: uploaderResult,
                        seriesGroups: seriesGroups,
                        showsHeader: showsCompletedHeader,
                        horizontalMargin: horizontalMargin
                    )
                }
            }
            .frame(maxWidth: Self.maximumContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.vertical, AppSpacing.m)
            .padding(.bottom, bottomPadding)
        }
        .measuringContentWidth(into: $containerWidth)
        .refreshable {
            await refreshMissingFiles()
            await refreshAvailableCapacity()
            await runSilentMetadataBackfill(forceRetry: true)
        }
    }

    @ViewBuilder
    func completedContentSection(
        completed: [DownloadedVideo],
        uploaderResult: DownloadUploaderGroupingResult,
        seriesGroups: [DownloadSeriesGroup],
        showsHeader: Bool,
        horizontalMargin: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            if showsHeader {
                DownloadsSectionHeader(horizontalMargin: horizontalMargin) {
                    Text("Downloaded")
                }
            }

            switch browseMode {
            case .all:
                allVideosGrid(completed, horizontalMargin: horizontalMargin)
            case .byUploader:
                uploaderGroupsContent(uploaderResult, horizontalMargin: horizontalMargin)
            case .series:
                seriesGroupsContent(seriesGroups, horizontalMargin: horizontalMargin)
            }
        }
    }

    func allVideosGrid(
        _ completed: [DownloadedVideo],
        horizontalMargin: CGFloat
    ) -> some View {
        LibraryRowLayout {
            ForEach(completed) { item in
                RowCardColumnWidthReader { column in
                    completedRow(item, in: completed, columnWidth: column)
                }
                .padding(.horizontal, Self.gridHorizontalHalfGap)
                .padding(.vertical, Self.gridVerticalHalfGap)
            }
        }
        .padding(.horizontal, max(0, horizontalMargin - Self.gridHorizontalHalfGap))
        .padding(.vertical, -Self.gridVerticalHalfGap)
    }

    @ViewBuilder
    func uploaderGroupsContent(
        _ result: DownloadUploaderGroupingResult,
        horizontalMargin: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
            if result.groups.isEmpty {
                ContentUnavailableView(
                    LocalizedStringKey("No Creator Videos"),
                    systemImage: "person.2",
                    description: Text(LocalizedStringKey("Downloaded creator videos are grouped by uploader here."))
                )
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
            } else {
                LazyVStack(alignment: .leading, spacing: AppSpacing.s) {
                    ForEach(result.groups) { group in
                        uploaderGroupRow(group)
                    }
                }
                .padding(.horizontal, horizontalMargin)
            }

            if !result.bangumiItems.isEmpty {
                bangumiArchiveFooterCard(result.bangumiItems)
                    .padding(.horizontal, horizontalMargin)
            }
        }
    }

    @ViewBuilder
    func seriesGroupsContent(
        _ groups: [DownloadSeriesGroup],
        horizontalMargin: CGFloat
    ) -> some View {
        if groups.isEmpty {
            VStack(spacing: AppSpacing.m) {
                ContentUnavailableView(
                    LocalizedStringKey("No Series or Multi-Part Videos"),
                    systemImage: "rectangle.stack",
                    description: Text(LocalizedStringKey("Multi-part uploads and Bangumi seasons appear here."))
                )
                Button {
                    switchBrowseMode(to: .all)
                } label: {
                    Text("View All Videos")
                }
                .buttonStyle(.bordered)
                .tint(.biliAccent)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
        } else {
            LibraryRowLayout {
                ForEach(groups) { group in
                    RowCardColumnWidthReader { column in
                        seriesGroupRow(group, columnWidth: column)
                    }
                    .padding(.horizontal, Self.gridHorizontalHalfGap)
                    .padding(.vertical, Self.gridVerticalHalfGap)
                }
            }
            .padding(.horizontal, max(0, horizontalMargin - Self.gridHorizontalHalfGap))
            .padding(.vertical, -Self.gridVerticalHalfGap)
        }
    }
}

// MARK: - Storage Overview, Mode Switcher & Batch Bar

private struct DownloadsStorageOverviewBar: View {
    let metrics: OfflineStorageOverviewMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
                Image(systemName: "internaldrive")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
                    .accessibilityHidden(true)

                Text(summaryText)
                    .appFont(.libraryRowMeta, monospacedDigit: true)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: AppSpacing.xs)

                if let available = metrics.availableBytes {
                    Text(String(
                        format: String(localized: "%@ available"),
                        DownloadsView.byteString(available)
                    ))
                    .appFont(.libraryRowFooter, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }

            dualToneBar
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s + 2)
        .appCardSurface(in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
    }

    private var summaryText: String {
        let sizeText = DownloadsView.byteString(metrics.offlineBytes)
        let countText = String(format: String(localized: "%lld videos"), metrics.completedCount)
        return "\(sizeText) / \(countText)"
    }

    private var dualToneBar: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let fillWidth = totalWidth * metrics.offlineFraction
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                if fillWidth > 0 {
                    Capsule()
                        .fill(Color.biliAccent)
                        .frame(width: min(totalWidth, max(6, fillWidth)))
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

private struct DownloadsBrowseModeBar: View {
    @Binding var selection: DownloadBrowseMode

    var body: some View {
        Picker("Browse Mode", selection: $selection) {
            ForEach(DownloadBrowseMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("downloads.browseMode")
    }
}

private struct DownloadsBatchSelectionBar: View {
    let selectedCount: Int
    let playableCount: Int
    let selectedBytes: Int64
    let onPlaySelected: () -> Void
    let onDeleteSelected: () -> Void

    var body: some View {
        HStack(spacing: AppSpacing.s) {
            Button(action: onPlaySelected) {
                Label(
                    String(format: String(localized: "Play Selected (%lld)"), playableCount),
                    systemImage: "play.fill"
                )
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.biliAccent)
            .disabled(playableCount == 0)
            .accessibilityIdentifier("downloads.batchPlay")

            Button(role: .destructive, action: onDeleteSelected) {
                VStack(spacing: 1) {
                    Label(
                        String(format: String(localized: "Delete (%lld)"), selectedCount),
                        systemImage: "trash"
                    )
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                    if selectedBytes > 0 {
                        Text(DownloadsView.byteString(selectedBytes))
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, AppSpacing.s)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(selectedCount == 0)
            .accessibilityIdentifier("downloads.batchDelete")
        }
        .padding(AppSpacing.s)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

// MARK: - Presentation & Toolbar Modifiers

private struct DownloadsPresentationModifier: ViewModifier {
    let downloads: [DownloadedVideo]
    let brokenCount: Int
    let selectedDeleteCount: Int
    let selectedDeleteBytes: Int64
    @Binding var invalidDownloadID: String?
    @Binding var activeError: DownloadsView.ActiveErrorPresentation?
    @Binding var exportRequest: DownloadsView.ExportPresentation?
    @Binding var saveRequest: DownloadsView.ExportSavePresentation?
    @Binding var exportError: String?
    @Binding var mutationRequest: DownloadsView.ExportMutationPresentation?
    @Binding var showCleanMissingConfirm: Bool
    @Binding var showBatchDeleteConfirm: Bool
    @Binding var pendingGroupDelete: DownloadSeriesGroup?
    @Binding var pendingUploaderDelete: DownloadUploaderGroup?
    let onRedownload: (DownloadedVideo) -> Void
    let onRequestDelete: (DownloadedVideo) -> Void
    let onRetryActive: (String) -> Void
    let onCompleteExternalSave: (UUID) -> Void
    let onSettleMutation: () -> Void
    let onCleanMissing: () -> Void
    let onBatchDelete: () -> Void
    let onDeleteSeriesGroup: (DownloadSeriesGroup) -> Void
    let onDeleteUploaderGroup: (DownloadUploaderGroup) -> Void

    private let manager = DownloadManager.shared

    func body(content: Content) -> some View {
        content
            .modifier(alertsModifier)
            .modifier(sheetsModifier)
            .modifier(dialogsModifier)
    }

    private var alertsModifier: some ViewModifier {
        DownloadsAlertsModifier(
            downloads: downloads,
            invalidDownloadID: $invalidDownloadID,
            activeError: $activeError,
            exportError: $exportError,
            hasActiveRetryTarget: { id in manager.active.contains(where: { $0.id == id }) },
            onRedownload: onRedownload,
            onRequestDelete: onRequestDelete,
            onRetryActive: onRetryActive
        )
    }

    private var sheetsModifier: some ViewModifier {
        DownloadsSheetsModifier(
            exportRequest: $exportRequest,
            saveRequest: $saveRequest,
            onCompleteExternalSave: onCompleteExternalSave
        )
    }

    private var dialogsModifier: some ViewModifier {
        DownloadsDialogsModifier(
            brokenCount: brokenCount,
            selectedDeleteCount: selectedDeleteCount,
            selectedDeleteBytes: selectedDeleteBytes,
            mutationRequest: $mutationRequest,
            showCleanMissingConfirm: $showCleanMissingConfirm,
            showBatchDeleteConfirm: $showBatchDeleteConfirm,
            pendingGroupDelete: $pendingGroupDelete,
            pendingUploaderDelete: $pendingUploaderDelete,
            onSettleMutation: onSettleMutation,
            onCleanMissing: onCleanMissing,
            onBatchDelete: onBatchDelete,
            onDeleteSeriesGroup: onDeleteSeriesGroup,
            onDeleteUploaderGroup: onDeleteUploaderGroup
        )
    }
}

private struct DownloadsAlertsModifier: ViewModifier {
    let downloads: [DownloadedVideo]
    @Binding var invalidDownloadID: String?
    @Binding var activeError: DownloadsView.ActiveErrorPresentation?
    @Binding var exportError: String?
    let hasActiveRetryTarget: (String) -> Bool
    let onRedownload: (DownloadedVideo) -> Void
    let onRequestDelete: (DownloadedVideo) -> Void
    let onRetryActive: (String) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                "Download unavailable",
                isPresented: Binding(
                    get: { invalidDownloadID != nil },
                    set: { if !$0 { invalidDownloadID = nil } }
                )
            ) {
                if let item = downloads.first(where: { $0.id == invalidDownloadID }) {
                    Button("Re-download") {
                        invalidDownloadID = nil
                        onRedownload(item)
                    }
                    Button("Delete", role: .destructive) {
                        invalidDownloadID = nil
                        onRequestDelete(item)
                    }
                }
                Button("Cancel", role: .cancel) { invalidDownloadID = nil }
            } message: {
                Text("Downloaded files are missing or corrupt.")
            }
            .alert(
                "Download Failed",
                isPresented: Binding(
                    get: { activeError != nil },
                    set: { if !$0 { activeError = nil } }
                )
            ) {
                if let failed = activeError {
                    if hasActiveRetryTarget(failed.downloadID) {
                        Button("Retry") {
                            activeError = nil
                            onRetryActive(failed.downloadID)
                        }
                    }
                    Button("Copy") {
                        UIPasteboard.general.string = failed.message
                    }
                }
                Button("OK", role: .cancel) { activeError = nil }
            } message: {
                if let failed = activeError {
                    Text(verbatim: failed.message)
                }
            }
            .alert("Export Failed", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                if let message = exportError {
                    Button("Copy") { UIPasteboard.general.string = message }
                }
                Button("OK", role: .cancel) { exportError = nil }
            } message: {
                Text(verbatim: exportError ?? "")
            }
    }
}

private struct DownloadsSheetsModifier: ViewModifier {
    @Binding var exportRequest: DownloadsView.ExportPresentation?
    @Binding var saveRequest: DownloadsView.ExportSavePresentation?
    let onCompleteExternalSave: (UUID) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $exportRequest) { request in
                DownloadExportSheet(source: request.source)
                    .appAdaptiveSheet(padSizing: .form)
            }
            .sheet(item: $saveRequest) { request in
                DownloadExportFilePicker(fileURL: request.fileURL) { destination in
                    if destination != nil {
                        onCompleteExternalSave(request.id)
                    }
                    saveRequest = nil
                }
            }
    }
}

private struct DownloadsDialogsModifier: ViewModifier {
    let brokenCount: Int
    let selectedDeleteCount: Int
    let selectedDeleteBytes: Int64
    @Binding var mutationRequest: DownloadsView.ExportMutationPresentation?
    @Binding var showCleanMissingConfirm: Bool
    @Binding var showBatchDeleteConfirm: Bool
    @Binding var pendingGroupDelete: DownloadSeriesGroup?
    @Binding var pendingUploaderDelete: DownloadUploaderGroup?
    let onSettleMutation: () -> Void
    let onCleanMissing: () -> Void
    let onBatchDelete: () -> Void
    let onDeleteSeriesGroup: (DownloadSeriesGroup) -> Void
    let onDeleteUploaderGroup: (DownloadUploaderGroup) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Cancel export before changing this download?",
                isPresented: Binding(
                    get: { mutationRequest != nil },
                    set: { if !$0 { mutationRequest = nil } }
                )
            ) {
                Button("Cancel export and continue", role: .destructive) { onSettleMutation() }
                Button("Keep export", role: .cancel) { mutationRequest = nil }
            }
            .confirmationDialog(
                String(format: String(localized: "Remove %d downloads with missing files?"), brokenCount),
                isPresented: $showCleanMissingConfirm,
                titleVisibility: .visible
            ) {
                Button("Clean Missing", role: .destructive) { onCleanMissing() }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                String(
                    format: String(localized: "Delete %lld selected downloads (%@)?"),
                    selectedDeleteCount,
                    DownloadsView.byteString(selectedDeleteBytes)
                ),
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete Selected", role: .destructive) { onBatchDelete() }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                String(
                    format: String(localized: "Delete all %d episodes in “%@”?"),
                    pendingGroupDelete?.episodes.count ?? 0,
                    pendingGroupDelete?.title ?? ""
                ),
                isPresented: Binding(
                    get: { pendingGroupDelete != nil },
                    set: { if !$0 { pendingGroupDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete All", role: .destructive) {
                    if let group = pendingGroupDelete {
                        onDeleteSeriesGroup(group)
                    }
                    pendingGroupDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingGroupDelete = nil }
            }
            .confirmationDialog(
                String(
                    format: String(localized: "Delete all %lld cached videos from “%@” (%@)?"),
                    pendingUploaderDelete?.videos.count ?? 0,
                    pendingUploaderDelete?.ownerName ?? "",
                    DownloadsView.byteString(pendingUploaderDelete?.totalBytes ?? 0)
                ),
                isPresented: Binding(
                    get: { pendingUploaderDelete != nil },
                    set: { if !$0 { pendingUploaderDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete All", role: .destructive) {
                    if let group = pendingUploaderDelete {
                        onDeleteUploaderGroup(group)
                    }
                    pendingUploaderDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingUploaderDelete = nil }
            }
    }
}

private struct DownloadsSectionHeader<Content: View>: View {
    var horizontalMargin: CGFloat = AppSpacing.l
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .appFont(.libraryRowMeta)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalMargin)
    }
}

private struct DownloadsToolbarModifier: ViewModifier {
    let canPlayAll: Bool
    let hasDownloads: Bool
    let hasSelectableVisible: Bool
    let allVisibleSelected: Bool
    let brokenCount: Int
    @Binding var isSelectionMode: Bool
    @Binding var sortOption: DownloadSortOption
    let onPlayAll: () -> Void
    let onToggleSelectAll: () -> Void
    let onExitSelectionMode: () -> Void
    let onCleanMissing: () -> Void
    private let manager = DownloadManager.shared

    func body(content: Content) -> some View {
        let runningCount = manager.active.filter { !$0.phase.isResumable }.count
        let resumableCount = manager.active.filter { $0.phase.isResumable }.count
        let hasActiveActions = runningCount > 0 || resumableCount > 0
        let showsMoreMenu = hasDownloads || (runningCount > 0 && resumableCount > 0)

        content.toolbar {
            if isSelectionMode {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if hasSelectableVisible {
                        Button(
                            allVisibleSelected
                                ? LocalizedStringKey("Deselect All")
                                : LocalizedStringKey("Select All"),
                            action: onToggleSelectAll
                        )
                        .accessibilityIdentifier("downloads.selectAll")
                    }
                    Button("Done", action: onExitSelectionMode)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("downloads.doneSelecting")
                }
            } else if canPlayAll || hasDownloads || hasActiveActions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if canPlayAll {
                        Button(action: onPlayAll) {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill")
                                    .font(.caption.weight(.semibold))
                                Text("Play All")
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                        .accessibilityIdentifier("downloads.playAll")
                    }
                    if hasSelectableVisible {
                        Button("Select") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isSelectionMode = true
                            }
                        }
                        .accessibilityIdentifier("downloads.select")
                    }
                    if showsMoreMenu {
                        Menu {
                            if runningCount > 0 {
                                Button(action: pauseAllActive) {
                                    Label("Pause All", systemImage: "pause.fill")
                                }
                            }
                            if resumableCount > 0 {
                                Button(action: resumeAllActive) {
                                    Label("Resume All", systemImage: "play.fill")
                                }
                            }
                            if hasActiveActions, hasDownloads {
                                Divider()
                            }
                            if hasDownloads {
                                Menu {
                                    ForEach(DownloadSortOption.allCases) { option in
                                        Button {
                                            sortOption = option
                                        } label: {
                                            if sortOption == option {
                                                Label(option.label, systemImage: "checkmark")
                                            } else {
                                                Text(option.label)
                                            }
                                        }
                                    }
                                } label: {
                                    Label("Sort", systemImage: "arrow.up.arrow.down")
                                }
                                if brokenCount > 0 {
                                    Divider()
                                    Button(role: .destructive, action: onCleanMissing) {
                                        Label("Clean Missing", systemImage: "trash")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(Text("Download actions"))
                    } else if runningCount > 0 {
                        Button("Pause All", action: pauseAllActive)
                    } else if resumableCount > 0 {
                        Button("Resume All", action: resumeAllActive)
                    }
                }
            }
        }
    }

    private func pauseAllActive() {
        let queued = manager.active.filter { $0.phase == .queued }
        let running = manager.active.filter { $0.phase.isActivelyRunning }
        for item in queued + running {
            manager.pause(id: item.id)
        }
    }

    private func resumeAllActive() {
        for item in manager.active where item.phase.isResumable {
            manager.retry(id: item.id)
        }
    }
}

private struct DownloadsExportSectionView: View {
    var horizontalMargin: CGFloat = AppSpacing.l
    let saveToFiles: (ExportArtifact) -> Void
    private let exports = DownloadExportCoordinator.shared

    var body: some View {
        if exports.activeJob != nil || !exports.artifacts.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                DownloadsSectionHeader(horizontalMargin: horizontalMargin) { Text("Export") }
                ExportProgressView(saveToFiles: saveToFiles)
                    .padding(.horizontal, horizontalMargin)
            }
        }
    }
}

private struct DownloadsEmptyStateView: View {
    let query: String
    let hasCompleted: Bool

    private let manager = DownloadManager.shared
    private let exports = DownloadExportCoordinator.shared

    private var showsEmpty: Bool {
        guard !hasCompleted else { return false }
        let hasActive: Bool
        if query.isEmpty {
            hasActive = !manager.active.isEmpty
        } else {
            hasActive = manager.active.contains {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.ownerName.localizedCaseInsensitiveContains(query)
            }
        }
        guard !hasActive else { return false }
        if !query.isEmpty {
            return true
        }
        return exports.activeJob == nil && exports.artifacts.isEmpty
    }

    var body: some View {
        if showsEmpty {
            if !query.isEmpty {
                ContentUnavailableView(
                    LocalizedStringKey("No Matches"),
                    systemImage: "magnifyingglass",
                    description: Text(LocalizedStringKey("No downloads match your search."))
                )
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
            } else {
                ContentUnavailableView(
                    LocalizedStringKey("No Downloads"),
                    systemImage: "arrow.down.circle",
                    description: Text(LocalizedStringKey("Videos you download for offline viewing appear here."))
                )
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
            }
        }
    }
}

private struct ActiveDownloadsSectionView: View {
    let query: String
    var horizontalMargin: CGFloat = AppSpacing.l
    let onShowError: (DownloadsView.ActiveErrorPresentation) -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let manager = DownloadManager.shared

    private var filteredActive: [DownloadManager.ActiveDownload] {
        guard !query.isEmpty else { return manager.active }
        return manager.active.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.ownerName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let active = filteredActive
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                DownloadsSectionHeader(horizontalMargin: horizontalMargin) {
                    HStack {
                        Text("Downloading")
                        Spacer()
                        Text(verbatim: "\(active.count)")
                            .monospacedDigit()
                    }
                }
                LibraryRowLayout {
                    ForEach(active) { item in
                        RowCardColumnWidthReader { column in
                            activeRow(item, columnWidth: column)
                        }
                        .padding(.horizontal, DownloadsView.gridHorizontalHalfGap)
                        .padding(.vertical, DownloadsView.gridVerticalHalfGap)
                    }
                }
                .padding(.horizontal, max(0, horizontalMargin - DownloadsView.gridHorizontalHalfGap))
                .padding(.vertical, -DownloadsView.gridVerticalHalfGap)
            }
        }
    }

    private func activeRow(
        _ item: DownloadManager.ActiveDownload,
        columnWidth: CGFloat?
    ) -> some View {
        let width = DownloadsView.coverWidth(
            columnWidth: columnWidth,
            isRegularWidth: sizeClass == .regular
        )
        let height = DownloadsView.coverHeight(for: width)
        return HStack(alignment: .top, spacing: RowGeometry.coverToTextSpacing) {
            DownloadsView.downloadRowCover(
                coverURL: item.coverURL,
                width: width,
                height: height,
                durationSeconds: item.durationSeconds > 0 ? item.durationSeconds : nil
            )

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .appFont(.libraryRowTitle)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.trailing, DownloadsView.trailingMenuTitleInset)

                if !item.ownerName.isEmpty {
                    Text(item.ownerName)
                        .appFont(.libraryRowMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                activeProgressContent(item)

                Spacer(minLength: 0)

                activeFooterRow(item)
            }
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        }
        .padding(AppSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardSurface(in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(alignment: .topTrailing) {
            DownloadsView.rowMenuButton {
                activeActions(item)
            }
        }
        .contentShape(
            .contextMenuPreview,
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
        .contextMenu {
            activeActions(item)
        }
    }

    @ViewBuilder
    private func activeProgressContent(_ item: DownloadManager.ActiveDownload) -> some View {
        switch item.phase {
        case .failed(let message):
            Button {
                onShowError(
                    DownloadsView.ActiveErrorPresentation(
                        downloadID: item.id,
                        message: message
                    )
                )
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .accessibilityHidden(true)
                    Text(verbatim: message)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                .appFont(.libraryRowMeta)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("View Details"))
        case .queued:
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .tint(.secondary)
                }
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "clock")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    metadataLine(item)
                }
            }
        case .paused:
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .tint(.secondary)
                }
                metadataLine(item)
            }
        default:
            if let fraction = item.fraction {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    ProgressView(value: fraction)
                        .tint(.biliAccent)
                    metadataLine(item)
                }
            } else {
                HStack(spacing: AppSpacing.xs) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.biliAccent)
                    metadataLine(item)
                }
            }
        }
    }

    @ViewBuilder
    private func activeFooterRow(_ item: DownloadManager.ActiveDownload) -> some View {
        if dynamicTypeSize >= .xxLarge {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                DownloadsView.qualityBadge(item.qualityLabel)
                activeActionButton(item)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: AppSpacing.s) {
                    DownloadsView.qualityBadge(item.qualityLabel)
                        .fixedSize()
                    Spacer(minLength: 0)
                    activeActionButton(item)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    DownloadsView.qualityBadge(item.qualityLabel)
                    activeActionButton(item)
                }
            }
        }
    }

    @ViewBuilder
    private func activeActionButton(_ item: DownloadManager.ActiveDownload) -> some View {
        let isFailed: Bool = if case .failed = item.phase { true } else { false }
        let isResumable = item.phase.isResumable
        let title: LocalizedStringKey = if isFailed {
            "Retry"
        } else if isResumable {
            "Resume"
        } else {
            "Pause"
        }
        let icon: String = if isFailed {
            "arrow.clockwise"
        } else if isResumable {
            "play.fill"
        } else {
            "pause.fill"
        }
        let accessibilityText: LocalizedStringKey = if isFailed {
            "Retry download"
        } else if isResumable {
            "Resume download"
        } else {
            "Pause download"
        }

        if isResumable {
            Button {
                manager.retry(id: item.id)
            } label: {
                Label(title, systemImage: icon)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .tint(.biliAccent)
            .accessibilityLabel(Text(accessibilityText))
        } else {
            Button {
                manager.pause(id: item.id)
            } label: {
                Label(title, systemImage: icon)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .tint(.biliAccent)
            .accessibilityLabel(Text(accessibilityText))
        }
    }

    private func metadataLine(_ item: DownloadManager.ActiveDownload) -> some View {
        let byteText = byteProgressText(item)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(downloadRowLeftSlot(fraction: item.fraction, phase: item.phase))
                    .monospacedDigit()
                Spacer(minLength: AppSpacing.xs)
                Text(downloadRowRightSlot(
                    fraction: item.fraction,
                    phase: item.phase,
                    formattedSpeed: formattedSpeed(item.speedBytesPerSecond)
                ))
                .monospacedDigit()
            }
            .appFont(.libraryRowFooter)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let byteText {
                Text(verbatim: byteText)
                    .appFont(.libraryRowFooter, monospacedDigit: true)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private func byteProgressText(_ item: DownloadManager.ActiveDownload) -> String? {
        let transferred = max(0, item.bytesTransferred)
        if let expected = item.expectedBytes, expected > 0 {
            let clamped = min(transferred, expected)
            return "\(DownloadsView.byteString(clamped)) / \(DownloadsView.byteString(expected))"
        }
        if transferred > 0 {
            return DownloadsView.byteString(transferred)
        }
        return nil
    }

    @ViewBuilder
    private func activeActions(_ item: DownloadManager.ActiveDownload) -> some View {
        switch item.phase {
        case .failed(let message):
            Button {
                manager.retry(id: item.id)
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .accessibilityLabel(Text("Retry download"))

            Button {
                onShowError(
                    DownloadsView.ActiveErrorPresentation(
                        downloadID: item.id,
                        message: message
                    )
                )
            } label: {
                Label("View Details", systemImage: "exclamationmark.circle")
            }
        case .paused:
            Button {
                manager.retry(id: item.id)
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
            .accessibilityLabel(Text("Resume download"))
        default:
            Button {
                manager.pause(id: item.id)
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .accessibilityLabel(Text("Pause download"))
        }

        Button(role: .destructive) {
            manager.cancel(id: item.id)
        } label: {
            Label("Cancel", systemImage: "xmark")
        }
        .accessibilityLabel(Text("Cancel"))
    }

    private func formattedSpeed(_ bytesPerSecond: Double?) -> String? {
        guard let value = bytesPerSecond, value.isFinite, value >= 0 else { return nil }
        let rounded = value.rounded()
        let readableBytes = rounded >= Double(Int64.max) ? Int64.max : Int64(rounded)
        return "\(DownloadsView.byteString(readableBytes))/s"
    }
}

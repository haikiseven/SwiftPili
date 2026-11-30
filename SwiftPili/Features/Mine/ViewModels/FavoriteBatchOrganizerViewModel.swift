import Foundation
import Observation

enum FavoriteBatchLimits {
    static let folderCapacity = 1000
    static let watchLaterLimit = 100
    static let defaultChunkSize = UserAPI.favoriteBatchChunkSize
    static let defaultThrottle: Duration = UserAPI.favoriteBatchThrottle
    static let defaultDeepScanThrottle: Duration = .milliseconds(80)
    static let deepScanPageSize = 20
    static let deepScanMaxPages = 100
    static let presetCounts: [Int] = [50, 100, 200, 500, 1000]
}

enum FavoriteBatchSortBasis: String, CaseIterable, Identifiable, Equatable, Sendable {
    case recentlyAdded
    case oldestAdded
    case mostViewed
    case newestPublished

    var id: String { rawValue }

    var apiOrderParam: String {
        switch self {
        case .recentlyAdded, .oldestAdded: "mtime"
        case .mostViewed: "view"
        case .newestPublished: "pubtime"
        }
    }

    var supportsFastIDChannel: Bool {
        self == .recentlyAdded || self == .oldestAdded
    }

    var label: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently Added First")
        case .oldestAdded: String(localized: "Oldest Added First")
        case .mostViewed: String(localized: "Most Viewed")
        case .newestPublished: String(localized: "Newest Published")
        }
    }
}

enum FavoriteBatchSliceRule: Equatable, Sendable {
    case first(Int)
    case last(Int)
    case range(start: Int, end: Int)
    case all

    func apply<T>(to items: [T]) -> [T] {
        guard !items.isEmpty else { return [] }
        switch self {
        case .all:
            return items
        case .first(let count):
            guard count > 0 else { return [] }
            return Array(items.prefix(count))
        case .last(let count):
            guard count > 0 else { return [] }
            return Array(items.suffix(count))
        case .range(let start, let end):
            guard end >= 1, start <= end else { return [] }
            let clampedStart = max(1, start)
            guard clampedStart <= items.count else { return [] }
            let clampedEnd = min(items.count, end)
            return Array(items[(clampedStart - 1) ..< clampedEnd])
        }
    }
}

enum FavoriteBatchDurationFilter: Equatable, Sendable {
    case any
    case underFiveMinutes
    case fiveToThirtyMinutes
    case overThirtyMinutes
    case custom(minMinutes: Int?, maxMinutes: Int?)

    var isActive: Bool {
        switch self {
        case .any:
            return false
        case .custom(let minMinutes, let maxMinutes):
            return minMinutes != nil || maxMinutes != nil
        case .underFiveMinutes, .fiveToThirtyMinutes, .overThirtyMinutes:
            return true
        }
    }

    func matches(durationSeconds: Int?) -> Bool {
        guard isActive else { return true }
        guard let seconds = durationSeconds, seconds >= 0 else { return false }
        switch self {
        case .any:
            return true
        case .underFiveMinutes:
            return seconds < 300
        case .fiveToThirtyMinutes:
            return seconds >= 300 && seconds <= 1800
        case .overThirtyMinutes:
            return seconds > 1800
        case .custom(let minMinutes, let maxMinutes):
            if let minMinutes {
                let minSeconds = max(0, minMinutes) * 60
                if seconds < minSeconds { return false }
            }
            if let maxMinutes {
                let maxSeconds = max(0, maxMinutes) * 60
                if seconds > maxSeconds { return false }
            }
            return true
        }
    }
}

enum FavoriteBatchAvailabilityFilter: String, CaseIterable, Identifiable, Equatable, Sendable {
    case all
    case playableOnly
    case invalidOnly

    var id: String { rawValue }

    var isActive: Bool {
        self != .all
    }

    var label: String {
        switch self {
        case .all: String(localized: "All Videos")
        case .playableOnly: String(localized: "Playable Only")
        case .invalidOnly: String(localized: "Invalid Only")
        }
    }
}

struct FavoriteBatchFilterRule: Equatable, Sendable {
    var sortBasis: FavoriteBatchSortBasis = .recentlyAdded
    var slice: FavoriteBatchSliceRule = .first(100)
    var tid: Int = 0
    var keyword: String = ""
    var duration: FavoriteBatchDurationFilter = .any
    var availability: FavoriteBatchAvailabilityFilter = .all

    var normalizedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasDeepFilters: Bool {
        tid > 0
            || !normalizedKeyword.isEmpty
            || duration.isActive
            || availability.isActive
    }

    func canUseFastIDChannel(wantsDetailedPreview: Bool) -> Bool {
        !wantsDetailedPreview
            && sortBasis.supportsFastIDChannel
            && !hasDeepFilters
    }
}

enum FavoriteBatchActionKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case moveToFolder
    case copyToFolder
    case removeFromCurrent
    case addToWatchLater

    var id: String { rawValue }

    var requiresDestination: Bool {
        self == .moveToFolder || self == .copyToFolder
    }

    var modifiesCurrentFolder: Bool {
        self == .moveToFolder || self == .removeFromCurrent
    }

    var requiresConfirmation: Bool {
        self == .removeFromCurrent
    }

    var title: String {
        switch self {
        case .moveToFolder: String(localized: "Move to Folder")
        case .copyToFolder: String(localized: "Copy to Folder")
        case .removeFromCurrent: String(localized: "Remove from Folder")
        case .addToWatchLater: String(localized: "Watch Later")
        }
    }

    var systemImage: String {
        switch self {
        case .moveToFolder: "folder"
        case .copyToFolder: "doc.on.doc"
        case .removeFromCurrent: "trash"
        case .addToWatchLater: "clock"
        }
    }
}

enum FavoriteBatchDestinationSpec: Equatable, Sendable {
    case existingFolder(
        id: Int,
        title: String,
        existingCount: Int,
        isPrivate: Bool
    )
    case createNewFolder(
        title: String,
        intro: String,
        isPrivate: Bool
    )

    var baseTitle: String {
        switch self {
        case .existingFolder(_, let title, _, _): title
        case .createNewFolder(let title, _, _): title
        }
    }

    var intro: String {
        switch self {
        case .existingFolder: ""
        case .createNewFolder(_, let intro, _): intro
        }
    }

    var isPrivate: Bool {
        switch self {
        case .existingFolder(_, _, _, let isPrivate): isPrivate
        case .createNewFolder(_, _, let isPrivate): isPrivate
        }
    }
}

struct FavoriteBatchCandidate: Identifiable, Equatable, Sendable {
    let aid: Int
    let type: Int
    let bvid: String?
    let title: String?
    let upperName: String?
    let cover: String?
    let duration: Int?
    let playCount: Int?
    let danmakuCount: Int?
    let isPlayable: Bool?

    var id: String { resourceKey }
    var resourceKey: String { "\(type):\(aid)" }
    var isVideo: Bool { type == 2 && aid > 0 }
    var isKnownUnavailable: Bool { isPlayable == false }
    var isEligibleForTransfer: Bool { isVideo && (isPlayable ?? true) }

    init(
        aid: Int,
        type: Int = 2,
        bvid: String? = nil,
        title: String? = nil,
        upperName: String? = nil,
        cover: String? = nil,
        duration: Int? = nil,
        playCount: Int? = nil,
        danmakuCount: Int? = nil,
        isPlayable: Bool? = nil
    ) {
        self.aid = aid
        self.type = type
        self.bvid = bvid
        self.title = title
        self.upperName = upperName
        self.cover = cover
        self.duration = duration
        self.playCount = playCount
        self.danmakuCount = danmakuCount
        self.isPlayable = isPlayable
    }

    init(brief: FavoriteResourceBrief) {
        self.init(
            aid: brief.id,
            type: brief.type,
            bvid: brief.bvid,
            title: nil,
            upperName: nil,
            cover: nil,
            duration: nil,
            playCount: nil,
            danmakuCount: nil,
            isPlayable: nil
        )
    }

    init(media: FavoriteContentResult.FavoriteMedia) {
        self.init(
            aid: media.id,
            type: media.type ?? -1,
            bvid: media.bvid,
            title: media.title,
            upperName: media.upper?.name,
            cover: media.cover,
            duration: media.duration,
            playCount: media.cntInfo?.play,
            danmakuCount: media.cntInfo?.danmaku,
            isPlayable: media.isPlayableVideo
        )
    }
}

struct FavoriteBatchSelectionSummary: Equatable, Sendable {
    let matchedCandidates: [FavoriteBatchCandidate]
    let activeCandidates: [FavoriteBatchCandidate]
    let executableCandidates: [FavoriteBatchCandidate]
    let skippedUnavailableCount: Int
    let truncatedWatchLaterCount: Int

    var excludedCount: Int {
        max(0, matchedCandidates.count - activeCandidates.count)
    }

    static let empty = FavoriteBatchSelectionSummary(
        matchedCandidates: [],
        activeCandidates: [],
        executableCandidates: [],
        skippedUnavailableCount: 0,
        truncatedWatchLaterCount: 0
    )
}

enum FavoriteBatchRuleEngine {
    static func evaluate(
        candidates: [FavoriteBatchCandidate],
        rule: FavoriteBatchFilterRule,
        action: FavoriteBatchActionKind,
        excludedResourceKeys: Set<String> = [],
        isFastChannel: Bool = false
    ) -> FavoriteBatchSelectionSummary {
        guard !candidates.isEmpty else { return .empty }

        let ordered: [FavoriteBatchCandidate] = if rule.sortBasis == .oldestAdded {
            Array(candidates.reversed())
        } else {
            candidates
        }

        let keyword = rule.normalizedKeyword
        let filtered: [FavoriteBatchCandidate]
        if isFastChannel {
            filtered = ordered.filter { $0.aid > 0 }
        } else {
            filtered = ordered.filter { candidate in
                guard candidate.aid > 0 else { return false }
                if !keyword.isEmpty {
                    let titleHit = candidate.title?.localizedCaseInsensitiveContains(keyword) ?? false
                    let upperHit = candidate.upperName?.localizedCaseInsensitiveContains(keyword) ?? false
                    guard titleHit || upperHit else { return false }
                }
                guard rule.duration.matches(durationSeconds: candidate.duration) else { return false }
                switch rule.availability {
                case .all:
                    return true
                case .playableOnly:
                    return candidate.isVideo && candidate.isPlayable == true
                case .invalidOnly:
                    return candidate.isVideo && candidate.isPlayable == false
                }
            }
        }

        let matched = rule.slice.apply(to: filtered)
        let active = matched.filter { !excludedResourceKeys.contains($0.resourceKey) }

        let executable: [FavoriteBatchCandidate]
        let skippedUnavailableCount: Int
        let truncatedWatchLaterCount: Int

        switch action {
        case .moveToFolder, .copyToFolder:
            let eligible = active.filter(\.isEligibleForTransfer)
            skippedUnavailableCount = active.count - eligible.count
            executable = eligible
            truncatedWatchLaterCount = 0
        case .removeFromCurrent:
            let eligible = active.filter(\.isVideo)
            skippedUnavailableCount = active.count - eligible.count
            executable = eligible
            truncatedWatchLaterCount = 0
        case .addToWatchLater:
            let eligible = active.filter(\.isEligibleForTransfer)
            skippedUnavailableCount = active.count - eligible.count
            let capped = Array(eligible.prefix(FavoriteBatchLimits.watchLaterLimit))
            executable = capped
            truncatedWatchLaterCount = max(0, eligible.count - capped.count)
        }

        return FavoriteBatchSelectionSummary(
            matchedCandidates: matched,
            activeCandidates: active,
            executableCandidates: executable,
            skippedUnavailableCount: skippedUnavailableCount,
            truncatedWatchLaterCount: truncatedWatchLaterCount
        )
    }
}

struct FavoriteBatchVolumeSegment: Equatable, Sendable, Identifiable {
    enum Target: Equatable, Sendable {
        case existingFolder(id: Int, title: String, isPrivate: Bool)
        case newFolder(title: String, intro: String, isPrivate: Bool)

        var title: String {
            switch self {
            case .existingFolder(_, let title, _): title
            case .newFolder(let title, _, _): title
            }
        }

        var isPrivate: Bool {
            switch self {
            case .existingFolder(_, _, let isPrivate): isPrivate
            case .newFolder(_, _, let isPrivate): isPrivate
            }
        }

        var isNewFolder: Bool {
            if case .newFolder = self { return true }
            return false
        }
    }

    let volumeIndex: Int
    let target: Target
    let aids: [Int]

    var id: Int { volumeIndex }
    var count: Int { aids.count }
}

struct FavoriteBatchVolumePlan: Equatable, Sendable {
    let segments: [FavoriteBatchVolumeSegment]
    let droppedOverflowCount: Int

    var totalPlannedCount: Int {
        segments.reduce(0) { $0 + $1.count }
    }

    var newFoldersToCreateCount: Int {
        segments.filter(\.target.isNewFolder).count
    }

    var overflowFolderTitles: [String] {
        segments.filter { $0.volumeIndex > 1 }.map(\.target.title)
    }
}

enum FavoriteBatchVolumePlanner {
    static func volumeTitle(base: String, index: Int) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = trimmed.isEmpty ? String(localized: "Favorites") : trimmed
        guard index > 1 else { return resolvedBase }
        return "\(resolvedBase) \(index)"
    }

    static func defaultArchiveFolderTitle(
        sourceTitle: String,
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 2026
        let month = components.month ?? 1
        let day = components.day ?? 1
        let dateString = String(format: "%04d-%02d-%02d", year, month, day)
        let trimmedSource = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmedSource.isEmpty ? String(localized: "Favorites") : trimmedSource
        return String(format: String(localized: "%@ Archive %@"), base, dateString)
    }

    static func plan(
        aids: [Int],
        destination: FavoriteBatchDestinationSpec,
        autoSplitOverflow: Bool = true,
        capacity: Int = FavoriteBatchLimits.folderCapacity
    ) -> FavoriteBatchVolumePlan {
        let normalizedCapacity = max(1, capacity)
        let validAIDs = deduplicatedPositiveAIDs(aids)
        guard !validAIDs.isEmpty else {
            return FavoriteBatchVolumePlan(segments: [], droppedOverflowCount: 0)
        }

        var segments: [FavoriteBatchVolumeSegment] = []
        var cursor = 0

        switch destination {
        case .existingFolder(let id, let title, let existingCount, let isPrivate):
            let remaining = max(0, normalizedCapacity - max(0, existingCount))
            let firstCount = min(validAIDs.count, remaining)
            if firstCount > 0 {
                let firstSlice = Array(validAIDs[0 ..< firstCount])
                segments.append(
                    FavoriteBatchVolumeSegment(
                        volumeIndex: 1,
                        target: .existingFolder(id: id, title: title, isPrivate: isPrivate),
                        aids: firstSlice
                    )
                )
                cursor = firstCount
            }
            if cursor < validAIDs.count {
                guard autoSplitOverflow else {
                    return FavoriteBatchVolumePlan(
                        segments: segments,
                        droppedOverflowCount: validAIDs.count - cursor
                    )
                }
                var nextVolume = 2
                while cursor < validAIDs.count {
                    let end = min(cursor + normalizedCapacity, validAIDs.count)
                    let slice = Array(validAIDs[cursor ..< end])
                    segments.append(
                        FavoriteBatchVolumeSegment(
                            volumeIndex: nextVolume,
                            target: .newFolder(
                                title: volumeTitle(base: title, index: nextVolume),
                                intro: "",
                                isPrivate: isPrivate
                            ),
                            aids: slice
                        )
                    )
                    cursor = end
                    nextVolume += 1
                }
            }

        case .createNewFolder(let title, let intro, let isPrivate):
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                return FavoriteBatchVolumePlan(segments: [], droppedOverflowCount: validAIDs.count)
            }
            let firstCount = min(validAIDs.count, normalizedCapacity)
            segments.append(
                FavoriteBatchVolumeSegment(
                    volumeIndex: 1,
                    target: .newFolder(title: trimmedTitle, intro: trimmedIntro, isPrivate: isPrivate),
                    aids: Array(validAIDs[0 ..< firstCount])
                )
            )
            cursor = firstCount

            if cursor < validAIDs.count {
                guard autoSplitOverflow else {
                    return FavoriteBatchVolumePlan(
                        segments: segments,
                        droppedOverflowCount: validAIDs.count - cursor
                    )
                }
                var nextVolume = 2
                while cursor < validAIDs.count {
                    let end = min(cursor + normalizedCapacity, validAIDs.count)
                    let slice = Array(validAIDs[cursor ..< end])
                    segments.append(
                        FavoriteBatchVolumeSegment(
                            volumeIndex: nextVolume,
                            target: .newFolder(
                                title: volumeTitle(base: trimmedTitle, index: nextVolume),
                                intro: trimmedIntro,
                                isPrivate: isPrivate
                            ),
                            aids: slice
                        )
                    )
                    cursor = end
                    nextVolume += 1
                }
            }
        }

        return FavoriteBatchVolumePlan(segments: segments, droppedOverflowCount: 0)
    }

    private static func deduplicatedPositiveAIDs(_ aids: [Int]) -> [Int] {
        var seen = Set<Int>()
        var result: [Int] = []
        result.reserveCapacity(aids.count)
        for aid in aids where aid > 0 {
            if seen.insert(aid).inserted {
                result.append(aid)
            }
        }
        return result
    }
}

@MainActor
@Observable
final class FavoriteBatchOrganizerViewModel {
    enum DestinationMode: String, CaseIterable, Identifiable, Sendable {
        case existing
        case createNew

        var id: String { rawValue }

        var label: String {
            switch self {
            case .existing: String(localized: "Existing Folder")
            case .createNew: String(localized: "New Folder")
            }
        }
    }

    enum ScanState: Equatable, Sendable {
        case idle
        case scanningFast
        case scanningDeep(currentPage: Int, scannedCount: Int)
        case ready(usedFastChannel: Bool, totalScanned: Int)
        case cancelled
        case failed(String)
    }

    struct ExecutionOutcome: Equatable, Sendable {
        let action: FavoriteBatchActionKind
        let completedCount: Int
        let totalCount: Int
        let stoppedEarly: Bool
        let createdFolderTitles: [String]
        let targetFolderTitles: [String]
    }

    enum ExecutionPhase: Equatable, Sendable {
        case idle
        case running(
            completedCount: Int,
            totalCount: Int,
            currentTargetTitle: String?,
            completedBatches: Int,
            totalBatches: Int,
            stoppingAfterCurrentBatch: Bool
        )
        case finished(ExecutionOutcome)
        case failed(message: String, completedCount: Int, totalCount: Int)
    }

    struct Dependencies: Sendable {
        let fetchResourceIDs: @Sendable (Int) async throws -> [FavoriteResourceBrief]
        let fetchContentPage: @Sendable (Int, Int, Int, String?, String, Int) async throws -> FavoriteContentResult
        let fetchFolders: @Sendable (Int) async throws -> [FavoriteFolderResult.FavoriteFolder]
        let createFolder: @Sendable (String, String, Bool) async throws -> FavoriteFolderResult.FavoriteFolder
        let transferChunk: @Sendable ([Int], Int, Int, Int, UserAPI.FavoriteTransfer) async throws -> Void
        let removeChunk: @Sendable ([Int], Int) async throws -> Void
        let addToWatchLater: @Sendable (Int) async throws -> Void
        let chunkSize: Int
        let throttle: Duration
        let deepScanThrottle: Duration
        let folderCapacity: Int

        init(
            fetchResourceIDs: @escaping @Sendable (Int) async throws -> [FavoriteResourceBrief],
            fetchContentPage: @escaping @Sendable (Int, Int, Int, String?, String, Int) async throws -> FavoriteContentResult,
            fetchFolders: @escaping @Sendable (Int) async throws -> [FavoriteFolderResult.FavoriteFolder],
            createFolder: @escaping @Sendable (String, String, Bool) async throws -> FavoriteFolderResult.FavoriteFolder,
            transferChunk: @escaping @Sendable ([Int], Int, Int, Int, UserAPI.FavoriteTransfer) async throws -> Void,
            removeChunk: @escaping @Sendable ([Int], Int) async throws -> Void,
            addToWatchLater: @escaping @Sendable (Int) async throws -> Void,
            chunkSize: Int = FavoriteBatchLimits.defaultChunkSize,
            throttle: Duration = FavoriteBatchLimits.defaultThrottle,
            deepScanThrottle: Duration = FavoriteBatchLimits.defaultDeepScanThrottle,
            folderCapacity: Int = FavoriteBatchLimits.folderCapacity
        ) {
            self.fetchResourceIDs = fetchResourceIDs
            self.fetchContentPage = fetchContentPage
            self.fetchFolders = fetchFolders
            self.createFolder = createFolder
            self.transferChunk = transferChunk
            self.removeChunk = removeChunk
            self.addToWatchLater = addToWatchLater
            self.chunkSize = max(1, chunkSize)
            self.throttle = throttle
            self.deepScanThrottle = deepScanThrottle
            self.folderCapacity = max(1, folderCapacity)
        }

        static var live: Dependencies {
            Dependencies(
                fetchResourceIDs: { mediaID in
                    try await UserAPI.getFavoriteResourceIDs(mediaId: mediaID)
                },
                fetchContentPage: { mediaID, pn, ps, keyword, order, tid in
                    try await UserAPI.getFavoriteContent(
                        mediaId: mediaID,
                        pn: pn,
                        ps: ps,
                        keyword: keyword,
                        order: order,
                        tid: tid
                    )
                },
                fetchFolders: { mid in
                    try await UserAPI.getFavorites(mid: mid).list ?? []
                },
                createFolder: { title, intro, isPrivate in
                    try await UserAPI.createFavoriteFolderReturningFolder(
                        title: title,
                        intro: intro,
                        isPrivate: isPrivate
                    )
                },
                transferChunk: { aids, sourceMediaID, targetMediaID, sourceOwnerMid, operation in
                    try await UserAPI.batchTransferFavoriteResources(
                        aids: aids,
                        sourceMediaId: sourceMediaID,
                        targetMediaId: targetMediaID,
                        sourceOwnerMid: sourceOwnerMid,
                        operation: operation
                    )
                },
                removeChunk: { aids, mediaID in
                    try await UserAPI.batchRemoveFavoriteResources(aids: aids, mediaId: mediaID)
                },
                addToWatchLater: { aid in
                    _ = try await UserAPI.addToWatchLater(aid: aid)
                }
            )
        }
    }

    private struct DeepScanKey: Equatable {
        let orderParam: String
        let tid: Int
        let keyword: String
    }

    let sourceMediaID: Int
    let sourceTitle: String
    let sourceOwnerMid: Int
    let accountID: String
    let partitions: [FavoritePartitionCount]
    let reportedTotalCount: Int?

    var rule = FavoriteBatchFilterRule()
    var action: FavoriteBatchActionKind = .moveToFolder
    var destinationMode: DestinationMode = .createNew
    var selectedExistingFolderID: Int?
    var newFolderTitle: String
    var newFolderIntro: String = ""
    var newFolderIsPrivate: Bool = false
    var autoSplitOverflow: Bool = true
    var wantsDetailedPreview: Bool = false
    var excludedResourceKeys: Set<String> = []

    private(set) var availableFolders: [FavoriteFolderResult.FavoriteFolder] = []
    private(set) var isLoadingFolders = false
    private(set) var foldersError: String?

    private(set) var scanState: ScanState = .idle
    private(set) var scannedCandidates: [FavoriteBatchCandidate] = []
    private(set) var lastScanChannelWasFast: Bool = false

    private(set) var executionPhase: ExecutionPhase = .idle

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private let onDidCompleteMutation: (@MainActor (ExecutionOutcome) async -> Void)?
    @ObservationIgnored private var fastSnapshotCache: [FavoriteBatchCandidate]?
    @ObservationIgnored private var deepSnapshotCacheKey: DeepScanKey?
    @ObservationIgnored private var deepSnapshotCache: [FavoriteBatchCandidate]?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration: UInt64 = 0
    @ObservationIgnored private var executionTask: Task<Void, Never>?
    @ObservationIgnored private var stopRequested = false

    init(
        sourceMediaID: Int,
        sourceTitle: String,
        sourceOwnerMid: Int,
        accountID: String,
        partitions: [FavoritePartitionCount] = [],
        reportedTotalCount: Int? = nil,
        dependencies: Dependencies = .live,
        now: Date = Date(),
        onDidCompleteMutation: (@MainActor (ExecutionOutcome) async -> Void)? = nil
    ) {
        self.sourceMediaID = sourceMediaID
        self.sourceTitle = sourceTitle
        self.sourceOwnerMid = sourceOwnerMid
        self.accountID = accountID
        self.partitions = partitions
        self.reportedTotalCount = reportedTotalCount
        self.dependencies = dependencies
        self.onDidCompleteMutation = onDidCompleteMutation
        self.newFolderTitle = FavoriteBatchVolumePlanner.defaultArchiveFolderTitle(
            sourceTitle: sourceTitle,
            date: now
        )
    }

    var isScanning: Bool {
        switch scanState {
        case .scanningFast, .scanningDeep: true
        default: false
        }
    }

    var isExecuting: Bool {
        if case .running = executionPhase { return true }
        return false
    }

    var isScanReady: Bool {
        if case .ready = scanState { return true }
        return false
    }

    var shouldUseFastChannel: Bool {
        rule.canUseFastIDChannel(wantsDetailedPreview: wantsDetailedPreview)
    }

    var summary: FavoriteBatchSelectionSummary {
        guard isScanReady else { return .empty }
        return FavoriteBatchRuleEngine.evaluate(
            candidates: scannedCandidates,
            rule: rule,
            action: action,
            excludedResourceKeys: excludedResourceKeys,
            isFastChannel: lastScanChannelWasFast
        )
    }

    var selectedExistingFolder: FavoriteFolderResult.FavoriteFolder? {
        guard let selectedExistingFolderID else { return nil }
        return availableFolders.first { $0.id == selectedExistingFolderID }
    }

    var resolvedDestination: FavoriteBatchDestinationSpec? {
        guard action.requiresDestination else { return nil }
        switch destinationMode {
        case .existing:
            guard let folder = selectedExistingFolder else { return nil }
            return .existingFolder(
                id: folder.id,
                title: folder.title,
                existingCount: folder.mediaCount ?? 0,
                isPrivate: folder.isPrivate
            )
        case .createNew:
            let trimmed = newFolderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .createNewFolder(
                title: trimmed,
                intro: newFolderIntro.trimmingCharacters(in: .whitespacesAndNewlines),
                isPrivate: newFolderIsPrivate
            )
        }
    }

    var volumePlan: FavoriteBatchVolumePlan? {
        guard action.requiresDestination, let destination = resolvedDestination else { return nil }
        let aids = summary.executableCandidates.map(\.aid)
        return FavoriteBatchVolumePlanner.plan(
            aids: aids,
            destination: destination,
            autoSplitOverflow: autoSplitOverflow,
            capacity: dependencies.folderCapacity
        )
    }

    var effectiveExecutionCount: Int {
        guard isScanReady else { return 0 }
        if action.requiresDestination {
            return volumePlan?.totalPlannedCount ?? 0
        }
        return summary.executableCandidates.count
    }

    var canStartExecution: Bool {
        guard isScanReady, !isExecuting, effectiveExecutionCount > 0 else { return false }
        if action.requiresDestination {
            return resolvedDestination != nil
        }
        return true
    }

    func prepareInitialData() async {
        async let foldersTask: Void = loadFoldersIfNeeded()
        await scanIfNeeded(forceReload: false)
        await foldersTask
    }

    func loadFoldersIfNeeded(force: Bool = false) async {
        guard !isLoadingFolders else { return }
        guard force || availableFolders.isEmpty else { return }
        guard let mid = Int(accountID), mid > 0 else { return }
        isLoadingFolders = true
        foldersError = nil
        defer { isLoadingFolders = false }
        do {
            let fetched = try await dependencies.fetchFolders(mid)
            guard !Task.isCancelled else { return }
            availableFolders = fetched.filter { $0.id > 0 && $0.id != sourceMediaID }
            if selectedExistingFolderID == nil || !availableFolders.contains(where: { $0.id == selectedExistingFolderID }) {
                selectedExistingFolderID = availableFolders.first?.id
            }
        } catch {
            guard !isCancellation(error) else { return }
            foldersError = error.localizedDescription
        }
    }

    func toggleExclusion(for resourceKey: String) {
        if excludedResourceKeys.contains(resourceKey) {
            excludedResourceKeys.remove(resourceKey)
        } else {
            excludedResourceKeys.insert(resourceKey)
        }
    }

    func clearExclusions() {
        excludedResourceKeys.removeAll()
    }

    func enableDetailedPreviewAndScan() async {
        wantsDetailedPreview = true
        await scanIfNeeded(forceReload: false)
    }

    func triggerScan(forceReload: Bool = false) {
        scanTask?.cancel()
        let generation = nextScanGeneration()
        scanTask = Task { [weak self] in
            guard let self else { return }
            await self.performScan(generation: generation, forceReload: forceReload)
        }
    }

    func scanIfNeeded(forceReload: Bool = false) async {
        scanTask?.cancel()
        let generation = nextScanGeneration()
        await performScan(generation: generation, forceReload: forceReload)
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        _ = nextScanGeneration()
        if isScanning {
            scanState = .cancelled
        }
    }

    func startExecution() {
        guard canStartExecution else { return }
        stopRequested = false
        executionTask?.cancel()
        executionTask = Task { [weak self] in
            guard let self else { return }
            await self.runExecution()
        }
    }

    func executeAndAwait() async {
        guard canStartExecution else { return }
        stopRequested = false
        await runExecution()
    }

    func stopAfterCurrentBatch() {
        guard case .running(
            let completedCount,
            let totalCount,
            let currentTargetTitle,
            let completedBatches,
            let totalBatches,
            _
        ) = executionPhase else { return }
        stopRequested = true
        executionPhase = .running(
            completedCount: completedCount,
            totalCount: totalCount,
            currentTargetTitle: currentTargetTitle,
            completedBatches: completedBatches,
            totalBatches: totalBatches,
            stoppingAfterCurrentBatch: true
        )
    }

    func resetExecutionState() {
        guard !isExecuting else { return }
        executionPhase = .idle
    }

    func cancelAllWork() {
        scanTask?.cancel()
        scanTask = nil
        stopRequested = true
        executionTask?.cancel()
        executionTask = nil
    }

    private func nextScanGeneration() -> UInt64 {
        scanGeneration &+= 1
        return scanGeneration
    }

    private func performScan(generation: UInt64, forceReload: Bool) async {
        if forceReload {
            fastSnapshotCache = nil
            deepSnapshotCache = nil
            deepSnapshotCacheKey = nil
        }

        let useFast = shouldUseFastChannel
        if useFast {
            if let cached = fastSnapshotCache, !forceReload {
                guard scanGeneration == generation else { return }
                scannedCandidates = cached
                lastScanChannelWasFast = true
                scanState = .ready(usedFastChannel: true, totalScanned: cached.count)
                return
            }
            scanState = .scanningFast
            do {
                let briefs = try await dependencies.fetchResourceIDs(sourceMediaID)
                guard !Task.isCancelled, scanGeneration == generation else { return }
                let candidates = briefs.map(FavoriteBatchCandidate.init(brief:))
                fastSnapshotCache = candidates
                scannedCandidates = candidates
                lastScanChannelWasFast = true
                scanState = .ready(usedFastChannel: true, totalScanned: candidates.count)
            } catch {
                guard scanGeneration == generation else { return }
                if Task.isCancelled || isCancellation(error) {
                    scanState = .cancelled
                } else {
                    scanState = .failed(error.localizedDescription)
                }
            }
            return
        }

        let key = DeepScanKey(
            orderParam: rule.sortBasis.apiOrderParam,
            tid: rule.tid,
            keyword: rule.normalizedKeyword
        )
        if !forceReload, deepSnapshotCacheKey == key, let cached = deepSnapshotCache {
            guard scanGeneration == generation else { return }
            scannedCandidates = cached
            lastScanChannelWasFast = false
            scanState = .ready(usedFastChannel: false, totalScanned: cached.count)
            return
        }

        var collected: [FavoriteBatchCandidate] = []
        var seenKeys = Set<String>()
        var currentPage = 1

        while currentPage <= FavoriteBatchLimits.deepScanMaxPages {
            if Task.isCancelled || scanGeneration != generation {
                if scanGeneration == generation {
                    scanState = .cancelled
                }
                return
            }
            scanState = .scanningDeep(currentPage: currentPage, scannedCount: collected.count)
            do {
                let result = try await dependencies.fetchContentPage(
                    sourceMediaID,
                    currentPage,
                    FavoriteBatchLimits.deepScanPageSize,
                    key.keyword.isEmpty ? nil : key.keyword,
                    key.orderParam,
                    key.tid
                )
                guard !Task.isCancelled, scanGeneration == generation else {
                    if scanGeneration == generation {
                        scanState = .cancelled
                    }
                    return
                }
                let incoming = result.medias ?? []
                for media in incoming {
                    let candidate = FavoriteBatchCandidate(media: media)
                    if seenKeys.insert(candidate.resourceKey).inserted {
                        collected.append(candidate)
                    }
                }
                let hasMore = result.hasMore ?? false
                if !hasMore || incoming.isEmpty {
                    break
                }
                currentPage += 1
                if dependencies.deepScanThrottle > .zero {
                    try? await Task.sleep(for: dependencies.deepScanThrottle)
                }
            } catch {
                guard scanGeneration == generation else { return }
                if Task.isCancelled || isCancellation(error) {
                    scanState = .cancelled
                } else {
                    scanState = .failed(error.localizedDescription)
                }
                return
            }
        }

        guard !Task.isCancelled, scanGeneration == generation else { return }
        deepSnapshotCacheKey = key
        deepSnapshotCache = collected
        scannedCandidates = collected
        lastScanChannelWasFast = false
        scanState = .ready(usedFastChannel: false, totalScanned: collected.count)
    }

    private func runExecution() async {
        let currentAction = action
        let chunkSize = dependencies.chunkSize
        let throttle = dependencies.throttle

        switch currentAction {
        case .moveToFolder, .copyToFolder:
            guard let plan = volumePlan, plan.totalPlannedCount > 0 else { return }
            let operation: UserAPI.FavoriteTransfer = currentAction == .moveToFolder ? .move : .copy
            await executeTransferPlan(
                plan,
                action: currentAction,
                operation: operation,
                chunkSize: chunkSize,
                throttle: throttle
            )

        case .removeFromCurrent:
            let aids = summary.executableCandidates.map(\.aid)
            await executeRemove(aids: aids, chunkSize: chunkSize, throttle: throttle)

        case .addToWatchLater:
            let aids = summary.executableCandidates.map(\.aid)
            await executeAddToWatchLater(aids: aids, throttle: throttle)
        }
    }

    private func executeTransferPlan(
        _ plan: FavoriteBatchVolumePlan,
        action: FavoriteBatchActionKind,
        operation: UserAPI.FavoriteTransfer,
        chunkSize: Int,
        throttle: Duration
    ) async {
        let segmentedChunks: [(segment: FavoriteBatchVolumeSegment, chunks: [[Int]])] = plan.segments.map { segment in
            (segment, UserAPI.chunkFavoriteAIDs(segment.aids, chunkSize: chunkSize))
        }
        let totalCount = plan.totalPlannedCount
        let totalBatches = segmentedChunks.reduce(0) { $0 + $1.chunks.count }
        guard totalCount > 0, totalBatches > 0 else { return }

        var completedCount = 0
        var completedBatches = 0
        var createdFolderTitles: [String] = []
        var targetFolderTitles: [String] = []
        var stoppedEarly = false

        executionPhase = .running(
            completedCount: 0,
            totalCount: totalCount,
            currentTargetTitle: segmentedChunks.first?.segment.target.title,
            completedBatches: 0,
            totalBatches: totalBatches,
            stoppingAfterCurrentBatch: false
        )

        do {
            outerLoop: for entry in segmentedChunks {
                if stopRequested || Task.isCancelled {
                    stoppedEarly = true
                    break outerLoop
                }
                let targetID: Int
                let targetTitle: String
                switch entry.segment.target {
                case .existingFolder(let id, let title, _):
                    targetID = id
                    targetTitle = title
                case .newFolder(let title, let intro, let isPrivate):
                    executionPhase = .running(
                        completedCount: completedCount,
                        totalCount: totalCount,
                        currentTargetTitle: title,
                        completedBatches: completedBatches,
                        totalBatches: totalBatches,
                        stoppingAfterCurrentBatch: stopRequested
                    )
                    let created = try await dependencies.createFolder(title, intro, isPrivate)
                    targetID = created.id
                    targetTitle = created.title
                    createdFolderTitles.append(created.title)
                    if !availableFolders.contains(where: { $0.id == created.id }) {
                        availableFolders.append(created)
                    }
                }
                targetFolderTitles.append(targetTitle)

                for chunk in entry.chunks {
                    if stopRequested || Task.isCancelled {
                        stoppedEarly = true
                        break outerLoop
                    }
                    executionPhase = .running(
                        completedCount: completedCount,
                        totalCount: totalCount,
                        currentTargetTitle: targetTitle,
                        completedBatches: completedBatches,
                        totalBatches: totalBatches,
                        stoppingAfterCurrentBatch: stopRequested
                    )
                    try await dependencies.transferChunk(
                        chunk,
                        sourceMediaID,
                        targetID,
                        sourceOwnerMid,
                        operation
                    )
                    completedCount += chunk.count
                    completedBatches += 1
                    executionPhase = .running(
                        completedCount: completedCount,
                        totalCount: totalCount,
                        currentTargetTitle: targetTitle,
                        completedBatches: completedBatches,
                        totalBatches: totalBatches,
                        stoppingAfterCurrentBatch: stopRequested
                    )
                    if completedBatches < totalBatches {
                        if stopRequested || Task.isCancelled {
                            stoppedEarly = true
                            break outerLoop
                        }
                        if throttle > .zero {
                            try? await Task.sleep(for: throttle)
                        }
                    }
                }
            }

            let outcome = ExecutionOutcome(
                action: action,
                completedCount: completedCount,
                totalCount: totalCount,
                stoppedEarly: stoppedEarly,
                createdFolderTitles: createdFolderTitles,
                targetFolderTitles: targetFolderTitles
            )
            await finishExecution(outcome: outcome)
        } catch {
            await failExecution(
                error: error,
                action: action,
                completedCount: completedCount,
                totalCount: totalCount,
                createdFolderTitles: createdFolderTitles,
                targetFolderTitles: targetFolderTitles
            )
        }
    }

    private func executeRemove(
        aids: [Int],
        chunkSize: Int,
        throttle: Duration
    ) async {
        let chunks = UserAPI.chunkFavoriteAIDs(aids, chunkSize: chunkSize)
        let totalCount = chunks.reduce(0) { $0 + $1.count }
        let totalBatches = chunks.count
        guard totalCount > 0, totalBatches > 0 else { return }

        var completedCount = 0
        var completedBatches = 0
        var stoppedEarly = false

        executionPhase = .running(
            completedCount: 0,
            totalCount: totalCount,
            currentTargetTitle: sourceTitle,
            completedBatches: 0,
            totalBatches: totalBatches,
            stoppingAfterCurrentBatch: false
        )

        do {
            for chunk in chunks {
                if stopRequested || Task.isCancelled {
                    stoppedEarly = true
                    break
                }
                try await dependencies.removeChunk(chunk, sourceMediaID)
                completedCount += chunk.count
                completedBatches += 1
                executionPhase = .running(
                    completedCount: completedCount,
                    totalCount: totalCount,
                    currentTargetTitle: sourceTitle,
                    completedBatches: completedBatches,
                    totalBatches: totalBatches,
                    stoppingAfterCurrentBatch: stopRequested
                )
                if completedBatches < totalBatches {
                    if stopRequested || Task.isCancelled {
                        stoppedEarly = true
                        break
                    }
                    if throttle > .zero {
                        try? await Task.sleep(for: throttle)
                    }
                }
            }

            let outcome = ExecutionOutcome(
                action: .removeFromCurrent,
                completedCount: completedCount,
                totalCount: totalCount,
                stoppedEarly: stoppedEarly,
                createdFolderTitles: [],
                targetFolderTitles: []
            )
            await finishExecution(outcome: outcome)
        } catch {
            await failExecution(
                error: error,
                action: .removeFromCurrent,
                completedCount: completedCount,
                totalCount: totalCount,
                createdFolderTitles: [],
                targetFolderTitles: []
            )
        }
    }

    private func executeAddToWatchLater(
        aids: [Int],
        throttle: Duration
    ) async {
        let validAIDs = UserAPI.chunkFavoriteAIDs(aids, chunkSize: FavoriteBatchLimits.watchLaterLimit).first ?? []
        let totalCount = validAIDs.count
        guard totalCount > 0 else { return }

        var completedCount = 0
        var stoppedEarly = false

        executionPhase = .running(
            completedCount: 0,
            totalCount: totalCount,
            currentTargetTitle: String(localized: "Watch Later"),
            completedBatches: 0,
            totalBatches: totalCount,
            stoppingAfterCurrentBatch: false
        )

        do {
            for aid in validAIDs {
                if stopRequested || Task.isCancelled {
                    stoppedEarly = true
                    break
                }
                try await dependencies.addToWatchLater(aid)
                completedCount += 1
                executionPhase = .running(
                    completedCount: completedCount,
                    totalCount: totalCount,
                    currentTargetTitle: String(localized: "Watch Later"),
                    completedBatches: completedCount,
                    totalBatches: totalCount,
                    stoppingAfterCurrentBatch: stopRequested
                )
                if completedCount < totalCount {
                    if stopRequested || Task.isCancelled {
                        stoppedEarly = true
                        break
                    }
                    if throttle > .zero {
                        try? await Task.sleep(for: throttle)
                    }
                }
            }

            let outcome = ExecutionOutcome(
                action: .addToWatchLater,
                completedCount: completedCount,
                totalCount: totalCount,
                stoppedEarly: stoppedEarly,
                createdFolderTitles: [],
                targetFolderTitles: [String(localized: "Watch Later")]
            )
            await finishExecution(outcome: outcome)
        } catch {
            await failExecution(
                error: error,
                action: .addToWatchLater,
                completedCount: completedCount,
                totalCount: totalCount,
                createdFolderTitles: [],
                targetFolderTitles: [String(localized: "Watch Later")]
            )
        }
    }

    private func finishExecution(outcome: ExecutionOutcome) async {
        executionPhase = .finished(outcome)
        if outcome.completedCount > 0 {
            if outcome.action.modifiesCurrentFolder {
                fastSnapshotCache = nil
                deepSnapshotCache = nil
                deepSnapshotCacheKey = nil
                excludedResourceKeys.removeAll()
            }
            await onDidCompleteMutation?(outcome)
        }
    }

    private func failExecution(
        error: any Error,
        action: FavoriteBatchActionKind,
        completedCount: Int,
        totalCount: Int,
        createdFolderTitles: [String],
        targetFolderTitles: [String]
    ) async {
        if stopRequested || isCancellation(error) {
            let outcome = ExecutionOutcome(
                action: action,
                completedCount: completedCount,
                totalCount: totalCount,
                stoppedEarly: true,
                createdFolderTitles: createdFolderTitles,
                targetFolderTitles: targetFolderTitles
            )
            await finishExecution(outcome: outcome)
            return
        }
        executionPhase = .failed(
            message: error.localizedDescription,
            completedCount: completedCount,
            totalCount: totalCount
        )
        if completedCount > 0 {
            if action.modifiesCurrentFolder {
                fastSnapshotCache = nil
                deepSnapshotCache = nil
                deepSnapshotCacheKey = nil
            }
            let partialOutcome = ExecutionOutcome(
                action: action,
                completedCount: completedCount,
                totalCount: totalCount,
                stoppedEarly: true,
                createdFolderTitles: createdFolderTitles,
                targetFolderTitles: targetFolderTitles
            )
            await onDidCompleteMutation?(partialOutcome)
        }
    }

    private func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let biliError = error as? BiliError, biliError.isCancellation { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}

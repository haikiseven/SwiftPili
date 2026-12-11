import Foundation
import Observation
import UIKit

@MainActor
enum UserSpaceSeedCache {
    struct ProfileSeed: Sendable, Equatable {
        let mid: Int
        let name: String
        let face: String
    }

    struct ScreenSnapshot: Sendable {
        let mid: Int
        let userInfo: UserInfo
        let relationStat: RelationStatResult?
        let upStat: UpStatResult?
        let userVideos: [UserVideoResult.UserVideoItem]
        let totalVideoCount: Int?
        let videosHaveMore: Bool
        let userDynamics: [DynamicFeedResult.DynamicItem]
        let dynamicOffset: String
        let dynamicsHasMore: Bool
        let userFavorites: [FavoriteFolderResult.FavoriteFolder]
        let hiddenTabs: Set<UserSpaceTab>
        let loadedCoins: Bool
        let loadedLikes: Bool
        let loadedBangumi: Bool
        let userCoins: [SpaceArchive]
        let userLikes: [SpaceArchive]
        let userBangumi: [BangumiFollowResult.FollowedBangumi]
        let fetchedAt: ContinuousClock.Instant
    }

    private struct ProfileEntry {
        let seed: ProfileSeed
        let seededAt: ContinuousClock.Instant
        var lastAccess: ContinuousClock.Instant
    }

    private struct SnapshotEntry {
        var snapshot: ScreenSnapshot
        var lastAccess: ContinuousClock.Instant
    }

    private static let maxProfileSeeds = 48
    private static let maxSnapshots = 6
    private static let profileSeedMaxAge: Duration = .seconds(600)
    private static let snapshotMaxAge: Duration = .seconds(90)

    private static var accountSession: UUID?
    private static var profileEntries: [Int: ProfileEntry] = [:]
    private static var snapshotEntries: [Int: SnapshotEntry] = [:]

    static func seedProfile(mid: Int, name: String?, face: String?) {
        guard mid > 0 else { return }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedFace = face?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedName.isEmpty || !trimmedFace.isEmpty else { return }
        prune()
        let existing = profileEntries[mid]?.seed
        let resolvedName = trimmedName.isEmpty ? (existing?.name ?? "") : trimmedName
        let resolvedFace = trimmedFace.isEmpty ? (existing?.face ?? "") : trimmedFace
        guard !resolvedName.isEmpty else { return }
        let now = ContinuousClock.now
        profileEntries[mid] = ProfileEntry(
            seed: ProfileSeed(mid: mid, name: resolvedName, face: resolvedFace),
            seededAt: now,
            lastAccess: now
        )
        while profileEntries.count > maxProfileSeeds,
              let oldest = profileEntries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            profileEntries[oldest] = nil
        }
    }

    static func profileSeed(for mid: Int) -> ProfileSeed? {
        guard mid > 0 else { return nil }
        prune()
        guard var entry = profileEntries[mid] else { return nil }
        entry.lastAccess = .now
        profileEntries[mid] = entry
        return entry.seed
    }

    static func snapshot(for mid: Int) -> ScreenSnapshot? {
        guard mid > 0 else { return nil }
        prune()
        guard var entry = snapshotEntries[mid] else { return nil }
        entry.lastAccess = .now
        snapshotEntries[mid] = entry
        return entry.snapshot
    }

    static func store(_ snapshot: ScreenSnapshot) {
        prune()
        let trimmed = ScreenSnapshot(
            mid: snapshot.mid,
            userInfo: snapshot.userInfo,
            relationStat: snapshot.relationStat,
            upStat: snapshot.upStat,
            userVideos: Array(snapshot.userVideos.prefix(24)),
            totalVideoCount: snapshot.totalVideoCount,
            videosHaveMore: snapshot.videosHaveMore,
            userDynamics: Array(snapshot.userDynamics.prefix(16)),
            dynamicOffset: snapshot.dynamicOffset,
            dynamicsHasMore: snapshot.dynamicsHasMore,
            userFavorites: Array(snapshot.userFavorites.prefix(12)),
            hiddenTabs: snapshot.hiddenTabs,
            loadedCoins: snapshot.loadedCoins,
            loadedLikes: snapshot.loadedLikes,
            loadedBangumi: snapshot.loadedBangumi,
            userCoins: Array(snapshot.userCoins.prefix(12)),
            userLikes: Array(snapshot.userLikes.prefix(12)),
            userBangumi: Array(snapshot.userBangumi.prefix(12)),
            fetchedAt: snapshot.fetchedAt
        )
        let now = ContinuousClock.now
        snapshotEntries[snapshot.mid] = SnapshotEntry(snapshot: trimmed, lastAccess: now)
        seedProfile(mid: snapshot.mid, name: snapshot.userInfo.name, face: snapshot.userInfo.face)
        while snapshotEntries.count > maxSnapshots,
              let oldest = snapshotEntries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            snapshotEntries[oldest] = nil
        }
    }

    static func removeDynamic(id: String) {
        guard !id.isEmpty else { return }
        prune()
        for (mid, entry) in snapshotEntries {
            let filtered = entry.snapshot.userDynamics.filter { $0.idStr != id }
            if filtered.count != entry.snapshot.userDynamics.count {
                let s = entry.snapshot
                snapshotEntries[mid] = SnapshotEntry(
                    snapshot: ScreenSnapshot(
                        mid: s.mid,
                        userInfo: s.userInfo,
                        relationStat: s.relationStat,
                        upStat: s.upStat,
                        userVideos: s.userVideos,
                        totalVideoCount: s.totalVideoCount,
                        videosHaveMore: s.videosHaveMore,
                        userDynamics: filtered,
                        dynamicOffset: s.dynamicOffset,
                        dynamicsHasMore: s.dynamicsHasMore,
                        userFavorites: s.userFavorites,
                        hiddenTabs: s.hiddenTabs,
                        loadedCoins: s.loadedCoins,
                        loadedLikes: s.loadedLikes,
                        loadedBangumi: s.loadedBangumi,
                        userCoins: s.userCoins,
                        userLikes: s.userLikes,
                        userBangumi: s.userBangumi,
                        fetchedAt: s.fetchedAt
                    ),
                    lastAccess: entry.lastAccess
                )
            }
        }
    }

    private static func prune() {
        let currentSession = AuthManager.shared.sessionGeneration
        if accountSession != currentSession {
            profileEntries.removeAll()
            snapshotEntries.removeAll()
            accountSession = currentSession
            return
        }
        let now = ContinuousClock.now
        profileEntries = profileEntries.filter { $0.value.seededAt.duration(to: now) <= profileSeedMaxAge }
        snapshotEntries = snapshotEntries.filter { $0.value.snapshot.fetchedAt.duration(to: now) <= snapshotMaxAge }
    }
}

enum UserSpaceDynamicFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case video
    case photos
    case repost

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .video: String(localized: "Videos")
        case .photos: String(localized: "Photos")
        case .repost: String(localized: "Repost")
        }
    }

    func matches(_ item: DynamicFeedResult.DynamicItem) -> Bool {
        switch self {
        case .all:
            return true
        case .repost:
            return item.orig != nil
        case .video:
            guard item.orig == nil, let major = item.modules?.moduleDynamic?.major else { return false }
            return major.archive != nil || major.ugcSeason != nil || major.pgc != nil
        case .photos:
            guard item.orig == nil else { return false }
            let major = item.modules?.moduleDynamic?.major
            if major?.draw?.items?.isEmpty == false || major?.opus?.pics?.isEmpty == false {
                return true
            }
            if major?.archive != nil || major?.ugcSeason != nil || major?.pgc != nil || major?.liveRcmd != nil {
                return false
            }
            return true
        }
    }
}

@MainActor
@Observable
final class UserSpaceViewModel {
    struct LoadIdentity: Hashable, Sendable {
        let mid: Int
        let identityRevision: UInt64
        let isLoggedIn: Bool
        let sessionGeneration: UUID

        @MainActor
        static func capture(mid: Int) -> Self {
            Self(
                mid: mid,
                identityRevision: AccountManager.shared.identityRevision,
                isLoggedIn: AuthManager.shared.isLoggedIn,
                sessionGeneration: AuthManager.shared.sessionGeneration
            )
        }
    }

    var selectedTab: UserSpaceTab = .home
    var showsArticles = false

    private(set) var userInfo: UserInfo?
    private(set) var seedProfile: UserSpaceSeedCache.ProfileSeed?
    private(set) var relationStat: RelationStatResult?
    private(set) var upStat: UpStatResult?
    var hiddenTabs: Set<UserSpaceTab> = []

    var userVideos: [UserVideoResult.UserVideoItem] = []
    var totalVideoCount: Int?
    var videoOrder: UserSpaceVideoOrder = .pubdate
    var videoSearchQuery: String = ""
    var submittedVideoQuery: String = ""
    var videosHaveMore = true
    var isLoadingVideos = false
    var attemptedVideos = false
    var videosLoadFailed = false

    var userCollections: [UserSpaceCollection] = []
    var isLoadingCollections = false
    var attemptedCollections = false

    var userDynamics: [DynamicFeedResult.DynamicItem] = []
    var dynamicFilter: UserSpaceDynamicFilter = .all
    var dynamicsHasMore = true
    var isLoadingDynamics = false
    var attemptedDynamics = false
    var dynamicsLoadFailed = false

    var filteredDynamics: [DynamicFeedResult.DynamicItem] {
        guard dynamicFilter != .all else { return userDynamics }
        return userDynamics.filter { dynamicFilter.matches($0) }
    }

    var userFavorites: [FavoriteFolderResult.FavoriteFolder] = []
    @ObservationIgnored private(set) var favoriteFolderPreviews: [Int: [FavoriteContentResult.FavoriteMedia]] = [:]
    var isLoadingFavorites = false
    var attemptedFavorites = false
    var favoritesLoadFailed = false

    var userArticles: [UserArticlesResult.UserArticle] = []
    var articlesHaveMore = true
    var isLoadingArticles = false
    var attemptedArticles = false
    var articlesLoadFailed = false

    var userCoins: [SpaceArchive] = []
    var userLikes: [SpaceArchive] = []
    var userBangumi: [BangumiFollowResult.FollowedBangumi] = []
    var loadedCoins = false
    var loadedLikes = false
    var loadedBangumi = false

    private(set) var videoRevision: UInt64 = 0
    private(set) var articleRevision: UInt64 = 0
    private(set) var dynamicRevision: UInt64 = 0
    private(set) var favoriteRevision: UInt64 = 0
    private(set) var coinRevision: UInt64 = 0
    private(set) var likeRevision: UInt64 = 0
    private(set) var bangumiRevision: UInt64 = 0

    private(set) var userInfoLoadFailed = false
    private(set) var isLoadingStats = true

    @ObservationIgnored private var loadedStats = false
    @ObservationIgnored var videoPage = 1
    @ObservationIgnored var dynamicOffset = ""
    @ObservationIgnored var articlePage = 1
    @ObservationIgnored private var activeIdentity: LoadIdentity?
    @ObservationIgnored private var settledIdentity: LoadIdentity?
    @ObservationIgnored private var loadingIdentity: LoadIdentity?
    @ObservationIgnored private var hydratedSnapshotFetchedAt: ContinuousClock.Instant?
    @ObservationIgnored var loadGeneration: UInt64 = 0

    init(initialMid: Int? = nil) {
        MomentDeletionSyncCenter.shared.addObserver(self) { viewModel, deletedId in
            viewModel.removeDeletedDynamic(id: deletedId)
        }
        if let initialMid {
            hydrateFromCacheIfAvailable(mid: initialMid)
        }
    }

    func removeDeletedDynamic(id: String) {
        UserSpaceSeedCache.removeDynamic(id: id)
        let before = userDynamics.count
        userDynamics.removeAll { $0.idStr == id }
        if userDynamics.count != before {
            bumpDynamicRevision()
        }
    }

    func deleteDynamic(_ item: DynamicFeedResult.DynamicItem) async -> Bool {
        guard let dynamicId = item.idStr, !dynamicId.isEmpty else { return false }
        do {
            try await DynamicAPI.deleteDynamic(dynamicId: dynamicId)
            removeDeletedDynamic(id: dynamicId)
            MomentDeletionSyncCenter.shared.publishDeleted(dynamicId: dynamicId)
            AppNoticeCenter.shared.show(String(localized: "Moment deleted"), style: .success)
            return true
        } catch {
            AppNoticeCenter.shared.showError(error.localizedDescription)
            return false
        }
    }

    var headerLoadFailed: Bool {
        userInfo == nil && userInfoLoadFailed
    }

    var visibleTabs: [UserSpaceTab] {
        UserSpaceTab.allCases.filter { !hiddenTabs.contains($0) }
    }

    func cacheFavoritePreviews(_ items: [FavoriteContentResult.FavoriteMedia], for folderID: Int) {
        favoriteFolderPreviews[folderID] = items
    }

    func bumpVideoRevision() { videoRevision &+= 1 }
    func bumpArticleRevision() { articleRevision &+= 1 }
    func bumpDynamicRevision() { dynamicRevision &+= 1 }
    func bumpFavoriteRevision() { favoriteRevision &+= 1 }
    func bumpCoinRevision() { coinRevision &+= 1 }
    func bumpLikeRevision() { likeRevision &+= 1 }
    func bumpBangumiRevision() { bangumiRevision &+= 1 }

    func loadIfNeeded(identity: LoadIdentity) async {
        guard !Task.isCancelled else { return }
        if activeIdentity != identity {
            resetState(for: identity)
        }
        guard settledIdentity != identity, loadingIdentity != identity else { return }
        if let fetchedAt = hydratedSnapshotFetchedAt,
           userInfo != nil,
           fetchedAt.duration(to: .now) <= .seconds(25) {
            settledIdentity = identity
            return
        }

        loadingIdentity = identity
        let generation = loadGeneration
        defer {
            if loadingIdentity == identity { loadingIdentity = nil }
        }

        await runInitialLoad(mid: identity.mid, generation: generation)
        guard !Task.isCancelled, loadGeneration == generation, activeIdentity == identity,
              !headerLoadFailed else { return }
        settledIdentity = identity
        storeCurrentSnapshot(for: identity.mid)
    }

    func loadPrivacyGatedTabIfNeeded(_ tab: UserSpaceTab, mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        switch tab {
        case .coins:
            await loadCoinsIfNeeded(mid: mid, generation: generation, force: false)
        case .likes:
            await loadLikesIfNeeded(mid: mid, generation: generation, force: false)
        case .bangumi:
            await loadBangumiIfNeeded(mid: mid, generation: generation, force: false)
        default:
            break
        }
    }

    func refresh(mid: Int) async {
        let identity = LoadIdentity.capture(mid: mid)
        if activeIdentity != identity {
            resetState(for: identity)
        } else {
            loadGeneration &+= 1
            activeIdentity = identity
            settledIdentity = nil
            loadingIdentity = nil
            isLoadingVideos = false
            isLoadingDynamics = false
            isLoadingFavorites = false
            isLoadingArticles = false
        }
        let generation = loadGeneration
        loadingIdentity = identity
        defer {
            if loadingIdentity == identity { loadingIdentity = nil }
        }

        let includesArticles = attemptedArticles || showsArticles
        await runRefresh(mid: mid, generation: generation, includesArticles: includesArticles)
        guard !Task.isCancelled, loadGeneration == generation, activeIdentity == identity,
              !headerLoadFailed else { return }
        settledIdentity = identity
        storeCurrentSnapshot(for: mid)
    }

    func retryHeader(mid: Int) async {
        await refresh(mid: mid)
    }

    func retryHomeSections(mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        async let videosTask: () = retryVideosIfFailed(mid: mid, generation: generation)
        async let dynamicsTask: () = retryDynamicsIfFailed(mid: mid, generation: generation)
        async let favoritesTask: () = retryFavoritesIfFailed(mid: mid, generation: generation)
        _ = await (videosTask, dynamicsTask, favoritesTask)
    }

    func loadVideosIfNeeded(mid: Int) async {
        guard !attemptedVideos, !isLoadingVideos else { return }
        let generation = ensureActiveIdentity(mid: mid)
        await loadVideos(mid: mid, generation: generation)
    }

    func loadMoreVideos(mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        await fetchVideos(mid: mid, generation: generation, replaceExisting: false)
    }

    func loadDynamicsIfNeeded(mid: Int) async {
        guard !attemptedDynamics, !isLoadingDynamics else { return }
        let generation = ensureActiveIdentity(mid: mid)
        await loadDynamics(mid: mid, generation: generation)
    }

    func loadMoreDynamics(mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        await fetchDynamics(mid: mid, generation: generation, replaceExisting: false)
    }

    func loadFavoritesIfNeeded(mid: Int) async {
        guard !attemptedFavorites, !isLoadingFavorites else { return }
        let generation = ensureActiveIdentity(mid: mid)
        await loadFavorites(mid: mid, generation: generation)
    }

    func retryFavorites(mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        await fetchFavorites(mid: mid, generation: generation)
    }

    func loadArticlesIfNeeded(mid: Int) async {
        guard !attemptedArticles, !isLoadingArticles else { return }
        let generation = ensureActiveIdentity(mid: mid)
        await fetchArticles(mid: mid, generation: generation, replaceExisting: false)
    }

    func loadMoreArticles(mid: Int) async {
        let generation = ensureActiveIdentity(mid: mid)
        await fetchArticles(mid: mid, generation: generation, replaceExisting: false)
    }
}

// MARK: - Internal Fetching & State Transitions

private extension UserSpaceViewModel {
    func ensureActiveIdentity(mid: Int) -> UInt64 {
        let identity = LoadIdentity.capture(mid: mid)
        if activeIdentity != identity {
            resetState(for: identity)
        }
        return loadGeneration
    }

    func resetState(for identity: LoadIdentity) {
        let sameCreator = activeIdentity?.mid == identity.mid
        loadGeneration &+= 1
        activeIdentity = identity
        settledIdentity = nil
        loadingIdentity = nil

        if !sameCreator {
            selectedTab = .home
            showsArticles = false
            videoOrder = .pubdate
            videoSearchQuery = ""
            submittedVideoQuery = ""
            userCollections = []
            attemptedCollections = false
            isLoadingCollections = false
            userInfo = nil
            seedProfile = UserSpaceSeedCache.profileSeed(for: identity.mid)
            hydratedSnapshotFetchedAt = nil
            relationStat = nil
            upStat = nil
            isLoadingStats = true
            favoriteFolderPreviews = [:]
        } else {
            hydratedSnapshotFetchedAt = nil
            isLoadingStats = (relationStat == nil && upStat == nil)
        }

        userInfoLoadFailed = false
        loadedStats = false
        hiddenTabs = []

        userVideos = []
        totalVideoCount = nil
        videosHaveMore = true
        videoPage = 1
        isLoadingVideos = false
        attemptedVideos = false
        videosLoadFailed = false

        userDynamics = []
        dynamicFilter = .all
        dynamicOffset = ""
        dynamicsHasMore = true
        isLoadingDynamics = false
        attemptedDynamics = false
        dynamicsLoadFailed = false

        userFavorites = []
        isLoadingFavorites = false
        attemptedFavorites = false
        favoritesLoadFailed = false

        userArticles = []
        articlePage = 1
        articlesHaveMore = true
        isLoadingArticles = false
        attemptedArticles = false
        articlesLoadFailed = false

        userCoins = []
        userLikes = []
        userBangumi = []
        loadedCoins = false
        loadedLikes = false
        loadedBangumi = false

        videoRevision &+= 1
        articleRevision &+= 1
        dynamicRevision &+= 1
        favoriteRevision &+= 1
        coinRevision &+= 1
        likeRevision &+= 1
        bangumiRevision &+= 1
    }

    func hydrateFromCacheIfAvailable(mid: Int) {
        if let snapshot = UserSpaceSeedCache.snapshot(for: mid) {
            activeIdentity = LoadIdentity.capture(mid: mid)
            hydratedSnapshotFetchedAt = snapshot.fetchedAt
            userInfo = snapshot.userInfo
            seedProfile = nil
            relationStat = snapshot.relationStat
            upStat = snapshot.upStat
            loadedStats = (snapshot.relationStat != nil || snapshot.upStat != nil)
            isLoadingStats = !loadedStats
            hiddenTabs = snapshot.hiddenTabs
            userVideos = snapshot.userVideos
            totalVideoCount = snapshot.totalVideoCount
            videosHaveMore = snapshot.videosHaveMore
            videoPage = snapshot.userVideos.isEmpty ? 1 : 2
            attemptedVideos = true
            userDynamics = snapshot.userDynamics
            dynamicOffset = snapshot.dynamicOffset
            dynamicsHasMore = snapshot.dynamicsHasMore
            attemptedDynamics = true
            userFavorites = snapshot.userFavorites
            attemptedFavorites = true
            userCoins = snapshot.userCoins
            userLikes = snapshot.userLikes
            userBangumi = snapshot.userBangumi
            loadedCoins = snapshot.loadedCoins
            loadedLikes = snapshot.loadedLikes
            loadedBangumi = snapshot.loadedBangumi
            videoRevision &+= 1
            dynamicRevision &+= 1
            favoriteRevision &+= 1
            coinRevision &+= 1
            likeRevision &+= 1
            bangumiRevision &+= 1
            return
        }
        seedProfile = UserSpaceSeedCache.profileSeed(for: mid)
    }

    func storeCurrentSnapshot(for mid: Int) {
        guard let userInfo, userInfo.mid == mid else { return }
        UserSpaceSeedCache.store(UserSpaceSeedCache.ScreenSnapshot(
            mid: mid,
            userInfo: userInfo,
            relationStat: relationStat,
            upStat: upStat,
            userVideos: userVideos,
            totalVideoCount: totalVideoCount,
            videosHaveMore: videosHaveMore,
            userDynamics: userDynamics,
            dynamicOffset: dynamicOffset,
            dynamicsHasMore: dynamicsHasMore,
            userFavorites: userFavorites,
            hiddenTabs: hiddenTabs,
            loadedCoins: loadedCoins,
            loadedLikes: loadedLikes,
            loadedBangumi: loadedBangumi,
            userCoins: userCoins,
            userLikes: userLikes,
            userBangumi: userBangumi,
            fetchedAt: .now
        ))
    }

    func runInitialLoad(mid: Int, generation: UInt64) async {
        async let statsTask: () = loadStatsIfNeeded(mid: mid, generation: generation)
        async let videosTask: () = loadVideos(mid: mid, generation: generation)
        async let dynamicsTask: () = loadDynamics(mid: mid, generation: generation)
        async let favoritesTask: () = loadFavorites(mid: mid, generation: generation)
        await loadUserInfoIfNeeded(mid: mid, generation: generation)
        async let gatedTask: () = loadPrivacyGatedLists(mid: mid, generation: generation, force: false)
        _ = await (statsTask, videosTask, dynamicsTask, favoritesTask, gatedTask)
    }

    func runRefresh(mid: Int, generation: UInt64, includesArticles: Bool) async {
        let showPlaceholder = relationStat == nil && upStat == nil
        async let userTask: () = fetchUserInfo(mid: mid, generation: generation)
        async let statsTask: () = fetchStats(
            mid: mid,
            generation: generation,
            showPlaceholderIfEmpty: showPlaceholder
        )
        async let videosTask: () = fetchVideos(mid: mid, generation: generation, replaceExisting: true)
        async let dynamicsTask: () = fetchDynamics(mid: mid, generation: generation, replaceExisting: true)
        async let favoritesTask: () = fetchFavorites(mid: mid, generation: generation)
        async let gatedTask: () = loadPrivacyGatedLists(mid: mid, generation: generation, force: true)
        async let articlesTask: () = fetchArticlesIfIncluded(
            mid: mid, generation: generation, included: includesArticles
        )
        _ = await (userTask, statsTask, videosTask, dynamicsTask, favoritesTask, gatedTask, articlesTask)
    }

    func fetchArticlesIfIncluded(mid: Int, generation: UInt64, included: Bool) async {
        guard included else { return }
        await fetchArticles(mid: mid, generation: generation, replaceExisting: true)
    }

    func retryVideosIfFailed(mid: Int, generation: UInt64) async {
        guard videosLoadFailed else { return }
        await fetchVideos(mid: mid, generation: generation, replaceExisting: true)
    }

    func retryDynamicsIfFailed(mid: Int, generation: UInt64) async {
        guard dynamicsLoadFailed else { return }
        await fetchDynamics(mid: mid, generation: generation, replaceExisting: true)
    }

    func retryFavoritesIfFailed(mid: Int, generation: UInt64) async {
        guard favoritesLoadFailed else { return }
        await fetchFavorites(mid: mid, generation: generation)
    }

    func loadUserInfoIfNeeded(mid: Int, generation: UInt64) async {
        guard userInfo == nil else { return }
        await fetchUserInfo(mid: mid, generation: generation)
    }

    func fetchUserInfo(mid: Int, generation: UInt64) async {
        userInfoLoadFailed = false
        do {
            let loaded = try await UserAPI.getUserInfo(mid: mid)
            guard !Task.isCancelled, loadGeneration == generation else { return }
            userInfo = loaded
            seedProfile = nil
            userInfoLoadFailed = false
            UserSpaceSeedCache.seedProfile(mid: loaded.mid, name: loaded.name, face: loaded.face)
        } catch {
            guard loadGeneration == generation else { return }
            PlayerLog.log("[UserSpace] user info failed: \(error)")
            if userInfo == nil, !BiliAPIRetryPolicy.isCancellation(error) {
                userInfoLoadFailed = true
            }
        }
    }

    func loadStatsIfNeeded(mid: Int, generation: UInt64) async {
        guard !loadedStats else { return }
        await fetchStats(
            mid: mid,
            generation: generation,
            showPlaceholderIfEmpty: relationStat == nil && upStat == nil
        )
    }

    func fetchStats(mid: Int, generation: UInt64, showPlaceholderIfEmpty: Bool) async {
        if showPlaceholderIfEmpty {
            isLoadingStats = true
        }
        async let fetchedRelationStat = fetchRelationStat(mid: mid)
        async let fetchedUpStat = fetchUpStat(mid: mid)
        let (resolvedRelationStat, resolvedUpStat) = await (fetchedRelationStat, fetchedUpStat)
        guard !Task.isCancelled, loadGeneration == generation else {
            if loadGeneration == generation { isLoadingStats = false }
            return
        }
        if let resolvedRelationStat { relationStat = resolvedRelationStat }
        if let resolvedUpStat { upStat = resolvedUpStat }
        loadedStats = resolvedRelationStat != nil || resolvedUpStat != nil
        isLoadingStats = false
    }

    func fetchRelationStat(mid: Int) async -> RelationStatResult? {
        do {
            return try await MessageAPI.getRelationStat(mid: mid)
        } catch {
            PlayerLog.log("[UserSpace] relation stat failed: \(error)")
            return nil
        }
    }

    func fetchUpStat(mid: Int) async -> UpStatResult? {
        do {
            return try await MessageAPI.getUpStat(mid: mid)
        } catch {
            PlayerLog.log("[UserSpace] up stat failed: \(error)")
            return nil
        }
    }
}

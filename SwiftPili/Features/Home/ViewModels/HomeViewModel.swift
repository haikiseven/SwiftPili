import Foundation
import Observation

@MainActor
@Observable
final class HomeViewModel {
    private(set) var recommendationFeed = RecommendationFeed() {
        didSet { recommendedRevision &+= 1 }
    }
    var recommendedItems: [RecommendResult.RecommendItem] { recommendationFeed.items }
    @ObservationIgnored private(set) var recommendedRevision: UInt64 = 0

    enum RecommendationRefreshResult: Equatable {
        case published(UInt64)
        case unchanged
    }

    @ObservationIgnored
    private let fetchRecommendations: @MainActor (Int, Int) async throws -> RecommendResult
    @ObservationIgnored
    private let fetchWeeklySeriesList: @MainActor () async throws -> PopularSeriesListResult
    @ObservationIgnored
    private let fetchWeeklySeriesDetail: @MainActor (Int) async throws -> PopularSeriesDetailResult
    @ObservationIgnored
    private let fetchMustWatchClassics: @MainActor () async throws -> MustWatchClassicsResult
    @ObservationIgnored
    private let fetchFollowedBangumi: @MainActor (Int, Int, Int, Int) async throws -> BangumiFollowResult
    @ObservationIgnored
    private let fetchPGCIndexConditions: @MainActor (Int) async throws -> PGCIndexConditionResult
    @ObservationIgnored
    private let fetchPGCIndex: @MainActor (Int, Int, Int, String?, String?, [String: String]) async throws -> PGCIndexResult
    @ObservationIgnored
    private let followedUserMID: @MainActor () -> Int?
    @ObservationIgnored
    private let contentFilterStore: LocalContentFilterStore
    @ObservationIgnored
    private let snapshotStore: HomeFeedSnapshotStore
    @ObservationIgnored
    private let snapshotAccountScope: () -> String
    @ObservationIgnored
    private(set) var isShowingCachedSnapshot = false
    @ObservationIgnored
    private var recommendationRefresh: FeedLoadToken?
    @ObservationIgnored
    private var pendingRecommendationLoad = false
    @ObservationIgnored
    private var rawRecommendationFeed = RecommendationFeed()
    @ObservationIgnored
    private var rawPopularItems: [VideoCard] = []
    @ObservationIgnored
    private var rawWeeklyItems: [CuratedVideoItem] = []
    @ObservationIgnored
    private var rawClassicsItems: [CuratedVideoItem] = []
    @ObservationIgnored
    private var rawRankingItems: [RankingResult.RankItem] = []
    private static let refreshCardLimit = 13
    private static let refreshRequestLimit = 3

    var needsInitialRecommendedLoad: Bool {
        recommendedItems.isEmpty || isShowingCachedSnapshot
    }

    init(
        fetchRecommendations: @escaping @MainActor (Int, Int) async throws -> RecommendResult = {
            try await HomeAPI.getRecommended(freshIdx: $0, ps: $1)
        },
        fetchWeeklySeriesList: @escaping @MainActor () async throws -> PopularSeriesListResult = {
            try await HomeAPI.getWeeklySeriesList()
        },
        fetchWeeklySeriesDetail: @escaping @MainActor (Int) async throws -> PopularSeriesDetailResult = {
            try await HomeAPI.getWeeklySeriesDetail(number: $0)
        },
        fetchMustWatchClassics: @escaping @MainActor () async throws -> MustWatchClassicsResult = {
            try await HomeAPI.getMustWatchClassics()
        },
        fetchFollowedBangumi: @escaping @MainActor (Int, Int, Int, Int) async throws -> BangumiFollowResult = { mid, type, pn, ps in
            try await PGCAPI.getFollowedBangumi(mid: mid, type: type, pn: pn, ps: ps)
        },
        followedUserMID: @escaping @MainActor () -> Int? = {
            AuthManager.shared.dedeUserID.flatMap(Int.init)
        },
        contentFilterStore: LocalContentFilterStore = .shared,
        snapshotStore: HomeFeedSnapshotStore = .shared,
        snapshotAccountScope: @escaping () -> String = { HomeFeedSnapshotStore.currentAccountScope },
        fetchPGCIndexConditions: @escaping @MainActor (Int) async throws -> PGCIndexConditionResult = {
            try await HomeAPI.getPGCIndexConditions(indexType: $0)
        },
        fetchPGCIndex: @escaping @MainActor (Int, Int, Int, String?, String?, [String: String]) async throws -> PGCIndexResult = {
            indexType, page, pageSize, order, sort, filters in
            try await HomeAPI.getPGCIndex(
                indexType: indexType,
                page: page,
                pageSize: pageSize,
                order: order,
                sort: sort,
                filters: filters
            )
        }
    ) {
        self.fetchRecommendations = fetchRecommendations
        self.fetchWeeklySeriesList = fetchWeeklySeriesList
        self.fetchWeeklySeriesDetail = fetchWeeklySeriesDetail
        self.fetchMustWatchClassics = fetchMustWatchClassics
        self.fetchFollowedBangumi = fetchFollowedBangumi
        self.fetchPGCIndexConditions = fetchPGCIndexConditions
        self.fetchPGCIndex = fetchPGCIndex
        self.followedUserMID = followedUserMID
        self.contentFilterStore = contentFilterStore
        self.snapshotStore = snapshotStore
        self.snapshotAccountScope = snapshotAccountScope
        let cached = snapshotStore.load(forAccountScope: snapshotAccountScope())
        if !cached.isEmpty {
            let hydrated = RecommendationFeed.hydrated(from: cached)
            if !hydrated.items.isEmpty {
                Self.recordRecommendMetadata(hydrated.items)
                self.rawRecommendationFeed = hydrated
                let visible = hydrated.items.filter { !contentFilterStore.shouldHideVideo(
                    aid: $0.id, bvid: $0.bvid, mid: $0.owner?.mid, title: $0.title
                ) }
                self.recommendationFeed = RecommendationFeed.hydrated(from: visible)
                self.isShowingCachedSnapshot = !visible.isEmpty
            }
        }
        contentFilterStore.addObserver(self) { viewModel in
            viewModel.reapplyContentFilters()
        }
        BangumiFollowSyncCenter.shared.addObserver(self) { viewModel, event in
            viewModel.applyBangumiFollowSync(event)
        }
    }
    var popularItems: [VideoCard] = [] {
        didSet { popularRevision &+= 1 }
    }
    var weeklyIssues: [PopularSeriesIssue] = []
    var selectedWeeklyIssueNumber: Int?
    var weeklyConfig: PopularSeriesConfig?
    var weeklyReminder: String?
    var weeklyItems: [CuratedVideoItem] = [] {
        didSet { weeklyRevision &+= 1 }
    }
    var classicsTitle: String?
    var classicsExplain: String?
    var classicsItems: [CuratedVideoItem] = [] {
        didSet { classicsRevision &+= 1 }
    }
    var rankingItems: [RankingResult.RankItem] = [] {
        didSet { rankingRevision &+= 1 }
    }
    var selectedRankingPartition: HomeRankingPartition = .all
    @ObservationIgnored private var rankingCacheByPartition: [HomeRankingPartition: [RankingResult.RankItem]] = [:]
    var animeItems: [PGCIndexResult.PGCItem] = [] {
        didSet { animeRevision &+= 1 }
    }
    var movieItems: [PGCIndexResult.PGCItem] = [] {
        didSet { movieRevision &+= 1 }
    }
    private(set) var pgcConditionsByType: [Int: PGCIndexConditionResult] = [:]
    private(set) var pgcFilterSelectionsByType: [Int: PGCIndexFilterSelection] = [:]
    var followedAnime: [BangumiFollowResult.FollowedBangumi] = [] {
        didSet { followedAnimeRevision &+= 1 }
    }
    var followedShows: [BangumiFollowResult.FollowedBangumi] = [] {
        didSet { followedShowsRevision &+= 1 }
    }
    private var paginatedFollowedSeasonIDsByType: [Int: Set<Int>] = [:]

    var followedSeasonIDs: Set<Int> {
        Self.mergeFollowedSeasonIDs(
            followedAnime: followedAnime,
            followedShows: followedShows,
            paginatedIDsByType: paginatedFollowedSeasonIDsByType
        )
    }

    static func mergeFollowedSeasonIDs(
        followedAnime: [BangumiFollowResult.FollowedBangumi],
        followedShows: [BangumiFollowResult.FollowedBangumi],
        paginatedIDsByType: [Int: Set<Int>]
    ) -> Set<Int> {
        var ids = Set<Int>()
        ids.reserveCapacity(followedAnime.count + followedShows.count)
        for item in followedAnime { ids.insert(item.seasonId) }
        for item in followedShows { ids.insert(item.seasonId) }
        for set in paginatedIDsByType.values { ids.formUnion(set) }
        return ids
    }

    @ObservationIgnored private(set) var popularRevision: UInt64 = 0
    @ObservationIgnored private(set) var weeklyRevision: UInt64 = 0
    @ObservationIgnored private(set) var classicsRevision: UInt64 = 0
    @ObservationIgnored private(set) var rankingRevision: UInt64 = 0
    @ObservationIgnored private(set) var animeRevision: UInt64 = 0
    @ObservationIgnored private(set) var movieRevision: UInt64 = 0
    @ObservationIgnored private(set) var followedAnimeRevision: UInt64 = 0
    @ObservationIgnored private(set) var followedShowsRevision: UInt64 = 0

    @ObservationIgnored private var freshIdx = 1
    @ObservationIgnored private var popularPage = 1
    @ObservationIgnored private var noMorePopular = false
    @ObservationIgnored private var animePage = 1
    @ObservationIgnored private var noMoreAnime = false
    @ObservationIgnored private var moviePage = 1
    @ObservationIgnored private var noMoreMovie = false
    @ObservationIgnored private var popularRefresh: FeedLoadToken?
    @ObservationIgnored private var pendingPopularLoad = false
    @ObservationIgnored private var pgcRefreshes: [Int: FeedLoadToken] = [:]
    @ObservationIgnored private var pendingPGCLoads: Set<Int> = []
    @ObservationIgnored private var inFlightPGCConditionTypes: Set<Int> = []
    @ObservationIgnored private var pendingWeeklyIssueRetryNumber: Int?
    @ObservationIgnored private var loadedFollowedIDTypes: Set<Int> = []
    @ObservationIgnored private var inFlightFollowedIDTypes: Set<Int> = []
    @ObservationIgnored private var followedIDsGeneration: [Int: UInt64] = [:]

    @ObservationIgnored private var admissions: [HomeFeedKey: FeedLoadAdmission] = [:]
    private var recommendedFeedback = HomeFeedFeedback()
    private var popularFeedback = HomeFeedFeedback()
    private var weeklySeriesFeedback = HomeFeedFeedback()
    private var classicsFeedback = HomeFeedFeedback()
    private var rankingFeedback = HomeFeedFeedback()
    private var animeFeedback = HomeFeedFeedback()
    private var movieFeedback = HomeFeedFeedback()
    private var followedAnimeFeedback = HomeFeedFeedback()
    private var followedShowsFeedback = HomeFeedFeedback()

    func feedback(for key: HomeFeedKey) -> HomeFeedFeedback {
        switch key {
        case .recommended: recommendedFeedback
        case .popular: popularFeedback
        case .weeklySeries: weeklySeriesFeedback
        case .mustWatchClassics: classicsFeedback
        case .ranking: rankingFeedback
        case .pgc(1): animeFeedback
        case .pgc: movieFeedback
        case .followed(1): followedAnimeFeedback
        case .followed: followedShowsFeedback
        }
    }

    func retry(_ failure: HomeFeedFailure) async {
        switch (failure.key, failure.token.kind) {
        case (.recommended, .refresh):
            await refresh(retrying: failure)
        case (.recommended, _):
            await loadRecommended(retrying: failure)
        case (.popular, .refresh):
            await refreshPopular(retrying: failure)
        case (.popular, _):
            await loadPopular(retrying: failure)
        case (.weeklySeries, .refresh):
            await loadWeeklySeries(
                number: pendingWeeklyIssueRetryNumber ?? selectedWeeklyIssueNumber,
                forceRefresh: true,
                retrying: failure
            )
        case (.weeklySeries, _):
            await loadWeeklySeries(
                number: pendingWeeklyIssueRetryNumber ?? selectedWeeklyIssueNumber,
                forceRefresh: false,
                retrying: failure
            )
        case (.mustWatchClassics, .refresh):
            await loadMustWatchClassics(forceRefresh: true, retrying: failure)
        case (.mustWatchClassics, _):
            await loadMustWatchClassics(forceRefresh: false, retrying: failure)
        case (.ranking, _):
            await loadRanking(retrying: failure)
        case let (.pgc(indexType), .refresh):
            await refreshPGC(indexType: indexType, retrying: failure)
        case let (.pgc(indexType), _):
            await loadPGC(indexType: indexType, retrying: failure)
        case let (.followed(indexType), _):
            await loadFollowedBangumi(indexType: indexType, retrying: failure)
        }
    }

    func loadInitialRecommendedIfNeeded() async {
        guard needsInitialRecommendedLoad else { return }
        await loadRecommended()
    }

    func loadRecommended(retrying failure: HomeFeedFailure? = nil) async {
        guard !Task.isCancelled else { return }
        guard recommendationRefresh == nil else {
            if failure == nil { pendingRecommendationLoad = true }
            return
        }
        let requestedFreshIdx = freshIdx
        let key: HomeFeedKey = .recommended
        let kind: FeedLoadKind = requestedFreshIdx == 1 ? .initial : .pagination
        guard let token = admit(
            key,
            kind: kind,
            cursor: "fresh:\(requestedFreshIdx)",
            retrying: failure
        ) else {
            recordDuplicate(for: key, kind: kind)
            return
        }
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: kind,
            generation: token.generation,
            page: requestedFreshIdx
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = recommendedItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: kind,
                generation: token.generation,
                page: requestedFreshIdx,
                outcome: outcome,
                count: recommendedItems.count
            )
        }

        let replacingSnapshot = isShowingCachedSnapshot && requestedFreshIdx == 1
        do {
            try Task.checkCancellation()
            let result = try await fetchRecommendations(requestedFreshIdx, 30)
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return
            }
            let rawIncoming = result.item ?? []
            Self.recordRecommendMetadata(rawIncoming)
            let filteredIncoming = rawIncoming.filter { !shouldHideRecommendItem($0) }
            let baseRaw = replacingSnapshot ? RecommendationFeed() : rawRecommendationFeed
            let baseFeed = replacingSnapshot ? RecommendationFeed() : recommendationFeed
            let preparedRaw = try await baseRaw.appendingPage(rawIncoming)
            let prepared = try await baseFeed.appendingPage(filteredIncoming)
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return
            }
            if replacingSnapshot {
                isShowingCachedSnapshot = false
                if !preparedRaw.items.isEmpty {
                    rawRecommendationFeed = preparedRaw
                }
                if !prepared.items.isEmpty {
                    recommendationFeed = prepared
                    freshIdx = max(freshIdx, requestedFreshIdx + 1)
                    persistRecommendationSnapshot()
                }
            } else {
                rawRecommendationFeed = preparedRaw
                recommendationFeed = prepared
                freshIdx = max(freshIdx, requestedFreshIdx + 1)
                if requestedFreshIdx == 1 {
                    persistRecommendationSnapshot()
                }
            }
            if wasEmpty, !recommendedItems.isEmpty {
                FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: recommendedItems.count)
            }
            outcome = .success
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadRecommended failed: \(error)")
            }
        }
    }

    func loadPopular(retrying failure: HomeFeedFailure? = nil) async {
        guard !Task.isCancelled else { return }
        guard popularRefresh == nil else {
            if failure == nil { pendingPopularLoad = true }
            return
        }
        guard !noMorePopular else { return }
        let requestedPage = popularPage
        let key: HomeFeedKey = .popular
        let kind: FeedLoadKind = requestedPage == 1 ? .initial : .pagination
        guard let token = admit(key, kind: kind, cursor: "page:\(requestedPage)", retrying: failure) else {
            recordDuplicate(for: key, kind: kind)
            return
        }
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: kind,
            generation: token.generation,
            page: requestedPage
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = popularItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: kind,
                generation: token.generation,
                page: requestedPage,
                outcome: outcome,
                count: popularItems.count
            )
        }

        do {
            let result = try await HomeAPI.getPopular(page: requestedPage)
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return
            }
            let incomingPopular = result.list ?? []
            Self.recordPopularMetadata(incomingPopular)
            FeedCollectionPolicy.appendDeduplicated(
                to: &rawPopularItems, incoming: incomingPopular, id: \.id
            )
            popularItems = rawPopularItems.filter { !shouldHidePopularItem($0) }
            noMorePopular = result.noMore ?? false
            popularPage = max(popularPage, requestedPage + 1)
            if wasEmpty, !popularItems.isEmpty {
                FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: popularItems.count)
            }
            outcome = .success
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error.isCancellation {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadPopular failed: \(error)")
            }
        }
    }

    @discardableResult
    func refreshPopular(retrying failure: HomeFeedFailure? = nil) async -> Bool {
        let key: HomeFeedKey = .popular
        guard let token = supersedeAndAdmit(key, kind: .refresh, cursor: "page:1", retrying: failure) else {
            return false
        }
        popularRefresh = token
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: .refresh,
            generation: token.generation,
            page: 1
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = popularItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: .refresh,
                generation: token.generation,
                page: 1,
                outcome: outcome,
                count: popularItems.count
            )
            settlePopularRefresh(token)
        }

        let fetch = Task { try await HomeAPI.getPopular(page: 1) }
        do {
            let result = try await fetch.value
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return false
            }
            let incomingPopular = result.list ?? []
            Self.recordPopularMetadata(incomingPopular)
            rawPopularItems = FeedCollectionPolicy.replaceDeduplicated(incomingPopular, id: \.id)
            popularItems = rawPopularItems.filter { !shouldHidePopularItem($0) }
            noMorePopular = result.noMore ?? false
            popularPage = 2
            if wasEmpty, !popularItems.isEmpty {
                FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: popularItems.count)
            }
            outcome = .success
            return true
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] refreshPopular failed (keeping current items): \(error)")
            }
            return false
        }
    }

    @discardableResult
    func loadWeeklySeries(
        number: Int? = nil,
        forceRefresh: Bool = false,
        refreshIssues: Bool = true,
        retrying failure: HomeFeedFailure? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let key: HomeFeedKey = .weeklySeries
        let cursor = "weekly"
        let kind: FeedLoadKind = forceRefresh ? .refresh : .initial
        let token: FeedLoadToken? = if forceRefresh || (number != nil && number != selectedWeeklyIssueNumber) {
            supersedeAndAdmit(key, kind: kind, cursor: cursor, retrying: failure)
        } else {
            admit(key, kind: kind, cursor: cursor, retrying: failure)
        }
        guard let token else {
            recordDuplicate(for: key, kind: kind)
            return false
        }
        var outcome: FeedLoadOutcome = .failed
        defer { finish(key, token: token, succeeded: outcome == .success) }

        var requestedTargetNumber = number
        do {
            try Task.checkCancellation()
            let previousLatestIssueNumber = weeklyIssues.first?.number
            let shouldRefreshIssueList = weeklyIssues.isEmpty || (forceRefresh && refreshIssues)
            if shouldRefreshIssueList {
                let listResult = try await fetchWeeklySeriesList()
                try Task.checkCancellation()
                guard isCurrent(key, token: token) else {
                    outcome = .superseded
                    return false
                }
                weeklyIssues = listResult.list
            }

            let resolvedTargetNumber: Int? = if let number {
                number
            } else if forceRefresh && refreshIssues
                        && (selectedWeeklyIssueNumber == nil
                            || selectedWeeklyIssueNumber == previousLatestIssueNumber) {
                weeklyIssues.first?.number ?? selectedWeeklyIssueNumber
            } else {
                selectedWeeklyIssueNumber ?? weeklyIssues.first?.number
            }

            guard let targetNumber = resolvedTargetNumber else {
                selectedWeeklyIssueNumber = nil
                pendingWeeklyIssueRetryNumber = nil
                rawWeeklyItems = []
                weeklyItems = []
                weeklyConfig = nil
                weeklyReminder = nil
                outcome = .success
                return true
            }

            requestedTargetNumber = targetNumber
            let detail = try await fetchWeeklySeriesDetail(targetNumber)
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return false
            }
            selectedWeeklyIssueNumber = targetNumber
            pendingWeeklyIssueRetryNumber = nil
            Self.recordCuratedMetadata(detail.list)
            rawWeeklyItems = FeedCollectionPolicy.replaceDeduplicated(detail.list, id: \.id)
            weeklyConfig = detail.config
            weeklyReminder = detail.reminder
            weeklyItems = rawWeeklyItems.filter { !shouldHideCuratedItem($0) }
            outcome = .success
            return true
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                pendingWeeklyIssueRetryNumber = requestedTargetNumber
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadWeeklySeries failed: \(error)")
            }
            return false
        }
    }

    @discardableResult
    func selectWeeklyIssue(number: Int) async -> Bool {
        guard selectedWeeklyIssueNumber != number || weeklyItems.isEmpty else { return true }
        return await loadWeeklySeries(number: number, forceRefresh: true, refreshIssues: false)
    }

    @discardableResult
    func loadMustWatchClassics(
        forceRefresh: Bool = false,
        retrying failure: HomeFeedFailure? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let key: HomeFeedKey = .mustWatchClassics
        let kind: FeedLoadKind = forceRefresh ? .refresh : .initial
        let token: FeedLoadToken? = if forceRefresh {
            supersedeAndAdmit(key, kind: kind, cursor: "classics", retrying: failure)
        } else {
            admit(key, kind: kind, cursor: "classics", retrying: failure)
        }
        guard let token else {
            recordDuplicate(for: key, kind: kind)
            return false
        }
        var outcome: FeedLoadOutcome = .failed
        defer { finish(key, token: token, succeeded: outcome == .success) }

        do {
            try Task.checkCancellation()
            let result = try await fetchMustWatchClassics()
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return false
            }
            Self.recordCuratedMetadata(result.list)
            rawClassicsItems = FeedCollectionPolicy.replaceDeduplicated(result.list, id: \.id)
            classicsTitle = result.title
            classicsExplain = result.explain
            classicsItems = rawClassicsItems.filter { !shouldHideCuratedItem($0) }
            outcome = .success
            return true
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadMustWatchClassics failed: \(error)")
            }
            return false
        }
    }

    func selectRankingPartition(_ partition: HomeRankingPartition) async {
        guard selectedRankingPartition != partition else { return }
        selectedRankingPartition = partition
        if let cached = rankingCacheByPartition[partition], !cached.isEmpty {
            rawRankingItems = cached
            rankingItems = rawRankingItems.filter { !shouldHideRankingItem($0) }
            return
        }
        rawRankingItems = []
        rankingItems = []
        _ = await loadRanking()
    }

    @discardableResult
    func loadRanking(retrying failure: HomeFeedFailure? = nil) async -> Bool {
        let key: HomeFeedKey = .ranking
        guard let token = admit(key, kind: .initial, cursor: "ranking", retrying: failure) else {
            recordDuplicate(for: key, kind: .initial)
            return false
        }
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: .initial,
            generation: token.generation,
            page: nil
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = rankingItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: .initial,
                generation: token.generation,
                page: nil,
                outcome: outcome,
                count: rankingItems.count
            )
        }

        let requestedPartition = selectedRankingPartition
        do {
            let result = try await HomeAPI.getRanking(
                rid: requestedPartition.rid,
                type: requestedPartition.apiType
            )
            guard isCurrent(key, token: token), selectedRankingPartition == requestedPartition else {
                outcome = .superseded
                return false
            }
            let incomingRanking = result.list ?? []
            Self.recordRankingMetadata(incomingRanking)
            let deduplicated = FeedCollectionPolicy.replaceDeduplicated(incomingRanking, id: \.id)
            rankingCacheByPartition[requestedPartition] = deduplicated
            rawRankingItems = deduplicated
            rankingItems = rawRankingItems.filter { !shouldHideRankingItem($0) }
            if wasEmpty, !rankingItems.isEmpty {
                FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: rankingItems.count)
            }
            outcome = .success
            return true
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error.isCancellation {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadRanking failed: \(error)")
            }
            return false
        }
    }

    func pgcCondition(for indexType: Int) -> PGCIndexConditionResult? {
        pgcConditionsByType[indexType]
    }

    func pgcFilterSelection(for indexType: Int) -> PGCIndexFilterSelection {
        pgcFilterSelectionsByType[indexType] ?? PGCIndexFilterSelection()
    }

    func loadPGCConditions(indexType: Int, forceRefresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !forceRefresh, pgcConditionsByType[indexType] != nil {
            return
        }
        guard inFlightPGCConditionTypes.insert(indexType).inserted else { return }
        defer { inFlightPGCConditionTypes.remove(indexType) }

        do {
            try Task.checkCancellation()
            let condition = try await fetchPGCIndexConditions(indexType)
            try Task.checkCancellation()
            pgcConditionsByType[indexType] = condition
            if let existing = pgcFilterSelectionsByType[indexType] {
                let reconciled = existing.reconciled(with: condition)
                if reconciled != existing {
                    pgcFilterSelectionsByType[indexType] = reconciled
                }
            }
        } catch {
            if !(Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true) {
                PlayerLog.log("[HomeVM] loadPGCConditions(\(indexType)) failed: \(error)")
            }
        }
    }

    func updatePGCFilterSelection(_ selection: PGCIndexFilterSelection, for indexType: Int) async {
        let normalized: PGCIndexFilterSelection
        if let condition = pgcConditionsByType[indexType] {
            normalized = selection.reconciled(with: condition)
        } else {
            normalized = selection
        }

        let current = pgcFilterSelection(for: indexType)
        if normalized == current,
           hasContent(for: .pgc(indexType)) || feedback(for: .pgc(indexType)).hasSucceeded {
            return
        }

        pgcFilterSelectionsByType[indexType] = normalized
        pendingPGCLoads.remove(indexType)
        if indexType == 1 {
            animeItems = []
            animePage = 1
            noMoreAnime = false
        } else {
            movieItems = []
            moviePage = 1
            noMoreMovie = false
        }
        updateFeedback(for: .pgc(indexType)) {
            $0.hasSucceeded = false
            $0.failure = nil
        }
        await refreshPGC(indexType: indexType)
    }

    func resetPGCFilters(for indexType: Int) async {
        await updatePGCFilterSelection(PGCIndexFilterSelection(), for: indexType)
    }

    func loadPGC(indexType: Int, retrying failure: HomeFeedFailure? = nil) async {
        guard !Task.isCancelled else { return }
        guard pgcRefreshes[indexType] == nil else {
            if failure == nil { pendingPGCLoads.insert(indexType) }
            return
        }
        if indexType == 1 {
            guard !noMoreAnime else { return }
        } else {
            guard !noMoreMovie else { return }
        }
        let key: HomeFeedKey = .pgc(indexType)
        let requestedPage = indexType == 1 ? animePage : moviePage
        let selection = pgcFilterSelection(for: indexType)
        let kind: FeedLoadKind = requestedPage == 1 ? .initial : .pagination
        guard let token = admit(
            key,
            kind: kind,
            cursor: "page:\(requestedPage)|\(selection.cacheKey)",
            retrying: failure
        ) else {
            recordDuplicate(for: key, kind: kind)
            return
        }
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: kind,
            generation: token.generation,
            page: requestedPage
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = indexType == 1 ? animeItems.isEmpty : movieItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: kind,
                generation: token.generation,
                page: requestedPage,
                outcome: outcome,
                count: indexType == 1 ? animeItems.count : movieItems.count
            )
        }

        let condition = pgcConditionsByType[indexType]
        let resolvedOrder = selection.resolvedOrderForQuery(with: condition)
        let resolvedSort = selection.effectiveSortForQuery
        let activeFilters = selection.activeFilters

        do {
            let result = try await fetchPGCIndex(
                indexType,
                requestedPage,
                20,
                resolvedOrder,
                resolvedSort,
                activeFilters
            )
            guard isCurrent(key, token: token), pgcFilterSelection(for: indexType) == selection else {
                outcome = .superseded
                return
            }
            let items = result.list ?? []
            if indexType == 1 {
                FeedCollectionPolicy.appendDeduplicated(
                    to: &animeItems,
                    incoming: items,
                    id: \.id
                )
                noMoreAnime = (result.hasNext ?? 0) == 0
                animePage = max(animePage, requestedPage + 1)
                if wasEmpty, !animeItems.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: animeItems.count)
                }
            } else {
                FeedCollectionPolicy.appendDeduplicated(
                    to: &movieItems,
                    incoming: items,
                    id: \.id
                )
                noMoreMovie = (result.hasNext ?? 0) == 0
                moviePage = max(moviePage, requestedPage + 1)
                if wasEmpty, !movieItems.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: movieItems.count)
                }
            }
            outcome = .success
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadPGC(\(indexType)) failed: \(error)")
            }
        }
    }

    func loadFollowedBangumi(indexType: Int, retrying failure: HomeFeedFailure? = nil) async {
        guard let mid = followedUserMID() else { return }
        let key: HomeFeedKey = .followed(indexType)
        guard let token = admit(key, kind: .initial, cursor: "followed:\(indexType)", retrying: failure) else {
            recordDuplicate(for: key, kind: .initial)
            return
        }
        let wasEmpty = indexType == 1 ? followedAnime.isEmpty : followedShows.isEmpty
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: .initial,
            generation: token.generation,
            page: nil
        )
        var outcome: FeedLoadOutcome = .failed
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: .initial,
                generation: token.generation,
                page: nil,
                outcome: outcome,
                count: indexType == 1 ? followedAnime.count : followedShows.count
            )
        }

        do {
            let result = try await fetchFollowedBangumi(mid, indexType, 1, 30)
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return
            }
            let items = FeedCollectionPolicy.replaceDeduplicated(result.list ?? [], id: \.seasonId)
            if indexType == 1 {
                followedAnime = items
                if wasEmpty, !followedAnime.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: followedAnime.count)
                }
            } else {
                followedShows = items
                if wasEmpty, !followedShows.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: followedShows.count)
                }
            }
            let firstPageIDs = Set(items.map(\.seasonId))
            if items.count < 30 || (result.total.map { $0 <= items.count } ?? false) {
                paginatedFollowedSeasonIDsByType[indexType] = firstPageIDs
                loadedFollowedIDTypes.insert(indexType)
            } else {
                var merged = paginatedFollowedSeasonIDsByType[indexType] ?? []
                merged.formUnion(firstPageIDs)
                paginatedFollowedSeasonIDsByType[indexType] = merged
            }
            outcome = .success
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] loadFollowedBangumi(\(indexType)) failed: \(error)")
            }
        }
    }

    func applyBangumiFollowSync(_ event: BangumiFollowSyncEvent) {
        let indexType = event.category.rawValue
        var ids = paginatedFollowedSeasonIDsByType[indexType] ?? []
        if event.isFollowed {
            ids.insert(event.seasonId)
            if let summary = event.summary {
                if indexType == 1 {
                    if let idx = followedAnime.firstIndex(where: { $0.seasonId == event.seasonId }) {
                        followedAnime[idx] = summary
                    } else {
                        followedAnime.insert(summary, at: 0)
                    }
                } else {
                    if let idx = followedShows.firstIndex(where: { $0.seasonId == event.seasonId }) {
                        followedShows[idx] = summary
                    } else {
                        followedShows.insert(summary, at: 0)
                    }
                }
            }
        } else {
            ids.remove(event.seasonId)
            if indexType == 1 {
                followedAnime.removeAll { $0.seasonId == event.seasonId }
            } else {
                followedShows.removeAll { $0.seasonId == event.seasonId }
            }
        }
        paginatedFollowedSeasonIDsByType[indexType] = ids
    }

    func loadAllFollowedSeasonIDs(indexType: Int = 1, forceRefresh: Bool = false) async {
        guard !Task.isCancelled, let mid = followedUserMID() else { return }
        if !forceRefresh {
            guard !loadedFollowedIDTypes.contains(indexType),
                  !inFlightFollowedIDTypes.contains(indexType) else {
                return
            }
        }

        let nextGeneration = (followedIDsGeneration[indexType] ?? 0) &+ 1
        followedIDsGeneration[indexType] = nextGeneration
        inFlightFollowedIDTypes.insert(indexType)
        defer {
            if followedIDsGeneration[indexType] == nextGeneration {
                inFlightFollowedIDTypes.remove(indexType)
            }
        }

        let pageSize = 30
        let maxPages = 20
        var collectedIDs = Set<Int>()
        var firstPageItems: [BangumiFollowResult.FollowedBangumi]?

        do {
            for page in 1...maxPages {
                try Task.checkCancellation()
                let result = try await fetchFollowedBangumi(mid, indexType, page, pageSize)
                try Task.checkCancellation()
                guard followedIDsGeneration[indexType] == nextGeneration else { return }

                let items = result.list ?? []
                if page == 1 {
                    firstPageItems = items
                }
                let previousCount = collectedIDs.count
                for item in items {
                    collectedIDs.insert(item.seasonId)
                }

                if items.isEmpty || items.count < pageSize {
                    break
                }
                if let total = result.total, total > 0, page * pageSize >= total {
                    break
                }
                if collectedIDs.count == previousCount {
                    break
                }
            }
            guard followedIDsGeneration[indexType] == nextGeneration else { return }
            if let firstPageItems {
                let deduplicated = FeedCollectionPolicy.replaceDeduplicated(firstPageItems, id: \.seasonId)
                if indexType == 1 {
                    if followedAnime != deduplicated {
                        followedAnime = deduplicated
                    }
                } else {
                    if followedShows != deduplicated {
                        followedShows = deduplicated
                    }
                }
            }
            if paginatedFollowedSeasonIDsByType[indexType] != collectedIDs {
                paginatedFollowedSeasonIDsByType[indexType] = collectedIDs
            }
            loadedFollowedIDTypes.insert(indexType)
        } catch {
            guard followedIDsGeneration[indexType] == nextGeneration else { return }
            if !forceRefresh, !collectedIDs.isEmpty {
                var merged = paginatedFollowedSeasonIDsByType[indexType] ?? []
                let beforeCount = merged.count
                merged.formUnion(collectedIDs)
                if merged.count != beforeCount {
                    paginatedFollowedSeasonIDsByType[indexType] = merged
                }
            }
            if !(Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true) {
                PlayerLog.log("[HomeVM] loadAllFollowedSeasonIDs(\(indexType)) failed: \(error)")
            }
        }
    }

    func refreshPGC(indexType: Int, retrying failure: HomeFeedFailure? = nil) async {
        let key: HomeFeedKey = .pgc(indexType)
        let selection = pgcFilterSelection(for: indexType)
        guard let token = supersedeAndAdmit(
            key,
            kind: .refresh,
            cursor: "page:1|\(selection.cacheKey)",
            retrying: failure
        ) else { return }
        pgcRefreshes[indexType] = token
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home,
            kind: .refresh,
            generation: token.generation,
            page: 1
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = indexType == 1 ? animeItems.isEmpty : movieItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID,
                screen: .home,
                kind: .refresh,
                generation: token.generation,
                page: 1,
                outcome: outcome,
                count: indexType == 1 ? animeItems.count : movieItems.count
            )
            settlePGCRefresh(indexType: indexType, token: token)
        }

        let condition = pgcConditionsByType[indexType]
        let resolvedOrder = selection.resolvedOrderForQuery(with: condition)
        let resolvedSort = selection.effectiveSortForQuery
        let activeFilters = selection.activeFilters
        let fetcher = fetchPGCIndex
        let fetch = Task {
            try await fetcher(
                indexType,
                1,
                20,
                resolvedOrder,
                resolvedSort,
                activeFilters
            )
        }
        do {
            let result = try await fetch.value
            let items = result.list ?? []
            guard isCurrent(key, token: token), pgcFilterSelection(for: indexType) == selection else {
                outcome = .superseded
                return
            }
            if indexType == 1 {
                animeItems = FeedCollectionPolicy.replaceDeduplicated(items, id: \.id)
                noMoreAnime = (result.hasNext ?? 0) == 0
                animePage = 2
                if wasEmpty, !animeItems.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: animeItems.count)
                }
            } else {
                movieItems = FeedCollectionPolicy.replaceDeduplicated(items, id: \.id)
                noMoreMovie = (result.hasNext ?? 0) == 0
                moviePage = 2
                if wasEmpty, !movieItems.isEmpty {
                    FeedPerformanceSignposts.firstContent(.home, generation: token.generation, count: movieItems.count)
                }
            }
            outcome = .success
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] refreshPGC(\(indexType)) failed (keeping current items): \(error)")
            }
        }
    }

    @discardableResult
    func refresh(retrying failure: HomeFeedFailure? = nil) async -> RecommendationRefreshResult {
        let key: HomeFeedKey = .recommended
        guard let token = supersedeAndAdmit(key, kind: .refresh, cursor: "fresh:1", retrying: failure) else {
            return .unchanged
        }
        recommendationRefresh = token
        let signpostID = FeedPerformanceSignposts.begin(
            screen: .home, kind: .refresh, generation: token.generation, page: 1
        )
        var outcome: FeedLoadOutcome = .failed
        let wasEmpty = recommendedItems.isEmpty
        defer {
            finish(key, token: token, succeeded: outcome == .success)
            FeedPerformanceSignposts.end(
                signpostID, screen: .home, kind: .refresh, generation: token.generation,
                page: 1, outcome: outcome, count: recommendedItems.count
            )
            settleRecommendationRefresh(token)
        }

        do {
            guard let batch = try await collectRecommendationBatch(token) else {
                outcome = .superseded
                return .unchanged
            }
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return .unchanged
            }
            guard !batch.items.isEmpty else {
                outcome = .success
                return .unchanged
            }
            let preparedRaw = try await rawRecommendationFeed.prepending(batch.items)
            let prepared = try await recommendationFeed.prepending(batch.items)
            try Task.checkCancellation()
            guard isCurrent(key, token: token) else {
                outcome = .superseded
                return .unchanged
            }
            rawRecommendationFeed = preparedRaw.feed
            recommendationFeed = prepared.feed
            isShowingCachedSnapshot = false
            freshIdx = max(freshIdx, batch.lastRequestIndex + 1)
            persistRecommendationSnapshot()
            outcome = .success
            if wasEmpty {
                FeedPerformanceSignposts.firstContent(
                    .home, generation: token.generation, count: recommendedItems.count
                )
            }
            return .published(prepared.generationID)
        } catch {
            if !isCurrent(key, token: token) {
                outcome = .superseded
            } else if Task.isCancelled || error is CancellationError || (error as? BiliError)?.isCancellation == true {
                outcome = .cancelled
            } else {
                publishFailure(key, token: token, error: error)
                PlayerLog.log("[HomeVM] refresh failed (keeping current items): \(error)")
            }
            return .unchanged
        }
    }

    private func collectRecommendationBatch(
        _ token: FeedLoadToken
    ) async throws -> (items: [RecommendResult.RecommendItem], lastRequestIndex: Int)? {
        var candidates: [RecommendResult.RecommendItem] = []
        var lastRequestIndex = 0
        for index in 1...Self.refreshRequestLimit {
            try Task.checkCancellation()
            guard isCurrent(.recommended, token: token) else { return nil }
            let result = try await fetchRecommendations(index, Self.refreshCardLimit - candidates.count)
            try Task.checkCancellation()
            guard isCurrent(.recommended, token: token) else { return nil }
            lastRequestIndex = index
            let rawItems = result.item ?? []
            Self.recordRecommendMetadata(rawItems)
            let visibleRawItems = rawItems.filter { !shouldHideRecommendItem($0) }
            let accepted = try await recommendationFeed.newItems(
                from: visibleRawItems, excluding: candidates, limit: Self.refreshCardLimit - candidates.count
            )
            try Task.checkCancellation()
            guard isCurrent(.recommended, token: token) else { return nil }
            candidates.append(contentsOf: accepted)
            if candidates.count == Self.refreshCardLimit || rawItems.isEmpty { break }
        }
        return (candidates, lastRequestIndex)
    }

    private func settleRecommendationRefresh(_ token: FeedLoadToken) {
        guard recommendationRefresh == token else { return }
        recommendationRefresh = nil
        guard pendingRecommendationLoad else { return }
        Task { [weak self] in
            guard let self, self.recommendationRefresh == nil,
                  self.isCurrent(.recommended, token: token), self.pendingRecommendationLoad else { return }
            self.pendingRecommendationLoad = false
            await self.loadRecommended()
        }
    }

    private func settlePopularRefresh(_ token: FeedLoadToken) {
        guard popularRefresh == token else { return }
        popularRefresh = nil
        guard pendingPopularLoad else { return }
        Task { [weak self] in
            guard let self, self.popularRefresh == nil,
                  self.isCurrent(.popular, token: token), self.pendingPopularLoad else { return }
            self.pendingPopularLoad = false
            await self.loadPopular()
        }
    }

    private func settlePGCRefresh(indexType: Int, token: FeedLoadToken) {
        guard pgcRefreshes[indexType] == token else { return }
        pgcRefreshes[indexType] = nil
        guard pendingPGCLoads.contains(indexType) else { return }
        Task { [weak self] in
            guard let self, self.pgcRefreshes[indexType] == nil,
                  self.isCurrent(.pgc(indexType), token: token),
                  self.pendingPGCLoads.contains(indexType) else { return }
            self.pendingPGCLoads.remove(indexType)
            await self.loadPGC(indexType: indexType)
        }
    }

    private func hasContent(for key: HomeFeedKey) -> Bool {
        switch key {
        case .recommended: !recommendedItems.isEmpty
        case .popular: !popularItems.isEmpty
        case .weeklySeries: !weeklyItems.isEmpty
        case .mustWatchClassics: !classicsItems.isEmpty
        case .ranking: !rankingItems.isEmpty
        case .pgc(1): !animeItems.isEmpty
        case .pgc: !movieItems.isEmpty
        case .followed(1): !followedAnime.isEmpty
        case .followed: !followedShows.isEmpty
        }
    }

    private func updateFeedback(
        for key: HomeFeedKey,
        mutate: (inout HomeFeedFeedback) -> Void
    ) {
        var next = feedback(for: key)
        mutate(&next)
        next.isLoading = !hasContent(for: key) && (admissions[key]?.hasInFlight ?? false)
        setFeedback(next, for: key)
    }

    private func setFeedback(_ next: HomeFeedFeedback, for key: HomeFeedKey) {
        switch key {
        case .recommended:
            if recommendedFeedback != next { recommendedFeedback = next }
        case .popular:
            if popularFeedback != next { popularFeedback = next }
        case .weeklySeries:
            if weeklySeriesFeedback != next { weeklySeriesFeedback = next }
        case .mustWatchClassics:
            if classicsFeedback != next { classicsFeedback = next }
        case .ranking:
            if rankingFeedback != next { rankingFeedback = next }
        case .pgc(1):
            if animeFeedback != next { animeFeedback = next }
        case .pgc:
            if movieFeedback != next { movieFeedback = next }
        case .followed(1):
            if followedAnimeFeedback != next { followedAnimeFeedback = next }
        case .followed:
            if followedShowsFeedback != next { followedShowsFeedback = next }
        }
    }

    private func admit(
        _ key: HomeFeedKey,
        kind: FeedLoadKind,
        cursor: String,
        retrying failure: HomeFeedFailure? = nil
    ) -> FeedLoadToken? {
        guard canRetry(failure, key: key, kind: kind, cursor: cursor) else { return nil }
        var policy = admissions[key, default: FeedLoadAdmission()]
        let token = policy.admit(kind: kind, cursor: cursor)
        admissions[key] = policy
        if token != nil {
            updateFeedback(for: key) { $0.failure = nil }
        }
        return token
    }

    private func supersedeAndAdmit(
        _ key: HomeFeedKey,
        kind: FeedLoadKind,
        cursor: String,
        retrying failure: HomeFeedFailure? = nil
    ) -> FeedLoadToken? {
        guard canRetry(failure, key: key, kind: kind, cursor: cursor) else { return nil }
        var policy = admissions[key, default: FeedLoadAdmission()]
        let token = policy.supersedeAndAdmit(kind: kind, cursor: cursor)
        admissions[key] = policy
        updateFeedback(for: key) { $0.failure = nil }
        return token
    }

    private func canRetry(
        _ failure: HomeFeedFailure?,
        key: HomeFeedKey,
        kind: FeedLoadKind,
        cursor: String
    ) -> Bool {
        guard let failure else { return true }
        return failure.key == key && failure.token.kind == kind && failure.token.cursor == cursor
            && feedback(for: key).failure == failure && isCurrent(key, token: failure.token)
    }

    private func publishFailure(_ key: HomeFeedKey, token: FeedLoadToken, error: any Error) {
        updateFeedback(for: key) {
            $0.failure = HomeFeedFailure(
                key: key, token: token, message: error.localizedDescription
            )
        }
    }

    private func isCurrent(_ key: HomeFeedKey, token: FeedLoadToken) -> Bool {
        admissions[key]?.isCurrent(token) ?? false
    }

    private func finish(_ key: HomeFeedKey, token: FeedLoadToken, succeeded: Bool) {
        var policy = admissions[key, default: FeedLoadAdmission()]
        policy.finish(token, succeeded: succeeded)
        admissions[key] = policy
        if succeeded, isCurrent(key, token: token) {
            updateFeedback(for: key) {
                $0.hasSucceeded = true
                $0.failure = nil
            }
        } else {
            updateFeedback(for: key) { _ in }
        }
    }

    private func persistRecommendationSnapshot() {
        guard !recommendedItems.isEmpty else { return }
        snapshotStore.save(recommendedItems, forAccountScope: snapshotAccountScope())
    }

    private func recordDuplicate(for key: HomeFeedKey, kind: FeedLoadKind) {
        let policy = admissions[key, default: FeedLoadAdmission()]
        FeedPerformanceSignposts.duplicateSuppressed(
            .home,
            kind: kind,
            generation: policy.generation,
            count: policy.duplicateSuppressionCount
        )
    }

    func reapplyContentFilters() {
        if !rawRecommendationFeed.items.isEmpty {
            let visibleRecommended = rawRecommendationFeed.items.filter { !shouldHideRecommendItem($0) }
            if visibleRecommended.map(\.id) != recommendationFeed.items.map(\.id) {
                recommendationFeed = RecommendationFeed.hydrated(from: visibleRecommended)
            }
        }
        if !rawPopularItems.isEmpty {
            let visiblePopular = rawPopularItems.filter { !shouldHidePopularItem($0) }
            if visiblePopular.map(\.id) != popularItems.map(\.id) {
                popularItems = visiblePopular
            }
        }
        if !rawWeeklyItems.isEmpty {
            let visibleWeekly = rawWeeklyItems.filter { !shouldHideCuratedItem($0) }
            if visibleWeekly.map(\.id) != weeklyItems.map(\.id) {
                weeklyItems = visibleWeekly
            }
        }
        if !rawClassicsItems.isEmpty {
            let visibleClassics = rawClassicsItems.filter { !shouldHideCuratedItem($0) }
            if visibleClassics.map(\.id) != classicsItems.map(\.id) {
                classicsItems = visibleClassics
            }
        }
        if !rawRankingItems.isEmpty {
            let visibleRanking = rawRankingItems.filter { !shouldHideRankingItem($0) }
            if visibleRanking.map(\.id) != rankingItems.map(\.id) {
                rankingItems = visibleRanking
            }
        }
    }

    private func shouldHideRecommendItem(_ item: RecommendResult.RecommendItem) -> Bool {
        contentFilterStore.shouldHideVideo(
            aid: item.id,
            bvid: item.bvid,
            mid: item.owner?.mid,
            title: item.title
        )
    }

    private func shouldHidePopularItem(_ item: VideoCard) -> Bool {
        contentFilterStore.shouldHideVideo(
            aid: item.aid,
            bvid: item.bvid,
            mid: item.owner.mid,
            title: item.title
        )
    }

    private func shouldHideCuratedItem(_ item: CuratedVideoItem) -> Bool {
        contentFilterStore.shouldHideVideo(
            aid: item.aid,
            bvid: item.bvid,
            mid: item.owner.mid,
            title: item.title
        )
    }

    private func shouldHideRankingItem(_ item: RankingResult.RankItem) -> Bool {
        contentFilterStore.shouldHideVideo(
            aid: item.aid,
            bvid: item.bvid,
            mid: item.owner?.mid,
            title: item.title
        )
    }

    private static func recordRecommendMetadata(_ items: [RecommendResult.RecommendItem]) {
        let registry = VideoCardFilterMetadataStore.shared
        for item in items {
            registry.record(VideoCardFilterMetadata(
                aid: item.id,
                bvid: item.bvid,
                title: item.title,
                ownerMid: item.owner?.mid,
                ownerName: item.owner?.name ?? "",
                ownerFace: item.owner?.face
            ))
        }
    }

    private static func recordPopularMetadata(_ items: [VideoCard]) {
        let registry = VideoCardFilterMetadataStore.shared
        for item in items {
            registry.record(VideoCardFilterMetadata(
                aid: item.aid,
                bvid: item.bvid,
                title: item.title,
                ownerMid: item.owner.mid,
                ownerName: item.owner.name,
                ownerFace: item.owner.face
            ))
        }
    }

    private static func recordCuratedMetadata(_ items: [CuratedVideoItem]) {
        let registry = VideoCardFilterMetadataStore.shared
        for item in items {
            registry.record(VideoCardFilterMetadata(
                aid: item.aid,
                bvid: item.bvid,
                title: item.title,
                ownerMid: item.owner.mid,
                ownerName: item.owner.name,
                ownerFace: item.owner.face
            ))
        }
    }

    private static func recordRankingMetadata(_ items: [RankingResult.RankItem]) {
        let registry = VideoCardFilterMetadataStore.shared
        for item in items {
            registry.record(VideoCardFilterMetadata(
                aid: item.aid,
                bvid: item.bvid,
                title: item.title,
                ownerMid: item.owner?.mid,
                ownerName: item.owner?.name ?? "",
                ownerFace: item.owner?.face
            ))
        }
    }
}

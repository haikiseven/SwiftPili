import Foundation
import Observation

enum BangumiDetailReactivationPolicy {
    struct Facts: Equatable, Sendable {
        let requestedSeasonId: Int
        let loadedSeasonId: Int?
        let hasLoadedMetadata: Bool
        let screenAid: Int?
        let screenCid: Int?
        let screenReportedFailure: Bool
        let requestedOwner: String
        let retainedLeaseOwner: String?
        let retainedLeaseIsCurrentOwner: Bool
        let targetMode: PlayerMode
        let targetSource: PlayerViewModel.StreamSource
        let playerMode: PlayerMode
        let playerAid: Int?
        let playerCid: Int?
        let playerSource: PlayerViewModel.StreamSource
        let playerHasSource: Bool
        let playerReportedFailure: Bool
    }

    static func isAlreadyLive(_ facts: Facts) -> Bool {
        let targetMatchesLoadedContent = facts.loadedSeasonId == facts.requestedSeasonId
            && facts.loadedSeasonId != nil
        return PlayerDetailReactivationPolicy.isAlreadyLive(
            .init(
                targetMatchesLoadedContent: targetMatchesLoadedContent,
                hasLoadedMetadata: facts.hasLoadedMetadata,
                screenAid: facts.screenAid,
                screenCid: facts.screenCid,
                screenReportedFailure: facts.screenReportedFailure,
                requestedOwner: facts.requestedOwner,
                retainedLeaseOwner: facts.retainedLeaseOwner,
                retainedLeaseIsCurrentOwner: facts.retainedLeaseIsCurrentOwner,
                targetMode: facts.targetMode,
                targetSource: facts.targetSource,
                playerMode: facts.playerMode,
                playerAid: facts.playerAid,
                playerCid: facts.playerCid,
                playerSource: facts.playerSource,
                playerHasSource: facts.playerHasSource,
                playerReportedFailure: facts.playerReportedFailure
            )
        )
    }
}

enum BangumiCachedJumpDecision: Equatable, Sendable {
    case noJumpRequested
    case alreadySelected
    case switchToCachedEpisode(episodeId: Int)
    case reloadSeasonForMissingEpisode(episodeId: Int)

    static func evaluate(
        pendingJumpEpisodeId: Int?,
        selectedEpisodeId: Int?,
        cachedSeason: PGCSeasonInfo?
    ) -> Self {
        guard let pendingJumpEpisodeId else {
            return .noJumpRequested
        }
        if let selectedEpisodeId, pendingJumpEpisodeId == selectedEpisodeId {
            return .alreadySelected
        }
        if let cachedSeason, cachedSeason.episode(withId: pendingJumpEpisodeId) != nil {
            return .switchToCachedEpisode(episodeId: pendingJumpEpisodeId)
        }
        return .reloadSeasonForMissingEpisode(episodeId: pendingJumpEpisodeId)
    }
}

enum BangumiEpisodeSelectionPolicy {
    enum Action: Equatable, Sendable {
        case ignore
        case resumePlayback
        case restartFromBeginning
        case loadEpisode
    }

    struct Facts: Equatable, Sendable {
        let selectedEpisodeId: Int?
        let currentEpisodeAid: Int?
        let targetEpisodeId: Int
        let targetAid: Int
        let targetCid: Int
        let hasCurrentLease: Bool
        let playerMode: PlayerMode
        let playerAid: Int?
        let playerCid: Int?
        let playerSource: PlayerViewModel.StreamSource
        let playerHasSource: Bool
        let playerHasError: Bool
        let playerIsPlaying: Bool
        let playerIsEnded: Bool
    }

    static func action(for facts: Facts) -> Action {
        guard facts.hasCurrentLease,
              facts.selectedEpisodeId == facts.targetEpisodeId,
              facts.currentEpisodeAid == facts.targetAid,
              facts.playerMode == .vod,
              facts.playerAid == facts.targetAid,
              facts.playerCid == facts.targetCid,
              facts.playerSource == .pgc(epId: facts.targetEpisodeId),
              facts.playerHasSource,
              !facts.playerHasError else {
            return .loadEpisode
        }
        if facts.playerIsEnded {
            return .restartFromBeginning
        }
        if !facts.playerIsPlaying {
            return .resumePlayback
        }
        return .ignore
    }
}

@MainActor
@Observable
final class BangumiViewModel {
    struct ExtraSection: Identifiable, Sendable {
        let id: String
        let title: String
        let episodes: [PGCSeasonInfo.Episode]
    }

    var season: PGCSeasonInfo? {
        didSet { rebuildSeasonCaches() }
    }
    var selectedEpisodeId: Int?
    var isLoading = false
    var error: String?
    var isFollowed = false
    var followStatus: BangumiFollowStatus?
    var isUpdatingFollow = false

    var showContinueBanner = false
    private(set) var playerLease: PlayerOwnerLease?
    private(set) var resumeEpisode: PGCSeasonInfo.Episode?
    private var resumeSeconds: TimeInterval?
    private var bannerDismissTask: Task<Void, Never>?
    private var startupTraceToken: StartupTrace.Token?

    private var seasonId = 0
    private var loadedSeasonId: Int?
    private var acceptedHistoryEpisode: BangumiHistoryEpisode?
    private var episodePlaybackRequestSerial: UInt64 = 0
    private var fetchedSkipSegments: [Int: [PlaybackSkipSegment]] = [:] {
        didSet { skipSegmentsRevision &+= 1 }
    }

    @ObservationIgnored private var cachedExtraSections: [ExtraSection] = []
    @ObservationIgnored private var cachedAllEpisodes: [PGCSeasonInfo.Episode] = []
    @ObservationIgnored private var cachedPlayableEpisodes: [PGCSeasonInfo.Episode] = []
    @ObservationIgnored private var cachedEpisodesById: [Int: PGCSeasonInfo.Episode] = [:]
    @ObservationIgnored private var seasonCacheRevision: UInt64 = 0
    @ObservationIgnored private var skipSegmentsRevision: UInt64 = 0

    private struct InstalledQueueKey: Equatable {
        let playerObjectID: ObjectIdentifier
        let seasonId: Int
        let seasonCacheRevision: UInt64
        let episodeId: Int?
        let skipSegmentsRevision: UInt64
    }

    @ObservationIgnored private var lastInstalledQueueKey: InstalledQueueKey?
    @ObservationIgnored private var lastInstalledQueue: PlaybackQueueContext?

    var extraSections: [ExtraSection] {
        guard season != nil else { return [] }
        return cachedExtraSections
    }

    var allEpisodes: [PGCSeasonInfo.Episode] {
        guard season != nil else { return [] }
        return cachedAllEpisodes
    }

    var selectedEpisode: PGCSeasonInfo.Episode? {
        guard season != nil, let selectedEpisodeId else { return nil }
        return cachedEpisodesById[selectedEpisodeId]
    }

    private func rebuildSeasonCaches() {
        seasonCacheRevision &+= 1
        lastInstalledQueueKey = nil
        lastInstalledQueue = nil
        guard let season else {
            cachedExtraSections = []
            cachedAllEpisodes = []
            cachedPlayableEpisodes = []
            cachedEpisodesById = [:]
            return
        }
        let sections = Self.extraSections(from: season)
        let all = season.allEpisodes
        let mainEpisodes = season.episodes ?? []
        let sectionEpisodes = sections.flatMap(\.episodes)
        let playable = (mainEpisodes + sectionEpisodes).filter { $0.aid != nil && $0.cid != nil }
        var byId: [Int: PGCSeasonInfo.Episode] = [:]
        byId.reserveCapacity(all.count)
        for ep in all where byId[ep.id] == nil {
            byId[ep.id] = ep
        }
        cachedExtraSections = sections
        cachedAllEpisodes = all
        cachedPlayableEpisodes = playable
        cachedEpisodesById = byId
    }

    var currentEpisodeTitle: String? {
        guard let raw = selectedEpisode?.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var shareURL: URL? {
        Self.shareURL(seasonId: seasonId, selectedEpisodeId: selectedEpisodeId)
    }

    static func shareURL(seasonId: Int, selectedEpisodeId: Int?) -> URL? {
        if let epId = selectedEpisodeId, epId > 0 {
            return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epId)")
        }
        guard seasonId > 0 else { return nil }
        return URL(string: "https://www.bilibili.com/bangumi/play/ss\(seasonId)")
    }

    static func extraSections(from season: PGCSeasonInfo) -> [ExtraSection] {
        var seenEpisodeIds = Set((season.episodes ?? []).map(\.id))
        var result: [ExtraSection] = []
        for (offset, section) in (season.sections ?? []).enumerated() {
            let uniqueEpisodes = (section.episodes ?? []).filter { episode in
                seenEpisodeIds.insert(episode.id).inserted
            }
            guard !uniqueEpisodes.isEmpty else { continue }
            let trimmedTitle = section.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = trimmedTitle.isEmpty ? String(localized: "Extras") : trimmedTitle
            let stableId = section.id.map { "section-\($0)" } ?? "section-idx-\(offset)"
            result.append(ExtraSection(id: stableId, title: title, episodes: uniqueEpisodes))
        }
        return result
    }

    static func playableEpisodes(from season: PGCSeasonInfo) -> [PGCSeasonInfo.Episode] {
        let mainEpisodes = season.episodes ?? []
        let sectionEpisodes = extraSections(from: season).flatMap(\.episodes)
        return (mainEpisodes + sectionEpisodes).filter { $0.aid != nil && $0.cid != nil }
    }

    static func skipSegments(for episode: PGCSeasonInfo.Episode) -> [PlaybackSkipSegment] {
        var segments: [PlaybackSkipSegment] = []
        if let op = episode.skip?.op, let start = op.start, let end = op.end, end > start {
            segments.append(PlaybackSkipSegment(label: "OP", start: Double(start), end: Double(end)))
        }
        if let ed = episode.skip?.ed, let start = ed.start, let end = ed.end, end > start {
            segments.append(PlaybackSkipSegment(label: "ED", start: Double(start), end: Double(end)))
        }
        return segments
    }

    static func buildPlaybackQueue(
        season: PGCSeasonInfo,
        seasonId: Int,
        currentEpisodeId: Int?,
        overrideSkipSegments: [Int: [PlaybackSkipSegment]] = [:],
        playableEpisodes precomputedEpisodes: [PGCSeasonInfo.Episode]? = nil
    ) -> PlaybackQueueContext? {
        let episodes = precomputedEpisodes ?? playableEpisodes(from: season)
        guard !episodes.isEmpty else { return nil }
        let trimmedSeasonTitle = season.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let queueTitle = trimmedSeasonTitle?.isEmpty == false ? trimmedSeasonTitle : nil
        let seasonTitle = queueTitle ?? String(localized: "Anime")
        let items: [PlaybackQueueItem] = episodes.compactMap { episode in
            guard let aid = episode.aid, let cid = episode.cid else { return nil }
            let rawCover = episode.cover ?? season.cover
            let cover = rawCover?.isEmpty == false ? rawCover : nil
            let segments = overrideSkipSegments[episode.id] ?? skipSegments(for: episode)
            return PlaybackQueueItem(
                id: "pgc-\(seasonId)-\(episode.id)",
                aid: aid,
                cid: cid,
                bvid: episode.bvid,
                title: seasonTitle,
                artist: episode.displayTitle,
                coverURL: cover,
                duration: nil,
                isPortraitHint: nil,
                source: .pgc(epId: episode.id),
                originRoute: .bangumiDetail(seasonId, zoom: .none),
                originScreenRoute: .bangumi(seasonId),
                opEdSegments: segments,
                pgcSeasonType: season.type
            )
        }
        guard !items.isEmpty else { return nil }
        let selectedIndex: Int = if let currentEpisodeId {
            items.firstIndex(where: { $0.source == .pgc(epId: currentEpisodeId) }) ?? 0
        } else {
            0
        }
        return PlaybackQueueContext(
            kind: .bangumiSeason(seasonId: seasonId),
            items: items,
            currentIndex: selectedIndex,
            queueTitle: queueTitle
        )
    }

    static func updatingQueue(
        _ queue: PlaybackQueueContext,
        seasonId: Int,
        episodeId: Int,
        opEdSegments: [PlaybackSkipSegment]
    ) -> PlaybackQueueContext {
        guard case .bangumiSeason(let queueSeasonId) = queue.kind,
              queueSeasonId == seasonId,
              let index = queue.items.firstIndex(where: { $0.source == .pgc(epId: episodeId) }) else {
            return queue
        }
        let existing = queue.items[index]
        guard existing.opEdSegments != opEdSegments else { return queue }
        var updated = queue
        updated.items[index] = PlaybackQueueItem(
            id: existing.id,
            aid: existing.aid,
            cid: existing.cid,
            bvid: existing.bvid,
            title: existing.title,
            artist: existing.artist,
            coverURL: existing.coverURL,
            duration: existing.duration,
            isPortraitHint: existing.isPortraitHint,
            aspectRatioHint: existing.aspectRatioHint,
            source: existing.source,
            originRoute: existing.originRoute,
            originScreenRoute: existing.originScreenRoute,
            opEdSegments: opEdSegments,
            pgcSeasonType: existing.pgcSeasonType,
            partIndex: existing.partIndex,
            partCount: existing.partCount,
            partTitle: existing.partTitle
        )
        return updated
    }

    static func matchingEpisode(
        in season: PGCSeasonInfo,
        source: PlayerViewModel.StreamSource,
        aid: Int?,
        cid: Int?
    ) -> PGCSeasonInfo.Episode? {
        if case .pgc(let epId) = source,
           let byEpId = season.episode(withId: epId) {
            return byEpId
        }
        if let aid, let cid,
           let byAidCid = season.allEpisodes.first(where: { $0.aid == aid && $0.cid == cid }) {
            return byAidCid
        }
        return nil
    }

    static func matchingReturnEpisode(
        in episodes: [PGCSeasonInfo.Episode],
        for pending: PendingMiniPlayerReturnVOD
    ) -> PGCSeasonInfo.Episode? {
        if case .pgc(let epId) = pending.source,
           let byEpId = episodes.first(where: { $0.id == epId }) {
            return byEpId
        }
        return episodes.first(where: { $0.aid == pending.aid && $0.cid == pending.cid })
    }

    func load(seasonId: Int, historyEpisode: BangumiHistoryEpisode? = nil) async {
        guard !Task.isCancelled else { return }
        let owner = PlayerViewModel.pgcOwner(seasonId)
        let initialHistoryEpisode = historyEpisode == acceptedHistoryEpisode ? nil : historyEpisode
        let scheduleJump = BangumiEpisodeJumpRequest.shared
        let pendingJumpEpisodeId: Int?
        if historyEpisode != nil {
            // History carries its own episode intent. Retire any older jump for this season before awaiting.
            if initialHistoryEpisode != nil { _ = scheduleJump.consumePreferredEpisodeId(forSeasonId: seasonId) }
            pendingJumpEpisodeId = nil
        } else {
            pendingJumpEpisodeId = scheduleJump.peekPreferredEpisodeId(forSeasonId: seasonId)
        }
        if initialHistoryEpisode == nil, isLiveReactivation(seasonId: seasonId, owner: owner) {
            let jumpDecision = BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: pendingJumpEpisodeId,
                selectedEpisodeId: selectedEpisodeId,
                cachedSeason: season
            )
            switch jumpDecision {
            case .switchToCachedEpisode(let targetEpisodeId):
                if let targetEpisode = season?.episode(withId: targetEpisodeId) {
                    _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                    PlayerLog.log(
                        "[BangumiVM] live reactivation switched to requested schedule episode " +
                        "\(targetEpisode.indexLabel) (epId=\(targetEpisode.id))"
                    )
                    await play(episode: targetEpisode)
                    return
                }
            case .reloadSeasonForMissingEpisode(let missingEpisodeId):
                PlayerLog.log(
                    "[BangumiVM] requested schedule episode epId=\(missingEpisodeId) " +
                    "missing from cached season \(seasonId) — reloading season metadata"
                )
            case .alreadySelected:
                _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                completeLiveReactivationNoOp(owner: owner)
                return
            case .noJumpRequested:
                completeLiveReactivationNoOp(owner: owner)
                return
            }
        }
        if initialHistoryEpisode == nil,
           loadedSeasonId == seasonId,
           let cachedSeason = season,
           error == nil,
           let lease = playerLease,
           PlayerViewModel.shared.isCurrentOwner(lease),
           let pendingReturn = PlayerViewModel.shared.pendingMiniPlayerReturnVOD(
               forSeasonId: seasonId,
               ownerLease: lease
           ) {
            let jumpDecision = BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: pendingJumpEpisodeId,
                selectedEpisodeId: nil,
                cachedSeason: cachedSeason
            )
            switch jumpDecision {
            case .switchToCachedEpisode(let targetEpisodeId):
                if let targetEpisode = cachedSeason.episode(withId: targetEpisodeId) {
                    _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                    PlayerLog.log(
                        "[BangumiVM] mini-player return honored requested schedule episode " +
                        "\(targetEpisode.indexLabel) (epId=\(targetEpisode.id))"
                    )
                    await play(episode: targetEpisode)
                    return
                }
            case .reloadSeasonForMissingEpisode(let missingEpisodeId):
                PlayerLog.log(
                    "[BangumiVM] mini-player return bypassed — schedule epId=\(missingEpisodeId) " +
                    "missing from cached season \(seasonId), reloading season metadata"
                )
            case .alreadySelected, .noJumpRequested:
                if let matchingEpisode = Self.matchingReturnEpisode(
                    in: cachedSeason.allEpisodes,
                    for: pendingReturn
                ) {
                    PlayerLog.log(
                        "[BangumiVM] mini-player return advanced to \(matchingEpisode.indexLabel) " +
                        "(epId=\(matchingEpisode.id) aid=\(pendingReturn.aid) cid=\(pendingReturn.cid))"
                    )
                    await play(episode: matchingEpisode)
                    return
                }
            }
        }
        if loadedSeasonId != nil && loadedSeasonId != seasonId {
            season = nil
            loadedSeasonId = nil
            selectedEpisodeId = nil
            currentEpisodeAid = nil
            fetchedSkipSegments = [:]
            dismissContinueBanner()
            resetCommentsForEpisodeChange()
        }
        episodePlaybackRequestSerial &+= 1
        self.seasonId = seasonId
        let departures = routeDepartures
        let metadataAccount = BlocklistManager.AccountSource.capture()
        isLoading = true
        error = nil
        let traceToken = StartupTrace.begin("pgc-detail")
        startupTraceToken = traceToken
        let lease = PlayerViewModel.shared.claimOwnerLease(owner: owner)
        playerLease = lease
        defer {
            if playerLease == lease, routeDepartures == departures { isLoading = false }
        }

        do {
            let requestedEpisodeId = initialHistoryEpisode?.id ?? pendingJumpEpisodeId
            let info = try await PGCAPI.getSeason(seasonId: seasonId, episodeId: requestedEpisodeId)
            guard !Task.isCancelled, admitsLoad(departures: departures, lease: lease) else { return }
            let historySelection: (hint: BangumiHistoryEpisode, episode: PGCSeasonInfo.Episode)?
            if let history = initialHistoryEpisode {
                guard info.seasonId == seasonId,
                      let episode = info.episode(withId: history.id),
                      let aid = episode.aid, aid > 0, let cid = episode.cid, cid > 0 else {
                    error = String(localized: "Episode unavailable")
                    PlayerViewModel.shared.endOwnerPlayback(lease: lease)
                    StartupTrace.abort("history-episode-unavailable", token: traceToken)
                    return
                }
                historySelection = (history, episode)
            } else {
                historySelection = nil
            }
            season = info
            loadedSeasonId = seasonId
            fetchedSkipSegments = [:]
            applyUserStatus(info.userStatus)
            if AuthManager.shared.isLoggedIn, info.userStatus?.follow == nil {
                let targetSeasonId = seasonId
                Task { [weak self] in
                    await self?.refreshFollowStatus(seasonId: targetSeasonId)
                }
            }
            let cloudProgress = metadataAccount == BlocklistManager.AccountSource.capture()
                ? info.userStatus?.progress : nil
            if let historySelection {
                let seasonResume = cloudProgress?.lastEpId == historySelection.episode.id
                    ? cloudProgress?.lastTime.map(TimeInterval.init) : nil
                await play(
                    episode: historySelection.episode,
                    cloudFallbackSeconds: seasonResume,
                    historyEpisode: historySelection.hint
                )
                return
            }
            if let preferredEpisodeId = pendingJumpEpisodeId {
                _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                guard let episode = info.episode(withId: preferredEpisodeId) else {
                    error = String(localized: "Episode unavailable")
                    PlayerViewModel.shared.endOwnerPlayback(lease: lease)
                    StartupTrace.abort("requested-episode-unavailable", token: traceToken)
                    return
                }
                let seasonResume = cloudProgress?.lastEpId == episode.id
                    ? cloudProgress?.lastTime.map(TimeInterval.init) : nil
                await play(episode: episode, cloudFallbackSeconds: seasonResume)
                return
            }
            let allEpisodes = info.allEpisodes
            let mainEpisodes = info.episodes ?? []
            let episodes = mainEpisodes.isEmpty ? allEpisodes : mainEpisodes
            guard let initialEpisode = episodes.first(where: { $0.aid != nil && $0.cid != nil })
                ?? allEpisodes.first(where: { $0.aid != nil && $0.cid != nil })
                ?? episodes.first else {
                _ = BangumiEpisodeJumpRequest.shared.consumePreferredEpisodeId(forSeasonId: seasonId)
                error = String(localized: "This season has no playable episodes.")
                PlayerViewModel.shared.endOwnerPlayback(lease: lease)
                StartupTrace.abort("no-playable-episode", token: traceToken)
                return
            }

            if let pendingReturn = PlayerViewModel.shared.pendingMiniPlayerReturnVOD(
                forSeasonId: seasonId,
                ownerLease: lease
            ),
               let matchingEpisode = Self.matchingReturnEpisode(in: allEpisodes, for: pendingReturn) {
                PlayerLog.log(
                    "[BangumiVM] mini-player return matched \(matchingEpisode.indexLabel) " +
                    "(epId=\(matchingEpisode.id) aid=\(pendingReturn.aid) cid=\(pendingReturn.cid))"
                )
                await play(episode: matchingEpisode)
                return
            }

            if historyEpisode != nil, let selectedEpisode {
                await play(episode: selectedEpisode)
                return
            }

            let cloudSeconds = cloudProgress?.lastTime.map(TimeInterval.init)
            let laterMatch: PGCSeasonInfo.Episode? = {
                guard PlayerViewModel.resumePlayback,
                      let lastEpId = cloudProgress?.lastEpId,
                      let match = info.episode(withId: lastEpId),
                      match.aid != nil, match.cid != nil,
                      match.id != initialEpisode.id
                else { return nil }
                return match
            }()

            if let laterMatch {
                PlayerLog.log("[BangumiVM] cloud progress at \(laterMatch.indexLabel) — starting E1, offering Continue banner")
                let initialRequestSerial = episodePlaybackRequestSerial &+ 1
                await play(episode: initialEpisode)
                offerInitialContinueBanner(
                    firstEpisode: initialEpisode,
                    progress: (episode: laterMatch, seconds: cloudSeconds),
                    requestSerial: initialRequestSerial,
                    departures: departures,
                    lease: lease
                )
            } else if let progress = cloudProgress, progress.lastEpId == initialEpisode.id {
                PlayerLog.log("[BangumiVM] cloud progress on first episode — resuming in place at \(progress.lastTime ?? 0)s")
                await play(episode: initialEpisode, cloudFallbackSeconds: cloudSeconds)
            } else {
                PlayerLog.log("[BangumiVM] no season resume — starting at \(initialEpisode.indexLabel)")
                await play(episode: initialEpisode)
            }
        } catch {
            guard !Task.isCancelled, admitsLoad(departures: departures, lease: lease) else {
                StartupTrace.abort("stale-page-request", token: traceToken)
                PlayerLog.log("[BangumiVM] load ended quietly — route departed or lease replaced")
                return
            }
            self.error = "\(error)"
            PlayerViewModel.shared.endOwnerPlayback(lease: lease)
            StartupTrace.abort("load-failed", token: traceToken)
            PlayerLog.log("[BangumiVM] load failed: \(error)")
        }

    }

    func resumeFromLastEpisode() async {
        guard let episode = resumeEpisode else { return }
        let seconds = resumeSeconds
        await play(episode: episode, cloudFallbackSeconds: seconds)
    }

    func dismissContinueBanner() {
        bannerDismissTask?.cancel()
        showContinueBanner = false
        resumeEpisode = nil
        resumeSeconds = nil
    }

    private func offerInitialContinueBanner(
        firstEpisode: PGCSeasonInfo.Episode,
        progress: (episode: PGCSeasonInfo.Episode, seconds: TimeInterval?),
        requestSerial: UInt64,
        departures: UInt64,
        lease: PlayerOwnerLease
    ) {
        guard !Task.isCancelled, firstEpisode.aid != nil, firstEpisode.cid != nil else { return }
        guard admitsEpisodePlayback(
            requestSerial: requestSerial,
            departures: departures,
            lease: lease
        ) else { return }
        resumeEpisode = progress.episode
        resumeSeconds = progress.seconds
        presentContinueBanner()
    }

    private func presentContinueBanner() {
        bannerDismissTask?.cancel()
        showContinueBanner = true
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.showContinueBanner = false
        }
    }

    func selectEpisode(
        _ episode: PGCSeasonInfo.Episode,
        showSwitchToast: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        guard let aid = episode.aid, let cid = episode.cid else {
            await play(episode: episode)
            return
        }
        let player = PlayerViewModel.shared
        let hasCurrentLease = playerLease.map { player.isCurrentOwner($0) } ?? false
        let action = BangumiEpisodeSelectionPolicy.action(
            for: .init(
                selectedEpisodeId: selectedEpisodeId,
                currentEpisodeAid: currentEpisodeAid,
                targetEpisodeId: episode.id,
                targetAid: aid,
                targetCid: cid,
                hasCurrentLease: hasCurrentLease,
                playerMode: player.mode,
                playerAid: player.currentAid,
                playerCid: player.currentCid,
                playerSource: player.currentSource,
                playerHasSource: player.currentURL != nil,
                playerHasError: player.error != nil
                    || player.unavailability != nil
                    || player.terminalOpenFailure,
                playerIsPlaying: player.isPlaying,
                playerIsEnded: player.playbackTerminalState == .ended
            )
        )
        switch action {
        case .ignore:
            return
        case .resumePlayback:
            player.play()
            return
        case .restartFromBeginning:
            player.restartForLoop()
            return
        case .loadEpisode:
            if showSwitchToast {
                showToast(
                    String(format: String(localized: "Playing %@…"), episode.displayTitle),
                    style: .progress
                )
            }
            await play(episode: episode)
        }
    }

    func resetCommentsForEpisodeChange() {
        commentSourceRevision &+= 1
        commentComposer.replaceWithEmptyDraft()
        commentAdmission.supersede()
        commentLoadingToken = nil
        comments = []
        commentTotal = 0
        commentListSource = nil
        commentListReceipt = nil
        commentPage = 1
        commentsHaveMore = true
        commentsClosed = false
        commentFeedback = CommentLoadFeedback()
    }

    func play(
        episode: PGCSeasonInfo.Episode,
        cloudFallbackSeconds: TimeInterval? = nil,
        historyEpisode: BangumiHistoryEpisode? = nil
    ) async {
        guard !Task.isCancelled else { return }
        let departures = routeDepartures
        dismissContinueBanner()
        guard let aid = episode.aid, aid > 0, let cid = episode.cid, cid > 0 else {
            PlayerLog.log("[BangumiVM] episode \(episode.id) has no aid/cid (badge=\(episode.badge ?? "-"))")
            if let lease = playerLease,
               PlayerViewModel.shared.isCurrentOwner(lease),
               PlayerViewModel.shared.playbackQueue == nil {
                installBangumiPlaybackQueue(currentEpisodeId: selectedEpisodeId ?? episode.id)
            }
            error = if let badge = episode.badge {
                String(format: String(localized: "Episode unavailable (%@)"), badge)
            } else {
                String(localized: "Episode unavailable")
            }
            return
        }
        episodePlaybackRequestSerial &+= 1
        let requestSerial = episodePlaybackRequestSerial
        error = nil
        let didChangeEpisode = selectedEpisodeId != episode.id || currentEpisodeAid != aid
        if didChangeEpisode {
            resetCommentsForEpisodeChange()
        }
        selectedEpisodeId = episode.id
        currentEpisodeAid = aid
        let commentSource = CommentListSource(aid: aid, revision: commentSourceRevision)
        let owner = PlayerViewModel.pgcOwner(seasonId)
        let lease: PlayerOwnerLease
        if let current = playerLease,
           current.owner == owner,
           PlayerViewModel.shared.isCurrentOwner(current) {
            PlayerViewModel.shared.claim(owner: owner)
            lease = current
        } else {
            lease = PlayerViewModel.shared.claimOwnerLease(owner: owner)
            playerLease = lease
        }

        loadInitialComments(from: commentSource)

        PlayerViewModel.shared.setAmbientCoverURL(
            episode.cover ?? season?.cover,
            ownerLease: lease
        )
        applyNowPlaying(for: episode)
        installBangumiPlaybackQueue(currentEpisodeId: episode.id)
        syncMiniPlayerSessionIfActive(for: episode, lease: lease)

        let isLiveMiniPlayerReturn = PlayerViewModel.shared.matchesLiveMiniPlayerReturnVOD(
            aid: aid,
            cid: cid,
            source: .pgc(epId: episode.id),
            ownerLease: lease
        )
        let resumeAt: TimeInterval?
        if isLiveMiniPlayerReturn {
            PlayerLog.log(
                "[BangumiVM] skipping serverResumePoint for live mini-player return " +
                "ep=\(episode.id) aid=\(aid) cid=\(cid)"
            )
            resumeAt = nil
        } else {
            let account = BlocklistManager.AccountSource.capture()
            let history = historyEpisode.flatMap {
                $0.account == account && $0.matchesMedia(id: episode.id, aid: aid, cid: cid) ? $0 : nil
            }
            let resumeMetadata = await PlayerViewModel.serverResumeMetadata(
                aid: aid,
                cid: cid,
                duration: TimeInterval(history?.duration ?? 0),
                ownerLease: lease
            )
            guard !Task.isCancelled, admitsEpisodePlayback(
                requestSerial: requestSerial,
                departures: departures,
                lease: lease
            ) else { return }
            let decision = episodeResumeDecision(
                resumeMetadata, cid: cid, lease: lease, account: account,
                history: history, cloudSeconds: cloudFallbackSeconds
            )
            guard case .load(let resolvedResumeAt) = decision else {
                if let token = startupTraceToken {
                    StartupTrace.abort("resume-lookup-cancelled", token: token)
                }
                PlayerLog.log("[BangumiVM] episode load aborted — resume lookup cancelled aid=\(aid) cid=\(cid)")
                return
            }
            resumeAt = resolvedResumeAt
        }

        // Commit the opening episode once this request can enter the player.
        // A cancelled metadata or resume request leaves the history choice available for retry.
        if let historyEpisode { acceptedHistoryEpisode = historyEpisode }

        await PlayerViewModel.shared.loadVOD(
            aid: aid, cid: cid, bvid: episode.bvid, source: .pgc(epId: episode.id), resumeAt: resumeAt,
            owner: lease.owner,
            ownerLease: lease,
            startupTraceToken: startupTraceToken,
            requestAdmission: { [weak self] in
                self?.admitsEpisodePlayback(
                    requestSerial: requestSerial,
                    departures: departures,
                    lease: lease
                ) ?? false
            }
        )

        guard admitsEpisodePlayback(
            requestSerial: requestSerial,
            departures: departures,
            lease: lease
        ) else { return }

        installBangumiPlaybackQueue(currentEpisodeId: episode.id)
        applyNowPlaying(for: episode)
        syncMiniPlayerSessionIfActive(for: episode, lease: lease)

        guard PlayerViewModel.shared.error == nil,
              PlayerViewModel.shared.unavailability == nil,
              !PlayerViewModel.shared.terminalOpenFailure else {
            return
        }

        let episodeSkipSegments = Self.skipSegments(for: episode)
        if !episodeSkipSegments.isEmpty {
            PlayerViewModel.shared.skipSegments = episodeSkipSegments.map(\.asTuple)
            PlayerLog.log("[BangumiVM] season skip marks: \(episodeSkipSegments.map { "\($0.label) \(Int($0.start))-\(Int($0.end))" }.joined(separator: ", ")) (auto-skip \(PlayerViewModel.animeSkipIntroOutro ? "ON" : "OFF"))")
        } else if !PlayerViewModel.shared.skipSegments.isEmpty {
            let playurlSegments = PlayerViewModel.shared.skipSegments.map {
                PlaybackSkipSegment(label: $0.label, start: $0.start, end: $0.end)
            }
            fetchedSkipSegments[episode.id] = playurlSegments
            refreshQueueOpEdSegments(episodeId: episode.id, segments: playurlSegments)
            PlayerLog.log("[BangumiVM] using playurl clip_info marks (auto-skip \(PlayerViewModel.animeSkipIntroOutro ? "ON" : "OFF"))")
        } else {
            let clips = await PGCAPI.getClipInfo(epId: episode.id, cid: cid)
            guard admitsEpisodePlayback(
                requestSerial: requestSerial,
                departures: departures,
                lease: lease
            ) else { return }
            if !clips.isEmpty {
                PlayerViewModel.shared.skipSegments = clips
                let clipSegments = clips.map {
                    PlaybackSkipSegment(label: $0.label, start: $0.start, end: $0.end)
                }
                fetchedSkipSegments[episode.id] = clipSegments
                refreshQueueOpEdSegments(episodeId: episode.id, segments: clipSegments)
                PlayerLog.log("[BangumiVM] v2 clip_info marks installed (auto-skip \(PlayerViewModel.animeSkipIntroOutro ? "ON" : "OFF"))")
            } else {
                PlayerLog.log("[BangumiVM] ep\(episode.id): no OP/ED marks from season API (skip=\(episode.skip == nil ? "absent" : "present-but-empty")), v1 clip_info, or v2 business info — nothing to auto-skip")
            }
        }
    }

    private func episodeResumeDecision(
        _ metadata: ServerResumeMetadata,
        cid: Int,
        lease: PlayerOwnerLease,
        account: BlocklistManager.AccountSource?,
        history: BangumiHistoryEpisode?,
        cloudSeconds: TimeInterval?
    ) -> ServerResumeLookup.LoadDecision {
        guard metadata.lookup != .cancelled else { return .abort }
        guard account == BlocklistManager.AccountSource.capture() else {
            PlayerViewModel.shared.clearPlayerInfoHandoff(matching: lease)
            return .load(resumeAt: nil)
        }
        guard PlayerViewModel.resumePlayback else { return .load(resumeAt: nil) }
        let lookup: ServerResumeLookup
        if let lastCid = metadata.lastPlayCid, lastCid > 0, lastCid != cid {
            lookup = .noHistory
        } else {
            lookup = metadata.lookup
        }
        guard lookup == .noHistory else { return lookup.loadDecision() }
        if let history {
            let historyLookup = history.resumeLookup
            if historyLookup != .noHistory { return historyLookup.loadDecision() }
        }
        return lookup.loadDecision(cloudFallbackSeconds: cloudSeconds)
    }

    private func applyNowPlaying(for episode: PGCSeasonInfo.Episode) {
        let title = (season?.title?.isEmpty == false ? season?.title : nil)
            ?? String(localized: "Anime")
        PlayerViewModel.shared.setNowPlaying(
            title: title,
            artist: episode.displayTitle,
            cover: episode.cover ?? season?.cover
        )
    }

    func syncMiniPlayerSessionIfActive(
        for episode: PGCSeasonInfo.Episode? = nil,
        lease: PlayerOwnerLease? = nil
    ) {
        guard let targetLease = lease ?? playerLease, seasonId > 0 else { return }
        let resolvedEpisode = episode ?? selectedEpisode
        let title = (season?.title?.isEmpty == false ? season?.title : nil)
            ?? String(localized: "Anime")
        let cover = resolvedEpisode?.cover ?? season?.cover
        PlayerViewModel.shared.miniPlayer.updateActiveSession(
            matching: targetLease,
            title: title,
            coverURL: cover,
            originRoute: .bangumiDetail(seasonId, zoom: .none),
            originScreenRoute: .bangumi(seasonId)
        )
    }

    private func refreshQueueOpEdSegments(
        episodeId: Int,
        segments: [PlaybackSkipSegment]
    ) {
        guard let currentQueue = PlayerViewModel.shared.playbackQueue else { return }
        let updated = Self.updatingQueue(
            currentQueue,
            seasonId: seasonId,
            episodeId: episodeId,
            opEdSegments: segments
        )
        guard updated != currentQueue else { return }
        PlayerViewModel.shared.playbackQueue = updated
        if lastInstalledQueueKey?.playerObjectID == ObjectIdentifier(PlayerViewModel.shared) {
            lastInstalledQueue = updated
            if let key = lastInstalledQueueKey {
                lastInstalledQueueKey = InstalledQueueKey(
                    playerObjectID: key.playerObjectID,
                    seasonId: key.seasonId,
                    seasonCacheRevision: key.seasonCacheRevision,
                    episodeId: key.episodeId,
                    skipSegmentsRevision: skipSegmentsRevision
                )
            }
        }
    }

    @discardableResult
    func syncWithActivePlayerIfNeeded(
        player: PlayerViewModel = .shared,
        reloadComments: Bool = true
    ) -> PGCSeasonInfo.Episode? {
        guard let season,
              loadedSeasonId == seasonId,
              let lease = playerLease,
              player.isCurrentOwner(lease),
              player.mode == .vod,
              let matched = Self.matchingEpisode(
                  in: season,
                  source: player.currentSource,
                  aid: player.currentAid,
                  cid: player.currentCid
              ),
              let aid = matched.aid else {
            return nil
        }
        guard matched.id != selectedEpisodeId || aid != currentEpisodeAid else {
            return nil
        }
        dismissContinueBanner()
        error = nil
        resetCommentsForEpisodeChange()
        selectedEpisodeId = matched.id
        currentEpisodeAid = aid
        if reloadComments {
            let commentSource = CommentListSource(aid: aid, revision: commentSourceRevision)
            loadInitialComments(from: commentSource)
        }
        player.pgcSeasonContext = (sid: seasonId, type: season.type)
        installBangumiPlaybackQueue(currentEpisodeId: matched.id, on: player)
        let title = (season.title?.isEmpty == false ? season.title : nil)
            ?? String(localized: "Anime")
        player.setNowPlaying(
            title: title,
            artist: matched.displayTitle,
            cover: matched.cover ?? season.cover
        )
        PlayerLog.log(
            "[BangumiVM] synced active player switch → \(matched.indexLabel) " +
            "(epId=\(matched.id) aid=\(aid) cid=\(matched.cid ?? 0))"
        )
        return matched
    }

    private func loadInitialComments(from source: CommentListSource) {
        guard let request = prepareCommentRefresh(from: source) else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.performCommentRequest(request)
        }
    }

    private var routeDepartures: UInt64 = 0

    private func admitsLoad(departures: UInt64, lease: PlayerOwnerLease) -> Bool {
        departures == routeDepartures && PlayerViewModel.shared.isCurrentOwner(lease)
    }

    private func admitsEpisodePlayback(
        requestSerial: UInt64,
        departures: UInt64,
        lease: PlayerOwnerLease
    ) -> Bool {
        requestSerial == episodePlaybackRequestSerial && admitsLoad(departures: departures, lease: lease)
    }

    func revokeLoadForRouteDeparture() {
        routeDepartures &+= 1
        guard isLoading else { return }
        isLoading = false
        if let token = startupTraceToken {
            StartupTrace.abort("route-departed", token: token)
        }
        startupTraceToken = nil
        PlayerLog.log("[BangumiVM] in-flight load revoked — route departed")
    }

    func releasePlayback() {
        if let lease = playerLease,
           PlayerViewModel.shared.endOwnerPlayback(lease: lease) == .leaseRetained {
            return
        }
        playerLease = nil
        if let token = startupTraceToken {
            StartupTrace.abort("screen-disappear", token: token)
        }
        startupTraceToken = nil
    }

    private func completeLiveReactivationNoOp(owner: String) {
        let player = PlayerViewModel.shared
        if let selectedEpisodeId,
           let episode = season?.episode(withId: selectedEpisodeId),
           let aid = episode.aid,
           let cid = episode.cid {
            _ = player.consumeMiniPlayerReturnIfLiveVOD(
                aid: aid,
                cid: cid,
                bvid: episode.bvid,
                source: .pgc(epId: selectedEpisodeId),
                quality: nil,
                ownerLease: playerLease,
                startupTraceToken: nil,
                mediaResetID: nil,
                recoveryCoverIdentity: nil,
                cdnSwitchID: nil,
                streamRetryID: nil
            )
            installBangumiPlaybackQueue(currentEpisodeId: episode.id)
        }
        PlayerLog.log(
            "[BangumiVM] re-activation is a no-op — already live " +
            "sid=\(selectedEpisodeId ?? 0) aid=\(currentEpisodeAid ?? 0) " +
            "cid=\(player.currentCid ?? 0) " +
            "t=\(String(format: "%.1f", player.mediaTime))s owner=\(owner)"
        )
    }

    private func isLiveReactivation(seasonId: Int, owner: String) -> Bool {
        guard let selectedEpisodeId,
              let episode = season?.episode(withId: selectedEpisodeId)
        else { return false }

        let player = PlayerViewModel.shared
        return BangumiDetailReactivationPolicy.isAlreadyLive(
            .init(
                requestedSeasonId: seasonId,
                loadedSeasonId: loadedSeasonId,
                hasLoadedMetadata: season != nil,
                screenAid: currentEpisodeAid,
                screenCid: episode.cid,
                screenReportedFailure: error != nil,
                requestedOwner: owner,
                retainedLeaseOwner: playerLease?.owner,
                retainedLeaseIsCurrentOwner: playerLease
                    .map { player.isCurrentOwner($0) } ?? false,
                targetMode: .vod,
                targetSource: .pgc(epId: selectedEpisodeId),
                playerMode: player.mode,
                playerAid: player.currentAid,
                playerCid: player.currentCid,
                playerSource: player.currentSource,
                playerHasSource: player.currentURL != nil,
                playerReportedFailure: player.error != nil
                    || player.unavailability != nil
            )
        )
    }

    func installBangumiPlaybackQueue(
        currentEpisodeId: Int?,
        on player: PlayerViewModel = .shared
    ) {
        let queueKey = InstalledQueueKey(
            playerObjectID: ObjectIdentifier(player),
            seasonId: seasonId,
            seasonCacheRevision: seasonCacheRevision,
            episodeId: currentEpisodeId,
            skipSegmentsRevision: skipSegmentsRevision
        )
        if lastInstalledQueueKey == queueKey,
           let lastInstalledQueue,
           player.playbackQueue == lastInstalledQueue,
           player.liveQueueItemSelectionHandler != nil {
            return
        }
        guard let season,
              let queue = Self.buildPlaybackQueue(
                  season: season,
                  seasonId: seasonId,
                  currentEpisodeId: currentEpisodeId,
                  overrideSkipSegments: fetchedSkipSegments,
                  playableEpisodes: cachedPlayableEpisodes
              ) else {
            lastInstalledQueueKey = nil
            lastInstalledQueue = nil
            player.setPlaybackQueue(nil)
            return
        }
        lastInstalledQueueKey = queueKey
        lastInstalledQueue = queue
        player.setPlaybackQueue(queue) { [weak self, weak player] offset in
            guard let self,
                  let player,
                  let lease = self.playerLease,
                  player.isCurrentOwner(lease),
                  !player.isMiniPlayerActive,
                  self.canPlayAdjacentEpisode(offset: offset) else {
                return false
            }
            Task { @MainActor [weak self] in
                await self?.playAdjacentEpisode(offset: offset)
            }
            return true
        }
        player.liveQueueItemSelectionHandler = { [weak self, weak player] item in
            guard let self,
                  let player,
                  let season = self.season,
                  let lease = self.playerLease,
                  player.isCurrentOwner(lease),
                  !player.isMiniPlayerActive,
                  let targetEpisode = Self.matchingEpisode(
                      in: season,
                      source: item.source,
                      aid: item.aid,
                      cid: item.cid
                  ) else {
                return false
            }
            Task { @MainActor [weak self] in
                await self?.selectEpisode(targetEpisode, showSwitchToast: true)
            }
            return true
        }
    }

    private func playableEpisodes() -> [PGCSeasonInfo.Episode] {
        cachedPlayableEpisodes
    }

    private func canPlayAdjacentEpisode(offset: Int) -> Bool {
        let episodes = playableEpisodes()
        guard let index = episodes.firstIndex(where: { $0.id == selectedEpisodeId }),
              episodes.indices.contains(index + offset) else {
            return false
        }
        return true
    }

    func playAdjacentEpisode(offset: Int) async {
        let episodes = playableEpisodes()
        guard let index = episodes.firstIndex(where: { $0.id == selectedEpisodeId }),
              episodes.indices.contains(index + offset)
        else { return }
        let target = episodes[index + offset]
        PlayerLog.log("[BangumiVM] switching to \(target.indexLabel) (offset \(offset))")
        showToast(
            String(format: String(localized: "Playing %@…"), target.displayTitle),
            style: .progress
        )
        await play(episode: target)
    }

    // MARK: - Comments (评论区, keyed to the playing episode's aid)

    var comments: [CommentResult.CommentItem] = [] {
        didSet {
            commentRowsRevision &+= 1
            syncHotCommentPreviews()
        }
    }
    private(set) var hotCommentPreviews: [CommentResult.CommentItem] = []
    @ObservationIgnored private var commentRowsRevision: UInt64 = 0

    private func syncHotCommentPreviews() {
        let next = Array(comments.prefix(2))
        guard !Self.hotCommentPreviewsEqual(hotCommentPreviews, next) else { return }
        hotCommentPreviews = next
    }

    private static func hotCommentPreviewsEqual(
        _ lhs: [CommentResult.CommentItem],
        _ rhs: [CommentResult.CommentItem]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            a.rpid == b.rpid
                && a.member.uname == b.member.uname
                && a.member.avatar == b.member.avatar
                && a.content.displayMessage == b.content.displayMessage
                && a.content.emoteURLs == b.content.emoteURLs
        }
    }
    struct CommentListSource: Equatable, Sendable {
        let aid: Int
        let revision: UInt64
    }

    struct CommentListReceipt: Equatable, Sendable {
        let source: CommentListSource
        let sort: CommentSort
        fileprivate let lineage: UUID
    }

    fileprivate enum CommentRequestMode: Sendable {
        case replacement
        case append(CommentListReceipt)
    }

    struct PreparedCommentRequest: Sendable {
        fileprivate let source: CommentListSource
        fileprivate let sort: CommentSort
        fileprivate let page: Int
        fileprivate let mode: CommentRequestMode
        fileprivate let token: FeedLoadToken
    }

    private(set) var commentListSource: CommentListSource?
    private(set) var commentListReceipt: CommentListReceipt?
    let commentComposer = PGCCommentComposerState()
    var commentTotal = 0
    @ObservationIgnored private(set) var commentDeletionRevision: UInt64 = 0

    func removeComment(rpid: Int) {
        comments.removeAll { $0.rpid == rpid }
        commentTotal = max(0, commentTotal - 1)
        commentDeletionRevision &+= 1
    }
    private(set) var commentSort: CommentSort = .top
    var commentsClosed = false
    private(set) var commentFeedback = CommentLoadFeedback()
    var isLoadingComments: Bool { commentLoadingToken != nil }
    private var commentAdmission = FeedLoadAdmission()
    private var commentLoadingToken: FeedLoadToken?
    private(set) var commentsHaveMore = true
    var toast: ToastMessage?
    private(set) var currentEpisodeAid: Int?
    private(set) var commentSourceRevision: UInt64 = 0
    private(set) var commentPage = 1
    private var toastDismissTask: Task<Void, Never>?

    func configureLoadedSeason(
        _ season: PGCSeasonInfo,
        seasonId: Int,
        selectedEpisode: PGCSeasonInfo.Episode?,
        lease: PlayerOwnerLease?
    ) {
        self.season = season
        self.seasonId = seasonId
        self.loadedSeasonId = seasonId
        self.selectedEpisodeId = selectedEpisode?.id
        self.currentEpisodeAid = selectedEpisode?.aid
        self.playerLease = lease
    }

    var currentCommentSource: CommentListSource? {
        currentEpisodeAid.map { CommentListSource(aid: $0, revision: commentSourceRevision) }
    }

    var composerContext: CommentComposerUploadOwner.Context {
        .init(
            owner: commentComposer.identifier,
            sourceRevision: commentSourceRevision,
            replacementEpoch: commentComposer.replacementEpoch
        )
    }

    func admitsComment(_ comment: CommentResult.CommentItem, from source: CommentListSource?) -> Bool {
        guard let source, source.aid == currentEpisodeAid,
              source.revision == commentSourceRevision else { return false }
        return (comment.oid == nil || comment.oid == source.aid) && (comment.type == nil || comment.type == 1)
    }

    func showToast(_ text: String, style: ToastMessage.Style) {
        toastDismissTask?.cancel()
        toast = ToastMessage(text: text, style: style)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func postComment(
        message: String,
        root: Int? = nil,
        parent: Int? = nil,
        pictures: [ComposedPicture] = []
    ) async -> Int? {
        guard !Task.isCancelled, let aid = currentEpisodeAid else { return nil }
        let revision = commentSourceRevision
        do {
            let result = try await CommentAPI.postComment(
                oid: aid, message: message, root: root, parent: parent, pictures: pictures
            )
            guard isCurrentCommentSource(aid: aid, revision: revision) else { return nil }
            guard let rpid = result.rpid else {
                showToast(String(localized: "Comment was not accepted"), style: .error)
                return nil
            }
            showToast(String(localized: "Comment posted"), style: .success)
            let source = CommentListSource(aid: aid, revision: revision)
            if let request = prepareCommentRefresh(from: source) {
                await performCommentRequest(request)
            }
            guard isCurrentCommentSource(aid: aid, revision: revision) else { return nil }
            if !commentsClosed, commentListReceipt?.source == source,
               let created = result.acceptedTopLevelReply(matching: rpid, root: root, parent: parent),
               comments.insertAcceptedTopLevelCommentIfNeeded(created) {
                commentTotal += 1
            }
            return rpid
        } catch {
            guard isCurrentCommentSource(aid: aid, revision: revision),
                  !error.isCancellation else { return nil }
            PlayerLog.log("[BangumiVM] post comment failed: \(error)")
            showToast(String(localized: "Failed to post: \(error.localizedDescription)"), style: .error)
            return nil
        }
    }

    private func isCurrentCommentSource(aid: Int, revision: UInt64) -> Bool {
        !Task.isCancelled && currentEpisodeAid == aid && commentSourceRevision == revision
    }
}

extension BangumiViewModel {
    func prepareCommentRefresh(from source: CommentListSource?) -> PreparedCommentRequest? {
        guard !Task.isCancelled, let source, source == currentCommentSource else { return nil }
        let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
        commentLoadingToken = token
        commentFeedback.started()
        return PreparedCommentRequest(source: source, sort: commentSort, page: 1, mode: .replacement, token: token)
    }

    func prepareCommentSort(_ sort: CommentSort, from source: CommentListSource?) -> PreparedCommentRequest? {
        guard !Task.isCancelled, let source, source == currentCommentSource,
              sort != commentSort else { return nil }
        commentSort = sort
        comments = []
        commentFeedback = CommentLoadFeedback()
        commentListReceipt = nil
        commentPage = 1
        commentsHaveMore = true
        return prepareCommentRefresh(from: source)
    }

    func prepareMoreComments(from receipt: CommentListReceipt?) -> PreparedCommentRequest? {
        guard !Task.isCancelled, let receipt, receipt == commentListReceipt,
              receipt.source == currentCommentSource, receipt.sort == commentSort,
              commentsHaveMore, commentLoadingToken == nil else { return nil }
        let page = commentPage
        guard let token = commentAdmission.admit(kind: .pagination, cursor: "page:\(page)") else { return nil }
        commentLoadingToken = token
        commentFeedback.started()
        return PreparedCommentRequest(source: receipt.source, sort: receipt.sort, page: page,
                                      mode: .append(receipt), token: token)
    }

    func performCommentRequest(_ request: PreparedCommentRequest) async {
        var succeeded = false
        defer {
            commentAdmission.finish(request.token, succeeded: succeeded)
            if commentLoadingToken == request.token {
                commentLoadingToken = nil
            }
        }
        guard isCurrentCommentRequest(request), !Task.isCancelled else { return }
        do {
            let result = try await CommentAPI.getComments(
                oid: request.source.aid, sort: request.sort.apiValue, pn: request.page
            )
            guard isCurrentCommentRequest(request), !Task.isCancelled else { return }
            var incoming = request.page == 1 ? result.repliesWithPinned : (result.replies ?? [])
            var rows = incoming
            let deletionRevision = commentDeletionRevision
            if case .append = request.mode {
                while true {
                    let revision = commentRowsRevision
                    guard let prepared = try? await FeedCollectionPolicy.appendingAgainstRetainedIDs(
                        existing: comments, incoming: incoming, id: { $0.rpid }
                    ), isCurrentCommentRequest(request), !Task.isCancelled else { return }
                    if revision == commentRowsRevision {
                        rows = prepared.rows
                        break
                    }
                    incoming = prepared.accepted
                }
            }
            publishComments(
                result, rows: rows, for: request,
                localRemovals: commentDeletionRevision &- deletionRevision
            )
            commentFeedback.succeeded()
            succeeded = true
        } catch {
            guard isCurrentCommentRequest(request), !Task.isCancelled,
                  !error.isCancellation else { return }
            commentFeedback.failed(page: request.page)
            if case .apiError(let code, _) = error, code == 12002 || code == 12061 {
                commentsClosed = true
                PlayerLog.log("[BangumiVM] comment area closed by UP (\(code))")
            } else {
                PlayerLog.log("[BangumiVM] comments failed: \(error)")
            }
        }
    }

    private func isCurrentCommentRequest(_ request: PreparedCommentRequest) -> Bool {
        guard commentLoadingToken == request.token, commentAdmission.isCurrent(request.token),
              request.source == currentCommentSource, request.sort == commentSort else { return false }
        switch request.mode {
        case .replacement:
            return true
        case .append(let receipt):
            return receipt == commentListReceipt
        }
    }

    private func publishComments(
        _ result: CommentResult, rows: [CommentResult.CommentItem], for request: PreparedCommentRequest,
        localRemovals: UInt64
    ) {
        comments = rows
        if case .replacement = request.mode {
            commentListSource = request.source
            commentListReceipt = CommentListReceipt(source: request.source, sort: request.sort, lineage: UUID())
        }
        if case .replacement = request.mode, let count = result.page?.count {
            let nextTotal = FeedCollectionPolicy.totalAfterLocalRemovals(count, removals: localRemovals)
            if commentTotal != nextTotal { commentTotal = nextTotal }
        }
        commentsHaveMore = !(result.replies ?? []).isEmpty
        commentPage = request.page + 1
        if commentsClosed { commentsClosed = false }
    }
}

// MARK: - Follow / Chase Status

extension BangumiViewModel {
    func applyUserStatus(_ userStatus: PGCSeasonInfo.UserStatus?) {
        guard let userStatus else { return }
        if let follow = userStatus.follow {
            isFollowed = follow != 0
        }
        if let rawStatus = userStatus.followStatus,
           let parsed = BangumiFollowStatus(rawValue: rawStatus)
        {
            followStatus = isFollowed ? parsed : nil
        } else if !isFollowed {
            followStatus = nil
        }
    }

    func refreshFollowStatus(seasonId: Int) async {
        guard AuthManager.shared.isLoggedIn, seasonId > 0 else { return }
        do {
            let status = try await PGCAPI.getUserStatus(seasonId: seasonId)
            guard self.seasonId == seasonId else { return }
            applyUserStatus(status)
        } catch {
            PlayerLog.log("[BangumiVM] getUserStatus(\(seasonId)) failed: \(error)")
        }
    }

    func followCurrentSeason() async {
        guard AuthManager.shared.isLoggedIn else {
            AppNoticeCenter.shared.showError(String(localized: "Please sign in first"))
            return
        }
        guard seasonId > 0, !isUpdatingFollow else { return }
        let targetSeasonId = seasonId
        let previousFollowed = isFollowed
        let previousStatus = followStatus

        isUpdatingFollow = true
        isFollowed = true
        followStatus = previousStatus ?? .watching
        defer { isUpdatingFollow = false }

        do {
            try await PGCAPI.followSeason(seasonId: targetSeasonId)
            publishFollowSync(seasonId: targetSeasonId, followed: true, status: followStatus)
            AppNoticeCenter.shared.show(String(localized: "Followed"), style: .success)
        } catch {
            isFollowed = previousFollowed
            followStatus = previousStatus
            PlayerLog.log("[BangumiVM] followSeason(\(targetSeasonId)) failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
        }
    }

    func unfollowCurrentSeason() async {
        guard AuthManager.shared.isLoggedIn else { return }
        guard seasonId > 0, !isUpdatingFollow else { return }
        let targetSeasonId = seasonId
        let previousFollowed = isFollowed
        let previousStatus = followStatus

        isUpdatingFollow = true
        isFollowed = false
        followStatus = nil
        defer { isUpdatingFollow = false }

        do {
            try await PGCAPI.unfollowSeason(seasonId: targetSeasonId)
            publishFollowSync(seasonId: targetSeasonId, followed: false, status: nil)
            AppNoticeCenter.shared.show(String(localized: "Unfollowed"), style: .success)
        } catch {
            isFollowed = previousFollowed
            followStatus = previousStatus
            PlayerLog.log("[BangumiVM] unfollowSeason(\(targetSeasonId)) failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
        }
    }

    func setFollowStatus(_ status: BangumiFollowStatus) async {
        guard AuthManager.shared.isLoggedIn else {
            AppNoticeCenter.shared.showError(String(localized: "Please sign in first"))
            return
        }
        guard seasonId > 0, !isUpdatingFollow else { return }
        let targetSeasonId = seasonId
        let previousFollowed = isFollowed
        let previousStatus = followStatus

        isUpdatingFollow = true
        isFollowed = true
        followStatus = status
        defer { isUpdatingFollow = false }

        do {
            if !previousFollowed {
                try await PGCAPI.followSeason(seasonId: targetSeasonId)
            }
            try await PGCAPI.updateFollowStatus(seasonId: targetSeasonId, status: status)
            publishFollowSync(seasonId: targetSeasonId, followed: true, status: status)
            AppNoticeCenter.shared.show(status.label, style: .success)
        } catch {
            isFollowed = previousFollowed
            followStatus = previousStatus
            PlayerLog.log("[BangumiVM] updateFollowStatus(\(targetSeasonId), \(status.rawValue)) failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
        }
    }

    private func publishFollowSync(
        seasonId: Int,
        followed: Bool,
        status: BangumiFollowStatus?
    ) {
        let category = BangumiFollowCategory.category(forSeasonType: season?.type)
        let summary = followed
            ? BangumiFollowResult.FollowedBangumi(
                seasonId: seasonId,
                title: season?.title,
                cover: season?.cover,
                newEpShow: season?.newEp?.desc,
                progressText: currentEpisodeTitle,
                followStatus: status?.rawValue,
                lastEpId: selectedEpisodeId
            )
            : nil
        BangumiFollowSyncCenter.shared.publish(
            BangumiFollowSyncEvent(
                seasonId: seasonId,
                isFollowed: followed,
                status: status,
                category: category,
                summary: summary
            )
        )
    }
}

import Foundation
import Observation
import UIKit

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
		didSet {
			followRevision = UUID()
			followState = nil
			rebuildSeasonCaches()
			if let season, let id = season.seasonId {
				let episodes = (season.episodes ?? []) + (season.sections ?? []).flatMap { $0.episodes ?? [] }
				PlaybackMemoryStore.shared.noteSeason(id: id, title: season.title ?? "",
													  episodeIDs: episodes.compactMap(\.id))
			}
		}
	}
	var selectedEpisodeId: Int?
	var isLoading = false
	var error: String?
	typealias FollowAccount = BlocklistManager.AccountSource
	@ObservationIgnored var followAccount: @MainActor () -> FollowAccount? = { FollowAccount.capture() }
	private struct FollowState {
		let account: FollowAccount?
		var followed = false
		var status: BangumiFollowStatus?
		var updating = false
	}
	private var followState: FollowState?
	private var followRevision = UUID()
	private var currentFollow: FollowState {
		get {
			let account = followAccount()
			if let followState, followState.account == account { return followState }
			return FollowState(account: account)
		}
		set { followState = newValue }
	}
	var isFollowed: Bool {
		get { currentFollow.followed }
		set { currentFollow.followed = newValue }
	}
	var followStatus: BangumiFollowStatus? {
		get { currentFollow.status }
		set { currentFollow.status = newValue }
	}
	var isUpdatingFollow: Bool {
		get { currentFollow.updating }
		set { currentFollow.updating = newValue }
	}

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

	struct DeferredEpisodePlayback {
		let episode: PGCSeasonInfo.Episode
		let cloudFallbackSeconds: TimeInterval?
		let historyEpisode: BangumiHistoryEpisode?
		let lease: PlayerOwnerLease
	}

	var deferredPlayback: DeferredEpisodePlayback?
	var isAwaitingManualPlay: Bool { deferredPlayback != nil }

	func load(seasonId: Int, historyEpisode: BangumiHistoryEpisode? = nil,
			  offlineStart: OfflinePlaybackHandoff.Trip? = nil,
			  autoPlay: Bool = PlayerPlaybackPreferences.shouldAutoPlayOnOpen()) async {
		guard !Task.isCancelled else { return }
		let owner = PlayerViewModel.pgcOwner(seasonId)
		let initialHistoryEpisode = historyEpisode == acceptedHistoryEpisode ? nil : historyEpisode
		let scheduleJump = BangumiEpisodeJumpRequest.shared
		let pendingJumpEpisodeId: Int?
		if offlineStart != nil {
			_ = scheduleJump.consumePreferredEpisodeId(forSeasonId: seasonId)
			pendingJumpEpisodeId = nil
		} else if historyEpisode != nil {
			// History carries its own episode intent. Retire any older jump for this season before awaiting.
			if initialHistoryEpisode != nil { _ = scheduleJump.consumePreferredEpisodeId(forSeasonId: seasonId) }
			pendingJumpEpisodeId = nil
		} else {
			pendingJumpEpisodeId = scheduleJump.peekPreferredEpisodeId(forSeasonId: seasonId)
		}
		if offlineStart == nil, initialHistoryEpisode == nil, isLiveReactivation(seasonId: seasonId, owner: owner) {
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
		if offlineStart == nil, initialHistoryEpisode == nil,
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
		deferredPlayback = nil
		self.seasonId = seasonId
		let departures = routeDepartures
		followRevision = UUID()
		followState = nil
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
			let requestedEpisodeId = offlineStart?.episodeID ?? initialHistoryEpisode?.id ?? pendingJumpEpisodeId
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
			guard self.seasonId == seasonId else { return }
			season = info
			loadedSeasonId = seasonId
			fetchedSkipSegments = [:]
			if let metadataAccount, metadataAccount == followAccount(), info.seasonId == seasonId {
				applyUserStatus(info.userStatus)
				if info.userStatus?.follow == nil {
					let revision = followRevision
					Task { [weak self] in
						guard let self, self.followRevision == revision,
							  self.followAccount() == metadataAccount else { return }
						await self.refreshFollowStatus(seasonId: seasonId)
					}
				}
			}
			if let offlineStart {
				guard info.seasonId == seasonId, let episode = info.allEpisodes.first(where: {
					offlineStart.matches(aid: $0.aid, cid: $0.cid, source: .pgc(epId: $0.id))
				}), (episode.aid ?? 0) > 0, (episode.cid ?? 0) > 0 else {
					StartupTrace.abort("offline-episode-unavailable", token: traceToken)
					offlineStart.fail()
					return
				}
				await play(episode: episode, offlineStart: offlineStart)
				return
			}
			let cloudProgress = metadataAccount == BlocklistManager.AccountSource.capture()
				? info.userStatus?.progress : nil
			if let historySelection {
				let seasonResume = cloudProgress?.lastEpId == historySelection.episode.id
					? cloudProgress?.lastTime.map(TimeInterval.init) : nil
				await startOrDeferInitialEpisode(
					historySelection.episode,
					cloudFallbackSeconds: seasonResume,
					historyEpisode: historySelection.hint,
					continueProgress: nil,
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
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
				await startOrDeferInitialEpisode(
					episode,
					cloudFallbackSeconds: seasonResume,
					historyEpisode: nil,
					continueProgress: nil,
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
				)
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
				await startOrDeferInitialEpisode(
					selectedEpisode,
					cloudFallbackSeconds: nil,
					historyEpisode: nil,
					continueProgress: nil,
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
				)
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
				await startOrDeferInitialEpisode(
					initialEpisode,
					cloudFallbackSeconds: nil,
					historyEpisode: nil,
					continueProgress: (laterMatch, cloudSeconds),
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
				)
			} else if let progress = cloudProgress, progress.lastEpId == initialEpisode.id {
				PlayerLog.log("[BangumiVM] cloud progress on first episode — resuming in place at \(progress.lastTime ?? 0)s")
				await startOrDeferInitialEpisode(
					initialEpisode,
					cloudFallbackSeconds: cloudSeconds,
					historyEpisode: nil,
					continueProgress: nil,
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
				)
			} else {
				PlayerLog.log("[BangumiVM] no season resume — starting at \(initialEpisode.indexLabel)")
				await startOrDeferInitialEpisode(
					initialEpisode,
					cloudFallbackSeconds: nil,
					historyEpisode: nil,
					continueProgress: nil,
					autoPlay: autoPlay,
					departures: departures,
					lease: lease,
					traceToken: traceToken
				)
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
			offlineStart?.fail()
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

	private func startOrDeferInitialEpisode(
		_ episode: PGCSeasonInfo.Episode,
		cloudFallbackSeconds: TimeInterval?,
		historyEpisode: BangumiHistoryEpisode?,
		continueProgress: (episode: PGCSeasonInfo.Episode, seconds: TimeInterval?)?,
		autoPlay: Bool,
		departures: UInt64,
		lease: PlayerOwnerLease,
		traceToken: StartupTrace.Token
	) async {
		guard !autoPlay, let aid = episode.aid, aid > 0, let cid = episode.cid, cid > 0 else {
			let initialRequestSerial = episodePlaybackRequestSerial &+ 1
			await play(
				episode: episode,
				cloudFallbackSeconds: cloudFallbackSeconds,
				historyEpisode: historyEpisode
			)
			if let continueProgress {
				offerInitialContinueBanner(
					firstEpisode: episode,
					progress: continueProgress,
					requestSerial: initialRequestSerial,
					departures: departures,
					lease: lease
				)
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
		loadInitialComments(from: commentSource)
		installBangumiPlaybackQueue(currentEpisodeId: episode.id)
		deferredPlayback = DeferredEpisodePlayback(
			episode: episode,
			cloudFallbackSeconds: cloudFallbackSeconds,
			historyEpisode: historyEpisode,
			lease: lease
		)
		PlayerViewModel.shared.prepareDeferredStandby(
			aid: aid,
			cid: cid,
			bvid: episode.bvid,
			source: .pgc(epId: episode.id),
			durationSeconds: historyEpisode?.duration ?? 0,
			portraitHint: nil,
			aspectRatioHint: nil,
			coverURL: episode.cover ?? season?.cover,
			ownerLease: lease,
			onStart: { [weak self] seekTime in
				self?.startDeferredPlayback(at: seekTime)
			}
		)
		StartupTrace.abort("deferred-manual-play", token: traceToken)
		if let continueProgress {
			offerInitialContinueBanner(
				firstEpisode: episode,
				progress: continueProgress,
				requestSerial: requestSerial,
				departures: departures,
				lease: lease
			)
		}
	}

	func startDeferredPlayback(at explicitPosition: TimeInterval? = nil) {
		guard let pending = deferredPlayback else { return }
		deferredPlayback = nil
		let player = PlayerViewModel.shared
		guard player.isCurrentOwner(pending.lease) else { return }
		player.deferredStandbyPlay = nil
		player.playbackIntent = .playing
		player.isBuffering = true
		Task { @MainActor [weak self] in
			await self?.play(
				episode: pending.episode,
				cloudFallbackSeconds: explicitPosition ?? pending.cloudFallbackSeconds,
				historyEpisode: explicitPosition == nil ? pending.historyEpisode : nil
			)
		}
	}

	func selectEpisode(
		_ episode: PGCSeasonInfo.Episode,
		showSwitchToast: Bool = false
	) async {
		guard !Task.isCancelled else { return }
		if isAwaitingManualPlay, episode.id == selectedEpisodeId {
			startDeferredPlayback()
			return
		}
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
		commentComposer.resetSource()
		commentAdmission.supersede()
		pendingCommentSort = nil
		commentLoadingToken = nil
		comments = []
		commentTotal = 0
		commentListSource = nil
		commentListReceipt = nil
		commentPage = .first
		commentsClosed = false
		commentFeedback = CommentLoadFeedback()
	}

	func play(
		episode: PGCSeasonInfo.Episode,
		cloudFallbackSeconds: TimeInterval? = nil,
		historyEpisode: BangumiHistoryEpisode? = nil,
		offlineStart: OfflinePlaybackHandoff.Trip? = nil
	) async {
		guard !Task.isCancelled else { return }
		deferredPlayback = nil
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
		if offlineStart != nil {
			resumeAt = nil
		} else if isLiveMiniPlayerReturn {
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
			resumedPartNumber: nil, offlinePoint: offlineStart?.point,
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

		offlineStart?.watchOpening(player: .shared, lease: lease)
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
		deferredPlayback = nil
		routeDepartures &+= 1
		followRevision = UUID()
		if isUpdatingFollow { followState = nil }
		clearTransientFeedback()
		guard isLoading else { return }
		isLoading = false
		if let token = startupTraceToken {
			StartupTrace.abort("route-departed", token: token)
		}
		startupTraceToken = nil
		PlayerLog.log("[BangumiVM] in-flight load revoked — route departed")
	}

	func releasePlayback() {
		deferredPlayback = nil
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
		let lineage: UUID
	}

	fileprivate enum CommentRequestMode: Sendable {
		case replacement
		case append(CommentListReceipt)
	}

	fileprivate struct CommentSortSnapshot: Sendable {
		let sort: CommentSort
		var comments: [CommentResult.CommentItem]
		let feedback: CommentLoadFeedback
		let receipt: CommentListReceipt?
		let page: CommentListPage?
	}

	struct PreparedCommentRequest: Sendable {
		fileprivate let source: CommentListSource
		fileprivate let sort: CommentSort
		fileprivate let page: CommentListPage
		fileprivate let mode: CommentRequestMode
		fileprivate let token: FeedLoadToken
	}

	private(set) var commentListSource: CommentListSource?
	private(set) var commentListReceipt: CommentListReceipt?
	let commentComposer = SingleDraftCommentComposer()
	@ObservationIgnored private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
	@ObservationIgnored private var threadStoreOrder: [CommentThreadTarget.Identity] = []
	@ObservationIgnored private var threadStoreKey: (aid: Int?, revision: UInt64, session: UUID)?
	@ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
	private static let maxThreadStores = 8
	var commentTotal = 0

	init() {
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.purgeThreadStores()
			}
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func purgeThreadStores() {
		threadStores.removeAll()
		threadStoreOrder.removeAll()
	}

	func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
		let session = AuthManager.shared.sessionGeneration
		if threadStoreKey?.aid != currentEpisodeAid
			|| threadStoreKey?.revision != commentSourceRevision
			|| threadStoreKey?.session != session {
			threadStores.removeAll()
			threadStoreOrder.removeAll()
			threadStoreKey = (currentEpisodeAid, commentSourceRevision, session)
		}
		if let existing = threadStores[target.id] {
			touchThreadStore(target.id)
			return existing
		}
		let store = CommentThreadStore()
		threadStores[target.id] = store
		touchThreadStore(target.id)
		return store
	}

	private func touchThreadStore(_ id: CommentThreadTarget.Identity) {
		threadStoreOrder.removeAll { $0 == id }
		threadStoreOrder.append(id)
		while threadStoreOrder.count > Self.maxThreadStores {
			let evicted = threadStoreOrder.removeFirst()
			threadStores.removeValue(forKey: evicted)
		}
	}
	@ObservationIgnored private(set) var commentDeletionRevision: UInt64 = 0

	func removeComment(rpid: Int) {
		comments.removeAll { $0.rpid == rpid }
		pendingCommentSort?.comments.removeAll { $0.rpid == rpid }
		commentTotal = max(0, commentTotal - 1)
		commentDeletionRevision &+= 1
	}
	private(set) var commentSort: CommentSort = .top
	var commentsClosed = false
	private(set) var commentFeedback = CommentLoadFeedback()
	var isLoadingComments: Bool { commentLoadingToken != nil }
	private var commentAdmission = FeedLoadAdmission()
	@ObservationIgnored private var pendingCommentSort: CommentSortSnapshot?
	private var commentLoadingToken: FeedLoadToken?
	var commentsHaveMore: Bool { commentPage != nil }
	var toast: ToastMessage?
	private(set) var currentEpisodeAid: Int?
	private(set) var commentSourceRevision: UInt64 = 0
	private(set) var commentPage: CommentListPage? = .first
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

	func admitsComment(_ comment: CommentResult.CommentItem, from source: CommentListSource?) -> Bool {
		guard let source, source.aid == currentEpisodeAid,
			  source.revision == commentSourceRevision else { return false }
		return (comment.oid == nil || comment.oid == source.aid) && (comment.type == nil || comment.type == 1)
	}

	var visibleToast: ToastMessage? {
		toast.flatMap { $0.style == .error ? nil : $0 }
	}

	func clearTransientFeedback() {
		dismissContinueBanner()
		toastDismissTask?.cancel()
		toastDismissTask = nil
		toast = nil
	}

	func showToast(_ text: String, style: ToastMessage.Style) {
		toastDismissTask?.cancel()
		toastDismissTask = nil
		toast = ToastMessage(text: text, style: style)
		// The route host consumes errors only after UIKit accepts presentation.
		guard style != .error else { return }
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
		pictures: [ComposedPicture] = [],
		onFailure: @MainActor (CommentSendFailure, BiliError?) -> Void = { _, _ in }
	) async -> Int? {
		guard !Task.isCancelled, let aid = currentEpisodeAid else { return nil }
		guard let authentication = UserAPI.RelationMutationAuthentication.captureCurrent() else {
			onFailure(CommentSendFailure(.authRequired), .authRequired)
			return nil
		}
		let account = authentication.sessionGeneration
		let revision = commentSourceRevision
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		do {
			let result = try await CommentAPI.postComment(
				oid: aid, message: message, root: root, parent: parent, pictures: pictures,
				authentication: authentication, expectedSessionGeneration: account
			)
			guard account == AuthManager.shared.sessionGeneration,
				  isCurrentCommentSource(aid: aid, revision: revision) else { return nil }
			guard let rpid = result.rpid, rpid > 0 else {
				onFailure(.unconfirmed, nil)
				showToast(String(localized: "Comment was not accepted"), style: .error)
				return nil
			}
			CommentVisibilityChecker.verifyAfterPosting(
				oid: aid,
				type: 1,
				rpid: rpid,
				root: root,
				verification: verification
			)
			showToast(String(localized: "Comment posted"), style: .success)
			let source = CommentListSource(aid: aid, revision: revision)
			if let request = prepareCommentRefresh(from: source) {
				await performCommentRequest(request)
			}
			guard account == AuthManager.shared.sessionGeneration,
				  isCurrentCommentSource(aid: aid, revision: revision) else { return nil }
			if !commentsClosed, commentListReceipt?.source == source,
			   let created = result.acceptedTopLevelReply(matching: rpid, root: root, parent: parent),
			   comments.insertAcceptedTopLevelCommentIfNeeded(created) {
				commentTotal += 1
			}
			return rpid
		} catch {
			guard account == AuthManager.shared.sessionGeneration, isCurrentCommentSource(aid: aid, revision: revision),
				  !error.isCancellation else { return nil }
			PlayerLog.log("[BangumiVM] post comment failed: \(error)")
			onFailure(CommentSendFailure(error), error)
			return nil
		}
	}

	private func isCurrentCommentSource(aid: Int, revision: UInt64) -> Bool {
		!Task.isCancelled && currentEpisodeAid == aid && commentSourceRevision == revision
	}
}

extension BangumiViewModel {
	func prepareCommentRefresh(from source: CommentListSource?) -> PreparedCommentRequest? {
		prepareCommentRefresh(from: source, rollback: nil)
	}

	private func prepareCommentRefresh(
		from source: CommentListSource?,
		rollback: CommentSortSnapshot?
	) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let source, source == currentCommentSource else { return nil }
		pendingCommentSort = rollback
		let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(
			source: source, sort: commentSort, page: .first, mode: .replacement, token: token
		)
	}

	func prepareCommentSort(_ sort: CommentSort, from source: CommentListSource?) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let source, source == currentCommentSource,
			  sort != commentSort else { return nil }
		let snapshot = pendingCommentSort ?? CommentSortSnapshot(
			sort: commentSort,
			comments: comments,
			feedback: commentFeedback,
			receipt: commentListReceipt,
			page: commentPage
		)
		commentSort = sort
		comments = []
		commentFeedback = CommentLoadFeedback()
		commentListReceipt = nil
		commentPage = .first
		return prepareCommentRefresh(from: source, rollback: snapshot)
	}

	func prepareMoreComments(from receipt: CommentListReceipt?) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let receipt, receipt == commentListReceipt,
			  receipt.source == currentCommentSource, receipt.sort == commentSort,
			  let page = commentPage, commentLoadingToken == nil else { return nil }
		guard let token = commentAdmission.admit(kind: .pagination, cursor: page.admissionKey) else { return nil }
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(source: receipt.source, sort: receipt.sort, page: page,
									  mode: .append(receipt), token: token)
	}

	func startCommentRequest(_ request: PreparedCommentRequest?) {
		guard let request else { return }
		Task { [weak self] in await self?.performCommentRequest(request) }
	}

	func recoverInitialCommentsIfNeeded() {
		guard !commentsClosed, comments.isEmpty, !isLoadingComments,
			  !commentFeedback.hasLoaded, commentFeedback.failure == nil,
			  let source = currentCommentSource else { return }
		startCommentRequest(prepareCommentRefresh(from: source))
	}

	func retryComments(source: CommentListSource?, receipt: CommentListReceipt?) {
		guard let active = source ?? currentCommentSource, currentCommentSource == active else { return }
		let request = (commentFeedback.failure == .pagination ? prepareMoreComments(from: receipt) : nil)
			?? prepareCommentRefresh(from: active)
		startCommentRequest(request)
	}

	func performCommentRequest(_ request: PreparedCommentRequest) async {
		var succeeded = false
		defer {
			let wasCurrent = commentLoadingToken == request.token
			commentAdmission.finish(request.token, succeeded: succeeded)
			if wasCurrent {
				commentLoadingToken = nil
				defer { pendingCommentSort = nil }
				if !succeeded, !commentsClosed, comments.isEmpty,
				   request.source == currentCommentSource,
				   let rollback = pendingCommentSort {
					commentSort = rollback.sort
					comments = rollback.comments
					commentFeedback = rollback.feedback
					commentListReceipt = rollback.receipt
					commentPage = rollback.page
				}
			}
		}
		guard isCurrentCommentRequest(request), !Task.isCancelled else { return }
		do {
			let result = try await CommentAPI.getComments(
				oid: request.source.aid, sort: request.sort.apiValue, page: request.page
			)
			guard isCurrentCommentRequest(request), !Task.isCancelled else { return }
			var incoming = request.page == .first ? result.repliesWithPinned : (result.replies ?? [])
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
			guard isCurrentCommentRequest(request), !Task.isCancelled else { return }
			commentFeedback.failed(page: request.page.number)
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
		commentPage = result.nextPage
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

	private struct FollowRequest {
		let id = UUID()
		let season: Int
		let account: FollowAccount
	}

	private func beginFollowRequest(season: Int) -> FollowRequest? {
		guard !Task.isCancelled, season > 0, seasonId == season, loadedSeasonId == season,
			  self.season?.seasonId == season, !isUpdatingFollow, let account = followAccount() else { return nil }
		let request = FollowRequest(season: season, account: account)
		followRevision = request.id
		return request
	}

	private func ownsFollow(_ request: FollowRequest) -> Bool {
		followRevision == request.id && seasonId == request.season && loadedSeasonId == request.season
			&& season?.seasonId == request.season && followAccount() == request.account
	}

	func refreshFollowStatus(seasonId: Int) async {
		guard let request = beginFollowRequest(season: seasonId) else { return }
		do {
			let status = try await PGCAPI.getUserStatus(seasonId: seasonId)
			guard ownsFollow(request), !Task.isCancelled else { return }
			applyUserStatus(status)
		} catch {
			guard ownsFollow(request), !Task.isCancelled else { return }
			PlayerLog.log("[BangumiVM] getUserStatus(\(seasonId)) failed: \(error)")
		}
	}

	enum FollowAction {
		case follow, unfollow, status(BangumiFollowStatus)

		@MainActor func send(season: Int) async throws {
			switch self {
			case .follow: try await PGCAPI.followSeason(seasonId: season)
			case .unfollow: try await PGCAPI.unfollowSeason(seasonId: season)
			case .status(let status): try await PGCAPI.updateFollowStatus(seasonId: season, status: status)
			}
		}
	}

	func followCurrentSeason() async {
		await changeFollow(.follow)
	}

	func unfollowCurrentSeason() async {
		await changeFollow(.unfollow)
	}

	func setFollowStatus(_ status: BangumiFollowStatus) async {
		await changeFollow(.status(status))
	}

	func changeFollow(
		_ action: FollowAction,
		send: @MainActor (FollowAction, Int) async throws -> Void = { try await $0.send(season: $1) }
	) async {
		guard !Task.isCancelled else { return }
		guard followAccount() != nil else {
			if case .unfollow = action { return }
			AppNoticeCenter.shared.showError(String(localized: "Please sign in first"))
			return
		}
		guard let request = beginFollowRequest(season: seasonId) else { return }
		let previous = currentFollow
		let next: FollowState
		let message: String
		switch action {
		case .follow:
			next = FollowState(account: request.account, followed: true, status: previous.status ?? .watching)
			message = String(localized: "Followed")
		case .unfollow:
			next = FollowState(account: request.account)
			message = String(localized: "Unfollowed")
		case .status(let status):
			next = FollowState(account: request.account, followed: true, status: status)
			message = status.label
		}
		currentFollow = next
		isUpdatingFollow = true
		defer {
			if ownsFollow(request) { isUpdatingFollow = false }
		}
		do {
			if case .status = action, !previous.followed {
				try await send(.follow, request.season)
				guard ownsFollow(request) else { return }
				try Task.checkCancellation()
			}
			guard ownsFollow(request) else { return }
			try await send(action, request.season)
			guard ownsFollow(request) else { return }
			try Task.checkCancellation()
			publishFollowSync(seasonId: request.season, followed: next.followed, status: next.status)
			guard ownsFollow(request), !Task.isCancelled else { return }
			AppNoticeCenter.shared.show(message, style: .success)
		} catch {
			guard ownsFollow(request) else { return }
			currentFollow = previous
			guard ownsFollow(request), !Task.isCancelled else { return }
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

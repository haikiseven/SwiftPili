import CoreGraphics
import Foundation
import Observation

struct VideoDetailLoadAdmission: Equatable, Sendable {
	private(set) var currentRequest: UInt64 = 0

	mutating func begin() -> UInt64 {
		currentRequest &+= 1
		return currentRequest
	}

	func admits(_ request: UInt64) -> Bool {
		request == currentRequest
	}

	mutating func revoke() {
		currentRequest &+= 1
	}
}

@MainActor
@Observable
final class VideoDetailViewModel {
	var videoInfo: VideoInfo? {
		didSet {
			guard let info = videoInfo, info.aid != oldValue?.aid else { return }
			PlaybackMemoryStore.shared.noteUploader(aid: info.aid, mid: info.owner.mid, name: info.owner.name)
		}
	}
	var relatedVideos: [VideoCard] = []
	@ObservationIgnored private var rawRelatedVideos: [VideoCard] = []
	var tagPublication: TagPublication?
	var tags: [VideoTag] { tagPublication?.tags ?? [] }
	@ObservationIgnored var tagRequestSerial: UInt64 = 0
	var comments: [CommentResult.CommentItem] = [] {
		didSet {
			commentRowsRevision &+= 1
			commentSeries = UUID()
			syncHotCommentPreviews()
		}
	}
	private(set) var hotCommentPreviews: [CommentResult.CommentItem] = []
	@ObservationIgnored private(set) var commentRowsRevision: UInt64 = 0
	@ObservationIgnored private(set) var commentSeries = UUID()

	func publishCommentAppend(_ rows: [CommentResult.CommentItem]) {
		// Only a retained-prefix append may reuse the previous page's row indexes.
		let series = commentSeries
		comments = rows
		commentSeries = series
	}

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
	var isLoading = false
	var error: String?
	var unavailability: PlaybackUnavailability?
	private(set) var playerLease: PlayerOwnerLease?
	var commentTotal: Int = 0
	@ObservationIgnored private(set) var commentDeletionRevision: UInt64 = 0

	func removeComment(rpid: Int) {
		comments.removeAll { $0.rpid == rpid }
		if pendingCommentSort != nil {
			pendingCommentSort?.rows.removeAll { $0.rpid == rpid }
			pendingCommentSort?.total = max(0, commentTotal - 1)
		}
		commentTotal = max(0, commentTotal - 1)
		commentDeletionRevision &+= 1
	}
	var isLiked = false
	var isDisliked = false
	var coinCount = 0
	var isCoined: Bool { coinCount > 0 }
	var maxCoins: Int { videoInfo?.copyright == 1 ? 2 : 1 }
	var isFavorited = false
	var isInWatchLater = false
	var hasShared = false
	var tripleComboCelebrationTick: Int = 0
	var isFollowingUp: Bool?
	var defaultFolderId: Int?
	var toast: ToastMessage?
	var currentCid: Int?
	var onlineCount: String?
	var cachedPreviewComments: VideoDetailScreenDataSnapshot.PreviewComments?
	@ObservationIgnored var prehydratedScreenSnapshot: VideoDetailScreenDataSnapshot?

	init(
		prehydratedSnapshot: VideoDetailScreenDataSnapshot? = nil,
		initialAspectRatioHint: CGFloat? = nil
	) {
		self.initialAspectRatioHint = initialAspectRatioHint
		LocalContentFilterStore.shared.addObserver(self) { model in
			model.applyRelatedVideoContentFilters()
		}
		if let snapshot = prehydratedSnapshot,
		   VideoDetailReactivationPolicy.retainsScreenData,
		   snapshot.accountSession == AuthManager.shared.sessionGeneration {
			self.prehydratedScreenSnapshot = snapshot
			self.videoInfo = snapshot.info
			self.loadedID = snapshot.id
			self.metadataAccountSession = snapshot.accountSession
			self.commentMetadataSource = CommentSource(
				videoID: snapshot.id,
				aid: snapshot.info.aid,
				generation: commentSourceGeneration
			)
			let resolvedCid = snapshot.cid.flatMap { cid in
				if let pages = snapshot.info.pages, !pages.isEmpty {
					return pages.contains(where: { $0.cid == cid }) ? cid : snapshot.info.cid
				}
				return cid == snapshot.info.cid ? cid : snapshot.info.cid
			} ?? snapshot.info.cid
			self.currentCid = resolvedCid
			if snapshot.hasLoadedRelated {
				self.setRawRelatedVideos(snapshot.related)
			}
			if let tags = snapshot.tags, tags.cid == resolvedCid {
				let source = TagSource(aid: snapshot.info.aid, cid: resolvedCid, serial: tagRequestSerial)
				self.tagPublication = TagPublication(source: source, tags: tags.values)
			}
			if let preview = snapshot.previewComments {
				self.cachedPreviewComments = preview
				self.commentTotal = preview.total
				self.commentsClosed = preview.commentsClosed
			} else {
				self.commentTotal = snapshot.info.stat.reply
			}
			if let interaction = snapshot.interaction {
				self.isFollowingUp = interaction.isFollowingUp
				self.isLiked = interaction.isLiked
				self.isDisliked = interaction.isDisliked
				self.coinCount = interaction.coinCount
				self.isFavorited = interaction.isFavorited
				self.isInWatchLater = interaction.isInWatchLater
				self.defaultFolderId = interaction.defaultFolderId
				self.seededInteractionAid = snapshot.info.aid
			}
		}
	}

	struct ActiveScreenCacheContext: Equatable {
		let id: VideoID
		let aid: Int
		let dataRequest: UInt64
		let accountSession: UUID
		let fetchedAt: ContinuousClock.Instant
		var hasLoadedRelated: Bool
	}

	var loadedID: VideoID?

	func matchesLoadedVideo(_ id: VideoID) -> Bool {
		loadedID == id && videoInfo != nil
	}
	@ObservationIgnored var startupTraceToken: StartupTrace.Token?
	@ObservationIgnored var initialAspectRatioHint: CGFloat?
	private var loadAdmission = VideoDetailLoadAdmission()
	@ObservationIgnored private var loadAccountSession: UUID?
	@ObservationIgnored var metadataAccountSession: UUID?
	@ObservationIgnored var retainedScreenData: CompletedScreenDataReceipt?
	@ObservationIgnored var activeScreenCacheContext: ActiveScreenCacheContext?
	@ObservationIgnored var seededInteractionAid: Int?
	@ObservationIgnored var retainedPlaybackAdmission = VideoDetailLoadAdmission()
	@ObservationIgnored var retainedPlaybackRequest: RetainedPlaybackRequest?
	@ObservationIgnored var interactionStateReceipt: InteractionStateReceipt?
	var commentSourceGeneration: UInt64 { loadAdmission.currentRequest }
	let commentUpload = CommentComposerUploadOwner()
	private let commentComposerIdentifier = UUID()
	private var commentReplacementEpoch: UInt64 = 0

	var commentComposerContext: CommentComposerUploadOwner.Context {
		.init(
			owner: commentComposerIdentifier,
			sourceRevision: commentSourceGeneration,
			replacementEpoch: commentReplacementEpoch
		)
	}

	func commentDraftWasReplaced() {
		commentReplacementEpoch &+= 1
		commentUpload.retire()
	}

	func hasCommentSource(for requestedID: VideoID) -> Bool {
		currentCommentSource?.videoID == requestedID
	}
	var currentCommentSource: CommentSource? {
		guard let source = commentMetadataSource,
			  source.generation == commentSourceGeneration,
			  source.videoID == loadedID, source.aid == videoInfo?.aid else { return nil }
		return source
	}
	func retainedCommentMetadataMatches(_ source: CommentSource, id: VideoID) -> Bool {
		source.videoID == id && loadedID == id && source.aid == videoInfo?.aid
	}
	var commentMetadataSource: CommentSource?
	var commentListReceipt: CommentListReceipt?
	var commentFeedback = CommentLoadFeedback()
	var commentAdmission = FeedLoadAdmission()
	@ObservationIgnored var pendingCommentSort: CommentSnapshot?
	var commentLoadingToken: FeedLoadToken?
	var commentRecoverySeed: UInt64?
	var commentRevocationWitness: CommentRevocationWitness?
	private var partAdmission = VideoDetailLoadAdmission()
	private var partSwitchInFlight: PartSwitchRequest?

	func adoptPlayerLease(_ lease: PlayerOwnerLease) {
		playerLease = lease
	}

	var commentPage: CommentListPage? = .first
	var commentsLoadedAid: Int?
	private var toastDismissTask: Task<Void, Never>?

	var commentSort: CommentSort = .top

	var commentsClosed = false

	var isLoadingComments: Bool { commentLoadingToken != nil }
	var commentsHaveMore: Bool { commentPage != nil }

	var commentsReadyForNavigation: Bool {
		guard let source = currentCommentSource else { return false }
		return commentsLoadedAid == source.aid && commentListReceipt?.source == source
	}

	var commentsAwaitingInitialResponse: Bool {
		!commentsReadyForNavigation && (isLoading || (currentCommentSource != nil
			&& (isLoadingComments || commentRecoverySeed == commentAdmission.generation)))
	}

	static func isClosedCommentsError(_ error: any Error) -> Bool {
		if case .apiError(let code, _)? = error as? BiliError {
			return code == 12002 || code == 12061
		}
		return false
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

	struct CrossPartResumePlan: Equatable, Sendable {
		let targetPage: VideoInfo.VideoPage
		let resumeAt: TimeInterval?
		let resumedPartNumber: Int

		static func == (lhs: Self, rhs: Self) -> Bool {
			lhs.targetPage.cid == rhs.targetPage.cid
				&& lhs.targetPage.page == rhs.targetPage.page
				&& lhs.targetPage.part == rhs.targetPage.part
				&& lhs.targetPage.duration == rhs.targetPage.duration
				&& lhs.resumeAt == rhs.resumeAt
				&& lhs.resumedPartNumber == rhs.resumedPartNumber
		}
	}

	struct InteractiveHistoryResumePlan: Equatable, Sendable {
		let targetCid: Int
		let edgeId: Int
		let title: String?
		let resumeAt: TimeInterval?
	}

	static func resolveInteractiveHistoryResume(
		info: VideoInfo,
		initialCid: Int,
		preferredCid: Int?,
		hasPendingReturn: Bool,
		resumePlaybackEnabled: Bool = PlayerPlaybackPreferences.resumePlayback,
		resumeMetadata: ServerResumeMetadata
	) -> InteractiveHistoryResumePlan? {
		guard resumePlaybackEnabled,
			  preferredCid == nil,
			  !hasPendingReturn,
			  let historyNode = resumeMetadata.interactiveHistoryNode,
			  historyNode.cid > 0,
			  historyNode.cid != initialCid else {
			return nil
		}
		let isMatchingCid: Bool = if let lastPlayCid = resumeMetadata.lastPlayCid, lastPlayCid > 0 {
			lastPlayCid == historyNode.cid
		} else {
			true
		}
		let resumeAt: TimeInterval? = if isMatchingCid {
			switch ServerResumeLookup.classify(lastPlayTimeMs: resumeMetadata.lastPlayTimeMs, duration: 0) {
			case .resume(let seconds):
				seconds
			case .noHistory, .watchedToEnd, .cancelled:
				nil
			}
		} else {
			nil
		}
		return InteractiveHistoryResumePlan(
			targetCid: historyNode.cid,
			edgeId: historyNode.edgeId,
			title: historyNode.title,
			resumeAt: resumeAt
		)
	}

	static func resolveCrossPartResume(
		info: VideoInfo,
		initialCid: Int,
		preferredCid: Int?,
		hasPendingReturn: Bool,
		lastPlayCid: Int?,
		lastPlayTimeMs: Int?
	) -> CrossPartResumePlan? {
		guard let pages = info.pages, pages.count > 1,
			  preferredCid == nil,
			  !hasPendingReturn,
			  let lastPlayCid, lastPlayCid > 0, lastPlayCid != initialCid,
			  let targetPage = pages.first(where: { $0.cid == lastPlayCid }) else {
			return nil
		}
		let partLookup = ServerResumeLookup.classify(
			lastPlayTimeMs: lastPlayTimeMs,
			duration: TimeInterval(targetPage.duration)
		)
		if partLookup == .watchedToEnd, targetPage.cid == pages.last?.cid {
			return nil
		}
		switch partLookup {
		case .resume(let seconds):
			return CrossPartResumePlan(
				targetPage: targetPage,
				resumeAt: seconds,
				resumedPartNumber: targetPage.page
			)
		case .noHistory, .watchedToEnd, .cancelled:
			return CrossPartResumePlan(
				targetPage: targetPage,
				resumeAt: nil,
				resumedPartNumber: targetPage.page
			)
		}
	}

	static func resolvedInitialCid(
		info: VideoInfo,
		pendingReturn: PendingMiniPlayerReturnVOD?,
		preferredCid: Int? = nil
	) -> Int {
		if let pendingReturn,
		   pendingReturn.aid == info.aid,
		   pendingReturn.source == .ugc {
			if let pages = info.pages, !pages.isEmpty {
				return pages.contains(where: { $0.cid == pendingReturn.cid })
					? pendingReturn.cid
					: info.cid
			}
			return pendingReturn.cid == info.cid ? pendingReturn.cid : info.cid
		}
		if let preferredCid, preferredCid > 0 {
			if let pages = info.pages, !pages.isEmpty {
				return pages.contains(where: { $0.cid == preferredCid })
					? preferredCid
					: info.cid
			}
			return preferredCid == info.cid ? preferredCid : info.cid
		}
		return info.cid
	}

	struct DeferredFreshPlayback {
		let id: VideoID
		let info: VideoInfo
		let initialCid: Int
		let initialPage: VideoInfo.VideoPage?
		let preferredCid: Int?
		let owner: String
		let lease: PlayerOwnerLease
		let request: UInt64
		let partBaseline: UInt64
	}

	enum DeferredPlayback {
		case fresh(DeferredFreshPlayback)
		case retained(data: CompletedScreenDataReceipt, owner: String, lease: PlayerOwnerLease)
	}

	var deferredPlayback: DeferredPlayback?
	var isAwaitingManualPlay: Bool { deferredPlayback != nil }

	@discardableResult
	func load(
		id: VideoID,
		preferredCid: Int? = nil,
		offlineStart: OfflinePlaybackHandoff.Trip? = nil,
		owner requestedOwner: String? = nil,
		lease retainedLease: PlayerOwnerLease? = nil,
		initialAspectRatioHint: CGFloat? = nil,
		autoPlay: Bool = PlayerPlaybackPreferences.shouldAutoPlayOnOpen()
	) async -> Bool {
		if loadedID != id || initialAspectRatioHint != nil {
			self.initialAspectRatioHint = initialAspectRatioHint
		}
		let owner = requestedOwner ?? PlayerViewModel.vodOwner(id)
		if offlineStart == nil, let info = videoInfo,
		   loadedID == id,
		   metadataAccountSession == AuthManager.shared.sessionGeneration,
		   error == nil,
		   unavailability == nil {
			let activeLease = retainedLease ?? playerLease
			if let pendingReturn = PlayerViewModel.shared.pendingMiniPlayerReturnVOD(
				forAid: info.aid,
				ownerLease: activeLease
			) {
				let targetCid = Self.resolvedInitialCid(info: info, pendingReturn: pendingReturn)
				if targetCid != currentCid,
				   PlayerViewModel.shared.consumeMiniPlayerReturnIfLiveVOD(
					   aid: info.aid,
					   cid: targetCid,
					   bvid: info.bvid,
					   source: .ugc,
					   quality: nil,
					   ownerLease: activeLease,
					   startupTraceToken: nil,
					   mediaResetID: nil,
					   recoveryCoverIdentity: nil,
					   cdnSwitchID: nil,
					   streamRetryID: nil
				   ) {
					currentCid = targetCid
					if let activeLease {
						adoptPlayerLease(activeLease)
					}
					retainedScreenData = retainedScreenData?.replacingPart(targetCid)
					let page = info.pages?.first(where: { $0.cid == targetCid })
					let artist: String = if let pages = info.pages, pages.count > 1,
											let page, !page.part.isEmpty {
						"P\(page.page) \(page.part)"
					} else {
						info.owner.name
					}
					PlayerViewModel.shared.setNowPlaying(
						title: info.title,
						artist: artist,
						cover: info.pic
					)
					installNextPartHandler()
					let tagReq = prepareTags(aid: info.aid, cid: targetCid, retainsDisplay: true) { [weak self] in
						self?.videoInfo?.aid == info.aid && self?.currentCid == targetCid
					}
					Task { [weak self] in
						guard let self else { return }
						await self.loadTags(tagReq)
						if tagReq.admits(), self.currentTagSource == tagReq.source {
							self.cacheIncrementalScreenData()
							self.cacheCompletedScreenData()
						}
					}
					cacheIncrementalScreenData()
					cacheCompletedScreenData()
					refreshOnlineCount()
					recoverCommentsAfterProvedLiveReactivation(id: id)
					PlayerLog.log(
						"[VideoDetailVM] adopted mini-player advanced part " +
						"aid=\(info.aid) cid=\(targetCid) owner=\(owner)"
					)
					return true
				}
			}
		}
		let retainedData = retainedDataForActivation(id: id)
		let decision = VideoDetailReactivationPolicy.decision(
			alreadyLive: offlineStart == nil && isLiveReactivation(id: id, owner: owner, retainedLease: retainedLease),
			dataRetained: offlineStart == nil && retainedData != nil
		)
		if decision == .alreadyLive {
			let player = PlayerViewModel.shared
			if let info = videoInfo, let cid = currentCid {
				let consumedReturn = player.consumeMiniPlayerReturnIfLiveVOD(
					aid: info.aid,
					cid: cid,
					bvid: info.bvid,
					source: .ugc,
					quality: nil,
					ownerLease: retainedLease ?? playerLease,
					startupTraceToken: nil,
					mediaResetID: nil,
					recoveryCoverIdentity: nil,
					cdnSwitchID: nil,
					streamRetryID: nil
				)
				if !consumedReturn, let lease = retainedLease ?? playerLease,
				   !player.isAmbientVideoLoaded(for: lease) {
					player.restoreAmbientForReusedVOD(ownerLease: lease)
				}
				installNextPartHandler()
			}
			recoverCommentsAfterProvedLiveReactivation(id: id)
			PlayerLog.log(
				"[VideoDetailVM] re-activation is a no-op — already live " +
				"aid=\(videoInfo?.aid ?? 0) cid=\(currentCid ?? 0) " +
				"t=\(String(format: "%.1f", player.mediaTime))s owner=\(owner)"
			)
			return true
		}
		if decision == .dataRetained, let retainedData {
			return await resumeRetainedPlayback(
				data: retainedData, owner: owner, lease: retainedLease, autoPlay: autoPlay
			)
		}
		deferredPlayback = nil
		let cachedData = initialScreenDataCandidate(for: id)
		clearInMemoryRetainedScreenData()
		let request = loadAdmission.begin()
		let accountSession = AuthManager.shared.sessionGeneration
		loadAccountSession = accountSession
		interactionStateReceipt = nil
		if cachedData == nil || self.videoInfo?.aid != cachedData?.info.aid {
			onlineCount = nil
		}
		if let cachedData {
			let sameAid = self.videoInfo?.aid == cachedData.info.aid
			if !sameAid {
				hasShared = false
				favFolders = []
			}
			if let preview = cachedData.previewComments {
				cachedPreviewComments = preview
			} else if !sameAid {
				cachedPreviewComments = nil
			}
			if let interaction = cachedData.interaction {
				isFollowingUp = interaction.isFollowingUp
				isLiked = interaction.isLiked
				isDisliked = interaction.isDisliked
				coinCount = interaction.coinCount
				isFavorited = interaction.isFavorited
				isInWatchLater = interaction.isInWatchLater
				defaultFolderId = interaction.defaultFolderId
				seededInteractionAid = cachedData.info.aid
			} else if !sameAid {
				isFollowingUp = nil
				isLiked = false
				isDisliked = false
				coinCount = 0
				isFavorited = false
				isInWatchLater = false
				defaultFolderId = nil
				seededInteractionAid = nil
			}
			if !sameAid, cachedData.tags == nil {
				retireTags()
			}
			if !sameAid, !cachedData.hasLoadedRelated {
				setRawRelatedVideos([])
			}
		} else {
			retireTags()
			setRawRelatedVideos([])
			cachedPreviewComments = nil
			isFollowingUp = nil
			isLiked = false
			isDisliked = false
			coinCount = 0
			isFavorited = false
			isInWatchLater = false
			hasShared = false
			favFolders = []
			defaultFolderId = nil
			seededInteractionAid = nil
		}
		commentUpload.retire()
		commentRevocationWitness = nil
		retireCommentRequests()
		isLoading = true
		error = nil
		unavailability = nil
		let traceToken = StartupTrace.begin("vod-detail")
		startupTraceToken = traceToken
		let lease: PlayerOwnerLease
		if let retainedLease {
			guard retainedLease.owner == owner,
				  PlayerViewModel.shared.isCurrentOwner(retainedLease) else {
				StartupTrace.abort("stale-owner", token: traceToken)
				if loadAdmission.admits(request) {
					isLoading = false
				}
				_ = ensureCommentSource(for: id)
				return false
			}
			lease = retainedLease
		} else {
			lease = PlayerViewModel.shared.claimOwnerLease(owner: owner)
		}
		playerLease = lease
		defer {
			if loadAdmission.admits(request) {
				isLoading = false
			}
		}

		do {
			let metadata = try await initialScreenMetadata(id: id, cached: cachedData)
			let info = metadata.info
			guard ownsCurrentLoad(request, lease: lease) else {
				StartupTrace.abort("stale-page-request", token: traceToken)
				return false
			}
			let previousAid = self.videoInfo?.aid
			let previousCid = self.currentCid
			if previousAid != info.aid {
				self.onlineCount = nil
				self.hasShared = false
				self.favFolders = []
			}
			if self.videoInfo?.aid != info.aid || self.loadedID != id {
				self.videoInfo = info
			}
			metadataAccountSession = accountSession
			let fetchedAt = metadata.fetchedAt
			StartupTrace.mark(metadata.readyMark, token: traceToken)
			self.loadedID = id
			commentMetadataSource = CommentSource(videoID: id, aid: info.aid, generation: request)
			commentRevocationWitness = nil
			commentListReceipt = nil
			commentFeedback = CommentLoadFeedback()
			let pendingReturn = PlayerViewModel.shared.pendingMiniPlayerReturnVOD(
				forAid: info.aid,
				ownerLease: lease
			)
			let initialCid = Self.resolvedInitialCid(
				info: info,
				pendingReturn: offlineStart == nil ? pendingReturn : nil,
				preferredCid: offlineStart?.cid ?? preferredCid ?? cachedData?.cid
			)
			if let offlineStart, !offlineStart.matches(aid: info.aid, cid: initialCid, source: .ugc) {
				StartupTrace.abort("offline-part-unavailable", token: traceToken)
				offlineStart.fail()
				return false
			}
			let initialPage = info.pages?.first(where: { $0.cid == initialCid })
			if previousAid == info.aid, previousCid != initialCid {
				self.onlineCount = nil
			}
			self.currentCid = initialCid
			let initialPartBaseline = partAdmission.currentRequest
			comments = []
			commentPage = .first
			commentsClosed = cachedData?.previewComments?.commentsClosed ?? false
			commentsLoadedAid = nil
			PlayerViewModel.shared.setAmbientCoverURL(info.pic, ownerLease: lease)

			let cachedHasRelated = cachedData?.hasLoadedRelated == true && cachedData?.info.aid == info.aid
			if cachedHasRelated, let cachedRelated = cachedData?.related {
				setRawRelatedVideos(cachedRelated)
			}
			activeScreenCacheContext = ActiveScreenCacheContext(
				id: id,
				aid: info.aid,
				dataRequest: request,
				accountSession: accountSession,
				fetchedAt: fetchedAt,
				hasLoadedRelated: cachedHasRelated
			)

			let tagRequest = prepareTags(
				aid: info.aid,
				cid: initialCid,
				retainsDisplay: cachedData != nil
			) { [weak self] in
				guard let self else { return false }
				return self.ownsCurrentLoad(request, lease: lease)
					&& self.partAdmission.admits(initialPartBaseline)
					&& self.currentCid == initialCid
			}
			loadInitialTags(tagRequest, cached: cachedData)
			cacheIncrementalScreenData(fallbackCached: cachedData)

			if AuthManager.shared.isLoggedIn {
				Task {
					await self.loadInteractionState(
						aid: info.aid,
						ownerMid: info.owner.mid,
						request: request,
						lease: lease,
						accountSession: accountSession
					)
				}
			}

			async let related = loadInitialRelatedVideos(
				aid: info.aid, cached: cachedData, request: request, lease: lease
			)
			let initialComments = prepareCommentRequest(purpose: .initial, from: currentCommentSource)
			async let firstComments: Void = loadInitialComments(
				initialComments, request: request, lease: lease
			)
			let partDuration = initialPage?.duration ?? info.duration
			let player = PlayerViewModel.shared
			let isLiveMiniPlayerReturn = player.matchesLiveMiniPlayerReturnVOD(
				aid: info.aid,
				cid: initialCid,
				source: .ugc,
				ownerLease: lease
			)
			let isAlreadyPlayingTargetVOD = offlineStart == nil && !isLiveMiniPlayerReturn
				&& player.isCurrentOwner(lease)
				&& player.mode == .vod
				&& player.currentAid == info.aid
				&& player.currentCid == initialCid
				&& player.currentSource == .ugc
				&& player.currentURL != nil
				&& !player.currentPlaybackTerminalState.isTerminal
				&& player.error == nil
				&& player.unavailability == nil
				&& !player.terminalOpenFailure
			let shouldDeferPlayback = offlineStart == nil
				&& !isLiveMiniPlayerReturn
				&& !isAlreadyPlayingTargetVOD
				&& !autoPlay
			let speculativePlayURL: PlayerViewModel.SpeculativePlayURL?
			let resumeMetadata: ServerResumeMetadata
			if offlineStart != nil || shouldDeferPlayback {
				speculativePlayURL = nil
				resumeMetadata = .noHistory
			} else if isLiveMiniPlayerReturn || isAlreadyPlayingTargetVOD {
				PlayerLog.log(
					"[VideoDetailVM] skipping serverResumePoint for live session " +
					"aid=\(info.aid) cid=\(initialCid)"
				)
				speculativePlayURL = nil
				resumeMetadata = .noHistory
			} else {
				let speculatedQuality = PlayerViewModel.preferredQuality
				let aidForSpec = info.aid
				let cidForSpec = initialCid
				speculativePlayURL = PlayerViewModel.SpeculativePlayURL(
					aid: aidForSpec,
					cid: cidForSpec,
					quality: speculatedQuality,
					task: Task {
						try? await VideoAPI.getPlayURL(
							aid: aidForSpec,
							cid: cidForSpec,
							quality: speculatedQuality,
							fnval: 4048
						)
					}
				)
				resumeMetadata = await PlayerViewModel.serverResumeMetadata(
					aid: info.aid,
					cid: initialCid,
					duration: TimeInterval(partDuration),
					ownerLease: lease
				)
			}
			guard ownsCurrentLoad(request, lease: lease) else {
				speculativePlayURL?.task.cancel()
				StartupTrace.abort("stale-page-request", token: traceToken)
				return false
			}
			let initialPartStillSelected: () -> Bool = {
				self.ownsCurrentLoad(request, lease: lease)
					&& self.partAdmission.admits(initialPartBaseline)
					&& self.currentCid == initialCid
					&& self.partSwitchInFlight == nil
			}
			var effectiveCid = initialCid
			var effectivePage = initialPage
			if initialPartStillSelected() {
				if shouldDeferPlayback {
					let pending = DeferredFreshPlayback(
						id: id,
						info: info,
						initialCid: initialCid,
						initialPage: initialPage,
						preferredCid: preferredCid,
						owner: lease.owner,
						lease: lease,
						request: request,
						partBaseline: initialPartBaseline
					)
					deferredPlayback = .fresh(pending)
					let resolvedAspectRatioHint = initialPage?.dimension?.effectiveAspectRatio
						?? info.dimension?.effectiveAspectRatio
						?? self.initialAspectRatioHint
					player.prepareDeferredStandby(
						aid: info.aid,
						cid: initialCid,
						bvid: info.bvid,
						source: .ugc,
						durationSeconds: partDuration,
						portraitHint: initialPage?.dimension?.isPortrait ?? info.dimension?.isPortrait,
						aspectRatioHint: resolvedAspectRatioHint,
						coverURL: info.pic,
						ownerLease: lease,
						onStart: { [weak self] seekTime in
							self?.startDeferredPlayback(at: seekTime)
						}
					)
					installNextPartHandler()
					StartupTrace.abort("deferred-manual-play", token: traceToken)
				} else if isAlreadyPlayingTargetVOD {
					player.restoreAmbientForReusedVOD(ownerLease: lease)
					let resolvedAspectRatioHint = initialPage?.dimension?.effectiveAspectRatio
						?? info.dimension?.effectiveAspectRatio
						?? self.initialAspectRatioHint
					player.applyAspectRatioHint(resolvedAspectRatioHint)
					StartupTrace.abort("already-playing-target-vod", token: traceToken)
					PlayerLog.log(
						"[VideoDetailVM] adopted live playback without reload aid=\(info.aid) cid=\(initialCid)"
					)
				} else {
					guard case .load(let rawResumeAt) = resumeMetadata.lookup.loadDecision() else {
						speculativePlayURL?.task.cancel()
						StartupTrace.abort("resume-lookup-cancelled", token: traceToken)
						PlayerLog.log(
							"[VideoDetailVM] load aborted — resume lookup cancelled aid=\(info.aid) cid=\(initialCid)"
						)
						return false
					}
					let crossPart = Self.resolveCrossPartResume(
						info: info,
						initialCid: initialCid,
						preferredCid: preferredCid,
						hasPendingReturn: pendingReturn != nil,
						lastPlayCid: resumeMetadata.lastPlayCid,
						lastPlayTimeMs: resumeMetadata.lastPlayTimeMs
					)
					let interactiveHistory = crossPart == nil
						? Self.resolveInteractiveHistoryResume(
							info: info,
							initialCid: initialCid,
							preferredCid: preferredCid,
							hasPendingReturn: pendingReturn != nil,
							resumeMetadata: resumeMetadata
						)
						: nil
					let effectiveResumeAt: TimeInterval?
					let resumedPartNumber: Int?
					if let crossPart {
						effectiveCid = crossPart.targetPage.cid
						effectivePage = crossPart.targetPage
						self.currentCid = effectiveCid
						self.onlineCount = nil
						PlayerViewModel.shared.clearPlayerInfoHandoff(matching: lease)
						let switchedCid = effectiveCid
						let crossPartTagRequest = prepareTags(aid: info.aid, cid: switchedCid) { [weak self] in
							guard let self else { return false }
							return self.ownsCurrentLoad(request, lease: lease)
								&& self.partAdmission.admits(initialPartBaseline)
								&& self.currentCid == switchedCid
						}
						loadInitialTags(crossPartTagRequest, cached: nil)
						cacheIncrementalScreenData()
						effectiveResumeAt = crossPart.resumeAt
						resumedPartNumber = crossPart.resumedPartNumber
						PlayerLog.log(
							"[VideoDetailVM] cross-part resume aid=\(info.aid) " +
							"cid=\(initialCid)→\(effectiveCid) (P\(crossPart.resumedPartNumber)) " +
							"resumeAt=\(crossPart.resumeAt.map { String(format: "%.0fs", $0) } ?? "0s")"
						)
					} else if let interactiveHistory {
						effectiveCid = interactiveHistory.targetCid
						effectivePage = info.pages?.first(where: { $0.cid == effectiveCid })
						self.currentCid = effectiveCid
						self.onlineCount = nil
						PlayerViewModel.shared.clearPlayerInfoHandoff(matching: lease)
						let switchedCid = effectiveCid
						let branchTagRequest = prepareTags(aid: info.aid, cid: switchedCid) { [weak self] in
							guard let self else { return false }
							return self.ownsCurrentLoad(request, lease: lease)
								&& self.partAdmission.admits(initialPartBaseline)
								&& self.currentCid == switchedCid
						}
						loadInitialTags(branchTagRequest, cached: nil)
						cacheIncrementalScreenData()
						effectiveResumeAt = interactiveHistory.resumeAt
						resumedPartNumber = nil
						if let graphVersion = resumeMetadata.interactiveGraphVersion, graphVersion > 0 {
							InteractiveVideoController.shared.bootstrap(
								aid: info.aid,
								bvid: info.bvid,
								cid: switchedCid,
								graphVersion: graphVersion,
								historyNode: PlayerV2Info.InteractionInfo.HistoryNode(
									nodeId: interactiveHistory.edgeId > 0 ? interactiveHistory.edgeId : nil,
									title: interactiveHistory.title,
									cid: interactiveHistory.targetCid
								),
								ownerLease: lease
							)
						}
						PlayerLog.log(
							"[Stein] resuming history node aid=\(info.aid) " +
							"edgeId=\(interactiveHistory.edgeId) cid=\(initialCid)→\(effectiveCid) " +
							"resumeAt=\(interactiveHistory.resumeAt.map { String(format: "%.0fs", $0) } ?? "0s")"
						)
					} else {
						if let lastPlayCid = resumeMetadata.lastPlayCid,
						   lastPlayCid > 0,
						   lastPlayCid != initialCid {
							effectiveResumeAt = nil
						} else {
							effectiveResumeAt = rawResumeAt
						}
						if let pages = info.pages, pages.count > 1,
						   let page = initialPage,
						   preferredCid != nil,
						   page.page > 1,
						   let effectiveResumeAt, effectiveResumeAt > 2 {
							resumedPartNumber = page.page
						} else {
							resumedPartNumber = nil
						}
					}
					let resolvedAspectRatioHint = effectivePage?.dimension?.effectiveAspectRatio
						?? info.dimension?.effectiveAspectRatio
						?? self.initialAspectRatioHint
					let targetCid = effectiveCid
					let matchedPrefetch: PlayerViewModel.SpeculativePlayURL?
					if let speculativePlayURL, speculativePlayURL.cid == targetCid {
						matchedPrefetch = speculativePlayURL
					} else {
						speculativePlayURL?.task.cancel()
						matchedPrefetch = nil
					}
					installInteractiveBranchHandler()
					StartupTrace.mark("resume-point-ready", token: traceToken)
					await PlayerViewModel.shared.loadVOD(
						aid: info.aid, cid: targetCid, bvid: info.bvid,
						resumeAt: effectiveResumeAt,
						resumedPartNumber: resumedPartNumber,
						offlinePoint: offlineStart?.point,
						portraitHint: effectivePage?.dimension?.isPortrait ?? info.dimension?.isPortrait,
						aspectRatioHint: resolvedAspectRatioHint,
						owner: lease.owner,
						ownerLease: lease,
						startupTraceToken: traceToken,
						requestAdmission: { [weak self] in
							guard let self else { return false }
							return self.ownsCurrentLoad(request, lease: lease)
								&& self.partAdmission.admits(initialPartBaseline)
								&& self.currentCid == targetCid
								&& self.partSwitchInFlight == nil
						},
						prefetchedPlayURL: matchedPrefetch
					)
					offlineStart?.watchOpening(player: player, lease: lease)
				}
			} else {
				speculativePlayURL?.task.cancel()
				StartupTrace.abort("superseded-by-part-switch", token: traceToken)
				let cidDesc = self.currentCid ?? -1
				PlayerLog.log(
					"[VideoDetailVM] initial part cid=\(initialCid) skipped (superseded by part switch, cid=\(cidDesc))"
				)
			}

			let relatedLoaded = await related
			await firstComments
			guard ownsCurrentLoad(request, lease: lease) else { return false }
			let settledEffectiveCid = effectiveCid
			let effectivePartStillSelected = self.ownsCurrentLoad(request, lease: lease)
				&& self.partAdmission.admits(initialPartBaseline)
				&& self.currentCid == settledEffectiveCid
				&& self.partSwitchInFlight == nil
			if effectivePartStillSelected, !shouldDeferPlayback {
				let artist: String = if let pages = info.pages, pages.count > 1,
										let page = effectivePage, !page.part.isEmpty {
					"P\(page.page) \(page.part)"
				} else {
					info.owner.name
				}
				PlayerViewModel.shared.setNowPlaying(
					title: info.title,
					artist: artist,
					cover: info.pic
				)
				installNextPartHandler()
			}
			let settledCid = currentCid ?? settledEffectiveCid
			retainCompletedScreenData(
				.init(id: id, aid: info.aid, cid: settledCid, dataRequest: request,
					  accountSession: accountSession, fetchedAt: fetchedAt),
				relatedLoaded: relatedLoaded, partSwitchPending: partSwitchInFlight != nil
			)
			if effectivePartStillSelected {
				refreshOnlineCount(request: request, lease: lease)
			}
			return true
		} catch {
			guard ownsCurrentLoad(request, lease: lease) else {
				StartupTrace.abort("stale-page-request", token: traceToken)
				return false
			}
			let reason = PlaybackAvailabilityPolicy.unavailability(forAny: error)
			self.unavailability = reason
			self.error = reason?.message ?? error.localizedDescription
			if let reason, PlayerViewModel.shared.isCurrentOwner(lease) {
				PlayerViewModel.shared.markUnavailable(reason, detail: "detail-load")
			}
			if retainedLease == nil {
				PlayerViewModel.shared.endOwnerPlayback(lease: lease)
			}
			StartupTrace.abort("load-failed", token: traceToken)
			offlineStart?.fail()
			PlayerLog.log(
				"[VideoDetailVM] load failed (unavailable=\(reason?.rawValue ?? "no")): \(error)"
			)
			return false
		}
	}

	private func loadInitialRelatedVideos(
		aid: Int, cached: VideoDetailScreenDataSnapshot?, request: UInt64, lease: PlayerOwnerLease
	) async -> Bool {
		let videos = try? await initialRelatedVideos(aid: aid, cached: cached)
		guard !Task.isCancelled, ownsCurrentLoad(request, lease: lease) else { return false }
		setRawRelatedVideos(videos ?? [])
		if videos != nil {
			if activeScreenCacheContext?.dataRequest == request {
				activeScreenCacheContext?.hasLoadedRelated = true
			}
			cacheIncrementalScreenData()
		}
		return videos != nil
	}

	func setRawRelatedVideos(_ videos: [VideoCard]) {
		rawRelatedVideos = videos
		applyRelatedVideoContentFilters()
	}

	func applyRelatedVideoContentFilters() {
		guard !rawRelatedVideos.isEmpty || !relatedVideos.isEmpty else { return }
		let store = LocalContentFilterStore.shared
		relatedVideos = rawRelatedVideos.filter { video in
			!store.shouldHideVideo(
				aid: video.aid,
				bvid: video.bvid,
				mid: video.owner.mid,
				title: video.title,
				includeCloudBlocklist: true
			)
		}
	}

	private func loadInitialComments(
		_ initial: PreparedCommentRequest?, request: UInt64, lease: PlayerOwnerLease
	) async {
		guard let initial else { return }
		var succeeded = false
		defer { finishCommentRequest(initial, succeeded: succeeded) }
		guard !Task.isCancelled, ownsCurrentLoad(request, lease: lease) else { return }
		let response = await fetchCommentResponse(initial)
		guard !Task.isCancelled, ownsCurrentLoad(request, lease: lease) else { return }
		succeeded = consumeCommentResponse(response, for: initial)
		if succeeded || commentsClosed {
			cachedPreviewComments = nil
			cacheIncrementalScreenData()
		}
	}

	// MARK: - Multi-P parts

	func installNextPartHandler() {
		installInteractiveBranchHandler()
		let player = PlayerViewModel.shared
		guard let info = videoInfo, let cid = currentCid else {
			player.onPreviousEpisode = nil
			player.onNextEpisode = nil
			player.onPlaybackEnded = nil
			return
		}

		if let existing = player.playbackQueue,
		   let synced = reusableExistingQueue(existing, info: info, cid: cid) {
			player.setPlaybackQueue(
				synced,
				liveNavigationHandler: makeLivePartNavigationHandler(aid: info.aid)
			)
			return
		}

		let routeVideoID = loadedID ?? (info.bvid.isEmpty ? .aid(info.aid) : .bvid(info.bvid))
		if let season = info.ugcSeason,
		   let seasonQueue = PlaybackQueueContext.ugcSeason(
			   season, info: info, videoID: routeVideoID, currentCid: cid
		   ) {
			player.setPlaybackQueue(
				seasonQueue,
				liveNavigationHandler: makeLivePartNavigationHandler(aid: info.aid)
			)
			return
		}

		guard let pages = info.pages, pages.count > 1,
			  pages.contains(where: { $0.cid == cid }) else {
			player.setPlaybackQueue(nil)
			return
		}

		let queue = PlaybackQueueContext.videoParts(
			info: info, videoID: routeVideoID, currentCid: cid
		)
		player.setPlaybackQueue(
			queue,
			liveNavigationHandler: makeLivePartNavigationHandler(aid: info.aid)
		)
	}

	func reusableExistingQueue(
		_ existing: PlaybackQueueContext,
		info: VideoInfo,
		cid: Int
	) -> PlaybackQueueContext? {
		switch existing.kind {
		case .playlist:
			guard existing.matchingItem(aid: info.aid, cid: cid, source: .ugc) != nil
				|| existing.items.contains(where: { $0.aid == info.aid && $0.source == .ugc }) else {
				return nil
			}
			let routeVideoID = loadedID ?? (info.bvid.isEmpty ? .aid(info.aid) : .bvid(info.bvid))
			let expanded = existing.expandingMultiPartVideo(
				info: info,
				videoID: routeVideoID,
				currentCid: cid
			)
			return expanded.selecting(aid: info.aid, cid: cid)
		case .ugcSeason(let existingSeasonId):
			guard let season = info.ugcSeason,
				  existingSeasonId == season.id,
				  existing.matchingItem(aid: info.aid, cid: cid, source: .ugc) != nil else {
				return nil
			}
			let hasStaleExpandedOtherVideo = existing.items.contains {
				$0.aid != info.aid && $0.isMultiPart
			}
			guard !hasStaleExpandedOtherVideo else {
				return nil
			}
			let expectedParts = max(1, info.pages?.count ?? 1)
			let matchingPartCount = existing.items.filter { $0.aid == info.aid }.count
			let seasonEntriesForCurrentAid = season.allEpisodes
				.filter { $0.aid == info.aid && $0.cid > 0 }
				.count
			guard matchingPartCount == max(expectedParts, seasonEntriesForCurrentAid) else {
				return nil
			}
			return existing.selecting(aid: info.aid, cid: cid)
		case .videoParts, .bangumiSeason, .offline:
			return nil
		}
	}

	func adoptExternalPartSwitch(cid: Int) {
		guard let info = videoInfo, cid > 0, currentCid != cid else { return }
		currentCid = cid
		onlineCount = nil
		installNextPartHandler()
		let tagRequest = prepareTags(aid: info.aid, cid: cid, retainsDisplay: true) { [weak self] in
			self?.videoInfo?.aid == info.aid && self?.currentCid == cid
		}
		Task { [weak self] in
			guard let self else { return }
			await self.loadTags(tagRequest)
			if tagRequest.admits(), self.currentTagSource == tagRequest.source {
				self.cacheIncrementalScreenData()
				self.cacheCompletedScreenData()
			}
		}
		retainCompletedPart(cid: cid)
		cacheIncrementalScreenData()
		cacheCompletedScreenData()
		refreshOnlineCount()
	}

	private func makeLivePartNavigationHandler(aid: Int) -> (Int) -> Bool {
		{ [weak self] offset in
			guard let self, self.videoInfo?.aid == aid else { return false }
			if let queue = PlayerViewModel.shared.playbackQueue {
				guard let nextItem = queue.item(atOffset: offset),
					  nextItem.aid == aid,
					  nextItem.cid != self.currentCid,
					  let targetPage = self.videoInfo?.pages?.first(where: { $0.cid == nextItem.cid }) else {
					return false
				}
				Task { @MainActor [weak self] in
					guard let self else { return }
					self.showToast(String(localized: "Playing P\(targetPage.page)…"), style: .progress)
					await self.switchPage(targetPage)
				}
				return true
			}
			guard self.canPlayAdjacentPart(offset: offset) else { return false }
			Task { @MainActor [weak self] in
				await self?.playAdjacentPart(offset: offset)
			}
			return true
		}
	}

	func startDeferredPlayback(at explicitPosition: TimeInterval? = nil) {
		guard let pending = deferredPlayback else { return }
		deferredPlayback = nil
		let player = PlayerViewModel.shared
		switch pending {
		case .fresh(let fresh):
			guard ownsCurrentLoad(fresh.request, lease: fresh.lease),
				  partAdmission.admits(fresh.partBaseline),
				  currentCid == fresh.initialCid,
				  partSwitchInFlight == nil else { return }
			player.deferredStandbyPlay = nil
			player.playbackIntent = .playing
			player.isBuffering = true
			Task { @MainActor [weak self] in
				await self?.performDeferredFreshPlayback(fresh, explicitPosition: explicitPosition)
			}
		case .retained(let data, let owner, let lease):
			guard player.isCurrentOwner(lease), matchesRetainedScreenData(data) else { return }
			player.deferredStandbyPlay = nil
			player.playbackIntent = .playing
			player.isBuffering = true
			Task { @MainActor [weak self] in
				_ = await self?.resumeRetainedPlayback(
					data: data,
					owner: owner,
					lease: lease,
					autoPlay: true,
					explicitPosition: explicitPosition
				)
			}
		}
	}

	private func performDeferredFreshPlayback(
		_ fresh: DeferredFreshPlayback,
		explicitPosition: TimeInterval?
	) async {
		let info = fresh.info
		let initialCid = fresh.initialCid
		let initialPage = fresh.initialPage
		let lease = fresh.lease
		let request = fresh.request
		let initialPartBaseline = fresh.partBaseline
		let partDuration = initialPage?.duration ?? info.duration
		let stillValid: () -> Bool = {
			self.ownsCurrentLoad(request, lease: lease)
				&& self.partAdmission.admits(initialPartBaseline)
				&& self.currentCid == initialCid
				&& self.partSwitchInFlight == nil
		}
		guard stillValid() else { return }
		let traceToken = StartupTrace.begin("vod-detail-deferred-play")
		startupTraceToken = traceToken

		var effectiveCid = initialCid
		var effectivePage = initialPage
		var effectiveResumeAt = explicitPosition
		var resumedPartNumber: Int?
		if explicitPosition == nil {
			let resumeMetadata = await PlayerViewModel.serverResumeMetadata(
				aid: info.aid,
				cid: initialCid,
				duration: TimeInterval(partDuration),
				ownerLease: lease
			)
			guard stillValid() else {
				StartupTrace.abort("deferred-play-withdrawn", token: traceToken)
				return
			}
			guard case .load(let rawResumeAt) = resumeMetadata.lookup.loadDecision() else {
				StartupTrace.abort("resume-lookup-cancelled", token: traceToken)
				return
			}
			let crossPart = Self.resolveCrossPartResume(
				info: info,
				initialCid: initialCid,
				preferredCid: fresh.preferredCid,
				hasPendingReturn: false,
				lastPlayCid: resumeMetadata.lastPlayCid,
				lastPlayTimeMs: resumeMetadata.lastPlayTimeMs
			)
			let interactiveHistory = crossPart == nil
				? Self.resolveInteractiveHistoryResume(
					info: info,
					initialCid: initialCid,
					preferredCid: fresh.preferredCid,
					hasPendingReturn: false,
					resumeMetadata: resumeMetadata
				)
				: nil
			if let crossPart {
				effectiveCid = crossPart.targetPage.cid
				effectivePage = crossPart.targetPage
				self.currentCid = effectiveCid
				self.onlineCount = nil
				PlayerViewModel.shared.clearPlayerInfoHandoff(matching: lease)
				let switchedCid = effectiveCid
				let crossPartTagRequest = prepareTags(aid: info.aid, cid: switchedCid) { [weak self] in
					guard let self else { return false }
					return self.ownsCurrentLoad(request, lease: lease)
						&& self.partAdmission.admits(initialPartBaseline)
						&& self.currentCid == switchedCid
				}
				loadInitialTags(crossPartTagRequest, cached: nil)
				cacheIncrementalScreenData()
				effectiveResumeAt = crossPart.resumeAt
				resumedPartNumber = crossPart.resumedPartNumber
			} else if let interactiveHistory {
				effectiveCid = interactiveHistory.targetCid
				effectivePage = info.pages?.first(where: { $0.cid == effectiveCid })
				self.currentCid = effectiveCid
				self.onlineCount = nil
				PlayerViewModel.shared.clearPlayerInfoHandoff(matching: lease)
				let switchedCid = effectiveCid
				let branchTagRequest = prepareTags(aid: info.aid, cid: switchedCid) { [weak self] in
					guard let self else { return false }
					return self.ownsCurrentLoad(request, lease: lease)
						&& self.partAdmission.admits(initialPartBaseline)
						&& self.currentCid == switchedCid
				}
				loadInitialTags(branchTagRequest, cached: nil)
				cacheIncrementalScreenData()
				effectiveResumeAt = interactiveHistory.resumeAt
				if let graphVersion = resumeMetadata.interactiveGraphVersion, graphVersion > 0 {
					InteractiveVideoController.shared.bootstrap(
						aid: info.aid,
						bvid: info.bvid,
						cid: switchedCid,
						graphVersion: graphVersion,
						historyNode: PlayerV2Info.InteractionInfo.HistoryNode(
							nodeId: interactiveHistory.edgeId > 0 ? interactiveHistory.edgeId : nil,
							title: interactiveHistory.title,
							cid: interactiveHistory.targetCid
						),
						ownerLease: lease
					)
				}
			} else {
				if let lastPlayCid = resumeMetadata.lastPlayCid,
				   lastPlayCid > 0,
				   lastPlayCid != initialCid {
					effectiveResumeAt = nil
				} else {
					effectiveResumeAt = rawResumeAt
				}
				if let pages = info.pages, pages.count > 1,
				   let page = initialPage,
				   fresh.preferredCid != nil,
				   page.page > 1,
				   let effectiveResumeAt, effectiveResumeAt > 2 {
					resumedPartNumber = page.page
				}
			}
		}
		let targetCid = effectiveCid
		let resolvedAspectRatioHint = effectivePage?.dimension?.effectiveAspectRatio
			?? info.dimension?.effectiveAspectRatio
			?? self.initialAspectRatioHint
		installInteractiveBranchHandler()
		StartupTrace.mark("resume-point-ready", token: traceToken)
		await PlayerViewModel.shared.loadVOD(
			aid: info.aid, cid: targetCid, bvid: info.bvid,
			resumeAt: effectiveResumeAt,
			resumedPartNumber: resumedPartNumber,
			portraitHint: effectivePage?.dimension?.isPortrait ?? info.dimension?.isPortrait,
			aspectRatioHint: resolvedAspectRatioHint,
			owner: lease.owner,
			ownerLease: lease,
			startupTraceToken: traceToken,
			requestAdmission: { [weak self] in
				guard let self else { return false }
				return self.ownsCurrentLoad(request, lease: lease)
					&& self.partAdmission.admits(initialPartBaseline)
					&& self.currentCid == targetCid
					&& self.partSwitchInFlight == nil
			}
		)
		guard ownsCurrentLoad(request, lease: lease),
			  partAdmission.admits(initialPartBaseline),
			  currentCid == targetCid,
			  partSwitchInFlight == nil else { return }
		let artist: String = if let pages = info.pages, pages.count > 1,
								let page = effectivePage, !page.part.isEmpty {
			"P\(page.page) \(page.part)"
		} else {
			info.owner.name
		}
		PlayerViewModel.shared.setNowPlaying(
			title: info.title,
			artist: artist,
			cover: info.pic
		)
		installNextPartHandler()
	}

	func switchPage(_ page: VideoInfo.VideoPage) async {
		guard let lease = playerLease,
			  PlayerViewModel.shared.isCurrentOwner(lease),
			  let info = videoInfo,
			  loadedID != nil,
			  page.cid != currentCid else { return }
		deferredPlayback = nil
		retireRetainedPlayback(reason: "part-switch")
		let request = partSwitchRequest(loadRequest: loadAdmission.currentRequest)
		defer { settlePartSwitch(request) }
		currentCid = page.cid
		onlineCount = nil
		let tagRequest = prepareTags(aid: info.aid, cid: page.cid, retainsDisplay: true) { [weak self] in
			self?.ownsPartSwitch(request, lease: lease) == true
		}
		Task { [weak self] in
			guard let self else { return }
			await self.loadTags(tagRequest)
			if tagRequest.admits(), self.currentTagSource == tagRequest.source {
				self.cacheIncrementalScreenData()
				self.cacheCompletedScreenData()
			}
		}
		let owner = lease.owner
		PlayerViewModel.shared.claim(owner: owner)
		let resumeMetadata = await PlayerViewModel.serverResumeMetadata(
			aid: info.aid,
			cid: page.cid,
			duration: TimeInterval(page.duration),
			ownerLease: lease
		)
		guard ownsPartSwitch(request, lease: lease) else {
			PlayerLog.log("[VideoDetailVM] part switch to cid=\(page.cid) withdrawn before loadVOD")
			return
		}
		guard case .load(let rawResumeAt) = resumeMetadata.lookup.loadDecision() else {
			PlayerLog.log("[VideoDetailVM] part switch aborted — resume lookup cancelled cid=\(page.cid)")
			return
		}
		let resumeAt: TimeInterval? = if let lastPlayCid = resumeMetadata.lastPlayCid,
										 lastPlayCid > 0,
										 lastPlayCid != page.cid {
			nil
		} else {
			rawResumeAt
		}
		PlayerViewModel.shared.setAmbientCoverURL(info.pic, ownerLease: lease)
		await PlayerViewModel.shared.loadVOD(
			aid: info.aid, cid: page.cid, bvid: info.bvid,
			resumeAt: resumeAt,
			portraitHint: page.dimension?.isPortrait ?? info.dimension?.isPortrait,
			aspectRatioHint: page.dimension?.effectiveAspectRatio
				?? info.dimension?.effectiveAspectRatio
				?? self.initialAspectRatioHint,
			owner: lease.owner,
			ownerLease: lease,
			startupTraceToken: nil,
			requestAdmission: { [weak self] in
				guard let self else { return false }
				return self.ownsPartSwitch(request, lease: lease)
			}
		)
		refreshOnlineCount()
		guard ownsPartSwitch(request, lease: lease) else { return }
		installNextPartHandler()
		PlayerViewModel.shared.setNowPlaying(
			title: info.title,
			artist: page.part.isEmpty ? info.owner.name : "P\(page.page) \(page.part)",
			cover: info.pic
		)
		retainCompletedPart(cid: page.cid)
		cacheIncrementalScreenData()
		cacheCompletedScreenData()
	}

	// MARK: - Interactive Video (Stein) Branching

	func installInteractiveBranchHandler() {
		guard let info = videoInfo, let lease = playerLease else { return }
		InteractiveVideoController.shared.registerBranchSwitchHandler(
			aid: info.aid,
			ownerLease: lease
		) { [weak self] edgeId, cid in
			guard let self else { return }
			await self.switchInteractiveBranch(edgeId: edgeId, cid: cid)
		}
	}

	func switchInteractiveBranch(edgeId: Int, cid: Int) async {
		guard let lease = playerLease,
			  PlayerViewModel.shared.isCurrentOwner(lease),
			  let info = videoInfo,
			  loadedID != nil,
			  cid > 0 else { return }
		let player = PlayerViewModel.shared
		let previousBranchTransition = player.isInteractiveBranchTransitionInFlight
		player.isInteractiveBranchTransitionInFlight = true
		defer { player.isInteractiveBranchTransitionInFlight = previousBranchTransition }

		if edgeId > 0, InteractiveVideoController.shared.currentEdge?.edgeId != edgeId {
			InteractiveVideoController.shared.noteBranchPlaybackTarget(edgeId: edgeId, cid: cid)
		}
		retireRetainedPlayback(reason: "interactive-branch-switch")
		let request = partSwitchRequest(loadRequest: loadAdmission.currentRequest)
		defer { settlePartSwitch(request) }
		currentCid = cid
		onlineCount = nil
		let tagRequest = prepareTags(aid: info.aid, cid: cid, retainsDisplay: true) { [weak self] in
			self?.ownsPartSwitch(request, lease: lease) == true
		}
		Task { await self.loadTags(tagRequest) }
		player.setAmbientCoverURL(info.pic, ownerLease: lease)

		let edgeDimension = InteractiveVideoController.shared.currentEdge?.edges?.dimension
		let resolvedPortraitHint = edgeDimension?.isPortrait ?? info.dimension?.isPortrait
		let resolvedAspectRatioHint = edgeDimension?.effectiveAspectRatio
			?? info.dimension?.effectiveAspectRatio
			?? self.initialAspectRatioHint

		PlayerLog.log("[Stein] switching branch aid=\(info.aid) edgeId=\(edgeId) cid=\(cid)")
		await player.loadVOD(
			aid: info.aid,
			cid: cid,
			bvid: info.bvid,
			resumeAt: nil,
			portraitHint: resolvedPortraitHint,
			aspectRatioHint: resolvedAspectRatioHint,
			owner: lease.owner,
			ownerLease: lease,
			startupTraceToken: nil,
			requestAdmission: { [weak self] in
				guard let self else { return false }
				return self.ownsPartSwitch(request, lease: lease)
			},
			preserveInteractiveFreezeFrame: true
		)
		refreshOnlineCount()
		guard ownsPartSwitch(request, lease: lease) else { return }
		installInteractiveBranchHandler()
		player.setNowPlaying(
			title: info.title,
			artist: info.owner.name,
			cover: info.pic
		)
		if let activeMini = player.miniPlayer.activeSession, activeMini.ownerLease == lease {
			player.miniPlayer.updateActiveSession(
				matching: lease,
				title: info.title,
				coverURL: info.pic,
				originRoute: activeMini.originRoute,
				originScreenRoute: activeMini.originScreenRoute,
				isPortrait: resolvedPortraitHint.map { DeviceCapability.usesCompactPortraitVideoFraming && $0 }
					?? player.isPortraitContent
			)
		}
	}

	func releasePlayback() {
		deferredPlayback = nil
		if let lease = playerLease, PlayerViewModel.shared.isCurrentOwner(lease),
		   PlayerViewModel.shared.error != nil || PlayerViewModel.shared.unavailability != nil {
			invalidateRetainedScreenData()
		}
		cacheCompletedScreenData()
		guard VideoRouteLifecycle.releasePlayback(lease: playerLease) else { return }
		retireRetainedPlayback(reason: "screen-disappear")
		playerLease = nil
		if let token = startupTraceToken {
			StartupTrace.abort("screen-disappear", token: token)
		}
		startupTraceToken = nil
	}

	func clearPlayerLeaseAfterLocalFilterExit() {
		playerLease = nil
	}

	func revokeLoadForRouteDeparture() {
		deferredPlayback = nil
		retireRetainedPlayback(reason: "route-departed")
		if isLoading {
			let previousSource = commentMetadataSource
			let previousReceipt = commentListReceipt
			loadAdmission.revoke()
			commentUpload.retire()
			retireCommentRequests()
			isLoading = false
			// Keep the comment source alive for the already-loaded video so returning from a
			// pushed route (or tapping "Load comments" / pull-to-refresh) never hits a dead nil source.
			if let previousSource,
			   previousSource.videoID == loadedID,
			   previousSource.aid == videoInfo?.aid {
				let refreshed = CommentSource(
					videoID: previousSource.videoID,
					aid: previousSource.aid,
					generation: commentSourceGeneration
				)
				commentMetadataSource = refreshed
				commentRevocationWitness = nil
				if let previousReceipt, previousReceipt.source == previousSource {
					commentListReceipt = CommentListReceipt(
						source: refreshed,
						sort: previousReceipt.sort,
						lineage: previousReceipt.lineage
					)
				}
			} else {
				commentRevocationWitness = previousSource.map {
					CommentRevocationWitness(source: $0, generation: loadAdmission.currentRequest)
				}
			}
			if let token = startupTraceToken {
				StartupTrace.abort("route-departed", token: token)
			}
			startupTraceToken = nil
			PlayerLog.log("[VideoDetailVM] in-flight load revoked — route departed")
		}
		if partSwitchInFlight != nil {
			partAdmission.revoke()
			partSwitchInFlight = nil
			PlayerLog.log("[VideoDetailVM] in-flight part switch revoked — route departed")
		}
	}

	private struct PartSwitchRequest: Equatable {
		let loadRequest: UInt64
		let partRequest: UInt64
	}

	private func partSwitchRequest(loadRequest: UInt64) -> PartSwitchRequest {
		let request = PartSwitchRequest(
			loadRequest: loadRequest,
			partRequest: partAdmission.begin()
		)
		partSwitchInFlight = request
		return request
	}

	private func settlePartSwitch(_ request: PartSwitchRequest) {
		if partSwitchInFlight == request { partSwitchInFlight = nil }
	}

	private func ownsPartSwitch(_ request: PartSwitchRequest, lease: PlayerOwnerLease) -> Bool {
		partAdmission.admits(request.partRequest)
			&& ownsCurrentLoad(request.loadRequest, lease: lease)
	}

	private func canPlayAdjacentPart(offset: Int) -> Bool {
		guard let pages = videoInfo?.pages, pages.count > 1,
			  let cid = currentCid,
			  let index = pages.firstIndex(where: { $0.cid == cid }),
			  pages.indices.contains(index + offset) else {
			return false
		}
		return true
	}

	func playAdjacentPart(offset: Int) async {
		guard let pages = videoInfo?.pages, pages.count > 1,
			  let cid = currentCid,
			  let index = pages.firstIndex(where: { $0.cid == cid }),
			  pages.indices.contains(index + offset)
		else { return }
		let target = pages[index + offset]
		showToast(String(localized: "Playing P\(target.page)…"), style: .progress)
		await switchPage(target)
	}

	func playNextPart() async {
		await playAdjacentPart(offset: 1)
	}

	func ownsCurrentLoad(_ request: UInt64, lease: PlayerOwnerLease) -> Bool {
		loadAdmission.admits(request) && PlayerViewModel.shared.isCurrentOwner(lease)
			&& loadAccountSession == AuthManager.shared.sessionGeneration
	}

	private func retainedDataForActivation(id: VideoID) -> CompletedScreenDataReceipt? {
		guard partSwitchInFlight == nil else { return nil }
		return eligibleRetainedScreenData(for: id)
	}

	private func isLiveReactivation(
		id: VideoID,
		owner: String,
		retainedLease: PlayerOwnerLease?
	) -> Bool {
		guard metadataAccountSession == AuthManager.shared.sessionGeneration else { return false }
		let player = PlayerViewModel.shared
		return VideoDetailReactivationPolicy.isAlreadyLive(
			.init(
				requestedID: id,
				loadedID: loadedID,
				hasLoadedMetadata: videoInfo != nil,
				screenAid: videoInfo?.aid,
				screenCid: currentCid,
				screenReportedFailure: error != nil || unavailability != nil,
				requestedOwner: owner,
				retainedLeaseOwner: retainedLease?.owner,
				retainedLeaseIsCurrentOwner: retainedLease
					.map { player.isCurrentOwner($0) } ?? false,
				targetMode: .vod,
				targetSource: .ugc,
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

	func refreshOnlineCount(
		request: UInt64? = nil,
		lease: PlayerOwnerLease? = nil
	) {
		guard let info = videoInfo, let cid = currentCid else { return }
		let accountSession = AuthManager.shared.sessionGeneration
		Task { [weak self] in
			let result = try? await VideoAPI.getOnlineTotal(aid: info.aid, cid: cid)
			guard let self,
				  accountSession == AuthManager.shared.sessionGeneration,
				  self.videoInfo?.aid == info.aid,
				  self.currentCid == cid,
				  request.map({ self.loadAdmission.admits($0) }) ?? true,
				  lease.map(PlayerViewModel.shared.isCurrentOwner) ?? true
			else { return }
			self.onlineCount = result?.total
		}
	}

	private static func fetchOptionalRelation(mid: Int?) async -> RelationResult? {
		guard let mid else { return nil }
		return try? await UserAPI.getRelation(mid: mid)
	}

	func loadInteractionState(
		aid: Int,
		ownerMid: Int? = nil,
		request: UInt64? = nil,
		lease: PlayerOwnerLease? = nil,
		accountSession: UUID
	) async {
		guard !Task.isCancelled, accountSession == AuthManager.shared.sessionGeneration else { return }
		let previousFollow = isFollowingUp
		let previousLike = isLiked
		let previousCoinCount = coinCount
		let previousFavorite = isFavorited
		let previousWatchLater = isInWatchLater
		let resolvedOwnerMid = ownerMid ?? videoInfo?.owner.mid
		let targetFollowMid: Int? = if let mid = resolvedOwnerMid,
									   String(mid) != AuthManager.shared.dedeUserID {
			mid
		} else {
			nil
		}

		async let relation = Self.fetchOptionalRelation(mid: targetFollowMid)
		async let liked = try? VideoAPI.hasLiked(aid: aid)
		async let coined = try? VideoAPI.hasCoined(aid: aid)
		async let favoured = try? VideoAPI.hasFavoured(aid: aid)
		async let folder = try? VideoAPI.getDefaultFolder()
		async let watchLater = try? UserAPI.getWatchLater(ps: 100)

		let relationValue = await relation
		guard !Task.isCancelled, accountSession == AuthManager.shared.sessionGeneration, videoInfo?.aid == aid,
			  request.map({ loadAdmission.admits($0) }) ?? true,
			  lease.map(PlayerViewModel.shared.isCurrentOwner) ?? true
		else { return }
		if targetFollowMid != nil {
			let nextFollowing = relationValue?.isFollowing
			if let nextFollowing, isFollowingUp == previousFollow, isFollowingUp != nextFollowing {
				isFollowingUp = nextFollowing
			}
			seededInteractionAid = aid
			cacheIncrementalScreenData()
			cacheCompletedScreenData()
		}

		let likedValue = await liked
		let coinValue = await coined
		let favoriteValue = await favoured
		let folderValue = await folder
		let watchLaterValue = await watchLater
		guard !Task.isCancelled, accountSession == AuthManager.shared.sessionGeneration, videoInfo?.aid == aid,
			  request.map({ loadAdmission.admits($0) }) ?? true,
			  lease.map(PlayerViewModel.shared.isCurrentOwner) ?? true
		else { return }

		// A slow initial fetch can finish after the user has already changed these controls.
		if let likedValue, isLiked == previousLike { isLiked = likedValue == 1 }
		if let coinValue, coinCount == previousCoinCount { coinCount = min(maxCoins, max(0, coinValue)) }
		if let favoriteValue, isFavorited == previousFavorite { isFavorited = favoriteValue }
		if let folderValue, defaultFolderId != folderValue { defaultFolderId = folderValue }
		if let list = watchLaterValue?.list, isInWatchLater == previousWatchLater {
			isInWatchLater = list.contains { $0.aid == aid }
		}
		if let request {
			interactionStateReceipt = InteractionStateReceipt(
				dataRequest: request, aid: aid, accountSession: accountSession
			)
			cacheIncrementalScreenData()
			cacheCompletedScreenData()
		}
	}

	func toggleFollowUp() async {
		guard let info = videoInfo, let following = isFollowingUp else { return }
		let mid = info.owner.mid
		let current = actionStillCurrent(aid: info.aid)
		do {
			if following {
				try await UserAPI.unfollow(mid: mid)
			} else {
				try await UserAPI.follow(mid: mid)
			}
			guard current(), videoInfo?.owner.mid == mid else { return }
			isFollowingUp = !following
		} catch {
			guard current(), !error.isCancellation else { return }
			PlayerLog.log("[VideoDetailVM] follow toggle failed: \(error)")
			if case let .apiError(code, message) = error {
				showToast(String(localized: "Follow failed (\(code)): \(message)"), style: .error)
			} else {
				showToast(String(localized: "Follow failed"), style: .error)
			}
		}
	}

	func toggleLike() async {
		guard let aid = videoInfo?.aid else { return }
		let current = actionStillCurrent(aid: aid)
		let requestedLike = !isLiked
		do {
			_ = try await VideoAPI.like(aid: aid, like: requestedLike)
			guard current(), isLiked != requestedLike else { return }
			isLiked = requestedLike
			if requestedLike { isDisliked = false }
			videoInfo?.stat.adjust(\.like, by: requestedLike ? 1 : -1)
		} catch {
			PlayerLog.log("[VideoDetailVM] like failed: \(error)")
			guard current(), !error.isCancellation else { return }
			if case let .apiError(code, message) = error {
				showToast(String(localized: "Like failed (\(code)): \(message)"), style: .error)
			} else {
				showToast(String(localized: "Like failed"), style: .error)
			}
		}
	}

	func toggleDislike() async {
		guard let info = videoInfo else { return }
		let aid = info.aid
		let bvid = info.bvid
		let current = actionStillCurrent(aid: aid)
		let requestedDislike = !isDisliked
		let hadLike = isLiked
		do {
			if requestedDislike && hadLike {
				_ = try? await VideoAPI.like(aid: aid, like: false)
			}
			_ = try await VideoAPI.dislikeArchive(aid: aid, bvid: bvid, dislike: requestedDislike)
			guard current(), isDisliked != requestedDislike else { return }
			isDisliked = requestedDislike
			if requestedDislike && isLiked {
				isLiked = false
				videoInfo?.stat.adjust(\.like, by: -1)
			}
		} catch {
			PlayerLog.log("[VideoDetailVM] dislike failed: \(error)")
			guard current(), !error.isCancellation else { return }
			if case let .apiError(code, message) = error {
				showToast(String(localized: "Dislike failed (\(code)): \(message)"), style: .error)
			} else {
				showToast(String(localized: "Dislike failed"), style: .error)
			}
		}
	}

	func addCoin(multiply: Int = 1) async {
		guard let aid = videoInfo?.aid else { return }
		let current = actionStillCurrent(aid: aid)
		guard (1...maxCoins).contains(multiply), coinCount >= 0, coinCount <= maxCoins - multiply else {
			showToast(maxCoins == 1 ? String(localized: "Reposts accept 1 coin max") : String(localized: "Already gave the maximum coins"), style: .warning)
			return
		}
		do {
			_ = try await VideoAPI.addCoin(aid: aid, multiply: multiply)
			guard current() else { return }
			coinCount = min(maxCoins - multiply, max(0, coinCount)) + multiply
			videoInfo?.stat.adjust(\.coin, by: multiply)
			showToast(multiply == 2 ? String(localized: "2 coins added") : String(localized: "Coin added"), style: .success)
		} catch {
			guard current(), !error.isCancellation else { return }
			PlayerLog.log("[VideoDetailVM] coin failed: \(error)")
			if case let .apiError(code, message) = error {
				showToast(String(localized: "Coin failed (\(code)): \(message)"), style: .error)
			} else {
				showToast(String(localized: "Coin failed"), style: .error)
			}
		}
	}

	static var lastLoadedFavAid: Int?

	var favFolders: [FavFolderListResult.FavFolder] = []

	func actionStillCurrent(aid: Int) -> @MainActor () -> Bool {
		let session = AuthManager.shared.sessionGeneration
		let account = AccountManager.shared.identityRevision
		let request = loadAdmission.currentRequest
		return { [weak self] in
			!Task.isCancelled && self?.loadAdmission.admits(request) == true && self?.videoInfo?.aid == aid &&
				session == AuthManager.shared.sessionGeneration && account == AccountManager.shared.identityRevision
		}
	}

	func loadFavFolders() async {
		guard let aid = videoInfo?.aid else { return }
		let current = actionStillCurrent(aid: aid)
		Self.lastLoadedFavAid = aid
		do {
			let folders = try await VideoAPI.getFavFolders(aid: aid)
			guard current() else { return }
			favFolders = folders
		} catch {
			guard current() else { return }
			favFolders = []
			PlayerLog.log("[VideoDetailVM] load fav folders failed: \(error)")
		}
	}

	func applyFavorite(selectedIds: Set<Int>) async {
		guard let aid = videoInfo?.aid else { return }
		let stillCurrent = actionStillCurrent(aid: aid)
		let current = Set(favFolders.filter(\.containsVideo).map(\.id))
		let add = selectedIds.subtracting(current)
		let del = current.subtracting(selectedIds)
		guard !add.isEmpty || !del.isEmpty else { return }

		do {
			_ = try await VideoAPI.dealFavorite(aid: aid, addIds: Array(add), delIds: Array(del))
			guard stillCurrent() else { return }
			let wasFavorited = isFavorited
			isFavorited = !selectedIds.isEmpty
			if !wasFavorited, isFavorited {
				videoInfo?.stat.adjust(\.favorite, by: 1)
			} else if wasFavorited, !isFavorited {
				videoInfo?.stat.adjust(\.favorite, by: -1)
			}
		} catch {
			PlayerLog.log("[VideoDetailVM] favorite deal failed: \(error)")
		}
	}

	@discardableResult
	func quickFavoriteToDefaultFolder(_ folder: DefaultFavoriteFolder) async -> Bool {
		guard let aid = videoInfo?.aid else { return false }
		let stillCurrent = actionStillCurrent(aid: aid)
		do {
			_ = try await VideoAPI.dealFavorite(aid: aid, addIds: [folder.id], delIds: [])
			guard stillCurrent() else { return false }
			let wasFavorited = isFavorited
			isFavorited = true
			if !wasFavorited {
				videoInfo?.stat.adjust(\.favorite, by: 1)
			}
			showToast(String(format: String(localized: "Saved to “%@”"), folder.title), style: .success)
			return true
		} catch {
			PlayerLog.log("[VideoDetailVM] quick favorite to default folder \(folder.id) failed: \(error)")
			return false
		}
	}

	func shareVideo() async {
		guard let aid = videoInfo?.aid else { return }
		let current = actionStillCurrent(aid: aid)
		do {
			_ = try await VideoAPI.share(aid: aid)
			guard current() else { return }
			videoInfo?.stat.adjust(\.share, by: 1)
			hasShared = true
		} catch {
			PlayerLog.log("[VideoDetailVM] share failed: \(error)")
			guard current() else { return }
			hasShared = true
		}
	}

	func toggleWatchLater() async {
		guard let aid = videoInfo?.aid else { return }
		let current = actionStillCurrent(aid: aid)
		do {
			if isInWatchLater {
				_ = try await UserAPI.removeFromWatchLater(aid: aid)
				guard current() else { return }
				isInWatchLater = false
				showToast(String(localized: "Removed from Watch Later"), style: .success)
			} else {
				_ = try await UserAPI.addToWatchLater(aid: aid)
				guard current() else { return }
				isInWatchLater = true
				showToast(String(localized: "Added to Watch Later"), style: .success)
			}
		} catch {
			guard current(), !error.isCancellation else { return }
			PlayerLog.log("[VideoDetailVM] watch later toggle failed: \(error)")
			showToast(
				String(format: String(localized: "Watch Later failed: %@"), error.localizedDescription),
				style: .error
			)
		}
	}
}

extension VideoInfo.VideoStat {
	mutating func adjust(_ field: WritableKeyPath<Self, Int>, by delta: Int) {
		let (value, overflow) = max(0, self[keyPath: field]).addingReportingOverflow(delta)
		self[keyPath: field] = overflow ? Int.max : max(0, value)
	}
}

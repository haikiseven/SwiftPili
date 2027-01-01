import Kingfisher
import SwiftUI
import UIKit

enum UGCSeasonInlineSelectionAction {
	case switchPart(VideoInfo.VideoPage)
	case resumeOrReplayCurrent
	case switchVideoInline(target: VideoRouteTarget, preferredCid: Int?)
}

enum UGCSeasonInlineSelectionPolicy {
	static func resolveSelection(
		episode: VideoInfo.UGCSeason.Episode,
		currentVideoInfo: VideoInfo?,
		currentCid: Int?,
		fallbackOwnerName: String,
		season: VideoInfo.UGCSeason? = nil
	) -> UGCSeasonInlineSelectionAction {
		if let info = currentVideoInfo, episode.aid == info.aid {
			if episode.cid != currentCid,
			   let page = info.pages?.first(where: { $0.cid == episode.cid }) {
				return .switchPart(page)
			}
			return .resumeOrReplayCurrent
		}
		let nextTarget = VideoDetailRouteTargetFactory.ugcSeasonTarget(
			for: episode,
			fallbackOwnerName: fallbackOwnerName
		).withoutZoom
		let resolvedPreferredCid: Int? = if let season {
			resolvedPreferredCidForSeasonEpisode(episode, in: season)
		} else {
			episode.cid > 0 ? episode.cid : nil
		}
		return .switchVideoInline(
			target: nextTarget,
			preferredCid: resolvedPreferredCid
		)
	}

	static func resolvedPreferredCidForSeasonEpisode(
		_ episode: VideoInfo.UGCSeason.Episode,
		in season: VideoInfo.UGCSeason
	) -> Int? {
		guard episode.cid > 0 else { return nil }
		let distinctCidsForAid = Set(
			season.allEpisodes
				.filter { $0.aid == episode.aid && $0.cid > 0 }
				.map(\.cid)
		)
		if distinctCidsForAid.count > 1 || (episode.page?.page ?? 1) > 1 {
			return episode.cid
		}
		return nil
	}

	static func syncedSeasonQueue(
		existingQueue: PlaybackQueueContext?,
		seasonID: Int,
		aid: Int,
		cid: Int
	) -> PlaybackQueueContext? {
		guard let existingQueue,
			  case .ugcSeason(let existingSeasonId) = existingQueue.kind,
			  existingSeasonId == seasonID,
			  cid > 0 else {
			return nil
		}
		let synced = existingQueue.selecting(aid: aid, cid: cid)
		return synced != existingQueue ? synced : nil
	}
}

@MainActor
extension VideoDetailView {
	func claimPlayerLeaseIfNeeded() -> PlayerOwnerLease? {
		guard !Task.isCancelled, isActiveVideoRoute else { return nil }
		return lifecycle.claimPlayback()
	}

	var hasOwnedVideoDetailQueue: Bool {
		guard let queue = player.playbackQueue else { return false }
		switch queue.kind {
		case .playlist, .ugcSeason, .videoParts:
			return true
		case .bangumiSeason, .offline:
			return false
		}
	}


	func applyActiveInlineTarget(_ nextTarget: VideoRouteTarget, animated: Bool = false) {
		let normalized = nextTarget.withoutZoom
		if animated {
			withAnimation(motion.feedbackAnimation(normal: .easeInOut(duration: 0.22))) {
				lifecycle.activePlaylistTarget = normalized
			}
		} else {
			var tx = Transaction()
			tx.disablesAnimations = true
			withTransaction(tx) {
				lifecycle.activePlaylistTarget = normalized
			}
		}
		coordinator.updateInlineVideoTarget(
			normalized,
			forBaseVideoID: routeVideoID,
			at: routePosition
		)
	}


	func activateIfNeeded(settlesNavigationAdmission: Bool) async {
		await lifecycle.activate(
			base: target,
			coordinator: coordinator,
			position: routePosition,
			settlesNavigationAdmission: settlesNavigationAdmission,
			applyTarget: { applyActiveInlineTarget($0) },
			initializeFeed: { ensureImmersiveFeedSessionInitialized(preferredCid: $0) }
		) {
			syncImmersiveViewportReducerMetrics()
			prewarmAdjacentImmersiveCovers()
			installPlaylistSelectionHandlerIfNeeded()
			syncInlinePortraitImmersiveBinding()
			syncPortraitFullscreenContext()
			syncImmersiveEpisodeNavigationCallbacks()
			applyModeDPortraitFullscreenIfNeeded()
			if showsInRoutePortraitImmersive {
				triggerImmersiveRefillIfNeeded(forceSmallPool: true)
			}
			await handlePendingCommentNavigationIfNeeded()
		}
	}
}

extension VideoRouteLifecycle {
	static func releasePlayback(lease: PlayerOwnerLease?) -> Bool {
		guard let lease else { return true }
		switch PlayerViewModel.shared.endOwnerPlayback(lease: lease) {
		case .leaseRetained:
			return false
		case .ownershipEnded:
			InteractiveVideoController.shared.clearBranchSwitchHandler(matching: lease)
			return true
		}
	}

	fileprivate func prepareForInlineSwitch() {
		downloadRequestSerial &+= 1
		partsPage.dismissVideoActions()
		batchDownload = nil
		commentLinkLifetime.invalidate()
		commentPresentation.cancelPendingAction()
		commentTargetRpid = nil
		composer.collapse()
		replyPresentation.cancelPendingAction()
		replyPresentation.isPresented = false
		showThread = nil
		composer.replyCommentSource = nil
		replyPresentation.anchors.sourceProvider = nil
	}

	fileprivate func livePlayerRouteTarget(
		forAid aid: Int,
		cid: Int?
	) -> (target: VideoRouteTarget, preferredCid: Int?) {
		let player = PlayerViewModel.shared
		if let queueItem = player.playbackQueue?.matchingItem(aid: aid, cid: cid, source: .ugc)
			?? player.playbackQueue?.items.first(where: { $0.aid == aid && $0.source == .ugc }) {
			let target = inlinePlaylistTarget(for: queueItem)
			let resolvedCid = (cid ?? 0) > 0 ? cid : queueItem.preferredCid(in: player.playbackQueue)
			return (target, resolvedCid)
		}
		let liveVideoID: VideoID = if let bvid = player.currentBvid, !bvid.isEmpty {
			.bvid(bvid)
		} else {
			.aid(aid)
		}
		let target = VideoRouteTarget(
			videoID: liveVideoID,
			preview: PortraitPagingPreview(
				title: player.nowPlayingMeta?.title ?? "",
				coverURL: player.nowPlayingMeta?.cover ?? player.ambientCoverURL ?? "",
				ownerName: player.nowPlayingMeta?.artist ?? "",
				durationSeconds: max(0, Int(exactly: player.duration.rounded()) ?? 0),
				isPortraitHint: player.isPortraitContent,
				aspectRatioHint: player.videoAspectRatio
			),
			zoomSourceID: nil
		)
		return (target, (cid ?? 0) > 0 ? cid : nil)
	}

	fileprivate func inlinePlaylistTarget(for item: PlaybackQueueItem) -> VideoRouteTarget {
		let base = item.playlistRouteTarget
		let resolvedPortrait = base.preview.isPortraitHint ?? item.isPortraitHint
		let resolvedAspect = base.preview.aspectRatioHint ?? item.aspectRatioHint
		guard resolvedPortrait != base.preview.isPortraitHint
			|| resolvedAspect != base.preview.aspectRatioHint else {
			return base
		}
		return VideoRouteTarget(
			videoID: base.videoID,
			preview: PortraitPagingPreview(
				title: base.preview.title,
				coverSource: base.preview.coverSource,
				ownerName: base.preview.ownerName,
				durationSeconds: base.preview.durationSeconds,
				isPortraitHint: resolvedPortrait,
				aspectRatioHint: resolvedAspect
			),
			zoomSourceID: nil
		)
	}

	fileprivate func activate(
		base: VideoRouteTarget,
		coordinator: AppCoordinator,
		position: PlayerRoutePosition?,
		settlesNavigationAdmission: Bool,
		applyTarget: (VideoRouteTarget) -> Void,
		initializeFeed: (Int?) -> Void,
		didActivate: () async -> Void
	) async {
		func isActive() -> Bool {
			hostActive && coordinator.isActivePlayerRoute(.video(base.videoID), position: position)
		}
		defer {
			if settlesNavigationAdmission {
				if isActive() {
					coordinator.settleVideoNavigation(base.videoID)
				} else {
					coordinator.cancelVideoNavigation(base.videoID)
				}
			}
		}
		var target: VideoRouteTarget { activePlaylistTarget ?? base }
		guard !Task.isCancelled else { return }
		guard isActive() else {
			PlayerLog.log("[Navigation] historical VOD route activation ignored")
			return
		}
		if PerformanceFixture.populate(viewModel, id: target.videoID) { return }
		let lease = claimPlayback()
		let player = PlayerViewModel.shared
		let offlineStart = coordinator.offlineHandoff.takeStart(for: .video(base.videoID), position: position)
		var livePreferredCid: Int?
		if let offlineStart {
			livePreferredCid = offlineStart.cid
		} else if player.isCurrentOwner(lease),
		   player.mode == .vod,
		   player.currentSource == .ugc,
		   let liveAid = player.currentAid,
		   liveAid > 0,
		   player.currentURL != nil,
		   !player.currentPlaybackTerminalState.isTerminal,
		   player.error == nil,
		   player.unavailability == nil,
		   !player.terminalOpenFailure {
			let liveCid = player.currentCid
			if viewModel.videoInfo?.aid != liveAid {
				let resolved = livePlayerRouteTarget(forAid: liveAid, cid: liveCid)
				if resolved.target.videoID != target.videoID {
					applyTarget(resolved.target)
				}
				livePreferredCid = resolved.preferredCid
			} else if let liveCid, liveCid > 0 {
				livePreferredCid = liveCid
			}
		} else if let activeQueue = player.activePlaylistQueue,
				  let activeItem = activeQueue.currentItem,
				  player.currentAid == activeItem.aid,
				  activeItem.originScreenRoute != .video(target.videoID) {
			applyTarget(inlinePlaylistTarget(for: activeItem))
		}
		let requestedID = target.videoID
		let preferredCid: Int? = livePreferredCid ?? {
			guard let queue = player.playbackQueue,
				  let activeItem = queue.currentItem,
				  activeItem.originScreenRoute == .video(requestedID) else { return nil }
			return activeItem.preferredCid(in: queue)
		}()
		initializeFeed(preferredCid)
		_ = await viewModel.load(
			id: requestedID,
			preferredCid: preferredCid,
			offlineStart: offlineStart,
			owner: screenOwner,
			lease: lease,
			initialAspectRatioHint: target.preview.aspectRatioHint
		)
		guard !Task.isCancelled, isActive(), target.videoID == requestedID,
			  viewModel.playerLease == lease, player.isCurrentOwner(lease) else { return }
		PlaylistQueueLauncher.shared.adoptLoadedFirstVideoIfArmed(
			videoInfo: viewModel.videoInfo,
			currentCid: viewModel.currentCid,
			lease: lease,
			player: player
		)
		immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
		immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
		await didActivate()
	}
}

@MainActor
extension VideoDetailView {

	func installPlaylistSelectionHandlerIfNeeded() {
		guard isActiveVideoRoute,
			  let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease),
			  hasOwnedVideoDetailQueue else {
			return
		}
		player.liveQueueItemSelectionHandler = { item in
			guard isActiveVideoRoute,
				  viewModel.playerLease == lease,
				  player.isCurrentOwner(lease),
				  hasOwnedVideoDetailQueue,
				  !player.isMiniPlayerActive else {
				return false
			}
			switchToPlaylistItemInline(item, lease: lease)
			return true
		}
	}

	func clearPlaylistSelectionHandlerIfOwned() {
		guard let lease = viewModel.playerLease, player.isCurrentOwner(lease) else { return }
		player.liveQueueItemSelectionHandler = nil
	}


	private func canApplyPlaybackUpdate(_ id: VideoID, lease: PlayerOwnerLease) -> Bool {
		!Task.isCancelled && isActiveVideoRoute && videoID == id
			&& viewModel.playerLease == lease && player.isCurrentOwner(lease)
	}

	func switchToPlaylistItemInline(_ item: PlaybackQueueItem, lease: PlayerOwnerLease) {
		guard canApplyPlaybackUpdate(videoID, lease: lease) else { return }
		if let info = viewModel.videoInfo, info.aid == item.aid {
			if item.cid == viewModel.currentCid {
				if player.playbackTerminalState == .ended {
					player.restartForLoop()
				} else if !player.isPlaying {
					player.play()
				}
				return
			}
			if let targetPage = info.pages?.first(where: { $0.cid == item.cid }) {
				let requestedID = videoID
				Task { @MainActor in
					guard canApplyPlaybackUpdate(requestedID, lease: lease) else { return }
					viewModel.showToast(String(localized: "Playing P\(targetPage.page)…"), style: .progress)
					await viewModel.switchPage(targetPage)
					guard canApplyPlaybackUpdate(requestedID, lease: lease),
						  viewModel.currentCid == targetPage.cid else { return }
					installPlaylistSelectionHandlerIfNeeded()
					syncPortraitFullscreenContext()
					syncImmersiveEpisodeNavigationCallbacks()
				}
				return
			}
		}

		lifecycle.prepareForInlineSwitch()

		let nextTarget = lifecycle.inlinePlaylistTarget(for: item)
		let preferredCid = item.preferredCid(in: player.playbackQueue)
		lifecycle.userCollapsedImmersiveVideoID = nil
		applyActiveInlineTarget(nextTarget)
		resetCompactInlineScrollToTopForNewVideo()
		lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
		syncImmersiveViewportReducerMetrics()
		syncPortraitFullscreenContext()
		Task { @MainActor in
			guard canApplyPlaybackUpdate(nextTarget.videoID, lease: lease) else { return }
			_ = await viewModel.load(
				id: nextTarget.videoID,
				preferredCid: preferredCid,
				owner: screenOwner,
				lease: lease,
				initialAspectRatioHint: nextTarget.preview.aspectRatioHint,
				autoPlay: true
			)
			guard canApplyPlaybackUpdate(nextTarget.videoID, lease: lease) else { return }
			installPlaylistSelectionHandlerIfNeeded()
			syncInlinePortraitImmersiveBinding()
			syncPortraitFullscreenContext()
			syncImmersiveEpisodeNavigationCallbacks()
			lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
			syncImmersiveViewportReducerMetrics()
			prewarmAdjacentImmersiveCovers()
		}
	}

	func switchToSeasonEpisodeInline(
		_ episode: VideoInfo.UGCSeason.Episode,
		season: VideoInfo.UGCSeason,
		fallbackOwnerName: String
	) {
		guard isActiveVideoRoute else { return }
		switch UGCSeasonInlineSelectionPolicy.resolveSelection(
			episode: episode,
			currentVideoInfo: viewModel.videoInfo,
			currentCid: viewModel.currentCid,
			fallbackOwnerName: fallbackOwnerName,
			season: season
		) {
		case .switchPart(let page):
			guard let lease = viewModel.playerLease else { return }
			let requestedID = videoID
			Task { @MainActor in
				guard canApplyPlaybackUpdate(requestedID, lease: lease) else { return }
				viewModel.showToast(String(localized: "Playing P\(page.page)…"), style: .progress)
				await viewModel.switchPage(page)
				guard canApplyPlaybackUpdate(requestedID, lease: lease),
					  viewModel.currentCid == page.cid else { return }
				installPlaylistSelectionHandlerIfNeeded()
				syncPortraitFullscreenContext()
				syncImmersiveEpisodeNavigationCallbacks()
			}
			return
		case .resumeOrReplayCurrent:
			if let lease = viewModel.playerLease, player.isCurrentOwner(lease) {
				if player.playbackTerminalState == .ended {
					player.restartForLoop()
				} else if !player.isPlaying {
					player.play()
				}
			}
			return
		case .switchVideoInline(let nextTarget, let preferredCid):
			guard let lease = claimPlayerLeaseIfNeeded() else { return }

			if player.activePlaylistQueue == nil {
				PlaylistQueueLauncher.shared.cancel()
			}
			lifecycle.prepareForInlineSwitch()

			lifecycle.isRouteTransitionSettled = true
			lifecycle.userCollapsedImmersiveVideoID = nil
			if lifecycle.isPortraitImmersiveStageActive {
				applyActiveInlineTarget(nextTarget)
				resetCompactInlineScrollToTopForNewVideo()
			} else {
				applyActiveInlineTarget(nextTarget, animated: true)
			}

			if let synced = UGCSeasonInlineSelectionPolicy.syncedSeasonQueue(
				existingQueue: player.playbackQueue,
				seasonID: season.id,
				aid: episode.aid,
				cid: episode.cid
			) {
				player.setPlaybackQueue(synced, liveNavigationHandler: player.liveQueueNavigationHandler)
			}
			if player.activePlaylistQueue != nil {
				lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
			} else {
				lifecycle.immersiveFeedSession.reset(
					initialTarget: nextTarget,
					preferredCid: preferredCid,
					activeQueue: nil
				)
			}
			syncImmersiveViewportReducerMetrics()
			syncPortraitFullscreenContext()

			Task { @MainActor in
				guard canApplyPlaybackUpdate(nextTarget.videoID, lease: lease) else { return }
				_ = await viewModel.load(
					id: nextTarget.videoID,
					preferredCid: preferredCid,
					owner: screenOwner,
					lease: lease,
					initialAspectRatioHint: nextTarget.preview.aspectRatioHint,
					autoPlay: true
				)
				guard canApplyPlaybackUpdate(nextTarget.videoID, lease: lease) else { return }
				let resolvedCid = viewModel.currentCid ?? episode.cid
				if let synced = UGCSeasonInlineSelectionPolicy.syncedSeasonQueue(
					existingQueue: player.playbackQueue,
					seasonID: season.id,
					aid: episode.aid,
					cid: resolvedCid
				) {
					player.setPlaybackQueue(
						synced,
						liveNavigationHandler: player.liveQueueNavigationHandler
					)
				}
				installPlaylistSelectionHandlerIfNeeded()
				syncInlinePortraitImmersiveBinding()
				syncPortraitFullscreenContext()
				syncImmersiveEpisodeNavigationCallbacks()
				lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
				lifecycle.immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
				syncImmersiveViewportReducerMetrics()
				prewarmAdjacentImmersiveCovers()
			}
		}
	}

	func syncVideoDetailAfterExternalPlaylistSwitch() {
		syncVideoDetailWithLivePlayerIfNeeded()
	}

	func syncVideoDetailWithLivePlayerIfNeeded() {
		guard isActiveVideoRoute,
			  let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease),
			  player.mode == .vod,
			  player.currentSource == .ugc,
			  let liveAid = player.currentAid,
			  liveAid > 0 else {
			return
		}
		installPlaylistSelectionHandlerIfNeeded()
		lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
		syncImmersiveViewportReducerMetrics()

		let liveCid = player.currentCid
		if let info = viewModel.videoInfo, info.aid == liveAid {
			if let liveCid, liveCid > 0, viewModel.currentCid != liveCid {
				viewModel.adoptExternalPartSwitch(cid: liveCid)
			}
			syncInlinePortraitImmersiveBinding()
			syncPortraitFullscreenContext()
			syncImmersiveEpisodeNavigationCallbacks()
			return
		}

		let resolved = lifecycle.livePlayerRouteTarget(forAid: liveAid, cid: liveCid)
		if viewModel.isLoading, videoID == resolved.target.videoID {
			return
		}

		lifecycle.prepareForInlineSwitch()

		lifecycle.userCollapsedImmersiveVideoID = nil
		applyActiveInlineTarget(resolved.target)
		resetCompactInlineScrollToTopForNewVideo()
		syncPortraitFullscreenContext()
		Task { @MainActor in
			guard canApplyPlaybackUpdate(resolved.target.videoID, lease: lease) else { return }
			_ = await viewModel.load(
				id: resolved.target.videoID,
				preferredCid: resolved.preferredCid,
				owner: screenOwner,
				lease: lease,
				initialAspectRatioHint: resolved.target.preview.aspectRatioHint,
				autoPlay: true
			)
			guard canApplyPlaybackUpdate(resolved.target.videoID, lease: lease) else { return }
			installPlaylistSelectionHandlerIfNeeded()
			syncInlinePortraitImmersiveBinding()
			syncPortraitFullscreenContext()
			syncImmersiveEpisodeNavigationCallbacks()
			lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
			syncImmersiveViewportReducerMetrics()
			prewarmAdjacentImmersiveCovers()
		}
	}

	func handlePendingCommentNavigationIfNeeded() async {
		let model = viewModel
		let requestedID = videoID
		let sourceGeneration = model.commentSourceGeneration
		guard !Task.isCancelled, isActiveVideoRoute,
			  let request = coordinator.pendingCommentNavigation,
			  request.anchor.videoID == requestedID,
			  model.videoInfo != nil else { return }

		while model.commentsAwaitingInitialResponse,
			  coordinator.pendingCommentNavigation == request,
			  viewModel === model, videoID == requestedID,
			  model.commentSourceGeneration == sourceGeneration,
			  isActiveVideoRoute, !Task.isCancelled {
			do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
		}
		guard !Task.isCancelled, isActiveVideoRoute, viewModel === model,
			  videoID == requestedID, model.commentSourceGeneration == sourceGeneration,
			  model.hasCommentSource(for: requestedID),
			  coordinator.consumeCommentNavigation(request, for: requestedID) else { return }

		openComments()
		let session = lifecycle.commentLinkLifetime.capture()
		let anchor = request.anchor
		let rootRpid = anchor.rootRpid ?? anchor.rpid
		let showedLocatingToast = !model.comments.contains(where: { $0.rpid == rootRpid })
		if showedLocatingToast {
			model.showToast(String(localized: "Locating comment…"), style: .progress)
		}
		let locatingID = showedLocatingToast ? model.toast?.id : nil
		let location = await model.locateComment(rpid: rootRpid)
		if let locatingID, model.toast?.id == locatingID { model.toast = nil }
		guard !Task.isCancelled, session.isCurrent(), isActiveVideoRoute, viewModel === model,
			  videoID == requestedID, model.commentSourceGeneration == sourceGeneration,
			  model.hasCommentSource(for: requestedID),
			  model.isCurrentCommentLocation(location) else { return }
		guard case .found(let intent) = location,
			  let root = model.comments.first(where: { $0.rpid == rootRpid }) else {
			model.showToast(String(localized: "Comment is unavailable"), style: .error)
			return
		}
		if anchor.isNestedReply {
			openCommentThread(CommentThreadTarget(
				oid: intent.receipt.source.aid, type: 1, root: root, highlightRpid: anchor.rpid
			))
		} else {
			lifecycle.commentTargetRpid = anchor.rpid
		}
	}

	func resetCompactInlineScrollToTopForNewVideo() {
		lifecycle.suppressCompactScrollWritebackUntil = CACurrentMediaTime() + 0.35
		lifecycle.pageOffsetStore.offsets[0] = 0
		var tx = Transaction()
		tx.disablesAnimations = true
		withTransaction(tx) {
			lifecycle.setInlineScrollOffset(0)
			lifecycle.detailScrollToTopTick &+= 1
		}
	}

	func handleCompactDetailScroll(_ rawOffset: CGFloat) {
		guard isActiveVideoRoute, !isWideLayout, !isKeyboardDocked else { return }
		let offset = rawOffset.isFinite ? rawOffset : 0
		if CACurrentMediaTime() < lifecycle.suppressCompactScrollWritebackUntil {
			if abs(offset) <= 2 {
				lifecycle.suppressCompactScrollWritebackUntil = 0
			} else {
				return
			}
		}
		recordPageOffsets([0: offset])
		guard !lifecycle.isPortraitImmersiveStageActive,
			  !lifecycle.commentPresentation.isPresented,
			  !player.isFullscreenPresentationActive else { return }
		syncInlineScrollOffset(from: offset, tracksScroll: true)
	}

	// `tracksScroll` applies the geometry directly; other changes keep the animated page refresh.
	func syncInlineScrollOffset(from rawOffset: CGFloat, tracksScroll: Bool) {
		let offset = rawOffset.isFinite ? rawOffset : 0
		let compact = compactBaseWidth / (16.0 / 9.0)
		let maxTravel = max(0, expandedInlineVideoHeight - compact)
		let target: CGFloat
		if maxTravel <= 1 {
			target = 0
		} else {
			let clamped = max(-maxTravel, min(0, offset))
			target = (clamped * 2).rounded() / 2
		}
		if abs(lifecycle.inlineScrollOffset - target) >= 0.5 || (target == 0 && lifecycle.inlineScrollOffset != 0) {
			if tracksScroll {
				lifecycle.trackInlineScrollOffset(target)
			} else {
				lifecycle.setInlineScrollOffset(target)
			}
		}
	}

	func syncInlineScrollOffsetAfterAspectChange() {
		guard isActiveVideoRoute,
			  !isWideLayout,
			  !lifecycle.isPortraitImmersiveStageActive,
			  !lifecycle.commentPresentation.isPresented,
			  !player.isFullscreenPresentationActive,
			  CACurrentMediaTime() >= lifecycle.suppressCompactScrollWritebackUntil else { return }
		syncInlineScrollOffset(from: lifecycle.pageOffsetStore.offsets[0] ?? 0, tracksScroll: false)
	}

	func recordPageOffsets(_ offsets: [Int: CGFloat]) {
		lifecycle.pageOffsetStore.offsets.merge(offsets) { _, new in new }
		if lifecycle.commentPresentation.isPresented {
			updatePlayerCondensation()
		}
	}

	func updatePlayerCondensation() {
		guard !isWideLayout,
			  !lifecycle.isPortraitImmersiveStageActive,
			  !player.isFullscreenPresentationActive,
			  player.ownerKey == screenOwner else { return }

		if lifecycle.commentPresentation.isPresented {
			guard !player.inlineCondensed else { return }
			let compact = compactBaseWidth / (16.0 / 9.0)
			guard expandedInlineVideoHeight > compact + 1 else { return }
			withAnimation(motion.animation(normal: .spring(duration: 0.3))) {
				player.inlineCondensed = true
			}
		} else if player.inlineCondensed {
			withAnimation(motion.animation(normal: .spring(duration: 0.3))) {
				player.inlineCondensed = false
			}
		}
	}

	func updateImmersiveViewportSize(_ size: CGSize) {
		guard isActiveVideoRoute, !isWideLayout else { return }
		guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
		if DeviceCapability.supportsOrientationLock, player.isFullscreenPresentationActive { return }
		if player.fullscreenDanmakuComposerPresented || lifecycle.containerMetrics.isKeyboardDocked { return }
		if lifecycle.immersiveViewportSize != size {
			lifecycle.immersiveViewportSize = size
		}
		syncImmersiveViewportReducerMetrics()
	}

	func syncImmersiveViewportReducerMetrics() {
		let stageSize = immersiveStageSize
		guard stageSize.width > 1, stageSize.height > 1 else { return }
		var next = lifecycle.immersiveFeedSession.reducer
		next.updateContainerHeight(stageSize.height)
		next.noteCoverResolution(width: stageSize.width, height: stageSize.height)
		lifecycle.immersiveFeedSession.reducer = next
		if lifecycle.immersiveDragOffsetBox.y != next.offset {
			lifecycle.immersiveDragOffsetBox.y = next.offset
		}
	}

	func ensureImmersiveFeedSessionInitialized(preferredCid: Int? = nil) {
		if !lifecycle.hasInitializedImmersiveSession || lifecycle.immersiveFeedSession.entries.isEmpty {
			lifecycle.hasInitializedImmersiveSession = true
			lifecycle.immersiveFeedSession.reset(
				initialTarget: activeTarget,
				preferredCid: preferredCid ?? viewModel.currentCid,
				activeQueue: player.activePlaylistQueue
			)
			if !viewModel.relatedVideos.isEmpty {
				lifecycle.immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
			}
		} else {
			lifecycle.immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
		}
		syncImmersiveViewportReducerMetrics()
	}

	func syncImmersiveFeedSessionForEntry() {
		ensureImmersiveFeedSessionInitialized(preferredCid: viewModel.currentCid)
		if !viewModel.relatedVideos.isEmpty {
			lifecycle.immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
		}
		syncImmersiveViewportReducerMetrics()
		prewarmAdjacentImmersiveCovers()
	}

	func triggerImmersiveRefillIfNeeded(forceSmallPool: Bool = false) {
		guard !Task.isCancelled, isActiveVideoRoute,
			  !lifecycle.immersiveFeedSession.isBackedByPlaybackQueue,
			  let lease = viewModel.playerLease, player.isCurrentOwner(lease) else { return }
		let shouldRefill = forceSmallPool
			? lifecycle.immersiveFeedSession.entries.count <= 2
			: lifecycle.immersiveFeedSession.shouldRefillRecommendations()
		guard shouldRefill else { return }
		Task { @MainActor [weak lifecycle, coordinator, routePosition, routeVideoID, videoID] in
			await lifecycle?.refillAndPrewarm(
				coordinator: coordinator, position: routePosition, base: routeVideoID,
				requestedID: videoID, lease: lease
			)
		}
	}

	func prewarmAdjacentImmersiveCovers() {
		guard !Task.isCancelled, isActiveVideoRoute else { return }
		lifecycle.prewarmAdjacentImmersiveCovers()
	}
}

extension VideoRouteLifecycle {
	fileprivate func refillAndPrewarm(
		coordinator: AppCoordinator, position: PlayerRoutePosition?, base: VideoID,
		requestedID: VideoID, lease: PlayerOwnerLease
	) async {
		func isCurrent() -> Bool {
			!Task.isCancelled && coordinator.isActivePlayerRoute(.video(base), position: position)
				&& (activePlaylistTarget?.videoID ?? base) == requestedID
				&& viewModel.playerLease == lease && PlayerViewModel.shared.isCurrentOwner(lease)
		}
		guard isCurrent() else { return }
		if !immersiveFeedSession.isBackedByPlaybackQueue {
			await immersiveFeedSession.refillRecommendationsIfNeeded()
			guard isCurrent() else { return }
		}
		prewarmAdjacentImmersiveCovers()
	}

	fileprivate func prewarmAdjacentImmersiveCovers() {
		let reducer = immersiveFeedSession.reducer
		let budget = reducer.coverResolutionBudget
		guard budget.width > 1, budget.height > 1 else { return }
		let entries = [reducer.nextIndex, reducer.previousIndex].compactMap { index in
			index.flatMap { immersiveFeedSession.entry(at: $0) }
		}
		guard !entries.isEmpty else { return }
		prewarmCovers(entries, budget: budget)
	}

	private func prewarmCovers(_ entries: [PortraitImmersiveEntry], budget: CGSize) {
		let scale = AppWindowMetrics.current?.windowScene?.screen.scale ?? 3
		let requestBox = ImagePipelinePolicy.quantizedRequestBox(
			CGSize(width: budget.width.rounded(), height: budget.height.rounded())
		)
		let urls: [URL] = entries.compactMap { entry in
			let prefersPortrait: Bool = if let aspect = entry.target.preview.aspectRatioHint {
				aspect < 0.95
			} else {
				entry.target.preview.isPortraitHint ?? true
			}
			let raw = entry.target.preview.coverSource.url(
				preferring: prefersPortrait ? .mobileVariant : .desktop
			)
			guard !raw.isEmpty else { return nil }
			let resized = raw.biliResized(
				toPixel: CGSize(width: requestBox.width * scale, height: requestBox.height * scale),
				crop: false
			)
			return URL(string: resized)
		}
		guard !urls.isEmpty else { return }
		ImagePrefetcher(
			urls: urls,
			options: [
				.processor(DownsamplingImageProcessor(size: requestBox)),
				.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
				.scaleFactor(scale),
			]
		).start()
	}

}

@MainActor
extension VideoDetailView {
	func syncInlinePortraitImmersiveBinding() {
		guard isActiveVideoRoute,
			  let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease) else {
			return
		}
		let active = showsInRoutePortraitImmersive
		if player.isInlinePortraitImmersiveActive != active {
			player.isInlinePortraitImmersiveActive = active
		}
		player.onRequestInlinePortraitImmersive = { target in
			handleInlinePortraitImmersiveRequest(target)
		}
	}

	func clearInlinePortraitImmersiveBindingIfOwned() {
		guard let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease) else {
			return
		}
		player.isInlinePortraitImmersiveActive = false
		player.onRequestInlinePortraitImmersive = nil
	}

	@discardableResult
	func handleInlinePortraitImmersiveRequest(_ target: Bool) -> Bool {
		guard isActiveVideoRoute,
			  !isWideLayout,
			  DeviceCapability.usesCompactPortraitVideoFraming else {
			return false
		}
		if target {
			guard !lifecycle.isPortraitImmersiveStageActive else { return true }
			if lifecycle.commentPresentation.isPresented {
				closeComments()
			}
			lifecycle.userCollapsedImmersiveVideoID = nil
			lifecycle.immersiveDragOffsetBox.y = 0
			player.portraitPureViewEnabled = false
			syncImmersiveFeedSessionForEntry()
			withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
				lifecycle.isPortraitImmersiveStageActive = true
				player.isInlinePortraitImmersiveActive = true
			}
			syncPortraitFullscreenContext()
			triggerImmersiveRefillIfNeeded(forceSmallPool: true)
			return true
		} else {
			guard lifecycle.isPortraitImmersiveStageActive else { return false }
			collapseFromPortraitImmersiveStage()
			return true
		}
	}

	func collapseFromPortraitImmersiveStage() {
		lifecycle.userCollapsedImmersiveVideoID = videoID
		player.portraitPureViewEnabled = false
		lifecycle.immersiveDragOffsetBox.y = 0
		let ownsPlayer: Bool = if let lease = viewModel.playerLease {
			player.isCurrentOwner(lease)
		} else {
			false
		}
		withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
			lifecycle.isPortraitImmersiveStageActive = false
			if ownsPlayer {
				player.isInlinePortraitImmersiveActive = false
			}
		}
		syncPortraitFullscreenContext()
	}

	func collapseToInlineCommentsFromImmersiveStage() {
		lifecycle.userCollapsedImmersiveVideoID = videoID
		player.portraitPureViewEnabled = false
		lifecycle.immersiveDragOffsetBox.y = 0
		lifecycle.suppressCompactScrollWritebackUntil = 0
		lifecycle.setInlineScrollOffset(0)
		lifecycle.pageOffsetStore.offsets[0] = 0
		let ownsPlayer: Bool = if let lease = viewModel.playerLease {
			player.isCurrentOwner(lease)
		} else {
			false
		}
		let compact = compactBaseWidth / (16.0 / 9.0)
		let shouldCondense = !isWideLayout && expandedInlineVideoHeight > compact + 1
		withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
			lifecycle.isPortraitImmersiveStageActive = false
			if ownsPlayer {
				player.isInlinePortraitImmersiveActive = false
				if shouldCondense {
					player.inlineCondensed = true
				}
			}
			openComments()
		}
		syncPortraitFullscreenContext()
	}

	func beginImmersivePagingDrag() -> Bool {
		guard immersivePagingNeighboursReachable else { return false }
		syncImmersiveViewportReducerMetrics()
		var next = lifecycle.immersiveFeedSession.reducer
		let began = next.beginDrag()
		lifecycle.immersiveFeedSession.reducer = next
		if began {
			lifecycle.immersiveDragOffsetBox.y = next.offset
		}
		return began
	}

	func updateImmersivePagingDrag(_ translation: CGFloat) {
		let offset = lifecycle.immersiveFeedSession.reducer.dragOffset(for: translation)
		lifecycle.immersiveDragOffsetBox.y = offset
		UIView.performWithoutAnimation {
			lifecycle.pagingStage?.positionPages(offset: offset, immersive: true)
		}
	}

	func endImmersivePagingDrag(_ translation: CGFloat, _ predicted: CGFloat) {
		var next = lifecycle.immersiveFeedSession.reducer
		guard let settlement = next.endDrag(
			translation: translation,
			predictedEndTranslation: predicted
		) else { return }
		settleImmersivePaging(next, token: settlement.token, duration: 0.24)
	}

	func cancelImmersivePagingDrag() {
		var next = lifecycle.immersiveFeedSession.reducer
		guard let settlement = next.cancelDrag() else { return }
		settleImmersivePaging(next, token: settlement.token, duration: 0.2)
	}

	private func settleImmersivePaging(_ next: PortraitPagingReducer, token: PortraitPagingToken,
									   duration: TimeInterval) {
		lifecycle.immersiveFeedSession.reducer = next
		lifecycle.immersiveDragOffsetBox.y = next.offset
		guard let stage = lifecycle.pagingStage, stage.viewIfLoaded?.window != nil, !motion.reducesGeometry else {
			completeImmersivePagingSettlement(token)
			lifecycle.pagingStage?.positionPages(offset: lifecycle.immersiveFeedSession.reducer.offset,
												  immersive: rendersFullBleedImmersiveStage)
			return
		}
		UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.95, initialSpringVelocity: 0,
					   options: [.beginFromCurrentState, .allowUserInteraction]) {
			stage.positionPages(offset: next.offset, immersive: true)
		} completion: { [weak stage] _ in
			guard let stage, lifecycle.pagingStage === stage,
				  lifecycle.immersiveFeedSession.reducer.settlement(for: token) != nil else { return }
			completeImmersivePagingSettlement(token)
			UIView.performWithoutAnimation {
				stage.positionPages(offset: lifecycle.immersiveFeedSession.reducer.offset,
									immersive: rendersFullBleedImmersiveStage)
			}
		}
	}

	func completeImmersivePagingSettlement(_ token: PortraitPagingToken) {
		let switched = PortraitPagingSettlementDispatcher.complete(
			token: token,
			getReducer: { lifecycle.immersiveFeedSession.reducer },
			setReducer: { lifecycle.immersiveFeedSession.reducer = $0 },
			itemIDAtIndex: { index in
				lifecycle.immersiveFeedSession.entry(at: index)
			},
			handoff: {
				guard isActiveVideoRoute,
					  let lease = viewModel.playerLease,
					  player.isCurrentOwner(lease) else {
					return false
				}
				return player.beginPortraitPagingHandoff(lease: lease)
			},
			activate: { _, entry in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				var tx = Transaction()
				tx.disablesAnimations = true
				withTransaction(tx) {
					player.portraitPureViewEnabled = false
					lifecycle.activePlaylistTarget = entry.target
					lifecycle.immersiveDragOffsetBox.y = 0
				}
				activateImmersivePagedEntry(entry)
			}
		)
		if !switched {
			lifecycle.immersiveDragOffsetBox.y = lifecycle.immersiveFeedSession.reducer.offset
		}
	}

	func activateImmersivePagedEntry(_ entry: PortraitImmersiveEntry) {
		guard !Task.isCancelled, isActiveVideoRoute else { return }
		if lifecycle.immersiveFeedSession.isBackedByPlaybackQueue, let qid = entry.queueItemID {
			installPlaylistSelectionHandlerIfNeeded()
			if player.jumpToPlaylistItem(id: qid) {
				prewarmAdjacentImmersiveCovers()
				return
			}
		}

		lifecycle.prepareForInlineSwitch()

		applyActiveInlineTarget(entry.target)
		lifecycle.userCollapsedImmersiveVideoID = nil
		lifecycle.isRouteTransitionSettled = true
		resetCompactInlineScrollToTopForNewVideo()
		syncPortraitFullscreenContext()

		guard let lease = claimPlayerLeaseIfNeeded() else { return }
		Task { @MainActor in
			await loadImmersivePagedEntry(entry, lease: lease)
		}
	}

	private func loadImmersivePagedEntry(_ entry: PortraitImmersiveEntry, lease: PlayerOwnerLease) async {
		guard canApplyPlaybackUpdate(entry.target.videoID, lease: lease) else { return }
		_ = await viewModel.load(
			id: entry.target.videoID,
			preferredCid: entry.preferredCid,
			owner: screenOwner,
			lease: lease,
			initialAspectRatioHint: entry.target.preview.aspectRatioHint,
			autoPlay: true
		)
		guard canApplyPlaybackUpdate(entry.target.videoID, lease: lease) else { return }
		installPlaylistSelectionHandlerIfNeeded()
		syncInlinePortraitImmersiveBinding()
		syncPortraitFullscreenContext()
		syncImmersiveEpisodeNavigationCallbacks()
		lifecycle.immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
		await lifecycle.refillAndPrewarm(
			coordinator: coordinator, position: routePosition, base: routeVideoID,
			requestedID: entry.target.videoID, lease: lease
		)
	}

	func applyModeDPortraitFullscreenIfNeeded() {
		guard isActiveVideoRoute,
			  !player.isFullscreen,
			  !player.isFullscreenPresentationActive,
			  !lifecycle.commentPresentation.isPresented else { return }

		let shouldPromote = PortraitImmersiveStagePolicy.shouldPromoteAfterMetadataLoad(
			mode: PlayerPlaybackPreferences.portraitVideoMode,
			isWideLayout: isWideLayout,
			usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
			isAlreadyImmersive: lifecycle.isPortraitImmersiveStageActive,
			userCollapsedCurrentVideo: lifecycle.userCollapsedImmersiveVideoID == videoID,
			userHasScrolledInline: abs(lifecycle.inlineScrollOffset) > 4,
			aspectRatio: effectiveInlineAspectRatio,
			isPortraitFallback: metadataPortraitHint || (playerShapeIsCurrent && player.isPortraitContent)
		)
		guard shouldPromote else { return }

		if let aspect = effectiveInlineAspectRatio {
			player.applyAspectRatioHint(aspect)
		} else if !player.portraitPropagation.hasValidVideoGeometry {
			player.isPortraitContent = true
		}
		lifecycle.immersiveDragOffsetBox.y = 0
		syncImmersiveFeedSessionForEntry()
		withAnimation(motion.animation(normal: .spring(duration: 0.3))) {
			lifecycle.isPortraitImmersiveStageActive = true
			if let lease = viewModel.playerLease, player.isCurrentOwner(lease) {
				player.isInlinePortraitImmersiveActive = true
			}
		}
		syncInlinePortraitImmersiveBinding()
		syncPortraitFullscreenContext()
		triggerImmersiveRefillIfNeeded(forceSmallPool: true)
	}

	func immersiveAvatarURL(for targetVideoID: VideoID) -> String {
		if viewModel.matchesLoadedVideo(targetVideoID),
		   let face = viewModel.videoInfo?.owner.face,
		   !face.isEmpty {
			return face
		}
		let matchedCard: VideoCard? = switch targetVideoID {
		case .bvid(let bvid):
			viewModel.relatedVideos.first {
				!$0.bvid.isEmpty && $0.bvid.caseInsensitiveCompare(bvid) == .orderedSame
			}
		case .aid(let aid):
			viewModel.relatedVideos.first { $0.aid == aid }
		}
		return matchedCard?.owner.face ?? ""
	}

	private func resolvedRecommendedTarget(_ nextTarget: VideoRouteTarget) -> VideoRouteTarget {
		guard nextTarget.preview.aspectRatioHint == nil || nextTarget.preview.isPortraitHint == nil else {
			return nextTarget.withoutZoom
		}
		let matchedCard: VideoCard? = switch nextTarget.videoID {
		case .bvid(let bvid):
			viewModel.relatedVideos.first {
				!$0.bvid.isEmpty && $0.bvid.caseInsensitiveCompare(bvid) == .orderedSame
			}
		case .aid(let aid):
			viewModel.relatedVideos.first { $0.aid == aid }
		}
		guard let video = matchedCard else { return nextTarget.withoutZoom }
		let aspectRatioHint = nextTarget.preview.aspectRatioHint ?? video.dimension?.effectiveAspectRatio
		let isPortraitHint = nextTarget.preview.isPortraitHint ?? video.dimension?.isPortrait
		return VideoRouteTarget(
			videoID: nextTarget.videoID,
			preview: PortraitPagingPreview(
				title: nextTarget.preview.title,
				coverSource: nextTarget.preview.coverSource,
				ownerName: nextTarget.preview.ownerName,
				durationSeconds: nextTarget.preview.durationSeconds,
				isPortraitHint: isPortraitHint,
				aspectRatioHint: aspectRatioHint
			),
			zoomSourceID: nil
		)
	}

	func switchToRecommendedVideoInline(_ nextTarget: VideoRouteTarget) {
		guard isActiveVideoRoute, let lease = claimPlayerLeaseIfNeeded() else { return }

		let resolvedTarget = resolvedRecommendedTarget(nextTarget)
		lifecycle.prepareForInlineSwitch()

		lifecycle.isRouteTransitionSettled = true
		lifecycle.userCollapsedImmersiveVideoID = nil
		viewModel.initialAspectRatioHint = resolvedTarget.preview.aspectRatioHint
		applyActiveInlineTarget(resolvedTarget)
		resetCompactInlineScrollToTopForNewVideo()
		player.setPlaybackQueue(nil)
		lifecycle.immersiveFeedSession.reset(
			initialTarget: resolvedTarget,
			preferredCid: nil,
			activeQueue: nil
		)
		syncImmersiveViewportReducerMetrics()
		syncPortraitFullscreenContext()

		Task { @MainActor in
			guard canApplyPlaybackUpdate(resolvedTarget.videoID, lease: lease) else { return }
			_ = await viewModel.load(
				id: resolvedTarget.videoID,
				preferredCid: nil,
				owner: screenOwner,
				lease: lease,
				initialAspectRatioHint: resolvedTarget.preview.aspectRatioHint,
				autoPlay: true
			)
			guard canApplyPlaybackUpdate(resolvedTarget.videoID, lease: lease) else { return }
			installPlaylistSelectionHandlerIfNeeded()
			syncInlinePortraitImmersiveBinding()
			syncPortraitFullscreenContext()
			syncImmersiveEpisodeNavigationCallbacks()
			lifecycle.immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
			prewarmAdjacentImmersiveCovers()
		}
	}

	func syncPortraitFullscreenContext() {
		guard isActiveVideoRoute,
			  let lease = viewModel.playerLease,
			  player.isCurrentOwner(lease) else {
			return
		}
		let context: PlayerPortraitFullscreenContext
		if let existing = player.portraitFullscreenContext, existing.ownerLease == lease {
			context = existing
		} else {
			context = PlayerPortraitFullscreenContext(ownerLease: lease)
			player.portraitFullscreenContext = context
		}

		let info = viewModel.matchesLoadedVideo(videoID) ? viewModel.videoInfo : nil
		context.title = info?.title ?? activeTarget.preview.title
		context.upMid = info?.owner.mid ?? 0
		context.upName = info?.owner.name ?? activeTarget.preview.ownerName
		context.upAvatarURL = info?.owner.face ?? immersiveAvatarURL(for: videoID)
		context.isFollowing = info != nil ? viewModel.isFollowingUp : nil
		context.isLiked = info != nil ? viewModel.isLiked : false
		context.likeCount = info?.stat.like ?? 0
		context.isCoined = info != nil ? viewModel.isCoined : false
		context.coinCount = info?.stat.coin ?? 0
		context.canGiveTwoCoins = info != nil ? ((viewModel.maxCoins - viewModel.coinCount) >= 2) : true
		context.isFavorited = info != nil ? viewModel.isFavorited : false
		context.favoriteCount = info?.stat.favorite ?? 0
		context.replyCount = info != nil ? max(viewModel.commentTotal, info?.stat.reply ?? 0) : 0
		context.shareCount = info?.stat.share ?? 0
		context.commentsClosed = info != nil ? viewModel.commentsClosed : false
		context.bvid = info?.bvid ?? ""
		context.aid = info?.aid ?? 0
		context.isInRouteImmersiveStage = showsInRoutePortraitImmersive
		context.hasExpandableDetails = info != nil
		context.descriptionPreview = PlayerPortraitFullscreenContext.normalizedDescriptionPreview(info?.desc)
		if let info {
			let playsText = String(
				format: String(localized: "%@ plays"),
				FormatUtils.viewCount(info.stat.view)
			)
			let pubText = FormatUtils.timeAgo(from: info.pubdate)
			context.statsSummary = [playsText, pubText]
				.filter { !$0.isEmpty }
				.joined(separator: "  ")
		} else {
			context.statsSummary = nil
		}
		if let pages = info?.pages, pages.count > 1 {
			let activeCid = viewModel.currentCid ?? info?.cid
			let pageNum = pages.first(where: { $0.cid == activeCid })?.page ?? 1
			context.summaryBadgeText = "P\(pageNum)/\(pages.count)"
		} else if let season = info?.ugcSeason, !season.allEpisodes.isEmpty {
			let episodes = season.allEpisodes
			let activeCid = viewModel.currentCid
			let idx = episodes.firstIndex(where: {
				$0.aid == info?.aid && (activeCid == nil || $0.cid == activeCid)
			})
				?? episodes.firstIndex(where: { $0.aid == info?.aid })
				?? 0
			context.summaryBadgeText = "EP\(idx + 1)/\(episodes.count)"
		} else {
			context.summaryBadgeText = nil
		}

		let requestedID = videoID
		context.onBackToFeed = {
			guard canApplyPlaybackUpdate(requestedID, lease: lease) else { return }
			if player.isFullscreen { player.exitFullscreen() }
			dismissRoute()
		}
		context.onCollapseToDetail = {
			guard canApplyPlaybackUpdate(requestedID, lease: lease) else { return }
			if lifecycle.isPortraitImmersiveStageActive {
				collapseFromPortraitImmersiveStage()
			} else {
				player.requestFullscreenTransition(target: false, source: .button)
			}
		}
		context.onSwipeUpToDetailComments = {
			guard canApplyPlaybackUpdate(requestedID, lease: lease) else { return }
			if lifecycle.isPortraitImmersiveStageActive {
				if viewModel.commentsClosed {
					collapseFromPortraitImmersiveStage()
					return
				}
				collapseToInlineCommentsFromImmersiveStage()
			} else {
				if !viewModel.commentsClosed, !isWideLayout {
					let compact = compactBaseWidth / (16.0 / 9.0)
					if expandedInlineVideoHeight > compact + 1 {
						player.inlineCondensed = true
					}
				}
				let session = lifecycle.commentLinkLifetime.capture()
				player.requestFullscreenTransition(target: false, source: .button)
				Task { @MainActor in
					do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
					guard session.isCurrent(), canApplyPlaybackUpdate(requestedID, lease: lease),
						  !player.isFullscreen else { return }
					if !viewModel.commentsClosed {
						openComments()
					}
				}
			}
		}
		context.onTapOwner = {
			let mid = viewModel.videoInfo?.owner.mid ?? 0
			guard mid > 0 else { return }
			if let owner = viewModel.videoInfo?.owner {
				UserSpaceSeedCache.seedProfile(mid: owner.mid, name: owner.name, face: owner.face)
			}
			if player.isFullscreen { player.exitFullscreen() }
			coordinator.navigate(to: .userSpace(mid))
		}
		context.onToggleFollow = {
			await viewModel.toggleFollowUp()
			syncPortraitFullscreenContext()
		}
		context.onToggleLike = {
			await viewModel.toggleLike()
			syncPortraitFullscreenContext()
		}
		context.onDoubleTapLike = {
			guard !viewModel.isLiked else { return }
			await viewModel.toggleLike()
			syncPortraitFullscreenContext()
		}
		context.onTripleCombo = {
			let ok = await viewModel.performTripleCombo()
			syncPortraitFullscreenContext()
			return ok
		}
		context.onGiveCoin = { count in
			await viewModel.addCoin(multiply: count)
			syncPortraitFullscreenContext()
		}
		context.onRequestFavoriteSheet = {
			await viewModel.loadFavFolders()
			return viewModel.favFolders.map { folder in
				FavoriteFolderResult.FavoriteFolder(
					id: folder.id,
					title: folder.title,
					mediaCount: folder.mediaCount,
					attr: folder.favState,
					mid: nil,
					cover: nil,
					upper: nil
				)
			}
		}
		context.onQuickFavoriteDefault = {
			guard let folder = DefaultFavoriteFolderStore.current(), !viewModel.isFavorited else { return false }
			let ok = await viewModel.quickFavoriteToDefaultFolder(folder)
			if ok { syncPortraitFullscreenContext() }
			return ok
		}
		context.onCommitFavoriteFolders = { selected in
			await viewModel.applyFavorite(selectedIds: selected)
			syncPortraitFullscreenContext()
		}
		context.onRecordShare = {
			guard isActiveVideoRoute, viewModel.playerLease == lease, player.isCurrentOwner(lease) else { return }
			await viewModel.shareVideo()
			syncPortraitFullscreenContext()
		}
		context.sharePayload = info.map(VideoSharePayload.from(info:)) ?? VideoSharePayload(
			bvid: context.bvid, aid: context.aid, title: context.title, uploader: context.upName,
			avatarURL: context.upAvatarURL, coverURL: activeTarget.preview.coverSource.desktopURL,
			description: "", durationSeconds: activeTarget.preview.durationSeconds,
			viewCount: 0, likeCount: context.likeCount, isPortraitCover: activeTarget.preview.isPortraitHint ?? false
		)
		context.onRequestLogin = {
			coordinator.presentLogin()
		}
		context.commentsRequest = makePortraitCommentsRequest()
		context.detailsRequest = info == nil ? nil : makePortraitDetailsRequest(lease: lease)
	}

	private func makePortraitDetailsRequest(lease: PlayerOwnerLease) -> PortraitDetailsRequest {
		let model = viewModel
		let coordinator = coordinator
		let requestedID = videoID
		let isCurrent: @MainActor () -> Bool = {
			isActiveVideoRoute && videoID == requestedID && model.playerLease == lease && player.isCurrentOwner(lease)
		}
		return PortraitDetailsRequest(
			model: model,
			coordinator: coordinator,
			isRouteActive: isCurrent,
			onCollapseToStandardView: {
				guard isCurrent() else { return }
				if lifecycle.isPortraitImmersiveStageActive {
					collapseFromPortraitImmersiveStage()
				} else if player.isFullscreen {
					player.requestFullscreenTransition(target: false, source: .button)
				}
			},
			onNavigateRoute: { route in
				guard isCurrent() else { return }
				if player.isFullscreen { player.exitFullscreen() }
				coordinator.navigate(to: route)
			},
			onSelectSeasonEpisode: { ep, season, ownerName in
				guard isCurrent() else { return }
				switchToSeasonEpisodeInline(ep, season: season, fallbackOwnerName: ownerName)
			},
			onSyncContext: {
				syncPortraitFullscreenContext()
			}
		)
	}

	func clearPortraitFullscreenContextIfOwned() {
		guard let lease = viewModel.playerLease,
			  player.portraitFullscreenContext?.ownerLease == lease else { return }
		player.portraitFullscreenContext = nil
	}

	func presentMusic(_ destination: MusicDestination, aid: Int) {
		guard actionIsCurrent(for: aid)(), lifecycle.partsPage.sheet.root == nil else { return }
		coordinator.contentLinks.cancel()
		let page = MusicDetailPageController(destination: destination, coordinator: coordinator)
		let close = lifecycle.partsPage.closeAction(page)
		page.update(destination: destination, covers: CoverPresentationStore.shared.presentation,
					onNavigateAway: close, dismiss: close)
		lifecycle.partsPage.presentAction(page, detents: [.medium(), .large()]) { page.tearDown() }
	}

	func offerDownload(_ info: VideoInfo) {
		guard DownloadManager.shared.requireStorage() else { return }
		let cid = viewModel.currentCid ?? info.cid
		let isMultiPart = (info.pages?.count ?? 0) > 1
		if !isMultiPart {
			if let existing = DownloadManager.shared.existing(bvid: info.bvid, cid: cid) {
				if existing.filesExist {
					viewModel.showToast(String(localized: "Already downloaded"), style: .success)
					return
				}
				guard DownloadManager.shared.delete(existing) else {
					viewModel.showToast(String(localized: "Download is being exported"), style: .progress)
					return
				}
			}
			if DownloadManager.shared.isActive(bvid: info.bvid, cid: cid) {
				viewModel.showToast(String(localized: "Download in progress"), style: .progress)
				return
			}
		}
		let isImmediate = DownloadManager.shared.hasImmediateQualityList(
			aid: info.aid, cid: cid
		)
		if !isImmediate {
			viewModel.showToast(String(localized: "Preparing…"), style: .progress)
		}
		lifecycle.downloadRequestSerial &+= 1
		let serial = lifecycle.downloadRequestSerial
		let current = actionIsCurrent(for: info.aid)
		Task {
			guard !Task.isCancelled, lifecycle.downloadRequestSerial == serial, current() else { return }
			do {
				let qualities = try await DownloadManager.shared.availableQualities(
					aid: info.aid, cid: cid
				)
				guard !Task.isCancelled,
					  lifecycle.downloadRequestSerial == serial,
					  current(),
					  viewModel.videoInfo?.aid == info.aid,
					  (viewModel.currentCid ?? viewModel.videoInfo?.cid) == cid
				else { return }
				if isMultiPart {
					let items = BatchDownloadSelectionState.items(from: info)
					guard lifecycle.partsPage.sheet.root == nil, lifecycle.batchDownload == nil else { return }
					lifecycle.batchDownload = BatchRequest(serial: serial, actionRevision: lifecycle.partsPage.actionRevision,
						aid: info.aid, cid: cid, presentation: .init(
						title: info.title,
						items: items,
						qualities: qualities,
						initialSelectedID: "\(info.bvid)_\(cid)"
					))
				} else {
					guard current(), lifecycle.partsPage.sheet.root == nil else { return }
					let page = DownloadQualityController(style: .insetGrouped)
					let close = lifecycle.partsPage.closeAction(page)
					page.update(qualities: qualities, onSelect: { [weak page] quality in
						guard let page, lifecycle.partsPage.sheet.root === page else { return }
						close()
						guard current(), lifecycle.downloadRequestSerial == serial,
							  (viewModel.currentCid ?? viewModel.videoInfo?.cid) == cid else { return }
						startDownload(info, cid: cid, quality: quality)
					}, onCancel: close)
					lifecycle.partsPage.presentAction(page, detents: [.medium()]) { page.tearDown() }
				}
			} catch {
				guard !Task.isCancelled, lifecycle.downloadRequestSerial == serial, current() else { return }
				viewModel.showToast(error.localizedDescription, style: .error)
			}
		}
	}

	func actionIsCurrent(for aid: Int) -> @MainActor () -> Bool {
		let revision = lifecycle.partsPage.actionRevision
		let session = AuthManager.shared.sessionGeneration
		let account = AccountManager.shared.identityRevision
		let requestedID = videoID
		return { [model = viewModel] in
			lifecycle.partsPage.actionsEnabled && lifecycle.partsPage.actionRevision == revision &&
				isActiveVideoRoute && videoID == requestedID && viewModel === model &&
				model.videoInfo?.aid == aid && model.matchesLoadedVideo(requestedID) &&
				session == AuthManager.shared.sessionGeneration && account == AccountManager.shared.identityRevision
		}
	}

	func presentReport(_ info: VideoInfo) {
		guard actionIsCurrent(for: info.aid)(), lifecycle.partsPage.sheet.root == nil else { return }
		let page = VideoActionSheetReportController(aid: info.aid)
		page.onDone = lifecycle.partsPage.closeAction(page)
		lifecycle.partsPage.presentAction(page) { page.tearDown() }
	}

	func presentFavorites(_ info: VideoInfo, forcePicker: Bool = false) {
		let current = actionIsCurrent(for: info.aid)
		guard AuthManager.shared.isLoggedIn, lifecycle.partsPage.sheet.root == nil else { return }
		if !forcePicker, !viewModel.isFavorited, let defaultFolder = DefaultFavoriteFolderStore.current() {
			lifecycle.partsPage.requests.start(.favorite, current: current) {
				guard AuthManager.shared.isLoggedIn else { return }
				let saved = await viewModel.quickFavoriteToDefaultFolder(defaultFolder)
				if saved {
					UINotificationFeedbackGenerator().notificationOccurred(.success)
					syncPortraitFullscreenContext()
				} else if !Task.isCancelled, current(), lifecycle.partsPage.sheet.root == nil {
					presentFavorites(info, forcePicker: true)
				}
			}
			return
		}
		lifecycle.partsPage.requests.start(.folders, current: current) {
			guard lifecycle.partsPage.sheet.root == nil else { return }
			await viewModel.loadFavFolders()
			guard !Task.isCancelled, current(), lifecycle.partsPage.sheet.root == nil else { return }
			let folders = viewModel.favFolders
			let model = VideoActionSheetFolders(folders: folders,
				selection: Set(folders.filter(\.containsVideo).map(\.id)),
				aid: info.aid)
			let page = VideoActionSheetFavoritesController(model: model)
			page.update(reload: nil, onConfirm: { [weak page] selected in
				guard let page, lifecycle.partsPage.sheet.root === page else { return }
				lifecycle.partsPage.requests.start(.favorite, current: current) {
					guard AuthManager.shared.isLoggedIn else { return }
					await viewModel.applyFavorite(selectedIds: selected)
				}
			}, dismiss: lifecycle.partsPage.closeAction(page))
			lifecycle.partsPage.presentAction(page) { page.tearDown() }
		}
	}

	func prepareShareCard(_ info: VideoInfo) {
		let current = actionIsCurrent(for: info.aid)
		guard current(), lifecycle.partsPage.sheet.root == nil else { return }
		let payload = VideoSharePayload.from(info: info)
		let page = VideoShareStudioController(payload: payload)
		page.update(payload: payload, onShared: { [weak page] in
			Task { @MainActor [weak page] in
				guard let page, lifecycle.partsPage.sheet.root === page, current() else { return }
				await viewModel.shareVideo()
				guard lifecycle.partsPage.sheet.root === page, current() else { return }
				syncPortraitFullscreenContext()
			}
		}, onClose: lifecycle.partsPage.closeAction(page))
		lifecycle.partsPage.presentAction(page) { page.stop() }
	}

	func startDownload(_ info: VideoInfo, cid: Int, quality: Int) {
		guard DownloadManager.shared.requireStorage() else { return }
		let matchedPage = info.pages?.first(where: { $0.cid == cid })
		let duration = matchedPage?.duration ?? info.duration
		viewModel.showToast(String(localized: "Download started"), style: .progress)
		Task {
			await DownloadManager.shared.startDownload(
				aid: info.aid, cid: cid, bvid: info.bvid, title: info.title,
				coverURL: info.pic, ownerName: info.owner.name,
				durationSeconds: duration, quality: quality,
				ownerMid: info.owner.mid,
				ownerAvatarURL: info.owner.face,
				isBangumi: false,
				partIndex: matchedPage?.page,
				partTitle: matchedPage?.part
			)
		}
	}
}

struct PlaylistVideoPart: Equatable, Sendable {
	let cid: Int
	let page: Int
	let part: String
	let duration: Int
	let isPortrait: Bool?
	let aspectRatioHint: CGFloat?

	init(
		cid: Int,
		page: Int,
		part: String,
		duration: Int,
		isPortrait: Bool? = nil,
		aspectRatioHint: CGFloat? = nil
	) {
		self.cid = cid
		self.page = page
		self.part = part
		self.duration = duration
		self.isPortrait = isPortrait
		self.aspectRatioHint = aspectRatioHint
	}

	init(_ videoPage: VideoInfo.VideoPage) {
		self.cid = videoPage.cid
		self.page = videoPage.page
		self.part = videoPage.part
		self.duration = videoPage.duration
		self.isPortrait = videoPage.dimension?.isPortrait
		self.aspectRatioHint = videoPage.dimension?.effectiveAspectRatio
	}
}

struct PlaylistQueueEntry: Equatable, Sendable {
	let aid: Int
	let bvid: String?
	var cid: Int?
	let title: String
	let artist: String
	let coverURL: String?
	var duration: TimeInterval?
	var isPortraitHint: Bool?
	let routeTarget: VideoRouteTarget
	var pages: [PlaylistVideoPart]?
	var aspectRatioHint: CGFloat?

	init(
		aid: Int,
		bvid: String?,
		cid: Int?,
		title: String,
		artist: String,
		coverURL: String?,
		duration: TimeInterval?,
		isPortraitHint: Bool?,
		routeTarget: VideoRouteTarget,
		pages: [PlaylistVideoPart]? = nil,
		aspectRatioHint: CGFloat? = nil
	) {
		self.aid = aid
		self.bvid = bvid
		self.cid = cid
		self.title = title
		self.artist = artist
		self.coverURL = coverURL
		self.duration = duration
		self.isPortraitHint = isPortraitHint
		self.routeTarget = routeTarget
		self.pages = pages
		self.aspectRatioHint = aspectRatioHint ?? routeTarget.preview.aspectRatioHint
	}

	var videoID: VideoID { routeTarget.videoID }

	func makeQueueItem(playlistKey: String) -> PlaybackQueueItem? {
		guard let cid, cid > 0 else { return nil }
		return PlaybackQueueItem(
			id: "playlist-\(playlistKey)-\(aid)-\(cid)",
			aid: aid,
			cid: cid,
			bvid: bvid,
			title: title,
			artist: artist,
			coverURL: coverURL,
			duration: duration,
			isPortraitHint: isPortraitHint ?? routeTarget.preview.isPortraitHint,
			aspectRatioHint: aspectRatioHint ?? routeTarget.preview.aspectRatioHint,
			source: .ugc,
			originRoute: .videoDetail(routeTarget),
			originScreenRoute: .video(videoID),
			partCount: pages != nil ? 1 : nil
		)
	}

	func makeQueueItems(playlistKey: String) -> [PlaybackQueueItem] {
		if let pages, pages.count > 1 {
			let totalParts = pages.count
			return pages.map { page in
				let partPortrait = page.isPortrait ?? isPortraitHint ?? routeTarget.preview.isPortraitHint
				let partAspect = page.aspectRatioHint ?? aspectRatioHint ?? routeTarget.preview.aspectRatioHint
				let pageTarget = VideoRouteTarget(
					videoID: videoID,
					preview: PortraitPagingPreview(
						title: title,
						coverURL: coverURL ?? "",
						ownerName: artist,
						durationSeconds: page.duration,
						isPortraitHint: partPortrait,
						aspectRatioHint: partAspect
					),
					zoomSourceID: nil
				)
				return PlaybackQueueItem(
					id: "playlist-\(playlistKey)-\(aid)-\(page.cid)",
					aid: aid,
					cid: page.cid,
					bvid: bvid,
					title: title,
					artist: artist,
					coverURL: coverURL,
					duration: TimeInterval(page.duration),
					isPortraitHint: partPortrait,
					aspectRatioHint: partAspect,
					source: .ugc,
					originRoute: .videoDetail(pageTarget),
					originScreenRoute: .video(videoID),
					partIndex: page.page,
					partCount: totalParts,
					partTitle: page.part.isEmpty ? nil : page.part
				)
			}
		}
		return makeQueueItem(playlistKey: playlistKey).map { [$0] } ?? []
	}
}

struct ResolvedPlaylistVideoMetadata: Equatable, Sendable {
	let cid: Int
	let duration: Int?
	let isPortrait: Bool?
	let pages: [PlaylistVideoPart]?
	let aspectRatioHint: CGFloat?

	init(
		cid: Int,
		duration: Int?,
		isPortrait: Bool?,
		pages: [PlaylistVideoPart]? = nil,
		aspectRatioHint: CGFloat? = nil
	) {
		self.cid = cid
		self.duration = duration
		self.isPortrait = isPortrait
		self.pages = pages
		self.aspectRatioHint = aspectRatioHint
	}
}

@MainActor
final class PlaylistQueueLauncher {
	typealias CIDResolver = @Sendable (VideoID) async -> ResolvedPlaylistVideoMetadata?

	static let shared = PlaylistQueueLauncher()

	private struct Session {
		let generation: UInt64
		let playlistName: String
		let playlistKey: String
		let orderMode: PlaylistOrderMode
		var entries: [PlaylistQueueEntry]
		var ownerLease: PlayerOwnerLease?
		var hasPublishedQueue = false
		var publishedAids: Set<Int> = []
		var removedAids: Set<Int> = []
		var removedItemIDs: Set<String> = []
	}

	private let cidResolver: CIDResolver
	private var generation: UInt64 = 0
	private var activeSession: Session?
	private var hydrationTask: Task<Void, Never>?

	init(cidResolver: @escaping CIDResolver = PlaylistQueueLauncher.defaultCIDResolver) {
		self.cidResolver = cidResolver
	}

	var isHydrating: Bool {
		hydrationTask != nil && activeSession != nil
	}

	private nonisolated static func defaultCIDResolver(
		_ videoID: VideoID
	) async -> ResolvedPlaylistVideoMetadata? {
		guard let info = try? await VideoAPI.getVideoInfo(id: videoID), info.cid > 0 else {
			return nil
		}
		return ResolvedPlaylistVideoMetadata(
			cid: info.cid,
			duration: info.duration > 0 ? info.duration : nil,
			isPortrait: info.dimension?.isPortrait,
			pages: info.pages?.map(PlaylistVideoPart.init),
			aspectRatioHint: info.dimension?.effectiveAspectRatio
		)
	}

	func cancel() {
		generation &+= 1
		hydrationTask?.cancel()
		hydrationTask = nil
		activeSession = nil
	}

	func noteItemRemoved(aid: Int, itemID: String, removeWholeVideo: Bool) {
		guard var session = activeSession else { return }
		session.removedItemIDs.insert(itemID)
		if removeWholeVideo {
			session.removedAids.insert(aid)
		}
		activeSession = session
	}

	@discardableResult
	func launch(
		playlistName: String,
		entries: [PlaylistQueueEntry],
		coordinator: AppCoordinator,
		player: PlayerViewModel = .shared,
		orderMode: PlaylistOrderMode? = nil
	) -> Bool {
		guard let first = entries.first else { return false }
		cancel()
		let sessionGeneration = generation
		let playlistKey = String(UUID().uuidString.prefix(8))
		let resolvedOrderMode = orderMode ?? PlaylistOrderMode.loadPreferred()
		let session = Session(
			generation: sessionGeneration,
			playlistName: playlistName,
			playlistKey: playlistKey,
			orderMode: resolvedOrderMode,
			entries: entries,
			ownerLease: nil
		)

		player.endCurrentOwnerPlayback()
		player.session.playbackOrder = .playNext
		activeSession = session

		guard coordinator.navigateToVideo(first.routeTarget) else {
			if activeSession?.generation == sessionGeneration {
				activeSession = nil
			}
			return false
		}

		if let immediateQueue = buildQueueContext(
			from: session,
			currentAid: first.aid,
			currentCid: first.cid
		) {
			player.setPlaybackQueue(immediateQueue)
		}

		startHydratingRemainingEntries(generation: sessionGeneration, player: player)
		return true
	}

	func adoptLoadedFirstVideoIfArmed(
		videoInfo: VideoInfo?,
		currentCid: Int?,
		lease: PlayerOwnerLease,
		player: PlayerViewModel = .shared
	) {
		guard var session = activeSession,
			  session.ownerLease == nil || session.ownerLease == lease else { return }
		guard let info = videoInfo,
			  let resolvedCid = currentCid, resolvedCid > 0,
			  let first = session.entries.first,
			  first.aid == info.aid,
			  player.isCurrentOwner(lease) else {
			if session.ownerLease == nil {
				cancel()
			}
			return
		}

		session.ownerLease = lease
		session.entries[0].cid = resolvedCid
		session.entries[0].pages = info.pages?.map(PlaylistVideoPart.init)
		if session.entries[0].isPortraitHint == nil {
			session.entries[0].isPortraitHint = info.dimension?.isPortrait
		}
		if session.entries[0].aspectRatioHint == nil {
			session.entries[0].aspectRatioHint = info.dimension?.effectiveAspectRatio
		}
		if session.entries[0].duration == nil, info.duration > 0 {
			session.entries[0].duration = TimeInterval(info.duration)
		}
		activeSession = session
		publishHydratedQueue(for: session.generation, player: player, force: true)
	}

	func buildQueueContext(
		playlistName: String,
		playlistKey: String = "queue",
		entries: [PlaylistQueueEntry],
		currentAid: Int? = nil,
		currentCid: Int? = nil,
		orderMode: PlaylistOrderMode = .sequential
	) -> PlaybackQueueContext? {
		let items = entries.flatMap { $0.makeQueueItems(playlistKey: playlistKey) }
		guard !items.isEmpty else { return nil }
		let selectedIndex: Int
		if let currentAid, let currentCid,
		   let matched = items.firstIndex(where: { $0.aid == currentAid && $0.cid == currentCid }) {
			selectedIndex = matched
		} else if let currentAid,
				  let matched = items.firstIndex(where: { $0.aid == currentAid }) {
			selectedIndex = matched
		} else {
			selectedIndex = 0
		}
		return PlaybackQueueContext(
			kind: .playlist(name: playlistName),
			items: items,
			currentIndex: selectedIndex,
			playlistOrderMode: orderMode
		)
	}

	private func buildQueueContext(
		from session: Session,
		currentAid: Int?,
		currentCid: Int?
	) -> PlaybackQueueContext? {
		let filteredEntries = session.entries.filter { !session.removedAids.contains($0.aid) }
		let items = filteredEntries
			.flatMap { $0.makeQueueItems(playlistKey: session.playlistKey) }
			.filter { !session.removedItemIDs.contains($0.id) }
		guard !items.isEmpty else { return nil }
		let selectedIndex: Int
		if let currentAid, let currentCid,
		   let matched = items.firstIndex(where: { $0.aid == currentAid && $0.cid == currentCid }) {
			selectedIndex = matched
		} else if let currentAid,
				  let matched = items.firstIndex(where: { $0.aid == currentAid }) {
			selectedIndex = matched
		} else {
			selectedIndex = 0
		}
		return PlaybackQueueContext(
			kind: .playlist(name: session.playlistName),
			items: items,
			currentIndex: selectedIndex,
			playlistOrderMode: session.orderMode
		)
	}

	private func startHydratingRemainingEntries(
		generation sessionGeneration: UInt64,
		player: PlayerViewModel
	) {
		guard let session = activeSession, session.generation == sessionGeneration else { return }
		let unresolvedIndices = session.entries.indices.filter { index in
			index > 0 && (session.entries[index].cid ?? 0) <= 0
		}
		guard !unresolvedIndices.isEmpty else { return }

		let targets = unresolvedIndices.map { index in
			(index: index, videoID: session.entries[index].videoID)
		}
		let resolver = cidResolver
		hydrationTask = Task { @MainActor [weak self] in
			guard let self else { return }
			defer {
				if self.activeSession?.generation == sessionGeneration {
					self.hydrationTask = nil
				}
			}

			// Hydrate the immediate next track first so Next/Auto-Advance is ready right away.
			if let firstTarget = targets.first {
				let resolved = await resolver(firstTarget.videoID)
				guard !Task.isCancelled,
					  self.activeSession?.generation == sessionGeneration else { return }
				if let resolved {
					self.applyResolvedEntry(
						resolved,
						at: firstTarget.index,
						generation: sessionGeneration,
						player: player
					)
				}
			}

			let remaining = Array(targets.dropFirst())
			guard !remaining.isEmpty else { return }

			let maxConcurrency = 4
			var nextCursor = 0
			await withTaskGroup(of: (Int, ResolvedPlaylistVideoMetadata?).self) { group in
				for _ in 0..<min(maxConcurrency, remaining.count) {
					let target = remaining[nextCursor]
					nextCursor += 1
					group.addTask {
						(target.index, await resolver(target.videoID))
					}
				}

				var pendingBatchCount = 0
				while let (index, resolved) = await group.next() {
					guard !Task.isCancelled,
						  self.activeSession?.generation == sessionGeneration else {
						group.cancelAll()
						return
					}
					if let resolved {
						self.storeResolvedEntry(
							resolved,
							at: index,
							generation: sessionGeneration
						)
						pendingBatchCount += 1
						if pendingBatchCount >= 2 {
							pendingBatchCount = 0
							self.publishHydratedQueue(for: sessionGeneration, player: player, force: false)
						}
					}
					if !Task.isCancelled, nextCursor < remaining.count {
						let target = remaining[nextCursor]
						nextCursor += 1
						group.addTask {
							(target.index, await resolver(target.videoID))
						}
					}
				}
				if pendingBatchCount > 0 {
					self.publishHydratedQueue(for: sessionGeneration, player: player, force: false)
				}
			}
		}
	}

	private func applyResolvedEntry(
		_ resolved: ResolvedPlaylistVideoMetadata,
		at index: Int,
		generation sessionGeneration: UInt64,
		player: PlayerViewModel
	) {
		storeResolvedEntry(resolved, at: index, generation: sessionGeneration)
		publishHydratedQueue(for: sessionGeneration, player: player, force: false)
	}

	private func storeResolvedEntry(
		_ resolved: ResolvedPlaylistVideoMetadata,
		at index: Int,
		generation sessionGeneration: UInt64
	) {
		guard var session = activeSession,
			  session.generation == sessionGeneration,
			  session.entries.indices.contains(index),
			  resolved.cid > 0 else { return }
		session.entries[index].cid = resolved.cid
		session.entries[index].pages = resolved.pages
		if session.entries[index].duration == nil, let duration = resolved.duration, duration > 0 {
			session.entries[index].duration = TimeInterval(duration)
		}
		if session.entries[index].isPortraitHint == nil {
			session.entries[index].isPortraitHint = resolved.isPortrait
		}
		if session.entries[index].aspectRatioHint == nil {
			session.entries[index].aspectRatioHint = resolved.aspectRatioHint
		}
		activeSession = session
	}

	private func publishHydratedQueue(
		for sessionGeneration: UInt64,
		player: PlayerViewModel,
		force: Bool
	) {
		guard var session = activeSession,
			  session.generation == sessionGeneration else { return }
		guard let ownerLease = session.ownerLease else {
			return
		}
		guard player.isCurrentOwner(ownerLease) else {
			cancel()
			return
		}
		if session.hasPublishedQueue, !force {
			guard let existing = player.playbackQueue,
				  existing.kind == .playlist(name: session.playlistName) else {
				cancel()
				return
			}
			var newlyBuilt: [PlaybackQueueItem] = []
			for entry in session.entries {
				guard (entry.cid ?? 0) > 0,
					  !session.publishedAids.contains(entry.aid),
					  !session.removedAids.contains(entry.aid) else { continue }
				let built = entry.makeQueueItems(playlistKey: session.playlistKey)
					.filter { !session.removedItemIDs.contains($0.id) }
				if !built.isEmpty {
					newlyBuilt.append(contentsOf: built)
				}
				session.publishedAids.insert(entry.aid)
			}
			activeSession = session
			guard !newlyBuilt.isEmpty else { return }
			let merged = existing.appendingItems(newlyBuilt)
			player.setPlaybackQueue(merged, liveNavigationHandler: player.liveQueueNavigationHandler)
			PlayerLog.log(
				"[Queue] playlist \"\(session.playlistName)\" appended " +
					"items=\(merged.items.count)/\(session.entries.count) index=\(merged.currentIndex + 1)"
			)
			return
		}
		guard let updated = buildQueueContext(
			from: session,
			currentAid: player.currentAid ?? session.entries.first?.aid,
			currentCid: player.currentCid ?? session.entries.first?.cid
		) else { return }

		session.hasPublishedQueue = true
		session.publishedAids.formUnion(updated.items.map(\.aid))
		activeSession = session
		player.setPlaybackQueue(updated, liveNavigationHandler: player.liveQueueNavigationHandler)
		PlayerLog.log(
			"[Queue] playlist \"\(session.playlistName)\" hydrated " +
				"items=\(updated.items.count)/\(session.entries.count) index=\(updated.currentIndex + 1)"
		)
	}
}

final class DownloadQualityController: UITableViewController {
	private var qualities: [DownloadQualityOption] = []
	private var onSelect: ((Int) -> Void)?
	private var onCancel: (() -> Void)?

	func tearDown() {
		onSelect = nil
		onCancel = nil
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Download Quality")
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			self?.onCancel?()
		})
		tableView.backgroundColor = UINavigationController.readingSheetGroupedBackgroundColor
		tableView.register(UITableViewCell.self, forCellReuseIdentifier: "quality")
	}

	func update(qualities: [DownloadQualityOption], onSelect: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
		self.onSelect = onSelect
		self.onCancel = onCancel
		guard self.qualities != qualities else { return }
		self.qualities = qualities
		if isViewLoaded { tableView.reloadData() }
	}

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		qualities.count
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell = tableView.dequeueReusableCell(withIdentifier: "quality", for: indexPath)
		let quality = qualities[indexPath.row]
		var content = UIListContentConfiguration.valueCell()
		content.text = quality.label
		if let bytes = quality.estimatedBytes {
			content.secondaryText = DownloadStoragePolicy.byteLabel(bytes)
			content.secondaryTextProperties.color = .secondaryLabel
			content.secondaryTextProperties.font = .monospacedDigitSystemFont(
				ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular
			)
		}
		cell.contentConfiguration = content
		cell.accessibilityTraits = .button
		return cell
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard qualities.indices.contains(indexPath.row) else { return }
		onSelect?(qualities[indexPath.row].code)
	}
}

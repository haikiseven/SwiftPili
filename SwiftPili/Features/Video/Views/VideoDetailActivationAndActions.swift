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

extension VideoDetailView {
    func claimPlayerLeaseIfNeeded() -> PlayerOwnerLease? {
        guard isActiveVideoRoute else { return nil }
        if let existing = viewModel.playerLease, player.isCurrentOwner(existing) {
            return existing
        }
        player.endForeignOwnerForRouteActivation(incomingOwner: screenOwner)
        let lease = player.claimOwnerLease(owner: screenOwner)
        viewModel.adoptPlayerLease(lease)
        return lease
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

    func dismissVideoScopedSheetsForInlineSwitch() {
        downloadRequestSerial &+= 1
        guard let sheet = activeSheet else { return }
        switch sheet {
        case .playlist:
            break
        case .report, .favorite, .music, .download, .batchDownload, .share, .parts, .ugcSeason, .aiSummary:
            activeSheet = nil
        }
    }

    func applyActiveInlineTarget(_ nextTarget: VideoRouteTarget, animated: Bool = false) {
        let normalized = nextTarget.withoutZoom
        if animated {
            withAnimation(motion.feedbackAnimation(normal: .easeInOut(duration: 0.22))) {
                activePlaylistTarget = normalized
            }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                activePlaylistTarget = normalized
            }
        }
        coordinator.updateInlineVideoTarget(
            normalized,
            forBaseVideoID: routeVideoID,
            at: routePosition
        )
    }

    private func livePlayerRouteTarget(
        forAid aid: Int,
        cid: Int?
    ) -> (target: VideoRouteTarget, preferredCid: Int?) {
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
                durationSeconds: player.duration.isFinite && player.duration > 0
                    ? Int(player.duration.rounded())
                    : 0,
                isPortraitHint: player.isPortraitContent,
                aspectRatioHint: player.videoAspectRatio
            ),
            zoomSourceID: nil
        )
        return (target, (cid ?? 0) > 0 ? cid : nil)
    }

    func activateIfNeeded(settlesNavigationAdmission: Bool) async {
        let navigationTargetID = routeVideoID
        defer {
            if settlesNavigationAdmission {
                if isActiveVideoRoute {
                    coordinator.settleVideoNavigation(navigationTargetID)
                } else {
                    coordinator.cancelVideoNavigation(navigationTargetID)
                }
            }
        }
        guard isActiveVideoRoute, let lease = claimPlayerLeaseIfNeeded() else {
            if !isActiveVideoRoute {
                PlayerLog.log("[Navigation] historical VOD route activation ignored")
            }
            return
        }
        var livePreferredCid: Int?
        if player.isCurrentOwner(lease),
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
                if resolved.target.videoID != videoID {
                    applyActiveInlineTarget(resolved.target)
                }
                livePreferredCid = resolved.preferredCid
            } else if let liveCid, liveCid > 0 {
                livePreferredCid = liveCid
            }
        } else if let activeQueue = player.activePlaylistQueue,
                  let activeItem = activeQueue.currentItem,
                  player.currentAid == activeItem.aid,
                  activeItem.originScreenRoute != .video(videoID) {
            applyActiveInlineTarget(inlinePlaylistTarget(for: activeItem))
        }
        let requestedID = videoID
        let preferredCid: Int? = livePreferredCid ?? {
            guard let queue = player.playbackQueue,
                  let activeItem = queue.currentItem,
                  activeItem.originScreenRoute == .video(requestedID) else { return nil }
            return activeItem.preferredCid(in: queue)
        }()
        ensureImmersiveFeedSessionInitialized(preferredCid: preferredCid)
        _ = await viewModel.load(
            id: requestedID,
            preferredCid: preferredCid,
            owner: screenOwner,
            lease: lease,
            initialAspectRatioHint: activeTarget.preview.aspectRatioHint
        )
        PlaylistQueueLauncher.shared.adoptLoadedFirstVideoIfArmed(
            videoInfo: viewModel.videoInfo,
            currentCid: viewModel.currentCid,
            lease: lease,
            player: player
        )
        immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
        immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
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

    func installPlaylistSelectionHandlerIfNeeded() {
        guard isActiveVideoRoute,
              let lease = viewModel.playerLease,
              player.isCurrentOwner(lease),
              hasOwnedVideoDetailQueue else {
            return
        }
        player.liveQueueItemSelectionHandler = { item in
            guard isActiveVideoRoute,
                  let currentLease = viewModel.playerLease,
                  player.isCurrentOwner(currentLease),
                  !player.isMiniPlayerActive else {
                return false
            }
            switchToPlaylistItemInline(item, lease: currentLease)
            return true
        }
    }

    func clearPlaylistSelectionHandlerIfOwned() {
        guard let lease = viewModel.playerLease, player.isCurrentOwner(lease) else { return }
        player.liveQueueItemSelectionHandler = nil
    }

    private func inlinePlaylistTarget(for item: PlaybackQueueItem) -> VideoRouteTarget {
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

    func switchToPlaylistItemInline(_ item: PlaybackQueueItem, lease: PlayerOwnerLease) {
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
                Task { @MainActor in
                    viewModel.showToast(String(localized: "Playing P\(targetPage.page)…"), style: .progress)
                    await viewModel.switchPage(targetPage)
                    installPlaylistSelectionHandlerIfNeeded()
                    syncPortraitFullscreenContext()
                    syncImmersiveEpisodeNavigationCallbacks()
                }
                return
            }
        }

        dismissVideoScopedSheetsForInlineSwitch()
        composer.collapse(motion: motion)
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil

        let nextTarget = inlinePlaylistTarget(for: item)
        let preferredCid = item.preferredCid(in: player.playbackQueue)
        userCollapsedImmersiveVideoID = nil
        applyActiveInlineTarget(nextTarget)
        resetCompactInlineScrollToTopForNewVideo()
        immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
        syncImmersiveViewportReducerMetrics()
        syncPortraitFullscreenContext()
        Task { @MainActor in
            guard isActiveVideoRoute, player.isCurrentOwner(lease) else { return }
            _ = await viewModel.load(
                id: nextTarget.videoID,
                preferredCid: preferredCid,
                owner: screenOwner,
                lease: lease,
                initialAspectRatioHint: nextTarget.preview.aspectRatioHint
            )
            guard isActiveVideoRoute,
                  player.isCurrentOwner(lease),
                  videoID == nextTarget.videoID else { return }
            installPlaylistSelectionHandlerIfNeeded()
            syncInlinePortraitImmersiveBinding()
            syncPortraitFullscreenContext()
            syncImmersiveEpisodeNavigationCallbacks()
            immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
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
            Task { @MainActor in
                viewModel.showToast(String(localized: "Playing P\(page.page)…"), style: .progress)
                await viewModel.switchPage(page)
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
            dismissVideoScopedSheetsForInlineSwitch()
            composer.collapse(motion: motion)
            replyPresentation.cancelPendingAction()
            replyPresentation.isPresented = false
            showThread = nil
            composer.replyCommentSource = nil
            replyPresentation.anchors.sourceProvider = nil

            isRouteTransitionSettled = true
            userCollapsedImmersiveVideoID = nil
            if isPortraitImmersiveStageActive {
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
                immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
            } else {
                immersiveFeedSession.reset(
                    initialTarget: nextTarget,
                    preferredCid: preferredCid,
                    activeQueue: nil
                )
            }
            syncImmersiveViewportReducerMetrics()
            syncPortraitFullscreenContext()

            Task { @MainActor in
                guard isActiveVideoRoute, player.isCurrentOwner(lease) else { return }
                _ = await viewModel.load(
                    id: nextTarget.videoID,
                    preferredCid: preferredCid,
                    owner: screenOwner,
                    lease: lease,
                    initialAspectRatioHint: nextTarget.preview.aspectRatioHint
                )
                guard isActiveVideoRoute,
                      player.isCurrentOwner(lease),
                      videoID == nextTarget.videoID else { return }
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
                immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
                immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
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
        immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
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

        let resolved = livePlayerRouteTarget(forAid: liveAid, cid: liveCid)
        if viewModel.isLoading, videoID == resolved.target.videoID {
            return
        }

        dismissVideoScopedSheetsForInlineSwitch()
        composer.collapse(motion: motion)
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil

        userCollapsedImmersiveVideoID = nil
        applyActiveInlineTarget(resolved.target)
        resetCompactInlineScrollToTopForNewVideo()
        syncPortraitFullscreenContext()
        Task { @MainActor in
            guard isActiveVideoRoute, player.isCurrentOwner(lease) else { return }
            _ = await viewModel.load(
                id: resolved.target.videoID,
                preferredCid: resolved.preferredCid,
                owner: screenOwner,
                lease: lease,
                initialAspectRatioHint: resolved.target.preview.aspectRatioHint
            )
            guard isActiveVideoRoute,
                  player.isCurrentOwner(lease),
                  videoID == resolved.target.videoID else { return }
            installPlaylistSelectionHandlerIfNeeded()
            syncInlinePortraitImmersiveBinding()
            syncPortraitFullscreenContext()
            syncImmersiveEpisodeNavigationCallbacks()
            immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
            syncImmersiveViewportReducerMetrics()
            prewarmAdjacentImmersiveCovers()
        }
    }

    func handlePendingCommentNavigationIfNeeded() async {
        let model = viewModel
        let requestedID = videoID
        let sourceGeneration = model.commentSourceGeneration
        guard isActiveVideoRoute,
              let request = coordinator.pendingCommentNavigation,
              request.anchor.videoID == requestedID,
              model.videoInfo != nil else { return }

        while model.commentsAwaitingInitialResponse,
              viewModel === model, videoID == requestedID,
              model.commentSourceGeneration == sourceGeneration,
              isActiveVideoRoute, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled, isActiveVideoRoute, viewModel === model,
              videoID == requestedID, model.commentSourceGeneration == sourceGeneration,
              model.hasCommentSource(for: requestedID),
              coordinator.consumeCommentNavigation(request, for: requestedID) else { return }

        openComments()
        let anchor = request.anchor
        let rootRpid = anchor.rootRpid ?? anchor.rpid
        let showedLocatingToast = !model.comments.contains(where: { $0.rpid == rootRpid })
        if showedLocatingToast {
            model.showToast(String(localized: "Locating comment…"), style: .progress)
        }
        let location = await model.locateComment(rpid: rootRpid)
        guard !Task.isCancelled, isActiveVideoRoute, viewModel === model,
              videoID == requestedID, model.commentSourceGeneration == sourceGeneration,
              model.hasCommentSource(for: requestedID),
              model.isCurrentCommentLocation(location) else {
            if showedLocatingToast, model.toast?.style == .progress { model.toast = nil }
            return
        }
        guard case .found(let intent) = location,
              let root = model.comments.first(where: { $0.rpid == rootRpid }) else {
            model.showToast(String(localized: "Comment is unavailable"), style: .error)
            return
        }
        if showedLocatingToast, model.toast?.style == .progress { model.toast = nil }
        if anchor.isNestedReply {
            openCommentThread(CommentThreadTarget(
                oid: intent.receipt.source.aid, type: 1, root: root, highlightRpid: anchor.rpid
            ))
        } else {
            commentTargetRpid = anchor.rpid
        }
    }

    func resetCompactInlineScrollToTopForNewVideo() {
        suppressCompactScrollWritebackUntil = CACurrentMediaTime() + 0.35
        pageOffsetStore.offsets[0] = 0
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            inlineScrollOffset = 0
            detailScrollToTopTick &+= 1
        }
    }

    func handleCompactDetailScroll(_ rawOffset: CGFloat) {
        let offset = rawOffset.isFinite ? rawOffset : 0
        if CACurrentMediaTime() < suppressCompactScrollWritebackUntil {
            if abs(offset) <= 2 {
                suppressCompactScrollWritebackUntil = 0
            } else {
                return
            }
        }
        recordPageOffsets([0: offset])
        guard isActiveVideoRoute,
              !isWideLayout,
              !isPortraitImmersiveStageActive,
              !commentPresentation.isPresented,
              !player.isFullscreenPresentationActive else { return }
        syncInlineScrollOffset(from: offset)
    }

    func syncInlineScrollOffset(from rawOffset: CGFloat) {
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
        if abs(inlineScrollOffset - target) >= 0.5 || (target == 0 && inlineScrollOffset != 0) {
            inlineScrollOffset = target
        }
    }

    func syncInlineScrollOffsetAfterAspectChange() {
        guard isActiveVideoRoute,
              !isWideLayout,
              !isPortraitImmersiveStageActive,
              !commentPresentation.isPresented,
              !player.isFullscreenPresentationActive,
              CACurrentMediaTime() >= suppressCompactScrollWritebackUntil else { return }
        syncInlineScrollOffset(from: pageOffsetStore.offsets[0] ?? 0)
    }

    func recordPageOffsets(_ offsets: [Int: CGFloat]) {
        pageOffsetStore.offsets.merge(offsets) { _, new in new }
        if commentPresentation.isPresented {
            updatePlayerCondensation()
        }
    }

    func updatePlayerCondensation() {
        guard !isWideLayout,
              !isPortraitImmersiveStageActive,
              !player.isFullscreenPresentationActive,
              player.ownerKey == screenOwner else { return }

        if commentPresentation.isPresented {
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
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
        if DeviceCapability.supportsOrientationLock, player.isFullscreenPresentationActive { return }
        if player.fullscreenDanmakuComposerPresented || containerMetrics.isKeyboardDocked { return }
        let windowHeight = WindowMetricsFallback.currentBounds.height
        if windowHeight > 1, size.height < windowHeight * 0.78 { return }
        let rounded = CGSize(width: size.width.rounded(), height: size.height.rounded())
        if immersiveViewportSize != rounded {
            immersiveViewportSize = rounded
        }
        syncImmersiveViewportReducerMetrics()
    }

    func syncImmersiveViewportReducerMetrics() {
        let stageSize = immersiveStageSize
        guard stageSize.width > 1, stageSize.height > 1 else { return }
        var next = immersiveFeedSession.reducer
        next.updateContainerHeight(stageSize.height)
        next.noteCoverResolution(width: stageSize.width, height: stageSize.height)
        immersiveFeedSession.reducer = next
        if immersiveDragOffsetBox.y != next.offset {
            immersiveDragOffsetBox.y = next.offset
        }
    }

    func ensureImmersiveFeedSessionInitialized(preferredCid: Int? = nil) {
        if !hasInitializedImmersiveSession || immersiveFeedSession.entries.isEmpty {
            hasInitializedImmersiveSession = true
            immersiveFeedSession.reset(
                initialTarget: activeTarget,
                preferredCid: preferredCid ?? viewModel.currentCid,
                activeQueue: player.activePlaylistQueue
            )
            if !viewModel.relatedVideos.isEmpty {
                immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
            }
        } else {
            immersiveFeedSession.syncPlaybackQueue(player.activePlaylistQueue)
        }
        syncImmersiveViewportReducerMetrics()
    }

    func syncImmersiveFeedSessionForEntry() {
        ensureImmersiveFeedSessionInitialized(preferredCid: viewModel.currentCid)
        if !viewModel.relatedVideos.isEmpty {
            immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
        }
        syncImmersiveViewportReducerMetrics()
        prewarmAdjacentImmersiveCovers()
    }

    func triggerImmersiveRefillIfNeeded(forceSmallPool: Bool = false) {
        guard isActiveVideoRoute, !immersiveFeedSession.isBackedByPlaybackQueue else { return }
        let shouldRefill = forceSmallPool
            ? immersiveFeedSession.entries.count <= 2
            : immersiveFeedSession.shouldRefillRecommendations()
        guard shouldRefill else { return }
        Task { @MainActor in
            await immersiveFeedSession.refillRecommendationsIfNeeded()
            prewarmAdjacentImmersiveCovers()
        }
    }

    func prewarmAdjacentImmersiveCovers() {
        let budget = immersiveFeedSession.reducer.coverResolutionBudget
        guard budget.width > 1, budget.height > 1 else { return }
        let scale = AppWindowMetrics.current?.windowScene?.screen.scale ?? 3
        let requestBox = ImagePipelinePolicy.quantizedRequestBox(
            CGSize(width: budget.width.rounded(), height: budget.height.rounded())
        )
        let candidateIndices = [
            immersiveFeedSession.reducer.nextIndex,
            immersiveFeedSession.reducer.previousIndex,
        ].compactMap { $0 }
        let urls: [URL] = candidateIndices.compactMap { index in
            guard let entry = immersiveFeedSession.entry(at: index) else { return nil }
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
                .scaleFactor(scale),
                .backgroundDecode,
            ]
        ).start()
    }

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
            guard !isPortraitImmersiveStageActive else { return true }
            if commentPresentation.isPresented {
                closeComments()
            }
            userCollapsedImmersiveVideoID = nil
            immersiveDragOffsetBox.y = 0
            player.portraitPureViewEnabled = false
            syncImmersiveFeedSessionForEntry()
            withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
                isPortraitImmersiveStageActive = true
                player.isInlinePortraitImmersiveActive = true
            }
            syncPortraitFullscreenContext()
            triggerImmersiveRefillIfNeeded(forceSmallPool: true)
            return true
        } else {
            guard isPortraitImmersiveStageActive else { return false }
            collapseFromPortraitImmersiveStage()
            return true
        }
    }

    func collapseFromPortraitImmersiveStage() {
        userCollapsedImmersiveVideoID = videoID
        player.portraitPureViewEnabled = false
        immersiveDragOffsetBox.y = 0
        let ownsPlayer: Bool = if let lease = viewModel.playerLease {
            player.isCurrentOwner(lease)
        } else {
            false
        }
        withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
            isPortraitImmersiveStageActive = false
            if ownsPlayer {
                player.isInlinePortraitImmersiveActive = false
            }
        }
        syncPortraitFullscreenContext()
    }

    func collapseToInlineCommentsFromImmersiveStage() {
        userCollapsedImmersiveVideoID = videoID
        player.portraitPureViewEnabled = false
        immersiveDragOffsetBox.y = 0
        suppressCompactScrollWritebackUntil = 0
        inlineScrollOffset = 0
        pageOffsetStore.offsets[0] = 0
        let ownsPlayer: Bool = if let lease = viewModel.playerLease {
            player.isCurrentOwner(lease)
        } else {
            false
        }
        let compact = compactBaseWidth / (16.0 / 9.0)
        let shouldCondense = !isWideLayout && expandedInlineVideoHeight > compact + 1
        withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
            isPortraitImmersiveStageActive = false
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
        var next = immersiveFeedSession.reducer
        let began = next.beginDrag()
        immersiveFeedSession.reducer = next
        if began {
            immersiveDragOffsetBox.y = next.offset
        }
        return began
    }

    func updateImmersivePagingDrag(_ translation: CGFloat) {
        immersiveDragOffsetBox.y = immersiveFeedSession.reducer.dragOffset(for: translation)
    }

    func endImmersivePagingDrag(_ translation: CGFloat, _ predicted: CGFloat) {
        var next = immersiveFeedSession.reducer
        guard let settlement = next.endDrag(
            translation: translation,
            predictedEndTranslation: predicted
        ) else { return }
        motion.settle(normal: .snappy(duration: 0.24)) {
            immersiveFeedSession.reducer = next
            immersiveDragOffsetBox.y = next.offset
        } completion: {
            completeImmersivePagingSettlement(settlement.token)
        }
    }

    func cancelImmersivePagingDrag() {
        var next = immersiveFeedSession.reducer
        guard let settlement = next.cancelDrag() else { return }
        motion.settle(normal: .snappy(duration: 0.2)) {
            immersiveFeedSession.reducer = next
            immersiveDragOffsetBox.y = next.offset
        } completion: {
            completeImmersivePagingSettlement(settlement.token)
        }
    }

    func completeImmersivePagingSettlement(_ token: PortraitPagingToken) {
        let switched = PortraitPagingSettlementDispatcher.complete(
            token: token,
            getReducer: { immersiveFeedSession.reducer },
            setReducer: { immersiveFeedSession.reducer = $0 },
            itemIDAtIndex: { index in
                immersiveFeedSession.entry(at: index)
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
                    activePlaylistTarget = entry.target
                    immersiveDragOffsetBox.y = 0
                }
                activateImmersivePagedEntry(entry)
            }
        )
        if !switched {
            immersiveDragOffsetBox.y = immersiveFeedSession.reducer.offset
        }
    }

    func activateImmersivePagedEntry(_ entry: PortraitImmersiveEntry) {
        if immersiveFeedSession.isBackedByPlaybackQueue, let qid = entry.queueItemID {
            installPlaylistSelectionHandlerIfNeeded()
            if player.jumpToPlaylistItem(id: qid) {
                prewarmAdjacentImmersiveCovers()
                return
            }
        }

        dismissVideoScopedSheetsForInlineSwitch()
        composer.collapse(motion: motion)
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil

        applyActiveInlineTarget(entry.target)
        userCollapsedImmersiveVideoID = nil
        isRouteTransitionSettled = true
        resetCompactInlineScrollToTopForNewVideo()
        syncPortraitFullscreenContext()

        Task { @MainActor in
            await loadImmersivePagedEntry(entry)
            await immersiveFeedSession.refillRecommendationsIfNeeded()
            prewarmAdjacentImmersiveCovers()
        }
    }

    func loadImmersivePagedEntry(_ entry: PortraitImmersiveEntry) async {
        guard isActiveVideoRoute,
              let lease = claimPlayerLeaseIfNeeded(),
              player.isCurrentOwner(lease) else { return }
        _ = await viewModel.load(
            id: entry.target.videoID,
            preferredCid: entry.preferredCid,
            owner: screenOwner,
            lease: lease,
            initialAspectRatioHint: entry.target.preview.aspectRatioHint
        )
        guard isActiveVideoRoute,
              player.isCurrentOwner(lease),
              videoID == entry.target.videoID else { return }
        installPlaylistSelectionHandlerIfNeeded()
        syncInlinePortraitImmersiveBinding()
        syncPortraitFullscreenContext()
        syncImmersiveEpisodeNavigationCallbacks()
        immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
        prewarmAdjacentImmersiveCovers()
    }

    func applyModeDPortraitFullscreenIfNeeded() {
        guard isActiveVideoRoute,
              !player.isFullscreen,
              !player.isFullscreenPresentationActive,
              !commentPresentation.isPresented else { return }

        let shouldPromote = PortraitImmersiveStagePolicy.shouldPromoteAfterMetadataLoad(
            mode: PlayerPlaybackPreferences.portraitVideoMode,
            isWideLayout: isWideLayout,
            usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
            isAlreadyImmersive: isPortraitImmersiveStageActive,
            userCollapsedCurrentVideo: userCollapsedImmersiveVideoID == videoID,
            userHasScrolledInline: abs(inlineScrollOffset) > 4,
            aspectRatio: effectiveInlineAspectRatio,
            isPortraitFallback: metadataPortraitHint || (playerShapeIsCurrent && player.isPortraitContent)
        )
        guard shouldPromote else { return }

        if let aspect = effectiveInlineAspectRatio {
            player.applyAspectRatioHint(aspect)
        } else if !player.portraitPropagation.hasValidVideoGeometry {
            player.isPortraitContent = true
        }
        immersiveDragOffsetBox.y = 0
        syncImmersiveFeedSessionForEntry()
        withAnimation(motion.animation(normal: .spring(duration: 0.3))) {
            isPortraitImmersiveStageActive = true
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
        dismissVideoScopedSheetsForInlineSwitch()
        composer.collapse(motion: motion)
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil

        isRouteTransitionSettled = true
        userCollapsedImmersiveVideoID = nil
        viewModel.initialAspectRatioHint = resolvedTarget.preview.aspectRatioHint
        applyActiveInlineTarget(resolvedTarget)
        resetCompactInlineScrollToTopForNewVideo()
        player.setPlaybackQueue(nil)
        immersiveFeedSession.reset(
            initialTarget: resolvedTarget,
            preferredCid: nil,
            activeQueue: nil
        )
        syncImmersiveViewportReducerMetrics()
        syncPortraitFullscreenContext()

        Task { @MainActor in
            guard isActiveVideoRoute, player.isCurrentOwner(lease) else { return }
            _ = await viewModel.load(
                id: resolvedTarget.videoID,
                preferredCid: nil,
                owner: screenOwner,
                lease: lease,
                initialAspectRatioHint: resolvedTarget.preview.aspectRatioHint
            )
            guard isActiveVideoRoute, player.isCurrentOwner(lease) else { return }
            installPlaylistSelectionHandlerIfNeeded()
            syncInlinePortraitImmersiveBinding()
            syncPortraitFullscreenContext()
            syncImmersiveEpisodeNavigationCallbacks()
            immersiveFeedSession.ingestRelatedVideos(viewModel.relatedVideos)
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

        context.onBackToFeed = {
            if player.isFullscreen { player.exitFullscreen() }
            coordinator.goBack()
        }
        context.onCollapseToDetail = {
            if isPortraitImmersiveStageActive {
                collapseFromPortraitImmersiveStage()
            } else {
                player.requestFullscreenTransition(target: false, source: .button)
            }
        }
        context.onSwipeUpToDetailComments = {
            if isPortraitImmersiveStageActive {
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
                player.requestFullscreenTransition(target: false, source: .button)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(180))
                    guard isActiveVideoRoute, !player.isFullscreen else { return }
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
        context.onCommitFavoriteFolders = { selected in
            await viewModel.applyFavorite(selectedIds: selected)
            syncPortraitFullscreenContext()
        }
        context.onRecordShare = {
            await viewModel.shareVideo()
            syncPortraitFullscreenContext()
        }
        context.makeShareSheetView = {
            let payload: VideoSharePayload = if let loadedInfo = viewModel.matchesLoadedVideo(videoID) ? viewModel.videoInfo : nil {
                VideoSharePayload.from(info: loadedInfo)
            } else {
                VideoSharePayload(
                    bvid: context.bvid,
                    aid: context.aid,
                    title: context.title,
                    uploader: context.upName,
                    avatarURL: context.upAvatarURL,
                    coverURL: activeTarget.preview.coverSource.desktopURL,
                    description: "",
                    durationSeconds: activeTarget.preview.durationSeconds,
                    viewCount: 0,
                    likeCount: context.likeCount,
                    isPortraitCover: activeTarget.preview.isPortraitHint ?? false
                )
            }
            return AnyView(
                VideoShareStudioSheet(payload: payload) {
                    await viewModel.shareVideo()
                    syncPortraitFullscreenContext()
                }
            )
        }
        context.onRequestLogin = {
            coordinator.presentLogin()
        }
        context.makeCommentsSheetView = {
            AnyView(makePortraitFullscreenCommentsSheet())
        }
        if info != nil {
            context.makeDetailsSheetView = {
                AnyView(makePortraitFullscreenDetailsSheet())
            }
        } else {
            context.makeDetailsSheetView = nil
        }
    }

    func makePortraitFullscreenDetailsSheet() -> PortraitFullscreenDetailsSheet {
        let model = viewModel
        let coordinator = coordinator
        return PortraitFullscreenDetailsSheet(
            model: model,
            coordinator: coordinator,
            isRouteActive: { isActiveVideoRoute },
            onCollapseToStandardView: {
                if isPortraitImmersiveStageActive {
                    collapseFromPortraitImmersiveStage()
                } else if player.isFullscreen {
                    player.requestFullscreenTransition(target: false, source: .button)
                }
            },
            onNavigateRoute: { route in
                if player.isFullscreen { player.exitFullscreen() }
                coordinator.navigate(to: route)
            },
            onSelectSeasonEpisode: { ep, season, ownerName in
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

    func offerDownload(_ info: VideoInfo) {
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
        downloadRequestSerial &+= 1
        let serial = downloadRequestSerial
        Task {
            do {
                let qualities = try await DownloadManager.shared.availableQualities(
                    aid: info.aid, cid: cid
                )
                guard !Task.isCancelled,
                      downloadRequestSerial == serial,
                      viewModel.videoInfo?.aid == info.aid,
                      (viewModel.currentCid ?? viewModel.videoInfo?.cid) == cid
                else { return }
                if isMultiPart {
                    let items = BatchDownloadSelectionState.items(from: info)
                    activeSheet = .batchDownload(BatchDownloadPresentation(
                        title: info.title,
                        items: items,
                        qualities: qualities,
                        initialSelectedID: "\(info.bvid)_\(cid)"
                    ))
                } else {
                    activeSheet = .download(DownloadQualityPresentation(
                        info: info, cid: cid, qualities: qualities
                    ))
                }
            } catch {
                guard !Task.isCancelled, downloadRequestSerial == serial else { return }
                viewModel.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    func prepareShareCard(_ info: VideoInfo) {
        guard isActiveVideoRoute else { return }
        activeSheet = .share(VideoSharePayload.from(info: info))
    }

    func startDownload(_ info: VideoInfo, cid: Int, quality: Int) {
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

struct DownloadQualityPresentation: Identifiable {
    let id = UUID()
    let info: VideoInfo
    let cid: Int
    let qualities: [DownloadQualityOption]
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

struct FavoriteFolderSheet: View {
    let aid: Int?
    let onReloadFolders: (@MainActor () async -> [FavFolderListResult.FavFolder])?
    let onConfirm: (Set<Int>) -> Void

    @State private var folders: [FavFolderListResult.FavFolder]
    @State private var selection: Set<Int>
    @State private var folderMetaByID: [Int: FavoriteFolderResult.FavoriteFolder]
    @State private var showCreateFolder = false
    @State private var newFolderTitle = ""
    @State private var newFolderIsPrivate = false
    @State private var isCreatingFolder = false
    @State private var createError: String?
    @Environment(\.dismiss) private var dismiss

    init(
        folders: [FavFolderListResult.FavFolder],
        selection: Set<Int>,
        aid: Int? = nil,
        initialMetadata: [Int: FavoriteFolderResult.FavoriteFolder] = [:],
        onReloadFolders: (@MainActor () async -> [FavFolderListResult.FavFolder])? = nil,
        onConfirm: @escaping (Set<Int>) -> Void
    ) {
        self.aid = aid
        self.onReloadFolders = onReloadFolders
        self.onConfirm = onConfirm
        _folders = State(initialValue: folders)
        _selection = State(initialValue: selection)
        let seedMetadata = initialMetadata.isEmpty
            ? VideoDetailViewModel.lastLoadedFavFolderMetadata
            : initialMetadata
        _folderMetaByID = State(initialValue: seedMetadata)
    }

    private var resolvedAid: Int? {
        if let aid, aid > 0 { return aid }
        if let lastAid = VideoDetailViewModel.lastLoadedFavAid, lastAid > 0 { return lastAid }
        if let currentAid = PlayerViewModel.shared.currentAid, currentAid > 0 { return currentAid }
        return nil
    }

    var body: some View {
        accentedBody.accentContentBoundary()
    }

    private var accentedBody: some View {
        NavigationStack {
            folderListContent
                .navigationTitle("Add to Favorites")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { mainToolbar }
        }
        .appAdaptiveSheet(padSizing: .form)
        .task { await refreshFolderMetadataIfNeeded() }
        .sheet(isPresented: $showCreateFolder) { createFolderSheet }
    }

    private var folderListContent: some View {
        List {
            Section {
                Button {
                    newFolderTitle = ""
                    newFolderIsPrivate = false
                    createError = nil
                    showCreateFolder = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.biliAccent)
                        Text("New Folder…")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.biliAccent)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if folders.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Folders",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Could not load your favorite folders. Check the log for details.")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(folders) { folder in
                        folderRow(folder)
                    }
                }
            }
        }
    }

    private func folderRow(_ folder: FavFolderListResult.FavFolder) -> some View {
        let meta = folderMetaByID[folder.id]
        let isSelected = selection.contains(folder.id)
        return Button {
            if isSelected {
                selection.remove(folder.id)
            } else {
                selection.insert(folder.id)
            }
        } label: {
            HStack(spacing: 12) {
                FolderIconView(size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(folder.title)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if meta?.isPrivate == true {
                            Image(systemName: "lock.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        if meta?.isDefault == true {
                            Text("Default")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.biliAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.biliAccent.opacity(0.14), in: Capsule())
                        }
                    }
                    if let count = folder.mediaCount {
                        Text("\(count) items")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.biliAccent) : AnyShapeStyle(.quaternary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                onConfirm(selection)
                dismiss()
            }
            .fontWeight(.semibold)
        }
    }

    private var createFolderSheet: some View {
        let trimmed = newFolderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return NavigationStack {
            Form {
                Section {
                    TextField("Folder Title", text: $newFolderTitle)
                    Toggle("Private Folder", isOn: $newFolderIsPrivate)
                }
            }
            .navigationTitle("New Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showCreateFolder = false }
                        .disabled(isCreatingFolder)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreatingFolder {
                        ProgressView()
                    } else {
                        Button("Create") {
                            Task { await createFolderAndSelect(title: trimmed, isPrivate: newFolderIsPrivate) }
                        }
                        .fontWeight(.semibold)
                        .disabled(trimmed.isEmpty)
                    }
                }
            }
            .alert(
                "Operation Failed",
                isPresented: Binding(
                    get: { createError != nil },
                    set: { if !$0 { createError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(createError ?? "")
            }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(padSizing: .form)
        .interactiveDismissDisabled(isCreatingFolder)
    }

    private func refreshFolderMetadataIfNeeded() async {
        let needsMetadata = folderMetaByID.isEmpty
            || folders.contains { folderMetaByID[$0.id] == nil }
        guard needsMetadata else { return }
        if let fetched = await fetchFolderMetadata() {
            folderMetaByID = fetched
            VideoDetailViewModel.lastLoadedFavFolderMetadata = fetched
        }
    }

    private func fetchFolderMetadata() async -> [Int: FavoriteFolderResult.FavoriteFolder]? {
        guard let mid = AuthManager.shared.dedeUserID.flatMap(Int.init), mid > 0 else { return nil }
        guard let list = try? await UserAPI.getFavorites(mid: mid).list else { return nil }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    private func createFolderAndSelect(title: String, isPrivate: Bool) async {
        guard !title.isEmpty, !isCreatingFolder else { return }
        isCreatingFolder = true
        createError = nil
        let previousIDs = Set(folders.map(\.id))
        defer { isCreatingFolder = false }

        do {
            try await UserAPI.createFavoriteFolder(title: title, isPrivate: isPrivate)
            let refreshed: [FavFolderListResult.FavFolder]
            let latestMeta: [Int: FavoriteFolderResult.FavoriteFolder]?
            if let onReloadFolders {
                async let metaTask = fetchFolderMetadata()
                refreshed = await onReloadFolders()
                latestMeta = await metaTask
            } else if let targetAid = resolvedAid {
                async let metaTask = fetchFolderMetadata()
                refreshed = try await VideoAPI.getFavFolders(aid: targetAid)
                latestMeta = await metaTask
            } else {
                latestMeta = await fetchFolderMetadata()
                if let meta = latestMeta {
                    refreshed = meta.values
                        .sorted { $0.id < $1.id }
                        .map {
                            FavFolderListResult.FavFolder(
                                id: $0.id,
                                title: $0.title,
                                mediaCount: $0.mediaCount,
                                favState: 0
                            )
                        }
                } else {
                    refreshed = folders
                }
            }
            if let latestMeta {
                folderMetaByID = latestMeta
                VideoDetailViewModel.lastLoadedFavFolderMetadata = latestMeta
            }
            folders = refreshed
            let createdFolder = refreshed.first(where: { !previousIDs.contains($0.id) && $0.title == title })
                ?? refreshed.first(where: { !previousIDs.contains($0.id) })
                ?? refreshed.first(where: { $0.title == title })
            if let createdFolder {
                selection.insert(createdFolder.id)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showCreateFolder = false
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            createError = error.localizedDescription
        }
    }
}

struct DownloadQualitySheet: View {
    let qualities: [DownloadQualityOption]
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        accentedBody.accentContentBoundary()
    }

    @ViewBuilder private var accentedBody: some View {
        NavigationStack {
            List {
                ForEach(qualities, id: \.code) { quality in
                    Button {
                        onSelect(quality.code)
                    } label: {
                        HStack {
                            Text(quality.label)
                            Spacer()
                            if let bytes = quality.estimatedBytes {
                                Text(DownloadStoragePolicy.byteLabel(bytes))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Download Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct VideoReportSheet: View {
    let aid: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        accentedBody.accentContentBoundary()
    }

    @ViewBuilder private var accentedBody: some View {
        NavigationStack {
            AuthedBiliWebView(url: URL(string: "https://www.bilibili.com/appeal/?avid=\(aid)")!)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Report Video")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .appAdaptiveSheet(compactDetents: [.large], padSizing: .page)
    }
}

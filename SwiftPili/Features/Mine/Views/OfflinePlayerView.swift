import SwiftData
import SwiftUI
import UIKit

struct OfflinePlayerView: View {
    @AppMotion private var motion
    let pagingContext: OfflinePortraitPagingContext
    @Query private var downloadedItems: [DownloadedVideo]
    @State private var ownerLease: PlayerOwnerLease?
    @State private var presentationScreenID = UUID()
    @State private var routePosition: PlayerRoutePosition?
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var pagingReducer: PortraitPagingReducer
    @State private var dragOffsetBox = PortraitDragOffsetBox()
    @State private var pagingCoordinator = PlayerVerticalPagingCoordinator()
    @State private var assetValid = true
    @State private var inlineContainerSize: CGSize = .zero
    @State private var immersiveViewportSize: CGSize = WindowMetricsFallback.currentBounds.size
    @State private var owner: String
    @State private var containerWidth: CGFloat = WindowMetricsFallback.currentWidth
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var danmakuEnabled = false
    @State private var offlineHasDanmaku = false
    @State private var isPortraitImmersiveStageActive: Bool
    @State private var userCollapsedImmersiveDownloadID: String?
    @State private var frozenDepartureImmersiveActive: Bool?
    @State private var originalBangumiResolveTask: Task<Void, Never>?
    private var player: PlayerViewModel { .shared }
    private var isActiveOfflineRoute: Bool {
        coordinator.isActivePlayerRoute(.offline(pagingContext), position: routePosition)
    }
    private var showsInRouteOfflineImmersive: Bool {
        !isSplitLayout && isActiveOfflineRoute && assetValid && item != nil && isPortraitImmersiveStageActive
    }
    private var rendersFullBleedOfflineImmersive: Bool {
        guard !isSplitLayout, assetValid, item != nil else { return false }
        if isActiveOfflineRoute {
            return isPortraitImmersiveStageActive
        }
        return frozenDepartureImmersiveActive ?? isPortraitImmersiveStageActive
    }
    private var offlineImmersiveStageSize: CGSize {
        if immersiveViewportSize.width > 1, immersiveViewportSize.height > 1 {
            return immersiveViewportSize
        }
        return WindowMetricsFallback.currentBounds.size
    }
    private var presentationContext: PlayerScreenPresentationContext? {
        guard isActiveOfflineRoute, assetValid, let asset = currentAsset else { return nil }
        return player.presentationContext(
            screenID: presentationScreenID, lease: ownerLease,
            route: .offline(pagingContext), position: routePosition, source: .offline(asset)
        )
    }
    private var playerPageNavigation: PlayerPageNavigationActions {
        .init(
            onBack: { coordinator.goBack() },
            onHome: { coordinator.goHome() },
            onDownload: nil,
            onReport: nil,
            pageOwnsInlineNavigation: true
        )
    }
    private var hasInlineExitChrome: Bool {
        guard isActiveOfflineRoute, item != nil, assetValid else { return false }
        return PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
            player: player,
            lease: ownerLease,
            expectedMode: .offline
        )
    }
    private var currentAsset: OfflinePlaybackAsset? {
        guard let item else { return nil }
        return OfflinePlaybackAsset(
            videoURL: item.videoFileURL, audioURL: item.audioFileURL,
            aid: item.aid, cid: item.cid, quality: item.qualityCode, codecs: item.codecs,
            durationSeconds: item.durationSeconds, title: item.title,
            artist: displayOwnerName(for: item),
            cover: item.coverURL.isEmpty ? nil : item.coverURL
        )
    }
    private var playerShapeIsCurrent: Bool {
        guard let asset = currentAsset else { return false }
        return player.isCurrentPresentationSource(lease: ownerLease, source: .offline(asset))
    }
    private var resolvedOfflineAspectRatio: CGFloat? {
        let fallback = item?.aspectRatioHint ?? currentRouteItem.preview.aspectRatioHint
        if playerShapeIsCurrent {
            return DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) ?? fallback
        }
        return fallback
    }
    private var resolvedOfflineAspectRatioKey: Int? {
        resolvedOfflineAspectRatio.map { Int(($0 * 100).rounded()) }
    }
    private var isSplitLayout: Bool {
        let referenceSize = (inlineContainerSize.width > 0 && inlineContainerSize.height > 0)
            ? inlineContainerSize
            : WindowMetricsFallback.currentSize
        return DetailSplitPolicy.usesSplit(
            isRegularWidth: horizontalSizeClass == .regular,
            supportsPadSplit: DeviceCapability.supportsPadDetailSplit,
            containerSize: referenceSize
        )
    }
    private var pageIsPortraitContent: Bool {
        guard DeviceCapability.usesCompactPortraitVideoFraming else { return false }
        return DetailPlayerGeometry.isPortraitAspect(
            resolvedOfflineAspectRatio,
            fallback: (playerShapeIsCurrent && player.isPortraitContent)
                || (currentRouteItem.preview.isPortraitHint ?? false)
        )
    }
    private struct OfflinePortraitContextFingerprint: Equatable {
        let lease: PlayerOwnerLease?
        let isActiveRoute: Bool
        let isInRouteImmersive: Bool
        let downloadID: String
        let title: String?
        let ownerName: String?
    }
    private var offlinePortraitContextFingerprint: OfflinePortraitContextFingerprint {
        OfflinePortraitContextFingerprint(
            lease: ownerLease,
            isActiveRoute: isActiveOfflineRoute,
            isInRouteImmersive: showsInRouteOfflineImmersive,
            downloadID: currentRouteItem.downloadID,
            title: item?.title,
            ownerName: item?.ownerName
        )
    }
    private var pageWidth: CGFloat {
        containerWidth > 0 ? containerWidth : WindowMetricsFallback.currentWidth
    }
    init(pagingContext: OfflinePortraitPagingContext, routePosition: PlayerRoutePosition? = nil) {
        self.pagingContext = pagingContext
        _routePosition = State(initialValue: routePosition)
        _owner = State(initialValue: "offline-pager-\(UUID().uuidString)")
        _pagingReducer = State(initialValue: PortraitPagingReducer(
            itemCount: pagingContext.items.count,
            initialIndex: pagingContext.initialIndex
        ))
        let initialItem = pagingContext.items[
            pagingContext.items.indices.contains(pagingContext.initialIndex) ? pagingContext.initialIndex : 0
        ]
        let initialImmersive = PortraitImmersiveStagePolicy.shouldEnterOnInitialOpen(
            mode: PlayerPlaybackPreferences.portraitVideoMode,
            isWideLayout: false,
            usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
            aspectRatio: initialItem.preview.aspectRatioHint,
            isPortraitFallback: initialItem.preview.isPortraitHint ?? false
        )
        _isPortraitImmersiveStageActive = State(initialValue: initialImmersive)
    }
    private struct OfflineQueueSyncFingerprint: Equatable {
        let itemIDs: [String]
        let currentIndex: Int
        let currentItemID: String?
    }
    private var activeOfflineQueue: PlaybackQueueContext? {
        guard let queue = player.playbackQueue,
              queue.isOfflineQueue,
              !queue.isEmpty else { return nil }
        if let ownerLease, !player.isCurrentOwner(ownerLease) {
            return nil
        }
        guard ownerLease != nil else { return nil }
        return queue
    }
    private var offlineQueueSyncFingerprint: OfflineQueueSyncFingerprint? {
        guard let queue = activeOfflineQueue else { return nil }
        return OfflineQueueSyncFingerprint(
            itemIDs: queue.items.map { $0.offlinePayload?.downloadID ?? $0.id },
            currentIndex: queue.currentIndex,
            currentItemID: queue.currentItem?.offlinePayload?.downloadID ?? queue.currentItem?.id
        )
    }
    private var currentOrderOption: OfflinePlaylistOrderOption {
        OfflinePlaylistOrderOption.current(
            playbackOrder: player.playbackOrder,
            playlistOrderMode: activeOfflineQueue?.playlistOrderMode ?? PlaylistOrderMode.loadPreferred()
        )
    }
    private var effectivePagingItems: [OfflinePortraitPagingItem] {
        guard let queue = activeOfflineQueue else { return pagingContext.items }
        let byID = Dictionary(uniqueKeysWithValues: pagingContext.items.map { ($0.downloadID, $0) })
        let mapped = queue.items.map { queueItem -> OfflinePortraitPagingItem in
            let downloadID = queueItem.offlinePayload?.downloadID ?? queueItem.id
            if let existing = byID[downloadID] {
                return existing
            }
            let durationSeconds = queueItem.offlinePayload?.durationSeconds
                ?? queueItem.duration.map { max(0, Int($0.rounded())) }
                ?? 0
            return OfflinePortraitPagingItem(
                downloadID: downloadID,
                preview: PortraitPagingPreview(
                    title: queueItem.title,
                    coverURL: queueItem.coverURL ?? "",
                    ownerName: queueItem.artist,
                    durationSeconds: durationSeconds,
                    isPortraitHint: queueItem.isPortraitHint,
                    aspectRatioHint: queueItem.aspectRatioHint
                )
            )
        }
        return mapped.isEmpty ? pagingContext.items : mapped
    }
    private var currentRouteItem: OfflinePortraitPagingItem {
        let items = effectivePagingItems
        if let activeID = activeOfflineQueue?.currentItem?.offlinePayload?.downloadID
            ?? activeOfflineQueue?.currentItem?.id,
           let match = items.first(where: { $0.downloadID == activeID }) {
            return match
        }
        let idx = items.indices.contains(pagingReducer.currentIndex) ? pagingReducer.currentIndex : 0
        return items.indices.contains(idx) ? items[idx] : pagingContext.items[0]
    }
    private var item: DownloadedVideo? {
        downloadedItems.first { $0.id == currentRouteItem.downloadID }
    }
    private func displayOwnerName(for video: DownloadedVideo) -> String {
        if video.resolvedIsBangumi,
           let seasonTitle = video.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !seasonTitle.isEmpty {
            return seasonTitle
        }
        return video.ownerName
    }
    private func validatedItem(for downloadID: String) -> DownloadedVideo? {
        guard let candidate = downloadedItems.first(where: { $0.id == downloadID }),
              candidate.filesExist
        else { return nil }
        return candidate
    }
    private var pagingSink: PlayerVerticalPagingCoordinator? {
        guard pagingNeighboursReachable else { return nil }
        pagingCoordinator.install(.init(
            canPagePrevious: { pagingReducer.previousIndex != nil },
            begin: beginPagingDrag,
            change: updatePagingDrag,
            end: endPagingDrag,
            cancel: cancelPagingDrag
        ))
        return pagingCoordinator
    }
    @discardableResult
    private func activateCurrent() -> Bool {
        activateDownload(id: currentRouteItem.downloadID)
    }
    @discardableResult
    private func activateDownload(id downloadID: String) -> Bool {
        guard isActiveOfflineRoute, let ownerLease, player.isCurrentOwner(ownerLease) else { return false }
        guard let item = validatedItem(for: downloadID)
        else {
            assetValid = false
            return false
        }
        assetValid = true
        let previewHint = effectivePagingItems.first(where: { $0.downloadID == downloadID })?.preview.aspectRatioHint
        let opened = player.playOffline(
            videoURL: item.videoFileURL,
            audioURL: item.audioFileURL,
            aid: item.aid,
            cid: item.cid,
            quality: item.qualityCode,
            codecs: item.codecs,
            durationSeconds: item.durationSeconds,
            title: item.title,
            artist: displayOwnerName(for: item),
            cover: item.coverURL.isEmpty ? nil : item.coverURL,
            resumeAt: TimeInterval(item.resumePositionSeconds),
            aspectRatioHint: item.aspectRatioHint ?? previewHint,
            lease: ownerLease
        )
        if !opened {
            assetValid = false
        } else {
            PlayerHapticsManager.shared.loadOfficialTrackIfAvailable(
                urlString: nil,
                aid: nil,
                cid: nil
            )
            PlayerHapticsManager.shared.syncPlaybackState(player: player)
            syncOfflineInlinePortraitImmersiveBinding()
            syncOfflinePortraitFullscreenContext()
            syncOfflineEpisodeNavigationCallbacks()
            applyModeDPortraitFullscreenIfNeeded()
        }
        return opened
    }
    private func installOrReuseOfflineQueue() {
        guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else { return }
        if OfflinePlaybackQueuePolicy.canReuseExistingQueue(player.playbackQueue, for: pagingContext) {
            player.liveQueueNavigationHandler = nil
            bindOfflineQueueSelectionHandler()
            player.syncPlaybackQueueCallbacks()
            syncReducerToActiveQueue()
            return
        }
        let validVideos = pagingContext.items.compactMap { validatedItem(for: $0.downloadID) }
        guard let queue = OfflinePlaybackQueuePolicy.makeQueueContext(
            pagingContext: pagingContext,
            validVideos: validVideos,
            selectedDownloadID: currentRouteItem.downloadID,
            orderMode: PlaylistOrderMode.loadPreferred()
        ) else {
            return
        }
        player.setPlaybackQueue(queue, liveNavigationHandler: nil)
        bindOfflineQueueSelectionHandler()
        syncReducerToActiveQueue()
    }
    private func bindOfflineQueueSelectionHandler() {
        guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else { return }
        player.liveQueueItemSelectionHandler = { selectedItem in
            handleOfflineQueueItemSelection(selectedItem)
        }
    }
    private func unbindOfflineQueueViewClosuresIfOwned() {
        guard let lease = ownerLease, player.isCurrentOwner(lease) else { return }
        player.liveQueueNavigationHandler = nil
        player.liveQueueItemSelectionHandler = nil
    }
    private func handleOfflineQueueItemSelection(_ selectedItem: PlaybackQueueItem) -> Bool {
        guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else {
            return false
        }
        let targetID = selectedItem.offlinePayload?.downloadID ?? selectedItem.id
        syncReducerToActiveQueue(preferredDownloadID: targetID)
        dragOffsetBox.y = 0
        player.portraitPureViewEnabled = false
        userCollapsedImmersiveDownloadID = nil
        return activateDownload(id: targetID)
    }
    private func syncReducerToActiveQueue(preferredDownloadID: String? = nil) {
        let items = effectivePagingItems
        guard !items.isEmpty else { return }
        let targetID = preferredDownloadID
            ?? activeOfflineQueue?.currentItem?.offlinePayload?.downloadID
            ?? activeOfflineQueue?.currentItem?.id
        let targetIndex = targetID.flatMap { id in
            items.firstIndex(where: { $0.downloadID == id })
        } ?? min(pagingReducer.currentIndex, items.count - 1)
        var next = pagingReducer
        next.syncItems(count: items.count, currentIndex: targetIndex)
        if next != pagingReducer {
            pagingReducer = next
        }
    }
    private func syncMiniPlayerOriginIfDepartingToMiniPlayer() {
        guard let lease = ownerLease,
              player.miniPlayer.activeSession?.ownerLease == lease,
              let queue = player.playbackQueue,
              queue.isOfflineQueue,
              let activeItem = queue.currentItem,
              let payload = activeItem.offlinePayload else {
            return
        }
        let updatedContext = OfflinePlaybackQueuePolicy.pagingContext(
            forQueue: queue,
            activeItem: activeItem,
            payload: payload,
            fallbackRoute: player.miniPlayer.activeSession?.originRoute
        )
        InAppMiniPlayerState.shared.updateActiveSession(
            matching: lease,
            title: activeItem.title,
            coverURL: activeItem.coverURL,
            originRoute: .offlinePager(updatedContext, zoom: .none),
            originScreenRoute: .offline(updatedContext),
            isPortrait: pageIsPortraitContent
        )
    }
    private func handleSelectOrderOption(_ option: OfflinePlaylistOrderOption) {
        if let mode = option.playlistOrderMode {
            player.playbackOrder = .playNext
            player.setPlaylistOrderMode(mode)
        } else {
            player.playbackOrder = .loopOne
        }
    }
    private func releaseOwnerLease() {
        originalBangumiResolveTask?.cancel()
        originalBangumiResolveTask = nil
        unbindOfflineQueueViewClosuresIfOwned()
        clearOfflineEpisodeNavigationCallbacksIfOwned()
        clearOfflineInlinePortraitImmersiveBindingIfOwned()
        clearOfflinePortraitFullscreenContextIfOwned()
        guard let ownerLease else { return }
        guard player.endOwnerPlayback(lease: ownerLease) == .ownershipEnded else { return }
        PlayerHapticsManager.shared.stopAllVideoHaptics()
        player.unregisterOfflineDanmakuDirectory(for: currentAsset)
        self.ownerLease = nil
    }

    private func nextValidOfflinePageIndex(stepping offset: Int) -> Int? {
        guard offset != 0 else { return nil }
        let items = effectivePagingItems
        var candidate = pagingReducer.currentIndex + offset
        while items.indices.contains(candidate) {
            if validatedItem(for: items[candidate].downloadID) != nil {
                return candidate
            }
            candidate += offset
        }
        return nil
    }

    private func stepOfflinePage(by offset: Int) {
        guard isActiveOfflineRoute,
              let lease = ownerLease,
              player.isCurrentOwner(lease),
              player.playbackQueue == nil,
              let targetIndex = nextValidOfflinePageIndex(stepping: offset) else {
            return
        }
        var next = pagingReducer
        next.syncItems(count: effectivePagingItems.count, currentIndex: targetIndex)
        pagingReducer = next
        dragOffsetBox.y = 0
        player.portraitPureViewEnabled = false
        userCollapsedImmersiveDownloadID = nil
        _ = activateCurrent()
    }

    private func syncOfflineEpisodeNavigationCallbacks() {
        guard isActiveOfflineRoute,
              let lease = ownerLease,
              player.isCurrentOwner(lease),
              player.playbackQueue == nil else {
            return
        }
        player.onPreviousEpisode = nextValidOfflinePageIndex(stepping: -1) != nil
            ? { stepOfflinePage(by: -1) }
            : nil
        player.onNextEpisode = nextValidOfflinePageIndex(stepping: 1) != nil
            ? { stepOfflinePage(by: 1) }
            : nil
    }

    private func clearOfflineEpisodeNavigationCallbacksIfOwned() {
        guard let lease = ownerLease,
              player.isCurrentOwner(lease),
              player.playbackQueue == nil else {
            return
        }
        player.onPreviousEpisode = nil
        player.onNextEpisode = nil
    }

    private func syncOfflineInlinePortraitImmersiveBinding() {
        guard isActiveOfflineRoute,
              let lease = ownerLease,
              player.isCurrentOwner(lease) else { return }
        let active = showsInRouteOfflineImmersive
        if player.isInlinePortraitImmersiveActive != active {
            player.isInlinePortraitImmersiveActive = active
        }
        player.onRequestInlinePortraitImmersive = { target in
            handleOfflineInlinePortraitImmersiveRequest(target)
        }
    }

    private func clearOfflineInlinePortraitImmersiveBindingIfOwned() {
        guard let lease = ownerLease,
              player.isCurrentOwner(lease) else { return }
        player.isInlinePortraitImmersiveActive = false
        player.onRequestInlinePortraitImmersive = nil
    }

    @discardableResult
    private func handleOfflineInlinePortraitImmersiveRequest(_ target: Bool) -> Bool {
        guard isActiveOfflineRoute,
              !isSplitLayout,
              DeviceCapability.usesCompactPortraitVideoFraming,
              assetValid,
              item != nil else { return false }
        if target {
            guard !isPortraitImmersiveStageActive else { return true }
            userCollapsedImmersiveDownloadID = nil
            dragOffsetBox.y = 0
            player.portraitPureViewEnabled = false
            withAnimation(motion.animation(normal: .spring(duration: 0.32, bounce: 0.04))) {
                isPortraitImmersiveStageActive = true
                player.isInlinePortraitImmersiveActive = true
            }
            syncOfflinePortraitFullscreenContext()
            return true
        } else {
            guard isPortraitImmersiveStageActive else { return false }
            collapseFromOfflinePortraitImmersiveStage()
            return true
        }
    }

    private func collapseFromOfflinePortraitImmersiveStage() {
        userCollapsedImmersiveDownloadID = currentRouteItem.downloadID
        player.portraitPureViewEnabled = false
        dragOffsetBox.y = 0
        let ownsPlayer: Bool = if let lease = ownerLease {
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
        syncOfflinePortraitFullscreenContext()
    }

    private func syncOfflinePortraitFullscreenContext() {
        guard isActiveOfflineRoute,
              let lease = ownerLease,
              player.isCurrentOwner(lease),
              let item else { return }
        let context: PlayerPortraitFullscreenContext
        if let existing = player.portraitFullscreenContext, existing.ownerLease == lease {
            context = existing
        } else {
            context = PlayerPortraitFullscreenContext(ownerLease: lease)
            player.portraitFullscreenContext = context
        }
        context.title = item.title
        context.upName = displayOwnerName(for: item)
        context.isInRouteImmersiveStage = showsInRouteOfflineImmersive
        context.summaryBadgeText = nil
        context.descriptionPreview = nil
        let sizeText = item.fileSizeBytes > 0
            ? ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file)
            : ""
        let summaryParts = [item.qualityLabel, sizeText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        context.statsSummary = summaryParts.isEmpty ? nil : summaryParts.joined(separator: "  ")
        context.hasExpandableDetails = false
        context.makeDetailsSheetView = nil
        context.onBackToFeed = {
            if player.isFullscreen { player.exitFullscreen() }
            coordinator.goBack()
        }
        context.onCollapseToDetail = {
            if isPortraitImmersiveStageActive {
                collapseFromOfflinePortraitImmersiveStage()
            } else {
                player.requestFullscreenTransition(target: false, source: .button)
            }
        }
    }

    private func clearOfflinePortraitFullscreenContextIfOwned() {
        guard let lease = ownerLease,
              player.portraitFullscreenContext?.ownerLease == lease else { return }
        player.portraitFullscreenContext = nil
    }

    private func applyModeDPortraitFullscreenIfNeeded() {
        guard isActiveOfflineRoute,
              assetValid,
              item != nil,
              !player.isFullscreen,
              !player.isFullscreenPresentationActive else { return }

        let shouldPromote = PortraitImmersiveStagePolicy.shouldPromoteAfterMetadataLoad(
            mode: PlayerPlaybackPreferences.portraitVideoMode,
            isWideLayout: isSplitLayout,
            usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
            isAlreadyImmersive: isPortraitImmersiveStageActive,
            userCollapsedCurrentVideo: userCollapsedImmersiveDownloadID == currentRouteItem.downloadID,
            userHasScrolledInline: false,
            aspectRatio: resolvedOfflineAspectRatio,
            isPortraitFallback: pageIsPortraitContent
        )
        guard shouldPromote else { return }

        if let aspect = resolvedOfflineAspectRatio {
            player.applyAspectRatioHint(aspect)
        } else if !player.portraitPropagation.hasValidVideoGeometry {
            player.isPortraitContent = true
        }
        dragOffsetBox.y = 0
        withAnimation(motion.animation(normal: .spring(duration: 0.3))) {
            isPortraitImmersiveStageActive = true
            if let lease = ownerLease, player.isCurrentOwner(lease) {
                player.isInlinePortraitImmersiveActive = true
            }
        }
        syncOfflineInlinePortraitImmersiveBinding()
        syncOfflinePortraitFullscreenContext()
    }

    private var playerMountsNativeDanmaku: Bool {
        guard let ownerLease else { return false }
        return PlayerDanmakuMountPolicy.shouldMount(
            mode: player.mode,
            source: player.currentURL,
            isOwner: player.isCurrentOwner(ownerLease),
            hasSurfaceLease: player.surfaceLease(matching: ownerLease, role: .inline) != nil,
            enabled: danmakuEnabled,
            hasOfflineDanmaku: player.hasRegisteredOfflineDanmaku
        )
    }

    private func startSessionIfNeeded() {
        guard isActiveOfflineRoute else { return }
        guard let asset = currentAsset,
              validatedItem(for: currentRouteItem.downloadID) != nil else {
            invalidateCurrentAsset()
            return
        }
        if player.isAlreadyLivePresentation(lease: ownerLease, source: .offline(asset)) {
            installOrReuseOfflineQueue()
            syncOfflineInlinePortraitImmersiveBinding()
            syncOfflinePortraitFullscreenContext()
            syncOfflineEpisodeNavigationCallbacks()
            applyModeDPortraitFullscreenIfNeeded()
            return
        }
        player.endForeignOwnerForRouteActivation(incomingOwner: owner)
        if let ownerLease, !player.isCurrentOwner(ownerLease) { self.ownerLease = nil }
        if ownerLease == nil { ownerLease = player.claimOwnerLease(owner: owner) }
        installOrReuseOfflineQueue()
        if !activateCurrent() { releaseOwnerLease() }
    }

    private func invalidateCurrentAsset() {
        if let ownerLease { player.retirePresentation(screenID: presentationScreenID, lease: ownerLease) }
        releaseOwnerLease()
        assetValid = false
    }

    private var pagingNeighboursReachable: Bool {
        PortraitPagingPolicy.allowsVerticalPaging(
            on: .offlinePlayback,
            isImmersiveStage: showsInRouteOfflineImmersive,
            itemCount: effectivePagingItems.count
        ) && isActiveOfflineRoute && !player.isFullscreenPresentationActive
    }

    private var hostOwnsInlineSurface: Bool {
        PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: ownerLease)
    }

    private func updateImmersiveViewportSize(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
        if DeviceCapability.supportsOrientationLock, player.isFullscreenPresentationActive { return }
        let rounded = CGSize(width: size.width.rounded(), height: size.height.rounded())
        if immersiveViewportSize != rounded {
            immersiveViewportSize = rounded
        }
        pagingReducer.updateContainerHeight(rounded.height)
        pagingReducer.noteCoverResolution(width: rounded.width, height: rounded.height)
        if dragOffsetBox.y != pagingReducer.offset {
            dragOffsetBox.y = pagingReducer.offset
        }
    }

    private func beginPagingDrag() -> Bool {
        guard pagingNeighboursReachable else { return false }
        let stageSize = offlineImmersiveStageSize
        pagingReducer.updateContainerHeight(stageSize.height)
        pagingReducer.noteCoverResolution(width: stageSize.width, height: stageSize.height)
        let began = pagingReducer.beginDrag()
        if began { dragOffsetBox.y = pagingReducer.offset }
        return began
    }

    private func updatePagingDrag(_ translation: CGFloat) {
        dragOffsetBox.y = pagingReducer.dragOffset(for: translation)
    }

    private func endPagingDrag(_ translation: CGFloat, _ predicted: CGFloat) {
        var next = pagingReducer
        guard let settlement = next.endDrag(
            translation: translation,
            predictedEndTranslation: predicted
        ) else { return }
        motion.settle(normal: .snappy(duration: 0.24)) {
            pagingReducer = next
            dragOffsetBox.y = next.offset
        } completion: {
            completePagingSettlement(settlement.token)
        }
    }

    private func cancelPagingDrag() {
        var next = pagingReducer
        guard let settlement = next.cancelDrag() else { return }
        motion.settle(normal: .snappy(duration: 0.2)) {
            pagingReducer = next
            dragOffsetBox.y = next.offset
        } completion: {
            completePagingSettlement(settlement.token)
        }
    }

    private func completePagingSettlement(_ token: PortraitPagingToken) {
        let items = effectivePagingItems
        let switched = PortraitPagingSettlementDispatcher.complete(
            token: token,
            getReducer: { pagingReducer },
            setReducer: { pagingReducer = $0 },
            itemIDAtIndex: { index in
                items.indices.contains(index) ? items[index].downloadID : nil
            },
            handoff: {
                guard isActiveOfflineRoute, let settlement = pagingReducer.settlement(for: token),
                      case .switchPage(let targetIndex) = settlement.kind,
                      items.indices.contains(targetIndex),
                      let ownerLease,
                      validatedItem(for: items[targetIndex].downloadID) != nil
                else { return false }
                return player.beginPortraitPagingHandoff(lease: ownerLease)
            },
            activate: { _, targetDownloadID in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.portraitPureViewEnabled = false
                userCollapsedImmersiveDownloadID = nil
                dragOffsetBox.y = 0
                if activeOfflineQueue != nil {
                    _ = player.jumpToPlaylistItem(id: targetDownloadID)
                } else {
                    _ = activateDownload(id: targetDownloadID)
                }
            }
        )
        if !switched {
            dragOffsetBox.y = pagingReducer.offset
        }
    }

    private var pagingNeighbourPreviews: some View {
        let stageSize = offlineImmersiveStageSize
        let containerHeight = pagingReducer.containerHeight > 0
            ? pagingReducer.containerHeight
            : stageSize.height
        return ZStack {
            if pagingNeighboursReachable {
                if let previous = pagingReducer.previousIndex {
                    neighbourPreview(index: previous, pageSize: stageSize)
                        .modifier(PortraitDragOffset(
                            box: dragOffsetBox, base: -containerHeight
                        ))
                }
                if let next = pagingReducer.nextIndex {
                    neighbourPreview(index: next, pageSize: stageSize)
                        .modifier(PortraitDragOffset(
                            box: dragOffsetBox, base: containerHeight
                        ))
                }
            }
        }
        .frame(width: stageSize.width, height: stageSize.height)
        .clipped()
        .allowsHitTesting(false)
    }

    private func openOriginalAction(for item: DownloadedVideo) -> (() -> Void)? {
        guard let destination = OfflineOriginalVideoDestination.resolve(for: item) else {
            return nil
        }
        return {
            player.unregisterOfflineDanmakuDirectory(for: currentAsset)
            switch destination {
            case .video(let target):
                coordinator.navigate(to: .videoDetail(target))
            case .bangumiSeason(let seasonId):
                coordinator.navigate(to: .bangumiDetail(seasonId, zoom: .none))
            case .bangumiEpisode(let epId):
                openBangumiByEpisodeID(epId)
            }
        }
    }

    private func openBangumiByEpisodeID(_ epId: Int) {
        originalBangumiResolveTask?.cancel()
        originalBangumiResolveTask = Task {
            let endpoint = BiliEndpoint(
                path: "/pgc/view/web/season",
                params: ["ep_id": String(epId)]
            )
            if let season = try? await BiliAPIClient.shared.request(
                endpoint,
                type: PGCSeasonInfo.self
            ),
               !Task.isCancelled,
               let seasonId = season.seasonId,
               seasonId > 0 {
                coordinator.navigate(to: .bangumiDetail(seasonId, zoom: .none))
                return
            }
            guard !Task.isCancelled else { return }
            if let url = URL(string: "https://www.bilibili.com/bangumi/play/ep\(epId)") {
                coordinator.navigate(to: .inAppWeb(url))
            }
        }
    }

    @ViewBuilder
    private func neighbourPreview(index: Int, pageSize: CGSize) -> some View {
        let items = effectivePagingItems
        if items.indices.contains(index) {
            let routeItem = items[index]
            PortraitPagerCoverBackdrop(
                coverSource: routeItem.preview.coverSource,
                title: routeItem.preview.title,
                ownerName: routeItem.preview.ownerName,
                pageSize: pageSize,
                resolutionBudget: pagingReducer.coverResolutionBudget
            )
        } else {
            Color.clear
        }
    }
}
extension OfflinePlayerView {
    @ViewBuilder
    private func offlinePlayerSlot(
        item: DownloadedVideo,
        size: CGSize,
        cornerRadius: CGFloat,
        isImmersiveStage: Bool
    ) -> some View {
        ZStack(alignment: .topLeading) {
            if isActiveOfflineRoute {
                if hostOwnsInlineSurface {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.black)
                        .frame(width: size.width, height: size.height)
                } else {
                    PlayerView(
                        owner: owner,
                        surfaceRole: .inline,
                        verticalPagingGestureSink: pagingSink,
                        pageNavigationActions: playerPageNavigation,
                        inlineViewportSize: size,
                        inlineCornerRadius: cornerRadius,
                        isInlinePortraitImmersive: isImmersiveStage,
                        screenLease: ownerLease,
                        placeholderCoverURL: item.coverURL
                    )
                    .frame(width: size.width, height: size.height)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                        guard !player.isFullscreenPresentationActive, hasInlineExitChrome else {
                            return
                        }
                        player.refreshInlineVideoRect()
                    }

                    if !player.isFullscreenPresentationActive,
                       danmakuEnabled,
                       offlineHasDanmaku,
                       playerShapeIsCurrent,
                       !playerMountsNativeDanmaku {
                        OfflineDanmakuOverlay(
                            player: player,
                            folderURL: item.folderURL,
                            cid: item.cid
                        )
                        .frame(width: size.width, height: size.height)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: cornerRadius,
                                style: .continuous
                            )
                        )
                        .allowsHitTesting(false)
                    }
                }
            } else {
                RouteActivationPlaceholderView(
                    still: player.outgoingRouteStill(for: owner),
                    coverURL: item.coverURL,
                    height: size.height,
                    cornerRadius: cornerRadius
                )
                .frame(width: size.width, height: size.height)
            }

            if !isImmersiveStage {
                PlayerDetailInlineNavigationOverlay(
                    player: player,
                    isActiveRoute: isActiveOfflineRoute,
                    hasInlineExitChrome: { hasInlineExitChrome },
                    scrimWidth: size.width,
                    scrimHeight: size.height,
                    cornerRadius: cornerRadius,
                    actions: playerPageNavigation
                )
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background {
            PlayerInlineSlotProbe(cornerRadius: cornerRadius)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func metadataView(for item: DownloadedVideo, isSplit: Bool) -> some View {
        OfflinePlayerMetadataView(
            title: item.title,
            ownerName: displayOwnerName(for: item),
            qualityLabel: item.qualityLabel,
            fileSizeBytes: item.fileSizeBytes,
            isBangumi: item.resolvedIsBangumi,
            isSplit: isSplit,
            onOpenOriginal: openOriginalAction(for: item),
            playlistQueue: activeOfflineQueue,
            isPlaying: player.isPlaying,
            orderOption: currentOrderOption,
            onSelectOrderOption: handleSelectOrderOption,
            onSelectQueueItem: { id in
                _ = player.jumpToPlaylistItem(id: id)
            },
            onMoveQueueItems: { source, destination in
                player.movePlaylistItems(fromOffsets: source, toOffset: destination)
            },
            onRemoveQueueItem: { id in
                player.removePlaylistItem(id: id)
            }
        )
    }

    var body: some View {
        let isImmersiveStage = rendersFullBleedOfflineImmersive
        return applyPlaybackObservers(
            to: applyRouteAndQueueObservers(
                to: applyChromeModifiers(
                    to: stageContent(isImmersiveStage: isImmersiveStage),
                    isImmersiveStage: isImmersiveStage
                )
            )
        )
    }

    private func stageContent(isImmersiveStage: Bool) -> some View {
        ZStack {
            if !isSplitLayout {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateImmersiveViewportSize(proxy.size) }
                        .onChange(of: proxy.size) { _, newSize in
                            updateImmersiveViewportSize(newSize)
                        }
                }
                .ignoresSafeArea(.all, edges: .all)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            Group {
                if let item, assetValid {
                    GeometryReader { geometry in
                        let shapeIsCurrent = playerShapeIsCurrent
                        let layout = OfflinePlayerLayout(
                            containerSize: geometry.size,
                            layoutContainerSize: inlineContainerSize,
                            isRegularWidth: horizontalSizeClass == .regular,
                            supportsPadSplit: DeviceCapability.supportsPadDetailSplit,
                            isPortraitContent: pageIsPortraitContent,
                            isCondensed: shapeIsCurrent && player.inlineCondensed,
                            videoAspectRatio: resolvedOfflineAspectRatio,
                            topSafeArea: AppWindowMetrics.safeAreaInsets.top
                        )
                        let playerCornerRadius: CGFloat = layout.isSplit ? DetailStageLayout.playerCornerRadius : 0
                        if layout.isSplit {
                            OfflinePlayerPage(layout: layout, viewportHeight: max(0, geometry.size.height)) {
                                offlinePlayerSlot(
                                    item: item,
                                    size: layout.playerSize,
                                    cornerRadius: playerCornerRadius,
                                    isImmersiveStage: false
                                )
                            } metadata: {
                                metadataView(for: item, isSplit: true)
                            }
                        } else {
                            phoneStageView(
                                item: item,
                                layout: layout,
                                isImmersiveStage: isImmersiveStage
                            )
                        }
                    }
                    .ignoresSafeArea(.keyboard, edges: isImmersiveStage ? .all : [])
                } else {
                    unavailableView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func phoneStageView(
        item: DownloadedVideo,
        layout: OfflinePlayerLayout,
        isImmersiveStage: Bool
    ) -> some View {
        let stageSize = offlineImmersiveStageSize
        let slotSize = isImmersiveStage ? stageSize : layout.playerSize
        let topInset = AppWindowMetrics.safeAreaInsets.top
        return ZStack(alignment: .topLeading) {
            ScrollView(.vertical) {
                metadataView(for: item, isSplit: false)
                    .frame(width: layout.metadataWidth, alignment: .topLeading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, layout.playerSize.height + topInset)
            .frame(width: layout.metadataWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .opacity(isImmersiveStage ? 0 : 1)
            .allowsHitTesting(!isImmersiveStage)
            .accessibilityHidden(isImmersiveStage)

            if isImmersiveStage {
                pagingNeighbourPreviews
            }

            offlinePlayerSlot(
                item: item,
                size: slotSize,
                cornerRadius: 0,
                isImmersiveStage: isImmersiveStage
            )
            .padding(.top, isImmersiveStage ? 0 : topInset)
            .modifier(PortraitDragOffset(box: dragOffsetBox))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .all)
        .animation(
            (!isImmersiveStage
                && DetailDepartureHeightFreezePolicy.allowsInlineHeightAnimation(
                    isActiveRoute: isActiveOfflineRoute,
                    isWideLayout: isSplitLayout,
                    isFullscreenPresentationActive: player.isFullscreenPresentationActive,
                    isFullscreen: player.isFullscreen
                ))
                ? motion.animation(normal: .snappy(duration: 0.22))
                : nil,
            value: resolvedOfflineAspectRatioKey
        )
    }

    private var unavailableView: some View {
        ZStack(alignment: .topLeading) {
            ContentUnavailableView {
                Label(
                    item == nil
                        ? LocalizedStringKey("Not Available")
                        : LocalizedStringKey("Download unavailable"),
                    systemImage: "questionmark.folder"
                )
            } description: {
                Text("Downloaded files are missing or corrupt.")
            } actions: {
                Button("Back") {
                    coordinator.goBack()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.biliAccent)
            }
            .padding(.top, PlayerPageNavigationButtons.topPadding + PlayerPageNavigationButtons.buttonSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            PlayerPageNavigationButtons(actions: playerPageNavigation)
                .padding(.horizontal, PlayerPageNavigationButtons.inlineHorizontalPadding)
                .padding(.top, PlayerPageNavigationButtons.topPadding)
        }
    }

    private func applyChromeModifiers<Content: View>(
        to content: Content,
        isImmersiveStage: Bool
    ) -> some View {
        content
            .playerDetailInlineContainerSize(
                isFullscreenPresentationActive: player.isFullscreenPresentationActive,
                isActiveRoute: isActiveOfflineRoute
            ) { size in
                if inlineContainerSize != size { inlineContainerSize = size }
            }
            .playerDetailDeferredSize(
                isFullscreenPresentationActive: player.isFullscreenPresentationActive,
                isActiveRoute: isActiveOfflineRoute
            ) { size in
                if containerWidth != size.width { containerWidth = size.width }
            }
            .playerDetailChrome(
                isFullscreenPresentationActive: player.isFullscreenPresentationActive,
                isStatusBarHidden: player.isFullscreen || isImmersiveStage,
                guardsIPadTopSafeArea: !isImmersiveStage,
                presentationContext: presentationContext,
                coordinator: coordinator,
                pageNavigationActions: playerPageNavigation
            ) {
                offlineBackdrop(isImmersiveStage: isImmersiveStage)
            }
    }

    private func applyRouteAndQueueObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: isActiveOfflineRoute, initial: true) { oldActive, active in
                handleActiveRouteChange(wasActive: oldActive, isActive: active)
            }
            .onChange(of: offlineQueueSyncFingerprint) { _, _ in
                handleQueueSyncChange()
            }
            .onChange(of: showsInRouteOfflineImmersive) { _, active in
                guard isActiveOfflineRoute else { return }
                syncOfflineInlinePortraitImmersiveBinding()
                syncOfflinePortraitFullscreenContext()
                if !active {
                    dragOffsetBox.y = 0
                }
            }
            .onChange(of: offlinePortraitContextFingerprint, initial: true) { _, _ in
                syncOfflinePortraitFullscreenContext()
            }
            .onChange(of: resolvedOfflineAspectRatioKey) { _, _ in
                applyModeDPortraitFullscreenIfNeeded()
            }
            .onChange(of: ownerLease) { _, _ in
                installOrReuseOfflineQueue()
                syncOfflineInlinePortraitImmersiveBinding()
                syncOfflinePortraitFullscreenContext()
                syncOfflineEpisodeNavigationCallbacks()
                applyModeDPortraitFullscreenIfNeeded()
            }
    }

    private func applyPlaybackObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: player.currentURL) { _, _ in
                applyModeDPortraitFullscreenIfNeeded()
            }
            .onChange(of: player.hasRenderedFirstFrame) { _, _ in
                applyModeDPortraitFullscreenIfNeeded()
            }
            .onChange(of: currentRouteItem.downloadID) { _, _ in
                userCollapsedImmersiveDownloadID = nil
                syncOfflinePortraitFullscreenContext()
                syncOfflineEpisodeNavigationCallbacks()
                applyModeDPortraitFullscreenIfNeeded()
            }
            .task(id: isActiveOfflineRoute) {
                guard !Task.isCancelled, isActiveOfflineRoute else { return }
                startSessionIfNeeded()
            }
            .task(id: currentAsset) {
                guard let asset = currentAsset else {
                    offlineHasDanmaku = false
                    return
                }
                let folderURL = asset.videoURL.deletingLastPathComponent()
                let hasDanmaku = await Task.detached(priority: .utility) {
                    OfflineDanmakuSidecar.hasDanmaku(in: folderURL)
                }.value
                guard !Task.isCancelled, currentAsset == asset else { return }
                offlineHasDanmaku = hasDanmaku
            }
            .onChange(of: currentAsset) { old, new in
                guard old != new else { return }
                if let old, player.offlineAsset != old {
                    player.unregisterOfflineDanmakuDirectory(for: old)
                }
                if new == nil || validatedItem(for: currentRouteItem.downloadID) == nil {
                    invalidateCurrentAsset()
                }
            }
            .onDisappear {
                originalBangumiResolveTask?.cancel()
                originalBangumiResolveTask = nil
                guard scenePhase == .active else { return }
                releaseOwnerLease()
            }
    }

    private func handleActiveRouteChange(wasActive: Bool, isActive: Bool) {
        if isActive {
            frozenDepartureImmersiveActive = nil
            installOrReuseOfflineQueue()
            syncOfflineInlinePortraitImmersiveBinding()
            syncOfflinePortraitFullscreenContext()
            syncOfflineEpisodeNavigationCallbacks()
            applyModeDPortraitFullscreenIfNeeded()
        } else {
            if wasActive, !isSplitLayout {
                frozenDepartureImmersiveActive = isPortraitImmersiveStageActive
            }
            syncMiniPlayerOriginIfDepartingToMiniPlayer()
            unbindOfflineQueueViewClosuresIfOwned()
            clearOfflineEpisodeNavigationCallbacksIfOwned()
            clearOfflineInlinePortraitImmersiveBindingIfOwned()
            clearOfflinePortraitFullscreenContextIfOwned()
            if wasActive {
                player.pauseForRouteDeparture(lease: ownerLease)
            }
        }
    }

    private func handleQueueSyncChange() {
        syncReducerToActiveQueue()
        guard isActiveOfflineRoute else { return }
        if validatedItem(for: currentRouteItem.downloadID) != nil {
            assetValid = true
        }
        syncOfflineInlinePortraitImmersiveBinding()
        syncOfflinePortraitFullscreenContext()
        applyModeDPortraitFullscreenIfNeeded()
    }

    @ViewBuilder
    private func offlineBackdrop(isImmersiveStage: Bool) -> some View {
        if let item, assetValid {
            if isImmersiveStage {
                Color.black.ignoresSafeArea()
            } else {
                CinematicBackdrop(
                    coverURL: item.coverURL,
                    player: player,
                    ownerLease: ownerLease,
                    isRouteActive: isActiveOfflineRoute
                )
            }
        } else {
            PlayerAmbientPolicy.groundColor.ignoresSafeArea()
        }
    }
}

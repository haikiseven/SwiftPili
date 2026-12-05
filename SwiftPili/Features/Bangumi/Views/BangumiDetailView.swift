import SwiftUI

private struct BangumiActivationTaskID: Hashable {
    let isActive: Bool
    let seasonId: Int
    let historyEpisode: BangumiHistoryEpisode?
}

private struct BangumiErrorAlert {
    let title: LocalizedStringKey
    let message: String
}

struct BangumiDetailView: View {
    @AppMotion private var motion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let seasonId: Int
    let historyEpisode: BangumiHistoryEpisode?
    @State private var activeSeasonId: Int
    @State private var routePosition: PlayerRoutePosition?

    init(
        seasonId: Int, routePosition: PlayerRoutePosition? = nil, historyEpisode: BangumiHistoryEpisode? = nil
    ) {
        self.seasonId = seasonId
        self.historyEpisode = historyEpisode
        _activeSeasonId = State(initialValue: seasonId)
        _routePosition = State(initialValue: routePosition)
    }
    @State private var viewModel = BangumiViewModel()
    @State private var isDescExpanded = false
    @State private var showThread: CommentThreadTarget?
    @State private var commentPresentation = CommentZoomPresentation()
    @State private var replyPresentation = CommentZoomPresentation()
    @State private var containerMetrics = PlayerDetailContainerMetrics()
    @State private var stageController = DetailStageController()

    @State private var previewImages: ImagePreviewItem?
    @State private var errorAlert: BangumiErrorAlert?
    @State private var wideComposerExpanded = false
    @State private var compactComposerPresentation = CommentComposerPresentation()
    @State private var commentFocus = CommentComposerFocus()
    @State private var commentLinkLifetime = ContentLinkLifetime()
    @State private var batchDownloadPresentation: BatchDownloadPresentation?
    @State private var downloadRequestSerial: UInt64 = 0
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var presentationScreenID = UUID()
    private var player: PlayerViewModel { PlayerViewModel.shared }
    private var presentationContext: PlayerScreenPresentationContext? {
        guard isActiveBangumiRoute else { return nil }
        let source: PlayerPresentationSource? = if let aid = viewModel.currentEpisodeAid,
            let episode = viewModel.selectedEpisode,
            let cid = episode.cid {
            .vod(aid: aid, cid: cid, source: .pgc(epId: episode.id))
        } else {
            nil
        }
        return player.presentationContext(
            screenID: presentationScreenID, lease: viewModel.playerLease,
            route: .bangumi(seasonId), position: routePosition,
            source: source
        )
    }
    private var containerWidth: CGFloat { containerMetrics.containerWidth }
    private var isWideLayout: Bool {
        containerMetrics.isWideLayout(isRegularWidth: sizeClass == .regular)
    }
    private var stagePresentation: DetailStagePresentation { stageController.presentation }
    private var stageGeometry: DetailStageLayout.Geometry {
        stageController.geometry(
            containerWidth: pageWidth,
            containerHeight: containerMetrics.restingHeight
        )
    }
    private var wideVideoSize: CGSize { stageGeometry.playerSize }
    private var showsWideChrome: Bool { isWideLayout }
    private var showsHeroBar: Bool { stageController.showsHeroBar(isWideLayout: isWideLayout) }
    private var hostOwnsInlineSurface: Bool {
        PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: viewModel.playerLease)
    }

    private var pgcOwner: String { PlayerViewModel.pgcOwner(activeSeasonId) }

    private var isActiveBangumiRoute: Bool {
        coordinator.isActivePlayerRoute(.bangumi(seasonId), position: routePosition)
    }

    private var hasInlineExitChrome: Bool {
        guard isActiveBangumiRoute, viewModel.error == nil else { return false }
        return PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
            player: player,
            lease: viewModel.playerLease,
            expectedMode: .vod
        )
    }

    private var placeholderCoverURL: String? {
        let episode = viewModel.selectedEpisode
        let url = episode?.cover ?? viewModel.season?.cover
        return url?.isEmpty == false ? url : nil
    }

    private var playerShapeIsCurrent: Bool {
        guard let aid = viewModel.currentEpisodeAid,
              let episode = viewModel.selectedEpisode,
              let cid = episode.cid else { return false }
        return player.isCurrentPresentationSource(
            lease: viewModel.playerLease, source: .vod(aid: aid, cid: cid, source: .pgc(epId: episode.id))
        )
    }

    private var effectiveInlineAspectRatio: CGFloat? {
        playerShapeIsCurrent ? DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) : nil
    }

    private var effectiveInlineAspectRatioKey: Int? {
        effectiveInlineAspectRatio.map { Int(($0 * 100).rounded()) }
    }

    private var inlineAspectAnimation: Animation? {
        guard DetailDepartureHeightFreezePolicy.allowsInlineHeightAnimation(
            isActiveRoute: isActiveBangumiRoute,
            isWideLayout: isWideLayout,
            isFullscreenPresentationActive: player.isFullscreenPresentationActive,
            isFullscreen: player.isFullscreen
        ) else { return nil }
        return motion.animation(normal: .snappy(duration: 0.22))
    }

    private var playerVideoHeight: CGFloat {
        if isWideLayout { return wideVideoSize.height }
        let fallbackBounds = WindowMetricsFallback.currentBounds
        let base = containerWidth > 0
            ? containerWidth
            : min(fallbackBounds.width, fallbackBounds.height)
        let shapeIsCurrent = playerShapeIsCurrent
        let isPortraitFallback = DeviceCapability.usesCompactPortraitVideoFraming
            && shapeIsCurrent && player.isPortraitContent
        if shapeIsCurrent && player.inlineCondensed {
            return DetailPlayerGeometry.dynamicInlineVideoHeight(
                containerWidth: base,
                primaryColumnWidth: nil,
                containerHeight: containerMetrics.restingHeight,
                topSafeArea: AppWindowMetrics.safeAreaInsets.top,
                videoAspectRatio: effectiveInlineAspectRatio,
                isPortraitFallback: isPortraitFallback,
                isManuallyCondensed: true,
                isManualLockActive: true
            )
        }
        return DetailPlayerGeometry.expandedVideoHeight(
            containerWidth: base,
            primaryColumnWidth: nil,
            containerHeight: containerMetrics.restingHeight,
            topSafeArea: AppWindowMetrics.safeAreaInsets.top,
            videoAspectRatio: effectiveInlineAspectRatio,
            isPortraitFallback: isPortraitFallback
        )
    }

    private var playerAreaHeight: CGFloat {
        DetailPlayerGeometry.pinnedHeaderHeight(
            videoHeight: playerVideoHeight, isFullscreen: false
        )
    }

    private func activateIfNeeded() async {
        guard isActiveBangumiRoute else { return }
        player.endForeignOwnerForRouteActivation(incomingOwner: pgcOwner)
        await loadActiveSeason()
    }

    private func loadActiveSeason() async {
        await viewModel.load(seasonId: activeSeasonId, historyEpisode: activeHistoryEpisode)
    }

    private var activeHistoryEpisode: BangumiHistoryEpisode? {
        activeSeasonId == seasonId ? historyEpisode : nil
    }

    private func switchToSeason(_ targetSeasonId: Int) {
        guard targetSeasonId != activeSeasonId else { return }
        downloadRequestSerial &+= 1
        batchDownloadPresentation = nil
        isDescExpanded = false
        commentFocus.dismiss()
        wideComposerExpanded = false
        compactComposerPresentation.isExpanded = false
        if commentPresentation.isPresented {
            commentPresentation.isPresented = false
        }
        if showThread != nil || replyPresentation.isPresented {
            commentPresentation.cancelPendingAction()
            replyPresentation.cancelPendingAction()
            commentLinkLifetime.invalidate()
            replyPresentation.isPresented = false
            showThread = nil
            replyPresentation.anchors.sourceProvider = nil
        }
        activeSeasonId = targetSeasonId
    }

    private var playableDownloadItems: [BatchDownloadEpisodeItem] {
        viewModel.season.map(BatchDownloadSelectionState.items(from:)) ?? []
    }

    private var playerPageNavigation: PlayerPageNavigationActions {
        PlayerPageNavigationActions(
            onBack: { coordinator.goBack() },
            onHome: { coordinator.goHome() },
            onDownload: playableDownloadItems.isEmpty ? nil : { offerBatchDownload() },
            onReport: nil,
            pageOwnsInlineNavigation: true
        )
    }

    private func offerBatchDownload() {
        guard let season = viewModel.season else { return }
        let items = BatchDownloadSelectionState.items(from: season)
        guard !items.isEmpty else { return }
        let probeItem = items.first(where: { $0.epId == viewModel.selectedEpisodeId }) ?? items[0]
        let isImmediate = DownloadManager.shared.hasImmediateQualityList(
            aid: probeItem.aid, cid: probeItem.cid
        )
        if !isImmediate {
            viewModel.showToast(String(localized: "Preparing…"), style: .progress)
        }
        downloadRequestSerial &+= 1
        let serial = downloadRequestSerial
        let seasonTitle = (season.title?.isEmpty == false ? season.title : nil)
            ?? String(localized: "Anime")
        Task {
            do {
                let qualities = try await DownloadManager.shared.availableQualities(
                    aid: probeItem.aid,
                    cid: probeItem.cid,
                    epId: probeItem.epId
                )
                guard !Task.isCancelled,
                      downloadRequestSerial == serial,
                      isActiveBangumiRoute,
                      viewModel.season?.seasonId == season.seasonId else { return }
                batchDownloadPresentation = BatchDownloadPresentation(
                    title: seasonTitle,
                    items: items,
                    qualities: qualities,
                    initialSelectedID: probeItem.id
                )
            } catch {
                guard !Task.isCancelled, downloadRequestSerial == serial else { return }
                viewModel.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    private var pageWidth: CGFloat {
        containerMetrics.pageWidth
    }
    private var safeAreaBottom: CGFloat {
        AppWindowMetrics.safeAreaInsets.bottom
    }

    private var isInlineCommentInputEligible: Bool {
        AuthManager.shared.isLoggedIn && !viewModel.commentsClosed
    }

    private var showsCommentInput: Bool {
        showThread == nil && isInlineCommentInputEligible
            && (isWideLayout ? stagePresentation == .stage : commentPresentation.isPresented)
    }

    private var handoffTarget: HandoffTarget? {
        guard isActiveBangumiRoute, activeSeasonId > 0 else { return nil }
        let title = viewModel.season?.title ?? ""
        let epId = viewModel.selectedEpisode?.id ?? viewModel.selectedEpisodeId
        return .bangumi(seasonId: activeSeasonId, epId: epId, title: title)
    }

    var body: some View {
        let inlineCornerRadius = showsWideChrome ? DetailStageLayout.playerCornerRadius : 0
        ZStack(alignment: .bottom) {
            PlayerDetailGeometryProbes(
                isWideLayout: isWideLayout,
                restingHeight: containerMetrics.restingHeight,
                isFullscreenPresentationActive: player.isFullscreenPresentationActive,
                isActiveRoute: isActiveBangumiRoute,
                onSizeChange: { size in
                    containerMetrics.update(size: size, isRegularWidth: sizeClass == .regular)
                },
                onKeyboardDockedChange: { docked in
                    containerMetrics.updateKeyboardDocked(docked)
                }
            )

            ZStack(alignment: .topLeading) {
                if isWideLayout {
                    wideStage
                } else {
                    compactDetailsPage
                        .zIndex(0)

                    compactCommentsOverlay
                        .zIndex(1)
                }

                VStack(spacing: 0) {
                    if isActiveBangumiRoute {
                        if hostOwnsInlineSurface {
                            RoundedRectangle(cornerRadius: inlineCornerRadius, style: .continuous)
                                .fill(Color.black)
                                .frame(
                                    width: isWideLayout ? wideVideoSize.width : nil,
                                    height: playerVideoHeight
                                )
                                .frame(maxWidth: isWideLayout ? nil : .infinity)
                        } else {
                            PlayerView(
                                owner: pgcOwner,
                                surfaceRole: .inline,
                                pageNavigationActions: playerPageNavigation,
                                showsAnimeOptions: true,
                                inlineViewportSize: CGSize(
                                    width: isWideLayout ? wideVideoSize.width : containerWidth,
                                    height: playerVideoHeight
                                ),
                                inlineCornerRadius: inlineCornerRadius,
                                screenLease: viewModel.playerLease,
                                placeholderCoverURL: placeholderCoverURL,
                                showsLoadingIndicator: viewModel.error == nil
                            )
                        }
                    } else {
                        RouteActivationPlaceholderView(
                            still: player.outgoingRouteStill(for: pgcOwner),
                            coverURL: placeholderCoverURL,
                            height: playerVideoHeight,
                            cornerRadius: inlineCornerRadius
                        )
                    }
                }
                .background {
                    PlayerInlineSlotProbe(cornerRadius: inlineCornerRadius)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(width: showsWideChrome ? wideVideoSize.width : nil)
                .overlay(alignment: .topLeading) {
                    PlayerDetailInlineNavigationOverlay(
                        player: player,
                        isActiveRoute: isActiveBangumiRoute,
                        hasInlineExitChrome: { hasInlineExitChrome },
                        scrimHeight: playerVideoHeight,
                        cornerRadius: inlineCornerRadius,
                        actions: playerPageNavigation
                    )
                }
                .detailStagePlayerPlacement(
                    isActive: showsWideChrome, geometry: stageGeometry, presentation: stagePresentation
                )
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, DetailPlayerGeometry.headerBottomInset(isFullscreen: false))
                .zIndex(2)
            }
            .animation(inlineAspectAnimation, value: effectiveInlineAspectRatioKey)
            .ignoresSafeArea(.keyboard, edges: .bottom)

            Group {
                if viewModel.showContinueBanner,
                   let ep = viewModel.resumeEpisode {
                    continueBanner(ep)
                }
            }
            .animation(motion.feedbackAnimation(normal: .spring(duration: 0.3)),
                       value: viewModel.showContinueBanner)
            .frame(maxWidth: showsWideChrome ? stageGeometry.columnWidth : .infinity)
            .padding(.leading, showsWideChrome ? stageGeometry.columnOriginX : 0)
            .frame(maxWidth: .infinity, alignment: showsWideChrome ? .leading : .center)
            .ignoresSafeArea(.keyboard, edges: .bottom)

            if showsWideChrome, wideComposerExpanded, stagePresentation == .stage, showThread == nil {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture {
                        commentFocus.dismiss()
                        wideComposerExpanded = false
                    }
            }

            if showsWideChrome {
                wideStagePanel
            }

            let visibleToast = viewModel.toast.flatMap { $0.style == .error ? nil : $0 }
            Group {
                if let toast = visibleToast {
                    ToastView(message: toast)
                }
            }
            .animation(motion.feedbackAnimation(normal: .spring(duration: 0.3)), value: visibleToast)
        }
        .playerDetailChrome(
            isFullscreenPresentationActive: player.isFullscreenPresentationActive,
            isStatusBarHidden: player.isFullscreen,
            guardsIPadTopSafeArea: true,
            preventsContentDismissal: isActiveBangumiRoute,
            presentationContext: presentationContext,
            coordinator: coordinator
        ) {
            CinematicBackdrop(
                coverURL: placeholderCoverURL,
                player: player,
                ownerLease: viewModel.playerLease,
                isRouteActive: isActiveBangumiRoute,
                inlinePlayerHeight: playerVideoHeight
            )
        }
        .modifier(bangumiRouteLifecycleModifier)
        .modifier(bangumiPlayerSyncModifier)
        .modifier(bangumiFeedbackAndSheetsModifier)
        .biliHandoffActivity(handoffTarget)
    }

    private var bangumiRouteLifecycleModifier: some ViewModifier {
        BangumiRouteLifecycleModifier(
            isActive: isActiveBangumiRoute,
            activationID: BangumiActivationTaskID(
                isActive: isActiveBangumiRoute,
                seasonId: activeSeasonId,
                historyEpisode: activeHistoryEpisode
            ),
            onDepart: {
                if activeSeasonId != seasonId {
                    viewModel.syncMiniPlayerSessionIfActive(lease: viewModel.playerLease)
                }
                downloadRequestSerial &+= 1
                viewModel.revokeLoadForRouteDeparture()
                player.pauseForRouteDeparture(lease: viewModel.playerLease)
            },
            onActivate: { await activateIfNeeded() },
            onDisappearAction: {
                downloadRequestSerial &+= 1
                batchDownloadPresentation = nil
                guard scenePhase == .active else {
                    PlayerLog.log("[BangumiDetail] playback release deferred scenePhase=\(scenePhase)")
                    return
                }
                if activeSeasonId != seasonId {
                    viewModel.syncMiniPlayerSessionIfActive(lease: viewModel.playerLease)
                }
                viewModel.releasePlayback()
            }
        )
    }

    private var bangumiPlayerSyncModifier: some ViewModifier {
        BangumiPlayerSyncModifier(
            currentCid: player.currentCid,
            isFullscreen: player.isFullscreen,
            danmakuSendFailure: player.fullscreenVODDanmakuSendFailure,
            commentSourceRevision: viewModel.commentSourceRevision,
            onPlayerEpisodeChange: {
                guard isActiveBangumiRoute else { return }
                viewModel.syncWithActivePlayerIfNeeded()
            },
            onExitFullscreen: {
                guard isActiveBangumiRoute else { return }
                viewModel.syncWithActivePlayerIfNeeded()
            },
            onDanmakuFailure: {
                guard !player.isFullscreen,
                      let message = player.takeFullscreenDanmakuFailure(ownerLease: viewModel.playerLease)
                else { return }
                viewModel.showToast(message, style: .error)
            },
            onCommentSourceChanged: {
                commentFocus.dismiss()
                wideComposerExpanded = false
                compactComposerPresentation.isExpanded = false
                if showThread != nil || replyPresentation.isPresented {
                    commentPresentation.cancelPendingAction()
                    replyPresentation.cancelPendingAction()
                    commentLinkLifetime.invalidate()
                    replyPresentation.isPresented = false
                    showThread = nil
                    replyPresentation.anchors.sourceProvider = nil
                }
            }
        )
    }

    private var bangumiFeedbackAndSheetsModifier: some ViewModifier {
        BangumiFeedbackAndSheetsModifier(
            toast: viewModel.toast,
            error: viewModel.error,
            hasSeasonEpisodes: !(viewModel.season?.allEpisodes.isEmpty ?? true),
            errorAlert: $errorAlert,
            previewImages: $previewImages,
            batchDownloadPresentation: $batchDownloadPresentation,
            onConsumeErrorToast: { message in
                errorAlert = BangumiErrorAlert(title: "Operation Failed", message: message)
                viewModel.toast = nil
            },
            onConsumeEpisodeError: { message in
                errorAlert = BangumiErrorAlert(title: "Unavailable", message: message)
                viewModel.error = nil
            },
            onBatchDownloadAdded: { count in
                viewModel.showToast(
                    String(format: String(localized: "Added %lld downloads"), count),
                    style: .progress
                )
            }
        )
    }

    private func continueBanner(_ episode: PGCSeasonInfo.Episode) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await viewModel.resumeFromLastEpisode() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.biliAccent)
                        VStack(alignment: .leading, spacing: 1) {
                        Text("Continue Watching")
                            .appFont(.messageMeta)
                            .foregroundStyle(.secondary)
                        Text(episode.displayTitle)
                            .appFont(.controlLabel)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                viewModel.dismissContinueBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .continueBannerSurface(reduceTransparency: reduceTransparency)
        .padding(.horizontal, 16)
        .transition(motion.transition(normal: .move(edge: .bottom).combined(with: .opacity)))
    }

    @ViewBuilder
    private var seasonLoadFeedback: some View {
        if let error = viewModel.error, !viewModel.isLoading {
            ContentUnavailableView {
                Label("Couldn't Load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") {
                    Task { await loadActiveSeason() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.biliAccent)
            }
            .padding(.top, 24)
        } else {
            ProgressView()
                .padding(.top, 60)
        }
    }

    // MARK: - Layout (the VOD detail page's structure)

    private static var stageTextInset: CGFloat { 4 }
    private static var contentBottomPadding: CGFloat { 24 }

    private var wideStage: some View {
        let geometry = stageGeometry
        let presentation = stagePresentation
        let isStage = presentation == .stage
        let topInset = DetailStageLayout.contentTopInset(
            playerHeight: geometry.playerSize.height, presentation: presentation
        )
        return CinematicStageColumn(
            topInset: topInset,
            fadeGap: DetailStageLayout.contentGap(for: presentation),
            bottomSpacer: safeAreaBottom + Self.contentBottomPadding
                + (isStage ? 0 : containerMetrics.restingHeight * 0.35),
            onOffset: handleStageScroll
        ) {
            bangumiColumn(
                horizontalInset: presentation == .hero ? geometry.playerOriginX : Self.stageTextInset,
                isCompact: false
            )
            .frame(width: geometry.columnWidth, alignment: .leading)
            .padding(.leading, geometry.columnOriginX)
        }
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(edges: .bottom)
    }

    private var wideStagePanel: some View {
        CinematicStagePanel(
            geometry: stageGeometry,
            isStage: stagePresentation == .stage,
            isKeyboardDocked: containerMetrics.isKeyboardDocked
        ) {
            ObservedModel(viewModel) { _ in
                commentReplyRegion {
                    commentList(isWide: true)
                        .transaction(value: stagePresentation) { $0.animation = nil }
                        .allowsHitTesting(showThread == nil)
                        .accessibilityHidden(showThread != nil)
                        .overlay(alignment: .bottom) {
                            if showsCommentInput { commentComposer(observedExpansion: $wideComposerExpanded) }
                        }
                }
            }
        }
    }

    private var compactDetailsPage: some View {
        let topInset = playerAreaHeight + DetailPlayerGeometry.contentTopGap
        let commentsPresented = commentPresentation.isPresented
        return ScrollView {
            Color.clear.frame(height: topInset)
            bangumiColumn(horizontalInset: 16, isCompact: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(height: safeAreaBottom + Self.contentBottomPadding)
        }
        .mask { DetailPinnedFadeMask(topInset: topInset) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .bottom)
        .allowsHitTesting(!commentsPresented)
        .accessibilityHidden(commentsPresented)
    }

    private var compactCommentsOverlay: some View {
        CommentZoomContainer(
            presentation: commentPresentation,
            destination: { commentsSurface },
            onPresentationChanged: { isPresented in
                if !isPresented {
                    commentFocus.dismiss()
                    compactComposerPresentation.isExpanded = false
                }
            },
            allowsInteractiveDismissal: showThread == nil,
            onDismissed: resetCommentThreadAfterModalDismissal
        )
        .padding(.top, playerVideoHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var commentsSurface: some View {
        ObservedModel(viewModel) { _ in
            commentReplyRegion {
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        commentSurfaceHeader(isOverlay: true)
                        commentList(isWide: false)
                            .ignoresSafeArea(.container, edges: .bottom)
                    }
                    .allowsHitTesting(showThread == nil)
                    .accessibilityHidden(showThread != nil)
                    if compactComposerPresentation.isExpanded, showThread == nil {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                commentFocus.dismiss()
                                compactComposerPresentation.isExpanded = false
                            }
                    }
                }
                .overlay(alignment: .bottom) {
                    if showsCommentInput {
                        commentComposer(
                            observedExpansion: Binding(
                                get: { compactComposerPresentation.isExpanded },
                                set: { compactComposerPresentation.isExpanded = $0 }
                            ),
                            ignoresContainerBottomSafeArea: true
                        )
                    }
                }
            }
        }
        .background {
            CommentZoomContentSurface()
                .ignoresSafeArea(.container, edges: .bottom)
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

    private func commentSurfaceHeader(
        isOverlay: Bool,
        horizontalPadding: CGFloat = 16
    ) -> some View {
        let model = viewModel
        let source = model.currentCommentSource
        let anchors = commentPresentation.anchors
        return VStack(spacing: 0) {
            if isOverlay {
                Capsule()
                    .fill(.secondary.opacity(0.6))
                    .frame(width: 36, height: 5)
                    .padding(.top, 11)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Comments")
                        .appFont(.sectionTitle)
                        .fontWeight(.semibold)
                    if model.commentTotal > 0 {
                        Text(FormatUtils.viewCount(model.commentTotal))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !model.commentsClosed {
                    CommentSortBar(selection: model.commentSort) { sort in
                        guard viewModel === model, model.currentCommentSource == source,
                              let request = model.prepareCommentSort(sort, from: source) else { return }
                        Task { await model.performCommentRequest(request) }
                    }
                    .background(
                        CommentZoomRegion(anchors: anchors, role: .sortControl)
                            .padding(-4)
                    )
                }
                if isOverlay {
                    CommentHeaderCircleButton(
                        systemName: "xmark",
                        accessibilityLabel: "Close comments",
                        anchors: anchors,
                        role: .closeControl,
                        action: closeComments
                    )
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, isOverlay ? 0 : 12)
            .padding(.bottom, isOverlay ? 6 : 8)
            if isOverlay {
                Divider()
                    .opacity(0.35)
            }
        }
        .frame(minHeight: isOverlay ? 54 : 52)
        .contentShape(Rectangle())
        .background {
            if isOverlay { CommentZoomRegion(anchors: anchors, role: .header) }
        }
    }

    private func commentList(isWide: Bool) -> some View {
        commentsSection(isWide: isWide)
    }

    private func commentComposer(
        observedExpansion: Binding<Bool>? = nil,
        ignoresContainerBottomSafeArea: Bool = false
    ) -> some View {
        let context = viewModel.composerContext
        let composer = viewModel.commentComposer
        return CollapsibleComposer(
            text: commentTextBinding(context: context),
            pictures: commentPicturesBinding(context: context),
            placeholder: composer.replyTarget.map {
                CommentComposerBar.replyPlaceholder(to: $0.member.uname)
            }
            ?? String(localized: "Write a comment..."),
            replyBanner: composer.replyTarget.map {
                CommentComposerBar.replyBannerText(for: $0.member.uname)
            },
            isSending: composer.submission.isSending,
            focus: commentFocus,
            onCancelReply: {
                guard composerIsCurrent(context) else { return }
                withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
                    setCommentReplyTarget(nil, context: context)
                }
                commentFocus.dismiss()
            },
            onSend: { sendComment(context: context) },
            allowsCollapseAfterSend: { canCollapseAfterCommentSend },
            uploadScope: commentUploadScope(context: context),
            observedExpansion: observedExpansion,
            ignoresContainerBottomSafeArea: ignoresContainerBottomSafeArea
        )
    }

    // MARK: - Stage and comment presentation

    private func setStagePresentation(_ next: DetailStagePresentation) {
        stageController.transition(to: next, isWideLayout: isWideLayout, motion: motion)
    }

    private func handleStageScroll(_ offset: CGFloat) {
        stageController.handleScroll(
            offset: offset,
            isWideLayout: showsWideChrome,
            motion: motion,
            logTag: "BangumiStage"
        )
    }

    private func openComments() {
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        if isWideLayout { setStagePresentation(.stage) }
        commentPresentation.isPresented = true
        if showThread != nil { replyPresentation.isPresented = true }
    }

    private func closeComments() {
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        commentFocus.dismiss()
        if commentPresentation.isPresented {
            commentPresentation.isPresented = false
        } else {
            let threadID = showThread?.id
            replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
        }
    }

    private func resetCommentThreadAfterModalDismissal() {
        guard !commentPresentation.isPresented else { return }
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        replyPresentation.anchors.sourceProvider = nil
    }

    private func closeCommentThread() {
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        let threadID = showThread?.id
        replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
    }

    private func finishCommentThreadDismissal(_ threadID: CommentThreadTarget.Identity?) {
        guard !replyPresentation.isPresented, showThread?.id == threadID else { return }
        showThread = nil
        replyPresentation.anchors.sourceProvider = nil
    }

    private func commentReplyRegion<Main: View>(@ViewBuilder root: () -> Main) -> some View {
        let target = showThread
        return CommentReplyZoomContainer(
            presentation: replyPresentation,
            root: root(),
            destination: Group {
                if let target { commentThreadInline(target) }
            },
            ownsKeyboardSafeArea: !isWideLayout,
            onDismissed: { finishCommentThreadDismissal(target?.id) }
        )
        .ignoresSafeArea(.container, edges: isWideLayout ? [] : .bottom)
    }

    private func commentThreadInline(_ target: CommentThreadTarget) -> some View {
        VStack(spacing: 0) {
            CommentThreadHeader(
                isWideLayout: isWideLayout,
                anchors: replyPresentation.anchors,
                onBack: closeCommentThread,
                onClose: closeComments
            )
            CommentThreadView(
                oid: target.oid,
                rootComment: target.root,
                highlightRpid: target.highlightRpid,
                type: target.type,
                upMid: nil,
                isStandalonePage: false,
                onAvatarTap: { mid in
                    coordinator.navigate(to: .userSpace(mid))
                }
            )
            .id(target.id)
            .contentLinks(isCurrent: {
                isActiveBangumiRoute && replyPresentation.isPresented && showThread?.id == target.id
            })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Column

    @ViewBuilder
    private func bangumiColumn(horizontalInset inset: CGFloat, isCompact: Bool) -> some View {
        if let season = viewModel.season {
            let extraSections = BangumiViewModel.extraSections(from: season)
            VStack(alignment: .leading, spacing: 18) {
                if showsHeroBar {
                    heroBar(season, horizontalInset: inset)
                } else {
                    seasonHeader(season)
                        .padding(.horizontal, inset)
                }

                if let seasons = season.seasons, seasons.count > 1 {
                    seasonSwitcherBar(seasons, horizontalInset: inset)
                }

                if let episodes = season.episodes, !episodes.isEmpty {
                    episodePanel(episodes, horizontalInset: inset)
                }

                ForEach(extraSections) { section in
                    extraSectionPanel(section, horizontalInset: inset)
                }

                if season.allEpisodes.isEmpty, let error = viewModel.error {
                    ContentUnavailableView(
                        "Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                    .padding(.horizontal, inset)
                }

                if let evaluate = season.evaluate, !evaluate.isEmpty {
                    synopsis(evaluate)
                        .padding(.horizontal, inset)
                }

                if isCompact, !viewModel.commentsClosed {
                    CommentZoomSource(anchors: commentPresentation.anchors) {
                        HotCommentsPreviewCard(
                            comments: Array(viewModel.comments.prefix(2)),
                            total: viewModel.commentTotal,
                            isLoading: viewModel.isLoadingComments,
                            isRegularWidth: sizeClass == .regular,
                            action: openComments
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, inset)
                }
            }
        } else {
            seasonLoadFeedback
                .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func heroBar(_ season: PGCSeasonInfo, horizontalInset: CGFloat) -> some View {
        CinematicHeroBar {
            Text(season.title ?? "")
                .appFont(.editorialTitle)
                .fontWeight(.bold)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } leading: {
            VStack(alignment: .leading, spacing: 3) {
                if let episodeTitle = viewModel.currentEpisodeTitle {
                    currentEpisodeLine(episodeTitle)
                }
                seasonProgressLine(season)
            }
        } trailing: {
            HStack(spacing: 8) {
                followSeasonControl
                shareActionButton
                heroCommentsCapsule
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            stageController.updateHeroBarHeight(height)
        }
        .padding(.horizontal, horizontalInset)
    }

    private var currentShareURL: URL? {
        viewModel.shareURL
            ?? BangumiViewModel.shareURL(
                seasonId: activeSeasonId,
                selectedEpisodeId: viewModel.selectedEpisodeId
            )
    }

    @ViewBuilder
    private var followSeasonControl: some View {
        if AuthManager.shared.isLoggedIn {
            if viewModel.isFollowed {
                Menu {
                    ForEach(BangumiFollowStatus.allCases) { status in
                        Button {
                            Task { await viewModel.setFollowStatus(status) }
                        } label: {
                            Label {
                                Text(status.label)
                            } icon: {
                                Image(systemName: viewModel.followStatus == status ? "checkmark" : status.systemImage)
                            }
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        Task { await viewModel.unfollowCurrentSeason() }
                    } label: {
                        Label("Unfollow", systemImage: "heart.slash")
                    }
                } label: {
                    DetailActionButtonLabel(compact: true, compactIconOnly: false) {
                        Image(systemName: viewModel.followStatus?.systemImage ?? "heart.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.biliAccent)
                    } caption: {
                        Text(viewModel.followStatus?.label ?? String(localized: "Followed"))
                            .font(.caption.weight(.semibold))
                    }
                }
                .disabled(viewModel.isUpdatingFollow)
                .accessibilityIdentifier("bangumi.followMenu")
            } else {
                Button {
                    Task { await viewModel.followCurrentSeason() }
                } label: {
                    DetailActionButtonLabel(compact: true, compactIconOnly: false) {
                        Image(systemName: "heart")
                            .font(.subheadline.weight(.medium))
                    } caption: {
                        Text("Chase")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.appControl)
                .disabled(viewModel.isUpdatingFollow)
                .accessibilityIdentifier("bangumi.followButton")
            }
        }
    }

    @ViewBuilder
    private var shareActionButton: some View {
        if let shareURL = currentShareURL {
            ShareLink(item: shareURL) {
                DetailActionButtonLabel(compact: true, compactIconOnly: true) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                } caption: {
                    EmptyView()
                }
            }
            .buttonStyle(.appControl)
            .accessibilityIdentifier("bangumi.share")
            .accessibilityLabel(Text("Share"))
        }
    }

    private func currentEpisodeLine(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.caption2)
                .foregroundStyle(.biliAccent)
                .accessibilityHidden(true)
            Text(title)
                .appFont(.controlLabel)
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func seasonProgressLine(_ season: PGCSeasonInfo) -> some View {
        HStack(spacing: 10) {
            if let score = season.rating?.score {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(String(format: "%.1f", score))
                        .appFont(.controlLabel)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                }
            }
            if let newEp = season.newEp?.desc, !newEp.isEmpty {
                Text(newEp)
                    .appFont(.screenStat)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var heroCommentsCapsule: some View {
        if !viewModel.commentsClosed {
            Button(action: openComments) {
                DetailActionButtonLabel {
                    Image(systemName: "text.bubble")
                        .font(.body)
                } caption: {
                    Text(FormatUtils.viewCount(viewModel.commentTotal))
                        .font(.subheadline)
                        .fontWeight(.medium)
                }
            }
            .buttonStyle(.appControl)
            .accessibilityLabel(Text("Comments"))
        }
    }

    // MARK: - Comments (keyed to the playing episode)

    private func commentsSection(isWide: Bool) -> some View {
        let model = viewModel
        let source = model.commentListSource
        let requestSource = model.currentCommentSource
        let receipt = model.commentListReceipt
        let context = model.composerContext
        let footer = commentFooter(model: model, requestSource: requestSource, receipt: receipt)
        return UIKitCommentFeedCollectionView(
            headerItems: commentHeaderItems(isWide: isWide, model: model, source: requestSource),
            items: commentFeedItems(model: model, source: source, context: context),
            footerContent: footer.content,
            footerFingerprint: footer.fingerprint,
            skeletonCount: isEmptyInitialCommentLoad(model: model) ? 6 : 0,
            showsItemDividers: true,
            dividerLeadingInset: 48,
            itemSpacing: AppSpacing.l,
            headerSpacing: isWide ? AppSpacing.s : 0,
            horizontalInset: AppSpacing.l,
            topInset: AppSpacing.s,
            bottomClearance: (isInlineCommentInputEligible ? 120 : 0) + (isWide ? 0 : safeAreaBottom),
            ignoresBottomSafeArea: false,
            showsScrollIndicators: false,
            keyboardDismissMode: .interactive,
            thresholdOffset: 4,
            onRefresh: {
                guard viewModel === model,
                      let request = model.prepareCommentRefresh(from: requestSource) else { return false }
                await model.performCommentRequest(request)
                return false
            },
            onWillDisplayItemAt: { _ in
                guard viewModel === model,
                      model.currentCommentSource == requestSource,
                      let request = model.prepareMoreComments(from: receipt) else { return }
                Task { await model.performCommentRequest(request) }
            }
        )
        .contentLinks(presentsFeedback: false, handlesURLs: true, isCurrent: {
            source != nil && model.currentCommentSource == source
        })
    }

    private func commentHeaderItems(
        isWide: Bool,
        model: BangumiViewModel,
        source: BangumiViewModel.CommentListSource?
    ) -> [UIKitCommentFeedItem] {
        guard isWide else { return [] }
        let fingerprint = BangumiCommentHeaderFingerprint(
            commentTotal: model.commentTotal,
            commentsClosed: model.commentsClosed,
            commentSort: model.commentSort,
            sourceAid: source?.aid,
            sourceRevision: source?.revision
        )
        return [
            UIKitCommentFeedItem(
                id: "bangumi-comment-header",
                fingerprint: fingerprint,
                content: { commentSurfaceHeader(isOverlay: false, horizontalPadding: 0) }
            )
        ]
    }

    private func isEmptyInitialCommentLoad(model: BangumiViewModel) -> Bool {
        if model.season == nil {
            return model.isLoading || model.error == nil
        }
        return !model.commentsClosed && model.comments.isEmpty && model.isLoadingComments
    }

    private func commentFeedItems(
        model: BangumiViewModel,
        source: BangumiViewModel.CommentListSource?,
        context: CommentComposerUploadOwner.Context
    ) -> [UIKitCommentFeedItem] {
        guard model.season != nil, !model.commentsClosed else { return [] }
        let extra = AnyHashableSendable(BangumiCommentRowFingerprint(
            sourceAid: source?.aid,
            sourceRevision: source?.revision,
            sort: model.commentSort,
            composerSourceRevision: context.sourceRevision,
            composerReplacementEpoch: context.replacementEpoch
        ))
        let visibleComments = CommentAIFilterEngine.shared.visibleComments(from: model.comments, upMid: nil)
        return visibleComments.map { comment in
            UIKitCommentFeedItem(comment: comment, extraFingerprint: extra) {
                commentRow(comment, source: source, context: context)
            }
        }
    }

    private func commentFooter(
        model: BangumiViewModel,
        requestSource: BangumiViewModel.CommentListSource?,
        receipt: BangumiViewModel.CommentListReceipt?
    ) -> (content: AnyView?, fingerprint: AnyHashableSendable?) {
        if model.season == nil {
            guard let error = model.error, !model.isLoading else { return (nil, nil) }
            return (
                AnyView(seasonLoadFeedback.frame(maxWidth: .infinity, alignment: .top)),
                AnyHashableSendable(BangumiCommentFooterFingerprint.seasonError(error))
            )
        }
        if model.commentsClosed {
            let closedView = ContentUnavailableView(
                "Comments are turned off",
                systemImage: "exclamationmark.bubble"
            )
            .padding(.top, 40)
            return (AnyView(closedView), AnyHashableSendable(BangumiCommentFooterFingerprint.closed))
        }
        if isEmptyInitialCommentLoad(model: model) { return (nil, nil) }
        if !model.isLoadingComments, model.commentFeedback.failure == nil, !model.comments.isEmpty {
            return (nil, nil)
        }
        let feedbackView = CommentLoadFeedbackView(
            feedback: model.commentFeedback,
            isLoading: model.isLoadingComments,
            isEmpty: model.comments.isEmpty
        ) {
            guard viewModel === model,
                  let requestSource, model.currentCommentSource == requestSource else { return }
            let request = model.commentFeedback.failure == .pagination
                ? model.prepareMoreComments(from: receipt) : model.prepareCommentRefresh(from: requestSource)
            if let request { Task { await model.performCommentRequest(request) } }
        }
        let fingerprint = BangumiCommentFooterFingerprint.feedback(
            hasLoaded: model.commentFeedback.hasLoaded,
            failureCode: BangumiCommentFooterFingerprint.failureCode(model.commentFeedback.failure),
            isLoading: model.isLoadingComments,
            isEmpty: model.comments.isEmpty,
            sourceAid: requestSource?.aid,
            sourceRevision: requestSource?.revision
        )
        return (AnyView(feedbackView), AnyHashableSendable(fingerprint))
    }

    private func commentRow(
        _ comment: CommentResult.CommentItem,
        source: BangumiViewModel.CommentListSource?,
        context: CommentComposerUploadOwner.Context
    ) -> some View {
        let model = viewModel
        return CommentRowView(
            comment: comment,
            upMid: nil,
            onReply: { target in
                guard composerIsCurrent(context), model.admitsComment(target, from: source) else { return }
                setCommentReplyTarget(target, context: context)
                commentFocus.request()
            },
            onViewThread: { root in
                guard model.admitsComment(root, from: source) else { return }
                let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root)
                presentCommentThread(target)
            },
            onOpenReply: { root, rpid in
                guard model.admitsComment(root, from: source) else { return }
                let target = CommentThreadTarget(
                    oid: source?.aid ?? 0, type: 1, root: root, highlightRpid: rpid
                )
                presentCommentThread(target)
            },
            onImageTap: { item in
                guard model.admitsComment(comment, from: source) else { return }
                previewImages = item
            },
            onDelete: {
                guard model.admitsComment(comment, from: source) else { return }
                model.removeComment(rpid: comment.rpid)
                model.showToast(String(localized: "Comment deleted"), style: .success)
            }
        )
    }

    private func presentCommentThread(_ target: CommentThreadTarget) {
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        commentLinkLifetime.invalidate()
        coordinator.contentLinks.cancel()
        commentFocus.dismiss()
        replyPresentation.anchors.sourceProvider = { nil }
        showThread = target
        replyPresentation.isPresented = true
    }

    private func composerIsCurrent(_ context: CommentComposerUploadOwner.Context) -> Bool {
        viewModel.composerContext == context
    }

    private func commentUploadScope(context: CommentComposerUploadOwner.Context) -> CommentComposerUploadScope {
        let model = viewModel
        return CommentComposerUploadScope(
            owner: model.commentComposer.upload,
            context: context,
            isCurrent: { viewModel === model && model.composerContext == context },
            onAdmission: { model.commentComposer.draftDidChange() }
        )
    }

    private func commentTextBinding(context: CommentComposerUploadOwner.Context) -> Binding<String> {
        let model = viewModel
        return Binding(get: { model.commentComposer.text }, set: { text in
            guard viewModel === model, model.composerContext == context else { return }
            model.commentComposer.draftDidChange()
            model.commentComposer.text = text
        })
    }

    private func commentPicturesBinding(context: CommentComposerUploadOwner.Context) -> Binding<[ComposedPicture]> {
        let model = viewModel
        return Binding(get: { model.commentComposer.pictures }, set: { pictures in
            guard viewModel === model, model.composerContext == context,
                  pictures != model.commentComposer.pictures else { return }
            model.commentComposer.draftDidChange()
            model.commentComposer.pictures = pictures
        })
    }

    private func setCommentReplyTarget(
        _ target: CommentResult.CommentItem?, context: CommentComposerUploadOwner.Context
    ) {
        guard composerIsCurrent(context) else { return }
        let composer = viewModel.commentComposer
        composer.acceptedClear = nil
        if composer.replyTarget?.rpid != target?.rpid { composer.draftDidChange() }
        composer.replyTarget = target
    }

    private var canCollapseAfterCommentSend: Bool {
        viewModel.commentComposer.acceptedClear == viewModel.composerContext
    }

    private func sendComment(context: CommentComposerUploadOwner.Context) {
        let model = viewModel
        let composer = model.commentComposer
        let msg = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard composerIsCurrent(context), !composer.upload.isUploading,
              !msg.isEmpty || !composer.pictures.isEmpty,
              let aid = model.currentEpisodeAid,
              let attempt = composer.submission.begin() else { return }
        composer.acceptedClear = nil
        let target = composer.replyTarget
        let pictures = composer.pictures
        let requestedSeasonId = activeSeasonId
        let episodeId = model.selectedEpisodeId
        let revision = model.commentSourceRevision
        let sourceIsCurrent = {
            viewModel === model && activeSeasonId == requestedSeasonId && model.selectedEpisodeId == episodeId
                && model.currentEpisodeAid == aid && model.commentSourceRevision == revision
                && model.composerContext == context
        }
        Task {
            guard !Task.isCancelled, sourceIsCurrent() else {
                composer.submission.finish(attempt)
                return
            }
            let acceptedRpid = await model.postComment(
                message: msg,
                root: target?.rpid,
                parent: target?.rpid,
                pictures: pictures
            )
            guard composer.submission.finish(attempt), acceptedRpid != nil,
                  !Task.isCancelled, sourceIsCurrent(), composer.submission.canApply(attempt) else { return }
            composer.replaceWithEmptyDraft()
            composer.acceptedClear = model.composerContext
            commentFocus.dismiss()
        }
    }

    // MARK: - Header (portrait cover + metadata)

    private func seasonHeader(_ season: PGCSeasonInfo) -> some View {
        HStack(alignment: .top, spacing: 14) {
            CoverImage(urlString: season.cover ?? "", displaySize: CGSize(width: 104, height: 140))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Text(season.title ?? "")
                        .appFont(.editorialTitle)
                        .fontWeight(.bold)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    shareActionButton
                }

                if let episodeTitle = viewModel.currentEpisodeTitle {
                    currentEpisodeLine(episodeTitle)
                }

                if let score = season.rating?.score {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(String(format: "%.1f", score))
                            .appFont(.controlLabel)
                            .fontWeight(.semibold)
                            .foregroundStyle(.orange)
                        if let count = season.rating?.count {
                            Text("(\(FormatUtils.viewCount(count)))")
                                .appFont(.screenStat)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let newEp = season.newEp?.desc, !newEp.isEmpty {
                    Text(newEp)
                        .appFont(.screenStat)
                        .foregroundStyle(.secondary)
                }

                let tags = (season.areas ?? []).compactMap(\.name) + (season.styles ?? [])
                if !tags.isEmpty {
                    Text(tags.prefix(4).joined(separator: " / "))
                        .appFont(.screenStat)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let views = season.stat?.views {
                    HStack(spacing: 10) {
                        Label(FormatUtils.viewCount(views), systemImage: "play.fill")
                        if let favorites = season.stat?.favorites {
                            Label(FormatUtils.viewCount(favorites), systemImage: "heart")
                        }
                    }
                    .appFont(.screenStat)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: 140, alignment: .top)
        }
    }

    // MARK: - Seasons Switcher

    private func seasonSwitcherBar(
        _ seasons: [PGCSeasonInfo.SeasonBrief],
        horizontalInset: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader("Seasons", count: seasons.count)
                .padding(.horizontal, horizontalInset)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { brief in
                            seasonPill(brief)
                                .id(brief.seasonId)
                        }
                    }
                    .padding(.horizontal, horizontalInset)
                }
                .onAppear {
                    if seasons.contains(where: { $0.seasonId == activeSeasonId }) {
                        proxy.scrollTo(activeSeasonId, anchor: .center)
                    }
                }
                .onChange(of: activeSeasonId) { _, targetSeasonId in
                    guard seasons.contains(where: { $0.seasonId == targetSeasonId }) else { return }
                    withAnimation(motion.animation(normal: .snappy(duration: 0.24))) {
                        proxy.scrollTo(targetSeasonId, anchor: .center)
                    }
                }
            }
        }
    }

    private func seasonPill(_ brief: PGCSeasonInfo.SeasonBrief) -> some View {
        let isSelected = brief.seasonId == activeSeasonId
        let trimmed = brief.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = trimmed.isEmpty
            ? String(format: String(localized: "Season %lld"), brief.seasonId)
            : trimmed
        return Button {
            switchToSeason(brief.seasonId)
        } label: {
            Text(label)
                .appFont(.controlLabel)
                .fontWeight(isSelected ? .semibold : .medium)
                .lineLimit(1)
                .padding(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                .background(
                    isSelected
                        ? AnyShapeStyle(Color.biliAccent.opacity(0.16))
                        : AnyShapeStyle(AppFill.inset),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? AnyShapeStyle(.biliAccent) : AnyShapeStyle(.primary))
                .contentShape(Capsule())
        }
        .buttonStyle(.appControl)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Episodes & Extra Sections

    private func episodePanel(
        _ episodes: [PGCSeasonInfo.Episode], horizontalInset: CGFloat
    ) -> some View {
        let canDownload = !playableDownloadItems.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader(title: "Episodes", count: episodes.count) {
                if canDownload {
                    Button {
                        offerBatchDownload()
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                            .appFont(.controlLabel)
                            .fontWeight(.medium)
                            .foregroundStyle(.biliAccent)
                    }
                    .buttonStyle(.appControl)
                    .accessibilityIdentifier("bangumi.batchDownload")
                }
            }
            .padding(.horizontal, horizontalInset)

            episodeScrollStrip(episodes, horizontalInset: horizontalInset)
        }
    }

    private func extraSectionPanel(
        _ section: BangumiViewModel.ExtraSection,
        horizontalInset: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(section.title)
                    .appFont(.sectionTitle)
                    .fontWeight(.semibold)
                Text("\(section.episodes.count)")
                    .appFont(.messageMeta)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, horizontalInset)

            episodeScrollStrip(section.episodes, horizontalInset: horizontalInset)
        }
    }

    private func episodeScrollStrip(
        _ episodes: [PGCSeasonInfo.Episode],
        horizontalInset: CGFloat
    ) -> some View {
        let hasAnySubtitle = episodes.contains { episode in
            !(episode.longTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(episodes) { episode in
                        episodeChip(episode, reservesSubtitleLine: hasAnySubtitle)
                            .id(episode.id)
                    }
                }
                .padding(.horizontal, horizontalInset)
            }
            .onAppear {
                if let selectedId = viewModel.selectedEpisodeId,
                   episodes.contains(where: { $0.id == selectedId }) {
                    proxy.scrollTo(selectedId, anchor: .center)
                }
            }
            .onChange(of: viewModel.selectedEpisodeId) { _, targetId in
                guard let targetId,
                      episodes.contains(where: { $0.id == targetId }) else { return }
                withAnimation(motion.animation(normal: .snappy(duration: 0.24))) {
                    proxy.scrollTo(targetId, anchor: .center)
                }
            }
        }
    }

    private func episodeChip(_ episode: PGCSeasonInfo.Episode, reservesSubtitleLine: Bool) -> some View {
        let selected = viewModel.selectedEpisodeId == episode.id
        return PlaybackEntryChip(
            label: episode.indexLabel,
            title: episode.longTitle ?? "",
            reservesSubtitleLine: reservesSubtitleLine,
            isSelected: selected,
            action: { Task { await viewModel.selectEpisode(episode) } },
            badge: {
                if let badge = episode.badge, !badge.isEmpty {
                    Text(badge)
                        .appFont(.overlayBadge)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(AccentStore.shared.badgeFill, in: RoundedRectangle(cornerRadius: AppRadius.badge))
                }
            }
        )
    }

    // MARK: - Synopsis

    private func synopsis(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailSectionHeader("Synopsis")
            Text(text)
                .appFont(.screenSummary)
                .foregroundStyle(.secondary)
                .lineLimit(isDescExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(motion.animation(normal: .snappy(duration: 0.22, extraBounce: 0))) {
                    isDescExpanded.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    (isDescExpanded ? Text("Show Less") : Text("Show More"))
                        .appFont(.controlLabel)
                        .contentTransition(.interpolate)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .imageScale(.small)
                        .appDisclosureRotation(isExpanded: isDescExpanded)
                }
                .foregroundStyle(.biliAccent)
            }
            .buttonStyle(.appControl)
        }
    }

}

private struct BangumiCommentHeaderFingerprint: Hashable, Sendable {
    let commentTotal: Int
    let commentsClosed: Bool
    let commentSort: CommentSort
    let sourceAid: Int?
    let sourceRevision: UInt64?
}

private struct BangumiCommentRowFingerprint: Hashable, Sendable {
    let sourceAid: Int?
    let sourceRevision: UInt64?
    let sort: CommentSort
    let composerSourceRevision: UInt64
    let composerReplacementEpoch: UInt64
}

private enum BangumiCommentFooterFingerprint: Hashable, Sendable {
    case seasonError(String)
    case closed
    case feedback(
        hasLoaded: Bool,
        failureCode: Int?,
        isLoading: Bool,
        isEmpty: Bool,
        sourceAid: Int?,
        sourceRevision: UInt64?
    )

    static func failureCode(_ failure: CommentLoadFeedback.Failure?) -> Int? {
        switch failure {
        case nil: nil
        case .initial: 0
        case .refresh: 1
        case .pagination: 2
        }
    }
}

private struct BangumiRouteLifecycleModifier: ViewModifier {
    let isActive: Bool
    let activationID: BangumiActivationTaskID
    let onDepart: () -> Void
    let onActivate: @MainActor () async -> Void
    let onDisappearAction: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isActive, initial: true) { oldActive, active in
                if !active, oldActive {
                    onDepart()
                }
            }
            .task(id: activationID) {
                await onActivate()
            }
            .onDisappear {
                onDisappearAction()
            }
    }
}

private struct BangumiPlayerSyncModifier: ViewModifier {
    let currentCid: Int?
    let isFullscreen: Bool
    let danmakuSendFailure: PlayerViewModel.FullscreenDanmakuFailure?
    let commentSourceRevision: UInt64
    let onPlayerEpisodeChange: () -> Void
    let onExitFullscreen: () -> Void
    let onDanmakuFailure: () -> Void
    let onCommentSourceChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: currentCid) { _, _ in
                onPlayerEpisodeChange()
            }
            .onChange(of: isFullscreen) { wasFullscreen, nowFullscreen in
                if wasFullscreen, !nowFullscreen {
                    onExitFullscreen()
                }
            }
            .onChange(of: danmakuSendFailure) { _, _ in
                onDanmakuFailure()
            }
            .onChange(of: commentSourceRevision) { _, _ in
                onCommentSourceChanged()
            }
    }
}

private struct BangumiFeedbackAndSheetsModifier: ViewModifier {
    let toast: ToastMessage?
    let error: String?
    let hasSeasonEpisodes: Bool
    @Binding var errorAlert: BangumiErrorAlert?
    @Binding var previewImages: ImagePreviewItem?
    @Binding var batchDownloadPresentation: BatchDownloadPresentation?
    let onConsumeErrorToast: (String) -> Void
    let onConsumeEpisodeError: (String) -> Void
    let onBatchDownloadAdded: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: toast) { _, toast in
                guard let toast, toast.style == .error else { return }
                onConsumeErrorToast(toast.text)
            }
            .onChange(of: error) { _, error in
                guard let error, hasSeasonEpisodes else { return }
                onConsumeEpisodeError(error)
            }
            .alert(
                errorAlert?.title ?? "Operation Failed",
                isPresented: Binding(
                    get: { errorAlert != nil },
                    set: { if !$0 { errorAlert = nil } }
                ),
                presenting: errorAlert
            ) { _ in
                Button("OK", role: .cancel) { errorAlert = nil }
            } message: { alert in
                Text(alert.message)
            }
            .imagePreview(item: $previewImages)
            .sheet(item: $batchDownloadPresentation) { presentation in
                BatchEpisodeDownloadSheet(
                    title: presentation.title,
                    items: presentation.items,
                    qualities: presentation.qualities,
                    initialSelectedID: presentation.initialSelectedID
                ) { count in
                    onBatchDownloadAdded(count)
                }
                .appStandardSheetSurface()
            }
    }
}

private extension View {
    @ViewBuilder
    func continueBannerSurface(reduceTransparency: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        if !reduceTransparency, #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            appCardSurface(in: shape)
        }
    }
}

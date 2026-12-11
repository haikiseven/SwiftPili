import SwiftUI

@MainActor
private struct CommentSubmissionNavigation {
    let session: ContentLinkContext
    let navigationRevision: UInt64
    let accountRevision: UInt64

    init(lifetime: ContentLinkLifetime, coordinator: AppCoordinator) {
        session = lifetime.capture()
        navigationRevision = coordinator.contentLinkNavigationRevision
        accountRevision = AccountManager.shared.identityRevision
    }

    func isCurrent(in coordinator: AppCoordinator) -> Bool {
        session.isCurrent() && navigationRevision == coordinator.contentLinkNavigationRevision
            && accountRevision == AccountManager.shared.identityRevision
    }
}

struct VideoDetailRootToastView: View {
    @AppMotion private var motion
    let model: VideoDetailViewModel
    let commentPresentation: CommentZoomPresentation
    let isWideLayout: Bool
    let showsWideChrome: Bool
    var showsInRoutePortraitImmersive: Bool = false
    var pagerBottomInset: CGFloat = 0
    let stagePresentation: DetailStagePresentation
    let stagePanelWidth: CGFloat
    let hasActiveThread: Bool

    var body: some View {
        VideoDetailCommentPresentationReader(presentation: commentPresentation) { commentsPresented in
            let handledByWidePanel = showsWideChrome && stagePresentation == .stage && !hasActiveThread
            let handledByCompactOverlay = !isWideLayout && !showsInRoutePortraitImmersive && commentsPresented
            let visibleToast = (!handledByWidePanel && !handledByCompactOverlay
                && (isWideLayout || showsInRoutePortraitImmersive || !commentsPresented))
                ? model.toast.flatMap { $0.style == .error ? nil : $0 }
                : nil
            let bottomPadding: CGFloat = if showsInRoutePortraitImmersive {
                pagerBottomInset + 132
            } else if showsWideChrome {
                DetailStageLayout.outerMargin
            } else {
                0
            }
            Group {
                if let toast = visibleToast {
                    ToastView(message: toast)
                }
            }
            .animation(motion.feedbackAnimation(normal: .spring(duration: 0.3)), value: visibleToast)
            .frame(maxWidth: showsWideChrome ? stagePanelWidth : .infinity)
            .padding(.trailing, showsWideChrome ? DetailStageLayout.outerMargin : 0)
            .padding(.bottom, bottomPadding)
            .frame(maxWidth: .infinity, alignment: showsWideChrome ? .trailing : .center)
        }
    }
}

extension VideoDetailView {
    var compactCommentsOverlay: some View {
        CommentZoomContainer(
            presentation: commentPresentation,
            destination: { commentsSurface(bottomInset: pagerBottomInset) },
            onPresentationChanged: { isPresented in
                updatePlayerCondensation()
                if !isPresented, !commentPresentation.isPresented {
                    commentLinkLifetime.invalidate()
                    composer.collapse(motion: motion)
                }
            },
            allowsInteractiveDismissal: showThread == nil,
            onDismissed: resetCommentThreadAfterModalDismissal
        )
        .padding(.top, playerVideoHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .clipped()
    }

    func wideCommentPanel(
        model: VideoDetailViewModel,
        geometry: DetailStageLayout.Geometry
    ) -> some View {
        CinematicStagePanel(
            geometry: geometry,
            isStage: stagePresentation == .stage,
            isKeyboardDocked: isKeyboardDocked
        ) {
            commentReplyRegion {
                ZStack(alignment: .top) {
                    wideCommentList(model: model)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .transaction(value: stagePresentation) { $0.animation = nil }
                        .allowsHitTesting(showThread == nil)
                        .accessibilityHidden(showThread != nil)
                    VideoDetailComposerDismissScrim(
                        composer: composer,
                        isActive: stagePresentation == .stage && showThread == nil
                    )
                }
                .overlay(alignment: .bottom) {
                    commentFeedbackAndComposer(model: model, isCompactOverlay: false)
                }
            }
        }
    }

    func commentFeedbackAndComposer(
        model: VideoDetailViewModel,
        isCompactOverlay: Bool
    ) -> some View {
        let requestedID = videoID
        let eligible = !player.isFullscreen && AuthManager.shared.isLoggedIn && !model.commentsClosed
        // The editor passes this closure into send synchronously. The response must never
        // recapture navigation from the current screen after the request finishes.
        let submissionNavigation = CommentSubmissionNavigation(lifetime: commentLinkLifetime, coordinator: coordinator)
        let presented = commentPresentation.isPresented
        let stage = isCompactOverlay ? nil : stageController.state
        let navigationIsCurrent: @MainActor () -> Bool = {
            guard submissionNavigation.isCurrent(in: coordinator), isActiveVideoRoute,
                  showThread == nil, !replyPresentation.isPresented, !player.isFullscreen,
                  commentPresentation.isPresented == presented else { return false }
            if isCompactOverlay {
                return presented && !isWideLayout && !showsInRoutePortraitImmersive
            }
            return isWideLayout && stageController.state == stage && stagePresentation == .stage
        }
        return VideoDetailCommentComposerOverlay(
            composer: composer,
            model: model,
            commentPresentation: commentPresentation,
            requestedVideoID: requestedID,
            isCompactOverlay: isCompactOverlay,
            showsWideChrome: showsWideChrome,
            isWideLayout: isWideLayout,
            stagePresentation: stagePresentation,
            hasActiveThread: showThread != nil,
            isInlineCommentInputEligible: eligible,
            isModelCurrent: { viewModel === model && videoID == requestedID && navigationIsCurrent() },
            onRevealPostedComment: { postedRpid, target, model, sourceIsCurrent in
                guard navigationIsCurrent() else { return }
                revealAcceptedComment(
                    postedRpid,
                    replyingTo: target,
                    model: model,
                    sourceIsCurrent: sourceIsCurrent
                )
            }
        )
    }

    func commentReplyRegion<Main: View>(@ViewBuilder root: () -> Main) -> some View {
        let target = showThread
        return CommentReplyZoomContainer(
            presentation: replyPresentation,
            root: root(),
            destination: Group {
                if let target { commentThreadInline(target) }
            },
            ownsKeyboardSafeArea: !isWideLayout,
            allowsEmbeddedInteractivePop: isWideLayout,
            destinationID: target?.id,
            onDismissed: { finishCommentThreadDismissal(target?.id) }
        )
        .ignoresSafeArea(.container, edges: isWideLayout ? [] : .bottom)
    }

    func commentThreadInline(_ target: CommentThreadTarget) -> some View {
        let isEmbedded = isWideLayout
        let lifetime = commentLinkLifetime.capture()
        return VStack(spacing: 0) {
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
                upMid: viewModel.videoInfo?.owner.mid,
                isStandalonePage: false,
                onAvatarTap: { mid in
                    navigateFromCommentThread(to: .userSpace(mid), target: target)
                },
                isNavigationCurrent: {
                    lifetime.isCurrent() && isActiveVideoRoute && !player.isFullscreen && showThread?.id == target.id
                        && replyPresentation.isPresented
                        && (isEmbedded ? stagePresentation == .stage : commentPresentation.isPresented)
                        && composer.replyCommentSource == viewModel.currentCommentSource
                },
                retainedStore: composer.threadStore(for: target)
            )
            .id(target.id)
            .modifier(CommentThreadLinkHandoff { url, context in
                openCommentThreadURL(url, context: context, target: target)
            })
            .contentLinks(isCurrent: {
                isActiveVideoRoute && replyPresentation.isPresented && showThread?.id == target.id
                    && composer.replyCommentSource == viewModel.currentCommentSource
            })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func wideCommentList(model: VideoDetailViewModel) -> some View {
        let source = model.currentCommentSource
        let requestedID = videoID
        let eligible = !player.isFullscreen && AuthManager.shared.isLoggedIn && !model.commentsClosed
        let headerView: AnyView? = model.videoInfo != nil ? AnyView(commentSectionHeader(model: model)) : nil
        let headerFingerprint = model.videoInfo.map { info in
            VideoCommentHeaderFingerprint(
                replyCount: info.stat.reply,
                commentsClosed: model.commentsClosed,
                commentSort: model.commentSort,
                sourceAid: source?.aid,
                sourceGeneration: source?.generation
            )
        }
        return VideoDetailCommentList(
            model: model,
            requestedID: requestedID,
            highlightedRpid: highlightedCommentRpid,
            scrollToRpid: commentTargetRpid,
            headerView: headerView,
            headerFingerprint: headerFingerprint,
            showsInitialVideoSkeletons: false,
            closedTopPadding: 40,
            bottomClearance: eligible
                ? max(120, VideoDetailLayoutMetrics.panelComposerClearance)
                : VideoDetailLayoutMetrics.panelComposerClearance,
            showsScrollIndicators: false,
            actions: commentRowActions,
            unavailableView: nil,
            unavailableFingerprint: nil,
            onRefresh: {
                guard viewModel === model, videoID == requestedID,
                      model.hasCommentSource(for: requestedID),
                      let request = model.prepareCommentRefresh(from: source) else { return false }
                await model.performCommentRequest(request)
                return false
            },
            onScrollOffsetChange: nil
        )
        .task(id: commentTargetRpid) {
            guard let target = commentTargetRpid else { return }
            setStagePresentation(.stage)
            highlightedCommentRpid = target
            try? await Task.sleep(for: .milliseconds(2800))
            guard !Task.isCancelled, highlightedCommentRpid == target else { return }
            highlightedCommentRpid = nil
            commentTargetRpid = nil
        }
    }

    func commentSectionHeader(model: VideoDetailViewModel) -> some View {
        let source = model.currentCommentSource
        return HStack(spacing: 6) {
            Text("Comments").font(.headline)
            if let count = model.videoInfo?.stat.reply, count > 0 {
                Text(FormatUtils.viewCount(count))
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if !model.commentsClosed {
                commentSortControl(model: model, capturedSource: source)
            }
        }
        .padding(.vertical, 4)
    }

    func commentPageHeader(model: VideoDetailViewModel) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.secondary.opacity(0.6))
                .frame(width: 36, height: 5)
                .padding(.top, 11)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Comments")
                        .appFont(.sectionTitle)
                        .fontWeight(.semibold)
                    if let count = model.videoInfo?.stat.reply, count > 0 {
                        Text(FormatUtils.viewCount(count))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !model.commentsClosed {
                    commentSortControl(model: model, capturedSource: model.currentCommentSource)
                        .background(
                            CommentZoomRegion(anchors: commentPresentation.anchors, role: .sortControl)
                                .padding(-4)
                        )
                }
                CommentHeaderCircleButton(
                    systemName: "xmark",
                    accessibilityLabel: "Close comments",
                    anchors: commentPresentation.anchors,
                    role: .closeControl,
                    action: closeComments
                )
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            Divider()
                .opacity(0.35)
        }
        .frame(minHeight: 54)
        .contentShape(Rectangle())
        .background(CommentZoomRegion(anchors: commentPresentation.anchors, role: .header))
    }

    func commentSortControl(
        model: VideoDetailViewModel,
        capturedSource: VideoDetailViewModel.CommentSource? = nil
    ) -> some View {
        let source = capturedSource ?? model.currentCommentSource
        let requestedID = videoID
        return CommentSortBar(selection: model.commentSort) { sort in
            guard viewModel === model, videoID == requestedID,
                  model.hasCommentSource(for: requestedID),
                  model.currentCommentSource == source,
                  let request = model.prepareCommentSort(sort, from: source) else { return }
            Task { await model.performCommentRequest(request) }
        }
    }

    func commentsSurface(bottomInset: CGFloat) -> some View {
        ObservedModel(viewModel) { model in
            commentReplyRegion {
                VStack(spacing: 0) {
                    commentPageHeader(model: model)
                    ZStack(alignment: .top) {
                        commentsPageList(bottomInset: bottomInset, model: model)
                            .ignoresSafeArea(.container, edges: .bottom)
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .allowsHitTesting(showThread == nil)
                            .accessibilityHidden(showThread != nil)
                        VideoDetailComposerDismissScrim(composer: composer, isActive: showThread == nil)
                    }
                    .overlay(alignment: .bottom) {
                        commentFeedbackAndComposer(model: model, isCompactOverlay: true)
                    }
                }
                .allowsHitTesting(showThread == nil)
                .accessibilityHidden(showThread != nil)
            }
            .background {
                CommentZoomContentSurface()
                    .ignoresSafeArea(.container, edges: .bottom)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .onAppear {
                recoverInitialCommentsIfNeeded()
            }
        }
    }

    func commentsPageList(
        bottomInset: CGFloat, model: VideoDetailViewModel
    ) -> some View {
        let source = model.currentCommentSource
        let requestedID = videoID
        let eligible = !player.isFullscreen && AuthManager.shared.isLoggedIn && !model.commentsClosed
        let unavailableMessage = (model.videoInfo == nil && !model.isLoading) ? model.error : nil
        let unavailableFingerprint = unavailableMessage.map { message in
            VideoUnavailableFingerprint(
                message: message,
                symbolName: model.unavailability?.symbolName ?? "exclamationmark.triangle",
                isRetryable: model.unavailability?.isRetryable ?? true
            )
        }
        return VideoDetailCommentList(
            model: model,
            requestedID: requestedID,
            highlightedRpid: highlightedCommentRpid,
            scrollToRpid: commentTargetRpid,
            headerView: nil,
            headerFingerprint: nil,
            showsInitialVideoSkeletons: true,
            closedTopPadding: 60,
            bottomClearance: (eligible ? 120 : 0)
                + bottomInset + VideoDetailLayoutMetrics.contentBottomPadding,
            showsScrollIndicators: true,
            actions: commentRowActions,
            unavailableView: unavailableMessage.map { message in
                AnyView(VideoDetailUnavailableStateView(
                    message: message,
                    unavailability: model.unavailability,
                    onRetry: { Task { await activateIfNeeded(settlesNavigationAdmission: false) } }
                ))
            },
            unavailableFingerprint: unavailableFingerprint,
            onRefresh: {
                guard viewModel === model, videoID == requestedID,
                      model.hasCommentSource(for: requestedID),
                      let request = model.prepareCommentRefresh(from: source) else { return false }
                await model.performCommentRequest(request)
                return false
            },
            onScrollOffsetChange: nil
        )
        .task(id: commentTargetRpid) {
            guard let target = commentTargetRpid else { return }
            highlightedCommentRpid = target
            try? await Task.sleep(for: .milliseconds(2800))
            guard !Task.isCancelled, highlightedCommentRpid == target else { return }
            highlightedCommentRpid = nil
            commentTargetRpid = nil
        }
    }

    var commentRowActions: VideoDetailCommentRowActions {
        VideoDetailCommentRowActions(
            isRouteActive: { isActiveVideoRoute },
            currentVideoID: { videoID },
            reply: { target in
                composer.beginReply(
                    to: target,
                    aid: viewModel.videoInfo?.aid ?? 0,
                    motion: motion
                )
            },
            openThread: { target in
                openCommentThread(target)
            },
            previewImages: { item in previewImages = item },
            onCommentCountChanged: {
                syncPortraitFullscreenContext()
            }
        )
    }

    func openComments() {
        if !commentPresentation.isPresented { commentLinkLifetime.invalidate() }
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        if isWideLayout { setStagePresentation(.stage) }
        commentPresentation.isPresented = true
        if showThread != nil { replyPresentation.isPresented = true }
        recoverInitialCommentsIfNeeded()
    }

    func recoverInitialCommentsIfNeeded() {
        guard isActiveVideoRoute, viewModel.videoInfo != nil,
              !viewModel.commentsClosed,
              viewModel.comments.isEmpty,
              !viewModel.isLoadingComments,
              !viewModel.commentsAwaitingInitialResponse,
              !viewModel.commentsReadyForNavigation,
              viewModel.commentFeedback.failure == nil,
              viewModel.hasCommentSource(for: videoID),
              let req = viewModel.prepareCommentRequest(purpose: .initial, from: viewModel.currentCommentSource) else {
            return
        }
        Task { await viewModel.performCommentRequest(req) }
    }

    func closeComments() {
        commentLinkLifetime.invalidate()
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        composer.collapse(motion: motion)
        if commentPresentation.isPresented {
            commentPresentation.isPresented = false
        } else {
            let threadID = showThread?.id
            replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
        }
    }

    func resetCommentThreadAfterModalDismissal() {
        guard !commentPresentation.isPresented else { return }
        commentLinkLifetime.invalidate()
        updatePlayerCondensation()
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil
    }

    func openCommentThread(_ target: CommentThreadTarget) {
        guard let source = viewModel.currentCommentSource,
              source.aid == target.oid, target.type == 1 else { return }
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        commentLinkLifetime.invalidate()
        coordinator.contentLinks.cancel()
        composer.collapse(motion: motion)
        replyPresentation.anchors.sourceProvider = { nil }
        composer.replyCommentSource = source
        showThread = target
        replyPresentation.isPresented = true
    }

    func closeCommentThread() {
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        let threadID = showThread?.id
        replyPresentation.dismissThenPerform { finishCommentThreadDismissal(threadID) }
    }

    func finishCommentThreadDismissal(_ threadID: CommentThreadTarget.Identity?) {
        guard !replyPresentation.isPresented, showThread?.id == threadID else { return }
        if threadID != nil { commentLinkLifetime.invalidate() }
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil
    }

    func openCommentThreadURL(
        _ url: URL, context: ContentLinkContext, target: CommentThreadTarget
    ) -> OpenURLAction.Result {
        guard let origin = coordinator.contentLinkOrigin(context) else { return .discarded }
        coordinator.contentLinks.open(url, context: origin) { route in
            origin.beforeNavigate()
            navigateFromCommentThread(to: route, target: target)
        }
        return .handled
    }

    func navigateFromCommentThread(to route: Route, target: CommentThreadTarget) {
        let model = viewModel
        let requestedID = videoID
        guard isActiveVideoRoute, replyPresentation.isPresented, showThread?.id == target.id,
              let source = model.currentCommentSource, source == composer.replyCommentSource,
              source.aid == target.oid, target.type == 1,
              model.hasCommentSource(for: requestedID) else { return }
        let navigationRevision = coordinator.contentLinkNavigationRevision
        let accountRevision = AccountManager.shared.identityRevision
        commentPresentation.cancelPendingAction()
        replyPresentation.cancelPendingAction()
        composer.collapse(motion: motion)
        replyPresentation.dismissThenPerform {
            finishCommentThreadDismissal(target.id)
            commentPresentation.dismissThenPerform {
                guard isActiveVideoRoute, viewModel === model, videoID == requestedID,
                      model.currentCommentSource == source, model.hasCommentSource(for: requestedID),
                      coordinator.contentLinkNavigationRevision == navigationRevision,
                      AccountManager.shared.identityRevision == accountRevision else { return }
                coordinator.navigate(to: route)
            }
        }
    }

    func revealAcceptedComment(
        _ postedRpid: Int,
        replyingTo target: CommentResult.CommentItem?,
        model: VideoDetailViewModel,
        sourceIsCurrent: () -> Bool
    ) {
        guard sourceIsCurrent(), isActiveVideoRoute,
              let source = model.currentCommentSource else { return }
        openComments()
        if let target {
            let root = model.comments.first(where: { $0.rpid == target.rpid }) ?? target
            openCommentThread(CommentThreadTarget(
                oid: source.aid, type: 1, root: root, highlightRpid: postedRpid
            ))
        } else if model.comments.contains(where: { $0.rpid == postedRpid }) {
            commentTargetRpid = postedRpid
        }
    }

    func makePortraitFullscreenCommentsSheet() -> PortraitFullscreenCommentsSheet {
        let model = viewModel
        let requestedID = videoID
        let lease = model.playerLease
        let coordinator = coordinator
        return PortraitFullscreenCommentsSheet(
            model: model,
            requestedVideoID: requestedID,
            coordinator: coordinator,
            isRouteActive: {
                isActiveVideoRoute && videoID == requestedID && model.playerLease == lease
                    && lease.map { player.isCurrentOwner($0) } == true
            },
            composer: composer,
            onNavigateRoute: { route in
                if player.isFullscreen { player.exitFullscreen() }
                coordinator.navigate(to: route)
            },
            onCommentPosted: {
                syncPortraitFullscreenContext()
            },
            onCommentCountChanged: {
                syncPortraitFullscreenContext()
            },
            onRetryUnavailable: {
                Task { await activateIfNeeded(settlesNavigationAdmission: false) }
            }
        )
    }
}

struct PortraitFullscreenCommentsSheet: View {
    static let defaultCompactHeightFraction: CGFloat = 0.70
    static let defaultCompactDetent: PresentationDetent = .fraction(defaultCompactHeightFraction)

    @AppMotion private var motion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var sheetIsPresented
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.portraitCommentsDrawer) private var portraitDrawer

    let model: VideoDetailViewModel
    let requestedVideoID: VideoID
    let coordinator: AppCoordinator
    let isRouteActive: @MainActor () -> Bool
    let composer: VideoCommentComposerState
    let onNavigateRoute: @MainActor (Route) -> Void
    let onCommentPosted: @MainActor () -> Void
    var onCommentCountChanged: (@MainActor () -> Void)? = nil
    var onRetryUnavailable: (@MainActor () -> Void)? = nil

    @State private var commentPresentation = CommentZoomPresentation()
    @State private var replyPresentation = CommentZoomPresentation()
    @State private var showThread: CommentThreadTarget?
    @State private var commentTargetRpid: Int?
    @State private var highlightedCommentRpid: Int?
    @State private var previewImages: ImagePreviewItem?
    @State private var commentLinkLifetime = ContentLinkLifetime()
    @State private var selectedDetent: PresentationDetent = Self.defaultCompactDetent
    @State private var isFeedActivated = false

    private var isContainerPresented: Bool {
        portraitDrawer?.isPresented ?? sheetIsPresented
    }

    private var isComposerEligible: Bool {
        AuthManager.shared.isLoggedIn && !model.commentsClosed
    }

    private var usesRegularPadFormSheet: Bool {
        guard DeviceCapability.supportsPadFormSheetPresentation else { return false }
        let windowClass = AppWindowMetrics.current?.traitCollection.horizontalSizeClass ?? .unspecified
        if windowClass != .unspecified {
            return windowClass == .regular
        }
        return horizontalSizeClass == .regular
    }

    var body: some View {
        let core = ObservedModel(model) { observedModel in
            ZStack {
                rootCommentsContent(model: observedModel)
                if let target = showThread {
                    commentThreadInline(target, model: observedModel)
                        .background(Color(.systemBackground).ignoresSafeArea())
                        .transition(.move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(Color(.systemBackground).ignoresSafeArea())
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(motion.animation(normal: .snappy(duration: 0.24, extraBounce: 0)), value: showThread?.id)
        }
        .environment(coordinator)
        .imagePreview(item: $previewImages)
        .accentContentBoundary()

        return adaptiveDetentPresentation(core)
            .onAppear {
                handleContainerPresentationChange(isContainerPresented)
            }
            .task {
                guard !isFeedActivated else { return }
                // Let the drawer's GPU slide-up start cleanly on Frame 0 before mounting
                // the collection view & self-sizing comment cells (persistent host keeps it warm after).
                try? await Task.sleep(for: .milliseconds(25))
                if !Task.isCancelled {
                    isFeedActivated = true
                }
            }
            .onChange(of: portraitDrawer?.isPresented ?? sheetIsPresented) { _, presented in
                handleContainerPresentationChange(presented)
            }
            .onChange(of: showThread?.id) { _, threadID in
                portraitDrawer?.allowsInteractiveDismissal = (threadID == nil)
            }
            .onChange(of: composer.isExpanded) { _, expanded in
                if expanded {
                    if let portraitDrawer {
                        portraitDrawer.setExpanded(true, animated: true)
                    } else if !usesRegularPadFormSheet {
                        selectedDetent = .large
                    }
                }
            }
            .onChange(of: model.currentCommentSource) { _, source in
                handleCommentSourceChange(source)
            }
            .onChange(of: model.commentTotal) { _, _ in
                onCommentCountChanged?()
            }
            .onChange(of: PlayerViewModel.shared.pendingSeekTarget) { _, target in
                handleObservedSeekTargetChange(target)
            }
            .onDisappear {
                cleanupOnDismiss()
            }
    }

    private func handleContainerPresentationChange(_ presented: Bool) {
        if presented {
            commentLinkLifetime.invalidate()
            commentPresentation.isPresented = true
            portraitDrawer?.allowsInteractiveDismissal = (showThread == nil)
            triggerInitialCommentRecoveryIfNeeded()
        } else {
            cleanupOnDismiss()
        }
    }

    private func cleanupOnDismiss() {
        commentPresentation.isPresented = false
        commentLinkLifetime.invalidate()
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        if isRouteActive() {
            if let showThread { finishCommentThreadDismissal(showThread.id) }
            composer.collapse(motion: motion)
        }
    }

    private func rootCommentsContent(model observedModel: VideoDetailViewModel) -> some View {
        VStack(spacing: 0) {
            portraitCommentSheetHeader(model: observedModel)
            ZStack(alignment: .top) {
                if isFeedActivated {
                    commentList(model: observedModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(PortraitCommentsSheetLinkHandoff { url, context in
                            openSheetURL(url, context: context)
                        })
                        .contentLinks(isCurrent: {
                            isRouteActive() && observedModel.hasCommentSource(for: requestedVideoID)
                        })
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                } else {
                    Color(.systemBackground)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VideoDetailComposerDismissScrim(composer: composer, isActive: showThread == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                feedbackAndComposer(model: observedModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(showThread == nil)
        .accessibilityHidden(showThread != nil)
    }

    @ViewBuilder
    private func adaptiveDetentPresentation<Content: View>(_ content: Content) -> some View {
        if portraitDrawer != nil {
            content
        } else if usesRegularPadFormSheet {
            content
                .appStandardSheetSurface()
                .appAdaptiveSheet(padSizing: .form)
        } else {
            content
                .appStandardSheetSurface()
                .presentationDetents([Self.defaultCompactDetent, .large], selection: $selectedDetent)
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationCornerRadius(24)
        }
    }

    private func triggerInitialCommentRecoveryIfNeeded() {
        guard isRouteActive(), model.videoInfo != nil,
              !model.commentsClosed,
              model.comments.isEmpty,
              !model.isLoadingComments,
              !model.commentsAwaitingInitialResponse,
              !model.commentsReadyForNavigation,
              model.hasCommentSource(for: requestedVideoID),
              let req = model.prepareCommentRequest(purpose: .initial, from: model.currentCommentSource) else {
            return
        }
        Task { await model.performCommentRequest(req) }
    }

    private func handleCommentSourceChange(_ source: VideoDetailViewModel.CommentSource?) {
        composer.collapseImmediatelyIfSourceCleared(source)
        if let showThread,
           showThread.type != 1
            || showThread.oid != source?.aid
            || composer.replyCommentSource != source {
            replyPresentation.cancelPendingAction()
            replyPresentation.isPresented = false
            self.showThread = nil
            composer.replyCommentSource = nil
            replyPresentation.anchors.sourceProvider = nil
        }
    }

    private func handleObservedSeekTargetChange(_ target: TimeInterval?) {
        let player = PlayerViewModel.shared
        guard target != nil,
              commentPresentation.isPresented,
              player.mode.isSeekable,
              player.currentURL != nil,
              player.hasRenderedFirstFrame,
              player.lastSeekRequest != nil else { return }
        revealVideoAfterTimestampSeek()
    }

    private func revealVideoAfterTimestampSeek() {
        composer.collapse(motion: motion)
        AppWindowMetrics.current?.endEditing(true)
        if let portraitDrawer {
            portraitDrawer.setExpanded(false, animated: true)
            return
        }
        guard !usesRegularPadFormSheet, selectedDetent != Self.defaultCompactDetent else { return }
        withAnimation(motion.animation(normal: .snappy(duration: 0.25))) {
            selectedDetent = Self.defaultCompactDetent
        }
    }

    private func portraitCommentSheetHeader(model: VideoDetailViewModel) -> some View {
        let count = model.videoInfo != nil ? max(model.commentTotal, model.videoInfo?.stat.reply ?? 0) : 0
        let source = model.currentCommentSource
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Comments")
                        .appFont(.sectionTitle)
                        .fontWeight(.semibold)
                    if count > 0 {
                        Text(FormatUtils.viewCount(count))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.videoInfo != nil && !model.commentsClosed {
                    CommentSortBar(selection: model.commentSort) { sort in
                        guard isRouteActive(), model.hasCommentSource(for: requestedVideoID),
                              model.currentCommentSource == source,
                              let request = model.prepareCommentSort(sort, from: source) else { return }
                        Task { await model.performCommentRequest(request) }
                    }
                }
                CommentHeaderCircleButton(
                    systemName: "xmark",
                    accessibilityLabel: "Close comments",
                    anchors: commentPresentation.anchors,
                    role: .closeControl,
                    action: dismissCommentSheet
                )
            }
            .padding(.horizontal, 16)
            .padding(.top, (portraitDrawer != nil || !usesRegularPadFormSheet) ? 18 : 10)
            .padding(.bottom, 8)
            Divider()
                .opacity(0.35)
        }
        .contentShape(Rectangle())
    }

    private func commentThreadInline(
        _ target: CommentThreadTarget,
        model: VideoDetailViewModel
    ) -> some View {
        let lifetime = commentLinkLifetime.capture()
        return VStack(spacing: 0) {
            CommentThreadHeader(
                isWideLayout: usesRegularPadFormSheet,
                anchors: replyPresentation.anchors,
                onBack: closeCommentThread,
                onClose: dismissCommentSheet
            )
            CommentThreadView(
                oid: target.oid,
                rootComment: target.root,
                highlightRpid: target.highlightRpid,
                type: target.type,
                upMid: model.videoInfo?.owner.mid,
                isStandalonePage: false,
                onAvatarTap: { mid in
                    navigateFromSheet(to: .userSpace(mid))
                },
                onComposerExpansionChanged: { expanded in
                    if expanded {
                        if let portraitDrawer {
                            portraitDrawer.setExpanded(true, animated: true)
                        } else if !usesRegularPadFormSheet {
                            selectedDetent = .large
                        }
                    }
                },
                isNavigationCurrent: {
                    lifetime.isCurrent() && isRouteActive() && isContainerPresented
                        && commentPresentation.isPresented && replyPresentation.isPresented
                        && showThread?.id == target.id && composer.replyCommentSource == model.currentCommentSource
                },
                retainedStore: composer.threadStore(for: target)
            )
            .id(target.id)
            .modifier(PortraitCommentsSheetLinkHandoff { url, context in
                openSheetURL(url, context: context)
            })
            .contentLinks(isCurrent: {
                isRouteActive() && replyPresentation.isPresented && showThread?.id == target.id
                    && composer.replyCommentSource == model.currentCommentSource
            })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func commentList(model: VideoDetailViewModel) -> some View {
        let source = model.currentCommentSource
        let eligible = AuthManager.shared.isLoggedIn && !model.commentsClosed
        let bottomClearance: CGFloat = usesRegularPadFormSheet
            ? (eligible ? 108 : 28)
            : (eligible ? 96 : 24)
        let unavailableMessage = (model.videoInfo == nil && !model.isLoading) ? model.error : nil
        let unavailableFingerprint = unavailableMessage.map { message in
            VideoUnavailableFingerprint(
                message: message,
                symbolName: model.unavailability?.symbolName ?? "exclamationmark.triangle",
                isRetryable: model.unavailability?.isRetryable ?? true
            )
        }
        return VideoDetailCommentList(
            model: model,
            requestedID: requestedVideoID,
            highlightedRpid: highlightedCommentRpid,
            scrollToRpid: commentTargetRpid,
            headerView: nil,
            headerFingerprint: nil,
            showsInitialVideoSkeletons: true,
            closedTopPadding: 40,
            bottomClearance: bottomClearance,
            showsScrollIndicators: true,
            actions: rowActions,
            unavailableView: unavailableMessage.map { message in
                AnyView(VideoDetailUnavailableStateView(
                    message: message,
                    unavailability: model.unavailability,
                    onRetry: { onRetryUnavailable?() }
                ))
            },
            unavailableFingerprint: unavailableFingerprint,
            onRefresh: {
                guard isRouteActive(), model.hasCommentSource(for: requestedVideoID),
                      let request = model.prepareCommentRefresh(from: source) else { return false }
                await model.performCommentRequest(request)
                return false
            },
            onScrollOffsetChange: nil
        )
        .task(id: commentTargetRpid) {
            guard let target = commentTargetRpid else { return }
            highlightedCommentRpid = target
            try? await Task.sleep(for: .milliseconds(2800))
            guard !Task.isCancelled, highlightedCommentRpid == target else { return }
            highlightedCommentRpid = nil
            commentTargetRpid = nil
        }
    }

    private func feedbackAndComposer(model: VideoDetailViewModel) -> some View {
        let visibleToast = model.toast.flatMap { $0.style == .error ? nil : $0 }
        let showsInput = isContainerPresented && commentPresentation.isPresented && showThread == nil && isComposerEligible
        let submissionNavigation = CommentSubmissionNavigation(lifetime: commentLinkLifetime, coordinator: coordinator)
        let navigationIsCurrent: @MainActor () -> Bool = {
            submissionNavigation.isCurrent(in: coordinator) && isRouteActive()
                && isContainerPresented && commentPresentation.isPresented
                && showThread == nil && !replyPresentation.isPresented
        }
        return VStack(spacing: 10) {
            Group {
                if let toast = visibleToast {
                    ToastView(message: toast)
                }
            }
            .animation(motion.feedbackAnimation(normal: .spring(duration: 0.3)), value: visibleToast)

            if showsInput {
                VideoDetailCommentComposerBar(
                    composer: composer,
                    model: model,
                    commentPresentation: commentPresentation,
                    requestedVideoID: requestedVideoID,
                    usesFeedWidth: DeviceCapability.supportsPadDetailSplit,
                    ignoresContainerBottomSafeArea: false,
                    showsCommentInput: { presented in
                        presented && showThread == nil && isComposerEligible
                    },
                    isModelCurrent: { navigationIsCurrent() && model.hasCommentSource(for: requestedVideoID) },
                    onRevealPostedComment: { postedRpid, target, postedModel, sourceIsCurrent in
                        guard sourceIsCurrent(),
                              let source = postedModel.currentCommentSource else { return }
                        onCommentPosted()
                        onCommentCountChanged?()
                        guard navigationIsCurrent() else { return }
                        if let target {
                            let root = postedModel.comments.first(where: { $0.rpid == target.rpid }) ?? target
                            openCommentThread(CommentThreadTarget(
                                oid: source.aid, type: 1, root: root, highlightRpid: postedRpid
                            ))
                        } else if postedModel.comments.contains(where: { $0.rpid == postedRpid }) {
                            commentTargetRpid = postedRpid
                        }
                    }
                )
            }
        }
    }

    private var rowActions: VideoDetailCommentRowActions {
        VideoDetailCommentRowActions(
            isRouteActive: isRouteActive,
            currentVideoID: { requestedVideoID },
            reply: { target in
                composer.beginReply(
                    to: target,
                    aid: model.videoInfo?.aid ?? 0,
                    motion: motion
                )
            },
            openThread: { target in
                openCommentThread(target)
            },
            previewImages: { item in previewImages = item },
            onAvatarTap: { mid in
                navigateFromSheet(to: .userSpace(mid))
            },
            onCommentCountChanged: {
                onCommentCountChanged?()
            }
        )
    }

    private func openCommentThread(_ target: CommentThreadTarget) {
        guard isRouteActive(), let source = model.currentCommentSource,
              source.aid == target.oid, target.type == 1 else { return }
        replyPresentation.cancelPendingAction()
        commentLinkLifetime.invalidate()
        coordinator.contentLinks.cancel()
        composer.collapse(motion: motion)
        replyPresentation.anchors.sourceProvider = { nil }
        composer.replyCommentSource = source
        showThread = target
        replyPresentation.isPresented = true
    }

    private func closeCommentThread() {
        replyPresentation.cancelPendingAction()
        replyPresentation.isPresented = false
        let threadID = showThread?.id
        finishCommentThreadDismissal(threadID)
    }

    private func finishCommentThreadDismissal(_ threadID: CommentThreadTarget.Identity?) {
        guard !replyPresentation.isPresented, showThread?.id == threadID else { return }
        if threadID != nil { commentLinkLifetime.invalidate() }
        showThread = nil
        composer.replyCommentSource = nil
        replyPresentation.anchors.sourceProvider = nil
    }

    private func openSheetURL(
        _ url: URL,
        context: ContentLinkContext?
    ) -> OpenURLAction.Result {
        if EmoteText.seekSeconds(from: url) != nil {
            EmoteText.handleSeekURL(url)
            revealVideoAfterTimestampSeek()
            return .handled
        }
        guard let origin = coordinator.contentLinkOrigin(context) else { return .discarded }
        coordinator.contentLinks.open(url, context: origin) { route in
            origin.beforeNavigate()
            navigateFromSheet(to: route)
        }
        return .handled
    }

    private func dismissCommentSheet() {
        commentLinkLifetime.invalidate()
        commentPresentation.isPresented = false
        if let portraitDrawer {
            portraitDrawer.dismiss()
        } else {
            dismiss()
        }
    }

    private func navigateFromSheet(to route: Route) {
        guard isRouteActive() else { return }
        composer.collapse(motion: motion)
        AppWindowMetrics.current?.endEditing(true)
        dismissCommentSheet()
        onNavigateRoute(route)
    }
}

private struct CommentThreadLinkHandoff: ViewModifier {
    @Environment(\.contentLinkContext) private var context
    @Environment(\.openURL) private var upstream
    let open: @MainActor (URL, ContentLinkContext) -> OpenURLAction.Result

    func body(content: Content) -> some View {
        content
            .environment(\.contentLinkDefersToParent, true)
            .environment(\.openURL, OpenURLAction { url in
                if BiliURLParser.handlesContent(url) {
                    guard let context else { return .discarded }
                    return open(url, context)
                }
                upstream(url)
                return .handled
            })
    }
}

private struct PortraitCommentsSheetLinkHandoff: ViewModifier {
    @Environment(\.contentLinkContext) private var context
    @Environment(\.openURL) private var upstream
    let open: @MainActor (URL, ContentLinkContext?) -> OpenURLAction.Result

    func body(content: Content) -> some View {
        content
            .environment(\.contentLinkDefersToParent, true)
            .environment(\.openURL, OpenURLAction { url in
                if EmoteText.seekSeconds(from: url) != nil || BiliURLParser.handlesContent(url) {
                    return open(url, context)
                }
                upstream(url)
                return .handled
            })
    }
}

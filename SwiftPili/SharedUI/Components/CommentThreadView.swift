import SwiftUI
import UIKit

struct CommentThreadTarget: Identifiable {
    struct Identity: Hashable {
        let oid: Int
        let type: Int
        let rootRpid: Int
    }

    let oid: Int
    let type: Int
    let root: CommentResult.CommentItem
    var highlightRpid: Int?

    var id: Identity { Identity(oid: oid, type: type, rootRpid: root.rpid) }
}

struct CommentThreadView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.commentThreadNavigationSession) private var navigationSession
    private var isRegularWidth: Bool { sizeClass == .regular }

    let oid: Int
    let rootComment: CommentResult.CommentItem
    var highlightRpid: Int?
    var type: Int = 1
    var upMid: Int?
    var isStandalonePage = true
    var onAvatarTap: ((Int) -> Void)?
    var onComposerExpansionChanged: ((Bool) -> Void)? = nil
    var isNavigationCurrent: () -> Bool = { true }
    var onNavigationExit: (() -> Void)? = nil

    var retainedStore: CommentThreadStore?
    @State private var localStore = CommentThreadStore()

    private var thread: CommentThreadStore { retainedStore ?? localStore }

    private struct ComposerCapture {
        let store: CommentThreadStore
        let source: CommentThreadStore.Context
        let context: CommentComposerUploadOwner.Context
        let navigation: CommentThreadNavigationSession?
    }
    @State private var didScrollToHighlight = false
    @State private var isLocatingHighlight = false
    @State private var locatedHighlightRpid: Int?
    @State private var highlightedReplyRpid: Int?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var previewImages: ImagePreviewItem?
    @State private var isComposerExpanded = false
    @State private var composerFocus = CommentComposerFocus()
    @AppMotion private var motion
    @Environment(AppCoordinator.self) private var coordinator

    private var navigationAllowsInteraction: Bool {
        navigationSession?.isActive != false && isNavigationCurrent()
    }

    private var threadContext: CommentThreadStore.Context {
        CommentThreadStore.Context(oid: oid, root: rootComment, type: type)
    }

    private func openProfile(_ mid: Int) {
        guard mid > 0 else { return }
        if let onAvatarTap {
            onAvatarTap(mid)
        } else {
            coordinator.navigate(to: .userSpace(mid))
        }
    }

    var body: some View {
        accentedBody.accentContentBoundary()
            .contentLinks()
            .appNoticeOverlay(bottomPadding: 64)
            .contentFilterUndoToastOverlay(
                bottomPadding: (AuthManager.shared.isLoggedIn && oid > 0 && !thread.commentsClosed) ? 92 : 24
            )
    }

    @ViewBuilder
    private var accentedBody: some View {
        let composer = composerCapture
        let listReceipt = thread.listReceipt
        let headerItems = threadHeaderItems(composer: composer)
        let filterStore = LocalContentFilterStore.shared
        let _ = (
            filterStore.revision,
            filterStore.collapseFilteredComments,
            BlocklistManager.shared.isEnabled,
            BlocklistManager.shared.blockedMids.count
        )
        let visibleReplies = CommentAIFilterEngine.shared
            .visibleComments(from: thread.replies, upMid: upMid)
            .filter {
                !filterStore.shouldHideCommentCompletely(
                    mid: $0.mid,
                    content: $0.content.displayMessage
                )
            }
        let replyItems = visibleReplies.map { reply in
            UIKitCommentFeedItem(
                comment: reply,
                extraFingerprint: AnyHashableSendable(thread.commentsClosed),
                prefetchAvatarPointSize: 30,
                nativeRow: { replyRow(reply, composer: composer) }
            )
        }
        let showsInitialSkeletons = !thread.commentsClosed
            && thread.replies.isEmpty
            && (thread.isLoading || (!thread.loadFeedback.hasLoaded && thread.loadFeedback.failure == nil))
        let hasMoreReplies = thread.totalReplies.map { thread.replies.count < $0 } ?? !thread.loadFeedback.hasLoaded
        let showsFooter = !showsInitialSkeletons && (
            thread.commentsClosed || thread.isLoading || thread.loadFeedback.failure != nil
                || thread.replies.isEmpty || hasMoreReplies
        )
        let composerVisible = AuthManager.shared.isLoggedIn && oid > 0 && !thread.commentsClosed
        let nativeFooter = nativeFooterView(isVisible: showsFooter, hasMore: hasMoreReplies)

        UIKitCommentFeedCollectionView(
            headerItems: headerItems,
            items: replyItems,
            nativeFooter: nativeFooter,
            footerFingerprint: showsFooter ? AnyHashableSendable(ThreadFooterFingerprint(
                commentsClosed: thread.commentsClosed,
                hasLoaded: thread.loadFeedback.hasLoaded,
                failure: thread.loadFeedback.failure,
                isLoading: thread.isLoading,
                isEmpty: thread.replies.isEmpty,
                hasMore: hasMoreReplies
            )) : nil,
            skeletonCount: showsInitialSkeletons ? 4 : 0,
            highlightedItemID: highlightedReplyRpid.map(AnyHashableSendable.init),
            scrollToItemID: locatedHighlightRpid.map(AnyHashableSendable.init),
            scrollToPosition: .centeredVertically,
            showsItemDividers: true,
            dividerLeadingInset: 40,
            itemSpacing: 8,
            headerSpacing: 8,
            horizontalInset: AppSpacing.l,
            topInset: AppSpacing.l,
            bottomClearance: composerVisible ? (isStandalonePage ? 88 : 112) : AppSpacing.l,
            ignoresBottomSafeArea: true,
            keyboardDismissMode: .interactive,
            thresholdOffset: 4,
            onRefresh: {
                guard let request = thread.prepareRefresh(in: threadContext) else { return false }
                await thread.perform(request)
                return false
            },
            onWillDisplayItemAt: { _ in
                guard let request = thread.prepareMore(in: threadContext, from: listReceipt) else { return }
                Task { await thread.perform(request) }
            }
        )
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .modifier(CommentThreadSurfaceBackground(isStandalonePage: isStandalonePage))
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if composerVisible, isComposerExpanded {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        composerFocus.dismiss()
                        isComposerExpanded = false
                    }
            }
        }
        .overlay(alignment: .top) {
            if isLocatingHighlight {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Locating comment…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if composerVisible {
                threadComposer(composer: composer)
            }
        }
        .task {
            let generation = thread.requestGeneration
            if !thread.loadFeedback.hasLoaded, thread.loadFeedback.failure == nil {
                await thread.loadMore(in: threadContext)
            }
            await scrollToHighlight(generation: generation)
        }
        .onAppear {
            if let onNavigationExit { navigationSession?.setExitHandler(onNavigationExit) }
        }
        .onChange(of: navigationAllowsInteraction) { _, active in
            guard !active else { return }
            composerFocus.dismiss()
            isComposerExpanded = false
        }
        .onDisappear {
            highlightClearTask?.cancel()
            highlightClearTask = nil
        }
        .imagePreview(item: $previewImages)
        .onChange(of: isComposerExpanded) { _, expanded in
            onComposerExpansionChanged?(expanded)
        }
    }

    private var ignoresComposerContainerBottomSafeArea: Bool {
        guard !isStandalonePage, sizeClass != .regular else { return false }
        if DeviceCapability.supportsPadFormSheetPresentation,
           AppWindowMetrics.current?.traitCollection.horizontalSizeClass == .regular {
            return false
        }
        return true
    }

    private func threadComposer(composer: ComposerCapture) -> some View {
        let draft = composer.store.draftAccess(in: composer.source, expected: composer.context)
        return CollapsibleComposer(
            text: draft.text,
            pictures: draft.pictures,
            placeholder: CommentComposerBar.replyPlaceholder(
                to: thread.replyTarget?.member.uname ?? rootComment.member.uname
            ),
            replyBanner: thread.replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
            isSending: thread.isSending,
            sendFeedback: composerCanInteract(composer) ? thread.sendFeedback : nil,
            sendCooldown: thread.sendCooldown,
            focus: composerFocus,
            onCancelReply: {
                guard composerCanInteract(composer) else { return }
                var shouldCollapse = false
                withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
                    composer.store.cancelReply(in: composer.source)
                    let hasDraft = !composer.store.commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !composer.store.commentPictures.isEmpty
                    if !hasDraft {
                        isComposerExpanded = false
                        shouldCollapse = true
                    }
                }
                if shouldCollapse {
                    composerFocus.dismiss()
                }
            },
            onSend: { sendReply(from: composer) },
            onCheckDelivery: {
                guard composerCanInteract(composer), draft.isEditorCurrent() else { return }
                composerFocus.dismiss()
                isComposerExpanded = false
                if let request = composer.store.prepareRefresh(in: composer.source) {
                    Task {
                        let result = await composer.store.perform(request)
                        guard result.signature != nil, composerCanInteract(composer), draft.isEditorCurrent() else { return }
                        composer.store.acknowledgeDeliveryCheck(in: composer.source, expected: composer.context)
                    }
                }
            },
            uploadScope: draft.uploadScope,
            isInteractionCurrent: { composerCanInteract(composer) && draft.isEditorCurrent() },
            selection: draft.selection,
            expansion: $isComposerExpanded,
            ignoresContainerBottomSafeArea: ignoresComposerContainerBottomSafeArea
        )
    }

    private func threadHeaderItems(composer: ComposerCapture) -> [UIKitCommentFeedItem] {
        let rootItem = UIKitCommentFeedItem(comment: rootComment, nativeRow: {
            CommentRowView(
                comment: rootComment, upMid: upMid, showsInlineReplies: false, bypassContentFilter: true,
                onReply: { _ in beginReply(to: nil, from: composer) },
                onImageTap: { previewImages = $0 }, onAvatarTap: onAvatarTap
            )
        })
        let subheaderFingerprint = ThreadSubheaderFingerprint(
            replyTotal: rootComment.rcount + thread.postedCount
        )
        let subheaderItem = UIKitCommentFeedItem(
            id: "thread-replies-header", fingerprint: subheaderFingerprint,
            nativeView: { CommentThreadHeader.makeSubtitle(count: rootComment.rcount + thread.postedCount) }
        )
        return [rootItem, subheaderItem]
    }

    private func nativeFooterView(isVisible: Bool, hasMore: Bool) -> (@MainActor () -> UIView)? {
        guard isVisible else { return nil }
        return { threadFooterView(hasMore: hasMore) }
    }

    private func threadFooterView(hasMore: Bool) -> UIView {
        if thread.commentsClosed {
            CommentLoadFeedbackView.closed("Replies are unavailable", symbol: "bubble.left.and.bubble.right")
        } else {
            CommentLoadFeedbackView(
                feedback: thread.loadFeedback,
                isLoading: thread.isLoading,
                isEmpty: thread.replies.isEmpty,
                hasMore: hasMore,
                retry: retryReplies
            ).makeView()
        }
    }

    private func retryReplies() {
        guard let request = thread.prepareRetry(in: threadContext) else { return }
        Task { await thread.perform(request) }
    }

    private func replyRow(_ reply: CommentResult.CommentItem, composer: ComposerCapture) -> CommentRowView {
        CommentRowView(
            comment: reply, upMid: upMid, showsInlineReplies: false,
            onReply: AuthManager.shared.isLoggedIn && !thread.commentsClosed ? { _ in beginReply(to: reply, from: composer) } : nil,
            onImageTap: { previewImages = $0 }, onAvatarTap: openProfile,
            onDelete: { thread.removeReply(rpid: reply.rpid) }, avatarSize: 30, showsPinned: false, isThreadReply: true
        )
    }

    // MARK: - In-place reply composer

    private func beginReply(to target: CommentResult.CommentItem?, from captured: ComposerCapture) {
        guard composerCanInteract(captured) else { return }
        onComposerExpansionChanged?(true)
        if isComposerExpanded {
            withAnimation(motion.animation(normal: CollapsibleComposer.composerExpandAnimation)) {
                captured.store.beginReply(to: target, in: captured.source)
            }
        } else {
            captured.store.beginReply(to: target, in: captured.source)
            isComposerExpanded = true
        }
        composerFocus.request()
    }
}

private extension CommentThreadView {
    private var composerCapture: ComposerCapture {
        ComposerCapture(
            store: thread, source: threadContext, context: thread.composerContext, navigation: navigationSession
        )
    }

    private func composerIsCurrent(_ captured: ComposerCapture) -> Bool {
        thread === captured.store && oid == captured.source.oid && type == captured.source.type
            && rootComment.rpid == captured.source.root.rpid
            && captured.store.composerIsCurrent(in: captured.source, expected: captured.context)
    }

    private func composerCanInteract(_ captured: ComposerCapture) -> Bool {
        captured.navigation?.isActive != false && isNavigationCurrent()
            && composerIsCurrent(captured) && !captured.store.commentsClosed
    }

    private func sendReply(from captured: ComposerCapture) {
        guard composerCanInteract(captured) else { return }
        captured.store.sendReply(in: captured.source, expectedComposer: captured.context) {
            guard composerCanInteract(captured) else { return }
            composerFocus.dismiss()
            isComposerExpanded = false
        }
    }

    private enum HighlightExit: String {
        case found
        case targetIsRoot = "target-is-root"
        case endOfThread = "eof"
        case cancelled
        case superseded
        case unavailable
        case repeatedResponse = "repeated-page"
        case noProgress = "no-progress"
        case requestFailed = "request-failed"
    }

    private func scrollToHighlight(generation: UInt64) async {
        guard !didScrollToHighlight, let target = highlightRpid else { return }
        didScrollToHighlight = true
        guard highlightMayContinue(generation: generation, target: target, pages: 0, detail: nil) else { return }

        guard target != rootComment.rpid else {
            applyLocatedHighlight(target, generation: generation, pages: 0, detail: nil)
            logHighlight(.targetIsRoot, target: target, pages: 0, detail: nil)
            return
        }

        if !thread.replies.contains(where: { $0.rpid == target }) {
            isLocatingHighlight = true
        }
        defer { isLocatingHighlight = false }

        var pagesFetched = 0
        var consecutiveStalls = 0
        var lastSignature: String?
        var repeatedSignatures = 0

        while !thread.replies.contains(where: { $0.rpid == target }) {
            guard highlightMayContinue(
                generation: generation, target: target, pages: pagesFetched, detail: lastSignature
            ) else { return }
            if let total = thread.totalReplies, thread.replies.count >= total {
                logHighlight(.endOfThread, target: target, pages: pagesFetched,
                             detail: "loaded=\(thread.replies.count)/\(total)")
                AppNoticeCenter.shared.show(String(localized: "Target reply is unavailable"), style: .warning)
                return
            }

            let outcome = await thread.loadMore(in: threadContext)
            guard highlightMayContinue(
                generation: generation, target: target, pages: pagesFetched, detail: lastSignature
            ) else { return }

            switch outcome {
            case .failed, .cancelled, .superseded, .closed:
                logHighlight(highlightExit(for: outcome), target: target, pages: pagesFetched,
                             detail: lastSignature)
                if case .failed = outcome {
                    AppNoticeCenter.shared.show(String(localized: "Target reply is unavailable"), style: .warning)
                }
                return

            case .skipped:
                consecutiveStalls += 1

            case .advanced(let signature), .stalled(let signature):
                pagesFetched += 1
                if case .advanced = outcome {
                    consecutiveStalls = 0
                } else {
                    consecutiveStalls += 1
                }
                guard !isRepeat(signature, of: &lastSignature, count: &repeatedSignatures) else {
                    logHighlight(.repeatedResponse, target: target,
                                 pages: pagesFetched, detail: signature)
                    AppNoticeCenter.shared.show(String(localized: "Target reply is unavailable"), style: .warning)
                    return
                }
            }

            guard consecutiveStalls <= Self.highlightStallTolerance else {
                logHighlight(.noProgress, target: target, pages: pagesFetched,
                             detail: lastSignature)
                AppNoticeCenter.shared.show(String(localized: "Target reply is unavailable"), style: .warning)
                return
            }
            if consecutiveStalls > 0 {
                try? await Task.sleep(for: .milliseconds(120))
            }
        }

        applyLocatedHighlight(target, generation: generation, pages: pagesFetched, detail: lastSignature)
    }

    private func applyLocatedHighlight(_ target: Int, generation: UInt64, pages: Int, detail: String?) {
        guard highlightMayContinue(generation: generation, target: target, pages: pages, detail: detail) else { return }
        locatedHighlightRpid = target
        highlightedReplyRpid = target
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2800))
            guard !Task.isCancelled else { return }
            highlightedReplyRpid = nil
        }
        logHighlight(.found, target: target, pages: pages, detail: detail)
    }

    private func highlightMayContinue(generation: UInt64, target: Int, pages: Int, detail: String?) -> Bool {
        let exit: HighlightExit?
        if Task.isCancelled {
            exit = .cancelled
        } else if thread.requestGeneration != generation {
            exit = .superseded
        } else if thread.commentsClosed {
            exit = .unavailable
        } else {
            exit = nil
        }
        guard let exit else { return true }
        logHighlight(exit, target: target, pages: pages, detail: detail)
        return false
    }

    private func highlightExit(for outcome: CommentThreadStore.PageLoad) -> HighlightExit {
        switch outcome {
        case .cancelled: .cancelled
        case .superseded: .superseded
        case .closed: .unavailable
        case .failed: .requestFailed
        case .advanced, .stalled, .skipped: .noProgress
        }
    }

    private func isRepeat(
        _ signature: String,
        of last: inout String?,
        count: inout Int
    ) -> Bool {
        if signature == last {
            count += 1
        } else {
            count = 0
        }
        last = signature
        return count >= Self.repeatedResponseTolerance
    }

    private func logHighlight(
        _ exit: HighlightExit,
        target: Int,
        pages: Int,
        detail: String?
    ) {
        PlayerLog.log(
            "[CommentThread] highlight root=\(rootComment.rpid) target=\(target) "
            + "exit=\(exit.rawValue) pages=\(pages) replies=\(thread.replies.count)"
            + (detail.map { " \($0)" } ?? "")
        )
    }

    private static let repeatedResponseTolerance = 2

    private static let highlightStallTolerance = 3
}

private struct ThreadSubheaderFingerprint: Hashable, Sendable {
    let replyTotal: Int
}

private struct ThreadFooterFingerprint: Hashable, Sendable {
    let commentsClosed: Bool
    let hasLoaded: Bool
    let failure: CommentLoadFeedback.Failure?
    let isLoading: Bool
    let isEmpty: Bool
    let hasMore: Bool
}

private struct CommentThreadSurfaceBackground: ViewModifier {
    let isStandalonePage: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStandalonePage {
            content.appAmbientBrowseBackground()
        } else {
            content
        }
    }
}

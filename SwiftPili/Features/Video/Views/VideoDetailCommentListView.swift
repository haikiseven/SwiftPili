import SwiftUI
import UIKit

struct VideoDetailCommentRowActions {
    let isRouteActive: () -> Bool
    let currentVideoID: () -> VideoID
    let reply: (CommentResult.CommentItem) -> Void
    let openThread: (CommentThreadTarget) -> Void
    let previewImages: (ImagePreviewItem) -> Void
    var onAvatarTap: ((Int) -> Void)? = nil
    var onCommentCountChanged: (() -> Void)? = nil
}

struct VideoCommentHeaderFingerprint: Hashable, Sendable {
    let replyCount: Int?
    let commentsClosed: Bool
    let commentSort: CommentSort
    let sourceAid: Int?
    let sourceGeneration: UInt64?
}

struct VideoUnavailableFingerprint: Hashable, Sendable {
    let message: String
    let symbolName: String
    let isRetryable: Bool
}

private struct VideoCommentRowFingerprint: Hashable, Sendable {
    let upMid: Int?
    let receiptSourceAid: Int?
    let receiptSourceGeneration: UInt64?
    let receiptSort: CommentSort?
    let receiptLineage: UUID?
    let requestedID: VideoID
}

private enum VideoCommentFooterFingerprint: Hashable, Sendable {
    case unavailable(VideoUnavailableFingerprint)
    case closed(topPadding: CGFloat)
    case feedback(
        hasLoaded: Bool,
        failureCode: Int?,
        isLoading: Bool,
        isEmpty: Bool,
        hasMore: Bool,
        showsMoreButton: Bool,
        sourceAid: Int?,
        sourceGeneration: UInt64?,
        receiptLineage: UUID?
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

@MainActor
private enum VideoCommentVisibleFilterCache {
    struct Key: Equatable {
        let count: Int
        let firstRpid: Int?
        let lastRpid: Int?
        let commentRowsRevision: UInt64
        let receiptLineage: UUID?
        let upMid: Int?
        let localFilterRevision: UInt64
        let collapseFiltered: Bool
        let blocklistEnabled: Bool
        let blockedMids: Set<Int>
        let aiEnabled: Bool
        let aiHideCompletely: Bool
        let aiRevision: Int
    }

    private static var lastKey: Key?
    private static var lastResult: [CommentResult.CommentItem] = []

    static func resolve(
        comments: [CommentResult.CommentItem],
        commentRowsRevision: UInt64,
        receiptLineage: UUID?,
        upMid: Int?,
        filterStore: LocalContentFilterStore,
        blocklistEnabled: Bool,
        blockedMids: Set<Int>,
        aiEngine: CommentAIFilterEngine
    ) -> [CommentResult.CommentItem] {
        guard !comments.isEmpty else { return [] }
        let aiEnabled = aiEngine.isEnabled
        let aiHide = aiEnabled && aiEngine.config.mode == .hideCompletely
        let key = Key(
            count: comments.count,
            firstRpid: comments.first?.rpid,
            lastRpid: comments.last?.rpid,
            commentRowsRevision: commentRowsRevision,
            receiptLineage: receiptLineage,
            upMid: upMid,
            localFilterRevision: filterStore.revision,
            collapseFiltered: filterStore.collapseFilteredComments,
            blocklistEnabled: blocklistEnabled,
            blockedMids: blockedMids,
            aiEnabled: aiEnabled,
            aiHideCompletely: aiHide,
            aiRevision: aiHide ? aiEngine.refinementVersion : 0
        )
        if lastKey == key {
            return lastResult
        }
        let afterAI = aiHide
            ? aiEngine.visibleComments(from: comments, upMid: upMid)
            : comments
        let result: [CommentResult.CommentItem]
        if !filterStore.collapseFilteredComments {
            result = afterAI.filter {
                !filterStore.shouldHideCommentCompletely(
                    mid: $0.mid,
                    content: $0.content.displayMessage
                )
            }
        } else {
            result = afterAI
        }
        lastKey = key
        lastResult = result
        return result
    }
}

struct VideoDetailCommentList: View {
    let model: VideoDetailViewModel
    let requestedID: VideoID
    let highlightedRpid: Int?
    let scrollToRpid: Int?
    let headerView: AnyView?
    let headerFingerprint: VideoCommentHeaderFingerprint?
    let showsInitialVideoSkeletons: Bool
    let closedTopPadding: CGFloat
    let bottomClearance: CGFloat
    let showsScrollIndicators: Bool
    let actions: VideoDetailCommentRowActions
    let unavailableView: AnyView?
    let unavailableFingerprint: VideoUnavailableFingerprint?
    let onRefresh: @MainActor () async -> Bool
    let onScrollOffsetChange: ((CGFloat) -> Void)?

    var body: some View {
        let receipt = model.commentListReceipt
        let receiptSource = receipt?.source
        let commentLinkIsCurrent: @MainActor @Sendable () -> Bool = {
            actions.isRouteActive()
                && actions.currentVideoID() == requestedID
                && receiptSource != nil
                && model.hasCommentSource(for: requestedID)
                && model.currentCommentSource == receiptSource
        }
        let currentComments = model.comments
        let filterStore = LocalContentFilterStore.shared
        let aiEngine = CommentAIFilterEngine.shared
        let blocklist = BlocklistManager.shared
        let blockedMids = blocklist.blockedMids
        let _ = (
            filterStore.revision,
            filterStore.collapseFilteredComments,
            blocklist.isEnabled,
            blockedMids,
            aiEngine.isEnabled
        )
        let visibleComments = VideoCommentVisibleFilterCache.resolve(
            comments: currentComments,
            commentRowsRevision: model.commentRowsRevision,
            receiptLineage: receipt?.lineage,
            upMid: model.videoInfo?.owner.mid,
            filterStore: filterStore,
            blocklistEnabled: blocklist.isEnabled,
            blockedMids: blockedMids,
            aiEngine: aiEngine
        )
        let footer = resolvedFooter(receipt: receipt, visibleCount: visibleComments.count)
        UIKitCommentFeedCollectionView(
            headerItems: headerItems,
            items: commentItems(visibleComments, receipt: receipt),
            footerContent: footer.content,
            nativeFooter: footer.native,
            footerFingerprint: footer.fingerprint,
            skeletonCount: resolvedSkeletonCount,
            highlightedItemID: highlightedRpid.map { AnyHashableSendable($0) },
            scrollToItemID: scrollToRpid.map { AnyHashableSendable($0) },
            showsItemDividers: true,
            dividerLeadingInset: 48,
            itemSpacing: AppSpacing.l,
            headerSpacing: AppSpacing.l,
            horizontalInset: AppSpacing.l,
            topInset: headerView != nil ? AppSpacing.s : AppSpacing.l,
            maxContentWidth: nil,
            bottomClearance: bottomClearance,
            ignoresBottomSafeArea: false,
            showsScrollIndicators: showsScrollIndicators,
            keyboardDismissMode: .interactive,
            thresholdOffset: 4,
            onRefresh: onRefresh,
            onScrollOffsetChange: onScrollOffsetChange,
            onWillDisplayItemAt: { index in
                triggerPagination(
                    at: index,
                    in: visibleComments,
                    unfilteredCount: currentComments.count,
                    receipt: receipt
                )
            }
        )
        .contentLinks(presentsFeedback: false, handlesURLs: true, isCurrent: commentLinkIsCurrent)
    }

    private var headerItems: [UIKitCommentFeedItem] {
        guard let headerView, let headerFingerprint else { return [] }
        return [
            UIKitCommentFeedItem(
                id: "video-comment-header",
                fingerprint: headerFingerprint,
                content: { headerView }
            )
        ]
    }

    private var isCommentAreaOpen: Bool {
        model.videoInfo != nil && !model.commentsClosed
    }

    private var isEmptyInitialCommentLoad: Bool {
        if model.videoInfo == nil {
            return showsInitialVideoSkeletons && unavailableView == nil
        }
        return !model.commentsClosed
            && model.comments.isEmpty
            && (model.isLoadingComments || model.commentsAwaitingInitialResponse)
    }

    private var resolvedSkeletonCount: Int {
        isEmptyInitialCommentLoad ? 6 : 0
    }

    private func commentItems(
        _ comments: [CommentResult.CommentItem],
        receipt: VideoDetailViewModel.CommentListReceipt?
    ) -> [UIKitCommentFeedItem] {
        guard isCommentAreaOpen else { return [] }
        let upMid = model.videoInfo?.owner.mid
        let extra = AnyHashableSendable(VideoCommentRowFingerprint(
            upMid: upMid,
            receiptSourceAid: receipt?.source.aid,
            receiptSourceGeneration: receipt?.source.generation,
            receiptSort: receipt?.sort,
            receiptLineage: receipt?.lineage,
            requestedID: requestedID
        ))
        return comments.map { comment in
            UIKitCommentFeedItem(comment: comment, extraFingerprint: extra, nativeRow: {
                VideoDetailCommentRow(
                    comment: comment,
                    upMid: upMid,
                    receipt: receipt,
                    requestedID: requestedID,
                    model: model,
                    actions: actions
                )
                .configuration
            })
        }
    }

    private func resolvedFooter(
        receipt: VideoDetailViewModel.CommentListReceipt?,
        visibleCount: Int
    ) -> (content: AnyView?, native: (@MainActor () -> UIView)?, fingerprint: AnyHashableSendable?) {
        if let unavailableView, let unavailableFingerprint, model.videoInfo == nil {
            return (
                unavailableView, nil,
                AnyHashableSendable(VideoCommentFooterFingerprint.unavailable(unavailableFingerprint))
            )
        }
        guard model.videoInfo != nil else { return (nil, nil, nil) }
        if model.commentsClosed {
            return (nil, { CommentLoadFeedbackView.closed(top: closedTopPadding + 18) }, AnyHashableSendable(VideoCommentFooterFingerprint.closed(topPadding: closedTopPadding)))
        }
        if isEmptyInitialCommentLoad { return (nil, nil, nil) }
        let source = model.currentCommentSource
        let isLoading = model.isLoadingComments || model.commentsAwaitingInitialResponse
        let hasMore = model.commentsHaveMore
        if !isLoading, model.commentFeedback.failure == nil, !model.comments.isEmpty, !hasMore {
            return (nil, nil, nil)
        }
        let needsShortListMoreButton = hasMore && receipt != nil && visibleCount < 5 && !model.comments.isEmpty
        let feedbackView = CommentLoadFeedbackView(
            feedback: model.commentFeedback,
            isLoading: isLoading,
            isEmpty: model.comments.isEmpty,
            hasMore: hasMore,
            showsMoreButton: needsShortListMoreButton
        ) {
            guard actions.isRouteActive(), actions.currentVideoID() == requestedID,
                  model.hasCommentSource(for: requestedID),
                  let activeSource = model.currentCommentSource else { return }
            if let source, source != activeSource { return }
            let appends = model.commentFeedback.failure == .pagination
                || (model.commentFeedback.failure == nil && receipt != nil && hasMore && !model.comments.isEmpty)
            let request = appends ? model.prepareMoreComments(from: receipt) : model.prepareCommentRefresh(from: activeSource)
            if let request { Task { await model.performCommentRequest(request) } }
        }
        let fingerprint = VideoCommentFooterFingerprint.feedback(
            hasLoaded: model.commentFeedback.hasLoaded,
            failureCode: VideoCommentFooterFingerprint.failureCode(model.commentFeedback.failure),
            isLoading: isLoading,
            isEmpty: model.comments.isEmpty,
            hasMore: hasMore,
            showsMoreButton: needsShortListMoreButton,
            sourceAid: source?.aid,
            sourceGeneration: source?.generation,
            receiptLineage: receipt?.lineage
        )
        return (nil, { feedbackView.makeView() }, AnyHashableSendable(fingerprint))
    }

    private func triggerPagination(
        at index: Int,
        in comments: [CommentResult.CommentItem],
        unfilteredCount: Int,
        receipt: VideoDetailViewModel.CommentListReceipt?
    ) {
        let receiptSource = receipt?.source
        guard actions.isRouteActive(),
              actions.currentVideoID() == requestedID,
              receiptSource != nil,
              model.hasCommentSource(for: requestedID),
              model.currentCommentSource == receiptSource,
              comments.indices.contains(index) else { return }
        let appearingRpid = comments.count < unfilteredCount ? nil : comments[index].rpid
        guard let request = model.prepareMoreComments(
            from: receipt, appearingRpid: appearingRpid
        ) else { return }
        Task { await model.performCommentRequest(request) }
    }
}

@MainActor
private struct VideoDetailCommentRow {
    let comment: CommentResult.CommentItem
    let upMid: Int?
    let receipt: VideoDetailViewModel.CommentListReceipt?
    let requestedID: VideoID
    let model: VideoDetailViewModel
    let actions: VideoDetailCommentRowActions

    var configuration: CommentRowView {
        let model = model
        let source = receipt?.source
        let requestedID = requestedID
        let actions = actions
        let comment = comment
        let sourceIsCurrent: @MainActor @Sendable () -> Bool = {
            actions.isRouteActive()
                && actions.currentVideoID() == requestedID && source != nil
                && model.hasCommentSource(for: requestedID)
                && model.currentCommentSource == source
        }
        let actionIsCurrent: @MainActor @Sendable () -> Bool = { sourceIsCurrent() }
        return CommentRowView(
            comment: comment,
            upMid: upMid,
            onReply: { target in
                guard actionIsCurrent() else { return }
                actions.reply(target)
            },
            onViewThread: { root in
                guard actionIsCurrent() else { return }
                let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root)
                actions.openThread(target)
            },
            onOpenReply: { root, rpid in
                guard actionIsCurrent() else { return }
                let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root, highlightRpid: rpid)
                actions.openThread(target)
            },
            onImageTap: { item in
                guard actionIsCurrent() else { return }
                actions.previewImages(item)
            },
            onAvatarTap: actions.onAvatarTap.map { tap in
                { mid in
                    guard actionIsCurrent() else { return }
                    tap(mid)
                }
            },
            onDelete: {
                guard sourceIsCurrent() else { return }
                model.removeComment(rpid: comment.rpid)
                actions.onCommentCountChanged?()
                model.showToast(String(localized: "Comment deleted"), style: .success)
            }
        )
    }
}

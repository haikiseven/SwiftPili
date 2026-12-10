import SwiftUI
import UIKit

struct VideoDetailComposerDismissScrim: View {
    @AppMotion private var motion
    let composer: VideoCommentComposerState
    let isActive: Bool
    var ignoresSafeArea = false

    var body: some View {
        if isActive, composer.isExpanded {
            let scrim = Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    composer.collapse(motion: motion)
                }
            if ignoresSafeArea {
                scrim.ignoresSafeArea()
            } else {
                scrim
            }
        }
    }
}

struct VideoDetailCommentComposerOverlay: View {
    @AppMotion private var motion
    let composer: VideoCommentComposerState
    let model: VideoDetailViewModel
    let commentPresentation: CommentZoomPresentation
    let requestedVideoID: VideoID
    let isCompactOverlay: Bool
    let showsWideChrome: Bool
    let isWideLayout: Bool
    let stagePresentation: DetailStagePresentation
    let hasActiveThread: Bool
    let isInlineCommentInputEligible: Bool
    let isModelCurrent: @MainActor () -> Bool
    let onRevealPostedComment: @MainActor (
        _ postedRpid: Int,
        _ target: CommentResult.CommentItem?,
        _ model: VideoDetailViewModel,
        _ sourceIsCurrent: @escaping @MainActor () -> Bool
    ) -> Void

    var body: some View {
        VideoDetailCommentPresentationReader(presentation: commentPresentation) { commentsPresented in
            let showsToast = isCompactOverlay
                || (showsWideChrome && stagePresentation == .stage && !hasActiveThread)
            let visibleToast = showsToast
                ? model.toast.flatMap { $0.style == .error ? nil : $0 }
                : nil
            let showsInput = (isCompactOverlay || showsWideChrome)
                && showsCommentInput(for: commentsPresented)
            let usesFeedWidth = !showsWideChrome && DeviceCapability.supportsPadDetailSplit
            VStack(spacing: 10) {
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
                        usesFeedWidth: usesFeedWidth,
                        ignoresContainerBottomSafeArea: isCompactOverlay,
                        showsCommentInput: { showsCommentInput(for: $0) },
                        isModelCurrent: isModelCurrent,
                        onRevealPostedComment: onRevealPostedComment
                    )
                }
            }
        }
    }

    private func showsCommentInput(for commentsPresented: Bool) -> Bool {
        !hasActiveThread && isInlineCommentInputEligible
            && (isWideLayout ? stagePresentation == .stage : commentsPresented)
    }
}

struct VideoDetailCommentComposerBar: View {
    @AppMotion private var motion
    let composer: VideoCommentComposerState
    let model: VideoDetailViewModel
    let commentPresentation: CommentZoomPresentation
    let requestedVideoID: VideoID
    let usesFeedWidth: Bool
    var ignoresContainerBottomSafeArea = false
    let showsCommentInput: @MainActor (Bool) -> Bool
    let isModelCurrent: @MainActor () -> Bool
    let onRevealPostedComment: @MainActor (
        _ postedRpid: Int,
        _ target: CommentResult.CommentItem?,
        _ model: VideoDetailViewModel,
        _ sourceIsCurrent: @escaping @MainActor () -> Bool
    ) -> Void

    var body: some View {
        let captured = composer.capture(model: model, requestedID: requestedVideoID)
        let sourceIdentity = captured.context.sourceIdentity
        CommentComposerMorphContainer(
            isExpanded: composer.isExpanded,
            hasDraft: captured.hasDraft,
            sourceIdentity: AnyHashable(sourceIdentity),
            ignoresContainerBottomSafeArea: ignoresContainerBottomSafeArea,
            onExpand: { composer.open(motion: motion) },
            expandedComposer: {
                VideoDetailExpandedComposerView(
                    composer: composer,
                    model: model,
                    commentPresentation: commentPresentation,
                    requestedVideoID: requestedVideoID,
                    showsCommentInput: showsCommentInput,
                    isModelCurrent: isModelCurrent,
                    onRevealPostedComment: onRevealPostedComment
                )
            }
        )
        .frame(maxWidth: usesFeedWidth ? ReadableWidth.feed : .infinity)
        .frame(maxWidth: .infinity)
    }
}

/// Observes the draft independently of `VideoDetailView.body`.
private struct VideoDetailExpandedComposerView: View {
    @AppMotion private var motion
    let composer: VideoCommentComposerState
    let model: VideoDetailViewModel
    let commentPresentation: CommentZoomPresentation
    let requestedVideoID: VideoID
    let showsCommentInput: @MainActor (Bool) -> Bool
    let isModelCurrent: @MainActor () -> Bool
    let onRevealPostedComment: @MainActor (
        _ postedRpid: Int,
        _ target: CommentResult.CommentItem?,
        _ model: VideoDetailViewModel,
        _ sourceIsCurrent: @escaping @MainActor () -> Bool
    ) -> Void

    var body: some View {
        let captured = composer.capture(model: model, requestedID: requestedVideoID)
        let draft = composer.draftAccess(for: captured, isCurrentModelAndVideo: isModelCurrent)
        let isEditorVisible: @MainActor () -> Bool = {
            showsCommentInput(commentPresentation.isPresented)
        }
        CommentComposerBar(
            text: draft.text,
            pictures: draft.pictures,
            placeholder: captured.target.map { CommentComposerBar.replyPlaceholder(to: $0.member.uname) }
                ?? String(localized: "Write a comment..."),
            replyBanner: captured.target.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
            isSending: captured.isSending,
            sendFeedback: captured.sendFeedback,
            sendCooldown: captured.sendCooldown,
            focus: composer.focus,
            autoFocusOnAppear: composer.isExpanded && !captured.isSending,
            usesExternalMorphSurface: true,
            onCancelReply: {
                composer.cancelReply(
                    captured: captured,
                    isCurrentModelAndVideo: isModelCurrent,
                    motion: motion
                )
            },
            onCollapse: { composer.collapse(motion: motion) },
            onSend: {
                guard composer.isExpanded,
                      composer.isCurrent(captured, isCurrentModelAndVideo: isModelCurrent) else { return }
                composer.send(
                    model: model,
                    requestedVideoID: requestedVideoID,
                    isCurrentModelAndVideo: isModelCurrent,
                    isEditorVisible: isEditorVisible,
                    motion: motion,
                    onReveal: onRevealPostedComment
                )
            },
            onCheckDelivery: {
                guard draft.isEditorCurrent() else { return }
                composer.collapse(motion: motion)
                if let request = model.prepareCommentRefresh(from: captured.source) {
                    Task {
                        guard await model.performCommentRequest(request), draft.isEditorCurrent() else { return }
                        captured.acknowledgeDeliveryCheck()
                    }
                }
            },
            uploadScope: draft.uploadScope,
            isInteractionCurrent: {
                composer.isExpanded && isEditorVisible() && draft.isEditorCurrent()
            },
            selection: draft.selection
        )
        .id(captured.context.sourceIdentity)
        .id(captured.sessionGeneration)
    }
}

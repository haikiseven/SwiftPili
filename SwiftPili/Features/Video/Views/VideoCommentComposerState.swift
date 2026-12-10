import Observation
import SwiftUI

@MainActor
@Observable
final class VideoCommentComposerState {
    @MainActor
    struct Capture {
        let model: VideoDetailViewModel
        let requestedID: VideoID
        let source: VideoDetailViewModel.CommentSource?
        let context: CommentComposerUploadOwner.Context
        let sessionGeneration: UUID
        let target: CommentResult.CommentItem?
        fileprivate let drafts: CommentComposerDrafts
        fileprivate let draftSource: DraftSource
        fileprivate let selectionRevision: UInt64
        fileprivate let draftID: CommentComposerDraftID

        fileprivate var draft: CommentComposerDraft { drafts[target?.rpid] }
        var isSending: Bool { draft.submission.isSending }
        var sendFeedback: CommentComposerDraft.SendFeedback? { draft.sendFeedback }
        var sendCooldown: CommentSendCooldown { drafts.sendCooldown }

        func acknowledgeDeliveryCheck() { draft.acknowledgeDeliveryCheck() }
        var hasDraft: Bool { draft.hasContent || target != nil }
    }

    fileprivate struct DraftSource: Hashable {
        let requestedID: VideoID
        let modelID: UUID
    }

    private struct ReplySelection {
        let target: CommentResult.CommentItem
        let aid: Int
        let sessionGeneration: UUID
    }

    private var selection: ReplySelection?
    private var selectionRevision: UInt64 = 0
    @ObservationIgnored private var draftsBySource: [DraftSource: CommentComposerDrafts] = [:]
    @ObservationIgnored private var draftSession: UUID?
    @ObservationIgnored private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
    @ObservationIgnored private var threadStoreSession: UUID?
    let presentation = CommentComposerPresentation()
    let focus = CommentComposerFocus()

    @ObservationIgnored var replyCommentSource: VideoDetailViewModel.CommentSource?

    var isExpanded: Bool {
        get { presentation.isExpanded }
        set { presentation.isExpanded = newValue }
    }

    func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
        let session = AuthManager.shared.sessionGeneration
        if threadStoreSession != session {
            threadStores.removeAll()
            threadStoreSession = session
        }
        if let store = threadStores[target.id] { return store }
        let store = CommentThreadStore()
        threadStores[target.id] = store
        return store
    }

    func capture(model: VideoDetailViewModel, requestedID: VideoID) -> Capture {
        _ = AuthManager.shared.isLoggedIn
        _ = AccountManager.shared.identityRevision
        let session = AuthManager.shared.sessionGeneration
        let context = model.commentComposerContext
        let source = model.currentCommentSource
        let draftSource = DraftSource(requestedID: requestedID, modelID: context.owner)
        if draftSession != session {
            for drafts in draftsBySource.values { drafts.retire() }
            draftsBySource.removeAll()
            draftSession = session
        }
        let drafts: CommentComposerDrafts
        if let existing = draftsBySource[draftSource] {
            drafts = existing
        } else {
            drafts = CommentComposerDrafts(sessionGeneration: session)
            draftsBySource[draftSource] = drafts
        }
        let target = selection.flatMap { selection -> CommentResult.CommentItem? in
            guard selection.sessionGeneration == session, selection.aid == source?.aid,
                  source?.videoID == requestedID else { return nil }
            return selection.target
        }
        return Capture(
            model: model, requestedID: requestedID, source: source, context: context,
            sessionGeneration: session, target: target, drafts: drafts, draftSource: draftSource,
            selectionRevision: selectionRevision, draftID: drafts[target?.rpid].id
        )
    }

    private func retainsDraft(_ captured: Capture) -> Bool {
        guard let source = captured.source else { return false }
        return draftsBySource[captured.draftSource] === captured.drafts
            && captured.model.hasCommentSource(for: captured.requestedID)
            && captured.model.currentCommentSource == source
            && captured.model.commentComposerContext == captured.context
            && AuthManager.shared.isLoggedIn
            && AuthManager.shared.sessionGeneration == captured.sessionGeneration
    }

    func isCurrent(_ captured: Capture, isCurrentModelAndVideo: () -> Bool) -> Bool {
        selectionRevision == captured.selectionRevision
            && captured.draft.id == captured.draftID
            && retainsDraft(captured) && isCurrentModelAndVideo()
    }

    func draftAccess(
        for captured: Capture,
        isCurrentModelAndVideo: @escaping @MainActor () -> Bool
    ) -> CommentComposerDraftAccess {
        captured.draft.access(
            id: captured.draftID,
            isStored: { [weak self] in self?.retainsDraft(captured) == true },
            isEditorCurrent: { [weak self] in
                self?.isCurrent(captured, isCurrentModelAndVideo: isCurrentModelAndVideo) == true
            }
        )
    }

    func textBinding(
        for captured: Capture,
        isCurrentModelAndVideo: @escaping @MainActor () -> Bool
    ) -> Binding<String> {
        draftAccess(for: captured, isCurrentModelAndVideo: isCurrentModelAndVideo).text
    }

    func picturesBinding(
        for captured: Capture,
        isCurrentModelAndVideo: @escaping @MainActor () -> Bool
    ) -> Binding<[ComposedPicture]> {
        draftAccess(for: captured, isCurrentModelAndVideo: isCurrentModelAndVideo).pictures
    }

    func uploadScope(
        for captured: Capture,
        isCurrentModelAndVideo: @escaping @MainActor () -> Bool
    ) -> CommentComposerUploadScope {
        draftAccess(for: captured, isCurrentModelAndVideo: isCurrentModelAndVideo).uploadScope
    }

    private func setReplyTarget(_ target: CommentResult.CommentItem?, aid: Int? = nil) {
        let old = selection
        let session = AuthManager.shared.sessionGeneration
        let new = target.flatMap { target in
            aid.map { ReplySelection(target: target, aid: $0, sessionGeneration: session) }
        }
        if old?.target.rpid != new?.target.rpid || old?.aid != new?.aid
            || old?.sessionGeneration != new?.sessionGeneration {
            selectionRevision &+= 1
        }
        selection = new
    }

    func beginReply(
        to target: CommentResult.CommentItem,
        aid: Int,
        motion: AppMotionPreferences
    ) {
        if presentation.isExpanded {
            withAnimation(motion.animation(normal: CollapsibleComposer.composerExpandAnimation)) {
                setReplyTarget(target, aid: aid)
            }
        } else {
            setReplyTarget(target, aid: aid)
        }
        PlayerLog.log(
            "[Composer] reply target set rpid=\(target.rpid) "
            + "aid=\(aid)"
        )
        open(motion: motion)
    }

    func cancelReply(
        captured: Capture,
        isCurrentModelAndVideo: () -> Bool,
        motion: AppMotionPreferences
    ) {
        guard isCurrent(captured, isCurrentModelAndVideo: isCurrentModelAndVideo) else { return }
        PlayerLog.log(
            "[Composer] reply target cleared (explicit ✕) "
            + "was rpid=\(captured.target?.rpid ?? 0)"
        )
        let shouldCollapse = !captured.draft.hasContent && !captured.drafts[nil].hasContent
        withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
            setReplyTarget(nil)
        }
        if shouldCollapse { collapse(motion: motion) }
    }

    func open(motion: AppMotionPreferences) {
        guard !presentation.isExpanded else {
            focus.request()
            return
        }
        PlayerLog.log("[Composer] expanding from launcher")
        // `CommentComposerMorphContainer` owns the expand spring transition on `presentedExpanded`.
        // Setting `isExpanded` directly avoids double-nesting two staggered animations.
        presentation.isExpanded = true
        focus.request()
    }

    func collapse(motion: AppMotionPreferences) {
        focus.dismiss()
        guard presentation.isExpanded else { return }
        PlayerLog.log("[Composer] collapsing to launcher")
        // `CommentComposerMorphContainer` owns the collapse spring transition on `presentedExpanded`.
        presentation.isExpanded = false
    }

    func collapseImmediatelyIfSourceCleared(_ source: VideoDetailViewModel.CommentSource?) {
        guard source == nil, presentation.isExpanded else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            presentation.isExpanded = false
        }
    }

    func clearDraft(in model: VideoDetailViewModel) {
        for drafts in draftsBySource.values { drafts.retire() }
        draftsBySource.removeAll()
        setReplyTarget(nil)
        selectionRevision &+= 1
        model.commentDraftWasReplaced()
    }

    func cancelSend() {
        for drafts in draftsBySource.values { drafts.cancelSends() }
    }

    func send(
        model: VideoDetailViewModel,
        requestedVideoID: VideoID,
        isCurrentModelAndVideo: @escaping @MainActor () -> Bool,
        isEditorVisible: @escaping @MainActor () -> Bool = { true },
        motion: AppMotionPreferences,
        onReveal: @escaping @MainActor (
            _ postedRpid: Int,
            _ target: CommentResult.CommentItem?,
            _ model: VideoDetailViewModel,
            _ sourceIsCurrent: @escaping @MainActor () -> Bool
        ) -> Void
    ) {
        let captured = capture(model: model, requestedID: requestedVideoID)
        let draft = captured.draft
        guard isCurrent(captured, isCurrentModelAndVideo: isCurrentModelAndVideo),
              isEditorVisible(), draft.hasContent, !draft.upload.isUploading,
              let attempt = draft.beginSubmission(cooldown: captured.sendCooldown) else { return }
        let message = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pictures = draft.pictures
        let target = captured.target
        let sessionIsCurrent: @MainActor () -> Bool = { [weak self] in
            self?.retainsDraft(captured) == true
        }
        let canReveal: @MainActor () -> Bool = {
            sessionIsCurrent() && isCurrentModelAndVideo() && isEditorVisible()
        }
        draft.sendTask = Task { [weak self] in
            defer { draft.finishSubmission(attempt) }
            guard !Task.isCancelled, sessionIsCurrent() else { return }
            let postedRpid = await model.postComment(
                message: message, root: target?.rpid, parent: target?.rpid, pictures: pictures
            ) { failure, error in
                guard sessionIsCurrent(), draft.id == captured.draftID else { return }
                if let error { captured.sendCooldown.register(error) }
                draft.recordFailure(failure, for: attempt)
            }
            guard let self, let postedRpid, !Task.isCancelled, sessionIsCurrent(),
                  draft.id == captured.draftID, draft.submission.canApply(attempt) else { return }
            let wasSelected = self.selectionRevision == captured.selectionRevision
            let shouldReveal = wasSelected && self.isExpanded && canReveal()
            draft.clearContent()
            draft.renewIdentity()
            if wasSelected { self.setReplyTarget(nil) }
            if shouldReveal {
                self.collapse(motion: motion)
                onReveal(postedRpid, target, model, canReveal)
            }
        }
    }
}

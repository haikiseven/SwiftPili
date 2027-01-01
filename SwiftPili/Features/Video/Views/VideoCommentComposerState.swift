import Observation
import Foundation
import UIKit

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
	@ObservationIgnored private var threadStoreOrder: [CommentThreadTarget.Identity] = []
	@ObservationIgnored private var threadStoreSession: UUID?
	@ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
	private static let maxThreadStores = 8
	let presentation = CommentComposerPresentation()
	let focus = CommentComposerFocus()

	@ObservationIgnored var replyCommentSource: VideoDetailViewModel.CommentSource?

	init() {
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.purgeThreadStores()
			}
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func purgeThreadStores() {
		threadStores.removeAll()
		threadStoreOrder.removeAll()
	}

	var isExpanded: Bool {
		get { presentation.isExpanded }
		set { presentation.isExpanded = newValue }
	}

	func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
		let session = AuthManager.shared.sessionGeneration
		if threadStoreSession != session {
			threadStores.removeAll()
			threadStoreOrder.removeAll()
			threadStoreSession = session
		}
		if let store = threadStores[target.id] {
			touchThreadStore(target.id)
			return store
		}
		let store = CommentThreadStore()
		threadStores[target.id] = store
		touchThreadStore(target.id)
		return store
	}

	private func touchThreadStore(_ id: CommentThreadTarget.Identity) {
		threadStoreOrder.removeAll { $0 == id }
		threadStoreOrder.append(id)
		while threadStoreOrder.count > Self.maxThreadStores {
			let evicted = threadStoreOrder.removeFirst()
			threadStores.removeValue(forKey: evicted)
		}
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
		aid: Int
	) {
		setReplyTarget(target, aid: aid)
		PlayerLog.log(
			"[Composer] reply target set rpid=\(target.rpid) "
			+ "aid=\(aid)"
		)
		open()
	}

	func cancelReply(
		captured: Capture,
		isCurrentModelAndVideo: () -> Bool
	) {
		guard isCurrent(captured, isCurrentModelAndVideo: isCurrentModelAndVideo) else { return }
		PlayerLog.log(
			"[Composer] reply target cleared (explicit ✕) "
			+ "was rpid=\(captured.target?.rpid ?? 0)"
		)
		let shouldCollapse = !captured.draft.hasContent && !captured.drafts[nil].hasContent
		setReplyTarget(nil)
		if shouldCollapse { collapse() }
	}

	func open() {
		guard !presentation.isExpanded else {
			focus.request()
			return
		}
		PlayerLog.log("[Composer] expanding from launcher")
		presentation.isExpanded = true
		focus.request()
	}

	func collapse() {
		focus.dismiss()
		guard presentation.isExpanded else { return }
		PlayerLog.log("[Composer] collapsing to launcher")
		presentation.isExpanded = false
	}

	func collapseImmediatelyIfSourceCleared(_ source: VideoDetailViewModel.CommentSource?) {
		guard source == nil, presentation.isExpanded else { return }
		collapse()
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
				self.collapse()
				onReveal(postedRpid, target, model, canReveal)
			}
		}
	}
}

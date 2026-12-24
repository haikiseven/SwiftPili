import Foundation
import Observation

@MainActor
@Observable
final class CommentComposerFocus {
	struct Command: Equatable {
		enum Action { case request, dismiss }
		let id = UUID()
		let action: Action
	}

	private(set) var command: Command?
	func request() { command = Command(action: .request) }
	func dismiss() { command = Command(action: .dismiss) }
}

@MainActor
@Observable
final class CommentComposerPresentation {
	var isExpanded = false
}

/// Dynamic, article and episode comments keep one draft when the reply target changes.
@MainActor
@Observable
final class SingleDraftCommentComposer {
	struct Post {
		let message: String
		let pictures: [ComposedPicture]
		let target: Int?
	}

	enum Outcome {
		case accepted
		case failed(String?)
		case sendFailed(CommentSendFailure, BiliError?)
	}

	private(set) var context = CommentComposerUploadOwner.Context(owner: UUID(), sourceRevision: 0, replacementEpoch: 0)
	private(set) var account = AuthManager.shared.sessionGeneration
	private(set) var isExpanded = false
	private(set) var replyTarget: CommentResult.CommentItem?
	private(set) var error: String?
	private(set) var sendFeedback: CommentComposerDraft.SendFeedback?
	private(set) var needsDeliveryCheck = false
	private(set) var sendCooldown = CommentSendCooldown()
	private(set) var submission = CommentComposerSubmission()
	private let focus = CommentComposerFocus()
	private let upload = CommentComposerUploadOwner()
	@ObservationIgnored private var selection: NSRange?
	@ObservationIgnored private var activation = UUID()
	var text = "" { didSet { if text != oldValue { draftDidChange() } } }
	private(set) var pictures: [ComposedPicture] = []

	private func draftDidChange() {
		submission.draftDidChange()
		error = nil
		if !needsDeliveryCheck {
			sendFeedback = nil
		}
	}

	func acknowledgeDeliveryCheck() {
		guard needsDeliveryCheck else { return }
		needsDeliveryCheck = false
		sendFeedback = nil
	}

	func open(replyingTo target: CommentResult.CommentItem? = nil) {
		if let target {
			if target.rpid != replyTarget?.rpid { draftDidChange() }
			replyTarget = target
		}
		activation = UUID()
		isExpanded = true
		focus.request()
	}

	func collapse() {
		guard isExpanded else { return }
		activation = UUID()
		isExpanded = false
		focus.dismiss()
	}

	func resetSource() {
		let nextSession = AuthManager.shared.sessionGeneration
		if account != nextSession {
			sendCooldown = CommentSendCooldown()
		}
		account = nextSession
		context = .init(owner: context.owner, sourceRevision: context.sourceRevision &+ 1, replacementEpoch: 0)
		clear()
	}

	private func clear() {
		collapse()
		upload.retire()
		text = ""
		pictures = []
		selection = nil
		replyTarget = nil
		error = nil
		sendFeedback = nil
		needsDeliveryCheck = false
		submission = .init()
	}

	func configuration(bezelAware: Bool, reduceTransparency: Bool, animated: Bool,
					   isCurrent: @escaping () -> Bool, isVisible: @escaping () -> Bool,
					   post: @escaping @MainActor (Post) async -> Outcome) -> CommentFeedPageController.Composer {
		let captured = context
		let editor = activation
		let stored = { self.context == captured && self.account == AuthManager.shared.sessionGeneration && isCurrent() }
		let active = { stored() && self.activation == editor && isVisible() }
		let editable = { active() && self.isExpanded }
		let scope = CommentComposerUploadScope(owner: upload, context: captured, isCurrent: stored,
											   onAdmission: { self.draftDidChange() })
		let panel = CommentComposerPanelConfiguration(
			text: text, pictures: pictures,
			placeholder: replyTarget.map { CommentComposerBar.replyPlaceholder(to: $0.member.uname) }
				?? String(localized: "Write a comment..."),
			replyBanner: replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
			isSending: submission.isSending, sendError: error, sendFeedback: sendFeedback,
			cooldownDeadline: sendCooldown.deadline,
			focusCommand: focus.command, autoFocusOnAppear: isExpanded && !submission.isSending,
			reduceTransparency: reduceTransparency, uploadScope: scope, isInteractionCurrent: editable,
			savedSelection: selection, readPictures: { self.pictures },
			onTextChange: { if editable() { self.text = $0 } },
			onPicturesChange: { pictures in
				guard stored(), pictures != self.pictures else { return }
				self.draftDidChange()
				self.pictures = pictures
			},
			onSelectionChange: { if editable() { self.selection = $0 } },
			onCancelReply: {
				guard editable(), self.replyTarget != nil else { return }
				self.replyTarget = nil
				self.draftDidChange()
				if self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, self.pictures.isEmpty {
					self.collapse()
				}
			},
			onCollapse: { if editable() { self.collapse() } },
			onSend: { if editable() { self.send(isCurrent: stored, post: post) } },
			onCheckDelivery: needsDeliveryCheck ? { if editable() { self.acknowledgeDeliveryCheck() } } : nil
		)
		return .init(panel: panel, source: captured.sourceIdentity, account: account, expanded: isExpanded,
					 bezelAware: bezelAware, animated: animated) {
			if active(), !self.isExpanded { self.open() }
		}
	}

	private func send(isCurrent: @escaping () -> Bool, post: @escaping @MainActor (Post) async -> Outcome) {
		let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !Task.isCancelled, !needsDeliveryCheck, !sendCooldown.isWaiting(),
			  !upload.isUploading, !message.isEmpty || !pictures.isEmpty,
			  let attempt = submission.begin() else { return }
		error = nil
		sendFeedback = nil
		let request = Post(message: message, pictures: pictures, target: replyTarget?.rpid)
		Task {
			defer { submission.finish(attempt) }
			guard !Task.isCancelled, isCurrent() else { return }
			let result = await post(request)
			guard !Task.isCancelled, isCurrent() else { return }
			switch result {
			case .accepted:
				guard submission.canApply(attempt) else { return }
				context = .init(owner: context.owner, sourceRevision: context.sourceRevision,
								replacementEpoch: context.replacementEpoch &+ 1)
				clear()
			case .failed(let message):
				guard submission.canApply(attempt) else { return }
				error = message
			case .sendFailed(let failure, let underlying):
				if let underlying { sendCooldown.register(underlying) }
				guard failure == .unconfirmed || submission.canApply(attempt) else { return }
				needsDeliveryCheck = failure == .unconfirmed
				sendFeedback = CommentComposerDraft.SendFeedback(failure: failure)
			}
		}
	}
}

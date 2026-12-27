import Observation
import UIKit

// The navigation bridge keeps the presentation intent, not the list or its draft.
@MainActor
final class DynamicCommentNavigation {
	let replies = InlineCommentReplyState()
	private weak var page: DynamicCommentPageController?
	private var opening = UUID()

	func detach(_ owner: DynamicCommentPageController) {
		guard page === owner else { return }
		page = nil
		opening = UUID()
		replies.reset()
	}

	func open(_ target: CommentThreadTarget) {
		opening = UUID()
		replies.open(target, presentInline: true)
	}

	func content(source: DynamicCommentSession.Source?, upMid: Int?, animated: Bool,
				 actions: DynamicCommentPageState.Actions, state: DynamicCommentPageState? = nil) -> CommentReplyContent {
		let target = replies.target
		let opening = self.opening
		let root = CommentReplyRoot(make: { [self] () -> DynamicCommentPageController in
			let state = state ?? DynamicCommentPageState(session: DynamicCommentSession(source: source), navigation: self)
			let page = DynamicCommentPageController(state: state)
			self.page = page
			return page
		}, linksCurrent: { [weak self] in
			guard let page = self?.page else { return false }
			return page.isCurrent && page.state.rootActive
		}) { page, environment in
			page.update(upMid: upMid, animated: animated, environment: environment, actions: actions)
		}
		return CommentReplyContent(
			presentation: replies.presentation, root: root,
			destination: target.map { target in
				let active: @MainActor @Sendable () -> Bool = { [weak self] in
					guard let self, self.page?.isCurrent == true, self.opening == opening else { return false }
					return self.replies.presentation.isPresented && self.replies.target?.id == target.id
				}
				return CommentReplyDestination(
					target: target, header: .init(isWideLayout: false, anchors: replies.presentation.anchors,
						onBack: { [replies] in if active() { replies.close() } },
						onClose: { [weak self] in if active() { self?.page?.actions?.close() } }),
					upMid: upMid,
					retainedStore: self.page?.state.threadStore(for: target),
					onAvatarTap: { [weak self] mid in
						if active() { self?.page?.actions?.openProfile(mid) }
					}, isCurrent: active
				)
			},
			ownsKeyboardSafeArea: false,
			onDismissed: { [weak self] in
				guard let self, self.opening == opening else { return }
				self.replies.finishDismissal(target?.id)
			}
		)
	}
}

@MainActor
final class DynamicCommentPageState {
	typealias Source = DynamicCommentSession.Source

	static func source(for item: DynamicFeedResult.DynamicItem) -> Source? {
		guard let oid = item.basic?.commentIdStr.flatMap(Int.init), oid > 0 else { return nil }
		return Source(dynamicID: item.idStr, oid: oid, type: item.basic?.commentType ?? 17)
	}

	let session: DynamicCommentSession
	let draft = SingleDraftCommentComposer()
	private let navigation: DynamicCommentNavigation
	private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
	private var threadStoreSession: UUID?
	var replies: InlineCommentReplyState { navigation.replies }

	func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
		let currentSession = AuthManager.shared.sessionGeneration
		if threadStoreSession != currentSession {
			threadStores.removeAll()
			threadStoreSession = currentSession
		}
		if let existing = threadStores[target.id] { return existing }
		let store = CommentThreadStore()
		threadStores[target.id] = store
		return store
	}

	func detach(_ page: DynamicCommentPageController) {
		composerBinder.stop()
		navigation.detach(page)
	}
	private let isLoggedIn: () -> Bool
	private let composerBinder = ObservationBinder<CommentFeedPageController.Composer?>()

	func suspendComposerObservation() {
		composerBinder.suspend()
	}

	func resumeComposerObservation() {
		if composerBinder.isSuspended {
			composerBinder.resume(forceApply: true)
		}
	}

	init(session: DynamicCommentSession, navigation: DynamicCommentNavigation = DynamicCommentNavigation(),
		 isLoggedIn: @escaping () -> Bool = { AuthManager.shared.isLoggedIn }) {
		self.session = session
		self.navigation = navigation
		self.isLoggedIn = isLoggedIn
	}

	var rootActive: Bool { session.isCurrent && session.source != nil && !session.closed && replies.target == nil }
	var canCompose: Bool { session.isCurrent && isLoggedIn() && session.source != nil && !session.closed }

	struct Actions {
		let close: () -> Void
		let openProfile: (Int) -> Void
		let preview: ((ImagePreviewItem) -> Void)?
		let cancelLinks: () -> Void
	}

	func content(upMid: Int?, animated: Bool, actions: Actions) -> CommentReplyContent {
		navigation.content(source: session.source, upMid: upMid, animated: animated, actions: actions, state: self)
	}

	func feedRows(upMid: Int?, page: DynamicCommentPageController) -> UIKitCommentFeedConfiguration.Rows? {
		guard let source = session.source, !session.closed else { return nil }
		let lineage = session.lineage
		let context = draft.context
		let fingerprint = AnyHashableSendable(CommentListRowFingerprint(
			upMid: upMid, oid: source.oid, type: source.type, sort: session.sort, lineage: lineage,
			composer: context, filterRevision: LocalContentFilterStore.shared.revision
		))
		let visible = CommentDisplayPipeline.visibleComments(from: session.comments, upMid: upMid)
		return UIKitCommentFeedConfiguration.Rows(
			series: lineage ?? UUID(),
			comments: visible,
			extra: fingerprint
		) { [self, weak page] comment in
			let active = { [weak page] in
				page?.isCurrent == true && self.rootActive && self.session.lineage == lineage
					&& self.session.comments.contains { $0.rpid == comment.rpid }
			}
			let openThread = { (root: CommentResult.CommentItem, highlight: Int?) in
				guard active() else { return }
				page?.actions?.cancelLinks()
				self.draft.collapse()
				self.navigation.open(.init(oid: source.oid, type: source.type, root: root, highlightRpid: highlight))
			}
			return CommentRowView(
				comment: comment, upMid: upMid,
				onReply: { [self] target in
					guard active(), canCompose, draft.context == context else { return }
					draft.open(replyingTo: target)
				},
				onViewThread: { openThread($0, nil) }, onOpenReply: { openThread($0, $1) },
				onImageTap: { if active() { page?.showPreview($0) } },
				onAvatarTap: { if active() { page?.actions?.openProfile($0) } },
				onDelete: { [self] in
					guard page?.isCurrent == true else { return }
					session.remove(comment.rpid, lineage: lineage)
				}
			)
		}
	}

	// Typing updates only the native dock. A new list or thread presentation supersedes the old observer.
	func observeComposer(_ page: DynamicCommentPageController, snapshot: CommentFeedEnvironmentSnapshot,
						 animated: Bool) -> CommentFeedPageController.Composer? {
		guard !composerBinder.isSuspended else { return nil }
		guard canCompose, replies.target == nil, let source = session.source else {
			composerBinder.stop()
			return nil
		}
		let context = draft.context
		var latest: CommentFeedPageController.Composer?
		var isInitial = true
		composerBinder.start(derive: { [weak self, weak page] in
			guard let self, self.canCompose, self.replies.target == nil else { return nil }
			return self.draft.configuration(
				bezelAware: false,
				reduceTransparency: snapshot.accessibilityReduceTransparency,
				animated: animated,
				isCurrent: { [self, weak page] in
					page?.isCurrent == true && self.canCompose && self.draft.context == context
				},
				isVisible: { [replies = self.replies] in replies.target == nil }
			) { [self] request in
				await self.post(request, to: source)
			}
		}, apply: { [weak page] composer, _ in
			latest = composer
			guard !isInitial, let page, page.isCurrent, page.dock != nil else { return }
			page.applyComposer(composer, style: snapshot.colorScheme)
		})
		isInitial = false
		return latest
	}

	private func post(_ request: SingleDraftCommentComposer.Post, to source: Source) async -> SingleDraftCommentComposer.Outcome {
		guard let authentication = UserAPI.RelationMutationAuthentication.captureCurrent() else {
			return .sendFailed(CommentSendFailure(.authRequired), .authRequired)
		}
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		do {
			let result = try await CommentAPI.postComment(
				oid: source.oid, message: request.message, type: source.type,
				root: request.target, parent: request.target, pictures: request.pictures,
				authentication: authentication, expectedSessionGeneration: authentication.sessionGeneration
			)
			guard !Task.isCancelled, canCompose else { return .failed(nil) }
			guard let rpid = result.rpid, rpid > 0 else {
				return .sendFailed(.unconfirmed, nil)
			}
			CommentVisibilityChecker.verifyAfterPosting(oid: source.oid, type: source.type, rpid: rpid,
														root: request.target, verification: verification)
			guard let refresh = session.refresh() else { return .accepted }
			Task { [weak self] in
				await refresh.value
				guard !refresh.isCancelled, let self, self.canCompose,
					  let created = result.acceptedTopLevelReply(matching: rpid, root: request.target,
																parent: request.target) else { return }
				self.session.insertAccepted(created)
			}
			return .accepted
		} catch {
			guard !Task.isCancelled, !error.isCancellation else { return .failed(nil) }
			PlayerLog.log("[DynamicComments] post failed: \(error)")
			return .sendFailed(CommentSendFailure(error), error)
		}
	}
}

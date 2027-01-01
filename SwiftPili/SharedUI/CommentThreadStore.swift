import Foundation
import Observation

@MainActor
@Observable
final class CommentThreadStore {
	struct Context: Sendable {
		let oid: Int
		let root: CommentResult.CommentItem
		let type: Int

		fileprivate var source: Source { Source(oid: oid, type: type, rootID: root.rpid) }
	}

	struct Source: Equatable, Sendable {
		let oid: Int
		let type: Int
		let rootID: Int
	}

	struct ListReceipt: Equatable, Sendable {
		fileprivate let source: Source
		fileprivate let lineage: UUID
	}

	struct PreparedPage: Sendable {
		fileprivate let context: Context
		fileprivate let page: Int
		fileprivate let token: FeedLoadToken
		fileprivate let replacing: Bool
		fileprivate let list: ListReceipt?
		fileprivate let isPostAcceptRefresh: Bool
	}

	struct ReplyRequest: Sendable {
		let context: Context
		let message: String
		let parent: Int
		let pictures: [ComposedPicture]
		let authentication: UserAPI.RelationMutationAuthentication?
		let sessionGeneration: UUID

		init(
			context: Context,
			message: String,
			parent: Int,
			pictures: [ComposedPicture],
			authentication: UserAPI.RelationMutationAuthentication? = nil,
			sessionGeneration: UUID = UUID()
		) {
			self.context = context
			self.message = message
			self.parent = parent
			self.pictures = pictures
			self.authentication = authentication
			self.sessionGeneration = sessionGeneration
		}
	}

	typealias GetReplies = @MainActor (Context, Int) async throws(BiliError) -> CommentResult
	typealias Post = @MainActor (ReplyRequest) async throws(BiliError) -> PostCommentResult

	struct Requests {
		let getReplies: GetReplies
		let post: Post

		init(
			getReplies: @escaping GetReplies = { (context, page) async throws(BiliError) in
				try await CommentAPI.getReplies(
					oid: context.oid, rootID: context.root.rpid, type: context.type, pn: page
				)
			},
			post: @escaping Post = { (request) async throws(BiliError) in
				guard let authentication = request.authentication else { throw .authRequired }
				return try await CommentAPI.postComment(
					oid: request.context.oid,
					message: request.message,
					type: request.context.type,
					root: request.context.root.rpid,
					parent: request.parent,
					pictures: request.pictures,
					authentication: authentication,
					expectedSessionGeneration: request.sessionGeneration
				)
			}
		) {
			self.getReplies = getReplies
			self.post = post
		}
	}

	private(set) var replies: [CommentResult.CommentItem] = []
	private(set) var totalReplies: Int?
	@ObservationIgnored private var page = 1
	@ObservationIgnored private var hasMore = true
	@ObservationIgnored private var openedSource: Source?
	@ObservationIgnored private var admission = FeedLoadAdmission()
	@ObservationIgnored private var loadingToken: FeedLoadToken?
	@ObservationIgnored private var failedRequest: PreparedPage?
	private(set) var loadingKind: FeedLoadKind?
	private(set) var listReceipt: ListReceipt?
	private(set) var loadFeedback = CommentLoadFeedback()
	private(set) var commentsClosed = false
	var isLoading: Bool { loadingKind != nil }
	var requestGeneration: UInt64 { admission.generation }
	private var selectedReply: CommentResult.CommentItem?
	private var selectedReplySession: UUID?
	private var replacementEpoch: UInt64 = 0
	@ObservationIgnored private var drafts: CommentComposerDrafts?

	private var accountDrafts: CommentComposerDrafts {
		_ = AuthManager.shared.isLoggedIn
		_ = AccountManager.shared.identityRevision
		let session = AuthManager.shared.sessionGeneration
		if let drafts, drafts.sessionGeneration == session { return drafts }
		drafts?.retire()
		let next = CommentComposerDrafts(sessionGeneration: session)
		drafts = next
		return next
	}

	private var activeDraft: CommentComposerDraft { accountDrafts[replyTarget?.rpid] }
	var replyTarget: CommentResult.CommentItem? {
		selectedReplySession == accountDrafts.sessionGeneration ? selectedReply : nil
	}
	var commentText: String {
		get { activeDraft.text }
		set { activeDraft.updateText(newValue) }
	}
	var commentPictures: [ComposedPicture] {
		get { activeDraft.pictures }
		set { activeDraft.updatePictures(newValue) }
	}
	var commentUpload: CommentComposerUploadOwner { activeDraft.upload }
	var isSending: Bool { activeDraft.submission.isSending }
	var sendFeedback: CommentComposerDraft.SendFeedback? { activeDraft.sendFeedback }
	var sendCooldown: CommentSendCooldown { accountDrafts.sendCooldown }

	func acknowledgeDeliveryCheck(in context: Context, expected: CommentComposerUploadOwner.Context) {
		guard composerIsCurrent(in: context, expected: expected) else { return }
		activeDraft.acknowledgeDeliveryCheck()
	}
	private(set) var postedCount = 0
	@ObservationIgnored private let requests: Requests

	init(requests: Requests = Requests()) {
		self.requests = requests
	}

	nonisolated deinit {
		if let drafts {
			Task { @MainActor in
				drafts.retire()
			}
		}
	}

	func beginReply(to target: CommentResult.CommentItem?, in context: Context) {
		guard bindOpenedSource(context) else { return }
		setReplyTarget(target, in: context)
		PlayerLog.log(
			"[CommentThread] reply target \(target == nil ? "→ root" : "set") "
			+ "rpid=\(target?.rpid ?? context.root.rpid) root=\(context.root.rpid)"
		)
	}

	func cancelReply(in context: Context) {
		guard bindOpenedSource(context) else { return }
		setReplyTarget(nil, in: context)
	}

	private func setReplyTarget(_ target: CommentResult.CommentItem?, in context: Context) {
		let next = target?.rpid == context.root.rpid ? nil : target
		if replyTarget?.rpid != next?.rpid { replacementEpoch &+= 1 }
		selectedReply = next
		selectedReplySession = accountDrafts.sessionGeneration
	}

	func removeReply(rpid: Int) {
		let before = replies.count
		replies.removeAll { $0.rpid == rpid }
		let removed = before - replies.count
		if removed > 0, let total = totalReplies {
			totalReplies = max(replies.count, total - removed)
		}
	}

	enum PageLoad: Equatable {
		case advanced(signature: String)
		case stalled(signature: String)
		case skipped
		case failed
		case superseded
		case cancelled
		case closed

		var signature: String? {
			switch self {
			case .advanced(let value), .stalled(let value): value
			case .skipped, .failed, .superseded, .cancelled, .closed: nil
			}
		}
	}

	private static func pageSignature(
		returned: [CommentResult.CommentItem],
		loaded: Int,
		total: Int?
	) -> String {
		var fold: UInt64 = 1
		for item in returned {
			fold = fold &* 31 &+ UInt64(bitPattern: Int64(item.rpid))
		}
		let totalText = total.map(String.init) ?? "?"
		return "got=\(returned.count) "
			+ "ids=\(String(fold, radix: 16)) loaded=\(loaded)/\(totalText)"
	}

	@discardableResult
	func loadMore(in context: Context) async -> PageLoad {
		guard !Task.isCancelled else { return .cancelled }
		guard !commentsClosed else { return .closed }
		guard let request = prepareMore(in: context, from: listReceipt) else { return .skipped }
		return await perform(request)
	}

	func prepareMore(in context: Context, from list: ListReceipt?) -> PreparedPage? {
		guard !Task.isCancelled, bindOpenedSource(context), loadingToken == nil,
			  !commentsClosed, hasMore, list == listReceipt else { return nil }
		let kind: FeedLoadKind = loadFeedback.hasLoaded ? .pagination : .initial
		guard let token = admission.admit(kind: kind, cursor: "page:\(page)") else { return nil }
		return prepare(context, page: page, token: token, replacing: false, list: list)
	}

	func prepareRefresh(in context: Context, isPostAcceptRefresh: Bool = false) -> PreparedPage? {
		guard !Task.isCancelled, bindOpenedSource(context) else { return nil }
		hasMore = true
		let token = admission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
		return prepare(
			context, page: 1, token: token, replacing: true, list: nil,
			isPostAcceptRefresh: isPostAcceptRefresh
		)
	}

	func prepareRetry(in context: Context) -> PreparedPage? {
		// Retrying the same page must keep a pending reply locator in its generation.
		if failedRequest?.token.kind == .initial {
			return prepareMore(in: context, from: listReceipt)
		}
		if failedRequest?.token.kind == .refresh || (replies.isEmpty && !loadFeedback.hasLoaded) {
			return prepareRefresh(in: context)
		}
		return prepareMore(in: context, from: listReceipt) ?? prepareRefresh(in: context)
	}

	private func bindOpenedSource(_ context: Context) -> Bool {
		if let openedSource { return openedSource == context.source }
		openedSource = context.source
		return true
	}

	private func prepare(
		_ context: Context, page: Int, token: FeedLoadToken,
		replacing: Bool, list: ListReceipt?,
		isPostAcceptRefresh: Bool = false
	) -> PreparedPage {
		loadingToken = token
		loadingKind = token.kind
		failedRequest = nil
		if !isPostAcceptRefresh {
			loadFeedback.started()
		}
		return PreparedPage(
			context: context, page: page, token: token, replacing: replacing, list: list,
			isPostAcceptRefresh: isPostAcceptRefresh
		)
	}

	private func isCurrent(_ request: PreparedPage) -> Bool {
		openedSource == request.context.source && admission.isCurrent(request.token)
			&& loadingToken == request.token
			&& (request.replacing || request.list == listReceipt)
	}

	@discardableResult
	func perform(_ request: PreparedPage) async -> PageLoad {
		var succeeded = false
		defer {
			admission.finish(request.token, succeeded: succeeded)
			if loadingToken == request.token {
				loadingToken = nil
				loadingKind = nil
			}
		}
		guard isCurrent(request) else { return .superseded }
		guard !Task.isCancelled else { return .cancelled }
		do {
			let result = try await requests.getReplies(request.context, request.page)
			guard isCurrent(request) else { return .superseded }
			guard !Task.isCancelled else { return .cancelled }
			succeeded = true
			return publish(result, for: request)
		} catch {
			guard isCurrent(request) else { return .superseded }
			guard !Task.isCancelled else { return .cancelled }
			if case .apiError(let code, _) = error, code == 12002 || code == 12061 {
				commentsClosed = true
				return .closed
			}
			if request.isPostAcceptRefresh {
				// Reply was already accepted by the server; avoid showing a bottom list-refresh
				// failure banner that makes users think their reply failed to send.
				PlayerLog.log("[CommentThread] post-accept refresh failed: \(error)")
				AppNoticeCenter.shared.show(
					String(localized: "Reply posted, couldn't refresh list"),
					style: .warning
				)
				return .failed
			}
			failedRequest = request
			loadFeedback.failed(page: request.page)
			PlayerLog.log("[CommentThread] load failed: \(error)")
			return .failed
		}
	}

	private func publish(_ result: CommentResult, for request: PreparedPage) -> PageLoad {
		let returned = result.replies ?? []
		let retainedIDs = request.replacing ? Set<Int>() : Set(replies.lazy.map(\.rpid))
		let fresh = returned.filter { item in
			item.rpid != request.context.root.rpid && !retainedIDs.contains(item.rpid)
		}
		if request.replacing {
			replies = fresh
		} else {
			replies.append(contentsOf: fresh)
		}
		page = request.page + 1
		hasMore = !returned.isEmpty
		if let count = result.page?.count { totalReplies = count }
		if request.replacing || listReceipt == nil {
			listReceipt = ListReceipt(source: request.context.source, lineage: UUID())
		}
		loadFeedback.succeeded()
		commentsClosed = false
		let signature = Self.pageSignature(
			returned: returned, loaded: replies.count, total: totalReplies
		)
		if fresh.isEmpty { PlayerLog.log("[CommentThread] stalled pn=\(request.page) \(signature)") }
		return fresh.isEmpty ? .stalled(signature: signature) : .advanced(signature: signature)
	}
}

extension CommentThreadStore {
	var composerContext: CommentComposerUploadOwner.Context {
		.init(owner: accountDrafts.identifier, sourceRevision: 0, replacementEpoch: replacementEpoch)
	}

	func composerIsCurrent(in context: Context, expected: CommentComposerUploadOwner.Context) -> Bool {
		expected == composerContext && composerSourceIsCurrent(in: context, drafts: accountDrafts)
	}

	private func composerSourceIsCurrent(in context: Context, drafts: CommentComposerDrafts) -> Bool {
		AuthManager.shared.isLoggedIn
			&& AuthManager.shared.sessionGeneration == drafts.sessionGeneration
			&& self.drafts === drafts
			&& (openedSource == nil || openedSource == context.source)
	}

	func draftAccess(
		in context: Context,
		expected: CommentComposerUploadOwner.Context
	) -> CommentComposerDraftAccess {
		let drafts = accountDrafts
		let draft = activeDraft
		let matches = composerIsCurrent(in: context, expected: expected) && bindOpenedSource(context)
		return draft.access(
			id: draft.id,
			isStored: { [weak self] in
				matches && self?.composerSourceIsCurrent(in: context, drafts: drafts) == true
			},
			isEditorCurrent: { [weak self] in
				self?.composerIsCurrent(in: context, expected: expected) == true
			}
		)
	}

	func imageSelectionWasAdmitted(in context: Context, expected: CommentComposerUploadOwner.Context) {
		guard composerIsCurrent(in: context, expected: expected), bindOpenedSource(context) else { return }
		activeDraft.draftDidChange()
	}

	func sendReply(
		in context: Context, expectedComposer: CommentComposerUploadOwner.Context,
		onAcceptedDraftCleared: @escaping @MainActor () -> Void
	) {
		let drafts = accountDrafts
		let draft = activeDraft
		guard composerIsCurrent(in: context, expected: expectedComposer), !commentsClosed,
			  !draft.upload.isUploading, draft.hasContent, bindOpenedSource(context),
			  let attempt = draft.beginSubmission(cooldown: drafts.sendCooldown) else { return }
		let draftID = draft.id
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		let authentication = UserAPI.RelationMutationAuthentication.captureCurrent()
		let request = ReplyRequest(
			context: context,
			message: draft.text.trimmingCharacters(in: .whitespacesAndNewlines),
			parent: replyTarget?.rpid ?? context.root.rpid,
			pictures: draft.pictures,
			authentication: authentication,
			sessionGeneration: drafts.sessionGeneration
		)
		draft.sendTask = Task {
			defer { draft.finishSubmission(attempt) }
			guard !Task.isCancelled, composerSourceIsCurrent(in: context, drafts: drafts) else { return }
			do {
				let result = try await requests.post(request)
				guard composerSourceIsCurrent(in: context, drafts: drafts) else { return }
				guard let rpid = result.rpid, rpid > 0 else {
					if !Task.isCancelled, draft.id == draftID { draft.recordFailure(.unconfirmed, for: attempt) }
					return
				}
				CommentVisibilityChecker.verifyAfterPosting(
					oid: context.oid,
					type: context.type,
					rpid: rpid,
					root: context.root.rpid,
					verification: verification
				)
				if !Task.isCancelled, draft.id == draftID, draft.submission.canApply(attempt) {
					let wasSelected = composerIsCurrent(in: context, expected: expectedComposer)
					draft.clearContent()
					draft.finishSubmission(attempt)
					// The legacy caller uses its original editor context to authorize collapse.
					if wasSelected { onAcceptedDraftCleared() }
					draft.renewIdentity()
					if wasSelected && composerIsCurrent(in: context, expected: expectedComposer) {
						cancelReply(in: context)
						replacementEpoch &+= 1
					}
				} else {
					draft.finishSubmission(attempt)
				}
				postedCount += 1
				if let refresh = prepareRefresh(in: context, isPostAcceptRefresh: true) {
					await perform(refresh)
				}
			} catch {
				PlayerLog.log("[CommentThread] post failed: \(error)")
				guard !Task.isCancelled, let error = error as? BiliError, !error.isCancellation,
					  composerSourceIsCurrent(in: context, drafts: drafts), draft.id == draftID else { return }
				drafts.sendCooldown.register(error)
				draft.recordFailure(CommentSendFailure(error), for: attempt)
			}
		}
	}
}

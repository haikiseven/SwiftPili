import Foundation
import Observation

/// Unified comment feed engine shared by Video, Bangumi, Moment, Dynamics, and Article hosts.
/// Owns pagination (including cursor-end detection), sort-switch rollback, optimistic deletion/post
/// counts, retained secondary thread stores, and single-pass display filtering.
@MainActor
@Observable
final class CommentFeedStore {
	struct Source: Hashable, Sendable {
		let oid: Int
		let type: Int
		let key: String

		init(oid: Int, type: Int = 1, key: String = "") {
			self.oid = oid
			self.type = type
			self.key = key
		}
	}

	struct Receipt: Equatable, Sendable {
		let source: Source
		let sort: CommentSort
		let lineage: UUID
	}

	struct Snapshot: Sendable {
		let sort: CommentSort
		let rows: [CommentResult.CommentItem]
		let total: Int
		let page: Int
		let hasMore: Bool
		let closed: Bool
		let feedback: CommentLoadFeedback
		let receipt: Receipt?
	}

	enum RequestPurpose: Sendable {
		case initial, refresh, sort, acceptedPost, append
	}

	struct PreparedRequest: Sendable {
		let source: Source
		let sort: CommentSort
		let page: Int
		let token: FeedLoadToken
		let purpose: RequestPurpose
		let receipt: Receipt?
		fileprivate let rollback: Snapshot?
	}

	typealias Loader = @MainActor (Source, CommentSort, Int) async throws(BiliError) -> CommentResult
	typealias Poster = @MainActor (Source, String, Int?, Int?, [ComposedPicture]) async throws(BiliError) -> PostCommentResult

	private(set) var source: Source?
	private(set) var comments: [CommentResult.CommentItem] = [] {
		didSet { rowsRevision &+= 1 }
	}
	private(set) var total = 0
	private(set) var sort: CommentSort
	private(set) var feedback = CommentLoadFeedback()
	private(set) var closed = false
	private(set) var hasMore = true
	private(set) var receipt: Receipt?
	private(set) var page = 1

	@ObservationIgnored private(set) var rowsRevision: UInt64 = 0
	@ObservationIgnored private(set) var deletionRevision: UInt64 = 0
	@ObservationIgnored private var admission = FeedLoadAdmission()
	private var loadingToken: FeedLoadToken?
	@ObservationIgnored private var activeRollback: Snapshot?
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
	@ObservationIgnored private var threadStoreSession: UUID?
	@ObservationIgnored private let loader: Loader
	@ObservationIgnored private let poster: Poster

	var isLoading: Bool { loadingToken != nil }
	var admissionGeneration: UInt64 { admission.generation }
	var showsSkeletons: Bool {
		!closed && comments.isEmpty && (isLoading || (!feedback.hasLoaded && feedback.failure == nil))
	}

	init(
		defaultSort: CommentSort = .top,
		loader: @escaping Loader = CommentFeedStore.defaultLoad,
		poster: @escaping Poster = CommentFeedStore.defaultPost
	) {
		self.sort = defaultSort
		self.loader = loader
		self.poster = poster
	}

	static func defaultLoad(_ source: Source, _ sort: CommentSort, _ page: Int) async throws(BiliError) -> CommentResult {
		try await CommentAPI.getComments(oid: source.oid, type: source.type, sort: sort.apiValue, pn: page)
	}

	static func defaultPost(
		_ source: Source,
		_ message: String,
		_ root: Int?,
		_ parent: Int?,
		_ pictures: [ComposedPicture]
	) async throws(BiliError) -> PostCommentResult {
		guard let authentication = UserAPI.RelationMutationAuthentication.captureCurrent() else {
			throw .authRequired
		}
		return try await CommentAPI.postComment(
			oid: source.oid,
			message: message,
			type: source.type,
			root: root,
			parent: parent,
			pictures: pictures,
			authentication: authentication,
			expectedSessionGeneration: authentication.sessionGeneration
		)
	}

	static func isClosedCommentsError(_ error: BiliError) -> Bool {
		if case .apiError(let code, _) = error {
			return code == 12002 || code == 12061
		}
		return false
	}

	func bind(source next: Source?, resetSort: CommentSort? = nil) {
		guard source != next else { return }
		retireRequests()
		source = next
		comments = []
		total = 0
		if let resetSort { sort = resetSort }
		feedback = CommentLoadFeedback()
		closed = false
		hasMore = true
		receipt = nil
		page = 1
		threadStores.removeAll()
		threadStoreSession = nil
	}

	func retireRequests() {
		let rollback = activeRollback
		activeRollback = nil
		admission.supersede()
		loadTask?.cancel()
		loadTask = nil
		loadingToken = nil
		if let rollback, !closed {
			restore(rollback)
		}
	}

	func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
		let session = AuthManager.shared.sessionGeneration
		if threadStoreSession != session {
			threadStores.removeAll()
			threadStoreSession = session
		}
		if let existing = threadStores[target.id] { return existing }
		let store = CommentThreadStore()
		threadStores[target.id] = store
		return store
	}

	func visibleComments(upMid: Int?, bypassContentFilter: Bool = false) -> [CommentResult.CommentItem] {
		CommentDisplayPipeline.visibleComments(
			from: comments,
			upMid: upMid,
			bypassContentFilter: bypassContentFilter
		)
	}

	func shouldShowFilterLoadMore(upMid: Int?, minimumVisible: Int = 5) -> Bool {
		let visible = visibleComments(upMid: upMid)
		return CommentDisplayPipeline.shouldShowFilterLoadMore(
			rawCount: comments.count,
			visibleCount: visible.count,
			closed: closed,
			hasMore: hasMore,
			isLoading: isLoading,
			minimumVisible: minimumVisible
		)
	}

	func removeComment(rpid: Int) {
		let before = comments.count
		comments.removeAll { $0.rpid == rpid }
		let removed = before - comments.count
		guard removed > 0 else { return }
		total = max(0, total - removed)
		deletionRevision &+= 1
	}

	@discardableResult
	func insertAccepted(_ comment: CommentResult.CommentItem) -> Bool {
		guard !closed, comments.insertAcceptedTopLevelCommentIfNeeded(comment) else { return false }
		total += 1
		return true
	}

	func prepareRequest(
		purpose: RequestPurpose,
		from expectedSource: Source? = nil,
		rollback: Snapshot? = nil
	) -> PreparedRequest? {
		let targetSource = expectedSource ?? source
		guard !Task.isCancelled, let targetSource, targetSource == source else { return nil }
		let kind: FeedLoadKind = purpose == .initial ? .initial : .refresh
		let token = admission.supersedeAndAdmit(kind: kind, cursor: "1")
		loadingToken = token
		activeRollback = rollback
		feedback.started()
		return PreparedRequest(
			source: targetSource,
			sort: sort,
			page: 1,
			token: token,
			purpose: purpose,
			receipt: nil,
			rollback: rollback
		)
	}

	func prepareSort(
		_ nextSort: CommentSort,
		from expectedSource: Source? = nil,
		clearsWhileLoading: Bool = true
	) -> PreparedRequest? {
		let targetSource = expectedSource ?? source
		guard !Task.isCancelled, let targetSource, targetSource == source, nextSort != sort else { return nil }
		let snapshot = Snapshot(
			sort: sort,
			rows: comments,
			total: total,
			page: page,
			hasMore: hasMore,
			closed: closed,
			feedback: feedback,
			receipt: receipt
		)
		sort = nextSort
		if clearsWhileLoading {
			comments = []
			receipt = nil
			page = 1
			hasMore = true
		}
		return prepareRequest(purpose: .sort, from: targetSource, rollback: snapshot)
	}

	func prepareMore(from expectedReceipt: Receipt? = nil) -> PreparedRequest? {
		let currentReceipt = expectedReceipt ?? receipt
		guard !Task.isCancelled, let source, let currentReceipt,
			  currentReceipt == receipt, currentReceipt.source == source,
			  currentReceipt.sort == sort, !closed, hasMore, !isLoading,
			  let token = admission.admit(kind: .pagination, cursor: String(page)) else { return nil }
		loadingToken = token
		activeRollback = nil
		feedback.started()
		return PreparedRequest(
			source: source,
			sort: sort,
			page: page,
			token: token,
			purpose: .append,
			receipt: currentReceipt,
			rollback: nil
		)
	}

	private func owns(_ request: PreparedRequest) -> Bool {
		guard !Task.isCancelled, request.source == source, request.sort == sort,
			  admission.isCurrent(request.token), loadingToken == request.token else { return false }
		return request.purpose != .append || request.receipt == receipt
	}

	@discardableResult
	func perform(_ request: PreparedRequest) async -> Bool {
		var succeeded = false
		defer { finish(request, succeeded: succeeded) }
		guard owns(request) else { return false }
		let response: Result<CommentResult, BiliError>
		do {
			response = .success(try await loader(request.source, request.sort, request.page))
		} catch {
			response = .failure(error)
		}
		guard owns(request) else { return false }

		switch response {
		case .success(let result):
			if request.purpose == .append {
				var incoming = result.replies ?? []
				let deletionsBefore = deletionRevision
				var preparedRows: [CommentResult.CommentItem]?
				while true {
					let rev = rowsRevision
					guard let prepared = try? await FeedCollectionPolicy.appendingAgainstRetainedIDs(
						existing: comments,
						incoming: incoming,
						id: { $0.rpid }
					), owns(request) else { return false }
					if rev == rowsRevision {
						preparedRows = prepared.rows
						break
					}
					incoming = prepared.accepted
				}
				guard let preparedRows else { return false }
				comments = preparedRows
				if let count = result.page?.count {
					total = FeedCollectionPolicy.totalAfterLocalRemovals(
						count,
						removals: deletionRevision &- deletionsBefore
					)
				}
			} else {
				comments = FeedCollectionPolicy.replaceDeduplicated(result.repliesWithPinned, id: \.rpid)
				receipt = Receipt(source: request.source, sort: request.sort, lineage: UUID())
				if let count = result.page?.count {
					total = count
				} else if request.purpose == .initial {
					total = 0
				}
			}
			page = request.page + 1
			hasMore = result.cursorIsEnd != true && !(result.replies ?? []).isEmpty
			if closed { closed = false }
			feedback.succeeded()
			succeeded = true
			return true

		case .failure(let error):
			guard !Task.isCancelled else { return false }
			feedback.failed(page: request.page)
			if request.purpose == .acceptedPost { return false }
			if request.purpose != .append, Self.isClosedCommentsError(error) {
				closed = true
				comments = []
				total = 0
				if request.purpose == .initial { page = 1 }
				hasMore = false
				receipt = Receipt(source: request.source, sort: request.sort, lineage: UUID())
			}
			return false
		}
	}

	private func finish(_ request: PreparedRequest, succeeded: Bool) {
		let wasCurrent = loadingToken == request.token
		admission.finish(request.token, succeeded: succeeded)
		guard wasCurrent else { return }
		loadingToken = nil
		activeRollback = nil
		if !succeeded, request.purpose == .sort, request.source == source,
		   !closed, let rollback = request.rollback {
			restore(rollback)
		}
	}

	private func restore(_ snapshot: Snapshot) {
		sort = snapshot.sort
		comments = snapshot.rows
		total = snapshot.total
		page = snapshot.page
		hasMore = snapshot.hasMore
		closed = snapshot.closed
		if feedback.failure == nil {
			feedback = snapshot.feedback
		}
		receipt = snapshot.receipt
	}

	@discardableResult
	func loadInitial() -> Task<Void, Never>? {
		guard !isLoading, !feedback.hasLoaded, feedback.failure == nil,
			  let request = prepareRequest(purpose: .initial) else { return nil }
		return launch(request)
	}

	@discardableResult
	func refresh() -> Task<Void, Never>? {
		guard let request = prepareRequest(purpose: .refresh) else { return nil }
		return launch(request)
	}

	@discardableResult
	func switchSort(to nextSort: CommentSort, clearsWhileLoading: Bool = true) -> Task<Void, Never>? {
		guard let request = prepareSort(nextSort, clearsWhileLoading: clearsWhileLoading) else { return nil }
		return launch(request)
	}

	@discardableResult
	func loadMore() -> Task<Void, Never>? {
		guard let request = prepareMore() else { return nil }
		return launch(request)
	}

	@discardableResult
	func retry() -> Task<Void, Never>? {
		guard !isLoading else { return nil }
		return feedback.failure == .pagination ? loadMore() : refresh()
	}

	private func launch(_ request: PreparedRequest) -> Task<Void, Never> {
		loadTask?.cancel()
		let task = Task { [weak self] in
			guard let self else { return }
			await self.perform(request)
		}
		loadTask = task
		return task
	}

	func postComment(
		message: String,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		onToast: (@MainActor (String, ToastMessage.Style) -> Void)? = nil,
		onFailure: @MainActor (CommentSendFailure, BiliError?) -> Void = { _, _ in }
	) async -> Int? {
		guard !Task.isCancelled, let activeSource = source else { return nil }
		let account = AuthManager.shared.sessionGeneration
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		let result: PostCommentResult
		do {
			result = try await poster(activeSource, message, root, parent, pictures)
		} catch {
			guard account == AuthManager.shared.sessionGeneration, source == activeSource,
				  !error.isCancellation else { return nil }
			onFailure(CommentSendFailure(error), error)
			return nil
		}
		guard account == AuthManager.shared.sessionGeneration, source == activeSource else { return nil }
		guard let rpid = result.rpid, rpid > 0 else {
			onFailure(.unconfirmed, nil)
			return nil
		}

		if let refreshRequest = prepareRequest(purpose: .acceptedPost, from: activeSource) {
			await perform(refreshRequest)
		}
		guard account == AuthManager.shared.sessionGeneration, source == activeSource else { return nil }
		if !closed, let created = result.acceptedTopLevelReply(matching: rpid, root: root, parent: parent) {
			_ = insertAccepted(created)
		}

		if let verification, ExperimentalSettingsStore.shared.isCurrentAutoVerification(verification) {
			CommentVisibilityChecker.verifyAfterPosting(
				oid: activeSource.oid,
				type: activeSource.type,
				rpid: rpid,
				root: root,
				verification: verification,
				isStillRelevant: { [weak self] in
					self?.source == activeSource && AuthManager.shared.sessionGeneration == account
				},
				present: { text, style in
					if let onToast {
						onToast(text, style)
					} else {
						AppNoticeCenter.shared.show(text, style: style)
					}
				}
			)
		} else {
			let text = String(localized: "Comment posted")
			if let onToast {
				onToast(text, .success)
			} else {
				AppNoticeCenter.shared.show(text, style: .success)
			}
		}
		return rpid
	}
}

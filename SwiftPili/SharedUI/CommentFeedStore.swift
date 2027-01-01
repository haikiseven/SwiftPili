import Foundation
import Observation
import UIKit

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
		var rows: [CommentResult.CommentItem]
		var total: Int
		let page: CommentListPage?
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
		let page: CommentListPage
		let token: FeedLoadToken
		let purpose: RequestPurpose
		let receipt: Receipt?
		fileprivate let rollback: Snapshot?
	}

	typealias Loader = @MainActor (Source, CommentSort, CommentListPage) async throws(BiliError) -> CommentResult
	typealias Poster = @MainActor (Source, String, Int?, Int?, [ComposedPicture]) async throws(BiliError) -> PostCommentResult

	private(set) var source: Source?
	private(set) var comments: [CommentResult.CommentItem] = [] {
		didSet { rowsRevision &+= 1 }
	}
	private(set) var total = 0
	private(set) var sort: CommentSort
	private(set) var feedback = CommentLoadFeedback()
	private(set) var closed = false
	var hasMore: Bool { page != nil }
	private(set) var receipt: Receipt?
	private(set) var page: CommentListPage? = .first

	@ObservationIgnored private(set) var rowsRevision: UInt64 = 0
	@ObservationIgnored private(set) var deletionRevision: UInt64 = 0
	@ObservationIgnored private var admission = FeedLoadAdmission()
	private var loadingToken: FeedLoadToken?
	@ObservationIgnored private var activeRollback: Snapshot?
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
	@ObservationIgnored private var threadStoreOrder: [CommentThreadTarget.Identity] = []
	@ObservationIgnored private var threadStoreSession: UUID?
	@ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
	private static let maxThreadStores = 8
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

	static func defaultLoad(_ source: Source, _ sort: CommentSort, _ page: CommentListPage) async throws(BiliError) -> CommentResult {
		try await CommentAPI.getComments(oid: source.oid, type: source.type, sort: sort.apiValue, page: page)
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
		receipt = nil
		page = .first
		threadStores.removeAll()
		threadStoreOrder.removeAll()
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
			threadStoreOrder.removeAll()
			threadStoreSession = session
		}
		if let existing = threadStores[target.id] {
			touchThreadStore(target.id)
			return existing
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
		var rollbackRemoved = 0
		if var rollback = activeRollback {
			let rollbackBefore = rollback.rows.count
			rollback.rows.removeAll { $0.rpid == rpid }
			rollbackRemoved = rollbackBefore - rollback.rows.count
			if rollbackRemoved > 0 {
				rollback.total = max(0, rollback.total - rollbackRemoved)
			}
			activeRollback = rollback
		}
		let effectiveRemoved = max(removed, rollbackRemoved)
		guard effectiveRemoved > 0 else { return }
		total = max(0, total - effectiveRemoved)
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
			page: .first,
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
		let snapshot = activeRollback ?? Snapshot(
			sort: sort,
			rows: comments,
			total: total,
			page: page,
			closed: closed,
			feedback: feedback,
			receipt: receipt
		)
		sort = nextSort
		if clearsWhileLoading {
			comments = []
			receipt = nil
			page = .first
		}
		return prepareRequest(purpose: .sort, from: targetSource, rollback: snapshot)
	}

	func prepareMore(from expectedReceipt: Receipt? = nil) -> PreparedRequest? {
		let currentReceipt = expectedReceipt ?? receipt
		guard !Task.isCancelled, let source, let currentReceipt,
			  currentReceipt == receipt, currentReceipt.source == source,
			  currentReceipt.sort == sort, !closed, let page, !isLoading,
			  let token = admission.admit(kind: .pagination, cursor: page.admissionKey) else { return nil }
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
			page = result.nextPage
			if closed { closed = false }
			feedback.succeeded()
			succeeded = true
			return true

		case .failure(let error):
			guard !Task.isCancelled else { return false }
			feedback.failed(page: request.page.number)
			if request.purpose == .acceptedPost { return false }
			if request.purpose != .append, Self.isClosedCommentsError(error) {
				closed = true
				comments = []
				total = 0
				page = nil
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
		let rollback = activeRollback ?? request.rollback
		activeRollback = nil
		if !succeeded, request.purpose == .sort, request.source == source,
		   !closed, let rollback {
			restore(rollback)
		}
	}

	private func restore(_ snapshot: Snapshot) {
		sort = snapshot.sort
		comments = snapshot.rows
		total = snapshot.total
		page = snapshot.page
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
		if feedback.failure == .pagination, let more = loadMore() { return more }
		return refresh()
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

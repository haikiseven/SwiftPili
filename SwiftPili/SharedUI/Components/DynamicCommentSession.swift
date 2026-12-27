import Foundation
import Observation

@MainActor
@Observable
final class DynamicCommentSession {
	struct Source: Hashable {
		let dynamicID: String?
		let oid: Int
		let type: Int
	}

	typealias Loader = @MainActor (Source, CommentSort, CommentListPage) async throws(BiliError) -> CommentResult

	let source: Source?
	private let account = AuthManager.shared.sessionGeneration
	private let store: CommentFeedStore
	@ObservationIgnored private var retired = false
	@ObservationIgnored private weak var owner: AnyObject?

	init(source: Source?, loader: @escaping Loader = DynamicCommentSession.fetch) {
		self.source = source
		self.store = CommentFeedStore(
			defaultSort: .top,
			loader: { feedSource, sort, page async throws(BiliError) in
				let dyn = Source(
					dynamicID: feedSource.key.isEmpty ? nil : feedSource.key,
					oid: feedSource.oid,
					type: feedSource.type
				)
				return try await loader(dyn, sort, page)
			}
		)
		if let source {
			store.bind(source: .init(oid: source.oid, type: source.type, key: source.dynamicID ?? ""))
		}
	}

	private static func fetch(_ source: Source, _ sort: CommentSort, _ page: CommentListPage) async throws(BiliError) -> CommentResult {
		try await CommentAPI.getComments(oid: source.oid, type: source.type, sort: sort.apiValue, page: page)
	}

	var comments: [CommentResult.CommentItem] { store.comments }
	var total: Int { store.total }
	var sort: CommentSort { store.sort }
	var feedback: CommentLoadFeedback { store.feedback }
	var closed: Bool { store.closed }
	var lineage: UUID? { store.receipt?.lineage }
	var hasMore: Bool { store.hasMore }
	var isLoading: Bool { store.isLoading }
	var isCurrent: Bool { !retired && account == AuthManager.shared.sessionGeneration }
	var showsSkeletons: Bool { store.showsSkeletons }

	func owns(_ page: AnyObject) -> Bool { isCurrent && owner === page }

	func attach(_ owner: AnyObject) {
		self.owner = owner
		retired = false
	}

	@discardableResult
	func start() -> Task<Void, Never>? {
		guard isCurrent, source != nil else { return nil }
		return store.loadInitial()
	}

	@discardableResult
	func loadNext(lineage expected: UUID?) -> Task<Void, Never>? {
		guard isCurrent, source != nil, !closed, expected == lineage, hasMore, !isLoading else { return nil }
		if lineage == nil {
			return store.loadInitial()
		}
		return store.loadMore()
	}

	@discardableResult
	func retry(lineage expected: UUID?) -> Task<Void, Never>? {
		guard isCurrent, expected == lineage, !isLoading else { return nil }
		return feedback.failure == .pagination ? loadNext(lineage: expected) : refresh()
	}

	@discardableResult
	func refresh(sort requested: CommentSort? = nil) -> Task<Void, Never>? {
		guard isCurrent, source != nil else { return nil }
		if let requested {
			return store.switchSort(to: requested, clearsWhileLoading: false)
		}
		return store.refresh()
	}

	func stop(owner: AnyObject) {
		guard self.owner === owner else { return }
		self.owner = nil
		retired = true
		store.retireRequests()
	}

	func remove(_ id: Int, lineage expected: UUID?) {
		guard isCurrent, expected == lineage else { return }
		store.removeComment(rpid: id)
	}

	func insertAccepted(_ comment: CommentResult.CommentItem) {
		guard isCurrent else { return }
		_ = store.insertAccepted(comment)
	}
}

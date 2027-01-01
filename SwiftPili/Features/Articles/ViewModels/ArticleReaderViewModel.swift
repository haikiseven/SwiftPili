import Foundation
import Observation

@MainActor
@Observable
final class ArticleReaderViewModel {
	struct SourceReceipt: Hashable, Sendable {
		fileprivate let cvid: Int
		fileprivate let revision: UInt64
		fileprivate let account: BlocklistManager.AccountSource?
	}

	struct CommentListReceipt: Hashable, Sendable {
		fileprivate let source: SourceReceipt
		let lineage: UUID
	}

	fileprivate enum CommentRequestMode: Sendable {
		case append(CommentListReceipt?)
		case replacement
	}

	fileprivate struct CommentSortSnapshot: Sendable {
		let sort: CommentSort
		var comments: [CommentResult.CommentItem]
		let feedback: CommentLoadFeedback
		let receipt: CommentListReceipt?
		let page: CommentListPage?
	}

	struct PreparedCommentRequest: Sendable {
		fileprivate let source: SourceReceipt
		let sortValue: Int
		fileprivate let page: CommentListPage
		fileprivate let mode: CommentRequestMode
		fileprivate let token: FeedLoadToken
	}

	nonisolated static let maxCoinsPerArticle = 2

	var info: ArticleViewInfo?
	private(set) var header = ArticleReaderHeader.Content()

	private var account: BlocklistManager.AccountSource?

	private var mutationAuthentication: UserAPI.RelationMutationAuthentication? {
		guard let account, BlocklistManager.AccountSource.capture() == account else { return nil }
		return UserAPI.RelationMutationAuthentication.capture(mid: account.mid)
	}
	var blocks: [ArticleBlock] = [] {
		didSet {
			guard !suppressBlocksDidSet else { return }
			let result = ArticleContentParser.indexBlocksWithImages(blocks)
			indexedBlocks = result.indexed
			imageURLs = result.imageURLs
		}
	}
	private(set) var indexedBlocks: [IndexedArticleBlock] = []
	private(set) var imageURLs: [URL] = []
	var isLoading = false
	var parseFailed = false
	var liked = false
	var likeCount = 0
	var favorited = false
	var favoriteCount = 0
	var coinedCount = 0
	var coinStatCount = 0
	enum Action: Hashable {
		case like, favorite, coin
	}

	private var actionRequests: [Action: UUID] = [:]

	var isMutatingAction: Bool { isPerforming(.favorite) || isPerforming(.coin) }

	func isPerforming(_ action: Action) -> Bool { actionRequests[action] != nil }

	var isCoined: Bool { coinedCount > 0 }
	var remainingCoins: Int { max(0, Self.maxCoinsPerArticle - coinedCount) }

	var comments: [CommentResult.CommentItem] = [] {
		didSet { commentRowsRevision &+= 1 }
	}
	@ObservationIgnored private var commentRowsRevision: UInt64 = 0
	@ObservationIgnored private var suppressBlocksDidSet = false
	var commentTotal = 0
	private(set) var commentSort: CommentSort = .latest
	private(set) var commentFeedback = CommentLoadFeedback()
	private(set) var commentsClosed = false
	var isLoadingComments: Bool { commentLoadingToken != nil }
	private(set) var commentListReceipt: CommentListReceipt?

	@ObservationIgnored private var page: CommentListPage? = .first
	@ObservationIgnored private var commentAdmission = FeedLoadAdmission()
	@ObservationIgnored private var pendingCommentSort: CommentSortSnapshot?
	private var commentLoadingToken: FeedLoadToken?
	private(set) var cvid = 0
	private var sourceRevision: UInt64 = 0
	@ObservationIgnored private var loadingCVID: Int?
	@ObservationIgnored private var settledCVID: Int?
	@ObservationIgnored private var loadGeneration: UInt64 = 0
	let commentComposer = SingleDraftCommentComposer()
	@ObservationIgnored private var threadStores: [CommentThreadTarget.Identity: CommentThreadStore] = [:]
	@ObservationIgnored private var threadStoreKey: (cvid: Int, revision: UInt64, session: UUID)?

	func threadStore(for target: CommentThreadTarget) -> CommentThreadStore {
		let session = AuthManager.shared.sessionGeneration
		if threadStoreKey?.cvid != cvid
			|| threadStoreKey?.revision != sourceRevision
			|| threadStoreKey?.session != session {
			threadStores.removeAll()
			threadStoreKey = (cvid, sourceRevision, session)
		}
		if let existing = threadStores[target.id] { return existing }
		let store = CommentThreadStore()
		threadStores[target.id] = store
		return store
	}

	func removeComment(rpid: Int) {
		let before = comments.count
		comments.removeAll { $0.rpid == rpid }
		let removed = before - comments.count
		let rollbackBefore = pendingCommentSort?.comments.count ?? 0
		pendingCommentSort?.comments.removeAll { $0.rpid == rpid }
		let rollbackRemoved = rollbackBefore - (pendingCommentSort?.comments.count ?? 0)
		let effectiveRemoved = max(removed, rollbackRemoved)
		guard effectiveRemoved > 0 else { return }
		commentTotal = max(0, commentTotal - effectiveRemoved)
	}

	func source(for requestedCvid: Int) -> SourceReceipt? {
		guard requestedCvid > 0, cvid == requestedCvid,
			  account == BlocklistManager.AccountSource.capture() else { return nil }
		return SourceReceipt(cvid: cvid, revision: sourceRevision, account: account)
	}

	func load(cvid: Int) async {
		let account = BlocklistManager.AccountSource.capture()
		let sourceChanged = self.cvid != cvid || self.account != account
		guard !Task.isCancelled, sourceChanged || (settledCVID != cvid && loadingCVID != cvid) else { return }
		let authentication = account.flatMap { UserAPI.RelationMutationAuthentication.capture(mid: $0.mid) }
		loadGeneration &+= 1
		let generation = loadGeneration
		loadingCVID = cvid
		settledCVID = nil
		if self.cvid != cvid {
			info = nil
			header = ArticleReaderHeader.Content()
			blocks = []
			parseFailed = false
		}
		if sourceChanged {
			self.account = account
			sourceRevision &+= 1
			commentComposer.resetSource()
			commentAdmission.supersede()
			pendingCommentSort = nil
			commentLoadingToken = nil
			comments = []
			commentTotal = 0
			commentSort = .latest
			page = .first
			commentListReceipt = nil
			commentFeedback = CommentLoadFeedback()
			commentsClosed = false
			actionRequests.removeAll()
			liked = false
			likeCount = 0
			favorited = false
			favoriteCount = 0
			coinedCount = 0
			coinStatCount = 0
		}
		self.cvid = cvid
		isLoading = true
		defer {
			if generation == loadGeneration {
				isLoading = false
				if loadingCVID == cvid { loadingCVID = nil }
			}
		}

		async let infoFetch = try? ArticleAPI.getViewInfoDetail(cvid: cvid, authentication: authentication)
		async let pageFetch = try? ArticleAPI.fetchReadPage(cvid: cvid, authentication: authentication)
		let document: ParsedArticle?
		if let page = await pageFetch, !Task.isCancelled {
			let work = Task.detached(priority: .userInitiated) { ArticleContentParser.parse(page, cvid: cvid) }
			document = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
		} else {
			document = nil
		}
		let loadedDetail = await infoFetch
		guard admitsLoad(cvid: cvid, generation: generation, account: account) else { return }
		if let loadedDetail { applyViewInfoDetail(loadedDetail) }
		publishDocument(document, metadata: loadedDetail)
		guard !parseFailed else { return }

		async let profile: Void = resolveMissingAuthor(cvid: cvid, generation: generation, account: account)
		let commentsSettled: Bool
		if commentListReceipt != nil || commentsClosed {
			commentsSettled = true
		} else if let commentSource = source(for: cvid),
				  let request = prepareCommentLoad(from: commentSource) {
			commentsSettled = await performCommentRequest(request)
		} else {
			commentsSettled = false
		}
		await profile
		guard admitsLoad(cvid: cvid, generation: generation, account: account), commentsSettled else { return }
		settledCVID = cvid
	}

	private func admitsLoad(cvid: Int, generation: UInt64, account: BlocklistManager.AccountSource?) -> Bool {
		!Task.isCancelled && self.cvid == cvid && loadGeneration == generation
			&& BlocklistManager.AccountSource.capture() == account
	}

	private func publishDocument(_ document: ParsedArticle?, metadata: ArticleViewInfoDetail?) {
		let info = metadata?.info
		let mid = info?.mid ?? document?.mid
		let parsedAuthor = document?.author.flatMap { $0.mid == mid ? $0 : nil }
		let name = parsedAuthor?.name ?? info?.authorName
		let covers = [info?.bannerUrl].compactMap { $0 }
			+ (metadata?.coverURLs ?? []) + (metadata?.originalCoverURLs ?? [])
		header = ArticleReaderHeader.Content(
			title: info?.title ?? document?.title,
			banner: document?.banner ?? covers.lazy.compactMap { ArticlePicture(source: $0) }.first,
			author: name.map { DetailAuthor(mid: mid ?? 0, name: $0, avatarURL: parsedAuthor?.avatarURL) },
			reads: info?.stats?.view
		)
		if let content = document?.content {
			suppressBlocksDidSet = true
			blocks = content.blocks
			indexedBlocks = content.indexedBlocks
			imageURLs = content.imageURLs
			suppressBlocksDidSet = false
		}
		parseFailed = blocks.isEmpty
	}

	private func resolveMissingAuthor(cvid: Int, generation: UInt64, account: BlocklistManager.AccountSource?) async {
		guard let mid = header.author?.mid ?? info?.mid, mid > 0,
			  header.author?.avatarURL?.isEmpty != false,
			  let profile = try? await UserAPI.getUserInfo(mid: mid), profile.mid == mid,
			  admitsLoad(cvid: cvid, generation: generation, account: account) else { return }
		header.author = DetailAuthor(mid: mid, name: header.author?.name ?? profile.name, avatarURL: profile.face)
	}

	func applyViewInfoDetail(_ detail: ArticleViewInfoDetail) {
		info = detail.info
		liked = detail.info.like == 1
		likeCount = detail.info.stats?.like ?? 0
		favorited = detail.favorited
		favoriteCount = detail.favoriteCount
		coinedCount = detail.coinedCount
		coinStatCount = detail.coinCount
	}

	func toggleLike(from source: SourceReceipt) async {
		guard !isPerforming(.like), let authentication = actionAuthentication(for: source) else { return }
		let request = beginAction(.like)
		defer { finishAction(.like, request: request) }
		let wasLiked = liked
		let wasCount = likeCount
		liked.toggle()
		likeCount = max(0, likeCount + (liked ? 1 : -1))
		do {
			_ = try await ArticleAPI.setLike(cvid: source.cvid, like: liked, authentication: authentication)
		} catch {
			guard ownsAction(.like, request: request, source: source) else { return }
			PlayerLog.log("[ArticleVM] like failed: \(error)")
			liked = wasLiked
			likeCount = wasCount
			if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
				if case .authRequired = error {
					AppNoticeCenter.shared.showError(String(localized: "Login required"))
				} else {
					AppNoticeCenter.shared.showError(String(localized: "Like failed"))
				}
			}
		}
	}

	func toggleFavorite(from source: SourceReceipt) async {
		guard !isMutatingAction, let authentication = actionAuthentication(for: source) else { return }
		let wasFavorited = favorited
		let wasCount = favoriteCount
		let targetFavorite = !wasFavorited
		let request = beginAction(.favorite)
		defer { finishAction(.favorite, request: request) }
		favorited = targetFavorite
		favoriteCount = max(0, wasCount + (targetFavorite ? 1 : -1))
		do {
			_ = try await ArticleAPI.setFavorite(
				cvid: source.cvid, favorite: targetFavorite, authentication: authentication
			)
			guard !Task.isCancelled, ownsAction(.favorite, request: request, source: source) else { return }
			AppNoticeCenter.shared.show(
				targetFavorite
					? String(localized: "Added to favorites")
					: String(localized: "Removed from favorites"),
				style: .success
			)
		} catch {
			guard ownsAction(.favorite, request: request, source: source) else { return }
			PlayerLog.log("[ArticleVM] favorite failed: \(error)")
			favorited = wasFavorited
			favoriteCount = wasCount
			if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
				if case .authRequired = error {
					AppNoticeCenter.shared.showError(String(localized: "Login required"))
				} else {
					AppNoticeCenter.shared.showError(String(localized: "Favorite action failed"))
				}
			}
		}
	}

	func giveCoin(count: Int, from source: SourceReceipt) async {
		guard !isMutatingAction, let authentication = actionAuthentication(for: source) else { return }
		let clampedCount = min(Self.maxCoinsPerArticle, max(1, count))
		guard coinedCount + clampedCount <= Self.maxCoinsPerArticle else {
			AppNoticeCenter.shared.show(
				String(localized: "Already gave the maximum coins"),
				style: .warning
			)
			return
		}
		guard let upMid = info?.mid, upMid > 0 else {
			AppNoticeCenter.shared.showError(String(localized: "Coin failed"))
			return
		}
		let request = beginAction(.coin)
		defer { finishAction(.coin, request: request) }
		do {
			_ = try await ArticleAPI.giveCoin(
				cvid: source.cvid, upMid: upMid, count: clampedCount, authentication: authentication
			)
			guard ownsAction(.coin, request: request, source: source) else { return }
			coinedCount = min(Self.maxCoinsPerArticle, coinedCount + clampedCount)
			coinStatCount += clampedCount
			guard !Task.isCancelled else { return }
			AppNoticeCenter.shared.show(
				clampedCount == 2
					? String(localized: "2 coins added")
					: String(localized: "Coin added"),
				style: .success
			)
		} catch {
			guard ownsAction(.coin, request: request, source: source) else { return }
			PlayerLog.log("[ArticleVM] coin failed: \(error)")
			if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
				if case .authRequired = error {
					AppNoticeCenter.shared.showError(String(localized: "Login required"))
				} else if case let .apiError(code, message) = error {
					AppNoticeCenter.shared.showError(
						String(localized: "Coin failed (\(code)): \(message)")
					)
				} else {
					AppNoticeCenter.shared.showError(String(localized: "Coin failed"))
				}
			}
		}
	}

	private func actionAuthentication(for source: SourceReceipt) -> UserAPI.RelationMutationAuthentication? {
		guard !Task.isCancelled, self.source(for: source.cvid) == source else { return nil }
		return mutationAuthentication
	}

	private func beginAction(_ action: Action) -> UUID {
		let request = UUID()
		actionRequests[action] = request
		return request
	}

	private func ownsAction(_ action: Action, request: UUID, source: SourceReceipt) -> Bool {
		actionRequests[action] == request && self.source(for: source.cvid) == source
	}

	private func finishAction(_ action: Action, request: UUID) {
		guard actionRequests[action] == request else { return }
		actionRequests[action] = nil
	}

	func prepareMoreComments(from receipt: CommentListReceipt?) -> PreparedCommentRequest? {
		guard let receipt, receipt == commentListReceipt else { return nil }
		return prepareCommentLoad(from: receipt.source)
	}

	private func prepareCommentLoad(from source: SourceReceipt) -> PreparedCommentRequest? {
		guard !Task.isCancelled, self.source(for: source.cvid) == source,
			  let requestedPage = page, commentLoadingToken == nil else { return nil }
		let kind: FeedLoadKind = requestedPage == .first ? .initial : .pagination
		guard let token = commentAdmission.admit(kind: kind, cursor: requestedPage.admissionKey) else { return nil }
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(source: source, sortValue: commentSort.apiValue, page: requestedPage,
									  mode: .append(commentListReceipt), token: token)
	}

	func prepareCommentSort(_ sort: CommentSort, from source: SourceReceipt) -> PreparedCommentRequest? {
		guard !Task.isCancelled, self.source(for: source.cvid) == source,
			  !commentsClosed, sort != commentSort else { return nil }
		let snapshot = pendingCommentSort ?? CommentSortSnapshot(
			sort: commentSort,
			comments: comments,
			feedback: commentFeedback,
			receipt: commentListReceipt,
			page: page
		)
		// A page from the previous order must not be appended, even if the new first page fails.
		commentSort = sort
		commentListReceipt = nil
		comments = []
		page = .first
		commentFeedback = CommentLoadFeedback()
		return prepareCommentRefresh(from: source, rollback: snapshot)
	}

	func prepareCommentRefresh(from source: SourceReceipt) -> PreparedCommentRequest? {
		prepareCommentRefresh(from: source, rollback: nil)
	}

	private func prepareCommentRefresh(
		from source: SourceReceipt,
		rollback: CommentSortSnapshot?
	) -> PreparedCommentRequest? {
		guard !Task.isCancelled, self.source(for: source.cvid) == source else { return nil }
		pendingCommentSort = rollback
		let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(source: source, sortValue: commentSort.apiValue, page: .first,
									  mode: .replacement, token: token)
	}

	@discardableResult
	func performCommentRequest(_ request: PreparedCommentRequest) async -> Bool {
		var succeeded = false
		defer {
			let wasCurrent = commentLoadingToken == request.token
			commentAdmission.finish(request.token, succeeded: succeeded)
			if wasCurrent {
				commentLoadingToken = nil
				defer { pendingCommentSort = nil }
				if !succeeded, !commentsClosed, comments.isEmpty,
				   source(for: request.source.cvid) == request.source,
				   let rollback = pendingCommentSort {
					commentSort = rollback.sort
					comments = rollback.comments
					commentFeedback = rollback.feedback
					commentListReceipt = rollback.receipt
					page = rollback.page
				}
			}
		}
		guard !Task.isCancelled, isCurrentCommentRequest(request) else { return false }
		let authentication: CommentAPI.ListAuthentication
		if request.source.account != nil {
			guard let captured = mutationAuthentication else { return false }
			authentication = .account(captured)
		} else {
			authentication = .anonymous
		}
		do {
			let result = try await CommentAPI.getComments(
				oid: request.source.cvid, type: 12, sort: request.sortValue, page: request.page,
				authentication: authentication
			)
			guard !Task.isCancelled, isCurrentCommentRequest(request) else { return false }
			var incoming = request.page == .first ? result.repliesWithPinned : (result.replies ?? [])
			var rows = incoming
			if case .append = request.mode {
				while true {
					let revision = commentRowsRevision
					guard let prepared = try? await FeedCollectionPolicy.appendingAgainstRetainedIDs(
						existing: comments, incoming: incoming, id: { $0.rpid }
					), !Task.isCancelled, isCurrentCommentRequest(request) else { return false }
					if revision == commentRowsRevision {
						rows = prepared.rows
						break
					}
					incoming = prepared.accepted
				}
			}
			publishComments(result, rows: rows, for: request)
			commentFeedback.succeeded()
			commentsClosed = false
			succeeded = true
			return true
		} catch {
			guard !Task.isCancelled, isCurrentCommentRequest(request) else { return false }
			commentFeedback.failed(page: request.page.number)
			if case .apiError(let code, _) = error, code == 12002 || code == 12061 {
				commentsClosed = true
				return true
			}
			PlayerLog.log("[ArticleVM] comments failed: \(error)")
			return false
		}
	}

	private func isCurrentCommentRequest(_ request: PreparedCommentRequest) -> Bool {
		guard commentLoadingToken == request.token, commentAdmission.isCurrent(request.token),
			  source(for: request.source.cvid) == request.source else { return false }
		switch request.mode {
		case .replacement:
			return true
		case .append(let receipt):
			return receipt == commentListReceipt
		}
	}

	private func publishComments(
		_ result: CommentResult, rows: [CommentResult.CommentItem], for request: PreparedCommentRequest
	) {
		comments = rows
		if request.page == .first {
			commentListReceipt = CommentListReceipt(source: request.source, lineage: UUID())
		}
		commentTotal = result.page?.count ?? commentTotal
		page = result.nextPage
	}

	func postComment(
		message: String,
		root: Int?,
		parent: Int?,
		pictures: [ComposedPicture],
		expectedSource: SourceReceipt
	) async -> SingleDraftCommentComposer.Outcome {
		guard !Task.isCancelled, !commentsClosed,
			  source(for: expectedSource.cvid) == expectedSource,
			  let authentication = mutationAuthentication else { return .failed(nil) }
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		do {
			let result = try await CommentAPI.postComment(
				oid: expectedSource.cvid,
				message: message,
				type: 12,
				root: root,
				parent: parent,
				pictures: pictures,
				authentication: authentication
			)
			guard !Task.isCancelled, source(for: expectedSource.cvid) == expectedSource else { return .failed(nil) }
			guard let rpid = result.rpid, rpid > 0 else {
				return .sendFailed(.unconfirmed, nil)
			}
			CommentVisibilityChecker.verifyAfterPosting(
				oid: expectedSource.cvid,
				type: 12,
				rpid: rpid,
				root: root,
				verification: verification
			)
			if let request = prepareCommentRefresh(from: expectedSource) {
				await performCommentRequest(request)
			}
			guard !Task.isCancelled, source(for: expectedSource.cvid) == expectedSource else { return .failed(nil) }
			if !commentsClosed, commentListReceipt?.source == expectedSource,
			   let created = result.acceptedTopLevelReply(matching: rpid, root: root, parent: parent),
			   comments.insertAcceptedTopLevelCommentIfNeeded(created) {
				commentTotal += 1
			}
			return .accepted
		} catch {
			guard !Task.isCancelled, !error.isCancellation,
				  source(for: expectedSource.cvid) == expectedSource else { return .failed(nil) }
			PlayerLog.log("[ArticleVM] post failed: \(error)")
			return .sendFailed(CommentSendFailure(error), error)
		}
	}
}

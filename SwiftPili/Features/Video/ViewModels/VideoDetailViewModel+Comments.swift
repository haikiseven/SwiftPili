import Foundation

@MainActor
extension VideoDetailViewModel {
	struct CommentSource: Equatable, Sendable {
		let videoID: VideoID
		let aid: Int
		let generation: UInt64
	}

	struct CommentRevocationWitness: Sendable {
		let source: CommentSource
		let generation: UInt64
	}

	struct CommentListReceipt: Equatable, Sendable {
		let source: CommentSource
		let sort: CommentSort
		let lineage: UUID
	}

	struct CommentSnapshot: Sendable {
		let sort: CommentSort
		let source: CommentSource
		var rows: [CommentResult.CommentItem]
		var total: Int
		let page: CommentListPage?
		let closed: Bool
		let loadedAid: Int?
		let receipt: CommentListReceipt?
	}

	enum CommentRequestPurpose: Sendable {
		case initial, refresh, sort, acceptedPost, append
	}

	struct PreparedCommentRequest: Sendable {
		let source: CommentSource
		let sort: CommentSort
		let page: CommentListPage
		let token: FeedLoadToken
		let purpose: CommentRequestPurpose
		let receipt: CommentListReceipt?
	}

	struct CommentLocateIntent: Equatable {
		let receipt: CommentListReceipt
		let generation: UInt64
	}

	enum CommentLocation {
		case found(CommentLocateIntent)
		case missing(CommentLocateIntent)
		case superseded
	}

	func retireCommentRequests() {
		commentAdmission.supersede()
		pendingCommentSort = nil
		commentRecoverySeed = nil
		commentLoadingToken = nil
	}

	func prepareCommentRefresh(from source: CommentSource?) -> PreparedCommentRequest? {
		prepareCommentRequest(purpose: .refresh, from: source)
	}

	func prepareCommentSort(_ sort: CommentSort, from source: CommentSource?) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let source, source == currentCommentSource,
			  sort != commentSort else { return nil }
		if pendingCommentSort?.source != source {
			pendingCommentSort = CommentSnapshot(
				sort: commentSort, source: source,
				rows: comments, total: commentTotal, page: commentPage,
				closed: commentsClosed,
				loadedAid: commentsLoadedAid, receipt: commentListReceipt
			)
		}
		commentSort = sort
		comments = []
		commentsLoadedAid = nil
		commentListReceipt = nil
		commentPage = .first
		return prepareCommentRequest(purpose: .sort, from: source)
	}

	func prepareCommentRequest(
		purpose: CommentRequestPurpose,
		from source: CommentSource?
	) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let source, source == currentCommentSource else { return nil }
		if purpose != .sort { pendingCommentSort = nil }
		commentRecoverySeed = nil
		let kind: FeedLoadKind = purpose == .initial ? .initial : .refresh
		let token = commentAdmission.supersedeAndAdmit(kind: kind, cursor: "1")
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(
			source: source, sort: commentSort, page: .first, token: token,
			purpose: purpose, receipt: nil
		)
	}

	static let commentPrefetchDistance = 5

	func prepareMoreComments(
		from receipt: CommentListReceipt?, appearingRpid: Int? = nil
	) -> PreparedCommentRequest? {
		guard !Task.isCancelled, let receipt, receipt == commentListReceipt,
			  receipt.source == currentCommentSource, receipt.sort == commentSort,
			  !commentsClosed, let commentPage, !isLoadingComments,
			  appearingRpid.map({ rpid in
				  comments.suffix(Self.commentPrefetchDistance).contains { $0.rpid == rpid }
			  }) ?? true,
			  let token = commentAdmission.admit(kind: .pagination, cursor: commentPage.admissionKey)
		else { return nil }
		commentLoadingToken = token
		commentFeedback.started()
		return PreparedCommentRequest(
			source: receipt.source, sort: receipt.sort, page: commentPage,
			token: token, purpose: .append, receipt: receipt
		)
	}

	private func ownsCommentRequest(_ request: PreparedCommentRequest) -> Bool {
		guard !Task.isCancelled, request.source == currentCommentSource,
			  request.sort == commentSort, commentAdmission.isCurrent(request.token),
			  commentLoadingToken == request.token else { return false }
		return request.purpose != .append || request.receipt == commentListReceipt
	}

	func fetchCommentResponse(_ request: PreparedCommentRequest?) async -> Result<CommentResult, BiliError>? {
		guard let request, ownsCommentRequest(request) else { return nil }
		do {
			return .success(try await CommentAPI.getComments(
				oid: request.source.aid, sort: request.sort.apiValue, page: request.page
			))
		} catch {
			return .failure(error)
		}
	}

	@discardableResult
	func performCommentRequest(_ request: PreparedCommentRequest) async -> Bool {
		var succeeded = false
		defer { finishCommentRequest(request, succeeded: succeeded) }
		let response = await fetchCommentResponse(request)
		guard ownsCommentRequest(request) else { return false }
		var preparedAppend: [CommentResult.CommentItem]?
		var preparedTotal: Int?
		if request.purpose == .append, case .success(let result)? = response {
			var incoming = result.replies ?? []
			let deletionRevision = commentDeletionRevision
			while true {
				let revision = commentRowsRevision
				guard let prepared = try? await FeedCollectionPolicy.appendingAgainstRetainedIDs(
					existing: comments, incoming: incoming, id: { $0.rpid }
				), ownsCommentRequest(request) else { return false }
				if revision == commentRowsRevision {
					preparedAppend = prepared.rows
					break
				}
				incoming = prepared.accepted
			}
			if let count = result.page?.count {
				preparedTotal = FeedCollectionPolicy.totalAfterLocalRemovals(
					count, removals: commentDeletionRevision &- deletionRevision
				)
			}
		}
		succeeded = consumeCommentResponse(
			response, for: request, preparedAppend: preparedAppend, preparedTotal: preparedTotal
		)
		return succeeded
	}

	func finishCommentRequest(_ request: PreparedCommentRequest, succeeded: Bool) {
		let wasCurrent = commentLoadingToken == request.token
		commentAdmission.finish(request.token, succeeded: succeeded)
		guard wasCurrent else { return }
		commentLoadingToken = nil
		defer { pendingCommentSort = nil }
		// If a sort-switch request was cancelled (not superseded by a newer request),
		// restore the previous list and sort so the comment section does not strand empty.
		if !succeeded, request.purpose == .sort,
		   request.source == currentCommentSource,
		   comments.isEmpty, !commentsClosed,
		   let snapshot = pendingCommentSort, snapshot.source == request.source {
			restoreCommentSnapshot(snapshot)
		}
	}

	private func restoreCommentSnapshot(_ snapshot: CommentSnapshot) {
		pendingCommentSort = nil
		commentSort = snapshot.sort
		comments = snapshot.rows
		commentTotal = snapshot.total
		commentPage = snapshot.page
		commentsClosed = snapshot.closed
		commentsLoadedAid = snapshot.loadedAid
		commentListReceipt = snapshot.receipt
	}

	@discardableResult
	func consumeCommentResponse(
		_ response: Result<CommentResult, BiliError>?, for request: PreparedCommentRequest,
		preparedAppend: [CommentResult.CommentItem]? = nil, preparedTotal: Int? = nil
	) -> Bool {
		guard ownsCommentRequest(request), let response else { return false }
		switch response {
		case .success(let result):
			return publishCommentResponse(
				result, for: request, preparedAppend: preparedAppend, preparedTotal: preparedTotal
			)
		case .failure(let error):
			guard !Task.isCancelled else { return false }
			commentFeedback.failed(page: request.page.number)
			if request.purpose == .acceptedPost { return false }
			if request.purpose == .append {
				PlayerLog.log("[VideoDetailVM] comments page \(request.page.number) failed: \(error)")
			} else if Self.isClosedCommentsError(error) {
				settleUnavailableComments(error, for: request)
			} else if request.purpose == .initial {
				// Keep commentsLoadedAid/commentListReceipt unset on transient initial failures so
				// retention recovery and retry remain possible instead of locking comments as ready.
				PlayerLog.log("[VideoDetailVM] initial comments failed: \(error)")
			} else if request.purpose == .sort, comments.isEmpty, !commentsClosed,
					  let snapshot = pendingCommentSort, snapshot.source == request.source {
				restoreCommentSnapshot(snapshot)
			}
			return false
		}
	}

	private func publishCommentResponse(
		_ result: CommentResult, for request: PreparedCommentRequest,
		preparedAppend: [CommentResult.CommentItem]?, preparedTotal: Int?
	) -> Bool {
		if request.purpose == .append {
			guard let preparedAppend else { return false }
			publishCommentAppend(preparedAppend)
		} else {
			comments = result.repliesWithPinned
			commentListReceipt = CommentListReceipt(
				source: request.source, sort: request.sort, lineage: UUID()
			)
		}
		let nextTotal = preparedTotal ?? result.page?.count ?? (request.purpose == .initial ? 0 : commentTotal)
		if commentTotal != nextTotal { commentTotal = nextTotal }
		commentPage = result.nextPage
		if commentsClosed { commentsClosed = false }
		commentsLoadedAid = request.source.aid
		commentFeedback.succeeded()
		return true
	}

	private func settleUnavailableComments(_ error: BiliError, for request: PreparedCommentRequest) {
		commentsClosed = Self.isClosedCommentsError(error)
		comments = []
		commentTotal = 0
		commentPage = nil
		commentsLoadedAid = request.source.aid
		commentListReceipt = CommentListReceipt(source: request.source, sort: request.sort, lineage: UUID())
		if request.purpose == .initial {
			PlayerLog.log("[VideoDetailVM] comments unavailable (closed=\(commentsClosed)): \(error)")
		}
	}

	@discardableResult
	func ensureCommentSource(for requestedID: VideoID) -> CommentSource? {
		if let current = currentCommentSource, current.videoID == requestedID {
			return current
		}
		guard loadedID == requestedID,
			  let aid = videoInfo?.aid, aid > 0,
			  error == nil,
			  unavailability == nil,
			  metadataAccountSession == nil || metadataAccountSession == AuthManager.shared.sessionGeneration else {
			return nil
		}
		let source = CommentSource(videoID: requestedID, aid: aid, generation: commentSourceGeneration)
		let previousSource = commentMetadataSource
		let previousReceipt = commentListReceipt
		commentMetadataSource = source
		commentRevocationWitness = nil
		if let previousSource, let previousReceipt, previousReceipt.source == previousSource,
		   previousSource.videoID == requestedID, previousSource.aid == aid {
			commentListReceipt = CommentListReceipt(
				source: source,
				sort: previousReceipt.sort,
				lineage: previousReceipt.lineage
			)
		} else if commentListReceipt?.source != source {
			commentListReceipt = nil
		}
		return source
	}

	func recoverCommentsAfterProvedLiveReactivation(id: VideoID) {
		let source: CommentSource
		if let oldSource = commentMetadataSource,
		   let witness = commentRevocationWitness, witness.source == oldSource,
		   witness.generation == commentSourceGeneration,
		   oldSource.generation != commentSourceGeneration,
		   retainedCommentMetadataMatches(oldSource, id: id) {
			let refreshed = CommentSource(videoID: id, aid: oldSource.aid, generation: commentSourceGeneration)
			let retainedReceipt = commentListReceipt
			retireCommentRequests()
			commentMetadataSource = refreshed
			commentRevocationWitness = nil
			if let retainedReceipt, retainedReceipt.source == oldSource {
				commentListReceipt = CommentListReceipt(
					source: refreshed, sort: retainedReceipt.sort, lineage: UUID()
				)
				return
			}
			commentsLoadedAid = nil
			source = refreshed
		} else if let ensured = ensureCommentSource(for: id) {
			guard !commentsClosed, !commentsReadyForNavigation, comments.isEmpty,
				  !isLoadingComments, commentRecoverySeed == nil else { return }
			source = ensured
		} else {
			return
		}
		let seed = commentAdmission.generation
		commentRecoverySeed = seed
		Task { [weak self] in
			guard let self else { return }
			defer {
				if self.commentRecoverySeed == seed { self.commentRecoverySeed = nil }
			}
			guard self.currentCommentSource == source,
				  self.commentAdmission.generation == seed,
				  !self.commentsReadyForNavigation,
				  let request = self.prepareCommentRequest(purpose: .initial, from: source) else { return }
			await self.performCommentRequest(request)
		}
	}

	private func isCurrentCommentLocateIntent(_ intent: CommentLocateIntent) -> Bool {
		!Task.isCancelled && intent.receipt == commentListReceipt
			&& intent.receipt.source == currentCommentSource && intent.receipt.sort == commentSort
			&& intent.generation == commentAdmission.generation
	}

	func isCurrentCommentLocation(_ location: CommentLocation) -> Bool {
		switch location {
		case .found(let intent), .missing(let intent): return isCurrentCommentLocateIntent(intent)
		case .superseded: return false
		}
	}

	func locateComment(rpid: Int) async -> CommentLocation {
		guard !Task.isCancelled, commentsReadyForNavigation,
			  let receipt = commentListReceipt, receipt.sort == commentSort else { return .superseded }
		let intent = CommentLocateIntent(receipt: receipt, generation: commentAdmission.generation)
		guard isCurrentCommentLocateIntent(intent) else { return .superseded }
		guard rpid > 0 else { return .missing(intent) }
		if comments.contains(where: { $0.rpid == rpid }) { return .found(intent) }
		while commentsHaveMore {
			guard isCurrentCommentLocateIntent(intent),
				  let request = prepareMoreComments(from: receipt) else { return .superseded }
			let countBefore = comments.count
			await performCommentRequest(request)
			guard isCurrentCommentLocateIntent(intent) else { return .superseded }
			if comments.contains(where: { $0.rpid == rpid }) { return .found(intent) }
			guard comments.count > countBefore else { break }
		}
		guard isCurrentCommentLocateIntent(intent), !isLoadingComments else { return .superseded }
		return .missing(intent)
	}

	func postComment(
		message: String,
		root: Int? = nil,
		parent: Int? = nil,
		pictures: [ComposedPicture] = [],
		onFailure: @MainActor (CommentSendFailure, BiliError?) -> Void = { _, _ in }
	) async -> Int? {
		guard !Task.isCancelled, let source = currentCommentSource else { return nil }
		guard let authentication = UserAPI.RelationMutationAuthentication.captureCurrent() else {
			onFailure(CommentSendFailure(.authRequired), .authRequired)
			return nil
		}
		let verification = ExperimentalSettingsStore.shared.captureAutoVerification()
		let aid = source.aid
		let generation = source.generation
		let result: PostCommentResult
		do {
			result = try await CommentAPI.postComment(
				oid: aid,
				message: message,
				root: root,
				parent: parent,
				pictures: pictures,
				authentication: authentication,
				expectedSessionGeneration: authentication.sessionGeneration
			)
		} catch {
			guard isCurrentCommentSource(aid: aid, generation: generation),
				  !error.isCancellation else { return nil }
			PlayerLog.log("[VideoDetailVM] post comment failed: \(error)")
			onFailure(CommentSendFailure(error), error)
			return nil
		}
		guard isCurrentCommentSource(aid: aid, generation: generation) else { return nil }
		guard let rpid = result.rpid, rpid > 0 else {
			onFailure(.unconfirmed, nil)
			return nil
		}
		if let request = prepareCommentRequest(purpose: .acceptedPost, from: currentCommentSource) {
			await performCommentRequest(request)
		}
		guard isCurrentCommentSource(aid: aid, generation: generation) else { return nil }
		if !commentsClosed, commentsReadyForNavigation,
		   let created = result.acceptedTopLevelReply(matching: rpid, root: root, parent: parent),
		   comments.insertAcceptedTopLevelCommentIfNeeded(created) {
			commentTotal += 1
		}

		if let verification, ExperimentalSettingsStore.shared.isCurrentAutoVerification(verification) {
			CommentVisibilityChecker.verifyAfterPosting(
				oid: aid,
				type: 1,
				rpid: rpid,
				root: root,
				verification: verification,
				isStillRelevant: { [weak self] in
					self?.isCurrentCommentSource(aid: aid, generation: generation) == true
				},
				present: { [weak self] text, style in
					self?.showToast(text, style: style)
				}
			)
		} else {
			showToast(String(localized: "Comment posted"), style: .success)
		}
		return rpid
	}

	private func isCurrentCommentSource(aid: Int, generation: UInt64) -> Bool {
		!Task.isCancelled && currentCommentSource?.aid == aid && currentCommentSource?.generation == generation
	}
}

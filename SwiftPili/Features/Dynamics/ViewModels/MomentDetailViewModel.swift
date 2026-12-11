import Foundation
import Observation

@MainActor
enum MomentDetailSeedCache {
    struct SeedEntry {
        let item: DynamicFeedResult.DynamicItem
        let liked: Bool?
        let likeCount: Int?
        let seededAt: ContinuousClock.Instant
        var lastAccess: ContinuousClock.Instant
    }

    struct Snapshot {
        let dynamicId: String
        let item: DynamicFeedResult.DynamicItem
        let liked: Bool
        let likeCount: Int
        let localForwardDelta: Int
        let isFollowingAuthor: Bool?
        let comments: [CommentResult.CommentItem]
        let commentTotal: Int
        let commentsClosed: Bool
        let commentSort: CommentSort
        let fetchedAt: ContinuousClock.Instant
    }

    private struct SnapshotEntry {
        var snapshot: Snapshot
        var lastAccess: ContinuousClock.Instant
    }

    private static let maxSeeds = 24
    private static let maxSnapshots = 8
    private static let seedMaxAge: Duration = .seconds(300)
    private static let snapshotMaxAge: Duration = .seconds(90)
    private static let maxCachedComments = 40

    private static var accountSession: UUID?
    private static var seedEntries: [String: SeedEntry] = [:]
    private static var snapshotEntries: [String: SnapshotEntry] = [:]

    static func seed(
        _ item: DynamicFeedResult.DynamicItem,
        likeState: (liked: Bool, count: Int)? = nil
    ) {
        prune()
        let now = ContinuousClock.now
        if let id = item.idStr, !id.isEmpty {
            seedEntries[id] = SeedEntry(
                item: item,
                liked: likeState?.liked,
                likeCount: likeState?.count,
                seededAt: now,
                lastAccess: now
            )
            trimSeedsIfNeeded()
        }
        if let author = item.modules?.moduleAuthor, let mid = author.mid, mid > 0 {
            UserSpaceSeedCache.seedProfile(mid: mid, name: author.name, face: author.face)
        }
        if let orig = item.orig?.item {
            if let origID = orig.idStr, !origID.isEmpty, seedEntries[origID] == nil {
                seedEntries[origID] = SeedEntry(
                    item: orig,
                    liked: nil,
                    likeCount: nil,
                    seededAt: now,
                    lastAccess: now
                )
                trimSeedsIfNeeded()
            }
            if let origAuthor = orig.modules?.moduleAuthor, let mid = origAuthor.mid, mid > 0 {
                UserSpaceSeedCache.seedProfile(mid: mid, name: origAuthor.name, face: origAuthor.face)
            }
        }
    }

    static func seedEntry(for dynamicId: String) -> SeedEntry? {
        prune()
        guard var entry = seedEntries[dynamicId] else { return nil }
        entry.lastAccess = .now
        seedEntries[dynamicId] = entry
        return entry
    }

    static func snapshot(for dynamicId: String) -> Snapshot? {
        prune()
        guard var entry = snapshotEntries[dynamicId] else { return nil }
        entry.lastAccess = .now
        snapshotEntries[dynamicId] = entry
        return entry.snapshot
    }

    static func store(_ snapshot: Snapshot) {
        prune()
        let trimmed = Snapshot(
            dynamicId: snapshot.dynamicId,
            item: snapshot.item,
            liked: snapshot.liked,
            likeCount: snapshot.likeCount,
            localForwardDelta: snapshot.localForwardDelta,
            isFollowingAuthor: snapshot.isFollowingAuthor,
            comments: Array(snapshot.comments.prefix(maxCachedComments)),
            commentTotal: snapshot.commentTotal,
            commentsClosed: snapshot.commentsClosed,
            commentSort: snapshot.commentSort,
            fetchedAt: snapshot.fetchedAt
        )
        let now = ContinuousClock.now
        snapshotEntries[snapshot.dynamicId] = SnapshotEntry(snapshot: trimmed, lastAccess: now)
        if snapshotEntries.count > maxSnapshots,
           let oldest = snapshotEntries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            snapshotEntries[oldest] = nil
        }
    }

    static func remove(dynamicId: String) {
        prune()
        seedEntries[dynamicId] = nil
        snapshotEntries[dynamicId] = nil
    }

    private static func trimSeedsIfNeeded() {
        while seedEntries.count > maxSeeds,
              let oldest = seedEntries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            seedEntries[oldest] = nil
        }
    }

    private static func prune() {
        let currentSession = AuthManager.shared.sessionGeneration
        if accountSession != currentSession {
            seedEntries.removeAll()
            snapshotEntries.removeAll()
            accountSession = currentSession
            return
        }
        let now = ContinuousClock.now
        seedEntries = seedEntries.filter { $0.value.seededAt.duration(to: now) <= seedMaxAge }
        snapshotEntries = snapshotEntries.filter { $0.value.snapshot.fetchedAt.duration(to: now) <= snapshotMaxAge }
    }
}

@MainActor
@Observable
final class MomentDetailViewModel {
    enum InteractionLoadFailure: Sendable, Equatable {
        case initial, refresh, pagination
    }

    struct ReactionEntry: Identifiable, Sendable {
        let id: String
        let item: DynamicReactionResult.ReactionItem

        init(
            sourceID: String,
            cursor: String,
            itemIndex: Int,
            item: DynamicReactionResult.ReactionItem
        ) {
            id = "\(sourceID.utf8.count):\(sourceID)|\(cursor.utf8.count):\(cursor)|\(itemIndex)"
            self.item = item
        }
    }

    private static let likeAction = "赞了"
    private static let reactionScanPageLimit = 3

    var item: DynamicFeedResult.DynamicItem?
    var isLoading = false
    var error: String?
    var comments: [CommentResult.CommentItem] = []
    var commentTotal = 0
    private(set) var commentFeedback = CommentLoadFeedback()
    private(set) var commentListLineage: UUID?
    var isLoadingComments = false
    private(set) var isAwaitingInitialComments = false
    var commentsClosed = false
    var liked = false
    var likeCount = 0
    var localForwardDelta = 0
    var isFollowingAuthor: Bool?
    var isTogglingFollow = false
    var commentSort: CommentSort = .top

    @ObservationIgnored private var page = 1
    @ObservationIgnored private var hasMore = true
    private(set) var oid: Int?

    fileprivate struct CommentSource: Equatable {
        let dynamicID: String
        let oid: Int?
        let type: Int
    }

    struct CommentSourceReceipt: Equatable, Sendable {
        fileprivate let dynamicID: String
        fileprivate let oid: Int
        fileprivate let type: Int
        fileprivate let generation: UInt64
    }

    let commentUpload = CommentComposerUploadOwner()
    @ObservationIgnored private let commentComposerID = UUID()
    private var commentReplacementEpoch: UInt64 = 0
    private(set) var commentSendError: String?
    private var detailGeneration: UInt64 = 0
    @ObservationIgnored private var loadingDetailID: String?
    @ObservationIgnored private var settledDetailID: String?
    private var readyCommentGeneration: UInt64?
    @ObservationIgnored private var commentRequestedID: String?
    @ObservationIgnored private var adoptedCommentSource: CommentSource?
    @ObservationIgnored private var commentAdmission = FeedLoadAdmission()
    @ObservationIgnored private var commentLoadingToken: FeedLoadToken?
    @ObservationIgnored private var commentListSort: CommentSort = .top
    @ObservationIgnored private var hasLocalLikeMutation = false
    @ObservationIgnored private var hasLocalFollowMutation = false
    @ObservationIgnored private var hydratedSnapshotFreshAt: ContinuousClock.Instant?

    init(initialDynamicId: String? = nil) {
        if let initialDynamicId {
            hydrateFromCacheIfAvailable(dynamicId: initialDynamicId)
        }
    }

    var forwards: [DynamicForwardItem] = []
    var isLoadingForwards = false
    private(set) var forwardsLoaded = false
    private(set) var forwardFailure: InteractionLoadFailure?
    private(set) var forwardReportedTotal: Int?
    @ObservationIgnored private var forwardOffset = ""
    private(set) var forwardsHaveMore = true
    @ObservationIgnored private var forwardContinuationCursors: Set<String> = []

    var reactions: [ReactionEntry] = []
    var isLoadingReactions = false
    private(set) var reactionsLoaded = false
    private(set) var reactionFailure: InteractionLoadFailure?
    private(set) var reactionsHaveMore = true
    private(set) var reactionsNeedContinuation = false
    private(set) var reactionsHaveUnclassifiedActions = false
    private(set) var reactionReportedTotal: Int?
    @ObservationIgnored private var reactionOffset = ""

    @ObservationIgnored private var interactionDynamicID: String?
    @ObservationIgnored private var reactionCursorSourceID: String?
    @ObservationIgnored private var reactionVisitedCursors: Set<String> = []
    @ObservationIgnored private var forwardAdmission = FeedLoadAdmission()
    @ObservationIgnored private var forwardLoadingToken: FeedLoadToken?
    @ObservationIgnored private var reactionAdmission = FeedLoadAdmission()
    @ObservationIgnored private var reactionLoadingToken: FeedLoadToken?

    var commentType: Int { item?.basic?.commentType ?? 17 }
    var authorMid: Int? { item?.modules?.moduleAuthor?.mid }
    var authorName: String? { item?.modules?.moduleAuthor?.name }
    var authorFace: String? { item?.modules?.moduleAuthor?.face }
    var forwardCount: Int { max(0, (item?.modules?.moduleStat?.forward?.count ?? 0) + localForwardDelta) }
    var hasKnownForwardCount: Bool { item?.modules?.moduleStat?.forward?.count != nil || localForwardDelta > 0 }
    var hasKnownLikeCount: Bool { item?.modules?.moduleStat?.like?.count != nil }

    var canFollowAuthor: Bool {
        guard let mid = authorMid, mid > 0 else { return false }
        let viewerMid = AuthManager.shared.dedeUserID.flatMap(Int.init)
        return mid != viewerMid
    }

    static func shareURL(for dynamicId: String) -> URL? {
        let trimmed = dynamicId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: "https://t.bilibili.com/\(trimmed)")
    }

    var copyableBodyText: String? {
        guard let dynamic = item?.modules?.moduleDynamic else { return nil }
        var sections: [String] = []
        if let title = dynamic.major?.opus?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            sections.append(title)
        }
        if let desc = dynamic.desc?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !desc.isEmpty {
            sections.append(desc)
        } else if let summary = dynamic.major?.opus?.summary?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty {
            sections.append(summary)
        } else if let archiveTitle = dynamic.major?.archive?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !archiveTitle.isEmpty {
            sections.append(archiveTitle)
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    var readyCommentSource: CommentSourceReceipt? {
        guard let generation = readyCommentGeneration,
              let source = adoptedCommentSource, let oid = source.oid,
              isCurrentCommentSource(source, generation: generation) else { return nil }
        return CommentSourceReceipt(
            dynamicID: source.dynamicID, oid: oid, type: source.type,
            generation: generation
        )
    }

    var commentComposerContext: CommentComposerUploadOwner.Context {
        CommentComposerUploadOwner.Context(
            owner: commentComposerID, sourceRevision: detailGeneration, replacementEpoch: commentReplacementEpoch
        )
    }

    func commentSource(for requestedID: String) -> CommentSourceReceipt? {
        guard commentRequestedID == requestedID else { return nil }
        return readyCommentSource
    }

    func commentDraftWasReplaced() {
        commentReplacementEpoch &+= 1
        commentUpload.retire()
        commentSendError = nil
    }

    func clearCommentSendError() {
        commentSendError = nil
    }

    func removeComment(rpid: Int) {
        comments.removeAll { $0.rpid == rpid }
        commentTotal = max(0, commentTotal - 1)
        storeCurrentSnapshotIfPossible()
    }

    func load(dynamicId: String) async {
        guard !Task.isCancelled else { return }
        guard settledDetailID != dynamicId, loadingDetailID != dynamicId else { return }
        if item?.idStr != dynamicId {
            hydrateFromCacheIfAvailable(dynamicId: dynamicId)
        }
        if let freshAt = hydratedSnapshotFreshAt,
           item?.idStr == dynamicId,
           !isAwaitingInitialComments,
           freshAt.duration(to: .now) <= .seconds(15) {
            settledDetailID = dynamicId
            isLoading = false
            return
        }

        let seededItem = (item?.idStr == dynamicId) ? item : nil
        let hasHydratedComments = seededItem != nil && (!comments.isEmpty || commentsClosed)
        detailGeneration &+= 1
        let generation = detailGeneration
        loadingDetailID = dynamicId
        settledDetailID = nil
        if seededItem == nil {
            readyCommentGeneration = nil
        }
        commentRequestedID = dynamicId
        commentUpload.retire()
        commentSendError = nil
        retireInteractionRequests()
        if commentSort != commentListSort { commentSort = commentListSort }
        commentAdmission.supersede()
        commentLoadingToken = nil
        isLoadingComments = false
        isLoading = true
        defer {
            if generation == detailGeneration {
                isLoading = false
                isAwaitingInitialComments = false
                if loadingDetailID == dynamicId { loadingDetailID = nil }
            }
        }

        if let seededItem {
            adoptCommentSource(
                seededItem,
                requestedID: dynamicId,
                generation: generation,
                preservingExistingComments: hasHydratedComments
            )
            let seededSource = adoptedCommentSource
            let canStartCommentsImmediately = !hasHydratedComments && seededSource?.oid != nil
            isAwaitingInitialComments = canStartCommentsImmediately
            let followCheckStarted = startFollowStatusCheckIfNeeded(for: seededItem, generation: generation)

            async let detailOutcome = fetchDetailOutcome(dynamicId: dynamicId)
            let parallelCommentsTask: Task<Bool, Never>? = canStartCommentsImmediately
                ? Task { [weak self] in
                    guard let self else { return false }
                    return await self.loadMoreComments()
                }
                : nil
            defer { parallelCommentsTask?.cancel() }

            let detailResult = await detailOutcome
            guard generation == detailGeneration, !Task.isCancelled else {
                parallelCommentsTask?.cancel()
                return
            }

            switch detailResult {
            case .success(let result):
                guard let freshItem = result.item else {
                    parallelCommentsTask?.cancel()
                    if self.item == nil {
                        error = "This moment is unavailable."
                    }
                    return
                }
                applyFetchedDetailItem(
                    freshItem,
                    preservingLocalMutations: true,
                    followCheckAlreadyStarted: followCheckStarted,
                    generation: generation
                )
                let freshSource = makeCommentSource(freshItem, requestedID: dynamicId)
                if freshSource == seededSource {
                    let commentsSettled: Bool
                    if let parallelCommentsTask {
                        commentsSettled = await parallelCommentsTask.value
                    } else if hasHydratedComments || freshSource.oid == nil {
                        commentsSettled = true
                    } else {
                        commentsSettled = await loadMoreComments()
                    }
                    guard generation == detailGeneration, !Task.isCancelled, commentsSettled else { return }
                    settledDetailID = dynamicId
                    storeCurrentSnapshot(for: dynamicId)
                } else {
                    parallelCommentsTask?.cancel()
                    commentAdmission.supersede()
                    commentLoadingToken = nil
                    isLoadingComments = false
                    adoptCommentSource(freshItem, requestedID: dynamicId, generation: generation)
                    let commentsSettled = await loadMoreComments()
                    guard generation == detailGeneration, !Task.isCancelled, commentsSettled else { return }
                    settledDetailID = dynamicId
                    storeCurrentSnapshot(for: dynamicId)
                }

            case .failure(let error):
                guard !error.isCancellation else {
                    parallelCommentsTask?.cancel()
                    return
                }
                PlayerLog.log("[MomentDetailVM] detail refresh failed (keeping seeded item): \(error)")
                if let parallelCommentsTask {
                    let commentsSettled = await parallelCommentsTask.value
                    guard generation == detailGeneration, !Task.isCancelled, commentsSettled else { return }
                    settledDetailID = dynamicId
                    storeCurrentSnapshot(for: dynamicId)
                } else if hasHydratedComments {
                    settledDetailID = dynamicId
                }
            }
            return
        }

        do {
            let result = try await DynamicAPI.getDetail(dynamicId: dynamicId)
            guard generation == detailGeneration, !Task.isCancelled else { return }
            guard let item = result.item else {
                error = "This moment is unavailable."
                return
            }
            applyFetchedDetailItem(
                item,
                preservingLocalMutations: false,
                followCheckAlreadyStarted: false,
                generation: generation
            )
            adoptCommentSource(item, requestedID: dynamicId, generation: generation)
            let commentsSettled = await loadMoreComments()
            guard generation == detailGeneration, !Task.isCancelled, commentsSettled else { return }
            settledDetailID = dynamicId
            storeCurrentSnapshot(for: dynamicId)
        } catch {
            guard generation == detailGeneration, !Task.isCancelled, !error.isCancellation else { return }
            self.error = "\(error)"
            PlayerLog.log("[MomentDetailVM] load failed: \(error)")
        }
    }

    func loadMoreForwards() async {
        guard !Task.isCancelled, forwardsHaveMore, forwardLoadingToken == nil,
              let context = interactionRequestContext() else { return }
        let requestedOffset = forwardOffset
        let kind: FeedLoadKind = forwardsLoaded ? .pagination : .initial
        guard let token = forwardAdmission.admit(kind: kind, cursor: "offset:\(requestedOffset)") else { return }
        await performForwardRequest(
            sourceID: context.sourceID, generation: context.generation,
            offset: requestedOffset, token: token, replacing: !forwardsLoaded
        )
    }

    func refreshForwards() async {
        guard !Task.isCancelled, let context = interactionRequestContext() else { return }
        let token = forwardAdmission.supersedeAndAdmit(kind: .refresh, cursor: "offset:")
        await performForwardRequest(
            sourceID: context.sourceID, generation: context.generation,
            offset: "", token: token, replacing: true
        )
    }

    func loadMoreReactions(continuing: Bool = false) async {
        guard !Task.isCancelled, AuthManager.shared.isLoggedIn,
              reactionsHaveMore, reactionLoadingToken == nil,
              !reactionsNeedContinuation || continuing,
              let context = interactionRequestContext() else { return }
        let requestedOffset = reactionOffset
        let kind: FeedLoadKind = reactionsLoaded ? .pagination : .initial
        guard let token = reactionAdmission.admit(kind: kind, cursor: "offset:\(requestedOffset)") else { return }
        await performReactionScan(
            sourceID: context.sourceID, generation: context.generation,
            offset: requestedOffset, token: token, replacing: false
        )
    }

    func refreshReactions() async {
        guard !Task.isCancelled, AuthManager.shared.isLoggedIn,
              let context = interactionRequestContext() else { return }
        let token = reactionAdmission.supersedeAndAdmit(kind: .refresh, cursor: "offset:")
        await performReactionScan(
            sourceID: context.sourceID, generation: context.generation,
            offset: "", token: token, replacing: true
        )
    }

    @discardableResult
    func loadMoreComments() async -> Bool {
        guard !Task.isCancelled,
              let source = adoptedCommentSource,
              let generation = readyCommentGeneration,
              isCurrentCommentSource(source, generation: generation),
              hasMore, commentLoadingToken == nil else { return false }
        guard source.oid != nil else { return true }
        let requestedPage = page
        let kind: FeedLoadKind = requestedPage == 1 ? .initial : .pagination
        guard let token = commentAdmission.admit(kind: kind, cursor: "page:\(requestedPage)") else { return false }
        commentLoadingToken = token
        commentFeedback.started()
        isLoadingComments = true
        let outcome = await loadComments(source, generation: generation, page: requestedPage, token: token, replacing: false)
        return outcome == .success
    }

    func refreshComments(from expectedSource: CommentSourceReceipt?) async {
        guard !Task.isCancelled, let expectedSource, readyCommentSource == expectedSource,
              let source = adoptedCommentSource, let generation = readyCommentGeneration else { return }
        let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
        commentLoadingToken = token
        commentFeedback.started()
        isLoadingComments = true
        _ = await loadComments(source, generation: generation, page: 1, token: token, replacing: true)
    }

    func setCommentSort(_ sort: CommentSort) async {
        guard !Task.isCancelled, sort != commentSort,
              let source = adoptedCommentSource, let generation = readyCommentGeneration,
              isCurrentCommentSource(source, generation: generation) else { return }
        commentSort = sort
        let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
        commentLoadingToken = token
        commentFeedback.started()
        isLoadingComments = true
        _ = await loadComments(
            source, generation: generation, page: 1, token: token, replacing: true, sort: sort
        )
    }

    func toggleLike() async {
        guard let dynamicId = item?.idStr else { return }
        let wasLiked = liked
        let wasCount = likeCount
        hasLocalLikeMutation = true
        liked.toggle()
        likeCount = max(0, likeCount + (liked ? 1 : -1))
        storeCurrentSnapshotIfPossible()
        do {
            _ = try await DynamicAPI.likeDynamic(dynamicId: dynamicId, up: liked ? 1 : 2)
        } catch {
            PlayerLog.log("[MomentDetailVM] like failed: \(error)")
            liked = wasLiked
            likeCount = wasCount
            storeCurrentSnapshotIfPossible()
            if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
                AppNoticeCenter.shared.showError(String(localized: "Like failed"))
            }
        }
    }

}

// MARK: - Write actions

extension MomentDetailViewModel {
    func toggleFollowAuthor() async {
        guard canFollowAuthor, let mid = authorMid, !isTogglingFollow else { return }
        let wasFollowing = isFollowingAuthor ?? false
        let nextFollowing = !wasFollowing
        isTogglingFollow = true
        hasLocalFollowMutation = true
        isFollowingAuthor = nextFollowing
        storeCurrentSnapshotIfPossible()
        defer { isTogglingFollow = false }
        do {
            if nextFollowing {
                try await UserAPI.follow(mid: mid)
            } else {
                try await UserAPI.unfollow(mid: mid)
            }
        } catch {
            isFollowingAuthor = wasFollowing
            storeCurrentSnapshotIfPossible()
            if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
                AppNoticeCenter.shared.showError(String(localized: "Action failed"))
            }
        }
    }

    var isOwnMoment: Bool {
        guard AuthManager.shared.isLoggedIn,
              let authorMid,
              let currentMID = AuthManager.shared.dedeUserID.flatMap(Int.init) else {
            return false
        }
        return authorMid == currentMID
    }

    func deleteMoment() async -> Bool {
        guard isOwnMoment, let dynamicId = item?.idStr else { return false }
        do {
            try await DynamicAPI.deleteDynamic(dynamicId: dynamicId)
            MomentDetailSeedCache.remove(dynamicId: dynamicId)
            MomentDeletionSyncCenter.shared.publishDeleted(dynamicId: dynamicId)
            AppNoticeCenter.shared.show(String(localized: "Moment deleted"), style: .success)
            return true
        } catch {
            PlayerLog.log("[MomentDetailVM] delete failed: \(error)")
            if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
                AppNoticeCenter.shared.showError(error.localizedDescription)
            }
            return false
        }
    }

    func repost(content: String) async -> Bool {
        guard let dynamicId = item?.idStr else { return false }
        do {
            _ = try await DynamicAPI.repostDynamic(dynamicId: dynamicId, content: content)
            localForwardDelta += 1
            storeCurrentSnapshotIfPossible()
            return true
        } catch {
            PlayerLog.log("[MomentDetailVM] repost failed: \(error)")
            return false
        }
    }

    func postComment(
        message: String,
        root: Int?,
        parent: Int?,
        pictures: [ComposedPicture],
        expectedSource: CommentSourceReceipt
    ) async -> Bool {
        guard !Task.isCancelled,
              readyCommentSource == expectedSource,
              let source = adoptedCommentSource, let oid = source.oid,
              let generation = readyCommentGeneration,
              isCurrentCommentSource(source, generation: generation) else { return false }
        commentSendError = nil
        do {
            let result = try await CommentAPI.postComment(
                oid: oid,
                message: message,
                type: source.type,
                root: root,
                parent: parent,
                pictures: pictures
            )
            guard isCurrentCommentSource(source, generation: generation), !Task.isCancelled else { return false }
            let token = commentAdmission.supersedeAndAdmit(kind: .refresh, cursor: "page:1")
            commentLoadingToken = token
            commentFeedback.started()
            isLoadingComments = true
            _ = await loadComments(source, generation: generation, page: 1, token: token, replacing: true)
            guard isCurrentCommentSource(source, generation: generation), !Task.isCancelled else { return false }
            if !commentsClosed,
               let created = result.acceptedTopLevelReply(matching: result.rpid, root: root, parent: parent),
               comments.insertAcceptedTopLevelCommentIfNeeded(created) {
                commentTotal += 1
            }
            return true
        } catch {
            guard isCurrentCommentSource(source, generation: generation),
                  !Task.isCancelled, !error.isCancellation else { return false }
            PlayerLog.log("[MomentDetailVM] post failed: \(error)")
            commentSendError = String(
                format: String(localized: "Failed to post: %@"),
                error.localizedDescription
            )
            return false
        }
    }
}

private struct DynamicReactionPageScan {
    var entries: [MomentDetailViewModel.ReactionEntry] = []
    var cursor: String
    var hasMore = false
    var pagesScanned = 0
    var hasUnclassifiedActions = false
    var reportedTotal: Int?
    var visitedCursors: Set<String>

    mutating func append(
        _ items: [DynamicReactionResult.ReactionItem], sourceID: String,
        cursor: String, likeAction: String
    ) {
        for (index, item) in items.enumerated() {
            guard item.action == likeAction else {
                hasUnclassifiedActions = true
                continue
            }
            entries.append(MomentDetailViewModel.ReactionEntry(
                sourceID: sourceID, cursor: cursor, itemIndex: index, item: item
            ))
        }
    }
}

private extension MomentDetailViewModel {
    func interactionRequestContext() -> (sourceID: String, generation: UInt64)? {
        guard let sourceID = interactionDynamicID,
              let generation = readyCommentGeneration,
              isCurrentInteractionSource(sourceID, generation: generation) else { return nil }
        return (sourceID, generation)
    }

    func isCurrentInteractionSource(_ sourceID: String, generation: UInt64) -> Bool {
        generation == detailGeneration && readyCommentGeneration == generation
            && interactionDynamicID == sourceID && adoptedCommentSource?.dynamicID == sourceID
    }

    func isCurrentForwardRequest(
        _ token: FeedLoadToken, sourceID: String, generation: UInt64
    ) -> Bool {
        forwardLoadingToken == token && forwardAdmission.isCurrent(token)
            && isCurrentInteractionSource(sourceID, generation: generation)
    }

    func isCurrentReactionRequest(
        _ token: FeedLoadToken, sourceID: String, generation: UInt64
    ) -> Bool {
        reactionLoadingToken == token && reactionAdmission.isCurrent(token)
            && isCurrentInteractionSource(sourceID, generation: generation)
    }

    func retireInteractionRequests() {
        forwardAdmission.supersede()
        forwardLoadingToken = nil
        isLoadingForwards = false
        reactionAdmission.supersede()
        reactionLoadingToken = nil
        isLoadingReactions = false
    }

    func resetInteractionLists(for sourceID: String) {
        retireInteractionRequests()
        interactionDynamicID = sourceID
        forwards = []
        forwardsLoaded = false
        forwardFailure = nil
        forwardReportedTotal = nil
        forwardOffset = ""
        forwardsHaveMore = true
        forwardContinuationCursors = []
        reactions = []
        reactionsLoaded = false
        reactionFailure = nil
        reactionReportedTotal = nil
        reactionOffset = ""
        reactionsHaveMore = true
        reactionsNeedContinuation = false
        reactionsHaveUnclassifiedActions = false
        reactionCursorSourceID = nil
        reactionVisitedCursors = []
    }

    func performForwardRequest(
        sourceID: String,
        generation: UInt64,
        offset: String,
        token: FeedLoadToken,
        replacing: Bool
    ) async {
        forwardLoadingToken = token
        isLoadingForwards = true
        forwardFailure = nil
        var succeeded = false
        defer {
            forwardAdmission.finish(token, succeeded: succeeded)
            if isCurrentForwardRequest(token, sourceID: sourceID, generation: generation) {
                forwardLoadingToken = nil
                isLoadingForwards = false
            }
        }
        guard !Task.isCancelled,
              isCurrentForwardRequest(token, sourceID: sourceID, generation: generation) else { return }

        let fetch = Task { try await DynamicAPI.getForwardList(dynamicId: sourceID, offset: offset) }
        do {
            let result = try await fetch.value
            guard isCurrentForwardRequest(token, sourceID: sourceID, generation: generation),
                  !Task.isCancelled else { return }
            let nextOffset = result.offset ?? offset
            var nextContinuationCursors = replacing ? Set<String>() : forwardContinuationCursors
            if result.hasMore {
                guard !nextOffset.isEmpty,
                      nextOffset != offset,
                      nextContinuationCursors.insert(nextOffset).inserted else {
                    forwardFailure = interactionFailure(for: token.kind, loaded: forwardsLoaded)
                    PlayerLog.log("[MomentDetailVM] forward cursor did not advance")
                    return
                }
            }
            if replacing {
                forwards = FeedCollectionPolicy.replaceDeduplicated(result.items, id: \.id)
            } else {
                FeedCollectionPolicy.appendDeduplicated(to: &forwards, incoming: result.items, id: \.id)
            }
            forwardOffset = nextOffset
            forwardContinuationCursors = nextContinuationCursors
            forwardReportedTotal = replacing ? result.total : (result.total ?? forwardReportedTotal)
            forwardsHaveMore = result.hasMore
            forwardsLoaded = true
            forwardFailure = nil
            succeeded = true
            PlayerLog.log(
                "[MomentDetailVM] forwards +\(result.items.count) (total \(forwards.count), "
                    + "more=\(forwardsHaveMore))"
            )
        } catch {
            guard isCurrentForwardRequest(token, sourceID: sourceID, generation: generation) else { return }
            guard !Task.isCancelled,
                  !BiliAPIRetryPolicy.isCancellation(error),
                  (error as? BiliError)?.isCancellation != true else { return }
            forwardFailure = interactionFailure(for: token.kind, loaded: forwardsLoaded)
            PlayerLog.log("[MomentDetailVM] forward list failed: \(error)")
        }
    }

    func performReactionScan(
        sourceID: String,
        generation: UInt64,
        offset: String,
        token: FeedLoadToken,
        replacing: Bool
    ) async {
        reactionLoadingToken = token
        isLoadingReactions = true
        reactionFailure = nil
        var succeeded = false
        defer {
            reactionAdmission.finish(token, succeeded: succeeded)
            if isCurrentReactionRequest(token, sourceID: sourceID, generation: generation) {
                reactionLoadingToken = nil
                isLoadingReactions = false
            }
        }
        guard isCurrentReactionRequest(token, sourceID: sourceID, generation: generation) else { return }

        let knownCursors: Set<String>
        if !replacing, reactionCursorSourceID == sourceID {
            knownCursors = reactionVisitedCursors
        } else {
            knownCursors = []
        }
        let scan = await collectReactionPages(
            sourceID: sourceID, generation: generation, offset: offset,
            token: token, knownCursors: knownCursors
        )
        guard let scan, !Task.isCancelled,
              isCurrentReactionRequest(token, sourceID: sourceID, generation: generation) else { return }
        publishReactionScan(scan, sourceID: sourceID, replacing: replacing)
        succeeded = true
        PlayerLog.log(
            "[MomentDetailVM] reactions +\(scan.entries.count) (total \(reactions.count), "
                + "scanned \(scan.pagesScanned), more=\(scan.hasMore))"
        )
    }

    func collectReactionPages(
        sourceID: String,
        generation: UInt64,
        offset: String,
        token: FeedLoadToken,
        knownCursors: Set<String>
    ) async -> DynamicReactionPageScan? {
        var scan = DynamicReactionPageScan(
            cursor: offset, visitedCursors: knownCursors
        )
        scan.visitedCursors.insert(offset)
        while scan.pagesScanned < Self.reactionScanPageLimit {
            guard isCurrentReactionRequest(token, sourceID: sourceID, generation: generation),
                  !Task.isCancelled else { return nil }
            let requestedCursor = scan.cursor
            do {
                let result = try await DynamicAPI.getReactionList(
                    dynamicId: sourceID, offset: requestedCursor
                )
                guard isCurrentReactionRequest(token, sourceID: sourceID, generation: generation),
                      !Task.isCancelled else { return nil }
                scan.pagesScanned += 1
                scan.append(
                    result.items, sourceID: sourceID,
                    cursor: requestedCursor, likeAction: Self.likeAction
                )
                if let total = result.total { scan.reportedTotal = total }
                scan.hasMore = result.hasMore
                let nextCursor = result.offset ?? requestedCursor
                if scan.hasMore && (nextCursor.isEmpty || !scan.visitedCursors.insert(nextCursor).inserted) {
                    reactionFailure = interactionFailure(for: token.kind, loaded: reactionsLoaded)
                    PlayerLog.log("[MomentDetailVM] reaction cursor repeated")
                    return nil
                }
                scan.cursor = nextCursor
                if !scan.hasMore { break }
            } catch {
                guard isCurrentReactionRequest(token, sourceID: sourceID, generation: generation) else { return nil }
                guard !Task.isCancelled,
                      !BiliAPIRetryPolicy.isCancellation(error),
                      !error.isCancellation else { return nil }
                reactionFailure = interactionFailure(for: token.kind, loaded: reactionsLoaded)
                PlayerLog.log("[MomentDetailVM] reaction list failed: \(error)")
                return nil
            }
        }
        return scan
    }

    func publishReactionScan(
        _ scan: DynamicReactionPageScan,
        sourceID: String,
        replacing: Bool
    ) {
        if replacing {
            reactions = scan.entries
            reactionsHaveUnclassifiedActions = scan.hasUnclassifiedActions
            reactionReportedTotal = scan.reportedTotal
        } else {
            FeedCollectionPolicy.appendDeduplicated(
                to: &reactions, incoming: scan.entries, id: \.id
            )
            reactionsHaveUnclassifiedActions = reactionsHaveUnclassifiedActions || scan.hasUnclassifiedActions
            if let total = scan.reportedTotal { reactionReportedTotal = total }
        }
        reactionOffset = scan.cursor
        reactionCursorSourceID = sourceID
        reactionVisitedCursors = scan.visitedCursors
        reactionsHaveMore = scan.hasMore
        reactionsNeedContinuation = scan.hasMore && scan.pagesScanned == Self.reactionScanPageLimit
        reactionsLoaded = true
        reactionFailure = nil
    }

    func interactionFailure(
        for kind: FeedLoadKind, loaded: Bool
    ) -> InteractionLoadFailure {
        switch kind {
        case .initial: .initial
        case .refresh: loaded ? .refresh : .initial
        case .pagination: loaded ? .pagination : .initial
        }
    }

    func hydrateFromCacheIfAvailable(dynamicId: String) {
        hasLocalLikeMutation = false
        hasLocalFollowMutation = false
        hydratedSnapshotFreshAt = nil
        error = nil
        if let snapshot = MomentDetailSeedCache.snapshot(for: dynamicId) {
            item = snapshot.item
            liked = snapshot.liked
            likeCount = snapshot.likeCount
            localForwardDelta = snapshot.localForwardDelta
            isFollowingAuthor = snapshot.isFollowingAuthor
            commentSort = snapshot.commentSort
            commentListSort = snapshot.commentSort
            comments = snapshot.comments
            commentTotal = snapshot.commentTotal
            commentsClosed = snapshot.commentsClosed
            page = snapshot.comments.isEmpty ? 1 : 2
            hasMore = !snapshot.comments.isEmpty
            commentListLineage = snapshot.comments.isEmpty ? nil : UUID()
            commentRequestedID = dynamicId
            adoptCommentSource(
                snapshot.item,
                requestedID: dynamicId,
                generation: detailGeneration,
                preservingExistingComments: true
            )
            if !snapshot.comments.isEmpty || snapshot.commentsClosed || oid == nil {
                commentFeedback.succeeded()
                isAwaitingInitialComments = false
            } else {
                isAwaitingInitialComments = true
            }
            hydratedSnapshotFreshAt = snapshot.fetchedAt
            return
        }
        if let seed = MomentDetailSeedCache.seedEntry(for: dynamicId) {
            item = seed.item
            localForwardDelta = 0
            liked = seed.liked ?? seed.item.modules?.moduleStat?.like?.status ?? false
            likeCount = seed.likeCount ?? seed.item.modules?.moduleStat?.like?.count ?? 0
            isFollowingAuthor = seed.item.modules?.moduleAuthor?.following
            commentTotal = seed.item.modules?.moduleStat?.comment?.count ?? 0
            commentRequestedID = dynamicId
            adoptCommentSource(
                seed.item,
                requestedID: dynamicId,
                generation: detailGeneration,
                preservingExistingComments: false
            )
            isAwaitingInitialComments = (oid != nil)
        }
    }

    func fetchDetailOutcome(dynamicId: String) async -> Result<DynamicDetailResult, BiliError> {
        do {
            let result = try await DynamicAPI.getDetail(dynamicId: dynamicId)
            return .success(result)
        } catch {
            return .failure(error)
        }
    }

    func applyFetchedDetailItem(
        _ fetchedItem: DynamicFeedResult.DynamicItem,
        preservingLocalMutations: Bool,
        followCheckAlreadyStarted: Bool,
        generation: UInt64
    ) {
        item = fetchedItem
        error = nil
        if !preservingLocalMutations {
            localForwardDelta = 0
            hasLocalLikeMutation = false
            hasLocalFollowMutation = false
        }
        if !preservingLocalMutations || !hasLocalLikeMutation {
            liked = fetchedItem.modules?.moduleStat?.like?.status ?? false
            likeCount = fetchedItem.modules?.moduleStat?.like?.count ?? 0
        }
        if !preservingLocalMutations || !hasLocalFollowMutation {
            if let authorFollowing = fetchedItem.modules?.moduleAuthor?.following {
                isFollowingAuthor = authorFollowing
            } else if !preservingLocalMutations {
                isFollowingAuthor = nil
            }
        }
        if let author = fetchedItem.modules?.moduleAuthor, let mid = author.mid, mid > 0 {
            UserSpaceSeedCache.seedProfile(mid: mid, name: author.name, face: author.face)
        }
        if !followCheckAlreadyStarted {
            _ = startFollowStatusCheckIfNeeded(for: fetchedItem, generation: generation)
        }
    }

    @discardableResult
    func startFollowStatusCheckIfNeeded(
        for targetItem: DynamicFeedResult.DynamicItem,
        generation: UInt64
    ) -> Bool {
        guard isFollowingAuthor == nil, AuthManager.shared.isLoggedIn,
              let mid = targetItem.modules?.moduleAuthor?.mid, mid > 0,
              mid != AuthManager.shared.dedeUserID.flatMap(Int.init) else { return false }
        Task { [weak self] in
            guard let self, let rel = try? await UserAPI.getRelation(mid: mid),
                  self.detailGeneration == generation, !self.hasLocalFollowMutation else { return }
            self.isFollowingAuthor = rel.isFollowing
            self.storeCurrentSnapshotIfPossible()
        }
        return true
    }

    func makeCommentSource(
        _ item: DynamicFeedResult.DynamicItem,
        requestedID: String
    ) -> CommentSource {
        CommentSource(
            dynamicID: item.idStr ?? requestedID,
            oid: item.basic?.commentIdStr.flatMap(Int.init),
            type: item.basic?.commentType ?? 17
        )
    }

    func storeCurrentSnapshotIfPossible() {
        guard let dynamicId = item?.idStr ?? commentRequestedID, !dynamicId.isEmpty else { return }
        storeCurrentSnapshot(for: dynamicId)
    }

    func storeCurrentSnapshot(for dynamicId: String) {
        guard let item, (item.idStr ?? dynamicId) == dynamicId else { return }
        MomentDetailSeedCache.store(MomentDetailSeedCache.Snapshot(
            dynamicId: dynamicId,
            item: item,
            liked: liked,
            likeCount: likeCount,
            localForwardDelta: localForwardDelta,
            isFollowingAuthor: isFollowingAuthor,
            comments: comments,
            commentTotal: commentTotal,
            commentsClosed: commentsClosed,
            commentSort: commentSort,
            fetchedAt: .now
        ))
    }

    func adoptCommentSource(
        _ item: DynamicFeedResult.DynamicItem,
        requestedID: String,
        generation: UInt64,
        preservingExistingComments: Bool = false
    ) {
        let source = makeCommentSource(item, requestedID: requestedID)
        if interactionDynamicID != source.dynamicID {
            resetInteractionLists(for: source.dynamicID)
        }
        if !preservingExistingComments, source != adoptedCommentSource {
            comments = []
            commentTotal = item.modules?.moduleStat?.comment?.count ?? 0
            page = 1
            hasMore = true
            commentsClosed = false
            commentFeedback = CommentLoadFeedback()
            commentListLineage = nil
            commentListSort = commentSort
            commentSendError = nil
        }
        oid = source.oid
        adoptedCommentSource = source
        readyCommentGeneration = generation
    }

    struct CommentPageRequest {
        let source: CommentSource
        let generation: UInt64
        let page: Int
        let token: FeedLoadToken
        let replacing: Bool
        let sort: CommentSort
    }

    func isCurrentCommentSource(_ source: CommentSource, generation: UInt64) -> Bool {
        generation == detailGeneration && readyCommentGeneration == generation && adoptedCommentSource == source
    }

    func isCurrentCommentRequest(_ token: FeedLoadToken, source: CommentSource, generation: UInt64) -> Bool {
        commentLoadingToken == token && commentAdmission.isCurrent(token)
            && isCurrentCommentSource(source, generation: generation)
    }

    func loadComments(
        _ source: CommentSource,
        generation: UInt64,
        page requestedPage: Int,
        token: FeedLoadToken,
        replacing: Bool,
        sort: CommentSort? = nil
    ) async -> FeedLoadOutcome {
        var succeeded = false
        defer {
            commentAdmission.finish(token, succeeded: succeeded)
            if isCurrentCommentRequest(token, source: source, generation: generation) {
                if !succeeded, requestedPage == 1 { commentSort = commentListSort }
                commentLoadingToken = nil
                isLoadingComments = false
            }
        }
        guard isCurrentCommentRequest(token, source: source, generation: generation),
              let oid = source.oid else { return .superseded }
        guard !Task.isCancelled else { return .cancelled }
        let requestSort = sort ?? commentSort
        do {
            let result = try await CommentAPI.getComments(
                oid: oid, type: source.type, sort: requestSort.apiValue, pn: requestedPage
            )
            let outcome = await consumeCommentPage(result, for: CommentPageRequest(
                source: source, generation: generation, page: requestedPage,
                token: token, replacing: replacing, sort: requestSort
            ))
            succeeded = outcome == .success
            return outcome
        } catch {
            guard isCurrentCommentRequest(token, source: source, generation: generation) else { return .superseded }
            guard !Task.isCancelled, !error.isCancellation else { return .cancelled }
            commentFeedback.failed(page: requestedPage)
            if case .apiError(let code, _) = error, code == 12002 || code == 12061 {
                commentsClosed = true
                PlayerLog.log("[MomentDetailVM] comment area closed by UP (\(code))")
            } else {
                PlayerLog.log("[MomentDetailVM] comments failed: \(error)")
            }
            return .failed
        }
    }

    func consumeCommentPage(_ result: CommentResult, for request: CommentPageRequest) async -> FeedLoadOutcome {
        guard isCurrentCommentRequest(request.token, source: request.source, generation: request.generation)
        else { return .superseded }
        guard !Task.isCancelled else { return .cancelled }
        let incoming = request.page == 1 ? result.repliesWithPinned : (result.replies ?? [])
        let rows: [CommentResult.CommentItem]
        if request.replacing {
            rows = incoming
        } else {
            let prepared = try? await FeedCollectionPolicy.appendingAgainstRetainedIDs(
                existing: comments, incoming: incoming, id: { $0.rpid }
            )
            guard isCurrentCommentRequest(request.token, source: request.source, generation: request.generation)
            else { return .superseded }
            guard !Task.isCancelled, let prepared else { return .cancelled }
            rows = prepared.rows
        }
        publishComments(result, rows: rows, page: request.page, sort: request.sort)
        isAwaitingInitialComments = false
        commentFeedback.succeeded()
        storeCurrentSnapshotIfPossible()
        return .success
    }

    func publishComments(
        _ result: CommentResult, rows: [CommentResult.CommentItem], page requestedPage: Int, sort: CommentSort
    ) {
        comments = rows
        if requestedPage == 1 {
            commentListLineage = UUID()
            commentListSort = sort
        }
        let resolvedTotal = result.page?.count ?? commentTotal
        commentTotal = resolvedTotal
        let receivedCount = result.replies?.count ?? 0
        hasMore = receivedCount > 0 && (resolvedTotal == 0 || rows.count < resolvedTotal)
        page = requestedPage + 1
        commentsClosed = false
    }
}

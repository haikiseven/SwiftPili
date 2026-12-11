import Observation
import SwiftUI
import UIKit

struct MomentDetailView: View {
    let dynamicId: String
    @State private var viewModel: MomentDetailViewModel
    @State private var previewImages: ImagePreviewItem?
    @State private var showRepost = false
    @State private var showDeleteConfirm = false
    @State private var isDeletingMoment = false
    @State private var composerState = MomentCommentComposerState()
    @State private var section: InteractionSection = .comments
    @State private var titleBarState = MomentTitleBarState()

    init(dynamicId: String) {
        self.dynamicId = dynamicId
        _viewModel = State(initialValue: MomentDetailViewModel(initialDynamicId: dynamicId))
    }

    enum InteractionSection: CaseIterable, Hashable {
        case comments, forwards, likes
    }

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppMotion private var motion

    @State private var containerSize = WindowMetricsFallback.currentSize

    private var usesSplit: Bool {
        DetailSplitPolicy.usesSplit(
            isRegularWidth: horizontalSizeClass == .regular,
            containerSize: containerSize
        )
    }

    private var resolvedFollowState: UIKitDynamicAuthorRowView.FollowState? {
        guard viewModel.canFollowAuthor, let isFollowing = viewModel.isFollowingAuthor else { return nil }
        return .init(
            isFollowing: isFollowing,
            isBusy: viewModel.isTogglingFollow
        )
    }

    var body: some View {
        let model = viewModel
        let requestedID = dynamicId
        let source = viewModel.readyCommentSource
        let showsBottomBar = viewModel.item != nil
        let comments = section == .comments ? visibleComments : []
        Group {
            if usesSplit {
                splitContent(source: source, showsBottomBar: showsBottomBar, visibleComments: comments)
            } else {
                MomentDetailCollectionView(
                    input: makeSnapshotInput(visibleComments: comments, showsBottomBar: showsBottomBar),
                    item: viewModel.item,
                    comments: comments,
                    forwards: viewModel.forwards,
                    reactions: viewModel.reactions,
                    liked: viewModel.liked,
                    likeCount: viewModel.likeCount,
                    followState: resolvedFollowState,
                    actions: makeCollectionActions(source: source)
                )
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .overlay(alignment: .bottom) {
                    if showsBottomBar {
                        MomentBottomDockHost(
                            viewModel: model,
                            dynamicId: requestedID,
                            state: composerState,
                            onRepost: handleRepostTap,
                            onLike: handleLikeTap,
                            onRequireLogin: { coordinator.presentLogin() }
                        )
                    }
                }
            }
        }
        .detailContainerSize { size in
            if containerSize != size { containerSize = size }
        }
        .contentLinks(presentsFeedback: false, isCurrent: {
            viewModel === model && dynamicId == requestedID
        })
        .background(Color(.systemBackground).ignoresSafeArea())
        .appNoticeOverlay(bottomPadding: showsBottomBar ? 74 : 24)
        .navigationTitle("Moment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                principalToolbarTitle
            }
            ToolbarItem(placement: .topBarTrailing) {
                trailingMoreMenu
            }
        }
        .task(id: dynamicId) {
            titleBarState.setShowsAuthor(false, animated: false)
            await viewModel.load(dynamicId: dynamicId)
            PlayerLog.log(
                "[MomentDetail] load finished: item=\(viewModel.item != nil) comments=\(viewModel.comments.count) "
                    + "additional=\(viewModel.item?.modules?.moduleDynamic?.additional?.type ?? "none")"
            )
        }
        .onChange(of: dynamicId) { _, _ in
            titleBarState.setShowsAuthor(false, animated: false)
            composerState.collapse()
        }
        .sheet(isPresented: $showRepost) {
            if let item = viewModel.item {
                RepostSheet(item: item) { text in
                    await viewModel.repost(content: text)
                }
            }
        }
        .confirmationDialog(
            "Delete this moment?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Moment", role: .destructive) {
                guard !isDeletingMoment else { return }
                isDeletingMoment = true
                Task {
                    let deleted = await viewModel.deleteMoment()
                    isDeletingMoment = false
                    if deleted {
                        dismiss()
                    }
                }
            }
        } message: {
            Text("This action cannot be undone.")
        }
        .imagePreview(item: $previewImages)
    }

    private var principalToolbarTitle: some View {
        let author = viewModel.item?.modules?.moduleAuthor
        return MomentPrincipalTitleView(
            state: titleBarState,
            authorMid: author?.mid,
            authorName: author?.name,
            authorFace: author?.face
        ) { mid in
            UserSpaceSeedCache.seedProfile(mid: mid, name: author?.name, face: author?.face)
            coordinator.navigate(to: .userSpace(mid))
        }
    }

    private var trailingMoreMenu: some View {
        Menu {
            if let shareURL = MomentDetailViewModel.shareURL(for: dynamicId) {
                ShareLink(item: shareURL) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = shareURL.absoluteString
                    AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
                } label: {
                    Label("Copy Dynamic Link", systemImage: "link")
                }
            }
            if let bodyText = viewModel.copyableBodyText {
                Button {
                    UIPasteboard.general.string = bodyText
                    AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
                } label: {
                    Label("Copy Text", systemImage: "doc.on.doc")
                }
            }
            if let mid = viewModel.authorMid, mid > 0 {
                Divider()
                Button {
                    UserSpaceSeedCache.seedProfile(mid: mid, name: viewModel.authorName, face: viewModel.authorFace)
                    coordinator.navigate(to: .userSpace(mid))
                } label: {
                    Label("UP Space", systemImage: "person.crop.circle")
                }
            }
            if viewModel.isOwnMoment {
                Divider()
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Delete Moment", systemImage: "trash")
                }
                .disabled(isDeletingMoment)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text("More Actions"))
    }

    private func handleRepostTap() {
        guard AuthManager.shared.isLoggedIn else {
            coordinator.presentLogin()
            return
        }
        showRepost = true
    }

    private func handleLikeTap() {
        guard AuthManager.shared.isLoggedIn else {
            coordinator.presentLogin()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await viewModel.toggleLike() }
    }

    private func handleFollowTap() {
        guard AuthManager.shared.isLoggedIn else {
            coordinator.presentLogin()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await viewModel.toggleFollowAuthor() }
    }

    private var interactionsHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            sectionSelector
            Spacer(minLength: 8)
            if section == .comments, let source = viewModel.readyCommentSource {
                CommentSortBar(selection: viewModel.commentSort) { sort in
                    guard viewModel.readyCommentSource == source else { return }
                    Task {
                        guard viewModel.readyCommentSource == source else { return }
                        await viewModel.setCommentSort(sort)
                    }
                }
            }
        }
        .frame(maxWidth: ReadableWidth.feed)
        .frame(maxWidth: .infinity)
        .padding(.top, 9)
        .padding(.bottom, 6)
    }

    private var visibleComments: [CommentResult.CommentItem] {
        CommentAIFilterEngine.shared.visibleComments(
            from: viewModel.comments,
            upMid: viewModel.authorMid
        )
    }

    private var isInitialCommentsLoading: Bool {
        section == .comments
            && !viewModel.commentsClosed && viewModel.oid != nil
            && viewModel.comments.isEmpty
            && (viewModel.isLoadingComments
                || viewModel.isAwaitingInitialComments
                || (!viewModel.commentFeedback.hasLoaded && viewModel.commentFeedback.failure == nil && viewModel.isLoading))
    }

    private func makeSnapshotInput(
        visibleComments: [CommentResult.CommentItem],
        showsBottomBar: Bool
    ) -> MomentDetailSnapshotInput {
        let cardFP = viewModel.item.map { item in
            let stat = item.modules?.moduleStat
            return MomentDetailSnapshotInput.CardFingerprint(
                id: item.id,
                liked: viewModel.liked,
                likeCount: viewModel.likeCount,
                commentCount: stat?.comment?.count,
                forwardCount: viewModel.forwardCount,
                isFollowingAuthor: viewModel.isFollowingAuthor,
                isTogglingFollow: viewModel.isTogglingFollow
            )
        }
        let headerFP = MomentDetailSnapshotInput.HeaderFingerprint(
            section: section,
            commentSort: viewModel.commentSort,
            hasCommentSource: viewModel.readyCommentSource != nil,
            commentTotal: viewModel.commentTotal,
            forwardCount: viewModel.forwardCount,
            likeCount: viewModel.likeCount,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        return MomentDetailSnapshotInput(
            dynamicID: dynamicId,
            section: section,
            stateFingerprint: viewModel.item == nil
                ? .init(isLoading: viewModel.isLoading, error: viewModel.error)
                : .init(isLoading: false, error: nil),
            cardFingerprint: cardFP,
            headerFingerprint: headerFP,
            commentFingerprints: section == .comments
                ? visibleComments.map { UIKitCommentItemFingerprint($0) }
                : [],
            forwardIDs: section == .forwards ? viewModel.forwards.map(\.id) : [],
            reactionIDs: section == .likes ? viewModel.reactions.map(\.id) : [],
            footerFingerprint: currentFooterFingerprint,
            showsReactionBanner: section == .likes && AuthManager.shared.isLoggedIn
                && viewModel.reactionsHaveUnclassifiedActions,
            skeletonCount: isInitialCommentsLoading ? 6 : 0,
            composerClearance: showsBottomBar ? 72 : 0
        )
    }

    private var currentFooterFingerprint: MomentDetailSnapshotInput.FooterFingerprint? {
        switch section {
        case .comments:
            let hasFooter = viewModel.commentsClosed
                || viewModel.oid == nil
                || (viewModel.isLoadingComments && !viewModel.comments.isEmpty)
                || viewModel.commentFeedback.failure != nil
                || (!viewModel.isLoadingComments && !isInitialCommentsLoading && viewModel.comments.isEmpty)
            guard hasFooter else { return nil }
            return .comments(.init(
                closed: viewModel.commentsClosed,
                hasOID: viewModel.oid != nil,
                loading: viewModel.isLoadingComments,
                empty: viewModel.comments.isEmpty,
                loaded: viewModel.commentFeedback.hasLoaded,
                failure: viewModel.commentFeedback.failure
            ))
        case .forwards:
            let hasFooter = viewModel.isLoadingForwards
                || viewModel.forwardFailure != nil
                || (viewModel.forwardsLoaded && viewModel.forwardsHaveMore)
                || viewModel.forwards.isEmpty
            guard hasFooter else { return nil }
            return .forwards(.init(
                loading: viewModel.isLoadingForwards,
                loaded: viewModel.forwardsLoaded,
                haveMore: viewModel.forwardsHaveMore,
                empty: viewModel.forwards.isEmpty,
                failure: viewModel.forwardFailure,
                count: viewModel.forwardCount,
                reported: viewModel.forwardReportedTotal
            ))
        case .likes:
            let loggedIn = AuthManager.shared.isLoggedIn
            let hasFooter = !loggedIn
                || viewModel.isLoadingReactions
                || viewModel.reactionFailure != nil
                || viewModel.reactionsNeedContinuation
                || viewModel.reactions.isEmpty
            guard hasFooter else { return nil }
            return .likes(.init(
                loggedIn: loggedIn,
                loading: viewModel.isLoadingReactions,
                loaded: viewModel.reactionsLoaded,
                haveMore: viewModel.reactionsHaveMore,
                needCont: viewModel.reactionsNeedContinuation,
                unclassified: viewModel.reactionsHaveUnclassifiedActions,
                empty: viewModel.reactions.isEmpty,
                failure: viewModel.reactionFailure,
                count: viewModel.likeCount,
                reported: viewModel.reactionReportedTotal
            ))
        }
    }

    private func makeCollectionActions(
        source: MomentDetailViewModel.CommentSourceReceipt?
    ) -> MomentDetailCollectionActions {
        let model = viewModel
        let requestedID = dynamicId
        let lineage = viewModel.commentListLineage
        let thread = (viewModel.oid ?? 0, viewModel.commentType)
        return MomentDetailCollectionActions(
            onRefresh: { await refreshSelectedSection(); return false },
            onLoadMoreComments: {
                guard source != nil, viewModel.readyCommentSource == source,
                      lineage == viewModel.commentListLineage else { return }
                Task {
                    guard viewModel.readyCommentSource == source,
                          lineage == viewModel.commentListLineage else { return }
                    await viewModel.loadMoreComments()
                }
            },
            onLoadMoreForwards: { Task { await viewModel.loadMoreForwards() } },
            onLoadMoreReactions: {
                guard !viewModel.reactionsNeedContinuation else { return }
                Task { await viewModel.loadMoreReactions() }
            },
            onOpenPost: { id in
                if let orig = viewModel.item?.orig?.item, orig.idStr == id {
                    MomentDetailSeedCache.seed(orig)
                }
                coordinator.navigate(to: .momentDetail(id))
            },
            onOpenProfile: { mid in
                if let author = viewModel.item?.modules?.moduleAuthor, author.mid == mid {
                    UserSpaceSeedCache.seedProfile(mid: mid, name: author.name, face: author.face)
                } else if let origAuthor = viewModel.item?.orig?.item.modules?.moduleAuthor, origAuthor.mid == mid {
                    UserSpaceSeedCache.seedProfile(mid: mid, name: origAuthor.name, face: origAuthor.face)
                }
                coordinator.navigate(to: .userSpace(mid))
            },
            onOpenVideo: { target in coordinator.navigateToVideo(target) },
            onOpenArticle: { cvid in coordinator.navigate(to: .articleReader(cvid)) },
            onOpenLiveRoom: { roomID in coordinator.navigate(to: .liveRoom(roomID)) },
            onImageTap: { previewItem in previewImages = previewItem },
            onToggleFollow: handleFollowTap,
            onScrolledPastAuthorChanged: { scrolledPast in
                titleBarState.setShowsAuthor(scrolledPast, animated: true)
            },
            onSelectSection: { target in
                selectSection(target)
            },
            onSelectCommentSort: { sort in
                guard let source, viewModel.readyCommentSource == source else { return }
                Task {
                    guard viewModel.readyCommentSource == source else { return }
                    await viewModel.setCommentSort(sort)
                }
            },
            makeStateView: { AnyView(momentStateView) },
            makeHeaderView: { AnyView(interactionsHeader) },
            makeCommentRow: { comment in
                commentRow(comment, model: model, requestedID: requestedID, source: source, thread: thread)
            },
            makeForwardRow: { forward in
                AnyView(MomentForwardRow(
                    forward: forward,
                    openPost: { id in coordinator.navigate(to: .momentDetail(id)) },
                    openProfile: { mid in
                        UserSpaceSeedCache.seedProfile(mid: mid, name: forward.user.name, face: forward.user.face)
                        coordinator.navigate(to: .userSpace(mid))
                    }
                ))
            },
            makeReactionRow: { entry in
                AnyView(MomentReactionRow(
                    reaction: entry.item,
                    openProfile: { mid in
                        UserSpaceSeedCache.seedProfile(mid: mid, name: entry.item.name, face: entry.item.face)
                        coordinator.navigate(to: .userSpace(mid))
                    }
                ))
            },
            makeReactionBanner: { AnyView(reactionUnclassifiedBanner) },
            makeFooterView: { AnyView(sectionFooterView()) },
            makeCommentFooter: { makeNativeCommentFooter(source: source, lineage: lineage) }
        )
    }

    @ViewBuilder
    private var momentStateView: some View {
        if viewModel.isLoading {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.top, 60)
        } else if let error = viewModel.error {
            ContentUnavailableView {
                Label("Couldn't Load Moment", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") {
                    Task { await viewModel.load(dynamicId: dynamicId) }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 24)
        }
    }

    @ViewBuilder
    private func sectionFooterView() -> some View {
        switch section {
        case .comments: EmptyView()
        case .forwards: forwardsFooter
        case .likes: likesFooter
        }
    }

    private func makeNativeCommentFooter(
        source: MomentDetailViewModel.CommentSourceReceipt?, lineage: UUID?
    ) -> UIView {
        if viewModel.commentsClosed { return CommentLoadFeedbackView.closed() }
        if viewModel.oid == nil {
            let label = UILabel()
            label.text = String(localized: "This post does not expose a comment thread.")
            label.font = .preferredFont(forTextStyle: .footnote)
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            return label
        }
        return commentFeedback(source: source, lineage: lineage).makeView()
    }

    private var sectionBinding: Binding<InteractionSection> {
        Binding(get: { section }, set: { selectSection($0) })
    }

    private func selectSection(_ target: InteractionSection) {
        guard section != target else { return }
        section = target
        switch target {
        case .forwards where !viewModel.forwardsLoaded:
            Task { await viewModel.loadMoreForwards() }
        case .likes where !viewModel.reactionsLoaded && AuthManager.shared.isLoggedIn:
            Task { await viewModel.loadMoreReactions() }
        default: break
        }
    }

    private func refreshSelectedSection() async {
        switch section {
        case .comments:
            await viewModel.refreshComments(from: viewModel.readyCommentSource)
        case .forwards:
            await viewModel.refreshForwards()
        case .likes:
            await viewModel.refreshReactions()
        }
    }

    private func sectionLabel(_ target: InteractionSection) -> (name: LocalizedStringKey, total: Int) {
        switch target {
        case .comments: ("Comments", viewModel.commentTotal)
        case .forwards: ("Reposts", viewModel.forwardCount)
        case .likes: ("Post Likes", viewModel.likeCount)
        }
    }

    private var sectionSelector: some View {
        MomentInteractionSelector(
            selection: sectionBinding,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            label: sectionLabel
        )
    }

    private func isComposerSourceActive(
        model: MomentDetailViewModel,
        requestedID: String,
        source: MomentDetailViewModel.CommentSourceReceipt?
    ) -> Bool {
        guard let source else { return false }
        return viewModel === model
            && dynamicId == requestedID
            && model.commentSource(for: requestedID) == source
            && !model.commentsClosed
            && AuthManager.shared.isLoggedIn
            && AuthManager.shared.sessionGeneration == composerState.commentSessionGeneration
    }

    private func commentRow(
        _ comment: CommentResult.CommentItem,
        model: MomentDetailViewModel,
        requestedID: String,
        source: MomentDetailViewModel.CommentSourceReceipt?,
        thread: (oid: Int, type: Int)
    ) -> CommentRowView {
        CommentRowView(
            comment: comment,
            upMid: model.authorMid,
            onReply: { target in
                guard source != nil, model.readyCommentSource == source,
                      isComposerSourceActive(model: model, requestedID: requestedID, source: source) else { return }
                composerState.beginReply(target, model: model)
            },
            onViewThread: { root in
                openCommentThread(root, source: source, thread: thread)
            },
            onOpenReply: { root, rpid in
                openCommentThread(root, highlightRpid: rpid, source: source, thread: thread)
            },
            onImageTap: { item in
                openCommentImages(item, source: source)
            },
            onAvatarTap: { mid in
                guard source != nil, viewModel.readyCommentSource == source else { return }
                if Int(comment.member.mid) == mid {
                    UserSpaceSeedCache.seedProfile(mid: mid, name: comment.member.uname, face: comment.member.avatar)
                }
                coordinator.navigate(to: .userSpace(mid))
            },
            onDelete: {
                guard source != nil, viewModel.readyCommentSource == source else { return }
                viewModel.removeComment(rpid: comment.rpid)
            }
        )
    }

    private func openCommentThread(
        _ root: CommentResult.CommentItem, highlightRpid: Int? = nil,
        source: MomentDetailViewModel.CommentSourceReceipt?, thread: (oid: Int, type: Int)
    ) {
        guard source != nil, viewModel.readyCommentSource == source else { return }
        coordinator.contentLinks.cancel()
        composerState.collapse()
        coordinator.navigate(to: .commentThread(CommentThreadRouteTarget(
            oid: thread.oid,
            type: thread.type,
            upMid: viewModel.authorMid,
            highlightRpid: highlightRpid,
            root: root
        )))
    }

    private func openCommentImages(
        _ item: ImagePreviewItem, source: MomentDetailViewModel.CommentSourceReceipt?
    ) {
        guard source != nil, viewModel.readyCommentSource == source else { return }
        previewImages = item
    }

    private func commentFeedback(
        source: MomentDetailViewModel.CommentSourceReceipt?, lineage: UUID?
    ) -> CommentLoadFeedbackView {
        CommentLoadFeedbackView(
            feedback: viewModel.commentFeedback, isLoading: viewModel.isLoadingComments,
            isEmpty: viewModel.comments.isEmpty, retry: {
                Task {
                    let activeSource = source ?? viewModel.readyCommentSource
                    guard let activeSource, viewModel.readyCommentSource == activeSource else { return }
                    if viewModel.commentFeedback.failure == .pagination,
                       viewModel.commentListLineage == lineage {
                        await viewModel.loadMoreComments()
                    } else {
                        await viewModel.refreshComments(from: activeSource)
                    }
                }
            }
        )
    }
}

@MainActor
private final class MomentTitleBarState {
    private(set) var showsAuthor = false
    weak var titleView: MomentPrincipalTitleUIView?

    func setShowsAuthor(_ next: Bool, animated: Bool) {
        guard showsAuthor != next else { return }
        showsAuthor = next
        titleView?.setShowsAuthor(next, animated: animated)
    }
}

private struct MomentPrincipalTitleView: UIViewRepresentable {
    let state: MomentTitleBarState
    let authorMid: Int?
    let authorName: String?
    let authorFace: String?
    let onOpenAuthor: (Int) -> Void

    func makeUIView(context: Context) -> MomentPrincipalTitleUIView {
        let view = MomentPrincipalTitleUIView()
        state.titleView = view
        view.configure(
            authorMid: authorMid,
            authorName: authorName,
            authorFace: authorFace,
            showsAuthor: state.showsAuthor,
            onOpenAuthor: onOpenAuthor
        )
        return view
    }

    func updateUIView(_ uiView: MomentPrincipalTitleUIView, context: Context) {
        if state.titleView !== uiView {
            state.titleView = uiView
        }
        uiView.configure(
            authorMid: authorMid,
            authorName: authorName,
            authorFace: authorFace,
            showsAuthor: state.showsAuthor,
            onOpenAuthor: onOpenAuthor
        )
    }
}

@MainActor
private final class MomentPrincipalTitleUIView: UIView {
    private let titleLabel = UILabel()
    private let authorButton = UIControl()
    private let avatarView = UIImageView()
    private let authorLabel = UILabel()

    private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
    private var authorMid: Int?
    private var hasAuthor = false
    private var showingAuthor = false
    private var onOpenAuthor: ((Int) -> Void)?
    private var lastRenderedAuthorKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        titleLabel.text = String(localized: "Moment")
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.isUserInteractionEnabled = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        authorButton.backgroundColor = .clear
        authorButton.alpha = 0
        authorButton.isUserInteractionEnabled = false
        authorButton.translatesAutoresizingMaskIntoConstraints = false
        authorButton.addTarget(self, action: #selector(handleAuthorTap), for: .touchUpInside)
        addSubview(authorButton)

        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.backgroundColor = .tertiarySystemFill
        avatarView.layer.cornerRadius = 11
        avatarView.layer.cornerCurve = .continuous
        avatarView.isUserInteractionEnabled = false
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        authorButton.addSubview(avatarView)

        authorLabel.font = UIKitFeedFont.systemFont(
            textStyle: .subheadline,
            weight: .semibold,
            traitCollection: traitCollection
        )
        authorLabel.textColor = .label
        authorLabel.numberOfLines = 1
        authorLabel.lineBreakMode = .byTruncatingTail
        authorLabel.isUserInteractionEnabled = false
        authorLabel.translatesAutoresizingMaskIntoConstraints = false
        authorButton.addSubview(authorLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            authorButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            authorButton.topAnchor.constraint(equalTo: topAnchor),
            authorButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            authorButton.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            authorButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            avatarView.leadingAnchor.constraint(equalTo: authorButton.leadingAnchor),
            avatarView.centerYAnchor.constraint(equalTo: authorButton.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 22),
            avatarView.heightAnchor.constraint(equalToConstant: 22),

            authorLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 6),
            authorLabel.trailingAnchor.constraint(equalTo: authorButton.trailingAnchor),
            authorLabel.centerYAnchor.constraint(equalTo: authorButton.centerYAnchor),
            authorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])

        applyState(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        let titleW = ceil(titleLabel.intrinsicContentSize.width)
        let authorW = hasAuthor ? (22 + 6 + min(180, ceil(authorLabel.intrinsicContentSize.width))) : 0
        return CGSize(width: max(titleW, authorW), height: 30)
    }

    func configure(
        authorMid: Int?,
        authorName: String?,
        authorFace: String?,
        showsAuthor: Bool,
        onOpenAuthor: @escaping (Int) -> Void
    ) {
        self.authorMid = authorMid
        self.onOpenAuthor = onOpenAuthor
        let trimmed = authorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = "\(authorMid ?? 0)|\(trimmed)|\(authorFace ?? "")"
        if lastRenderedAuthorKey != key {
            lastRenderedAuthorKey = key
            hasAuthor = !trimmed.isEmpty
            authorLabel.text = trimmed
            authorButton.isHidden = !hasAuthor
            let scale = max(1, traitCollection.displayScale)
            if hasAuthor, let face = authorFace, !face.isEmpty {
                let req = UIKitCoverPipeline.avatarRequest(urlString: face, pointSize: 22, scale: scale)
                UIKitCoverPipeline.apply(to: avatarView, request: req, activeRequest: &activeAvatarRequest)
            } else {
                UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
            }
            invalidateIntrinsicContentSize()
        }
        setShowsAuthor(showsAuthor, animated: false)
    }

    func setShowsAuthor(_ next: Bool, animated: Bool) {
        let resolved = next && hasAuthor
        guard showingAuthor != resolved || !animated else { return }
        showingAuthor = resolved
        applyState(animated: animated)
    }

    private func applyState(animated: Bool) {
        let slide: CGFloat = UIAccessibility.isReduceMotionEnabled ? 0 : 10
        let updates = {
            self.titleLabel.alpha = self.showingAuthor ? 0 : 1
            self.titleLabel.transform = self.showingAuthor
                ? CGAffineTransform(translationX: 0, y: -slide)
                : .identity
            self.authorButton.alpha = self.showingAuthor ? 1 : 0
            self.authorButton.transform = self.showingAuthor
                ? .identity
                : CGAffineTransform(translationX: 0, y: slide)
        }
        authorButton.isUserInteractionEnabled = showingAuthor
        if animated && window != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.2,
                delay: 0,
                options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction],
                animations: updates
            )
        } else {
            layer.removeAllAnimations()
            titleLabel.layer.removeAllAnimations()
            authorButton.layer.removeAllAnimations()
            updates()
        }
    }

    @objc private func handleAuthorTap() {
        if let authorMid, authorMid > 0 {
            onOpenAuthor?(authorMid)
        }
    }
}

@MainActor
@Observable
private final class MomentCommentComposerState {
    struct Capture {
        let model: MomentDetailViewModel
        let requestedID: String
        let source: MomentDetailViewModel.CommentSourceReceipt?
        let context: CommentComposerUploadOwner.Context
    }

    var commentText = ""
    var commentPictures: [ComposedPicture] = []
    var isExpanded = false
    var commentSubmission = CommentComposerSubmission()
    @ObservationIgnored let commentSessionGeneration = AuthManager.shared.sessionGeneration
    @ObservationIgnored var acceptedCommentClear: Capture?
    var replyTarget: CommentResult.CommentItem?
    @ObservationIgnored let commentFocus = CommentComposerFocus()

    var hasDraft: Bool {
        !commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !commentPictures.isEmpty
            || replyTarget != nil
    }

    func draftDidChange() {
        commentSubmission.draftDidChange()
        acceptedCommentClear = nil
    }

    func expandAndFocus() {
        isExpanded = true
        commentFocus.request()
    }

    func collapse() {
        isExpanded = false
        commentFocus.dismiss()
    }

    func beginReply(_ target: CommentResult.CommentItem, model: MomentDetailViewModel) {
        acceptedCommentClear = nil
        if replyTarget?.rpid != target.rpid {
            commentSubmission.draftDidChange()
            model.clearCommentSendError()
        }
        replyTarget = target
        isExpanded = true
        commentFocus.request()
    }
}

private struct MomentBottomDockHost: View {
    let viewModel: MomentDetailViewModel
    let dynamicId: String
    @Bindable var state: MomentCommentComposerState
    let onRepost: () -> Void
    let onLike: () -> Void
    let onRequireLogin: () -> Void
    @AppMotion private var motion

    var body: some View {
        ZStack(alignment: .bottom) {
            if state.isExpanded {
                Color.black.opacity(0.06)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
                            state.collapse()
                        }
                    }
                    .transition(.opacity)
            }

            if !state.isExpanded {
                MomentBottomInteractionBar(
                    viewModel: viewModel,
                    state: state,
                    onTapInput: handleInputTap,
                    onRepost: onRepost,
                    onLike: onLike
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            MomentCommentComposerOverlay(
                viewModel: viewModel,
                dynamicId: dynamicId,
                state: state
            )
        }
        .frame(maxWidth: .infinity, maxHeight: state.isExpanded ? .infinity : nil, alignment: .bottom)
    }

    private func handleInputTap() {
        guard AuthManager.shared.isLoggedIn else {
            onRequireLogin()
            return
        }
        guard viewModel.oid != nil, !viewModel.commentsClosed else { return }
        withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
            state.expandAndFocus()
        }
    }
}

private struct MomentBottomInteractionBar: View {
    let viewModel: MomentDetailViewModel
    let state: MomentCommentComposerState
    let onTapInput: () -> Void
    let onRepost: () -> Void
    let onLike: () -> Void

    private var isLoggedIn: Bool { AuthManager.shared.isLoggedIn }
    private var canComment: Bool { viewModel.oid != nil && !viewModel.commentsClosed }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.32)

            HStack(spacing: 10) {
                inputCapsuleButton

                HStack(spacing: 4) {
                    actionButton(
                        icon: "arrow.2.squarepath",
                        count: viewModel.forwardCount,
                        isActive: false,
                        accessibilityLabel: String(localized: "Repost"),
                        action: onRepost
                    )

                    actionButton(
                        icon: viewModel.liked ? "heart.fill" : "heart",
                        count: viewModel.likeCount,
                        isActive: viewModel.liked,
                        accessibilityLabel: String(localized: "Like"),
                        action: onLike
                    )
                }
            }
            .frame(maxWidth: ReadableWidth.feed)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
    }

    private var inputCapsuleButton: some View {
        Button(action: onTapInput) {
            HStack(spacing: 8) {
                if isLoggedIn, canComment, state.hasDraft {
                    Circle()
                        .fill(Color.biliAccent)
                        .frame(width: 7, height: 7)
                } else {
                    Image(systemName: (!isLoggedIn || canComment) ? "bubble.left" : "exclamationmark.bubble")
                        .font(.subheadline)
                        .foregroundStyle(canComment || !isLoggedIn ? .secondary : .tertiary)
                }

                Text(inputPromptText)
                    .font(.subheadline)
                    .foregroundStyle(inputPromptColor)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(Color(.secondarySystemFill).opacity(0.68), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isLoggedIn && !canComment)
    }

    private var inputPromptText: String {
        if !isLoggedIn {
            return String(localized: "Sign in to comment...")
        }
        if !canComment {
            return String(localized: "Comments are turned off")
        }
        let trimmed = state.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if !state.commentPictures.isEmpty {
            return String(localized: "[Image draft]")
        }
        if let replyTarget = state.replyTarget {
            return CommentComposerBar.replyPlaceholder(to: replyTarget.member.uname)
        }
        return String(localized: "Write a comment...")
    }

    private var inputPromptColor: Color {
        if isLoggedIn && !canComment {
            return Color(.tertiaryLabel)
        }
        if isLoggedIn && state.hasDraft {
            return .primary
        }
        return .secondary
    }

    private func actionButton(
        icon: String,
        count: Int,
        isActive: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .symbolEffect(.bounce, value: isActive)
                if count > 0 {
                    Text(verbatim: FormatUtils.viewCount(count))
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isActive ? Color.biliAccent : Color.primary.opacity(0.82))
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

private struct MomentCommentComposerOverlay: View {
    let viewModel: MomentDetailViewModel
    let dynamicId: String
    @Bindable var state: MomentCommentComposerState
    @AppMotion private var motion

    var body: some View {
        let composer = currentCapture
        CollapsibleComposer(
            text: commentTextBinding(for: composer),
            pictures: commentPicturesBinding(for: composer),
            placeholder: state.replyTarget.map { CommentComposerBar.replyPlaceholder(to: $0.member.uname) }
                ?? String(localized: "Write a comment..."),
            replyBanner: state.replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
            isSending: state.commentSubmission.isSending,
            sendError: composerIsCurrent(composer) ? viewModel.commentSendError : nil,
            focus: state.commentFocus,
            onCancelReply: {
                guard composerIsCurrent(composer) else { return }
                withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
                    setCommentReplyTarget(nil, for: composer)
                    if !state.hasDraft {
                        state.collapse()
                    }
                }
            },
            onSend: { sendComment(from: composer) },
            allowsCollapseAfterSend: allowsCollapseAfterCommentSend,
            uploadScope: commentUploadScope(for: composer),
            isInteractionCurrent: { composerIsCurrent(composer) },
            expansion: $state.isExpanded,
            showsLauncher: false
        )
    }

    private var currentCapture: MomentCommentComposerState.Capture {
        MomentCommentComposerState.Capture(
            model: viewModel,
            requestedID: dynamicId,
            source: viewModel.commentSource(for: dynamicId),
            context: viewModel.commentComposerContext
        )
    }

    private func composerIsCurrent(_ captured: MomentCommentComposerState.Capture) -> Bool {
        guard let source = captured.source else { return false }
        return viewModel === captured.model && dynamicId == captured.requestedID
            && captured.model.commentSource(for: captured.requestedID) == source
            && captured.model.commentComposerContext == captured.context
            && !captured.model.commentsClosed && AuthManager.shared.isLoggedIn
            && AuthManager.shared.sessionGeneration == state.commentSessionGeneration
    }

    private func commentUploadScope(
        for captured: MomentCommentComposerState.Capture
    ) -> CommentComposerUploadScope {
        CommentComposerUploadScope(
            owner: captured.model.commentUpload, context: captured.context,
            isCurrent: { composerIsCurrent(captured) },
            onAdmission: {
                captured.model.clearCommentSendError()
                state.draftDidChange()
            }
        )
    }

    private func commentTextBinding(for captured: MomentCommentComposerState.Capture) -> Binding<String> {
        Binding(get: { state.commentText }, set: { text in
            guard composerIsCurrent(captured) else { return }
            captured.model.clearCommentSendError()
            state.draftDidChange()
            state.commentText = text
        })
    }

    private func commentPicturesBinding(
        for captured: MomentCommentComposerState.Capture
    ) -> Binding<[ComposedPicture]> {
        Binding(get: { state.commentPictures }, set: { pictures in
            guard composerIsCurrent(captured), pictures != state.commentPictures else { return }
            captured.model.clearCommentSendError()
            state.draftDidChange()
            state.commentPictures = pictures
        })
    }

    private func setCommentReplyTarget(
        _ target: CommentResult.CommentItem?,
        for captured: MomentCommentComposerState.Capture
    ) {
        guard composerIsCurrent(captured) else { return }
        state.acceptedCommentClear = nil
        if state.replyTarget?.rpid != target?.rpid {
            state.commentSubmission.draftDidChange()
            captured.model.clearCommentSendError()
        }
        state.replyTarget = target
    }

    private func allowsCollapseAfterCommentSend() -> Bool {
        guard let accepted = state.acceptedCommentClear else { return false }
        return composerIsCurrent(accepted)
    }

    private func sendComment(from captured: MomentCommentComposerState.Capture) {
        guard !Task.isCancelled, composerIsCurrent(captured),
              !captured.model.commentUpload.isUploading, let source = captured.source else { return }
        let msg = state.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty || !state.commentPictures.isEmpty, let attempt = state.commentSubmission.begin() else { return }
        captured.model.clearCommentSendError()
        state.acceptedCommentClear = nil
        let target = state.replyTarget
        let pictures = state.commentPictures
        Task {
            defer { state.commentSubmission.finish(attempt) }
            guard !Task.isCancelled, composerIsCurrent(captured) else { return }
            let accepted = await captured.model.postComment(
                message: msg,
                root: target?.rpid,
                parent: target?.rpid,
                pictures: pictures,
                expectedSource: source
            )
            guard accepted, !Task.isCancelled, composerIsCurrent(captured),
                  state.commentSubmission.canApply(attempt) else { return }
            commentTextBinding(for: captured).wrappedValue = ""
            commentPicturesBinding(for: captured).wrappedValue = []
            setCommentReplyTarget(nil, for: captured)
            captured.model.commentDraftWasReplaced()
            state.collapse()
            state.acceptedCommentClear = currentCapture
        }
    }
}

private extension MomentDetailView {
    @ViewBuilder
    private var forwardsFooter: some View {
        if viewModel.isLoadingForwards {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.vertical, 16)
        } else if let failure = viewModel.forwardFailure {
            interactionFailure(
                failure == .pagination ? "Couldn't load more reposts." : "Couldn't load reposts."
            ) {
                Task {
                    if failure == .pagination, viewModel.forwardsHaveMore {
                        await viewModel.loadMoreForwards()
                    } else {
                        await viewModel.refreshForwards()
                    }
                }
            }
        } else if viewModel.forwardsLoaded, viewModel.forwardsHaveMore {
            HStack {
                Spacer()
                Button("Load More Reposts") {
                    Task { await viewModel.loadMoreForwards() }
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Spacer()
            }
            .padding(.vertical, 14)
        } else if viewModel.forwards.isEmpty, viewModel.forwardsLoaded,
                  viewModel.forwardCount > 0
                    || (viewModel.forwardReportedTotal ?? 0) > 0
                    || (!viewModel.hasKnownForwardCount && viewModel.forwardReportedTotal == nil) {
            MomentInteractionUnavailableState(
                title: "Reposts Unavailable",
                message: "No visible repost participants were returned.",
                systemImage: "arrowshape.turn.up.right",
                actionTitle: "Retry",
                action: { Task { await viewModel.refreshForwards() } }
            )
            .padding(.vertical, 20)
        } else if viewModel.forwards.isEmpty, viewModel.forwardsLoaded {
            ContentUnavailableView("No reposts yet", systemImage: "arrowshape.turn.up.right")
                .padding(.vertical, 12)
        }
    }

    private var reactionUnclassifiedBanner: some View {
        Label(
            "Other interactions are not shown in this likes list.",
            systemImage: "questionmark.bubble"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var likesFooter: some View {
        if !AuthManager.shared.isLoggedIn {
            MomentInteractionUnavailableState(
                title: "Sign In Required",
                message: "Sign in to view likes.",
                systemImage: "person.crop.circle.badge.exclamationmark",
                actionTitle: "Sign In",
                action: { coordinator.presentLogin() }
            )
            .padding(.vertical, 12)
        } else if viewModel.isLoadingReactions {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.vertical, 16)
        } else if let failure = viewModel.reactionFailure {
            interactionFailure(
                failure == .pagination ? "Couldn't load more likes." : "Couldn't load likes."
            ) {
                Task {
                    if failure == .pagination {
                        await viewModel.loadMoreReactions(
                            continuing: viewModel.reactionsNeedContinuation
                        )
                    } else {
                        await viewModel.refreshReactions()
                    }
                }
            }
        } else if viewModel.reactionsNeedContinuation {
            HStack {
                Spacer()
                Button("Continue Loading") {
                    Task { await viewModel.loadMoreReactions(continuing: true) }
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Spacer()
            }
            .padding(.vertical, 14)
        } else if viewModel.reactions.isEmpty, viewModel.reactionsLoaded,
                  viewModel.reactionsHaveMore {
            HStack {
                Spacer()
                Button("Continue Loading") {
                    Task { await viewModel.loadMoreReactions() }
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Spacer()
            }
            .padding(.vertical, 14)
        } else if viewModel.reactions.isEmpty, viewModel.reactionsLoaded,
                  !viewModel.reactionsHaveMore, viewModel.reactionsHaveUnclassifiedActions {
            if viewModel.likeCount > 0 || (viewModel.reactionReportedTotal ?? 0) > 0 {
                HStack {
                    Spacer()
                    Button("Retry") { Task { await viewModel.refreshReactions() } }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    Spacer()
                }
                .padding(.vertical, 16)
            }
        } else if viewModel.reactions.isEmpty, viewModel.reactionsLoaded,
                  !viewModel.reactionsHaveMore,
                  viewModel.likeCount > 0
                    || (viewModel.reactionReportedTotal ?? 0) > 0
                    || (!viewModel.hasKnownLikeCount && viewModel.reactionReportedTotal == nil) {
            MomentInteractionUnavailableState(
                title: "Likes Unavailable",
                message: "No visible like participants were returned.",
                systemImage: "person.2",
                actionTitle: "Retry",
                action: { Task { await viewModel.refreshReactions() } }
            )
            .padding(.vertical, 20)
        } else if viewModel.reactions.isEmpty, viewModel.reactionsLoaded,
                  !viewModel.reactionsHaveMore {
            ContentUnavailableView("No likes yet", systemImage: "hand.thumbsup")
                .padding(.vertical, 12)
        }
    }

    func interactionFailure(_ message: LocalizedStringKey, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label("Couldn't Load", systemImage: "exclamationmark.bubble")
        } description: {
            Text(message)
        } actions: {
            Button("Retry", action: retry)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

// MARK: - iPad landscape split

private extension MomentDetailView {
    private func splitContent(
        source: MomentDetailViewModel.CommentSourceReceipt?,
        showsBottomBar: Bool,
        visibleComments: [CommentResult.CommentItem]
    ) -> some View {
        let actions = makeCollectionActions(source: source)
        return DetailCompanionSplitLayout(
            containerWidth: containerSize.width,
            showsCompanion: viewModel.item != nil
        ) {
            splitPrimary(actions: actions)
        } companion: {
            if viewModel.item != nil {
                splitCompanion(actions: actions, showsBottomBar: showsBottomBar, visibleComments: visibleComments)
            }
        }
    }

    @ViewBuilder
    func splitPrimary(actions: MomentDetailCollectionActions) -> some View {
        if let item = viewModel.item {
            let followTuple = viewModel.canFollowAuthor
                ? (isFollowing: viewModel.isFollowingAuthor ?? false, isBusy: viewModel.isTogglingFollow)
                : nil
            DynamicCardView(
                item: item,
                likeState: (viewModel.liked, viewModel.likeCount),
                followState: followTuple,
                expanded: true,
                showsCardBackground: false,
                showsDetailMetaFooter: true,
                onImageTap: actions.onImageTap,
                onToggleFollow: handleFollowTap
            )
        } else {
            actions.makeStateView()
        }
    }

    private var splitCompanionHeader: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: AppSpacing.s) {
                sectionSelector
                Spacer(minLength: AppSpacing.s)
                if section == .comments, let source = viewModel.readyCommentSource {
                    CommentSortBar(selection: viewModel.commentSort) { sort in
                        guard viewModel.readyCommentSource == source else { return }
                        Task {
                            guard viewModel.readyCommentSource == source else { return }
                            await viewModel.setCommentSort(sort)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, AppSpacing.m)
            .padding(.bottom, AppSpacing.xs)

            Divider()
                .opacity(0.35)
        }
    }

    func splitCompanion(
        actions: MomentDetailCollectionActions,
        showsBottomBar: Bool,
        visibleComments: [CommentResult.CommentItem]
    ) -> some View {
        let footerFingerprint = currentFooterFingerprint
        let footerContent: AnyView? = footerFingerprint != nil && section != .comments ? actions.makeFooterView() : nil
        let nativeFooter: (@MainActor () -> UIView)? = footerFingerprint != nil && section == .comments ? actions.makeCommentFooter : nil
        let collection = UIKitCommentFeedCollectionView(
            items: splitItems(actions: actions, visibleComments: visibleComments),
            footerContent: footerContent,
            nativeFooter: nativeFooter,
            footerFingerprint: footerFingerprint.map(AnyHashableSendable.init),
            skeletonCount: isInitialCommentsLoading ? 6 : 0,
            showsItemDividers: true,
            dividerLeadingInset: 48,
            itemSpacing: AppSpacing.l,
            horizontalInset: 20,
            topInset: AppSpacing.m,
            bottomClearance: showsBottomBar ? 76 : AppSpacing.l,
            keyboardDismissMode: .interactive,
            thresholdOffset: 4,
            onRefresh: actions.onRefresh,
            onWillDisplayItemAt: { _ in
                switch section {
                case .comments: actions.onLoadMoreComments()
                case .forwards: actions.onLoadMoreForwards()
                case .likes: actions.onLoadMoreReactions()
                }
            }
        )
        return VStack(spacing: 0) {
            splitCompanionHeader
            collection
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .overlay(alignment: .bottom) {
            if showsBottomBar {
                MomentBottomDockHost(
                    viewModel: viewModel,
                    dynamicId: dynamicId,
                    state: composerState,
                    onRepost: handleRepostTap,
                    onLike: handleLikeTap,
                    onRequireLogin: { coordinator.presentLogin() }
                )
            }
        }
    }

    func splitItems(
        actions: MomentDetailCollectionActions,
        visibleComments: [CommentResult.CommentItem]
    ) -> [UIKitCommentFeedItem] {
        switch section {
        case .comments:
            return visibleComments.map { comment in
                UIKitCommentFeedItem(
                    comment: comment,
                    extraFingerprint: AnyHashableSendable(viewModel.authorMid),
                    nativeRow: { actions.makeCommentRow(comment) }
                )
            }
        case .forwards:
            return viewModel.forwards.map { forward in
                UIKitCommentFeedItem(id: forward.id, fingerprint: forward.id) {
                    actions.makeForwardRow(forward)
                }
            }
        case .likes:
            var items: [UIKitCommentFeedItem] = []
            if AuthManager.shared.isLoggedIn, viewModel.reactionsHaveUnclassifiedActions {
                items.append(UIKitCommentFeedItem(id: "reaction-banner", fingerprint: 0) {
                    actions.makeReactionBanner()
                })
            }
            items += viewModel.reactions.map { entry in
                UIKitCommentFeedItem(id: entry.id, fingerprint: entry.id) {
                    actions.makeReactionRow(entry)
                }
            }
            return items
        }
    }
}

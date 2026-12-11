import SwiftUI
import UIKit

@MainActor
final class MomentDetailCollectionViewController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching {
    fileprivate struct SectionEdges {
        let comments: (first: Int?, last: Int?)
        let forwards: (first: String?, last: String?)
        let reactions: (first: String?, last: String?)
    }

    private struct PaginationKey: Hashable {
        let section: MomentDetailView.InteractionSection
        let count: Int
        let lastID: String
    }

    private struct IndexCache<Item, ID: Hashable> {
        var orderedIDs: [ID] = []
        var byID: [ID: Item] = [:]
        var indexByID: [ID: Int] = [:]

        mutating func rebuild(from items: [Item], id: (Item) -> ID) {
            var ids: [ID] = []
            var map: [ID: Item] = [:]
            var idx: [ID: Int] = [:]
            for item in items {
                let key = id(item)
                guard map[key] == nil else { continue }
                idx[key] = ids.count
                ids.append(key)
                map[key] = item
            }
            orderedIDs = ids
            byID = map
            indexByID = idx
        }
    }

    private lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: makeCollectionLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .onDrag
        view.delegate = self
        view.prefetchDataSource = self
        return view
    }()

    private let refreshControl = UIRefreshControl()
    private let prefetchCoordinator = UIKitPrefetchCoordinator()
    private var dataSource: UICollectionViewDiffableDataSource<MomentDetailSectionKey, MomentDetailCellKey>?
    private var currentSections: [MomentDetailSectionKey] = []

    private var currentInput: MomentDetailSnapshotInput?
    private var hostEnvironment = EnvironmentValues()
    private var item: DynamicFeedResult.DynamicItem?
    private var commentCache = IndexCache<CommentResult.CommentItem, Int>()
    private var forwardCache = IndexCache<DynamicForwardItem, String>()
    private var reactionCache = IndexCache<MomentDetailViewModel.ReactionEntry, String>()
    private var liked = false
    private var likeCount = 0
    private var followState: UIKitDynamicAuthorRowView.FollowState?
    private var actions: MomentDetailCollectionActions?

    private var currentContentWidth: CGFloat = FeedWidth.seed
    private var hasAppliedInitialSnapshot = false
    private var hasViewAppeared = false
    private var isScrolledPastAuthor = false
    private var externalBottomSafeAreaInset: CGFloat = 0
    private var pendingBottomSafeAreaSync = false
    private var activeRefreshToken: UUID?
    private var refreshTask: Task<Void, Never>?
    private var geometryTask: Task<Void, Never>?
    private var sectionScrollTask: Task<Void, Never>?
    private var lastPaginationKey: PaginationKey?

    override func viewDidLoad() {
        super.viewDidLoad()
        edgesForExtendedLayout = .all
        extendedLayoutIncludesOpaqueBars = true
        view.backgroundColor = .systemBackground
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
        collectionView.refreshControl = refreshControl
        configureDataSource()
        registerTraitObservers()
        let measured = measuredContentWidth()
        if measured > 1 {
            currentContentWidth = measured
            hasAppliedInitialSnapshot = true
            applySnapshot(isInitialLayout: true)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasViewAppeared = true
        if !hasAppliedInitialSnapshot {
            let measured = measuredContentWidth()
            if measured > 1 { currentContentWidth = measured }
            hasAppliedInitialSnapshot = true
            applySnapshot(isInitialLayout: true)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncBottomSafeAreaIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncBottomSafeAreaIfNeeded()
        let measured = measuredContentWidth()
        if !hasAppliedInitialSnapshot {
            if measured > 1 {
                currentContentWidth = measured
                hasAppliedInitialSnapshot = true
                applySnapshot(isInitialLayout: true)
            }
            return
        }
        guard measured > 1, abs(measured - currentContentWidth) > 0.5 else { return }
        currentContentWidth = measured
        prefetchCoordinator.cancelAll()
        performWithoutLayoutAnimations {
            collectionView.collectionViewLayout.invalidateLayout()
        }
        scheduleGeometryReconfigure()
    }

    func tearDown() {
        activeRefreshToken = nil
        refreshTask?.cancel()
        refreshTask = nil
        geometryTask?.cancel()
        geometryTask = nil
        sectionScrollTask?.cancel()
        sectionScrollTask = nil
        prefetchCoordinator.cancelAll()
    }

    func apply(
        view: MomentDetailCollectionView,
        hostEnvironment newEnv: EnvironmentValues,
        externalBottomSafeAreaInset newBottomInset: CGFloat
    ) {
        let oldInput = currentInput
        let oldEnv = hostEnvironment
        let sectionChanged = oldInput != nil
            && oldInput?.dynamicID == view.input.dynamicID
            && oldInput?.section != view.input.section

        currentInput = view.input
        hostEnvironment = newEnv
        applyEnvironmentTraits(newEnv)
        if abs(externalBottomSafeAreaInset - newBottomInset) > 0.5 {
            externalBottomSafeAreaInset = newBottomInset
            if isViewLoaded { syncBottomSafeAreaIfNeeded() }
        }
        item = view.item
        liked = view.liked
        likeCount = view.likeCount
        followState = view.followState
        actions = view.actions
        if oldInput != nil, oldInput?.dynamicID != view.input.dynamicID, isScrolledPastAuthor {
            isScrolledPastAuthor = false
            actions?.onScrolledPastAuthorChanged(false)
        }

        let envChanged = environmentsDiffer(oldEnv, newEnv)
        if isViewLoaded, hasAppliedInitialSnapshot, !envChanged, oldInput == view.input {
            return
        }

        let (oldEdges, oldCommentIDs) = syncCaches(oldInput: oldInput, view: view, sectionChanged: sectionChanged)
        guard isViewLoaded else { return }
        if !hasAppliedInitialSnapshot {
            let measured = measuredContentWidth()
            guard measured > 1 else { return }
            currentContentWidth = measured
            hasAppliedInitialSnapshot = true
            applySnapshot(isInitialLayout: true)
            return
        }
        if oldInput?.composerClearance != view.input.composerClearance {
            performWithoutLayoutAnimations {
                collectionView.collectionViewLayout.invalidateLayout()
            }
        }
        if oldInput?.headerFingerprint != view.input.headerFingerprint || envChanged {
            refreshVisibleStickyHeader()
        }
        let reconfigures = computeReconfigureKeys(
            oldInput: oldInput, newInput: view.input,
            envChanged: envChanged, oldEdges: oldEdges
        )
        let resetsCommentViewport = shouldResetCommentsToHeader(
            oldInput: oldInput, newInput: view.input,
            oldCommentIDs: oldCommentIDs, newCommentIDs: commentCache.orderedIDs
        )
        applySnapshot(reconfigureKeys: reconfigures, resetCommentsToHeader: resetsCommentViewport)
        if sectionChanged {
            scheduleScrollToInteractionsHeader(expectedSection: view.input.section)
        }
    }

    private func syncCaches(
        oldInput: MomentDetailSnapshotInput?,
        view: MomentDetailCollectionView,
        sectionChanged: Bool
    ) -> (SectionEdges, [Int]) {
        let oldEdges = SectionEdges(
            comments: (first: commentCache.orderedIDs.first, last: commentCache.orderedIDs.last),
            forwards: (first: forwardCache.orderedIDs.first, last: forwardCache.orderedIDs.last),
            reactions: (first: reactionCache.orderedIDs.first, last: reactionCache.orderedIDs.last)
        )
        let oldCommentIDs = commentCache.orderedIDs
        let commentsChanged = oldInput?.commentFingerprints != view.input.commentFingerprints
        let forwardsChanged = oldInput?.forwardIDs != view.input.forwardIDs
        let reactionsChanged = oldInput?.reactionIDs != view.input.reactionIDs
        if commentsChanged { commentCache.rebuild(from: view.comments, id: \.rpid) }
        if forwardsChanged { forwardCache.rebuild(from: view.forwards, id: \.id) }
        if reactionsChanged { reactionCache.rebuild(from: view.reactions, id: \.id) }
        if commentsChanged || forwardsChanged || reactionsChanged || sectionChanged
            || oldInput?.footerFingerprint != view.input.footerFingerprint {
            lastPaginationKey = nil
        }
        return (oldEdges, oldCommentIDs)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate, pendingBottomSafeAreaSync {
            syncBottomSafeAreaIfNeeded()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if pendingBottomSafeAreaSync {
            syncBottomSafeAreaIfNeeded()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard hasViewAppeared, hasAppliedInitialSnapshot else { return }
        let scrolled = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        let next: Bool
        if isScrolledPastAuthor {
            next = scrolled >= 38
        } else {
            next = scrolled > 52
        }
        guard next != isScrolledPastAuthor else { return }
        isScrolledPastAuthor = next
        actions?.onScrolledPastAuthorChanged(next)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { false }
    func collectionView(
        _ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath
    ) -> Bool { false }

    func collectionView(
        _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        guard let key = dataSource?.itemIdentifier(for: indexPath),
              let section = currentInput?.section else { return }
        switch key {
        case .comment(let rpid) where section == .comments:
            guard let index = commentCache.indexByID[rpid] else { return }
            let last = commentCache.orderedIDs.last.map(String.init) ?? ""
            triggerPagination(index: index, total: commentCache.orderedIDs.count, section: .comments, lastID: last) {
                actions?.onLoadMoreComments()
            }
        case .forward(let id) where section == .forwards:
            guard let index = forwardCache.indexByID[id] else { return }
            let last = forwardCache.orderedIDs.last ?? ""
            triggerPagination(index: index, total: forwardCache.orderedIDs.count, section: .forwards, lastID: last) {
                actions?.onLoadMoreForwards()
            }
        case .reaction(let id) where section == .likes:
            guard let index = reactionCache.indexByID[id] else { return }
            let last = reactionCache.orderedIDs.last ?? ""
            triggerPagination(index: index, total: reactionCache.orderedIDs.count, section: .likes, lastID: last) {
                actions?.onLoadMoreReactions()
            }
        default: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] in self?.mediaRequests(for: $0) ?? [] }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }
}

private extension MomentDetailCollectionViewController {
    var readableCardWidth: CGFloat {
        max(1, min(currentContentWidth, ReadableWidth.feed))
    }

    func makeCollectionLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, env in
            guard let self else { return nil }
            let sections = currentSections
            guard sectionIndex < sections.count else { return nil }
            return makeSectionLayout(sections[sectionIndex], effectiveWidth: env.container.effectiveContentSize.width)
        }
    }

    func resolvedSideInset(effectiveWidth: CGFloat) -> CGFloat {
        let outerMargin = AppSpacing.l
        let column = max(1, min(effectiveWidth - outerMargin * 2, ReadableWidth.feed))
        return max(outerMargin, ((effectiveWidth - column) / 2).rounded(.down))
    }

    func makeSectionLayout(_ key: MomentDetailSectionKey, effectiveWidth: CGFloat) -> NSCollectionLayoutSection {
        let sideInset = resolvedSideInset(effectiveWidth: effectiveWidth)
        let estHeight: CGFloat = switch key {
        case .state: 180
        case .card: 260
        case .interactions: 110
        }
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1), heightDimension: .estimated(estHeight)
        )
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: itemSize, subitems: [NSCollectionLayoutItem(layoutSize: itemSize)]
        )
        let section = NSCollectionLayoutSection(group: group)
        let clearance = currentInput?.composerClearance ?? 0
        switch key {
        case .state:
            section.contentInsets = NSDirectionalEdgeInsets(
                top: AppSpacing.m, leading: sideInset, bottom: AppSpacing.l, trailing: sideInset
            )
        case .card:
            section.contentInsets = NSDirectionalEdgeInsets(
                top: AppSpacing.xs, leading: sideInset, bottom: AppSpacing.m, trailing: sideInset
            )
        case .interactions:
            section.supplementaryContentInsetsReference = .none
            section.interGroupSpacing = 0
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 12, leading: sideInset, bottom: AppSpacing.l + clearance, trailing: sideInset
            )
            let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: isA11y ? .estimated(52) : .absolute(46)
            )
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            header.pinToVisibleBounds = true
            section.boundarySupplementaryItems = [header]
        }
        return section
    }

    func configureDataSource() {
        let cardReg = UICollectionView.CellRegistration<UIKitDynamicCardCell, DynamicFeedResult.DynamicItem>(
            handler: { [weak self] cell, _, item in
                guard let self else { return }
                cell.configure(UIKitDynamicCardCell.Model(
                    item: item,
                    interactionStore: nil,
                    fallbackLikeState: (liked, likeCount),
                    followState: followState,
                    availableWidth: readableCardWidth,
                    expanded: true,
                    showsCardBackground: false,
                    usesFlushHorizontalInsets: true,
                    showsDetailMetaFooter: true,
                    actions: makeCardActions()
                ))
            }
        )
        let commentReg = UICollectionView.CellRegistration<UIKitCommentFeedCell, Int>(
            handler: { [weak self] cell, _, rpid in
                self?.configureCommentCell(cell, rpid: rpid)
            }
        )
        let skeletonReg = UICollectionView.CellRegistration<UIKitCommentSkeletonCell, Int> { cell, _, index in
            cell.configure(accessibilityLabel: index == 0 ? String(localized: "Loading comments") : nil)
        }
        let hostedReg = UICollectionView.CellRegistration<UICollectionViewCell, MomentDetailCellKey>(
            handler: { [weak self] cell, _, key in
                self?.configureHostedCell(cell, for: key)
            }
        )
        let headerReg = UICollectionView.SupplementaryRegistration<MomentDetailStickyHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] supplementaryView, _, _ in
            self?.configureStickyHeader(supplementaryView)
        }
        let ds = UICollectionViewDiffableDataSource<MomentDetailSectionKey, MomentDetailCellKey>(
            collectionView: collectionView
        ) { [weak self] collection, indexPath, key in
            guard let self else { return nil }
            switch key {
            case .card:
                return item.map { collection.dequeueConfiguredReusableCell(using: cardReg, for: indexPath, item: $0) }
            case .comment(let rpid):
                return collection.dequeueConfiguredReusableCell(using: commentReg, for: indexPath, item: rpid)
            case .commentSkeleton(let idx):
                return collection.dequeueConfiguredReusableCell(using: skeletonReg, for: indexPath, item: idx)
            default:
                return collection.dequeueConfiguredReusableCell(using: hostedReg, for: indexPath, item: key)
            }
        }
        ds.supplementaryViewProvider = { collection, _, indexPath in
            collection.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
        }
        dataSource = ds
    }

    func configureStickyHeader(_ headerView: MomentDetailStickyHeaderView) {
        guard let input = currentInput, let actions else { return }
        let effectiveW = max(
            1,
            collectionView.bounds.width - collectionView.safeAreaInsets.left - collectionView.safeAreaInsets.right
        )
        let hInset = resolvedSideInset(effectiveWidth: effectiveW)
        headerView.configure(
            fingerprint: input.headerFingerprint,
            horizontalInset: hInset,
            onSelectSection: actions.onSelectSection,
            onSelectCommentSort: actions.onSelectCommentSort
        )
    }

    func refreshVisibleStickyHeader() {
        guard let interactionsIndex = currentSections.firstIndex(of: .interactions) else { return }
        let path = IndexPath(item: 0, section: interactionsIndex)
        if let headerView = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader, at: path
        ) as? MomentDetailStickyHeaderView {
            configureStickyHeader(headerView)
        }
    }

    func configureCommentCell(_ cell: UIKitCommentFeedCell, rpid: Int) {
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        guard let comment = commentCache.byID[rpid], let actions else {
            cell.contentConfiguration = nil
            return
        }
        let divider = rpid != commentCache.orderedIDs.last
        cell.contentConfiguration = NativeCommentCellConfiguration(
            row: actions.makeCommentRow(comment),
            openURL: { [weak self] url in self?.hostEnvironment.openURL(url) },
            openProfile: actions.onOpenProfile,
            divider: divider, dividerInset: 48,
            topInset: rpid != commentCache.orderedIDs.first ? 11 : 0,
            bottomInset: divider ? 11 : 0
        )
    }

    func configureHostedCell(_ cell: UICollectionViewCell, for key: MomentDetailCellKey) {
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        if case .footer = key, case .comments = currentInput?.footerFingerprint, let actions {
            cell.contentConfiguration = NativeCommentChromeConfiguration(makeView: actions.makeCommentFooter)
            return
        }
        let content: AnyView? = switch key {
        case .state: actions?.makeStateView()
        case .comment: nil
        case .forward(let id): forwardCache.byID[id].flatMap { forward in
            makeDividedCellView(
                actions?.makeForwardRow(forward),
                showsTopSpacing: id != forwardCache.orderedIDs.first,
                showsBottomDivider: id != forwardCache.orderedIDs.last,
                verticalPadding: 9,
                dividerLeadingInset: 46
            )
        }
        case .reaction(let id): reactionCache.byID[id].flatMap { entry in
            makeDividedCellView(
                actions?.makeReactionRow(entry),
                showsTopSpacing: id != reactionCache.orderedIDs.first,
                showsBottomDivider: id != reactionCache.orderedIDs.last,
                verticalPadding: 9,
                dividerLeadingInset: 46
            )
        }
        case .reactionBanner: actions?.makeReactionBanner()
        case .footer: actions?.makeFooterView()
        case .card, .commentSkeleton: nil
        }
        guard let content else { cell.contentConfiguration = nil; return }
        let env = hostEnvironment
        let innerWidth = readableCardWidth
        let liveOpenURL = OpenURLAction { [weak self] url in
            guard let self else { return .systemAction }
            self.hostEnvironment.openURL(url)
            return .handled
        }
        let liveContentLinkContext: ContentLinkContext? = env.contentLinkContext.map { current in
            current.forwarded(
                isCurrent: { [weak self] in
                    self?.hostEnvironment.contentLinkContext?.isCurrent() ?? false
                },
                beforeNavigate: { [weak self] in
                    self?.hostEnvironment.contentLinkContext?.beforeNavigate()
                }
            )
        }
        cell.contentConfiguration = UIHostingConfiguration {
            content
                .environment(\.self, env)
                .environment(\.openURL, liveOpenURL)
                .environment(\.contentLinkContext, liveContentLinkContext)
                .rowCardColumnWidth(innerWidth)
        }.margins(.all, 0).background(.clear)
    }

    func makeDividedCellView(
        _ row: AnyView?,
        showsTopSpacing: Bool,
        showsBottomDivider: Bool,
        verticalPadding: CGFloat,
        dividerLeadingInset: CGFloat
    ) -> AnyView? {
        guard let row else { return nil }
        return AnyView(
            VStack(alignment: .leading, spacing: 0) {
                row
                    .padding(.top, showsTopSpacing ? verticalPadding : 0)
                if showsBottomDivider {
                    Divider()
                        .opacity(0.42)
                        .padding(.top, verticalPadding)
                        .padding(.leading, dividerLeadingInset)
                }
            }
        )
    }

    func makeCardActions() -> UIKitDynamicCardCell.Actions {
        UIKitDynamicCardCell.Actions(
            onOpenPost: nil,
            onOpenQuotedPost: { [weak self] qid in self?.actions?.onOpenPost(qid) },
            onOpenProfile: { [weak self] mid in self?.actions?.onOpenProfile(mid) },
            onOpenVideo: { [weak self] target in self?.actions?.onOpenVideo(target) },
            onOpenArticle: { [weak self] cvid in self?.actions?.onOpenArticle(cvid) },
            onOpenLiveRoom: { [weak self] roomID in self?.actions?.onOpenLiveRoom(roomID) },
            onOpenURL: { [weak self] url in self?.hostEnvironment.openURL(url) },
            onImageTap: { [weak self] preview in self?.actions?.onImageTap(preview) },
            onRepost: nil,
            onComment: nil,
            onLike: nil,
            onToggleFollow: { [weak self] in self?.actions?.onToggleFollow() }
        )
    }

    func performWithoutLayoutAnimations(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            body()
        }
        CATransaction.commit()
    }

    func measuredContentWidth() -> CGFloat {
        let boundsWidth = collectionView.bounds.width
        guard boundsWidth > 1 else { return 0 }
        let insetWidth = boundsWidth
            - collectionView.safeAreaInsets.left
            - collectionView.safeAreaInsets.right
        return max(1, min(insetWidth - AppSpacing.l * 2, ReadableWidth.feed))
    }

    func shouldResetCommentsToHeader(
        oldInput: MomentDetailSnapshotInput?,
        newInput: MomentDetailSnapshotInput,
        oldCommentIDs: [Int],
        newCommentIDs: [Int]
    ) -> Bool {
        guard let oldInput,
              oldInput.section == .comments,
              newInput.section == .comments,
              !oldCommentIDs.isEmpty else { return false }
        if oldInput.headerFingerprint.commentSort != newInput.headerFingerprint.commentSort {
            return true
        }
        if newCommentIDs.isEmpty { return newInput.skeletonCount > 0 }
        if oldCommentIDs == newCommentIDs { return false }
        if newCommentIDs.count > oldCommentIDs.count,
           newCommentIDs.prefix(oldCommentIDs.count).elementsEqual(oldCommentIDs) {
            return false
        }
        let oldSet = Set(oldCommentIDs)
        let newSet = Set(newCommentIDs)
        if newSet.isSubset(of: oldSet) || oldSet.isSubset(of: newSet) {
            let shared = oldSet.intersection(newSet)
            return oldCommentIDs.filter { shared.contains($0) } != newCommentIDs.filter { shared.contains($0) }
        }
        return true
    }

    func applySnapshot(
        reconfigureKeys: [MomentDetailCellKey] = [],
        reconfigureAll: Bool = false,
        resetCommentsToHeader: Bool = false,
        isInitialLayout: Bool = false
    ) {
        guard let dataSource, let input = currentInput else { return }
        let currentSnapshot = dataSource.snapshot()
        var snapshot = NSDiffableDataSourceSnapshot<MomentDetailSectionKey, MomentDetailCellKey>()
        if let item {
            snapshot.appendSections([.card, .interactions])
            snapshot.appendItems([.card(item.id)], toSection: .card)
            appendInteractionItems(for: input, to: &snapshot)
        } else {
            snapshot.appendSections([.state])
            snapshot.appendItems([.state], toSection: .state)
        }
        let existing = Set(currentSnapshot.itemIdentifiers)
        var hasReconfigureTargets = false
        if reconfigureAll {
            let targets = snapshot.itemIdentifiers.filter { existing.contains($0) }
            if !targets.isEmpty {
                snapshot.reconfigureItems(targets)
                hasReconfigureTargets = true
            }
        } else if !reconfigureKeys.isEmpty {
            let valid = Set(snapshot.itemIdentifiers)
            var seen: Set<MomentDetailCellKey> = []
            let targets = reconfigureKeys.filter {
                existing.contains($0) && valid.contains($0) && seen.insert($0).inserted
            }
            if !targets.isEmpty {
                snapshot.reconfigureItems(targets)
                hasReconfigureTargets = true
            }
        }
        if reconfigureAll {
            refreshVisibleStickyHeader()
        }
        if !hasReconfigureTargets,
           currentSnapshot.sectionIdentifiers == snapshot.sectionIdentifiers,
           currentSnapshot.itemIdentifiers == snapshot.itemIdentifiers {
            return
        }
        let shouldAnchorHeader = resetCommentsToHeader
            && !refreshControl.isRefreshing
            && !collectionView.isTracking
        performWithoutLayoutAnimations {
            if shouldAnchorHeader {
                anchorScrollToInteractionsHeaderIfScrolledPast()
            }
            currentSections = snapshot.sectionIdentifiers
            dataSource.apply(snapshot, animatingDifferences: false)
            if isInitialLayout {
                collectionView.layoutIfNeeded()
                let topOffset = -collectionView.adjustedContentInset.top
                if abs(collectionView.contentOffset.y - topOffset) > 0.5 {
                    collectionView.setContentOffset(CGPoint(x: 0, y: topOffset), animated: false)
                }
            } else if shouldAnchorHeader {
                collectionView.layoutIfNeeded()
                anchorScrollToInteractionsHeaderIfScrolledPast()
            }
        }
    }

    func unpinnedInteractionsMinY() -> CGFloat? {
        guard let item,
              let cardPath = dataSource?.indexPath(for: .card(item.id)),
              let cardAttrs = collectionView.layoutAttributesForItem(at: cardPath) else { return nil }
        return cardAttrs.frame.maxY + AppSpacing.s
    }

    func anchorScrollToInteractionsHeaderIfScrolledPast() {
        guard let minY = unpinnedInteractionsMinY() else { return }
        let targetY = minY - collectionView.adjustedContentInset.top
        if collectionView.contentOffset.y > targetY + 0.5 {
            collectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
        }
    }

    func appendInteractionItems(
        for input: MomentDetailSnapshotInput,
        to snapshot: inout NSDiffableDataSourceSnapshot<MomentDetailSectionKey, MomentDetailCellKey>
    ) {
        switch input.section {
        case .comments:
            if !commentCache.orderedIDs.isEmpty {
                snapshot.appendItems(commentCache.orderedIDs.map { .comment($0) }, toSection: .interactions)
            } else if input.skeletonCount > 0 {
                let skeletons = (0..<input.skeletonCount).map { MomentDetailCellKey.commentSkeleton($0) }
                snapshot.appendItems(skeletons, toSection: .interactions)
            }
        case .forwards:
            snapshot.appendItems(forwardCache.orderedIDs.map { .forward($0) }, toSection: .interactions)
        case .likes:
            snapshot.appendItems(reactionCache.orderedIDs.map { .reaction($0) }, toSection: .interactions)
            if input.showsReactionBanner { snapshot.appendItems([.reactionBanner], toSection: .interactions) }
        }
        if input.footerFingerprint != nil {
            snapshot.appendItems([.footer], toSection: .interactions)
        }
    }

    func computeReconfigureKeys(
        oldInput: MomentDetailSnapshotInput?, newInput: MomentDetailSnapshotInput,
        envChanged: Bool,
        oldEdges: SectionEdges
    ) -> [MomentDetailCellKey] {
        guard let oldInput else { return [] }
        if envChanged {
            return dataSource?.snapshot().itemIdentifiers ?? []
        }
        var keys: [MomentDetailCellKey] = []
        if oldInput.stateFingerprint != newInput.stateFingerprint { keys.append(.state) }
        if let card = newInput.cardFingerprint, oldInput.cardFingerprint != card { keys.append(.card(card.id)) }
        if oldInput.footerFingerprint != newInput.footerFingerprint { keys.append(.footer) }
        if oldInput.commentFingerprints != newInput.commentFingerprints {
            let oldComments = Dictionary(
                oldInput.commentFingerprints.map { ($0.rpid, $0) }, uniquingKeysWith: { first, _ in first }
            )
            for fingerprint in newInput.commentFingerprints where oldComments[fingerprint.rpid] != fingerprint {
                keys.append(.comment(fingerprint.rpid))
            }
        }
        if oldInput.section == newInput.section {
            keys.append(contentsOf: sectionBoundaryReconfigureKeys(section: newInput.section, oldEdges: oldEdges))
        }
        return keys
    }

    func sectionBoundaryReconfigureKeys(
        section: MomentDetailView.InteractionSection,
        oldEdges: SectionEdges
    ) -> [MomentDetailCellKey] {
        switch section {
        case .comments:
            return boundaryReconfigureKeys(
                old: oldEdges.comments,
                new: (commentCache.orderedIDs.first, commentCache.orderedIDs.last),
                cellKey: MomentDetailCellKey.comment
            )
        case .forwards:
            return boundaryReconfigureKeys(
                old: oldEdges.forwards,
                new: (forwardCache.orderedIDs.first, forwardCache.orderedIDs.last),
                cellKey: MomentDetailCellKey.forward
            )
        case .likes:
            return boundaryReconfigureKeys(
                old: oldEdges.reactions,
                new: (reactionCache.orderedIDs.first, reactionCache.orderedIDs.last),
                cellKey: MomentDetailCellKey.reaction
            )
        }
    }

    func boundaryReconfigureKeys<ID: Equatable>(
        old: (first: ID?, last: ID?),
        new: (first: ID?, last: ID?),
        cellKey: (ID) -> MomentDetailCellKey
    ) -> [MomentDetailCellKey] {
        var keys: [MomentDetailCellKey] = []
        if old.first != new.first {
            if let oldFirst = old.first { keys.append(cellKey(oldFirst)) }
            if let newFirst = new.first { keys.append(cellKey(newFirst)) }
        }
        if old.last != new.last {
            if let oldLast = old.last { keys.append(cellKey(oldLast)) }
            if let newLast = new.last { keys.append(cellKey(newLast)) }
        }
        return keys
    }

    func environmentsDiffer(_ lhs: EnvironmentValues, _ rhs: EnvironmentValues) -> Bool {
        lhs.colorScheme != rhs.colorScheme
            || lhs.dynamicTypeSize != rhs.dynamicTypeSize
            || lhs.horizontalSizeClass != rhs.horizontalSizeClass
            || lhs.appSurface != rhs.appSurface
            || lhs.layoutDirection != rhs.layoutDirection
            || lhs.accessibilityReduceMotion != rhs.accessibilityReduceMotion
            || lhs.accessibilityReduceTransparency != rhs.accessibilityReduceTransparency
            || lhs.contentLinkContext?.stateKey != rhs.contentLinkContext?.stateKey
    }

    func triggerPagination(
        index: Int, total: Int, section: MomentDetailView.InteractionSection, lastID: String, action: () -> Void
    ) {
        guard total > 0, index >= max(0, total - 4) else { return }
        let key = PaginationKey(section: section, count: total, lastID: lastID)
        guard lastPaginationKey != key else { return }
        lastPaginationKey = key
        action()
    }

    func scheduleScrollToInteractionsHeader(expectedSection: MomentDetailView.InteractionSection) {
        sectionScrollTask?.cancel()
        sectionScrollTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, self.currentInput?.section == expectedSection else { return }
            self.collectionView.layoutIfNeeded()
            guard let minY = self.unpinnedInteractionsMinY() else { return }
            let targetY = minY - self.collectionView.adjustedContentInset.top
            if self.collectionView.contentOffset.y > targetY + 0.5 {
                self.collectionView.setContentOffset(
                    CGPoint(x: 0, y: targetY),
                    animated: !UIAccessibility.isReduceMotionEnabled
                )
            }
        }
    }

    func syncBottomSafeAreaIfNeeded() {
        let naturalBottom = max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
        let desiredAdditional = max(0, externalBottomSafeAreaInset - naturalBottom)
        guard abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 else {
            pendingBottomSafeAreaSync = false
            return
        }
        if isViewLoaded, (collectionView.isDragging || collectionView.isDecelerating) {
            pendingBottomSafeAreaSync = true
            return
        }
        pendingBottomSafeAreaSync = false
        if hasAppliedInitialSnapshot, view.window != nil {
            additionalSafeAreaInsets.bottom = desiredAdditional
        } else {
            performWithoutLayoutAnimations {
                additionalSafeAreaInsets.bottom = desiredAdditional
            }
        }
    }

    func scheduleGeometryReconfigure() {
        geometryTask?.cancel()
        geometryTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.applySnapshot(reconfigureAll: true)
        }
    }

    func applyEnvironmentTraits(_ env: EnvironmentValues) {
        let style: UIUserInterfaceStyle = env.colorScheme == .dark ? .dark : .light
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    }

    func registerTraitObservers() {
        registerForTraitChanges([
            UITraitHorizontalSizeClass.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitDisplayScale.self,
        ]) { (self: MomentDetailCollectionViewController, _) in
            self.prefetchCoordinator.cancelAll()
            self.performWithoutLayoutAnimations {
                self.collectionView.collectionViewLayout.invalidateLayout()
            }
            self.scheduleGeometryReconfigure()
        }
    }

    @objc func handleRefreshControl() {
        guard let onRefresh = actions?.onRefresh else { refreshControl.endRefreshing(); return }
        refreshTask?.cancel()
        let token = UUID()
        activeRefreshToken = token
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await onRefresh()
            guard !Task.isCancelled, activeRefreshToken == token else { return }
            activeRefreshToken = nil
            refreshControl.endRefreshing()
        }
    }

    func mediaRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
        guard let key = dataSource?.itemIdentifier(for: indexPath) else { return [] }
        let scale = max(1, traitCollection.displayScale)
        switch key {
        case .card:
            guard let item else { return [] }
            return UIKitDynamicCardMediaExtractor.coverRequests(
                for: item,
                cardWidth: readableCardWidth,
                expanded: true,
                usesFlushHorizontalInsets: true,
                scale: scale
            )
        case .comment(let rpid):
            guard let comment = commentCache.byID[rpid] else { return [] }
            return UIKitCommentPrefetchExtractor.coverRequests(for: comment, scale: scale)
        case .forward(let id):
            guard let face = forwardCache.byID[id]?.user.face else { return [] }
            let req = UIKitCoverPipeline.avatarRequest(urlString: face, pointSize: 36, scale: scale)
            return req.url != nil ? [req] : []
        case .reaction(let id):
            guard let face = reactionCache.byID[id]?.item.face else { return [] }
            let req = UIKitCoverPipeline.avatarRequest(urlString: face, pointSize: 36, scale: scale)
            return req.url != nil ? [req] : []
        default: return []
        }
    }
}

import SwiftUI
import UIKit

struct UserSpaceFeedCollectionView: View {
    let mid: Int
    let viewModel: UserSpaceViewModel
    let headerIdentityKey: String
    let actions: UserSpaceFeedActions

    var body: some View {
        let presentation = CoverPresentationStore.shared.presentation
        let trigger = UserSpaceFeedTrigger(
            viewModel: viewModel,
            headerIdentityKey: headerIdentityKey,
            coverPresentation: presentation
        )
        UIKitCollectionHost(
            onRefresh: actions.onRefresh,
            makeController: { UserSpaceFeedCollectionViewController(mid: mid, viewModel: viewModel) },
            updateController: { controller in
                controller.update(mid: mid, viewModel: viewModel, trigger: trigger, actions: actions)
            }
        )
    }
}

@MainActor
private final class UserSpaceFeedCollectionViewController: UIKitBaseCollectionViewController,
    UICollectionViewDataSourcePrefetching {
    private struct PaginationKey: Hashable {
        let tab: UserSpaceTab
        let subMode, count: Int
        let lastID: String?
    }

    private struct WaterfallLayoutCacheKey: Hashable {
        let id: String
        let widthBucket: Int
        let sizeCategory: UIContentSizeCategory
    }

    private var mid: Int
    private var viewModel: UserSpaceViewModel
    private var trigger: UserSpaceFeedTrigger?
    private var actions: UserSpaceFeedActions?
    private var dataSource: UICollectionViewDiffableDataSource<UserSpaceSectionKey, UserSpaceCellKey>?
    private var currentSections: [UserSpaceSectionKey] = []
    private var currentSectionItems: [UserSpaceSectionKey: [UserSpaceCellKey]] = [:]
    private var videoEntries: [String: (UIKitGridVideoCell.Model, UserSpaceVideoAction)] = [:]
    private var lastVideoEntryWidth: CGFloat = 0
    private var activeIndexByID: [String: Int] = [:]
    private var bangumiByID: [Int: BangumiFollowResult.FollowedBangumi] = [:]
    private var favoriteByID: [Int: FavoriteFolderResult.FavoriteFolder] = [:]
    private var dynamicByID: [String: DynamicFeedResult.DynamicItem] = [:]
    private var dynamicSummaryByID: [String: DynamicsWaterfallSummary] = [:]
    private var waterfallFramesCache: [WaterfallLayoutCacheKey: DynamicsWaterfallMetrics.LayoutFrames] = [:]
    private var dynamicIndexByID: [String: Int] = [:]
    private var lastInlineTitleVisible = false
    private var isHeaderExpanded = false
    private var isUpdatingHeaderExpansion = false
    private var geometryTask: Task<Void, Never>?
    private weak var observedInteractionStore: MomentInteractionStore?
    private var likeObserverToken: UUID?

    override var layoutHorizontalInset: CGFloat {
        let width = isViewLoaded && collectionView.bounds.width > 1
            ? collectionView.bounds.width
            : FeedWidth.fullContainerSeed
        return FeedColumnPolicy.horizontalMargin(for: width)
    }

    init(mid: Int, viewModel: UserSpaceViewModel) {
        self.mid = mid
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var videoCols: Int { FeedColumnPolicy.columnCount(.videoGrid, availableWidth: currentContentWidth) }
    var videoColWidth: CGFloat { colWidth(for: videoCols) }
    var posterCols: Int { FeedColumnPolicy.pgcPosterColumnCount(availableWidth: currentContentWidth) }
    var posterColWidth: CGFloat { colWidth(for: posterCols) }
    var fullWidth: CGFloat { currentContentWidth + layoutHorizontalInset * 2 }
    var waterfallColumnWidth: CGFloat {
        let containerWidth = max(1, isViewLoaded && collectionView.bounds.width > 1 ? collectionView.bounds.width : fullWidth)
        let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        return DynamicsWaterfallCollectionLayout.columnWidth(
            for: containerWidth,
            isAccessibilityCategory: isA11y
        )
    }

    private func colWidth(for count: Int) -> CGFloat {
        FeedColumnPolicy.columnWidth(
            availableWidth: currentContentWidth, count: count, spacing: UIKitFeedLayoutMetrics.gridColumnSpacing
        )
    }

    override func makeCollectionLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self, sectionIndex < currentSections.count else { return nil }
            let effectiveWidth = environment.container.effectiveContentSize.width
            let margin = FeedColumnPolicy.horizontalMargin(for: effectiveWidth)
            let width = max(1, effectiveWidth - margin * 2)
            let isLast = sectionIndex == currentSections.count - 1
            return makeSectionLayout(
                currentSections[sectionIndex],
                effectiveWidth: effectiveWidth,
                contentWidth: width,
                horizontalInset: margin,
                traitCollection: environment.traitCollection,
                isLast: isLast
            )
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.prefetchDataSource = self
        configureDataSource()
        applySnapshot()
    }

    override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
        let oldGrid = FeedColumnPolicy.columnCount(.videoGrid, availableWidth: oldWidth)
        let oldPoster = FeedColumnPolicy.pgcPosterColumnCount(availableWidth: oldWidth)
        guard oldGrid != videoCols || oldPoster != posterCols || abs(newWidth - lastReconfiguredWidth) > 1.5 else {
            return
        }
        waterfallFramesCache.removeAll(keepingCapacity: true)
        prefetchCoordinator.cancelAll()
        collectionView.collectionViewLayout.invalidateLayout()
        scheduleGeometryReconfigure()
    }

    override func traitsDidChange() {
        waterfallFramesCache.removeAll(keepingCapacity: true)
        scheduleGeometryReconfigure()
    }
    override func tearDown() {
        if let token = likeObserverToken {
            observedInteractionStore?.removeLikeObserver(token)
            likeObserverToken = nil
        }
        observedInteractionStore = nil
        geometryTask?.cancel()
        geometryTask = nil
        super.tearDown()
    }

    func update(
        mid: Int, viewModel: UserSpaceViewModel, trigger newTrigger: UserSpaceFeedTrigger, actions: UserSpaceFeedActions
    ) {
        if self.mid != mid {
            isHeaderExpanded = false
        }
        self.mid = mid; self.viewModel = viewModel; self.actions = actions
        if observedInteractionStore !== actions.interactionStore {
            if let token = likeObserverToken {
                observedInteractionStore?.removeLikeObserver(token)
                likeObserverToken = nil
            }
            observedInteractionStore = actions.interactionStore
            likeObserverToken = actions.interactionStore.addLikeObserver { [weak self] changedID in
                guard let self else { return }
                for cell in self.collectionView.visibleCells {
                    if let card = cell as? UIKitDynamicWaterfallCardCell, card.displayedItemID == changedID {
                        card.refreshLikeStateFromStore()
                    }
                }
            }
        }
        let oldTrigger = trigger
        guard oldTrigger != newTrigger else { return }
        trigger = newTrigger
        rebuildCaches(previous: oldTrigger)
        let tabChanged = oldTrigger?.selectedTab != newTrigger.selectedTab
        let presentationChanged = oldTrigger != nil && oldTrigger?.coverPresentation != newTrigger.coverPresentation
        if tabChanged
            || oldTrigger?.showsArticles != newTrigger.showsArticles
            || oldTrigger?.dynamicFilter != newTrigger.dynamicFilter {
            resetPaginationGate()
            prefetchCoordinator.cancelAll()
        }
        if presentationChanged {
            prefetchCoordinator.cancelAll()
        }
        guard isViewLoaded else { return }
        let headerChanged = oldTrigger?.headerIdentityKey != newTrigger.headerIdentityKey
        applySnapshot(
            reconfigureHeader: headerChanged,
            reconfigureGrid: presentationChanged,
            reconfigureDynamicFilter: oldTrigger?.dynamicFilter != newTrigger.dynamicFilter,
            invalidateLayout: tabChanged || presentationChanged
        )
    }

    private func handleToggleHeaderExpanded() {
        guard let dataSource else { return }
        isHeaderExpanded.toggle()

        if let bioPath = dataSource.indexPath(for: .profileBio),
           let bioCell = collectionView.cellForItem(at: bioPath) as? UIKitUserSpaceBioCell {
            bioCell.setExpanded(isHeaderExpanded, animated: true)
        }

        let restingTop = restingTopContentOffsetY
        let savedOffset = collectionView.contentOffset
        let wasAtTop = abs(savedOffset.y - restingTop) < 8.0
        let targetX = savedOffset.x

        var snapshot = dataSource.snapshot()
        let hasMetadata = isHeaderExpanded && actions?.makeMetadataModel(layoutHorizontalInset) != nil
        let currentlyHasMetadata = snapshot.indexOfItem(.profileMetadata) != nil

        if hasMetadata && !currentlyHasMetadata {
            if snapshot.indexOfItem(.profileBio) != nil {
                snapshot.insertItems([.profileMetadata], afterItem: .profileBio)
            }
        } else if !hasMetadata && currentlyHasMetadata {
            snapshot.deleteItems([.profileMetadata])
        }

        currentSectionItems[.profileHeader] = snapshot.itemIdentifiers(inSection: .profileHeader)
        isUpdatingHeaderExpansion = true

        let pinOffset = {
            let currentTop = self.restingTopContentOffsetY
            let targetY = wasAtTop ? currentTop : savedOffset.y
            if abs(self.collectionView.contentOffset.y - targetY) > 0.5 {
                self.collectionView.setContentOffset(CGPoint(x: targetX, y: targetY), animated: false)
            }
        }

        let shouldAnimate = !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                UIView.performWithoutAnimation {
                    pinOffset()
                }
                self.isUpdatingHeaderExpansion = false
            }
        }
        UIView.performWithoutAnimation {
            pinOffset()
        }
    }

    override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
        switch dataSource?.itemIdentifier(for: indexPath) {
        case .video, .bangumi: true
        default: false
        }
    }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        shouldSelectItem(at: indexPath)
    }

    override func didSelectItem(at indexPath: IndexPath) {
        guard let actions, let key = dataSource?.itemIdentifier(for: indexPath) else { return }
        switch key {
        case .video(let itemID):
            switch videoEntries[itemID]?.1 {
            case .video(let target): if let target { actions.onSelectVideo(target) }
            case .article(let articleID): actions.onNavigate(.articleReader(articleID))
            case nil: break
            }
        case .bangumi(let seasonID): actions.onNavigate(.bangumiDetail(seasonID, zoom: .none))
        default: break
        }
    }

    override func willDisplayItem(at indexPath: IndexPath) {
        guard let key = dataSource?.itemIdentifier(for: indexPath) else { return }
        if case .video(let itemID) = key, viewModel.selectedTab == .video, let index = activeIndexByID[itemID] {
            let articles = viewModel.showsArticles
            guard articles ? viewModel.articlesHaveMore : viewModel.videosHaveMore else { return }
            let count = articles ? viewModel.userArticles.count : viewModel.userVideos.count
            let lastID = articles ? viewModel.userArticles.last.map { "a:\($0.id)" }
                : viewModel.userVideos.last.map { "v:\($0.aid)" }
            let pageKey = PaginationKey(tab: .video, subMode: articles ? 1 : 0, count: count, lastID: lastID)
            triggerNearEndPaginationIfNeeded(index: index, totalCount: count, key: pageKey) { [weak self] in
                Task { [weak self] in
                    guard let self else { return }
                    if articles { await self.viewModel.loadMoreArticles(mid: self.mid) } else {
                        await self.viewModel.loadMoreVideos(mid: self.mid)
                    }
                }
            }
        } else if case .dynamic(let itemID) = key, viewModel.selectedTab == .dynamic,
                  viewModel.dynamicsHasMore, let index = dynamicIndexByID[itemID] {
            let filtered = viewModel.filteredDynamics
            let count = filtered.count
            let lastID = filtered.last.map { DynamicsViewModel.stableItemID($0) }
            let filterMode = UserSpaceDynamicFilter.allCases.firstIndex(of: viewModel.dynamicFilter) ?? 0
            let pageKey = PaginationKey(tab: .dynamic, subMode: filterMode, count: count, lastID: lastID)
            triggerNearEndPaginationIfNeeded(index: index, totalCount: count, key: pageKey, thresholdOffset: 6) {
                Task { [weak self] in
                    guard let self else { return }
                    await self.viewModel.loadMoreDynamics(mid: self.mid)
                }
            }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isUpdatingHeaderExpansion else { return }
        let passed = scrollView.contentOffset.y + scrollView.adjustedContentInset.top > 88
        guard passed != lastInlineTitleVisible else { return }
        lastInlineTitleVisible = passed
        Task { @MainActor [weak self] in self?.actions?.onInlineTitleChange(passed) }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] in self?.coverRequests(for: $0) ?? [] }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }
}

private extension UserSpaceFeedCollectionViewController {
    struct CellRegistrations {
        let profileBio: UICollectionView.CellRegistration<UIKitUserSpaceBioCell, UIKitUserSpaceBioModel>
        let profileMetadata: UICollectionView.CellRegistration<UIKitUserSpaceMetadataCell, UIKitUserSpaceMetadataModel>
        let hosted: UICollectionView.CellRegistration<UICollectionViewCell, AnyView>
        let dynamicFilter: UICollectionView.CellRegistration<UserSpaceDynamicFilterCell, UserSpaceDynamicFilter>
        let paginationSpinner: UICollectionView.CellRegistration<UserSpacePaginationSpinnerCell, Void>
        let videoGrid: UICollectionView.CellRegistration<UIKitGridVideoCell, UIKitGridVideoCell.Model>
        let posterGrid: UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model>
        let dynamicCard: UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String>
        let skeleton: UICollectionView.CellRegistration<UIKitGridSkeletonCell, UserSpaceCellKey.SkeletonKind>
        let rowSkeleton: UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>
        let dynamicSkeleton: UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int>
    }

    var activePresentation: CoverPresentation {
        trigger?.coverPresentation ?? CoverPresentation(aspect: .current, display: .current)
    }

    func rebuildCaches(previous: UserSpaceFeedTrigger? = nil, forceAll: Bool = false) {
        let activeTrigger = trigger ?? UserSpaceFeedTrigger(
            viewModel: viewModel, headerIdentityKey: "", coverPresentation: activePresentation
        )
        let widthChanged = abs(lastVideoEntryWidth - videoColWidth) > 0.5
        if forceAll || widthChanged || activeTrigger.hasVideoEntriesDifference(from: previous) {
            videoEntries = activeTrigger.buildVideoEntries(viewModel: viewModel, colWidth: videoColWidth)
            lastVideoEntryWidth = videoColWidth
        }
        if forceAll || previous == nil
            || activeTrigger.videoRevision != previous?.videoRevision
            || activeTrigger.articleRevision != previous?.articleRevision
            || activeTrigger.showsArticles != previous?.showsArticles {
            let activeIDs = viewModel.showsArticles
                ? viewModel.userArticles.map { "a:\($0.id)" }
                : viewModel.userVideos.map { "v:\($0.aid)" }
            activeIndexByID = keyed(activeIDs.enumerated().map { ($0.element, $0.offset) })
        }
        if forceAll || previous == nil || activeTrigger.bangumiRevision != previous?.bangumiRevision {
            bangumiByID = keyed(viewModel.userBangumi.map { ($0.seasonId, $0) })
        }
        if forceAll || previous == nil || activeTrigger.favoriteRevision != previous?.favoriteRevision {
            favoriteByID = keyed(viewModel.userFavorites.map { ($0.id, $0) })
        }
        if forceAll || previous == nil
            || activeTrigger.dynamicRevision != previous?.dynamicRevision
            || activeTrigger.dynamicFilter != previous?.dynamicFilter {
            var map: [String: DynamicFeedResult.DynamicItem] = [:]
            var summaries: [String: DynamicsWaterfallSummary] = [:]
            for item in viewModel.userDynamics {
                let id = DynamicsViewModel.stableItemID(item)
                guard map[id] == nil else { continue }
                map[id] = item
                summaries[id] = dynamicSummaryByID[id] ?? DynamicsWaterfallSummary.extract(from: item)
            }
            let validIDs = Set(map.keys)
            waterfallFramesCache = waterfallFramesCache.filter { validIDs.contains($0.key.id) }
            dynamicByID = map
            dynamicSummaryByID = summaries
            let filteredIndices = viewModel.filteredDynamics.enumerated().map {
                (DynamicsViewModel.stableItemID($0.element), $0.offset)
            }
            dynamicIndexByID = keyed(filteredIndices)
        }
    }

    func keyed<K: Hashable, V>(_ pairs: [(K, V)]) -> [K: V] {
        Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    func configureDataSource() {
        let regs = makeCellRegistrations()
        dataSource = UICollectionViewDiffableDataSource<UserSpaceSectionKey, UserSpaceCellKey>(
            collectionView: collectionView
        ) { [weak self] collection, indexPath, key in
            self?.dequeueCell(in: collection, at: indexPath, for: key, regs: regs)
        }
    }

    func makeCellRegistrations() -> CellRegistrations {
        typealias GridSk = UICollectionView.CellRegistration<UIKitGridSkeletonCell, UserSpaceCellKey.SkeletonKind>
        let profileBio = UICollectionView.CellRegistration<UIKitUserSpaceBioCell, UIKitUserSpaceBioModel> {
            [weak self] cell, _, model in
            cell.configure(model: model, animated: false) { [weak self] in
                self?.handleToggleHeaderExpanded()
            }
        }
        let profileMetadata = UICollectionView.CellRegistration<UIKitUserSpaceMetadataCell, UIKitUserSpaceMetadataModel> {
            cell, _, model in
            cell.configure(model: model)
        }
        let hosted = UICollectionView.CellRegistration<UICollectionViewCell, AnyView> { cell, _, content in
            cell.backgroundColor = .clear
            cell.contentView.backgroundColor = .clear
            cell.contentConfiguration = UIHostingConfiguration { content }.margins(.all, 0).background(.clear)
        }
        let dynamicFilter = UICollectionView.CellRegistration<UserSpaceDynamicFilterCell, UserSpaceDynamicFilter> {
            [weak self] cell, _, selection in
            cell.configure(selection: selection) { [weak self] next in
                self?.actions?.onSelectDynamicFilter(next)
            }
        }
        let paginationSpinner = UICollectionView.CellRegistration<UserSpacePaginationSpinnerCell, Void> { cell, _, _ in
            cell.startAnimating()
        }
        let videoGrid = UICollectionView.CellRegistration<UIKitGridVideoCell, UIKitGridVideoCell.Model> {
            $0.configure($2) }
        let posterGrid = UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model> {
            $0.configure($2) }
        let dynamicCard = UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String> {
            [weak self] cell, _, id in
            guard let self,
                  let item = dynamicByID[id],
                  let summary = dynamicSummaryByID[id] else { return }
            let colWidth = waterfallColumnWidth
            let frames = resolvedWaterfallFrames(
                id: id,
                summary: summary,
                columnWidth: colWidth,
                traits: traitCollection
            )
            cell.configure(
                item: item,
                summary: summary,
                frames: frames,
                columnWidth: colWidth,
                interactionStore: actions?.interactionStore,
                actions: makeWaterfallActions(item: item, summary: summary)
            )
        }
        let skeleton = GridSk { [weak self] cell, indexPath, kind in
            self?.configureGridSkeleton(cell, isFirst: indexPath.item == 0, kind: kind)
        }
        let rowSkeleton = UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int> { [weak self] cell, _, index in
            guard let self else { return }
            let fav = String(localized: "Favorites")
            let label = index == 0 ? String(format: String(localized: "Loading %@"), fav) : nil
            cell.configure(
                style: .library, columnWidth: fullWidth,
                coverPresentation: activePresentation, accessibilityLabel: label
            )
        }
        let dynamicSkeleton = UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int> { cell, _, index in
            cell.configure(
                accessibilityLabel: index == 0 ? String(localized: "Loading moments") : nil
            )
        }
        return CellRegistrations(
            profileBio: profileBio,
            profileMetadata: profileMetadata,
            hosted: hosted, dynamicFilter: dynamicFilter, paginationSpinner: paginationSpinner,
            videoGrid: videoGrid, posterGrid: posterGrid, dynamicCard: dynamicCard,
            skeleton: skeleton, rowSkeleton: rowSkeleton, dynamicSkeleton: dynamicSkeleton
        )
    }

    func configureGridSkeleton(_ cell: UIKitGridSkeletonCell, isFirst: Bool, kind: UserSpaceCellKey.SkeletonKind) {
        if kind == .video {
            let label = isFirst ? String(format: String(localized: "Loading %@"), String(localized: "Videos")) : nil
            cell.configure(columnWidth: videoColWidth, coverPresentation: activePresentation, accessibilityLabel: label)
        } else if kind == .poster {
            let label = isFirst ? String(format: String(localized: "Loading %@"), String(localized: "Anime")) : nil
            cell.configurePoster(columnWidth: posterColWidth, accessibilityLabel: label)
        }
    }

    func dequeueCell(
        in collection: UICollectionView, at indexPath: IndexPath, for key: UserSpaceCellKey, regs: CellRegistrations
    ) -> UICollectionViewCell? {
        switch key {
        case .profileBio:
            guard let model = actions?.makeBioModel(layoutHorizontalInset, isHeaderExpanded) else { return nil }
            return collection.dequeueConfiguredReusableCell(using: regs.profileBio, for: indexPath, item: model)
        case .profileMetadata:
            guard let model = actions?.makeMetadataModel(layoutHorizontalInset) else { return nil }
            return collection.dequeueConfiguredReusableCell(using: regs.profileMetadata, for: indexPath, item: model)
        case .video(let id):
            guard let model = videoEntries[id]?.0 else { return nil }
            return collection.dequeueConfiguredReusableCell(using: regs.videoGrid, for: indexPath, item: model)
        case .bangumi(let id):
            guard let season = bangumiByID[id] else { return nil }
            return collection.dequeueConfiguredReusableCell(
                using: regs.posterGrid, for: indexPath, item: makePosterModel(season)
            )
        case .dynamic(let id):
            guard dynamicByID[id] != nil else { return nil }
            return collection.dequeueConfiguredReusableCell(
                using: regs.dynamicCard, for: indexPath, item: id
            )
        case .dynamicFilter:
            return collection.dequeueConfiguredReusableCell(
                using: regs.dynamicFilter, for: indexPath, item: viewModel.dynamicFilter
            )
        case .paginationSpinner:
            return collection.dequeueConfiguredReusableCell(
                using: regs.paginationSpinner, for: indexPath, item: ()
            )
        case .skeleton(let kind, let index):
            return dequeueSkeletonCell(in: collection, at: indexPath, kind: kind, index: index, regs: regs)
        default:
            guard let view = hostedView(for: key) else { return nil }
            return collection.dequeueConfiguredReusableCell(using: regs.hosted, for: indexPath, item: view)
        }
    }

    func dequeueSkeletonCell(
        in collection: UICollectionView, at indexPath: IndexPath,
        kind: UserSpaceCellKey.SkeletonKind, index: Int, regs: CellRegistrations
    ) -> UICollectionViewCell {
        switch kind {
        case .row: return collection.dequeueConfiguredReusableCell(using: regs.rowSkeleton, for: indexPath, item: index)
        case .dynamic:
            return collection.dequeueConfiguredReusableCell(using: regs.dynamicSkeleton, for: indexPath, item: index)
        case .video, .poster:
            return collection.dequeueConfiguredReusableCell(using: regs.skeleton, for: indexPath, item: kind)
        }
    }

    func makePosterModel(_ season: BangumiFollowResult.FollowedBangumi) -> UIKitPosterCardCell.Model {
        let meta = [season.progressText, season.newEpShow]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return UIKitPosterCardCell.Model(
            title: season.title ?? "", meta: meta, coverURL: season.cover ?? "", badge: nil,
            cardWidth: posterColWidth, displayMode: .fill, requestsServerCrop: true, titleRole: .cardTitle
        )
    }

    func resolvedWaterfallFrames(
        id: String,
        summary: DynamicsWaterfallSummary,
        columnWidth: CGFloat,
        traits: UITraitCollection
    ) -> DynamicsWaterfallMetrics.LayoutFrames {
        let widthBucket = Int((columnWidth * 2).rounded())
        let sizeCategory = traits.preferredContentSizeCategory
        let key = WaterfallLayoutCacheKey(
            id: id,
            widthBucket: widthBucket,
            sizeCategory: sizeCategory
        )
        if let cached = waterfallFramesCache[key] {
            return cached
        }
        if let prewarmed = DynamicsWaterfallPrewarmCache.frames(
            for: id,
            widthBucket: widthBucket,
            sizeCategory: sizeCategory
        ) {
            waterfallFramesCache[key] = prewarmed
            return prewarmed
        }
        let computed = DynamicsWaterfallMetrics.computeLayout(
            summary: summary,
            columnWidth: columnWidth,
            traits: traits
        )
        waterfallFramesCache[key] = computed
        return computed
    }

    func makeWaterfallActions(
        item: DynamicFeedResult.DynamicItem,
        summary: DynamicsWaterfallSummary
    ) -> UIKitDynamicWaterfallCardCell.Actions {
        let openPost: (() -> Void)? = summary.postID.map { postID in
            { [weak self] in
                guard let self else { return }
                MomentDetailSeedCache.seed(item, likeState: actions?.interactionStore.likeState(for: item))
                actions?.onNavigate(.momentDetail(postID))
            }
        }
        let directMediaPlay: (() -> Void)? = switch summary.primaryTarget {
        case .video(let target):
            { [weak self] in self?.actions?.onSelectVideo(target) }
        case .liveRoom(let roomID):
            { [weak self] in self?.actions?.onNavigate(.liveRoom(roomID)) }
        case .article(let cvid):
            { [weak self] in self?.actions?.onNavigate(.articleReader(cvid)) }
        case .url(let url):
            { [weak self] in self?.actions?.onOpenURL(url) }
        case .post:
            nil
        }
        let cardTap: () -> Void = { [weak self] in
            guard let self else { return }
            if let postID = summary.postID {
                MomentDetailSeedCache.seed(item, likeState: actions?.interactionStore.likeState(for: item))
                actions?.onNavigate(.momentDetail(postID))
            } else if let directMediaPlay {
                directMediaPlay()
            } else {
                actions?.onCommentDynamic(item)
            }
        }
        let openProfile: ((Int) -> Void)? = if let authorMID = summary.authorMID, authorMID != mid {
            { [weak self] profileMid in
                guard let self, profileMid != self.mid else { return }
                if let author = item.modules?.moduleAuthor, author.mid == profileMid {
                    UserSpaceSeedCache.seedProfile(mid: profileMid, name: author.name, face: author.face)
                }
                self.actions?.onNavigate(.userSpace(profileMid))
            }
        } else {
            nil
        }
        let copyLink: (() -> Void)? = summary.postID.flatMap { MomentDetailViewModel.shareURL(for: $0) }.map { url in
            {
                UIPasteboard.general.string = url.absoluteString
                AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
            }
        }
        let deleteAction: (() -> Void)? = (actions?.isOwnProfile == true && summary.postID != nil)
            ? { [weak self] in self?.actions?.onDeleteDynamic(item) }
            : nil

        return UIKitDynamicWaterfallCardCell.Actions(
            onCardTap: cardTap,
            onDirectMediaPlay: directMediaPlay,
            onOpenPost: openPost,
            onOpenProfile: openProfile,
            onRepost: { [weak self] in self?.actions?.onRepostDynamic(item) },
            onLike: { [weak self] in
                guard let self, let store = self.actions?.interactionStore else { return }
                Task { await store.toggleLike(for: item) }
            },
            onCopyLink: copyLink,
            onDelete: deleteAction
        )
    }

    func hostedView(for key: UserSpaceCellKey) -> AnyView? {
        guard let actions else { return nil }
        switch key {
        case .profileIdentity: return actions.makeProfileIdentity(layoutHorizontalInset)
        case .profileStatsAndTabs: return actions.makeProfileStatsAndTabs(layoutHorizontalInset)
        case .submissionFilter: return actions.makeSubmissionFilter()
        case .shelfHeader(let kind): return actions.makeShelfHeader(kind)
        case .favoriteFolder(let id, let div):
            return favoriteByID[id].map { actions.makeFavoriteRow($0, fullWidth, div) }
        case .feedback(let kind): return actions.makeFeedbackView(kind)
        default: return nil
        }
    }

    func makeSectionLayout(
        _ key: UserSpaceSectionKey,
        effectiveWidth: CGFloat,
        contentWidth: CGFloat,
        horizontalInset hInset: CGFloat,
        traitCollection: UITraitCollection,
        isLast: Bool
    ) -> NSCollectionLayoutSection {
        let bottom = isLast ? UIKitFeedLayoutMetrics.bottomInset : 0
        switch key {
        case .profileHeader: return layoutSection(est: 64, insetH: 0, bottom: AppSpacing.m, spacing: 0)
        case .submissionFilter: return layoutSection(est: 44, insetH: hInset, bottom: AppSpacing.s)
        case .dynamicFilter:
            let side = DynamicsWaterfallCollectionLayout.horizontalInset
            return layoutSection(est: 40, insetH: side, trailingH: side, bottom: AppSpacing.xs)
        case .shelfHeader: return layoutSection(est: 44, insetH: hInset, top: AppSpacing.xs, bottom: AppSpacing.xs)
        case .shelfVideos, .videoGrid:
            let count = max(1, FeedColumnPolicy.columnCount(.videoGrid, availableWidth: contentWidth))
            let est = activePresentation.height(forWidth: max(1, videoColWidth)) + 68
            return layoutSection(
                count: count, est: max(80, est), insetH: hInset,
                bottom: key == .shelfVideos ? AppSpacing.section : bottom, spacing: UIKitFeedLayoutMetrics.gridRowSpacing
            )
        case .posterGrid:
            let count = max(1, FeedColumnPolicy.pgcPosterColumnCount(availableWidth: contentWidth))
            let est = max(80, (max(1, posterColWidth) * 4 / 3).rounded() + 58)
            return layoutSection(
                count: count, est: est, insetH: hInset, bottom: bottom, spacing: UIKitFeedLayoutMetrics.gridRowSpacing
            )
        case .shelfMoments:
            return makeDynamicWaterfallSection(
                for: key,
                effectiveWidth: effectiveWidth,
                traitCollection: traitCollection,
                top: 0,
                bottom: AppSpacing.section
            )
        case .shelfFavorites: return layoutSection(est: 180, insetH: 0, bottom: bottom)
        case .favoriteList:
            return layoutSection(est: 180, insetH: 0, top: 0, bottom: bottom, spacing: 0)
        case .dynamicWaterfall:
            return makeDynamicWaterfallSection(
                for: key,
                effectiveWidth: effectiveWidth,
                traitCollection: traitCollection,
                top: AppSpacing.xs,
                bottom: bottom
            )
        case .footer: return layoutSection(est: 80, insetH: hInset, top: AppSpacing.s, bottom: bottom)
        }
    }

    func makeDynamicWaterfallSection(
        for sectionKey: UserSpaceSectionKey,
        effectiveWidth: CGFloat,
        traitCollection: UITraitCollection,
        top: CGFloat,
        bottom: CGFloat
    ) -> NSCollectionLayoutSection {
        let hInset = DynamicsWaterfallCollectionLayout.horizontalInset
        let colSpacing = DynamicsWaterfallCollectionLayout.columnSpacing
        let rowSpacing = DynamicsWaterfallCollectionLayout.rowSpacing
        let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let cols = DynamicsWaterfallCollectionLayout.columnCount(
            for: effectiveWidth,
            isAccessibilityCategory: isA11y
        )
        let colWidth = DynamicsWaterfallCollectionLayout.columnWidth(
            for: effectiveWidth,
            isAccessibilityCategory: isA11y
        )
        let keys = currentSectionItems[sectionKey] ?? []
        let skeletonHeights: [CGFloat] = [212, 258, 236, 198, 250, 224]

        var colHeights = Array(repeating: CGFloat(0), count: max(1, cols))
        var customItems: [NSCollectionLayoutGroupCustomItem] = []
        customItems.reserveCapacity(keys.count)

        for key in keys {
            let targetCol = colHeights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
            let x = CGFloat(targetCol) * (colWidth + colSpacing)
            let y = colHeights[targetCol]
            let height: CGFloat
            switch key {
            case .dynamic(let id):
                if let summary = dynamicSummaryByID[id] {
                    height = resolvedWaterfallFrames(
                        id: id,
                        summary: summary,
                        columnWidth: colWidth,
                        traits: traitCollection
                    ).totalHeight
                } else {
                    height = 220
                }
            case .skeleton(.dynamic, let index):
                height = skeletonHeights[index % skeletonHeights.count]
            default:
                height = 220
            }
            customItems.append(
                NSCollectionLayoutGroupCustomItem(
                    frame: CGRect(x: x, y: y, width: colWidth, height: height)
                )
            )
            colHeights[targetCol] = y + height + rowSpacing
        }

        let totalHeight = max(1, (colHeights.max() ?? rowSpacing) - rowSpacing)
        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .absolute(totalHeight)
        )
        let group = NSCollectionLayoutGroup.custom(layoutSize: groupSize) { _ in customItems }
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = NSDirectionalEdgeInsets(
            top: top, leading: hInset, bottom: bottom, trailing: hInset
        )
        return section
    }
    func layoutSection(
        count: Int = 1, est: CGFloat, insetH: CGFloat, trailingH: CGFloat? = nil,
        top: CGFloat = 0, bottom: CGFloat = 0, spacing: CGFloat = 0
    ) -> NSCollectionLayoutSection {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0 / CGFloat(count)), heightDimension: .estimated(est)
        )
        let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(est))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = count == 1
            ? NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            : NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: count)
        if count > 1 { group.interItemSpacing = .fixed(UIKitFeedLayoutMetrics.gridColumnSpacing) }
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing
        section.contentInsets = NSDirectionalEdgeInsets(
            top: top, leading: insetH, bottom: bottom, trailing: trailingH ?? insetH
        )
        return section
    }

    func applySnapshot(
        reconfigureHeader: Bool = false,
        reconfigureGrid: Bool = false,
        reconfigureDynamicFilter: Bool = false,
        reconfigureAll: Bool = false,
        invalidateLayout: Bool = false
    ) {
        guard let dataSource else { return }
        var snapshot = NSDiffableDataSourceSnapshot<UserSpaceSectionKey, UserSpaceCellKey>()
        var headerKeys: [UserSpaceCellKey] = [.profileIdentity, .profileBio]
        if isHeaderExpanded, actions?.makeMetadataModel(layoutHorizontalInset) != nil {
            headerKeys.append(.profileMetadata)
        }
        headerKeys.append(.profileStatsAndTabs)
        snapshot.appendSections([.profileHeader])
        snapshot.appendItems(headerKeys, toSection: .profileHeader)
        let activeTrigger = trigger ?? UserSpaceFeedTrigger(
            viewModel: viewModel, headerIdentityKey: "", coverPresentation: activePresentation
        )
        var seen = Set(snapshot.itemIdentifiers)
        var sectionItems: [UserSpaceSectionKey: [UserSpaceCellKey]] = [.profileHeader: headerKeys]
        for (section, keys) in activeTrigger.buildSections(
            viewModel: viewModel, videoCols: videoCols, posterCols: posterCols
        ) {
            let unique = keys.filter { seen.insert($0).inserted }
            guard !unique.isEmpty else { continue }
            snapshot.appendSections([section])
            snapshot.appendItems(unique, toSection: section)
            sectionItems[section] = unique
        }
        let hasCustomGroup = sectionItems[.shelfMoments] != nil || sectionItems[.dynamicWaterfall] != nil
        let customGroupChanged = currentSectionItems[.shelfMoments] != sectionItems[.shelfMoments]
            || currentSectionItems[.dynamicWaterfall] != sectionItems[.dynamicWaterfall]
        let useReloadData = customGroupChanged || (reconfigureAll && hasCustomGroup)
        if !useReloadData {
            if reconfigureAll {
                snapshot.reconfigureItems(snapshot.itemIdentifiers)
            } else {
                var targets: [UserSpaceCellKey] = reconfigureHeader ? headerKeys : []
                if reconfigureDynamicFilter, snapshot.indexOfItem(.dynamicFilter) != nil {
                    targets.append(.dynamicFilter)
                }
                if reconfigureGrid {
                    targets.append(contentsOf: snapshot.itemIdentifiers.filter {
                        if case .video = $0 { return true }
                        if case .skeleton(let kind, _) = $0 { return kind == .video || kind == .poster }
                        return false
                    })
                }
                if !targets.isEmpty { snapshot.reconfigureItems(targets) }
            }
        }
        currentSections = snapshot.sectionIdentifiers
        currentSectionItems = sectionItems
        lastReconfiguredWidth = currentContentWidth
        if useReloadData {
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        if invalidateLayout {
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    func scheduleGeometryReconfigure() {
        geometryTask?.cancel()
        geometryTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            rebuildCaches(forceAll: true)
            applySnapshot(reconfigureAll: true)
        }
    }

    func coverRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
        guard let key = dataSource?.itemIdentifier(for: indexPath) else { return [] }
        let scale = traitCollection.displayScale
        switch key {
        case .video(let itemID):
            guard let model = videoEntries[itemID]?.0 else { return [] }
            let box = activePresentation.size(width: max(1, videoColWidth))
            return [UIKitCoverPipeline.request(
                sources: model.sources, drawnBox: box, presentation: activePresentation, scale: scale
            )]
        case .bangumi(let seasonID):
            guard let season = bangumiByID[seasonID] else { return [] }
            let width = max(1, posterColWidth)
            let box = CGSize(width: width, height: (width * 4 / 3).rounded())
            return [UIKitCoverPipeline.request(
                urlString: season.cover ?? "", drawnBox: box, displayMode: .fill, requestsServerCrop: true, scale: scale
            )]
        case .dynamic(let itemID):
            guard let summary = dynamicSummaryByID[itemID] else { return [] }
            let colWidth = waterfallColumnWidth
            var requests: [UIKitCoverPipeline.CoverRequest] = []
            if let coverURL = summary.coverURL {
                let frames = resolvedWaterfallFrames(
                    id: itemID,
                    summary: summary,
                    columnWidth: colWidth,
                    traits: traitCollection
                )
                requests.append(UIKitCoverPipeline.request(
                    urlString: coverURL,
                    drawnBox: frames.coverFrame.size,
                    displayMode: .fill,
                    requestsServerCrop: true,
                    scale: max(1, scale)
                ))
            }
            if let face = summary.authorFace {
                requests.append(UIKitCoverPipeline.avatarRequest(
                    urlString: face,
                    pointSize: DynamicsWaterfallMetrics.avatarSize,
                    scale: max(1, scale)
                ))
            }
            return requests
        default: return []
        }
    }
}

@MainActor
private final class UserSpaceDynamicFilterCell: UICollectionViewCell {
    private let menuButton = UIButton(type: .system)
    private var heightConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        menuButton.translatesAutoresizingMaskIntoConstraints = false
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.contentHorizontalAlignment = .leading
        contentView.addSubview(menuButton)
        heightConstraint = menuButton.heightAnchor.constraint(equalToConstant: 36)
        heightConstraint.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            menuButton.topAnchor.constraint(equalTo: contentView.topAnchor),
            menuButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            menuButton.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
            menuButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            heightConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(selection: UserSpaceDynamicFilter, onSelect: @escaping (UserSpaceDynamicFilter) -> Void) {
        let isFiltered = selection != .all
        let font = UIKitFeedFont.systemFont(
            textStyle: .footnote,
            weight: isFiltered ? .semibold : .medium,
            traitCollection: traitCollection
        )
        var config = UIButton.Configuration.plain()
        config.attributedTitle = AttributedString(selection.title, attributes: AttributeContainer([.font: font]))
        config.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 5
        config.baseForegroundColor = isFiltered ? UIColor.biliAccent : .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 8)
        menuButton.configuration = config
        menuButton.menu = UIMenu(children: UserSpaceDynamicFilter.allCases.map { filter in
            UIAction(
                title: filter.title,
                state: filter == selection ? .on : .off
            ) { _ in
                guard filter != selection else { return }
                onSelect(filter)
            }
        })
        heightConstraint.constant = max(36, ceil(font.lineHeight) + 14)
    }
}

@MainActor
private final class UserSpacePaginationSpinnerCell: UICollectionViewCell {
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = false
        contentView.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: contentView.topAnchor, constant: AppSpacing.l),
            spinner.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.l),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        spinner.startAnimating()
    }

    func startAnimating() {
        spinner.startAnimating()
    }
}

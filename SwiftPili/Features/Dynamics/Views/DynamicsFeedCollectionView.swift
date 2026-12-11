import SwiftUI
import UIKit

struct DynamicsPeopleHeaderState: Equatable {
    let people: [DynamicFollowingPerson]
    let selectedMID: Int?
    let selectedPerson: DynamicFollowingPerson?
    let viewingPersonName: String?
    let isLoading, hasLoaded, hasMore: Bool
    let failure: String?
    let usesAccessibilityLayout: Bool
}

enum DynamicsEmptyFeedbackState: Equatable, Hashable, Sendable {
    case none, signIn
    case error(String)
    case empty(DynamicFeedSelection)
}

struct DynamicsItemFingerprint: Equatable {
    let stableID: String
    let likeCount, commentCount, forwardCount: Int?
    let liked: Bool?

    init(_ item: DynamicFeedResult.DynamicItem) {
        stableID = DynamicsViewModel.stableItemID(item)
        let stat = item.modules?.moduleStat
        likeCount = stat?.like?.count
        liked = stat?.like?.status
        commentCount = stat?.comment?.count
        forwardCount = stat?.forward?.count
    }
}

struct DynamicsFeedCollectionActions {
    let onRefresh: @MainActor () async -> Bool
    let onNearEndAppear: () -> Void
    let onOpenPost: (String) -> Void
    let onOpenProfile: (Int) -> Void
    let onOpenVideo: (VideoRouteTarget) -> Void
    let onOpenArticle: (Int) -> Void
    let onOpenLiveRoom: (Int) -> Void
    let onImageTap: (ImagePreviewItem) -> Void
    let onRepost: (DynamicFeedResult.DynamicItem) -> Void
    let onComment: (DynamicFeedResult.DynamicItem) -> Void
    let onLike: (DynamicFeedResult.DynamicItem) -> Void
    let peopleHeaderActions: UIKitDynamicsPeopleHeaderActions
    let makeFeedbackView: (DynamicsEmptyFeedbackState) -> AnyView
}

struct DynamicsFeedCollectionView: View {
    let items: [DynamicFeedResult.DynamicItem]
    var fingerprints: [DynamicsItemFingerprint]? = nil
    var itemsRevision: UInt64? = nil
    let interactionStore: MomentInteractionStore
    let peopleHeader: DynamicsPeopleHeaderState?
    let inlineFeedback: DynamicsEmptyFeedbackState
    let placeholderCount: Int
    let showsPaginationSpinner: Bool
    let isActive: Bool
    let isDynamicsTabSelected: Bool
    let scrollToTopTick: Int
    let actions: DynamicsFeedCollectionActions

    @Environment(\.openURL) private var openURL

    var body: some View {
        let resolvedFingerprints = fingerprints ?? items.map(DynamicsItemFingerprint.init)
        UIKitCollectionHost(
            isActive: isActive,
            isTabSelected: isDynamicsTabSelected,
            scrollToTopTick: scrollToTopTick,
            onRefresh: actions.onRefresh,
            makeController: { DynamicsFeedCollectionViewController() },
            updateController: { controller in
                controller.update(view: self, fingerprints: resolvedFingerprints, onOpenURL: { openURL($0) })
            }
        )
    }
}

private enum DynamicsSectionKey: String, Hashable, Sendable {
    case peopleHeader, items, skeletons, feedback, footer
}

private enum DynamicsCellKey: Hashable, Sendable {
    case peopleHeader
    case item(String)
    case skeleton(Int)
    case feedback(DynamicsEmptyFeedbackState)
    case footerSpinner
}

@MainActor
private final class DynamicsLoadingFooterCell: UICollectionViewCell {
    private let indicator = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.hidesWhenStopped = false
        contentView.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure() { if !indicator.isAnimating { indicator.startAnimating() } }
    override func prepareForReuse() { super.prepareForReuse(); indicator.stopAnimating() }
}

@MainActor
private final class DynamicsFeedCollectionViewController: UIKitBaseCollectionViewController,
    UICollectionViewDataSourcePrefetching {
    private struct PaginationKey: Hashable {
        let count: Int
        let lastID: String?
    }

    private struct LayoutCacheKey: Hashable {
        let id: String
        let widthBucket: Int
        let sizeCategory: UIContentSizeCategory
    }

    private let waterfallLayout = DynamicsWaterfallCollectionLayout()
    private var dataSource: UICollectionViewDiffableDataSource<DynamicsSectionKey, DynamicsCellKey>?
    private var currentSections: [DynamicsSectionKey] = []
    private var items: [DynamicFeedResult.DynamicItem] = []
    private var fingerprints: [DynamicsItemFingerprint] = []
    private var lastItemsRevision: UInt64?
    private var fingerprintByID: [String: DynamicsItemFingerprint] = [:]
    private var itemByID: [String: DynamicFeedResult.DynamicItem] = [:]
    private var summaryByID: [String: DynamicsWaterfallSummary] = [:]
    private var framesCache: [LayoutCacheKey: DynamicsWaterfallMetrics.LayoutFrames] = [:]
    private var itemIndexByID: [String: Int] = [:]
    private var orderedItemIDs: [String] = []
    private var interactionStore: MomentInteractionStore?
    private var likeObserverToken: UUID?
    private var peopleHeader: DynamicsPeopleHeaderState?
    private var inlineFeedback: DynamicsEmptyFeedbackState = .none
    private var placeholderCount = 0
    private var showsPaginationSpinner = false
    private var onOpenURL: ((URL) -> Void)?
    private var actions: DynamicsFeedCollectionActions?

    override var layoutHorizontalInset: CGFloat { DynamicsWaterfallCollectionLayout.horizontalInset }
    override var allowsSelectionHighlight: Bool { false }

    override func makeCollectionLayout() -> UICollectionViewLayout {
        waterfallLayout.provider = DynamicsWaterfallCollectionLayout.MetricsProvider(
            sectionIdentifier: { [weak self] section in
                guard let self, section < currentSections.count else { return nil }
                return currentSections[section].rawValue
            },
            peopleHeaderHeight: { [weak self] in
                guard let self, let state = self.peopleHeader else { return 0 }
                return DynamicsFollowingRailMetrics.headerHeight(
                    hasViewingBanner: state.viewingPersonName != nil,
                    usesAccessibilityLayout: state.usesAccessibilityLayout,
                    traitCollection: self.traitCollection
                )
            },
            itemHeight: { [weak self] indexPath, columnWidth in
                guard let self else { return 220 }
                guard let cellKey = dataSource?.itemIdentifier(for: indexPath),
                      case .item(let id) = cellKey,
                      let summary = summaryByID[id] else {
                    return 220
                }
                return resolvedFrames(id: id, summary: summary, columnWidth: columnWidth).totalHeight
            },
            skeletonHeight: { index, _ in
                let heights: [CGFloat] = [212, 258, 236, 198, 250, 224]
                return heights[index % heights.count]
            }
        )
        return waterfallLayout
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.prefetchDataSource = self
        DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
        configureDataSource()
        applySnapshot()
    }

    override func tearDown() {
        if let token = likeObserverToken {
            interactionStore?.removeLikeObserver(token)
            likeObserverToken = nil
        }
        super.tearDown()
    }

    override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
        guard abs(newWidth - lastReconfiguredWidth) > 0.5 else { return }
        prefetchCoordinator.cancelAll()
        lastReconfiguredWidth = newWidth
        DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
        waterfallLayout.invalidateLayout()
    }

    override func traitsDidChange() {
        framesCache.removeAll(keepingCapacity: true)
        DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
        if peopleHeader != nil {
            applySnapshot(reconfigureKeys: [.peopleHeader])
        }
        waterfallLayout.invalidateLayout()
    }

    override func shouldSelectItem(at indexPath: IndexPath) -> Bool { false }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(
        _ collectionView: UICollectionView, shouldHighlightItemAtIndexPath indexPath: IndexPath
    ) -> Bool { false }

    override func willDisplayItem(at indexPath: IndexPath) {
        guard isHostActive,
              let cellKey = dataSource?.itemIdentifier(for: indexPath),
              case .item(let id) = cellKey,
              let index = itemIndexByID[id] else { return }
        if items.count >= 8,
           !collectionView.isDragging,
           !collectionView.isDecelerating,
           collectionView.contentOffset.y <= restingTopContentOffsetY + 24 {
            return
        }
        let key = PaginationKey(count: items.count, lastID: orderedItemIDs.last)
        triggerNearEndPaginationIfNeeded(
            index: index, totalCount: items.count, key: key, thresholdOffset: 4,
            action: { [weak self] in self?.actions?.onNearEndAppear() }
        )
    }

    func update(
        view: DynamicsFeedCollectionView,
        fingerprints newFingerprints: [DynamicsItemFingerprint],
        onOpenURL newOpenURL: @escaping (URL) -> Void
    ) {
        actions = view.actions
        onOpenURL = newOpenURL
        if interactionStore !== view.interactionStore {
            if let token = likeObserverToken {
                interactionStore?.removeLikeObserver(token)
                likeObserverToken = nil
            }
            interactionStore = view.interactionStore
            likeObserverToken = view.interactionStore.addLikeObserver { [weak self] changedID in
                guard let self else { return }
                for cell in self.collectionView.visibleCells {
                    if let card = cell as? UIKitDynamicWaterfallCardCell, card.displayedItemID == changedID {
                        card.refreshLikeStateFromStore()
                    }
                }
            }
        }

        let itemsChanged: Bool
        if let incomingRev = view.itemsRevision, let currentRev = lastItemsRevision,
           incomingRev == currentRev {
            itemsChanged = false
        } else {
            itemsChanged = newFingerprints != fingerprints
        }
        let peopleChanged = view.peopleHeader != peopleHeader
        let feedbackChanged = view.inlineFeedback != inlineFeedback
        let placeholderChanged = view.placeholderCount != placeholderCount
        let footerChanged = view.showsPaginationSpinner != showsPaginationSpinner
        guard itemsChanged || peopleChanged || feedbackChanged || placeholderChanged || footerChanged else { return }

        let previousCount = items.count
        let previousLastID = orderedItemIDs.last
        let previousFirstID = orderedItemIDs.first
        let previousFingerprints = fingerprintByID
        let previousPeopleHeader = peopleHeader
        let previousHeaderHeight = resolvedPeopleHeaderHeight(for: previousPeopleHeader)

        lastItemsRevision = view.itemsRevision
        if itemsChanged {
            items = view.items
            fingerprints = newFingerprints
        }
        peopleHeader = view.peopleHeader
        inlineFeedback = view.inlineFeedback
        placeholderCount = view.placeholderCount
        showsPaginationSpinner = view.showsPaginationSpinner

        let newHeaderHeight = resolvedPeopleHeaderHeight(for: peopleHeader)
        let headerHeightChanged = abs(previousHeaderHeight - newHeaderHeight) > 0.5

        if itemsChanged {
            rebuildItemCaches()
            if items.count != previousCount || orderedItemIDs.last != previousLastID { resetPaginationGate() }
        }
        guard isViewLoaded else { return }

        if peopleChanged, !itemsChanged, !feedbackChanged, !placeholderChanged, !footerChanged,
           previousPeopleHeader != nil, let newHeader = peopleHeader, !headerHeightChanged {
            if let path = dataSource?.indexPath(for: .peopleHeader),
               let headerCell = collectionView.cellForItem(at: path) as? UIKitDynamicsPeopleHeaderCell,
               let headerActions = actions?.peopleHeaderActions {
                headerCell.configure(state: newHeader, actions: headerActions)
            }
            return
        }

        var reconfigure = Set<DynamicsCellKey>()
        if peopleChanged, peopleHeader != nil { reconfigure.insert(.peopleHeader) }
        if itemsChanged {
            for fingerprint in fingerprints {
                if let previous = previousFingerprints[fingerprint.stableID], previous != fingerprint {
                    reconfigure.insert(.item(fingerprint.stableID))
                }
            }
        }
        let switchedFeedDataset = itemsChanged && orderedItemIDs.first != previousFirstID && previousCount > 0
        applySnapshot(reconfigureKeys: reconfigure)
        if headerHeightChanged {
            waterfallLayout.invalidateLayout()
        }
        if switchedFeedDataset, collectionView.contentOffset.y > restingTopContentOffsetY + 40 {
            scrollToTop(animated: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] in self?.mediaRequests(for: $0) ?? [] }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }
}

private extension DynamicsFeedCollectionViewController {
    struct Registrations {
        let peopleHeader: UICollectionView.CellRegistration<UIKitDynamicsPeopleHeaderCell, DynamicsPeopleHeaderState>
        let card: UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String>
        let skeleton: UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int>
        let feedback: UICollectionView.CellRegistration<UICollectionViewCell, DynamicsEmptyFeedbackState>
        let footer: UICollectionView.CellRegistration<DynamicsLoadingFooterCell, Void>
    }

    var activeColumnWidth: CGFloat {
        let containerWidth = max(1, collectionView.bounds.width > 1 ? collectionView.bounds.width : currentContentWidth)
        let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        return DynamicsWaterfallCollectionLayout.columnWidth(
            for: containerWidth,
            isAccessibilityCategory: isA11y
        )
    }

    func resolvedPeopleHeaderHeight(for state: DynamicsPeopleHeaderState?) -> CGFloat {
        guard let state else { return 0 }
        return DynamicsFollowingRailMetrics.headerHeight(
            hasViewingBanner: state.viewingPersonName != nil,
            usesAccessibilityLayout: state.usesAccessibilityLayout,
            traitCollection: traitCollection
        )
    }

    func resolvedFrames(
        id: String,
        summary: DynamicsWaterfallSummary,
        columnWidth: CGFloat
    ) -> DynamicsWaterfallMetrics.LayoutFrames {
        let widthBucket = Int((columnWidth * 2).rounded())
        let sizeCategory = traitCollection.preferredContentSizeCategory
        let key = LayoutCacheKey(
            id: id,
            widthBucket: widthBucket,
            sizeCategory: sizeCategory
        )
        if let cached = framesCache[key] {
            return cached
        }
        if let prewarmed = DynamicsWaterfallPrewarmCache.frames(
            for: id,
            widthBucket: widthBucket,
            sizeCategory: sizeCategory
        ) {
            framesCache[key] = prewarmed
            return prewarmed
        }
        let computed = DynamicsWaterfallMetrics.computeLayout(
            summary: summary,
            columnWidth: columnWidth,
            traits: traitCollection
        )
        framesCache[key] = computed
        return computed
    }

    func rebuildItemCaches() {
        var ids: [String] = []
        var itemsMap: [String: DynamicFeedResult.DynamicItem] = [:]
        var summariesMap: [String: DynamicsWaterfallSummary] = [:]
        var indexMap: [String: Int] = [:]
        var fingerprintMap: [String: DynamicsItemFingerprint] = [:]
        ids.reserveCapacity(items.count)
        itemsMap.reserveCapacity(items.count)
        summariesMap.reserveCapacity(items.count)
        indexMap.reserveCapacity(items.count)
        fingerprintMap.reserveCapacity(items.count)

        for (offset, item) in items.enumerated() {
            let id = fingerprints[offset].stableID
            guard itemsMap[id] == nil else { continue }
            ids.append(id)
            itemsMap[id] = item
            summariesMap[id] = summaryByID[id]
                ?? DynamicsWaterfallPrewarmCache.summary(for: id)
                ?? DynamicsWaterfallSummary.extract(from: item)
            indexMap[id] = offset
            fingerprintMap[id] = fingerprints[offset]
        }

        let validSet = Set(ids)
        framesCache = framesCache.filter { validSet.contains($0.key.id) }
        orderedItemIDs = ids
        itemByID = itemsMap
        summaryByID = summariesMap
        itemIndexByID = indexMap
        fingerprintByID = fingerprintMap
    }

    func configureDataSource() {
        let regs = makeRegistrations()
        dataSource = UICollectionViewDiffableDataSource<DynamicsSectionKey, DynamicsCellKey>(
            collectionView: collectionView
        ) { [weak self] collection, indexPath, cellKey in
            guard let self else { return nil }
            switch cellKey {
            case .peopleHeader:
                return peopleHeader.map {
                    collection.dequeueConfiguredReusableCell(using: regs.peopleHeader, for: indexPath, item: $0)
                }
            case .item(let id):
                return collection.dequeueConfiguredReusableCell(using: regs.card, for: indexPath, item: id)
            case .skeleton(let index):
                return collection.dequeueConfiguredReusableCell(using: regs.skeleton, for: indexPath, item: index)
            case .feedback(let state):
                return collection.dequeueConfiguredReusableCell(using: regs.feedback, for: indexPath, item: state)
            case .footerSpinner:
                return collection.dequeueConfiguredReusableCell(using: regs.footer, for: indexPath, item: ())
            }
        }
    }

    func makeRegistrations() -> Registrations {
        let peopleHeader = UICollectionView.CellRegistration<UIKitDynamicsPeopleHeaderCell, DynamicsPeopleHeaderState>(
            handler: { [weak self] cell, _, state in
                guard let self, let headerActions = actions?.peopleHeaderActions else { return }
                cell.configure(state: state, actions: headerActions)
            }
        )
        let card = UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String>(
            handler: { [weak self] cell, _, id in
                guard let self,
                      let item = itemByID[id],
                      let summary = summaryByID[id] else { return }
                let colWidth = activeColumnWidth
                let frames = resolvedFrames(id: id, summary: summary, columnWidth: colWidth)
                cell.configure(
                    item: item,
                    summary: summary,
                    frames: frames,
                    columnWidth: colWidth,
                    interactionStore: interactionStore,
                    actions: makeWaterfallActions(item: item, summary: summary)
                )
            }
        )
        let skeleton = UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int> { cell, _, index in
            cell.configure(
                accessibilityLabel: index == 0 ? String(localized: "Loading moments") : nil
            )
        }
        let feedback = UICollectionView.CellRegistration<UICollectionViewCell, DynamicsEmptyFeedbackState>(
            handler: { [weak self] cell, _, state in
                guard let self, let view = actions?.makeFeedbackView(state) else { return }
                cell.backgroundColor = .clear
                cell.contentView.backgroundColor = .clear
                cell.contentConfiguration = UIHostingConfiguration {
                    view.frame(maxWidth: .infinity).padding(.vertical, AppSpacing.xl)
                }.margins(.all, 0).background(.clear)
            }
        )
        let footer = UICollectionView.CellRegistration<DynamicsLoadingFooterCell, Void> { cell, _, _ in
            cell.configure()
        }
        return Registrations(
            peopleHeader: peopleHeader, card: card, skeleton: skeleton, feedback: feedback, footer: footer
        )
    }

    func makeWaterfallActions(
        item: DynamicFeedResult.DynamicItem,
        summary: DynamicsWaterfallSummary
    ) -> UIKitDynamicWaterfallCardCell.Actions {
        let openPost: (() -> Void)? = summary.postID.map { postID in
            { [weak self] in
                guard let self else { return }
                MomentDetailSeedCache.seed(item, likeState: interactionStore?.likeState(for: item))
                actions?.onOpenPost(postID)
            }
        }
        let directMediaPlay: (() -> Void)? = switch summary.primaryTarget {
        case .video(let target):
            { [weak self] in self?.actions?.onOpenVideo(target) }
        case .liveRoom(let roomID):
            { [weak self] in self?.actions?.onOpenLiveRoom(roomID) }
        case .article(let cvid):
            { [weak self] in self?.actions?.onOpenArticle(cvid) }
        case .url(let url):
            { [weak self] in self?.onOpenURL?(url) }
        case .post:
            nil
        }
        let cardTap: () -> Void = { [weak self] in
            guard let self else { return }
            if let postID = summary.postID {
                MomentDetailSeedCache.seed(item, likeState: interactionStore?.likeState(for: item))
                actions?.onOpenPost(postID)
            } else if let directMediaPlay {
                directMediaPlay()
            } else {
                actions?.onComment(item)
            }
        }
        return UIKitDynamicWaterfallCardCell.Actions(
            onCardTap: cardTap,
            onDirectMediaPlay: directMediaPlay,
            onOpenPost: openPost,
            onOpenProfile: { [weak self] mid in
                if let author = item.modules?.moduleAuthor, author.mid == mid {
                    UserSpaceSeedCache.seedProfile(mid: mid, name: author.name, face: author.face)
                }
                self?.actions?.onOpenProfile(mid)
            },
            onRepost: { [weak self] in self?.actions?.onRepost(item) },
            onLike: { [weak self] in self?.actions?.onLike(item) }
        )
    }

    func applySnapshot(reconfigureKeys: Set<DynamicsCellKey> = []) {
        guard let dataSource else { return }
        var snapshot = NSDiffableDataSourceSnapshot<DynamicsSectionKey, DynamicsCellKey>()
        if peopleHeader != nil {
            snapshot.appendSections([.peopleHeader])
            snapshot.appendItems([.peopleHeader], toSection: .peopleHeader)
        }
        if !orderedItemIDs.isEmpty {
            snapshot.appendSections([.items])
            snapshot.appendItems(orderedItemIDs.map { .item($0) }, toSection: .items)
            if showsPaginationSpinner {
                snapshot.appendSections([.footer])
                snapshot.appendItems([.footerSpinner], toSection: .footer)
            }
        } else if inlineFeedback != .none {
            snapshot.appendSections([.feedback])
            snapshot.appendItems([.feedback(inlineFeedback)], toSection: .feedback)
        } else if placeholderCount > 0 {
            snapshot.appendSections([.skeletons])
            snapshot.appendItems((0..<placeholderCount).map { .skeleton($0) }, toSection: .skeletons)
        }
        if !reconfigureKeys.isEmpty {
            let existing = Set(dataSource.snapshot().itemIdentifiers)
            let valid = Set(snapshot.itemIdentifiers)
            let targets = Array(reconfigureKeys.intersection(existing).intersection(valid))
            if !targets.isEmpty { snapshot.reconfigureItems(targets) }
        }
        lastReconfiguredWidth = currentContentWidth
        currentSections = snapshot.sectionIdentifiers
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func mediaRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
        guard let cellKey = dataSource?.itemIdentifier(for: indexPath),
              case .item(let id) = cellKey,
              let summary = summaryByID[id] else { return [] }
        let scale = max(1, traitCollection.displayScale)
        let colWidth = activeColumnWidth
        var requests: [UIKitCoverPipeline.CoverRequest] = []
        if let coverURL = summary.coverURL {
            let frames = resolvedFrames(id: id, summary: summary, columnWidth: colWidth)
            requests.append(UIKitCoverPipeline.request(
                urlString: coverURL,
                drawnBox: frames.coverFrame.size,
                displayMode: .fill,
                requestsServerCrop: true,
                scale: scale
            ))
        }
        if let face = summary.authorFace {
            requests.append(UIKitCoverPipeline.avatarRequest(
                urlString: face,
                pointSize: DynamicsWaterfallMetrics.avatarSize,
                scale: scale
            ))
        }
        return requests
    }
}

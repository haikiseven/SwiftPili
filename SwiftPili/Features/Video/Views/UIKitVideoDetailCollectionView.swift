import SwiftUI
import UIKit

// MARK: - Pure Value Models for Zero-Hosting Video Detail Collection View

enum UIKitVideoRelatedState: Equatable {
    case empty
    case placeholder(count: Int)
    case content([VideoCard])

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.empty, .empty):
            return true
        case (.placeholder(let a), .placeholder(let b)):
            return a == b
        case (.content(let a), .content(let b)):
            guard a.count == b.count else { return false }
            return zip(a, b).allSatisfy { l, r in
                l.bvid == r.bvid && l.aid == r.aid && l.title == r.title
                    && l.pic == r.pic && l.stat.view == r.stat.view && l.duration == r.duration
            }
        default:
            return false
        }
    }
}

enum UIKitVideoDetailHeaderRow: Equatable {
    struct MusicTagSignature: Equatable {
        let tagID: String
        let tagName: String
        let destination: MusicDestination?
    }

    case unavailable(symbolName: String, title: String, message: String, isRetryable: Bool)
    case skeleton(previewTitle: String, previewOwnerName: String)
    case titleStats(UIKitVideoTitleStatsCell.Model)
    case creatorActions(UIKitVideoCreatorActionsCell.Model)
    case jointCreators(staffSignature: [Int], count: Int, horizontalInset: CGFloat)
    case description(
        descSignature: String,
        descLinks: [String: URL],
        musicTags: [MusicTagSignature],
        tagIDs: [String],
        horizontalInset: CGFloat
    )
    case partsBar(UIKitVideoDockedEpisodeBarCell.Model)
    case seasonBar(UIKitVideoDockedEpisodeBarCell.Model)
    case hotComments(UIKitVideoHotCommentsCardCell.Model)
}

struct UIKitVideoDetailHeaderPayload {
    let info: VideoInfo?
    let cid: Int
    let staff: [VideoInfo.StaffMember]
    let desc: String
    let descLinks: [String: URL]
    let musicTags: [(tag: VideoTag, destination: MusicDestination?)]
    let normalTags: [VideoTag]
    let canChooseTwoCoins: Bool
}

// MARK: - Pure UIKit Video Detail Collection View (0 UIHostingController)

/// 100% pure UIKit `UICollectionView` backing `VideoDetailView`'s compact detail page.
/// Contains ZERO `UIHostingController` and ZERO `UIHostingConfiguration` nesting:
/// - Section 0: Pure UIKit metadata cells (title/stats/AI summary, creator/actions + triple combo,
///   joint creators, expandable description + tags, parts bar, UGC collection bar, hot comments card)
/// - Section 1: Pure UIKit 2/3-column related videos grid (`UIKitGridVideoCell` / `UIKitGridSkeletonCell`)
///   with native `UIContextMenuConfiguration`.
struct UIKitVideoDetailCollectionView: UIViewControllerRepresentable {
    let topInset: CGFloat
    let fadeTopInset: CGFloat
    let bottomSpacer: CGFloat
    let horizontalInset: CGFloat
    let scrollToTopTrigger: Int
    let headerRows: [UIKitVideoDetailHeaderRow]
    let headerPayload: UIKitVideoDetailHeaderPayload
    let relatedState: UIKitVideoRelatedState
    let coverPresentation: CoverPresentation
    let onScrollOffset: (CGFloat) -> Void
    let onSelectVideo: (VideoRouteTarget) -> Void
    let actions: UIKitVideoDetailActions

    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> VideoDetailCollectionViewController {
        VideoDetailCollectionViewController()
    }

    func updateUIViewController(_ controller: VideoDetailCollectionViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            topInset: topInset,
            fadeTopInset: fadeTopInset,
            bottomSpacer: bottomSpacer,
            horizontalInset: horizontalInset,
            scrollToTopTrigger: scrollToTopTrigger,
            headerRows: headerRows,
            headerPayload: headerPayload,
            relatedState: relatedState,
            coverPresentation: coverPresentation,
            onScrollOffset: onScrollOffset,
            onSelectVideo: onSelectVideo,
            actions: actions
        )
    }
}

@MainActor
final class VideoDetailCollectionViewController: UIViewController,
    UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching
{
    private enum Section: Int {
        case header = 0
        case related = 1
    }

    private static let videoCellReuseID = "UIKitVideoRelatedGridCell"
    private static let skeletonCellReuseID = "UIKitVideoRelatedSkeletonCell"

    private var collectionView: UICollectionView!
    private var collectionViewTopConstraint: NSLayoutConstraint!
    private var appliedClipTop: CGFloat = 0
    private let prefetchCoordinator = UIKitPrefetchCoordinator()

    private var topInset: CGFloat = 0
    private var fadeTopInset: CGFloat = 0
    private var bottomSpacer: CGFloat = 0
    private var horizontalInset: CGFloat = 16
    private var lastScrollToTopTrigger: Int = 0
    private var headerRows: [UIKitVideoDetailHeaderRow] = []
    private var headerPayload = UIKitVideoDetailHeaderPayload(
        info: nil, cid: 0, staff: [], desc: "", descLinks: [:],
        musicTags: [], normalTags: [], canChooseTwoCoins: false
    )
    private var relatedState: UIKitVideoRelatedState = .empty
    private var coverPresentation: CoverPresentation = CoverPresentationStore.shared.presentation
    private var onScrollOffset: ((CGFloat) -> Void)?
    private var onSelectVideo: ((VideoRouteTarget) -> Void)?
    private var actions: UIKitVideoDetailActions?

    private var lastColumnCount: Int = 2
    private var lastLayoutWidth: CGFloat = 0
    private var lastAppliedRelatedWidth: CGFloat = 0
    private var lastReportedOffset: CGFloat = .nan
    private var isApplyingBatchUpdate = false
    private var hasAppliedInitialTopInset = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = true
        collectionView.clipsToBounds = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        collectionView.register(
            UIKitVideoTitleStatsCell.self,
            forCellWithReuseIdentifier: UIKitVideoTitleStatsCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoCreatorActionsCell.self,
            forCellWithReuseIdentifier: UIKitVideoCreatorActionsCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoJointCreatorsCell.self,
            forCellWithReuseIdentifier: UIKitVideoJointCreatorsCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoDescriptionCell.self,
            forCellWithReuseIdentifier: UIKitVideoDescriptionCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoDockedEpisodeBarCell.self,
            forCellWithReuseIdentifier: UIKitVideoDockedEpisodeBarCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoHotCommentsCardCell.self,
            forCellWithReuseIdentifier: UIKitVideoHotCommentsCardCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoHeaderSkeletonCell.self,
            forCellWithReuseIdentifier: UIKitVideoHeaderSkeletonCell.reuseIdentifier
        )
        collectionView.register(
            UIKitVideoUnavailableCell.self,
            forCellWithReuseIdentifier: UIKitVideoUnavailableCell.reuseIdentifier
        )
        collectionView.register(
            UIKitGridVideoCell.self,
            forCellWithReuseIdentifier: Self.videoCellReuseID
        )
        collectionView.register(
            UIKitGridSkeletonCell.self,
            forCellWithReuseIdentifier: Self.skeletonCellReuseID
        )
        collectionView.register(
            UIKitVideoRelatedHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: UIKitVideoRelatedHeaderView.reuseIdentifier
        )

        view.addSubview(collectionView)
        collectionViewTopConstraint = collectionView.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        NSLayoutConstraint.activate([
            collectionViewTopConstraint,
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: VideoDetailCollectionViewController, _) in
            UIView.performWithoutAnimation {
                self.collectionView.collectionViewLayout.invalidateLayout()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        prefetchCoordinator.cancelAll()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let width = collectionView.bounds.width
        guard width > 1 else { return }
        let hadInitialWidth = lastLayoutWidth > 1
        let widthChanged = abs(width - lastLayoutWidth) > 1
        let newColumns = Self.columnCount(for: width)
        if widthChanged || newColumns != lastColumnCount {
            let columnsChanged = newColumns != lastColumnCount
            let relatedWidthMismatch = lastAppliedRelatedWidth > 1 && abs(lastAppliedRelatedWidth - width) > 1
            lastLayoutWidth = width
            lastColumnCount = newColumns
            if hadInitialWidth || columnsChanged || relatedWidthMismatch {
                UIView.performWithoutAnimation {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                if hadInitialWidth || relatedWidthMismatch {
                    reconfigureVisibleRelatedCells(forWidth: width)
                }
            }
        }
    }

    private func reconfigureVisibleRelatedCells(forWidth width: CGFloat) {
        let colWidth = cardColumnWidth(for: width)
        for indexPath in collectionView.indexPathsForVisibleItems where indexPath.section == Section.related.rawValue {
            guard let cell = collectionView.cellForItem(at: indexPath) else { continue }
            switch (cell, relatedState) {
            case (let videoCell as UIKitGridVideoCell, .content(let videos)) where indexPath.item < videos.count:
                let video = videos[indexPath.item]
                videoCell.configure(
                    UIKitGridVideoCell.Model(
                        title: video.title,
                        sources: VideoCoverSources(
                            widescreen: video.pic,
                            fourByThree: video.mobileCoverURL
                        ),
                        duration: video.duration,
                        ownerName: video.owner.name,
                        viewCount: video.stat.view,
                        columnWidth: colWidth,
                        coverPresentation: coverPresentation
                    )
                )
            case (let skeletonCell as UIKitGridSkeletonCell, .placeholder):
                skeletonCell.configure(
                    columnWidth: colWidth,
                    coverPresentation: coverPresentation,
                    accessibilityLabel: nil
                )
            default:
                break
            }
        }
    }

    func update(
        topInset: CGFloat,
        fadeTopInset: CGFloat,
        bottomSpacer: CGFloat,
        horizontalInset: CGFloat,
        scrollToTopTrigger: Int,
        headerRows: [UIKitVideoDetailHeaderRow],
        headerPayload: UIKitVideoDetailHeaderPayload,
        relatedState: UIKitVideoRelatedState,
        coverPresentation: CoverPresentation,
        onScrollOffset: @escaping (CGFloat) -> Void,
        onSelectVideo: @escaping (VideoRouteTarget) -> Void,
        actions: UIKitVideoDetailActions
    ) {
        loadViewIfNeeded()
        self.onScrollOffset = onScrollOffset
        self.onSelectVideo = onSelectVideo
        self.actions = actions
        self.headerPayload = headerPayload

        let previousFadeTopInset = self.fadeTopInset
        let previousTopInset = self.topInset
        let fadeChanged = abs(previousFadeTopInset - fadeTopInset) > 0.5
        let topInsetChanged = abs(previousTopInset - topInset) > 0.5
        if fadeChanged {
            self.fadeTopInset = fadeTopInset
        }
        if topInsetChanged {
            self.topInset = topInset
        }
        var horizontalInsetChanged = false
        if abs(self.horizontalInset - horizontalInset) > 0.5 {
            self.horizontalInset = horizontalInset
            horizontalInsetChanged = true
        }
        let layoutChanged = horizontalInsetChanged
        if abs(self.bottomSpacer - bottomSpacer) > 0.5 {
            self.bottomSpacer = bottomSpacer
            if abs(collectionView.contentInset.bottom - bottomSpacer) > 0.5 {
                collectionView.contentInset.bottom = bottomSpacer
                collectionView.verticalScrollIndicatorInsets.bottom = bottomSpacer
            }
        }

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if topInsetChanged || fadeChanged || !hasAppliedInitialTopInset {
            // Hardware GPU scissor clip at the bottom edge of the inline player (0.00ms, zero offscreen FBO,
            // and leaves CinematicBackdrop 100% undisturbed in the contentTopGap strip).
            let nextClipTop = max(0, self.fadeTopInset - DetailPlayerGeometry.contentTopGap)
            let previousClipTop = appliedClipTop
            let nextContentTopInset = max(0, self.topInset - nextClipTop)
            let previousContentTopInset = collectionView.contentInset.top
            let deltaClip = nextClipTop - previousClipTop

            let wasAtRestingTop = !hasAppliedInitialTopInset
                || abs(collectionView.contentOffset.y + previousContentTopInset) < 2.0
            let shouldAnimateTopChange = hasAppliedInitialTopInset
                && topInsetChanged
                && !fadeChanged
                && previousTopInset > 0.5
                && !reduceMotion
                && view.window != nil
                && collectionView.bounds.height > 1
            hasAppliedInitialTopInset = true
            appliedClipTop = nextClipTop

            let applyGeometry = {
                if abs(self.collectionViewTopConstraint.constant - nextClipTop) > 0.5 {
                    self.collectionViewTopConstraint.constant = nextClipTop
                }
                if abs(self.collectionView.contentInset.top - nextContentTopInset) > 0.5 {
                    self.collectionView.contentInset.top = nextContentTopInset
                    self.collectionView.verticalScrollIndicatorInsets.top = nextContentTopInset
                }
                if wasAtRestingTop {
                    self.collectionView.contentOffset = CGPoint(x: 0, y: -nextContentTopInset)
                } else if abs(deltaClip) > 0.5 {
                    // Preserve exact visual position and scroll offset invariant while player condenses/expands.
                    self.collectionView.contentOffset.y += deltaClip
                }
                self.view.layoutIfNeeded()
            }

            if shouldAnimateTopChange {
                isApplyingBatchUpdate = true
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction]
                ) {
                    applyGeometry()
                } completion: { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isApplyingBatchUpdate = false
                    }
                }
            } else {
                isApplyingBatchUpdate = true
                UIView.performWithoutAnimation { applyGeometry() }
                isApplyingBatchUpdate = false
            }
        }

        let oldHeaderRows = self.headerRows
        let oldRelatedState = self.relatedState
        let headerChanged = oldHeaderRows != headerRows
        let relatedChanged = oldRelatedState != relatedState || self.coverPresentation != coverPresentation

        self.headerRows = headerRows
        self.relatedState = relatedState
        self.coverPresentation = coverPresentation

        let wasHeaderSkeleton = oldHeaderRows.contains { if case .skeleton = $0 { return true }; return false }
        let isHeaderLoaded = headerRows.contains { if case .titleStats = $0 { return true }; return false }
        let wasRelatedPlaceholder = {
            if case .placeholder = oldRelatedState { return true }
            return false
        }()
        let isRelatedLoaded = {
            if case .content = relatedState { return true }
            return false
        }()

        if headerChanged && relatedChanged {
            prefetchCoordinator.cancelAll()
            let shouldCrossfade = !reduceMotion && ((wasHeaderSkeleton && isHeaderLoaded) || (wasRelatedPlaceholder && isRelatedLoaded))
            if shouldCrossfade {
                addSubtleFadeTransition(duration: 0.22)
            }
            UIView.performWithoutAnimation {
                if layoutChanged {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                collectionView.reloadData()
            }
        } else if headerChanged {
            applyHeaderRowsTransition(
                from: oldHeaderRows,
                to: headerRows,
                wasSkeletonToLoaded: wasHeaderSkeleton && isHeaderLoaded,
                layoutChanged: layoutChanged,
                reduceMotion: reduceMotion
            )
        } else if relatedChanged {
            prefetchCoordinator.cancelAll()
            let shouldCrossfade = !reduceMotion && wasRelatedPlaceholder && isRelatedLoaded
            if shouldCrossfade {
                addSubtleFadeTransition(duration: 0.22)
            }
            UIView.performWithoutAnimation {
                if layoutChanged {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                if collectionView.numberOfSections == 2 {
                    collectionView.reloadSections(IndexSet(integer: Section.related.rawValue))
                } else {
                    collectionView.reloadData()
                }
            }
        } else if layoutChanged {
            UIView.performWithoutAnimation {
                collectionView.collectionViewLayout.invalidateLayout()
            }
        }

        if scrollToTopTrigger != lastScrollToTopTrigger {
            lastScrollToTopTrigger = scrollToTopTrigger
            collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.contentInset.top), animated: false)
            reportScrollOffsetIfNeeded()
        }
    }

    // MARK: - Animated Section 0 Diffing

    private enum HeaderRowKind: Equatable {
        case unavailable, skeleton, titleStats, creatorActions, jointCreators, description, partsBar, seasonBar, hotComments

        init(_ row: UIKitVideoDetailHeaderRow) {
            switch row {
            case .unavailable: self = .unavailable
            case .skeleton: self = .skeleton
            case .titleStats: self = .titleStats
            case .creatorActions: self = .creatorActions
            case .jointCreators: self = .jointCreators
            case .description: self = .description
            case .partsBar: self = .partsBar
            case .seasonBar: self = .seasonBar
            case .hotComments: self = .hotComments
            }
        }
    }

    private func addSubtleFadeTransition(duration: TimeInterval) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        collectionView.layer.add(transition, forKey: "videoDetailFade")
    }

    private static func headerRowHeightMayChange(
        from old: UIKitVideoDetailHeaderRow,
        to new: UIKitVideoDetailHeaderRow
    ) -> Bool {
        switch (old, new) {
        case (.creatorActions, .creatorActions), (.jointCreators, .jointCreators):
            return false
        case (.titleStats(let a), .titleStats(let b)):
            return a.title != b.title
                || a.isExpanded != b.isExpanded
                || (a.aiSummarySectionCount != nil) != (b.aiSummarySectionCount != nil)
                || abs(a.horizontalInset - b.horizontalInset) > 0.5
        case (.hotComments(let a), .hotComments(let b)):
            return a.isLoading != b.isLoading
                || a.previews.count != b.previews.count
                || (a.previews.isEmpty && (a.total > 0) != (b.total > 0))
                || abs(a.horizontalInset - b.horizontalInset) > 0.5
        case (.partsBar(let a), .partsBar(let b)), (.seasonBar(let a), .seasonBar(let b)):
            return abs(a.horizontalInset - b.horizontalInset) > 0.5
        default:
            return true
        }
    }

    private func applyHeaderRowsTransition(
        from oldRows: [UIKitVideoDetailHeaderRow],
        to newRows: [UIKitVideoDetailHeaderRow],
        wasSkeletonToLoaded: Bool,
        layoutChanged: Bool,
        reduceMotion: Bool
    ) {
        guard collectionView.numberOfSections == 2,
              collectionView.numberOfItems(inSection: Section.header.rawValue) == oldRows.count else {
            UIView.performWithoutAnimation {
                if layoutChanged {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                collectionView.reloadData()
            }
            return
        }

        let oldKinds = oldRows.map(HeaderRowKind.init)
        let newKinds = newRows.map(HeaderRowKind.init)

        // Case 1: Same row kinds -> reconfigure in-place; only refresh heights when geometry actually changed!
        if oldKinds == newKinds {
            var needsHeightRefresh = layoutChanged
            for idx in newRows.indices where oldRows[idx] != newRows[idx] {
                let path = IndexPath(item: idx, section: Section.header.rawValue)
                if let cell = collectionView.cellForItem(at: path) {
                    reconfigureHeaderCell(cell, with: newRows[idx], animated: !reduceMotion)
                }
                if !needsHeightRefresh && Self.headerRowHeightMayChange(from: oldRows[idx], to: newRows[idx]) {
                    needsHeightRefresh = true
                }
            }
            if layoutChanged {
                UIView.performWithoutAnimation {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
            } else if needsHeightRefresh {
                isApplyingBatchUpdate = true
                if reduceMotion {
                    UIView.performWithoutAnimation {
                        collectionView.performBatchUpdates(nil)
                    }
                    isApplyingBatchUpdate = false
                } else {
                    collectionView.performBatchUpdates(nil) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.isApplyingBatchUpdate = false
                        }
                    }
                }
            }
            return
        }

        // Case 2: Description expand/collapse (single .description row inserted or removed) -> native single-pass batch update!
        if !reduceMotion {
            let oldWithoutDesc = oldKinds.filter { $0 != .description }
            let newWithoutDesc = newKinds.filter { $0 != .description }
            if oldWithoutDesc == newWithoutDesc {
                let insertedIndex = newKinds.firstIndex(of: .description)
                let removedIndex = oldKinds.firstIndex(of: .description)

                // Reconfigure ALL dirty visible non-description header cells in place before batch update
                let oldNonDescPairs: [(oldIdx: Int, row: UIKitVideoDetailHeaderRow)] = oldRows.enumerated().compactMap { idx, row in
                    HeaderRowKind(row) == .description ? nil : (idx, row)
                }
                let newNonDescRows: [UIKitVideoDetailHeaderRow] = newRows.filter { HeaderRowKind($0) != .description }
                for (oldPair, newRow) in zip(oldNonDescPairs, newNonDescRows) where oldPair.row != newRow {
                    let oldPath = IndexPath(item: oldPair.oldIdx, section: Section.header.rawValue)
                    if let cell = collectionView.cellForItem(at: oldPath) {
                        reconfigureHeaderCell(cell, with: newRow, animated: true)
                    }
                }

                let restingTopInset = collectionView.contentInset.top
                let wasAtRestingTop = abs(collectionView.contentOffset.y + restingTopInset) < 2.0
                let savedOffset = collectionView.contentOffset

                isApplyingBatchUpdate = true
                if layoutChanged {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                collectionView.performBatchUpdates({
                    if let ins = insertedIndex, removedIndex == nil {
                        self.collectionView.insertItems(at: [IndexPath(item: ins, section: Section.header.rawValue)])
                    } else if let rem = removedIndex, insertedIndex == nil {
                        self.collectionView.deleteItems(at: [IndexPath(item: rem, section: Section.header.rawValue)])
                    }
                }, completion: { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let currentTopInset = self.collectionView.contentInset.top
                        if wasAtRestingTop, abs(self.collectionView.contentOffset.y + currentTopInset) > 0.5 {
                            UIView.performWithoutAnimation {
                                self.collectionView.setContentOffset(CGPoint(x: savedOffset.x, y: -currentTopInset), animated: false)
                            }
                        }
                        self.isApplyingBatchUpdate = false
                    }
                })
                let currentTopInset = collectionView.contentInset.top
                if wasAtRestingTop, abs(collectionView.contentOffset.y + currentTopInset) > 0.5 {
                    UIView.performWithoutAnimation {
                        collectionView.setContentOffset(CGPoint(x: savedOffset.x, y: -currentTopInset), animated: false)
                    }
                }
                return
            }
        }

        // Case 3: Skeleton -> loaded or structural video switch
        if !reduceMotion && wasSkeletonToLoaded {
            addSubtleFadeTransition(duration: 0.22)
        }
        UIView.performWithoutAnimation {
            if layoutChanged {
                collectionView.collectionViewLayout.invalidateLayout()
            }
            collectionView.reloadSections(IndexSet(integer: Section.header.rawValue))
        }
    }

    private func reconfigureHeaderCell(
        _ cell: UICollectionViewCell,
        with row: UIKitVideoDetailHeaderRow,
        animated: Bool
    ) {
        switch (cell, row) {
        case (let c as UIKitVideoTitleStatsCell, .titleStats(let model)):
            c.configure(
                model: model,
                animated: animated,
                onToggleDescription: { [weak self] in self?.actions?.onToggleDescription() },
                onOpenAISummary: { [weak self] in
                    guard let self, let info = self.headerPayload.info else { return }
                    self.actions?.onOpenAISummary(info, self.headerPayload.cid)
                }
            )
        case (let c as UIKitVideoCreatorActionsCell, .creatorActions(let model)):
            c.configure(
                model: model,
                animated: animated,
                onOpenUser: { [weak self] in self?.actions?.onOpenUser(model.ownerMid) },
                onToggleFollow: { [weak self] in self?.actions?.onToggleFollow() },
                onToggleLike: { [weak self] in self?.actions?.onToggleLike() },
                onTripleCombo: { [weak self] in self?.actions?.onTripleCombo() },
                onTapCoin: { [weak self, weak c] in self?.handleCoinTap(sourceView: c?.coinAnchorView) },
                onTapFavorite: { [weak self] in self?.actions?.onPresentFavorite() },
                onTapShare: { [weak self] in
                    guard let self, let info = self.headerPayload.info else { return }
                    self.actions?.onShare(info)
                },
                onToggleWatchLater: { [weak self] in self?.actions?.onToggleWatchLater() }
            )
        case (let c as UIKitVideoJointCreatorsCell, .jointCreators):
            c.configure(
                staff: headerPayload.staff,
                horizontalInset: horizontalInset,
                onOpenUser: { [weak self] mid in self?.actions?.onOpenUser(mid) }
            )
        case (let c as UIKitVideoDescriptionCell, .description):
            c.configure(
                desc: headerPayload.desc,
                descLinks: headerPayload.descLinks,
                musicTags: headerPayload.musicTags,
                normalTags: headerPayload.normalTags,
                horizontalInset: horizontalInset,
                onToggleCollapse: { [weak self] in self?.actions?.onToggleDescription() },
                onOpenURL: { [weak self] url in self?.actions?.onOpenURL(url) },
                onSelectMusic: { [weak self] dest in self?.actions?.onSelectMusic(dest) },
                onSelectTag: { [weak self] tag in self?.actions?.onSelectTag(tag) }
            )
        case (let c as UIKitVideoDockedEpisodeBarCell, .partsBar(let model)):
            c.configure(model: model) { [weak self] in self?.actions?.onOpenPartsSheet() }
        case (let c as UIKitVideoDockedEpisodeBarCell, .seasonBar(let model)):
            c.configure(model: model) { [weak self] in self?.actions?.onOpenSeasonSheet() }
        case (let c as UIKitVideoHotCommentsCardCell, .hotComments(let model)):
            c.configure(model: model) { [weak self] in self?.actions?.onOpenComments() }
        case (let c as UIKitVideoHeaderSkeletonCell, .skeleton(let previewTitle, let previewOwnerName)):
            c.configure(previewTitle: previewTitle, previewOwnerName: previewOwnerName)
        case (let c as UIKitVideoUnavailableCell, .unavailable(let symbol, let title, let message, let isRetryable)):
            c.configure(symbolName: symbol, title: title, message: message, isRetryable: isRetryable) { [weak self] in
                self?.actions?.onRetry()
            }
        default:
            break
        }
    }

    // MARK: - Coin Confirmation Dialog

    private func handleCoinTap(sourceView: UIView?) {
        guard let actions else { return }
        if !headerPayload.canChooseTwoCoins {
            actions.onCoin(1)
            return
        }
        let alert = UIAlertController(
            title: String(localized: "Coin this video"),
            message: nil,
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: String(localized: "Give 1 Coin"), style: .default) { _ in
            actions.onCoin(1)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Give 2 Coins"), style: .default) { _ in
            actions.onCoin(2)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = sourceView ?? view
            popover.sourceRect = sourceView?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    // MARK: - Layout & Fade Mask

    private static func columnCount(for width: CGFloat) -> Int {
        width >= VideoDetailLayoutMetrics.compactCapsuleMinimumWidth ? 3 : 2
    }

    private func cardColumnWidth(for containerWidth: CGFloat) -> CGFloat {
        let count = Self.columnCount(for: containerWidth)
        return FeedColumnPolicy.columnWidth(
            availableWidth: max(0, containerWidth - horizontalInset * 2),
            count: count,
            spacing: 12
        )
    }

    private func effectiveContainerWidth() -> CGFloat {
        if collectionView.bounds.width > 1 { return collectionView.bounds.width }
        if view.bounds.width > 1 { return view.bounds.width }
        if let winWidth = view.window?.bounds.width, winWidth > 1 { return winWidth }
        if let sceneWidth = view.window?.windowScene?.screen.bounds.width, sceneWidth > 1 { return sceneWidth }
        return FeedWidth.seed
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, env in
            guard let self, let section = Section(rawValue: sectionIndex) else { return nil }
            let containerWidth = max(1, env.container.effectiveContentSize.width)

            switch section {
            case .header:
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(100)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = 18
                layoutSection.contentInsets = .zero
                return layoutSection

            case .related:
                let count = Self.columnCount(for: containerWidth)
                let spacing: CGFloat = UIKitFeedLayoutMetrics.gridColumnSpacing
                let colWidth = self.cardColumnWidth(for: containerWidth)
                let coverHeight = self.coverPresentation.height(forWidth: max(1, colWidth))
                let titleFont = UIKitFeedFont.font(for: .cardTitle, weight: .semibold, traitCollection: self.traitCollection)
                let ownerFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: self.traitCollection)
                let titleSlotHeight = ceil(titleFont.lineHeight) * 2 + 2
                let ownerHeight = ceil(ownerFont.lineHeight)
                let exactCardHeight = max(120, ceil(coverHeight + 7 + titleSlotHeight + 4 + ownerHeight + 2))
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0 / CGFloat(count)),
                    heightDimension: .fractionalHeight(1.0)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .absolute(exactCardHeight)
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: groupSize,
                    repeatingSubitem: item,
                    count: count
                )
                group.interItemSpacing = .fixed(spacing)

                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = UIKitFeedLayoutMetrics.gridRowSpacing
                let hasItems = self.relatedItemCount > 0
                layoutSection.contentInsets = NSDirectionalEdgeInsets(
                    top: hasItems ? 10 : 0,
                    leading: self.horizontalInset,
                    bottom: 0,
                    trailing: self.horizontalInset
                )
                if hasItems {
                    let headerSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(60)
                    )
                    let sectionHeader = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: headerSize,
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    layoutSection.boundarySupplementaryItems = [sectionHeader]
                }
                return layoutSection
            }
        }
    }

    private var relatedItemCount: Int {
        switch relatedState {
        case .empty: 0
        case .placeholder(let count): count
        case .content(let videos): videos.count
        }
    }

    private func reportScrollOffsetIfNeeded() {
        let offset = -(collectionView.contentOffset.y + collectionView.contentInset.top)
        if lastReportedOffset.isNaN || abs(offset - lastReportedOffset) >= 0.5 || (offset == 0 && lastReportedOffset != 0) {
            lastReportedOffset = offset
            onScrollOffset?(offset)
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isApplyingBatchUpdate else { return }
        reportScrollOffsetIfNeeded()
    }

    // MARK: - UICollectionViewDataSource

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        2
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .header: return headerRows.count
        case .related: return relatedItemCount
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard let sec = Section(rawValue: indexPath.section) else {
            return UICollectionViewCell()
        }
        switch sec {
        case .header:
            return headerCell(for: indexPath)
        case .related:
            return relatedCell(for: indexPath)
        }
    }

    private func headerCell(for indexPath: IndexPath) -> UICollectionViewCell {
        guard indexPath.item < headerRows.count else { return UICollectionViewCell() }
        let row = headerRows[indexPath.item]

        switch row {
        case .unavailable(let symbol, let title, let message, let isRetryable):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoUnavailableCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoUnavailableCell else { return UICollectionViewCell() }
            cell.configure(symbolName: symbol, title: title, message: message, isRetryable: isRetryable) { [weak self] in
                self?.actions?.onRetry()
            }
            return cell

        case .skeleton(let previewTitle, let previewOwnerName):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoHeaderSkeletonCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoHeaderSkeletonCell else { return UICollectionViewCell() }
            cell.configure(previewTitle: previewTitle, previewOwnerName: previewOwnerName)
            return cell

        case .titleStats(let model):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoTitleStatsCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoTitleStatsCell else { return UICollectionViewCell() }
            cell.configure(
                model: model,
                onToggleDescription: { [weak self] in self?.actions?.onToggleDescription() },
                onOpenAISummary: { [weak self] in
                    guard let self, let info = self.headerPayload.info else { return }
                    self.actions?.onOpenAISummary(info, self.headerPayload.cid)
                }
            )
            return cell

        case .creatorActions(let model):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoCreatorActionsCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoCreatorActionsCell else { return UICollectionViewCell() }
            cell.configure(
                model: model,
                onOpenUser: { [weak self] in self?.actions?.onOpenUser(model.ownerMid) },
                onToggleFollow: { [weak self] in self?.actions?.onToggleFollow() },
                onToggleLike: { [weak self] in self?.actions?.onToggleLike() },
                onTripleCombo: { [weak self] in self?.actions?.onTripleCombo() },
                onTapCoin: { [weak self, weak cell] in self?.handleCoinTap(sourceView: cell?.coinAnchorView) },
                onTapFavorite: { [weak self] in self?.actions?.onPresentFavorite() },
                onTapShare: { [weak self] in
                    guard let self, let info = self.headerPayload.info else { return }
                    self.actions?.onShare(info)
                },
                onToggleWatchLater: { [weak self] in self?.actions?.onToggleWatchLater() }
            )
            return cell

        case .jointCreators:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoJointCreatorsCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoJointCreatorsCell else { return UICollectionViewCell() }
            cell.configure(
                staff: headerPayload.staff,
                horizontalInset: horizontalInset,
                onOpenUser: { [weak self] mid in self?.actions?.onOpenUser(mid) }
            )
            return cell

        case .description:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoDescriptionCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoDescriptionCell else { return UICollectionViewCell() }
            cell.configure(
                desc: headerPayload.desc,
                descLinks: headerPayload.descLinks,
                musicTags: headerPayload.musicTags,
                normalTags: headerPayload.normalTags,
                horizontalInset: horizontalInset,
                onToggleCollapse: { [weak self] in self?.actions?.onToggleDescription() },
                onOpenURL: { [weak self] url in self?.actions?.onOpenURL(url) },
                onSelectMusic: { [weak self] dest in self?.actions?.onSelectMusic(dest) },
                onSelectTag: { [weak self] tag in self?.actions?.onSelectTag(tag) }
            )
            return cell

        case .partsBar(let model):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoDockedEpisodeBarCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoDockedEpisodeBarCell else { return UICollectionViewCell() }
            cell.configure(model: model) { [weak self] in self?.actions?.onOpenPartsSheet() }
            return cell

        case .seasonBar(let model):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoDockedEpisodeBarCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoDockedEpisodeBarCell else { return UICollectionViewCell() }
            cell.configure(model: model) { [weak self] in self?.actions?.onOpenSeasonSheet() }
            return cell

        case .hotComments(let model):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: UIKitVideoHotCommentsCardCell.reuseIdentifier,
                for: indexPath
            ) as? UIKitVideoHotCommentsCardCell else { return UICollectionViewCell() }
            cell.configure(model: model) { [weak self] in self?.actions?.onOpenComments() }
            return cell
        }
    }

    private func relatedCell(for indexPath: IndexPath) -> UICollectionViewCell {
        let width = effectiveContainerWidth()
        lastAppliedRelatedWidth = width
        let colWidth = cardColumnWidth(for: width)
        switch relatedState {
        case .empty:
            return UICollectionViewCell()

        case .placeholder:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: Self.skeletonCellReuseID,
                for: indexPath
            ) as? UIKitGridSkeletonCell else {
                return UICollectionViewCell()
            }
            cell.configure(
                columnWidth: colWidth,
                coverPresentation: coverPresentation,
                accessibilityLabel: nil
            )
            return cell

        case .content(let videos):
            guard indexPath.item < videos.count,
                  let cell = collectionView.dequeueReusableCell(
                      withReuseIdentifier: Self.videoCellReuseID,
                      for: indexPath
                  ) as? UIKitGridVideoCell else {
                return UICollectionViewCell()
            }
            let video = videos[indexPath.item]
            cell.configure(
                UIKitGridVideoCell.Model(
                    title: video.title,
                    sources: VideoCoverSources(
                        widescreen: video.pic,
                        fourByThree: video.mobileCoverURL
                    ),
                    duration: video.duration,
                    ownerName: video.owner.name,
                    viewCount: video.stat.view,
                    columnWidth: colWidth,
                    coverPresentation: coverPresentation
                )
            )
            return cell
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionHeader,
              indexPath.section == Section.related.rawValue,
              let header = collectionView.dequeueReusableSupplementaryView(
                  ofKind: kind,
                  withReuseIdentifier: UIKitVideoRelatedHeaderView.reuseIdentifier,
                  for: indexPath
              ) as? UIKitVideoRelatedHeaderView else {
            return UICollectionReusableView()
        }
        header.configure(title: String(localized: "Related"))
        return header
    }

    // MARK: - UICollectionViewDataSourcePrefetching

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
            self?.relatedCoverRequests(for: indexPath) ?? []
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }

    private func relatedCoverRequests(for indexPath: IndexPath) -> [UIKitCoverPipeline.CoverRequest] {
        guard indexPath.section == Section.related.rawValue,
              case .content(let videos) = relatedState,
              indexPath.item < videos.count else { return [] }
        let video = videos[indexPath.item]
        let colWidth = cardColumnWidth(for: effectiveContainerWidth())
        let box = coverPresentation.size(width: max(1, colWidth))
        return [
            UIKitCoverPipeline.request(
                sources: VideoCoverSources(widescreen: video.pic, fourByThree: video.mobileCoverURL),
                drawnBox: box,
                presentation: coverPresentation,
                scale: max(1, traitCollection.displayScale)
            )
        ]
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if cell is UIKitGridSkeletonCell {
            Self.applySkeletonPulse(to: cell.contentView)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if cell is UIKitGridSkeletonCell {
            Self.removeSkeletonPulse(from: cell.contentView)
        }
    }

    static func applySkeletonPulse(to view: UIView) {
        let key = "gridSkeletonPulse"
        guard !UIAccessibility.isReduceMotionEnabled else {
            view.layer.removeAnimation(forKey: key)
            view.alpha = 0.85
            return
        }
        guard view.layer.animation(forKey: key) == nil else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 0.85
        anim.toValue = 0.45
        anim.duration = 0.95
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer.add(anim, forKey: key)
    }

    static func removeSkeletonPulse(from view: UIView) {
        view.layer.removeAnimation(forKey: "gridSkeletonPulse")
        view.alpha = 1.0
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.section == Section.related.rawValue,
              case .content(let videos) = relatedState,
              indexPath.item < videos.count else { return }
        let video = videos[indexPath.item]
        let target = VideoDetailRouteTargetFactory.relatedTarget(for: video).withoutZoom
        onSelectVideo?(target)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              indexPath.section == Section.related.rawValue,
              case .content(let videos) = relatedState,
              indexPath.item < videos.count else { return nil }
        return Self.contextMenuConfiguration(for: videos[indexPath.item])
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        Self.makeGridContextMenuPreview(in: collectionView, at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        Self.makeGridContextMenuPreview(in: collectionView, at: indexPath)
    }

    static func makeGridContextMenuPreview(
        in collectionView: UICollectionView,
        at indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let gridCell = collectionView.cellForItem(at: indexPath) as? UIKitGridVideoCell else {
            return nil
        }
        gridCell.resetHighlightForContextMenu()
        let previewView = gridCell.contextMenuPreviewView
        guard previewView.window != nil, previewView.bounds.width > 1, previewView.bounds.height > 1 else {
            return nil
        }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
            roundedRect: previewView.bounds,
            cornerRadius: gridCell.contextMenuPreviewCornerRadius
        )
        return UITargetedPreview(view: previewView, parameters: parameters)
    }

    static func contextMenuConfiguration(for video: VideoCard) -> UIContextMenuConfiguration {
        let target = VideoCardContextMenuTarget(
            aid: video.aid,
            bvid: video.bvid,
            title: video.title,
            ownerMid: video.owner.mid,
            ownerName: video.owner.name,
            ownerFace: video.owner.face
        )
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var actions: [UIAction] = []
            if AuthManager.shared.isLoggedIn {
                actions.append(
                    UIAction(
                        title: String(localized: "Not Interested"),
                        image: UIImage(systemName: "hand.thumbsdown")
                    ) { _ in
                        VideoCardContextMenuBuilder.performCloudDislike(target)
                    }
                )
            }
            actions.append(
                UIAction(
                    title: String(localized: "Locally Hide This Video"),
                    image: UIImage(systemName: "eye.slash")
                ) { _ in
                    VideoCardContextMenuBuilder.performLocalHideVideo(target)
                }
            )
            if video.owner.mid > 0 {
                let trimmed = video.owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = trimmed.isEmpty ? "UID \(video.owner.mid)" : trimmed
                actions.append(
                    UIAction(
                        title: String(format: String(localized: "Locally Block UP: %@"), displayName),
                        image: UIImage(systemName: "person.slash"),
                        attributes: .destructive
                    ) { _ in
                        VideoCardContextMenuBuilder.performLocalBlockUP(
                            mid: video.owner.mid,
                            name: displayName,
                            face: video.owner.face
                        )
                    }
                )
            }
            return UIMenu(children: actions)
        }
    }
}

// MARK: - Horizontal Related Shelf (Wide / iPad Layout)

struct UIKitVideoRelatedShelfView: UIViewControllerRepresentable {
    let relatedState: UIKitVideoRelatedState
    let cardWidth: CGFloat
    let horizontalInset: CGFloat
    let coverPresentation: CoverPresentation
    let onSelectVideo: (VideoRouteTarget) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> VideoRelatedShelfViewController {
        VideoRelatedShelfViewController()
    }

    func updateUIViewController(_ controller: VideoRelatedShelfViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            relatedState: relatedState,
            cardWidth: cardWidth,
            horizontalInset: horizontalInset,
            coverPresentation: coverPresentation,
            onSelectVideo: onSelectVideo
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: VideoRelatedShelfViewController, context: Context) -> CGSize? {
        let width = proposal.width ?? uiViewController.view.bounds.width
        let height = uiViewController.estimatedShelfHeight(cardWidth: cardWidth, coverPresentation: coverPresentation)
        return CGSize(width: width.isFinite && width > 0 ? width : 320, height: height)
    }
}

@MainActor
final class VideoRelatedShelfViewController: UIViewController,
    UICollectionViewDataSource, UICollectionViewDelegate
{
    private static let videoCellID = "ShelfGridVideoCell"
    private static let skeletonCellID = "ShelfGridSkeletonCell"

    private var collectionView: UICollectionView!
    private var relatedState: UIKitVideoRelatedState = .empty
    private var cardWidth: CGFloat = VideoDetailLayoutMetrics.shelfCardWidth
    private var horizontalInset: CGFloat = 16
    private var coverPresentation: CoverPresentation = CoverPresentationStore.shared.presentation
    private var lastContentSignature: [String] = []
    private var onSelectVideo: ((VideoRouteTarget) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 16
        layout.minimumInteritemSpacing = 16

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.scrollsToTop = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        collectionView.register(UIKitGridVideoCell.self, forCellWithReuseIdentifier: Self.videoCellID)
        collectionView.register(UIKitGridSkeletonCell.self, forCellWithReuseIdentifier: Self.skeletonCellID)

        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func estimatedShelfHeight(cardWidth: CGFloat, coverPresentation: CoverPresentation) -> CGFloat {
        let coverHeight = coverPresentation.size(width: max(1, cardWidth)).height
        let titleFont = UIKitFeedFont.font(for: .cardTitle, weight: .medium, traitCollection: traitCollection)
        let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traitCollection)
        return ceil(coverHeight + 6 + titleFont.lineHeight * 2 + 4 + metaFont.lineHeight + 6)
    }

    func update(
        relatedState: UIKitVideoRelatedState,
        cardWidth: CGFloat,
        horizontalInset: CGFloat,
        coverPresentation: CoverPresentation,
        onSelectVideo: @escaping (VideoRouteTarget) -> Void
    ) {
        loadViewIfNeeded()
        self.onSelectVideo = onSelectVideo

        let changed = self.relatedState != relatedState
            || abs(self.cardWidth - cardWidth) > 0.5
            || abs(self.horizontalInset - horizontalInset) > 0.5
            || self.coverPresentation != coverPresentation

        let nextContentSignature: [String] = switch relatedState {
        case .content(let videos): videos.prefix(4).map(\.bvid)
        case .empty, .placeholder: []
        }
        let datasetSwitched = !nextContentSignature.isEmpty && nextContentSignature != lastContentSignature
        if !nextContentSignature.isEmpty {
            lastContentSignature = nextContentSignature
        }

        self.relatedState = relatedState
        self.cardWidth = cardWidth
        self.horizontalInset = horizontalInset
        self.coverPresentation = coverPresentation

        if let flow = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            let contentHeight = estimatedShelfHeight(cardWidth: cardWidth, coverPresentation: coverPresentation)
            if case .placeholder = relatedState {
                let coverHeight = coverPresentation.size(width: max(1, cardWidth)).height
                let skeletonHeight = ceil(coverHeight + 42)
                flow.itemSize = CGSize(width: max(80, cardWidth), height: max(60, skeletonHeight))
                flow.sectionInset = UIEdgeInsets(
                    top: 0,
                    left: horizontalInset,
                    bottom: max(0, contentHeight - skeletonHeight),
                    right: horizontalInset
                )
            } else {
                flow.itemSize = CGSize(width: max(80, cardWidth), height: max(100, contentHeight))
                flow.sectionInset = UIEdgeInsets(top: 0, left: horizontalInset, bottom: 0, right: horizontalInset)
            }
        }

        if case .placeholder = relatedState {
            collectionView.isScrollEnabled = false
        } else {
            collectionView.isScrollEnabled = true
        }

        guard changed else { return }
        UIView.performWithoutAnimation {
            collectionView.reloadData()
            if datasetSwitched {
                collectionView.setContentOffset(.zero, animated: false)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch relatedState {
        case .empty: 0
        case .placeholder(let count): count
        case .content(let videos): videos.count
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        switch relatedState {
        case .empty:
            return UICollectionViewCell()
        case .placeholder:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: Self.skeletonCellID,
                for: indexPath
            ) as? UIKitGridSkeletonCell else {
                return UICollectionViewCell()
            }
            cell.configure(
                columnWidth: cardWidth,
                coverPresentation: coverPresentation,
                accessibilityLabel: nil
            )
            return cell
        case .content(let videos):
            guard indexPath.item < videos.count,
                  let cell = collectionView.dequeueReusableCell(
                      withReuseIdentifier: Self.videoCellID,
                      for: indexPath
                  ) as? UIKitGridVideoCell else {
                return UICollectionViewCell()
            }
            let video = videos[indexPath.item]
            cell.configure(
                UIKitGridVideoCell.Model(
                    title: video.title,
                    sources: VideoCoverSources(
                        widescreen: video.pic,
                        fourByThree: video.mobileCoverURL
                    ),
                    duration: video.duration,
                    ownerName: video.owner.name,
                    viewCount: video.stat.view,
                    columnWidth: cardWidth,
                    coverPresentation: coverPresentation
                )
            )
            return cell
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if cell is UIKitGridSkeletonCell {
            VideoDetailCollectionViewController.applySkeletonPulse(to: cell.contentView)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if cell is UIKitGridSkeletonCell {
            VideoDetailCollectionViewController.removeSkeletonPulse(from: cell.contentView)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard case .content(let videos) = relatedState, indexPath.item < videos.count else { return }
        let target = VideoDetailRouteTargetFactory.relatedTarget(for: videos[indexPath.item]).withoutZoom
        onSelectVideo?(target)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              case .content(let videos) = relatedState,
              indexPath.item < videos.count else { return nil }
        return VideoDetailCollectionViewController.contextMenuConfiguration(for: videos[indexPath.item])
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        VideoDetailCollectionViewController.makeGridContextMenuPreview(in: collectionView, at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        VideoDetailCollectionViewController.makeGridContextMenuPreview(in: collectionView, at: indexPath)
    }
}

// MARK: - Related Section Header

@MainActor
private final class UIKitVideoRelatedHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "UIKitVideoRelatedHeaderView"
    private let divider = UIView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        divider.backgroundColor = UIColor.separator.withAlphaComponent(0.24)
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)

        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: UIKitFeedLayoutMetrics.hairlineWidth),
            titleLabel.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 16),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.font = UIKitFeedFont.systemFont(textStyle: .title3, weight: .bold, traitCollection: traitCollection)
        titleLabel.text = title
    }
}

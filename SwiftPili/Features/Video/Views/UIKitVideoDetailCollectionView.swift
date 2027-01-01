import UIKit

// MARK: - Pure Value Models for Zero-Hosting Video Detail Collection View

enum UIKitVideoRelatedState: Equatable {
	case empty
	case placeholder(count: Int)
	case content([VideoCard])
	case offline([OfflineDiscoveryItem])

	static func == (lhs: Self, rhs: Self) -> Bool {
		switch (lhs, rhs) {
		case (.empty, .empty):
			return true
		case (.placeholder(let a), .placeholder(let b)):
			return a == b
		case (.offline(let lhs), .offline(let rhs)):
			return lhs == rhs
		case (.content(let a), .content(let b)):
			guard a.count == b.count else { return false }
			return zip(a, b).allSatisfy { l, r in
				l.bvid == r.bvid && l.aid == r.aid && l.title == r.title
					&& l.pic == r.pic && l.stat.view == r.stat.view && l.duration == r.duration
					&& l.mobileCoverURL == r.mobileCoverURL && l.owner.mid == r.owner.mid
					&& l.owner.name == r.owner.name && l.owner.face == r.owner.face
			}
		default:
			return false
		}
	}
}

enum UIKitVideoDetailHeaderRow: Equatable {
	struct TagSignature: Equatable {
		let id: String
		let name: String
		let jump: String?

		init(_ tag: VideoTag) {
			id = tag.id
			name = tag.tagName
			jump = tag.jumpUrl
		}
	}

	struct MusicTagSignature: Equatable {
		let tagID: String
		let tagName: String
		let destination: MusicDestination?
	}

	case unavailable(symbolName: String, title: String, message: String, isRetryable: Bool)
	case skeleton(previewTitle: String, previewOwnerName: String)
	case titleStats(UIKitVideoTitleStatsCell.Model)
	case creatorActions(UIKitVideoCreatorActionsCell.Model)
	case offlineActions(OfflineCreatorRow)
	case jointCreators(staffSignature: [VideoInfo.StaffMember], horizontalInset: CGFloat)
	case description(
		descSignature: String,
		descLinks: [String: URL],
		musicTags: [MusicTagSignature],
		tags: [TagSignature],
		horizontalInset: CGFloat
	)
	case partsBar(VideoEpisodeCardCell.Model)
	case seasonBar(VideoEpisodeCardCell.Model)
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
	var offline: OfflineDetailActions? = nil
}

// MARK: - Pure UIKit Video Detail Collection View (0 UIHostingController)

/// Section 0 contains metadata. Section 1 is a grid on phones and a shelf on wide stages.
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

	private let scrollClipView = UIView()
	private(set) var collectionView: UICollectionView!
	private var appliedClipTop: CGFloat = 0
	private let prefetchCoordinator = UIKitPrefetchCoordinator()
	private var presentation: DetailStagePresentation?
	private var onHeroHeight: ((CGFloat) -> Void)?
	private var reportedHeight: CGFloat = 0
	private let topScrimLayer = CAGradientLayer()
	private var hasTranslucentBackdrop = false
	private var isScrolledPastTop = false
	var onScrollSettled: (() -> Void)?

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
	private var batchRevision: UInt64 = 0

	private var hasAppliedInitialTopInset = false
	private struct ReadingPosition {
		let aid: Int
		let cid: Int
		let account: UUID
		let distance: CGFloat
		let card: (id: Int, top: CGFloat)?
	}
	private var suspended = false
	private var readingPosition: ReadingPosition?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
		collectionView.backgroundColor = .clear
		collectionView.alwaysBounceVertical = true
		collectionView.showsVerticalScrollIndicator = true
		collectionView.clipsToBounds = true
		collectionView.contentInsetAdjustmentBehavior = .never
		collectionView.registerUnavailableCell()
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.prefetchDataSource = self
		collectionView.translatesAutoresizingMaskIntoConstraints = true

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
			VideoEpisodeCardCell.self,
			forCellWithReuseIdentifier: VideoEpisodeCardCell.reuseIdentifier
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

		scrollClipView.backgroundColor = .clear
		scrollClipView.clipsToBounds = true
		view.addSubview(scrollClipView)
		scrollClipView.addSubview(collectionView)
		topScrimLayer.startPoint = CGPoint(x: 0.5, y: 0)
		topScrimLayer.endPoint = CGPoint(x: 0.5, y: 1)
		topScrimLayer.isHidden = true
		view.layer.addSublayer(topScrimLayer)
		updateTopScrimColors()

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
			UITraitUserInterfaceStyle.self,
		]) { (self: VideoDetailCollectionViewController, _) in
			self.updateTopScrimColors()
			self.reconfigureVisibleCellsForTraitChange()
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		prefetchCoordinator.cancelAll()
	}

	func detach() {
		interruptBatchUpdate()
		readingPosition = nil
		prefetchCoordinator.endScrolling()
		prefetchCoordinator.cancelAll()
		onScrollOffset = nil
		onScrollSettled = nil
		onHeroHeight = nil
		onSelectVideo = nil
		actions = nil
		headerPayload.offline = nil
	}

	func setHasTranslucentBackdrop(_ translucent: Bool) {
		guard hasTranslucentBackdrop != translucent else { return }
		hasTranslucentBackdrop = translucent
		updateTopScrimVisibility(force: true)
	}

	private func layoutCollectionFrame() {
		let clip = max(0, min(appliedClipTop, view.bounds.height))
		let clipFrame = CGRect(x: 0, y: clip, width: view.bounds.width, height: max(0, view.bounds.height - clip))
		if scrollClipView.frame != clipFrame {
			scrollClipView.frame = clipFrame
		}
		if scrollClipView.bounds.origin.y != clip {
			scrollClipView.bounds.origin.y = clip
		}
		// Keep collectionView's frame completely fixed while scrollClipView shifts its
		// clip window, so condensing a portrait video never calls UIScrollView.setFrame
		// or invalidates CompositionalLayout.
		let target = CGRect(origin: .zero, size: view.bounds.size)
		if collectionView.frame != target {
			collectionView.frame = target
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		layoutCollectionFrame()

		if let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout {
			let reference: UIContentInsetsReference = view.usesFoldingDetailLayout ? .none : .safeArea
			if layout.configuration.contentInsetsReference != reference {
				let configuration = layout.configuration
				configuration.contentInsetsReference = reference
				layout.configuration = configuration
			}
		}
		let width = collectionView.bounds.width
		guard width > 1 else { return }
		if !suspended, readingPosition != nil { resumeReading() }
		updateTopScrimGeometry()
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

	private func reconfigureVisibleCellsForTraitChange() {
		UIView.performWithoutAnimation {
			for indexPath in collectionView.indexPathsForVisibleItems where indexPath.section == Section.header.rawValue {
				guard headerRows.indices.contains(indexPath.item),
					  let cell = collectionView.cellForItem(at: indexPath) else { continue }
				reconfigureHeaderCell(cell, with: headerRows[indexPath.item], animated: false)
			}
			let headerKind = UICollectionView.elementKindSectionHeader
			for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: headerKind)
			where indexPath.section == Section.related.rawValue {
				guard let header = collectionView.supplementaryView(forElementKind: headerKind, at: indexPath)
					as? UIKitVideoRelatedHeaderView else { continue }
				if case .offline = relatedState {
					header.configure(title: String(localized: "More Offline Videos"))
				} else {
					header.configure(title: String(localized: "Related"))
				}
			}
			let width = effectiveContainerWidth()
			if width > 1 {
				reconfigureVisibleRelatedCells(forWidth: width)
			}
			collectionView.collectionViewLayout.invalidateLayout()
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
			case (let videoCell as UIKitGridVideoCell, .offline(let items)) where items.indices.contains(indexPath.item):
				videoCell.configure(offline: items[indexPath.item], columnWidth: colWidth, coverPresentation: coverPresentation)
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

	func suspendForBackground() {
		guard isViewLoaded, !suspended else { return }
		suspended = true
		prefetchCoordinator.cancelAll()
		guard readingPosition == nil, presentation == nil, let aid = headerPayload.info?.aid else { return }
		let distance = collectionView.contentOffset.y + collectionView.contentInset.top
		guard distance.isFinite, distance > 1 else { return }
		var card: (id: Int, top: CGFloat)?
		if case .content(let videos) = relatedState,
		   let anchor = topVisibleAnchor(), anchor.path.section == Section.related.rawValue,
		   videos.indices.contains(anchor.path.item) {
			card = (videos[anchor.path.item].aid, anchor.top)
		}
		readingPosition = ReadingPosition(aid: aid, cid: headerPayload.cid, account: AuthManager.shared.sessionGeneration,
										  distance: distance, card: card)
	}

	private func resumeReading() {
		defer { reportScrollOffsetIfNeeded() }
		guard let position = readingPosition else { return }
		guard presentation == nil, position.aid == headerPayload.info?.aid, position.cid == headerPayload.cid,
			  position.account == AuthManager.shared.sessionGeneration,
			  !collectionView.isTracking, !collectionView.isDragging else {
			readingPosition = nil
			return
		}
		// The first foreground update can precede the window's first usable layout.
		guard collectionView.bounds.width > 1, collectionView.bounds.height > 1 else { return }
		readingPosition = nil
		UIView.performWithoutAnimation {
			collectionView.layoutIfNeeded()
			let inset = collectionView.contentInset
			var y = position.distance - inset.top
			if let card = position.card, case .content(let videos) = relatedState,
			   let index = videos.firstIndex(where: { $0.aid == card.id }),
			   let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: Section.related.rawValue))?.frame {
				y = frame.minY - card.top - appliedClipTop
			}
			let limit = collectionView.contentSize.height + inset.bottom - collectionView.bounds.height
			y = max(-inset.top, min(y, limit))
			if abs(y - collectionView.contentOffset.y) > 0.5 {
				collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
			}
		}
	}

	func update(
		presentation: DetailStagePresentation?,
		onHeroHeight: @escaping (CGFloat) -> Void,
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
		onSelectVideo: ((VideoRouteTarget) -> Void)?,
		actions: UIKitVideoDetailActions?
	) {
		loadViewIfNeeded()
		let presentationChanged = self.presentation != presentation
		self.presentation = presentation
		self.onHeroHeight = onHeroHeight
		if presentationChanged {
			reportedHeight = 0
			lastReportedOffset = .nan
			collectionView.showsVerticalScrollIndicator = presentation == nil
			view.setNeedsLayout()
		}
		self.onScrollOffset = onScrollOffset
		self.onSelectVideo = onSelectVideo
		self.actions = actions
		self.headerPayload = headerPayload

		var horizontalInsetChanged = false
		if abs(self.horizontalInset - horizontalInset) > 0.5 {
			self.horizontalInset = horizontalInset
			horizontalInsetChanged = true
		}
		let layoutChanged = horizontalInsetChanged || presentationChanged
		if abs(self.bottomSpacer - bottomSpacer) > 0.5 {
			self.bottomSpacer = bottomSpacer
			if abs(collectionView.contentInset.bottom - bottomSpacer) > 0.5 {
				collectionView.contentInset.bottom = bottomSpacer
				collectionView.verticalScrollIndicatorInsets.bottom = bottomSpacer
			}
		}

		let reduceMotion = UIAccessibility.isReduceMotionEnabled
		applyGeometry(topInset: topInset, fadeTopInset: fadeTopInset,
					  presentationChanged: presentationChanged, animated: true)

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

		if presentationChanged || (headerChanged && relatedChanged) {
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
			interruptBatchUpdate()
			readingPosition = nil
			lastScrollToTopTrigger = scrollToTopTrigger
			collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.contentInset.top), animated: false)
			reportScrollOffsetIfNeeded()
		}
		if suspended {
			if readingPosition != nil { view.layoutIfNeeded() }
			suspended = false
			resumeReading()
		}
	}

	@discardableResult
	private func beginBatchUpdate() -> UInt64 {
		batchRevision &+= 1
		isApplyingBatchUpdate = true
		return batchRevision
	}

	private func interruptBatchUpdate() {
		batchRevision &+= 1
		isApplyingBatchUpdate = false
	}

	/// Applies the top inset and clip. `animated: false` follows the finger during a scroll:
	/// it never animates and leaves the layout pass to the run loop.
	func applyGeometry(topInset: CGFloat, fadeTopInset: CGFloat, presentationChanged: Bool = false,
					   animated: Bool) {
		loadViewIfNeeded()
		let presentation = self.presentation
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
		guard topInsetChanged || fadeChanged || presentationChanged || !hasAppliedInitialTopInset else { return }
		let gap = presentation.map { DetailStageLayout.contentGap(for: $0) } ?? DetailPlayerGeometry.contentTopGap
		let nextClipTop = max(0, self.fadeTopInset - gap)
		let nextContentTopInset = max(0, self.topInset)
		let previousContentTopInset = collectionView.contentInset.top

		let isActivelyScrolling = !animated
			|| collectionView.isTracking
			|| collectionView.isDragging
			|| collectionView.isDecelerating
		let wasAtRestingTop = !hasAppliedInitialTopInset
			|| (!isActivelyScrolling && abs(collectionView.contentOffset.y + previousContentTopInset) < 2.0)
		let shouldAnimateTopChange = animated
			&& !isActivelyScrolling
			&& hasAppliedInitialTopInset
			&& topInsetChanged
			&& !fadeChanged
			&& previousTopInset > 0.5
			&& !UIAccessibility.isReduceMotionEnabled
			&& view.window != nil
			&& collectionView.bounds.height > 1
		hasAppliedInitialTopInset = true
		appliedClipTop = nextClipTop

		let apply = {
			self.layoutCollectionFrame()
			self.updateTopScrimGeometry()
			if abs(self.collectionView.contentInset.top - nextContentTopInset) > 0.5 {
				self.collectionView.contentInset.top = nextContentTopInset
			}
			let indicatorTop = max(nextClipTop, 0)
			if abs(self.collectionView.verticalScrollIndicatorInsets.top - indicatorTop) > 0.5 {
				self.collectionView.verticalScrollIndicatorInsets.top = indicatorTop
			}
			if wasAtRestingTop || presentationChanged {
				self.collectionView.contentOffset = CGPoint(x: 0, y: -nextContentTopInset)
			}
			self.updateTopScrimVisibility(force: true)
		}

		let revision = beginBatchUpdate()
		if shouldAnimateTopChange {
			UIView.animate(
				withDuration: 0.22,
				delay: 0,
				options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction]
			) {
				apply()
			} completion: { [weak self] _ in
				MainActor.assumeIsolated {
					if let self, self.batchRevision == revision { self.isApplyingBatchUpdate = false }
				}
			}
		} else {
			UIView.performWithoutAnimation { apply() }
			isApplyingBatchUpdate = false
		}
	}

	// MARK: - Animated Section 0 Diffing

	private enum HeaderRowKind: Equatable {
		case unavailable, skeleton, titleStats, creatorActions, offlineActions, jointCreators, description, partsBar, seasonBar, hotComments

		init(_ row: UIKitVideoDetailHeaderRow) {
			switch row {
			case .unavailable: self = .unavailable
			case .skeleton: self = .skeleton
			case .titleStats: self = .titleStats
			case .creatorActions: self = .creatorActions
			case .offlineActions: self = .offlineActions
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

	static func headerRowHeightMayChange(
		from old: UIKitVideoDetailHeaderRow,
		to new: UIKitVideoDetailHeaderRow
	) -> Bool {
		switch (old, new) {
		case (.creatorActions(let a), .creatorActions(let b)):
			return a.presentation != b.presentation || a.singleRow != b.singleRow
				|| a.hidesInlineActions != b.hidesInlineActions
				|| a.heroTitle?.title != b.heroTitle?.title
				|| (a.heroTitle?.collection != nil) != (b.heroTitle?.collection != nil)
		case (.offlineActions(let before), .offlineActions(let after)):
			return before.title.horizontalInset != after.title.horizontalInset || before.columnWidth != after.columnWidth
				|| before.hidesInlineActions != after.hidesInlineActions
				|| before.title.title != after.title.title || before.title.isExpanded != after.title.isExpanded
		case (.jointCreators(let a, _), .jointCreators(let b, _)):
			// A role line makes its chip taller than the avatar at larger text sizes.
			return a.contains { !$0.title.isEmpty } != b.contains { !$0.title.isEmpty }
		case (.titleStats(let a), .titleStats(let b)):
			return a.title != b.title
				|| a.showsTitle != b.showsTitle
				|| (a.collection != nil) != (b.collection != nil)
				|| a.isExpanded != b.isExpanded
				|| (a.aiSummarySectionCount != nil) != (b.aiSummarySectionCount != nil)
				|| abs(a.horizontalInset - b.horizontalInset) > 0.5
		case (.hotComments(let a), .hotComments(let b)):
			let oldSkeleton = a.previews.isEmpty && a.isLoading && a.total > 0
			let newSkeleton = b.previews.isEmpty && b.isLoading && b.total > 0
			let oldEmptyLoading = a.previews.isEmpty && a.isLoading && a.total == 0
			let newEmptyLoading = b.previews.isEmpty && b.isLoading && b.total == 0
			let oldFailed = a.previews.isEmpty && !a.isLoading && a.loadFailed
			let newFailed = b.previews.isEmpty && !b.isLoading && b.loadFailed
			return a.previews.count != b.previews.count
				|| oldSkeleton != newSkeleton
				|| (oldSkeleton && newSkeleton && min(2, a.total) != min(2, b.total))
				|| oldEmptyLoading != newEmptyLoading
				|| oldFailed != newFailed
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
			var resizedRowsOnScreen = true
			var resizedCells: [UICollectionViewCell] = []
			for idx in newRows.indices where oldRows[idx] != newRows[idx] {
				let path = IndexPath(item: idx, section: Section.header.rawValue)
				let cell = collectionView.cellForItem(at: path)
				if let cell {
					reconfigureHeaderCell(cell, with: newRows[idx], animated: !reduceMotion)
				}
				if Self.headerRowHeightMayChange(from: oldRows[idx], to: newRows[idx]) {
					needsHeightRefresh = true
					if let cell {
						resizedCells.append(cell)
					} else {
						resizedRowsOnScreen = false
					}
				}
			}
			let isScrolling = collectionView.isDragging || collectionView.isDecelerating
			if layoutChanged {
				UIView.performWithoutAnimation {
					collectionView.collectionViewLayout.invalidateLayout()
				}
			} else if needsHeightRefresh {
				let heightChanged = !resizedRowsOnScreen || resizedCells.contains { cell in
					let targetWidth = cell.contentView.bounds.width
					guard targetWidth > 0, cell.bounds.height > 0 else { return true }
					let fitted = cell.contentView.systemLayoutSizeFitting(
						CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
						withHorizontalFittingPriority: .required,
						verticalFittingPriority: .fittingSizeLevel
					).height
					return abs(fitted - cell.bounds.height) > 0.5
				}
				guard heightChanged else { return }
				if isScrolling || !resizedRowsOnScreen {
					// Late data must not push the cards the user is scrolling: animate only a row
					// that is on screen while the list is at rest.
					refreshHeaderHeightsKeepingPosition()
				} else {
					let revision = beginBatchUpdate()
					if reduceMotion {
						UIView.performWithoutAnimation {
							collectionView.performBatchUpdates(nil)
						}
						isApplyingBatchUpdate = false
					} else {
						collectionView.performBatchUpdates(nil) { [weak self] _ in
							MainActor.assumeIsolated {
								if let self, self.batchRevision == revision { self.isApplyingBatchUpdate = false }
							}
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

				let revision = beginBatchUpdate()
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
						guard let self, self.batchRevision == revision else { return }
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

	/// The first item whose top edge is on screen, with that edge's distance below the top of the list.
	private func topVisibleAnchor() -> (path: IndexPath, top: CGFloat)? {
		let visibleTop = collectionView.contentOffset.y + appliedClipTop
		var entered: (path: IndexPath, top: CGFloat)?
		var clipped: (path: IndexPath, top: CGFloat)?
		for path in collectionView.indexPathsForVisibleItems {
			guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { continue }
			let top = frame.minY - visibleTop
			if top >= -0.5 {
				if entered.map({ top < $0.top }) ?? true { entered = (path, top) }
			} else if clipped.map({ top > $0.top }) ?? true {
				clipped = (path, top)
			}
		}
		return entered ?? clipped
	}

	/// Re-measures the header rows in one step and keeps the anchor item where it was on screen,
	/// so rows above it grow or shrink out of view instead of moving the content below.
	private func refreshHeaderHeightsKeepingPosition() {
		let anchor = topVisibleAnchor()
		var shifted = false
		beginBatchUpdate()
		UIView.performWithoutAnimation {
			collectionView.performBatchUpdates(nil)
			collectionView.layoutIfNeeded()
			if let anchor, let frame = collectionView.layoutAttributesForItem(at: anchor.path)?.frame {
				let shift = frame.minY - (collectionView.contentOffset.y + appliedClipTop) - anchor.top
				if abs(shift) > 0.5 {
					collectionView.contentOffset.y += shift
					shifted = true
				}
			}
		}
		isApplyingBatchUpdate = false
		// The scrolled distance changed with the anchor; keep the player and saved page offset in step.
		if shifted { reportScrollOffsetIfNeeded() }
	}

	private func toggleDescription() {
		if let offline = headerPayload.offline { offline.onToggleDescription() }
		else { actions?.onToggleDescription() }
	}

	private func reconfigureHeaderCell(
		_ cell: UICollectionViewCell,
		with row: UIKitVideoDetailHeaderRow,
		animated: Bool
	) {
		if let creator = cell as? UIKitVideoCreatorActionsCell {
			creator.onHeroHeight = { [weak self, weak creator] height in
				Task { @MainActor in
					guard let self, self.presentation == .hero, let creator,
						  self.collectionView.indexPath(for: creator)?.item == 0,
						  abs(creator.bounds.height - height) < 1, abs(self.reportedHeight - height) >= 1 else { return }
					self.reportedHeight = height
					self.onHeroHeight?(height)
				}
			}
		}
		switch (cell, row) {
		case (let c as UIKitVideoTitleStatsCell, .titleStats(let model)):
			c.configure(
				model: model,
				animated: animated,
				onToggleDescription: { [weak self] in self?.toggleDescription() },
				onOpenAISummary: { [weak self] in
					guard let self, let info = self.headerPayload.info else { return }
					self.actions?.onOpenAISummary(info, self.headerPayload.cid)
				},
				onOpenCollection: { [weak self] in self?.actions?.onOpenSeasonSheet() }
			)
		case (let creator as UIKitVideoCreatorActionsCell, .offlineActions(let row)):
			headerPayload.offline?.configureCreator(creator, row)
		case (let c as UIKitVideoCreatorActionsCell, .creatorActions(let model)):
			c.onToggleTitle = { [weak self] in self?.toggleDescription() }
			c.onOpenCollection = { [weak self] in self?.actions?.onOpenSeasonSheet() }
			c.onComments = { [weak self] in self?.actions?.onOpenComments() }
			c.configure(
				model: model,
				animated: animated,
				onOpenUser: { [weak self] in self?.actions?.onOpenUser(model.ownerMid) },
				onToggleFollow: { [weak self] in self?.actions?.onToggleFollow() },
				onToggleLike: { [weak self] in self?.actions?.onToggleLike() },
				onToggleDislike: { [weak self] in self?.actions?.onToggleDislike?() },
				onTripleCombo: { [weak self] in self?.actions?.onTripleCombo() },
				onTapCoin: { [weak self, weak c] in self?.handleCoinTap(sourceView: c?.coinAnchorView) },
				onTapFavorite: { [weak self] in self?.actions?.onPresentFavorite() },
				onLongPressFavorite: { [weak self] in
					guard let actions = self?.actions else { return }
					(actions.onLongPressFavorite ?? actions.onPresentFavorite)()
				},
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
				onToggleCollapse: { [weak self] in self?.toggleDescription() },
				onOpenURL: { [weak self] url in self?.actions?.onOpenURL(url) },
				onSelectMusic: { [weak self] dest in self?.actions?.onSelectMusic(dest) },
				onSelectTag: { [weak self] tag in self?.actions?.onSelectTag(tag) },
				allowsTagInteraction: headerPayload.offline == nil
			)
		case (let c as VideoEpisodeCardCell, .partsBar(let model)):
			c.configure(model: model) { [weak self] in
				if let offline = self?.headerPayload.offline { offline.onOpenEpisodes?() }
				else { self?.actions?.onOpenPartsSheet() }
			}
		case (let c as VideoEpisodeCardCell, .seasonBar(let model)):
			c.configure(model: model) { [weak self] in
				self?.actions?.onOpenSeasonSheet()
			}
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

	func presentCoinConfirmation(from sourceView: UIView?) {
		handleCoinTap(sourceView: sourceView)
	}

	private func handleCoinTap(sourceView: UIView?) {
		guard let actions else { return }
		let alert = PortraitChromeSheetCoordinator.coinAlert(canGiveTwo: headerPayload.canChooseTwoCoins) { count in
			if let count { actions.onCoin(count) }
		}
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
		if presentation != nil {
			return containerWidth >= VideoDetailLayoutMetrics.compactCapsuleMinimumWidth
				? VideoDetailLayoutMetrics.shelfCardWidth : VideoDetailLayoutMetrics.phoneShelfCardWidth
		}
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
				let shelf = self.presentation != nil
				let count = shelf ? 1 : Self.columnCount(for: containerWidth)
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
					widthDimension: shelf ? .absolute(colWidth) : .fractionalWidth(1.0),
					heightDimension: .absolute(exactCardHeight)
				)
				let group = NSCollectionLayoutGroup.horizontal(
					layoutSize: groupSize,
					repeatingSubitem: item,
					count: count
				)
				group.interItemSpacing = .fixed(spacing)

				let layoutSection = NSCollectionLayoutSection(group: group)
				layoutSection.interGroupSpacing = shelf ? 16 : UIKitFeedLayoutMetrics.gridRowSpacing
				if shelf { layoutSection.orthogonalScrollingBehavior = .continuous }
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
		case .offline(let items): items.count
		}
	}

	private func reportScrollOffsetIfNeeded() {
		guard !suspended, readingPosition == nil else { return }
		let distance = collectionView.contentOffset.y + collectionView.contentInset.top
		let offset = presentation == nil ? -distance : distance
		if lastReportedOffset.isNaN || abs(offset - lastReportedOffset) >= 0.5 || (offset == 0 && lastReportedOffset != 0) {
			lastReportedOffset = offset
			onScrollOffset?(offset)
		}
	}

	// MARK: - UIScrollViewDelegate

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		interruptBatchUpdate()
		prefetchCoordinator.beginDragging(scrollView)
	}

	func scrollViewWillEndDragging(
		_ scrollView: UIScrollView,
		withVelocity velocity: CGPoint,
		targetContentOffset: UnsafeMutablePointer<CGPoint>
	) {
		prefetchCoordinator.willEndDragging(scrollView, velocity: velocity, target: targetContentOffset.pointee)
	}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			prefetchCoordinator.endScrolling()
			onScrollSettled?()
		}
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		onScrollSettled?()
	}

	func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		onScrollSettled?()
	}

	func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		onScrollSettled?()
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		updateTopScrimVisibility(force: false)
		guard !isApplyingBatchUpdate else { return }
		reportScrollOffsetIfNeeded()
	}

	private func updateTopScrimColors() {
		let bg = UIColor.systemBackground.resolvedColor(with: traitCollection)
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		topScrimLayer.colors = [bg.cgColor, bg.withAlphaComponent(0).cgColor]
		CATransaction.commit()
	}

	private func updateTopScrimGeometry() {
		guard let presentation, view.bounds.width > 1, view.bounds.height > 1 else {
			if !topScrimLayer.isHidden {
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				topScrimLayer.isHidden = true
				CATransaction.commit()
			}
			return
		}
		let gap = DetailStageLayout.contentGap(for: presentation)
		let frame = CGRect(x: 0, y: appliedClipTop, width: view.bounds.width, height: gap)
		if topScrimLayer.frame != frame {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			topScrimLayer.frame = frame
			CATransaction.commit()
		}
		updateTopScrimVisibility(force: true)
	}

	private func updateTopScrimVisibility(force: Bool) {
		let scrolled = collectionView.contentOffset.y > -collectionView.contentInset.top + 0.5
		guard force || scrolled != isScrolledPastTop else { return }
		isScrolledPastTop = scrolled
		let shouldShow = presentation != nil && !hasTranslucentBackdrop && scrolled
		if topScrimLayer.isHidden == shouldShow {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			topScrimLayer.isHidden = !shouldShow
			CATransaction.commit()
		}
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
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		switch sec {
		case .header:
			return headerCell(for: indexPath)
		case .related:
			return relatedCell(for: indexPath)
		}
	}

	private func headerCell(for indexPath: IndexPath) -> UICollectionViewCell {
		guard headerRows.indices.contains(indexPath.item) else {
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		let row = headerRows[indexPath.item]
		let identifier: String = switch row {
		case .unavailable: UIKitVideoUnavailableCell.reuseIdentifier
		case .skeleton: UIKitVideoHeaderSkeletonCell.reuseIdentifier
		case .titleStats: UIKitVideoTitleStatsCell.reuseIdentifier
		case .creatorActions, .offlineActions: UIKitVideoCreatorActionsCell.reuseIdentifier
		case .jointCreators: UIKitVideoJointCreatorsCell.reuseIdentifier
		case .description: UIKitVideoDescriptionCell.reuseIdentifier
		case .partsBar, .seasonBar: VideoEpisodeCardCell.reuseIdentifier
		case .hotComments: UIKitVideoHotCommentsCardCell.reuseIdentifier
		}
		let cell = collectionView.dequeueReusableCell(withReuseIdentifier: identifier, for: indexPath)
		reconfigureHeaderCell(cell, with: row, animated: false)
		return cell
	}

	private func relatedCell(for indexPath: IndexPath) -> UICollectionViewCell {
		let width = effectiveContainerWidth()
		lastAppliedRelatedWidth = width
		let colWidth = cardColumnWidth(for: width)
		switch relatedState {
		case .empty:
			return collectionView.dequeueUnavailableCell(at: indexPath)

		case .placeholder:
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: Self.skeletonCellReuseID,
				for: indexPath
			)
			guard let cell = dequeued as? UIKitGridSkeletonCell else { return dequeued }
			cell.configure(
				columnWidth: colWidth,
				coverPresentation: coverPresentation,
				accessibilityLabel: nil
			)
			return cell

		case .offline(let items):
			guard items.indices.contains(indexPath.item) else {
				return collectionView.dequeueUnavailableCell(at: indexPath)
			}
			let dequeued = collectionView.dequeueReusableCell(withReuseIdentifier: Self.videoCellReuseID, for: indexPath)
			(dequeued as? UIKitGridVideoCell)?.configure(
				offline: items[indexPath.item], columnWidth: colWidth, coverPresentation: coverPresentation
			)
			return dequeued

		case .content(let videos):
			guard videos.indices.contains(indexPath.item) else {
				return collectionView.dequeueUnavailableCell(at: indexPath)
			}
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: Self.videoCellReuseID,
				for: indexPath
			)
			guard let cell = dequeued as? UIKitGridVideoCell else { return dequeued }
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
		let dequeued = collectionView.dequeueReusableSupplementaryView(
			ofKind: kind, withReuseIdentifier: UIKitVideoRelatedHeaderView.reuseIdentifier, for: indexPath
		)
		guard let header = dequeued as? UIKitVideoRelatedHeaderView,
			  indexPath.section == Section.related.rawValue else { return dequeued }
		if case .offline = relatedState {
			header.configure(title: String(localized: "More Offline Videos"))
		} else {
			header.configure(title: String(localized: "Related"))
		}
		return header
	}

	// MARK: - UICollectionViewDataSourcePrefetching

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		guard !suspended else { return }
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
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
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: view)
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
		AppMotionPressureState.shared.attachPulse(
			to: view, key: "gridSkeletonPulse", from: 0.85, to: 0.45, duration: 0.95, fallbackAlpha: 0.85
		)
	}

	static func removeSkeletonPulse(from view: UIView) {
		AppMotionPressureState.shared.detachPulse(from: view, key: "gridSkeletonPulse", resetAlpha: 1.0)
	}

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		guard indexPath.section == Section.related.rawValue else { return }
		if case .offline(let items) = relatedState, items.indices.contains(indexPath.item) {
			collectionView.deselectItem(at: indexPath, animated: false)
			headerPayload.offline?.onSelectDownload?(items[indexPath.item].id)
			return
		}
		guard case .content(let videos) = relatedState, indexPath.item < videos.count else { return }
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

@MainActor
private final class UIKitVideoRelatedHeaderView: UICollectionReusableView {
	static let reuseIdentifier = "UIKitVideoRelatedHeaderView"
	private let titleLabel = UILabel()
	private var lastTitle: String?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		titleLabel.accessibilityTraits.insert(.header)
		titleLabel.textColor = .label
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.translatesAutoresizingMaskIntoConstraints = false
		addSubview(titleLabel)

		NSLayoutConstraint.activate([
			titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 16),
			titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
			titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
			titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
		])

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoRelatedHeaderView, _) in
			if let lastTitle = self.lastTitle {
				self.configure(title: lastTitle)
			}
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(title: String) {
		lastTitle = title
		titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, traitCollection: traitCollection)
		titleLabel.text = title
	}
}

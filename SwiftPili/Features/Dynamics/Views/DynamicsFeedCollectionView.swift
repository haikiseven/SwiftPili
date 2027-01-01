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

	@MainActor
	func makeConfiguration(onAction: @escaping () -> Void) -> UIContentUnavailableConfiguration? {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		config.textProperties.numberOfLines = 0
		config.secondaryTextProperties.numberOfLines = 0
		switch self {
		case .none:
			return nil
		case .signIn:
			config.image = UIImage(systemName: "person.crop.circle.badge.exclamationmark")
			config.text = String(localized: "Sign In Required")
			config.secondaryText = String(localized: "Sign in to view dynamics.")
			config.button = .filled()
			config.button.title = String(localized: "Sign In")
			config.button.baseBackgroundColor = .biliAccent
			config.button.baseForegroundColor = .white
			config.buttonProperties.primaryAction = UIAction { _ in onAction() }
		case .error(let message):
			config.image = UIImage(systemName: "exclamationmark.triangle")
			config.text = String(localized: "Couldn't Load Feed")
			config.secondaryText = message
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.button.baseBackgroundColor = .biliAccent
			config.button.baseForegroundColor = .white
			config.buttonProperties.primaryAction = UIAction { _ in onAction() }
		case .empty(.category(.all)), .empty(.people):
			config.image = UIImage(systemName: "bolt.horizontal")
			config.text = String(localized: "No Moments")
			if case .empty(.people(authorMID: .some)) = self {
				config.secondaryText = String(localized: "No dynamics from this person yet.")
			} else {
				config.secondaryText = String(localized: "Posts from people you follow will appear here.")
			}
		case .empty(.category(.bangumi)):
			config.image = UIImage(systemName: "play.square.stack")
			config.text = String(localized: "No Anime Updates")
			config.secondaryText = String(localized: "Follow some anime and their updates will appear here.")
		case .empty(.category(.article)):
			config.image = UIImage(systemName: "doc.richtext")
			config.text = String(localized: "No Articles")
			config.secondaryText = String(localized: "Articles from people you follow will appear here.")
		}
		return config
	}

	@MainActor
	func inlineHeight(for width: CGFloat, traits: UITraitCollection) -> CGFloat {
		guard let config = makeConfiguration(onAction: {}) else { return 0 }
		let sizingView = UIContentUnavailableView(configuration: config)
		sizingView.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
		let size = sizingView.systemLayoutSizeFitting(
			CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
		)
		return max(260, ceil(size.height))
	}
}

struct DynamicsItemFingerprint: Equatable {
	let stableID: String
	let likeCount, commentCount, forwardCount: Int?
	let liked: Bool?
	let polls: [UIKitVoteCardView.Configuration]

	init(_ item: DynamicFeedResult.DynamicItem) {
		stableID = DynamicsViewModel.stableItemID(item)
		let stat = item.modules?.moduleStat
		likeCount = stat?.like?.count
		liked = stat?.like?.status
		commentCount = stat?.comment?.count
		forwardCount = stat?.forward?.count
		polls = item.pollConfigurations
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
	var onOpenLiveRoomWithZoom: ((Int, RouteZoomSource) -> Void)? = nil
	let onImageTap: (ImagePreviewItem) -> Void
	let onRepost: (DynamicFeedResult.DynamicItem) -> Void
	let onComment: (DynamicFeedResult.DynamicItem) -> Void
	let onLike: (DynamicFeedResult.DynamicItem) -> Void
	let peopleHeaderActions: UIKitDynamicsPeopleHeaderActions
	let onRetry: () -> Void
	let onSignIn: () -> Void
}

struct DynamicsFeedSnapshot {
	var groupID: Int? = nil
	let items: [DynamicFeedResult.DynamicItem]
	let itemsRevision: UInt64
	let peopleHeader: DynamicsPeopleHeaderState?
	let feedback: DynamicsEmptyFeedbackState
	let showsPaginationSpinner: Bool
	let placeholderCount: Int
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
final class DynamicsFeedCollectionViewController: UIKitBaseCollectionViewController,
	UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<String>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] itemID in
			guard let self, let indexPath = dataSource?.indexPath(for: .item(itemID)),
				  let cell = collectionView.cellForItem(at: indexPath) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	private struct PaginationKey: Hashable {
		let count: Int
		let lastID: String?
	}

	private struct MeasuredCard {
		let widthBucket: Int
		let frames: DynamicsWaterfallMetrics.LayoutFrames
	}

	fileprivate struct ReadingAnchor {
		let id: String
		let distanceFromTop: CGFloat
	}

	private struct FeedbackHeightKey: Equatable {
		let state: DynamicsEmptyFeedbackState
		let width: CGFloat
		let sizeCategory: UIContentSizeCategory
		let legibilityWeight: UILegibilityWeight
	}

	private let waterfallLayout = DynamicsWaterfallCollectionLayout()
	private var lastDivision: CGRect?
	private var lastMeasuredBoundsWidth: CGFloat = 0
	private var cachedColumnWidth: CGFloat?
	private var dataSource: UICollectionViewDiffableDataSource<DynamicsSectionKey, DynamicsCellKey>?
	private var currentSections: [DynamicsSectionKey] = []
	private var items: [DynamicFeedResult.DynamicItem] = []
	private var groupID: Int?
	private var lastItemsRevision: UInt64?
	private var fingerprintByID: [String: DynamicsItemFingerprint] = [:]
	private var itemByID: [String: DynamicFeedResult.DynamicItem] = [:]
	private var summaryByID: [String: DynamicsWaterfallSummary] = [:]
	private var frameMetrics: DynamicsWaterfallMetrics.FontMetrics?
	private var framesCache: [String: MeasuredCard] = [:]
	private var itemIndexByID: [String: Int] = [:]
	private var orderedItemIDs: [String] = []
	// The identifiers last handed to the data source, which is what the layout is asked to measure.
	private var appliedItemIDs: [String] = []
	// Bumped whenever a cached summary or frame is dropped, since its height may differ once recomputed.
	private var itemHeightEpoch: UInt64 = 0
	private var feedbackHeightCache: (key: FeedbackHeightKey, height: CGFloat)?
	private var interactionStore: MomentInteractionStore?
	private var likeObserverToken: UUID?
	private var peopleHeader: DynamicsPeopleHeaderState?
	private var feedback: DynamicsEmptyFeedbackState = .none
	private var placeholderCount = 0
	private var showsPaginationSpinner = false
	private var onOpenURL: ((URL) -> Void)?
	private var actions: DynamicsFeedCollectionActions?

	override var layoutHorizontalInset: CGFloat { adaptiveFeedInset }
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
			itemsIdentity: { [weak self] in
				guard let self else { return nil }
				return .init(ids: appliedItemIDs, heightEpoch: itemHeightEpoch)
			},
			itemHeightForID: { [weak self] id, columnWidth in
				guard let self, let summary = summaryByID[id] else { return 220 }
				return resolvedFrames(id: id, summary: summary, columnWidth: columnWidth).totalHeight
			},
			skeletonHeight: { index, _ in
				let heights: [CGFloat] = [212, 258, 236, 198, 250, 224]
				return heights[index % heights.count]
			},
			feedbackHeight: { [weak self] width in
				guard let self else { return 0 }
				return resolvedFeedbackHeight(for: width)
			}
		)
		return waterfallLayout
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		collectionView.prefetchDataSource = self
		DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
		configureDataSource()
		updateFeedbackOverlay()
		applySnapshot()
	}

	override func didReceiveMemoryWarning() {
		super.didReceiveMemoryWarning()
		framesCache.removeAll()
		DynamicsWaterfallPrewarmCache.clear()
	}

	override func tearDown() {
		if let token = likeObserverToken {
			interactionStore?.removeLikeObserver(token)
			likeObserverToken = nil
		}
		super.tearDown()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let boundsWidth = collectionView.bounds.width
		let widthChanged = abs(boundsWidth - lastMeasuredBoundsWidth) > 0.5
		let division = collectionView.activeVerticalDivision.map {
			CGRect(x: $0.minX - collectionView.bounds.minX, y: 0, width: $0.width, height: 0)
		}
		let divisionChanged = division != lastDivision
		guard widthChanged || divisionChanged else { return }
		lastMeasuredBoundsWidth = boundsWidth
		lastDivision = division
		cachedColumnWidth = nil
		if divisionChanged {
			prefetchCoordinator.cancelAll()
			DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
			waterfallLayout.invalidateLayout()
		} else if boundsWidth > 1 {
			DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
		}
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		guard abs(newWidth - lastReconfiguredWidth) > 0.5 else { return }
		prefetchCoordinator.cancelAll()
		lastReconfiguredWidth = newWidth
		cachedColumnWidth = nil
		DynamicsWaterfallPrewarmCache.recordActiveMetrics(columnWidth: activeColumnWidth, traits: traitCollection)
		waterfallLayout.invalidateLayout()
	}

	override func traitsDidChange() {
		cachedColumnWidth = nil
		framesCache.removeAll(keepingCapacity: true)
		frameMetrics = nil
		itemHeightEpoch &+= 1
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
		if orderedItemIDs.count >= 8,
		   !collectionView.isDragging,
		   !collectionView.isDecelerating,
		   collectionView.contentOffset.y <= restingTopContentOffsetY + 24 {
			return
		}
		let key = PaginationKey(count: orderedItemIDs.count, lastID: orderedItemIDs.last)
		triggerNearEndPaginationIfNeeded(
			index: index, totalCount: orderedItemIDs.count, key: key, thresholdOffset: 8,
			action: { [weak self] in self?.actions?.onNearEndAppear() }
		)
	}

	func update(
		snapshot: DynamicsFeedSnapshot,
		interactionStore newStore: MomentInteractionStore,
		actions newActions: DynamicsFeedCollectionActions,
		onOpenURL newOpenURL: @escaping (URL) -> Void
	) {
		actions = newActions
		onOpenURL = newOpenURL
		if interactionStore !== newStore {
			if let token = likeObserverToken {
				interactionStore?.removeLikeObserver(token)
				likeObserverToken = nil
			}
			interactionStore = newStore
			likeObserverToken = newStore.addLikeObserver { [weak self] changedID in
				guard let self else { return }
				for cell in self.collectionView.visibleCells {
					if let card = cell as? UIKitDynamicWaterfallCardCell, card.displayedItemID == changedID {
						card.refreshLikeStateFromStore()
					}
				}
			}
		}

		let groupChanged = groupID != snapshot.groupID
		groupID = snapshot.groupID
		let revisionChanged = snapshot.itemsRevision != lastItemsRevision || groupChanged
		// A decoded post is immutable. Reuse its summary, poll data and measured
		// frames only while the entire previously displayed prefix is unchanged.
		let retainsPrefix = revisionChanged && snapshot.items.count >= items.count
			&& items.elementsEqual(snapshot.items.prefix(items.count), by: { $0.payloadRevision == $1.payloadRevision })
		let itemsChanged = revisionChanged && (!retainsPrefix || items.count != snapshot.items.count)
		lastItemsRevision = snapshot.itemsRevision
		let peopleChanged = snapshot.peopleHeader != peopleHeader
		let feedbackChanged = snapshot.feedback != feedback
		let placeholderChanged = snapshot.placeholderCount != placeholderCount
		let footerChanged = snapshot.showsPaginationSpinner != showsPaginationSpinner
		guard itemsChanged || peopleChanged || feedbackChanged || placeholderChanged || footerChanged else { return }

		let previousCount = items.count
		let previousLastID = orderedItemIDs.last
		let previousFirstID = orderedItemIDs.first
		let previousOrderedIDs = orderedItemIDs
		let previousPeopleHeader = peopleHeader
		let previousHeaderHeight = resolvedPeopleHeaderHeight(for: previousPeopleHeader)

		if itemsChanged { items = snapshot.items }
		peopleHeader = snapshot.peopleHeader
		feedback = snapshot.feedback
		placeholderCount = snapshot.placeholderCount
		showsPaginationSpinner = snapshot.showsPaginationSpinner

		let newHeaderHeight = resolvedPeopleHeaderHeight(for: peopleHeader)
		let headerHeightChanged = abs(previousHeaderHeight - newHeaderHeight) > 0.5

		var reconfigure = Set<DynamicsCellKey>()
		if itemsChanged {
			if retainsPrefix && previousCount > 0 {
				appendItemCaches(startingAt: previousCount)
			} else {
				rebuildItemCaches(reconfiguring: &reconfigure)
			}
			if items.count != previousCount || orderedItemIDs.last != previousLastID { resetPaginationGate() }
		}
		guard isViewLoaded else { return }
		if feedbackChanged || (previousPeopleHeader == nil) != (peopleHeader == nil) {
			updateFeedbackOverlay()
		}

		if !orderedItemIDs.isEmpty, !peopleChanged, !headerHeightChanged, let dataSource,
		   currentSections.contains(.items), !itemsChanged || retainsPrefix && !previousOrderedIDs.isEmpty {
			var next = dataSource.snapshot()
			let start = appliedItemIDs.count
			if start < orderedItemIDs.count {
				next.appendItems(orderedItemIDs[start...].map { .item($0) }, toSection: .items)
				appliedItemIDs = orderedItemIDs
			}
			if footerChanged {
				if showsPaginationSpinner {
					next.appendSections([.footer])
					next.appendItems([.footerSpinner], toSection: .footer)
				} else if currentSections.contains(.footer) {
					next.deleteSections([.footer])
				}
				currentSections = next.sectionIdentifiers
			}
			if start < orderedItemIDs.count || footerChanged {
				let trace = FeedPerformanceSignposts.start("DynamicsAppend")
				dataSource.apply(next, animatingDifferences: false)
				FeedPerformanceSignposts.finish("DynamicsAppend", trace)
			}
			return
		}

		if peopleChanged, !itemsChanged, !feedbackChanged, !placeholderChanged, !footerChanged,
		   previousPeopleHeader != nil, let newHeader = peopleHeader, !headerHeightChanged {
			if let path = dataSource?.indexPath(for: .peopleHeader),
			   let headerCell = collectionView.cellForItem(at: path) as? UIKitDynamicsPeopleHeaderCell,
			   let headerActions = actions?.peopleHeaderActions {
				headerCell.configure(state: newHeader, actions: headerActions)
			}
			return
		}

		if peopleChanged, peopleHeader != nil { reconfigure.insert(.peopleHeader) }
		let switchedFeedDataset = itemsChanged && orderedItemIDs.first != previousFirstID && previousCount > 0
		let selectionChanged = previousPeopleHeader?.selectedMID != peopleHeader?.selectedMID
			|| (previousPeopleHeader == nil) != (peopleHeader == nil)
		var anchor: ReadingAnchor?
		if !selectionChanged, !groupChanged, collectionView.contentOffset.y > restingTopContentOffsetY + 40 {
			let removedOnly = itemsChanged && !orderedItemIDs.isEmpty && orderedItemIDs.count < previousOrderedIDs.count
				&& previousOrderedIDs.lazy.filter { self.itemIndexByID[$0] != nil }.elementsEqual(orderedItemIDs)
			let prepended = switchedFeedDataset && !removedOnly
				&& Self.prependedCount(from: previousOrderedIDs, to: orderedItemIDs) != nil
			if removedOnly || prepended || (!itemsChanged && headerHeightChanged) { anchor = readingAnchor() }
		}
		applySnapshot(reconfigureKeys: reconfigure)
		if headerHeightChanged {
			waterfallLayout.invalidateLayout()
		}
		if let anchor, restoreReadingPosition(anchor) { return }
		if switchedFeedDataset || groupChanged || selectionChanged, collectionView.contentOffset.y > restingTopContentOffsetY + 40 {
			scrollToTop(animated: false)
		}
	}

	/// Number of identifiers inserted above a list that otherwise only lost items, or nil for any other change.
	static func prependedCount(from old: [String], to new: [String]) -> Int? {
		guard let oldFirst = old.first, let count = new.firstIndex(of: oldFirst), count > 0 else { return nil }
		let known = Set(old)
		guard !new[..<count].contains(where: { known.contains($0) }) else { return nil }
		var cursor = old.startIndex
		for id in new[count...] {
			guard let match = old[cursor...].firstIndex(of: id) else { return nil }
			cursor = match + 1
		}
		return count
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] in self?.mediaRequests(for: $0) ?? [] }
	}

	func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

private extension DynamicsFeedCollectionViewController {
	func feedbackConfiguration(for state: DynamicsEmptyFeedbackState) -> UIContentUnavailableConfiguration? {
		state.makeConfiguration { [weak self] in
			guard let self, self.feedback == state else { return }
			switch state {
			case .signIn: actions?.onSignIn()
			case .error: actions?.onRetry()
			case .none, .empty: break
			}
		}
	}

	func updateFeedbackOverlay() {
		// Keep the following rail interactive when feedback belongs below it.
		let overlay = peopleHeader == nil ? feedbackConfiguration(for: feedback) : nil
		collectionView.isHidden = overlay != nil
		contentUnavailableConfiguration = overlay
	}

	struct Registrations {
		let peopleHeader: UICollectionView.CellRegistration<UIKitDynamicsPeopleHeaderCell, DynamicsPeopleHeaderState>
		let card: UICollectionView.CellRegistration<UIKitDynamicWaterfallCardCell, String>
		let skeleton: UICollectionView.CellRegistration<UIKitDynamicWaterfallSkeletonCell, Int>
		let feedback: UICollectionView.CellRegistration<UICollectionViewCell, DynamicsEmptyFeedbackState>
		let footer: UICollectionView.CellRegistration<DynamicsLoadingFooterCell, Void>
	}

	var activeColumnWidth: CGFloat {
		if let cached = cachedColumnWidth { return cached }
		let width: CGFloat
		if collectionView.bounds.width > 1 {
			width = DynamicsWaterfallCollectionLayout.columns(in: collectionView).width
		} else {
			width = DynamicsWaterfallCollectionLayout.columns(
				width: currentContentWidth,
				division: nil,
				accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			).width
		}
		cachedColumnWidth = width
		return width
	}

	func resolvedPeopleHeaderHeight(for state: DynamicsPeopleHeaderState?) -> CGFloat {
		guard let state else { return 0 }
		return DynamicsFollowingRailMetrics.headerHeight(
			hasViewingBanner: state.viewingPersonName != nil,
			usesAccessibilityLayout: state.usesAccessibilityLayout,
			traitCollection: traitCollection
		)
	}

	func resolvedFeedbackHeight(for width: CGFloat) -> CGFloat {
		let key = FeedbackHeightKey(
			state: feedback, width: width,
			sizeCategory: traitCollection.preferredContentSizeCategory,
			legibilityWeight: traitCollection.legibilityWeight
		)
		if let cached = feedbackHeightCache, cached.key == key { return cached.height }
		let height = feedback.inlineHeight(for: width, traits: traitCollection)
		feedbackHeightCache = (key, height)
		return height
	}

	/// The earliest visible card that survives the update. Call before the new snapshot is applied.
	func readingAnchor() -> ReadingAnchor? {
		let offsetY = collectionView.contentOffset.y
		guard let visible = waterfallLayout.layoutAttributesForElements(in: collectionView.bounds) else { return nil }
		var anchor: (item: Int, id: String, minY: CGFloat)?
		for attr in visible {
			guard let cellKey = dataSource?.itemIdentifier(for: attr.indexPath),
				  case .item(let id) = cellKey,
				  itemIndexByID[id] != nil,
				  attr.indexPath.item < (anchor?.item ?? .max) else { continue }
			anchor = (attr.indexPath.item, id, attr.frame.minY)
		}
		return anchor.map { ReadingAnchor(id: $0.id, distanceFromTop: $0.minY - offsetY) }
	}

	func restoreReadingPosition(_ anchor: ReadingAnchor) -> Bool {
		collectionView.layoutIfNeeded()
		guard let indexPath = dataSource?.indexPath(for: .item(anchor.id)),
			  let frame = waterfallLayout.layoutAttributesForItem(at: indexPath)?.frame else { return false }
		let top = restingTopContentOffsetY
		let bottom = collectionView.contentSize.height + collectionView.adjustedContentInset.bottom
			- collectionView.bounds.height
		let targetY = max(top, min(bottom, frame.minY - anchor.distanceFromTop))
		// Plain assignment: setContentOffset(_:animated:) would cancel an in-flight deceleration.
		if abs(collectionView.contentOffset.y - targetY) > 0.5 { collectionView.contentOffset.y = targetY }
		return true
	}

	func resolvedFrames(
		id: String,
		summary: DynamicsWaterfallSummary,
		columnWidth: CGFloat
	) -> DynamicsWaterfallMetrics.LayoutFrames {
		let widthBucket = Int((columnWidth * 2).rounded())
		let sizeCategory = traitCollection.preferredContentSizeCategory
		let metrics: DynamicsWaterfallMetrics.FontMetrics
		if let frameMetrics, frameMetrics.widthBucket == widthBucket, frameMetrics.sizeCategory == sizeCategory {
			metrics = frameMetrics
		} else {
			if frameMetrics?.sizeCategory != sizeCategory { framesCache.removeAll(keepingCapacity: true) }
			metrics = DynamicsWaterfallMetrics.captureFontMetrics(columnWidth: columnWidth, traits: traitCollection)
			frameMetrics = metrics
		}
		let previous = framesCache[id]
		if let previous, previous.widthBucket == widthBucket { return previous.frames }
		let frames: DynamicsWaterfallMetrics.LayoutFrames
		if let item = itemByID[id], let prewarmed = DynamicsWaterfallPrewarmCache.frames(
			for: item.payloadRevision, widthBucket: widthBucket, sizeCategory: sizeCategory
		) {
			frames = prewarmed
		} else {
			frames = DynamicsWaterfallMetrics.computeLayout(summary: summary, metrics: metrics, previous: previous?.frames)
		}
		framesCache[id] = MeasuredCard(widthBucket: widthBucket, frames: frames)
		return frames
	}

	func appendItemCaches(startingAt start: Int) {
		for item in items[start...] {
			let fingerprint = DynamicsItemFingerprint(item)
			let id = fingerprint.stableID
			guard itemByID[id] == nil else { continue }
			itemIndexByID[id] = orderedItemIDs.count
			orderedItemIDs.append(id)
			itemByID[id] = item
			fingerprintByID[id] = fingerprint
			summaryByID[id] = DynamicsWaterfallPrewarmCache.summary(for: item.payloadRevision)
				?? DynamicsWaterfallSummary.extract(from: item)
		}
	}

	func rebuildItemCaches(reconfiguring changed: inout Set<DynamicsCellKey>) {
		var ids: [String] = []
		var itemsMap: [String: DynamicFeedResult.DynamicItem] = [:]
		var summariesMap: [String: DynamicsWaterfallSummary] = [:]
		var indexMap: [String: Int] = [:]
		var fingerprintMap: [String: DynamicsItemFingerprint] = [:]
		var changedLayout = Set<String>()
		ids.reserveCapacity(items.count)
		itemsMap.reserveCapacity(items.count)
		summariesMap.reserveCapacity(items.count)
		indexMap.reserveCapacity(items.count)
		fingerprintMap.reserveCapacity(items.count)

		for item in items {
			let fingerprint = DynamicsItemFingerprint(item)
			let id = fingerprint.stableID
			guard itemsMap[id] == nil else { continue }
			indexMap[id] = ids.count
			ids.append(id)
			itemsMap[id] = item
			fingerprintMap[id] = fingerprint
			if itemByID[id]?.payloadRevision == item.payloadRevision, let previous = summaryByID[id] {
				summariesMap[id] = previous
				continue
			}
			let summary = DynamicsWaterfallPrewarmCache.summary(for: item.payloadRevision)
				?? DynamicsWaterfallSummary.extract(from: item)
			summariesMap[id] = summary
			if let previous = summaryByID[id] {
				if previous != summary || fingerprintByID[id] != fingerprint
					|| itemByID[id]?.modules?.moduleAuthor?.pubTs != item.modules?.moduleAuthor?.pubTs {
					changed.insert(.item(id))
				}
				if !summary.hasSameLayout(as: previous) { changedLayout.insert(id) }
			}
		}

		if !changedLayout.isEmpty || summaryByID.keys.contains(where: { itemsMap[$0] == nil }) {
			itemHeightEpoch &+= 1
			framesCache = framesCache.filter { itemsMap[$0.key] != nil && !changedLayout.contains($0.key) }
			waterfallLayout.invalidateLayout()
		}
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
				cell.backgroundColor = .clear
				cell.contentConfiguration = self?.feedbackConfiguration(for: state)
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
		let itemID = DynamicsViewModel.stableItemID(item)
		let directMediaPlay: (() -> Void)? = switch summary.primaryTarget {
		case .video(let target):
			{ [weak self] in
				guard let self else { return }
				let zoomID = self.zoomRegistry.register(key: itemID)
				self.actions?.onOpenVideo(target.opening(from: zoomID))
			}
		case .liveRoom(let roomID):
			{ [weak self] in
				guard let self else { return }
				let zoom = RouteZoomSource(id: self.zoomRegistry.register(key: itemID))
				if let withZoom = self.actions?.onOpenLiveRoomWithZoom {
					withZoom(roomID, zoom)
				} else {
					self.actions?.onOpenLiveRoom(roomID)
				}
			}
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
		let trace = FeedPerformanceSignposts.start("DynamicsSnapshot")
		defer { FeedPerformanceSignposts.finish("DynamicsSnapshot", trace) }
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
		} else if peopleHeader != nil, feedback != .none {
			snapshot.appendSections([.feedback])
			snapshot.appendItems([.feedback(feedback)], toSection: .feedback)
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
		let wasPlaceholderOrEmpty = appliedItemIDs.isEmpty
		lastReconfiguredWidth = currentContentWidth
		currentSections = snapshot.sectionIdentifiers
		appliedItemIDs = orderedItemIDs
		applyContentRevealTransitionIfNeeded(
			wasPlaceholderOrEmpty: wasPlaceholderOrEmpty,
			hasContent: !orderedItemIDs.isEmpty
		)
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

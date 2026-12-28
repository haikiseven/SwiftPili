import UIKit

@MainActor
final class HomeFeedCollectionViewController: UIKitBaseCollectionViewController, ZoomTransitionSourceProviding {
	let zoomRegistry = ZoomSourceRegistry<HomeFeedItemIdentifier>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] itemID in
			guard let self, let dataSource else { return nil }
			let indexPath = dataSource.indexPath(for: .hero(itemID))
				?? dataSource.indexPath(for: .gridCard(itemID))
				?? dataSource.indexPath(for: .rowCard(itemID))
			guard let indexPath,
				  let cell = collectionView.cellForItem(at: indexPath) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	struct PaginationTriggerKey: Hashable {
		let count: Int
		let lastID: HomeFeedItemIdentifier?
	}

	var dataSource: UICollectionViewDiffableDataSource<HomeFeedSectionKey, HomeFeedCellKey>?
	var currentSections: [HomeFeedSectionKey] = []

	var rawSections: [HomeFeedSectionData] = []
	private var lastContentRevision: UInt64?
	var balancedSections: [HomeFeedSectionData] = []
	var itemByID: [HomeFeedItemIdentifier: HomeFeedItemData] = [:]
	var itemIndexByID: [HomeFeedItemIdentifier: Int] = [:]
	var orderedItemIDs: [HomeFeedItemIdentifier] = []
	var hasGridEditorialNotes = false

	var layoutMode: HomeLayoutMode = .grid
	var showsHero = true
	var coverPresentation = CoverPresentation(aspect: .current, display: .current)
	var placeholderCount = 0
	var placeholderLabel = ""
	var heroBadge = String(localized: "Recommend")
	var topInset: CGFloat = UIKitFeedLayoutMetrics.topInset

	var onLastAppear: () -> Void = {}
	var onSelectVideo: (VideoRouteTarget) -> Void = { _ in }

	private var geometryTask: Task<Void, Never>?
	private var topFade: CAGradientLayer?

	func setTopFadeEnabled(_ enabled: Bool) {
		guard enabled != (topFade != nil) else { return }
		guard enabled else {
			topFade?.removeFromSuperlayer()
			topFade = nil
			return
		}
		let fade = CAGradientLayer()
		fade.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "colors": NSNull()]
		topFade = fade
		view.layer.addSublayer(fade)
		updateTopFadeColor()
		layoutTopFade()
	}

	private func layoutTopFade() {
		guard let topFade else { return }
		let height = min(24, view.bounds.height * 0.08)
		let frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
		if topFade.frame != frame { topFade.frame = frame }
		scrollViewDidScroll(collectionView)
	}

	private func updateTopFadeColor() {
		guard let topFade else { return }
		let color = UIColor.systemBackground.resolvedColor(with: traitCollection)
		topFade.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard let topFade, topFade.bounds.height > 0 else { return }
		let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
		let opacity = Float(min(1, max(0, offset / topFade.bounds.height)))
		if topFade.opacity != opacity { topFade.opacity = opacity }
	}

	private struct ReadingAnchor {
		let id: HomeFeedItemIdentifier
		let fraction: CGFloat
		var fallbackIDs: [HomeFeedItemIdentifier] = []
	}
	private var pendingAnchor: ReadingAnchor?

	private func captureReadingPosition() {
		guard pendingAnchor == nil, isViewLoaded, !refreshControl.isRefreshing,
			  !collectionView.isTracking, !collectionView.isDecelerating else { return }
		let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
		guard top > 1 else { return }
		for path in collectionView.indexPathsForVisibleItems.sorted() {
			guard let frame = collectionView.cellForItem(at: path)?.frame,
				  frame.height > 0, frame.maxY > top, let id = itemIdentifier(at: path) else { continue }
			var fallbacks: [HomeFeedItemIdentifier] = []
			if let index = itemIndexByID[id] {
				for delta in 1 ... 4 {
					if index + delta < orderedItemIDs.count { fallbacks.append(orderedItemIDs[index + delta]) }
					if index - delta >= 0 { fallbacks.append(orderedItemIDs[index - delta]) }
				}
			}
			pendingAnchor = ReadingAnchor(id: id, fraction: max(0, (top - frame.minY) / frame.height),
										  fallbackIDs: fallbacks)
			return
		}
	}

	private func restoreReadingPosition() {
		guard let anchor = pendingAnchor else { return }
		pendingAnchor = nil
		guard !collectionView.isTracking, !collectionView.isDecelerating, !refreshControl.isRefreshing,
			  let source = dataSource else { return }
		let target: (HomeFeedItemIdentifier, CGFloat)?
		if itemByID[anchor.id] != nil {
			target = (anchor.id, anchor.fraction)
		} else if let surviving = anchor.fallbackIDs.first(where: { itemByID[$0] != nil }) {
			target = (surviving, 0)
		} else {
			target = nil
		}
		guard let (id, fraction) = target else { return }
		let key: HomeFeedCellKey = showsHero && orderedItemIDs.first == id
			? .hero(id) : (layoutMode == .grid ? .gridCard(id) : .rowCard(id))
		guard let path = source.indexPath(for: key) else { return }
		UIView.performWithoutAnimation {
			collectionView.layoutIfNeeded()
			guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
			let top = -collectionView.adjustedContentInset.top
			let bottom = collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height
			collectionView.contentOffset.y = max(top, min(bottom, frame.minY + frame.height * fraction + top))
		}
	}

	override var layoutHorizontalInset: CGFloat { adaptiveFeedInset }

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let safeWidth = view.safeAreaLayoutGuide.layoutFrame.width
		if abs(safeWidth - layoutHorizontalInset * 2 - currentContentWidth) > 0.5 {
			captureReadingPosition()
		}
	}

	private(set) var margins = HomeFeedMargins(width: 0, division: nil)
	var divided: Bool { margins.divided }
	var feedWidth: CGFloat { margins.homeWidth(currentContentWidth) }
	var rtl: Bool { collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft }
	func coverPane(_ width: CGFloat) -> CGFloat? {
		divided ? margins.homePane(width: width, leading: false, rtl: rtl) : nil
	}
	var leadingInset: CGFloat {
		layoutHorizontalInset + (divided ? 0 : (rtl ? margins.right : margins.left))
	}
	var trailingInset: CGFloat {
		layoutHorizontalInset + (divided ? 0 : (rtl ? margins.left : margins.right))
	}

	private func narrowPane(_ width: CGFloat) -> CGFloat? {
		divided ? (margins.contentWidth(width) - margins.spacing) / 2 : nil
	}

	func columns(for width: CGFloat) -> Int {
		let narrow = divided && margins.columnWidth(width: margins.contentWidth(width), count: 4) < 160
		if layoutMode == .grid {
			let automatic = narrow ? 2 : FeedColumnPolicy.homeGridColumns(width: width, divided: divided, traits: traitCollection)
			return gridInteraction.columns(width: width, pane: narrowPane(width), automatic: automatic)
		}
		if narrow { return 2 }
		return FeedColumnPolicy.homeColumns(.videoRow, width: width, divided: divided,
											accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		layoutTopFade()
		let next = HomeFeedMargins(in: collectionView, width: currentContentWidth, inset: layoutHorizontalInset)
		guard margins != next else { return }
		captureReadingPosition()
		margins = next
		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	var activeColumnCount: Int { columns(for: feedWidth) }

	func activeColumnWidth(_ path: IndexPath) -> CGFloat {
		margins.homeColumn(width: feedWidth, count: activeColumnCount, item: path.item, rtl: rtl)
	}

	var heroUsesWideRow: Bool {
		usesWideHero(width: feedWidth)
	}

	func usesWideHero(width: CGFloat) -> Bool {
		if divided { return true }
		return !traitCollection.preferredContentSizeCategory.isAccessibilityCategory &&
			FeedColumnPolicy.columnCount(.videoGrid, availableWidth: width) >= 3
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		makeHomeLayout()
	}

	private let gridInteraction = FeedGridInteraction()

	override func viewDidLoad() {
		super.viewDidLoad()
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: HomeFeedCollectionViewController, _) in
			page.updateTopFadeColor()
		}
		collectionView.accessibilityIdentifier = "home.feedCollection"
		configureDataSource()
		gridInteraction.install(on: collectionView, source: dataSource, options: { [weak self] in
			guard let self, layoutMode == .grid else { return ([], 0) }
			let profile = FeedGridProfile.current(collectionView)
			return (profile.allowed(width: feedWidth, pane: narrowPane(feedWidth)), activeColumnCount)
		}, refresh: { [weak self] in
			guard let self, layoutMode == .grid else { return }
			prefetchCoordinator.cancelAll()
			collectionView.collectionViewLayout.invalidateLayout()
			reconfigureGrid()
		})
		collectionView.prefetchDataSource = self
		applySnapshot(reconfigureItemIDs: [])
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let oldColumns = columns(for: margins.homeWidth(oldWidth))
		let oldHeroWide = usesWideHero(width: margins.homeWidth(oldWidth))
		let columnsChanged = oldColumns != activeColumnCount
		let heroChanged = oldHeroWide != heroUsesWideRow
		let widthChanged = abs(newWidth - lastReconfiguredWidth) > 1.5
		guard columnsChanged || heroChanged || widthChanged else { return }

		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	override func traitsDidChange() {
		captureReadingPosition()
		scheduleGeometryReconfigure()
	}

	func update(_ config: HomeFeedConfiguration, appended: [HomeFeedItemData]? = nil) {
		onLastAppear = config.onLastAppear
		onSelectVideo = config.onSelectVideo

		let sectionsChanged: Bool
		if let appended {
			sectionsChanged = !appended.isEmpty
		} else if let incomingRev = config.contentRevision, let currentRev = lastContentRevision,
		   incomingRev == currentRev {
			sectionsChanged = false
		} else {
			sectionsChanged = config.sections != rawSections
		}
		let layoutChanged = config.layoutMode != layoutMode || config.showsHero != showsHero
		let presentationChanged = config.coverPresentation != coverPresentation
		let placeholderChanged = config.placeholderCount != placeholderCount
			|| config.placeholderLabel != placeholderLabel
		let badgeChanged = config.heroBadge != heroBadge
		let topInsetChanged = abs(config.topInset - topInset) > 0.5

		guard sectionsChanged || layoutChanged || presentationChanged
			|| placeholderChanged || badgeChanged || topInsetChanged else {
			lastContentRevision = config.contentRevision
			return
		}

		if let appended, !appended.isEmpty, !layoutChanged, !presentationChanged, !badgeChanged,
		   !topInsetChanged, !placeholderChanged, geometryTask == nil, let dataSource,
		   config.sections.count == rawSections.count, config.sections.last?.id == rawSections.last?.id,
		   let last = balancedSections.last, currentSections.last == .feed(last.id),
		   (hasGridEditorialNotes || !appended.contains(where: { $0.editorialNote != nil })),
		   appended.allSatisfy({ itemByID[$0.id] == nil }), Set(appended.map(\.id)).count == appended.count {
			let trace = FeedPerformanceSignposts.start("HomeAppend")
			defer { FeedPerformanceSignposts.finish("HomeAppend", trace) }
			rawSections = config.sections
			lastContentRevision = config.contentRevision
			balancedSections[balancedSections.count - 1].items.append(contentsOf: appended)
			for item in appended {
				itemIndexByID[item.id] = orderedItemIDs.count
				itemByID[item.id] = item
				orderedItemIDs.append(item.id)
			}
			resetPaginationGate()
			var next = dataSource.snapshot()
			next.appendItems(appended.map { layoutMode == .grid ? .gridCard($0.id) : .rowCard($0.id) },
							 toSection: .feed(last.id))
			dataSource.apply(next, animatingDifferences: false)
			return
		}

		let previousItems = itemByID
		let previousOrderedIDs = orderedItemIDs
		let previousSectionCounts = balancedSections.map(\.items.count)
		let previousOrderedCount = orderedItemIDs.count

		if sectionsChanged {
			if rawSections.first?.id != config.sections.first?.id { pendingAnchor = nil }
			rawSections = config.sections
		}
		lastContentRevision = config.contentRevision
		layoutMode = config.layoutMode
		showsHero = config.showsHero
		coverPresentation = config.coverPresentation
		placeholderCount = config.placeholderCount
		placeholderLabel = config.placeholderLabel
		heroBadge = config.heroBadge
		topInset = config.topInset

		var didCancelPrefetch = false
		if layoutChanged || presentationChanged || topInsetChanged {
			if layoutChanged || presentationChanged {
				prefetchCoordinator.cancelAll()
				didCancelPrefetch = true
			}
			collectionView.collectionViewLayout.invalidateLayout()
		}

		if sectionsChanged || layoutChanged {
			rebuildIndexCaches()
		}
		if sectionsChanged && !didCancelPrefetch {
			let isAppendOnly: Bool = {
				guard !previousOrderedIDs.isEmpty,
					  orderedItemIDs.count >= previousOrderedIDs.count,
					  orderedItemIDs.starts(with: previousOrderedIDs),
					  balancedSections.count >= previousSectionCounts.count else {
					return false
				}
				for index in previousSectionCounts.indices {
					let oldCount = previousSectionCounts[index]
					let newCount = balancedSections[index].items.count
					if index < previousSectionCounts.count - 1 {
						if newCount != oldCount { return false }
					} else if newCount < oldCount {
						return false
					}
				}
				return true
			}()
			if !isAppendOnly {
				prefetchCoordinator.cancelAll()
			}
		}
		if orderedItemIDs.count != previousOrderedCount {
			resetPaginationGate()
		}

		let toReconfigure = changedReconfigureIDs(
			previousItems: previousItems,
			sectionsChanged: sectionsChanged,
			layoutChanged: layoutChanged,
			presentationChanged: presentationChanged,
			badgeChanged: badgeChanged
		)

		if isViewLoaded {
			applySnapshot(
				reconfigureItemIDs: toReconfigure,
				reconfigureSkeletons: orderedItemIDs.isEmpty && (presentationChanged || placeholderChanged)
			)
		}
	}

	override func tearDown() {
		setTopFadeEnabled(false)
		gridInteraction.tearDown()
		geometryTask?.cancel()
		geometryTask = nil
		pendingAnchor = nil
		super.tearDown()
	}

	private func changedReconfigureIDs(
		previousItems: [HomeFeedItemIdentifier: HomeFeedItemData],
		sectionsChanged: Bool,
		layoutChanged: Bool,
		presentationChanged: Bool,
		badgeChanged: Bool
	) -> Set<HomeFeedItemIdentifier> {
		guard !layoutChanged else { return [] }
		if presentationChanged {
			return Set(orderedItemIDs)
		}
		if !sectionsChanged {
			if showsHero, badgeChanged, let first = orderedItemIDs.first {
				return [first]
			}
			return []
		}
		var toReconfigure = Set<HomeFeedItemIdentifier>()
		for id in orderedItemIDs {
			let isHero = showsHero && id == orderedItemIDs.first
			if let prev = previousItems[id], let current = itemByID[id], prev != current {
				toReconfigure.insert(id)
			} else if badgeChanged && isHero && previousItems[id] != nil {
				toReconfigure.insert(id)
			}
		}
		return toReconfigure
	}

	private func scheduleGeometryReconfigure() {
		geometryTask?.cancel()
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			geometryTask = nil
			reconfigureGrid()
		}
	}

	private func reconfigureGrid() {
		rebuildIndexCaches()
		applySnapshot(
			reconfigureItemIDs: Set(orderedItemIDs),
			reconfigureSkeletons: orderedItemIDs.isEmpty && placeholderCount > 0
		)
		restoreReadingPosition()
	}
}

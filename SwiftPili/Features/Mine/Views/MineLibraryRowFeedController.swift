import UIKit

struct MineLibraryCardItem: Identifiable, Equatable {
	let id: MineRowID
	let title: String
	let sources: VideoCoverSources
	let duration: Int
	let subtitle: String?
	let footer: UIKitRowVideoCell.FooterMode
	let watchProgress: Double?
	let isSelectable: Bool
	let selectionMark: Bool?
	let isUnavailable: Bool
	let statusBadge: String?
	let statusBadgeStyle: UIKitRowVideoCell.StatusBadgeStyle
	let hasTrailingMenu: Bool
	let trailingMenuAccessibilityLabel: String?
	let isTrailingMenuEnabled: Bool
	let menuRevision: Int
	let allowsSwipeDelete: Bool
	let swipeDeleteTitle: String?

	init(
		id: MineRowID,
		title: String,
		sources: VideoCoverSources,
		duration: Int,
		subtitle: String?,
		footer: UIKitRowVideoCell.FooterMode = .none,
		watchProgress: Double? = nil,
		isSelectable: Bool = true,
		selectionMark: Bool? = nil,
		isUnavailable: Bool? = nil,
		statusBadge: String? = nil,
		statusBadgeStyle: UIKitRowVideoCell.StatusBadgeStyle = .neutral,
		hasTrailingMenu: Bool = false,
		trailingMenuAccessibilityLabel: String? = nil,
		isTrailingMenuEnabled: Bool = true,
		menuRevision: Int = 0,
		allowsSwipeDelete: Bool = false,
		swipeDeleteTitle: String? = nil
	) {
		self.id = id
		self.title = title
		self.sources = sources
		self.duration = duration
		self.subtitle = subtitle
		self.footer = footer
		self.watchProgress = watchProgress
		self.isSelectable = isSelectable
		self.selectionMark = selectionMark
		self.isUnavailable = isUnavailable ?? !isSelectable
		self.statusBadge = statusBadge
		self.statusBadgeStyle = statusBadgeStyle
		self.hasTrailingMenu = hasTrailingMenu
		self.trailingMenuAccessibilityLabel = trailingMenuAccessibilityLabel
		self.isTrailingMenuEnabled = isTrailingMenuEnabled
		self.menuRevision = menuRevision
		self.allowsSwipeDelete = allowsSwipeDelete
		self.swipeDeleteTitle = swipeDeleteTitle
	}

	init(rowItem: MineLibraryRowItem) {
		self.init(
			id: rowItem.id,
			title: rowItem.title,
			sources: rowItem.sources,
			duration: rowItem.duration,
			subtitle: rowItem.subtitle,
			footer: rowItem.footer,
			watchProgress: rowItem.watchProgress,
			isSelectable: rowItem.isSelectable,
			isUnavailable: !rowItem.isSelectable,
			statusBadge: rowItem.isSelectable ? nil : String(localized: "Unavailable"),
			statusBadgeStyle: .warning,
			hasTrailingMenu: rowItem.hasTrailingMenu,
			trailingMenuAccessibilityLabel: rowItem.trailingMenuAccessibilityLabel,
			isTrailingMenuEnabled: rowItem.isTrailingMenuEnabled,
			menuRevision: rowItem.menuRevision
		)
	}
}

struct MineLibraryRowSection: Identifiable, Equatable {
	let id: String
	let title: String?
	let items: [MineLibraryCardItem]
}

@MainActor
struct MineLibrarySectionedFeedConfig {
	let sections: [MineLibraryRowSection]
	let placeholderCount: Int
	let placeholderLabel: String
	let footerState: MineFeedFooterState
	let coverPresentation: CoverPresentation
	let onNearEndAppear: (() -> Void)?
	let onFooterAction: (() -> Void)?
	let onSelectItem: (MineRowID) -> Void
	let makeTrailingMenu: ((MineRowID, UIView?) -> UIMenu?)?
	let makeContextMenu: ((MineRowID) -> UIMenu?)?
	let onSwipeDelete: ((MineRowID) -> Void)?
}

extension MineLibraryCardItem {
	func contentWidth(in column: CGFloat) -> CGFloat {
		selectionMark == nil ? column : max(1, column - 36)
	}

	@MainActor
	func configureSelection(on cell: UIKitRowVideoCell) {
		cell.accessibilityTraits = .button
		guard let selectionMark else {
			if !cell.accessories.isEmpty { cell.accessories = [] }
			return
		}
		let icon = UIImageView(image: UIImage(systemName: selectionMark ? "checkmark.circle.fill" : "circle"))
		icon.preferredSymbolConfiguration = .init(textStyle: .title3)
		icon.tintColor = isSelectable ? (selectionMark ? .biliAccent : .secondaryLabel) : .tertiaryLabel
		cell.accessories = [.customView(configuration: .init(customView: icon, placement: .leading()))]
		if selectionMark { cell.accessibilityTraits.insert(.selected) }
		if !isSelectable { cell.accessibilityTraits.insert(.notEnabled) }
	}
}

private enum MineRowSectionKey: Hashable, Sendable {
	case section(String)
	case skeletons
}

private enum MineRowCellKey: Hashable, Sendable {
	case item(MineRowID)
	case skeleton(Int)
}

private struct MineRowRegistrations {
	let row: UICollectionView.CellRegistration<UIKitRowVideoCell, MineLibraryCardItem>
	let skeleton: UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int>
	let header: UICollectionView.SupplementaryRegistration<UIKitFeedSectionHeaderView>
	let footer: UICollectionView.SupplementaryRegistration<MineFeedFooterView>
}

struct LibraryRowDivision {
	let frame: CGRect
	let gap: CGFloat
	let columns: Int?

	/// Use the same column as the rows when a narrow window falls back to one side.
	func controlsFrame(rtl: Bool) -> CGRect {
		guard columns == 2 else { return frame }
		let width = (frame.width - gap) / 2
		return CGRect(x: rtl ? frame.maxX - width : frame.minX, y: frame.minY,
					  width: width, height: frame.height)
	}

	static func resolve(safe: CGRect, contentWidth: CGFloat, division: CGRect?, gap: CGFloat,
						minimumCard: CGFloat = 240) -> Self {
		let centered = CGRect(x: safe.midX - contentWidth / 2, y: safe.minY, width: contentWidth, height: safe.height)
		guard let division, division.height > division.width,
			  division.maxY > centered.minY, division.minY < centered.maxY,
			  division.maxX > centered.minX, division.minX < centered.maxX else {
			return Self(frame: centered, gap: gap, columns: nil)
		}
		let gutter = max(gap, division.width)
		let width = contentWidth - 2 * abs(division.midX - safe.midX)
		if width >= 2 * minimumCard + gutter {
			let frame = CGRect(x: division.midX - width / 2, y: safe.minY, width: width, height: safe.height)
			return Self(frame: frame, gap: gutter, columns: 2)
		}
		let left = division.minX - centered.minX
		let right = centered.maxX - division.maxX
		let singleWidth = max(1, max(left, right) - gap / 2)
		let x = left >= right ? centered.minX : centered.maxX - singleWidth
		return Self(frame: CGRect(x: x, y: safe.minY, width: singleWidth, height: safe.height), gap: gap, columns: 1)
	}
}

@MainActor
final class MineLibraryRowFeedController: UIKitBaseCollectionViewController,
	UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<MineRowID>()

	func registerZoomSource(for id: MineRowID) -> RouteZoomSource {
		RouteZoomSource(id: zoomRegistry.register(key: id))
	}

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] rowID in
			guard let self, let indexPath = dataSource?.indexPath(for: .item(rowID)),
				  let cell = collectionView.cellForItem(at: indexPath) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	private struct PaginationKey: Hashable {
		let count: Int
		let lastID: MineRowID?
	}

	private var dataSource: UICollectionViewDiffableDataSource<MineRowSectionKey, MineRowCellKey>?
	private var currentSections: [MineRowSectionKey] = []
	private var sections: [MineLibraryRowSection] = []
	private var sectionTitleByID: [String: String] = [:]
	private var flatItems: [MineLibraryCardItem] = []
	private var itemByID: [MineRowID: MineLibraryCardItem] = [:]
	private var itemIndexByID: [MineRowID: Int] = [:]
	private var anyItemAllowsSwipeDelete = false
	private var placeholderCount = 0
	private var placeholderLabel = ""
	private var footerState: MineFeedFooterState = .none
	private var coverPresentation = CoverPresentationStore.shared.presentation

	private var onNearEndAppear: (() -> Void)?
	private var onFooterAction: (() -> Void)?
	private var onSelectItem: (MineRowID) -> Void = { _ in }
	private var makeTrailingMenu: ((MineRowID, UIView?) -> UIMenu?)?
	private var makeContextMenu: ((MineRowID) -> UIMenu?)?
	private var onSwipeDelete: ((MineRowID) -> Void)?
	private var geometryTask: Task<Void, Never>?
	private var pendingFooterLayoutInvalidation = false
	private var leaving = false
	private var pendingPagination = false

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		leaving = true
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		leaving = false
		if pendingFooterLayoutInvalidation { invalidateLayoutForFooterIfIdle() }
		if pendingPagination {
			pendingPagination = false
			if let last = collectionView.indexPathsForVisibleItems.max() { willDisplayItem(at: last) }
		}
	}
	private var lastReconfiguredColumnWidth: CGFloat = 0
	private var lastReconfiguredColumnCount: Int = 0

	private func invalidateLayoutForFooterIfIdle() {
		if leaving || collectionView.isDragging || collectionView.isDecelerating {
			pendingFooterLayoutInvalidation = true
			return
		}
		pendingFooterLayoutInvalidation = false
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		UIView.performWithoutAnimation {
			collectionView.collectionViewLayout.invalidateLayout()
		}
		CATransaction.commit()
	}

	override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		super.scrollViewDidEndDragging(scrollView, willDecelerate: decelerate)
		if !decelerate && pendingFooterLayoutInvalidation {
			invalidateLayoutForFooterIfIdle()
		}
	}

	override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		super.scrollViewDidEndDecelerating(scrollView)
		if pendingFooterLayoutInvalidation {
			invalidateLayoutForFooterIfIdle()
		}
	}

	private static func resolvedInsets(
		for totalWidth: CGFloat
	) -> (contentWidth: CGFloat, horizontalInset: CGFloat) {
		let safeWidth = totalWidth > 1 ? totalWidth : FeedWidth.fullContainerSeed
		let baseMargin = FeedColumnPolicy.horizontalMargin(for: safeWidth)
		let contentWidth = LibraryRowMetrics.contentWidth(for: safeWidth)
		let horizontalInset = max(baseMargin, ((safeWidth - contentWidth) / 2).rounded(.down))
		return (contentWidth, horizontalInset)
	}

	private func rowLayout(width: CGFloat) -> LibraryRowDivision {
		let safe = CGRect(x: 0, y: 0, width: width, height: collectionView.bounds.height)
		return LibraryRowDivision.resolve(safe: safe, contentWidth: Self.resolvedInsets(for: width).contentWidth,
										  division: divisionSpan,
										  gap: UIKitFeedLayoutMetrics.gridColumnSpacing,
										  minimumCard: traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 320 : 240)
	}

	override var layoutHorizontalInset: CGFloat {
		let width = isViewLoaded && collectionView.bounds.width > 1
			? collectionView.bounds.width
				- collectionView.safeAreaInsets.left
				- collectionView.safeAreaInsets.right
			: FeedWidth.fullContainerSeed
		guard isViewLoaded, width > 1 else { return Self.resolvedInsets(for: width).horizontalInset }
		return (width - rowLayout(width: width).frame.width) / 2
	}

	private var currentRows: LibraryRowDivision {
		rowLayout(width: collectionView.safeAreaLayoutGuide.layoutFrame.width)
	}

	private var activeColumnCount: Int {
		currentRows.columns ?? max(1, adaptiveColumns(.videoRow, width: currentContentWidth))
	}

	private var activeColumnWidth: CGFloat {
		let rows = currentRows
		let count = rows.columns ?? max(1, adaptiveColumns(.videoRow, width: currentContentWidth))
		return FeedColumnPolicy.columnWidth(availableWidth: currentContentWidth, count: count, spacing: rows.gap)
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self, sectionIndex < currentSections.count else { return nil }
			let effectiveWidth = environment.container.effectiveContentSize.width
			let rows = rowLayout(width: effectiveWidth)
			let frame = rows.frame
			let sectionKey = currentSections[sectionIndex]
			let isSkeleton = sectionKey == .skeletons
			let hasHeader: Bool = switch sectionKey {
			case .section(let id): sectionTitleByID[id] != nil
			case .skeletons: false
			}
			let isLastItemSection = !isSkeleton && sectionIndex == currentSections.count - 1
			let hasFooter = isLastItemSection && footerState != .none
			let section = makeRowSection(
				rows: rows,
				contentWidth: frame.width,
				horizontalInset: frame.minX,
				layoutEnvironment: environment,
				isSkeleton: isSkeleton,
				hasHeader: hasHeader,
				hasFooter: hasFooter,
				isFirstSection: sectionIndex == 0,
				isLastSection: sectionIndex == currentSections.count - 1
			)
			let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
			section.contentInsets.leading = rtl ? effectiveWidth - frame.maxX : frame.minX
			section.contentInsets.trailing = rtl ? frame.minX : effectiveWidth - frame.maxX
			return section
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		if #available(iOS 26.0, *) { collectionView.topEdgeEffect.isHidden = true }
		collectionView.prefetchDataSource = self
		configureDataSource()
		if !flatItems.isEmpty || placeholderCount > 0 { applySnapshot(reconfigureAll: false) }
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let newCols = activeColumnCount
		let colsChanged = lastReconfiguredColumnCount > 0 ? newCols != lastReconfiguredColumnCount : adaptiveColumns(.videoRow, width: oldWidth) != newCols
		let widthChanged = abs(newWidth - lastReconfiguredWidth) > 1.5
		guard colsChanged || widthChanged else { return }

		let isRegular = traitCollection.horizontalSizeClass == .regular
		let oldCoverWidth = LibraryRowMetrics.coverWidth(columnWidth: lastReconfiguredColumnWidth, isRegularWidth: isRegular)
		let newCoverWidth = LibraryRowMetrics.coverWidth(columnWidth: activeColumnWidth, isRegularWidth: isRegular)
		let needsReconfigure = colsChanged
			|| lastReconfiguredColumnWidth <= 1
			|| abs(oldCoverWidth - newCoverWidth) > 0.5

		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		if needsReconfigure, !collectionView.indexPathsForVisibleItems.isEmpty {
			scheduleGeometryReconfigure()
		} else {
			lastReconfiguredWidth = newWidth
			lastReconfiguredColumnWidth = activeColumnWidth
			lastReconfiguredColumnCount = newCols
		}
	}

	override func traitsDidChange() {
		scheduleGeometryReconfigure()
	}

	override func tearDown() {
		geometryTask?.cancel()
		geometryTask = nil
		super.tearDown()
	}

	func update(_ config: MineLibraryRowFeedConfig) {
		let cardItems = config.items.map(MineLibraryCardItem.init(rowItem:))
		let wrappedSections: [MineLibraryRowSection] = cardItems.isEmpty
			? []
			: [MineLibraryRowSection(id: "items", title: config.headerTitle, items: cardItems)]
		updateSectioned(MineLibrarySectionedFeedConfig(
			sections: wrappedSections,
			placeholderCount: config.placeholderCount,
			placeholderLabel: config.placeholderLabel,
			footerState: config.footerState,
			coverPresentation: config.coverPresentation,
			onNearEndAppear: config.onNearEndAppear,
			onFooterAction: config.onFooterAction,
			onSelectItem: config.onSelectItem,
			makeTrailingMenu: config.makeTrailingMenu,
			makeContextMenu: config.makeContextMenu,
			onSwipeDelete: nil
		))
	}

	func updateSectioned(_ config: MineLibrarySectionedFeedConfig) {
		onNearEndAppear = config.onNearEndAppear
		onFooterAction = config.onFooterAction
		onSelectItem = config.onSelectItem
		makeTrailingMenu = config.makeTrailingMenu
		makeContextMenu = config.makeContextMenu
		let swipeHandlerChanged = (config.onSwipeDelete != nil) != (onSwipeDelete != nil)
		onSwipeDelete = config.onSwipeDelete

		let nonEmptySections = config.sections.filter { !$0.items.isEmpty }
		let sectionsChanged = nonEmptySections != sections
		let placeholderChanged = config.placeholderCount != placeholderCount
			|| config.placeholderLabel != placeholderLabel
		let footerChanged = config.footerState != footerState
		let presentationChanged = config.coverPresentation != coverPresentation

		guard sectionsChanged || placeholderChanged || footerChanged || presentationChanged || swipeHandlerChanged else {
			return
		}

		if !sectionsChanged, !flatItems.isEmpty, !presentationChanged, !swipeHandlerChanged {
			placeholderCount = config.placeholderCount
			placeholderLabel = config.placeholderLabel
			let hadFooter = footerState != .none
			footerState = config.footerState
			if isViewLoaded, footerChanged {
				if hadFooter != (footerState != .none) { invalidateLayoutForFooterIfIdle() }
				if footerState != .none { updateVisibleFooter() }
			}
			return
		}

		// Fast-path tail pagination (extending the last section and/or appending new trailing sections).
		if isViewLoaded, !presentationChanged, !swipeHandlerChanged, !sections.isEmpty,
		   nonEmptySections.count >= sections.count, let dataSource {
			let oldCount = sections.count
			let prefixUnchanged = zip(sections.dropLast(), nonEmptySections.prefix(oldCount - 1)).allSatisfy { $0 == $1 }
			let lastOld = sections[oldCount - 1]
			let lastNew = nonEmptySections[oldCount - 1]
			let lastExtends = lastOld.id == lastNew.id && lastOld.title == lastNew.title
				&& lastNew.items.count >= lastOld.items.count
				&& zip(lastOld.items, lastNew.items.prefix(lastOld.items.count)).allSatisfy { $0 == $1 }
			if prefixUnchanged && lastExtends {
				let appendedInLast = Array(lastNew.items.dropFirst(lastOld.items.count))
				let newTrailingSections = Array(nonEmptySections.dropFirst(oldCount))
				var seen = Set<MineRowID>()
				let tailItems = appendedInLast + newTrailingSections.flatMap(\.items)
				let allFresh = !tailItems.isEmpty
					&& tailItems.allSatisfy { itemByID[$0.id] == nil && seen.insert($0.id).inserted }
				if allFresh {
					let trace = FeedPerformanceSignposts.start("LibraryAppend", stage: .ui, count: tailItems.count)
					defer { FeedPerformanceSignposts.finish("LibraryAppend", trace, stage: .ui, count: tailItems.count) }
					let hadFooter = footerState != .none && !flatItems.isEmpty
					let previousSwipeAllowed = anyItemAllowsSwipeDelete
					sections = nonEmptySections
					placeholderCount = config.placeholderCount
					placeholderLabel = config.placeholderLabel
					footerState = config.footerState
					var next = dataSource.snapshot()
					if !appendedInLast.isEmpty {
						for item in appendedInLast {
							itemIndexByID[item.id] = flatItems.count
							flatItems.append(item)
							itemByID[item.id] = item
							if item.allowsSwipeDelete { anyItemAllowsSwipeDelete = true }
						}
						next.appendItems(appendedInLast.map { .item($0.id) }, toSection: .section(lastOld.id))
					}
					var addedHeader = false
					for sec in newTrailingSections {
						if let title = sec.title, !title.isEmpty {
							sectionTitleByID[sec.id] = title
							addedHeader = true
						}
						let key = MineRowSectionKey.section(sec.id)
						next.appendSections([key])
						var keys: [MineRowCellKey] = []
						keys.reserveCapacity(sec.items.count)
						for item in sec.items {
							itemIndexByID[item.id] = flatItems.count
							flatItems.append(item)
							itemByID[item.id] = item
							if item.allowsSwipeDelete { anyItemAllowsSwipeDelete = true }
							keys.append(.item(item.id))
						}
						next.appendItems(keys, toSection: key)
					}
					resetPaginationGate()
					currentSections = next.sectionIdentifiers
					CATransaction.begin()
					CATransaction.setDisableActions(true)
					UIView.performWithoutAnimation {
						dataSource.apply(next, animatingDifferences: false)
					}
					CATransaction.commit()
					let hasFooter = footerState != .none && !flatItems.isEmpty
					let footerSectionMoved = !newTrailingSections.isEmpty && (hadFooter || hasFooter)
					if addedHeader || previousSwipeAllowed != anyItemAllowsSwipeDelete || footerSectionMoved {
						collectionView.collectionViewLayout.invalidateLayout()
					} else if hadFooter != hasFooter {
						invalidateLayoutForFooterIfIdle()
					}
					if oldCount == 1 && sections.count > 1 { updateVisibleHeaders() }
					if footerChanged, hasFooter { updateVisibleFooter() }
					return
				}
			}
		}

		let previousCount = flatItems.count
		let previousByID = itemByID
		let previousTitles = sectionTitleByID
		let previousSwipeAllowed = anyItemAllowsSwipeDelete
		let hadFooter = footerState != .none && !flatItems.isEmpty

		sections = nonEmptySections
		var nextTitleByID: [String: String] = [:]
		var nextFlat: [MineLibraryCardItem] = []
		var nextByID: [MineRowID: MineLibraryCardItem] = [:]
		var nextIndexByID: [MineRowID: Int] = [:]
		var nextSwipeAllowed = false

		for section in nonEmptySections {
			if let title = section.title, !title.isEmpty {
				nextTitleByID[section.id] = title
			}
			for item in section.items where nextByID[item.id] == nil {
				nextIndexByID[item.id] = nextFlat.count
				nextFlat.append(item)
				nextByID[item.id] = item
				if item.allowsSwipeDelete {
					nextSwipeAllowed = true
				}
			}
		}

		sectionTitleByID = nextTitleByID
		flatItems = nextFlat
		itemByID = nextByID
		itemIndexByID = nextIndexByID
		anyItemAllowsSwipeDelete = nextSwipeAllowed
		placeholderCount = config.placeholderCount
		placeholderLabel = config.placeholderLabel
		footerState = config.footerState
		coverPresentation = config.coverPresentation

		if flatItems.count != previousCount {
			resetPaginationGate()
		}

		let hasFooter = footerState != .none && !flatItems.isEmpty
		let headerPresenceChanged = Set(previousTitles.keys) != Set(nextTitleByID.keys)
		let headerTextChanged = previousTitles != nextTitleByID
		let swipeLayoutChanged = swipeHandlerChanged || previousSwipeAllowed != nextSwipeAllowed
		let structuralLayoutChanged = headerPresenceChanged || swipeLayoutChanged

		if isViewLoaded {
			var reconfigureIDs: [MineRowCellKey] = []
			if !presentationChanged {
				for item in flatItems {
					if let previous = previousByID[item.id], previous != item {
						reconfigureIDs.append(.item(item.id))
					}
				}
			}
			applySnapshot(reconfigureKeys: reconfigureIDs, reconfigureAll: presentationChanged)
			let hadItems = previousCount > 0
			if hadItems && (presentationChanged || structuralLayoutChanged) {
				collectionView.collectionViewLayout.invalidateLayout()
			} else if hadItems && hadFooter != hasFooter {
				invalidateLayoutForFooterIfIdle()
			}
			if headerTextChanged {
				updateVisibleHeaders()
			}
			if footerChanged, hasFooter {
				updateVisibleFooter()
			}
		}
	}

	// MARK: - Selection, Highlight & Context Menu

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
		guard let item = rowItem(at: indexPath) else { return false }
		return item.isSelectable
	}

	override func didSelectItem(at indexPath: IndexPath) {
		guard let item = rowItem(at: indexPath), item.isSelectable else { return }
		onSelectItem(item.id)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		shouldHighlightItemAt indexPath: IndexPath
	) -> Bool {
		shouldSelectItem(at: indexPath)
	}

	override func willDisplayItem(at indexPath: IndexPath) {
		guard !leaving else { pendingPagination = true; return }
		guard let onNearEndAppear,
			  let item = rowItem(at: indexPath),
			  let index = itemIndexByID[item.id] else {
			return
		}
		let key = PaginationKey(count: flatItems.count, lastID: flatItems.last?.id)
		triggerNearEndPaginationIfNeeded(
			index: index,
			totalCount: flatItems.count,
			key: key,
			action: onNearEndAppear
		)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		contextMenuConfigurationForItemAt indexPath: IndexPath,
		point: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let makeContextMenu,
			  let item = rowItem(at: indexPath),
			  let menu = makeContextMenu(item.id) else {
			return nil
		}
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
			menu
		}
	}

	// MARK: - UICollectionViewDataSourcePrefetching

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			self?.coverRequest(for: indexPath)
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cancelPrefetchingForItemsAt indexPaths: [IndexPath]
	) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

private extension MineLibraryRowFeedController {
	func trailingSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
		guard let onSwipeDelete,
			  let item = rowItem(at: indexPath),
			  item.allowsSwipeDelete else {
			return nil
		}
		let title = item.swipeDeleteTitle ?? String(localized: "Delete")
		let action = UIContextualAction(style: .destructive, title: title) { _, _, completion in
			onSwipeDelete(item.id)
			completion(true)
		}
		action.image = UIImage(systemName: "trash")
		let configuration = UISwipeActionsConfiguration(actions: [action])
		configuration.performsFirstActionWithFullSwipe = true
		return configuration
	}

	func makeRegistrations() -> MineRowRegistrations {
		let row = UICollectionView.CellRegistration<
			UIKitRowVideoCell,
			MineLibraryCardItem
		> { [weak self] cell, _, item in
			guard let self else { return }
			let menu: UIMenu?
			if item.hasTrailingMenu, makeTrailingMenu != nil {
				let itemID = item.id
				menu = UIMenu(children: [
					UIDeferredMenuElement.uncached { [weak self, weak cell] completion in
						guard let self,
							  let resolved = self.makeTrailingMenu?(itemID, cell) else {
							completion([])
							return
						}
						completion(resolved.children)
					},
				])
			} else {
				menu = nil
			}
			item.configureSelection(on: cell)
			cell.configure(UIKitRowVideoCell.Model(
				style: .library,
				title: item.title,
				sources: item.sources,
				duration: item.duration,
				subtitle: .text(item.subtitle),
				footer: item.footer,
				watchProgress: item.watchProgress,
				isUnavailable: item.isUnavailable,
				statusBadge: item.statusBadge,
				statusBadgeStyle: item.statusBadgeStyle,
				trailingMenu: menu,
				trailingMenuAccessibilityLabel: item.trailingMenuAccessibilityLabel,
				isTrailingMenuEnabled: item.isTrailingMenuEnabled,
				columnWidth: item.contentWidth(in: activeColumnWidth),
				coverPresentation: coverPresentation
			))
		}
		let skeleton = UICollectionView.CellRegistration<UIKitRowSkeletonCell, Int> { [weak self] cell, _, index in
			guard let self else { return }
			cell.configure(
				style: .library,
				columnWidth: activeColumnWidth,
				coverPresentation: coverPresentation,
				accessibilityLabel: index == 0 && !placeholderLabel.isEmpty ? placeholderLabel : nil
			)
		}
		let header = UICollectionView.SupplementaryRegistration<UIKitFeedSectionHeaderView>(
			elementKind: UICollectionView.elementKindSectionHeader
		) { [weak self] view, _, indexPath in
			guard let self,
				  indexPath.section < currentSections.count,
				  case .section(let sectionID) = currentSections[indexPath.section],
				  let title = sectionTitleByID[sectionID] else { return }
			let isMultiSection = sections.count > 1
			view.configure(
				title: title,
				showsDivider: false,
				textStyle: isMultiSection ? .subheadline : .footnote,
				weight: .semibold,
				color: .secondaryLabel
			)
		}
		let footer = UICollectionView.SupplementaryRegistration<MineFeedFooterView>(
			elementKind: UICollectionView.elementKindSectionFooter
		) { [weak self] view, _, _ in
			guard let self else { return }
			view.configure(state: footerState, onAction: { [weak self] in
				self?.onFooterAction?()
			})
		}
		return MineRowRegistrations(row: row, skeleton: skeleton, header: header, footer: footer)
	}

	func configureDataSource() {
		let regs = makeRegistrations()
		let source = UICollectionViewDiffableDataSource<MineRowSectionKey, MineRowCellKey>(
			collectionView: collectionView
		) { [weak self] collectionView, indexPath, cellKey in
			guard let self else { return nil }
			switch cellKey {
			case .item(let id):
				guard let item = itemByID[id] else { return nil }
				return collectionView.dequeueConfiguredReusableCell(using: regs.row, for: indexPath, item: item)
			case .skeleton(let index):
				return collectionView.dequeueConfiguredReusableCell(using: regs.skeleton, for: indexPath, item: index)
			}
		}
		source.supplementaryViewProvider = { collectionView, kind, indexPath in
			if kind == UICollectionView.elementKindSectionHeader {
				return collectionView.dequeueConfiguredReusableSupplementary(using: regs.header, for: indexPath)
			}
			if kind == UICollectionView.elementKindSectionFooter {
				return collectionView.dequeueConfiguredReusableSupplementary(using: regs.footer, for: indexPath)
			}
			return nil
		}
		dataSource = source
	}

	func makeRowSection(
		rows: LibraryRowDivision,
		contentWidth: CGFloat,
		horizontalInset: CGFloat,
		layoutEnvironment: any NSCollectionLayoutEnvironment,
		isSkeleton: Bool,
		hasHeader: Bool,
		hasFooter: Bool,
		isFirstSection: Bool,
		isLastSection: Bool
	) -> NSCollectionLayoutSection {
		let count = rows.columns ?? max(1, adaptiveColumns(.videoRow, width: contentWidth))
		let topInset = isFirstSection ? UIKitFeedLayoutMetrics.topInset : AppSpacing.xs
		let bottomInset = isLastSection ? UIKitFeedLayoutMetrics.bottomInset : AppSpacing.s

		let usesSwipeList = !isSkeleton && count == 1 && onSwipeDelete != nil && anyItemAllowsSwipeDelete
		let section: NSCollectionLayoutSection
		if usesSwipeList {
			var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
			listConfig.backgroundColor = .clear
			listConfig.showsSeparators = false
			listConfig.headerMode = .none
			listConfig.footerMode = .none
			listConfig.headerTopPadding = 0
			listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
				self?.trailingSwipeActions(at: indexPath)
			}
			section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: layoutEnvironment)
		} else {
			let colWidth = FeedColumnPolicy.columnWidth(
				availableWidth: contentWidth,
				count: count,
				spacing: rows.gap
			)
			let isRegular = DeviceCapability.isExpandedRegularCanvas(for: layoutEnvironment.traitCollection)
			let isAccessibility = layoutEnvironment.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			let coverHeight = coverPresentation.height(
				forWidth: LibraryRowMetrics.coverWidth(columnWidth: colWidth, isRegularWidth: isRegular)
			)
			let titleFont = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: layoutEnvironment.traitCollection)
			let metaFont = UIKitFeedFont.font(for: .libraryRowMeta, traitCollection: layoutEnvironment.traitCollection)
			let estimatedHeight: CGFloat = if isAccessibility {
				ceil(coverHeight + 10 + titleFont.lineHeight * 2 + 6 + metaFont.lineHeight)
			} else {
				max(84, ceil(max(coverHeight, 2 + titleFont.lineHeight * 2 + 6 + metaFont.lineHeight + 2)))
			}

			let itemSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0 / CGFloat(count)),
				heightDimension: .estimated(estimatedHeight)
			)
			let item = NSCollectionLayoutItem(layoutSize: itemSize)
			let groupSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(estimatedHeight)
			)
			let group = NSCollectionLayoutGroup.horizontal(
				layoutSize: groupSize,
				repeatingSubitem: item,
				count: count
			)
			group.interItemSpacing = .fixed(rows.gap)

			section = NSCollectionLayoutSection(group: group)
		}

		section.interGroupSpacing = UIKitFeedLayoutMetrics.listRowSpacing
		section.contentInsets = NSDirectionalEdgeInsets(
			top: topInset,
			leading: horizontalInset,
			bottom: bottomInset,
			trailing: horizontalInset
		)

		var supplementaries: [NSCollectionLayoutBoundarySupplementaryItem] = []
		if hasHeader {
			let headerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(32)
			)
			let header = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: headerSize,
				elementKind: UICollectionView.elementKindSectionHeader,
				alignment: .top
			)
			header.pinToVisibleBounds = false
			supplementaries.append(header)
		}
		if hasFooter {
			let footerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(64)
			)
			let footer = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: footerSize,
				elementKind: UICollectionView.elementKindSectionFooter,
				alignment: .bottom
			)
			footer.pinToVisibleBounds = false
			supplementaries.append(footer)
		}
		section.boundarySupplementaryItems = supplementaries
		return section
	}

	func applySnapshot(reconfigureKeys: [MineRowCellKey] = [], reconfigureAll: Bool = false) {
		guard let dataSource else { return }
		var snapshot = NSDiffableDataSourceSnapshot<MineRowSectionKey, MineRowCellKey>()

		if flatItems.isEmpty {
			if placeholderCount > 0 {
				snapshot.appendSections([.skeletons])
				snapshot.appendItems((0..<placeholderCount).map { .skeleton($0) }, toSection: .skeletons)
			}
		} else if sections.count == 1, flatItems.count == sections[0].items.count {
			snapshot.appendSections([.section(sections[0].id)])
			snapshot.appendItems(flatItems.map { .item($0.id) })
		} else {
			var seen = Set<MineRowID>()
			for section in sections {
				let uniqueIDs = section.items.compactMap { item -> MineRowCellKey? in
					guard seen.insert(item.id).inserted else { return nil }
					return .item(item.id)
				}
				guard !uniqueIDs.isEmpty else { continue }
				let key = MineRowSectionKey.section(section.id)
				snapshot.appendSections([key])
				snapshot.appendItems(uniqueIDs, toSection: key)
			}
		}

		if reconfigureAll {
			snapshot.reconfigureItems(snapshot.itemIdentifiers)
		} else if !reconfigureKeys.isEmpty {
			let valid = Set(snapshot.itemIdentifiers)
			let targets = reconfigureKeys.filter { valid.contains($0) }
			if !targets.isEmpty { snapshot.reconfigureItems(targets) }
		}

		let wasPlaceholderOrEmpty = currentSections.isEmpty || currentSections == [.skeletons]
		currentSections = snapshot.sectionIdentifiers
		lastReconfiguredWidth = currentContentWidth
		lastReconfiguredColumnWidth = activeColumnWidth
		lastReconfiguredColumnCount = activeColumnCount
		applyContentRevealTransitionIfNeeded(
			wasPlaceholderOrEmpty: wasPlaceholderOrEmpty,
			hasContent: !flatItems.isEmpty
		)
		if wasPlaceholderOrEmpty, !flatItems.isEmpty {
			dataSource.applySnapshotUsingReloadData(snapshot)
		} else {
			dataSource.apply(snapshot, animatingDifferences: false)
		}
	}

	func updateVisibleHeaders() {
		let isMultiSection = sections.count > 1
		for (index, key) in currentSections.enumerated() {
			guard case .section(let sectionID) = key,
				  let title = sectionTitleByID[sectionID] else { continue }
			let indexPath = IndexPath(item: 0, section: index)
			if let header = collectionView.supplementaryView(
				forElementKind: UICollectionView.elementKindSectionHeader,
				at: indexPath
			) as? UIKitFeedSectionHeaderView {
				header.configure(
					title: title,
					showsDivider: false,
					textStyle: isMultiSection ? .subheadline : .footnote,
					weight: isMultiSection ? .semibold : .medium,
					color: .secondaryLabel
				)
			}
		}
	}

	func updateVisibleFooter() {
		guard !currentSections.isEmpty else { return }
		let indexPath = IndexPath(item: 0, section: currentSections.count - 1)
		if let footer = collectionView.supplementaryView(
			forElementKind: UICollectionView.elementKindSectionFooter,
			at: indexPath
		) as? MineFeedFooterView {
			let oldHeight = footer.bounds.height
			footer.configure(state: footerState, onAction: { [weak self] in
				self?.onFooterAction?()
			})
			let newHeight = footer.sizeThatFits(CGSize(width: max(1, footer.bounds.width), height: .greatestFiniteMagnitude)).height
			if abs(newHeight - oldHeight) > 1 {
				invalidateLayoutForFooterIfIdle()
			}
		}
	}

	func scheduleGeometryReconfigure() {
		geometryTask?.cancel()
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			applySnapshot(reconfigureAll: true)
		}
	}

	func rowItem(at indexPath: IndexPath) -> MineLibraryCardItem? {
		guard let key = dataSource?.itemIdentifier(for: indexPath),
			  case .item(let id) = key else { return nil }
		return itemByID[id]
	}

	func coverRequest(for indexPath: IndexPath) -> UIKitCoverPipeline.CoverRequest? {
		guard let item = rowItem(at: indexPath) else { return nil }
		let isRegular = traitCollection.horizontalSizeClass == .regular
		let coverWidth = LibraryRowMetrics.coverWidth(
			columnWidth: item.contentWidth(in: activeColumnWidth),
			isRegularWidth: isRegular
		)
		return UIKitCoverPipeline.request(
			sources: item.sources,
			drawnBox: coverPresentation.size(width: max(1, coverWidth)),
			presentation: coverPresentation,
			scale: traitCollection.displayScale
		)
	}
}

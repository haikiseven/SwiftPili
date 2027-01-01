import UIKit

struct PGCFollowedPosterData: Identifiable, Equatable, Sendable {
	let id: Int
	let title: String
	let cover: String
	let meta: String
}

struct PGCPosterItemData: Identifiable, Equatable, Sendable {
	let id: Int
	let title: String
	let cover: String
	let badge: String?
	let meta: String?
}

@MainActor
struct PGCFeedConfiguration {
	let followedTitle: String
	let catalogTitle: String
	let followedItems: [BangumiFollowResult.FollowedBangumi]
	let followedRevision: UInt64
	let items: [PGCIndexResult.PGCItem]
	let itemsRevision: UInt64
	let placeholderCount: Int
	let placeholderLabel: String
	let onLastAppear: () -> Void
	let onSelectBangumi: (Int, RouteZoomSource) -> Void
}

private enum PGCSectionKey: Hashable, Sendable {
	case followedRail
	case posters
	case skeletonPosters
}

private enum PGCCellKey: Hashable, Sendable {
	case followed(Int)
	case poster(Int)
	case skeleton(Int)
}

@MainActor
final class PGCFeedCollectionViewController: UIKitBaseCollectionViewController,
	UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<PGCCellKey>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] cellKey in
			guard let self, let indexPath = dataSource?.indexPath(for: cellKey),
				  let cell = collectionView.cellForItem(at: indexPath) else { return nil }
			return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
		}
	}
	private struct PaginationKey: Hashable {
		let count: Int
		let lastID: Int?
	}

	private var dataSource: UICollectionViewDiffableDataSource<PGCSectionKey, PGCCellKey>?
	private var currentSections: [PGCSectionKey] = []
	private var followedTitle = ""
	private var catalogTitle = ""
	private var followedItems: [PGCFollowedPosterData] = []
	private var lastFollowedRevision: UInt64?
	private var followedByID: [Int: PGCFollowedPosterData] = [:]
	private var items: [PGCPosterItemData] = []
	private var lastItemsRevision: UInt64?
	private var itemByID: [Int: PGCPosterItemData] = [:]
	private var itemIndexByID: [Int: Int] = [:]
	private var placeholderCount = 0
	private var placeholderLabel = ""
	private var onLastAppear: () -> Void = {}
	private var onSelectBangumi: (Int, RouteZoomSource) -> Void = { _, _ in }
	private var geometryTask: Task<Void, Never>?

	private var margins = HomeFeedMargins(width: 0, division: nil)
	private var feedWidth: CGFloat { margins.contentWidth(currentContentWidth) }

	override var layoutHorizontalInset: CGFloat { adaptiveFeedInset }

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let next = HomeFeedMargins(in: collectionView, width: currentContentWidth, inset: layoutHorizontalInset)
		guard margins != next else { return }
		margins = next
		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	private func posterCount(_ width: CGFloat) -> Int {
		FeedColumnPolicy.posterColumns(width: width, divided: margins.divided,
									   accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}

	private var railCardWidth: CGFloat {
		margins.divided ? posterColumnWidth : PGCFollowedRailPolicy.cardWidth(availableWidth: feedWidth)
	}

	private var posterColumnCount: Int {
		posterCount(feedWidth)
	}

	private var posterColumnWidth: CGFloat {
		margins.columnWidth(width: feedWidth, count: posterColumnCount)
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self else { return nil }
			let sections = currentSections
			guard sectionIndex < sections.count else { return nil }
			let effectiveWidth = environment.container.effectiveContentSize.width
			let contentWidth = margins.contentWidth(effectiveWidth - layoutHorizontalInset * 2)

			switch sections[sectionIndex] {
			case .followedRail:
				return makeFollowedRailSection(contentWidth: contentWidth)
			case .posters, .skeletonPosters:
				return makePosterGridSection(contentWidth: contentWidth)
			}
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		collectionView.prefetchDataSource = self
		configureDataSource()
		applySnapshot(reconfigureAll: false)
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let oldRailWidth = PGCFollowedRailPolicy.cardWidth(availableWidth: oldWidth)
		let oldCols = adaptivePosters(width: oldWidth)
		let widthChanged = abs(newWidth - lastReconfiguredWidth) > 1.5
		guard oldRailWidth != railCardWidth || oldCols != posterColumnCount || widthChanged else { return }

		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	override func traitsDidChange() {
		updateVisibleSectionHeaders()
		scheduleGeometryReconfigure()
	}

	private func configureSectionHeader(_ view: UIKitFeedSectionHeaderView, for sectionKey: PGCSectionKey?) {
		let style: AppTextStyle = DeviceCapability.isExpandedRegularCanvas(for: traitCollection) ? .title3 : .headline
		switch sectionKey {
		case .followedRail:
			view.configure(
				title: followedTitle,
				showsDivider: false,
				textStyle: style,
				weight: .semibold,
				color: .label,
				topPadding: 14,
				bottomPadding: 10
			)
		case .posters, .skeletonPosters:
			view.configure(
				title: catalogTitle,
				showsDivider: false,
				textStyle: style,
				weight: .semibold,
				color: .label,
				topPadding: AppSpacing.row,
				bottomPadding: 10
			)
		case nil:
			view.configure(title: followedTitle, showsDivider: false)
		}
	}

	private func updateVisibleSectionHeaders() {
		let kind = UICollectionView.elementKindSectionHeader
		for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
			guard let header = collectionView.supplementaryView(forElementKind: kind, at: indexPath)
				as? UIKitFeedSectionHeaderView else { continue }
			let sectionKey = indexPath.section < currentSections.count ? currentSections[indexPath.section] : nil
			configureSectionHeader(header, for: sectionKey)
		}
	}

	func update(_ config: PGCFeedConfiguration) {
		onLastAppear = config.onLastAppear
		onSelectBangumi = config.onSelectBangumi

		let followedListChanged = config.followedRevision != lastFollowedRevision
		let followedChanged = followedListChanged
			|| config.followedTitle != followedTitle
			|| config.catalogTitle != catalogTitle

		let itemsChanged = config.itemsRevision != lastItemsRevision
		let placeholderChanged = config.placeholderCount != placeholderCount
			|| config.placeholderLabel != placeholderLabel

		guard followedChanged || itemsChanged || placeholderChanged else { return }

		let previousFollowedIDs = followedItems.map(\.id)
		let previousItemIDs = items.map(\.id)
		let previousFollowed = followedByID
		let previousItems = itemByID

		followedTitle = config.followedTitle
		catalogTitle = config.catalogTitle
		lastFollowedRevision = config.followedRevision
		if followedListChanged {
			followedItems = config.followedItems.map {
				PGCFollowedPosterData(id: $0.seasonId, title: $0.title ?? "", cover: $0.cover ?? "",
									  meta: $0.progressText ?? $0.newEpShow ?? " ")
			}
			followedByID = Dictionary(uniqueKeysWithValues: followedItems.map { ($0.id, $0) })
		}

		lastItemsRevision = config.itemsRevision
		if itemsChanged {
			items = config.items.map {
				PGCPosterItemData(id: $0.seasonId, title: $0.title, cover: $0.cover,
								  badge: $0.badge, meta: $0.indexShow ?? $0.order)
			}
			itemByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
			itemIndexByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
		}

		placeholderCount = config.placeholderCount
		placeholderLabel = config.placeholderLabel

		if itemsChanged {
			resetPaginationGate()
		}

		let followedSectionToggled = previousFollowedIDs.isEmpty != followedItems.isEmpty
		let followedReplaced = followedListChanged && (
			previousFollowedIDs.isEmpty
			|| followedItems.count < previousFollowedIDs.count
			|| !zip(previousFollowedIDs, followedItems).allSatisfy { $0 == $1.id }
		)
		let itemsReplaced = itemsChanged && (
			previousItemIDs.isEmpty
			|| items.count < previousItemIDs.count
			|| !zip(previousItemIDs, items).allSatisfy { $0 == $1.id }
		)
		if followedSectionToggled || followedReplaced || itemsReplaced {
			prefetchCoordinator.cancelAll()
		}

		if isViewLoaded {
			var reconfigure: [PGCCellKey] = []
			if followedListChanged {
				for item in followedItems {
					if let prev = previousFollowed[item.id], prev != item {
						reconfigure.append(.followed(item.id))
					}
				}
			}
			if itemsChanged {
				for item in items {
					if let prev = previousItems[item.id], prev != item {
						reconfigure.append(.poster(item.id))
					}
				}
			}
			applySnapshot(reconfigureKeys: reconfigure)
		}
	}

	override func tearDown() {
		geometryTask?.cancel()
		geometryTask = nil
		onLastAppear = {}
		onSelectBangumi = { _, _ in }
		collectionView.prefetchDataSource = nil
		collectionView.delegate = nil
		super.tearDown()
	}

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
		bangumiID(at: indexPath) != nil
	}

	override func didSelectItem(at indexPath: IndexPath) {
		guard let seasonID = bangumiID(at: indexPath),
			  let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return }
		let zoomID = zoomRegistry.register(key: cellKey)
		onSelectBangumi(seasonID, RouteZoomSource(id: zoomID))
	}

	override func willDisplayItem(at indexPath: IndexPath) {
		guard isHostActive, isHostTabSelected, let cellKey = dataSource?.itemIdentifier(for: indexPath),
			  case .poster(let seasonID) = cellKey,
			  let index = itemIndexByID[seasonID] else { return }
		let key = PaginationKey(count: items.count, lastID: items.last?.id)
		triggerNearEndPaginationIfNeeded(
			index: index,
			totalCount: items.count,
			key: key,
			action: onLastAppear
		)
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		guard isHostActive, isHostTabSelected else { return }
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

private extension PGCFeedCollectionViewController {
	func configureDataSource() {
		let posterReg = UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model>(
			handler: { cell, _, model in
				cell.configure(model)
			}
		)
		let skeletonReg = UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>(
			handler: { [weak self] cell, _, index in
				guard let self else { return }
				cell.configurePoster(
					columnWidth: posterColumnWidth,
					accessibilityLabel: index == 0 && !placeholderLabel.isEmpty ? placeholderLabel : nil
				)
			}
		)
		let headerReg = UICollectionView.SupplementaryRegistration<UIKitFeedSectionHeaderView>(
			elementKind: UICollectionView.elementKindSectionHeader
		) { [weak self] view, _, indexPath in
			guard let self else { return }
			let sectionKey = indexPath.section < currentSections.count ? currentSections[indexPath.section] : nil
			configureSectionHeader(view, for: sectionKey)
		}

		let source = UICollectionViewDiffableDataSource<PGCSectionKey, PGCCellKey>(
			collectionView: collectionView
		) { [weak self] collectionView, indexPath, cellKey in
			self?.dequeueCell(
				in: collectionView,
				at: indexPath,
				for: cellKey,
				posterReg: posterReg,
				skeletonReg: skeletonReg
			)
		}
		source.supplementaryViewProvider = { collectionView, kind, indexPath in
			guard kind == UICollectionView.elementKindSectionHeader else { return nil }
			return collectionView.dequeueConfiguredReusableSupplementary(
				using: headerReg,
				for: indexPath
			)
		}
		dataSource = source
	}

	func dequeueCell(
		in collectionView: UICollectionView,
		at indexPath: IndexPath,
		for cellKey: PGCCellKey,
		posterReg: UICollectionView.CellRegistration<UIKitPosterCardCell, UIKitPosterCardCell.Model>,
		skeletonReg: UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>
	) -> UICollectionViewCell? {
		switch cellKey {
		case .followed(let id):
			guard let item = followedByID[id] else { return nil }
			let model = UIKitPosterCardCell.Model(
				title: item.title,
				meta: item.meta,
				coverURL: item.cover,
				badge: nil,
				cardWidth: railCardWidth,
				displayMode: .entire,
				requestsServerCrop: false,
				titleRole: .shelfCardTitle
			)
			return collectionView.dequeueConfiguredReusableCell(using: posterReg, for: indexPath, item: model)
		case .poster(let id):
			guard let item = itemByID[id] else { return nil }
			let model = UIKitPosterCardCell.Model(
				title: item.title,
				meta: item.meta,
				coverURL: item.cover,
				badge: item.badge,
				cardWidth: posterColumnWidth,
				displayMode: .fill,
				requestsServerCrop: true,
				titleRole: .cardTitle
			)
			return collectionView.dequeueConfiguredReusableCell(using: posterReg, for: indexPath, item: model)
		case .skeleton(let index):
			return collectionView.dequeueConfiguredReusableCell(using: skeletonReg, for: indexPath, item: index)
		}
	}

	func applyMargins(_ section: NSCollectionLayoutSection) {
		let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		section.contentInsets.leading += rtl ? margins.right : margins.left
		section.contentInsets.trailing += rtl ? margins.left : margins.right
	}

	func makeFollowedRailSection(contentWidth: CGFloat) -> NSCollectionLayoutSection {
		let cardWidth = PGCFollowedRailPolicy.cardWidth(availableWidth: contentWidth)
		let estimatedHeight = (cardWidth * 4 / 3).rounded() + 56
		let itemSize = NSCollectionLayoutSize(
			widthDimension: .absolute(cardWidth),
			heightDimension: .estimated(estimatedHeight)
		)
		let item = NSCollectionLayoutItem(layoutSize: itemSize)
		let groupSize = NSCollectionLayoutSize(
			widthDimension: .absolute(cardWidth),
			heightDimension: .estimated(estimatedHeight)
		)
		let group = margins.divided ? margins.posterGroup(contentWidth: contentWidth, traitCollection: traitCollection)
			: NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])

		let section = NSCollectionLayoutSection(group: group)
		section.orthogonalScrollingBehavior = margins.divided ? .groupPaging : .continuous
		section.interGroupSpacing = UIKitFeedLayoutMetrics.gridColumnSpacing
		section.contentInsets = NSDirectionalEdgeInsets(
			top: 0,
			leading: layoutHorizontalInset,
			bottom: AppSpacing.m,
			trailing: layoutHorizontalInset
		)

		applyMargins(section)
		let headerSize = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1.0),
			heightDimension: .estimated(48)
		)
		let header = NSCollectionLayoutBoundarySupplementaryItem(
			layoutSize: headerSize,
			elementKind: UICollectionView.elementKindSectionHeader,
			alignment: .top
		)
		section.boundarySupplementaryItems = [header]
		return section
	}

	func makePosterGridSection(contentWidth: CGFloat) -> NSCollectionLayoutSection {
		let group = margins.posterGroup(contentWidth: contentWidth, traitCollection: traitCollection)
		let showsCatalogHeader = !followedItems.isEmpty && !catalogTitle.isEmpty
		let section = NSCollectionLayoutSection(group: group)
		section.interGroupSpacing = UIKitFeedLayoutMetrics.gridRowSpacing
		section.contentInsets = NSDirectionalEdgeInsets(
			top: showsCatalogHeader ? AppSpacing.xs : UIKitFeedLayoutMetrics.subBarTopInset,
			leading: layoutHorizontalInset,
			bottom: UIKitFeedLayoutMetrics.bottomInset,
			trailing: layoutHorizontalInset
		)
		applyMargins(section)
		if showsCatalogHeader {
			let headerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(56)
			)
			let header = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: headerSize,
				elementKind: UICollectionView.elementKindSectionHeader,
				alignment: .top
			)
			section.boundarySupplementaryItems = [header]
		}
		return section
	}

	func applySnapshot(reconfigureKeys: [PGCCellKey] = [], reconfigureAll: Bool = false) {
		guard let dataSource else { return }
		var snapshot = NSDiffableDataSourceSnapshot<PGCSectionKey, PGCCellKey>()

		if !followedItems.isEmpty {
			snapshot.appendSections([.followedRail])
			snapshot.appendItems(followedItems.map { .followed($0.id) }, toSection: .followedRail)
		}

		if items.isEmpty {
			if placeholderCount > 0 {
				let count = max(posterColumnCount * 2, placeholderCount)
				snapshot.appendSections([.skeletonPosters])
				snapshot.appendItems((0..<count).map { .skeleton($0) }, toSection: .skeletonPosters)
			}
		} else {
			snapshot.appendSections([.posters])
			snapshot.appendItems(items.map { .poster($0.id) }, toSection: .posters)
		}

		if reconfigureAll {
			snapshot.reconfigureItems(snapshot.itemIdentifiers)
		} else if !reconfigureKeys.isEmpty {
			let valid = Set(snapshot.itemIdentifiers)
			let targets = reconfigureKeys.filter { valid.contains($0) }
			if !targets.isEmpty { snapshot.reconfigureItems(targets) }
		}

		let wasPlaceholderOrEmpty = !currentSections.contains(.posters)
		lastReconfiguredWidth = currentContentWidth
		currentSections = snapshot.sectionIdentifiers
		applyContentRevealTransitionIfNeeded(wasPlaceholderOrEmpty: wasPlaceholderOrEmpty, hasContent: !items.isEmpty)
		dataSource.apply(snapshot, animatingDifferences: false)
	}

	func scheduleGeometryReconfigure() {
		guard geometryTask == nil else { return }
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			geometryTask = nil
			applySnapshot(reconfigureAll: true)
		}
	}

	func bangumiID(at indexPath: IndexPath) -> Int? {
		guard let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return nil }
		switch cellKey {
		case .followed(let id), .poster(let id): return id
		case .skeleton: return nil
		}
	}

	func coverRequest(for indexPath: IndexPath) -> UIKitCoverPipeline.CoverRequest? {
		guard let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return nil }
		switch cellKey {
		case .followed(let id):
			guard let item = followedByID[id] else { return nil }
			let width = max(1, railCardWidth)
			return UIKitCoverPipeline.request(
				urlString: item.cover,
				drawnBox: CGSize(width: width, height: (width * 4 / 3).rounded()),
				displayMode: .entire,
				requestsServerCrop: false,
				scale: traitCollection.displayScale
			)
		case .poster(let id):
			guard let item = itemByID[id] else { return nil }
			let width = max(1, posterColumnWidth)
			return UIKitCoverPipeline.request(
				urlString: item.cover,
				drawnBox: CGSize(width: width, height: (width * 4 / 3).rounded()),
				displayMode: .fill,
				requestsServerCrop: true,
				scale: traitCollection.displayScale
			)
		case .skeleton:
			return nil
		}
	}
}

@MainActor
extension HomeFeedMargins {
	func posterGroup(contentWidth: CGFloat, traitCollection: UITraitCollection) -> NSCollectionLayoutGroup {
		let count = FeedColumnPolicy.posterColumns(width: contentWidth, divided: divided,
			accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
		let colWidth = self.columnWidth(width: contentWidth, count: count)
		let coverHeight = (colWidth * 4 / 3).rounded()
		let titleFont = UIKitFeedFont.font(for: .cardTitle, weight: .semibold, traitCollection: traitCollection)
		let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traitCollection)
		let exactHeight = max(80, coverHeight + 7 + ceil(titleFont.lineHeight * 2) + 3 + ceil(metaFont.lineHeight) + 2)
		let isA11y = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		let heightDim: NSCollectionLayoutDimension = isA11y ? .estimated(exactHeight) : .absolute(exactHeight)
		let itemSize = NSCollectionLayoutSize(
			widthDimension: self.divided ? .absolute(colWidth) : .fractionalWidth(1.0 / CGFloat(count)),
			heightDimension: heightDim
		)
		let item = NSCollectionLayoutItem(layoutSize: itemSize)
		let groupSize = NSCollectionLayoutSize(
			widthDimension: .fractionalWidth(1.0),
			heightDimension: heightDim
		)
		if self.divided {
			let items = (0..<count).map { index in
				let card = NSCollectionLayoutItem(layoutSize: itemSize)
				let gap = index == count / 2 - 1 ? self.spacing : AppSpacing.column
				card.edgeSpacing = NSCollectionLayoutEdgeSpacing(leading: nil, top: nil,
					trailing: .fixed(index == count - 1 ? 0 : gap), bottom: nil)
				return card
			}
			return .horizontal(layoutSize: groupSize, subitems: items)
		}
		let group = NSCollectionLayoutGroup.horizontal(
			layoutSize: groupSize,
			repeatingSubitem: item,
			count: count
		)
		group.interItemSpacing = .fixed(UIKitFeedLayoutMetrics.gridColumnSpacing)
		return group
	}
}

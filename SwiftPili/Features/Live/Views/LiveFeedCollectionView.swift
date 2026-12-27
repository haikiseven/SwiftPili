import UIKit

struct LiveFeedItemData: Identifiable, Equatable, Sendable {
	let id: Int
	let roomID: Int
	let title: String
	let uname: String
	let areaName: String?
	let coverURL: String
	let displayOnline: String
	let liveStatus: Int?
}

@MainActor
private struct LiveFeedConfiguration {
	let items: [LiveFeedItemData]
	let cardsRevision: UInt64?
	let coverPresentation: CoverPresentation
	let showsSkeletons: Bool
	let skeletonLabel: String
	let canLoadMore: Bool
	let paginationCursor: String
	let onLastAppear: () -> Void
	let onSelectRoom: (Int, RouteZoomSource) -> Void
}

private enum LiveFeedSectionKey: Hashable, Sendable {
	case cards
	case skeletonCards
}

private enum LiveFeedCellKey: Hashable, Sendable {
	case card(Int)
	case skeleton(Int)
}

@MainActor
final class LiveFeedCollectionViewController: UIKitBaseCollectionViewController,
	UICollectionViewDataSourcePrefetching, ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<LiveFeedCellKey>()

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
		let cursor: String
	}

	private var dataSource: UICollectionViewDiffableDataSource<LiveFeedSectionKey, LiveFeedCellKey>?
	private var currentSections: [LiveFeedSectionKey] = []
	private var items: [LiveFeedItemData] = []
	private var lastCardsRevision: UInt64?
	private var itemByID: [Int: LiveFeedItemData] = [:]
	private var itemIndexByID: [Int: Int] = [:]
	private var coverPresentation = CoverPresentation(aspect: .current, display: .current)
	private var showsSkeletons = false
	private var skeletonLabel = ""
	private var canLoadMore = false
	private var paginationCursor = ""
	private var onLastAppear: () -> Void = {}
	private var onSelectRoom: (Int, RouteZoomSource) -> Void = { _, _ in }
	private var geometryTask: Task<Void, Never>?

	struct Panes: Equatable {
		let leading: CGFloat
		let trailing: CGFloat
		let gap: CGFloat
		init?(bounds: CGRect, division: CGRect?, rtl: Bool) {
			guard let division else { return nil }
			let inset = AppSpacing.inset + UIKitFeedLayoutMetrics.gridColumnSpacing / 2
			let left = division.minX - bounds.minX - inset
			let right = bounds.maxX - division.maxX - inset
			guard min(left, right) >= 150 else { return nil }
			leading = rtl ? right : left
			trailing = rtl ? left : right
			gap = division.width + UIKitFeedLayoutMetrics.gridColumnSpacing
		}
	}
	private var panes: Panes?
	private var liveColumnCount: Int { columns(for: currentContentWidth) }

	func columns(for width: CGFloat) -> Int {
		let usable = panes.map { 2 * min($0.leading, $0.trailing) + UIKitFeedLayoutMetrics.gridColumnSpacing } ?? width
		let automatic = FeedColumnPolicy.homeGridColumns(width: usable, divided: panes != nil, traits: traitCollection)
		return gridInteraction.columns(width: usable, pane: panes.map { min($0.leading, $0.trailing) }, automatic: automatic)
	}

	override var layoutHorizontalInset: CGFloat { adaptiveFeedInset }

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let next = Panes(bounds: view.safeAreaLayoutGuide.layoutFrame, division: view.activeVerticalDivision,
						 rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
		guard next != panes else { return }
		panes = next
		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	private func liveColumnWidth(_ index: Int) -> CGFloat {
		if let panes {
			let half = max(1, liveColumnCount / 2)
			let width = index % liveColumnCount < half ? panes.leading : panes.trailing
			return FeedColumnPolicy.columnWidth(availableWidth: width, count: half, spacing: UIKitFeedLayoutMetrics.gridColumnSpacing)
		}
		return FeedColumnPolicy.columnWidth(
			availableWidth: currentContentWidth,
			count: liveColumnCount,
			spacing: UIKitFeedLayoutMetrics.gridColumnSpacing
		)
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
			guard let self else { return nil }
			let effectiveWidth = environment.container.effectiveContentSize.width
			let contentWidth = max(1, effectiveWidth - layoutHorizontalInset * 2)
			let isSkeleton = sectionIndex < currentSections.count && currentSections[sectionIndex] == .skeletonCards
			return makeGridSection(
				contentWidth: contentWidth,
				traitCollection: environment.traitCollection,
				isSkeleton: isSkeleton
			)
		}
	}

	private let gridInteraction = FeedGridInteraction()

	override func viewDidLoad() {
		super.viewDidLoad()
		configureDataSource()
		gridInteraction.install(on: collectionView, source: dataSource, options: { [weak self] in
			guard let self else { return ([], 0) }
			let profile = FeedGridProfile.current(collectionView)
			return (profile.allowed(width: currentContentWidth, pane: panes.map { min($0.leading, $0.trailing) }), liveColumnCount)
		}, refresh: { [weak self] in
			guard let self else { return }
			prefetchCoordinator.cancelAll()
			collectionView.collectionViewLayout.invalidateLayout()
			reconfigureGrid()
		})
		collectionView.prefetchDataSource = self
		applySnapshot()
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let oldColumns = columns(for: oldWidth)
		let widthChanged = abs(newWidth - lastReconfiguredWidth) > 1.5
		guard oldColumns != liveColumnCount || widthChanged else { return }

		prefetchCoordinator.cancelAll()
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	override func traitsDidChange() {
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	func update(state: LiveListViewModel.SectionState, loading: Bool,
				onLastAppear: @escaping () -> Void, onSelectRoom: @escaping (Int, RouteZoomSource) -> Void) {
		let cards = state.cards
		let rows = lastCardsRevision == state.cardsRevision ? items : cards.map { card in
			LiveFeedItemData(id: card.id, roomID: card.roomid, title: card.title, uname: card.uname,
							 areaName: card.areaName, coverURL: card.displayCover,
							 displayOnline: card.displayOnline, liveStatus: card.liveStatus)
		}
		update(LiveFeedConfiguration(items: rows, cardsRevision: state.cardsRevision,
			coverPresentation: CoverPresentationStore.shared.presentation, showsSkeletons: loading,
			skeletonLabel: String(localized: "Loading live streams"),
			canLoadMore: state.hasMore && !state.isLoading && state.loadFailure == nil,
			paginationCursor: "page:\(state.page)", onLastAppear: onLastAppear, onSelectRoom: onSelectRoom))
	}

	private func update(_ config: LiveFeedConfiguration) {
		onLastAppear = config.onLastAppear
		onSelectRoom = config.onSelectRoom
		canLoadMore = config.canLoadMore

		if config.paginationCursor != paginationCursor {
			paginationCursor = config.paginationCursor
			resetPaginationGate()
		}

		let itemsChanged: Bool
		if let incomingRev = config.cardsRevision, let currentRev = lastCardsRevision,
		   incomingRev == currentRev {
			itemsChanged = false
		} else {
			itemsChanged = config.items != items
		}
		let presentationChanged = config.coverPresentation != coverPresentation
		let skeletonChanged = config.showsSkeletons != showsSkeletons
			|| config.skeletonLabel != skeletonLabel

		lastCardsRevision = config.cardsRevision
		guard itemsChanged || presentationChanged || skeletonChanged else { return }

		let previousCount = items.count
		let previousIDs = items.map(\.id)
		let previousByID = itemByID

		if itemsChanged {
			items = config.items
			itemByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
			itemIndexByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
		}
		coverPresentation = config.coverPresentation
		showsSkeletons = config.showsSkeletons
		skeletonLabel = config.skeletonLabel

		if items.count != previousCount {
			resetPaginationGate()
		}
		let isDatasetReplaced = itemsChanged && (
			previousIDs.isEmpty
			|| items.count < previousIDs.count
			|| !zip(previousIDs, items).allSatisfy { $0 == $1.id }
		)
		if presentationChanged || isDatasetReplaced {
			prefetchCoordinator.cancelAll()
		}
		if presentationChanged {
			collectionView.collectionViewLayout.invalidateLayout()
		}

		if isViewLoaded {
			let reconfigureKeys: [LiveFeedCellKey] = if presentationChanged {
				items.map { .card($0.id) }
			} else if itemsChanged {
				items.compactMap { item in
					if let prev = previousByID[item.id], prev != item {
						return .card(item.id)
					}
					return nil
				}
			} else {
				[]
			}
			applySnapshot(
				reconfigureKeys: reconfigureKeys,
				reconfigureSkeletons: items.isEmpty && (presentationChanged || skeletonChanged)
			)
		}
	}

	override func tearDown() {
		gridInteraction.tearDown()
		onLastAppear = {}
		onSelectRoom = { _, _ in }
		collectionView.backgroundView = nil
		geometryTask?.cancel()
		geometryTask = nil
		super.tearDown()
	}

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool {
		roomID(at: indexPath) != nil
	}

	override func didSelectItem(at indexPath: IndexPath) {
		guard let roomID = roomID(at: indexPath),
			  let cellKey = dataSource?.itemIdentifier(for: indexPath) else { return }
		let zoomID = zoomRegistry.register(key: cellKey)
		onSelectRoom(roomID, RouteZoomSource(id: zoomID))
	}

	override func willDisplayItem(at indexPath: IndexPath) {
		guard isHostActive, isHostTabSelected,
			  canLoadMore,
			  let roomID = roomID(at: indexPath),
			  let index = itemIndexByID[roomID] else {
			return
		}
		let key = PaginationKey(
			count: items.count,
			lastID: items.last?.id,
			cursor: paginationCursor
		)
		triggerNearEndPaginationIfNeeded(
			index: index,
			totalCount: items.count,
			key: key,
			action: onLastAppear
		)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		prefetchItemsAt indexPaths: [IndexPath]
	) {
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

private extension LiveFeedCollectionViewController {
	func configureDataSource() {
		let cardReg = UICollectionView.CellRegistration<UIKitLiveGridCell, UIKitLiveGridCell.Model>(
			handler: { cell, _, model in
				cell.configure(model)
			}
		)
		let skeletonReg = UICollectionView.CellRegistration<UIKitGridSkeletonCell, Int>(
			handler: { [weak self] cell, _, index in
				guard let self else { return }
				cell.configure(
					columnWidth: liveColumnWidth(index),
					coverPresentation: coverPresentation,
					accessibilityLabel: index == 0 && !skeletonLabel.isEmpty ? skeletonLabel : nil
				)
			}
		)

		dataSource = UICollectionViewDiffableDataSource<LiveFeedSectionKey, LiveFeedCellKey>(
			collectionView: collectionView
		) { [weak self] collectionView, indexPath, cellKey in
			guard let self else { return nil }
			switch cellKey {
			case .card(let id):
				guard let item = itemByID[id] else { return nil }
				let model = UIKitLiveGridCell.Model(
					title: item.title,
					uname: item.uname,
					areaName: item.areaName,
					coverURL: item.coverURL,
					displayOnline: item.displayOnline,
					liveStatus: item.liveStatus,
					columnWidth: liveColumnWidth(indexPath.item),
					coverPresentation: coverPresentation
				)
				return collectionView.dequeueConfiguredReusableCell(
					using: cardReg,
					for: indexPath,
					item: model
				)
			case .skeleton(let index):
				return collectionView.dequeueConfiguredReusableCell(
					using: skeletonReg,
					for: indexPath,
					item: index
				)
			}
		}
	}

	func makeGridSection(
		contentWidth: CGFloat,
		traitCollection: UITraitCollection,
		isSkeleton: Bool
	) -> NSCollectionLayoutSection {
		let count = columns(for: contentWidth)
		let colWidth = panes.map {
			FeedColumnPolicy.columnWidth(availableWidth: max($0.leading, $0.trailing), count: count / 2,
										 spacing: UIKitFeedLayoutMetrics.gridColumnSpacing)
		} ?? FeedColumnPolicy.columnWidth(
			availableWidth: contentWidth,
			count: count,
			spacing: UIKitFeedLayoutMetrics.gridColumnSpacing
		)
		let coverHeight = max(1, coverPresentation.height(forWidth: max(1, colWidth)))
		let itemSize: NSCollectionLayoutSize
		let groupSize: NSCollectionLayoutSize
		if isSkeleton {
			let skeletonHeight = max(60, coverHeight + 42)
			itemSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0 / CGFloat(count)),
				heightDimension: .estimated(skeletonHeight)
			)
			groupSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(skeletonHeight)
			)
		} else {
			let titleFont = UIKitFeedFont.font(
				for: .narrowCardTitle,
				weight: .medium,
				traitCollection: traitCollection
			)
			let metaFont = UIKitFeedFont.font(
				for: .narrowCardMeta,
				traitCollection: traitCollection
			)
			let titleLineHeight = max(
				ceil(titleFont.lineHeight),
				ceil(("中文" as NSString).size(withAttributes: [.font: titleFont]).height)
			)
			let metaLineHeight = max(
				ceil(metaFont.lineHeight),
				ceil(("中文" as NSString).size(withAttributes: [.font: metaFont]).height)
			)
			let exactRowHeight = max(
				60,
				coverHeight + 8 + titleLineHeight + 5 + metaLineHeight + 2
			)
			itemSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0 / CGFloat(count)),
				heightDimension: .fractionalHeight(1.0)
			)
			groupSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .absolute(exactRowHeight)
			)
		}
		let item = NSCollectionLayoutItem(layoutSize: itemSize)
		let group: NSCollectionLayoutGroup
		if let panes {
			let groups = [panes.leading, panes.trailing].map { width in
				let size = NSCollectionLayoutSize(widthDimension: .absolute(width), heightDimension: groupSize.heightDimension)
				let cardWidth = FeedColumnPolicy.columnWidth(
					availableWidth: width, count: count / 2, spacing: UIKitFeedLayoutMetrics.gridColumnSpacing
				)
				let card = NSCollectionLayoutItem(layoutSize: .init(
					widthDimension: .absolute(cardWidth), heightDimension: itemSize.heightDimension
				))
				let side = NSCollectionLayoutGroup.horizontal(layoutSize: size, repeatingSubitem: card, count: count / 2)
				side.interItemSpacing = .fixed(UIKitFeedLayoutMetrics.gridColumnSpacing)
				return side
			}
			group = .horizontal(layoutSize: groupSize, subitems: groups)
			group.interItemSpacing = .fixed(panes.gap)
		} else {
			group = .horizontal(layoutSize: groupSize, repeatingSubitem: item, count: count)
			group.interItemSpacing = .fixed(UIKitFeedLayoutMetrics.gridColumnSpacing)
		}

		let section = NSCollectionLayoutSection(group: group)
		section.interGroupSpacing = UIKitFeedLayoutMetrics.gridRowSpacing
		section.contentInsets = NSDirectionalEdgeInsets(
			top: UIKitFeedLayoutMetrics.subBarTopInset,
			leading: layoutHorizontalInset,
			bottom: UIKitFeedLayoutMetrics.bottomInset,
			trailing: layoutHorizontalInset
		)
		return section
	}

	func applySnapshot(
		reconfigureKeys: [LiveFeedCellKey] = [],
		reconfigureAll: Bool = false,
		reconfigureSkeletons: Bool = false
	) {
		guard let dataSource else { return }
		var snapshot = NSDiffableDataSourceSnapshot<LiveFeedSectionKey, LiveFeedCellKey>()

		if items.isEmpty {
			if showsSkeletons {
				let count = max(liveColumnCount * 2, 6)
				snapshot.appendSections([.skeletonCards])
				snapshot.appendItems((0..<count).map { .skeleton($0) }, toSection: .skeletonCards)
				if reconfigureSkeletons || reconfigureAll {
					snapshot.reconfigureItems(snapshot.itemIdentifiers)
				}
			}
		} else {
			snapshot.appendSections([.cards])
			snapshot.appendItems(items.map { .card($0.id) }, toSection: .cards)
			if reconfigureAll {
				snapshot.reconfigureItems(snapshot.itemIdentifiers)
			} else if !reconfigureKeys.isEmpty {
				let valid = Set(snapshot.itemIdentifiers)
				let targets = reconfigureKeys.filter { valid.contains($0) }
				if !targets.isEmpty {
					snapshot.reconfigureItems(targets)
				}
			}
		}

		let wasPlaceholderOrEmpty = !currentSections.contains(.cards)
		lastReconfiguredWidth = currentContentWidth
		currentSections = snapshot.sectionIdentifiers
		applyContentRevealTransitionIfNeeded(wasPlaceholderOrEmpty: wasPlaceholderOrEmpty, hasContent: !items.isEmpty)
		dataSource.apply(snapshot, animatingDifferences: false)
	}

	func scheduleGeometryReconfigure() {
		geometryTask?.cancel()
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			reconfigureGrid()
		}
	}

	private func reconfigureGrid() {
		applySnapshot(
			reconfigureAll: !items.isEmpty,
			reconfigureSkeletons: items.isEmpty && showsSkeletons
		)
	}

	func roomID(at indexPath: IndexPath) -> Int? {
		guard let cellKey = dataSource?.itemIdentifier(for: indexPath),
			  case .card(let id) = cellKey else {
			return nil
		}
		return itemByID[id]?.roomID
	}

	func coverRequest(for indexPath: IndexPath) -> UIKitCoverPipeline.CoverRequest? {
		guard let cellKey = dataSource?.itemIdentifier(for: indexPath),
			  case .card(let id) = cellKey,
			  let item = itemByID[id] else {
			return nil
		}
		return UIKitCoverPipeline.request(
			sources: .singleUnclassified(item.coverURL),
			drawnBox: coverPresentation.size(width: max(1, liveColumnWidth(indexPath.item))),
			presentation: coverPresentation,
			scale: traitCollection.displayScale
		)
	}
}

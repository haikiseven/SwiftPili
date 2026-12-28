import UIKit

struct FavoritePreviewIdentity: Equatable {
	let resourceKey: String
	let title: String
	let author: String
	let cover: String?
	let duration: Int?
	let playable: Bool

	init(_ item: FavoriteContentResult.FavoriteMedia) {
		resourceKey = item.resourceKey
		title = item.title
		author = item.upper?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		cover = item.cover
		duration = item.duration
		playable = item.isPlayableVideo
	}
}

struct FavoriteFolderRowData: Identifiable, Equatable {
	let folder: FavoriteFolderResult.FavoriteFolder
	let previews: [FavoriteContentResult.FavoriteMedia]
	let isPreviewLoaded: Bool
	let isPreviewFailed: Bool
	let needsPreview: Bool
	let isOwned: Bool

	var id: Int { folder.id }

	init(
		folder: FavoriteFolderResult.FavoriteFolder,
		previews: [FavoriteContentResult.FavoriteMedia],
		isPreviewLoaded: Bool,
		isPreviewFailed: Bool = false,
		needsPreview: Bool? = nil,
		isOwned: Bool = true
	) {
		self.folder = folder
		self.previews = previews
		self.isPreviewLoaded = isPreviewLoaded
		self.isPreviewFailed = isPreviewFailed
		self.needsPreview = needsPreview ?? (!isPreviewLoaded && !isPreviewFailed)
		self.isOwned = isOwned
	}

	func folderChanged(from other: Self) -> Bool {
		folder.id != other.folder.id
			|| folder.title != other.folder.title
			|| folder.mediaCount != other.folder.mediaCount
			|| folder.attr != other.folder.attr
			|| folder.type != other.folder.type
			|| folder.intro != other.folder.intro
			|| folder.upper?.name != other.folder.upper?.name
			|| isOwned != other.isOwned
	}

	func hasVisualDifference(from other: Self) -> Bool {
		folderChanged(from: other)
			|| isPreviewLoaded != other.isPreviewLoaded
			|| isPreviewFailed != other.isPreviewFailed
			|| !previews.elementsEqual(other.previews, by: { FavoritePreviewIdentity($0) == FavoritePreviewIdentity($1) })
	}

	static func == (lhs: Self, rhs: Self) -> Bool {
		!lhs.hasVisualDifference(from: rhs)
			&& lhs.needsPreview == rhs.needsPreview
	}
}

@MainActor
struct FavoritesCollectionConfig {
	let rows: [FavoriteFolderRowData]
	let placeholderCount: Int
	let placeholderLabel: String
	let isMutating: Bool
	let previewGeneration: UInt64
	let coverPresentation: CoverPresentation
	let onNeedPreview: (Int) -> Void
	let onRetryPreview: ((Int) -> Void)?
	let onNearEnd: (() -> Void)?
	let onOpenFolder: (FavoriteFolderResult.FavoriteFolder) -> Void
	let onSelectVideo: (VideoRouteTarget) -> Void
	let onRequestEdit: ((FavoriteFolderResult.FavoriteFolder) -> Void)?
	let onRequestUnsubscribe: ((FavoriteFolderResult.FavoriteFolder) -> Void)?
	let onRequestDelete: (FavoriteFolderResult.FavoriteFolder) -> Void
}

private enum FavoritesSectionKey: Hashable, Sendable {
	case folders
	case skeletons
}

private enum FavoritesCellKey: Hashable, Sendable {
	case folder(Int)
	case skeleton(Int)
}

@MainActor
final class FavoritesCollectionViewController: UIKitBaseCollectionViewController {
	private struct PaginationKey: Hashable {
		let count: Int
		let lastID: Int?
	}

	private var dataSource: UICollectionViewDiffableDataSource<FavoritesSectionKey, FavoritesCellKey>?
	private var currentSections: [FavoritesSectionKey] = []
	private var rows: [FavoriteFolderRowData] = []
	private var rowByID: [Int: FavoriteFolderRowData] = [:]
	private var rowIndexByID: [Int: Int] = [:]
	private var placeholderCount = 0
	private var placeholderLabel = ""
	private var isMutating = false
	private var previewGeneration: UInt64 = 0
	private var coverPresentation = CoverPresentationStore.shared.presentation

	private var onNeedPreview: (Int) -> Void = { _ in }
	private var onRetryPreview: ((Int) -> Void)?
	private var onNearEnd: (() -> Void)?
	private var onOpenFolder: (FavoriteFolderResult.FavoriteFolder) -> Void = { _ in }
	private var onSelectVideo: (VideoRouteTarget) -> Void = { _ in }
	private var onRequestEdit: ((FavoriteFolderResult.FavoriteFolder) -> Void)?
	private var onRequestUnsubscribe: ((FavoriteFolderResult.FavoriteFolder) -> Void)?
	private var onRequestDelete: (FavoriteFolderResult.FavoriteFolder) -> Void = { _ in }
	private var geometryTask: Task<Void, Never>?
	private var previewCheckTask: Task<Void, Never>?

	var viewModel: FavoritesViewModel?

	override var allowsSelectionHighlight: Bool { false }

	private var dividedMargins: HomeFeedMargins {
		let width = shelfContainerWidth
		guard isViewLoaded, width > 1 else { return HomeFeedMargins(width: 0, division: nil) }
		return HomeFeedMargins(width: width, division: divisionSpan)
	}

	override func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
			let isSkeleton = if let self, sectionIndex < self.currentSections.count {
				self.currentSections[sectionIndex] == .skeletons
			} else {
				false
			}
			if let self {
				let margins = self.dividedMargins
				if margins.divided {
					let rtl = self.collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
					let total = margins.homeWidth(self.shelfContainerWidth)
					let leftW = max(1, margins.homeColumn(width: total, count: 2, item: 0, rtl: rtl))
					let rightW = max(1, margins.homeColumn(width: total, count: 2, item: 1, rtl: rtl))
					let est: CGFloat = 210
					let item1 = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
						widthDimension: .absolute(leftW), heightDimension: .estimated(est)
					))
					item1.edgeSpacing = .init(leading: nil, top: nil, trailing: .fixed(margins.spacing), bottom: nil)
					let item2 = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
						widthDimension: .absolute(rightW), heightDimension: .estimated(est)
					))
					let group = NSCollectionLayoutGroup.horizontal(
						layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(est)),
						subitems: [item1, item2]
					)
					let section = NSCollectionLayoutSection(group: group)
					section.interGroupSpacing = AppSpacing.s
					section.contentInsets = NSDirectionalEdgeInsets(
						top: AppSpacing.xs, leading: 0, bottom: AppSpacing.m, trailing: 0
					)
					return section
				}
			}
			var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
			listConfig.backgroundColor = .clear
			listConfig.showsSeparators = false
			if !isSkeleton {
				listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
					self?.trailingSwipeActions(at: indexPath)
				}
			}
			let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: layoutEnvironment)
			if isSkeleton {
				section.interGroupSpacing = AppSpacing.s
				section.contentInsets = NSDirectionalEdgeInsets(
					top: AppSpacing.xs,
					leading: 0,
					bottom: AppSpacing.m,
					trailing: 0
				)
			}
			if let self {
				// A partial window with room for one shelf still needs its asymmetric margins.
				let margins = self.dividedMargins
				let rtl = self.collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
				section.contentInsets.leading += rtl ? margins.right : margins.left
				section.contentInsets.trailing += rtl ? margins.left : margins.right
			}
			return section
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		if #available(iOS 26.0, *) { collectionView.topEdgeEffect.isHidden = true }
		configureDataSource()
		if !rows.isEmpty || placeholderCount > 0 { applySnapshot(reconfigureAll: false) }
	}

	static func shelfWidth(bounds: CGFloat, safe: UIEdgeInsets) -> CGFloat {
		max(0, bounds - safe.left - safe.right)
	}

	private var shelfContainerWidth: CGFloat {
		Self.shelfWidth(bounds: collectionView.bounds.width, safe: collectionView.safeAreaInsets)
	}

	override func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {
		let oldCard = FeedColumnPolicy.shelfCardWidth(availableWidth: oldWidth)
		let newCard = FeedColumnPolicy.shelfCardWidth(availableWidth: newWidth)
		guard oldCard != newCard || abs(newWidth - lastReconfiguredWidth) > 1.5 else { return }
		collectionView.collectionViewLayout.invalidateLayout()
		scheduleGeometryReconfigure()
	}

	override func traitsDidChange() {
		scheduleGeometryReconfigure()
	}

	override func tearDown() {
		geometryTask?.cancel()
		geometryTask = nil
		previewCheckTask?.cancel()
		previewCheckTask = nil
		super.tearDown()
	}

	override func shouldSelectItem(at indexPath: IndexPath) -> Bool { false }

	override func willDisplayItem(at indexPath: IndexPath) {
		guard let key = dataSource?.itemIdentifier(for: indexPath),
			  case .folder(let folderID) = key,
			  let row = rowByID[folderID] else {
			return
		}
		if row.needsPreview && !prefetchCoordinator.fastScroll {
			onNeedPreview(folderID)
		}
		if let onNearEnd, let index = rowIndexByID[folderID] {
			let pageKey = PaginationKey(count: rows.count, lastID: rows.last?.id)
			triggerNearEndPaginationIfNeeded(
				index: index,
				totalCount: rows.count,
				key: pageKey,
				action: onNearEnd
			)
		}
	}

	override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		super.scrollViewDidEndDragging(scrollView, willDecelerate: decelerate)
		if !decelerate { scheduleVisiblePreviewRequests() }
	}

	override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		super.scrollViewDidEndDecelerating(scrollView)
		scheduleVisiblePreviewRequests()
	}

	func collectionView(
		_ collectionView: UICollectionView,
		contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
		point: CGPoint
	) -> UIContextMenuConfiguration? {
		guard !isMutating,
			  let indexPath = indexPaths.first,
			  let key = dataSource?.itemIdentifier(for: indexPath),
			  case .folder(let folderID) = key,
			  let row = rowByID[folderID] else {
			return nil
		}

		let actions = makeContextActions(for: row)
		guard !actions.isEmpty else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
			UIMenu(children: actions)
		}
	}

	func update(_ config: FavoritesCollectionConfig) {
		onNeedPreview = config.onNeedPreview
		onRetryPreview = config.onRetryPreview
		onNearEnd = config.onNearEnd
		onOpenFolder = config.onOpenFolder
		onSelectVideo = config.onSelectVideo
		onRequestEdit = config.onRequestEdit
		onRequestUnsubscribe = config.onRequestUnsubscribe
		onRequestDelete = config.onRequestDelete
		isMutating = config.isMutating

		var seenIncoming = Set<Int>()
		let incomingRows = config.rows.filter { seenIncoming.insert($0.id).inserted }
		let rowsChanged = incomingRows != rows
		let placeholderChanged = config.placeholderCount != placeholderCount
			|| config.placeholderLabel != placeholderLabel
		let presentationChanged = config.coverPresentation != coverPresentation
		let generationChanged = config.previewGeneration != previewGeneration

		guard rowsChanged || placeholderChanged || presentationChanged || generationChanged else { return }

		let previousCount = rows.count
		// Preview rows reserve their height. A completed request only needs to
		// update the visible shelf, without applying another whole-list snapshot.
		if isViewLoaded, !rows.isEmpty, !generationChanged, !presentationChanged, !placeholderChanged,
		   rows.count == incomingRows.count, rows.elementsEqual(incomingRows, by: { !$0.folderChanged(from: $1) }) {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			UIView.performWithoutAnimation {
				for (index, next) in incomingRows.enumerated() where rows[index] != next {
					rowByID[next.id] = next
					let path = IndexPath(item: index, section: 0)
					guard rows[index].hasVisualDifference(from: next),
						  let cell = collectionView.cellForItem(at: path) as? FavoriteFolderShelfCell else { continue }
					configureFolder(cell, at: path, row: next)
				}
			}
			CATransaction.commit()
			rows = incomingRows
			if !prefetchCoordinator.fastScroll { scheduleVisiblePreviewRequests() }
			return
		}

		// Fast-path tail pagination for appended folders without rebuilding unchanged rows.
		if isViewLoaded, !rows.isEmpty, !generationChanged, !presentationChanged, !placeholderChanged,
		   incomingRows.count > rows.count, let dataSource, currentSections == [.folders],
		   zip(rows, incomingRows.prefix(rows.count)).allSatisfy({ $0.id == $1.id && !$0.folderChanged(from: $1) }) {
			let appended = Array(incomingRows.dropFirst(rows.count))
			var seen = Set<Int>()
			if appended.allSatisfy({ rowByID[$0.id] == nil && seen.insert($0.id).inserted }) {
				let oldRows = rows
				rows = incomingRows
				for (offset, row) in appended.enumerated() {
					rowByID[row.id] = row
					rowIndexByID[row.id] = oldRows.count + offset
				}
				resetPaginationGate()
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				UIView.performWithoutAnimation {
					for (index, next) in incomingRows.prefix(oldRows.count).enumerated() where oldRows[index] != next {
						rowByID[next.id] = next
						let path = IndexPath(item: index, section: 0)
						guard oldRows[index].hasVisualDifference(from: next),
							  let cell = collectionView.cellForItem(at: path) as? FavoriteFolderShelfCell else { continue }
						configureFolder(cell, at: path, row: next)
					}
					var next = dataSource.snapshot()
					next.appendItems(appended.map { .folder($0.id) }, toSection: .folders)
					dataSource.apply(next, animatingDifferences: false)
				}
				CATransaction.commit()
				if !prefetchCoordinator.fastScroll { scheduleVisiblePreviewRequests() }
				return
			}
		}
		let previousByID = rowByID
		let wasSkeleton = rows.isEmpty && placeholderCount > 0
		rows = incomingRows
		rowByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
		rowIndexByID = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
		placeholderCount = config.placeholderCount
		placeholderLabel = config.placeholderLabel
		previewGeneration = config.previewGeneration
		coverPresentation = config.coverPresentation
		let isSkeletonNow = rows.isEmpty && placeholderCount > 0

		if rows.count != previousCount {
			resetPaginationGate()
		}

		if isViewLoaded {
			var reconfigure: [FavoritesCellKey] = []
			if !presentationChanged {
				for row in rows {
					if let previous = previousByID[row.id] {
						if previous.hasVisualDifference(from: row) {
							reconfigure.append(.folder(row.id))
						}
					} else {
						reconfigure.append(.folder(row.id))
					}
				}
			}
			applySnapshot(reconfigureKeys: reconfigure, reconfigureAll: presentationChanged)
			if wasSkeleton != isSkeletonNow {
				collectionView.collectionViewLayout.invalidateLayout()
			}
		}
	}

	private func trailingSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
		guard !isMutating,
			  let key = dataSource?.itemIdentifier(for: indexPath),
			  case .folder(let folderID) = key,
			  let row = rowByID[folderID] else {
			return nil
		}

		if row.isOwned {
			guard !row.folder.isDefault else { return nil }
			var actions: [UIContextualAction] = []
			let deleteAction = UIContextualAction(
				style: .destructive,
				title: String(localized: "Delete Folder")
			) { [weak self] _, _, completion in
				self?.onRequestDelete(row.folder)
				completion(true)
			}
			deleteAction.image = UIImage(systemName: "trash")
			actions.append(deleteAction)

			if onRequestEdit != nil {
				let editAction = UIContextualAction(
					style: .normal,
					title: String(localized: "Edit Folder")
				) { [weak self] _, _, completion in
					self?.onRequestEdit?(row.folder)
					completion(true)
				}
				editAction.image = UIImage(systemName: "pencil")
				editAction.backgroundColor = .biliAccent
				actions.append(editAction)
			}

			let config = UISwipeActionsConfiguration(actions: actions)
			config.performsFirstActionWithFullSwipe = false
			return config
		}

		guard onRequestUnsubscribe != nil else { return nil }
		let unsubscribeAction = UIContextualAction(
			style: .destructive,
			title: String(localized: "Unsubscribe")
		) { [weak self] _, _, completion in
			self?.onRequestUnsubscribe?(row.folder)
			completion(true)
		}
		unsubscribeAction.image = UIImage(systemName: "star.slash")
		let config = UISwipeActionsConfiguration(actions: [unsubscribeAction])
		config.performsFirstActionWithFullSwipe = false
		return config
	}

	func actionAnchor(for folderID: Int) -> UIView? {
		guard let path = dataSource?.indexPath(for: .folder(folderID)),
			  let cell = collectionView.cellForItem(at: path) as? FavoriteFolderShelfCell else { return nil }
		return cell.actionAnchor
	}

	private func makeContextActions(for row: FavoriteFolderRowData) -> [UIAction] {
		if row.isOwned {
			var actions: [UIAction] = []
			let isDefaultSave = DefaultFavoriteFolderStore.isDefault(folderID: row.folder.id)
			actions.append(UIAction(
				title: isDefaultSave
					? String(localized: "Clear Default Save Folder")
					: String(localized: "Set as Default Save Folder"),
				image: UIImage(systemName: isDefaultSave ? "star.slash" : "star.circle.fill")
			) { _ in
				if isDefaultSave {
					DefaultFavoriteFolderStore.set(nil)
				} else {
					DefaultFavoriteFolderStore.set(DefaultFavoriteFolder(id: row.folder.id, title: row.folder.title))
				}
				UINotificationFeedbackGenerator().notificationOccurred(.success)
			})
			guard !row.folder.isDefault else { return actions }
			if onRequestEdit != nil {
				actions.append(UIAction(
					title: String(localized: "Edit Folder"),
					image: UIImage(systemName: "pencil")
				) { [weak self] _ in
					self?.onRequestEdit?(row.folder)
				})
			}
			actions.append(UIAction(
				title: String(localized: "Delete Folder"),
				image: UIImage(systemName: "trash"),
				attributes: .destructive
			) { [weak self] _ in
				self?.onRequestDelete(row.folder)
			})
			return actions
		}

		guard onRequestUnsubscribe != nil else { return [] }
		return [
			UIAction(
				title: String(localized: "Unsubscribe"),
				image: UIImage(systemName: "star.slash"),
				attributes: .destructive
			) { [weak self] _ in
				self?.onRequestUnsubscribe?(row.folder)
			}
		]
	}

	private func cellContainerWidth(for indexPath: IndexPath) -> CGFloat {
		let margins = dividedMargins
		guard margins.divided else { return margins.contentWidth(shelfContainerWidth) }
		let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		return margins.homeColumn(
			width: margins.homeWidth(shelfContainerWidth),
			count: 2,
			item: indexPath.item,
			rtl: rtl
		)
	}

	private func configureFolder(_ cell: FavoriteFolderShelfCell, at path: IndexPath, row: FavoriteFolderRowData) {
		cell.configure(
			row: row, containerWidth: cellContainerWidth(for: path), coverPresentation: coverPresentation,
			onOpenFolder: { [weak self] in self?.onOpenFolder(row.folder) },
			onSelectVideo: { [weak self] target in self?.onSelectVideo(target) },
			onRetryPreview: { [weak self] in self?.onRetryPreview?(row.folder.id) },
			reservesShelfHeight: true
		)
	}

	private func configureDataSource() {
		let folderReg = UICollectionView.CellRegistration<FavoriteFolderShelfCell, FavoriteFolderRowData>(
			handler: { [weak self] cell, path, row in self?.configureFolder(cell, at: path, row: row) }
		)
		let skeletonReg = UICollectionView.CellRegistration<FavoriteFolderSkeletonCell, Int>(
			handler: { [weak self] cell, path, index in
				guard let self else { return }
				cell.configure(
					containerWidth: cellContainerWidth(for: path),
					coverPresentation: coverPresentation,
					accessibilityLabel: index == 0 && !placeholderLabel.isEmpty ? placeholderLabel : nil
				)
			}
		)

		dataSource = UICollectionViewDiffableDataSource<FavoritesSectionKey, FavoritesCellKey>(
			collectionView: collectionView
		) { [weak self] collectionView, indexPath, cellKey in
			guard let self else { return nil }
			switch cellKey {
			case .folder(let id):
				guard let row = rowByID[id] else { return nil }
				return collectionView.dequeueConfiguredReusableCell(using: folderReg, for: indexPath, item: row)
			case .skeleton(let index):
				return collectionView.dequeueConfiguredReusableCell(using: skeletonReg, for: indexPath, item: index)
			}
		}
	}

	private func applySnapshot(reconfigureKeys: [FavoritesCellKey] = [], reconfigureAll: Bool = false) {
		guard let dataSource else { return }
		var snapshot = NSDiffableDataSourceSnapshot<FavoritesSectionKey, FavoritesCellKey>()

		if rows.isEmpty {
			if placeholderCount > 0 {
				snapshot.appendSections([.skeletons])
				snapshot.appendItems((0..<placeholderCount).map { .skeleton($0) }, toSection: .skeletons)
			}
		} else {
			snapshot.appendSections([.folders])
			snapshot.appendItems(rows.map { .folder($0.id) }, toSection: .folders)
		}

		if reconfigureAll {
			snapshot.reconfigureItems(snapshot.itemIdentifiers)
		} else if !reconfigureKeys.isEmpty {
			let valid = Set(snapshot.itemIdentifiers)
			let targets = Array(Set(reconfigureKeys).intersection(valid))
			if !targets.isEmpty { snapshot.reconfigureItems(targets) }
		}

		let wasPlaceholderOrEmpty = currentSections.isEmpty || currentSections == [.skeletons]
		currentSections = snapshot.sectionIdentifiers
		lastReconfiguredWidth = currentContentWidth
		if wasPlaceholderOrEmpty && !rows.isEmpty {
			applyContentRevealTransitionIfNeeded(wasPlaceholderOrEmpty: true, hasContent: true)
			dataSource.apply(snapshot, animatingDifferences: false)
		} else {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			UIView.performWithoutAnimation {
				dataSource.apply(snapshot, animatingDifferences: false)
			}
			CATransaction.commit()
		}
		scheduleVisiblePreviewRequests()
	}

	private func scheduleVisiblePreviewRequests() {
		previewCheckTask?.cancel()
		previewCheckTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			self.requestMissingPreviewsForVisibleItems()
		}
	}

	private func requestMissingPreviewsForVisibleItems() {
		guard let dataSource else { return }
		for indexPath in collectionView.indexPathsForVisibleItems.sorted() {
			guard let key = dataSource.itemIdentifier(for: indexPath),
				  case .folder(let folderID) = key,
				  let row = rowByID[folderID],
				  row.needsPreview else {
				continue
			}
			onNeedPreview(folderID)
		}
	}

	private func scheduleGeometryReconfigure() {
		geometryTask?.cancel()
		geometryTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			applySnapshot(reconfigureAll: true)
		}
	}
}

@MainActor
private final class FavoriteFolderSkeletonCell: UICollectionViewListCell {
	private let iconShape = UIView()
	private let titleShape = UIView()
	private let countShape = UIView()
	private let trailingShape = UIView()
	private let shelfClipContainer = UIView()
	private let cardsStack = UIStackView()
	private var cardColumns: [SkeletonCardView] = []
	private var headerLeadingConstraint: NSLayoutConstraint?
	private var headerTrailingConstraint: NSLayoutConstraint?
	private var cardsLeadingConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		isUserInteractionEnabled = false
		automaticallyUpdatesBackgroundConfiguration = false
		backgroundConfiguration = .clear()

		iconShape.translatesAutoresizingMaskIntoConstraints = false
		iconShape.backgroundColor = .secondarySystemFill
		iconShape.layer.cornerRadius = 7
		iconShape.layer.cornerCurve = .continuous
		contentView.addSubview(iconShape)

		titleShape.translatesAutoresizingMaskIntoConstraints = false
		titleShape.backgroundColor = .secondarySystemFill
		titleShape.layer.cornerRadius = AppRadius.badge
		titleShape.layer.cornerCurve = .continuous
		contentView.addSubview(titleShape)

		countShape.translatesAutoresizingMaskIntoConstraints = false
		countShape.backgroundColor = .tertiarySystemFill
		countShape.layer.cornerRadius = 9
		countShape.layer.cornerCurve = .continuous
		contentView.addSubview(countShape)

		trailingShape.translatesAutoresizingMaskIntoConstraints = false
		trailingShape.backgroundColor = .tertiarySystemFill
		trailingShape.layer.cornerRadius = AppRadius.badge
		trailingShape.layer.cornerCurve = .continuous
		contentView.addSubview(trailingShape)

		shelfClipContainer.translatesAutoresizingMaskIntoConstraints = false
		shelfClipContainer.clipsToBounds = true
		contentView.addSubview(shelfClipContainer)

		cardsStack.translatesAutoresizingMaskIntoConstraints = false
		cardsStack.axis = .horizontal
		cardsStack.alignment = .top
		cardsStack.spacing = 12
		shelfClipContainer.addSubview(cardsStack)

		for _ in 0..<4 {
			let card = SkeletonCardView()
			cardColumns.append(card)
			cardsStack.addArrangedSubview(card)
		}

		let headerLeading = iconShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
		let headerTrailing = trailingShape.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
		let cardsLeading = cardsStack.leadingAnchor.constraint(equalTo: shelfClipContainer.leadingAnchor, constant: 16)
		headerLeadingConstraint = headerLeading
		headerTrailingConstraint = headerTrailing
		cardsLeadingConstraint = cardsLeading

		NSLayoutConstraint.activate([
			headerLeading,
			iconShape.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
			iconShape.widthAnchor.constraint(equalToConstant: 36),
			iconShape.heightAnchor.constraint(equalToConstant: 36),

			titleShape.leadingAnchor.constraint(equalTo: iconShape.trailingAnchor, constant: 12),
			titleShape.topAnchor.constraint(equalTo: iconShape.topAnchor, constant: 2),
			titleShape.widthAnchor.constraint(equalToConstant: 118),
			titleShape.heightAnchor.constraint(equalToConstant: 14),

			countShape.leadingAnchor.constraint(equalTo: titleShape.leadingAnchor),
			countShape.bottomAnchor.constraint(equalTo: iconShape.bottomAnchor, constant: -2),
			countShape.widthAnchor.constraint(equalToConstant: 52),
			countShape.heightAnchor.constraint(equalToConstant: 10),

			headerTrailing,
			trailingShape.centerYAnchor.constraint(equalTo: iconShape.centerYAnchor),
			trailingShape.widthAnchor.constraint(equalToConstant: 10),
			trailingShape.heightAnchor.constraint(equalToConstant: 12),

			shelfClipContainer.topAnchor.constraint(equalTo: iconShape.bottomAnchor, constant: 14),
			shelfClipContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			shelfClipContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			shelfClipContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),

			cardsLeading,
			cardsStack.topAnchor.constraint(equalTo: shelfClipContainer.topAnchor),
			cardsStack.bottomAnchor.constraint(equalTo: shelfClipContainer.bottomAnchor),
		])
	}

	func configure(
		containerWidth: CGFloat,
		coverPresentation: CoverPresentation,
		accessibilityLabel: String?
	) {
		let resolvedWidth = containerWidth > 1 ? containerWidth : FeedWidth.fullContainerSeed
		let margin = FeedColumnPolicy.horizontalMargin(for: resolvedWidth)
		headerLeadingConstraint?.constant = margin
		headerTrailingConstraint?.constant = -margin
		cardsLeadingConstraint?.constant = margin

		let availableShelfWidth = max(240, resolvedWidth - margin * 2)
		let cardWidth = FeedColumnPolicy.shelfCardWidth(availableWidth: availableShelfWidth)
		let cardHeight = coverPresentation.height(forWidth: cardWidth)
		for card in cardColumns {
			card.configure(width: cardWidth, coverHeight: cardHeight)
		}

		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}

	@MainActor
	private final class SkeletonCardView: UIView {
		private let coverShape = UIView()
		private let titleOne = UIView()
		private let titleTwo = UIView()
		private let metaShape = UIView()
		private var widthConstraint: NSLayoutConstraint?
		private var coverHeightConstraint: NSLayoutConstraint?

		override init(frame: CGRect) {
			super.init(frame: frame)
			setup()
		}

		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		private func setup() {
			translatesAutoresizingMaskIntoConstraints = false
			coverShape.translatesAutoresizingMaskIntoConstraints = false
			coverShape.backgroundColor = .secondarySystemFill
			coverShape.layer.cornerRadius = AppRadius.thumbnail
			coverShape.layer.cornerCurve = .continuous
			addSubview(coverShape)

			for shape in [titleOne, titleTwo, metaShape] {
				shape.translatesAutoresizingMaskIntoConstraints = false
				shape.backgroundColor = .secondarySystemFill
				shape.layer.cornerRadius = AppRadius.badge
				shape.layer.cornerCurve = .continuous
				addSubview(shape)
			}
			metaShape.alpha = 0.65

			let w = widthAnchor.constraint(equalToConstant: 136)
			let h = coverShape.heightAnchor.constraint(equalToConstant: 78)
			widthConstraint = w
			coverHeightConstraint = h

			NSLayoutConstraint.activate([
				w,
				coverShape.topAnchor.constraint(equalTo: topAnchor),
				coverShape.leadingAnchor.constraint(equalTo: leadingAnchor),
				coverShape.trailingAnchor.constraint(equalTo: trailingAnchor),
				h,
				titleOne.topAnchor.constraint(equalTo: coverShape.bottomAnchor, constant: 7),
				titleOne.leadingAnchor.constraint(equalTo: leadingAnchor),
				titleOne.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.88),
				titleOne.heightAnchor.constraint(equalToConstant: 11),
				titleTwo.topAnchor.constraint(equalTo: titleOne.bottomAnchor, constant: 4),
				titleTwo.leadingAnchor.constraint(equalTo: leadingAnchor),
				titleTwo.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.56),
				titleTwo.heightAnchor.constraint(equalToConstant: 11),
				metaShape.topAnchor.constraint(equalTo: titleTwo.bottomAnchor, constant: 7),
				metaShape.leadingAnchor.constraint(equalTo: leadingAnchor),
				metaShape.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.42),
				metaShape.heightAnchor.constraint(equalToConstant: 10),
				metaShape.bottomAnchor.constraint(equalTo: bottomAnchor),
			])
		}

		func configure(width: CGFloat, coverHeight: CGFloat) {
			widthConstraint?.constant = max(1, width)
			coverHeightConstraint?.constant = max(1, coverHeight)
		}
	}
}

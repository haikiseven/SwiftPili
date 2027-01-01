import UIKit

@MainActor
final class UIKitFolderIconView: UIView {
	private let iconView = UIImageView(image: UIImage(systemName: "folder.fill"))
	private let size: CGFloat

	init(size: CGFloat) {
		self.size = size
		super.init(frame: .zero)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		layer.cornerRadius = size * 0.24
		layer.cornerCurve = .continuous

		iconView.translatesAutoresizingMaskIntoConstraints = false
		iconView.contentMode = .scaleAspectFit
		iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(weight: .medium)
		addSubview(iconView)

		let iconSize = size * 0.42
		NSLayoutConstraint.activate([
			widthAnchor.constraint(equalToConstant: size),
			heightAnchor.constraint(equalToConstant: size),
			iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
			iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
			iconView.widthAnchor.constraint(equalToConstant: iconSize),
			iconView.heightAnchor.constraint(equalToConstant: iconSize),
		])
		refreshAccent()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window != nil {
			refreshAccent()
		}
	}

	func refreshAccent() {
		let accent = UIColor(AccentStore.shared.semanticAccent)
		backgroundColor = accent.withAlphaComponent(0.14)
		iconView.tintColor = accent
	}
}

/// One title and one metadata line across browsing, management and folder selection.
@MainActor
final class FavoriteFolderHeading: UIStackView {
	private let name = UILabel()
	private let metadata = UILabel()
	private var lock: UIImageView?

	override init(frame: CGRect) {
		super.init(frame: frame)
		axis = .vertical
		spacing = 3
		name.font = UIKitFeedFont.systemFont(textStyle: .body, weight: .semibold, traitCollection: traitCollection)
		name.numberOfLines = 0
		name.textColor = .label
		metadata.font = .preferredFont(forTextStyle: .footnote)
		metadata.textColor = .secondaryLabel
		metadata.numberOfLines = 0
		for label in [name, metadata] {
			label.adjustsFontForContentSizeCategory = true
			label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		}
		addArrangedSubview(name)
		addArrangedSubview(metadata)
	}

	required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(title: String, count: Int?, isPrivate: Bool, kind: String?) {
		name.text = title
		if isPrivate && lock == nil {
			let lock = UIImageView(image: UIImage(systemName: "lock.fill"))
			self.lock = lock
			name.removeFromSuperview()
			lock.tintColor = .secondaryLabel
			lock.preferredSymbolConfiguration = .init(textStyle: .caption1)
			lock.setContentCompressionResistancePriority(.required, for: .horizontal)
			let heading = UIStackView(arrangedSubviews: [name, lock, UIView()])
			// A symbol image can invalidate its own baseline as the list sizes the row.
			// Keep the lock out of baseline constraints so layout can settle.
			heading.alignment = .center
			heading.spacing = 6
			insertArrangedSubview(heading, at: 0)
		}
		lock?.isHidden = !isPrivate
		let countText = count.map { String(format: String(localized: "%lld items"), $0) }
		let details = [kind, countText].compactMap { $0 }
		metadata.text = details.joined(separator: "  ")
		metadata.isHidden = details.isEmpty
		accessibilityLabel = ([title, isPrivate ? String(localized: "Private Folder") : nil]
			.compactMap { $0 } + details).joined(separator: ", ")
	}
}

@MainActor
final class FavoriteFolderShelfCell: UICollectionViewListCell {
	private enum ShelfItem {
		case skeleton(Int)
		case media(FavoriteContentResult.FavoriteMedia)
		case seeMore
	}

	private enum ShelfItemIdentity: Equatable {
		case skeleton(Int)
		case media(FavoritePreviewIdentity)
		case seeMore
	}

	private struct ShelfRenderKey: Equatable {
		let itemIDs: [ShelfItemIdentity]
		let cardWidth: Int
		let cardHeight: Int
		let shelfHeight: Int
		let margin: Int
		let coverPresentation: CoverPresentation
		let sizeCategory: UIContentSizeCategory
	}

	private static let compactStatusHeight: CGFloat = 44

	private let headerButton = UIButton(type: .custom)
	var actionAnchor: UIView { headerButton }
	private let folderIcon = UIKitFolderIconView(size: 36)
	private let heading = FavoriteFolderHeading(frame: .zero)
	private let divider = UIView()
	private let chevronView = UIImageView(image: UIImage(systemName: "chevron.forward"))
	private var statusContainer: UIView?
	private lazy var statusStack = UIStackView()
	private lazy var statusIcon = UIImageView()
	private lazy var statusLabel = UILabel()
	private lazy var retryButton = UIButton(type: .system)

	private lazy var shelfLayout: UICollectionViewFlowLayout = {
		let layout = UICollectionViewFlowLayout()
		layout.scrollDirection = .horizontal
		layout.minimumInteritemSpacing = 12
		layout.minimumLineSpacing = 12
		layout.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
		return layout
	}()
	private lazy var shelfCollectionView: UICollectionView = {
		let view = UICollectionView(frame: .zero, collectionViewLayout: shelfLayout)
		view.backgroundColor = .clear
		view.scrollsToTop = false
		view.showsHorizontalScrollIndicator = false
		view.alwaysBounceHorizontal = true
		view.clipsToBounds = true
		view.registerUnavailableCell()
		view.dataSource = self
		view.delegate = self
		view.prefetchDataSource = self
		return view
	}()
	private let prefetchCoordinator = UIKitPrefetchCoordinator()
	private var shelfHeightConstraint: NSLayoutConstraint?
	private var headerLeadingConstraint: NSLayoutConstraint?
	private var headerTrailingConstraint: NSLayoutConstraint?

	private var shelfItems: [ShelfItem] = []
	private var cardWidth: CGFloat = 128
	private var cardHeight: CGFloat = 80
	private var coverPresentation = CoverPresentationStore.shared.presentation
	private var lastShelfRenderKey: ShelfRenderKey?
	private var lastBoundFolderID: Int?
	private var onOpenFolder: (() -> Void)?
	private var onSelectVideo: ((VideoRouteTarget) -> Void)?
	private var onRetryPreview: (() -> Void)?

	private var previewRegistration:
		UICollectionView.CellRegistration<FavoriteShelfPreviewCell, FavoriteContentResult.FavoriteMedia>?
	private var skeletonRegistration:
		UICollectionView.CellRegistration<FavoriteShelfSkeletonCardCell, Int>?
	private var seeMoreRegistration:
		UICollectionView.CellRegistration<FavoriteShelfSeeMoreCell, CGSize>?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		automaticallyUpdatesBackgroundConfiguration = false
		var background = UIBackgroundConfiguration.clear()
		background.backgroundColor = .clear
		backgroundConfiguration = background

		setupHeader()
		divider.backgroundColor = AppDivider.standard.color
		divider.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(divider)
		NSLayoutConstraint.activate([
			divider.leadingAnchor.constraint(equalTo: headerButton.leadingAnchor),
			divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			AppDivider.constraint(for: divider),
		])
		setupShelf()
		registerShelfCells()
		activateConstraints()
	}

	private func setupHeader() {
		headerButton.translatesAutoresizingMaskIntoConstraints = false
		headerButton.addTarget(self, action: #selector(handleHeaderTap), for: .touchUpInside)
		headerButton.addTarget(self, action: #selector(handleHeaderTouchDown), for: [.touchDown, .touchDragEnter])
		headerButton.addTarget(
			self,
			action: #selector(handleHeaderTouchUp),
			for: [.touchDragExit, .touchUpInside, .touchUpOutside, .touchCancel]
		)
		contentView.addSubview(headerButton)

		let row = UIStackView()
		row.translatesAutoresizingMaskIntoConstraints = false
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 12
		row.isUserInteractionEnabled = false
		headerButton.addSubview(row)
		headerButton.accessibilityTraits = [.header, .button]
		headerButton.accessibilityIdentifier = "favoriteFolder.open"
		chevronView.tintColor = .secondaryLabel
		chevronView.contentMode = .scaleAspectFit
		chevronView.setContentHuggingPriority(.required, for: .horizontal)
		chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
		row.addArrangedSubview(folderIcon)
		row.addArrangedSubview(heading)
		row.addArrangedSubview(chevronView)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: headerButton.topAnchor),
			row.leadingAnchor.constraint(equalTo: headerButton.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: headerButton.trailingAnchor),
			row.bottomAnchor.constraint(equalTo: headerButton.bottomAnchor),
		])
	}

	private func setupShelf() {
		shelfCollectionView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(shelfCollectionView)
	}

	private func installStatusIfNeeded() {
		guard statusContainer == nil else { return }
		let statusContainer = UIView()
		self.statusContainer = statusContainer
		statusContainer.translatesAutoresizingMaskIntoConstraints = false
		statusContainer.backgroundColor = .tertiarySystemFill
		statusContainer.layer.cornerRadius = AppRadius.control
		statusContainer.layer.cornerCurve = .continuous
		statusContainer.isHidden = true
		contentView.addSubview(statusContainer)
		let leading = statusContainer.leadingAnchor.constraint(equalTo: headerButton.leadingAnchor)
		let trailing = statusContainer.trailingAnchor.constraint(equalTo: headerButton.trailingAnchor)
		NSLayoutConstraint.activate([
			leading, trailing,
			statusContainer.centerYAnchor.constraint(equalTo: shelfCollectionView.centerYAnchor),
			statusContainer.heightAnchor.constraint(equalToConstant: Self.compactStatusHeight),
		])
		statusStack.translatesAutoresizingMaskIntoConstraints = false
		statusStack.axis = .horizontal
		statusStack.alignment = .center
		statusStack.spacing = 8
		statusContainer.addSubview(statusStack)

		statusIcon.contentMode = .scaleAspectFit
		statusIcon.tintColor = .tertiaryLabel
		statusIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
		statusIcon.setContentHuggingPriority(.required, for: .horizontal)

		statusLabel.textColor = .secondaryLabel
		statusLabel.numberOfLines = 1
		statusLabel.lineBreakMode = .byTruncatingTail
		statusLabel.adjustsFontForContentSizeCategory = true
		statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		let statusSpacer = UIView()
		statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

		var retryConfig = UIButton.Configuration.plain()
		retryConfig.title = String(localized: "Retry")
		retryConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
		retryButton.configuration = retryConfig
		retryButton.addTarget(self, action: #selector(handleRetryTap), for: .touchUpInside)
		retryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
		retryButton.setContentHuggingPriority(.required, for: .horizontal)

		statusStack.addArrangedSubview(statusIcon)
		statusStack.addArrangedSubview(statusLabel)
		statusStack.addArrangedSubview(statusSpacer)
		statusStack.addArrangedSubview(retryButton)

		NSLayoutConstraint.activate([
			statusStack.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 12),
			statusStack.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -8),
			statusStack.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
		])
	}

	private func registerShelfCells() {
		previewRegistration = UICollectionView.CellRegistration<
			FavoriteShelfPreviewCell,
			FavoriteContentResult.FavoriteMedia
		> { [weak self] cell, _, item in
			guard let self else { return }
			cell.configure(
				item: item,
				cardWidth: cardWidth,
				cardHeight: cardHeight,
				coverPresentation: coverPresentation
			)
		}
		skeletonRegistration = UICollectionView.CellRegistration<
			FavoriteShelfSkeletonCardCell,
			Int
		> { [weak self] cell, _, _ in
			guard let self else { return }
			cell.configure(cardWidth: cardWidth, cardHeight: cardHeight)
		}
		seeMoreRegistration = UICollectionView.CellRegistration<
			FavoriteShelfSeeMoreCell,
			CGSize
		> { cell, _, size in
			cell.configure(size: size)
		}
	}

	private func activateConstraints() {
		let shelfHeight = shelfCollectionView.heightAnchor.constraint(equalToConstant: 176)
		shelfHeightConstraint = shelfHeight
		let headerLeading = headerButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
		let headerTrailing = headerButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
		headerLeadingConstraint = headerLeading
		headerTrailingConstraint = headerTrailing

		NSLayoutConstraint.activate([
			headerButton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
			headerLeading,
			headerTrailing,
			headerButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

			shelfCollectionView.topAnchor.constraint(equalTo: headerButton.bottomAnchor, constant: 10),
			shelfCollectionView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			shelfCollectionView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			shelfCollectionView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
			shelfHeight,
		])
	}

	func configure(
		row: FavoriteFolderRowData,
		containerWidth: CGFloat,
		coverPresentation: CoverPresentation,
		showsDivider: Bool = false,
		showsCollectionLabel: Bool = true,
		onOpenFolder: @escaping () -> Void,
		onSelectVideo: @escaping (VideoRouteTarget) -> Void,
		onRetryPreview: (() -> Void)? = nil,
		reservesShelfHeight: Bool = false
	) {
		self.onOpenFolder = onOpenFolder
		self.onSelectVideo = onSelectVideo
		self.onRetryPreview = onRetryPreview
		self.coverPresentation = coverPresentation
		divider.isHidden = !showsDivider
		let folder = row.folder
		let kind = showsCollectionLabel && folder.isCollectedSeason ? String(localized: "Collection") : nil
		heading.configure(title: folder.title, count: folder.mediaCount, isPrivate: folder.isPrivate, kind: kind)
		headerButton.accessibilityLabel = heading.accessibilityLabel
		headerButton.accessibilityHint = String(localized: "See More")

		folderIcon.refreshAccent()
		headerButton.alpha = 1.0

		let traits = traitCollection
		let resolvedWidth = containerWidth > 1 ? containerWidth : FeedWidth.fullContainerSeed
		let margin = FeedColumnPolicy.horizontalMargin(for: resolvedWidth)
		if let current = headerLeadingConstraint?.constant, abs(current - margin) > 0.5 {
			headerLeadingConstraint?.constant = margin
			headerTrailingConstraint?.constant = -margin
			shelfLayout.sectionInset = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
		}

		let availableShelfWidth = max(240, resolvedWidth - margin * 2)
		cardWidth = FeedColumnPolicy.shelfCardWidth(availableWidth: availableShelfWidth)
		cardHeight = coverPresentation.height(forWidth: cardWidth)

		if row.previews.isEmpty && (row.isPreviewFailed || row.isPreviewLoaded || (reservesShelfHeight && folder.mediaCount == 0)) {
			installStatusIfNeeded()
		}
		configureHeaderLabels(traits: traits)
		configureShelfItems(row: row, traits: traits, reservesHeight: reservesShelfHeight)

		let nextRenderKey = ShelfRenderKey(
			itemIDs: shelfItems.map { item in
				switch item {
				case .skeleton(let index):
					return .skeleton(index)
				case .media(let media):
					return .media(FavoritePreviewIdentity(media))
				case .seeMore:
					return .seeMore
				}
			},
			cardWidth: Int((cardWidth * 2).rounded()),
			cardHeight: Int((cardHeight * 2).rounded()),
			shelfHeight: Int(((shelfHeightConstraint?.constant ?? 0) * 2).rounded()),
			margin: Int((margin * 2).rounded()),
			coverPresentation: coverPresentation,
			sizeCategory: traits.preferredContentSizeCategory
		)
		let folderChanged = lastBoundFolderID != row.folder.id
		guard folderChanged || lastShelfRenderKey != nextRenderKey else { return }
		lastBoundFolderID = row.folder.id
		lastShelfRenderKey = nextRenderKey

		prefetchCoordinator.cancelAll()
		if folderChanged {
			shelfCollectionView.setContentOffset(.zero, animated: false)
		}
		shelfLayout.invalidateLayout()
		shelfCollectionView.reloadData()
	}

	private func configureHeaderLabels(traits: UITraitCollection) {
		chevronView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
			font: UIKitFeedFont.systemFont(textStyle: .caption2, weight: .semibold, traitCollection: traits)
		)
		guard statusContainer != nil else { return }
		statusLabel.font = UIKitFeedFont.systemFont(textStyle: .caption, traitCollection: traits)
		statusIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
			font: UIKitFeedFont.systemFont(textStyle: .caption, weight: .medium, traitCollection: traits)
		)
		retryButton.tintColor = UIColor(AccentStore.shared.semanticAccent)
	}

	private func configureShelfItems(row: FavoriteFolderRowData, traits: UITraitCollection, reservesHeight: Bool) {
		let titleFont = UIKitFeedFont.font(for: .shelfCardTitle, weight: .medium, traitCollection: traits)
		let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
		let cardTotalHeight = cardHeight + FavoriteShelfPreviewCell.titleGap
			+ ceil(titleFont.lineHeight * 2) + FavoriteShelfPreviewCell.metaGap + ceil(metaFont.lineHeight) + 2
		// A list that loads previews row by row keeps one height per folder, so a late failure or an
		// empty result cannot move the rows below. A folder known to be empty is compact from the start.
		let knownEmpty = reservesHeight && row.folder.mediaCount == 0
		let statusHeight = reservesHeight && !knownEmpty ? cardTotalHeight : Self.compactStatusHeight

		if row.isPreviewFailed && row.previews.isEmpty {
			statusContainer?.isHidden = false
			statusIcon.image = UIImage(systemName: "exclamationmark.triangle")
			statusIcon.tintColor = .secondaryLabel
			statusLabel.text = String(localized: "Failed to load preview")
			statusLabel.textColor = .secondaryLabel
			retryButton.isHidden = onRetryPreview == nil
			shelfCollectionView.isHidden = true
			updateShelfHeight(statusHeight)
			shelfItems = []
		} else if !row.isPreviewLoaded && !knownEmpty {
			statusContainer?.isHidden = true
			shelfCollectionView.isHidden = false
			shelfCollectionView.isUserInteractionEnabled = false
			updateShelfHeight(cardTotalHeight)
			shelfItems = (0..<3).map { .skeleton($0) }
		} else if row.previews.isEmpty {
			statusContainer?.isHidden = false
			statusIcon.image = UIImage(systemName: "folder")
			statusIcon.tintColor = .tertiaryLabel
			statusLabel.text = String(localized: "Empty Folder")
			statusLabel.textColor = .tertiaryLabel
			retryButton.isHidden = true
			shelfCollectionView.isHidden = true
			updateShelfHeight(statusHeight)
			shelfItems = []
		} else {
			statusContainer?.isHidden = true
			shelfCollectionView.isHidden = false
			shelfCollectionView.isUserInteractionEnabled = true
			updateShelfHeight(cardTotalHeight)
			var next: [ShelfItem] = row.previews.map { .media($0) }
			if let count = row.folder.mediaCount, count > row.previews.count {
				next.append(.seeMore)
			}
			shelfItems = next
		}
	}

	private func updateShelfHeight(_ height: CGFloat) {
		guard let constraint = shelfHeightConstraint, abs(constraint.constant - height) > 0.5 else { return }
		constraint.constant = height
	}

	@objc private func handleHeaderTap() {
		onOpenFolder?()
	}

	@objc private func handleHeaderTouchDown() {
		if UIAccessibility.isReduceMotionEnabled {
			headerButton.alpha = 0.6
		} else {
			UIView.animate(withDuration: 0.1) { self.headerButton.alpha = 0.6 }
		}
	}

	@objc private func handleHeaderTouchUp() {
		if UIAccessibility.isReduceMotionEnabled {
			headerButton.alpha = 1.0
		} else {
			UIView.animate(withDuration: 0.16) { self.headerButton.alpha = 1.0 }
		}
	}

	@objc private func handleRetryTap() {
		onRetryPreview?()
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		prefetchCoordinator.cancelAll()
		onOpenFolder = nil
		onSelectVideo = nil
		onRetryPreview = nil
		headerButton.alpha = 1.0
	}
}

extension FavoriteFolderShelfCell: UICollectionViewDataSource,
	UICollectionViewDelegateFlowLayout,
	UICollectionViewDataSourcePrefetching {
	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		shelfItems.count
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cellForItemAt indexPath: IndexPath
	) -> UICollectionViewCell {
		guard shelfItems.indices.contains(indexPath.item) else {
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		switch shelfItems[indexPath.item] {
		case .skeleton(let index):
			guard let reg = skeletonRegistration else { return collectionView.dequeueUnavailableCell(at: indexPath) }
			return collectionView.dequeueConfiguredReusableCell(using: reg, for: indexPath, item: index)
		case .media(let media):
			guard let reg = previewRegistration else { return collectionView.dequeueUnavailableCell(at: indexPath) }
			return collectionView.dequeueConfiguredReusableCell(using: reg, for: indexPath, item: media)
		case .seeMore:
			guard let reg = seeMoreRegistration else { return collectionView.dequeueUnavailableCell(at: indexPath) }
			let tileWidth = (cardWidth * 2 / 3).rounded()
			return collectionView.dequeueConfiguredReusableCell(
				using: reg,
				for: indexPath,
				item: CGSize(width: tileWidth, height: cardHeight)
			)
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		layout collectionViewLayout: UICollectionViewLayout,
		sizeForItemAt indexPath: IndexPath
	) -> CGSize {
		let totalHeight = shelfHeightConstraint?.constant ?? (cardHeight + 56)
		switch shelfItems[indexPath.item] {
		case .seeMore:
			return CGSize(width: (cardWidth * 2 / 3).rounded(), height: totalHeight)
		case .skeleton, .media:
			return CGSize(width: cardWidth, height: totalHeight)
		}
	}

	func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
		switch shelfItems[indexPath.item] {
		case .skeleton: return false
		case .media(let media): return media.isPlayableVideo
		case .seeMore: return true
		}
	}

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		collectionView.deselectItem(at: indexPath, animated: false)
		switch shelfItems[indexPath.item] {
		case .skeleton:
			break
		case .media(let media):
			if let target = favoriteRouteTarget(media) {
				onSelectVideo?(target)
			}
		case .seeMore:
			onOpenFolder?()
		}
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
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
		if !decelerate { prefetchCoordinator.endScrolling() }
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			guard let self, indexPath.item < shelfItems.count,
				  case .media(let media) = shelfItems[indexPath.item] else { return nil }
			return UIKitCoverPipeline.request(
				sources: VideoCoverSources(widescreen: media.cover ?? ""),
				drawnBox: CGSize(width: cardWidth, height: cardHeight),
				presentation: coverPresentation,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
			)
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cancelPrefetchingForItemsAt indexPaths: [IndexPath]
	) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

import Kingfisher
import UIKit

private func liveAreaFont(
	_ textStyle: UIFont.TextStyle,
	weight: UIFont.Weight,
	traitCollection: UITraitCollection
) -> UIFont {
	let descriptor = UIFontDescriptor.preferredFontDescriptor(
		withTextStyle: textStyle,
		compatibleWith: traitCollection
	).addingAttributes([
		.traits: [UIFontDescriptor.TraitKey.weight: weight],
	])
	return UIFont(descriptor: descriptor, size: 0)
}

// MARK: - Shared Pure UIKit Live Area Icon View

@MainActor
private final class UIKitLiveAreaIconView: UIView {
	private static let boxSize: CGFloat = 44
	private static let inset: CGFloat = 5

	private let imageView = UIImageView()
	private var currentPic: String?
	private var hasFailed = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .quaternarySystemFill
		layer.cornerRadius = AppRadius.control
		layer.cornerCurve = .continuous
		clipsToBounds = true
		isAccessibilityElement = false

		imageView.contentMode = .scaleAspectFit
		imageView.translatesAutoresizingMaskIntoConstraints = false
		addSubview(imageView)

		NSLayoutConstraint.activate([
			widthAnchor.constraint(equalToConstant: Self.boxSize),
			heightAnchor.constraint(equalToConstant: Self.boxSize),
			imageView.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
			imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
			imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
			imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	@discardableResult
	func configure(pic: String?, keepsPlaceholder: Bool = false, onFailure: (() -> Void)? = nil) -> Bool {
		guard let pic, !pic.isEmpty else {
			reset()
			isHidden = true
			return false
		}

		if currentPic == pic {
			if hasFailed {
				isHidden = !keepsPlaceholder
				return keepsPlaceholder
			}
			isHidden = false
			return true
		}

		currentPic = pic
		hasFailed = false
		isHidden = false

		let scale = max(window?.screen.scale ?? traitCollection.displayScale, 2.0)
		let inner = Self.boxSize - Self.inset * 2
		let pixels = inner * scale
		let resized = pic.httpsURL.biliResized(toPixel: CGSize(width: pixels, height: pixels))
		guard let url = URL(string: resized) else {
			showFailure(keepsPlaceholder)
			onFailure?()
			return keepsPlaceholder
		}

		let processor = DownsamplingImageProcessor(size: CGSize(width: inner, height: inner))
		var options: KingfisherOptionsInfo = [
			.processor(processor),
			.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
			.scaleFactor(scale),
			.cacheOriginalImage,
		]
		if !UIAccessibility.isReduceMotionEnabled {
			options.append(.transition(.fade(0.18)))
		}

		imageView.kf.setImage(with: url, options: options) { [weak self] result in
			guard let self, self.currentPic == pic else { return }
			if case .failure(let error) = result, !error.isTaskCancelled {
				self.showFailure(keepsPlaceholder)
				onFailure?()
			}
		}
		return true
	}

	private func showFailure(_ keepsPlaceholder: Bool) {
		hasFailed = true
		isHidden = !keepsPlaceholder
		if keepsPlaceholder {
			imageView.tintColor = .secondaryLabel
			imageView.image = UIImage(systemName: "rectangle.grid.2x2")
		}
	}

	func reset() {
		currentPic = nil
		hasFailed = false
		imageView.kf.cancelDownloadTask()
		imageView.image = nil
	}
}

// MARK: - 1. Pure UIKit Live Area Grid / Accessibility Rows (`UICollectionView`)

struct UIKitLiveAreaGridItem: Equatable {
	let parentID: Int
	let areaID: Int
	let name: String
	let pic: String?
	let isSelected: Bool
}

@MainActor
final class LiveAreaGridViewController: UIViewController,
	UICollectionViewDataSource, UICollectionViewDelegate
{
	private var collectionView: UICollectionView!

	private var parentID: Int = -1
	private var parentName: String = ""
	private var isAllSelected: Bool = false
	private var items: [UIKitLiveAreaGridItem] = []
	private var isRegularWidth: Bool = false
	private var isAccessibilitySize: Bool = false
	private var onSelectAll: (() -> Void)?
	private var onSelectArea: ((UIKitLiveAreaGridItem) -> Void)?
	private var lastLayoutWidth: CGFloat = 0
	private var division: CGRect?
	// Network failures must not change the section geometry.
	private var sectionUsesPillMode: Bool { !items.contains { $0.pic?.isEmpty == false } }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .clear

		collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
		collectionView.backgroundColor = .clear
		collectionView.alwaysBounceVertical = true
		collectionView.keyboardDismissMode = .onDrag
		collectionView.clipsToBounds = true
		collectionView.registerUnavailableCell()
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.translatesAutoresizingMaskIntoConstraints = false

		collectionView.register(
			LiveAreaGridTileCell.self,
			forCellWithReuseIdentifier: LiveAreaGridTileCell.reuseIdentifier
		)
		collectionView.register(
			LiveAreaAccessibilityRowCell.self,
			forCellWithReuseIdentifier: LiveAreaAccessibilityRowCell.reuseIdentifier
		)
		collectionView.register(
			LiveAreaGridSectionHeaderView.self,
			forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
			withReuseIdentifier: LiveAreaGridSectionHeaderView.reuseIdentifier
		)

		view.addSubview(collectionView)
		NSLayoutConstraint.activate([
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.collectionView.collectionViewLayout.invalidateLayout()
			self.collectionView.reloadData()
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width = view.bounds.width
		let next = view.activeVerticalDivision
		if width > 0, abs(width - lastLayoutWidth) > 1 || next != division {
			division = next
			lastLayoutWidth = width
			collectionView.collectionViewLayout.invalidateLayout()
		}
	}

	func update(
		parentID: Int,
		parentName: String,
		isAllSelected: Bool,
		items: [UIKitLiveAreaGridItem],
		isRegularWidth: Bool,
		isAccessibilitySize: Bool,
		onSelectAll: @escaping () -> Void,
		onSelectArea: @escaping (UIKitLiveAreaGridItem) -> Void
	) {
		self.onSelectAll = onSelectAll
		self.onSelectArea = onSelectArea

		let parentChanged = self.parentID != -1 && self.parentID != parentID
		let layoutChanged = self.isRegularWidth != isRegularWidth
			|| self.isAccessibilitySize != isAccessibilitySize
		let dataChanged = self.parentID != parentID
			|| self.parentName != parentName
			|| self.isAllSelected != isAllSelected
			|| self.items != items

		self.parentID = parentID
		self.parentName = parentName
		self.isAllSelected = isAllSelected
		self.items = items
		self.isRegularWidth = isRegularWidth
		self.isAccessibilitySize = isAccessibilitySize

		guard isViewLoaded else { return }

		if layoutChanged {
			collectionView.setCollectionViewLayout(makeLayout(), animated: false)
		}

		if dataChanged || layoutChanged {
			if parentChanged && !UIAccessibility.isReduceMotionEnabled {
				let transition = CATransition()
				transition.type = .fade
				transition.duration = 0.16
				transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
				collectionView.layer.add(transition, forKey: "parentSwitchFade")
			}

			collectionView.reloadData()
			collectionView.collectionViewLayout.invalidateLayout()

			if parentChanged {
				collectionView.layoutIfNeeded()
				let topY = -collectionView.adjustedContentInset.top
				collectionView.setContentOffset(CGPoint(x: 0, y: topY), animated: false)
			}
		}
	}

	private func makeLayout() -> UICollectionViewCompositionalLayout {
		UICollectionViewCompositionalLayout { [weak self] _, environment in
			guard let self else { return nil }
			let horizontalInset: CGFloat = self.isRegularWidth ? AppSpacing.xl : AppSpacing.l
			let verticalInset = UIKitFeedLayoutMetrics.bottomInset
			let spacing: CGFloat = self.isRegularWidth ? AppSpacing.m : 10
			let minimumWidth: CGFloat = self.isRegularWidth ? 148 : 100
			let availableWidth = max(1, environment.container.effectiveContentSize.width - horizontalInset * 2)
			let rtl = environment.traitCollection.layoutDirection == .rightToLeft
			var leadingInset = horizontalInset
			var trailingInset = horizontalInset
			var widths = [availableWidth]
			var gutter: CGFloat = 0
			if let division = self.division {
				let safe = self.view.safeAreaLayoutGuide.layoutFrame
				let left = division.minX - safe.minX - horizontalInset - spacing / 2
				let right = safe.maxX - division.maxX - horizontalInset - spacing / 2
				let first = rtl ? right : left
				let second = rtl ? left : right
				if !self.isAccessibilitySize, min(first, second) >= minimumWidth {
					widths = [first, second]
					gutter = division.width + spacing
				} else if max(first, second) >= minimumWidth {
					// Keep large text and the entire row tap target together on the wider side.
					let usable = max(first, second)
					if first < second { leadingInset += availableWidth - usable }
					else { trailingInset += availableWidth - usable }
					widths = [usable]
				}
			}

			let headerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(self.isRegularWidth ? 68 : 60)
			)
			let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: headerSize,
				elementKind: UICollectionView.elementKindSectionHeader,
				alignment: .top
			)

			if self.isAccessibilitySize {
				let itemSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(64)
				)
				let item = NSCollectionLayoutItem(layoutSize: itemSize)
				let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
				let section = NSCollectionLayoutSection(group: group)
				section.interGroupSpacing = 0
				section.contentInsets = NSDirectionalEdgeInsets(
					top: UIKitFeedLayoutMetrics.subBarTopInset,
					leading: leadingInset,
					bottom: verticalInset,
					trailing: trailingInset
				)
				section.boundarySupplementaryItems = [headerItem]
				return section
			}

			// The parent selector already occupies part of the window. Size each tile
			// from its local pane and keep all items in one group with a shared height.
			var tiles: [(width: CGFloat, gap: CGFloat)] = []
			for (index, width) in widths.enumerated() {
				let columns = max(1, Int(floor((width + spacing) / (minimumWidth + spacing))))
				let tile = FeedColumnPolicy.columnWidth(availableWidth: width, count: columns, spacing: spacing)
				for column in 0..<columns {
					let gap = column + 1 < columns ? spacing : (index == 0 ? gutter : 0)
					tiles.append((tile, gap))
				}
			}

			let rowHeight: CGFloat
			if self.sectionUsesPillMode {
				let pillFont = liveAreaFont(.subheadline, weight: .semibold, traitCollection: environment.traitCollection)
				rowHeight = max(48, ceil(pillFont.lineHeight) + AppSpacing.s * 2)
			} else {
				let titleFont = liveAreaFont(
					self.isRegularWidth ? .subheadline : .footnote,
					weight: .semibold,
					traitCollection: environment.traitCollection
				)
				let tileWidth = tiles.map { $0.width }.min() ?? minimumWidth
				let textWidth = max(1, tileWidth - AppSpacing.m * 2)
				let singleLineHeight = ceil(titleFont.lineHeight)
				let maxTwoLineHeight = ceil(titleFont.lineHeight * 2)
				var maxTitleHeight = singleLineHeight
				for item in self.items {
					guard item.pic?.isEmpty == false else { continue }
					let measured = (item.name as NSString).boundingRect(
						with: CGSize(width: textWidth, height: maxTwoLineHeight),
						options: [.usesLineFragmentOrigin, .usesFontLeading],
						attributes: [.font: titleFont],
						context: nil
					).height
					maxTitleHeight = max(maxTitleHeight, min(maxTwoLineHeight, ceil(measured)))
					if maxTitleHeight >= maxTwoLineHeight { break }
				}
				let minTileHeight: CGFloat = self.isRegularWidth ? 96 : 86
				rowHeight = max(minTileHeight, ceil(44 + AppSpacing.s + maxTitleHeight + AppSpacing.m * 2))
			}

			let items = tiles.map { tile in
				let item = NSCollectionLayoutItem(layoutSize: .init(
					widthDimension: .absolute(tile.width), heightDimension: .fractionalHeight(1)
				))
				item.edgeSpacing = .init(leading: nil, top: nil, trailing: .fixed(tile.gap), bottom: nil)
				return item
			}
			let groupSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .absolute(rowHeight)
			)
			let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: items)

			let section = NSCollectionLayoutSection(group: group)
			section.interGroupSpacing = spacing
			section.contentInsets = NSDirectionalEdgeInsets(
				top: UIKitFeedLayoutMetrics.subBarTopInset,
				leading: leadingInset,
				bottom: verticalInset,
				trailing: trailingInset
			)
			section.boundarySupplementaryItems = [headerItem]
			return section
		}
	}

	// MARK: UICollectionViewDataSource

	func numberOfSections(in collectionView: UICollectionView) -> Int {
		1
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		items.count
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cellForItemAt indexPath: IndexPath
	) -> UICollectionViewCell {
		guard items.indices.contains(indexPath.item) else {
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		let item = items[indexPath.item]

		if isAccessibilitySize {
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: LiveAreaAccessibilityRowCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? LiveAreaAccessibilityRowCell else { return dequeued }
			cell.configure(
				item: item,
				isFirst: indexPath.item == 0,
				isLast: indexPath.item == items.count - 1
			)
			return cell
		}

		let dequeued = collectionView.dequeueReusableCell(
			withReuseIdentifier: LiveAreaGridTileCell.reuseIdentifier,
			for: indexPath
		)
		guard let cell = dequeued as? LiveAreaGridTileCell else { return dequeued }
		cell.configure(item: item, isRegularWidth: isRegularWidth, sectionUsesPillMode: sectionUsesPillMode)
		return cell
	}

	func collectionView(
		_ collectionView: UICollectionView,
		viewForSupplementaryElementOfKind kind: String,
		at indexPath: IndexPath
	) -> UICollectionReusableView {
		let dequeued = collectionView.dequeueReusableSupplementaryView(
			ofKind: kind,
			withReuseIdentifier: LiveAreaGridSectionHeaderView.reuseIdentifier,
			for: indexPath
		)
		guard let header = dequeued as? LiveAreaGridSectionHeaderView else { return dequeued }
		header.configure(
			parentName: parentName,
			isRegularWidth: isRegularWidth,
			allSelected: isAllSelected
		) { [weak self] in
			self?.onSelectAll?()
		}
		return header
	}

	// MARK: UICollectionViewDelegate

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		collectionView.deselectItem(at: indexPath, animated: true)
		guard indexPath.item < items.count else { return }
		onSelectArea?(items[indexPath.item])
	}
}

// MARK: - Grid Section Header ("Parent Name" + "All >")

@MainActor
private final class LiveAreaHeaderCompactButton: UIButton {
	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		let dx = min(0, (bounds.width - 44) * 0.5)
		let dy = min(0, (bounds.height - 44) * 0.5)
		return bounds.insetBy(dx: dx, dy: dy).contains(point)
	}
}

@MainActor
private final class LiveAreaGridSectionHeaderView: UICollectionReusableView {
	static let reuseIdentifier = "LiveAreaGridSectionHeaderView"

	private let contentRow = UIView()
	private let titleLabel = UILabel()
	private let allButtonContainer = UIView()
	private let allButton = LiveAreaHeaderCompactButton(type: .system)
	private var topPaddingConstraint: NSLayoutConstraint!
	private var onTapAll: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		contentRow.backgroundColor = .clear
		contentRow.translatesAutoresizingMaskIntoConstraints = false
		addSubview(contentRow)

		titleLabel.textColor = .label
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
		titleLabel.translatesAutoresizingMaskIntoConstraints = false

		allButtonContainer.backgroundColor = .clear
		allButtonContainer.translatesAutoresizingMaskIntoConstraints = false
		allButtonContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
		allButtonContainer.setContentHuggingPriority(.required, for: .horizontal)

		allButton.translatesAutoresizingMaskIntoConstraints = false
		allButton.addTarget(self, action: #selector(handleAllTap), for: .touchUpInside)
		allButton.addAction(UIAction { [weak allButton] _ in
			guard let allButton, !UIAccessibility.isReduceMotionEnabled else { return }
			UIView.animate(withDuration: 0.08, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				allButton.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
			}
		}, for: [.touchDown, .touchDragEnter])
		allButton.addAction(UIAction { [weak allButton] _ in
			guard let allButton, !UIAccessibility.isReduceMotionEnabled else { return }
			UIView.animate(
				withDuration: 0.2,
				delay: 0,
				usingSpringWithDamping: 0.8,
				initialSpringVelocity: 0.3,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				allButton.transform = .identity
			}
		}, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
		allButton.setContentCompressionResistancePriority(.required, for: .horizontal)
		allButton.setContentHuggingPriority(.required, for: .horizontal)
		allButtonContainer.addSubview(allButton)

		contentRow.addSubview(titleLabel)
		contentRow.addSubview(allButtonContainer)

		topPaddingConstraint = contentRow.topAnchor.constraint(equalTo: topAnchor, constant: AppSpacing.l)

		NSLayoutConstraint.activate([
			topPaddingConstraint,
			contentRow.leadingAnchor.constraint(equalTo: leadingAnchor),
			contentRow.trailingAnchor.constraint(equalTo: trailingAnchor),
			contentRow.bottomAnchor.constraint(equalTo: bottomAnchor),

			titleLabel.leadingAnchor.constraint(equalTo: contentRow.leadingAnchor),
			titleLabel.topAnchor.constraint(greaterThanOrEqualTo: contentRow.topAnchor),
			titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentRow.bottomAnchor),
			titleLabel.centerYAnchor.constraint(equalTo: contentRow.centerYAnchor),
			titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: allButtonContainer.leadingAnchor, constant: -AppSpacing.s),

			allButtonContainer.trailingAnchor.constraint(equalTo: contentRow.trailingAnchor),
			allButtonContainer.topAnchor.constraint(greaterThanOrEqualTo: contentRow.topAnchor),
			allButtonContainer.bottomAnchor.constraint(lessThanOrEqualTo: contentRow.bottomAnchor),
			allButtonContainer.centerYAnchor.constraint(equalTo: contentRow.centerYAnchor),
			allButtonContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

			allButton.leadingAnchor.constraint(equalTo: allButtonContainer.leadingAnchor),
			allButton.trailingAnchor.constraint(equalTo: allButtonContainer.trailingAnchor),
			allButton.topAnchor.constraint(greaterThanOrEqualTo: allButtonContainer.topAnchor),
			allButton.bottomAnchor.constraint(lessThanOrEqualTo: allButtonContainer.bottomAnchor),
			allButton.centerYAnchor.constraint(equalTo: allButtonContainer.centerYAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onTapAll = nil
		allButton.transform = .identity
	}

	func configure(
		parentName: String,
		isRegularWidth: Bool,
		allSelected: Bool,
		onTapAll: @escaping () -> Void
	) {
		self.onTapAll = onTapAll
		topPaddingConstraint.constant = isRegularWidth ? AppSpacing.xl : AppSpacing.l
		titleLabel.text = parentName
		titleLabel.font = liveAreaFont(
			isRegularWidth ? .title2 : .title3,
			weight: .bold,
			traitCollection: traitCollection
		)

		var config = UIButton.Configuration.filled()
		config.cornerStyle = .capsule
		config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 13, bottom: 6, trailing: 13)
		config.imagePlacement = .trailing
		config.imagePadding = AppSpacing.xs
		let accent = UIColor.biliAccent
		config.baseBackgroundColor = allSelected
			? accent.withAlphaComponent(0.14)
			: .secondarySystemBackground
		config.baseForegroundColor = allSelected ? accent : .label

		let chevronConfig = UIImage.SymbolConfiguration(
			font: liveAreaFont(.caption2, weight: .bold, traitCollection: traitCollection)
		)
		config.image = UIImage(systemName: "chevron.right", withConfiguration: chevronConfig)

		var titleAttr = AttributedString(String(localized: "All"))
		titleAttr.font = liveAreaFont(.subheadline, weight: .semibold, traitCollection: traitCollection)
		config.attributedTitle = titleAttr

		allButton.configuration = config
		allButton.accessibilityLabel = String(localized: "All of \(parentName)")
		allButton.accessibilityTraits = allSelected ? [.button, .selected] : [.button]
	}

	@objc private func handleAllTap() {
		onTapAll?()
	}
}

// MARK: - Grid Tile Cell (Card with Icon OR Capsule Pill)

@MainActor
private final class LiveAreaGridTileCell: UICollectionViewCell {
	static let reuseIdentifier = "LiveAreaGridTileCell"

	private let cardBackground = UIView()
	private let iconModeStack = UIStackView()
	private let iconView = UIKitLiveAreaIconView()
	private let iconModeTitleLabel = UILabel()
	private let topRightCheckmark = UIImageView()

	private let pillModeStack = UIStackView()
	private let pillModeTitleLabel = UILabel()
	private let pillModeCheckmark = UIImageView()

	private var iconModeMinHeightConstraint: NSLayoutConstraint!
	private var pillModeMinHeightConstraint: NSLayoutConstraint!
	private var iconModeConstraints: [NSLayoutConstraint] = []
	private var pillModeConstraints: [NSLayoutConstraint] = []
	private var usesCapsuleRadius = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		clipsToBounds = true
		contentView.clipsToBounds = true

		cardBackground.translatesAutoresizingMaskIntoConstraints = false
		cardBackground.layer.cornerCurve = .continuous
		cardBackground.clipsToBounds = true
		contentView.addSubview(cardBackground)

		iconModeStack.axis = .vertical
		iconModeStack.alignment = .center
		iconModeStack.spacing = AppSpacing.s
		iconModeStack.translatesAutoresizingMaskIntoConstraints = false
		cardBackground.addSubview(iconModeStack)

		iconModeTitleLabel.textAlignment = .center
		iconModeTitleLabel.numberOfLines = 2
		iconModeTitleLabel.adjustsFontForContentSizeCategory = true
		iconModeTitleLabel.lineBreakMode = .byTruncatingTail

		iconModeStack.addArrangedSubview(iconView)
		iconModeStack.addArrangedSubview(iconModeTitleLabel)

		let checkSymbol = UIImage(
			systemName: "checkmark.circle.fill",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)
		)
		topRightCheckmark.image = checkSymbol
		topRightCheckmark.contentMode = .scaleAspectFit
		topRightCheckmark.isAccessibilityElement = false
		topRightCheckmark.translatesAutoresizingMaskIntoConstraints = false
		cardBackground.addSubview(topRightCheckmark)

		pillModeStack.axis = .horizontal
		pillModeStack.alignment = .center
		pillModeStack.spacing = AppSpacing.xs
		pillModeStack.translatesAutoresizingMaskIntoConstraints = false
		cardBackground.addSubview(pillModeStack)

		pillModeTitleLabel.textAlignment = .center
		pillModeTitleLabel.numberOfLines = 1
		pillModeTitleLabel.adjustsFontForContentSizeCategory = true
		pillModeTitleLabel.lineBreakMode = .byTruncatingTail

		pillModeCheckmark.image = checkSymbol
		pillModeCheckmark.contentMode = .scaleAspectFit
		pillModeCheckmark.isAccessibilityElement = false
		pillModeCheckmark.setContentHuggingPriority(.required, for: .horizontal)
		pillModeCheckmark.setContentCompressionResistancePriority(.required, for: .horizontal)

		pillModeStack.addArrangedSubview(pillModeTitleLabel)
		pillModeStack.addArrangedSubview(pillModeCheckmark)

		iconModeMinHeightConstraint = cardBackground.heightAnchor.constraint(greaterThanOrEqualToConstant: 86)
		pillModeMinHeightConstraint = cardBackground.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)

		iconModeConstraints = [
			iconModeMinHeightConstraint,
			iconModeStack.topAnchor.constraint(greaterThanOrEqualTo: cardBackground.topAnchor, constant: AppSpacing.m),
			iconModeStack.bottomAnchor.constraint(lessThanOrEqualTo: cardBackground.bottomAnchor, constant: -AppSpacing.m),
			iconModeStack.centerYAnchor.constraint(equalTo: cardBackground.centerYAnchor),
			iconModeStack.leadingAnchor.constraint(equalTo: cardBackground.leadingAnchor, constant: AppSpacing.m),
			iconModeStack.trailingAnchor.constraint(equalTo: cardBackground.trailingAnchor, constant: -AppSpacing.m),
			topRightCheckmark.topAnchor.constraint(equalTo: cardBackground.topAnchor, constant: 8),
			topRightCheckmark.trailingAnchor.constraint(equalTo: cardBackground.trailingAnchor, constant: -8),
		]

		pillModeConstraints = [
			pillModeMinHeightConstraint,
			pillModeStack.centerXAnchor.constraint(equalTo: cardBackground.centerXAnchor),
			pillModeStack.centerYAnchor.constraint(equalTo: cardBackground.centerYAnchor),
			pillModeStack.leadingAnchor.constraint(greaterThanOrEqualTo: cardBackground.leadingAnchor, constant: AppSpacing.m),
			pillModeStack.trailingAnchor.constraint(lessThanOrEqualTo: cardBackground.trailingAnchor, constant: -AppSpacing.m),
			pillModeStack.topAnchor.constraint(greaterThanOrEqualTo: cardBackground.topAnchor, constant: AppSpacing.s),
			pillModeStack.bottomAnchor.constraint(lessThanOrEqualTo: cardBackground.bottomAnchor, constant: -AppSpacing.s),
		]

		NSLayoutConstraint.activate([
			cardBackground.topAnchor.constraint(equalTo: contentView.topAnchor),
			cardBackground.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			cardBackground.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			cardBackground.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
		NSLayoutConstraint.activate(iconModeConstraints)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		usesCapsuleRadius = false
		iconView.reset()
		cardBackground.transform = .identity
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let shouldUseCapsule = usesCapsuleRadius && cardBackground.bounds.height <= 64
		cardBackground.layer.cornerRadius = shouldUseCapsule ? cardBackground.bounds.height / 2 : AppRadius.card
	}

	override var isHighlighted: Bool {
		didSet {
			guard !UIAccessibility.isReduceMotionEnabled else { return }
			let scale: CGFloat = isHighlighted ? 0.96 : 1.0
			UIView.animate(
				withDuration: 0.16,
				delay: 0,
				usingSpringWithDamping: 0.82,
				initialSpringVelocity: 0.4,
				options: [.allowUserInteraction, .beginFromCurrentState]
			) {
				self.cardBackground.transform = CGAffineTransform(scaleX: scale, y: scale)
			}
		}
	}

	private var activeIconMode: Bool?

	func configure(
		item: UIKitLiveAreaGridItem,
		isRegularWidth: Bool,
		sectionUsesPillMode: Bool
	) {
		let accent = UIColor.biliAccent
		let hasIcon = item.pic?.isEmpty == false
		usesCapsuleRadius = !hasIcon && sectionUsesPillMode

		cardBackground.backgroundColor = item.isSelected
			? accent.withAlphaComponent(0.14)
			: .secondarySystemBackground
		let textColor: UIColor = item.isSelected ? accent : .label

		iconModeStack.isHidden = !hasIcon
		topRightCheckmark.isHidden = !(hasIcon && item.isSelected)
		pillModeStack.isHidden = hasIcon
		pillModeCheckmark.isHidden = !item.isSelected

		if activeIconMode != hasIcon {
			activeIconMode = hasIcon
			if hasIcon {
				NSLayoutConstraint.deactivate(pillModeConstraints)
				NSLayoutConstraint.activate(iconModeConstraints)
			} else {
				NSLayoutConstraint.deactivate(iconModeConstraints)
				NSLayoutConstraint.activate(pillModeConstraints)
			}
		}
		if hasIcon {
			let targetMinHeight: CGFloat = isRegularWidth ? 96 : 86
			if iconModeMinHeightConstraint.constant != targetMinHeight {
				iconModeMinHeightConstraint.constant = targetMinHeight
			}
		}

		if hasIcon {
			iconView.configure(pic: item.pic, keepsPlaceholder: true)
			iconModeTitleLabel.text = item.name
			iconModeTitleLabel.textColor = textColor
			iconModeTitleLabel.font = liveAreaFont(
				isRegularWidth ? .subheadline : .footnote,
				weight: item.isSelected ? .semibold : .medium,
				traitCollection: traitCollection
			)
			topRightCheckmark.tintColor = accent
			cardBackground.layer.cornerRadius = AppRadius.card
		} else {
			iconView.reset()
			pillModeTitleLabel.text = item.name
			pillModeTitleLabel.textColor = textColor
			pillModeTitleLabel.font = liveAreaFont(
				.subheadline,
				weight: item.isSelected ? .semibold : .medium,
				traitCollection: traitCollection
			)
			pillModeCheckmark.tintColor = accent
			if !usesCapsuleRadius {
				cardBackground.layer.cornerRadius = AppRadius.card
			}
			setNeedsLayout()
		}

		isAccessibilityElement = true
		accessibilityLabel = item.name
		accessibilityTraits = item.isSelected ? [.button, .selected] : [.button]
	}
}

// MARK: - Accessibility Full-Width Grouped Row Cell

@MainActor
private final class LiveAreaAccessibilityRowCell: UICollectionViewCell {
	static let reuseIdentifier = "LiveAreaAccessibilityRowCell"

	private let rowContainer = UIView()
	private let rowStack = UIStackView()
	private let iconView = UIKitLiveAreaIconView()
	private let titleLabel = UILabel()
	private let checkmarkView = UIImageView()
	private let separator = UIView()
	private var separatorLeadingConstraint: NSLayoutConstraint!

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		clipsToBounds = true
		contentView.clipsToBounds = true

		rowContainer.translatesAutoresizingMaskIntoConstraints = false
		rowContainer.layer.cornerCurve = .continuous
		rowContainer.clipsToBounds = true
		contentView.addSubview(rowContainer)

		rowStack.axis = .horizontal
		rowStack.alignment = .center
		rowStack.spacing = AppSpacing.m
		rowStack.translatesAutoresizingMaskIntoConstraints = false
		rowContainer.addSubview(rowStack)

		titleLabel.numberOfLines = 0
		titleLabel.adjustsFontForContentSizeCategory = true

		checkmarkView.image = UIImage(
			systemName: "checkmark",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline).applying(
				UIImage.SymbolConfiguration(weight: .bold)
			)
		)
		checkmarkView.contentMode = .scaleAspectFit
		checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
		checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)

		rowStack.addArrangedSubview(iconView)
		rowStack.addArrangedSubview(titleLabel)
		rowStack.addArrangedSubview(checkmarkView)

		separator.backgroundColor = .separator
		separator.translatesAutoresizingMaskIntoConstraints = false
		rowContainer.addSubview(separator)

		separatorLeadingConstraint = separator.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor, constant: 60)

		NSLayoutConstraint.activate([
			rowContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			rowContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			rowContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			rowContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

			rowStack.topAnchor.constraint(equalTo: rowContainer.topAnchor, constant: AppSpacing.xs),
			rowStack.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor, constant: -AppSpacing.xs),
			rowStack.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor, constant: AppSpacing.m),
			rowStack.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor, constant: -AppSpacing.m),
			rowStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

			separatorLeadingConstraint,
			separator.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor),
			separator.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor),
			separator.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		iconView.reset()
		rowContainer.alpha = 1.0
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.68 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				rowContainer.alpha = targetAlpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.rowContainer.alpha = targetAlpha
				}
			}
		}
	}

	func configure(item: UIKitLiveAreaGridItem, isFirst: Bool, isLast: Bool) {
		let accent = UIColor.biliAccent
		rowContainer.backgroundColor = item.isSelected
			? accent.withAlphaComponent(0.12)
			: .secondarySystemBackground

		var corners: CACornerMask = []
		if isFirst { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
		if isLast { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
		rowContainer.layer.maskedCorners = corners
		rowContainer.layer.cornerRadius = corners.isEmpty ? 0 : AppRadius.card

		let hasIcon = iconView.configure(pic: item.pic) { [weak self] in
			self?.separatorLeadingConstraint.constant = AppSpacing.m
		}
		separatorLeadingConstraint.constant = hasIcon ? 60 : AppSpacing.m
		titleLabel.text = item.name
		titleLabel.textColor = item.isSelected ? accent : .label
		titleLabel.font = liveAreaFont(
			.body,
			weight: item.isSelected ? .semibold : .regular,
			traitCollection: traitCollection
		)
		checkmarkView.tintColor = accent
		checkmarkView.isHidden = !item.isSelected
		separator.isHidden = isLast

		isAccessibilityElement = true
		accessibilityLabel = item.name
		accessibilityTraits = item.isSelected ? [.button, .selected] : [.button]
	}
}

// MARK: - 2. Pure UIKit Split Sidebar (`UITableView`)

struct UIKitLiveAreaParentEntry: Equatable {
	let id: Int
	let name: String
}

@MainActor
final class LiveAreaSidebarViewController: UIViewController,
	UITableViewDataSource, UITableViewDelegate
{
	private let tableView = UITableView(frame: .zero, style: .plain)
	private var parents: [UIKitLiveAreaParentEntry] = []
	private var activeParentID: Int?
	private var onSelectParent: ((Int) -> Void)?
	private var hasPerformedInitialScroll = false
	private var pendingScrollToActive = false

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.showsVerticalScrollIndicator = false
		tableView.scrollsToTop = false
		tableView.contentInset = UIEdgeInsets(top: AppSpacing.l, left: 0, bottom: AppSpacing.l, right: 0)
		tableView.estimatedRowHeight = 50
		tableView.rowHeight = UITableView.automaticDimension
		tableView.dataSource = self
		tableView.delegate = self
		tableView.translatesAutoresizingMaskIntoConstraints = false
		tableView.register(LiveAreaSidebarCell.self, forCellReuseIdentifier: LiveAreaSidebarCell.reuseIdentifier)

		view.addSubview(tableView)
		NSLayoutConstraint.activate([
			tableView.topAnchor.constraint(equalTo: view.topAnchor),
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.tableView.reloadData()
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if pendingScrollToActive, tableView.bounds.height > 0 {
			let animated = hasPerformedInitialScroll && !UIAccessibility.isReduceMotionEnabled
			hasPerformedInitialScroll = true
			pendingScrollToActive = false
			scrollToActiveParentIfNeeded(animated: animated)
		}
	}

	private func scrollToActiveParentIfNeeded(animated: Bool) {
		guard let activeParentID,
			  let row = parents.firstIndex(where: { $0.id == activeParentID }),
			  row < tableView.numberOfRows(inSection: 0)
		else { return }
		let indexPath = IndexPath(row: row, section: 0)
		if tableView.indexPathsForVisibleRows?.contains(indexPath) != true {
			tableView.scrollToRow(at: indexPath, at: .middle, animated: animated)
		}
	}

	func update(
		parents: [UIKitLiveAreaParentEntry],
		activeParentID: Int?,
		onSelectParent: @escaping (Int) -> Void
	) {
		self.onSelectParent = onSelectParent
		let changed = self.parents != parents || self.activeParentID != activeParentID
		let selectionChanged = self.activeParentID != activeParentID
		self.parents = parents
		self.activeParentID = activeParentID

		if selectionChanged || (!hasPerformedInitialScroll && activeParentID != nil) {
			pendingScrollToActive = true
		}

		guard isViewLoaded, changed else { return }
		tableView.reloadData()

		if pendingScrollToActive, tableView.bounds.height > 0 {
			let animated = hasPerformedInitialScroll && !UIAccessibility.isReduceMotionEnabled
			hasPerformedInitialScroll = true
			pendingScrollToActive = false
			scrollToActiveParentIfNeeded(animated: animated)
		}
	}

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		parents.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let dequeued = tableView.dequeueReusableCell(
			withIdentifier: LiveAreaSidebarCell.reuseIdentifier,
			for: indexPath
		)
		guard let cell = dequeued as? LiveAreaSidebarCell,
			  parents.indices.contains(indexPath.row) else { return dequeued }
		let parent = parents[indexPath.row]
		cell.configure(name: parent.name, isActive: parent.id == activeParentID)
		return cell
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: false)
		guard indexPath.row < parents.count else { return }
		onSelectParent?(parents[indexPath.row].id)
	}
}

@MainActor
private final class LiveAreaSidebarCell: UITableViewCell {
	static let reuseIdentifier = "LiveAreaSidebarCell"

	private let pillView = UIView()
	private let titleLabel = UILabel()

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		pillView.translatesAutoresizingMaskIntoConstraints = false
		pillView.layer.cornerCurve = .continuous
		contentView.addSubview(pillView)

		titleLabel.numberOfLines = 2
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.translatesAutoresizingMaskIntoConstraints = false
		pillView.addSubview(titleLabel)

		NSLayoutConstraint.activate([
			pillView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
			pillView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3),
			pillView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: AppSpacing.m),
			pillView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -AppSpacing.m),
			pillView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

			titleLabel.topAnchor.constraint(greaterThanOrEqualTo: pillView.topAnchor, constant: 8),
			titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: pillView.bottomAnchor, constant: -8),
			titleLabel.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),
			titleLabel.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 14),
			titleLabel.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -14),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		pillView.layer.cornerRadius = min(pillView.bounds.height / 2, 22)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		pillView.transform = .identity
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		guard !UIAccessibility.isReduceMotionEnabled else { return }
		let scale: CGFloat = highlighted ? 0.97 : 1.0
		UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
			self.pillView.transform = CGAffineTransform(scaleX: scale, y: scale)
		}
	}

	func configure(name: String, isActive: Bool) {
		let accent = UIColor.biliAccent
		pillView.backgroundColor = isActive ? accent.withAlphaComponent(0.14) : .clear
		titleLabel.text = name
		titleLabel.textColor = isActive ? accent : .label
		titleLabel.font = liveAreaFont(
			.subheadline,
			weight: isActive ? .semibold : .medium,
			traitCollection: traitCollection
		)
		isAccessibilityElement = true
		accessibilityLabel = name
		accessibilityTraits = isActive ? [.button, .selected] : [.button]
	}
}

// MARK: - 3. Pure UIKit Live Area Search Results (`UITableView`)

struct UIKitLiveAreaSearchMatch: Equatable {
	let parentID: Int
	let parentName: String
	let areaID: Int
	let areaName: String
	let pic: String?
	let isSelected: Bool
}

@MainActor
final class LiveAreaSearchTableViewController: UIViewController,
	UITableViewDataSource, UITableViewDelegate
{
	private let tableView = UITableView(frame: .zero, style: .plain)
	private var matches: [UIKitLiveAreaSearchMatch] = []
	private var isAccessibilitySize = false
	private var onSelect: ((UIKitLiveAreaSearchMatch) -> Void)?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		tableView.backgroundColor = .clear
		tableView.keyboardDismissMode = .onDrag
		tableView.estimatedRowHeight = 60
		tableView.rowHeight = UITableView.automaticDimension
		tableView.dataSource = self
		tableView.delegate = self
		tableView.translatesAutoresizingMaskIntoConstraints = false
		tableView.register(
			LiveAreaSearchRowCell.self,
			forCellReuseIdentifier: LiveAreaSearchRowCell.reuseIdentifier
		)

		view.addSubview(tableView)
		NSLayoutConstraint.activate([
			tableView.topAnchor.constraint(equalTo: view.topAnchor),
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.tableView.reloadData()
		}
	}

	func update(
		matches: [UIKitLiveAreaSearchMatch],
		isAccessibilitySize: Bool,
		onSelect: @escaping (UIKitLiveAreaSearchMatch) -> Void
	) {
		self.onSelect = onSelect
		let changed = self.matches != matches || self.isAccessibilitySize != isAccessibilitySize
		self.matches = matches
		self.isAccessibilitySize = isAccessibilitySize

		guard isViewLoaded, changed else { return }
		tableView.reloadData()
	}

	func numberOfSections(in tableView: UITableView) -> Int {
		matches.isEmpty ? 0 : 1
	}

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		matches.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let dequeued = tableView.dequeueReusableCell(
			withIdentifier: LiveAreaSearchRowCell.reuseIdentifier,
			for: indexPath
		)
		guard let cell = dequeued as? LiveAreaSearchRowCell,
			  matches.indices.contains(indexPath.row) else { return dequeued }
		cell.configure(match: matches[indexPath.row], isAccessibilitySize: isAccessibilitySize)
		return cell
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard indexPath.row < matches.count else { return }
		onSelect?(matches[indexPath.row])
	}
}

@MainActor
private final class LiveAreaSearchRowCell: UITableViewCell {
	static let reuseIdentifier = "LiveAreaSearchRowCell"

	private let rowStack = UIStackView()
	private let iconView = UIKitLiveAreaIconView()
	private let textStack = UIStackView()
	private let titleLabel = UILabel()
	private let subtitleLabel = UILabel()
	private let checkmarkView = UIImageView()

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		selectionStyle = .none

		rowStack.axis = .horizontal
		rowStack.alignment = .center
		rowStack.spacing = AppSpacing.m
		rowStack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(rowStack)

		textStack.axis = .vertical
		textStack.alignment = .leading
		textStack.spacing = 2

		titleLabel.adjustsFontForContentSizeCategory = true
		subtitleLabel.adjustsFontForContentSizeCategory = true
		subtitleLabel.textColor = .secondaryLabel
		subtitleLabel.numberOfLines = 1

		textStack.addArrangedSubview(titleLabel)
		textStack.addArrangedSubview(subtitleLabel)

		checkmarkView.image = UIImage(
			systemName: "checkmark",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline).applying(
				UIImage.SymbolConfiguration(weight: .bold)
			)
		)
		checkmarkView.contentMode = .scaleAspectFit
		checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
		checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)

		rowStack.addArrangedSubview(iconView)
		rowStack.addArrangedSubview(textStack)
		rowStack.addArrangedSubview(checkmarkView)

		NSLayoutConstraint.activate([
			rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: AppSpacing.s),
			rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.s),
			rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: AppSpacing.l),
			rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -AppSpacing.l),
			rowStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		iconView.reset()
		contentView.alpha = 1.0
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		let targetAlpha: CGFloat = highlighted ? 0.68 : 1.0
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.contentView.alpha = targetAlpha
			}
		} else {
			contentView.alpha = targetAlpha
		}
	}

	func configure(match: UIKitLiveAreaSearchMatch, isAccessibilitySize: Bool) {
		let accent = UIColor.biliAccent
		let bgColor: UIColor = match.isSelected
			? accent.withAlphaComponent(0.12)
			: .clear
		backgroundColor = bgColor
		contentView.backgroundColor = .clear

		iconView.configure(pic: match.pic)

		titleLabel.text = match.areaName
		titleLabel.textColor = match.isSelected ? accent : .label
		titleLabel.numberOfLines = isAccessibilitySize ? 0 : 2
		titleLabel.font = liveAreaFont(
			.body,
			weight: match.isSelected ? .semibold : .regular,
			traitCollection: traitCollection
		)

		subtitleLabel.text = match.parentName
		subtitleLabel.font = liveAreaFont(.caption1, weight: .regular, traitCollection: traitCollection)

		checkmarkView.tintColor = accent
		checkmarkView.isHidden = !match.isSelected

		isAccessibilityElement = true
		accessibilityLabel = "\(match.areaName), \(match.parentName)"
		accessibilityTraits = match.isSelected ? [.button, .selected] : [.button]
	}
}

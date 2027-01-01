import UIKit

@MainActor
final class UIKitFeedSectionHeaderView: UICollectionReusableView {
	private let divider = UIView()
	private let label = UILabel()
	private var dividerTopConstraint: NSLayoutConstraint?
	private var labelTopToDivider: NSLayoutConstraint?
	private var labelTopToSuperview: NSLayoutConstraint?
	private var labelBottomConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		backgroundColor = .clear

		divider.translatesAutoresizingMaskIntoConstraints = false
		divider.backgroundColor = AppDivider.standard.color
		addSubview(divider)

		label.translatesAutoresizingMaskIntoConstraints = false
		label.numberOfLines = 1
		label.adjustsFontForContentSizeCategory = true
		addSubview(label)

		let divTop = divider.topAnchor.constraint(equalTo: topAnchor, constant: 8)
		let topToDivider = label.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 10)
		let topToSuperview = label.topAnchor.constraint(equalTo: topAnchor, constant: 8)
		let bottom = label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
		dividerTopConstraint = divTop
		labelTopToDivider = topToDivider
		labelTopToSuperview = topToSuperview
		labelBottomConstraint = bottom

		NSLayoutConstraint.activate([
			divTop,
			divider.leadingAnchor.constraint(equalTo: leadingAnchor),
			divider.trailingAnchor.constraint(equalTo: trailingAnchor),
			AppDivider.constraint(for: divider),
			topToDivider,
			label.leadingAnchor.constraint(equalTo: leadingAnchor),
			label.trailingAnchor.constraint(equalTo: trailingAnchor),
			bottom,
		])
	}

	func configure(
		title: String,
		showsDivider: Bool = true,
		textStyle: AppTextStyle = .footnote,
		weight: UIFont.Weight? = nil,
		color: UIColor = .secondaryLabel,
		topPadding: CGFloat = 8,
		bottomPadding: CGFloat = 8
	) {
		divider.isHidden = !showsDivider
		dividerTopConstraint?.constant = topPadding
		labelTopToDivider?.constant = showsDivider ? 14 : 8
		labelTopToSuperview?.constant = topPadding
		labelBottomConstraint?.constant = -bottomPadding
		labelTopToDivider?.isActive = showsDivider
		labelTopToSuperview?.isActive = !showsDivider
		label.text = title
		label.textColor = color
		label.font = UIKitFeedFont.systemFont(
			textStyle: textStyle,
			weight: weight,
			traitCollection: traitCollection
		)
	}
}

@MainActor
final class UIKitHeroSkeletonCell: UICollectionViewCell {
	private let box = UIView()
	private var heightConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		isUserInteractionEnabled = false
		isAccessibilityElement = false

		box.translatesAutoresizingMaskIntoConstraints = false
		box.backgroundColor = .secondarySystemFill
		box.layer.cornerRadius = AppRadius.panel
		box.layer.cornerCurve = .continuous
		contentView.addSubview(box)

		let height = box.heightAnchor.constraint(equalToConstant: 180)
		heightConstraint = height

		NSLayoutConstraint.activate([
			box.topAnchor.constraint(equalTo: contentView.topAnchor),
			box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			box.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			height,
		])
	}

	func configure(containerWidth: CGFloat, wideCoverFraction: CGFloat = 0.62, isWide: Bool) {
		let width = isWide
			? max(1, (containerWidth * wideCoverFraction).rounded(.down))
			: max(1, containerWidth.rounded())
		let height = max(1, (width * 9 / 16).rounded())
		heightConstraint?.constant = height
	}
}

@MainActor
final class UIKitGridSkeletonCell: UICollectionViewCell {
	private let coverShape = UIView()
	private let titleShape = UIView()
	private let metaShape = UIView()
	private var coverHeightConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		isUserInteractionEnabled = false

		coverShape.translatesAutoresizingMaskIntoConstraints = false
		coverShape.backgroundColor = .secondarySystemFill
		coverShape.layer.cornerRadius = VideoCardMetrics.cornerRadius
		coverShape.layer.cornerCurve = .continuous
		contentView.addSubview(coverShape)

		titleShape.translatesAutoresizingMaskIntoConstraints = false
		titleShape.backgroundColor = .secondarySystemFill
		titleShape.layer.cornerRadius = AppRadius.badge
		titleShape.layer.cornerCurve = .continuous
		contentView.addSubview(titleShape)

		metaShape.translatesAutoresizingMaskIntoConstraints = false
		metaShape.backgroundColor = .secondarySystemFill
		metaShape.alpha = 0.65
		metaShape.layer.cornerRadius = AppRadius.badge
		metaShape.layer.cornerCurve = .continuous
		contentView.addSubview(metaShape)

		let coverHeight = coverShape.heightAnchor.constraint(equalToConstant: 112)
		coverHeightConstraint = coverHeight

		NSLayoutConstraint.activate([
			coverShape.topAnchor.constraint(equalTo: contentView.topAnchor),
			coverShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			coverShape.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			coverHeight,
			titleShape.topAnchor.constraint(equalTo: coverShape.bottomAnchor, constant: 8),
			titleShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			titleShape.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			titleShape.heightAnchor.constraint(equalToConstant: 14),
			metaShape.topAnchor.constraint(equalTo: titleShape.bottomAnchor, constant: 8),
			metaShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			metaShape.widthAnchor.constraint(equalToConstant: 96),
			metaShape.heightAnchor.constraint(equalToConstant: 12),
			metaShape.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
		])
	}

	func configure(
		columnWidth: CGFloat,
		coverPresentation: CoverPresentation,
		cornerRadius: CGFloat = VideoCardMetrics.cornerRadius,
		accessibilityLabel: String?
	) {
		let size = coverPresentation.size(width: max(1, columnWidth))
		coverShape.layer.cornerRadius = cornerRadius
		coverHeightConstraint?.constant = max(1, size.height)
		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}

	func configurePoster(
		columnWidth: CGFloat,
		accessibilityLabel: String?
	) {
		let width = max(1, columnWidth)
		let height = max(1, (width * 4 / 3).rounded())
		coverShape.layer.cornerRadius = VideoCardMetrics.posterRadius
		coverHeightConstraint?.constant = height
		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}
}

@MainActor
final class UIKitRowSkeletonCell: UICollectionViewCell {
	private let coverShape = UIView()
	private let titleShapeOne = UIView()
	private let titleShapeTwo = UIView()
	private let metaShape = UIView()
	private var coverSize = CGSize.zero

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		isUserInteractionEnabled = false

		coverShape.backgroundColor = .secondarySystemFill
		coverShape.layer.cornerRadius = VideoCardMetrics.cornerRadius
		coverShape.layer.cornerCurve = .continuous
		contentView.addSubview(coverShape)

		for shape in [titleShapeOne, titleShapeTwo, metaShape] {
			shape.backgroundColor = .secondarySystemFill
			shape.layer.cornerRadius = AppRadius.badge
			shape.layer.cornerCurve = .continuous
			contentView.addSubview(shape)
		}
		metaShape.alpha = 0.65
	}

	override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
		let result = attributes.copy() as! UICollectionViewLayoutAttributes
		result.size.height = coverSize.height
		return result
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let width = contentView.bounds.width
		let leading = coverSize.width + RowGeometry.coverToTextSpacing
		func text(_ w: CGFloat, _ y: CGFloat, _ height: CGFloat) -> CGRect {
			CGRect(x: rtl ? width - leading - w : leading, y: y, width: w, height: height)
		}
		coverShape.frame = CGRect(origin: CGPoint(x: rtl ? width - coverSize.width : 0, y: 0), size: coverSize)
		titleShapeOne.frame = text(max(0, width - leading), 6, 15)
		titleShapeTwo.frame = text(140, 29, 15)
		metaShape.frame = text(96, coverSize.height - 18, 12)
	}

	func configure(
		style: UIKitRowVideoCell.RowStyle = .feed,
		columnWidth: CGFloat,
		coverPresentation: CoverPresentation,
		accessibilityLabel: String?
	) {
		let isRegularWidth = traitCollection.horizontalSizeClass == .regular
		let coverWidth = style == .feed
			? RowCardMetrics.coverWidth(columnWidth: columnWidth, isRegularWidth: isRegularWidth)
			: LibraryRowMetrics.coverWidth(columnWidth: columnWidth, isRegularWidth: isRegularWidth)
		let size = coverPresentation.size(width: max(1, coverWidth))
		coverShape.layer.cornerRadius = style.coverRadius
		coverSize = size
		setNeedsLayout()
		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}
}

@MainActor
final class UIKitUserRowSkeletonCell: UICollectionViewCell {
	private let avatarShape = UIView()
	private let titleShape = UIView()
	private let subtitleShape = UIView()
	private var avatarWidthConstraint: NSLayoutConstraint?
	private var avatarHeightConstraint: NSLayoutConstraint?
	private var leadingConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		isUserInteractionEnabled = false

		avatarShape.translatesAutoresizingMaskIntoConstraints = false
		avatarShape.backgroundColor = .secondarySystemFill
		avatarShape.layer.cornerRadius = 24
		contentView.addSubview(avatarShape)

		titleShape.translatesAutoresizingMaskIntoConstraints = false
		titleShape.backgroundColor = .secondarySystemFill
		titleShape.layer.cornerRadius = AppRadius.badge
		titleShape.layer.cornerCurve = .continuous
		contentView.addSubview(titleShape)

		subtitleShape.translatesAutoresizingMaskIntoConstraints = false
		subtitleShape.backgroundColor = .secondarySystemFill
		subtitleShape.alpha = 0.65
		subtitleShape.layer.cornerRadius = AppRadius.badge
		subtitleShape.layer.cornerCurve = .continuous
		contentView.addSubview(subtitleShape)

		let avatarW = avatarShape.widthAnchor.constraint(equalToConstant: 48)
		let avatarH = avatarShape.heightAnchor.constraint(equalToConstant: 48)
		let leading = avatarShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
		avatarWidthConstraint = avatarW
		avatarHeightConstraint = avatarH
		leadingConstraint = leading

		NSLayoutConstraint.activate([
			leading,
			avatarShape.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
			avatarShape.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
			avatarW,
			avatarH,
			titleShape.leadingAnchor.constraint(equalTo: avatarShape.trailingAnchor, constant: 12),
			titleShape.topAnchor.constraint(equalTo: avatarShape.topAnchor, constant: 6),
			titleShape.widthAnchor.constraint(equalToConstant: 160),
			titleShape.heightAnchor.constraint(equalToConstant: 14),
			subtitleShape.leadingAnchor.constraint(equalTo: titleShape.leadingAnchor),
			subtitleShape.topAnchor.constraint(equalTo: titleShape.bottomAnchor, constant: 6),
			subtitleShape.widthAnchor.constraint(equalToConstant: 96),
			subtitleShape.heightAnchor.constraint(equalToConstant: 12),
		])
	}

	func configure(
		avatarSize: CGFloat = 48,
		horizontalPadding: CGFloat = 0,
		accessibilityLabel: String?
	) {
		avatarWidthConstraint?.constant = avatarSize
		avatarHeightConstraint?.constant = avatarSize
		avatarShape.layer.cornerRadius = avatarSize / 2
		leadingConstraint?.constant = horizontalPadding
		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}
}

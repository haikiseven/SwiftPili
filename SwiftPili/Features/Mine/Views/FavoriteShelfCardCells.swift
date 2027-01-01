import UIKit

@MainActor
final class FavoriteShelfPreviewCell: UICollectionViewCell {
	static let titleGap: CGFloat = 8
	static let metaGap: CGFloat = 4
	private let coverBox = UIKitCoverBoxView()
	private var unavailableBadge: UIKitMediaBadgeView?
	private let durationBadge = UIKitDurationBadge()
	private let titleLabel = UILabel()
	private let authorLabel = UILabel()
	private var coverHeight: CGFloat = 80

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		isAccessibilityElement = true
		accessibilityTraits = .button

		coverBox.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		contentView.addSubview(coverBox)

		durationBadge.translatesAutoresizingMaskIntoConstraints = false
		coverBox.addSubview(durationBadge)

		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.textColor = .label
		titleLabel.adjustsFontForContentSizeCategory = true
		contentView.addSubview(titleLabel)

		authorLabel.numberOfLines = 1
		authorLabel.lineBreakMode = .byTruncatingTail
		authorLabel.textColor = .secondaryLabel
		authorLabel.adjustsFontForContentSizeCategory = true
		contentView.addSubview(authorLabel)

		NSLayoutConstraint.activate([
			durationBadge.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -4),
			durationBadge.bottomAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: -4),
		])
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = contentView.bounds.width
		coverBox.frame = CGRect(x: 0, y: 0, width: width, height: coverHeight)
		let y = coverHeight + Self.titleGap
		let slot = ceil(titleLabel.font.lineHeight * 2)
		let title = titleLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
		let height = max(slot, title.height)
		titleLabel.frame = CGRect(x: 0, y: y, width: width, height: title.height)
		let authorY = y + height + Self.metaGap
		authorLabel.frame = CGRect(x: 0, y: authorY, width: width,
								   height: min(ceil(authorLabel.font.lineHeight), max(0, contentView.bounds.height - authorY)))
	}

	func configure(
		item: FavoriteContentResult.FavoriteMedia,
		cardWidth: CGFloat,
		cardHeight: CGFloat,
		coverPresentation: CoverPresentation
	) {
		let traits = traitCollection
		coverHeight = max(1, cardHeight)
		setNeedsLayout()
		let request = UIKitCoverPipeline.request(
			sources: VideoCoverSources(widescreen: item.cover ?? ""),
			drawnBox: CGSize(width: cardWidth, height: cardHeight),
			presentation: coverPresentation,
			scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
		)
		coverBox.setCover(request: request)
		durationBadge.configure(duration: item.duration ?? 0, traits: traits)

		let titleFont = UIKitFeedFont.font(for: .shelfCardTitle, weight: .semibold, traitCollection: traits)
		titleLabel.text = item.title
		titleLabel.font = titleFont

		let upper = item.upper?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		authorLabel.isHidden = upper.isEmpty
		authorLabel.text = upper
		authorLabel.font = UIKitFeedFont.font(for: .libraryRowFooter, traitCollection: traits)

		let isPlayable = item.isPlayableVideo
		accessibilityTraits = isPlayable ? .button : [.button, .notEnabled]
		let dimAlpha: CGFloat = isPlayable ? 1.0 : 0.58
		coverBox.imageView.alpha = dimAlpha
		titleLabel.textColor = isPlayable ? .label : .secondaryLabel
		if isPlayable {
			unavailableBadge?.isHidden = true
		} else {
			if unavailableBadge == nil {
				let badge = UIKitMediaBadgeView()
				badge.translatesAutoresizingMaskIntoConstraints = false
				coverBox.insertSubview(badge, belowSubview: durationBadge)
				NSLayoutConstraint.activate([
					badge.topAnchor.constraint(equalTo: coverBox.topAnchor, constant: 4),
					badge.leadingAnchor.constraint(equalTo: coverBox.leadingAnchor, constant: 4),
					badge.trailingAnchor.constraint(lessThanOrEqualTo: coverBox.trailingAnchor, constant: -4),
				])
				unavailableBadge = badge
			}
			unavailableBadge?.configurePill(
				text: String(localized: "Unavailable"),
				backgroundColor: UIColor.systemRed.withAlphaComponent(0.84),
				textColor: .white,
				traitCollection: traits
			)
		}

		var parts: [String] = []
		if !isPlayable { parts.append(String(localized: "Unavailable")) }
		parts.append(item.title)
		if !upper.isEmpty { parts.append(upper) }
		accessibilityLabel = parts.joined(separator: ", ")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		coverBox.resetCover()
		coverBox.imageView.alpha = 1.0
		titleLabel.textColor = .label
		unavailableBadge?.isHidden = true
		titleLabel.text = nil
		authorLabel.text = nil
		accessibilityLabel = nil
	}
}

@MainActor
final class FavoriteShelfSkeletonCardCell: UICollectionViewCell {
	private let coverShape = UIView()
	private let titleShapeOne = UIView()
	private let titleShapeTwo = UIView()
	private let metaShape = UIView()
	private var coverHeight: CGFloat = 80

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		isUserInteractionEnabled = false
		isAccessibilityElement = false

		coverShape.backgroundColor = .secondarySystemFill
		coverShape.layer.cornerRadius = AppRadius.thumbnail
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

	func configure(cardWidth: CGFloat, cardHeight: CGFloat) {
		coverHeight = max(1, cardHeight)
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = contentView.bounds.width
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		func line(_ ratio: CGFloat, _ y: CGFloat, _ height: CGFloat) -> CGRect {
			let w = width * ratio
			return CGRect(x: rtl ? width - w : 0, y: coverHeight + y, width: w, height: height)
		}
		coverShape.frame = CGRect(x: 0, y: 0, width: width, height: coverHeight)
		titleShapeOne.frame = line(0.88, 7, 11)
		titleShapeTwo.frame = line(0.56, 22, 11)
		metaShape.frame = line(0.42, 41, 10)
	}
}

@MainActor
final class FavoriteShelfSeeMoreCell: UICollectionViewCell {
	private let box = UIView()
	private let icon = UIImageView(image: UIImage(systemName: "arrow.right.circle.fill"))
	private let label = UILabel()
	private var boxHeightConstraint: NSLayoutConstraint?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		isAccessibilityElement = true
		accessibilityTraits = .button
		accessibilityLabel = String(localized: "See More")

		box.translatesAutoresizingMaskIntoConstraints = false
		box.backgroundColor = .tertiarySystemFill
		box.layer.cornerRadius = AppRadius.thumbnail
		box.layer.cornerCurve = .continuous
		contentView.addSubview(box)

		let stack = UIStackView(arrangedSubviews: [icon, label])
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 4
		box.addSubview(stack)

		icon.tintColor = .secondaryLabel
		label.text = String(localized: "See More")
		label.textColor = .secondaryLabel
		label.adjustsFontForContentSizeCategory = true

		let boxH = box.heightAnchor.constraint(equalToConstant: 80)
		boxHeightConstraint = boxH

		NSLayoutConstraint.activate([
			box.topAnchor.constraint(equalTo: contentView.topAnchor),
			box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			boxH,
			stack.centerXAnchor.constraint(equalTo: box.centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
		])
	}

	func configure(size: CGSize) {
		boxHeightConstraint?.constant = max(1, size.height)
		let traits = traitCollection
		icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
			font: UIKitFeedFont.systemFont(textStyle: .title3, traitCollection: traits)
		)
		label.font = UIKitFeedFont.systemFont(textStyle: .caption2, traitCollection: traits)
	}
}

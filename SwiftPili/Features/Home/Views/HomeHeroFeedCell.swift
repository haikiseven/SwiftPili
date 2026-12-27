import UIKit

@MainActor
final class HomeHeroPlaceholderCell: UICollectionViewCell {
	private let cover = UIView()
	private let title = UIView()
	private let metadata = UIView()
	private var wide = false
	private var gap: CGFloat = 0
	private var coverWidth: CGFloat = 0
	private lazy var height = contentView.heightAnchor.constraint(equalToConstant: 1)

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		for bar in [cover, title, metadata] {
			bar.backgroundColor = .secondarySystemFill
			bar.layer.cornerCurve = .continuous
			bar.layer.cornerRadius = bar === cover ? AppRadius.panel : AppSpacing.xs
			contentView.addSubview(bar)
		}
		height.priority = .defaultHigh
		height.isActive = true
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(width: CGFloat, wide: Bool, divided: Bool, gap: CGFloat, paneWidth: CGFloat? = nil) {
		self.wide = wide
		self.gap = divided ? gap : AppSpacing.heroToFeed
		let fraction = HomeHeroLayoutMetrics.wideCoverFraction(width: width, divided: divided, gutter: gap)
		coverWidth = wide ? (paneWidth ?? floor(width * fraction)) : width
		height.constant = round(coverWidth * 9 / 16)
		title.isHidden = !wide
		metadata.isHidden = !wide
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = contentView.bounds.width
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let imageWidth = wide ? min(width, coverWidth) : width
		let imageHeight = round(imageWidth * 9 / 16)
		cover.frame = CGRect(x: rtl ? 0 : width - imageWidth, y: 0, width: imageWidth, height: imageHeight)
		let textWidth = wide ? max(0, width - imageWidth - gap) : width
		let top = max(0, (imageHeight - 40) / 2)
		title.frame = CGRect(x: rtl ? width - textWidth * 0.8 : 0, y: top, width: textWidth * 0.8, height: 16)
		metadata.frame = CGRect(x: rtl ? width - textWidth * 0.45 : 0, y: top + 24, width: textWidth * 0.45, height: 10)
	}
}

@MainActor
final class HomeHeroFeedCell: UICollectionViewCell, ZoomCoverCellProviding {
	var zoomCoverView: UIView { coverBox }
	var contextMenuPreviewView: UIView { coverBox }
	var contextMenuPreviewCornerRadius: CGFloat { AppRadius.panel }

	private let coverBox = UIKitCoverBoxView()
	private let textStack = UIStackView()
	private let eyebrowRow = UIStackView()
	private let eyebrowDot = UIView()
	private let crownIcon = UIImageView(image: UIImage(systemName: "crown.fill"))
	private let eyebrowLabel = UILabel()
	private let titleLabel = UILabel()
	private let editorialNoteLabel = UILabel()
	private let narrowMetaRow = UIStackView()
	private let metaLineView = UIKitMetaLineView()
	private let topDurationBadge = UIKitDurationBadge(style: .hero)
	private let playCueView = HomeHeroPlayCueView()
	private var narrowCoverHeightConstraint: NSLayoutConstraint?
	private var narrowConstraints: [NSLayoutConstraint] = []
	private var wideConstraints: [NSLayoutConstraint] = []
	private var wideCoverWidthConstraint: NSLayoutConstraint?
	private var wideCoverHeightConstraint: NSLayoutConstraint?
	private var wideTextWidthConstraint: NSLayoutConstraint?
	private var isWideMode: Bool?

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
		accessibilityIdentifier = "home.heroVideo"
		isAccessibilityElement = true
		accessibilityTraits = .button

		coverBox.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(coverBox)

		topDurationBadge.translatesAutoresizingMaskIntoConstraints = false
		coverBox.addSubview(topDurationBadge)
		NSLayoutConstraint.activate([
			topDurationBadge.topAnchor.constraint(equalTo: coverBox.topAnchor, constant: 12),
			topDurationBadge.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -12),
		])

		textStack.translatesAutoresizingMaskIntoConstraints = false
		textStack.axis = .vertical
		textStack.alignment = .leading
		contentView.addSubview(textStack)

		eyebrowRow.axis = .horizontal
		eyebrowRow.alignment = .center
		eyebrowRow.spacing = 5
		eyebrowDot.translatesAutoresizingMaskIntoConstraints = false
		eyebrowDot.layer.cornerRadius = 2.5
		NSLayoutConstraint.activate([
			eyebrowDot.widthAnchor.constraint(equalToConstant: 5),
			eyebrowDot.heightAnchor.constraint(equalToConstant: 5),
		])
		crownIcon.contentMode = .scaleAspectFit
		crownIcon.isHidden = true
		eyebrowLabel.numberOfLines = 1
		eyebrowLabel.adjustsFontForContentSizeCategory = true
		eyebrowRow.addArrangedSubview(eyebrowDot)
		eyebrowRow.addArrangedSubview(crownIcon)
		eyebrowRow.addArrangedSubview(eyebrowLabel)

		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.lineBreakMode = .byTruncatingTail

		editorialNoteLabel.numberOfLines = 2
		editorialNoteLabel.lineBreakMode = .byTruncatingTail
		editorialNoteLabel.adjustsFontForContentSizeCategory = true
		editorialNoteLabel.isHidden = true

		narrowMetaRow.axis = .horizontal
		narrowMetaRow.alignment = .center
		narrowMetaRow.spacing = 8
		narrowMetaRow.addArrangedSubview(metaLineView)

		textStack.addArrangedSubview(eyebrowRow)
		textStack.addArrangedSubview(titleLabel)
		textStack.addArrangedSubview(editorialNoteLabel)
		textStack.addArrangedSubview(narrowMetaRow)
		textStack.addArrangedSubview(playCueView)

		buildConstraints()
	}

	private func buildConstraints() {
		let narrowHeight = coverBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 180)
		narrowCoverHeightConstraint = narrowHeight

		narrowConstraints = [
			coverBox.topAnchor.constraint(equalTo: contentView.topAnchor),
			coverBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			coverBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			coverBox.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			narrowHeight,
			textStack.leadingAnchor.constraint(equalTo: coverBox.leadingAnchor, constant: 18),
			textStack.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -18),
			textStack.bottomAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: -16),
			textStack.topAnchor.constraint(greaterThanOrEqualTo: coverBox.topAnchor, constant: 16),
			narrowMetaRow.widthAnchor.constraint(equalTo: textStack.widthAnchor),
		]

		let wideCoverWidth = coverBox.widthAnchor.constraint(equalToConstant: 360)
		let wideCoverHeight = coverBox.heightAnchor.constraint(equalToConstant: 202)
		let wideTextWidth = textStack.widthAnchor.constraint(equalToConstant: 240)
		wideCoverWidthConstraint = wideCoverWidth
		wideCoverHeightConstraint = wideCoverHeight
		wideTextWidthConstraint = wideTextWidth

		wideConstraints = [
			coverBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			coverBox.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
			coverBox.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
			coverBox.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
			wideCoverWidth,
			wideCoverHeight,
			textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
			textStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
			textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
			wideTextWidth,
		]
	}

	func configure(
		item: HomeFeedItemData,
		badgeText: String,
		isWide: Bool,
		divided: Bool = false,
		containerWidth: CGFloat,
		gutter: CGFloat = AppSpacing.column,
		paneWidth: CGFloat? = nil,
		coverPresentation: CoverPresentation
	) {
		applyModeIfNeeded(isWide: isWide)

		let heroPresentation = CoverPresentation(
			aspect: .sixteenByNine,
			display: coverPresentation.display
		)
		let coverBoxSize = HomeHeroLayoutMetrics.coverBoxSize(
			containerWidth: containerWidth,
			isWide: isWide,
			divided: divided,
			gutter: gutter,
			paneWidth: paneWidth,
			presentation: heroPresentation
		)
		if isWide {
			let textWidth = HomeHeroLayoutMetrics.textWidth(width: containerWidth, coverWidth: coverBoxSize.width, divided: divided, gutter: gutter)
			wideCoverWidthConstraint?.constant = coverBoxSize.width
			wideCoverHeightConstraint?.constant = coverBoxSize.height
			wideTextWidthConstraint?.constant = textWidth
		} else {
			narrowCoverHeightConstraint?.constant = coverBoxSize.height
		}

		let request = UIKitCoverPipeline.request(
			sources: item.sources,
			drawnBox: coverBoxSize,
			presentation: heroPresentation,
			scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
		)
		coverBox.setCover(request: request)

		configureText(item: item, badgeText: badgeText, isWide: isWide)
		updateAccessibility(item: item, badgeText: badgeText)
		setNeedsLayout()
	}

	private func applyModeIfNeeded(isWide: Bool) {
		titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : (isWide ? 3 : 2)
		guard isWideMode != isWide else { return }
		isWideMode = isWide

		if isWide {
			NSLayoutConstraint.deactivate(narrowConstraints)
			NSLayoutConstraint.activate(wideConstraints)
			coverBox.configureStyle(cornerRadius: AppRadius.panel, scrim: .none, showsBorder: false)
			textStack.spacing = 10
			textStack.setCustomSpacing(6, after: eyebrowRow)
			textStack.setCustomSpacing(8, after: titleLabel)
			playCueView.isHidden = false
		} else {
			NSLayoutConstraint.deactivate(wideConstraints)
			NSLayoutConstraint.activate(narrowConstraints)
			coverBox.configureStyle(cornerRadius: AppRadius.panel, scrim: .heroOverlay, showsBorder: true)
			textStack.spacing = 6
			textStack.setCustomSpacing(4, after: eyebrowRow)
			textStack.setCustomSpacing(7, after: titleLabel)
			playCueView.isHidden = true
		}
	}

	private func configureText(item: HomeFeedItemData, badgeText: String, isWide: Bool) {
		let traits = traitCollection
		configureEyebrow(rank: item.rank, badgeText: badgeText, isWide: isWide, traits: traits)

		titleLabel.text = item.title
		if isWide {
			titleLabel.font = UIKitFeedFont.font(
				for: .editorialTitle,
				weight: .bold,
				traitCollection: traits
			)
			titleLabel.textColor = .label
		} else {
			titleLabel.font = UIKitFeedFont.systemFont(
				textStyle: .title3,
				weight: .bold,
				traitCollection: traits
			)
			titleLabel.textColor = .white
		}

		let trimmedNote = item.editorialNote?.trimmingCharacters(in: .whitespacesAndNewlines)
		if let trimmedNote, !trimmedNote.isEmpty {
			editorialNoteLabel.isHidden = false
			editorialNoteLabel.numberOfLines = traits.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
			editorialNoteLabel.text = trimmedNote
			editorialNoteLabel.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
			editorialNoteLabel.textColor = isWide
				? .secondaryLabel
				: UIColor.white.withAlphaComponent(0.90)
		} else {
			editorialNoteLabel.isHidden = true
			editorialNoteLabel.text = nil
		}

		let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
		let metaColor: UIColor = isWide ? .secondaryLabel : UIColor.white.withAlphaComponent(0.86)
		metaLineView.configure(
			ownerName: item.ownerName,
			viewCount: item.viewCount,
			font: metaFont,
			color: metaColor
		)

		configureDuration(duration: item.duration, isWide: isWide, traits: traits)
		if isWide {
			playCueView.configure(traitCollection: traits)
		}
	}

	private func configureEyebrow(
		rank: Int?,
		badgeText: String,
		isWide: Bool,
		traits: UITraitCollection
	) {
		let eyebrowFont = UIKitFeedFont.font(
			for: .overlayBadge,
			weight: .bold,
			monospacedDigit: rank != nil,
			traitCollection: traits
		)
		eyebrowLabel.font = eyebrowFont

		if let rank {
			let gold = UIColor(red: 1.00, green: 0.84, blue: 0.25, alpha: 1.0)
			eyebrowDot.isHidden = true
			crownIcon.isHidden = false
			crownIcon.tintColor = gold
			crownIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: eyebrowFont)
			eyebrowLabel.text = "TOP \(rank)"
			eyebrowLabel.textColor = gold
		} else {
			crownIcon.isHidden = true
			eyebrowDot.isHidden = false
			eyebrowDot.backgroundColor = UIColor(AccentStore.shared.semanticAccent)
			eyebrowLabel.text = badgeText
			eyebrowLabel.textColor = isWide
				? UIColor(AccentStore.shared.semanticAccent)
				: UIColor.white.withAlphaComponent(0.92)
		}
	}

	private func configureDuration(duration: Int, isWide: Bool, traits: UITraitCollection) {
		topDurationBadge.configure(duration: duration, traits: traits)
	}

	private func updateAccessibility(item: HomeFeedItemData, badgeText: String) {
		let prefix = item.rank.map { "TOP \($0)" } ?? badgeText
		var parts = [prefix, item.title]
		if let note = item.editorialNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
			parts.append(note)
		}
		if !item.ownerName.isEmpty { parts.append(item.ownerName) }
		parts.append(FormatUtils.viewCount(item.viewCount))
		if item.duration > 0 { parts.append(FormatUtils.duration(item.duration)) }
		accessibilityLabel = parts.joined(separator: ", ")
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.86 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				contentView.alpha = targetAlpha
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.18,
				delay: 0,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.contentView.alpha = targetAlpha
			}
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
		coverBox.resetCover()
		eyebrowDot.isHidden = true
		crownIcon.isHidden = true
		titleLabel.text = nil
		editorialNoteLabel.text = nil
		editorialNoteLabel.isHidden = true
		eyebrowLabel.text = nil
		topDurationBadge.isHidden = true
		accessibilityLabel = nil
	}
}

@MainActor
private final class HomeHeroPlayCueView: UIView {
	private let stack = UIStackView()
	private let iconView = UIImageView(image: UIImage(systemName: "play.fill"))
	private let label = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		isUserInteractionEnabled = false
		layer.cornerCurve = .continuous

		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 6
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
		])

		iconView.tintColor = .white
		iconView.contentMode = .scaleAspectFit
		label.textColor = .white
		label.text = String(localized: "Play")
		label.adjustsFontForContentSizeCategory = true

		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(label)
	}

	func configure(traitCollection: UITraitCollection) {
		backgroundColor = UIColor(AccentStore.shared.badgeFill)
		let iconFont = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .bold,
			traitCollection: traitCollection
		)
		iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: iconFont)
		label.font = UIKitFeedFont.font(
			for: .controlLabel,
			weight: .semibold,
			traitCollection: traitCollection
		)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
	}
}

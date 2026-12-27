import os
import UIKit

extension UICollectionView {
	private static let unavailableID = "SwiftPili.UnavailableItem"

	// A lazy CellRegistration first accessed inside cellForItemAt is too late.
	func registerUnavailableCell() {
		register(UICollectionViewCell.self, forCellWithReuseIdentifier: Self.unavailableID)
	}

	func dequeueUnavailableCell(at indexPath: IndexPath) -> UICollectionViewCell {
		let cell = dequeueReusableCell(withReuseIdentifier: Self.unavailableID, for: indexPath)
		cell.isUserInteractionEnabled = false
		cell.accessibilityElementsHidden = true
		return cell
	}

	func addContentRevealFade() {
		guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
		let transition = CATransition()
		transition.type = .fade
		transition.duration = 0.18
		transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
		layer.add(transition, forKey: "contentRevealFade")
	}
}

extension UIStackView {
	func setFeedMargins(_ inset: CGFloat) {
		var margins = directionalLayoutMargins
		guard margins.leading != inset || margins.trailing != inset else { return }
		margins.leading = inset
		margins.trailing = inset
		directionalLayoutMargins = margins
	}
}

enum UIKitFeedLayoutMetrics {
	static let horizontalInset: CGFloat = AppSpacing.inset
	static let topInset: CGFloat = AppSpacing.m
	static let subBarTopInset: CGFloat = AppSpacing.s
	static let bottomInset: CGFloat = AppSpacing.xl
	static let gridColumnSpacing: CGFloat = AppSpacing.column
	static let gridRowSpacing: CGFloat = AppSpacing.row
	static let listRowSpacing: CGFloat = AppSpacing.l
	static let sectionSpacing: CGFloat = AppSpacing.section
	static let hairlineWidth = AppStroke.hairlineWidth
}

enum UIKitFeedFont {
	static func font(
		for role: AppTextRole,
		weight: UIFont.Weight? = nil,
		monospacedDigit: Bool = false,
		traitCollection: UITraitCollection
	) -> UIFont {
		let isRegular = DeviceCapability.isExpandedRegularCanvas(for: traitCollection)
		let style = AppTypeScale.style(role, isRegularWidth: isRegular)
		return scaledFont(
			textStyle: style.uiTextStyle,
			nominalSize: style.nominalPointSize,
			weight: weight ?? role.defaultWeight,
			monospacedDigit: monospacedDigit,
			traitCollection: traitCollection
		)
	}

	static func systemFont(
		textStyle: AppTextStyle,
		weight: UIFont.Weight? = nil,
		monospacedDigit: Bool = false,
		traitCollection: UITraitCollection
	) -> UIFont {
		scaledFont(
			textStyle: textStyle.uiTextStyle,
			nominalSize: textStyle.nominalPointSize,
			weight: weight ?? textStyle.uiFontWeight,
			monospacedDigit: monospacedDigit,
			traitCollection: traitCollection
		)
	}

	private struct FontKey: Hashable, Sendable {
		let textStyleRaw: String
		let nominalSize: CGFloat
		let weightRaw: CGFloat
		let monospacedDigit: Bool
		let categoryRaw: String
		let legibilityWeightRaw: Int
	}

	private static let fontCache = OSAllocatedUnfairLock(uncheckedState: [FontKey: UIFont]())

	private static func scaledFont(
		textStyle: UIFont.TextStyle,
		nominalSize: CGFloat,
		weight: UIFont.Weight,
		monospacedDigit: Bool,
		traitCollection: UITraitCollection
	) -> UIFont {
		let key = FontKey(
			textStyleRaw: textStyle.rawValue,
			nominalSize: nominalSize,
			weightRaw: weight.rawValue,
			monospacedDigit: monospacedDigit,
			categoryRaw: traitCollection.preferredContentSizeCategory.rawValue,
			legibilityWeightRaw: traitCollection.legibilityWeight.rawValue
		)
		if let cached = fontCache.withLockUnchecked({ $0[key] }) {
			return cached
		}
		let base: UIFont = monospacedDigit
			? .monospacedDigitSystemFont(ofSize: nominalSize, weight: weight)
			: .systemFont(ofSize: nominalSize, weight: weight)
		let scaled = UIFontMetrics(forTextStyle: textStyle)
			.scaledFont(for: base, compatibleWith: traitCollection)
		fontCache.withLockUnchecked { cache in
			if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
			cache[key] = scaled
		}
		return scaled
	}
}

@MainActor
final class UIKitCoverBoxView: UIView {
	enum ScrimStyle {
		case none
		case cardBottom
		case heroOverlay
	}

	let imageView = UIImageView()
	private var scrimLayer: CAGradientLayer?
	private var scrimStyle: ScrimStyle = .none
	private var showsHairlineBorder = true
	private var hasConfiguredStyle = false
	private var appliedCornerRadius: CGFloat = -1
	private var activeRequest: UIKitCoverPipeline.CoverRequest?
	private var appliedMaskedCorners: CACornerMask = [
		.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
	]
	var cornerRadius: CGFloat { appliedCornerRadius }

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		clipsToBounds = false
		backgroundColor = .clear

		imageView.translatesAutoresizingMaskIntoConstraints = false
		imageView.backgroundColor = .secondarySystemBackground
		imageView.layer.cornerCurve = .continuous
		imageView.clipsToBounds = true
		addSubview(imageView)
		NSLayoutConstraint.activate([
			imageView.topAnchor.constraint(equalTo: topAnchor),
			imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
			imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
			imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: UIKitCoverBoxView, _) in
			self.applyHairlineBorder()
		}
		applyHairlineBorder()
	}

	private func ensureScrimLayer() -> CAGradientLayer {
		if let scrimLayer { return scrimLayer }
		let gradient = CAGradientLayer()
		gradient.startPoint = CGPoint(x: 0.5, y: 0.0)
		gradient.endPoint = CGPoint(x: 0.5, y: 1.0)
		gradient.cornerCurve = .continuous
		gradient.masksToBounds = true
		layer.insertSublayer(gradient, above: imageView.layer)
		scrimLayer = gradient
		return gradient
	}

	func configureStyle(
		cornerRadius: CGFloat,
		maskedCorners: CACornerMask = [
			.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
		],
		scrim: ScrimStyle,
		showsBorder: Bool
	) {
		if hasConfiguredStyle,
		   abs(appliedCornerRadius - cornerRadius) < 0.01,
		   appliedMaskedCorners == maskedCorners,
		   scrimStyle == scrim,
		   showsHairlineBorder == showsBorder {
			return
		}
		hasConfiguredStyle = true
		appliedCornerRadius = cornerRadius
		appliedMaskedCorners = maskedCorners
		imageView.layer.cornerRadius = cornerRadius
		imageView.layer.maskedCorners = maskedCorners
		scrimStyle = scrim
		showsHairlineBorder = showsBorder
		applyHairlineBorder()

		switch scrim {
		case .none:
			scrimLayer?.isHidden = true
		case .cardBottom:
			let gradient = ensureScrimLayer()
			gradient.isHidden = false
			gradient.cornerRadius = cornerRadius
			gradient.maskedCorners = maskedCorners.intersection([.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
			gradient.colors = [
				UIColor.clear.cgColor,
				UIColor.black.withAlphaComponent(0.14).cgColor,
				UIColor.black.withAlphaComponent(0.52).cgColor,
			]
			gradient.locations = [0.0, 0.42, 1.0]
		case .heroOverlay:
			let gradient = ensureScrimLayer()
			gradient.isHidden = false
			gradient.cornerRadius = cornerRadius
			gradient.maskedCorners = maskedCorners
			gradient.colors = [
				UIColor.clear.cgColor,
				UIColor.black.withAlphaComponent(0.08).cgColor,
				UIColor.black.withAlphaComponent(0.50).cgColor,
				UIColor.black.withAlphaComponent(0.86).cgColor,
			]
			gradient.locations = [0.0, 0.36, 0.68, 1.0]
		}
		setNeedsLayout()
	}

	func setCover(request: UIKitCoverPipeline.CoverRequest, placeholderImage: UIImage? = nil) {
		UIKitCoverPipeline.apply(
			to: imageView,
			request: request,
			activeRequest: &activeRequest,
			placeholderImage: placeholderImage
		)
	}

	func resetCover() {
		UIKitCoverPipeline.cancel(on: imageView, activeRequest: &activeRequest)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard scrimStyle != .none, let scrimLayer else { return }
		let targetFrame: CGRect = switch scrimStyle {
		case .none:
			.zero
		case .cardBottom:
			CGRect(
				x: 0,
				y: bounds.height - min(44, bounds.height),
				width: bounds.width,
				height: min(44, bounds.height)
			)
		case .heroOverlay:
			bounds
		}
		guard scrimLayer.frame != targetFrame else { return }
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		scrimLayer.frame = targetFrame
		CATransaction.commit()
	}

	private func applyHairlineBorder() {
		if showsHairlineBorder && traitCollection.accessibilityContrast == .high {
			imageView.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
			imageView.layer.borderColor = UIColor.label
				.withAlphaComponent(0.35)
				.resolvedColor(with: traitCollection)
				.cgColor
		} else {
			imageView.layer.borderWidth = 0
			imageView.layer.borderColor = nil
		}
	}
}

@MainActor
final class UIKitMetaLineView: UIView {
	private let stack = UIStackView()
	private let ownerLabel = UILabel()
	private let playIcon = UIImageView()
	private let viewsLabel = UILabel()
	private let viewsGroup = UIStackView()
	private let timeLabel = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 8
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		ownerLabel.numberOfLines = 1
		ownerLabel.lineBreakMode = .byTruncatingTail
		ownerLabel.adjustsFontForContentSizeCategory = true
		ownerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		playIcon.image = UIImage(systemName: "play.fill")
		playIcon.contentMode = .scaleAspectFit
		playIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
		playIcon.setContentHuggingPriority(.required, for: .horizontal)

		for label in [viewsLabel, timeLabel] {
			label.numberOfLines = 1
			label.adjustsFontForContentSizeCategory = true
			label.setContentCompressionResistancePriority(.required, for: .horizontal)
			label.setContentHuggingPriority(.required, for: .horizontal)
		}

		viewsGroup.axis = .horizontal
		viewsGroup.alignment = .center
		viewsGroup.spacing = 3
		viewsGroup.addArrangedSubview(playIcon)
		viewsGroup.addArrangedSubview(viewsLabel)
		viewsGroup.setContentCompressionResistancePriority(.required, for: .horizontal)
		viewsGroup.setContentHuggingPriority(.required, for: .horizontal)

		stack.addArrangedSubview(ownerLabel)
		stack.addArrangedSubview(viewsGroup)
		stack.addArrangedSubview(timeLabel)
	}

	func configure(
		ownerName: String,
		viewCount: Int,
		publishedAt: Int? = nil,
		font: UIFont,
		color: UIColor
	) {
		let hasOwner = !ownerName.isEmpty
		ownerLabel.isHidden = !hasOwner
		ownerLabel.text = ownerName
		ownerLabel.font = font
		ownerLabel.textColor = color

		playIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
			font: font,
			scale: .small
		)
		playIcon.tintColor = color

		viewsLabel.text = FormatUtils.viewCount(viewCount)
		viewsLabel.font = font
		viewsLabel.textColor = color

		if !hasOwner, let publishedAt, publishedAt > 0 {
			timeLabel.isHidden = false
			timeLabel.text = FormatUtils.timeAgo(from: publishedAt)
			timeLabel.font = font
			timeLabel.textColor = color
		} else {
			timeLabel.isHidden = true
		}
	}
}

@MainActor
final class UIKitDurationBadge: UIView {
	private let label = UILabel()
	private let style: MediaBadgeStyle

	init(style: MediaBadgeStyle = .standard) {
		self.style = style
		super.init(frame: .zero)
		setup(horizontalPadding: style.horizontal, verticalPadding: style.vertical)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
			view.label.font = view.style.font(traits: view.traitCollection)
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup(horizontalPadding: CGFloat, verticalPadding: CGFloat) {
		backgroundColor = MediaBadgeStyle.fill
		layer.cornerCurve = .continuous
		if style != .hero {
			layer.cornerRadius = AppRadius.badge
		}
		isUserInteractionEnabled = false

		label.translatesAutoresizingMaskIntoConstraints = false
		label.textColor = .white
		label.numberOfLines = 1
		label.adjustsFontForContentSizeCategory = true
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.setContentHuggingPriority(.required, for: .horizontal)
		addSubview(label)
		NSLayoutConstraint.activate([
			label.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
			label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
			label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
			label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
		])
	}

	func configure(duration: Int, traits: UITraitCollection) {
		guard duration > 0 else {
			isHidden = true
			return
		}
		configure(text: FormatUtils.duration(duration), traits: traits)
	}

	func configure(text: String?, traits: UITraitCollection) {
		guard let text, !text.isEmpty else {
			isHidden = true
			return
		}
		isHidden = false
		label.text = text
		label.font = style.font(traits: traits)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if style == .hero {
			layer.cornerRadius = bounds.height / 2
		}
	}
}

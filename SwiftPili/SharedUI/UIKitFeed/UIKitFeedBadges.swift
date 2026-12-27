import UIKit

enum MediaBadgeStyle {
	case compact, standard, hero

	static let fill = UIColor.black.withAlphaComponent(0.68)
	static let spacing: CGFloat = 3
	var horizontal: CGFloat {
		switch self { case .compact: 4; case .standard: 5; case .hero: 7 }
	}
	var vertical: CGFloat {
		switch self { case .compact: 1.5; case .standard: 2; case .hero: 3 }
	}

	@MainActor func font(traits: UITraitCollection, weight: UIFont.Weight = .semibold) -> UIFont {
		let base = UIKitFeedFont.systemFont(textStyle: self == .hero ? .caption : .caption2,
											weight: weight, monospacedDigit: true, traitCollection: traits)
		return self == .compact ? base.withSize(base.pointSize * 10 / 11) : base
	}
}

@MainActor
final class UIKitRankBadgeView: UIView {
	private let gradientLayer = CAGradientLayer()
	private let stack = UIStackView()
	private let crownIcon = UIImageView(image: UIImage(systemName: "crown.fill"))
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
		layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
		layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor

		gradientLayer.startPoint = CGPoint(x: 0, y: 0)
		gradientLayer.endPoint = CGPoint(x: 1, y: 1)
		layer.insertSublayer(gradientLayer, at: 0)

		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = MediaBadgeStyle.spacing
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
		])

		crownIcon.contentMode = .scaleAspectFit
		crownIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
		crownIcon.setContentHuggingPriority(.required, for: .horizontal)

		label.numberOfLines = 1
		label.adjustsFontForContentSizeCategory = true
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.setContentHuggingPriority(.required, for: .horizontal)

		stack.addArrangedSubview(crownIcon)
		stack.addArrangedSubview(label)
	}

	func configure(rank: Int, traitCollection: UITraitCollection) {
		let colors: [UIColor] = switch rank {
		case 1:
			[
				UIColor(red: 1.00, green: 0.84, blue: 0.25, alpha: 1),
				UIColor(red: 0.86, green: 0.55, blue: 0.08, alpha: 1),
			]
		case 2:
			[
				UIColor(red: 0.88, green: 0.91, blue: 0.96, alpha: 1),
				UIColor(red: 0.55, green: 0.61, blue: 0.72, alpha: 1),
			]
		case 3:
			[
				UIColor(red: 0.93, green: 0.66, blue: 0.44, alpha: 1),
				UIColor(red: 0.68, green: 0.39, blue: 0.20, alpha: 1),
			]
		default:
			[
				UIColor.black.withAlphaComponent(0.68),
				UIColor.black.withAlphaComponent(0.68),
			]
		}
		gradientLayer.colors = colors.map(\.cgColor)

		let textColor: UIColor = rank <= 2 ? UIColor.black.withAlphaComponent(0.88) : .white
		crownIcon.isHidden = rank != 1
		crownIcon.tintColor = textColor
		crownIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
			font: UIKitFeedFont.systemFont(textStyle: .caption2, traitCollection: traitCollection)
		)

		label.text = rank <= 3 ? "TOP \(rank)" : "#\(rank)"
		label.textColor = textColor
		label.font = UIKitFeedFont.font(
			for: .overlayBadge,
			weight: .bold,
			monospacedDigit: true,
			traitCollection: traitCollection
		)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		gradientLayer.frame = bounds
		layer.cornerRadius = AppRadius.badge
		gradientLayer.cornerRadius = AppRadius.badge
		CATransaction.commit()
	}
}

@MainActor
final class UIKitMediaBadgeView: UIView {
	private let stack = UIStackView()
	private let dotView = UIView()
	private let iconView = UIImageView()
	private let label = UILabel()

	override init(frame: CGRect = .zero) {
		super.init(frame: frame)
		setup(horizontalPadding: MediaBadgeStyle.standard.horizontal, verticalPadding: MediaBadgeStyle.standard.vertical)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup(horizontalPadding: CGFloat, verticalPadding: CGFloat) {
		isUserInteractionEnabled = false
		layer.cornerCurve = .continuous
		layer.cornerRadius = AppRadius.badge

		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = MediaBadgeStyle.spacing
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
		])

		dotView.backgroundColor = .white
		dotView.layer.cornerRadius = 2.5
		dotView.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			dotView.widthAnchor.constraint(equalToConstant: 5),
			dotView.heightAnchor.constraint(equalToConstant: 5),
		])

		iconView.tintColor = .white
		iconView.contentMode = .scaleAspectFit
		iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
		iconView.setContentHuggingPriority(.required, for: .horizontal)

		label.numberOfLines = 1
		label.adjustsFontForContentSizeCategory = true
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.setContentHuggingPriority(.required, for: .horizontal)

		stack.addArrangedSubview(dotView)
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(label)
	}

	private static let eyeSymbolImage = UIImage(systemName: "eye")
	private static var symbolConfigCache: [Int: UIImage.SymbolConfiguration] = [:]

	private static func cachedSymbolConfig(for font: UIFont, scale: UIImage.SymbolScale = .small) -> UIImage.SymbolConfiguration {
		let key = Int((font.pointSize * 10).rounded()) &* 8 &+ scale.rawValue
		if let cached = symbolConfigCache[key] { return cached }
		let config = UIImage.SymbolConfiguration(font: font, scale: scale)
		if symbolConfigCache.count >= 64 { symbolConfigCache.removeAll(keepingCapacity: true) }
		symbolConfigCache[key] = config
		return config
	}

	func configureOnlineCount(_ text: String, traitCollection: UITraitCollection) {
		guard !text.isEmpty else {
			isHidden = true
			return
		}
		isHidden = false
		dotView.isHidden = true
		iconView.isHidden = false
		if iconView.image !== Self.eyeSymbolImage {
			iconView.image = Self.eyeSymbolImage
		}
		let iconFont = UIKitFeedFont.systemFont(textStyle: .caption2, traitCollection: traitCollection)
		iconView.preferredSymbolConfiguration = Self.cachedSymbolConfig(for: iconFont, scale: .default)
		label.text = text
		label.textColor = .white
		label.font = UIKitFeedFont.font(
			for: .overlayBadge,
			weight: .semibold,
			monospacedDigit: true,
			traitCollection: traitCollection
		)
		backgroundColor = MediaBadgeStyle.fill
	}

	func configureLiveState(_ state: LiveRoomPlaybackState, traitCollection: UITraitCollection) {
		guard let text = state.listBadgeText else {
			isHidden = true
			label.text = nil
			return
		}
		isHidden = false
		dotView.isHidden = false
		iconView.isHidden = true
		label.text = text
		label.textColor = .white
		label.font = MediaBadgeStyle.standard.font(traits: traitCollection, weight: .bold)
		backgroundColor = MediaBadgeStyle.fill
		dotView.backgroundColor = switch state {
		case .live: .systemRed
		case .roundPlay: .systemOrange
		case .offline, .unknown: .systemGray
		}
	}

	func configurePill(
		text: String?,
		backgroundColor: UIColor,
		textColor: UIColor = .white,
		symbol: String? = nil,
		traitCollection: UITraitCollection
	) {
		guard let text, !text.isEmpty else {
			isHidden = true
			return
		}
		isHidden = false
		dotView.isHidden = true
		iconView.isHidden = symbol == nil
		iconView.image = symbol.flatMap { UIImage(systemName: $0) }
		label.text = text
		label.textColor = textColor
		label.font = MediaBadgeStyle.standard.font(traits: traitCollection)
		iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: label.font, scale: .small)
		self.backgroundColor = backgroundColor
	}
}

@MainActor
final class UIKitWatchProgressBar: UIView {
	static let height: CGFloat = 3

	static func fraction(_ value: Double?) -> Double? {
		guard let value, value.isFinite, value > 0 else { return nil }
		return min(1, value)
	}

	static func spokenProgress(_ value: Double?) -> String? {
		guard let fraction = fraction(value) else { return nil }
		if fraction == 1 { return String(localized: "Watched") }
		let percent = min(99, max(1, Int(fraction * 100)))
		return String(format: String(localized: "Watched %@"), "\(percent)%")
	}

	private let trackLayer = CALayer()
	private let fillLayer = CALayer()
	private var progress: Double = 0
	private var lastFillColor: CGColor?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		clipsToBounds = false
		backgroundColor = .clear
		trackLayer.backgroundColor = UIColor.white.withAlphaComponent(0.30).cgColor
		trackLayer.cornerRadius = Self.height * 0.5
		fillLayer.cornerRadius = Self.height * 0.5
		layer.addSublayer(trackLayer)
		layer.addSublayer(fillLayer)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
			self.updateFillColor()
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func updateFillColor() {
		let cgColor = UIColor.biliAccent.resolvedColor(with: traitCollection).cgColor
		guard lastFillColor != cgColor else { return }
		lastFillColor = cgColor
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		fillLayer.backgroundColor = cgColor
		CATransaction.commit()
	}

	func configure(progress: Double?) {
		guard let progress = Self.fraction(progress) else {
			isHidden = true
			self.progress = 0
			return
		}
		isHidden = false
		updateFillColor()
		guard abs(self.progress - progress) > 0.0005 else { return }
		self.progress = progress
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let inset = min(3, bounds.width * 0.04)
		let trackWidth = max(0, bounds.width - inset * 2)
		let trackFrame = CGRect(x: inset, y: 0, width: trackWidth, height: bounds.height)
		let fillFrame = CGRect(x: inset, y: 0, width: trackWidth * progress, height: bounds.height)
		guard trackLayer.frame != trackFrame || fillLayer.frame != fillFrame else { return }
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		trackLayer.frame = trackFrame
		fillLayer.frame = fillFrame
		CATransaction.commit()
	}
}

@MainActor
enum ProfileBadge {
	static func membership(_ title: String, traits: UITraitCollection) -> NSAttributedString {
		let font = UIKitFeedFont.font(for: .cardMeta, weight: .semibold, traitCollection: traits)
		let tint = UIColor.biliAccent
		let result = NSMutableAttributedString()
		if let crown = UIImage(systemName: "crown.fill", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)) {
			let attachment = NSTextAttachment(image: crown.withTintColor(tint, renderingMode: .alwaysOriginal))
			result.append(NSAttributedString(attachment: attachment))
			result.append(NSAttributedString(string: " "))
		}
		result.append(NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: tint]))
		return result
	}
}

enum RatingBadge {
	static func text(_ score: Double) -> String? {
		guard score.isFinite, score > 0 else { return nil }
		return String(format: "%.1f", score)
	}

	@MainActor static func configure(star: UIImageView, label: UILabel, traits: UITraitCollection) {
		let font = UIKitFeedFont.font(for: .rowMeta, weight: .semibold, monospacedDigit: true, traitCollection: traits)
		label.font = font
		label.textColor = .systemOrange
		star.tintColor = .systemOrange
		star.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font, scale: .small)
		star.isAccessibilityElement = false
	}
}

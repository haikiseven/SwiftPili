import UIKit

@MainActor
struct UIKitUserSpaceBioModel: Equatable {
	let isPlaceholder: Bool
	let sign: String?
	let isExpanded: Bool
	let horizontalInset: CGFloat
	var isBanned = false
	var notice: String? = nil
}

@MainActor
struct UIKitUserSpaceMetadataModel: Equatable {
	let mid: Int
	let summary: String
	let horizontalInset: CGFloat
	var membership: String? = nil
}

@MainActor
final class UIKitUserSpaceBioCell: UICollectionViewCell {
	static let reuseIdentifier = "UIKitUserSpaceBioCell"

	private let stack = UIStackView()
	private let signLabel = UILabel()
	private let statusLabel = UILabel()
	private let toggleRow = UIStackView()
	private let toggleButton = UIButton(type: .custom)
	private let toggleTitleLabel = UILabel()
	private let toggleChevronView = UIImageView()
	private let placeholderRow = UIStackView()

	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!
	private var onToggle: (() -> Void)?
	private var currentModel: UIKitUserSpaceBioModel?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		signLabel.textColor = .secondaryLabel
		signLabel.numberOfLines = 2
		signLabel.lineBreakMode = .byTruncatingTail
		signLabel.contentMode = .topLeft
		signLabel.adjustsFontForContentSizeCategory = true

		statusLabel.numberOfLines = 0
		statusLabel.adjustsFontForContentSizeCategory = true

		toggleTitleLabel.numberOfLines = 0
		toggleTitleLabel.adjustsFontForContentSizeCategory = true
		toggleTitleLabel.isUserInteractionEnabled = false

		toggleChevronView.image = UIImage(
			systemName: "chevron.down",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)
				.applying(UIImage.SymbolConfiguration(weight: .semibold))
		)
		toggleChevronView.contentMode = .scaleAspectFit
		toggleChevronView.isUserInteractionEnabled = false

		let inner = UIStackView(arrangedSubviews: [toggleTitleLabel, toggleChevronView])
		inner.axis = .horizontal
		inner.alignment = .center
		inner.spacing = AppSpacing.xs
		inner.isUserInteractionEnabled = false
		inner.translatesAutoresizingMaskIntoConstraints = false

		toggleButton.addSubview(inner)
		toggleButton.addTarget(self, action: #selector(handleToggle), for: .touchUpInside)
		toggleButton.translatesAutoresizingMaskIntoConstraints = false
		let minimumHeight = toggleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		minimumHeight.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			minimumHeight,
			inner.leadingAnchor.constraint(equalTo: toggleButton.leadingAnchor),
			inner.trailingAnchor.constraint(equalTo: toggleButton.trailingAnchor),
			inner.topAnchor.constraint(equalTo: toggleButton.topAnchor, constant: 2),
			inner.bottomAnchor.constraint(equalTo: toggleButton.bottomAnchor, constant: -2),
		])

		let spacer = UIView()
		spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		toggleRow.axis = .horizontal
		toggleRow.alignment = .center
		toggleRow.addArrangedSubview(toggleButton)
		toggleRow.addArrangedSubview(spacer)

		let bar = UIView()
		bar.backgroundColor = .tertiarySystemFill
		bar.layer.cornerRadius = 6
		bar.layer.cornerCurve = .continuous
		bar.translatesAutoresizingMaskIntoConstraints = false
		placeholderRow.axis = .horizontal
		placeholderRow.addArrangedSubview(bar)
		placeholderRow.addArrangedSubview(UIView())
		let preferredWidth = bar.widthAnchor.constraint(equalToConstant: 210)
		preferredWidth.priority = .defaultHigh
		let barHeight = bar.heightAnchor.constraint(equalToConstant: 14)
		barHeight.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			barHeight,
			preferredWidth,
			bar.widthAnchor.constraint(lessThanOrEqualTo: placeholderRow.widthAnchor),
		])
		placeholderRow.isHidden = true

		stack.axis = .vertical
		stack.alignment = .fill
		stack.spacing = AppSpacing.xs
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.addArrangedSubview(statusLabel)
		stack.addArrangedSubview(signLabel)
		stack.addArrangedSubview(toggleRow)
		stack.addArrangedSubview(placeholderRow)
		contentView.addSubview(stack)

		leadingConstraint = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
		trailingConstraint = stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
		let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
		bottom.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: contentView.topAnchor),
			bottom,
			leadingConstraint,
			trailingConstraint,
		])

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitUserSpaceBioCell, _) in
			if let model = self.currentModel, let onToggle = self.onToggle {
				self.configure(model: model, animated: false, onToggle: onToggle)
			}
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		UIView.performWithoutAnimation {
			super.layoutSubviews()
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onToggle = nil
		currentModel = nil
		toggleChevronView.layer.removeAllAnimations()
		toggleChevronView.transform = .identity
	}

	func configure(model: UIKitUserSpaceBioModel, animated: Bool = false, onToggle: @escaping () -> Void) {
		let prevExpanded = currentModel?.isExpanded
		currentModel = model
		self.onToggle = onToggle

		leadingConstraint.constant = model.horizontalInset
		trailingConstraint.constant = -model.horizontalInset

		let traits = traitCollection
		let accent = UIColor.biliAccent
		signLabel.font = UIKitFeedFont.font(for: .rowMeta, traitCollection: traits)
		toggleTitleLabel.font = UIKitFeedFont.font(for: .cardMeta, weight: .medium, traitCollection: traits)
		toggleTitleLabel.textColor = accent
		toggleChevronView.tintColor = accent

		if model.isPlaceholder {
			signLabel.isHidden = true
			statusLabel.isHidden = true
			toggleRow.isHidden = true
			placeholderRow.isHidden = false
			return
		}

		placeholderRow.isHidden = true
		let font = UIKitFeedFont.font(for: .rowMeta, weight: .semibold, traitCollection: traits)
		let parts: [(String, UIColor)] = (model.isBanned ? [(String(localized: "Account banned"), .systemRed)] : [])
			+ (model.notice.map { [($0, .systemOrange)] } ?? [])
		statusLabel.isHidden = parts.isEmpty
		let status = NSMutableAttributedString()
		for (text, color) in parts {
			if status.length > 0 { status.append(NSAttributedString(string: "  ")) }
			status.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
		}
		statusLabel.attributedText = status
		let hasSign = model.sign.map { !$0.isEmpty } ?? false
		signLabel.isHidden = !hasSign
		signLabel.text = model.sign
		toggleRow.isHidden = false
		applyExpanded(model.isExpanded, animated: animated && prevExpanded != nil && prevExpanded != model.isExpanded)
	}

	func setExpanded(_ expanded: Bool, animated: Bool) {
		if let model = currentModel {
			currentModel = UIKitUserSpaceBioModel(
				isPlaceholder: model.isPlaceholder,
				sign: model.sign,
				isExpanded: expanded,
				horizontalInset: model.horizontalInset,
				isBanned: model.isBanned,
				notice: model.notice
			)
		}
		applyExpanded(expanded, animated: animated)
	}

	private func applyExpanded(_ expanded: Bool, animated: Bool) {
		signLabel.numberOfLines = expanded ? 0 : 2
		toggleTitleLabel.text = expanded ? String(localized: "Show Less") : String(localized: "Show More")
		toggleButton.accessibilityLabel = toggleTitleLabel.text
		let target = expanded ? CGAffineTransform(rotationAngle: .pi) : .identity
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(
				withDuration: 0.20,
				delay: 0,
				usingSpringWithDamping: 0.86,
				initialSpringVelocity: 0,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.toggleChevronView.transform = target
			}
		} else {
			toggleChevronView.transform = target
		}
	}

	@objc private func handleToggle() {
		onToggle?()
	}
}

@MainActor
final class UIKitUserSpaceMetadataCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
	static let reuseIdentifier = "UIKitUserSpaceMetadataCell"

	private let label = UILabel()
	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!
	private var currentModel: UIKitUserSpaceMetadataModel?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		label.textColor = .secondaryLabel
		label.numberOfLines = 0
		label.contentMode = .topLeft
		label.adjustsFontForContentSizeCategory = true
		label.isUserInteractionEnabled = true
		label.addInteraction(UIContextMenuInteraction(delegate: self))
		label.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(label)

		leadingConstraint = label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
		trailingConstraint = label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
		let bottom = label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
		bottom.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
			bottom,
			leadingConstraint,
			trailingConstraint,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(model: UIKitUserSpaceMetadataModel) {
		currentModel = model
		leadingConstraint.constant = model.horizontalInset
		trailingConstraint.constant = -model.horizontalInset
		label.font = UIKitFeedFont.font(for: .cardMeta, monospacedDigit: true, traitCollection: traitCollection)
		let text = NSMutableAttributedString(string: model.summary)
		if let membership = model.membership {
			text.append(NSAttributedString(string: "  "))
			text.append(ProfileBadge.membership(membership, traits: traitCollection))
		}
		label.attributedText = text
		label.accessibilityLabel = [model.summary, model.membership].compactMap { $0 }.joined(separator: ", ")
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let mid = currentModel?.mid else { return nil }
		let uid = String(mid)
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
			UIMenu(children: [
				UIAction(title: String(localized: "Copy UID"), image: UIImage(systemName: "doc.on.doc")) { _ in
					UIPasteboard.general.string = uid
				}
			])
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: label)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: label)
	}
}

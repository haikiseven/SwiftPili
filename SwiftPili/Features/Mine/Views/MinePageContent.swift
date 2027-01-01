import UIKit

extension UITableViewCell {
	func installMineContent(_ child: UIView) {
		child.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(child)
		let guide = contentView.layoutMarginsGuide
		let bottom = child.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
		bottom.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			child.topAnchor.constraint(equalTo: guide.topAnchor), bottom,
			child.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			child.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
		])
	}
}

@MainActor
enum MinePageContent {
	static func profile(_ user: UserInfo, stats counts: UserStatResult?, traits: UITraitCollection,
						edit: UIButton?, open: @escaping () -> Void, navigate: @escaping (Route) -> Void) -> UIView {
		let accessible = traits.preferredContentSizeCategory.isAccessibilityCategory
		let avatar = UIKitMessageAvatarView(size: 72)
		avatar.configure(urlString: user.face, onTap: nil)
		let name = label(user.name, style: .title2)
		name.numberOfLines = 2
		name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		name.font = UIKitFeedFont.systemFont(textStyle: .title2, weight: .bold, traitCollection: traits)
		let summary = UIStackView(arrangedSubviews: [name])
		summary.axis = .vertical
		summary.spacing = AppSpacing.tight
		summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let badges = UIStackView()
		badges.axis = accessible ? .vertical : .horizontal
		badges.spacing = 6
		if let level = user.level {
			let levelLabel = label("LV\(level)", style: .caption1, tint: .secondaryLabel)
			levelLabel.font = UIKitFeedFont.font(for: .cardMeta, weight: .bold, monospacedDigit: true, traitCollection: traits)
			badges.addArrangedSubview(levelLabel)
		}
		if user.vip?.status == 1, let vip = user.vip?.label?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !vip.isEmpty {
			let membership = UILabel()
			membership.adjustsFontForContentSizeCategory = true
			membership.attributedText = ProfileBadge.membership(vip, traits: traits)
			membership.accessibilityLabel = vip
			badges.addArrangedSubview(membership)
		}
		if let coins = user.coins {
			let amount = String(format: coins.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", coins)
			let balance = label(amount, style: .caption1, tint: .secondaryLabel, symbol: "b.circle")
			balance.font = UIKitFeedFont.font(for: .cardMeta, monospacedDigit: true, traitCollection: traits)
			badges.addArrangedSubview(balance)
		}
		if !badges.arrangedSubviews.isEmpty {
			if !accessible { badges.addArrangedSubview(UIView()) }
			summary.addArrangedSubview(badges)
		}
		if let sign = user.sign?.trimmingCharacters(in: .whitespacesAndNewlines), !sign.isEmpty {
			let text = label(sign, style: .footnote, tint: .secondaryLabel)
			text.numberOfLines = 2
			summary.addArrangedSubview(text)
		}
		let row = UIStackView(arrangedSubviews: [avatar, summary])
		row.axis = accessible ? .vertical : .horizontal
		row.alignment = accessible ? .leading : .center
		row.spacing = AppSpacing.l
		row.isUserInteractionEnabled = false
		row.translatesAutoresizingMaskIntoConstraints = false
		let identity = UIControl()
		identity.addSubview(row)
		identity.isAccessibilityElement = true
		identity.accessibilityTraits = .button
		identity.accessibilityLabel = user.name
		let details = badges.arrangedSubviews.compactMap { ($0 as? UILabel)?.text }
		identity.accessibilityValue = (details + [user.sign ?? ""]).filter { !$0.isEmpty }.joined(separator: ", ")
		identity.accessibilityHint = String(localized: "View Personal Space")
		identity.addAction(UIAction { _ in open() }, for: .touchUpInside)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: identity.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: identity.trailingAnchor),
			row.topAnchor.constraint(equalTo: identity.topAnchor),
			row.bottomAnchor.constraint(equalTo: identity.bottomAnchor),
		])
		let top = UIStackView(arrangedSubviews: [identity])
		top.alignment = .center
		top.spacing = AppSpacing.s
		if let edit {
			edit.widthAnchor.constraint(equalToConstant: 44).isActive = true
			edit.heightAnchor.constraint(equalToConstant: 44).isActive = true
			top.addArrangedSubview(edit)
		}
		let content = UIStackView(arrangedSubviews: [top, stats(counts, navigate: navigate)])
		content.axis = .vertical
		content.spacing = AppSpacing.l
		content.isLayoutMarginsRelativeArrangement = true
		content.directionalLayoutMargins = .init(top: AppSpacing.s, leading: 0, bottom: AppSpacing.xs, trailing: 0)
		return content
	}

	static func label(_ text: String, style: UIFont.TextStyle, tint: UIColor = .label, symbol: String? = nil) -> UILabel {
		let label = UILabel()
		label.font = .preferredFont(forTextStyle: style)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = tint
		if let symbol, let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: style)) {
			let title = NSMutableAttributedString(attachment: NSTextAttachment(image: icon.withTintColor(tint, renderingMode: .alwaysOriginal)))
			title.append(NSAttributedString(string: " " + text))
			label.attributedText = title
			label.accessibilityLabel = text
		} else { label.text = text }
		return label
	}

	static func stats(_ stats: UserStatResult?, navigate: @escaping (Route) -> Void) -> UIView {
		let entries: [(String, Int?, Route?)] = [
			(String(localized: "Following"), stats?.following, .following(mid: nil)),
			(String(localized: "Followers"), stats?.follower, .followers(mid: nil)),
			(String(localized: "Moments"), stats?.dynamicCount, nil),
		]
		let stack = UIStackView()
		stack.distribution = .fillEqually
		for (name, count, route) in entries {
			let value = label(FormatUtils.viewCount(count ?? 0), style: .headline)
			let caption = label(name, style: .caption1, tint: .secondaryLabel)
			caption.numberOfLines = 2
			caption.textAlignment = .center
			let column = UIStackView(arrangedSubviews: [value, caption])
			column.axis = .vertical
			column.alignment = .center
			column.spacing = 3
			if let route {
				let control = UIControl()
				control.addAction(UIAction { _ in navigate(route) }, for: .touchUpInside)
				control.isAccessibilityElement = true
				control.accessibilityLabel = name
				control.accessibilityValue = value.text
				control.accessibilityTraits = .button
				column.isUserInteractionEnabled = false
				column.translatesAutoresizingMaskIntoConstraints = false
				control.addSubview(column)
				NSLayoutConstraint.activate([
					column.leadingAnchor.constraint(equalTo: control.leadingAnchor), column.trailingAnchor.constraint(equalTo: control.trailingAnchor),
					column.centerYAnchor.constraint(equalTo: control.centerYAnchor), column.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor),
					control.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
				])
				stack.addArrangedSubview(control)
			} else { stack.addArrangedSubview(column) }
		}
		stack.alignment = .center
		return stack
	}

	static func shortcuts(_ navigate: @escaping (Route) -> Void) -> UIView {
		let stack = UIStackView()
		stack.distribution = .fillEqually
		stack.spacing = AppSpacing.xs
		for item in MineQuickAccessItem.allCases {
			let button = MineShortcutButton(item: item)
			button.addAction(UIAction { _ in navigate(item.route) }, for: .touchUpInside)
			button.accessibilityLabel = item.title
			stack.addArrangedSubview(button)
		}
		return stack
	}
}

/// Reusable shortcuts grid cell so the 5 quick-access buttons are built once instead of on every reload.
@MainActor
final class MineShortcutsGridCell: UITableViewCell {
	private var onNavigate: ((Route) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		accessoryType = .none
		selectionStyle = .none
		preservesSuperviewLayoutMargins = false
		directionalLayoutMargins.leading = AppSpacing.s
		directionalLayoutMargins.trailing = AppSpacing.s
		let stack = UIStackView()
		stack.distribution = .fillEqually
		stack.spacing = AppSpacing.xs
		for item in MineQuickAccessItem.allCases {
			let button = MineShortcutButton(item: item)
			button.addAction(UIAction { [weak self] _ in self?.onNavigate?(item.route) }, for: .touchUpInside)
			button.accessibilityLabel = item.title
			stack.addArrangedSubview(button)
		}
		installMineContent(stack)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(onNavigate: @escaping (Route) -> Void) {
		self.onNavigate = onNavigate
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onNavigate = nil
	}
}

/// Reusable profile header cell that updates labels and avatar in place instead of rebuilding the view tree.
@MainActor
final class MineProfileCell: UITableViewCell {
	enum State: Equatable {
		case user(
			mid: Int, name: String, face: String, level: Int?,
			vipText: String?, coins: Double?, sign: String?,
			following: Int?, follower: Int?, dynamicCount: Int?,
			showsEdit: Bool, accessible: Bool
		)
		case loading
		case retry
	}

	private let avatar = UIKitMessageAvatarView(size: 72)
	private let nameLabel = UILabel()
	private let levelLabel = UILabel()
	private let vipLabel = UILabel()
	private let coinsLabel = UILabel()
	private let badgesSpacer = UIView()
	private let badgesStack = UIStackView()
	private let signLabel = UILabel()
	private let summaryStack = UIStackView()
	private let identityRow = UIStackView()
	private let identityControl = UIControl()
	private let editButton = UIButton(type: .system)
	private let topStack = UIStackView()
	private lazy var identityHeight = topStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 72)
	private let statsStack = UIStackView()
	private var statValueLabels: [UILabel] = []
	private var statControls: [UIControl?] = []
	private let profileContainer = UIStackView()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let retryRow = UIStackView()
	private let retryIcon = UIImageView(image: UIImage(systemName: "arrow.clockwise"))
	private let retryLabel = UILabel()

	private struct TraitKey: Equatable {
		let contentSizeCategory: UIContentSizeCategory
		let horizontalSizeClass: UIUserInterfaceSizeClass
		let verticalSizeClass: UIUserInterfaceSizeClass
		let userInterfaceStyle: UIUserInterfaceStyle
		let legibilityWeight: UILegibilityWeight
	}

	private var appliedState: State?
	private var appliedTraits: TraitKey?
	private var onOpen: (() -> Void)?
	private var onEdit: (() -> Void)?
	private var onNavigate: ((Route) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		setupViews()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setupViews() {
		nameLabel.numberOfLines = 2
		nameLabel.textColor = .label
		nameLabel.adjustsFontForContentSizeCategory = true
		nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		levelLabel.textColor = .secondaryLabel
		levelLabel.adjustsFontForContentSizeCategory = true

		vipLabel.adjustsFontForContentSizeCategory = true

		coinsLabel.textColor = .secondaryLabel
		coinsLabel.adjustsFontForContentSizeCategory = true

		badgesStack.spacing = 6
		badgesStack.addArrangedSubview(levelLabel)
		badgesStack.addArrangedSubview(vipLabel)
		badgesStack.addArrangedSubview(coinsLabel)
		badgesStack.addArrangedSubview(badgesSpacer)

		signLabel.textColor = .secondaryLabel
		signLabel.numberOfLines = 2
		signLabel.adjustsFontForContentSizeCategory = true

		summaryStack.axis = .vertical
		summaryStack.spacing = AppSpacing.tight
		summaryStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		summaryStack.addArrangedSubview(nameLabel)
		summaryStack.addArrangedSubview(badgesStack)
		summaryStack.addArrangedSubview(signLabel)

		identityRow.spacing = AppSpacing.l
		identityRow.isUserInteractionEnabled = false
		identityRow.translatesAutoresizingMaskIntoConstraints = false
		identityRow.addArrangedSubview(avatar)
		identityRow.addArrangedSubview(summaryStack)

		identityControl.addSubview(identityRow)
		identityControl.isAccessibilityElement = true
		identityControl.accessibilityTraits = .button
		identityControl.accessibilityHint = String(localized: "View Personal Space")
		identityControl.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
		NSLayoutConstraint.activate([
			identityRow.leadingAnchor.constraint(equalTo: identityControl.leadingAnchor),
			identityRow.trailingAnchor.constraint(equalTo: identityControl.trailingAnchor),
			identityRow.topAnchor.constraint(equalTo: identityControl.topAnchor),
			identityRow.bottomAnchor.constraint(equalTo: identityControl.bottomAnchor),
		])

		editButton.setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
		editButton.accessibilityLabel = String(localized: "Edit Profile")
		editButton.addAction(UIAction { [weak self] _ in self?.onEdit?() }, for: .touchUpInside)
		editButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
		editButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

		identityHeight.priority = .init(998)
		identityHeight.isActive = true
		topStack.alignment = .center
		topStack.spacing = AppSpacing.s
		topStack.addArrangedSubview(identityControl)
		topStack.addArrangedSubview(editButton)

		statsStack.distribution = .fillEqually
		statsStack.alignment = .center
		let statSpecs: [(String, Route?)] = [
			(String(localized: "Following"), .following(mid: nil)),
			(String(localized: "Followers"), .followers(mid: nil)),
			(String(localized: "Moments"), nil),
		]
		for (captionText, route) in statSpecs {
			let valueLabel = MinePageContent.label("0", style: .headline)
			let captionLabel = MinePageContent.label(captionText, style: .caption1, tint: .secondaryLabel)
			captionLabel.numberOfLines = 2
			captionLabel.textAlignment = .center
			let column = UIStackView(arrangedSubviews: [valueLabel, captionLabel])
			column.axis = .vertical
			column.alignment = .center
			column.spacing = 3
			statValueLabels.append(valueLabel)
			if let route {
				let control = UIControl()
				control.addAction(UIAction { [weak self] _ in self?.onNavigate?(route) }, for: .touchUpInside)
				control.isAccessibilityElement = true
				control.accessibilityLabel = captionText
				control.accessibilityTraits = .button
				column.isUserInteractionEnabled = false
				column.translatesAutoresizingMaskIntoConstraints = false
				control.addSubview(column)
				NSLayoutConstraint.activate([
					column.leadingAnchor.constraint(equalTo: control.leadingAnchor),
					column.trailingAnchor.constraint(equalTo: control.trailingAnchor),
					column.centerYAnchor.constraint(equalTo: control.centerYAnchor),
					column.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor),
					control.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
				])
				statsStack.addArrangedSubview(control)
				statControls.append(control)
			} else {
				statsStack.addArrangedSubview(column)
				statControls.append(nil)
			}
		}

		profileContainer.axis = .vertical
		profileContainer.spacing = AppSpacing.l
		profileContainer.isLayoutMarginsRelativeArrangement = true
		profileContainer.directionalLayoutMargins = .init(top: AppSpacing.s, leading: 0, bottom: AppSpacing.xs, trailing: 0)
		profileContainer.addArrangedSubview(topStack)
		profileContainer.addArrangedSubview(statsStack)

		spinner.accessibilityLabel = String(localized: "Loading profile")
		spinner.hidesWhenStopped = true

		retryIcon.tintColor = .biliAccent
		retryIcon.contentMode = .scaleAspectFit
		retryIcon.setContentHuggingPriority(.required, for: .horizontal)
		retryLabel.text = String(localized: "Retry")
		retryLabel.font = .preferredFont(forTextStyle: .body)
		retryLabel.adjustsFontForContentSizeCategory = true
		retryRow.axis = .horizontal
		retryRow.alignment = .center
		retryRow.spacing = 12
		retryRow.addArrangedSubview(retryIcon)
		retryRow.addArrangedSubview(retryLabel)

		let root = UIStackView(arrangedSubviews: [profileContainer, retryRow])
		root.axis = .vertical
		installMineContent(root)
		spinner.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(spinner)
		NSLayoutConstraint.activate([
			spinner.centerXAnchor.constraint(equalTo: root.centerXAnchor),
			spinner.centerYAnchor.constraint(equalTo: root.centerYAnchor),
		])
	}

	func configure(
		state: State,
		traits: UITraitCollection,
		onOpen: @escaping () -> Void,
		onEdit: @escaping () -> Void,
		onNavigate: @escaping (Route) -> Void
	) {
		self.onOpen = onOpen
		self.onEdit = onEdit
		self.onNavigate = onNavigate
		let traitKey = TraitKey(
			contentSizeCategory: traits.preferredContentSizeCategory,
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass,
			userInterfaceStyle: traits.userInterfaceStyle,
			legibilityWeight: traits.legibilityWeight
		)
		guard appliedState != state || appliedTraits != traitKey else { return }
		if appliedTraits != traitKey {
			let name = UIKitFeedFont.systemFont(textStyle: .title2, weight: .bold, traitCollection: traits)
			let badge = UIKitFeedFont.font(for: .cardMeta, weight: .bold, monospacedDigit: true, traitCollection: traits)
			let sign = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .regular, traitCollection: traits)
			let text = ceil(name.lineHeight) + ceil(badge.lineHeight) + ceil(sign.lineHeight * 2) + 2 * summaryStack.spacing
			identityHeight.constant = traits.preferredContentSizeCategory.isAccessibilityCategory
				? 72 + identityRow.spacing + text : max(72, text)
		}
		appliedState = state
		appliedTraits = traitKey

		let loading = state == .loading
		profileContainer.alpha = loading ? 0 : 1
		profileContainer.accessibilityElementsHidden = loading
		profileContainer.isUserInteractionEnabled = !loading
		switch state {
		case let .user(_, name, face, level, vipText, coins, sign, following, follower, dynamicCount, showsEdit, accessible):
			accessoryType = .none
			selectionStyle = .none
			isAccessibilityElement = false
			profileContainer.isHidden = false
			spinner.stopAnimating()
			spinner.isHidden = true
			retryRow.isHidden = true

			avatar.configure(urlString: face, onTap: nil)
			nameLabel.text = name
			nameLabel.font = UIKitFeedFont.systemFont(textStyle: .title2, weight: .bold, traitCollection: traits)
			badgesStack.axis = accessible ? .vertical : .horizontal
			badgesSpacer.isHidden = accessible
			identityRow.axis = accessible ? .vertical : .horizontal
			identityRow.alignment = accessible ? .leading : .center

			if let level {
				levelLabel.isHidden = false
				levelLabel.text = "LV\(level)"
				levelLabel.font = UIKitFeedFont.font(for: .cardMeta, weight: .bold, monospacedDigit: true, traitCollection: traits)
			} else {
				levelLabel.isHidden = true
			}

			if let vipText, !vipText.isEmpty {
				vipLabel.isHidden = false
				vipLabel.attributedText = ProfileBadge.membership(vipText, traits: traits)
				vipLabel.accessibilityLabel = vipText
			} else {
				vipLabel.isHidden = true
			}

			if let coins {
				coinsLabel.isHidden = false
				let amount = String(format: coins.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", coins)
				let font = UIKitFeedFont.font(for: .cardMeta, monospacedDigit: true, traitCollection: traits)
				if let icon = UIImage(systemName: "b.circle", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)) {
					let attributed = NSMutableAttributedString(attachment: NSTextAttachment(image: icon.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)))
					attributed.append(NSAttributedString(string: " " + amount, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
					coinsLabel.attributedText = attributed
				} else {
					coinsLabel.font = font
					coinsLabel.text = amount
				}
				coinsLabel.accessibilityLabel = amount
			} else {
				coinsLabel.isHidden = true
			}

			badgesStack.isHidden = levelLabel.isHidden && vipLabel.isHidden && coinsLabel.isHidden

			if let sign, !sign.isEmpty {
				signLabel.isHidden = false
				signLabel.font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .regular, traitCollection: traits)
				signLabel.text = sign
			} else {
				signLabel.isHidden = true
			}

			editButton.isHidden = !showsEdit

			let counts = [following, follower, dynamicCount]
			for (idx, count) in counts.enumerated() {
				let formatted = FormatUtils.viewCount(count ?? 0)
				statValueLabels[idx].text = formatted
				statControls[idx]?.accessibilityValue = formatted
			}

			identityControl.accessibilityLabel = name
			let details = [
				levelLabel.isHidden ? "" : (levelLabel.text ?? ""),
				vipLabel.isHidden ? "" : (vipLabel.accessibilityLabel ?? ""),
				coinsLabel.isHidden ? "" : (coinsLabel.accessibilityLabel ?? ""),
				sign ?? "",
			].filter { !$0.isEmpty }
			identityControl.accessibilityValue = details.joined(separator: ", ")

		case .loading:
			accessoryType = .none
			selectionStyle = .none
			isAccessibilityElement = false
			profileContainer.isHidden = false
			retryRow.isHidden = true
			spinner.isHidden = false
			spinner.startAnimating()

		case .retry:
			accessoryType = .disclosureIndicator
			selectionStyle = .default
			isAccessibilityElement = false
			profileContainer.isHidden = true
			spinner.stopAnimating()
			spinner.isHidden = true
			retryRow.isHidden = false
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onOpen = nil
		onEdit = nil
		onNavigate = nil
	}
}

private final class MineShortcutButton: UIButton {
	init(item: MineQuickAccessItem) {
		super.init(frame: .zero)
		let icon = UIImageView(image: UIImage(systemName: item.icon, withConfiguration:
			UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
		icon.tintColor = item.tint
		icon.contentMode = .center
		icon.backgroundColor = item.tint.withAlphaComponent(0.13)
		icon.layer.cornerRadius = 11
		icon.layer.cornerCurve = .continuous
		icon.clipsToBounds = true
		let title = MinePageContent.label(item.title, style: .caption1)
		title.adjustsFontSizeToFitWidth = true
		title.minimumScaleFactor = 0.8
		title.textAlignment = .center
		title.numberOfLines = 2
		for view in [icon, title] {
			view.translatesAutoresizingMaskIntoConstraints = false
			view.isUserInteractionEnabled = false
			addSubview(view)
		}
		NSLayoutConstraint.activate([
			icon.widthAnchor.constraint(equalToConstant: 38),
			icon.heightAnchor.constraint(equalToConstant: 38),
			icon.topAnchor.constraint(equalTo: topAnchor),
			icon.centerXAnchor.constraint(equalTo: centerXAnchor),
			title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 6),
			title.centerXAnchor.constraint(equalTo: centerXAnchor),
			title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
			title.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
			heightAnchor.constraint(greaterThanOrEqualToConstant: 58),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var isHighlighted: Bool {
		didSet { alpha = isHighlighted ? 0.55 : 1 }
	}
}

final class MineHistoryCell: UITableViewCell {
	private(set) lazy var cover = UIKitCoverBoxView()
	private lazy var progress = UIKitWatchProgressBar()
	private lazy var duration = UIKitDurationBadge()
	private lazy var title = UILabel()
	private lazy var meta = UILabel()
	private var installed = false
	private var reservedHeight: NSLayoutConstraint?
	private lazy var height = cover.heightAnchor.constraint(equalToConstant: 63)

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
	}

	private func installContent() {
		installed = true
		reservedHeight?.isActive = false
		reservedHeight = nil
		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .cardBottom, showsBorder: true)
		for child in [progress, duration] {
			child.translatesAutoresizingMaskIntoConstraints = false
			cover.addSubview(child)
		}
		title.numberOfLines = 2
		title.textColor = .label
		title.adjustsFontForContentSizeCategory = true
		meta.numberOfLines = 2
		meta.textColor = .secondaryLabel
		meta.adjustsFontForContentSizeCategory = true
		applyFonts()
		let text = UIStackView(arrangedSubviews: [title, meta])
		text.axis = .vertical
		text.spacing = 6
		let stack = UIStackView(arrangedSubviews: [cover, text])
		stack.spacing = RowGeometry.coverToTextSpacing
		stack.alignment = .center
		installMineContent(stack)
		NSLayoutConstraint.activate([
			height, cover.widthAnchor.constraint(equalToConstant: 112),
			progress.leadingAnchor.constraint(equalTo: cover.leadingAnchor), progress.trailingAnchor.constraint(equalTo: cover.trailingAnchor),
			progress.bottomAnchor.constraint(equalTo: cover.bottomAnchor), progress.heightAnchor.constraint(equalToConstant: UIKitWatchProgressBar.height),
			duration.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -4),
			duration.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -4),
		])
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (cell: MineHistoryCell, _) in
			cell.applyFonts()
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func applyFonts() {
		title.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: traitCollection)
		meta.font = UIKitFeedFont.font(for: .libraryRowMeta, traitCollection: traitCollection)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		guard installed else { return }
		cover.resetCover()
		title.text = nil
		meta.text = nil
	}

	func configure(_ item: HistoryResult.HistoryItem?) {
		let presentation = CoverPresentationStore.shared.presentation
		let targetHeight = presentation.height(forWidth: 112)
		if !installed, item == nil {
			if reservedHeight == nil {
				let constraint = contentView.layoutMarginsGuide.heightAnchor.constraint(equalToConstant: targetHeight)
				constraint.priority = .init(999)
				constraint.isActive = true
				reservedHeight = constraint
			}
			reservedHeight?.constant = targetHeight
			accessibilityElementsHidden = true
			isUserInteractionEnabled = false
			return
		}
		if !installed { installContent() }
		applyFonts()
		if abs(height.constant - targetHeight) > 0.5 {
			height.constant = targetHeight
		}
		contentView.alpha = item == nil ? 0 : 1
		accessibilityElementsHidden = item == nil
		guard let item else {
			isUserInteractionEnabled = false
			accessibilityValue = nil
			title.text = nil
			meta.text = nil
			cover.resetCover()
			return
		}
		cover.setCover(request: UIKitCoverPipeline.request(sources: HistoryItemRouting.coverSources(for: item),
			drawnBox: CGSize(width: 112, height: targetHeight), presentation: presentation,
			scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)))
		duration.configure(duration: item.duration, traits: traitCollection)
		let fraction = item.duration > 0 && item.progress != 0
			? FormatUtils.historyProgressFraction(progress: item.progress, duration: item.duration) : nil
		progress.configure(progress: fraction)
		accessibilityValue = UIKitWatchProgressBar.spokenProgress(fraction)
		title.text = item.title
		meta.text = [item.attribution, item.viewAt > 0 ? FormatUtils.timeAgo(from: item.viewAt) : ""]
			.filter { !$0.isEmpty }.joined(separator: "  ")
		meta.isHidden = meta.text?.isEmpty == true
		isUserInteractionEnabled = HistoryItemRouting.destination(for: item) != nil
	}
}

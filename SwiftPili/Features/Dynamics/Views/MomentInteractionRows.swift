import UIKit

struct MomentParticipant: Hashable, Sendable {
	let mid: Int?
	let name: String?
	let face: String?

	var displayName: String { name ?? String(localized: "Unknown User") }

	@MainActor
	func profileAction(_ open: @escaping (Int, MomentParticipant) -> Void) -> UIAction? {
		guard let mid, mid > 0 else { return nil }
		return UIAction { _ in open(mid, self) }
	}
}

// These values are also the diffable content fingerprints. Keep actions out of equality.
struct MomentForwardRow: Identifiable, Hashable, Sendable {
	let id: String
	let user: MomentParticipant
	let pubTime: String
	private let text: [Piece]
	private let accentTheme: String?
	private let accentScope: AccentScope

	private struct Piece: Hashable, Sendable {
		let value: String
		let highlighted: Bool
	}

	@MainActor
	init(_ forward: DynamicForwardItem) {
		id = forward.idStr
		user = .init(mid: forward.user.numericMID, name: forward.user.name, face: forward.user.face)
		pubTime = forward.pubTime
		text = Self.pieces(rawText: forward.desc.text, nodes: forward.desc.richTextNodes)
		accentTheme = AccentStore.shared.theme?.rawValue
		accentScope = AccentStore.shared.scope
	}

	private static func pieces(rawText: String?, nodes: [DynamicRichContent.Node]?) -> [Piece] {
		let pieces = (nodes ?? []).compactMap { node -> Piece? in
			let value = DynamicRichContent.displayText(node)
			guard !value.isEmpty else { return nil }
			return Piece(value: value, highlighted: node.type == "RICH_TEXT_NODE_TYPE_AT"
				|| node.type == "RICH_TEXT_NODE_TYPE_TOPIC" || value.hasPrefix("@"))
		}
		if !pieces.isEmpty { return pieces }
		guard let trimmed = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return [] }
		return [Piece(value: trimmed, highlighted: false)]
	}

	@MainActor
	static func formattedForwardText(
		rawText: String?,
		nodes: [DynamicRichContent.Node]?
	) -> AttributedString? {
		formattedForwardText(pieces(rawText: rawText, nodes: nodes))
	}

	@MainActor
	private static func formattedForwardText(_ pieces: [Piece]) -> AttributedString? {
		guard !pieces.isEmpty else { return nil }
		var result = AttributedString()
		for piece in pieces {
			var run = AttributedString(piece.value)
			run.uiKit.foregroundColor = piece.highlighted ? UIColor.biliAccent : UIColor.label
			result.append(run)
		}
		return result
	}

	@MainActor
	var formattedBody: AttributedString? {
		Self.formattedForwardText(text)
	}

	@MainActor
	func makeView(actions: MomentDetailCollectionActions) -> UIView {
		let view = MomentForwardRowView()
		view.configure(self, actions: actions, first: true, last: true)
		return view
	}
}

@MainActor
final class MomentForwardRowView: UIView {
	private static let bodyParagraph: NSParagraphStyle = {
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineSpacing = 2.5
		return paragraph
	}()
	private static let avatarPlaceholder = UIImage(systemName: "person.crop.circle.fill")

	private let outerStack = UIStackView()
	private let rowStack = UIStackView()
	private let avatarButton = UIButton(type: .custom)
	private let avatarView = UIImageView()
	private let postButton = UIButton(type: .custom)
	private let nameLabel = UILabel()
	private let timeLabel = UILabel()
	private let chevronView = UIImageView()
	private let bodyLabel = UILabel()
	private let divider = UIView()
	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private var onOpenProfile: (() -> Void)?
	private var onOpenPost: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setup() {
		outerStack.translatesAutoresizingMaskIntoConstraints = false
		outerStack.axis = .vertical
		outerStack.isLayoutMarginsRelativeArrangement = true
		addSubview(outerStack)
		NSLayoutConstraint.activate([
			outerStack.topAnchor.constraint(equalTo: topAnchor),
			outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
			outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
			outerStack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		avatarView.translatesAutoresizingMaskIntoConstraints = false
		avatarView.layer.cornerRadius = 18
		avatarView.clipsToBounds = true
		avatarView.tintColor = .tertiaryLabel
		avatarView.isUserInteractionEnabled = false
		avatarButton.addSubview(avatarView)
		avatarButton.addAction(UIAction { [weak self] _ in self?.onOpenProfile?() }, for: .primaryActionTriggered)
		NSLayoutConstraint.activate([
			avatarView.widthAnchor.constraint(equalToConstant: 36),
			avatarView.heightAnchor.constraint(equalToConstant: 36),
			avatarView.leadingAnchor.constraint(equalTo: avatarButton.leadingAnchor),
			avatarView.trailingAnchor.constraint(equalTo: avatarButton.trailingAnchor),
			avatarView.topAnchor.constraint(equalTo: avatarButton.topAnchor),
			avatarView.bottomAnchor.constraint(equalTo: avatarButton.bottomAnchor),
		])

		nameLabel.adjustsFontForContentSizeCategory = true
		nameLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
		timeLabel.textColor = .tertiaryLabel
		timeLabel.adjustsFontForContentSizeCategory = true
		timeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		chevronView.image = UIImage(
			systemName: "chevron.forward",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)
		)
		chevronView.tintColor = .tertiaryLabel
		chevronView.setContentHuggingPriority(.required, for: .horizontal)
		chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

		let header = UIStackView(arrangedSubviews: [nameLabel, timeLabel, UIView(), chevronView])
		header.alignment = .center
		header.spacing = 6

		bodyLabel.font = .preferredFont(forTextStyle: .subheadline)
		bodyLabel.adjustsFontForContentSizeCategory = true
		bodyLabel.numberOfLines = 4

		let content = UIStackView(arrangedSubviews: [header, bodyLabel])
		content.axis = .vertical
		content.spacing = 5
		content.isUserInteractionEnabled = false
		content.translatesAutoresizingMaskIntoConstraints = false
		postButton.addSubview(content)
		postButton.addAction(UIAction { [weak self] _ in self?.onOpenPost?() }, for: .primaryActionTriggered)
		postButton.accessibilityHint = String(localized: "Open reposted dynamic")
		NSLayoutConstraint.activate([
			content.leadingAnchor.constraint(equalTo: postButton.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: postButton.trailingAnchor),
			content.topAnchor.constraint(equalTo: postButton.topAnchor),
			content.bottomAnchor.constraint(equalTo: postButton.bottomAnchor),
		])

		rowStack.alignment = .top
		rowStack.spacing = 10
		rowStack.isLayoutMarginsRelativeArrangement = true
		rowStack.directionalLayoutMargins = .init(top: 2, leading: 0, bottom: 2, trailing: 0)
		rowStack.addArrangedSubview(avatarButton)
		rowStack.addArrangedSubview(postButton)
		outerStack.addArrangedSubview(rowStack)

		divider.backgroundColor = .separator
		AppDivider.constraint(for: divider).isActive = true
		outerStack.setCustomSpacing(9, after: rowStack)
		outerStack.addArrangedSubview(divider)
	}

	func configure(_ row: MomentForwardRow, actions: MomentDetailCollectionActions, first: Bool, last: Bool) {
		outerStack.directionalLayoutMargins = .init(top: first ? 0 : 9, leading: 0, bottom: 0, trailing: 0)
		divider.isHidden = last

		if let mid = row.user.mid, mid > 0 {
			let participant = row.user
			onOpenProfile = { actions.onOpenParticipant(mid, participant) }
			avatarButton.isEnabled = true
			avatarButton.accessibilityLabel = row.user.displayName
		} else {
			onOpenProfile = nil
			avatarButton.isEnabled = false
			avatarButton.accessibilityLabel = nil
		}
		let postID = row.id
		onOpenPost = { actions.onOpenPost(postID) }

		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		let req = UIKitCoverPipeline.avatarRequest(urlString: row.user.face, pointSize: 36, scale: scale)
		UIKitCoverPipeline.apply(
			to: avatarView,
			request: req,
			activeRequest: &activeAvatarRequest,
			placeholderImage: Self.avatarPlaceholder
		)

		let traits = traitCollection
		nameLabel.text = row.user.displayName
		nameLabel.font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .semibold, traitCollection: traits)
		timeLabel.text = row.pubTime
		timeLabel.font = .preferredFont(forTextStyle: .caption1)
		timeLabel.isHidden = row.pubTime.isEmpty

		if let formatted = row.formattedBody {
			let attributed = NSMutableAttributedString(attributedString: NSAttributedString(formatted))
			attributed.addAttribute(.paragraphStyle, value: Self.bodyParagraph, range: NSRange(location: 0, length: attributed.length))
			bodyLabel.attributedText = attributed
		} else {
			bodyLabel.attributedText = nil
			bodyLabel.text = String(localized: "Repost")
			bodyLabel.textColor = .secondaryLabel
		}
		postButton.accessibilityLabel = [row.user.displayName, row.pubTime, bodyLabel.text ?? ""]
			.filter { !$0.isEmpty }.joined(separator: ", ")
	}
}

struct MomentReactionRow: Identifiable, Hashable, Sendable {
	let id: String
	let user: MomentParticipant
	let action: String?

	init(_ entry: MomentDetailViewModel.ReactionEntry) {
		id = entry.id
		user = .init(mid: entry.item.numericMID, name: entry.item.name, face: entry.item.face)
		action = entry.item.action
	}

	@MainActor
	func makeView(actions: MomentDetailCollectionActions) -> UIView {
		let view = MomentReactionRowView()
		view.configure(self, actions: actions, first: true, last: true)
		return view
	}
}

@MainActor
final class MomentReactionRowView: UIView {
	private static let avatarPlaceholder = UIImage(systemName: "person.crop.circle.fill")

	private let outerStack = UIStackView()
	private let tapButton = UIButton(type: .custom)
	private let avatarView = UIImageView()
	private let nameLabel = UILabel()
	private let badgeStack = UIStackView()
	private let badgeLabel = UILabel()
	private let divider = UIView()
	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private var onOpenProfile: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setup() {
		outerStack.translatesAutoresizingMaskIntoConstraints = false
		outerStack.axis = .vertical
		outerStack.isLayoutMarginsRelativeArrangement = true
		addSubview(outerStack)
		NSLayoutConstraint.activate([
			outerStack.topAnchor.constraint(equalTo: topAnchor),
			outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
			outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
			outerStack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		avatarView.translatesAutoresizingMaskIntoConstraints = false
		avatarView.layer.cornerRadius = 18
		avatarView.clipsToBounds = true
		avatarView.tintColor = .tertiaryLabel
		NSLayoutConstraint.activate([
			avatarView.widthAnchor.constraint(equalToConstant: 36),
			avatarView.heightAnchor.constraint(equalToConstant: 36),
		])

		nameLabel.adjustsFontForContentSizeCategory = true
		nameLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)

		badgeLabel.font = .preferredFont(forTextStyle: .caption1)
		badgeLabel.textColor = .secondaryLabel
		badgeLabel.adjustsFontForContentSizeCategory = true
		badgeStack.addArrangedSubview(badgeLabel)
		badgeStack.isLayoutMarginsRelativeArrangement = true
		badgeStack.directionalLayoutMargins = .init(top: 3, leading: 8, bottom: 3, trailing: 8)
		badgeStack.backgroundColor = .tertiarySystemFill

		let row = UIStackView(arrangedSubviews: [avatarView, nameLabel, UIView(), badgeStack])
		row.alignment = .center
		row.spacing = 10
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: 2, leading: 0, bottom: 2, trailing: 0)
		row.isUserInteractionEnabled = false
		row.translatesAutoresizingMaskIntoConstraints = false

		tapButton.addSubview(row)
		tapButton.addAction(UIAction { [weak self] _ in self?.onOpenProfile?() }, for: .primaryActionTriggered)
		NSLayoutConstraint.activate([
			row.leadingAnchor.constraint(equalTo: tapButton.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: tapButton.trailingAnchor),
			row.topAnchor.constraint(equalTo: tapButton.topAnchor),
			row.bottomAnchor.constraint(equalTo: tapButton.bottomAnchor),
		])
		outerStack.addArrangedSubview(tapButton)

		divider.backgroundColor = .separator
		AppDivider.constraint(for: divider).isActive = true
		outerStack.setCustomSpacing(9, after: tapButton)
		outerStack.addArrangedSubview(divider)
	}

	func configure(_ row: MomentReactionRow, actions: MomentDetailCollectionActions, first: Bool, last: Bool) {
		outerStack.directionalLayoutMargins = .init(top: first ? 0 : 9, leading: 0, bottom: 0, trailing: 0)
		divider.isHidden = last

		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		let req = UIKitCoverPipeline.avatarRequest(urlString: row.user.face, pointSize: 36, scale: scale)
		UIKitCoverPipeline.apply(
			to: avatarView,
			request: req,
			activeRequest: &activeAvatarRequest,
			placeholderImage: Self.avatarPlaceholder
		)

		nameLabel.text = row.user.displayName
		nameLabel.font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .medium, traitCollection: traitCollection)

		var label = row.user.displayName
		if let action = row.action, !action.isEmpty {
			badgeLabel.text = action
			badgeLabel.font = .preferredFont(forTextStyle: .caption1)
			badgeStack.layer.cornerRadius = ceil(badgeLabel.font.lineHeight / 2) + 3
			badgeStack.isHidden = false
			label += ", " + action
		} else {
			badgeStack.isHidden = true
		}

		if let mid = row.user.mid, mid > 0 {
			let participant = row.user
			onOpenProfile = { actions.onOpenParticipant(mid, participant) }
			tapButton.isEnabled = true
			tapButton.accessibilityLabel = label
		} else {
			onOpenProfile = nil
			tapButton.isEnabled = false
			tapButton.accessibilityLabel = label
		}
	}
}

@MainActor
enum MomentInteractionFeedback {
	static func state(_ feedback: MomentDetailSnapshotInput.StateFingerprint.Feedback, retry: @escaping () -> Void) -> UIView {
		switch feedback {
		case .loading:
			return loading(top: 60, bottom: 0)
		case .failure(let error):
			return unavailable(
				title: "Couldn't Load Moment", message: error, systemImage: "exclamationmark.triangle",
				padding: 24, bottom: 0, action: retry
			)
		}
	}

	static func banner() -> UIView {
		let icon = UIImageView(image: UIImage(systemName: "questionmark.bubble", withConfiguration:
			UIImage.SymbolConfiguration(textStyle: .footnote)))
		icon.tintColor = .secondaryLabel
		icon.adjustsImageSizeForAccessibilityContentSizeCategory = true
		icon.setContentHuggingPriority(.required, for: .horizontal)
		icon.setContentCompressionResistancePriority(.required, for: .horizontal)
		let text = UILabel()
		text.text = String(localized: "Other interactions are not shown in this likes list.")
		text.font = .preferredFont(forTextStyle: .footnote)
		text.textColor = .secondaryLabel
		text.numberOfLines = 0
		text.adjustsFontForContentSizeCategory = true
		let row = UIStackView(arrangedSubviews: [icon, text])
		row.spacing = 8
		row.alignment = .center
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
		return row
	}

	static func loading(top: CGFloat = 16, bottom: CGFloat = 16) -> UIView {
		let spinner = UIActivityIndicatorView(style: .medium)
		spinner.startAnimating()
		return padded(spinner, top: top, bottom: bottom)
	}

	static func button(_ title: LocalizedStringResource, padding: CGFloat = 14, action: @escaping () -> Void) -> UIView {
		var config = UIButton.Configuration.gray()
		config.cornerStyle = .capsule
		config.baseForegroundColor = .biliAccent
		let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: .current)
		config.attributedTitle = AttributedString(String(localized: title), attributes: AttributeContainer([.font: font]))
		let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
		return padded(button, top: padding, bottom: padding)
	}

	static func failure(_ message: String, retry: @escaping () -> Void) -> UIView {
		unavailable(title: "Couldn't Load", message: message, systemImage: "exclamationmark.bubble",
					padding: 8, smallButton: true, action: retry)
	}

	static func unavailable(
		title: LocalizedStringResource, message: String? = nil, systemImage: String,
		padding: CGFloat = 12, bottom: CGFloat? = nil, smallButton: Bool = false,
		actionTitle: LocalizedStringResource = "Retry", action: (() -> Void)? = nil
	) -> UIView {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		config.image = UIImage(systemName: systemImage)
		config.text = String(localized: title)
		config.textProperties.numberOfLines = 0
		config.secondaryText = message
		config.secondaryTextProperties.numberOfLines = 0
		if let action {
			config.button = .filled()
			config.button.cornerStyle = .capsule
			config.button.title = String(localized: actionTitle)
			config.button.baseBackgroundColor = .biliAccent
			if smallButton { config.button.buttonSize = .small }
			config.buttonProperties.primaryAction = UIAction { _ in action() }
		}
		return padded(UIContentUnavailableView(configuration: config), top: padding, bottom: bottom ?? padding, alignment: .fill)
	}

	private static func padded(_ view: UIView, top: CGFloat, bottom: CGFloat, alignment: UIStackView.Alignment = .center) -> UIView {
		let stack = UIStackView(arrangedSubviews: [view])
		stack.axis = .vertical
		stack.alignment = alignment
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .init(top: top, leading: 0, bottom: bottom, trailing: 0)
		return stack
	}
}

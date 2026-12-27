import Observation
import UIKit

@MainActor
private func heading(_ title: String, count: Int? = nil) -> UIStackView {
	let label = UILabel()
	label.text = title
	label.accessibilityTraits = .header
	label.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: label.traitCollection)
	let row = UIStackView(arrangedSubviews: [label])
	row.spacing = 6
	row.alignment = .center
	if let count {
		let value = UILabel()
		value.text = String(count)
		value.textColor = .secondaryLabel
		value.font = UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: label.traitCollection)
		row.addArrangedSubview(value)
	}
	let spacer = UIView()
	spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
	row.addArrangedSubview(spacer)
	return row
}

@MainActor
private func rail(_ items: [UIView], inset: CGFloat = 0) -> UIScrollView {
	let scroll = UIScrollView()
	scroll.showsHorizontalScrollIndicator = false
	scroll.scrollsToTop = false
	scroll.contentInsetAdjustmentBehavior = .never
	let stack = UIStackView(arrangedSubviews: items)
	stack.alignment = .center
	stack.spacing = 8
	stack.translatesAutoresizingMaskIntoConstraints = false
	scroll.addSubview(stack)
	let guide = scroll.contentLayoutGuide
	NSLayoutConstraint.activate([
		stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
		stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset),
		stack.topAnchor.constraint(equalTo: guide.topAnchor),
		stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
		stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
	])
	return scroll
}

@MainActor
class PortraitDetailsPageCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
	typealias Action = PortraitDetailsPageState.Action
	var send: ((Action) -> Void)?
	private var titleCopyText: String?
	private weak var titleCopyView: UIView?

	func install(_ view: UIView, inset: CGFloat = 16) {
		contentView.subviews.forEach { $0.removeFromSuperview() }
		view.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(view)
		NSLayoutConstraint.activate([
			view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
			view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
			view.topAnchor.constraint(equalTo: contentView.topAnchor),
			view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
		])
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		send = nil
		titleCopyText = nil
		titleCopyView = nil
	}

	func configureRelated(count: Int) { install(heading(String(localized: "Related"), count: count)) }

	func configureTitle(_ state: PortraitDetailsPageState, accent: UIColor) {
		let info = state.info
		let title = UILabel()
		title.numberOfLines = 0
		title.font = .preferredFont(forTextStyle: .headline)
		title.adjustsFontForContentSizeCategory = true
		title.textColor = .label
		title.text = info.title
		title.isUserInteractionEnabled = true
		title.addInteraction(UIContextMenuInteraction(delegate: self))
		titleCopyText = info.title
		titleCopyView = title
		let stats = UIStackView()
		stats.alignment = .center
		stats.spacing = 10
		func stat(_ text: String) {
			let label = UILabel()
			label.font = UIKitFeedFont.font(for: .screenStat, traitCollection: traitCollection)
			label.textColor = .secondaryLabel
			label.text = text
			stats.addArrangedSubview(label)
		}
		stat(String(localized: "\(FormatUtils.viewCount(info.stat.view)) plays"))
		stat(String(localized: "\(FormatUtils.viewCount(info.stat.danmaku)) danmaku"))
		if let online = state.online, !online.isEmpty {
			let dot = UIView()
			dot.backgroundColor = .systemGreen
			dot.layer.cornerRadius = 2.5
			dot.widthAnchor.constraint(equalToConstant: 5).isActive = true
			dot.heightAnchor.constraint(equalToConstant: 5).isActive = true
			stats.addArrangedSubview(dot)
			stats.setCustomSpacing(3, after: dot)
			stat(String(localized: "\(online) watching"))
		}
		stats.addArrangedSubview(UIView())
		stat(FormatUtils.timeAgo(from: info.pubdate))
		let root = UIStackView()
		root.axis = .vertical
		root.spacing = 10
		if let collection = state.collection {
			let line = VideoCollectionInlineButton()
			line.configure(collection, accent: accent)
			line.onTap = { [weak self] in self?.send?(.season) }
			root.addArrangedSubview(line)
			root.setCustomSpacing(6, after: line)
		}
		root.addArrangedSubview(title)
		root.addArrangedSubview(stats)
		var actions: [UIView] = []
		if let count = state.summaryCount {
			let summary = VideoSummaryCapsule(frame: .zero)
			summary.configure(sectionCount: count, accent: accent) { [weak self] in self?.send?(.summary) }
			actions.append(summary)
		}
		if !info.bvid.isEmpty { actions.append(copyButton(info.bvid, label: String(localized: "Copy BV ID"))) }
		if info.aid > 0 { actions.append(copyButton("av\(info.aid)", label: String(localized: "Copy AV ID"))) }
		if !actions.isEmpty { root.addArrangedSubview(rail(actions)) }
		install(root)
	}

	func copyButton(_ text: String, label: String, description: Bool = false) -> UIButton {
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .capsule
		config.background.backgroundColor = .tertiarySystemFill
		config.baseForegroundColor = .secondaryLabel
		config.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
		config.imagePlacement = description ? .leading : .trailing
		config.imagePadding = 4
		config.contentInsets = .init(top: 4, leading: 9, bottom: 4, trailing: 9)
		let font = description ? UIKitFeedFont.systemFont(textStyle: .caption, weight: .medium, traitCollection: traitCollection)
			: UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .medium)
		config.attributedTitle = AttributedString(description ? String(localized: "Copy") : text,
												  attributes: AttributeContainer([.font: font]))
		let button = UIButton(configuration: config)
		button.addAction(UIAction { [weak self] _ in
			self?.send?(description ? .copyDescription(text) : .copyID(text))
		}, for: .touchUpInside)
		button.accessibilityLabel = label
		if !description { button.accessibilityValue = text }
		return button
	}

	func configureCreator(_ state: PortraitDetailsPageState, accent: UIColor) {
		let owner = state.info.owner
		let avatar = PortraitAvatarImageView(frame: .zero)
		avatar.backgroundColor = .tertiarySystemFill
		avatar.tintColor = .secondaryLabel
		avatar.widthAnchor.constraint(equalToConstant: 38).isActive = true
		avatar.heightAnchor.constraint(equalToConstant: 38).isActive = true
		avatar.configure(url: owner.face, size: 38, scale: traitCollection.displayScale)
		let name = UILabel()
		name.font = UIKitFeedFont.font(for: .screenOwner, weight: .semibold, traitCollection: traitCollection)
		name.text = owner.name
		name.numberOfLines = 2
		name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let identity = UIStackView(arrangedSubviews: [avatar, name])
		identity.alignment = .center
		identity.spacing = 10
		let profile = VideoSummaryControl(frame: .zero)
		profile.install(identity)
		profile.accessibilityLabel = owner.name
		profile.isEnabled = owner.mid > 0
		profile.onTap = { [weak self] in self?.send?(.user(owner.mid)) }
		let row = UIStackView(arrangedSubviews: [profile, UIView()])
		row.alignment = .center
		row.spacing = 8
		row.backgroundColor = .tertiarySystemFill
		row.layer.cornerCurve = .continuous
		row.layer.cornerRadius = AppRadius.card
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
		if state.following != nil || state.showFollowPlaceholder {
			let following = state.following == true
			let placeholder = state.following == nil
			var config = FollowButtonStyle(following: following, traits: traitCollection, accent: accent).configuration
			if placeholder {
				config.background.backgroundColor = .tertiarySystemFill
				config.baseForegroundColor = .clear
			}
			let follow = ContentActionButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.send?(.follow) })
			follow.isEnabled = !placeholder && !state.followPending
			follow.accessibilityElementsHidden = placeholder
			follow.setContentCompressionResistancePriority(.required, for: .horizontal)
			row.addArrangedSubview(follow)
		}
		install(row)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let title = titleCopyText, !title.isEmpty, let sourceView = titleCopyView else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			UIMenu(children: TextCopyMenu.actions(
				text: title,
				sourceView: sourceView,
				onCopyAll: { self?.send?(.copyID($0)) }
			))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		guard let sourceView = titleCopyView else { return nil }
		return TextContextMenuPreview.makePreview(for: sourceView)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		guard let sourceView = titleCopyView else { return nil }
		return TextContextMenuPreview.makePreview(for: sourceView)
	}
}

@MainActor
final class PortraitDetailsPageDescriptionCell: PortraitDetailsPageCell, UITextViewDelegate {
	private let text = UITextView()

	func configure(desc: String, links: [String: URL], accent: UIColor) {
		let header = heading(String(localized: "Video Description"))
		header.addArrangedSubview(copyButton(desc, label: String(localized: "Copy Description"), description: true))
		if text.delegate == nil {
			text.delegate = self
			text.isEditable = false
			text.isScrollEnabled = false
			text.textContainerInset = .init(top: 12, left: 12, bottom: 12, right: 12)
			text.textContainer.lineFragmentPadding = 0
			text.backgroundColor = .tertiarySystemFill
			text.layer.cornerCurve = .continuous
			text.layer.cornerRadius = AppRadius.card
			text.addInteraction(UIContextMenuInteraction(delegate: self))
		}
		let font = UIKitFeedFont.font(for: .screenSummary, traitCollection: traitCollection)
		let body = NSMutableAttributedString(string: desc, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
		if !links.isEmpty {
			var offset = 0
			for run in EmoteLinkRunCache.shared.runs(desc, links: links) {
				let range = NSRange(location: offset, length: run.text.utf16.count)
				if let url = run.url { body.addAttribute(.link, value: url, range: range) }
				offset = NSMaxRange(range)
			}
		}
		text.linkTextAttributes = [.foregroundColor: accent]
		text.attributedText = body
		let root = UIStackView(arrangedSubviews: [header, text])
		root.axis = .vertical
		root.spacing = 8
		install(root)
	}

	func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
		guard case .link(let url) = textItem.content else { return defaultAction }
		return UIAction { [weak self] _ in self?.send?(.url(url)) }
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		if let range = text.characterRange(at: location) {
			let index = text.offset(from: text.beginningOfDocument, to: range.start)
			if index >= 0, index < text.attributedText.length,
			   text.attributedText.attribute(.link, at: index, effectiveRange: nil) != nil { return nil }
		}
		let desc = text.attributedText.string
		guard !desc.isEmpty else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return nil }
			return UIMenu(children: TextCopyMenu.actions(
				text: desc,
				sourceView: self.text,
				onCopyAll: { self.send?(.copyDescription($0)) }
			))
		}
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		nil
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		nil
	}
}

@MainActor
final class PortraitDetailsPageChaptersCell: PortraitDetailsPageCell {
	private var chapters: [VideoChapter] = []
	private var buttons: [UIButton] = []
	private var accent = UIColor.biliAccent
	private var activeID: String?
	private var observation = 0

	func configure(_ chapters: [VideoChapter], accent: UIColor) {
		self.chapters = chapters
		self.accent = accent
		activeID = nil
		buttons = chapters.map { chapter in
			let button = UIButton(type: .system)
			button.addAction(UIAction { [weak self] _ in self?.send?(.chapter(chapter)) }, for: .touchUpInside)
			style(button, chapter: chapter, selected: false)
			return button
		}
		let header = heading(String(localized: "Chapters"), count: chapters.count)
		header.isLayoutMarginsRelativeArrangement = true
		header.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
		let root = UIStackView(arrangedSubviews: [header, rail(buttons, inset: 16)])
		root.axis = .vertical
		root.spacing = 8
		install(root, inset: 0)
		observeTime()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		observeTime()
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		observation &+= 1
		chapters = []
		buttons = []
	}

	private func observeTime() {
		observation &+= 1
		guard window != nil, !chapters.isEmpty else { return }
		let generation = observation
		let second = withObservationTracking {
			Int(PlayerViewModel.shared.displayTime)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.observation == generation else { return }
				self.observeTime()
			}
		}
		updateTime(TimeInterval(second))
	}

	func updateTime(_ time: TimeInterval) {
		let next = VideoChapter.activeChapter(at: time, in: chapters)?.id
		guard activeID != next else { return }
		for (chapter, button) in zip(chapters, buttons) where chapter.id == activeID || chapter.id == next {
			style(button, chapter: chapter, selected: chapter.id == next)
		}
		activeID = next
	}

	private func style(_ button: UIButton, chapter: VideoChapter, selected: Bool) {
		let time = FormatUtils.duration(Int(chapter.from))
		let timeFont = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
													  weight: .semibold)
		let font = UIKitFeedFont.systemFont(textStyle: .caption, weight: selected ? .semibold : .medium,
											traitCollection: traitCollection)
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .fixed
		config.background.cornerRadius = AppRadius.control
		config.background.backgroundColor = selected ? accent.withAlphaComponent(0.14) : .tertiarySystemFill
		config.background.strokeWidth = selected ? 1 : 0
		config.background.strokeColor = accent.withAlphaComponent(0.45)
		config.titleLineBreakMode = .byTruncatingTail
		config.contentInsets = .init(top: 7, leading: 11, bottom: 7, trailing: 11)
		var title = AttributedString(time + "  ", attributes: AttributeContainer([
			.font: timeFont, .foregroundColor: selected ? accent : UIColor.secondaryLabel,
		]))
		title += AttributedString(chapter.title, attributes: AttributeContainer([
			.font: font, .foregroundColor: selected ? accent : UIColor.label,
		]))
		config.attributedTitle = title
		button.configuration = config
		button.accessibilityLabel = "\(time) \(chapter.title)"
		button.accessibilityTraits = selected ? [.button, .selected] : .button
	}
}

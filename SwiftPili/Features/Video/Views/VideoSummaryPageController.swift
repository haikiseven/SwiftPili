import UIKit

@MainActor
final class VideoSummaryPageController: UIViewController {
	typealias Summary = VideoConclusionResponse.ModelResult

	struct Part: Equatable {
		let cid: Int
		let title: String

		init(_ page: VideoInfo.VideoPage) {
			cid = page.cid
			title = page.part.isEmpty ? "P\(page.page)" : "P\(page.page) \(page.part)"
		}
	}

	enum Content: Equatable {
		case loading, unavailable, summary(Summary)
	}

	private struct OutlineCard {
		let stack: UIStackView
		let heading: VideoSummaryOutlineRow
		let parts: [VideoSummaryOutlineRow]
	}

	private let scroll = UIScrollView()
	private let stack = UIStackView()
	private let body = UIStackView()
	private var switcher: UIStackView?
	private var chips: [VideoSummaryPartChip] = []
	private var summaryText: UITextView?
	private var cards: [OutlineCard] = []
	private var parts: [Part] = []
	private var bvid: String?
	private var cid: Int?
	private var content: Content?
	private var active: Summary.ActiveOutlinePosition?
	private var accent: UIColor = .systemBlue
	private var border: UIColor = .separator
	private var onPart: ((Int) -> Void)?
	private var onSeek: ((TimeInterval) -> Void)?
	private var onDone: (() -> Void)?
	private var retired = false

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "AI Summary")
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close,
															target: self, action: #selector(done))
		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		scroll.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(scroll)
		setContentScrollView(scroll, for: .top)
		stack.axis = .vertical
		stack.spacing = 16
		stack.translatesAutoresizingMaskIntoConstraints = false
		scroll.addSubview(stack)
		body.axis = .vertical
		body.spacing = 16
		body.isLayoutMarginsRelativeArrangement = true
		stack.addArrangedSubview(body)
		NSLayoutConstraint.activate([
			scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			scroll.topAnchor.constraint(equalTo: view.topAnchor),
			scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
			stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
			stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
			stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
		])
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
			(page: VideoSummaryPageController, _) in page.updateFonts()
		}
	}

	@objc func done() { onDone?() }

	func tearDown() {
		retired = true
		onPart = nil
		onSeek = nil
		onDone = nil
	}

	func update(bvid: String, cid: Int, parts: [Part], content: Content, active: Summary.ActiveOutlinePosition?,
				accent: UIColor, border: UIColor, onPart: @escaping (Int) -> Void,
				onSeek: @escaping (TimeInterval) -> Void, onDone: @escaping () -> Void) {
		guard !retired else { return }
		loadViewIfNeeded()
		self.onPart = onPart
		self.onSeek = onSeek
		self.onDone = onDone
		let newVideo = self.bvid != bvid
		let newParts = newVideo || self.parts != parts
		let newSelection = newVideo || self.cid != cid
		let newContent = newSelection || self.content != content
		let recolor = self.accent != accent || self.border != border
		let previous = self.active
		self.bvid = bvid
		self.cid = cid
		self.parts = parts
		self.content = content
		self.active = active
		self.accent = accent
		self.border = border
		if newParts { buildSwitcher() }
		if newParts || newSelection || recolor {
			for chip in chips { chip.update(selected: chip.cid == cid, accent: accent) }
		}
		if newContent { buildBody(content) }
		if newContent || recolor {
			summaryText?.layer.borderColor = border.cgColor
			for index in cards.indices { highlight(index) }
		} else if previous != active {
			// Do not disturb text selection or horizontal scrolling when the player clock ticks.
			if let old = previous?.sectionIndex { highlight(old) }
			if let next = active?.sectionIndex, next != previous?.sectionIndex { highlight(next) }
		}
	}

	private func buildSwitcher() {
		switcher?.removeFromSuperview()
		switcher = nil
		chips.removeAll()
		guard parts.count > 1 else { return }
		let rail = UIScrollView()
		rail.showsHorizontalScrollIndicator = false
		rail.contentInsetAdjustmentBehavior = .never
		let line = UIStackView()
		line.spacing = 8
		line.translatesAutoresizingMaskIntoConstraints = false
		rail.addSubview(line)
		NSLayoutConstraint.activate([
			line.leadingAnchor.constraint(equalTo: rail.contentLayoutGuide.leadingAnchor, constant: 16),
			line.trailingAnchor.constraint(equalTo: rail.contentLayoutGuide.trailingAnchor, constant: -16),
			line.topAnchor.constraint(equalTo: rail.contentLayoutGuide.topAnchor),
			line.bottomAnchor.constraint(equalTo: rail.contentLayoutGuide.bottomAnchor),
			line.heightAnchor.constraint(equalTo: rail.frameLayoutGuide.heightAnchor),
		])
		for part in parts {
			let chip = VideoSummaryPartChip(part: part)
			chip.onTap = { [weak self, weak chip] in
				guard let self, let chip, chip.isDescendant(of: self.stack), let onPart = self.onPart else { return }
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				onPart(chip.cid)
			}
			chips.append(chip)
			line.addArrangedSubview(chip)
		}
		let header = VideoSummaryHeader(String(localized: "Parts"), count: parts.count, inset: 16)
		let group = UIStackView(arrangedSubviews: [header, rail])
		group.axis = .vertical
		group.spacing = 8
		switcher = group
		stack.insertArrangedSubview(group, at: 0)
	}

	private func buildBody(_ content: Content) {
		body.arrangedSubviews.forEach { $0.removeFromSuperview() }
		summaryText = nil
		cards.removeAll()
		switch content {
		case .loading:
			body.directionalLayoutMargins = .init(top: 36, leading: 0, bottom: 36, trailing: 0)
			let spinner = UIActivityIndicatorView(style: .medium)
			spinner.startAnimating()
			let label = UILabel()
			label.text = String(localized: "Loading…")
			label.font = .preferredFont(forTextStyle: .subheadline)
			label.adjustsFontForContentSizeCategory = true
			label.textColor = .secondaryLabel
			let line = UIStackView(arrangedSubviews: [spinner, label])
			line.spacing = 10
			line.alignment = .center
			let center = UIStackView(arrangedSubviews: [line])
			center.axis = .vertical
			center.alignment = .center
			body.addArrangedSubview(center)
		case .unavailable:
			body.directionalLayoutMargins = .init(top: 24, leading: 0, bottom: 24, trailing: 0)
			var empty = UIContentUnavailableConfiguration.empty()
			empty.background = .clear()
			empty.image = UIImage(systemName: "sparkles")
			empty.text = String(localized: "AI Summary")
			body.addArrangedSubview(UIContentUnavailableView(configuration: empty))
		case .summary(let summary):
			body.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
			if !summary.trimmedSummary.isEmpty {
				let text = UITextView()
				text.isEditable = false
				text.isSelectable = true
				text.isScrollEnabled = false
				text.textContainerInset = .init(top: 14, left: 14, bottom: 14, right: 14)
				text.textContainer.lineFragmentPadding = 0
				text.backgroundColor = .tertiarySystemFill
				text.layer.cornerCurve = .continuous
				text.layer.cornerRadius = AppRadius.card
				text.layer.borderWidth = AppStroke.hairlineWidth
				text.textColor = .label
				text.text = summary.trimmedSummary
				summaryText = text
				body.addArrangedSubview(text)
				updateFonts()
			}
			guard !summary.outline.isEmpty else { return }
			let outline = UIStackView()
			outline.axis = .vertical
			outline.spacing = 10
			outline.addArrangedSubview(VideoSummaryHeader(String(localized: "Outline"), count: summary.outline.count))
			for section in summary.outline {
				let card = makeCard(section)
				cards.append(card)
				outline.addArrangedSubview(card.stack)
			}
			body.addArrangedSubview(outline)
		}
	}

	private func updateFonts() {
		summaryText?.font = UIKitFeedFont.font(for: .screenSummary, traitCollection: traitCollection)
	}

	private func makeCard(_ section: Summary.OutlineSection) -> OutlineCard {
		let card = UIStackView()
		card.axis = .vertical
		card.spacing = 8
		card.layer.cornerRadius = AppRadius.card
		card.layer.cornerCurve = .continuous
		card.isLayoutMarginsRelativeArrangement = true
		card.directionalLayoutMargins = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
		let heading = makeRow(section.timestamp, section.title, prominent: true)
		card.addArrangedSubview(heading)
		let rows = section.partOutline.map { makeRow($0.timestamp, $0.content, prominent: false) }
		if !rows.isEmpty {
			let details = UIStackView(arrangedSubviews: rows)
			details.axis = .vertical
			details.spacing = 6
			details.isLayoutMarginsRelativeArrangement = true
			details.directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 0)
			card.addArrangedSubview(details)
		}
		return OutlineCard(stack: card, heading: heading, parts: rows)
	}

	private func makeRow(_ time: TimeInterval, _ title: String, prominent: Bool) -> VideoSummaryOutlineRow {
		let row = VideoSummaryOutlineRow(seconds: time, title: title, prominent: prominent)
		row.onTap = { [weak self, weak row] in
			guard let self, let row, row.isDescendant(of: self.body) else { return }
			self.onSeek?(time)
		}
		return row
	}

	private func highlight(_ index: Int) {
		guard cards.indices.contains(index) else { return }
		let card = cards[index]
		let selected = active?.sectionIndex == index
		card.stack.backgroundColor = selected ? accent.withAlphaComponent(0.08) : .tertiarySystemFill
		card.stack.layer.borderColor = (selected ? accent.withAlphaComponent(0.35) : border).cgColor
		card.stack.layer.borderWidth = selected ? 1 : AppStroke.hairlineWidth
		card.heading.update(active: selected, accent: accent)
		for (part, row) in card.parts.enumerated() {
			row.update(active: selected && active?.partIndex == part, accent: accent)
		}
	}
}

@MainActor
private final class VideoSummaryHeader: UIStackView {
	private let title = UILabel()
	private let count = UILabel()

	init(_ text: String, count: Int, inset: CGFloat = 0) {
		super.init(frame: .zero)
		title.text = text
		self.count.text = count.formatted()
		self.count.textColor = .secondaryLabel
		isAccessibilityElement = true
		accessibilityLabel = text
		accessibilityValue = self.count.text
		accessibilityTraits = .header
		alignment = .center
		spacing = 6
		isLayoutMarginsRelativeArrangement = true
		directionalLayoutMargins = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
		addArrangedSubview(title)
		addArrangedSubview(self.count)
		let spacer = UIView()
		spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
		addArrangedSubview(spacer)
		updateFonts()
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
			(header: VideoSummaryHeader, _) in header.updateFonts()
		}
	}

	required init(coder: NSCoder) { fatalError() }

	private func updateFonts() {
		title.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection)
		count.font = UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: traitCollection)
	}
}

import UIKit

@MainActor
final class VideoChaptersRailView: UIView {
	private let headerLabel = UILabel()
	private let scrollView = UIScrollView()
	private let pillsStack = UIStackView()
	private var chapters: [VideoChapter] = []
	private var buttons: [UIButton] = []
	private var horizontalInset: CGFloat = 16
	private var accent: UIColor = .biliAccent
	private var activeID: String?
	private var isPlaybackOwner: () -> Bool = { false }
	private var onSelect: ((VideoChapter) -> Void)?
	private let activeBinder = ObservationBinder<String?>()
	private nonisolated(unsafe) var lifecycleTokens: [NSObjectProtocol] = []

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "detail.chapters.rail"
		headerLabel.accessibilityTraits.insert(.header)
		headerLabel.adjustsFontForContentSizeCategory = true
		scrollView.showsHorizontalScrollIndicator = false
		scrollView.alwaysBounceHorizontal = true
		scrollView.clipsToBounds = false
		pillsStack.axis = .horizontal
		pillsStack.spacing = 8
		pillsStack.alignment = .center
		scrollView.addSubview(pillsStack)
		addSubview(headerLabel)
		addSubview(scrollView)
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitUserInterfaceStyle.self,
			UITraitLegibilityWeight.self,
		]) { (view: VideoChaptersRailView, _) in
			view.refreshHeader()
			view.refreshAllPillStyles()
			view.invalidateIntrinsicContentSize()
			view.setNeedsLayout()
		}
		let nc = NotificationCenter.default
		lifecycleTokens = [
			nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.activeBinder.suspend() }
			},
			nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					guard let self, self.window != nil, !self.chapters.isEmpty else { return }
					self.activeBinder.resume()
				}
			},
		]
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	deinit {
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
	}

	func configure(
		chapters: [VideoChapter],
		horizontalInset: CGFloat,
		accent: UIColor = .biliAccent,
		isPlaybackOwner: @escaping () -> Bool,
		onSelect: @escaping (VideoChapter) -> Void
	) {
		let chaptersChanged = self.chapters != chapters
		let insetChanged = abs(self.horizontalInset - horizontalInset) > 0.5
		let accentChanged = self.accent != accent
		self.horizontalInset = horizontalInset
		self.accent = accent
		self.isPlaybackOwner = isPlaybackOwner
		self.onSelect = onSelect

		if chaptersChanged {
			self.chapters = chapters
			activeID = nil
			rebuildButtons()
		} else if accentChanged {
			refreshAllPillStyles()
		}
		if chaptersChanged || insetChanged {
			refreshHeader()
			scrollView.contentInset = UIEdgeInsets(top: 0, left: horizontalInset, bottom: 0, right: horizontalInset)
			if chaptersChanged {
				scrollView.contentOffset = CGPoint(x: -horizontalInset, y: 0)
			}
			invalidateIntrinsicContentSize()
			setNeedsLayout()
		}
		startObservation()
	}

	func reset() {
		activeBinder.stop()
		chapters = []
		activeID = nil
		onSelect = nil
		isPlaybackOwner = { false }
		for button in buttons {
			pillsStack.removeArrangedSubview(button)
			button.removeFromSuperview()
		}
		buttons.removeAll()
		headerLabel.attributedText = nil
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil || chapters.isEmpty {
			activeBinder.suspend()
		} else {
			activeBinder.resume()
		}
	}

	private func startObservation() {
		guard !chapters.isEmpty else {
			activeBinder.stop()
			return
		}
		let currentChapters = chapters
		activeBinder.start(initiallySuspended: window == nil, derive: { [weak self] in
			guard let self, self.isPlaybackOwner() else { return nil }
			let player = PlayerViewModel.shared
			let second = Int(player.displayTime.isFinite ? max(0, player.displayTime) : 0)
			return VideoChapter.activeChapter(at: TimeInterval(second), in: currentChapters)?.id
		}, apply: { [weak self] nextID, _ in
			self?.applyActiveID(nextID)
		})
	}

	private func rebuildButtons() {
		for button in buttons {
			pillsStack.removeArrangedSubview(button)
			button.removeFromSuperview()
		}
		buttons = chapters.map { chapter in
			let button = UIButton(type: .system)
			button.addAction(UIAction { [weak self] _ in
				self?.onSelect?(chapter)
			}, for: .touchUpInside)
			style(button, chapter: chapter, selected: false)
			pillsStack.addArrangedSubview(button)
			return button
		}
	}

	private func refreshHeader() {
		let title = NSMutableAttributedString(
			string: String(localized: "Chapters"),
			attributes: [
				.font: UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection),
				.foregroundColor: UIColor.label,
			]
		)
		title.append(NSAttributedString(
			string: "  \(chapters.count)",
			attributes: [
				.font: UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: traitCollection),
				.foregroundColor: UIColor.secondaryLabel,
			]
		))
		headerLabel.attributedText = title
	}

	private func applyActiveID(_ nextID: String?) {
		guard activeID != nextID else { return }
		let previousID = activeID
		activeID = nextID
		for (chapter, button) in zip(chapters, buttons) where chapter.id == previousID || chapter.id == nextID {
			style(button, chapter: chapter, selected: chapter.id == nextID)
		}
	}

	private func refreshAllPillStyles() {
		for (chapter, button) in zip(chapters, buttons) {
			style(button, chapter: chapter, selected: chapter.id == activeID)
		}
	}

	private func style(_ button: UIButton, chapter: VideoChapter, selected: Bool) {
		let time = FormatUtils.duration(Int(chapter.from))
		let timeFont = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection).pointSize,
			weight: .semibold
		)
		let font = UIKitFeedFont.systemFont(
			textStyle: .caption,
			weight: selected ? .semibold : .medium,
			traitCollection: traitCollection
		)
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .fixed
		config.background.cornerRadius = AppRadius.control
		config.background.backgroundColor = selected ? accent.withAlphaComponent(0.14) : .tertiarySystemFill
		config.background.strokeWidth = selected ? 1 : 0
		config.background.strokeColor = accent.withAlphaComponent(0.45)
		config.titleLineBreakMode = .byTruncatingTail
		config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 11)
		var title = AttributedString(time + "  ", attributes: AttributeContainer([
			.font: timeFont,
			.foregroundColor: selected ? accent : UIColor.secondaryLabel,
		]))
		title += AttributedString(chapter.title, attributes: AttributeContainer([
			.font: font,
			.foregroundColor: selected ? accent : UIColor.label,
		]))
		config.attributedTitle = title
		button.configuration = config
		button.accessibilityLabel = "\(time) \(chapter.title)"
		button.accessibilityTraits = selected ? [.button, .selected] : .button
	}

	private func measuredRowHeight() -> CGFloat {
		let pillsSize = pillsStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return max(34, ceil(pillsSize.height))
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		guard !chapters.isEmpty else { return CGSize(width: size.width, height: 0) }
		let contentWidth = max(1, size.width - horizontalInset * 2)
		let headerHeight = ceil(headerLabel.sizeThatFits(CGSize(width: contentWidth, height: .greatestFiniteMagnitude)).height)
		let railHeight = measuredRowHeight()
		return CGSize(width: size.width, height: headerHeight + 8 + railHeight)
	}

	override var intrinsicContentSize: CGSize {
		sizeThatFits(CGSize(width: max(bounds.width, 320), height: .greatestFiniteMagnitude))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard !chapters.isEmpty else {
			headerLabel.frame = .zero
			scrollView.frame = .zero
			return
		}
		let contentWidth = max(0, bounds.width - horizontalInset * 2)
		let headerHeight = ceil(headerLabel.sizeThatFits(CGSize(width: contentWidth, height: .greatestFiniteMagnitude)).height)
		headerLabel.frame = CGRect(x: horizontalInset, y: 0, width: contentWidth, height: headerHeight)
		let pillsSize = pillsStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		let railHeight = max(34, ceil(pillsSize.height))
		scrollView.frame = CGRect(x: 0, y: headerHeight + 8, width: bounds.width, height: railHeight)
		pillsStack.frame = CGRect(x: 0, y: 0, width: ceil(pillsSize.width), height: railHeight)
		scrollView.contentSize = CGSize(width: ceil(pillsSize.width), height: railHeight)
	}
}

@MainActor
final class UIKitVideoChaptersCell: UICollectionViewCell {
	static let reuseIdentifier = "UIKitVideoChaptersCell"

	private let rail = VideoChaptersRailView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		contentView.backgroundColor = .clear
		rail.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(rail)
		NSLayoutConstraint.activate([
			rail.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
			rail.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
			rail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			rail.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func prepareForReuse() {
		super.prepareForReuse()
		rail.reset()
	}

	func configure(
		chapters: [VideoChapter],
		horizontalInset: CGFloat,
		isPlaybackOwner: @escaping () -> Bool,
		onSelect: @escaping (VideoChapter) -> Void
	) {
		rail.configure(
			chapters: chapters,
			horizontalInset: horizontalInset,
			accent: .biliAccent,
			isPlaybackOwner: isPlaybackOwner,
			onSelect: onSelect
		)
	}

	override func preferredLayoutAttributesFitting(
		_ layoutAttributes: UICollectionViewLayoutAttributes
	) -> UICollectionViewLayoutAttributes {
		let attrs = super.preferredLayoutAttributesFitting(layoutAttributes)
		let fit = rail.sizeThatFits(CGSize(width: attrs.size.width, height: .greatestFiniteMagnitude))
		attrs.size.height = ceil(fit.height) + 12
		return attrs
	}
}

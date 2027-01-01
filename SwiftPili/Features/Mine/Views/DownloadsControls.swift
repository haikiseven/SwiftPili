import UIKit

extension OfflineStorageOverviewMetrics {
	@MainActor var storageSubtitle: String {
		let used = String(format: String(localized: "%@ used"), DownloadsView.byteString(offlineBytes))
		guard let availableBytes else { return used }
		let free = String(format: String(localized: "%@ available"), DownloadsView.byteString(availableBytes))
		return [used, free].joined(separator: "  ")
	}
}

final class DownloadsLibraryHeaderBar: UIView {
	let countLabel = UILabel()
	let playAllButton = UIButton(type: .system)
	let sortButton = UIButton(type: .system)
	private var currentSort: DownloadSortOption = .recentlyAdded
	private var accent: UIColor = .biliAccent
	private var lastCount: Int?
	private var lastCanPlayAll: Bool?
	private var lastMenuSort: DownloadSortOption?
	private var lastStyledAccent: UIColor?
	var onPlayAll: (() -> Void)?
	var onSelectSort: ((DownloadSortOption) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "downloads.libraryHeader"
		countLabel.accessibilityTraits.insert(.header)
		countLabel.textColor = .label
		countLabel.numberOfLines = 1
		playAllButton.accessibilityIdentifier = "downloads.inlinePlayAll"
		playAllButton.addAction(UIAction { [weak self] _ in self?.onPlayAll?() }, for: .touchUpInside)
		sortButton.accessibilityIdentifier = "downloads.inlineSort"
		sortButton.showsMenuAsPrimaryAction = true
		addSubview(countLabel)
		addSubview(playAllButton)
		addSubview(sortButton)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
			(view: DownloadsLibraryHeaderBar, _) in
			if view.lastCount != nil { view.updateStyle() }
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(count: Int, canPlayAll: Bool, sort: DownloadSortOption, accent: UIColor) {
		let sortChanged = lastMenuSort != sort
		let countChanged = lastCount != count
		let playAllChanged = lastCanPlayAll != canPlayAll
		let accentChanged = lastStyledAccent != accent
		self.currentSort = sort
		self.accent = accent
		if countChanged {
			lastCount = count
			countLabel.text = String(format: String(localized: "%lld videos"), count)
		}
		if playAllChanged {
			lastCanPlayAll = canPlayAll
			playAllButton.isHidden = !canPlayAll
			playAllButton.isEnabled = canPlayAll
		}
		if sortChanged || sortButton.menu == nil {
			lastMenuSort = sort
			let options = DownloadSortOption.allCases.map { option in
				UIAction(title: option.label, state: option == sort ? .on : .off) { [weak self] _ in
					self?.onSelectSort?(option)
				}
			}
			sortButton.menu = UIMenu(options: .singleSelection, children: options)
			sortButton.accessibilityValue = sort.label
		}
		if accentChanged {
			updateStyle()
		} else if countChanged || playAllChanged {
			invalidateIntrinsicContentSize()
			setNeedsLayout()
		}
	}

	private func updateStyle() {
		lastStyledAccent = accent
		countLabel.font = UIKitFeedFont.font(for: .libraryRowMeta, traitCollection: traitCollection)
		countLabel.textColor = .secondaryLabel
		let font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .semibold, traitCollection: traitCollection)
		var play = UIButton.Configuration.plain()
		play.baseForegroundColor = accent
		play.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
		play.imagePadding = AppSpacing.xs
		play.contentInsets = .zero
		play.attributedTitle = AttributedString(String(localized: "Play All"), attributes: AttributeContainer([.font: font]))
		playAllButton.configuration = play

		var sort = UIButton.Configuration.plain()
		sort.baseForegroundColor = .label
		sort.image = UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(font: font))
		sort.contentInsets = .zero
		sortButton.configuration = sort
		sortButton.accessibilityLabel = String(localized: "Sort")
		sortButton.accessibilityValue = currentSort.label

		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		layout(width: size.width, apply: false)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		_ = layout(width: bounds.width, apply: true)
	}

	private func layout(width: CGFloat, apply: Bool) -> CGSize {
		guard width > 0 else { return .zero }
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let countSize = countLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
		func buttonSize(_ button: UIButton) -> CGSize {
			guard !button.isHidden else { return .zero }
			let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
			return CGSize(width: max(44, size.width), height: max(44, size.height))
		}
		let playSize = buttonSize(playAllButton)
		let sortSize = buttonSize(sortButton)
		let gap: CGFloat = playAllButton.isHidden ? 0 : AppSpacing.s
		let stacked = playSize.width + gap + countSize.width + AppSpacing.s + sortSize.width > width
		let rowH = ceil(max(playSize.height, sortSize.height, stacked ? 0 : countSize.height))
		if apply {
			func frame(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CGRect {
				CGRect(x: rtl ? width - x - size.width : x, y: y, width: size.width, height: size.height)
			}
			playAllButton.frame = frame(0, (rowH - playSize.height) / 2, playSize)
			sortButton.frame = frame(width - sortSize.width, (rowH - sortSize.height) / 2, sortSize)
			countLabel.frame = frame(stacked ? 0 : playSize.width + gap,
									 stacked ? rowH : (rowH - countSize.height) / 2, countSize)
		}
		return CGSize(width: width, height: rowH + (stacked ? ceil(countSize.height) : 0))
	}
}

final class DownloadsModeControl: UIView {
	private let tabs = PillBarView<DownloadBrowseMode>()
	var onChange: ((DownloadBrowseMode) -> Void)?

	init() {
		super.init(frame: .zero)
		addSubview(tabs)
		accessibilityIdentifier = "downloads.browseMode"
		accessibilityLabel = String(localized: "Browse Mode")
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func select(_ mode: DownloadBrowseMode) {
		tabs.configureLibraryTabs(entries: DownloadBrowseMode.allCases.map { .init(id: $0, title: $0.label) },
								  selection: mode) {
			[weak self] selection in self?.onChange?(selection)
		}
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		CGSize(width: size.width, height: tabs.libraryHeight(in: traitCollection))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard tabs.frame != bounds else { return }
		tabs.frame = bounds
	}
}

struct DownloadsBatchSummary: Equatable {
	let selectedCount: Int
	let playableCount: Int
	let selectedBytes: Int64
}

final class DownloadsBatchView: UIView {
	lazy var play = UIButton(type: .system)
	lazy var delete = UIButton(type: .system)
	private lazy var backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
	private lazy var buttons = UIStackView()
	private var summary: DownloadsBatchSummary?
	private var accent: UIColor?
	var onPlay: (() -> Void)?
	var onDelete: (() -> Void)?

	private func installButtons() {
		layer.shadowColor = UIColor.black.cgColor
		layer.shadowOpacity = 0.14
		layer.shadowRadius = 14
		layer.shadowOffset = CGSize(width: 0, height: 6)
		backdrop.layer.cornerCurve = .continuous
		backdrop.layer.cornerRadius = AppRadius.card
		backdrop.clipsToBounds = true
		addSubview(backdrop)
		buttons.spacing = AppSpacing.s
		addSubview(buttons)
		buttons.addArrangedSubview(play)
		buttons.addArrangedSubview(delete)
		delete.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		play.accessibilityIdentifier = "downloads.batchPlay"
		delete.accessibilityIdentifier = "downloads.batchDelete"
		play.addAction(UIAction { [weak self] _ in self?.onPlay?() }, for: .touchUpInside)
		delete.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
			(bar: DownloadsBatchView, _) in bar.updateStyle()
		}
	}

	func configure(_ summary: DownloadsBatchSummary, accent: UIColor) {
		guard self.summary != summary || self.accent != accent else { return }
		if self.summary == nil { installButtons() }
		self.summary = summary
		self.accent = accent
		updateStyle()
	}

	private func updateStyle() {
		guard let summary, let accent else { return }
		let titleFont = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .semibold, traitCollection: traitCollection)
		let subtitleFont = UIKitFeedFont.systemFont(textStyle: .caption2, monospacedDigit: true, traitCollection: traitCollection)
		let titleStyle = UIConfigurationTextAttributesTransformer { incoming in
			var result = incoming
			result.font = titleFont
			return result
		}
		var playConfig = UIButton.Configuration.filled()
		playConfig.baseBackgroundColor = accent
		playConfig.title = String(format: String(localized: "Play Selected (%lld)"), summary.playableCount)
		playConfig.titleTextAttributesTransformer = titleStyle
		playConfig.contentInsets = .init(top: 10, leading: AppSpacing.s, bottom: 10, trailing: AppSpacing.s)
		playConfig.image = UIImage(systemName: "play.fill")
		playConfig.imagePadding = AppSpacing.xs
		play.configuration = playConfig
		play.isEnabled = summary.playableCount > 0

		var deleteConfig = UIButton.Configuration.tinted()
		deleteConfig.baseForegroundColor = .systemRed
		deleteConfig.baseBackgroundColor = .systemRed
		deleteConfig.title = String(format: String(localized: "Delete (%lld)"), summary.selectedCount)
		deleteConfig.titleTextAttributesTransformer = titleStyle
		deleteConfig.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
			var result = incoming
			result.font = subtitleFont
			return result
		}
		deleteConfig.contentInsets = .init(top: 6, leading: AppSpacing.s, bottom: 6, trailing: AppSpacing.s)
		deleteConfig.subtitle = summary.selectedBytes > 0 ? DownloadsView.byteString(summary.selectedBytes) : nil
		deleteConfig.titleAlignment = .center
		deleteConfig.image = UIImage(systemName: "trash")
		deleteConfig.imagePadding = AppSpacing.xs
		delete.configuration = deleteConfig
		delete.isEnabled = summary.selectedCount > 0
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let inset = 2 * AppSpacing.s
		let width = max(1, size.width - inset)
		let stacked = play.intrinsicContentSize.width + delete.intrinsicContentSize.width + buttons.spacing > width
		let proposed = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
		let playHeight = max(44, play.sizeThatFits(proposed).height)
		let deleteHeight = max(44, delete.sizeThatFits(proposed).height)
		let height = stacked ? playHeight + buttons.spacing + deleteHeight : max(playHeight, deleteHeight)
		return CGSize(width: size.width, height: ceil(height) + inset)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard summary != nil else { return }
		backdrop.frame = bounds
		layer.shadowPath = bounds.isEmpty
			? nil
			: UIBezierPath(roundedRect: bounds, cornerRadius: AppRadius.card).cgPath
		let frame = bounds.insetBy(dx: AppSpacing.s, dy: AppSpacing.s)
		let stacked = play.intrinsicContentSize.width + delete.intrinsicContentSize.width + buttons.spacing > frame.width
		buttons.axis = stacked ? .vertical : .horizontal
		buttons.frame = frame
	}
}

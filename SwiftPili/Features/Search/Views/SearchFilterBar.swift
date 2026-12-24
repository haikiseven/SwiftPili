import UIKit

struct SearchVideoFilterDraft: Equatable {
	var duration: SearchDuration = .all
	var time: SearchPublishTime = .all
	var partition: SearchVideoPartition = .all

	init() {}

	@MainActor init(_ model: SearchViewModel) {
		duration = model.duration
		time = model.publishTime
		partition = model.partition
	}

	var count: Int {
		(duration == .all ? 0 : 1) + (time == .all ? 0 : 1) + (partition == .all ? 0 : 1)
	}

	@MainActor func apply(to model: SearchViewModel) -> SearchViewModel.PreparedRequest? {
		model.prepareFilterChange(duration: duration, partition: partition, publishTime: time)
	}
}

@MainActor
private final class SearchFilterChipButton: UIButton {
	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		let dy = min(0, (bounds.height - 44) * 0.5)
		return bounds.insetBy(dx: -4, dy: dy).contains(point)
	}
}

@MainActor
final class SearchFilterBar: UIStackView {
	var onRun: ((SearchViewModel.PreparedRequest?) -> Void)?
	var onOpen: (() -> Void)?
	private let order = SearchFilterChipButton(type: .system)
	private let filter = SearchFilterChipButton(type: .system)

	override init(frame: CGRect) {
		super.init(frame: frame)
		axis = .horizontal
		spacing = 8
		isLayoutMarginsRelativeArrangement = true
		let inset = UnifiedFilterBarMetrics.horizontalInset
		directionalLayoutMargins = .init(top: 0, leading: inset, bottom: 2, trailing: inset)
		let spacer = UIView()
		spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
		for item in [order, spacer, filter] { addArrangedSubview(item) }
		order.showsMenuAsPrimaryAction = true
		filter.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
		for button in [order, filter] {
			button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
			let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34)
			height.priority = UILayoutPriority(999)
			height.isActive = true
		}
	}

	required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(_ model: SearchViewModel) {
		let type = model.selectedType
		isHidden = false
		filter.isHidden = type != .video && type != .all
		switch type {
		case .video, .all:
			setOrder(model.videoOrder, defaultValue: .totalrank, title: \.localizedTitle) {
				model.prepareFilterChange(videoOrder: $0)
			}
			let count = SearchVideoFilterDraft(model).count
			let label = String(localized: "Filters")
			filter.configuration = Self.chip(count > 0 ? "\(label) \(count)" : label, icon: "slider.horizontal.3", active: count > 0)
		case .article:
			setOrder(model.articleOrder, defaultValue: .totalrank, title: \.localizedTitle) {
				model.prepareFilterChange(articleOrder: $0)
			}
		case .user:
			setOrder(model.userOrder, defaultValue: .defaultOrder, title: \.localizedTitle) {
				model.prepareFilterChange(userOrder: $0)
			}
		case .bangumi, .mediaFT, .liveRoom:
			order.menu = nil
			isHidden = true
		}
	}

	private static func chip(_ title: String, icon: String, active: Bool) -> UIButton.Configuration {
		var config = UIButton.Configuration.plain()
		config.title = title
		config.image = UIImage(systemName: icon)
		config.preferredSymbolConfigurationForImage = .init(textStyle: .caption2)
		config.imagePadding = 5
		config.baseForegroundColor = active ? .biliAccent : .secondaryLabel
		config.contentInsets = .init(top: 4, leading: 2, bottom: 4, trailing: 2)
		config.titleTextAttributesTransformer = .init { incoming in
			var attributes = incoming
			attributes.font = UIFont.preferredFont(forTextStyle: .footnote)
			return attributes
		}
		return config
	}

	private func setOrder<T: CaseIterable & Equatable>(
		_ selected: T, defaultValue: T, title: KeyPath<T, String>,
		change: @escaping (T) -> SearchViewModel.PreparedRequest?
	) {
		var config = Self.chip(selected[keyPath: title], icon: "chevron.down", active: selected != defaultValue)
		config.imagePlacement = .trailing
		order.configuration = config
		order.menu = UIMenu(children: T.allCases.map { option in
			UIAction(title: option[keyPath: title], state: option == selected ? .on : .off) { [weak self] _ in
				guard let self, option != selected else { return }
				UISelectionFeedbackGenerator().selectionChanged()
				onRun?(change(option))
			}
		})
	}
}

@MainActor
final class SearchVideoFilterController: UIViewController {
	private(set) var draft: SearchVideoFilterDraft
	private let apply: (SearchVideoFilterDraft) -> Void
	private let scroll = UIScrollView()
	private let sections = UIStackView()
	private var reset: UIBarButtonItem!

	init(draft: SearchVideoFilterDraft, apply: @escaping (SearchVideoFilterDraft) -> Void) {
		self.draft = draft
		self.apply = apply
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Filters")
		view.backgroundColor = .systemBackground
		reset = UIBarButtonItem(title: String(localized: "Reset"), primaryAction: UIAction { [weak self] _ in
			self?.apply(.init())
		})
		navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
			guard let self else { return }
			apply(draft)
		})
		scroll.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(scroll)
		sections.axis = .vertical
		sections.spacing = 12
		sections.translatesAutoresizingMaskIntoConstraints = false
		scroll.addSubview(sections)
		let guide = scroll.contentLayoutGuide
		let inset = AppSpacing.l
		NSLayoutConstraint.activate([
			scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			sections.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
			sections.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset),
			sections.topAnchor.constraint(equalTo: guide.topAnchor, constant: inset),
			sections.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -inset),
			sections.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * inset),
		])
		addSection(String(localized: "Filter by duration"), key: \.duration, title: \.localizedTitle)
		addSection(String(localized: "Filter by publish time"), key: \.time, title: \.localizedTitle)
		addSection(String(localized: "Filter by partition"), key: \.partition, title: \.localizedTitle)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: SearchVideoFilterController, _) in
			page.updateSelection()
		}
		updateSelection()
	}

	private func addSection<T: CaseIterable & Equatable>(_ header: String,
		key: WritableKeyPath<SearchVideoFilterDraft, T>, title: KeyPath<T, String>) {
		let label = UILabel()
		label.font = .preferredFont(forTextStyle: .headline)
		label.adjustsFontForContentSizeCategory = true
		label.numberOfLines = 0
		label.text = header
		label.accessibilityTraits.insert(.header)
		sections.addArrangedSubview(label)
		let choices = SearchFilterOptions()
		for option in T.allCases {
			let button = UIButton(type: .system, primaryAction: UIAction(title: option[keyPath: title]) { [weak self] _ in
				guard let self else { return }
				draft[keyPath: key] = option
				updateSelection()
			})
			button.configurationUpdateHandler = { [weak self] button in
				let selected = self?.draft[keyPath: key] == option
				var config = selected ? UIButton.Configuration.tinted() : .plain()
				config.title = option[keyPath: title]
				config.titleLineBreakMode = .byWordWrapping
				config.baseForegroundColor = selected ? .biliAccent : .label
				config.image = selected ? UIImage(systemName: "checkmark") : nil
				config.imagePadding = 4
				config.preferredSymbolConfigurationForImage = .init(textStyle: .caption2)
				let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: button.traitCollection)
				config.titleTextAttributesTransformer = .init { incoming in
					var attributes = incoming
					attributes.font = font
					return attributes
				}
				button.configuration = config
				if selected { button.accessibilityTraits.insert(.selected) }
				else { button.accessibilityTraits.remove(.selected) }
			}
			choices.addSubview(button)
		}
		sections.addArrangedSubview(choices)
	}

	private func updateSelection() {
		navigationItem.leftBarButtonItem = draft.count == 0 ? nil : reset
		for case let group as SearchFilterOptions in sections.arrangedSubviews {
			for case let button as UIButton in group.subviews { button.updateConfiguration() }
			group.invalidateIntrinsicContentSize()
			group.setNeedsLayout()
		}
	}
}

private final class SearchFilterOptions: UIView {
	private var measuredWidth: CGFloat = 0
	override var intrinsicContentSize: CGSize {
		CGSize(width: UIView.noIntrinsicMetric, height: arrange(layout: false))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if bounds.width != measuredWidth {
			measuredWidth = bounds.width
			invalidateIntrinsicContentSize()
		}
		_ = arrange(layout: true)
	}

	private func arrange(layout: Bool) -> CGFloat {
		let width = max(1, bounds.width)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
		for button in subviews {
			let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
			let w = min(width, max(44, ceil(size.width))), h = max(44, ceil(size.height))
			if x > 0 && x + w > width {
				x = 0
				y += rowHeight + 8
				rowHeight = 0
			}
			if layout { button.frame = CGRect(x: rtl ? width - x - w : x, y: y, width: w, height: h) }
			rowHeight = max(rowHeight, h)
			x += w + 8
		}
		return y + rowHeight
	}
}

private extension SearchVideoOrder {
	var localizedTitle: String {
		switch self {
		case .totalrank: String(localized: "SearchSortComprehensive")
		case .click: String(localized: "Most Played")
		case .pubdate: String(localized: "Newest")
		case .danmaku: String(localized: "Most Danmaku")
		}
	}
}

private extension SearchDuration {
	var localizedTitle: String {
		switch self {
		case .all: String(localized: "All Durations")
		case .under10: String(localized: "Under 10 min")
		case .tenTo30: String(localized: "10-30 min")
		case .thirtyTo60: String(localized: "30-60 min")
		case .over60: String(localized: "Over 60 min")
		}
	}
}

private extension SearchPublishTime {
	var localizedTitle: String {
		switch self {
		case .all: String(localized: "All Time")
		case .pastDay: String(localized: "Past Day")
		case .pastWeek: String(localized: "Past Week")
		case .pastHalfYear: String(localized: "Past 6 Months")
		}
	}
}

private extension SearchVideoPartition {
	var localizedTitle: String {
		switch self {
		case .all: String(localized: "All Partitions")
		case .anime: String(localized: "SearchPartitionAnime", defaultValue: "Anime")
		case .music: String(localized: "Music")
		case .dance: String(localized: "Dance")
		case .games: String(localized: "Games")
		case .knowledge: String(localized: "Knowledge")
		case .tech: String(localized: "Tech")
		case .sports: String(localized: "Sports")
		case .auto: String(localized: "SearchPartitionAuto", defaultValue: "Auto")
		case .life: String(localized: "Life")
		case .food: String(localized: "Food")
		case .animals: String(localized: "Animals")
		case .kichiku: String(localized: "Kichiku")
		case .fashion: String(localized: "Fashion")
		case .entertainment: String(localized: "Entertainment")
		case .cinephile: String(localized: "Cinephile")
		case .documentary: String(localized: "Documentary")
		case .movie: String(localized: "Movie")
		case .tvDrama: String(localized: "TV Drama")
		}
	}
}

private extension SearchUserOrder {
	var localizedTitle: String {
		switch self {
		case .defaultOrder: String(localized: "SearchSortDefault")
		case .fans: String(localized: "SearchSortFans")
		case .level: String(localized: "Level")
		}
	}
}

private extension SearchArticleOrder {
	var localizedTitle: String {
		switch self {
		case .totalrank: String(localized: "SearchSortComprehensive")
		case .click: String(localized: "Most Read")
		case .pubdate: String(localized: "Newest")
		case .attention: String(localized: "Most Liked")
		}
	}
}

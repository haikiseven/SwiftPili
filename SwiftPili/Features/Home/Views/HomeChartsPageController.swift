import Observation
import UIKit

@MainActor
final class HomeChartsPageController: UIViewController, UIKitCollectionControllable {
	private struct HeaderState: Equatable {
		let selected: HomeVideoFeed
		let weeklyIssues: [PopularSeriesIssue]
		let weeklyConfigNumber: Int?
		let selectedWeeklyIssueNumber: Int?
		let hasWeeklyItems: Bool
		let hasClassicsItems: Bool
		let contentSize: UIContentSizeCategory
	}

	private let model: HomeViewModel
	private let openVideo: (VideoRouteTarget) -> Void
	private let playAll: (String, [PlaylistQueueEntry]) -> Void
	private let tabs = PillBarView<HomeVideoFeed>()
	private let menu = UIButton(type: .system)
	private let play = UIButton(type: .system)
	private let content = UIView()
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 38)
	private lazy var tabWidth = tabs.widthAnchor.constraint(equalToConstant: 1)
	private var environment = UIKitHostEnvironment(isActive: false)
	private var layout: HomeLayoutMode = .grid
	private var showsHero = true
	private var lists: [HomeVideoFeed: HomeVideoFeedController] = [:]
	private var selectionTask: Task<Void, Never>?
	private let headerBinder = ObservationBinder<HeaderState>()
	private var topFadeEnabled = false
	private var closed = false
	private(set) var selected: HomeVideoFeed
	private static let popularTabs: [HomeVideoFeed] = [.popular, .weekly, .classics]

	init(model: HomeViewModel, ranking: Bool, openVideo: @escaping (VideoRouteTarget) -> Void,
		 playAll: @escaping (String, [PlaylistQueueEntry]) -> Void) {
		self.model = model
		self.selected = ranking ? .ranking : .popular
		self.openVideo = openVideo
		self.playAll = playAll
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		view.trackDivisionLayout()
		if selected == .ranking {
			content.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(content)
			NSLayoutConstraint.activate([
				content.topAnchor.constraint(equalTo: view.topAnchor),
				content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
				content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
				content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			])
			return
		}
		header.spacing = AppSpacing.element
		header.alignment = .center
		header.isLayoutMarginsRelativeArrangement = true
		let inset = UIKitFeedLayoutMetrics.horizontalInset
		header.directionalLayoutMargins = .init(top: 2, leading: inset, bottom: 2, trailing: inset)
		menu.showsMenuAsPrimaryAction = true
		menu.setContentHuggingPriority(.required, for: .horizontal)
		menu.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
		header.addArrangedSubview(tabs)
		header.addArrangedSubview(menu)
		header.addArrangedSubview(play)
		tabWidth.priority = .init(749)
		NSLayoutConstraint.activate([tabWidth, tabHeight])
		play.accessibilityLabel = String(localized: "Play All")
		applyPlayButtonConfiguration()
		play.addAction(UIAction { [weak self] _ in self?.playSelection() }, for: .touchUpInside)
		let width = play.widthAnchor.constraint(equalToConstant: 44)
		width.priority = UILayoutPriority(999)
		width.isActive = true
		play.heightAnchor.constraint(equalToConstant: 44).isActive = true
		menu.widthAnchor.constraint(lessThanOrEqualTo: header.layoutMarginsGuide.widthAnchor, multiplier: 0.4).isActive = true
		let spacer = UIView()
		header.addArrangedSubview(spacer)
		spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
		let stack = UIStackView(arrangedSubviews: [header, content])
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		let compactHeight = header.heightAnchor.constraint(equalToConstant: 48)
		compactHeight.priority = .defaultLow
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			header.heightAnchor.constraint(greaterThanOrEqualToConstant: 48), compactHeight,
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: HomeChartsPageController, _) in
			page.syncHeaderObservation(invalidate: true)
		}
		syncHeaderObservation()
	}

	private let header = UIStackView()

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		guard selected != .ranking else { return }
		header.setFeedMargins(FeedColumnPolicy.feedMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
														 divided: view.activeVerticalDivision != nil))
	}

	private func updateTabs() {
		tabs.configure(
			entries: Self.popularTabs.map { .init(id: $0, title: $0 == .popular ? String(localized: "All Popular") : $0.title) },
			selection: selected, style: .sectionTabs, horizontalInset: 0, verticalInset: 0
		) { [weak self] feed in self?.select(feed) }
		tabHeight.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: 0, compatibleWith: traitCollection)
		tabWidth.constant = tabs.idealContentWidth
	}

	private var active: Bool { !closed && environment.isActive && environment.isTabSelected }

	private func syncHeaderObservation(invalidate: Bool = false) {
		guard !closed, selected != .ranking else { headerBinder.stop(); return }
		if !headerBinder.isActive {
			headerBinder.start(initiallySuspended: !active, derive: { [unowned self] in
				self.headerState
			}, equals: { $0 == $1 }, apply: { [weak self] _, _ in
				self?.applyHeader()
			})
		} else if active {
			if headerBinder.isSuspended {
				headerBinder.resume(forceApply: false)
			} else if invalidate {
				headerBinder.invalidate(forceApply: false)
			}
		} else {
			headerBinder.suspend()
		}
	}

	private var issue: PopularSeriesIssue? {
		guard let number = model.selectedWeeklyIssueNumber else { return model.weeklyIssues.first }
		return model.weeklyIssues.first { $0.number == number }
	}

	private var issueTitle: String {
		(issue?.number ?? model.weeklyConfig?.number).map(PopularSeriesIssue.localizedIssueNumber) ?? HomeVideoFeed.weekly.title
	}

	// Feed pages change the observed item arrays; the header only depends on whether they are empty.
	private var headerState: HeaderState {
		HeaderState(
			selected: selected,
			weeklyIssues: model.weeklyIssues,
			weeklyConfigNumber: model.weeklyConfig?.number,
			selectedWeeklyIssueNumber: model.selectedWeeklyIssueNumber,
			hasWeeklyItems: !model.weeklyItems.isEmpty,
			hasClassicsItems: !model.classicsItems.isEmpty,
			contentSize: traitCollection.preferredContentSizeCategory
		)
	}

	private func applyHeader() {
		guard !closed, selected != .ranking else { return }
		var config = UIButton.Configuration.plain()
		config.image = UIImage(systemName: "chevron.down")
		config.preferredSymbolConfigurationForImage = .init(textStyle: .caption2)
		config.imagePlacement = .trailing
		config.imagePadding = 4
		config.baseForegroundColor = .secondaryLabel
		config.titleLineBreakMode = .byTruncatingTail
		config.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 2)
		let menuFont = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
		config.titleTextAttributesTransformer = .init { incoming in
			var attributes = incoming
			attributes.font = menuFont
			return attributes
		}
		updateTabs()
		applyPlayButtonConfiguration()
		play.isHidden = selected == .weekly ? model.weeklyItems.isEmpty : selected != .classics || model.classicsItems.isEmpty
		play.accessibilityIdentifier = selected == .weekly ? "weeklySeries.playAll" : "mustWatchClassics.playAll"
		menu.isHidden = selected != .weekly || (model.weeklyIssues.isEmpty && model.weeklyConfig?.number == nil)
		guard !menu.isHidden else { menu.menu = nil; return }
		config.title = issueTitle
		menu.menu = UIMenu(children: model.weeklyIssues.map { item in
			let subject = item.subject.trimmingCharacters(in: .whitespacesAndNewlines)
			let title = item.formattedDisplayTitle + (subject.isEmpty ? "" : " • \(subject)")
			return UIAction(title: title, state: model.selectedWeeklyIssueNumber == item.number ? .on : .off) { [weak self] _ in
				guard let self, active, selected == .weekly else { return }
				selectionTask?.cancel()
				selectionTask = Task { [model] in _ = await model.selectWeeklyIssue(number: item.number) }
			}
		})
		menu.configuration = config
	}

	private func applyPlayButtonConfiguration() {
		var config = UIButton.Configuration.plain()
		config.image = UIImage(systemName: "play.circle")
		config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
			pointSize: UIFont.preferredFont(forTextStyle: .title3, compatibleWith: traitCollection).pointSize,
			weight: .regular
		)
		config.baseForegroundColor = .biliAccent
		config.contentInsets = .zero
		play.configuration = config
	}

	private func playSelection() {
		guard active, selected == .weekly || selected == .classics else { return }
		let weekly = selected == .weekly
		let entries = HomeVideoFeed.playlist(weekly ? model.weeklyItems : model.classicsItems)
		guard !entries.isEmpty else { return }
		let title = model.classicsTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		playAll(weekly ? (issue?.formattedDisplayTitle ?? issueTitle) : (title.isEmpty ? selected.title : title), entries)
	}

	func select(_ feed: HomeVideoFeed) {
		guard active, selected != .ranking, selected != feed, Self.popularTabs.contains(feed) else { return }
		selected = feed
		syncHeaderObservation(invalidate: true)
		updateLists()
	}

	func update(environment: UIKitHostEnvironment, layout: HomeLayoutMode, showsHero: Bool = true) {
		guard !closed else { return }
		self.layout = layout
		self.showsHero = showsHero
		self.environment = environment
		loadViewIfNeeded()
		syncHeaderObservation()
		updateLists()
	}

	func setTopFadeEnabled(_ enabled: Bool) {
		topFadeEnabled = enabled
		for feed in lists.values {
			feed.list.setTopFadeEnabled(enabled)
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		update(environment: environment, layout: layout, showsHero: showsHero)
	}

	private func updateLists() {
		if active && lists[selected] == nil {
			let feed = HomeVideoFeedController(feed: selected, model: model, openVideo: openVideo)
			feed.list.setTopFadeEnabled(topFadeEnabled)
			lists[selected] = feed
			addChild(feed.list)
			let child = feed.list.view!
			child.translatesAutoresizingMaskIntoConstraints = false
			content.addSubview(child)
			NSLayoutConstraint.activate([
				child.topAnchor.constraint(equalTo: content.topAnchor), child.bottomAnchor.constraint(equalTo: content.bottomAnchor),
				child.leadingAnchor.constraint(equalTo: content.leadingAnchor), child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			])
			feed.list.didMove(toParent: self)
		}
		for (key, feed) in lists {
			var host = environment
			host.isActive = host.isActive && key == selected
			feed.list.view.isHidden = key != selected
			feed.update(environment: host, layout: layout, showsHero: showsHero)
		}
		let scroll = lists[selected]?.list.collectionView
		if active {
			bindBottomScrollView(scroll)
		} else {
			setContentScrollView(scroll, for: .bottom)
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		lists[selected]?.presentFailure()
	}

	func tearDown() {
		closed = true
		headerBinder.stop()
		selectionTask?.cancel()
		for feed in lists.values {
			feed.tearDown()
			feed.list.willMove(toParent: nil)
			feed.list.view.removeFromSuperview()
			feed.list.removeFromParent()
		}
		lists.removeAll()
	}
}

import UIKit

struct HomeChannelSelection: Equatable {
	private(set) var selected: HomeSection
	private(set) var recent: [HomeSection]

	init(visible: [HomeSection]) {
		selected = visible.first ?? .recommend
		recent = [selected]
	}

	mutating func select(_ section: HomeSection) {
		guard section != selected else { return }
		selected = section
		recent.removeAll { $0 == section }
		recent.append(section)
		if recent.count > 3, let index = recent.firstIndex(where: { $0 != .recommend }) {
			recent.remove(at: index)
		}
	}

	mutating func reconcile(visible: [HomeSection]) {
		if !visible.contains(selected) { select(visible.first ?? .recommend) }
		recent.removeAll { $0 != selected && !visible.contains($0) }
	}
}

struct HomePageHeader: Equatable {
	let visible: [HomeSection]
	let regular: Bool
	let loggedIn: Bool
	let badge: String?
	var reduceTransparency = false
	var theme: AccentTheme? = nil
	var scope: AccentScope = .controls
}

@MainActor
final class HomePageController: UIViewController, UIKitCollectionControllable {
	private let model: HomeViewModel
	private let observation: HomePageObservation?
	private let openMessages: () -> Void
	private let openVideo: (VideoRouteTarget) -> Void
	private let navigate: (Route) -> Void
	private let playAll: (String, [PlaylistQueueEntry]) -> Void
	private let tabs = PillBarView<HomeSection>()
	private let trailing = PageTrailingButton()
	private lazy var compactBell = makeBell(compact: true)
	private lazy var navigationBell = makeBell(compact: false)
	private lazy var navigationItemBell = UIBarButtonItem(customView: navigationBell)
	private lazy var header = UIStackView(arrangedSubviews: [tabs, compactBell])
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 44)
	private let content = UIView()
	private var hostEnvironment: UIKitHostEnvironment?
	private var environment = UIKitHostEnvironment()
	private var state: HomePageHeader?
	private var layout: HomeLayoutMode = .grid
	private var showsHero = true
	private var pages: [HomeSection: any UIKitCollectionControllable] = [:]
	private var closed = false
	private var covered = false
	private var canObserve: Bool {
		!closed && !covered && (hostEnvironment?.isActive ?? false) && (hostEnvironment?.isTabSelected ?? false)
	}
	private(set) var selection: HomeChannelSelection
	private(set) var recommendation: HomeVideoFeedController?

	convenience init(coordinator: AppCoordinator) {
		let observation = HomePageObservation(coordinator: coordinator)
		let model = PerformanceFixture.isEnabled ? PerformanceFixture.makeHomeViewModel() : HomeViewModel()
		self.init(model: model, selection: .init(visible: observation.channels.visibleSections),
				  observation: observation, openMessages: { coordinator.navigate(to: .messages) },
				  openVideo: { coordinator.navigateToVideo($0) },
				  navigate: { coordinator.navigate(to: $0) },
				  playAll: { name, entries in
					  _ = PlaylistQueueLauncher.shared.launch(playlistName: name, entries: entries, coordinator: coordinator)
				  })
	}

	init(model: HomeViewModel, selection: HomeChannelSelection, observation: HomePageObservation? = nil,
		 openMessages: @escaping () -> Void, openVideo: @escaping (VideoRouteTarget) -> Void,
		 navigate: @escaping (Route) -> Void, playAll: @escaping (String, [PlaylistQueueEntry]) -> Void) {
		self.model = model
		self.observation = observation
		self.selection = selection
		self.openMessages = openMessages
		self.openVideo = openVideo
		self.navigate = navigate
		self.playAll = playAll
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private var headerTop: NSLayoutConstraint?
	private var pageInset = AppSpacing.inset

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let margin = FeedColumnPolicy.feedMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
												 divided: view.activeVerticalDivision != nil)
		if pageInset != margin {
			pageInset = margin
			renderHeader()
		}
		let offset = max(0, view.phoneHeaderClearance)
		if headerTop?.constant != offset { headerTop?.constant = offset }
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		view.trackDivisionLayout()
		header.alignment = .center
		header.spacing = AppSpacing.m
		header.isLayoutMarginsRelativeArrangement = true
		header.insetsLayoutMarginsFromSafeArea = false
		for child in [header, content] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		let safe = view.safeAreaLayoutGuide
		let top = header.topAnchor.constraint(equalTo: safe.topAnchor)
		headerTop = top
		NSLayoutConstraint.activate([
			tabHeight,
			// The channel bar owns its height. A child's empty-state fitting
			// size must never grow the header and collapse the feed below it.
			header.layoutMarginsGuide.heightAnchor.constraint(equalTo: tabs.heightAnchor),
			header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			top,
			content.topAnchor.constraint(equalTo: header.bottomAnchor),
			content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
			(page: HomePageController, _) in page.renderHeader()
		}
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (page: HomePageController, _) in
			page.syncInputs()
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if covered, !closed {
			covered = false
			syncObservationState()
			updatePages()
			transitionCoordinator?.notifyWhenInteractionChanges { [weak self] ctx in
				guard let self, ctx.isCancelled, !self.closed else { return }
				self.covered = true
				self.syncObservationState()
				self.updatePages()
			}
		}
		syncInputs()
		syncNavigationItem()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		recommendation?.presentFailure()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		guard !closed, !covered else { return }
		covered = true
		syncObservationState()
		updatePages()
	}

	private func syncObservationState() {
		guard let observation else { return }
		if canObserve {
			observation.resume()
		} else {
			observation.suspend()
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !closed else { return }
		guard let observation else {
			self.environment = environment
			updatePages()
			return
		}
		let first = hostEnvironment == nil
		hostEnvironment = environment
		if first {
			observation.start { [weak self] in self?.syncInputs() }
			loadViewIfNeeded()
		}
		syncObservationState()
		syncInputs()
	}

	private func syncInputs() {
		guard !closed, let observation, var host = hostEnvironment else { return }
		// The scene remounts its root for a new account. Never reactivate the outgoing lists.
		guard observation.currentAccount else { tearDown(); return }
		let input = observation.snapshot(regular: ShellNavigationPolicy.showsSidebar(
			isPad: DeviceCapability.supportsSidebarNavigation, isRegularWidth: traitCollection.horizontalSizeClass == .regular
		))
		host.isTabSelected = host.isTabSelected && input.selected
		let changed = host.isTabSelected != environment.isTabSelected || host.isActive != environment.isActive
			|| host.scrollToTopTick != environment.scrollToTopTick || host.refreshTick != environment.refreshTick
			|| host.bottomSafeAreaInset != environment.bottomSafeAreaInset
			|| host.keyboardDismissMode != environment.keyboardDismissMode
		environment = host
		update(header: input.header, layout: input.layout, showsHero: input.showsHero, hostChanged: changed)
	}

	func update(header next: HomePageHeader, layout: HomeLayoutMode, showsHero: Bool = true, hostChanged: Bool = false) {
		guard !closed else { return }
		loadViewIfNeeded()
		let channelsChanged = state?.visible != next.visible
		let layoutChanged = self.layout != layout || self.showsHero != showsHero
		self.showsHero = showsHero
		self.layout = layout
		if state != next {
			state = next
			if channelsChanged { selection.reconcile(visible: next.visible) }
			renderHeader()
		}
		if channelsChanged || layoutChanged || hostChanged {
			updatePages()
		}
	}

	func select(_ section: HomeSection) {
		guard !closed, state?.visible.contains(section) == true, selection.selected != section else { return }
		selection.select(section)
		if !UIAccessibility.isReduceMotionEnabled {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.16
			content.layer.add(fade, forKey: "homeChannel")
		}
		renderHeader()
		updatePages()
	}

	private func renderHeader() {
		guard !closed, let state else { return }
		let regular = state.regular
		let inset = regular ? AppSpacing.xs : 0
		tabs.configure(entries: state.visible.map { .init(id: $0, title: $0.title) }, selection: selection.selected,
					   style: .sectionTabs, horizontalInset: regular ? pageInset : 0, verticalInset: inset) {
			[weak self] section in self?.select(section)
		}
		tabHeight.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: inset)
		header.directionalLayoutMargins = regular ? .zero : .init(top: AppSpacing.xs, leading: pageInset,
																 bottom: AppSpacing.xs, trailing: pageInset)
		compactBell.isHidden = regular || !state.loggedIn
		let badge = state.loggedIn ? state.badge : nil
		compactBell.update(badge: badge, reduceTransparency: state.reduceTransparency)
		navigationBell.update(badge: badge, reduceTransparency: state.reduceTransparency)
		syncNavigationItem()
	}

	func syncNavigationItem() {
		guard !closed, let state else { return }
		trailing.update(state.regular && state.loggedIn ? navigationItemBell : nil, from: self)
	}

	private func makeBell(compact: Bool) -> HomeUnreadButton {
		let button = HomeUnreadButton(compact: compact)
		button.addAction(UIAction { [weak self] _ in
			guard let self, !closed, let state, state.loggedIn, state.regular != compact,
				  environment.isActive, environment.isTabSelected else { return }
			if let observation {
				guard observation.currentAccount, observation.isLoggedIn(), observation.coordinator.selectedTab == .home else { return }
			}
			openMessages()
		}, for: .touchUpInside)
		return button
	}

	private func updatePages() {
		guard state != nil else { return }
		for key in pages.keys.filter({ !selection.recent.contains($0) }) { removePage(key) }
		let selected = selection.selected
		if pages[selected] == nil {
			let page: any UIKitCollectionControllable
			switch selected {
			case .recommend:
				let controller = HomeVideoFeedController(model: model, openVideo: openVideo)
				recommendation = controller
				page = controller.list
			case .popular, .ranking:
				page = HomeChartsPageController(model: model, ranking: selected == .ranking, openVideo: openVideo, playAll: playAll)
			case .anime, .movies:
				page = HomePGCPageController(model: model, indexType: selected == .anime ? 1 : 2, navigate: navigate)
			}
			pages[selected] = page
			addChild(page)
			let child: UIView = page.view
			child.translatesAutoresizingMaskIntoConstraints = false
			content.addSubview(child)
			NSLayoutConstraint.activate([
				child.topAnchor.constraint(equalTo: content.topAnchor),
				child.bottomAnchor.constraint(equalTo: content.bottomAnchor),
				child.leadingAnchor.constraint(equalTo: content.leadingAnchor),
				child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			])
			page.didMove(toParent: self)
		}
		for (key, page) in pages {
			var host = environment
			host.isActive = host.isActive && !covered && key == selected
			page.view.isHidden = key != selected
			page.view.accessibilityElementsHidden = key != selected
			if key == .recommend {
				recommendation?.update(environment: host, layout: layout, showsHero: showsHero)
			} else if let charts = page as? HomeChartsPageController {
				charts.update(environment: host, layout: layout, showsHero: showsHero)
			} else {
				page.applyHostEnvironment(host)
			}
		}
	}

	private func removePage(_ key: HomeSection) {
		guard let page = pages.removeValue(forKey: key) else { return }
		page.willMove(toParent: nil)
		if key == .recommend {
			recommendation?.tearDown()
			recommendation = nil
		} else {
			page.tearDown()
		}
		page.view.removeFromSuperview()
		page.removeFromParent()
	}

	func tearDown() {
		guard !closed else { return }
		closed = true
		observation?.stop()
		hostEnvironment = nil
		trailing.update(nil, from: self)
		for key in Array(pages.keys) { removePage(key) }
	}
}

private final class HomeUnreadButton: UIButton {
	private let badge = UILabel()
	private let compact: Bool

	init(compact: Bool) {
		self.compact = compact
		super.init(frame: .zero)
		accessibilityLabel = String(localized: "Messages")
		badge.font = .monospacedDigitSystemFont(ofSize: 9, weight: .bold)
		badge.textColor = .white
		badge.textAlignment = .center
		badge.backgroundColor = .systemRed
		badge.layer.cornerRadius = 7
		badge.clipsToBounds = true
		badge.isAccessibilityElement = false
		badge.isHidden = true
		badge.translatesAutoresizingMaskIntoConstraints = false
		addSubview(badge)
		let size = max(44, AppTopBarCircleButton.visualDiameter)
		let width = widthAnchor.constraint(equalToConstant: size)
		width.priority = .defaultHigh
		NSLayoutConstraint.activate([
			width, heightAnchor.constraint(equalToConstant: size),
			badge.heightAnchor.constraint(equalToConstant: 14),
			badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 14),
			badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
			badge.topAnchor.constraint(equalTo: topAnchor, constant: 1),
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func update(badge text: String?, reduceTransparency: Bool) {
		var config = UIButton.Configuration.plain()
		if compact {
			if #available(iOS 26, *), !reduceTransparency {
				config = .glass()
			} else {
				config.background.backgroundColor = .secondarySystemGroupedBackground
				if !reduceTransparency { config.background.visualEffect = UIBlurEffect(style: .systemUltraThinMaterial) }
			}
			config.cornerStyle = .capsule
		}
		config.image = UIImage(systemName: "bell")
		config.preferredSymbolConfigurationForImage = .init(
			pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).pointSize,
			weight: .semibold
		)
		config.baseForegroundColor = .label
		config.contentInsets = .zero
		configuration = config
		let text = text.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
		accessibilityValue = text
		badge.text = text.map { " \($0) " }
		badge.isHidden = text == nil
		bringSubviewToFront(badge)
	}
}

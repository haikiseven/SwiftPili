import Observation
import UIKit

@MainActor
final class HomePGCPageController: UIViewController, UIKitCollectionControllable {
	private enum Tab { case catalog, schedule }

	private let model: HomeViewModel
	private let indexType: Int
	private let navigate: (Route) -> Void
	private let fetchTimeline: BangumiSchedulePageController.Fetch
	private let jump: BangumiEpisodeJumpRequest
	private let tabs = PillBarView<Tab>()
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 0)
	private let filters = PGCIndexFilterBar()
	private let sheet = PageNavigationSheet()
	private let feedbackView = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.empty())
	private let catalog = UIView()
	private let list = PGCFeedCollectionViewController()
	private var schedule: BangumiSchedulePageController?
	private var selectedTab: Tab = .catalog
	private var environment = UIKitHostEnvironment(isActive: false, isTabSelected: false)
	private var observationGeneration = 0
	private var started = false
	private var topFadeEnabled = false
	private var retired = false
	private(set) var loadTask: Task<Void, Never>?
	private(set) var catalogTask: Task<Void, Never>?
	private var followedRetry: Task<Void, Never>?
	private var initialRail: Task<Void, Never>?
	private var awaitingInitialRail = false
	private weak var alert: UIAlertController?
	private var dismissedReceipts: Set<UUID> = []

	private var active: Bool { !retired && environment.isActive && environment.isTabSelected }
	private var catalogActive: Bool { active && selectedTab == .catalog }
	private var anime: Bool { indexType == 1 }
	private var catalogTitle: String { anime ? String(localized: "Anime") : String(localized: "Movies") }
	private var followedTitle: String { anime ? String(localized: "My Anime") : String(localized: "My Shows") }
	private var items: [PGCIndexResult.PGCItem] { anime ? model.animeItems : model.movieItems }
	private var followed: [BangumiFollowResult.FollowedBangumi] { anime ? model.followedAnime : model.followedShows }

	convenience init(model: HomeViewModel, indexType: Int, navigate: @escaping (Route) -> Void) {
		self.init(model: model, indexType: indexType, fetchTimeline: { try await PGCAPI.getTimeline(types: $0) },
				  navigate: navigate)
	}

	init(model: HomeViewModel, indexType: Int, fetchTimeline: @escaping BangumiSchedulePageController.Fetch,
		 jump: BangumiEpisodeJumpRequest = .shared,
		 navigate: @escaping (Route) -> Void) {
		self.model = model
		self.indexType = indexType
		self.fetchTimeline = fetchTimeline
		self.jump = jump
		self.navigate = navigate
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		guard !retired else { return }
		view.backgroundColor = .systemBackground
		view.trackDivisionLayout()
		let safe = view.safeAreaLayoutGuide
		tabs.isHidden = !anime
		tabs.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(tabs)
		NSLayoutConstraint.activate([
			tabs.topAnchor.constraint(equalTo: safe.topAnchor),
			tabs.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			tabs.trailingAnchor.constraint(equalTo: safe.trailingAnchor), tabHeight,
		])
		pin(catalog, in: view, below: tabs)
		filters.translatesAutoresizingMaskIntoConstraints = false
		catalog.addSubview(filters)
		NSLayoutConstraint.activate([
			filters.topAnchor.constraint(equalTo: catalog.topAnchor),
			filters.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			filters.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			filters.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
		])
		filters.onSelectionChange = { [weak self] in self?.applyFilter($0) }
		filters.onOpen = { [weak self] in self?.openFilters() }
		addChild(list)
		pin(list.view, in: catalog, below: filters)
		list.didMove(toParent: self)
		feedbackView.isHidden = true
		pin(feedbackView, in: catalog, below: filters)
		configureTabs()
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
			(page: HomePGCPageController, _) in page.configureTabs()
		}
	}

	private func pin(_ child: UIView, in host: UIView, below header: UIView) {
		child.translatesAutoresizingMaskIntoConstraints = false
		host.addSubview(child)
		NSLayoutConstraint.activate([
			child.topAnchor.constraint(equalTo: header.bottomAnchor),
			child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
			child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
			child.bottomAnchor.constraint(equalTo: host.bottomAnchor),
		])
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		presentFailure()
	}

	private var tabInset = AppSpacing.inset

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let next = FeedColumnPolicy.feedMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
											   divided: view.activeVerticalDivision != nil)
		guard next != tabInset else { return }
		tabInset = next
		configureTabs()
	}

	private func configureTabs() {
		guard anime, !retired else { return }
		tabs.configure(entries: [
			.init(id: .catalog, title: String(localized: "Catalog")),
			.init(id: .schedule, title: String(localized: "Broadcast Schedule")),
		], selection: selectedTab, style: .filterChip, horizontalInset: tabInset,
		   verticalInset: 3) { [weak self] in self?.select($0) }
		tabHeight.constant = tabs.intrinsicBarHeight(for: .filterChip, verticalInset: 3)
	}

	func setTopFadeEnabled(_ enabled: Bool) {
		topFadeEnabled = enabled
		list.setTopFadeEnabled(enabled)
		schedule?.setTopFadeEnabled(enabled)
	}

	private func select(_ next: Tab) {
		guard active, anime, selectedTab != next else { return }
		selectedTab = next
		if next == .schedule, schedule == nil {
			let page = BangumiSchedulePageController(fetch: fetchTimeline, loadFollowed: { [model] force in
				await model.loadAllFollowedSeasonIDs(indexType: 1, forceRefresh: force)
			}, jump: jump, navigate: { [weak self] route in
				guard let self, active, selectedTab == .schedule else { return }
				navigate(route)
			})
			page.setTopFadeEnabled(topFadeEnabled)
			schedule = page
			addChild(page)
			pin(page.view, in: view, below: tabs)
			page.didMove(toParent: self)
		}
		if !UIAccessibility.isReduceMotionEnabled {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.16
			view.layer.add(fade, forKey: "pgcTab")
		}
		catalog.isHidden = selectedTab != .catalog
		catalog.accessibilityElementsHidden = selectedTab != .catalog
		schedule?.view.isHidden = selectedTab != .schedule
		schedule?.view.accessibilityElementsHidden = selectedTab != .schedule
		updateChildren()
		observeVisibleTab()
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !retired else { return }
		let wasActive = active
		let tickChanged = self.environment.scrollToTopTick != environment.scrollToTopTick
		let refreshChanged = self.environment.refreshTick != environment.refreshTick
		self.environment = environment
		loadViewIfNeeded()
		updateChildren()
		if wasActive != active { observeVisibleTab() }
		guard active else { return }
		if !started {
			started = true
			startLoading()
		}
		if selectedTab == .schedule, wasActive {
			if refreshChanged {
				schedule?.triggerProgrammaticRefresh()
			} else if tickChanged {
				schedule?.scrollEpisodesToTop()
			}
		}
		presentFailure()
	}

	private func updateChildren() {
		var host = environment
		host.isActive = catalogActive
		host.onRefresh = nil
		if catalogActive { host.onRefresh = { [weak self] in await self?.refresh() ?? false } }
		list.applyHostEnvironment(host)
		host.isActive = active && selectedTab == .schedule
		host.onRefresh = nil
		schedule?.applyHostEnvironment(host)
		if !catalogActive {
			alert?.dismiss(animated: false)
			sheet.dismiss(animated: false)
		}
		let scroll = selectedTab == .schedule ? schedule?.contentScrollView(for: .bottom) : list.collectionView
		if active {
			bindBottomScrollView(scroll)
		} else {
			setContentScrollView(scroll, for: .bottom)
		}
	}

	private func observeVisibleTab() {
		observationGeneration &+= 1
		guard active else { return }
		let generation = observationGeneration
		withObservationTracking {
			_ = AccentStore.shared.theme
			_ = AccentStore.shared.scope
			if selectedTab == .schedule {
				_ = model.followedSeasonIDs
			} else {
				// Revisions are observation-ignored; subscribe to the arrays, then map only changed revisions.
				_ = items
				_ = followed
				_ = model.pgcCondition(for: indexType)
				_ = model.pgcFilterSelection(for: indexType)
				_ = model.feedback(for: .pgc(indexType))
				_ = model.feedback(for: .followed(indexType))
			}
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, generation == self.observationGeneration else { return }
				self.observeVisibleTab()
			}
		}
		configureTabs()
		if selectedTab == .schedule {
			schedule?.update(followedIDs: model.followedSeasonIDs,
							 accent: .init(theme: AccentStore.shared.theme, scope: AccentStore.shared.scope))
		} else {
			renderCatalog()
		}
	}

	private func startLoading() {
		FeedPerformanceSignposts.screenAdmission(.home)
		let railFeedback = model.feedback(for: .followed(indexType))
		let feed = model.feedback(for: .pgc(indexType))
		let needsRail = followed.isEmpty && !railFeedback.hasSucceeded && !railFeedback.isLoading && railFeedback.failure == nil
		let needsFeed = items.isEmpty && !feed.hasSucceeded && !feed.isLoading && feed.failure == nil
		// The first catalog page waits for the rail so the rail and catalog header never push it down later.
		awaitingInitialRail = needsRail
		let rail: Task<Void, Never>? = needsRail ? Task { [weak self, model, indexType] in
			guard !Task.isCancelled else { return }
			// The model checks the current account (including the signed-out case).
			await model.loadFollowedBangumi(indexType: indexType)
			self?.awaitingInitialRail = false
			self?.renderCatalog()
		} : nil
		initialRail = rail
		loadTask = Task { [weak self, model, indexType] in
			guard !Task.isCancelled else { return }
			async let conditions: Void = model.loadPGCConditions(indexType: indexType)
			if needsFeed { await model.loadPGC(indexType: indexType) }
			await rail?.value
			await conditions
			guard !Task.isCancelled else { return }
			self?.loadTask = nil
			self?.renderCatalog()
		}
	}

	func refresh() async -> Bool {
		guard catalogActive, !Task.isCancelled else { return false }
		async let rail: Void = model.loadFollowedBangumi(indexType: indexType)
		async let conditions: Void = model.loadPGCConditions(indexType: indexType)
		await model.refreshPGC(indexType: indexType)
		_ = await (rail, conditions)
		guard catalogActive, !Task.isCancelled else { return false }
		renderCatalog()
		return model.feedback(for: .pgc(indexType)).failure == nil
	}

	private func runCatalog(_ operation: @escaping @MainActor (HomeViewModel, Int) async -> Void) {
		catalogTask?.cancel()
		catalogTask = Task { [weak self, model, indexType] in
			guard !Task.isCancelled else { return }
			await operation(model, indexType)
			guard !Task.isCancelled else { return }
			self?.catalogTask = nil
			self?.renderCatalog()
		}
	}

	private func paginate() {
		guard catalogActive, !items.isEmpty, model.feedback(for: .pgc(indexType)).failure == nil,
			  catalogTask == nil else { return }
		runCatalog { await $0.loadPGC(indexType: $1) }
	}

	private func openFilters() {
		guard catalogActive, let condition = model.pgcCondition(for: indexType) else { return }
		let selection = model.pgcFilterSelection(for: indexType)
		let editor = PGCIndexFilterSheet(condition: condition, selection: selection) { [weak self] in
			self?.sheet.dismiss()
		}
		// The same cleanup runs for Done and interactive dismissal.
		sheet.present(editor, from: self, detents: [.medium(), .large()]) { [weak self] in
			guard let self, catalogActive else { return }
			if editor.draft != selection { applyFilter(editor.draft) }
			else { presentFailure() }
		}
	}

	private func applyFilter(_ selection: PGCIndexFilterSelection) {
		guard catalogActive, selection != model.pgcFilterSelection(for: indexType) else { return }
		list.scrollToTop(animated: !UIAccessibility.isReduceMotionEnabled)
		runCatalog { await $0.updatePGCFilterSelection(selection, for: $1) }
	}

	private func renderCatalog() {
		guard catalogActive else { return }
		let feedback = model.feedback(for: .pgc(indexType))
		let holdsItems = awaitingInitialRail && followed.isEmpty && !items.isEmpty
		let placeholder = holdsItems || feedback.showsPlaceholder(hasContent: !items.isEmpty)
		let empty = items.isEmpty && !placeholder
		filters.configure(condition: model.pgcCondition(for: indexType), selection: model.pgcFilterSelection(for: indexType))
		feedbackView.isHidden = !empty
		list.view.isHidden = empty
		list.view.accessibilityElementsHidden = empty
		if empty { showEmpty(failure: feedback.failure) }
		list.update(PGCFeedConfiguration(
			followedTitle: followedTitle, catalogTitle: catalogTitle,
			followedItems: followed, followedRevision: anime ? model.followedAnimeRevision : model.followedShowsRevision,
			items: holdsItems ? [] : items,
			itemsRevision: holdsItems ? UInt64.max : (anime ? model.animeRevision : model.movieRevision),
			placeholderCount: placeholder ? 6 : 0,
			placeholderLabel: String(format: String(localized: "Loading %@"), catalogTitle),
			onLastAppear: { [weak self] in self?.paginate() },
			onSelectBangumi: { [weak self] id, zoom in
				guard let self, catalogActive, feedbackView.isHidden, id > 0 else { return }
				navigate(.bangumiDetail(id, zoom: zoom))
			}
		))
		list.didFinishHostUpdate()
		presentFailure()
	}

	private func showEmpty(failure: HomeFeedFailure?) {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		if let failure {
			config.image = UIImage(systemName: "wifi.exclamationmark")
			config.text = String(localized: "Load Failed")
			config.secondaryText = "\(catalogTitle)\n\(failure.message)"
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retry(failure) }
		} else {
			config.image = UIImage(systemName: "rectangle.stack")
			config.text = String(localized: "No Videos")
			config.secondaryText = catalogTitle
		}
		feedbackView.tintColor = .biliAccent
		feedbackView.configuration = config
	}

	private func presentFailure() {
		guard catalogActive, feedbackView.isHidden, viewIfLoaded?.window != nil,
			  alert == nil, presentedViewController == nil, libraryNavigationOwner?.presentedViewController == nil else { return }
		let primary = model.feedback(for: .pgc(indexType)).failure
		let secondary = model.feedback(for: .followed(indexType)).failure
		guard let failure = [primary, secondary].compactMap({ $0 }).first(where: { !dismissedReceipts.contains($0.receipt) }) else { return }
		let title = failure.key == .pgc(indexType) ? catalogTitle : followedTitle
		let alert = UIAlertController(title: String(localized: "Load Failed"), message: "\(title)\n\(failure.message)",
									  preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Retry"), style: .default) { [weak self] _ in
			self?.finishAlert(failure, retrying: true)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Dismiss"), style: .cancel) { [weak self] _ in
			self?.finishAlert(failure, retrying: false)
		})
		self.alert = alert
		present(alert, animated: true)
	}

	private func finishAlert(_ failure: HomeFeedFailure, retrying: Bool) {
		dismissedReceipts.insert(failure.receipt)
		let transition = alert?.transitionCoordinator
		alert = nil
		if retrying { retry(failure) }
		if let transition {
			transition.animate(alongsideTransition: nil) { [weak self] _ in self?.presentFailure() }
		} else {
			presentFailure()
		}
	}

	private func retry(_ failure: HomeFeedFailure) {
		guard catalogActive, model.feedback(for: failure.key).failure == failure else { return }
		if failure.key == .followed(indexType) {
			followedRetry?.cancel()
			followedRetry = Task { [model] in
				guard !Task.isCancelled else { return }
				await model.retry(failure)
			}
		} else {
			runCatalog { model, _ in await model.retry(failure) }
		}
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		observationGeneration &+= 1
		loadTask?.cancel()
		loadTask = nil
		catalogTask?.cancel()
		catalogTask = nil
		followedRetry?.cancel()
		followedRetry = nil
		initialRail?.cancel()
		initialRail = nil
		guard isViewLoaded else { return }
		updateChildren()
		for case let child as any UIKitCollectionControllable in children {
			child.tearDown()
			child.willMove(toParent: nil)
			child.view.removeFromSuperview()
			child.removeFromParent()
		}
		schedule = nil
	}
}

private extension BangumiSchedulePageController {
	// The existing schedule host handles status-bar taps but not tab-reselection ticks.
	func scrollEpisodesToTop() {
		guard let list = children.first(where: { $0 is BangumiScheduleCollectionController }),
			  let collection = list.viewIfLoaded?.subviews.compactMap({ $0 as? UICollectionView }).first else { return }
		collection.setContentOffset(CGPoint(x: -collection.adjustedContentInset.left, y: -collection.adjustedContentInset.top),
									animated: !UIAccessibility.isReduceMotionEnabled)
	}

	func triggerProgrammaticRefresh() {
		guard let list = children.first(where: { $0 is BangumiScheduleCollectionController }) as? BangumiScheduleCollectionController else {
			return
		}
		list.triggerProgrammaticRefresh()
	}
}

import Observation
import UIKit

@MainActor
final class LiveListPageController: UIViewController, UIKitCollectionControllable {
	private let model: LiveListViewModel
	private let isLoggedIn: () -> Bool
	private let openRoom: (Int, RouteZoomSource) -> Void
	private let header = LiveListHeader()
	private let container = UIView()
	private let sheet = PageNavigationSheet()
	private let trailing = PageTrailingButton()
	private lazy var allAreasItem: UIBarButtonItem = {
		let item = UIBarButtonItem(image: UIImage(systemName: "square.grid.2x2"), primaryAction: UIAction {
			[weak self] _ in self?.showAreas()
		})
		item.tintColor = .label
		item.accessibilityLabel = String(localized: "All Tags")
		return item
	}()
	private var environment = UIKitHostEnvironment()
	private var feeds: [LiveSection: LiveFeedCollectionViewController] = [:]
	private var recent: [LiveSection] = []
	private var active: LiveSection?
	private let headerBinder = ObservationBinder<Void>()
	private let feedBinder = ObservationBinder<Void>()
	private var covered = false
	private var canRenderFeed: Bool { !retired && !covered && environment.isActive && environment.isTabSelected }
	private var lastFailure: UUID?
	private var retired = false
	private var gate = FeedLoadAdmission()
	private var catalogTask: Task<Void, Never>?
	private(set) var pageTask: Task<Bool, Never>?

	convenience init(model: LiveListViewModel, isLoggedIn: @escaping () -> Bool, openRoom: @escaping (Int) -> Void) {
		self.init(model: model, isLoggedIn: isLoggedIn, openRoomWithZoom: { room, _ in openRoom(room) })
	}

	init(model: LiveListViewModel, isLoggedIn: @escaping () -> Bool,
		 openRoomWithZoom: @escaping (Int, RouteZoomSource) -> Void) {
		self.model = model
		self.isLoggedIn = isLoggedIn
		self.openRoom = openRoomWithZoom
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private var headerTop: NSLayoutConstraint?

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let offset = max(0, view.phoneHeaderClearance)
		if headerTop?.constant != offset { headerTop?.constant = offset }
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		let stack = UIStackView(arrangedSubviews: [header, container])
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		let safe = view.safeAreaLayoutGuide
		let top = stack.topAnchor.constraint(equalTo: safe.topAnchor)
		headerTop = top
		NSLayoutConstraint.activate([
			top, stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor), stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
		])
		header.onSelect = { [weak self] in self?.select($0) }
		header.onShowAreas = { [weak self] in self?.showAreas() }
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
			(page: LiveListPageController, _) in page.updateHeader()
		}
		observeHeader()
		syncFeedObservation()
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		if covered {
			covered = false
			for (section, feed) in feeds { applyEnvironment(to: feed, section: section, selected: section == active) }
			syncFeedObservation()
			transitionCoordinator?.notifyWhenInteractionChanges { [weak self] ctx in
				guard let self, ctx.isCancelled, !self.retired else { return }
				self.covered = true
				self.headerBinder.suspend()
				self.feedBinder.suspend()
				for (section, feed) in self.feeds {
					self.applyEnvironment(to: feed, section: section, selected: section == self.active)
				}
			}
		}
		updateHeader()
		FeedPerformanceSignposts.screenAdmission(.liveList)
		if !model.hasLoadedPage, model.loadFailure == nil { start(.initial) }
		if catalogTask == nil {
			catalogTask = Task { [weak self, model, pageTask] in
				await model.loadAreas()
				_ = await pageTask?.value
				guard let self, !Task.isCancelled, !self.retired else { return }
				if self.canRenderFeed && UIKitPrefetchCoordinator.allowsCrossPagePreload(for: self.environment.sceneID) {
					model.warmAdjacentSections(isLoggedIn: self.isLoggedIn())
				}
				self.catalogTask = nil
			}
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		updateHeader()
		presentFailure()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		covered = true
		headerBinder.suspend()
		feedBinder.suspend()
		for (section, feed) in feeds { applyEnvironment(to: feed, section: section, selected: section == active) }
	}

	private func observeHeader() {
		guard !retired else { return }
		if !headerBinder.isActive {
			headerBinder.start(initiallySuspended: !canRenderFeed, derive: { [model] in
				_ = model.section
				_ = model.areas
			}, apply: { [weak self] _, _ in
				self?.updateHeader()
			})
		} else if canRenderFeed {
			headerBinder.resume(forceApply: true)
		} else {
			headerBinder.suspend()
		}
	}

	private func updateHeader() {
		guard !retired else { return }
		let usesNavigationBarAreas = ShellNavigationPolicy.showsSidebar(
			isPad: DeviceCapability.supportsSidebarNavigation,
			isRegularWidth: traitCollection.horizontalSizeClass == .regular
		)
		trailing.update(usesNavigationBarAreas ? allAreasItem : nil, from: self)
		header.configure(
			section: model.section,
			areas: model.areas,
			loggedIn: isLoggedIn(),
			showsInlineAreas: !usesNavigationBarAreas,
			reduceTransparency: UIAccessibility.isReduceTransparencyEnabled
		)
		if let page = sheet.root as? LiveAreaPageController { configureAreas(page) }
	}

	private func showAreas() {
		guard !retired, sheet.root == nil else { return }
		let page = LiveAreaPageController(initialParentID: model.section.parentID)
		configureAreas(page)
		sheet.present(page, from: self, form: false, detents: [.large()], cleanup: {})
	}

	private func configureAreas(_ page: LiveAreaPageController) {
		page.update(areas: model.areas, selectedSection: model.section, onSelect: { [weak self] section in
			self?.sheet.dismiss()
			self?.select(section)
		}, onDone: { [weak self] in
			self?.sheet.dismiss { [weak self] in self?.presentFailure() }
		})
	}

	func select(_ section: LiveSection) {
		guard !retired, section != model.section, section != .follows || isLoggedIn() else { return }
		pageTask?.cancel()
		pageTask = nil
		gate.supersede()
		let needsLoad = model.selectSection(section)
		syncFeedObservation(forceApply: true)
		if needsLoad { start(.initial) }
	}

	private func syncFeedObservation(forceApply: Bool = false) {
		guard !retired else { return }
		if canRenderFeed {
			observeHeader()
			if !feedBinder.isActive {
				feedBinder.start(derive: { [model] in
					let section = model.section
					let state = model.state(for: section)
					_ = state.cards
					_ = state.isLoading
					_ = state.hasLoadedPage
					_ = state.loadFailure
					_ = state.hasMore
				}, apply: { [weak self] _, _ in
					self?.renderFeed()
				})
			} else if feedBinder.isSuspended {
				feedBinder.resume(forceApply: true)
			} else if forceApply {
				feedBinder.invalidate(forceApply: true)
			}
		} else {
			headerBinder.suspend()
			feedBinder.suspend()
		}
	}

	private func activate(_ section: LiveSection) -> LiveFeedCollectionViewController {
		if active == section, let feed = feeds[section] { return feed }
		if let active, let old = feeds[active] {
			old.view.isHidden = true
			applyEnvironment(to: old, section: active, selected: false)
			if !UIAccessibility.isReduceMotionEnabled {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = 0.16
				container.layer.add(fade, forKey: "section")
			}
		}
		active = section
		recent.removeAll { $0 == section }
		recent.append(section)
		if recent.count > 3, let evicted = recent.first(where: { $0 != .recommended }) {
			recent.removeAll { $0 == evicted }
			if let feed = feeds.removeValue(forKey: evicted) { detach(feed) }
		}
		let feed = feeds[section] ?? LiveFeedCollectionViewController()
		if feed.parent == nil {
			feed.setTopFadeEnabled(true)
			feeds[section] = feed
			addChild(feed)
			let content = feed.view!
			content.translatesAutoresizingMaskIntoConstraints = false
			container.addSubview(content)
			NSLayoutConstraint.activate([
				content.leadingAnchor.constraint(equalTo: container.leadingAnchor), content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
				content.topAnchor.constraint(equalTo: container.topAnchor), content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
			])
			feed.didMove(toParent: self)
		}
		feed.view.isHidden = false
		bindBottomScrollView(feed.collectionView)
		applyEnvironment(to: feed, section: section, selected: true)
		return feed
	}

	private func renderFeed() {
		let section = model.section
		let state = model.state(for: section)
		let feed = activate(section)
		let failure = state.loadFailure
		let empty = state.cards.isEmpty
		let loading = empty && (state.isLoading || (!state.hasLoadedPage && failure == nil))
		feed.update(state: state, loading: loading, onLastAppear: { [weak self] in
			guard let self, self.acceptsInput(section), self.model.loadFailure == nil else { return }
			self.start(.pagination)
		}, onSelectRoom: { [weak self] room, zoom in
			guard let self, self.acceptsInput(section) else { return }
			self.openRoom(room, zoom)
		})
		if empty && !loading {
			var config = UIContentUnavailableConfiguration.empty()
			config.background = .clear()
			if let failure {
				config.text = String(localized: "Couldn't Load")
				config.secondaryText = failure.message
				config.image = UIImage(systemName: "exclamationmark.triangle")
				config.button = .filled()
				config.button.title = String(localized: "Retry")
				config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retry(failure, section: section) }
			} else if section == .follows {
				config.text = String(localized: "No Followed Streamers")
				config.secondaryText = String(localized: "Streamers you follow show up here.")
				config.image = UIImage(systemName: "heart")
			} else {
				config.text = String(localized: "No Live Streams")
				config.image = UIImage(systemName: "video")
			}
			let feedback = UIContentUnavailableView(configuration: config)
			feedback.tintColor = .biliAccent
			feed.collectionView.backgroundView = feedback
		} else {
			feed.collectionView.backgroundView = nil
		}
		feed.didFinishHostUpdate()
		presentFailure()
	}

	private func acceptsInput(_ section: LiveSection) -> Bool {
		canRenderFeed && section == model.section
	}

	private func presentFailure() {
		let section = model.section
		guard acceptsInput(section), let failure = model.loadFailure, !model.liveCards.isEmpty,
			  failure.id != lastFailure, viewIfLoaded?.window != nil, sheet.root == nil,
			  presentedViewController == nil, libraryNavigationOwner?.presentedViewController == nil else { return }
		lastFailure = failure.id
		let alert = UIAlertController(title: String(localized: "Couldn't Load"), message: failure.message, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Retry"), style: .default) { [weak self] _ in
			self?.retry(failure, section: section)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Dismiss"), style: .cancel))
		present(alert, animated: true)
	}

	private func retry(_ failure: LiveListViewModel.LoadFailure, section: LiveSection) {
		guard acceptsInput(section), model.canRetry(failure) else { return }
		start(failure.retriesRefresh ? .refresh : .pagination)
	}

	@discardableResult
	private func start(_ kind: FeedLoadKind) -> Task<Bool, Never>? {
		guard !retired, !gate.hasInFlight, !model.isLoading else { return nil }
		let cursor = model.paginationAdmissionCursor
		let token: FeedLoadToken
		if kind == .refresh {
			token = gate.supersedeAndAdmit(kind: kind, cursor: "page:1")
		} else if let admitted = gate.admit(kind: kind, cursor: cursor) {
			token = admitted
		} else {
			FeedPerformanceSignposts.duplicateSuppressed(.liveList, kind: kind, generation: gate.generation,
														 count: gate.duplicateSuppressionCount)
			return nil
		}
		let page = kind == .refresh ? 1 : model.state(for: model.section).page
		let task = Task { [weak self, model] in
			let id = FeedPerformanceSignposts.begin(screen: .liveList, kind: kind, generation: token.generation, page: page)
			let loaded = kind == .refresh ? await model.refresh() : await model.load()
			let current = self?.gate.isCurrent(token) == true
			self?.gate.finish(token, succeeded: loaded)
			if current { self?.pageTask = nil }
			FeedPerformanceSignposts.end(id, screen: .liveList, kind: kind, generation: token.generation, page: page,
				outcome: current ? (loaded ? .success : .failed) : .superseded, count: model.liveCards.count)
			return current && loaded
		}
		pageTask = task
		return task
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !retired else { return }
		let wasActive = canRenderFeed
		self.environment = environment
		loadViewIfNeeded()
		if canRenderFeed != wasActive { syncFeedObservation() }
		for (section, feed) in feeds { applyEnvironment(to: feed, section: section, selected: section == active) }
		presentFailure()
	}

	private func applyEnvironment(to feed: LiveFeedCollectionViewController, section: LiveSection, selected: Bool) {
		var env = environment
		env.isActive = selected && environment.isActive && !covered
		env.onRefresh = { [weak self] in
			guard let self, self.acceptsInput(section), let task = self.start(.refresh) else { return false }
			return await task.value
		}
		feed.applyHostEnvironment(env)
	}

	private func detach(_ feed: LiveFeedCollectionViewController) {
		feed.tearDown()
		feed.willMove(toParent: nil)
		feed.view.removeFromSuperview()
		feed.removeFromParent()
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		headerBinder.stop()
		feedBinder.stop()
		gate.supersede()
		catalogTask?.cancel()
		pageTask?.cancel()
		model.cancelLoads()
		sheet.dismiss(animated: false)
		trailing.update(nil, from: self)
		for feed in feeds.values { detach(feed) }
		feeds.removeAll()
	}
}

import UIKit

@MainActor
final class HomeVideoFeedController {
	let feed: HomeVideoFeed
	let list = HomeFeedCollectionViewController()
	private let model: HomeViewModel
	private let openVideo: (VideoRouteTarget) -> Void
	private let canPreload: (@MainActor (UUID?) -> Bool)
	private let preloadPopular: @MainActor () async -> Void
	private var layout: HomeLayoutMode = .grid
	private var showsHero = true
	private var environment = UIKitHostEnvironment()
	private var revision: UInt64?
	private var appendSequence: UUID?
	private var sections: [HomeFeedSectionData] { list.rawSections }
	private var presentedReceipt: UUID?
	private weak var alert: UIAlertController?
	private let binder = ObservationBinder<Void>()
	private var started = false
	private var preloadStarted = false
	private var closed = false
	private(set) var loadTask: Task<Void, Never>?
	private(set) var preloadTask: Task<Void, Never>?

	init(feed: HomeVideoFeed = .recommended, model: HomeViewModel, openVideo: @escaping (VideoRouteTarget) -> Void,
		 canPreload: (@MainActor () -> Bool)? = nil,
		 preloadPopular: (@MainActor () async -> Void)? = nil) {
		self.canPreload = canPreload.map { fn in { @MainActor _ in fn() } }
			?? { @MainActor in UIKitPrefetchCoordinator.allowsCrossPagePreload(for: $0) }
		self.feed = feed
		self.model = model
		self.openVideo = openVideo
		self.preloadPopular = preloadPopular ?? { await model.loadPopular() }
	}

	private var active: Bool { !closed && environment.isActive && environment.isTabSelected }

	func update(environment: UIKitHostEnvironment, layout: HomeLayoutMode, showsHero: Bool = true) {
		guard !closed else { return }
		let wasActive = started && active
		let layoutChanged = self.layout != layout || self.showsHero != showsHero
		self.showsHero = showsHero
		self.layout = layout
		self.environment = environment
		self.environment.onRefresh = { [weak self] in await self?.refresh() ?? false }
		list.loadViewIfNeeded()
		list.applyHostEnvironment(self.environment)
		guard active else {
			binder.suspend()
			if !preloadStarted {
				preloadTask?.cancel()
				preloadTask = nil
			}
			alert?.dismiss(animated: false)
			return
		}
		if !started {
			started = true
			observeModel()
			FeedPerformanceSignposts.screenAdmission(.home)
		} else if !wasActive {
			binder.resume(forceApply: true)
		} else if layoutChanged {
			render()
		}
		if !wasActive { loadIfNeeded() }
	}

	private func loadIfNeeded() {
		let feedback = model.feedback(for: feed.key)
		guard feedback.failure == nil, !feedback.isLoading else { return }
		if feed == .recommended {
			if model.needsInitialRecommendedLoad { load { await $0.loadInitialRecommendedIfNeeded() } }
			return
		}
		guard sections.isEmpty, !feedback.hasSucceeded else { return }
		load { [feed] model in
			switch feed {
			case .popular: await model.loadPopular()
			case .weekly: await model.loadWeeklySeries()
			case .classics: await model.loadMustWatchClassics()
			case .ranking: await model.loadRanking()
			case .recommended: break
			}
		}
	}

	private func observeModel() {
		binder.start(derive: { [model, feed] in
			_ = feed.revision(in: model)
			_ = model.feedback(for: feed.key)
			if feed == .ranking { _ = model.selectedRankingPartition }
			_ = CoverPresentationStore.shared.presentation
		}, apply: { [weak self] _, _ in
			self?.render()
			self?.schedulePreloadIfNeeded()
		})
	}

	private var popularIsIdle: Bool {
		let feedback = model.feedback(for: .popular)
		return model.popularItems.isEmpty && !feedback.hasSucceeded && !feedback.isLoading && feedback.failure == nil
	}

	private func schedulePreloadIfNeeded() {
		guard active, !PerformanceFixture.isEnabled, feed == .recommended, preloadTask == nil,
			  !preloadStarted, canPreload(environment.sceneID),
			  model.feedback(for: .recommended).hasSucceeded, popularIsIdle else { return }
		preloadTask = Task { [weak self, preloadPopular] in
			try? await Task.sleep(for: .milliseconds(350))
			guard !Task.isCancelled, let self, active, popularIsIdle else { return }
			guard canPreload(environment.sceneID) else {
				preloadTask = nil
				return
			}
			preloadStarted = true
			await preloadPopular()
		}
	}

	private func load(_ operation: @escaping @MainActor (HomeViewModel) async -> Void) {
		guard active, loadTask == nil else { return }
		loadTask = Task { [weak self, model] in
			guard !Task.isCancelled else { return }
			await operation(model)
			guard let self, !Task.isCancelled else { return }
			loadTask = nil
			render()
			schedulePreloadIfNeeded()
		}
	}

	private func paginate() {
		guard active, model.feedback(for: feed.key).failure == nil else { return }
		switch feed {
		case .recommended: load { await $0.loadRecommended() }
		case .popular: load { await $0.loadPopular() }
		default: break
		}
	}

	func retry(_ failure: HomeFeedFailure) {
		guard failure == model.feedback(for: feed.key).failure else { return }
		load { await $0.retry(failure) }
	}

	func refresh() async -> Bool {
		guard active, !Task.isCancelled else { return false }
		loadTask?.cancel()
		loadTask = nil
		let published: Bool
		switch feed {
		case .recommended:
			if case .published = await model.refresh() { published = true } else { published = false }
		case .popular: published = await model.refreshPopular()
		case .weekly: published = await model.loadWeeklySeries(forceRefresh: true)
		case .classics: published = await model.loadMustWatchClassics(forceRefresh: true)
		case .ranking: published = await model.loadRanking()
		}
		guard active, !Task.isCancelled else { return false }
		render()
		return published
	}

	private func render() {
		guard active else { return }
		let trace = FeedPerformanceSignposts.start("HomeRender")
		defer { FeedPerformanceSignposts.finish("HomeRender", trace) }
		let current = feed.revision(in: model)
		var next = sections
		var tail: [HomeFeedItemData]?
		if revision != current {
			let source = model.recommendationFeed
			if feed == .recommended, appendSequence == source.appendSequence, !sections.isEmpty,
			   source.items.count >= list.orderedItemIDs.count {
				tail = source.items.dropFirst(list.orderedItemIDs.count).map(HomeVideoFeed.recommendedRow)
				if let tail, !tail.isEmpty { next[next.count - 1].items.append(contentsOf: tail) }
			} else if feed == .popular, !sections.isEmpty, !list.orderedItemIDs.isEmpty,
					  appendSequence == model.popularAppendSequence,
					  model.popularItems.count > list.orderedItemIDs.count {
				tail = model.popularItems.dropFirst(list.orderedItemIDs.count).map(HomeVideoFeed.popularRow)
				if let tail, !tail.isEmpty { next[next.count - 1].items.append(contentsOf: tail) }
			} else {
				next = feed.sections(in: model)
			}
			if feed == .recommended { appendSequence = source.appendSequence }
			if feed == .popular { appendSequence = model.popularAppendSequence }
			revision = current
		}
		let feedback = model.feedback(for: feed.key)
		let title = feed.title
		let badge = feed == .ranking ? model.selectedRankingPartition.label : title
		let skeletons = feed == .recommended || feed == .popular ? HomeFeedPlaceholder.count : 7
		let placeholder = feedback.showsPlaceholder(hasContent: !next.isEmpty)
		list.update(HomeFeedConfiguration(
			sections: next, contentRevision: revision, layoutMode: feed == .ranking ? .list : layout,
			showsHero: showsHero,
			coverPresentation: CoverPresentationStore.shared.presentation,
			placeholderCount: placeholder ? skeletons : 0,
			placeholderLabel: String(format: String(localized: "Loading %@"), title), heroBadge: badge,
			topInset: feed == .recommended ? UIKitFeedLayoutMetrics.topInset : UIKitFeedLayoutMetrics.subBarTopInset,
			onLastAppear: { [weak self] in self?.paginate() },
			onSelectVideo: { [weak self] target in
				guard let self, active else { return }
				openVideo(target)
			}
		), appended: tail)
		list.collectionView.backgroundView = sections.isEmpty && !placeholder ? emptyView(feedback, title: title) : nil
		list.didFinishHostUpdate()
		presentFailure()
	}

	private func emptyView(_ feedback: HomeFeedFeedback, title: String) -> UIContentUnavailableView {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		if let failure = feedback.failure {
			config.image = UIImage(systemName: "wifi.exclamationmark")
			config.text = String(localized: "Load Failed")
			config.secondaryText = "\(title)\n\(failure.message)"
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retry(failure) }
		} else {
			config.image = UIImage(systemName: "rectangle.stack")
			config.text = String(localized: "No Videos")
			config.secondaryText = title
		}
		let feedbackView = UIContentUnavailableView(configuration: config)
		feedbackView.tintColor = .biliAccent
		return feedbackView
	}

	func presentFailure() {
		guard active, !sections.isEmpty, let failure = model.feedback(for: feed.key).failure,
			  failure.receipt != presentedReceipt, list.viewIfLoaded?.window != nil,
			  list.presentedViewController == nil, list.libraryNavigationOwner?.presentedViewController == nil else { return }
		let alert = UIAlertController(title: String(localized: "Load Failed"),
									  message: "\(feed.title)\n\(failure.message)", preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Retry"), style: .default) { [weak self] _ in
			self?.retry(failure)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Dismiss"), style: .cancel))
		presentedReceipt = failure.receipt
		self.alert = alert
		list.present(alert, animated: true)
	}

	func tearDown() {
		closed = true
		binder.stop()
		loadTask?.cancel()
		loadTask = nil
		preloadTask?.cancel()
		preloadTask = nil
		alert?.dismiss(animated: false)
		list.tearDown()
	}
}

import UIKit

struct ScheduleAccentToken: Equatable {
	let theme: AccentTheme?
	let scope: AccentScope
}

@MainActor
final class BangumiSchedulePageController: UIViewController, UIKitCollectionControllable {
	typealias Fetch = @MainActor (Int) async throws -> [PGCTimelineDay]

	private struct Week {
		var days: [PGCTimelineDay] = []
		var selectedID: String?
		var error: String?
		var loading = false

		var selectedDay: PGCTimelineDay? { days.first { $0.id == selectedID } }

		mutating func replace(with timeline: [PGCTimelineDay]) {
			days = BangumiScheduleWindow.selectWeekDays(from: timeline)
			if selectedDay == nil {
				selectedID = BangumiScheduleWindow.defaultSelectedDayID(in: days)
			}
		}
	}

	private let fetch: Fetch
	private let loadFollowed: @MainActor (Bool) async -> Void
	private let jump: BangumiEpisodeJumpRequest
	private let navigate: (Route) -> Void
	private let categories = PillBarView<BangumiTimelineCategory>()
	private lazy var categoryHeight = categories.heightAnchor.constraint(equalToConstant: 34)
	private let dates = BangumiScheduleDayStrip()
	private lazy var header = UIStackView(arrangedSubviews: [categories, dates])
	private let list = BangumiScheduleCollectionController()
	private let feedback = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.loading())
	private var category: BangumiTimelineCategory = .anime
	private var weeks: [BangumiTimelineCategory: Week] = [:]
	private var tasks: [BangumiTimelineCategory: Task<Void, Never>] = [:]
	private var followedIDs: Set<Int> = []
	private var accent = ScheduleAccentToken(theme: AccentStore.shared.theme, scope: AccentStore.shared.scope)
	private var closed = false

	var loadTask: Task<Void, Never>? { tasks[category] }

	init(
		fetch: @escaping Fetch = { try await PGCAPI.getTimeline(types: $0) },
		loadFollowed: @escaping @MainActor (Bool) async -> Void,
		jump: BangumiEpisodeJumpRequest = .shared,
		navigate: @escaping (Route) -> Void
	) {
		self.fetch = fetch
		self.loadFollowed = loadFollowed
		self.jump = jump
		self.navigate = navigate
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		view.trackDivisionLayout()
		header.directionalLayoutMargins = .zero
		header.isLayoutMarginsRelativeArrangement = true
		header.axis = .vertical
		header.spacing = AppSpacing.s
		addChild(list)
		let listView: UIView = list.view
		for child in [header, listView] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		let safe = view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			header.topAnchor.constraint(equalTo: safe.topAnchor, constant: AppSpacing.s),
			categoryHeight,
			listView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: AppSpacing.s),
			listView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			listView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			listView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		list.didMove(toParent: self)
		setContentScrollView(list.contentScrollView(for: .bottom), for: .bottom)
		dates.onSelect = { [weak self] id in self?.selectDay(id) }
		list.onRefresh = { [weak self] in self?.load(force: true) }
		list.onSelectEpisodeWithZoom = { [weak self] episode, zoom in self?.openEpisode(episode, zoom: zoom) }
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
			(page: BangumiSchedulePageController, _) in page.render()
		}
		load(force: false)
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let inset = FeedColumnPolicy.scheduleMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
													divided: view.activeVerticalDivision != nil)
		header.setFeedMargins(inset)
	}

	func setTopFadeEnabled(_ enabled: Bool) {
		list.setTopFadeEnabled(enabled)
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !closed else { return }
		list.applyHostEnvironment(environment)
	}

	func update(followedIDs: Set<Int>?, accent: ScheduleAccentToken) {
		guard !closed else { return }
		let ids = followedIDs ?? self.followedIDs
		guard ids != self.followedIDs || accent != self.accent else { return }
		self.followedIDs = ids
		self.accent = accent
		render()
	}

	private func selectDay(_ id: String) {
		guard !closed, weeks[category]?.selectedID != id,
			  weeks[category]?.days.contains(where: { $0.id == id }) == true else { return }
		weeks[category]?.selectedID = id
		render()
	}

	private func selectCategory(_ next: BangumiTimelineCategory) {
		guard !closed, category != next else { return }
		list.endRefreshing()
		category = next
		load(force: false)
	}

	private func load(force: Bool) {
		guard !closed else { return }
		let target = category
		var week = weeks[target] ?? Week()
		if week.loading || (!force && loadTask != nil) {
			render()
			return
		}
		let needsTimeline = force || week.days.isEmpty
		week.loading = needsTimeline
		week.error = nil
		weeks[target] = week
		render()

		// A category can finish offscreen. Only its own cache and refresh control may change.
		tasks[target]?.cancel()
		tasks[target] = Task { [weak self, fetch, loadFollowed] in
			guard !Task.isCancelled else { return }
			async let followed: Void = loadFollowed(force)
			if needsTimeline {
				do {
					let timeline = try await fetch(target.rawValue)
					guard !Task.isCancelled else { return }
					self?.weeks[target]?.replace(with: timeline)
				} catch {
					guard !Task.isCancelled else { return }
					if !(error is CancellationError), (error as? BiliError)?.isCancellation != true {
						self?.weeks[target]?.error = error.localizedDescription
						PlayerLog.log("[BangumiSchedule] loadTimeline(\(target.rawValue)) failed: \(error)")
					}
				}
				self?.weeks[target]?.loading = false
				if self?.category == target { self?.render() }
			}
			await followed
			guard !Task.isCancelled else { return }
			self?.tasks[target] = nil
			if self?.category == target { self?.list.endRefreshing() }
		}
	}

	private func render() {
		guard !closed, isViewLoaded, let week = weeks[category] else { return }
		categories.configure(
			entries: BangumiTimelineCategory.allCases.map { .init(id: $0, title: $0.title) },
			selection: category, style: .compact, verticalInset: 0
		) { [weak self] in self?.selectCategory($0) }
		categoryHeight.constant = categories.intrinsicBarHeight(for: .compact, verticalInset: 0)
		dates.configure(days: week.days, selectedID: week.selectedID)
		dates.isHidden = week.days.isEmpty
		let day = week.selectedDay
		let groups = BangumiScheduleWindow.groupByTime(day?.episodes ?? [])
		if groups.isEmpty {
			feedback.tintColor = .biliAccent
			feedback.configuration = feedbackConfiguration(for: week)
		}
		list.update(
			dayID: day.map { "\(category.rawValue)-\($0.id)" },
			groups: groups, followedIDs: followedIDs, accentToken: accent,
			feedback: groups.isEmpty ? feedback : nil
		)
	}

	private func feedbackConfiguration(for week: Week) -> UIContentUnavailableConfiguration {
		var config = UIContentUnavailableConfiguration.empty()
		if let day = week.selectedDay {
			config.image = UIImage(systemName: "calendar.badge.clock")
			config.text = String(localized: "No Releases Scheduled")
			config.secondaryText = "\(BangumiScheduleWindow.weekdayShortLabel(for: day.dayOfWeek)) • \(day.date)"
		} else if week.loading {
			config = .loading()
			config.text = String(localized: "Loading Broadcast Schedule")
		} else if let error = week.error {
			config.image = UIImage(systemName: "wifi.exclamationmark")
			config.text = String(localized: "Load Failed")
			config.secondaryText = error
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.buttonProperties.primaryAction = UIAction { [weak self, category] _ in
				guard let self, self.category == category, weeks[category]?.error == error else { return }
				load(force: true)
			}
		} else {
			config.image = UIImage(systemName: "calendar")
			config.text = String(localized: "No Schedule Available")
		}
		config.background = .clear()
		return config
	}

	private func openEpisode(_ episode: TimelineEpisode, zoom: RouteZoomSource = .none) {
		guard !closed, episode.seasonId > 0 else { return }
		if episode.isPublished && !episode.isDelayed && episode.episodeId > 0 {
			jump.request(seasonId: episode.seasonId, episodeId: episode.episodeId)
		} else {
			jump.clear()
		}
		navigate(.bangumiDetail(episode.seasonId, zoom: zoom))
	}

	func tearDown() {
		guard !closed else { return }
		closed = true
		for task in tasks.values { task.cancel() }
		tasks.removeAll()
		dates.onSelect = nil
		list.tearDown()
		if list.parent === self {
			list.willMove(toParent: nil)
			list.view.removeFromSuperview()
			list.removeFromParent()
		}
	}
}

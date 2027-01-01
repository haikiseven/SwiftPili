import Observation
import SwiftData
import UIKit

@MainActor
final class SearchPageController: UIViewController, UIKitCollectionControllable, UISearchBarDelegate {
	private let model: SearchViewModel
	private let coordinator: AppCoordinator
	private let modelContext: ModelContext?
	private var submitOnAppearance: Bool
	private static let historyChanged = Notification.Name("SearchPageController.historyChanged")
	private(set) var history: [String] = []
	private var environment = UIKitHostEnvironment()
	private let search = UISearchBar()
	private var inlineConstraints: [NSLayoutConstraint] = []
	private lazy var searchTop = search.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
	private lazy var searchCenter = search.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor)
	private lazy var searchLimit = search.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed - 16)
	private lazy var navigationTop = body.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
	private let tabs = PillBarView<SearchType>()
	private let filters = SearchFilterBar()
	private var renderedQuery: SearchViewModel.SubmittedQuery?
	private var renderedFailureID: UUID?
	private let sheet = PageNavigationSheet()
	private let idle = SearchIdleCollectionViewController()
	private let results = SearchResultsCollectionViewController()
	private let empty = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.search())
	private var suggestions: SearchSuggestionsTableViewController?
	private let body = UIView()
	private let stack = UIStackView()
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 44)
	private var lastIdleRenderKey: (history: [String], hotWords: [String], bottomInset: CGFloat)?
	private var visible = false
	private var retired = false
	private var focused = false
	private let stateBinder = ObservationBinder<Void>()
	private var metadataTask: Task<Void, Never>?
	private var requestTask: Task<Void, Never>?

	init(model: SearchViewModel, coordinator: AppCoordinator, initialKeyword: String? = nil, modelContext: ModelContext? = nil) {
		self.model = model
		self.coordinator = coordinator
		self.modelContext = modelContext
		submitOnAppearance = initialKeyword != nil
		if let initialKeyword, !initialKeyword.isEmpty { model.keyword = initialKeyword }
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		guard !retired else { return }
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		search.searchBarStyle = .minimal
		search.autocorrectionType = .no
		search.searchTextField.enablesReturnKeyAutomatically = false
		search.searchTextField.clearButtonMode = .never
		let clear = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "xmark.circle.fill")) { [weak self] _ in
			self?.clearSearch()
		})
		clear.accessibilityLabel = String(localized: "Clear")
		clear.tintColor = .tertiaryLabel
		clear.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
		search.searchTextField.rightView = clear
		search.delegate = self
		search.tintColor = .biliAccent
		stack.axis = .vertical
		for child in [search, body] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		mount(idle, in: body)
		idle.setTopFadeEnabled(true)
		stack.translatesAutoresizingMaskIntoConstraints = false
		body.addSubview(stack)
		stack.addArrangedSubview(tabs)
		stack.addArrangedSubview(filters)
		addChild(results)
		results.setTopFadeEnabled(true)
		stack.addArrangedSubview(results.view)
		results.didMove(toParent: self)
		empty.translatesAutoresizingMaskIntoConstraints = false
		body.addSubview(empty)
		let safe = view.safeAreaLayoutGuide
		let width = search.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -16)
		width.priority = .defaultHigh
		// Child feeds already own the bottom safe area when the keyboard is hidden.
		let keyboard = view.keyboardLayoutGuide
		keyboard.usesBottomSafeArea = false
		let bodyBottom = body.bottomAnchor.constraint(equalTo: keyboard.topAnchor)
		bodyBottom.priority = UILayoutPriority(999)
		inlineConstraints = [
			searchTop, searchCenter,
			searchLimit, width,
			body.topAnchor.constraint(equalTo: search.bottomAnchor),
		]
		NSLayoutConstraint.activate(inlineConstraints + [
			body.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			body.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			bodyBottom,
			body.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
			stack.topAnchor.constraint(equalTo: body.topAnchor),
			stack.leadingAnchor.constraint(equalTo: body.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: body.trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: body.bottomAnchor), tabHeight,
			empty.topAnchor.constraint(equalTo: results.view.topAnchor),
			empty.leadingAnchor.constraint(equalTo: body.leadingAnchor),
			empty.trailingAnchor.constraint(equalTo: body.trailingAnchor),
			empty.bottomAnchor.constraint(equalTo: results.view.safeAreaLayoutGuide.bottomAnchor),
		])
		filters.onOpen = { [weak self] in self?.openFilters() }
		filters.onRun = { [weak self] request in self?.run(request) }
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: SearchPageController, _) in
			page.updateTabHeight()
		}
		NotificationCenter.default.addObserver(self, selector: #selector(applyKeyboardFocus),
			name: .appKeyboardFocusSearchRequested, object: coordinator)
		if let modelContext {
			NotificationCenter.default.addObserver(self, selector: #selector(historyDidChange(_:)),
												   name: Self.historyChanged, object: modelContext)
			NotificationCenter.default.addObserver(self, selector: #selector(contextDidSave(_:)),
												   name: ModelContext.didSave, object: nil)
			reloadHistory()
		}
		observe()
		didLoadInitialView = true
	}

	private var didLoadInitialView = false

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let safe = view.safeAreaLayoutGuide.layoutFrame
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let column = Self.searchColumn(in: safe, division: view.activeVerticalDivision, rtl: rtl)
		// At the largest sizes the system Cancel and Clear controls can consume
		// most of a narrow field. Keep the list at the user's chosen text size.
		let limit: UIContentSizeCategory? = column.width < 480 ? .accessibilityLarge : nil
		if search.maximumContentSizeCategory != limit { search.maximumContentSizeCategory = limit }
		guard search.superview === view else { return }
		searchLimit.constant = max(0, column.width - 16)
		searchCenter.constant = column.midX - safe.midX
		searchTop.constant = max(4, view.phoneHeaderClearance)
	}

	static func searchColumn(in safe: CGRect, division: CGRect?, rtl: Bool) -> CGRect {
		let pane = DetailSplitPolicy.panes(in: safe, division: division, rtl: rtl)?.primary ?? safe
		let inset = max(0, (pane.width - ReadableWidth.feed) / 2)
		return pane.insetBy(dx: inset, dy: 0)
	}

	func placeSearchInNavigationBar(_ inBar: Bool) {
		guard !retired else { return }
		loadViewIfNeeded()
		guard inBar ? navigationItem.titleView !== search : search.superview !== view else { return }
		let restoreFocus = search.searchTextField.isFirstResponder
		if inBar {
			NSLayoutConstraint.deactivate(inlineConstraints)
			search.removeFromSuperview()
			search.translatesAutoresizingMaskIntoConstraints = true
			navigationItem.titleView = search
			navigationTop.isActive = true
		} else {
			navigationTop.isActive = false
			navigationItem.titleView = nil
			search.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(search)
			NSLayoutConstraint.activate(inlineConstraints)
		}
		idle.setTopFadeEnabled(!inBar)
		suggestions?.setTopFadeEnabled(!inBar)
		if restoreFocus {
			Task { @MainActor [weak self] in
				guard let self, visible, !retired, search.window != nil else { return }
				search.searchTextField.becomeFirstResponder()
			}
		}
	}

	private func mount(_ child: UIViewController, in container: UIView) {
		addChild(child)
		let content = child.view!
		content.translatesAutoresizingMaskIntoConstraints = false
		container.addSubview(content)
		NSLayoutConstraint.activate([
			content.topAnchor.constraint(equalTo: container.topAnchor),
			content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
			content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
		])
		child.didMove(toParent: self)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		visible = true
		let isFirstAppear = didLoadInitialView
		didLoadInitialView = false
		if submitOnAppearance {
			submitOnAppearance = false
			if !model.hasSearched { submit() }
		}
		if metadataTask == nil {
			FeedPerformanceSignposts.screenAdmission(.search)
			metadataTask = Task { [model] in
				guard !Task.isCancelled else { return }
				async let words: Void = model.loadHotWords()
				async let term: Void = model.loadDefaultSearchTerm()
				_ = await (words, term)
			}
		}
		if !isFirstAppear {
			if stateBinder.isSuspended {
				stateBinder.resume(forceApply: true)
			} else {
				render()
			}
		} else if stateBinder.isSuspended {
			stateBinder.resume(forceApply: true)
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		applyKeyboardFocus()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		guard !retired else { return }
		visible = false
		if sheet.root == nil { stateBinder.suspend() }
		metadataTask?.cancel()
		metadataTask = nil
		endEditing()
		updateVisibility()
	}

	private func observe() {
		stateBinder.start(initiallySuspended: stateBinder.isSuspended, derive: { [weak self] in
			guard let self, !self.retired else { return }
			self.render()
		}, apply: { _, _ in })
	}

	private func render() {
		let prompt = model.defaultSearchTerm?.showName ?? ""
		let placeholder = prompt.isEmpty ? String(localized: "Search videos, users, live rooms") : prompt
		if search.placeholder != placeholder { search.placeholder = placeholder }
		let keyword = model.keyword
		search.searchTextField.rightViewMode = keyword.isEmpty ? .never : .always
		if search.searchTextField.markedTextRange == nil, search.text != keyword { search.text = keyword }
		if let query = model.submittedQuery, query != renderedQuery {
			renderedQuery = query
			tabs.configure(entries: SearchType.allCases.map { .init(id: $0, title: $0.tabTitle) },
						   selection: query.type, style: .sectionTabs, horizontalInset: AppSpacing.l, verticalInset: 0) { [weak self] type in
				UISelectionFeedbackGenerator().selectionChanged()
				self?.selectType(type)
			}
			filters.configure(model)
			stack.setCustomSpacing(filters.isHidden ? 4 : 0, after: tabs)
			updateTabHeight()
			updateEmptyState(for: query)
		} else if !model.hasSearched {
			renderedQuery = nil
			updateIdle()
		} else if let query = model.submittedQuery, renderedFailureID != model.loadFailure?.id {
			updateEmptyState(for: query)
		}
		updateVisibility()
		if let query = model.submittedQuery {
			// Track revisions even while the suggestions overlay pauses collection updates.
			let config = SearchResultsConfiguration(
				searchType: query.type, generation: model.resultGeneration, buckets: model.preparedBuckets,
				items: model.preparedItems, snapshotRevision: model.snapshotRevision, isSearching: model.isSearching,
				coverPresentation: CoverPresentationStore.shared.presentation, actions: actions,
				failure: model.loadFailure, resultSeries: model.resultSeries
			)
			guard resultsActive else { return }
			results.update(config)
			results.didFinishHostUpdate()
		}
	}

	private func updateEmptyState(for query: SearchViewModel.SubmittedQuery) {
		renderedFailureID = model.loadFailure?.id
		guard let failure = model.loadFailure else {
			var state = UIContentUnavailableConfigurationState(traitCollection: traitCollection)
			state.searchText = query.term
			empty.configuration = UIContentUnavailableConfiguration.search().updated(for: state)
			return
		}
		var config = UIContentUnavailableConfiguration.empty()
		config.image = UIImage(systemName: "exclamationmark.triangle")
		config.text = String(localized: "Load Failed")
		config.secondaryText = failure.message
		config.button = .filled()
		config.button.title = String(localized: "Retry")
		config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retry(failure) }
		empty.configuration = config
	}

	private func retry(_ failure: SearchViewModel.LoadFailure) {
		guard !retired, visible, environment.isActive, !showingSuggestions,
			  let request = model.prepareRetry(failure) else { return }
		run(request)
	}

	private func updateTabHeight() {
		tabHeight.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: 0)
	}

	@objc private func historyDidChange(_ notification: Notification) {
		reloadHistory()
	}

	// Saves can arrive on the writer's executor. Never pass its context to the UI.
	@objc nonisolated private func contextDidSave(_ notification: Notification) {
		guard let writer = notification.object as? ModelContext else { return }
		let ids = notification.userInfo?.values.flatMap { value -> [PersistentIdentifier] in
			if let set = value as? Set<PersistentIdentifier> { return Array(set) }
			return value as? [PersistentIdentifier] ?? []
		} ?? []
		// Batch deletes may not enumerate individual identifiers.
		guard ids.isEmpty || ids.contains(where: { $0.entityName == String(describing: SearchHistoryItem.self) }) else { return }
		let container = writer.container
		let refresh: @MainActor @Sendable () -> Void = { [weak self] in
			guard let self, self.modelContext?.container === container else { return }
			self.reloadHistory()
		}
		if Thread.isMainThread {
			MainActor.assumeIsolated { refresh() }
		} else {
			Task { @MainActor in refresh() }
		}
	}

	private func reloadHistory() {
		guard !retired, let modelContext else { return }
		var query = FetchDescriptor<SearchHistoryItem>(sortBy: [
			SortDescriptor(\.searchedAt, order: .reverse), SortDescriptor(\.keyword)
		])
		query.fetchLimit = 20
		guard let keywords = try? modelContext.fetch(query).prefix(20).map(\.keyword),
			  keywords != history else { return }
		history = keywords
		if isViewLoaded && !model.hasSearched { updateIdle() }
	}

	func clearHistory() {
		guard !retired, let modelContext,
			  let items = try? modelContext.fetch(FetchDescriptor<SearchHistoryItem>()) else { return }
		for item in items { modelContext.delete(item) }
		NotificationCenter.default.post(name: Self.historyChanged, object: modelContext)
	}

	private func updateIdle() {
		let words = model.hotWords.map {
			let title = $0.showName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			return UIKitSearchHotWord(id: $0.id, keyword: $0.keyword, displayTitle: title.isEmpty ? $0.keyword : title)
		}
		let key = (history, words.map { "\($0.id)|\($0.displayTitle)" }, environment.bottomSafeAreaInset)
		if let last = lastIdleRenderKey, last.history == key.0, last.hotWords == key.1, abs(last.bottomInset - key.2) < 0.5 {
			return
		}
		lastIdleRenderKey = key
		idle.update(historyKeywords: history, hotWords: words, bottomSafeAreaInset: environment.bottomSafeAreaInset,
					onSelectKeyword: { [weak self] in self?.submit($0) }, onClearHistory: { [weak self] in self?.clearHistory() })
	}

	private var showingSuggestions: Bool { visible && focused && model.hasEligibleSuggestions }
	private var resultsActive: Bool {
		!retired && visible && environment.isActive && model.hasSearched && !showingSuggestions
			&& (model.isSearching || model.hasResults)
	}

	private func applyResultsEnvironment() {
		var env = environment
		env.isActive = resultsActive
		env.isTabSelected = resultsActive && environment.isTabSelected
		results.applyHostEnvironment(env)
	}

	private func updateVisibility() {
		let overlay = showingSuggestions
		idle.view.isHidden = model.hasSearched || overlay
		idle.view.accessibilityElementsHidden = overlay
		idle.setScrollsToTop(visible && !model.hasSearched && !overlay)
		stack.isHidden = !model.hasSearched || overlay
		stack.accessibilityElementsHidden = overlay
		empty.isHidden = !model.hasSearched || model.isSearching || model.hasResults || overlay
		results.view.alpha = empty.isHidden ? 1 : 0
		results.view.isUserInteractionEnabled = resultsActive
		results.view.accessibilityElementsHidden = !resultsActive
		applyResultsEnvironment()
		if overlay && suggestions == nil {
			let controller = SearchSuggestionsTableViewController()
			mount(controller, in: body)
			controller.view.backgroundColor = .systemBackground
			controller.setTopFadeEnabled(navigationItem.titleView !== search)
			suggestions = controller
		}
		let activeScroll: UIScrollView? = overlay
			? suggestions?.contentScrollView(for: .bottom)
			: (model.hasSearched ? results.collectionView : idle.contentScrollView(for: .bottom))
		bindBottomScrollView(activeScroll)
		guard let suggestions else { return }
		suggestions.update(suggestions: model.suggestions, isVisible: overlay,
			bottomSafeAreaInset: environment.bottomSafeAreaInset,
			onSelectSuggestion: { [weak self] in self?.submit($0.value) },
			onFillSuggestion: { [weak self] suggestion in
				self?.model.updateKeyword(suggestion.value)
				self?.focusSearch()
			})
		suggestions.view.isUserInteractionEnabled = overlay
		suggestions.view.accessibilityElementsHidden = !overlay
		suggestions.view.isHidden = !overlay
	}

	private var actions: SearchResultsActions {
		SearchResultsActions(
			isCurrentResult: { [weak self] generation in
				guard let self else { return false }
				return resultsActive && model.isCurrentResult(generation: generation)
			},
			onLoadMore: { [weak self] generation in
				guard let self, resultsActive, let request = model.prepareLoadMore(generation: generation) else { return }
				run(request)
			},
			onSelectVideo: { [weak self] in self?.coordinator.navigateToVideo($0) },
			onSelectLiveRoom: { [weak self] in self?.coordinator.navigate(to: .liveRoom($0, zoom: .none)) },
			onSelectUser: { [weak self] in self?.coordinator.navigate(to: .userSpace($0)) },
			onSelectBangumi: { [weak self] in self?.coordinator.navigate(to: .bangumiDetail($0, zoom: .none)) },
			onSelectArticle: { [weak self] in self?.coordinator.navigate(to: .articleReader($0)) },
			onSwitchToType: { [weak self] in self?.selectType($0) },
			onRetry: { [weak self] in self?.retry($0) },
			onSelectLiveRoomWithZoom: { [weak self] id, zoom in
				self?.coordinator.navigate(to: .liveRoom(id, zoom: zoom))
			},
			onSelectBangumiWithZoom: { [weak self] id, zoom in
				self?.coordinator.navigate(to: .bangumiDetail(id, zoom: zoom))
			}
		)
	}

	private func selectType(_ type: SearchType) {
		guard !retired, model.selectedType != type else { return }
		run(model.prepareTypeChange(to: type))
	}

	private func openFilters() {
		endEditing()
		let generation = model.resultGeneration
		let controller = SearchVideoFilterController(draft: .init(model)) { [weak self] draft in
			guard let self, !retired, model.isCurrentResult(generation: generation) else { return }
			sheet.dismiss()
			UISelectionFeedbackGenerator().selectionChanged()
			if let request = draft.apply(to: model) { run(request) }
		}
		sheet.present(controller, from: self, detents: [.medium(), .large()], cleanup: {})
	}

	private func submit(_ keyword: String? = nil) {
		guard !retired else { return }
		if let keyword { model.keyword = keyword }
		let request = model.prepareSearch(modelContext: modelContext)
		run(request)
		if request != nil, let modelContext {
			NotificationCenter.default.post(name: Self.historyChanged, object: modelContext)
		}
	}

	func clearSearch() {
		guard !retired else { return }
		requestTask?.cancel()
		search.searchTextField.unmarkText()
		search.text = ""
		model.clearSearch()
		focusSearch()
	}

	private func run(_ request: SearchViewModel.PreparedRequest?) {
		endEditing()
		guard let request, !retired else { return }
		requestTask?.cancel()
		requestTask = Task { [model] in await model.perform(request) }
	}

	@objc private func applyKeyboardFocus() {
		guard visible, !retired, sheet.root == nil, viewIfLoaded?.window?.isKeyWindow == true,
			  coordinator.consumeSearchFocus() else { return }
		focusSearch()
	}

	private func focusSearch() {
		guard visible, !retired, sheet.root == nil else { return }
		search.searchTextField.becomeFirstResponder()
	}

	private func endEditing() {
		search.searchTextField.resignFirstResponder()
		if focused { searchBarTextDidEndEditing(search) }
	}

	func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
		focused = true
		searchBar.setShowsCancelButton(true, animated: !UIAccessibility.isReduceMotionEnabled)
		updateVisibility()
	}

	func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
		focused = false
		searchBar.setShowsCancelButton(false, animated: !UIAccessibility.isReduceMotionEnabled)
		model.clearSuggestions()
		updateVisibility()
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		guard !retired else { return }
		if searchBar.searchTextField.markedTextRange != nil {
			model.keyword = searchText
			model.clearSuggestions()
		} else {
			model.updateKeyword(searchText)
		}
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { submit(searchBar.text ?? "") }

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
		model.cancelEditing()
		endEditing()
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !retired else { return }
		let previous = self.environment
		self.environment = environment
		if !isViewLoaded {
			loadViewIfNeeded()
		} else if previous.isActive != environment.isActive {
			render()
		} else if previous.bottomSafeAreaInset != environment.bottomSafeAreaInset {
			// A keyboard or tab accessory resize can precede textDidChange.
			if !model.hasSearched { updateIdle() }
			updateVisibility()
			if resultsActive { results.didFinishHostUpdate() }
		} else {
			// Forward result-only changes, including replacement refresh callbacks.
			applyResultsEnvironment()
			if resultsActive { results.didFinishHostUpdate() }
		}
	}

	func tearDown() {
		retired = true
		visible = false
		stateBinder.stop()
		NotificationCenter.default.removeObserver(self, name: .appKeyboardFocusSearchRequested, object: coordinator)
		metadataTask?.cancel()
		requestTask?.cancel()
		model.clearSuggestions()
		NotificationCenter.default.removeObserver(self, name: Self.historyChanged, object: modelContext)
		NotificationCenter.default.removeObserver(self, name: ModelContext.didSave, object: nil)
		search.delegate = nil
		sheet.dismiss(animated: false)
		idle.tearDown()
		suggestions?.tearDown()
		results.tearDown()
		for child in children {
			child.willMove(toParent: nil)
			child.view.removeFromSuperview()
			child.removeFromParent()
		}
	}
}

private extension SearchType {
	var tabTitle: String {
		switch self {
		case .all: String(localized: "SearchTabAll")
		case .video: String(localized: "Videos")
		case .bangumi: String(localized: "Bangumi")
		case .mediaFT: String(localized: "Movies & TV")
		case .liveRoom: String(localized: "Live")
		case .user: String(localized: "Users")
		case .article: String(localized: "Articles")
		}
	}
}

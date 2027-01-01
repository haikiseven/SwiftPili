import Observation
import UIKit

@MainActor
final class FavoritesPageController: UIViewController, UIKitCollectionControllable {
	private let tabs = PillBarView<FavoritesViewModel.FolderTab>()
	private lazy var tabsHeight = tabs.heightAnchor.constraint(equalToConstant: 44)
	private let content = UIView()
	private let feedback = LibraryPageFeedbackView()
	private var toast: NativeToastView?
	private let navigationSearch: LibraryNavigationSearch
	private var search: UISearchController { navigationSearch.controller }
	private let addItem = UIBarButtonItem(
		image: UIImage(systemName: "plus"),
		style: .plain,
		target: nil,
		action: nil
	)
	private let manageItem = UIBarButtonItem(
		image: UIImage(systemName: "folder.badge.gearshape"),
		style: .plain,
		target: nil,
		action: nil
	)

	private var hostEnvironment = UIKitHostEnvironment()
	private var contentTopBelowTabs: NSLayoutConstraint?
	private var contentTopSafe: NSLayoutConstraint?
	private var toastBottomConstraint: NSLayoutConstraint?
	private var folderController: FavoritesCollectionViewController?
	private var searchController: LibraryPageController?
	private var activeContent: UIViewController?
	private weak var navigationOwner: UIViewController?
	private let model: FavoritesViewModel
	private let coordinator: AppCoordinator
	private let authManager: AuthManager
	private let accountManager: AccountManager
	private let tasks = LibraryPageTasks()
	private let binder = ObservationBinder<FavoritesPageState>()
	private var collectedTask: Task<Void, Never>?
	private var requestedCollected = false
	private var visible = false
	private var covered = false
	private var closed = false
	private var canObserve: Bool { !closed && !covered && hostEnvironment.isActive && hostEnvironment.isTabSelected }
	private var showsTabsBar = true
	private var lastPresentedError: String?

	init(coordinator: AppCoordinator, authManager: AuthManager = .shared, accountManager: AccountManager = .shared,
		 resolveOwner: (@MainActor () async throws -> Int)? = nil) {
		navigationSearch = coordinator.takeLibrarySearch()
		self.coordinator = coordinator
		self.authManager = authManager
		self.accountManager = accountManager
		model = FavoritesViewModel(authManager: authManager, accountManager: accountManager, resolveOwner: resolveOwner)
		super.init(nibName: nil, bundle: nil)
		coordinator.favoriteLists.add(model)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		content.translatesAutoresizingMaskIntoConstraints = false
		tabs.translatesAutoresizingMaskIntoConstraints = false
		feedback.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(content)
		view.addSubview(tabs)
		view.addSubview(feedback)

		let safe = view.safeAreaLayoutGuide
		let belowTabs = content.topAnchor.constraint(equalTo: tabs.bottomAnchor)
		let topSafe = content.topAnchor.constraint(equalTo: safe.topAnchor)
		contentTopBelowTabs = belowTabs
		contentTopSafe = topSafe
		NSLayoutConstraint.activate([
			tabs.topAnchor.constraint(equalTo: safe.topAnchor),
			tabs.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			tabs.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			tabsHeight,
			belowTabs,
			content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			feedback.topAnchor.constraint(equalTo: content.topAnchor),
			feedback.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			feedback.bottomAnchor.constraint(equalTo: content.bottomAnchor),
		])

		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: FavoritesPageController, _) in
			page.configureTabs()
		}
		configureSearch()
		configureToolbar()
		feedback.isHidden = true
		syncObservation()
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		// Joining the host happens before the push, so the search row is there on the first frame.
		if parent != nil {
			installNavigationChrome()
			if let activeContent { bindBottomScrollView(activeContent.contentScrollView(for: .bottom)) }
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		installNavigationChrome()
		guard !closed else { return }
		binder.defersChanges = animated && transitionCoordinator != nil
		// An interactive return can expose this view without ever completing.
		if !covered { tasks.appear(model.loadInitial) }
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		binder.defersChanges = animated && transitionCoordinator != nil
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !closed else { return }
		binder.defersChanges = false
		if covered {
			covered = false
			syncObservation()
			tasks.appear(model.loadInitial)
		}
		installNavigationChrome()
		visible = true
		updateCollectedTask()
		presentErrorIfNeeded(model.errorText)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		defer { binder.defersChanges = false }
		guard presentedViewController == nil else { return }
		visible = false
		covered = true
		syncObservation()
		requestedCollected = false
		tasks.disappear()
	}

	private func updateCollectedTask() {
		guard visible, model.selectedTab == .collected else {
			requestedCollected = false
			return
		}
		guard !requestedCollected else { return }
		requestedCollected = true
		guard collectedTask == nil else { return }
		collectedTask = Task { [weak self, model] in
			defer { self?.collectedTask = nil }
			guard !Task.isCancelled else { return }
			await model.loadCollectedIfNeeded()
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		hostEnvironment = environment
		toastBottomConstraint?.constant = -(16 + environment.bottomSafeAreaInset)
		feedback.keyboardDismissMode = environment.keyboardDismissMode
		loadViewIfNeeded()
		syncObservation()
		applyContentEnvironment()
	}

	private func applyContentEnvironment() {
		var env = hostEnvironment
		if let searchController, activeContent === searchController {
			env.onRefresh = { [model] in await model.refreshSearch(); return false }
			searchController.applyHostEnvironment(env)
		} else {
			env.onRefresh = { [model] in await model.refreshActiveTab(); return false }
			folderController?.applyHostEnvironment(env)
		}
	}

	func didFinishHostUpdate() {
		if let searchController, activeContent === searchController {
			searchController.didFinishHostUpdate()
		} else {
			folderController?.didFinishHostUpdate()
		}
	}

	private func syncObservation() {
		guard !closed else { binder.stop(); return }
		if !binder.isActive {
			binder.start(initiallySuspended: !canObserve, derive: { [model, coordinator, authManager, accountManager] in
				_ = CoverPresentationStore.shared.presentation
				return FavoritesPageState(viewModel: model, coordinator: coordinator,
										  authManager: authManager, accountManager: accountManager)
			}, apply: { [weak self] state, previous in
				self?.render(state, previous: previous)
			})
		} else if canObserve {
			binder.resume(forceApply: true)
		} else {
			binder.suspend()
		}
	}

	private func configureTabs() {
		tabs.configureLibraryTabs(
			entries: FavoritesViewModel.FolderTab.allCases.map { .init(id: $0, title: $0.title) },
			selection: model.selectedTab
		) { [weak self] selection in
			self?.model.selectedTab = selection
		}
		tabsHeight.constant = max(1, tabs.libraryHeight(in: traitCollection))
	}

	private func render(_ state: FavoritesPageState, previous: FavoritesPageState?) {
		updateCollectedTask()
		tasks.updateNotice(state.notice?.id) { [model] id in
			if model.notice?.id == id { model.notice = nil }
		}
		let enabled = !state.isMutating && !model.needsLogin
		if addItem.isEnabled != enabled { addItem.isEnabled = enabled }
		if manageItem.isEnabled != enabled { manageItem.isEnabled = enabled }
		if previous?.selectedTab != state.selectedTab || previous?.accent != state.accent {
			configureTabs()
		}

		let showTabs = !state.isSearchMode
		if showTabs != showsTabsBar {
			showsTabsBar = showTabs
			tabs.isHidden = !showTabs
			(showTabs ? contentTopSafe : contentTopBelowTabs)?.isActive = false
			(showTabs ? contentTopBelowTabs : contentTopSafe)?.isActive = true
		}

		if state.isSearchMode {
			let controller = installSearchControllerIfNeeded()
			switchTo(controller)
			controller.update(
				config: state.makeSearchConfig(),
				state: .content(.none),
				history: nil,
				accent: .biliAccent
			)
			feedback.configure(state.searchState, accent: .biliAccent) { [weak self] in
				guard let self else { return }
				let model = self.model
				if model.needsLogin { coordinator.presentLogin(); return }
				Task { await model.retrySearch() }
			}
		} else {
			let controller = folderController ?? installFolderController()
			switchTo(controller)
			controller.viewModel = state.viewModel
			controller.update(state.makeFolderConfig(
				onEdit: { [weak self] folder in self?.presentEditor(.edit(folder)) },
				onUnsubscribe: { [weak self] folder in self?.confirmUnsubscribe(folder) },
				onDelete: { [weak self] folder in self?.confirmDelete(folder) }
			))
			feedback.configure(state.folderState, accent: .biliAccent) { [weak self] in
				guard let self else { return }
				let model = self.model
				if model.needsLogin { coordinator.presentLogin(); return }
				Task { await model.retryActiveTab() }
			}
		}

		if state.notice != nil, toast == nil {
			let banner = NativeToastView()
			toastBottomConstraint = banner.mountLibraryNotice(in: view, safe: view.safeAreaLayoutGuide,
															inset: hostEnvironment.bottomSafeAreaInset)
			toast = banner
		}
		toast?.configure(state.notice)
		toast?.isHidden = state.notice == nil
		presentErrorIfNeeded(state.errorText)
		didFinishHostUpdate()
	}

	func tearDown() {
		closed = true
		coordinator.favoriteLists.remove(model)
		visible = false
		binder.stop()
		tasks.cancel()
		collectedTask?.cancel()
		collectedTask = nil
		model.stopLoading()
		search.searchResultsUpdater = nil
		search.searchBar.delegate = nil
		removeNavigationChrome()
		searchController?.tearDown()
		searchController = nil
		folderController?.tearDown()
		folderController = nil
	}

	private func configureSearch() {
		search.searchResultsUpdater = self
		search.searchBar.delegate = self
		search.searchBar.placeholder = String(localized: "Search all favorites")
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
	}

	private func configureToolbar() {
		addItem.primaryAction = UIAction { [weak self] _ in self?.presentEditor(.create) }
		manageItem.primaryAction = UIAction { [weak self] _ in self?.presentManageFolders() }
		addItem.accessibilityLabel = String(localized: "New Folder")
		manageItem.accessibilityLabel = String(localized: "Manage Folders")
	}

	private func installNavigationChrome() {
		guard !closed, let owner = libraryChromeOwner else { return }
		if owner !== navigationOwner { removeNavigationChrome() }
		navigationOwner = owner
		if owner.navigationItem.title != String(localized: "Favorites") {
			owner.navigationItem.title = String(localized: "Favorites")
		}
		if owner.navigationItem.largeTitleDisplayMode != .never {
			owner.navigationItem.largeTitleDisplayMode = .never
		}
		navigationSearch.install(on: owner)
		if owner.navigationItem.rightBarButtonItems != [manageItem, addItem] {
			owner.navigationItem.rightBarButtonItems = [manageItem, addItem]
		}
	}

	private func removeNavigationChrome() {
		navigationSearch.remove()
		guard let owner = navigationOwner else { return }
		owner.navigationItem.rightBarButtonItems?.removeAll { $0 === addItem || $0 === manageItem }
		navigationOwner = nil
	}

	private func installFolderController() -> FavoritesCollectionViewController {
		let controller = FavoritesCollectionViewController()
		folderController = controller
		addChild(controller)
		controller.view.translatesAutoresizingMaskIntoConstraints = false
		content.addSubview(controller.view)
		NSLayoutConstraint.activate([
			controller.view.topAnchor.constraint(equalTo: content.topAnchor),
			controller.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			controller.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			controller.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
		])
		controller.didMove(toParent: self)
		return controller
	}

	private func installSearchControllerIfNeeded() -> LibraryPageController {
		if let existing = searchController, existing.parent != nil { return existing }
		let controller = searchController ?? LibraryPageController()
		searchController = controller
		addChild(controller)
		controller.view.translatesAutoresizingMaskIntoConstraints = false
		content.addSubview(controller.view)
		NSLayoutConstraint.activate([
			controller.view.topAnchor.constraint(equalTo: content.topAnchor),
			controller.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			controller.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			controller.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
		])
		controller.didMove(toParent: self)
		return controller
	}

	private func switchTo(_ controller: UIViewController) {
		guard activeContent !== controller else { return }
		activeContent?.view.isHidden = true
		controller.view.isHidden = false
		activeContent = controller
		bindBottomScrollView(controller.contentScrollView(for: .bottom))
		applyContentEnvironment()
	}

	private func presentManageFolders() {
		guard !model.isMutating else { return }
		model.bind(authManager: authManager, accountManager: accountManager)
		presentFolderSheet(ManageFavoriteFoldersController(model: model))
	}

	private func presentEditor(_ mode: FavoriteFolderEditorController.Mode) {
		guard !model.isMutating else { return }
		model.bind(authManager: authManager, accountManager: accountManager)
		presentFolderSheet(FavoriteFolderEditorController(mode: mode, model: model))
	}

	private func confirmDelete(_ folder: FavoriteFolderResult.FavoriteFolder) {
		let alert = UIAlertController(
			title: String(format: String(localized: "Delete “%@”?"), folder.title),
			message: String(localized: "The folder and its saved list are removed from your account."),
			preferredStyle: .actionSheet
		)
		alert.addAction(UIAlertAction(title: String(localized: "Delete Folder"), style: .destructive) { [weak self] _ in
			self?.model.deleteFolder(folder)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		presentPopover(alert, folderID: folder.id)
	}

	private func confirmUnsubscribe(_ folder: FavoriteFolderResult.FavoriteFolder) {
		let alert = UIAlertController(
			title: String(format: String(localized: "Unsubscribe from “%@”?"), folder.title),
			message: nil,
			preferredStyle: .actionSheet
		)
		alert.addAction(UIAlertAction(title: String(localized: "Unsubscribe"), style: .destructive) { [weak self] _ in
			self?.model.unsubscribe(folder)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		presentPopover(alert, folderID: folder.id)
	}

	private func presentPopover(_ alert: UIAlertController, folderID: Int) {
		if let popover = alert.popoverPresentationController {
			let anchor = folderController?.actionAnchor(for: folderID)
			popover.sourceView = anchor ?? view
			popover.sourceRect = anchor?.bounds ?? view.bounds
			if anchor == nil { popover.permittedArrowDirections = [] }
		}
		present(alert, animated: true)
	}

	private func presentErrorIfNeeded(_ text: String?) {
		guard let text, !text.isEmpty, text != lastPresentedError else { return }
		lastPresentedError = text
		let alert = UIAlertController(
			title: String(localized: "Operation Failed"),
			message: text,
			preferredStyle: .alert
		)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
			self?.model.errorText = nil
			self?.lastPresentedError = nil
		})
		present(alert, animated: true)
	}
}

extension FavoritesPageController: UISearchResultsUpdating, UISearchBarDelegate {
	func updateSearchResults(for searchController: UISearchController) {}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		model.submitSearch(searchBar.text ?? "")
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
			model.clearSearch()
		}
	}

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
		model.clearSearch()
	}
}


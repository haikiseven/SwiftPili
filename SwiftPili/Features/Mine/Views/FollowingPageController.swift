import Observation
import UIKit

@MainActor
final class FollowingPageController: UIViewController, UIKitCollectionControllable, UISearchBarDelegate {
	private let model: FollowingListViewModel
	private let coordinator: AppCoordinator
	private let feed = FollowingCollectionViewController()
	private let feedback = LibraryPageFeedbackView()
	private let groups = PillBarView<Int>()
	private var groupHeight: NSLayoutConstraint!
	private let tasks = LibraryPageTasks()
	private let sheet = PageNavigationSheet()
	private let navigationSearch = LibraryNavigationSearch()
	private var search: UISearchController { navigationSearch.controller }
	private let sort = UIBarButtonItem()
	private let manage = UIBarButtonItem()
	private let stateBinder = ObservationBinder<Void>()
	private weak var owner: UIViewController?

	init(model: FollowingListViewModel, coordinator: AppCoordinator) {
		self.model = model
		self.coordinator = coordinator
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private var lastSortMenuOrder: FollowingSortOrder?

	override func viewDidLoad() {
		super.viewDidLoad()
		title = model.mode.title
		view.backgroundColor = .systemBackground
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
		search.searchBar.delegate = self
		search.searchBar.text = model.searchQuery
		search.searchBar.placeholder = model.mode == .following
			? String(localized: "Search following") : String(localized: "Search followers")
		sort.image = UIImage(systemName: "arrow.up.arrow.down")
		sort.accessibilityLabel = String(localized: "Sort")
		manage.image = UIImage(systemName: "folder.badge.gearshape")
		manage.accessibilityLabel = String(localized: "Manage Groups")
		manage.menu = UIMenu(children: [
			UIAction(title: String(localized: "New Group"), image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
				guard let self else { return }
				FollowGroupPrompt.edit(nil, model: model, from: self)
			},
			UIAction(title: String(localized: "Manage Groups"), image: manage.image) { [weak self] _ in
				self?.openGroups()
			},
		])
		groups.menuForItem = { [weak self] id in
			guard let self, FollowingListViewModel.isCustomGroup(tagID: id) else { return nil }
			return FollowGroupPrompt.menu(id, model: model, from: self)
		}
		addChild(feed)
		for child in [groups, feed.view!, feedback] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		feed.didMove(toParent: self)
		setContentScrollView(feed.collectionView, for: .bottom)
		let safe = feed.view.safeAreaLayoutGuide
		groupHeight = groups.heightAnchor.constraint(equalToConstant: 0)
		NSLayoutConstraint.activate([
			groups.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			groups.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			groups.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
			groupHeight,
			feed.view.topAnchor.constraint(equalTo: groups.bottomAnchor),
			feed.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			feed.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			feed.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			feedback.topAnchor.constraint(equalTo: safe.topAnchor),
			feedback.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
			feedback.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: FollowingPageController, _) in
			self.configureGroups()
		}
		observe()
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		// Joining the host happens before the push, so the search row is there on the first frame.
		if parent != nil {
			installNavigation()
			bindBottomScrollView(feed.collectionView)
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if stateBinder.isSuspended { stateBinder.resume(forceApply: true) }
		installNavigation()
		tasks.appear(model.loadInitialIfNeeded)
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installNavigation()
		showError()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		guard sheet.root == nil else { return }
		stateBinder.suspend()
		tasks.disappear()
		model.cancelPendingSearch()
	}

	private func observe() {
		stateBinder.start(initiallySuspended: stateBinder.isSuspended, derive: { [weak self] in
			guard let self, self.model.isCurrentSession else { return }
			let rows = self.model.rowModels
			let failure = self.model.loadFailure
			let state = LibraryPageState.people(mode: self.model.mode, hasRows: !rows.isEmpty,
				initial: self.model.showsInitialPlaceholder, query: self.model.trimmedSearchQuery,
				failure: failure?.failure, footer: self.model.footerState)
			let retry = { [weak self] in
				if let failure { self?.model.requestMore(retrying: failure) }
			}
			self.feed.update(FollowingCollectionConfig(
				rows: rows, placeholderCount: state.placeholderCount,
				placeholderLabel: String(format: String(localized: "Loading %@"), self.model.mode.title),
				footerState: state.footer, paginationGeneration: self.model.paginationGeneration,
				onNearEndAppear: { [weak self] in self?.model.requestMore() }, onFooterAction: retry,
				onSelectUser: { [weak self] mid in self?.openProfile(mid) },
				onGroupTap: { [weak self] mid in self?.openGroups(for: mid) },
				onFollowTap: { [weak self] mid in self?.model.toggleFollow(userMid: mid) }
			))
			self.feedback.configure(state, accent: .biliAccent, onAction: retry)
			self.configureGroups()
			self.installNavigation()
			self.showError()
		}, apply: { [weak self] _, previous in
			if previous != nil {
				self?.didFinishHostUpdate()
			}
		})
	}

	private func configureGroups() {
		configureGroups(supported: model.supportsGroups, tags: model.tags)
	}

	func configureGroups(supported: Bool, tags: [RelationTag]) {
		// Groups load after the first page. "All" alone holds the bar's place so the list does not move down later.
		groups.isHidden = !supported
		guard supported else { groupHeight.constant = 0; return }
		let all = Int.min
		let entries = tags.map { tag in
			let label = FollowingListViewModel.tagDisplayName(tag)
			let title = (tag.tagid == -10 ? "★ " : "") + label + (tag.count.map { " \($0)" } ?? "")
			return UIKitPillBar<Int>.Entry(id: tag.tagid, title: title)
		}
		groups.configureLibraryTabs(
			entries: [.init(id: all, title: String(localized: "All"))] + entries,
			selection: model.selectedTag ?? all
		) { [weak self] id in
			guard let self, model.supportsGroups else { return }
			UISelectionFeedbackGenerator().selectionChanged()
			model.selectTag(id == all ? nil : id)
		}
		groupHeight.constant = groups.libraryHeight(in: traitCollection)
	}

	private func installNavigation() {
		guard let candidate = libraryChromeOwner else { return }
		if owner !== candidate { removeNavigation(); owner = candidate }
		let item = candidate.navigationItem
		item.title = title
		item.largeTitleDisplayMode = .never
		navigationSearch.install(on: candidate)
		guard model.isCurrentSession, model.supportsGroups else {
			item.rightBarButtonItems?.removeAll { $0 === manage || $0 === sort }
			return
		}
		sort.isEnabled = model.supportsSorting
		sort.tintColor = model.sortOrder == .recent ? .label : .biliAccent
		if sort.menu == nil || lastSortMenuOrder != model.sortOrder {
			lastSortMenuOrder = model.sortOrder
			sort.menu = UIMenu(children: FollowingSortOrder.allCases.map { order in
				UIAction(title: order.title, state: model.sortOrder == order ? .on : .off) { [weak self] _ in
					guard let self, model.supportsSorting else { return }
					model.selectSortOrder(order)
				}
			})
		}
		manage.isEnabled = !model.isMutatingGroup
		if item.rightBarButtonItems != [manage, sort] { item.rightBarButtonItems = [manage, sort] }
	}

	private func removeNavigation() {
		navigationSearch.remove()
		guard let item = owner?.navigationItem else { return }
		item.rightBarButtonItems?.removeAll { $0 === manage || $0 === sort }
		owner = nil
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		model.handleSearchQueryChange(searchText)
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		model.handleSearchQueryChange(searchBar.text ?? "")
		model.submitSearch()
		searchBar.resignFirstResponder()
	}

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) { model.handleSearchQueryChange("") }

	private func openProfile(_ mid: Int) {
		guard model.isCurrentSession, let user = model.item(withMid: mid) else { return }
		UserSpaceSeedCache.seedProfile(mid: mid, name: user.uname, face: user.face)
		coordinator.navigate(to: .userSpace(mid))
	}

	private func openGroups(for mid: Int? = nil) {
		guard model.supportsGroups else { return }
		let user = mid.flatMap(model.item(withMid:))
		guard mid == nil || user != nil else { return }
		let root = FollowGroupController(model: model, user: user) { [weak self] saved in
			guard let self else { return }
			sheet.dismiss { [weak self] in self?.showError() }
			if saved {
				Task { [model] in
					await model.loadTags()
					if model.selectedTag != nil { model.reloadForSelectedTag() }
				}
			}
		}
		sheet.present(root, from: self, detents: [.large()]) { root.tearDown() }
	}

	private func showError() {
		guard let error = model.groupActionError, sheet.root == nil else { return }
		FollowGroupPrompt.failure(error, from: self, clear: model.clearGroupActionError)
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		loadViewIfNeeded()
		var env = environment
		env.onRefresh = { [model] in await model.refresh(); return false }
		feed.applyHostEnvironment(env)
		feedback.keyboardDismissMode = env.keyboardDismissMode
		installNavigation()
	}

	func didFinishHostUpdate() { feed.didFinishHostUpdate() }

	func tearDown() {
		stateBinder.stop()
		model.retire()
		tasks.cancel()
		sheet.dismiss(animated: false)
		search.searchBar.delegate = nil
		removeNavigation()
		feed.tearDown()
		feed.willMove(toParent: nil)
		feed.view.removeFromSuperview()
		feed.removeFromParent()
	}
}

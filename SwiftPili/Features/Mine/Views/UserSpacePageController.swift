import Observation
import UIKit

extension UserSpaceCollectionsController {
	func observeCollections(from model: UserSpaceViewModel) {
		// tearDown clears the refresh handler, including before queued updates run.
		guard onRefresh != nil else { return }
		let snapshot = withObservationTracking {
			(model.userInfo?.name ?? "", model.userCollections, model.isLoadingCollections)
		} onChange: { [weak self, weak model] in
			DispatchQueue.main.async {
				guard let self, let model else { return }
				self.observeCollections(from: model)
			}
		}
		update(ownerName: snapshot.0, collections: snapshot.1, isLoading: snapshot.2)
	}
}

@MainActor
struct UserSpacePage {
	enum Content {
		case failure
		case feed(UserSpaceFeedTrigger)

		var isFeed: Bool {
			if case .feed = self { return true }
			return false
		}
	}

	let identity: UserSpaceViewModel.LoadIdentity
	let viewModel: UserSpaceViewModel
	let relation: UserSpaceRelationModel
	let relationIdentity: UserSpaceRelationModel.LoadIdentity

	init(identity: UserSpaceViewModel.LoadIdentity, viewModel: UserSpaceViewModel, relation: UserSpaceRelationModel) {
		self.identity = identity
		self.viewModel = viewModel
		self.relation = relation
		// Capture inside route observation so blocklist changes trigger updates.
		relationIdentity = .capture(mid: identity.mid)
	}

	var mid: Int { identity.mid }
	var isCurrent: Bool { identity == .capture(mid: mid) }
	var isOwnProfile: Bool { AuthManager.shared.dedeUserID.flatMap(Int.init) == mid }
	var showsRelationControls: Bool { identity.isLoggedIn && !relation.isLoading && !isOwnProfile }
	var isLocallyBlocked: Bool { LocalContentFilterStore.shared.isUPBlockedLocally(mid) }

	var content: Content {
		guard !viewModel.headerLoadFailed else { return .failure }
		return .feed(UserSpaceFeedTrigger(
			identity: identity, viewModel: viewModel, profile: profileState,
			coverPresentation: CoverPresentationStore.shared.presentation
		))
	}

	func setBlocked(_ blocked: Bool) {
		guard isCurrent, identity.isLoggedIn, !isOwnProfile, relation.isBlocked != blocked,
			  !BlocklistManager.shared.isMutating(mid: mid) else { return }
		relation.setBlocked(blocked, mid: mid)
	}

	func selectDynamicFilter(_ filter: UserSpaceDynamicFilter) {
		guard isCurrent else { return }
		viewModel.dynamicFilter = filter
		guard filter != .all, viewModel.filteredDynamics.count < 3,
			  viewModel.dynamicsHasMore, !viewModel.isLoadingDynamics else { return }
		Task {
			guard isCurrent, viewModel.dynamicFilter == filter else { return }
			await viewModel.loadMoreDynamics(mid: mid)
		}
	}

	func loadActiveTabIfNeeded() async {
		guard !Task.isCancelled, isCurrent else { return }
		switch viewModel.selectedTab {
		case .dynamic: await viewModel.loadDynamicsIfNeeded(mid: mid)
		case .video where viewModel.showsArticles: await viewModel.loadArticlesIfNeeded(mid: mid)
		case .video: await viewModel.loadVideosIfNeeded(mid: mid)
		case .favorite: await viewModel.loadFavoritesIfNeeded(mid: mid)
		case .coins, .likes, .bangumi: await viewModel.loadPrivacyGatedTabIfNeeded(viewModel.selectedTab, mid: mid)
		case .home: break
		}
	}
}

@MainActor
final class UserSpacePageController: UIViewController, UIKitCollectionControllable,
	UISearchBarDelegate, UISearchControllerDelegate {
	private struct TabLoadKey: Equatable {
		let tab: UserSpaceTab
		let showsArticles: Bool
	}

	private var environment = UIKitHostEnvironment()
	private let routeBinder = ObservationBinder<(UserSpacePage, UserSpacePage.Content, Bool)?>()

	func observeRoute(_ state: UserSpaceRouteState,
					  render: @escaping (UserSpacePageController, UserSpacePage, UserSpacePage.Content, Bool) -> Void) {
		routeBinder.start(initiallySuspended: routeBinder.isSuspended, derive: { [weak state] in
			guard let state else { return nil }
			let page = state.page
			return (page, page.content, page.isOwnProfile)
		}, apply: { [weak self, weak state] snapshot, previous in
			guard let self, let state, let (page, content, ownProfile) = snapshot else { return }
			if !content.isFeed { state.showsInlineTitle = false }
			render(self, page, content, ownProfile)
			if previous != nil {
				self.didFinishHostUpdate()
			}
		})
	}

	private var page: UserSpacePage?
	private var isPageVisible = false
	private(set) var spaceTask: Task<Void, Never>?
	private(set) var relationTask: Task<Void, Never>?
	private var feed: UserSpaceFeedCollectionViewController?
	private var failure: UIScrollView?
	private var tabKey: TabLoadKey?
	private var tabTask: Task<Void, Never>?
	private var retryTask: Task<Void, Never>?
	private let sheet = PageNavigationSheet()
	private let preview = DynamicsPreview()
	private var comments: DynamicsCommentPresentation?
	private(set) var interactions: MomentInteractionStore?
	private var mountedSearch: LibraryNavigationSearch?
	private var navigationSearch: LibraryNavigationSearch {
		if let mountedSearch { return mountedSearch }
		let owner = LibraryNavigationSearch()
		let search = owner.controller
		search.obscuresBackgroundDuringPresentation = false
		search.hidesNavigationBarDuringPresentation = false
		search.delegate = self
		search.searchBar.delegate = self
		search.searchBar.placeholder = String(localized: "Search creator's videos")
		search.searchBar.returnKeyType = .search
		search.searchBar.autocorrectionType = .no
		mountedSearch = owner
		return owner
	}
	private var search: UISearchController { navigationSearch.controller }
	private var videoSearchMounted = false
	private let trailing = PageTrailingButton()
	private let menuButton = UserSpacePageMenuButton(type: .custom)
	private lazy var menuItem: UIBarButtonItem = {
		menuButton.frame.size = CGSize(width: 44, height: 44)
		return UIBarButtonItem(customView: menuButton)
	}()
	private var onSelectVideo: ((VideoRouteTarget) -> Void)?

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		isPageVisible = true
		if routeBinder.isSuspended { routeBinder.resume(forceApply: true) }
		routeBinder.defersChanges = animated && transitionCoordinator != nil
		startPageLoads()
		trailing.update(feed == nil ? nil : menuItem, from: self)
		if videoSearchMounted {
			navigationSearch.install(on: libraryNavigationOwner ?? self)
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		routeBinder.defersChanges = false
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if sheet.root == nil { routeBinder.suspend() }
		routeBinder.defersChanges = false
		stopPageLoads()
	}

	private func startPageLoads() {
		guard isPageVisible, let page else { return }
		// Keep completed handles until the corresponding identity or appearance changes.
		if spaceTask == nil {
			spaceTask = Task {
				guard !Task.isCancelled, page.isCurrent else { return }
				await page.viewModel.loadIfNeeded(identity: page.identity)
			}
		}
		if relationTask == nil {
			relationTask = Task {
				guard !Task.isCancelled, page.relationIdentity == .capture(mid: page.mid) else { return }
				await page.relation.load(mid: page.mid)
			}
		}
	}

	private func stopPageLoads() {
		isPageVisible = false
		spaceTask?.cancel()
		spaceTask = nil
		relationTask?.cancel()
		relationTask = nil
	}

	func showCollections() {
		guard let page, page.isCurrent, feed != nil else { return }
		let root = UserSpaceCollectionsController(style: .plain)
		root.onClose = { [weak self] in self?.sheet.dismiss() }
		root.onRefresh = {
			guard page.isCurrent else { return }
			await page.viewModel.loadCollectionsIfNeeded(mid: page.mid, force: true)
		}
		root.onOpenVideo = { [weak self] target in
			self?.sheet.dismiss { [weak self] in
				guard let self, self.page?.identity == page.identity, self.page?.viewModel === page.viewModel,
					  page.isCurrent, viewIfLoaded?.window != nil else { return }
				onSelectVideo?(target)
			}
		}
		root.observeCollections(from: page.viewModel)
		guard sheet.present(root, from: self, form: false, detents: [.medium(), .large()], cleanup: { root.tearDown() }) else { return }
		root.loadInitial(page: page)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
	}

	func openVideoSearch() {
		guard let page, page.isCurrent, feed != nil,
			  page.viewModel.selectedTab == .video, !page.viewModel.showsArticles else { return }
		loadViewIfNeeded()
		let owner = libraryNavigationOwner ?? self
		navigationSearch.install(on: owner)
		videoSearchMounted = true
		let field = search.searchBar.searchTextField
		if !field.isFirstResponder, field.markedTextRange == nil, search.searchBar.text != page.viewModel.videoSearchQuery {
			search.searchBar.text = page.viewModel.videoSearchQuery
		}
		if !search.isActive { search.isActive = true }
		Task { @MainActor [weak self] in
			guard let self, self.videoSearchMounted else { return }
			self.search.searchBar.becomeFirstResponder()
		}
	}

	private func dismissVideoSearch(clearQuery: Bool, deferRemovalIfActive: Bool = false) {
		if clearQuery, let page, page.isCurrent {
			let mid = page.mid
			let model = page.viewModel
			model.videoSearchQuery = ""
			if !model.submittedVideoQuery.isEmpty {
				Task { await model.clearVideoSearch(mid: mid) }
			}
		}
		if clearQuery, search.searchBar.text?.isEmpty == false {
			search.searchBar.text = ""
		}
		videoSearchMounted = false
		if deferRemovalIfActive, search.isActive, search.presentingViewController != nil {
			// Let UIKit finish its native Cancel dismissal and remove the search controller
			// in `didDismissSearchController(_:)` without leaving a mid-flight presentation transition.
			return
		}
		mountedSearch?.remove()
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		guard let page, page.isCurrent else { return }
		page.viewModel.videoSearchQuery = searchText
		if searchText.isEmpty, !page.viewModel.submittedVideoQuery.isEmpty {
			let mid = page.mid
			let model = page.viewModel
			Task { await model.clearVideoSearch(mid: mid) }
		}
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		guard let page, page.isCurrent else { return }
		page.viewModel.videoSearchQuery = searchBar.text ?? ""
		searchBar.resignFirstResponder()
		let mid = page.mid
		let model = page.viewModel
		Task { await model.submitVideoSearch(mid: mid) }
	}

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
		dismissVideoSearch(clearQuery: true, deferRemovalIfActive: true)
	}

	func didDismissSearchController(_ searchController: UISearchController) {
		guard videoSearchMounted, let page, !page.viewModel.submittedVideoQuery.isEmpty else {
			videoSearchMounted = false
			mountedSearch?.remove()
			return
		}
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		self.environment = environment
		feed?.applyHostEnvironment(environment)
		failure?.contentInset.bottom = environment.bottomSafeAreaInset
	}

	func didFinishHostUpdate() {
		feed?.didFinishHostUpdate()
	}

	func updatePage(_ page: UserSpacePage, content: UserSpacePage.Content, ownProfile: Bool,
					comments context: CommentFeedEnvironment, parentLink: ContentLinkContext?,
					defersLinks: Bool, reducesMotion: Bool, onTitle: @escaping (Bool) -> Void) {
		let samePage = self.page?.identity == page.identity && self.page?.viewModel === page.viewModel
		let store = (samePage ? interactions : nil) ?? MomentInteractionStore(logTag: "UserSpace")
		let current = { [weak self] in self?.interactions === store && page.isCurrent }
		let actions = UserSpaceFeedActions(
			onInlineTitleChange: onTitle,
			onSelectVideo: { if current() { _ = context.coordinator?.navigateToVideo($0) } },
			onNavigate: { if current() { context.coordinator?.navigate(to: $0) } },
			onOpenURL: { url in
				guard current() else { return }
				guard BiliURLParser.handlesContent(url) else { context.openURL?(url); return }
				_ = context.coordinator?.openContentURL(url, context: parentLink)
			},
			onPreviewImages: { [weak self] item in
				guard let self, current() else { return }
				preview.show(item, from: self)
			},
			onCommentDynamic: { [weak self] item in
				guard let self, current() else { return }
				if let id = item.idStr, !id.isEmpty {
					MomentDetailSeedCache.seed(item, likeState: store.likeState(for: item))
					context.coordinator?.navigate(to: .momentDetail(id))
					return
				}
				guard comments == nil else { return }
				let fallback = DynamicsCommentPresentation(item)
				if fallback.present(from: self, environment: context, parentLink: parentLink,
									reducesMotion: reducesMotion, defersLinks: defersLinks,
									onClose: { [weak self, weak fallback] in
										if self?.comments === fallback { self?.comments = nil }
									}) {
					comments = fallback
				}
			},
			onRepostDynamic: { [weak self] item in
				guard let self, current() else { return }
				sheet.showRepost(item, from: self, account: .capture()) { text in
					guard current() else { return false }
					return await store.repost(item: item, content: text)
				}
			},
			onSelectDynamicFilter: page.selectDynamicFilter,
			isOwnProfile: ownProfile, interactionStore: store,
			onToggleFollow: { if current() { page.relation.toggleFollow(mid: page.mid) } },
			onUnblock: { page.setBlocked(false) },
			onUnblockLocally: { page.toggleLocalBlock(blocked: false) },
			onOpenCollections: { [weak self] in if current() { self?.showCollections() } },
			onOpenVideoSearch: { [weak self] in if current() { self?.openVideoSearch() } }
		)
		update(page: page, content: content, actions: actions)
		comments?.update(context, parentLink: parentLink, reducesMotion: reducesMotion, defersLinks: defersLinks)
	}

	private func clearPresentations() {
		interactions = nil
		dismissVideoSearch(clearQuery: false)
		preview.dismiss()
		comments?.close(animated: false)
		comments = nil
		sheet.dismiss(animated: false)
	}

	func update(page: UserSpacePage, content: UserSpacePage.Content, actions: UserSpaceFeedActions) {
		if self.page?.relationIdentity != page.relationIdentity || self.page?.relation !== page.relation {
			relationTask?.cancel()
			relationTask = nil
		}
		if self.page?.identity != page.identity || self.page?.viewModel !== page.viewModel {
			spaceTask?.cancel()
			spaceTask = nil
			clearPresentations()
			cancelRetry()
			cancelTabLoad()
			if self.page?.mid != page.mid || self.page?.viewModel !== page.viewModel { removeFeed() }
		}
		self.page = page
		interactions = actions.interactionStore
		startPageLoads()
		switch content {
		case .failure:
			sheet.dismiss(animated: false)
			trailing.update(nil, from: self)
			onSelectVideo = nil
			removeFeed()
			if failure == nil { installFailure() }
		case .feed(let trigger):
			onSelectVideo = actions.onSelectVideo
			let allowsVideoSearch = trigger.selectedTab == .video && !trigger.showsArticles
			if !allowsVideoSearch {
				if videoSearchMounted || mountedSearch?.controller.isActive == true { dismissVideoSearch(clearQuery: false) }
			} else if !trigger.submittedQuery.isEmpty {
				navigationSearch.install(on: libraryNavigationOwner ?? self)
				videoSearchMounted = true
				let field = search.searchBar.searchTextField
				if !field.isFirstResponder, field.markedTextRange == nil, search.searchBar.text != page.viewModel.videoSearchQuery {
					search.searchBar.text = page.viewModel.videoSearchQuery
				}
			} else if videoSearchMounted, !search.isActive {
				dismissVideoSearch(clearQuery: false)
			}
			menuButton.configure(page: page, state: .init(trigger: trigger, isOwnProfile: actions.isOwnProfile))
			trailing.update(menuItem, from: self)
			failure?.removeFromSuperview()
			failure = nil
			if let feed {
				feed.update(mid: page.mid, viewModel: page.viewModel, trigger: trigger, actions: actions)
			} else {
				let child = UserSpaceFeedCollectionViewController(mid: page.mid, viewModel: page.viewModel)
				feed = child
				addChild(child)
				child.applyHostEnvironment(environment)
				child.update(mid: page.mid, viewModel: page.viewModel, trigger: trigger, actions: actions)
				install(child.view)
				child.didMove(toParent: self)
				bindBottomScrollView(child.collectionView)
			}
			let key = TabLoadKey(tab: trigger.selectedTab, showsArticles: trigger.showsArticles)
			guard tabKey != key else { return }
			tabKey = key
			tabTask?.cancel()
			tabTask = Task { await page.loadActiveTabIfNeeded() }
		}
	}

	private func install(_ content: UIView) {
		content.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(content)
		NSLayoutConstraint.activate([
			content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			content.topAnchor.constraint(equalTo: view.topAnchor),
			content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
		])
	}

	private func installFailure() {
		let scroll = UIScrollView()
		scroll.alwaysBounceVertical = true
		scroll.contentInset.bottom = environment.bottomSafeAreaInset
		failure = scroll
		install(scroll)
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		config.image = UIImage(systemName: "exclamationmark.triangle")
		config.text = String(localized: "Load Failed")
		config.button = .filled()
		config.button.title = String(localized: "Retry")
		config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.retryHeader() }
		let feedback = UIContentUnavailableView(configuration: config)
		feedback.tintColor = .biliAccent
		feedback.translatesAutoresizingMaskIntoConstraints = false
		scroll.addSubview(feedback)
		let guide = scroll.contentLayoutGuide
		NSLayoutConstraint.activate([
			feedback.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
			feedback.topAnchor.constraint(equalTo: guide.topAnchor),
			feedback.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
			feedback.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
			feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 320)
		])
	}

	private func retryHeader() {
		guard let page, failure != nil, retryTask == nil, page.isCurrent else { return }
		// refresh clears the failure before its parallel requests finish.
		retryTask = Task { [weak self] in
			defer { if !Task.isCancelled { self?.retryTask = nil } }
			guard !Task.isCancelled, page.isCurrent else { return }
			await page.viewModel.retryHeader(mid: page.mid)
		}
	}

	private func removeFeed() {
		cancelTabLoad()
		guard let feed else { return }
		feed.willMove(toParent: nil)
		feed.view.endEditing(true)
		feed.tearDown()
		feed.view.removeFromSuperview()
		feed.removeFromParent()
		self.feed = nil
	}

	private func cancelRetry() {
		retryTask?.cancel()
		retryTask = nil
	}

	private func cancelTabLoad() {
		tabTask?.cancel()
		tabTask = nil
		tabKey = nil
	}

	func tearDown() {
		routeBinder.stop()
		stopPageLoads()
		clearPresentations()
		mountedSearch?.controller.delegate = nil
		mountedSearch?.controller.searchBar.delegate = nil
		mountedSearch = nil
		trailing.update(nil, from: self)
		onSelectVideo = nil
		cancelRetry()
		removeFeed()
		failure?.removeFromSuperview()
		failure = nil
		page = nil
		environment = UIKitHostEnvironment()
	}
}

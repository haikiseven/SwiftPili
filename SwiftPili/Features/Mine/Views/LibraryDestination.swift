import Observation
import UIKit

extension AppCoordinator {
	func takeLibrarySearch() -> LibraryNavigationSearch {
		defer { preparedLibrarySearch = nil }
		return preparedLibrarySearch ?? LibraryNavigationSearch()
	}
}

@MainActor
final class LibraryNavigationSearch {
	let controller = UISearchController(searchResultsController: nil)
	private var restore: (() -> Void)?

	func install(on owner: UIViewController) {
		let item = owner.navigationItem
		if restore == nil {
			let placement = item.preferredSearchBarPlacement
			let hides = item.hidesSearchBarWhenScrolling
			let definesContext = owner.definesPresentationContext
			restore = { [weak owner, weak controller] in
				guard let owner, let controller, owner.navigationItem.searchController === controller else { return }
				if controller.isActive || controller.presentingViewController != nil {
					UIView.performWithoutAnimation {
						if controller.presentingViewController != nil {
							controller.dismiss(animated: false)
						}
						if controller.isActive {
							controller.isActive = false
						}
					}
				}
				let item = owner.navigationItem
				item.searchController = nil
				item.preferredSearchBarPlacement = placement
				item.hidesSearchBarWhenScrolling = hides
				owner.definesPresentationContext = definesContext
			}
		}
		// Integrated search ignores hidesSearchBarWhenScrolling. Reserve its
		// own row even when the sidebar and toolbar compete for space.
		if !owner.definesPresentationContext { owner.definesPresentationContext = true }
		if item.preferredSearchBarPlacement != .stacked { item.preferredSearchBarPlacement = .stacked }
		if item.hidesSearchBarWhenScrolling { item.hidesSearchBarWhenScrolling = false }
		if item.searchController !== controller { item.searchController = controller }
	}

	func remove() {
		restore?()
		restore = nil
	}
}

/// The API client sends the shared cookie jar. A restored session may be
/// usable before the account roster has a numeric user ID.
struct LibraryReadSession {
	let accountID: String?
	let cookieID: String?
	let hasSession: Bool

	@MainActor
	static func current(auth: AuthManager = .shared, accounts: AccountManager = .shared) -> Self {
		let url = URL(string: "https://api.bilibili.com/x/")!
		let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
		guard cookies.contains(where: { $0.name == "SESSDATA" && !$0.value.isEmpty }) else {
			return Self(accountID: nil, cookieID: nil, hasSession: false)
		}
		return Self(
			accountID: accounts.activeMid ?? auth.dedeUserID,
			cookieID: cookies.first { $0.name == "DedeUserID" }?.value,
			hasSession: true
		)
	}

	func validate() throws(BiliError) {
		guard hasSession else { throw .authRequired }
		if let account = Self.positiveID(accountID), let cookie = Self.positiveID(cookieID), account != cookie {
			throw .authRequired
		}
	}

	@MainActor
	func favoriteOwner(lookup: () async throws -> SessionIdentity = { try await AuthAPI.sessionIdentity() }) async throws -> Int {
		try validate()
		let account = Self.positiveID(accountID)
		let cookie = Self.positiveID(cookieID)
		if let account, account == cookie { return account }
		let identity = try await lookup()
		guard identity.isLogin, let mid = identity.mid, mid > 0,
			  account == nil || account == mid, cookie == nil || cookie == mid else { throw BiliError.authRequired }
		return mid
	}

	private static func positiveID(_ value: String?) -> Int? {
		guard let value, let id = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
		return id
	}

	static func requiresLogin(_ error: any Error) -> Bool {
		switch error as? BiliError {
		case .authRequired, .apiError(code: -101, message: _): true
		default: false
		}
	}
}

func favoriteRouteTarget(
	_ item: FavoriteContentResult.FavoriteMedia
) -> VideoRouteTarget? {
	guard item.isPlayableVideo else { return nil }
	return .make(
		bvid: item.bvid,
		aid: item.id,
		title: item.title,
		coverURL: item.cover ?? "",
		ownerName: item.upper?.name ?? "",
		durationSeconds: item.duration ?? 0,
		isPortraitHint: item.dimension?.isPortrait,
		aspectRatioHint: item.dimension?.effectiveAspectRatio
	)
}

enum LibraryDestination {
	enum Page: Hashable {
		case history, watchLater, favorites, myBangumi
		case people(FollowingListViewModel.Mode, Int?)
		case detail(Int, String, isSeason: Bool)
	}

}

@MainActor
final class LibraryPageSession {
	struct Identity: Hashable {
		let page: LibraryDestination.Page
		let account: UInt64
		let login: UUID
	}

	private weak var page: (any UIKitCollectionControllable)?
	private var appliedBottom: CGFloat?
	private var generation = 0
	private var dismiss: (() -> Void)?
	private var isCurrent: () -> Bool = { false }

	func make(_ identity: Identity, auth: AuthManager, accounts: AccountManager,
			  navigation: AppCoordinator) -> UIViewController {
		precondition(page == nil)
		generation &+= 1
		appliedBottom = nil
		isCurrent = {
			accounts.identityRevision == identity.account && auth.sessionGeneration == identity.login
		}
		let controller: any UIKitCollectionControllable
		switch identity.page {
		case .myBangumi:
			controller = MyBangumiPageController(model: MyBangumiViewModel(auth: auth, accounts: accounts)) {
				[weak self, weak navigation, generation] route in
				guard let self, self.generation == generation, self.page != nil, self.isCurrent() else { return }
				navigation?.navigate(to: route)
			}
		case let .people(mode, mid):
			controller = FollowingPageController(
				model: FollowingListViewModel(mode: mode, mid: mid, authManager: auth, accountManager: accounts),
				coordinator: navigation
			)
		case .history:
			controller = LibraryPageController(source: FullHistoryPage(coordinator: navigation), search: navigation.takeLibrarySearch())
		case .watchLater:
			controller = LibraryPageController(source: WatchLaterPage(coordinator: navigation), search: navigation.takeLibrarySearch())
		case .favorites:
			controller = FavoritesPageController(coordinator: navigation, authManager: auth, accountManager: accounts)
		case let .detail(mediaID, title, isSeason):
			let detail = FavoriteDetailPageController(
				model: FavoriteDetailViewModel(mediaID: mediaID, title: title, isSeason: isSeason),
				coordinator: navigation
			)
			detail.onDismiss = { [weak self, weak detail] in
				guard let self, let detail, self.page === detail, self.isCurrent() else { return }
				self.dismiss?()
			}
			controller = detail
		}
		page = controller
		return controller
	}

	func update(_ controller: UIViewController, bottomInset: CGFloat, dismiss: @escaping () -> Void) {
		guard let page, page === controller, isCurrent() else { return }
		self.dismiss = dismiss
		guard appliedBottom != bottomInset else { return }
		appliedBottom = bottomInset
		page.applyHostEnvironment(.init(bottomSafeAreaInset: bottomInset))
		page.didFinishHostUpdate()
	}

	func detach(_ controller: UIViewController) {
		guard let page, page === controller else { return }
		self.page = nil
		dismiss = nil
		isCurrent = { false }
		page.tearDown()
	}
}

final class LibraryPageHostController: UIViewController, UIKitCollectionControllable {
	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		bottom = environment.bottomSafeAreaInset
		updatePage()
	}

	func tearDown() { detach() }
	private let session = LibraryPageSession()
	private var identity: LibraryPageSession.Identity?
	private weak var navigation: AppCoordinator?
	private weak var auth: AuthManager?
	private weak var accounts: AccountManager?
	private var observation = 0
	private var bottom: CGFloat = 0
	private var dismissPage: (() -> Void)?
	private weak var titleOwner: UIViewController?
	private var previousTitle: String?
	private var previousDisplayMode: UINavigationItem.LargeTitleDisplayMode = .automatic

	func bind(page: LibraryDestination.Page, auth: AuthManager, accounts: AccountManager,
			  navigation: AppCoordinator, bottom: CGFloat, dismiss: @escaping () -> Void) {
		if self.navigation !== navigation || self.auth !== auth || self.accounts !== accounts {
			removePage()
		}
		self.navigation = navigation
		self.auth = auth
		self.accounts = accounts
		self.bottom = bottom
		dismissPage = dismiss
		reconcile(page)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if let page = identity?.page { reconcile(page) }
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installTitleIfNeeded()
	}

	private func installTitleIfNeeded() {
		guard identity?.page == .myBangumi, let owner = libraryChromeOwner else { return }
		guard owner !== titleOwner else { return }
		restoreTitle()
		titleOwner = owner
		previousTitle = owner.navigationItem.title
		previousDisplayMode = owner.navigationItem.largeTitleDisplayMode
		owner.navigationItem.title = String(localized: "My Bangumi")
		owner.navigationItem.largeTitleDisplayMode = .never
	}

	private func restoreTitle() {
		defer { titleOwner = nil; previousTitle = nil }
		guard let item = titleOwner?.navigationItem else { return }
		if item.title == String(localized: "My Bangumi") { item.title = previousTitle }
		if item.largeTitleDisplayMode == .never { item.largeTitleDisplayMode = previousDisplayMode }
	}

	private func reconcile(_ page: LibraryDestination.Page) {
		guard let auth, let accounts, let navigation, dismissPage != nil else { return }
		observation &+= 1
		let next = withObservationTracking {
			_ = auth.isLoggedIn
			return LibraryPageSession.Identity(page: page, account: accounts.identityRevision,
											   login: auth.sessionGeneration)
		} onChange: { [weak self, observation] in
			Task { @MainActor in
				guard let self, self.observation == observation else { return }
				self.reconcile(page)
			}
		}
		if identity != next {
			removePage()
			let child = session.make(next, auth: auth, accounts: accounts, navigation: navigation)
			identity = next
			addChild(child)
			child.view.frame = view.bounds
			child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.addSubview(child.view)
			child.didMove(toParent: self)
			setContentScrollView(child.contentScrollView(for: .bottom), for: .bottom)
		}
		installTitleIfNeeded()
		updatePage()
	}

	private func updatePage() {
		guard identity != nil, let child = children.first else { return }
		session.update(child, bottomInset: bottom) { [weak self] in
			guard let self, self.identity != nil, let owner = self.libraryNavigationOwner,
				  owner.navigationController?.topViewController === owner else { return }
			self.dismissPage?()
		}
	}

	private func removePage() {
		restoreTitle()
		identity = nil
		guard let child = children.first else { return }
		child.willMove(toParent: nil)
		session.detach(child)
		child.viewIfLoaded?.removeFromSuperview()
		child.removeFromParent()
	}

	func detach() {
		observation &+= 1
		dismissPage = nil
		removePage()
	}
}


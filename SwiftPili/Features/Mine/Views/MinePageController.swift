import Observation
import UIKit

@MainActor
@Observable
final class MineHistorySession {
	struct Source {
		let id = UUID()
		let frame: CGRect
		let destination: HistoryItemRouting.Destination?
	}

	private(set) var source: Source?
	@ObservationIgnored private var pending: ((UUID) -> Void)?

	func prepare(frame: CGRect, destination: HistoryItemRouting.Destination? = nil, route: @escaping (UUID) -> Void) {
		pending = route
		source = Source(frame: frame, destination: destination)
	}

	func mounted(_ id: UUID) {
		guard source?.id == id else { return }
		let route = pending
		pending = nil
		// Keep the source for the reverse transition, but never replay the push.
		route?(id)
	}

	func cancelPending() {
		pending = nil
	}
}

enum MineQuickAccessItem: String, Hashable, CaseIterable {
	case favorites, myBangumi, history, watchLater, downloads

	var title: String {
		switch self {
		case .favorites: String(localized: "Favorites")
		case .myBangumi: String(localized: "My Bangumi")
		case .history: String(localized: "History")
		case .watchLater: String(localized: "Watch Later")
		case .downloads: String(localized: "Downloads")
		}
	}

	var icon: String {
		switch self {
		case .favorites: "star.fill"
		case .myBangumi: "play.square.stack.fill"
		case .history: "clock.arrow.circlepath"
		case .watchLater: "clock.fill"
		case .downloads: "arrow.down.circle.fill"
		}
	}

	var tint: UIColor {
		switch self {
		case .favorites: .systemOrange
		case .myBangumi: .systemPink
		case .history: .systemBlue
		case .watchLater: .systemIndigo
		case .downloads: .systemTeal
		}
	}

	var route: Route {
		switch self {
		case .favorites: .favorites
		case .myBangumi: .myBangumi
		case .history: .history
		case .watchLater: .watchLater
		case .downloads: .downloads
		}
	}
}

enum MineQuickAccessPolicy {
	static func items(isLoggedIn: Bool) -> [MineQuickAccessItem] {
		isLoggedIn ? MineQuickAccessItem.allCases : [.downloads]
	}
}

enum MineDestination: Hashable { case login, accounts, settings }

@MainActor
final class MinePageController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIKitCollectionControllable {
	enum Row: Equatable {
		case profile, grid, shortcut(MineQuickAccessItem), history(Int), emptyHistory
		case destination(MineDestination), logout
	}

	private let model: MineViewModel
	private let coordinator: AppCoordinator
	private let auth: AuthManager
	private let accounts: AccountManager
	private let bottomTabs: BottomTabs
	private let generation: UUID
	private let revision: UInt64
	private let sheet = PageNavigationSheet()
	private weak var navigationOwner: UIViewController?
	private var editItem: UIBarButtonItem?
	private var editMid: Int?
	private var dialog: UIAlertController?
	private var selected = true
	private var navigationVisible = false
	private var appeared = false
	private var bottomInset: CGFloat = 0
	private var signedIn = false
	private var hasAccounts = false
	private var sidebar = false
	private var rows: [[Row]] = []
	private var secondaryRows: [[Row]] = []
	private var divided = false
	private var separateHistory = false
	let tableView = UITableView(frame: .zero, style: .insetGrouped)
	private let secondary = UITableView(frame: .zero, style: .insetGrouped)
	var refreshControl: UIRefreshControl? { tableView.refreshControl }
	private var history: [HistoryResult.HistoryItem] = []
	private var historyAccount: BlocklistManager.AccountSource?
	private var load: Task<Void, Never>?
	private var finishedInitialLoad = false
	private var searchPreparation: Task<Void, Never>?
	private var preparedSearch = false
	private var lastReloadAt: Date?
	private static let automaticReloadTTL: TimeInterval = 60
	private var scrollTick: Int?
	private var retired = false
	private var configured = false
	private struct AppearanceKey: Equatable {
		let presentation: CoverPresentation
		let theme: AccentTheme?
		let scope: AccentScope
	}
	private var lastProfileCellState: MineProfileCell.State?
	private var lastAppearanceKey: AppearanceKey?
	private let stateBinder = ObservationBinder<Void>()
	var onDestination: ((MineDestination) -> Void)?
	var openLink: ((URL) -> Void)?
	var historySession: MineHistorySession? {
		didSet {
			if oldValue !== historySession { oldValue?.cancelPending() }
		}
	}

	init(model: MineViewModel, coordinator: AppCoordinator,
		 auth: AuthManager = .shared, accounts: AccountManager = .shared,
		 bottomTabs: BottomTabs = .shared) {
		self.model = model
		self.coordinator = coordinator
		self.auth = auth
		self.accounts = accounts
		self.bottomTabs = bottomTabs
		generation = auth.sessionGeneration
		revision = accounts.identityRevision
		model.bind(authManager: auth, accountManager: accounts)
		super.init(nibName: nil, bundle: nil)
	}

	private var current: Bool {
		!retired && auth.sessionGeneration == generation && accounts.identityRevision == revision
	}

	private var profile: UserInfo? {
		guard current, signedIn, let user = model.userInfo,
			  !auth.isLoggedIn || auth.dedeUserID == String(user.mid) else { return nil }
		return user
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		title = String(localized: "Mine")
		view.backgroundColor = .systemGroupedBackground
		secondary.isHidden = true
		secondary.scrollsToTop = false
		for table in [tableView, secondary] {
			table.dataSource = self
			table.delegate = self
			table.rowHeight = UITableView.automaticDimension
			table.estimatedRowHeight = 58
			table.register(MineProfileCell.self, forCellReuseIdentifier: "profile")
			table.register(MineShortcutsGridCell.self, forCellReuseIdentifier: "grid")
			table.register(MineHistoryCell.self, forCellReuseIdentifier: "history")
			table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
			table.register(UITableViewCell.self, forCellReuseIdentifier: "unavailable")
			view.addSubview(table)
		}
		let control = UIRefreshControl()
		control.addAction(UIAction { [weak self] _ in self?.reload(force: true) }, for: .valueChanged)
		tableView.refreshControl = control
		setContentScrollView(tableView, for: [.top, .bottom])
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitUserInterfaceStyle.self,
			UITraitLegibilityWeight.self,
		]) { (page: MinePageController, _) in
			page.refreshForTraitChange()
		}
		observe()
	}

	private func refreshForTraitChange() {
		lastProfileCellState = nil
		guard current, configured else { return }
		render(reloadTables: true)
	}

	func configure(signedIn: Bool, hasAccounts: Bool, sidebar: Bool) {
		guard current else { return }
		let changed = !configured || self.signedIn != signedIn || self.hasAccounts != hasAccounts || self.sidebar != sidebar
		let loginChanged = configured && self.signedIn != signedIn
		configured = true
		self.signedIn = signedIn
		self.hasAccounts = hasAccounts
		self.sidebar = sidebar
		for table in [tableView, secondary] {
			if sidebar {
				table.tableHeaderView = nil
			} else if table.tableHeaderView == nil {
				// The tab root hides the navigation bar. Let this extra space scroll away with the profile.
				table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: table.bounds.width, height: AppSpacing.xl))
			}
		}
		if loginChanged {
			cancelLoad()
			lastReloadAt = nil
			finishedInitialLoad = false
			dismissPresentations()
			if appeared { reload(force: true) }
		}
		if changed && isViewLoaded {
			render()
			view.setNeedsLayout()
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		navigationVisible = true
		installNavigation()
		if !stateBinder.isSuspended || !animated || transitionCoordinator == nil { resumeContent() }
	}

	private func resumeContent() {
		if stateBinder.isSuspended { stateBinder.resume(forceApply: true) }
		if load == nil, sheet.root == nil { reload() }
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		appeared = true
		prepareLibrarySearch()
		if stateBinder.isSuspended { resumeContent() }
		installNavigation()
		showExpiredSession()
	}

	private func prepareLibrarySearch() {
		guard signedIn, !sidebar, selected, appeared, !preparedSearch, searchPreparation == nil else { return }
		searchPreparation = Task { [weak self] in
			do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
			guard let self else { return }
			searchPreparation = nil
			guard canPresent, signedIn, !sidebar, !tableView.isTracking, !tableView.isDecelerating,
				  view.window?.windowScene?.activationState == .foregroundActive else { return }
			preparedSearch = true
			// Keep one untouched search field for the first library push in this scene.
			if coordinator.preparedLibrarySearch == nil {
				let search = LibraryNavigationSearch()
				_ = search.controller.searchBar.searchTextField
				coordinator.preparedLibrarySearch = search
			}
		}
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		searchPreparation?.cancel()
		searchPreparation = nil
		appeared = false
		navigationVisible = false
		if sheet.root == nil { stateBinder.suspend() }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		removeEditItem()
		cancelLoad()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		layoutTables(division: view.activeVerticalDivision)
		if navigationVisible { installNavigation() }
	}

	func layoutTables(division: CGRect?) {
		let hardwareInsets = UIEdgeInsets(
			top: view.safeAreaInsets.top - additionalSafeAreaInsets.top,
			left: max(0, view.safeAreaInsets.left - additionalSafeAreaInsets.left),
			bottom: view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom,
			right: max(0, view.safeAreaInsets.right - additionalSafeAreaInsets.right)
		)
		let safe = view.bounds.inset(by: hardwareInsets)
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let padPanes = signedIn && division == nil ? PadColumnLayout.panes(
			in: safe, traits: traitCollection, rtl: rtl, minimumWidth: 820,
			primaryRange: 360...480, fraction: 0.44, maximumWidth: 1160
		) : nil
		let panes = padPanes ?? Self.panes(safe: safe, division: division, rtl: rtl)
		if let panes {
			// A table only inherits the page's side margins on the edges it touches. Panes are measured
			// inside the hardware safe area, so extend the outer edges to the page; the table then
			// applies that inset itself instead of ending flush against the bar or the screen corner.
			func reachingPageEdges(_ pane: CGRect) -> CGRect {
				var minX = pane.minX, maxX = pane.maxX
				if abs(minX - safe.minX) < 0.5 { minX = view.bounds.minX }
				if abs(maxX - safe.maxX) < 0.5 { maxX = view.bounds.maxX }
				return CGRect(x: minX, y: view.bounds.minY, width: maxX - minX, height: view.bounds.height)
			}
			tableView.frame = reachingPageEdges(panes.primary)
			secondary.frame = reachingPageEdges(panes.companion)
		} else {
			tableView.frame = view.bounds
		}
		if divided != (panes != nil) || separateHistory != (padPanes != nil) {
			divided = panes != nil
			separateHistory = padPanes != nil
			secondary.isHidden = !divided
			render()
		}
		updateBottomInset()
	}

	private func updateBottomInset() {
		for table in [tableView, secondary] {
			let systemInset = table.adjustedContentInset.bottom - table.contentInset.bottom
			let outside = divided ? max(0, view.bounds.maxY - table.frame.maxY) : 0
			let extra = max(0, bottomInset - systemInset - outside)
			if abs(table.contentInset.bottom - extra) > 0.5 {
				table.contentInset.bottom = extra
			}
		}
	}

	static func panes(safe: CGRect, division: CGRect?, rtl: Bool) -> DetailSplitPolicy.Panes? {
		guard let division, division.height > division.width,
			  division.maxY > safe.minY, division.minY < safe.maxY,
			  division.minX - safe.minX >= 300, safe.maxX - division.maxX >= 300 else { return nil }
		let y = max(safe.minY, 12)
		let left = CGRect(x: safe.minX, y: y, width: division.minX - safe.minX, height: max(0, safe.maxY - y))
		let right = CGRect(x: division.maxX, y: y, width: safe.maxX - division.maxX, height: left.height)
		return .init(primary: rtl ? right : left, companion: rtl ? left : right)
	}

	private func cancelLoad() {
		load?.cancel()
		load = nil
		refreshControl?.endRefreshing()
	}

	private func reload(force: Bool = false) {
		guard signedIn, current, selected, navigationVisible else { refreshControl?.endRefreshing(); return }
		if !force, let lastReloadAt, Date().timeIntervalSince(lastReloadAt) < Self.automaticReloadTTL {
			refreshControl?.endRefreshing()
			return
		}
		load?.cancel()
		load = Task { [weak self, model] in
			guard !Task.isCancelled, self?.current == true else { return }
			async let profile: Void = model.load()
			async let history: Void = model.loadHistory()
			_ = await (profile, history)
			guard let self, !Task.isCancelled, self.current else { return }
			self.refreshControl?.endRefreshing()
			self.load = nil
			self.finishedInitialLoad = true
			self.lastReloadAt = self.profile != nil ? Date() : nil
			if !self.stateBinder.isSuspended { self.render() }
		}
	}

	private func observe() {
		stateBinder.start(initiallySuspended: stateBinder.isSuspended, derive: { [weak self] in
			guard let self, self.current else { return }
			_ = self.accounts.identityRevision
			_ = self.accounts.expiredSessionAlert
			_ = self.model.userInfo
			_ = self.model.userStat
			_ = self.model.history
			_ = self.model.isLoading
			_ = CoverPresentationStore.shared.presentation
			_ = AccentStore.shared.theme
			_ = AccentStore.shared.scope
		}, apply: { [weak self] _, _ in
			guard let self else { return }
			guard self.current else { self.tearDown(); return }
			self.render()
		})
	}

	static func sections(signedIn: Bool, hasAccounts: Bool, sidebar: Bool, accessible: Bool, historyCount: Int) -> [[Row]] {
		var result: [[Row]] = [signedIn ? [.profile] : [.destination(.login)]]
		if !sidebar {
			let items = MineQuickAccessPolicy.items(isLoggedIn: signedIn)
			result.append(accessible || items.count == 1 ? items.map(Row.shortcut) : [.grid])
		}
		if signedIn { result.append(historyCount > 0 ? (0..<min(historyCount, 3)).map(Row.history) : [.emptyHistory]) }
		var settings: [Row] = [.destination(.settings)]
		if signedIn || hasAccounts { settings.insert(.destination(.accounts), at: 0) }
		result.append(settings)
		if signedIn { result.append([.logout]) }
		return result
	}

	private func currentProfileCellState() -> MineProfileCell.State {
		if let user = profile {
			let vip = user.vip?.status == 1
				? user.vip?.label?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
				: nil
			let sign = user.sign?.trimmingCharacters(in: .whitespacesAndNewlines)
			return .user(
				mid: user.mid,
				name: user.name,
				face: user.face,
				level: user.level,
				vipText: vip?.isEmpty == true ? nil : vip,
				coins: user.coins,
				sign: sign?.isEmpty == true ? nil : sign,
				following: model.userStat?.following,
				follower: model.userStat?.follower,
				dynamicCount: model.userStat?.dynamicCount,
				showsEdit: !sidebar,
				accessible: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			)
		}
		if !finishedInitialLoad || model.isLoading || load != nil {
			return .loading
		}
		return .retry
	}

	private func render(reloadTables: Bool = false) {
		guard current, configured else { return }
		installNavigation()
		if let editor = sheet.root as? MineProfileEditorController {
			if let profile, profile.mid == editor.mid {
				editor.update(user: profile)
			} else {
				sheet.dismiss(animated: false)
			}
		}
		showExpiredSession()
		let previousHistory = history
		history = signedIn ? Array(model.history.prefix(3)) : []
		historyAccount = model.historyAccount
		let awaitingHistory = !finishedInitialLoad && historyAccount == nil
		let all = Self.sections(signedIn: signedIn, hasAccounts: hasAccounts, sidebar: sidebar,
							 accessible: traitCollection.preferredContentSizeCategory.isAccessibilityCategory, historyCount: awaitingHistory ? 3 : history.count)
		let nextRows: [[Row]]
		let nextSecondaryRows: [[Row]]
		if separateHistory, signedIn {
			var primary = all
			nextSecondaryRows = [primary.remove(at: Self.splitIndex(all))]
			nextRows = primary
		} else {
			let split = divided ? Self.splitIndex(all) : all.count
			nextRows = Array(all.prefix(split))
			nextSecondaryRows = Array(all.dropFirst(split))
		}
		let previous = rows
		let previousSecondary = secondaryRows
		rows = nextRows
		secondaryRows = nextSecondaryRows

		let profileState = currentProfileCellState()
		let profileChanged = lastProfileCellState != profileState
		lastProfileCellState = profileState

		let appearanceKey = AppearanceKey(
			presentation: CoverPresentationStore.shared.presentation,
			theme: AccentStore.shared.theme,
			scope: AccentStore.shared.scope
		)
		let appearanceChanged = lastAppearanceKey != nil && lastAppearanceKey != appearanceKey
		lastAppearanceKey = appearanceKey

		let historyChanged = previousHistory != history

		func update(_ table: UITableView, from old: [[Row]], to new: [[Row]]) {
			if reloadTables || appearanceChanged || old.count != new.count {
				table.reloadData()
				return
			}
			let historySection = new.firstIndex { $0.first == .history(0) || $0.first == .emptyHistory }
			let changed = new.indices.filter { old[$0] != new[$0] }
			if !changed.isEmpty && (changed.count != 1 || changed.first != historySection) {
				table.reloadData()
				return
			}
			var paths: [IndexPath] = []
			if profileChanged, let section = new.firstIndex(of: [.profile]) {
				paths.append(IndexPath(row: 0, section: section))
			}
			if historyChanged, changed.isEmpty, let section = historySection {
				paths += new[section].indices.map { IndexPath(row: $0, section: section) }
			}
			guard !paths.isEmpty || !changed.isEmpty else { return }
			UIView.performWithoutAnimation {
				if let section = changed.first {
					table.reloadSections(IndexSet(integer: section), with: .none)
				}
				if !paths.isEmpty { table.reconfigureRows(at: paths) }
			}
		}
		update(tableView, from: previous, to: rows)
		if !secondary.isHidden { update(secondary, from: previousSecondary, to: secondaryRows) }
	}

	private func configureProfileCell(_ cell: MineProfileCell, state: MineProfileCell.State) {
		let targetMid: Int? = if case .user(let mid, _, _, _, _, _, _, _, _, _, _, _) = state { mid } else { nil }
		cell.configure(
			state: state,
			traits: traitCollection,
			onOpen: { [weak self, weak cell] in
				guard let self, let cell, self.tableView.indexPath(for: cell) != nil,
					  targetMid == nil || self.profile?.mid == targetMid else { return }
				self.openProfile()
			},
			onEdit: { [weak self, weak cell] in
				guard let self, let cell, self.tableView.indexPath(for: cell) != nil,
					  targetMid == nil || self.profile?.mid == targetMid else { return }
				self.editProfile()
			},
			onNavigate: { [weak self, weak cell] route in
				guard let self, let cell, self.tableView.indexPath(for: cell) != nil else { return }
				self.open(route)
			}
		)
	}

	static func splitIndex(_ sections: [[Row]]) -> Int {
		sections.firstIndex { $0.first == .history(0) || $0.first == .emptyHistory } ?? 1
	}

	private func sections(for table: UITableView) -> [[Row]] {
		table === secondary ? secondaryRows : rows
	}

	func numberOfSections(in tableView: UITableView) -> Int { sections(for: tableView).count }
	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		let rows = sections(for: tableView)
		return rows.indices.contains(section) ? rows[section].count : 0
	}

	func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
		let rows = sections(for: tableView)
		guard rows.indices.contains(section),
			  rows[section].first == .emptyHistory || rows[section].first == .history(0) else { return nil }
		let title = UILabel()
		title.text = String(localized: "Recent History")
		title.font = UIKitFeedFont.font(for: .sectionTitle, traitCollection: traitCollection)
		title.adjustsFontForContentSizeCategory = true
		title.numberOfLines = 0
		title.accessibilityTraits = .header
		let more = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "See All")) { [weak self] action in
			guard let self, let button = action.sender as? UIButton, button.isDescendant(of: self.view) else { return }
			open(.history)
		})
		more.tintColor = .biliAccent
		more.titleLabel?.font = UIKitFeedFont.font(for: .controlLabel, weight: .medium, traitCollection: traitCollection)
		more.titleLabel?.adjustsFontForContentSizeCategory = true
		more.setContentHuggingPriority(.required, for: .horizontal)
		let stack = UIStackView(arrangedSubviews: [title, more])
		stack.alignment = .center
		stack.spacing = 8
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .init(top: 6, leading: 0, bottom: 4, trailing: 0)
		return stack
	}

	private func open(_ route: Route) {
		guard canInteract, signedIn || route == .downloads else { return }
		if let row = SidebarDestination.myContent.first(where: { $0.root == route }),
		   sidebar || bottomTabs.visible.contains(.row(row)) {
			coordinator.contentLinks.cancel()
			coordinator.select(.row(row))
			return
		}
		coordinator.navigate(to: route)
	}

	func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let rows = sections(for: tableView)
		guard rows.indices.contains(path.section), rows[path.section].indices.contains(path.row) else {
			return tableView.dequeueReusableCell(withIdentifier: "unavailable", for: path)
		}
		let row = rows[path.section][path.row]
		switch row {
		case .history(let index):
			let dequeued = tableView.dequeueReusableCell(withIdentifier: "history", for: path)
			guard let cell = dequeued as? MineHistoryCell else { return dequeued }
			cell.configure(history.indices.contains(index) ? history[index] : nil)
			return cell
		case .profile:
			let dequeued = tableView.dequeueReusableCell(withIdentifier: "profile", for: path)
			guard let cell = dequeued as? MineProfileCell else { return dequeued }
			configureProfileCell(cell, state: currentProfileCellState())
			return cell
		case .grid:
			let dequeued = tableView.dequeueReusableCell(withIdentifier: "grid", for: path)
			guard let cell = dequeued as? MineShortcutsGridCell else { return dequeued }
			cell.configure { [weak self, weak cell] route in
				guard let self, let cell, self.tableView.indexPath(for: cell) != nil else { return }
				self.open(route)
			}
			return cell
		default:
			let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: path)
			cell.accessoryType = .disclosureIndicator
			cell.selectionStyle = .default
			cell.isAccessibilityElement = false
			var config = cell.defaultContentConfiguration()
			config.textProperties.numberOfLines = 0
			switch row {
			case .shortcut(let item):
				config.text = item.title
				config.image = UIImage(systemName: item.icon)
				config.imageProperties.tintColor = item.tint
			case .destination(.login):
				config.text = String(localized: "Log In")
				config.textProperties.font = .preferredFont(forTextStyle: .title3)
				config.secondaryText = String(localized: "Access history, favorites, and more.")
				config.image = UIImage(systemName: "person.crop.circle.fill")
				config.imageProperties.preferredSymbolConfiguration = .init(pointSize: 38)
				config.imageProperties.reservedLayoutSize = CGSize(width: 48, height: 48)
				config.imageToTextPadding = 12
				config.secondaryTextProperties.numberOfLines = 0
				config.imageProperties.tintColor = .secondaryLabel
			case .destination(.accounts):
				config.text = String(localized: "Accounts")
				config.image = UIImage(systemName: "person.2.fill")
				config.imageProperties.tintColor = .systemBlue
			case .destination(.settings):
				config.text = String(localized: "Settings")
				config.image = UIImage(systemName: "gearshape.fill")
				config.imageProperties.tintColor = .systemGray
			case .emptyHistory:
				cell.selectionStyle = .none
				cell.accessoryType = .none
				config.text = String(localized: "No Watch History")
				config.textProperties.color = .secondaryLabel
				config.image = UIImage(systemName: "clock.arrow.circlepath")
				config.imageProperties.tintColor = .secondaryLabel
			case .logout:
				cell.accessoryType = .none
				config.text = String(localized: "Logout")
				config.textProperties.color = .systemRed
				config.textProperties.alignment = .center
			case .profile, .grid, .history: break
			}
			cell.contentConfiguration = config
			return cell
		}
	}

	private func openProfile() {
		guard canInteract else { return }
		guard let user = profile else { if load == nil { reload(force: true) }; return }
		UserSpaceSeedCache.seedProfile(mid: user.mid, name: user.name, face: user.face)
		open(.userSpace(user.mid))
	}

	func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		let rows = sections(for: tableView)
		guard canInteract, rows.indices.contains(path.section), rows[path.section].indices.contains(path.row) else { return }
		tableView.deselectRow(at: path, animated: true)
		switch rows[path.section][path.row] {
		case .profile: openProfile()
		case .shortcut(let item): open(item.route)
		case .destination(let destination):
			if let onDestination { onDestination(destination) }
			else { push(destination) }
		case .logout: confirmLogout(at: path)
		case .history(let index):
			guard history.indices.contains(index) else { return }
			let item = history[index]
			guard let destination = HistoryItemRouting.destination(for: item) else { return }
			let cell = tableView.cellForRow(at: path) as? MineHistoryCell
			let frame = cell.map { cell -> CGRect in
				let target = (tabBarController as? ShellTabController)?.view ?? view!
				return cell.cover.convert(cell.cover.bounds, to: target)
					.offsetBy(dx: -target.bounds.minX, dy: -target.bounds.minY)
			} ?? .zero
			let account = historyAccount
			guard let historySession, !frame.isEmpty else {
				HistoryItemRouting.open(item, in: coordinator, account: account)
				return
			}
			historySession.prepare(frame: frame, destination: destination) { [weak self] id in
				guard let self, current, selected, coordinator.selectedTab == .mine,
					  account == BlocklistManager.AccountSource.capture() else { return }
				HistoryItemRouting.open(item, in: coordinator, account: account, zoom: .init(id: id))
			}
			if let id = historySession.source?.id { historySession.mounted(id) }
		default: break
		}
	}

	func historyZoomSource(id: UUID) -> UIView? {
		guard let source = historySession?.source, source.id == id, let destination = source.destination, isViewLoaded,
			  historyAccount == BlocklistManager.AccountSource.capture() else { return nil }
		let tableView = divided ? secondary : self.tableView
		let rows = sections(for: tableView)
		for case let cell as MineHistoryCell in tableView.visibleCells {
			guard let path = tableView.indexPath(for: cell),
				  rows.indices.contains(path.section), rows[path.section].indices.contains(path.row),
				  case .history(let index) = rows[path.section][path.row], history.indices.contains(index),
				  HistoryItemRouting.destination(for: history[index]) == destination,
				  !cell.isHidden, !cell.cover.isHidden,
				  !cell.cover.bounds.isEmpty,
				  tableView.bounds.intersects(cell.cover.convert(cell.cover.bounds, to: tableView)) else { continue }
			return cell.cover
		}
		return nil
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard current else { tearDown(); return }
		loadViewIfNeeded()
		let wasSelected = selected
		selected = environment.isActive && environment.isTabSelected
		bottomInset = environment.bottomSafeAreaInset
		updateBottomInset()
		tableView.scrollsToTop = selected
		if !selected {
			searchPreparation?.cancel()
			searchPreparation = nil
			historySession?.cancelPending()
			cancelLoad()
			removeEditItem()
			dismissPresentations()
		} else if navigationVisible {
			if !wasSelected { prepareLibrarySearch() }
			if !wasSelected && load == nil { reload() }
			installNavigation()
			showExpiredSession()
		}
		if let scrollTick, scrollTick != environment.scrollToTopTick, tableView.scrollsToTop {
			for table in [tableView, secondary] where !table.isHidden {
				table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
			}
		}
		scrollTick = environment.scrollToTopTick
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		searchPreparation?.cancel()
		searchPreparation = nil
		stateBinder.stop()
		if isViewLoaded { tableView.scrollsToTop = false }
		cancelLoad()
		removeEditItem()
		dismissPresentations()
		historySession = nil
		onDestination = nil
		openLink = nil
	}
}

final class MinePageSettingsContainer: UIViewController {
	let hub: SettingsHubPageController

	init(_ hub: SettingsHubPageController) {
		self.hub = hub
		super.init(nibName: nil, bundle: nil)
		title = String(localized: "Settings")
		LegacyBarAppearance.applyTransparentScrollEdge(to: navigationItem)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemGroupedBackground
		view.tintColor = .biliAccent
		addChild(hub)
		hub.view.frame = view.bounds
		hub.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(hub.view)
		setContentScrollView(hub.tableView, for: [.top, .bottom])
		updateChildInsets()
		hub.didMove(toParent: self)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if hub.view.frame != view.bounds {
			hub.view.frame = view.bounds
		}
		updateChildInsets()
	}

	private func updateChildInsets() {
		let bottom = SettingsScaffoldingMetrics.bottomClearance(for: traitCollection)
		if hub.additionalSafeAreaInsets.bottom != bottom {
			hub.additionalSafeAreaInsets.bottom = bottom
		}
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		if parent == nil { hub.tearDown() }
	}
}

extension MinePageController: UIAdaptivePresentationControllerDelegate {
	private func push(_ destination: MineDestination) {
		guard let owner = libraryNavigationOwner, let nav = owner.navigationController,
			  nav.topViewController === owner, nav.transitionCoordinator == nil else { return }

		// Authentication can replace Mine before the completion callback runs.
		func completion(for page: UIViewController) -> () -> Void {
			{ [weak nav, weak page] in
				guard let nav, let page, nav.topViewController === page else { return }
				nav.popViewController(animated: nav.viewIfLoaded?.window != nil)
			}
		}

		let next: UIViewController
		switch destination {
		case .login:
			let login = LoginPageController(pushed: true)
			login.onLogin = completion(for: login)
			next = login
		case .accounts:
			let switcher = AccountSwitcherController(store: accounts)
			switcher.onSwitch = completion(for: switcher)
			next = switcher
		case .settings:
			let hub = SettingsHubPageController(style: .insetGrouped)
				.searchable(placeholder: String(localized: "Search settings"))
			hub.updateRoutes(
				openUser: { [coordinator] in coordinator.navigate(to: .userSpace($0)) },
				openVideo: { [coordinator] in _ = coordinator.navigateToVideo($0) },
				openLink: { [openLink] in openLink?($0) },
				accounts: accounts, auth: auth
			)
			next = MinePageSettingsContainer(hub)
		}
		next.navigationItem.largeTitleDisplayMode = .never
		nav.pushViewController(next, animated: nav.viewIfLoaded?.window != nil)
	}

	private func installNavigation() {
		guard current, selected, navigationVisible, let owner = libraryNavigationOwner,
			  owner.navigationController?.topViewController === owner else {
			removeEditItem()
			return
		}
		let mid = profile?.mid
		if navigationOwner !== owner || editMid != mid {
			removeEditItem()
			navigationOwner = owner
		}
		let item = owner.navigationItem
		if item.title != title { item.title = title }
		if item.largeTitleDisplayMode != .never { item.largeTitleDisplayMode = .never }
		guard let mid else { return }
		if editItem == nil {
			let button = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), style: .plain, target: nil, action: nil)
			button.primaryAction = UIAction(image: button.image) { [weak self, weak button] _ in
				guard let self, let button, editItem === button, profile?.mid == mid,
					  navigationOwner === libraryNavigationOwner,
					  navigationOwner?.navigationItem.rightBarButtonItems?.contains(where: { $0 === button }) == true else { return }
				editProfile()
			}
			button.accessibilityLabel = String(localized: "Edit Profile")
			editItem = button
			editMid = mid
		}
		if let editItem, item.rightBarButtonItems?.contains(where: { $0 === editItem }) != true {
			item.rightBarButtonItems = [editItem] + (item.rightBarButtonItems ?? [])
		}
	}

	private func removeEditItem() {
		if let editItem {
			editItem.isEnabled = false
			navigationOwner?.navigationItem.rightBarButtonItems?.removeAll { $0 === editItem }
		}
		editItem = nil
		editMid = nil
		navigationOwner = nil
	}

	private var isFrontPage: Bool {
		let owner = libraryNavigationOwner
		return current && selected && appeared && !isBeingDismissed && !isMovingFromParent
			&& owner?.navigationController?.topViewController === owner
	}

	private var canInteract: Bool {
		isFrontPage && sheet.root == nil && dialog == nil
			&& presentedViewController == nil && libraryNavigationOwner?.presentedViewController == nil
	}

	private var canPresent: Bool { canInteract && viewIfLoaded?.window != nil }

	private func editProfile() {
		guard canPresent, let user = profile else { return }
		let editor = MineProfileEditorController(user: user, model: model)
		editor.onDone = { [weak self, weak editor] in
			guard let self, let editor, sheet.root === editor else { return }
			sheet.dismiss { [weak self] in self?.showExpiredSession() }
		}
		guard sheet.present(editor, from: self, form: false, detents: [.large()], cleanup: { [weak self] in
			editor.tearDown()
			self?.showExpiredSession()
		}) else { editor.tearDown(); return }
		editor.navigationController?.sheetPresentationController?.prefersGrabberVisible = false
		editor.update(user: user)
	}

	private func confirmLogout(at path: IndexPath) {
		guard canPresent, signedIn, auth.isLoggedIn else { return }
		let alert = logoutDialog(at: path)
		dialog = alert
		alert.presentationController?.delegate = self
		present(alert, animated: true)
	}

	func logoutDialog(at path: IndexPath) -> UIAlertController {
		let alert = UIAlertController(title: String(localized: "Sign out of current account?"),
									  message: nil, preferredStyle: .actionSheet)
		alert.addAction(UIAlertAction(title: String(localized: "Logout"), style: .destructive) { [weak self, weak alert] _ in
			guard let self, let alert, dialog === alert else { return }
			dialog = nil
			guard isFrontPage, signedIn, auth.isLoggedIn else { return }
			cancelLoad()
			auth.logout()
			model.userInfo = nil
			model.userStat = nil
			model.favorites = []
			model.clearHistory()
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self, weak alert] _ in
			self?.finishDialog(alert)
		})
		// The row may be recycled while the action sheet is up.
		let tableView = divided && !separateHistory ? secondary : self.tableView
		alert.popoverPresentationController?.sourceView = tableView
		alert.popoverPresentationController?.sourceRect = tableView.rectForRow(at: path)
		return alert
	}

	private func showExpiredSession() {
		guard canPresent, let name = accounts.expiredSessionAlert else { return }
		let message = String(format: String(localized: "%@'s login is no longer valid. Log in again via Add Account."), name)
		let alert = UIAlertController(title: String(localized: "Session expired"), message: message, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self, weak alert] _ in
			guard let self, let alert, dialog === alert, current else { return }
			if accounts.expiredSessionAlert == name { accounts.expiredSessionAlert = nil }
			finishDialog(alert)
		})
		dialog = alert
		present(alert, animated: true)
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		finishDialog(presentationController.presentedViewController)
	}

	private func finishDialog(_ alert: UIViewController?) {
		guard let alert, dialog === alert else { return }
		dialog = nil
		if let transition = alert.transitionCoordinator {
			transition.animate(alongsideTransition: nil) { [weak self] _ in self?.showExpiredSession() }
		} else {
			showExpiredSession()
		}
	}

	private func dismissPresentations() {
		sheet.dismiss(animated: false)
		if let dialog, dialog.presentingViewController?.presentedViewController === dialog {
			dialog.dismiss(animated: false)
		}
		dialog = nil
	}
}

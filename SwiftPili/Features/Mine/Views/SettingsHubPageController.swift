import Observation
import UIKit

@MainActor
final class SettingsHubPageController: UITableViewController, UISearchBarDelegate {
	private var state = SettingsHubPageState()
	// Part of the list rather than the navigation bar: UIKit keeps navigation-bar search hidden until a
	// push finishes, so it appeared late; here it slides in with the rows and lines up with them.
	private let searchHeader = SettingsSearchHeader()
	var searchBar: UISearchBar { searchHeader.bar }
	private var summary = SettingsHubSummary()
	private var summaries: [SettingsHubPageState.Row: String] = [:]
	private var cacheTask: Task<Void, Never>?
	private var defersSummaries = false
	private var summariesPending = false
	private var refreshQueued = false
	private var observing = false
	private var retired = false
	private let pages = NSHashTable<SettingsStackPage>.weakObjects()
	private var openUser: ((Int) -> Void)?
	private var openVideo: ((VideoRouteTarget) -> Void)?
	private var openLink: ((URL) -> Void)?
	private var accounts = AccountManager.shared
	private var auth = AuthManager.shared

	func updateRoutes(openUser: @escaping (Int) -> Void, openVideo: @escaping (VideoRouteTarget) -> Void,
					  openLink: @escaping (URL) -> Void, accounts: AccountManager, auth: AuthManager) {
		guard !retired else { return }
		self.openUser = openUser
		self.openVideo = openVideo
		self.openLink = openLink
		self.accounts = accounts
		self.auth = auth
	}

	func searchable(placeholder: String) -> Self {
		searchBar.placeholder = placeholder
		return self
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.backgroundColor = .systemGroupedBackground
		tableView.keyboardDismissMode = .onDrag
		tableView.register(UITableViewCell.self, forCellReuseIdentifier: "setting")
		searchBar.delegate = self
		searchHeader.frame.size.height = searchHeader.preferredHeight
		tableView.tableHeaderView = searchHeader
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: SettingsHubPageController, _) in
			page.tableView.reloadData()
		}
		NotificationCenter.default.addObserver(
			self, selector: #selector(defaultsChanged),
			name: UserDefaults.didChangeNotification, object: UserDefaults.standard
		)
		refreshSummaries()
		didRunInitialSummaries = true
	}

	private var didRunInitialSummaries = false

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		defersSummaries = animated && transitionCoordinator != nil
		if didRunInitialSummaries {
			didRunInitialSummaries = false
		} else {
			refreshSummaries()
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !retired else { return }
		defersSummaries = false
		if summariesPending { refreshSummaries() }
		refreshCache()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		defersSummaries = true
		cacheTask?.cancel()
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		for page in pages.allObjects { page.tearDown() }
		openUser = nil
		openVideo = nil
		openLink = nil
		NotificationCenter.default.removeObserver(self)
		cacheTask?.cancel()
		searchBar.delegate = nil
	}

	@objc nonisolated private func defaultsChanged() {
		Task { @MainActor [weak self] in
			self?.scheduleSummaries()
		}
	}

	private func scheduleSummaries() {
		guard !retired, !refreshQueued, viewIfLoaded?.window != nil else { return }
		guard !defersSummaries else { summariesPending = true; return }
		refreshQueued = true
		scheduleMainRunloopTurn { [weak self] in
			guard let self else { return }
			refreshQueued = false
			if viewIfLoaded?.window != nil { refreshSummaries() }
		}
	}

	private func refreshSummaries() {
		guard !retired else { return }
		summariesPending = defersSummaries
		guard !defersSummaries else { return }
		let previous = summaries
		// Only re-arm observation after its one-shot callback, not on every defaults change.
		if observing {
			readSummaries()
		} else {
			observing = true
			withObservationTracking {
				readSummaries()
			} onChange: { [weak self] in
				Task { @MainActor in
					guard let self else { return }
					self.observing = false
					self.scheduleSummaries()
				}
			}
		}
		guard !previous.isEmpty, state.query.isEmpty, previous != summaries else { return }
		let changed = (tableView.indexPathsForVisibleRows ?? []).filter { path in
			let row = state.sections[path.section].rows[path.row]
			return previous[row] != summaries[row]
		}
		if !changed.isEmpty { tableView.reconfigureRows(at: changed) }
	}

	private func readSummaries() {
		tableView.tintColor = .biliAccent
		for category in SettingsCategory.allCases {
			summaries[.category(category)] = summary.categorySummary(for: category)
		}
		for shortcut in SettingsOverlayShortcut.allCases {
			summaries[.overlay(shortcut)] = summary.overlaySummary(for: shortcut)
		}
	}

	private func refreshCache() {
		guard !retired else { return }
		cacheTask?.cancel()
		cacheTask = Task { [weak self] in
			let bytes = await CacheManager.currentDiskUsage()
			guard !Task.isCancelled, let self else { return }
			let size = CacheManager.format(bytes)
			guard self.summary.cacheSize != size else { return }
			self.summary.cacheSize = size
			let row = SettingsHubPageState.Row.category(.networkStorage)
			self.summaries[row] = self.summary.categorySummary(for: .networkStorage)
			guard self.state.query.isEmpty, let path = self.tableView.indexPathsForVisibleRows?.first(where: {
				self.state.sections[$0.section].rows[$0.row] == row
			}) else { return }
			self.tableView.reconfigureRows(at: [path])
		}
	}

	func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
		state.search(searchText)
		if state.sections.isEmpty {
			var empty = UIContentUnavailableConfigurationState(traitCollection: traitCollection)
			empty.searchText = state.query
			let configuration = UIContentUnavailableConfiguration.search().updated(for: empty)
			tableView.backgroundView = UIContentUnavailableView(configuration: configuration)
		} else {
			tableView.backgroundView = nil
		}
		tableView.reloadData()
		tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
	}

	func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
		searchBar.setShowsCancelButton(true, animated: true)
	}

	func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
		searchBar.setShowsCancelButton(false, animated: true)
	}

	func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
		searchBar.resignFirstResponder()
	}

	func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
		searchBar.text = ""
		self.searchBar(searchBar, textDidChange: "")
		searchBar.resignFirstResponder()
	}

	override func numberOfSections(in tableView: UITableView) -> Int { state.sections.count }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		state.sections[section].rows.count
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		state.sections[section].title
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let row = state.sections[indexPath.section].rows[indexPath.row]
		let cell = tableView.dequeueReusableCell(withIdentifier: "setting", for: indexPath)
		var content: UIListContentConfiguration
		if case .overlay = row {
			content = .valueCell()
		} else {
			content = .subtitleCell()
			content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
			content.secondaryTextProperties.color = .secondaryLabel
			content.secondaryTextProperties.numberOfLines = 1
		}
		cell.accessoryType = .disclosureIndicator
		cell.isUserInteractionEnabled = true
		cell.accessibilityTraits = .button
		switch row {
		case .category(let category):
			content.text = category.localizedTitle
			content.secondaryText = summaries[row]
			content.secondaryTextProperties.numberOfLines = 2
			content.image = UIImage(systemName: category.symbol)
			content.imageProperties.tintColor = category.iconTint
		case .overlay(let shortcut):
			content.text = shortcut.localizedTitle
			content.secondaryText = summaries[row]
			content.image = UIImage(systemName: shortcut.symbol)
			content.imageProperties.tintColor = shortcut.iconTint
		case .result(let entry):
			content.text = entry.localizedTitle
			content.secondaryText = entry.categoryBreadcrumb
			content.image = UIImage(systemName: entry.symbol)
			content.imageProperties.tintColor = entry.category.iconTint
		}
		cell.backgroundConfiguration = .listCell()
		content.textProperties.numberOfLines = 0
		if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
			content.secondaryTextProperties.numberOfLines = 0
			content.textToSecondaryTextVerticalPadding = AppSpacing.xs
		}
		content.imageProperties.reservedLayoutSize = CGSize(width: 26, height: 0)
		cell.contentConfiguration = content
		return cell
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		guard !retired, state.sections.indices.contains(indexPath.section),
			  state.sections[indexPath.section].rows.indices.contains(indexPath.row) else { return }
		tableView.deselectRow(at: indexPath, animated: true)
		searchBar.resignFirstResponder()
		let row = state.sections[indexPath.section].rows[indexPath.row]
		open(row.destination)
	}
}

/// Puts the search field, not the bar's padded bounds, on the same edges as the grouped rows.
/// A table header does not inherit the table's layout margins, so it reads them from the table.
private final class SettingsSearchHeader: UIView {
	let bar = UISearchBar()
	private var lastLaidOutBounds: CGRect = .zero
	private var lastLaidOutMargins: UIEdgeInsets = .zero

	var preferredHeight: CGFloat { bar.sizeThatFits(CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)).height }

	override init(frame: CGRect) {
		super.init(frame: frame)
		bar.searchBarStyle = .minimal
		addSubview(bar)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		let margins = superview?.layoutMargins ?? .zero
		guard bounds != lastLaidOutBounds || margins != lastLaidOutMargins else { return }
		lastLaidOutBounds = bounds
		lastLaidOutMargins = margins
		bar.frame = bounds
		bar.layoutIfNeeded()
		let padding = bar.searchTextField.frame.minX
		bar.frame = CGRect(x: margins.left - padding, y: 0,
						   width: bounds.width - margins.left - margins.right + 2 * padding,
						   height: bounds.height)
	}
}

@MainActor
private protocol SettingsLeafController: UITableViewController {
	func tearDown()
}

extension FeedGridSettingsController: SettingsLeafController {}
extension DuoCoverPlayerSettingsController: SettingsLeafController {}
extension SettingsCategoryController: SettingsLeafController {}
extension ColorSettingsPageController: SettingsLeafController {}
extension BottomTabsController: SettingsLeafController {}
extension SponsorBlockSettingsPageController: SettingsLeafController {}
extension CommentCheckPageController: SettingsLeafController {}
extension ExperimentalSettingsPageController: SettingsLeafController {}
extension DanmakuGlobalPageController: SettingsLeafController {}
extension LocalFilterPageController: SettingsLeafController {}
extension CommentAIFilterPageController: SettingsLeafController {}
extension BlockedUsersPageController: SettingsLeafController {}
extension CDNSettingsPageController: SettingsLeafController {}
extension SettingsBackupPageController: SettingsLeafController {}
extension AboutPageController: SettingsLeafController {}
extension PlayerSettingsFormController: SettingsLeafController {
	fileprivate func tearDown() { detach() }
}
extension CDNProviderPriorityController: SettingsLeafController {
	fileprivate func tearDown() {}
}
extension HangReportPageController: SettingsLeafController {
	fileprivate func tearDown() {}
}

// The stack owns the readable column and back item. A covered page stays live until an actual pop.
@MainActor
private final class SettingsStackPage: UIViewController {
	private(set) var content: any SettingsLeafController
	private var retired = false
	private let binder = ObservationBinder<Void>()
	var refresh: (() -> Void)?
	var loadTask: Task<Void, Never>?

	init(_ content: any SettingsLeafController, title: String) {
		self.content = content
		super.init(nibName: nil, bundle: nil)
		self.title = title
		navigationItem.largeTitleDisplayMode = .never
		LegacyBarAppearance.applyTransparentScrollEdge(to: navigationItem)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		guard !retired else { return }
		view.backgroundColor = .systemGroupedBackground
		mount()
		updateContentInsets()
		observe()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		updateContentInsets()
	}

	private func updateContentInsets() {
		let bottom = content is HangReportPageController ? 0 : SettingsScaffoldingMetrics.bottomClearance(for: traitCollection)
		if content.additionalSafeAreaInsets.bottom != bottom {
			content.additionalSafeAreaInsets.bottom = bottom
		}
	}

	private func mount() {
		addChild(content)
		let column = content.view!
		column.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(column)
		NSLayoutConstraint.activate([
			column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			column.topAnchor.constraint(equalTo: view.topAnchor),
			column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		setContentScrollView(content.tableView, for: [.top, .bottom])
		content.didMove(toParent: self)
	}

	func replaceBlockedUsers(with page: BlockedUsersPageController) {
		content.tearDown()
		content.willMove(toParent: nil)
		content.view.removeFromSuperview()
		content.removeFromParent()
		content = page
		mount()
		updateContentInsets()
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if binder.isSuspended { binder.resume(forceApply: true) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		binder.suspend()
	}

	private func observe() {
		binder.start(initiallySuspended: binder.isSuspended, derive: { [weak self] in
			guard let self, !self.retired else { return }
			self.view.tintColor = .biliAccent
			self.refresh?()
		}, apply: { _, _ in })
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		if parent == nil { tearDown() }
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		binder.stop()
		loadTask?.cancel()
		refresh = nil
		navigationItem.rightBarButtonItems = nil
		content.tearDown()
	}
}

extension SettingsHubPageController {
	func open(_ route: SettingsHubDestination) {
		guard let nav = activeNavigation(from: self) else { return }
		switch route {
		case .category(let category): pushCategory(.category(category), on: nav)
		case .detail(let detail): open(detail, on: nav)
		}
	}
}

private extension SettingsHubPageController {
	func activeNavigation(from source: UIViewController) -> UINavigationController? {
		guard !retired, let owner = libraryNavigationOwner, let outer = owner.navigationController,
			  let top = source.libraryNavigationOwner, let nav = top.navigationController,
			  nav.topViewController === top,
			  !top.isMovingFromParent, !nav.isBeingDismissed, nav.transitionCoordinator == nil,
			  nav.presentedViewController == nil, top.presentedViewController == nil else { return nil }
		if nav !== outer {
			guard nav.parent === owner, outer.topViewController === owner,
				  nav.viewIfLoaded?.isHidden == false, outer.transitionCoordinator == nil,
				  outer.presentedViewController == nil, !outer.isBeingDismissed else { return nil }
		}
		if source !== self {
			guard let page = top as? SettingsStackPage, pages.contains(page), page.content === source else { return nil }
		}
		return nav
	}

	func push(_ page: SettingsStackPage, on nav: UINavigationController) {
		pages.add(page)
		nav.pushViewController(page, animated: nav.viewIfLoaded?.window != nil)
	}

	private func makeCategoryStackPage(_ screen: SettingsScreen) -> SettingsStackPage {
		let category = SettingsCategoryController(screen: screen)
		switch screen {
		case .picker: break
		case .category:
			category.onOpen = { [weak self, weak category] detail in
				guard let self, let category, let nav = activeNavigation(from: category) else { return }
				open(detail, on: nav)
			}
		}
		return SettingsStackPage(category, title: screen.title)
	}

	private func pushCategory(_ screen: SettingsScreen, on nav: UINavigationController) {
		push(makeCategoryStackPage(screen), on: nav)
	}

	func open(_ detail: SettingsDetail, on nav: UINavigationController) {
		let experiments = ExperimentalSettingsStore.shared
		let page: SettingsStackPage
		switch detail {
		case .quality(let preference):
			pushCategory(.picker(preference), on: nav)
			return
		case .bottomTabs:
			page = SettingsStackPage(BottomTabsController(), title: String(localized: "Customize Bottom Tabs"))
		case .colors:
			page = SettingsStackPage(ColorSettingsPageController(), title: String(localized: "Color"))
		case .equalizer:
			guard let access = experiments.captureAccess(.equalizer) else { return }
			let form = PlayerSettingsFormController()
			page = SettingsStackPage(form, title: String(localized: "Equalizer"))
			page.refresh = {
				_ = experiments.isCurrentAccess(access)
				form.configure(PlayerFormSection.equalizer(player: .shared, access: access), overlay: false) {
					experiments.isCurrentAccess(access)
				}
			}
		case .enhancement:
			guard let access = experiments.captureAccess(.videoEnhancement) else { return }
			page = SettingsStackPage(VideoEnhancementSettingsPageController(access: access),
									 title: String(localized: "Video Enhancement"))
		case .danmaku:
			let danmaku = DanmakuGlobalPageController()
			page = SettingsStackPage(danmaku, title: String(localized: "Danmaku"))
			page.refresh = {
				if danmaku.cloud.source != BlocklistManager.AccountSource.capture() { danmaku.syncAccount() }
			}
		case .subtitles:
			let form = PlayerSettingsFormController()
			page = SettingsStackPage(form, title: String(localized: "Subtitles"))
			page.refresh = {
				form.configure(PlayerFormSection.subtitleDefaults(player: .shared), overlay: false) { true }
			}
		case .sponsorBlock:
			page = SettingsStackPage(SponsorBlockSettingsPageController(store: SponsorBlockManager.shared),
									 title: String(localized: "SponsorBlock"))
		case .localFilter:
			page = localFilter()
		case .aiFilter:
			page = aiFilter()
		case .commentCheck:
			guard let access = experiments.captureAccess(.commentTools) else { return }
			page = SettingsStackPage(CommentCheckPageController(access: access), title: String(localized: "Comment Check"))
		case .blocked:
			page = blockedUsers()
		case .cdn:
			let cdn = CDNSettingsPageController()
			page = SettingsStackPage(cdn, title: String(localized: "CDN Settings"))
			cdn.onOpenPriority = { [weak self, weak cdn] in
				guard let self, let cdn, let nav = activeNavigation(from: cdn) else { return }
				push(providerPriority(), on: nav)
			}
		case .reports:
			page = reports()
		case .experiments:
			page = SettingsStackPage(ExperimentalSettingsPageController(style: .insetGrouped),
									 title: String(localized: "Experimental Features"))
		case .backup:
			let backup = SettingsBackupPageController(style: .insetGrouped)
			page = SettingsStackPage(backup, title: String(localized: "Settings Backup & Restore"))
			page.refresh = { backup.updateAccount(AccountManager.shared.identityRevision) }
		case .about:
			let about = AboutPageController()
			page = SettingsStackPage(about, title: String(localized: "About"))
			about.openLink = { [weak self, weak about] url in
				guard let self, let about, activeNavigation(from: about) != nil else { return }
				openLink?(url)
			}
		case .gridLayout:
			page = SettingsStackPage(FeedGridSettingsController(style: .insetGrouped), title: String(localized: "Grid Columns"))
		case .duoCoverPlayer:
			page = SettingsStackPage(DuoCoverPlayerSettingsController(style: .insetGrouped),
									 title: String(localized: "Cover Display Player Layout"))
		case .channels, .wizard, .tvCompanion:
			// SettingsCategoryController owns these sheets and their dismissal.
			return
		}
		push(page, on: nav)
	}
}

private extension SettingsHubPageController {
	func blockedList() -> BlockedUsersPageController {
		let list = BlockedUsersPageController()
		list.openUser = { [weak self, weak list] mid in
			guard let self, let list, activeNavigation(from: list) != nil else { return }
			openUser?(mid)
		}
		return list
	}

	func blockedUsers() -> SettingsStackPage {
		let page = SettingsStackPage(blockedList(), title: String(localized: "Blocked Users"))
		var revision = accounts.identityRevision
		var session = auth.sessionGeneration
		page.refresh = { [weak self, weak page] in
			guard let self, let page else { return }
			let nextRevision = accounts.identityRevision
			let nextSession = auth.sessionGeneration
			_ = auth.isLoggedIn
			guard revision != nextRevision || session != nextSession else { return }
			revision = nextRevision
			session = nextSession
			page.replaceBlockedUsers(with: blockedList())
		}
		return page
	}

	func aiFilter() -> SettingsStackPage {
		let filter = CommentAIFilterPageController(state: .init(screen: .settings, access: nil))
		filter.open = { [weak self, weak filter] screen, receipt in
			guard let self, let filter, let nav = activeNavigation(from: filter), screen != .settings,
				  receipt.feature == .aiCommentFilter, ExperimentalSettingsStore.shared.isCurrentAccess(receipt) else { return }
			let detail = CommentAIFilterPageController(state: .init(screen: screen, access: receipt))
			push(SettingsStackPage(detail, title: screen.title), on: nav)
		}
		return SettingsStackPage(filter, title: CommentAIFilterScreen.settings.title)
	}

	func localFilter() -> SettingsStackPage {
		let filter = LocalFilterPageSettings()
		filter.open = { [weak self, weak filter] route in
			guard let self, let filter, let nav = activeNavigation(from: filter) else { return }
			switch route {
			case .settings: return
			case .cloud:
				let cloud = LocalFilterPageCloud()
				let page = SettingsStackPage(cloud, title: route.title)
				page.refresh = {
					_ = BlocklistManager.AccountSource.capture()
					cloud.syncAccount()
				}
				push(page, on: nav)
			case .ups, .videos, .title, .comment:
				push(rules(route), on: nav)
			}
		}
		return SettingsStackPage(filter, title: LocalFilterPageRoute.settings.title)
	}

	func rules(_ route: LocalFilterPageRoute) -> SettingsStackPage {
		let rules = LocalFilterPageRules(route: route)
		let page = SettingsStackPage(rules, title: route.title)
		rules.openUP = { [weak self, weak rules] mid in
			guard let self, let rules, activeNavigation(from: rules) != nil else { return }
			openUser?(mid)
		}
		rules.openVideo = { [weak self, weak rules] target in
			guard let self, let rules, activeNavigation(from: rules) != nil else { return }
			openVideo?(target)
		}
		if route == .ups {
			var request = 0
			let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self, weak rules] _ in
				guard let self, let rules, activeNavigation(from: rules) != nil else { return }
				request += 1
				rules.handleAddRequest(request)
			})
			add.accessibilityLabel = String(localized: "Add UP by UID")
			page.navigationItem.rightBarButtonItem = add
		}
		return page
	}

	func providerPriority() -> SettingsStackPage {
		let state = CDNProviderPriorityState()
		let list = CDNProviderPriorityController(priority: state)
		let page = SettingsStackPage(list, title: String(localized: "Provider Priority"))
		let reset = UIBarButtonItem(primaryAction: UIAction(title: String(localized: "Reset")) { [weak self, weak list] _ in
			guard let self, let list, activeNavigation(from: list) != nil else { return }
			state.reset()
		})
		page.navigationItem.rightBarButtonItem = reset
		page.refresh = { reset.isEnabled = state.canReset }
		return page
	}

	func reports() -> SettingsStackPage {
		let state = HangReportPageState()
		let list = HangReportPageController(style: .plain)
		let page = SettingsStackPage(list, title: String(localized: "App Reports"))
		let copy = UIBarButtonItem(primaryAction: UIAction { [weak self, weak list] _ in
			guard let self, let list, activeNavigation(from: list) != nil else { return }
			state.copyAll { UIPasteboard.general.string = $0 }
		})
		let refresh = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { [weak self, weak list] _ in
			guard let self, let list, activeNavigation(from: list) != nil else { return }
			state.refresh()
		})
		page.navigationItem.rightBarButtonItems = [refresh, copy]
		var loaded: Int?
		page.refresh = { [weak page] in
			guard let page else { return }
			list.display(state.entries)
			copy.isEnabled = !state.entries.isEmpty
			copy.image = UIImage(systemName: state.copied ? "checkmark" : "doc.on.doc")
			copy.accessibilityLabel = state.copied ? String(localized: "Copied") : String(localized: "Copy All")
			guard loaded != state.revision else { return }
			loaded = state.revision
			page.loadTask?.cancel()
			page.loadTask = Task { await state.load() }
		}
		return page
	}
}

private extension SettingsCategory {
	var iconTint: UIColor {
		switch self {
		case .appearanceLayout: .systemIndigo
		case .playbackBehavior: .systemBlue
		case .mediaAudio: .systemPurple
		case .communityPrivacy: .systemOrange
		case .networkStorage: .systemGreen
		case .diagnosticsAbout: .systemGray
		}
	}
}

import Kingfisher
import Observation
import UIKit

/// A row can move when the same conversation is laid out in a narrower pane.
@MainActor
struct MessageReadingAnchor<ID: Equatable> {
	private let id: ID
	private let offset: CGFloat

	init?<Row>(table: UITableView, rows: [Row], id: KeyPath<Row, ID>) {
		let top = table.contentOffset.y + table.adjustedContentInset.top
		guard let path = table.indexPathForRow(at: CGPoint(x: table.bounds.midX, y: top))
			?? table.indexPathsForVisibleRows?.first, rows.indices.contains(path.row) else { return nil }
		self.id = rows[path.row][keyPath: id]
		offset = table.rectForRow(at: path).minY - top
	}

	func restore<Row>(table: UITableView, rows: [Row], id: KeyPath<Row, ID>) {
		guard let row = rows.firstIndex(where: { $0[keyPath: id] == self.id }) else { return }
		let path = IndexPath(row: row, section: 0)
		table.layoutIfNeeded()
		if table.indexPathsForVisibleRows?.contains(path) != true {
			table.scrollToRow(at: path, at: .top, animated: false)
			table.layoutIfNeeded()
		}
		let top = table.rectForRow(at: path).minY - table.adjustedContentInset.top
		let bottom = table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom
		let target = max(-table.adjustedContentInset.top, min(bottom, top - offset))
		table.setContentOffset(CGPoint(x: 0, y: target), animated: false)
	}
}

// MARK: - Normalized Models

struct UIKitMessageCategoryRowModel: Equatable {
	let tab: MessageTab
	let title: String
	let icon: String
	let tint: UIColor
	let unreadCount: Int
	let isSelected: Bool
}

struct UIKitMessageSessionRowModel: Equatable {
	let talkerID: Int
	let displayName: String
	let face: String?
	let timeText: String?
	let previewText: String
	let unreadCount: Int
	let isSelected: Bool
	let isClickable: Bool
}

struct UIKitMessageNotificationRowModel: Equatable, Identifiable {
	struct Source: Equatable {
		let title: String
		let badge: String?
		let imageURL: String?
	}

	let id: String
	let avatarURL: String?
	let secondaryAvatarURL: String?
	let hasAvatarSlot: Bool
	let avatarUID: Int?
	let fallbackIcon: String?
	let fallbackTint: UIColor?
	let title: String
	let titleSuffix: String?
	let contextText: String?
	let contextIcon: String?
	let timeText: String?
	let bodyText: String?
	let bodyIsSecondary: Bool
	let bodyLineLimit: Int
	let quoteText: String?
	let source: Source?
	let actionLabel: String?
	let isSystemCard: Bool
	let destination: MessageNotificationDestination?
	var isInteractive: Bool { destination != nil }

	init(
		id: String,
		avatarURL: String?,
		secondaryAvatarURL: String? = nil,
		hasAvatarSlot: Bool,
		avatarUID: Int?,
		fallbackIcon: String? = nil,
		fallbackTint: UIColor? = nil,
		title: String,
		titleSuffix: String? = nil,
		contextText: String? = nil,
		contextIcon: String? = nil,
		timeText: String?,
		bodyText: String?,
		bodyIsSecondary: Bool,
		bodyLineLimit: Int,
		quoteText: String?,
		source: Source? = nil,
		actionLabel: String?,
		isSystemCard: Bool = false,
		destination: MessageNotificationDestination?
	) {
		self.id = id
		self.avatarURL = avatarURL
		self.secondaryAvatarURL = secondaryAvatarURL
		self.hasAvatarSlot = hasAvatarSlot
		self.avatarUID = avatarUID
		self.fallbackIcon = fallbackIcon
		self.fallbackTint = fallbackTint
		self.title = title
		self.titleSuffix = titleSuffix?.isEmpty == true ? nil : titleSuffix
		self.contextText = contextText?.isEmpty == true ? nil : contextText
		self.contextIcon = contextIcon?.isEmpty == true ? nil : contextIcon
		self.timeText = timeText
		self.bodyText = bodyText
		self.bodyIsSecondary = bodyIsSecondary
		self.bodyLineLimit = bodyLineLimit
		self.quoteText = quoteText?.isEmpty == true ? nil : quoteText
		self.source = source
		self.actionLabel = actionLabel
		self.isSystemCard = isSystemCard
		self.destination = destination
	}
}

@MainActor
private final class MessageScrollFriendlyTableView: UITableView {
	override func touchesShouldCancel(in view: UIView) -> Bool {
		true
	}
}

// A pushed notification page may outlive the center's window attachment.
final class MessageSceneActivity: UIView {
	private(set) var active = true
	var onChange: (() -> Void)?

	override func didMoveToWindow() {
		super.didMoveToWindow()
		let center = NotificationCenter.default
		center.removeObserver(self)
		guard let scene = window?.windowScene else {
			setActive(window != nil)
			return
		}
		for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification,
					 UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
			center.addObserver(self, selector: #selector(changed(_:)), name: name, object: scene)
		}
		setActive(scene.activationState == .foregroundActive)
	}

	@objc private func changed(_ note: Notification) {
		setActive(note.name == UIScene.didActivateNotification)
	}

	func setActive(_ value: Bool) {
		guard active != value else { return }
		active = value
		onChange?()
	}

	func stop() {
		onChange = nil
		removeFromSuperview()
		NotificationCenter.default.removeObserver(self)
	}
}

@MainActor
class MessageTablePageController: UIViewController, UIKitCollectionControllable {
	let model: MessageCenterViewModel
	let coordinator: AppCoordinator
	let tableView: UITableView = MessageScrollFriendlyTableView(frame: .zero, style: .plain)
	let prefetchCoordinator = UIKitPrefetchCoordinator()
	private let refreshControl = UIRefreshControl()
	private var desiredBottomSafeAreaInset: CGFloat = 0
	private var request: Task<Void, Never>?
	private let observationBinder = ObservationBinder<Void>()
	private var visible = false
	private let activity = MessageSceneActivity()
	private var hostActive = false
	private var active = false
	var canRequest: Bool { visible && active && !isTornDown }
	private(set) var isTornDown = false
	var isRequesting: Bool { request != nil }
	var isRegularWidth: Bool { traitCollection.horizontalSizeClass == .regular }

	init(model: MessageCenterViewModel, coordinator: AppCoordinator) {
		self.model = model
		self.coordinator = coordinator
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		activity.onChange = { [weak self] in self?.syncActivity() }
		view.addSubview(activity)
		view.backgroundColor = .clear
		navigationItem.largeTitleDisplayMode = .never
		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.canCancelContentTouches = true
		tableView.rowHeight = UITableView.automaticDimension
		tableView.sectionHeaderTopPadding = 0
		tableView.translatesAutoresizingMaskIntoConstraints = false
		refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
		tableView.refreshControl = refreshControl
		view.addSubview(tableView)
		let top = configureTable()
		NSLayoutConstraint.activate([
			tableView.topAnchor.constraint(equalTo: top),
			tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
			(self: MessageTablePageController, _) in
			guard !self.isTornDown else { return }
			self.updateFonts()
			UIView.performWithoutAnimation { self.tableView.reloadData() }
		}
		observe()
	}

	func configureTable() -> NSLayoutYAxisAnchor { view.topAnchor }
	func updateFonts() {}
	func render() {}
	func load(refresh: Bool) {}
	func requestDidFinish() {}

	private func observe() {
		observationBinder.start(initiallySuspended: observationBinder.isSuspended, derive: { [weak self] in
			guard let self, !self.isTornDown else { return }
			self.render()
		}, apply: { _, _ in })
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !isTornDown else { return }
		if observationBinder.isSuspended {
			observationBinder.resume(forceApply: true)
		}
	}

	// Avoid rebuilding the sidebar under an in-flight or cancelled back transition.
	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		visible = true
		if canRequest && !isRequesting { load(refresh: false) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		visible = false
		observationBinder.suspend()
		cancelWork()
	}

	@objc private func handleRefresh() {
		guard canRequest else {
			if refreshControl.isRefreshing { refreshControl.endRefreshing() }
			return
		}
		load(refresh: true)
	}

	// Refresh supersedes any previous request. Only the current task may finish the control.
	func run(_ operation: @escaping @MainActor () async -> Void) {
		guard canRequest else { return }
		request?.cancel()
		request = Task { [weak self] in
			guard !Task.isCancelled else { return }
			await operation()
			guard !Task.isCancelled else { return }
			self?.request = nil
			if self?.refreshControl.isRefreshing == true { self?.refreshControl.endRefreshing() }
			self?.requestDidFinish()
		}
	}

	func openProfile(_ mid: Int) {
		guard !isTornDown else { return }
		coordinator.navigate(to: .userSpace(mid))
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !isTornDown else { return }
		desiredBottomSafeAreaInset = environment.bottomSafeAreaInset
		loadViewIfNeeded()
		tableView.keyboardDismissMode = environment.keyboardDismissMode
		syncAdditionalSafeAreaInsets()
		hostActive = environment.isActive && environment.isTabSelected
		syncActivity()
	}

	private func syncActivity() {
		let next = hostActive && activity.active
		guard active != next else { return }
		active = next
		if !active {
			cancelWork()
		} else if visible && !isRequesting {
			load(refresh: false)
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncAdditionalSafeAreaInsets()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		syncAdditionalSafeAreaInsets()
	}

	private func syncAdditionalSafeAreaInsets() {
		guard isViewLoaded, !isTornDown else { return }
		let desiredAdditional = CollectionBottomInset.additional(
			required: desiredBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
			additionalSafeAreaInsets.bottom = desiredAdditional
		}
	}

	private func cancelWork() {
		request?.cancel()
		request = nil
		prefetchCoordinator.cancelAll()
		if refreshControl.isRefreshing { refreshControl.endRefreshing() }
	}

	func tearDown() {
		guard !isTornDown else { return }
		isTornDown = true
		observationBinder.stop()
		activity.stop()
		cancelWork()
		tableView.refreshControl = nil
		tableView.prefetchDataSource = nil
		tableView.delegate = nil
		tableView.dataSource = nil
	}

	deinit { request?.cancel() }
}

// MARK: - Sidebar Table View (Categories + Direct Message Sessions)

@MainActor
final class MessageSidebarTableViewController: MessageTablePageController,
	UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching
{
	private let page: MessageCenterPage
	private var categories: [UIKitMessageCategoryRowModel] = []
	private var sessions: [UIKitMessageSessionRowModel] = []
	private var sessionsState: MessageSidebarSnapshot.SessionsState = .loading
	private var usesSplit = false

	init(page: MessageCenterPage, coordinator: AppCoordinator) {
		self.page = page
		super.init(model: page.model, coordinator: coordinator)
	}

	override func configureTable() -> NSLayoutYAxisAnchor {
		title = String(localized: "Messages")
		tableView.estimatedRowHeight = 68
		tableView.contentInset = UIEdgeInsets(top: AppSpacing.l, left: 0, bottom: AppSpacing.l, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.prefetchDataSource = self
		tableView.register(MessageCategoryCardCell.self, forCellReuseIdentifier: MessageCategoryCardCell.reuseIdentifier)
		tableView.register(MessageChatsHeaderCell.self, forCellReuseIdentifier: MessageChatsHeaderCell.reuseIdentifier)
		tableView.register(MessageSessionTableCell.self, forCellReuseIdentifier: MessageSessionTableCell.reuseIdentifier)
		tableView.register(MessageStatusPlaceholderCell.self, forCellReuseIdentifier: MessageStatusPlaceholderCell.reuseIdentifier)
		return view.topAnchor
	}

	override func load(refresh: Bool) {
		run { [model] in await model.loadInitial() }
	}

	func setSplit(_ split: Bool) {
		guard !isTornDown, usesSplit != split else { return }
		usesSplit = split
		if isViewLoaded { applySnapshot(layoutChanged: true) }
	}

	override func render() {
		applySnapshot(layoutChanged: false)
	}

	private func applySnapshot(layoutChanged: Bool) {
		let selection = page.selection
		let snapshot = MessageSidebarSnapshot(model: model, selection: usesSplit ? selection : nil,
											  signedIn: AuthManager.shared.isLoggedIn)
		let categories = snapshot.categories
		let sessions = snapshot.sessions
		let sessionsState = snapshot.state
		let categoriesChanged = self.categories != categories
		let hadCategories = !self.categories.isEmpty
		let sessionsOrLayoutChanged = self.sessions != sessions
			|| self.sessionsState != sessionsState
			|| layoutChanged

		self.categories = categories
		self.sessions = sessions
		self.sessionsState = sessionsState

		guard categoriesChanged || sessionsOrLayoutChanged else { return }

		if categoriesChanged,
		   !sessionsOrLayoutChanged,
		   hadCategories,
		   !categories.isEmpty,
		   tableView.window != nil,
		   let cardCell = tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? MessageCategoryCardCell
		{
			cardCell.configure(
				categories: categories,
				usesSplit: usesSplit,
				isRegularWidth: isRegularWidth,
				onSelect: { [weak self] tab in self?.select(.category(tab)) }
			)
			return
		}

		prefetchCoordinator.cancelAll()
		UIView.performWithoutAnimation {
			tableView.reloadData()
		}
	}

	// MARK: - UITableViewDataSourcePrefetching

	func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: view)
		prefetchCoordinator.prefetch(at: indexPaths, in: tableView) { [weak self] indexPath in
			guard let self, indexPath.section == 1, indexPath.row >= 1 else { return nil }
			let sessionIndex = indexPath.row - 1
			guard sessionIndex < self.sessions.count,
				  let face = self.sessions[sessionIndex].face,
				  !face.isEmpty else { return nil }
			return UIKitCoverPipeline.avatarRequest(urlString: face.httpsURL, pointSize: 48, scale: scale)
		}
	}

	func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}

	private func retrySessions() {
		guard !isRequesting else { return }
		run { [model] in await model.retrySessions() }
	}

	private func select(_ item: MessageSelection) {
		guard !isTornDown else { return }
		page.select(item, split: usesSplit, coordinator: coordinator)
	}

	// MARK: - UITableViewDataSource

	func numberOfSections(in tableView: UITableView) -> Int {
		2
	}

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		if section == 0 {
			return categories.isEmpty ? 0 : 1
		}
		let needsStatusRow: Bool = {
			switch sessionsState {
			case .signedOut, .error: return true
			case .loading, .empty: return sessions.isEmpty
			case .loaded: return false
			}
		}()
		return 1 + sessions.count + (needsStatusRow ? 1 : 0)
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		if indexPath.section == 0 {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: MessageCategoryCardCell.reuseIdentifier,
				for: indexPath
			) as? MessageCategoryCardCell else {
				return UITableViewCell()
			}
			cell.configure(
				categories: categories,
				usesSplit: usesSplit,
				isRegularWidth: isRegularWidth,
				onSelect: { [weak self] tab in self?.select(.category(tab)) }
			)
			return cell
		}

		if indexPath.row == 0 {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: MessageChatsHeaderCell.reuseIdentifier,
				for: indexPath
			) as? MessageChatsHeaderCell else {
				return UITableViewCell()
			}
			cell.configure(usesSplit: usesSplit)
			return cell
		}

		let sessionIndex = indexPath.row - 1
		if sessionIndex < sessions.count {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: MessageSessionTableCell.reuseIdentifier,
				for: indexPath
			) as? MessageSessionTableCell else {
				return UITableViewCell()
			}
			let model = sessions[sessionIndex]
			cell.configure(
				model: model,
				usesSplit: usesSplit,
				isRegularWidth: isRegularWidth,
				onTapAvatar: { [weak self] in self?.openProfile(model.talkerID) }
			)
			return cell
		}

		guard let cell = tableView.dequeueReusableCell(
			withIdentifier: MessageStatusPlaceholderCell.reuseIdentifier,
			for: indexPath
		) as? MessageStatusPlaceholderCell else {
			return UITableViewCell()
		}
		cell.configure(
			state: sessionsState,
			usesSplit: usesSplit,
			onRetry: { [weak self] in self?.retrySessions() }
		)
		return cell
	}

	// MARK: - UITableViewDelegate

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard indexPath.section == 1, indexPath.row >= 1 else { return }
		let sessionIndex = indexPath.row - 1
		guard sessionIndex < sessions.count else { return }
		let session = sessions[sessionIndex]
		guard session.isClickable else { return }
		select(.chat(talkerId: session.talkerID, name: session.displayName, face: session.face))
	}
}

// MARK: - Notification List Table View (Replies / Mentions / Likes / System)

@MainActor
final class MessageNotificationTableViewController: MessageTablePageController,
	UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching
{
	let category: MessageTab
	let backButton = UIButton(type: .system)
	private var pendingReadingAnchor: MessageReadingAnchor<String>?
	private let execute: @MainActor (MessageTab.Request) async -> Void
	private let split: Bool
	private let supportsPadSplit: Bool
	private var pendingExpansion: Task<Void, Never>?
	var onExpand: (() -> Void)?
	private let headerTitle = UILabel()
	private let footerView = MessageNotificationFooterView()
	private let overlayStateView = MessageNotificationOverlayView()
	private var lastLayoutWidth: CGFloat = 0
	private var rowHeights: [String: CGFloat] = [:]
	private var lastPaginatedKey: (count: Int, lastID: String?)?
	private var items: [UIKitMessageNotificationRowModel] = []
	private var failure: MessageCenterViewModel.PageFailure?
	private var feedback: MessageNotificationFeedback?
	var linkContext: ContentLinkContext?

	init(tab: MessageTab, model: MessageCenterViewModel, coordinator: AppCoordinator, split: Bool,
		 supportsPadSplit: Bool = true,
		 execute: (@MainActor (MessageTab.Request) async -> Void)? = nil) {
		self.category = tab
		self.execute = execute ?? { request in await tab.perform(request, on: model) }
		self.split = split
		self.supportsPadSplit = supportsPadSplit
		super.init(model: model, coordinator: coordinator)
	}

	override func configureTable() -> NSLayoutYAxisAnchor {
		title = category.localizedTitle
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: MessageNotificationTableViewController, _) in
			self.view.setNeedsLayout()
		}
		tableView.estimatedRowHeight = 96
		tableView.contentInset = UIEdgeInsets(top: AppSpacing.m, left: 0, bottom: AppSpacing.m, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.prefetchDataSource = self
		tableView.register(MessageNotificationTableCell.self, forCellReuseIdentifier: MessageNotificationTableCell.reuseIdentifier)
		guard split else {
			view.trackDivisionLayout()
			return view.topAnchor
		}

		let icon = UIImageView(image: UIImage(systemName: category.icon))
		icon.contentMode = .center
		icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
		icon.tintColor = category.uiTint
		icon.backgroundColor = category.uiTint.withAlphaComponent(0.15)
		icon.layer.cornerRadius = 15
		headerTitle.text = title
		headerTitle.accessibilityTraits = .header
		headerTitle.font = UIKitFeedFont.font(for: .sectionTitle, traitCollection: traitCollection)
		backButton.setImage(NavigationButtonStyle.backImage, for: .normal)
		backButton.accessibilityLabel = String(localized: "Messages")
		let backWidth = backButton.widthAnchor.constraint(equalToConstant: 44)
		backWidth.priority = .defaultHigh
		backWidth.isActive = true
		let header = UIStackView(arrangedSubviews: [backButton, icon, headerTitle])
		header.alignment = .center
		header.spacing = AppSpacing.m
		header.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(header)
		NSLayoutConstraint.activate([
			icon.widthAnchor.constraint(equalToConstant: 30),
			icon.heightAnchor.constraint(equalToConstant: 30),
			header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: AppSpacing.xl),
			header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -AppSpacing.xl),
			header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AppSpacing.m),
		])
		return header.bottomAnchor
	}

	override func updateFonts() {
		rowHeights.removeAll(keepingCapacity: true)
		headerTitle.font = UIKitFeedFont.font(for: .sectionTitle, traitCollection: traitCollection)
		if let feedback { show(feedback) }
	}

	func resumeReading(from source: MessageNotificationTableViewController) {
		pendingReadingAnchor = MessageReadingAnchor(table: source.tableView, rows: source.items, id: \.id)
		view.setNeedsLayout()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		guard pendingReadingAnchor == nil, lastLayoutWidth > 0, view.bounds.width > 0,
			  abs(view.bounds.width - lastLayoutWidth) > 0.5, !tableView.isTracking else { return }
		pendingReadingAnchor = MessageReadingAnchor(table: tableView, rows: items, id: \.id)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard !isTornDown, tableView.window != nil else { return }
		let width = tableView.bounds.width
		if width > 0, abs(width - lastLayoutWidth) > 0.5 {
			lastLayoutWidth = width
			rowHeights.removeAll(keepingCapacity: true)
			layoutFooterIfNeeded()
		}
		if let anchor = pendingReadingAnchor, width > 0, !items.isEmpty {
			pendingReadingAnchor = nil
			anchor.restore(table: tableView, rows: items, id: \.id)
		}
		// The root can be offscreen while this compact destination is on top.
		guard !split, onExpand != nil, pendingExpansion == nil,
			  MessageCenterPage.usesSplit(in: self, supportsPadSplit: supportsPadSplit) else { return }
		pendingExpansion = Task { @MainActor [weak self] in
			guard let self else { return }
			self.pendingExpansion = nil
			guard !Task.isCancelled, !self.isTornDown, self.viewIfLoaded?.window != nil,
				  MessageCenterPage.usesSplit(in: self, supportsPadSplit: self.supportsPadSplit) else { return }
			let expand = self.onExpand
			self.onExpand = nil
			expand?()
		}
	}

	override func tearDown() {
		rowHeights.removeAll()
		pendingExpansion?.cancel()
		pendingExpansion = nil
		onExpand = nil
		linkContext = nil
		super.tearDown()
	}

	override func load(refresh: Bool) {
		lastPaginatedKey = nil
		perform(refresh ? .refresh : .initial)
	}

	// The last rows can appear before the request ends or before Observation
	// delivers the final non-loading snapshot. Recheck both edges.
	override func requestDidFinish() {
		paginateVisibleTail()
	}

	private func paginateVisibleTail() {
		guard canRequest, !isRequesting, !items.isEmpty,
			  tableView.indexPathsForVisibleRows?.contains(where: { $0.row >= items.count - 3 }) == true else { return }
		loadMore(automatic: true)
	}

	private func perform(_ request: MessageTab.Request) {
		run { [execute] in await execute(request) }
	}

	private func retry() {
		guard !isRequesting else { return }
		lastPaginatedKey = nil
		perform(failure.map(MessageTab.Request.retry) ?? .initial)
	}

	override func render() {
		apply(AuthManager.shared.isLoggedIn ? category.snapshot(model) : nil)
	}

	func apply(_ snapshot: MessageNotificationSnapshot?) {
		guard !isTornDown else { return }
		let next = snapshot?.items ?? []
		let nextFeedback = snapshot?.feedback ?? .signedOut
		failure = snapshot?.failure
		let changed = feedback != nextFeedback
		feedback = nextFeedback
		if items != next {
			let old = items
			let wasEmpty = old.isEmpty
			if old.count != next.count || old.last?.id != next.last?.id {
				lastPaginatedKey = nil
			}
			let isTailAppend = !wasEmpty
				&& next.count > old.count
				&& next.prefix(old.count).elementsEqual(old)
			if isTailAppend, tableView.window != nil, tableView.numberOfRows(inSection: 0) == old.count {
				let inserted = (old.count..<next.count).map { IndexPath(row: $0, section: 0) }
				UIView.performWithoutAnimation {
					tableView.performBatchUpdates {
						self.items = next
						self.tableView.insertRows(at: inserted, with: .none)
					}
				}
			} else {
				items = next
				prefetchCoordinator.cancelAll()
				if wasEmpty && !items.isEmpty && tableView.window != nil && !UIAccessibility.isReduceMotionEnabled {
					let transition = CATransition()
					transition.type = .fade
					transition.duration = 0.2
					transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
					tableView.layer.add(transition, forKey: "messageNotifFade")
				}
				UIView.performWithoutAnimation { tableView.reloadData() }
			}
			if pendingReadingAnchor != nil { view.setNeedsLayout() }
			preloadEmotesIfNeeded(for: next)
		}
		if changed {
			show(nextFeedback)
			paginateVisibleTail()
		}
	}

	private func preloadEmotesIfNeeded(for rows: [UIKitMessageNotificationRowModel]) {
		let hasBracket = rows.contains { ($0.bodyText?.contains("[") == true) || ($0.quoteText?.contains("[") == true) }
		guard hasBracket else { return }
		let account = CommentEditingPickerReceipt(
			mid: AuthManager.shared.dedeUserID.flatMap(Int.init),
			identityRevision: AccountManager.shared.identityRevision
		)
		guard !CommentEmoteCatalog.shared.hasLoaded(for: account) else { return }
		CommentEmoteCatalog.shared.preloadIfNeeded(account: account) { [weak self] in
			guard let self, !self.isTornDown, let visible = self.tableView.indexPathsForVisibleRows else { return }
			for path in visible where self.items.indices.contains(path.row) {
				if let cell = self.tableView.cellForRow(at: path) as? MessageNotificationTableCell {
					cell.refreshEmotes(item: self.items[path.row], traits: self.tableView.traitCollection)
				}
			}
		}
	}

	private func show(_ state: MessageNotificationFeedback) {
		switch state {
		case .signedOut:
			overlayStateView.configureEmpty(title: String(localized: "Sign In Required"),
											icon: "person.crop.circle.badge.exclamationmark")
		case .loading:
			overlayStateView.configureLoading()
		case .failed(let message):
			overlayStateView.configureFailure(message: message) { [weak self] in self?.retry() }
		case .empty:
			overlayStateView.configureEmpty(title: category.emptyState.title, icon: category.emptyState.icon)
		case .content(let loadingMore, let message, let hasMore):
			tableView.backgroundView = nil
			footerView.configure(
				isLoading: loadingMore, failureMessage: message, hasMore: hasMore,
				isRegularWidth: isRegularWidth,
				onLoadMore: { [weak self] in self?.loadMore(automatic: false) },
				onRetry: { [weak self] in self?.retry() }
			)
			if tableView.window != nil {
				layoutFooterIfNeeded()
			} else {
				lastLayoutWidth = 0
			}
			return
		}
		tableView.tableFooterView = nil
		tableView.backgroundView = overlayStateView
	}

	// MARK: - UITableViewDataSourcePrefetching

	func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: view)
		prefetchCoordinator.prefetch(at: indexPaths, in: tableView) { [weak self] indexPath in
			guard let self, indexPath.row >= 0, indexPath.row < self.items.count else { return [] }
			let item = self.items[indexPath.row]
			var requests: [UIKitCoverPipeline.CoverRequest] = []
			if item.hasAvatarSlot, let avatarURL = item.avatarURL, !avatarURL.isEmpty {
				requests.append(UIKitCoverPipeline.avatarRequest(urlString: avatarURL.httpsURL, pointSize: 40, scale: scale))
			}
			if let imageURL = item.source?.imageURL, !imageURL.isEmpty {
				requests.append(UIKitCoverPipeline.request(
					urlString: imageURL.httpsURL,
					drawnBox: MessageNotificationTableCell.sourceThumbSize,
					requestsServerCrop: true,
					scale: scale
				))
			}
			return requests
		}
	}

	func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}

	private func layoutFooterIfNeeded() {
		let width = tableView.bounds.width
		guard width > 0 else { return }
		guard !items.isEmpty, footerView.hasVisibleContent else {
			if tableView.tableFooterView != nil {
				tableView.tableFooterView = nil
			}
			return
		}
		let targetSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
		let fitting = footerView.systemLayoutSizeFitting(
			targetSize,
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		)
		let height = ceil(fitting.height)
		if tableView.tableFooterView !== footerView
			|| abs(footerView.frame.height - height) > 0.5
			|| abs(footerView.frame.width - width) > 0.5
		{
			footerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
			tableView.tableFooterView = footerView
		}
	}

	// MARK: - UITableViewDataSource

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		items.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		guard let cell = tableView.dequeueReusableCell(
			withIdentifier: MessageNotificationTableCell.reuseIdentifier,
			for: indexPath
		) as? MessageNotificationTableCell else {
			return UITableViewCell()
		}
		let item = items[indexPath.row]
		cell.configure(
			item: item,
			isRegularWidth: isRegularWidth,
			traits: tableView.traitCollection,
			onTapAvatar: { [weak self] in
				if let uid = item.avatarUID {
					self?.openProfile(uid)
				}
			}
		)
		return cell
	}

	// MARK: - UITableViewDelegate

	func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
		guard items.indices.contains(indexPath.row) else { return 96 }
		return rowHeights[items[indexPath.row].id] ?? 96
	}

	func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		if items.indices.contains(indexPath.row) {
			let height = cell.frame.height
			if height > 1 {
				if rowHeights.count > 400 { rowHeights.removeAll(keepingCapacity: true) }
				rowHeights[items[indexPath.row].id] = height
			}
		}
		guard indexPath.row >= max(0, items.count - 3) else { return }
		loadMore(automatic: true)
	}

	private func loadMore(automatic: Bool) {
		guard canRequest, !isRequesting, !items.isEmpty,
			  feedback == .content(loadingMore: false, failure: nil, hasMore: true) else { return }
		let key = (count: items.count, lastID: items.last?.id)
		if automatic, let last = lastPaginatedKey, last == key { return }
		lastPaginatedKey = key
		perform(.more)
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard !isTornDown, items.indices.contains(indexPath.row) else { return }
		items[indexPath.row].destination?.open(coordinator: coordinator, context: linkContext)
	}
}

// MARK: - Shared Pure-UIKit Subviews

@MainActor
private final class UIKitMessageUnreadBadgeView: UIView {
	private let label = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .biliAccent
		layer.cornerCurve = .continuous
		clipsToBounds = true

		label.font = UIKitFeedFont.font(
			for: .overlayBadge,
			weight: .bold,
			monospacedDigit: true,
			traitCollection: traitCollection
		)
		label.textColor = .white
		label.textAlignment = .center
		label.numberOfLines = 1
		label.setContentHuggingPriority(.required, for: .horizontal)
		label.setContentHuggingPriority(.required, for: .vertical)
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.setContentCompressionResistancePriority(.required, for: .vertical)
		label.translatesAutoresizingMaskIntoConstraints = false
		addSubview(label)

		NSLayoutConstraint.activate([
			heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
			widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
			label.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
			label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
			label.centerXAnchor.constraint(equalTo: centerXAnchor),
			label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
			label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
		])
		setContentHuggingPriority(.required, for: .horizontal)
		setContentHuggingPriority(.required, for: .vertical)
		setContentCompressionResistancePriority(.required, for: .horizontal)
		setContentCompressionResistancePriority(.required, for: .vertical)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override var intrinsicContentSize: CGSize {
		let textSize = label.intrinsicContentSize
		let height = max(20, ceil(textSize.height) + 5)
		let width = max(height, ceil(textSize.width) + 12)
		return CGSize(width: width, height: height)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
	}

	func configure(count: Int) {
		backgroundColor = .biliAccent
		label.font = UIKitFeedFont.font(
			for: .overlayBadge,
			weight: .bold,
			monospacedDigit: true,
			traitCollection: traitCollection
		)
		label.text = count > 99 ? "99+" : "\(count)"
		invalidateIntrinsicContentSize()
	}
}

@MainActor
final class UIKitMessageAvatarView: UIView {
	private let imageView = UIImageView()
	private let fallbackIcon = UIImageView()
	private let size: CGFloat
	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private var loadRevision: UInt64 = 0
	private var onTap: (() -> Void)?

	init(size: CGFloat) {
		self.size = size
		super.init(frame: .zero)
		backgroundColor = .tertiarySystemFill
		layer.cornerRadius = size / 2
		clipsToBounds = true
		translatesAutoresizingMaskIntoConstraints = false

		imageView.contentMode = .scaleAspectFill
		imageView.backgroundColor = .clear
		imageView.translatesAutoresizingMaskIntoConstraints = false
		addSubview(imageView)

		fallbackIcon.image = UIImage(
			systemName: "person.fill",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout)
		)
		fallbackIcon.tintColor = .secondaryLabel
		fallbackIcon.contentMode = .scaleAspectFit
		fallbackIcon.translatesAutoresizingMaskIntoConstraints = false
		addSubview(fallbackIcon)

		NSLayoutConstraint.activate([
			widthAnchor.constraint(equalToConstant: size),
			heightAnchor.constraint(equalToConstant: size),
			imageView.topAnchor.constraint(equalTo: topAnchor),
			imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
			imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
			imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
			fallbackIcon.centerXAnchor.constraint(equalTo: centerXAnchor),
			fallbackIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
		])

		addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func cancelLoad() {
		loadRevision &+= 1
		UIKitCoverPipeline.cancel(on: imageView, activeRequest: &activeAvatarRequest)
		fallbackIcon.isHidden = false
		onTap = nil
	}

	func configure(
		urlString: String?,
		fallbackIcon iconName: String? = nil,
		fallbackTint: UIColor? = nil,
		onTap: (() -> Void)?
	) {
		self.onTap = onTap
		isUserInteractionEnabled = onTap != nil

		if let fallbackTint {
			backgroundColor = fallbackTint.withAlphaComponent(0.15)
			fallbackIcon.tintColor = fallbackTint
			let config = UIImage.SymbolConfiguration(textStyle: .callout)
				.applying(UIImage.SymbolConfiguration(weight: .semibold))
			fallbackIcon.image = UIImage(systemName: iconName ?? "person.fill", withConfiguration: config)
		} else {
			backgroundColor = .tertiarySystemFill
			fallbackIcon.tintColor = .secondaryLabel
			fallbackIcon.image = UIImage(
				systemName: iconName ?? "person.fill",
				withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout)
			)
		}

		let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
		let request = UIKitCoverPipeline.avatarRequest(
			urlString: urlString?.httpsURL,
			pointSize: size,
			scale: scale
		)
		guard request.url != nil else {
			loadRevision &+= 1
			UIKitCoverPipeline.cancel(on: imageView, activeRequest: &activeAvatarRequest)
			fallbackIcon.isHidden = false
			return
		}
		if activeAvatarRequest == request {
			fallbackIcon.isHidden = imageView.image != nil
			return
		}
		loadRevision &+= 1
		let rev = loadRevision
		fallbackIcon.isHidden = false
		UIKitCoverPipeline.apply(
			to: imageView,
			request: request,
			activeRequest: &activeAvatarRequest,
			setsDefaultBackground: false
		) { [weak self] state in
			guard let self, self.loadRevision == rev else { return }
			switch state {
			case .loaded:
				self.fallbackIcon.isHidden = true
			case .empty, .loading, .failed:
				self.fallbackIcon.isHidden = false
			}
		}
	}

	@objc private func handleTap() {
		onTap?()
	}
}

// MARK: - Sidebar Cells

@MainActor
private final class MessageCategoryCardCell: UITableViewCell {
	static let reuseIdentifier = "MessageCategoryCardCell"

	private let columnContainer = UIView()
	private let cardView = UIView()
	private let rowsStack = UIStackView()
	private var rowControls: [MessageCategoryRowControl] = []
	private var columnMaxWidth: NSLayoutConstraint!
	private var columnLeading: NSLayoutConstraint!
	private var columnTrailing: NSLayoutConstraint!
	private var columnFullWidth: NSLayoutConstraint!
	private var stackTop: NSLayoutConstraint!
	private var stackBottom: NSLayoutConstraint!

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(columnContainer)

		columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
		columnLeading.priority = UILayoutPriority(999)
		columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
		columnTrailing.priority = UILayoutPriority(999)
		columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
		columnMaxWidth.priority = UILayoutPriority(999)
		columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
		columnFullWidth.priority = .defaultHigh

		NSLayoutConstraint.activate([
			columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.xl),
			columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			columnLeading,
			columnTrailing,
			columnMaxWidth,
			columnFullWidth,
		])

		cardView.backgroundColor = .secondarySystemBackground
		cardView.layer.cornerRadius = AppRadius.panel
		cardView.layer.cornerCurve = .continuous
		cardView.clipsToBounds = true
		cardView.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(cardView)

		rowsStack.axis = .vertical
		rowsStack.alignment = .fill
		rowsStack.spacing = 0
		rowsStack.translatesAutoresizingMaskIntoConstraints = false
		cardView.addSubview(rowsStack)

		stackTop = rowsStack.topAnchor.constraint(equalTo: cardView.topAnchor)
		stackBottom = rowsStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)

		NSLayoutConstraint.activate([
			cardView.topAnchor.constraint(equalTo: columnContainer.topAnchor),
			cardView.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
			cardView.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
			cardView.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

			stackTop,
			stackBottom,
			rowsStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
			rowsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		categories: [UIKitMessageCategoryRowModel],
		usesSplit: Bool,
		isRegularWidth: Bool,
		onSelect: @escaping (MessageTab) -> Void
	) {
		let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
		columnLeading.constant = hPad
		columnTrailing.constant = -hPad
		columnFullWidth.constant = -2 * hPad
		columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
		stackTop.constant = usesSplit ? 4 : 0
		stackBottom.constant = usesSplit ? -4 : 0

		if rowControls.count != categories.count {
			rowControls.forEach {
				rowsStack.removeArrangedSubview($0)
				$0.removeFromSuperview()
			}
			rowControls = categories.map { _ in
				let control = MessageCategoryRowControl()
				rowsStack.addArrangedSubview(control)
				return control
			}
		}

		for (index, item) in categories.enumerated() {
			rowControls[index].configure(
				model: item,
				usesSplit: usesSplit,
				onTap: { onSelect(item.tab) }
			)
		}
	}
}

@MainActor
private final class MessageCategoryRowControl: UIControl {
	private let highlightBg = UIView()
	private let iconBg = UIView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let unreadBadge = UIKitMessageUnreadBadgeView()
	private let chevron = UIImageView()

	private var bgLeading: NSLayoutConstraint!
	private var bgTrailing: NSLayoutConstraint!
	private var stackLeading: NSLayoutConstraint!
	private var stackTrailing: NSLayoutConstraint!

	private var currentIconName: String?
	private var onTap: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		highlightBg.layer.cornerRadius = AppRadius.card
		highlightBg.layer.cornerCurve = .continuous
		highlightBg.isUserInteractionEnabled = false
		highlightBg.translatesAutoresizingMaskIntoConstraints = false
		addSubview(highlightBg)

		iconBg.layer.cornerRadius = 20
		iconBg.isUserInteractionEnabled = false
		iconBg.translatesAutoresizingMaskIntoConstraints = false

		iconView.contentMode = .scaleAspectFit
		iconView.translatesAutoresizingMaskIntoConstraints = false
		iconBg.addSubview(iconView)

		titleLabel.numberOfLines = 1
		titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		unreadBadge.isUserInteractionEnabled = false
		chevron.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
		)
		chevron.isUserInteractionEnabled = false
		chevron.setContentHuggingPriority(.required, for: .horizontal)
		chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

		let hStack = UIStackView(arrangedSubviews: [iconBg, titleLabel, unreadBadge, chevron])
		hStack.axis = .horizontal
		hStack.alignment = .center
		hStack.spacing = 12
		hStack.isUserInteractionEnabled = false
		hStack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(hStack)


		bgLeading = highlightBg.leadingAnchor.constraint(equalTo: leadingAnchor)
		bgTrailing = highlightBg.trailingAnchor.constraint(equalTo: trailingAnchor)
		stackLeading = hStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
		stackTrailing = hStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)

		NSLayoutConstraint.activate([
			heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
			iconBg.widthAnchor.constraint(equalToConstant: 40),
			iconBg.heightAnchor.constraint(equalToConstant: 40),
			iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
			iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

			highlightBg.topAnchor.constraint(equalTo: topAnchor),
			highlightBg.bottomAnchor.constraint(equalTo: bottomAnchor),
			bgLeading,
			bgTrailing,

			hStack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
			hStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
			stackLeading,
			stackTrailing,

		])

		addTarget(self, action: #selector(handleTouchUp), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		model: UIKitMessageCategoryRowModel,
		usesSplit: Bool,
		onTap: @escaping () -> Void
	) {
		self.onTap = onTap

		isAccessibilityElement = true
		accessibilityLabel = model.title
		accessibilityValue = MessageUnreadCenter.formattedBadgeText(for: model.unreadCount)
		accessibilityTraits = model.isSelected ? [.button, .selected] : .button
		highlightBg.backgroundColor = model.isSelected
			? UIColor.biliAccent.withAlphaComponent(0.14)
			: .clear

		iconBg.backgroundColor = model.tint.withAlphaComponent(model.isSelected ? 0.22 : 0.15)
		if currentIconName != model.icon {
			currentIconName = model.icon
			iconView.image = UIImage(
				systemName: model.icon,
				withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout, scale: .medium)
			)
		}
		iconView.tintColor = model.tint

		titleLabel.font = UIKitFeedFont.font(
			for: .messageTitle,
			weight: .semibold,
			traitCollection: traitCollection
		)
		titleLabel.textColor = model.isSelected ? .biliAccent : .label
		titleLabel.text = model.title

		if model.unreadCount > 0 {
			unreadBadge.isHidden = false
			unreadBadge.configure(count: model.unreadCount)
			chevron.isHidden = true
		} else {
			unreadBadge.isHidden = true
			chevron.isHidden = false
			chevron.tintColor = model.isSelected ? .biliAccent : .tertiaryLabel
		}

		let bgInset: CGFloat = usesSplit ? 6 : 0
		bgLeading.constant = bgInset
		bgTrailing.constant = -bgInset
		stackLeading.constant = 14 + bgInset
		stackTrailing.constant = -(14 + bgInset)

	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.68 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				alpha = targetAlpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.alpha = targetAlpha
				}
			}
		}
	}

	@objc private func handleTouchUp() {
		onTap?()
	}
}

@MainActor
private final class MessageChatsHeaderCell: UITableViewCell {
	static let reuseIdentifier = "MessageChatsHeaderCell"

	private let columnContainer = UIView()
	private let titleLabel = UILabel()
	private var columnMaxWidth: NSLayoutConstraint!
	private var columnLeading: NSLayoutConstraint!
	private var columnTrailing: NSLayoutConstraint!
	private var columnFullWidth: NSLayoutConstraint!
	private var labelLeading: NSLayoutConstraint!

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(columnContainer)

		columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
		columnLeading.priority = UILayoutPriority(999)
		columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
		columnTrailing.priority = UILayoutPriority(999)
		columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
		columnMaxWidth.priority = UILayoutPriority(999)
		columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
		columnFullWidth.priority = .defaultHigh

		titleLabel.text = String(localized: "Chats")
		titleLabel.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .semibold,
			traitCollection: traitCollection
		)
		titleLabel.textColor = .secondaryLabel
		titleLabel.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(titleLabel)

		labelLeading = titleLabel.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor, constant: 4)
		NSLayoutConstraint.activate([
			columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			columnLeading,
			columnTrailing,
			columnMaxWidth,
			columnFullWidth,

			titleLabel.topAnchor.constraint(equalTo: columnContainer.topAnchor),
			titleLabel.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -AppSpacing.s),
			labelLeading,
			titleLabel.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor, constant: -4),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(usesSplit: Bool) {
		let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
		columnLeading.constant = hPad
		columnTrailing.constant = -hPad
		columnFullWidth.constant = -2 * hPad
		columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
		labelLeading.constant = usesSplit ? 10 : 4
		titleLabel.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .semibold,
			traitCollection: traitCollection
		)
	}
}

@MainActor
private final class MessageSessionTableCell: UITableViewCell {
	static let reuseIdentifier = "MessageSessionTableCell"

	private let columnContainer = UIView()
	private let selectionBg = UIView()
	private let avatarView = UIKitMessageAvatarView(size: 48)
	private let nameLabel = UILabel()
	private let timeLabel = UILabel()
	private let previewLabel = UILabel()
	private let unreadBadge = UIKitMessageUnreadBadgeView()

	private var columnMaxWidth: NSLayoutConstraint!
	private var columnLeading: NSLayoutConstraint!
	private var columnTrailing: NSLayoutConstraint!
	private var columnFullWidth: NSLayoutConstraint!
	private var rowLeading: NSLayoutConstraint!
	private var rowTrailing: NSLayoutConstraint!
	private var isRowSelected = false
	private var isRowClickable = true

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(columnContainer)

		columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
		columnLeading.priority = UILayoutPriority(999)
		columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
		columnTrailing.priority = UILayoutPriority(999)
		columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
		columnMaxWidth.priority = UILayoutPriority(999)
		columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
		columnFullWidth.priority = .defaultHigh

		selectionBg.layer.cornerRadius = AppRadius.card
		selectionBg.layer.cornerCurve = .continuous
		selectionBg.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(selectionBg)

		nameLabel.numberOfLines = 1
		nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
		nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		timeLabel.textColor = .tertiaryLabel
		timeLabel.numberOfLines = 1
		timeLabel.setContentHuggingPriority(.required, for: .horizontal)
		timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		let topRow = UIStackView(arrangedSubviews: [nameLabel, timeLabel])
		topRow.axis = .horizontal
		topRow.alignment = .firstBaseline
		topRow.spacing = 8

		previewLabel.textColor = .secondaryLabel
		previewLabel.numberOfLines = 1
		previewLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
		previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		let bottomRow = UIStackView(arrangedSubviews: [previewLabel, unreadBadge])
		bottomRow.axis = .horizontal
		bottomRow.alignment = .center
		bottomRow.spacing = 8

		let textStack = UIStackView(arrangedSubviews: [topRow, bottomRow])
		textStack.axis = .vertical
		textStack.spacing = 3

		let mainRow = UIStackView(arrangedSubviews: [avatarView, textStack])
		mainRow.axis = .horizontal
		mainRow.alignment = .center
		mainRow.spacing = 12
		mainRow.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(mainRow)


		rowLeading = mainRow.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor)
		rowTrailing = mainRow.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor)

		NSLayoutConstraint.activate([
			columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			columnLeading,
			columnTrailing,
			columnMaxWidth,
			columnFullWidth,

			selectionBg.topAnchor.constraint(equalTo: columnContainer.topAnchor),
			selectionBg.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
			selectionBg.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
			selectionBg.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

			mainRow.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 12),
			mainRow.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -12),
			rowLeading,
			rowTrailing,

		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		avatarView.cancelLoad()
		isRowSelected = false
		isRowClickable = true
		columnContainer.alpha = 1.0
		selectionBg.backgroundColor = .clear
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		guard isRowClickable else { return }
		let targetAlpha: CGFloat = highlighted ? 0.72 : 1.0
		let targetBg: UIColor = if highlighted {
			isRowSelected
				? UIColor.biliAccent.withAlphaComponent(0.20)
				: UIColor.tertiarySystemFill.withAlphaComponent(0.6)
		} else {
			isRowSelected
				? UIColor.biliAccent.withAlphaComponent(0.14)
				: .clear
		}
		let apply = {
			self.columnContainer.alpha = targetAlpha
			self.selectionBg.backgroundColor = targetBg
		}
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
		} else {
			apply()
		}
	}

	func configure(
		model: UIKitMessageSessionRowModel,
		usesSplit: Bool,
		isRegularWidth: Bool,
		onTapAvatar: @escaping () -> Void
	) {
		let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
		columnLeading.constant = hPad
		columnTrailing.constant = -hPad
		columnFullWidth.constant = -2 * hPad
		columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
		rowLeading.constant = usesSplit ? 10 : 0
		rowTrailing.constant = usesSplit ? -10 : 0

		isRowSelected = model.isSelected
		isRowClickable = model.isClickable
		columnContainer.alpha = 1.0
		selectionBg.backgroundColor = model.isSelected
			? UIColor.biliAccent.withAlphaComponent(0.14)
			: .clear

		nameLabel.font = UIKitFeedFont.font(
			for: .messageTitle,
			weight: model.isSelected ? .semibold : .medium,
			traitCollection: traitCollection
		)
		nameLabel.textColor = model.isSelected ? .biliAccent : .label
		nameLabel.text = model.displayName

		timeLabel.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		timeLabel.text = model.timeText
		timeLabel.isHidden = (model.timeText ?? "").isEmpty

		previewLabel.font = UIKitFeedFont.font(
			for: .messageBody,
			traitCollection: traitCollection
		)
		previewLabel.text = model.previewText

		if model.unreadCount > 0 {
			unreadBadge.isHidden = false
			unreadBadge.configure(count: model.unreadCount)
		} else {
			unreadBadge.isHidden = true
		}

		avatarView.configure(urlString: model.face, onTap: onTapAvatar)
	}
}

@MainActor
private final class MessageStatusPlaceholderCell: UITableViewCell {
	static let reuseIdentifier = "MessageStatusPlaceholderCell"

	private let stack = UIStackView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let detailLabel = UILabel()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let retryButton = UIButton(type: .system)
	private var onRetry: (() -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		iconView.tintColor = .secondaryLabel
		iconView.contentMode = .scaleAspectFit

		titleLabel.font = .preferredFont(forTextStyle: .headline)
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.textColor = .label
		titleLabel.textAlignment = .center

		detailLabel.font = .preferredFont(forTextStyle: .subheadline)
		detailLabel.adjustsFontForContentSizeCategory = true
		detailLabel.textColor = .secondaryLabel
		detailLabel.textAlignment = .center
		detailLabel.numberOfLines = 0

		var cfg = UIButton.Configuration.filled()
		cfg.cornerStyle = .capsule
		cfg.baseBackgroundColor = .biliAccent
		cfg.baseForegroundColor = .white
		cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
		let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
		cfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
		retryButton.configuration = cfg
		retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

		spinner.hidesWhenStopped = true

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 8
		stack.addArrangedSubview(spinner)
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(titleLabel)
		stack.addArrangedSubview(detailLabel)
		stack.addArrangedSubview(retryButton)
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)

		let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		retryMinHeight.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 28),
			stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -28),
			stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
			stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
			retryMinHeight,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		state: MessageSidebarSnapshot.SessionsState,
		usesSplit: Bool,
		onRetry: @escaping () -> Void
	) {
		self.onRetry = onRetry
		let symbolCfg = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)

		switch state {
		case .signedOut:
			spinner.stopAnimating()
			iconView.isHidden = false
			iconView.image = UIImage(systemName: "person.crop.circle.badge.exclamationmark", withConfiguration: symbolCfg)
			titleLabel.isHidden = false
			titleLabel.text = String(localized: "Sign In Required")
			detailLabel.isHidden = true
			retryButton.isHidden = true
		case .loading:
			spinner.startAnimating()
			iconView.isHidden = true
			titleLabel.isHidden = true
			detailLabel.isHidden = true
			retryButton.isHidden = true
		case .error(let message):
			spinner.stopAnimating()
			iconView.isHidden = false
			iconView.image = UIImage(systemName: "exclamationmark.triangle", withConfiguration: symbolCfg)
			titleLabel.isHidden = false
			titleLabel.text = String(localized: "Load Failed")
			detailLabel.isHidden = message.isEmpty
			detailLabel.text = message
			retryButton.isHidden = false
		case .empty:
			spinner.stopAnimating()
			iconView.isHidden = false
			iconView.image = UIImage(systemName: "bubble.left.and.bubble.right", withConfiguration: symbolCfg)
			titleLabel.isHidden = false
			titleLabel.text = String(localized: "No Messages")
			detailLabel.isHidden = true
			retryButton.isHidden = true
		case .loaded:
			spinner.stopAnimating()
			iconView.isHidden = true
			titleLabel.isHidden = true
			detailLabel.isHidden = true
			retryButton.isHidden = true
		}
	}

	@objc private func handleRetry() {
		onRetry?()
	}
}

// MARK: - Notification Cell / Footer / Overlay

@MainActor
private final class MessageNotificationTableCell: UITableViewCell {
	static let reuseIdentifier = "MessageNotificationTableCell"
	static let sourceThumbSize = CGSize(width: 68, height: 42)
	private static let avatarSize: CGFloat = 40
	private static let stackedAvatarSize: CGFloat = 25
	private static let stackedRingSize: CGFloat = 29
	private static let emoteRegex = try? NSRegularExpression(pattern: "\\[[^\\[\\]\\n]{1,24}\\]")
	private static let emoteTextCache: NSCache<NSString, NSAttributedString> = {
		let cache = NSCache<NSString, NSAttributedString>()
		cache.countLimit = 128
		return cache
	}()

	private static let quoteInkColor = UIColor { traits in
		UIColor.label.resolvedColor(with: traits)
			.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.78 : 0.72)
	}
	private static let metaInkColor = UIColor { traits in
		UIColor.label.resolvedColor(with: traits)
			.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.52 : 0.48)
	}

	private let columnContainer = UIView()
	private let highlightBackdrop = UIView()
	private let rowStack = UIStackView()
	private let avatarSlot = UIView()
	private let avatarView = UIKitMessageAvatarView(size: avatarSize)
	private let stackedBackAvatar = UIKitMessageAvatarView(size: stackedAvatarSize)
	private let stackedFrontRing = UIView()
	private let stackedFrontAvatar = UIKitMessageAvatarView(size: stackedAvatarSize)
	private let contentStack = UIStackView()
	private let titleGroup = UIStackView()
	private let titleLabel = UILabel()
	private let titleSuffixLabel = UILabel()
	private let bodyLabel = UILabel()
	private let quoteCard = UIView()
	private let quoteBar = UIView()
	private let quoteLabel = UILabel()
	private let sourceRow = UIStackView()
	private let sourceIcon = UIImageView()
	private let sourceTitleLabel = UILabel()
	private let metaRow = UIStackView()
	private let systemActionPill = UIView()
	private let systemActionLabel = UILabel()
	private let systemActionChevron = UIImageView()
	private let contextLabel = UILabel()
	private let metaCenterSpacer = UIView()
	private let timeLabel = UILabel()
	private let metaTrailingSpacer = UIView()
	private let sourceThumb = UIImageView()
	private let rowDivider = UIView()

	private var columnLeading: NSLayoutConstraint!
	private var columnTrailing: NSLayoutConstraint!
	private var columnFullWidth: NSLayoutConstraint!
	private var isRowInteractive = true
	private var activeSourceRequest: UIKitCoverPipeline.CoverRequest?
	private var emoteRevision: UInt64 = 0
	private var bodyEmoteTask: Task<Void, Never>?
	private var quoteEmoteTask: Task<Void, Never>?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		columnContainer.clipsToBounds = false
		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(columnContainer)

		columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
		columnLeading.priority = UILayoutPriority(999)
		columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
		columnTrailing.priority = UILayoutPriority(999)
		let maxColWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.form)
		maxColWidth.priority = UILayoutPriority(999)
		columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
		columnFullWidth.priority = UILayoutPriority(998)

		highlightBackdrop.layer.cornerRadius = 14
		highlightBackdrop.layer.cornerCurve = .continuous
		highlightBackdrop.alpha = 0
		highlightBackdrop.isUserInteractionEnabled = false
		highlightBackdrop.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(highlightBackdrop)

		avatarSlot.translatesAutoresizingMaskIntoConstraints = false
		avatarView.translatesAutoresizingMaskIntoConstraints = false
		avatarView.layer.borderWidth = AppStroke.hairlineWidth
		stackedBackAvatar.translatesAutoresizingMaskIntoConstraints = false
		stackedBackAvatar.layer.borderWidth = AppStroke.hairlineWidth
		stackedFrontRing.layer.cornerRadius = Self.stackedRingSize / 2
		stackedFrontRing.layer.cornerCurve = .continuous
		stackedFrontRing.translatesAutoresizingMaskIntoConstraints = false
		stackedFrontAvatar.translatesAutoresizingMaskIntoConstraints = false
		stackedFrontAvatar.layer.borderWidth = AppStroke.hairlineWidth
		stackedFrontRing.addSubview(stackedFrontAvatar)
		avatarSlot.addSubview(avatarView)
		avatarSlot.addSubview(stackedBackAvatar)
		avatarSlot.addSubview(stackedFrontRing)
		NSLayoutConstraint.activate([
			avatarSlot.widthAnchor.constraint(equalToConstant: Self.avatarSize),
			avatarSlot.heightAnchor.constraint(equalToConstant: Self.avatarSize),
			avatarView.centerXAnchor.constraint(equalTo: avatarSlot.centerXAnchor),
			avatarView.centerYAnchor.constraint(equalTo: avatarSlot.centerYAnchor),
			stackedBackAvatar.topAnchor.constraint(equalTo: avatarSlot.topAnchor),
			stackedBackAvatar.leadingAnchor.constraint(equalTo: avatarSlot.leadingAnchor),
			stackedFrontRing.widthAnchor.constraint(equalToConstant: Self.stackedRingSize),
			stackedFrontRing.heightAnchor.constraint(equalToConstant: Self.stackedRingSize),
			stackedFrontRing.bottomAnchor.constraint(equalTo: avatarSlot.bottomAnchor),
			stackedFrontRing.trailingAnchor.constraint(equalTo: avatarSlot.trailingAnchor),
			stackedFrontAvatar.centerXAnchor.constraint(equalTo: stackedFrontRing.centerXAnchor),
			stackedFrontAvatar.centerYAnchor.constraint(equalTo: stackedFrontRing.centerYAnchor),
		])

		titleLabel.textColor = .label
		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		titleSuffixLabel.textColor = .secondaryLabel
		titleSuffixLabel.numberOfLines = 1
		titleSuffixLabel.setContentHuggingPriority(.required, for: .horizontal)
		titleSuffixLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		let titleSpacer = UIView()
		titleSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		titleSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

		titleGroup.axis = .horizontal
		titleGroup.alignment = .firstBaseline
		titleGroup.spacing = 4
		titleGroup.addArrangedSubview(titleLabel)
		titleGroup.addArrangedSubview(titleSuffixLabel)
		titleGroup.addArrangedSubview(titleSpacer)
		titleGroup.setContentHuggingPriority(.defaultLow, for: .horizontal)
		titleGroup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		bodyLabel.numberOfLines = 3
		bodyLabel.lineBreakMode = .byTruncatingTail

		quoteCard.layer.cornerRadius = 6
		quoteCard.layer.cornerCurve = .continuous
		quoteCard.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
		quoteCard.clipsToBounds = true

		quoteBar.translatesAutoresizingMaskIntoConstraints = false
		quoteLabel.textColor = Self.quoteInkColor
		quoteLabel.numberOfLines = 2
		quoteLabel.lineBreakMode = .byTruncatingTail
		quoteLabel.translatesAutoresizingMaskIntoConstraints = false

		quoteCard.addSubview(quoteBar)
		quoteCard.addSubview(quoteLabel)
		NSLayoutConstraint.activate([
			quoteBar.leadingAnchor.constraint(equalTo: quoteCard.leadingAnchor),
			quoteBar.topAnchor.constraint(equalTo: quoteCard.topAnchor),
			quoteBar.bottomAnchor.constraint(equalTo: quoteCard.bottomAnchor),
			quoteBar.widthAnchor.constraint(equalToConstant: 2),

			quoteLabel.leadingAnchor.constraint(equalTo: quoteBar.trailingAnchor, constant: 8),
			quoteLabel.trailingAnchor.constraint(equalTo: quoteCard.trailingAnchor, constant: -10),
			quoteLabel.topAnchor.constraint(equalTo: quoteCard.topAnchor, constant: 6),
			quoteLabel.bottomAnchor.constraint(equalTo: quoteCard.bottomAnchor, constant: -6),
		])

		sourceIcon.contentMode = .scaleAspectFit
		sourceIcon.tintColor = Self.metaInkColor
		sourceIcon.setContentHuggingPriority(.required, for: .horizontal)
		sourceIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
		sourceIcon.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			sourceIcon.widthAnchor.constraint(equalToConstant: 12),
			sourceIcon.heightAnchor.constraint(equalToConstant: 12),
		])

		sourceTitleLabel.textColor = .secondaryLabel
		sourceTitleLabel.numberOfLines = 1
		sourceTitleLabel.lineBreakMode = .byTruncatingTail
		sourceTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
		sourceTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		sourceRow.axis = .horizontal
		sourceRow.alignment = .center
		sourceRow.spacing = 4
		sourceRow.addArrangedSubview(sourceIcon)
		sourceRow.addArrangedSubview(sourceTitleLabel)

		systemActionLabel.numberOfLines = 1
		systemActionLabel.lineBreakMode = .byTruncatingTail
		systemActionLabel.setContentHuggingPriority(.required, for: .horizontal)
		systemActionLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

		systemActionChevron.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
		)
		systemActionChevron.contentMode = .scaleAspectFit
		systemActionChevron.setContentHuggingPriority(.required, for: .horizontal)
		systemActionChevron.setContentCompressionResistancePriority(.required, for: .horizontal)

		let pillStack = UIStackView(arrangedSubviews: [systemActionLabel, systemActionChevron])
		pillStack.axis = .horizontal
		pillStack.alignment = .center
		pillStack.spacing = 3
		pillStack.translatesAutoresizingMaskIntoConstraints = false

		systemActionPill.layer.cornerRadius = 13
		systemActionPill.layer.cornerCurve = .continuous
		systemActionPill.clipsToBounds = true
		systemActionPill.setContentHuggingPriority(.required, for: .horizontal)
		systemActionPill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
		systemActionPill.addSubview(pillStack)
		NSLayoutConstraint.activate([
			pillStack.topAnchor.constraint(equalTo: systemActionPill.topAnchor, constant: 5),
			pillStack.bottomAnchor.constraint(equalTo: systemActionPill.bottomAnchor, constant: -5),
			pillStack.leadingAnchor.constraint(equalTo: systemActionPill.leadingAnchor, constant: 11),
			pillStack.trailingAnchor.constraint(equalTo: systemActionPill.trailingAnchor, constant: -9),
		])

		contextLabel.numberOfLines = 1
		contextLabel.lineBreakMode = .byTruncatingTail
		contextLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		contextLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		metaCenterSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		metaCenterSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

		timeLabel.textColor = Self.metaInkColor
		timeLabel.numberOfLines = 1
		timeLabel.setContentHuggingPriority(.required, for: .horizontal)
		timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		metaTrailingSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		metaTrailingSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

		metaRow.axis = .horizontal
		metaRow.alignment = .firstBaseline
		metaRow.spacing = 8
		metaRow.addArrangedSubview(systemActionPill)
		metaRow.addArrangedSubview(contextLabel)
		metaRow.addArrangedSubview(metaCenterSpacer)
		metaRow.addArrangedSubview(timeLabel)
		metaRow.addArrangedSubview(metaTrailingSpacer)

		sourceThumb.contentMode = .scaleAspectFill
		sourceThumb.layer.cornerRadius = 6
		sourceThumb.layer.cornerCurve = .continuous
		sourceThumb.layer.borderWidth = AppStroke.hairlineWidth
		sourceThumb.clipsToBounds = true
		sourceThumb.setContentHuggingPriority(.required, for: .horizontal)
		sourceThumb.setContentCompressionResistancePriority(.required, for: .horizontal)
		sourceThumb.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			sourceThumb.widthAnchor.constraint(equalToConstant: Self.sourceThumbSize.width),
			sourceThumb.heightAnchor.constraint(equalToConstant: Self.sourceThumbSize.height),
		])

		contentStack.axis = .vertical
		contentStack.alignment = .fill
		contentStack.spacing = 6
		contentStack.addArrangedSubview(titleGroup)
		contentStack.addArrangedSubview(bodyLabel)
		contentStack.addArrangedSubview(quoteCard)
		contentStack.addArrangedSubview(sourceRow)
		contentStack.addArrangedSubview(metaRow)
		contentStack.setCustomSpacing(5, after: titleGroup)
		contentStack.setCustomSpacing(7, after: bodyLabel)

		rowStack.axis = .horizontal
		rowStack.alignment = .top
		rowStack.spacing = 12
		rowStack.addArrangedSubview(avatarSlot)
		rowStack.addArrangedSubview(contentStack)
		rowStack.addArrangedSubview(sourceThumb)
		rowStack.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(rowStack)

		rowDivider.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(rowDivider)

		NSLayoutConstraint.activate([
			columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
			columnLeading,
			columnTrailing,
			maxColWidth,
			columnFullWidth,

			highlightBackdrop.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 3),
			highlightBackdrop.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -3),
			highlightBackdrop.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor, constant: -8),
			highlightBackdrop.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor, constant: 8),

			rowStack.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 15),
			rowStack.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -15),
			rowStack.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
			rowStack.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

			AppDivider.constraint(for: rowDivider),
			rowDivider.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
			rowDivider.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
			rowDivider.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
		])

		applySurfaceColors(traits: traitCollection)
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
			(self: MessageNotificationTableCell, _) in
			self.applySurfaceColors(traits: self.traitCollection)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func applySurfaceColors(traits: UITraitCollection) {
		let isDark = traits.userInterfaceStyle == .dark
		let accent = UIColor.biliAccent.resolvedColor(with: traits)
		let labelInk = UIColor.label.resolvedColor(with: traits)
		let borderColor = AppStroke.cardBorder(for: traits).cgColor

		contextLabel.textColor = accent.withAlphaComponent(isDark ? 0.86 : 0.84)
		quoteCard.backgroundColor = accent.withAlphaComponent(isDark ? 0.11 : 0.055)
		quoteBar.backgroundColor = accent.withAlphaComponent(isDark ? 0.94 : 0.85)
		quoteLabel.textColor = Self.quoteInkColor.resolvedColor(with: traits)

		systemActionLabel.textColor = accent
		systemActionChevron.tintColor = accent
		systemActionPill.backgroundColor = accent.withAlphaComponent(isDark ? 0.16 : 0.09)

		sourceThumb.backgroundColor = UIColor.secondarySystemFill.resolvedColor(with: traits)
		sourceThumb.layer.borderColor = labelInk.withAlphaComponent(isDark ? 0.11 : 0.06).cgColor

		avatarView.layer.borderColor = borderColor
		stackedBackAvatar.layer.borderColor = borderColor
		stackedFrontAvatar.layer.borderColor = borderColor
		stackedFrontRing.backgroundColor = UIColor.systemBackground.resolvedColor(with: traits)

		highlightBackdrop.backgroundColor = accent.withAlphaComponent(isDark ? 0.11 : 0.055)
		rowDivider.backgroundColor = labelInk.withAlphaComponent(isDark ? 0.14 : 0.08)
	}

	private static func sourceSymbolName(for badge: String?) -> String {
		guard let badge, !badge.isEmpty else { return "doc.text" }
		if badge.contains("视频") || badge.localizedCaseInsensitiveContains("video") {
			return "play.rectangle"
		}
		if badge.contains("评论") || badge.localizedCaseInsensitiveContains("comment") || badge.localizedCaseInsensitiveContains("reply") {
			return "bubble.left"
		}
		return "doc.text"
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		emoteRevision &+= 1
		bodyEmoteTask?.cancel()
		bodyEmoteTask = nil
		quoteEmoteTask?.cancel()
		quoteEmoteTask = nil
		avatarView.cancelLoad()
		stackedBackAvatar.cancelLoad()
		stackedFrontAvatar.cancelLoad()
		UIKitCoverPipeline.cancel(on: sourceThumb, activeRequest: &activeSourceRequest)
		isRowInteractive = true
		columnContainer.layer.removeAllAnimations()
		columnContainer.transform = .identity
		highlightBackdrop.alpha = 0
		rowStack.alpha = 1.0
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		guard isRowInteractive else { return }
		let reduceMotion = UIAccessibility.isReduceMotionEnabled
		let targetTransform: CGAffineTransform = (highlighted && !reduceMotion)
			? CGAffineTransform(scaleX: 0.982, y: 0.982)
			: .identity
		let targetRowAlpha: CGFloat = highlighted ? 0.90 : 1.0
		let targetHighlightAlpha: CGFloat = highlighted ? 1.0 : 0.0
		let apply = {
			self.columnContainer.transform = targetTransform
			self.rowStack.alpha = targetRowAlpha
			self.highlightBackdrop.alpha = targetHighlightAlpha
		}
		if animated && !reduceMotion {
			if highlighted {
				UIView.animate(
					withDuration: 0.14,
					delay: 0,
					options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
					animations: apply
				)
			} else {
				UIView.animate(
					withDuration: 0.26,
					delay: 0,
					usingSpringWithDamping: 0.78,
					initialSpringVelocity: 0.4,
					options: [.beginFromCurrentState, .allowUserInteraction],
					animations: apply
				)
			}
		} else {
			apply()
		}
	}

	func configure(
		item: UIKitMessageNotificationRowModel,
		isRegularWidth: Bool,
		traits: UITraitCollection,
		onTapAvatar: @escaping () -> Void
	) {
		let hPad = isRegularWidth ? AppSpacing.xl : AppSpacing.l
		columnLeading.constant = hPad
		columnTrailing.constant = -hPad
		columnFullWidth.constant = -2 * hPad

		isRowInteractive = item.isInteractive
		columnContainer.layer.removeAllAnimations()
		columnContainer.transform = .identity
		highlightBackdrop.alpha = 0
		rowStack.alpha = 1.0

		applySurfaceColors(traits: traits)

		avatarSlot.isHidden = !item.hasAvatarSlot
		let usesStackedAvatars = item.hasAvatarSlot && item.secondaryAvatarURL != nil
		avatarView.isHidden = !item.hasAvatarSlot || usesStackedAvatars
		stackedBackAvatar.isHidden = !usesStackedAvatars
		stackedFrontRing.isHidden = !usesStackedAvatars
		let avatarTap: (() -> Void)? = item.avatarUID != nil ? onTapAvatar : nil
		if usesStackedAvatars {
			avatarView.cancelLoad()
			stackedBackAvatar.configure(
				urlString: item.avatarURL,
				fallbackIcon: item.fallbackIcon,
				fallbackTint: item.fallbackTint ?? .biliAccent,
				onTap: avatarTap
			)
			stackedFrontAvatar.configure(
				urlString: item.secondaryAvatarURL,
				fallbackIcon: item.fallbackIcon,
				fallbackTint: item.fallbackTint ?? .biliAccent,
				onTap: avatarTap
			)
		} else if item.hasAvatarSlot {
			stackedBackAvatar.cancelLoad()
			stackedFrontAvatar.cancelLoad()
			avatarView.configure(
				urlString: item.avatarURL,
				fallbackIcon: item.fallbackIcon,
				fallbackTint: item.fallbackTint ?? .biliAccent,
				onTap: avatarTap
			)
		} else {
			avatarView.cancelLoad()
			stackedBackAvatar.cancelLoad()
			stackedFrontAvatar.cancelLoad()
		}

		let isAccessibility = traits.preferredContentSizeCategory.isAccessibilityCategory
		titleGroup.axis = isAccessibility ? .vertical : .horizontal
		titleGroup.alignment = isAccessibility ? .leading : .firstBaseline
		titleGroup.spacing = isAccessibility ? 1 : 4

		let titleBase = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
		titleLabel.font = UIFont.systemFont(ofSize: titleBase.pointSize, weight: .semibold)
		titleLabel.numberOfLines = isAccessibility ? 0 : (item.isSystemCard ? 2 : 1)
		titleLabel.text = item.title

		if let suffix = item.titleSuffix, !suffix.isEmpty {
			titleSuffixLabel.font = UIFont.systemFont(ofSize: titleBase.pointSize, weight: .regular)
			titleSuffixLabel.text = suffix
			titleSuffixLabel.isHidden = false
		} else {
			titleSuffixLabel.text = nil
			titleSuffixLabel.isHidden = true
		}

		let metaBase = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
		let hasContext = !(item.contextText?.isEmpty ?? true)
		let hasTime = !(item.timeText?.isEmpty ?? true)
		let hasSystemAction = item.isSystemCard && item.isInteractive && !(item.actionLabel?.isEmpty ?? true)
		metaRow.axis = isAccessibility ? .vertical : .horizontal
		metaRow.alignment = isAccessibility ? .leading : (hasSystemAction ? .center : .firstBaseline)
		metaRow.spacing = isAccessibility ? 6 : 8
		metaRow.isHidden = !hasContext && !hasTime && !hasSystemAction
		if hasSystemAction, let label = item.actionLabel {
			systemActionLabel.font = UIFont.systemFont(ofSize: metaBase.pointSize, weight: .semibold)
			systemActionLabel.text = label
			systemActionPill.isHidden = false
		} else {
			systemActionLabel.text = nil
			systemActionPill.isHidden = true
		}
		if hasContext {
			contextLabel.isHidden = false
			contextLabel.font = UIFont.systemFont(ofSize: metaBase.pointSize, weight: .regular)
			contextLabel.numberOfLines = isAccessibility ? 0 : 1
			contextLabel.text = item.contextText
		} else {
			contextLabel.isHidden = true
			contextLabel.text = nil
		}
		if hasTime {
			timeLabel.isHidden = false
			timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: metaBase.pointSize, weight: .regular)
			timeLabel.text = item.timeText
		} else {
			timeLabel.isHidden = true
			timeLabel.text = nil
		}
		metaCenterSpacer.isHidden = isAccessibility || !hasSystemAction
		metaTrailingSpacer.isHidden = isAccessibility || hasSystemAction

		refreshEmotes(item: item, traits: traits)

		if let source = item.source, let imageURL = source.imageURL, !imageURL.isEmpty {
			sourceThumb.isHidden = false
			let scale = max(1, traits.displayScale)
			let request = UIKitCoverPipeline.request(
				urlString: imageURL.httpsURL,
				drawnBox: Self.sourceThumbSize,
				requestsServerCrop: true,
				scale: scale
			)
			UIKitCoverPipeline.apply(
				to: sourceThumb,
				request: request,
				activeRequest: &activeSourceRequest
			)
			sourceRow.isHidden = true
			sourceTitleLabel.text = nil
		} else {
			sourceThumb.isHidden = true
			UIKitCoverPipeline.cancel(on: sourceThumb, activeRequest: &activeSourceRequest)
			let hasQuote = !(item.quoteText?.isEmpty ?? true)
			if let source = item.source, !source.title.isEmpty,
			   !(hasQuote && (source.title == source.badge || source.title == String(localized: "View Details"))) {
				sourceRow.isHidden = false
				sourceIcon.image = UIImage(
					systemName: Self.sourceSymbolName(for: source.badge),
					withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
				)
				sourceTitleLabel.font = UIFont.systemFont(ofSize: metaBase.pointSize, weight: .regular)
				sourceTitleLabel.numberOfLines = isAccessibility ? 0 : 1
				sourceTitleLabel.text = source.title
			} else {
				sourceRow.isHidden = true
				sourceTitleLabel.text = nil
			}
		}
	}

	func refreshEmotes(item: UIKitMessageNotificationRowModel, traits: UITraitCollection) {
		emoteRevision &+= 1
		let revision = emoteRevision
		bodyEmoteTask?.cancel()
		bodyEmoteTask = nil
		quoteEmoteTask?.cancel()
		quoteEmoteTask = nil

		let isAccessibility = traits.preferredContentSizeCategory.isAccessibilityCategory
		let scale = max(1, traits.displayScale)

		if let body = item.bodyText, !body.isEmpty {
			bodyLabel.isHidden = false
			let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
			let color: UIColor = item.bodyIsSecondary ? Self.quoteInkColor : .label
			bodyLabel.font = font
			bodyLabel.textColor = color
			bodyLabel.accessibilityLabel = body
			bodyLabel.numberOfLines = isAccessibility ? 0 : item.bodyLineLimit
			bodyEmoteTask = applyEmoteText(
				body, to: bodyLabel, font: font, color: color, lineSpacing: 3,
				styleTag: item.bodyIsSecondary ? 1 : 0, scale: scale, revision: revision
			)
		} else {
			bodyLabel.isHidden = true
			bodyLabel.attributedText = nil
			bodyLabel.text = nil
			bodyLabel.accessibilityLabel = nil
		}

		if let quote = item.quoteText, !quote.isEmpty {
			quoteCard.isHidden = false
			let font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
			let color = Self.quoteInkColor
			quoteLabel.font = font
			quoteLabel.textColor = color
			quoteLabel.accessibilityLabel = quote
			quoteLabel.numberOfLines = isAccessibility ? 0 : 2
			quoteEmoteTask = applyEmoteText(
				quote, to: quoteLabel, font: font, color: color, lineSpacing: 2,
				styleTag: 2, scale: scale, revision: revision
			)
		} else {
			quoteCard.isHidden = true
			quoteLabel.attributedText = nil
			quoteLabel.text = nil
			quoteLabel.accessibilityLabel = nil
		}
	}

	private static func applySpacedText(
		_ text: String,
		to label: UILabel,
		font: UIFont,
		color: UIColor,
		lineSpacing: CGFloat
	) {
		let style = NSMutableParagraphStyle()
		style.lineSpacing = lineSpacing
		style.lineBreakMode = .byTruncatingTail
		let attributed = NSMutableAttributedString(
			string: text,
			attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]
		)
		applyMentionStyling(to: attributed, paragraphStyle: style)
		label.attributedText = attributed
	}

	/// Highlights @mentions with accent color and inserts a Word Joiner after `@`
	/// so CoreText never orphans `@` at the end of a line before CJK usernames.
	private static func applyMentionStyling(
		to attributed: NSMutableAttributedString,
		paragraphStyle: NSParagraphStyle
	) {
		guard attributed.string.contains("@"),
			  let regex = CommentComposerRichTextRules.mentionHighlightRegex else { return }
		let ns = attributed.string as NSString
		let matches = regex.matches(in: attributed.string, range: NSRange(location: 0, length: ns.length))
		guard !matches.isEmpty else { return }
		let mentionColor = UIColor.biliAccent
		let wordJoiner = "\u{2060}"
		// Process in reverse so inserting word joiners does not shift earlier ranges.
		for match in matches.reversed() {
			if match.range.location > 0 {
				let prev = ns.substring(with: NSRange(location: match.range.location - 1, length: 1))
				if CommentComposerRichTextRules.isEmailLikePrecedingCharacter(prev) { continue }
			}
			attributed.addAttribute(.foregroundColor, value: mentionColor, range: match.range)
			guard match.range.length > 1 else { continue }
			let afterAt = match.range.location + 1
			let firstAfter = ns.substring(with: NSRange(location: afterAt, length: 1))
			if firstAfter != wordJoiner {
				let baseAttrs = attributed.attributes(at: match.range.location, effectiveRange: nil)
				var joinerAttrs = baseAttrs
				joinerAttrs[.foregroundColor] = mentionColor
				joinerAttrs[.paragraphStyle] = paragraphStyle
				attributed.insert(NSAttributedString(string: wordJoiner, attributes: joinerAttrs), at: afterAt)
			}
		}
	}

	private func applyEmoteText(
		_ text: String,
		to label: UILabel,
		font: UIFont,
		color: UIColor,
		lineSpacing: CGFloat,
		styleTag: Int,
		scale: CGFloat,
		revision: UInt64
	) -> Task<Void, Never>? {
		guard text.contains("["), let regex = Self.emoteRegex else {
			Self.applySpacedText(text, to: label, font: font, color: color, lineSpacing: lineSpacing)
			return nil
		}
		let ns = text as NSString
		let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
		var tokens: [String: String] = [:]
		for match in matches {
			let token = ns.substring(with: match.range)
			if tokens[token] == nil, let url = CommentEmoteCatalog.shared.url(for: token) {
				tokens[token] = url
			}
		}
		guard !tokens.isEmpty else {
			Self.applySpacedText(text, to: label, font: font, color: color, lineSpacing: lineSpacing)
			return nil
		}
		let boxHeight = font.emoteBoxHeight
		let cacheKey = "\(text)|\(Int((font.pointSize * 10).rounded()))|\(styleTag)|\(Int(lineSpacing * 10))|\(tokens.count)" as NSString
		if let cachedText = Self.emoteTextCache.object(forKey: cacheKey) {
			label.attributedText = cachedText
			return nil
		}
		var images: [String: UIImage] = [:]
		var missing: [String] = []
		for url in Set(tokens.values) {
			if let cached = EmoteImageLoader.shared.residentImage(
				for: url, height: boxHeight, baselineFromBottom: 0, squareBox: true
			) {
				images[url] = cached
			} else {
				missing.append(url)
			}
		}
		let initial = Self.buildAttributedText(
			ns, matches: matches, tokens: tokens, images: images, font: font, color: color,
			boxHeight: boxHeight, lineSpacing: lineSpacing
		)
		label.attributedText = initial
		if missing.isEmpty {
			Self.emoteTextCache.setObject(initial, forKey: cacheKey)
			return nil
		}
		return Task { @MainActor [weak self, weak label] in
			var loaded = images
			for url in missing {
				guard !Task.isCancelled else { return }
				if let img = await EmoteImageLoader.shared.image(
					for: url, height: boxHeight, baselineFromBottom: 0, scale: scale, squareBox: true
				) {
					loaded[url] = img
				}
			}
			guard let self, let label, !Task.isCancelled, self.emoteRevision == revision else { return }
			let rendered = Self.buildAttributedText(
				ns, matches: matches, tokens: tokens, images: loaded, font: font, color: color,
				boxHeight: boxHeight, lineSpacing: lineSpacing
			)
			if loaded.count == tokens.values.reduce(into: Set<String>(), { $0.insert($1) }).count {
				Self.emoteTextCache.setObject(rendered, forKey: cacheKey)
			}
			label.attributedText = rendered
		}
	}

	private static func buildAttributedText(
		_ ns: NSString,
		matches: [NSTextCheckingResult],
		tokens: [String: String],
		images: [String: UIImage],
		font: UIFont,
		color: UIColor,
		boxHeight: CGFloat,
		lineSpacing: CGFloat
	) -> NSAttributedString {
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineSpacing = lineSpacing
		paragraph.lineBreakMode = .byTruncatingTail
		let attrs: [NSAttributedString.Key: Any] = [
			.font: font, .foregroundColor: color, .paragraphStyle: paragraph,
		]
		let result = NSMutableAttributedString()
		let baseline = font.emoteBaselineOffset
		var cursor = 0
		for match in matches {
			if match.range.location > cursor {
				let chunk = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
				result.append(NSAttributedString(string: chunk, attributes: attrs))
			}
			let token = ns.substring(with: match.range)
			if let url = tokens[token], let image = images[url] {
				let attachment = NSTextAttachment()
				attachment.image = image
				attachment.bounds = CGRect(x: 0, y: baseline, width: boxHeight, height: boxHeight)
				result.append(NSAttributedString(attachment: attachment))
			} else {
				result.append(NSAttributedString(string: token, attributes: attrs))
			}
			cursor = match.range.location + match.range.length
		}
		if cursor < ns.length {
			result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: attrs))
		}
		result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
		applyMentionStyling(to: result, paragraphStyle: paragraph)
		return result
	}
}

@MainActor
private final class MessageNotificationFooterView: UIView {
	private let stack = UIStackView()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let errorTitle = UILabel()
	private let errorDetail = UILabel()
	private let retryButton = UIButton(type: .system)
	private let moreButton = UIButton(type: .system)

	private var onLoadMore: (() -> Void)?
	private var onRetry: (() -> Void)?
	private(set) var hasVisibleContent = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		spinner.hidesWhenStopped = true

		errorTitle.text = String(localized: "Load Failed")
		errorTitle.textColor = .label
		errorTitle.textAlignment = .center

		errorDetail.textColor = .secondaryLabel
		errorDetail.textAlignment = .center
		errorDetail.numberOfLines = 0

		var retryCfg = UIButton.Configuration.filled()
		retryCfg.cornerStyle = .capsule
		retryCfg.baseBackgroundColor = .biliAccent
		retryCfg.baseForegroundColor = .white
		retryCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
		let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
		retryCfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
		retryButton.configuration = retryCfg
		retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

		var moreCfg = UIButton.Configuration.gray()
		moreCfg.cornerStyle = .capsule
		moreCfg.baseBackgroundColor = .tertiarySystemFill
		moreCfg.baseForegroundColor = .secondaryLabel
		moreCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
		let moreFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .medium)
		moreCfg.attributedTitle = AttributedString(String(localized: "More"), attributes: AttributeContainer([.font: moreFont]))
		moreButton.configuration = moreCfg
		moreButton.addTarget(self, action: #selector(handleLoadMore), for: .touchUpInside)

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 8
		stack.addArrangedSubview(spinner)
		stack.addArrangedSubview(errorTitle)
		stack.addArrangedSubview(errorDetail)
		stack.addArrangedSubview(retryButton)
		stack.addArrangedSubview(moreButton)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		retryMinHeight.priority = UILayoutPriority(999)
		let moreMinHeight = moreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		moreMinHeight.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
			retryMinHeight,
			moreMinHeight,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		isLoading: Bool,
		failureMessage: String?,
		hasMore: Bool,
		isRegularWidth: Bool,
		onLoadMore: @escaping () -> Void,
		onRetry: @escaping () -> Void
	) {
		self.onLoadMore = onLoadMore
		self.onRetry = onRetry

		errorTitle.font = UIKitFeedFont.font(
			for: .messageTitle,
			weight: .medium,
			traitCollection: traitCollection
		)
		errorDetail.font = UIKitFeedFont.font(
			for: .messageMeta,
			traitCollection: traitCollection
		)
		let moreFont = UIKitFeedFont.font(
			for: .controlLabel,
			weight: .medium,
			traitCollection: traitCollection
		)
		if var moreCfg = moreButton.configuration {
			moreCfg.attributedTitle = AttributedString(
				String(localized: "More"),
				attributes: AttributeContainer([.font: moreFont])
			)
			moreButton.configuration = moreCfg
		}

		if isLoading {
			spinner.startAnimating()
			errorTitle.isHidden = true
			errorDetail.isHidden = true
			retryButton.isHidden = true
			moreButton.isHidden = true
			hasVisibleContent = true
		} else if let failureMessage {
			spinner.stopAnimating()
			errorTitle.isHidden = false
			errorDetail.isHidden = failureMessage.isEmpty
			errorDetail.text = failureMessage
			retryButton.isHidden = false
			moreButton.isHidden = true
			hasVisibleContent = true
		} else if hasMore {
			spinner.stopAnimating()
			errorTitle.isHidden = true
			errorDetail.isHidden = true
			retryButton.isHidden = true
			moreButton.isHidden = false
			hasVisibleContent = true
		} else {
			spinner.stopAnimating()
			errorTitle.isHidden = true
			errorDetail.isHidden = true
			retryButton.isHidden = true
			moreButton.isHidden = true
			hasVisibleContent = false
		}
	}

	@objc private func handleLoadMore() {
		onLoadMore?()
	}

	@objc private func handleRetry() {
		onRetry?()
	}
}

@MainActor
private final class MessageNotificationOverlayView: UIView {
	private let stack = UIStackView()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let detailLabel = UILabel()
	private let retryButton = UIButton(type: .system)
	private var onRetry: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		spinner.hidesWhenStopped = true
		iconView.tintColor = .secondaryLabel
		iconView.contentMode = .scaleAspectFit

		titleLabel.font = .preferredFont(forTextStyle: .headline)
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.textColor = .label
		titleLabel.textAlignment = .center

		detailLabel.font = .preferredFont(forTextStyle: .subheadline)
		detailLabel.adjustsFontForContentSizeCategory = true
		detailLabel.textColor = .secondaryLabel
		detailLabel.textAlignment = .center
		detailLabel.numberOfLines = 0

		var cfg = UIButton.Configuration.filled()
		cfg.cornerStyle = .capsule
		cfg.baseBackgroundColor = .biliAccent
		cfg.baseForegroundColor = .white
		cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
		let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
		cfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
		retryButton.configuration = cfg
		retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = 10
		stack.addArrangedSubview(spinner)
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(titleLabel)
		stack.addArrangedSubview(detailLabel)
		stack.addArrangedSubview(retryButton)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		let centerY = stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)
		centerY.priority = UILayoutPriority(999)
		let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		retryMinHeight.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			stack.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
			centerY,
			stack.topAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.topAnchor, constant: 16),
			stack.bottomAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -16),
			stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),
			retryMinHeight,
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configureLoading() {
		spinner.startAnimating()
		iconView.isHidden = true
		titleLabel.isHidden = true
		detailLabel.isHidden = true
		retryButton.isHidden = true
	}

	func configureFailure(message: String?, onRetry: @escaping () -> Void) {
		self.onRetry = onRetry
		spinner.stopAnimating()
		iconView.isHidden = false
		iconView.image = UIImage(
			systemName: "exclamationmark.triangle",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
		)
		titleLabel.isHidden = false
		titleLabel.text = String(localized: "Load Failed")
		detailLabel.isHidden = (message ?? "").isEmpty
		detailLabel.text = message
		retryButton.isHidden = false
	}

	func configureEmpty(title: String, icon: String) {
		spinner.stopAnimating()
		iconView.isHidden = false
		iconView.image = UIImage(
			systemName: icon,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
		)
		titleLabel.isHidden = false
		titleLabel.text = title
		detailLabel.isHidden = true
		retryButton.isHidden = true
	}

	@objc private func handleRetry() {
		onRetry?()
	}
}

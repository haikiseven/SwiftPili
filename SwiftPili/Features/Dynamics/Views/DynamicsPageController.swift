import UIKit

struct DynamicsPageAccount: Hashable {
	let loggedIn: Bool
	let generation: UUID
	let revision: UInt64

	@MainActor static func capture() -> Self {
		Self(loggedIn: AuthManager.shared.isLoggedIn, generation: AuthManager.shared.sessionGeneration,
			 revision: AccountManager.shared.identityRevision)
	}

	@MainActor var isCurrent: Bool { loggedIn && self == .capture() }
}

struct DynamicsPageHeader {
	static func inlineCompose(idiom: UIUserInterfaceIdiom, regular: Bool) -> Bool {
		idiom == .phone || !regular
	}

	let activeTab: DynamicsPrimaryTab
	let showsCompose: Bool
	let tags: [RelationTag]
	let selectedTag: RelationTag?
	let loading: Bool
	var showsSort = false
	var sortOrder: DynamicsUpSortOrder = .updatesFirst
	let onSelectTab: (DynamicsPrimaryTab) -> Void
	let onSelectGroup: (RelationTag?) -> Void
	var onSelectSort: (DynamicsUpSortOrder) -> Void = { _ in }
	var onCompose: () -> Void = {}
}

@MainActor
final class DynamicsPageController: UIViewController, UIKitCollectionControllable {
	private var session: DynamicsPageSession?
	private let header = DynamicsHeaderView()
	private let content = UIView()
	private var feeds: [DynamicsPrimaryTab: DynamicsFeedCollectionViewController] = [:]
	private var environment = UIKitHostEnvironment()
	private var refreshAction: (@MainActor () async -> Bool)?
	private var covered = false
	var canRenderFeed: Bool { environment.isActive && environment.isTabSelected && !covered }
	private(set) var activeFeed: DynamicsFeedCollectionViewController?
	private let sheet = PageNavigationSheet()
	private let trailing = PageTrailingButton()
	private var account: DynamicsPageAccount?
	private weak var model: DynamicsViewModel?
	private var pickerState: DynamicsFollowingPickerState?
	private var navigationItems: [UIBarButtonItem] = []
	private var lastHeaderState: DynamicsPageHeader?
	private var topFadeEnabled = true
	private lazy var composeItem: UIBarButtonItem = {
		let item = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction {
			[weak self] _ in self?.compose()
		})
		item.tintColor = .label
		item.accessibilityLabel = String(localized: "New Moment")
		return item
	}()
	private lazy var filterItem: UIBarButtonItem = {
		let item = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal.decrease"), menu: nil)
		item.accessibilityLabel = String(localized: "Filter")
		return item
	}()

	func updateAccount(_ account: DynamicsPageAccount, model: DynamicsViewModel, picker: DynamicsFollowingPickerState) {
		if self.account != account || self.model !== model { sheet.dismiss(animated: false) }
		self.account = account
		self.model = model
		pickerState = picker
		(sheet.root as? DynamicsFollowingPickerController)?.apply(picker)
	}

	func compose() {
		guard let account, account.isCurrent, let model else { return }
		let composeSession = ComposeMomentSession()
		let composer = ComposeMomentController(session: composeSession, onPost: { text, pictures in
			guard account.isCurrent else { return .cancelled }
			let result = await model.postMoment(text: text, pictures: pictures, mentions: composeSession.mentions,
												expectedSession: account.generation, expectedIdentityRevision: account.revision)
			if case .posted = result, account.isCurrent {
				Task { if account.isCurrent { await model.refresh() } }
			}
			return result
		}, onClose: { [weak self] in self?.sheet.dismiss() })
		sheet.present(composer, from: self, detents: [.large()]) { composer.stop() }
	}

	func showFollowing(catalog: DynamicsFollowingPeopleCatalog, onSelect: @escaping (Int?) -> Void) {
		guard let account, account.isCurrent, let pickerState else { return }
		let picker = DynamicsFollowingPickerController(style: .insetGrouped)
		picker.apply(pickerState)
		picker.onSelect = { if account.isCurrent { onSelect($0) } }
		picker.onSelectSort = { [weak catalog] order in
			guard account.isCurrent else { return }
			catalog?.sortOrder = order
		}
		picker.onClose = { [weak self] in self?.sheet.dismiss() }
		if sheet.present(picker, from: self, detents: [.medium()], cleanup: { picker.stopLoading() }) {
			picker.load(catalog: catalog)
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		trailing.update(navigationItems, from: self)
		if covered {
			covered = false
			syncFeedEnvironments()
			session?.resume()
			transitionCoordinator?.notifyWhenInteractionChanges { [weak self] ctx in
				guard let self, ctx.isCancelled else { return }
				self.covered = true
				self.syncFeedEnvironments()
				self.session?.suspend()
			}
		} else {
			session?.start()
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		covered = true
		syncFeedEnvironments()
		session?.suspend()
	}

	private var headerTop: NSLayoutConstraint?
	private lazy var headerLeading = header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
	private lazy var headerTrailing = header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		let margin = FeedColumnPolicy.feedMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
												 divided: view.activeVerticalDivision != nil)
		if headerLeading.constant != margin {
			headerLeading.constant = margin
			headerTrailing.constant = -margin
		}
		let offset = max(0, view.phoneHeaderClearance)
		if headerTop?.constant != offset { headerTop?.constant = offset }
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		view.trackDivisionLayout()
		for child in [header, content] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		let safe = view.safeAreaLayoutGuide
		let top = header.topAnchor.constraint(equalTo: safe.topAnchor)
		headerTop = top
		NSLayoutConstraint.activate([
			top,
			headerLeading, headerTrailing,
			content.topAnchor.constraint(equalTo: header.bottomAnchor),
			content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		let wasActive = canRenderFeed
		self.environment = environment
		syncFeedEnvironments()
		if canRenderFeed {
			if !wasActive { session?.resume() }
		} else {
			session?.suspend()
		}
	}

	private func syncFeedEnvironments() {
		for child in feeds.values {
			let selected = child === activeFeed
			var host = environment
			host.isActive = selected && canRenderFeed
			host.onRefresh = selected ? (environment.onRefresh ?? refreshAction) : nil
			child.applyHostEnvironment(host)
			child.view.isUserInteractionEnabled = selected
			child.view.accessibilityElementsHidden = !selected
		}
	}

	func updatePage(account: DynamicsPageAccount, coordinator: AppCoordinator, environment: CommentFeedEnvironment,
					parentLink: ContentLinkContext?, defersLinks: Bool, reducesMotion: Bool) {
		guard account == .capture() else { return }
		if session?.account != account || session?.coordinator !== coordinator {
			if session != nil { tearDown() }
			session = DynamicsPageSession(page: self, account: account, coordinator: coordinator)
		}
		session?.update(environment, parentLink: parentLink, defersLinks: defersLinks, reducesMotion: reducesMotion)
		if viewIfLoaded?.window != nil { session?.start() }
	}

	func setRefresh(_ refresh: @escaping @MainActor () async -> Bool) { refreshAction = refresh }

	func repost(_ item: DynamicFeedResult.DynamicItem) {
		guard let account, let model else { return }
		sheet.showRepost(item, from: self, account: account) { text in
			await model.repost(item: item, content: text)
		}
	}

	func render(_ state: DynamicsPageHeader, accent: UIColor, reduceTransparency: Bool) {
		loadViewIfNeeded()
		let usesNavigationActions = account?.loggedIn == true && !state.showsCompose
		var barItems: [UIBarButtonItem] = []
		if usesNavigationActions {
			barItems.append(composeItem)
			let hasGroups = state.tags.contains { $0.tagid != 0 }
			if state.showsSort || hasGroups {
				let selected = state.selectedTag
				let special = selected?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
				let activeFilter = (state.showsSort && state.sortOrder != .updatesFirst) || selected != nil
				filterItem.image = UIImage(systemName: special ? "star.fill" : "line.3.horizontal.decrease")
				filterItem.tintColor = activeFilter ? accent : .label
				filterItem.accessibilityLabel = String(localized: "Filter")
				filterItem.accessibilityValue = Self.filterAccessibilityValue(state: state, hasGroups: hasGroups)
				let menuUnchanged = Self.filterMenuMatches(previous: lastHeaderState, current: state)
				if filterItem.menu == nil || !menuUnchanged {
					filterItem.menu = Self.makeFilterMenu(
						showsSort: state.showsSort,
						sortOrder: state.sortOrder,
						onSelectSort: { [weak self] order in self?.lastHeaderState?.onSelectSort(order) },
						tags: hasGroups ? state.tags : [],
						selectedTag: selected,
						onSelectGroup: { [weak self] tag in self?.lastHeaderState?.onSelectGroup(tag) }
					)
				}
				barItems.append(filterItem)
			}
		}
		lastHeaderState = state
		navigationItems = barItems
		trailing.update(barItems, from: self)
		header.configure(state, accent: accent, reduceTransparency: reduceTransparency, hidesTrailingActions: usesNavigationActions)
		topFadeEnabled = !reduceTransparency
		for feed in feeds.values { feed.setTopFadeEnabled(topFadeEnabled) }
		let feed = feeds[state.activeTab] ?? installFeed(for: state.activeTab)
		let previous = activeFeed
		activeFeed = feed
		bindBottomScrollView(feed.collectionView)
		syncFeedEnvironments()
		guard previous !== feed else { return }
		feed.view.isHidden = false
		content.bringSubviewToFront(feed.view)
		let animate = previous != nil && view.window != nil && !UIAccessibility.isReduceMotionEnabled
		UIView.animate(
			withDuration: animate ? 0.16 : 0,
			delay: 0,
			options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction],
			animations: {
				previous?.view.alpha = 0
				feed.view.alpha = 1
			},
			completion: { [weak self, weak previous] _ in
				guard let self, let previous, self.activeFeed !== previous else { return }
				previous.view.isHidden = true
			}
		)
	}

	private func installFeed(for tab: DynamicsPrimaryTab) -> DynamicsFeedCollectionViewController {
		let feed = DynamicsFeedCollectionViewController()
		feed.setTopFadeEnabled(topFadeEnabled)
		addChild(feed)
		feed.view.frame = content.bounds
		feed.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		feed.view.alpha = 0
		content.addSubview(feed.view)
		feed.didMove(toParent: self)
		feeds[tab] = feed
		return feed
	}

	func didFinishHostUpdate() { activeFeed?.didFinishHostUpdate() }

	func tearDown() {
		session?.stop()
		session = nil
		refreshAction = nil
		environment.onRefresh = nil
		sheet.dismiss(animated: false)
		navigationItems = []
		lastHeaderState = nil
		trailing.update([], from: self)
		account = nil
		pickerState = nil
		model = nil
		for feed in feeds.values {
			feed.tearDown()
			feed.willMove(toParent: nil)
			feed.view.removeFromSuperview()
			feed.removeFromParent()
		}
		feeds.removeAll()
		activeFeed = nil
	}

	static func groupTitle(for tag: RelationTag?) -> String {
		if tag?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID { return String(localized: "Special Follow") }
		return tag?.name ?? String(localized: "All Following")
	}

	static func filterMenuMatches(previous: DynamicsPageHeader?, current: DynamicsPageHeader) -> Bool {
		guard let previous else { return false }
		return previous.showsSort == current.showsSort
			&& previous.sortOrder == current.sortOrder
			&& previous.selectedTag?.tagid == current.selectedTag?.tagid
			&& previous.tags.elementsEqual(current.tags, by: { $0.tagid == $1.tagid && $0.name == $1.name })
	}

	static func filterAccessibilityValue(state: DynamicsPageHeader, hasGroups: Bool) -> String? {
		var parts: [String] = []
		if hasGroups { parts.append(groupTitle(for: state.selectedTag)) }
		if state.showsSort { parts.append(state.sortOrder.title) }
		return parts.isEmpty ? nil : parts.joined(separator: ", ")
	}

	static func makeFilterMenu(
		showsSort: Bool,
		sortOrder: DynamicsUpSortOrder,
		onSelectSort: @escaping (DynamicsUpSortOrder) -> Void,
		tags: [RelationTag],
		selectedTag: RelationTag?,
		onSelectGroup: @escaping (RelationTag?) -> Void
	) -> UIMenu {
		var sections: [UIMenuElement] = []
		if showsSort {
			let sortActions = DynamicsUpSortOrder.allCases.map { order in
				UIAction(
					title: order.title,
					image: UIImage(systemName: order.symbolName),
					state: order == sortOrder ? .on : .off
				) { _ in
					guard order != sortOrder else { return }
					UISelectionFeedbackGenerator().selectionChanged()
					onSelectSort(order)
				}
			}
			sections.append(UIMenu(title: String(localized: "Sort Following"), options: .displayInline, children: sortActions))
		}
		if tags.contains(where: { $0.tagid != 0 }) {
			let groupActions = ([nil] + tags.map(Optional.some)).map { tag in
				let checked = tag?.tagid == selectedTag?.tagid
				let special = tag?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
				return UIAction(
					title: groupTitle(for: tag),
					image: special ? UIImage(systemName: "star.fill") : nil,
					state: checked ? .on : .off
				) { _ in
					guard selectedTag?.tagid != tag?.tagid else { return }
					UISelectionFeedbackGenerator().selectionChanged()
					onSelectGroup(tag)
				}
			}
			sections.append(UIMenu(title: String(localized: "Following Group"), options: .displayInline, children: groupActions))
		}
		return UIMenu(children: sections)
	}
}

@MainActor
private final class DynamicsHeaderView: UIStackView {
	private let tabs = PillBarView<DynamicsPrimaryTab>()
	private let filter = GlassCircleButton(type: .system)
	private let compose = GlassCircleButton(type: .system)
	private var state: DynamicsPageHeader?
	private var lastAccent: UIColor = .biliAccent
	private var lastReduceTransparency = false
	private var lastHidesTrailingActions = false
	private var lastFilterButtonKey: (
		special: Bool, active: Bool, loading: Bool, accent: UIColor,
		reduced: Bool, contentSize: UIContentSizeCategory
	)?
	private var lastComposeKey: (reduced: Bool, contentSize: UIContentSizeCategory)?
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 42)

	override init(frame: CGRect) {
		super.init(frame: frame)
		alignment = .center
		spacing = AppSpacing.s
		isLayoutMarginsRelativeArrangement = true
		insetsLayoutMarginsFromSafeArea = false
		directionalLayoutMargins = .init(top: AppSpacing.xs, leading: 0, bottom: AppSpacing.xs, trailing: 0)
		addArrangedSubview(tabs)
		addArrangedSubview(filter)
		addArrangedSubview(compose)
		tabs.setContentHuggingPriority(.defaultLow, for: .horizontal)
		filter.showsMenuAsPrimaryAction = true
		filter.setContentHuggingPriority(.required, for: .horizontal)
		filter.setContentCompressionResistancePriority(.required, for: .horizontal)
		filter.accessibilityIdentifier = "dynamics.filter"
		filter.accessibilityLabel = String(localized: "Filter")
		compose.setContentHuggingPriority(.required, for: .horizontal)
		compose.setContentCompressionResistancePriority(.required, for: .horizontal)
		compose.accessibilityIdentifier = "dynamics.compose"
		compose.accessibilityLabel = String(localized: "New Moment")
		compose.addAction(UIAction { [weak self] _ in self?.state?.onCompose() }, for: .touchUpInside)
		let target = max(44, AppTopBarCircleButton.visualDiameter)
		let tabsMinWidth = tabs.widthAnchor.constraint(greaterThanOrEqualToConstant: 90)
		tabsMinWidth.priority = UILayoutPriority(998)
		NSLayoutConstraint.activate([
			tabHeight, tabsMinWidth,
			compose.widthAnchor.constraint(equalToConstant: target),
			compose.heightAnchor.constraint(equalToConstant: target),
			filter.widthAnchor.constraint(equalToConstant: target),
			filter.heightAnchor.constraint(equalToConstant: target),
		])
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (header: DynamicsHeaderView, _) in
			guard let state = header.state else { return }
			header.configure(
				state, accent: header.lastAccent,
				reduceTransparency: header.lastReduceTransparency,
				hidesTrailingActions: header.lastHidesTrailingActions
			)
		}
	}

	@available(*, unavailable)
	required init(coder: NSCoder) { fatalError() }

	func configure(_ state: DynamicsPageHeader, accent: UIColor, reduceTransparency: Bool, hidesTrailingActions: Bool) {
		let previous = self.state
		self.state = state
		lastAccent = accent
		lastReduceTransparency = reduceTransparency
		lastHidesTrailingActions = hidesTrailingActions
		let contentSize = traitCollection.preferredContentSizeCategory
		tabs.configure(entries: [
			.init(id: .all, title: DynamicsViewModel.FeedFilter.all.title),
			.init(id: .article, title: DynamicsViewModel.FeedFilter.article.title),
		], selection: state.activeTab, style: .sectionTabs, verticalInset: 0) { tab in
			UISelectionFeedbackGenerator().selectionChanged()
			state.onSelectTab(tab)
		}
		tabHeight.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: 0)
		compose.isHidden = hidesTrailingActions || !state.showsCompose
		if !compose.isHidden, lastComposeKey?.reduced != reduceTransparency || lastComposeKey?.contentSize != contentSize {
			lastComposeKey = (reduceTransparency, contentSize)
			compose.applyGlass(
				symbolName: "square.and.pencil",
				tint: .label,
				reduceTransparency: reduceTransparency
			)
		}
		let hasGroups = state.tags.contains { $0.tagid != 0 }
		filter.isHidden = hidesTrailingActions || (!state.showsSort && !hasGroups)
		guard !filter.isHidden else { filter.menu = nil; return }
		let selected = state.selectedTag
		let special = selected?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
		let active = (state.showsSort && state.sortOrder != .updatesFirst) || selected != nil
		let needsFilterUpdate = lastFilterButtonKey == nil
			|| lastFilterButtonKey?.special != special
			|| lastFilterButtonKey?.active != active
			|| lastFilterButtonKey?.loading != state.loading
			|| lastFilterButtonKey?.accent != accent
			|| lastFilterButtonKey?.reduced != reduceTransparency
			|| lastFilterButtonKey?.contentSize != contentSize
		let needsMenuUpdate = filter.menu == nil || !DynamicsPageController.filterMenuMatches(previous: previous, current: state)
		filter.accessibilityValue = DynamicsPageController.filterAccessibilityValue(state: state, hasGroups: hasGroups)
		guard needsFilterUpdate || needsMenuUpdate else { return }
		filter.applyOrDeferMenuUpdate { [weak self] in
			guard let self, let current = self.state else { return }
			let currentHasGroups = current.tags.contains { $0.tagid != 0 }
			let currentSelected = current.selectedTag
			let currentSpecial = currentSelected?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
			let currentActive = (current.showsSort && current.sortOrder != .updatesFirst) || currentSelected != nil
			let currentSize = self.traitCollection.preferredContentSizeCategory
			let currentNeedsStyle = self.lastFilterButtonKey == nil
				|| self.lastFilterButtonKey?.special != currentSpecial
				|| self.lastFilterButtonKey?.active != currentActive
				|| self.lastFilterButtonKey?.loading != current.loading
				|| self.lastFilterButtonKey?.accent != self.lastAccent
				|| self.lastFilterButtonKey?.reduced != self.lastReduceTransparency
				|| self.lastFilterButtonKey?.contentSize != currentSize
			if currentNeedsStyle {
				self.lastFilterButtonKey = (
					currentSpecial, currentActive, current.loading,
					self.lastAccent, self.lastReduceTransparency, currentSize
				)
				self.filter.applyGlass(
					symbolName: currentSpecial ? "star.fill" : "line.3.horizontal.decrease",
					tint: currentActive ? self.lastAccent : .label,
					reduceTransparency: self.lastReduceTransparency,
					loading: current.loading
				)
			}
			self.filter.menu = DynamicsPageController.makeFilterMenu(
				showsSort: current.showsSort,
				sortOrder: current.sortOrder,
				onSelectSort: { [weak self] order in self?.state?.onSelectSort(order) },
				tags: currentHasGroups ? current.tags : [],
				selectedTag: currentSelected,
				onSelectGroup: { [weak self] tag in self?.state?.onSelectGroup(tag) }
			)
		}
	}
}

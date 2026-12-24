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
	private var showsNavigationCompose = false
	private lazy var composeItem: UIBarButtonItem = {
		let item = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction {
			[weak self] _ in self?.compose()
		})
		item.tintColor = .label
		item.accessibilityLabel = String(localized: "New Moment")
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
		let composer = ComposeMomentController(session: ComposeMomentSession(), onPost: { text, pictures in
			guard account.isCurrent else { return .cancelled }
			let result = await model.postMoment(text: text, pictures: pictures,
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
		trailing.update(showsNavigationCompose ? composeItem : nil, from: self)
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
		let offset = max(4, view.phoneHeaderClearance)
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
			content.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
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
		showsNavigationCompose = account?.loggedIn == true && !state.showsCompose
		trailing.update(showsNavigationCompose ? composeItem : nil, from: self)
		header.configure(state, accent: accent, reduceTransparency: reduceTransparency)
		let feed = feeds[state.activeTab] ?? installFeed(for: state.activeTab)
		let previous = activeFeed
		activeFeed = feed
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
		trailing.update(nil, from: self)
		showsNavigationCompose = false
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
}

@MainActor
private final class DynamicsHeaderView: UIStackView {
	private let tabs = PillBarView<DynamicsPrimaryTab>()
	private let sort = UIButton(type: .system)
	private let group = UIButton(type: .system)
	private let compose = UIButton(type: .system)
	private let material = UIVisualEffectView()
	private var state: DynamicsPageHeader?
	private var lastGroupButtonKey: (tagID: Int?, title: String, loading: Bool, accent: UIColor)?
	private var lastSortButtonKey: (order: DynamicsUpSortOrder, accent: UIColor)?
	private var reducedTransparency: Bool?
	private lazy var tabHeight = tabs.heightAnchor.constraint(equalToConstant: 42)

	override init(frame: CGRect) {
		super.init(frame: frame)
		alignment = .center
		spacing = 12
		addArrangedSubview(tabs)
		addArrangedSubview(sort)
		addArrangedSubview(group)
		addArrangedSubview(compose)
		sort.showsMenuAsPrimaryAction = true
		sort.setContentHuggingPriority(.required, for: .horizontal)
		sort.setContentCompressionResistancePriority(.required, for: .horizontal)
		sort.accessibilityIdentifier = "dynamics.sort"
		sort.accessibilityLabel = String(localized: "Sort Following")
		group.showsMenuAsPrimaryAction = true
		group.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		group.accessibilityIdentifier = "dynamics.group"
		compose.accessibilityIdentifier = "dynamics.compose"
		compose.accessibilityLabel = String(localized: "New Moment")
		compose.tintColor = .label
		compose.setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
		compose.addAction(UIAction { [weak self] _ in self?.state?.onCompose() }, for: .touchUpInside)
		let diameter = AppTopBarCircleButton.visualDiameter
		material.layer.cornerRadius = diameter / 2
		material.clipsToBounds = true
		material.isUserInteractionEnabled = false
		material.translatesAutoresizingMaskIntoConstraints = false
		compose.insertSubview(material, at: 0)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DynamicsHeaderView, _) in
			self.updateMaterialBorder()
		}
		let target = max(44, diameter)
		let composeWidth = compose.widthAnchor.constraint(equalToConstant: target)
		composeWidth.priority = UILayoutPriority(999)
		let groupWidth = group.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
		groupWidth.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			tabHeight, composeWidth, compose.heightAnchor.constraint(equalToConstant: target),
			sort.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
			sort.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			material.centerXAnchor.constraint(equalTo: compose.centerXAnchor),
			material.centerYAnchor.constraint(equalTo: compose.centerYAnchor),
			material.widthAnchor.constraint(equalToConstant: diameter),
			material.heightAnchor.constraint(equalToConstant: diameter),
			groupWidth, group.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			group.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.42),
		])
	}

	@available(*, unavailable)
	required init(coder: NSCoder) { fatalError() }

	private func updateMaterialBorder() {
		let dark = traitCollection.userInterfaceStyle == .dark
		let opacity: CGFloat
		if reducedTransparency == true {
			opacity = dark ? 0.09 : 0.07
		} else if #available(iOS 26, *) {
			material.layer.borderWidth = 0
			return
		} else {
			opacity = dark ? 0.14 : 0.10
		}
		material.layer.borderWidth = AppStroke.hairlineWidth
		material.layer.borderColor = (dark ? UIColor.white : .black).withAlphaComponent(opacity).cgColor
	}

	func configure(_ state: DynamicsPageHeader, accent: UIColor, reduceTransparency: Bool) {
		let previous = self.state
		self.state = state
		tabs.configure(entries: [
			.init(id: .all, title: DynamicsViewModel.FeedFilter.all.title),
			.init(id: .article, title: DynamicsViewModel.FeedFilter.article.title),
		], selection: state.activeTab, style: .sectionTabs, verticalInset: 0) { tab in
			UISelectionFeedbackGenerator().selectionChanged()
			state.onSelectTab(tab)
		}
		tabHeight.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: 0)
		compose.isHidden = !state.showsCompose
		compose.setPreferredSymbolConfiguration(
			.init(pointSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).pointSize,
				  weight: .semibold), forImageIn: .normal
		)
		if reducedTransparency != reduceTransparency {
			reducedTransparency = reduceTransparency
			material.backgroundColor = reduceTransparency ? .secondarySystemGroupedBackground : .clear
			updateMaterialBorder()
			if reduceTransparency {
				material.effect = nil
			} else if #available(iOS 26, *) {
				let effect = UIGlassEffect(style: .regular)
				effect.isInteractive = true
				material.effect = effect
			} else {
				material.effect = UIBlurEffect(style: .systemUltraThinMaterial)
			}
		}
		sort.isHidden = !state.showsSort
		if !sort.isHidden {
			let needsSortUpdate = lastSortButtonKey == nil
				|| lastSortButtonKey?.order != state.sortOrder
				|| lastSortButtonKey?.accent !== accent
			if needsSortUpdate {
				lastSortButtonKey = (state.sortOrder, accent)
				var config = UIButton.Configuration.plain()
				config.contentInsets = .init(top: 6, leading: 4, bottom: 6, trailing: 4)
				config.baseForegroundColor = state.sortOrder == .updatesFirst ? .secondaryLabel : accent
				config.image = UIImage(
					systemName: "arrow.up.arrow.down",
					withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
				)
				sort.configuration = config
				sort.accessibilityValue = state.sortOrder.title
			}
			if previous == nil || sort.menu == nil || previous?.sortOrder != state.sortOrder {
				sort.menu = UIMenu(
					title: String(localized: "Sort Following"),
					children: DynamicsUpSortOrder.allCases.map { order in
						UIAction(
							title: order.title,
							image: UIImage(systemName: order.symbolName),
							state: order == state.sortOrder ? .on : .off
						) { [weak self] _ in
							guard let current = self?.state, current.sortOrder != order else { return }
							UISelectionFeedbackGenerator().selectionChanged()
							current.onSelectSort(order)
						}
					}
				)
			}
		} else {
			sort.menu = nil
		}
		group.isHidden = !state.tags.contains { $0.tagid != 0 }
		guard !group.isHidden else { group.menu = nil; return }
		let selected = state.selectedTag
		let title = Self.title(for: selected)
		let needsButtonUpdate = lastGroupButtonKey == nil
			|| lastGroupButtonKey?.tagID != selected?.tagid
			|| lastGroupButtonKey?.title != title
			|| lastGroupButtonKey?.loading != state.loading
			|| lastGroupButtonKey?.accent !== accent
		if needsButtonUpdate {
			lastGroupButtonKey = (selected?.tagid, title, state.loading, accent)
			var config = UIButton.Configuration.plain()
			config.contentInsets = .init(top: 6, leading: 2, bottom: 6, trailing: 2)
			config.baseForegroundColor = selected == nil ? .secondaryLabel : accent
			if selected?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID {
				let star = NSTextAttachment()
				star.image = UIImage(systemName: "star.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2))
				let label = NSMutableAttributedString(attachment: star)
				label.append(NSAttributedString(string: " " + title))
				config.attributedTitle = AttributedString(label)
			} else {
				config.title = title
			}
			config.titleLineBreakMode = .byTruncatingTail
			config.titleTextAttributesTransformer = .init { incoming in
				var attributes = incoming
				attributes.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize,
											  weight: selected == nil ? .regular : .semibold)
				return attributes
			}
			config.imagePadding = 4
			config.imagePlacement = .trailing
			config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold))
			config.showsActivityIndicator = state.loading
			group.configuration = config
			group.accessibilityLabel = title
		}
		if let previous, group.menu != nil, previous.selectedTag?.tagid == selected?.tagid,
		   previous.tags.elementsEqual(state.tags, by: { $0.tagid == $1.tagid && $0.name == $1.name }) {
			return
		}
		group.menu = UIMenu(children: ([nil] + state.tags.map(Optional.some)).map { tag in
			let checked = tag?.tagid == selected?.tagid
			let special = tag?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
			return UIAction(title: Self.title(for: tag), image: special ? UIImage(systemName: "star.fill") : nil,
							state: checked ? .on : .off) { [weak self] _ in
				guard let current = self?.state, current.selectedTag?.tagid != tag?.tagid else { return }
				UISelectionFeedbackGenerator().selectionChanged()
				current.onSelectGroup(tag)
			}
		})
	}

	private static func title(for tag: RelationTag?) -> String {
		if tag?.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID { return String(localized: "Special Follow") }
		return tag?.name ?? String(localized: "All Following")
	}
}

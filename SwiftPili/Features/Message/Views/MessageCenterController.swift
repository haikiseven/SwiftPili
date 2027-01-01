import Observation
import UIKit

/// Only lives as long as this message center and its authenticated session.
@MainActor
final class ConversationDrafts {
	private(set) var account: ChatAccountSource?
	private var entries: [Int: ChatComposerView.Draft] = [:]

	func bind(to source: ChatAccountSource) {
		guard source != account else { return }
		entries.removeAll()
		account = source
	}

	func store(_ draft: ChatComposerView.Draft?, for id: Int, source: ChatAccountSource) {
		guard source == account, source.isLoggedIn else { return }
		entries[id] = draft
	}

	func take(for id: Int, source: ChatAccountSource) -> ChatComposerView.Draft? {
		guard source == account, source.isLoggedIn else { return nil }
		return entries.removeValue(forKey: id)
	}
}

@MainActor
final class MessageCenterController: UIViewController, UIKitCollectionControllable {
	let notificationNavigation = MessageCenterPageNavigation()
	private let page: MessageCenterPage
	private let coordinator: AppCoordinator
	private let makeChat: (Int) -> ChatViewModel
	private let supportsPadSplit: Bool
	private let displayDivision: @MainActor (UIView) -> CGRect?
	private let sidebar: MessageSidebarTableViewController
	private let columns = UIStackView()
	private let right = UIStackView()
	private let lifetime = ContentLinkLifetime()
	private var detail: (any UIKitCollectionControllable)?
	private var displayed: MessageSelection?
	private let accountSource: @MainActor () -> ChatAccountSource
	private let drafts: ConversationDrafts
	private weak var origin: MessageCenterController?
	private let pushedRoute: Route?
	var isPushedChat: Bool { pushedRoute != nil }
	private var observedAccount: ChatAccountSource?
	private var backToList: UIButton?
	private var split = false
	private var closed = false
	private var environment = UIKitHostEnvironment()
	private var centerLifetime: ContentLinkLifetime?
	private(set) var linkContext: ContentLinkContext?
	private var animateScroll = false
	private var reduceTransparency = false
	private let selectionBinder = ObservationBinder<ChatAccountSource?>()
	private lazy var sidebarWidth = sidebar.view.widthAnchor.constraint(equalToConstant: 340)

	init(page: MessageCenterPage = MessageCenterPage(), coordinator: AppCoordinator,
		 supportsPadSplit: Bool = true,
		 displayDivision: @escaping @MainActor (UIView) -> CGRect? = { $0.activeVerticalDivision },
		 accountSource: @escaping @MainActor () -> ChatAccountSource = { .current() },
		 origin: MessageCenterController? = nil, pushedRoute: Route? = nil,
		 makeChat: @escaping (Int) -> ChatViewModel) {
		self.page = page
		self.coordinator = coordinator
		self.supportsPadSplit = supportsPadSplit
		self.displayDivision = displayDivision
		self.accountSource = accountSource
		self.makeChat = makeChat
		self.origin = origin
		self.pushedRoute = pushedRoute
		self.drafts = origin?.drafts ?? ConversationDrafts()
		sidebar = MessageSidebarTableViewController(page: page, coordinator: coordinator)
		super.init(nibName: nil, bundle: nil)
		if pushedRoute != nil {
			page.onSelectInPushedChat = { [weak self] item in self?.selectFromPushedChat(item) }
		}
	}

	/// The native stack keeps its chat entry, so compact back navigation and
	/// interactive pops need no synthetic dismiss or push when width changes.
	func pushedChat(id: Int, name: String, face: String?) -> MessageCenterController {
		let selection = MessageSelection.chat(talkerId: id, name: name, face: face)
		return MessageCenterController(page: MessageCenterPage(model: page.model, selection: selection),
			coordinator: coordinator, supportsPadSplit: supportsPadSplit, displayDivision: displayDivision,
			accountSource: accountSource, origin: self, pushedRoute: .chat(talkerId: id, name: name, face: face),
			makeChat: makeChat)
	}

	func selectFromPushedChat(_ selection: MessageSelection) {
		guard !closed, split, let origin, !origin.closed, let pushedRoute,
			  observedAccount == accountSource(), navigationController?.topViewController === self,
			  navigationController?.transitionCoordinator == nil else { return }
		let tab = coordinator.shellSelection
		var stack = coordinator.shellStack(for: tab, hidingDetail: false)
		guard stack.last == pushedRoute, stack.dropLast().last == .messages else { return }
		switch selection {
		case .category:
			origin.page.select(selection, split: true, coordinator: coordinator)
			coordinator.goBack()
		case let .chat(id, name, face):
			guard id != displayed?.talkerId else { return }
			stack[stack.count - 1] = .chat(talkerId: id, name: name, face: face)
			coordinator.updateShellStack(stack, for: tab, hidingDetail: false)
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		right.axis = .vertical
		right.isHidden = true
		addChild(sidebar)
		columns.addArrangedSubview(sidebar.view)
		columns.addArrangedSubview(right)
		columns.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(columns)
		bindBottomScrollView(sidebar.tableView)
		sidebarWidth.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([
			columns.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), columns.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			columns.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			columns.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
		])
		sidebar.didMove(toParent: self)
		registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self,
								 UITraitPreferredContentSizeCategory.self]) { (self: MessageCenterController, _) in
			self.view.setNeedsLayout()
		}
		observeSelection()
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if selectionBinder.isSuspended { selectionBinder.resume(forceApply: true) }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		selectionBinder.suspend()
	}

	func configure(context: ContentLinkContext?, ownsScope: Bool = false,
				   animateScroll: Bool, reduceTransparency: Bool,
				   onOpenNotification: @escaping (MessageNotificationRoute) -> Void) {
		guard !closed else { return }
		page.onOpenNotification = onOpenNotification
		if ownsScope {
			let lifetime = centerLifetime ?? ContentLinkLifetime()
			centerLifetime = lifetime
			let scope = lifetime.capture()
			linkContext = context?.joining(scope, presentsFeedback: false) ?? scope
		} else {
			retireCenterScope()
			linkContext = context
		}
		self.animateScroll = animateScroll
		self.reduceTransparency = reduceTransparency
		configureDetail()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		guard !closed, view.bounds.width > 0, view.bounds.height > 0 else { return }
		let division = displayDivision(view)
		let wide = MessageCenterPage.usesSplit(in: self, supportsPadSplit: supportsPadSplit, division: division)
		if wide {
			let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
			let panes = DetailSplitPolicy.panes(in: view.safeAreaLayoutGuide.layoutFrame, division: division, rtl: rtl)
			let width = panes?.primary.width
				?? MessageCenterPage.sidebarWidth(for: view.safeAreaLayoutGuide.layoutFrame.width)
			// Both columns already inset their content. Only a physical fold needs a gap.
			let gap = panes == nil ? 0 : (division?.width ?? 0)
			if columns.spacing != gap { columns.spacing = gap }
			if sidebarWidth.constant != width { sidebarWidth.constant = width }
		}
		guard split != wide else { return }
		split = wide
		sidebar.setSplit(wide)
		sidebarWidth.isActive = wide
		updateDetail()
	}

	private func observeSelection() {
		selectionBinder.start(initiallySuspended: selectionBinder.isSuspended, derive: { [weak self] in
			guard let self, !self.closed else { return nil }
			_ = self.page.selection
			return self.accountSource()
		}, apply: { [weak self] source, _ in
			guard let self, !self.closed, let source else { return }
			if let previous = self.observedAccount, previous != source {
				self.notificationNavigation.tearDown()
				if self.drafts.account != source { self.page.model.clearPrivateContent() }
				self.page.clearSelection()
				if self.pushedRoute != nil { self.title = String(localized: "Messages") }
			}
			self.observedAccount = source
			self.drafts.bind(to: source)
			self.updateDetail()
		})
	}

	func expandNotification(_ tab: MessageTab, from source: MessageNotificationTableViewController) {
		guard !closed, source.model === page.model, observedAccount == accountSource() else { return }
		page.select(.category(tab), split: true, coordinator: coordinator)
		updateDetail()
		(detail as? MessageNotificationTableViewController)?.resumeReading(from: source)
	}

	private func updateDetail() {
		// Keep the selected detail mounted while only its available space changes.
		let target = page.selection
		let hidesSidebar = !split && target != nil
		if sidebar.view.isHidden != hidesSidebar {
			sidebar.view.isHidden = hidesSidebar
			updateSidebarActivity()
		}
		right.isHidden = !split && target == nil
		backToList?.isHidden = split
		if displayed == target, detail != nil { return }
		if let chat = detail as? ChatPageController { saveDraft(from: chat) }
		clearDetail()
		guard !right.isHidden else { return }
		displayed = target
		let next: any UIKitCollectionControllable
		switch displayed {
		case .category(let category):
			let notifications = MessageNotificationTableViewController(tab: category, model: page.model,
																		coordinator: coordinator, split: true)
			notifications.backButton.isHidden = split
			notifications.backButton.addAction(UIAction { [weak self] _ in
				guard let self, !closed, !split, page.selection == .category(category) else { return }
				page.clearSelection()
			}, for: .touchUpInside)
			backToList = notifications.backButton
			next = notifications
		case let .chat(id, name, _):
			if pushedRoute == nil {
				right.addArrangedSubview(chatHeader(id: id, name: name))
			}
			next = ChatPageController(model: makeChat(id), coordinator: coordinator)
		case nil:
			var config = UIContentUnavailableConfiguration.empty()
			config.image = UIImage(systemName: "bubble.left.and.bubble.right")
			config.text = String(localized: "Select a conversation or notification")
			config.secondaryText = String(localized: "Choose a notification category or direct message from the sidebar.")
			config.background = .clear()
			right.addArrangedSubview(UIContentUnavailableView(configuration: config))
			return
		}
		detail = next
		addChild(next)
		configureDetail()
		next.applyHostEnvironment(environment)
		right.addArrangedSubview(next.view)
		next.didMove(toParent: self)
		if let chat = next as? ChatPageController { restoreDraft(in: chat) }
		sidebar.tableView.scrollsToTop = false
	}

	func saveDraft(from chat: ChatPageController) {
		guard !closed, let key = chat.draftIdentity, key.source == accountSource() else { return }
		drafts.store(chat.composer.draft, for: key.id, source: key.source)
	}

	func restoreDraft(in chat: ChatPageController) {
		guard !closed, let key = chat.draftIdentity, key.source == accountSource(),
			  let draft = drafts.take(for: key.id, source: key.source) else { return }
		chat.composer.restore(draft)
	}

	private func configureDetail() {
		guard let detail else { return }
		let scope = lifetime.capture()
		let context = linkContext?.joining(scope, presentsFeedback: false) ?? scope
		if let notifications = detail as? MessageNotificationTableViewController {
			notifications.linkContext = context
		} else if let chat = detail as? ChatPageController, case .chat(_, let name, let face) = displayed {
			chat.configure(face: face, navigationName: pushedRoute == nil ? nil : name, linkContext: context,
						   animateScroll: animateScroll, reduceTransparency: reduceTransparency)
		}
	}

	private func chatHeader(id: Int, name: String) -> UIView {
		let button = UIButton(type: .system)
		button.setTitle(name, for: .normal)
		button.setTitleColor(.label, for: .normal)
		button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
		button.titleLabel?.adjustsFontForContentSizeCategory = true
		button.titleLabel?.lineBreakMode = .byTruncatingTail
		button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		button.accessibilityLabel = String(format: String(localized: "Open %@'s profile"), name)
		button.addAction(UIAction { [weak self] _ in
			guard let self, !closed, page.selection?.talkerId == id else { return }
			coordinator.navigate(to: .userSpace(id))
		}, for: .touchUpInside)
		let back = UIButton(type: .system)
		back.setImage(NavigationButtonStyle.backImage, for: .normal)
		back.accessibilityLabel = String(localized: "Messages")
		back.isHidden = split
		back.addAction(UIAction { [weak self] _ in
			guard let self, !closed, !split, page.selection?.talkerId == id else { return }
			page.clearSelection()
		}, for: .touchUpInside)
		let header = UIView()
		let separator = UIView()
		separator.backgroundColor = AppDivider.subtle.color
		for item in [back, button, separator] {
			item.translatesAutoresizingMaskIntoConstraints = false
			header.addSubview(item)
		}
		let centerX = button.centerXAnchor.constraint(equalTo: header.centerXAnchor)
		centerX.priority = .defaultHigh
		NSLayoutConstraint.activate([
			back.leadingAnchor.constraint(equalTo: header.leadingAnchor),
			back.widthAnchor.constraint(equalToConstant: 44),
			back.topAnchor.constraint(equalTo: header.topAnchor),
			back.bottomAnchor.constraint(equalTo: header.bottomAnchor),
			centerX,
			button.leadingAnchor.constraint(greaterThanOrEqualTo: back.trailingAnchor),
			button.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -16),
			button.topAnchor.constraint(equalTo: header.topAnchor),
			button.bottomAnchor.constraint(equalTo: header.bottomAnchor),
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
			separator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
			separator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
			separator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
			AppDivider.constraint(for: separator),
		])
		backToList = back
		return header
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		guard !closed else { return }
		self.environment = environment
		loadViewIfNeeded()
		updateSidebarActivity()
		detail?.applyHostEnvironment(environment)
	}

	private func updateSidebarActivity() {
		var host = environment
		if sidebar.view.isHidden { host.isActive = false }
		sidebar.applyHostEnvironment(host)
	}

	private func clearDetail() {
		lifetime.invalidate()
		coordinator.contentLinks.cancel(lifetimeID: lifetime.id)
		backToList = nil
		detail?.willMove(toParent: nil)
		detail?.tearDown()
		for child in right.arrangedSubviews { child.removeFromSuperview() }
		detail?.removeFromParent()
		detail = nil
		displayed = nil
		sidebar.tableView.scrollsToTop = true
	}

	private func retireCenterScope() {
		guard let lifetime = centerLifetime else { return }
		centerLifetime = nil
		lifetime.deactivate()
		coordinator.contentLinks.cancel(lifetimeID: lifetime.id)
	}

	func tearDown() {
		guard !closed else { return }
		closed = true
		selectionBinder.stop()
		if pushedRoute != nil, let chat = detail as? ChatPageController {
			origin?.saveDraft(from: chat)
		}
		page.onSelectInPushedChat = nil
		retireCenterScope()
		notificationNavigation.tearDown()
		page.onOpenNotification = nil
		linkContext = nil
		guard isViewLoaded else { return }
		clearDetail()
		sidebar.willMove(toParent: nil)
		sidebar.tearDown()
		sidebar.view.removeFromSuperview()
		sidebar.removeFromParent()
	}
}

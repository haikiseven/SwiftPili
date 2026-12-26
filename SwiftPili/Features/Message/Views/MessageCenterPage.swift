import Observation
import UIKit

enum MessageSelection: Hashable {
	case category(MessageTab)
	case chat(talkerId: Int, name: String, face: String?)

	var talkerId: Int? {
		if case .chat(let talkerId, _, _) = self { talkerId } else { nil }
	}
}

// The compact navigation stack needs the same notification cache as the sidebar.
struct MessageNotificationRoute: Hashable {
	let id = UUID()
	let tab: MessageTab
	let model: MessageCenterViewModel

	static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
	func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor
@Observable
final class MessageCenterPage {
	let model: MessageCenterViewModel
	private(set) var selection: MessageSelection?
	@ObservationIgnored var onOpenNotification: ((MessageNotificationRoute) -> Void)?
	@ObservationIgnored var onSelectInPushedChat: ((MessageSelection) -> Void)?

	init(model: MessageCenterViewModel = MessageCenterViewModel(), selection: MessageSelection? = nil) {
		self.model = model
		self.selection = selection
	}

	func clearSelection() {
		selection = nil
	}

	func select(_ item: MessageSelection, split: Bool, coordinator: AppCoordinator) {
		if split {
			if let onSelectInPushedChat {
				onSelectInPushedChat(item)
				return
			}
			selection = item
			return
		}
		switch item {
		case .category(let tab): onOpenNotification?(.init(tab: tab, model: model))
		case .chat(let id, let name, let face):
			coordinator.navigate(to: .chat(talkerId: id, name: name, face: face))
		}
	}

	static func usesSplit(in controller: UIViewController, supportsPadSplit: Bool) -> Bool {
		usesSplit(in: controller, supportsPadSplit: supportsPadSplit, division: controller.view.activeVerticalDivision)
	}

	static func usesSplit(in controller: UIViewController, supportsPadSplit: Bool, division: CGRect?) -> Bool {
		let safe = controller.view.safeAreaLayoutGuide.layoutFrame
		if let division {
			return DetailSplitPolicy.panes(in: safe, division: division, rtl: false) != nil
		}
		if controller.traitCollection.userInterfaceIdiom == .pad {
			return supportsPadSplit && PadColumnLayout.allowsColumns(
				in: safe.size, traits: controller.traitCollection,
				minimumWidth: DetailSplitPolicy.companionMinimumWidth + DetailSplitPolicy.primaryMinimumWidth
			)
		}
		return DetailSplitPolicy.usesSplit(
			isRegularWidth: controller.traitCollection.horizontalSizeClass == .regular
				&& controller.traitCollection.verticalSizeClass != .compact,
			supportsPadSplit: supportsPadSplit,
			containerSize: safe.size
		)
	}

	static func sidebarWidth(for containerWidth: CGFloat) -> CGFloat {
		guard containerWidth.isFinite, containerWidth > 0 else { return 352 }
		return min(max((containerWidth * 0.30).rounded(), 340), 360)
	}
}

@MainActor
final class MessageCenterPageNavigation {
	private weak var destination: MessageCenterPageDetail?
	private var environment = UIKitHostEnvironment()
	private var parent: ContentLinkContext?
	private var reducesMotion = false

	func update(_ environment: UIKitHostEnvironment, parent: ContentLinkContext?, reducesMotion: Bool) {
		self.environment = environment
		self.parent = parent
		self.reducesMotion = reducesMotion
		destination?.update(environment, context: parent, reducesMotion: reducesMotion)
	}

	func open(_ route: MessageNotificationRoute, from source: UIViewController, coordinator: AppCoordinator) {
		guard let owner = source.libraryNavigationOwner, let nav = owner.navigationController,
			  nav.topViewController === owner, nav.transitionCoordinator == nil else { return }
		let detail = MessageCenterPageDetail(route: route, coordinator: coordinator)
		detail.center = source as? MessageCenterController
		destination = detail
		detail.update(environment, context: parent, reducesMotion: reducesMotion)
		nav.pushViewController(detail, animated: nav.viewIfLoaded?.window != nil)
	}

	func tearDown() {
		guard let detail = destination else { return }
		destination = nil
		detail.retire()
		if let nav = detail.navigationController, nav.viewControllers.contains(where: { $0 === detail }) {
			nav.setViewControllers(nav.viewControllers.filter { $0 !== detail }, animated: false)
		}
	}
}

private final class MessageCenterPageDetail: UIViewController {
	weak var center: MessageCenterController?
	private let notifications: MessageNotificationTableViewController
	private let links: ContentLinkController
	private let lifetime = ContentLinkLifetime()
	private let feedback = ContentLinkFeedbackController()
	private let feedbackBinder = ObservationBinder<Void>()
	private var parentContext: ContentLinkContext?
	private var reducesMotion = false

	init(route: MessageNotificationRoute, coordinator: AppCoordinator) {
		notifications = MessageNotificationTableViewController(tab: route.tab, model: route.model,
															  coordinator: coordinator, split: false)
		links = coordinator.contentLinks
		super.init(nibName: nil, bundle: nil)
		title = route.tab.localizedTitle
		navigationItem.largeTitleDisplayMode = .never
		notifications.onExpand = { [weak self] in self?.returnToCenter() }
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		for child in [notifications, feedback] as [UIViewController] {
			addChild(child)
			child.view.frame = view.bounds
			child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.addSubview(child.view)
			child.didMove(toParent: self)
		}
		observeFeedback()
	}

	func update(_ environment: UIKitHostEnvironment, context: ContentLinkContext?, reducesMotion: Bool) {
		guard !notifications.isTornDown else { return }
		parentContext = context
		self.reducesMotion = reducesMotion
		updateLinks()
		notifications.applyHostEnvironment(environment)
		if isViewLoaded { updateFeedback() }
	}

	private func updateLinks() {
		// The center's own scope disappears on push. Join its parent instead.
		let scope = lifetime.capture()
		notifications.linkContext = parentContext?.joining(scope, presentsFeedback: true) ?? scope
	}

	private func updateFeedback() {
		feedback.update(ContentLinkFeedback(controller: links, scopeID: lifetime.id,
											bottomPadding: 0, reducesMotion: reducesMotion))
	}

	private func observeFeedback() {
		feedbackBinder.start(initiallySuspended: feedbackBinder.isSuspended, derive: { [weak self] in
			guard let self, !self.notifications.isTornDown else { return }
			_ = self.links.presentation
		}, apply: { [weak self] _, _ in
			guard let self, !self.notifications.isTornDown else { return }
			self.updateFeedback()
		})
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !notifications.isTornDown else { return }
		if feedbackBinder.isSuspended { feedbackBinder.resume(forceApply: true) }
		lifetime.activate()
		updateLinks()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		feedbackBinder.suspend()
		lifetime.deactivate()
		links.cancel(lifetimeID: lifetime.id)
	}

	private func returnToCenter() {
		guard !notifications.isTornDown, let nav = navigationController,
			  nav.topViewController === self else { return }
		if let transition = nav.transitionCoordinator,
		   transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
			   Task { @MainActor [weak self] in self?.returnToCenter() }
		   }) { return }
		center?.expandNotification(notifications.category, from: notifications)
		nav.popViewController(animated: nav.viewIfLoaded?.window != nil)
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		if parent == nil { retire() }
	}

	func retire() {
		guard !notifications.isTornDown else { return }
		feedbackBinder.stop()
		lifetime.deactivate()
		links.cancel(lifetimeID: lifetime.id)
		feedback.update(nil)
		notifications.tearDown()
	}
}

struct MessageSidebarSnapshot {
	enum SessionsState: Equatable {
		case signedOut, loading, error(String), empty, loaded
	}

	let categories: [UIKitMessageCategoryRowModel]
	let sessions: [UIKitMessageSessionRowModel]
	let state: SessionsState

	@MainActor
	init(model: MessageCenterViewModel, selection: MessageSelection?, signedIn: Bool) {
		let unread = signedIn ? model.unread : nil
		categories = MessageTab.allCases.map { tab in
			let count: Int? = switch tab {
			case .reply: unread?.reply
			case .at: unread?.at
			case .like: unread?.like
			case .system: unread?.sysMsg
			}
			return UIKitMessageCategoryRowModel(
				tab: tab, title: tab.localizedTitle, icon: tab.icon, tint: tab.uiTint,
				unreadCount: count ?? 0, isSelected: selection == .category(tab)
			)
		}
		guard signedIn else {
			sessions = []
			state = .signedOut
			return
		}
		sessions = model.chatSessions.map { session in
			let resolved = model.sessionUsers[session.talkerId]
			let name = session.accountInfo?.name ?? resolved?.name ?? session.groupName
			let timestamp = session.lastMsg?.timestamp ?? session.sessionTs
			return UIKitMessageSessionRowModel(
				talkerID: session.talkerId,
				displayName: name ?? String(localized: "User \(session.talkerId)"),
				face: session.accountInfo?.face ?? resolved?.face ?? session.groupCover,
				timeText: timestamp.map { FormatUtils.timeAgo(from: $0 > 4_000_000_000 ? $0 / 1_000_000 : $0) },
				previewText: session.lastMsg?.displayContent ?? "",
				unreadCount: model.unreadCenter.unreadCount(for: session),
				isSelected: selection?.talkerId == session.talkerId,
				isClickable: (session.sessionType ?? 1) == 1
			)
		}
		if let error = model.sessionLoadError {
			state = .error(error)
		} else if sessions.isEmpty {
			state = model.sessionsLoaded ? .empty : .loading
		} else {
			state = .loaded
		}
	}
}

enum MessageTab: String, CaseIterable {
	case reply = "Replies"
	case at = "Mentions"
	case like = "Likes"
	case system = "System"

	var localizedTitle: String { String(localized: String.LocalizationValue(rawValue)) }

	var icon: String {
		switch self {
		case .reply: "arrowshape.turn.up.left.fill"
		case .at: "at"
		case .like: ContentActionKind.like.symbol(active: true)
		case .system: "bell.fill"
		}
	}

	var uiTint: UIColor {
		switch self {
		case .reply: .systemBlue
		case .at: .systemOrange
		case .like: .systemPink
		case .system: .systemPurple
		}
	}

	var emptyState: (title: String, icon: String) {
		switch self {
		case .reply: (String(localized: "No Replies"), "arrowshape.turn.up.left")
		case .at: (String(localized: "No Mentions"), "at")
		case .like: (String(localized: "No Likes"), ContentActionKind.like.symbol())
		case .system: (String(localized: "No Notifications"), "bell.slash")
		}
	}

	@MainActor
	func snapshot(_ model: MessageCenterViewModel) -> MessageNotificationSnapshot {
		switch self {
		case .reply: model.replyPage.mapRows { .reply($0) }
		case .at: model.atPage.mapRows { .mention($0) }
		case .like: model.likePage.mapRows { .like($0) }
		case .system: model.systemPage.mapRows { .system($0) }
		}
	}

	enum Request {
		case initial, refresh, more, retry(MessageCenterViewModel.PageFailure)
	}

	@MainActor
	func perform(_ request: Request, on model: MessageCenterViewModel) async {
		switch (self, request) {
		case (.reply, .initial): await model.loadReplies()
		case (.reply, .refresh): await model.refreshReplies()
		case (.reply, .more): await model.loadMoreReplies()
		case (.reply, .retry(let failure)): await model.retryReplies(failure)
		case (.at, .initial): await model.loadAt()
		case (.at, .refresh): await model.refreshAt()
		case (.at, .more): await model.loadMoreAt()
		case (.at, .retry(let failure)): await model.retryAt(failure)
		case (.like, .initial): await model.loadLikes()
		case (.like, .refresh): await model.refreshLikes()
		case (.like, .more): await model.loadMoreLikes()
		case (.like, .retry(let failure)): await model.retryLikes(failure)
		case (.system, .initial): await model.loadSystem()
		case (.system, .refresh): await model.refreshSystem()
		case (.system, .more): await model.loadMoreSystem()
		case (.system, .retry(let failure)): await model.retrySystem(failure)
		}
	}
}

typealias MessageNotificationSnapshot = MessageCenterViewModel.PageSnapshot<UIKitMessageNotificationRowModel>

enum MessageNotificationFeedback: Equatable {
	case signedOut, loading, failed(String?), empty
	case content(loadingMore: Bool, failure: String?, hasMore: Bool)
}

extension MessageCenterViewModel.PageSnapshot where Item == UIKitMessageNotificationRowModel {
	var feedback: MessageNotificationFeedback {
		if !items.isEmpty {
			return .content(loadingMore: isLoading && !isRefreshing, failure: failure?.message,
							hasMore: hasMore && !isRefreshing)
		}
		if isLoading || !attempted { return .loading }
		if failure != nil || !loaded { return .failed(failure?.message) }
		return .empty
	}
}

@MainActor
private extension UIKitMessageNotificationRowModel {
	static func makeSource(title: String?, fallback: String? = nil, business: String?, image: String?) -> Source? {
		let primary = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let secondary = fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let resolvedTitle = !primary.isEmpty ? primary : secondary
		let cleanImage = image?.trimmingCharacters(in: .whitespacesAndNewlines)
		let validImage = (cleanImage?.isEmpty == false) ? cleanImage : nil
		let cleanBusiness = business?.trimmingCharacters(in: .whitespacesAndNewlines)
		let validBusiness = (cleanBusiness?.isEmpty == false) ? cleanBusiness : nil
		guard !resolvedTitle.isEmpty || validImage != nil else { return nil }
		return Source(
			title: resolvedTitle.isEmpty ? (validBusiness ?? String(localized: "View Details")) : resolvedTitle,
			badge: validBusiness,
			imageURL: validImage
		)
	}

	static func reply(_ item: ReplyMessageResult.ReplyMsgItem) -> Self {
		let message = item.item
		let quote = message?.targetReplyContent?.trimmingCharacters(in: .whitespacesAndNewlines)
		let source = makeSource(title: message?.title, fallback: message?.desc,
								business: message?.business, image: message?.image)
		return comment(
			id: item.id, user: item.user, time: item.replyTime,
			body: message?.sourceContent ?? String(localized: "replied to you"),
			quote: quote?.isEmpty == false ? quote : nil,
			source: source,
			payload: MessageCommentAnchorPayload(
				uri: message?.uri, nativeURI: message?.nativeUri, subjectID: message?.subjectId,
				rootID: message?.rootId, sourceID: message?.sourceId, targetID: message?.targetId,
				businessID: message?.businessId, business: message?.business, source: "reply"
			)
		)
	}

	static func mention(_ item: AtMessageResult.AtMsgItem) -> Self {
		let message = item.item
		let source = makeSource(title: message?.title, business: message?.business, image: message?.image)
		return comment(
			id: item.id, user: item.user, time: item.atTime,
			body: message?.sourceContent ?? String(localized: "mentioned you"),
			quote: nil,
			source: source,
			payload: MessageCommentAnchorPayload(
				uri: message?.uri, nativeURI: message?.nativeUri, subjectID: message?.subjectId,
				rootID: message?.rootId, sourceID: message?.sourceId, targetID: message?.targetId,
				businessID: message?.businessId, business: message?.business, source: "mention"
			)
		)
	}

	static func comment(id: Int, user: MsgUser?, time: Int?, body: String, quote: String?,
						source: Source?, payload: MessageCommentAnchorPayload) -> Self {
		Self(id: String(id), avatarURL: user?.avatarURL, hasAvatarSlot: true, avatarUID: user?.mid,
			 title: user?.displayName ?? "", timeText: time.map { FormatUtils.timeAgo(from: $0) },
			 bodyText: body, bodyIsSecondary: false, bodyLineLimit: 3,
			 quoteText: quote, source: source, actionLabel: nil, destination: .comment(payload))
	}

	static func like(_ item: LikeMessageResult.LikeMsgItem) -> Self {
		let first = item.users?.first
		let names = (item.users ?? []).prefix(3).map(\.displayName)
		let extra = (item.counts ?? 0) - names.count
		let business = item.item?.business ?? String(localized: "content")
		let title = item.item?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let desc = item.item?.desc?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let quote: String? = (!desc.isEmpty && !title.isEmpty && desc != title) ? desc : nil
		let source = makeSource(title: item.item?.title, fallback: quote == nil ? item.item?.desc : nil,
								business: item.item?.business, image: item.item?.image)
		return Self(
			id: String(item.id), avatarURL: first?.avatarURL, hasAvatarSlot: true, avatarUID: first?.mid,
			title: names.joined(separator: ", ") + (extra > 0 ? " +\(extra)" : ""),
			timeText: item.likeTime.map { FormatUtils.timeAgo(from: $0) },
			bodyText: String(localized: "liked your \(business)"), bodyIsSecondary: true, bodyLineLimit: 2,
			quoteText: quote, source: source, actionLabel: nil,
			destination: .comment(MessageCommentAnchorPayload(
				uri: item.item?.uri, nativeURI: item.item?.nativeUri, business: item.item?.business, source: "like"
			))
		)
	}

	static func system(_ item: SystemNotifyResult.SystemNotifyItem) -> Self {
		let url = item.actionURL
		return Self(
			id: String(item.id), avatarURL: item.avatarURL, hasAvatarSlot: item.avatarURL != nil, avatarUID: nil,
			fallbackIcon: "bell.fill", fallbackTint: .secondaryLabel,
			title: item.displayTitle, timeText: item.timestampText,
			bodyText: item.displayContent.isEmpty ? nil : item.displayContent,
			bodyIsSecondary: true, bodyLineLimit: 6, quoteText: nil, source: nil,
			actionLabel: url == nil ? nil : (item.linkLabel ?? String(localized: "View Details")),
			isSystemCard: true,
			destination: url.map(MessageNotificationDestination.link)
		)
	}
}

private extension MessageCenterViewModel.PageSnapshot {
	@MainActor
	func mapRows(_ transform: (Item) -> UIKitMessageNotificationRowModel) -> MessageNotificationSnapshot {
		MessageNotificationSnapshot(
			items: items.map(transform), isLoading: isLoading, isRefreshing: isRefreshing,
			attempted: attempted, loaded: loaded, hasMore: hasMore, failure: failure
		)
	}
}

enum MessageNotificationDestination: Equatable {
	case comment(MessageCommentAnchorPayload)
	case link(URL)

	@MainActor
	func open(coordinator: AppCoordinator, context: ContentLinkContext?) {
		guard context?.isCurrent() != false else { return }
		switch self {
		case .link(let url):
			coordinator.handle(url: url, context: context)
		case .comment(let payload):
			coordinator.contentLinks.cancel()
			if let anchor = payload.commentAnchor {
				coordinator.navigate(to: anchor)
				return
			}
			let candidates = [payload.nativeURI, payload.uri].compactMap { value -> URL? in
				guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
				let normalized = raw.hasPrefix("//") ? "https:" + raw : raw
				return URL(string: normalized) ?? URL(string: normalized, encodingInvalidCharacters: true)
			}
			let target = candidates.first { BiliURLParser.parse($0) != nil }
				?? candidates.first { BiliLinkHostPolicy.isSupportedScheme($0.scheme) }
				?? candidates.first
			if let target { coordinator.handle(url: target, context: context) }
		}
	}
}

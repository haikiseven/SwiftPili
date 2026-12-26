import Observation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor
func activeMessageTestScene(needsKeyWindow: Bool = false) async throws -> UIWindowScene {
	func activeScene() -> UIWindowScene? {
		UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive && (!needsKeyWindow || $0.keyWindow?.rootViewController != nil) }
	}
	let deadline = ContinuousClock.now + .seconds(3)
	while activeScene() == nil && ContinuousClock.now < deadline {
		try await Task.sleep(for: .milliseconds(10))
	}
	return try #require(activeScene(), "Message requests and input require a foreground scene")
}

@MainActor
@Suite("Native message center pages", .serialized)
struct MessageCenterPageTests {
	@Test func sidebarMessagesShareOuterFeedbackAndRetireOnlyCenterScope() throws {
		let outer = ContentLinkLifetime()
		let parent = ContentLinkLifetime()
		var environment = AppServiceEnvironment()
		environment.contentLinkContext = outer.capture()
		let input = NativeRouteInput(destination: .messages(parent: parent.capture()),
									 coordinator: AppCoordinator(playbackHookProvider: { nil }),
									 environment: environment, motion: .current, bottomInset: 0,
									 scrollTick: 0, covers: CoverPresentationStore.shared.presentation,
									 nativeDismiss: {})
		let page = input.makePage()
		page.apply(input, initial: true)
		let host = try #require(page.controller as? MessageCenterController)
		let context = try #require(host.linkContext)
		#expect(context.presentationID == outer.id)
		#expect(context.lifetimeIDs.contains(outer.id))
		#expect(!context.lifetimeIDs.contains(parent.id))
		#expect(context.lifetimeIDs.count == 2)
		page.apply(input, initial: false)
		#expect(host.linkContext?.stateKey == context.stateKey)
		#expect(context.isCurrent())
		page.detach()
		#expect(!context.isCurrent())
		#expect(environment.contentLinkContext?.isCurrent() == true)
	}

	@Test func messagesWithoutNativeDismissKeepEnvironmentScope() throws {
		let outer = ContentLinkLifetime()
		var environment = AppServiceEnvironment()
		let context = outer.capture()
		environment.contentLinkContext = context
		let input = NativeRouteInput(destination: .messages(parent: nil),
									 coordinator: AppCoordinator(playbackHookProvider: { nil }),
									 environment: environment, motion: .current, bottomInset: 0,
									 scrollTick: 0, covers: CoverPresentationStore.shared.presentation)
		let page = input.makePage()
		page.apply(input, initial: true)
		let host = try #require(page.controller as? MessageCenterController)
		#expect(host.linkContext?.stateKey == context.stateKey)
		page.detach()
		#expect(context.isCurrent())
	}

	@Test func nativeMessagesPageForwardsEnvironmentAndDetachesIdempotently() throws {
		let input = NativeRouteInput(destination: .messages(parent: nil),
									 coordinator: AppCoordinator(playbackHookProvider: { nil }),
									 environment: .init(), motion: .current, bottomInset: 34,
									 scrollTick: 0, covers: CoverPresentationStore.shared.presentation)
		let page = input.makePage()
		page.apply(input, initial: true)
		let host = try #require(page.controller as? MessageCenterController)
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		#expect(sidebar.additionalSafeAreaInsets.bottom == 34)
		#expect(!sidebar.isRequesting)

		page.detach()
		#expect(sidebar.isTornDown)
		page.detach()
		#expect(host.children.isEmpty)
	}

	@Test func sceneActivityRespectsTabSelection() throws {
		let page = MessageTablePageController(model: MessageCenterViewModel(), coordinator: AppCoordinator())
		defer { page.tearDown() }
		page.applyHostEnvironment(.init())
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		let activity = try #require(page.view.subviews.compactMap { $0 as? MessageSceneActivity }.first)
		#expect(page.canRequest)
		activity.setActive(false)
		page.applyHostEnvironment(.init())
		#expect(!page.canRequest)
		page.applyHostEnvironment(.init(isTabSelected: false))
		activity.setActive(true)
		#expect(!page.canRequest)
		page.applyHostEnvironment(.init())
		#expect(page.canRequest)
	}

	private final class WindowRoot: UIViewController {
		var onAppear: (() -> Void)?

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			let completion = onAppear
			onAppear = nil
			completion?()
		}
	}

	private func mount(_ page: any UIKitCollectionControllable, width: CGFloat = 390, height: CGFloat = 720) async throws -> DivisionTrackingWindow {
		let scene = try await activeMessageTestScene()
		let window = DivisionTrackingWindow(windowScene: scene)
		let root = WindowRoot()
		window.rootViewController = root
		// Keep child transitions outside the window's initial appearance forwarding.
		await withCheckedContinuation { continuation in
			root.onAppear = { continuation.resume() }
			window.isHidden = false
		}
		root.addChild(page)
		page.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
		page.beginAppearanceTransition(true, animated: false)
		root.view.addSubview(page.view)
		page.didMove(toParent: root)
		page.view.setNeedsLayout()
		page.view.layoutIfNeeded()
		page.endAppearanceTransition()
		guard page.view.window === window else {
			unmount(page, from: window)
			throw TestMountError.detached
		}
		return window
	}

	private enum TestMountError: Error { case detached }

	private func unmount(_ page: any UIKitCollectionControllable, from window: UIWindow) {
		guard let root = window.rootViewController, page.parent === root else { return }
		page.willMove(toParent: nil)
		page.beginAppearanceTransition(false, animated: false)
		page.view.removeFromSuperview()
		page.endAppearanceTransition()
		page.removeFromParent()
		page.tearDown()
		window.isHidden = true
		window.rootViewController = nil
	}

	private func resize(_ page: UIViewController, width: CGFloat, height: CGFloat) {
		page.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
		page.view.setNeedsLayout()
		page.view.layoutIfNeeded()
	}

	@Test("Split selection keeps the sidebar and retires the previous detail and its links")
	func splitLifetime() async throws {
		let state = MessageCenterPage()
		let coordinator = AppCoordinator()
		// Synthetic iPad sizes must not inherit the simulator window's physical hinge.
		let host = MessageCenterController(page: state, coordinator: coordinator, supportsPadSplit: true,
										   displayDivision: { _ in nil }) {
			ChatViewModel(talkerId: $0)
		}
		host.traitOverrides.horizontalSizeClass = .regular
		host.applyHostEnvironment(.init(isActive: false))
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		let lifetime = ContentLinkLifetime()
		host.configure(context: lifetime.capture(), animateScroll: false, reduceTransparency: true) { _ in
			Issue.record("Split selection must not push a compact destination")
		}
		state.select(.category(.reply), split: true, coordinator: coordinator)
		let window = try await mount(host, width: 1024)
		defer { unmount(host, from: window) }
		let replies = try #require(host.children.last as? MessageNotificationTableViewController)
		let context = try #require(replies.linkContext)
		#expect(context.isCurrent())
		#expect(sidebar.tableView.window === window && replies.tableView.window === window)
		#expect(!sidebar.isRequesting && !replies.isRequesting)
		#expect(sidebar.view.bounds.width == 340)
		#expect(!sidebar.tableView.scrollsToTop)
		host.additionalSafeAreaInsets = .init(top: 0, left: 48, bottom: 0, right: 12)
		resize(host, width: 1024, height: 720)
		let safe = host.view.safeAreaLayoutGuide.layoutFrame
		#expect(sidebar.view.convert(sidebar.view.bounds, to: host.view).minX == safe.minX)
		#expect(replies.view.convert(replies.view.bounds, to: host.view).maxX == safe.maxX)
		host.additionalSafeAreaInsets = .zero
		resize(host, width: 1280, height: 800)
		let usable = host.view.safeAreaLayoutGuide.layoutFrame.width
		#expect(sidebar.view.bounds.width == min(360, max(340, (usable * 0.30).rounded())))
		#expect(MessageCenterPage.sidebarWidth(for: 1280) == 360)
		#expect(host.children.last === replies && context.isCurrent())
		state.select(.chat(talkerId: 42, name: "UP", face: nil), split: true, coordinator: coordinator)
		for _ in 0..<100 where replies.parent != nil { await Task.yield() }
		#expect(replies.parent == nil && replies.isTornDown)
		#expect(!context.isCurrent() && lifetime.capture().isCurrent())
		let chat = try #require(host.children.last as? ChatPageController)
		resize(host, width: 1150, height: 720)
		#expect(host.children.last === chat)
		resize(host, width: 820, height: 1024)
		#expect(chat.parent === host && sidebar.view.isHidden == (host.traitCollection.userInterfaceIdiom != .pad))
		resize(host, width: 720, height: 1024)
		#expect(host.children.last === chat && sidebar.view.isHidden)
		#expect(!sidebar.tableView.scrollsToTop)
		host.traitOverrides.horizontalSizeClass = .compact
		resize(host, width: 1024, height: 720)
		#expect(host.children.last === chat && chat.view.bounds.width == host.view.safeAreaLayoutGuide.layoutFrame.width)
		host.traitOverrides.horizontalSizeClass = .regular
		resize(host, width: 1024, height: 720)
		#expect(host.children.last === chat && !sidebar.view.isHidden)
		unmount(host, from: window)
		#expect(host.children.isEmpty && sidebar.isTornDown)
	}

	@Test func fixedSizeFoldKeepsNotificationDetailAndCompactBack() async throws {
		let state = MessageCenterPage(selection: .category(.reply))
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		@MainActor final class FoldState { var division: CGRect? }
		let fold = FoldState()
		let host = MessageCenterController(page: state, coordinator: coordinator,
										   displayDivision: { _ in fold.division }) { ChatViewModel(talkerId: $0) }
		host.traitOverrides.horizontalSizeClass = .compact
		host.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(host, width: 960, height: 720)
		defer { unmount(host, from: window) }
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		let replies = try #require(host.children.last as? MessageNotificationTableViewController)
		let size = host.view.bounds.size
		#expect(sidebar.view.isHidden && !replies.backButton.isHidden)
		for folded in [true, false] {
			fold.division = folded ? CGRect(x: 470, y: 0, width: 20, height: 720) : nil
			window.publishDivisionChange(fold.division)
			window.updateTraitsIfNeeded()
			host.view.updateTraitsIfNeeded()
			window.layoutIfNeeded()
			#expect(host.view.bounds.size == size)
			#expect(host.children.last === replies && !replies.isTornDown)
			#expect(sidebar.view.isHidden == !folded && replies.backButton.isHidden == folded)
			#expect(state.selection == .category(.reply))
		}
		replies.backButton.sendActions(for: .touchUpInside)
		for _ in 0..<100 where replies.parent != nil { await Task.yield() }
		#expect(state.selection == nil && !sidebar.view.isHidden && replies.isTornDown)
	}

	@Test func expandedCompactNotificationSelectsItsCategoryInOriginalCenter() throws {
		let state = MessageCenterPage()
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let center = MessageCenterController(page: state, coordinator: coordinator,
											 displayDivision: { _ in nil }) { ChatViewModel(talkerId: $0) }
		defer { center.tearDown() }
		center.applyHostEnvironment(.init(isActive: false))
		let nav = UINavigationController(rootViewController: center)
		nav.loadViewIfNeeded()
		let navigation = center.notificationNavigation
		navigation.update(.init(isActive: false), parent: nil, reducesMotion: true)
		navigation.open(.init(tab: .at, model: state.model), from: center, coordinator: coordinator)
		let compact = try #require(nav.topViewController)
		compact.loadViewIfNeeded()
		let table = try #require(compact.children.first as? MessageNotificationTableViewController)
		#expect(state.selection == nil)
		table.onExpand?()
		#expect(nav.topViewController === center && table.isTornDown)
		#expect(state.selection == .category(.at))
		let mentions = try #require(center.children.last as? MessageNotificationTableViewController)
		#expect(mentions.category == .at && mentions.model === state.model)
	}

	@Test func padConversationLayout() async throws {
		let state = MessageCenterPage()
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let host = MessageCenterController(page: state, coordinator: coordinator, supportsPadSplit: true, displayDivision: { _ in nil }) {
			ChatViewModel(talkerId: $0)
		}
		host.traitOverrides.userInterfaceIdiom = .pad
		host.traitOverrides.horizontalSizeClass = .regular
		host.traitOverrides.verticalSizeClass = .regular
		host.applyHostEnvironment(.init(isActive: false))
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 834))
		window.rootViewController = host
		window.makeKeyAndVisible()
		host.view.frame = window.bounds
		host.view.layoutIfNeeded()
		defer {
			host.tearDown()
			window.isHidden = true
			window.rootViewController = nil
		}
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		state.select(.chat(talkerId: 42, name: "沿途放映室", face: nil), split: true, coordinator: coordinator)
		for _ in 0..<100 where host.children.count == 1 { await Task.yield() }
		let chat = try #require(host.children.last as? ChatPageController)
		#expect(!sidebar.view.isHidden && coordinator.stack(for: coordinator.selectedTab).isEmpty)
		let bar = chat.composer
		bar.isAuthenticated = true
		chat.view.subviews.compactMap { $0 as? UIContentUnavailableView }.first?.isHidden = true
		let lines = ["看完了！海边那段是在哪拍的？", "在镰仓，江之电沿线。", "傍晚去的话，光线会柔和很多。", "那我周末也去看看，谢谢！", "记得带个长焦，能拍到电车和海。"]
		let rows = lines.enumerated().map { index, text -> ChatViewModel.DisplayRow in
			let message = SessionMsgsResult.ChatMessage(
				senderUid: index % 3 == 0 ? 1 : 2, receiverId: 1, msgType: 1, content: "{\"content\":\"\(text)\"}",
				msgSeqno: index + 1, timestamp: 1_700_000_000 + index * 140, msgKey: index + 1, msgStatus: 0
			)
			return .init(message: message, previousTimestamp: index == 0 ? nil : 1_700_000_000 + (index - 1) * 140)
		}
		chat.list.update(rows: rows, rowsRevision: 1, talkerID: 2, face: nil, myUID: 1, bubbleMaxWidth: 420,
					isRegularWidth: true, hasMore: false, isLoadingOlder: false, isReading: false, loadedOnce: true,
					historyFailure: nil, scrollTargetID: nil, animateScroll: false, onLoadOlder: {}, onRetryHistory: {},
					onOpenUser: { _ in }, onOpenURL: { _ in }, onPreviewImage: { _ in }, onRecall: { _ in })
		for width: CGFloat in [1194, 834, 507] {
			let height: CGFloat = width == 834 ? 1194 : 834
			window.frame = CGRect(x: 0, y: 0, width: width, height: height)
			resize(host, width: width, height: height)
			host.view.layoutIfNeeded()
			#expect(sidebar.view.isHidden == (width == 507))
			let format = UIGraphicsImageRendererFormat()
			format.scale = 0.7
			let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).pngData {
				host.view.layer.render(in: $0.cgContext)
			}
			Attachment.record(image, named: "Chat-\(Int(width)).png")
		}
	}

	@Test func splitChatKeepsOneEditorAndOneDeliveryAcrossSizeChanges() async throws {
		let state = MessageCenterPage()
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let host = MessageCenterController(page: state, coordinator: coordinator, displayDivision: { _ in nil }) {
			ChatViewModel(talkerId: $0)
		}
		host.traitOverrides.horizontalSizeClass = .regular
		host.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(host, width: 1024)
		defer { unmount(host, from: window) }
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		state.select(.chat(talkerId: 42, name: "Ada", face: nil), split: true, coordinator: coordinator)
		for _ in 0..<100 where host.children.count == 1 { await Task.yield() }
		let chat = try #require(host.children.last as? ChatPageController)
		#expect(!sidebar.view.isHidden && coordinator.stack(for: coordinator.selectedTab).isEmpty)
		let bar = chat.composer
		bar.isAuthenticated = true
		bar.editor.text = "hello"
		let selection = NSRange(location: 1, length: 2)
		bar.editor.selectedRange = selection
		resize(host, width: 390, height: 720)
		#expect(sidebar.view.isHidden && host.children.last === chat)
		resize(host, width: 1024, height: 720)
		#expect(!sidebar.view.isHidden && host.children.last === chat)
		#expect(bar.editor.selectedRange == selection && bar.editor.text == "hello")
		var messages: [String] = []
		bar.sendMessage = { messages.append($0) }
		bar.sendImage = { _, _, _ in Issue.record("Unexpected image") }
		let task = try #require(bar.send())
		resize(host, width: 390, height: 720)
		#expect(host.children.last === chat && sidebar.view.isHidden)
		#expect(bar.send() == nil)
		await task.value
		#expect(messages == ["hello"] && bar.editor.text.isEmpty)
		state.clearSelection()
		for _ in 0..<100 where chat.parent != nil { await Task.yield() }
		#expect(chat.parent == nil && !sidebar.view.isHidden && sidebar.tableView.scrollsToTop)
		state.select(.chat(talkerId: 42, name: "Ada", face: nil), split: false, coordinator: coordinator)
		#expect(coordinator.stack(for: coordinator.selectedTab).last == .chat(talkerId: 42, name: "Ada", face: nil))
	}

	@MainActor @Observable fileprivate final class TestAccount {
		var source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
	}

	@Test func changedAccountRetiresPushedEditorAndSelection() async throws {
		let app = AppCoordinator(playbackHookProvider: { nil })
		let account = TestAccount()
		let center = MessageCenterController(coordinator: app, displayDivision: { _ in nil },
											 accountSource: { account.source }) {
			ChatViewModel(talkerId: $0, source: account.source)
		}
		let pushed = center.pushedChat(id: 32, name: "Ada", face: nil)
		defer {
			pushed.tearDown()
			center.tearDown()
		}
		pushed.title = "Ada"
		pushed.applyHostEnvironment(.init(isActive: false))
		let sidebar = try #require(pushed.children.first as? MessageSidebarTableViewController)
		sidebar.model.sessions = try decode([SessionListResult.SessionItem].self, #"[{"talker_id":32,"system_msg_type":0}]"#)
		let chat = try #require(pushed.children.last as? ChatPageController)
		chat.composer.editor.text = "private"
		account.source = ChatAccountSource(session: UUID(), revision: 2, mid: "8", isLoggedIn: true)
		for _ in 0..<100 where chat.parent != nil { await Task.yield() }
		#expect(chat.parent == nil && chat.composer.editor.text.isEmpty)
		#expect(sidebar.model.chatSessions.isEmpty)
		#expect(pushed.title == String(localized: "Messages"))
	}

	@Test func pushedConversationExpandsInPlaceAndReplacesOnlyItsOwnRoute() throws {
		let app = AppCoordinator(playbackHookProvider: { nil })
		let active = Route.chat(talkerId: 42, name: "Ada", face: nil)
		let next = Route.chat(talkerId: 53, name: "Lin", face: nil)
		app.navigate(to: .messages)
		app.navigate(to: active)
		let center = MessageCenterController(coordinator: app, displayDivision: { _ in nil }) {
			ChatViewModel(talkerId: $0)
		}
		let root = NativeRoutePage(center) { _, _ in }
		defer { root.detach() }
		center.applyHostEnvironment(.init(isActive: false))
		let input = NativeRouteInput(destination: .chat(42, "Ada", nil), coordinator: app, environment: .init(),
									 motion: .current, bottomInset: 0, scrollTick: 0,
									 covers: CoverPresentationStore.shared.presentation)
		let routed = input.makePage(after: root)
		defer { routed.detach() }
		let host = try #require(routed.controller as? MessageCenterController)
		let nav = UINavigationController(rootViewController: center)
		nav.loadViewIfNeeded()
		nav.pushViewController(host, animated: false)
		host.traitOverrides.horizontalSizeClass = .regular
		routed.apply(input, initial: true)
		host.applyHostEnvironment(.init(isActive: false))
		resize(host, width: 390, height: 720)
		let sidebar = try #require(host.children.first as? MessageSidebarTableViewController)
		let original = try #require(center.children.first as? MessageSidebarTableViewController)
		let chat = try #require(host.children.last as? ChatPageController)
		#expect(sidebar.model === original.model && sidebar.view.isHidden)
		let editor = chat.composer.editor
		editor.text = "draft"
		resize(host, width: 1024, height: 720)
		#expect(!sidebar.view.isHidden && sidebar.view.bounds.width == 340)
		#expect(host.children.last === chat && chat.composer.editor === editor && editor.text == "draft")
		#expect(nav.viewControllers.count == 2 && nav.topViewController === host)
		host.selectFromPushedChat(.chat(talkerId: 42, name: "Ada", face: nil))
		#expect(app.stack(for: app.selectedTab) == [.messages, active])
		resize(host, width: 390, height: 720)
		#expect(sidebar.view.isHidden && chat.parent === host && editor.text == "draft")
		resize(host, width: 1024, height: 720)
		host.selectFromPushedChat(.chat(talkerId: 53, name: "Lin", face: nil))
		#expect(app.stack(for: app.selectedTab) == [.messages, next])
		host.selectFromPushedChat(.category(.reply))
		#expect(app.stack(for: app.selectedTab) == [.messages, next])
		let popped = nav.popViewController(animated: false)
		#expect(popped === host && nav.topViewController === center)
		let standalone = input.makePage(after: nil)
		defer { standalone.detach() }
		#expect(standalone.controller is ChatPageController)
	}

	@Test("Compact notifications follow environment changes and expand back to the original center")
	func compactNavigation() throws {
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		nav.loadViewIfNeeded()
		let navigation = MessageCenterPageNavigation()
		let route = MessageNotificationRoute(tab: .at, model: MessageCenterViewModel())
		let first = ContentLinkLifetime()
		navigation.update(.init(isActive: false), parent: first.capture(), reducesMotion: false)
		navigation.open(route, from: owner, coordinator: AppCoordinator())
		let detail = try #require(nav.topViewController)
		detail.loadViewIfNeeded()
		let table = try #require(detail.children.first as? MessageNotificationTableViewController)
		#expect(table.model === route.model)
		#expect(detail.title == route.tab.localizedTitle)
		let original = try #require(table.linkContext)
		let second = ContentLinkLifetime()
		navigation.update(.init(isActive: false, keyboardDismissMode: .interactive),
						  parent: second.capture(), reducesMotion: true)
		let updated = try #require(table.linkContext)
		first.deactivate()
		#expect(!original.isCurrent() && updated.isCurrent())
		#expect(updated.lifetimeIDs.contains(second.id))
		#expect(table.tableView.keyboardDismissMode == .interactive)
		table.onExpand?()
		#expect(nav.topViewController === owner)
		#expect(table.isTornDown && !updated.isCurrent())
	}

	@Test("Session teardown removes only the owned notification page")
	func compactTeardown() throws {
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		nav.loadViewIfNeeded()
		let navigation = MessageCenterPageNavigation()
		navigation.update(.init(isActive: false), parent: nil, reducesMotion: true)
		navigation.open(.init(tab: .reply, model: MessageCenterViewModel()), from: owner, coordinator: AppCoordinator())
		let detail = try #require(nav.topViewController)
		detail.loadViewIfNeeded()
		let table = try #require(detail.children.first as? MessageNotificationTableViewController)
		let expand = try #require(table.onExpand)
		let next = UIViewController()
		nav.pushViewController(next, animated: false)
		expand()
		#expect(nav.topViewController === next)
		navigation.tearDown()
		expand()
		#expect(nav.viewControllers == [owner, next])
		#expect(table.isTornDown && table.linkContext == nil)
	}

	@Test("A compact notification page handles expansion while the root is offscreen")
	func compactExpansion() async throws {
		let page = MessageNotificationTableViewController(tab: .at, model: MessageCenterViewModel(),
														 coordinator: AppCoordinator(), split: false,
														 supportsPadSplit: true)
		page.traitOverrides.horizontalSizeClass = .regular
		page.applyHostEnvironment(.init(isActive: false))
		var expansions = 0
		page.onExpand = { expansions += 1 }
		let window = try await mount(page, width: 720, height: 1024)
		defer { unmount(page, from: window) }
		resize(page, width: 1024, height: 720)
		resize(page, width: 720, height: 1024)
		await Task.yield()
		#expect(expansions == 0)
		resize(page, width: 1024, height: 720)
		for _ in 0..<100 where expansions == 0 { await Task.yield() }
		#expect(expansions == 1)
		page.onExpand = { expansions += 1 }
		resize(page, width: 1100, height: 720)
		unmount(page, from: window)
		await Task.yield()
		#expect(expansions == 1)
	}

	private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
		try JSONDecoder().decode(type, from: Data(json.utf8))
	}

	@Test func homeUnreadTracksVisibleSessionsAndHonorsReadSequence() throws {
		let center = MessageUnreadCenter()
		let sessions = try decode([SessionListResult.SessionItem].self, """
		[{"talker_id":11,"unread_count":3,"last_msg":{"msg_seqno":42}},
		 {"talker_id":12,"unread_count":2},{"talker_id":13,"system_msg_type":1,"unread_count":8},
		 {"talker_id":1099511627776,"unread_count":9}]
		""")
		center.apply(feedUnread: .init(at: 1, reply: nil, like: nil, sysMsg: nil, up: nil), sessions: sessions)
		#expect(center.badgeText == "6")
		center.acknowledge(talkerID: 11, through: 42)
		#expect(center.badgeText == "3")
		center.apply(feedUnread: nil, sessions: sessions)
		#expect(center.badgeText == "3")
		let newer = try decode([SessionListResult.SessionItem].self,
			#"[{"talker_id":11,"unread_count":1,"last_msg":{"msg_seqno":43}}]"#)
		center.apply(feedUnread: nil, sessions: newer)
		#expect(center.badgeText == "2")
		center.reset()
		#expect(center.badgeText == nil)
		center.apply(feedUnread: nil, sessions: sessions)
		#expect(center.badgeText == "5")
	}

	@Test func duplicatedSessionPayloadKeepsInboxAndUnreadCountsInSync() throws {
		let model = MessageCenterViewModel(unreadCenter: MessageUnreadCenter())
		model.sessions = try decode([SessionListResult.SessionItem].self, """
		[{"talker_id":11,"system_msg_type":1,"unread_count":7},
		 {"talker_id":11,"unread_count":3},{"talker_id":11,"session_type":1,"unread_count":6},
		 {"talker_id":11,"session_type":2,"unread_count":2},{"talker_id":0,"unread_count":9}]
		""")
		model.unreadCenter.apply(feedUnread: nil, sessions: model.sessions)
		#expect(model.chatSessions.compactMap(\.unreadCount) == [3, 2])
		#expect(model.unreadCenter.totalUnread == 5)
		let users = try decode([IMUserInfo].self, """
		[{"mid":11,"name":"First"},{"uid":11,"name":"Duplicate"},{"name":"No user"},{}]
		""")
		let indexed = MessageCenterViewModel.sessionUsersByMID(users)
		#expect(indexed.count == 1)
		#expect(indexed[11]?.name == "First")
	}

	@Test func unreadBadgeHandlesOversizedCounts() throws {
		let center = MessageUnreadCenter()
		let sessions = try decode([SessionListResult.SessionItem].self, """
		[{"talker_id":11,"unread_count":\(Int.max)},{"talker_id":12,"unread_count":4}]
		""")
		center.apply(feedUnread: .init(at: 1, reply: nil, like: nil, sysMsg: nil, up: nil), sessions: sessions)
		#expect(center.dmUnread == Int.max)
		#expect(center.badgeText == "99+")
	}

	@Test func changingAccountDiscardsPendingUnreadAndReadReceipts() async throws {
		var account = ChatAccountSource(session: UUID(), revision: 1, mid: "1", isLoggedIn: true)
		let center = MessageUnreadCenter(account: { account })
		let sessions = try decode([SessionListResult.SessionItem].self,
			#"[{"talker_id":11,"unread_count":3,"last_msg":{"msg_seqno":42}}]"#)
		let first = MessageUnreadCount(at: 4, reply: 3, like: 2, sysMsg: 1, up: nil)
		let second = MessageUnreadCount(at: 0, reply: 1, like: 0, sysMsg: 0, up: nil)
		center.apply(feedUnread: first, sessions: sessions)
		center.acknowledge(talkerID: 11, through: 42)
		#expect(center.totalUnread == 10)
		await center.refreshCategories {
			account = ChatAccountSource(session: UUID(), revision: 2, mid: "2", isLoggedIn: true)
			#expect(center.badgeText == nil)
			#expect(center.unreadCount(for: sessions[0]) == 3)
			await center.refreshCategories { second }
			return first
		}
		#expect(center.totalUnread == 1)
		await center.refreshCategories { nil }
		#expect(center.totalUnread == 1)
		let model = MessageCenterViewModel(unreadCenter: center)
		let snapshot = MessageSidebarSnapshot(model: model, selection: nil, signedIn: true)
		#expect(snapshot.categories.map(\.unreadCount) == [1, 0, 0, 0])
	}

	@Test("Session filtering, identity fallbacks, unread badges and sign-out")
	func sidebarSnapshot() throws {
		let model = MessageCenterViewModel(unreadCenter: MessageUnreadCenter())
		model.unreadCenter.apply(feedUnread: .init(at: 2, reply: 1, like: 3, sysMsg: 4, up: 5), sessions: nil)
		model.sessions = try decode([SessionListResult.SessionItem].self, """
		[{"talker_id":11,"account_info":{"name":"Ada"},"unread_count":7,"session_ts":1700000000000000},
		 {"talker_id":12,"session_type":2,"group_name":"Group","group_cover":"cover"},
		 {"talker_id":13,"system_msg_type":1},{"talker_id":1099511627776}]
		""")
		model.sessionUsers[11] = try decode(IMUserInfo.self, #"{"mid":11,"name":"Fallback","face":"face"}"#)
		let selection = MessageSelection.chat(talkerId: 11, name: "Ada", face: "face")
		let snapshot = MessageSidebarSnapshot(model: model, selection: selection, signedIn: true)
		#expect(snapshot.categories.map(\.tab) == [.reply, .at, .like, .system])
		#expect(snapshot.categories.map(\.unreadCount) == [1, 2, 3, 4])
		#expect(snapshot.state == .loaded)
		#expect(snapshot.sessions.map(\.talkerID) == [11, 12])
		#expect(snapshot.sessions.map(\.displayName) == ["Ada", "Group"])
		#expect(snapshot.sessions.map(\.face) == ["face", "cover"])
		#expect(snapshot.sessions.map(\.isClickable) == [true, false])
		#expect(snapshot.sessions.map(\.isSelected) == [true, false])
		#expect(snapshot.sessions.first?.unreadCount == 7)
		#expect(snapshot.sessions.first?.timeText == FormatUtils.timeAgo(from: 1_700_000_000))
		let signedOut = MessageSidebarSnapshot(model: model, selection: nil, signedIn: false)
		#expect(signedOut.state == .signedOut)
		#expect(signedOut.sessions.isEmpty)
		#expect(signedOut.categories.allSatisfy { $0.unreadCount == 0 })
	}

	@Test("Native category controls push compact tabs, select split details and stop after teardown")
	func sidebarNavigation() async throws {
		let page = MessageCenterPage()
		let coordinator = AppCoordinator()
		let sidebar = MessageSidebarTableViewController(page: page, coordinator: coordinator)
		var destination: MessageNotificationRoute?
		page.onOpenNotification = { destination = $0 }
		sidebar.applyHostEnvironment(.init(isActive: false, bottomSafeAreaInset: 34))
		let window = try await mount(sidebar)
		defer { unmount(sidebar, from: window) }
		let table = sidebar.tableView
		try #require(table.window === window)
		#expect(table.numberOfSections == 2)
		#expect(table.refreshControl != nil)
		#expect(sidebar.view.safeAreaInsets.bottom >= 34)
		let card = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		func button(in view: UIView) -> UIControl? {
			if let control = view as? UIControl, control.accessibilityLabel == MessageTab.at.localizedTitle {
				return control
			}
			for child in view.subviews {
				if let control = button(in: child) { return control }
			}
			return nil
		}
		let mentions = try #require(button(in: card))
		mentions.sendActions(for: .touchUpInside)
		#expect(destination?.tab == .at && destination?.model === page.model)
		#expect(page.selection == nil)
		destination = nil
		sidebar.setSplit(true)
		table.layoutIfNeeded()
		let updated = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		let splitMentions = try #require(button(in: updated))
		splitMentions.sendActions(for: .touchUpInside)
		#expect(page.selection == .category(.at))
		#expect(destination == nil)
		let chat = MessageSelection.chat(talkerId: 42, name: "Ada", face: nil)
		page.select(chat, split: true, coordinator: coordinator)
		#expect(page.selection == chat)
		#expect(coordinator.stack(for: coordinator.selectedTab).isEmpty)
		page.select(chat, split: false, coordinator: coordinator)
		#expect(coordinator.stack(for: coordinator.selectedTab).last == .chat(talkerId: 42, name: "Ada", face: nil))
		unmount(sidebar, from: window)
		splitMentions.sendActions(for: .touchUpInside)
		#expect(page.selection == chat)
		#expect(table.delegate == nil && table.dataSource == nil && table.refreshControl == nil)
	}

	@Test("Replies keep sender, time, body and quote readable on narrow and wide screens",
		  arguments: [320, 390, 760])
	func replyLayout(width: Int) async throws {
		let model = MessageCenterViewModel()
		model.replyItems = try decode([ReplyMessageResult.ReplyMsgItem].self, """
		[{"id":1,"reply_time":1700000000,"user":{"mid":42,"nickname":"在山里拍星星的摄影师和她的朋友们"},
		  "item":{"source_content":"我试了你说的这个方法，傍晚再去的时候正好能看到整座山的倒影。谢谢分享！",
		  "target_reply_content":"从湖边沿着木栈道走到尽头，日落前半小时的光线最适合拍照。"}},
		 {"id":2,"reply_time":1700000000,"user":{"mid":43,"nickname":"小满"},
		  "item":{"source_content":"下次也去试试！"}}]
		""")
		let page = MessageNotificationTableViewController(tab: .reply, model: model, coordinator: AppCoordinator(), split: false)
		page.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(page, width: CGFloat(width), height: 820)
		defer { unmount(page, from: window) }
		if width == 320 {
			page.traitOverrides.preferredContentSizeCategory = .accessibilityMedium
			page.view.updateTraitsIfNeeded()
		}
		page.view.backgroundColor = .systemBackground
		let snapshot = MessageTab.reply.snapshot(model)
		page.apply(snapshot)
		let table = page.tableView
		table.layoutIfNeeded()
		let row = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		row.layoutIfNeeded()
		func labels(_ view: UIView) -> [UILabel] {
			if view.isHidden { return [] }
			if let label = view as? UILabel { return [label] }
			return view.subviews.flatMap { labels($0) }
		}
		let visible = labels(row)
		let item = try #require(snapshot.items.first)
		let title = try #require(visible.first { $0.text == item.title })
		let body = try #require(visible.first { $0.text == item.bodyText })
		let quote = try #require(visible.first { $0.text == item.quoteText })
		let frames = [title, body, quote].map { $0.convert($0.bounds, to: row) }
		#expect(frames[0].maxY < frames[1].minY)
		#expect(frames[1].maxY < frames[2].minY)
		#expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 && row.bounds.contains($0) })
		#expect(body.font.pointSize > quote.font.pointSize)
		#expect(body.bounds.width <= ReadableWidth.form + 1)
		if width == 320 { #expect(body.numberOfLines == 0) }
		let image = UIGraphicsImageRenderer(bounds: page.view.bounds).pngData { page.view.layer.render(in: $0.cgContext) }
		Attachment.record(image, named: "Reply-\(width).png")
	}

	@Test("Replies and mentions navigate using the displayed snapshot and a live content scope")
	func commentNavigation() async throws {
		let model = MessageCenterViewModel()
		model.replyItems = try decode([ReplyMessageResult.ReplyMsgItem].self, """
		[{"id":1,"user":{"mid":42,"nickname":"Ada"},"item":{"subject_id":11,"source_id":12,
		  "root_id":13,"business_id":1,"source_content":"answer","target_reply_content":"quoted"}}]
		""")
		model.atItems = try decode([AtMessageResult.AtMsgItem].self, """
		[{"id":1,"item":{"subject_id":21,"target_id":22,"business":"video","title":"title"}}]
		""")
		let replies = MessageTab.reply.snapshot(model)
		let reply = try #require(replies.items.first)
		#expect(reply.avatarUID == 42 && reply.title == "Ada")
		#expect(reply.bodyText == "answer" && reply.quoteText == "quoted")
		let mention = try #require(MessageTab.at.snapshot(model).items.first)
		#expect(mention.source?.title == "title")
		guard case .comment(let payload) = mention.destination else {
			Issue.record("Expected mention payload")
			return
		}
		#expect(payload.commentAnchor?.source == "mention")
		#expect(payload.commentAnchor?.rpid == 22)

		let coordinator = AppCoordinator()
		let controller = MessageNotificationTableViewController(tab: .reply, model: model,
																 coordinator: coordinator, split: true)
		controller.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(controller)
		defer { unmount(controller, from: window) }
		controller.apply(replies)
		let table = controller.tableView
		#expect(controller.title == MessageTab.reply.localizedTitle)
		#expect(table.numberOfRows(inSection: 0) == 1)
		#expect(table.backgroundView == nil)
		let scope = ContentLinkLifetime()
		controller.linkContext = scope.capture()
		scope.invalidate()
		let index = IndexPath(row: 0, section: 0)
		controller.tableView(table, didSelectRowAt: index)
		#expect(coordinator.pendingCommentNavigation == nil)
		controller.linkContext = scope.capture()
		model.replyItems = []
		controller.tableView(table, didSelectRowAt: index)
		let anchor = try #require(coordinator.pendingCommentNavigation?.anchor)
		#expect(anchor.oid == 11 && anchor.rpid == 12 && anchor.rootRpid == 13)
		#expect(anchor.source == "reply")
		unmount(controller, from: window)
	}

	@Test("Like summaries and system action links preserve category-specific behavior")
	func likesAndSystem() throws {
		let model = MessageCenterViewModel()
		model.likeItems = try decode([LikeMessageResult.LikeMsgItem].self, """
		[{"id":1,"counts":6,"users":[{"mid":1,"nickname":"A"},{"mid":2,"nickname":"B"},
		  {"mid":3,"nickname":"C"},{"mid":4,"nickname":"D"}],"item":{"desc":"summary"}}]
		""")
		let like = try #require(MessageTab.like.snapshot(model).items.first)
		#expect(like.title == "A, B, C +3")
		#expect(like.avatarUID == 1 && like.source?.title == "summary")
		#expect(like.bodyLineLimit == 2 && like.bodyIsSecondary)
		model.systemItems = try decode([SystemNotifyResult.SystemNotifyItem].self, """
		[{"id":2,"title":"Info","content":"Read only"},
		 {"id":3,"content":"[Open](https://space.bilibili.com/42)"}]
		""")
		let rows = MessageTab.system.snapshot(model).items
		let info = try #require(rows.first)
		#expect(!info.isInteractive && info.actionLabel == nil && info.avatarUID == nil)
		#expect(info.fallbackIcon == "bell.fill" && info.isSystemCard)
		let link = try #require(rows.last)
		#expect(link.isInteractive && link.actionLabel == "Open")
		let url = try #require(URL(string: "https://space.bilibili.com/42"))
		#expect(link.destination == .link(url))
	}

	@Test("Empty refresh failures remain retryable and populated pages use the footer")
	func notificationFeedback() async throws {
		let model = MessageCenterViewModel()
		let initial = MessageTab.system.snapshot(model)
		#expect(initial.feedback == .loading)
		model.systemItems = try decode([SystemNotifyResult.SystemNotifyItem].self, #"[{"id":1,"title":"Info"}]"#)
		let rows = MessageTab.system.snapshot(model).items
		func snapshot(content: Bool, loading: Bool = false, refreshing: Bool = false,
					  error: String? = nil) -> MessageNotificationSnapshot {
			MessageNotificationSnapshot(items: content ? rows : [], isLoading: loading, isRefreshing: refreshing,
										attempted: true, loaded: true, hasMore: true,
										failure: error.map { .init(message: $0) })
		}
		#expect(snapshot(content: false).feedback == .empty)
		#expect(snapshot(content: false, error: "offline").feedback == .failed("offline"))
		#expect(snapshot(content: true, loading: true, refreshing: true).feedback ==
				.content(loadingMore: false, failure: nil, hasMore: false))
		#expect(snapshot(content: true, loading: true).feedback ==
				.content(loadingMore: true, failure: nil, hasMore: true))
		let failure = snapshot(content: true, error: "offline")
		#expect(failure.feedback == .content(loadingMore: false, failure: "offline", hasMore: true))
		let controller = MessageNotificationTableViewController(tab: .system, model: model,
																 coordinator: AppCoordinator(), split: false) { request in
			if case .more = request { Issue.record("A failed footer must wait for an explicit retry") }
		}
		controller.applyHostEnvironment(.init(isActive: false))
		let table = controller.tableView
		controller.apply(failure)
		#expect(table.tableFooterView == nil)
		let window = try await mount(controller, height: 600)
		defer { unmount(controller, from: window) }
		#expect(table.window === window)
		#expect(table.tableFooterView != nil && table.backgroundView == nil)
		controller.applyHostEnvironment(.init())
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		try #require(controller.canRequest)
		let index = IndexPath(row: 0, section: 0)
		let cell = try #require(table.cellForRow(at: index))
		controller.tableView(table, willDisplay: cell, forRowAt: index)
		#expect(!controller.isRequesting)
		controller.apply(nil)
		#expect(table.numberOfRows(inSection: 0) == 0)
		#expect(table.tableFooterView == nil && table.backgroundView != nil)
		unmount(controller, from: window)
		controller.apply(failure)
		#expect(table.dataSource == nil && table.refreshControl == nil)
	}

	@Test func visibleTailWhileLoadingPaginatesOnceAfterCompletion() async throws {
		let model = MessageCenterViewModel()
		model.systemItems = try decode([SystemNotifyResult.SystemNotifyItem].self, #"[{"id":42,"title":"Info"}]"#)
		let rows = MessageTab.system.snapshot(model).items
		var requests: [String] = []
		let controller = MessageNotificationTableViewController(tab: .system, model: model,
																 coordinator: AppCoordinator(), split: false) { request in
			switch request {
			case .initial: requests.append("initial")
			case .refresh: requests.append("refresh")
			case .more: requests.append("more")
			case .retry: Issue.record("Unexpected retry")
			}
		}
		controller.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(controller)
		defer { unmount(controller, from: window) }
		let table = controller.tableView
		let refresh = try #require(table.refreshControl)
		refresh.beginRefreshing()
		refresh.sendActions(for: .valueChanged)
		#expect(!refresh.isRefreshing && !controller.isRequesting)
		controller.applyHostEnvironment(.init())
		try #require(controller.isRequesting)
		let page = MessageNotificationSnapshot(items: rows, isLoading: false, isRefreshing: false,
											   attempted: true, loaded: true, hasMore: true, failure: nil)
		controller.apply(page)
		table.layoutIfNeeded()
		try #require(table.indexPathsForVisibleRows?.contains(IndexPath(row: 0, section: 0)) == true)
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		#expect(requests == ["initial", "more"])
		refresh.sendActions(for: .valueChanged)
		controller.apply(MessageNotificationSnapshot(items: rows, isLoading: true, isRefreshing: true,
													 attempted: true, loaded: true, hasMore: true, failure: nil))
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		#expect(requests == ["initial", "more", "refresh"])
		controller.apply(page)
		controller.apply(page)
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		#expect(requests == ["initial", "more", "refresh", "more"])
	}

	@Test("The same visible tail only schedules one automatic request; refreshing and teardown cancel work")
	func paginationLifecycle() async throws {
		let model = MessageCenterViewModel()
		let data = MessageCenterViewModel()
		data.systemItems = try decode([SystemNotifyResult.SystemNotifyItem].self, #"[{"id":9,"title":"Info"}]"#)
		let rows = MessageTab.system.snapshot(data).items
		var requests: [String] = []
		let controller = MessageNotificationTableViewController(tab: .system, model: model,
																 coordinator: AppCoordinator(), split: false) { request in
			switch request {
			case .initial: requests.append("initial")
			case .refresh: requests.append("refresh")
			case .more: requests.append("more")
			case .retry: requests.append("retry")
			}
		}
		controller.applyHostEnvironment(.init(isActive: false))
		let window = try await mount(controller)
		defer { unmount(controller, from: window) }
		let table = controller.tableView
		try #require(table.window === window)
		let refresh = try #require(table.refreshControl)
		refresh.sendActions(for: .valueChanged)
		#expect(!controller.isRequesting)
		controller.applyHostEnvironment(.init())
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		#expect(requests == ["initial"])
		controller.apply(MessageNotificationSnapshot(items: rows, isLoading: false, isRefreshing: false,
													 attempted: true, loaded: true, hasMore: true, failure: nil))
		let index = IndexPath(row: 0, section: 0)
		table.layoutIfNeeded()
		let cell = try #require(table.cellForRow(at: index))
		for _ in 0..<100 where controller.isRequesting { await Task.yield() }
		#expect(requests == ["initial", "more"])
		controller.tableView(table, willDisplay: cell, forRowAt: index)
		#expect(!controller.isRequesting)
		refresh.sendActions(for: .valueChanged)
		#expect(controller.isRequesting)
		controller.applyHostEnvironment(.init(isActive: false))
		#expect(!controller.isRequesting)
		controller.applyHostEnvironment(.init())
		#expect(controller.isRequesting)
		controller.beginAppearanceTransition(false, animated: false)
		controller.endAppearanceTransition()
		#expect(!controller.canRequest && !controller.isRequesting)
		refresh.sendActions(for: .valueChanged)
		#expect(!controller.isRequesting)
		controller.beginAppearanceTransition(true, animated: false)
		controller.endAppearanceTransition()
		#expect(controller.isRequesting)
		unmount(controller, from: window)
		refresh.sendActions(for: .valueChanged)
		await Task.yield()
		#expect(requests == ["initial", "more"])
		#expect(!controller.isRequesting)
	}

	@Test("Reply notifications preserve both original comment quote and video source metadata")
	func replyShowsVideoSourceAlongsideQuote() throws {
		let model = MessageCenterViewModel()
		let decoded = try JSONDecoder().decode(ReplyMessageResult.self, from: Data("""
		{
		  "items": [{
		    "id": 901,
		    "reply_time": 1700000000,
		    "user": {"mid": 42, "nickname": "Alice", "avatar": "https://i0.hdslb.com/a.jpg"},
		    "item": {
		      "subject_id": 100,
		      "root_id": 200,
		      "source_id": 300,
		      "target_id": 200,
		      "source_content": "同意这个观点",
		      "target_reply_content": "我之前发的原评论",
		      "title": "某个测试视频标题",
		      "business": "视频",
		      "business_id": 1,
		      "image": "https://i0.hdslb.com/cover.jpg",
		      "uri": "https://www.bilibili.com/video/av100"
		    }
		  }]
		}
		""".utf8))
		model.replyItems = decoded.items ?? []
		let snapshot = MessageTab.reply.snapshot(model)
		let row = try #require(snapshot.items.first)
		#expect(row.bodyText == "同意这个观点")
		#expect(row.quoteText == "我之前发的原评论")
		#expect(row.source?.title == "某个测试视频标题")
		#expect(row.source?.badge == "视频")
		#expect(row.source?.imageURL == "https://i0.hdslb.com/cover.jpg")
		#expect(!row.isSystemCard)

		let sysDecoded = try JSONDecoder().decode(SystemNotifyResult.self, from: Data("""
		{"system_notify_list":[{"id":77,"title":"系统提醒","content":"测试正文","time_at":"2026-12-25 10:00:00"}]}
		""".utf8))
		model.systemItems = sysDecoded.systemNotifyList ?? []
		let sysRow = try #require(MessageTab.system.snapshot(model).items.first)
		#expect(sysRow.isSystemCard)
		#expect(!sysRow.hasAvatarSlot)
	}
}

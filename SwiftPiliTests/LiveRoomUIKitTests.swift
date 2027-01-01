import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native live room controls")
struct LiveRoomUIKitTests {
	@Test func lateRoomEndpointStaysSuspendedUntilForeground() {
		let client = LiveDanmakuClient(onCommands: { _ in }, onConnectionStateChange: { state in
			if state == .connecting { Issue.record("Started a socket after entering background") }
		})
		client.connect(roomID: 17, token: "", hosts: ["example.invalid"], backgrounded: true)
		client.disconnect()
		client.resumeFromBackground()
	}

	@Test func readingLiveHistorySurvivesColumnResizing() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		let mode = LiveChatMode.standard(isWide: false)
		let model = LiveRoomViewModel()
		model.chatMessages = (0..<180).map { ChatMessage(uname: "Viewer", text: String(repeating: "hello ", count: 10 + $0 % 20)) }
		let chat = LiveChatTableViewController(mode: mode)
		host.addChild(chat)
		chat.view.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
		host.view.addSubview(chat.view)
		chat.didMove(toParent: host)
		chat.bind(model, mode: mode) { _ in }
		defer { chat.unbind() }
		window.layoutIfNeeded()
		let list = try #require(chat.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITableView }.first)
		list.layoutIfNeeded()
		chat.scrollViewDidScrollToTop(list)
		let row = IndexPath(row: 80, section: 0)
		list.scrollToRow(at: row, at: .top, animated: false)
		list.layoutIfNeeded()
		let start = list.rectForRow(at: row).minY - list.contentOffset.y
		for width: CGFloat in [580, 360, 320] {
			chat.view.frame.size.width = width
			chat.view.layoutIfNeeded()
			list.layoutIfNeeded()
			let offset = list.rectForRow(at: row).minY - list.contentOffset.y
			#expect(abs(offset - start) < 1, "width=\(width), offset=\(offset), start=\(start)")
		}
	}

	@Test func followingSurvivesAnEntireMessageWindowReplacement() async throws {
		let model = LiveRoomViewModel()
		let chat = LiveChatTableViewController(mode: .immersive)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = chat
		window.isHidden = false
		defer { chat.unbind(); window.isHidden = true }
		model.chatMessages = [ChatMessage(uname: "A", text: "First")]
		chat.bind(model, mode: .immersive) { _ in }
		window.layoutIfNeeded()
		let list = try #require(chat.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITableView }.first)
		model.chatMessages = (0..<120).map { ChatMessage(uname: "Viewer", text: String(repeating: "text ", count: $0 + 1)) }
		let count = LiveChatRenderPolicy.immersiveVisibleMessageLimit
		for _ in 0..<60 {
			try await Task.sleep(for: .milliseconds(10))
			if list.indexPathsForVisibleRows?.last?.row == count - 1 { break }
		}
		#expect(list.numberOfRows(inSection: 0) == count)
		#expect(list.indexPathsForVisibleRows?.last?.row == count - 1)
	}

	@MainActor private final class Route {
		var active = true
	}

	@Test func statusPushSupersedesCachedRoomStatusAndOnlyAnnouncesTransitions() throws {
		let room = LiveRoomViewModel()
		room.roomInfo = try JSONDecoder().decode(LiveRoomInfo.self, from: Data(
			#"{"room_id":17,"live_status":0}"#.utf8
		))
		#expect(room.roomAvailability == .offline)
		room.streamUnavailable = .roomOffline
		room.handleRoomStatusPush(.startedLive, roomID: 17)
		room.handleRoomStatusPush(.startedLive, roomID: 17)
		#expect(room.roomAvailability == .live)
		#expect(room.streamUnavailable == nil)
		#expect(room.chatMessages.count == 1)
		room.handleRoomStatusPush(.preparing, roomID: 17)
		room.handleRoomStatusPush(.preparing, roomID: 17)
		#expect(room.roomAvailability == .offline)
		#expect(room.streamUnavailable == .roomOffline)
		#expect(room.chatMessages.count == 2)
	}

	@Test func superChatTimerBoundsExpiredAndOutOfRangeTimestamps() {
		let now = Date(timeIntervalSince1970: 1_700_000_000)
		#expect(LiveRoomViewModel.superChatPruneDelay(until: now, now: now) == .milliseconds(500))
		let normal = LiveRoomViewModel.superChatPruneDelay(until: now.addingTimeInterval(60), now: now)
		#expect(normal > .seconds(60) && normal < .seconds(61))
		for end in [1_700_000_300_000.0, .infinity, .nan] {
			let expiry = Date(timeIntervalSince1970: end)
			#expect(LiveRoomViewModel.superChatPruneDelay(until: expiry, now: now) == .seconds(86_400))
		}
	}

	@Test func backgroundFilterPreservesControlEventsBetweenMessages() async {
		let first = LiveDanmakuParsedCommand.danmaku(.init(uid: 1, uname: "a", text: "first",
			medalName: nil, medalLevel: nil, medalColor: nil))
		let last = LiveDanmakuParsedCommand.danmaku(.init(uid: 2, uname: "b", text: "last",
			medalName: nil, medalLevel: nil, medalColor: nil))
		let input: [LiveDanmakuParsedCommand] = [first, .roomStatus(.startedLive), .deleteSuperChat([1]), last]
		let settings = UserDefaults(suiteName: "LiveRoomUIKitTests.\(UUID().uuidString)")!
		let output = await LiveRoomViewModel.filterMessages(input, snapshot: .empty, preferences: .load(settings))
		#expect(output == input)

		let blocked = BlocklistManager.FilterSnapshot(isEnabled: true, mids: [1], receipt: nil)
		let filtered = await LiveRoomViewModel.filterMessages(
			input, snapshot: .empty, preferences: .load(settings), blocklist: blocked
		)
		#expect(filtered == [.roomStatus(.startedLive), .deleteSuperChat([1]), last])
	}

	@Test func chatBatchesKeepStatusOrderAndTrimOnlyTheOldestMessages() {
		let room = LiveRoomViewModel()
		room.chatMessages = (0..<499).map { ChatMessage(uname: "Viewer", text: "\($0)") }
		func message(_ text: String) -> LiveDanmakuParsedCommand {
			.danmaku(.init(uid: 0, uname: "Viewer", text: text, medalName: nil,
						   medalLevel: nil, medalColor: nil))
		}
		room.handleCommands([message("499"), .roomStatus(.startedLive), message("501"),
							 .roomStatus(.onlineCount(35)), message("502")], roomID: 1)
		#expect(room.chatMessages.count == 500)
		#expect(room.chatMessages.first?.text == "3")
		#expect(room.chatMessages.suffix(4).map(\.isSystem) == [false, true, false, false])
		#expect(room.chatMessages.suffix(2).map(\.text) == ["501", "502"])
		#expect(room.popularity == 35)
	}

	@Test
	func broadcasterAccountObservation() async {
		let observation = LiveRoomBroadcasterObservation()
		let stage = LiveRoomStageState()
		let source = LiveRoomStageState()
		let original = stage.draft
		stage.focused = true
		var loads: [Int?] = []
		observation.start(stage: stage, read: {
			.init(uid: 42, account: source.focused ? 1 : 0)
		}, fetch: { loads.append($0) })
		for _ in 0..<100 where loads.isEmpty { await Task.yield() }
		#expect(stage.draft === original)
		source.focused = true
		for _ in 0..<100 where loads.count < 2 { await Task.yield() }
		#expect(loads == [42, 42])
		#expect(stage.draft !== original)
		#expect(!stage.focused)

		let current = stage.draft
		source.focused = false
		observation.stop()
		await Task.yield()
		#expect(stage.draft === current)
	}

	@Test @MainActor
	func nativeStageScrollMovesViewportAndRetiresOnlyItsOwnTarget() throws {
		let stage = LiveRoomStageController()
		let state = LiveRoomStageState()
		let target = PlayerViewportTarget()
		let size = CGSize(width: 390, height: 200)
		let outer = state.outerLayout(size: size, insets: .zero, window: nil, windowHeight: nil,
									  immersive: false, wide: false, portrait: false, hasInfo: true,
									  offline: false, loggedIn: true, transport: true) { _ in 220 }
		let scroll = try #require(stage.view as? UIScrollView)
		scroll.frame = CGRect(origin: .zero, size: size)
		let room = LiveRoomViewModel()
		stage.mountPlayer(target: target, outer: outer, player: .shared, room: room, roomID: 1,
						  routeActive: true, active: true, scale: 2)
		defer { stage.removePlayer() }
		scroll.layoutIfNeeded()
		let viewport = try #require(target.controller)
		#expect(viewport.parent === stage && scroll.isScrollEnabled)
		#expect(!scroll.scrollsToTop)
		#expect(scroll.contentSize.height == outer.stageHeight)
		scroll.contentOffset.y = 20
		let rect = viewport.view.convert(viewport.view.bounds, to: scroll)
		#expect(rect.size == outer.frame.size && rect.minY - scroll.bounds.minY == -20)
		let replacement = PlayerViewportController()
		target.controller = replacement
		stage.removePlayer()
		stage.detachPage()
		#expect(!scroll.isScrollEnabled)
		#expect(scroll.contentOffset == .zero)
		#expect(target.controller === replacement && viewport.parent == nil)
		target.controller = nil
	}

	@Test func retainedRetryRejectsInactiveRoomAndReplacedRequest() throws {
		let model = LiveRoomViewModel()
		model.error = "failure"
		let route = Route()
		var retries = 0
		func buttonAction() throws -> UIAction {
			let allowed = model.retryAdmission { route.active }
			let config = LiveRoomFeedback.failure(message: "failure", canRetry: true) {
				if allowed() { retries += 1 }
			}
			return try #require(config.buttonProperties.primaryAction)
		}
		let button = UIButton()
		let old = try buttonAction()
		route.active = false
		button.sendAction(old)
		#expect(retries == 0)
		model.revokeLoadForRouteDeparture()
		route.active = true
		model.error = "failure"
		button.sendAction(old)
		#expect(retries == 0)
		button.sendAction(try buttonAction())
		#expect(retries == 1)
	}

	@Test("Inline navigation forwards taps only to visible page buttons")
	func inlineNavigationActions() throws {
		let view = LiveRoomInlineNavigationView(frame: CGRect(x: 0, y: 0, width: 320, height: 76))
		view.semanticContentAttribute = .forceLeftToRight
		var taps: [String] = []
		let actions = PlayerPageNavigationActions(onBack: { taps.append("back") },
												  onHome: { taps.append("home") },
												  onDownload: nil, onReport: nil)
		let route = Route()
		let guarded = LiveRoomInlineNavigationView.guardedActions(actions) { route.active }
		view.configure(actions: guarded, hasExitChrome: false, controlsVisible: false)
		view.layoutIfNeeded()
		let back = CGPoint(x: 34, y: 30)
		for point in [back, CGPoint(x: 84, y: 30)] {
			let button = try #require(view.hitTest(point, with: nil) as? UIControl)
			button.sendActions(for: .touchUpInside)
			route.active = false
			button.sendActions(for: .touchUpInside)
			route.active = true
		}
		#expect(taps == ["back", "home"])
		#expect(view.hitTest(CGPoint(x: 200, y: 30), with: nil) == nil)

		view.configure(actions: actions, hasExitChrome: true, controlsVisible: false)
		#expect(view.accessibilityElementsHidden)
		#expect(view.hitTest(back, with: nil) == nil)
		view.configure(actions: actions, hasExitChrome: true, controlsVisible: true)
		view.layoutIfNeeded()
		#expect(view.hitTest(back, with: nil) != nil)
		view.configure(actions: nil, hasExitChrome: false, controlsVisible: true)
		#expect(view.hitTest(back, with: nil) == nil)
	}

	@Test("Return keeps focus, blank drafts do not send, and the busy button cancels")
	func inputActions() {
		let draft = LiveDanmakuDraftModel()
		let input = LiveRoomInputView()
		var focus: [Bool] = []
		var submits = 0
		input.configure(style: .standard, draft: draft, focused: false, reduceTransparency: false,
						onFocus: { focus.append($0) }, onSubmit: {
							submits += 1
							draft.send { _ in Issue.record("Cancelled before dispatch") }
						})
		let field = input.field
		#expect(field.returnKeyType == .send)
		#expect(input.keyCommands?.first?.modifierFlags == .command)
		input.textFieldDidBeginEditing(field)
		field.text = "  \n "
		field.sendActions(for: .editingChanged)
		#expect(!input.sendButton.isEnabled)
		#expect(!input.textFieldShouldReturn(field))
		#expect(submits == 0)
		field.text = "Hello"
		field.sendActions(for: .editingChanged)
		#expect(draft.text == "Hello" && input.sendButton.isEnabled)
		#expect(!input.textFieldShouldReturn(field))
		#expect(draft.isSending && input.sendButton.isEnabled)
		#expect(input.sendButton.accessibilityLabel == String(localized: "Cancel sending"))
		#expect(!input.textFieldShouldReturn(field))
		#expect(submits == 1 && draft.isSending && focus == [true])
		input.sendButton.sendActions(for: .touchUpInside)
		#expect(!draft.isSending && draft.text == "Hello")
		input.textFieldDidEndEditing(field)
		#expect(focus == [true, false])
		input.tearDown()
		input.sendButton.sendActions(for: .touchUpInside)
		#expect(submits == 1)
	}

	@Test("A late cancelled completion cannot end the next send or discard edits")
	func sendOwnership() async throws {
		let draft = LiveDanmakuDraftModel()
		var first: CheckedContinuation<Void, Never>?
		var second: CheckedContinuation<Void, Never>?
		var sent: [String] = []
		var dismissed = false
		draft.text = "  one  "
		draft.send { message in
			sent.append(message)
			await withCheckedContinuation { first = $0 }
		}
		let oldTask = try #require(draft.sendTask)
		for _ in 0..<100 where first == nil { await Task.yield() }
		let releaseFirst = try #require(first)
		draft.cancelSend()
		draft.text = "two\n"
		draft.send(keepFocus: false, dismissFocus: { dismissed = true }) { message in
			sent.append(message)
			await withCheckedContinuation { second = $0 }
		}
		releaseFirst.resume()
		await oldTask.value
		for _ in 0..<100 where second == nil { await Task.yield() }
		let releaseSecond = try #require(second)
		#expect(dismissed && draft.isSending && draft.sendTask != nil)
		#expect(sent == ["one", "two"])
		draft.text = "third draft"
		releaseSecond.resume()
		await draft.sendTask?.value
		#expect(draft.canSend && draft.text == "third draft")
		draft.send { sent.append($0) }
		await draft.sendTask?.value
		#expect(draft.text.isEmpty && !draft.isSending && sent.last == "third draft")
	}

	@Test("The same field survives style and model updates with the original composer metrics")
	func inputLayout() {
		let draft = LiveDanmakuDraftModel()
		let input = LiveRoomInputView()
		let field = input.field
		for style in [LiveDanmakuInputBar.Style.standard, .immersive, .floating] {
			draft.text += "x"
			input.configure(style: style, draft: draft, focused: false, reduceTransparency: true,
							onFocus: { _ in }, onSubmit: {})
			input.frame = CGRect(x: 0, y: 0, width: 320, height: input.intrinsicContentSize.height)
			input.layoutIfNeeded()
			#expect(field === input.field && field.text == draft.text)
			#expect(input.pill.frame.minX == (style == .floating ? 0 : AppSpacing.m))
			#expect(input.pill.frame.minY == AppSpacing.xs)
			#expect(input.pill.bounds.height >= UnifiedComposerMetrics.barMinHeight)
			#expect(input.sendButton.bounds.width == UnifiedComposerMetrics.hitTargetSize)
			#expect(field.frame.maxX <= input.sendButton.frame.minX)
		}
	}

	private func event(_ id: Int64, uid: Int = 42, message: String = "hello", start: Date) -> LiveSuperChatEvent {
		LiveSuperChatEvent(id: id, uid: uid, uname: "Viewer", face: nil, message: message, price: 100,
						   durationSeconds: 60, startedAt: start, expiresAt: start.addingTimeInterval(60),
						   backgroundColorHex: "#FF0000", backgroundBottomColorHex: "#00FF00",
						   medalName: nil, medalLevel: nil, medalColor: nil)
	}

	@Test("Pinned messages keep selection by ID, update in place, and collapse on expiry")
	func pinnedMessages() throws {
		let strip = LiveRoomSuperChatStrip()
		let now = Date.now
		let size = CGSize(width: 320, height: 400)
		var opened: [Int] = []
		let original = event(1, start: now)
		strip.configure([original], mode: .standard(isWide: false), now: now) { opened.append($0) }
		let pill = try #require(strip.pills[1])
		let collapsedHeight = strip.sizeThatFits(size).height
		#expect(collapsedHeight > 0)
		pill.sendActions(for: .touchUpInside)
		#expect(strip.expandedID == 1 && !strip.card.isHidden)
		#expect(strip.sizeThatFits(size).height > collapsedHeight)
		strip.card.user.sendActions(for: .touchUpInside)
		#expect(opened == [42])
		let other = event(2, uid: 0, start: now.addingTimeInterval(20))
		let edited = event(1, message: "Updated", start: now)
		strip.configure([other, edited], mode: .immersive, now: now.addingTimeInterval(30)) { opened.append($0) }
		#expect(strip.pills[1] === pill && pill.progress == 0.5)
		#expect(strip.card.message.text == "Updated")
		#expect(strip.card.backgroundColor == LiveSuperChatColorPolicy.uiColor(hex: "00FF00", price: 100).withAlphaComponent(0.88))
		strip.refresh(at: now.addingTimeInterval(60))
		#expect(strip.expandedID == nil && strip.card.isHidden && strip.pills[1] == nil)
		let next = try #require(strip.pills[2])
		next.sendActions(for: .touchUpInside)
		#expect(!strip.card.user.isEnabled)
		strip.card.user.sendActions(for: .touchUpInside)
		#expect(opened == [42])
		strip.card.close.sendActions(for: .touchUpInside)
		#expect(strip.expandedID == nil)
		strip.refresh(at: now.addingTimeInterval(80))
		#expect(strip.isHidden && strip.sizeThatFits(size) == .zero)
	}

	@Test("Server removal closes the card and the same ID cannot reopen it on reinsertion")
	func removePinnedMessage() throws {
		let strip = LiveRoomSuperChatStrip()
		let items = [event(1, start: .now), event(2, start: .now)]
		strip.configure(items, mode: .immersive) { _ in }
		let removed = try #require(strip.pills[1])
		let retained = try #require(strip.pills[2])
		removed.sendActions(for: .touchUpInside)
		#expect(strip.expandedID == 1)
		strip.configure([items[1]], mode: .immersive) { _ in }
		#expect(strip.expandedID == nil && strip.card.isHidden && strip.pills[2] === retained)
		strip.configure(items, mode: .immersive) { _ in }
		removed.sendActions(for: .touchUpInside)
		#expect(strip.expandedID == nil && strip.pills[1] !== removed)
	}

	@Test("Room and display mode changes preserve the chat table but retire old pinned actions")
	func rebindChat() throws {
		let first = LiveRoomViewModel(), second = LiveRoomViewModel()
		first.connectionState = .reconnecting(attempt: 3)
		first.activeSuperChats = [event(7, start: .now)]
		second.activeSuperChats = [event(7, uid: 12, start: .now)]
		let panel = LiveRoomChatPanelController(mode: .standard(isWide: true))
		var opened: [Int] = []
		panel.bind(first, mode: .standard(isWide: true)) { opened.append($0) }
		let table = try #require(panel.children.first as? LiveChatTableViewController)
		#expect(!panel.reconnecting.isHidden)
		let old = try #require(panel.strip.pills[7])
		old.sendActions(for: .touchUpInside)
		panel.bind(second, mode: .immersive) { opened.append($0) }
		#expect(panel.children.first === table && panel.reconnecting.isHidden)
		old.sendActions(for: .touchUpInside)
		#expect(panel.strip.expandedID == nil)
		panel.strip.pills[7]?.sendActions(for: .touchUpInside)
		panel.strip.card.user.sendActions(for: .touchUpInside)
		panel.unbind()
		panel.strip.card.user.sendActions(for: .touchUpInside)
		#expect(opened == [12] && panel.strip.pills.isEmpty)
	}

	@Test("Live and speed visibility are independent; absent content reserves no badge space")
	func badge() {
		let badge = LiveRoomBadgeView()
		var stats = PlaybackStats()
		badge.configureSpeed(availability: .roundPlay, stats: stats, showsBackground: false, reduceTransparency: false)
		#expect(badge.intrinsicContentSize == .zero && !badge.isAccessibilityElement)
		stats.networkSpeed = 1_048_576
		badge.configureSpeed(availability: .roundPlay, stats: stats, showsBackground: false, reduceTransparency: false)
		#expect(badge.accessibilityLabel == stats.networkSpeedText)
		let speedWidth = badge.intrinsicContentSize.width
		badge.configureSpeed(availability: .live, stats: stats, showsBackground: false, reduceTransparency: false)
		#expect(badge.intrinsicContentSize.width > speedWidth)
		badge.configureSpeed(availability: .live, stats: nil, showsBackground: true, reduceTransparency: true)
		#expect(badge.accessibilityLabel == String(localized: "LIVE"))
	}

	@Test("Only playback failure provides a retry action, disabled while loading")
	func playbackFeedback() throws {
		let offline = LiveRoomFeedback.unavailable(.roomOffline)
		let round = LiveRoomFeedback.unavailable(.roundPlayWithoutStream)
		#expect(offline.text != round.text && offline.secondaryText == nil && round.secondaryText != nil)
		#expect(offline.buttonProperties.primaryAction == nil && round.buttonProperties.primaryAction == nil)
		var retries = 0
		for allowed in [false, true] {
			let config = LiveRoomFeedback.failure(message: "failure", canRetry: allowed) { retries += 1 }
			#expect(config.secondaryText == "failure" && config.secondaryTextProperties.numberOfLines == 3)
			#expect(config.buttonProperties.isEnabled == allowed)
			let retry = try #require(config.buttonProperties.primaryAction)
			UIButton().sendAction(retry)
			#expect(retries == (allowed ? 1 : 0))
		}
	}

	@Test func liveChatEstimatesRespectWrappingAndImmersiveLimit() {
		let short = ChatMessage(uname: "Viewer", text: "Hi")
		let long = ChatMessage(uname: "Viewer", text: String(repeating: "直播间消息", count: 50))
		let normal = LiveChatMode.standard(isWide: false)
		let compact = LiveChatTableViewController.estimatedHeight(long, mode: normal, width: 320)
		#expect(compact > LiveChatTableViewController.estimatedHeight(short, mode: normal, width: 320))
		#expect(compact > LiveChatTableViewController.estimatedHeight(long, mode: normal, width: 720))
		#expect(compact > LiveChatTableViewController.estimatedHeight(long, mode: .immersive, width: 320))
	}

	private func chatRows(_ chat: LiveChatTableViewController) -> Int {
		func find(_ view: UIView) -> UITableView? {
			if let table = view as? UITableView { return table }
			for subview in view.subviews {
				if let table = find(subview) { return table }
			}
			return nil
		}
		return find(chat.view)?.numberOfRows(inSection: 0) ?? -1
	}

	@Test("A burst of chat messages is coalesced and the latest messages render after the flush interval")
	func chatBurstCoalescing() async throws {
		let model = LiveRoomViewModel()
		model.chatMessages = [ChatMessage(uname: "Viewer", text: "0")]
		let chat = LiveChatTableViewController(mode: .standard(isWide: false))
		chat.bind(model, mode: .standard(isWide: false)) { _ in }
		#expect(chatRows(chat) == 1)

		let interval = LiveChatTableViewController.messageFlushInterval
		let total = 9
		let clock = ContinuousClock()
		let start = clock.now
		for index in 1..<total {
			model.chatMessages.append(ChatMessage(uname: "Viewer", text: "\(index)"))
			for _ in 0..<5 { await Task.yield() }
		}
		// Only meaningful when the burst itself finished inside one flush interval.
		if clock.now - start < interval {
			#expect(chatRows(chat) < total)
		}

		try await Task.sleep(for: interval * 5)
		for _ in 0..<100 where chatRows(chat) != total { await Task.yield() }
		#expect(chatRows(chat) == total)

		// Idle again: the next message is applied without waiting for another interval.
		model.chatMessages.append(ChatMessage(uname: "Viewer", text: "last"))
		for _ in 0..<100 where chatRows(chat) != total + 1 { await Task.yield() }
		#expect(chatRows(chat) == total + 1)
		chat.unbind()
	}

	@Test("Covered chat suspends queued rows, reconnect UI and tips until every visibility gate opens")
	func chatSuspendsUntilVisible() async throws {
		let room = LiveRoomViewModel()
		let mode = LiveChatMode.standard(isWide: false)
		let panel = LiveRoomChatPanelController(mode: mode)
		room.chatMessages = [ChatMessage(uname: "Viewer", text: "start")]
		room.activeSuperChats = [event(9, start: .now)]
		panel.bind(room, mode: mode) { _ in }
		let table = try #require(panel.children.first as? LiveChatTableViewController)
		panel.strip.pills[9]?.sendActions(for: .touchUpInside)
		for index in 0..<4 {
			room.chatMessages.append(ChatMessage(uname: "Viewer", text: "\(index)"))
			await Task.yield()
		}
		panel.bind(room, mode: mode, active: false) { _ in }
		let frozenCount = chatRows(table)
		#expect(!panel.strip.clockEnabled)
		room.connectionState = .reconnecting(attempt: 1)
		room.activeSuperChats.append(event(10, start: .now))
		room.chatMessages.append(ChatMessage(uname: "Viewer", text: "hidden"))
		try await Task.sleep(for: LiveChatTableViewController.messageFlushInterval * 2)
		#expect(chatRows(table) == frozenCount)
		#expect(panel.reconnecting.isHidden && panel.strip.pills[10] == nil)

		panel.sceneActive = false
		panel.bind(room, mode: mode) { _ in }
		#expect(chatRows(table) == frozenCount)
		panel.hasSpace = false
		panel.sceneActive = true
		#expect(chatRows(table) == frozenCount)
		panel.hasSpace = true
		#expect(chatRows(table) == room.chatMessages.count)
		#expect(panel.strip.clockEnabled && panel.strip.expandedID == 9)
		#expect(!panel.reconnecting.isHidden && panel.strip.pills[10] != nil)
		room.chatMessages.append(ChatMessage(uname: "Viewer", text: "returned"))
		for _ in 0..<100 where chatRows(table) != room.chatMessages.count { await Task.yield() }
		#expect(chatRows(table) == room.chatMessages.count)
		panel.unbind()
	}

	@Test("Rebinding or unbinding drops a pending chat flush from the previous source")
	func chatRebindDropsPendingFlush() async throws {
		let first = LiveRoomViewModel(), second = LiveRoomViewModel()
		second.chatMessages = [ChatMessage(uname: "Other", text: "a"), ChatMessage(uname: "Other", text: "b")]
		let chat = LiveChatTableViewController(mode: .standard(isWide: false))
		chat.bind(first, mode: .standard(isWide: false)) { _ in }
		#expect(chatRows(chat) == 0)

		let interval = LiveChatTableViewController.messageFlushInterval
		for index in 0..<5 {
			first.chatMessages.append(ChatMessage(uname: "Viewer", text: "\(index)"))
			for _ in 0..<5 { await Task.yield() }
		}
		chat.bind(second, mode: .standard(isWide: false)) { _ in }
		#expect(chatRows(chat) == 2)
		first.chatMessages.append(ChatMessage(uname: "Viewer", text: "late"))
		try await Task.sleep(for: interval * 5)
		#expect(chatRows(chat) == 2)

		second.chatMessages.append(ChatMessage(uname: "Other", text: "c"))
		for _ in 0..<100 where chatRows(chat) != 3 { await Task.yield() }
		#expect(chatRows(chat) == 3)
		second.chatMessages.append(ChatMessage(uname: "Other", text: "d"))
		for _ in 0..<5 { await Task.yield() }
		chat.unbind()
		try await Task.sleep(for: interval * 5)
		#expect(chatRows(chat) == 3)
	}
}

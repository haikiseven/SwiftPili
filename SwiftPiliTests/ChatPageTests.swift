import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native direct messages")
struct ChatPageTests {
	@Test func pollingRetainsHistoryAndAcceptsRecallsAndGaps() {
		let model = ChatViewModel(talkerId: 12)
		func message(_ id: Int, recalled: Bool = false) -> SessionMsgsResult.ChatMessage {
			.init(senderUid: 12, receiverId: 1, msgType: recalled ? 5 : 1, content: "message",
				  msgSeqno: id, timestamp: id * 100, msgKey: id, msgStatus: recalled ? 1 : 0)
		}
		model.mergeLatest((1...500).map { message($0) })
		let revision = model.rowsRevision
		let series = model.rowsSeries
		model.mergeLatest([message(499), message(500)])
		#expect(model.rowsRevision == revision)
		model.mergeLatest([message(500), message(501)])
		#expect(model.rowsSeries == series && model.displayRows.count == 501)
		#expect(model.displayRows.last?.previousTimestamp == 50_000)
		model.mergeLatest([message(500, recalled: true), message(501)])
		#expect(model.displayRows[499].message.msgType == 5 && model.rowsSeries != series)
		model.mergeLatest([message(505)])
		#expect(model.messages.count == 502 && model.messages.suffix(2).map(\.id) == [501, 505])
	}

	@Test("iPad chat only lifts for a keyboard covering this column", arguments: [
		CGSize(width: 744, height: 1133), CGSize(width: 1133, height: 744),
		CGSize(width: 834, height: 1194), CGSize(width: 1194, height: 834),
		CGSize(width: 1032, height: 1376), CGSize(width: 1376, height: 1032),
		CGSize(width: 375, height: 744), CGSize(width: 507, height: 834),
	])
	func padKeyboardLayout(_ size: CGSize) {
		var keyboard = CGRect.null
		let source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let page = ChatPageController(model: ChatViewModel(talkerId: 23, source: source),
									  coordinator: AppCoordinator(), keyboardFrame: { _ in keyboard })
		defer { page.tearDown() }
		page.traitOverrides.userInterfaceIdiom = .pad
		page.view.frame = CGRect(origin: .zero, size: size)
		page.applyHostEnvironment(.init(isActive: false))
		page.composer.isAuthenticated = true
		let editor = page.composer.editor
		editor.text = "草稿"
		editor.selectedRange = NSRange(location: 1, length: 0)
		let gap = UnifiedComposerMetrics.restingBottomPadding
		func layout(_ frame: CGRect) -> CGRect {
			keyboard = frame
			page.view.setNeedsLayout()
			page.view.layoutIfNeeded()
			page.view.layoutIfNeeded()
			let bar = page.composer.frame
			let history = page.list.view.frame
			#expect(history.height > 0 && history.width > 0)
			#expect(abs(history.maxY + 6 - bar.minY) < 1)
			#expect(bar.width > 0 && bar.height > 0 && page.view.bounds.contains(bar))
			#expect(page.composer.editor === editor && editor.text == "草稿")
			#expect(editor.selectedRange == NSRange(location: 1, length: 0))
			return bar
		}
		let resting = layout(.null)
		#expect(page.view.keyboardLayoutGuide.followsUndockedKeyboard)
		#expect(abs(resting.maxY + gap - page.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1)
		let height = page.list.view.bounds.height
		let docked = CGRect(x: 0, y: size.height - 290, width: size.width, height: 290)
		let elevated = layout(docked)
		#expect(abs(elevated.maxY + gap - docked.minY) < 1)
		#expect(page.list.view.bounds.height < height)
		let floating = CGRect(x: resting.midX - 150, y: resting.maxY - 260, width: 300, height: 248)
		let lifted = layout(floating)
		#expect(abs(lifted.maxY + gap - floating.minY) < 1)
		#expect(layout(floating) == lifted)
		#expect(layout(floating.offsetBy(dx: 0, dy: -220)) == resting)
		#expect(page.list.view.bounds.height == height)
		#expect(layout(floating.offsetBy(dx: -size.width, dy: 0)) == resting)
		#expect(layout(.null) == resting)
	}

	@Test func foldedDraftRestoresSelectionWithoutReplacingNewInput() throws {
		let bar = ChatComposerView()
		bar.isAuthenticated = true
		bar.editor.text = "🎧 draft"
		bar.editor.selectedRange = NSRange(location: 3, length: 2)
		let draft = try #require(bar.draft)
		bar.reset()
		bar.restore(draft)
		#expect(bar.editor.text.isEmpty)
		bar.isAuthenticated = true
		bar.restore(draft)
		#expect(bar.editor.text == draft.text && bar.editor.selectedRange == draft.selection)
		bar.editor.text = "new"
		bar.restore(draft)
		#expect(bar.editor.text == "new")
	}

	@Test func composerUsesBottomSafeAreaOnceAfterAttachment() async throws {
		let scene = try await activeMessageTestScene(needsKeyWindow: true)
		let root = try #require(scene.keyWindow?.rootViewController)
		let source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let page = ChatPageController(model: ChatViewModel(talkerId: 23, source: source), coordinator: AppCoordinator())
		let natural = root.view.safeAreaInsets.bottom
		page.applyHostEnvironment(.init(isActive: false, bottomSafeAreaInset: natural))
		root.addChild(page)
		page.view.frame = root.view.bounds
		root.view.addSubview(page.view)
		page.didMove(toParent: root)
		defer {
			page.tearDown()
			page.willMove(toParent: nil)
			page.view.removeFromSuperview()
			page.removeFromParent()
		}
		page.view.layoutIfNeeded()
		#expect(abs(page.view.safeAreaInsets.bottom - natural) < 1)
		#expect(abs(page.composer.frame.maxY + UnifiedComposerMetrics.restingBottomPadding
					- page.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1)
		for extra: CGFloat in [30, 0] {
			page.applyHostEnvironment(.init(isActive: false, bottomSafeAreaInset: natural + extra))
			page.view.layoutIfNeeded()
			#expect(abs(page.view.safeAreaInsets.bottom - natural - extra) < 1)
			#expect(abs(page.composer.frame.maxY + UnifiedComposerMetrics.restingBottomPadding
						- page.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1)
		}
	}

	@Test func sceneActivityPreservesDraftAndFocus() async throws {
		let scene = try await activeMessageTestScene(needsKeyWindow: true)
		let window = try #require(scene.keyWindow)
		let root = try #require(window.rootViewController)
		let source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let page = ChatPageController(model: ChatViewModel(talkerId: 23, source: source), coordinator: AppCoordinator())
		page.applyHostEnvironment(.init())
		// Mount in the active input window. Creating and immediately hiding a
		// second key window races the keyboard's own scene transition.
		root.addChild(page)
		page.view.frame = root.view.bounds
		root.view.addSubview(page.view)
		page.didMove(toParent: root)
		page.view.layoutIfNeeded()
		defer {
			page.tearDown()
			page.willMove(toParent: nil)
			page.view.removeFromSuperview()
			page.removeFromParent()
		}
		let activity = try #require(page.view.subviews.compactMap { $0 as? MessageSceneActivity }.first)
		page.composer.isAuthenticated = true
		let editor = page.composer.editor
		try #require(editor.window === window && !editor.bounds.isEmpty)
		try #require(editor.becomeFirstResponder())
		editor.text = "draft"
		let selection = NSRange(location: 2, length: 1)
		editor.selectedRange = selection
		activity.setActive(false)
		activity.setActive(true)
		#expect(page.composer.editor === editor)
		#expect(editor.text == "draft" && editor.selectedRange == selection)
		#expect(editor.isFirstResponder)
		page.tearDown()
		#expect(!editor.isFirstResponder && !editor.isEditable && editor.text.isEmpty)
		#expect(scene.keyWindow === window)
	}

	@Test func profileButtonIsOwnedOnlyByStandaloneChat() throws {
		let app = AppCoordinator(playbackHookProvider: { nil })
		let source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let page = ChatPageController(model: ChatViewModel(talkerId: 23, source: source), coordinator: app)
		let owner = UIViewController()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		page.viewWillAppear(false)
		page.configure(face: nil, linkContext: nil, animateScroll: false, reduceTransparency: true)
		#expect(owner.navigationItem.rightBarButtonItem == nil)
		let lifetime = ContentLinkLifetime()
		page.configure(face: nil, navigationName: "User", linkContext: lifetime.capture(),
					   animateScroll: false, reduceTransparency: true)
		let button = try #require(owner.navigationItem.rightBarButtonItem?.customView as? NavigationProfileButton)
		#expect(button.intrinsicContentSize == CGSize(width: 44, height: 44))
		#expect(button.accessibilityLabel?.contains("User") == true)
		lifetime.invalidate()
		button.sendActions(for: .touchUpInside)
		#expect(app.stack(for: .home).isEmpty)
		let replacement = UIBarButtonItem()
		owner.navigationItem.rightBarButtonItem = replacement
		page.tearDown()
		button.sendActions(for: .touchUpInside)
		#expect(owner.navigationItem.rightBarButtonItem === replacement && app.stack(for: .home).isEmpty)
	}

	@Test("Authentication takes priority over cached rows; only empty tables need full-page retries")
	func feedback() {
		func state(signedIn: Bool = true, rows: Bool = false, loaded: Bool = false,
				   attempted: Bool = true, reading: Bool = false, history: String? = nil) -> ChatPageFeedback {
			ChatPageFeedback(authenticated: signedIn, hasRows: rows, loaded: loaded, attempted: attempted,
							 reading: reading, initialFailure: "offline", historyFailure: history)
		}
		#expect(state(signedIn: false, rows: true) == .signedOut)
		#expect(state(attempted: false) == .loading)
		#expect(state(reading: true) == .loading)
		#expect(state() == .initialFailure("offline"))
		#expect(state(loaded: true) == .empty)
		#expect(state(loaded: true, history: "timeout") == .historyFailure("timeout"))
		#expect(state(rows: true, loaded: true, history: "timeout") == .content)
	}

	@Test("A stale account cannot start a conversation or restore its draft after teardown")
	func staleSession() {
		let source = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let model = ChatViewModel(talkerId: 23, source: source)
		let page = ChatPageController(model: model, coordinator: AppCoordinator())
		page.applyHostEnvironment(.init())
		page.loadViewIfNeeded()
		page.viewWillAppear(false)
		#expect(!model.isAuthenticated && !model.initialAttempted)
		#expect(page.feedback == .signedOut)
		#expect(!page.composer.editor.isEditable && !page.composer.canSend)
		#expect(page.list.parent === page)
		#expect(page.list.tableView.keyboardDismissMode == .interactive)
		#expect(page.list.tableView.numberOfRows(inSection: 0) == 0)
		page.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 680)
		page.view.layoutIfNeeded()
		#expect(page.composer.bounds.width == ReadableWidth.feed - 2 * AppSpacing.l)
		#expect(page.composer.frame.midX == page.view.bounds.midX)
		#expect(page.composer.frame.minY >= page.list.view.frame.maxY)
		page.composer.editor.text = "private"
		page.tearDown()
		page.applyHostEnvironment(.init())
		#expect(page.composer.editor.text.isEmpty && !page.composer.isAuthenticated)
	}

	@Test("Only media opens the original image, and timestamp chips require more than five minutes")
	func rows() {
		func row(_ type: Int, _ content: String, gap: Int = 300) -> ChatMessageRow {
			let message = SessionMsgsResult.ChatMessage(senderUid: 2, receiverId: 1, msgType: type,
														 content: content, msgSeqno: 9, timestamp: 1000,
														 msgKey: 10, msgStatus: 0)
			return ChatMessageRow(.init(message: message, previousTimestamp: 1000 - gap))
		}
		let photo = row(2, #"{"url":"//i0.hdslb.com/a.jpg"}"#, gap: 301)
		#expect(photo.previewURL?.absoluteString == "https://i0.hdslb.com/a.jpg")
		#expect(photo.timestampChip != nil)
		let sticker = row(6, #"{"emote_url":"https://i0.hdslb.com/b.png"}"#)
		#expect(sticker.previewURL?.lastPathComponent == "b.png")
		#expect(sticker.timestampChip == nil)
		#expect(row(1, "https://space.bilibili.com/2").previewURL == nil)
		#expect(row(5, #"{"url":"https://i0.hdslb.com/a.jpg"}"#).previewURL == nil)
		#expect(row(18, "Notice").isSystemNotice)
	}

	@Test("Blank drafts and duplicate taps are ignored, and edits during delivery survive")
	func sendDraft() async throws {
		let bar = ChatComposerView()
		bar.isAuthenticated = true
		var sent: [String] = []
		bar.sendMessage = { [weak bar] text in
			sent.append(text)
			guard let bar else { return }
			bar.editor.text = "new draft"
			bar.textViewDidChange(bar.editor)
		}
		bar.sendImage = { _, _, _ in Issue.record("Unexpected image") }
		bar.editor.text = "  \n"
		#expect(!bar.canSend)
		bar.editor.text = " hello \n"
		bar.textViewDidChange(bar.editor)
		let first = try #require(bar.send())
		#expect(bar.send() == nil)
		await first.value
		#expect(sent == ["hello"])
		#expect(bar.editor.text == "new draft" && bar.canSend)
	}

	private func provider(width: Int) -> CommentUploadImage.SendableProvider {
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let size = CGSize(width: CGFloat(width), height: 20)
		let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
			context.fill(CGRect(origin: .zero, size: size))
		}
		let provider = NSItemProvider()
		provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) { completion in
			completion(data, nil)
			return nil
		}
		return CommentUploadImage.SendableProvider(provider)
	}

	@Test func photosAndSelectionsStayWithinTheirConversationAndAccount() async throws {
		let first = ChatAccountSource(session: UUID(), revision: 1, mid: "7", isLoggedIn: true)
		let next = ChatAccountSource(session: UUID(), revision: 2, mid: "7", isLoggedIn: true)
		let drafts = ConversationDrafts()
		drafts.bind(to: first)
		let bar = ChatComposerView()
		bar.isAuthenticated = true
		let load = try #require(bar.stage([provider(width: 40)]))
		await load.value
		let photoOnly = try #require(bar.draft)
		drafts.store(photoOnly, for: 23, source: first)
		#expect(drafts.take(for: 42, source: first) == nil)
		#expect(drafts.take(for: 23, source: next) == nil)
		bar.reset()
		bar.isAuthenticated = true
		let pending = drafts.take(for: 23, source: first)
		let restored = try #require(pending)
		bar.restore(restored)
		bar.restore(restored)
		#expect(bar.photos.map(\.id) == photoOnly.photos.map(\.id) && bar.canSend)
		#expect(drafts.take(for: 23, source: first) == nil)
		bar.editor.text = "🎧 draft"
		bar.editor.selectedRange = NSRange(location: 3, length: 2)
		let composed = try #require(bar.draft)
		bar.reset()
		bar.isAuthenticated = true
		bar.restore(composed)
		#expect(bar.editor.selectedRange == composed.selection && bar.photos.count == 1)
		drafts.store(composed, for: 23, source: first)
		drafts.bind(to: next)
		drafts.store(composed, for: 23, source: first)
		#expect(drafts.take(for: 23, source: next) == nil)
		drafts.bind(to: first)
		#expect(drafts.take(for: 23, source: first) == nil)
	}

	@Test("Text goes first; a failed attachment and its successors are the only retry payload")
	func partialDelivery() async throws {
		let bar = ChatComposerView()
		bar.isAuthenticated = true
		var sent: [String] = []
		var failures = 0
		bar.onFailure = { _ in failures += 1 }
		bar.sendMessage = { sent.append($0) }
		bar.sendImage = { data, width, _ in
			#expect(data.starts(with: [0xff, 0xd8]))
			sent.append(String(width))
			if width == 60 && failures == 0 { throw URLError(.notConnectedToInternet) }
		}
		bar.editor.text = "caption"
		let load = try #require(bar.stage([provider(width: 40), provider(width: 60), provider(width: 80)]))
		#expect(!bar.canSend)
		await load.value
		#expect(bar.slots == 6)
		let first = try #require(bar.send())
		await first.value
		#expect(sent == ["caption", "40", "60"] && failures == 1)
		#expect(bar.editor.text.isEmpty && bar.photos.map(\.width) == [60, 80])
		let retry = try #require(bar.send())
		await retry.value
		#expect(sent == ["caption", "40", "60", "60", "80"])
		#expect(!bar.canSend && bar.slots == 9)
	}

	@Test("Photo limits and reset prevent pending work from leaking into another account")
	func resetDraft() async throws {
		let bar = ChatComposerView()
		bar.isAuthenticated = true
		bar.onFailure = { _ in Issue.record("Cancellation must be silent") }
		bar.sendMessage = { _ in Issue.record("Retired draft was delivered") }
		bar.sendImage = { _, _, _ in Issue.record("Retired photo was delivered") }
		let load = try #require(bar.stage((1...10).map { provider(width: $0 * 20) }))
		await load.value
		#expect(bar.photos.count == 9 && bar.slots == 0)
		#expect(bar.stage([provider(width: 20)]) == nil)
		bar.editor.text = "old draft"
		let sending = try #require(bar.send())
		bar.reset()
		await sending.value
		#expect(bar.editor.text.isEmpty && bar.photos.isEmpty && !bar.canSend)
		bar.isAuthenticated = true
		let preparing = try #require(bar.stage([provider(width: 40)]))
		bar.reset()
		await preparing.value
		#expect(bar.photos.isEmpty && !bar.canSend)
	}
}

@MainActor
struct ChatHistoryEstimateTests {
	@Test func linksAndPlainMessagesCanReplaceEachOther() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let list = ChatTableViewController()
		window.rootViewController = list
		window.isHidden = false
		defer { window.isHidden = true }
		func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
		let url = "https://www.bilibili.com/video/BV1xx411c7mD"
		for (revision, body) in ["plain", url, "再次显示普通文字"].enumerated() {
			let raw = try JSONEncoder().encode(["content": body])
			let message = SessionMsgsResult.ChatMessage(senderUid: 2, receiverId: 1, msgType: 1,
				content: String(decoding: raw, as: UTF8.self), msgSeqno: 1, timestamp: 42, msgKey: 1, msgStatus: 0)
			list.update(rows: [.init(message: message, previousTimestamp: nil)], rowsRevision: UInt64(revision),
						talkerID: 2, face: nil, myUID: 1, bubbleMaxWidth: 260, isRegularWidth: false, hasMore: false,
						isLoadingOlder: false, isReading: false, loadedOnce: true, historyFailure: nil, scrollTargetID: nil,
						animateScroll: false, onLoadOlder: {}, onRetryHistory: {}, onOpenUser: { _ in }, onOpenURL: { _ in },
						onPreviewImage: { _ in }, onRecall: { _ in })
			window.layoutIfNeeded()
			list.tableView.layoutIfNeeded()
			let cell = try #require(list.tableView.cellForRow(at: IndexPath(row: 0, section: 0)))
			let views = descendants(cell.contentView)
			if body == url {
				let text = try #require(views.compactMap { $0 as? UITextView }.first)
				#expect(text.attributedText.attribute(.link, at: 0, effectiveRange: nil) != nil)
			} else {
				#expect(!views.contains { $0 is UITextView })
				#expect(views.contains { ($0 as? UILabel)?.text == body })
			}
		}
	}

	@Test func keyboardCyclesKeepHistoryStillAndFollowTheLatestWhenPinned() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let list = ChatTableViewController()
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		host.addChild(list)
		list.view.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
		host.view.addSubview(list.view)
		list.didMove(toParent: host)
		window.layoutIfNeeded()
		let rows = (1...100).map { id -> ChatViewModel.DisplayRow in
			let message = SessionMsgsResult.ChatMessage(
				senderUid: 2, receiverId: 1, msgType: 1, content: #"{"content":"Hello"}"#,
				msgSeqno: id, timestamp: 1_700_000_000 + id, msgKey: id, msgStatus: 0
			)
			return .init(message: message, previousTimestamp: 1_699_999_999 + id)
		}
		list.update(rows: rows, talkerID: 2, face: nil, myUID: 1, bubbleMaxWidth: 260,
					isRegularWidth: false, hasMore: false, isLoadingOlder: false, isReading: false, loadedOnce: true,
					historyFailure: nil, scrollTargetID: nil, animateScroll: false, onLoadOlder: {}, onRetryHistory: {},
					onOpenUser: { _ in }, onOpenURL: { _ in }, onPreviewImage: { _ in }, onRecall: { _ in })
		let table = list.tableView
		func keyboard(_ height: CGFloat) {
			list.view.frame.size.height = 600 - height
			list.view.layoutIfNeeded()
			table.layoutIfNeeded()
		}
		keyboard(200)
		#expect(abs(table.contentOffset.y + table.bounds.height - table.adjustedContentInset.bottom - table.contentSize.height) < 1)
		keyboard(0)
		let row = IndexPath(row: 30, section: 0)
		table.scrollToRow(at: row, at: .top, animated: false)
		table.layoutIfNeeded()
		let start = table.rectForRow(at: row).minY - table.contentOffset.y
		for height: CGFloat in [200, 240, 80, 0, 200, 0] {
			keyboard(height)
			#expect(abs(table.rectForRow(at: row).minY - table.contentOffset.y - start) < 1)
		}
	}

	@Test func undisplayedHistoryKeepsTheContentHeightStableWhileScrollingUp() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let list = ChatTableViewController()
		window.rootViewController = list
		window.isHidden = false
		defer { window.isHidden = true }
		let seed = "今天看了你发的那个视频感觉剪辑节奏特别好尤其是中间转场的部分想问下用的什么软件呀 thanks for sharing"
		let rows = (0..<400).map { index -> ChatViewModel.DisplayRow in
			let text = String(repeating: seed, count: 1 + index % 5).prefix(12 + (index * 37) % 220)
			let message = SessionMsgsResult.ChatMessage(
				senderUid: index % 3 == 0 ? 1 : 2, receiverId: 1, msgType: 1, content: "{\"content\":\"\(text)\"}",
				msgSeqno: index + 1, timestamp: 1_700_000_000 + index * 140, msgKey: index + 1, msgStatus: 0
			)
			return .init(message: message, previousTimestamp: index == 0 ? nil : 1_700_000_000 + (index - 1) * 140)
		}
		list.update(rows: rows, rowsRevision: 1, talkerID: 2, face: nil, myUID: 1, bubbleMaxWidth: 260,
					isRegularWidth: false, hasMore: false, isLoadingOlder: false, isReading: false, loadedOnce: true,
					historyFailure: nil, scrollTargetID: nil, animateScroll: false, onLoadOlder: {}, onRetryHistory: {},
					onOpenUser: { _ in }, onOpenURL: { _ in }, onPreviewImage: { _ in }, onRecall: { _ in })
		window.layoutIfNeeded()
		let table = list.tableView
		table.layoutIfNeeded()
		let estimated = table.contentSize.height
		var offset = table.contentOffset.y
		var changes = 0
		var steps = 0
		var correction: CGFloat = 0
		let start = CACurrentMediaTime()
		while offset > -table.adjustedContentInset.top {
			let before = table.contentSize.height
			offset -= 200
			table.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
			table.layoutIfNeeded()
			let delta = abs(table.contentSize.height - before)
			if delta > 0.5 { changes += 1 }
			correction += delta
			steps += 1
			offset = min(offset, table.contentOffset.y)
		}
		let elapsed = CACurrentMediaTime() - start
		let measured = table.contentSize.height
		print("HistoryScroll", steps, changes, correction, measured, estimated, elapsed)
		#expect(steps > 0)
		#expect(measured > 400 * 76)
		#expect(correction < measured * 0.04)
		#expect(abs(measured - estimated) < measured * 0.02)
	}
}

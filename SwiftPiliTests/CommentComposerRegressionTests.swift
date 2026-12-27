import Foundation
import Kingfisher
import Observation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite(.serialized)
struct CommentComposerRegressionTests {
	@Test func inlineAuthorBadgeScalesWithText() {
		let regular = UITraitCollection(preferredContentSizeCategory: .large)
		let large = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
		let original = UPBadge.inlineImage(traits: regular)
		let enlarged = UPBadge.inlineImage(traits: large)
		#expect(enlarged.size.height > original.size.height)
		#expect(UPBadge.inlineImage(traits: regular).size == original.size)
	}

	private func drawerStack(onApply: @escaping () -> Void) -> CommentReplyStack {
		let root = CommentReplyRoot(make: { CommentFeedPageController() }, linksCurrent: { true }) { _, _ in
			onApply()
		}
		return .init(content: .init(presentation: CommentZoomPresentation(), root: root, destination: nil,
									ownsKeyboardSafeArea: false, onDismissed: {}),
					 reducesMotion: true, environment: .init(), parentLink: nil, defersLinks: false,
					 threadLinks: ContentLinkLifetime())
	}

	@Test func portraitDrawerCoalescesUpdatesAndEvictsOldVideo() async throws {
		let host = PortraitCommentsDrawerViewController()
		let drawer = PortraitCommentsDrawerController()
		host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		defer { host.teardown() }
		var mounted: [Int] = []
		func update(_ revision: Int, key: Int = 1) {
			host.update(.init(isPresented: true, contentKey: key, interfaceStyle: .dark,
							  reducesMotion: true, drawerController: drawer, allowsInteractiveDismissal: true,
							  onRequestBindingDismiss: {}, onDismissed: {}),
						stack: drawerStack { mounted.append(revision) })
		}
		update(1)
		let first = try #require(host.children.first as? CommentReplyNavigationController)
		#expect(first.topViewController is CommentFeedPageController)
		update(2)
		update(3)
		#expect(mounted == [1])
		for _ in 0..<100 where mounted.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
		#expect(mounted == [1, 3])
		#expect(host.children.first === first)
		drawer.allowsInteractiveDismissal = false
		update(4, key: 2)
		#expect(first.parent == nil)
		#expect(host.children.count == 1 && mounted == [1, 3, 4])
		#expect(drawer.allowsInteractiveDismissal)
	}

	@Test func portraitDrawerGuardsScrimAndInvalidatesPendingMounts() throws {
		let host = PortraitCommentsDrawerViewController()
		let drawer = PortraitCommentsDrawerController()
		var requests = 0
		var revisions: [Int] = []
		func update(_ revision: Int, key: Int = 1) {
			host.update(.init(isPresented: true, contentKey: key, interfaceStyle: .light,
							  reducesMotion: false, drawerController: drawer, allowsInteractiveDismissal: true,
							  onRequestBindingDismiss: { requests += 1 }, onDismissed: {}),
						stack: drawerStack { revisions.append(revision) })
		}
		update(1)
		update(2)
		update(3, key: 2)
		drawer.setExpanded(true, animated: false)
		#expect(revisions == [1, 3])
		let scrim = try #require(host.view.subviews.compactMap { $0 as? UIButton }.first)
		drawer.allowsInteractiveDismissal = false
		#expect(!scrim.isAccessibilityElement)
		scrim.sendActions(for: .touchUpInside)
		#expect(requests == 0 && drawer.isPresented)
		drawer.allowsInteractiveDismissal = true
		#expect(scrim.isAccessibilityElement)
		scrim.sendActions(for: .touchUpInside)
		#expect(requests == 1 && !drawer.isPresented)
		update(4, key: 2)
		drawer.allowsInteractiveDismissal = false
		drawer.dismiss()
		drawer.dismiss()
		#expect(requests == 2 && !drawer.isPresented)
		host.teardown()
		#expect(host.children.isEmpty)
	}

	@Test func ordinaryDrawerReopenCancelsPendingNavigation() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let host = CommentDrawerViewController()
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer { host.teardown(); window.isHidden = true; previous?.makeKey() }
		let presentation = CommentZoomPresentation()
		// Let the test window finish its own appearance transition before interrupting the drawer.
		try await Task.sleep(for: .milliseconds(100))
		var events: [String] = []
		func update(_ visible: Bool) {
			presentation.isPresented = visible
			host.update(.init(presentation: presentation, isPresented: visible, allowsInteractiveDismissal: true,
							  reducesMotion: true, interfaceStyle: .light, onPresentationChanged: { _ in },
							  onDismissed: { events.append("closed") }), stack: visible ? drawerStack {} : nil)
		}
		update(true)
		let first = try #require(host.children.first as? CommentReplyNavigationController)
		presentation.dismissThenPerform { events.append("stale") }
		update(false)
		update(true)
		#expect(first.parent == nil && host.children.count == 1)
		presentation.dismissThenPerform { events.append("navigate") }
		update(false)
		for _ in 0..<100 where !host.children.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
		#expect(host.children.isEmpty)
		#expect(events == ["closed", "navigate"])
	}

	@Test func portraitDrawerReusesOnlyRootAndRetiresLinks() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let host = PortraitCommentsDrawerViewController()
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer { host.teardown(); window.isHidden = true; previous?.makeKey() }
		let drawer = PortraitCommentsDrawerController()
		let intent = CommentZoomPresentation()
		let app = AppCoordinator(playbackHookProvider: { nil })
		let links = ContentLinkLifetime()
		let response = try dynamicPage([10])
		let item = try #require(response.replies?.first)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in response }))
		var opens = 0
		var dismissals = 0
		func update(_ visible: Bool, thread: Bool = false) {
			intent.isPresented = thread
			let destination = CommentReplyDestination(target: .init(oid: 123, type: 1, root: item),
				header: .init(isWideLayout: false, anchors: intent.anchors, onBack: {}, onClose: {}), retainedStore: store)
			let content = CommentReplyContent(presentation: intent, root: .init(config: .init(), linksCurrent: { true }),
				destination: thread ? destination : nil, ownsKeyboardSafeArea: false, onDismissed: {})
			let stack = CommentReplyStack(content: content, reducesMotion: true,
				environment: .init(coordinator: app, openURL: { _ in opens += 1 }), parentLink: nil,
				defersLinks: false, threadLinks: links)
			host.update(.init(isPresented: visible, contentKey: 123, interfaceStyle: .light, reducesMotion: true,
							  drawerController: drawer, allowsInteractiveDismissal: !thread,
							  onRequestBindingDismiss: {}, onDismissed: { dismissals += 1 }), stack: visible ? stack : nil)
		}
		update(true)
		let nav = try #require(host.children.first as? CommentReplyNavigationController)
		let page = try #require(nav.topViewController as? CommentFeedPageController)
		let link = try #require(page.feed.hostEnvironment.openURL)
		let url = try #require(URL(string: "https://example.org"))
		link(url)
		update(false)
		link(url)
		for _ in 0..<100 where dismissals == 0 { try await Task.sleep(for: .milliseconds(10)) }
		#expect(dismissals == 1)
		update(true)
		#expect(host.children.first === nav && nav.topViewController === page)
		link(url)
		page.feed.hostEnvironment.openURL?(url)
		#expect(opens == 2)
		update(true, thread: true)
		for _ in 0..<100 where nav.viewControllers.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
		let thread = try #require(nav.topViewController as? CommentThreadPageController)
		let threadLink = try #require(thread.feed.hostEnvironment.openURL)
		update(false)
		update(true)
		threadLink(url)
		#expect(opens == 2 && nav.parent == nil)
		let next = try #require(host.children.first as? CommentReplyNavigationController)
		#expect(next.viewControllers.count == 1 && !(next.topViewController is CommentThreadPageController))
	}

	private let dynamicSource = DynamicCommentSession.Source(dynamicID: "42", oid: 123, type: 17)

	private func dynamicPage(_ ids: [Int], end: Bool = false) throws -> CommentResult {
		let rows = try ids.map { id in
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
			""".utf8))
		}
		var result = CommentResult(replies: rows, page: .init(count: 4, num: nil, size: nil), cursorIsEnd: end)
		if !end { result.nextPage = .wbi(number: 2, offset: "next") }
		return result
	}

	private func configuration(
		_ draft: SingleDraftCommentComposer,
		post: @escaping @MainActor (SingleDraftCommentComposer.Post) async -> SingleDraftCommentComposer.Outcome = { _ in .accepted }
	) -> CommentFeedPageController.Composer {
		draft.configuration(bezelAware: false, reduceTransparency: true, animated: false,
							isCurrent: { true }, isVisible: { true }, post: post)
	}

	@Test func singleDraftRetiresEditorButKeepsAdmittedPicturesUntilSourceChanges() throws {
		let draft = SingleDraftCommentComposer()
		let reply = try #require(try dynamicPage([42]).replies?.first)
		draft.open(replyingTo: reply)
		let editor = configuration(draft).panel
		editor.onTextChange("draft")
		let caret = NSRange(location: 2, length: 1)
		editor.onSelectionChange(caret)
		let scope = try #require(editor.uploadScope)
		let batch = try #require(scope.prepare(origin: draft.context))
		editor.onCollapse()
		#expect(!draft.isExpanded && scope.admits(batch))
		let photo = ComposedPicture(imgSrc: "https://example.com/1.png", width: 10, height: 10)
		editor.onPicturesChange([photo])
		scope.owner.finish(batch)
		let launcher = configuration(draft)
		launcher.expand()
		editor.onTextChange("obsolete")
		editor.onSelectionChange(.init(location: 0, length: 0))
		editor.onCancelReply?()
		editor.onSend()
		editor.onCollapse()
		#expect(draft.isExpanded && !draft.submission.isSending)
		#expect(draft.text == "draft" && draft.replyTarget?.rpid == 42)
		#expect(configuration(draft).panel.savedSelection == caret && draft.pictures == [photo])
		let pending = try #require(scope.prepare(origin: draft.context))
		draft.resetSource()
		launcher.expand()
		editor.onPicturesChange([photo])
		#expect(!scope.admits(pending) && !draft.isExpanded && draft.pictures.isEmpty)
		#expect(configuration(draft).panel.savedSelection == nil && draft.replyTarget == nil)
	}

	@Test(arguments: [true, false])
	func singleDraftRejectsDuplicateSendAndPreservesNewEdits(accepted: Bool) async throws {
		let draft = SingleDraftCommentComposer()
		draft.open()
		draft.text = " first "
		var requests: [String] = []
		let panel = configuration(draft) { request in
			requests.append(request.message)
			await Task.yield()
			draft.text = "new draft"
			return accepted ? .accepted : .failed("late failure")
		}.panel
		panel.onSend()
		panel.onSend()
		#expect(draft.submission.isSending)
		for _ in 0..<100 where draft.submission.isSending { await Task.yield() }
		#expect(requests == ["first"])
		#expect(!draft.submission.isSending && draft.isExpanded && draft.error == nil)
		#expect(draft.text == "new draft" && draft.context.replacementEpoch == 0)
	}

	@Test func singleDraftClearsOnlyAnAcceptedUnchangedReply() async throws {
		let draft = SingleDraftCommentComposer()
		draft.open(replyingTo: try #require(try dynamicPage([27]).replies?.first))
		draft.text = "message"
		let old = configuration(draft) { _ in .failed("rejected") }.panel
		old.onSelectionChange(.init(location: 1, length: 2))
		old.onSend()
		for _ in 0..<100 where draft.submission.isSending { await Task.yield() }
		#expect(draft.error == "rejected" && draft.text == "message" && draft.isExpanded)
		configuration(draft) { post in
			#expect(post.target == 27 && post.message == "message")
			return .accepted
		}.panel.onSend()
		for _ in 0..<100 where draft.submission.isSending { await Task.yield() }
		#expect(!draft.isExpanded && draft.text.isEmpty && draft.replyTarget == nil && draft.error == nil)
		#expect(draft.context.replacementEpoch == 1 && configuration(draft).panel.savedSelection == nil)
		#expect(old.uploadScope?.isCurrent() == false)
		draft.open()
		draft.text = "old source"
		configuration(draft) { _ in
			draft.resetSource()
			draft.open()
			draft.text = "other episode"
			return .accepted
		}.panel.onSend()
		for _ in 0..<100 where draft.submission.isSending { await Task.yield() }
		#expect(draft.context.sourceRevision == 1 && draft.context.replacementEpoch == 0)
		#expect(draft.isExpanded && draft.text == "other episode")
	}

	@Test func dynamicPageOwnsLauncherAndDismissesOnlyFromBody() throws {
		let session = DynamicCommentSession(source: dynamicSource)
		let page = DynamicCommentPageController(session: session)
		defer { page.tearDown() }
		let draft = SingleDraftCommentComposer()
		let anchors = CommentZoomAnchors()
		func render(_ width: CGFloat, visible: Bool = true) {
			page.view.frame = CGRect(x: 0, y: 0, width: width, height: 800)
			page.apply(.init(session), rows: nil, composerVisible: visible, environment: .init(), anchors: anchors,
					   composer: visible ? configuration(draft) : nil, onClose: {})
			page.view.layoutIfNeeded()
		}
		render(390)
		let dock = try #require(page.dock)
		let button = try #require(findSubview(in: dock, ofType: UIButton.self))
		let panel = dock.panel
		#expect(dock.frame.width == 390 && page.dismissArea.isHidden)
		page.additionalSafeAreaInsets = .init(top: 0, left: 42, bottom: 0, right: 10)
		render(390)
		let safe = page.view.safeAreaLayoutGuide.layoutFrame
		#expect(dock.frame.minX == safe.minX && dock.frame.maxX == safe.maxX)
		#expect(page.header?.frame.minX == safe.minX)
		page.additionalSafeAreaInsets = .zero
		button.sendActions(for: .touchUpInside)
		render(1100)
		#expect(draft.isExpanded && !page.dismissArea.isHidden && page.dock?.panel === panel)
		#expect(dock.frame.width == ReadableWidth.feed && dock.frame.midX == 550)
		let header = try #require(page.header)
		#expect(abs(page.dismissArea.frame.minY - header.frame.maxY) < 1)
		page.dismissArea.sendActions(for: .touchUpInside)
		render(390)
		#expect(!draft.isExpanded && page.dismissArea.isHidden && dock.panel === panel)
		render(390, visible: false)
		button.sendActions(for: .touchUpInside)
		#expect(page.dock == nil && dock.superview == nil && !draft.isExpanded)
	}

	@Test @MainActor func sharedToastContentFitsAndClearsProgress() throws {
		let content = ToastContentView()
		content.configure(.init(text: "Posting", style: .progress))
		let spinner = try #require(content.arrangedSubviews.compactMap { $0 as? UIActivityIndicatorView }.first)
		let icon = try #require(content.arrangedSubviews.compactMap { $0 as? UIImageView }.first)
		#expect(spinner.isAnimating && icon.isHidden)
		let compact = content.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		content.configure(.init(text: String(repeating: "Something went wrong. ", count: 8), style: .warning))
		#expect(!spinner.isAnimating && spinner.isHidden)
		#expect(!icon.isHidden && icon.tintColor == .systemOrange)
		let wrapped = content.systemLayoutSizeFitting(CGSize(width: 180, height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		#expect(wrapped.width == 180 && wrapped.height > compact.height)
		let label = try #require(content.arrangedSubviews.compactMap { $0 as? UILabel }.first)
		content.configure(nil)
		#expect(label.text == nil && icon.isHidden && icon.image == nil)
		content.configure(.init(text: "Loading", style: .progress))
		content.configure(nil)
		#expect(!spinner.isAnimating && icon.image == nil)
	}

	@Test func nativeToastTracksDockAndDoesNotInterceptTaps() throws {
		let page = CommentFeedPageController()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		let draft = SingleDraftCommentComposer()
		let message = ToastMessage(text: "Posting", style: .progress)
		func apply(_ inset: CGFloat, composer: Bool, toast: ToastMessage?) {
			page.apply(config: .init(), environment: .init(), header: nil, locating: false,
					   bottomInset: inset, composer: composer ? configuration(draft) : nil, toast: toast)
			page.view.layoutIfNeeded()
		}
		apply(10, composer: true, toast: message)
		let dock = try #require(page.dock)
		let toast = try #require(findSubview(in: page.view, ofType: NativeToastView.self))
		#expect(!toast.isUserInteractionEnabled && toast.frame.maxY == dock.frame.minY - 10)
		#expect(findSubview(in: toast, ofType: UIActivityIndicatorView.self)?.isAnimating == true)
		apply(34, composer: true, toast: message)
		#expect(toast.frame.maxY == dock.frame.minY - 10)
		apply(34, composer: false, toast: .init(text: "Done", style: .success))
		#expect(toast.frame.maxY == 766 && page.dock == nil)
		#expect(findSubview(in: toast, ofType: UIActivityIndicatorView.self)?.isAnimating == false)
		apply(0, composer: false, toast: nil)
		#expect(toast.superview == nil)
	}

	@MainActor private final class DeferredPage {
		private let (requests, sender) = AsyncStream<CheckedContinuation<CommentResult, Never>>.makeStream()
		func load() async -> CommentResult {
			await withCheckedContinuation { sender.yield($0) }
		}
		func next() async throws -> CheckedContinuation<CommentResult, Never> {
			var iterator = requests.makeAsyncIterator()
			let pending = await iterator.next()
			return try #require(pending)
		}
	}

	@Test func widePanelOpensAndReturnsFromRepliesTwice() async throws {
		try await exerciseReplyTransitions(wide: true)
	}

	@Test func compactDrawerKeepsRepliesOpaqueDuringPushAndPop() async throws {
		try await exerciseReplyTransitions(wide: false)
	}

	private func exerciseReplyTransitions(wide: Bool) async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		let navigation = CommentReplyNavigationController()
		navigation.usesPanelWidth = wide
		host.addChild(navigation)
		host.view.addSubview(navigation.view)
		navigation.view.frame = CGRect(x: 0, y: 40, width: 360, height: 600)
		navigation.didMove(toParent: host)
		defer { navigation.retire(); window.isHidden = true; previous?.makeKey() }

		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":70,"oid":123,"mid":8888,"rcount":4,"like":0,"ctime":1700000000,
		"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
		""".utf8))
		let response = try dynamicPage([1, 2, 3, 4], end: true)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in response }))
		let intent = CommentZoomPresentation()
		let links = ContentLinkLifetime()
		let item = UIKitCommentFeedItem(comment: comment) {
			CommentRowView(comment: comment, bypassContentFilter: true, onViewThread: { _ in intent.isPresented = true })
		}
		let root = CommentReplyRoot(config: .init(items: [item]), linksCurrent: { true })
		let destination = CommentReplyDestination(target: .init(oid: 123, type: 1, root: comment),
			header: .init(isWideLayout: wide, anchors: intent.anchors,
						  onBack: { intent.dismissThenPerform {} }, onClose: {}), retainedStore: store)
		let surface: UIColor = wide ? .clear : .secondarySystemGroupedBackground
		func render() {
			let content = CommentReplyContent(presentation: intent, root: root,
				destination: intent.isPresented ? destination : nil, ownsKeyboardSafeArea: !wide,
				allowsEmbeddedInteractivePop: wide, onDismissed: {})
			navigation.apply(.init(content: content, reducesMotion: false, environment: .init(),
				parentLink: nil, defersLinks: false, threadLinks: links, presentsThreadUndo: true))
		}
		render()
		window.makeKeyAndVisible()
		let page = try #require(navigation.topViewController as? CommentFeedPageController)
		// The video panel may appear inside a parent transition. UIKit sends
		// willShow for the existing root without completing a navigation operation.
		navigation.delegate?.navigationController?(navigation, willShow: page, animated: true)
		for _ in 0..<2 {
			window.layoutIfNeeded()
			let button = try #require(findSubview(in: page.view, ofType: UIControl.self) {
				$0.accessibilityIdentifier == "comment.allReplies"
			})
			button.sendActions(for: .touchUpInside)
			try #require(intent.isPresented)
			render()
			let thread = try #require(navigation.topViewController as? CommentThreadPageController)
			#expect(thread.view.backgroundColor == surface)
			// The drawer can refresh the same thread while both pages are onscreen.
			render()
			#expect(thread.view.backgroundColor == surface)
			for _ in 0..<200 where navigation.transitionCoordinator != nil || store.replies.count != 4 {
				try await Task.sleep(for: .milliseconds(10))
			}
			#expect(store.replies.count == 4)
			#expect(navigation.transitionCoordinator == nil)
			#expect(navigation.topViewController is CommentThreadPageController)
			let back = try #require(intent.anchors.backControl as? UIControl)
			back.sendActions(for: .touchUpInside)
			#expect(thread.view.backgroundColor == surface)
			for _ in 0..<200 where !page.view.isUserInteractionEnabled {
				try await Task.sleep(for: .milliseconds(10))
			}
			#expect(navigation.topViewController === page && page.view.isUserInteractionEnabled)
			render()
		}
	}

	@Test func nativeReplyStackReusesPagesAndRetiresLinks() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let navigation = UINavigationController()
		let stack = CommentReplyStack.Coordinator()
		navigation.delegate = stack
		navigation.setNavigationBarHidden(true, animated: false)
		let intent = CommentZoomPresentation()
		let links = ContentLinkLifetime()
		let app = AppCoordinator(playbackHookProvider: { nil })
		var events: [String] = []
		let configuration = CommentReplyZoomConfiguration(reducesMotion: true, ownsKeyboardSafeArea: true,
			allowsEmbeddedInteractivePop: false, onDismissed: { events.append("dismiss") })
		let root = CommentReplyRoot(config: .init(), linksCurrent: { true })
		let environment = CommentFeedEnvironment(coordinator: app, openURL: { _ in events.append("root") })
		let response = try dynamicPage([1, 2])
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in response }))
		func update(_ item: CommentResult.CommentItem?) {
			let destination = item.map { item in
				CommentReplyDestination(target: .init(oid: 123, type: 1, root: item),
					header: .init(isWideLayout: false, anchors: intent.anchors, onBack: {}, onClose: {}),
					retainedStore: store, openLink: { _, context in
						if context.isCurrent() { events.append("thread-\(item.rpid)") }
					})
			}
			stack.update(navigation: navigation, intent: intent, configuration: configuration, root: root,
						 destination: destination, environment: environment, parentLink: nil, defersLinks: false,
						 threadLinks: links)
		}
		defer { stack.retire(); window.isHidden = true; previous?.makeKey() }
		update(nil)
		window.rootViewController = navigation
		window.makeKeyAndVisible()
		let page = try #require(navigation.topViewController as? CommentFeedPageController)
		let oldRootLink = try #require(page.feed.hostEnvironment.openURL)
		let external = try #require(URL(string: "https://example.org"))
		let url = try #require(URL(string: "https://www.bilibili.com/video/av123"))
		oldRootLink(external)
		let first = try #require(try dynamicPage([10]).replies?.first)
		let second = try #require(try dynamicPage([20]).replies?.first)
		intent.isPresented = true
		update(first)
		let thread = try #require(navigation.topViewController as? CommentThreadPageController)
		#expect(navigation.viewControllers.count == 2 && page.view.accessibilityElementsHidden)
		let oldLink = try #require(thread.feed.hostEnvironment.openURL)
		update(first)
		oldLink(url)
		update(second)
		oldLink(url)
		#expect(navigation.topViewController === thread)
		let currentLink = try #require(thread.feed.hostEnvironment.openURL)
		currentLink(url)
		intent.dismissThenPerform { events.append("after") }
		currentLink(url)
		// Even a nonanimated push can still be awaiting didShow when dismissal is requested.
		for _ in 0..<100 where !events.contains("after") { try await Task.sleep(for: .milliseconds(10)) }
		#expect(events.contains("after"), "Navigation did not settle: \(events)")
		update(nil)
		oldRootLink(external)
		#expect(navigation.topViewController === page && page.view.isUserInteractionEnabled)
		#expect(!page.view.accessibilityElementsHidden)
		let newRootLink = try #require(page.feed.hostEnvironment.openURL)
		newRootLink(external)
		stack.retire()
		newRootLink(external)
		#expect(events == ["root", "thread-10", "thread-20", "dismiss", "after", "root"])
	}

	@Test func nativeThreadTracksRepliesAndRetiresOldCallbacks() async throws {
		let root = try #require(try dynamicPage([10]).replies?.first)
		let response = try dynamicPage([1, 2, 3, 4])
		let context = CommentThreadStore.Context(oid: 123, root: root, type: 1)
		var fetches = 0
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in fetches += 1; return response }))
		let content = CommentThreadContent(thread: store, threadContext: context)
		let page = CommentThreadPageController()
		page.update(content, environment: .init())
		#expect(page.feed.config.headerItems.count == 2 && page.feed.config.skeletonCount == 4)
		_ = await store.loadMore(in: context)
		for _ in 0..<100 where (page.feed.config.rows?.comments.count ?? 0) != 4 { try await Task.sleep(for: .milliseconds(5)) }
		#expect(page.feed.config.rows?.comments.map(\.rpid) == [1, 2, 3, 4])
		let oldRefresh = try #require(page.feed.config.onRefresh)
		store.removeReply(rpid: 2)
		for _ in 0..<100 where (page.feed.config.rows?.comments.count ?? 0) != 3 { try await Task.sleep(for: .milliseconds(5)) }
		#expect(page.feed.config.rows?.comments.map(\.rpid) == [1, 3, 4])
		let next = CommentThreadContent(thread: CommentThreadStore(), threadContext: context)
		page.update(next, environment: .init())
		_ = await oldRefresh()
		#expect(fetches == 1 && content.editor.isRetired && !next.editor.isRetired)
		#expect((page.feed.config.rows?.comments ?? []).isEmpty && page.feed.config.skeletonCount == 4)
		page.tearDown()
		#expect(next.editor.isRetired && !next.navigationAllowsInteraction)
	}

	@Test func threadNavigationAndEditorLifetimesAreIndependentOfDrafts() throws {
		let root = try #require(try dynamicPage([10]).replies?.first)
		let store = CommentThreadStore()
		let navigation = CommentThreadNavigationSession()
		let content = CommentThreadContent(thread: store, threadContext: .init(oid: 123, root: root, type: 1),
										   navigationSession: navigation)
		store.commentText = "retained reply"
		let editor = content.editor
		editor.focus.request()
		let first = editor.focus.command?.id
		editor.focus.dismiss()
		#expect(!editor.isExpanded && content.navigationAllowsInteraction)
		editor.focus.request()
		#expect(editor.isExpanded && first != editor.focus.command?.id)
		navigation.end()
		#expect(content.composerConfiguration() == nil && !content.navigationAllowsInteraction)
		#expect(!editor.isExpanded && store.commentText == "retained reply")
	}

	@Test func nativeFeedTracksInsetPolicyAndPreferredTextSize() {
		let page = CommentFeedPageController()
		defer { page.tearDown() }
		let env = CommentFeedEnvironment(snapshot: .init(colorScheme: .dark, dynamicTypeSize: .accessibilityExtraLarge))
		for ignores in [true, false, true] {
			page.apply(config: .init(ignoresBottomSafeArea: ignores), environment: env,
					   header: nil, locating: false, bottomInset: 34)
			#expect(page.feed.additionalSafeAreaInsets.bottom == (ignores ? 34 : 0))
			#expect(page.feed.overrideUserInterfaceStyle == .dark)
			#expect(page.feed.traitOverrides.preferredContentSizeCategory == .accessibilityExtraLarge)
		}
	}

	@Test func threadPageLoadsOnlyWhileVisibleAndRetargetsWithoutRefetching() async throws {
		let first = try dynamicPage([1, 2]), second = try dynamicPage([3, 4])
		let root = try #require(try dynamicPage([10]).replies?.first)
		let context = CommentThreadStore.Context(oid: 123, root: root, type: 1)
		var pages = [Int]()
		let store = CommentThreadStore(requests: .init(getReplies: { _, page in
			pages.append(page)
			return page == 1 ? first : second
		}))
		let page = CommentFeedPageController()
		defer { page.tearDown() }
		func apply(_ target: Int) {
			page.apply(config: .init(), environment: .init(), header: nil, locating: false,
					   bottomInset: 0,
					   thread: .init(store: store, context: context, target: target))
		}
		apply(3)
		await Task.yield()
		#expect(pages.isEmpty)
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		for _ in 0..<100 where page.feed.config.highlightedItemID == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(page.feed.config.highlightedItemID == AnyHashableSendable(3))
		#expect(page.progress == nil)
		apply(3)
		#expect(page.feed.config.scrollToItemID == AnyHashableSendable(3))
		apply(10)
		for _ in 0..<100 where page.feed.config.highlightedItemID == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(page.feed.config.highlightedItemID == AnyHashableSendable(10))
		#expect(pages == [1, 2])
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		#expect(page.feed.config.highlightedItemID == nil)
	}

	@Test func threadLoaderDropsLateResponseAfterExit() async throws {
		let deferred = DeferredPage(), result = try dynamicPage([1, 2])
		let root = try #require(try dynamicPage([10]).replies?.first)
		let store = CommentThreadStore(requests: .init(getReplies: { _, _ in await deferred.load() }))
		let context = CommentThreadStore.Context(oid: 123, root: root, type: 1)
		var updates = 0
		let loader = CommentThreadLoader(.init(store: store, context: context, target: 2)) { updates += 1 }
		loader.start()
		let pending = try await deferred.next()
		loader.stop()
		pending.resume(returning: result)
		for _ in 0..<100 where store.isLoading { try await Task.sleep(for: .milliseconds(10)) }
		#expect(!store.isLoading && store.replies.isEmpty)
		#expect(loader.highlighted == nil && updates == 0)
	}

	@Test func threadLoaderWaitsForManualRetryAfterFailure() async throws {
		let result = try dynamicPage([1, 2])
		let root = try #require(try dynamicPage([10]).replies?.first)
		var attempts = 0
		let store = CommentThreadStore(requests: .init(getReplies: { (_, _) async throws(BiliError) -> CommentResult in
			attempts += 1
			if attempts == 1 { throw .apiError(code: -1, message: "fixture") }
			return result
		}))
		let context = CommentThreadStore.Context(oid: 123, root: root, type: 1)
		let loader = CommentThreadLoader(.init(store: store, context: context, target: 2)) {}
		defer { loader.stop() }
		loader.start()
		for _ in 0..<100 where store.loadFeedback.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(store.loadFeedback.failure == .initial && attempts == 1)
		let request = try #require(store.prepareRetry(in: context))
		await store.perform(request)
		for _ in 0..<100 where loader.highlighted == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(loader.located == 2 && loader.highlighted == 2)
		#expect(attempts == 2)
	}

	@Test func dynamicCommentsIgnoreOldSortAndDismissedRequests() async throws {
		let deferred = DeferredPage()
		let old = try dynamicPage([1])
		let latest = try dynamicPage([2])
		let session = DynamicCommentSession(source: dynamicSource) { _, _, _ in await deferred.load() }
		let page = DynamicCommentPageController(session: session)
		let first = try #require(session.start())
		#expect(session.start() == nil)
		let firstResponse = try await deferred.next()
		let sort = try #require(session.refresh(sort: .latest))
		let sortedResponse = try await deferred.next()
		sortedResponse.resume(returning: latest)
		await sort.value
		firstResponse.resume(returning: old)
		await first.value
		#expect(session.comments.map(\.rpid) == [2])
		#expect(session.sort == .latest)
		let pending = try #require(session.refresh(sort: .top))
		let late = try await deferred.next()
		page.tearDown()
		late.resume(returning: old)
		await pending.value
		#expect(session.comments.map(\.rpid) == [2])
		#expect(session.sort == .latest && !session.isLoading)
		#expect(session.refresh() == nil)
	}

	@Test func dynamicCommentsRetryFailedPageAndRejectOldLineage() async throws {
		let first = try dynamicPage([1, 1, 2])
		let last = try dynamicPage([2, 3, 3, 4], end: true)
		var pages: [Int] = []
		let session = DynamicCommentSession(source: dynamicSource) { (_, sort, page) async throws(BiliError) -> CommentResult in
			pages.append(page.number)
			if sort == .latest || pages == [1, 2] { throw .apiError(code: -1, message: "fixture") }
			return page == .first ? first : last
		}
		await session.start()?.value
		let lineage = try #require(session.lineage)
		#expect(session.comments.map(\.rpid) == [1, 2])
		await session.loadNext(lineage: lineage)?.value
		#expect(session.feedback.failure == .pagination)
		await session.retry(lineage: lineage)?.value
		#expect(session.comments.map(\.rpid) == [1, 2, 3, 4])
		#expect(!session.hasMore && session.feedback.failure == nil)
		#expect(session.loadNext(lineage: lineage) == nil)
		await session.refresh(sort: .latest)?.value
		#expect(session.sort == .top && session.feedback.failure == .refresh)
		#expect(session.comments.count == 4 && session.lineage == lineage)
		await session.refresh()?.value
		session.remove(1, lineage: lineage)
		#expect(session.loadNext(lineage: lineage) == nil)
		#expect(session.comments.count == 2 && session.total == 4)
		session.remove(1, lineage: session.lineage)
		#expect(session.comments.map(\.rpid) == [2] && session.total == 3)
		#expect(pages == [1, 2, 2, 1, 1])
	}

	@Test func dynamicPageShowsUnavailableAndReplacesSkeletonsOnFailure() async {
		let anchors = CommentZoomAnchors()
		let missing = DynamicCommentSession(source: nil)
		let unavailable = DynamicCommentPageController(session: missing)
		unavailable.apply(.init(missing), rows: nil, composerVisible: false, environment: .init(), anchors: anchors, onClose: {})
		#expect(unavailable.children.isEmpty && missing.start() == nil)
		#expect(unavailable.view.subviews.contains { $0 is UIContentUnavailableView })
		unavailable.tearDown()

		let session = DynamicCommentSession(source: dynamicSource) { (_, _, _) async throws(BiliError) -> CommentResult in
			throw .apiError(code: -1, message: "fixture")
		}
		let old = DynamicCommentPageController(session: session)
		let page = DynamicCommentPageController(session: session)
		old.tearDown()
		func render() {
			page.apply(.init(session), rows: nil, composerVisible: true, environment: .init(), anchors: anchors, onClose: {})
		}
		render()
		#expect(page.feed.parent === page && page.header?.superview === page.view)
		#expect(anchors.header == nil && anchors.closeControl != nil)
		#expect(page.feed.config.skeletonCount == 6 && !page.feed.config.hasFooter)
		await session.start()?.value
		render()
		#expect(session.feedback.failure == .initial)
		#expect(page.feed.config.skeletonCount == 0 && page.feed.config.hasFooter)
		page.tearDown()
		#expect(anchors.closeControl == nil)
	}

	@Test func articleActionsKeepOffsetAndUpdateButtonsOnlyForSameArticle() throws {
		let model = ArticleReaderViewModel()
		let controller = UIKitCommentFeedViewController()
		let cell = UIKitCommentFeedCell()
		func configure(_ id: Int) throws -> UIScrollView {
			let url = try #require(URL(string: "https://www.bilibili.com/read/cv\(id)"))
			let actions = NativeArticleActions(model: model, source: nil, url: url)
			let item = UIKitCommentFeedItem(id: "article-actions", fingerprint: actions,
				updateNativeView: { actions.update($0, model: model) }, nativeView: { actions.makeView(model: model) })
			controller.apply(config: .init(headerItems: [item]), environment: .init(), externalBottomSafeAreaInset: 0)
			controller.configureNativeCell(cell, for: .header(item.id))
			cell.frame = CGRect(x: 0, y: 0, width: 180, height: 48)
			cell.layoutIfNeeded()
			return try #require(cell.contentView.subviews.first { $0 is UIScrollView } as? UIScrollView)
		}
		let bar = try configure(1)
		let stack = try #require(bar.subviews.first { $0 is UIStackView } as? UIStackView)
		let like = try #require(stack.arrangedSubviews.first as? UIButton)
		like.isHighlighted = true
		#expect(abs(like.alpha - 0.6) < 0.0001)
		like.isHighlighted = false
		#expect(like.alpha == 1)
		bar.contentOffset.x = 24
		model.liked = true
		model.likeCount = 42
		let updated = try configure(1)
		#expect(updated === bar)
		#expect(updated.contentOffset.x == 24)
		#expect(like.accessibilityValue == FormatUtils.viewCount(42))
		#expect(like.accessibilityTraits.contains(.selected))
		#expect(stack.arrangedSubviews.count == 4)
		let other = try configure(2)
		#expect(other !== bar)
		#expect(other.contentOffset.x == 0)
	}

	@Test func commentPollChangesInvalidateFingerprint() throws {
		func fingerprint(_ title: String, _ count: Int) throws -> UIKitCommentItemFingerprint {
			let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":1,"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"Author","avatar":""},
			"content":{"message":"Body","vote":{"id":4,"title":"\(title)","cnt":\(count)}}}
			""".utf8))
			return UIKitCommentItemFingerprint(comment)
		}
		let old = try fingerprint("Original", 1)
		let renamed = try fingerprint("New", 1)
		let updated = try fingerprint("Original", 2)
		#expect(old != renamed)
		#expect(old != updated)
	}

	@Test func nativeFeedDecorationKeepsHeaderFooterAndBoundaryHeights() throws {
		func block() -> UIView {
			let view = UIView()
			view.heightAnchor.constraint(equalToConstant: 40).isActive = true
			return view
		}
		let items = (0...2).map { UIKitCommentFeedItem(id: $0, fingerprint: $0, nativeView: block) }
		let controller = UIKitCommentFeedViewController()
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let scale = scene.screen.scale
		let pixel = 1 / scale
		let window = UIWindow(windowScene: scene)
		controller.apply(config: UIKitCommentFeedConfiguration(
			headerItems: [items[1]], items: items, nativeFooter: block,
			highlightedItemID: items[1].id, showsItemDividers: true, dividerLeadingInset: 32, itemSpacing: 10
		), environment: CommentFeedEnvironment(snapshot: .init(displayScale: scale)), externalBottomSafeAreaInset: 0)
		let cell = UIKitCommentFeedCell()
		func content(_ key: CommentFeedCellKey) throws -> UIView {
			controller.configureNativeCell(cell, for: key)
			let config = try #require(cell.contentConfiguration as? NativeCommentChromeConfiguration)
			let view = config.makeView()
			window.addSubview(view)
			let size = view.systemLayoutSizeFitting(CGSize(width: 288, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
			view.frame = CGRect(origin: .zero, size: size)
			view.layoutIfNeeded()
			return view
		}
		let first = try content(.item(items[0].id))
		let middle = try content(.item(items[1].id))
		let last = try content(.item(items[2].id))
		let header = try content(.header(items[1].id))
		let footer = try content(.footer)
		#expect(abs(first.bounds.height - (48 + pixel)) < 0.001)
		#expect(abs(middle.bounds.height - (56 + pixel)) < 0.001)
		#expect(last.bounds.height == 48)
		#expect(header.bounds.height == 40 && footer.bounds.height == 40)
		let fill = try #require(middle.subviews.first { $0.layer.cornerRadius == AppRadius.control })
		#expect(fill.frame == CGRect(x: -6, y: 2, width: 300, height: 52))
		#expect(!fill.isUserInteractionEnabled)
		let divider = try #require(middle.subviews.first { $0.backgroundColor == .separator })
		#expect(divider.frame.origin == CGPoint(x: 32, y: 56))
		#expect(divider.frame.width == 256 && abs(divider.frame.height * scale - 1) < 0.001)
		controller.configureNativeCell(cell, for: .item(AnyHashableSendable(-1)))
		#expect(cell.contentConfiguration == nil)
	}

	@Test func nativeFeedUpdatesChangedContentAndPreviousPageBoundary() throws {
		let controller = UIKitCommentFeedViewController()
		func label(_ text: String) -> UILabel {
			let label = UILabel()
			label.text = text
			return label
		}
		func item(_ id: Int, _ revision: Int) -> UIKitCommentFeedItem {
			UIKitCommentFeedItem(id: id, fingerprint: revision, nativeView: { label("Row \(id), revision \(revision)") })
		}
		let old = UIKitCommentFeedConfiguration(headerItems: [item(0, 0)], items: [item(1, 0), item(2, 0)],
			nativeFooter: { label("Loading") }, footerFingerprint: AnyHashableSendable(0), showsItemDividers: true)
		let new = UIKitCommentFeedConfiguration(headerItems: [item(0, 1)], items: [item(1, 1), item(2, 0), item(3, 0)],
			nativeFooter: { label("End") }, footerFingerprint: AnyHashableSendable(1), showsItemDividers: true)
		controller.apply(config: old, environment: .init(), externalBottomSafeAreaInset: 0)
		let input = CommentFeedSnapshotDiffInput(oldConfig: old, newConfig: new, oldEnv: .init(), newEnv: .init(),
			oldOrderedIDs: controller.orderedItemIDs, oldItemByID: controller.itemByID, oldHeaderByID: controller.headerByID)
		controller.apply(config: new, environment: .init(), externalBottomSafeAreaInset: 0)
		let keys = controller.computeReconfigureKeys(input)
		#expect(keys.contains(.header(old.headerItems[0].id)))
		#expect(keys.contains(.item(old.items[0].id)))
		#expect(keys.contains(.item(old.items[1].id)))
		#expect(keys.contains(.footer))
		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":1,"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
		"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
		""".utf8))
		let row = UIKitCommentFeedItem(comment: comment, nativeRow: { CommentRowView(comment: comment) })
		let other = UIKitCommentFeedItem(id: row.id, fingerprint: row.fingerprint, nativeView: { label("Placeholder") })
		#expect(row.needsUpdate(from: other))
		#expect(!row.needsUpdate(from: row))
		controller.view.frame = CGRect(x: 0, y: 0, width: 350, height: 600)
		controller.view.layoutIfNeeded()
		func display(_ item: UIKitCommentFeedItem) throws -> UICollectionViewCell {
			controller.apply(config: .init(items: [item]), environment: .init(), externalBottomSafeAreaInset: 0)
			controller.collectionView.layoutIfNeeded()
			return try #require(controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)))
		}
		let chrome = try display(other)
		#expect(chrome.contentConfiguration is NativeCommentChromeConfiguration)
		let commentCell = try display(row)
		#expect(commentCell.contentConfiguration is NativeCommentCellConfiguration)
		#expect(commentCell.reuseIdentifier != chrome.reuseIdentifier)
		#expect(try display(other).contentConfiguration is NativeCommentChromeConfiguration)
	}

	@Test func coverDrawerUsesAvailableWidth() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let window = UIWindow(windowScene: scene)
		guard window.traitCollection.shellUsesVerticalBar, DeviceCapability.supportsOrientationLock(for: window) else { return }
		let previous = scene.keyWindow
		let owner = UIViewController()
		let host = CommentDrawerViewController()
		window.rootViewController = owner
		window.overrideUserInterfaceStyle = .dark
		window.makeKeyAndVisible()
		let area = UIView(frame: window.bounds.divided(atDistance: window.bounds.width * 9 / 16, from: .minYEdge).remainder)
		owner.view.addSubview(area)
		host.mountDrawer(in: owner, container: area)
		defer { host.teardown(); window.isHidden = true; previous?.makeKey() }
		let fixture = CommentDrawerFixture()
		fixture.isLoading = false
		let comments = try (1...6).map { id in
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":12,"ctime":1700000000,
			"member":{"mid":"8888","uname":"测试用户 \(id)","avatar":""},"content":{"message":"外屏上看视频时，评论区的长句会在靠近右边缘的位置自然换行。"}}
			""".utf8))
		}
		let draft = SingleDraftCommentComposer()
		let composer = draft.configuration(bezelAware: true, reduceTransparency: true, animated: false,
										   isCurrent: { true }, isVisible: { true }, post: { _ in .accepted })
		let presentation = CommentZoomPresentation()
		presentation.isPresented = true
		let content = CommentDrawerFixtureContent(presentation: presentation, fixture: fixture,
												  comments: comments, composer: composer).content
		host.update(.init(presentation: presentation, isPresented: true, allowsInteractiveDismissal: true,
						  reducesMotion: true, interfaceStyle: .dark, onPresentationChanged: { _ in }, onDismissed: {}),
					stack: .init(content: content, reducesMotion: true, environment: .init(), parentLink: nil,
								 defersLinks: false, threadLinks: ContentLinkLifetime()))
		try await Task.sleep(for: .milliseconds(400))
		window.layoutIfNeeded()
		let nav = try #require(host.children.first as? CommentReplyNavigationController)
		let page = try #require(nav.topViewController as? CommentFeedPageController)
		let image = UIGraphicsImageRenderer(bounds: page.view.bounds).pngData { context in
			page.view.traitCollection.performAsCurrent {
				UIColor.systemBackground.setFill()
				context.fill(page.view.bounds)
			}
			page.view.drawHierarchy(in: page.view.bounds, afterScreenUpdates: true)
		}
		Attachment.record(image, named: "cover.png")
		let cell = try #require(page.feed.collectionView.visibleCells.first)
		#expect(cell.frame.midX == window.bounds.midX)
		#expect(cell.bounds.width == page.feed.measuredColumnWidth(for: window.bounds.width, safeAreaInsets: .zero))
		#expect(page.header?.bounds.width == window.bounds.width)
		let target = CGPoint(x: window.bounds.maxX - 44, y: window.bounds.maxY - max(14, window.safeAreaInsets.bottom) - 30)
		let button = try #require(window.hitTest(target, with: nil) as? UIButton)
		let dock = try #require(page.dock)
		#expect(button.isDescendant(of: dock))
		button.sendActions(for: .touchUpInside)
		#expect(draft.isExpanded)
	}

	@Test func openingFullCommentListSizesNativeRowsAndFooter() async throws {
		let scene = try await activeMessageTestScene()
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		defer { window.isHidden = true; previous?.makeKey() }
		let comments = try (1...12).map { id in
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"评论作者","avatar":""},"content":{"message":"评论正文 \(id)"}}
			""".utf8))
		}
		let presentation = CommentZoomPresentation()
		let fixture = CommentDrawerFixture()
		let root = UIHostingController(rootView: CommentZoomContainer(
			presentation: presentation,
			destination: { CommentDrawerFixtureContent(presentation: presentation, fixture: fixture, comments: comments).content },
			onPresentationChanged: { _ in }
		)
		.padding(.top, 210)
		.environment(AppCoordinator(playbackHookProvider: { nil })))
		window.rootViewController = root
		window.makeKeyAndVisible()
		presentation.isPresented = true
		try await Task.sleep(for: .milliseconds(400))
		window.layoutIfNeeded()
		let collection = try #require(findSubview(in: window, ofType: UICollectionView.self))
		#expect(collection.numberOfItems(inSection: 0) == 6)
		fixture.isLoading = false
		for _ in 0..<150 {
			if collection.numberOfSections > 1, collection.numberOfItems(inSection: 0) == comments.count,
			   collection.numberOfItems(inSection: 1) == 1 { break }
			try await Task.sleep(for: .milliseconds(10))
		}
		try #require(collection.numberOfItems(inSection: 0) == comments.count)
		try #require(collection.numberOfSections > 1)
		try #require(collection.numberOfItems(inSection: 1) == 1)
		window.layoutIfNeeded()
		collection.layoutIfNeeded()
		let first = IndexPath(item: 0, section: 0)
		let firstCell = try #require(collection.cellForItem(at: first))
		#expect(firstCell.bounds.height > 0)
		#expect(firstCell.contentView.accessibilityIdentifier == "comment.row")
		let footerIndex = IndexPath(item: 0, section: 1)
		collection.scrollToItem(at: footerIndex, at: .bottom, animated: false)
		collection.layoutIfNeeded()
		let footer = try #require(collection.cellForItem(at: footerIndex))
		let more = try #require(findSubview(in: footer, ofType: UIButton.self))
		#expect(footer.bounds.height >= 44)
		more.sendActions(for: .touchUpInside)
		#expect(fixture.moreCount == 1)
	}

	@Test func hotCommentsCardDistinguishesAnUnavailablePageFromAnEmptyPage() throws {
		let view = HotCommentsCardView()
		let failed = String(localized: "Couldn't load comments.")
		let empty = String(localized: "No Comments Yet")
		view.configure(model: .init(comments: [], total: 3, isLoading: false, loadFailed: true)) {}
		#expect(findSubview(in: view, ofType: UILabel.self) { $0.text == failed } != nil)
		let button = try #require(findSubview(in: view, ofType: UIButton.self))
		#expect(button.accessibilityValue?.contains(failed) == true)
		view.configure(model: .init(comments: [], total: 3, isLoading: false)) {}
		#expect(findSubview(in: view, ofType: UILabel.self) { $0.text == empty } != nil)
		#expect(findSubview(in: view, ofType: UILabel.self) { $0.text == failed } == nil)
		#expect(button.accessibilityValue?.contains(failed) == false)
	}

	@Test func hotCommentsCardResizesAndReplacesActions() throws {
		let view = HotCommentsCardView()
		func height(_ target: UIView) -> CGFloat {
			target.systemLayoutSizeFitting(CGSize(width: 248, height: 0), withHorizontalFittingPriority: .required,
										 verticalFittingPriority: .fittingSizeLevel).height
		}
		view.configure(model: .init(comments: [], total: 1, isLoading: true)) {}
		let single = height(view)
		view.configure(model: .init(comments: [], total: 2, isLoading: true)) {}
		let double = height(view)
		#expect(single > 44)
		#expect(double >= single + 28)
		view.configure(model: .init(comments: [], total: 1, isLoading: true)) {}
		#expect(height(view) == single)
		let comments = try #require(try dynamicPage([1, 2, 3]).replies)
		let model = HotCommentsCardView.Model(comments: comments, total: 3, isLoading: false)
		#expect(model.previews.map(\.id) == [1, 2])
		var actions: [Int] = []
		view.configure(model: model) { actions.append(1) }
		let button = try #require(findSubview(in: view, ofType: UIButton.self))
		#expect(button.accessibilityValue?.contains("Author: Body") == true)
		let loaded = height(view)
		#expect(loaded >= single + 28)
		view.configure(model: model) { actions.append(2) }
		button.sendActions(for: .touchUpInside)
		view.reset()
		button.sendActions(for: .touchUpInside)
		#expect(actions == [2])
		let cell = UIKitVideoHotCommentsCardCell()
		cell.configure(model: model) { actions.append(3) }
		#expect(abs(height(cell.contentView) - loaded) < 1)
		let embedded = try #require(findSubview(in: cell, ofType: HotCommentsCardView.self))
		let cellButton = try #require(findSubview(in: embedded, ofType: UIButton.self))
		cellButton.sendActions(for: .touchUpInside)
		cell.prepareForReuse()
		cellButton.sendActions(for: .touchUpInside)
		#expect(actions == [2, 3])
		cell.configure(model: .init(comments: [], total: 1, isLoading: true, horizontalInset: 16)) {}
		#expect(abs(height(cell.contentView) - single) < 1)
	}

	@Test func nativeCommentFitsDisclosureBeforeDisplayAndResizesOnExpansion() throws {
		let message = Array(repeating: "A long comment line for the native collection view.", count: 12).joined(separator: " ")
		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":501,"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
		"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"\(message)"}}
		""".utf8))
		let cell = UIKitCommentFeedCell()
		cell.contentConfiguration = NativeCommentCellConfiguration(
			row: CommentRowView(comment: comment), openURL: { _ in }, openProfile: { _ in }, initialWidth: 288
		)
		func fittedHeight(width: CGFloat) -> CGFloat {
			let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
			attributes.size = CGSize(width: width, height: 132)
			return cell.preferredLayoutAttributesFitting(attributes).size.height
		}
		let collapsed = fittedHeight(width: 288)
		let menu = try #require(findSubview(in: cell.contentView, ofType: UIButton.self) {
			$0.accessibilityLabel == String(localized: "More comment actions")
		})
		#expect(menu.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) == CGSize(width: 44, height: 44))
		#expect(menu.showsMenuAsPrimaryAction && menu.menu != nil)
		let more = try #require(findSubview(in: cell.contentView, ofType: UIButton.self) {
			$0.title(for: .normal) == String(localized: "View Full Text")
		})
		#expect(!more.isHidden)
		#expect(fittedHeight(width: 288) == collapsed)
		more.sendActions(for: .touchUpInside)
		#expect(more.isHidden)
		let expanded = fittedHeight(width: 288)
		#expect(expanded > collapsed)
		#expect(fittedHeight(width: 390) < expanded)
	}

	@Test func fastNativeCommentScrollKeepsRowsLaidOutAndDefersPagination() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let controller = UIKitCommentFeedViewController()
		defer {
			controller.tearDown()
			window.isHidden = true
			previous?.makeKey()
		}
		let items = try (1...72).map { id in
			let body = String(repeating: "A mixed-length comment for fast scrolling. ", count: 1 + id % 14)
			let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"\(body)"}}
			""".utf8))
			return UIKitCommentFeedItem(comment: comment, nativeRow: { CommentRowView(comment: comment) })
		}
		var paginationCount = 0
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: items, showsItemDividers: true, onWillDisplayItemAt: { _ in paginationCount += 1 }
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
		window.rootViewController = controller
		window.makeKeyAndVisible()
		window.layoutIfNeeded()
		let collection = controller.collectionView
		collection.layoutIfNeeded()
		#expect(collection.numberOfItems(inSection: 0) == items.count)
		for index in stride(from: 6, to: items.count - 1, by: 6) {
			collection.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
			collection.layoutIfNeeded()
			try await Task.sleep(for: .milliseconds(12))
			#expect(!collection.visibleCells.isEmpty)
			for cell in collection.visibleCells {
				#expect(cell.bounds.height > 0 && cell.bounds.width.isFinite)
			}
		}
		let last = IndexPath(item: items.count - 1, section: 0)
		collection.scrollToItem(at: last, at: .bottom, animated: false)
		collection.layoutIfNeeded()
		let lastCell = try #require(collection.cellForItem(at: last))
		let countBeforeDisplayPass = paginationCount
		controller.collectionView(collection, willDisplay: lastCell, forItemAt: last)
		controller.collectionView(collection, willDisplay: lastCell, forItemAt: last)
		#expect(paginationCount == countBeforeDisplayPass)
		try await Task.sleep(for: .milliseconds(50))
		#expect(paginationCount == countBeforeDisplayPass + 1)
		#expect(collection.cellForItem(at: last) === lastCell)
	}

	@Test func invalidNativeCellHeightUsesTheCollectionEstimate() {
		let cell = UIKitCommentFeedCell()
		let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
		attributes.size = CGSize(width: 350, height: 80)
		cell.contentConfiguration = NativeCommentChromeConfiguration {
			let content = UIView()
			content.heightAnchor.constraint(equalToConstant: 3_000_000).isActive = true
			return content
		}
		#expect(cell.preferredLayoutAttributesFitting(attributes).size == CGSize(width: 350, height: 80))
		cell.contentConfiguration = NativeCommentChromeConfiguration {
			let content = UIView()
			content.heightAnchor.constraint(equalToConstant: 70).isActive = true
			return content
		}
		#expect(cell.preferredLayoutAttributesFitting(attributes).size == CGSize(width: 350, height: 70))
	}

	@Test func threadPageKeepsFeedAndLimitsComposerDismissalToList() throws {
		let page = CommentFeedPageController()
		let draft = SingleDraftCommentComposer()
		draft.open()
		let anchors = CommentZoomAnchors()
		let next = CommentZoomAnchors()
		var actions: [String] = []
		page.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
		let feed = page.feed.collectionView
		page.apply(config: .init(ignoresBottomSafeArea: true), environment: .init(),
				   header: .thread(.init(isWideLayout: false, anchors: anchors, onBack: { actions.append("old") },
										 onClose: { actions.append("close") })),
				   locating: true, bottomInset: 34, composer: configuration(draft))
		page.view.layoutIfNeeded()
		let header = try #require(page.header)
		let back = try #require(anchors.backControl as? UIButton)
		let close = try #require(anchors.closeControl as? UIButton)
		#expect(header.frame.height > 44)
		let gap = header.frame.maxY - page.feed.view.frame.minY
		#expect(abs(gap) <= 1 / page.view.traitCollection.displayScale)
		#expect(page.dismissArea.frame == page.feed.view.frame && !page.dismissArea.isHidden)
		#expect(page.progress?.isUserInteractionEnabled == false)
		#expect(page.feed.additionalSafeAreaInsets.bottom == 34)
		page.dismissArea.sendActions(for: .touchUpInside)
		#expect(!draft.isExpanded)
		close.sendActions(for: .touchUpInside)
		page.apply(config: .init(), environment: .init(),
				   header: .thread(.init(isWideLayout: true, anchors: next, onBack: { actions.append("back") }, onClose: {})),
				   locating: false, bottomInset: 0)
		page.view.layoutIfNeeded()
		#expect(anchors.header == nil && anchors.closeControl == nil && anchors.backControl == nil)
		#expect(next.header === header && next.backControl === back && next.closeControl == nil)
		#expect(close.isHidden && page.progress == nil && page.dismissArea.isHidden)
		back.sendActions(for: .touchUpInside)
		page.dismissArea.sendActions(for: .touchUpInside)
		#expect(actions == ["close", "back"])
		page.apply(config: .init(), environment: .init(), header: nil, locating: false, bottomInset: 0)
		page.view.layoutIfNeeded()
		#expect(next.header == nil && next.backControl == nil && page.header == nil)
		#expect(page.feed.collectionView === feed && page.feed.view.frame == page.view.bounds)
		page.tearDown()
	}

	@Test func nativeHeaderTracksDrawerRegionsAndReplacesHandlers() throws {
		let header = NativeCommentSheetHeader()
		let anchors = CommentZoomAnchors()
		var actions: [String] = []
		header.update(total: 38, sort: .latest, style: .drawer, anchors: anchors,
					  cinematic: true, reduceTransparency: true,
					  onSelect: { _ in actions.append("sort") }, onClose: { actions.append("old") })
		header.frame = CGRect(x: 0, y: 0, width: 320, height: 72)
		header.layoutIfNeeded()
		let close = try #require(anchors.closeControl as? UIButton)
		let sort = try #require(anchors.sortControl as? CommentSortControl)
		let count = try #require(findSubview(in: header, ofType: UILabel.self, matching: { $0.text == "38" }))
		#expect(anchors.isDismissalOrigin(CGPoint(x: 50, y: 10), in: header))
		for control in [close as UIView, sort] {
			let rect = control.convert(control.bounds, to: header)
			#expect(!anchors.isDismissalOrigin(CGPoint(x: rect.midX, y: rect.midY), in: header))
		}
		let next = CommentZoomAnchors()
		header.update(total: 0, sort: nil, style: .portrait(compact: true), anchors: next,
					  cinematic: false, reduceTransparency: true,
					  onSelect: nil, onClose: { actions.append("new") })
		#expect(anchors.header == nil && anchors.closeControl == nil && anchors.sortControl == nil)
		#expect(next.header == nil && next.closeControl === close)
		#expect(count.isHidden && sort.isHidden)
		close.sendActions(for: .touchUpInside)
		#expect(actions == ["new"])
		header.detach()
		#expect(next.closeControl == nil)
	}

	@Test func commentSortHeaderKeepsCloseGlyphCompactAndTappable() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		defer { window.isHidden = true; previous?.makeKey() }
		var closeCount = 0
		let anchors = CommentZoomAnchors()
		let header = CommentSheetListHeader(total: 38, sortSelection: .latest, anchors: anchors,
										   onSelectSort: { _ in }, onClose: { closeCount += 1 })
		let host = CommentFeedPageController()
		let draft = SingleDraftCommentComposer()
		host.apply(config: .init(), environment: .init(), header: .sheet(header), locating: false,
				   bottomInset: 0, composer: configuration(draft))
		defer { host.tearDown() }
		window.rootViewController = host
		window.overrideUserInterfaceStyle = .light
		window.makeKeyAndVisible()
		try await Task.sleep(for: .milliseconds(80))
		window.layoutIfNeeded()

		let close = try #require(anchors.closeControl as? NativeCommentHeaderButton)
		let sort = try #require(findSubview(in: window, ofType: CommentSortControl.self))
		#expect(close.bounds.size == CGSize(width: 44, height: 44))
		#expect(close.accessibilityLabel == String(localized: "Close comments"))
		let glyph = close.glyphView
		#expect(glyph.image != nil)
		#expect(glyph.frame == CGRect(x: 14, y: 14, width: 16, height: 16))
		let closeFrame = close.convert(close.bounds, to: window)
		let sortFrame = sort.convert(sort.bounds, to: window)
		#expect(closeFrame.minX > sortFrame.maxX)
		#expect(abs(closeFrame.midY - sortFrame.midY) < 1)
		#expect(window.hitTest(CGPoint(x: closeFrame.midX, y: closeFrame.midY), with: nil) === close)
		close.sendActions(for: .touchUpInside)
		#expect(closeCount == 1)

		draft.open()
		host.apply(config: .init(), environment: .init(), header: .sheet(header), locating: false,
				   bottomInset: 0, composer: configuration(draft))
		try await Task.sleep(for: .milliseconds(80))
		#expect(host.presentedViewController == nil)
		let overlay = try #require(host.children.compactMap { $0 as? CommentComposerOverlayController }.first)
		#expect(overlay.isMountedInHost)
		#expect(overlay.childForStatusBarHidden == nil && overlay.childForStatusBarStyle == nil)
		#expect(overlay.prefersStatusBarHidden == host.prefersStatusBarHidden)
		let bodyPoint = host.feed.view.convert(CGPoint(x: 20, y: 30), to: host.view)
		let bodyHit = host.view.hitTest(bodyPoint, with: nil)
		#expect(bodyHit != nil && (bodyHit === host.dismissArea || bodyHit?.isDescendant(of: overlay.view) == true))
	}

	@Test func nativeCommentCellsSizeLongTextAndShowNativeReplies() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		defer { window.isHidden = true; previous?.makeKey() }
		let message = String(repeating: "评论正文用于检查换行和完整展开。", count: 24)
		let urls = (1...4).map { "https://example.com/comment-fixture-\($0).png" }
		let pictures = urls.map { "{\"img_src\":\"\($0)\"}" }.joined(separator: ",")
		let items = urls.compactMap { URL(string: $0).map { UIKitDynamicDrawGridView.MediaItem(url: $0) } }
		let requests = UIKitDynamicDrawGridView.coverRequests(for: items, availableWidth: 240,
			maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true, scale: scene.traitCollection.displayScale)
		for (index, request) in requests.enumerated() {
			let url = try #require(request.url)
			let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
				let colors: [UIColor] = [.systemTeal, .systemOrange, .systemIndigo, .systemMint]
				colors[index].setFill()
				context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
				UIColor.white.withAlphaComponent(0.7).setFill()
				context.cgContext.fillEllipse(in: CGRect(x: 26, y: 24, width: 26, height: 26))
				context.cgContext.fill(CGRect(x: 22, y: 63, width: 52, height: 7))
			}
			ImageCache.default.store(image, forKey: url.cacheKey,
									 processorIdentifier: DownsamplingImageProcessor(size: request.requestBox).identifier,
									 toDisk: false, completionHandler: nil)
		}
		let data = Data("""
		{"rpid":701,"oid":123,"mid":8888,"rcount":1,"like":10,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"评论作者","avatar":""},"content":{"message":"\(message)","pictures":[\(pictures)]},
		 "replies":[{"rpid":702,"oid":123,"mid":9999,"rcount":0,"like":0,"ctime":1700000000,
		 "member":{"mid":"9999","uname":"回复作者","avatar":""},"content":{"message":"楼中楼内容"}}]}
		""".utf8)
		let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
		var openedRpid: Int?
		let controller = UIViewController()
		window.rootViewController = controller
		window.makeKeyAndVisible()
		let config = NativeCommentCellConfiguration(row: CommentRowView(
			comment: root, upMid: 9999, bypassContentFilter: true, onOpenReply: { _, rpid in openedRpid = rpid }
		), openURL: { _ in }, openProfile: { _ in }, highlighted: true)
		window.overrideUserInterfaceStyle = .light
		if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
		controller.view.backgroundColor = .systemBackground
		let cell = UICollectionViewCell(frame: CGRect(x: 24, y: 104, width: 288, height: 400))
		controller.view.addSubview(cell)
		cell.contentConfiguration = config
		cell.layoutIfNeeded()
		let row = try #require(cell.contentView.subviews.first { $0.accessibilityIdentifier == "comment.row" }
							  ?? (cell.contentView.accessibilityIdentifier == "comment.row" ? cell.contentView : nil))
		let measured = row.systemLayoutSizeFitting(CGSize(width: 288, height: 0), withHorizontalFittingPriority: .required,
												   verticalFittingPriority: .fittingSizeLevel)
		#expect(measured.height > 120)
		cell.frame.size.height = measured.height
		cell.layoutIfNeeded()
		let grid = try #require(descendants(of: row, type: UIKitDynamicDrawGridView.self).first)
		#expect(grid.subviews.map(\.frame) == [
			CGRect(x: 0, y: 0, width: 78, height: 78), CGRect(x: 81, y: 0, width: 78, height: 78),
			CGRect(x: 0, y: 81, width: 78, height: 78), CGRect(x: 81, y: 81, width: 78, height: 78),
		])
		let labels = descendants(of: row, type: UILabel.self)
		let body = try #require(labels.first { $0.text?.hasPrefix("评论正文") == true }?.attributedText)
		let preview = try #require(labels.first { $0.text?.contains("楼中楼内容") == true })
		let reply = try #require(preview.attributedText)
		let isRegular = row.traitCollection.horizontalSizeClass == .regular
		#expect((body.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == (isRegular ? 16 : 15))
		#expect((reply.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == (isRegular ? 15 : 14))
		#expect(reply.attribute(.attachment, at: "回复作者 ".utf16.count, effectiveRange: nil) is NSTextAttachment)
		let author = try #require(descendants(of: row, type: UILabel.self).first { $0.text == "评论作者" })
		cell.removeFromSuperview()
		controller.view.addSubview(cell)
		cell.layoutIfNeeded()
		// Reattaching a configured row must not rebuild its author and media hierarchy.
		#expect(descendants(of: row, type: UILabel.self).contains { $0 === author })
		let open = try #require(preview.accessibilityCustomActions?.first)
		#expect(openedRpid == nil)
		let handler = try #require(open.actionHandler)
		#expect(handler(open))
		#expect(openedRpid == 702)
		let more = try #require(descendants(of: row, type: UIButton.self).first { $0.title(for: .normal) == String(localized: "View Full Text") && !$0.isHidden })
		more.sendActions(for: .touchUpInside)
		row.layoutIfNeeded()
		let expanded = row.systemLayoutSizeFitting(CGSize(width: 288, height: 0), withHorizontalFittingPriority: .required,
												   verticalFittingPriority: .fittingSizeLevel)
		#expect(expanded.height > measured.height)
	}

	@Test(arguments: [nil, CGSize(width: 900, height: 500), CGSize(width: 300, height: 500), CGSize(width: 300, height: 1500)] as [CGSize?])
	func nativeCommentSingleImageKeepsLegacySizing(pixelSize: CGSize?) {
		let expected = CommentMediaMetrics.gridGeometry(count: 1, singlePixelSize: pixelSize, width: 240)
		let native = UIKitDynamicDrawGridView.computeLayout(count: 1, firstPixelSize: pixelSize,
			availableWidth: 240, maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true)
		#expect(native.frames == expected.frames)
		#expect(native.totalHeight == expected.size.height)
		if pixelSize == nil { #expect(native.frames.first?.size == CGSize(width: 156, height: 156)) }
	}

	private func descendants<V: UIView>(of view: UIView, type: V.Type) -> [V] {
		view.subviews.flatMap { child in (child as? V).map { [$0] } ?? [] }
			+ view.subviews.flatMap { descendants(of: $0, type: type) }
	}

	@MainActor private final class Activation { var isCurrent = true }

	@Test func replyDraftsKeepTextSelectionAndLateUploadTogether() throws {
		let drafts = CommentComposerDrafts(sessionGeneration: UUID())
		let first = drafts[1]
		let second = drafts[2]
		let firstActivation = Activation()
		let firstEditor = first.access(id: first.id, isStored: { true }, isEditorCurrent: { firstActivation.isCurrent })
		firstEditor.text = "First reply"
		let caret = NSRange(location: 5, length: 0)
		firstEditor.selection = caret
		let scope = firstEditor.uploadScope
		let batch = try #require(scope.prepare(origin: scope.context))
		firstActivation.isCurrent = false
		let secondEditor = second.access(id: second.id, isStored: { true }, isEditorCurrent: { true })
		#expect(secondEditor.text.isEmpty)
		#expect(secondEditor.selection == nil)
		#expect(secondEditor.pictures.isEmpty)
		secondEditor.text = "Second reply"

		firstEditor.text = "Stale editor"
		firstEditor.selection = nil
		#expect(scope.admits(batch))
		let picture = ComposedPicture(imgSrc: "https://example.com/first.png", width: 10, height: 10)
		firstEditor.pictures.append(picture)
		scope.owner.finish(batch)

		let reopened = drafts[1].access(id: first.id, isStored: { true }, isEditorCurrent: { true })
		#expect(reopened.text == "First reply")
		#expect(reopened.selection == caret)
		#expect(reopened.pictures == [picture])
		#expect(secondEditor.pictures.isEmpty)
		#expect(secondEditor.text == "Second reply")
	}

	@Test func newerEditsAndOtherDraftsAreIndependentOfAnEarlierSend() throws {
		let drafts = CommentComposerDrafts(sessionGeneration: UUID())
		let first = drafts[1]
		let second = drafts[2]
		first.updateText("Sending this version")
		let started = first.submission.begin()
		let attempt = try #require(started)
		second.updateText("Another draft")
		#expect(first.submission.canApply(attempt))
		first.updateText("Keep my new text")
		#expect(!first.submission.canApply(attempt))
		first.finishSubmission(attempt)
		#expect(!first.submission.isSending)
		#expect(second.text == "Another draft")
	}

	@Test func retiredDraftAndOldAccountCannotWritePictures() throws {
		let first = CommentComposerDraft()
		let account = Activation()
		let access = first.access(id: first.id, isStored: { account.isCurrent }, isEditorCurrent: { true })
		let scope = access.uploadScope
		let batch = try #require(scope.prepare(origin: scope.context))
		account.isCurrent = false
		let picture = ComposedPicture(imgSrc: "https://example.com/old.png", width: 10, height: 10)
		access.pictures.append(picture)
		#expect(first.pictures.isEmpty)
		#expect(!scope.admits(batch))
		account.isCurrent = true
		first.renewIdentity()
		#expect(!scope.admits(batch))
		#expect(!access.isEditorCurrent())
	}

	@Test func dismissSupersedesAPendingFocusRequest() throws {
		let focus = CommentComposerFocus()
		focus.request()
		let original = try #require(focus.command)
		#expect(original.action == .request)
		focus.dismiss()
		#expect(focus.command?.action == .dismiss)
		#expect(focus.command != original)
		focus.request()
		#expect(focus.command?.action == .request)
		#expect(focus.command != original)
	}

	private func panelConfig(draft: CommentComposerDraft, caret: Int = 1,
							 deadline: Date? = nil, failure: CommentSendFailure? = nil,
							 send: @escaping () -> Void = {}, check: @escaping () -> Void = {}) -> CommentComposerPanelConfiguration {
		let access = draft.access(id: draft.id, isStored: { true }, isEditorCurrent: { true })
		return CommentComposerPanelConfiguration(
			text: "same", pictures: [], placeholder: "Comment", replyBanner: nil,
			isSending: false, sendError: nil, sendFeedback: failure.map { .init(failure: $0) },
			cooldownDeadline: deadline, focusCommand: nil, autoFocusOnAppear: false,
			reduceTransparency: true, uploadScope: access.uploadScope, isInteractionCurrent: { true },
			savedSelection: NSRange(location: caret, length: 0), readPictures: { [] },
			onTextChange: { access.text = $0 }, onPicturesChange: { _ in },
			onSelectionChange: { access.selection = $0 }, onCancelReply: nil,
			onCollapse: {}, onSend: send, onCheckDelivery: check
		)
	}

	@Test func panelCooldownFollowsLatestDeadlineWithoutRewritingEditor() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let window = UIWindow(windowScene: scene)
		let panel = CommentComposerPanelView(frame: CGRect(x: 0, y: 0, width: 360, height: 220))
		window.addSubview(panel)
		defer { panel.tearDown() }
		let draft = CommentComposerDraft()
		let send = try #require(findSubview(in: panel, ofType: UIButton.self) { $0.accessibilityIdentifier == "commentComposer.send" })
		panel.apply(panelConfig(draft: draft, deadline: .now.addingTimeInterval(0.05)))
		#expect(!send.isEnabled)
		panel.apply(panelConfig(draft: draft, deadline: .now.addingTimeInterval(60)))
		try await Task.sleep(for: .milliseconds(90))
		#expect(!send.isEnabled)
		panel.textView.selectedRange = NSRange(location: 2, length: 1)
		panel.apply(panelConfig(draft: draft, deadline: .now.addingTimeInterval(0.05)))
		for _ in 0..<100 where !send.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
		#expect(send.isEnabled)
		#expect(panel.textView.text == "same")
		#expect(panel.textView.selectedRange == NSRange(location: 2, length: 1))
		var checks = 0
		let check = try #require(findSubview(in: panel, ofType: UIButton.self) { $0.accessibilityIdentifier == "commentComposer.checkDelivery" })
		panel.apply(panelConfig(draft: draft, failure: .unconfirmed, check: { checks += 1 }))
		#expect(!send.isEnabled && !check.isHidden)
		check.sendActions(for: .touchUpInside)
		panel.apply(panelConfig(draft: draft, failure: .authentication, check: { checks += 1 }))
		#expect(!send.isEnabled && check.isHidden)
		check.sendActions(for: .touchUpInside)
		#expect(checks == 1)
	}

	@Test func nativeDockReusesPanelOnlyWithinSourceAndAccount() throws {
		let dock = CommentComposerDockView(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
		let first = CommentComposerDraft(), second = CommentComposerDraft()
		var account = UUID(), source = CommentComposerUploadOwner.SourceIdentity(owner: UUID(), sourceRevision: 1)
		var opens = 0, sends = 0
		func update(_ draft: CommentComposerDraft, _ caret: Int) {
			dock.apply(panelConfig(draft: draft, caret: caret, send: { sends += 1 }), source: source,
					   session: account, expanded: false, horizontal: 16,
					   style: .light, animated: false, onExpand: { opens += 1 })
			dock.layoutIfNeeded()
		}
		update(first, 1)
		let original = dock.panel
		let oldSend = try #require(findSubview(in: original, ofType: UIButton.self) { $0.accessibilityIdentifier == "commentComposer.send" })
		#expect(original.textView.selectedRange.location == 1)
		#expect(!dock.point(inside: CGPoint(x: 130, y: 24), with: nil))
		let launcher = try #require(findSubview(in: dock, ofType: CommentComposerDockView.LauncherView.self))
		launcher.semanticContentAttribute = .forceRightToLeft
		update(second, 3)
		#expect(dock.panel === original)
		#expect(original.textView.selectedRange.location == 3)
		#expect(dock.point(inside: CGPoint(x: 40, y: 24), with: nil))
		let button = try #require(findSubview(in: launcher, ofType: UIButton.self))
		button.sendActions(for: .touchUpInside)
		account = UUID()
		update(second, 3)
		let replacement = dock.panel
		#expect(original !== replacement && original.dockSlot == nil)
		oldSend.sendActions(for: .touchUpInside)
		#expect(sends == 0)
		source = .init(owner: source.owner, sourceRevision: 2)
		update(second, 3)
		#expect(replacement !== dock.panel)
		dock.tearDown()
		button.sendActions(for: .touchUpInside)
		#expect(opens == 1)
	}

	@Test func panelInsertsAtCaretAndClampsOutOfBoundsRanges() {
		let panel = CommentComposerPanelView()
		var text = "前半后半"
		var selection = NSRange(location: 2, length: 0)
		panel.apply(CommentComposerPanelConfiguration(
			text: text,
			pictures: [],
			placeholder: "写评论…",
			replyBanner: nil,
			isSending: false,
			sendError: nil,
			sendFeedback: nil,
			cooldownDeadline: nil,
			focusCommand: nil,
			autoFocusOnAppear: false,
			reduceTransparency: false,
			uploadScope: nil,
			isInteractionCurrent: { true },
			savedSelection: selection,
			readPictures: { [] },
			onTextChange: { text = $0 },
			onPicturesChange: { _ in },
			onSelectionChange: { selection = $0 },
			onCancelReply: nil,
			onCollapse: {},
			onSend: {},
			onCheckDelivery: nil
		))
		#expect(panel.textView.selectedRange == selection)

		panel.insertAtCaret("[doge]")
		#expect(text == "前半[doge]后半")
		#expect(selection == NSRange(location: 8, length: 0))
		#expect(panel.textView.selectedRange == NSRange(location: 8, length: 0))

		panel.insertAtCaret("@测试 ")
		#expect(text == "前半[doge]@测试 后半")
		#expect(selection == NSRange(location: 12, length: 0))

		#expect(CommentInputTextView.clampedRange(NSRange(location: NSNotFound, length: 0), length: 4) == NSRange(location: 4, length: 0))
		#expect(CommentInputTextView.clampedRange(NSRange(location: 99, length: 5), length: 4) == NSRange(location: 4, length: 0))
	}

	@Test func floatingKeyboardOnlyMovesTheCoveredCommentColumn() throws {
		for size in [CGSize(width: 1133, height: 744), CGSize(width: 1194, height: 834),
					 CGSize(width: 1376, height: 1032)] {
			let bounds = CGRect(origin: .zero, size: size)
			let safe = bounds.inset(by: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0))
			let bar = CGRect(x: safe.maxX - 400, y: safe.maxY - 128, width: 380, height: 120)
			let floating = CGRect(x: bar.minX + 30, y: safe.maxY - 300, width: 320, height: 260)
			let docked = CGRect(x: 0, y: bounds.maxY - 320, width: bounds.width, height: 320)
			func bodyInset(_ keyboard: CGRect) throws -> CGFloat {
				try #require(CommentKeyboardAccessoryPolicy.resolvedKeyboardOverlap(
					endFrameInWindow: keyboard, windowBounds: bounds, containerTopSafeArea: safe.minY))
			}
			#expect(try bodyInset(docked) == 320)
			#expect(try bodyInset(floating) == 0)
			let lift = IPadKeyboardComposerLayout.bottomLift(keyboard: floating, safeBounds: safe, composer: bar)
			#expect(lift == 300)
			#expect(bar.maxY - lift + CommentKeyboardAccessoryPolicy.keyboardBottomGap == floating.minY)
			let otherColumn = floating.offsetBy(dx: -safe.midX, dy: 0)
			#expect(IPadKeyboardComposerLayout.bottomLift(keyboard: otherColumn, safeBounds: safe, composer: bar) == 0)
			#expect(try bodyInset(docked.offsetBy(dx: 0, dy: 320)) == 0)
		}
	}

	@Test func keyboardHeightBelongsToItsOwnCommentWindow() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let first = UIWindow(windowScene: scene)
		let second = UIWindow(windowScene: scene)
		first.bounds = CGRect(x: 0, y: 0, width: 744, height: 1133)
		second.bounds = CGRect(x: 0, y: 0, width: 507, height: 834)
		let a = CommentComposerDockSlot()
		let b = CommentComposerDockSlot()
		a.recordKeyboardHeight(354, in: first)
		#expect(a.preferredEmoteKeyboardHeight(for: first) == 354)
		#expect(a.preferredEmoteKeyboardHeight(for: second) == 292)
		#expect(b.preferredEmoteKeyboardHeight(for: second) == 292)
		b.recordKeyboardHeight(276, in: second)
		#expect(a.preferredEmoteKeyboardHeight(for: first) == 354)
		#expect(b.preferredEmoteKeyboardHeight(for: second) == 276)
	}

	@Test func keyboardAccessoryPolicyResolvesSplitColumnAndFallbackBounds() {
		let host = CGRect(x: 0, y: 0, width: 1024, height: 768)
		let splitColumn = CGRect(x: 620, y: 700, width: 404, height: 68)
		let resolvedSplit = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
			anchorFrameInHost: splitColumn,
			hostBounds: host
		)
		#expect(resolvedSplit.leading == 620)
		#expect(resolvedSplit.width == 404)

		let zeroAnchor = CGRect(x: 500, y: 700, width: 0, height: 0)
		let resolvedFallback = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
			anchorFrameInHost: zeroAnchor,
			hostBounds: host
		)
		#expect(resolvedFallback.leading == 0)
		#expect(resolvedFallback.width == 1024)
	}

	@Test func previewRejectsACommentGridCropEvenWithoutOriginalDimensions() throws {
		let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).jpg"))
		let tileSize = CGSize(width: 120, height: 120)
		let viewport = CGSize(width: 393, height: 852)
		let pixels = CGSize(width: 240, height: 120)
		let items = [UIKitDynamicDrawGridView.MediaItem(url: url), .init(url: url)]
		let request = try #require(UIKitDynamicDrawGridView.coverRequests(
			for: items, availableWidth: 240, commentLayout: true, scale: 2
		).first)
		let requestedURL = try #require(request.url)
		let isCropped = ImagePreviewRasterPolicy.requestsServerCrop(requestedURL)
		let tile = UIGraphicsImageRenderer(size: tileSize).image { $0.fill(CGRect(origin: .zero, size: tileSize)) }
		let full = UIGraphicsImageRenderer(size: pixels).image { $0.fill(CGRect(origin: .zero, size: pixels)) }
		#expect(isCropped)
		#expect(ImagePreviewMemoryLookup.resolveOpeningImage(
			url: url, tileImage: tile, tileImageIsServerCropped: isCropped, viewportSize: viewport, pixelSize: nil
		) == nil)
		#expect(ImagePreviewMemoryLookup.resolveOpeningImage(
			url: url, tileImage: tile, tileImageIsServerCropped: false, viewportSize: viewport, pixelSize: pixels
		) == nil)
		#expect(ImagePreviewMemoryLookup.resolveOpeningImage(
			url: url, tileImage: full, tileImageIsServerCropped: false, viewportSize: viewport, pixelSize: nil
		) === full)

		let viewerThumbnailURL = ImagePreviewRasterPolicy.thumbnailURL(for: url, viewportWidth: viewport.width, displayScale: 2)
		#expect(!ImagePreviewRasterPolicy.requestsServerCrop(viewerThumbnailURL))
		let cache = KingfisherManager.shared.cache
		cache.store(full, forKey: viewerThumbnailURL.cacheKey, toDisk: false, completionHandler: nil)
		defer { cache.removeImage(forKey: viewerThumbnailURL.cacheKey, fromDisk: false) }
		#expect(ImagePreviewMemoryLookup.resolveOpeningImage(
			url: url, tileImage: tile, tileImageIsServerCropped: isCropped, viewportSize: viewport, pixelSize: nil, displayScale: 2
		) === full)
	}

	@Test func previewMatchesTileCropWithACompleteImageAndDissolvesWithoutIt() throws {
		let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/preview.jpg"))
		let item = ImagePreviewItem(urls: [url], index: 0)
		let tile = CGRect(x: 20, y: 100, width: 120, height: 120)
		let pixels = CGSize(width: 240, height: 120)
		let image = UIGraphicsImageRenderer(size: pixels).image { $0.fill(CGRect(origin: .zero, size: pixels)) }
		let controller = ImagePreviewViewController()
		controller.loadViewIfNeeded()

		func source(usesAspectFill: Bool, hasImage: Bool = true) -> ImagePreviewSourceSnapshot {
			ImagePreviewSourceSnapshot(frameInWindow: tile, visibleFrameInWindow: tile, cornerRadius: 8,
									   cornerCurve: .continuous, topAligned: false, pixelSize: pixels,
									   thumbnailImage: hasImage ? image : nil, sourceUsesAspectFill: usesAspectFill, sourceView: nil)
		}
		controller.prepareInitialVisualState(item: item, source: source(usesAspectFill: true, hasImage: false))
		#expect(controller.transitionClipView.isHidden)
		#expect(!controller.pagerView.isHidden)
		#expect(controller.pagerView.transform == .identity)
		controller.prepareInitialVisualState(item: item, source: source(usesAspectFill: true))
		#expect(controller.transitionClipView.isHidden == UIAccessibility.isReduceMotionEnabled)
		#expect(controller.pagerView.isHidden != UIAccessibility.isReduceMotionEnabled)
		if !UIAccessibility.isReduceMotionEnabled {
			#expect(controller.transitionClipView.frame == tile)
			#expect(controller.transitionImageView.frame == CGRect(x: -60, y: 0, width: 240, height: 120))
			controller.prepareInitialVisualState(item: item, source: source(usesAspectFill: false))
			#expect(!controller.transitionClipView.isHidden)
			#expect(controller.transitionImageView.frame == CGRect(x: 0, y: 30, width: 120, height: 60))
		}
	}

	@Test func previewResizeWhileDraggingRestoresPagingAndInteraction() {
		let viewer = ImagePreviewViewController()
		viewer.loadViewIfNeeded()
		viewer.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
		viewer.view.layoutIfNeeded()
		viewer.phase = .dragging
		viewer.pagerView.isScrollEnabled = false
		viewer.pagerView.transform = CGAffineTransform(translationX: 50, y: 130).scaledBy(x: 0.73, y: 0.73)
		viewer.backdropView.alpha = 0.5
		viewer.chromeView.alpha = 0
		viewer.view.frame = CGRect(x: 0, y: 0, width: 800, height: 550)
		viewer.view.setNeedsLayout()
		viewer.view.layoutIfNeeded()
		#expect(viewer.phase == .presented)
		#expect(viewer.pagerView.isScrollEnabled)
		#expect(viewer.pagerView.transform == .identity)
		#expect(viewer.pagerView.bounds.width == 800 + 2 * ImagePreviewPageCell.horizontalInset)
		#expect(viewer.flowLayout.itemSize == viewer.pagerView.bounds.size)
		#expect(viewer.backdropView.alpha == 1 && viewer.chromeView.alpha == 1)
	}

	@Test func previewReuseInvalidatesOutstandingThumbnailAndGIFCallbacks() {
		let cell = ImagePreviewPageCell(frame: CGRect(x: 0, y: 0, width: 350, height: 550))
		let generation = cell.loadGeneration
		cell.prepareForReuse()
		#expect(cell.loadGeneration != generation)
		#expect(cell.currentURL == nil && cell.imageView.image == nil)
	}

	@Test(arguments: [false, true])
	func previewRetainsItsFinalFrameUntilTheSourceWindowIsReady(croppedTile: Bool) async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previousWindow = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let owner = UUID()
		let coordinator = ImagePreviewOverlayCoordinator.shared(for: scene)
		defer {
			coordinator.dismiss(ownerID: owner, animated: false)
			window.isHidden = true
			previousWindow?.makeKey()
		}
		let sourceController = UIViewController()
		sourceController.view.backgroundColor = .systemBlue
		let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120)).image { context in
			UIColor.systemYellow.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
		}
		let tile = UIImageView(image: image)
		tile.contentMode = croppedTile ? .scaleAspectFill : .scaleAspectFit
		tile.clipsToBounds = true
		tile.frame = CGRect(x: 36, y: 175, width: 120, height: 120)
		sourceController.view.addSubview(tile)
		window.rootViewController = sourceController
		window.makeKeyAndVisible()
		let provider = PreviewExitOrigin(tile: tile, cropped: croppedTile)
		let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).jpg"))
		let origin = ImagePreviewOrigin(provider: provider, generation: UUID(), urls: [url])
		let item = ImagePreviewItem(urls: [url], index: 0, origin: origin)
		coordinator.present(item: item, ownerID: owner, sourceWindow: window) { _ in }
		let overlay = try #require(scene.keyWindow)
		let viewer = try #require(overlay.rootViewController as? ImagePreviewViewController)
		for _ in 0..<60 where viewer.phase != .presented { try await Task.sleep(for: .milliseconds(20)) }
		#expect(viewer.phase == .presented)
		let frameBeforeClose = viewer.pagerView.frame
		try await Task.sleep(for: .milliseconds(250))

		var handedOff = false
		let finish = viewer.onDidFinishDismissal
		viewer.onDidFinishDismissal = { id in
			#expect(viewer.phase == .dismissing)
			#expect(viewer.item?.id == item.id)
			#expect(!overlay.isHidden)
			#expect(!tile.isHidden)
			if !UIAccessibility.isReduceMotionEnabled {
				#expect(!viewer.transitionClipView.isHidden)
				#expect(viewer.transitionImageView.image != nil)
			}
			finish?(id)
			handedOff = true
		}
		defer { viewer.onDidFinishDismissal = finish }
		viewer.dismiss(animated: true)
		#expect(viewer.phase == .dismissing)
		#expect(tile.isHidden == !UIAccessibility.isReduceMotionEnabled)
		var backdropSamples: [CGFloat] = []
		let trace = FrameTrace {
			guard viewer.phase == .dismissing else { return }
			#expect(overlay.isKeyWindow && !overlay.isHidden)
			#expect(!overlay.isOpaque && overlay.backgroundColor == .clear)
			#expect(viewer.hidesStatusBar)
			#expect(viewer.pagerView.frame.size.width <= frameBeforeClose.width + 1)
			if let opacity = viewer.backdropView.layer.presentation()?.opacity {
				backdropSamples.append(CGFloat(opacity))
			}
		}
		trace.start()
		defer { trace.stop() }
		for _ in 0..<60 where !handedOff { try await Task.sleep(for: .milliseconds(20)) }
		#expect(handedOff && overlay.isHidden && window.isKeyWindow)
		#expect(backdropSamples.contains { $0 > 0.1 && $0 < 0.9 })
		#expect(zip(backdropSamples, backdropSamples.dropFirst()).allSatisfy { $1 <= $0 + 0.025 })
	}

	@Test func loadingInlineStickerKeepsTheCommentRowHeight() async throws {
		let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).png"))
		let format = UIGraphicsImageRendererFormat()
		format.opaque = false
		format.scale = 2
		let source = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 12), format: format).image { context in
			UIColor.systemPink.setFill()
			context.fill(CGRect(x: 4, y: 0, width: 40, height: 12))
		}
		let disk = ImageCache.default.diskStorage
		try disk.store(value: #require(source.pngData()), forKey: url.cacheKey)
		defer { try? disk.remove(forKey: url.cacheKey) }
		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":321,"oid":1,"type":1,"mid":1,"rcount":0,"like":0,"ctime":0,
		 "member":{"mid":"1","uname":"Fixture","avatar":""},
		 "content":{"message":"[贴纸] 这行文字用来检查贴纸加载前后的排版位置。",
		            "emote":{"[贴纸]":{"url":"\(url.absoluteString)","meta":{"alias":"测试贴纸"}}}}}
		""".utf8))
		let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 230, height: 132))
		cell.contentConfiguration = NativeCommentCellConfiguration(
			row: CommentRowView(comment: comment), openURL: { _ in }, openProfile: { _ in }
		)
		let label = try #require(findSubview(in: cell, ofType: UILabel.self) { $0.text?.contains("这行文字") == true })
		let attachment = try #require(label.attributedText?.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
		let placeholder = try #require(attachment.image)
		let bounds = attachment.bounds
		func measuredHeight() -> CGFloat {
			let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
			attributes.size = cell.bounds.size
			return cell.preferredLayoutAttributesFitting(attributes).size.height
		}
		let before = measuredHeight()
		#expect(before > 0)
		#expect(attachment.accessibilityLabel == "测试贴纸")
		for _ in 0..<200 where attachment.image === placeholder { try await Task.sleep(for: .milliseconds(25)) }
		let loaded = try #require(attachment.image)
		#expect(loaded !== placeholder)
		#expect(alpha(at: .zero, in: loaded) == 0)
		#expect(alpha(at: CGPoint(x: 0.5, y: 0.5), in: loaded) == 255)
		#expect(label.attributedText?.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment === attachment)
		#expect(attachment.bounds == bounds)
		#expect(measuredHeight() == before)
	}

	@Test func sameCommentIDWithLongerBodyInvalidatesMeasuredHeight() throws {
		func makeComment(_ message: String) throws -> CommentResult.CommentItem {
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":991,"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"\(message)"}}
			""".utf8))
		}
		let short = try makeComment("short")
		let long = try makeComment(String(
			repeating: "这是一段变长的评论文本，用来验证同一 rpid 更新后不会复用旧高度。", count: 18
		))
		let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 288, height: 80))
		cell.traitOverrides.horizontalSizeClass = .compact
		cell.traitOverrides.preferredContentSizeCategory = .large
		cell.updateTraitsIfNeeded()
		#expect(!cell.automaticallyUpdatesContentConfiguration)
		func measure(_ value: CommentResult.CommentItem) -> CGFloat {
			cell.contentConfiguration = NativeCommentCellConfiguration(
				row: CommentRowView(comment: value),
				openURL: { _ in },
				openProfile: { _ in },
				initialWidth: 288
			)
			cell.setNeedsLayout()
			cell.layoutIfNeeded()
			let attributes = UICollectionViewLayoutAttributes(
				forCellWith: IndexPath(item: 0, section: 0)
			)
			attributes.size = CGSize(width: 288, height: 80)
			return cell.preferredLayoutAttributesFitting(attributes).size.height
		}
		let shortHeight = measure(short)
		let longHeight = measure(long)
		#expect(longHeight > shortHeight)
		#expect(longHeight > 120)
		#expect(measure(short) == shortHeight)
		cell.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		cell.updateTraitsIfNeeded()
		#expect(measure(long) > longHeight)
	}

	@Test func editedReplyPreviewReconfiguresTheCellAndUsesTheNewDestination() throws {
		func post(_ replyID: Int, _ body: String) throws -> CommentResult.CommentItem {
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":992,"oid":123,"mid":8888,"rcount":1,"like":0,"ctime":1700000000,
			"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Parent"},
			"replies":[{"rpid":\(replyID),"oid":123,"mid":9999,"rcount":0,"like":0,"ctime":1700000000,
			 "member":{"mid":"9999","uname":"Reply","avatar":""},"content":{"message":"\(body)"}}]}
			""".utf8))
		}
		let first = try post(993, "One")
		let edited = try post(993, String(repeating: "New content ", count: 20))
		let replaced = try post(994, "Two")
		#expect(UIKitCommentItemFingerprint(first) != UIKitCommentItemFingerprint(edited))
		let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 288, height: 200))
		cell.traitOverrides.horizontalSizeClass = .compact
		cell.traitOverrides.preferredContentSizeCategory = .large
		cell.updateTraitsIfNeeded()
		var targets: [Int] = []
		func configure(_ comment: CommentResult.CommentItem, highlighted: Bool = false) -> CGFloat {
			cell.contentConfiguration = NativeCommentCellConfiguration(
				row: CommentRowView(comment: comment, bypassContentFilter: true,
									onOpenReply: { _, id in targets.append(id) }),
				openURL: { _ in }, openProfile: { _ in }, highlighted: highlighted, initialWidth: 288
			)
			let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
			attrs.size = cell.bounds.size
			return cell.preferredLayoutAttributesFitting(attrs).size.height
		}
		let short = configure(first)
		#expect(configure(edited) > short)
		cell.prepareForReuse()
		#expect(configure(replaced, highlighted: true) == short)
		let highlight = try #require(findSubview(in: cell.contentView, ofType: UIView.self) {
			$0.accessibilityIdentifier == "comment.highlight"
		})
		#expect(!highlight.isHidden)
		let reply = try #require(findSubview(in: cell.contentView, ofType: UILabel.self) {
			$0.text?.contains("Two") == true
		})
		let action = try #require(reply.accessibilityCustomActions?.first)
		let open = try #require(action.actionHandler)
		#expect(open(action))
		#expect(targets == [994])
	}

	@Test func commentStateChangesDoNotRemountNativeContent() {
		let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 288, height: 100))
		var mounts = 0
		cell.contentConfiguration = NativeCommentChromeConfiguration {
			mounts += 1
			return UILabel()
		}
		let initial = mounts
		cell.isHighlighted = true
		cell.updateConfiguration(using: cell.configurationState)
		cell.isHighlighted = false
		cell.updateConfiguration(using: cell.configurationState)
		#expect(initial == 1 && mounts == initial)
	}

	@Test func repeatedBindingKeepsNativeCommentRowAndReplacedBindingUpdatesCallbacks() throws {
		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":994,"oid":123,"mid":8888,"rcount":0,"like":1,"ctime":1700000000,
		"member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Stable"}}
		""".utf8))
		let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 288, height: 100))
		func configuration(_ action: @escaping () -> Void) -> NativeCommentCellConfiguration {
			NativeCommentCellConfiguration(
				row: CommentRowView(comment: comment, onReply: { _ in action() }),
				openURL: { _ in }, openProfile: { _ in }
			)
		}
		var actions: [Int] = []
		let binding = configuration { actions.append(1) }
		cell.contentConfiguration = binding
		let first = try #require(findSubview(in: cell.contentView, ofType: NativeCommentRow.self))
		cell.contentConfiguration = binding
		let second = try #require(findSubview(in: cell.contentView, ofType: NativeCommentRow.self))
		#expect(first === second)
		let reply = try #require(findSubview(in: second, ofType: UIControl.self) {
			$0.accessibilityLabel == String(localized: "Reply")
		})
		reply.sendActions(for: .touchUpInside)
		var updated = configuration { actions.append(2) }
		cell.contentConfiguration = updated
		reply.sendActions(for: .touchUpInside)
		#expect(actions == [1, 2])
		updated.topInset = 12
		let before = second.fittedSize(for: 288).height
		cell.contentConfiguration = updated
		#expect(second.fittedSize(for: 288).height > before)
	}

	private func alpha(at unitPoint: CGPoint, in image: UIImage) -> UInt8? {
		guard let cgImage = image.cgImage,
			  let pixel = cgImage.cropping(to: CGRect(x: floor(unitPoint.x * CGFloat(cgImage.width)),
													  y: floor(unitPoint.y * CGFloat(cgImage.height)), width: 1, height: 1)) else { return nil }
		var rgba = [UInt8](repeating: 0, count: 4)
		return rgba.withUnsafeMutableBytes { bytes in
			guard let bitmap = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
										 bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
										 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
											| CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
			bitmap.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
			return bytes[3]
		}
	}


	@Test func rateLimitSurvivesDraftEditsAndKeepsServerDeadline() throws {
		let drafts = CommentComposerDrafts(sessionGeneration: UUID())
		let cooldown = drafts.sendCooldown
		let draft = drafts[1]
		draft.updateText("A draft with an uploaded image")
		let originalPicture = ComposedPicture(imgSrc: "https://example.com/photo.png", width: 40, height: 40)
		draft.updatePictures([originalPicture])
		let now = Date(timeIntervalSince1970: 10_000)
		let started = draft.beginSubmission(cooldown: cooldown, now: now)
		let attempt = try #require(started)
		cooldown.register(.httpError(statusCode: 429, retryAfter: 75), now: now)
		draft.recordFailure(.rateLimited, for: attempt)
		draft.finishSubmission(attempt)
		draft.updateText("My edited draft")
		#expect(draft.sendFeedback == nil)
		#expect(draft.beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(74)) == nil)
		#expect(drafts[2].beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(74)) == nil)
		#expect(draft.pictures == [originalPicture])
		#expect(draft.beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(75)) != nil)
	}

	@Test func ambiguousSendBlocksAnotherPostUntilDeliveryCheck() throws {
		let draft = CommentComposerDraft()
		let cooldown = CommentSendCooldown()
		draft.updateText("Original draft")
		let started = draft.beginSubmission(cooldown: cooldown)
		let attempt = try #require(started)
		draft.updateText("Keep my edit")
		draft.recordFailure(CommentSendFailure(.network(URLError(.timedOut))), for: attempt)
		draft.finishSubmission(attempt)
		#expect(draft.sendFeedback?.failure == .unconfirmed)
		#expect(draft.text == "Keep my edit")
		#expect(draft.beginSubmission(cooldown: cooldown) == nil)
		draft.acknowledgeDeliveryCheck()
		#expect(draft.beginSubmission(cooldown: cooldown) != nil)
		draft.recordFailure(.unconfirmed, for: attempt)
		#expect(draft.sendFeedback == nil)
	}


	@Test func activeImageUploadBlocksDraftSubmissionUntilFinished() throws {
		let draft = CommentComposerDraft()
		draft.updateText("Wait for the attachment")
		let scope = draft.access(id: draft.id, isStored: { true }, isEditorCurrent: { true }).uploadScope
		let batch = try #require(scope.prepare(origin: scope.context))
		#expect(draft.beginSubmission(cooldown: CommentSendCooldown()) == nil)
		scope.owner.finish(batch)
		#expect(draft.beginSubmission(cooldown: CommentSendCooldown()) != nil)
	}

	@Test func dockSlotModalFlagPreventsKeyboardHideCollapse() {
		let dockSlot = CommentComposerDockSlot()
		#expect(UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
			isExpanded: true, isSending: false, isPresentingAuxiliarySheet: dockSlot.isPresentingModalPicker
		))
		dockSlot.beginModalPicker()
		#expect(!UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
			isExpanded: true, isSending: false, isPresentingAuxiliarySheet: dockSlot.isPresentingModalPicker
		))
		dockSlot.endModalPicker()
		#expect(!dockSlot.isPresentingModalPicker)
	}

	private func findSubview<V: UIView>(in view: UIView, ofType type: V.Type, matching: (V) -> Bool = { _ in true }) -> V? {
		if let target = view as? V, matching(target) { return target }
		for child in view.subviews {
			if let target = findSubview(in: child, ofType: type, matching: matching) { return target }
		}
		return nil
	}


	@Test func committedThreadExitInvalidatesAndNotifiesOnce() {
		let session = CommentThreadNavigationSession()
		var exitCount = 0
		session.setExitHandler { exitCount += 1 }
		#expect(session.isActive)
		session.end()
		session.end()
		#expect(!session.isActive)
		#expect(exitCount == 1)
	}

	@Test func commentFeedPaginationSortAndExpandNeverOverlapOrStall() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let controller = UIKitCommentFeedViewController()
		defer {
			controller.tearDown()
			window.isHidden = true
			previous?.makeKey()
		}

		func makeComment(id: Int) throws -> CommentResult.CommentItem {
			let lines = (id % 5 == 0)
				? String(repeating: "这是一条非常长的测试评论用来触发折叠和展开全文功能以及多行换行计算。\\n", count: 9)
				: String(repeating: "测试评论内容 \(id) ", count: 1 + (id % 7) * 3)
			let repliesJSON: String
			if id % 3 == 0 {
				repliesJSON = """
				,"replies":[
				  {"rpid":\(id * 100 + 1),"oid":123,"mid":1001,"rcount":0,"like":2,"ctime":1700000001,
				   "member":{"mid":"1001","uname":"回复用户A","avatar":""},"content":{"message":"这是第一条楼中楼回复，内容稍微长一点测试两行换行。"}},
				  {"rpid":\(id * 100 + 2),"oid":123,"mid":1002,"rcount":0,"like":5,"ctime":1700000002,
				   "member":{"mid":"1002","uname":"回复用户B","avatar":""},"content":{"message":"第二条楼中楼回复"}}
				]
				"""
			} else {
				repliesJSON = ""
			}
			let picturesJSON: String
			switch id % 4 {
			case 1:
				picturesJSON = #","pictures":[{"img_src":"https://i0.hdslb.com/bfs/new_dyn/test1.jpg","img_width":1080,"img_height":1920}]"#
			case 2:
				picturesJSON = #","pictures":[{"img_src":"https://i0.hdslb.com/bfs/new_dyn/test2.jpg","img_width":1920,"img_height":1080}]"#
			case 3:
				picturesJSON = #","pictures":[{"img_src":"https://i0.hdslb.com/bfs/new_dyn/test3a.jpg","img_width":800,"img_height":800},{"img_src":"https://i0.hdslb.com/bfs/new_dyn/test3b.jpg","img_width":800,"img_height":800}]"#
			default:
				picturesJSON = ""
			}
			let rcount = (id % 3 == 0) ? 12 : 0
			let json = """
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":\(rcount),"like":\(id),"ctime":1700000000,
			 "member":{"mid":"8888","uname":"用户\(id)","avatar":""},
			 "content":{"message":"\(lines)"\(picturesJSON)}\(repliesJSON)}
			"""
			return try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
		}

		func makeItems(range: ClosedRange<Int>) throws -> [UIKitCommentFeedItem] {
			try range.map { id in
				let comment = try makeComment(id: id)
				return UIKitCommentFeedItem(comment: comment, nativeRow: {
					CommentRowView(comment: comment, bypassContentFilter: true, onViewThread: { _ in })
				})
			}
		}

		func findVisibleMediaGrids(in view: UIView) -> [UIKitDynamicDrawGridView] {
			var result: [UIKitDynamicDrawGridView] = []
			if let grid = view as? UIKitDynamicDrawGridView, !grid.isHidden {
				result.append(grid)
			}
			for sub in view.subviews where !sub.isHidden {
				result.append(contentsOf: findVisibleMediaGrids(in: sub))
			}
			return result
		}

		func assertNoOverlaps(_ collection: UICollectionView, context: String) {
			collection.layoutIfNeeded()
			let sorted = collection.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
			#expect(!sorted.isEmpty, "Visible cells empty at \(context)")
			for i in 0..<sorted.count {
				let cell = sorted[i]
				#expect(cell.frame.height > 10, "Tiny/zero cell height \(cell.frame) at \(context)")
				for grid in findVisibleMediaGrids(in: cell) {
					let frameInCell = grid.convert(grid.bounds, to: cell)
					#expect(
						frameInCell.height > 40,
						"Media grid collapsed at \(context): \(frameInCell) inside cell \(cell.frame)"
					)
					#expect(
						frameInCell.minY >= 24,
						"Media grid escaped upward over header/previous comment at \(context): \(frameInCell) inside cell \(cell.frame)"
					)
					#expect(
						frameInCell.maxY <= cell.bounds.height + 1.0,
						"Media grid overflowed cell bottom at \(context): \(frameInCell) inside cell \(cell.frame)"
					)
				}
				if i + 1 < sorted.count {
					let next = sorted[i + 1]
					#expect(
						cell.frame.maxY <= next.frame.minY + 1.0,
						"OVERLAP at \(context): cell[\(i)]=\(cell.frame) overlaps cell[\(i + 1)]=\(next.frame)"
					)
				}
			}
		}

		var paginationHits: [Int] = []
		let footerMaker: @MainActor () -> UIView = {
			CommentLoadFeedbackView(feedback: .init(), isLoading: false, isEmpty: false, hasMore: true, retry: {}).makeView()
		}

		// 1. Start with skeletons (mimics real VideoDetail drawer open before load finishes)
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: [], skeletonCount: 6, showsItemDividers: true, dividerLeadingInset: 48
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
		window.rootViewController = controller
		window.makeKeyAndVisible()
		window.layoutIfNeeded()
		try await Task.sleep(for: .milliseconds(50))

		// 2. Load page 1 (20 items) replacing skeletons
		let page1 = try makeItems(range: 1...20)
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: page1, nativeFooter: footerMaker, footerFingerprint: AnyHashableSendable(1),
			skeletonCount: 0, showsItemDividers: true, dividerLeadingInset: 48,
			onWillDisplayItemAt: { paginationHits.append($0) }
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
		try await Task.sleep(for: .milliseconds(80))
		let collection = controller.collectionView
		assertNoOverlaps(collection, context: "page1-top")
		let contentHeight1 = collection.contentSize.height
		#expect(contentHeight1 > 500)

		// 3. Scroll down through page 1 and verify pagination fires
		for idx in [5, 10, 15, 19] {
			collection.scrollToItem(at: IndexPath(item: idx, section: 0), at: .bottom, animated: false)
			collection.layoutIfNeeded()
			try await Task.sleep(for: .milliseconds(30))
			assertNoOverlaps(collection, context: "page1-scroll-\(idx)")
		}
		try await Task.sleep(for: .milliseconds(80))
		#expect(!paginationHits.isEmpty, "Pagination must fire near bottom of page 1")

		// 4. Append page 2 (items 1...40)
		let page2 = try makeItems(range: 1...40)
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: page2, nativeFooter: footerMaker, footerFingerprint: AnyHashableSendable(2),
			skeletonCount: 0, showsItemDividers: true, dividerLeadingInset: 48,
			onWillDisplayItemAt: { paginationHits.append($0) }
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
		try await Task.sleep(for: .milliseconds(80))
		assertNoOverlaps(collection, context: "page2-after-append")
		let contentHeight2 = collection.contentSize.height
		#expect(contentHeight2 > contentHeight1 + 500, "contentSize must grow after appending page 2")

		// Scroll into page 2 and verify no overlap and pagination fires again
		let hitsBeforePage2Bottom = paginationHits.count
		for idx in [25, 32, 39] {
			collection.scrollToItem(at: IndexPath(item: idx, section: 0), at: .bottom, animated: false)
			collection.layoutIfNeeded()
			try await Task.sleep(for: .milliseconds(30))
			assertNoOverlaps(collection, context: "page2-scroll-\(idx)")
		}
		try await Task.sleep(for: .milliseconds(80))
		#expect(paginationHits.count > hitsBeforePage2Bottom, "Pagination must fire near bottom of page 2")

		// 5. Switch sort (replace with completely new IDs 101...120)
		let latestPage = try makeItems(range: 101...120)
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: latestPage, nativeFooter: footerMaker, footerFingerprint: AnyHashableSendable(3),
			skeletonCount: 0, showsItemDividers: true, dividerLeadingInset: 48,
			onWillDisplayItemAt: { paginationHits.append($0) }
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
		try await Task.sleep(for: .milliseconds(80))
		assertNoOverlaps(collection, context: "sort-switch")
		#expect(collection.contentOffset.y <= -collection.adjustedContentInset.top + 2, "Must reset scroll to top on sort switch")

		// 6. Tap "View Full Text" on a truncated comment and verify cells reflow with zero overlap
		collection.scrollToItem(at: IndexPath(item: 4, section: 0), at: .top, animated: false)
		collection.layoutIfNeeded()
		try await Task.sleep(for: .milliseconds(40))
		if let moreButton = findSubview(in: collection, ofType: UIButton.self, matching: {
			$0.title(for: .normal) == String(localized: "View Full Text") && !$0.isHidden
		}) {
			moreButton.sendActions(for: .touchUpInside)
			try await Task.sleep(for: .milliseconds(120))
			assertNoOverlaps(collection, context: "after-expand-full-text")
		}
	}
}


@MainActor
@Observable
private final class CommentDrawerFixture {
	let replyPresentation = CommentZoomPresentation()
	var isLoading = true
	var moreCount = 0
}

@MainActor
private struct CommentDrawerFixtureContent {
	let presentation: CommentZoomPresentation
	let fixture: CommentDrawerFixture
	let comments: [CommentResult.CommentItem]
	var composer: CommentFeedPageController.Composer? = nil

	var content: CommentReplyContent {
		let rows: [UIKitCommentFeedItem] = fixture.isLoading ? [] : comments.map { comment in
			UIKitCommentFeedItem(comment: comment, nativeRow: {
				CommentRowView(comment: comment, bypassContentFilter: true)
			})
		}
		let footer: @MainActor @Sendable () -> UIView = { makeFooter() }
		let header = CommentSheetListHeader(total: comments.count, sortSelection: .latest, anchors: presentation.anchors,
											onSelectSort: { _ in }, onClose: { presentation.isPresented = false }, style: .drawer)
		let config = UIKitCommentFeedConfiguration(
			items: rows, nativeFooter: fixture.isLoading ? nil : footer,
			skeletonCount: fixture.isLoading ? 6 : 0, showsItemDividers: true, dividerLeadingInset: 48
		)
		return .init(presentation: fixture.replyPresentation,
					 root: .init(config: config, header: header, composer: { composer }, linksCurrent: { true }),
					 destination: nil, onDismissed: {})
	}

	private func makeFooter() -> UIView {
		CommentLoadFeedbackView(feedback: .init(), isLoading: false, isEmpty: false,
								hasMore: true, showsMoreButton: true,
								retry: { fixture.moreCount += 1 }).makeView()
	}
}

@MainActor
private final class FrameTrace: NSObject {
	private let sample: () -> Void
	private var link: CADisplayLink?

	init(_ sample: @escaping () -> Void) { self.sample = sample }

	func start() {
		let link = CADisplayLink(target: self, selector: #selector(tick))
		link.add(to: .main, forMode: .common)
		self.link = link
	}

	func stop() {
		link?.invalidate()
		link = nil
	}

	@objc private func tick() { sample() }
}

@MainActor
private final class PreviewExitOrigin: ImagePreviewOriginProvider {
	private let tile: UIImageView
	private let cropped: Bool

	init(tile: UIImageView, cropped: Bool) {
		self.tile = tile
		self.cropped = cropped
	}

	func resolveSource(generation: UUID, urls: [URL], index: Int, in window: UIWindow) -> ImagePreviewSourceSnapshot? {
		let rect = tile.convert(tile.bounds, to: window)
		return ImagePreviewSourceSnapshot(frameInWindow: rect, visibleFrameInWindow: rect, cornerRadius: 0,
										  cornerCurve: .continuous, topAligned: false, pixelSize: tile.image?.size,
										  thumbnailImage: tile.image, sourceUsesAspectFill: cropped, sourceView: tile)
	}

	func pixelSize(generation: UUID, urls: [URL], index: Int) -> CGSize? { tile.image?.size }
}

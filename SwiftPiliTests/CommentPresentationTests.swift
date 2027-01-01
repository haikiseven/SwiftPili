import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct CommentPresentationTests {
	@Test func userScrollSupersedesRefreshAndLateCommentJump() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let feed = UIKitCommentFeedViewController()
		window.rootViewController = feed
		window.isHidden = false
		defer { feed.tearDown(); window.isHidden = true }
		let rows = PerformanceFixture.makeCommentItems(count: 48).map { comment in
			UIKitCommentFeedItem(comment: comment, nativeRow: { CommentRowView(comment: comment, bypassContentFilter: true) })
		}
		var response: CheckedContinuation<Bool, Never>?
		var config = UIKitCommentFeedConfiguration(items: Array(rows.prefix(30)), scrollToItemID: rows[40].id)
		config.onRefresh = { await withCheckedContinuation { response = $0 } }
		feed.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
		window.layoutIfNeeded()
		let list = feed.collectionView
		feed.refreshControl.beginRefreshing()
		feed.refreshControl.sendActions(for: .valueChanged)
		for _ in 0..<100 where response == nil { await Task.yield() }
		let finish = try #require(response)
		feed.scrollViewWillBeginDragging(list)
		list.contentOffset.y = 450
		feed.scrollViewDidEndDragging(list, willDecelerate: false)
		finish.resume(returning: true)
		try await Task.sleep(for: .milliseconds(600))
		#expect(!feed.refreshControl.isRefreshing)
		#expect(list.contentOffset.y > 300)
		config.items = rows
		feed.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
		window.layoutIfNeeded()
		try await Task.sleep(for: .milliseconds(600))
		#expect(list.contentOffset.y < 900)
		config.scrollToItemID = nil
		feed.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
		config.scrollToItemID = rows[40].id
		feed.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
		window.layoutIfNeeded()
		try await Task.sleep(for: .milliseconds(600))
		#expect(list.indexPathsForVisibleItems.contains(IndexPath(item: 40, section: 0)))
	}

	@Test func simultaneousHeightChangesOnlyReflowOncePerList() async throws {
		final class Spy: UICollectionView, UICollectionViewDataSource {
			var updates = 0
			override func performBatchUpdates(_ updates: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {
				self.updates += 1
				completion?(true)
			}
			func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 0 }
			func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
				fatalError()
			}
		}
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let root = UIViewController()
		window.rootViewController = root
		window.isHidden = false
		defer { window.isHidden = true }
		let lists = (0..<2).map { _ in Spy(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout()) }
		for list in lists {
			list.dataSource = list
			root.view.addSubview(list)
			for _ in 0..<10 { CommentRowRelayout.schedule(list) }
		}
		await withCheckedContinuation { continuation in scheduleMainRunloopTurn { continuation.resume() } }
		#expect(lists.allSatisfy { $0.updates == 1 })
	}

	@Test func paginationReconfiguresTheOldLastDividerAndPreservesReadingWhenFiltered() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let controller = UIKitCommentFeedViewController()
		window.rootViewController = controller
		window.isHidden = false
		defer { controller.tearDown(); window.isHidden = true }
		let rows = PerformanceFixture.makeCommentItems(count: 60).map { comment in
			UIKitCommentFeedItem(comment: comment, nativeRow: {
				CommentRowView(comment: comment, bypassContentFilter: true)
			})
		}
		func show(_ items: [UIKitCommentFeedItem], footer: Bool) {
			var config = UIKitCommentFeedConfiguration(items: items, showsItemDividers: true)
			if footer { config.nativeFooter = { UIView() } }
			controller.apply(config: config, environment: .init(), externalBottomSafeAreaInset: 0)
			window.layoutIfNeeded()
			controller.collectionView.layoutIfNeeded()
		}
		show(Array(rows.prefix(30)), footer: true)
		let list = controller.collectionView
		let source = try #require(controller.dataSource)
		let last = try #require(source.indexPath(for: .item(rows[29].id)))
		list.scrollToItem(at: last, at: .bottom, animated: false)
		list.layoutIfNeeded()
		let cell = try #require(list.cellForItem(at: last))
		show(rows, footer: false)
		#expect(list.numberOfSections == 1 && list.numberOfItems(inSection: 0) == 60)
		#expect(list.cellForItem(at: last) === cell)
		#expect((cell.contentConfiguration as? NativeCommentCellConfiguration)?.divider == true)
		let anchor = try #require(controller.captureReadingAnchor())
		let next = try #require(anchor.fallbackIDs.first)
		show(rows.filter { $0.id != anchor.id }, footer: false)
		for _ in 0..<50 where controller.readingAnchor != nil { await Task.yield() }
		list.layoutIfNeeded()
		#expect(controller.captureReadingAnchor()?.id == next)
	}

	@Test func leadingEdgeDistinguishesZoomAndPanInBothDirections() {
		for rtl in [false, true] {
			func accepts(_ gesture: CommentPresentationPop, inset: CGFloat, speed: CGFloat = 100) -> Bool {
				gesture.startsAtLeadingEdge(
					x: rtl ? 390 - inset : inset, width: 390, isRTL: rtl,
					velocityX: rtl ? -speed : speed, velocityY: -50
				)
			}
			#expect(accepts(.zoom, inset: 36))
			#expect(!accepts(.zoom, inset: 40))
			#expect(accepts(.pan, inset: 40))
			#expect(!accepts(.pan, inset: 41))
			#expect(!accepts(.pan, inset: 5, speed: 50))
			#expect(!accepts(.pan, inset: 5, speed: -100))
		}
	}

	@Test func embeddedPopRequiresAnEndedSwipeWithEnoughTravelOrMomentum() {
		#expect(!CommentPresentationPop.shouldFinish(state: .cancelled, progress: 1, velocity: 1000))
		#expect(!CommentPresentationPop.shouldFinish(state: .failed, progress: 1, velocity: 1000))
		#expect(!CommentPresentationPop.shouldFinish(state: .ended, progress: 0.07, velocity: 1000))
		#expect(CommentPresentationPop.shouldFinish(state: .ended, progress: 0.08, velocity: 500))
		#expect(!CommentPresentationPop.shouldFinish(state: .ended, progress: 0.39, velocity: 499))
		#expect(CommentPresentationPop.shouldFinish(state: .ended, progress: 0.4, velocity: 0))
		#expect(!CommentPresentationPop.shouldFinish(state: .ended, progress: 0.4, velocity: -500))
	}

	@Test func ordinaryDrawerDismantleDropsPendingActionAndRestoresPassthrough() throws {
		let host = CommentDrawerViewController()
		host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let drawer = CommentZoomPresentation()
		drawer.isPresented = true
		var events: [String] = []
		let root = CommentReplyRoot(config: .init(), linksCurrent: { true })
		let content = CommentReplyContent(presentation: .init(), root: root, destination: nil, onDismissed: {})
		host.update(.init(presentation: drawer, isPresented: true, allowsInteractiveDismissal: true,
						  reducesMotion: true, interfaceStyle: .light, onPresentationChanged: { _ in },
						  onDismissed: { events.append("closed") }),
					stack: .init(content: content, reducesMotion: true, environment: .init(),
								 parentLink: nil, defersLinks: false, threadLinks: .init()))
		let nav = try #require(host.children.first as? CommentReplyNavigationController)
		#expect(nav.view.backgroundColor == UIColor.secondarySystemGroupedBackground)
		#expect(host.view.subviews.first?.isUserInteractionEnabled == false)
		drawer.dismissThenPerform { events.append("stale") }
		CommentPresentationBridge<CommentDrawerViewController>.dismantleUIViewController(host, coordinator: ())
		#expect(host.children.isEmpty && nav.parent == nil)
		#expect(host.view.hitTest(CGPoint(x: 40, y: 80), with: nil) == nil)
		drawer.dismissThenPerform { events.append("detached") }
		#expect(events == ["detached"])
	}

	@Test func portraitCanMountLateBelowGrabberAndDetachWithoutDismissing() throws {
		let host = PortraitCommentsDrawerViewController()
		let drawer = PortraitCommentsDrawerController()
		var dismissals = 0
		let config = PortraitCommentsDrawerConfiguration(
			isPresented: true, contentKey: 10, interfaceStyle: .dark, reducesMotion: true,
			drawerController: drawer, allowsInteractiveDismissal: false,
			onRequestBindingDismiss: { dismissals += 1 }, onDismissed: { dismissals += 1 }
		)
		host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		host.update(config, stack: nil)
		#expect(drawer.isPresented && host.children.isEmpty)
		let scrim = try #require(host.view.subviews.compactMap { $0 as? UIButton }.first)
		scrim.sendActions(for: .touchUpInside)
		#expect(!scrim.isAccessibilityElement && dismissals == 0)

		let root = CommentReplyRoot(config: .init(), linksCurrent: { true })
		let content = CommentReplyContent(presentation: .init(), root: root, destination: nil,
										  ownsKeyboardSafeArea: false, allowsEmbeddedInteractivePop: true,
										  onDismissed: {})
		host.update(config, stack: .init(content: content, reducesMotion: true, environment: .init(),
										 parentLink: nil, defersLinks: false, threadLinks: .init()))
		let nav = try #require(host.children.first as? CommentReplyNavigationController)
		let container = try #require(nav.view.superview)
		#expect(container.subviews.first === nav.view && container.subviews.last !== nav.view)
		#expect(nav.overrideUserInterfaceStyle == .dark && !nav.allowsInteractivePop)
		CommentPresentationBridge<PortraitCommentsDrawerViewController>.dismantleUIViewController(host, coordinator: ())
		drawer.dismiss()
		#expect(nav.parent == nil && nav.view.superview == nil && nav.delegate == nil)
		#expect(dismissals == 0)
	}

	@Test func reapplyingStackRefreshesEnvironmentAndRetiringInvalidatesRootLinks() throws {
		let nav = CommentReplyNavigationController()
		let app = AppCoordinator(playbackHookProvider: { nil })
		let parent = ContentLinkLifetime()
		let intent = CommentZoomPresentation()
		var opens = 0
		var received = CommentFeedEnvironment()
		let root = CommentReplyRoot(make: { CommentFeedPageController() }, linksCurrent: { true }) { _, env in
			received = env
		}
		let content = CommentReplyContent(presentation: intent, root: root, destination: nil, onDismissed: {})
		let links = ContentLinkLifetime()
		func apply(_ style: UIUserInterfaceStyle) {
			let env = CommentFeedEnvironment(snapshot: .init(colorScheme: style, layoutDirection: .rightToLeft),
											 coordinator: app, openURL: { _ in opens += 1 })
			nav.apply(.init(content: content, reducesMotion: false, environment: env,
							parentLink: parent.capture(), defersLinks: true, threadLinks: links))
		}
		let url = try #require(URL(string: "https://www.bilibili.com/video/av123"))
		apply(.light)
		let page = try #require(nav.topViewController)
		let oldLink = try #require(received.openURL)
		oldLink(url)
		parent.invalidate()
		apply(.dark)
		#expect(nav.topViewController === page && page.overrideUserInterfaceStyle == .dark)
		#expect(received.snapshot.layoutDirection == .rightToLeft && received.coordinator === app)
		oldLink(url)
		#expect(opens == 1)
		let freshLink = try #require(received.openURL)
		freshLink(url)
		CommentPresentationBridge<CommentReplyNavigationController>.dismantleUIViewController(nav, coordinator: ())
		freshLink(url)
		#expect(opens == 2)
	}

	@Test @MainActor func expandingLongCommentReflowsCollectionViewWithoutOverlap() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let controller = UIKitCommentFeedViewController()
		defer {
			controller.tearDown()
			window.isHidden = true
		}

		let longText = (1...18)
			.map { "第\($0)行非常长的测试评论文本用于触发六行截断并显示查看全文按钮" }
			.joined(separator: "\\n")
		let firstJSON = """
		{"rpid":1001,"oid":123,"mid":8888,"rcount":0,"like":1,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"长评论作者","avatar":""},
		 "content":{"message":"\(longText)"}}
		"""
		let secondJSON = """
		{"rpid":1002,"oid":123,"mid":8889,"rcount":0,"like":2,"ctime":1700000001,
		 "member":{"mid":"8889","uname":"第二条评论作者","avatar":""},
		 "content":{"message":"这是紧跟在长评论下方的第二条评论"}}
		"""
		let first = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(firstJSON.utf8))
		let second = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(secondJSON.utf8))

		let items = [first, second].map { comment in
			UIKitCommentFeedItem(comment: comment, nativeRow: {
				CommentRowView(comment: comment, bypassContentFilter: true, onViewThread: { _ in })
			})
		}

		window.rootViewController = controller
		window.makeKeyAndVisible()
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: items, skeletonCount: 0, showsItemDividers: true, dividerLeadingInset: 48
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)

		RunLoop.main.run(until: Date().addingTimeInterval(0.2))
		window.layoutIfNeeded()
		controller.collectionView.layoutIfNeeded()

		let collection = controller.collectionView
		let cell0 = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)))
		let cell1 = try #require(collection.cellForItem(at: IndexPath(item: 1, section: 0)))

		func buttons(in view: UIView) -> [UIButton] {
			view.subviews.flatMap { child in
				((child as? UIButton).map { [$0] } ?? []) + buttons(in: child)
			}
		}

		let title = String(localized: "View Full Text")
		let moreButton = try #require(buttons(in: cell0).first { $0.title(for: .normal) == title })
		#expect(!moreButton.isHidden)

		let cell0Before = cell0.frame
		let cell1Before = cell1.frame

		moreButton.sendActions(for: .touchUpInside)
		RunLoop.main.run(until: Date().addingTimeInterval(0.2))
		window.layoutIfNeeded()
		collection.layoutIfNeeded()

		let cell0After = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0))).frame
		let cell1After = try #require(collection.cellForItem(at: IndexPath(item: 1, section: 0))).frame

		print("BEFORE expand: cell0=\(cell0Before) cell1=\(cell1Before)")
		print("AFTER  expand: cell0=\(cell0After) cell1=\(cell1After)")

		#expect(cell0After.height > cell0Before.height + 40)
		#expect(cell0After.maxY <= cell1After.minY + 1)
	}

	@Test @MainActor func expandingLongCommentInScrolledListPersistsAcrossReuseWithoutOverlap() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let controller = UIKitCommentFeedViewController()
		defer {
			controller.tearDown()
			window.isHidden = true
		}

		let longText = (1...18)
			.map { "第\($0)行非常长的测试评论文本用于触发六行截断并显示查看全文按钮" }
			.joined(separator: "\\n")
		let items: [UIKitCommentFeedItem] = try (0..<40).map { offset in
			let rpid = 9001 + offset
			let message = offset.isMultiple(of: 5) ? longText : "普通测试评论内容 \(rpid)"
			let json = """
			{"rpid":\(rpid),"oid":123,"mid":8888,"rcount":0,"like":\(offset),"ctime":\(1700000000 + offset),
			 "member":{"mid":"8888","uname":"用户\(rpid)","avatar":""},
			 "content":{"message":"\(message)"}}
			"""
			let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
			return UIKitCommentFeedItem(comment: comment, nativeRow: {
				CommentRowView(comment: comment, bypassContentFilter: true, onViewThread: { _ in })
			})
		}

		window.rootViewController = controller
		window.makeKeyAndVisible()
		controller.apply(config: UIKitCommentFeedConfiguration(
			items: items, skeletonCount: 0, showsItemDividers: true, dividerLeadingInset: 48
		), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)

		let collection = controller.collectionView
		func pumpAndLayout(_ seconds: TimeInterval = 0.2) {
			RunLoop.main.run(until: Date().addingTimeInterval(seconds))
			window.layoutIfNeeded()
			collection.layoutIfNeeded()
		}
		func buttons(in view: UIView) -> [UIButton] {
			view.subviews.flatMap { child in
				((child as? UIButton).map { [$0] } ?? []) + buttons(in: child)
			}
		}
		func assertNoVisibleOverlaps(_ context: String) {
			let sorted = collection.indexPathsForVisibleItems
				.sorted { $0.item < $1.item }
				.compactMap { path -> (IndexPath, CGRect)? in
					collection.cellForItem(at: path).map { (path, $0.frame) }
				}
			#expect(!sorted.isEmpty, "Expected visible cells at \(context)")
			for i in 0..<(sorted.count - 1) {
				let a = sorted[i]
				let b = sorted[i + 1]
				#expect(a.1.maxY <= b.1.minY + 1, "Overlap at \(context): item \(a.0.item) \(a.1) vs item \(b.0.item) \(b.1)")
			}
		}

		let targetPath = IndexPath(item: 15, section: 0)
		pumpAndLayout(0.2)
		collection.scrollToItem(at: targetPath, at: .top, animated: false)
		pumpAndLayout(0.2)

		let targetBeforeCell = try #require(collection.cellForItem(at: targetPath))
		let title = String(localized: "View Full Text")
		let moreButton = try #require(buttons(in: targetBeforeCell).first { $0.title(for: .normal) == title })
		#expect(!moreButton.isHidden)
		let beforeHeight = targetBeforeCell.frame.height

		moreButton.sendActions(for: .touchUpInside)
		pumpAndLayout(0.2)

		let targetAfterCell = try #require(collection.cellForItem(at: targetPath))
		let afterExpandHeight = targetAfterCell.frame.height
		#expect(afterExpandHeight > beforeHeight + 40)
		assertNoVisibleOverlaps("after-expand-item-15")

		// Scroll far down to force reuse, then scroll back to item 15.
		collection.scrollToItem(at: IndexPath(item: 38, section: 0), at: .bottom, animated: false)
		pumpAndLayout(0.2)
		collection.scrollToItem(at: targetPath, at: .top, animated: false)
		pumpAndLayout(0.2)

		let targetReusedCell = try #require(collection.cellForItem(at: targetPath))
		let reusedMore = try #require(buttons(in: targetReusedCell).first { $0.title(for: .normal) == title })
		#expect(reusedMore.isHidden)
		#expect(targetReusedCell.frame.height > beforeHeight + 40)
		assertNoVisibleOverlaps("after-reuse-return-item-15")
	}

	@Test @MainActor func nativeToastAndVideoDetailOverlayDoNotHangDuringAnimatedRotation() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
		let root = UIViewController()
		defer { window.isHidden = true }

		let nativeToast = NativeToastView()
		nativeToast.translatesAutoresizingMaskIntoConstraints = false
		nativeToast.isHidden = true
		root.view.addSubview(nativeToast)
		NSLayoutConstraint.activate([
			nativeToast.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
			nativeToast.bottomAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
			nativeToast.leadingAnchor.constraint(greaterThanOrEqualTo: root.view.leadingAnchor, constant: 16),
			nativeToast.trailingAnchor.constraint(lessThanOrEqualTo: root.view.trailingAnchor, constant: -16),
		])

		let overlay = VideoDetailToastOverlay(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
		overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		root.view.addSubview(overlay)

		window.rootViewController = root
		window.makeKeyAndVisible()
		window.layoutIfNeeded()

		let sample = ToastMessage(text: "已添加到收藏夹", style: .success)

		// Phase 1: hidden native toast + overlay with nil message
		let startHidden = CFAbsoluteTimeGetCurrent()
		UIView.animate(withDuration: 0.25) {
			window.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
			window.layoutIfNeeded()
		}
		RunLoop.main.run(until: Date().addingTimeInterval(0.35))
		#expect(CFAbsoluteTimeGetCurrent() - startHidden < 2.0)

		// Phase 2: visible configured native toast + overlay with active message
		nativeToast.configure(sample)
		nativeToast.isHidden = false
		overlay.update(sample, panelWidth: 380, immersiveInset: nil,
					   motion: AppMotionPreferences(reduceMotion: false, prefersCrossFade: false),
					   animated: false)
		window.layoutIfNeeded()

		let startVisible = CFAbsoluteTimeGetCurrent()
		UIView.animate(withDuration: 0.25) {
			window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
			window.layoutIfNeeded()
		}
		RunLoop.main.run(until: Date().addingTimeInterval(0.35))
		#expect(CFAbsoluteTimeGetCurrent() - startVisible < 2.0)
	}

	@Test @MainActor func glassBackdropContainersDoNotHangDuringAnimatedRotation() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
		let root = UIViewController()
		defer { window.isHidden = true }

		let commentComposer = CommentComposerPanelView(frame: .zero)
		let chatComposer = ChatComposerView(frame: .zero)
		let playlistButton = FloatingPlaylistButton(frame: .zero)
		let bottomContent = UILabel()
		bottomContent.text = "Bottom"
		let rootBottomSurface = RootBottomSurface(content: bottomContent, showsSurface: true)
		let standaloneBackdrop = GlassBackdropSurface(frame: .zero)
		standaloneBackdrop.apply(.init(shape: .capsule, interactive: true))

		let views: [UIView] = [
			commentComposer,
			chatComposer,
			playlistButton,
			rootBottomSurface,
			standaloneBackdrop,
		]
		for view in views {
			view.translatesAutoresizingMaskIntoConstraints = false
			root.view.addSubview(view)
		}

		NSLayoutConstraint.activate([
			standaloneBackdrop.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: 12),
			standaloneBackdrop.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
			standaloneBackdrop.widthAnchor.constraint(equalToConstant: 200),
			standaloneBackdrop.heightAnchor.constraint(equalToConstant: 44),

			playlistButton.topAnchor.constraint(equalTo: standaloneBackdrop.bottomAnchor, constant: 12),
			playlistButton.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
			playlistButton.heightAnchor.constraint(equalToConstant: 44),

			rootBottomSurface.topAnchor.constraint(equalTo: playlistButton.bottomAnchor, constant: 12),
			rootBottomSurface.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
			rootBottomSurface.heightAnchor.constraint(equalToConstant: 44),

			chatComposer.leadingAnchor.constraint(equalTo: root.view.leadingAnchor, constant: 12),
			chatComposer.trailingAnchor.constraint(equalTo: root.view.trailingAnchor, constant: -12),
			chatComposer.bottomAnchor.constraint(equalTo: commentComposer.topAnchor, constant: -12),

			commentComposer.leadingAnchor.constraint(equalTo: root.view.leadingAnchor, constant: 12),
			commentComposer.trailingAnchor.constraint(equalTo: root.view.trailingAnchor, constant: -12),
			commentComposer.bottomAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
		])

		window.rootViewController = root
		window.makeKeyAndVisible()
		window.layoutIfNeeded()

		let startToLandscape = CFAbsoluteTimeGetCurrent()
		UIView.animate(withDuration: 0.25) {
			window.frame = CGRect(x: 0, y: 0, width: 956, height: 440)
			window.layoutIfNeeded()
		}
		RunLoop.main.run(until: Date().addingTimeInterval(0.35))
		#expect(CFAbsoluteTimeGetCurrent() - startToLandscape < 2.0)

		let startToPortrait = CFAbsoluteTimeGetCurrent()
		UIView.animate(withDuration: 0.25) {
			window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
			window.layoutIfNeeded()
		}
		RunLoop.main.run(until: Date().addingTimeInterval(0.35))
		#expect(CFAbsoluteTimeGetCurrent() - startToPortrait < 2.0)
	}

	@Test @MainActor func commentRowInteractionStateIsolatesFeeds() {
		let feedA = CommentRowInteractionState()
		let feedB = CommentRowInteractionState()

		feedA.markMessageExpanded(1234)
		#expect(feedA.isMessageExpanded(1234))
		#expect(!feedB.isMessageExpanded(1234))

		feedA.reset()
		#expect(!feedA.isMessageExpanded(1234))
		#expect(!feedB.isMessageExpanded(1234))
	}
}

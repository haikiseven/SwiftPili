import Foundation
import Testing
import UIKit
import WebKit
@testable import SwiftPili

@MainActor
@Suite("Article reader page")
struct ArticleReaderPageTests {
	@Test func longParagraphEstimateMatchesReaderAndReflows() throws {
		let style = ArticleTypographySnapshot(fontScale: 1.15, lineSpacing: 9)
		let block = ArticleBlock.paragraph(AttributedString(String(repeating: "正文排版与滚动稳定性。Long paragraphs. ", count: 70)))
		let view = try #require(ArticleBlockView.makeNativeView(block: block, typography: style,
			openURL: { _ in }, openImage: {}) as? ArticleTextView)
		for width: CGFloat in [330, 650] {
			let estimate = ArticleBlockView.estimatedHeight(block, typography: style, width: width)
			let fitted = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
			#expect(estimate > 300)
			#expect(abs(estimate - fitted) < fitted * 0.05)
		}
		let image = try #require(ArticlePicture(source: "https://example.org/a", width: 1, height: 12))
		#expect(ArticleBlockView.estimatedHeight(.image(image), typography: style, width: 320) == 1920)
	}

	@Test(arguments: [false, true])
	func dividedReadingKeepsCommentsInsideSafePane(rtl: Bool) throws {
		let safe = CGRect(x: 12, y: 48, width: 896, height: 601)
		let fold = CGRect(x: 460, y: 0, width: 30, height: 669)
		let panes = try #require(DetailSplitPolicy.panes(in: safe, division: fold, rtl: rtl))
		let article = ArticleReaderSplitLayout(bounds: safe, hasComments: true, rightToLeft: rtl, panes: panes)
		let moment = MomentDetailSplitLayout(bounds: safe, showsPanel: true, rightToLeft: rtl, division: fold)
		#expect(article.primary == moment.primary && article.panel == moment.panel)
		#expect(safe.contains(article.primary) && safe.contains(article.panel))
		#expect(!article.primary.intersects(fold) && !article.panel.intersects(fold))
		#expect((article.primary.minX > article.panel.minX) == rtl)
		#expect(DetailSplitPolicy.panes(in: safe, division: nil, rtl: rtl) == nil)
		#expect(DetailSplitPolicy.panes(in: safe, division: fold.offsetBy(dx: 160, dy: 0), rtl: rtl) == nil)
	}

	@Test func articleRouteStateFollowsReaderAndInvalidatesOnTearDown() {
		let state = ArticleRouteState()
		#expect(state.title == nil)
		#expect(!state.isCurrent())

		let page = ArticleReaderPageController()
		let account = BlocklistManager.AccountSource.capture()
		page.prepareReader(cvid: 42, account: account)
		state.update(cvid: 42, title: "Article", presentation: page.readerPresentation)
		#expect(state.title == "Article")
		#expect(state.isCurrent())

		page.prepareReader(cvid: 43, account: account)
		#expect(!state.isCurrent())
		state.update(cvid: 43, title: "Article", presentation: page.readerPresentation)
		#expect(state.isCurrent())
		let host: any UIKitCollectionControllable = page
		host.tearDown()
		#expect(!state.isCurrent())
	}

	@Test func readerSessionFollowsArticleAndAccount() {
		let page = ArticleReaderPageController()
		defer { page.tearDown() }
		let account = BlocklistManager.AccountSource(mid: "7", identityRevision: 1, sessionGeneration: UUID())
		page.prepareReader(cvid: 42, account: account)
		let model = page.readerModel
		let comments = page.readerPresentation
		comments.showingThread = true
		page.prepareReader(cvid: 42, account: account)
		#expect(page.readerModel === model)
		#expect(page.readerPresentation.showingThread)

		page.prepareReader(cvid: 43, account: account)
		#expect(comments.page == nil)
		#expect(page.readerModel !== model)
		#expect(!page.readerPresentation.showingThread)
		#expect(page.readerPresentation.page === page)

		let previous = page.readerPresentation
		previous.showingThread = true
		let renewed = BlocklistManager.AccountSource(mid: "7", identityRevision: 1, sessionGeneration: UUID())
		page.prepareReader(cvid: 43, account: renewed)
		#expect(previous.page == nil)
		#expect(!page.readerPresentation.showingThread)
		#expect(page.readerAccount == renewed)
	}

	@Test func tearDownCancelsReaderTasks() {
		let page = ArticleReaderPageController()
		let generation = page.readerGeneration
		var refreshes = 0
		page.readerBinder.start(derive: {}, apply: { _, _ in refreshes += 1 })
		#expect(refreshes == 1)
		#expect(page.readerBinder.isActive)
		let reader = Task { @MainActor in await Task.yield() }
		let author = Task { @MainActor in await Task.yield() }
		page.readerID = 42
		page.readerTask = reader
		page.authorTask = author

		page.tearDown()

		page.readerBinder.invalidate(forceApply: true)
		#expect(refreshes == 1)
		#expect(!page.readerBinder.isActive)
		#expect(page.readerGeneration != generation)
		#expect(reader.isCancelled)
		#expect(author.isCancelled)
		#expect(page.readerTask == nil)
		#expect(page.authorTask == nil)
		#expect(page.readerID == nil)
	}

	@Test("Split geometry preserves the article companion contract and mirrors for RTL")
	func splitGeometry() {
		// Minimum, proportional (34%), and maximum companion widths.
		let cases: [(CGFloat, CGFloat)] = [(900, 360), (1100, 374), (1366, 400)]
		for (width, expectedWidth) in cases {
			let bounds = CGRect(x: 8, y: 12, width: width, height: 740)
			let ltr = ArticleReaderSplitLayout(bounds: bounds, hasComments: true, rightToLeft: false)
			let rtl = ArticleReaderSplitLayout(bounds: bounds, hasComments: true, rightToLeft: true)

			#expect(ltr.panel.width == expectedWidth)
			#expect(ltr.panel.minY == bounds.minY + AppSpacing.l)
			#expect(ltr.panel.maxY == bounds.maxY - DetailStageLayout.outerMargin)
			#expect(ltr.panel.maxX == bounds.maxX - DetailStageLayout.outerMargin)
			#expect(ltr.primary.maxX == ltr.panel.minX)
			#expect(rtl.primary.minX == rtl.panel.maxX)
			#expect(rtl.panel.minX == bounds.minX + DetailStageLayout.outerMargin)
			#expect(rtl.primary.size == ltr.primary.size)
		}

		let single = ArticleReaderSplitLayout(
			bounds: CGRect(x: 0, y: 0, width: 640, height: 500), hasComments: false, rightToLeft: false
		)
		#expect(single.primary == CGRect(x: 0, y: 0, width: 640, height: 500))
		#expect(single.panel == .zero)
	}

	@Test func commentsClearNavigationAndArticleActionsAfterResizing() async throws {
		let scene = try await activeMessageTestScene()
		guard scene.traitCollection.userInterfaceIdiom == .pad else { return }
		let reader = ArticleReaderPageController()
		reader.title = String(localized: "Article")
		let navigation = UINavigationController(rootViewController: reader)
		let host = UIViewController()
		let window = UIWindow(windowScene: scene)
		window.rootViewController = host
		host.addChild(navigation)
		host.view.addSubview(navigation.view)
		navigation.didMove(toParent: host)
		window.isHidden = false
		defer {
			reader.tearDown()
			window.isHidden = true
			window.rootViewController = nil
		}
		let model = ArticleReaderViewModel()
		let url = try #require(URL(string: "https://www.bilibili.com/read/cv123"))
		let actions = NativeArticleActions(model: model, source: nil, url: url)
		let actionRow = actions.makeView(model: model)
		let inline = CommentSectionHeading.makeView(total: 42)
		let content = ArticleReaderContent(
			article: [.init(id: "actions", fingerprint: actions, nativeView: { actionRow })],
			inlineHeading: .init(id: "heading", fingerprint: 42, nativeView: { inline }),
			comments: .init(), composer: nil, total: 42, sort: .latest, onSort: { _ in })
		reader.showReader(content, environment: .init(snapshot: .init(horizontalSizeClass: .regular)), preferences: .shared)
		for size in [CGSize(width: 834, height: 570), CGSize(width: 390, height: 700), CGSize(width: 830, height: 530)] {
			navigation.view.frame = CGRect(origin: .zero, size: size)
			navigation.traitOverrides.horizontalSizeClass = size.width > 700 ? .regular : .compact
			navigation.view.setNeedsLayout()
			navigation.view.layoutIfNeeded()
			await Task.yield()
			reader.view.layoutIfNeeded()
			reader.primary.collectionView.layoutIfNeeded()
			let safe = reader.view.safeAreaLayoutGuide.layoutFrame
			if size.width > 700 {
				let bar = navigation.navigationBar.convert(navigation.navigationBar.bounds, to: reader.view)
				#expect(!reader.panel.isHidden && reader.navigationItem.rightBarButtonItem != nil)
				#expect(reader.panel.frame.minY >= max(bar.maxY, safe.minY) + AppSpacing.l)
				#expect(reader.panel.frame.maxY <= safe.maxY)
				#expect(reader.sortControl.convert(reader.sortControl.bounds, to: reader.view).minY >= bar.maxY)
			} else {
				#expect(reader.panel.isHidden)
				try #require(inline.window != nil && actionRow.window != nil)
				let actionsFrame = actionRow.convert(actionRow.bounds, to: reader.view)
				#expect(actionsFrame.height >= ContentActionStyle.rowHeight)
				#expect(actionsFrame.maxY < inline.convert(inline.bounds, to: reader.view).minY)
			}
			let image = UIGraphicsImageRenderer(bounds: CGRect(origin: .zero, size: CGSize(width: size.width, height: 244)))
			Attachment.record(image.pngData { navigation.view.layer.render(in: $0.cgContext) },
							  named: "Article-comments-\(Int(size.width)).png")
		}
	}

	@Test("UIKit page owns the two feeds, fixed comment chrome, refresh and interactive keyboard dismissal")
	func controllerContainment() throws {
		let controller = ArticleReaderPageController()
		defer { controller.tearDown() }
		controller.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)

		let article = UIKitCommentFeedItem(id: "article", fingerprint: 1, nativeView: {
			let view = UIView()
			view.heightAnchor.constraint(equalToConstant: 80).isActive = true
			return view
		})
		var selected: [CommentSort] = []
		let commentFeed = UIKitCommentFeedConfiguration(
			items: [],
			keyboardDismissMode: .interactive,
			onRefresh: { true }
		)
		controller.apply(
			article: [article], comments: commentFeed, total: 42, sort: .latest,
			environment: CommentFeedEnvironment(snapshot: .init()),
			onSort: { selected.append($0) }
		)
		controller.view.layoutIfNeeded()

		#expect(controller.primaryPage.parent === controller)
		#expect(controller.primary.parent === controller.primaryPage)
		#expect(controller.commentPage.parent === controller)
		#expect(controller.comments.parent === controller.commentPage)
		#expect(controller.commentPage.view.superview === controller.panel)
		#expect(!controller.panel.isHidden)
		#expect(controller.primaryPage.view.frame.maxX == controller.panel.frame.minX)
		controller.additionalSafeAreaInsets = .init(top: 0, left: 44, bottom: 0, right: 12)
		controller.view.setNeedsLayout()
		controller.view.layoutIfNeeded()
		let safeBounds = controller.view.safeAreaLayoutGuide.layoutFrame
		#expect(controller.primaryPage.view.frame.minX == safeBounds.minX)
		#expect(controller.panel.frame.maxX <= safeBounds.maxX)
		controller.additionalSafeAreaInsets = .zero
		#expect(controller.primary.collectionView.refreshControl == nil)
		#expect(controller.comments.collectionView.refreshControl != nil)
		#expect(controller.primary.collectionView.keyboardDismissMode == .interactive)
		#expect(controller.comments.collectionView.keyboardDismissMode == .interactive)
		#expect(controller.sortControl.isHidden == false)
		#expect((controller.heading.arrangedSubviews.last as? UILabel)?.text == FormatUtils.viewCount(42))

		let buttons: [UIButton] = descendants(of: controller.sortControl)
			.compactMap { $0 as? UIButton }
			.filter { !$0.showsMenuAsPrimaryAction }
		#expect(buttons.count == CommentSort.allCases.count)
		let latest = try #require(buttons.first { $0.accessibilityTraits.contains(.selected) })
		#expect(latest === buttons[1])
		let top = try #require(buttons.first { !$0.accessibilityTraits.contains(.selected) })
		top.sendActions(for: .primaryActionTriggered)
		#expect(selected == [.top])

		controller.apply(
			article: [article], comments: nil, total: 0, sort: nil,
			environment: CommentFeedEnvironment(snapshot: .init()),
			onSort: { selected.append($0) }
		)
		controller.view.layoutIfNeeded()
		#expect(controller.panel.isHidden)
		#expect(controller.primaryPage.view.frame == controller.view.bounds)
		#expect(controller.sortControl.isHidden)
		#expect((controller.heading.arrangedSubviews.last as? UILabel)?.isHidden == true)
	}

	@Test func composerFollowsCompanionPanelAndDetachesWhenHidden() throws {
		let page = ArticleReaderPageController()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
		let draft = SingleDraftCommentComposer()
		let composer = draft.configuration(bezelAware: false, reduceTransparency: true, animated: false,
										  isCurrent: { true }, isVisible: { true }) { _ in .accepted }
		func apply(_ direction: UIUserInterfaceLayoutDirection, visible: Bool = true) {
			page.apply(article: [], comments: visible ? .init() : nil, total: 0, sort: nil,
					   environment: .init(snapshot: .init(layoutDirection: direction)),
					   composer: composer, onSort: { _ in })
			page.view.layoutIfNeeded()
		}
		apply(.leftToRight)
		let dock = try #require(page.commentPage.dock)
		#expect(dock.convert(dock.bounds, to: page.view).midX == page.panel.frame.midX)
		apply(.rightToLeft)
		#expect(page.commentPage.dock === dock)
		#expect(page.panel.frame.maxX == page.primaryPage.view.frame.minX)
		#expect(dock.convert(dock.bounds, to: page.view).midX == page.panel.frame.midX)
		apply(.rightToLeft, visible: false)
		#expect(page.commentPage.dock == nil && dock.superview == nil && dock.panel.dockSlot == nil)
	}

	@Test("Article feed clearance keeps the composer out of both single and split scrolling content")
	func feedClearance() {
		#expect(ArticleFeedLayout.singleColumn(composerVisible: true).bottomClearance == 88)
		#expect(ArticleFeedLayout.singleColumn(composerVisible: true, composerExpanded: true).bottomClearance == 140)
		#expect(ArticleFeedLayout.singleColumn(composerVisible: false).bottomClearance == AppSpacing.l)
		#expect(ArticleFeedLayout.companion(composerVisible: true).bottomClearance == 96)
		#expect(ArticleFeedLayout.companion(composerVisible: true, composerExpanded: true).bottomClearance == 144)
		#expect(ArticleFeedLayout.companion(composerVisible: false).bottomClearance == AppSpacing.l)
	}

	@Test("Typography controls persist presets, step values and reset state")
	func typographyControls() throws {
		let suiteName = "ArticleReaderPageTests-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let preferences = ArticleReaderPreferences(defaults: defaults)
		let anchor = UIBarButtonItem()
		let popover = ArticleTypographyController(preferences: preferences, anchor: anchor)
		let view = try #require(popover.view as? ArticleTypographyView)
		#expect(popover.modalPresentationStyle == .popover)
		#expect(popover.popoverPresentationController?.sourceItem === anchor)
		#expect(popover.preferredContentSize.width == 300 && popover.preferredContentSize.height > 0)

		view.presetButtons[2].sendActions(for: .touchUpInside)
		#expect(preferences.snapshot == ArticleTypographySnapshot(
			fontScale: ArticleTypographyPreset.comfortable.fontScale,
			lineSpacing: ArticleTypographyPreset.comfortable.lineSpacing
		))
		#expect(view.presetButtons[2].accessibilityTraits.contains(.selected))

		view.fontSlider.accessibilityIncrement()
		#expect(preferences.fontScale == ArticleReaderPreferences.clampFontScale(
			ArticleTypographyPreset.comfortable.fontScale + 0.05
		))
		#expect(view.fontSlider.accessibilityValue == ArticleReaderPreferences.formattedFontScale(preferences.fontScale))
		#expect(defaults.object(forKey: ArticleReaderPreferences.fontScaleKey) != nil)

		view.resetButton.sendActions(for: .touchUpInside)
		#expect(preferences.isDefault)
		#expect(view.resetButton.isEnabled == false)
		#expect(view.fontSlider.accessibilityValue == "100%")
	}

	@Test("Native article blocks retain readable text metrics and image preview actions")
	func nativeArticleBlocks() throws {
		let style = ArticleTypographySnapshot(fontScale: 1.15, lineSpacing: 9)
		let text = AttributedString("A readable article paragraph")
		let paragraph = ArticleBlockView.makeNativeView(
			block: .paragraph(text), typography: style, openURL: { _ in }, openImage: {}
		)
		let textView = try #require(paragraph as? ArticleTextView)
		#expect(textView.font?.pointSize == style.bodyPointSize)
		#expect((textView.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
				 as? NSParagraphStyle)?.lineSpacing == style.paragraphLineSpacing)

		let picture = try #require(ArticlePicture(source: "https://example.com/article.png", width: 4, height: 3))
		var previewCount = 0
		let image = try #require(ArticleBlockView.makeNativeView(
			block: .image(picture), typography: style, openURL: { _ in }, openImage: { previewCount += 1 }
		) as? NativeArticleImage)
		image.sendActions(for: .touchUpInside)
		#expect(previewCount == 1)
	}

	@Test("Resizing reuses the article scroll view and moves only comments, refresh and composer")
	func adaptivePage() throws {
		let page = ArticleReaderPageController(supportsPadSplit: true)
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 800, height: 1100)
		func item(_ id: String) -> UIKitCommentFeedItem {
			UIKitCommentFeedItem(id: id, fingerprint: id, estimatedHeight: { _ in 80 }, nativeView: {
				let view = UIView()
				view.heightAnchor.constraint(equalToConstant: 80).isActive = true
				return view
			})
		}
		let draft = SingleDraftCommentComposer()
		let composer = draft.configuration(bezelAware: false, reduceTransparency: true, animated: false,
										   isCurrent: { true }, isVisible: { true }) { _ in .accepted }
		let content = ArticleReaderContent(
			article: (0..<40).map { item("paragraph-\($0)") }, inlineHeading: item("heading"),
			comments: .init(items: [item("comment")], keyboardDismissMode: .interactive, onRefresh: { false }),
			composer: composer, total: 1, sort: .latest, onSort: { _ in }
		)
		let regular = CommentFeedEnvironment(snapshot: .init(horizontalSizeClass: .regular))
		let loading = ArticleReaderContent(
			article: content.article, inlineHeading: content.inlineHeading, comments: .init(skeletonCount: 6),
			composer: composer, total: 1, sort: .latest, onSort: { _ in }
		)
		page.showReader(loading, environment: regular, preferences: nil)
		page.view.layoutIfNeeded()
		let list = page.primary.collectionView
		list.contentOffset.y = 220
		page.showReader(content, environment: regular, preferences: nil)
		page.view.layoutIfNeeded()
		#expect(list.contentOffset.y == 220)
		#expect(page.panel.isHidden && page.primaryPage.dock != nil)
		#expect(page.primary.orderedHeaderIDs.last == AnyHashableSendable("heading"))
		#expect(page.primary.orderedItemIDs == [AnyHashableSendable("comment")])
		#expect(list.refreshControl != nil && list.scrollsToTop)
		page.showReader(content, environment: regular, preferences: nil)
		page.view.layoutIfNeeded()
		#expect(list.contentOffset.y == 220)

		let position = try #require(page.primary.captureDetailAnchor())
		page.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
		page.view.layoutIfNeeded()
		#expect(page.primary.collectionView === list)
		#expect(page.primary.captureDetailAnchor()?.key == position.key)
		#expect(!page.panel.isHidden && page.primaryPage.dock == nil && page.commentPage.dock != nil)
		#expect(page.primary.orderedHeaderIDs.count == 40 && page.primary.orderedItemIDs.isEmpty)
		#expect(page.comments.orderedItemIDs == [AnyHashableSendable("comment")])
		#expect(list.refreshControl == nil && page.comments.collectionView.refreshControl != nil)
		#expect(!page.comments.collectionView.scrollsToTop)

		page.showReader(content, environment: .init(snapshot: .init(horizontalSizeClass: .compact)), preferences: nil)
		page.view.layoutIfNeeded()
		#expect(page.panel.isHidden && page.commentPage.dock == nil && page.primaryPage.dock != nil)
		#expect(page.primary.collectionView === list && list.refreshControl != nil)
		#expect(page.primary.orderedHeaderIDs.count == 41 && page.comments.orderedItemIDs.isEmpty)
		#expect(page.primary.captureDetailAnchor()?.key == position.key)
	}

	@Test("Web fallback handles only activated native links and leaves redirects and the article in WebKit")
	func webPolicy() throws {
		let url = try #require(URL(string: "https://www.bilibili.com/read/cv123"))
		let reader = ArticleWebController(url: url)
		let shared = try #require(URL(string: "https://www.bilibili.com/read/cv123?vd_source=abc"))
		let other = try #require(URL(string: "https://www.bilibili.com/read/cv456"))
		let video = try #require(URL(string: "bilibili://video/170001"))
		let short = try #require(URL(string: "https://b23.tv/abc"))
		let blank = try #require(URL(string: "about:blank"))
		let file = URL(fileURLWithPath: "/tmp/private.html")
		#expect(reader.destination(for: shared, activated: true) == .web)
		#expect(reader.destination(for: other, activated: false) == .web)
		#expect(reader.destination(for: other, activated: true) == .native)
		#expect(reader.destination(for: short, activated: true, newWindow: true) == .native)
		#expect(reader.destination(for: video, activated: true) == .native)
		#expect(reader.destination(for: video, activated: false) == .blocked)
		#expect(reader.destination(for: file, activated: true) == .blocked)
		#expect(reader.destination(for: blank, activated: false) == .web)
		#expect(reader.destination(for: blank, activated: true, newWindow: true) == .blocked)
	}

	@Test("Web fallback reuses its private store and scroll view until replaced, then detaches both delegates")
	func webContainment() throws {
		let page = ArticleReaderPageController()
		defer { page.tearDown() }
		let url = try #require(URL(string: "https://www.bilibili.com/read/cv123"))
		page.showWeb(url, environment: .init())
		let web = try #require(page.web)
		let view = try #require(web.webView)
		#expect(web.parent === page && page.primaryPage.view.isHidden)
		#expect(!view.configuration.websiteDataStore.isPersistent)
		#expect(view.configuration.userContentController.userScripts.first?.isForMainFrameOnly == true)
		#expect(view.navigationDelegate === web && view.uiDelegate === web)
		var tapped: URL?
		page.showWeb(url, environment: .init(openURL: { tapped = $0 }))
		#expect(page.web?.webView === view)
		web.onOpenNativeLink?(url)
		#expect(tapped == url)
		let empty = ArticleReaderContent(article: [], inlineHeading: nil, comments: .init(), composer: nil,
										 total: 0, sort: nil, onSort: { _ in })
		page.showReader(empty, environment: .init(), preferences: nil)
		#expect(page.web == nil && web.parent == nil && view.superview == nil)
		#expect(view.navigationDelegate == nil && view.uiDelegate == nil && web.onOpenNativeLink == nil)
		#expect(!page.primaryPage.view.isHidden)
	}

	@Test("A selectable link survives reader styling and tall images reserve bounded uncropped space")
	func linkedTextAndTallImage() throws {
		let url = try #require(URL(string: "https://www.bilibili.com/read/cv456"))
		var text = AttributedString("Read more")
		text.link = url
		let view = try #require(ArticleBlockView.makeNativeView(
			block: .heading(text), typography: .init(), openURL: { _ in }, openImage: {}
		) as? ArticleTextView)
		#expect(view.isSelectable && !view.isEditable && !view.isScrollEnabled && !view.scrollsToTop)
		#expect(view.accessibilityTraits.contains(.header))
		#expect(view.attributedText.attribute(.link, at: 0, effectiveRange: nil) as? URL == url)
		let picture = try #require(ArticlePicture(source: "https://example.com/strip.png", width: 100, height: 3000))
		let image = NativeArticleImage(picture: picture)
		let size = image.systemLayoutSizeFitting(CGSize(width: 200, height: 0), withHorizontalFittingPriority: .required,
												 verticalFittingPriority: .fittingSizeLevel)
		#expect(size.height == 1200)
		#expect((image.subviews.first as? UIImageView)?.contentMode == .scaleAspectFit)
	}

	@Test("The accessible author header preserves profile, retry and follow actions while blocking duplicate mutations")
	func authorHeader() throws {
		var actions: [String] = []
		func row(_ relationship: DetailAuthorRelationship.Presentation) throws -> UIStackView {
			let header = ArticleReaderHeader(
				content: .init(title: "Reader", author: .init(mid: 42, name: "Author", avatarURL: nil), reads: 100),
				relationship: relationship, onAuthor: { actions.append("profile") },
				onFollow: { actions.append("follow") }, onRetry: { actions.append("retry") }
			)
			let stack = try #require(header.makeNativeView(accessibilitySize: true) as? UIStackView)
			let title = try #require(stack.arrangedSubviews.first as? ArticleTextView)
			#expect(title.text == "Reader" && title.isSelectable)
			let author = try #require(stack.arrangedSubviews[1] as? UIStackView)
			#expect(author.axis == .vertical)
			return author
		}
		let failed = try row(.failed)
		let profile = try #require(failed.arrangedSubviews.first as? UIControl)
		#expect(profile.accessibilityLabel == "Author")
		profile.sendActions(for: .touchUpInside)
		(failed.arrangedSubviews.last as? UIButton)?.sendActions(for: .touchUpInside)
		let ready = try row(.ready(following: false, isMutating: false))
		(ready.arrangedSubviews.last as? UIButton)?.sendActions(for: .touchUpInside)
		let busy = try row(.ready(following: true, isMutating: true))
		#expect((busy.arrangedSubviews.last as? UIButton)?.isEnabled == false)
		#expect(actions == ["profile", "retry", "follow"])
	}

	private func descendants(of view: UIView) -> [UIView] {
		view.subviews + view.subviews.flatMap { descendants(of: $0) }
	}

	@Test func titleAndBylinePrecedeTheIllustrationAndQuote() throws {
		let picture = try #require(ArticlePicture(source: "https://example.com/cover.jpg", width: 800, height: 320))
		var previews = 0
		let header = ArticleReaderHeader(content: .init(title: "散步时，街角的光是怎样变化的？", banner: picture,
			author: .init(mid: 42, name: "山间摄影", avatarURL: nil), reads: 6200),
			relationship: .ready(following: false, isMutating: false), onAuthor: {}, onFollow: {}, onRetry: {},
			onBanner: { previews += 1 })
		let stack = try #require(header.makeNativeView(accessibilitySize: false) as? UIStackView)
		#expect(stack.arrangedSubviews.first is ArticleTextView)
		let banner = try #require(stack.arrangedSubviews.last as? NativeArticleImage)
		banner.sendActions(for: .touchUpInside)
		#expect(previews == 1)
		let style = ArticleTypographySnapshot()
		let quote = ArticleBlock.quote(AttributedString("等到最后一束光落在街角，快门才有了意义。"))
		for block in [ArticleBlock.heading(AttributedString("从黄昏开始")),
					  .paragraph(AttributedString("出发的时候，雨刚停。沿着旧街向西走，屋檐的影子一点点爬上了墙。")), quote] {
			stack.addArrangedSubview(ArticleBlockView.makeNativeView(block: block, typography: style, openURL: { _ in }, openImage: {}))
		}
		for width: CGFloat in [304, 680] {
			let fitted = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
													  verticalFittingPriority: .fittingSizeLevel)
			stack.frame = CGRect(origin: .zero, size: fitted)
			stack.layoutIfNeeded()
			let block = try #require(stack.arrangedSubviews.last as? ArticleTextView)
			#expect(abs(block.bounds.height - ArticleBlockView.estimatedHeight(quote, typography: style, width: width)) < 3)
			#expect(banner.frame.minY >= stack.arrangedSubviews[1].frame.maxY)
			Attachment.record(UIGraphicsImageRenderer(bounds: stack.bounds).pngData {
				stack.layer.render(in: $0.cgContext)
			}, named: "Reader-\(Int(width)).png")
		}
	}

}

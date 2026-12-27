import Foundation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Moment detail container")
struct MomentDetailContainerTests {
	private typealias Section = MomentDetailView.InteractionSection
	private typealias Item = DynamicFeedResult.DynamicItem
	private typealias Input = MomentDetailSnapshotInput

	@Test func forwardRowHeightStabilizesAfterResizing() throws {
		let item = try JSONDecoder().decode(DynamicForwardItem.self, from: Data("""
		{"id_str":"123","pub_time":"12:34","user":{"name":"转发用户","mid":123},"desc":{"text":"转发并附上评论"}}
		""".utf8))
		let row = MomentForwardRow(item).makeView(actions: content(item: nil, section: .forwards).actions)
		for width: CGFloat in [340, 740, 340] {
			func measure() -> CGFloat {
				row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
					withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
			}
			let height = measure()
			row.frame = CGRect(x: 0, y: 0, width: width, height: height)
			row.layoutIfNeeded()
			#expect(height > 0 && height.isFinite)
			#expect(abs(measure() - height) < 1)
		}
	}

	@Test("Panel tracks the former split layout and mirrors without changing readable width")
	func layout() {
		typealias Original = DetailCompanionSplitLayout<EmptyView, EmptyView>
		for width: CGFloat in [900, 1100, 1366] {
			let bounds = CGRect(x: 8, y: 12, width: width, height: 740)
			let ltr = MomentDetailSplitLayout(bounds: bounds, showsPanel: true, rightToLeft: false)
			let rtl = MomentDetailSplitLayout(bounds: bounds, showsPanel: true, rightToLeft: true)
			#expect(ltr.panel.width == Original.companionWidth(containerWidth: width))
			#expect(ltr.panel.minY == bounds.minY + 16)
			#expect(ltr.panel.maxY == bounds.maxY - 24)
			#expect(ltr.panel.maxX == bounds.maxX - 24)
			#expect(ltr.primary.maxX == ltr.panel.minX)
			#expect(rtl.primary.minX == rtl.panel.maxX)
			#expect(rtl.panel.minX == bounds.minX + 24)
			#expect(rtl.primary.size == ltr.primary.size)
			let readable = min(ReadableWidth.feed, ltr.primary.width - 2 * MomentDetailSplitLayout.primaryInset)
			#expect(readable == Original.primaryContentWidth(containerWidth: width))
		}
	}

	@Test("Only the native card occupies the primary column; the fixed header sits outside the feed")
	func childContainment() throws {
		let controller = MomentDetailSplitController()
		let single = MomentDetailCollectionViewController()
		defer { controller.tearDown(); single.tearDown() }
		controller.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
		let loading = content(item: nil)
		controller.apply(loading, environment: .init(), feedEnvironment: .init())
		controller.view.layoutIfNeeded()
		let panel = try #require(controller.header.superview)
		#expect(panel.isHidden)
		let reserved = MomentDetailSplitLayout(bounds: controller.view.bounds, showsPanel: true, rightToLeft: false,
											   division: controller.view.activeVerticalDivision).primary
		#expect(controller.primary.view.frame == reserved)

		let loaded = content(item: try item(), skeletons: 6)
		controller.apply(loaded, environment: .init(), feedEnvironment: .init())
		controller.view.layoutIfNeeded()
		#expect(controller.primary.parent === controller)
		#expect(controller.feed.parent === controller)
		#expect(!panel.isHidden)
		#expect(panel.frame.width == 374)
		#expect(controller.primary.view.frame.maxX == panel.frame.minX)
		#expect(controller.primary.view.frame == reserved)
		#expect(controller.feed.view.superview === panel)
		// A one-pixel divider is a repeating fraction of a point on 3x displays.
		#expect(abs(controller.feed.view.frame.minY - controller.header.frame.maxY) < 0.0001)
		#expect(controller.feed.view.frame.maxY == panel.bounds.maxY)
		#expect(controller.feed.config.skeletonCount == 6)
		#expect(controller.feed.config.keyboardDismissMode == .interactive)
		#expect(controller.feed.config.bottomClearance == 76)
		#expect(controller.feed.config.onRefresh != nil)
		let primaryList = try #require(controller.primary.view.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(primaryList.refreshControl == nil)
		#expect(primaryList.keyboardDismissMode == .interactive)
		single.view.frame = controller.view.bounds
		single.apply(view: loaded, hostEnvironment: .init(), externalBottomSafeAreaInset: 34)
		single.view.layoutIfNeeded()
		let singleList = try #require(single.view.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(singleList.refreshControl != nil)
		#expect(singleList.keyboardDismissMode == .onDrag)
		#expect(singleList.numberOfSections == 2)
		#expect(primaryList.numberOfSections == 1)

		controller.apply(loading, environment: .init(), feedEnvironment: .init())
		controller.view.layoutIfNeeded()
		#expect(panel.isHidden)
		#expect(controller.feed.config.skeletonCount == 0)
		#expect(controller.primary.view.frame == reserved)
	}

	@Test("Single and split pages mount one dock, replace callbacks, and release old composers")
	func dockOwnership() throws {
		let single = MomentDetailCollectionViewController()
		let split = MomentDetailSplitController()
		let model = MomentDetailViewModel(initialDynamicId: "parent")
		let state = MomentCommentComposerState()
		var calls: [String] = []
		func config(_ draft: MomentCommentComposerState, _ name: String) -> MomentDockConfiguration {
			.init(viewModel: model, dynamicId: "parent", state: draft, onRepost: {},
				  onLike: { calls.append(name) }, onRequireLogin: {}, reduceMotion: true, reduceTransparency: false)
		}
		var loaded = content(item: try item())
		loaded.dock = config(state, "old")
		single.apply(view: loaded, hostEnvironment: .init(), externalBottomSafeAreaInset: 34)
		let dock = try #require(single.view.subviews.compactMap { $0 as? MomentBottomDockView }.first)
		let slot = try #require(dock.panel.dockSlot)
		#expect(dock.bottomInset >= 34)
		loaded.dock = config(state, "new")
		single.apply(view: loaded, hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		#expect(single.view.subviews.last === dock)
		#expect(slot.panel === dock.panel)
		dock.like.sendActions(for: .touchUpInside)
		#expect(calls == ["new"])
		loaded.dock = config(MomentCommentComposerState(), "replacement")
		single.apply(view: loaded, hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		#expect(dock.superview == nil && slot.panel == nil)
		let replacement = try #require(single.view.subviews.last as? MomentBottomDockView)
		single.tearDown()
		#expect(replacement.superview == nil)
		split.apply(loaded, environment: .init(), feedEnvironment: .init())
		let panel = try #require(split.header.superview)
		let companion = try #require(panel.subviews.last as? MomentBottomDockView)
		#expect(!split.primary.view.subviews.contains { $0 is MomentBottomDockView })
		split.apply(content(item: nil), environment: .init(), feedEnvironment: .init())
		#expect(companion.superview == nil)
		split.tearDown()
	}

	@Test(arguments: [false, true])
	func pinnedTabsStayBelowNavigationBar(dark: Bool) async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let single = MomentDetailCollectionViewController()
		single.title = "动态详情"
		let origin = UIViewController()
		let nav = UINavigationController(rootViewController: origin)
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *) {
			let page = MomentDetailPageController(dynamicId: "parent")
			#expect(page.preferredVerticalBarBehavior == .disabled)
			#expect(single.preferredVerticalBarBehavior == page.preferredVerticalBarBehavior)
		}
		#endif
		nav.overrideUserInterfaceStyle = dark ? .dark : .light
		let previousKey = scene.keyWindow
		window.rootViewController = nav
		window.makeKeyAndVisible()
		defer { single.tearDown(); window.isHidden = true; previousKey?.makeKey() }
		nav.view.layoutIfNeeded()
		let originalInsets = origin.view.safeAreaInsets
		nav.pushViewController(single, animated: false)
		try await Task.sleep(for: .milliseconds(350))
		nav.view.layoutIfNeeded()
		let list = try #require(single.view.subviews.compactMap { $0 as? UICollectionView }.first)
		let post = try JSONDecoder().decode(Item.self, from: Data("""
		{"id_str":"parent","modules":{"module_author":{"mid":7,"pub_ts":1700000000,"name":"沿途放映室"},
		"module_dynamic":{"desc":{"text":"在海边等了三趟电车，终于等到夕阳把车窗点亮。回家以后，凭记忆画下了这一幕。"}}}}
		""".utf8))
		let feed = CommentFeedEnvironment(snapshot: .init(colorScheme: nav.overrideUserInterfaceStyle))
		single.apply(view: content(item: post, comments: try comments(1...60)), hostEnvironment: feed, externalBottomSafeAreaInset: 0)
		single.view.layoutIfNeeded()
		list.layoutIfNeeded()
		let end = try #require(list.layoutAttributesForItem(at: .init(item: 0, section: 0))).frame.maxY
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		for delta: CGFloat in [-32, 4, 25, 119] {
			list.setContentOffset(CGPoint(x: 0, y: end + delta - list.adjustedContentInset.top), animated: false)
			list.layoutIfNeeded()
			nav.view.layoutIfNeeded()
			let h = try #require(list.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader).first)
			let rect = h.convert(h.bounds, to: nav.view)
			let top = nav.navigationBar.frame.maxY
			if delta == 4 {
				let cell = try #require(list.cellForItem(at: .init(item: 0, section: 1)))
				let card = try #require(list.layoutAttributesForItem(at: .init(item: 0, section: 0))).frame
				let margin = max(AppSpacing.l, (list.bounds.width - ReadableWidth.feed) / 2)
				for frame in [card, cell.frame] {
					#expect(abs(frame.minX - margin) < 1)
					#expect(abs(list.bounds.width - frame.maxX - margin) < 1)
				}
				#expect(cell.contentView.safeAreaInsets.right == 0)
				#expect(cell.contentView.safeAreaInsets.left == 0)
			}
			let point = CGPoint(x: 35, y: rect.midY)
			let hit = nav.view.hitTest(point, with: nil)?.isDescendant(of: h) == true
			#expect(hit)
			#expect(abs(list.convert(list.bounds, to: nav.view).minY - top) < 1)
			#expect(abs(rect.minY - top - max(0, AppSpacing.xs - delta)) < 1)
			if #available(iOS 26.0, *) { #expect(list.topEdgeEffect.isHidden) }
			// Let the reveal and scroll-edge effects settle before the visual comparison.
			CATransaction.flush()
			try await Task.sleep(for: .milliseconds(450))
			let snap = UIGraphicsImageRenderer(size: CGSize(width: nav.view.bounds.width, height: top + 190), format: format).image {
				_ = $0
				nav.view.drawHierarchy(in: nav.view.bounds, afterScreenUpdates: true)
			}
			Attachment.record(try #require(snap.pngData()), named: "MomentScroll-\(dark ? "dark" : "light")-\(Int(delta)).png")
			let pixels = try #require(snap.cgImage)
			func sample(_ y: CGFloat) throws -> [UInt8] {
				let crop = try #require(pixels.cropping(to: CGRect(x: 6, y: y.rounded(), width: 1, height: 1)))
				var data = [UInt8](repeating: 0, count: 4)
				try data.withUnsafeMutableBytes { bytes in
					let ctx = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
						bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
					ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
				}
				return data
			}
			let bar = try sample(rect.midY)
			let page = try sample(rect.maxY + 12)
			#expect(dark ? page[0] < 60 : page[0] > 220)
			#expect(bar == page)
		}
		nav.popViewController(animated: false)
		try await Task.sleep(for: .milliseconds(350))
		nav.view.layoutIfNeeded()
		#expect(origin.view.safeAreaInsets.right == originalInsets.right)
		#expect(origin.view.safeAreaInsets.left == originalInsets.left)
	}

	@Test("Reading header keeps counts beside the title without crowding sort", arguments: [320, 390])
	func readingHeader(width: Int) throws {
		let header = MomentDetailStickyHeaderView(frame: CGRect(x: 0, y: 0, width: width, height: 54))
		header.overrideUserInterfaceStyle = width == 390 ? .light : .dark
		let format = UIGraphicsImageRendererFormat()
		format.scale = 2
		let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: 162), format: format).pngData { context in
			for section in Section.allCases {
				header.configure(fingerprint: .init(section: section, commentSort: .top, hasCommentSource: true,
					commentTotal: 128, forwardCount: 36, likeCount: 12345, isAccessibilitySize: false),
					horizontalInset: 16, onSelectSection: { _ in }, onSelectCommentSort: { _ in })
				header.layoutIfNeeded()
				header.layer.render(in: context.cgContext)
				context.cgContext.translateBy(x: 0, y: 54)
			}
		}
		Attachment.record(image, named: "MomentTabs-\(width).png")
		func visible(_ view: UIView) -> [UIView] {
			guard !view.isHidden else { return [] }
			return [view] + view.subviews.flatMap { visible($0) }
		}
		let labels = visible(header).compactMap { $0 as? UILabel }
		#expect(labels.contains { $0.text?.contains(FormatUtils.viewCount(12345)) == true })
		for label in labels {
			#expect(header.bounds.insetBy(dx: -1, dy: -1).contains(label.convert(label.bounds, to: header)))
		}
	}

	@Test("Fixed tabs replace stale actions and expose the three sections as an accessibility menu")
	func headerActions() throws {
		let header = MomentDetailStickyHeaderView(companionWidth: 360)
		func descendants(_ view: UIView) -> [UIView] {
			view.subviews + view.subviews.flatMap { descendants($0) }
		}
		var selected: [Section] = []
		func configure(_ section: Section, source: Bool = true, accessible: Bool = false) {
			header.configure(fingerprint: fingerprint(section, source: source, accessible: accessible),
							 horizontalInset: 20, onSelectSection: { selected.append($0) }, onSelectCommentSort: { _ in })
		}
		header.configure(fingerprint: fingerprint(.comments), horizontalInset: 20,
						 onSelectSection: { _ in Issue.record("Used the old callback") }, onSelectCommentSort: { _ in })
		configure(.comments)
		let views = descendants(header)
		let sort = try #require(views.compactMap { $0 as? CommentSortControl }.first)
		#expect(!sort.isHidden)
		let reposts = try #require(views.compactMap { $0 as? UIControl }.first {
			$0.accessibilityLabel == String(localized: "Reposts")
		})
		reposts.sendActions(for: .touchUpInside)
		configure(.forwards)
		reposts.sendActions(for: .touchUpInside)
		#expect(selected == [.forwards])
		#expect(sort.isHidden)
		configure(.comments, source: false)
		#expect(sort.isHidden)
		configure(.likes, accessible: true)
		let menu = try #require(views.compactMap { $0 as? UIButton }.first {
			$0.accessibilityLabel == String(localized: "Moment Interactions")
		})
		#expect(!menu.isHidden)
		#expect(menu.menu?.children.count == 3)
		#expect(header.companionHeight >= 60)
	}

	@Test("Each tab pages its own data; replacement comments refresh their native row callbacks")
	func companionItems() throws {
		let post = try item()
		var pages: [Section] = []
		for section in Section.allCases {
			let config = content(item: post, section: section, page: { pages.append($0) }).companionConfiguration()
			config.onWillDisplayItemAt?(0)
			if section == .likes {
				#expect(config.items.first?.id == AnyHashableSendable("reaction-banner"))
			}
		}
		#expect(pages == Section.allCases)
		let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":777,"oid":123,"mid":8888,"rcount":5,"count":5,"like":10,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"tester","avatar":""},"content":{"message":"hello"}}
		""".utf8))
		let first = content(item: post, comments: [comment]).companionConfiguration()
		let replaced = content(item: post, comments: [comment]).companionConfiguration()
		let row = try #require(first.items.first)
		#expect(row.id == AnyHashableSendable(777))
		#expect(replaced.items.first?.needsUpdate(from: row) == true)
		guard case .row(let makeRow) = row.content else {
			Issue.record("Expected native comment row")
			return
		}
		#expect(makeRow().comment.rpid == 777)
	}

	@Test("Replacing a seed with the same ID detects text, author, same-count media and quoted post changes")
	func cardContent() throws {
		let initial = Input.CardContent(try item())
		let unchanged = Input.CardContent(try item())
		#expect(initial == unchanged)
		for replacement in try [item(text: "new"), item(face: "other"), item(image: "two"), item(quote: "edited")] {
			#expect(replacement.id == "parent")
			#expect(initial != Input.CardContent(replacement))
		}
	}

	@Test func commentAnchorMovesAcrossPinnedAndSplitHeaders() throws {
		let single = MomentDetailCollectionViewController()
		let split = MomentDetailSplitController()
		defer { single.tearDown(); split.tearDown() }
		let comments = try (1...40).map { id in
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"count":0,"like":0,"ctime":1700000000,
			 "member":{"mid":"8888","uname":"tester","avatar":""},"content":{"message":"Comment \(id)"}}
			""".utf8))
		}
		let loaded = content(item: try item(), comments: comments)
		single.view.frame = CGRect(x: 0, y: 0, width: 430, height: 650)
		single.apply(view: loaded, hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		single.view.layoutIfNeeded()
		split.view.frame = CGRect(x: 0, y: 0, width: 1050, height: 700)
		split.apply(loaded, environment: .init(), feedEnvironment: .init())
		split.view.layoutIfNeeded()
		let key = CommentFeedCellKey.item(.init(15))
		single.restoreDetailAnchor(.init(key: key, fraction: 0.25))
		let inline = try #require(single.captureDetailAnchor())
		#expect(inline.key == key)
		split.feed.restoreDetailAnchor(inline)
		#expect(split.feed.captureDetailAnchor()?.key == key)
	}

	@Test("A late article ID refreshes the link even when the displayed article is unchanged")
	func articleTarget() throws {
		func post(_ target: String) throws -> Item {
			try JSONDecoder().decode(Item.self, from: Data("""
			{"id_str":"parent","basic":{"comment_type":12,"comment_id_str":"\(target)"},
			 "modules":{"module_dynamic":{"major":{"article":{"title":"Article"}}}}}
			""".utf8))
		}
		let seed = try post("")
		let fetched = try post("123")
		let corrected = try post("456")
		#expect(seed.articleCvid == nil)
		#expect(fetched.articleCvid == 123)
		#expect(Input.CardContent(seed) != Input.CardContent(fetched))
		#expect(Input.CardContent(fetched) != Input.CardContent(corrected))
	}

	@Test("Item and comment fingerprints are reused until their source revision changes")
	func snapshotCacheReuse() throws {
		let model = MomentDetailViewModel(initialDynamicId: "parent")
		let start = model.itemRevision
		model.item = try item()
		#expect(model.itemRevision != start)
		let cache = MomentDetailSnapshotCache()
		let original = try item()
		let edited = try item(text: "new")
		let first = cache.card(original, revision: model.itemRevision)
		#expect(first.content == Input.CardContent(original))
		let reused = cache.card(try item(text: "ignored"), revision: model.itemRevision)
		#expect(reused.content == first.content)
		model.item = edited
		let rebuilt = cache.card(edited, revision: model.itemRevision)
		#expect(rebuilt.content == Input.CardContent(edited))
		#expect(rebuilt.content != first.content)

		let all = try comments(1...3)
		let commentStart = model.commentsRevision
		model.comments = all
		#expect(model.commentsRevision != commentStart)
		let prints = cache.commentFingerprints(all, unfilteredCount: all.count, revision: model.commentsRevision)
		#expect(prints == all.map { UIKitCommentItemFingerprint($0) })
		let filtered = cache.commentFingerprints(Array(all.prefix(1)), unfilteredCount: all.count,
												 revision: model.commentsRevision)
		#expect(filtered == [UIKitCommentItemFingerprint(all[0])])
		#expect(cache.commentFingerprints(all, unfilteredCount: all.count, revision: model.commentsRevision) == prints)
		model.comments.removeLast()
		let shorter = cache.commentFingerprints(model.comments, unfilteredCount: model.comments.count,
												revision: model.commentsRevision)
		#expect(shorter == model.comments.map { UIKitCommentItemFingerprint($0) })
	}

	@Test func cachedCommentsResumeOnlyAtTheLastCompletePageOfThatList() throws {
		let id = "cursor-test-\(UUID())"
		defer { MomentDetailSeedCache.remove(dynamicId: id) }
		let post = try item()
		let rows = try comments(1...61)
		func store(_ count: Int, lineage: UUID, next: CommentListPage?) {
			MomentDetailSeedCache.store(.init(
				dynamicId: id, item: post, liked: false, likeCount: 0, localForwardDelta: 0,
				isFollowingAuthor: nil, comments: Array(rows.prefix(count)), commentTotal: rows.count,
				commentsClosed: false, commentSort: .top, commentLineage: lineage,
				nextCommentPage: next, fetchedAt: .now
			))
		}
		let first = UUID()
		let second = CommentListPage.wbi(number: 2, offset: "after-pinned-page")
		store(21, lineage: first, next: second)
		store(41, lineage: first, next: .wbi(number: 3, offset: "past-cache-limit"))
		let cached = try #require(MomentDetailSeedCache.snapshot(for: id))
		#expect(cached.comments.count == 21)
		#expect(cached.nextCommentPage == second)
		store(61, lineage: UUID(), next: nil)
		let other = try #require(MomentDetailSeedCache.snapshot(for: id))
		#expect(other.comments.isEmpty && other.nextCommentPage == .first)
	}

	@Test func repeatedDeletionOfTheSameCommentPreservesRemainingTotal() throws {
		let model = MomentDetailViewModel()
		model.comments = try comments(1...3)
		model.commentTotal = 3
		model.removeComment(rpid: 2)
		let revision = model.commentsRevision
		model.removeComment(rpid: 2)
		model.removeComment(rpid: 999)
		#expect(model.commentTotal == 2 && model.commentsRevision == revision)
		#expect(model.comments.map(\.rpid) == [1, 3])
	}

	@Test("Showing the follow button never changes the author row height once its place is reserved")
	func followButtonKeepsAuthorRowHeight() throws {
		let author = try #require(try JSONDecoder().decode(Item.self, from: Data("""
		{"id_str":"parent","modules":{"module_author":{"mid":7,"pub_ts":1700000000,"pub_action":"Posted",
		 "name":"An author with a rather long display name that keeps going"}}}
		""".utf8)).modules?.moduleAuthor)
		let row = UIKitDynamicAuthorRowView()
		row.onToggleFollow = {}
		let typical: [UIContentSizeCategory] = [.small, .large, .extraExtraExtraLarge]
		let accessible: [UIContentSizeCategory] = [.accessibilityMedium, .accessibilityExtraExtraExtraLarge]
		for category in typical + accessible {
			row.traitOverrides.preferredContentSizeCategory = category
			row.updateTraitsIfNeeded()
			for width: CGFloat in [300, 343, 398, 700] {
				func height(_ state: UIKitDynamicAuthorRowView.FollowState?) -> CGFloat {
					row.configure(author: author, contentType: nil, isDetail: true, followState: state)
					return row.systemLayoutSizeFitting(
						CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
						verticalFittingPriority: .fittingSizeLevel
					).height
				}
				let pending = height(.init(isFollowing: false, isPending: true))
				let follow = height(.init(isFollowing: false))
				#expect(pending == follow, "\(category.rawValue) at \(width)")
				if typical.contains(category) {
					// Single-line labels: the button only ever narrows the name, so even late arrival keeps height.
					#expect(height(nil) == follow, "\(category.rawValue) at \(width)")
					#expect(height(.init(isFollowing: true)) == follow, "\(category.rawValue) at \(width)")
				}
			}
		}
		row.configure(author: author, contentType: nil, isDetail: false, followState: nil)
		func descendants(_ view: UIView) -> [UIView] { view.subviews + view.subviews.flatMap { descendants($0) } }
		let button = try #require(descendants(row).compactMap { $0 as? UIButton }.first)
		#expect(button.isHidden)
		row.configure(author: author, contentType: nil, isDetail: true, followState: .init(isFollowing: false, isPending: true))
		#expect(!button.isHidden && button.alpha == 0 && !button.isUserInteractionEnabled)
		row.configure(author: author, contentType: nil, isDetail: true, followState: .init(isFollowing: true))
		#expect(!button.isHidden && button.alpha == 1 && button.isUserInteractionEnabled && button.isEnabled)
	}

	@Test("Comments replacing skeletons keep the measured card and settle in one layout pass")
	func skeletonsResolveWithoutReloadingCard() throws {
		let (window, single, list) = try hostedSingle(height: 900)
		defer { single.tearDown(); window.isHidden = true }
		let post = try item()
		let lineage = UUID()
		single.apply(view: content(item: post, skeletons: 6, lineage: lineage), hostEnvironment: .init(),
					 externalBottomSafeAreaInset: 0)
		single.view.layoutIfNeeded()
		let cardPath = IndexPath(item: 0, section: 0)
		let card = try #require(list.cellForItem(at: cardPath))
		let cardFrame = card.frame
		single.apply(view: content(item: post, comments: try comments(1...8), lineage: lineage),
					 hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		#expect(list.layoutAttributesForItem(at: cardPath)?.frame == cardFrame)
		single.view.layoutIfNeeded()
		#expect(list.cellForItem(at: cardPath) === card)
		#expect(card.frame == cardFrame)
		let frames = visibleFrames(list)
		let rows = frames.filter { $0.key.section == 1 }.sorted { $0.key < $1.key }.map { $0.value }
		#expect(rows.count > 1)
		for (above, below) in zip(rows, rows.dropFirst()) { #expect(below.minY >= above.maxY - 0.5) }
		single.view.setNeedsLayout()
		single.view.layoutIfNeeded()
		list.layoutIfNeeded()
		#expect(visibleFrames(list) == frames)
	}

	@Test("A fetched card that grows keeps the rows below in place after the reader scrolled into it")
	func fetchedCardKeepsRowsBelow() throws {
		let (window, single, list) = try hostedSingle(height: 700)
		defer { single.tearDown(); window.isHidden = true }
		func post(_ text: String) throws -> Item {
			try JSONDecoder().decode(Item.self, from: Data("""
			{"id_str":"parent","modules":{"module_author":{"name":"A","mid":1},"module_dynamic":{"desc":{"text":"\(text)"}}}}
			""".utf8))
		}
		let lineage = UUID()
		let rows = try comments(1...30)
		single.apply(view: content(item: try post("Seed"), comments: rows, lineage: lineage),
					 hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		single.view.layoutIfNeeded()
		let cardPath = IndexPath(item: 0, section: 0)
		let card = try #require(list.layoutAttributesForItem(at: cardPath)?.frame)
		list.setContentOffset(CGPoint(x: 0, y: card.minY + 30 - list.adjustedContentInset.top), animated: false)
		single.view.layoutIfNeeded()
		let target = try #require(list.indexPathsForVisibleItems.filter { $0.section == 1 }.min())
		let before = try #require(list.layoutAttributesForItem(at: target)).frame
		let screenBefore = list.convert(before, to: nil)
		let long = String(repeating: "A fetched body that is much longer than the seed. ", count: 12)
		single.apply(view: content(item: try post(long), comments: rows, lineage: lineage),
					 hostEnvironment: .init(), externalBottomSafeAreaInset: 0)
		single.view.layoutIfNeeded()
		let grown = try #require(list.layoutAttributesForItem(at: cardPath)?.frame)
		#expect(grown.height > card.height + 20)
		let after = try #require(list.layoutAttributesForItem(at: target)).frame
		#expect(abs(list.convert(after, to: nil).minY - screenBefore.minY) <= 0.5)
		let offset = list.contentOffset
		single.view.setNeedsLayout()
		single.view.layoutIfNeeded()
		#expect(list.contentOffset == offset)
	}

	private func hostedSingle(height: CGFloat) throws -> (UIWindow, MomentDetailCollectionViewController, UICollectionView) {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 430, height: height)
		let single = MomentDetailCollectionViewController()
		window.rootViewController = single
		window.isHidden = false
		single.view.layoutIfNeeded()
		let list = try #require(single.view.subviews.compactMap { $0 as? UICollectionView }.first)
		return (window, single, list)
	}

	private func visibleFrames(_ list: UICollectionView) -> [IndexPath: CGRect] {
		Dictionary(uniqueKeysWithValues: list.indexPathsForVisibleItems.compactMap { path in
			list.layoutAttributesForItem(at: path).map { (path, $0.frame) }
		})
	}

	private func comments(_ ids: ClosedRange<Int>) throws -> [CommentResult.CommentItem] {
		try ids.map { id in
			try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
			{"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"count":0,"like":0,"ctime":1700000000,
			 "member":{"mid":"8888","uname":"tester","avatar":""},"content":{"message":"Comment \(id)"}}
			""".utf8))
		}
	}

	private func item(text: String = "hello", face: String = "", image: String = "one", quote: String = "orig") throws -> Item {
		try JSONDecoder().decode(Item.self, from: Data("""
		{"id_str":"parent","modules":{"module_author":{"name":"A","mid":1,"face":"\(face)"},
		 "module_dynamic":{"desc":{"text":"\(text)"},"major":{"draw":{"items":[{"src":"\(image)","width":40,"height":40}]}}}},
		 "orig":{"id_str":"source","modules":{"module_dynamic":{"desc":{"text":"\(quote)"}}}}}
		""".utf8))
	}

	private func fingerprint(_ section: Section, source: Bool = true, accessible: Bool = false) -> Input.HeaderFingerprint {
		.init(section: section, commentSort: .top, hasCommentSource: source, commentTotal: 0,
			  forwardCount: 0, likeCount: 0, isAccessibilitySize: accessible)
	}

	private func content(item: Item?, section: Section = .comments, comments: [CommentResult.CommentItem] = [],
						 skeletons: Int = 0, lineage: UUID = UUID(),
						 page: @escaping (Section) -> Void = { _ in }) -> MomentDetailCollectionView {
		let input = Input(
			dynamicID: "parent", commentContext: .init(author: 1, lineage: lineage,
				source: .init(owner: UUID(), sourceRevision: 1), isReady: true),
			section: section, stateFingerprint: .init(isLoading: item == nil, error: nil),
			cardFingerprint: item.map {
				.init(id: $0.id, content: .init($0), liked: false, likeCount: 0, commentCount: 0, forwardCount: 0,
					  isFollowingAuthor: nil, isFollowPending: false, isTogglingFollow: false, polls: [])
			}, headerFingerprint: fingerprint(section), commentFingerprints: comments.map { .init($0) },
			forwardRows: [], reactionRows: [], footerFingerprint: nil, showsReactionBanner: section == .likes,
			skeletonCount: skeletons, composerClearance: item == nil ? 0 : 72
		)
		let actions = MomentDetailCollectionActions(
			onRefresh: { false }, onLoadMoreComments: { page(.comments) }, onLoadMoreForwards: { page(.forwards) },
			onLoadMoreReactions: { page(.likes) }, onOpenPost: { _ in }, onOpenProfile: { _ in }, onOpenVideo: { _ in },
			onOpenArticle: { _ in }, onOpenLiveRoom: { _ in }, onImageTap: { _ in }, onToggleFollow: {},
			onScrolledPastAuthorChanged: { _ in }, onSelectSection: { _ in }, onSelectCommentSort: { _ in },
			onRetryMoment: {}, onOpenParticipant: { _, _ in }, makeCommentRow: { CommentRowView(comment: $0) },
			makeFooterView: { _ in UIView() }
		)
		return MomentDetailCollectionView(input: input, item: item, comments: comments, liked: false, likeCount: 0,
										  followState: nil, actions: actions)
	}
}

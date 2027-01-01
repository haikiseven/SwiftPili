import Kingfisher
import Observation
import os
import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct VideoDetailColumnTests {
	@Test func coverBadgesShareSizingAndHideEmptyValues() {
		let traits = UITraitCollection(preferredContentSizeCategory: .large)
		let standard = UIKitDurationBadge()
		let hero = UIKitDurationBadge(style: .hero)
		for badge in [standard, hero] {
			badge.configure(duration: 0, traits: traits)
			#expect(badge.isHidden)
			badge.configure(duration: 123, traits: traits)
			#expect(!badge.isHidden)
		}
		let fitting = UIView.layoutFittingCompressedSize
		#expect(hero.systemLayoutSizeFitting(fitting).height > standard.systemLayoutSizeFitting(fitting).height)
		#expect(RatingBadge.text(9.25) == String(format: "%.1f", 9.25))
		#expect(RatingBadge.text(0) == nil)
		#expect(UIKitWatchProgressBar.fraction(.nan) == nil)
		#expect(UIKitWatchProgressBar.fraction(0) == nil)
		#expect(UIKitWatchProgressBar.fraction(1.1) == 1)
		#expect(UIKitWatchProgressBar.spokenProgress(1) == String(localized: "Watched"))
		#expect(UIKitWatchProgressBar.spokenProgress(0.5) != nil)
	}

	@Test func contentButtonRestoresFeedbackAfterReuse() {
		let button = ContentActionButton(type: .custom)
		button.isHighlighted = true
		#expect(abs(button.alpha - ContentActionStyle.pressedAlpha) < 0.0001)
		button.isEnabled = false
		button.isHighlighted = false
		#expect(abs(button.alpha - ContentActionStyle.disabledAlpha) < 0.0001)
		button.reservesEmptySpace = true
		button.isEnabled = true
		#expect(button.alpha == 0)
		button.reservesEmptySpace = false
		#expect(button.alpha == 1)
	}

	@Test func tripleAndRegularPillsHaveMatchingTouchHeights() {
		let regular = DetailActionPillControl(frame: .zero)
		let triple = TripleComboPillControl()
		regular.setHorizontalPill(true)
		triple.setHorizontalPill(true)
		#expect(regular.intrinsicContentSize.height == ContentActionStyle.rowHeight)
		#expect(triple.intrinsicContentSize.height == regular.intrinsicContentSize.height)
		#expect(ContentActionStyle.rowHeight >= 44)
	}


	@Test func contentActionsUseDistinctAvailableSymbols() {
		#expect(ContentActionKind.like.symbol() == "hand.thumbsup")
		#expect(ContentActionKind.share.symbol() == "square.and.arrow.up")
		#expect(ContentActionKind.repost.symbol() == "arrow.2.squarepath")
		let actions = ContentActionKind.allCases
		#expect(Set(actions.map { $0.symbol() }).count == actions.count)
		for action in actions {
			let symbol = action.symbol()
			let active = action.symbol(active: true)
			#expect(UIImage(systemName: symbol) != nil)
			#expect(UIImage(systemName: active) != nil)
			switch action {
			case .share, .repost: #expect(active == symbol)
			case .like, .coin, .favorite: #expect(active == symbol + ".fill")
			}
		}
	}

	@Test func triplePreviewKeepsExistingSelectionsWhenCancelled() {
		let start = TripleComboPreview(coined: false, favorited: false, progress: 0.35)
		let middle = TripleComboPreview(coined: false, favorited: false, progress: 0.65)
		let end = TripleComboPreview(coined: false, favorited: false, progress: 1)
		let cancelled = TripleComboPreview(coined: false, favorited: true, progress: 0)
		#expect(!start.coin && !start.favorite)
		#expect(middle.coin && !middle.favorite)
		#expect(end.coin && end.favorite)
		#expect(!cancelled.coin && cancelled.favorite)
	}

	@Test func statusCornerRemainsClearAcrossFullscreenAndRotation() {
		let bounds = CGRect(x: 0, y: 0, width: 951, height: 669)
		let status = CGRect(x: 867, y: 16, width: 72, height: 108)
		let strip = CGRect(x: 867, y: 0, width: 84, height: 669)
		for (frames, expected) in [([status], 132), ([], 112), ([strip], 112), ([strip, status], 132)] {
			let inset = VideoDetailLayoutMetrics.panelClearance(bounds: bounds, rtl: false,
																 trailingBar: true, regions: frames)
			#expect(inset == CGFloat(expected))
		}
		#expect(VideoDetailLayoutMetrics.panelClearance(bounds: bounds, rtl: true,
													   trailingBar: false, regions: [status]) == 0)
		#expect(VideoDetailLayoutMetrics.panelClearance(bounds: bounds, rtl: true,
													   trailingBar: true, regions: [status.offsetBy(dx: -855, dy: 0)]) == 132)
		#expect(VideoDetailLayoutMetrics.panelClearance(bounds: bounds, rtl: false,
													   trailingBar: false, regions: [.zero]) == 0)
	}


	@Test func foldingStageUsesFullWidthWithoutChangingTabletGeometry() throws {
		let size = CGSize(width: 951, height: 669)
		let safe = UIEdgeInsets(top: 0, left: 0, bottom: 24, right: 84)
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, folding: true)
		#expect(canvas.leading == 0 && canvas.trailing == 0 && canvas.bottom == 24)
		#expect(VideoDetailLayoutMetrics.Canvas(safeArea: safe).trailing == 84)
		let flat = DetailStageLayout.geometry(for: .stage, containerSize: size, folding: true)
		#expect(flat.playerOriginX == 12 && flat.playerSize.width == 611)
		#expect(flat.columnWidth + flat.panelWidth + 36 == size.width)
		let tablet = DetailStageLayout.geometry(for: .stage, containerSize: size)
		#expect(tablet.playerOriginX == 24 && tablet.columnWidth == 543)
		let hero = DetailStageLayout.geometry(for: .hero, containerSize: size, folding: true)
		#expect(hero.playerOriginX + hero.playerSize.width / 2 == size.width / 2)
	}

	@Test func foldingPanesRespectCreaseAcrossRotations() throws {
		let landscape = CGRect(x: 0, y: 0, width: 951, height: 669)
		let portrait = CGRect(x: 0, y: 0, width: 669, height: 951)
		let book = CGRect(x: 454, y: 0, width: 43, height: 669)
		let hover = CGRect(x: 0, y: 454, width: 669, height: 43)
		for rtl in [false, true] {
			for region in [book, nil, hover, nil, book] {
				let bounds = region == hover ? portrait : landscape
				let safe = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 84)
				let stage = VideoDetailLayoutMetrics.dividedStage(bounds: bounds, safeArea: safe,
					division: region, regularWidth: true, rtl: rtl, folding: true)
				let split = VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe, division: region)
				#expect((stage != nil) == (region == book))
				#expect((split != nil) == (region == hover))
				if let stage {
					#expect(stage.columnOriginX + stage.columnWidth <= book.minX)
					#expect(landscape.width - 12 - stage.panelWidth >= book.maxX)
				}
				if let split {
					#expect(split.playerHeight == hover.minY)
					#expect(split.contentStartOffset == hover.maxY)
				}
			}
		}
	}

	@Test func embeddedCommentPanelConsumesHorizontalSafeAreaOnce() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		let navigation = CommentReplyNavigationController()
		host.addChild(navigation)
		host.view.addSubview(navigation.view)
		navigation.didMove(toParent: host)
		let page = CommentFeedPageController()
		navigation.usesPanelWidth = true
		defer { page.tearDown(); window.isHidden = true }
		let header = CommentSheetListHeader(total: 1, sortSelection: .latest,
											anchors: CommentZoomAnchors(), onSelectSort: { _ in }, onClose: {})
		let item = UIKitCommentFeedItem(id: 1, fingerprint: 1, nativeView: { UILabel() })
		page.apply(config: .init(items: [item]), environment: .init(), header: .sheet(header),
				   locating: false, bottomInset: 0)
		navigation.setViewControllers([page], animated: false)
		window.isHidden = false
		window.layoutIfNeeded()
		let safe = host.view.safeAreaLayoutGuide.layoutFrame
		let width = min(safe.width, 337)
		let list = page.feed.collectionView
		for x in [safe.minX, safe.maxX - width] {
			navigation.view.frame = CGRect(x: x, y: safe.minY, width: width, height: safe.height)
			navigation.view.layoutIfNeeded()
			page.view.layoutIfNeeded()
			list.layoutIfNeeded()
			#expect(page.header?.frame.width == width)
			#expect(list.safeAreaInsets.left == 0)
			#expect(list.safeAreaInsets.right == 0)
			let cell = try #require(list.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
			#expect(abs(cell.frame.width - page.feed.measuredColumnWidth(for: width, safeAreaInsets: .zero)) < 0.5)
		}
	}

	@Test func pinnedCommentRetainsActionHeightWhenTheSystemBarMovesOverItsTrailingEdge() async throws {
		let scene = try await activeMessageTestScene()
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		host.traitOverrides.horizontalSizeClass = .regular
		host.traitOverrides.verticalSizeClass = .regular
		host.traitOverrides.preferredContentSizeCategory = .large
		let data = Data("""
		{"rpid":112233,"oid":5,"type":1,"mid":17,"rcount":1,"like":248,"member":{"mid":"17","uname":"Author","avatar":""},
		 "content":{"message":"这是一段用于在横屏评论区测试自动换行和图标位置的置顶文字。切换屏幕和播放器布局后，点赞和回复依然应该可见。"},
		 "replies":[{"rpid":223344,"oid":5,"type":1,"mid":21,"member":{"mid":"21","uname":"UP","avatar":""},
		 "content":{"message":"谢谢提醒，确认信息很重要。"}}]}
		""".utf8)
		var comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
		comment.isPinned = true
		let row = NativeCommentRow(configuration: .init(
			row: .init(comment: comment, upMid: 21, bypassContentFilter: true, onReply: { _ in }, onViewThread: { _ in }),
			openURL: { _ in }, openProfile: { _ in }
		))
		host.view.addSubview(row)
		window.layoutIfNeeded()
		let width = min(272, host.view.bounds.width - 112)
		let size = row.fittedSize(for: width)
		let x = host.view.bounds.maxX - width - 28
		row.frame = CGRect(origin: CGPoint(x: x, y: 90), size: size)
		func controls(_ view: UIView) -> [UIControl] {
			view.subviews.flatMap { child -> [UIControl] in
				if let button = child as? UIControl { return [button] }
				return controls(child)
			}
		}
		let like = try #require(controls(row).first { $0.accessibilityValue == "248" })
		let reply = try #require(controls(row).first { $0.accessibilityLabel == String(localized: "Reply") })
		for inset: CGFloat in [0, 84, 0] {
			host.additionalSafeAreaInsets.right = inset - window.safeAreaInsets.right
			window.layoutIfNeeded()
			row.layoutIfNeeded()
			#expect(abs(row.safeAreaInsets.right - max(0, inset - 28)) < 1)
			for button in [like, reply] {
				#expect(button.bounds.height >= 20)
				#expect(row.bounds.contains(button.convert(button.bounds, to: row)))
			}
		}
	}

	@Test func panelWidthOverrideDoesNotLeakIntoStandaloneComments() throws {
		let feed = UIKitCommentFeedViewController()
		feed.loadViewIfNeeded()
		let list = feed.collectionView
		let layout = try #require(list.collectionViewLayout as? UICollectionViewCompositionalLayout)
		for embedded in [true, true, false, true, false] {
			feed.setPanelWidthOverride(embedded)
			let expected: UIContentInsetsReference = embedded ? .none : .safeArea
			#expect(layout.configuration.contentInsetsReference == expected)
			#expect(list.collectionViewLayout === layout)
		}
	}

	@Test func foldingAnIdleCommentColumnKeepsTheDrawerClosed() {
		let route = VideoRouteLifecycle(viewModel: VideoDetailViewModel())
		route.prepareCommentTransfer(toWide: true, stageVisible: true)
		route.prepareCommentTransfer(toWide: false, stageVisible: false)
		#expect(!route.commentPresentation.isPresented)
	}

	@Test func movingCommentsBetweenHostsKeepsSessionAndReadingPosition() throws {
		let model = VideoDetailViewModel()
		let lineage = UUID()
		model.commentListReceipt = .init(source: .init(videoID: .aid(1), aid: 1, generation: 1),
										 sort: .top, lineage: lineage)
		let route = VideoRouteLifecycle(viewModel: model)
		let session = route.playbackSession
		let target = route.viewportTarget
		route.prepareCommentTransfer(toWide: true, stageVisible: true)
		let feed = UIKitCommentFeedViewController()
		feed.view.frame = CGRect(x: 0, y: 0, width: 360, height: 300)
		feed.view.layoutIfNeeded()
		let items = (1...50).map { id in
			UIKitCommentFeedItem(id: id, fingerprint: id, nativeView: {
				let label = UILabel()
				label.text = "Comment \(id)"
				return label
			})
		}
		feed.apply(config: .init(items: items), environment: .init(), externalBottomSafeAreaInset: 0)
		let list = feed.collectionView
		list.layoutIfNeeded()
		list.contentOffset.y = 480
		list.layoutIfNeeded()
		let first = try #require(list.indexPathsForVisibleItems.min())
		let expected = try #require(feed.dataSource?.itemIdentifier(for: first))
		route.commentReadingPosition.bind(feed, lineage: lineage, wide: true)
		// The active fold forced Stage, while the user's saved presentation is Hero.
		route.prepareCommentTransfer(toWide: false, stageVisible: false)
		#expect(route.commentPresentation.isPresented)
		let anchor = try #require(route.commentReadingPosition.restoredID(lineage: lineage))
		#expect(expected == .item(anchor))
		#expect(route.commentReadingPosition.restoredID(lineage: UUID()) == nil)
		#expect(route.playbackSession === session)
		#expect(route.viewportTarget === target)
	}

	@Test func dividedDetailPreservesHeroAndStageTransitions() throws {
		let bounds = CGRect(x: 0, y: 0, width: 950, height: 669)
		let safe = UIEdgeInsets(top: 48, left: 12, bottom: 20, right: 42)
		for rtl in [false, true] {
			let controller = DetailStageController(initialPresentation: .hero)
			let folded = try #require(VideoDetailLayoutMetrics.DividedViewport(
				bounds: bounds, safeArea: safe, division: CGRect(x: 460, y: 0, width: 30, height: 669),
				regularWidth: true, rtl: rtl
			))
			#expect(folded.geometry.playerOriginX + folded.geometry.playerSize.width <= 450)
			#expect(folded.geometry.columnOriginX + folded.geometry.columnWidth == 450)
			#expect(VideoDetailLayoutMetrics.DividedViewport(
				bounds: bounds, safeArea: safe, division: nil, regularWidth: true, rtl: rtl
			) == nil)
			let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, rtl: rtl)
			let hero = canvas.geometry(for: controller, width: bounds.width, height: bounds.height)
			#expect(hero.columnOriginX == (rtl ? 42 : 12))
			#expect(hero.columnWidth == bounds.inset(by: safe).width)
			controller.heroBarHeight = 180
			let measured = canvas.geometry(for: controller, width: bounds.width, height: bounds.height)
			#expect(measured.playerSize.height < hero.playerSize.height)
			controller.handleScroll(offset: 60, isWideLayout: true, motion: .current)
			let stage = canvas.geometry(for: controller, width: bounds.width, height: bounds.height)
			#expect(stage.columnWidth > folded.geometry.columnWidth)
			#expect(stage.panelWidth == DetailStageLayout.panelMinimumWidth)
		}
	}

	@Test func expandedSingleVideoKeepsControlsWhileMovingThroughHover() throws {
		let route = VideoRouteLifecycle(viewModel: VideoDetailViewModel())
		let detail = VideoDetailView(motion: .current, target: .init(videoID: .aid(1)), lifecycle: route,
									 routePosition: nil, coordinator: AppCoordinator(), environment: .init())
		let bounds = CGRect(x: 0, y: 0, width: 600, height: 852)
		let safe = UIEdgeInsets(top: 72, left: 0, bottom: 30, right: 0)
		let fold = CGRect(x: 0, y: 416, width: 600, height: 20)
		route.containerMetrics = .init(initialBounds: bounds)
		route.canvas = .init(safeArea: safe)
		route.stageController.transition(to: .hero, isWideLayout: true, motion: .current)
		let session = route.playbackSession
		let saved = route.stageController.presentation
		for region: CGRect? in [nil, fold, nil] {
			route.hoverSplit = .init(bounds: bounds, safeArea: safe, division: region)
			route.prepareCommentTransfer(toWide: detail.isWideLayout, stageVisible: detail.stagePresentation == .stage)
			if let region {
				route.commentPresentation.isPresented = true
				#expect(!detail.isWideLayout)
				#expect(detail.compactCommentsOverlayConfiguration.topInset + safe.top == region.maxY)
			} else {
				#expect(!detail.isWideLayout)
				#expect(detail.stagePresentation == saved)
				#expect(detail.containerWidth == bounds.width)
			}
			#expect(route.playbackSession === session)
			#expect(route.stageController.presentation == saved)
		}
	}

	@Test func horizontalPlayerUsesLocalSafeArea() throws {
		let bounds = CGRect(x: 12, y: 50, width: 660, height: 950)
		let safe = UIEdgeInsets(top: 30, left: 12, bottom: 20, right: 42)
		let gap = CGRect(x: 12, y: 500, width: 660, height: 24)
		let hover = try #require(VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe, division: gap))
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe)
		#expect(bounds.minY + canvas.top + hover.playerHeight == gap.minY)
		#expect(bounds.minY + canvas.top + hover.contentStartOffset == gap.maxY)
		#expect(hover.playerHeight == 420)
		#expect(hover.contentStartOffset == 444)
		#expect(VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe, division: nil) == nil)
		#expect(VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe,
													 division: gap.offsetBy(dx: 0, dy: 300)) == nil)
	}

	@Test func narrowPaneKeepsVideoAndMetadataOnTheLargerSide() throws {
		let bounds = CGRect(x: 0, y: 0, width: 760, height: 640)
		let safe = UIEdgeInsets(top: 22, left: 20, bottom: 18, right: 40)
		for regular in [true, false] {
			for rtl in [true, false] {
				for x: CGFloat in [160, 530] {
					let fold = CGRect(x: x, y: 0, width: 20, height: 640)
					let pane = try #require(VideoDetailLayoutMetrics.singlePane(
						bounds: bounds, safeArea: safe, division: fold, regular: regular, rtl: rtl))
					#expect(pane.maxX <= fold.minX || pane.minX >= fold.maxX)
					#expect(pane.minX == (x == 160 ? 180 : 20))
					#expect(pane.maxX == (x == 160 ? 720 : 530))
					let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, rtl: rtl, singlePane: pane)
					let offline = OfflinePlayerLayout(containerSize: bounds.size, isSplit: false,
						isPortraitContent: false, isCondensed: false, videoAspectRatio: nil,
						topSafeArea: safe.top, immersiveSize: bounds.size, canvas: canvas)
					#expect(!offline.isImmersive && pane.contains(offline.playerFrame))
					#expect(pane.contains(offline.metadataFrame(in: bounds, rightToLeft: rtl)))
				}
			}
		}
		#expect(VideoDetailLayoutMetrics.singlePane(bounds: bounds, safeArea: safe,
			division: nil, regular: true, rtl: false) == nil)
	}

	@Test func activeFoldAccommodatesSideControlsWithoutShrinkingFlatPanels() throws {
		let bounds = CGRect(x: 0, y: 0, width: 951, height: 669)
		let gap = CGRect(x: 455.5, y: 0, width: 40, height: 669)
		let controller = DetailStageController(initialPresentation: .stage)
		for rtl in [false, true] {
			let safe = UIEdgeInsets(top: 24, left: rtl ? 96 : 0, bottom: 20, right: rtl ? 0 : 96)
			let split = try #require(VideoDetailLayoutMetrics.dividedStage(
				bounds: bounds, safeArea: safe, division: gap, regularWidth: true, rtl: rtl
			))
			#expect(split.panelWidth == 325)
			#expect(split.columnOriginX + split.columnWidth < gap.minX)
			let flat = VideoDetailLayoutMetrics.Canvas(safeArea: safe, rtl: rtl)
				.geometry(for: controller, width: bounds.width, height: bounds.height)
			#expect(flat.panelWidth == DetailStageLayout.panelMinimumWidth)
		}
	}

	@Test func dividedStageRespectsAsymmetricSafeAreaAndReadingDirection() throws {
		let bounds = CGRect(x: 0, y: 0, width: 950, height: 669)
		let safe = UIEdgeInsets(top: 48, left: 12, bottom: 20, right: 42)
		let division = CGRect(x: 460, y: 0, width: 30, height: 669)
		for rtl in [false, true] {
			let stage = try #require(VideoDetailLayoutMetrics.dividedStage(
				bounds: bounds, safeArea: safe, division: division, regularWidth: true, rtl: rtl
			))
			#expect(stage.columnOriginX == (rtl ? 66 : 36))
			#expect(stage.columnOriginX + stage.columnWidth == 450)
			#expect(stage.playerOriginX + stage.playerSize.width <= 450)
			#expect(stage.panelWidth == (rtl ? 414 : 384))
		}
		#expect(VideoDetailLayoutMetrics.dividedStage(
			bounds: bounds, safeArea: safe, division: division, regularWidth: false, rtl: false
		) == nil)
		#expect(VideoDetailLayoutMetrics.dividedStage(
			bounds: bounds, safeArea: safe, division: nil, regularWidth: true, rtl: false
		) == nil)
		#expect(VideoDetailLayoutMetrics.dividedStage(
			bounds: CGRect(x: 0, y: 0, width: 720, height: 640), safeArea: safe,
			division: division, regularWidth: true, rtl: false
		) == nil)
	}

	@Test func immersiveStageClipsNeighboursWithoutMovingViewport() throws {
		let stage = VideoDetailStageController()
		let root = try #require(stage.view)
		let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		root.frame = frame
		stage.updateNeighbours([.init(offset: 844, size: frame.size, budget: frame.size, url: "",
									  metadata: .init(title: "", owner: "", avatar: "", showsDock: true))], scale: 2)
		let cover = try #require(root.subviews.compactMap { $0 as? PortraitPagerCoverView }.first)
		stage.positionPages(offset: -100, immersive: true)
		root.layoutIfNeeded()
		#expect(root.frame == frame && root.clipsToBounds)
		#expect(cover.frame.minY - root.bounds.minY == 744)
		stage.positionPages(offset: 0, immersive: false)
		#expect(!root.clipsToBounds && root.bounds.origin == .zero)
		stage.detach()
		#expect(cover.superview == nil)
	}

	@Test func hostedStageRoutesOnlyNavigationButtonsAndDetaches() throws {
		let stage = VideoDetailStageController()
		let target = PlayerViewportTarget()
		let input = PlayerDetailInlineNavigationOverlay(
			player: .shared, isActiveRoute: true, hasInlineExitChrome: { false },
			actions: .init(onBack: {}, onHome: {}, onDownload: nil, onReport: nil)
		)
		let root = try #require(stage.view)
		root.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
		root.semanticContentAttribute = .forceLeftToRight
		stage.update(target: target, mode: .hosted, navigation: input, radius: 0, duration: 0)
		root.layoutIfNeeded()
		let navigation = try #require(root.subviews.last as? PlayerDetailNavigationView)
		#expect(navigation.frame.origin == .zero)
		#expect(navigation.bounds.height == navigation.measuredSize(proposedWidth: 320).height)
		let button = CGPoint(x: 34, y: 30)
		#expect(root.hitTest(button, with: nil) != nil)
		#expect(root.hitTest(CGPoint(x: 160, y: 30), with: nil) == nil)
		#expect(root.hitTest(CGPoint(x: 160, y: 140), with: nil) == nil)

		stage.update(target: target, mode: .hosted, navigation: nil, radius: 0, duration: 0)
		#expect(navigation.isHidden && navigation.accessibilityElementsHidden)
		#expect(root.hitTest(button, with: nil) == nil)
		stage.update(target: target, mode: .hosted, navigation: input, radius: 0, duration: 0)
		#expect(root.subviews.last === navigation)
		#expect(!navigation.isHidden)
		stage.detach()
		#expect(navigation.isHidden && navigation.accessibilityElementsHidden)
	}

	@Test func surfaceFadesOnlyForActivationOrStillPresence() {
		typealias Mode = VideoDetailSurfaceView.Mode
		let cover = Mode.cover("first")
		let still = Mode.still(UIImage())
		#expect(!cover.fades(to: .cover("refreshed")))
		#expect(!Mode.cover(nil).fades(to: cover))
		#expect(!still.fades(to: .still(UIImage())))
		#expect(!Mode.hosted.fades(to: .live))
		#expect(cover.fades(to: still))
		#expect(still.fades(to: cover))
		#expect(Mode.live.fades(to: cover))
		#expect(still.fades(to: .hosted))
	}

	@Test func compactViewportAcceptsRotationBeforeWindowCatchesUp() {
		let portrait = CGSize(width: 320, height: 568)
		let landscape = CGSize(width: 568, height: 320)
		#expect(VideoDetailViewportView.acceptedSize(landscape, window: portrait) == landscape)
		#expect(VideoDetailViewportView.acceptedSize(portrait, window: landscape) == portrait)
		#expect(VideoDetailViewportView.acceptedSize(portrait, window: portrait) == portrait)
		#expect(VideoDetailViewportView.acceptedSize(CGSize(width: 320, height: 320), window: portrait) == nil)
		#expect(VideoDetailViewportView.acceptedSize(.zero, window: landscape) == nil)
	}

	@Test func playlistIgnoresCompactCommentChangesAfterWideRebind() async {
		let comments = CommentZoomPresentation()
		let view = VideoDetailPlaylistView(frame: .zero)
		var delivered: [Bool] = []
		view.observeComments(comments, isPlaying: { false }) { _, value, _ in delivered.append(value) }
		comments.isPresented = true
		view.observeComments(nil, isPlaying: { false }) { _, value, _ in delivered.append(value) }
		await Task.yield()
		#expect(delivered == [false, false])
		view.observeComments(comments, isPlaying: { false }) { _, value, _ in delivered.append(value) }
		#expect(delivered.last == true)
		comments.isPresented = false
		view.reset()
		await Task.yield()
		#expect(delivered == [false, false, true])
	}

	@Test func inlineSurfaceReleasesStillAndDoesNotInterceptPlayback() throws {
		let surface = VideoDetailSurfaceView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
		let artwork = try #require(surface.subviews.first)
		surface.apply(.still(UIImage()), radius: 12, duration: 0)
		#expect(artwork.alpha == 1)
		#expect(surface.layer.cornerRadius == 12)
		surface.apply(.live, radius: 0, duration: 0)
		#expect(artwork.alpha == 0)
		#expect(!surface.isUserInteractionEnabled)
		surface.apply(.hosted, radius: 0, duration: 0)
		#expect(artwork.alpha == 1)
		surface.reset()
		#expect(surface.mode == nil)
		#expect(artwork.alpha == 0)
	}

	@Test func viewportCoalescesLayoutAndCancelsDetachedDelivery() async {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		let viewport = VideoDetailViewportView(frame: window.bounds)
		var sizes: [CGSize] = []
		viewport.report = { sizes.append($0) }
		window.addSubview(viewport)
		viewport.layoutIfNeeded()
		viewport.frame.size.height = 800
		viewport.setNeedsLayout()
		viewport.layoutIfNeeded()
		for _ in 0..<20 where sizes.isEmpty { await Task.yield() }
		#expect(sizes == [viewport.bounds.size])
		viewport.setNeedsLayout()
		viewport.layoutIfNeeded()
		await Task.yield()
		viewport.frame.size.height = 760
		viewport.setNeedsLayout()
		viewport.layoutIfNeeded()
		viewport.removeFromSuperview()
		await Task.yield()
		#expect(sizes.count == 1)
	}

	@Test func commentNavigationSurvivesConsumptionButCancelsOnDeparture() async {
		let controller = VideoDetailErrorController()
		var delivered: [Int] = []
		controller.updateNavigation(sequence: 1, active: true) { delivered.append(1) }
		controller.updateNavigation(sequence: 1, active: true) { delivered.append(2) }
		controller.updateNavigation(sequence: nil, active: true) { delivered.append(3) }
		await controller.navigationTask?.value
		#expect(delivered == [1])

		controller.updateNavigation(sequence: 2, active: true) { delivered.append(4) }
		let queued = controller.navigationTask
		controller.detachPage()
		await queued?.value
		#expect(queued?.isCancelled == true)
		#expect(delivered == [1])
	}

	@Test func playbackSyncTracksExitResumeAndMediaChanges() {
		typealias State = VideoDetailErrorController.PlaybackState
		let initial = State()
		let fullscreen = State(fullscreen: true)
		#expect(!fullscreen.needsLiveSync(from: initial))
		#expect(initial.needsLiveSync(from: fullscreen))
		#expect(State(sceneActive: true).needsLiveSync(from: initial))
		#expect(State(aid: 7).needsLiveSync(from: initial))
		#expect(State(cid: 8).needsLiveSync(from: initial))
		#expect(!State(rendered: true, related: ["BV1"]).needsLiveSync(from: initial))
	}

	@Test func routeActivationDeduplicatesAndCancelsOnDeparture() async {
		let controller = VideoDetailErrorController()
		var edges: [Bool] = []
		var activations = 0
		func update(_ active: Bool) {
			controller.updateRoute(active: active, changed: { _, next in edges.append(next) },
								   activate: { activations += 1 }, settle: {
									   try? await Task.sleep(for: .seconds(30))
								   })
		}
		update(true)
		update(true)
		await controller.activationTask?.value
		let transition = controller.transitionTask
		update(false)
		await transition?.value
		await controller.activationTask?.value
		#expect(edges == [true, false])
		#expect(activations == 1)
		#expect(transition?.isCancelled == true)
		#expect(controller.transitionTask == nil)

		update(true)
		let queued = controller.activationTask
		controller.detachPage()
		await queued?.value
		#expect(queued?.isCancelled == true)
		#expect(activations == 1)
		#expect(edges == [true, false])
	}

	@Test func detailErrorRetiresOnSourceChangeWithoutReplayingOldToast() {
		let controller = VideoDetailErrorController()
		let model = VideoDetailViewModel()
		var source = 1
		func update() {
			controller.update(model: model, toast: model.toast, active: true,
							  isCurrent: { [expected = source] in source == expected })
		}
		model.toast = ToastMessage(text: "Failure", style: .error)
		update()
		let first = controller.pending
		#expect(first != nil)
		source = 2
		update()
		#expect(first?.isCancelled == true)
		#expect(controller.pending == nil)
		model.toast = ToastMessage(text: "New", style: .success)
		update()
		#expect(controller.pending == nil)
		#expect(model.toast?.text == "New")
	}

	private func creator(_ presentation: DetailStagePresentation?, comments: Int? = 20, width: CGFloat = 768) -> UIKitVideoCreatorActionsCell.Model {
		let title = UIKitVideoTitleStatsCell.Model(title: "A long video title", canExpand: true, isExpanded: false,
			playsText: "100", danmakuText: "50", onlineText: nil, timeAgoText: "Today", aiSummarySectionCount: nil,
			horizontalInset: 24, showsTitle: false)
		return .init(videoKey: "video", ownerMid: 10, ownerName: "Example", ownerAvatarURL: "", isFollowing: false,
					 isFollowMutating: false, likeCount: 12345, coinCount: 3, favoriteCount: 89, shareCount: 0,
					 isLiked: true, isCoined: false, isFavorited: false, hasShared: false, isInWatchLater: false,
					 compactActions: presentation == nil, horizontalInset: presentation == .stage ? 4 : 16,
					 presentation: presentation, singleRow: presentation != nil && UIKitVideoCreatorActionsCell.fitsSingleRow(
						width: width, inset: presentation == .stage ? 4 : 16, hero: presentation == .hero),
					 heroTitle: presentation == .hero ? title : nil,
					 commentCount: presentation == .hero ? comments : nil)
	}

	private func button(_ id: String, in view: UIView) -> UIButton? {
		if view.accessibilityIdentifier == id { return view as? UIButton }
		for child in view.subviews {
			if let match = button(id, in: child) { return match }
		}
		return nil
	}

	@Test func stableIDsDoNotMaskChangedNamesOrTagDestinations() throws {
		func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
		let creators = UIKitVideoJointCreatorsCell(frame: .zero)
		for name in ["Original", "Updated"] {
			let member = VideoInfo.StaffMember(mid: 7, title: "Editor", name: name, face: "")
			creators.configure(staff: [member], horizontalInset: 16, onOpenUser: { _ in })
			#expect(descendants(creators).contains { $0.accessibilityLabel == "\(name), Editor" })
		}
		let description = UIKitVideoDescriptionCell(frame: CGRect(x: 0, y: 0, width: 390, height: 100))
		var jumps: [String] = []
		for path in ["first", "second"] {
			let tag = VideoTag(tagId: 7, tagName: "Tag", tagType: nil, musicId: nil, jumpUrl: path)
			description.configure(desc: "", descLinks: [:], musicTags: [], normalTags: [tag], horizontalInset: 16,
								  onToggleCollapse: {}, onOpenURL: { _ in }, onSelectMusic: { _ in },
								  onSelectTag: { jumps.append($0.jumpUrl ?? "") })
			let tagButton = try #require(descendants(description).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Tag" })
			tagButton.sendActions(for: .touchUpInside)
		}
		#expect(jumps == ["first", "second"])
	}

	@Test func disappearingItemsReturnARegisteredCellAcrossReloads() throws {
		final class Source: NSObject, UICollectionViewDataSource {
			func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 1 }
			func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
				collectionView.dequeueUnavailableCell(at: indexPath)
			}
		}
		let source = Source()
		for width in [320, 768] {
			let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: CGFloat(width), height: 120),
										collectionViewLayout: UICollectionViewFlowLayout())
			list.registerUnavailableCell()
			list.dataSource = source
			for _ in 0..<2 {
				list.reloadData()
				list.layoutIfNeeded()
				let cell = try #require(list.cellForItem(at: IndexPath(item: 0, section: 0)))
				#expect(cell.reuseIdentifier != nil && !cell.isUserInteractionEnabled)
				#expect(cell.accessibilityElementsHidden)
			}
		}
	}

	@Test func episodeEntryResizesAndClearsCallbacks() throws {
		let episode = VideoEpisodeCardCell.Model(iconName: "list.number", sectionTitle: "分P",
			progressBadge: "P100/180", durationText: nil, currentItemTitle: String(repeating: "长标题", count: 20),
			horizontalInset: 16)
		var taps = 0
		let row = VideoEpisodeCardCell(frame: .zero)
		row.configure(model: episode) { taps += 1 }
		for category: UIContentSizeCategory in [.large, .accessibilityExtraLarge] {
			row.traitOverrides.preferredContentSizeCategory = category
			row.updateTraitsIfNeeded()
			let size = row.contentView.systemLayoutSizeFitting(CGSize(width: 320, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
			#expect(size.height >= 44)
			row.frame.size = size
			row.layoutIfNeeded()
			let open = try #require(row.contentView.subviews.compactMap { $0 as? UIButton }.first)
			#expect(open.frame.width == 288)
			open.sendActions(for: .touchUpInside)
		}
		let open = try #require(row.contentView.subviews.compactMap { $0 as? UIButton }.first)
		#expect(open.layer.cornerRadius == AppRadius.featuredCard && open.layer.borderWidth > 0)
		row.prepareForReuse()
		open.sendActions(for: .touchUpInside)
		#expect(taps == 2)
		row.configure(model: .init(iconName: "rectangle.stack.fill", sectionTitle: "合集",
			progressBadge: "2/12", durationText: "03:24", currentItemTitle: "第二集", horizontalInset: 16)) {
			taps += 1
		}
		#expect(open.accessibilityLabel == "合集, 2/12, 第二集, 03:24")
		open.sendActions(for: .touchUpInside)
		#expect(taps == 3)
	}

	@Test func heroReconfiguresAndClearsCallbacks() throws {
		let cell = UIKitVideoCreatorActionsCell(frame: CGRect(x: 0, y: 0, width: 900, height: 116))
		var actions: [String] = []
		cell.onComments = { actions.append("comments") }
		cell.onToggleTitle = { actions.append("title") }
		func render(_ presentation: DetailStagePresentation?, comments: Int? = 20) {
			cell.configure(model: creator(presentation, comments: comments), onOpenUser: {}, onToggleFollow: {},
						   onToggleLike: {}, onTripleCombo: {}, onTapCoin: {}, onTapFavorite: {}, onTapShare: {},
						   onToggleWatchLater: {})
			cell.layoutIfNeeded()
		}
		render(.hero)
		let title = try #require(button("videoDetail.heroTitle", in: cell))
		let comments = try #require(button("videoDetail.comments", in: cell))
		#expect(!title.isHidden && !comments.isHidden)
		#expect(comments.accessibilityValue == "20")
		title.sendActions(for: .touchUpInside)
		comments.sendActions(for: .touchUpInside)
		render(.hero, comments: nil)
		#expect(comments.isHidden)
		render(.stage)
		#expect(title.isHidden && comments.isHidden)
		render(nil)
		#expect(title.isHidden && comments.isHidden)
		cell.prepareForReuse()
		comments.sendActions(for: .touchUpInside)
		title.sendActions(for: .touchUpInside)
		#expect(actions == ["title", "comments"])
	}

	@Test func authorAndActionsAdaptToColumnWidth() throws {
		let cell = UIKitVideoCreatorActionsCell(frame: .zero)
		let variants: [(CGFloat, DetailStagePresentation?, Bool)] = [
			(1000, .hero, true),
			(744, .stage, true),
			(650, .hero, true),
			(500, .stage, false),
			(375, nil, false),
		]
		for (width, mode, expectSingleRow) in variants {
			cell.frame = CGRect(x: 0, y: 0, width: width, height: 120)
			cell.configure(model: creator(mode, width: width), onOpenUser: {}, onToggleFollow: {}, onToggleLike: {},
						   onTripleCombo: {}, onTapCoin: {}, onTapFavorite: {}, onTapShare: {}, onToggleWatchLater: {})
			let size = cell.contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
			cell.frame.size = size
			cell.layoutIfNeeded()
			let share = try #require(button("videoDetail.share", in: cell))
			let coin = cell.coinAnchorView
			func author(_ root: UIView) -> UILabel? {
				if root.accessibilityIdentifier == "videoDetail.authorName" { return root as? UILabel }
				for child in root.subviews { if let match = author(child) { return match } }
				return nil
			}
			let name = try #require(author(cell))
			#expect(name.bounds.width >= 60)
			let coinRect = coin.convert(coin.bounds, to: cell)
			let nameRect = name.convert(name.bounds, to: cell)
			if expectSingleRow {
				#expect(abs(coinRect.midY - nameRect.midY) < 12)
				#expect(coinRect.minX >= nameRect.maxX)
			} else {
				#expect(coinRect.minY >= nameRect.maxY)
			}
			#expect(share.bounds.width >= 44 && coin.bounds.width >= 44)
			#expect(!share.frame.intersects(coin.frame))
			#expect(size.height >= (mode == .stage && expectSingleRow ? 44 : 90))
		}

		// Accessibility text sizes always fall back to stacked rows even on wide iPads.
		#expect(!UIKitVideoCreatorActionsCell.fitsSingleRow(
			width: 1000, inset: 24, hero: true, accessibilityCategory: true
		))

		// Wide single-row preserves longer UP names, aligns Hero comments with sibling pills,
		// and renders Dislike as icon-only to save horizontal width.
		func findLabel(in view: UIView) -> [UILabel] {
			((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap(findLabel)
		}
		var longNameHero = creator(.hero, comments: 320, width: 834)
		longNameHero = UIKitVideoCreatorActionsCell.Model(
			videoKey: "hero-long-name", ownerMid: 10, ownerName: "影视飓风官方账号测试", ownerAvatarURL: "",
			isFollowing: false, isFollowMutating: false, likeCount: 12345, coinCount: 345,
			favoriteCount: 890, shareCount: 120, isLiked: true, isCoined: false,
			isFavorited: false, hasShared: false, isInWatchLater: false,
			compactActions: false, horizontalInset: 24, presentation: .hero,
			singleRow: true, heroTitle: longNameHero.heroTitle, commentCount: 320
		)
		cell.frame = CGRect(x: 0, y: 0, width: 834, height: 140)
		cell.configure(model: longNameHero, onOpenUser: {}, onToggleFollow: {}, onToggleLike: {},
					   onTripleCombo: {}, onTapCoin: {}, onTapFavorite: {}, onTapShare: {}, onToggleWatchLater: {})
		let heroSize = cell.contentView.systemLayoutSizeFitting(CGSize(width: 834, height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		cell.frame.size = heroSize
		cell.layoutIfNeeded()
		func authorLabel(_ root: UIView) -> UILabel? {
			if root.accessibilityIdentifier == "videoDetail.authorName" { return root as? UILabel }
			for child in root.subviews { if let match = authorLabel(child) { return match } }
			return nil
		}
		let nameLabel = try #require(authorLabel(cell))
		#expect(nameLabel.bounds.width >= 120)
		let commentsBtn = try #require(button("videoDetail.comments", in: cell))
		let coinRect = cell.coinAnchorView.convert(cell.coinAnchorView.bounds, to: cell)
		let commentsRect = commentsBtn.convert(commentsBtn.bounds, to: cell)
		#expect(abs(commentsRect.midY - coinRect.midY) < 1)
		#expect(abs(commentsRect.height - coinRect.height) < 1)
		let dislikeBtn = try #require(button("videoDetail.dislike", in: cell))
		let visibleDislikeLabels = findLabel(in: dislikeBtn).filter { !$0.isHidden }
		#expect(visibleDislikeLabels.isEmpty)
	}

	@Test func inlineCollectionLineRendersAboveTitleAndOpensSeasonSheet() throws {
		func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
		let summary = VideoCollectionSummary(title: "超长合集名称测试用于验证尾部截断与集数常驻显示", currentIndex: 3, totalCount: 12)

		// 1. Compact / Stage title cell displays inline collection directly above title.
		let titleCell = UIKitVideoTitleStatsCell(frame: CGRect(x: 0, y: 0, width: 390, height: 120))
		var opened = 0
		let titleModel = UIKitVideoTitleStatsCell.Model(
			title: "Demo Title", canExpand: true, isExpanded: false,
			playsText: "100", danmakuText: "50", onlineText: nil, timeAgoText: "Today",
			aiSummarySectionCount: nil, horizontalInset: 16, showsTitle: true, collection: summary
		)
		titleCell.configure(model: titleModel, onToggleDescription: {}, onOpenAISummary: {}, onOpenCollection: { opened += 1 })
		titleCell.layoutIfNeeded()
		let line = try #require(descendants(titleCell).compactMap { $0 as? VideoCollectionInlineButton }.first)
		#expect(!line.isHidden)
		#expect(line.accessibilityLabel == "\(summary.title), \(summary.progressText)")
		line.sendActions(for: .touchUpInside)
		#expect(opened == 1)

		// 2. Hero card displays inline collection above heroTitle without duplicating in titleStats cell.
		let hiddenTitle = UIKitVideoTitleStatsCell.Model(
			title: "Demo Title", canExpand: true, isExpanded: false,
			playsText: "100", danmakuText: "50", onlineText: nil, timeAgoText: "Today",
			aiSummarySectionCount: nil, horizontalInset: 24, showsTitle: false, collection: summary
		)
		titleCell.configure(model: hiddenTitle, onToggleDescription: {}, onOpenAISummary: {}, onOpenCollection: {})
		#expect(line.isHidden)

		let heroCell = UIKitVideoCreatorActionsCell(frame: CGRect(x: 0, y: 0, width: 834, height: 150))
		var heroOpened = 0
		heroCell.onOpenCollection = { heroOpened += 1 }
		let heroModel = UIKitVideoCreatorActionsCell.Model(
			videoKey: "hero-col", ownerMid: 1, ownerName: "Creator", ownerAvatarURL: "",
			isFollowing: false, isFollowMutating: false, likeCount: 10, coinCount: 2,
			favoriteCount: 3, shareCount: 1, isLiked: false, isCoined: false,
			isFavorited: false, hasShared: false, isInWatchLater: false,
			compactActions: false, horizontalInset: 24, presentation: .hero,
			singleRow: UIKitVideoCreatorActionsCell.fitsSingleRow(width: 834, inset: 24, hero: true),
			heroTitle: hiddenTitle, commentCount: 5
		)
		heroCell.configure(model: heroModel, onOpenUser: {}, onToggleFollow: {}, onToggleLike: {},
						   onTripleCombo: {}, onTapCoin: {}, onTapFavorite: {}, onTapShare: {}, onToggleWatchLater: {})
		heroCell.layoutIfNeeded()
		let heroLine = try #require(descendants(heroCell).compactMap { $0 as? VideoCollectionInlineButton }.first)
		let heroTitleButton = try #require(button("videoDetail.heroTitle", in: heroCell))
		#expect(!heroLine.isHidden)
		#expect(heroLine.convert(heroLine.bounds, to: heroCell).maxY <= heroTitleButton.convert(heroTitleButton.bounds, to: heroCell).minY + 1)
		heroLine.sendActions(for: .touchUpInside)
		#expect(heroOpened == 1)
	}

	@Test func singleCoinTapWaitsForConfirmationAndDismissalDoesNotSpend() async throws {
		let window = UIWindow(windowScene: try await activeMessageTestScene())
		let page = VideoDetailCollectionViewController()
		window.rootViewController = page
		window.isHidden = false
		defer { page.detach(); window.isHidden = true }
		var spent = 0
		let callbacks = UIKitVideoDetailActions(onToggleDescription: {}, onOpenAISummary: { _, _ in }, onOpenUser: { _ in },
			onToggleFollow: {}, onToggleLike: {}, onTripleCombo: {}, onCoin: { spent += $0 }, onPresentFavorite: {},
			onShare: { _ in }, onToggleWatchLater: {}, onOpenURL: { _ in }, onSelectMusic: { _ in },
			onSelectTag: { _ in }, onOpenPartsSheet: {}, onOpenSeasonSheet: {}, onOpenComments: {}, onRetry: {})
		page.update(presentation: nil, onHeroHeight: { _ in }, topInset: 0, fadeTopInset: 0,
					bottomSpacer: 0, horizontalInset: 16, scrollToTopTrigger: 0,
					headerRows: [.creatorActions(creator(nil))], headerPayload: payload, relatedState: .empty,
					coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
					onScrollOffset: { _ in }, onSelectVideo: nil, actions: callbacks)
		window.layoutIfNeeded()
		page.presentCoinConfirmation(from: page.view)
		let alert = try #require(page.presentedViewController as? UIAlertController)
		#expect(spent == 0)
		#expect(alert.actions.map(\.style) == [.default, .cancel])
		#expect(alert.actions.first?.title == String(localized: "Give 1 Coin"))
		for _ in 0..<80 where alert.transitionCoordinator != nil { try await Task.sleep(for: .milliseconds(10)) }
		alert.dismiss(animated: false)
		#expect(spent == 0)
	}

	private var actions: UIKitVideoDetailActions {
		UIKitVideoDetailActions(onToggleDescription: {}, onOpenAISummary: { _, _ in }, onOpenUser: { _ in },
			onToggleFollow: {}, onToggleLike: {}, onTripleCombo: {}, onCoin: { _ in }, onPresentFavorite: {},
			onShare: { _ in }, onToggleWatchLater: {}, onOpenURL: { _ in }, onSelectMusic: { _ in },
			onSelectTag: { _ in }, onOpenPartsSheet: {}, onOpenSeasonSheet: {}, onOpenComments: {}, onRetry: {})
	}

	private var payload: UIKitVideoDetailHeaderPayload {
		UIKitVideoDetailHeaderPayload(info: nil, cid: 0, staff: [], desc: "", descLinks: [:],
									  musicTags: [], normalTags: [], canChooseTwoCoins: false)
	}

	private func render(_ controller: VideoDetailColumnController, layout: VideoDetailColumnController.Layout,
						comments: Bool = false, immersive: Bool = false,
						summary: VideoDetailColumnController.Summary? = nil) {
		controller.update(layout: layout, commentsPresented: comments, immersive: immersive, summary: summary,
						  scrollToTop: 0, rows: [], payload: payload, related: .empty,
						  cover: .init(aspect: .sixteenByNine, display: .fill), actions: actions,
						  onScroll: { _ in }, onHeroHeight: { _ in }, onSelect: { _ in })
		controller.view.layoutIfNeeded()
	}

	private func readingVideo() throws -> VideoDetailViewModel {
		let info = try JSONDecoder().decode(VideoInfo.self, from: Data("""
		{"bvid":"BV1xx411c7mD","aid":3327,"cid":888,"title":"Video","pic":"","desc":"Description","duration":1800,
		"pubdate":1700000000,"owner":{"mid":1,"name":"UP","face":""},
		"stat":{"view":10,"danmaku":0,"reply":2,"favorite":0,"coin":0,"share":0,"like":0}}
		""".utf8))
		let model = VideoDetailViewModel()
		model.videoInfo = info
		model.loadedID = .aid(info.aid)
		model.currentCid = info.cid
		model.metadataAccountSession = AuthManager.shared.sessionGeneration
		model.relatedVideos = (1...40).map { index in
			VideoCard(aid: index, bvid: PerformanceFixture.bvid(for: index), title: "Related \(index)", pic: "",
					  cover43: nil, duration: 60, dimension: nil, owner: info.owner, stat: info.stat)
		}
		return model
	}

	@Test func lateVideoPageCannotOverwriteARefreshedCursor() throws {
		let model = try readingVideo()
		let info = try #require(model.videoInfo)
		let source = VideoDetailViewModel.CommentSource(
			videoID: .aid(info.aid), aid: info.aid, generation: model.commentSourceGeneration
		)
		model.commentMetadataSource = source
		let rows = PerformanceFixture.makeCommentItems(count: 3)
		func replace(_ page: CommentListPage) throws {
			let request = try #require(model.prepareCommentRefresh(from: source))
			var result = CommentResult(replies: rows)
			result.nextPage = page
			let succeeded = model.consumeCommentResponse(.success(result), for: request)
			model.finishCommentRequest(request, succeeded: succeeded)
			#expect(succeeded)
		}
		try replace(.wbi(number: 2, offset: "old"))
		let old = try #require(model.prepareMoreComments(from: model.commentListReceipt))
		#expect(old.page == .wbi(number: 2, offset: "old"))
		try replace(.wbi(number: 2, offset: "fresh"))
		#expect(!model.consumeCommentResponse(.success(CommentResult()), for: old, preparedAppend: []))
		model.finishCommentRequest(old, succeeded: false)
		let sort = try #require(model.prepareCommentSort(.latest, from: source))
		model.finishCommentRequest(sort, succeeded: false)
		#expect(model.commentSort == .top && model.comments.count == 3)
		let next = try #require(model.prepareMoreComments(from: model.commentListReceipt))
		#expect(next.page == .wbi(number: 2, offset: "fresh"))
		model.finishCommentRequest(next, succeeded: false)
	}

	@Test func openDetailOutlivesItsSharedSnapshot() throws {
		let model = try readingVideo()
		let info = try #require(model.videoInfo)
		let id = VideoID.aid(info.aid)
		let account = AuthManager.shared.sessionGeneration
		let source = VideoDetailViewModel.CommentSource(videoID: id, aid: info.aid, generation: model.commentSourceGeneration)
		model.commentMetadataSource = source
		model.comments = PerformanceFixture.makeCommentItems(count: 30)
		model.commentsLoadedAid = info.aid
		model.commentListReceipt = .init(source: source, sort: .top, lineage: UUID())
		model.commentPage = .wbi(number: 3, offset: "third")
		let receipt = VideoDetailViewModel.CompletedScreenDataReceipt(
			id: id, aid: info.aid, cid: info.cid, dataRequest: source.generation, accountSession: account,
			fetchedAt: .now - .seconds(12 * 60)
		)
		defer { VideoDetailScreenDataCache.remove(id: id, accountSession: account) }
		model.retainCompletedScreenData(receipt, relatedLoaded: true, partSwitchPending: false)
		#expect(VideoDetailScreenDataCache.snapshot(for: id) == nil)
		#expect(model.eligibleRetainedScreenData(for: id) == receipt)
		#expect(model.eligibleRetainedScreenData(for: .aid(123)) == nil)
		model.currentCid = 999
		#expect(model.eligibleRetainedScreenData(for: id) == nil)
		model.currentCid = info.cid
		model.metadataAccountSession = UUID()
		#expect(model.eligibleRetainedScreenData(for: id) == nil)
	}

	@Test func foregroundRestoresVisibleRecommendationUnlessPageWasReset() throws {
		let model = try readingVideo()
		let route = VideoRouteLifecycle(viewModel: model, isRouteTransitionSettled: true)
		route.isDescriptionExpanded = true
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let target = VideoRouteTarget(videoID: .aid(3327))
		coordinator.navigate(to: .videoDetail(target))
		let position = try #require(coordinator.activePlayerDestination?.position)
		let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		route.containerMetrics = .init(initialBounds: frame)
		let page = VideoDetailColumnController(loadSummary: { _ in })
		page.view.frame = frame
		defer { page.detach() }
		func bind(active: Bool) {
			var environment = AppServiceEnvironment()
			environment.isSceneActive = active
			let detail = VideoDetailView(motion: .current, target: target, lifecycle: route,
										 routePosition: position, coordinator: coordinator, environment: environment)
			detail.columnUpdate(immersive: false)(page)
			page.view.layoutIfNeeded()
		}
		bind(active: true)
		let child = try #require(page.children.first as? VideoDetailCollectionViewController)
		let list = try #require(child.collectionView)
		list.contentOffset.y = 65 - list.contentInset.top
		list.layoutIfNeeded()
		bind(active: false)
		list.contentOffset.y = -list.contentInset.top
		bind(active: true)
		#expect(abs(list.contentOffset.y + list.contentInset.top - 65) < 1)
		#expect(route.isDescriptionExpanded)
		let card = IndexPath(item: 12, section: 1)
		list.scrollToItem(at: card, at: .top, animated: false)
		list.layoutIfNeeded()
		let top = try #require(list.layoutAttributesForItem(at: card)).frame.minY - list.contentOffset.y
		try #require(list.contentOffset.y > 500)
		bind(active: false)
		// A transient layout while locked loses UIKit's offset. The same card moves one row up.
		list.setContentOffset(CGPoint(x: 0, y: -list.contentInset.top), animated: false)
		model.relatedVideos.removeFirst(2)
		bind(active: false)
		#expect(list.numberOfItems(inSection: 1) == 40)
		bind(active: true)
		list.layoutIfNeeded()
		#expect(list.numberOfItems(inSection: 1) == 38)
		let moved = try #require(list.layoutAttributesForItem(at: IndexPath(item: 10, section: 1)))
		#expect(abs(moved.frame.minY - list.contentOffset.y - top) < 1)
		#expect(route.isDescriptionExpanded)
		let distance = list.contentOffset.y + list.contentInset.top
		bind(active: false)
		page.view.frame = .zero
		list.contentOffset.y = -list.contentInset.top
		bind(active: true)
		try #require(list.bounds.width == 0)
		page.view.frame = frame
		page.view.layoutIfNeeded()
		child.view.layoutIfNeeded()
		#expect(abs(list.contentOffset.y + list.contentInset.top - distance) < 1)

		bind(active: false)
		route.detailScrollToTopTick += 1
		bind(active: true)
		#expect(abs(list.contentOffset.y + list.contentInset.top) < 1)

		list.scrollToItem(at: card, at: .top, animated: false)
		bind(active: false)
		model.currentCid = 999
		list.contentOffset.y = -list.contentInset.top
		bind(active: true)
		#expect(abs(list.contentOffset.y + list.contentInset.top) < 1)
	}

	@Test func columnReusesListAcrossPhoneHeroAndStageAndPassesThroughCoveredAreas() throws {
		let page = VideoDetailColumnController()
		page.view.semanticContentAttribute = .forceLeftToRight
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let phone = VideoDetailColumnController.Layout(compactTop: 47, expandedInset: 240, visibleInset: 180,
													  bottomInset: 34, hasPlaylist: true)
		render(page, layout: phone)
		let child = try #require(page.children.first as? VideoDetailCollectionViewController)
		let list = try #require(child.collectionView)
		#expect(child.view.frame == CGRect(x: 0, y: 47, width: 390, height: 797))
		#expect(list.contentInset.bottom == 134)
		#expect(page.view.hitTest(CGPoint(x: 50, y: 10), with: nil) == nil)
		render(page, layout: phone, comments: true)
		#expect(!child.view.isHidden && child.view.accessibilityElementsHidden)
		#expect(page.view.hitTest(CGPoint(x: 50, y: 500), with: nil) == nil)
		render(page, layout: phone, immersive: true)
		#expect(child.view.isHidden && !child.view.isUserInteractionEnabled)

		page.view.frame.size = CGSize(width: 1100, height: 800)
		for mode in [DetailStagePresentation.hero, .stage] {
			let geometry = DetailStageLayout.geometry(for: mode, containerSize: page.view.bounds.size)
			let layout = VideoDetailColumnController.Layout(presentation: mode, geometry: geometry,
														   containerHeight: 800, bottomInset: 20, hasPlaylist: false)
			render(page, layout: layout, comments: true)
			#expect(page.children.count == 1 && page.children.first === child)
			#expect(!child.view.isHidden && child.view.isUserInteractionEnabled && !child.view.accessibilityElementsHidden)
			#expect(child.view.frame == CGRect(x: geometry.columnOriginX, y: 0, width: geometry.columnWidth, height: 800))
			#expect(list.contentInset.bottom == (mode == .hero ? 324 : 44))
		}
		#expect(page.view.hitTest(CGPoint(x: 1050, y: 710), with: nil) == nil)
		#expect(page.view.hitTest(CGPoint(x: 200, y: 710), with: nil) != nil)
		page.detach()
		page.detach()
		render(page, layout: phone)
		#expect(page.children.isEmpty && child.view.superview == nil)
	}

	@Test func summaryLoadsOnlyWhileVisibleAndRetiresOldRequests() async {
		var started: [Int] = []
		var cancelled: [Int] = []
		let page = VideoDetailColumnController { request in
			started.append(request.cid)
			do { try await Task.sleep(for: .seconds(60)) }
			catch { cancelled.append(request.cid) }
		}
		defer { page.detach() }
		let layout = VideoDetailColumnController.Layout(compactTop: 0, expandedInset: 200, visibleInset: 200,
														bottomInset: 0, hasPlaylist: false)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		func show(_ cid: Int) {
			render(page, layout: layout, summary: .init(bvid: "test", cid: cid, upMid: 1))
		}
		func appear(_ visible: Bool) {
			page.beginAppearanceTransition(visible, animated: false)
			page.endAppearanceTransition()
		}
		func waitUntil(_ ready: () -> Bool) async {
			for _ in 0..<100 {
				if ready() { return }
				await Task.yield()
			}
		}
		show(1)
		await Task.yield()
		#expect(started.isEmpty)
		appear(true)
		await waitUntil { started.count == 1 }
		show(1)
		await Task.yield()
		#expect(started == [1] && cancelled.isEmpty)
		show(2)
		await waitUntil { started.count == 2 && cancelled.count == 1 }
		#expect(started == [1, 2] && cancelled == [1])
		appear(false)
		await waitUntil { cancelled.count == 2 }
		#expect(cancelled == [1, 2])
		appear(true)
		await waitUntil { started.count == 3 }
		page.detach()
		await waitUntil { cancelled.count == 3 }
		#expect(started == [1, 2, 2] && cancelled == started)
	}

	@Test func stageAndPhoneReportOppositeScrollDirections() throws {
		let page = VideoDetailCollectionViewController()
		page.view.frame = CGRect(x: 0, y: 0, width: 768, height: 800)
		let list = try #require(page.collectionView)
		var offsets: [CGFloat] = []
		let modes: [DetailStagePresentation?] = [.hero, .stage, nil]
		for mode in modes {
			page.update(presentation: mode, onHeroHeight: { _ in }, topInset: 300, fadeTopInset: 300,
						bottomSpacer: 500, horizontalInset: 16, scrollToTopTrigger: 0,
						headerRows: [.creatorActions(creator(mode))], headerPayload: payload,
						relatedState: .placeholder(count: 4), coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
						onScrollOffset: { offsets.append($0) }, onSelectVideo: { _ in }, actions: actions)
			page.view.layoutIfNeeded()
			list.layoutIfNeeded()
			#expect(list.numberOfItems(inSection: 1) == 4)
			let first = try #require(list.layoutAttributesForItem(at: .init(item: 0, section: 1)))
			#expect((abs(first.size.width - VideoDetailLayoutMetrics.shelfCardWidth) < 1) == (mode != nil))
			#expect(page.view.layer.mask == nil)
			list.contentOffset.y = 60 - list.contentInset.top
			page.scrollViewDidScroll(list)
			#expect(page.view.layer.mask == nil)
			let scrim = page.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first
			#expect((scrim?.isHidden == false) == (mode != nil))
			#expect(offsets.last == (mode == nil ? -60 : 60))
		}
		page.detach()
		let count = offsets.count
		list.contentOffset.y = 120
		page.scrollViewDidScroll(list)
		#expect(offsets.count == count)
	}

	@Test func scrollGeometryMovesTheClipWithoutReportingOrShiftingContent() throws {
		let page = VideoDetailCollectionViewController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		let list = try #require(page.collectionView)
		let clip = try #require(list.superview)
		var offsets: [CGFloat] = []
		page.update(presentation: nil, onHeroHeight: { _ in }, topInset: 300, fadeTopInset: 300,
					bottomSpacer: 500, horizontalInset: 16, scrollToTopTrigger: 0,
					headerRows: [.creatorActions(creator(nil))], headerPayload: payload,
					relatedState: .placeholder(count: 4), coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
					onScrollOffset: { offsets.append($0) }, onSelectVideo: { _ in }, actions: actions)
		page.view.layoutIfNeeded()
		list.layoutIfNeeded()
		#expect(abs(list.contentInset.top - 300) < 0.01)
		#expect(abs(clip.frame.minY - 286) < 0.01)
		let initialSize = list.bounds.size
		list.contentOffset.y = 60 - list.contentInset.top
		page.scrollViewDidScroll(list)
		#expect(offsets.last == -60)
		let count = offsets.count
		let animations = list.layer.animationKeys()

		// The player condensed by 60 points: only the clip container moves while collectionView's
		// bounds size, contentInset.top, and contentOffset.y remain untouched (zero layout thrash).
		page.applyGeometry(topInset: 300, fadeTopInset: 240, animated: false)
		#expect(abs(clip.frame.minY - 226) < 0.01)
		#expect(list.bounds.size == initialSize)
		#expect(abs(list.contentInset.top - 300) < 0.01)
		#expect(abs(list.contentOffset.y + list.contentInset.top - 60) < 0.01)
		#expect(list.layer.animationKeys() == animations)
		page.scrollViewDidScroll(list)
		#expect(offsets.count == count)

		page.applyGeometry(topInset: 300, fadeTopInset: 240, animated: false)
		#expect(abs(list.contentOffset.y + list.contentInset.top - 60) < 0.01 && offsets.count == count)
		page.detach()
	}

	@Test func columnAppliesScrollGeometryWithoutAnUpdate() throws {
		let page = VideoDetailColumnController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		func phone(_ visible: CGFloat) -> VideoDetailColumnController.Layout {
			.init(compactTop: 47, expandedInset: 240, visibleInset: visible, bottomInset: 34, hasPlaylist: false)
		}
		page.applyGeometry(phone(120))
		render(page, layout: phone(240))
		let child = try #require(page.children.first as? VideoDetailCollectionViewController)
		let list = try #require(child.collectionView)
		let clip = try #require(list.superview)
		#expect(abs(list.contentInset.top - 240) < 0.01)
		#expect(abs(clip.frame.minY - 226) < 0.01)
		page.applyGeometry(phone(180))
		#expect(abs(list.contentInset.top - 240) < 0.01)
		#expect(abs(clip.frame.minY - 166) < 0.01)
		#expect(child.view.frame == CGRect(x: 0, y: 47, width: 390, height: 797))
		page.detach()
		page.applyGeometry(phone(120))
		#expect(abs(clip.frame.minY - 166) < 0.01)
	}

	@Test func scrollTrackingSkipsPageObservationWhileOtherOffsetWritesRequestIt() {
		final class Counter { var value = 0 }
		let tracked = Counter()
		let route = VideoRouteLifecycle(viewModel: VideoDetailViewModel())
		route.onInlineScroll = { tracked.value += 1 }
		route.trackInlineScrollOffset(-40)
		#expect(route.inlineScrollOffset == -40 && tracked.value == 1 && route.inlineScrollRevision == 0)
		route.setInlineScrollOffset(0)
		#expect(route.inlineScrollOffset == 0 && tracked.value == 1 && route.inlineScrollRevision == 1)
	}

	private func titleStats(online: String? = nil, summary: Int? = nil) -> UIKitVideoTitleStatsCell.Model {
		.init(title: String(repeating: "A long video title ", count: 4), canExpand: true, isExpanded: false,
			  playsText: "12.3万", danmakuText: "4567", onlineText: online, timeAgoText: "3天前",
			  aiSummarySectionCount: summary, horizontalInset: 16)
	}

	private func fittedHeight(_ cell: UICollectionViewCell, width: CGFloat) -> CGFloat {
		cell.frame = CGRect(x: 0, y: 0, width: width, height: 300)
		cell.layoutIfNeeded()
		return cell.contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
	}

	@Test func headerHeightRefreshCoversOnlineCountAndCreatorRoles() {
		let categories: [UIContentSizeCategory] = [.large, .accessibilityExtraLarge]
		let offline = UIKitVideoDetailHeaderRow.titleStats(titleStats())
		let online = UIKitVideoDetailHeaderRow.titleStats(titleStats(online: "1234人在看"))
		// The online count only toggles a single-line item in the stats row, so it never needs a height refresh.
		#expect(!VideoDetailCollectionViewController.headerRowHeightMayChange(from: offline, to: online))
		for width: CGFloat in [393, 320] {
			for category in categories {
				let heights = [nil, "1234人在看"].map { text in
					let cell = UIKitVideoTitleStatsCell(frame: .zero)
					cell.traitOverrides.horizontalSizeClass = .compact
					cell.traitOverrides.preferredContentSizeCategory = category
					cell.updateTraitsIfNeeded()
					cell.configure(model: titleStats(online: text), onToggleDescription: {}, onOpenAISummary: {})
					return fittedHeight(cell, width: width)
				}
				#expect(abs(heights[0] - heights[1]) < 0.5, "online count resized title row at \(width) \(category.rawValue)")
			}
		}

		let roles = [VideoInfo.StaffMember(mid: 1, title: "UP主", name: "Owner", face: ""),
					 VideoInfo.StaffMember(mid: 2, title: "", name: "Guest", face: "")]
		let plain = roles.map { VideoInfo.StaffMember(mid: $0.mid, title: "", name: $0.name, face: "") }
		let mayChange = VideoDetailCollectionViewController.headerRowHeightMayChange(
			from: .jointCreators(staffSignature: plain, horizontalInset: 16),
			to: .jointCreators(staffSignature: roles, horizontalInset: 16))
		#expect(!VideoDetailCollectionViewController.headerRowHeightMayChange(
			from: .jointCreators(staffSignature: roles, horizontalInset: 16),
			to: .jointCreators(staffSignature: Array(roles.reversed()), horizontalInset: 16)))
		var resizedAtAccessibilitySize = false
		for width: CGFloat in [393, 320] {
			for category in categories {
				let heights = [plain, roles].map { staff in
					let cell = UIKitVideoJointCreatorsCell(frame: .zero)
					cell.traitOverrides.horizontalSizeClass = .compact
					cell.traitOverrides.preferredContentSizeCategory = category
					cell.updateTraitsIfNeeded()
					cell.configure(staff: staff, horizontalInset: 16, onOpenUser: { _ in })
					return fittedHeight(cell, width: width)
				}
				if abs(heights[0] - heights[1]) > 0.5 {
					#expect(mayChange)
					if category.isAccessibilityCategory { resizedAtAccessibilitySize = true }
				}
			}
		}
		#expect(resizedAtAccessibilitySize)
	}

	@Test func draggingDuringDescriptionExpansionKeepsControlOfTheList() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let page = VideoDetailCollectionViewController()
		window.rootViewController = page
		window.isHidden = false
		defer { page.detach(); window.isHidden = true }
		let list = try #require(page.collectionView)
		var offsets: [CGFloat] = []
		func show(expanded: Bool) {
			var rows: [UIKitVideoDetailHeaderRow] = [.creatorActions(creator(nil))]
			if expanded {
				rows.append(.description(descSignature: "Details", descLinks: [:], musicTags: [], tags: [], horizontalInset: 16))
			}
			page.update(presentation: nil, onHeroHeight: { _ in }, topInset: 300, fadeTopInset: 300,
						bottomSpacer: 0, horizontalInset: 16, scrollToTopTrigger: 0,
						headerRows: rows, headerPayload: payload, relatedState: .placeholder(count: 30),
						coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
						onScrollOffset: { offsets.append($0) }, onSelectVideo: { _ in }, actions: actions)
		}
		show(expanded: false)
		window.layoutIfNeeded()
		show(expanded: true)
		page.scrollViewWillBeginDragging(list)
		list.contentOffset.y = 120 - list.contentInset.top
		page.scrollViewDidScroll(list)
		#expect(offsets.last == -120)
		page.scrollViewDidEndDragging(list, willDecelerate: false)
		try await Task.sleep(for: .milliseconds(500))
		#expect(abs(list.contentOffset.y + list.contentInset.top - 120) < 1)
	}

	@Test func lateSummaryAboveTheViewportKeepsVisibleCardsStill() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
		let page = VideoDetailCollectionViewController()
		window.rootViewController = page
		window.isHidden = false
		defer {
			page.detach()
			window.isHidden = true
		}
		let list = try #require(page.collectionView)
		var offsets: [CGFloat] = []
		func apply(summary: Int?) {
			page.update(presentation: nil, onHeroHeight: { _ in }, topInset: 300, fadeTopInset: 300,
						bottomSpacer: 0, horizontalInset: 16, scrollToTopTrigger: 0,
						headerRows: [.titleStats(titleStats(summary: summary)), .creatorActions(creator(nil))],
						headerPayload: payload, relatedState: .placeholder(count: 30),
						coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
						onScrollOffset: { offsets.append($0) }, onSelectVideo: { _ in }, actions: actions)
		}
		apply(summary: nil)
		window.layoutIfNeeded()
		list.contentOffset.y = 600 - list.contentInset.top
		list.layoutIfNeeded()
		#expect(list.cellForItem(at: IndexPath(item: 0, section: 0)) == nil)
		let anchor = try #require(list.indexPathsForVisibleItems.filter { $0.section == 1 }.min())
		func screenTop() -> CGFloat? {
			list.layoutAttributesForItem(at: anchor).map { $0.frame.minY - list.contentOffset.y }
		}
		let before = try #require(screenTop())
		let reported = offsets.count

		apply(summary: 3)
		#expect(list.layer.animationKeys() == nil)
		#expect(list.visibleCells.allSatisfy { $0.layer.animationKeys() == nil })
		window.layoutIfNeeded()
		#expect(screenTop() == before)
		for _ in 0..<2 {
			list.setNeedsLayout()
			window.layoutIfNeeded()
			#expect(screenTop() == before)
		}
		#expect(offsets.count == reported)

		// Back at the top the row is measured with the capsule and no blank space is reserved elsewhere.
		list.contentOffset.y = -list.contentInset.top
		window.layoutIfNeeded()
		list.layoutIfNeeded()
		let cell = try #require(list.cellForItem(at: IndexPath(item: 0, section: 0)))
		let capsule = try #require(button("video.detail.aiSummaryCapsule", in: cell))
		#expect(capsule.window != nil && capsule.bounds.height > 0)
		#expect(capsule.convert(capsule.bounds, to: cell).maxY <= cell.bounds.height + 0.5)
	}

	@Test func creatorActionsRendersAndTogglesDislikeButton() throws {
		let cell = UIKitVideoCreatorActionsCell(frame: CGRect(x: 0, y: 0, width: 375, height: 120))
		var dislikes = 0
		var model = creator(nil, width: 375)
		cell.configure(
			model: model,
			onOpenUser: {},
			onToggleFollow: {},
			onToggleLike: {},
			onToggleDislike: { dislikes += 1 },
			onTripleCombo: {},
			onTapCoin: {},
			onTapFavorite: {},
			onTapShare: {},
			onToggleWatchLater: {}
		)
		cell.layoutIfNeeded()
		let dislike = try #require(button("videoDetail.dislike", in: cell))
		#expect(dislike.bounds.width >= 44)
		#expect(dislike.accessibilityLabel == String(localized: "Dislike"))
		dislike.sendActions(for: .touchUpInside)
		#expect(dislikes == 1)

		model.isDisliked = true
		cell.configure(
			model: model,
			onOpenUser: {},
			onToggleFollow: {},
			onToggleLike: {},
			onToggleDislike: { dislikes += 1 },
			onTripleCombo: {},
			onTapCoin: {},
			onTapFavorite: {},
			onTapShare: {},
			onToggleWatchLater: {}
		)
		#expect(dislike.accessibilityLabel == String(localized: "Remove Dislike"))
	}

	@Test func inlinePlayerConfigurationDoesNotObserveSurfaceSizeChanges() {
		let session = PlayerStageSession(display: PlayerGestureDisplay())
		let target = PlayerViewportTarget()
		let input = PlayerStageInput(
			owner: "test-inline-scroll",
			surfaceRole: .inline,
			viewportTarget: target,
			verticalPagingGestureSink: nil,
			liveQualityControl: nil,
			container: .inlineSafeArea,
			pageNavigationActions: nil,
			showsAnimeOptions: false,
			fullscreenViewportAspect: nil,
			inlineViewportSize: CGSize(width: 390, height: 500),
			inlineCornerRadius: 0,
			isInlinePortraitImmersive: false,
			fullscreenSafeAreaInsets: nil,
			screenLease: nil,
			presentationReceipt: nil,
			fullscreenHostIdentity: nil,
			placeholderCoverURL: nil,
			showsLoadingIndicator: false,
			endedRecommendations: [],
			onSelectEndedRecommendation: nil,
			appSceneID: nil,
			playerColorScheme: .dark,
			stageContrast: .standard,
			verticalSizeClass: .regular,
			reduceMotion: false,
			reduceTransparency: false,
			motion: .current,
			session: session
		)
		let invalidated = OSAllocatedUnfairLock(initialState: false)
		withObservationTracking {
			_ = input.makeConfiguration()
		} onChange: {
			invalidated.withLock { $0 = true }
		}
		_ = session.publishSize(
			CGSize(width: 390, height: 420),
			context: .init(isFullscreen: false, sceneSizeClass: .regular, deviceClass: .iPhone)
		)
		#expect(!invalidated.withLock { $0 })
	}

	@Test func smallScrollNearTopDoesNotSnapBackDuringLiveTracking() throws {
		let page = VideoDetailCollectionViewController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		let list = try #require(page.collectionView)
		page.update(presentation: nil, onHeroHeight: { _ in }, topInset: 300, fadeTopInset: 300,
					bottomSpacer: 500, horizontalInset: 16, scrollToTopTrigger: 0,
					headerRows: [.creatorActions(creator(nil))], headerPayload: payload,
					relatedState: .placeholder(count: 4), coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
					onScrollOffset: { _ in }, onSelectVideo: { _ in }, actions: actions)
		page.view.layoutIfNeeded()
		list.layoutIfNeeded()

		let initialFrame = list.frame
		list.contentOffset.y = 1.0 - list.contentInset.top
		page.applyGeometry(topInset: 300, fadeTopInset: 299.0, animated: false)
		let distance = list.contentOffset.y + list.contentInset.top
		#expect(abs(distance - 1.0) < 0.01)
		#expect(list.frame == initialFrame)
		#expect(DanmakuHostView.presentation(forViewportHeight: 450, viewportWidth: 390, isFullscreen: false) == .inline)
		#expect(DanmakuHostView.presentation(forViewportHeight: 450, viewportWidth: 760, isFullscreen: false) == .fullscreen)
		page.detach()
	}

	@Test func downsampledCoversDoNotTriggerBackgroundDecode() {
		CacheManager.apply()
		let request = UIKitCoverPipeline.request(
			urlString: "https://i0.hdslb.com/bfs/archive/test.jpg",
			drawnBox: CGSize(width: 180, height: 100),
			scale: 3
		)
		let merged = KingfisherManager.shared.defaultOptions + UIKitCoverPipeline.options(for: request)
		let parsed = KingfisherParsedOptionsInfo(merged)
		#expect(!parsed.backgroundDecode)
	}

	@Test func phoneLandscapeKeepsCompactTypographyAndSizeClassResizeUpdatesDetailHeaders() throws {
		let portraitPhone = UITraitCollection(mutations: {
			$0.horizontalSizeClass = .compact
			$0.verticalSizeClass = .regular
			$0.preferredContentSizeCategory = .large
		})
		let landscapeProMax = UITraitCollection(mutations: {
			$0.horizontalSizeClass = .regular
			$0.verticalSizeClass = .compact
			$0.preferredContentSizeCategory = .large
		})
		let expandedPad = UITraitCollection(mutations: {
			$0.horizontalSizeClass = .regular
			$0.verticalSizeClass = .regular
			$0.preferredContentSizeCategory = .large
		})

		let phoneTitle = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: portraitPhone)
		let landscapeTitle = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: landscapeProMax)
		let padTitle = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: expandedPad)
		#expect(abs(landscapeTitle.pointSize - phoneTitle.pointSize) < 0.01)
		#expect(padTitle.pointSize > phoneTitle.pointSize)

		let page = VideoDetailCollectionViewController()
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 900))
		window.rootViewController = page
		page.traitOverrides.horizontalSizeClass = .regular
		page.traitOverrides.verticalSizeClass = .regular
		page.traitOverrides.preferredContentSizeCategory = .large
		window.makeKeyAndVisible()
		page.updateTraitsIfNeeded()
		window.layoutIfNeeded()

		let titleModel = UIKitVideoTitleStatsCell.Model(
			title: "Rotation Typography Check",
			canExpand: true,
			isExpanded: false,
			playsText: "100 plays",
			danmakuText: "10 danmaku",
			onlineText: nil,
			timeAgoText: "1h ago",
			aiSummarySectionCount: nil,
			horizontalInset: 16
		)
		page.update(
			presentation: nil,
			onHeroHeight: { _ in },
			topInset: 0,
			fadeTopInset: 0,
			bottomSpacer: 0,
			horizontalInset: 16,
			scrollToTopTrigger: 0,
			headerRows: [.titleStats(titleModel), .creatorActions(creator(nil))],
			headerPayload: payload,
			relatedState: .placeholder(count: 2),
			coverPresentation: .init(aspect: .sixteenByNine, display: .fill),
			onScrollOffset: { _ in },
			onSelectVideo: { _ in },
			actions: actions
		)
		window.layoutIfNeeded()
		page.collectionView.layoutIfNeeded()

		func labels(in root: UIView) -> [UILabel] {
			((root as? UILabel).map { [$0] } ?? []) + root.subviews.flatMap(labels)
		}
		let titleCell = try #require(page.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? UIKitVideoTitleStatsCell)
		let creatorCell = try #require(page.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? UIKitVideoCreatorActionsCell)
		let titleLabel = try #require(labels(in: titleCell).first { $0.text == "Rotation Typography Check" })
		let authorLabel = try #require(labels(in: creatorCell).first { $0.accessibilityIdentifier == "videoDetail.authorName" })
		let sectionHeader = page.collectionView.supplementaryView(
			forElementKind: UICollectionView.elementKindSectionHeader,
			at: IndexPath(item: 0, section: 1)
		)
		let sectionLabel = sectionHeader.flatMap { labels(in: $0).first }

		let regularTitleSize = titleLabel.font.pointSize
		let regularAuthorSize = authorLabel.font.pointSize
		let regularSectionSize = sectionLabel?.font.pointSize
		#expect(abs(regularTitleSize - padTitle.pointSize) < 0.01)

		page.traitOverrides.horizontalSizeClass = .compact
		page.updateTraitsIfNeeded()
		window.layoutIfNeeded()
		page.collectionView.layoutIfNeeded()

		#expect(abs(titleLabel.font.pointSize - phoneTitle.pointSize) < 0.01)
		#expect(authorLabel.font.pointSize < regularAuthorSize)
		if let sectionLabel, let regularSectionSize {
			#expect(sectionLabel.font.pointSize < regularSectionSize)
		}
		page.detach()
		window.isHidden = true
	}
}

extension VideoDetailColumnTests {
	@Test func rapidSortFailureRestoresLastPublishedComments() throws {
		let model = try readingVideo()
		let info = try #require(model.videoInfo)
		let source = VideoDetailViewModel.CommentSource(videoID: .aid(info.aid), aid: info.aid, generation: model.commentSourceGeneration)
		model.commentMetadataSource = source
		let initial = try #require(model.prepareCommentRefresh(from: source))
		let rows = PerformanceFixture.makeCommentItems(count: 3)
		let loaded = model.consumeCommentResponse(.success(CommentResult(replies: rows)), for: initial)
		model.finishCommentRequest(initial, succeeded: loaded)
		try #require(loaded && model.comments.count == 3 && model.commentSort == .top)
		let first = try #require(model.prepareCommentSort(.latest, from: source))
		let second = try #require(model.prepareCommentSort(.top, from: source))
		model.finishCommentRequest(first, succeeded: false)
		let ok = model.consumeCommentResponse(.failure(.apiError(code: -1, message: "offline")), for: second)
		model.finishCommentRequest(second, succeeded: ok)
		#expect(model.comments.count == 3)
		#expect(model.commentSort == .top)
		#expect(model.commentListReceipt?.sort == .top)
		let next = try #require(model.prepareCommentSort(.latest, from: source))
		model.removeComment(rpid: rows[0].rpid)
		model.finishCommentRequest(next, succeeded: false)
		#expect(model.comments.map(\.rpid) == rows.dropFirst().map(\.rpid))
	}
}

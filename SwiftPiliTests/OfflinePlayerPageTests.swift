import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Offline player page")
struct OfflinePlayerPageTests {
	@Test(arguments: [false, true])
	func metadataInLightWindow(split: Bool) throws {
		let size = split ? CGSize(width: 1194, height: 834) : phone
		let page = OfflinePlayerPageController()
		let window = try mountOfflineTestPage(page, size: size)
		defer { page.tearDown(); window.isHidden = true }
		window.overrideUserInterfaceStyle = .light
		page.view.backgroundColor = PlayerAmbientPolicy.groundColor
		let stage = OfflinePlayerLayout(containerSize: size, isSplit: split, isPortraitContent: false,
			isCondensed: false, videoAspectRatio: 16.0 / 9, topSafeArea: 48, immersiveSize: nil)
		let data = OfflineMetadata(title: "从东京到镰仓，沿着海岸线坐一趟江之电", ownerName: "沿途放映室",
			qualityLabel: "1080P", fileSizeBytes: 530_000_000, onOpenOriginal: {}, canExport: true,
			onExport: {}, onSelectSleepTimer: { _ in }, onToggleDeleteAfterWatching: {})
		page.update(.playback(stage, data), reduceTransparency: false)
		page.view.layoutIfNeeded()
		let child = try #require(page.children.first as? OfflineMetadataController)
		child.view.layoutIfNeeded()
		let panel = try #require(child.view.superview)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(bounds: panel.frame, format: format).pngData {
			page.view.layer.render(in: $0.cgContext)
		}
		Attachment.record(image, named: "LightWindow-\(split).png")
		#expect(child.traitCollection.userInterfaceStyle == .dark)
		#expect(child.collectionView.traitCollection.userInterfaceStyle == .dark)
		page.update(.playback(stage, data), cinematic: false, reduceTransparency: false)
		#expect(child.traitCollection.userInterfaceStyle == .light)
		#expect(child.collectionView.traitCollection.userInterfaceStyle == .light)
		page.update(.playback(stage, data), cinematic: true, reduceTransparency: false)
		if split { #expect(child.collectionView.contentInsetAdjustmentBehavior == .never) }
		let row = try #require(child.collectionView.layoutAttributesForItem(at: .init(item: 0, section: 0)))
		let list = child.collectionView.convert(row.frame, to: page.view)
		#expect(list.minY >= stage.playerFrame.maxY)
		if split {
			let related = try #require(page.children.last as? OfflineMetadataController)
			#expect(related !== child)
			#expect(related.view.superview?.frame == stage.companionFrame(in: page.view.bounds, rightToLeft: false))
		}
	}

	@Test("The empty message appears only in the right pane and follows library changes")
	func emptyDownloadsHint() throws {
		let size = CGSize(width: 1194, height: 834)
		let page = OfflinePlayerPageController()
		let window = try mountOfflineTestPage(page, size: size)
		defer { page.tearDown(); window.isHidden = true }
		let stage = layout(size)
		var data = OfflineMetadata(title: "Clip", ownerName: "UP", qualityLabel: "1080P", fileSizeBytes: 123)
		page.update(.playback(stage, data), reduceTransparency: false)
		page.view.layoutIfNeeded()
		let primary = try #require(page.children.first as? OfflineMetadataController)
		let related = try #require(page.children.last as? OfflineMetadataController)
		#expect(related !== primary)
		#expect(primary.collectionView.backgroundView == nil)
		let hint = try #require(related.collectionView.backgroundView as? UILabel)
		#expect(hint.text == String(localized: "No other downloaded videos"))
		#expect(hint.window === window && !hint.isHidden && !hint.frame.isEmpty)
		#expect(hint.textAlignment == .center)
		let frame = related.view.superview?.frame
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(bounds: related.view.bounds, format: format).pngData {
			UIColor.black.setFill()
			$0.fill(related.view.bounds)
			related.view.layer.render(in: $0.cgContext)
		}
		Attachment.record(image, named: "Offline-EmptyPanel.png")
		data.otherDownloads = [.init(id: "other", title: "Next", subtitle: "UP",
									 durationSeconds: 60, fileSizeBytes: 100, coverURL: "")]
		page.update(.playback(stage, data), reduceTransparency: false)
		#expect(related.collectionView.backgroundView == nil)
		#expect(related.collectionView.numberOfItems(inSection: 1) == 1)
		data.otherDownloads = []
		page.update(.playback(stage, data), reduceTransparency: false)
		#expect(related.collectionView.backgroundView is UILabel)
		#expect(related.view.superview?.frame == frame)
	}

	@Test func splitAvoidsDisplayDivisionAndAsymmetricInsets() throws {
		let bounds = CGRect(x: 0, y: 0, width: 950, height: 669)
		let safe = UIEdgeInsets(top: 48, left: 12, bottom: 20, right: 42)
		let gap = CGRect(x: 460, y: 0, width: 30, height: 669)
		for rtl in [false, true] {
			let split = try #require(OfflinePlayerLayout.Division(
				bounds: bounds, safeArea: safe, division: gap, regular: true, rtl: rtl))
			let layout = OfflinePlayerLayout(containerSize: bounds.size, isSplit: true, isPortraitContent: false,
				isCondensed: false, videoAspectRatio: nil, topSafeArea: 48, immersiveSize: nil, division: split)
			let panel = layout.companionFrame(in: bounds, rightToLeft: rtl)
			#expect(panel.minX == (rtl ? 36 : 500))
			#expect(panel.maxX == (rtl ? 450 : 884))
			#expect(panel.minY == 72 && panel.maxY == 625)
			#expect(layout.playerFrame.maxX <= 450)
		}
		#expect(OfflinePlayerLayout.Division(bounds: bounds, safeArea: safe, division: gap, regular: false, rtl: false) == nil)
	}

	@Test func offlinePortraitRestoresFullWidthAndMetadataAfterHover() throws {
		let bounds = CGRect(x: 0, y: 0, width: 600, height: 852)
		let safe = UIEdgeInsets(top: 72, left: 12, bottom: 34, right: 20)
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe)
		let fold = CGRect(x: 0, y: 416, width: 600, height: 20)
		let hover = try #require(VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe, division: fold))
		for split in [nil, hover, nil] {
			let layout = OfflinePlayerLayout(containerSize: bounds.size, isSplit: false, isPortraitContent: false,
				isCondensed: false, videoAspectRatio: nil, topSafeArea: safe.top, immersiveSize: nil,
				hoverSplit: split, canvas: canvas)
			let panel = layout.metadataFrame(in: bounds, rightToLeft: false)
			#expect(!layout.isImmersive)
			if split == nil {
				#expect(layout.playerFrame.minX == 0)
				#expect(layout.playerFrame.width == bounds.width)
				#expect(panel.width == bounds.width)
				let clip = layout.columnLayout(hasPlaylist: false).fadeTopInset - DetailPlayerGeometry.contentTopGap
				#expect(panel.minY + clip == layout.playerFrame.maxY + DetailPlayerGeometry.headerBottomInset)
				#expect(panel.maxY == bounds.maxY)
			} else {
				#expect(layout.playerFrame.maxY == fold.minY)
				let clip = layout.columnLayout(hasPlaylist: false).fadeTopInset - DetailPlayerGeometry.contentTopGap
				#expect(panel.minY + clip == fold.maxY)
			}
		}
	}

	@Test func offlineMetadataStartsBelowHorizontalDivision() throws {
		let bounds = CGRect(x: 0, y: 0, width: 669, height: 950)
		let safe = UIEdgeInsets(top: 46, left: 0, bottom: 20, right: 0)
		let fold = CGRect(x: 0, y: 464, width: 669, height: 22)
		let hover = try #require(VideoDetailLayoutMetrics.HoverSplit(bounds: bounds, safeArea: safe, division: fold))
		let layout = OfflinePlayerLayout(containerSize: bounds.size, isSplit: false, isPortraitContent: false,
			isCondensed: false, videoAspectRatio: nil, topSafeArea: safe.top, immersiveSize: nil, hoverSplit: hover)
		#expect(layout.playerFrame.maxY == fold.minY)
		let clip = layout.columnLayout(hasPlaylist: false).fadeTopInset - DetailPlayerGeometry.contentTopGap
		#expect(layout.metadataFrame(in: bounds, rightToLeft: false).minY + clip == fold.maxY)
	}

	@Test func flatSplitTracksSideControlsAtConstantWindowSize() {
		let bounds = CGRect(x: 0, y: 0, width: 951, height: 669)
		for rtl in [true, false] {
			for left: CGFloat in [0, 96] {
				let safe = UIEdgeInsets(top: 32, left: left, bottom: 18, right: 96 - left)
				let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, rtl: rtl)
				let layout = OfflinePlayerLayout(containerSize: bounds.size, isSplit: true, isPortraitContent: false,
					isCondensed: false, videoAspectRatio: nil, topSafeArea: canvas.top, immersiveSize: nil, canvas: canvas)
				let panel = layout.companionFrame(in: bounds, rightToLeft: rtl)
				#expect(panel.minY == 56 && panel.maxY == 627)
				#expect(layout.playerFrame.minX == canvas.leading + DetailStageLayout.outerMargin)
				#expect(layout.playerFrame.minY == panel.minY)
				#expect((rtl ? panel.minX : bounds.maxX - panel.maxX) == canvas.trailing + DetailStageLayout.outerMargin)
			}
		}
	}

	private let phone = CGSize(width: 390, height: 844)
	private let wide = CGSize(width: 1200, height: 360)

	private func layout(_ size: CGSize, immersive: Bool = false) -> OfflinePlayerLayout {
		OfflinePlayerLayout(containerSize: size, layoutContainerSize: .zero,
							isRegularWidth: true, supportsPadSplit: true,
							isPortraitContent: true, isCondensed: false,
							topSafeArea: 47, immersiveSize: immersive ? size : nil)
	}

	@Test("Inline navigation passes touches through outside buttons and mirrors the row")
	func inlineNavigation() throws {
		let overlay = OfflineNavigationView(frame: CGRect(origin: .zero, size: phone))
		overlay.semanticContentAttribute = .forceRightToLeft
		var taps = 0
		let actions = PlayerPageNavigationActions(onBack: { taps += 1 }, onHome: {},
												 onDownload: nil, onReport: nil)
		overlay.update(hasExitChrome: true, controlsVisible: false, cornerRadius: 12, actions: actions)
		#expect(overlay.accessibilityElementsHidden && !overlay.isUserInteractionEnabled)
		overlay.update(hasExitChrome: true, controlsVisible: true, cornerRadius: 12, actions: actions)
		overlay.layoutIfNeeded()
		#expect(overlay.row.frame.maxX == phone.width - PlayerPageNavigationButtons.inlineHorizontalPadding)
		#expect(overlay.hitTest(CGPoint(x: 150, y: 30), with: nil) == nil)
		let back = try #require(overlay.row.subviews.first { $0.accessibilityIdentifier == "player.pageBack" } as? UIButton)
		let point = back.convert(CGPoint(x: back.bounds.midX, y: back.bounds.midY), to: overlay)
		#expect(overlay.hitTest(point, with: nil) === back)
		back.sendActions(for: .touchUpInside)
		#expect(taps == 1)
		overlay.update(hasExitChrome: false, controlsVisible: false, cornerRadius: 0, actions: actions)
		#expect(!overlay.accessibilityElementsHidden && overlay.isUserInteractionEnabled)
	}

	@Test("The phone panel follows the safe inset and inline slot even behind an immersive player")
	func phoneFrames() {
		let bounds = CGRect(origin: .zero, size: phone)
		let inline = layout(phone)
		let panel = inline.metadataFrame(in: bounds, rightToLeft: false)
		#expect(inline.playerFrame.minY == 47)
		#expect(panel.minY == 47)
		#expect(panel.maxY - inline.playerFrame.maxY == DetailPlayerGeometry.minPeekHeight)
		#expect(panel.maxY == bounds.maxY)
		let full = layout(phone, immersive: true)
		#expect(full.playerFrame == bounds)
		#expect(full.metadataFrame(in: bounds, rightToLeft: false) == panel)
		#expect(full.metadataFrame(in: CGRect(x: 0, y: 0, width: 390, height: 40), rightToLeft: false).height == 0)
	}

	@Test("A height-limited split uses the shared Stage geometry and mirrors the companion")
	func splitFrames() {
		let split = layout(wide, immersive: true)
		let bounds = CGRect(origin: .zero, size: wide)
		let panel = split.companionFrame(in: bounds, rightToLeft: false)
		let geometry = DetailStageLayout.geometry(for: .stage, containerSize: wide)
		let margin = DetailStageLayout.outerMargin
		#expect(split.isSplit && !split.isImmersive)
		#expect(split.playerFrame.minX == geometry.playerOriginX)
		#expect(split.playerFrame.size == geometry.playerSize)
		#expect(split.playerFrame.minY == margin && split.playerFrame.maxY <= wide.height - margin)
		#expect(panel.minX == margin + geometry.columnWidth + DetailStageLayout.columnGap)
		#expect(panel.maxX == wide.width - margin && panel.height == wide.height - 2 * margin)
		#expect(split.companionFrame(in: bounds, rightToLeft: true).minX == margin)
	}

	@Test func compactScrollPreservesExpandedInsetAndTracksPortraitHeight() {
		let expanded = layout(phone)
		for offset: CGFloat in [-80, -900, 0] {
			let next = OfflinePlayerLayout(containerSize: phone, isSplit: false, isPortraitContent: true,
				isCondensed: false, videoAspectRatio: nil, topSafeArea: 47, immersiveSize: nil, scrollOffset: offset)
			let column = next.columnLayout(hasPlaylist: false)
			#expect(column.topInset == expanded.columnLayout(hasPlaylist: false).topInset)
			let height = max(phone.width * 9 / 16, expanded.playerSize.height + offset)
			#expect(abs(next.playerSize.height - height) < 0.01)
			#expect(abs(column.topInset - column.fadeTopInset - expanded.playerSize.height + height) < 0.01)
		}
	}

	@Test("Collapse applies only to the current download; departure freezes appearance, not availability")
	func stageTransitions() {
		var state = OfflinePlayerPageState(isImmersive: true)
		state.routeChanged(wasActive: true, isActive: false, isSplit: false)
		state.collapse(downloadID: "a")
		#expect(state.stage(hasItem: true, isSplit: false, isActive: false) == .immersive)
		#expect(state.stage(hasItem: true, isSplit: true, isActive: false) == .inline)
		state.routeChanged(wasActive: false, isActive: true, isSplit: false)
		#expect(state.stage(hasItem: true, isSplit: false, isActive: true) == .inline)
		func promotes(_ id: String) -> Bool {
			state.shouldPromote(downloadID: id, mode: .immersiveFullscreen, isSplit: false,
								compactFraming: true, aspectRatio: 0.6, portraitFallback: false)
		}
		#expect(!promotes("a") && promotes("b"))
		state.resetCollapse()
		#expect(promotes("a"))
		state.inlineScroll.record(-3, for: "a")
		#expect(promotes("a"))
		state.inlineScroll.record(-30, for: "a")
		state.inlineScroll.record(0, for: "a")
		#expect(!promotes("a") && promotes("b"))
		state.resetCollapse()
		#expect(promotes("a"))
		state.enterImmersive()
		state.assetValid = false
		#expect(state.stage(hasItem: true, isSplit: false, isActive: true) == .unavailable(.invalidFiles))
		#expect(state.stage(hasItem: false, isSplit: false, isActive: true) == .unavailable(.missing))
	}

	@Test("Description expansion and collection identity survive immersive and split changes, then detach on teardown")
	func reuseMetadata() throws {
		let items = ["a", "b"].map { id in
			PlaybackQueueItem(id: id, aid: 1, cid: 2, title: id, artist: "UP",
							  originRoute: .offlinePlayer(id), originScreenRoute: .offline(.single(id)))
		}
		let queue = PlaybackQueueContext(kind: .offline(name: "Offline"), items: items)
		var opens = 0
		var data = OfflineMetadata(title: "Clip", ownerName: "UP", qualityLabel: "", fileSizeBytes: 0,
								   playlistQueue: queue)
		data.onOpenQueue = { opens += 1 }
		let page = OfflinePlayerPageController()
		let window = try mountOfflineTestPage(page, size: phone)
		defer { window.isHidden = true }
		page.update(.playback(layout(phone), data), reduceTransparency: false)
		let child = try #require(page.children.first as? OfflineMetadataController)
		#expect(child.collectionView.window === window)
		let playlist = try #require(page.view.subviews.compactMap { $0 as? VideoDetailPlaylistView }.first)
		#expect(!playlist.isHidden)
		#expect(child.collectionView.numberOfItems(inSection: 0) == 2)
		playlist.button.sendActions(for: .touchUpInside)
		#expect(opens == 1)
		let panel = try #require(child.view.superview)
		child.toggleDetailsExpanded()
		page.update(.playback(layout(phone, immersive: true), data), reduceTransparency: false)
		#expect(panel.alpha == 0 && !panel.isUserInteractionEnabled && panel.accessibilityElementsHidden)
		#expect(playlist.isHidden)
		page.view.frame.size = wide
		page.update(.playback(layout(wide), data), reduceTransparency: true)
		page.view.layoutIfNeeded()
		#expect(page.children.count == 2 && page.children.first === child && child.isDetailsExpanded)
		let companion = try #require(page.children.last)
		let drawer = try #require(companion.children.first as? PlaylistDrawerController)
		#expect(drawer.embeddedInPanel && playlist.isHidden)
		#expect(child.collectionView.numberOfItems(inSection: 0) == 2)
		#expect(panel.alpha == 1 && panel.isUserInteractionEnabled && !panel.accessibilityElementsHidden)
		#expect(companion.view.superview?.layer.cornerRadius == DetailStageLayout.panelCornerRadius)
		#expect(child.view.frame == panel.bounds && panel.frame.width == layout(wide).geometry?.columnWidth)
		let hero = DetailStageController(initialPresentation: .hero)
		let geometry = hero.geometry(containerWidth: wide.width, containerHeight: wide.height)
		let next = OfflinePlayerLayout(containerSize: wide, isSplit: true, isPortraitContent: false,
			isCondensed: false, videoAspectRatio: nil, topSafeArea: 0, immersiveSize: nil, wide: (.hero, geometry))
		page.update(.playback(next, data), reduceTransparency: false)
		#expect(page.children.count == 1 && page.children.first === child && child.isDetailsExpanded)
		#expect(!playlist.isHidden && companion.parent == nil && playlist.column == geometry)
		#expect(child.collectionView.numberOfItems(inSection: 0) == 2)
		#expect(next.playerFrame.minY == DetailStageLayout.heroTopMargin)
		#expect(next.playerFrame.height + DetailStageLayout.defaultHeroBarHeight < wide.height)
		page.tearDown()
		#expect(child.parent == nil && child.collectionView.dataSource == nil)
	}

	@Test("Unavailable pages distinguish deleted records from invalid files and retire old navigation")
	func unavailable() throws {
		let page = OfflinePlayerPageController()
		page.view.frame = CGRect(origin: .zero, size: phone)
		var taps: [String] = []
		let actions = PlayerPageNavigationActions(onBack: { taps.append("back") }, onHome: { taps.append("home") },
												 onDownload: nil, onReport: nil)
		let data = OfflineMetadata(title: "Clip", ownerName: "", qualityLabel: "", fileSizeBytes: 0)
		page.update(.playback(layout(phone), data), reduceTransparency: false)
		let old = try #require(page.children.first as? OfflineMetadataController)
		page.update(.unavailable(.missing, actions), reduceTransparency: false)
		#expect(old.parent == nil && old.collectionView.dataSource == nil && old.collectionView.delegate == nil)
		let empty = try #require(page.view.subviews.compactMap { $0 as? UIContentUnavailableView }.first)
		let config: any UIContentConfiguration = empty.configuration
		#expect((config as? UIContentUnavailableConfiguration)?.text == String(localized: "Not Available"))
		page.update(.unavailable(.invalidFiles, actions), reduceTransparency: false)
		page.view.layoutIfNeeded()
		let updated: any UIContentConfiguration = empty.configuration
		let invalid = try #require(updated as? UIContentUnavailableConfiguration)
		#expect(invalid.text == String(localized: "Download unavailable"))
		let back = try #require(invalid.buttonProperties.primaryAction)
		let row = try #require(page.view.subviews.compactMap { $0 as? PlayerChromeButtonRow }.first)
		let home = try #require(row.subviews.first { $0.accessibilityIdentifier == "player.pageHome" } as? UIButton)
		UIButton().sendAction(back)
		home.sendActions(for: .touchUpInside)
		page.update(.playback(layout(phone), data), reduceTransparency: false)
		UIButton().sendAction(back)
		home.sendActions(for: .touchUpInside)
		#expect(taps == ["back", "home"])
		#expect(empty.isHidden && row.isHidden && page.children.count == 1 && page.children.first !== old)
		page.tearDown()
	}

	@Test("Offline playback route enforces dark cinematic styling and keeps unavailable chrome below safe area")
	func darkStageAndUnavailableSafeArea() throws {
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let route = Route.offlinePlayer("missing")
		coordinator.navigate(to: route)
		let session = OfflinePlayerSession(
			pagingContext: .single("missing"),
			routePosition: coordinator.playerRoutePosition(for: route),
			coordinator: coordinator,
			downloads: [],
			regularWidth: false
		)
		let controller = OfflinePlayerSessionController(session: session)
		let window = try mountOfflineTestPage(controller, size: phone)
		window.overrideUserInterfaceStyle = .light
		defer { controller.tearDown(); window.isHidden = true }
		controller.view.layoutIfNeeded()
		#expect(controller.overrideUserInterfaceStyle == .dark)
		#expect(controller.traitCollection.userInterfaceStyle == .dark)
		#expect(controller.page.traitCollection.userInterfaceStyle == .dark)

		let page = OfflinePlayerPageController()
		let pageWindow = try mountOfflineTestPage(page, size: phone)
		defer { page.tearDown(); pageWindow.isHidden = true }
		page.additionalSafeAreaInsets = UIEdgeInsets(top: 24, left: 0, bottom: 0, right: 0)
		let actions = PlayerPageNavigationActions(onBack: {}, onHome: {}, onDownload: nil, onReport: nil)
		page.update(.unavailable(.missing, actions), reduceTransparency: false)
		page.view.layoutIfNeeded()
		let row = try #require(page.view.subviews.compactMap { $0 as? PlayerChromeButtonRow }.first)
		#expect(row.frame.minY == page.view.safeAreaInsets.top + PlayerPageNavigationButtons.topPadding)
		#expect(page.view.safeAreaInsets.top >= 24)
	}
}

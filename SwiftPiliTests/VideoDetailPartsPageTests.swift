import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Video detail parts and UGC collection drawers")
struct VideoDetailPartsPageTests {
	@Test func deferredEpisodeSelectionSurvivesEmptyFirstLayout() throws {
		let page = VideoEpisodeCollectionViewController()
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 350)
		let collection = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		func render(_ items: [UIKitVideoEpisodeItem]) {
			page.update(items: items, displayMode: .list, gridColumnCount: 2,
						scrollToActiveID: "35", scrollContextKey: "season", desiredBottomSafeAreaInset: 0,
						onSelectIndex: { _ in })
			page.view.layoutIfNeeded()
			collection.layoutIfNeeded()
		}
		render([])
		var items = (0..<60).map { i in
			UIKitVideoEpisodeItem(id: String(i), isCurrent: i == 35, kind: .part(
				badge: String(i), title: "Episode", subtitle: "", showsGridSubtitle: false, durationText: nil))
		}
		render(items)
		#expect(collection.indexPathsForVisibleItems.contains(IndexPath(item: 35, section: 0)))
		collection.contentOffset.y = 120
		collection.layoutIfNeeded()
		let offset = collection.contentOffset
		items[35].offlineAction = .downloading
		render(items)
		#expect(abs(collection.contentOffset.y - offset.y) < 1)
	}


	@Test func readableEpisodeSheetAdaptsToWidthAndTextSize() throws {
		let nav = UINavigationController()
		nav.modalPresentationStyle = .pageSheet
		VideoDetailPartsPage.configureList(nav, regular: false)
		if UINavigationController.usesTranslucentReadingSheet {
			#expect(nav.view.backgroundColor == .clear)
			if #available(iOS 26.1, *) {
				#expect(nav.presentationController?.backgroundEffect is UIBlurEffect)
			}
		} else {
			for style in [UIUserInterfaceStyle.dark, .light] {
				let color = try #require(nav.view.backgroundColor)
				#expect(color.resolvedColor(with: .init(userInterfaceStyle: style)).cgColor.alpha == 1)
			}
		}
		let standard = UITraitCollection(preferredContentSizeCategory: .large)
		let large = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
		#expect(VideoEpisodeCollectionViewController.readableColumns(preferred: 3, width: 540, traits: standard) == 3)
		#expect(VideoEpisodeCollectionViewController.readableColumns(preferred: 3, width: 360, traits: standard) == 2)
		#expect(VideoEpisodeCollectionViewController.readableColumns(preferred: 3, width: 540, traits: large) == 1)
	}

	@Test func darkReadingSheetStaysDarkOverLightHostWindow() async throws {
		guard UINavigationController.usesTranslucentReadingSheet else { return }
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .light
		let host = UIViewController()
		host.view.backgroundColor = UIColor(white: 0.11, alpha: 1)
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer {
			window.isHidden = true
			window.rootViewController = nil
			previous?.makeKey()
		}

		let page = VideoDetailPartsPageController()
		let sampleSeason = VideoInfo.UGCSeason(
			id: 99, title: "FSD 专辑", cover: nil, intro: nil, epCount: 4,
			sections: [.init(id: 1, title: "正片", episodes: [
				.init(id: 1, aid: 10, cid: 101, title: "原来我们升的不是满血版 FSD？2分钟看懂 AI4+ 与 AI5"),
				.init(id: 2, aid: 11, cid: 102, title: "特斯拉 FSDV15 首发震撼来袭"),
				.init(id: 3, aid: 12, cid: 103, title: "特斯拉 FSD 演化史 从车道线到实景"),
			])]
		)
		page.update(
			source: .season(sampleSeason, currentAid: 11, currentCid: 102, owner: "评测室"),
			mode: .list, onMode: { _ in }, onFinish: { _ in }
		)
		let nav = UINavigationController(rootViewController: page)
		nav.modalPresentationStyle = .pageSheet
		nav.overrideUserInterfaceStyle = .dark
		nav.sheetPresentationController?.detents = [.medium(), .large()]
		VideoDetailPartsPage.configureList(nav, regular: false)
		host.present(nav, animated: false)
		try await Task.sleep(for: .milliseconds(250))
		defer { host.dismiss(animated: false) }

		#expect(nav.presentationController?.traitOverrides.userInterfaceStyle == .dark)
		let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
		let snapshot = renderer.image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		let cgImage = try #require(snapshot.cgImage)
		// Sample the center of the presented sheet (lower half of screen)
		let sampleX = cgImage.width / 2
		let sampleY = Int(Double(cgImage.height) * 0.78)
		let crop = try #require(cgImage.cropping(to: CGRect(x: sampleX, y: sampleY, width: 1, height: 1)))
		var pixel = [UInt8](repeating: 0, count: 4)
		let context = try #require(CGContext(
			data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
			space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
		))
		context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		let luminance = (0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])) / 255.0
		#expect(luminance < 0.35, "Expected dark sheet surface over light host window, got luminance \(luminance)")
	}

	@Test func nativeDetailSheetsPreserveCompactScrollingAndFavoritesHeight() throws {
		let nav = UINavigationController()
		nav.modalPresentationStyle = .pageSheet
		VideoDetailPartsPage.configureList(nav, regular: false)
		let sheet = try #require(nav.sheetPresentationController)
		#expect(sheet.largestUndimmedDetentIdentifier == nil)
		#expect(!sheet.prefersScrollingExpandsWhenScrolledToEdge)
		let favorites = VideoDetailPartsPage.actionDetents(for: VideoActionSheetFavoritesController.self, fallback: [.large()])
		let report = VideoDetailPartsPage.actionDetents(for: VideoActionSheetReportController.self, fallback: [.large()])
		#expect(favorites.map(\.identifier) == [.medium])
		#expect(report.map(\.identifier) == [.large])
	}

	@Test func detailSurfacePolicyUsesLightStandardOnlyWhenLightAndAmbientOff() {
		let lightNoAmbient = DetailSurfacePolicy.resolve(windowColorScheme: .light, ambientEnabled: false)
		#expect(lightNoAmbient.surface == .standard && lightNoAmbient.colorScheme == .light)
		let lightWithAmbient = DetailSurfacePolicy.resolve(windowColorScheme: .light, ambientEnabled: true)
		#expect(lightWithAmbient.surface == .cinematic && lightWithAmbient.colorScheme == .dark)
		let darkNoAmbient = DetailSurfacePolicy.resolve(windowColorScheme: .dark, ambientEnabled: false)
		#expect(darkNoAmbient.surface == .cinematic && darkNoAmbient.colorScheme == .dark)
		let darkWithAmbient = DetailSurfacePolicy.resolve(windowColorScheme: .dark, ambientEnabled: true)
		#expect(darkWithAmbient.surface == .cinematic && darkWithAmbient.colorScheme == .dark)
		#expect(DetailSurfacePolicy.resolvedInterfaceStyle(windowStyle: .light, ambientEnabled: false) == .light)
		#expect(DetailSurfacePolicy.resolvedInterfaceStyle(windowStyle: .light, ambientEnabled: true) == .dark)
		#expect(DetailSurfacePolicy.resolvedInterfaceStyle(windowStyle: .dark, ambientEnabled: false) == .dark)
	}

	private typealias State = VideoDetailPartsPageState
	private typealias Season = VideoInfo.UGCSeason

	private var parts: [VideoInfo.VideoPage] {
		(1...8).map { number in
			VideoInfo.VideoPage(cid: number * 10, page: number, part: number == 1 ? "  First chapter  " : " ",
								duration: number == 1 ? 75 : 0, dimension: nil)
		}
	}

	private var season: Season {
		let episodes = (1...8).map { number in
			Season.Episode(id: number, aid: 100, cid: number * 10, title: "Lesson \(number)")
		}
		return Season(id: 30, title: "", cover: nil, intro: nil, epCount: nil, sections: [
			.init(id: 1, title: "Empty", episodes: []),
			.init(id: 2, title: "Intro", episodes: [.init(id: 42, aid: 100, cid: 15, title: "Intro")]),
			.init(id: 3, title: "", episodes: episodes),
		])
	}

	private var collection: State.Source {
		.season(season, currentAid: 100, currentCid: 70, owner: "Creator")
	}

	@Test func sheetFocusesCurrentPartOrCollectionByCID() throws {
		for regular in [true, false] {
			let chapters = State(source: .parts(parts, currentCid: 70), mode: .list).snapshot(regular: regular)
			#expect(chapters.rows.count == 8)
			#expect(chapters.rows.filter { $0.item.isCurrent }.map { $0.item.id } == ["70"])
			let episodes = State(source: collection, mode: .list).snapshot(regular: regular)
			#expect(episodes.rows.filter { $0.item.isCurrent }.map { $0.item.id } == ["7-70"])
		}
	}

	@Test func expandedPortraitUsesFullWidthForInlinePlayback() {
		let size = CGSize(width: 669, height: 951)
		let metrics = PlayerDetailContainerMetrics(initialBounds: CGRect(origin: .zero, size: size))
		#expect(!metrics.isWideLayout(isRegularWidth: true))
		#expect(metrics.containerWidth == size.width)
	}

	@Test func partSearchKeepsOriginalNumbersAndUnfilteredGridMetrics() throws {
		var state = State(source: .parts(parts, currentCid: 70), mode: .grid)
		#expect(state.canSearch)
		let all = state.snapshot(regular: false)
		let first = try #require(all.rows.first)
		#expect(first.item.kind == .part(badge: "P1", title: "First chapter", subtitle: "First chapter",
										 showsGridSubtitle: true, durationText: FormatUtils.duration(75)))
		state.search(" P7 ")
		let matches = state.snapshot(regular: false)
		#expect(matches.columns == 2)
		#expect(state.snapshot(regular: true).columns == 3)
		#expect(matches.rows.count == 1)
		let row = try #require(matches.rows.first)
		#expect(row.item.id == matches.activeID)
		#expect(row.item.isCurrent)
		#expect(row.item.kind == .part(badge: "P7", title: "P7", subtitle: "", showsGridSubtitle: true, durationText: nil))
		guard case .part(let selected) = row.selection else { Issue.record("Expected part"); return }
		#expect(selected.cid == 70)
		state.search("nothing")
		#expect(state.snapshot(regular: false).rows.isEmpty)
		state.search("")
		#expect(state.snapshot(regular: false).contextKey == all.contextKey)
		#expect(matches.contextKey != all.contextKey)
	}

	@Test func shortPartsUseDenseGridAndDisableSearch() {
		var state = State(source: .parts(Array(parts.dropFirst()), currentCid: 20), mode: .list)
		#expect(!state.canSearch)
		state.search("missing")
		#expect(state.query.isEmpty)
		#expect(state.snapshot(regular: false).columns == 4)
		#expect(state.snapshot(regular: true).columns == 5)
		#expect(state.snapshot(regular: false).rows.count == 7)
	}

	@Test func exactEpisodeWinsOverEarlierAidAndUsesOriginalSectionIndex() throws {
		var state = State(source: collection, mode: .list)
		#expect(state.title == String(localized: "Collection"))
		#expect(state.sections.map(\.id) == [2, 3])
		#expect(state.sectionID == 3)
		state.search("EP7")
		let result = state.snapshot(regular: true)
		#expect(result.columns == 3)
		#expect(result.activeID == "7-70")
		#expect(result.rows.count == 1)
		let row = try #require(result.rows.first)
		#expect(row.item.isCurrent)
		#expect(row.item.kind == .seasonEpisode(badge: "EP7", title: "Lesson 7", metaText: "Creator",
												  coverURL: nil, durationText: nil))
		guard case .episode(let episode) = row.selection else { Issue.record("Expected episode"); return }
		#expect(episode.cid == 70)
		state.search("Lesson 5")
		#expect(state.snapshot(regular: false).rows.map(\.item.isCurrent) == [false])
	}

	@Test func switchingToShortSectionClearsHiddenQueryAndSurvivesModeUpdates() {
		var state = State(source: collection, mode: .grid)
		state.search("EP8")
		state.selectSection(1)
		#expect(state.sectionID == 3)
		state.selectSection(2)
		#expect(!state.canSearch)
		#expect(state.query.isEmpty)
		let snapshot = state.snapshot(regular: false)
		#expect(snapshot.rows.map(\.item.id) == ["42-15"])
		#expect(snapshot.activeID == "42-15")
		let refreshed = State(source: collection, mode: .list, previous: state)
		#expect(refreshed.sectionID == 2)
		#expect(refreshed.snapshot(regular: false).contextKey != snapshot.contextKey)
		let unmatched = State(source: .season(season, currentAid: 999, currentCid: nil, owner: ""), mode: .list)
		#expect(unmatched.sectionID == 2)
		#expect(unmatched.snapshot(regular: false).activeID == nil)
	}

	@Test func seasonArchiveMetadataAndDurationAppearInNativeRows() throws {
		let data = Data(#"{"id":11,"title":"Course","sections":[{"id":1,"episodes":[{"id":7,"aid":12,"cid":21,"title":" ","arc":{"title":" Record ","pic":"cover","duration":65,"stat":{"view":123}}}]}]}"#.utf8)
		let source = try JSONDecoder().decode(Season.self, from: data)
		let state = State(source: .season(source, currentAid: 12, currentCid: 99, owner: "UP"), mode: .list)
		let snapshot = state.snapshot(regular: false)
		#expect(snapshot.activeID == "7-21")
		let row = try #require(snapshot.rows.first)
		let plays = String(localized: "\(FormatUtils.viewCount(123)) plays")
		#expect(row.item.kind == .seasonEpisode(badge: "EP1", title: "Record", metaText: plays,
												  coverURL: "cover", durationText: FormatUtils.duration(65)))
	}

	@Test func nativeCollectionDispatchesFilteredSelectionOnce() throws {
		let page = VideoDetailPartsPageController()
		var modes: [VideoEpisodeDrawerDisplayMode] = []
		var selections: [Int] = []
		page.update(source: collection, mode: .list, onMode: { modes.append($0) }) { choice in
			if case .episode(let episode) = choice { selections.append(episode.cid) }
		}
		page.loadViewIfNeeded()
		let child = try #require(page.children.first as? VideoEpisodeCollectionViewController)
		let grid = try #require(child.view.subviews.compactMap { $0 as? UICollectionView }.first)
		let search = try #require(page.navigationItem.searchController)
		#expect(grid.numberOfItems(inSection: 0) == 8)
		search.searchBar.text = "EP5"
		page.updateSearchResults(for: search)
		page.toggleMode()
		#expect(modes == [.grid])
		#expect(grid.numberOfItems(inSection: 0) == 1)
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
		#expect(selections == [50])
	}

	@Test func switchingSectionRestoresRowsAndTearDownIgnoresFurtherTaps() throws {
		let page = VideoDetailPartsPageController()
		page.loadViewIfNeeded()
		page.update(source: collection, mode: .grid, onMode: { _ in Issue.record("Unexpected mode change") },
					onFinish: { _ in Issue.record("Unexpected selection") })
		let child = try #require(page.children.first as? VideoEpisodeCollectionViewController)
		let grid = try #require(child.view.subviews.compactMap { $0 as? UICollectionView }.first)
		let empty = try #require(page.view.subviews.compactMap { $0 as? UIContentUnavailableView }.first)
		let search = try #require(page.navigationItem.searchController)
		search.searchBar.text = "missing"
		page.updateSearchResults(for: search)
		#expect(!empty.isHidden)
		page.selectSection(2)
		#expect(page.navigationItem.searchController == nil)
		#expect(empty.isHidden)
		#expect(grid.numberOfItems(inSection: 0) == 1)
		page.tearDown()
		page.toggleMode()
		child.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
	}
}

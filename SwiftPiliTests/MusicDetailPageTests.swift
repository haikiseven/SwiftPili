import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Music detail UIKit page")
struct MusicDetailPageTests {
	@Test func heroGutterIncludesAsymmetricSafeAreaAndDivision() {
		let safe = CGRect(x: 20, y: 40, width: 860, height: 600)
		let division = CGRect(x: 460, y: 0, width: 20, height: 700)
		#expect(MusicDetailPageController.heroGap(safe: safe, division: division) == 60 + 2 * AppSpacing.m)
		#expect(MusicDetailPageController.heroGap(safe: safe, division: nil) == nil)
		#expect(MusicDetailPageController.heroGap(safe: safe, division: division.offsetBy(dx: 180, dy: 0)) == nil)
	}

	private func destination() throws -> MusicDestination {
		let reference = try #require(MusicReference(musicID: "MA42", originAid: 71, originCid: 12))
		return MusicDestination(reference: reference, titleSeed: "发现《Seed》",
								originalURL: URL(string: "https://music.bilibili.com/h5/music-detail?source=tag&aid=5"))
	}

	private func detail() throws -> MusicDetail {
		try JSONDecoder().decode(MusicDetail.self, from: Data("""
		{"music_title":" Song ","mv_aid":42,"album":" Record ","music_source":" Studio ",
		 "music_rank":" Top 10 ","listen_pv":180,
		 "artists_list":[{"mid":17,"name":" A ","identity":" Singer "},{"mid":0,"name":"B"}]}
		""".utf8))
	}

	private func video() throws -> MusicRecommendVideo {
		try JSONDecoder().decode(MusicRecommendVideo.self, from: Data("""
		{"bvid":"BV1CcgrzFEMQ","aid":123,"title":" Live ","up_nick_name":" Owner ",
		 "cover":"http://i2.hdslb.com/bfs/archive/sample.jpg","duration":123,"play":77}
		""".utf8))
	}

	@Test("The native music route keeps its controller, refreshes the same track's seed and detaches")
	func nativeMusicRouteUpdatesSeedAndDetaches() throws {
		let dest = try destination()
		let coordinator = AppCoordinator()
		func input(_ value: MusicDestination, bottom: CGFloat = 0) -> NativeRouteInput {
			NativeRouteInput(destination: .music(value), coordinator: coordinator, environment: .init(),
							 motion: .current, bottomInset: bottom, scrollTick: 0,
							 covers: CoverPresentationStore.shared.presentation)
		}

		let initial = input(dest, bottom: 80)
		let route = initial.makePage()
		defer { route.detach() }
		route.apply(initial, initial: true)
		let page = try #require(route.controller as? MusicDetailPageController)
		let more = try #require(page.navigationItem.rightBarButtonItem)
		#expect(more.menu != nil)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 900)
		func headerTexts() throws -> [String] {
			page.view.layoutIfNeeded()
			page.collectionView.layoutIfNeeded()
			let header = try #require(page.collectionView.cellForItem(at: .init(item: 0, section: 0)) as? MusicDetailHeaderCell)
			return descendants(header).compactMap { ($0 as? UILabel)?.text }
		}

		let before = try headerTexts()
		#expect(page.view.safeAreaInsets.bottom + 0.5 >= 80 || page.additionalSafeAreaInsets.bottom == 80)
		#expect(before.contains("Seed"))
		route.apply(input(.init(reference: dest.reference, titleSeed: "发现《Updated》", originalURL: dest.originalURL)))
		#expect(route.controller === page)
		let after = try headerTexts()
		#expect(after.contains("Updated"))
		#expect(!after.contains("Seed"))
		#expect(page.additionalSafeAreaInsets.bottom == 0)
		let root = UIViewController()
		let nav = UINavigationController(rootViewController: root)
		nav.pushViewController(page, animated: false)
		#expect(nav.topViewController?.navigationItem.rightBarButtonItem === more)
		#expect(root.navigationItem.rightBarButtonItem == nil)
		page.perform(.route(.search(.all, keyword: "Updated")))
		#expect(coordinator.stack(for: coordinator.selectedTab).last == .search(.all, keyword: "Updated"))
		route.detach()
		#expect(page.navigationItem.rightBarButtonItem == nil)
		#expect(page.collectionView.dataSource == nil)
	}

	@Test("The header keeps the seed and actions during failure; retry clears the error and loads only once")
	func retry() async throws {
		let dest = try destination()
		let song = try detail()
		var requests: [String] = []
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { id in
			requests.append(id)
			if requests.count == 1 { throw BiliError.httpError(statusCode: 503) }
			return song
		}, fetchVideos: { _ in throw BiliError.httpError(statusCode: 500) })
		var routes: [Route] = []
		let page = MusicDetailPageController(destination: dest, model: model, navigate: { routes.append($0) }, play: { _ in false })
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		let header = MusicDetailHeaderCell(frame: .zero)
		func render() { header.configure(destination: dest, model: model, copied: false, send: page.perform) }
		model.load()
		model.load()
		render()
		#expect(descendants(header).contains { $0 is UIActivityIndicatorView })
		await model.loadTask?.value
		render()
		#expect(requests == ["MA42"])
		#expect(descendants(header).contains { ($0 as? UILabel)?.text == "Seed" })
		let error = try #require(descendants(header).compactMap { $0 as? UIContentUnavailableView }.first)
		let config = try #require(error.configuration as? UIContentUnavailableConfiguration)
		#expect(config.secondaryText == BiliError.httpError(statusCode: 503).localizedDescription)
		let search = try #require(buttons(header).first { $0.configuration?.title == String(localized: "Search in App") })
		search.sendActions(for: .primaryActionTriggered)
		#expect(routes == [.search(.all, keyword: "Seed")])
		let retry = try #require(config.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		#expect(model.failure == nil)
		await model.loadTask?.value
		render()
		#expect(requests == ["MA42", "MA42"])
		#expect(model.detail?.cleanTitle == "Song")
		#expect(model.failure == nil && model.recommendedVideos.isEmpty)
		#expect(!descendants(header).contains { $0 is UIContentUnavailableView })
	}

	@Test("MV and video previews survive routing; a rejected video never closes a nested sheet")
	func sheetNavigation() async throws {
		let dest = try destination()
		let song = try detail()
		let item = try video()
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { _ in song }, fetchVideos: { _ in [item] })
		var events: [String] = []
		var videos: [VideoRouteTarget] = []
		var routes: [Route] = []
		let page = MusicDetailPageController(destination: dest, model: model, navigate: {
			events.append("route")
			routes.append($0)
		}, play: {
			events.append("play")
			videos.append($0)
			return videos.count > 1
		})
		defer { page.tearDown() }
		page.update(destination: dest, covers: CoverPresentationStore.shared.presentation,
					onNavigateAway: { events.append("away") }, dismiss: { events.append("done") })
		page.loadViewIfNeeded()
		model.load()
		await model.loadTask?.value
		let header = MusicDetailHeaderCell(frame: .zero)
		header.configure(destination: dest, model: model, copied: false, send: page.perform)
		let mv = try #require(buttons(header).first { $0.configuration?.title == String(localized: "Watch MV") })
		mv.sendActions(for: .primaryActionTriggered)
		#expect(events == ["play"])
		#expect(videos.first?.videoID == .aid(42))
		#expect(videos.first?.preview == PortraitPagingPreview(title: "Song", ownerName: "A / B"))
		#expect(page.collectionView.numberOfItems(inSection: 0) == 2)
		page.didSelectItem(at: .init(item: 0, section: 0))
		page.didSelectItem(at: .init(item: 1, section: 0))
		#expect(events == ["play", "play", "away"])
		#expect(videos.last?.videoID == .bvid("BV1CcgrzFEMQ"))
		#expect(videos.last?.preview == PortraitPagingPreview(title: "Live", coverURL: "https://i2.hdslb.com/bfs/archive/sample.jpg",
															ownerName: "Owner"))
		let menu = try #require(page.navigationItem.rightBarButtonItem?.menu)
		#expect(!menu.children.contains { $0.title == String(localized: "Open Source Video") })
		let web = try #require(menu.children.first { $0.title == String(localized: "Open Official Page") } as? UIAction)
		UIButton().sendAction(web)
		#expect(events.suffix(2) == ["away", "route"])
		#expect(routes == [.inAppWeb(dest.officialURL)])
		let done = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(done)
		#expect(events.last == "done")
	}

	@Test("The pushed page owns only its menu, including the source video, and ignores stale actions after teardown")
	func sourceVideo() throws {
		let dest = try destination()
		var targets: [VideoRouteTarget] = []
		let page = MusicDetailPageController(destination: dest, model: .init(reference: dest.reference),
											 navigate: { _ in }, play: { targets.append($0); return true })
		let nav = UINavigationController(rootViewController: page)
		page.update(destination: dest, covers: CoverPresentationStore.shared.presentation, onNavigateAway: nil)
		let menu = try #require(nav.topViewController?.navigationItem.rightBarButtonItem?.menu)
		let source = try #require(menu.children.first { $0.title == String(localized: "Open Source Video") } as? UIAction)
		UIButton().sendAction(source)
		#expect(targets.map(\.videoID) == [.aid(71)])
		let other = UIBarButtonItem()
		page.navigationItem.rightBarButtonItem = other
		page.tearDown()
		UIButton().sendAction(source)
		#expect(targets.count == 1)
		#expect(page.navigationItem.rightBarButtonItem === other)
	}

	@Test("Artist and metadata menus search or copy cleaned values and disappear on header reuse")
	func headerActions() async throws {
		let dest = try destination()
		let song = try detail()
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { _ in song }, fetchVideos: { _ in [] })
		model.load()
		await model.loadTask?.value
		let header = MusicDetailHeaderCell(frame: .zero)
		var routes: [Route] = []
		var copied: [String] = []
		header.configure(destination: dest, model: model, copied: false) { action in
			switch action {
			case .route(let route): routes.append(route)
			case .copy(let value): copied.append(value)
			default: break
			}
		}
		let controls = buttons(header)
		let primary = try #require(controls.first { $0.configuration?.attributedTitle.map { String($0.characters) } == "A / B" })
		primary.sendActions(for: .primaryActionTriggered)
		for name in ["A, Singer", "B"] {
			let artist = try #require(controls.first { $0.accessibilityLabel == name })
			artist.sendActions(for: .primaryActionTriggered)
		}
		let search = try #require(controls.first { $0.configuration?.title == String(localized: "Search in App") })
		search.sendActions(for: .primaryActionTriggered)
		#expect(routes == [.search(.all, keyword: "A / B"), .userSpace(17), .search(.all, keyword: "B"),
						   .search(.all, keyword: "Song A / B")])
		let copy = try #require(controls.first { $0.showsMenuAsPrimaryAction })
		let menu = try #require(copy.menu)
		let group = try #require(menu.children.first as? UIMenu)
		for action in (group.children + menu.children).compactMap({ $0 as? UIAction }) { UIButton().sendAction(action) }
		#expect(copied == ["Song", "A / B - Song", "Record", dest.officialURL.absoluteString])
		for value in ["Record", "Studio"] {
			let row = try #require(descendants(header).first { $0.accessibilityValue == value })
			#expect(row.interactions.contains { $0 is UIContextMenuInteraction })
		}
		header.prepareForReuse()
		var staleActions = 0
		header.configure(destination: dest, model: .init(reference: dest.reference), copied: false) { _ in staleActions += 1 }
		primary.sendActions(for: .primaryActionTriggered)
		search.sendActions(for: .primaryActionTriggered)
		for action in group.children.compactMap({ $0 as? UIAction }) { UIButton().sendAction(action) }
		#expect(staleActions == 0)
		#expect(!buttons(header).contains { $0.configuration?.title == String(localized: "Watch MV") })
		#expect(!descendants(header).contains { $0.accessibilityValue == "Record" })
		let resetGroup = try #require(copy.menu?.children.first as? UIMenu)
		#expect(resetGroup.children.count == 1)
	}

	@Test("Presenting before the sheet callbacks arrive moves More to the leading side and retires old actions")
	func lateSheetUpdate() throws {
		let dest = try destination()
		var events: [String] = []
		let page = MusicDetailPageController(destination: dest, model: .init(reference: dest.reference),
											 navigate: { _ in events.append("navigate") },
											 play: { _ in events.append("play"); return true })
		let nav = UINavigationController(rootViewController: page)
		let covers = CoverPresentationStore.shared.presentation
		page.update(destination: dest, covers: covers, onNavigateAway: nil)
		let item = try #require(nav.topViewController?.navigationItem.rightBarButtonItem)
		let menu = try #require(item.menu)
		let source = try #require(menu.children.first { $0.title == String(localized: "Open Source Video") } as? UIAction)
		let official = try #require(menu.children.first { $0.title == String(localized: "Open Official Page") } as? UIAction)
		let updated = MusicDestination(reference: dest.reference)
		page.update(destination: updated, covers: covers, onNavigateAway: { events.append("away") },
					dismiss: { events.append("old") })
		#expect(page.navigationItem.rightBarButtonItem === item)
		let done = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		page.update(destination: updated, covers: covers, onNavigateAway: { events.append("away") },
					dismiss: { events.append("done") })
		for action in [source, official, done] { UIButton().sendAction(action) }
		#expect(events == ["done"])
		page.update(destination: dest, covers: covers, onNavigateAway: nil)
		#expect(page.navigationItem.leftBarButtonItem == nil)
		#expect(page.navigationItem.rightBarButtonItem === item)
		UIButton().sendAction(done)
		#expect(events == ["done"])
		page.update(destination: updated, covers: covers, onNavigateAway: { events.append("away") },
					dismiss: { events.append("done") })
		page.tearDown()
		UIButton().sendAction(done)
		#expect(events == ["done"])
	}

	@Test("Without an MV the primary button searches by ID then by song; a sole artist opens their space")
	func searchFallback() async throws {
		let dest = MusicDestination(reference: try destination().reference)
		let song = try JSONDecoder().decode(MusicDetail.self, from: Data("""
		{"music_title":"Song","artists":[{"mid":17,"name":"Artist"}]}
		""".utf8))
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { _ in song }, fetchVideos: { _ in [] })
		let header = MusicDetailHeaderCell(frame: .zero)
		var routes: [Route] = []
		func checkSearch() throws {
			header.configure(destination: dest, model: model, copied: false) {
				if case .route(let route) = $0 { routes.append(route) }
			}
			let controls = buttons(header)
			#expect(!controls.contains { $0.configuration?.title == String(localized: "Watch MV") })
			let search = try #require(controls.first { $0.configuration?.title == String(localized: "Search in App") })
			search.sendActions(for: .primaryActionTriggered)
		}
		try checkSearch()
		model.load()
		await model.loadTask?.value
		try checkSearch()
		let artist = try #require(buttons(header).first { $0.configuration?.attributedTitle != nil })
		artist.sendActions(for: .primaryActionTriggered)
		#expect(routes == [.search(.all, keyword: "MA42"), .search(.all, keyword: "Song Artist"), .userSpace(17)])
	}

	@Test("A late recommendation cannot overwrite a resumed load or refetch the already visible detail")
	func interruptedRecommendations() async throws {
		let dest = try destination()
		let song = try detail()
		let item = try video()
		var details = 0
		var videos = 0
		let (started, signal) = AsyncStream<Void>.makeStream()
		var pending: CheckedContinuation<[MusicRecommendVideo], Never>?
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { _ in
			details += 1
			return song
		}, fetchVideos: { _ in
			videos += 1
			if videos == 1 {
				return await withCheckedContinuation { pending = $0; signal.yield(()) }
			}
			return [item]
		})
		model.load()
		let old = model.loadTask
		for await _ in started { break }
		#expect(model.detail?.cleanTitle == "Song")
		model.cancel()
		model.load()
		await model.loadTask?.value
		pending?.resume(returning: [])
		await old?.value
		model.load()
		#expect(model.loadTask == nil)
		#expect(details == 1 && videos == 2)
		#expect(model.recommendedVideos == [item])
	}

	@Test("Compact and tablet widths keep the original centered 156-point artwork and readable column", arguments: [320, 1024])
	func layout(width: Int) throws {
		let dest = try destination()
		let page = MusicDetailPageController(destination: dest, model: .init(reference: dest.reference),
											 navigate: { _ in }, play: { _ in false })
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 900)
		page.view.layoutIfNeeded()
		page.collectionView.layoutIfNeeded()
		let header = try #require(page.collectionView.cellForItem(at: .init(item: 0, section: 0)) as? MusicDetailHeaderCell)
		header.layoutIfNeeded()
		let cover = try #require(descendants(header).first { $0.accessibilityIdentifier == "music.artwork" })
		let frame = cover.convert(cover.bounds, to: page.collectionView)
		#expect(header.bounds.width == min(CGFloat(width) - 32, 620))
		#expect(frame.size == CGSize(width: 156, height: 156))
		#expect(frame.midX == CGFloat(width) / 2)
		#expect(frame.minY == 16)
		#expect((cover as? UIKitCoverBoxView)?.imageView.layer.cornerRadius == 18)
	}

	@Test("Sheet mode uses compact 96x54 video rows and translucent cards")
	func sheetCompactVideoRows() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		let host = UIViewController()
		host.view.backgroundColor = UIColor(white: 0.11, alpha: 1)
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer {
			window.isHidden = true
			window.rootViewController = nil
			previous?.makeKey()
		}

		let dest = try destination()
		let song = try detail()
		let videos = try (1...4).map { i in
			try JSONDecoder().decode(MusicRecommendVideo.self, from: Data("""
			{"bvid":"BV1test\(i)","aid":\(100 + i),"title":"测试视频标题第 \(i) 条这是一段稍微长一点的视频标题","up_nick_name":"创作者\(i)","cover":"","duration":\(90 + i * 25),"play":\(12000 * i)}
			""".utf8))
		}
		let model = MusicDetailViewModel(reference: dest.reference, fetchDetail: { _ in song }, fetchVideos: { _ in videos })
		let page = MusicDetailPageController(destination: dest, model: model, navigate: { _ in }, play: { _ in false })
		page.update(destination: dest, covers: CoverPresentationStore.shared.presentation, onNavigateAway: {}, dismiss: {})
		let nav = UINavigationController(rootViewController: page)
		nav.modalPresentationStyle = .pageSheet
		nav.overrideUserInterfaceStyle = .dark
		nav.sheetPresentationController?.detents = [.large()]
		nav.configureReadingSheetBehavior(regular: false)
		host.present(nav, animated: false)
		try await Task.sleep(for: .milliseconds(300))
		defer { host.dismiss(animated: false); page.tearDown() }

		page.view.layoutIfNeeded()
		page.collectionView.layoutIfNeeded()
		let rowFrame = try #require(page.collectionView.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))?.frame)
		#expect(rowFrame.height >= 60 && rowFrame.height <= 90)
		let rowCell = try #require(page.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)))
		let cover = try #require(descendants(rowCell).compactMap { $0 as? UIKitCoverBoxView }.first)
		#expect(cover.bounds.size == CGSize(width: 96, height: 54))
	}

	private func buttons(_ view: UIView) -> [UIButton] { descendants(view).compactMap { $0 as? UIButton } }

	private func descendants(_ view: UIView) -> [UIView] {
		view.subviews + view.subviews.flatMap { descendants($0) }
	}
}

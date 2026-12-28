import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("Player Chapter Navigation", .serialized)
@MainActor
struct PlayerChapterNavigationTests {
	private var sampleChapters: [VideoChapter] {
		[
			VideoChapter(id: "c0", title: "Intro", from: 10, to: 40, imgURL: "https://i0.hdslb.com/bfs/archive/c0.jpg"),
			VideoChapter(id: "c1", title: "Main Demo", from: 50, to: 120, imgURL: "https://i0.hdslb.com/bfs/archive/c1.jpg"),
			VideoChapter(id: "c2", title: "Summary", from: 120, to: 180, imgURL: nil),
		]
	}

	@Test("Previous chapter follows 3-second restart rule and handles gaps and boundaries")
	func previousChapterTargets() {
		let chapters = sampleChapters

		// Before first chapter
		#expect(VideoChapter.previousChapterTarget(at: 0, in: chapters) == nil)
		#expect(VideoChapter.previousChapterTarget(at: 9.9, in: chapters) == nil)

		// Within 3 seconds of first chapter -> disabled
		#expect(VideoChapter.previousChapterTarget(at: 10, in: chapters) == nil)
		#expect(VideoChapter.previousChapterTarget(at: 13.0, in: chapters) == nil)

		// Past 3 seconds of first chapter -> restarts first chapter
		#expect(VideoChapter.previousChapterTarget(at: 13.1, in: chapters)?.id == "c0")
		#expect(VideoChapter.previousChapterTarget(at: 39.9, in: chapters)?.id == "c0")

		// Gap between chapter 0 (ends 40) and chapter 1 (starts 50) -> jumps to chapter 0
		#expect(VideoChapter.previousChapterTarget(at: 40, in: chapters)?.id == "c0")
		#expect(VideoChapter.previousChapterTarget(at: 45, in: chapters)?.id == "c0")

		// Within 3 seconds of chapter 1 -> jumps to chapter 0
		#expect(VideoChapter.previousChapterTarget(at: 50, in: chapters)?.id == "c0")
		#expect(VideoChapter.previousChapterTarget(at: 53.0, in: chapters)?.id == "c0")

		// Past 3 seconds of chapter 1 -> restarts chapter 1
		#expect(VideoChapter.previousChapterTarget(at: 53.1, in: chapters)?.id == "c1")
		#expect(VideoChapter.previousChapterTarget(at: 95, in: chapters)?.id == "c1")

		// Within 3 seconds of final chapter -> jumps to chapter 1
		#expect(VideoChapter.previousChapterTarget(at: 122.5, in: chapters)?.id == "c1")

		// Past 3 seconds of final chapter or past end -> restarts final chapter
		#expect(VideoChapter.previousChapterTarget(at: 140, in: chapters)?.id == "c2")
		#expect(VideoChapter.previousChapterTarget(at: 195, in: chapters)?.id == "c2")

		// Invalid inputs
		#expect(VideoChapter.previousChapterTarget(at: -5, in: chapters) == nil)
		#expect(VideoChapter.previousChapterTarget(at: .nan, in: chapters) == nil)
		#expect(VideoChapter.previousChapterTarget(at: 20, in: []) == nil)
	}

	@Test("Next chapter advances across gaps and disables on the final chapter")
	func nextChapterTargets() {
		let chapters = sampleChapters

		// Before first chapter -> jumps into first chapter
		#expect(VideoChapter.nextChapterTarget(at: 0, in: chapters)?.id == "c0")
		#expect(VideoChapter.nextChapterTarget(at: 9.9, in: chapters)?.id == "c0")

		// Inside chapter 0 -> jumps to chapter 1
		#expect(VideoChapter.nextChapterTarget(at: 10, in: chapters)?.id == "c1")
		#expect(VideoChapter.nextChapterTarget(at: 39, in: chapters)?.id == "c1")

		// In gap between chapter 0 and chapter 1 -> jumps to chapter 1
		#expect(VideoChapter.nextChapterTarget(at: 45, in: chapters)?.id == "c1")

		// Inside chapter 1 -> jumps to chapter 2
		#expect(VideoChapter.nextChapterTarget(at: 50, in: chapters)?.id == "c2")
		#expect(VideoChapter.nextChapterTarget(at: 119.9, in: chapters)?.id == "c2")

		// Inside or past final chapter -> nil
		#expect(VideoChapter.nextChapterTarget(at: 120, in: chapters) == nil)
		#expect(VideoChapter.nextChapterTarget(at: 179, in: chapters) == nil)
		#expect(VideoChapter.nextChapterTarget(at: 200, in: chapters) == nil)
		#expect(VideoChapter.nextChapterTarget(at: .infinity, in: chapters) == nil)
		#expect(VideoChapter.nextChapterTarget(at: 20, in: []) == nil)
	}

	@Test("Only official chapter data or an explicit empty list replaces cached chapters")
	func officialChapterUpdates() throws {
		func decode(_ json: String) throws -> [VideoChapter]? {
			let info = try JSONDecoder().decode(PlayerV2Info.self, from: Data(json.utf8))
			return VideoChapter.update(from: info)
		}
		#expect(try decode(#"{"desc":"00:00 Intro"}"#) == nil)
		#expect(try decode(#"{"view_points":null}"#) == nil)
		#expect(try decode(#"{"view_points":[{"from":10,"content":" "},null]}"#) == nil)
		#expect(try decode(#"{"view_points":[]}"#) == [])
		let update = try decode(#"{"view_points":[{"from":3,"content":"Demo"},{"from":4}]}"#)
		#expect(update?.map(\.title) == ["Demo"])
	}

	@Test("OfflineChapterSidecar persists and restores chapters and PlayerChapterStore caches offline folders")
	func offlineSidecarAndStoreRoundtrip() throws {
		let tempDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("SwiftPiliChapters-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }

		// Empty chapters should not write a file
		try OfflineChapterSidecar.saveChapters([], in: tempDir)
		#expect(!FileManager.default.fileExists(atPath: DownloadStore.chaptersURL(in: tempDir).path))
		#expect(OfflineChapterSidecar.loadChapters(in: tempDir).isEmpty)

		// Roundtrip chapters
		let original = sampleChapters
		try OfflineChapterSidecar.saveChapters(original, in: tempDir)
		let loaded = OfflineChapterSidecar.loadChapters(in: tempDir)
		#expect(loaded.count == 3)
		#expect(loaded.map(\.title) == ["Intro", "Main Demo", "Summary"])
		#expect(loaded.map(\.from) == [10, 50, 120])
		#expect(loaded.map(\.to) == [40, 120, 180])
		#expect(loaded[0].imgURL == "https://i0.hdslb.com/bfs/archive/c0.jpg")
		#expect(loaded[2].imgURL == nil)

		// Offline store cache
		let store = PlayerChapterStore()
		let beforeRev = store.revision
		store.recordOffline(loaded, folderURL: tempDir)
		#expect(store.revision == beforeRev + 1)
		#expect(store.offlineChapters(for: tempDir) == loaded)
		store.clear()
		#expect(store.offlineChapters(for: tempDir).isEmpty)
	}

	private func pausedVideo(withChapters: Bool = true) -> PlayerViewModel {
		let player = PlayerViewModel.shared
		player.stop()
		PlayerChapterStore.shared.clear()
		_ = player.claimOwnerLease(owner: "chapter-navigation")
		player.mode = .vod
		player.currentAid = 999_001
		player.currentCid = 999_002
		player.mediaTime = 51
		player.duration = 180
		player.playbackIntent = .pausedByUser
		if withChapters {
			PlayerChapterStore.shared.record(sampleChapters, aid: 999_001, cid: 999_002)
		}
		return player
	}

	private func finish(_ player: PlayerViewModel) {
		player.stop()
		PlayerChapterStore.shared.clear()
	}

	@Test("First offline playback loads chapters from disk with an empty cache")
	func coldOfflineChapters() async throws {
		let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		let video = folder.appendingPathComponent("video.mp4")
		try await writeSyntheticVideoTrack(to: video, width: 160, height: 96, frameCount: 120, fps: 24)
		try OfflineChapterSidecar.saveChapters([
			VideoChapter(id: "intro", title: "Intro", from: 0, to: 2, imgURL: nil),
			VideoChapter(id: "demo", title: "Demo", from: 2, to: 5, imgURL: nil),
		], in: folder)
		let player = PlayerViewModel.shared
		PlayerChapterStore.shared.clear()
		let lease = player.claimOwnerLease(owner: "offline-chapters")
		defer { finish(player) }
		let opened = player.playOffline(
			videoURL: video, audioURL: nil, aid: 770321, cid: 327488, quality: 80, codecs: "avc1",
			durationSeconds: 5, title: "Sample", artist: "Fixture", cover: nil, resumeAt: 0, lease: lease
		)
		try #require(opened)
		let deadline = ContinuousClock.now + .seconds(3)
		while player.videoChapters.isEmpty && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(player.isCurrentOwner(lease))
		#expect(player.videoChapters.map(\.from) == [0, 2])
		#expect(player.videoChapters.map(\.title) == ["Intro", "Demo"])
	}

	private func chapterAction(in menu: UIMenu) -> UIAction? {
		for item in menu.children {
			if let action = item as? UIAction, action.title == String(localized: "Chapters") { return action }
			if let submenu = item as? UIMenu, let action = chapterAction(in: submenu) { return action }
		}
		return nil
	}

	@Test("A visible More menu picks up late chapters and rejects a tap after switching parts")
	func visibleMenuReceivesChapters() async throws {
		let scene = try await activeMessageTestScene(needsKeyWindow: true)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		let player = pausedVideo(withChapters: false)
		let panels = PlayerPanelSelection()
		let button = PlayerMoreUIKitButton(triggerStyle: .playerChrome)
		defer {
			button.contextMenuInteraction?.dismissMenu()
			button.detachSession()
			window.isHidden = true
			previous?.makeKey()
			finish(player)
		}
		PlayerMoreControl(
			player: player, screenLease: player.currentOwnerLease, presentationReceipt: nil,
			fullscreenHostIdentity: nil, onOpenChapters: { panels.present(.sheet(.chapters)) }
		).bindNativeButton(button, panels: PlayerMorePanelController())
		host.view.addSubview(button)
		button.center = host.view.center
		window.makeKeyAndVisible()
		host.view.layoutIfNeeded()
		button.performPrimaryAction()
		let interaction = try #require(button.contextMenuInteraction)
		func visibleMenu(hasChapters: Bool) async throws -> UIMenu {
			let deadline = ContinuousClock.now + .seconds(4)
			var visible: UIMenu?
			while visible == nil && ContinuousClock.now < deadline {
				try await Task.sleep(for: .milliseconds(50))
				guard button.isMenuPresented else { continue }
				interaction.updateVisibleMenu { menu in
					if (chapterAction(in: menu) != nil) == hasChapters { visible = menu }
					return menu
				}
			}
			return try #require(visible)
		}

		let store = PlayerChapterStore.shared
		_ = try await visibleMenu(hasChapters: false)
		store.record(sampleChapters, aid: 999_001, cid: 999_002)
		let loaded = try await visibleMenu(hasChapters: true)
		let original = try #require(chapterAction(in: loaded))
		#expect(original.subtitle == "Main Demo")
		store.record([], aid: 999_001, cid: 999_002)
		_ = try await visibleMenu(hasChapters: false)
		button.sendAction(original)
		#expect(panels.current == nil)

		store.record(sampleChapters, aid: 999_001, cid: 999_002)
		let restored = try await visibleMenu(hasChapters: true)
		let action = try #require(chapterAction(in: restored))
		button.sendAction(action)
		#expect(panels.sheet == .chapters)
		panels.dismiss(panels.current?.id)
		store.record(sampleChapters, aid: 999_001, cid: 999_003)
		player.currentCid = 999_003
		button.sendAction(action)
		#expect(panels.current == nil)
	}

	@Test("Transport readout displays chapter title between timestamps and passes through outside taps")
	func transportReadoutChapterLayoutAndHitTest() {
		let view = PlayerTransportReadoutView(frame: CGRect(x: 0, y: 0, width: 320, height: 18))
		var tapped = false
		let row = PlayerTransportTimeRow(
			player: PlayerViewModel.shared,
			owner: PlayerBottomChromeOwner(owner: "test", lease: nil, sceneID: nil, receipt: nil, hostIdentity: nil),
			gestureDisplay: PlayerGestureDisplay(),
			showNetworkSpeed: false,
			accessibilityEnabled: false,
			localeIdentifier: "en_US",
			accent: .systemPink,
			reduceMotion: true,
			onOpenChapters: { tapped = true }
		)
		view.bind(row)
		view.configure(
			.finite(elapsed: "01:23", duration: "12:34", chapterTitle: "Main Demo"),
			mode: .vod,
			seeking: false,
			reserveHeight: false,
			accent: .systemPink,
			reduceMotion: true
		)
		view.isHidden = false
		view.layoutIfNeeded()

		let button = view.subviews.compactMap { $0 as? UIButton }.first {
			$0.accessibilityIdentifier == "player.transport.chapter"
		}
		#expect(button != nil)
		#expect(button?.isHidden == false)
		#expect(button?.accessibilityValue == "Main Demo")

		if let button {
			let hitInside = view.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil)
			#expect(hitInside === button)
			let hitOutside = view.hitTest(CGPoint(x: view.bounds.maxX - 4, y: view.bounds.midY), with: nil)
			#expect(hitOutside == nil)
			button.sendActions(for: .touchUpInside)
			#expect(tapped)
		}

		// Narrow width hides chapter button without clipping timestamps
		view.frame = CGRect(x: 0, y: 0, width: 96, height: 18)
		view.layoutIfNeeded()
		#expect(button?.isHidden == true)
	}

	@Test("Chapter buttons seek in place, tapping a row closes once and preserves pause")
	func chapterListControllerState() throws {
		let player = pausedVideo()
		defer { finish(player) }
		let controller = PlayerChapterListController(player: player, overlay: false)
		var closes = 0
		controller.onClose = { closes += 1 }
		controller.loadViewIfNeeded()
		controller.view.frame = CGRect(x: 0, y: 0, width: 348, height: 500)
		controller.view.layoutIfNeeded()
		let table = try #require(controller.view.subviews.compactMap { $0 as? UITableView }.first)
		#expect(table.numberOfRows(inSection: 0) == 3)
		let buttons = controller.view.subviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews)
		let next = try #require(buttons.first { $0.accessibilityIdentifier == "player.chapters.next" } as? UIButton)
		let previous = try #require(buttons.first { $0.accessibilityIdentifier == "player.chapters.previous" } as? UIButton)
		next.sendActions(for: .touchUpInside)
		#expect(player.lastSeekRequest == 120)
		#expect(!next.isEnabled)
		previous.sendActions(for: .touchUpInside)
		#expect(player.lastSeekRequest == 50)
		#expect(closes == 0)
		controller.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
		controller.tableView(table, didSelectRowAt: IndexPath(row: 2, section: 0))
		#expect(player.lastSeekRequest == 10)
		#expect(player.playbackIntent == .pausedByUser)
		#expect(closes == 1)
	}

	@Test("An old chapter drawer cannot seek even if another part has identical chapters",
		  arguments: ["part", "session", "owner"])
	func staleDrawer(change: String) async throws {
		let player = pausedVideo()
		defer { finish(player) }
		let controller = PlayerChapterListController(player: player, overlay: true)
		var closes = 0
		controller.onClose = { closes += 1 }
		controller.loadViewIfNeeded()
		defer { controller.detach() }
		let table = try #require(controller.view.subviews.compactMap { $0 as? UITableView }.first)
		let buttons = controller.view.subviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews)
		let next = try #require(buttons.first { $0.accessibilityIdentifier == "player.chapters.next" } as? UIButton)
		switch change {
		case "part":
			PlayerChapterStore.shared.record(sampleChapters, aid: 999_001, cid: 999_003)
			player.currentCid = 999_003
		case "session": player.loadGeneration += 1
		default: _ = player.claimOwnerLease(owner: "another-owner")
		}
		let before = player.lastSeekRequest
		next.sendActions(for: .touchUpInside)
		#expect(player.lastSeekRequest == before)
		controller.tableView(table, didSelectRowAt: IndexPath(row: 1, section: 0))
		#expect(player.lastSeekRequest == before)
		let deadline = ContinuousClock.now + .seconds(1)
		while closes == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
		#expect(closes == 1)
	}

	@Test("The sheet and landscape drawer release their chapter controller", arguments: [false, true])
	func releasesChapterController(overlay: Bool) async throws {
		let player = pausedVideo()
		defer { finish(player) }
		weak var released: PlayerChapterListController?
		autoreleasepool {
			let controller = PlayerChapterListController(player: player, overlay: overlay)
			controller.loadViewIfNeeded()
			released = controller
			controller.detach()
		}
		let deadline = ContinuousClock.now + .seconds(1)
		while released != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
		#expect(released == nil)
	}

	@Test("Option-bracket shortcuts route only with eligible chapters and no text input")
	func chapterShortcuts() async throws {
		let scene = try await activeMessageTestScene(needsKeyWindow: true)
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		let controller = PlayerKeyboardCommandsViewController(scope: .fullscreen, context: nil, coordinator: nil)
		let player = pausedVideo(withChapters: false)
		let wasFullscreen = player.isFullscreen
		defer {
			player.isFullscreen = wasFullscreen
			window.isHidden = true
			previous?.makeKey()
			finish(player)
		}
		let next = NSSelectorFromString("handleNextChapter")
		let back = NSSelectorFromString("handlePreviousChapter")
		for selector in [next, back] {
			#expect(controller.handlesCommandAction(selector))
			#expect(!controller.canPerformAction(selector, withSender: nil))
		}
		player.isFullscreen = true
		window.rootViewController = host
		host.addChild(controller)
		host.view.addSubview(controller.view)
		controller.didMove(toParent: host)
		window.makeKeyAndVisible()
		let commands = try #require(controller.keyCommands)
		#expect(commands.contains { $0.action == next && $0.input == "]" && $0.modifierFlags == .alternate })
		#expect(commands.contains { $0.action == back && $0.input == "[" && $0.modifierFlags == .alternate })
		#expect(!controller.canPerformAction(next, withSender: nil))
		PlayerChapterStore.shared.record(sampleChapters, aid: 999_001, cid: 999_002)
		#expect(controller.canPerformAction(next, withSender: nil))
		#expect(controller.canPerformAction(back, withSender: nil))
		let field = UITextField()
		host.view.addSubview(field)
		try #require(field.becomeFirstResponder())
		#expect(!controller.canPerformAction(next, withSender: nil))
		#expect(!controller.canPerformAction(back, withSender: nil))
		let before = player.lastSeekRequest
		_ = controller.perform(next)
		#expect(player.lastSeekRequest == before)
		field.resignFirstResponder()
		player.mediaTime = 120
		#expect(!controller.canPerformAction(next, withSender: nil))
		#expect(controller.canPerformAction(back, withSender: nil))
		_ = controller.perform(back)
		#expect(player.lastSeekRequest == 50)
		#expect(player.playbackIntent == .pausedByUser)
	}

	@Test("VideoChaptersRailView builds chapter buttons and triggers selection")
	func detailChaptersRailSelection() {
		let rail = VideoChaptersRailView(frame: CGRect(x: 0, y: 0, width: 360, height: 80))
		var selected: VideoChapter?
		rail.configure(
			chapters: sampleChapters,
			horizontalInset: 16,
			accent: .systemPink,
			isPlaybackOwner: { false },
			onSelect: { selected = $0 }
		)
		rail.layoutIfNeeded()

		let fit = rail.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
		#expect(fit.height > 40)

		func findButtons(in view: UIView) -> [UIButton] {
			var result: [UIButton] = []
			for sub in view.subviews {
				if let button = sub as? UIButton { result.append(button) }
				result.append(contentsOf: findButtons(in: sub))
			}
			return result
		}

		let buttons = findButtons(in: rail)
		#expect(buttons.count == 3)
		buttons[1].sendActions(for: .touchUpInside)
		#expect(selected?.id == "c1")
		rail.reset()
	}
}

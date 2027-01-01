import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("Multi-Episode, Queue Drawer, Fullscreen & Mini-Player Sync", .serialized)
@MainActor
struct MultiEpisodeAndQueueSyncTests {

	private final class MockFullscreenPresentation: PlayerFullscreenPresentation {
		var routeIsActive: Bool = true
		var coverage: PlayerPresentationCoverage = .coveredByCurrentHost
		var hasPresentedHost: Bool = true
		var recordedOrientations: [(mask: UIInterfaceOrientationMask, label: String)] = []

		func isCurrentHost(_ identity: UUID) -> Bool { true }

		func reserveHost(
			receipt: PlayerPresentationReceipt,
			transitionCover: PlayerFullscreenTransitionCover?
		) -> Bool {
			true
		}

		func cancelReservedHost(receipt: PlayerPresentationReceipt) {}
		func reconcile() {}

		func applyOrientation(mask: UIInterfaceOrientationMask, label: String) {
			recordedOrientations.append((mask, label))
		}

		func surfaceAttachmentDidChange() {}
		func relinquishForOwnerReplacement() {}
	}

	private static func resetPlayerSharedState(
		originalMiniPlayerPref: Any?,
		originalOrder: PlaybackOrder
	) {
		let vm = PlayerViewModel.shared
		let key = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		vm.isAutonomousQueueAdvanceInFlight = false
		vm.isFullscreen = false
		vm.isInlinePortraitImmersiveActive = false
		vm.fullscreenPresentation = nil
		vm.fullscreenPresentationReceipt = nil
		vm.miniPlayer.clearAll()
		vm.error = nil
		vm.unavailability = nil
		vm.terminalOpenFailure = false
		vm.playbackOrder = originalOrder
		vm.stop(reason: .ownerExit)
		vm.ownerKey = ""
		vm.activeSceneID = nil
		vm.clearAllOutgoingRouteStills()
		if let originalMiniPlayerPref {
			UserDefaults.standard.set(originalMiniPlayerPref, forKey: key)
		} else {
			UserDefaults.standard.removeObject(forKey: key)
		}
	}

	private static func makeOfflineQueueItems(count: Int) -> [PlaybackQueueItem] {
		(0..<count).map { index in
			let downloadID = "dl-\(index + 1)"
			let videoURL = URL(fileURLWithPath: "/tmp/offline-\(index + 1)/video.m4s")
			let audioURL = URL(fileURLWithPath: "/tmp/offline-\(index + 1)/audio.m4s")
			let payload = OfflinePlaybackQueuePayload(
				downloadID: downloadID,
				videoURL: videoURL,
				audioURL: audioURL,
				quality: 80,
				codecs: "hev1",
				durationSeconds: 180 + index * 30,
				isBangumi: false
			)
			return PlaybackQueueItem(
				id: "offline-\(downloadID)",
				aid: 8000 + index,
				cid: 80001 + index,
				bvid: "BV1offline0\(index + 1)",
				title: "Offline Video \(index + 1)",
				artist: "Offline UP",
				coverURL: nil,
				duration: TimeInterval(payload.durationSeconds),
				source: .ugc,
				originRoute: .offlinePlayer(downloadID, zoom: .none),
				originScreenRoute: .offline(.single(downloadID)),
				offlinePayload: payload
			)
		}
	}

	private static func makeUGCItems(count: Int) -> [PlaybackQueueItem] {
		(0..<count).map { index in
			let aid = 9100 + index
			let cid = 91001 + index
			let bvid = "BV1sync000\(index + 1)"
			let videoID: VideoID = .bvid(bvid)
			return PlaybackQueueItem(
				id: "ugc-item-\(aid)-\(cid)",
				aid: aid,
				cid: cid,
				bvid: bvid,
				title: "Episode \(index + 1)",
				artist: "Creator",
				coverURL: "https://example.com/ep-\(index + 1).jpg",
				duration: TimeInterval(120 + index * 20),
				source: .ugc,
				originRoute: .videoDetail(videoID),
				originScreenRoute: .video(videoID)
			)
		}
	}

	// MARK: - 1. Cross-Module Queue Contracts

	@Test func playlistOverlayHeaderOrderAndEditingDone() throws {
		let player = PlayerViewModel.shared
		let queue = PlaybackQueueContext(kind: .playlist(name: "List"),
										 items: Self.makeOfflineQueueItems(count: 3), currentIndex: 1)
		player.setPlaybackQueue(queue)
		let drawer = PlaylistDrawerController(player: player)
		defer { drawer.detach(); player.clearPlaybackQueue() }
		var closes = 0
		drawer.onClose = { closes += 1 }
		drawer.loadViewIfNeeded()
		let navigation = drawer.makeNavigation(overlay: true)
		let root = try #require(navigation.topViewController)
		let header = try #require(root.view.subviews.compactMap { $0 as? UIStackView }.first)
		let items = header.arrangedSubviews
		try #require(items.count == 4)
		#expect((items[0] as? UILabel)?.text == "\(queue.drawerTitle) (2/3)")
		let order = try #require(items[1] as? UIButton)
		#expect(order.showsMenuAsPrimaryAction && order.menu != nil)
		#expect(order.accessibilityValue == queue.playlistOrderMode.label)
		#expect(items[2].accessibilityIdentifier == "playlistDrawer.exit")
		#expect((items[3] as? UIButton)?.accessibilityLabel == String(localized: "Close"))

		drawer.setEditing(true, animated: false)
		#expect(drawer.isEditing)
		let finishEditing = try #require(header.arrangedSubviews.last as? UIButton)
		#expect(finishEditing.currentTitle == String(localized: "Done"))
		finishEditing.sendActions(for: .touchUpInside)
		#expect(!drawer.isEditing && !drawer.tableView.isEditing && closes == 0)
		let close = try #require(header.arrangedSubviews.last as? UIButton)
		close.sendActions(for: .touchUpInside)
		#expect(closes == 1)
	}

	@Test func playlistSheetRestoresNavigationAfterOverlay() throws {
		let player = PlayerViewModel.shared
		player.setPlaybackQueue(.init(kind: .playlist(name: "List"), items: Self.makeOfflineQueueItems(count: 2)))
		defer { player.clearPlaybackQueue() }
		let overlay = PlaylistDrawerController(player: player)
		let landscape = overlay.makeNavigation(overlay: true)
		#expect(landscape.isNavigationBarHidden)
		#expect(landscape.topViewController?.children.first === overlay)
		overlay.detach()

		let drawer = PlaylistDrawerController(player: player)
		defer { drawer.detach() }
		let sheet = drawer.makeNavigation(overlay: false)
		drawer.loadViewIfNeeded()
		#expect(!sheet.isNavigationBarHidden && sheet.topViewController === drawer)
		#expect(drawer.navigationItem.leftBarButtonItem?.action == #selector(PlaylistDrawerController.done))
		let buttons = try #require(drawer.navigationItem.rightBarButtonItems)
		#expect(buttons.count == 2)
		let moreMenu = try #require(buttons.first?.menu)
		let exitAction = moreMenu.children.compactMap { $0 as? UIMenu }.flatMap(\.children)
			.compactMap { $0 as? UIAction }.first { $0.accessibilityIdentifier == "playlistDrawer.exit" }
		#expect(exitAction != nil)
		#expect(buttons.last?.menu != nil)
	}

	@Test func drawerReordersBothDirectionsAndPreservesCurrentItem() {
		let player = PlayerViewModel.shared
		let items = Self.makeOfflineQueueItems(count: 4)
		player.setPlaybackQueue(.init(kind: .offline(name: "Downloads"), items: items, currentIndex: 1))
		let drawer = PlaylistDrawerController(player: player)
		defer { drawer.detach(); player.clearPlaybackQueue() }
		drawer.loadViewIfNeeded()
		drawer.setEditing(true, animated: false)
		let first = IndexPath(row: 0, section: 0)
		let last = IndexPath(row: 3, section: 0)
		#expect(drawer.tableView(drawer.tableView, canMoveRowAt: first))
		drawer.tableView(drawer.tableView, moveRowAt: first, to: last)
		#expect(player.playbackQueue?.items == [items[1], items[2], items[3], items[0]])
		#expect(player.playbackQueue?.currentItem == items[1])
		drawer.tableView(drawer.tableView, moveRowAt: last, to: first)
		#expect(player.playbackQueue?.items == items)
		drawer.tableView(drawer.tableView, commit: .delete, forRowAt: last)
		#expect(player.playbackQueue?.items == Array(items.prefix(3)))
		#expect(player.playbackQueue?.currentItem == items[1])
		drawer.done()
		#expect(!drawer.isEditing)
	}

	@Test func drawerRejectsStaleActionsAndClosesOnceOnSelection() throws {
		let player = PlayerViewModel.shared
		let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PlaylistDrawerTest-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: tempDir) }
		let items: [PlaybackQueueItem] = try (0..<3).map { index in
			let downloadID = "dl-\(index + 1)"
			let videoURL = tempDir.appendingPathComponent("video-\(index + 1).m4s")
			let audioURL = tempDir.appendingPathComponent("audio-\(index + 1).m4s")
			try Data([0x01, 0x02]).write(to: videoURL)
			try Data([0x03, 0x04]).write(to: audioURL)
			let payload = OfflinePlaybackQueuePayload(
				downloadID: downloadID,
				videoURL: videoURL,
				audioURL: audioURL,
				quality: 80,
				codecs: "hev1",
				durationSeconds: 180 + index * 30,
				isBangumi: false
			)
			return PlaybackQueueItem(
				id: "offline-\(downloadID)",
				aid: 8000 + index,
				cid: 80001 + index,
				bvid: "BV1offline0\(index + 1)",
				title: "Offline Video \(index + 1)",
				artist: "Offline UP",
				coverURL: nil,
				duration: TimeInterval(payload.durationSeconds),
				source: .ugc,
				originRoute: .offlinePlayer(downloadID, zoom: .none),
				originScreenRoute: .offline(.single(downloadID)),
				offlinePayload: payload
			)
		}
		let queue = PlaybackQueueContext(kind: .offline(name: "Downloads"), items: items)
		player.setPlaybackQueue(queue)
		let drawer = PlaylistDrawerController(player: player)
		defer { drawer.detach(); player.clearPlaybackQueue() }
		var closed = 0
		var selected: [String] = []
		drawer.onClose = { closed += 1 }
		player.liveQueueItemSelectionHandler = { selected.append($0.id); return true }
		drawer.loadViewIfNeeded()
		let last = IndexPath(row: 2, section: 0)
		let replacement = PlaybackQueueContext(kind: queue.kind, items: items.reversed())
		player.setPlaybackQueue(replacement)
		drawer.tableView(drawer.tableView, commit: .delete, forRowAt: last)
		drawer.tableView(drawer.tableView, didSelectRowAt: last)
		#expect(player.playbackQueue == replacement)
		#expect(selected.isEmpty)
		#expect(closed == 0)
		player.setPlaybackQueue(queue)
		drawer.tableView(drawer.tableView, didSelectRowAt: last)
		drawer.done()
		#expect(selected == [items[2].id])
		#expect(closed == 1)
	}

	@Test func drawerClearsEditingOnReadOnlyQueueAndClosesWhenGone() async {
		let player = PlayerViewModel.shared
		let items = Self.makeOfflineQueueItems(count: 2)
		player.setPlaybackQueue(.init(kind: .playlist(name: "List"), items: items))
		let drawer = PlaylistDrawerController(player: player)
		defer { drawer.detach(); player.clearPlaybackQueue() }
		var closed = 0
		drawer.onClose = { closed += 1 }
		drawer.loadViewIfNeeded()
		drawer.setEditing(true, animated: false)
		#expect(drawer.navigationItem.leftBarButtonItem == nil)
		#expect(drawer.navigationItem.rightBarButtonItems?.count == 1)
		#expect(drawer.navigationItem.rightBarButtonItems?.first?.action == #selector(PlaylistDrawerController.done))
		player.setPlaybackQueue(.init(kind: .bangumiSeason(seasonId: 1), items: items))
		for _ in 0..<20 where drawer.isEditing { await Task.yield() }
		#expect(!drawer.isEditing)
		#expect(drawer.navigationItem.leftBarButtonItem?.action == #selector(PlaylistDrawerController.done))
		#expect(drawer.navigationItem.rightBarButtonItems?.isEmpty == true)
		let first = IndexPath(row: 0, section: 0)
		#expect(!drawer.tableView(drawer.tableView, canEditRowAt: first))
		let cell = drawer.tableView(drawer.tableView, cellForRowAt: first)
		#expect(cell.accessibilityLabel?.hasPrefix(items[0].artist) == true)
		#expect(cell.accessibilityTraits.contains(.selected))
		player.clearPlaybackQueue()
		for _ in 0..<20 where closed == 0 { await Task.yield() }
		#expect(closed == 1)
	}

	@Test("OfflinePlaybackQueuePayload, offline queue kind, drawerTitle, isMutableQueue, and activeDrawerQueue contracts")
	func offlineQueueAndDrawerContracts() throws {
		let payloadA = OfflinePlaybackQueuePayload(
			downloadID: "dl-1",
			videoURL: URL(fileURLWithPath: "/tmp/a/video.m4s"),
			quality: 80,
			codecs: "avc1",
			durationSeconds: 240
		)
		#expect(payloadA.audioURL == nil)
		#expect(payloadA.isBangumi == false)
		#expect(payloadA.seasonId == nil)
		#expect(payloadA.epId == nil)

		let offlineItems = Self.makeOfflineQueueItems(count: 3)
		let offlineQueue = PlaybackQueueContext(
			kind: .offline(name: "Offline Queue"),
			items: offlineItems,
			currentIndex: 0
		)
		#expect(offlineQueue.isOfflineQueue)
		#expect(!offlineQueue.isPlaylist)
		#expect(offlineQueue.isMutableQueue)
		#expect(offlineQueue.offlineQueueName == "Offline Queue")
		#expect(offlineQueue.drawerTitle == "Offline Queue")

		let seasonQueue = PlaybackQueueContext(
			kind: .ugcSeason(seasonId: 77),
			items: Self.makeUGCItems(count: 2),
			currentIndex: 0,
			queueTitle: "Swift Concurrency"
		)
		#expect(!seasonQueue.isPlaylist)
		#expect(!seasonQueue.isOfflineQueue)
		#expect(!seasonQueue.isMutableQueue)
		#expect(seasonQueue.drawerTitle == "Swift Concurrency")

		let untitledParts = PlaybackQueueContext(
			kind: .videoParts(aid: 100),
			items: Self.makeUGCItems(count: 2),
			currentIndex: 0
		)
		#expect(untitledParts.drawerTitle == String(localized: "Episodes"))

		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		_ = vm.claimOwnerLease(owner: "vod-detail-drawer-test")
		vm.setPlaybackQueue(seasonQueue)
		#expect(vm.activePlaylistQueue == nil)
		#expect(vm.activeDrawerQueue == seasonQueue)
		#expect(vm.hasDrawerQueue)

		let singleItemSeason = PlaybackQueueContext(
			kind: .ugcSeason(seasonId: 77),
			items: [Self.makeUGCItems(count: 1)[0]],
			currentIndex: 0
		)
		vm.setPlaybackQueue(singleItemSeason)
		#expect(vm.activeDrawerQueue == nil)
		#expect(!vm.hasDrawerQueue)
	}

	@Test("PlaybackQueueContext.bangumiSeason includes deduplicated sections episodes and sets queueTitle")
	func bangumiSeasonIncludesSectionsAndTitle() throws {
		let json = """
		{
		  "season_id": 4455,
		  "type": 1,
		  "title": "Demo Anime",
		  "cover": "https://example.com/season.jpg",
		  "episodes": [
		    { "id": 101, "aid": 1001, "cid": 10011, "bvid": "BV1ep1", "title": "1", "long_title": "Start" },
		    { "id": 102, "aid": 1002, "cid": 10021, "bvid": "BV1ep2", "title": "2", "long_title": "Next" }
		  ],
		  "sections": [
		    {
		      "id": 9,
		      "title": "PV",
		      "type": 1,
		      "episodes": [
		        { "id": 102, "aid": 1002, "cid": 10021, "bvid": "BV1ep2", "title": "2", "long_title": "Next" },
		        { "id": 201, "aid": 2001, "cid": 20011, "bvid": "BV1pv1", "title": "PV1", "long_title": "Teaser" },
		        { "id": 202, "aid": null, "cid": null, "title": "PV2" }
		      ]
		    }
		  ]
		}
		"""
		let season = try JSONDecoder().decode(PGCSeasonInfo.self, from: Data(json.utf8))
		let queue = try #require(
			PlaybackQueueContext.bangumiSeason(
				season,
				seasonId: 4455,
				currentEpisodeId: 201,
				seasonTitle: "Season 1 Title"
			)
		)
		#expect(queue.items.count == 3)
		#expect(queue.items.map(\.aid) == [1001, 1002, 2001])
		#expect(queue.currentIndex == 2)
		#expect(queue.currentItem?.source == .pgc(epId: 201))
		#expect(queue.queueTitle == "Season 1 Title")
		#expect(queue.drawerTitle == "Season 1 Title")

		let convenienceQueue = try #require(
			PlaybackQueueContext.bangumiSeason(
				season: season,
				currentEpisodeId: 101
			)
		)
		#expect(convenienceQueue.queueTitle == "Demo Anime")
		#expect(convenienceQueue.drawerTitle == "Demo Anime")
	}

	// MARK: - 2. Offline Queue End-Policy, NowPlaying & Mutability

	@Test("Offline mode unlocks NowPlaying track commands, ended auto-advance, Story advance, and queue mutation")
	func offlineQueuePlaybackAndNowPlayingSupport() {
		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		_ = vm.claimOwnerLease(owner: "offline-pager-test")
		vm.mode = .offline
		vm.currentURL = URL(fileURLWithPath: "/tmp/offline-1/video.m4s")
		vm.duration = 180
		vm.isInlinePortraitImmersiveActive = true

		let offlineQueue = PlaybackQueueContext(
			kind: .offline(name: "Downloaded"),
			items: Self.makeOfflineQueueItems(count: 3),
			currentIndex: 1
		)
		vm.setPlaybackQueue(offlineQueue)

		#expect(vm.hasEndedAutoAdvanceTarget)
		#expect(vm.endedNextEpisodeAction != nil)
		#expect(!vm.shouldAutoLoopAtEndInPortraitStory)
		#expect(vm.canPlayNextTrack)
		#expect(vm.canPlayPreviousTrack)

		// Mutable offline queue supports order mode, reorder, and removal.
		vm.setPlaylistOrderMode(.loopList)
		#expect(vm.playbackQueue?.playlistOrderMode == .loopList)
		vm.movePlaylistItems(fromOffsets: IndexSet(integer: 0), toOffset: 3)
		#expect(vm.playbackQueue?.items.last?.id == "offline-dl-1")
		vm.removePlaylistItem(id: "offline-dl-1")
		#expect(vm.playbackQueue?.items.count == 2)

		// Non-mutable UGC season queue ignores reorder/removal/order mutations.
		let seasonQueue = PlaybackQueueContext(
			kind: .ugcSeason(seasonId: 55),
			items: Self.makeUGCItems(count: 3),
			currentIndex: 0
		)
		vm.setPlaybackQueue(seasonQueue)
		vm.movePlaylistItems(fromOffsets: IndexSet(integer: 0), toOffset: 3)
		#expect(vm.playbackQueue?.items.first?.id == seasonQueue.items.first?.id)
		vm.removePlaylistItem(id: seasonQueue.items[2].id)
		#expect(vm.playbackQueue?.items.count == 3)
	}

	@Test("Multi-part queue items enrich NowPlaying artist with part label")
	func multiPartNowPlayingArtistEnrichment() {
		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		_ = vm.claimOwnerLease(owner: "vod-detail-multipart-np")
		vm.mode = .vod
		vm.currentAid = 700
		vm.currentCid = 7002
		vm.currentSource = .ugc

		let part2 = PlaybackQueueItem(
			id: "playlist-part-700-7002",
			aid: 700,
			cid: 7002,
			bvid: "BV1part700",
			title: "Course Video",
			artist: "Uploader",
			source: .ugc,
			originRoute: .videoDetail(.bvid("BV1part700")),
			originScreenRoute: .video(.bvid("BV1part700")),
			partIndex: 2,
			partCount: 3,
			partTitle: "Chapter Two"
		)
		#expect(part2.resolvedNowPlayingArtist == "P2 Chapter Two")

		vm.setPlaybackQueue(PlaybackQueueContext(kind: .playlist(name: "Study"), items: [part2], currentIndex: 0))
		vm.setNowPlaying(title: "Course Video", artist: "Uploader", cover: nil)
		#expect(vm.nowPlayingMeta?.artist == "P2 Chapter Two")
	}

	// MARK: - 3. Fullscreen Live Handler & Orientation Recalculation

	@Test("jumpToDrawerQueueItem and advancePlaybackQueue invoke liveQueueItemSelectionHandler during fullscreen")
	func liveQueueItemSelectionRunsInFullscreen() {
		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		_ = vm.claimOwnerLease(owner: "vod-detail-fs-sync")
		let items = Self.makeUGCItems(count: 3)
		vm.mode = .vod
		vm.currentAid = items[0].aid
		vm.currentCid = items[0].cid
		vm.currentSource = .ugc
		vm.currentURL = URL(string: "https://example.com/ep1.m4s")
		vm.isFullscreen = true

		let queue = PlaybackQueueContext(
			kind: .ugcSeason(seasonId: 99),
			items: items,
			currentIndex: 0,
			queueTitle: "Season"
		)
		var selectedIDs: [String] = []
		vm.setPlaybackQueue(queue)
		vm.liveQueueItemSelectionHandler = { item in
			selectedIDs.append(item.id)
			return true
		}

		#expect(vm.advancePlaybackQueue(by: 1))
		#expect(selectedIDs == [items[1].id])
		#expect(vm.playbackQueue?.currentIndex == 1)

		#expect(vm.jumpToDrawerQueueItem(id: items[2].id))
		#expect(selectedIDs == [items[1].id, items[2].id])
		#expect(vm.playbackQueue?.currentIndex == 2)
	}

	@Test("applyVideoGeometry recalculates fullscreen orientation lock when portrait state changes")
	func fullscreenOrientationRecalculatesOnGeometryChange() {
		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		_ = vm.claimOwnerLease(owner: "vod-detail-orient")
		let mockPresentation = MockFullscreenPresentation()
		vm.fullscreenPresentation = mockPresentation
		vm.mode = .vod
		vm.isFullscreen = true
		vm.isPortraitContent = false
		vm.portraitPropagation = PlayerPortraitPropagationState(
			mode: .vod,
			apiHint: nil,
			initialIsPortrait: false
		)

		vm.applyVideoGeometry(CGSize(width: 1080, height: 1920))
		if DeviceCapability.usesCompactPortraitVideoFraming && DeviceCapability.supportsOrientationLock {
			#expect(vm.isPortraitContent)
			#expect(mockPresentation.recordedOrientations.last?.mask == .portrait)

			vm.applyVideoGeometry(CGSize(width: 1920, height: 1080))
			#expect(!vm.isPortraitContent)
			#expect(mockPresentation.recordedOrientations.last?.mask == .landscape)
		} else {
			#expect(!vm.isPortraitContent)
		}
	}

	// MARK: - 4. UGC Season Queue Reuse & preferredCid Policy

	@Test("UGCSeasonInlineSelectionPolicy and reusableExistingQueue preserve cross-part resume and drop stale expanded parts")
	func ugcSeasonPreferredCidAndQueueReuse() throws {
		let ep1JSON = """
		{
		  "aid": 5001,
		  "bvid": "BV1ep1",
		  "cid": 50011,
		  "title": "Ep 1 Multi-Part",
		  "desc": "",
		  "pic": "https://example.com/1.jpg",
		  "duration": 300,
		  "pubdate": 1700000000,
		  "owner": { "mid": 9, "name": "UP", "face": "" },
		  "stat": { "view": 10, "danmaku": 1, "reply": 1, "favorite": 1, "coin": 1, "share": 1, "like": 1 },
		  "pages": [
		    { "cid": 50011, "page": 1, "part": "P1", "duration": 150 },
		    { "cid": 50012, "page": 2, "part": "P2", "duration": 150 }
		  ],
		  "ugc_season": {
		    "id": 99,
		    "title": "Series",
		    "sections": [
		      {
		        "id": 1,
		        "title": "Main",
		        "episodes": [
		          { "id": 1, "aid": 5001, "bvid": "BV1ep1", "cid": 50011, "title": "Ep 1 P1" },
		          { "id": 2, "aid": 5001, "bvid": "BV1ep1", "cid": 50012, "title": "Ep 1 P2" },
		          { "id": 3, "aid": 5002, "bvid": "BV1ep2", "cid": 50021, "title": "Ep 2 Single" }
		        ]
		      }
		    ]
		  }
		}
		"""
		let ep2JSON = """
		{
		  "aid": 5002,
		  "bvid": "BV1ep2",
		  "cid": 50021,
		  "title": "Ep 2 Single",
		  "desc": "",
		  "pic": "https://example.com/2.jpg",
		  "duration": 180,
		  "pubdate": 1700000000,
		  "owner": { "mid": 9, "name": "UP", "face": "" },
		  "stat": { "view": 10, "danmaku": 1, "reply": 1, "favorite": 1, "coin": 1, "share": 1, "like": 1 },
		  "pages": [
		    { "cid": 50021, "page": 1, "part": "Main", "duration": 180 }
		  ],
		  "ugc_season": {
		    "id": 99,
		    "title": "Series",
		    "sections": [
		      {
		        "id": 1,
		        "title": "Main",
		        "episodes": [
		          { "id": 1, "aid": 5001, "bvid": "BV1ep1", "cid": 50011, "title": "Ep 1 P1" },
		          { "id": 2, "aid": 5001, "bvid": "BV1ep1", "cid": 50012, "title": "Ep 1 P2" },
		          { "id": 3, "aid": 5002, "bvid": "BV1ep2", "cid": 50021, "title": "Ep 2 Single" }
		        ]
		      }
		    ]
		  }
		}
		"""

		let ep1Info = try JSONDecoder().decode(VideoInfo.self, from: Data(ep1JSON.utf8))
		let ep2Info = try JSONDecoder().decode(VideoInfo.self, from: Data(ep2JSON.utf8))
		let season = try #require(ep1Info.ugcSeason)
		let episodes = season.allEpisodes

		// Selecting single-entry EP2 with season context passes preferredCid == nil to allow cross-part/Stein resume.
		let ep2Action = UGCSeasonInlineSelectionPolicy.resolveSelection(
			episode: episodes[2],
			currentVideoInfo: ep1Info,
			currentCid: 50011,
			fallbackOwnerName: ep1Info.owner.name,
			season: season
		)
		if case .switchVideoInline(_, let preferredCid) = ep2Action {
			#expect(preferredCid == nil)
		} else {
			Issue.record("Expected .switchVideoInline for EP2")
		}

		// Selecting multi-cid EP1 P2 from EP2 passes preferredCid == 50012.
		let ep1P2Action = UGCSeasonInlineSelectionPolicy.resolveSelection(
			episode: episodes[1],
			currentVideoInfo: ep2Info,
			currentCid: 50021,
			fallbackOwnerName: ep2Info.owner.name,
			season: season
		)
		if case .switchVideoInline(_, let preferredCid) = ep1P2Action {
			#expect(preferredCid == 50012)
		} else {
			Issue.record("Expected .switchVideoInline for EP1 P2")
		}

		// Queue built on multi-part EP1 sets part metadata and deduplicates expanded EP1 pages.
		let ep1Queue = try #require(
			PlaybackQueueContext.ugcSeason(
				season,
				info: ep1Info,
				videoID: .bvid(ep1Info.bvid),
				currentCid: 50011
			)
		)
		#expect(ep1Queue.queueTitle == "Series")
		#expect(ep1Queue.items.count == 3)
		#expect(ep1Queue.items[0].partIndex == 1)
		#expect(ep1Queue.items[0].partCount == 2)
		#expect(ep1Queue.items[0].partTitle == "P1")
		#expect(ep1Queue.items[1].partIndex == 2)
		#expect(ep1Queue.items[1].partCount == 2)
		#expect(ep1Queue.items[0].preferredCid(in: ep1Queue) == 50011)
		#expect(ep1Queue.items[2].preferredCid(in: ep1Queue) == nil)

		// Switching to single-part EP2 must NOT reuse EP1's expanded queue (drops stale EP1 multi-part items).
		let detailVM = VideoDetailViewModel()
		#expect(detailVM.reusableExistingQueue(ep1Queue, info: ep2Info, cid: 50021) == nil)
	}

	// MARK: - 5. Mini-Player & AppCoordinator Inline / Auto-Advance Route Identity Sync

	@Test("AppCoordinator and InAppMiniPlayerState preserve inline EP2 across pop/return and auto-advanced EP3 across tab switches")
	func miniPlayerAndAppCoordinatorEpisodeIdentitySync() {
		let vm = PlayerViewModel.shared
		let prefKey = PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey
		let originalPref = UserDefaults.standard.object(forKey: prefKey)
		let originalOrder = vm.playbackOrder
		Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		UserDefaults.standard.set(true, forKey: prefKey)
		defer {
			Self.resetPlayerSharedState(originalMiniPlayerPref: originalPref, originalOrder: originalOrder)
		}

		let coordinator = AppCoordinator(playbackHookProvider: { vm })
		let ep1Target = VideoRouteTarget(videoID: .bvid("BV1ep0001"))
		let ep2Target = VideoRouteTarget(videoID: .bvid("BV1ep0002"))
		let ep3Target = VideoRouteTarget(videoID: .bvid("BV1ep0003"))

		// Scenario A: Open EP1 -> switch inline to EP2 -> pop into mini-player -> tap mini-player returns to EP2.
		#expect(coordinator.navigateToVideo(ep1Target))
		coordinator.settleVideoNavigation(ep1Target.videoID)
		let pos = coordinator.playerRoutePosition(for: .videoDetail(ep1Target))
		let leaseA = vm.claimOwnerLease(owner: "vod-detail-scenario-a")
		vm.mode = .vod
		vm.currentAid = 2002
		vm.currentCid = 20021
		vm.currentBvid = "BV1ep0002"
		vm.currentSource = .ugc
		vm.currentURL = URL(string: "https://example.com/ep2.m4s")
		vm.playbackTerminalState = .active
		vm.playbackIntent = .playing
		vm.isPlaying = true

		coordinator.updateInlineVideoTarget(ep2Target, forBaseVideoID: ep1Target.videoID, at: pos)

		// Comment navigation anchor targeting inline EP2 is recognized and consumable.
		let anchor = CommentAnchor(videoID: ep2Target.videoID, oid: 2002, rpid: 77, rootRpid: nil)
		coordinator.navigate(to: anchor)
		if let pending = coordinator.pendingCommentNavigation {
			#expect(coordinator.consumeCommentNavigation(pending, for: ep2Target.videoID))
		} else {
			Issue.record("Expected pendingCommentNavigation for inline EP2")
		}

		coordinator.goBack()
		#expect(vm.isMiniPlayerActive)
		#expect(vm.miniPlayer.activeSession?.originScreenRoute == .video(ep2Target.videoID))
		#expect(vm.miniPlayer.activeSession?.mountedOriginScreenRoute == nil)

		if let sessionA = vm.miniPlayer.activeSession {
			coordinator.restoreFromMiniPlayer(sessionA)
		}
		#expect(coordinator.stack(for: .home).last == .videoDetail(ep2Target.withoutZoom))
		#expect(vm.miniPlayer.returnHandoff?.aid == 2002)
		#expect(vm.miniPlayer.returnHandoff?.cid == 20021)

		// Clean up for Scenario B.
		vm.miniPlayer.clearAll()
		vm.stop(reason: .ownerExit)
		coordinator.goHome()

		// Scenario B: Open EP1 on .home -> switch tab to .mine -> mini-player auto-advances to EP3 ->
		// tapping mini-player switches back to .home without duplicate push and without killing EP3.
		#expect(coordinator.navigateToVideo(ep1Target))
		coordinator.settleVideoNavigation(ep1Target.videoID)
		let leaseB = vm.claimOwnerLease(owner: "vod-detail-scenario-b")
		vm.mode = .vod
		vm.currentAid = 1001
		vm.currentCid = 10011
		vm.currentBvid = "BV1ep0001"
		vm.currentSource = .ugc
		vm.currentURL = URL(string: "https://example.com/ep1.m4s")
		vm.playbackTerminalState = .active
		vm.playbackIntent = .playing
		vm.isPlaying = true

		coordinator.selectedTab = .mine
		#expect(vm.isMiniPlayerActive)
		#expect(vm.miniPlayer.activeSession?.mountedOriginScreenRoute == .video(ep1Target.videoID))

		// Simulate autonomous queue advance to EP3 while on .mine.
		vm.currentAid = 3003
		vm.currentCid = 30031
		vm.currentBvid = "BV1ep0003"
		vm.miniPlayer.updateActiveSession(
			matching: leaseB,
			title: "EP3",
			coverURL: nil,
			originRoute: .videoDetail(ep3Target),
			originScreenRoute: .video(ep3Target.videoID)
		)
		#expect(vm.miniPlayer.activeSession?.originScreenRoute == .video(ep3Target.videoID))
		#expect(vm.miniPlayer.activeSession?.mountedOriginScreenRoute == .video(ep1Target.videoID))

		if let sessionB = vm.miniPlayer.activeSession {
			coordinator.restoreFromMiniPlayer(sessionB)
		}
		#expect(coordinator.selectedTab == .home)
		#expect(coordinator.stack(for: .home).count == 1)
		#expect(coordinator.stack(for: .mine).isEmpty)
		#expect(vm.miniPlayer.returnHandoff?.aid == 3003)
		#expect(vm.miniPlayer.returnHandoff?.cid == 30031)
		#expect(vm.isCurrentOwner(leaseB))
		_ = leaseA
	}

	// MARK: - 6. AI Summary Cross-Part Seek Policy

	@Test("VideoAISummarySeekPolicy resolves same-part seek and cross-part switch-and-seek accurately")
	func aiSummaryCrossPartSeekPolicy() {
		let samePart = VideoAISummarySeekPolicy.resolvedSeekAction(
			45,
			playerMode: .vod,
			playerAid: 100,
			playerCid: 1001,
			hasCurrentURL: true,
			playerDuration: 120,
			targetAid: 100,
			targetCid: 1001,
			targetPartDuration: 120,
			availablePartCids: [1001, 1002]
		)
		#expect(samePart == .seekCurrent(45))

		let crossPart = VideoAISummarySeekPolicy.resolvedSeekAction(
			90,
			playerMode: .vod,
			playerAid: 100,
			playerCid: 1001,
			hasCurrentURL: true,
			playerDuration: 120,
			targetAid: 100,
			targetCid: 1002,
			targetPartDuration: 200,
			availablePartCids: [1001, 1002]
		)
		#expect(crossPart == .switchPartAndSeek(cid: 1002, timestamp: 90))

		let outOfRange = VideoAISummarySeekPolicy.resolvedSeekAction(
			250,
			playerMode: .vod,
			playerAid: 100,
			playerCid: 1001,
			hasCurrentURL: true,
			playerDuration: 120,
			targetAid: 100,
			targetCid: 1002,
			targetPartDuration: 200,
			availablePartCids: [1001, 1002]
		)
		#expect(outOfRange == nil)

		let unknownPart = VideoAISummarySeekPolicy.resolvedSeekAction(
			30,
			playerMode: .vod,
			playerAid: 100,
			playerCid: 1001,
			hasCurrentURL: true,
			playerDuration: 120,
			targetAid: 100,
			targetCid: 9999,
			targetPartDuration: 200,
			availablePartCids: [1001, 1002]
		)
		#expect(unknownPart == nil)
	}
}

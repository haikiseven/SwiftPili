import Foundation
import SwiftData
import Testing
@testable import SwiftPili

@Suite("Offline Playlist Playback Workbench & Autonomous Queue", .serialized)
@MainActor
struct OfflinePlaylistPlaybackTests {

    private static func makeTempDownloadFolder(
        prefix: String = "offline-playlist-test",
        includeAudio: Bool = false,
        includeDanmaku: Bool = false
    ) throws -> (folderName: String, folderURL: URL) {
        let folderName = "\(prefix)-\(UUID().uuidString)"
        let folderURL = DownloadStore.downloadsDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 256).write(
            to: folderURL.appendingPathComponent("video.m4s"),
            options: .atomic
        )
        if includeAudio {
            try Data(repeating: 0xBB, count: 128).write(
                to: folderURL.appendingPathComponent("audio.m4s"),
                options: .atomic
            )
        }
        if includeDanmaku {
            try OfflineDanmakuSidecar.saveSegment(Data([0x0A, 0x02, 0x08, 0x01]), segmentIndex: 1, in: folderURL)
        }
        return (folderName, folderURL)
    }

    private static func makeDownloadedVideo(
        aid: Int,
        bvid: String,
        cid: Int,
        title: String,
        ownerName: String,
        folderName: String,
        durationSeconds: Int = 300,
        hasSeparateAudio: Bool = false,
        resumePositionSeconds: Int = 0,
        isBangumi: Bool? = nil,
        seasonId: Int? = nil,
        seasonTitle: String? = nil,
        epId: Int? = nil,
        partIndex: Int? = nil,
        partTitle: String? = nil
    ) -> DownloadedVideo {
        let video = DownloadedVideo(
            aid: aid,
            bvid: bvid,
            cid: cid,
            title: title,
            coverURL: "https://example.com/\(cid).jpg",
            ownerName: ownerName,
            durationSeconds: durationSeconds,
            qualityCode: 80,
            qualityLabel: "1080P",
            codecs: "avc1.640028",
            folderName: folderName,
            hasSeparateAudio: hasSeparateAudio,
            fileSizeBytes: 12_345_678
        )
        video.resumePositionSeconds = resumePositionSeconds
        video.isBangumi = isBangumi
        video.seasonId = seasonId
        video.seasonTitle = seasonTitle
        video.epId = epId
        video.partIndex = partIndex
        video.partTitle = partTitle
        return video
    }

    // MARK: - 1. OfflinePortraitPagingContext Extensions

    @Test("OfflinePortraitPagingContext supports queueTitle normalization and updatingSelectedID")
    func offlinePortraitPagingContextQueueTitleAndUpdatingSelectedID() throws {
        let itemA = OfflinePortraitPagingItem(downloadID: "BV1A_1", preview: .init(title: "Video A"))
        let itemB = OfflinePortraitPagingItem(downloadID: "BV1B_2", preview: .init(title: "Video B"))
        let itemC = OfflinePortraitPagingItem(downloadID: "BV1C_3", preview: .init(title: "Video C"))

        let defaultContext = try #require(
            OfflinePortraitPagingContext(items: [itemA, itemB], selectedID: "BV1A_1")
        )
        #expect(defaultContext.queueTitle == nil)
        #expect(defaultContext.initialIndex == 0)

        let whitespaceTitleContext = try #require(
            OfflinePortraitPagingContext(items: [itemA, itemB], selectedID: "BV1B_2", queueTitle: "   ")
        )
        #expect(whitespaceTitleContext.queueTitle == nil)
        #expect(whitespaceTitleContext.initialIndex == 1)

        let namedContext = try #require(
            OfflinePortraitPagingContext(
                items: [itemA, itemB, itemC],
                selectedID: "BV1A_1",
                queueTitle: "  UP Channel  "
            )
        )
        #expect(namedContext.queueTitle == "UP Channel")
        #expect(namedContext.initialIndex == 0)

        let movedToC = namedContext.updatingSelectedID("BV1C_3")
        #expect(movedToC.initialIndex == 2)
        #expect(movedToC.items == namedContext.items)
        #expect(movedToC.queueTitle == "UP Channel")

        let unchanged = namedContext.updatingSelectedID("NON_EXISTENT")
        #expect(unchanged == namedContext)
    }

    // MARK: - 2. PlayerMoreSheetPolicy Offline UIMenu Support

    @Test("PlayerMoreSheetPolicy exposes Speed and Subtitles in offline UIMenu while omitting Cast and Resolution")
    func moreMenuExposesOfflinePlaybackControls() {
        let offlineContext = PlayerMoreSheetContext(
            mode: .offline,
            isPortraitFullscreen: true,
            canCreateGIF: true,
            hasAvailableQualities: true
        )
        let offlineItems = PlayerMoreSheetPolicy.playbackItems(for: offlineContext)
        #expect(offlineItems.contains(.playbackSpeed))
        #expect(offlineItems.contains(.subtitles))
        #expect(!offlineItems.contains(.resolution))
        #expect(!PlayerMoreSheetPolicy.topActions(for: offlineContext).contains(.castToTV))

        let liveContext = PlayerMoreSheetContext(mode: .live)
        #expect(!PlayerMoreSheetPolicy.playbackItems(for: liveContext).contains(.playbackSpeed))
        #expect(!PlayerMoreSheetPolicy.playbackItems(for: liveContext).contains(.subtitles))
    }

    // MARK: - 3. OfflinePlaylistOrderOption Mapping

    @Test("OfflinePlaylistOrderOption maps PlaybackOrder.loopOne and PlaylistOrderMode accurately")
    func orderOptionMapping() {
        #expect(
            OfflinePlaylistOrderOption.current(playbackOrder: .loopOne, playlistOrderMode: .sequential) == .loopOne
        )
        #expect(
            OfflinePlaylistOrderOption.current(playbackOrder: .loopOne, playlistOrderMode: .shuffle) == .loopOne
        )
        #expect(
            OfflinePlaylistOrderOption.current(playbackOrder: .playNext, playlistOrderMode: .sequential) == .sequential
        )
        #expect(
            OfflinePlaylistOrderOption.current(playbackOrder: .playNext, playlistOrderMode: .loopList) == .loopList
        )
        #expect(
            OfflinePlaylistOrderOption.current(playbackOrder: .playNext, playlistOrderMode: .shuffle) == .shuffle
        )
        #expect(OfflinePlaylistOrderOption.loopOne.playlistOrderMode == nil)
        #expect(OfflinePlaylistOrderOption.sequential.playlistOrderMode == .sequential)
        #expect(OfflinePlaylistOrderOption.loopList.playlistOrderMode == .loopList)
        #expect(OfflinePlaylistOrderOption.shuffle.playlistOrderMode == .shuffle)
    }

    // MARK: - 4. Original Video / Bangumi Routing Bugfix

    @Test("OfflineOriginalVideoDestination routes bangumi to bangumiDetail or ep resolution instead of UGC")
    func originalDestinationRoutesBangumiSafely() {
        #expect(OfflineOriginalVideoDestination.parsedEpisodeID(from: "ep12345") == 12345)
        #expect(OfflineOriginalVideoDestination.parsedEpisodeID(from: "EP99") == 99)
        #expect(OfflineOriginalVideoDestination.parsedEpisodeID(from: "ep0") == nil)
        #expect(OfflineOriginalVideoDestination.parsedEpisodeID(from: "epabc") == nil)
        #expect(OfflineOriginalVideoDestination.parsedEpisodeID(from: "BV1xx411c7mD") == nil)

        let withSeason = OfflineOriginalVideoDestination.resolve(
            isBangumi: true,
            seasonId: 42100,
            epId: 778899,
            bvid: "ep778899",
            aid: 1001,
            title: "Anime EP 1",
            coverURL: "",
            ownerName: "Anime Title",
            durationSeconds: 1440
        )
        #expect(withSeason == .bangumiSeason(42100))

        let withEpIdOnly = OfflineOriginalVideoDestination.resolve(
            isBangumi: true,
            seasonId: nil,
            epId: 778899,
            bvid: "ep778899",
            aid: 1001,
            title: "Anime EP 1",
            coverURL: "",
            ownerName: "Anime Title",
            durationSeconds: 1440
        )
        #expect(withEpIdOnly == .bangumiEpisode(778899))

        let withEpPrefixedBvidOnly = OfflineOriginalVideoDestination.resolve(
            isBangumi: true,
            seasonId: nil,
            epId: nil,
            bvid: "ep554433",
            aid: 0,
            title: "Legacy Bangumi",
            coverURL: "",
            ownerName: "Anime Title",
            durationSeconds: 1440
        )
        #expect(withEpPrefixedBvidOnly == .bangumiEpisode(554433))

        let unresolvableBangumi = OfflineOriginalVideoDestination.resolve(
            isBangumi: true,
            seasonId: nil,
            epId: nil,
            bvid: "",
            aid: 1001,
            title: "Unknown Bangumi",
            coverURL: "",
            ownerName: "Anime Title",
            durationSeconds: 1440
        )
        #expect(unresolvableBangumi == nil)

        let regularUGC = OfflineOriginalVideoDestination.resolve(
            isBangumi: false,
            seasonId: nil,
            epId: nil,
            bvid: "BV1ab411c7mD",
            aid: 2002,
            title: "Regular Video",
            coverURL: "https://example.com/v.jpg",
            ownerName: "Creator",
            durationSeconds: 600
        )
        if case .video(let target) = regularUGC {
            #expect(target.videoID == .bvid("BV1ab411c7mD"))
        } else {
            Issue.record("Expected regular UGC video to resolve to .video")
        }
    }

    // MARK: - 5. Queue Construction, Naming, Reuse & Mini-Player Context Derivation

    @Test("OfflinePlaybackQueuePolicy builds offline queues, resolves titles, and checks safe reuse")
    func queueConstructionNamingAndReuse() throws {
        let f1 = try Self.makeTempDownloadFolder(prefix: "q1")
        let f2 = try Self.makeTempDownloadFolder(prefix: "q2")
        let f3 = try Self.makeTempDownloadFolder(prefix: "q3")
        defer {
            try? FileManager.default.removeItem(at: f1.folderURL)
            try? FileManager.default.removeItem(at: f2.folderURL)
            try? FileManager.default.removeItem(at: f3.folderURL)
        }

        let v1 = Self.makeDownloadedVideo(
            aid: 500, bvid: "BV1multi001", cid: 11,
            title: "Course P1", ownerName: "TechUP", folderName: f1.folderName,
            isBangumi: false, partIndex: 1, partTitle: "Intro"
        )
        let v2 = Self.makeDownloadedVideo(
            aid: 500, bvid: "BV1multi001", cid: 12,
            title: "Course P2", ownerName: "TechUP", folderName: f2.folderName,
            isBangumi: false, partIndex: 2, partTitle: "Deep Dive"
        )
        let v3 = Self.makeDownloadedVideo(
            aid: 600, bvid: "ep90001", cid: 13,
            title: "Anime EP 1", ownerName: "Show", folderName: f3.folderName,
            isBangumi: true, seasonId: 888, seasonTitle: "Show Season 1", epId: 90001
        )

        let upPaging = try #require(
            OfflinePortraitPagingContext(
                items: [
                    .init(downloadID: v1.id, preview: .init(title: v1.title)),
                    .init(downloadID: v2.id, preview: .init(title: v2.title)),
                ],
                selectedID: v2.id
            )
        )
        let upQueue = try #require(
            OfflinePlaybackQueuePolicy.makeQueueContext(
                pagingContext: upPaging,
                validVideos: [v1, v2],
                selectedDownloadID: v2.id,
                orderMode: .loopList
            )
        )
        #expect(upQueue.isOfflineQueue)
        #expect(upQueue.isMutableQueue)
        #expect(upQueue.offlineQueueName == "TechUP")
        #expect(upQueue.currentIndex == 1)
        #expect(upQueue.playlistOrderMode == .loopList)
        #expect(upQueue.items[0].partCount == 2)
        #expect(upQueue.items[0].partBadge == "P1/2")
        #expect(upQueue.items[0].offlinePayload?.downloadID == v1.id)

        // Reuse succeeds for same set, reordered set, and subset (after removal)
        #expect(OfflinePlaybackQueuePolicy.canReuseExistingQueue(upQueue, for: upPaging))
        let reordered = upQueue.movingItems(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(OfflinePlaybackQueuePolicy.canReuseExistingQueue(reordered, for: upPaging))
        let (subsetQueue, _) = upQueue.removingItem(id: v1.id)
        #expect(OfflinePlaybackQueuePolicy.canReuseExistingQueue(subsetQueue, for: upPaging))

        // Reuse fails when opening a single-item context while a multi-item queue exists
        let singlePaging = OfflinePortraitPagingContext.single(v1.id)
        #expect(!OfflinePlaybackQueuePolicy.canReuseExistingQueue(upQueue, for: singlePaging))

        // Bangumi queue item clears fake "ep..." bvid and records bangumi payload metadata
        let bangumiPaging = try #require(
            OfflinePortraitPagingContext(
                items: [.init(downloadID: v3.id, preview: .init(title: v3.title))],
                selectedID: v3.id,
                queueTitle: "My Anime Queue"
            )
        )
        let bangumiQueue = try #require(
            OfflinePlaybackQueuePolicy.makeQueueContext(
                pagingContext: bangumiPaging,
                validVideos: [v3],
                selectedDownloadID: v3.id,
                orderMode: .sequential
            )
        )
        #expect(bangumiQueue.offlineQueueName == "My Anime Queue")
        #expect(bangumiQueue.items[0].bvid == nil)
        #expect(bangumiQueue.items[0].artist == "Show Season 1")
        #expect(bangumiQueue.items[0].offlinePayload?.isBangumi == true)
        #expect(bangumiQueue.items[0].offlinePayload?.seasonId == 888)
        #expect(bangumiQueue.items[0].offlinePayload?.epId == 90001)
    }

    // MARK: - 6. Autonomous Offline Queue Playback, Resume & Mini-Player Origin Sync

    @Test("playOfflineFromQueueItem reads OfflineProgressStore resume, registers danmaku, and syncs mini-player route")
    func autonomousOfflineQueuePlaybackAndMiniPlayerSync() throws {
        let f1 = try Self.makeTempDownloadFolder(prefix: "auto1", includeDanmaku: true)
        let f2 = try Self.makeTempDownloadFolder(prefix: "auto2", includeDanmaku: true)
        defer {
            try? FileManager.default.removeItem(at: f1.folderURL)
            try? FileManager.default.removeItem(at: f2.folderURL)
        }

        let v1 = Self.makeDownloadedVideo(
            aid: 7001, bvid: "BV1auto0001", cid: 8001,
            title: "Track One", ownerName: "OfflineUP", folderName: f1.folderName,
            durationSeconds: 300, resumePositionSeconds: 0, isBangumi: false
        )
        let v2 = Self.makeDownloadedVideo(
            aid: 7002, bvid: "BV1auto0002", cid: 8002,
            title: "Track Two", ownerName: "OfflineUP", folderName: f2.folderName,
            durationSeconds: 300, resumePositionSeconds: 65, isBangumi: false
        )

        let schema = Schema([DownloadedVideo.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        container.mainContext.insert(v1)
        container.mainContext.insert(v2)
        try container.mainContext.save()

        let previousContainer = OfflineProgressStore.shared.container
        let previousResumePref = PlayerPlaybackPreferences.resumePlayback
        OfflineProgressStore.shared.container = container
        defer {
            OfflineProgressStore.shared.container = previousContainer
            PlayerPlaybackPreferences.resumePlayback = previousResumePref
        }

        let player = PlayerViewModel.shared
        let owner = "offline-pager-test-\(UUID().uuidString)"
        let lease = player.claimOwnerLease(owner: owner)
        defer {
            InAppMiniPlayerState.shared.clearAll()
            player.clearPlaybackQueue()
            _ = player.endOwnerPlayback(lease: lease)
            DanmakuSegmentStore.unregisterOfflineDirectory(forOID: v1.cid, matching: f1.folderURL)
            DanmakuSegmentStore.unregisterOfflineDirectory(forOID: v2.cid, matching: f2.folderURL)
        }

        PlayerPlaybackPreferences.resumePlayback = false
        #expect(player.storedOfflineResumePosition(downloadID: v2.id, aid: v2.aid, cid: v2.cid) == 0)

        PlayerPlaybackPreferences.resumePlayback = true
        #expect(player.storedOfflineResumePosition(downloadID: v2.id, aid: v2.aid, cid: v2.cid) == 65)

        let pagingContext = try #require(
            OfflinePortraitPagingContext(
                items: [
                    .init(downloadID: v1.id, preview: .init(title: v1.title)),
                    .init(downloadID: v2.id, preview: .init(title: v2.title)),
                ],
                selectedID: v1.id,
                queueTitle: "Commute Mix"
            )
        )
        let queue = try #require(
            OfflinePlaybackQueuePolicy.makeQueueContext(
                pagingContext: pagingContext,
                validVideos: [v1, v2],
                selectedDownloadID: v1.id,
                orderMode: .sequential
            )
        )
        player.setPlaybackQueue(queue)

        InAppMiniPlayerState.shared.activate(
            InAppMiniPlayerSession(
                originRoute: .offlinePager(pagingContext, zoom: .none),
                originScreenRoute: .offline(pagingContext),
                originPosition: nil,
                ownerLease: lease,
                title: v1.title,
                coverURL: v1.coverURL,
                mode: .offline,
                isPortrait: false
            )
        )

        let item2 = queue.items[1]
        let payload2 = try #require(item2.offlinePayload)
        player.playbackQueue = queue.selecting(id: item2.id)?.0
        player.playOfflineFromQueueItem(item2, payload: payload2)

        #expect(player.mode == .offline)
        #expect(player.offlineAsset?.cid == v2.cid)
        #expect(player.nowPlayingMeta?.title == v2.title)
        #expect(player.nowPlayingMeta?.artist == v2.ownerName)
        #expect(DanmakuSegmentStore.offlineDirectory(forOID: v2.cid) == f2.folderURL)
        #expect(player.playbackQueue?.isOfflineQueue == true)
        #expect(player.onPreviousEpisode != nil)

        let activeMini = try #require(InAppMiniPlayerState.shared.activeSession)
        #expect(activeMini.title == v2.title)
        if case .offlinePager(let updatedContext, _) = activeMini.originRoute {
            #expect(updatedContext.initialIndex == 1)
            #expect(updatedContext.items[updatedContext.initialIndex].downloadID == v2.id)
            #expect(updatedContext.queueTitle == "Commute Mix")
        } else {
            Issue.record("Expected mini-player originRoute to update to .offlinePager pointing at Track Two")
        }
    }
}

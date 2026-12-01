import Foundation
import SwiftData
import Testing
@testable import SwiftPili

@Suite("Offline Uploader Grouping, Metadata Backfill & Series Sorting", .serialized)
@MainActor
struct OfflineUploaderGroupingAndMetadataTests {

    private static func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([DownloadedVideo.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private static func makeVideo(
        aid: Int = 1001,
        bvid: String = "BV1test0001",
        cid: Int = 2001,
        title: String = "Sample Video",
        ownerName: String = "Creator A",
        durationSeconds: Int = 300,
        fileSizeBytes: Int64 = 50_000_000,
        resumePositionSeconds: Int = 0,
        addedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        ownerMid: Int? = nil,
        ownerAvatarURL: String? = nil,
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
            coverURL: "https://example.com/cover.jpg",
            ownerName: ownerName,
            durationSeconds: durationSeconds,
            qualityCode: 80,
            qualityLabel: "1080P",
            codecs: "avc1",
            folderName: "\(bvid)_\(cid)",
            hasSeparateAudio: true,
            fileSizeBytes: fileSizeBytes,
            addedAt: addedAt,
            ownerMid: ownerMid,
            ownerAvatarURL: ownerAvatarURL,
            isBangumi: isBangumi,
            seasonId: seasonId,
            seasonTitle: seasonTitle,
            epId: epId,
            partIndex: partIndex,
            partTitle: partTitle
        )
        video.resumePositionSeconds = resumePositionSeconds
        return video
    }

    private nonisolated static func makeSampleVideoInfo(
        aid: Int,
        bvid: String,
        ownerMid: Int,
        ownerName: String,
        ownerFace: String,
        pages: [(cid: Int, page: Int, part: String, duration: Int)]
    ) throws -> VideoInfo {
        let primaryCid = pages.first?.cid ?? 1
        let pageJSON = pages.map { page in
            """
            {"cid": \(page.cid), "page": \(page.page), "part": "\(page.part)", "duration": \(page.duration)}
            """
        }.joined(separator: ",")
        let json = """
        {
          "aid": \(aid),
          "bvid": "\(bvid)",
          "cid": \(primaryCid),
          "title": "Swift Concurrency Course",
          "desc": "",
          "pic": "https://example.com/cover.jpg",
          "duration": 900,
          "pubdate": 1700000000,
          "owner": {"mid": \(ownerMid), "name": "\(ownerName)", "face": "\(ownerFace)"},
          "stat": {"view": 1000, "danmaku": 50, "reply": 20, "favorite": 10, "coin": 8, "share": 5, "like": 60},
          "pages": [\(pageJSON)]
        }
        """
        return try JSONDecoder().decode(VideoInfo.self, from: Data(json.utf8))
    }

    // MARK: - 1. DownloadedVideo.resolvedIsBangumi

    @Test("DownloadedVideo.resolvedIsBangumi accurately distinguishes Bangumi from UGC and multi-part uploads")
    func resolvedIsBangumiClassification() {
        let explicitBangumi = Self.makeVideo(
            bvid: "BV1ugcLike",
            title: "Normal Title",
            ownerName: "Studio",
            isBangumi: true
        )
        #expect(explicitBangumi.resolvedIsBangumi == true)

        let explicitUGC = Self.makeVideo(
            bvid: "ep999",
            title: "Creator - Special",
            ownerName: "Creator",
            isBangumi: false
        )
        #expect(explicitUGC.resolvedIsBangumi == false)

        let byEpId = Self.makeVideo(bvid: "BV1pgc1", title: "Ep 1", ownerName: "Season", epId: 4001)
        #expect(byEpId.resolvedIsBangumi == true)

        let bySeasonId = Self.makeVideo(bvid: "BV1pgc2", title: "Ep 2", ownerName: "Season", seasonId: 8801)
        #expect(bySeasonId.resolvedIsBangumi == true)

        let byEpBvid = Self.makeVideo(bvid: "ep4003", title: "Ep 3", ownerName: "Season")
        #expect(byEpBvid.resolvedIsBangumi == true)

        let legacyBangumiHeuristic = Self.makeVideo(
            bvid: "BV1legacyPGC",
            title: "Frieren - 第1话 冒险的终点",
            ownerName: "Frieren"
        )
        #expect(legacyBangumiHeuristic.resolvedIsBangumi == true)

        let legacyMultiPartUGC = Self.makeVideo(
            bvid: "BV1multiPart",
            title: "TechLab - P2 Benchmark",
            ownerName: "TechLab"
        )
        #expect(legacyMultiPartUGC.resolvedIsBangumi == false)

        let regularUGC = Self.makeVideo(
            bvid: "BV1regular",
            title: "My Vlog Episode 1",
            ownerName: "Vlogger"
        )
        #expect(regularUGC.resolvedIsBangumi == false)
    }

    // MARK: - 2. DownloadManifest legacy decoding & full metadata round-trip

    @Test("DownloadManifest decodes legacy v2 JSON without metadata and round-trips new optional fields")
    func downloadManifestBackwardCompatibilityAndRoundTrip() throws {
        let legacyJSON = """
        {
          "version": 2,
          "contentID": "BV1legacy_100",
          "aid": 123,
          "bvid": "BV1legacy",
          "cid": 100,
          "title": "Legacy Download",
          "coverURL": "https://example.com/c.jpg",
          "ownerName": "Old Creator",
          "durationSeconds": 180,
          "requestedQuality": 80,
          "expectedBytes": {"video": 1000}
        }
        """
        let decodedLegacy = try JSONDecoder().decode(DownloadManifest.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.contentID == "BV1legacy_100")
        #expect(decodedLegacy.ownerMid == nil)
        #expect(decodedLegacy.ownerAvatarURL == nil)
        #expect(decodedLegacy.isBangumi == nil)
        #expect(decodedLegacy.seasonId == nil)
        #expect(decodedLegacy.seasonTitle == nil)
        #expect(decodedLegacy.epId == nil)
        #expect(decodedLegacy.partIndex == nil)
        #expect(decodedLegacy.partTitle == nil)

        let enriched = DownloadManifest(
            contentID: "BV1new_200",
            aid: 456,
            bvid: "BV1new",
            cid: 200,
            title: "Anime - 第3话",
            coverURL: "https://example.com/a.jpg",
            ownerName: "Anime Season",
            durationSeconds: 1440,
            requestedQuality: 80,
            ownerMid: 7788,
            ownerAvatarURL: "https://example.com/face.jpg",
            isBangumi: true,
            seasonId: 9012,
            seasonTitle: "Anime Season",
            epId: 556677,
            partIndex: 3,
            partTitle: "Part Three"
        )
        let encoded = try JSONEncoder().encode(enriched)
        let roundTripped = try JSONDecoder().decode(DownloadManifest.self, from: encoded)
        #expect(roundTripped == enriched)
        #expect(roundTripped.epId == 556677)
        #expect(roundTripped.seasonId == 9012)
        #expect(roundTripped.ownerMid == 7788)
        #expect(roundTripped.partIndex == 3)
        #expect(roundTripped.partTitle == "Part Three")
    }

    // MARK: - 3. OfflineProgressStore downloadID priority & (aid, cid) fallback

    @Test("OfflineProgressStore updates by downloadID first and falls back to (aid, cid)")
    func offlineProgressStoreRecordPriority() throws {
        let container = try Self.makeInMemoryContainer()
        let context = container.mainContext

        let first = Self.makeVideo(aid: 500, bvid: "BV1first", cid: 600)
        let duplicateAidCid = Self.makeVideo(aid: 500, bvid: "ep900", cid: 600, isBangumi: true, epId: 900)
        let other = Self.makeVideo(aid: 700, bvid: "BV1other", cid: 800)
        context.insert(first)
        context.insert(duplicateAidCid)
        context.insert(other)
        try context.save()

        let updatedByID = OfflineProgressStore.record(
            position: 123,
            in: context,
            downloadID: duplicateAidCid.id,
            aid: 500,
            cid: 600
        )
        #expect(updatedByID == true)
        #expect(duplicateAidCid.resumePositionSeconds == 123)
        #expect(first.resumePositionSeconds == 0)

        let updatedByFallback = OfflineProgressStore.record(
            position: 45,
            in: context,
            downloadID: "nonexistent_id",
            aid: 700,
            cid: 800
        )
        #expect(updatedByFallback == true)
        #expect(other.resumePositionSeconds == 45)
    }

    // MARK: - 4. BatchDownloadSelectionState metadata & Bangumi sections inclusion

    @Test("BatchDownloadSelectionState populates UGC metadata and includes Bangumi sections PV/SP episodes")
    func batchDownloadFactoryMetadataAndSections() throws {
        let info = try Self.makeSampleVideoInfo(
            aid: 9001,
            bvid: "BV1course01",
            ownerMid: 4242,
            ownerName: "Swift Mentor",
            ownerFace: "https://example.com/mentor.jpg",
            pages: [
                (cid: 11, page: 1, part: "Actors", duration: 320),
                (cid: 12, page: 2, part: "Sendable", duration: 480),
            ]
        )
        let ugcItems = BatchDownloadSelectionState.items(from: info)
        #expect(ugcItems.count == 2)
        #expect(ugcItems[0].ownerMid == 4242)
        #expect(ugcItems[0].ownerAvatarURL == "https://example.com/mentor.jpg")
        #expect(ugcItems[0].isBangumi == false)
        #expect(ugcItems[0].partIndex == 1)
        #expect(ugcItems[0].partTitle == "Actors")
        #expect(ugcItems[1].partIndex == 2)
        #expect(ugcItems[1].partTitle == "Sendable")

        let seasonJSON = """
        {
          "season_id": 8899,
          "type": 1,
          "title": "Star Journey",
          "cover": "https://example.com/season.jpg",
          "episodes": [
            {"id": 301, "aid": 1001, "cid": 2001, "bvid": "BV1ep301", "title": "1", "long_title": "Launch"},
            {"id": 302, "aid": 1002, "cid": 2002, "bvid": "", "title": "2", "long_title": "Orbit"}
          ],
          "sections": [
            {
              "id": 1,
              "title": "PV & SP",
              "type": 1,
              "episodes": [
                {"id": 301, "aid": 1001, "cid": 2001, "bvid": "BV1ep301", "title": "1", "long_title": "Duplicate"},
                {"id": 399, "aid": 1099, "cid": 2099, "bvid": "BV1pv399", "title": "PV1", "long_title": "Official Trailer"}
              ]
            }
          ]
        }
        """
        let season = try JSONDecoder().decode(PGCSeasonInfo.self, from: Data(seasonJSON.utf8))
        let pgcItems = BatchDownloadSelectionState.items(from: season)
        #expect(pgcItems.count == 3)
        #expect(pgcItems.map(\.epId) == [301, 302, 399])
        #expect(pgcItems.allSatisfy { $0.isBangumi == true })
        #expect(pgcItems.allSatisfy { $0.seasonId == 8899 })
        #expect(pgcItems.allSatisfy { $0.seasonTitle == "Star Journey" })
    }

    // MARK: - 5. Uploader grouping separates Bangumi and merges legacy/backfilled creators

    @Test("Uploader grouping excludes Bangumi seasons, groups offline legacy items, and sorts by progress")
    func uploaderGroupingExcludesBangumiAndMergesCreators() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let upALegacy = Self.makeVideo(
            aid: 1, bvid: "BV1a1", cid: 11, title: "Video A1",
            ownerName: "  TechLab  ", durationSeconds: 100,
            fileSizeBytes: 100, resumePositionSeconds: 80, addedAt: t1
        )
        let upABackfilled = Self.makeVideo(
            aid: 2, bvid: "BV1a2", cid: 12, title: "Video A2",
            ownerName: "techlab", durationSeconds: 100,
            fileSizeBytes: 200, resumePositionSeconds: 10, addedAt: t2,
            ownerMid: 555, ownerAvatarURL: "https://example.com/techlab.jpg", isBangumi: false
        )
        let upB = Self.makeVideo(
            aid: 3, bvid: "BV1b1", cid: 21, title: "Video B1",
            ownerName: "MusicBox", durationSeconds: 200,
            fileSizeBytes: 500, resumePositionSeconds: 40, addedAt: t3,
            ownerMid: 777, ownerAvatarURL: nil, isBangumi: false
        )
        let bangumi = Self.makeVideo(
            aid: 4, bvid: "ep888", cid: 31, title: "Cool Anime - 第1话",
            ownerName: "Cool Anime", durationSeconds: 1440,
            fileSizeBytes: 900, addedAt: t3,
            isBangumi: true, seasonId: 400, seasonTitle: "Cool Anime", epId: 888
        )

        let byProgress = DownloadsView.buildUploaderGroups(
            from: [upALegacy, upABackfilled, upB, bangumi],
            sort: .watchProgress,
            brokenIDs: []
        )
        #expect(byProgress.bangumiItems.map(\.id) == [bangumi.id])
        #expect(byProgress.groups.count == 2)
        // TechLab has maxWatchedFraction 0.8 vs MusicBox 0.2, so TechLab comes first.
        #expect(byProgress.groups[0].ownerMid == 555)
        #expect(byProgress.groups[0].videos.count == 2)
        #expect(byProgress.groups[0].totalBytes == 300)
        #expect(byProgress.groups[0].ownerAvatarURL == "https://example.com/techlab.jpg")
        #expect(byProgress.groups[1].ownerMid == 777)

        let bySize = DownloadsView.buildUploaderGroups(
            from: [upALegacy, upABackfilled, upB, bangumi],
            sort: .largestSize,
            brokenIDs: []
        )
        #expect(bySize.groups.map(\.ownerMid) == [777, 555])
    }

    // MARK: - 6. Series & Multi-Part ordering by partIndex and epId

    @Test("Series grouping orders multi-part videos by partIndex and Bangumi seasons by epId")
    func seriesGroupingOrdersByPartIndexAndEpId() throws {
        // Titles intentionally out of alphabetical order with no P-numbers to verify partIndex wins.
        let p2 = Self.makeVideo(
            aid: 10, bvid: "BV1series", cid: 102,
            title: "Course - Zebra Topic", ownerName: "Teacher",
            partIndex: 2, partTitle: "Zebra Topic"
        )
        let p10 = Self.makeVideo(
            aid: 10, bvid: "BV1series", cid: 110,
            title: "Course - Alpha Finale", ownerName: "Teacher",
            partIndex: 10, partTitle: "Alpha Finale"
        )
        let p1 = Self.makeVideo(
            aid: 10, bvid: "BV1series", cid: 101,
            title: "Course - Middle Intro", ownerName: "Teacher",
            partIndex: 1, partTitle: "Middle Intro"
        )

        let ep2 = Self.makeVideo(
            aid: 20, bvid: "BV1ep2", cid: 202,
            title: "Sky Show - 第2话", ownerName: "Sky Show",
            isBangumi: true, seasonId: 600, seasonTitle: "Sky Show", epId: 9002
        )
        let ep1 = Self.makeVideo(
            aid: 21, bvid: "BV1ep1", cid: 201,
            title: "Sky Show - 第1话", ownerName: "Sky Show",
            isBangumi: true, seasonId: 600, seasonTitle: "Sky Show", epId: 9001
        )
        let ep10 = Self.makeVideo(
            aid: 22, bvid: "BV1ep10", cid: 210,
            title: "Sky Show - 第10话", ownerName: "Sky Show",
            isBangumi: true, seasonId: 600, seasonTitle: "Sky Show", epId: 9010
        )

        let groups = DownloadsView.buildSeriesGroups(
            from: [p2, p10, p1, ep2, ep10, ep1],
            sort: .title,
            brokenIDs: []
        )
        #expect(groups.count == 2)

        let multiPart = try #require(groups.first(where: { !$0.isBangumiSeason }))
        #expect(multiPart.episodes.map(\.cid) == [101, 102, 110])
        #expect(DownloadsView.episodeShortTitle(for: p1, in: multiPart) == "P1 Middle Intro")

        let bangumi = try #require(groups.first(where: { $0.isBangumiSeason }))
        #expect(bangumi.seasonId == 600)
        #expect(bangumi.episodes.map(\.epId) == [9001, 9002, 9010])
    }

    // MARK: - 7. Silent OfflineMetadataBackfill deduplication, offline skip & creator merge

    @Test("OfflineMetadataBackfill backfills owner and part metadata, skips Bangumi/offline, and merges creators")
    func silentMetadataBackfillAndAutoMerge() async throws {
        let container = try Self.makeInMemoryContainer()
        let context = container.mainContext

        // Two legacy parts of same bvid under old nickname + another video under new nickname for same mid.
        let part1 = Self.makeVideo(aid: 301, bvid: "BV1oldMulti", cid: 3001, title: "Old - P1", ownerName: "OldNick")
        let part2 = Self.makeVideo(aid: 301, bvid: "BV1oldMulti", cid: 3002, title: "Old - P2", ownerName: "OldNick")
        let newerVideo = Self.makeVideo(
            aid: 302, bvid: "BV1newSingle", cid: 3003, title: "New Video",
            ownerName: "NewNick", ownerMid: 8080, ownerAvatarURL: "https://example.com/new.jpg", isBangumi: false
        )
        let bangumi = Self.makeVideo(
            aid: 303, bvid: "ep500", cid: 3004, title: "Anime - 第1话",
            ownerName: "Anime", isBangumi: true, seasonId: 50, epId: 500
        )

        for item in [part1, part2, newerVideo, bangumi] {
            context.insert(item)
        }
        try context.save()

        // Before backfill: OldNick and NewNick are separate groups.
        let beforeGroups = DownloadsView.buildUploaderGroups(
            from: [part1, part2, newerVideo, bangumi],
            sort: .recentlyAdded,
            brokenIDs: []
        )
        #expect(beforeGroups.groups.count == 2)

        // When offline, backfill silently skips with 0 network calls.
        var attempted: Set<String> = []
        let offlineFetchCounter = LockedCounter()
        let offlineUpdated = await OfflineMetadataBackfill.run(
            items: [part1, part2, newerVideo, bangumi],
            context: context,
            attemptedKeys: &attempted,
            throttleNanoseconds: 0,
            isOffline: { true },
            fetchVideoInfo: { _ in
                offlineFetchCounter.increment()
                throw URLError(.notConnectedToInternet)
            }
        )
        #expect(offlineUpdated == 0)
        #expect(offlineFetchCounter.value == 0)
        #expect(attempted.isEmpty)

        // Online backfill deduplicates the 2 parts of BV1oldMulti into 1 API call and skips bangumi + already populated.
        let onlineFetchCounter = LockedCounter()
        let onlineUpdated = await OfflineMetadataBackfill.run(
            items: [part1, part2, newerVideo, bangumi],
            context: context,
            attemptedKeys: &attempted,
            throttleNanoseconds: 0,
            isOffline: { false },
            fetchVideoInfo: { videoID in
                onlineFetchCounter.increment()
                guard case .bvid("BV1oldMulti") = videoID else {
                    throw URLError(.badURL)
                }
                return try Self.makeSampleVideoInfo(
                    aid: 301,
                    bvid: "BV1oldMulti",
                    ownerMid: 8080,
                    ownerName: "NewNick",
                    ownerFace: "https://example.com/new.jpg",
                    pages: [
                        (cid: 3001, page: 1, part: "Intro", duration: 100),
                        (cid: 3002, page: 2, part: "Deep Dive", duration: 200),
                    ]
                )
            }
        )
        #expect(onlineFetchCounter.value == 1)
        #expect(onlineUpdated == 2)
        #expect(part1.ownerMid == 8080)
        #expect(part1.ownerAvatarURL == "https://example.com/new.jpg")
        #expect(part1.partIndex == 1)
        #expect(part1.partTitle == "Intro")
        #expect(part2.partIndex == 2)
        #expect(part2.partTitle == "Deep Dive")

        // After backfill, all 3 UGC videos automatically merge into a single uploader group!
        let afterGroups = DownloadsView.buildUploaderGroups(
            from: [part1, part2, newerVideo, bangumi],
            sort: .recentlyAdded,
            brokenIDs: []
        )
        #expect(afterGroups.groups.count == 1)
        #expect(afterGroups.groups[0].ownerMid == 8080)
        #expect(afterGroups.groups[0].videos.count == 3)
        #expect(afterGroups.bangumiItems.count == 1)
    }

    // MARK: - 8. Batch selection ordering & storage overview metrics

    @Test("DownloadBatchSelectionState preserves selection order, filters broken items, and computes metrics")
    func batchSelectionAndStorageMetrics() {
        let v1 = Self.makeVideo(aid: 1, bvid: "BV1s1", cid: 1, fileSizeBytes: 100)
        let v2 = Self.makeVideo(aid: 2, bvid: "BV1s2", cid: 2, fileSizeBytes: 250)
        let v3 = Self.makeVideo(aid: 3, bvid: "BV1s3", cid: 3, fileSizeBytes: 400)
        let all = [v1, v2, v3]

        var state = DownloadBatchSelectionState()
        state.toggle(v3.id)
        state.toggle(v1.id)
        #expect(state.orderedIDs == [v3.id, v1.id])
        #expect(state.selectedVideos(from: all).map(\.id) == [v3.id, v1.id])
        #expect(state.totalSelectedBytes(from: all) == 500)

        let playable = state.playableSelectedVideos(from: all, brokenIDs: [v3.id])
        #expect(playable.map(\.id) == [v1.id])

        state.toggleGroup([v1.id, v2.id, v3.id])
        #expect(state.allSelected(in: [v1.id, v2.id, v3.id]) == true)
        #expect(state.orderedIDs == [v3.id, v1.id, v2.id])

        state.prune(validIDs: [v1.id, v2.id])
        #expect(state.orderedIDs == [v1.id, v2.id])

        state.toggleGroup([v1.id, v2.id])
        #expect(state.isEmpty == true)

        let emptyStorage = OfflineStorageOverviewMetrics(offlineBytes: 0, completedCount: 0, availableBytes: 1_000)
        #expect(emptyStorage.offlineFraction == 0)

        let tinyStorage = OfflineStorageOverviewMetrics(offlineBytes: 1, completedCount: 1, availableBytes: 10_000)
        #expect(tinyStorage.offlineFraction == 0.03)

        let halfStorage = OfflineStorageOverviewMetrics(offlineBytes: 500, completedCount: 2, availableBytes: 500)
        #expect(halfStorage.offlineFraction == 0.5)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

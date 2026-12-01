import Foundation
import Testing
@testable import SwiftPili

@Suite("Bangumi Multi-Episode Sync, Sections & Queue Tests", .serialized)
@MainActor
struct BangumiMultiEpisodeSyncTests {

    private static func decodeSeason(_ json: String) throws -> PGCSeasonInfo {
        try JSONDecoder().decode(PGCSeasonInfo.self, from: Data(json.utf8))
    }

    private static func makeComment(rpid: Int, oid: Int, message: String) throws -> CommentResult.CommentItem {
        let json = """
        {
          "rpid": \(rpid),
          "mid": 10001,
          "oid": \(oid),
          "type": 1,
          "content": { "message": "\(message)" },
          "ctime": 1700000000,
          "like": 12,
          "rcount": 0,
          "member": {
            "mid": "10001",
            "uname": "Reviewer",
            "avatar": "https://example.com/avatar.jpg"
          }
        }
        """
        return try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
    }

    private static func makeSampleSeasonWithSectionsAndSeasons() throws -> PGCSeasonInfo {
        let json = """
        {
          "season_id": 41001,
          "type": 1,
          "title": "Starlight Chronicles",
          "cover": "https://example.com/season-cover.jpg",
          "episodes": [
            {
              "id": 7001,
              "aid": 81001,
              "cid": 91001,
              "bvid": "BV1ep0001",
              "title": "1",
              "long_title": "First Flight",
              "cover": "https://example.com/ep1.jpg",
              "skip": { "op": { "start": 10, "end": 100 } }
            },
            {
              "id": 7002,
              "aid": 81002,
              "cid": 91002,
              "bvid": "BV1ep0002",
              "title": "2",
              "long_title": "Orbit Burn",
              "cover": "https://example.com/ep2.jpg"
            },
            {
              "id": 7003,
              "title": "3",
              "long_title": "Coming Soon",
              "badge": "Preview"
            }
          ],
          "sections": [
            {
              "id": 501,
              "title": "PV / Trailers",
              "type": 1,
              "episodes": [
                {
                  "id": 7001,
                  "aid": 81001,
                  "cid": 91001,
                  "title": "1",
                  "long_title": "Duplicate Main Ep"
                },
                {
                  "id": 8001,
                  "aid": 82001,
                  "cid": 92001,
                  "bvid": "BV1pv0001",
                  "title": "PV1",
                  "long_title": "Teaser Trailer",
                  "cover": "https://example.com/pv1.jpg"
                }
              ]
            },
            {
              "id": 502,
              "title": "SP",
              "type": 2,
              "episodes": [
                {
                  "id": 8001,
                  "aid": 82001,
                  "cid": 92001,
                  "title": "PV1",
                  "long_title": "Duplicate Cross-Section PV"
                },
                {
                  "id": 8002,
                  "aid": 82002,
                  "cid": 92002,
                  "bvid": "BV1sp0002",
                  "title": "SP1",
                  "long_title": "Director Cut",
                  "cover": "https://example.com/sp1.jpg"
                }
              ]
            },
            {
              "id": 503,
              "title": "Duplicate Only",
              "type": 3,
              "episodes": [
                {
                  "id": 7002,
                  "aid": 81002,
                  "cid": 91002,
                  "title": "2",
                  "long_title": "Already in main"
                }
              ]
            }
          ],
          "seasons": [
            { "season_id": 41001, "season_title": "Season 1" },
            { "season_id": 41002, "season_title": "Season 2" },
            { "season_id": 41003, "season_title": "Movie" }
          ]
        }
        """
        return try decodeSeason(json)
    }

    @Test("Switching episode synchronously clears stale comments, pagination, and rejects old source")
    func resetCommentsOnEpisodeChangeClearsStaleState() throws {
        let season = try Self.makeSampleSeasonWithSectionsAndSeasons()
        let ep1 = try #require(season.episode(withId: 7001))
        let vm = BangumiViewModel()
        vm.configureLoadedSeason(season, seasonId: 41001, selectedEpisode: ep1, lease: nil)

        let ep1Source = try #require(vm.currentCommentSource)
        let ep1Comment = try Self.makeComment(rpid: 55501, oid: 81001, message: "Episode 1 comment")
        vm.comments = [ep1Comment]
        vm.commentTotal = 248
        vm.commentsClosed = true
        vm.commentComposer.text = "Draft for episode 1"

        #expect(vm.admitsComment(ep1Comment, from: ep1Source))

        let revisionBefore = vm.commentSourceRevision
        vm.resetCommentsForEpisodeChange()

        #expect(vm.comments.isEmpty)
        #expect(vm.commentTotal == 0)
        #expect(vm.commentListSource == nil)
        #expect(vm.commentListReceipt == nil)
        #expect(vm.commentPage == 1)
        #expect(vm.commentsHaveMore == true)
        #expect(vm.commentsClosed == false)
        #expect(vm.commentComposer.text.isEmpty)
        #expect(vm.commentSourceRevision == revisionBefore &+ 1)
        #expect(!vm.admitsComment(ep1Comment, from: ep1Source))
    }

    @Test("Same-episode selection reuses active playback unless failed or targeting another episode")
    func sameEpisodeSelectionPolicy() {
        let baseFacts = BangumiEpisodeSelectionPolicy.Facts(
            selectedEpisodeId: 7001,
            currentEpisodeAid: 81001,
            targetEpisodeId: 7001,
            targetAid: 81001,
            targetCid: 91001,
            hasCurrentLease: true,
            playerMode: .vod,
            playerAid: 81001,
            playerCid: 91001,
            playerSource: .pgc(epId: 7001),
            playerHasSource: true,
            playerHasError: false,
            playerIsPlaying: true,
            playerIsEnded: false
        )
        #expect(BangumiEpisodeSelectionPolicy.action(for: baseFacts) == .ignore)

        let pausedFacts = BangumiEpisodeSelectionPolicy.Facts(
            selectedEpisodeId: 7001,
            currentEpisodeAid: 81001,
            targetEpisodeId: 7001,
            targetAid: 81001,
            targetCid: 91001,
            hasCurrentLease: true,
            playerMode: .vod,
            playerAid: 81001,
            playerCid: 91001,
            playerSource: .pgc(epId: 7001),
            playerHasSource: true,
            playerHasError: false,
            playerIsPlaying: false,
            playerIsEnded: false
        )
        #expect(BangumiEpisodeSelectionPolicy.action(for: pausedFacts) == .resumePlayback)

        let endedFacts = BangumiEpisodeSelectionPolicy.Facts(
            selectedEpisodeId: 7001,
            currentEpisodeAid: 81001,
            targetEpisodeId: 7001,
            targetAid: 81001,
            targetCid: 91001,
            hasCurrentLease: true,
            playerMode: .vod,
            playerAid: 81001,
            playerCid: 91001,
            playerSource: .pgc(epId: 7001),
            playerHasSource: true,
            playerHasError: false,
            playerIsPlaying: false,
            playerIsEnded: true
        )
        #expect(BangumiEpisodeSelectionPolicy.action(for: endedFacts) == .restartFromBeginning)

        let failedFacts = BangumiEpisodeSelectionPolicy.Facts(
            selectedEpisodeId: 7001,
            currentEpisodeAid: 81001,
            targetEpisodeId: 7001,
            targetAid: 81001,
            targetCid: 91001,
            hasCurrentLease: true,
            playerMode: .vod,
            playerAid: 81001,
            playerCid: 91001,
            playerSource: .pgc(epId: 7001),
            playerHasSource: true,
            playerHasError: true,
            playerIsPlaying: false,
            playerIsEnded: false
        )
        #expect(BangumiEpisodeSelectionPolicy.action(for: failedFacts) == .loadEpisode)

        let differentEpisodeFacts = BangumiEpisodeSelectionPolicy.Facts(
            selectedEpisodeId: 7001,
            currentEpisodeAid: 81001,
            targetEpisodeId: 7002,
            targetAid: 81002,
            targetCid: 91002,
            hasCurrentLease: true,
            playerMode: .vod,
            playerAid: 81001,
            playerCid: 91001,
            playerSource: .pgc(epId: 7001),
            playerHasSource: true,
            playerHasError: false,
            playerIsPlaying: true,
            playerIsEnded: false
        )
        #expect(BangumiEpisodeSelectionPolicy.action(for: differentEpisodeFacts) == .loadEpisode)
    }

    @Test("Extra sections deduplicate against main episodes and across sections, and build unified queue")
    func extraSectionsAndUnifiedPlaybackQueue() throws {
        let season = try Self.makeSampleSeasonWithSectionsAndSeasons()
        let sections = BangumiViewModel.extraSections(from: season)

        #expect(sections.count == 2)
        #expect(sections[0].title == "PV / Trailers")
        #expect(sections[0].episodes.map(\.id) == [8001])
        #expect(sections[1].title == "SP")
        #expect(sections[1].episodes.map(\.id) == [8002])

        let playable = BangumiViewModel.playableEpisodes(from: season)
        // Ep 7003 has no aid/cid and is omitted; deduplicated sections follow main episodes.
        #expect(playable.map(\.id) == [7001, 7002, 8001, 8002])

        let queue = try #require(
            BangumiViewModel.buildPlaybackQueue(
                season: season,
                seasonId: 41001,
                currentEpisodeId: 8001
            )
        )
        #expect(queue.items.count == 4)
        #expect(queue.currentIndex == 2)
        #expect(queue.queueTitle == "Starlight Chronicles")
        #expect(queue.currentItem?.source == .pgc(epId: 8001))
        #expect(queue.items[0].opEdSegments == [PlaybackSkipSegment(label: "OP", start: 10, end: 100)])
        #expect(queue.items[1].opEdSegments.isEmpty)

        // Incremental OP/ED refresh updates only the target episode item.
        let clipMarks = [
            PlaybackSkipSegment(label: "OP", start: 20, end: 110),
            PlaybackSkipSegment(label: "ED", start: 1320, end: 1410),
        ]
        let updatedQueue = BangumiViewModel.updatingQueue(
            queue,
            seasonId: 41001,
            episodeId: 7002,
            opEdSegments: clipMarks
        )
        #expect(updatedQueue.currentIndex == 2)
        #expect(updatedQueue.items[1].opEdSegments == clipMarks)
        #expect(updatedQueue.items[0].opEdSegments == [PlaybackSkipSegment(label: "OP", start: 10, end: 100)])
    }

    @Test("Upcoming season with only PV sections resolves episode, title, share URL, and queue")
    func upcomingSeasonWithOnlySections() throws {
        let json = """
        {
          "season_id": 49999,
          "type": 1,
          "title": "Upcoming Anime",
          "cover": "https://example.com/upcoming.jpg",
          "episodes": [],
          "sections": [
            {
              "id": 901,
              "title": "PV",
              "episodes": [
                {
                  "id": 99001,
                  "aid": 99101,
                  "cid": 99201,
                  "title": "PV1",
                  "long_title": "Announcement",
                  "cover": "https://example.com/pv-announce.jpg"
                }
              ]
            }
          ]
        }
        """
        let season = try Self.decodeSeason(json)
        let pv = try #require(season.episode(withId: 99001))
        let vm = BangumiViewModel()
        vm.configureLoadedSeason(season, seasonId: 49999, selectedEpisode: pv, lease: nil)

        #expect(vm.selectedEpisode?.id == 99001)
        #expect(vm.currentEpisodeTitle == "PV1 Announcement")
        #expect(vm.shareURL?.absoluteString == "https://www.bilibili.com/bangumi/play/ep99001")

        let queue = try #require(
            BangumiViewModel.buildPlaybackQueue(
                season: season,
                seasonId: 49999,
                currentEpisodeId: 99001
            )
        )
        #expect(queue.items.count == 1)
        #expect(queue.currentItem?.source == .pgc(epId: 99001))
    }

    @Test("Share URL prefers selected episode ID and falls back to season ID")
    func shareURLFormatting() {
        #expect(
            BangumiViewModel.shareURL(seasonId: 41001, selectedEpisodeId: 7002)?.absoluteString
                == "https://www.bilibili.com/bangumi/play/ep7002"
        )
        #expect(
            BangumiViewModel.shareURL(seasonId: 41001, selectedEpisodeId: nil)?.absoluteString
                == "https://www.bilibili.com/bangumi/play/ss41001"
        )
        #expect(
            BangumiViewModel.shareURL(seasonId: 41001, selectedEpisodeId: 0)?.absoluteString
                == "https://www.bilibili.com/bangumi/play/ss41001"
        )
        #expect(BangumiViewModel.shareURL(seasonId: 0, selectedEpisodeId: nil) == nil)
    }

    @Test("Fallback active-player sync updates episode metadata, resets comments, and installs live queue handlers")
    func activePlayerFallbackSyncAndLiveQueueHandlers() throws {
        let season = try Self.makeSampleSeasonWithSectionsAndSeasons()
        let ep1 = try #require(season.episode(withId: 7001))
        let player = PlayerViewModel.shared
        let savedFullscreen = player.isFullscreen
        let savedQueue = player.playbackQueue
        defer {
            player.isFullscreen = savedFullscreen
            player.playbackQueue = savedQueue
            player.liveQueueNavigationHandler = nil
            player.liveQueueItemSelectionHandler = nil
        }
        let owner = PlayerViewModel.pgcOwner(41001)
        let lease = player.claimOwnerLease(owner: owner)

        let vm = BangumiViewModel()
        vm.configureLoadedSeason(season, seasonId: 41001, selectedEpisode: ep1, lease: lease)
        vm.comments = [try Self.makeComment(rpid: 60001, oid: 81001, message: "EP1 stale")]
        vm.commentTotal = 99
        vm.installBangumiPlaybackQueue(currentEpisodeId: ep1.id, on: player)

        #expect(player.playbackQueue?.items.count == 4)
        #expect(player.liveQueueNavigationHandler != nil)
        #expect(player.liveQueueItemSelectionHandler != nil)

        // Simulate autonomous player switch to SP1 (in sections) while fullscreen is active.
        player.mode = .vod
        player.currentAid = 82002
        player.currentCid = 92002
        player.currentSource = .pgc(epId: 8002)
        player.isFullscreen = true

        let synced = vm.syncWithActivePlayerIfNeeded(player: player, reloadComments: false)
        #expect(synced?.id == 8002)
        #expect(vm.selectedEpisodeId == 8002)
        #expect(vm.currentEpisodeAid == 82002)
        #expect(vm.currentEpisodeTitle == "SP1 Director Cut")
        #expect(vm.comments.isEmpty)
        #expect(vm.commentTotal == 0)
        #expect(player.playbackQueue?.currentItem?.source == .pgc(epId: 8002))
        #expect(player.nowPlayingMeta?.artist == "SP1 Director Cut")

        // Calling sync again on the same active episode is a pure no-op and keeps comments intact.
        vm.comments = [try Self.makeComment(rpid: 60002, oid: 82002, message: "SP1 fresh")]
        vm.commentTotal = 15
        let redundantSync = vm.syncWithActivePlayerIfNeeded(player: player, reloadComments: false)
        #expect(redundantSync == nil)
        #expect(vm.comments.count == 1)
        #expect(vm.commentTotal == 15)
    }
}

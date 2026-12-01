import Foundation
import Testing
@testable import SwiftPili

@Suite("Track 9: Bangumi Schedule & Curated Popular Feeds")
struct Track9ScheduleAndCuratedFeedsTests {
    private struct IsolatedFilterEnv {
        let store: LocalContentFilterStore
        let url: URL
        let suiteName: String
        let defaults: UserDefaults

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    @MainActor
    private static func makeIsolatedFilterStore() throws -> IsolatedFilterEnv {
        let id = UUID().uuidString
        let suiteName = "com.swiftpili.tests.track9.\(id)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftPiliTrack9Tests-\(id)", isDirectory: true)
            .appendingPathComponent("rules.json", isDirectory: false)
        let store = LocalContentFilterStore(
            storageURL: url,
            userDefaults: defaults,
            keyPrefix: "test_track9_\(id)",
            observesCloudBlocklist: false
        )
        return IsolatedFilterEnv(store: store, url: url, suiteName: suiteName, defaults: defaults)
    }

    private static func makeCuratedItem(
        aid: Int,
        bvid: String,
        title: String,
        ownerMid: Int,
        ownerName: String,
        rcmdReason: String? = nil,
        achievement: String? = nil
    ) -> CuratedVideoItem {
        CuratedVideoItem(
            card: VideoCard(
                aid: aid,
                bvid: bvid,
                title: title,
                pic: "https://i0.hdslb.com/bfs/archive/\(aid).jpg",
                cover43: nil,
                duration: 420,
                dimension: nil,
                owner: VideoInfo.VideoOwner(
                    mid: ownerMid,
                    name: ownerName,
                    face: "https://i0.hdslb.com/bfs/face/\(ownerMid).jpg"
                ),
                stat: VideoInfo.VideoStat(
                    view: 120_000,
                    danmaku: 1500,
                    reply: 300,
                    favorite: 4500,
                    coin: 3200,
                    share: 800,
                    like: 15_000
                )
            ),
            rcmdReason: rcmdReason,
            achievement: achievement
        )
    }

    @Test("PGCTimelineDay decodes BiliResponse result envelope, is_today, delay == 1, and follows dash tolerance")
    func timelineDecodingAndTolerances() throws {
        let json = """
        {
          "code": 0,
          "message": "success",
          "result": [
            {
              "date": "11-28",
              "date_ts": 1732723200,
              "day_of_week": 4,
              "is_today": 1,
              "episodes": [
                {
                  "season_id": 44556,
                  "episode_id": 889901,
                  "title": "Frieren: Beyond Journey's End",
                  "pub_index": "第12话",
                  "pub_time": "23:00",
                  "pub_ts": 1732806000,
                  "published": 1,
                  "square_cover": "http://i0.hdslb.com/bfs/bangumi/square.jpg",
                  "cover": "http://i0.hdslb.com/bfs/bangumi/cover.jpg",
                  "delay": 0,
                  "follows": "520.3万追番"
                },
                {
                  "season_id": 44557,
                  "episode_id": 0,
                  "title": "Delayed Show",
                  "pub_index": "",
                  "pub_time": "23:30",
                  "pub_ts": 1732807800,
                  "published": 0,
                  "square_cover": "",
                  "cover": "//i0.hdslb.com/bfs/bangumi/delayed.jpg",
                  "delay": 1,
                  "delay_index": "第8话",
                  "delay_reason": "本周停更一周",
                  "follows": "-"
                }
              ]
            },
            {
              "date": "11-29",
              "date_ts": 1732809600,
              "day_of_week": 5,
              "is_today": 0,
              "episodes": []
            }
          ]
        }
        """

        let wrapper = try JSONDecoder().decode(BiliResponse<[PGCTimelineDay]>.self, from: Data(json.utf8))
        #expect(wrapper.code == 0)
        let days = try #require(wrapper.data)
        #expect(days.count == 2)

        let today = days[0]
        #expect(today.date == "11-28")
        #expect(today.dateTs == 1732723200)
        #expect(today.dayOfWeek == 4)
        #expect(today.isToday == 1)
        #expect(today.isTodayDay == true)
        #expect(today.episodes.count == 2)

        let released = today.episodes[0]
        #expect(released.seasonId == 44556)
        #expect(released.episodeId == 889901)
        #expect(released.isPublished == true)
        #expect(released.isDelayed == false)
        #expect(released.normalizedCoverURL == "https://i0.hdslb.com/bfs/bangumi/square.jpg")
        #expect(released.displayFollows == "520.3万追番")
        #expect(released.displayEpisodeIndex == "第12话")

        let delayed = today.episodes[1]
        #expect(delayed.seasonId == 44557)
        #expect(delayed.isPublished == false)
        #expect(delayed.isDelayed == true)
        #expect(delayed.delayIndex == "第8话")
        #expect(delayed.delayReason == "本周停更一周")
        #expect(delayed.follows == "-")
        #expect(delayed.displayFollows == nil)
        #expect(delayed.displayEpisodeIndex == "第8话")
        #expect(delayed.normalizedCoverURL == "https://i0.hdslb.com/bfs/bangumi/delayed.jpg")

        #expect(BangumiScheduleWindow.defaultSelectedDayID(in: days) == today.id)
        let grouped = BangumiScheduleWindow.groupByTime(today.episodes)
        #expect(grouped.map(\.pubTime) == ["23:00", "23:30"])
    }

    @Test("PopularSeriesListResult and PopularSeriesDetailResult decode issues, config, reminder, and rcmd_reason")
    func weeklySeriesDecoding() throws {
        let listJSON = """
        {
          "code": 0,
          "message": "0",
          "data": {
            "list": [
              {
                "number": 290,
                "subject": "这一周大家都在看什么",
                "status": 2,
                "name": "2026第290期 11.20 - 11.26"
              },
              {
                "number": 289,
                "subject": "上周精选",
                "status": 2,
                "name": "2026第289期 11.13 - 11.19"
              }
            ]
          }
        }
        """

        let listWrapper = try JSONDecoder().decode(
            BiliResponse<PopularSeriesListResult>.self,
            from: Data(listJSON.utf8)
        )
        let listResult = try #require(listWrapper.data)
        #expect(listResult.list.count == 2)
        #expect(listResult.list[0].number == 290)
        #expect(listResult.list[0].subject == "这一周大家都在看什么")
        #expect(listResult.list[0].status == 2)
        #expect(listResult.list[0].name == "2026第290期 11.20 - 11.26")

        let detailJSON = """
        {
          "code": 0,
          "message": "0",
          "data": {
            "config": {
              "number": 290,
              "subject": "这一周大家都在看什么",
              "name": "2026第290期 11.20 - 11.26",
              "label": "第290期"
            },
            "reminder": "每周五晚18:00更新",
            "list": [
              {
                "aid": 10001,
                "bvid": "BV1ab411c7mD",
                "title": "Weekly Highlight Video",
                "pic": "http://i0.hdslb.com/bfs/archive/10001.jpg",
                "duration": 612,
                "owner": { "mid": 7001, "name": "CreatorA", "face": "http://i0.hdslb.com/bfs/face/1.jpg" },
                "stat": { "view": 900000, "danmaku": 4000, "reply": 1200, "favorite": 30000, "coin": 25000, "share": 5000, "like": 80000 },
                "rcmd_reason": "编辑推荐：节奏紧凑全程高能"
              }
            ]
          }
        }
        """

        let detailWrapper = try JSONDecoder().decode(
            BiliResponse<PopularSeriesDetailResult>.self,
            from: Data(detailJSON.utf8)
        )
        let detail = try #require(detailWrapper.data)
        #expect(detail.config?.number == 290)
        #expect(detail.config?.subject == "这一周大家都在看什么")
        #expect(detail.reminder == "每周五晚18:00更新")
        #expect(detail.list.count == 1)
        #expect(detail.list[0].aid == 10001)
        #expect(detail.list[0].bvid == "BV1ab411c7mD")
        #expect(detail.list[0].rcmdReason == "编辑推荐：节奏紧凑全程高能")
        #expect(detail.list[0].achievement == nil)
    }

    @Test("MustWatchClassicsResult decodes title, explain, and per-item achievement badge")
    func mustWatchClassicsDecoding() throws {
        let json = """
        {
          "code": 0,
          "message": "0",
          "data": {
            "title": "入站必刷",
            "media_id": 123456,
            "explain": "精选B站镇站之宝，刷完这些才算真正入站",
            "list": [
              {
                "aid": 20002,
                "bvid": "BV1xx411c7mD",
                "title": "Legendary Classic",
                "pic": "https://i0.hdslb.com/bfs/archive/20002.jpg",
                "duration": 900,
                "owner": { "mid": 8001, "name": "LegendUP", "face": "https://i0.hdslb.com/bfs/face/2.jpg" },
                "stat": { "view": 50000000, "danmaku": 500000, "reply": 90000, "favorite": 1200000, "coin": 900000, "share": 300000, "like": 4000000 },
                "achievement": "镇站之宝 • 播放破五千万"
              }
            ]
          }
        }
        """

        let wrapper = try JSONDecoder().decode(
            BiliResponse<MustWatchClassicsResult>.self,
            from: Data(json.utf8)
        )
        let classics = try #require(wrapper.data)
        #expect(classics.title == "入站必刷")
        #expect(classics.mediaId == 123456)
        #expect(classics.explain == "精选B站镇站之宝，刷完这些才算真正入站")
        #expect(classics.list.count == 1)
        #expect(classics.list[0].aid == 20002)
        #expect(classics.list[0].achievement == "镇站之宝 • 播放破五千万")
    }

    @Test("BangumiEpisodeJumpRequest is one-shot and scoped to matching seasonId")
    @MainActor
    func bangumiEpisodeJumpRequestOneShotConsumption() {
        let request = BangumiEpisodeJumpRequest()
        #expect(request.consumePreferredEpisodeId(forSeasonId: 100) == nil)

        request.request(seasonId: 100, episodeId: 5005)
        #expect(request.peekPreferredEpisodeId(forSeasonId: 200) == nil)
        #expect(request.consumePreferredEpisodeId(forSeasonId: 200) == nil)

        #expect(request.peekPreferredEpisodeId(forSeasonId: 100) == 5005)
        #expect(request.consumePreferredEpisodeId(forSeasonId: 100) == 5005)
        #expect(request.consumePreferredEpisodeId(forSeasonId: 100) == nil)

        request.request(seasonId: 100, episodeId: 6006)
        request.clear()
        #expect(request.consumePreferredEpisodeId(forSeasonId: 100) == nil)
    }

    @Test("HomeViewModel applies LocalContentFilterStore rules to Weekly Must-Watch and Must-Watch Classics")
    @MainActor
    func homeViewModelCuratedFeedsRespectContentFilters() async throws {
        let env = try Self.makeIsolatedFilterStore()
        defer { env.cleanup() }
        let filterStore = env.store

        let weeklyKeep = Self.makeCuratedItem(
            aid: 3001,
            bvid: "BV1KeepWeekly1",
            title: "Great Weekly Pick",
            ownerMid: 101,
            ownerName: "GoodCreator",
            rcmdReason: "高口碑佳作"
        )
        let weeklyBlockedUP = Self.makeCuratedItem(
            aid: 3002,
            bvid: "BV1BlockWeekly",
            title: "Normal Title",
            ownerMid: 999,
            ownerName: "MutedUP",
            rcmdReason: "推荐理由"
        )
        let classicKeep = Self.makeCuratedItem(
            aid: 4001,
            bvid: "BV1KeepClassic",
            title: "Timeless Masterpiece",
            ownerMid: 202,
            ownerName: "ClassicCreator",
            achievement: "百万收藏"
        )
        let classicKeywordFiltered = Self.makeCuratedItem(
            aid: 4002,
            bvid: "BV1SpoilerItem",
            title: "Major SPOILER Ending Breakdown",
            ownerMid: 203,
            ownerName: "AnotherCreator",
            achievement: "入站必刷"
        )

        let vm = HomeViewModel(
            fetchWeeklySeriesList: {
                PopularSeriesListResult(list: [
                    PopularSeriesIssue(number: 290, subject: "本周精选", status: 2, name: "第290期"),
                ])
            },
            fetchWeeklySeriesDetail: { number in
                PopularSeriesDetailResult(
                    config: PopularSeriesConfig(number: number, subject: "本周精选", name: "第290期"),
                    reminder: "每周五晚更新",
                    list: [weeklyKeep, weeklyBlockedUP]
                )
            },
            fetchMustWatchClassics: {
                MustWatchClassicsResult(
                    title: "入站必刷",
                    explain: "B站镇站之宝",
                    list: [classicKeep, classicKeywordFiltered]
                )
            },
            contentFilterStore: filterStore,
            snapshotAccountScope: { "test-track9-\(UUID().uuidString)" }
        )

        await vm.loadWeeklySeries()
        await vm.loadMustWatchClassics()

        #expect(vm.selectedWeeklyIssueNumber == 290)
        #expect(vm.weeklyReminder == "每周五晚更新")
        #expect(vm.weeklyItems.map(\.aid) == [3001, 3002])
        #expect(vm.classicsExplain == "B站镇站之宝")
        #expect(vm.classicsItems.map(\.aid) == [4001, 4002])

        #expect(VideoCardFilterMetadataStore.shared.lookup(aid: 3001, bvid: nil)?.ownerMid == 101)
        #expect(VideoCardFilterMetadataStore.shared.lookup(aid: 4001, bvid: nil)?.ownerName == "ClassicCreator")

        filterStore.blockUP(mid: 999, name: "MutedUP")
        _ = filterStore.addTitleKeyword("spoiler", isRegex: false)
        vm.reapplyContentFilters()

        #expect(vm.weeklyItems.map(\.aid) == [3001])
        #expect(vm.classicsItems.map(\.aid) == [4001])

        filterStore.isEnabled = false
        vm.reapplyContentFilters()

        #expect(vm.weeklyItems.map(\.aid) == [3001, 3002])
        #expect(vm.classicsItems.map(\.aid) == [4001, 4002])
    }

    @Test("BangumiScheduleWindow.selectWeekDays sorts unordered days by dateTs ascending, deduplicates, and slices current week")
    func scheduleWindowSortsDeduplicatesAndSlicesUnorderedDays() {
        let baseTs = 1_732_550_400 // Mon 11-25
        let dayStep = 86_400
        let sampleEp = TimelineEpisode(
            seasonId: 5001,
            episodeId: 9001,
            title: "Sample Anime",
            pubIndex: "EP 1",
            pubTime: "22:00",
            pubTs: baseTs + dayStep * 2,
            published: 1
        )
        let unordered: [PGCTimelineDay] = [
            PGCTimelineDay(date: "11-29", dateTs: baseTs + dayStep * 4, dayOfWeek: 5, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-24", dateTs: baseTs - dayStep, dayOfWeek: 7, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-27", dateTs: baseTs + dayStep * 2, dayOfWeek: 3, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-27", dateTs: baseTs + dayStep * 2, dayOfWeek: 3, isToday: 1, episodes: [sampleEp]),
            PGCTimelineDay(date: "12-02", dateTs: baseTs + dayStep * 7, dayOfWeek: 1, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-25", dateTs: baseTs, dayOfWeek: 1, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-30", dateTs: baseTs + dayStep * 5, dayOfWeek: 6, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-26", dateTs: baseTs + dayStep * 1, dayOfWeek: 2, isToday: 0, episodes: []),
            PGCTimelineDay(date: "12-01", dateTs: baseTs + dayStep * 6, dayOfWeek: 7, isToday: 0, episodes: []),
            PGCTimelineDay(date: "11-28", dateTs: baseTs + dayStep * 3, dayOfWeek: 4, isToday: 0, episodes: []),
        ]

        let selected = BangumiScheduleWindow.selectWeekDays(from: unordered)
        #expect(selected.count == 7)
        #expect(selected.map(\.date) == ["11-25", "11-26", "11-27", "11-28", "11-29", "11-30", "12-01"])
        #expect(selected.map(\.dayOfWeek) == [1, 2, 3, 4, 5, 6, 7])
        #expect(selected[2].isTodayDay == true)
        #expect(selected[2].episodes.count == 1)
    }

    @Test("PopularSeriesIssue formats localized issue numbers without hardcoded Chinese prefixes")
    func popularSeriesIssueLocalizationFormatting() {
        let localized290 = PopularSeriesIssue.localizedIssueNumber(290)
        #expect(localized290.contains("290"))

        let blankName = PopularSeriesIssue(number: 290, subject: "Weekly", status: 2, name: "   ")
        #expect(blankName.displayLabel == localized290)
        #expect(blankName.formattedDisplayTitle == localized290)

        let dateOnlyName = PopularSeriesIssue(number: 290, subject: "Weekly", status: 2, name: "11.20 - 11.26")
        #expect(dateOnlyName.formattedDisplayTitle == "\(localized290) • 11.20 - 11.26")

        let alreadyPrefixed = PopularSeriesIssue(
            number: 290,
            subject: "Weekly",
            status: 2,
            name: "2026第290期 11.20 - 11.26"
        )
        #expect(alreadyPrefixed.formattedDisplayTitle == "2026第290期 11.20 - 11.26")
    }

    @Test("HomeViewModel paginates followed season IDs beyond 30 items and merges all followed collections")
    @MainActor
    func homeViewModelPaginatesAndMergesFollowedSeasonIDs() async {
        let page1Items = (1...30).map { BangumiFollowResult.FollowedBangumi(seasonId: 1000 + $0) }
        let page2Items = (31...45).map { BangumiFollowResult.FollowedBangumi(seasonId: 1000 + $0) }
        var requestedPages: [Int] = []

        let vm = HomeViewModel(
            fetchFollowedBangumi: { _, _, pn, _ in
                requestedPages.append(pn)
                switch pn {
                case 1:
                    return BangumiFollowResult(list: page1Items, total: 45)
                case 2:
                    return BangumiFollowResult(list: page2Items, total: 45)
                default:
                    return BangumiFollowResult(list: [], total: 45)
                }
            },
            followedUserMID: { 778899 },
            snapshotAccountScope: { "test-track9-followed-\(UUID().uuidString)" }
        )

        vm.followedShows = [BangumiFollowResult.FollowedBangumi(seasonId: 9001)]
        await vm.loadAllFollowedSeasonIDs(indexType: 1, forceRefresh: false)

        #expect(requestedPages == [1, 2])
        #expect(vm.followedAnime.count == 30)
        #expect(vm.followedSeasonIDs.count == 46)
        #expect(vm.followedSeasonIDs.contains(1001))
        #expect(vm.followedSeasonIDs.contains(1031))
        #expect(vm.followedSeasonIDs.contains(1045))
        #expect(vm.followedSeasonIDs.contains(9001))

        // Cached without forceRefresh should not re-fetch
        await vm.loadAllFollowedSeasonIDs(indexType: 1, forceRefresh: false)
        #expect(requestedPages == [1, 2])

        // Static merge helper deduplicates overlapping IDs across rails and paginated buckets
        let merged = HomeViewModel.mergeFollowedSeasonIDs(
            followedAnime: [BangumiFollowResult.FollowedBangumi(seasonId: 10)],
            followedShows: [BangumiFollowResult.FollowedBangumi(seasonId: 20)],
            paginatedIDsByType: [1: [10, 30, 40], 2: [20, 50]]
        )
        #expect(merged == Set([10, 20, 30, 40, 50]))
    }

    @Test("HomeViewModel.selectWeeklyIssue preserves previous issue on failure and forceRefresh discovers new issues")
    @MainActor
    func weeklySeriesRollbackAndIssueListRefresh() async throws {
        enum StubError: Error { case detailFailed }

        let env = try Self.makeIsolatedFilterStore()
        defer { env.cleanup() }

        let item290 = Self.makeCuratedItem(
            aid: 5001, bvid: "BV1Issue290", title: "Issue 290 Highlight", ownerMid: 1, ownerName: "UP1"
        )
        let item291 = Self.makeCuratedItem(
            aid: 5002, bvid: "BV1Issue291", title: "Issue 291 Highlight", ownerMid: 2, ownerName: "UP2"
        )

        var listFetchCount = 0
        var shouldFailIssue289 = true

        let vm = HomeViewModel(
            fetchWeeklySeriesList: {
                listFetchCount += 1
                if listFetchCount == 1 {
                    return PopularSeriesListResult(list: [
                        PopularSeriesIssue(number: 290, subject: "Week 290", status: 2, name: "11.20 - 11.26"),
                        PopularSeriesIssue(number: 289, subject: "Week 289", status: 2, name: "11.13 - 11.19"),
                    ])
                }
                return PopularSeriesListResult(list: [
                    PopularSeriesIssue(number: 291, subject: "Week 291", status: 2, name: "11.27 - 12.03"),
                    PopularSeriesIssue(number: 290, subject: "Week 290", status: 2, name: "11.20 - 11.26"),
                    PopularSeriesIssue(number: 289, subject: "Week 289", status: 2, name: "11.13 - 11.19"),
                ])
            },
            fetchWeeklySeriesDetail: { number in
                if number == 289 && shouldFailIssue289 {
                    throw StubError.detailFailed
                }
                let item = number == 291 ? item291 : item290
                return PopularSeriesDetailResult(
                    config: PopularSeriesConfig(number: number, subject: "Week \(number)", name: "Issue \(number)"),
                    reminder: "Updated Fridays",
                    list: [item]
                )
            },
            contentFilterStore: env.store,
            snapshotAccountScope: { "test-track9-weekly-\(UUID().uuidString)" }
        )

        let initialSuccess = await vm.loadWeeklySeries()
        #expect(initialSuccess == true)
        #expect(vm.selectedWeeklyIssueNumber == 290)
        #expect(vm.weeklyItems.map(\.aid) == [5001])

        // Failing issue switch must NOT desync selectedWeeklyIssueNumber from displayed weeklyItems
        let failedSwitch = await vm.selectWeeklyIssue(number: 289)
        #expect(failedSwitch == false)
        #expect(vm.selectedWeeklyIssueNumber == 290)
        #expect(vm.weeklyItems.map(\.aid) == [5001])
        #expect(vm.feedback(for: .weeklySeries).failure != nil)

        // Pull-to-refresh (forceRefresh: true) refreshes weeklyIssues and discovers issue 291
        shouldFailIssue289 = false
        let refreshedSuccess = await vm.loadWeeklySeries(number: nil, forceRefresh: true)
        #expect(refreshedSuccess == true)
        #expect(listFetchCount == 2)
        #expect(vm.weeklyIssues.first?.number == 291)
        #expect(vm.selectedWeeklyIssueNumber == 291)
        #expect(vm.weeklyItems.map(\.aid) == [5002])
    }

    @Test("PGCSeasonInfo resolves episodes across main list and sections, and BangumiCachedJumpDecision triggers reload on cache miss")
    func pgcSeasonSectionsLookupAndCachedJumpDecision() throws {
        let json = """
        {
          "season_id": 44556,
          "title": "Test Season",
          "episodes": [
            { "id": 1001, "aid": 11, "cid": 111, "title": "1" },
            { "id": 1002, "aid": 12, "cid": 112, "title": "2" }
          ],
          "section": [
            {
              "id": 99,
              "title": "SP / Extras",
              "type": 1,
              "episodes": [
                { "id": 2001, "aid": 21, "cid": 211, "title": "SP1" }
              ]
            }
          ]
        }
        """

        let season = try JSONDecoder().decode(PGCSeasonInfo.self, from: Data(json.utf8))
        #expect(season.episode(withId: 1002)?.aid == 12)
        #expect(season.episode(withId: 2001)?.aid == 21)
        #expect(season.episode(withId: 9999) == nil)
        #expect(season.allEpisodes.map(\.id) == [1001, 1002, 2001])

        // Already playing requested episode -> alreadySelected
        #expect(
            BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: 1001,
                selectedEpisodeId: 1001,
                cachedSeason: season
            ) == .alreadySelected
        )

        // Requested extra-section episode present in cache -> switchToCachedEpisode
        #expect(
            BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: 2001,
                selectedEpisodeId: 1001,
                cachedSeason: season
            ) == .switchToCachedEpisode(episodeId: 2001)
        )

        // Newly aired episode missing from stale cached season -> reloadSeasonForMissingEpisode
        #expect(
            BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: 3001,
                selectedEpisodeId: 1001,
                cachedSeason: season
            ) == .reloadSeasonForMissingEpisode(episodeId: 3001)
        )

        // No jump pending -> noJumpRequested
        #expect(
            BangumiCachedJumpDecision.evaluate(
                pendingJumpEpisodeId: nil,
                selectedEpisodeId: 1001,
                cachedSeason: season
            ) == .noJumpRequested
        )
    }
}

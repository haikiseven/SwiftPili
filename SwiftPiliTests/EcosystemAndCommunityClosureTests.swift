import Foundation
import Testing
@testable import SwiftPili

@Suite("Ecosystem & Community Closure")
struct EcosystemAndCommunityClosureTests {
    // MARK: - Live Reconnect, SC Parsing & Filtering

    @Test("Live reconnect policy backoff, host rotation, and token refresh cadence")
    func liveReconnectPolicy() {
        #expect(LiveDanmakuReconnectPolicy.delaySeconds(forAttempt: 1) == 1)
        #expect(LiveDanmakuReconnectPolicy.delaySeconds(forAttempt: 2) == 2)
        #expect(LiveDanmakuReconnectPolicy.delaySeconds(forAttempt: 6) == 30)
        #expect(LiveDanmakuReconnectPolicy.delaySeconds(forAttempt: 99) == 30)

        let hosts = ["a.chat.bili.com", "b.chat.bili.com"]
        #expect(LiveDanmakuReconnectPolicy.host(atAttempt: 0, hosts: hosts, fallback: "f") == "a.chat.bili.com")
        #expect(LiveDanmakuReconnectPolicy.host(atAttempt: 1, hosts: hosts, fallback: "f") == "b.chat.bili.com")
        #expect(LiveDanmakuReconnectPolicy.host(atAttempt: 2, hosts: hosts, fallback: "f") == "a.chat.bili.com")
        #expect(LiveDanmakuReconnectPolicy.host(atAttempt: 1, hosts: [], fallback: "f") == "f")

        #expect(!LiveDanmakuReconnectPolicy.shouldRefreshToken(forAttempt: 1))
        #expect(!LiveDanmakuReconnectPolicy.shouldRefreshToken(forAttempt: 2))
        #expect(LiveDanmakuReconnectPolicy.shouldRefreshToken(forAttempt: 3))
        #expect(LiveDanmakuReconnectPolicy.shouldRefreshToken(forAttempt: 6))
    }

    @Test("Live Danmaku protocol parser handles DANMU_MSG variants, SC, SC delete, and room status")
    func liveCommandParser() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let danmuJSON: [String: Any] = [
            "cmd": "DANMU_MSG:4:0:2:2:2:0",
            "info": [
                [],
                "Hello live!",
                [12345, "Alice"],
                [12, "Fan", "Host", 1, 0xFB7299],
            ],
        ]
        if case .danmaku(let dm) = LiveDanmakuClient.parseCommandJSON(danmuJSON, now: now) {
            #expect(dm.uid == 12345)
            #expect(dm.uname == "Alice")
            #expect(dm.text == "Hello live!")
            #expect(dm.medalName == "Fan")
            #expect(dm.medalLevel == 12)
        } else {
            Issue.record("Expected danmaku event")
        }

        let scJSON: [String: Any] = [
            "cmd": "SUPER_CHAT_MESSAGE",
            "data": [
                "id": 99001,
                "uid": 777,
                "price": 100,
                "time": 300,
                "start_time": 1_700_000_000,
                "end_time": 1_700_000_300,
                "message": "Keep going!",
                "background_bottom_color": "#E2B52B",
                "user_info": ["uname": "Bob", "face": "https://example.com/bob.jpg"],
            ],
        ]
        if case .superChat(let sc) = LiveDanmakuClient.parseCommandJSON(scJSON, now: now) {
            #expect(sc.id == 99001)
            #expect(sc.uid == 777)
            #expect(sc.uname == "Bob")
            #expect(sc.price == 100)
            #expect(sc.message == "Keep going!")
            #expect(sc.remainingSeconds(at: now) == 300)
        } else {
            Issue.record("Expected super chat event")
        }

        let scDeleteJSON: [String: Any] = [
            "cmd": "SUPER_CHAT_MESSAGE_DELETE",
            "data": ["ids": [99001, 99002]],
        ]
        #expect(LiveDanmakuClient.parseCommandJSON(scDeleteJSON, now: now) == .deleteSuperChat([99001, 99002]))
        #expect(LiveDanmakuClient.parseCommandJSON(["cmd": "LIVE"], now: now) == .roomStatus(.startedLive))
        #expect(LiveDanmakuClient.parseCommandJSON(["cmd": "PREPARING"], now: now) == .roomStatus(.preparing))
        #expect(
            LiveDanmakuClient.parseCommandJSON(["cmd": "ONLINE_RANK_COUNT", "data": ["count": 888]], now: now)
                == .roomStatus(.onlineCount(888))
        )
    }

    @MainActor
    private static func makeIsolatedContentFilterStore(
        defaults: UserDefaults
    ) -> (store: LocalContentFilterStore, dirURL: URL) {
        let id = UUID().uuidString
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftPiliClosureTests-\(id)", isDirectory: true)
        let store = LocalContentFilterStore(
            storageURL: dirURL.appendingPathComponent("rules.json"),
            userDefaults: defaults,
            keyPrefix: "test_lcf_\(id)",
            observesCloudBlocklist: false
        )
        return (store, dirURL)
    }

    @Test("Live danmaku filter hides danmaku blocked keywords and local content filter rules")
    @MainActor
    func liveDanmakuFiltering() {
        let suiteName = "test.live.filter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let (store, dirURL) = Self.makeIsolatedContentFilterStore(defaults: defaults)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dirURL)
        }

        _ = store.addCommentKeyword("spamlink")
        _ = store.blockUP(mid: 999, name: "Troll")

        var prefs = DanmakuRenderPreferences.default
        prefs.blockedKeywords = ["spoiler"]

        #expect(LiveDanmakuFilterPolicy.shouldHideMessage(
            uid: 1, text: "Big SPOILER ahead", danmakuPreferences: prefs,
            contentFilterStore: store, includeCloudBlocklist: false
        ))
        #expect(LiveDanmakuFilterPolicy.shouldHideMessage(
            uid: 1, text: "check spamlink now", danmakuPreferences: prefs,
            contentFilterStore: store, includeCloudBlocklist: false
        ))
        #expect(LiveDanmakuFilterPolicy.shouldHideMessage(
            uid: 999, text: "normal chat", danmakuPreferences: prefs,
            contentFilterStore: store, includeCloudBlocklist: false
        ))
        #expect(!LiveDanmakuFilterPolicy.shouldHideMessage(
            uid: 42, text: "great stream!", danmakuPreferences: prefs,
            contentFilterStore: store, includeCloudBlocklist: false
        ))
    }

    // MARK: - Bangumi Follow & Sync

    @Test("Bangumi follow models decode follow status and progress episode ID")
    func bangumiFollowModelDecoding() throws {
        let seasonStatusJSON = Data("""
        {"follow": 1, "follow_status": 2, "progress": {"last_ep_id": 555, "last_ep_index": "6", "last_time": 120}}
        """.utf8)
        let status = try JSONDecoder().decode(PGCSeasonInfo.UserStatus.self, from: seasonStatusJSON)
        #expect(status.isFollowed)
        #expect(status.followStatus == 2)
        #expect(status.progress?.lastEpId == 555)

        let followedJSON = Data("""
        {
          "season_id": 425,
          "title": "Test Anime",
          "follow_status": 1,
          "badge": "VIP",
          "new_ep": {"index_show": "Updated to EP 12"},
          "progress": {"index_show": "Watched EP 5", "last_ep_id": 888}
        }
        """.utf8)
        let item = try JSONDecoder().decode(BangumiFollowResult.FollowedBangumi.self, from: followedJSON)
        #expect(item.seasonId == 425)
        #expect(item.followStatus == 1)
        #expect(item.badge == "VIP")
        #expect(item.newEpShow == "Updated to EP 12")
        #expect(item.progressText == "Watched EP 5")
        #expect(item.lastEpId == 888)

        #expect(BangumiFollowCategory.category(forSeasonType: 1) == .anime)
        #expect(BangumiFollowCategory.category(forSeasonType: 4) == .anime)
        #expect(BangumiFollowCategory.category(forSeasonType: 2) == .drama)
    }

    @Test("Mine quick access and iPad sidebar include My Bangumi")
    func myBangumiNavigationEntries() {
        #expect(MineQuickAccessPolicy.items(isLoggedIn: true).contains(.myBangumi))
        #expect(!MineQuickAccessPolicy.items(isLoggedIn: false).contains(.myBangumi))
        #expect(SidebarDestination.myContent.contains(where: { $0.root == .myBangumi }))
        #expect(RouteColumn.of(.myBangumi) == .content)
    }

    // MARK: - Multi-Image Moment Payload & Draft Store

    @Test("DynamicAPI builds scene 1 for text-only and scene 2 with pics for image moments")
    func createMomentDynReqBuilder() throws {
        let textOnly = DynamicAPI.buildCreateMomentDynReq(text: "Hello world", pictures: [])
        let textObj = try #require(
            JSONSerialization.jsonObject(with: Data(textOnly.utf8)) as? [String: Any]
        )
        #expect((textObj["scene"] as? Int) == 1)
        #expect(textObj["pics"] == nil)

        let pic = ComposedPicture(imgSrc: "https://i0.hdslb.com/bfs/test.jpg", width: 1200, height: 800)
        let withImage = DynamicAPI.buildCreateMomentDynReq(text: "", pictures: [pic])
        let imgObj = try #require(
            JSONSerialization.jsonObject(with: Data(withImage.utf8)) as? [String: Any]
        )
        #expect((imgObj["scene"] as? Int) == 2)
        let pics = try #require(imgObj["pics"] as? [[String: Any]])
        #expect(pics.count == 1)
        #expect((pics[0]["img_src"] as? String) == "https://i0.hdslb.com/bfs/test.jpg")
        #expect((pics[0]["img_width"] as? Int) == 1200)
        #expect((pics[0]["img_height"] as? Int) == 800)
    }

    @Test("MomentDraftStore isolates and clears drafts per account")
    func momentDraftStore() {
        let suiteName = "test.moment.draft.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MomentDraftStore.save("Draft A", accountScope: "1001", defaults: defaults)
        MomentDraftStore.save("Draft B", accountScope: "2002", defaults: defaults)
        #expect(MomentDraftStore.load(accountScope: "1001", defaults: defaults) == "Draft A")
        #expect(MomentDraftStore.load(accountScope: "2002", defaults: defaults) == "Draft B")

        MomentDraftStore.clear(accountScope: "1001", defaults: defaults)
        #expect(MomentDraftStore.load(accountScope: "1001", defaults: defaults).isEmpty)
        #expect(MomentDraftStore.load(accountScope: "2002", defaults: defaults) == "Draft B")
    }

    // MARK: - Full Configuration Backup & Restore

    @Test("Full settings backup excludes credentials and supports overwrite vs merge-rules-only")
    @MainActor
    func fullSettingsBackupRoundtrip() throws {
        let srcSuite = "test.backup.src.\(UUID().uuidString)"
        let dstSuite = "test.backup.dst.\(UUID().uuidString)"
        let srcDefaults = UserDefaults(suiteName: srcSuite)!
        let dstDefaults = UserDefaults(suiteName: dstSuite)!
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
        }

        // Populate sensitive + non-sensitive values on source
        srcDefaults.set("secret-roster", forKey: "accounts.v1")
        srcDefaults.set("secret-buvid", forKey: "buvid3")
        srcDefaults.set("private-sb-id", forKey: "sponsorblock_user_id")
        srcDefaults.set(112, forKey: "wifi_quality")
        srcDefaults.set(true, forKey: DanmakuFeatureGate.defaultsKey)
        srcDefaults.set(["kwA", "kwB"], forKey: DanmakuRenderPreferences.blockKeywordsKey)

        let (srcFilter, srcDir) = Self.makeIsolatedContentFilterStore(defaults: srcDefaults)
        defer { try? FileManager.default.removeItem(at: srcDir) }
        _ = srcFilter.addTitleKeyword("clickbait")

        let jsonData = try AppConfigurationBackupStore.exportJSONData(
            defaults: srcDefaults,
            contentFilterStore: srcFilter
        )
        let decoded = try AppConfigurationBackupStore.decodeBackup(from: jsonData)

        // Credentials / private IDs must never appear
        #expect(decoded.preferences["accounts.v1"] == nil)
        #expect(decoded.preferences["buvid3"] == nil)
        #expect(decoded.preferences["sponsorblock_user_id"] == nil)
        #expect(decoded.preferences["wifi_quality"] == BackupPreferenceValue.int(112))
        #expect(decoded.preferences[DanmakuFeatureGate.defaultsKey] == BackupPreferenceValue.bool(true))

        // Destination has different playback setting + existing rules
        dstDefaults.set(80, forKey: "wifi_quality")
        dstDefaults.set(["kwExisting"], forKey: DanmakuRenderPreferences.blockKeywordsKey)
        let (dstFilter, dstDir) = Self.makeIsolatedContentFilterStore(defaults: dstDefaults)
        defer { try? FileManager.default.removeItem(at: dstDir) }
        _ = dstFilter.addTitleKeyword("existingRule")

        // 1. Merge rules only: keeps wifi_quality = 80, merges keywords & filter rules
        let mergeResult = try AppConfigurationBackupStore.importBackup(
            decoded,
            mode: .mergeRulesOnly,
            defaults: dstDefaults,
            contentFilterStore: dstFilter,
            refreshLiveStores: false
        )
        #expect(dstDefaults.integer(forKey: "wifi_quality") == 80)
        #expect(Set(dstDefaults.stringArray(forKey: DanmakuRenderPreferences.blockKeywordsKey) ?? []) == ["kwExisting", "kwA", "kwB"])
        #expect(mergeResult.mergedDanmakuRulesCount == 2)
        #expect(dstFilter.titleKeywords.map(\.pattern).contains("existingRule"))
        #expect(dstFilter.titleKeywords.map(\.pattern).contains("clickbait"))

        // 2. Overwrite all: restores wifi_quality = 112 and replaces filter store
        let overwriteResult = try AppConfigurationBackupStore.importBackup(
            decoded,
            mode: .overwriteAll,
            defaults: dstDefaults,
            contentFilterStore: dstFilter,
            refreshLiveStores: false
        )
        #expect(overwriteResult.restoredPreferencesCount >= 3)
        #expect(dstDefaults.integer(forKey: "wifi_quality") == 112)
        #expect(dstDefaults.bool(forKey: DanmakuFeatureGate.defaultsKey))
        #expect(dstFilter.titleKeywords.map(\.pattern) == ["clickbait"])
    }

    // MARK: - SwiftPili Deep Links & App Intent Bridge

    @Test("BiliURLParser handles all widget and App Intent swiftpili:// URLs")
    func swiftPiliDeepLinks() {
        #expect(BiliURLParser.parse(URL(string: "swiftpili://downloads")!) == .downloads)
        #expect(BiliURLParser.parse(URL(string: "swiftpili://watchlater")!) == .watchLater)
        #expect(BiliURLParser.parse(URL(string: "swiftpili://favorites")!) == .favorites)
        #expect(BiliURLParser.parse(URL(string: "swiftpili://history")!) == .history)
        #expect(BiliURLParser.parse(URL(string: "swiftpili://mybangumi")!) == .myBangumi)
        #expect(BiliURLParser.parse(URL(string: "swiftpili://search?q=SwiftUI")!) == .search(.all, keyword: "SwiftUI"))
        #expect(BiliURLParser.parse(URL(string: "swiftpili://bangumi/ss425")!) == .bangumiDetail(425))
        #expect(BiliURLParser.parse(URL(string: "swiftpili://bangumi/425")!) == .bangumiDetail(425))
        #expect(BiliURLParser.parse(URL(string: "swiftpili://live/545")!) == .liveRoom(545))
        #expect(BiliURLParser.isSwiftPiliClipboardCommand(URL(string: "swiftpili://clipboard")!))
        #expect(!BiliURLParser.isSwiftPiliClipboardCommand(URL(string: "swiftpili://search")!))
    }

    @Test("AppIntentNavigationBridge queues and consumes URLs cleanly")
    @MainActor
    func appIntentBridge() {
        let bridge = AppIntentNavigationBridge()
        let url = URL(string: "swiftpili://watchlater")!
        let before = bridge.revision
        bridge.enqueue(url)
        #expect(bridge.revision == before + 1)
        #expect(bridge.consumePendingURL() == url)
        #expect(bridge.consumePendingURL() == nil)
    }

    // MARK: - UP Space, History Privacy, Unread/Recall, Home Channels, Dynamics Groups & M4A Export

    @Test("UserInfo decodes live_room active status and room ID")
    func userInfoLiveRoomDecoding() throws {
        let json = Data("""
        {
          "mid": 1234,
          "name": "Streamer",
          "face": "https://example.com/face.jpg",
          "live_room": {
            "roomStatus": 1,
            "liveStatus": 1,
            "roomid": 545001,
            "title": "Coding Live"
          }
        }
        """.utf8)
        let info = try JSONDecoder().decode(UserInfo.self, from: json)
        #expect(info.liveRoom?.isLive == true)
        #expect(info.liveRoom?.activeRoomId == 545001)
        #expect(info.liveRoom?.title == "Coding Live")
    }

    @Test("History routing dispatches video, bangumi, live, and article items accurately")
    func multiTypeHistoryRouting() throws {
        let pgcJSON = Data("""
        {"kid": 425, "title": "Anime", "cover": "", "author_name": "", "author_mid": 0, "view_at": 100, "progress": 20, "duration": 1400, "history": {"oid": 425, "epid": 999, "business": "pgc"}}
        """.utf8)
        let pgc = try JSONDecoder().decode(HistoryResult.HistoryItem.self, from: pgcJSON)
        #expect(pgc.kind == .bangumi)
        #expect(HistoryItemRouting.destination(for: pgc) == .bangumi(seasonId: 425, episodeId: 999))

        let liveJSON = Data("""
        {"kid": 777, "title": "Live", "cover": "", "author_name": "Host", "author_mid": 1, "view_at": 100, "progress": 0, "duration": 0, "history": {"oid": 777, "business": "live"}}
        """.utf8)
        let live = try JSONDecoder().decode(HistoryResult.HistoryItem.self, from: liveJSON)
        #expect(live.kind == .live)
        #expect(HistoryItemRouting.destination(for: live) == .liveRoom(777))

        let articleJSON = Data("""
        {"kid": 888, "title": "Read", "cover": "", "author_name": "Author", "author_mid": 2, "view_at": 100, "progress": 0, "duration": 0, "history": {"oid": 888, "business": "article"}}
        """.utf8)
        let article = try JSONDecoder().decode(HistoryResult.HistoryItem.self, from: articleJSON)
        #expect(article.kind == .article)
        #expect(HistoryItemRouting.destination(for: article) == .article(888))
    }

    @Test("Message unread badge formatting and 2-minute chat recall policy")
    func unreadBadgeAndChatRecallPolicy() {
        #expect(MessageUnreadCenter.formattedBadgeText(for: 0) == nil)
        #expect(MessageUnreadCenter.formattedBadgeText(for: 7) == "7")
        #expect(MessageUnreadCenter.formattedBadgeText(for: 120) == "99+")

        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let recentOwn = SessionMsgsResult.ChatMessage(
            senderUid: 10, receiverId: 20, msgType: 1, content: "hi",
            msgSeqno: 1, timestamp: 1_700_000_050, msgKey: 999, msgStatus: 0
        )
        let oldOwn = SessionMsgsResult.ChatMessage(
            senderUid: 10, receiverId: 20, msgType: 1, content: "old",
            msgSeqno: 2, timestamp: 1_699_999_800, msgKey: 998, msgStatus: 0
        )
        let peerMsg = SessionMsgsResult.ChatMessage(
            senderUid: 20, receiverId: 10, msgType: 1, content: "peer",
            msgSeqno: 3, timestamp: 1_700_000_090, msgKey: 997, msgStatus: 0
        )
        #expect(ChatRecallPolicy.canRecall(message: recentOwn, myUID: 10, now: now))
        #expect(!ChatRecallPolicy.canRecall(message: oldOwn, myUID: 10, now: now))
        #expect(!ChatRecallPolicy.canRecall(message: peerMsg, myUID: 10, now: now))
    }

    @Test("HomeChannelPreferences preserves order, prevents hiding all channels, and resets cleanly")
    @MainActor
    func homeChannelPreferences() {
        let suite = "test.home.channels.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = HomeChannelPreferences(defaults: defaults)
        #expect(prefs.visibleSections == HomeSection.allCases)

        prefs.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(prefs.orderedSections.first == .ranking)

        for section in HomeSection.allCases {
            prefs.setVisible(false, for: section)
        }
        #expect(prefs.visibleSections.count == 1)

        prefs.resetToDefault()
        #expect(prefs.visibleSections == HomeSection.allCases)
        #expect(HomeRankingPartition.original.apiType == "origin")
        #expect(HomeRankingPartition.anime.rid == 1)
    }

    @Test("Audio-only export options generate .m4a filename and Dynamics follow-group sorts Special Follow first")
    func audioExportOptionsAndFollowGroupSorting() throws {
        let options = ExportOptions(
            filename: "My Concert / Live",
            mode: .audioOnly,
            codec: .h264,
            resolution: .source,
            color: .sdr,
            includeAudio: true
        )
        try options.validate()
        #expect(options.sanitizedFilename == "My Concert _ Live.m4a")

        let tagsJSON = Data("""
        [
          {"tagid": 0, "name": "Default", "count": 50},
          {"tagid": -10, "name": "Special", "count": 3},
          {"tagid": 100, "name": "Tech", "count": 20}
        ]
        """.utf8)
        let tags = try JSONDecoder().decode([RelationTag].self, from: tagsJSON)
        let sorted = DynamicsFollowGroupFilterPolicy.sortedTags(tags)
        #expect(sorted.map(\.tagid) == [-10, 0, 100])
    }

    // MARK: - Round 3: Search Depth, PGC Index Filters, Following Management, iPad Shortcuts, Spotlight/Handoff, Article & Cloud Danmaku

    @Test("SearchAPI builds media_ft, partition tids, and publish time parameters accurately")
    func searchDepthParameters() {
        #expect(SearchType.mediaFT.rawValue == "media_ft")

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let videoParams = SearchAPI.searchParameters(
            keyword: "Swift",
            type: .video,
            page: 2,
            order: "click",
            duration: 2,
            tids: SearchVideoPartition.tech.rawValue,
            publishTime: .pastWeek,
            now: fixedNow
        )
        #expect(videoParams["search_type"] == "video")
        #expect(videoParams["tids"] == "188")
        #expect(videoParams["pubtime_end_s"] == "1750000000")
        #expect(videoParams["pubtime_begin_s"] == String(1_750_000_000 - 7 * 86_400))

        let ftParams = SearchAPI.searchParameters(
            keyword: "Dune",
            type: .mediaFT,
            tids: 188,
            publishTime: .pastDay,
            now: fixedNow
        )
        #expect(ftParams["search_type"] == "media_ft")
        #expect(ftParams["tids"] == nil)
        #expect(ftParams["pubtime_begin_s"] == nil)
    }

    @Test("PGC index conditions decode and filter selections build query parameters")
    func pgcIndexFilterSelectionAndQueryParams() throws {
        let json = Data("""
        {
          "order": [
            {"field": "3", "name": "追番人数", "sort": "desc"},
            {"field": "4", "name": "最高评分", "sort": "0"}
          ],
          "filter": [
            {
              "field": "is_finish",
              "name": "状态",
              "values": [
                {"keyword": "-1", "name": "全部"},
                {"keyword": "1", "name": "已完结"}
              ]
            },
            {
              "field": "year",
              "name": "年份",
              "values": [
                {"keyword": "-1", "name": "全部"},
                {"keyword": "[2025,2026)", "name": "2025"}
              ]
            }
          ]
        }
        """.utf8)
        let condition = try JSONDecoder().decode(PGCIndexConditionResult.self, from: json)
        #expect(condition.order.count == 2)
        #expect(condition.filter.count == 2)

        var selection = PGCIndexFilterSelection()
        selection.setValue("1", for: "is_finish")
        selection.setValue("[2025,2026)", for: "year")
        selection.setOrder("4", defaultOrder: "3")
        #expect(selection.activeFilterCount == 2)
        #expect(!selection.isDefault)

        let params = HomeAPI.pgcIndexQueryParameters(
            indexType: 1,
            page: 1,
            pageSize: 20,
            order: selection.resolvedOrderForQuery(with: condition),
            sort: selection.sort,
            filters: selection.queryParameters
        )
        #expect(params["order"] == "4")
        #expect(params["is_finish"] == "1")
        #expect(params["year"] == "[2025,2026)")

        selection.reset()
        #expect(selection.isDefault)
        #expect(selection.activeFilterCount == 0)
    }

    @Test("Following sort order, search query params, and custom group guards behave cleanly")
    @MainActor
    func followingManagementHelpers() {
        #expect(FollowingSortOrder.recent.apiOrderType.isEmpty)
        #expect(FollowingSortOrder.mostVisited.apiOrderType == "attention")

        let query = UserAPI.followingQueryParams(mid: 42, pn: 1, ps: 50, orderType: "attention")
        #expect(query["order_type"] == "attention")
        let searchQuery = UserAPI.searchFollowingsQueryParams(mid: 42, name: "Swift", pn: 1, ps: 50)
        #expect(searchQuery["vmid"] == "42")
        #expect(searchQuery["name"] == "Swift")

        #expect(!FollowingListViewModel.isCustomGroup(tagID: -10))
        #expect(!FollowingListViewModel.isCustomGroup(tagID: 0))
        #expect(FollowingListViewModel.isCustomGroup(tagID: 105))
        #expect(FollowingListViewModel.selectedTagAfterDeleting(105, deletedTagID: 105) == nil)
        #expect(FollowingListViewModel.selectedTagAfterDeleting(200, deletedTagID: 105) == 200)
    }

    @Test("iPad keyboard shortcut actions map tabs and gate single-key playback during text input")
    func keyboardShortcutGatingAndResolution() {
        #expect(AppKeyboardAction.tab(forShortcutIndex: 1) == .home)
        #expect(AppKeyboardAction.tab(forShortcutIndex: 5) == .search)
        #expect(AppKeyboardAction.tab(forShortcutIndex: 9) == nil)

        #expect(!AppKeyboardAction.shouldDispatch(.togglePlayPause, isTextInputActive: true, hasActivePlayer: true))
        #expect(!AppKeyboardAction.shouldDispatch(.togglePlayPause, isTextInputActive: false, hasActivePlayer: false))
        #expect(AppKeyboardAction.shouldDispatch(.togglePlayPause, isTextInputActive: false, hasActivePlayer: true))
        #expect(AppKeyboardAction.shouldDispatch(.openSearch, isTextInputActive: true, hasActivePlayer: false))

        let seekForward = PlayerKeyboardShortcutExecutor.resolve(
            action: .seekForward,
            currentTime: 95,
            duration: 100,
            isSeekable: true,
            isPlaybackEnded: false,
            isFullscreen: false,
            supportsDanmakuControls: true,
            isDanmakuEnabled: true,
            isUserMuted: false,
            seekStepSeconds: 10
        )
        #expect(seekForward == .seek(delta: 10, target: 100))
    }

    @Test("Spotlight identifier round-tripping and Handoff NSUserActivity route resolution work cleanly")
    func spotlightAndHandoffRouting() throws {
        let videoID = try #require(SpotlightIndexManager.videoIdentifier(bvid: "BV1xx411c7mD", aid: 170001))
        #expect(SpotlightIndexManager.route(forIdentifier: videoID) == .videoDetail(.bvid("BV1xx411c7mD")))
        let bangumiID = try #require(SpotlightIndexManager.bangumiIdentifier(seasonId: 425, epId: 9001))
        #expect(SpotlightIndexManager.route(forIdentifier: bangumiID) == .bangumiDetail(425))
        #expect(!SpotlightIndexManager.shouldIndexHistory(spotlightEnabled: true, historyPaused: true))
        #expect(SpotlightIndexManager.shouldIndexHistory(spotlightEnabled: true, historyPaused: false))

        let target = HandoffTarget.article(cvid: 123456, title: "Swift 6 Guide")
        let activity = HandoffActivityManager.makeUserActivity(for: target)
        #expect(activity.webpageURL?.absoluteString == "https://www.bilibili.com/read/cv123456")
        #expect(HandoffActivityManager.route(from: activity) == .articleReader(123456))
    }

    @Test("Article reader preferences, API endpoints, and cloud danmaku validation enforce constraints")
    @MainActor
    func articleReaderAndCloudDanmakuFilters() throws {
        let suite = "test.article.typography.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = ArticleReaderPreferences(defaults: defaults)
        #expect(prefs.isDefault)
        prefs.apply(.comfortable)
        #expect(prefs.activePreset == .comfortable)
        #expect(prefs.fontScale == 1.15)
        #expect(prefs.lineSpacing == 9.0)

        let coinEndpoint = ArticleAPI.coinEndpoint(cvid: 888, upMid: 999, count: 5, csrf: "tok")
        #expect(coinEndpoint.params["avtype"] == "2")
        #expect(coinEndpoint.params["multiply"] == "2")

        let delEndpoint = DanmakuAPI.deleteUserFilterEndpoint(id: 777, csrf: "tok")
        #expect(delEndpoint.path == "/x/dm/filter/user/del")
        #expect(delEndpoint.params["ids"] == "777")

        let existingJSON = Data("""
        [{"id": 1, "type": 0, "filter": "spoiler"}]
        """.utf8)
        let existing = try JSONDecoder().decode([CloudDanmakuFilterRule].self, from: existingJSON)
        let dupCheck = CloudDanmakuFilterValidation.validate(
            pattern: "SPOILER",
            kind: .keyword,
            existingRules: existing
        )
        #expect(dupCheck == .failure(.duplicate))
        let invalidRegex = CloudDanmakuFilterValidation.validate(
            pattern: "[unclosed",
            kind: .regex,
            existingRules: existing
        )
        if case .success = invalidRegex {
            Issue.record("Invalid regex should fail validation")
        }
    }

    @Test("Unified native composer policy disables iPad DockWindow and synchronizes keyboard dismissal")
    @MainActor
    func unifiedNativeComposerPolicy() {
        #expect(!IPadKeyboardComposerLayout.usesDock(windowSize: CGSize(width: 1366, height: 1024), isRegularWidth: true))

        #expect(UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
            isExpanded: true,
            isSending: false,
            isPresentingAuxiliarySheet: false
        ))
        #expect(!UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
            isExpanded: true,
            isSending: false,
            isPresentingAuxiliarySheet: true
        ))
        #expect(!UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
            isExpanded: true,
            isSending: true,
            isPresentingAuxiliarySheet: false
        ))

        #expect(!UnifiedComposerDismissPolicy.shouldTreatFocusLossAsDismiss(
            hasAcquiredFocusOnce: false,
            isSending: false
        ))
        #expect(UnifiedComposerDismissPolicy.shouldTreatFocusLossAsDismiss(
            hasAcquiredFocusOnce: true,
            isSending: false
        ))
        #expect(!UnifiedComposerDismissPolicy.shouldTreatFocusLossAsDismiss(
            hasAcquiredFocusOnce: true,
            isSending: true
        ))

        #expect(UnifiedComposerMetrics.resolvedRestingBottomPadding(
            ignoresContainerBottomSafeArea: true,
            physicalBottomSafeArea: 34,
            isKeyboardVisible: false
        ) == 40)
        #expect(UnifiedComposerMetrics.resolvedRestingBottomPadding(
            ignoresContainerBottomSafeArea: true,
            physicalBottomSafeArea: 34,
            isKeyboardVisible: true
        ) == UnifiedComposerMetrics.keyboardGap)
    }
}

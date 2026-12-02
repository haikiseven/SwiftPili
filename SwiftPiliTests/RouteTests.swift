import Foundation
import Testing
@testable import SwiftPili

@Suite("Route & Navigation Projection")
struct RouteTests {
    @Test("NavigationProjection.project handles empty, content-only, and mixed stacks")
    func navigationProjectionProject() {
        #expect(NavigationProjection.project([]) == .empty)

        let contentOnly: [Route] = [.favorites, .userSpace(42)]
        #expect(NavigationProjection.project(contentOnly) == NavigationProjection(
            contentStack: [.favorites, .userSpace(42)],
            detail: nil
        ))

        let video1 = Route.videoDetail(.bvid("BV1xx411c7mD"))
        let video2 = Route.videoDetail(.aid(100))
        let mixed: [Route] = [.favorites, video1, .userSpace(7), video2]
        #expect(NavigationProjection.project(mixed) == NavigationProjection(
            contentStack: [.favorites, .userSpace(7)],
            detail: video2
        ))
    }

    @Test("NavigationProjection.contentStack stops at the first detail route")
    func navigationProjectionContentStackPrefix() {
        let video = Route.videoDetail(.aid(1))
        let stack: [Route] = [.history, .userSpace(10), video, .userSpace(20), .liveRoom(99)]
        #expect(NavigationProjection.contentStack(from: stack) == [.history, .userSpace(10)])
        #expect(NavigationProjection.contentStack(from: [video, .userSpace(10)]).isEmpty)
    }

    @Test("NavigationProjection.activeDetailRoute returns tail detail route only")
    func navigationProjectionActiveDetailRoute() {
        let video = Route.videoDetail(.aid(5))
        #expect(NavigationProjection.activeDetailRoute(from: []) == nil)
        #expect(NavigationProjection.activeDetailRoute(from: [.favorites]) == nil)
        #expect(NavigationProjection.activeDetailRoute(from: [.favorites, video]) == video)
        #expect(NavigationProjection.activeDetailRoute(from: [video, .userSpace(12)]) == nil)
    }

    @Test("DetailNavigation extracts root and nested detail path with accurate positions")
    func detailNavigationExtraction() {
        #expect(DetailNavigation(stack: [], tab: .home, sidebarID: nil) == nil)
        #expect(DetailNavigation(stack: [.favorites, .userSpace(1)], tab: .mine, sidebarID: nil) == nil)

        let video = Route.videoDetail(.bvid("BV1test"))
        let user = Route.userSpace(99)
        let live = Route.liveRoom(777)
        let stack: [Route] = [.favorites, video, user, live]

        let detailNav = DetailNavigation(stack: stack, tab: .mine, sidebarID: "sidebar.favorites")
        #expect(detailNav != nil)
        #expect(detailNav?.root == DetailRouteOccurrence(
            route: video,
            position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 1)
        ))
        #expect(detailNav?.path == [
            DetailRouteOccurrence(
                route: video,
                position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 1)
            ),
            DetailRouteOccurrence(
                route: user,
                position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 2)
            ),
            DetailRouteOccurrence(
                route: live,
                position: PlayerRoutePosition(tab: .mine, sidebarID: "sidebar.favorites", depth: 3)
            ),
        ])
    }

    @Test("SidebarDestination.folded and unfolded round-trip for all myContent rows")
    func sidebarDestinationFoldAndUnfold() {
        let nested: [Route] = [.userSpace(123), .videoDetail(.aid(456))]

        for row in SidebarDestination.myContent {
            let folded = SidebarDestination.folded(row, rowStack: nested)
            #expect(folded.first == row.root)
            #expect(Array(folded.dropFirst()) == nested)

            let unfolded = SidebarDestination.unfolded(tab: row.parentTab, stack: folded)
            #expect(unfolded?.row == row)
            #expect(unfolded?.rowStack == nested)
            #expect(SidebarDestination.selected(tab: row.parentTab, stack: folded) == row)
        }

        // Wrong parent tab or non-sidebar root must not unfold.
        let favoritesRow = SidebarDestination.myContent[0]
        let foldedFavorites = SidebarDestination.folded(favoritesRow, rowStack: nested)
        #expect(SidebarDestination.unfolded(tab: .home, stack: foldedFavorites) == nil)
        #expect(SidebarDestination.unfolded(tab: .mine, stack: []) == nil)
        #expect(SidebarDestination.unfolded(tab: .mine, stack: [.messages]) == nil)
    }

    @Test("ShellNavigationPolicy only shows sidebar on regular-width iPad")
    func shellNavigationPolicy() {
        #expect(ShellNavigationPolicy.showsSidebar(isPad: true, isRegularWidth: true) == true)
        #expect(ShellNavigationPolicy.showsSidebar(isPad: true, isRegularWidth: false) == false)
        #expect(ShellNavigationPolicy.showsSidebar(isPad: false, isRegularWidth: true) == false)
        #expect(ShellNavigationPolicy.showsSidebar(isPad: false, isRegularWidth: false) == false)
    }
}

@Suite("Bilibili Link Parsing & Resolution")
struct BiliLinkParsingTests {
    @Test("Video URLs with query parameters resolve natively instead of failing")
    func videoURLsWithQueryParamsResolveNatively() {
        let withQueries = URL(
            string: "https://www.bilibili.com/video/BV1xx411c7mD?p=2&t=30&spmid=333.1007&share_copy=hi&from=search"
        )!
        #expect(BiliURLParser.localResult(withQueries) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let schemeWithQuery = URL(string: "bilibili://video/BV1xx411c7mD?from=share&t=12")!
        #expect(BiliURLParser.localResult(schemeWithQuery) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let shortVideoPath = URL(string: "https://www.bilibili.com/s/video/av170001?p=3")!
        #expect(BiliURLParser.localResult(shortVideoPath) == .native(.videoDetail(.aid(170001))))

        let festivalURL = URL(string: "https://www.bilibili.com/festival/2025?bvid=bv1xx411c7mD")!
        #expect(BiliURLParser.localResult(festivalURL) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let listURL = URL(string: "https://www.bilibili.com/list/watchlater?bvid=BV1xx411c7mD")!
        #expect(BiliURLParser.localResult(listURL) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let mediaListPath = URL(string: "https://www.bilibili.com/medialist/play/ml12345/BV1xx411c7mD")!
        #expect(BiliURLParser.localResult(mediaListPath) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let mediaListQuery = URL(string: "https://www.bilibili.com/medialist/play/ml12345?aid=456789")!
        #expect(BiliURLParser.localResult(mediaListQuery) == .native(.videoDetail(.aid(456789))))
    }

    @Test("Shortener paths reject false-positive BV/AID codes and resolve valid direct IDs")
    func shortenerPathValidation() {
        let falsePositiveBV = URL(string: "https://b23.tv/bv3K9xQ")!
        #expect(BiliLinkResolver.resolve(url: falsePositiveBV) == .needsRedirect(falsePositiveBV))
        #expect(BiliURLParser.localResult(falsePositiveBV) == nil)

        let numericShortCode = URL(string: "https://b23.tv/123456")!
        #expect(BiliLinkResolver.resolve(url: numericShortCode) == .needsRedirect(numericShortCode))

        let epShortLink = URL(string: "https://b23.tv/ep123456")!
        #expect(BiliLinkResolver.resolve(url: epShortLink) == .needsRedirect(epShortLink))

        let validBVShort = URL(string: "https://b23.tv/BV1xx411c7mD")!
        #expect(BiliURLParser.localResult(validBVShort) == .native(.videoDetail(.bvid("BV1xx411c7mD"))))

        let validAVShort = URL(string: "https://acg.tv/av170001")!
        #expect(BiliURLParser.localResult(validAVShort) == .native(.videoDetail(.aid(170001))))

        let validSeasonShort = URL(string: "https://b23.tv/ss34430")!
        #expect(BiliURLParser.localResult(validSeasonShort) == .native(.bangumiDetail(34430)))

        for domain in ["b23.tv", "bili2233.cn", "acg.tv", "bili22.cn", "bili23.cn", "bili33.cn"] {
            let shortURL = URL(string: "https://\(domain)/AbCdEfG")!
            #expect(BiliLinkHostPolicy.isShortener(shortURL.host) == true)
            #expect(BiliURLParser.handlesContent(shortURL) == true)
            #expect(BiliLinkResolver.resolve(url: shortURL) == .needsRedirect(shortURL))
        }
    }

    @Test("Major Bilibili web paths resolve to native destinations")
    func bilibiliWebPaths() {
        let bangumiSS = URL(string: "https://www.bilibili.com/bangumi/play/ss34430")!
        #expect(BiliURLParser.parse(bangumiSS) == .bangumiDetail(34430))

        let searchAll = URL(string: "https://search.bilibili.com/all?from_source=webcommentline_search&keyword=SwiftUI")!
        #expect(BiliURLParser.parse(searchAll) == .search(.all, keyword: "SwiftUI"))

        let searchVideo = URL(string: "https://search.bilibili.com/video?keyword=Metal")!
        #expect(BiliURLParser.parse(searchVideo) == .search(.video, keyword: "Metal"))

        let searchUser = URL(string: "https://search.bilibili.com/upuser?keyword=Bilibili")!
        #expect(BiliURLParser.parse(searchUser) == .search(.user, keyword: "Bilibili"))

        let mobileSearch = URL(string: "https://m.bilibili.com/search?keyword=iPad")!
        #expect(BiliURLParser.parse(mobileSearch) == .search(.all, keyword: "iPad"))

        let mobileDynamic = URL(string: "https://m.bilibili.com/dynamic/987654321")!
        #expect(BiliURLParser.parse(mobileDynamic) == .momentDetail("987654321"))

        let webDynamic = URL(string: "https://www.bilibili.com/dynamic/987654321")!
        #expect(BiliURLParser.parse(webDynamic) == .momentDetail("987654321"))

        let tDynamic = URL(string: "https://t.bilibili.com/987654321")!
        #expect(BiliURLParser.parse(tDynamic) == .momentDetail("987654321"))

        let opus = URL(string: "https://www.bilibili.com/opus/987654321")!
        #expect(BiliURLParser.parse(opus) == .momentDetail("987654321"))

        let articleUpper = URL(string: "https://www.bilibili.com/read/CV123456")!
        #expect(BiliURLParser.parse(articleUpper) == .articleReader(123456))

        let articleMobilePath = URL(string: "https://www.bilibili.com/read/mobile/123456")!
        #expect(BiliURLParser.parse(articleMobilePath) == .articleReader(123456))

        let articleMobileQuery = URL(string: "https://www.bilibili.com/read/mobile?id=123456")!
        #expect(BiliURLParser.parse(articleMobileQuery) == .articleReader(123456))

        let liveH5 = URL(string: "https://live.bilibili.com/h5/21452505")!
        #expect(BiliURLParser.parse(liveH5) == .liveRoom(21452505))
    }

    @Test("Case-insensitive bilibili:// deep links parse all supported hosts")
    func bilibiliCustomSchemeParsing() {
        #expect(BiliURLParser.parse(URL(string: "bilibili://video/av123")!) == .videoDetail(.aid(123)))
        #expect(BiliURLParser.parse(URL(string: "BILIBILI://video/bv1xx411c7mD")!) == .videoDetail(.bvid("BV1xx411c7mD")))
        #expect(BiliURLParser.parse(URL(string: "bilibili://video/170001")!) == .videoDetail(.aid(170001)))
        #expect(BiliURLParser.parse(URL(string: "bilibili://live/21452505")!) == .liveRoom(21452505))
        #expect(BiliURLParser.parse(URL(string: "bilibili://space/42")!) == .userSpace(42))
        #expect(BiliURLParser.parse(URL(string: "bilibili://author/42")!) == .userSpace(42))
        #expect(BiliURLParser.parse(URL(string: "bilibili://user/42")!) == .userSpace(42))
        #expect(BiliURLParser.parse(URL(string: "bilibili://opus/detail/888999")!) == .momentDetail("888999"))
        #expect(BiliURLParser.parse(URL(string: "bilibili://following/detail/888999")!) == .momentDetail("888999"))
        #expect(BiliURLParser.parse(URL(string: "bilibili://dt/888999")!) == .momentDetail("888999"))
        #expect(BiliURLParser.parse(URL(string: "bilibili://article/cv654")!) == .articleReader(654))
        #expect(BiliURLParser.parse(URL(string: "bilibili://read/654")!) == .articleReader(654))
        #expect(BiliURLParser.parse(URL(string: "bilibili://bangumi/season/34430")!) == .bangumiDetail(34430))
        #expect(BiliURLParser.parse(URL(string: "bilibili://pgc/season/34430")!) == .bangumiDetail(34430))
        #expect(BiliURLParser.parse(URL(string: "bilibili://search?keyword=Swift")!) == .search(.all, keyword: "Swift"))

        let browserVideo = URL(
            string: "bilibili://browser?url=https%3A%2F%2Fwww.bilibili.com%2Fvideo%2FBV1xx411c7mD"
        )!
        #expect(BiliURLParser.parse(browserVideo) == .videoDetail(.bvid("BV1xx411c7mD")))

        let browserActivity = URL(
            string: "bilibili://browser?url=https%3A%2F%2Fwww.bilibili.com%2Fblackboard%2Factivity.html"
        )!
        #expect(
            BiliURLParser.localResult(browserActivity)
                == .native(.inAppWeb(URL(string: "https://www.bilibili.com/blackboard/activity.html")!))
        )
    }

    @Test("Unknown Bilibili HTTP(S) URLs open directly in InAppWebView; unmapped custom schemes remain unsupported")
    func unknownBilibiliWebRoutesToInAppWeb() {
        let activity = URL(string: "https://www.bilibili.com/blackboard/activity-xyz.html?spm_id_from=333.1")!
        #expect(
            BiliURLParser.localResult(activity)
                == .native(.inAppWeb(URL(string: "https://www.bilibili.com/blackboard/activity-xyz.html")!))
        )

        let bangumiEP = URL(string: "https://www.bilibili.com/bangumi/play/ep123456")!
        #expect(BiliURLParser.localResult(bangumiEP) == .native(.inAppWeb(bangumiEP)))

        let unmappedScheme = URL(string: "bilibili://unknown-feature/123")!
        #expect(BiliURLParser.localResult(unmappedScheme) == .unsupported(unmappedScheme))
    }

    @Test("ArticleContentParser preserves anchor links and UIKitDynamicRichTextBuilder strips CJK punctuation")
    func richTextAndArticleLinkExtraction() {
        let html = #"<div id="read-article-holder"><p>See <a href="https://www.bilibili.com/video/BV1xx411c7mD">this video</a> now.</p><figure><img src="https://i0.hdslb.com/bfs/article/sample.jpg"></figure></div>"#
        let parsed = ArticleContentParser.parseIndexed(pageHTML: html)
        #expect(parsed.blocks.count == 2)
        #expect(parsed.indexedBlocks.count == 2)
        #expect(parsed.imageURLs == [URL(string: "https://i0.hdslb.com/bfs/article/sample.jpg")!])
        #expect(parsed.indexedBlocks.first?.imageIndex == nil)
        #expect(parsed.indexedBlocks.last?.imageIndex == 0)
        if case .paragraph(let attributed) = parsed.blocks.first {
            #expect(String(attributed.characters) == "See this video now.")
            let links = attributed.runs.compactMap { $0.link }
            #expect(links == [URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")!])
        } else {
            Issue.record("Expected paragraph block")
        }

        let inline = UIKitDynamicRichTextBuilder.inlineLinks(
            in: "点击链接https://b23.tv/abc123。或者看（https://www.bilibili.com/video/BV1xx411c7mD）！"
        )
        #expect(inline["https://b23.tv/abc123"] == URL(string: "https://b23.tv/abc123"))
        #expect(
            inline["https://www.bilibili.com/video/BV1xx411c7mD"]
                == URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")
        )
    }

    @Test("ClipboardLinkDetector supports shortener share links")
    func clipboardShortenerDetection() {
        let shareText = "【测试视频】 https://b23.tv/AbCdEfG"
        let suggestion = ClipboardLinkDetector.suggestion(for: shareText)
        #expect(suggestion?.action == .shortLink(URL(string: "https://b23.tv/AbCdEfG")!))
    }

    @Test("MusicCoverAspectPolicy, MusicDestination, MusicDetail, and MusicRecommendVideo support square covers, copy helpers, and in-app routes")
    func musicDetailCoverCopyAndNavigationHelpers() throws {
        #expect(!MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 500, height: 500)))
        #expect(!MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 400, height: 600)))
        #expect(MusicCoverAspectPolicy.isWidescreen(size: CGSize(width: 1280, height: 720)))

        let ref = try #require(MusicReference(musicID: "MA406539453952182640", originAid: 12345, originCid: 67890))
        let dest = MusicDestination(reference: ref, titleSeed: "发现《安和桥》")
        #expect(dest.cleanedTitleSeed == "安和桥")
        #expect(dest.originVideoID == .aid(12345))

        let detailJSON = """
        {
          "music_title": "安和桥",
          "origin_artist_list": "宋冬野",
          "mv_aid": 0,
          "mv_bvid": "",
          "mv_cover": "http://i0.hdslb.com/bfs/station_src/music_metadata/cover.jpg",
          "album": "安和桥北",
          "listen_pv": 3034546224,
          "music_rank": "热歌榜NO.14",
          "artists_list": [{"mid": 0, "name": "宋冬野", "face": "", "identity": "演唱者"}]
        }
        """.data(using: .utf8)!
        let detail = try JSONDecoder().decode(MusicDetail.self, from: detailJSON)
        #expect(detail.cleanTitle == "安和桥")
        #expect(detail.artistText == "宋冬野")
        #expect(detail.formattedArtistAndTitle == "宋冬野 - 安和桥")
        #expect(detail.inAppSearchKeyword == "安和桥 宋冬野")
        #expect(detail.cleanRank == "热歌榜NO.14")
        #expect(detail.listenPv == 3034546224)
        #expect(detail.mvVideoID == nil)
        #expect(detail.displayArtists.first?.cleanIdentity == "演唱者")

        let videoJSON = """
        {
          "aid": 114770116156321,
          "bvid": "BV1CcgrzFEMQ",
          "cid": 30769217843,
          "cover": "http://i2.hdslb.com/bfs/archive/sample.jpg",
          "title": " 《安和桥》现场版 ",
          "mid": 9666167,
          "up_nick_name": "VV音乐局",
          "play": 1062598,
          "danmu": 1388,
          "duration": 251,
          "label": "人气飙升"
        }
        """.data(using: .utf8)!
        let video = try JSONDecoder().decode(MusicRecommendVideo.self, from: videoJSON)
        #expect(video.videoID == .bvid("BV1CcgrzFEMQ"))
        #expect(video.cleanTitle == "《安和桥》现场版")
        #expect(video.cleanOwnerName == "VV音乐局")
        #expect(video.coverURL == "https://i2.hdslb.com/bfs/archive/sample.jpg")
        #expect(video.cleanBadgeLabel == "人气飙升")
    }

    @MainActor
    @Test("DynamicsWaterfallCollectionLayout and DynamicsWaterfallSummary compute 2/3/4 columns and staggered card summaries")
    func dynamicsWaterfallLayoutAndSummaryExtraction() throws {
        #expect(DynamicsWaterfallCollectionLayout.columnCount(for: 393, isAccessibilityCategory: false) == 2)
        #expect(DynamicsWaterfallCollectionLayout.columnCount(for: 440, isAccessibilityCategory: false) == 2)
        #expect(DynamicsWaterfallCollectionLayout.columnCount(for: 768, isAccessibilityCategory: false) == 3)
        #expect(DynamicsWaterfallCollectionLayout.columnCount(for: 1024, isAccessibilityCategory: false) == 4)
        #expect(DynamicsWaterfallCollectionLayout.columnCount(for: 393, isAccessibilityCategory: true) == 1)

        #expect(abs(DynamicsWaterfallSummary.clampAspectRatio(width: 900, height: 1200) - 1.3333) < 0.01)
        #expect(DynamicsWaterfallSummary.clampAspectRatio(width: 400, height: 2000) == 1.35)
        #expect(DynamicsWaterfallSummary.clampAspectRatio(width: 2000, height: 400) == 0.65)
        #expect(DynamicsWaterfallSummary.clampAspectRatio(width: nil, height: nil) == 1.0)

        let drawJSON = """
        {
          "id_str": "987654321",
          "type": "DYNAMIC_TYPE_DRAW",
          "modules": {
            "module_author": {"mid": 42, "name": "画师A", "face": "http://i0.hdslb.com/bfs/face/a.jpg"},
            "module_dynamic": {
              "desc": {"text": "今日份摸鱼速涂"},
              "major": {
                "type": "MAJOR_TYPE_DRAW",
                "draw": {
                  "items": [
                    {"src": "http://i0.hdslb.com/bfs/album/1.jpg", "width": 1000, "height": 1300},
                    {"src": "http://i0.hdslb.com/bfs/album/2.jpg", "width": 1000, "height": 1000}
                  ]
                }
              }
            },
            "module_stat": {"like": {"count": 128, "status": true}, "comment": {"count": 19}}
          }
        }
        """.data(using: .utf8)!
        let drawItem = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: drawJSON)
        let summary = DynamicsWaterfallSummary.extract(from: drawItem)
        #expect(summary.postID == "987654321")
        #expect(summary.coverURL == "https://i0.hdslb.com/bfs/album/1.jpg")
        #expect(abs(summary.coverAspectRatio - 1.3) < 0.001)
        #expect(summary.topBadge == .photoCount(2))
        #expect(summary.bodyText == "今日份摸鱼速涂")
        #expect(summary.authorName == "画师A")
        #expect(summary.authorMID == 42)
        #expect(summary.fallbackLikeCount == 128)
        #expect(summary.fallbackLiked == true)
    }

    @Test("VideoEpisodeDrawerDisplayMode computes adaptive grid columns and filters parts by number or title")
    func videoEpisodeDrawerDisplayModeHelpers() throws {
        let shortPagesJSON = """
        [
          {"cid": 1, "page": 1, "part": "01", "duration": 120},
          {"cid": 2, "page": 2, "part": "02", "duration": 130}
        ]
        """.data(using: .utf8)!
        let shortPages = try JSONDecoder().decode([VideoInfo.VideoPage].self, from: shortPagesJSON)
        #expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: shortPages, isRegularWidth: false) == 4)
        #expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: shortPages, isRegularWidth: true) == 5)

        let longPagesJSON = """
        [
          {"cid": 10, "page": 1, "part": "第一章 Swift 并发基础与 Actor 模型", "duration": 900},
          {"cid": 20, "page": 2, "part": "第二章 Structured Concurrency 实战", "duration": 1020}
        ]
        """.data(using: .utf8)!
        let longPages = try JSONDecoder().decode([VideoInfo.VideoPage].self, from: longPagesJSON)
        #expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: longPages, isRegularWidth: false) == 2)
        #expect(VideoEpisodeDrawerDisplayMode.partGridColumnCount(pages: longPages, isRegularWidth: true) == 3)
        #expect(VideoEpisodeDrawerDisplayMode.matchesPart(longPages[0], query: "P1"))
        #expect(VideoEpisodeDrawerDisplayMode.matchesPart(longPages[1], query: "Structured"))
        #expect(!VideoEpisodeDrawerDisplayMode.matchesPart(longPages[0], query: "Structured"))
        #expect(VideoEpisodeDrawerDisplayMode.list.next == .grid)
        #expect(VideoEpisodeDrawerDisplayMode.grid.next == .list)
    }

    @MainActor
    @Test("MomentForwardRow formattedForwardText highlights @mentions and falls back cleanly")
    func momentForwardFormattedText() throws {
        let nodesJSON = """
        [
          {"type": "RICH_TEXT_NODE_TYPE_TEXT", "text": "转发动态 "},
          {"type": "RICH_TEXT_NODE_TYPE_AT", "text": "@测试UP主"},
          {"type": "RICH_TEXT_NODE_TYPE_TEXT", "text": "：支持一下"}
        ]
        """.data(using: .utf8)!
        let nodes = try JSONDecoder().decode([DynamicRichContent.Node].self, from: nodesJSON)
        let formatted = MomentForwardRow.formattedForwardText(rawText: nil, nodes: nodes)
        #expect(formatted != nil)
        #expect(String(formatted!.characters) == "转发动态 @测试UP主：支持一下")

        let plain = MomentForwardRow.formattedForwardText(rawText: "  纯文本转发  ", nodes: nil)
        #expect(plain != nil)
        #expect(String(plain!.characters) == "纯文本转发")

        let empty = MomentForwardRow.formattedForwardText(rawText: "   ", nodes: [])
        #expect(empty == nil)
    }

    @MainActor
    @Test("Moment detail metadata, archive stats, full-width single image layout, and commentThread route")
    func momentDetailEditorialRefinements() throws {
        let detailJSON = """
        {
          "id_str": "1029384756",
          "modules": {
            "module_author": {
              "name": "测试UP",
              "face": "https://i0.hdslb.com/bfs/face/member/noface.jpg",
              "mid": 8888,
              "following": true,
              "pub_ts": 1700000000,
              "pub_location_text": "IP属地：上海",
              "pub_action": "投稿了视频"
            },
            "module_dynamic": {
              "desc": {"text": "这是一段动态详情正文"},
              "major": {
                "type": "MAJOR_TYPE_ARCHIVE",
                "archive": {
                  "aid": "123",
                  "bvid": "BV1xx411c7mD",
                  "title": "测试视频标题",
                  "cover": "https://i0.hdslb.com/bfs/archive/sample.jpg",
                  "duration_text": "05:20",
                  "stat": {"play": "12.8万", "danmaku": "642"}
                }
              }
            }
          }
        }
        """.data(using: .utf8)!
        let item = try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: detailJSON)
        let author = try #require(item.modules?.moduleAuthor)
        #expect(author.following == true)
        #expect(author.pubLocationText == "IP属地：上海")
        #expect(author.pubAction == "投稿了视频")
        let footer = try #require(author.detailMetaFooterText)
        #expect(footer.contains("IP属地：上海"))
        #expect(!footer.contains("\u{00B7}"))

        let archive = try #require(item.modules?.moduleDynamic?.major?.archive)
        let statSub = try #require(archive.formattedStatSubtitle)
        #expect(statSub.contains("12.8万"))
        #expect(statSub.contains("642"))
        #expect(!statSub.contains("\u{00B7}"))

        let feedLayout = UIKitDynamicDrawGridView.computeLayout(
            count: 1,
            firstPixelSize: CGSize(width: 1200, height: 900),
            availableWidth: 390,
            maxWidth: nil,
            fullWidthSingleImage: false
        )
        let detailLayout = UIKitDynamicDrawGridView.computeLayout(
            count: 1,
            firstPixelSize: CGSize(width: 1200, height: 900),
            availableWidth: 390,
            maxWidth: nil,
            fullWidthSingleImage: true
        )
        #expect(feedLayout.frames[0].width <= 320)
        #expect(detailLayout.frames[0].width == 390)
        #expect(detailLayout.frames[0].height == 293)

        let vm = MomentDetailViewModel()
        vm.item = item
        #expect(vm.copyableBodyText == "这是一段动态详情正文")
        #expect(MomentDetailViewModel.shareURL(for: "1029384756")?.absoluteString == "https://t.bilibili.com/1029384756")

        let commentJSON = """
        {
          "rpid": 777,
          "oid": 123,
          "mid": 8888,
          "rcount": 5,
          "count": 5,
          "like": 10,
          "ctime": 1700000000,
          "member": {"mid": "8888", "uname": "测试UP", "avatar": ""},
          "content": {"message": "置顶评论"}
        }
        """.data(using: .utf8)!
        let rootComment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: commentJSON)
        let route = Route.commentThread(CommentThreadRouteTarget(
            oid: 123, type: 1, upMid: 8888, highlightRpid: nil, root: rootComment
        ))
        #expect(!route.requiresCoverCloseButton)
        #expect(RouteColumn.of(route) == .detail)
    }
}

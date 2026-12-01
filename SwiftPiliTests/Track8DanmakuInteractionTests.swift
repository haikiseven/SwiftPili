import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import SwiftPili

@Suite("Track 8: Interactive On-Screen Danmaku Tap & Filtering")
struct Track8DanmakuInteractionTests {
    private static func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.swiftpili.tests.danmakuinteraction.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    private static func makeDummyImage(width: CGFloat = 100, height: CGFloat = 24) throws -> DanmakuTextRasterizer.Image {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: max(1, Int(width)),
                height: max(1, Int(height)),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        let cgImage = try #require(context.makeImage())
        return DanmakuTextRasterizer.Image(width: width, height: height, scale: 1, contents: cgImage)
    }

    @MainActor
    private static func makeController(
        viewport: CGSize = CGSize(width: 400, height: 240),
        image: DanmakuTextRasterizer.Image
    ) -> DanmakuRenderController {
        let controller = DanmakuRenderController(
            viewport: viewport,
            laneCount: 6,
            displayScale: 1,
            rasterize: { _, canRender, completion in
                guard canRender(image.width) else {
                    completion(nil)
                    return
                }
                completion(image)
            },
            canDisplay: { true }
        )
        let prefs = DanmakuRenderPreferences(
            opacity: 1,
            fontScale: 1,
            scrollLifetime: 8,
            displayArea: 1,
            showsScroll: true,
            showsTop: true,
            showsBottom: true,
            avoidsOverlap: false
        )
        controller.resize(
            viewport: viewport,
            picture: CGRect(origin: .zero, size: viewport),
            presentation: .inline,
            preferences: prefs,
            force: true
        )
        return controller
    }

    @MainActor
    private static func waitUntil(
        maxTicks: Int = 50,
        condition: @MainActor () -> Bool
    ) async {
        for _ in 0 ..< maxTicks {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("DanmakuRenderPreferences blocks matching midHash while admitting empty midHash and self-sent bullets")
    func senderHashBlockingAndSelfSentPassThrough() throws {
        let (defaults, suiteName) = try Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(DanmakuRenderPreferences.addBlockedSenderHash("AbCd1234", in: defaults) == true)
        #expect(DanmakuRenderPreferences.addBlockedSenderHash("abcd1234", in: defaults) == false)

        let prefs = DanmakuRenderPreferences.load(defaults)
        #expect(prefs.blockedSenderHashes == ["abcd1234"])

        let blockedElem = DanmakuElem(
            id: 101,
            progress: 5,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "ABCD1234",
            content: "Hello",
            idStr: "101"
        )
        let otherSenderElem = DanmakuElem(
            id: 102,
            progress: 5,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "99887766",
            content: "Hello",
            idStr: "102"
        )
        let emptyHashElem = DanmakuElem(
            id: 103,
            progress: 5,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "",
            content: "Anonymous",
            idStr: "103"
        )
        let selfSentEmptyHashElem = DanmakuElem(
            id: 104,
            progress: 5,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "",
            content: "My comment",
            idStr: "104",
            isSelfSent: true
        )
        let selfSentMatchingHashElem = DanmakuElem(
            id: 105,
            progress: 5,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "abcd1234",
            content: "My comment",
            idStr: "105",
            isSelfSent: true
        )

        #expect(prefs.admitsElement(blockedElem) == false)
        #expect(prefs.admitsElement(otherSenderElem) == true)
        #expect(prefs.admitsElement(emptyHashElem) == true)
        #expect(prefs.admitsElement(selfSentEmptyHashElem) == true)
        #expect(prefs.admitsElement(selfSentMatchingHashElem) == true)

        #expect(DanmakuRenderPreferences.removeBlockedSenderHash("abcd1234", in: defaults) == true)
        let reloaded = DanmakuRenderPreferences.load(defaults)
        #expect(reloaded.blockedSenderHashes.isEmpty)
        #expect(reloaded.admitsElement(blockedElem) == true)
    }

    @Test("DanmakuRenderPreferences keyword helper deduplicates case-insensitively and persists")
    func keywordBlockingHelper() throws {
        let (defaults, suiteName) = try Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(DanmakuRenderPreferences.addBlockedKeyword("  Spoiler  ", in: defaults) == true)
        #expect(DanmakuRenderPreferences.addBlockedKeyword("spoiler", in: defaults) == false)
        #expect(DanmakuRenderPreferences.addBlockedKeyword("   ", in: defaults) == false)

        let prefs = DanmakuRenderPreferences.load(defaults)
        #expect(prefs.blockedKeywords == ["Spoiler"])
        #expect(prefs.blocks("Huge SPOILER alert") == true)
    }

    @Test("DanmakuRenderController analytical hit-testing and removeMatching immediately clean up sublayers")
    @MainActor
    func analyticalHitTestingAndImmediatePrune() async throws {
        let image = try Self.makeDummyImage(width: 100, height: 24)
        let controller = Self.makeController(viewport: CGSize(width: 400, height: 240), image: image)

        let scrollElem = DanmakuElem(
            id: 201,
            progress: 10.0,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "sender01",
            content: "Scrolling bullet",
            idStr: "201"
        )
        let topElem = DanmakuElem(
            id: 202,
            progress: 12.0,
            mode: 5,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "sender02",
            content: "Top fixed bullet",
            idStr: "202"
        )

        // Pause clock at mediaTime = 14.0 (midway through scrollElem's 8s lifetime: 10...18, and inside topElem's 4s: 12...16)
        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 14.0, beginTime: 0),
            mediaTime: 14.0
        )
        controller.admit([scrollElem, topElem], laneHeight: 24)
        await Self.waitUntil { controller.liveBulletCount == 2 }
        #expect(controller.liveBulletCount == 2)
        #expect(controller.container.sublayers?.count == 2)

        // At t = 14.0, scrollElem (beginTime = 10, duration = 8) is at fraction = 0.5 -> centerX = 200.
        // topElem is centered at midX = 200 on top lane 0.
        let topHit = controller.hitTestBullet(at: CGPoint(x: 200, y: 17))
        let hit = try #require(topHit)
        #expect(hit.elem.id == 202 || hit.elem.id == 201)

        // Test ergonomic edge hit (+4 horizontal / +6 vertical expansion)
        let expandedEdgePoint = CGPoint(
            x: hit.anchorRectInOverlay.maxX + 3,
            y: hit.anchorRectInOverlay.maxY + 5
        )
        let edgeHit = controller.hitTestBullet(at: expandedEdgePoint)
        #expect(edgeHit?.elem.id == hit.elem.id)

        // Miss far away
        #expect(controller.hitTestBullet(at: CGPoint(x: 10, y: 230)) == nil)

        // Prune sender01 immediately
        controller.removeMatching { $0.midHash == "sender01" }
        #expect(controller.liveBulletCount == 1)
        #expect(controller.container.sublayers?.count == 1)

        // Remaining bullet is sender02
        let remainingHit = try #require(controller.hitTestBullet(at: CGPoint(x: 200, y: 17)))
        #expect(remainingHit.elem.id == 202)
        #expect(remainingHit.displayText == "Top fixed bullet")

        // Prune sender02
        controller.removeMatching { $0.midHash == "sender02" }
        #expect(controller.liveBulletCount == 0)
        #expect((controller.container.sublayers ?? []).isEmpty)
        #expect(controller.hitTestBullet(at: CGPoint(x: 200, y: 17)) == nil)
    }

    @Test("Mode 7 advanced danmaku stores parsed script.text as displayText rather than raw JSON")
    @MainActor
    func advancedMode7DisplayTextExtraction() async throws {
        let image = try Self.makeDummyImage(width: 80, height: 24)
        let controller = Self.makeController(viewport: CGSize(width: 400, height: 240), image: image)

        let rawJSON = #"[0.25,0.5,"1-1",5,"Parsed Advanced Text",0,0,0.25,0.5,0,0,true,"SimHei",1]"#
        let advElem = DanmakuElem(
            id: 301,
            progress: 2.0,
            mode: 7,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "advsender",
            content: rawJSON,
            idStr: "301"
        )

        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 3.0, beginTime: 0),
            mediaTime: 3.0
        )
        controller.admit([advElem], laneHeight: 24)
        await Self.waitUntil { controller.liveBulletCount == 1 }
        #expect(controller.liveBulletCount == 1)

        // startX = 0.25 * 400 = 100 (left), startY = 0.5 * 240 = 120 (top)
        // center = (100 + 40, 120 + 12) = (140, 132)
        let hit = try #require(controller.hitTestBullet(at: CGPoint(x: 140, y: 132)))
        #expect(hit.elem.id == 301)
        #expect(hit.displayText == "Parsed Advanced Text")
        #expect(!hit.displayText.hasPrefix("["))
    }

    @Test("PlayerDanmakuTapOverlay clamps popover safely inside portrait and landscape chrome insets")
    @MainActor
    func popoverPositionClamping() {
        let portraitInsets = PlayerChromeInsets(top: 59, bottom: 34, horizontal: 16)
        let portraitSize = CGSize(width: 390, height: 844)
        let cardSize = CGSize(width: 300, height: 92)

        #expect(
            PlayerDanmakuTapOverlay.overlayTopOffset(
                viewportSize: portraitSize,
                mode: .vod,
                chromeInsets: portraitInsets
            ) == 59
        )
        #expect(
            PlayerDanmakuTapOverlay.overlayTopOffset(
                viewportSize: CGSize(width: 844, height: 390),
                mode: .vod,
                chromeInsets: portraitInsets
            ) == 0
        )

        // Anchor near top-left edge should flip below and stay clamped inside safe margins
        let topLeftAnchor = CGRect(x: 0, y: 60, width: 60, height: 22)
        let center = PlayerDanmakuTapOverlay.popoverCenter(
            anchorRectInStage: topLeftAnchor,
            cardSize: cardSize,
            viewportSize: portraitSize,
            chromeInsets: portraitInsets
        )
        #expect(center.x - cardSize.width / 2 >= portraitInsets.horizontal + 12)
        #expect(center.y - cardSize.height / 2 >= portraitInsets.top + 12)
        #expect(center.y > topLeftAnchor.maxY)
    }
}

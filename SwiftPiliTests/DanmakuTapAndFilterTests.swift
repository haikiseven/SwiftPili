import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import SwiftPili

private final class HighEnergyFetchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func nextAttempt() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var attempts: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@Suite("Danmaku Tap, Filtering & High-Energy Store Polish")
struct DanmakuTapAndFilterTests {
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
        maxTicks: Int = 60,
        condition: @MainActor () -> Bool
    ) async {
        for _ in 0 ..< maxTicks {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - High-Energy Sliding Window Accumulation, PBP Hidden & Retry

    @Test("Accumulates per-segment danmaku buckets across sliding-window evictions without losing earlier peaks")
    @MainActor
    func highEnergySlidingWindowSegmentAccumulation() {
        let store = PlayerHighEnergyStore()
        let duration: TimeInterval = 720 // Two 360s segments

        // Segment 1: heavy cluster around t = 90s (12.5% -> bucket ~10 of 80)
        let seg1Elems: [DanmakuElem] = (0 ..< 25).map { idx in
            DanmakuElem(
                id: Int64(idx + 1),
                progress: 85.0 + Double(idx % 10),
                mode: 1,
                fontSize: 25,
                color: 0xFF_FF_FF,
                midHash: "u1",
                content: "seg1-\(idx)",
                idStr: "\(idx + 1)"
            )
        }
        store.ingestDanmakuSegments([1: DanmakuTimeIndex(seg1Elems)], aid: 1001, cid: 2001, duration: duration)

        let pointsAfterSeg1 = store.points(aid: 1001, cid: 2001)
        #expect(pointsAfterSeg1.count == PlayerHighEnergyStore.defaultSampleCount)
        #expect(store.accumulatedSegmentIndices(aid: 1001, cid: 2001) == [1])
        let earlyMaxBefore = pointsAfterSeg1[6 ... 15].max() ?? 0
        let lateMaxBefore = pointsAfterSeg1[55 ... 68].max() ?? 0
        #expect(earlyMaxBefore > 0.7)
        #expect(lateMaxBefore == 0)

        // Simulate DanmakuSegmentStore sliding window evicting segment 1 while loading segment 2 (count remains 1).
        let seg2Elems: [DanmakuElem] = (0 ..< 30).map { idx in
            DanmakuElem(
                id: Int64(100 + idx),
                progress: 535.0 + Double(idx % 10), // ~75% -> bucket ~60 of 80
                mode: 1,
                fontSize: 25,
                color: 0xFF_FF_FF,
                midHash: "u2",
                content: "seg2-\(idx)",
                idStr: "\(100 + idx)"
            )
        }
        let revBefore = store.revision
        store.ingestDanmakuSegments([2: DanmakuTimeIndex(seg2Elems)], aid: 1001, cid: 2001, duration: duration)

        #expect(store.revision != revBefore)
        #expect(store.accumulatedSegmentIndices(aid: 1001, cid: 2001) == [1, 2])
        let pointsAfterSeg2 = store.points(aid: 1001, cid: 2001)
        let earlyMaxAfter = pointsAfterSeg2[6 ... 15].max() ?? 0
        let lateMaxAfter = pointsAfterSeg2[55 ... 68].max() ?? 0
        #expect(earlyMaxAfter > 0.5)
        #expect(lateMaxAfter > 0.7)
    }

    @Test("Respects PBP pbphide_1 without falling back to danmaku density")
    @MainActor
    func highEnergyPBPHiddenBlocksFallback() async {
        let hiddenJSON = Data("""
        {
          "step_sec": 3,
          "tagstr": "pbphide_1",
          "events": { "default": [10, 50, 100, 40] }
        }
        """.utf8)
        let store = PlayerHighEnergyStore { _ in hiddenJSON }
        store.loadIfNeeded(aid: 3001, cid: 4001, duration: 120)

        await Self.waitUntil { store.isHidden(aid: 3001, cid: 4001) }
        #expect(store.isHidden(aid: 3001, cid: 4001) == true)
        #expect(store.points(aid: 3001, cid: 4001).isEmpty)
        #expect(store.canAcceptDanmakuFallback(aid: 3001, cid: 4001) == false)

        // Attempting to ingest danmaku segments must NOT override explicit pbphide_1.
        let elem = DanmakuElem(
            id: 1, progress: 30, mode: 1, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "h", content: "hi", idStr: "1"
        )
        store.ingestDanmakuSegments([1: DanmakuTimeIndex([elem])], aid: 3001, cid: 4001, duration: 120)
        #expect(store.points(aid: 3001, cid: 4001).isEmpty)
    }

    @Test("Transient PBP network error does not permanently cache empty entry and allows retry")
    @MainActor
    func highEnergyTransientErrorRetriesCleanly() async {
        let counter = HighEnergyFetchCounter()
        let validJSON = Data("""
        {
          "step_sec": 3,
          "tagstr": "pbp_v2",
          "events": { "default": [5, 25, 95, 30, 10] }
        }
        """.utf8)
        let store = PlayerHighEnergyStore { _ in
            if counter.nextAttempt() == 1 {
                throw URLError(.timedOut)
            }
            return validJSON
        }

        store.loadIfNeeded(aid: 5001, cid: 6001, duration: 120)
        await Self.waitUntil { counter.attempts == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(store.cachedCount == 0)
        #expect(store.points(aid: 5001, cid: 6001).isEmpty)

        // Second attempt should retry and populate points.
        store.loadIfNeeded(aid: 5001, cid: 6001, duration: 120)
        await Self.waitUntil { !store.points(aid: 5001, cid: 6001).isEmpty }
        #expect(counter.attempts == 2)
        #expect(store.points(aid: 5001, cid: 6001).max() == 1.0)
    }

    @Test("HighEnergyCurveOverlay.peakMarker requires global maximum >= 0.8")
    @MainActor
    func highEnergyPeakMarkerThreshold() {
        #expect(HighEnergyCurveOverlay.peakMarker(in: [0.2, 0.79, 0.4, 0.1]) == nil)
        let marker = HighEnergyCurveOverlay.peakMarker(in: [0.1, 0.5, 1.0, 0.85, 0.2])
        #expect(marker?.index == 2)
        #expect(marker?.fraction == 0.5)
        #expect(marker?.value == 1.0)
    }

    // MARK: - Danmaku Pause Re-Query Coordinates, Validation & Filtering

    @Test("currentHitRect(forIdentityKey:) tracks paused scroll position after 280ms delay and returns nil off-screen")
    @MainActor
    func pausedCoordinateRequeryMatchesScrolledPosition() async throws {
        let image = try Self.makeDummyImage(width: 100, height: 24)
        let controller = Self.makeController(viewport: CGSize(width: 400, height: 240), image: image)

        let bullet = DanmakuElem(
            id: 501,
            progress: 10.0,
            mode: 1,
            fontSize: 25,
            color: 0xFF_FF_FF,
            midHash: "sender501",
            content: "Moving bullet",
            idStr: "501"
        )

        // Tap occurs at t = 12.0
        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 12.0, beginTime: 0),
            mediaTime: 12.0
        )
        controller.admit([bullet], laneHeight: 24)
        await Self.waitUntil { controller.liveBulletCount == 1 }

        let rectAtTap = try #require(controller.currentHitRect(forIdentityKey: "501"))

        // 280ms later, playback pauses at t = 12.28
        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 12.28, beginTime: 0),
            mediaTime: 12.28
        )
        let rectAtPause = try #require(controller.currentHitRect(forIdentityKey: "501"))

        // Scroll distance = (400 + 100) * (0.28 / 8.0) = 17.5pt leftward
        let shift = rectAtTap.midX - rectAtPause.midX
        #expect(abs(shift - 17.5) < 0.5)
        #expect(abs(rectAtTap.midY - rectAtPause.midY) < 0.5)

        // Once scrolled completely past endsAt (t = 19.0), returns nil so caller falls back safely.
        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 19.0, beginTime: 0),
            mediaTime: 19.0
        )
        #expect(controller.currentHitRect(forIdentityKey: "501") == nil)
    }

    @Test("Relaxed server danmaku ID validation accepts valid numeric idStr when id <= 0")
    @MainActor
    func serverDanmakuIDValidation() {
        let uint64Overflow = DanmakuElem(
            id: -1, progress: 5, mode: 1, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "a", content: "overflow", idStr: "1844674407370955161"
        )
        let zeroIdValidStr = DanmakuElem(
            id: 0, progress: 5, mode: 1, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "b", content: "str-only", idStr: "9876543210123456789"
        )
        let zeroIdZeroStr = DanmakuElem(
            id: 0, progress: 5, mode: 1, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "c", content: "zero", idStr: "0"
        )
        let syntheticLocal = DanmakuElem(
            id: -42, progress: 5, mode: 1, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "d", content: "local", idStr: ""
        )

        #expect(DanmakuTapCoordinator.hasValidServerDanmakuID(uint64Overflow) == true)
        #expect(DanmakuTapCoordinator.hasValidServerDanmakuID(zeroIdValidStr) == true)
        #expect(DanmakuTapCoordinator.hasValidServerDanmakuID(zeroIdZeroStr) == false)
        #expect(DanmakuTapCoordinator.hasValidServerDanmakuID(syntheticLocal) == false)
    }

    @Test("Session change clears likedIdentityKeys and keyword prune removes live matching bullets")
    @MainActor
    func sessionLikedResetAndLiveKeywordPrune() async throws {
        let coordinator = DanmakuTapCoordinator()
        coordinator.recordLikedIdentityKeyForTesting("999001")
        #expect(coordinator.hasLikedIdentityKey("999001") == true)

        coordinator.syncLikedSession(for: UUID())
        #expect(coordinator.hasLikedIdentityKey("999001") == false)

        let image = try Self.makeDummyImage(width: 100, height: 24)
        let controller = Self.makeController(viewport: CGSize(width: 400, height: 240), image: image)
        coordinator.attachRenderer(controller)
        defer { coordinator.detachRenderer(controller) }

        let matching = DanmakuElem(
            id: 701, progress: 4.0, mode: 5, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "m1", content: "Massive SPOILER alert", idStr: "701"
        )
        let safe = DanmakuElem(
            id: 702, progress: 4.0, mode: 5, fontSize: 25, color: 0xFF_FF_FF,
            midHash: "m2", content: "Great cinematography", idStr: "702"
        )
        controller.applyTiming(
            DanmakuClockSync.LayerTiming(speed: 0, timeOffset: 5.0, beginTime: 0),
            mediaTime: 5.0
        )
        controller.admit([matching, safe], laneHeight: 24)
        await Self.waitUntil { controller.liveBulletCount == 2 }

        coordinator.pruneMatchingKeyword("spoiler")
        #expect(controller.liveBulletCount == 1)
        #expect(controller.currentHitRect(forIdentityKey: "701") == nil)
        #expect(controller.currentHitRect(forIdentityKey: "702") != nil)
    }

    @Test("Compact 211pt inline popover clears bottom controls and chrome holds stay independent")
    @MainActor
    func compactInlinePopoverAvoidanceAndIndependentHolds() {
        let insets = PlayerChromeInsets(top: 0, bottom: 0, horizontal: 0)
        let compactViewport = CGSize(width: 375, height: 211)
        let cardSize = CGSize(width: 316, height: 92)
        let lowerAnchor = CGRect(x: 120, y: 148, width: 90, height: 22)

        let center = PlayerDanmakuTapOverlay.popoverCenter(
            anchorRectInStage: lowerAnchor,
            cardSize: cardSize,
            viewportSize: compactViewport,
            chromeInsets: insets,
            showsControls: true,
            isFullscreen: false,
            isPortraitImmersive: false
        )
        // Bottom edge of popover must clear bottom controls (8pt pad + 48pt bar = 56pt -> max bottom <= 155pt)
        #expect(center.y + cardSize.height / 2 <= compactViewport.height - 55)

        let chrome = PlayerChromeState()
        chrome.danmakuPopoverHold = true
        #expect(chrome.danmakuSettingsHold == true)
        chrome.danmakuSettingsHold = false
        #expect(chrome.danmakuPopoverHold == true)
        #expect(chrome.danmakuSettingsHold == true)
        chrome.danmakuPopoverHold = false
        #expect(chrome.danmakuSettingsHold == false)
    }

    @Test("Playback preference keys default to true when unset")
    func playbackPreferencesDefaults() throws {
        let suiteName = "com.swiftpili.tests.playbackprefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(
            PlayerDefaultBool.resolve(
                key: PlayerPlaybackPreferences.highEnergyBarEnabledKey,
                defaultValue: true,
                defaults: defaults
            ) == true
        )
        #expect(
            PlayerDefaultBool.resolve(
                key: PlayerPlaybackPreferences.aiVideoSummaryEnabledKey,
                defaultValue: true,
                defaults: defaults
            ) == true
        )
        #expect(PlayerPlaybackPreferences.highEnergyBarEnabledKey == "player.highEnergyBarEnabled")
        #expect(PlayerPlaybackPreferences.aiVideoSummaryEnabledKey == "player.aiVideoSummaryEnabled")
    }
}

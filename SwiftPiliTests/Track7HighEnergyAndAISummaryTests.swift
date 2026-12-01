import CoreGraphics
import Foundation
import os
import Testing
@testable import SwiftPili

@Suite("Track 7: High-Energy Progress Bar & AI Video Summary")
struct Track7HighEnergyAndAISummaryTests {

    // MARK: - PBP JSON Decoding & Validation

    @Test("Decodes raw bvc.bilivideo.com/pbp/data JSON and normalizes samples into 64...96 range")
    func pbpDataDecodingAndNormalization() throws {
        let json = """
        {
          "step_sec": 3,
          "tagstr": "pbp_v2",
          "events": {
            "default": [10, 20, 40, 80, 100, 60, 30, 15, 5, 0]
          }
        }
        """

        let response = try #require(PlayerHighEnergyStore.decodePBPResponse(from: Data(json.utf8)))
        #expect(response.stepSec == 3)
        #expect(response.tagstr == "pbp_v2")
        #expect(response.isHidden == false)
        #expect(response.validEvents?.count == 10)

        let points = PlayerHighEnergyStore.parsePBPPoints(from: Data(json.utf8))
        #expect((PlayerHighEnergyStore.minSampleCount...PlayerHighEnergyStore.maxSampleCount).contains(points.count))
        #expect(points.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(points.max() == 1.0)
    }

    @Test("Rejects pbp/data when tagstr contains pbphide_1, step_sec <= 0, or events are empty/all-zero")
    func pbpDataRejectionCases() {
        let hiddenJSON = """
        {
          "step_sec": 3,
          "tagstr": "abc_pbphide_1_xyz",
          "events": { "default": [5, 10, 20, 30] }
        }
        """
        let hiddenResponse = PlayerHighEnergyStore.decodePBPResponse(from: Data(hiddenJSON.utf8))
        #expect(hiddenResponse?.isHidden == true)
        #expect(hiddenResponse?.validEvents == nil)
        #expect(PlayerHighEnergyStore.parsePBPPoints(from: Data(hiddenJSON.utf8)).isEmpty)

        let zeroStepJSON = """
        {
          "step_sec": 0,
          "tagstr": "",
          "events": { "default": [10, 20, 30] }
        }
        """
        #expect(PlayerHighEnergyStore.parsePBPPoints(from: Data(zeroStepJSON.utf8)).isEmpty)

        let negativeStepJSON = """
        {
          "step_sec": -2,
          "events": { "default": [10, 20, 30] }
        }
        """
        #expect(PlayerHighEnergyStore.parsePBPPoints(from: Data(negativeStepJSON.utf8)).isEmpty)

        let allZeroJSON = """
        {
          "step_sec": 5,
          "events": { "default": [0, 0, 0, 0] }
        }
        """
        #expect(PlayerHighEnergyStore.parsePBPPoints(from: Data(allZeroJSON.utf8)).isEmpty)

        let emptyEventsJSON = """
        {
          "step_sec": 5,
          "events": { "default": [] }
        }
        """
        #expect(PlayerHighEnergyStore.parsePBPPoints(from: Data(emptyEventsJSON.utf8)).isEmpty)
    }

    // MARK: - Bucket Normalization, Downsampling & Danmaku Fallback

    @Test("Downsamples large arrays, clamps targetCount to 64...96, and preserves peak location")
    func normalizationAndDownsampling() {
        var raw = [Double](repeating: 1.0, count: 400)
        for index in 195 ..< 205 {
            raw[index] = 100.0
        }

        let points = PlayerHighEnergyStore.normalizeSamples(raw, targetCount: 80)
        #expect(points.count == 80)
        #expect(points.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(points.max() == 1.0)

        let peakIndex = points.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
        #expect((36...44).contains(peakIndex))

        let clampedLow = PlayerHighEnergyStore.normalizeSamples(raw, targetCount: 12)
        #expect(clampedLow.count == PlayerHighEnergyStore.minSampleCount)

        let clampedHigh = PlayerHighEnergyStore.normalizeSamples(raw, targetCount: 512)
        #expect(clampedHigh.count == PlayerHighEnergyStore.maxSampleCount)

        #expect(PlayerHighEnergyStore.normalizeSamples([0, -5, .nan, .infinity]).isEmpty)
    }

    @Test("Builds smoothed high-energy samples from DanmakuElem and DanmakuTimeIndex fallback")
    func danmakuFallbackBuckets() {
        let elements: [DanmakuElem] = (0 ..< 40).map { idx in
            // Cluster heavily near t = 75s out of 100s
            let progress: TimeInterval = idx < 30 ? (72.0 + Double(idx % 6)) : Double(idx)
            return DanmakuElem(
                id: Int64(idx + 1),
                progress: progress,
                mode: 1,
                fontSize: 25,
                color: 0xFFFFFF,
                midHash: "hash\(idx)",
                content: "bullet \(idx)",
                idStr: "\(idx + 1)"
            )
        }

        let fromElems = PlayerHighEnergyStore.samplesFromDanmaku(
            elements: elements,
            duration: 100,
            targetCount: 80
        )
        #expect(fromElems.count == 80)
        #expect(fromElems.max() == 1.0)
        let peakIndex = fromElems.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
        #expect((54...64).contains(peakIndex))

        let index = DanmakuTimeIndex(elements)
        let fromIndices = PlayerHighEnergyStore.samplesFromDanmaku(
            indices: [index],
            duration: 100,
            targetCount: 80
        )
        #expect(fromIndices == fromElems)
    }

    @Test("PlayerHighEnergyStore enforces 32-entry LRU eviction cap")
    @MainActor
    func highEnergyStoreLRUEviction() {
        let store = PlayerHighEnergyStore()
        let sample = [CGFloat](repeating: 0.5, count: 64)

        for idx in 1 ... 35 {
            store.record(sample, aid: idx, cid: idx * 10)
        }
        #expect(store.cachedCount == PlayerHighEnergyStore.maxCachedEntries)
        #expect(store.points(aid: 1, cid: 10).isEmpty)
        #expect(store.points(aid: 3, cid: 30).isEmpty)
        #expect(store.points(aid: 4, cid: 40) == sample)
        #expect(store.points(aid: 35, cid: 350) == sample)

        store.clear()
        #expect(store.cachedCount == 0)
    }

    @Test("HighEnergyCurveShape builds a non-empty bounded path for valid points")
    func highEnergyCurveShapeBounds() {
        let emptyShape = HighEnergyCurveShape(points: [0.5])
        #expect(emptyShape.path(in: CGRect(x: 0, y: 0, width: 200, height: 18)).isEmpty)

        let shape = HighEnergyCurveShape(points: [0.0, 0.25, 1.0, 0.4, 0.0])
        let rect = CGRect(x: 0, y: 0, width: 200, height: 18)
        let path = shape.path(in: rect)
        #expect(!path.isEmpty)
        let bounds = path.boundingRect
        #expect(bounds.minX >= rect.minX - 0.5)
        #expect(bounds.maxX <= rect.maxX + 0.5)
        #expect(bounds.minY >= rect.minY - 0.5)
        #expect(bounds.maxY <= rect.maxY + 0.5)
    }

    // MARK: - AI Video Summary Response Decoding

    @Test("Decodes VideoConclusionResponse with Int and Double timestamps across outline and part_outline")
    func videoConclusionResponseDecoding() throws {
        let json = """
        {
          "code": 0,
          "model_result": {
            "result_type": 2,
            "summary": "A concise overview of Swift 6 concurrency patterns.",
            "outline": [
              {
                "title": "Introduction & Setup",
                "timestamp": 12,
                "part_outline": [
                  { "timestamp": 12, "content": "Why strict concurrency matters" },
                  { "timestamp": 45.5, "content": "Enabling complete checking" }
                ]
              },
              {
                "title": "Actor Isolation",
                "timestamp": 120.75,
                "part_outline": [
                  { "timestamp": "135", "content": "MainActor boundaries in SwiftUI" }
                ]
              }
            ]
          }
        }
        """

        let response = try JSONDecoder().decode(VideoConclusionResponse.self, from: Data(json.utf8))
        #expect(response.code == 0)

        let result = try #require(response.validModelResult)
        #expect(result.resultType == 2)
        #expect(result.trimmedSummary == "A concise overview of Swift 6 concurrency patterns.")
        #expect(result.outline.count == 2)

        #expect(result.outline[0].title == "Introduction & Setup")
        #expect(result.outline[0].timestamp == 12)
        #expect(result.outline[0].partOutline.count == 2)
        #expect(result.outline[0].partOutline[0].timestamp == 12)
        #expect(result.outline[0].partOutline[1].timestamp == 45.5)

        #expect(result.outline[1].title == "Actor Isolation")
        #expect(result.outline[1].timestamp == 120.75)
        #expect(result.outline[1].partOutline.count == 1)
        #expect(result.outline[1].partOutline[0].timestamp == 135)
        #expect(result.outline[1].partOutline[0].content == "MainActor boundaries in SwiftUI")
    }

    @Test("VideoConclusionResponse silently yields nil when code != 0, result_type == 0, or payload empty")
    func videoConclusionSilentNilCases() throws {
        let nonZeroCodeJSON = """
        {
          "code": 1,
          "model_result": {
            "result_type": 2,
            "summary": "Should be ignored because code != 0",
            "outline": []
          }
        }
        """
        let nonZero = try JSONDecoder().decode(VideoConclusionResponse.self, from: Data(nonZeroCodeJSON.utf8))
        #expect(nonZero.code == 1)
        #expect(nonZero.validModelResult == nil)

        let zeroResultTypeJSON = """
        {
          "code": 0,
          "model_result": {
            "result_type": 0,
            "summary": "Unavailable",
            "outline": []
          }
        }
        """
        let zeroType = try JSONDecoder().decode(VideoConclusionResponse.self, from: Data(zeroResultTypeJSON.utf8))
        #expect(zeroType.validModelResult == nil)

        let emptySummaryJSON = """
        {
          "code": 0,
          "model_result": {
            "result_type": 1,
            "summary": "   ",
            "outline": []
          }
        }
        """
        let emptySummary = try JSONDecoder().decode(VideoConclusionResponse.self, from: Data(emptySummaryJSON.utf8))
        #expect(emptySummary.validModelResult == nil)
    }

    @Test("VideoAISummaryStore caches summaries by bvid-cid key and supports nil negative caching")
    @MainActor
    func aiSummaryStoreCacheRoundtrip() {
        let store = VideoAISummaryStore()
        let model = VideoConclusionResponse.ModelResult(
            resultType: 1,
            summary: "Quick summary",
            outline: []
        )

        #expect(store.summary(bvid: "BV1test", cid: 101) == nil)
        store.record(model, bvid: "BV1test", cid: 101)
        #expect(store.summary(bvid: "BV1test", cid: 101) == model)
        #expect(store.summary(bvid: "BV1test", cid: 102) == nil)

        store.record(nil, bvid: "BV1none", cid: 202)
        #expect(store.summary(bvid: "BV1none", cid: 202) == nil)
        #expect(store.cachedCount == 2)

        store.clear()
        #expect(store.cachedCount == 0)
    }

    @Test("ModelResult.activeOutlinePosition tracks current section and sub-item by displayTime")
    func aiSummaryActiveOutlinePositionCalculation() {
        let model = VideoConclusionResponse.ModelResult(
            resultType: 2,
            summary: "Overview",
            outline: [
                .init(
                    title: "Intro",
                    timestamp: 10,
                    partOutline: [
                        .init(timestamp: 12, content: "Hook"),
                        .init(timestamp: 40, content: "Context"),
                    ]
                ),
                .init(
                    title: "Deep Dive",
                    timestamp: 90,
                    partOutline: [
                        .init(timestamp: 90, content: "Architecture"),
                        .init(timestamp: 150, content: "Benchmarks"),
                    ]
                ),
            ]
        )

        #expect(model.activeOutlinePosition(at: -1) == nil)
        #expect(model.activeOutlinePosition(at: .nan) == nil)
        #expect(model.activeOutlinePosition(at: 5) == nil)

        #expect(model.activeOutlinePosition(at: 10) == .init(sectionIndex: 0, partIndex: nil))
        #expect(model.activeOutlinePosition(at: 25) == .init(sectionIndex: 0, partIndex: 0))
        #expect(model.activeOutlinePosition(at: 65) == .init(sectionIndex: 0, partIndex: 1))
        #expect(model.activeOutlinePosition(at: 90) == .init(sectionIndex: 1, partIndex: 0))
        #expect(model.activeOutlinePosition(at: 200) == .init(sectionIndex: 1, partIndex: 1))
    }

    @Test("VideoAISummarySeekPolicy rejects mismatched video, mismatched cid, non-vod, or out-of-range timestamps")
    func aiSummarySafeSeekGuard() {
        // Matches active VOD aid/cid/url and within duration
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                42.5,
                playerMode: .vod,
                playerAid: 1001,
                playerCid: 2001,
                hasCurrentURL: true,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == 42.5
        )

        // Blocks mini-player playing a different aid
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                42.5,
                playerMode: .vod,
                playerAid: 9999,
                playerCid: 2001,
                hasCurrentURL: true,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == nil
        )

        // Blocks browsing another part's summary while current part differs
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                42.5,
                playerMode: .vod,
                playerAid: 1001,
                playerCid: 2002,
                hasCurrentURL: true,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == nil
        )

        // Blocks live/offline, missing URL, or timestamps beyond duration
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                10,
                playerMode: .live,
                playerAid: 1001,
                playerCid: 2001,
                hasCurrentURL: true,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == nil
        )
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                10,
                playerMode: .vod,
                playerAid: 1001,
                playerCid: 2001,
                hasCurrentURL: false,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == nil
        )
        #expect(
            VideoAISummarySeekPolicy.resolvedSeekTimestamp(
                150,
                playerMode: .vod,
                playerAid: 1001,
                playerCid: 2001,
                hasCurrentURL: true,
                playerDuration: 120,
                targetAid: 1001,
                targetCid: 2001
            ) == nil
        )
    }

    @Test("VideoAISummaryStore retries after transient failure but negative-caches explicit unavailable")
    @MainActor
    func aiSummaryStoreTransientFailureVsExplicitUnavailable() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let model = VideoConclusionResponse.ModelResult(
            resultType: 2,
            summary: "Recovered summary",
            outline: []
        )

        let transientStore = VideoAISummaryStore { _, _, _ in
            let count = attempts.withLock { state -> Int in
                state += 1
                return state
            }
            return count == 1 ? .transientFailure : .available(model)
        }

        let first = await transientStore.load(bvid: "BV1retry", cid: 301, upMid: 10)
        #expect(first == nil)
        #expect(transientStore.cachedCount == 0)
        #expect(transientStore.isExplicitlyUnavailable(bvid: "BV1retry", cid: 301) == false)

        let second = await transientStore.load(bvid: "BV1retry", cid: 301, upMid: 10)
        #expect(second == model)
        #expect(transientStore.summary(bvid: "BV1retry", cid: 301) == model)
        #expect(attempts.withLock { $0 } == 2)

        let unavailableCalls = OSAllocatedUnfairLock(initialState: 0)
        let unavailableStore = VideoAISummaryStore { _, _, _ in
            unavailableCalls.withLock { $0 += 1 }
            return .unavailable
        }
        #expect(await unavailableStore.load(bvid: "BV1none", cid: 302, upMid: 10) == nil)
        #expect(unavailableStore.isExplicitlyUnavailable(bvid: "BV1none", cid: 302) == true)
        #expect(await unavailableStore.load(bvid: "BV1none", cid: 302, upMid: 10) == nil)
        #expect(unavailableCalls.withLock { $0 } == 1)
    }
}

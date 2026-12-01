import AVFoundation
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("GIF Live Preview & Tight Stage Layout")
struct GIFLivePreviewAndTightStageTests {

    @discardableResult
    private static func approxEqual(
        _ lhs: Double,
        _ rhs: Double,
        tolerance: Double = 1e-3
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    @discardableResult
    private static func approxEqual(
        _ lhs: CGFloat,
        _ rhs: CGFloat,
        tolerance: CGFloat = 1e-2
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private static func makeSolidUIImage(width: Int, height: Int) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        return renderer.image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    // MARK: - 1. Oriented Natural Size & Fallback Resolution

    @Test("GIFStageLayoutMetrics.orientedNaturalSize applies preferredTransform rotation and falls back to 16:9 on invalid size")
    func orientedNaturalSizeHandlesRotationsAndFallback() {
        let landscapeRaw = CGSize(width: 1920, height: 1080)

        let identity = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: landscapeRaw,
            preferredTransform: .identity
        )
        #expect(Self.approxEqual(identity.width, 1920))
        #expect(Self.approxEqual(identity.height, 1080))

        // 90 degree clockwise rotation swaps width and height for portrait mobile recordings
        let rotated90 = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: landscapeRaw,
            preferredTransform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        #expect(Self.approxEqual(rotated90.width, 1080))
        #expect(Self.approxEqual(rotated90.height, 1920))

        // 270 degree rotation also yields portrait dimensions
        let rotated270 = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: landscapeRaw,
            preferredTransform: CGAffineTransform(rotationAngle: -.pi / 2)
        )
        #expect(Self.approxEqual(rotated270.width, 1080))
        #expect(Self.approxEqual(rotated270.height, 1920))

        // 180 degree upside-down preserves landscape dimensions
        let rotated180 = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: landscapeRaw,
            preferredTransform: CGAffineTransform(rotationAngle: .pi)
        )
        #expect(Self.approxEqual(rotated180.width, 1920))
        #expect(Self.approxEqual(rotated180.height, 1080))

        // Zero / negative / NaN natural sizes fall back to 16:9 (1280x720)
        let zeroFallback = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: .zero,
            preferredTransform: .identity
        )
        #expect(zeroFallback == GIFStageLayoutMetrics.defaultNaturalSize)

        let nanFallback = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: CGSize(width: CGFloat.nan, height: 720),
            preferredTransform: .identity
        )
        #expect(nanFallback == GIFStageLayoutMetrics.defaultNaturalSize)
    }

    // MARK: - 2. Tight Stage Layout Metrics (Zero Black Bars)

    @Test("GIFStageLayoutMetrics.fittedStageSize tightly wraps landscape, portrait 9:16, square, ultrawide, and cropped result ratios")
    func fittedStageSizeZeroBlackMarginGeometry() {
        let portraitViewport = CGSize(width: 390, height: 844)
        let availableWidth: CGFloat = portraitViewport.width - 32 // 358pt
        let maxEditorHeight = GIFStageLayoutMetrics.maxStageHeight(
            forViewportSize: portraitViewport,
            isResultMode: false
        )

        // Portrait max stage height stays within the 44%...46% viewport cap
        let heightFraction = maxEditorHeight / portraitViewport.height
        #expect(heightFraction >= 0.44 && heightFraction <= 0.46)

        // 16:9 landscape fills full availableWidth with exact 16:9 height
        let landscapeStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: CGSize(width: 1920, height: 1080),
            availableWidth: availableWidth,
            maxStageHeight: maxEditorHeight
        )
        #expect(Self.approxEqual(landscapeStage.width, availableWidth))
        #expect(Self.approxEqual(landscapeStage.height, availableWidth * 9.0 / 16.0))
        #expect(landscapeStage.height <= maxEditorHeight)

        // 9:16 portrait hits maxStageHeight cap and tightens width proportionally (zero pillarbox black bars)
        let portraitStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: CGSize(width: 1080, height: 1920),
            availableWidth: availableWidth,
            maxStageHeight: maxEditorHeight
        )
        #expect(Self.approxEqual(portraitStage.height, maxEditorHeight))
        #expect(portraitStage.width < availableWidth)
        #expect(Self.approxEqual(portraitStage.width / portraitStage.height, 9.0 / 16.0, tolerance: 1e-3))

        // 1:1 square respects tightest bound
        let squareStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: CGSize(width: 600, height: 600),
            availableWidth: availableWidth,
            maxStageHeight: 300
        )
        #expect(Self.approxEqual(squareStage.width, 300))
        #expect(Self.approxEqual(squareStage.height, 300))

        // 21:9 ultrawide spans full width tightly
        let ultrawideStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: CGSize(width: 2560, height: 1080),
            availableWidth: availableWidth,
            maxStageHeight: maxEditorHeight
        )
        #expect(Self.approxEqual(ultrawideStage.width, availableWidth))
        #expect(Self.approxEqual(ultrawideStage.width / ultrawideStage.height, 2560.0 / 1080.0, tolerance: 1e-3))

        // Tall cropped result (200x480) tightens width cleanly inside result max height
        let maxResultHeight = GIFStageLayoutMetrics.maxStageHeight(
            forViewportSize: portraitViewport,
            isResultMode: true
        )
        let croppedResultStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: CGSize(width: 200, height: 480),
            availableWidth: availableWidth,
            maxStageHeight: maxResultHeight
        )
        #expect(Self.approxEqual(croppedResultStage.height, maxResultHeight))
        #expect(Self.approxEqual(croppedResultStage.width / croppedResultStage.height, 200.0 / 480.0, tolerance: 1e-3))

        // Invalid media size defaults to 16:9
        let fallbackStage = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: .zero,
            availableWidth: availableWidth,
            maxStageHeight: maxEditorHeight
        )
        #expect(Self.approxEqual(fallbackStage.width / fallbackStage.height, 16.0 / 9.0, tolerance: 1e-3))
    }

    @Test("VideoGIFCreatorSession falls back to initialPreviewImage size and 16:9 when unresolved")
    @MainActor
    func sessionNaturalSizeFallbacks() {
        let portraitPreview = Self.makeSolidUIImage(width: 300, height: 500)
        let source = VideoGIFSource.offline(
            fileURL: URL(fileURLWithPath: "/tmp/gif_stage_test_portrait.mp4"),
            title: "Test"
        )

        let sessionWithPreview = VideoGIFCreatorSession(
            source: source,
            initialTime: 2.0,
            totalDuration: 20.0,
            initialPreviewImage: portraitPreview
        )
        #expect(Self.approxEqual(sessionWithPreview.naturalSize.width, 300))
        #expect(Self.approxEqual(sessionWithPreview.naturalSize.height, 500))

        let resolvedFallback = GIFStageLayoutMetrics.resolvedMediaSize(
            resolvedNaturalSize: nil,
            fallbackImageSize: nil
        )
        #expect(resolvedFallback == GIFStageLayoutMetrics.defaultNaturalSize)
        #expect(Self.approxEqual(resolvedFallback.width / resolvedFallback.height, 16.0 / 9.0, tolerance: 1e-3))
    }

    // MARK: - 3. Single-Flight Coalesced Seek Queue & Loop Boundary Policy

    @Test("GIFSingleFlightSeekQueue coalesces intermediate scrub targets and preserves only the latest target")
    func singleFlightSeekQueueCoalescing() {
        var queue = GIFSingleFlightSeekQueue()

        let first = queue.enqueue(targetSeconds: 10.0)
        #expect(first?.targetSeconds == 10.0)
        #expect(queue.isSeekInFlight)
        #expect(queue.pendingTarget == nil)

        // Rapid scrub events while 10.0 is in flight coalesce down to the latest (12.8)
        #expect(queue.enqueue(targetSeconds: 10.6) == nil)
        #expect(queue.enqueue(targetSeconds: 11.4) == nil)
        #expect(queue.enqueue(targetSeconds: 12.8) == nil)
        #expect(queue.pendingTarget == 12.8)

        // Completing 10.0 immediately dispatches 12.8
        let next = queue.completeInFlight(generation: first?.generation ?? 999)
        #expect(next?.targetSeconds == 12.8)
        #expect(queue.isSeekInFlight)
        #expect(queue.pendingTarget == nil)

        // Completing 12.8 finishes the queue
        let done = queue.completeInFlight(generation: next?.generation ?? 999)
        #expect(done == nil)
        #expect(!queue.isSeekInFlight)

        // Stale completion after reset is ignored
        let beforeReset = queue.enqueue(targetSeconds: 5.0)
        #expect(beforeReset != nil)
        #expect(queue.enqueue(targetSeconds: 6.0) == nil)
        queue.reset()
        #expect(!queue.isSeekInFlight)
        #expect(queue.completeInFlight(generation: beforeReset?.generation ?? 0) == nil)
    }

    @Test("GIFLivePreviewLoopPolicy enforces end - 0.02 and start - 0.05 loop boundaries only while actively playing")
    func loopBoundaryPolicyThresholds() {
        let range = GIFTimeRange(start: 10.0, end: 14.0)

        #expect(GIFLivePreviewLoopPolicy.periodicInterval == CMTime(value: 1, timescale: 30))
        #expect(!GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 10.0,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))
        #expect(!GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 13.97,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))
        #expect(!GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 9.96,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))

        // Upper boundary >= end - 0.02 loops back
        #expect(GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 13.985,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))
        #expect(GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 14.05,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))

        // Lower boundary < start - 0.05 loops back
        #expect(GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 9.94,
            timeRange: range,
            isScrubbing: false,
            isPlaying: true
        ))

        // Never loops while scrubbing or paused
        #expect(!GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 14.5,
            timeRange: range,
            isScrubbing: true,
            isPlaying: true
        ))
        #expect(!GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: 14.5,
            timeRange: range,
            isScrubbing: false,
            isPlaying: false
        ))
    }

    // MARK: - 4. GIFLivePreviewPlayerController Scrub, Loop & TearDown

    @Test("GIFLivePreviewPlayerController configures muted AVPlayer, coalesces zero-tolerance scrubs, loops, and tears down cleanly")
    @MainActor
    func livePreviewControllerLifecycleAndCoalescedScrubbing() {
        struct RecordedSeek {
            let targetSeconds: Double
            let toleranceBefore: CMTime
            let toleranceAfter: CMTime
            let completion: GIFLivePreviewPlayerController.SeekCompletion
        }

        var recordedSeeks: [RecordedSeek] = []
        let controller = GIFLivePreviewPlayerController { _, target, before, after, completion in
            recordedSeeks.append(
                RecordedSeek(
                    targetSeconds: CMTimeGetSeconds(target),
                    toleranceBefore: before,
                    toleranceAfter: after,
                    completion: completion
                )
            )
        }

        // Verify AVPlayer defaults & AVPlayerLayer videoGravity
        #expect(controller.player.isMuted)
        #expect(!controller.player.preventsDisplaySleepDuringVideoPlayback)
        #expect(controller.player.actionAtItemEnd == .none)

        let containerView = GIFLiveVideoContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        #expect(containerView.playerLayer.videoGravity == .resizeAspect)

        // Bind asset and simulate readyToPlay
        let dummyAsset = AVURLAsset(url: URL(fileURLWithPath: "/tmp/gif_live_preview_test.mp4"))
        let initialRange = GIFTimeRange(start: 10.0, end: 14.0)
        controller.bind(asset: dummyAsset, timeRange: initialRange)
        #expect(controller.hasBoundAsset)
        #expect(!controller.isReadyToPlay)
        #expect(controller.player.currentItem != nil)

        controller.handleItemStatusChanged(.readyToPlay)
        #expect(recordedSeeks.count == 1)
        #expect(Self.approxEqual(recordedSeeks[0].targetSeconds, 10.0))
        #expect(recordedSeeks[0].toleranceBefore == .zero)
        #expect(recordedSeeks[0].toleranceAfter == .zero)

        // Complete initial seek -> reveals live video and starts looping
        recordedSeeks[0].completion(true)
        #expect(controller.isReadyToPlay)
        #expect(controller.isPlaying)

        // Begin timeline scrub -> pauses playback and coalesces 4 rapid scrubs into 2 zero-tolerance seeks
        controller.beginRangeScrub()
        #expect(controller.isScrubbing)
        #expect(!controller.isPlaying)

        controller.scrub(to: 11.0)
        controller.scrub(to: 11.4)
        controller.scrub(to: 12.1)
        controller.scrub(to: 12.8)
        #expect(Self.approxEqual(controller.currentTime, 12.8))
        #expect(recordedSeeks.count == 2)
        #expect(Self.approxEqual(recordedSeeks[1].targetSeconds, 11.0))
        #expect(recordedSeeks[1].toleranceBefore == .zero)
        #expect(recordedSeeks[1].toleranceAfter == .zero)

        // Finishing 11.0 immediately executes only the latest coalesced target 12.8
        recordedSeeks[1].completion(true)
        #expect(recordedSeeks.count == 3)
        #expect(Self.approxEqual(recordedSeeks[2].targetSeconds, 12.8))
        #expect(recordedSeeks[2].toleranceBefore == .zero)
        #expect(recordedSeeks[2].toleranceAfter == .zero)
        recordedSeeks[2].completion(true)
        #expect(recordedSeeks.count == 3)

        // Ending scrub updates range, seeks to new start with zero tolerance, and resumes looping
        let updatedRange = GIFTimeRange(start: 12.0, end: 16.5)
        controller.endRangeScrub(timeRange: updatedRange)
        #expect(!controller.isScrubbing)
        #expect(controller.activeTimeRange == updatedRange)
        #expect(recordedSeeks.count == 4)
        #expect(Self.approxEqual(recordedSeeks[3].targetSeconds, 12.0))
        #expect(recordedSeeks[3].toleranceBefore == .zero)
        #expect(recordedSeeks[3].toleranceAfter == .zero)
        recordedSeeks[3].completion(true)
        #expect(controller.isPlaying)

        // Periodic tick hitting end - 0.015 triggers immediate zero-tolerance loop back to start
        controller.handlePeriodicTime(16.485)
        #expect(recordedSeeks.count == 5)
        #expect(Self.approxEqual(recordedSeeks[4].targetSeconds, 12.0))
        #expect(recordedSeeks[4].toleranceBefore == .zero)
        #expect(recordedSeeks[4].toleranceAfter == .zero)
        recordedSeeks[4].completion(true)
        #expect(controller.isPlaying)

        // Periodic tick below start - 0.05 triggers loop back to start
        controller.handlePeriodicTime(11.90)
        #expect(recordedSeeks.count == 6)
        #expect(Self.approxEqual(recordedSeeks[5].targetSeconds, 12.0))
        recordedSeeks[5].completion(true)

        // Play / pause freeze toggle works cleanly
        controller.togglePlayPause()
        #expect(controller.isUserPaused)
        #expect(!controller.isPlaying)
        controller.togglePlayPause()
        #expect(!controller.isUserPaused)
        #expect(controller.isPlaying)

        // TearDown pauses, clears currentItem, resets state, and invalidates stale in-flight seeks
        controller.handlePeriodicTime(16.49) // starts seek #7
        #expect(recordedSeeks.count == 7)
        controller.tearDown()
        #expect(!controller.hasBoundAsset)
        #expect(!controller.isReadyToPlay)
        #expect(!controller.isPlaying)
        #expect(!controller.isScrubbing)
        #expect(controller.player.currentItem == nil)

        // Stale completion after tearDown must not resurrect playback
        recordedSeeks[6].completion(true)
        #expect(!controller.isPlaying)
        #expect(!controller.isReadyToPlay)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import SwiftPili

@Suite("SeekBar & Buffering Polish")
struct SeekBarAndBufferingPolishTests {
    @discardableResult
    private static func approxEqual(
        _ lhs: CGFloat,
        _ rhs: CGFloat,
        tolerance: CGFloat = 0.01
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    // MARK: - PlayerBufferingPresentationPolicy

    @Test("Buffering policy uses 180ms debounce delay and 300ms minimum visible dwell")
    func bufferingTimingConstants() {
        #expect(PlayerBufferingPresentationPolicy.centerSpinnerDelay == 0.18)
        #expect(PlayerBufferingPresentationPolicy.minimumVisibleDuration == 0.30)
    }

    @Test("Center buffering spinner is suppressed during interactive gestures, popovers, or terminal playback states")
    func bufferingSuppressionMatrix() {
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == false
        )

        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: true,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: true,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: true,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: true,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: true,
                isPlaybackUnavailable: false,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: true,
                isPlaybackEnded: false
            ) == true
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
                isSeeking: false,
                isSwipeSeeking: false,
                isDraggingHairlineBar: false,
                isVerticalAdjusting: false,
                hasDanmakuPopover: false,
                isPlaybackUnavailable: false,
                isPlaybackEnded: true
            ) == true
        )
    }

    @Test("Buffering network speed formats B/s, KB/s, MB/s, and 0 KB/s online and returns nil offline")
    func bufferingNetworkSpeedFormatting() {
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2_516_582.4, mode: .vod) == "2.4 MB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(1_048_576, mode: .live) == "1.0 MB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(696_320, mode: .vod) == "680 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2048, mode: .vod) == "2 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(1024, mode: .vod) == "1 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(512, mode: .vod) == "512 B/s")

        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .vod) == "0 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .live) == "0 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(-5000, mode: .vod) == "0 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(.nan, mode: .vod) == "0 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(.infinity, mode: .vod) == "0 KB/s")

        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2_516_582.4, mode: .offline) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .offline) == nil)
    }

    @Test("Active thumb speed hides sub-1KB/s traffic while formattedNetworkSpeed still reports 0 KB/s")
    func activeThumbSpeedFormattingThreshold() {
        #expect(PlayerBufferingPresentationPolicy.thumbSpeedCollapseDelay == 0.45)

        // Sub-1KB/s and invalid values collapse to nil on thumb capsule
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(0, mode: .vod) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(512, mode: .vod) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(1023, mode: .vod) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(-2048, mode: .vod) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(.nan, mode: .vod) == nil)
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(.infinity, mode: .vod) == nil)

        // Active download rates >= 1024 B/s format cleanly
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(1024, mode: .vod) == "1 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2048, mode: .vod) == "2 KB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .vod) == "2.5 MB/s")
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .live) == "2.5 MB/s")

        // Offline always returns nil
        #expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .offline) == nil)

        // formattedNetworkSpeed continues returning "0 KB/s" at 0 B/s online
        #expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .vod) == "0 KB/s")
    }

    @Test("Center buffering overlay suppression respects PlayerLoadingDisplayMode and compact mode")
    func centerOverlaySuppressionForLoadingDisplayMode() {
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
                isSuppressed: false,
                compact: false,
                loadingDisplayMode: .centerOverlay
            ) == false
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
                isSuppressed: false,
                compact: false,
                loadingDisplayMode: .seekBarCapsule
            ) == true
        )
        // Compact thumbnails/cards are not suppressed by seekBarCapsule mode
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
                isSuppressed: false,
                compact: true,
                loadingDisplayMode: .seekBarCapsule
            ) == false
        )
        // Explicit suppression always wins
        #expect(
            PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
                isSuppressed: true,
                compact: true,
                loadingDisplayMode: .centerOverlay
            ) == true
        )
    }

    @Test("PlayerPlaybackPreferences loadingDisplayMode migrates legacy show_network_speed and syncs both keys")
    func loadingDisplayModePreferenceMigrationAndSync() throws {
        let suiteName = "com.swiftpili.tests.loadingDisplayMode.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default when neither key is set is .centerOverlay
        #expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .centerOverlay)

        // Legacy show_network_speed == true migrates to .seekBarCapsule when new key is absent
        defaults.set(true, forKey: "show_network_speed")
        #expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .seekBarCapsule)

        // Explicit set writes new key and keeps legacy key synchronized
        PlayerPlaybackPreferences.setLoadingDisplayMode(.centerOverlay, in: defaults)
        #expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .centerOverlay)
        #expect(defaults.string(forKey: PlayerPlaybackPreferences.loadingDisplayModeKey) == "center_overlay")
        #expect(defaults.bool(forKey: "show_network_speed") == false)

        PlayerPlaybackPreferences.setLoadingDisplayMode(.seekBarCapsule, in: defaults)
        #expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .seekBarCapsule)
        #expect(defaults.string(forKey: PlayerPlaybackPreferences.loadingDisplayModeKey) == "seek_bar_capsule")
        #expect(defaults.bool(forKey: "show_network_speed") == true)
    }

    @Test("CompactSeekBar capsule width estimation and 0%/100% pinned edge-inset clamping prevent overflow")
    func compactSeekBarCapsuleWidthAndEdgeClamping() {
        #expect(Self.approxEqual(CompactSeekBar.capsuleHeight, 16))
        let zeroWidth = CompactSeekBar.estimatedCapsuleWidth(for: "0 KB/s")
        let mediumWidth = CompactSeekBar.estimatedCapsuleWidth(for: "640 KB/s")
        let wideWidth = CompactSeekBar.estimatedCapsuleWidth(for: "128.5 MB/s")

        #expect(zeroWidth >= CompactSeekBar.capsuleHeight)
        #expect(mediumWidth > zeroWidth)
        #expect(wideWidth > mediumWidth)

        let totalWidth: CGFloat = 390
        let edgeInset = CompactSeekBar.pinnedCapsuleEdgeInset
        #expect(Self.approxEqual(edgeInset, 4))

        let leftClamped = CompactSeekBar.clampedThumbCenterX(
            playedWidth: 0,
            totalWidth: totalWidth,
            thumbWidth: wideWidth,
            edgeInset: edgeInset
        )
        #expect(Self.approxEqual(leftClamped, wideWidth * 0.5 + edgeInset))
        #expect(leftClamped - wideWidth * 0.5 >= edgeInset - 0.01)

        let midCenter = CompactSeekBar.clampedThumbCenterX(
            playedWidth: totalWidth * 0.5,
            totalWidth: totalWidth,
            thumbWidth: wideWidth,
            edgeInset: edgeInset
        )
        #expect(Self.approxEqual(midCenter, totalWidth * 0.5))

        let rightClamped = CompactSeekBar.clampedThumbCenterX(
            playedWidth: totalWidth,
            totalWidth: totalWidth,
            thumbWidth: wideWidth,
            edgeInset: edgeInset
        )
        #expect(Self.approxEqual(rightClamped, totalWidth - wideWidth * 0.5 - edgeInset))
        #expect(rightClamped + wideWidth * 0.5 <= totalWidth - edgeInset + 0.01)

        // Zero edgeInset delegates cleanly to standard track bounds
        let flushLeft = CompactSeekBar.clampedThumbCenterX(
            playedWidth: 0,
            totalWidth: totalWidth,
            thumbWidth: mediumWidth,
            edgeInset: 0
        )
        #expect(Self.approxEqual(flushLeft, mediumWidth * 0.5))
    }

    // MARK: - PlaybackByteRateSampler

    @Test("Byte-rate sampler seed yields first-tick network rate immediately and applies EWMA smoothing")
    func byteRateSamplerSeedProducesFirstTickRate() {
        var sampler = PlaybackByteRateSampler()
        sampler.seed(
            .init(networkBytes: 100_000, pipelineBytes: 50_000),
            at: 10.0
        )

        let first = sampler.sample(
            .init(networkBytes: 356_000, pipelineBytes: 50_000),
            at: 10.25
        )
        #expect(first != nil)
        #expect(first?.pipelineAdvanced == false)
        #expect(first?.goodput == 0)
        #expect(abs((first?.network ?? -1) - 1_024_000) <= 1.0)

        let second = sampler.sample(
            .init(networkBytes: 484_000, pipelineBytes: 50_000),
            at: 10.50
        )
        let expectedSmoothed = 0.65 * 512_000 + 0.35 * 1_024_000
        #expect(abs((second?.network ?? -1) - expectedSmoothed) <= 1.0)

        var idleRate = second?.network ?? 0
        var timestamp = 10.50
        for _ in 0..<8 {
            timestamp += 0.25
            let idle = sampler.sample(
                .init(networkBytes: 484_000, pipelineBytes: 50_000),
                at: timestamp
            )
            idleRate = idle?.network ?? -1
        }
        #expect(idleRate == 0)
    }

    @Test("Byte-rate sampler falls back to pipelineBytes goodput when networkBytes stays zero")
    func byteRateSamplerFallsBackToPipelineBytes() {
        var sampler = PlaybackByteRateSampler()
        sampler.seed(
            .init(networkBytes: 0, pipelineBytes: 10_000),
            at: 20.0
        )

        let rates = sampler.sample(
            .init(networkBytes: 0, pipelineBytes: 138_000),
            at: 20.25
        )
        #expect(rates != nil)
        #expect(rates?.pipelineAdvanced == true)
        #expect(abs((rates?.goodput ?? -1) - 512_000) <= 1.0)
        #expect(abs((rates?.network ?? -1) - 512_000) <= 1.0)
    }

    // MARK: - PlayerFineScrubbingPolicy & PlayerGestureDisplay

    @Test("Fine scrubbing speed tiers map <36pt to 1.0x, 36..<84pt to 0.5x, and >=84pt to 0.25x")
    func fineScrubbingSpeedTiers() {
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: -10) == 1.0)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 0) == 1.0)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 35.9) == 1.0)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: .nan) == 1.0)

        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 36) == 0.5)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 60) == 0.5)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 83.9) == 0.5)

        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 84) == 0.25)
        #expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 150) == 0.25)
    }

    @Test("Fine scrubbing localized badge returns nil at 1x and distinct labels for 0.5x and 0.25x")
    func fineScrubbingBadgeLocalization() {
        #expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: 1.0) == nil)
        #expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.8) == nil)
        #expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: .nan) == nil)

        let halfBadge = PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.5)
        let quarterBadge = PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.25)
        #expect(halfBadge == String(localized: "0.5x Fine Scrubbing"))
        #expect(quarterBadge == String(localized: "0.25x Fine Scrubbing"))
        #expect(halfBadge != nil)
        #expect(quarterBadge != nil)
        #expect(halfBadge != quarterBadge)
    }

    @Test("Chapter segment layout produces single span without internal dividers and gapped spans with chapters")
    func chapterSegmentsLayoutAndGaps() {
        let single = PlayerFineScrubbingPolicy.chapterSegments(
            fractions: [],
            totalWidth: 320,
            gapWidth: 2.5
        )
        #expect(single.count == 1)
        #expect(single[0].index == 0)
        #expect(single[0].startFraction == 0)
        #expect(single[0].endFraction == 1)
        #expect(Self.approxEqual(single[0].minX, 0))
        #expect(Self.approxEqual(single[0].maxX, 320))

        let edgeOnly = PlayerFineScrubbingPolicy.chapterSegments(
            fractions: [0.0, 0.002, 0.998, 1.0],
            totalWidth: 320,
            gapWidth: 2.5
        )
        #expect(edgeOnly.count == 1)

        let multi = PlayerFineScrubbingPolicy.chapterSegments(
            fractions: [0.60, 0.25],
            totalWidth: 300,
            gapWidth: 2.5
        )
        #expect(multi.count == 3)
        #expect(Self.approxEqual(multi[0].minX, 0))
        #expect(Self.approxEqual(multi[2].maxX, 300))
        #expect(Self.approxEqual(multi[1].minX - multi[0].maxX, 2.5))
        #expect(Self.approxEqual(multi[2].minX - multi[1].maxX, 2.5))
        #expect(multi[0].startFraction == 0 && multi[0].endFraction == 0.25)
        #expect(multi[1].startFraction == 0.25 && multi[1].endFraction == 0.60)
        #expect(multi[2].startFraction == 0.60 && multi[2].endFraction == 1.0)

        #expect(PlayerFineScrubbingPolicy.chapterSegments(fractions: [0.5], totalWidth: 0).isEmpty)
    }

    @Test("Ultra-short chapters preserve minimum 3pt visible width without overflowing total width")
    func chapterSegmentsUltraShortFloorWidth() {
        let segments = PlayerFineScrubbingPolicy.chapterSegments(
            fractions: [0.50, 0.506],
            totalWidth: 300,
            gapWidth: 2.5
        )
        #expect(segments.count == 3)
        #expect(segments[1].width >= PlayerFineScrubbingPolicy.minimumChapterSegmentWidth - 0.01)
        #expect(Self.approxEqual(segments[0].minX, 0))
        #expect(Self.approxEqual(segments[2].maxX, 300))
        #expect(Self.approxEqual(segments[1].minX - segments[0].maxX, 2.5))
        #expect(Self.approxEqual(segments[2].minX - segments[1].maxX, 2.5))
    }

    @Test("Active chapter hit-testing resolves interior boundaries and clamps ends cleanly")
    func activeChapterHitTesting() {
        let segments = PlayerFineScrubbingPolicy.chapterSegments(
            fractions: [0.25, 0.60],
            totalWidth: 300,
            gapWidth: 2.5
        )
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: -0.1, segments: segments) == 0)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.0, segments: segments) == 0)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.249, segments: segments) == 0)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.25, segments: segments) == 1)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.599, segments: segments) == 1)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.60, segments: segments) == 2)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 1.0, segments: segments) == 2)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 1.2, segments: segments) == 2)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: .nan, segments: segments) == nil)
        #expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.5, segments: []) == nil)
    }

    @Test("Knob center X clamps at 0% and 100% edges to prevent half-circle clipping")
    func knobCenterClamping() {
        let knob: CGFloat = 15
        let width: CGFloat = 300
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 0, totalWidth: width, knobSize: knob), 7.5))
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: -12, totalWidth: width, knobSize: knob), 7.5))
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 150, totalWidth: width, knobSize: knob), 150))
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 300, totalWidth: width, knobSize: knob), 292.5))
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 340, totalWidth: width, knobSize: knob), 292.5))
        #expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 5, totalWidth: 10, knobSize: knob), 7.5))
    }

    @Test("Wide thumb capsule center X clamps cleanly at 0%, 50%, and 100% without overflowing track bounds")
    func wideThumbCapsuleCenterClamping() {
        let thumbWidth: CGFloat = 56
        let width: CGFloat = 300
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 0,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                28
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: -20,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                28
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 15,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                28
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 150,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                150
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 285,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                272
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 300,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                272
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 360,
                    totalWidth: width,
                    thumbWidth: thumbWidth
                ),
                272
            )
        )
        #expect(
            Self.approxEqual(
                PlayerFineScrubbingPolicy.clampedThumbCenterX(
                    playedWidth: 20,
                    totalWidth: 40,
                    thumbWidth: thumbWidth
                ),
                28
            )
        )
    }

    @MainActor
    @Test("Center buffering overlay visibility tracks multiple concurrent overlay IDs via reference counting")
    func centerBufferingOverlayVisibilityReferenceCounting() {
        let vm = PlayerViewModel.shared
        let savedIDs = vm.chrome.activeCenterBufferingOverlayIDs
        vm.chrome.activeCenterBufferingOverlayIDs = []
        defer { vm.chrome.activeCenterBufferingOverlayIDs = savedIDs }

        let firstOverlayID = UUID()
        let secondOverlayID = UUID()
        let unrelatedOverlayID = UUID()

        #expect(vm.isCenterBufferingOverlayPresented == false)

        vm.setCenterBufferingOverlayPresented(true, id: firstOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == true)

        vm.setCenterBufferingOverlayPresented(true, id: firstOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == true)

        vm.setCenterBufferingOverlayPresented(true, id: secondOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == true)

        vm.setCenterBufferingOverlayPresented(false, id: firstOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == true)

        vm.setCenterBufferingOverlayPresented(false, id: unrelatedOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == true)

        vm.setCenterBufferingOverlayPresented(false, id: secondOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == false)

        vm.setCenterBufferingOverlayPresented(false, id: secondOverlayID)
        #expect(vm.isCenterBufferingOverlayPresented == false)
    }

    @Test("PlayerGestureDisplay resets scrubSpeedMultiplier back to 1.0 on commit and cancel")
    func gestureDisplayResetsScrubSpeedMultiplier() {
        let display = PlayerGestureDisplay()
        #expect(display.scrubSpeedMultiplier == 1.0)

        display.scrub(fraction: 0.5, duration: 120)
        display.scrubSpeedMultiplier = 0.25
        var committed: TimeInterval?
        display.commitSeek { committed = $0 }
        #expect(committed == 60)
        #expect(display.isSeeking == false)
        #expect(display.scrubSpeedMultiplier == 1.0)

        display.scrub(fraction: 0.25, duration: 120)
        display.scrubSpeedMultiplier = 0.5
        display.cancelSeek()
        #expect(display.isSeeking == false)
        #expect(display.scrubSpeedMultiplier == 1.0)
    }

    // MARK: - PlayerSubtitleLayoutPadding

    @Test("Subtitle bottom padding lifts cleanly above unified bottom bar when controls expand and lowers when collapsed")
    func subtitlePaddingClearanceExpandedAndCollapsed() {
        let fullscreenExpanded = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: true,
            isPlayerFullscreen: true,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .vod,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: true,
            bottomSafeArea: 21,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(fullscreenExpanded.bottom, 123))

        let fullscreenCollapsed = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: true,
            isPlayerFullscreen: true,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .vod,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: false,
            bottomSafeArea: 21,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(fullscreenCollapsed.bottom, 39))
        #expect(fullscreenExpanded.bottom > fullscreenCollapsed.bottom)

        let inlineExpandedSeekable = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: false,
            isPlayerFullscreen: false,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .vod,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: true,
            bottomSafeArea: 0,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(inlineExpandedSeekable.bottom, 88))

        let inlineExpandedSeekableWithInset = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: false,
            isPlayerFullscreen: false,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .vod,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: true,
            bottomSafeArea: 12,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(inlineExpandedSeekableWithInset.bottom, 100))

        let inlineExpandedLive = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: false,
            isPlayerFullscreen: false,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .live,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: true,
            bottomSafeArea: 0,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(inlineExpandedLive.bottom, 74))

        let inlineCollapsed = PlayerSubtitleLayoutPadding.resolve(
            isFullscreenHost: false,
            isPlayerFullscreen: false,
            isPortraitContent: false,
            isPortraitImmersive: false,
            mode: .vod,
            portraitPureViewEnabled: false,
            portraitChromeBottomInset: 0,
            controlsVisible: false,
            bottomSafeArea: 0,
            styleBottomOffset: 0
        )
        #expect(Self.approxEqual(inlineCollapsed.bottom, 28))
        #expect(inlineExpandedSeekable.bottom > inlineCollapsed.bottom)
    }

    @Test("Three-tier Speed Capsule persistence covers on-demand, active-traffic, and always-pinned modes")
    func threeTierSpeedCapsulePersistenceMatrix() throws {
        let suiteName = "com.swiftpili.tests.speedPersistence.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .bufferingOrControlsOnly)
        PlayerPlaybackPreferences.setSpeedCapsulePersistence(.alwaysPinned, in: defaults)
        #expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .alwaysPinned)
        PlayerPlaybackPreferences.setSpeedCapsulePersistence(.onActiveTraffic, in: defaults)
        #expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .onActiveTraffic)

        // Tier 1 (.bufferingOrControlsOnly): hidden during smooth playback when controls collapsed, even at 2 MB/s
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .bufferingOrControlsOnly,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: false,
                controlsOrScrubActive: false,
                networkSpeedBytesPerSecond: 2_097_152
            ) == nil
        )
        // Tier 1: expands immediately during buffering (including 0 KB/s) or when controls open with traffic
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .bufferingOrControlsOnly,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: true,
                controlsOrScrubActive: false,
                networkSpeedBytesPerSecond: 0
            ) == "0 KB/s"
        )
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .bufferingOrControlsOnly,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: false,
                controlsOrScrubActive: true,
                networkSpeedBytesPerSecond: 1_048_576
            ) == "1.0 MB/s"
        )

        // Tier 2 (.onActiveTraffic): shows when traffic >= 1 KB/s even with controls collapsed, nil when idle
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .onActiveTraffic,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: false,
                controlsOrScrubActive: false,
                networkSpeedBytesPerSecond: 512_000
            ) == "500 KB/s"
        )
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .onActiveTraffic,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: false,
                controlsOrScrubActive: false,
                networkSpeedBytesPerSecond: 0
            ) == nil
        )

        // Tier 3 (.alwaysPinned): stays pinned with "0 KB/s" even when idle and controls collapsed
        #expect(
            PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
                loadingDisplayMode: .seekBarCapsule,
                persistence: .alwaysPinned,
                mode: .vod,
                isCenterBufferingOverlayPresented: false,
                playbackEnded: false,
                isLoadingOrBuffering: false,
                controlsOrScrubActive: false,
                networkSpeedBytesPerSecond: 0
            ) == "0 KB/s"
        )
    }

    @Test("Fullscreen never mounts a stage seek strip and shows 1s corner stall badge only when controls are collapsed")
    func fullscreenSingleSeekStripAndLongStallCornerPolicy() {
        #expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: true, isPlayerFullscreen: false) == true)
        #expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: true, isPlayerFullscreen: true) == false)
        #expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: false, isPlayerFullscreen: true) == false)

        #expect(PlayerBufferingPresentationPolicy.fullscreenLongStallCornerDelay == 1.0)
        #expect(
            PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
                isFullscreen: true,
                isPortraitImmersive: false,
                loadingDisplayMode: .seekBarCapsule,
                controlsOrSeekVisible: false,
                isSuppressed: false
            ) == true
        )
        // Hidden when controls or scrubbing are visible (bottom bar seek strip takes over)
        #expect(
            PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
                isFullscreen: true,
                isPortraitImmersive: false,
                loadingDisplayMode: .seekBarCapsule,
                controlsOrSeekVisible: true,
                isSuppressed: false
            ) == false
        )
        // Hidden in centerOverlay mode (center spinner handles it) or portrait immersive
        #expect(
            PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
                isFullscreen: true,
                isPortraitImmersive: false,
                loadingDisplayMode: .centerOverlay,
                controlsOrSeekVisible: false,
                isSuppressed: false
            ) == false
        )
        #expect(
            PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
                isFullscreen: true,
                isPortraitImmersive: true,
                loadingDisplayMode: .seekBarCapsule,
                controlsOrSeekVisible: false,
                isSuppressed: false
            ) == false
        )
    }
}

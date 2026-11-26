import CoreGraphics
import Foundation
import Observation

struct PlayerFineScrubbingPolicy: Sendable {
    struct ChapterSegmentLayout: Equatable, Sendable {
        let index: Int
        let startFraction: Double
        let endFraction: Double
        let minX: CGFloat
        let maxX: CGFloat

        var width: CGFloat {
            max(0, maxX - minX)
        }
    }

    static let halfSpeedThreshold: CGFloat = 36
    static let quarterSpeedThreshold: CGFloat = 84
    static let minimumChapterSegmentWidth: CGFloat = 3

    static func speedMultiplier(forUpwardOffset upwardOffset: CGFloat) -> Double {
        guard upwardOffset.isFinite, upwardOffset >= halfSpeedThreshold else {
            return 1.0
        }
        if upwardOffset >= quarterSpeedThreshold {
            return 0.25
        }
        return 0.5
    }

    static func localizedBadgeText(for multiplier: Double) -> String? {
        guard multiplier.isFinite else { return nil }
        if multiplier <= 0.30 {
            return String(localized: "0.25x Fine Scrubbing")
        }
        if multiplier <= 0.75 {
            return String(localized: "0.5x Fine Scrubbing")
        }
        return nil
    }

    static func chapterSegments(
        fractions: [Double],
        totalWidth: CGFloat,
        gapWidth: CGFloat = 2.5
    ) -> [ChapterSegmentLayout] {
        guard totalWidth.isFinite, totalWidth > 0 else { return [] }

        let internalBoundaries = normalizedInternalBoundaries(from: fractions)
        guard !internalBoundaries.isEmpty else {
            return [
                ChapterSegmentLayout(
                    index: 0,
                    startFraction: 0,
                    endFraction: 1,
                    minX: 0,
                    maxX: totalWidth
                ),
            ]
        }

        let boundaries = [0.0] + internalBoundaries + [1.0]
        let count = boundaries.count - 1
        let requestedGap = gapWidth.isFinite ? max(0, gapWidth) : 0
        let minWidth = minimumChapterSegmentWidth
        let maxFeasibleGap: CGFloat = if totalWidth >= CGFloat(count) * minWidth {
            max(0, (totalWidth - CGFloat(count) * minWidth) / CGFloat(count - 1))
        } else {
            0
        }
        let effectiveGap = min(requestedGap, maxFeasibleGap)
        let usableWidth = max(0, totalWidth - effectiveGap * CGFloat(count - 1))
        let widths = distributeSegmentWidths(
            boundaries: boundaries,
            usableWidth: usableWidth,
            floorWidth: min(minWidth, usableWidth / CGFloat(count))
        )

        var layouts: [ChapterSegmentLayout] = []
        layouts.reserveCapacity(count)
        var cursor: CGFloat = 0
        for index in 0..<count {
            let minX = cursor
            let isLast = index == count - 1
            let maxX = isLast ? totalWidth : min(totalWidth, cursor + widths[index])
            layouts.append(
                ChapterSegmentLayout(
                    index: index,
                    startFraction: boundaries[index],
                    endFraction: boundaries[index + 1],
                    minX: minX,
                    maxX: max(minX, maxX)
                )
            )
            cursor = maxX + effectiveGap
        }
        return layouts
    }

    static func activeChapterIndex(
        at fraction: Double,
        segments: [ChapterSegmentLayout]
    ) -> Int? {
        guard fraction.isFinite, !segments.isEmpty else { return nil }
        let clamped = min(max(fraction, 0), 1)
        let lastIndex = segments.last?.index
        for segment in segments {
            let isLast = segment.index == lastIndex
            if clamped >= segment.startFraction,
               clamped < segment.endFraction || (isLast && clamped <= segment.endFraction) {
                return segment.index
            }
        }
        if clamped <= segments[0].startFraction {
            return segments[0].index
        }
        return segments.last?.index
    }

    static func clampedThumbCenterX(
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        thumbWidth: CGFloat
    ) -> CGFloat {
        let safeTotal = totalWidth.isFinite ? max(0, totalWidth) : 0
        let safeThumb = thumbWidth.isFinite ? max(0, thumbWidth) : 0
        let safePlayed = playedWidth.isFinite ? playedWidth : 0
        let halfThumb = safeThumb * 0.5
        let upperBound = max(halfThumb, safeTotal - halfThumb)
        return min(max(safePlayed, halfThumb), upperBound)
    }

    static func clampedKnobCenterX(
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        knobSize: CGFloat
    ) -> CGFloat {
        clampedThumbCenterX(
            playedWidth: playedWidth,
            totalWidth: totalWidth,
            thumbWidth: knobSize
        )
    }

    private static func normalizedInternalBoundaries(from fractions: [Double]) -> [Double] {
        let sorted = fractions
            .filter { $0.isFinite && $0 > 0.005 && $0 < 0.995 }
            .sorted()
        var unique: [Double] = []
        unique.reserveCapacity(sorted.count)
        for value in sorted {
            if let last = unique.last, abs(value - last) < 1e-5 {
                continue
            }
            unique.append(value)
        }
        return unique
    }

    private static func distributeSegmentWidths(
        boundaries: [Double],
        usableWidth: CGFloat,
        floorWidth: CGFloat
    ) -> [CGFloat] {
        let count = boundaries.count - 1
        guard count > 0 else { return [] }
        var widths = (0..<count).map { index in
            CGFloat(boundaries[index + 1] - boundaries[index]) * usableWidth
        }
        var locked = Array(repeating: false, count: count)
        var remainingWidth = usableWidth

        while true {
            var newlyLocked = false
            var unlockedFractionSum: Double = 0
            for index in 0..<count where !locked[index] {
                unlockedFractionSum += boundaries[index + 1] - boundaries[index]
            }
            guard unlockedFractionSum > 0 else { break }
            let passRemaining = remainingWidth
            for index in 0..<count where !locked[index] {
                let share = CGFloat((boundaries[index + 1] - boundaries[index]) / unlockedFractionSum) * passRemaining
                if share < floorWidth {
                    widths[index] = floorWidth
                    locked[index] = true
                    remainingWidth = max(0, remainingWidth - floorWidth)
                    newlyLocked = true
                } else {
                    widths[index] = share
                }
            }
            if !newlyLocked { break }
        }
        return widths
    }
}

@Observable
final class PlayerGestureDisplay {
    var isSeeking = false
    var seekValue: TimeInterval = 0
    var verticalAdjustValue: Double = 0
    var scrubSpeedMultiplier: Double = 1.0

    func scrub(fraction: Double, duration: TimeInterval) {
        if !isSeeking { isSeeking = true }
        seekValue = fraction * max(duration, 1)
    }

    func commitSeek(_ commit: (TimeInterval) -> Void) {
        commit(seekValue)
        isSeeking = false
        scrubSpeedMultiplier = 1.0
    }

    func cancelSeek() {
        isSeeking = false
        scrubSpeedMultiplier = 1.0
    }
}

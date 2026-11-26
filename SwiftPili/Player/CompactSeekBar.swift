import SwiftUI
import UIKit

struct SeekBarSegment: Identifiable {
    let id: String
    let start: Double
    let end: Double
    let color: Color
    let isPOI: Bool
}

struct CompactSeekBar: View {
    let progress: Double
    var buffered: Double = 0
    var segments: [SeekBarSegment] = []
    var chapterFractions: [Double] = []
    var highEnergyPoints: [CGFloat] = []
    let isScrubbing: Bool
    var prominent = true
    var isBuffering = false
    var bottomEdgePinned = false
    var thumbSpeedText: String? = nil
    let onScrub: (Double) -> Void
    let onCommit: () -> Void
    var onSpeedMultiplierChange: ((Double) -> Void)? = nil

    @AppMotion private var motion
    @GestureState private var isTouching = false
    @State private var dragSession: DragSession?
    @State private var lastTouchEndedAsDrag = false
    @State private var measuredSpeedThumb: MeasuredSpeedThumb?

    nonisolated static let capsuleHeight: CGFloat = 16
    nonisolated static let capsuleFontSize: CGFloat = 9.5
    nonisolated static let capsuleHorizontalPadding: CGFloat = 7.5
    nonisolated static let pinnedCapsuleEdgeInset: CGFloat = 4

    private struct MeasuredSpeedThumb: Equatable {
        let text: String
        let width: CGFloat
    }

    private struct DragSession {
        var isDragging: Bool
        var progress: Double
        var lastX: CGFloat
        var speedMultiplier: Double
        var activeChapterIndex: Int?
    }

    nonisolated static func estimatedCapsuleWidth(for speedText: String) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: capsuleFontSize, weight: .bold)
        let textWidth = (speedText as NSString)
            .size(withAttributes: [.font: font])
            .width
            .rounded(.up)
        return max(capsuleHeight, textWidth + capsuleHorizontalPadding * 2)
    }

    nonisolated static func clampedThumbCenterX(
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        thumbWidth: CGFloat,
        edgeInset: CGFloat = 0
    ) -> CGFloat {
        let safeInset = edgeInset.isFinite ? max(0, edgeInset) : 0
        guard safeInset > 0 else {
            return PlayerFineScrubbingPolicy.clampedThumbCenterX(
                playedWidth: playedWidth,
                totalWidth: totalWidth,
                thumbWidth: thumbWidth
            )
        }
        let safeTotal = totalWidth.isFinite ? max(0, totalWidth) : 0
        let safeThumb = thumbWidth.isFinite ? max(0, thumbWidth) : 0
        let safePlayed = playedWidth.isFinite ? playedWidth : 0
        let minCenter = safeThumb * 0.5 + safeInset
        let maxCenter = max(minCenter, safeTotal - safeThumb * 0.5 - safeInset)
        return min(max(safePlayed, minCenter), maxCenter)
    }

    private var scrubChromeAnimation: Animation? {
        motion.animation(normal: .easeInOut(duration: 0.15))
    }

    private var thumbMorphAnimation: Animation? {
        motion.animation(normal: .spring(response: 0.28, dampingFraction: 0.84))
    }

    var body: some View {
        applyAccessibility(to: strip)
    }

    private var strip: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fills = FillWidths(
                progress: progress,
                buffered: buffered,
                width: width,
                isScrubbing: isScrubbing
            )
            let chapterSegments = PlayerFineScrubbingPolicy.chapterSegments(
                fractions: chapterFractions,
                totalWidth: width,
                gapWidth: 2.5
            )
            let hasChapters = chapterSegments.count > 1
            let restHeight: CGFloat = prominent ? 3.5 : (bottomEdgePinned ? 2.5 : 2.0)
            let maxTrackHeight: CGFloat = if isScrubbing {
                hasChapters ? 7.5 : 6.0
            } else {
                restHeight
            }
            let clampedProgress = progress.isFinite ? min(max(progress, 0), 1) : 0
            let activeChapterIndex = (isScrubbing && hasChapters)
                ? PlayerFineScrubbingPolicy.activeChapterIndex(at: clampedProgress, segments: chapterSegments)
                : nil
            let knobSize: CGFloat = isScrubbing ? 15 : 11
            let activeThumbSpeedText = thumbSpeedText
            let effectiveThumbWidth = resolvedThumbWidth(
                speedText: activeThumbSpeedText,
                knobSize: knobSize
            )
            let edgeInset: CGFloat = (activeThumbSpeedText != nil && bottomEdgePinned)
                ? Self.pinnedCapsuleEdgeInset
                : 0
            let thumbCenterX = Self.clampedThumbCenterX(
                playedWidth: fills.played,
                totalWidth: width,
                thumbWidth: effectiveThumbWidth,
                edgeInset: edgeInset
            )
            let extendsBottomHitArea = bottomEdgePinned && (prominent || isScrubbing)

            trackContent(
                fills: fills,
                width: width,
                restHeight: restHeight,
                maxTrackHeight: maxTrackHeight,
                chapterSegments: chapterSegments,
                activeChapterIndex: activeChapterIndex
            )
            .overlay(alignment: .bottom) {
                highEnergyOverlay(fills: fills, width: width, barHeight: maxTrackHeight)
            }
            .overlay(alignment: .leading) {
                playheadKnob(
                    centerX: thumbCenterX,
                    size: knobSize,
                    speedText: activeThumbSpeedText,
                    fills: fills
                )
            }
            .allowsHitTesting(false)
            .frame(maxHeight: .infinity, alignment: bottomEdgePinned ? .bottom : .center)
            .overlay(alignment: .bottom) {
                touchOverlay(
                    width: width,
                    chapterSegments: chapterSegments,
                    extendsBottomHitArea: extendsBottomHitArea
                )
            }
        }
        .frame(height: 24)
        .onChange(of: isTouching) { _, touching in
            if touching {
                lastTouchEndedAsDrag = false
                dragSession = nil
            } else if dragSession?.isDragging == true {
                lastTouchEndedAsDrag = true
                finishDragSession()
            } else {
                dragSession = nil
            }
        }
        .onDisappear {
            dragSession = nil
            lastTouchEndedAsDrag = false
            measuredSpeedThumb = nil
        }
    }

    private func touchOverlay(
        width: CGFloat,
        chapterSegments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout],
        extendsBottomHitArea: Bool
    ) -> some View {
        Color.clear
            .frame(width: width, height: extendsBottomHitArea ? 32 : 24)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width, chapterSegments: chapterSegments))
            .offset(y: extendsBottomHitArea ? 10 : 0)
    }

    private func resolvedThumbWidth(speedText: String?, knobSize: CGFloat) -> CGFloat {
        guard let speedText else { return knobSize }
        let estimated = Self.estimatedCapsuleWidth(for: speedText)
        if let measured = measuredSpeedThumb,
           measured.text == speedText,
           measured.width.isFinite,
           measured.width > estimated {
            return measured.width
        }
        return estimated
    }

    private func recordMeasuredCapsuleWidth(_ measured: CGFloat, for speedText: String?) {
        guard let speedText, measured.isFinite, measured > 1 else { return }
        if measuredSpeedThumb?.text != speedText
            || abs((measuredSpeedThumb?.width ?? 0) - measured) > 0.5 {
            measuredSpeedThumb = MeasuredSpeedThumb(text: speedText, width: measured)
        }
    }

    private func applyAccessibility<Content: View>(to content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Playback position"))
            .accessibilityValue(Text("\(Int(((progress.isFinite ? min(max(progress, 0), 1) : 0) * 100).rounded()))%"))
            .accessibilityAdjustableAction { direction in
                let current = progress.isFinite ? min(max(progress, 0), 1) : 0
                let next: Double
                switch direction {
                case .increment:
                    next = min(1, current + 0.05)
                case .decrement:
                    next = max(0, current - 0.05)
                @unknown default:
                    return
                }
                onScrub(next)
                onCommit()
            }
    }

    private func scrubGesture(
        width: CGFloat,
        chapterSegments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout]
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { gesture in
                handleDragChanged(gesture, width: width, chapterSegments: chapterSegments)
            }
            .onEnded { gesture in
                handleDragEnded(gesture, width: width)
            }
    }

    private func handleDragChanged(
        _ gesture: DragGesture.Value,
        width: CGFloat,
        chapterSegments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout]
    ) {
        let distance = hypot(gesture.translation.width, gesture.translation.height)
        let hasChapters = chapterSegments.count > 1

        if dragSession == nil {
            let initialFraction = min(max(Double(gesture.location.x / width), 0), 1)
            dragSession = DragSession(
                isDragging: false,
                progress: initialFraction,
                lastX: gesture.location.x,
                speedMultiplier: 1.0,
                activeChapterIndex: hasChapters
                    ? PlayerFineScrubbingPolicy.activeChapterIndex(at: initialFraction, segments: chapterSegments)
                    : nil
            )
        }

        guard var session = dragSession else { return }

        if !session.isDragging {
            guard distance >= 6 else { return }
            let startFraction = min(max(Double(gesture.location.x / width), 0), 1)
            let upwardOffset = max(0, -gesture.translation.height)
            let speed = PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: upwardOffset)
            session.isDragging = true
            session.progress = startFraction
            session.lastX = gesture.location.x
            session.speedMultiplier = speed
            session.activeChapterIndex = hasChapters
                ? PlayerFineScrubbingPolicy.activeChapterIndex(at: startFraction, segments: chapterSegments)
                : nil
            dragSession = session
            onSpeedMultiplierChange?(speed)
            onScrub(startFraction)
            return
        }

        let upwardOffset = max(0, -gesture.translation.height)
        let nextSpeed = PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: upwardOffset)
        if nextSpeed != session.speedMultiplier {
            session.speedMultiplier = nextSpeed
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSpeedMultiplierChange?(nextSpeed)
        }

        let deltaX = gesture.location.x - session.lastX
        session.lastX = gesture.location.x
        let deltaFraction = Double(deltaX / width) * nextSpeed
        let nextFraction = min(max(session.progress + deltaFraction, 0), 1)
        session.progress = nextFraction

        if hasChapters {
            let nextChapter = PlayerFineScrubbingPolicy.activeChapterIndex(
                at: nextFraction,
                segments: chapterSegments
            )
            if let nextChapter,
               let previousChapter = session.activeChapterIndex,
               nextChapter != previousChapter {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            session.activeChapterIndex = nextChapter
        }

        dragSession = session
        onScrub(nextFraction)
    }

    private func handleDragEnded(_ gesture: DragGesture.Value, width: CGFloat) {
        if dragSession?.isDragging == true {
            lastTouchEndedAsDrag = true
            finishDragSession()
            return
        }

        let distance = hypot(gesture.translation.width, gesture.translation.height)
        let wasDrag = lastTouchEndedAsDrag
        dragSession = nil
        lastTouchEndedAsDrag = false

        guard !wasDrag, distance < 6 else { return }
        let tapFraction = min(max(Double(gesture.location.x / width), 0), 1)
        UISelectionFeedbackGenerator().selectionChanged()
        onSpeedMultiplierChange?(1.0)
        onScrub(tapFraction)
        onCommit()
    }

    private func finishDragSession() {
        dragSession = nil
        onSpeedMultiplierChange?(1.0)
        onCommit()
    }

    private func trackContent(
        fills: FillWidths,
        width: CGFloat,
        restHeight: CGFloat,
        maxTrackHeight: CGFloat,
        chapterSegments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout],
        activeChapterIndex: Int?
    ) -> some View {
        ZStack(alignment: .leading) {
            chromeAnimated(Rectangle().fill(.white.opacity(prominent || isScrubbing ? 0.30 : 0.20)))
            timingFills(fills)
            ForEach(segments) { seg in
                sponsorBand(seg, width: width)
            }
            .transaction(value: width) { $0.animation = nil }
            PlayerSeekBarBufferingShimmer(
                isActive: isBuffering && !isScrubbing,
                cornerRadius: maxTrackHeight * 0.5
            )
        }
        .frame(height: maxTrackHeight)
        .mask {
            chapterSegmentMask(
                segments: chapterSegments,
                activeIndex: activeChapterIndex,
                width: width,
                restHeight: restHeight,
                maxTrackHeight: maxTrackHeight
            )
        }
        .animation(scrubChromeAnimation, value: isScrubbing)
        .animation(scrubChromeAnimation, value: activeChapterIndex)
        .animation(motion.animation(normal: .easeInOut(duration: 0.2)), value: prominent)
    }

    @ViewBuilder
    private func chapterSegmentMask(
        segments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout],
        activeIndex: Int?,
        width: CGFloat,
        restHeight: CGFloat,
        maxTrackHeight: CGFloat
    ) -> some View {
        if segments.count <= 1 {
            Capsule()
                .frame(width: width, height: maxTrackHeight)
        } else {
            ZStack(alignment: .leading) {
                ForEach(segments, id: \.index) { seg in
                    let segHeight: CGFloat = if isScrubbing {
                        seg.index == activeIndex ? 7.5 : 5.0
                    } else {
                        restHeight
                    }
                    let segWidth = max(1, seg.width)
                    RoundedRectangle(cornerRadius: segHeight * 0.5, style: .continuous)
                        .frame(width: segWidth, height: segHeight)
                        .offset(x: seg.minX)
                }
            }
            .frame(width: width, height: maxTrackHeight, alignment: .leading)
            .transaction(value: width) { $0.animation = nil }
        }
    }

    @ViewBuilder
    private func highEnergyOverlay(
        fills: FillWidths,
        width: CGFloat,
        barHeight: CGFloat
    ) -> some View {
        if isScrubbing, highEnergyPoints.count >= 2 {
            HighEnergyCurveOverlay(
                points: highEnergyPoints,
                playedWidth: fills.played,
                totalWidth: width,
                height: 16,
                showsTopContrastStroke: !prominent
            )
            .transaction(value: fills) { $0.animation = nil }
            .padding(.bottom, barHeight + 2)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func timingFills(_ fills: FillWidths) -> some View {
        ZStack(alignment: .leading) {
            chromeAnimated(Rectangle().fill(.white.opacity(prominent || isScrubbing ? 0.5 : 0.35)))
                .frame(width: max(0, fills.buffered - fills.played))
                .offset(x: fills.played)
            chromeAnimated(Rectangle().fill(Color.biliAccent.opacity(prominent || isScrubbing ? 1 : 0.85)))
                .frame(width: fills.played)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transaction(value: fills) { $0.animation = nil }
    }

    private func playheadKnob(
        centerX: CGFloat,
        size: CGFloat,
        speedText: String?,
        fills: FillWidths
    ) -> some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay {
                knobGraphic(size: size, speedText: speedText)
            }
            .offset(x: centerX)
            .animation(thumbMorphAnimation, value: speedText)
            .transaction(value: fills) { $0.animation = nil }
    }

    private func knobGraphic(size: CGFloat, speedText: String?) -> some View {
        let thumbHeight: CGFloat = speedText != nil ? Self.capsuleHeight : size
        return knobSurface(
            speedText: speedText,
            size: size,
            thumbHeight: thumbHeight
        )
        .opacity(prominent || isScrubbing || speedText != nil ? 1 : 0)
        .animation(scrubChromeAnimation, value: isScrubbing)
        .animation(motion.animation(normal: .easeInOut(duration: 0.2)), value: prominent)
        .animation(thumbMorphAnimation, value: speedText)
    }

    private func knobSurface(
        speedText: String?,
        size: CGFloat,
        thumbHeight: CGFloat
    ) -> some View {
        let isCapsule = speedText != nil
        let minWidth: CGFloat = if let speedText {
            max(thumbHeight, Self.estimatedCapsuleWidth(for: speedText))
        } else {
            size
        }
        return ZStack {
            if let speedText {
                thumbSpeedLabel(speedText)
                    .padding(.horizontal, Self.capsuleHorizontalPadding)
                    .transition(.opacity)
            }
        }
        .frame(
            minWidth: minWidth,
            maxWidth: isCapsule ? nil : size,
            minHeight: thumbHeight,
            maxHeight: thumbHeight
        )
        .fixedSize(horizontal: true, vertical: true)
        .clipShape(Capsule(style: .continuous))
        .background { knobFillAndHalo }
        .overlay { knobBorder(isCapsule: isCapsule) }
        .shadow(
            color: .black.opacity(isCapsule ? 0.34 : 0.40),
            radius: isCapsule ? 3 : 2,
            x: 0,
            y: isCapsule ? 1 : 0
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
            recordMeasuredCapsuleWidth(measured, for: speedText)
        }
    }

    private var knobFillAndHalo: some View {
        ZStack {
            if isScrubbing {
                Capsule(style: .continuous)
                    .fill(.white.opacity(0.22))
                    .padding(-3.5)
            }
            Capsule(style: .continuous)
                .fill(Color.white)
        }
    }

    @ViewBuilder
    private func knobBorder(isCapsule: Bool) -> some View {
        if isCapsule {
            Capsule(style: .continuous)
                .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
        }
    }

    private func thumbSpeedLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Self.capsuleFontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color.black.opacity(0.88))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
    }

    private func chromeAnimated<Content: View>(_ content: Content) -> some View {
        content
            .animation(scrubChromeAnimation, value: isScrubbing)
            .animation(motion.animation(normal: .easeInOut(duration: 0.2)), value: prominent)
    }

    private struct FillWidths: Equatable {
        let played: CGFloat
        let buffered: CGFloat

        init(progress: Double, buffered: Double, width: CGFloat, isScrubbing: Bool) {
            let playhead = Self.normalized(progress)
            let bufferedFraction = Self.normalized(buffered)
            played = playhead * width
            self.buffered = (isScrubbing ? bufferedFraction : max(playhead, bufferedFraction)) * width
        }

        private static func normalized(_ fraction: Double) -> Double {
            fraction.isFinite ? min(max(fraction, 0), 1) : 0
        }
    }

    @ViewBuilder
    private func sponsorBand(_ seg: SeekBarSegment, width: CGFloat) -> some View {
        let start = min(max(seg.start, 0), 1) * width
        if seg.isPOI {
            chromeAnimated(Capsule().fill(seg.color.opacity(prominent || isScrubbing ? 1 : 0.85)))
                .frame(width: 2)
                .offset(x: start - 1)
        } else {
            let end = min(max(seg.end, 0), 1) * width
            chromeAnimated(Capsule().fill(seg.color.opacity(prominent || isScrubbing ? 0.95 : 0.75)))
                .frame(width: max(end - start, 1.5))
                .offset(x: start)
        }
    }
}

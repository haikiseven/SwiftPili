import Foundation
import SwiftUI

struct PlayerBufferingPresentationPolicy: Sendable {
    static let centerSpinnerDelay: TimeInterval = 0.18
    static let minimumVisibleDuration: TimeInterval = 0.30
    static let thumbSpeedCollapseDelay: TimeInterval = 0.45
    static let fullscreenLongStallCornerDelay: TimeInterval = 1.0

    static func shouldShowFullscreenCornerStallBadge(
        isFullscreen: Bool,
        isPortraitImmersive: Bool,
        loadingDisplayMode: PlayerLoadingDisplayMode,
        controlsOrSeekVisible: Bool,
        isSuppressed: Bool
    ) -> Bool {
        isFullscreen
            && !isPortraitImmersive
            && loadingDisplayMode == .seekBarCapsule
            && !controlsOrSeekVisible
            && !isSuppressed
    }

    static func shouldSuppressCenterSpinner(
        isSeeking: Bool,
        isSwipeSeeking: Bool,
        isDraggingHairlineBar: Bool,
        isVerticalAdjusting: Bool,
        hasDanmakuPopover: Bool,
        isPlaybackUnavailable: Bool,
        isPlaybackEnded: Bool
    ) -> Bool {
        isSeeking
            || isSwipeSeeking
            || isDraggingHairlineBar
            || isVerticalAdjusting
            || hasDanmakuPopover
            || isPlaybackUnavailable
            || isPlaybackEnded
    }

    static func formattedNetworkSpeed(
        _ bytesPerSecond: Double,
        mode: PlayerMode
    ) -> String? {
        guard mode != .offline else { return nil }
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1 else {
            return "0 KB/s"
        }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
        }
        if bytesPerSecond >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1024)
        }
        return String(format: "%.0f B/s", bytesPerSecond)
    }

    static func shouldSuppressCenterOverlay(
        isSuppressed: Bool,
        compact: Bool,
        loadingDisplayMode: PlayerLoadingDisplayMode
    ) -> Bool {
        isSuppressed || (!compact && loadingDisplayMode == .seekBarCapsule)
    }

    static func formattedActiveThumbSpeed(
        _ bytesPerSecond: Double,
        mode: PlayerMode
    ) -> String? {
        guard mode != .offline,
              bytesPerSecond.isFinite,
              bytesPerSecond >= 1024 else {
            return nil
        }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
        }
        return String(format: "%.0f KB/s", bytesPerSecond / 1024)
    }
}

struct PlayerDebouncedBufferingOverlay: View {
    let isBuffering: Bool
    let isSuppressed: Bool
    let networkSpeedBytesPerSecond: Double
    let mode: PlayerMode
    let compact: Bool
    let delaySeconds: TimeInterval
    let reportsCenterVisibility: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

    @State private var overlayID = UUID()
    @State private var isPresented = false
    @State private var presentedAt: ContinuousClock.Instant?
    @State private var transitionTask: Task<Void, Never>?

    init(
        isBuffering: Bool,
        isSuppressed: Bool = false,
        networkSpeedBytesPerSecond: Double = 0,
        mode: PlayerMode = .vod,
        compact: Bool = false,
        delaySeconds: TimeInterval = PlayerBufferingPresentationPolicy.centerSpinnerDelay,
        reportsCenterVisibility: Bool = false
    ) {
        self.isBuffering = isBuffering
        self.isSuppressed = isSuppressed
        self.networkSpeedBytesPerSecond = networkSpeedBytesPerSecond
        self.mode = mode
        self.compact = compact
        self.delaySeconds = delaySeconds
        self.reportsCenterVisibility = reportsCenterVisibility
    }

    private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
        if let parsed = PlayerLoadingDisplayMode(rawValue: loadingDisplayModeRaw) {
            return parsed
        }
        return legacyShowNetworkSpeed ? .seekBarCapsule : .centerOverlay
    }

    private var effectiveIsSuppressed: Bool {
        PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
            isSuppressed: isSuppressed,
            compact: compact,
            loadingDisplayMode: effectiveLoadingDisplayMode
        )
    }

    private var displayedSpeedText: String? {
        guard !compact, mode != .offline else { return nil }
        let passed = networkSpeedBytesPerSecond.isFinite ? networkSpeedBytesPerSecond : 0
        let live = PlayerViewModel.shared.stats.networkSpeed
        let resolvedSpeed = max(passed, live.isFinite ? live : 0)
        return PlayerBufferingPresentationPolicy.formattedNetworkSpeed(
            resolvedSpeed,
            mode: mode
        )
    }

    private var showAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)
    }

    private var hideAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    var body: some View {
        ZStack {
            if isPresented && !effectiveIsSuppressed {
                PlayerBufferingPill(
                    compact: compact,
                    speedText: displayedSpeedText
                )
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            syncPresentationState()
        }
        .onChange(of: isBuffering) { _, _ in
            syncPresentationState()
        }
        .onChange(of: effectiveIsSuppressed) { _, _ in
            syncPresentationState()
        }
        .onChange(of: reportsCenterVisibility) { _, reports in
            if reports {
                if isPresented && !effectiveIsSuppressed {
                    PlayerViewModel.shared.setCenterBufferingOverlayPresented(true, id: overlayID)
                }
            } else {
                PlayerViewModel.existingShared?.setCenterBufferingOverlayPresented(false, id: overlayID)
            }
        }
        .onDisappear {
            cancelPendingTransition()
            presentedAt = nil
            isPresented = false
            PlayerViewModel.existingShared?.setCenterBufferingOverlayPresented(false, id: overlayID)
        }
    }

    private func syncPresentationState() {
        if effectiveIsSuppressed {
            hideImmediately()
            return
        }

        if isBuffering {
            schedulePresentation()
        } else {
            scheduleDismissalRespectingMinimumDwell()
        }
    }

    private func schedulePresentation() {
        cancelPendingTransition()
        guard !isPresented else { return }

        let delay = max(0, delaySeconds)
        if delay <= 0.001 {
            presentNow()
            return
        }

        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            presentNow()
            transitionTask = nil
        }
    }

    private func scheduleDismissalRespectingMinimumDwell() {
        cancelPendingTransition()
        guard isPresented else {
            presentedAt = nil
            return
        }

        let remaining = remainingVisibleDuration()
        if remaining <= 0.005 {
            dismissNow(animation: hideAnimation)
            return
        }

        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            dismissNow(animation: hideAnimation)
            transitionTask = nil
        }
    }

    private func hideImmediately() {
        cancelPendingTransition()
        let quickAnimation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.12)
        dismissNow(animation: quickAnimation)
    }

    private func presentNow() {
        guard !effectiveIsSuppressed else { return }
        presentedAt = .now
        if reportsCenterVisibility {
            PlayerViewModel.shared.setCenterBufferingOverlayPresented(true, id: overlayID)
        }
        withAnimation(showAnimation) {
            isPresented = true
        }
    }

    private func dismissNow(animation: Animation?) {
        presentedAt = nil
        PlayerViewModel.existingShared?.setCenterBufferingOverlayPresented(false, id: overlayID)
        guard isPresented else { return }
        withAnimation(animation) {
            isPresented = false
        }
    }

    private func remainingVisibleDuration() -> TimeInterval {
        let minimum = PlayerBufferingPresentationPolicy.minimumVisibleDuration
        guard let presentedAt else { return 0 }
        let elapsedDuration = presentedAt.duration(to: .now)
        let elapsed = TimeInterval(elapsedDuration.components.seconds)
            + TimeInterval(elapsedDuration.components.attoseconds) * 1e-18
        return max(0, minimum - elapsed)
    }

    private func cancelPendingTransition() {
        transitionTask?.cancel()
        transitionTask = nil
    }
}

struct PlayerSeekBarBufferingShimmer: View {
    let isActive: Bool
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sweepPeriod: TimeInterval = 1.35
    private static let breathingPeriod: TimeInterval = 2.0

    init(isActive: Bool, cornerRadius: CGFloat = 3) {
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        Group {
            if isActive {
                shimmerCanvas
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: max(0, cornerRadius),
                            style: .continuous
                        )
                    )
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isActive)
    }

    private var shimmerCanvas: some View {
        let accent = Color.biliAccent
        return GeometryReader { proxy in
            if proxy.size.width > 0, proxy.size.height > 0 {
                if reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                        breathingBand(date: context.date, accent: accent)
                    }
                } else {
                    TimelineView(.animation) { context in
                        sweepingBand(in: proxy.size, date: context.date, accent: accent)
                    }
                }
            }
        }
    }

    private func sweepingBand(in size: CGSize, date: Date, accent: Color) -> some View {
        let seconds = date.timeIntervalSinceReferenceDate
        let rawPhase = seconds.truncatingRemainder(dividingBy: Self.sweepPeriod) / Self.sweepPeriod
        let phase = rawPhase < 0 ? rawPhase + 1 : rawPhase
        let bandWidth = max(48, size.width * 0.42)
        let offsetX = -bandWidth + (size.width + bandWidth) * phase

        return ZStack(alignment: .leading) {
            Color.white.opacity(0.08)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: Color.white.opacity(0.20), location: 0.28),
                    .init(color: Color.white.opacity(0.68), location: 0.50),
                    .init(color: accent.opacity(0.42), location: 0.64),
                    .init(color: Color.white.opacity(0.18), location: 0.80),
                    .init(color: .clear, location: 1.00)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: bandWidth, height: size.height)
            .offset(x: offsetX)
        }
        .frame(width: size.width, height: size.height)
    }

    private func breathingBand(date: Date, accent: Color) -> some View {
        let seconds = date.timeIntervalSinceReferenceDate
        let wave = 0.5 + 0.5 * sin(seconds * (2 * .pi / Self.breathingPeriod))
        let opacity = 0.14 + 0.22 * wave

        return LinearGradient(
            colors: [
                Color.white.opacity(opacity),
                accent.opacity(opacity * 0.72),
                Color.white.opacity(opacity)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

private struct PlayerBufferingPill: View {
    let compact: Bool
    let speedText: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var diameter: CGFloat { compact ? 30 : 44 }

    private var ringDiameter: CGFloat {
        if compact { return 16 }
        return speedText == nil ? 22 : 20
    }

    private var lineWidth: CGFloat { compact ? 2.2 : 2.8 }

    private var horizontalPadding: CGFloat { speedText == nil ? 0 : 14 }

    private var morphAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.84)
    }

    private var accessibilityText: String {
        let base = String(localized: "Buffering")
        if let speedText {
            return "\(base), \(speedText)"
        }
        return base
    }

    var body: some View {
        pillContent
            .background { pillBackground }
            .overlay { pillBorder }
            .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 4)
            .environment(\.colorScheme, .dark)
            .animation(morphAnimation, value: speedText != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
    }

    private var pillContent: some View {
        HStack(spacing: 8) {
            PlayerBufferingRing(
                diameter: ringDiameter,
                lineWidth: lineWidth
            )
            if let speedText {
                PlayerBufferingSpeedLabel(text: speedText, reduceMotion: reduceMotion)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(minWidth: diameter, minHeight: diameter, maxHeight: diameter)
    }

    private var pillBackground: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.36))
        }
    }

    private var pillBorder: some View {
        Capsule(style: .continuous)
            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
    }
}

struct PlayerNetworkSpeedCapsuleBadge: View {
    let bytesPerSecond: Double
    let mode: PlayerMode

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(bytesPerSecond: Double, mode: PlayerMode = .vod) {
        self.bytesPerSecond = bytesPerSecond
        self.mode = mode
    }

    private var isActive: Bool {
        bytesPerSecond.isFinite && bytesPerSecond >= 1
    }

    private var speedText: String? {
        PlayerBufferingPresentationPolicy.formattedNetworkSpeed(
            bytesPerSecond,
            mode: mode
        )
    }

    private var numberAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    var body: some View {
        if let speedText {
            badgeContent(text: speedText)
                .background { badgeBackground }
                .overlay { badgeBorder }
                .shadow(color: Color.black.opacity(0.24), radius: 6, x: 0, y: 2)
                .environment(\.colorScheme, .dark)
                .animation(numberAnimation, value: speedText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(speedText)
        }
    }

    private func badgeContent(text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isActive ? Color.biliAccent : Color.white.opacity(0.55))
            badgeLabel(text: text)
        }
        .padding(.horizontal, 7)
        .frame(height: 21)
    }

    private func badgeLabel(text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(isActive ? Color.white.opacity(0.94) : Color.white.opacity(0.76))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(.numericText())
    }

    private var badgeBackground: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.32))
        }
    }

    private var badgeBorder: some View {
        Capsule(style: .continuous)
            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65)
    }
}

private struct PlayerBufferingSpeedLabel: View {
    let text: String
    let reduceMotion: Bool

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.94))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: text)
    }
}

private struct PlayerBufferingRing: View {
    let diameter: CGFloat
    let lineWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let rotationPeriod: TimeInterval = 0.92

    var body: some View {
        let accent = Color.biliAccent
        if reduceMotion {
            arcLayers(rotation: .degrees(-90), accent: accent)
        } else {
            TimelineView(.animation) { context in
                arcLayers(rotation: rotationAngle(for: context.date), accent: accent)
            }
        }
    }

    private func rotationAngle(for date: Date) -> Angle {
        let seconds = date.timeIntervalSinceReferenceDate
        let rawPhase = seconds.truncatingRemainder(dividingBy: Self.rotationPeriod) / Self.rotationPeriod
        let phase = rawPhase < 0 ? rawPhase + 1 : rawPhase
        return .degrees(phase * 360)
    }

    private func arcLayers(rotation: Angle, accent: Color) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0.08, to: 0.83)
                .stroke(
                    arcGradient(accent: accent),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(rotation)
        }
        .frame(width: diameter, height: diameter)
    }

    private func arcGradient(accent: Color) -> AngularGradient {
        AngularGradient(
            gradient: Gradient(stops: [
                .init(color: .clear, location: 0.00),
                .init(color: .clear, location: 0.08),
                .init(color: accent.opacity(0.85), location: 0.48),
                .init(color: accent, location: 0.76),
                .init(color: .white, location: 0.83),
                .init(color: .white, location: 0.92),
                .init(color: .clear, location: 0.98)
            ]),
            center: .center
        )
    }
}

struct PlayerFullscreenLongStallCornerBadge: View {
    let isStalled: Bool
    let isFullscreen: Bool
    let isPortraitImmersive: Bool
    let controlsOrSeekVisible: Bool
    let isSuppressed: Bool
    let networkSpeedBytesPerSecond: Double
    let mode: PlayerMode
    let chromeInsets: PlayerChromeInsets

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

    @State private var isPresented = false
    @State private var delayTask: Task<Void, Never>?

    private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
        if let parsed = PlayerLoadingDisplayMode(rawValue: loadingDisplayModeRaw) {
            return parsed
        }
        return legacyShowNetworkSpeed ? .seekBarCapsule : .centerOverlay
    }

    private var isEligible: Bool {
        PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
            isFullscreen: isFullscreen,
            isPortraitImmersive: isPortraitImmersive,
            loadingDisplayMode: effectiveLoadingDisplayMode,
            controlsOrSeekVisible: controlsOrSeekVisible,
            isSuppressed: isSuppressed
        )
    }

    private var displayedSpeedText: String? {
        let passed = networkSpeedBytesPerSecond.isFinite ? networkSpeedBytesPerSecond : 0
        let live = PlayerViewModel.shared.stats.networkSpeed
        let resolved = max(passed, live.isFinite ? live : 0)
        return PlayerBufferingPresentationPolicy.formattedNetworkSpeed(resolved, mode: mode)
    }

    var body: some View {
        ZStack {
            if isPresented && isEligible {
                badgeCapsule
                    .padding(.leading, max(16, chromeInsets.horizontal + 12))
                    .padding(.bottom, max(14, chromeInsets.bottom + 8))
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottomLeading)))
            }
        }
        .allowsHitTesting(false)
        .onAppear { syncState() }
        .onChange(of: isStalled) { _, _ in syncState() }
        .onChange(of: isEligible) { _, _ in syncState() }
        .onDisappear {
            cancelTask()
            isPresented = false
        }
    }

    private var badgeCapsule: some View {
        HStack(spacing: 7) {
            PlayerBufferingRing(diameter: 14, lineWidth: 2.0)
            if let speedText = displayedSpeedText {
                Text(speedText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background { badgeBackground }
        .overlay { badgeBorder }
        .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
        .environment(\.colorScheme, .dark)
    }

    private var badgeBackground: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.32))
        }
    }

    private var badgeBorder: some View {
        Capsule(style: .continuous)
            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
    }

    private func syncState() {
        guard isEligible, isStalled else {
            cancelTask()
            if isPresented {
                let anim: Animation? = controlsOrSeekVisible || reduceMotion ? nil : .easeOut(duration: 0.16)
                withAnimation(anim) {
                    isPresented = false
                }
            }
            return
        }
        guard !isPresented, delayTask == nil else { return }
        delayTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlayerBufferingPresentationPolicy.fullscreenLongStallCornerDelay))
            guard !Task.isCancelled, isEligible, isStalled else {
                delayTask = nil
                return
            }
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
                isPresented = true
            }
            delayTask = nil
        }
    }

    private func cancelTask() {
        delayTask?.cancel()
        delayTask = nil
    }
}

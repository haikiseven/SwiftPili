import SwiftUI

enum PlayerSeekStripPresentationPolicy {
    static func shouldExpandThumbSpeedCapsule(
        loadingDisplayMode: PlayerLoadingDisplayMode,
        persistence: PlayerSpeedCapsulePersistence = .bufferingOrControlsOnly,
        mode: PlayerMode,
        isCenterBufferingOverlayPresented: Bool,
        playbackEnded: Bool,
        isLoadingOrBuffering: Bool,
        controlsOrScrubActive: Bool
    ) -> Bool {
        guard loadingDisplayMode == .seekBarCapsule,
              mode != .offline,
              !isCenterBufferingOverlayPresented,
              !playbackEnded else {
            return false
        }
        if isLoadingOrBuffering {
            return true
        }
        switch persistence {
        case .bufferingOrControlsOnly:
            return controlsOrScrubActive
        case .onActiveTraffic, .alwaysPinned:
            return true
        }
    }

    static func liveThumbSpeedText(
        loadingDisplayMode: PlayerLoadingDisplayMode,
        persistence: PlayerSpeedCapsulePersistence,
        mode: PlayerMode,
        isCenterBufferingOverlayPresented: Bool,
        playbackEnded: Bool,
        isLoadingOrBuffering: Bool,
        controlsOrScrubActive: Bool,
        networkSpeedBytesPerSecond: Double
    ) -> String? {
        guard shouldExpandThumbSpeedCapsule(
            loadingDisplayMode: loadingDisplayMode,
            persistence: persistence,
            mode: mode,
            isCenterBufferingOverlayPresented: isCenterBufferingOverlayPresented,
            playbackEnded: playbackEnded,
            isLoadingOrBuffering: isLoadingOrBuffering,
            controlsOrScrubActive: controlsOrScrubActive
        ) else {
            return nil
        }
        if isLoadingOrBuffering || persistence == .alwaysPinned {
            return PlayerBufferingPresentationPolicy.formattedNetworkSpeed(
                networkSpeedBytesPerSecond,
                mode: mode
            )
        }
        return PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(
            networkSpeedBytesPerSecond,
            mode: mode
        )
    }

    static func shouldMountStageSeekStrip(
        surfaceRoleIsInline: Bool,
        isPlayerFullscreen: Bool
    ) -> Bool {
        surfaceRoleIsInline && !isPlayerFullscreen
    }
}

struct PlayerSeekStrip: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let gestureDisplay: PlayerGestureDisplay
    let chromeInsets: PlayerChromeInsets
    var inlineCornerRadius: CGFloat = 0
    var containerHeight: CGFloat = 0
    var suppressScrubPreview = false
    var embeddedInBottomBar = false
    let controlAnimation: Animation?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @AppStorage(PlayerPlaybackPreferences.highEnergyBarEnabledKey) private var highEnergyBarEnabled = true
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage(PlayerPlaybackPreferences.speedCapsulePersistenceKey) private var speedCapsulePersistenceRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false
    @State private var stripWidth: CGFloat = 0
    @State private var scrubBubbleHeight: CGFloat = 0
    @State private var isVisible = false
    @State private var scrubInteraction: ScrubInteraction?
    @State private var cachedSponsorSegments: [SeekBarSegment] = []
    @State private var retainedThumbSpeedText: String?
    @State private var thumbSpeedClearTask: Task<Void, Never>?
    private var isOwner: Bool { isCurrentOwner && player.ownerKey == owner }

    private struct ThumbSpeedSyncState: Equatable {
        let isAllowed: Bool
        let activeTrafficText: String?
    }

    private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
        if let parsed = PlayerLoadingDisplayMode(rawValue: loadingDisplayModeRaw) {
            return parsed
        }
        return legacyShowNetworkSpeed ? .seekBarCapsule : .centerOverlay
    }

    private var isLoadingForSeekBarCapsule: Bool {
        (player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded
    }

    private var shouldMountSeekStrip: Bool {
        guard isOwner, player.mode.isSeekable else { return false }
        if player.currentURL != nil {
            return true
        }
        return effectiveLoadingDisplayMode == .seekBarCapsule && isLoadingForSeekBarCapsule
    }

    private var effectiveSpeedCapsulePersistence: PlayerSpeedCapsulePersistence {
        PlayerSpeedCapsulePersistence(rawValue: speedCapsulePersistenceRaw) ?? .bufferingOrControlsOnly
    }

    private var isInlineBottomEdge: Bool {
        !embeddedInBottomBar && !player.isFullscreen
    }

    private var isThumbSpeedCapsuleModeActive: Bool {
        let controlsOrScrubActive = embeddedInBottomBar
            ? (player.showControls || gestureDisplay.isSeeking)
            : (player.showControls || gestureDisplay.isSeeking)
        return PlayerSeekStripPresentationPolicy.shouldExpandThumbSpeedCapsule(
            loadingDisplayMode: effectiveLoadingDisplayMode,
            persistence: effectiveSpeedCapsulePersistence,
            mode: player.mode,
            isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
            playbackEnded: player.playbackEnded,
            isLoadingOrBuffering: isLoadingForSeekBarCapsule,
            controlsOrScrubActive: controlsOrScrubActive
        )
    }

    private var activeDownloadSpeedText: String? {
        guard isThumbSpeedCapsuleModeActive else { return nil }
        return PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(
            player.stats.networkSpeed,
            mode: player.mode
        )
    }

    private var liveThumbSpeedText: String? {
        let controlsOrScrubActive = player.showControls || gestureDisplay.isSeeking
        return PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
            loadingDisplayMode: effectiveLoadingDisplayMode,
            persistence: effectiveSpeedCapsulePersistence,
            mode: player.mode,
            isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
            playbackEnded: player.playbackEnded,
            isLoadingOrBuffering: isLoadingForSeekBarCapsule,
            controlsOrScrubActive: controlsOrScrubActive,
            networkSpeedBytesPerSecond: player.stats.networkSpeed
        )
    }

    private var displayedThumbSpeedText: String? {
        guard isThumbSpeedCapsuleModeActive else { return nil }
        return liveThumbSpeedText ?? retainedThumbSpeedText
    }

    private var thumbSpeedSyncState: ThumbSpeedSyncState {
        ThumbSpeedSyncState(
            isAllowed: isThumbSpeedCapsuleModeActive,
            activeTrafficText: liveThumbSpeedText
        )
    }

    private var isBufferingForSeekBar: Bool {
        if player.isBuffering {
            return true
        }
        return effectiveLoadingDisplayMode == .seekBarCapsule && isLoadingForSeekBarCapsule
    }

    private var isStripVisible: Bool {
        if embeddedInBottomBar {
            return true
        }
        return player.showControls
            || gestureDisplay.isSeeking
            || !player.playbackEnded
            || (effectiveLoadingDisplayMode == .seekBarCapsule && isLoadingForSeekBarCapsule)
    }

    private var isStripInteractive: Bool {
        guard player.currentURL != nil else { return false }
        if embeddedInBottomBar {
            return true
        }
        return player.showControls || gestureDisplay.isSeeking
    }

    var body: some View {
        if shouldMountSeekStrip {
            applyChromeLayout(to: applyLifecycle(to: seekTimeline))
        }
    }

    private var seekTimeline: some View {
        let interval = samplingInterval(
            sceneIsActive: scenePhase == .active, isVisible: isVisible,
            width: stripWidth, displayScale: displayScale
        )
        let chapterFractions = VideoChapter.tickFractions(
            for: player.videoChapters,
            duration: player.duration
        )
        let highEnergyPoints = currentHighEnergyPoints
        let thumbSpeedText = displayedThumbSpeedText
        let seekBarBuffering = isBufferingForSeekBar
        return TimelineView(.animation(minimumInterval: interval ?? 0.25, paused: interval == nil)) { _ in
            let shown = projection(samplingClock: interval != nil)
            CompactSeekBar(
                progress: shown.progress,
                buffered: shown.buffered,
                segments: cachedSponsorSegments,
                chapterFractions: chapterFractions,
                highEnergyPoints: highEnergyPoints,
                isScrubbing: gestureDisplay.isSeeking,
                prominent: embeddedInBottomBar ? true : player.showControls,
                isBuffering: seekBarBuffering,
                bottomEdgePinned: isInlineBottomEdge,
                thumbSpeedText: thumbSpeedText,
                onScrub: updateScrub,
                onCommit: finishScrub,
                onSpeedMultiplierChange: updateScrubSpeedMultiplier
            )
        }
        .modifier(HighEnergyFetchTrigger(
            key: highEnergyKey,
            enabled: highEnergyBarEnabled,
            isScrubbing: gestureDisplay.isSeeking,
            player: player
        ))
        .overlay(alignment: .bottomLeading) {
            if gestureDisplay.isSeeking, !suppressScrubPreview, stripWidth > 0, isStripVisible {
                scrubPreviewOverlay
            }
        }
        .background { widthReader }
    }

    private var widthReader: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear { stripWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in stripWidth = width }
        }
    }

    private func applyLifecycle<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: sponsorCacheKey, initial: true) { _, _ in
                cachedSponsorSegments = SeekStripSponsorBuilder.segments(for: player)
            }
            .onChange(of: thumbSpeedSyncState, initial: true) { _, state in
                syncThumbSpeedRetention(state)
            }
            .onAppear { isVisible = true }
            .onChange(of: scrubSource) { _, current in
                cancelThumbSpeedClearTask()
                retainedThumbSpeedText = activeDownloadSpeedText
                guard case .active(let source) = scrubInteraction, source != current else { return }
                scrubInteraction = .retired
                gestureDisplay.cancelSeek()
            }
            .onDisappear {
                isVisible = false
                clearThumbSpeedRetention()
                if case .active = scrubInteraction { gestureDisplay.cancelSeek() }
                scrubInteraction = nil
            }
    }

    private func syncThumbSpeedRetention(_ state: ThumbSpeedSyncState) {
        guard state.isAllowed else {
            clearThumbSpeedRetention()
            return
        }
        if let activeText = state.activeTrafficText {
            cancelThumbSpeedClearTask()
            if retainedThumbSpeedText != activeText {
                retainedThumbSpeedText = activeText
            }
            return
        }
        guard retainedThumbSpeedText != nil, thumbSpeedClearTask == nil else { return }
        thumbSpeedClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlayerBufferingPresentationPolicy.thumbSpeedCollapseDelay))
            guard !Task.isCancelled else { return }
            if liveThumbSpeedText == nil {
                retainedThumbSpeedText = nil
            }
            thumbSpeedClearTask = nil
        }
    }

    private func cancelThumbSpeedClearTask() {
        thumbSpeedClearTask?.cancel()
        thumbSpeedClearTask = nil
    }

    private func clearThumbSpeedRetention() {
        cancelThumbSpeedClearTask()
        retainedThumbSpeedText = nil
    }

    private func applyChromeLayout<Content: View>(to content: Content) -> some View {
        let horizontalPadding: CGFloat = embeddedInBottomBar
            ? 0
            : (player.isFullscreen ? chromeInsets.horizontal : inlineCornerRadius)
        return content
            .padding(.horizontal, horizontalPadding)
            .opacity(isStripVisible ? 1 : 0)
            .allowsHitTesting(isStripInteractive)
            .accessibilityHidden(!isStripInteractive)
            .animation(controlAnimation, value: isStripVisible)
            .animation(controlAnimation, value: gestureDisplay.isSeeking)
    }

    private var scrubPreviewOverlay: some View {
        let fraction = player.duration > 0
            ? min(max(gestureDisplay.seekValue / player.duration, 0), 1)
            : 0
        let halfWidth: CGFloat = player.isFullscreen ? 96 : 74
        let minCenter = min(halfWidth + 4, stripWidth * 0.5)
        let maxCenter = max(minCenter, stripWidth - halfWidth - 4)
        let clampedCenter = min(max(fraction * stripWidth, minCenter), maxCenter)
        let isCompactInline = !player.isFullscreen && containerHeight > 0 && containerHeight < 250
        let hasPreviewImage = PlayerStoryboardPreviewLoader.shared.previewImage != nil
        let compactScale: CGFloat = (isCompactInline && hasPreviewImage) ? 0.84 : 1.0
        let desiredOffsetY: CGFloat = if embeddedInBottomBar {
            if player.isFullscreen {
                -54
            } else if isCompactInline {
                -44
            } else {
                -48
            }
        } else if player.isFullscreen {
            -92
        } else if isCompactInline {
            player.showControls ? -56 : -30
        } else {
            player.showControls ? -72 : -34
        }
        let previewOffsetY: CGFloat = {
            guard containerHeight > 0 else { return desiredOffsetY }
            let seekBottom: CGFloat = if embeddedInBottomBar {
                player.isFullscreen
                    ? (44 + max(10, chromeInsets.bottom + 6))
                    : (44 + 6 + chromeInsets.bottom)
            } else {
                player.isFullscreen ? (chromeInsets.bottom + 14) : 0
            }
            let topClearance = chromeInsets.top + (player.showControls ? 54 : 10)
            let availableFromSeekBottom = max(0, containerHeight - seekBottom - topClearance)
            let fallbackHeight: CGFloat = hasPreviewImage ? (player.isFullscreen ? 128 : 100) : 34
            let effectiveHeight = (scrubBubbleHeight > 0 ? scrubBubbleHeight : fallbackHeight) * compactScale
            let maxUpwardTravel = max(28, availableFromSeekBottom - effectiveHeight)
            return max(desiredOffsetY, -maxUpwardTravel)
        }()
        return PlayerScrubPreviewBubble(
            player: player,
            seekTime: gestureDisplay.seekValue,
            scrubSpeedMultiplier: gestureDisplay.scrubSpeedMultiplier
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(scrubBubbleHeight - height) > 0.5 {
                scrubBubbleHeight = height
            }
        }
        .scaleEffect(compactScale, anchor: .bottom)
        .frame(width: halfWidth * 2, alignment: .center)
        .offset(x: clampedCenter - halfWidth, y: previewOffsetY)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private struct ScrubSource: Equatable {
        let owner: PlayerOwnerLease
        let load: Int
        let backend: ObjectIdentifier
        let runtime: UInt64
    }

    private enum ScrubInteraction {
        case active(ScrubSource)
        case retired
    }

    private var scrubSource: ScrubSource? {
        guard isOwner, let lease = player.currentOwnerLease, lease.owner == owner,
              player.currentURL != nil, player.mode.isSeekable else { return nil }
        _ = player.playerGeneration
        let backend = player.backend
        return ScrubSource(
            owner: lease, load: player.loadGeneration,
            backend: ObjectIdentifier(backend), runtime: backend.runtimeGeneration
        )
    }

    private func updateScrubSpeedMultiplier(_ multiplier: Double) {
        if gestureDisplay.scrubSpeedMultiplier != multiplier {
            gestureDisplay.scrubSpeedMultiplier = multiplier
        }
    }

    private func updateScrub(_ fraction: Double) {
        guard let source = scrubSource else { return }
        switch scrubInteraction {
        case .none:
            guard !gestureDisplay.isSeeking else { return }
            scrubInteraction = .active(source)
        case .active(let accepted):
            guard source == accepted, gestureDisplay.isSeeking else { return }
        case .retired:
            return
        }
        player.scheduleHideControls(isSeeking: true)
        gestureDisplay.scrub(fraction: fraction, duration: player.duration)
    }

    private func finishScrub() {
        defer { scrubInteraction = nil }
        guard case .active(let source) = scrubInteraction, gestureDisplay.isSeeking else { return }
        guard source == scrubSource else {
            gestureDisplay.cancelSeek()
            player.scheduleHideControls()
            return
        }
        gestureDisplay.commitSeek { player.seek(to: $0) }
        player.scheduleHideControls()
    }

    struct Projection: Equatable {
        let progress: Double
        let buffered: Double
    }

    func projection(samplingClock: Bool) -> Projection {
        guard isOwner, player.duration.isFinite, player.duration > 0 else {
            return Projection(progress: 0, buffered: 0)
        }
        let position = player.seekStripDisplayPosition(gestureDisplay: gestureDisplay, samplingClock: samplingClock)
        let end = player.seekStripBufferedEnd ?? 0
        return Projection(progress: position / player.duration, buffered: end / player.duration)
    }

    func samplingInterval(
        sceneIsActive: Bool, isVisible: Bool, width: CGFloat, displayScale: CGFloat
    ) -> TimeInterval? {
        guard sceneIsActive, isVisible, isOwner,
              player.mode.isSeekable, player.currentURL != nil,
              isStripVisible,
              player.duration.isFinite, player.duration > 0,
              width.isFinite, width > 0, displayScale.isFinite, displayScale > 0 else { return nil }
        if gestureDisplay.isSeeking { return BufferedTimeUIProjection.defaultCadence }
        guard player.canSampleSeekStripClock,
              player.playbackRate.isFinite, player.playbackRate > 0 else { return nil }
        let pixels = Double(width * displayScale)
        let interval = player.duration / pixels / Double(player.playbackRate)
        return min(max(interval, 1.0 / 60), BufferedTimeUIProjection.defaultCadence)
    }

    private var sponsorCacheKey: SeekStripSponsorBuilder.CacheKey {
        SeekStripSponsorBuilder.cacheKey(for: player)
    }

    private var highEnergyKey: PlayerHighEnergyStore.ContentKey? {
        guard highEnergyBarEnabled,
              let cid = player.currentCid, cid > 0 else {
            return nil
        }
        switch player.mode {
        case .vod:
            guard let aid = player.currentAid, aid > 0 else { return nil }
            return PlayerHighEnergyStore.ContentKey(aid: aid, cid: cid)
        case .offline:
            return PlayerHighEnergyStore.ContentKey(aid: player.currentAid ?? 0, cid: cid)
        case .live:
            return nil
        }
    }

    private var currentHighEnergyPoints: [CGFloat] {
        guard highEnergyBarEnabled, let key = highEnergyKey else { return [] }
        return PlayerHighEnergyStore.shared.points(aid: key.aid, cid: key.cid)
    }
}

struct PlayerInlineAmbientSeekStrip: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let inlineCornerRadius: CGFloat

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var stripWidth: CGFloat = 0
    @State private var isVisible = false
    @State private var cachedSponsorSegments: [SeekBarSegment] = []

    init(
        player: PlayerViewModel,
        owner: String,
        isCurrentOwner: Bool,
        inlineCornerRadius: CGFloat = 0
    ) {
        self.player = player
        self.owner = owner
        self.isCurrentOwner = isCurrentOwner
        self.inlineCornerRadius = inlineCornerRadius
    }

    private var isOwner: Bool { isCurrentOwner && player.ownerKey == owner }

    private var horizontalInset: CGFloat {
        max(0, inlineCornerRadius * 0.45)
    }

    var body: some View {
        if isOwner, player.mode.isSeekable, player.currentURL != nil {
            ambientTimeline
                .padding(.horizontal, horizontalInset)
                .onChange(of: SeekStripSponsorBuilder.cacheKey(for: player), initial: true) { _, _ in
                    cachedSponsorSegments = SeekStripSponsorBuilder.segments(for: player)
                }
                .onAppear { isVisible = true }
                .onDisappear { isVisible = false }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var ambientTimeline: some View {
        let interval = samplingInterval(
            sceneIsActive: scenePhase == .active,
            isVisible: isVisible,
            width: stripWidth,
            displayScale: displayScale
        )
        return TimelineView(.animation(minimumInterval: interval ?? 0.25, paused: interval == nil)) { _ in
            let progress = displayedProgress(samplingClock: interval != nil)
            let buffered = displayedBuffered(progress: progress)
            ambientTrack(progress: progress, buffered: buffered)
        }
        .frame(height: 2.5)
        .background { widthReader }
    }

    private var widthReader: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear { stripWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in stripWidth = width }
        }
    }

    private func ambientTrack(progress: Double, buffered: Double) -> some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let playedWidth = CGFloat(progress) * width
            let bufferedWidth = CGFloat(max(progress, buffered)) * width
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.20))
                Rectangle()
                    .fill(.white.opacity(0.38))
                    .frame(width: max(0, bufferedWidth - playedWidth))
                    .offset(x: playedWidth)
                Rectangle()
                    .fill(Color.biliAccent.opacity(0.90))
                    .frame(width: playedWidth)
                ForEach(cachedSponsorSegments) { seg in
                    ambientSponsorBand(seg, width: width)
                }
                PlayerSeekBarBufferingShimmer(
                    isActive: player.isBuffering,
                    cornerRadius: 1.25
                )
            }
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func ambientSponsorBand(_ seg: SeekBarSegment, width: CGFloat) -> some View {
        let start = min(max(seg.start, 0), 1) * width
        if seg.isPOI {
            Capsule()
                .fill(seg.color.opacity(0.85))
                .frame(width: 2)
                .offset(x: start - 1)
        } else {
            let end = min(max(seg.end, 0), 1) * width
            Capsule()
                .fill(seg.color.opacity(0.75))
                .frame(width: max(end - start, 1.5))
                .offset(x: start)
        }
    }

    private static let idleGestureDisplay = PlayerGestureDisplay()

    private func displayedProgress(samplingClock: Bool) -> Double {
        guard isOwner, player.duration.isFinite, player.duration > 0 else { return 0 }
        let position = player.seekStripDisplayPosition(
            gestureDisplay: Self.idleGestureDisplay,
            samplingClock: samplingClock
        )
        let raw = position / player.duration
        return raw.isFinite ? min(max(raw, 0), 1) : 0
    }

    private func displayedBuffered(progress: Double) -> Double {
        guard isOwner, player.duration.isFinite, player.duration > 0 else { return progress }
        let end = player.seekStripBufferedEnd ?? 0
        let raw = end / player.duration
        return raw.isFinite ? min(max(raw, 0), 1) : progress
    }

    private func samplingInterval(
        sceneIsActive: Bool,
        isVisible: Bool,
        width: CGFloat,
        displayScale: CGFloat
    ) -> TimeInterval? {
        guard sceneIsActive, isVisible, isOwner,
              player.mode.isSeekable, player.currentURL != nil,
              player.duration.isFinite, player.duration > 0,
              width.isFinite, width > 0, displayScale.isFinite, displayScale > 0 else { return nil }
        guard player.canSampleSeekStripClock,
              player.playbackRate.isFinite, player.playbackRate > 0 else { return nil }
        let pixels = Double(width * displayScale)
        let interval = player.duration / pixels / Double(player.playbackRate)
        return min(max(interval, 1.0 / 60), BufferedTimeUIProjection.defaultCadence)
    }
}

@MainActor
private enum SeekStripSponsorBuilder {
    struct CacheKey: Equatable {
        let usesOnlineVOD: Bool
        let enabled: Bool
        let showOnProgressBar: Bool
        let duration: TimeInterval
        let segmentIDs: [String]
    }

    static func cacheKey(for player: PlayerViewModel) -> CacheKey {
        let manager = SponsorBlockManager.shared
        let usesOnlineVOD = player.mode.usesOnlineVODServices
        guard usesOnlineVOD, manager.isEnabled, manager.showOnProgressBar, player.duration > 0 else {
            return CacheKey(
                usesOnlineVOD: usesOnlineVOD,
                enabled: manager.isEnabled,
                showOnProgressBar: manager.showOnProgressBar,
                duration: player.duration,
                segmentIDs: []
            )
        }
        return CacheKey(
            usesOnlineVOD: true,
            enabled: true,
            showOnProgressBar: true,
            duration: player.duration,
            segmentIDs: manager.segments.map(\.uuid)
        )
    }

    static func segments(for player: PlayerViewModel) -> [SeekBarSegment] {
        guard player.mode.usesOnlineVODServices, player.duration > 0 else { return [] }
        let manager = SponsorBlockManager.shared
        guard manager.isEnabled else { return [] }
        let sourceBands = manager.barSegments
        let sourcePOIs = manager.poiMarkers
        guard !sourceBands.isEmpty || !sourcePOIs.isEmpty else { return [] }
        let bands = sourceBands.map {
            SeekBarSegment(
                id: $0.uuid,
                start: $0.start / player.duration,
                end: $0.end / player.duration,
                color: $0.category.color,
                isPOI: false
            )
        }
        let pois = sourcePOIs.map {
            SeekBarSegment(
                id: $0.uuid,
                start: $0.start / player.duration,
                end: $0.start / player.duration,
                color: $0.category.color,
                isPOI: true
            )
        }
        return bands + pois
    }
}

private struct HighEnergyFetchTrigger: ViewModifier {
    private struct FetchIdentity: Equatable {
        let key: PlayerHighEnergyStore.ContentKey?
        let hasDuration: Bool
        let isOffline: Bool
        let enabled: Bool
    }

    let key: PlayerHighEnergyStore.ContentKey?
    let enabled: Bool
    let isScrubbing: Bool
    let player: PlayerViewModel

    private var fetchIdentity: FetchIdentity {
        FetchIdentity(
            key: key,
            hasDuration: player.duration.isFinite && player.duration > 0,
            isOffline: player.mode == .offline,
            enabled: enabled
        )
    }

    func body(content: Content) -> some View {
        content
            .task(id: fetchIdentity) {
                guard enabled, let key else { return }
                triggerFetch()
                while !Task.isCancelled {
                    guard PlayerHighEnergyStore.shared.canAcceptDanmakuFallback(
                        aid: key.aid,
                        cid: key.cid
                    ) else {
                        break
                    }
                    PlayerHighEnergyStore.shared.syncDanmakuFallback(
                        aid: key.aid,
                        cid: key.cid,
                        danmakuStore: player.danmakuStore,
                        duration: player.duration
                    )
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
            .onChange(of: isScrubbing) { _, scrubbing in
                if scrubbing, enabled {
                    triggerFetch()
                }
            }
    }

    private func triggerFetch() {
        guard enabled, let key else { return }
        PlayerHighEnergyStore.shared.loadIfNeeded(
            aid: key.aid,
            cid: key.cid,
            danmakuStore: player.danmakuStore,
            duration: player.duration,
            isOffline: player.mode == .offline
        )
    }
}

import SwiftUI
import UIKit

// MARK: - Pure Policy & Menu Structure Types

struct PlayerMoreSheetContext: Equatable, Sendable {
    var mode: PlayerMode
    var isPortraitFullscreen: Bool = false
    var canOpenDetails: Bool = false
    var canCreateGIF: Bool = false
    var hasAvailableQualities: Bool = false
    var hasVideoChapters: Bool = false
    var showsAnimeOptions: Bool = false
    var hasDanmakuSettings: Bool = false
    var hasSponsorBlock: Bool = false
    var isVideoEnhancementAllowed: Bool = false
    var isVideoEnhancementEligible: Bool = false
    var hasVideoEnhancementPresentation: Bool = true
    var isEqualizerAllowed: Bool = false
    var hasEqualizerPresentation: Bool = true
    var hasDownload: Bool = false
    var hasHideVideo: Bool = false
    var hasBlockOwner: Bool = false
    var hasReport: Bool = false
}

enum PlayerMorePortraitShortcut: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case switchToStandardView
    case detailsAndEpisodes
    case pureView

    var id: String { rawValue }
}

enum PlayerMoreTopAction: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case castToTV
    case download
    case createGIF

    var id: String { rawValue }
}

enum PlayerMorePlaybackItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case playbackSpeed
    case resolution
    case subtitles
    case chapters
    case displayAndAudio
    case danmakuSettings
    case sponsorBlock
    case sleepTimer

    var id: String { rawValue }
}

enum PlayerMoreDisplayAudioFeature: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case aspectMode
    case videoEnhancement
    case equalizer
    case dynamicVideoHaptics

    var id: String { rawValue }
}

enum PlayerMoreFeedbackItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case hideVideo
    case blockOwner
    case report

    var id: String { rawValue }
}

enum PlayerMoreSheetPolicy {
    static let playbackRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    static func portraitShortcuts(for context: PlayerMoreSheetContext) -> [PlayerMorePortraitShortcut] {
        guard context.isPortraitFullscreen else { return [] }
        var items: [PlayerMorePortraitShortcut] = [.switchToStandardView]
        if context.canOpenDetails {
            items.append(.detailsAndEpisodes)
        }
        items.append(.pureView)
        return items
    }

    static func topActions(for context: PlayerMoreSheetContext) -> [PlayerMoreTopAction] {
        var actions: [PlayerMoreTopAction] = []
        if context.mode != .offline {
            actions.append(.castToTV)
        }
        if context.hasDownload {
            actions.append(.download)
        }
        if context.canCreateGIF {
            actions.append(.createGIF)
        }
        return actions
    }

    static func playbackItems(for context: PlayerMoreSheetContext) -> [PlayerMorePlaybackItem] {
        var items: [PlayerMorePlaybackItem] = []
        if context.mode.supportsPlaybackRate {
            items.append(.playbackSpeed)
        }
        if context.isPortraitFullscreen,
           context.mode.usesOnlineVODServices,
           context.hasAvailableQualities {
            items.append(.resolution)
        }
        if context.mode != .live {
            items.append(.subtitles)
        }
        if context.hasVideoChapters {
            items.append(.chapters)
        }
        items.append(.displayAndAudio)
        if context.hasDanmakuSettings {
            items.append(.danmakuSettings)
        }
        if context.hasSponsorBlock {
            items.append(.sponsorBlock)
        }
        items.append(.sleepTimer)
        return items
    }

    static func displayAudioFeatures(for context: PlayerMoreSheetContext) -> [PlayerMoreDisplayAudioFeature] {
        var features: [PlayerMoreDisplayAudioFeature] = [.aspectMode]
        if context.isVideoEnhancementAllowed,
           context.isVideoEnhancementEligible,
           context.hasVideoEnhancementPresentation {
            features.append(.videoEnhancement)
        }
        if context.isEqualizerAllowed, context.hasEqualizerPresentation {
            features.append(.equalizer)
        }
        if context.mode != .live {
            features.append(.dynamicVideoHaptics)
        }
        return features
    }

    static func feedbackItems(for context: PlayerMoreSheetContext) -> [PlayerMoreFeedbackItem] {
        var items: [PlayerMoreFeedbackItem] = []
        if context.hasHideVideo {
            items.append(.hideVideo)
        }
        if context.hasBlockOwner {
            items.append(.blockOwner)
        }
        if context.hasReport {
            items.append(.report)
        }
        return items
    }

    static func sleepTimerOptions(for mode: PlayerMode) -> [PlayerSleepTimerOption] {
        PlayerSleepTimerOption.options(allowsEndOfVideo: mode != .live)
    }

    static func nextScaleMode(after current: VideoScaleMode) -> VideoScaleMode {
        let all = VideoScaleMode.allCases
        guard let index = all.firstIndex(of: current), !all.isEmpty else {
            return .fit
        }
        return all[(index + 1) % all.count]
    }

    static func shouldHoldControls(hasActiveOwnedSubSheet: Bool) -> Bool {
        hasActiveOwnedSubSheet
    }
}

// MARK: - Shared Presentation Models

struct PlayerMorePortraitConfig {
    let canOpenDetails: Bool
    let onSwitchToStandardView: () -> Void
    let onOpenDetails: (() -> Void)?
}

struct PlayerMoreGIFCreatorRequest: Identifiable {
    let id = UUID()
    let source: VideoGIFSource
    let initialTime: TimeInterval
    let totalDuration: TimeInterval
    let initialPreviewImage: UIImage?

    @MainActor
    static func capture(from player: PlayerViewModel) -> PlayerMoreGIFCreatorRequest? {
        guard let source = VideoGIFSource.fromCurrentPlayer(player) else { return nil }
        let currentTime = player.displayTime.isFinite ? max(0, player.displayTime) : 0
        let duration = player.duration.isFinite ? max(0, player.duration) : 0
        let preview = player.backend.currentAmbientSampleImage(
            targetSize: CGSize(width: 640, height: 360)
        )
        return PlayerMoreGIFCreatorRequest(
            source: source,
            initialTime: currentTime,
            totalDuration: duration,
            initialPreviewImage: preview
        )
    }
}

struct PlayerVideoEnhancementScope: Equatable {
    let screenLease: PlayerOwnerLease
    let receipt: PlayerPresentationReceipt?
    let hostIdentity: UUID?
    let surfaceLease: PlayerSurfaceLease?
    let source: DecoderRecoveryAdmission.Source?
    let loadGeneration: Int
    let backend: ObjectIdentifier
    let backendGeneration: UInt64
    let access: ExperimentalAccessReceipt
}

struct PlayerVideoEnhancementPresentation: Identifiable {
    let id = UUID()
    let scope: PlayerVideoEnhancementScope
}

// MARK: - Reusable Quick Subtitle Menu Items

struct PlayerSubtitleQuickMenuItems: View {
    let player: PlayerViewModel
    var actionAdmission: () -> Bool = { true }
    let onOpenSubtitleSettings: () -> Void

    var body: some View {
        Button {
            guard actionAdmission() else { return }
            player.turnOffAllSubtitles()
        } label: {
            HStack {
                Text("Off")
                if !player.hasAnyActiveSubtitle {
                    Image(systemName: "checkmark")
                }
            }
        }

        if !player.availableSubtitles.isEmpty {
            Section("Bilibili Cloud Subtitles") {
                ForEach(Array(player.availableSubtitles.enumerated()), id: \.offset) { _, item in
                    Button {
                        guard actionAdmission() else { return }
                        Task { await player.selectSubtitle(item) }
                    } label: {
                        HStack {
                            Text(item.menuDisplayTitle)
                            if let lan = item.lan,
                               lan == player.activeSubtitleLan || lan == player.secondarySubtitleLan {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if player.availableSubtitles.count >= 2 {
                    secondarySubtitleMenu
                }
            }
        }

        if !player.importedSubtitleTracks.isEmpty {
            Section("Local Subtitle File (.srt / .vtt)") {
                ForEach(player.importedSubtitleTracks) { track in
                    Button {
                        guard actionAdmission() else { return }
                        Task { await player.selectPrimarySubtitleTrack(id: track.id) }
                    } label: {
                        HStack {
                            Text(track.displayName)
                            if track.id == player.activeSubtitleLan || track.id == player.secondarySubtitleLan {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        }

        if ((player.activeSubtitleLan != nil || player.isAutoTranslationEnabled) && player.supportsAutoSubtitleTranslation)
            || player.supportsSystemSpeechSubtitles {
            Divider()
        }

        if (player.activeSubtitleLan != nil || player.isAutoTranslationEnabled),
           player.supportsAutoSubtitleTranslation {
            Button {
                guard actionAdmission() else { return }
                player.setAutoSubtitleTranslationEnabled(!player.isAutoTranslationEnabled)
            } label: {
                HStack {
                    Label {
                        Text("Offline Translation")
                            + Text(verbatim: " (\(player.subtitleTranslationTargetLanguage.shortLabel))")
                    } icon: {
                        Image(systemName: "translate")
                    }
                    if player.isAutoTranslationEnabled {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }

        if player.supportsSystemSpeechSubtitles {
            Button {
                guard actionAdmission() else { return }
                player.setSystemSpeechSubtitlesEnabled(!player.isSpeechSubtitleEnabled)
            } label: {
                HStack {
                    Label("Live Speech", systemImage: "waveform")
                    if player.isSpeechSubtitleEnabled {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }

        Divider()
        Button {
            guard actionAdmission() else { return }
            onOpenSubtitleSettings()
        } label: {
            Label("Subtitle Settings & Bilingual…", systemImage: "slider.horizontal.3")
        }
    }

    private var secondarySubtitleMenu: some View {
        Menu {
            Button {
                guard actionAdmission() else { return }
                Task { await player.selectSecondarySubtitleTrack(id: nil) }
            } label: {
                HStack {
                    Text("Off")
                    if player.secondarySubtitleLan == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }
            ForEach(Array(player.availableSubtitles.enumerated()), id: \.offset) { _, item in
                if let lan = item.lan, lan != player.activeSubtitleLan {
                    Button {
                        guard actionAdmission() else { return }
                        Task { await player.selectSecondarySubtitleTrack(id: lan) }
                    } label: {
                        HStack {
                            Text(item.menuDisplayTitle)
                            if lan == player.secondarySubtitleLan {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Secondary Subtitle (Bilingual)", systemImage: "captions.bubble")
        }
    }
}

// MARK: - Native Compact UIMenu Content

struct PlayerMoreMenuActions {
    var onSwitchToStandardView: (() -> Void)?
    var onOpenDetails: (() -> Void)?
    var onCast: (() -> Void)?
    var onDownload: (() -> Void)?
    var onCreateGIF: (() -> Void)?
    var onOpenSubtitleSettings: () -> Void
    var onOpenVideoEnhancement: () -> Void
    var onSelectEqualizerPreset: (String?) -> Void
    var onOpenEqualizer: () -> Void
    var onOpenDanmakuSettings: (() -> Void)?
    var onOpenSponsorBlock: (() -> Void)?
    var onHideVideo: (() -> Void)?
    var onBlockOwner: (() -> Void)?
    var onReport: (() -> Void)?
}

struct PlayerMoreMenuContent: View {
    let player: PlayerViewModel
    let policyContext: PlayerMoreSheetContext
    let actionAdmission: () -> Bool
    let actions: PlayerMoreMenuActions

    private var castingController: PlayerCastingController { PlayerCastingController.shared }

    var body: some View {
        let portraitShortcuts = PlayerMoreSheetPolicy.portraitShortcuts(for: policyContext)
        let topActions = PlayerMoreSheetPolicy.topActions(for: policyContext)
        let playbackItems = PlayerMoreSheetPolicy.playbackItems(for: policyContext)
        let feedbackItems = PlayerMoreSheetPolicy.feedbackItems(for: policyContext)

        if !portraitShortcuts.isEmpty {
            Section {
                ForEach(portraitShortcuts) { shortcut in
                    portraitShortcutItem(shortcut)
                }
            }
        }

        if topActions.count >= 2 {
            ControlGroup {
                ForEach(topActions) { action in
                    topActionItem(action)
                }
            }
        } else if let single = topActions.first {
            Section {
                topActionItem(single)
            }
        }

        Section {
            ForEach(playbackItems) { item in
                playbackMenuItem(item)
            }
        }

        Section {
            playbackInfoToggleButton
            if feedbackItems.count == 1, let single = feedbackItems.first {
                feedbackButton(single)
            } else if feedbackItems.count > 1 {
                Menu {
                    ForEach(feedbackItems) { item in
                        feedbackButton(item)
                    }
                } label: {
                    Label("Feedback & Filter", systemImage: "hand.raised")
                }
            }
        }
    }

    // MARK: - Portrait Shortcuts

    @ViewBuilder
    private func portraitShortcutItem(_ shortcut: PlayerMorePortraitShortcut) -> some View {
        switch shortcut {
        case .switchToStandardView:
            Button {
                guard actionAdmission() else { return }
                actions.onSwitchToStandardView?()
            } label: {
                Label("Standard View", systemImage: "rectangle.compress.vertical")
            }

        case .detailsAndEpisodes:
            Button {
                guard actionAdmission() else { return }
                actions.onOpenDetails?()
            } label: {
                Label("Details & Episodes", systemImage: "list.bullet.below.rectangle")
            }

        case .pureView:
            Button {
                guard actionAdmission() else { return }
                player.portraitPureViewEnabled.toggle()
            } label: {
                HStack {
                    Label("Pure View", systemImage: player.portraitPureViewEnabled ? "eye.slash.fill" : "eye.slash")
                    if player.portraitPureViewEnabled {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    // MARK: - Top ControlGroup Actions

    @ViewBuilder
    private func topActionItem(_ action: PlayerMoreTopAction) -> some View {
        switch action {
        case .castToTV:
            Button {
                guard actionAdmission() else { return }
                actions.onCast?()
            } label: {
                Label(
                    castingController.isActiveCasting ? "Casting" : "Cast",
                    systemImage: castingController.isActiveCasting ? "tv.fill" : "airplayvideo"
                )
            }

        case .download:
            Button {
                guard actionAdmission() else { return }
                actions.onDownload?()
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }

        case .createGIF:
            Button {
                guard actionAdmission() else { return }
                actions.onCreateGIF?()
            } label: {
                Label("Create GIF", systemImage: "photo.badge.plus")
            }
        }
    }

    // MARK: - Core Playback Items

    @ViewBuilder
    private func playbackMenuItem(_ item: PlayerMorePlaybackItem) -> some View {
        switch item {
        case .playbackSpeed:
            speedSubmenu

        case .resolution:
            resolutionSubmenu

        case .subtitles:
            Menu {
                PlayerSubtitleQuickMenuItems(
                    player: player,
                    actionAdmission: actionAdmission,
                    onOpenSubtitleSettings: actions.onOpenSubtitleSettings
                )
            } label: {
                Label {
                    if let summary = player.activeSubtitleSummaryLabel {
                        Text("Subtitles") + Text(verbatim: " (\(summary))")
                    } else {
                        Text("Subtitles")
                    }
                } icon: {
                    Image(systemName: player.hasAnyActiveSubtitle ? "captions.bubble.fill" : "captions.bubble")
                }
            }

        case .chapters:
            chaptersSubmenu

        case .displayAndAudio:
            displayAndAudioSubmenu

        case .danmakuSettings:
            Button {
                guard actionAdmission() else { return }
                actions.onOpenDanmakuSettings?()
            } label: {
                Label("Danmaku Settings…", systemImage: "slider.horizontal.3")
            }

        case .sponsorBlock:
            Button {
                guard actionAdmission() else { return }
                actions.onOpenSponsorBlock?()
            } label: {
                Label("SponsorBlock…", systemImage: "shield.lefthalf.filled")
            }

        case .sleepTimer:
            sleepTimerSubmenu
        }
    }

    private var speedSubmenu: some View {
        let rateText = "\(String(format: "%.2g", Double(player.playbackRate)))x"
        return Menu {
            ForEach(PlayerMoreSheetPolicy.playbackRates, id: \.self) { rate in
                let isSelected = abs(Double(player.playbackRate) - rate) < 0.01
                Button {
                    guard actionAdmission() else { return }
                    player.setRate(Float(rate), flushPipeline: true)
                } label: {
                    HStack {
                        Text(verbatim: "\(String(format: "%.2g", rate))x")
                        if isSelected {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label {
                Text("Speed") + Text(verbatim: " (\(rateText))")
            } icon: {
                Image(systemName: "speedometer")
            }
        }
    }

    private var resolutionSubmenu: some View {
        let currentLabel = PlayerViewModel.qualityMap[player.currentQuality] ?? "\(player.currentQuality)"
        return Menu {
            ForEach(player.availableQualities, id: \.id) { quality in
                Button {
                    guard actionAdmission() else { return }
                    Task { await player.switchQuality(quality.id) }
                } label: {
                    HStack {
                        Text(quality.desc)
                        if quality.id == player.currentQuality {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label {
                Text("Resolution") + Text(verbatim: " (\(currentLabel))")
            } icon: {
                Image(systemName: "rectangle.on.rectangle")
            }
        }
    }

    private var chaptersSubmenu: some View {
        let chapters = player.videoChapters
        let activeID = VideoChapter.activeChapter(at: player.displayTime, in: chapters)?.id
        return Menu {
            ForEach(chapters) { chapter in
                Button {
                    guard actionAdmission() else { return }
                    player.seek(to: chapter.from)
                    if !player.isPlaying {
                        player.play()
                    }
                } label: {
                    HStack {
                        Text(verbatim: "\(FormatUtils.duration(Int(chapter.from)))  \(chapter.title)")
                        if chapter.id == activeID {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label {
                Text("Chapters") + Text(verbatim: " (\(chapters.count))")
            } icon: {
                Image(systemName: "list.bullet.indent")
            }
        }
    }

    @ViewBuilder
    private var displayAndAudioSubmenu: some View {
        let features = PlayerMoreSheetPolicy.displayAudioFeatures(for: policyContext)
        if features == [.aspectMode] {
            aspectModeSubmenu
        } else {
            Menu {
                Section("Aspect Mode") {
                    ForEach(VideoScaleMode.allCases) { mode in
                        Button {
                            guard actionAdmission() else { return }
                            player.scaleMode = mode
                        } label: {
                            HStack {
                                Text(mode.label)
                                if mode == player.scaleMode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if features.contains(.videoEnhancement) {
                    videoEnhancementMenuSection
                }

                if features.contains(.equalizer) {
                    equalizerMenuSection
                }

                if features.contains(.dynamicVideoHaptics) {
                    Section {
                        dynamicHapticsButton
                    }
                }
            } label: {
                Label("Display & Audio", systemImage: "sparkles.tv")
            }
        }
    }

    private var aspectModeSubmenu: some View {
        Menu {
            ForEach(VideoScaleMode.allCases) { mode in
                Button {
                    guard actionAdmission() else { return }
                    player.scaleMode = mode
                } label: {
                    HStack {
                        Text(mode.label)
                        if mode == player.scaleMode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label("Aspect Mode", systemImage: "aspectratio")
        }
    }

    @ViewBuilder
    private var videoEnhancementMenuSection: some View {
        let unavailable = player.videoEnhancementUnavailableDisplayReason != nil
        Section("Video Enhancement") {
            Button {
                guard actionAdmission(), !unavailable else { return }
                let next: VideoSuperResolutionMode = player.videoSuperResolutionMode == .metalFXSpatial ? .off : .metalFXSpatial
                player.setVideoSuperResolutionMode(next)
            } label: {
                HStack {
                    Label("MetalFX Spatial", systemImage: "wand.and.stars")
                    if player.videoSuperResolutionMode == .metalFXSpatial {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .disabled(unavailable)

            Button {
                guard actionAdmission(), !unavailable else { return }
                player.setVideoFrameInterpolationEnabled(!player.videoFrameInterpolationEnabled)
            } label: {
                HStack {
                    Label("Frame Interpolation", systemImage: "film.stack")
                    if player.videoFrameInterpolationEnabled {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .disabled(unavailable)

            Button {
                guard actionAdmission(), !unavailable else { return }
                actions.onOpenVideoEnhancement()
            } label: {
                Label("Video Enhancement Settings…", systemImage: "slider.horizontal.3")
            }
            .disabled(unavailable)
        }
    }

    private var equalizerMenuSection: some View {
        let eq = player.equalizerConfiguration
        return Section("Equalizer") {
            Button {
                guard actionAdmission() else { return }
                actions.onSelectEqualizerPreset(nil)
            } label: {
                HStack {
                    Text("Off")
                    if !eq.enabled {
                        Image(systemName: "checkmark")
                    }
                }
            }

            ForEach(PlayerEqualizerConfiguration.presets) { preset in
                Button {
                    guard actionAdmission() else { return }
                    actions.onSelectEqualizerPreset(preset.id)
                } label: {
                    HStack {
                        Text(PlayerEqualizerDisplay.presetLabel(preset.id))
                        if eq.enabled && eq.presetID == preset.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }

            Button {
                guard actionAdmission() else { return }
                actions.onOpenEqualizer()
            } label: {
                Label("Custom Equalizer…", systemImage: "slider.vertical.3")
            }
        }
    }

    private var dynamicHapticsButton: some View {
        let isOn = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
        return Button {
            guard actionAdmission() else { return }
            let nextValue = !PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
            PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = nextValue
            PlayerHapticsManager.shared.dynamicVideoHapticsEnabled = nextValue
            PlayerHapticsManager.shared.syncPlaybackState(player: player)
        } label: {
            HStack {
                Label("Dynamic Video Haptics", systemImage: "waveform.path")
                if isOn {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var sleepTimerSubmenu: some View {
        Menu {
            ForEach(PlayerMoreSheetPolicy.sleepTimerOptions(for: player.mode)) { option in
                Button {
                    guard actionAdmission() else { return }
                    player.setSleepTimer(option)
                } label: {
                    HStack {
                        Text(option.label)
                        if option == player.sleepTimerOption {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label {
                if let badge = player.sleepTimerMenuBadge {
                    Text("Sleep Timer") + Text(verbatim: " (\(badge))")
                } else {
                    Text("Sleep Timer")
                }
            } icon: {
                Image(systemName: player.sleepTimerOption == .off ? "moon.zzz" : "moon.zzz.fill")
            }
        }
    }

    // MARK: - Diagnostics & Feedback

    private var playbackInfoToggleButton: some View {
        Button {
            guard actionAdmission() else { return }
            player.showStats.toggle()
        } label: {
            HStack {
                Label("Playback Info", systemImage: "info.circle")
                if player.showStats {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    @ViewBuilder
    private func feedbackButton(_ item: PlayerMoreFeedbackItem) -> some View {
        switch item {
        case .hideVideo:
            Button {
                guard actionAdmission() else { return }
                actions.onHideVideo?()
            } label: {
                Label("Locally Hide Video", systemImage: "eye.slash")
            }

        case .blockOwner:
            Button {
                guard actionAdmission() else { return }
                actions.onBlockOwner?()
            } label: {
                Label("Locally Block UP", systemImage: "person.slash")
            }

        case .report:
            Button(role: .destructive) {
                guard actionAdmission() else { return }
                actions.onReport?()
            } label: {
                Label("Report", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

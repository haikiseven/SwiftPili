import SwiftUI
import UIKit

// MARK: - Pure Policy & Follow-Up Types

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

enum PlayerMoreQuickTile: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case createGIF
    case castToTV
    case subtitles
    case sleepTimer
    case aspectMode
    case dynamicVideoHaptics
    case videoEnhancement
    case equalizer

    var id: String { rawValue }
}

enum PlayerMorePreferenceItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case playbackSpeed
    case resolution
    case chapters
    case danmakuSettings
    case sponsorBlock
    case skipIntroOutro
    case resumeLastPosition
    case loadingDisplayMode

    var id: String { rawValue }
}

enum PlayerMoreManagementItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case playbackInfo
    case download
    case hideVideo
    case blockOwner
    case report

    var id: String { rawValue }
}

enum PlayerMoreFollowUpAction: String, Equatable, Hashable, Sendable {
    case switchToStandardView
    case detailsAndEpisodes
    case createGIF
    case castToTV
    case subtitles
    case videoEnhancement
    case equalizer
    case chapters
    case danmakuSettings
    case sponsorBlock
    case download
    case hideVideo
    case blockOwner
    case report

    var preservesControlsHoldDuringHandoff: Bool {
        switch self {
        case .createGIF,
             .subtitles,
             .videoEnhancement,
             .equalizer,
             .chapters,
             .danmakuSettings:
            true
        case .switchToStandardView,
             .detailsAndEpisodes,
             .castToTV,
             .sponsorBlock,
             .download,
             .hideVideo,
             .blockOwner,
             .report:
            false
        }
    }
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

    static func quickTiles(for context: PlayerMoreSheetContext) -> [PlayerMoreQuickTile] {
        var tiles: [PlayerMoreQuickTile] = []
        if context.canCreateGIF {
            tiles.append(.createGIF)
        }
        if context.mode != .offline {
            tiles.append(.castToTV)
        }
        tiles.append(.subtitles)
        tiles.append(.sleepTimer)
        tiles.append(.aspectMode)
        if context.mode != .live {
            tiles.append(.dynamicVideoHaptics)
        }
        if context.isVideoEnhancementAllowed,
           context.isVideoEnhancementEligible,
           context.hasVideoEnhancementPresentation {
            tiles.append(.videoEnhancement)
        }
        if context.isEqualizerAllowed, context.hasEqualizerPresentation {
            tiles.append(.equalizer)
        }
        return tiles
    }

    static func preferenceItems(for context: PlayerMoreSheetContext) -> [PlayerMorePreferenceItem] {
        var items: [PlayerMorePreferenceItem] = []
        if context.mode.supportsPlaybackRate {
            items.append(.playbackSpeed)
        }
        if context.isPortraitFullscreen,
           context.mode.usesOnlineVODServices,
           context.hasAvailableQualities {
            items.append(.resolution)
        }
        if context.hasVideoChapters {
            items.append(.chapters)
        }
        if context.hasDanmakuSettings {
            items.append(.danmakuSettings)
        }
        if context.hasSponsorBlock {
            items.append(.sponsorBlock)
        }
        if context.showsAnimeOptions {
            items.append(.skipIntroOutro)
        }
        if context.mode.usesOnlineVODServices || context.mode == .offline {
            items.append(.resumeLastPosition)
        }
        items.append(.loadingDisplayMode)
        return items
    }

    static func managementItems(for context: PlayerMoreSheetContext) -> [PlayerMoreManagementItem] {
        var items: [PlayerMoreManagementItem] = [.playbackInfo]
        if context.hasDownload {
            items.append(.download)
        }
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

    static func shouldExecuteFollowUp(
        _ pending: PlayerMoreFollowUpAction?,
        isAdmitted: Bool
    ) -> PlayerMoreFollowUpAction? {
        guard isAdmitted else { return nil }
        return pending
    }

    static func shouldDismissForInvalidation(isPresented: Bool, isAdmitted: Bool) -> Bool {
        isPresented && !isAdmitted
    }

    static func shouldHoldControls(
        isMorePresented: Bool,
        hasActiveOwnedSubSheet: Bool
    ) -> Bool {
        isMorePresented || hasActiveOwnedSubSheet
    }

    static func shouldReleaseHoldOnMoreDismiss(
        pendingFollowUp: PlayerMoreFollowUpAction?,
        hasActiveOwnedSubSheet: Bool
    ) -> Bool {
        if hasActiveOwnedSubSheet {
            return false
        }
        if let pendingFollowUp, pendingFollowUp.preservesControlsHoldDuringHandoff {
            return false
        }
        return true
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

// MARK: - Unified Half-Sheet Control Panel

struct PlayerMoreSheetView: View {
    let player: PlayerViewModel
    let policyContext: PlayerMoreSheetContext
    let actionAdmission: () -> Bool
    let onRequestFollowUp: (PlayerMoreFollowUpAction) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var resumeOn = PlayerPlaybackPreferences.resumePlayback
    @State private var skipOn = PlayerPlaybackPreferences.animeSkipIntroOutro
    @State private var dynamicVideoHapticsOn = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage(PlayerPlaybackPreferences.speedCapsulePersistenceKey) private var speedCapsulePersistenceRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

    private var castingController: PlayerCastingController { PlayerCastingController.shared }

    private var isDynamicVideoHapticsEnabled: Bool {
        _ = dynamicVideoHapticsOn
        return PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
    }

    private var activeLoadingDisplayMode: PlayerLoadingDisplayMode {
        _ = loadingDisplayModeRaw
        _ = legacyShowNetworkSpeed
        return PlayerPlaybackPreferences.loadingDisplayMode
    }

    private var activeSpeedCapsulePersistence: PlayerSpeedCapsulePersistence {
        _ = speedCapsulePersistenceRaw
        return PlayerPlaybackPreferences.speedCapsulePersistence
    }

    var body: some View {
        NavigationStack {
            sheetContent
                .navigationTitle("More Options")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { onClose() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .accentContentBoundary()
        .onAppear {
            resumeOn = PlayerPlaybackPreferences.resumePlayback
            skipOn = PlayerPlaybackPreferences.animeSkipIntroOutro
            dynamicVideoHapticsOn = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
        }
    }

    private var sheetContent: some View {
        let portraitShortcuts = PlayerMoreSheetPolicy.portraitShortcuts(for: policyContext)
        let quickTiles = PlayerMoreSheetPolicy.quickTiles(for: policyContext)
        let preferenceItems = PlayerMoreSheetPolicy.preferenceItems(for: policyContext)
        let managementItems = PlayerMoreSheetPolicy.managementItems(for: policyContext)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !portraitShortcuts.isEmpty {
                    portraitShortcutRow(portraitShortcuts)
                }

                if !quickTiles.isEmpty {
                    quickActionsSection(quickTiles)
                }

                if !preferenceItems.isEmpty {
                    preferencesSection(preferenceItems)
                }

                if !managementItems.isEmpty {
                    managementSection(managementItems)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Portrait Top Shortcut Capsules

    private func portraitShortcutRow(_ shortcuts: [PlayerMorePortraitShortcut]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(shortcuts) { shortcut in
                    portraitShortcutCapsule(shortcut)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func portraitShortcutCapsule(_ shortcut: PlayerMorePortraitShortcut) -> some View {
        switch shortcut {
        case .switchToStandardView:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.switchToStandardView)
            } label: {
                portraitCapsuleLabel(
                    title: "Switch to Standard View",
                    systemImage: "rectangle.topthird.inset.filled",
                    isActive: false
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.portrait.switchToStandardView")

        case .detailsAndEpisodes:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.detailsAndEpisodes)
            } label: {
                portraitCapsuleLabel(
                    title: "Details & Episodes",
                    systemImage: "info.bubble",
                    isActive: false
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.portrait.detailsAndEpisodes")

        case .pureView:
            let isOn = player.portraitPureViewEnabled
            Button {
                guard actionAdmission() else { return }
                let nextValue = !player.portraitPureViewEnabled
                player.portraitPureViewEnabled = nextValue
                if nextValue {
                    onClose()
                }
            } label: {
                portraitCapsuleLabel(
                    title: "Pure View",
                    systemImage: isOn ? "eye.slash.fill" : "eye",
                    isActive: isOn
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.portrait.pureView")
        }
    }

    private func portraitCapsuleLabel(
        title: LocalizedStringKey,
        systemImage: String,
        isActive: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isActive ? Color.biliAccent : .primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(portraitCapsuleBackground(isActive: isActive))
    }

    private func portraitCapsuleBackground(isActive: Bool) -> some View {
        Capsule()
            .fill(isActive ? Color.biliAccent.opacity(0.14) : AppFill.card)
            .overlay {
                Capsule()
                    .strokeBorder(
                        AppStroke.chipBorder(
                            isSelected: isActive,
                            tint: Color.biliAccent,
                            colorScheme: colorScheme
                        ),
                        lineWidth: AppStroke.hairlineWidth
                    )
            }
    }

    // MARK: - Section 1: 4-Column Quick Action Grid

    private func quickActionsSection(_ tiles: [PlayerMoreQuickTile]) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
            count: 4
        )
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Quick Actions")
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(tiles) { tile in
                    quickTileView(tile)
                }
            }
        }
    }

    @ViewBuilder
    private func quickTileView(_ tile: PlayerMoreQuickTile) -> some View {
        switch tile {
        case .createGIF:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.createGIF)
            } label: {
                quickTileCard(
                    title: "Create GIF",
                    systemImage: "photo.badge.plus",
                    status: "GIF",
                    isActive: false
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.createGIF")

        case .castToTV:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.castToTV)
            } label: {
                quickTileCard(
                    title: "Cast to TV",
                    systemImage: castingController.isActiveCasting ? "tv.fill" : "airplayvideo",
                    status: castStatusText,
                    isActive: castingController.isActiveCasting
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.castToTV")

        case .subtitles:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.subtitles)
            } label: {
                quickTileCard(
                    title: "Subtitles",
                    systemImage: player.hasAnyActiveSubtitle ? "captions.bubble.fill" : "captions.bubble",
                    status: player.activeSubtitleSummaryLabel ?? String(localized: "Off"),
                    isActive: player.hasAnyActiveSubtitle
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.subtitles")

        case .sleepTimer:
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
                quickTileCard(
                    title: "Sleep Timer",
                    systemImage: player.sleepTimerOption == .off ? "moon.zzz" : "moon.zzz.fill",
                    status: player.sleepTimerMenuBadge ?? String(localized: "Off"),
                    isActive: player.sleepTimerOption != .off
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.sleepTimer")

        case .aspectMode:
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
                quickTileCard(
                    title: "Aspect Mode",
                    systemImage: "aspectratio",
                    status: player.scaleMode.label,
                    isActive: player.scaleMode != .fit
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.aspectMode")

        case .dynamicVideoHaptics:
            let isOn = isDynamicVideoHapticsEnabled
            Button {
                guard actionAdmission() else { return }
                let nextValue = !PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
                dynamicVideoHapticsOn = nextValue
                PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = nextValue
                PlayerHapticsManager.shared.dynamicVideoHapticsEnabled = nextValue
                PlayerHapticsManager.shared.syncPlaybackState(player: player)
            } label: {
                quickTileCard(
                    title: "Dynamic Video Haptics",
                    systemImage: "waveform.path",
                    status: isOn ? String(localized: "On") : String(localized: "Off"),
                    isActive: isOn
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.dynamicVideoHaptics")

        case .videoEnhancement:
            let unavailable = player.videoEnhancementUnavailableDisplayReason != nil
            Button {
                guard actionAdmission(), !unavailable else { return }
                onRequestFollowUp(.videoEnhancement)
            } label: {
                quickTileCard(
                    title: "Video Enhancement",
                    systemImage: "sparkles.tv",
                    status: enhancementStatusText,
                    isActive: player.videoEnhancementControlStatus.isActive
                )
            }
            .buttonStyle(.plain)
            .disabled(unavailable)
            .opacity(unavailable ? 0.52 : 1.0)
            .accessibilityIdentifier("player.moreSheet.tile.videoEnhancement")

        case .equalizer:
            Button {
                guard actionAdmission() else { return }
                onRequestFollowUp(.equalizer)
            } label: {
                quickTileCard(
                    title: "Equalizer",
                    systemImage: "slider.vertical.3",
                    status: PlayerEqualizerDisplay.summary(for: player.equalizerConfiguration),
                    isActive: player.equalizerConfiguration.enabled
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.moreSheet.tile.equalizer")
        }
    }

    private func quickTileCard(
        title: LocalizedStringKey,
        systemImage: String,
        status: String,
        isActive: Bool
    ) -> some View {
        VStack(spacing: 6) {
            quickTileIcon(systemImage: systemImage, isActive: isActive)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.85)
            Text(verbatim: status)
                .font(.caption2)
                .foregroundStyle(isActive ? Color.biliAccent : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, minHeight: 84)
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .background(quickTileBackground(isActive: isActive))
    }

    private func quickTileIcon(systemImage: String, isActive: Bool) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(isActive ? Color.biliAccent : .primary)
            .frame(width: 34, height: 34)
            .background(
                Circle().fill(isActive ? Color.biliAccent.opacity(0.16) : AppFill.inset)
            )
    }

    private func quickTileBackground(isActive: Bool) -> some View {
        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
            .fill(isActive ? Color.biliAccent.opacity(0.10) : AppFill.card)
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                    .strokeBorder(
                        AppStroke.chipBorder(
                            isSelected: isActive,
                            tint: Color.biliAccent,
                            colorScheme: colorScheme
                        ),
                        lineWidth: AppStroke.hairlineWidth
                    )
            }
    }

    private var castStatusText: String {
        switch castingController.state {
        case .castingAirPlay(let routeName):
            routeName
        case .castingDLNA(let device):
            device.friendlyName
        case .connecting(let deviceName):
            deviceName
        case .idle, .failed:
            String(localized: "Off")
        }
    }

    private var enhancementStatusText: String {
        if player.videoEnhancementUnavailableDisplayReason != nil {
            return String(localized: "Unavailable")
        }
        if player.videoSuperResolutionMode == .off, !player.videoFrameInterpolationEnabled {
            return String(localized: "Off")
        }
        if player.videoEnhancementControlStatus.bypassReason != nil {
            return String(localized: "Paused")
        }
        var parts: [String] = []
        if player.videoSuperResolutionMode != .off {
            parts.append(player.videoSuperResolutionMode.menuLabel)
        }
        if player.videoFrameInterpolationEnabled {
            if let fps = player.videoInterpolationRate.targetFPS {
                parts.append("\(fps)fps")
            } else {
                parts.append(String(localized: "FRC"))
            }
        }
        return parts.isEmpty ? String(localized: "On") : parts.joined(separator: " / ")
    }

    // MARK: - Section 2: Playback & Danmaku Preferences

    private func preferencesSection(_ items: [PlayerMorePreferenceItem]) -> some View {
        let showsSpeed = items.contains(.playbackSpeed)
        let showsResolution = items.contains(.resolution)
        let rowItems = items.filter { $0 != .playbackSpeed && $0 != .resolution }

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Playback & Danmaku")

            if showsSpeed || showsResolution {
                VStack(alignment: .leading, spacing: 12) {
                    if showsSpeed {
                        speedStripControl
                    }
                    if showsSpeed && showsResolution {
                        Divider()
                    }
                    if showsResolution {
                        resolutionStripControl
                    }
                }
                .padding(14)
                .background(sectionCardBackground)
            }

            if !rowItems.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rowItems.enumerated()), id: \.element.id) { index, item in
                        preferenceRow(item)
                        if index < rowItems.count - 1 {
                            Divider()
                                .padding(.leading, 44)
                        }
                    }
                }
                .background(sectionCardBackground)
            }
        }
    }

    private var speedStripControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Speed", systemImage: "speedometer")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(verbatim: "\(String(format: "%.2g", Double(player.playbackRate)))x")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.biliAccent)
            }
            HStack(spacing: 6) {
                ForEach(PlayerMoreSheetPolicy.playbackRates, id: \.self) { rate in
                    let isSelected = abs(Double(player.playbackRate) - rate) < 0.01
                    Button {
                        guard actionAdmission() else { return }
                        player.setRate(Float(rate), flushPipeline: true)
                    } label: {
                        speedPillLabel(rate: rate, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player.moreSheet.speed.\(rate)")
                }
            }
        }
    }

    private func speedPillLabel(rate: Double, isSelected: Bool) -> some View {
        Text(verbatim: "\(String(format: "%.2g", rate))x")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(isSelected ? .white : .primary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(
                Capsule().fill(isSelected ? Color.biliAccent : AppFill.inset)
            )
    }

    private var resolutionStripControl: some View {
        let currentLabel = PlayerViewModel.qualityMap[player.currentQuality] ?? "\(player.currentQuality)"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Resolution", systemImage: "rectangle.on.rectangle")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(verbatim: currentLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(player.availableQualities, id: \.id) { quality in
                        let isSelected = quality.id == player.currentQuality
                        Button {
                            guard actionAdmission() else { return }
                            Task { await player.switchQuality(quality.id) }
                        } label: {
                            resolutionPillLabel(title: quality.desc, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func resolutionPillLabel(title: String, isSelected: Bool) -> some View {
        Text(verbatim: title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(
                Capsule().fill(isSelected ? Color.biliAccent : AppFill.inset)
            )
    }

    @ViewBuilder
    private func preferenceRow(_ item: PlayerMorePreferenceItem) -> some View {
        switch item {
        case .playbackSpeed, .resolution:
            EmptyView()

        case .chapters:
            navigationRowButton(
                title: "Chapters",
                systemImage: "list.bullet.indent",
                trailingText: "\(player.videoChapters.count)"
            ) {
                onRequestFollowUp(.chapters)
            }
            .accessibilityIdentifier("player.moreSheet.pref.chapters")

        case .danmakuSettings:
            navigationRowButton(
                title: "Danmaku Settings",
                systemImage: "slider.horizontal.3",
                trailingText: nil
            ) {
                onRequestFollowUp(.danmakuSettings)
            }
            .accessibilityIdentifier("player.moreSheet.pref.danmakuSettings")

        case .sponsorBlock:
            navigationRowButton(
                title: "SponsorBlock",
                systemImage: "shield.lefthalf.filled",
                trailingText: nil
            ) {
                onRequestFollowUp(.sponsorBlock)
            }
            .accessibilityIdentifier("player.moreSheet.pref.sponsorBlock")

        case .skipIntroOutro:
            toggleRow(
                title: "Skip Intro & Outro",
                systemImage: "forward.frame",
                isOn: Binding(
                    get: {
                        _ = skipOn
                        return PlayerPlaybackPreferences.animeSkipIntroOutro
                    },
                    set: { newValue in
                        guard actionAdmission() else { return }
                        skipOn = newValue
                        PlayerPlaybackPreferences.animeSkipIntroOutro = newValue
                        PlayerLog.log("[PlayerOptions] skip intro/outro -> \(newValue ? "ON" : "OFF")")
                    }
                )
            )
            .accessibilityIdentifier("player.moreSheet.pref.skipIntroOutro")

        case .resumeLastPosition:
            toggleRow(
                title: "Resume Last Position",
                systemImage: "clock.arrow.circlepath",
                isOn: Binding(
                    get: {
                        _ = resumeOn
                        return PlayerPlaybackPreferences.resumePlayback
                    },
                    set: { newValue in
                        guard actionAdmission() else { return }
                        resumeOn = newValue
                        PlayerPlaybackPreferences.resumePlayback = newValue
                        PlayerLog.log("[PlayerOptions] resume last position -> \(newValue ? "ON" : "OFF")")
                    }
                )
            )
            .accessibilityIdentifier("player.moreSheet.pref.resumeLastPosition")

        case .loadingDisplayMode:
            loadingDisplayModeRow
                .accessibilityIdentifier("player.moreSheet.pref.loadingDisplayMode")
        }
    }

    private var loadingDisplayModeRow: some View {
        let currentMode = activeLoadingDisplayMode
        let currentPersistence = activeSpeedCapsulePersistence
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                rowIcon("gauge.with.dots.needle.33percent")
                Text("Loading & Speed Display")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
            }
            HStack(spacing: 8) {
                ForEach(PlayerLoadingDisplayMode.allCases, id: \.self) { mode in
                    let isSelected = mode == currentMode
                    Button {
                        guard actionAdmission() else { return }
                        PlayerPlaybackPreferences.loadingDisplayMode = mode
                    } label: {
                        loadingModePillLabel(title: mode.label, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }
            }
            if currentMode == .seekBarCapsule {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Speed Capsule Visibility")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(PlayerSpeedCapsulePersistence.allCases, id: \.self) { option in
                            let isSelected = option == currentPersistence
                            Button {
                                guard actionAdmission() else { return }
                                PlayerPlaybackPreferences.speedCapsulePersistence = option
                            } label: {
                                loadingModePillLabel(title: option.shortLabel, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func loadingModePillLabel(title: String, isSelected: Bool) -> some View {
        Text(verbatim: title)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(isSelected ? .white : .primary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.horizontal, 8)
            .background(
                Capsule().fill(isSelected ? Color.biliAccent : AppFill.inset)
            )
    }

    // MARK: - Section 3: Diagnostics & Content Management

    private func managementSection(_ items: [PlayerMoreManagementItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Diagnostics & Content")
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    managementRow(item)
                    if index < items.count - 1 {
                        Divider()
                            .padding(.leading, 44)
                    }
                }
            }
            .background(sectionCardBackground)
        }
    }

    @ViewBuilder
    private func managementRow(_ item: PlayerMoreManagementItem) -> some View {
        switch item {
        case .playbackInfo:
            toggleRow(
                title: "Playback Info",
                systemImage: "info.circle",
                isOn: Binding(
                    get: { player.showStats },
                    set: { newValue in
                        guard actionAdmission() else { return }
                        player.showStats = newValue
                    }
                )
            )
            .accessibilityIdentifier("player.moreSheet.management.playbackInfo")

        case .download:
            navigationRowButton(
                title: "Download",
                systemImage: "arrow.down.circle",
                trailingText: nil
            ) {
                onRequestFollowUp(.download)
            }
            .accessibilityIdentifier("player.moreSheet.management.download")

        case .hideVideo:
            navigationRowButton(
                title: "Locally Hide Video",
                systemImage: "eye.slash",
                trailingText: nil,
                isDestructive: false
            ) {
                onRequestFollowUp(.hideVideo)
            }
            .accessibilityIdentifier("player.moreSheet.management.hideVideo")

        case .blockOwner:
            navigationRowButton(
                title: "Locally Block UP",
                systemImage: "person.slash",
                trailingText: nil,
                isDestructive: false
            ) {
                onRequestFollowUp(.blockOwner)
            }
            .accessibilityIdentifier("player.moreSheet.management.blockOwner")

        case .report:
            navigationRowButton(
                title: "Report",
                systemImage: "exclamationmark.triangle",
                trailingText: nil,
                isDestructive: true
            ) {
                onRequestFollowUp(.report)
            }
            .accessibilityIdentifier("player.moreSheet.management.report")
        }
    }

    // MARK: - Reusable Row Primitives

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private var sectionCardBackground: some View {
        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
            .fill(AppFill.card)
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                    .strokeBorder(
                        AppStroke.cardBorder(for: colorScheme),
                        lineWidth: AppStroke.hairlineWidth
                    )
            }
    }

    private func rowIcon(_ systemName: String, tint: Color = .secondary) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 22)
    }

    private func toggleRow(
        title: LocalizedStringKey,
        systemImage: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                rowIcon(systemImage)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
        }
        .tint(Color.biliAccent)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func navigationRowButton(
        title: LocalizedStringKey,
        systemImage: String,
        trailingText: String?,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard actionAdmission() else { return }
            action()
        } label: {
            HStack(spacing: 10) {
                rowIcon(systemImage, tint: isDestructive ? .red : .secondary)
                Text(title)
                    .font(.subheadline.weight(isDestructive ? .medium : .regular))
                    .foregroundStyle(isDestructive ? .red : .primary)
                Spacer(minLength: 8)
                if let trailingText {
                    Text(verbatim: trailingText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isDestructive ? Color.red.opacity(0.6) : Color.secondary.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

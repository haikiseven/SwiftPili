import SwiftUI
import UIKit

// MARK: - Pure Policy & Menu Structure Types

struct PlayerMoreSheetContext: Equatable, Sendable {
    var mode: PlayerMode
    var isPortraitFullscreen: Bool = false
    var canOpenDetails: Bool = false
    var canOpenComments: Bool = false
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
    var omitsExpandedToolbarDuplicates: Bool = false
}

enum PlayerMorePortraitShortcut: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case switchToStandardView
    case detailsAndEpisodes
    case comments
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

enum PlayerMoreDisplayAudioFeature: String, CaseIterable, Identifiable, Equatable, Sendable {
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
        guard context.isPortraitFullscreen else { return context.canOpenComments ? [.comments] : [] }
        var items: [PlayerMorePortraitShortcut] = [.switchToStandardView]
        if context.canOpenDetails {
            items.append(.detailsAndEpisodes)
        }
        if context.canOpenComments { items.append(.comments) }
        items.append(.pureView)
        return items
    }

    static func topActions(for context: PlayerMoreSheetContext) -> [PlayerMoreTopAction] {
        var actions: [PlayerMoreTopAction] = []
        if context.mode != .offline, !context.omitsExpandedToolbarDuplicates {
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
        if context.mode != .live, !context.omitsExpandedToolbarDuplicates {
            items.append(.subtitles)
        }
        if context.hasVideoChapters {
            items.append(.chapters)
        }
        items.append(.displayAndAudio)
        if context.hasDanmakuSettings, !context.omitsExpandedToolbarDuplicates {
            items.append(.danmakuSettings)
        }
        if context.hasSponsorBlock, !context.omitsExpandedToolbarDuplicates {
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

    static func shouldHoldControls(
        isMenuPresented: Bool = false,
        hasActiveOwnedSubSheet: Bool
    ) -> Bool {
        isMenuPresented || hasActiveOwnedSubSheet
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

// MARK: - Reusable SwiftUI Quick Subtitle Menu Items (Fullscreen CC Button)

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

// MARK: - Snapshot UIKit UIMenu Builder (Zero Live Observation Mutation While Open)

struct PlayerMoreMenuActions {
    var onSwitchToStandardView: (() -> Void)?
    var onOpenDetails: (() -> Void)?
    var onOpenComments: (() -> Void)?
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

@MainActor
enum PlayerMoreUIMenuBuilder {
    static func buildElements(
        player: PlayerViewModel,
        policyContext: PlayerMoreSheetContext,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> [UIMenuElement] {
        var sections: [UIMenuElement] = []

        let portraitShortcuts = PlayerMoreSheetPolicy.portraitShortcuts(for: policyContext)
        if !portraitShortcuts.isEmpty {
            let children = portraitShortcuts.map {
                portraitShortcutAction($0, player: player, actionAdmission: actionAdmission, actions: actions)
            }
            sections.append(UIMenu(title: "", options: .displayInline, children: children))
        }

        let topActions = PlayerMoreSheetPolicy.topActions(for: policyContext)
        if topActions.count >= 2 {
            let children = topActions.map {
                topActionElement($0, actionAdmission: actionAdmission, actions: actions)
            }
            let topGroup = UIMenu(title: "", options: .displayInline, children: children)
            topGroup.preferredElementSize = .medium
            sections.append(topGroup)
        } else if let single = topActions.first {
            sections.append(
                UIMenu(
                    title: "",
                    options: .displayInline,
                    children: [topActionElement(single, actionAdmission: actionAdmission, actions: actions)]
                )
            )
        }

        let playbackItems = PlayerMoreSheetPolicy.playbackItems(for: policyContext)
        if !playbackItems.isEmpty {
            let children = playbackItems.map {
                playbackElement(
                    $0,
                    player: player,
                    policyContext: policyContext,
                    actionAdmission: actionAdmission,
                    actions: actions
                )
            }
            sections.append(UIMenu(title: "", options: .displayInline, children: children))
        }

        var bottomChildren: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Playback Info"),
                image: UIImage(systemName: "info.circle"),
                state: player.showStats ? .on : .off
            ) { _ in
                guard actionAdmission() else { return }
                player.showStats.toggle()
            }
        ]

        let feedbackItems = PlayerMoreSheetPolicy.feedbackItems(for: policyContext)
        if feedbackItems.count == 1, let single = feedbackItems.first {
            bottomChildren.append(feedbackAction(single, actionAdmission: actionAdmission, actions: actions))
        } else if feedbackItems.count > 1 {
            let feedbackChildren = feedbackItems.map {
                feedbackAction($0, actionAdmission: actionAdmission, actions: actions)
            }
            bottomChildren.append(
                UIMenu(
                    title: String(localized: "Feedback & Filter"),
                    image: UIImage(systemName: "hand.raised"),
                    children: feedbackChildren
                )
            )
        }

        sections.append(UIMenu(title: "", options: .displayInline, children: bottomChildren))
        return sections
    }

    // MARK: - Portrait Shortcuts

    private static func portraitShortcutAction(
        _ shortcut: PlayerMorePortraitShortcut,
        player: PlayerViewModel,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> UIMenuElement {
        switch shortcut {
        case .switchToStandardView:
            return UIAction(
                title: String(localized: "Standard View"),
                image: UIImage(systemName: "rectangle.compress.vertical")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onSwitchToStandardView?()
            }

        case .detailsAndEpisodes:
            return UIAction(
                title: String(localized: "Details & Episodes"),
                image: UIImage(systemName: "list.bullet.below.rectangle")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onOpenDetails?()
            }

        case .comments:
            return UIAction(
                title: String(localized: "Comments"), image: UIImage(systemName: "text.bubble")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onOpenComments?()
            }

        case .pureView:
            return UIAction(
                title: String(localized: "Pure View"),
                image: UIImage(systemName: player.portraitPureViewEnabled ? "eye.slash.fill" : "eye.slash"),
                state: player.portraitPureViewEnabled ? .on : .off
            ) { _ in
                guard actionAdmission() else { return }
                player.portraitPureViewEnabled.toggle()
            }
        }
    }

    // MARK: - Top Actions

    private static func topActionElement(
        _ action: PlayerMoreTopAction,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> UIMenuElement {
        let isCasting = PlayerCastingController.shared.isActiveCasting
        switch action {
        case .castToTV:
            return UIAction(
                title: isCasting ? String(localized: "Casting") : String(localized: "Cast"),
                image: UIImage(systemName: isCasting ? "tv.fill" : "airplayvideo")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onCast?()
            }

        case .download:
            return UIAction(
                title: String(localized: "Download"),
                image: UIImage(systemName: "arrow.down.circle")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onDownload?()
            }

        case .createGIF:
            return UIAction(
                title: String(localized: "Create GIF"),
                image: UIImage(systemName: "photo.badge.plus")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onCreateGIF?()
            }
        }
    }

    // MARK: - Core Playback Elements

    private static func playbackElement(
        _ item: PlayerMorePlaybackItem,
        player: PlayerViewModel,
        policyContext: PlayerMoreSheetContext,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> UIMenuElement {
        switch item {
        case .playbackSpeed:
            let rateText = "\(String(format: "%.2g", Double(player.playbackRate)))x"
            let children = PlayerMoreSheetPolicy.playbackRates.map { rate in
                let isSelected = abs(Double(player.playbackRate) - rate) < 0.01
                return UIAction(
                    title: "\(String(format: "%.2g", rate))x",
                    state: isSelected ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    player.setRate(Float(rate), flushPipeline: true)
                }
            }
            return UIMenu(
                title: String(localized: "Speed"),
                subtitle: rateText,
                image: UIImage(systemName: "speedometer"),
                children: children
            )

        case .resolution:
            let currentLabel = PlayerViewModel.qualityMap[player.currentQuality] ?? "\(player.currentQuality)"
            let children = player.availableQualities.map { quality in
                UIAction(
                    title: quality.desc,
                    state: quality.id == player.currentQuality ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    Task { await player.switchQuality(quality.id) }
                }
            }
            return UIMenu(
                title: String(localized: "Resolution"),
                subtitle: currentLabel,
                image: UIImage(systemName: "rectangle.on.rectangle"),
                children: children
            )

        case .subtitles:
            return buildSubtitleSubmenu(
                player: player,
                actionAdmission: actionAdmission,
                onOpenSubtitleSettings: actions.onOpenSubtitleSettings
            )

        case .chapters:
            let chapters = player.videoChapters
            let activeID = VideoChapter.activeChapter(at: player.displayTime, in: chapters)?.id
            let children = chapters.map { chapter in
                UIAction(
                    title: "\(FormatUtils.duration(Int(chapter.from)))  \(chapter.title)",
                    state: chapter.id == activeID ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    player.seek(to: chapter.from)
                    if !player.isPlaying {
                        player.play()
                    }
                }
            }
            return UIMenu(
                title: String(localized: "Chapters"),
                subtitle: "\(chapters.count)",
                image: UIImage(systemName: "list.bullet.indent"),
                children: children
            )

        case .displayAndAudio:
            return buildDisplayAndAudioElement(
                player: player,
                policyContext: policyContext,
                actionAdmission: actionAdmission,
                actions: actions
            )

        case .danmakuSettings:
            return UIAction(
                title: String(localized: "Danmaku Settings…"),
                image: UIImage(systemName: "slider.horizontal.3")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onOpenDanmakuSettings?()
            }

        case .sponsorBlock:
            return UIAction(
                title: String(localized: "SponsorBlock…"),
                image: UIImage(systemName: "shield.lefthalf.filled")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onOpenSponsorBlock?()
            }

        case .sleepTimer:
            let children = PlayerMoreSheetPolicy.sleepTimerOptions(for: player.mode).map { option in
                UIAction(
                    title: option.label,
                    state: option == player.sleepTimerOption ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    player.setSleepTimer(option)
                }
            }
            return UIMenu(
                title: String(localized: "Sleep Timer"),
                subtitle: player.sleepTimerMenuBadge,
                image: UIImage(systemName: player.sleepTimerOption == .off ? "moon.zzz" : "moon.zzz.fill"),
                children: children
            )
        }
    }

    private static func buildSubtitleSubmenu(
        player: PlayerViewModel,
        actionAdmission: @escaping @MainActor () -> Bool,
        onOpenSubtitleSettings: @escaping () -> Void
    ) -> UIMenu {
        var elements: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Off"),
                state: !player.hasAnyActiveSubtitle ? .on : .off
            ) { _ in
                guard actionAdmission() else { return }
                player.turnOffAllSubtitles()
            }
        ]

        if !player.availableSubtitles.isEmpty {
            var cloudChildren: [UIMenuElement] = player.availableSubtitles.map { item in
                let isSelected = item.lan != nil
                    && (item.lan == player.activeSubtitleLan || item.lan == player.secondarySubtitleLan)
                return UIAction(
                    title: item.menuDisplayTitle,
                    state: isSelected ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    Task { await player.selectSubtitle(item) }
                }
            }

            if player.availableSubtitles.count >= 2 {
                var secondaryChildren: [UIMenuElement] = [
                    UIAction(
                        title: String(localized: "Off"),
                        state: player.secondarySubtitleLan == nil ? .on : .off
                    ) { _ in
                        guard actionAdmission() else { return }
                        Task { await player.selectSecondarySubtitleTrack(id: nil) }
                    }
                ]
                for item in player.availableSubtitles {
                    if let lan = item.lan, lan != player.activeSubtitleLan {
                        secondaryChildren.append(
                            UIAction(
                                title: item.menuDisplayTitle,
                                state: lan == player.secondarySubtitleLan ? .on : .off
                            ) { _ in
                                guard actionAdmission() else { return }
                                Task { await player.selectSecondarySubtitleTrack(id: lan) }
                            }
                        )
                    }
                }
                cloudChildren.append(
                    UIMenu(
                        title: String(localized: "Secondary Subtitle (Bilingual)"),
                        image: UIImage(systemName: "captions.bubble"),
                        children: secondaryChildren
                    )
                )
            }

            elements.append(
                UIMenu(
                    title: String(localized: "Bilibili Cloud Subtitles"),
                    options: .displayInline,
                    children: cloudChildren
                )
            )
        }

        if !player.importedSubtitleTracks.isEmpty {
            let localChildren = player.importedSubtitleTracks.map { track in
                let isSelected = track.id == player.activeSubtitleLan || track.id == player.secondarySubtitleLan
                return UIAction(
                    title: track.displayName,
                    state: isSelected ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    Task { await player.selectPrimarySubtitleTrack(id: track.id) }
                }
            }
            elements.append(
                UIMenu(
                    title: String(localized: "Local Subtitle File (.srt / .vtt)"),
                    options: .displayInline,
                    children: localChildren
                )
            )
        }

        var speechAndTranslate: [UIMenuElement] = []
        if (player.activeSubtitleLan != nil || player.isAutoTranslationEnabled),
           player.supportsAutoSubtitleTranslation {
            let title = "\(String(localized: "Offline Translation")) (\(player.subtitleTranslationTargetLanguage.shortLabel))"
            speechAndTranslate.append(
                UIAction(
                    title: title,
                    image: UIImage(systemName: "translate"),
                    state: player.isAutoTranslationEnabled ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    player.setAutoSubtitleTranslationEnabled(!player.isAutoTranslationEnabled)
                }
            )
        }

        if player.supportsSystemSpeechSubtitles {
            speechAndTranslate.append(
                UIAction(
                    title: String(localized: "Live Speech"),
                    image: UIImage(systemName: "waveform"),
                    state: player.isSpeechSubtitleEnabled ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    player.setSystemSpeechSubtitlesEnabled(!player.isSpeechSubtitleEnabled)
                }
            )
        }

        if !speechAndTranslate.isEmpty {
            elements.append(UIMenu(title: "", options: .displayInline, children: speechAndTranslate))
        }

        elements.append(
            UIMenu(
                title: "",
                options: .displayInline,
                children: [
                    UIAction(
                        title: String(localized: "Subtitle Settings & Bilingual…"),
                        image: UIImage(systemName: "slider.horizontal.3")
                    ) { _ in
                        guard actionAdmission() else { return }
                        onOpenSubtitleSettings()
                    }
                ]
            )
        )

        return UIMenu(
            title: String(localized: "Subtitles"),
            subtitle: player.activeSubtitleSummaryLabel,
            image: UIImage(systemName: player.hasAnyActiveSubtitle ? "captions.bubble.fill" : "captions.bubble"),
            children: elements
        )
    }

    private static func buildDisplayAndAudioElement(
        player: PlayerViewModel,
        policyContext: PlayerMoreSheetContext,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> UIMenuElement {
        let features = PlayerMoreSheetPolicy.displayAudioFeatures(for: policyContext)
        let aspectChildren = VideoScaleMode.allCases.map { mode in
            UIAction(
                title: mode.label,
                state: mode == player.scaleMode ? .on : .off
            ) { _ in
                guard actionAdmission() else { return }
                player.scaleMode = mode
            }
        }

        if features == [.aspectMode] {
            return UIMenu(
                title: String(localized: "Aspect Mode"),
                subtitle: player.scaleMode.label,
                image: UIImage(systemName: "aspectratio"),
                children: aspectChildren
            )
        }

        var children: [UIMenuElement] = [
            UIMenu(
                title: String(localized: "Aspect Mode"),
                options: .displayInline,
                children: aspectChildren
            )
        ]

        if features.contains(.videoEnhancement) {
            let unavailable = player.videoEnhancementUnavailableDisplayReason != nil
            let attrs: UIMenuElement.Attributes = unavailable ? [.disabled] : []
            let enhancementChildren: [UIMenuElement] = [
                UIAction(
                    title: String(localized: "MetalFX Spatial"),
                    image: UIImage(systemName: "wand.and.stars"),
                    attributes: attrs,
                    state: player.videoSuperResolutionMode == .metalFXSpatial ? .on : .off
                ) { _ in
                    guard actionAdmission(), !unavailable else { return }
                    let next: VideoSuperResolutionMode = player.videoSuperResolutionMode == .metalFXSpatial ? .off : .metalFXSpatial
                    player.setVideoSuperResolutionMode(next)
                },
                UIAction(
                    title: String(localized: "Frame Interpolation"),
                    image: UIImage(systemName: "film.stack"),
                    attributes: attrs,
                    state: player.videoFrameInterpolationEnabled ? .on : .off
                ) { _ in
                    guard actionAdmission(), !unavailable else { return }
                    player.setVideoFrameInterpolationEnabled(!player.videoFrameInterpolationEnabled)
                },
                UIAction(
                    title: String(localized: "Video Enhancement Settings…"),
                    image: UIImage(systemName: "slider.horizontal.3"),
                    attributes: attrs
                ) { _ in
                    guard actionAdmission(), !unavailable else { return }
                    actions.onOpenVideoEnhancement()
                },
            ]
            children.append(
                UIMenu(
                    title: String(localized: "Video Enhancement"),
                    options: .displayInline,
                    children: enhancementChildren
                )
            )
        }

        if features.contains(.equalizer) {
            let eq = player.equalizerConfiguration
            var eqChildren: [UIMenuElement] = [
                UIAction(
                    title: String(localized: "Off"),
                    state: !eq.enabled ? .on : .off
                ) { _ in
                    guard actionAdmission() else { return }
                    actions.onSelectEqualizerPreset(nil)
                }
            ]
            for preset in PlayerEqualizerConfiguration.presets {
                eqChildren.append(
                    UIAction(
                        title: PlayerEqualizerDisplay.presetLabel(preset.id),
                        state: (eq.enabled && eq.presetID == preset.id) ? .on : .off
                    ) { _ in
                        guard actionAdmission() else { return }
                        actions.onSelectEqualizerPreset(preset.id)
                    }
                )
            }
            eqChildren.append(
                UIAction(
                    title: String(localized: "Custom Equalizer…"),
                    image: UIImage(systemName: "slider.vertical.3")
                ) { _ in
                    guard actionAdmission() else { return }
                    actions.onOpenEqualizer()
                }
            )
            children.append(
                UIMenu(
                    title: String(localized: "Equalizer"),
                    options: .displayInline,
                    children: eqChildren
                )
            )
        }

        if features.contains(.dynamicVideoHaptics) {
            let isOn = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
            children.append(
                UIMenu(
                    title: "",
                    options: .displayInline,
                    children: [
                        UIAction(
                            title: String(localized: "Dynamic Video Haptics"),
                            image: UIImage(systemName: "waveform.path"),
                            state: isOn ? .on : .off
                        ) { _ in
                            guard actionAdmission() else { return }
                            let nextValue = !PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
                            PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = nextValue
                            PlayerHapticsManager.shared.dynamicVideoHapticsEnabled = nextValue
                            PlayerHapticsManager.shared.syncPlaybackState(player: player)
                        }
                    ]
                )
            )
        }

        return UIMenu(
            title: String(localized: "Display & Audio"),
            image: UIImage(systemName: "sparkles.tv"),
            children: children
        )
    }

    private static func feedbackAction(
        _ item: PlayerMoreFeedbackItem,
        actionAdmission: @escaping @MainActor () -> Bool,
        actions: PlayerMoreMenuActions
    ) -> UIMenuElement {
        switch item {
        case .hideVideo:
            return UIAction(
                title: String(localized: "Locally Hide Video"),
                image: UIImage(systemName: "eye.slash")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onHideVideo?()
            }

        case .blockOwner:
            return UIAction(
                title: String(localized: "Locally Block UP"),
                image: UIImage(systemName: "person.slash")
            ) { _ in
                guard actionAdmission() else { return }
                actions.onBlockOwner?()
            }

        case .report:
            return UIAction(
                title: String(localized: "Report"),
                image: UIImage(systemName: "exclamationmark.triangle"),
                attributes: .destructive
            ) { _ in
                guard actionAdmission() else { return }
                actions.onReport?()
            }
        }
    }
}

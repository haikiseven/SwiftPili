import SwiftUI
import UIKit

struct PlayerEqualizerDrawerRequest: Identifiable, Equatable {
    let id: UUID
    let identity: PlayerEqualizerPresentationIdentity
    let access: ExperimentalAccessReceipt
    let screenLease: PlayerOwnerLease
    let receipt: PlayerPresentationReceipt?
    let hostIdentity: UUID?

    init(
        id: UUID = UUID(),
        identity: PlayerEqualizerPresentationIdentity,
        access: ExperimentalAccessReceipt,
        screenLease: PlayerOwnerLease,
        receipt: PlayerPresentationReceipt?,
        hostIdentity: UUID?
    ) {
        self.id = id
        self.identity = identity
        self.access = access
        self.screenLease = screenLease
        self.receipt = receipt
        self.hostIdentity = hostIdentity
    }
}

struct PlayerEqualizerView: View {
    enum Surface {
        case sheet
        case overlay
    }

    let player: PlayerViewModel
    let presentation: PlayerEqualizerPresentationIdentity
    let access: ExperimentalAccessReceipt
    var surface: Surface = .sheet
    var onClose: (() -> Void)? = nil
    let presentationAdmission: () -> Bool
    private let experiments = ExperimentalSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch surface {
        case .sheet:
            sheetBody
        case .overlay:
            overlayBody
        }
    }

    private var sheetBody: some View {
        NavigationStack {
            equalizerForm
                .navigationTitle("Equalizer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { closeView() }
                    }
                }
                .onChange(of: isCurrentPresentation, initial: true) { _, current in
                    if !current { closeView() }
                }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(
            compactDetents: [.medium, .large],
            padSizing: .form,
            interactiveUpThrough: .medium
        )
    }

    private var overlayBody: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        return VStack(spacing: 0) {
            overlayHeader
            Divider().overlay(.white.opacity(0.12))
            equalizerForm
                .scrollContentBackground(.hidden)
        }
        .frame(width: 348)
        .clipShape(shape)
        .appGlass(in: shape)
        .environment(\.colorScheme, .dark)
        .accentContentBoundary()
        .onChange(of: isCurrentPresentation, initial: true) { _, current in
            if !current { closeView() }
        }
    }

    private var overlayHeader: some View {
        HStack {
            Text("Equalizer")
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
            Button("Done") { closeView() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var equalizerForm: some View {
        Form {
            Section {
                Toggle("Enable Equalizer", isOn: Binding(
                    get: { player.equalizerConfiguration.enabled },
                    set: { enabled in update { $0.enabled = enabled } }
                ))
                LabeledContent("Status", value: statusLabel)
            }

            Section("Preset") {
                Picker("Preset", selection: Binding(
                    get: { player.equalizerConfiguration.presetID },
                    set: {
                        guard isCurrentPresentation else { return }
                        player.updateEqualizer(
                            player.equalizerConfiguration.selectingPreset($0),
                            presentation: presentation, access: access
                        )
                    }
                )) {
                    ForEach(PlayerEqualizerConfiguration.presets) { preset in
                        Text(presetLabel(preset.id)).tag(preset.id)
                    }
                    if player.equalizerConfiguration.presetID == "custom" {
                        Text("Custom").tag("custom")
                    }
                }
                .pickerStyle(.menu)
            }

            Section("Frequency Bands") {
                ForEach(PlayerEqualizerConfiguration.frequencies.indices, id: \.self) { index in
                    bandControl(index)
                }
            }

            Section("Preamp") {
                gainRow("Automatic Headroom", gain: -player.equalizerConfiguration.autoHeadroom)
                VStack(alignment: .leading, spacing: 6) {
                    gainRow("Manual Attenuation", gain: player.equalizerConfiguration.userAttenuation)
                    Slider(value: Binding(
                        get: { Double(player.equalizerConfiguration.userAttenuation) },
                        set: { value in update { $0.userAttenuation = Float(value) } }
                    ), in: -12...0, step: 0.5)
                    .accessibilityLabel(Text("Manual Attenuation"))
                    .accessibilityValue(gainLabel(player.equalizerConfiguration.userAttenuation))
                }
                gainRow("Effective Preamp", gain: player.equalizerConfiguration.effectivePreamp)
            }

            Section {
                Button("Restore Defaults") {
                    guard isCurrentPresentation else { return }
                    player.updateEqualizer(.defaults, presentation: presentation, access: access)
                }
            }
        }
        .disabled(!isCurrentPresentation)
    }

    private func closeView() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private var isCurrentPresentation: Bool {
        presentationAdmission() && player.equalizerPresentationIdentity == presentation
            && experiments.isCurrentAccess(access)
    }

    private func bandControl(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(frequencyLabel(PlayerEqualizerConfiguration.frequencies[index]))
                Spacer()
                Text(gainLabel(player.equalizerConfiguration.bandGains[index]))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { Double(player.equalizerConfiguration.bandGains[index]) },
                set: { value in
                    update {
                        $0.bandGains[index] = Float(value)
                        $0.presetID = "custom"
                    }
                }
            ), in: -12...12, step: 0.5)
            .accessibilityLabel(frequencyLabel(PlayerEqualizerConfiguration.frequencies[index]))
            .accessibilityValue(gainLabel(player.equalizerConfiguration.bandGains[index]))
        }
    }

    private func update(_ edit: (inout PlayerEqualizerConfiguration) -> Void) {
        guard isCurrentPresentation else { return }
        var configuration = player.equalizerConfiguration
        edit(&configuration)
        player.updateEqualizer(configuration, presentation: presentation, access: access)
    }

    private func gainRow(_ title: LocalizedStringKey, gain: Float) -> some View {
        LabeledContent(title) { Text(gainLabel(gain)).monospacedDigit() }
    }

    private func gainLabel(_ gain: Float) -> String { PlayerEqualizerDisplay.gainLabel(gain) }

    private func frequencyLabel(_ frequency: Float) -> String {
        PlayerEqualizerDisplay.frequencyLabel(frequency)
    }

    private func presetLabel(_ id: String) -> String {
        PlayerEqualizerDisplay.presetLabel(id)
    }

    private var statusLabel: String {
        PlayerEqualizerDisplay.statusLabel(player.equalizerStatus)
    }
}

enum PlayerEqualizerDisplay {
    static func gainLabel(_ gain: Float) -> String { String(format: "%+.1f dB", gain) }

    static func frequencyLabel(_ frequency: Float) -> String {
        if frequency >= 1_000 { return String(format: "%.0f kHz", frequency / 1_000) }
        return String(format: "%g Hz", frequency)
    }

    static func presetLabel(_ id: String) -> String {
        switch id {
        case "bass": String(localized: "Bass")
        case "vocal": String(localized: "Vocal")
        case "treble": String(localized: "Treble")
        case "custom": String(localized: "Custom")
        default: String(localized: "Flat")
        }
    }

    static func summary(for configuration: PlayerEqualizerConfiguration) -> String {
        guard configuration.enabled else { return String(localized: "Off") }
        return presetLabel(configuration.presetID)
    }

    static func statusLabel(_ status: PlayerEqualizerStatus) -> String {
        switch status {
        case .retainedNoGraph: String(localized: "Saved for Playback")
        case .pendingNativeAccess: String(localized: "Pending Audio Update")
        case .configuredCurrentGraph: String(localized: "Configured")
        case .bypassed: String(localized: "Bypassed")
        case .unsupported: String(localized: "Equalizer Unavailable")
        case .failed: String(localized: "Audio Update Failed")
        }
    }
}

struct SettingsEqualizerView: View {
    private let player = PlayerViewModel.shared

    var body: some View {
        List {
            Group {
                Section {
                    Toggle("Enable Equalizer", isOn: Binding(
                        get: { player.equalizerConfiguration.enabled },
                        set: { enabled in update { $0.enabled = enabled } }
                    ))
                    LabeledContent("Status", value: PlayerEqualizerDisplay.statusLabel(player.equalizerStatus))
                }

                Section("Preset") {
                    Picker("Preset", selection: Binding(
                        get: { player.equalizerConfiguration.presetID },
                        set: { player.updateEqualizer(player.equalizerConfiguration.selectingPreset($0)) }
                    )) {
                        ForEach(PlayerEqualizerConfiguration.presets) { preset in
                            Text(PlayerEqualizerDisplay.presetLabel(preset.id)).tag(preset.id)
                        }
                        if player.equalizerConfiguration.presetID == "custom" {
                            Text("Custom").tag("custom")
                        }
                    }
                    .pickerStyle(.menu)
                }

                Section("Frequency Bands") {
                    ForEach(PlayerEqualizerConfiguration.frequencies.indices, id: \.self) { index in
                        bandControl(index)
                    }
                }

                Section("Preamp") {
                    gainRow("Automatic Headroom", gain: -player.equalizerConfiguration.autoHeadroom)
                    VStack(alignment: .leading, spacing: 6) {
                        gainRow("Manual Attenuation", gain: player.equalizerConfiguration.userAttenuation)
                        Slider(value: Binding(
                            get: { Double(player.equalizerConfiguration.userAttenuation) },
                            set: { value in update { $0.userAttenuation = Float(value) } }
                        ), in: -12...0, step: 0.5)
                        .accessibilityLabel(Text("Manual Attenuation"))
                        .accessibilityValue(PlayerEqualizerDisplay.gainLabel(player.equalizerConfiguration.userAttenuation))
                    }
                    gainRow("Effective Preamp", gain: player.equalizerConfiguration.effectivePreamp)
                }

                Section {
                    Button("Restore Defaults") {
                        player.updateEqualizer(.defaults)
                    }
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth()
        .accentContentBoundary()
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func bandControl(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(PlayerEqualizerDisplay.frequencyLabel(PlayerEqualizerConfiguration.frequencies[index]))
                Spacer()
                Text(PlayerEqualizerDisplay.gainLabel(player.equalizerConfiguration.bandGains[index]))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { Double(player.equalizerConfiguration.bandGains[index]) },
                set: { value in
                    update {
                        $0.bandGains[index] = Float(value)
                        $0.presetID = "custom"
                    }
                }
            ), in: -12...12, step: 0.5)
            .accessibilityLabel(PlayerEqualizerDisplay.frequencyLabel(PlayerEqualizerConfiguration.frequencies[index]))
            .accessibilityValue(PlayerEqualizerDisplay.gainLabel(player.equalizerConfiguration.bandGains[index]))
        }
    }

    private func update(_ edit: (inout PlayerEqualizerConfiguration) -> Void) {
        var configuration = player.equalizerConfiguration
        edit(&configuration)
        player.updateEqualizer(configuration)
    }

    private func gainRow(_ title: LocalizedStringKey, gain: Float) -> some View {
        LabeledContent(title) {
            Text(PlayerEqualizerDisplay.gainLabel(gain)).monospacedDigit()
        }
    }
}

enum PlayerMoreTriggerStyle {
    case playerChrome
    case portraitFeather
}

struct PlayerMoreControl: View {
    let player: PlayerViewModel
    let screenLease: PlayerOwnerLease?
    let presentationReceipt: PlayerPresentationReceipt?
    let fullscreenHostIdentity: UUID?
    var showsAnimeOptions = false
    var portraitConfig: PlayerMorePortraitConfig? = nil
    var onOpenComments: (() -> Void)? = nil
    var omitsExpandedToolbarDuplicates = false
    var triggerStyle: PlayerMoreTriggerStyle = .playerChrome
    var onDownload: (() -> Void)?
    var onReport: (() -> Void)?
    var onHideVideo: (() -> Void)?
    var onBlockOwner: (() -> Void)?
    var onDanmakuSettings: (() -> Void)?
    var onSubtitleSettings: (() -> Void)?
    var onSponsorBlock: (() -> Void)?
    var onCast: (() -> Void)?
    var onOpenVideoEnhancementDrawer: ((PlayerVideoEnhancementPresentation) -> Void)? = nil
    var onOpenEqualizerDrawer: ((PlayerEqualizerDrawerRequest) -> Void)? = nil

    private let experiments = ExperimentalSettingsStore.shared
    @State private var isMenuPresented = false
    @State private var handedOffToExternalPanel = false
    @State private var equalizerPresentation: PlayerEqualizerDrawerRequest?
    @State private var enhancementPresentation: PlayerVideoEnhancementPresentation?
    @State private var gifCreatorRequest: PlayerMoreGIFCreatorRequest?
    @State private var subtitleSheetPresented = false

    var body: some View {
        let withPrimary = applyOwnedSubSheets(to: triggerMenu)
        applyLifecycleObservers(to: withPrimary)
    }

    private var triggerMenu: some View {
        PlayerMoreUIKitMenuTrigger(
            triggerStyle: triggerStyle,
            isEnabled: isCurrentMenu,
            buildElements: {
                PlayerMoreUIMenuBuilder.buildElements(
                    player: player,
                    policyContext: currentPolicyContext,
                    actionAdmission: { isCurrentMenu },
                    actions: menuActions
                )
            },
            onPresentationChanged: { presented in
                handleMenuPresentationChanged(presented)
            }
        )
        .frame(width: 44, height: 44)
        .accessibilityLabel(Text("More"))
    }

    private var menuActions: PlayerMoreMenuActions {
        PlayerMoreMenuActions(
            onSwitchToStandardView: portraitConfig?.onSwitchToStandardView,
            onOpenDetails: portraitConfig?.onOpenDetails,
            onOpenComments: onOpenComments.map { callback in
                {
                    handedOffToExternalPanel = true
                    callback()
                }
            },
            onCast: {
                if let onCast {
                    onCast()
                } else {
                    PlayerCastingController.shared.presentPicker()
                }
            },
            onDownload: onDownload,
            onCreateGIF: { openGIFCreator() },
            onOpenSubtitleSettings: { openSubtitleSettings() },
            onOpenVideoEnhancement: { openVideoEnhancement() },
            onSelectEqualizerPreset: { selectEqualizerPreset($0) },
            onOpenEqualizer: { openEqualizer() },
            onOpenDanmakuSettings: onDanmakuSettings.map { callback in
                {
                    handedOffToExternalPanel = true
                    callback()
                }
            },
            onOpenSponsorBlock: onSponsorBlock.map { callback in
                {
                    handedOffToExternalPanel = true
                    callback()
                }
            },
            onHideVideo: onHideVideo,
            onBlockOwner: onBlockOwner,
            onReport: onReport
        )
    }

    private func applyOwnedSubSheets<Content: View>(to content: Content) -> some View {
        content
            .background {
                Color.clear
                    .sheet(item: $equalizerPresentation, onDismiss: handleOwnedSubSheetDismiss) { request in
                        PlayerEqualizerView(
                            player: player,
                            presentation: request.identity,
                            access: request.access,
                            presentationAdmission: {
                                isCurrentMenu && screenLease == request.screenLease
                                    && presentationReceipt == request.receipt
                                    && fullscreenHostIdentity == request.hostIdentity
                            }
                        )
                        .appStandardSheetSurface()
                    }
            }
            .background {
                Color.clear
                    .sheet(item: $enhancementPresentation, onDismiss: handleOwnedSubSheetDismiss) { request in
                        PlayerVideoEnhancementSheet(
                            player: player,
                            canEdit: { canEditEnhancement(request) },
                            onClose: { closeEnhancement(request) }
                        )
                        .appStandardSheetSurface()
                    }
            }
            .background {
                Color.clear
                    .sheet(isPresented: $subtitleSheetPresented, onDismiss: handleOwnedSubSheetDismiss) {
                        PlayerSubtitleSettingsSheet(player: player)
                            .appStandardSheetSurface()
                    }
            }
            .background {
                Color.clear
                    .sheet(item: $gifCreatorRequest, onDismiss: handleOwnedSubSheetDismiss) { request in
                        VideoGIFCreatorSheet(
                            source: request.source,
                            initialTime: request.initialTime,
                            totalDuration: request.totalDuration,
                            initialPreviewImage: request.initialPreviewImage
                        )
                        .appStandardSheetSurface()
                    }
            }
    }

    private func applyLifecycleObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: isCurrentMenu, initial: true) { _, current in
                if !current {
                    resetOwnedSubSheets()
                }
            }
            .onChange(of: isCurrentEqualizerPresentation, initial: true) { _, current in
                if !current {
                    equalizerPresentation = nil
                }
            }
            .onChange(of: enhancementPresentation.map(canEditEnhancement), initial: true) { _, _ in
                if let request = enhancementPresentation, !canEditEnhancement(request) {
                    closeEnhancement(request)
                }
            }
            .onDisappear {
                resetOwnedSubSheets()
            }
    }

    // MARK: - Policy & Session Validation

    private var currentPolicyContext: PlayerMoreSheetContext {
        let eqAllowed = experiments.isAllowed(.equalizer)
        let hasEqPresentation = eqAllowed
            && experiments.captureAccess(.equalizer) != nil
            && player.equalizerPresentationIdentity != nil
        let enhancementAllowed = experiments.isAllowed(.videoEnhancement)
        let enhancementEligible = player.isVideoEnhancementEligibleForStream
        return PlayerMoreSheetContext(
            mode: player.mode,
            isPortraitFullscreen: portraitConfig != nil,
            canOpenDetails: portraitConfig?.canOpenDetails ?? false,
            canOpenComments: onOpenComments != nil,
            canCreateGIF: VideoGIFSource.fromCurrentPlayer(player) != nil,
            hasAvailableQualities: !player.availableQualities.isEmpty,
            hasVideoChapters: !player.videoChapters.isEmpty,
            showsAnimeOptions: includesAnimeOptions,
            hasDanmakuSettings: onDanmakuSettings != nil,
            hasSponsorBlock: onSponsorBlock != nil,
            isVideoEnhancementAllowed: enhancementAllowed,
            isVideoEnhancementEligible: enhancementEligible,
            hasVideoEnhancementPresentation: currentEnhancementScope != nil,
            isEqualizerAllowed: eqAllowed,
            hasEqualizerPresentation: hasEqPresentation,
            hasDownload: onDownload != nil,
            hasHideVideo: onHideVideo != nil,
            hasBlockOwner: onBlockOwner != nil,
            hasReport: onReport != nil,
            omitsExpandedToolbarDuplicates: omitsExpandedToolbarDuplicates
        )
    }

    private var includesAnimeOptions: Bool {
        if showsAnimeOptions { return true }
        if let presentationReceipt, case .vod(_, _, .pgc) = presentationReceipt.context.source { return true }
        return false
    }

    private var isCurrentMenu: Bool {
        guard let screenLease, player.isCurrentOwner(screenLease) else { return false }
        guard let presentationReceipt else { return !player.isFullscreen }
        guard let fullscreenHostIdentity,
              presentationReceipt.context.ownerLease == screenLease else { return false }
        return player.isCurrentPresentationReceipt(presentationReceipt, hostIdentity: fullscreenHostIdentity)
    }

    private var isCurrentEqualizerPresentation: Bool {
        guard let equalizerPresentation else { return true }
        return isCurrentMenu && player.equalizerPresentationIdentity == equalizerPresentation.identity
            && experiments.isCurrentAccess(equalizerPresentation.access)
            && screenLease == equalizerPresentation.screenLease
            && presentationReceipt == equalizerPresentation.receipt
            && fullscreenHostIdentity == equalizerPresentation.hostIdentity
    }

    private var hasActiveOwnedSubSheet: Bool {
        equalizerPresentation != nil
            || enhancementPresentation != nil
            || gifCreatorRequest != nil
            || subtitleSheetPresented
    }

    private var currentEnhancementScope: PlayerVideoEnhancementScope? {
        guard let screenLease,
              player.isCurrentOwner(screenLease),
              player.isVideoEnhancementEligibleForStream,
              let access = experiments.captureAccess(.videoEnhancement),
              player.isFullscreen == (presentationReceipt != nil) else {
            return nil
        }
        if let presentationReceipt {
            guard let fullscreenHostIdentity,
                  presentationReceipt.context.ownerLease == screenLease,
                  player.isCurrentPresentationReceipt(presentationReceipt, hostIdentity: fullscreenHostIdentity) else {
                return nil
            }
        }
        let backend = player.backend
        return PlayerVideoEnhancementScope(
            screenLease: screenLease,
            receipt: presentationReceipt,
            hostIdentity: fullscreenHostIdentity,
            surfaceLease: player.activeSurfaceLease,
            source: player.decoderRecoverySource(),
            loadGeneration: player.loadGeneration,
            backend: ObjectIdentifier(backend),
            backendGeneration: backend.runtimeGeneration,
            access: access
        )
    }

    // MARK: - Sub-Panel & Direct Actions

    private func openGIFCreator() {
        guard isCurrentMenu, let request = PlayerMoreGIFCreatorRequest.capture(from: player) else { return }
        player.setDanmakuSettingsHold(true)
        gifCreatorRequest = request
    }

    private func openSubtitleSettings() {
        guard isCurrentMenu else { return }
        if let onSubtitleSettings {
            handedOffToExternalPanel = true
            onSubtitleSettings()
        } else {
            player.setDanmakuSettingsHold(true)
            subtitleSheetPresented = true
        }
    }

    private func openVideoEnhancement() {
        guard isCurrentMenu,
              let scope = currentEnhancementScope,
              experiments.isCurrentAccess(scope.access) else { return }
        let request = PlayerVideoEnhancementPresentation(scope: scope)
        if let onOpenVideoEnhancementDrawer {
            handedOffToExternalPanel = true
            onOpenVideoEnhancementDrawer(request)
        } else {
            player.setDanmakuSettingsHold(true)
            enhancementPresentation = request
        }
    }

    private func selectEqualizerPreset(_ presetID: String?) {
        guard isCurrentMenu,
              let identity = player.equalizerPresentationIdentity,
              let access = experiments.captureAccess(.equalizer),
              let screenLease,
              identity.owner == screenLease,
              experiments.isCurrentAccess(access) else { return }
        var config = player.equalizerConfiguration
        if let presetID {
            config = config.selectingPreset(presetID)
            config.enabled = true
        } else {
            config.enabled = false
        }
        player.updateEqualizer(config, presentation: identity, access: access)
    }

    private func openEqualizer() {
        guard isCurrentMenu,
              let identity = player.equalizerPresentationIdentity,
              let access = experiments.captureAccess(.equalizer),
              let screenLease,
              identity.owner == screenLease,
              experiments.isCurrentAccess(access) else { return }
        let request = PlayerEqualizerDrawerRequest(
            identity: identity,
            access: access,
            screenLease: screenLease,
            receipt: presentationReceipt,
            hostIdentity: fullscreenHostIdentity
        )
        if let onOpenEqualizerDrawer {
            handedOffToExternalPanel = true
            onOpenEqualizerDrawer(request)
        } else {
            player.setDanmakuSettingsHold(true)
            equalizerPresentation = request
        }
    }

    private func handleMenuPresentationChanged(_ presented: Bool) {
        isMenuPresented = presented
        if presented {
            handedOffToExternalPanel = false
            if isCurrentMenu {
                player.setDanmakuSettingsHold(true)
            }
        } else {
            let handedOff = handedOffToExternalPanel
            handedOffToExternalPanel = false
            if !handedOff,
               !PlayerMoreSheetPolicy.shouldHoldControls(
                   isMenuPresented: false,
                   hasActiveOwnedSubSheet: hasActiveOwnedSubSheet
               ) {
                releaseHoldIfOwned()
            }
        }
    }

    private func handleOwnedSubSheetDismiss() {
        if !PlayerMoreSheetPolicy.shouldHoldControls(
            isMenuPresented: isMenuPresented,
            hasActiveOwnedSubSheet: hasActiveOwnedSubSheet
        ) {
            releaseHoldIfOwned()
        }
    }

    private func canEditEnhancement(_ request: PlayerVideoEnhancementPresentation) -> Bool {
        enhancementPresentation?.id == request.id
            && currentEnhancementScope == request.scope
            && experiments.isCurrentAccess(request.scope.access)
    }

    private func closeEnhancement(_ request: PlayerVideoEnhancementPresentation) {
        if enhancementPresentation?.id == request.id {
            enhancementPresentation = nil
        }
    }

    private func resetOwnedSubSheets() {
        let hadAnyPresentation = isMenuPresented || hasActiveOwnedSubSheet
        isMenuPresented = false
        handedOffToExternalPanel = false
        equalizerPresentation = nil
        enhancementPresentation = nil
        gifCreatorRequest = nil
        subtitleSheetPresented = false
        if hadAnyPresentation {
            releaseHoldIfOwned()
        }
    }

    private func releaseHoldIfOwned() {
        if screenLease.map(player.isCurrentOwner) ?? false {
            player.setDanmakuSettingsHold(false)
        }
    }
}

// MARK: - UIKit Menu Trigger (Prevents SwiftUI Re-render Resets While Menu Scrolls)

private struct PlayerMoreUIKitMenuTrigger: UIViewRepresentable {
    let triggerStyle: PlayerMoreTriggerStyle
    let isEnabled: Bool
    let buildElements: @MainActor () -> [UIMenuElement]
    let onPresentationChanged: @MainActor (Bool) -> Void

    func makeUIView(context _: Context) -> PlayerMoreUIKitButton {
        let button = PlayerMoreUIKitButton(triggerStyle: triggerStyle)
        button.isEnabled = isEnabled
        button.buildMenuElements = buildElements
        button.onMenuPresentationChanged = onPresentationChanged
        button.refreshDeferredMenuIfIdle()
        return button
    }

    func updateUIView(_ button: PlayerMoreUIKitButton, context _: Context) {
        button.applyStyle(triggerStyle)
        button.isEnabled = isEnabled
        button.buildMenuElements = buildElements
        button.onMenuPresentationChanged = onPresentationChanged
        button.refreshDeferredMenuIfIdle()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView _: PlayerMoreUIKitButton,
        context _: Context
    ) -> CGSize? {
        CGSize(width: 44, height: 44)
    }
}

@MainActor
final class PlayerMoreUIKitButton: UIButton {
    var buildMenuElements: (@MainActor () -> [UIMenuElement])?
    var onMenuPresentationChanged: (@MainActor (Bool) -> Void)?
    private(set) var isMenuPresented = false
    private var currentStyle: PlayerMoreTriggerStyle

    private let platterContainer = UIView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let darkTintView = UIView()
    private let iconView = UIImageView()

    init(triggerStyle: PlayerMoreTriggerStyle) {
        self.currentStyle = triggerStyle
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        showsMenuAsPrimaryAction = true
        overrideUserInterfaceStyle = .dark
        accessibilityLabel = String(localized: "More")

        platterContainer.isUserInteractionEnabled = false
        platterContainer.clipsToBounds = true
        platterContainer.layer.borderWidth = 0.5
        platterContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        addSubview(platterContainer)

        blurView.isUserInteractionEnabled = false
        platterContainer.addSubview(blurView)

        darkTintView.isUserInteractionEnabled = false
        darkTintView.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        platterContainer.addSubview(darkTintView)

        iconView.isUserInteractionEnabled = false
        iconView.tintColor = .white
        iconView.contentMode = .center
        platterContainer.addSubview(iconView)

        applyStyle(triggerStyle, force: true)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PlayerMoreUIKitButton is created in code only")
    }

    func applyStyle(_ style: PlayerMoreTriggerStyle, force: Bool = false) {
        guard force || style != currentStyle else { return }
        currentStyle = style
        let fontSize: CGFloat = style == .portraitFeather ? 15 : 14
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: fontSize, weight: .semibold)
        iconView.image = UIImage(systemName: "ellipsis", withConfiguration: symbolConfig)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter: CGFloat = currentStyle == .portraitFeather ? 36 : 34
        let platterFrame = CGRect(
            x: (bounds.width - diameter) * 0.5,
            y: (bounds.height - diameter) * 0.5,
            width: diameter,
            height: diameter
        )
        platterContainer.frame = platterFrame
        platterContainer.layer.cornerRadius = diameter * 0.5
        blurView.frame = platterContainer.bounds
        darkTintView.frame = platterContainer.bounds
        iconView.frame = platterContainer.bounds
    }

    func refreshDeferredMenuIfIdle() {
        guard !isMenuPresented else { return }
        menu = UIMenu(
            options: [],
            children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    MainActor.assumeIsolated {
                        completion(self?.buildMenuElements?() ?? [])
                    }
                }
            ]
        )
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        isMenuPresented = true
        onMenuPresentationChanged?(true)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let finish: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isMenuPresented = false
                self.onMenuPresentationChanged?(false)
                self.refreshDeferredMenuIfIdle()
            }
        }
        if let animator {
            animator.addCompletion(finish)
        } else {
            finish()
        }
    }
}

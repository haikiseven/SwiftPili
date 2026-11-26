import SwiftUI

struct PlayerEqualizerView: View {
    let player: PlayerViewModel
    let presentation: PlayerEqualizerPresentationIdentity
    let access: ExperimentalAccessReceipt
    let presentationAdmission: () -> Bool
    private let experiments = ExperimentalSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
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
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: isCurrentPresentation, initial: true) { _, current in
                if !current { dismiss() }
            }
        }
        .accentContentBoundary()
        .appAdaptiveSheet(compactDetents: [.medium], padSizing: .form)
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
    var triggerStyle: PlayerMoreTriggerStyle = .playerChrome
    var preferredSheetColorScheme: ColorScheme? = nil
    var onDownload: (() -> Void)?
    var onReport: (() -> Void)?
    var onHideVideo: (() -> Void)?
    var onBlockOwner: (() -> Void)?
    var onDanmakuSettings: (() -> Void)?
    var onSubtitleSettings: (() -> Void)?
    var onSponsorBlock: (() -> Void)?
    var onCast: (() -> Void)?

    private let experiments = ExperimentalSettingsStore.shared
    @State private var isMorePresented = false
    @State private var activeSession: MoreSessionSnapshot?
    @State private var pendingFollowUp: PendingFollowUp?
    @State private var equalizerPresentation: EqualizerPresentation?
    @State private var enhancementPresentation: PlayerVideoEnhancementPresentation?
    @State private var gifCreatorRequest: PlayerMoreGIFCreatorRequest?
    @State private var showChapterSheet = false
    @State private var subtitleSheetPresented = false

    private struct MoreSessionSnapshot: Equatable {
        let screenLease: PlayerOwnerLease
        let receipt: PlayerPresentationReceipt?
        let hostIdentity: UUID?
        let loadGeneration: Int
        let streamSource: PlayerViewModel.StreamSource
    }

    private struct PendingFollowUp {
        let action: PlayerMoreFollowUpAction
        let session: MoreSessionSnapshot
    }

    private struct EqualizerPresentation: Identifiable {
        let id = UUID()
        let identity: PlayerEqualizerPresentationIdentity
        let access: ExperimentalAccessReceipt
        let screenLease: PlayerOwnerLease
        let receipt: PlayerPresentationReceipt?
        let hostIdentity: UUID?
    }

    var body: some View {
        let withPrimary = applyMoreAndEqualizerSheets(to: triggerButton)
        let withSecondary = applySecondarySheets(to: withPrimary)
        applyLifecycleObservers(to: withSecondary)
    }

    private var triggerButton: some View {
        Button {
            openMoreSheet()
        } label: {
            triggerLabel
        }
        .buttonStyle(.plain)
        .disabled(!isCurrentMenu)
        .accessibilityLabel(Text("More"))
    }

    @ViewBuilder
    private var triggerLabel: some View {
        switch triggerStyle {
        case .playerChrome:
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        case .portraitFeather:
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background { portraitFeatherSurface }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
    }

    private var portraitFeatherSurface: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color.black.opacity(0.28))
        }
        .overlay {
            Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        }
        .environment(\.colorScheme, .dark)
    }

    private func applyMoreAndEqualizerSheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $isMorePresented, onDismiss: handleMoreSheetDismiss) {
                PlayerMoreSheetView(
                    player: player,
                    policyContext: currentPolicyContext,
                    actionAdmission: { isCurrentSession(activeSession) },
                    onRequestFollowUp: { scheduleFollowUp($0) },
                    onClose: { isMorePresented = false }
                )
                .preferredColorScheme(preferredSheetColorScheme)
            }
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
                        .preferredColorScheme(preferredSheetColorScheme)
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
                        .preferredColorScheme(preferredSheetColorScheme)
                    }
            }
    }

    private func applySecondarySheets<Content: View>(to content: Content) -> some View {
        content
            .background {
                Color.clear
                    .sheet(isPresented: $showChapterSheet, onDismiss: handleOwnedSubSheetDismiss) {
                        PlayerChapterSheet(
                            chapters: player.videoChapters,
                            currentTime: player.displayTime
                        ) { chapter in
                            player.seek(to: chapter.from)
                            if !player.isPlaying {
                                player.play()
                            }
                        }
                        .preferredColorScheme(preferredSheetColorScheme)
                    }
            }
            .background {
                Color.clear
                    .sheet(isPresented: $subtitleSheetPresented, onDismiss: handleOwnedSubSheetDismiss) {
                        PlayerSubtitleSettingsSheet(player: player)
                            .preferredColorScheme(preferredSheetColorScheme)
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
                        .preferredColorScheme(preferredSheetColorScheme)
                    }
            }
    }

    private func applyLifecycleObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: isCurrentMoreSession, initial: true) { _, current in
                if !current {
                    invalidateMoreSession()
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
            .onChange(of: player.videoChapters.isEmpty) { _, isEmpty in
                if isEmpty {
                    showChapterSheet = false
                }
            }
            .onDisappear {
                resetOnDisappear()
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
            hasReport: onReport != nil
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

    private var isCurrentMoreSession: Bool {
        !PlayerMoreSheetPolicy.shouldDismissForInvalidation(
            isPresented: isMorePresented,
            isAdmitted: isCurrentSession(activeSession)
        )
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
            || showChapterSheet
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

    private func isCurrentSession(_ session: MoreSessionSnapshot?) -> Bool {
        guard let session, isCurrentMenu else { return false }
        return screenLease == session.screenLease
            && presentationReceipt == session.receipt
            && fullscreenHostIdentity == session.hostIdentity
            && player.loadGeneration == session.loadGeneration
            && player.currentSource == session.streamSource
    }

    // MARK: - Actions & Follow-Up Transitions

    private func openMoreSheet() {
        guard isCurrentMenu, let screenLease else { return }
        activeSession = MoreSessionSnapshot(
            screenLease: screenLease,
            receipt: presentationReceipt,
            hostIdentity: fullscreenHostIdentity,
            loadGeneration: player.loadGeneration,
            streamSource: player.currentSource
        )
        pendingFollowUp = nil
        player.setDanmakuSettingsHold(true)
        isMorePresented = true
    }

    private func scheduleFollowUp(_ action: PlayerMoreFollowUpAction) {
        guard let session = activeSession, isCurrentSession(session) else {
            invalidateMoreSession()
            return
        }
        pendingFollowUp = PendingFollowUp(action: action, session: session)
        isMorePresented = false
    }

    private func handleMoreSheetDismiss() {
        let queued = pendingFollowUp
        pendingFollowUp = nil
        activeSession = nil

        let admittedAction = PlayerMoreSheetPolicy.shouldExecuteFollowUp(
            queued?.action,
            isAdmitted: isCurrentSession(queued?.session)
        )
        if let action = admittedAction {
            executeFollowUp(action)
        } else if PlayerMoreSheetPolicy.shouldReleaseHoldOnMoreDismiss(
            pendingFollowUp: nil,
            hasActiveOwnedSubSheet: hasActiveOwnedSubSheet
        ) {
            releaseHoldIfOwned()
        }
    }

    private func executeFollowUp(_ action: PlayerMoreFollowUpAction) {
        if !action.preservesControlsHoldDuringHandoff {
            releaseHoldIfOwned()
        }
        switch action {
        case .switchToStandardView:
            portraitConfig?.onSwitchToStandardView()
        case .detailsAndEpisodes:
            portraitConfig?.onOpenDetails?()
        case .createGIF:
            if let request = PlayerMoreGIFCreatorRequest.capture(from: player) {
                player.setDanmakuSettingsHold(true)
                gifCreatorRequest = request
            } else {
                releaseHoldIfOwned()
            }
        case .castToTV:
            if let onCast {
                onCast()
            } else {
                PlayerCastingController.shared.presentPicker()
            }
        case .subtitles:
            if let onSubtitleSettings {
                onSubtitleSettings()
            } else {
                player.setDanmakuSettingsHold(true)
                subtitleSheetPresented = true
            }
        case .videoEnhancement:
            if let scope = currentEnhancementScope,
               experiments.isCurrentAccess(scope.access) {
                player.setDanmakuSettingsHold(true)
                enhancementPresentation = PlayerVideoEnhancementPresentation(scope: scope)
            } else {
                releaseHoldIfOwned()
            }
        case .equalizer:
            if let identity = player.equalizerPresentationIdentity,
               let access = experiments.captureAccess(.equalizer),
               let screenLease,
               identity.owner == screenLease,
               experiments.isCurrentAccess(access) {
                player.setDanmakuSettingsHold(true)
                equalizerPresentation = EqualizerPresentation(
                    identity: identity,
                    access: access,
                    screenLease: screenLease,
                    receipt: presentationReceipt,
                    hostIdentity: fullscreenHostIdentity
                )
            } else {
                releaseHoldIfOwned()
            }
        case .chapters:
            if !player.videoChapters.isEmpty {
                player.setDanmakuSettingsHold(true)
                showChapterSheet = true
            } else {
                releaseHoldIfOwned()
            }
        case .danmakuSettings:
            if let onDanmakuSettings {
                onDanmakuSettings()
            } else {
                releaseHoldIfOwned()
            }
        case .sponsorBlock:
            onSponsorBlock?()
        case .download:
            onDownload?()
        case .hideVideo:
            onHideVideo?()
        case .blockOwner:
            onBlockOwner?()
        case .report:
            onReport?()
        }
    }

    private func handleOwnedSubSheetDismiss() {
        if !PlayerMoreSheetPolicy.shouldHoldControls(
            isMorePresented: isMorePresented,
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

    private func invalidateMoreSession() {
        pendingFollowUp = nil
        activeSession = nil
        if isMorePresented {
            isMorePresented = false
        }
        if !hasActiveOwnedSubSheet {
            releaseHoldIfOwned()
        }
    }

    private func resetOnDisappear() {
        let hadAnyPresentation = isMorePresented || hasActiveOwnedSubSheet
        pendingFollowUp = nil
        activeSession = nil
        isMorePresented = false
        equalizerPresentation = nil
        enhancementPresentation = nil
        gifCreatorRequest = nil
        showChapterSheet = false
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

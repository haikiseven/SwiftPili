import SwiftUI

struct SettingsPlaybackBehaviorView: View {
    @State private var wifiQuality = PlayerPlaybackPreferences.wifiQuality
    @State private var cellularQuality = PlayerPlaybackPreferences.cellularQuality
    @State private var wifiAudioQuality = PlayerPlaybackPreferences.wifiAudioQuality
    @State private var cellularAudioQuality = PlayerPlaybackPreferences.cellularAudioQuality
    @State private var playbackOrder = PlayerViewModel.shared.playbackOrder
    @State private var portraitVideoMode = PlayerPlaybackPreferences.portraitVideoMode
    @State private var backgroundAudio = PlayerPlaybackPreferences.backgroundAudioEnabled
    @State private var pictureInPicture = PlayerPlaybackPreferences.pictureInPictureEnabled
    @State private var inAppMiniPlayer = PlayerPlaybackPreferences.inAppMiniPlayerEnabled
    @State private var resumePlayback = PlayerPlaybackPreferences.resumePlayback
    @State private var animeSkipIntroOutro = PlayerPlaybackPreferences.animeSkipIntroOutro
    @State private var highEnergyBarEnabled = PlayerPlaybackPreferences.highEnergyBarEnabled
    @State private var loadingDisplayMode = PlayerPlaybackPreferences.loadingDisplayMode
    @State private var speedCapsulePersistence = PlayerPlaybackPreferences.speedCapsulePersistence
    @State private var aiVideoSummaryEnabled = PlayerPlaybackPreferences.aiVideoSummaryEnabled

    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage(PlayerPlaybackPreferences.speedCapsulePersistenceKey) private var speedCapsulePersistenceRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

    var body: some View {
        List {
            Group {
                defaultQualitySection
                playbackBehaviorSection
                backgroundAndWindowsSection
                playerInterfaceSection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.playbackBehavior.titleKey)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reloadState)
    }

    private func reloadState() {
        wifiQuality = PlayerPlaybackPreferences.wifiQuality
        cellularQuality = PlayerPlaybackPreferences.cellularQuality
        wifiAudioQuality = PlayerPlaybackPreferences.wifiAudioQuality
        cellularAudioQuality = PlayerPlaybackPreferences.cellularAudioQuality
        playbackOrder = PlayerViewModel.shared.playbackOrder
        portraitVideoMode = PlayerPlaybackPreferences.portraitVideoMode
        backgroundAudio = PlayerPlaybackPreferences.backgroundAudioEnabled
        pictureInPicture = PlayerPlaybackPreferences.pictureInPictureEnabled
        inAppMiniPlayer = PlayerPlaybackPreferences.inAppMiniPlayerEnabled
        resumePlayback = PlayerPlaybackPreferences.resumePlayback
        animeSkipIntroOutro = PlayerPlaybackPreferences.animeSkipIntroOutro
        highEnergyBarEnabled = PlayerPlaybackPreferences.highEnergyBarEnabled
        loadingDisplayMode = PlayerPlaybackPreferences.loadingDisplayMode
        speedCapsulePersistence = PlayerPlaybackPreferences.speedCapsulePersistence
        aiVideoSummaryEnabled = PlayerPlaybackPreferences.aiVideoSummaryEnabled
    }
}

private extension SettingsPlaybackBehaviorView {
    var defaultQualitySection: some View {
        Section("Default Quality") {
            qualityPicker(
                title: "Wi-Fi Quality",
                icon: "wifi",
                selection: $wifiQuality,
                isWiFi: true
            )
            qualityPicker(
                title: "Cellular Quality",
                icon: "antenna.radiowaves.left.and.right",
                selection: $cellularQuality,
                isWiFi: false
            )
            audioQualityPicker(
                title: "Wi-Fi Audio Quality",
                icon: "waveform",
                selection: $wifiAudioQuality,
                onSelect: { PlayerPlaybackPreferences.wifiAudioQuality = $0 }
            )
            audioQualityPicker(
                title: "Cellular Audio Quality",
                icon: "waveform.badge.minus",
                selection: $cellularAudioQuality,
                onSelect: { PlayerPlaybackPreferences.cellularAudioQuality = $0 }
            )
        }
    }

    var playbackBehaviorSection: some View {
        Section("Playback Behavior") {
            Picker(selection: Binding(
                get: { playbackOrder },
                set: { newValue in
                    playbackOrder = newValue
                    PlayerViewModel.shared.playbackOrder = newValue
                }
            )) {
                ForEach(PlaybackOrder.allCases, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            } label: {
                settingsLabel("When Playback Ends", symbol: "repeat")
            }

            Picker(selection: Binding(
                get: { portraitVideoMode },
                set: { newValue in
                    portraitVideoMode = newValue
                    PlayerPlaybackPreferences.portraitVideoMode = newValue
                }
            )) {
                ForEach(PortraitVideoPresentationMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            } label: {
                settingsLabel("Portrait Video Mode", symbol: "rectangle.portrait.arrowtriangle.2.outward")
            }

            Toggle(isOn: Binding(
                get: { resumePlayback },
                set: { newValue in
                    resumePlayback = newValue
                    PlayerPlaybackPreferences.resumePlayback = newValue
                }
            )) {
                settingsLabel("Resume Last Position", symbol: "clock.arrow.circlepath")
            }

            Toggle(isOn: Binding(
                get: { animeSkipIntroOutro },
                set: { newValue in
                    animeSkipIntroOutro = newValue
                    PlayerPlaybackPreferences.animeSkipIntroOutro = newValue
                }
            )) {
                settingsLabel("Skip Anime Intro & Outro", symbol: "forward.frame")
            }
        }
    }

    var backgroundAndWindowsSection: some View {
        Section("Background & Windows") {
            Toggle(isOn: Binding(
                get: { backgroundAudio },
                set: { newValue in
                    backgroundAudio = newValue
                    PlayerPlaybackPreferences.backgroundAudioEnabled = newValue
                    PlayerViewModel.shared.applyPlaybackContinuationSettings()
                }
            )) {
                settingsLabel("Background Audio", symbol: "speaker.wave.2")
            }

            Toggle(isOn: Binding(
                get: { pictureInPicture },
                set: { newValue in
                    pictureInPicture = newValue
                    PlayerPlaybackPreferences.pictureInPictureEnabled = newValue
                    PlayerViewModel.shared.applyPlaybackContinuationSettings()
                }
            )) {
                settingsLabel("Picture in Picture", symbol: "pip")
            }
            .disabled(!backgroundAudio)

            Toggle(isOn: Binding(
                get: { inAppMiniPlayer },
                set: { newValue in
                    inAppMiniPlayer = newValue
                    PlayerPlaybackPreferences.inAppMiniPlayerEnabled = newValue
                    if !newValue {
                        PlayerViewModel.shared.dismissMiniPlayer()
                    }
                }
            )) {
                Label {
                    Text("In-App Mini Player")
                } icon: {
                    SettingsIcon(symbol: "rectangle.inset.bottomright.filled", tint: Color.biliAccent)
                }
            }
        }
    }

    var playerInterfaceSection: some View {
        Section("Player Interface") {
            Toggle(isOn: Binding(
                get: { highEnergyBarEnabled },
                set: { newValue in
                    highEnergyBarEnabled = newValue
                    PlayerPlaybackPreferences.highEnergyBarEnabled = newValue
                }
            )) {
                settingsLabel("High-Energy Progress Bar", symbol: "waveform.path.ecg")
            }

            Picker(selection: Binding(
                get: {
                    _ = loadingDisplayMode
                    _ = loadingDisplayModeRaw
                    _ = legacyShowNetworkSpeed
                    return PlayerPlaybackPreferences.loadingDisplayMode
                },
                set: { newValue in
                    loadingDisplayMode = newValue
                    PlayerPlaybackPreferences.loadingDisplayMode = newValue
                }
            )) {
                ForEach(PlayerLoadingDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            } label: {
                settingsLabel("Loading & Speed Display", symbol: "speedometer")
            }

            if PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule {
                Picker(selection: Binding(
                    get: {
                        _ = speedCapsulePersistence
                        _ = speedCapsulePersistenceRaw
                        return PlayerPlaybackPreferences.speedCapsulePersistence
                    },
                    set: { newValue in
                        speedCapsulePersistence = newValue
                        PlayerPlaybackPreferences.speedCapsulePersistence = newValue
                    }
                )) {
                    ForEach(PlayerSpeedCapsulePersistence.allCases) { option in
                        Text(option.label).tag(option)
                    }
                } label: {
                    settingsLabel("Speed Capsule Visibility", symbol: "capsule.portrait")
                }
            }

            Toggle(isOn: Binding(
                get: { aiVideoSummaryEnabled },
                set: { newValue in
                    aiVideoSummaryEnabled = newValue
                    PlayerPlaybackPreferences.aiVideoSummaryEnabled = newValue
                }
            )) {
                settingsLabel("AI Video Summary", symbol: "sparkles")
            }
        }
    }

    func qualityPicker(
        title: LocalizedStringKey,
        icon: String,
        selection: Binding<Int>,
        isWiFi: Bool
    ) -> some View {
        NavigationLink {
            QualityPickerView(
                title: title,
                selectedQuality: selection,
                onSelect: { quality in
                    if isWiFi {
                        PlayerPlaybackPreferences.wifiQuality = quality
                    } else {
                        PlayerPlaybackPreferences.cellularQuality = quality
                    }
                }
            )
        } label: {
            LabeledContent {
                Text(PlayerViewModel.qualityMap[selection.wrappedValue] ?? "\(selection.wrappedValue)")
            } label: {
                settingsLabel(title, symbol: icon)
            }
        }
    }

    func audioQualityPicker(
        title: LocalizedStringKey,
        icon: String,
        selection: Binding<AudioQualityTier>,
        onSelect: @escaping (AudioQualityTier) -> Void
    ) -> some View {
        NavigationLink {
            AudioQualityPickerView(
                title: title,
                selectedTier: selection,
                onSelect: onSelect
            )
        } label: {
            LabeledContent {
                Text(selection.wrappedValue.label)
            } label: {
                settingsLabel(title, symbol: icon)
            }
        }
    }

    func settingsLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol: symbol)
        }
    }
}

// MARK: - Quick Default Video Quality View

struct DefaultVideoQualityQuickView: View {
    @Binding var wifiQuality: Int
    @Binding var cellularQuality: Int

    var body: some View {
        List {
            Section("Default Video Quality") {
                NavigationLink {
                    QualityPickerView(
                        title: "Wi-Fi Quality",
                        selectedQuality: $wifiQuality,
                        onSelect: { PlayerPlaybackPreferences.wifiQuality = $0 }
                    )
                } label: {
                    LabeledContent {
                        Text(PlayerViewModel.qualityMap[wifiQuality] ?? "\(wifiQuality)")
                    } label: {
                        Label {
                            Text("Wi-Fi Quality")
                        } icon: {
                            SettingsIcon(symbol: "wifi")
                        }
                    }
                }

                NavigationLink {
                    QualityPickerView(
                        title: "Cellular Quality",
                        selectedQuality: $cellularQuality,
                        onSelect: { PlayerPlaybackPreferences.cellularQuality = $0 }
                    )
                } label: {
                    LabeledContent {
                        Text(PlayerViewModel.qualityMap[cellularQuality] ?? "\(cellularQuality)")
                    } label: {
                        Label {
                            Text("Cellular Quality")
                        } icon: {
                            SettingsIcon(symbol: "antenna.radiowaves.left.and.right")
                        }
                    }
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle("Default Video Quality")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Quality Pickers

struct QualityPickerView: View {
    let title: LocalizedStringKey
    @Binding var selectedQuality: Int
    let onSelect: (Int) -> Void

    var body: some View {
        List {
            Section {
                ForEach(PlayerViewModel.selectableQualities, id: \.id) { quality in
                    qualityRow(quality)
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func qualityRow(_ quality: (id: Int, desc: String)) -> some View {
        let isSelected = quality.id == selectedQuality
        return Button {
            selectedQuality = quality.id
            onSelect(quality.id)
        } label: {
            HStack(spacing: AppSpacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(quality.desc)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(qualityNote(quality.id))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func qualityNote(_ qualityID: Int) -> String {
        switch qualityID {
        case 127, 126, 125, 120, 116, 112: return String(localized: "Requires VIP")
        case 80, 74: return String(localized: "Requires login")
        case 64, 32, 16: return String(localized: "Free")
        default: return ""
        }
    }
}

struct AudioQualityPickerView: View {
    let title: LocalizedStringKey
    @Binding var selectedTier: AudioQualityTier
    let onSelect: (AudioQualityTier) -> Void

    var body: some View {
        List {
            Section {
                ForEach(AudioQualityTier.byRankDescending, id: \.self) { tier in
                    tierRow(tier)
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tierRow(_ tier: AudioQualityTier) -> some View {
        let isSelected = tier == selectedTier
        return Button {
            selectedTier = tier
            onSelect(tier)
        } label: {
            HStack(spacing: AppSpacing.m) {
                Text(tier.label)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.biliAccent)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

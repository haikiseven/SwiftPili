import SwiftUI

struct SettingsAVHapticsView: View {
    private let experiments = ExperimentalSettingsStore.shared

    @State private var interactionHapticsEnabled = PlayerHapticsManager.shared.interactionHapticsEnabled
    @State private var dynamicVideoHapticsEnabled = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled

    var body: some View {
        List {
            Group {
                if experiments.isAllowed(.equalizer) || experiments.isAllowed(.videoEnhancement) {
                    audioAndVideoSection
                }
                hapticsSection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.avHaptics.titleKey)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reloadHapticsState)
    }

    private func reloadHapticsState() {
        interactionHapticsEnabled = PlayerHapticsManager.shared.interactionHapticsEnabled
        dynamicVideoHapticsEnabled = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
    }
}

private extension SettingsAVHapticsView {
    var audioAndVideoSection: some View {
        Section("Audio & Video Enhancement") {
            if experiments.isAllowed(.equalizer) {
                NavigationLink {
                    SettingsEqualizerView()
                } label: {
                    LabeledContent {
                        Text(PlayerEqualizerDisplay.summary(for: PlayerViewModel.shared.equalizerConfiguration))
                    } label: {
                        settingsLabel("Equalizer", symbol: "slider.vertical.3")
                    }
                }
            }

            if experiments.isAllowed(.videoEnhancement) {
                NavigationLink {
                    VideoEnhancementSettingsView(access: experiments.captureAccess(.videoEnhancement))
                } label: {
                    LabeledContent {
                        Text(videoEnhancementSummary)
                    } label: {
                        settingsLabel("Video Enhancement", symbol: "sparkles.tv")
                    }
                }
            }
        }
    }

    var hapticsSection: some View {
        Section("Haptics") {
            Toggle(isOn: Binding(
                get: {
                    _ = interactionHapticsEnabled
                    return PlayerHapticsManager.shared.interactionHapticsEnabled
                },
                set: { newValue in
                    interactionHapticsEnabled = newValue
                    PlayerPlaybackPreferences.interactionHapticsEnabled = newValue
                    PlayerHapticsManager.shared.interactionHapticsEnabled = newValue
                    if let player = PlayerViewModel.existingShared {
                        PlayerHapticsManager.shared.syncPlaybackState(player: player)
                    }
                }
            )) {
                settingsLabel("Haptic Feedback", symbol: "iphone.radiowaves.left.and.right")
            }

            Toggle(isOn: Binding(
                get: {
                    _ = dynamicVideoHapticsEnabled
                    return PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
                },
                set: { newValue in
                    dynamicVideoHapticsEnabled = newValue
                    PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = newValue
                    PlayerHapticsManager.shared.dynamicVideoHapticsEnabled = newValue
                    if let player = PlayerViewModel.existingShared {
                        PlayerHapticsManager.shared.syncPlaybackState(player: player)
                    }
                }
            )) {
                settingsLabel("Dynamic Video Haptics", symbol: "waveform.path")
            }
        }
    }

    var videoEnhancementSummary: String {
        let srMode = experiments.videoEnhancementDefaultSRMode
        let frcEnabled = experiments.videoEnhancementDefaultFrameInterpolation
        switch (srMode, frcEnabled) {
        case (.off, false):
            return String(localized: "Off")
        case (.off, true):
            return String(localized: "FRC")
        case (_, false):
            return srMode.shortLabel
        case (_, true):
            return "\(srMode.shortLabel) + \(String(localized: "FRC"))"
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

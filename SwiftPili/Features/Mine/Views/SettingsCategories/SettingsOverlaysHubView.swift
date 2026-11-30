import SwiftUI

struct SettingsOverlaysHubView: View {
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var danmakuEnabled = false
    private let subtitlePreferences = SubtitleStylePreferences.shared
    private let sponsorBlock = SponsorBlockManager.shared

    var body: some View {
        List {
            Section("Overlays") {
                NavigationLink {
                    DanmakuSettingsView()
                } label: {
                    LabeledContent {
                        Text(danmakuEnabled ? "On" : "Off")
                    } label: {
                        settingsLabel("Danmaku", symbol: "bubble.left.and.text.bubble.right")
                    }
                }

                NavigationLink {
                    SubtitleSettingsView()
                } label: {
                    LabeledContent {
                        Text(subtitleStatusSummary)
                    } label: {
                        settingsLabel("Subtitles", symbol: "captions.bubble")
                    }
                }

                NavigationLink {
                    SponsorBlockSettingsView()
                } label: {
                    LabeledContent {
                        Text(sponsorBlock.isEnabled ? "On" : "Off")
                    } label: {
                        settingsLabel("SponsorBlock", symbol: "shield.lefthalf.filled")
                    }
                }
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.overlaysHub.titleKey)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var subtitleStatusSummary: LocalizedStringKey {
        subtitlePreferences.hasAutoSubtitleBehaviorEnabled ? "Auto" : "Manual"
    }

    private func settingsLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol: symbol)
        }
    }
}

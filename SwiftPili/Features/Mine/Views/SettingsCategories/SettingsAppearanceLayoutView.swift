import SwiftUI

struct SettingsAppearanceLayoutView: View {
    private let experiments = ExperimentalSettingsStore.shared

    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @AppStorage(HomeLayoutMode.storageKey) private var homeLayoutRaw = HomeLayoutMode.grid.rawValue
    @AppStorage(DetailStagePreferences.startsInStageKey) private var detailStartsInStage = false
    @AppStorage("share_card_style") private var shareCardStyleRaw = ShareCardStyle.ambientDark.rawValue
    @AppStorage("share_card_includes_desc") private var shareCardIncludesDesc = true

    @State private var coverAspect = CoverAspect.current
    @State private var coverDisplay = CoverDisplayMode.current
    @State private var showCustomizeChannels = false

    var body: some View {
        List {
            Group {
                themeSection
                layoutSection
                shareCardSection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.appearanceLayout.titleKey)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reloadCoverPreferences)
        .sheet(isPresented: $showCustomizeChannels) {
            HomeChannelCustomizeSheet()
        }
    }

    private func reloadCoverPreferences() {
        coverAspect = CoverAspect.current
        coverDisplay = CoverDisplayMode.current
    }
}

private extension SettingsAppearanceLayoutView {
    var themeSection: some View {
        Section("Theme & Appearance") {
            Picker(selection: $appearanceRaw) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            } label: {
                settingsLabel("Appearance Mode", symbol: "circle.lefthalf.filled")
            }

            NavigationLink {
                ColorSettingsView()
            } label: {
                LabeledContent {
                    accentPreview
                } label: {
                    settingsLabel("Color", symbol: "paintpalette")
                }
            }

            Toggle(isOn: Binding(
                get: { experiments.ambientModeEnabled },
                set: { _ = experiments.setAmbientModeEnabled($0) }
            )) {
                settingsLabel("Ambient Mode", symbol: "sun.haze")
            }
        }
    }

    var accentPreview: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AccentStore.shared.theme?.color ?? Color.accentColor)
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: AppStroke.hairlineWidth)
                )
                .frame(width: 11, height: 11)
            if let theme = AccentStore.shared.theme {
                Text(LocalizedStringKey(theme.rawValue))
            } else {
                Text("System (accent)")
            }
        }
    }

    var layoutSection: some View {
        Section("Feed & Layout") {
            Picker(selection: $homeLayoutRaw) {
                ForEach(HomeLayoutMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            } label: {
                settingsLabel("Homepage Layout", symbol: "square.grid.2x2")
            }

            Button {
                showCustomizeChannels = true
            } label: {
                LabeledContent {
                    Text(String(format: String(localized: "%lld visible"), HomeChannelPreferences.shared.visibleSections.count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } label: {
                    settingsLabel("Customize Home Channels", symbol: "slider.horizontal.3")
                        .foregroundStyle(.primary)
                }
            }
            .buttonStyle(.plain)

            if DeviceCapability.supportsPadDetailSplit {
                Picker(selection: $detailStartsInStage) {
                    Text("Hero First").tag(false)
                    Text("Direct Stage").tag(true)
                } label: {
                    settingsLabel("iPad Detail Layout", symbol: "rectangle.split.2x1")
                }
            }

            Picker(selection: Binding(
                get: { coverAspect },
                set: { newValue in
                    coverAspect = newValue
                    CoverAspect.current = newValue
                    CoverPresentationStore.shared.reload()
                }
            )) {
                ForEach(CoverAspect.allCases) { option in
                    Text(option.label).tag(option)
                }
            } label: {
                settingsLabel("Cover Aspect", symbol: "rectangle.on.rectangle")
            }

            Picker(selection: Binding(
                get: { coverDisplay },
                set: { newValue in
                    coverDisplay = newValue
                    CoverDisplayMode.current = newValue
                    CoverPresentationStore.shared.reload()
                }
            )) {
                ForEach(CoverDisplayMode.allCases) { option in
                    Text(option.label).tag(option)
                }
            } label: {
                settingsLabel("Cover Display", symbol: "aspectratio")
            }
        }
    }

    var shareCardSection: some View {
        Section("Share Card") {
            Picker(selection: Binding(
                get: { ShareCardStyle(rawValue: shareCardStyleRaw) ?? .ambientDark },
                set: { shareCardStyleRaw = $0.rawValue }
            )) {
                ForEach(ShareCardStyle.allCases) { style in
                    Text(style.labelKey).tag(style)
                }
            } label: {
                settingsLabel("Share Card Style", symbol: "rectangle.portrait.on.rectangle.portrait.angled")
            }

            Toggle(isOn: $shareCardIncludesDesc) {
                settingsLabel("Include Intro on Share Card", symbol: "text.alignleft")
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

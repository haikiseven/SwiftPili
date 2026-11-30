import SwiftUI

struct SettingsNetworkStorageView: View {
    @AppMotion private var motion
    private let experiments = ExperimentalSettingsStore.shared

    @State private var hardwareDecode = PlayerPlaybackPreferences.hardwareDecodeEnabled
    @State private var preferredCodec = PlayerPlaybackPreferences.preferredCodec
    @State private var preloadStrategy = PlayerPlaybackPreferences.preloadStrategy
    @State private var smartCDNEnabled = SmartCDNSelector.isEnabled
    @State private var currentCDNLabel = CDNService.current.label
    @State private var cacheSize = "…"
    @State private var showClearConfirm = false
    @State private var toast: ToastMessage?
    @State private var toastDismissTask: Task<Void, Never>?

    @AppStorage(MultiConnectionFeatureGate.defaultsKey) private var multiConnectionEnabled = false
    @AppStorage(MultiConnectionFeatureGate.cellularDefaultsKey) private var multiConnectionCellularEnabled = false
    @AppStorage(DownloadNetworkPolicy.cellularSettingsKey) private var downloadOverCellular = true
    @AppStorage(DownloadNetworkPolicy.multiConnectionSettingsKey) private var multiConnectionDownloads = true
    @AppStorage(CacheManager.sizeLimitKey) private var cacheLimitMB = 500

    var body: some View {
        configuredList
            .onAppear(perform: reloadNetworkState)
            .onDisappear { toastDismissTask?.cancel() }
            .task { await refreshCacheSize() }
            .overlay(alignment: .bottom) { toastOverlay }
    }

    private var configuredList: some View {
        List {
            Group {
                networkAndDeliverySection
                decodingAndEngineSection
                downloadsAndStorageSection
            }
            .listRowBackground(AppFill.card)
        }
        .readableFormWidth(.ambientBrowse)
        .accentContentBoundary()
        .navigationTitle(SettingsCategory.networkStorage.titleKey)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var toastOverlay: some View {
        ZStack {
            if let toast {
                ToastView(message: toast)
                    .padding(.bottom, 24)
            }
        }
        .animation(motion.feedbackAnimation(normal: .spring(duration: 0.3)), value: toast)
    }

    private func reloadNetworkState() {
        hardwareDecode = PlayerPlaybackPreferences.hardwareDecodeEnabled
        preferredCodec = PlayerPlaybackPreferences.preferredCodec
        preloadStrategy = PlayerPlaybackPreferences.preloadStrategy
        smartCDNEnabled = SmartCDNSelector.isEnabled
        currentCDNLabel = CDNService.current.label
    }

    private func refreshCacheSize() async {
        let bytes = await CacheManager.currentDiskUsage()
        cacheSize = CacheManager.format(bytes)
    }

    private func showNextVideoNotice() {
        toastDismissTask?.cancel()
        toast = ToastMessage(text: String(localized: "Applies to the next video"), style: .success)
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}

private extension SettingsNetworkStorageView {
    var networkAndDeliverySection: some View {
        Section("Network & Delivery") {
            NavigationLink {
                CDNSettingsView()
            } label: {
                LabeledContent {
                    if smartCDNEnabled {
                        Text("Smart CDN")
                    } else {
                        Text(currentCDNLabel)
                    }
                } label: {
                    settingsLabel("CDN Settings", symbol: "server.rack")
                }
            }

            Picker(selection: Binding(
                get: { preloadStrategy },
                set: { newValue in
                    preloadStrategy = newValue
                    PlayerPlaybackPreferences.preloadStrategy = newValue
                }
            )) {
                ForEach(PlayerPlaybackPreferences.PreloadStrategy.allCases, id: \.self) { strategy in
                    Text(strategy.label).tag(strategy)
                }
            } label: {
                settingsLabel("Preload Strategy", symbol: "arrow.down.circle.dotted")
            }

            Toggle(isOn: Binding(
                get: { multiConnectionEnabled },
                set: { newValue in
                    multiConnectionEnabled = newValue
                    PlayerViewModel.shared.refreshMultiConnectionQuiet()
                    if newValue { showNextVideoNotice() }
                }
            )) {
                settingsLabel("Parallel Connections", symbol: "arrow.triangle.branch")
            }

            Toggle(isOn: Binding(
                get: { multiConnectionCellularEnabled },
                set: { newValue in
                    multiConnectionCellularEnabled = newValue
                    PlayerViewModel.shared.refreshMultiConnectionQuiet()
                    if newValue { showNextVideoNotice() }
                }
            )) {
                settingsLabel("Use on Cellular", symbol: "antenna.radiowaves.left.and.right")
            }
            .disabled(!multiConnectionEnabled)
        }
    }

    var decodingAndEngineSection: some View {
        Section("Decoding & Engine") {
            Toggle(isOn: Binding(
                get: { hardwareDecode },
                set: { newValue in
                    hardwareDecode = newValue
                    PlayerPlaybackPreferences.hardwareDecodeEnabled = newValue
                }
            )) {
                settingsLabel("Hardware Decoding", symbol: "cpu")
            }

            Picker(selection: Binding(
                get: { preferredCodec },
                set: { newValue in
                    preferredCodec = newValue
                    PlayerPlaybackPreferences.preferredCodec = newValue
                }
            )) {
                ForEach(VideoCodecPreference.allCases, id: \.self) { codec in
                    Text(codec.label).tag(codec)
                }
            } label: {
                settingsLabel("Preferred Codec", symbol: "film")
            }

            Toggle(isOn: Binding(
                get: { experiments.decoderPrewarmEnabled },
                set: { _ = experiments.setDecoderPrewarmEnabled($0) }
            )) {
                settingsLabel("Prewarm Decoder", symbol: "bolt.badge.clock")
            }
        }
    }

    var downloadsAndStorageSection: some View {
        Section("Downloads & Storage") {
            Toggle(isOn: $multiConnectionDownloads) {
                settingsLabel("Multi-Connection Downloads", symbol: "arrow.triangle.branch")
            }

            Toggle(isOn: $downloadOverCellular) {
                settingsLabel("Download over Cellular", symbol: "arrow.down.circle")
            }

            LabeledContent {
                Text(cacheSize)
                    .monospacedDigit()
            } label: {
                settingsLabel("Cached Data", symbol: "internaldrive")
            }

            Picker(selection: $cacheLimitMB) {
                Text("100 MB").tag(100)
                Text("250 MB").tag(250)
                Text("500 MB").tag(500)
                Text("1 GB").tag(1024)
                Text("Unlimited").tag(0)
            } label: {
                settingsLabel("Max Cache Size", symbol: "gauge.with.needle")
            }
            .onChange(of: cacheLimitMB) {
                CacheManager.apply()
            }

            clearCacheButton
        }
    }

    var clearCacheButton: some View {
        Button(role: .destructive) {
            showClearConfirm = true
        } label: {
            Label {
                Text("Clear Cache")
                    .foregroundStyle(.red)
            } icon: {
                SettingsIcon(symbol: "trash", tint: .red)
            }
        }
        .confirmationDialog(
            "Clear all cached images and data?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Cache", role: .destructive) {
                Task {
                    await CacheManager.clearAll()
                    await refreshCacheSize()
                }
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

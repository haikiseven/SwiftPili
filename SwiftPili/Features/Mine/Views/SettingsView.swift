import SwiftUI

struct SettingsView: View {
    private let experiments = ExperimentalSettingsStore.shared

    @State private var searchText = ""
    @State private var wifiQuality = PlayerPlaybackPreferences.wifiQuality
    @State private var cellularQuality = PlayerPlaybackPreferences.cellularQuality
    @State private var playbackOrder = PlayerViewModel.shared.playbackOrder
    @State private var interactionHapticsEnabled = PlayerHapticsManager.shared.interactionHapticsEnabled
    @State private var dynamicVideoHapticsEnabled = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
    @State private var smartCDNEnabled = SmartCDNSelector.isEnabled
    @State private var currentCDNLabel = CDNService.current.label
    @State private var preferredCodec = PlayerPlaybackPreferences.preferredCodec
    @State private var cacheSize = "…"
    @State private var showClearConfirm = false

    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @AppStorage(HomeLayoutMode.storageKey) private var homeLayoutRaw = HomeLayoutMode.grid.rawValue
    @AppStorage("share_card_style") private var shareCardStyleRaw = ShareCardStyle.ambientDark.rawValue
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var danmakuEnabled = false
    @AppStorage("debug_logging_enabled") private var debugLogging = false

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearchText.isEmpty
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchCatalog.search(trimmedSearchText)
    }

    private var appearanceMode: AppearanceMode {
        AppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        searchableList
            .overlay { emptySearchOverlay }
            .onAppear(perform: reloadSummaryState)
            .task { await refreshCacheSize() }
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

    private var searchableList: some View {
        listContent
            .readableFormWidth(.ambientBrowse)
            .accentContentBoundary()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search settings")
            )
    }

    private var listContent: some View {
        List {
            Group {
                if isSearching {
                    searchResultsSection
                } else {
                    quickActionsSection
                    categoriesSection
                }
            }
            .listRowBackground(AppFill.card)
        }
    }

    @ViewBuilder
    private var emptySearchOverlay: some View {
        if isSearching, searchResults.isEmpty {
            ContentUnavailableView.search(text: trimmedSearchText)
        }
    }

    private func reloadSummaryState() {
        wifiQuality = PlayerPlaybackPreferences.wifiQuality
        cellularQuality = PlayerPlaybackPreferences.cellularQuality
        playbackOrder = PlayerViewModel.shared.playbackOrder
        interactionHapticsEnabled = PlayerHapticsManager.shared.interactionHapticsEnabled
        dynamicVideoHapticsEnabled = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
        smartCDNEnabled = SmartCDNSelector.isEnabled
        currentCDNLabel = CDNService.current.label
        preferredCodec = PlayerPlaybackPreferences.preferredCodec
        Task { await refreshCacheSize() }
    }

    private func refreshCacheSize() async {
        let bytes = await CacheManager.currentDiskUsage()
        cacheSize = CacheManager.format(bytes)
    }
}

// MARK: - Sections & Rows

private extension SettingsView {
    @ViewBuilder
    var searchResultsSection: some View {
        if !searchResults.isEmpty {
            Section("Matching Settings") {
                ForEach(searchResults) { entry in
                    NavigationLink {
                        destinationView(for: entry.category)
                    } label: {
                        searchResultRow(entry)
                    }
                }
            }
        }
    }

    var quickActionsSection: some View {
        Section("Quick Settings") {
            Picker(selection: $appearanceRaw) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            } label: {
                Label {
                    Text("Appearance")
                } icon: {
                    SettingsIcon(symbol: appearanceMode.icon, tint: .indigo)
                }
            }

            NavigationLink {
                DefaultVideoQualityQuickView(
                    wifiQuality: $wifiQuality,
                    cellularQuality: $cellularQuality
                )
            } label: {
                quickQualityRow
            }

            Button {
                showClearConfirm = true
            } label: {
                quickClearCacheRow
            }
            .buttonStyle(.plain)
        }
    }

    var quickQualityRow: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: "sparkles.rectangle.stack", tint: .blue)
                .frame(width: 26, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text("Default Video Quality")
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(verbatim: defaultQualitySummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    var quickClearCacheRow: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: "trash", tint: .red)
                .frame(width: 26, alignment: .center)
            Text("Clear Cache")
                .font(.body)
                .foregroundStyle(.primary)
            Spacer()
            Text(verbatim: cacheSize)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    var categoriesSection: some View {
        Section("All Settings") {
            ForEach(SettingsCategory.allCases) { category in
                NavigationLink {
                    destinationView(for: category)
                } label: {
                    categoryRow(category)
                }
            }
        }
    }

    func categoryRow(_ category: SettingsCategory) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: category.symbol, tint: category.iconTint)
                .frame(width: 26, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.titleKey)
                    .font(.body)
                    .foregroundStyle(.primary)
                let summary = categorySummary(for: category)
                if !summary.isEmpty {
                    Text(verbatim: summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    func searchResultRow(_ entry: SettingsSearchEntry) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: entry.symbol, tint: entry.category.iconTint)
                .frame(width: 26, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(entry.titleKey))
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(verbatim: entry.categoryBreadcrumb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    func destinationView(for category: SettingsCategory) -> some View {
        switch category {
        case .appearanceLayout:
            SettingsAppearanceLayoutView()
        case .playbackBehavior:
            SettingsPlaybackBehaviorView()
        case .overlaysHub:
            SettingsOverlaysHubView()
        case .avHaptics:
            SettingsAVHapticsView()
        case .communityPrivacy:
            SettingsCommunityPrivacyView()
        case .networkStorage:
            SettingsNetworkStorageView()
        case .diagnosticsAbout:
            SettingsDiagnosticsAboutView()
        }
    }
}

// MARK: - Live Category Summaries

private extension SettingsView {
    var defaultQualitySummary: String {
        let wifi = qualityLabel(for: wifiQuality)
        let cellular = qualityLabel(for: cellularQuality)
        return SettingsSummaryFormatter.join([
            "Wi-Fi \(wifi)",
            "\(String(localized: "Cellular")) \(cellular)",
        ])
    }

    func categorySummary(for category: SettingsCategory) -> String {
        switch category {
        case .appearanceLayout:
            return appearanceSummary
        case .playbackBehavior:
            return playbackSummary
        case .overlaysHub:
            return overlaysSummary
        case .avHaptics:
            return avHapticsSummary
        case .communityPrivacy:
            return communitySummary
        case .networkStorage:
            return networkStorageSummary
        case .diagnosticsAbout:
            return diagnosticsAboutSummary
        }
    }

    var appearanceSummary: String {
        let modeText: String = switch appearanceMode {
        case .system: String(localized: "Follow System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
        let accentText: String = if let theme = AccentStore.shared.theme {
            String(localized: String.LocalizationValue(theme.rawValue))
        } else {
            String(localized: "System (accent)")
        }
        let layoutText: String = switch HomeLayoutMode(rawValue: homeLayoutRaw) ?? .grid {
        case .grid: String(localized: "Grid")
        case .list: String(localized: "List")
        }
        let shareStyleText: String = switch ShareCardStyle(rawValue: shareCardStyleRaw) ?? .ambientDark {
        case .editorialLight: String(localized: "Light Card")
        case .ambientDark: String(localized: "Dark Glow")
        }
        return SettingsSummaryFormatter.join([modeText, accentText, layoutText, shareStyleText])
    }

    var playbackSummary: String {
        _ = loadingDisplayModeRaw
        _ = legacyShowNetworkSpeed
        let loadingMode = PlayerPlaybackPreferences.loadingDisplayMode
        return SettingsSummaryFormatter.join([
            "Wi-Fi \(qualityLabel(for: wifiQuality))",
            playbackOrder.label,
            loadingMode.label,
        ])
    }

    var overlaysSummary: String {
        let onText = String(localized: "On")
        let offText = String(localized: "Off")
        let danmakuText = "\(String(localized: "Danmaku")) \(danmakuEnabled ? onText : offText)"
        let subtitleStatus = SubtitleStylePreferences.shared.hasAutoSubtitleBehaviorEnabled
            ? String(localized: "Auto")
            : String(localized: "Manual")
        let subtitleText = "\(String(localized: "Subtitles")) \(subtitleStatus)"
        let sponsorText = "\(String(localized: "SponsorBlock")) \(SponsorBlockManager.shared.isEnabled ? onText : offText)"
        return SettingsSummaryFormatter.join([danmakuText, subtitleText, sponsorText])
    }

    var avHapticsSummary: String {
        var parts: [String] = []
        if experiments.isAllowed(.equalizer) {
            let eq = PlayerEqualizerDisplay.summary(for: PlayerViewModel.shared.equalizerConfiguration)
            parts.append("\(String(localized: "Equalizer")) \(eq)")
        }
        if experiments.isAllowed(.videoEnhancement) {
            parts.append("\(String(localized: "Video Enhancement")) \(videoEnhancementSummary)")
        }
        let hapticsActive = interactionHapticsEnabled || dynamicVideoHapticsEnabled
        let hapticsText = "\(String(localized: "Haptic Feedback")) \(hapticsActive ? String(localized: "On") : String(localized: "Off"))"
        parts.append(hapticsText)
        return SettingsSummaryFormatter.join(parts)
    }

    var communitySummary: String {
        let filterStore = LocalContentFilterStore.shared
        let localFilterValue: String
        if !filterStore.isEnabled {
            localFilterValue = String(localized: "Off")
        } else if filterStore.activeRuleCount > 0 {
            localFilterValue = "\(filterStore.activeRuleCount)"
        } else {
            localFilterValue = String(localized: "On")
        }
        let blockedCount = BlocklistManager.shared.blockedMids.count
        return SettingsSummaryFormatter.join([
            "\(String(localized: "Local Content Filter")) \(localFilterValue)",
            "\(String(localized: "AI Comment Filter")) \(aiCommentFilterSummary)",
            "\(String(localized: "Blocked Users")) \(blockedCount)",
        ])
    }

    var networkStorageSummary: String {
        let cdnText = smartCDNEnabled ? String(localized: "Smart CDN") : currentCDNLabel
        return SettingsSummaryFormatter.join([
            cdnText,
            preferredCodec.shortLabel,
            cacheSize,
        ])
    }

    var diagnosticsAboutSummary: String {
        var parts: [String] = []
        if debugLogging {
            parts.append("\(String(localized: "Debug Logging")) \(String(localized: "On"))")
        }
        if experiments.snapshot.masterEnabled {
            parts.append("\(String(localized: "Experimental Features")) \(String(localized: "On"))")
        }
        if let version = AppBuildInfo.current.version {
            parts.append("v\(version)")
        }
        return SettingsSummaryFormatter.join(parts)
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

    var aiCommentFilterSummary: String {
        guard experiments.isAllowed(.aiCommentFilter) else {
            return String(localized: "Off")
        }
        let config = experiments.commentAIFilter
        if config.rules.customThresholdOverride != nil {
            return "\(config.mode.localizedTitle) \(config.effectiveThreshold)%"
        }
        return config.sensitivity.localizedTitle
    }

    func qualityLabel(for qualityID: Int) -> String {
        PlayerViewModel.qualityMap[qualityID] ?? "\(qualityID)"
    }
}

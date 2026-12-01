import Foundation
import Testing
@testable import SwiftPili

@Suite("Settings Hub Catalog & Taxonomy")
struct SettingsCatalogAndTaxonomyTests {
    private static let forbiddenMiddleDot = "\u{00B7}"

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Seven canonical settings categories exist with complete metadata and coverage")
    func categoryTaxonomyCompleteness() {
        #expect(SettingsCategory.allCases.count == 7)
        #expect(SettingsCategory.allCases == [
            .appearanceLayout,
            .playbackBehavior,
            .overlaysHub,
            .avHaptics,
            .communityPrivacy,
            .networkStorage,
            .diagnosticsAbout,
        ])

        for category in SettingsCategory.allCases {
            #expect(!category.englishTitle.isEmpty)
            #expect(!category.chineseTitle.isEmpty)
            #expect(!category.symbol.isEmpty)
            #expect(!category.englishTitle.contains(Self.forbiddenMiddleDot))
            #expect(!category.chineseTitle.contains(Self.forbiddenMiddleDot))
            #expect(SettingsSearchCatalog.entries(in: category).count >= 3)
        }
    }

    @Test("All catalog entries have unique IDs and slash-separated breadcrumbs free of U+00B7")
    func catalogEntriesUniquenessAndSeparatorHygiene() {
        let entries = SettingsSearchCatalog.allEntries
        let uniqueIDs = Set(entries.map(\.id))
        #expect(uniqueIDs.count == entries.count)
        #expect(entries.count >= 45)

        for entry in entries {
            #expect(!entry.titleKey.isEmpty)
            #expect(!entry.chineseTitle.isEmpty)
            #expect(!entry.symbol.isEmpty)
            #expect(entry.categoryBreadcrumb.contains(" / "))
            #expect(entry.canonicalEnglishPath.contains(" / "))
            #expect(entry.canonicalChinesePath.contains(" / "))
            #expect(!entry.categoryBreadcrumb.contains(Self.forbiddenMiddleDot))
            #expect(!entry.canonicalEnglishPath.contains(Self.forbiddenMiddleDot))
            #expect(!entry.canonicalChinesePath.contains(Self.forbiddenMiddleDot))
        }
    }

    @Test("SettingsSummaryFormatter joins non-empty parts with slash separator and never U+00B7")
    func summaryFormatterJoinsCleanly() {
        #expect(SettingsSummaryFormatter.separator == " / ")
        let formatted = SettingsSummaryFormatter.join([
            "Wi-Fi 1080P60",
            nil,
            "",
            "   ",
            "Auto",
            "42 MB",
        ])
        #expect(formatted == "Wi-Fi 1080P60 / Auto / 42 MB")
        #expect(!formatted.contains(Self.forbiddenMiddleDot))
    }

    @Test("Search returns empty for blank queries and matches all core bilingual synonyms")
    func bilingualSynonymSearch() {
        #expect(SettingsSearchCatalog.search("").isEmpty)
        #expect(SettingsSearchCatalog.search("   \n\t ").isEmpty)

        let expectations: [(query: String, category: SettingsCategory, entryID: String?)] = [
            ("GIF", .appearanceLayout, "appearance.shareCardStyle"),
            ("海报", .appearanceLayout, "appearance.shareCardStyle"),
            ("震动", .avHaptics, "av.hapticFeedback"),
            ("超分", .avHaptics, "av.videoEnhancement"),
            ("补帧", .avHaptics, "av.videoEnhancement"),
            ("CDN", .networkStorage, "network.cdn"),
            ("倍速", .playbackBehavior, nil),
            ("HTTP/2", .diagnosticsAbout, "diagnostics.experiments"),
            ("http2", .diagnosticsAbout, "diagnostics.experiments"),
            ("硬解", .networkStorage, "network.hardwareDecode"),
            ("编码", .networkStorage, "network.preferredCodec"),
            ("缓存", .networkStorage, "network.cachedData"),
            ("弹幕", .overlaysHub, "overlays.danmaku"),
            ("字幕", .overlaysHub, "overlays.subtitles"),
            ("空降", .overlaysHub, "overlays.sponsorBlock"),
        ]

        for expectation in expectations {
            let results = SettingsSearchCatalog.search(expectation.query)
            #expect(!results.isEmpty, "Expected matches for query: \(expectation.query)")
            #expect(
                results.contains { $0.category == expectation.category },
                "Expected category \(expectation.category) for query: \(expectation.query)"
            )
            if let entryID = expectation.entryID {
                #expect(
                    results.contains { $0.id == entryID },
                    "Expected entry \(entryID) for query: \(expectation.query)"
                )
            }
        }

        let aiResults = SettingsSearchCatalog.search("AI")
        #expect(aiResults.contains { $0.id == "playback.aiSummary" })
        #expect(aiResults.contains { $0.id == "community.aiCommentFilter" })
    }

    @Test("Multi-token search intersects tokens and normalizes hyphens")
    func multiTokenAndHyphenNormalizedSearch() {
        let wifiQuality = SettingsSearchCatalog.search("wifi quality")
        #expect(wifiQuality.first?.id == "playback.wifiQuality")

        let aiComment = SettingsSearchCatalog.search("AI 评论")
        #expect(aiComment.first?.id == "community.aiCommentFilter")

        let shareCard = SettingsSearchCatalog.search("share card")
        #expect(shareCard.contains { $0.id == "appearance.shareCardStyle" })
        #expect(shareCard.contains { $0.id == "appearance.shareCardDesc" })

        let nonMatching = SettingsSearchCatalog.search("nonexistent_settings_token_xyz")
        #expect(nonMatching.isEmpty)
    }

    @Test("Obsolete views are removed and all settings category files obey architecture contracts")
    func settingsFileArchitectureAndHygieneContracts() throws {
        let fm = FileManager.default
        let mineViewsDir = Self.repoRoot.appendingPathComponent("SwiftPili/Features/Mine/Views")
        let categoriesDir = mineViewsDir.appendingPathComponent("SettingsCategories")

        #expect(!fm.fileExists(atPath: mineViewsDir.appendingPathComponent("AdvancedSettingsView.swift").path))
        #expect(!fm.fileExists(atPath: mineViewsDir.appendingPathComponent("DiagnosticsSettingsView.swift").path))

        let expectedCategoryFiles = [
            "SettingsSearchCatalog.swift",
            "SettingsAppearanceLayoutView.swift",
            "SettingsPlaybackBehaviorView.swift",
            "SettingsOverlaysHubView.swift",
            "SettingsAVHapticsView.swift",
            "SettingsCommunityPrivacyView.swift",
            "SettingsNetworkStorageView.swift",
            "SettingsDiagnosticsAboutView.swift",
        ]

        var filesToInspect: [URL] = [
            mineViewsDir.appendingPathComponent("SettingsView.swift"),
            Self.repoRoot.appendingPathComponent("SwiftPili/Player/PlayerTransportTimeRow.swift"),
            Self.repoRoot.appendingPathComponent("SwiftPili/Features/Live/Views/LiveRoomPortraitImmersionView.swift"),
        ]

        for filename in expectedCategoryFiles {
            let url = categoriesDir.appendingPathComponent(filename)
            #expect(fm.fileExists(atPath: url.path), "Missing \(filename)")
            filesToInspect.append(url)
        }

        for url in filesToInspect {
            let source = try String(contentsOf: url, encoding: .utf8)
            #expect(
                !source.contains(Self.forbiddenMiddleDot),
                "Found forbidden U+00B7 middle dot in \(url.lastPathComponent)"
            )
        }

        let hubSource = try String(contentsOf: mineViewsDir.appendingPathComponent("SettingsView.swift"), encoding: .utf8)
        #expect(hubSource.contains(".searchable("))
        #expect(!hubSource.contains("AdvancedSettingsView"))
        #expect(!hubSource.contains("DiagnosticsSettingsView"))

        let appearanceSource = try String(
            contentsOf: categoriesDir.appendingPathComponent("SettingsAppearanceLayoutView.swift"),
            encoding: .utf8
        )
        #expect(appearanceSource.contains("share_card_style"))
        #expect(appearanceSource.contains("share_card_includes_desc"))

        let avSource = try String(
            contentsOf: categoriesDir.appendingPathComponent("SettingsAVHapticsView.swift"),
            encoding: .utf8
        )
        #expect(avSource.contains("experiments.isAllowed(.equalizer)"))
        #expect(avSource.contains("experiments.isAllowed(.videoEnhancement)"))

        let diagnosticsSource = try String(
            contentsOf: categoriesDir.appendingPathComponent("SettingsDiagnosticsAboutView.swift"),
            encoding: .utf8
        )
        #expect(diagnosticsSource.contains("ExperimentalSettingsView()"))
        #expect(diagnosticsSource.contains("captureAccess(.diagnostics)"))

        let transportSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("SwiftPili/Player/PlayerTransportTimeRow.swift"),
            encoding: .utf8
        )
        #expect(transportSource.contains("PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule"))
        #expect(transportSource.contains("PlayerPlaybackPreferences.loadingDisplayModeKey"))
        #expect(transportSource.contains("\"show_network_speed\""))

        let liveImmersionSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("SwiftPili/Features/Live/Views/LiveRoomPortraitImmersionView.swift"),
            encoding: .utf8
        )
        #expect(liveImmersionSource.contains("PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule"))
        #expect(liveImmersionSource.contains("PlayerPlaybackPreferences.loadingDisplayModeKey"))
        #expect(liveImmersionSource.contains("\"show_network_speed\""))
    }

    @Test("AboutView and AppBuildInfo render vector app icon without calling UIImage(named:) on layered .icon assets")
    func aboutAppIconAvoidsLayeredCatalogCrash() throws {
        let aboutSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("SwiftPili/Features/Mine/Views/AboutView.swift"),
            encoding: .utf8
        )
        #expect(!aboutSource.contains("UIImage(named:"))
        #expect(aboutSource.contains("AppBuildInfo.safeAppIconImage"))

        #expect(AppBuildInfo.resolvedAccentTheme(for: nil) == .bilibiliPink)
        #expect(AppBuildInfo.resolvedAccentTheme(for: "AppIconBlue") == .blue)
        #expect(AppBuildInfo.resolvedAccentTheme(for: "AppIconPink") == .pink)
        #expect(AppBuildInfo.resolvedAccentTheme(for: "AppIconGreen") == .green)
        #expect(AppBuildInfo.resolvedAccentTheme(for: "AppIconOrange") == .orange)
        #expect(AppBuildInfo.resolvedAccentTheme(for: "AppIconRed") == .red)

        for iconName in [nil, "AppIconBlue", "AppIconPink", "AppIconGreen", "AppIconOrange", "AppIconRed"] {
            for isDark in [false, true] {
                let image = AppBuildInfo.safeAppIconImage(
                    activeAlternateIconName: iconName,
                    isDark: isDark,
                    side: 176
                )
                #expect(image.size.width == 176)
                #expect(image.size.height == 176)
            }
        }
    }
}

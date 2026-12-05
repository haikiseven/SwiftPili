import CoreFoundation
import Foundation

enum AppConfigurationImportMode: String, CaseIterable, Identifiable, Sendable {
    case overwriteAll
    case mergeRulesOnly

    var id: String { rawValue }
}

enum BackupPreferenceValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case stringArray([String])
    case data(Data)

    private enum CodingKeys: String, CodingKey {
        case kind, boolValue, intValue, doubleValue, stringValue, stringArrayValue, dataValue
    }

    private enum Kind: String, Codable {
        case bool, int, double, string, stringArray, data
    }

    init?(foundationValue: Any) {
        if let number = foundationValue as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
                return
            }
            let objCType = String(cString: number.objCType)
            if objCType == "f" || objCType == "d" {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
            return
        }
        if let string = foundationValue as? String {
            self = .string(string)
            return
        }
        if let array = foundationValue as? [String] {
            self = .stringArray(array)
            return
        }
        if let data = foundationValue as? Data {
            self = .data(data)
            return
        }
        return nil
    }

    var foundationValue: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .stringArray(let value): value
        case .data(let value): value
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .bool:
            self = .bool(try container.decode(Bool.self, forKey: .boolValue))
        case .int:
            self = .int(try container.decode(Int.self, forKey: .intValue))
        case .double:
            self = .double(try container.decode(Double.self, forKey: .doubleValue))
        case .string:
            self = .string(try container.decode(String.self, forKey: .stringValue))
        case .stringArray:
            self = .stringArray(try container.decode([String].self, forKey: .stringArrayValue))
        case .data:
            self = .data(try container.decode(Data.self, forKey: .dataValue))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value):
            try container.encode(Kind.bool, forKey: .kind)
            try container.encode(value, forKey: .boolValue)
        case .int(let value):
            try container.encode(Kind.int, forKey: .kind)
            try container.encode(value, forKey: .intValue)
        case .double(let value):
            try container.encode(Kind.double, forKey: .kind)
            try container.encode(value, forKey: .doubleValue)
        case .string(let value):
            try container.encode(Kind.string, forKey: .kind)
            try container.encode(value, forKey: .stringValue)
        case .stringArray(let value):
            try container.encode(Kind.stringArray, forKey: .kind)
            try container.encode(value, forKey: .stringArrayValue)
        case .data(let value):
            try container.encode(Kind.data, forKey: .kind)
            try container.encode(value, forKey: .dataValue)
        }
    }
}

struct AppConfigurationBackupDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let exportedAt: Date
    let appVersion: String?
    let preferences: [String: BackupPreferenceValue]
    let localContentFilter: LocalContentFilterBackup?
}

struct AppConfigurationBackupPreview: Equatable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let appVersion: String?
    let preferenceCount: Int
    let danmakuRuleCount: Int
    let localFilterRuleCount: Int
    let hasCommentAIFilter: Bool
}

struct AppConfigurationImportResult: Equatable, Sendable {
    let mode: AppConfigurationImportMode
    let restoredPreferencesCount: Int
    let mergedDanmakuRulesCount: Int
    let localFilterSummary: LocalContentFilterImportSummary?
    let mergedCommentAIFilter: Bool
}

enum AppConfigurationBackupError: LocalizedError, Equatable {
    case unsupportedSchemaVersion(Int)
    case emptyBackup

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return String(format: String(localized: "Unsupported backup version (%lld)."), version)
        case .emptyBackup:
            return String(localized: "The backup file contains no restorable settings.")
        }
    }
}

enum AppConfigurationBackupStore {
    /// Strict allowlist of non-sensitive UserDefaults keys.
    /// Credentials, cookies, account rosters, BUVIDs, WBI keys, and SponsorBlock private user IDs
    /// are intentionally excluded and will never be exported or imported.
    static let allowedPreferenceKeys: Set<String> = [
        // Appearance, layout & sharing
        AppearanceMode.storageKey,
        AccentTheme.storageKey,
        AccentScope.storageKey,
        "sync_app_icon_with_accent",
        HomeLayoutMode.storageKey,
        "home_section_order_v1",
        "home_section_hidden_v1",
        CoverAspect.storageKey,
        CoverDisplayMode.storageKey,
        "ipad_detail_starts_in_stage",
        "share_card_style",
        "share_card_includes_desc",
        "show_comment_ornaments",
        "image_loading_indicator_static",
        ClipboardLinkDetector.settingsKey,
        ArticleReaderPreferences.fontScaleKey,
        ArticleReaderPreferences.lineSpacingKey,
        "spotlight_indexing_enabled",

        // Playback behavior
        "wifi_quality",
        "cellular_quality",
        "wifi_audio_quality",
        "cellular_audio_quality",
        "playback_order",
        "anime_skip_op_ed",
        "background_audio_enabled",
        "picture_in_picture_enabled",
        PlayerPlaybackPreferences.inAppMiniPlayerDefaultsKey,
        PlayerPlaybackPreferences.ambientModeDefaultsKey,
        PlayerPlaybackPreferences.portraitVideoModeKey,
        PlayerPlaybackPreferences.highEnergyBarEnabledKey,
        PlayerPlaybackPreferences.aiVideoSummaryEnabledKey,
        PlayerPlaybackPreferences.loadingDisplayModeKey,
        PlayerPlaybackPreferences.speedCapsulePersistenceKey,
        "show_network_speed",
        "resume_playback",
        "preferred_codec",
        "hardware_decode",
        "preload_strategy",
        "player_playlist_order_mode",

        // Audio, video enhancement & haptics
        "player_equalizer_configuration_v1",
        "player.interactionHapticsEnabled",
        "player.dynamicVideoHapticsEnabled",
        "experimental_video_enhancement_default_sr_backend",
        "experimental_video_enhancement_default_frame_interpolation",
        "experimental_video_enhancement_frame_interpolation_backend",
        "experimental_video_enhancement_force_frame_interpolation",
        "experimental_video_enhancement_interpolation_rate",
        "experimental_video_enhancement_super_resolution_scale",
        "experimental_video_enhancement_super_resolution_target_resolution",
        "experimental_video_enhancement_super_resolution_sharpness",
        "experimental_video_enhancement_max_input_resolution",
        "experimental_video_enhancement_limit_to_screen",

        // Danmaku
        DanmakuFeatureGate.defaultsKey,
        DanmakuRenderPreferences.opacityKey,
        DanmakuRenderPreferences.fontScaleKey,
        DanmakuRenderPreferences.fullscreenFontScaleKey,
        DanmakuRenderPreferences.scrollLifetimeKey,
        DanmakuRenderPreferences.displayAreaKey,
        DanmakuRenderPreferences.showScrollKey,
        DanmakuRenderPreferences.showTopKey,
        DanmakuRenderPreferences.showBottomKey,
        DanmakuRenderPreferences.avoidOverlapKey,
        DanmakuRenderPreferences.smartMaskKey,
        DanmakuRenderPreferences.blockKeywordsKey,
        DanmakuRenderPreferences.blockSenderHashesKey,

        // Subtitles
        "subtitle_style_font_size_scale",
        "subtitle_style_background_style",
        "subtitle_style_background_opacity",
        "subtitle_style_bottom_offset",
        "subtitle_speech_recognition_locale",
        "subtitle_translation_target_language",
        "subtitle_pref_auto_enable_cloud",
        "subtitle_pref_primary_language",
        "subtitle_pref_secondary_language",
        "subtitle_pref_auto_translate_enabled",
        "subtitle_pref_auto_speech_mode",

        // Network, CDN & Storage
        "cdn_service",
        "cdn_fallback_enabled",
        "smart_cdn_enabled",
        "smart_cdn_provider_priority",
        "smart_cdn_probe_budget_mb",
        "smart_cdn_scale_probe_cellular",
        MultiConnectionFeatureGate.defaultsKey,
        MultiConnectionFeatureGate.cellularDefaultsKey,
        DownloadNetworkPolicy.cellularSettingsKey,
        DownloadNetworkPolicy.multiConnectionSettingsKey,
        CacheManager.sizeLimitKey,

        // SponsorBlock (excluding private user ID)
        "sponsorblock_enabled",
        "sponsorblock_category_actions",
        "sponsorblock_server",
        "sponsorblock_server_choice",
        "sponsorblock_show_on_bar",
        "sponsorblock_show_notice",
        "sponsorblock_min_votes",

        // Comment AI Filter
        CommentAIFilterPreferences.storageKey,
    ]

    /// Keys explicitly blocked even if ever referenced accidentally.
    static let forbiddenSensitiveKeys: Set<String> = [
        "accounts.v1",
        "buvid3",
        "buvid4",
        "wbi_signer.mixin_key.v1",
        "wbi_signer.fetched_at.v1",
        "sponsorblock_user_id",
    ]

    @MainActor
    static func exportBackup(
        defaults: UserDefaults = .standard,
        contentFilterStore: LocalContentFilterStore = .shared,
        appVersion: String? = AppBuildInfo.current.version,
        now: Date = .now
    ) -> AppConfigurationBackupDocument {
        var collected: [String: BackupPreferenceValue] = [:]
        for key in allowedPreferenceKeys.sorted() {
            guard !forbiddenSensitiveKeys.contains(key),
                  let raw = defaults.object(forKey: key),
                  let encoded = BackupPreferenceValue(foundationValue: raw) else {
                continue
            }
            collected[key] = encoded
        }
        return AppConfigurationBackupDocument(
            schemaVersion: AppConfigurationBackupDocument.currentSchemaVersion,
            exportedAt: now,
            appVersion: appVersion,
            preferences: collected,
            localContentFilter: contentFilterStore.makeBackup()
        )
    }

    @MainActor
    static func exportJSONData(
        defaults: UserDefaults = .standard,
        contentFilterStore: LocalContentFilterStore = .shared
    ) throws -> Data {
        let document = exportBackup(defaults: defaults, contentFilterStore: contentFilterStore)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    static func decodeBackup(from data: Data) throws -> AppConfigurationBackupDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(AppConfigurationBackupDocument.self, from: data)
        guard document.schemaVersion <= AppConfigurationBackupDocument.currentSchemaVersion else {
            throw AppConfigurationBackupError.unsupportedSchemaVersion(document.schemaVersion)
        }
        let validPreferences = document.preferences.filter { key, _ in
            allowedPreferenceKeys.contains(key) && !forbiddenSensitiveKeys.contains(key)
        }
        if validPreferences.isEmpty && document.localContentFilter == nil {
            throw AppConfigurationBackupError.emptyBackup
        }
        return document
    }

    static func preview(for document: AppConfigurationBackupDocument) -> AppConfigurationBackupPreview {
        let validPreferences = document.preferences.filter { key, _ in
            allowedPreferenceKeys.contains(key) && !forbiddenSensitiveKeys.contains(key)
        }
        let danmakuKeywords: Int = {
            if case .stringArray(let list) = validPreferences[DanmakuRenderPreferences.blockKeywordsKey] {
                return list.count
            }
            return 0
        }()
        let danmakuSenders: Int = {
            if case .stringArray(let list) = validPreferences[DanmakuRenderPreferences.blockSenderHashesKey] {
                return list.count
            }
            return 0
        }()
        let localFilterCount: Int = {
            guard let filter = document.localContentFilter else { return 0 }
            return filter.titleKeywords.count
                + filter.commentKeywords.count
                + filter.blockedUPs.count
                + filter.blockedVideos.count
        }()
        return AppConfigurationBackupPreview(
            schemaVersion: document.schemaVersion,
            exportedAt: document.exportedAt,
            appVersion: document.appVersion,
            preferenceCount: validPreferences.count,
            danmakuRuleCount: danmakuKeywords + danmakuSenders,
            localFilterRuleCount: localFilterCount,
            hasCommentAIFilter: validPreferences[CommentAIFilterPreferences.storageKey] != nil
        )
    }

    @MainActor
    @discardableResult
    static func importBackup(
        _ document: AppConfigurationBackupDocument,
        mode: AppConfigurationImportMode,
        defaults: UserDefaults = .standard,
        contentFilterStore: LocalContentFilterStore = .shared,
        refreshLiveStores: Bool = true
    ) throws -> AppConfigurationImportResult {
        guard document.schemaVersion <= AppConfigurationBackupDocument.currentSchemaVersion else {
            throw AppConfigurationBackupError.unsupportedSchemaVersion(document.schemaVersion)
        }

        let validPreferences = document.preferences.filter { key, _ in
            allowedPreferenceKeys.contains(key) && !forbiddenSensitiveKeys.contains(key)
        }
        guard !validPreferences.isEmpty || document.localContentFilter != nil else {
            throw AppConfigurationBackupError.emptyBackup
        }

        var restoredCount = 0
        var mergedDanmakuRules = 0
        var mergedCommentAI = false
        var localFilterSummary: LocalContentFilterImportSummary?

        switch mode {
        case .overwriteAll:
            for (key, value) in validPreferences {
                defaults.set(value.foundationValue, forKey: key)
                restoredCount += 1
            }
            if validPreferences["sponsorblock_server_choice"] == nil,
               case .string(let address) = validPreferences["sponsorblock_server"] {
                let choice = SponsorBlockServerChoice.migrate(legacyAddress: address)
                defaults.set(choice.rawValue, forKey: "sponsorblock_server_choice")
            }
            if let localFilter = document.localContentFilter {
                localFilterSummary = contentFilterStore.applyBackup(localFilter, merge: false)
            }

        case .mergeRulesOnly:
            if case .stringArray(let incomingKeywords) = validPreferences[DanmakuRenderPreferences.blockKeywordsKey] {
                let existing = defaults.stringArray(forKey: DanmakuRenderPreferences.blockKeywordsKey) ?? []
                let merged = mergeUniqueStrings(existing: existing, incoming: incomingKeywords)
                mergedDanmakuRules += max(0, merged.count - existing.count)
                defaults.set(merged, forKey: DanmakuRenderPreferences.blockKeywordsKey)
            }
            if case .stringArray(let incomingHashes) = validPreferences[DanmakuRenderPreferences.blockSenderHashesKey] {
                let existing = defaults.stringArray(forKey: DanmakuRenderPreferences.blockSenderHashesKey) ?? []
                let merged = mergeUniqueStrings(existing: existing, incoming: incomingHashes)
                mergedDanmakuRules += max(0, merged.count - existing.count)
                defaults.set(merged, forKey: DanmakuRenderPreferences.blockSenderHashesKey)
            }
            if case .data(let rawAI) = validPreferences[CommentAIFilterPreferences.storageKey],
               let incomingAI = try? JSONDecoder().decode(CommentAIFilterConfiguration.self, from: rawAI),
               incomingAI.schemaVersion == CommentAIFilterConfiguration.currentSchemaVersion
            {
                var currentAI = CommentAIFilterPreferences.load(defaults: defaults)
                currentAI.allowedAuthorMIDs.formUnion(incomingAI.allowedAuthorMIDs)
                for (mid, name) in incomingAI.allowedAuthorNames where currentAI.allowedAuthorNames[mid] == nil {
                    currentAI.allowedAuthorNames[mid] = name
                }
                CommentAIFilterPreferences.save(currentAI, defaults: defaults)
                mergedCommentAI = true
            }
            if let localFilter = document.localContentFilter {
                localFilterSummary = contentFilterStore.applyBackup(localFilter, merge: true)
            }
        }

        if refreshLiveStores {
            AccentStore.shared.reload()
            SponsorBlockManager.shared.reloadFromDefaults()
            CacheManager.apply()
            SubtitleStylePreferences.shared.reloadFromDefaults()
            PlayerHapticsManager.shared.reloadFromDefaults()
            HomeChannelPreferences.shared.reloadFromDefaults()
            ArticleReaderPreferences.shared.reloadFromDefaults()
        }

        return AppConfigurationImportResult(
            mode: mode,
            restoredPreferencesCount: restoredCount,
            mergedDanmakuRulesCount: mergedDanmakuRules,
            localFilterSummary: localFilterSummary,
            mergedCommentAIFilter: mergedCommentAI
        )
    }

    private static func mergeUniqueStrings(existing: [String], incoming: [String]) -> [String] {
        var result = existing
        var seen = Set(existing.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) })
        for raw in incoming {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            if seen.insert(folded).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

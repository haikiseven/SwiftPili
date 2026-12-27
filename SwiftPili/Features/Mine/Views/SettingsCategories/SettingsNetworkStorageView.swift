import Foundation

extension SettingsCategoryController {
	func networkSections() -> [SettingsFormSection] {
		typealias Prefs = PlayerPlaybackPreferences
		let parallel = UserDefaults.standard.bool(forKey: MultiConnectionFeatureGate.defaultsKey)
		let update: (Bool) -> Void = { enabled in
			PlayerViewModel.shared.refreshMultiConnectionQuiet()
			if enabled { AppNoticeCenter.shared.show(String(localized: "Applies to the next video"), style: .success) }
		}
		let network = SettingsFormSection(String(localized: "Network & Delivery"), [
			.init(String(localized: "CDN Settings"), "server.rack",
				  value: SmartCDNSelector.isEnabled ? String(localized: "Smart CDN") : CDNService.current.label, .link(.cdn)),
			.menu(String(localized: "Preload Strategy"), "arrow.down.circle.dotted", values: Prefs.PreloadStrategy.allCases,
				  selected: Prefs.preloadStrategy, label: \.label) { Prefs.preloadStrategy = $0 },
			.preference(String(localized: "Parallel Connections"), "arrow.triangle.branch",
						key: MultiConnectionFeatureGate.defaultsKey, changed: update),
			.menu(String(localized: "Acceleration Level"), "speedometer", values: MultiConnectionPreset.allCases,
				  selected: .load(), label: \.label, enabled: parallel) { preset in
				preset.save()
				AppNoticeCenter.shared.show(String(localized: "Applies the next time a video loads"), style: .success)
			},
			.preference(String(localized: "Use on Cellular"), "antenna.radiowaves.left.and.right",
						key: MultiConnectionFeatureGate.cellularDefaultsKey, enabled: parallel, changed: update),
		])
		let limit = CacheManager.sizeLimitMB
		let storage = SettingsFormSection(String(localized: "Downloads & Storage"), [
			.preference(String(localized: "Multi-Connection Downloads"), "arrow.triangle.branch",
						key: DownloadNetworkPolicy.multiConnectionSettingsKey, fallback: true),
			.preference(String(localized: "Download over Cellular"), "arrow.down.circle",
						key: DownloadNetworkPolicy.cellularSettingsKey, fallback: true),
			.init(String(localized: "Cached Data"), "internaldrive", value: cacheSize, .text),
			.menu(String(localized: "Max Cache Size"), "gauge.with.needle", values: CacheManager.sizeLimitChoices,
				  selected: limit, label: Self.cacheLabel) {
				UserDefaults.standard.set($0, forKey: CacheManager.sizeLimitKey)
				CacheManager.apply()
			},
			.init(String(localized: "Clear Cache"), "trash", enabled: !clearingCache,
				  .destructive { [weak self] in self?.confirmCacheClear() }),
		])
		return [network, storage, autoCacheSection(), tvCompanionSection()]
	}

	func tvCompanionSection() -> SettingsFormSection {
		SettingsFormSection(String(localized: "Apple TV"), [
			.init(String(localized: "Apple TV Companion"), "appletv", .link(.tvCompanion)),
		])
	}

	static func cacheLabel(_ megabytes: Int) -> String {
		switch megabytes {
		case 0: String(localized: "Unlimited")
		case 1024: String(localized: "1 GB")
		default: "\(megabytes) MB"
		}
	}
}

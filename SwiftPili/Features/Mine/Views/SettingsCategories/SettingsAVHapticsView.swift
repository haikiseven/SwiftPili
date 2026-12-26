import Foundation

extension SettingsCategoryController {
	func mediaAudioSections(defaults: UserDefaults = .standard) -> [SettingsFormSection] {
		typealias Prefs = PlayerPlaybackPreferences
		let decoding = SettingsFormSection(String(localized: "Decoding & Engine"), [
			.init(String(localized: "Hardware Decoding"), "cpu", .toggle(Prefs.hardwareDecodeEnabled) {
				Prefs.hardwareDecodeEnabled = $0
			}),
			.menu(String(localized: "Preferred Codec"), "film", values: VideoCodecPreference.allCases,
				  selected: Prefs.preferredCodec, label: \.label) { Prefs.preferredCodec = $0 },
			.init(String(localized: "Prewarm Decoder"), "bolt.badge.clock", .toggle(experiments.decoderPrewarmEnabled) { [experiments] in
				_ = experiments.setDecoderPrewarmEnabled($0)
			}),
		])

		let haptics = PlayerHapticsManager.shared
		var audioAndEnhancement: [SettingsFormRow] = [
			.menu(String(localized: "Volume Boost"), "speaker.wave.3",
				  values: PlayerAudioBoostPersistence.allCases,
				  selected: PlayerAudioBoostPersistence.load(from: defaults),
				  label: \.localizedTitle) { persistence in
				defaults.set(persistence.rawValue, forKey: PlayerAudioBoostPersistence.defaultsKey)
				if persistence == .remember {
					let current = PlayerViewModel.existingShared?.audioBoost ?? .normal
					defaults.set(current.rawValue, forKey: PlayerAudioBoostPersistence.rememberedLevelKey)
				} else {
					defaults.removeObject(forKey: PlayerAudioBoostPersistence.rememberedLevelKey)
				}
			},
		]
		if experiments.isAllowed(.equalizer) {
			let eqConfig = PlayerViewModel.existingShared?.equalizerConfiguration
				?? PlayerEqualizerPreferences.equalizerConfiguration
			audioAndEnhancement.append(.init(String(localized: "Equalizer"), "slider.vertical.3",
				value: PlayerEqualizerDisplay.summary(for: eqConfig), .link(.equalizer)))
		}
		if experiments.isAllowed(.videoEnhancement) {
			audioAndEnhancement.append(.init(String(localized: "Video Enhancement"), "sparkles.tv",
									  value: SettingsHubSummary().videoEnhancementSummary, .link(.enhancement)))
		}
		audioAndEnhancement.append(.init(String(localized: "Dynamic Video Haptics"), "waveform.path",
			.toggle(haptics.dynamicVideoHapticsEnabled) {
				PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = $0
				haptics.dynamicVideoHapticsEnabled = $0
				if let player = PlayerViewModel.existingShared { haptics.syncPlaybackState(player: player) }
			}))

		return [
			qualitySection(videoOnly: false),
			decoding,
			.init(String(localized: "Audio & Video Enhancement"), audioAndEnhancement),
		]
	}
}

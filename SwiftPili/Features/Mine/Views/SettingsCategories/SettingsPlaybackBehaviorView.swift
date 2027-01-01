import Foundation

enum QualityPreference: CaseIterable, Hashable {
	case wifi, cellular, wifiAudio, cellularAudio

	var title: String {
		switch self {
		case .wifi: String(localized: "Wi-Fi Quality")
		case .cellular: String(localized: "Cellular Quality")
		case .wifiAudio: String(localized: "Wi-Fi Audio Quality")
		case .cellularAudio: String(localized: "Cellular Audio Quality")
		}
	}

	var symbol: String {
		switch self {
		case .wifi: "wifi"
		case .cellular: "antenna.radiowaves.left.and.right"
		case .wifiAudio: "waveform"
		case .cellularAudio: "waveform.badge.minus"
		}
	}

	static func note(_ id: Int) -> String? {
		switch id {
		case 127, 126, 125, 120, 116, 112: String(localized: "Requires VIP")
		case 80, 74: String(localized: "Requires login")
		case 64, 32, 16: String(localized: "Free")
		default: nil
		}
	}

	@MainActor var summary: String {
		switch self {
		case .wifi, .cellular:
			let id = self == .wifi ? PlayerPlaybackPreferences.wifiQuality : PlayerPlaybackPreferences.cellularQuality
			return PlayerViewModel.qualityMap[id] ?? String(id)
		case .wifiAudio: return PlayerPlaybackPreferences.wifiAudioQuality.label
		case .cellularAudio: return PlayerPlaybackPreferences.cellularAudioQuality.label
		}
	}

	@MainActor var choices: [SettingsFormRow] {
		switch self {
		case .wifi, .cellular:
			let selected = self == .wifi ? PlayerPlaybackPreferences.wifiQuality : PlayerPlaybackPreferences.cellularQuality
			return PlayerViewModel.selectableQualities.map { item in
				SettingsFormRow(item.desc, value: Self.note(item.id), .choice(item.id == selected) {
					if self == .wifi { PlayerPlaybackPreferences.wifiQuality = item.id }
					else { PlayerPlaybackPreferences.cellularQuality = item.id }
				})
			}
		case .wifiAudio, .cellularAudio:
			let selected = self == .wifiAudio ? PlayerPlaybackPreferences.wifiAudioQuality : PlayerPlaybackPreferences.cellularAudioQuality
			return AudioQualityTier.byRankDescending.map { tier in
				SettingsFormRow(tier.label, nil, .choice(tier == selected) {
					if self == .wifiAudio { PlayerPlaybackPreferences.wifiAudioQuality = tier }
					else { PlayerPlaybackPreferences.cellularAudioQuality = tier }
				})
			}
		}
	}
}

extension SettingsCategoryController {
	func qualitySection(videoOnly: Bool) -> SettingsFormSection {
		let options: [QualityPreference] = videoOnly ? [.wifi, .cellular] : QualityPreference.allCases
		return .init(videoOnly ? nil : String(localized: "Default Quality"), options.map {
			.init($0.title, $0.symbol, value: $0.summary, .link(.quality($0)))
		})
	}

	func playbackSpeedSection(defaults: UserDefaults = .standard) -> SettingsFormSection {
		typealias Rates = PlaybackRateOptions
		func label(_ value: Float) -> String { value.formatted() + "×" }
		return SettingsFormSection(String(localized: "Playback Speed Options"), [
			.menu(String(localized: "Minimum Speed"), "tortoise", values: Rates.minimumChoices,
				  selected: Rates.minimum(defaults: defaults), label: label) {
				defaults.set($0, forKey: Rates.minimumKey)
			},
			.menu(String(localized: "Maximum Speed"), "hare", values: Rates.maximumChoices,
				  selected: Rates.maximum(defaults: defaults), label: label) {
				defaults.set($0, forKey: Rates.maximumKey)
			},
			.init(String(localized: "Show Reverse Playback"), "backward",
				  .toggle(Rates.reverseEnabled(defaults: defaults)) {
				defaults.set($0, forKey: Rates.reverseEnabledKey)
			}),
			.menu(String(localized: "Long-Press Speed"), "forward.fill", values: Rates.holdChoices,
				  selected: Rates.hold(defaults: defaults), label: { $0 == 0 ? String(localized: "Off") : label($0) }) {
				defaults.set($0, forKey: Rates.holdKey)
			},
		])
	}

	func playbackSections() -> [SettingsFormSection] {
		typealias Prefs = PlayerPlaybackPreferences
		let currentOrder = PlayerViewModel.existingShared?.playbackOrder ?? Prefs.playbackOrder
		let behavior = SettingsFormSection(String(localized: "Playback Behavior"), [
			.menu(String(localized: "Auto-Play on Open"), "play.circle", values: AutoPlayOnOpenMode.allCases,
				  selected: Prefs.autoPlayOnOpenMode, label: \.localizedTitle) {
				Prefs.autoPlayOnOpenMode = $0
			},
			.menu(String(localized: "When Playback Ends"), "repeat", values: PlaybackOrder.allCases,
				  selected: currentOrder, label: \.label) { next in
				Prefs.playbackOrder = next
				PlayerViewModel.existingShared?.playbackOrder = next
			},
			.menu(String(localized: "Portrait Video Mode"), "rectangle.portrait.arrowtriangle.2.outward",
				  values: PortraitVideoPresentationMode.allCases, selected: Prefs.portraitVideoMode, label: \.label) {
				Prefs.portraitVideoMode = $0
			},
			.menu(String(localized: "Live Immersive Mode"), "tv.inset.filled",
				  values: LiveImmersivePresentationMode.allCases, selected: Prefs.liveImmersiveMode, label: \.localizedTitle) {
				Prefs.liveImmersiveMode = $0
			},
			.init(String(localized: "Resume Last Position"), "clock.arrow.circlepath", .toggle(Prefs.resumePlayback) { Prefs.resumePlayback = $0 }),
			.init(String(localized: "Skip Anime Intro & Outro"), "forward.frame", .toggle(Prefs.animeSkipIntroOutro) { Prefs.animeSkipIntroOutro = $0 }),
		])
		let background = SettingsFormSection(String(localized: "Background & Windows"), [
			.init(String(localized: "Background Audio"), "speaker.wave.2", .toggle(Prefs.backgroundAudioEnabled) {
				Prefs.backgroundAudioEnabled = $0
				PlayerViewModel.shared.applyPlaybackContinuationSettings()
			}),
			.init(String(localized: "Picture in Picture"), "pip", enabled: Prefs.backgroundAudioEnabled, .toggle(Prefs.pictureInPictureEnabled) {
				guard Prefs.backgroundAudioEnabled else { return }
				Prefs.pictureInPictureEnabled = $0
				PlayerViewModel.shared.applyPlaybackContinuationSettings()
			}),
			.init(String(localized: "In-App Mini Player"), "rectangle.inset.bottomright.filled", .toggle(Prefs.inAppMiniPlayerEnabled) {
				Prefs.inAppMiniPlayerEnabled = $0
				if !$0 { PlayerViewModel.shared.dismissMiniPlayer() }
			}),
		])
		var interface: [SettingsFormRow] = [
			.init(String(localized: "High-Energy Progress Bar"), "waveform.path.ecg", .toggle(Prefs.highEnergyBarEnabled) { Prefs.highEnergyBarEnabled = $0 }),
			.menu(String(localized: "Loading & Speed Display"), "speedometer", values: PlayerLoadingDisplayMode.allCases,
				  selected: Prefs.loadingDisplayMode, label: \.label) { Prefs.loadingDisplayMode = $0 },
		]
		if Prefs.loadingDisplayMode == .seekBarCapsule {
			interface.append(.menu(String(localized: "Speed Capsule Visibility"), "capsule.portrait",
								   values: PlayerSpeedCapsulePersistence.allCases, selected: Prefs.speedCapsulePersistence,
								   label: \.label) { Prefs.speedCapsulePersistence = $0 })
		}
		interface.append(.init(String(localized: "AI Video Summary"), "sparkles", .toggle(Prefs.aiVideoSummaryEnabled) { Prefs.aiVideoSummaryEnabled = $0 }))
		return [behavior, playbackSpeedSection(), background,
				.init(String(localized: "Player Interface"), interface), gestureSection(),
				playbackMemorySection(), practiceSection(), liveReplaySection(), watchTimeSection()]
	}

	func gestureSection(defaults: UserDefaults = .standard) -> SettingsFormSection {
		typealias Prefs = PlayerPlaybackPreferences
		let enabled = defaults.bool(forKey: Prefs.doubleTapSeekKey)
		var rows: [SettingsFormRow] = [
			.init(String(localized: "Double-Tap to Seek"), "hand.tap", .toggle(enabled) {
				defaults.set($0, forKey: Prefs.doubleTapSeekKey)
			}),
		]
		if enabled {
			rows.append(.menu(String(localized: "Skip Interval"), "goforward", values: Prefs.skipIntervals,
							  selected: Prefs.doubleTapSeconds(from: defaults), label: { String(localized: "\($0) seconds") }) {
				defaults.set($0, forKey: Prefs.doubleTapSecondsKey)
			})
		}
		rows.append(.menu(String(localized: "Seek Bar Resistance"), "slider.horizontal.3",
						  values: SeekBarResistance.allCases, selected: Prefs.seekResistance(from: defaults), label: \.label) {
			defaults.set($0.rawValue, forKey: Prefs.seekResistanceKey)
		})
		return SettingsFormSection(String(localized: "Playback Gestures"), rows)
	}

	func liveReplaySection(defaults: UserDefaults = .standard) -> SettingsFormSection {
		typealias Prefs = LiveReplayBuffer.Preferences
		let enabled = defaults.object(forKey: Prefs.enabledKey) as? Bool ?? true
		let stored = defaults.integer(forKey: Prefs.windowKey)
		let window = Prefs.windowChoices.contains(stored) ? stored : 60
		return SettingsFormSection(String(localized: "Live Replay"), [
			.init(String(localized: "Keep Recent Live Footage"), "gobackward", .toggle(enabled) {
				defaults.set($0, forKey: Prefs.enabledKey)
				if !$0 { LiveReplayBuffer.shared.reset() }
			}),
			.menu(String(localized: "Replay Length"), "timer", values: Prefs.windowChoices, selected: window,
				  label: { String(localized: "\($0) seconds") }, enabled: enabled) {
				defaults.set($0, forKey: Prefs.windowKey)
			},
		])
	}

	func watchTimeSection(store: WatchTimeStore = .shared) -> SettingsFormSection {
		SettingsFormSection(String(localized: "Watch Time"), [
			.menu(String(localized: "Daily Limit"), "hourglass", values: WatchTimeStore.limitChoices,
				  selected: store.dailyLimitMinutes, label: WatchStatsPageController.limitLabel) { store.dailyLimitMinutes = $0 },
			.menu(String(localized: "When Limit Is Reached"), "pause.circle", values: WatchLimitAction.allCases,
				  selected: store.limitAction, label: \.localizedTitle, enabled: store.dailyLimitMinutes > 0) {
				store.limitAction = $0
			},
		])
	}

	func playbackMemorySection(store: PlaybackMemoryStore = .shared) -> SettingsFormSection {
		let enabled = store.mode != .off
		let count = store.rules.count
		return SettingsFormSection(String(localized: "Per-Creator Preferences"), [
			.menu(String(localized: "Remember Speed"), "person.crop.circle.badge.clock",
				  values: PlaybackMemoryMode.allCases, selected: store.mode, label: \.localizedTitle) { store.mode = $0 },
			.init(String(localized: "Include Quality (Wi-Fi)"), "sparkles.tv", enabled: enabled,
				  .toggle(store.includesQuality) { store.includesQuality = $0 }),
			.init(String(localized: "Clear Saved Preferences"), "trash", value: count > 0 ? String(count) : nil,
				  enabled: count > 0, .destructive {
				store.forgetAll()
				PlayerViewModel.shared.applyPlaybackMemory()
			}),
		])
	}

	func practiceSection(defaults: UserDefaults = .standard) -> SettingsFormSection {
		SettingsFormSection(String(localized: "Practice Tools"), [
			.menu(String(localized: "Mirror Video"), "arrow.left.and.right.righttriangle.left.righttriangle.right",
				  values: PlayerMirrorPersistence.allCases, selected: PlayerMirrorPersistence.load(from: defaults),
				  label: \.localizedTitle) { persistence in
				defaults.set(persistence.rawValue, forKey: PlayerMirrorPersistence.defaultsKey)
				defaults.set(persistence == .remember && PlayerViewModel.shared.practice.isMirrored,
							 forKey: PlayerMirrorPersistence.rememberedStateKey)
			},
		])
	}
}

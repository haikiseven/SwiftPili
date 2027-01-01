import UIKit

enum SetupWizardPolicy {
	static let completedStorageKey = "setup_wizard_completed_v1"
}

enum SetupWizardStep: Int, CaseIterable {
	case welcome, appearance, playback, networkAndCommunity, ready

	var title: String {
		switch self {
		case .welcome: String(localized: "Welcome to SwiftPili")
		case .appearance: String(localized: "Appearance & Home")
		case .playback: String(localized: "Playback & Experience")
		case .networkAndCommunity: String(localized: "Network & Community")
		case .ready: String(localized: "All Set")
		}
	}

	var subtitle: String {
		switch self {
		case .welcome: String(localized: "Sign in to sync your Bilibili account, or jump right in to personalize your experience.")
		case .appearance: String(localized: "Choose your theme, accent color, ambient glow, and feed layout.")
		case .playback: String(localized: "Configure streaming quality, danmaku, background playback, and smart player tools.")
		case .networkAndCommunity: String(localized: "Optimize CDN routing, decoding acceleration, comment tools, and privacy.")
		case .ready: String(localized: "Review your preferences below. Everything can be changed anytime in Settings.")
		}
	}

	var icon: String {
		switch self {
		case .welcome: "sparkles"
		case .appearance: "paintpalette.fill"
		case .playback: "play.tv.fill"
		case .networkAndCommunity: "network"
		case .ready: "checkmark.seal.fill"
		}
	}
}

struct SetupWizardPageState {
	private(set) var step: SetupWizardStep = .welcome
	private(set) var isFinished = false

	mutating func back() {
		guard !isFinished, let previous = SetupWizardStep(rawValue: step.rawValue - 1) else { return }
		step = previous
	}

	mutating func advance() {
		guard !isFinished else { return }
		if let next = SetupWizardStep(rawValue: step.rawValue + 1) {
			step = next
		} else {
			finish()
		}
	}

	mutating func jump(to target: SetupWizardStep) {
		guard !isFinished else { return }
		step = target
	}

	mutating func finish() {
		isFinished = true
	}
}

// Every edit goes straight to the owning preference. Reopening or skipping never commits a draft.
@MainActor
protocol SetupWizardSettings: AnyObject {
	var appearance: AppearanceMode { get set }
	var theme: AccentTheme { get set }
	var supportsAlternateIcons: Bool { get }
	var syncAppIcon: Bool { get set }
	var ambient: Bool { get set }
	var layout: HomeLayoutMode { get set }
	var showsHomeHero: Bool { get set }
	var aspect: CoverAspect { get set }
	var display: CoverDisplayMode { get set }
	var supportsPadDetailSplit: Bool { get }
	var detailStartsInStage: Bool { get set }
	var wifiQuality: Int { get set }
	var cellularQuality: Int { get set }
	var portraitVideoMode: PortraitVideoPresentationMode { get set }
	var danmaku: Bool { get set }
	var backgroundAudio: Bool { get set }
	var pictureInPicture: Bool { get set }
	var miniPlayer: Bool { get set }
	var sponsorBlock: Bool { get set }
	var resume: Bool { get set }
	var skipAnimeIntroOutro: Bool { get set }
	var highEnergyBar: Bool { get set }
	var aiVideoSummary: Bool { get set }
	var smartCDN: Bool { get set }
	var blockPCDN: Bool { get set }
	var parallelConnections: Bool { get set }
	var prewarmDecoder: Bool { get set }
	var preferredCodec: VideoCodecPreference { get set }
	var canEditFilter: Bool { get }
	var commentFilter: Bool { get set }
	var verifyPostedComments: Bool { get set }
	var showCommentOrnaments: Bool { get set }
	var clipboard: Bool { get set }
	var spotlightIndexing: Bool { get set }
	var isLoggedIn: Bool { get }
	func complete()
}

@MainActor
final class SetupWizardPreferences: SetupWizardSettings {
	private let defaults: UserDefaults
	private var experiments: ExperimentalSettingsStore { .shared }

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
	}

	var appearance: AppearanceMode {
		get { AppearanceMode(rawValue: defaults.string(forKey: AppearanceMode.storageKey) ?? "") ?? .system }
		set { defaults.set(newValue.rawValue, forKey: AppearanceMode.storageKey) }
	}

	var theme: AccentTheme {
		get { AccentTheme.current ?? .bilibiliPink }
		set {
			AccentTheme.current = newValue
			AccentStore.shared.reload()
			AppIconSync.syncIfEnabled(for: newValue)
		}
	}

	var supportsAlternateIcons: Bool { UIApplication.shared.supportsAlternateIcons }
	var syncAppIcon: Bool {
		get { AppIconSync.isEnabled }
		set {
			AppIconSync.isEnabled = newValue
			if newValue { AppIconSync.syncIfEnabled(for: theme) } else { AppIconSync.restore() }
		}
	}

	var ambient: Bool {
		get { experiments.ambientModeEnabled }
		set { experiments.setAmbientModeEnabled(newValue) }
	}

	var layout: HomeLayoutMode {
		get { HomeLayoutMode(rawValue: defaults.string(forKey: HomeLayoutMode.storageKey) ?? "") ?? .grid }
		set { defaults.set(newValue.rawValue, forKey: HomeLayoutMode.storageKey) }
	}

	var showsHomeHero: Bool {
		get { defaults.object(forKey: HomeLayoutMode.showsHeroKey) as? Bool ?? true }
		set { defaults.set(newValue, forKey: HomeLayoutMode.showsHeroKey) }
	}

	var aspect: CoverAspect {
		get { CoverAspect.current }
		set {
			CoverAspect.current = newValue
			CoverPresentationStore.shared.reload()
		}
	}

	var display: CoverDisplayMode {
		get { CoverDisplayMode.current }
		set {
			CoverDisplayMode.current = newValue
			CoverPresentationStore.shared.reload()
		}
	}

	var supportsPadDetailSplit: Bool { DeviceCapability.supportsPadDetailSplit }
	var detailStartsInStage: Bool {
		get { defaults.bool(forKey: DetailStagePreferences.startsInStageKey) }
		set { defaults.set(newValue, forKey: DetailStagePreferences.startsInStageKey) }
	}

	var wifiQuality: Int {
		get { PlayerPlaybackPreferences.wifiQuality }
		set { PlayerPlaybackPreferences.wifiQuality = newValue }
	}

	var cellularQuality: Int {
		get { PlayerPlaybackPreferences.cellularQuality }
		set { PlayerPlaybackPreferences.cellularQuality = newValue }
	}

	var portraitVideoMode: PortraitVideoPresentationMode {
		get { PlayerPlaybackPreferences.portraitVideoMode }
		set { PlayerPlaybackPreferences.portraitVideoMode = newValue }
	}

	var danmaku: Bool {
		get { DanmakuFeatureGate.isEnabled(defaults) }
		set { defaults.set(newValue, forKey: DanmakuFeatureGate.defaultsKey) }
	}

	var backgroundAudio: Bool {
		get { PlayerPlaybackPreferences.backgroundAudioEnabled }
		set {
			PlayerPlaybackPreferences.backgroundAudioEnabled = newValue
			PlayerViewModel.shared.applyPlaybackContinuationSettings()
		}
	}

	var pictureInPicture: Bool {
		get { PlayerPlaybackPreferences.pictureInPictureEnabled }
		set {
			guard backgroundAudio else { return }
			PlayerPlaybackPreferences.pictureInPictureEnabled = newValue
			PlayerViewModel.shared.applyPlaybackContinuationSettings()
		}
	}

	var miniPlayer: Bool {
		get { PlayerPlaybackPreferences.inAppMiniPlayerEnabled }
		set {
			PlayerPlaybackPreferences.inAppMiniPlayerEnabled = newValue
			if !newValue { PlayerViewModel.shared.dismissMiniPlayer() }
		}
	}

	var sponsorBlock: Bool {
		get { SponsorBlockManager.shared.isEnabled }
		set { SponsorBlockManager.shared.isEnabled = newValue }
	}

	var resume: Bool {
		get { PlayerPlaybackPreferences.resumePlayback }
		set { PlayerPlaybackPreferences.resumePlayback = newValue }
	}

	var skipAnimeIntroOutro: Bool {
		get { PlayerPlaybackPreferences.animeSkipIntroOutro }
		set { PlayerPlaybackPreferences.animeSkipIntroOutro = newValue }
	}

	var highEnergyBar: Bool {
		get { PlayerPlaybackPreferences.highEnergyBarEnabled }
		set { PlayerPlaybackPreferences.highEnergyBarEnabled = newValue }
	}

	var aiVideoSummary: Bool {
		get { PlayerPlaybackPreferences.aiVideoSummaryEnabled }
		set { PlayerPlaybackPreferences.aiVideoSummaryEnabled = newValue }
	}

	var smartCDN: Bool {
		get { SmartCDNSelector.isEnabled }
		set {
			SmartCDNSelector.isEnabled = newValue
			if newValue {
				Task { await SmartCDNSelector.shared.warmUp(trigger: "setup wizard", force: true) }
			} else {
				SmartCDNSelector.shared.invalidateCache(reason: "setup wizard")
			}
		}
	}

	var blockPCDN: Bool {
		get { CDNHostPolicy.blockPCDN }
		set { CDNHostPolicy.blockPCDN = newValue }
	}

	var parallelConnections: Bool {
		get { defaults.bool(forKey: MultiConnectionFeatureGate.defaultsKey) }
		set {
			defaults.set(newValue, forKey: MultiConnectionFeatureGate.defaultsKey)
			PlayerViewModel.shared.refreshMultiConnectionQuiet()
		}
	}

	var prewarmDecoder: Bool {
		get { experiments.decoderPrewarmEnabled }
		set { _ = experiments.setDecoderPrewarmEnabled(newValue) }
	}

	var preferredCodec: VideoCodecPreference {
		get { PlayerPlaybackPreferences.preferredCodec }
		set { PlayerPlaybackPreferences.preferredCodec = newValue }
	}

	var canEditFilter: Bool { experiments.storageError == nil }
	var commentFilter: Bool {
		get { experiments.isAllowed(.aiCommentFilter) }
		set {
			guard canEditFilter else { return }
			experiments.setGranted(newValue, for: .aiCommentFilter)
		}
	}

	var verifyPostedComments: Bool {
		get { experiments.autoVerifyEnabled }
		set {
			guard canEditFilter else { return }
			_ = experiments.setAutoVerifyEnabled(newValue)
		}
	}

	var showCommentOrnaments: Bool {
		get { defaults.bool(forKey: "show_comment_ornaments") }
		set { defaults.set(newValue, forKey: "show_comment_ornaments") }
	}

	var clipboard: Bool {
		get { ClipboardLinkDetector.mode(in: defaults) != .off }
		set { ClipboardLinkDetector.setMode(newValue ? .prompt : .off, in: defaults) }
	}

	var spotlightIndexing: Bool {
		get { SpotlightIndexManager.shared.isEnabled }
		set { SpotlightIndexManager.shared.isEnabled = newValue }
	}

	var isLoggedIn: Bool { AuthManager.shared.isLoggedIn }

	func complete() {
		defaults.set(true, forKey: SetupWizardPolicy.completedStorageKey)
	}
}

import Foundation
import SwiftPiliFoundation
import UIKit

public enum PortraitVideoPresentationMode: String, Codable, CaseIterable, Identifiable, Sendable {
	case inlineExpandable = "inline_expandable"
	case immersiveFullscreen = "immersive_fullscreen"

	public var id: String { rawValue }

	public var label: String {
		switch self {
		case .inlineExpandable: String(localized: "Inline Adaptive")
		case .immersiveFullscreen: String(localized: "Immersive Fullscreen")
		}
	}
}

public enum PlayerLoadingDisplayMode: String, CaseIterable, Identifiable, Sendable {
	case centerOverlay = "center_overlay"
	case seekBarCapsule = "seek_bar_capsule"

	public var id: String { rawValue }

	public var label: String {
		switch self {
		case .centerOverlay: String(localized: "Center Spinner")
		case .seekBarCapsule: String(localized: "Seek Bar Capsule")
		}
	}
}

public enum PlayerSpeedCapsulePersistence: String, CaseIterable, Identifiable, Sendable {
	case bufferingOrControlsOnly = "buffering_or_controls"
	case onActiveTraffic = "on_active_traffic"
	case alwaysPinned = "always_pinned"

	public var id: String { rawValue }

	public var label: String {
		switch self {
		case .bufferingOrControlsOnly: String(localized: "Buffering or Controls Only")
		case .onActiveTraffic: String(localized: "When Traffic Active")
		case .alwaysPinned: String(localized: "Always Pinned")
		}
	}

	public var shortLabel: String {
		switch self {
		case .bufferingOrControlsOnly: String(localized: "On Demand")
		case .onActiveTraffic: String(localized: "Active Traffic")
		case .alwaysPinned: String(localized: "Always Pinned")
		}
	}
}

public enum PlaybackRateOptions {
	public static let minimumKey = "player.minimumPlaybackRate"
	public static let maximumKey = "player.maximumPlaybackRate"
	public static let reverseEnabledKey = "player.reversePlaybackEnabled"

	private static let forwardSteps: [Float] = [0.5, 1, 1.5, 2, 2.5, 3]
	public static let minimumChoices = forwardSteps.filter { $0 <= 1 }
	public static let maximumChoices = forwardSteps.filter { $0 >= 1 }

	public static func minimum(defaults: UserDefaults = .standard) -> Float {
		let value = defaults.float(forKey: minimumKey)
		return minimumChoices.contains(value) ? value : 0.5
	}

	public static func maximum(defaults: UserDefaults = .standard) -> Float {
		let value = defaults.float(forKey: maximumKey)
		return maximumChoices.contains(value) ? value : 3
	}

	public static func reverseEnabled(defaults: UserDefaults = .standard) -> Bool {
		PlayerDefaultBool.resolve(key: reverseEnabledKey, defaultValue: true, defaults: defaults)
	}

	public static func forwardRates(defaults: UserDefaults = .standard) -> [Float] {
		let range = minimum(defaults: defaults)...maximum(defaults: defaults)
		return forwardSteps.filter { range.contains($0) }
	}

	public static func rates(defaults: UserDefaults = .standard) -> [Float] {
		let forward = forwardRates(defaults: defaults)
		return reverseEnabled(defaults: defaults) ? [-1] + forward : forward
	}
}

public enum LiveImmersivePresentationMode: String, CaseIterable, Equatable, Sendable {
	case portraitOnly = "portrait_only"
	case alwaysImmersive = "always_immersive"
	case standard = "standard"

	public var localizedTitle: String {
		switch self {
		case .portraitOnly:
			String(localized: "Portrait Streams Only")
		case .alwaysImmersive:
			String(localized: "Always Immersive")
		case .standard:
			String(localized: "Standard Split")
		}
	}
}

public enum SeekBarResistance: String, CaseIterable, Sendable {
	case off, light, standard, strong

	public var label: String {
		switch self {
		case .off: String(localized: "Off")
		case .light: String(localized: "Slight")
		case .standard: String(localized: "Standard")
		case .strong: String(localized: "Strong")
		}
	}
}

public enum DuoCoverPlayerMode: String, CaseIterable, Equatable, Sendable {
	case fullWidth = "full_width"
	case sideRail = "side_rail"

	public var bleedRatio: Double {
		switch self {
		case .fullWidth: 1.0
		case .sideRail: 0.0
		}
	}

	public var localizedTitle: String {
		switch self {
		case .fullWidth: String(localized: "Full Width")
		case .sideRail: String(localized: "Side Action Rail")
		}
	}

	public var localizedSubtitle: String {
		switch self {
		case .fullWidth:
			String(localized: "Extend video beneath the vertical status bar and keep details full width.")
		case .sideRail:
			String(localized: "Keep video clear of the status bar and move action buttons to the right side rail.")
		}
	}
}

public enum DuoCoverBezelGeometry {
	/// Approximate physical display corner radius on the cover screen's curved edge.
	public static let coverCornerRadius: CGFloat = 54
	public static let clearancePadding: CGFloat = 4

	/// Minimum horizontal inset from the curved screen edge so a rounded element of `cornerRadius`
	/// positioned `bottomOffset` points above the bottom edge is never clipped by the bezel curve.
	public static func minimumEdgeInset(
		bottomOffset: CGFloat,
		elementCornerRadius: CGFloat,
		displayCornerRadius: CGFloat = coverCornerRadius,
		padding: CGFloat = clearancePadding
	) -> CGFloat {
		let r = max(0, elementCornerRadius)
		let R = max(r + padding, displayCornerRadius)
		let verticalFromCenter = R - (max(0, bottomOffset) + r)
		guard verticalFromCenter > 0 else { return 0 }
		let innerRadius = max(0, R - r - padding)
		let maxHorizontalFromCenter = sqrt(max(0, innerRadius * innerRadius - verticalFromCenter * verticalFromCenter))
		return ceil(max(0, R - r - maxHorizontalFromCenter))
	}

	/// Recommended resting bottom offset for a panel with `horizontalMargin` so its curved-edge corner clears the bezel.
	public static func minimumBottomOffset(
		horizontalMargin: CGFloat,
		elementCornerRadius: CGFloat,
		displayCornerRadius: CGFloat = coverCornerRadius,
		padding: CGFloat = clearancePadding
	) -> CGFloat {
		let r = max(0, elementCornerRadius)
		let R = max(r + padding, displayCornerRadius)
		let horizontalFromCenter = R - (max(0, horizontalMargin) + r)
		guard horizontalFromCenter > 0 else { return 0 }
		let innerRadius = max(0, R - r - padding)
		let maxVerticalFromCenter = sqrt(max(0, innerRadius * innerRadius - horizontalFromCenter * horizontalFromCenter))
		return ceil(max(0, R - r - maxVerticalFromCenter))
	}
}

public enum PlayerPlaybackPreferences {
	public static let ambientModeDefaultsKey = "player_ambient_mode_enabled"
	public static let inAppMiniPlayerDefaultsKey = "in_app_mini_player_enabled"
	public static let portraitVideoModeKey = "player_portrait_video_mode"
	public static let liveImmersiveModeKey = "player_live_immersive_mode"
	public static let coverFollowsControlsKey = "duo_cover_status_follows_controls"
	public static let innerHidesStatusBarKey = "duo_inner_hides_status_bar"
	public static let doubleTapSeekKey = "double_tap_seek_enabled"
	public static let doubleTapSecondsKey = "double_tap_seek_seconds"
	public static let seekResistanceKey = "seek_bar_resistance"
	public static let skipIntervals = [5, 10, 15, 30]

	public static func doubleTapSeconds(from defaults: UserDefaults) -> Int {
		let value = defaults.integer(forKey: doubleTapSecondsKey)
		return skipIntervals.contains(value) ? value : 10
	}

	public static func seekResistance(from defaults: UserDefaults) -> SeekBarResistance {
		SeekBarResistance(rawValue: defaults.string(forKey: seekResistanceKey) ?? "") ?? .standard
	}

	public static let duoCoverPlayerBleedRatioKey = "duo_cover_player_bleed_ratio"
	public static let duoCoverAdaptiveStatusBarKey = "duo_cover_adaptive_status_bar"
	public static let fullScreenSwipeBackEnabledKey = "full_screen_swipe_back_enabled"
	public static let highEnergyBarEnabledKey = "player.highEnergyBarEnabled"
	public static let aiVideoSummaryEnabledKey = "player.aiVideoSummaryEnabled"
	public static let loadingDisplayModeKey = "player.loadingDisplayMode"
	public static let speedCapsulePersistenceKey = "player.speedCapsulePersistence"
	public static let interactionHapticsEnabledKey = "player.interactionHapticsEnabled"
	public static let dynamicVideoHapticsEnabledKey = "player.dynamicVideoHapticsEnabled"
	public static let defaultWifiAudioQuality: AudioQualityTier = .hiRes
	public static let defaultCellularAudioQuality: AudioQualityTier = .k192

	public static var wifiQuality: Int {
		get {
			let value = UserDefaults.standard.integer(forKey: "wifi_quality")
			return value > 0 ? value : 116
		}
		set { UserDefaults.standard.set(newValue, forKey: "wifi_quality") }
	}

	public static var cellularQuality: Int {
		get {
			let value = UserDefaults.standard.integer(forKey: "cellular_quality")
			return value > 0 ? value : 64
		}
		set { UserDefaults.standard.set(newValue, forKey: "cellular_quality") }
	}

	public static func preferredQuality(for network: NetworkType) -> Int {
		switch network {
		case .wifi: return wifiQuality
		case .cellular: return cellularQuality
		}
	}

	public static var wifiAudioQuality: AudioQualityTier {
		get {
			AudioQualityTier(rawValue: UserDefaults.standard.integer(forKey: "wifi_audio_quality"))
				?? defaultWifiAudioQuality
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: "wifi_audio_quality") }
	}

	public static var cellularAudioQuality: AudioQualityTier {
		get {
			AudioQualityTier(rawValue: UserDefaults.standard.integer(forKey: "cellular_audio_quality"))
				?? defaultCellularAudioQuality
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: "cellular_audio_quality") }
	}

	public static func preferredAudioQuality(for network: NetworkType) -> AudioQualityTier {
		switch network {
		case .wifi: return wifiAudioQuality
		case .cellular: return cellularAudioQuality
		}
	}

	public static var playbackOrder: PlaybackOrder {
		get {
			if let raw = UserDefaults.standard.string(forKey: "playback_order"),
			   let order = PlaybackOrder(rawValue: raw) {
				return order
			}
			return UserDefaults.standard.bool(forKey: "loop_playback") ? .loopOne : .playNext
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: "playback_order") }
	}

	public static var ambientModeEnabled: Bool {
		get {
			guard let value = UserDefaults.standard.object(
				forKey: ambientModeDefaultsKey
			) as? Bool else { return true }
			return value
		}
		set { UserDefaults.standard.set(newValue, forKey: ambientModeDefaultsKey) }
	}

	public static var animeSkipIntroOutro: Bool {
		get { UserDefaults.standard.bool(forKey: "anime_skip_op_ed") }
		set { UserDefaults.standard.set(newValue, forKey: "anime_skip_op_ed") }
	}

	public static var highEnergyBarEnabled: Bool {
		get {
			PlayerDefaultBool.resolve(
				key: highEnergyBarEnabledKey,
				defaultValue: true
			)
		}
		set { UserDefaults.standard.set(newValue, forKey: highEnergyBarEnabledKey) }
	}

	public static var aiVideoSummaryEnabled: Bool {
		get {
			PlayerDefaultBool.resolve(
				key: aiVideoSummaryEnabledKey,
				defaultValue: true
			)
		}
		set { UserDefaults.standard.set(newValue, forKey: aiVideoSummaryEnabledKey) }
	}

	public static var interactionHapticsEnabled: Bool {
		get {
			PlayerDefaultBool.resolve(
				key: interactionHapticsEnabledKey,
				defaultValue: true
			)
		}
		set { UserDefaults.standard.set(newValue, forKey: interactionHapticsEnabledKey) }
	}

	public static var dynamicVideoHapticsEnabled: Bool {
		get {
			PlayerDefaultBool.resolve(
				key: dynamicVideoHapticsEnabledKey,
				defaultValue: false
			)
		}
		set { UserDefaults.standard.set(newValue, forKey: dynamicVideoHapticsEnabledKey) }
	}

	public static var backgroundAudioEnabled: Bool {
		get { UserDefaults.standard.object(forKey: "background_audio_enabled") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "background_audio_enabled") }
	}

	public static var cdnFallbackEnabled: Bool {
		get { UserDefaults.standard.object(forKey: "cdn_fallback_enabled") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "cdn_fallback_enabled") }
	}

	public static var pictureInPictureEnabled: Bool {
		get { UserDefaults.standard.object(forKey: "picture_in_picture_enabled") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "picture_in_picture_enabled") }
	}

	public static var inAppMiniPlayerEnabled: Bool {
		get {
			PlayerDefaultBool.resolve(
				key: inAppMiniPlayerDefaultsKey,
				defaultValue: true
			)
		}
		set { UserDefaults.standard.set(newValue, forKey: inAppMiniPlayerDefaultsKey) }
	}

	public static var portraitVideoMode: PortraitVideoPresentationMode {
		get { portraitVideoMode(from: .standard) }
		set { setPortraitVideoMode(newValue, in: .standard) }
	}

	public static func portraitVideoMode(from defaults: UserDefaults) -> PortraitVideoPresentationMode {
		guard let raw = defaults.string(forKey: portraitVideoModeKey),
			  let mode = PortraitVideoPresentationMode(rawValue: raw) else {
			return .inlineExpandable
		}
		return mode
	}

	public static func setPortraitVideoMode(
		_ mode: PortraitVideoPresentationMode,
		in defaults: UserDefaults
	) {
		defaults.set(mode.rawValue, forKey: portraitVideoModeKey)
	}

	public static var liveImmersiveMode: LiveImmersivePresentationMode {
		get { liveImmersiveMode(from: .standard) }
		set { setLiveImmersiveMode(newValue, in: .standard) }
	}

	public static func liveImmersiveMode(from defaults: UserDefaults) -> LiveImmersivePresentationMode {
		guard let raw = defaults.string(forKey: liveImmersiveModeKey),
			  let mode = LiveImmersivePresentationMode(rawValue: raw) else {
			return .portraitOnly
		}
		return mode
	}

	public static func setLiveImmersiveMode(
		_ mode: LiveImmersivePresentationMode,
		in defaults: UserDefaults
	) {
		defaults.set(mode.rawValue, forKey: liveImmersiveModeKey)
	}

	public static var duoCoverPlayerMode: DuoCoverPlayerMode {
		get { duoCoverPlayerMode(from: .standard) }
		set { setDuoCoverPlayerMode(newValue, in: .standard) }
	}

	public static func duoCoverPlayerMode(from defaults: UserDefaults) -> DuoCoverPlayerMode {
		duoCoverPlayerBleedRatio(from: defaults) < 0.5 ? .sideRail : .fullWidth
	}

	public static func setDuoCoverPlayerMode(_ mode: DuoCoverPlayerMode, in defaults: UserDefaults) {
		setDuoCoverPlayerBleedRatio(mode.bleedRatio, in: defaults)
	}

	public static var duoCoverAdaptiveStatusBar: Bool {
		get { duoCoverAdaptiveStatusBar(from: .standard) }
		set { setDuoCoverAdaptiveStatusBar(newValue, in: .standard) }
	}

	public static func duoCoverAdaptiveStatusBar(from defaults: UserDefaults) -> Bool {
		defaults.object(forKey: duoCoverAdaptiveStatusBarKey) as? Bool ?? true
	}

	public static func setDuoCoverAdaptiveStatusBar(_ enabled: Bool, in defaults: UserDefaults) {
		defaults.set(enabled, forKey: duoCoverAdaptiveStatusBarKey)
	}

	public static var duoCoverPlayerBleedRatio: Double {
		get { duoCoverPlayerBleedRatio(from: .standard) }
		set { setDuoCoverPlayerBleedRatio(newValue, in: .standard) }
	}

	public static func duoCoverPlayerBleedRatio(from defaults: UserDefaults) -> Double {
		guard let stored = defaults.object(forKey: duoCoverPlayerBleedRatioKey) as? NSNumber else {
			return 1.0
		}
		let value = stored.doubleValue
		guard value.isFinite else { return 1.0 }
		return min(max(value, 0.0), 1.0)
	}

	public static func setDuoCoverPlayerBleedRatio(_ ratio: Double, in defaults: UserDefaults) {
		let clamped = ratio.isFinite ? min(max(ratio, 0.0), 1.0) : 1.0
		defaults.set(clamped, forKey: duoCoverPlayerBleedRatioKey)
	}

	public static func duoCoverHorizontalInsets(
		safeArea: UIEdgeInsets,
		bleedRatio: Double? = nil
	) -> UIEdgeInsets {
		let ratio = bleedRatio ?? duoCoverPlayerBleedRatio
		let clamped = ratio.isFinite ? min(max(ratio, 0.0), 1.0) : 1.0
		let retain = CGFloat(1.0 - clamped)
		return UIEdgeInsets(
			top: 0,
			left: (max(0, safeArea.left) * retain).rounded(),
			bottom: 0,
			right: (max(0, safeArea.right) * retain).rounded()
		)
	}

	public static var fullScreenSwipeBackEnabled: Bool {
		get { fullScreenSwipeBackEnabled(from: .standard) }
		set { setFullScreenSwipeBackEnabled(newValue, in: .standard) }
	}

	public static func fullScreenSwipeBackEnabled(from defaults: UserDefaults) -> Bool {
		defaults.object(forKey: fullScreenSwipeBackEnabledKey) as? Bool ?? false
	}

	public static func setFullScreenSwipeBackEnabled(_ enabled: Bool, in defaults: UserDefaults) {
		defaults.set(enabled, forKey: fullScreenSwipeBackEnabledKey)
	}

	public static var loadingDisplayMode: PlayerLoadingDisplayMode {
		get { loadingDisplayMode(from: .standard) }
		set { setLoadingDisplayMode(newValue, in: .standard) }
	}

	public static func loadingDisplayMode(from defaults: UserDefaults = .standard) -> PlayerLoadingDisplayMode {
		if let raw = defaults.string(forKey: loadingDisplayModeKey),
		   let mode = PlayerLoadingDisplayMode(rawValue: raw) {
			return mode
		}
		return defaults.bool(forKey: "show_network_speed") ? .seekBarCapsule : .centerOverlay
	}

	public static func setLoadingDisplayMode(
		_ mode: PlayerLoadingDisplayMode,
		in defaults: UserDefaults = .standard
	) {
		defaults.set(mode.rawValue, forKey: loadingDisplayModeKey)
		defaults.set(mode == .seekBarCapsule, forKey: "show_network_speed")
	}

	public static var speedCapsulePersistence: PlayerSpeedCapsulePersistence {
		get { speedCapsulePersistence(from: .standard) }
		set { setSpeedCapsulePersistence(newValue, in: .standard) }
	}

	public static func speedCapsulePersistence(from defaults: UserDefaults = .standard) -> PlayerSpeedCapsulePersistence {
		guard let raw = defaults.string(forKey: speedCapsulePersistenceKey),
			  let parsed = PlayerSpeedCapsulePersistence(rawValue: raw) else {
			return .bufferingOrControlsOnly
		}
		return parsed
	}

	public static func setSpeedCapsulePersistence(
		_ persistence: PlayerSpeedCapsulePersistence,
		in defaults: UserDefaults = .standard
	) {
		defaults.set(persistence.rawValue, forKey: speedCapsulePersistenceKey)
	}

	public static var playbackContinuationConfiguration: PlaybackContinuationConfiguration {
		PlaybackContinuationConfiguration(
			backgroundAudioEnabled: backgroundAudioEnabled,
			pictureInPictureEnabled: pictureInPictureEnabled
		)
	}

	public static var resumePlayback: Bool {
		get {
			UserDefaults.standard.object(forKey: "resume_playback") as? Bool
				?? UserDefaults.standard.object(forKey: "anime_resume_playback") as? Bool
				?? true
		}
		set { UserDefaults.standard.set(newValue, forKey: "resume_playback") }
	}

	public static var preferredCodec: VideoCodecPreference {
		get {
			guard let raw = UserDefaults.standard.string(forKey: "preferred_codec"),
				  let preference = VideoCodecPreference(rawValue: raw) else { return .auto }
			return preference
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: "preferred_codec") }
	}

	public static var hardwareDecodeEnabled: Bool {
		get { UserDefaults.standard.object(forKey: "hardware_decode") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "hardware_decode") }
	}

	public enum PreloadStrategy: String, CaseIterable {
		case minimal, standard, extended, maximum

		public var maxBufferDuration: Double {
			switch self {
			case .minimal: 15
			case .standard: 30
			case .extended: 60
			case .maximum: 120
			}
		}

		public var label: String {
			switch self {
			case .minimal: String(localized: "Minimal (15s)")
			case .standard: String(localized: "Standard (30s)")
			case .extended: String(localized: "Extended (60s)")
			case .maximum: String(localized: "Maximum (120s)")
			}
		}
	}

	public static var preloadStrategy: PreloadStrategy {
		get {
			PreloadStrategy(rawValue: UserDefaults.standard.string(forKey: "preload_strategy") ?? "") ?? .extended
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: "preload_strategy") }
	}

	public static func clearDebugOnlyPlaybackExperiments() {
		let retiredKeys = [
			"settime_seek_experiment",
			"prefetch_filter_experiment",
			"pitch_corrected_rate",
			"patha_pitch_enabled_v2"
		]
		for key in retiredKeys where UserDefaults.standard.object(forKey: key) != nil {
			UserDefaults.standard.removeObject(forKey: key)
		}
	}
}

public enum VideoCodecPreference: String, CaseIterable, Sendable {
	case auto
	case avc
	case hevc
	case av1

	public var label: String {
		switch self {
		case .auto: String(localized: "Auto")
		case .avc: "AVC (H.264)"
		case .hevc: "HEVC (H.265)"
		case .av1: "AV1"
		}
	}

	public var shortLabel: String {
		switch self {
		case .auto: String(localized: "Auto")
		case .avc: "AVC"
		case .hevc: "HEVC"
		case .av1: "AV1"
		}
	}

	public func matches(_ codecs: String) -> Bool {
		switch self {
		case .auto: true
		case .avc: codecs.hasPrefix("avc") || codecs.hasPrefix("h264")
		case .hevc: codecs.hasPrefix("hev") || codecs.hasPrefix("hvc") || codecs.hasPrefix("dvh")
		case .av1: codecs.hasPrefix("av01") || codecs.hasPrefix("av1")
		}
	}

	public static func from(codecs: String) -> VideoCodecPreference? {
		[.avc, .hevc, .av1].first { $0.matches(codecs) }
	}
}

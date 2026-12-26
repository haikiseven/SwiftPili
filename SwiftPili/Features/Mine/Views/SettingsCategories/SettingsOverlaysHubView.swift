import UIKit

enum SettingsOverlayShortcut: String, CaseIterable, Hashable, Sendable {
	case danmaku
	case subtitles
	case sponsorBlock

	var localizedTitle: String {
		switch self {
		case .danmaku: String(localized: "Danmaku")
		case .subtitles: String(localized: "Subtitles")
		case .sponsorBlock: String(localized: "SponsorBlock")
		}
	}

	var symbol: String {
		switch self {
		case .danmaku: "bubble.left.and.text.bubble.right"
		case .subtitles: "captions.bubble"
		case .sponsorBlock: "shield.lefthalf.filled"
		}
	}

	var iconTint: UIColor {
		switch self {
		case .danmaku: .systemTeal
		case .subtitles: .systemCyan
		case .sponsorBlock: .systemMint
		}
	}

	var detail: SettingsDetail {
		switch self {
		case .danmaku: .danmaku
		case .subtitles: .subtitles
		case .sponsorBlock: .sponsorBlock
		}
	}

	@MainActor var summary: String {
		switch self {
		case .danmaku:
			SettingsFormRow.onOff(DanmakuFeatureGate.isEnabled())
		case .subtitles:
			SubtitleStylePreferences.shared.hasAutoSubtitleBehaviorEnabled
				? String(localized: "Auto") : String(localized: "Manual")
		case .sponsorBlock:
			SettingsFormRow.onOff(SponsorBlockManager.shared.isEnabled)
		}
	}
}

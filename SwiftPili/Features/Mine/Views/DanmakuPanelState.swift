import Foundation

struct DanmakuPanelState: Equatable {
	typealias Preferences = DanmakuRenderPreferences

	enum Toggle: CaseIterable {
		case scroll, top, bottom, smartMask, subtitles, interactiveCards

		var key: String {
			switch self {
			case .scroll: Preferences.showScrollKey
			case .top: Preferences.showTopKey
			case .bottom: Preferences.showBottomKey
			case .smartMask: Preferences.smartMaskKey
			case .subtitles: Preferences.avoidOverlapKey
			case .interactiveCards: Preferences.interactiveCardsKey
			}
		}

		var initial: Bool {
			switch self {
			case .scroll, .top, .bottom: true
			case .smartMask: Preferences.defaultSmartMask
			case .subtitles: Preferences.defaultAvoidOverlap
			case .interactiveCards: Preferences.defaultInteractiveCards
			}
		}
	}

	let presentation: DanmakuPresentation
	let opacity: Double
	let fontScale: Double
	let area: Double
	let lifetime: Double
	let enabled: Set<Toggle>

	init(presentation: DanmakuPresentation, defaults: UserDefaults) {
		self.presentation = presentation
		// Read only the panel keys, without loading or normalizing the blocklists on every step.
		func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
			guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return fallback }
			return min(range.upperBound, max(range.lowerBound, value))
		}
		opacity = number(Preferences.opacityKey, Preferences.defaultOpacity, Preferences.opacityRange)
		let inline = number(Preferences.fontScaleKey, Preferences.defaultFontScale, Preferences.fontScaleRange)
		fontScale = presentation == .inline ? inline
			: number(Preferences.fullscreenFontScaleKey, inline, Preferences.fontScaleRange)
		area = number(Preferences.displayAreaKey, Preferences.defaultDisplayArea, Preferences.displayAreaRange)
		lifetime = number(Preferences.scrollLifetimeKey, Preferences.defaultScrollLifetime, Preferences.scrollLifetimeRange)
		enabled = Set(Toggle.allCases.filter { defaults.object(forKey: $0.key) as? Bool ?? $0.initial })
	}

	var isDefault: Bool {
		abs(opacity - Preferences.defaultOpacity) < 0.005
			&& abs(fontScale - Preferences.defaultFontScale) < 0.005
			&& abs(lifetime - Preferences.defaultScrollLifetime) < 0.05
			&& abs(area - Preferences.defaultDisplayArea) < 0.005
			&& Toggle.allCases.allSatisfy { enabled.contains($0) == $0.initial }
	}

	func setFontScale(_ value: Double, in defaults: UserDefaults) {
		switch presentation {
		case .inline: Preferences.setInlineFontScale(value, in: defaults)
		case .fullscreen: defaults.set(value, forKey: Preferences.fullscreenFontScaleKey)
		}
	}

	func reset(in defaults: UserDefaults) {
		defaults.set(Preferences.defaultOpacity, forKey: Preferences.opacityKey)
		setFontScale(Preferences.defaultFontScale, in: defaults)
		defaults.set(Preferences.defaultScrollLifetime, forKey: Preferences.scrollLifetimeKey)
		defaults.set(Preferences.defaultDisplayArea, forKey: Preferences.displayAreaKey)
		for toggle in Toggle.allCases { defaults.set(toggle.initial, forKey: toggle.key) }
	}
}

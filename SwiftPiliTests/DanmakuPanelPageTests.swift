import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct DanmakuPanelPageTests {
	private typealias P = DanmakuRenderPreferences

	@Test func panelCloseTargetsKeepTheDiscSmallerThanTheHitArea() throws {
		try withDefaults { defaults in
			let panel = DanmakuPanelPage(presentation: .fullscreen, overlay: true, defaults: defaults)
			let share = VideoShareStudioView(frame: .zero)
			let tray = CommentMentionTrayView(frame: .zero)
			for root in [panel as UIView, share, tray] {
				root.isHidden = false
				root.frame = CGRect(x: 0, y: 0, width: 336, height: 480)
				root.layoutIfNeeded()
				let close = try button(root, String(localized: "Close"))
				let size = close.bounds.size
				let edge = close.convert(CGPoint(x: 2, y: 22), to: root)
				#expect(root.hitTest(edge, with: nil) === close)
				#expect(size == CGSize(width: 44, height: 44))
				let insets = try #require(close.configuration?.background.backgroundInsets)
				#expect(size.width - insets.leading - insets.trailing == 30)
				#expect(size.height - insets.top - insets.bottom == 30)
			}
		}
	}

	private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
		let suite = "DanmakuPanelPageTests.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		try test(defaults)
	}

	private func descendants<T: UIView>(_ root: UIView, _ type: T.Type) -> [T] {
		var result: [T] = []
		for view in root.subviews {
			if let match = view as? T { result.append(match) }
			result += descendants(view, type)
		}
		return result
	}

	private func button(_ root: UIView, _ label: String) throws -> UIButton {
		try #require(descendants(root, UIButton.self).first { $0.accessibilityLabel == label })
	}

	@Test func inheritedFontIsFrozenWhenInlineChangesAndResetOnlyTouchesPresentedFont() throws {
		try withDefaults { defaults in
			defaults.set(1.3, forKey: P.fontScaleKey)
			defaults.set(["keep"], forKey: P.blockKeywordsKey)
			defaults.set(["hash"], forKey: P.blockSenderHashesKey)
			let page = DanmakuPanelPage(presentation: .inline, overlay: false, defaults: defaults)
			let font = try #require(descendants(page, DanmakuPanelStepper.self).last)
			let reset = try button(page, String(localized: "Reset"))
			#expect(font.accessibilityLabel == String(localized: "Font Size"))
			#expect(font.accessibilityValue == "130%")
			#expect(defaults.object(forKey: P.fullscreenFontScaleKey) == nil)
			font.accessibilityIncrement()
			#expect(font.accessibilityValue == "140%")
			#expect(defaults.double(forKey: P.fullscreenFontScaleKey) == 1.3)
			page.configure(presentation: .fullscreen, accent: .orange, onClose: {})
			#expect(font.accessibilityLabel == String(localized: "Fullscreen Font Size"))
			#expect(font.accessibilityValue == "130%")
			font.accessibilityDecrement()
			#expect(font.accessibilityValue == "120%")
			reset.sendActions(for: .touchUpInside)
			#expect(!reset.isEnabled)
			#expect(defaults.double(forKey: P.fullscreenFontScaleKey) == P.defaultFontScale)
			#expect(abs(defaults.double(forKey: P.fontScaleKey) - 1.4) < 0.0001)
			font.accessibilityIncrement()
			page.configure(presentation: .inline, accent: .orange, onClose: {})
			#expect(reset.isEnabled)
			reset.sendActions(for: .touchUpInside)
			#expect(defaults.double(forKey: P.fontScaleKey) == P.defaultFontScale)
			#expect(abs(defaults.double(forKey: P.fullscreenFontScaleKey) - 1.1) < 0.0001)
			#expect(defaults.stringArray(forKey: P.blockKeywordsKey) == ["keep"])
			#expect(defaults.stringArray(forKey: P.blockSenderHashesKey) == ["hash"])
		}
	}

	@Test func typeAndProtectionPillsToggleIndependentlyAndResetTogether() throws {
		try withDefaults { defaults in
			let page = DanmakuPanelPage(presentation: .fullscreen, overlay: true, defaults: defaults)
			let reset = try button(page, String(localized: "Reset"))
			#expect(!reset.isEnabled)
			let options = [
				(String(localized: "Scroll"), P.showScrollKey),
				(String(localized: "Top Position"), P.showTopKey),
				(String(localized: "Bottom"), P.showBottomKey),
				(String(localized: "Smart Anti-Occlusion"), P.smartMaskKey),
				(String(localized: "Keep Subtitles Clear"), P.avoidOverlapKey),
				(String(localized: "Interactive Polls & Ratings"), P.interactiveCardsKey)
			]
			for (name, key) in options {
				let pill = try button(page, name)
				#expect(pill.accessibilityTraits.contains(.selected))
				#expect(pill.accessibilityValue == String(localized: "On"))
				pill.sendActions(for: .touchUpInside)
				#expect(defaults.object(forKey: key) as? Bool == false)
				#expect(!pill.accessibilityTraits.contains(.selected))
				#expect(pill.accessibilityValue == String(localized: "Off"))
				#expect(reset.isEnabled)
			}
			reset.sendActions(for: .touchUpInside)
			for (name, key) in options {
				let pill = try button(page, name)
				#expect(defaults.bool(forKey: key))
				#expect(pill.isSelected)
			}
			#expect(!reset.isEnabled)
		}
	}

	@Test func customAreaAndNearestSpeedAreNotOverwrittenUntilTapped() throws {
		try withDefaults { defaults in
			defaults.set(0.4, forKey: P.displayAreaKey)
			defaults.set(6.7, forKey: P.scrollLifetimeKey)
			let page = DanmakuPanelPage(presentation: .inline, overlay: false, defaults: defaults)
			for preset in DanmakuAreaPreset.allCases {
				let pill = try button(page, preset.globalTitle)
				#expect(!pill.isSelected)
			}
			let fast = try button(page, DanmakuSpeedPreset.fast.globalTitle)
			#expect(fast.isSelected)
			#expect(defaults.double(forKey: P.scrollLifetimeKey) == 6.7)
			#expect(defaults.double(forKey: P.displayAreaKey) == 0.4)
			let area = try button(page, DanmakuAreaPreset.threeQuarters.globalTitle)
			let slow = try button(page, DanmakuSpeedPreset.slow.globalTitle)
			area.sendActions(for: .touchUpInside)
			slow.sendActions(for: .touchUpInside)
			#expect(area.isSelected && slow.isSelected && !fast.isSelected)
			#expect(defaults.double(forKey: P.displayAreaKey) == 0.75)
			#expect(defaults.double(forKey: P.scrollLifetimeKey) == 12)
			try button(page, String(localized: "Reset")).sendActions(for: .touchUpInside)
			#expect(defaults.double(forKey: P.displayAreaKey) == P.defaultDisplayArea)
			#expect(defaults.double(forKey: P.scrollLifetimeKey) == P.defaultScrollLifetime)
		}
	}

	@Test func opacityCancellationRoundingAndVoiceOverBounds() throws {
		try withDefaults { defaults in
			defaults.set(0.94, forKey: P.opacityKey)
			let page = DanmakuPanelPage(presentation: .inline, overlay: false, defaults: defaults)
			let opacity = try #require(descendants(page, DanmakuPanelStepper.self).first)
			let title = String(localized: "Opacity")
			let plus = try button(opacity, String(format: String(localized: "Increase %@"), title))
			let minus = try button(opacity, String(format: String(localized: "Decrease %@"), title))
			#expect(opacity.isAccessibilityElement && opacity.accessibilityTraits.contains(.adjustable))
			#expect(opacity.accessibilityLabel == title)
			plus.sendActions(for: .touchDown)
			plus.sendActions(for: .touchCancel)
			#expect(defaults.double(forKey: P.opacityKey) == 0.94)
			plus.sendActions(for: .touchUpInside)
			#expect(!plus.isEnabled && opacity.accessibilityValue == "100%")
			opacity.accessibilityIncrement()
			#expect(defaults.double(forKey: P.opacityKey) == 1)
			minus.sendActions(for: .touchUpInside)
			#expect(plus.isEnabled && opacity.accessibilityValue == "95%")
			for _ in 0..<21 { opacity.accessibilityDecrement() }
			#expect(!minus.isEnabled && opacity.accessibilityValue == "0%")
			#expect(defaults.double(forKey: P.opacityKey) == 0)
		}
	}

	@Test func overlayFitsOrScrollsAndRebindingReplacesCloseHandler() throws {
		try withDefaults { defaults in
			let page = DanmakuPanelPage(presentation: .fullscreen, overlay: true, defaults: defaults)
			#expect(page.overrideUserInterfaceStyle == .dark)
			let full = page.sizeThatFits(CGSize(width: 720, height: 2000))
			let short = page.sizeThatFits(CGSize(width: 720, height: 140))
			#expect(short == CGSize(width: 336, height: 140))
			#expect(full.width == 336 && full.height > short.height)
			page.frame.size = short
			page.layoutIfNeeded()
			#expect(page.isScrollEnabled && page.contentSize.height == full.height)
			let last = try #require(descendants(page, DanmakuPanelStepper.self).last)
			let bottom = last.convert(last.bounds, to: page).maxY
			#expect(bottom > short.height && abs(bottom + 12 - full.height) < 1)
			page.frame.size = full
			page.layoutIfNeeded()
			#expect(!page.isScrollEnabled)
			var calls = 0
			page.configure(presentation: .fullscreen, accent: .orange) { calls += 10 }
			page.configure(presentation: .fullscreen, accent: .orange) { calls += 1 }
			let close = try button(page, String(localized: "Close"))
			close.sendActions(for: .touchUpInside)
			page.detach()
			close.sendActions(for: .touchUpInside)
			last.accessibilityIncrement()
			try button(page, String(localized: "Scroll")).sendActions(for: .touchUpInside)
			#expect(defaults.object(forKey: P.fullscreenFontScaleKey) == nil)
			#expect(defaults.object(forKey: P.showScrollKey) == nil)
			#expect(calls == 1)
		}
	}

	@Test func sheetControllerUsesNativeNavigationBarWithLeftCloseAndTrailingReset() throws {
		try withDefaults { defaults in
			let controller = DanmakuPanelSheetController(presentation: .inline, defaults: defaults)
			var closes = 0
			controller.loadViewIfNeeded()
			controller.configure(presentation: .inline, accent: .orange) { closes += 1 }
			let close = try #require(controller.navigationItem.leftBarButtonItem)
			let reset = try #require(controller.navigationItem.rightBarButtonItem)
			#expect(controller.title == String(localized: "Danmaku Settings"))
			#expect(!reset.isEnabled)
			let scroll = try button(controller.panel, String(localized: "Scroll"))
			scroll.sendActions(for: .touchUpInside)
			#expect(reset.isEnabled)
			reset.primaryAction?.performWithSender(reset, target: nil)
			#expect(!reset.isEnabled)
			close.primaryAction?.performWithSender(close, target: nil)
			#expect(closes == 1)
			controller.detach()
		}
	}
}

import SwiftUI

extension View {
	func measuringContentWidth(into width: Binding<CGFloat>) -> some View {
		onGeometryChange(for: CGFloat.self) { proxy in
			proxy.size.width
		} action: { measured in
			guard measured > 0, abs(width.wrappedValue - measured) > 0.5 else { return }
			width.wrappedValue = measured
		}
	}
}

enum SettingsScaffoldingMetrics {
	static let floatingTabBarClearance: CGFloat = 58

	@MainActor
	static func bottomClearance(for traitCollection: UITraitCollection) -> CGFloat {
		let showsSidebar = ShellNavigationPolicy.showsSidebar(
			isPad: traitCollection.userInterfaceIdiom == .pad,
			isRegularWidth: traitCollection.horizontalSizeClass == .regular
		)
		return showsSidebar ? 0 : floatingTabBarClearance
	}
}

enum FeedWidth {
	@MainActor
	static var seed: CGFloat {
		let width = windowWidth
		return max(0, width - FeedColumnPolicy.horizontalMargin(for: width) * 2)
	}

	@MainActor
	static var fullContainerSeed: CGFloat {
		windowWidth
	}

	@MainActor
	static func fullContainerSeed(cappedTo limit: CGFloat) -> CGFloat {
		min(fullContainerSeed, max(0, limit))
	}

	@MainActor
	private static var windowWidth: CGFloat {
		if let frame = AppWindowMetrics.frameInScreen, frame.width > 0 { return frame.width }
		return WindowMetricsFallback.currentWidth
	}
}

extension Font {
	static func app(_ style: AppTextStyle) -> Font {
		switch style {
		case .title1: .title
		case .title2: .title2
		case .title3: .title3
		case .headline: .headline
		case .body: .body
		case .callout: .callout
		case .subheadline: .subheadline
		case .footnote: .footnote
		case .caption: .caption
		case .caption2: .caption2
		}
	}
}

private struct AppFontModifier: ViewModifier {
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.verticalSizeClass) private var verticalSizeClass
	let role: AppTextRole
	let monospacedDigit: Bool

	func body(content: Content) -> some View {
		let isRegular = sizeClass == .regular && verticalSizeClass == .regular
		let font = Font.app(AppTypeScale.style(role, isRegularWidth: isRegular))
		content.font(monospacedDigit ? font.monospacedDigit() : font)
	}
}

extension View {
	func appFont(_ role: AppTextRole, monospacedDigit: Bool = false) -> some View {
		modifier(AppFontModifier(role: role, monospacedDigit: monospacedDigit))
	}
}

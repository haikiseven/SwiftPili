import Foundation
import UIKit

@MainActor
enum DeviceCapability {
	// Window-level fallbacks for services without a presenting view; layout code should use its own bounds and traits.
	// Large phones report a regular width in landscape, so only regular width with regular height counts as an expanded canvas.
	nonisolated static func isExpandedRegularCanvas(
		horizontalSizeClass: UIUserInterfaceSizeClass,
		verticalSizeClass: UIUserInterfaceSizeClass
	) -> Bool {
		horizontalSizeClass == .regular && verticalSizeClass == .regular
	}

	nonisolated static func isExpandedRegularCanvas(for traitCollection: UITraitCollection) -> Bool {
		isExpandedRegularCanvas(
			horizontalSizeClass: traitCollection.horizontalSizeClass,
			verticalSizeClass: traitCollection.verticalSizeClass
		)
	}

	static func supportsOrientationLock(
		idiom: UIUserInterfaceIdiom,
		horizontalSizeClass: UIUserInterfaceSizeClass,
		verticalSizeClass: UIUserInterfaceSizeClass
	) -> Bool {
		idiom == .phone && !isExpandedRegularCanvas(
			horizontalSizeClass: horizontalSizeClass,
			verticalSizeClass: verticalSizeClass
		)
	}

	static func supportsPadDetailSplit(
		idiom: UIUserInterfaceIdiom,
		horizontalSizeClass: UIUserInterfaceSizeClass,
		verticalSizeClass: UIUserInterfaceSizeClass
	) -> Bool {
		idiom == .pad || isExpandedRegularCanvas(
			horizontalSizeClass: horizontalSizeClass,
			verticalSizeClass: verticalSizeClass
		)
	}

	static func usesCompactPortraitVideoFraming(
		idiom: UIUserInterfaceIdiom,
		horizontalSizeClass: UIUserInterfaceSizeClass,
		verticalSizeClass: UIUserInterfaceSizeClass
	) -> Bool {
		idiom == .phone && !isExpandedRegularCanvas(
			horizontalSizeClass: horizontalSizeClass,
			verticalSizeClass: verticalSizeClass
		)
	}

	private static func traits(for window: UIWindow? = nil) -> UITraitCollection? {
		(window ?? AppWindowMetrics.current)?.traitCollection
	}

	private static func isRegularCanvas(for window: UIWindow? = nil) -> Bool {
		guard let traits = traits(for: window) else { return false }
		return isExpandedRegularCanvas(
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass
		)
	}

	static func supportsOrientationLock(for window: UIWindow?) -> Bool {
		let currentTraits = traits(for: window)
		return supportsOrientationLock(
			idiom: UIDevice.current.userInterfaceIdiom,
			horizontalSizeClass: currentTraits?.horizontalSizeClass ?? .unspecified,
			verticalSizeClass: currentTraits?.verticalSizeClass ?? .unspecified
		)
	}

	static var supportsOrientationLock: Bool {
		supportsOrientationLock(for: nil)
	}

	static var supportsPadDetailSplit: Bool {
		let currentTraits = traits()
		return supportsPadDetailSplit(
			idiom: UIDevice.current.userInterfaceIdiom,
			horizontalSizeClass: currentTraits?.horizontalSizeClass ?? .unspecified,
			verticalSizeClass: currentTraits?.verticalSizeClass ?? .unspecified
		)
	}

	/// Native UITabBarController `.tabSidebar` and `.sidebarOnly` UITabGroup are supported on iPad only.
	static var supportsSidebarNavigation: Bool {
		UIDevice.current.userInterfaceIdiom == .pad
	}

	static var supportsPadFormSheetPresentation: Bool {
		isRegularCanvas()
	}

	/// Phones use 3:4 inline framing for portrait video; iPads and unfolded canvases keep 16:9.
	static var usesCompactPortraitVideoFraming: Bool {
		let currentTraits = traits()
		return usesCompactPortraitVideoFraming(
			idiom: UIDevice.current.userInterfaceIdiom,
			horizontalSizeClass: currentTraits?.horizontalSizeClass ?? .unspecified,
			verticalSizeClass: currentTraits?.verticalSizeClass ?? .unspecified
		)
	}

	/// Pad-class windows can omit SwiftUI top safe area propagation in fullscreen-capable detail hosts.
	static var requiresPadTopSafeAreaGuard: Bool {
		UIDevice.current.userInterfaceIdiom == .pad
	}

	static var supportsPadKeyboardDock: Bool {
		isRegularCanvas()
	}
}

enum WindowMetricsFallback {
	static let defaultSize = CGSize(width: 390, height: 844)
	static let defaultBounds = CGRect(origin: .zero, size: defaultSize)
	static var defaultWidth: CGFloat { defaultSize.width }

	@MainActor
	static var currentBounds: CGRect {
		if let bounds = AppWindowMetrics.resolvedBounds,
		   bounds.width > 0, bounds.height > 0 {
			return bounds
		}
		if let bounds = AppWindowMetrics.current?.bounds,
		   bounds.width > 0, bounds.height > 0 {
			return bounds
		}
		return defaultBounds
	}

	@MainActor
	static var currentSize: CGSize {
		currentBounds.size
	}

	@MainActor
	static var currentWidth: CGFloat {
		currentBounds.width
	}
}

// Window-local counters can coincide when a view moves between scenes. Use
// the region itself as the change signal. Views still query their own space.
private struct WindowDivision: UITraitDefinition {
	static let defaultValue = CGRect.null
}

final class DivisionTrackingWindow: UIWindow {
	// A frame-based root can have no constraints at launch. Ensure UIKit
	// still runs the first region-tracking constraint pass for this window.
	override class var requiresConstraintBasedLayout: Bool { true }

	private var lastDivision: CGRect?
	private var readDivision: (@MainActor (UIView) -> CGRect?)?

	func startTrackingDivision(read: @escaping @MainActor (UIView) -> CGRect? = { $0.activeDivision }) {
		readDivision = read
		setNeedsUpdateConstraints()
	}

	override func updateConstraints() {
		// UIKit tracks reserved-region reads here, even when bounds, safe area,
		// and size classes all stay unchanged.
		if let readDivision { publishDivisionChange(readDivision(self)) }
		super.updateConstraints()
	}

	override func layoutSubviews() {
		// Recheck after rotation, before laying out descendants. No deferred
		// task can skip a transient division that a child has already used.
		if let readDivision { publishDivisionChange(readDivision(self)) }
		super.layoutSubviews()
	}

	func publishDivisionChange(_ division: CGRect?) {
		guard lastDivision != division else { return }
		lastDivision = division
		traitOverrides[WindowDivision.self] = division ?? .null
	}
}

extension UIView {
	/// Register once when configuring a view. UIKit owns the registration and
	/// updates it when the view moves between windows or returns to a hierarchy.
	func trackDivisionLayout(_ onChange: (@MainActor () -> Void)? = nil) {
		registerForTraitChanges([WindowDivision.self]) { (view: UIView, _) in
			view.setNeedsLayout()
			onChange?()
		}
	}

	// Keep the first row of controls away from exposed phone corners.
	// A status bar or navigation bar can already provide this clearance.
	var phoneHeaderClearance: CGFloat {
		guard traitCollection.userInterfaceIdiom == .phone, let window else { return 0 }
		let top = convert(safeAreaLayoutGuide.layoutFrame, to: window).minY
		return max(0, 16 - max(0, top - window.bounds.minY))
	}

	var usesFoldingDetailLayout: Bool {
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *), let hostWindow = (self as? UIWindow) ?? self.window,
		   hostWindow.traitCollection.userInterfaceIdiom == .phone {
			// The cover has a vertical bar, the inner display a division
			// even when flat. Never infer a folding phone from width alone.
			return hostWindow.traitCollection.shellUsesVerticalBar ||
				!hostWindow.reservedRegions(kind: .division, options: .includeInactive).isEmpty
		}
		#endif
		return false
	}

	var isDuoCoverDisplay: Bool {
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *), let hostWindow = (self as? UIWindow) ?? self.window,
		   hostWindow.traitCollection.userInterfaceIdiom == .phone {
			return hostWindow.traitCollection.shellUsesVerticalBar
		}
		#endif
		return false
	}

	var isDuoInnerDisplay: Bool {
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *), let hostWindow = (self as? UIWindow) ?? self.window,
		   hostWindow.traitCollection.userInterfaceIdiom == .phone {
			return !hostWindow.reservedRegions(kind: .division, options: .includeInactive).isEmpty
		}
		#endif
		return false
	}

	var playerSafeInsets: UIEdgeInsets {
		DuoAdaptiveStatusBarController.shared.stableInsets(for: self)
	}

	/// Horizontal safe-area slice within `bounds` that clears a folding cover
	/// display's vertical system bar while keeping scrims edge-to-edge.
	var foldingInlineSafeFrame: CGRect {
		guard usesFoldingDetailLayout, safeAreaLayoutGuide.layoutFrame.width > 0 else { return bounds }
		let safe = bounds.inset(by: playerSafeInsets).intersection(bounds)
		guard !safe.isNull, safe.width > 0 else { return bounds }
		return CGRect(x: safe.minX, y: bounds.minY, width: safe.width, height: bounds.height)
	}

	// Inactive regions identify a folding display but never split content.
	var activeDivision: CGRect? {
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *) {
			return reservedRegions(kind: .division).first {
				$0.isActive && bounds.intersects($0.frame)
			}?.frame
		}
		#endif
		return nil
	}

	var activeVerticalDivision: CGRect? {
		guard let frame = activeDivision, frame.height > frame.width else { return nil }
		return frame
	}

	var activeHorizontalDivision: CGRect? {
		guard let frame = activeDivision, frame.width > frame.height else { return nil }
		return frame
	}
}

enum FeedColumnPolicy {
	enum Surface {
		case videoGrid
		case videoRow
		case liveGrid
		case termChips
	}

	private static let firstStep: CGFloat = 620

	// Content width already excludes the system bar and the page margins.
	// Three 176 pt cards fit before the wider tablet grid starts adding columns.
	private static let threeCoverWidth: CGFloat = 3 * 176 + 2 * AppSpacing.column

	private static func coverColumns(availableWidth: CGFloat, fourth: CGFloat, fifth: CGFloat) -> Int {
		if availableWidth < 2 * 136 + AppSpacing.column { return 1 }
		if availableWidth < threeCoverWidth { return 2 }
		if availableWidth < fourth { return 3 }
		if availableWidth < fifth { return 4 }
		return 5
	}

	static func homeGridColumns(width: CGFloat, divided: Bool, traits: UITraitCollection) -> Int {
		let accessibility = traits.preferredContentSizeCategory.isAccessibilityCategory
		if divided || accessibility {
			return homeColumns(.videoGrid, width: width, divided: divided, accessibility: accessibility)
		}
		return homeGridColumns(width: width, regularWidth: traits.horizontalSizeClass == .regular,
							   accessibility: accessibility)
	}

	static func homeGridColumns(width: CGFloat, regularWidth: Bool, accessibility: Bool) -> Int {
		let standard = columnCount(.videoGrid, availableWidth: width)
		guard regularWidth, !accessibility, width.isFinite, width >= firstStep else { return standard }
		// Width excludes the outer margins. Reserve space for each inter-item gap.
		let gap = UIKitFeedLayoutMetrics.gridColumnSpacing
		let minimumCardWidth: CGFloat = 196
		return max(standard, Int(min(8, (width + gap) / (minimumCardWidth + gap))))
	}

	static func homeColumns(_ surface: Surface, width: CGFloat, divided: Bool, accessibility: Bool) -> Int {
		let normal = columnCount(surface, availableWidth: width)
		guard width.isFinite, width > 0 else { return 1 }
		if divided {
			// Keep the middle gutter between cards. Allow at least 160 pt per grid cover.
			return (surface == .videoGrid || surface == .liveGrid) && !accessibility && width >= 676 ? 4 : 2
		}
		return accessibility ? max(1, normal / 2) : normal
	}

	static func columnCount(_ surface: Surface, availableWidth: CGFloat) -> Int {
		guard availableWidth.isFinite, availableWidth > 0 else { return 1 }
		switch surface {
		case .videoGrid:
			return coverColumns(availableWidth: availableWidth, fourth: 960, fifth: 1280)
		case .videoRow:
			if availableWidth < 660 { return 1 }
			if availableWidth < 1080 { return 2 }
			return 3
		case .liveGrid:
			return coverColumns(availableWidth: availableWidth, fourth: 920, fifth: 1260)
		case .termChips:
			if availableWidth < firstStep { return 2 }
			if availableWidth < 960 { return 3 }
			return 4
		}
	}

	static func posterColumns(width: CGFloat, divided: Bool, accessibility: Bool) -> Int {
		guard width.isFinite, width > 0 else { return 1 }
		if divided { return accessibility || width < 560 ? 2 : 4 }
		if accessibility { return width < 420 ? 1 : 2 }
		return pgcPosterColumnCount(availableWidth: width)
	}

	static func pgcPosterColumnCount(availableWidth: CGFloat) -> Int {
		guard availableWidth.isFinite, availableWidth > 0 else { return 3 }
		if availableWidth < firstStep { return 3 }
		if availableWidth < 840 { return 4 }
		if availableWidth < 1060 { return 5 }
		return 6
	}

	static func columnWidth(availableWidth: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
		guard count > 0, availableWidth.isFinite, availableWidth > 0 else { return 0 }
		let gaps = spacing * CGFloat(count - 1)
		return max(0, (availableWidth - gaps) / CGFloat(count))
	}

	static func shelfCardWidth(availableWidth: CGFloat) -> CGFloat {
		guard availableWidth.isFinite, availableWidth > 0 else { return 136 }
		if availableWidth < 520 { return 136 }
		if availableWidth < 760 { return 168 }
		if availableWidth < 1060 { return 196 }
		return 220
	}

	static func horizontalMargin(for containerWidth: CGFloat) -> CGFloat {
		guard containerWidth.isFinite, containerWidth >= 680 else { return AppSpacing.inset }
		return containerWidth < 1000 ? AppSpacing.mediumInset : AppSpacing.wideInset
	}

	// A book layout budgets its hinge and asymmetric panes separately.
	static func feedMargin(for width: CGFloat, divided: Bool) -> CGFloat {
		divided ? AppSpacing.inset : horizontalMargin(for: width)
	}

	static func scheduleMargin(for width: CGFloat, divided: Bool) -> CGFloat {
		max(divided ? AppSpacing.m : horizontalMargin(for: width), (width - 1040) / 2)
	}
}

enum PGCFollowedRailPolicy {
	static func cardWidth(availableWidth: CGFloat) -> CGFloat {
		guard availableWidth.isFinite, availableWidth > 0 else { return 96 }
		if availableWidth < 560 { return 96 }
		if availableWidth < 860 { return 120 }
		if availableWidth < 1120 { return 136 }
		return 156
	}
}

enum RowGeometry {
	static let coverToTextSpacing: CGFloat = 12
	static let libraryRowHorizontalInset: CGFloat = 16
}

enum RowCardMetrics {
	static let compactCoverWidth: CGFloat = 160
	static let maximumCoverWidth: CGFloat = 220
	static let coverFraction: CGFloat = 0.38
	static var coverToTextSpacing: CGFloat { RowGeometry.coverToTextSpacing }

	static func coverWidth(columnWidth: CGFloat?, isRegularWidth: Bool) -> CGFloat {
		guard isRegularWidth else { return compactCoverWidth }
		guard let columnWidth, columnWidth.isFinite, columnWidth > 0 else {
			return maximumCoverWidth
		}
		return min(columnWidth * coverFraction, maximumCoverWidth)
	}

	static func textWidth(columnWidth: CGFloat, isRegularWidth: Bool) -> CGFloat {
		let cover = coverWidth(columnWidth: columnWidth, isRegularWidth: isRegularWidth)
		return max(0, columnWidth - cover - coverToTextSpacing)
	}
}

enum LibraryRowMetrics {
	static let compactCoverWidth: CGFloat = 134
	static let maximumCoverWidth: CGFloat = 160
	static let coverFraction: CGFloat = 0.36
	static let maximumContentWidth: CGFloat = 1240

	static func contentWidth(for safeWidth: CGFloat) -> CGFloat {
		let margin = FeedColumnPolicy.horizontalMargin(for: safeWidth)
		return min(maximumContentWidth, max(1, safeWidth - 2 * margin))
	}

	static func coverWidth(columnWidth: CGFloat?, isRegularWidth: Bool) -> CGFloat {
		guard isRegularWidth else {
			if let columnWidth, columnWidth.isFinite, columnWidth > 0 {
				return min(compactCoverWidth, (columnWidth * 0.44).rounded(.down))
			}
			return compactCoverWidth
		}
		guard let columnWidth, columnWidth.isFinite, columnWidth > 0 else {
			return maximumCoverWidth
		}
		let minRegular = min(compactCoverWidth, (columnWidth * 0.44).rounded(.down))
		return min(max(columnWidth * coverFraction, minRegular), maximumCoverWidth)
	}

	static func textWidth(columnWidth: CGFloat, isRegularWidth: Bool) -> CGFloat {
		let cover = coverWidth(columnWidth: columnWidth, isRegularWidth: isRegularWidth)
		return max(0, columnWidth - cover - rowInsetsAndSpacing)
	}

	static var coverToTextSpacing: CGFloat { RowGeometry.coverToTextSpacing }
	static var horizontalInset: CGFloat { RowGeometry.libraryRowHorizontalInset }
	static var rowInsetsAndSpacing: CGFloat { horizontalInset * 2 + coverToTextSpacing }
}

enum CommentMediaMetrics {
	static let maxWidth: CGFloat = 360
}

enum ReadableWidth {
	static let feed: CGFloat = 740
	static let form: CGFloat = 680

	static func capped(_ availableWidth: CGFloat, to limit: CGFloat = feed) -> CGFloat {
		guard availableWidth.isFinite, availableWidth > 0 else { return limit }
		return min(availableWidth, limit)
	}
}

/// List and settings columns follow the usable window, independent of video orientation.
enum PadColumnLayout {
	static func allowsColumns(in size: CGSize, traits: UITraitCollection, minimumWidth: CGFloat) -> Bool {
		traits.userInterfaceIdiom == .pad && traits.horizontalSizeClass == .regular
			&& traits.verticalSizeClass != .compact && !traits.preferredContentSizeCategory.isAccessibilityCategory
			&& size.width.isFinite && size.height.isFinite && size.width >= minimumWidth && size.height >= 360
	}

	static func panes(in safe: CGRect, traits: UITraitCollection, rtl: Bool,
					  minimumWidth: CGFloat, primaryRange: ClosedRange<CGFloat>,
					  fraction: CGFloat, maximumWidth: CGFloat = .greatestFiniteMagnitude) -> DetailSplitPolicy.Panes? {
		guard allowsColumns(in: safe.size, traits: traits, minimumWidth: minimumWidth) else { return nil }
		let width = min(safe.width, maximumWidth)
		let frame = safe.insetBy(dx: (safe.width - width) / 2, dy: 0)
		let leading = min(primaryRange.upperBound, max(primaryRange.lowerBound, (width * fraction).rounded()))
		let (primary, companion) = frame.divided(atDistance: leading, from: rtl ? .maxXEdge : .minXEdge)
		return .init(primary: primary, companion: companion)
	}
}

enum DetailSplitPolicy {
	struct Panes: Equatable {
		let primary: CGRect
		let companion: CGRect
	}

	static func panes(in safe: CGRect, division: CGRect?, rtl: Bool, minimumWidth: CGFloat = companionMinimumWidth) -> Panes? {
		guard let division, division.height > division.width, safe.height >= 360,
			  safe.intersects(division), division.minX > safe.minX, division.maxX < safe.maxX else { return nil }
		let left = CGRect(x: safe.minX, y: safe.minY, width: division.minX - safe.minX, height: safe.height)
		let right = CGRect(x: division.maxX, y: safe.minY, width: safe.maxX - division.maxX, height: safe.height)
		guard left.size.width >= minimumWidth, right.size.width >= minimumWidth else { return nil }
		return Panes(primary: rtl ? right : left, companion: rtl ? left : right)
	}

	static func horizontalPanes(in safe: CGRect, division: CGRect?, minimumHeight: CGFloat = 200) -> Panes? {
		guard let division, division.width > division.height, safe.width >= 320,
			  safe.intersects(division), division.minY > safe.minY, division.maxY < safe.maxY else { return nil }
		let top = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: division.minY - safe.minY)
		let bottom = CGRect(x: safe.minX, y: division.maxY, width: safe.width, height: safe.maxY - division.maxY)
		guard top.height >= minimumHeight, bottom.height >= minimumHeight else { return nil }
		return Panes(primary: top, companion: bottom)
	}

	static let companionPreferredFraction: CGFloat = 0.34
	static let companionMinimumWidth: CGFloat = 340
	static let primaryMinimumWidth: CGFloat = 440
	static let companionMaximumWidth: CGFloat = 440
	static let primaryMaximumWidth: CGFloat = 880

	static func usesSplit(
		isPad: Bool,
		containerSize: CGSize
	) -> Bool {
		guard isPad,
			  containerSize.width.isFinite,
			  containerSize.height.isFinite,
			  containerSize.width > 0,
			  containerSize.height > 0
		else { return false }
		return containerSize.width > containerSize.height
			&& containerSize.width >= primaryMinimumWidth + companionMinimumWidth
	}

	static func usesSplit(
		isRegularWidth: Bool,
		supportsPadSplit: Bool,
		containerSize: CGSize
	) -> Bool {
		guard isRegularWidth, supportsPadSplit else { return false }
		return usesSplit(isPad: true, containerSize: containerSize)
	}

	@MainActor
	static func usesSplit(
		isRegularWidth: Bool,
		containerSize: CGSize
	) -> Bool {
		usesSplit(
			isRegularWidth: isRegularWidth,
			supportsPadSplit: DeviceCapability.supportsPadDetailSplit,
			containerSize: containerSize
		)
	}

	static func companionColumnWidth(containerWidth: CGFloat) -> CGFloat {
		guard containerWidth.isFinite, containerWidth > 0 else { return companionMinimumWidth }
		let preferred = containerWidth * companionPreferredFraction
		return min(max(preferred, companionMinimumWidth), companionMaximumWidth)
	}

	static func primaryColumnWidth(containerWidth: CGFloat) -> CGFloat {
		guard containerWidth.isFinite, containerWidth > 0 else { return 0 }
		let available = max(0, containerWidth - companionColumnWidth(containerWidth: containerWidth))
		return min(available, primaryMaximumWidth)
	}
}

enum AppMotionPolicy {
	enum Kind: Equatable, Sendable {
		case microControl
		case control
		case page
		case settle
	}

	static func duration(
		for kind: Kind,
		reduceMotion: Bool,
		prefersCrossFade: Bool = false,
		degraded: Bool = false
	) -> TimeInterval {
		if reduceMotion || prefersCrossFade || degraded {
			return kind == .microControl ? 0.08 : 0.12
		}
		switch kind {
		case .microControl:
			return 0.12
		case .control:
			return 0.20
		case .page:
			return 0.24
		case .settle:
			return 0.24
		}
	}

	static func usesGeometry(
		for kind: Kind,
		reduceMotion: Bool,
		prefersCrossFade: Bool = false,
		degraded: Bool = false
	) -> Bool {
		!reduceMotion && !prefersCrossFade && !degraded && kind != .microControl
	}
}

enum DetailPlayerGeometry {
	static let headerBottomInset: CGFloat = 4
	static let minPeekHeight: CGFloat = 136
	static let maxUltrawideAspect: CGFloat = 2.4
	static let minPortraitAspect: CGFloat = 0.45
	static let portraitFullscreenThresholdAspect: CGFloat = 0.85

	static func headerBottomInset(isFullscreen: Bool) -> CGFloat {
		isFullscreen ? 0 : headerBottomInset
	}

	static let contentTopGap: CGFloat = 14

	static func pinnedHeaderHeight(
		videoHeight: CGFloat,
		isFullscreen: Bool
	) -> CGFloat {
		max(0, videoHeight) + headerBottomInset(isFullscreen: isFullscreen)
	}

	static func normalizedAspect(_ aspect: CGFloat?) -> CGFloat? {
		guard let aspect, aspect.isFinite, aspect >= 0.15, aspect <= 5.0 else {
			return nil
		}
		return aspect
	}

	static func isPortraitAspect(_ aspect: CGFloat?, fallback: Bool = false) -> Bool {
		if let normalized = normalizedAspect(aspect) {
			return normalized < portraitFullscreenThresholdAspect
		}
		return fallback
	}

	private static func resolvedInlineWidth(
		containerWidth: CGFloat,
		primaryColumnWidth: CGFloat?
	) -> CGFloat {
		let base = containerWidth.isFinite ? max(0, containerWidth) : 0
		guard let primaryColumnWidth else { return base }
		guard primaryColumnWidth.isFinite else { return 0 }
		return min(base, max(0, primaryColumnWidth))
	}

	static func expandedVideoHeight(
		containerWidth: CGFloat,
		primaryColumnWidth: CGFloat? = nil,
		containerHeight: CGFloat = 0,
		topSafeArea: CGFloat = 0,
		videoAspectRatio: CGFloat?,
		isPortraitFallback: Bool = false
	) -> CGFloat {
		let width = resolvedInlineWidth(
			containerWidth: containerWidth,
			primaryColumnWidth: primaryColumnWidth
		)
		guard width > 0 else { return 0 }

		let rawAspect = normalizedAspect(videoAspectRatio)
			?? (isPortraitFallback ? (9.0 / 16.0) : (16.0 / 9.0))
		if rawAspect >= 0.75 {
			return width / min(rawAspect, maxUltrawideAspect)
		}

		let natural = width / max(rawAspect, minPortraitAspect)
		let safeTop = topSafeArea.isFinite ? max(0, topSafeArea) : 0
		let maxCap: CGFloat = if containerHeight.isFinite, containerHeight > 240 {
			max(width / 0.75, containerHeight - safeTop - minPeekHeight)
		} else {
			natural
		}
		return min(natural, maxCap)
	}

	static func dynamicInlineVideoHeight(
		containerWidth: CGFloat,
		primaryColumnWidth: CGFloat? = nil,
		containerHeight: CGFloat = 0,
		topSafeArea: CGFloat = 0,
		videoAspectRatio: CGFloat?,
		isPortraitFallback: Bool = false,
		scrollOffset: CGFloat = 0,
		isManuallyCondensed: Bool = false,
		isManualLockActive: Bool = false
	) -> CGFloat {
		let width = resolvedInlineWidth(
			containerWidth: containerWidth,
			primaryColumnWidth: primaryColumnWidth
		)
		guard width > 0 else { return 0 }

		let expanded = expandedVideoHeight(
			containerWidth: containerWidth,
			primaryColumnWidth: primaryColumnWidth,
			containerHeight: containerHeight,
			topSafeArea: topSafeArea,
			videoAspectRatio: videoAspectRatio,
			isPortraitFallback: isPortraitFallback
		)
		let compact = width / (16.0 / 9.0)
		if isManualLockActive {
			return isManuallyCondensed ? min(expanded, compact) : expanded
		}
		if expanded <= compact + 1 {
			return expanded
		}
		let progress = PortraitVODCondensationPolicy.condensationProgress(
			scrollOffset: scrollOffset,
			expandedHeight: expanded,
			compactHeight: compact
		)
		return expanded - progress * (expanded - compact)
	}

	static func videoHeight(
		containerWidth: CGFloat,
		primaryColumnWidth: CGFloat?,
		isPortraitContent: Bool,
		isCondensed: Bool
	) -> CGFloat {
		let base = containerWidth > 0 ? containerWidth : 0
		let width = primaryColumnWidth.map { min(base, $0) } ?? base
		guard width > 0 else { return 0 }
		let aspect: CGFloat = isPortraitContent
			? (isCondensed ? 16.0 / 9.0 : 3.0 / 4.0)
			: 16.0 / 9.0
		return width / aspect
	}
}

enum FeedGridProfile: String, CaseIterable {
	case phonePortrait, phoneLandscape, padPortrait, padLandscape, cover, unfolded

	@MainActor static func current(_ view: UIView) -> Self {
		let window = view.window
		let size = window?.bounds.size ?? view.bounds.size
		let landscape = size.width > size.height
		if view.traitCollection.userInterfaceIdiom == .pad {
			return landscape ? .padLandscape : .padPortrait
		}
		if view.usesFoldingDetailLayout {
			return window?.traitCollection.shellUsesVerticalBar == true ? .cover : .unfolded
		}
		return landscape ? .phoneLandscape : .phonePortrait
	}

	var supportsPinch: Bool { self == .padPortrait || self == .padLandscape || self == .unfolded }
	var choices: [Int] {
		switch self {
		case .phonePortrait, .cover: [2, 3]
		case .phoneLandscape: Array(2...5)
		case .padPortrait: Array(2...6)
		case .padLandscape: Array(2...8)
		case .unfolded: [2, 4, 6, 8]
		}
	}

	var key: String { "feed.grid.columns." + rawValue }
	static let pinchKey = "feed.grid.pinch"
	static let changed = Notification.Name("FeedGridPreferencesChanged")

	func preferred(in defaults: UserDefaults = .standard) -> Int {
		let value = defaults.integer(forKey: key)
		return choices.contains(value) ? value : 0
	}

	func save(_ value: Int, in defaults: UserDefaults = .standard) {
		if choices.contains(value) { defaults.set(value, forKey: key) }
		else { defaults.removeObject(forKey: key) }
		NotificationCenter.default.post(name: Self.changed, object: defaults)
	}

	func allowed(width: CGFloat, pane: CGFloat?) -> [Int] {
		let gap = AppSpacing.column
		return choices.filter { count in
			if let pane {
				return count.isMultiple(of: 2) && (count == 2 || pane >= CGFloat(count / 2) * (136 + gap) - gap)
			}
			// A compact three-column phone grid needs room for both gaps.
			let minimum: CGFloat = self == .phonePortrait || self == .cover ? 112 : 136
			return width >= CGFloat(count) * (minimum + gap) - gap
		}
	}

	func resolve(_ requested: Int, automatic: Int, width: CGFloat, pane: CGFloat?, accessibility: Bool) -> Int {
		guard !accessibility, requested > 0 else { return automatic }
		return allowed(width: width, pane: pane).last(where: { $0 <= requested }) ?? automatic
	}
}

import UIKit

enum DanmakuSymbolIcon {
	static let activeSymbolName = "bubble.left.and.text.bubble.right.fill"
	static let inactiveSymbolName = "bubble.left.and.text.bubble.right"
	@MainActor private static let cache = NSCache<NSString, UIImage>()

	@MainActor static func image(isOn: Bool, pointSize: CGFloat, scale: CGFloat) -> UIImage? {
		let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: isOn ? .semibold : .medium,
												 scale: .medium)
		if isOn { return UIImage(systemName: activeSymbolName, withConfiguration: config) }
		let key = "\(pointSize):\(scale)" as NSString
		if let result = cache.object(forKey: key) { return result }
		guard let symbol = UIImage(systemName: inactiveSymbolName, withConfiguration: config) else { return nil }
		let format = UIGraphicsImageRendererFormat()
		format.scale = max(1, scale)
		let size = CGSize(width: max(symbol.size.width, pointSize * 1.4), height: max(symbol.size.height, pointSize * 1.3))
		let result = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
			let cg = renderer.cgContext
			cg.translateBy(x: size.width / 2, y: size.height / 2)
			symbol.draw(at: CGPoint(x: -symbol.size.width / 2, y: -symbol.size.height / 2))
			cg.rotate(by: -42 * .pi / 180)
			cg.setLineCap(.round)
			func slash(_ length: CGFloat, _ width: CGFloat, _ mode: CGBlendMode) {
				cg.setBlendMode(mode)
				cg.setLineWidth(width)
				let halfSpan = (length - width) / 2
				cg.move(to: CGPoint(x: -halfSpan, y: 0))
				cg.addLine(to: CGPoint(x: halfSpan, y: 0))
				cg.strokePath()
			}
			slash(pointSize * 1.34 * 1.06, max(2.8, pointSize * 0.21), .clear)
			slash(pointSize * 1.34, max(1.35, pointSize * 0.105), .normal)
		}.withRenderingMode(.alwaysTemplate)
		cache.setObject(result, forKey: key)
		return result
	}
}

@MainActor
private enum PlayerChromeAppearance {
	static let blurEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
	static let disclosureImage = UIImage(
		systemName: "chevron.down",
		withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
	)
	static let subheadlineMetrics = UIFontMetrics(forTextStyle: .subheadline)
	static let caption1Metrics = UIFontMetrics(forTextStyle: .caption1)
}

final class PortraitDanmakuDockView: UIView {
	private let compose = UIButton(type: .system)
	private let toggle = UIButton(type: .system)
	private var onCompose: (() -> Void)?
	private var onToggle: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		overrideUserInterfaceStyle = .dark
		compose.accessibilityIdentifier = "player.portrait.sendDanmaku"
		compose.contentHorizontalAlignment = .leading
		toggle.accessibilityIdentifier = "player.portrait.danmakuToggle"
		toggle.accessibilityLabel = String(localized: "Danmaku")
		compose.addTarget(self, action: #selector(send), for: .touchUpInside)
		toggle.addTarget(self, action: #selector(change), for: .touchUpInside)
		addSubview(compose)
		addSubview(toggle)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	@objc private func send() { onCompose?() }
	@objc private func change() { onToggle?() }

	func configure(online: Bool, supportsToggle: Bool, enabled: Bool, loggedIn: Bool, draft: String?,
				   onCompose: @escaping () -> Void, onToggle: @escaping () -> Void) {
		self.onCompose = online ? onCompose : nil
		self.onToggle = supportsToggle ? onToggle : nil
		compose.isHidden = !online
		toggle.isHidden = !supportsToggle
		let visibleDraft = online && loggedIn ? draft : nil
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .capsule
		config.background.visualEffect = PlayerChromeAppearance.blurEffect
		config.background.backgroundColor = .black.withAlphaComponent(0.28)
		config.background.strokeWidth = 0.5
		config.background.strokeColor = .white.withAlphaComponent(0.16)
		config.background.backgroundInsets = .init(top: 3, leading: 3, bottom: 3, trailing: 3)
		config.contentInsets = .zero
		config.image = DanmakuSymbolIcon.image(isOn: enabled, pointSize: 13.5, scale: traitCollection.displayScale)
		config.preferredSymbolConfigurationForImage = .init(scale: .medium)
		config.baseForegroundColor = enabled ? .biliAccent : .white.withAlphaComponent(0.88)
		toggle.configuration = config
		toggle.accessibilityValue = enabled ? String(localized: "On") : String(localized: "Off")

		let login = String(localized: "Log in to send danmaku")
		let prompt = enabled ? String(localized: "Send a friendly danmaku...") : String(localized: "Danmaku Off")
		config.title = loggedIn ? (visibleDraft ?? prompt) : login
		config.titleLineBreakMode = .byTruncatingTail
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = PlayerChromeAppearance.subheadlineMetrics.scaledFont(for: .systemFont(ofSize: 15), maximumPointSize: 22)
			return result
		}
		config.background.backgroundInsets = .init(top: 3, leading: 0, bottom: 3, trailing: 0)
		config.contentInsets = .init(top: 0, leading: 14, bottom: 0, trailing: 14)
		config.baseForegroundColor = .white.withAlphaComponent(visibleDraft == nil ? 0.68 : 0.92)
		config.imagePadding = 8
		let icon = UIImage(systemName: visibleDraft == nil ? DanmakuSymbolIcon.inactiveSymbolName : "pencil.line",
						   withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: visibleDraft == nil ? .medium : .semibold))
		config.image = icon?.withTintColor(visibleDraft == nil ? .white.withAlphaComponent(0.72) : .biliAccent, renderingMode: .alwaysOriginal)
		compose.configuration = config
		compose.accessibilityLabel = loggedIn ? String(localized: "Send danmaku") : login
		compose.accessibilityValue = visibleDraft
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let width = min(bounds.width, 44)
		let reserve = toggle.isHidden ? 0 : width + 10
		toggle.frame = CGRect(x: rtl ? 0 : bounds.width - width, y: 0, width: width, height: bounds.height)
		compose.frame = CGRect(x: rtl ? reserve : 0, y: 0, width: max(0, bounds.width - reserve), height: bounds.height)
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	func reset() {
		onCompose = nil
		onToggle = nil
		compose.isHidden = true
		toggle.isHidden = true
		compose.configuration = nil
		compose.accessibilityValue = nil
	}
}

final class SponsorSkipButton: UIButton {
	private let dot = UIView()
	private var performSkip: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "player.sponsorSkip"
		overrideUserInterfaceStyle = .dark
		dot.isUserInteractionEnabled = false
		dot.layer.cornerRadius = 4.5
		addSubview(dot)
		dot.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
			dot.centerYAnchor.constraint(equalTo: centerYAnchor),
			dot.widthAnchor.constraint(equalToConstant: 9), dot.heightAnchor.constraint(equalToConstant: 9)
		])
		addTarget(self, action: #selector(activate), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(category: SponsorCategory, perform: @escaping () -> Void) {
		performSkip = perform
		isEnabled = true
		dot.backgroundColor = category.color
		let title = String(format: String(localized: "Skip %@"), category.displayName)
		accessibilityLabel = title
		var config = UIButton.Configuration.plain()
		config.title = title
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = PlayerChromeAppearance.subheadlineMetrics.scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
			return result
		}
		config.titleLineBreakMode = .byWordWrapping
		config.baseForegroundColor = .white
		config.image = UIImage(systemName: "forward.fill")
		config.imagePlacement = .trailing
		config.imagePadding = 6
		config.contentInsets = .init(top: 9, leading: 29, bottom: 9, trailing: 14)
		config.cornerStyle = .capsule
		config.background.visualEffect = PlayerChromeAppearance.blurEffect
		configuration = config
	}

	@objc private func activate() { performSkip?() }

	func reset() {
		performSkip = nil
		isEnabled = false
	}
}

@MainActor
struct PlayerChromeItem {
	enum Style {
		case tool, quality, playbackMenu, count, timer, compose, danmaku
		case navigation, transport, episode
		case portraitBack, portraitMode, portraitQueue, pureView

		var symbolSize: CGFloat {
			switch self {
			case .navigation, .transport: 20
			case .episode: 17
			case .portraitBack: 16
			case .pureView: 14
			case .danmaku, .portraitMode, .portraitQueue: 13
			case .quality: 10
			default: 15
			}
		}

		var padding: CGFloat {
			switch self {
			case .navigation, .transport, .episode, .portraitBack: 0
			case .quality, .playbackMenu, .compose, .pureView: 12
			case .portraitMode: 11
			default: 10
			}
		}

		var isPortrait: Bool {
			self == .portraitBack || self == .portraitMode || self == .portraitQueue || self == .pureView
		}
	}

	enum Action {
		case tap(() -> Void)
		case menu(() -> [UIMenuElement])
	}

	let id: String
	let label: String
	let symbol: String?
	var title: String?
	var value: String?
	var color: UIColor = .white
	var style: Style = .tool
	var enabled = true
	var canCollapse = true
	var action: Action

	func icon(pointSize: CGFloat, scale: CGFloat) -> UIImage? {
		guard let symbol else { return nil }
		if symbol == DanmakuSymbolIcon.activeSymbolName || symbol == DanmakuSymbolIcon.inactiveSymbolName {
			return DanmakuSymbolIcon.image(isOn: symbol == DanmakuSymbolIcon.activeSymbolName, pointSize: pointSize, scale: scale)
		}
		return UIImage(systemName: symbol)
	}

	func menuElement() -> UIMenuElement {
		let image = icon(pointSize: 17, scale: UITraitCollection.current.displayScale)
		switch action {
		case .tap(let perform):
			let item = UIAction(title: label, image: image, attributes: enabled ? [] : .disabled) { _ in
				perform()
			}
			item.subtitle = value
			item.accessibilityIdentifier = id
			return item
		case .menu(let build):
			return UIMenu(title: label, image: image, children: build())
		}
	}
}

@MainActor
private final class PlayerChromeButton: UIButton {
	private struct VisualKey: Equatable {
		let style: PlayerChromeItem.Style
		let title: String?
		let symbol: String?
		let color: UIColor
		let enabled: Bool
		let compact: Bool
		let contentSizeCategory: UIContentSizeCategory
		let displayScale: CGFloat
	}

	private var item: PlayerChromeItem?
	private var compact = false
	private var visualKey: VisualKey?
	private var disclosure: UIImageView?

	override init(frame: CGRect) {
		super.init(frame: frame)
		overrideUserInterfaceStyle = .dark
		addTarget(self, action: #selector(activate), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	@objc private func activate() {
		guard isEnabled, !isHidden, case .tap(let perform) = item?.action else { return }
		perform()
	}

	func clear() {
		item = nil
		compact = false
		visualKey = nil
		menu = nil
		isEnabled = false
	}

	@discardableResult
	func apply(_ next: PlayerChromeItem) -> Bool {
		item = next
		accessibilityIdentifier = next.id
		accessibilityLabel = next.label
		accessibilityValue = next.value
		isEnabled = next.enabled
		if case .menu = next.action {
			if menu == nil {
				menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
					MainActor.assumeIsolated {
						guard case .menu(let build) = self?.item?.action else { return complete([]) }
						complete(build())
					}
				}])
			}
			showsMenuAsPrimaryAction = true
		} else {
			menu = nil
			showsMenuAsPrimaryAction = false
		}
		if visualKey == makeVisualKey(for: next, compact: compact) {
			return false
		}
		return render(compact: false)
	}

	func setCompact(_ flag: Bool) {
		guard compact != flag else { return }
		_ = render(compact: flag)
	}

	private func makeVisualKey(for item: PlayerChromeItem, compact: Bool) -> VisualKey {
		let traits = traitCollection
		return VisualKey(
			style: item.style,
			title: item.title,
			symbol: item.symbol,
			color: item.color,
			enabled: item.enabled,
			compact: compact,
			contentSizeCategory: traits.preferredContentSizeCategory,
			displayScale: traits.displayScale
		)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let disclosure, !disclosure.isHidden else { return }
		let size = disclosure.intrinsicContentSize
		let padding = PlayerChromeItem.Style.playbackMenu.padding
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		disclosure.frame = CGRect(x: rtl ? padding : bounds.width - padding - size.width,
								  y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
	}

	private static let portraitTitleScale: CGFloat = 0.85
	private(set) var titleShrinkAllowance: CGFloat = 0

	private func render(compact: Bool) -> Bool {
		guard let item else { return false }
		let traits = traitCollection
		let nextKey = makeVisualKey(for: item, compact: compact)
		guard visualKey != nextKey else { return false }
		visualKey = nextKey
		self.compact = compact
		var config = UIButton.Configuration.plain()
		let style = item.style
		let padding = compact ? 0 : style.padding
		config.baseForegroundColor = item.color
		config.contentInsets = .init(top: 0, leading: padding, bottom: 0, trailing: padding)
		// Offline speed and the fallback menu already use the leading image slot.
		if style == .playbackMenu && !compact {
			if disclosure == nil {
				let view = UIImageView(image: PlayerChromeAppearance.disclosureImage)
				view.isAccessibilityElement = false
				addSubview(view)
				disclosure = view
			}
			disclosure?.isHidden = false
			disclosure?.tintColor = item.color
			config.contentInsets.trailing += (disclosure?.intrinsicContentSize.width ?? 0) + 4
		} else {
			disclosure?.isHidden = true
		}
		config.imagePadding = style == .count || style.isPortrait ? 5 : 4
		config.titleLineBreakMode = .byTruncatingTail
		if !compact { titleShrinkAllowance = 0 }
		if let title = item.title, !compact || item.symbol == nil {
			let digits = style == .count || style == .portraitQueue || style == .timer
			let caption = digits || style == .portraitMode
			let base: UIFont = digits ? .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
				: .systemFont(ofSize: caption ? 12 : 15, weight: .semibold)
			let metrics = caption ? PlayerChromeAppearance.caption1Metrics : PlayerChromeAppearance.subheadlineMetrics
			let font = metrics.scaledFont(
				for: base, maximumPointSize: caption ? 18 : 21, compatibleWith: traits)
			config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: font]))
			if style == .portraitMode {
				let width = (title as NSString).size(withAttributes: [.font: font]).width
				titleShrinkAllowance = floor(width * (1 - Self.portraitTitleScale))
			}
		}
		if style == .quality && compact {
			config.image = UIImage(systemName: "rectangle.on.rectangle")
			config.preferredSymbolConfigurationForImage = .init(pointSize: 15, weight: .semibold)
		} else if item.symbol != nil, style != .compose || compact {
			config.image = item.icon(pointSize: style.symbolSize, scale: traits.displayScale)
			if style == .danmaku {
				config.preferredSymbolConfigurationForImage = .init(scale: .medium)
			} else {
				let regular = style == .transport || style == .episode
				// UIButton otherwise inherits the large symbol scale, unlike SwiftUI's default.
				config.preferredSymbolConfigurationForImage = .init(pointSize: style.symbolSize,
																	weight: regular ? .regular : .semibold,
																	scale: .medium)
			}
			if !item.enabled {
				// The transport action already supplies its disabled opacity.
				let color = item.color
				config.imageColorTransformer = UIConfigurationColorTransformer { _ in color }
			}
			if style == .quality { config.imagePlacement = .trailing }
		}
		if style != .navigation && style != .transport && style != .episode {
			config.cornerStyle = .capsule
			config.background.visualEffect = PlayerChromeAppearance.blurEffect
			let inset: CGFloat = style.isPortrait ? 4 : 7
			let side: CGFloat = style == .portraitBack ? 4 : 0
			config.background.backgroundInsets = .init(top: inset, leading: side, bottom: inset, trailing: side)
			if style.isPortrait {
				config.background.backgroundColor = .black.withAlphaComponent(style == .pureView ? 0.38 : 0.28)
				config.background.strokeWidth = 0.5
				config.background.strokeColor = .white.withAlphaComponent(style == .pureView ? 0.18 : 0.16)
			}
		}
		configuration = config
		titleLabel?.adjustsFontSizeToFitWidth = style == .portraitMode
		titleLabel?.minimumScaleFactor = style == .portraitMode ? Self.portraitTitleScale : 1
		return true
	}
}

/// Keeps the center gap transparent to gestures on the underlying playback surface.
@MainActor
final class PlayerChromeButtonRow: UIView {
	private var leading: [PlayerChromeItem] = []
	private var trailing: [PlayerChromeItem] = []
	private var buttons: [String: PlayerChromeButton] = [:]
	private var preferredWidths: [String: CGFloat] = [:]
	private var spacing: CGFloat = 4
	private var reservedLeading: CGFloat = 0
	private let overflow = PlayerChromeButton(frame: .zero)
	private var status: PlayerLandscapeStatusView?
	private var statusActive = true

	func setStatusActive(_ active: Bool) {
		guard statusActive != active else { return }
		statusActive = active
		status?.setActive(active)
	}
	private var showsStatus = false
	private var collapsedIDs: [String] = []

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(overflow)
		overflow.isHidden = true
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: PlayerChromeButtonRow, _) in
			view.refreshButtons()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	func configure(leading: [PlayerChromeItem], trailing: [PlayerChromeItem], spacing: CGFloat = 4,
				   reservedLeading: CGFloat = 0, showsStatus: Bool = false) {
		let oldItems = self.leading + self.trailing
		let newItems = leading + trailing
		let layoutChanged = oldItems.map(\.id) != newItems.map(\.id)
			|| oldItems.map(\.canCollapse) != newItems.map(\.canCollapse)
			|| self.spacing != spacing
			|| self.reservedLeading != reservedLeading
			|| self.showsStatus != showsStatus
		self.leading = leading
		self.trailing = trailing
		self.spacing = spacing
		self.reservedLeading = reservedLeading
		self.showsStatus = showsStatus
		let ids = Set(newItems.map(\.id))
		for id in buttons.keys.filter({ !ids.contains($0) }) {
			let button = buttons.removeValue(forKey: id)
			button?.clear()
			button?.removeFromSuperview()
			preferredWidths[id] = nil
		}
		refreshButtons(forceLayout: layoutChanged)
	}

	private func refreshButtons(forceLayout: Bool = false) {
		var needsLayout = forceLayout
		for item in leading + trailing {
			let button = buttons[item.id] ?? PlayerChromeButton(frame: .zero)
			let isNew = button.superview == nil
			if isNew { addSubview(button) }
			buttons[item.id] = button
			let visualChanged = button.apply(item)
			if visualChanged { needsLayout = true }
			if isNew || visualChanged || preferredWidths[item.id] == nil {
				let needsContentWidth = item.title != nil || item.style == .playbackMenu
				let nextWidth: CGFloat = needsContentWidth ? max(44, ceil(button.intrinsicContentSize.width)) : 44
				if preferredWidths[item.id] != nextWidth {
					preferredWidths[item.id] = nextWidth
					needsLayout = true
				}
			}
		}
		if needsLayout {
			collapsedIDs = []
			setNeedsLayout()
		}
	}

	func reset() {
		configure(leading: [], trailing: [])
		status?.removeFromSuperview()
		status = nil
		overflow.isHidden = true
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let width = bounds.width
		let items = leading + trailing
		var widths = preferredWidths
		let available = max(0, width - reservedLeading)
		var gap = spacing
		var needed = widths.values.reduce(0, +) + gap * CGFloat(max(0, items.count - 1))
		var compactIDs = Set<String>()
		for item in items where needed > available && item.style == .portraitMode {
			guard let full = widths[item.id], let button = buttons[item.id] else { continue }
			let reduction = min(needed - available, button.titleShrinkAllowance, full - 44)
			widths[item.id] = full - reduction
			needed -= reduction
		}
		for item in items where needed > available && (item.title != nil || item.style == .playbackMenu)
			&& item.symbol != nil && (widths[item.id] ?? 44) > 44 {
			needed -= (widths[item.id] ?? 44) - 44
			widths[item.id] = 44
			compactIDs.insert(item.id)
		}
		if needed > available, items.count > 1 {
			let reduction = min(gap, ceil((needed - available) / CGFloat(items.count - 1)))
			gap -= reduction
			needed -= reduction * CGFloat(items.count - 1)
		}
		var collapsed: [String] = []
		for item in items.reversed() where item.canCollapse && needed > available {
			if collapsed.isEmpty { needed += 44 + gap }
			collapsed.append(item.id)
			needed -= (widths[item.id] ?? 44) + gap
		}
		collapsedIDs = collapsed
		overflow.isHidden = collapsed.isEmpty
		if !collapsed.isEmpty, overflow.menu == nil {
			overflow.apply(.init(id: "player.overflow", label: String(localized: "Player Tools"), symbol: NavigationButtonStyle.more,
								 action: .menu { [weak self] in
				guard let self else { return [] }
				return (self.leading + self.trailing).filter { self.collapsedIDs.contains($0.id) }.map { $0.menuElement() }
			}))
		}
		let scale = needed > available && needed > 0 ? available / needed : 1
		func place(_ view: UIView, _ x: CGFloat, _ w: CGFloat) {
			view.frame = CGRect(x: rtl ? width - x - w : x, y: (bounds.height - 44) / 2, width: w, height: 44)
		}
		var start = reservedLeading, end = width
		for item in items {
			guard let button = buttons[item.id] else { continue }
			button.isHidden = collapsed.contains(item.id)
			button.setCompact(compactIDs.contains(item.id))
		}
		for item in leading where !collapsed.contains(item.id) {
			let w = (widths[item.id] ?? 44) * scale
			if let button = buttons[item.id] { place(button, start, w) }
			start += w + gap
		}
		for item in trailing.reversed() where !collapsed.contains(item.id) {
			let w = (widths[item.id] ?? 44) * scale
			if let button = buttons[item.id] { place(button, end - w, w) }
			end -= w + gap
		}
		if !collapsed.isEmpty {
			place(overflow, end - 44 * scale, 44 * scale)
			end -= 44 * scale + gap
		}
		if showsStatus, status == nil {
			let view = PlayerLandscapeStatusView()
			view.setActive(statusActive)
			status = view
		}
		if showsStatus, let status, end - start >= status.reservedWidth {
			if status.superview == nil { addSubview(status) }
			place(status, start, status.intrinsicContentSize.width)
		} else if status?.superview != nil {
			status?.removeFromSuperview()
		}
	}
}

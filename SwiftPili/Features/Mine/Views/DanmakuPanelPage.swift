import UIKit

final class DanmakuPanelPage: UIScrollView {
	private typealias Preferences = DanmakuRenderPreferences
	private typealias Controls = DanmakuPanelControls
	private typealias Toggle = DanmakuPanelState.Toggle

	private let overlay: Bool
	private let defaults: UserDefaults
	private let insets: UIEdgeInsets
	private let stack = UIStackView()
	private let reset = UIButton(type: .custom)
	private let close = ContentActionButton(type: .custom)
	private let opacity: DanmakuPanelStepper
	private let font: DanmakuPanelStepper
	private var toggles: [Toggle: DanmakuPanelPill] = [:]
	private var areas: [DanmakuAreaPreset: DanmakuPanelPill] = [:]
	private var speeds: [DanmakuSpeedPreset: DanmakuPanelPill] = [:]
	private var state: DanmakuPanelState
	private var accent: UIColor = .biliAccent
	private var onClose: (() -> Void)?
	private var detached = false

	init(presentation: DanmakuPresentation, overlay: Bool, defaults: UserDefaults = .standard) {
		self.overlay = overlay
		self.defaults = defaults
		state = DanmakuPanelState(presentation: presentation, defaults: defaults)
		insets = overlay ? .init(top: 12, left: 14, bottom: 12, right: 14)
						 : .init(top: 18, left: 18, bottom: 14, right: 18)
		opacity = DanmakuPanelStepper(overlay: overlay, range: Preferences.opacityRange, step: 0.05)
		font = DanmakuPanelStepper(overlay: overlay, range: Preferences.fontScaleRange, step: 0.1)
		super.init(frame: .zero)
		overrideUserInterfaceStyle = overlay ? .dark : .unspecified
		contentInsetAdjustmentBehavior = .never
		delaysContentTouches = false
		stack.axis = .vertical
		stack.spacing = overlay ? 9 : 12
		addSubview(stack)
		stack.addArrangedSubview(makeHeader())
		stack.addArrangedSubview(Controls.row([
			toggle(.scroll, String(localized: "Scroll"), "arrow.left.and.right"),
			toggle(.top, String(localized: "Top Position"), "arrow.up"),
			toggle(.bottom, String(localized: "Bottom"), "arrow.down")
		], spacing: 6, equal: true))
		stack.addArrangedSubview(Controls.row([
			toggle(.smartMask, String(localized: "Smart Anti-Occlusion"), "person.crop.rectangle"),
			toggle(.subtitles, String(localized: "Keep Subtitles Clear"), "captions.bubble")
		], spacing: 6, equal: true))
		stack.addArrangedSubview(toggle(.interactiveCards, String(localized: "Interactive Polls & Ratings"), "chart.bar.xaxis"))
		let areaButtons = DanmakuAreaPreset.allCases.map { preset in
			let pill = DanmakuPanelPill(preset.globalTitle, overlay: overlay)
			bind(pill) { $0.defaults.set(preset.fraction, forKey: Preferences.displayAreaKey) }
			areas[preset] = pill
			return pill
		}
		let speedButtons = DanmakuSpeedPreset.allCases.map { preset in
			let pill = DanmakuPanelPill(preset.globalTitle, overlay: overlay)
			bind(pill) { $0.defaults.set(preset.scrollLifetime, forKey: Preferences.scrollLifetimeKey) }
			speeds[preset] = pill
			return pill
		}
		stack.addArrangedSubview(choices(String(localized: "Display Area"), areaButtons))
		stack.addArrangedSubview(choices(String(localized: "Danmaku Speed"), speedButtons))
		stack.addArrangedSubview(opacity)
		stack.addArrangedSubview(font)
		opacity.onChange = { [weak self] value in
			guard let self else { return }
			defaults.set(value, forKey: Preferences.opacityKey)
			refresh()
		}
		font.onChange = { [weak self] value in
			guard let self else { return }
			state.setFontScale(value, in: defaults)
			refresh()
		}
		render()
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
			(page: DanmakuPanelPage, _: UITraitCollection) in
			page.render()
			page.invalidateIntrinsicContentSize()
		}
		NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
											   name: UserDefaults.didChangeNotification, object: defaults)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(presentation: DanmakuPresentation, accent: UIColor, onClose: @escaping () -> Void) {
		self.onClose = onClose
		let changed = self.accent != accent
		self.accent = accent
		refresh(presentation: presentation, force: changed)
	}

	func detach() {
		detached = true
		NotificationCenter.default.removeObserver(self)
		onClose = nil
		opacity.stop()
		font.stop()
		opacity.onChange = nil
		font.onChange = nil
	}

	@objc nonisolated private func defaultsChanged() {
		Task { @MainActor [weak self] in self?.refresh() }
	}

	private func refresh(presentation: DanmakuPresentation? = nil, force: Bool = false) {
		let next = DanmakuPanelState(presentation: presentation ?? state.presentation, defaults: defaults)
		guard force || state != next else { return }
		state = next
		render()
	}

	private func bind(_ button: UIButton, change: @escaping (DanmakuPanelPage) -> Void) {
		button.addAction(UIAction { [weak self, weak button] _ in
			guard let self, !detached, button?.isEnabled == true else { return }
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			change(self)
			refresh()
		}, for: .touchUpInside)
	}

	private func toggle(_ toggle: Toggle, _ title: String, _ symbol: String) -> DanmakuPanelPill {
		let pill = DanmakuPanelPill(title, symbol: symbol, overlay: overlay)
		bind(pill) { page in
			page.defaults.set(!page.state.enabled.contains(toggle), forKey: toggle.key)
		}
		toggles[toggle] = pill
		return pill
	}

	private func choices(_ title: String, _ buttons: [DanmakuPanelPill]) -> UIStackView {
		let caption = Controls.caption(title, overlay: overlay)
		caption.widthAnchor.constraint(equalToConstant: 60).isActive = true
		return Controls.row([caption, Controls.row(buttons, spacing: 5, equal: true)], spacing: 8)
	}

	private func makeHeader() -> UIStackView {
		let title = UILabel()
		title.text = String(localized: "Danmaku Settings")
		title.accessibilityTraits.insert(.header)
		title.font = UIKitFeedFont.systemFont(textStyle: overlay ? .subheadline : .headline,
											 weight: .semibold, traitCollection: traitCollection)
		title.adjustsFontForContentSizeCategory = true
		title.textColor = overlay ? .white : .label
		title.numberOfLines = 0
		title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		reset.accessibilityLabel = String(localized: "Reset")
		reset.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		reset.automaticallyUpdatesConfiguration = false
		bind(reset) { $0.state.reset(in: $0.defaults) }

		NavigationButtonStyle.configureClose(close, overlay: overlay)
		close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
		return Controls.row([title, reset, close], spacing: 10)
	}

	private func render() {
		reset.isEnabled = !state.isDefault
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .capsule
		config.background.backgroundColor = overlay ? .white.withAlphaComponent(0.1) : .tertiarySystemFill
		config.contentInsets = .init(top: 5, leading: 9, bottom: 5, trailing: 9)
		config.image = UIImage(systemName: "arrow.counterclockwise")
		config.imagePadding = 4
		config.preferredSymbolConfigurationForImage = .init(font: UIKitFeedFont.systemFont(
			textStyle: .caption2, weight: .semibold, traitCollection: traitCollection))
		var title = AttributedString(String(localized: "Reset"))
		title.font = UIKitFeedFont.systemFont(textStyle: .caption, weight: .medium, traitCollection: traitCollection)
		config.attributedTitle = title
		config.baseForegroundColor = overlay ? .white.withAlphaComponent(reset.isEnabled ? 0.88 : 0.35)
											 : (reset.isEnabled ? accent : .secondaryLabel.withAlphaComponent(0.45))
		reset.configuration = config

		for (toggle, button) in toggles { button.update(active: state.enabled.contains(toggle), accent: accent) }
		let area = DanmakuAreaPreset.matching(state.area)
		for (preset, button) in areas { button.update(active: area == preset, accent: accent) }
		let speed = DanmakuSpeedPreset.nearest(for: state.lifetime)
		for (preset, button) in speeds { button.update(active: speed == preset, accent: accent) }
		opacity.update(title: String(localized: "Opacity"), value: state.opacity, accent: accent)
		let fontTitle = state.presentation == .fullscreen ? String(localized: "Fullscreen Font Size")
														 : String(localized: "Font Size")
		font.update(title: fontTitle, value: state.fontScale, accent: accent)
		setNeedsLayout()
	}

	override func touchesShouldCancel(in view: UIView) -> Bool {
		view is UIControl || super.touchesShouldCancel(in: view)
	}

	private func contentHeight(width: CGFloat) -> CGFloat {
		// SwiftUI can probe below the minimum width of the fixed stepper controls.
		let size = CGSize(width: max(160, width - insets.left - insets.right), height: 0)
		let fit = stack.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required,
											  verticalFittingPriority: .fittingSizeLevel)
		return ceil(fit.height) + insets.top + insets.bottom
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let width = overlay ? 336 : size.width
		guard width > 0, size.height > 0 else { return CGSize(width: width, height: 0) }
		return CGSize(width: width, height: min(size.height, contentHeight(width: width)))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard bounds.width > 0 else { return }
		let size = CGSize(width: bounds.width, height: contentHeight(width: bounds.width))
		stack.frame = CGRect(origin: .zero, size: size).inset(by: insets)
		if contentSize != size { contentSize = size }
		let scroll = size.height > bounds.height
		if isScrollEnabled != scroll { isScrollEnabled = scroll }
	}
}

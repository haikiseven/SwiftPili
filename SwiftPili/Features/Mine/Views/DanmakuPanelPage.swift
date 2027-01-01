import UIKit

final class DanmakuPanelPage: UIScrollView {
	private typealias Preferences = DanmakuRenderPreferences
	private typealias Controls = DanmakuPanelControls
	private typealias Toggle = DanmakuPanelState.Toggle

	private let overlay: Bool
	private let showsHeader: Bool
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
	var onStateChange: (() -> Void)?
	private var detached = false

	var canReset: Bool { !state.isDefault }

	init(presentation: DanmakuPresentation, overlay: Bool, showsHeader: Bool = true, defaults: UserDefaults = .standard) {
		self.overlay = overlay
		self.showsHeader = showsHeader
		self.defaults = defaults
		state = DanmakuPanelState(presentation: presentation, defaults: defaults)
		insets = overlay ? .init(top: 12, left: 14, bottom: 12, right: 14)
						 : .init(top: showsHeader ? 18 : 10, left: 18, bottom: 14, right: 18)
		opacity = DanmakuPanelStepper(overlay: overlay, range: Preferences.opacityRange, step: 0.05)
		font = DanmakuPanelStepper(overlay: overlay, range: Preferences.fontScaleRange, step: 0.1)
		super.init(frame: .zero)
		overrideUserInterfaceStyle = overlay ? .dark : .unspecified
		contentInsetAdjustmentBehavior = showsHeader ? .never : .automatic
		delaysContentTouches = false
		stack.axis = .vertical
		stack.spacing = overlay ? 9 : 12
		addSubview(stack)
		if showsHeader {
			stack.addArrangedSubview(makeHeader())
		}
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
		onStateChange = nil
		opacity.stop()
		font.stop()
		opacity.onChange = nil
		font.onChange = nil
	}

	func performReset() {
		guard !detached, !state.isDefault else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		state.reset(in: defaults)
		refresh()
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

	private func makeHeader() -> UIView {
		let title = UILabel()
		title.text = String(localized: "Danmaku Settings")
		title.accessibilityTraits.insert(.header)
		title.font = overlay
			? .preferredFont(forTextStyle: .headline)
			: UIKitFeedFont.systemFont(textStyle: .headline, weight: .semibold, traitCollection: traitCollection)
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
		let row = Controls.row([title, reset, close], spacing: 6)
		guard overlay else { return row }
		let container = UIStackView(arrangedSubviews: [row])
		container.axis = .vertical
		container.spacing = 6
		let divider = UIView()
		divider.backgroundColor = .white.withAlphaComponent(0.12)
		AppDivider.constraint(for: divider).isActive = true
		container.addArrangedSubview(divider)
		return container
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
		onStateChange?()
		setNeedsLayout()
	}

	override func touchesShouldCancel(in view: UIView) -> Bool {
		view is UIControl || super.touchesShouldCancel(in: view)
	}

	func contentHeight(width: CGFloat) -> CGFloat {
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
		let visibleHeight = bounds.height - adjustedContentInset.top - adjustedContentInset.bottom
		let scroll = size.height > visibleHeight + 0.5
		if isScrollEnabled != scroll { isScrollEnabled = scroll }
	}
}

@MainActor
final class DanmakuPanelSheetController: UIViewController {
	let panel: DanmakuPanelPage
	private var onClose: (() -> Void)?
	private lazy var resetItem = UIBarButtonItem(
		title: String(localized: "Reset"),
		primaryAction: UIAction { [weak self] _ in self?.panel.performReset() }
	)

	init(presentation: DanmakuPresentation, defaults: UserDefaults = .standard) {
		panel = DanmakuPanelPage(presentation: presentation, overlay: false, showsHeader: false, defaults: defaults)
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Danmaku Settings")
		navigationItem.largeTitleDisplayMode = .never
		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			systemItem: .close,
			primaryAction: UIAction { [weak self] _ in self?.onClose?() }
		)
		resetItem.accessibilityLabel = String(localized: "Reset")
		navigationItem.rightBarButtonItem = resetItem

		panel.backgroundColor = .clear
		panel.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(panel)
		NSLayoutConstraint.activate([
			panel.topAnchor.constraint(equalTo: view.topAnchor),
			panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		setContentScrollView(panel, for: .top)
		panel.onStateChange = { [weak self] in self?.syncResetButton() }
		syncResetButton()
	}

	func configure(presentation: DanmakuPresentation, accent: UIColor, onClose: @escaping () -> Void) {
		self.onClose = onClose
		panel.configure(presentation: presentation, accent: accent, onClose: onClose)
		syncResetButton()
	}

	func detach() {
		onClose = nil
		panel.detach()
	}

	func preferredSheetHeight(for context: UISheetPresentationControllerDetentResolutionContext) -> CGFloat {
		loadViewIfNeeded()
		let width = view.bounds.width > 160 ? view.bounds.width : (view.window?.bounds.width ?? 390)
		let navHeight = max(56, navigationController?.navigationBar.bounds.height ?? 56)
		return min(panel.contentHeight(width: width) + navHeight + 8, context.maximumDetentValue)
	}

	private func syncResetButton() {
		resetItem.isEnabled = panel.canReset
	}
}

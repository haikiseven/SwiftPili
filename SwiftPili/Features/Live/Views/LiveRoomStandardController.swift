import UIKit

@MainActor
final class LiveRoomStandardController: UIViewController {
	struct Configuration {
		let roomID: Int
		let session: UUID
		let layout: LiveRoomStandardLayout
		let availability: LiveRoomAvailability
		let active: Bool
		let focused: Bool
		let dark: Bool
		let accent: UIColor
		let scale: CGFloat
		let reduceTransparency: Bool
		let fill: UIColor
		let border: UIColor
		var cinematic = false
	}

	struct Actions {
		let profile: (Int) -> Void
		let focus: (Bool) -> Void
		let submit: () -> Void
		let measured: (LiveRoomStandardHeights) -> Void
	}

	let header = LiveRoomHeaderView()
	let panel = UIView()
	let chat = LiveRoomChatPanelController(mode: .standard(isWide: false))
	let input = LiveRoomInputView()
	let spinner = UIActivityIndicatorView(style: .medium)
	private lazy var inputWidth = input.widthAnchor.constraint(equalToConstant: 0)
	private lazy var inputTrailing = input.trailingAnchor.constraint(equalTo: view.trailingAnchor)
	private lazy var compactBottom = input.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
	private lazy var wideBottom = input.bottomAnchor.constraint(
		equalTo: view.keyboardLayoutGuide.topAnchor, constant: -DetailStageLayout.outerMargin - AppSpacing.xs
	)
	private weak var source: LiveRoomViewModel?
	private weak var draft: LiveDanmakuDraftModel?
	private var configuration: Configuration?
	private var actions: Actions?
	private var lastMeasurement: LiveRoomStandardHeights?
	private(set) var measurementTask: Task<Void, Never>?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear
		view.isOpaque = false
		view.addSubview(header)
		view.addSubview(panel)
		panel.clipsToBounds = true
		addChild(chat)
		panel.addSubview(chat.view)
		chat.didMove(toParent: self)
		panel.addSubview(spinner)
		view.addSubview(input)
		// The enclosing page already excludes the physical bottom safe area.
		view.keyboardLayoutGuide.usesBottomSafeArea = false
		input.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([inputWidth, inputTrailing, compactBottom])
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLayoutDirection.self,
			UITraitLegibilityWeight.self,
		]) {
			(self: Self, _) in self.view.setNeedsLayout()
		}
	}

	func bind(_ config: Configuration, model: LiveRoomViewModel, draft: LiveDanmakuDraftModel, actions: Actions) {
		loadViewIfNeeded()
		if let old = configuration, source !== model || self.draft !== draft
			|| old.roomID != config.roomID || old.session != config.session {
			unbind()
		}
		source = model
		self.draft = draft
		configuration = config
		self.actions = actions
		overrideUserInterfaceStyle = config.dark ? .dark : .light
		view.isUserInteractionEnabled = config.active
		let layout = config.layout
		let wide = layout.wide
		let fill: UIColor
		if !wide {
			fill = .clear
		} else if config.cinematic {
			fill = config.reduceTransparency ? UIColor(white: 0.11, alpha: 1) : UIColor.white.withAlphaComponent(0.075)
		} else {
			fill = config.fill
		}
		for card in [header, panel] {
			card.backgroundColor = fill
			card.layer.cornerCurve = .continuous
			card.layer.cornerRadius = wide ? (card === header ? AppRadius.panel : DetailStageLayout.panelCornerRadius) : 0
			card.layer.borderColor = config.border.resolvedColor(with: traitCollection).cgColor
			card.layer.borderWidth = wide ? AppStroke.hairlineWidth : 0
		}

		header.isHidden = model.roomInfo == nil
		if let info = model.roomInfo {
			header.bind(mode: .standard(wide: wide), info: info, viewModel: model, availability: config.availability,
						accent: config.accent, scale: config.scale, reduceTransparency: config.reduceTransparency,
						back: {}, profile: actions.profile)
		} else {
			header.unbind()
		}
		if config.active && model.roomInfo == nil && model.isLoading { spinner.startAnimating() } else { spinner.stopAnimating() }

		let showsChat = model.roomInfo != nil && !config.availability.isOffline
		chat.view.isHidden = !showsChat
		if showsChat {
			chat.bind(model, mode: .standard(isWide: wide), active: config.active, onSelectUser: actions.profile)
		} else {
			chat.unbind()
		}

		// Both layouts follow the local keyboard without resizing the player.
		if wide != wideBottom.isActive {
			(wide ? compactBottom : wideBottom).isActive = false
			(wide ? wideBottom : compactBottom).isActive = true
		}
		let trailingInset: CGFloat = wide
			? -DetailStageLayout.outerMargin
			: (view.bounds.width > 0 ? -max(0, view.bounds.width - layout.panel.maxX) : 0)
		if abs(inputTrailing.constant - trailingInset) > 0.5 {
			inputTrailing.constant = trailingInset
		}
		inputWidth.constant = layout.panel.width
		let showsInput = showsChat && layout.inputReserve > 0
		if showsInput {
			input.configure(style: .standard, draft: draft, focused: config.focused && config.active,
							reduceTransparency: config.reduceTransparency,
							onFocus: actions.focus, onSubmit: actions.submit)
		} else {
			input.tearDown()
		}
		input.isHidden = !showsInput
		view.setNeedsLayout()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard let layout = configuration?.layout, view.bounds.width > 0 else { return }
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		func physical(_ rect: CGRect) -> CGRect {
			guard rtl else { return rect }
			return CGRect(x: view.bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
		}
		var heights = LiveRoomStandardHeights()
		if !header.isHidden, layout.header.width > 0 {
			heights.header = header.sizeThatFits(CGSize(width: layout.header.width, height: .greatestFiniteMagnitude)).height
		}
		if !input.isHidden { heights.input = input.intrinsicContentSize.height }

		// Lay out the compact panel against this pass's header, even before the
		// parent consumes the measurement. Preserve the keyboard and fold boundary.
		var headerFrame = layout.header
		var panelFrame = Self.visiblePanel(layout, keyboardTop: view.keyboardLayoutGuide.layoutFrame.minY,
										   editing: configuration?.focused == true && !input.isHidden)
		if !layout.wide && !header.isHidden {
			let previous = headerFrame.height
			headerFrame.size.height = heights.header
			let stacked = layout.header.minY > layout.player.maxY + 0.5
			let delta = stacked
				? LivePortraitOverlayMetrics.reservedHeader(headerHeight: heights.header)
					- LivePortraitOverlayMetrics.reservedHeader(headerHeight: previous)
				: heights.header - previous
			panelFrame.origin.y += delta
			panelFrame.size.height = max(0, panelFrame.height - delta)
		}
		header.frame = physical(headerFrame)
		panel.frame = physical(panelFrame)
		inputWidth.constant = panel.frame.width
		inputTrailing.constant = panel.frame.maxX - view.bounds.width
		spinner.center = CGPoint(x: panel.bounds.midX, y: panel.bounds.midY)
		let reserve = input.isHidden ? 0 : (layout.wide ? heights.input + AppSpacing.m
			: LivePortraitOverlayMetrics.reservedInput(inputHeight: heights.input))
		chat.view.frame = CGRect(x: 0, y: 0, width: panel.bounds.width, height: max(0, panel.bounds.height - reserve))
		chat.hasSpace = !chat.view.bounds.isEmpty
		guard heights != lastMeasurement else { return }
		lastMeasurement = heights
		measurementTask?.cancel()
		measurementTask = Task { @MainActor [weak self] in
			guard !Task.isCancelled else { return }
			self?.actions?.measured(heights)
		}
	}

	static func visiblePanel(_ layout: LiveRoomStandardLayout, keyboardTop: CGFloat, editing: Bool) -> CGRect {
		var panel = layout.panel
		guard editing, !layout.wide else { return panel }
		panel.size.height = max(0, min(panel.maxY, keyboardTop) - panel.minY)
		return panel
	}

	func unbind() {
		measurementTask?.cancel()
		measurementTask = nil
		lastMeasurement = nil
		actions = nil
		configuration = nil
		source = nil
		draft = nil
		viewIfLoaded?.isUserInteractionEnabled = false
		spinner.stopAnimating()
		header.unbind()
		chat.unbind()
		input.tearDown()
	}
}

import Observation
import UIKit

// Measure the controls themselves, not their padding. The player and overlay
// both reserve the transport gap only while the composer is present.
struct LivePortraitChromeHeights: Equatable {
	var header: CGFloat = 0
	var transport: CGFloat = 0
	var input: CGFloat = 0

	func metrics(height: CGFloat, layout: LivePortraitSafeAreaLayout,
				 hasInput: Bool, hasTransport: Bool) -> LivePortraitOverlayMetrics {
		typealias M = LivePortraitOverlayMetrics
		let gap = hasInput ? M.transportRowSpacing : 0
		return M.resolve(
			containerHeight: height, topOverlayPadding: layout.topOverlayPadding,
			bottomOverlayPadding: layout.bottomOverlayPadding, headerHeight: header,
			inputHeight: hasInput ? input : 0, minimumInputHeight: hasInput ? M.minimumInputHeight : 0,
			transportHeight: hasTransport ? transport + gap : 0,
			minimumTransportHeight: hasTransport ? M.minimumInputHeight + gap : 0,
			minimumHeaderHeight: M.immersiveMinimumHeaderHeight
		)
	}
}

private final class LivePortraitOverlaySurface: UIView {
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}
}

private final class LivePortraitShade: UIView {
	override class var layerClass: AnyClass { CAGradientLayer.self }

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		(layer as? CAGradientLayer)?.colors = [0, 0.20, 0.42].map { UIColor.black.withAlphaComponent($0).cgColor }
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LiveRoomPortraitController: UIViewController {
	struct Playback {
		let visible: Bool
		let playing: Bool
		let stats: PlaybackStats

		init(visible: Bool, playing: Bool, stats: PlaybackStats) {
			self.visible = visible
			self.playing = playing
			self.stats = stats
		}

		@MainActor init(_ player: PlayerViewModel, needsSpeed: Bool = true) {
			visible = player.showControls
			playing = player.isPlaying
			stats = (needsSpeed && visible) ? player.stats : PlaybackStats()
		}
	}

	private var playbackRevision = 0

	func observePlayback(_ player: PlayerViewModel, render: Bool = false) {
		guard let config = configuration, config.active else { return }
		playbackRevision &+= 1
		let revision = playbackRevision
		let value = withObservationTracking {
			Playback(player, needsSpeed: config.hasTransport && config.showNetworkSpeed && config.isPlayerOwner)
		} onChange: { [weak self, weak player] in
			Task { @MainActor in
				guard let self, let player, revision == self.playbackRevision else { return }
				self.observePlayback(player, render: true)
			}
		}
		if render { updatePlayback(value) }
	}

	func updatePlayback(_ playback: Playback) {
		guard let config = configuration, let actions, let model = source else { return }
		if config.hasTransport {
			transport.configure(playing: playback.playing, availability: config.availability,
								stats: playback.stats, showNetworkSpeed: config.showNetworkSpeed,
								isPlayerOwner: config.isPlayerOwner, reduceTransparency: config.reduceTransparency,
								reduceMotion: config.reduceMotion, onToggle: actions.toggle,
								onFullscreen: actions.fullscreen)
		}
		let active = playback.visible || (config.hasInput && config.focused) || !playback.playing
			|| model.streamUnavailable != nil || model.error != nil || config.availability.isOffline
		setChromeActive(active, reduceMotion: config.reduceMotion)
	}

	struct Configuration {
		let roomID: Int
		let availability: LiveRoomAvailability
		let layout: LivePortraitSafeAreaLayout
		let boxHeight: CGFloat
		let width: CGFloat
		let safeArea: UIEdgeInsets
		let hasInput: Bool
		let hasTransport: Bool
		let focused: Bool
		let playing: Bool
		let showControls: Bool
		let showNetworkSpeed: Bool
		let isPlayerOwner: Bool
		let accent: UIColor
		let scale: CGFloat
		var accessibilitySize: Bool? = nil
		var textScale: CGFloat? = nil
		let reduceTransparency: Bool
		let reduceMotion: Bool
		var active = true
	}

	struct Actions {
		let back: () -> Void
		let profile: (Int) -> Void
		let toggle: () -> Void
		let fullscreen: () -> Void
		let focus: (Bool) -> Void
		let submit: () -> Void
		let measured: (LivePortraitChromeHeights) -> Void
	}

	let header = LiveRoomHeaderView()
	let chat = LiveRoomChatPanelController(mode: .immersive)
	let transport = LiveRoomTransportView()
	let input = LiveRoomInputView()
	let dismissArea = UIControl()
	private let shade = LivePortraitShade()
	private weak var source: LiveRoomViewModel?
	private weak var draft: LiveDanmakuDraftModel?
	private var configuration: Configuration?
	private var actions: Actions?
	private var chromeActive: Bool?
	private var lastMeasurement: LivePortraitChromeHeights?
	private(set) var measurementTask: Task<Void, Never>?

	override func loadView() { view = LivePortraitOverlaySurface() }

	override func viewDidLoad() {
		super.viewDidLoad()
		overrideUserInterfaceStyle = .dark
		view.backgroundColor = .clear
		view.isOpaque = false
		view.addSubview(shade)
		view.addSubview(header)
		dismissArea.isAccessibilityElement = false
		dismissArea.addAction(UIAction { [weak self] _ in
			guard let self, dismissArea.isUserInteractionEnabled else { return }
			actions?.focus(false)
			input.endEditing(true)
		}, for: .touchUpInside)
		view.addSubview(dismissArea)
		addChild(chat)
		view.addSubview(chat.view)
		chat.didMove(toParent: self)
		view.addSubview(transport)
		view.addSubview(input)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.refreshHeader()
			self.view.setNeedsLayout()
		}
	}

	private func refreshHeader() {
		guard let config = configuration, let model = source, let actions,
			  let info = model.roomInfo else {
			header.isHidden = true
			header.unbind()
			return
		}
		let accessibility = config.accessibilitySize ?? traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		let scale = config.textScale ?? (UIFontMetrics(forTextStyle: .footnote)
			.scaledValue(for: 100, compatibleWith: traitCollection) / 100)
		header.bind(mode: .immersive(roomID: config.roomID, width: config.width, safeArea: config.safeArea,
									 accessibilitySize: accessibility, textScale: scale),
					info: info, viewModel: model, availability: config.availability,
					accent: config.accent, scale: config.scale, reduceTransparency: config.reduceTransparency,
					back: actions.back, profile: actions.profile)
	}

	func bind(_ config: Configuration, model: LiveRoomViewModel, draft: LiveDanmakuDraftModel,
			  stats: @autoclosure () -> PlaybackStats, actions: Actions) {
		loadViewIfNeeded()
		if configuration != nil, source !== model || self.draft !== draft || configuration?.roomID != config.roomID {
			unbind()
		}
		playbackRevision &+= 1
		configuration = config
		source = model
		self.draft = draft
		self.actions = actions
		view.isUserInteractionEnabled = config.active
		refreshHeader()
		chat.bind(model, mode: .immersive, active: config.active, onSelectUser: actions.profile)
		transport.isHidden = !config.hasTransport
		if !config.hasTransport { transport.unbind() }
		let focused = config.hasInput && config.focused
		if config.hasInput {
			input.isHidden = false
			input.configure(style: .immersive, draft: draft, focused: focused,
							reduceTransparency: config.reduceTransparency, onFocus: actions.focus, onSubmit: actions.submit)
		} else {
			input.tearDown()
			input.isHidden = true
		}
		dismissArea.isUserInteractionEnabled = focused
		let needsSpeed = config.hasTransport && config.showNetworkSpeed && config.isPlayerOwner
		updatePlayback(Playback(visible: config.showControls, playing: config.playing,
								stats: needsSpeed ? stats() : PlaybackStats()))
		view.setNeedsLayout()
	}

	private func setChromeActive(_ active: Bool, reduceMotion: Bool) {
		guard active != chromeActive else { return }
		let animate = chromeActive != nil && !reduceMotion && view.window != nil
		chromeActive = active
		let controls: [UIView] = [header, transport, input]
		for control in controls {
			control.isUserInteractionEnabled = active
			control.accessibilityElementsHidden = !active
		}
		let changes = { [self] in
			for control in controls { control.alpha = active ? 1 : 0 }
			chat.view.alpha = active ? 1 : 0.60
			shade.alpha = active ? 1 : 0.65
		}
		if animate {
			UIView.animate(withDuration: 0.22, delay: 0,
						   options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction], animations: changes)
		} else {
			UIView.performWithoutAnimation(changes)
		}
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard let config = configuration, view.bounds.width > 0, view.bounds.height > 0 else { return }
		let width = view.bounds.width
		let height = view.bounds.height
		let padding = LivePortraitHeaderBudget.overlayHorizontalPadding
		let left = max(0, config.safeArea.left)
		let safeWidth = max(0, width - left - max(0, config.safeArea.right))
		let innerWidth = max(0, safeWidth - 2 * padding)
		let headerSize = CGSize(width: innerWidth, height: .greatestFiniteMagnitude)
		let heights = LivePortraitChromeHeights(
			header: source?.roomInfo == nil ? 0 : header.sizeThatFits(headerSize).height,
			transport: config.hasTransport ? transport.intrinsicContentSize.height : 0,
			input: config.hasInput ? input.intrinsicContentSize.height : 0
		)
		let metrics = heights.metrics(height: min(height, config.boxHeight), layout: config.layout,
									  hasInput: config.hasInput, hasTransport: config.hasTransport)
		let shadeHeight = max(280, config.boxHeight * 0.46)
		shade.frame = CGRect(x: 0, y: height - shadeHeight, width: width, height: shadeHeight)
		header.frame = CGRect(x: left + padding, y: config.layout.topOverlayPadding, width: innerWidth, height: heights.header)
		let bottom = height - config.layout.bottomOverlayPadding
		let inputTop = bottom - heights.input
		if config.hasInput {
			input.frame = CGRect(x: left, y: inputTop, width: safeWidth, height: heights.input)
		}
		let transportTop = inputTop - metrics.reservedTransportHeight
		if config.hasTransport {
			transport.frame = CGRect(x: left + 12, y: transportTop, width: max(0, safeWidth - 24), height: heights.transport)
		}
		// Keep the natural measurement while a tall keyboard leaves no room for the header.
		header.isHidden = heights.header == 0 || (config.layout.keyboardDisplacement > 0 && header.frame.maxY > transportTop)
		chat.view.isHidden = !metrics.showsChatList
		chat.view.frame = CGRect(x: left, y: transportTop - metrics.chatHeight, width: safeWidth, height: metrics.chatHeight)
		chat.hasSpace = metrics.showsChatList && safeWidth > 0
		let top = header.isHidden ? 0 : header.frame.maxY
		dismissArea.frame = CGRect(x: 0, y: top, width: width, height: max(0, chat.view.frame.minY - top))
		report(heights)
	}

	private func report(_ heights: LivePortraitChromeHeights) {
		guard heights != lastMeasurement else { return }
		lastMeasurement = heights
		measurementTask?.cancel()
		// Never publish into the enclosing SwiftUI layout transaction.
		measurementTask = Task { @MainActor [weak self] in
			guard !Task.isCancelled else { return }
			self?.actions?.measured(heights)
		}
	}

	func unbind() {
		playbackRevision &+= 1
		measurementTask?.cancel()
		measurementTask = nil
		lastMeasurement = nil
		configuration = nil
		actions = nil
		source = nil
		draft = nil
		chromeActive = nil
		viewIfLoaded?.isUserInteractionEnabled = false
		header.unbind()
		transport.unbind()
		input.tearDown()
		chat.unbind()
	}
}

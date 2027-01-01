import Observation
import UIKit

@MainActor
final class PlayerStatsOverlayView: UIView {
	struct Options: Equatable {
		let currentOwner: Bool
		let multiConnection: Bool
		let diagnostics: Bool
		let snapshot: PlayerStatsDisplaySnapshot?
	}

	private static func liveOptions(owner: Bool, defaults: UserDefaults) -> Options {
		Options(currentOwner: owner, multiConnection: defaults.bool(forKey: MultiConnectionFeatureGate.defaultsKey),
				diagnostics: defaults.bool(forKey: "debug_logging_enabled"), snapshot: nil)
	}

	private struct Source: Equatable {
		let owner: UInt64
		let load: Int
		let generation: Int
		let url: URL?

		@MainActor
		init(_ player: PlayerViewModel) {
			owner = player.ownerLeaseGeneration
			load = player.loadGeneration
			generation = player.playerGeneration
			url = player.currentURL
		}
	}

	private struct Sample: Equatable {
		let source: Source?
		let display: PlayerStatsDisplaySnapshot
		let receiveRate: Bool
		let multiConnection: Bool
		let buffer: Bool
		let enhancement: VideoEnhancementConfiguration?
	}

	let panel = PlayerStatsPanelView()
	private var player: PlayerViewModel?
	private var gestures: PlayerGestureDisplay?
	private(set) var options: Options?
	private var defaults: UserDefaults?
	private var insets = PlayerChromeInsets.zero
	private var observationID: UInt64 = 0
	private var sample: Sample?
	private var groups: [PlayerStatsGroup] = []
	private var onPanelBounds: ((CGRect) -> Void)?
	private var reportedBounds: CGRect?
	private(set) var boundsTask: Task<Void, Never>?
	private(set) var initialTask: Task<Void, Never>?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = true
		panel.isHidden = true
		addSubview(panel)
		registerForTraitChanges([UITraitLayoutDirection.self]) { (self: Self, _) in self.setNeedsLayout() }
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		guard !isHidden, alpha > 0.01, !panel.isHidden, panel.isScrollable,
			  panel.frame.contains(point) else { return nil }
		return panel.hitTest(convert(point, to: panel), with: event)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func bind(player: PlayerViewModel, gestureDisplay: PlayerGestureDisplay, currentOwner: Bool,
			  snapshot: PlayerStatsDisplaySnapshot? = nil, insets: PlayerChromeInsets, defaults: UserDefaults = .standard,
			  onPanelBounds: ((CGRect) -> Void)? = nil) {
		// Live flags are sampled on attachment and defaults changes, not on every host update.
		let options = Options(currentOwner: currentOwner, multiConnection: snapshot?.enabled ?? self.options?.multiConnection ?? false,
							  diagnostics: snapshot?.diagnostics ?? self.options?.diagnostics ?? false, snapshot: snapshot)
		bind(player: player, gestureDisplay: gestureDisplay, options: options, insets: insets,
			 defaults: snapshot == nil ? defaults : nil, onPanelBounds: onPanelBounds)
	}

	func bind(player: PlayerViewModel, gestureDisplay: PlayerGestureDisplay, options: Options,
			  insets: PlayerChromeInsets, defaults: UserDefaults? = nil, onPanelBounds: ((CGRect) -> Void)?) {
		let newSource = self.player !== player || gestures !== gestureDisplay || self.defaults !== defaults
		if self.onPanelBounds != nil && onPanelBounds == nil { resetBounds() }
		self.onPanelBounds = onPanelBounds
		if self.insets != insets || onPanelBounds != nil {
			self.insets = insets
			setNeedsLayout()
		}
		guard newSource || self.options != options else { return }
		self.player = player
		gestures = gestureDisplay
		self.defaults = defaults
		self.options = options
		restartObservation()
	}

	func unbind() {
		player = nil
		gestures = nil
		defaults = nil
		options = nil
		onPanelBounds = nil
		restartObservation()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		restartObservation()
	}

	override var center: CGPoint {
		didSet {
			if center != oldValue, onPanelBounds != nil { setNeedsLayout() }
		}
	}

	private func restartObservation() {
		NotificationCenter.default.removeObserver(self, name: UserDefaults.didChangeNotification, object: nil)
		observationID &+= 1
		initialTask?.cancel()
		initialTask = nil
		resetBounds()
		sample = nil
		panel.isHidden = true
		guard window != nil, player != nil else { return }
		if let defaults, let options {
			NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged(_:)),
				name: UserDefaults.didChangeNotification, object: defaults)
			self.options = Self.liveOptions(owner: options.currentOwner, defaults: defaults)
		}
		// Read clocks only after the enclosing SwiftUI update has finished.
		initialTask = Task { @MainActor [weak self, observationID] in self?.refresh(observationID) }
	}

	@objc nonisolated private func defaultsChanged(_ notification: Notification) {
		Task { @MainActor [weak self] in
			guard let self, window != nil, let defaults, let options else { return }
			let next = Self.liveOptions(owner: options.currentOwner, defaults: defaults)
			guard next != options else { return }
			self.options = next
			observationID &+= 1
			initialTask?.cancel()
			refresh(observationID)
		}
	}

	private func refresh(_ id: UInt64) {
		guard id == observationID, window != nil, let player, let gestures, let options else { return }
		let next = withObservationTracking {
			capture(player, gestures, options)
		} onChange: { [weak self] in
			Task { @MainActor in self?.refresh(id) }
		}
		guard next != sample else { return }
		if next.source != sample?.source { resetBounds() }
		let previous = sample
		sample = next
		let rows = next.display.groups(showsReceiveRate: next.receiveRate,
									   allowsMultiConnection: next.multiConnection,
									   showsBuffer: next.buffer, configuration: next.enhancement)
		guard previous?.display.fullscreen != next.display.fullscreen || previous?.source != next.source
				|| groups != rows else { return }
		groups = rows
		panel.isHidden = false
		setNeedsLayout()
	}

	private func capture(_ player: PlayerViewModel, _ gestures: PlayerGestureDisplay, _ options: Options) -> Sample {
		let allowed = ExperimentalSettingsStore.shared.isAllowed(.multiConnection)
		if let snapshot = options.snapshot {
			return Sample(source: nil, display: snapshot, receiveRate: snapshot.mode != .offline,
						  multiConnection: allowed, buffer: true, enhancement: nil)
		}
		let source = Source(player)
		let scheme = source.url?.scheme?.lowercased()
		let mode = player.mode
		let stats = player.stats
		// The clock ticks more frequently than the visible tenths of a second.
		let ahead = options.currentOwner && mode.isSeekable ? player.displayedBufferAhead(gestureDisplay: gestures) : nil
		let display = PlayerStatsDisplaySnapshot(
			stats: stats, status: player.multiConnectionDisplay, mode: mode,
			enabled: options.multiConnection, diagnostics: options.diagnostics, fullscreen: player.isFullscreen,
			bufferedAhead: ahead.flatMap { $0.isFinite ? ($0 * 10).rounded(.toNearestOrEven) / 10 : nil }
		)
		return Sample(source: source, display: display, receiveRate: mode != .offline && (scheme == "http" || scheme == "https"),
					  multiConnection: allowed, buffer: options.currentOwner,
					  enhancement: stats.videoEnhancement == nil ? nil : player.effectiveVideoEnhancementConfiguration)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let sample, bounds.width > 0, bounds.height > 0 else { return }
		panel.configure(groups: groups, compact: bounds.height < 260)
		let sideMargin: CGFloat = sample.display.fullscreen ? 0 : 8
		let leading = sideMargin + insets.horizontal
		let trailing = sideMargin + insets.horizontal
		let top = 8 + insets.top
		let bottom = 8 + insets.bottom
		let maxWidth = max(0, bounds.width - leading - trailing)
		let maxHeight = max(0, bounds.height - top - bottom)
		let size = panel.sizeThatFits(CGSize(width: maxWidth, height: maxHeight))
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		panel.frame = CGRect(
			x: rtl ? bounds.maxX - leading - size.width : bounds.minX + leading,
			y: bounds.minY + top,
			width: size.width,
			height: size.height
		)
		panel.layoutIfNeeded()
		scheduleBoundsReport()
	}

	private func resetBounds() {
		boundsTask?.cancel()
		boundsTask = nil
		reportedBounds = nil
	}

	private func scheduleBoundsReport() {
		guard onPanelBounds != nil, boundsTask == nil, let window,
			  panel.convert(panel.bounds, to: window) != reportedBounds else { return }
		// Resolve both geometry and callback at delivery, not when layout was requested.
		boundsTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			layoutIfNeeded()
			boundsTask = nil
			guard let window = self.window, let player, let sample, let onPanelBounds, !panel.isHidden else { return }
			if let source = sample.source, source != Source(player) { return }
			let frame = panel.convert(panel.bounds, to: window)
			guard !frame.isEmpty, frame != reportedBounds else { return }
			reportedBounds = frame
			onPanelBounds(frame)
		}
	}
}

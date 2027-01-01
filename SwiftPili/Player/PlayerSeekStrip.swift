import Observation
import SwiftUI
import UIKit

enum PlayerSeekStripPresentationPolicy {
	static func shouldExpandThumbSpeedCapsule(
		loadingDisplayMode: PlayerLoadingDisplayMode,
		persistence: PlayerSpeedCapsulePersistence = .bufferingOrControlsOnly,
		mode: PlayerMode,
		isCenterBufferingOverlayPresented: Bool,
		playbackEnded: Bool,
		isLoadingOrBuffering: Bool,
		controlsOrScrubActive: Bool
	) -> Bool {
		guard loadingDisplayMode == .seekBarCapsule,
			  mode != .offline,
			  !isCenterBufferingOverlayPresented,
			  !playbackEnded else {
			return false
		}
		if isLoadingOrBuffering {
			return true
		}
		switch persistence {
		case .bufferingOrControlsOnly:
			return controlsOrScrubActive
		case .onActiveTraffic, .alwaysPinned:
			return true
		}
	}

	static func liveThumbSpeedText(
		loadingDisplayMode: PlayerLoadingDisplayMode,
		persistence: PlayerSpeedCapsulePersistence,
		mode: PlayerMode,
		isCenterBufferingOverlayPresented: Bool,
		playbackEnded: Bool,
		isLoadingOrBuffering: Bool,
		controlsOrScrubActive: Bool,
		networkSpeedBytesPerSecond: Double
	) -> String? {
		guard shouldExpandThumbSpeedCapsule(
			loadingDisplayMode: loadingDisplayMode,
			persistence: persistence,
			mode: mode,
			isCenterBufferingOverlayPresented: isCenterBufferingOverlayPresented,
			playbackEnded: playbackEnded,
			isLoadingOrBuffering: isLoadingOrBuffering,
			controlsOrScrubActive: controlsOrScrubActive
		) else {
			return nil
		}
		if isLoadingOrBuffering || persistence == .alwaysPinned {
			return PlayerBufferingPresentationPolicy.formattedNetworkSpeed(
				networkSpeedBytesPerSecond,
				mode: mode
			)
		}
		return PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(
			networkSpeedBytesPerSecond,
			mode: mode
		)
	}

	static func shouldMountStageSeekStrip(
		surfaceRoleIsInline: Bool,
		isPlayerFullscreen: Bool
	) -> Bool {
		surfaceRoleIsInline && !isPlayerFullscreen
	}
}

// The strip and portrait bar share the display with surface swipes. Only the bar
// which started a preview may cancel it or commit its target.
@MainActor
struct PlayerBarScrub {
	struct Source: Hashable {
		let owner: String
		let generation: UInt64
		let load: Int
		let backend: ObjectIdentifier
		let runtime: UInt64

		@MainActor static func current(player: PlayerViewModel, owner: String) -> Self? {
			guard let lease = player.currentOwnerLease, lease.owner == owner,
				  player.currentURL != nil, player.mode.isSeekable,
				  player.duration.isFinite, player.duration > 0 else { return nil }
			_ = player.playerGeneration
			let backend = player.backend
			return Self(owner: lease.owner, generation: lease.generation, load: player.loadGeneration,
						backend: ObjectIdentifier(backend), runtime: backend.runtimeGeneration)
		}
	}

	private(set) var active: Source?
	private(set) var interactionID: UUID?
	private var previewTarget: TimeInterval?

	func accepts(_ source: Source?, display: PlayerGestureDisplay) -> Bool {
		guard let source else { return false }
		if let active { return active == source && display.isSeeking }
		return !display.isSeeking
	}

	mutating func update(_ fraction: Double, from source: Source?, duration: Double,
						 display: PlayerGestureDisplay) -> Bool {
		guard accepts(source, display: display) else { return false }
		if active == nil { interactionID = UUID() }
		active = source
		display.scrub(fraction: fraction, duration: duration)
		previewTarget = display.seekValue
		return true
	}

	mutating func cancelObserved(_ id: UUID?, display: PlayerGestureDisplay) -> Bool {
		guard let id, id == interactionID else { return false }
		guard display.isSeeking, display.seekValue == previewTarget else {
			clearInteraction()
			return false
		}
		return cancel(from: active, display: display)
	}

	private mutating func clearInteraction() {
		active = nil
		interactionID = nil
		previewTarget = nil
	}

	mutating func cancel(from source: Source?, display: PlayerGestureDisplay) -> Bool {
		guard let source, source == active else { return false }
		clearInteraction()
		display.cancelSeek()
		return true
	}

	mutating func finish(from source: Source?, current: Source?, display: PlayerGestureDisplay,
						 seek: (TimeInterval) -> Void) -> Bool {
		guard let source, source == active else { return false }
		guard source == current, display.isSeeking else { return cancel(from: source, display: display) }
		clearInteraction()
		display.commitSeek(seek)
		return true
	}
}

private extension CompactSeekBar.Configuration {
	var extendsHitArea: Bool { pinned && (prominent || scrubbing) }
}

final class InlineSeekStripView: UIView {
	enum Mode {
		case inline(gestureDisplay: PlayerGestureDisplay, chromeInsets: PlayerChromeInsets,
					containerHeight: CGFloat, suppressScrubPreview: Bool = false, animation: Animation? = nil)
		case ambient
	}

	private var runtime = SeekStripRuntime()
	private weak var boundPlayer: PlayerViewModel?
	private var boundOwner: String?
	private var source: PlayerBarScrub.Source?
	private var startRevision = 0
	private let binder = ObservationBinder<@MainActor () -> Void>()

	override var intrinsicContentSize: CGSize {
		CGSize(width: UIView.noIntrinsicMetric, height: ambient ? 2.5 : CompactSeekBar.rowHeight)
	}

	func bind(_ mode: Mode, player: PlayerViewModel, owner: String, isCurrentOwner: Bool,
			  inlineCornerRadius: CGFloat = 0, display: PlayerControlsDisplay,
			  preferences: PlayerControlsContainer.Preferences = .current()) {
		let thin: Bool
		if case .ambient = mode { thin = true } else { thin = false }
		if boundPlayer !== player || boundOwner != owner || ambient != thin {
			detach()
			runtime = SeekStripRuntime()
			boundPlayer = player
			boundOwner = owner
			setGeometry(inset: 0, ambient: thin)
		}
		// Nested observation also subscribes the page that called bind. Start
		// clock tracking outside its render pass, but clear inactive strips now.
		startRevision &+= 1
		let shouldDefer = display.active && isCurrentOwner && window != nil
		binder.start(initiallySuspended: shouldDefer, derive: { [weak self] in
			guard let self else { return {} }
			switch mode {
			case .inline(let gesture, let insets, let height, let suppress, let animation):
				let session = SeekStripRuntime.Session(runtime: self.runtime, player: player, owner: owner,
					isCurrentOwner: isCurrentOwner, gestureDisplay: gesture, chromeInsets: insets,
					inlineCornerRadius: inlineCornerRadius, containerHeight: height, suppressScrubPreview: suppress,
					controlAnimation: animation, highEnergyBarEnabled: preferences.highEnergy,
					loadingDisplayModeRaw: preferences.loading, speedCapsulePersistenceRaw: preferences.persistence,
					legacyShowNetworkSpeed: preferences.legacySpeed)
				let plan = session.plan(active: display.active, scale: display.scale)
				guard plan.lifecycle.mounted else { return { [weak self] in self?.clearStrip() } }
				let sample = plan.bar()
				return { [weak self] in
					guard let self else { return }
					if self.source != plan.source { self.clearStrip() }
					self.source = plan.source
					self.apply(sample, lifecycle: plan.lifecycle, inset: plan.inset, visible: plan.visible,
							   bubble: plan.preview, layout: plan.previewLayout, animation: animation, display: display)
				}
			case .ambient:
				let session = SeekStripRuntime.Ambient(runtime: self.runtime, player: player, owner: owner,
					isCurrentOwner: isCurrentOwner, inlineCornerRadius: inlineCornerRadius)
				let lifecycle = session.lifecycle(active: display.active, scale: display.scale)
				guard lifecycle.mounted else { return { [weak self] in self?.clearStrip() } }
				let sample = session.track(samplingClock: lifecycle.clock.enabled)
				return { [weak self] in
					self?.apply(sample, lifecycle: lifecycle, inset: session.horizontalInset, visible: true,
								bubble: nil, layout: nil, animation: nil, display: display)
				}
			}
		}, apply: { render, _ in
			render()
		})
		if shouldDefer {
			let expected = startRevision
			Task { @MainActor [weak self] in
				guard let self, self.startRevision == expected, self.window != nil else { return }
				self.binder.resume()
			}
		}
	}

	fileprivate func apply(_ sample: CompactSeekBar.Configuration, lifecycle: SeekStripRuntime.Lifecycle,
						   inset: CGFloat, visible: Bool, bubble: PlayerScrubPreviewBubble?,
						   layout: InlineSeekPreviewView.Layout?, animation: Animation?, display: PlayerControlsDisplay) {
		var config = sample
		config.accent = display.accent
		config.reduceMotion = display.motion.reducesGeometry
		config.enabled = config.enabled && display.enabled
		isHidden = false
		mount.bind(lifecycle, to: self)
		setGeometry(inset: inset, ambient: sample.style == .ambient)
		configure(config, visible: visible, animation: animation)
		updatePreview(visible && bubble != nil, animation: animation) { overlay in
			guard let bubble else { return }
			overlay.preview.configure(style: bubble.style, target: bubble.seekTime, duration: bubble.duration,
									  title: bubble.title, image: bubble.image, aspect: bubble.aspect,
									  fullscreen: bubble.fullscreen, speed: bubble.scrubSpeedMultiplier, accent: bubble.accent)
			overlay.configuration = layout
		}
	}

	func detach() {
		startRevision &+= 1
		binder.stop()
		boundPlayer = nil
		boundOwner = nil
		clearStrip()
	}

	private func clearStrip() {
		source = nil
		mount.detach()
		bar.reset()
		overlay?.removeFromSuperview()
		overlay = nil
		visible = nil
		isHidden = true
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
	}

	let bar = CompactSeekBar()
	let mount = SeekStripMount()
	private var inset: CGFloat = 0
	private var ambient = false

	func setGeometry(inset: CGFloat, ambient: Bool) {
		guard self.inset != inset || self.ambient != ambient else { return }
		self.inset = inset
		self.ambient = ambient
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			binder.suspend()
		} else {
			binder.resume()
		}
		mount.schedule()
	}
	private var extended = false { didSet { if extended != oldValue { setNeedsLayout() } } }
	private(set) var overlay: InlineSeekPreviewView?
	private var visible: Bool?

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(bar)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = max(0, bounds.width - 2 * inset)
		let height = ambient ? 2.5 : CompactSeekBar.rowHeight
		bar.frame = CGRect(x: inset, y: 0, width: width,
						   height: height + (extended ? CompactSeekBar.hitExtension : 0))
		overlay?.frame = CGRect(x: inset, y: 0, width: width, height: bounds.height)
		mount.resize(width)
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		bar.point(inside: bar.convert(point, from: self), with: event)
	}

	func extendedBarHit(at point: CGPoint, with event: UIEvent?) -> UIView? {
		guard extended, !ambient, isUserInteractionEnabled, !isHidden, alpha > 0.01,
			  point.y >= bounds.maxY, bar.frame.contains(point) else { return nil }
		return bar.hitTest(bar.convert(point, from: self), with: event)
	}

	func configure(_ sample: CompactSeekBar.Configuration, visible: Bool, animation: Animation?) {
		bar.configure(sample)
		extended = sample.extendsHitArea
		updateVisibility(visible, interactive: sample.enabled && !ambient, animation: animation)
	}

	func updateVisibility(_ shown: Bool, interactive: Bool, animation: Animation?) {
		isUserInteractionEnabled = shown && interactive
		accessibilityElementsHidden = !isUserInteractionEnabled
		guard visible != shown else { return }
		let opacity: CGFloat = shown ? 1 : 0
		if visible != nil, let animation {
			UIView.animate(animation) { self.alpha = opacity }
		} else {
			alpha = opacity
		}
		visible = shown
	}

	func updatePreview(_ shown: Bool, animation: Animation?, configure: (InlineSeekPreviewView) -> Void) {
		guard shown else {
			guard let overlay, overlay.alpha != 0 else { return }
			if let animation {
				UIView.animate(animation) { overlay.alpha = 0 } completion: { [weak self] in
					guard self?.overlay === overlay, overlay.alpha == 0 else { return }
					overlay.removeFromSuperview()
					self?.overlay = nil
				}
			} else {
				overlay.removeFromSuperview()
				self.overlay = nil
			}
			return
		}
		let view = overlay ?? InlineSeekPreviewView(frame: bounds.insetBy(dx: inset, dy: 0))
		configure(view)
		if overlay == nil {
			overlay = view
			view.alpha = 0
			addSubview(view)
		}
		guard view.alpha != 1 else { return }
		if let animation {
			UIView.animate(animation) { view.alpha = 1 }
		} else {
			view.layer.removeAllAnimations()
			view.alpha = 1
		}
	}
}

final class InlineSeekPreviewView: UIView {
	struct Layout {
		let target: TimeInterval
		let duration: TimeInterval
		let fullscreen: Bool
		let controls: Bool
		let embedded: Bool
		let containerHeight: CGFloat
		let insets: UIEdgeInsets
		let hasImage: Bool
	}

	let preview = PlayerSeekPreviewView()
	var configuration: Layout? { didSet { setNeedsLayout() } }

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		addSubview(preview)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let config = configuration else { return }
		let stripWidth = bounds.width
		let fullscreen = config.fullscreen
		let controls = config.controls
		let embeddedInBottomBar = config.embedded
		let containerHeight = config.containerHeight
		let insets = config.insets
		let hasPreviewImage = config.hasImage
		let fraction: CGFloat = config.duration > 0 && config.target.isFinite
			? CGFloat(min(max(config.target / config.duration, 0), 1)) : 0
		let halfWidth: CGFloat = fullscreen ? 96 : 74
		let size = preview.sizeThatFits(CGSize(width: min(halfWidth * 2, stripWidth), height: CGFloat.greatestFiniteMagnitude))
		let minCenter = min(halfWidth + 4, stripWidth * 0.5)
		let maxCenter = max(minCenter, stripWidth - halfWidth - 4)
		let clampedCenter = min(max(fraction * stripWidth, minCenter), maxCenter)
		let isCompactInline = !fullscreen && containerHeight > 0 && containerHeight < 250
		let compactScale: CGFloat = (isCompactInline && hasPreviewImage) ? 0.84 : 1.0
		let desiredOffsetY: CGFloat = if embeddedInBottomBar {
			if fullscreen {
				-54
			} else if isCompactInline {
				-44
			} else {
				-48
			}
		} else if fullscreen {
			-92
		} else if isCompactInline {
			controls ? -56 : -30
		} else {
			controls ? -72 : -34
		}
		let previewOffsetY: CGFloat = {
			guard containerHeight > 0 else { return desiredOffsetY }
			let seekBottom: CGFloat = if embeddedInBottomBar {
				fullscreen
					? (44 + max(10, insets.bottom + 6))
					: (44 + 6 + insets.bottom)
			} else {
				fullscreen ? (insets.bottom + 14) : 0
			}
			let topClearance = insets.top + (controls ? 54 : 10)
			let availableFromSeekBottom = max(0, containerHeight - seekBottom - topClearance)
			let effectiveHeight = size.height * compactScale
			let maxUpwardTravel = max(28, availableFromSeekBottom - effectiveHeight)
			return max(desiredOffsetY, -maxUpwardTravel)
		}()
		preview.bounds = CGRect(origin: .zero, size: size)
		preview.transform = CGAffineTransform(scaleX: compactScale, y: compactScale)
		preview.center = CGPoint(x: bounds.minX + clampedCenter,
								 y: bounds.maxY + previewOffsetY - size.height * compactScale / 2)
	}
}

extension SeekStripRuntime {
	static func cadence(duration: Double, width: CGFloat, scale: CGFloat, seeking: Bool,
						canSample: @autoclosure () -> Bool, rate: @autoclosure () -> Double) -> TimeInterval? {
		guard duration.isFinite, duration > 0, width.isFinite, width > 0,
			  scale.isFinite, scale > 0 else { return nil }
		if seeking { return BufferedTimeUIProjection.defaultCadence }
		guard canSample() else { return nil }
		let speed = rate()
		guard speed.isFinite, speed > 0 else { return nil }
		let process = ProcessInfo.processInfo
		let conserve = process.isLowPowerModeEnabled
			|| process.thermalState == .serious
			|| process.thermalState == .critical
		let floorInterval: TimeInterval = conserve ? 0.5 : (1.0 / 15)
		let capInterval: TimeInterval = conserve ? 0.5 : BufferedTimeUIProjection.defaultCadence
		let interval = duration / Double(width) / speed
		return min(max(interval, floorInterval), capInterval)
	}

	@MainActor
	struct Session {
		let runtime: SeekStripRuntime
		let player: PlayerViewModel
		let owner: String
		let isCurrentOwner: Bool
		let gestureDisplay: PlayerGestureDisplay
		let chromeInsets: PlayerChromeInsets
		var inlineCornerRadius: CGFloat = 0
		var containerHeight: CGFloat = 0
		var suppressScrubPreview = false
		var embeddedInBottomBar = false
		var controlsVisible = true
		let controlAnimation: Animation?
		var bottomChrome: PlayerBottomChromeContent? = nil
		let highEnergyBarEnabled: Bool
		let loadingDisplayModeRaw: String
		let speedCapsulePersistenceRaw: String
		let legacyShowNetworkSpeed: Bool
		struct Projection: Equatable {
			let progress: Double
			let buffered: Double
		}

		private var isOwner: Bool {
			guard isCurrentOwner, player.ownerKey == owner else { return false }
			return bottomChrome?.scope.isCurrent(for: player) ?? true
		}

		private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
			if let parsed = PlayerLoadingDisplayMode(rawValue: loadingDisplayModeRaw) {
				return parsed
			}
			return legacyShowNetworkSpeed ? .seekBarCapsule : .centerOverlay
		}

		private var isLoadingForSeekBarCapsule: Bool {
			(player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded
		}

		private var loadingCapsule: Bool {
			effectiveLoadingDisplayMode == .seekBarCapsule && isLoadingForSeekBarCapsule
		}

		private var effectiveSpeedCapsulePersistence: PlayerSpeedCapsulePersistence {
			PlayerSpeedCapsulePersistence(rawValue: speedCapsulePersistenceRaw) ?? .bufferingOrControlsOnly
		}

		private var isInlineBottomEdge: Bool {
			!embeddedInBottomBar && !player.isFullscreen
		}

		private var isThumbSpeedCapsuleModeActive: Bool {
			let controlsOrScrubActive = player.showControls || gestureDisplay.isSeeking
			return PlayerSeekStripPresentationPolicy.shouldExpandThumbSpeedCapsule(
				loadingDisplayMode: effectiveLoadingDisplayMode,
				persistence: effectiveSpeedCapsulePersistence,
				mode: player.mode,
				isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
				playbackEnded: player.playbackEnded,
				isLoadingOrBuffering: isLoadingForSeekBarCapsule,
				controlsOrScrubActive: controlsOrScrubActive
			)
		}

		private var liveThumbSpeedText: String? {
			guard isThumbSpeedCapsuleModeActive else { return nil }
			let controlsOrScrubActive = player.showControls || gestureDisplay.isSeeking
			return PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: effectiveLoadingDisplayMode,
				persistence: effectiveSpeedCapsulePersistence,
				mode: player.mode,
				isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
				playbackEnded: player.playbackEnded,
				isLoadingOrBuffering: isLoadingForSeekBarCapsule,
				controlsOrScrubActive: controlsOrScrubActive,
				networkSpeedBytesPerSecond: player.stats.networkSpeed
			)
		}

		private var displayedThumbSpeedText: String? {
			guard isThumbSpeedCapsuleModeActive else { return nil }
			return liveThumbSpeedText ?? runtime.retainedSpeed
		}

		private var isBufferingForSeekBar: Bool {
			player.isBuffering || loadingCapsule
		}

		private var isStripVisible: Bool {
			if embeddedInBottomBar {
				return controlsVisible || player.showControls || gestureDisplay.isSeeking || loadingCapsule
			}
			return player.showControls
				|| gestureDisplay.isSeeking
				|| !player.playbackEnded
				|| loadingCapsule
		}

		private var isStripInteractive: Bool {
			guard runtime.scrub.accepts(scrubSource, display: gestureDisplay) else { return false }
			return embeddedInBottomBar || player.showControls || gestureDisplay.isSeeking
		}

		struct Plan {
			let layout: PlayerBottomChromeLayout?
			let inset: CGFloat
			let lifecycle: Lifecycle
			let source: PlayerBarScrub.Source?
			let visible: Bool
			let preview: PlayerScrubPreviewBubble?
			let previewLayout: InlineSeekPreviewView.Layout?
			let bar: @MainActor () -> CompactSeekBar.Configuration
			let bottomStrip: @MainActor () -> PlayerBottomChromeView.Strip?
		}

		func plan(active: Bool, scale: CGFloat) -> Plan {
			let layout = bottomChrome.flatMap { bottomChrome in
				PlayerBottomChromeLayout.resolve(
					insets: chromeInsets, showsTransport: bottomChrome.showsTransport,
					fullscreen: player.isFullscreen, seekable: player.mode.isSeekable,
					isOwner: isOwner, hasURL: player.currentURL != nil, loadingCapsule: loadingCapsule
				)
			}
			let mounted = bottomChrome == nil
				? isOwner && player.mode.isSeekable && (player.currentURL != nil || loadingCapsule)
				: layout?.mountsSeekStrip == true
			let inset = bottomChrome == nil
				? (embeddedInBottomBar ? 0 : (player.isFullscreen ? chromeInsets.horizontal : inlineCornerRadius))
				: (layout?.horizontal ?? 0)
			let clock = ClockInput(player: player, active: active && mounted && isStripVisible,
								   seeking: gestureDisplay.isSeeking, scale: scale)
			let source = mounted ? scrubSource : nil
			// A deferred observer callback can outlive a drag even on the same source.
			let observedID = runtime.scrub.interactionID
			let chapters = mounted ? runtime.chapterTicks(for: player) : []
			let points = mounted ? runtime.points : []
			let allowed = isThumbSpeedCapsuleModeActive
			let live = (mounted && allowed) ? liveThumbSpeedText : nil
			let speed = (mounted && allowed) ? (live ?? runtime.retainedSpeed) : nil
			let preview = mounted && showsPreview ? previewBubble : nil
			let enabled = highEnergyBarEnabled
			let lifecycle = Lifecycle(runtime: runtime, player: player, energyEnabled: enabled,
									  mounted: mounted, clock: clock, refresh: {
				if runtime.scrub.active != source { cancelObservedScrub(observedID) }
				runtime.refresh(player: player, source: source, energyEnabled: enabled,
								seeking: gestureDisplay.isSeeking, speed: live, allowed: allowed)
			}, cancel: { cancelObservedScrub(observedID) })
			let visible = mounted && isStripVisible
			let interactive = visible && isStripInteractive
			let bar: @MainActor () -> CompactSeekBar.Configuration = {
				let value = projection(samplingClock: clock.enabled)
				return .init(
					progress: value.progress, duration: player.duration, buffered: value.buffered,
					reverseBuffered: player.reversePlayback != nil,
					segments: runtime.segments,
					chapters: chapters, points: points, scrubbing: gestureDisplay.isSeeking,
					prominent: embeddedInBottomBar || player.showControls, buffering: isBufferingForSeekBar,
					pinned: isInlineBottomEdge, speedText: speed, enabled: interactive,
					onScrub: { updateScrub($0, from: source) },
					onCommit: { finishScrub(from: source) },
					onSpeed: { updateScrubSpeedMultiplier($0, from: source) },
					onCancel: { cancelScrub(from: source) },
					sampling: !clock.enabled ? nil : .init(runtime: runtime) {
						guard source == scrubSource else { return nil }
						let sample = projection(samplingClock: true)
						return (sample.progress, sample.buffered)
					}
				)
			}
			return Plan(layout: layout, inset: inset, lifecycle: lifecycle, source: source,
						visible: visible, preview: preview,
						previewLayout: preview.map(inlineLayout), bar: bar) {
				guard mounted else { return nil }
				return .init(bar: bar(), source: source, preview: preview,
							 containerHeight: containerHeight, topClearance: chromeInsets.top + (player.showControls ? 54 : 10),
							 animation: controlAnimation)
			}
		}

		private var showsPreview: Bool {
			gestureDisplay.isSeeking && !suppressScrubPreview && isStripVisible
		}

		private var previewBubble: PlayerScrubPreviewBubble {
			PlayerScrubPreviewBubble(player: player, seekTime: gestureDisplay.seekValue,
									 scrubSpeedMultiplier: gestureDisplay.scrubSpeedMultiplier)
		}

		private func inlineLayout(_ bubble: PlayerScrubPreviewBubble) -> InlineSeekPreviewView.Layout {
			.init(
				target: bubble.seekTime, duration: bubble.duration, fullscreen: bubble.fullscreen,
				controls: player.showControls, embedded: embeddedInBottomBar, containerHeight: containerHeight,
				insets: .init(top: chromeInsets.top, left: 0, bottom: chromeInsets.bottom, right: 0),
				hasImage: bubble.image != nil
			)
		}

		private var scrubSource: PlayerBarScrub.Source? {
			isOwner ? .current(player: player, owner: owner) : nil
		}

		private func updateScrubSpeedMultiplier(_ multiplier: Double, from source: PlayerBarScrub.Source?) {
			guard source == scrubSource, runtime.scrub.accepts(source, display: gestureDisplay) else { return }
			if gestureDisplay.scrubSpeedMultiplier != multiplier {
				gestureDisplay.scrubSpeedMultiplier = multiplier
			}
		}

		private func updateScrub(_ fraction: Double, from source: PlayerBarScrub.Source?) {
			guard source == scrubSource,
				  runtime.scrub.update(fraction, from: source, duration: player.duration, display: gestureDisplay) else { return }
			player.scheduleHideControls(isSeeking: true)
		}

		private func cancelObservedScrub(_ id: UUID?) {
			// A mutating call on @Observable scrub invalidates its observers even
			// when cancelObserved returns false. Never rebind an idle strip.
			guard let id, runtime.scrub.interactionID == id else { return }
			let source = runtime.scrub.active
			if runtime.scrub.cancelObserved(id, display: gestureDisplay), source == scrubSource {
				player.scheduleHideControls()
			}
		}

		private func cancelScrub(from source: PlayerBarScrub.Source?) {
			if runtime.scrub.cancel(from: source, display: gestureDisplay), source == scrubSource {
				player.scheduleHideControls()
			}
		}

		private func finishScrub(from source: PlayerBarScrub.Source?) {
			let current = scrubSource
			let ended = runtime.scrub.finish(from: source, current: current, display: gestureDisplay,
											seek: player.commitBarSeek)
			if ended && source == current { player.scheduleHideControls() }
		}

		func projection(samplingClock: Bool) -> Projection {
			guard isOwner, player.duration.isFinite, player.duration > 0 else {
				return Projection(progress: 0, buffered: 0)
			}
			let position = player.seekStripDisplayPosition(gestureDisplay: gestureDisplay, samplingClock: samplingClock)
			let end = player.seekStripBufferedEnd(samplingClock: samplingClock) ?? 0
			return Projection(progress: position / player.duration, buffered: end / player.duration)
		}

		func samplingInterval(
			sceneIsActive: Bool, isVisible: Bool, width: CGFloat, displayScale: CGFloat
		) -> TimeInterval? {
			guard sceneIsActive, isVisible, isOwner, player.mode.isSeekable,
				  player.currentURL != nil, isStripVisible else { return nil }
			return SeekStripRuntime.cadence(duration: player.duration, width: width, scale: displayScale,
											seeking: gestureDisplay.isSeeking, canSample: player.canSampleSeekStripClock,
											rate: Double(player.playbackRate))
		}
	}
}

extension SeekStripRuntime {
	@MainActor
	struct Ambient {
		let runtime: SeekStripRuntime
		let player: PlayerViewModel
		let owner: String
		let isCurrentOwner: Bool
		let inlineCornerRadius: CGFloat
		private var isOwner: Bool { isCurrentOwner && player.ownerKey == owner }

		var horizontalInset: CGFloat {
			max(0, inlineCornerRadius * 0.45)
		}

		func lifecycle(active: Bool, scale: CGFloat) -> Lifecycle {
			let mounted = isOwner && player.mode.isSeekable && player.currentURL != nil
			let clock = ClockInput(player: player, active: active && mounted, seeking: false, scale: scale)
			return Lifecycle(runtime: runtime, player: player, energyEnabled: false,
							 mounted: mounted, clock: clock, refresh: {
				runtime.refresh(player: player, source: nil, energyEnabled: false,
								seeking: false, speed: nil, allowed: false)
			})
		}

		func track(samplingClock: Bool) -> CompactSeekBar.Configuration {
			let progress = displayedProgress(samplingClock: samplingClock)
			return .init(progress: progress, buffered: displayedBuffered(progress: progress, samplingClock: samplingClock),
						 reverseBuffered: player.reversePlayback != nil,
						 segments: runtime.segments, buffering: player.isBuffering, style: .ambient,
								 sampling: samplingClock ? .init(runtime: runtime) {
				guard isOwner else { return nil }
				let position = displayedProgress(samplingClock: true)
				return (position, displayedBuffered(progress: position, samplingClock: true))
			} : nil)
		}

		private static let idleGestureDisplay = PlayerGestureDisplay()

		private func displayedProgress(samplingClock: Bool) -> Double {
			guard isOwner, player.duration.isFinite, player.duration > 0 else { return 0 }
			let position = player.seekStripDisplayPosition(
				gestureDisplay: Self.idleGestureDisplay,
				samplingClock: samplingClock
			)
			let raw = position / player.duration
			return raw.isFinite ? min(max(raw, 0), 1) : 0
		}

		private func displayedBuffered(progress: Double, samplingClock: Bool) -> Double {
			guard isOwner, player.duration.isFinite, player.duration > 0 else { return progress }
			let end = player.seekStripBufferedEnd(samplingClock: samplingClock) ?? 0
			let raw = end / player.duration
			return raw.isFinite ? min(max(raw, 0), 1) : progress
		}

	}
}

@MainActor
private enum SeekStripSponsorBuilder {
	struct CacheKey: Equatable {
		let duration: TimeInterval
		let segments: [SponsorSegment]
		let loop: PlayerABLoop?
	}

	static func cacheKey(for player: PlayerViewModel) -> CacheKey {
		let manager = SponsorBlockManager.shared
		let canDraw = player.sponsorBlockSource != nil && manager.showOnProgressBar && player.duration > 0
		return CacheKey(duration: player.duration, segments: canDraw ? manager.segments : [], loop: player.practice.loop)
	}

	static func segments(for player: PlayerViewModel) -> [SeekBarSegment] {
		sponsorSegments(for: player) + loopSegments(for: player)
	}

	static func loopSegments(for player: PlayerViewModel) -> [SeekBarSegment] {
		guard let loop = player.practice.loop, player.duration > 0 else { return [] }
		let color = UIColor.systemYellow
		let start = loop.start / player.duration
		guard let end = loop.end else {
			return [SeekBarSegment(start: start, end: start, color: color, isPOI: true)]
		}
		let finish = end / player.duration
		return [
			SeekBarSegment(start: start, end: finish, color: color.withAlphaComponent(0.55), isPOI: false),
			SeekBarSegment(start: start, end: start, color: color, isPOI: true),
			SeekBarSegment(start: finish, end: finish, color: color, isPOI: true),
		]
	}

	private static func sponsorSegments(for player: PlayerViewModel) -> [SeekBarSegment] {
		guard player.sponsorBlockSource != nil, player.duration > 0 else { return [] }
		let manager = SponsorBlockManager.shared
		let sourceBands = manager.barSegments
		let sourcePOIs = manager.poiMarkers
		guard !sourceBands.isEmpty || !sourcePOIs.isEmpty else { return [] }
		let bands = sourceBands.map {
			SeekBarSegment(
				start: $0.start / player.duration,
				end: $0.end / player.duration,
				color: $0.category.color,
				isPOI: false
			)
		}
		let pois = sourcePOIs.map {
			SeekBarSegment(
				start: $0.start / player.duration,
				end: $0.start / player.duration,
				color: $0.category.color,
				isPOI: true
			)
		}
		return bands + pois
	}
}

extension SeekStripRuntime {
	@MainActor
	struct ClockInput {
		let enabled: Bool
		let duration: Double
		let scale: CGFloat
		let seeking: Bool
		let rate: Double

		init(player: PlayerViewModel, active: Bool, seeking: Bool, scale: CGFloat) {
			let duration = player.duration
			self.duration = duration
			self.scale = scale
			self.seeking = seeking
			let rate = seeking ? 1 : Double(player.playbackRate)
			self.rate = rate
			enabled = active && player.currentURL != nil && player.mode.isSeekable
				&& duration.isFinite && duration > 0 && scale.isFinite && scale > 0
				&& (seeking || (player.canSampleSeekStripClock && rate.isFinite && rate > 0))
		}

		func interval(width: CGFloat) -> TimeInterval? {
			guard enabled else { return nil }
			return SeekStripRuntime.cadence(duration: duration, width: width, scale: scale,
											seeking: seeking, canSample: true, rate: rate)
		}
	}

	@MainActor
	struct Lifecycle {
		let runtime: SeekStripRuntime
		let player: PlayerViewModel
		let energyEnabled: Bool
		let mounted: Bool
		let clock: ClockInput
		let refresh: @MainActor () -> Void
		var cancel: @MainActor () -> Void = {}

		func start(width: CGFloat) {
			runtime.sample(every: clock.interval(width: width))
			refresh()
		}

		func stop() {
			runtime.stop()
			cancel()
		}
	}
}

@MainActor
final class SeekStripMount {
	private let id = UUID()
	private weak var host: UIView?
	private var width: CGFloat = 0
	private var input: SeekStripRuntime.Lifecycle?
	private var active: SeekStripRuntime.Lifecycle?
	private var revision = 0
	private let metadataBinder = ObservationBinder<Void>()
	private var suspended = false

	func bind(_ input: SeekStripRuntime.Lifecycle, to host: UIView) {
		suspended = false
		self.host = host
		self.input = input
		schedule()
	}

	func resize(_ width: CGFloat) {
		guard self.width != width else { return }
		self.width = width
		schedule()
	}

	func detach() {
		input = nil
		host = nil
		schedule()
	}

	func suspend() {
		suspended = true
		revision &+= 1
		metadataBinder.stop()
	}

	func schedule() {
		revision &+= 1
		let token = revision
		Task { @MainActor [self] in
			guard revision == token else { return }
			guard host?.window != nil, let input, input.mounted else {
				metadataBinder.stop()
				if let active, active.runtime.mountID == id { active.stop() }
				active = nil
				return
			}
			guard !suspended else { return }
			if let previous = active, previous.runtime !== input.runtime, previous.runtime.mountID == id {
				previous.stop()
			}
			let needsObservation = !metadataBinder.isActive || active?.player !== input.player
				|| active?.energyEnabled != input.energyEnabled || active?.runtime !== input.runtime
			input.runtime.mountID = id
			active = input
			input.start(width: width)
			if needsObservation { observe(input) }
		}
	}

	// Keep one observation across clock ticks and speed label updates.
	private func observe(_ input: SeekStripRuntime.Lifecycle) {
		metadataBinder.start {
			_ = SeekStripSponsorBuilder.cacheKey(for: input.player)
			if input.energyEnabled { input.runtime.observeCurve(for: input.player) }
		} apply: { [weak self] _, previous in
			guard let self, self.host?.window != nil,
				  let current = self.input, current.mounted, current.runtime.mountID == self.id else { return }
			if current.energyEnabled, let cid = current.player.currentCid {
				// A segment can arrive before the server reports that no curve is available.
				PlayerHighEnergyStore.shared.syncDanmakuFallback(
					aid: current.player.currentAid ?? 0, cid: cid,
					danmakuStore: current.player.danmakuStore, duration: current.player.duration
				)
			}
			if previous != nil { self.schedule() }
		}
	}
}

@MainActor @Observable
final class SeekStripRuntime {
	@ObservationIgnored fileprivate var mountID: UUID?
	struct Sampling {
		let runtime: SeekStripRuntime
		let read: @MainActor () -> (progress: Double, buffered: Double)?
	}

	@ObservationIgnored private weak var sampledBar: CompactSeekBar?

	func attach(_ bar: CompactSeekBar) { sampledBar = bar }

	func detach(_ bar: CompactSeekBar) {
		if sampledBar === bar { sampledBar = nil }
	}

	func samplePosition() {
		if let sampledBar { sampledBar.samplePosition() }
		else { tick &+= 1 }
	}

	var scrub = PlayerBarScrub()
	var tick = 0
	var segments: [SeekBarSegment] = []
	var retainedSpeed: String?
	var points: [CGFloat] = []

	@ObservationIgnored private var clock: Task<Void, Never>?
	@ObservationIgnored private var interval: TimeInterval?
	@ObservationIgnored private var collapse: Task<Void, Never>?
	@ObservationIgnored private var sponsor: SeekStripSponsorBuilder.CacheKey?
	@ObservationIgnored private var source: PlayerBarScrub.Source?
	@ObservationIgnored private var energy: Energy?
	@ObservationIgnored private var scrubbing = false
	private enum ChapterCacheKey: Equatable {
		case vod(PlayerChapterStore.ContentKey)
		case offline(URL, Int, Int)
	}

	@ObservationIgnored private var chapterCache: (key: ChapterCacheKey, duration: Double,
												   revision: UInt64, ticks: [Double])?

	fileprivate func chapterTicks(for player: PlayerViewModel) -> [Double] {
		switch player.mode {
		case .vod:
			guard let aid = player.currentAid, let cid = player.currentCid else { return [] }
			return chapterTicks(aid: aid, cid: cid, duration: player.duration, store: .shared)
		case .offline:
			guard let asset = player.offlineAsset else { return [] }
			let folder = asset.videoURL.deletingLastPathComponent().standardizedFileURL
			let key = ChapterCacheKey.offline(folder, asset.aid, asset.cid)
			let duration = player.duration
			let revision = PlayerChapterStore.shared.revision
			if let chapterCache, chapterCache.key == key, chapterCache.duration == duration,
			   chapterCache.revision == revision { return chapterCache.ticks }
			let ticks = VideoChapter.tickFractions(for: player.videoChapters, duration: duration)
			chapterCache = (key, duration, revision, ticks)
			return ticks
		case .live:
			return []
		}
	}

	func chapterTicks(aid: Int, cid: Int, duration: Double, store: PlayerChapterStore) -> [Double] {
		let key = ChapterCacheKey.vod(PlayerChapterStore.ContentKey(aid: aid, cid: cid))
		let revision = store.revision
		if let chapterCache, chapterCache.key == key, chapterCache.duration == duration,
		   chapterCache.revision == revision { return chapterCache.ticks }
		let ticks = VideoChapter.tickFractions(for: store.chapters(aid: aid, cid: cid), duration: duration)
		chapterCache = (key, duration, revision, ticks)
		return ticks
	}

	private struct Energy: Equatable {
		let key: PlayerHighEnergyStore.ContentKey
		let offline: Bool
		let hasDuration: Bool
		let generation: Int

		@MainActor init?(_ player: PlayerViewModel) {
			guard let cid = player.currentCid, cid > 0, player.mode != .live else { return nil }
			let aid = player.currentAid ?? 0
			offline = player.mode == .offline
			guard offline || aid > 0 else { return nil }
			key = .init(aid: aid, cid: cid)
			hasDuration = player.duration.isFinite && player.duration > 0
			generation = player.loadGeneration
		}
	}

	fileprivate func observeCurve(for player: PlayerViewModel) {
		guard let key = Energy(player)?.key else { return }
		_ = PlayerHighEnergyStore.shared.points(aid: key.aid, cid: key.cid)
	}

	func sample(every next: TimeInterval?) {
		guard interval != next else { return }
		interval = next
		clock?.cancel()
		clock = nil
		guard let next else { return }
		clock = Task { @MainActor [weak self] in
			while !Task.isCancelled {
				if UIApplication.shared.applicationState != .active {
					await PlayerViewModel.waitUntilAppBecomesActive()
					guard let self, !Task.isCancelled else { return }
					self.samplePosition()
					continue
				}
				do { try await Task.sleep(for: .seconds(next)) } catch { return }
				guard let self, !Task.isCancelled else { return }
				guard UIApplication.shared.applicationState == .active else { continue }
				self.samplePosition()
			}
		}
	}

	func retainSpeed(_ text: String?, allowed: Bool) {
		if !allowed || text != nil {
			collapse?.cancel()
			collapse = nil
			let next = allowed ? text : nil
			if retainedSpeed != next { retainedSpeed = next }
		} else if retainedSpeed != nil && collapse == nil {
			collapse = Task { @MainActor [weak self] in
				do { try await Task.sleep(for: .seconds(PlayerBufferingPresentationPolicy.thumbSpeedCollapseDelay)) }
				catch { return }
				guard !Task.isCancelled else { return }
				self?.retainedSpeed = nil
				self?.collapse = nil
			}
		}
	}

	func refresh(player: PlayerViewModel, source next: PlayerBarScrub.Source?, energyEnabled: Bool,
				 seeking: Bool, speed: String?, allowed: Bool) {
		if source != next {
			source = next
			retainSpeed(nil, allowed: false)
		}
		retainSpeed(speed, allowed: allowed)
		let cache = SeekStripSponsorBuilder.cacheKey(for: player)
		if sponsor != cache {
			sponsor = cache
			segments = SeekStripSponsorBuilder.segments(for: player)
		}
		let identity = energyEnabled ? Energy(player) : nil
		let changed = identity != energy
		let began = seeking && !scrubbing
		scrubbing = seeking
		if changed { energy = identity }
		guard let identity else {
			if !points.isEmpty { points = [] }
			return
		}
		let key = identity.key
		let store = PlayerHighEnergyStore.shared
		if changed || began {
			store.loadIfNeeded(aid: key.aid, cid: key.cid, danmakuStore: player.danmakuStore,
							   duration: player.duration, isOffline: identity.offline)
		}
		let values = store.points(aid: key.aid, cid: key.cid)
		if points != values { points = values }
	}

	func stop() {
		sample(every: nil)
		chapterCache = nil
		retainSpeed(nil, allowed: false)
		source = nil
		energy = nil
		sponsor = nil
		scrubbing = false
		if !segments.isEmpty { segments = [] }
		if !points.isEmpty { points = [] }
	}
}

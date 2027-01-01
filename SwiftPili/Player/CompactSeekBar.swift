import UIKit

struct SeekBarSegment: Equatable {
	let start: Double
	let end: Double
	let color: UIColor
	let isPOI: Bool
}

struct SeekScrubHaptics {
	enum Event: Equatable {
		case none, tick, boundary
	}

	static let defaultSpacing: CGFloat = 10
	static let minimumInterval: TimeInterval = 0.045

	private var lastTickPosition: CGFloat
	private var lastTickTimestamp: TimeInterval
	private var atBoundary: Bool

	init(position: CGFloat, timestamp: TimeInterval, progress: Double) {
		lastTickPosition = position
		lastTickTimestamp = timestamp
		atBoundary = Self.isBoundary(progress)
	}

	private static func isBoundary(_ progress: Double) -> Bool {
		progress <= 0.0001 || progress >= 0.9999
	}

	mutating func advance(
		position: CGFloat,
		timestamp: TimeInterval,
		progress: Double,
		spacing: CGFloat = defaultSpacing,
		minInterval: TimeInterval = minimumInterval
	) -> Event {
		let boundary = Self.isBoundary(progress)
		if boundary {
			if !atBoundary {
				atBoundary = true
				lastTickPosition = position
				lastTickTimestamp = timestamp
				return .boundary
			}
			return .none
		}
		atBoundary = false
		if abs(position - lastTickPosition) >= spacing,
		   timestamp - lastTickTimestamp >= minInterval {
			lastTickPosition = position
			lastTickTimestamp = timestamp
			return .tick
		}
		return .none
	}

	mutating func markTick(position: CGFloat, timestamp: TimeInterval, progress: Double) {
		lastTickPosition = position
		lastTickTimestamp = timestamp
		atBoundary = Self.isBoundary(progress)
	}
}

@MainActor
final class CompactSeekBar: UIView {
	nonisolated static let rowHeight: CGFloat = 24
	nonisolated static let hitExtension: CGFloat = 10

	enum Style {
		case standard, portrait, ambient, mini
		var interactive: Bool { self == .standard || self == .portrait }
	}

	enum TouchIntent {
		case pending, scrub, page

		static func resolve(dx: CGFloat, dy: CGFloat, portrait: Bool) -> Self {
			if portrait {
				if abs(dy) >= 6 && abs(dy) > abs(dx) { return .page }
				return abs(dx) >= 6 ? .scrub : .pending
			}
			return hypot(dx, dy) >= 6 ? .scrub : .pending
		}
	}

	struct Configuration {
		var progress: Double = 0
		var duration: Double = 0
		var buffered: Double = 0
		var reverseBuffered = false
		var segments: [SeekBarSegment] = []
		var chapters: [Double] = []
		var points: [CGFloat] = []
		var scrubbing = false
		var prominent = true
		var buffering = false
		var pinned = false
		var speedText: String?
		var style: Style = .standard
		var accent: UIColor = .white
		var reduceMotion = false
		var enabled = true
		var onScrub: ((Double) -> Void)?
		var onCommit: (() -> Void)?
		var onSpeed: ((Double) -> Void)?
		var onTap: ((Double) -> Void)?
		var onCancel: (() -> Void)?
		var sampling: SeekStripRuntime.Sampling?
	}

	private struct Drag {
		var progress: Double
		var lastX: CGFloat
		var timestamp: TimeInterval
		let resistance: SeekBarResistance
		var speed: Double
		var haptics: SeekScrubHaptics
	}

	private var config = Configuration()
	private var drag: Drag?
	private let selectionFeedback = UISelectionFeedbackGenerator()
	private let lightImpact = UIImpactFeedbackGenerator(style: .light)
	private let boundaryImpact = UIImpactFeedbackGenerator(style: .rigid)
	private let gesture = SeekGesture(target: nil, action: nil)
	private let track = CALayer()
	private let buffered = CALayer()
	private let played = CALayer()
	private let bands = CALayer()
	private let maskShape = CAShapeLayer()
	private let shimmer = SeekBarShimmer()
	private let curve = HighEnergyCurveView()
	private let halo = UIView()
	private let thumb = UILabel()
	private var chapters: [PlayerFineScrubbingPolicy.ChapterSegmentLayout] = []
	private var layoutWidth: CGFloat?
	private var maskHeight: CGFloat = 0
	private var activeChapter: Int?
	private var bandsDirty = true
	private var thumbWidth: CGFloat = 0
	private var chromeDuration: TimeInterval = 0
	private var morphCapsule = false
	private var thumbShadowPathSize: CGSize = .zero
	private var thumbShadowPathRadius: CGFloat = -1

	override init(frame: CGRect) {
		super.init(frame: frame)
		layer.addSublayer(track)
		for item in [buffered, played, bands, shimmer.layer] { track.addSublayer(item) }
		track.mask = maskShape
		maskShape.anchorPoint = .zero
		curve.isHidden = true
		addSubview(curve)
		addSubview(halo)
		addSubview(thumb)
		halo.backgroundColor = .white.withAlphaComponent(0.22)
		halo.layer.cornerCurve = .continuous
		halo.isUserInteractionEnabled = false
		// A UILabel can draw its own rectangular background outside the rounded layer.
		thumb.backgroundColor = .clear
		thumb.layer.backgroundColor = UIColor.white.cgColor
		thumb.font = .monospacedDigitSystemFont(ofSize: Self.capsuleFontSize, weight: .bold)
		thumb.textAlignment = .center
		thumb.textColor = .black.withAlphaComponent(0.88)
		thumb.layer.borderColor = UIColor.black.withAlphaComponent(0.10).cgColor
		thumb.layer.masksToBounds = false
		thumb.layer.cornerCurve = .continuous
		thumb.isAccessibilityElement = false
		gesture.addTarget(self, action: #selector(handleGesture))
		addGestureRecognizer(gesture)
		accessibilityLabel = String(localized: "Playback position")
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ configuration: Configuration) {
		var next = configuration
		if !next.style.interactive {
			next.scrubbing = false
			next.speedText = nil
		}
		let changedStyle = config.style != next.style
		let enabled = next.enabled && next.style.interactive
		if changedStyle || !enabled || (config.scrubbing && !next.scrubbing && drag != nil) {
			// Retire the old touch before installing callbacks for a different surface.
			invalidateGesture()
		}
		if changedStyle || config.chapters != next.chapters || config.pinned != next.pinned {
			layoutWidth = nil
		}
		if next.reduceMotion && !config.reduceMotion { stopChromeAnimations() }
		if config.segments != next.segments || config.prominent != next.prominent
			|| config.scrubbing != next.scrubbing { bandsDirty = true }
		if changedStyle || config.speedText != next.speedText {
			thumb.text = next.speedText
			thumbWidth = next.speedText.map {
				Self.estimatedCapsuleWidth(for: $0) + (next.style == .portrait ? 2 : 0)
			} ?? 0
			morphCapsule = true
		}
		if config.scrubbing != next.scrubbing {
			chromeDuration = next.style == .portrait ? 0.16 : 0.15
		} else if config.prominent != next.prominent {
			chromeDuration = 0.2
		}
		if config.sampling?.runtime !== next.sampling?.runtime {
			config.sampling?.runtime.detach(self)
		}
		config = next
		if window != nil { config.sampling?.runtime.attach(self) }
		config.progress = Self.fraction(next.progress)
		config.buffered = Self.fraction(next.buffered)
		gesture.portrait = next.style == .portrait
		gesture.isEnabled = enabled
		isUserInteractionEnabled = enabled
		isAccessibilityElement = next.style.interactive
		accessibilityIdentifier = gesture.portrait ? "player.portrait.seekBar" : nil
		accessibilityTraits = next.enabled ? .adjustable : [.adjustable, .notEnabled]
		updateAccessibilityValue()
		setNeedsLayout()
	}

	func samplePosition() {
		guard window != nil, let value = config.sampling?.read() else { return }
		let progress = Self.fraction(value.progress)
		let buffered = Self.fraction(value.buffered)
		guard progress != config.progress || buffered != config.buffered else { return }
		config.progress = progress
		config.buffered = buffered
		updateAccessibilityValue()
		setNeedsLayout()
	}

	func reset() {
		layoutWidth = nil
		stopChromeAnimations()
		configure(Configuration(enabled: false))
		shimmer.stop()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		layoutWidth = nil
		if window == nil {
			config.sampling?.runtime.detach(self)
			invalidateGesture()
			stopChromeAnimations()
			shimmer.stop()
		} else {
			config.sampling?.runtime.attach(self)
			gesture.isEnabled = config.enabled && config.style.interactive
		}
		setNeedsLayout()
	}

	private func stopChromeAnimations() {
		for item in [track, buffered, played, bands, maskShape, thumb.layer, halo.layer, curve.layer, shimmer.layer] {
			item.removeAllAnimations()
		}
		bands.sublayers?.forEach { $0.removeAllAnimations() }
	}

	// The bridge may reserve extra space below the row for the pinned touch target.
	private var pinnedBottom: CGFloat { min(bounds.height, Self.rowHeight) }

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		guard isUserInteractionEnabled else { return false }
		if config.pinned && (config.prominent || config.scrubbing) {
			return CGRect(x: 0, y: pinnedBottom + Self.hitExtension - 32, width: bounds.width, height: 32).contains(point)
		}
		return bounds.contains(point)
	}

	private var lastAccessibilityPercent: Int?

	private static func fraction(_ raw: Double) -> Double { raw.isFinite ? min(max(raw, 0), 1) : 0 }

	private func updateAccessibilityValue() {
		let progress = drag?.progress ?? config.progress
		let percent = Int((progress * 100).rounded())
		guard percent != lastAccessibilityPercent else { return }
		lastAccessibilityPercent = percent
		accessibilityValue = "\(percent)%"
	}

	override func accessibilityIncrement() { adjust(by: 0.05) }
	override func accessibilityDecrement() { adjust(by: -0.05) }

	private func adjust(by delta: Double) {
		guard isUserInteractionEnabled, drag == nil else { return }
		config.onScrub?(Self.fraction(config.progress + delta))
		config.onCommit?()
	}

	@objc private func handleGesture() {
		switch gesture.state {
		case .began, .changed:
			guard gesture.state == .began || drag != nil else { return }
			scrub(to: gesture.position.x, upward: gesture.upward, timestamp: gesture.timestamp,
				  origin: gesture.origin?.x)
		case .ended where gesture.isTap:
			tap(at: gesture.position.x)
		case .ended:
			finishDrag(at: gesture.position.x, upward: gesture.upward, timestamp: gesture.timestamp)
		case .cancelled, .failed:
			cancelDrag()
		default: break
		}
	}

	func tap(at x: CGFloat) {
		guard isUserInteractionEnabled, bounds.width > 0, x.isFinite, drag == nil else { return }
		let fraction = Self.fraction(x / bounds.width)
		if let onTap = config.onTap { onTap(fraction); return }
		config.onSpeed?(1)
		config.onScrub?(fraction)
		config.onCommit?()
	}

	func scrub(to x: CGFloat, upward: CGFloat, timestamp: TimeInterval = CACurrentMediaTime(), origin: CGFloat? = nil) {
		guard isUserInteractionEnabled, bounds.width > 0, x.isFinite else { return }
		let speed = PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: upward)
		guard let previous = drag else {
			setNeedsLayout()
			let touch = origin ?? x
			let nearThumb = abs(touch - config.progress * bounds.width) <= 22
			let start = nearThumb ? config.progress : Self.fraction(touch / bounds.width)
			drag = Drag(progress: start, lastX: x, timestamp: timestamp,
						resistance: PlayerStagePreferences.shared.snapshot.resistance, speed: speed,
						haptics: SeekScrubHaptics(position: x, timestamp: timestamp, progress: start))
			if PlayerHapticsManager.shared.interactionHapticsEnabled {
				lightImpact.impactOccurred(intensity: 0.55)
				selectionFeedback.prepare()
				boundaryImpact.prepare()
			}
			updateAccessibilityValue()
			config.onSpeed?(speed)
			config.onScrub?(start)
			return
		}
		let dx: CGFloat
		if previous.progress == 1 {
			dx = min(x, bounds.width) - min(previous.lastX, bounds.width)
		} else if previous.progress == 0 {
			dx = max(0, x) - max(0, previous.lastX)
		} else {
			dx = x - previous.lastX
		}
		guard dx != 0 || speed != previous.speed else { return }
		let elapsed = timestamp - previous.timestamp
		let gain = PlayerFineScrubbingPolicy.dragScale(duration: config.duration, width: bounds.width,
													 velocity: elapsed > 0 ? dx / elapsed : 0,
													 resistance: previous.resistance)
		var delta = dx / bounds.width * speed * gain
		if previous.resistance != .off && speed == 1 && gain > 0.95 && dx != 0 {
			// Recover distance lost to fine adjustment when sweeping to either end.
			let remaining = dx > 0 ? bounds.width - previous.lastX : previous.lastX
			let distance = dx > 0 ? 1 - previous.progress : previous.progress
			if remaining > 0 {
				delta = (dx > 0 ? 1 : -1) * max(abs(delta), distance * abs(dx) / remaining)
			}
		}
		let progress = Self.fraction(previous.progress + delta)
		var haptics = previous.haptics
		let feedback = PlayerHapticsManager.shared.interactionHapticsEnabled
		var emittedFeedback = false
		if previous.speed != speed {
			if feedback { lightImpact.impactOccurred() }
			haptics.markTick(position: x, timestamp: timestamp, progress: progress)
			emittedFeedback = true
			config.onSpeed?(speed)
		}
		if chapters.count > 1, chapter(at: progress) != chapter(at: previous.progress) {
			if feedback {
				selectionFeedback.selectionChanged()
				selectionFeedback.prepare()
			}
			haptics.markTick(position: x, timestamp: timestamp, progress: progress)
			emittedFeedback = true
		}
		if !emittedFeedback {
			switch haptics.advance(position: x, timestamp: timestamp, progress: progress) {
			case .boundary:
				if feedback {
					boundaryImpact.impactOccurred(intensity: 0.6)
					boundaryImpact.prepare()
				}
			case .tick:
				if feedback {
					selectionFeedback.selectionChanged()
					selectionFeedback.prepare()
				}
			case .none: break
			}
		}
		drag = Drag(progress: progress, lastX: x, timestamp: timestamp, resistance: previous.resistance, speed: speed,
					haptics: haptics)
		guard progress != previous.progress else { return }
		setNeedsLayout()
		updateAccessibilityValue()
		config.onScrub?(progress)
	}

	func finishDrag(at x: CGFloat? = nil, upward: CGFloat = 0, timestamp: TimeInterval = CACurrentMediaTime()) {
		guard let previous = drag else { return }
		if let x, x != previous.lastX {
			scrub(to: x, upward: upward, timestamp: timestamp)
		}
		endDrag(commit: true)
	}

	func cancelDrag() {
		endDrag(commit: false)
	}

	private func invalidateGesture() {
		if gesture.isEnabled { gesture.isEnabled = false }
		cancelDrag()
	}

	private func endDrag(commit: Bool) {
		guard drag != nil else { return }
		drag = nil
		updateAccessibilityValue()
		setNeedsLayout()
		let completion = commit ? config.onCommit : config.onCancel
		config.onSpeed?(1)
		completion?()
	}

	private func chapter(at fraction: Double) -> Int? {
		PlayerFineScrubbingPolicy.activeChapterIndex(at: fraction, segments: chapters)
	}

	private func animate(_ layer: CALayer, _ key: String, from: Any, duration: TimeInterval, spring: Bool = false) {
		let animation: CABasicAnimation
		if spring {
			let morph = CASpringAnimation(keyPath: key)
			let frequency = 2 * CGFloat.pi / 0.28
			morph.stiffness = frequency * frequency
			morph.damping = 2 * frequency * 0.84
			animation = morph
		} else {
			animation = CABasicAnimation(keyPath: key)
			animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
		}
		animation.fromValue = from
		animation.duration = duration
		layer.add(animation, forKey: key)
	}

	// Keep x and width out of the chrome animation: both can change on every clock tick.
	private func setTrackFrame(_ frame: CGRect, on layer: CALayer) {
		if chromeDuration > 0, layer.bounds.height != frame.height {
			let current = layer.presentation() ?? layer
			animate(layer, "bounds.size.height", from: current.bounds.height, duration: chromeDuration)
			if layer.position.y != frame.midY {
				animate(layer, "position.y", from: current.position.y, duration: chromeDuration)
			}
		}
		layer.frame = frame
	}

	private func tint(_ layer: CALayer, _ color: UIColor, opacity: CGFloat) {
		let resolved = color.resolvedColor(with: traitCollection)
		let next = resolved.withAlphaComponent(resolved.cgColor.alpha * opacity).cgColor
		if chromeDuration > 0, let current = layer.presentation()?.backgroundColor ?? layer.backgroundColor,
		   current != next {
			animate(layer, "backgroundColor", from: current, duration: chromeDuration)
		}
		layer.backgroundColor = next
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		defer {
			chromeDuration = 0
			morphCapsule = false
			CATransaction.commit()
		}
		let width = bounds.width
		let resized = layoutWidth != width
		if resized {
			stopChromeAnimations()
			layoutWidth = width
			chapters = PlayerFineScrubbingPolicy.chapterSegments(fractions: config.chapters, totalWidth: width)
		}
		let animated = !resized && !config.reduceMotion && window != nil && UIView.areAnimationsEnabled
		if !animated { chromeDuration = 0; morphCapsule = false }
		let portrait = config.style == .portrait
		let bright = config.style == .standard && (config.prominent || config.scrubbing)
		let rest: CGFloat = config.style != .standard ? 2.5 : (bright ? 3.5 : (config.pinned ? 2.5 : 2))
		let height: CGFloat = config.scrubbing ? (chapters.count > 1 ? 7.5 : (portrait ? 7 : 6)) : rest
		let y = config.pinned ? pinnedBottom - height : (bounds.height - height) / 2
		setTrackFrame(CGRect(x: 0, y: y, width: width, height: height), on: track)
		let progress = drag?.progress ?? config.progress
		let playedWidth = width * progress
		let moved = played.bounds.width != playedWidth
		if config.reverseBuffered {
			let reverseStart = min(playedWidth, max(0, width * config.buffered))
			setTrackFrame(CGRect(x: 0, y: 0, width: playedWidth, height: height), on: buffered)
			setTrackFrame(CGRect(x: reverseStart, y: 0, width: max(0, playedWidth - reverseStart),
								 height: height), on: played)
		} else {
			setTrackFrame(CGRect(x: 0, y: 0, width: playedWidth, height: height), on: played)
			setTrackFrame(CGRect(x: playedWidth, y: 0, width: max(0, width * config.buffered - playedWidth),
								 height: height), on: buffered)
		}
		let alpha: (back: CGFloat, buffer: CGFloat, played: CGFloat) = switch config.style {
		case .standard: bright ? (0.30, 0.50, 1) : (0.20, 0.35, 0.85)
		case .portrait: config.scrubbing ? (0.28, 0.45, 1) : (0.22, 0.38, 0.90)
		case .ambient: (0.20, 0.38, 0.90)
		case .mini: (0.24, 0, 1)
		}
		tint(track, .white, opacity: alpha.back)
		tint(buffered, config.reverseBuffered ? config.accent : .white,
			 opacity: config.reverseBuffered ? alpha.played * 0.38 : alpha.buffer)
		tint(played, config.accent, opacity: alpha.played)
		let active = config.scrubbing && chapters.count > 1 ? chapter(at: progress) : nil
		if chapters.count > 1 {
			if track.mask !== maskShape {
				track.masksToBounds = false
				track.cornerRadius = 0
				track.mask = maskShape
			}
			if resized || maskHeight != height || activeChapter != active {
				let path = CGMutablePath()
				for segment in chapters {
					let h: CGFloat = active == nil || segment.index == active ? height : 5
					let rect = CGRect(x: segment.minX, y: (height - h) / 2, width: segment.width, height: h)
					let radius = config.style == .mini ? 0 : min(h, segment.width) / 2
					path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
				}
				if animated, let old = maskShape.presentation()?.path ?? maskShape.path {
					let duration = chromeDuration > 0 ? chromeDuration : (portrait ? 0.16 : 0.15)
					animate(maskShape, "path", from: old, duration: duration)
				} else { maskShape.removeAnimation(forKey: "path") }
				maskShape.contentsScale = max(1, traitCollection.displayScale)
				maskShape.frame = track.bounds
				maskShape.path = path
				maskHeight = height
				activeChapter = active
				bandsDirty = true
			}
		} else {
			if track.mask != nil {
				maskShape.removeAnimation(forKey: "path")
				track.mask = nil
			}
			track.masksToBounds = true
			let radius = config.style == .mini ? 0 : min(height, width) / 2
			if track.cornerRadius != radius {
				if animated {
					let duration = chromeDuration > 0 ? chromeDuration : (portrait ? 0.16 : 0.15)
					animate(track, "cornerRadius", from: (track.presentation() ?? track).cornerRadius, duration: duration)
				}
				track.cornerRadius = radius
			}
			if resized || maskHeight != height || activeChapter != nil {
				maskHeight = height
				activeChapter = nil
				bandsDirty = true
			}
		}
		if bandsDirty { layoutBands(bright: bright) }
		let showShimmer = config.buffering && !config.scrubbing && window != nil && width > 0
		if animated, shimmer.layer.isHidden == showShimmer {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.2
			shimmer.layer.add(fade, forKey: "visibility")
		}
		if showShimmer {
			shimmer.start(in: track.bounds, accent: config.accent.resolvedColor(with: traitCollection),
						  reduced: config.reduceMotion)
		} else { shimmer.stop() }
		let showCurve = config.scrubbing && config.points.count >= 2
		if showCurve {
			let h: CGFloat = portrait ? 13 : 16
			curve.frame = CGRect(x: 0, y: y - h - (portrait ? 1 : 2), width: width, height: h)
			curve.configure(points: config.points, playedWidth: playedWidth,
							showsStroke: portrait || !config.prominent, accent: config.accent)
		}
		if curve.isHidden == showCurve {
			if animated {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = portrait ? 0.16 : 0.15
				curve.layer.add(fade, forKey: "visibility")
			}
			curve.isHidden = !showCurve
		}
		layoutThumb(at: playedWidth, moved: moved, visible: bright || config.scrubbing || config.speedText != nil)
	}

	private func layoutBands(bright: Bool) {
		bandsDirty = false
		setTrackFrame(track.bounds, on: bands)
		let existing = bands.sublayers ?? []
		for layer in existing.dropFirst(config.segments.count) { layer.removeFromSuperlayer() }
		for (index, segment) in config.segments.enumerated() {
			let band = index < existing.count ? existing[index] : CALayer()
			if band.superlayer == nil { bands.addSublayer(band) }
			let start = Self.fraction(segment.start) * bounds.width
			let end = Self.fraction(segment.end) * bounds.width
			setTrackFrame(CGRect(x: segment.isPOI ? start - 1 : start, y: 0,
								 width: segment.isPOI ? 2 : max(end - start, 1.5), height: bands.bounds.height), on: band)
			band.cornerRadius = min(band.bounds.width, band.bounds.height) / 2
			let opacity: CGFloat = segment.isPOI ? (bright ? 1 : 0.85) : (bright ? 0.95 : 0.75)
			tint(band, segment.color, opacity: opacity)
		}
	}

	private func layoutThumb(at x: CGFloat, moved: Bool, visible: Bool) {
		let capsule = config.speedText != nil
		let portrait = config.style == .portrait
		let inset = capsule && (config.pinned || portrait) ? Self.pinnedCapsuleEdgeInset : 0
		let h: CGFloat = capsule ? Self.capsuleHeight : (config.scrubbing || portrait ? 15 : 11)
		let w = min(capsule ? thumbWidth : h, max(0, bounds.width - 2 * inset))
		let center = Self.clampedThumbCenterX(playedWidth: x, totalWidth: bounds.width, thumbWidth: w, edgeInset: inset)
		let rect = CGRect(x: center - w / 2, y: track.frame.midY - h / 2, width: w, height: h)
		// Only the edge clamp may move with the capsule. Never interpolate a seek or clock sample.
		if moved || drag != nil {
			for layer in [thumb.layer, halo.layer] where layer.animation(forKey: "position.x") != nil {
				layer.removeAnimation(forKey: "position.x")
				layer.removeAnimation(forKey: "bounds.size")
				layer.removeAnimation(forKey: "cornerRadius")
			}
			if center != x { morphCapsule = false }
		} else if morphCapsule, center != thumb.center.x {
			for layer in [thumb.layer, halo.layer] {
				animate(layer, "position.x", from: (layer.presentation() ?? layer).position.x,
						duration: 0.28, spring: true)
			}
		}
		updateThumb(thumb, frame: rect, visible: visible)
		updateThumb(halo, frame: rect.insetBy(dx: -3.5, dy: -3.5), visible: config.scrubbing)
		thumb.layer.borderWidth = capsule ? 0.5 : 0
		thumb.layer.shadowOpacity = portrait ? (capsule ? 0.36 : 0.45) : (capsule ? 0.34 : 0.40)
		thumb.layer.shadowRadius = capsule ? 3 : (portrait ? 2.5 : 2)
		thumb.layer.shadowOffset = CGSize(width: 0, height: capsule || portrait ? 1 : 0)
		let thumbBounds = CGRect(origin: .zero, size: rect.size)
		let shadowRadius = thumbBounds.height / 2
		if thumbBounds.width > 0 && thumbBounds.height > 0 {
			if thumbShadowPathSize != thumbBounds.size || thumbShadowPathRadius != shadowRadius {
				thumb.layer.shadowPath = UIBezierPath(
					roundedRect: thumbBounds,
					cornerRadius: shadowRadius
				).cgPath
				thumbShadowPathSize = thumbBounds.size
				thumbShadowPathRadius = shadowRadius
			}
		} else if thumbShadowPathSize != .zero || thumbShadowPathRadius >= 0 {
			thumb.layer.shadowPath = nil
			thumbShadowPathSize = .zero
			thumbShadowPathRadius = -1
		}
	}

	private func updateThumb(_ view: UIView, frame: CGRect, visible: Bool) {
		let layer = view.layer
		let duration = morphCapsule ? 0.28 : chromeDuration
		let alpha: CGFloat = visible ? 1 : 0
		if duration > 0 {
			let current = layer.presentation() ?? layer
			if view.bounds.size != frame.size {
				animate(layer, "bounds.size", from: NSValue(cgSize: current.bounds.size), duration: duration, spring: morphCapsule)
				animate(layer, "cornerRadius", from: current.cornerRadius, duration: duration, spring: morphCapsule)
			}
			if view.center.y != frame.midY {
				animate(layer, "position.y", from: current.position.y, duration: duration)
			}
			if view.alpha != alpha {
				animate(layer, "opacity", from: current.opacity, duration: duration)
				if config.style == .portrait {
					let scale = CABasicAnimation(keyPath: "transform.scale")
					scale.fromValue = visible ? 0.85 : 1
					scale.toValue = visible ? 1 : 0.85
					scale.duration = duration
					scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
					layer.add(scale, forKey: "transform.scale")
				}
			}
		}
		view.frame = frame
		layer.cornerRadius = frame.height / 2
		view.alpha = alpha
	}

	nonisolated static let capsuleHeight: CGFloat = 16
	nonisolated static let capsuleFontSize: CGFloat = 9.5
	nonisolated static let capsuleHorizontalPadding: CGFloat = 7.5
	nonisolated static let pinnedCapsuleEdgeInset: CGFloat = 4

	nonisolated static func estimatedCapsuleWidth(for speedText: String) -> CGFloat {
		let font = UIFont.monospacedDigitSystemFont(ofSize: capsuleFontSize, weight: .bold)
		let textWidth = (speedText as NSString)
			.size(withAttributes: [.font: font])
			.width
			.rounded(.up)
		return max(capsuleHeight, textWidth + capsuleHorizontalPadding * 2)
	}

	nonisolated static func clampedThumbCenterX(
		playedWidth: CGFloat,
		totalWidth: CGFloat,
		thumbWidth: CGFloat,
		edgeInset: CGFloat = 0
	) -> CGFloat {
		let safeInset = edgeInset.isFinite ? max(0, edgeInset) : 0
		guard safeInset > 0 else {
			return PlayerFineScrubbingPolicy.clampedThumbCenterX(
				playedWidth: playedWidth,
				totalWidth: totalWidth,
				thumbWidth: thumbWidth
			)
		}
		let safeTotal = totalWidth.isFinite ? max(0, totalWidth) : 0
		let safeThumb = thumbWidth.isFinite ? max(0, thumbWidth) : 0
		let safePlayed = playedWidth.isFinite ? playedWidth : 0
		let minCenter = min(safeThumb * 0.5 + safeInset, safeTotal * 0.5)
		let maxCenter = max(minCenter, safeTotal - safeThumb * 0.5 - safeInset)
		return min(max(safePlayed, minCenter), maxCenter)
	}
}

private final class SeekGesture: UIGestureRecognizer {
	var portrait = false
	private(set) var origin: CGPoint?
	private(set) var timestamp: TimeInterval = 0
	private(set) var position = CGPoint.zero
	private(set) var isTap = false
	var upward: CGFloat { max(0, (origin?.y ?? position.y) - position.y) }

	override func reset() {
		super.reset()
		origin = nil
		isTap = false
	}

	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
		guard origin == nil, touches.count == 1, let touch = touches.first else {
			state = state == .possible ? .failed : .cancelled
			return
		}
		origin = touch.location(in: view)
	}

	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
		guard let origin, let touch = touches.first else { return }
		timestamp = touch.timestamp
		position = touch.location(in: view)
		if state == .began || state == .changed { state = .changed; return }
		guard state == .possible else { return }
		switch intent(from: origin) {
		case .pending: break
		case .page: state = .failed
		case .scrub: state = .began
		}
	}

	private func intent(from origin: CGPoint) -> CompactSeekBar.TouchIntent {
		.resolve(dx: position.x - origin.x, dy: position.y - origin.y, portrait: portrait)
	}

	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
		guard let origin, let touch = touches.first else { return }
		timestamp = touch.timestamp
		position = touch.location(in: view)
		if state == .possible {
			isTap = intent(from: origin) == .pending
			if !isTap { state = .failed; return }
		} else if state != .began && state != .changed { return }
		state = .ended
	}

	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
		state = state == .possible ? .failed : .cancelled
	}
}

@MainActor
private final class SeekBarShimmer {
	let layer = CALayer()
	private let gradient = CAGradientLayer()
	private var accent: UIColor?
	private var reduced = false

	init() {
		layer.isHidden = true
		layer.masksToBounds = true
		layer.addSublayer(gradient)
		gradient.startPoint = CGPoint(x: 0, y: 0.5)
		gradient.endPoint = CGPoint(x: 1, y: 0.5)
	}

	func stop() {
		guard !layer.isHidden else { return }
		layer.isHidden = true
		gradient.removeAllAnimations()
	}

	func start(in rect: CGRect, accent: UIColor, reduced: Bool) {
		guard layer.isHidden || layer.frame != rect || self.accent != accent || self.reduced != reduced
				|| (!reduced && gradient.animation(forKey: "buffering") == nil) else { return }
		self.accent = accent
		self.reduced = reduced
		layer.isHidden = false
		layer.frame = rect
		let white = UIColor.white
		if reduced {
			gradient.removeAllAnimations()
			layer.backgroundColor = nil
			gradient.frame = rect
			gradient.locations = nil
			gradient.colors = [white.cgColor, accent.withAlphaComponent(0.72).cgColor, white.cgColor]
			gradient.opacity = 0.24
			return
		}
		gradient.opacity = 1
		let animation = CABasicAnimation(keyPath: "position.x")
		animation.repeatCount = .infinity
		animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
		let width = max(48, rect.width * 0.42)
		layer.backgroundColor = white.withAlphaComponent(0.08).cgColor
		gradient.frame = CGRect(x: -width, y: 0, width: width, height: rect.height)
		gradient.locations = [0, 0.28, 0.5, 0.64, 0.8, 1]
		gradient.colors = [UIColor.clear, white.withAlphaComponent(0.20), white.withAlphaComponent(0.68),
						   accent.withAlphaComponent(0.42), white.withAlphaComponent(0.18), .clear].map(\.cgColor)
		animation.duration = 1.35
		animation.fromValue = -width / 2
		animation.toValue = rect.width + width / 2
		gradient.add(animation, forKey: "buffering")
	}
}

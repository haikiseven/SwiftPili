import Observation
import UIKit

/// Keep clock ticks local to the passive strip, away from surface binding and card gestures.
@MainActor
final class MiniPlayerCardProgress {
	let bar = CompactSeekBar()
	private var clock: PlaybackClockState?
	private var owner: PlayerOwnerLease?
	private var resolve: ((TimeInterval) -> TimeInterval)?
	private var observationID: UInt64 = 0
	private var fraction: Double?
	private var lastRenderedPixel: Int?
	private var isBackgrounded = false
	private var buffering = false
	private var accent: UIColor = .white
	private var reduceMotion = false
	private nonisolated(unsafe) var lifecycleTokens: [NSObjectProtocol] = []

	init() {
		bar.isHidden = true
		bar.isUserInteractionEnabled = false
		bar.accessibilityElementsHidden = true
		let center = NotificationCenter.default
		lifecycleTokens = [
			center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.setBackgrounded(true) }
			},
			center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.setBackgrounded(false) }
			},
		]
	}

	deinit {
		for token in lifecycleTokens {
			NotificationCenter.default.removeObserver(token)
		}
	}

	private func setBackgrounded(_ backgrounded: Bool) {
		guard isBackgrounded != backgrounded else { return }
		isBackgrounded = backgrounded
		observationID &+= 1
		if !backgrounded, clock != nil {
			sample(observationID)
		}
	}

	func layout(in box: CGRect, rtl: Bool) {
		// CompactSeekBar draws from x = 0. Only mirror the passive strip, not the video.
		let height: CGFloat = 2.5
		let widthChanged = abs(bar.bounds.width - box.width) > 0.5
		bar.bounds.size = CGSize(width: box.width, height: height)
		bar.center = CGPoint(x: box.midX, y: box.maxY - height / 2)
		bar.transform = rtl ? CGAffineTransform(scaleX: -1, y: 1) : .identity
		if widthChanged { lastRenderedPixel = nil; render() }
	}

	func configure(buffering: Bool, accent: UIColor, reduceMotion: Bool) {
		guard self.buffering != buffering || self.accent != accent || self.reduceMotion != reduceMotion else { return }
		self.buffering = buffering
		self.accent = accent
		self.reduceMotion = reduceMotion
		lastRenderedPixel = nil
		render()
	}

	func bind(clock: PlaybackClockState, owner: PlayerOwnerLease,
			  resolve: @escaping (TimeInterval) -> TimeInterval) {
		self.resolve = resolve
		guard self.clock !== clock || self.owner != owner else { return }
		self.clock = clock
		self.owner = owner
		lastRenderedPixel = nil
		observationID &+= 1
		if !isBackgrounded { sample(observationID) }
	}

	func reset() {
		guard clock != nil else { return }
		observationID &+= 1
		clock = nil
		owner = nil
		resolve = nil
		fraction = nil
		lastRenderedPixel = nil
		render()
	}

	private func sample(_ id: UInt64) {
		guard id == observationID, !isBackgrounded, let clock, let resolve else { return }
		fraction = withObservationTracking {
			let duration = clock.duration
			guard duration.isFinite, duration > 0 else { return nil }
			let time = resolve(clock.mediaTime)
			return time.isFinite ? min(max(time / duration, 0), 1) : 0
		} onChange: { [weak self] in
			Task { @MainActor in self?.sample(id) }
		}
		render()
	}

	private func render() {
		bar.isHidden = fraction == nil
		guard let fraction else {
			lastRenderedPixel = nil
			bar.reset()
			bar.isAccessibilityElement = false
			return
		}
		let width = max(1, bar.bounds.width * max(1, bar.traitCollection.displayScale))
		let pixel = Int((fraction * width).rounded())
		guard pixel != lastRenderedPixel else { return }
		lastRenderedPixel = pixel
		bar.configure(.init(progress: fraction, buffering: buffering, style: .mini,
							accent: accent, reduceMotion: reduceMotion))
	}
}

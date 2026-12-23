import Foundation
import Observation

@MainActor
@Observable
final class PlayerSurfaceGestureSession {
	enum Phase: Equatable {
		case idle, tracking, rejected, hold, seek, adjust, page, dismiss
	}

	enum PinchAction: Equatable {
		case enterImmersive, enterPureView, exitPureView, collapse
	}

	enum TapZone: Equatable {
		case normal, center, back, forward

		static func resolve(x: CGFloat, width: CGFloat) -> Self {
			guard width > 0, x.isFinite else { return .normal }
			if x < width / 3 { return .back }
			if x >= width * 2 / 3 { return .forward }
			return .center
		}
	}

	@ObservationIgnored private var pendingZone = TapZone.normal
	@ObservationIgnored private var streak: (zone: TapZone, generation: Int?, at: TimeInterval)?
	@ObservationIgnored private var feedbackTask: Task<Void, Never>?
	private(set) var skipped: TimeInterval?

	static let holdDelay: Duration = .milliseconds(200)
	static func tapDelay(portrait: Bool) -> Duration { .milliseconds(portrait ? 220 : 280) }

	private(set) var phase: Phase = .idle
	@ObservationIgnored private(set) var start: CGPoint = .zero
	@ObservationIgnored private var translation: CGSize = .zero
	@ObservationIgnored private var paging: PlayerVerticalPagingCoordinator?
	@ObservationIgnored private var holdTask: Task<Void, Never>?
	@ObservationIgnored private(set) var tapTask: Task<Void, Never>?
	@ObservationIgnored private var tapRevision: UInt64 = 0
	@ObservationIgnored private var pendingGeneration: Int?
	private let loadGeneration: @MainActor () -> Int?

	init(loadGeneration: @escaping @MainActor () -> Int? = { PlayerViewModel.existingShared?.loadGeneration }) {
		self.loadGeneration = loadGeneration
	}
	@ObservationIgnored private var pinchLatched = false
	@ObservationIgnored private var dragSuppressed = false
	@ObservationIgnored private var appliedAdjust: Double?

	var ownsTouch: Bool {
		switch phase {
		case .idle, .tracking, .rejected: false
		case .hold, .seek, .adjust, .page, .dismiss: true
		}
	}

	func begin(at start: CGPoint, canHold: @escaping @MainActor () -> Bool,
			   onHold: @escaping @MainActor () -> Void) {
		guard phase == .idle, !pinchLatched else { return }
		self.start = start
		phase = .tracking
		holdTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: Self.holdDelay)
			// The eligibility callback may cancel this touch and start another.
			guard !Task.isCancelled, let self, canHold(), !Task.isCancelled,
				  self.engageHold(if: true) else { return }
			onHold()
		}
	}

	@discardableResult
	func engageHold(if allowed: Bool) -> Bool {
		guard phase == .tracking, hypot(translation.width, translation.height) < 30, allowed else { return false }
		resetTaps()
		phase = .hold
		return true
	}

	// Error and ended overlays participate in paging, never in playback taps or holds.
	func beginOverlay(at start: CGPoint) {
		guard phase == .idle, !pinchLatched else { return }
		self.start = start
		phase = .tracking
	}

	// Return only phases that need a display or hardware update from the player.
	@discardableResult
	func move(_ delta: CGSize, portrait: Bool, paging sink: PlayerVerticalPagingCoordinator?,
			  canSeek: @autoclosure () -> Bool) -> Phase? {
		guard !dragSuppressed else { return nil }
		if phase == .page {
			paging?.change(delta.height)
			return nil
		}
		if phase == .adjust || phase == .seek || phase == .dismiss { return phase }
		guard phase == .tracking else { return nil }
		translation = delta
		let dx = delta.width, dy = delta.height
		if portrait, start.x <= 28, dx > 0, dx >= abs(dy) {
			phase = .rejected
		} else if abs(dx) > 24, abs(dx) > abs(dy) * 1.2 {
			phase = !portrait && canSeek() ? .seek : .rejected
		} else if portrait ? (abs(dy) > 28 && abs(dy) > abs(dx) * 1.15)
						   : (abs(dy) > 36 && abs(dy) >= abs(dx)) {
			if let sink {
				if sink.begin() {
					paging = sink
					phase = .page
					sink.change(dy)
				} else {
					phase = .rejected
				}
			} else {
				phase = portrait ? .dismiss : .adjust
			}
		}
		if phase != .tracking {
			holdTask?.cancel()
			resetTaps()
		}
		switch phase {
		case .adjust, .seek, .dismiss: return phase
		default: return nil
		}
	}

	func shouldApplyAdjustment(_ value: Double) -> Bool {
		if let appliedAdjust, value != 0, value != 1, abs(value - appliedAdjust) < 1.0 / 256 { return false }
		appliedAdjust = value
		return true
	}

	// The paging reducer uses the original global DragGesture prediction, including its sign.
	func end(_ delta: CGSize, predictedHeight: CGFloat?) -> Phase {
		let completed = phase
		let sink = paging
		clearTouch()
		if let predictedHeight { sink?.end(delta.height, predictedHeight) }
		else { sink?.cancel() }
		if completed == .tracking, hypot(delta.width, delta.height) > 24 { return .rejected }
		return completed
	}

	func cancel() -> Phase {
		let cancelled = phase
		let sink = paging
		clearTouch()
		resetTaps()
		sink?.cancel()
		return cancelled
	}

	private func clearTouch() {
		holdTask?.cancel()
		holdTask = nil
		paging = nil
		translation = .zero
		dragSuppressed = false
		appliedAdjust = nil
		phase = .idle
	}

	func resetTaps() {
		tapRevision &+= 1
		tapTask?.cancel()
		tapTask = nil
		pendingGeneration = nil
		streak = nil
		feedbackTask?.cancel()
		feedbackTask = nil
		if skipped != nil { skipped = nil }
	}

	// Resolve a danmaku candidate on first release only, before it moves away.
	func tap(portrait: Bool, zone: TapZone = .normal, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
			 skip: (Bool) -> TimeInterval = { _ in 0 }, candidate: () -> HitDanmakuBullet?,
			 single: @escaping @MainActor (HitDanmakuBullet?) -> Void, double: () -> Void) {
		tapRevision &+= 1
		let revision = tapRevision
		let generation = loadGeneration()
		let continuing = streak.map {
			$0.zone == zone && $0.generation == generation && now >= $0.at && now - $0.at <= 0.5
		} ?? false
		streak = nil
		var paired = false
		if let tapTask {
			tapTask.cancel()
			self.tapTask = nil
			// A released contact can outlive the paging recognizer that sent it.
			paired = pendingGeneration == generation && pendingZone == zone
			pendingGeneration = nil
		}
		if paired || continuing {
			guard zone == .back || zone == .forward else { double(); return }
			let delta = skip(zone == .forward)
			guard revision == tapRevision, generation == loadGeneration() else { return }
			streak = (zone, generation, now)
			guard delta != 0 else { return }
			skipped = (continuing ? skipped ?? 0 : 0) + delta
			feedbackTask?.cancel()
			feedbackTask = Task { @MainActor [weak self] in
				try? await Task.sleep(for: .milliseconds(850))
				guard !Task.isCancelled, let self else { return }
				skipped = nil
				feedbackTask = nil
			}
			return
		}
		pendingZone = zone
		let hit = candidate()
		guard revision == tapRevision, generation == loadGeneration() else { return }
		pendingGeneration = generation
		tapTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: Self.tapDelay(portrait: portrait))
			guard !Task.isCancelled, let self, self.tapRevision == revision else { return }
			self.tapTask = nil
			self.pendingGeneration = nil
			guard self.loadGeneration() == generation else { return }
			single(hit)
		}
	}

	func pinch(scale: CGFloat, immersive: Bool, pureView: Bool) -> PinchAction? {
		guard !pinchLatched else { return nil }
		if abs(scale - 1) > 0.04 { resetTaps() }
		if abs(scale - 1) > 0.04, phase != .idle {
			holdTask?.cancel()
			dragSuppressed = true
			if phase == .tracking { phase = .rejected }
		}
		if scale > 1.18, !immersive || !pureView {
			pinchLatched = true
			return immersive ? .enterPureView : .enterImmersive
		}
		if scale < 0.84, immersive {
			pinchLatched = true
			return pureView ? .exitPureView : .collapse
		}
		return nil
	}

	func endPinch() { pinchLatched = false }
}

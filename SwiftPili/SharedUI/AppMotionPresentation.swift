import Observation
import SwiftUI
import UIKit

@MainActor @Observable
private final class AppMotionSystemPreferences: NSObject {
	static let shared = AppMotionSystemPreferences()
	private(set) var prefersCrossFade = UIAccessibility.prefersCrossFadeTransitions

	private override init() {
		super.init()
		let center = NotificationCenter.default
		for notification in [UIAccessibility.prefersCrossFadeTransitionsStatusDidChange,
							 UIAccessibility.reduceMotionStatusDidChangeNotification,
							 UIApplication.didBecomeActiveNotification] {
			center.addObserver(self, selector: #selector(refresh), name: notification, object: nil)
		}
	}

	@objc private func refresh() {
		prefersCrossFade = UIAccessibility.prefersCrossFadeTransitions
	}
}

@MainActor
final class AppMotionPressureState {
	static let shared = AppMotionPressureState()

	struct PulseSpec {
		weak var view: UIView?
		let key: String
		let from: Float
		let to: Float
		let duration: CFTimeInterval
		let fallbackAlpha: CGFloat?
	}

	private(set) var permitsOptionalEffects: Bool
	private(set) var hasSustainedRenderingPressure = false
	private(set) var isInBackground = false
	private var systemPermits: Bool
	private var systemRecoveryEarliest: ContinuousClock.Instant?
	private var recentStallTimestamps: [TimeInterval] = []
	private var renderingRecoveryTask: Task<Void, Never>?
	private var recoveryTask: Task<Void, Never>?
	private var activePulses: [PulseSpec] = []
	private let recoveryDelay: Duration

	init(recoveryDelay: Duration = .seconds(8), observeSystem: Bool = true) {
		self.recoveryDelay = recoveryDelay
		let info = ProcessInfo.processInfo
		let allowed = Self.allows(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
		systemPermits = allowed
		permitsOptionalEffects = allowed
		guard observeSystem else { return }
		let center = NotificationCenter.default
		for name in [Notification.Name.NSProcessInfoPowerStateDidChange,
					 ProcessInfo.thermalStateDidChangeNotification,
					 UIAccessibility.reduceMotionStatusDidChangeNotification] {
			center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.refreshFromSystem() }
			}
		}
		center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.setBackgrounded(true) }
		}
		center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.setBackgrounded(false) }
		}
	}

	static func allows(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
		!lowPower && thermal != .serious && thermal != .critical
	}

	func setBackgrounded(_ backgrounded: Bool) {
		guard isInBackground != backgrounded else { return }
		isInBackground = backgrounded
		syncPulses()
	}

	func update(lowPower: Bool, thermal: ProcessInfo.ThermalState) {
		let next = Self.allows(lowPower: lowPower, thermal: thermal)
		let recovered = !systemPermits && next
		systemPermits = next
		if !next {
			systemRecoveryEarliest = nil
		} else if recovered {
			systemRecoveryEarliest = ContinuousClock.now + recoveryDelay
		}
		reconcilePressure()
	}

	/// Event-driven bounded stall window (no polling loop): 3+ stalls (> 2x frame interval)
	/// within 2 seconds engage sustained rendering pressure and recover with hysteresis.
	func recordFrameDuration(_ duration: CFTimeInterval, expectedInterval: CFTimeInterval = 1.0 / 60.0,
							 now: TimeInterval = CACurrentMediaTime()) {
		guard duration > expectedInterval * 2.0 else { return }
		recentStallTimestamps.append(now)
		recentStallTimestamps.removeAll { now - $0 > 2.0 }
		guard recentStallTimestamps.count >= 3 else { return }
		hasSustainedRenderingPressure = true
		renderingRecoveryTask?.cancel()
		let delay = recoveryDelay
		renderingRecoveryTask = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: delay) } catch { return }
			guard let self, !Task.isCancelled else { return }
			self.renderingRecoveryTask = nil
			self.recentStallTimestamps.removeAll(keepingCapacity: true)
			self.hasSustainedRenderingPressure = false
			let systemClear = self.systemRecoveryEarliest.map { ContinuousClock.now >= $0 } ?? true
			if self.systemPermits && systemClear && self.recoveryTask == nil {
				self.systemRecoveryEarliest = nil
				self.permitsOptionalEffects = true
				self.syncPulses()
			} else {
				self.reconcilePressure()
			}
		}
		reconcilePressure()
	}

	private func reconcilePressure() {
		let allowed = systemPermits && !hasSustainedRenderingPressure
		if !allowed {
			recoveryTask?.cancel()
			recoveryTask = nil
			if permitsOptionalEffects {
				permitsOptionalEffects = false
				syncPulses()
			}
			return
		}
		guard !permitsOptionalEffects, recoveryTask == nil else {
			if permitsOptionalEffects { syncPulses() }
			return
		}
		let remaining = systemRecoveryEarliest.map { $0 - ContinuousClock.now } ?? recoveryDelay
		if remaining <= .zero {
			systemRecoveryEarliest = nil
			permitsOptionalEffects = true
			syncPulses()
			return
		}
		recoveryTask = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: remaining) } catch { return }
			guard let self, !Task.isCancelled else { return }
			self.recoveryTask = nil
			guard self.systemPermits && !self.hasSustainedRenderingPressure else { return }
			self.systemRecoveryEarliest = nil
			self.permitsOptionalEffects = true
			self.syncPulses()
		}
	}

	func refreshFromSystem() {
		let info = ProcessInfo.processInfo
		update(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
	}

	func attachPulse(to view: UIView, key: String, from: Float, to: Float,
					 duration: CFTimeInterval, fallbackAlpha: CGFloat? = nil) {
		activePulses.removeAll { $0.view == nil || ($0.view === view && $0.key == key) }
		let spec = PulseSpec(view: view, key: key, from: from, to: to,
							 duration: duration, fallbackAlpha: fallbackAlpha)
		activePulses.append(spec)
		apply(spec)
	}

	func detachPulse(from view: UIView, key: String, resetAlpha: CGFloat? = nil) {
		activePulses.removeAll { $0.view == nil || ($0.view === view && $0.key == key) }
		view.layer.removeAnimation(forKey: key)
		if let resetAlpha { view.alpha = resetAlpha }
	}

	private func syncPulses() {
		activePulses.removeAll { $0.view == nil }
		for spec in activePulses { apply(spec) }
	}

	private func apply(_ spec: PulseSpec) {
		guard let view = spec.view else { return }
		guard !UIAccessibility.isReduceMotionEnabled, permitsOptionalEffects,
			  !isInBackground, !view.isHidden, view.window != nil else {
			view.layer.removeAnimation(forKey: spec.key)
			if let fallbackAlpha = spec.fallbackAlpha { view.alpha = fallbackAlpha }
			return
		}
		if spec.fallbackAlpha != nil { view.alpha = 1.0 }
		guard view.layer.animation(forKey: spec.key) == nil else { return }
		let anim = CABasicAnimation(keyPath: "opacity")
		anim.fromValue = spec.from
		anim.toValue = spec.to
		anim.duration = spec.duration
		anim.autoreverses = true
		anim.repeatCount = .infinity
		anim.isRemovedOnCompletion = false
		anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
		view.layer.add(anim, forKey: spec.key)
	}
}

struct AppMotionPreferences {
	@MainActor static var permitsOptionalEffects: Bool {
		AppMotionPressureState.shared.permitsOptionalEffects
	}

	let reduceMotion: Bool
	let prefersCrossFade: Bool

	var reducesGeometry: Bool {
		!AppMotionPolicy.usesGeometry(for: .control, reduceMotion: reduceMotion,
									  prefersCrossFade: prefersCrossFade)
	}

	func animation(normal: Animation) -> Animation? {
		reducesGeometry ? nil : normal
	}

	@MainActor func settle(normal: Animation, changes: () -> Void, completion: @escaping () -> Void) {
		if reducesGeometry {
			withAnimation(nil, changes)
			completion()
		} else {
			withAnimation(normal, completionCriteria: .logicallyComplete, changes, completion: completion)
		}
	}

	func transition(normal: AnyTransition) -> AnyTransition {
		reducesGeometry ? .opacity : normal
	}

	func feedbackAnimation(normal: Animation) -> Animation {
		reducesGeometry ? .easeInOut(duration: AppMotionPolicy.duration(
			for: .control, reduceMotion: reduceMotion, prefersCrossFade: prefersCrossFade
		)) : normal
	}

	@MainActor static var current: Self {
		.init(reduceMotion: UIAccessibility.isReduceMotionEnabled,
			  prefersCrossFade: UIAccessibility.prefersCrossFadeTransitions)
	}
}

@propertyWrapper
struct AppMotion: DynamicProperty {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	@MainActor var wrappedValue: AppMotionPreferences {
		.init(reduceMotion: reduceMotion,
			  prefersCrossFade: AppMotionSystemPreferences.shared.prefersCrossFade)
	}
}

enum AppTransitionMotion {
	struct ContentEntrance: Sendable {
		let initialOpacity: Double
		let initialScale: CGFloat
		let verticalOffset: CGFloat
	}

	static let localContentEntrance = ContentEntrance(
		initialOpacity: 0.84,
		initialScale: 1.0,
		verticalOffset: 6
	)

	static let contentDuration: TimeInterval = 0.22
	static var contentSpring: Spring {
		.smooth(duration: contentDuration, extraBounce: 0)
	}

	static let detailInsertionOpacity = 0.70
	static let detailInsertionScale: CGFloat = 0.985
	static let detailInsertionOffset: CGFloat = 72
	static let detailRemovalScale: CGFloat = 0.995
	static let detailRemovalOffset: CGFloat = 30

	static var detailTransition: AnyTransition {
		.asymmetric(
			insertion: .modifier(
				active: DetailTransitionModifier(
					opacity: detailInsertionOpacity,
					scale: detailInsertionScale,
					trailingOffset: detailInsertionOffset
				),
				identity: DetailTransitionModifier(opacity: 1, scale: 1, trailingOffset: 0)
			),
			removal: .modifier(
				active: DetailTransitionModifier(
					opacity: 0,
					scale: detailRemovalScale,
					trailingOffset: detailRemovalOffset
				),
				identity: DetailTransitionModifier(opacity: 1, scale: 1, trailingOffset: 0)
			)
		)
	}

	static var detailEntryAnimation: Animation {
		.spring(duration: 0.46, bounce: 0.10)
	}

	static var detailExitAnimation: Animation {
		.smooth(duration: 0.28, extraBounce: 0)
	}
}

private struct DetailTransitionModifier: ViewModifier {
	let opacity: Double
	let scale: CGFloat
	let trailingOffset: CGFloat
	@Environment(\.layoutDirection) private var layoutDirection

	func body(content: Content) -> some View {
		let horizontalOffset = layoutDirection == .leftToRight ? trailingOffset : -trailingOffset
		content
			.opacity(opacity)
			.scaleEffect(scale, anchor: .trailing)
			.offset(x: horizontalOffset)
	}
}

private struct ContentSwitchMotionModifier<Trigger: Equatable & Sendable>: ViewModifier {
	let trigger: Trigger
	@AppMotion private var motion

	func body(content: Content) -> some View {
		let animation = motion.feedbackAnimation(
			normal: .easeOut(duration: AppTransitionMotion.contentDuration)
		)
		content
			.animation(animation, value: trigger)
	}
}

extension View {
	func appContentSwitchMotion<Trigger: Equatable & Sendable>(trigger: Trigger) -> some View {
		modifier(ContentSwitchMotionModifier(trigger: trigger))
	}
}

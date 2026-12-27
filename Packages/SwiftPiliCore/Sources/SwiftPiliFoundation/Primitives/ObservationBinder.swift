import Foundation
import Observation

/// Strict `derive -> diff -> apply` boundary for UIKit hosts of `@Observable` models.
/// `derive` runs inside `withObservationTracking` and only reads state; `apply` runs outside it.
/// Mutations in one turn coalesce into one refresh, unchanged snapshots skip `apply`,
/// and `suspend()` / `resume()` pause observation while offscreen and reconcile on resume.
@MainActor
public final class ObservationBinder<Snapshot> {
	private var generation: UInt64 = 0
	private var refreshScheduled = false
	public private(set) var isSuspended = false
	public private(set) var isActive = false
	private var lastSnapshot: Snapshot?
	private var derive: (() -> Snapshot)?
	private var apply: ((Snapshot, Snapshot?) -> Void)?
	private var isEqual: ((Snapshot, Snapshot) -> Bool)?

	public var isObserving: Bool { isActive && !isSuspended }

	public init() {}

	public func start(
		derive: @escaping () -> Snapshot,
		apply: @escaping (Snapshot, Snapshot?) -> Void
	) where Snapshot: Equatable {
		start(derive: derive, equals: { $0 == $1 }, apply: apply)
	}

	public func start(
		initiallySuspended: Bool = false,
		derive: @escaping () -> Snapshot,
		equals: ((Snapshot, Snapshot) -> Bool)? = nil,
		apply: @escaping (Snapshot, Snapshot?) -> Void
	) {
		self.derive = derive
		self.apply = apply
		self.isEqual = equals
		isActive = true
		lastSnapshot = nil
		if initiallySuspended {
			suspend()
		} else {
			isSuspended = false
			refreshNow(forceApply: true)
		}
	}

	public func invalidate(forceApply: Bool = false) {
		guard isActive, !isSuspended else { return }
		refreshNow(forceApply: forceApply)
	}

	public func suspend() {
		guard !isSuspended else { return }
		isSuspended = true
		generation &+= 1
		refreshScheduled = false
	}

	public func resume(forceApply: Bool = false) {
		guard isSuspended else { return }
		isSuspended = false
		guard isActive else { return }
		refreshNow(forceApply: forceApply)
	}

	public func stop() {
		isActive = false
		isSuspended = false
		generation &+= 1
		refreshScheduled = false
		lastSnapshot = nil
		derive = nil
		apply = nil
		isEqual = nil
	}

	private func scheduleRefresh() {
		guard isActive, !isSuspended, !refreshScheduled else { return }
		refreshScheduled = true
		let token = generation
		Task { @MainActor [weak self] in
			guard let self, self.isActive, !self.isSuspended, self.generation == token else { return }
			self.refreshScheduled = false
			self.refreshNow(forceApply: false)
		}
	}

	private func refreshNow(forceApply: Bool) {
		guard isActive, !isSuspended, let derive, let apply else { return }
		generation &+= 1
		let token = generation
		refreshScheduled = false
		let next = withObservationTracking {
			derive()
		} onChange: { [weak self] in
			Task { @MainActor [weak self] in
				guard let self, self.generation == token else { return }
				self.scheduleRefresh()
			}
		}
		let previous = lastSnapshot
		if !forceApply, let previous, let isEqual, isEqual(previous, next) {
			return
		}
		lastSnapshot = next
		apply(next, previous)
	}
}

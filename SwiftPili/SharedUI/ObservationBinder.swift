import Foundation
import Observation

/// Strict `derive -> diff -> apply` boundary for UIKit hosts of `@Observable` models.
/// `derive` runs inside `withObservationTracking` and only reads state; `apply` runs outside it.
/// Mutations in one turn coalesce into one refresh, unchanged snapshots skip `apply`,
/// and `suspend()` / `resume()` pause observation while offscreen and reconcile on resume.
@MainActor
final class ObservationBinder<Snapshot> {
	private var generation: UInt64 = 0
	private var refreshScheduled = false
	// A visible page can keep its first frame stable during navigation. Only a
	// reported change needs a new snapshot when the transition finishes.
	var defersChanges = false {
		didSet {
			if oldValue && !defersChanges && refreshScheduled {
				refreshScheduled = false
				scheduleRefresh()
			}
		}
	}
	private(set) var isSuspended = false
	private(set) var isActive = false
	private var lastSnapshot: Snapshot?
	private var derive: (() -> Snapshot)?
	private var apply: ((Snapshot, Snapshot?) -> Void)?
	private var isEqual: ((Snapshot, Snapshot) -> Bool)?

	var isObserving: Bool { isActive && !isSuspended }

	init() {}

	func start(
		derive: @escaping () -> Snapshot,
		apply: @escaping (Snapshot, Snapshot?) -> Void
	) where Snapshot: Equatable {
		start(derive: derive, equals: { $0 == $1 }, apply: apply)
	}

	func start(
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

	func invalidate(forceApply: Bool = false) {
		guard isActive, !isSuspended else { return }
		refreshNow(forceApply: forceApply)
	}

	func suspend() {
		guard !isSuspended else { return }
		isSuspended = true
		generation &+= 1
		refreshScheduled = false
	}

	func resume(forceApply: Bool = false) {
		guard isSuspended else { return }
		isSuspended = false
		guard isActive else { return }
		refreshNow(forceApply: forceApply)
	}

	func stop() {
		isActive = false
		isSuspended = false
		generation &+= 1
		refreshScheduled = false
		defersChanges = false
		lastSnapshot = nil
		derive = nil
		apply = nil
		isEqual = nil
	}

	private func scheduleRefresh() {
		guard isActive, !isSuspended, !refreshScheduled else { return }
		refreshScheduled = true
		guard !defersChanges else { return }
		let token = generation
		Task { @MainActor [weak self] in
			guard let self, self.isActive, !self.isSuspended, !self.defersChanges, self.generation == token else { return }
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

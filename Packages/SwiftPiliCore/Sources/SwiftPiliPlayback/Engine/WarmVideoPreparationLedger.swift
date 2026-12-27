import Foundation

public struct WarmVideoPreparationLedger {
	public struct Admission {
		public let runID: UInt64
		public let token: DemandVideoSuspendToken
		public let sessionGeneration: UInt64
		public let engineGeneration: Int
		public let ownerGeneration: UInt64
		public let target: TimeInterval
	}

	public struct Attempt: Equatable {
		public let id: UInt64
		public let runID: UInt64
		public let token: DemandVideoSuspendToken
		public let sessionGeneration: UInt64
		public let engineGeneration: Int
		public let ownerGeneration: UInt64
		public let target: TimeInterval
	}

	public struct Observation {
		public let attempt: Attempt
		public let decoderIdentity: ObjectIdentifier
		public let frontierPTS: TimeInterval
		public let id: UInt64
		public let observedAt: ContinuousClock.Instant
		public let floor: TimeInterval?

		public var debt: TimeInterval? {
			guard let floor else { return nil }
			let debt = floor - frontierPTS
			return debt.isFinite ? max(0, debt) : nil
		}
	}

	private struct Progress {
		var observation: Observation
		var consumedObservationID: UInt64
	}

	private var nextAttemptID: UInt64 = 0
	public private(set) var currentAttempt: Attempt?
	private var progress: Progress?

	public var observation: Observation? { progress?.observation }

	public mutating func beginAttempt(_ admission: Admission) -> Attempt {
		nextAttemptID &+= 1
		if nextAttemptID == 0 {
			nextAttemptID = 1
		}
		let attempt = Attempt(
			id: nextAttemptID,
			runID: admission.runID,
			token: admission.token,
			sessionGeneration: admission.sessionGeneration,
			engineGeneration: admission.engineGeneration,
			ownerGeneration: admission.ownerGeneration,
			target: admission.target
		)
		currentAttempt = attempt
		clearProgress()
		return attempt
	}

	public mutating func retireAttempt() {
		currentAttempt = nil
		clearProgress()
	}

	public mutating func clearProgress() {
		progress = nil
	}

	public mutating func observe(
		frontier: TimeInterval,
		attempt: Attempt,
		decoderIdentity: ObjectIdentifier,
		floor: TimeInterval?,
		observedAt: ContinuousClock.Instant
	) {
		guard var progress,
			  progress.observation.attempt == attempt,
			  progress.observation.decoderIdentity == decoderIdentity else {
			self.progress = Progress(
				observation: Observation(
					attempt: attempt, decoderIdentity: decoderIdentity,
					frontierPTS: frontier, id: 1, observedAt: observedAt, floor: floor
				),
				consumedObservationID: 0
			)
			return
		}
		guard frontier > progress.observation.frontierPTS else { return }
		let next = progress.observation.id.addingReportingOverflow(1)
		guard !next.overflow else { return }
		progress.observation = Observation(
			attempt: attempt, decoderIdentity: decoderIdentity,
			frontierPTS: frontier, id: next.partialValue, observedAt: observedAt, floor: floor
		)
		self.progress = progress
	}

	public mutating func consume(attempt: Attempt, decoderIdentity: ObjectIdentifier) -> Bool {
		guard var progress,
			  progress.observation.attempt == attempt,
			  progress.observation.decoderIdentity == decoderIdentity,
			  progress.observation.id > progress.consumedObservationID else { return false }
		progress.consumedObservationID = progress.observation.id
		self.progress = progress
		return true
	}
}

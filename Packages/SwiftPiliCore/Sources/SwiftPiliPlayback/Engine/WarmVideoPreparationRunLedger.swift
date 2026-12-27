import Foundation

public struct WarmVideoPreparationRunLedger: Sendable {
	public struct Run: Equatable, Sendable {
		public let id: UInt64
		public let token: DemandVideoSuspendToken
		public let sessionGeneration: UInt64
		public let engineGeneration: Int
		public let ownerGeneration: UInt64
		public let startedAt: ContinuousClock.Instant

		public init(
			id: UInt64,
			token: DemandVideoSuspendToken,
			sessionGeneration: UInt64,
			engineGeneration: Int,
			ownerGeneration: UInt64,
			startedAt: ContinuousClock.Instant
		) {
			self.id = id
			self.token = token
			self.sessionGeneration = sessionGeneration
			self.engineGeneration = engineGeneration
			self.ownerGeneration = ownerGeneration
			self.startedAt = startedAt
		}
	}

	public struct Orphan: Equatable, Sendable {
		public let runID: UInt64
		public let engineGeneration: Int
		public let failure: DemandPresentationFailure

		public init(runID: UInt64, engineGeneration: Int, failure: DemandPresentationFailure) {
			self.runID = runID
			self.engineGeneration = engineGeneration
			self.failure = failure
		}
	}

	public init() {}

	private var nextRunID: UInt64 = 0
	public private(set) var currentRun: Run?
	public private(set) var orphan: Orphan?
	private var pendingInterruptRunID: UInt64?
	private var interruptRequestedRunID: UInt64?
	private var primaryReturnedRunID: UInt64?
	private var interruptReturnedRunID: UInt64?

	public var hasPendingInterrupt: Bool { pendingInterruptRunID != nil }

	public mutating func allocateRunID() -> UInt64 {
		nextRunID &+= 1
		if nextRunID == 0 { nextRunID = 1 }
		return nextRunID
	}

	public mutating func activate(_ run: Run) {
		currentRun = run
	}

	public mutating func clearCurrentRun() {
		currentRun = nil
	}

	public mutating func recordPrimaryReturn(runID: UInt64) {
		primaryReturnedRunID = runID
	}

	public mutating func parkTimedOutRun(_ run: Run) {
		orphan = Orphan(
			runID: run.id, engineGeneration: run.engineGeneration,
			failure: .warmPreparationTimedOut
		)
		primaryReturnedRunID = nil
		interruptReturnedRunID = nil
	}

	public mutating func parkRetiredRun(_ run: Run) {
		let sameOrphan = orphan?.runID == run.id
		orphan = Orphan(
			runID: run.id, engineGeneration: run.engineGeneration, failure: .retired
		)
		primaryReturnedRunID = nil
		if !sameOrphan {
			interruptReturnedRunID = nil
			interruptRequestedRunID = nil
		}
	}

	public mutating func beginInterrupt(for run: Run) -> Bool {
		guard pendingInterruptRunID == nil,
			  interruptRequestedRunID != run.id,
			  interruptReturnedRunID != run.id else { return false }
		if let orphan, orphan.runID != run.id { return false }
		interruptRequestedRunID = run.id
		pendingInterruptRunID = run.id
		return true
	}

	public mutating func recordInterruptReturn(runID: UInt64) {
		pendingInterruptRunID = nil
		interruptReturnedRunID = runID
	}

	public mutating func clearReturnedOrphan(runID: UInt64) -> Bool {
		guard orphan?.runID == runID,
			  pendingInterruptRunID == nil,
			  primaryReturnedRunID == runID,
			  interruptReturnedRunID == runID else { return false }
		orphan = nil
		primaryReturnedRunID = nil
		interruptReturnedRunID = nil
		interruptRequestedRunID = nil
		return true
	}
}

import Foundation

public struct AudioFeederAdmission: Sendable, Equatable {
	public enum StandDown: Sendable, Equatable {
		case quiesced
		case mustJoin
	}

	public struct Pass: Sendable, Equatable {
		public let slot: Int
		public let contentGeneration: UInt64
		public let targetFrames: Int
	}

	public enum WriteRefusal: Sendable, Equatable {
		case staleContentGeneration
		case standDownInProgress
		case retired
		case slotChanged
	}

	public private(set) var isAdmitted = false
	public private(set) var isRetired = false
	public private(set) var isPassInFlight = false
	public private(set) var admittedSlot = 0
	public private(set) var targetFrames = 0
	public private(set) var contentGeneration: UInt64 = 0
	public private(set) var completedPassCount = 0

	public static let slotCount = 4

	// MARK: - MainActor side

	@discardableResult
	public mutating func admit(slot: Int, targetFrames: Int) -> Bool {
		guard !isRetired, (0..<Self.slotCount).contains(slot) else { return false }
		isAdmitted = true
		admittedSlot = slot
		self.targetFrames = max(0, targetFrames)
		return true
	}

	public mutating func standDown() -> StandDown {
		isAdmitted = false
		return isPassInFlight ? .mustJoin : .quiesced
	}

	public mutating func setTargetFrames(_ frames: Int) {
		targetFrames = max(0, frames)
	}

	public mutating func invalidateContent() {
		contentGeneration &+= 1
	}

	public mutating func retire() -> StandDown {
		isAdmitted = false
		isRetired = true
		return isPassInFlight ? .mustJoin : .quiesced
	}

	// MARK: - Feeder side

	public mutating func beginPass() -> Pass? {
		guard isAdmitted, !isRetired, !isPassInFlight, targetFrames > 0 else { return nil }
		isPassInFlight = true
		return Pass(
			slot: admittedSlot,
			contentGeneration: contentGeneration,
			targetFrames: targetFrames
		)
	}

	public func writeVerdict(for pass: Pass) -> WriteRefusal? {
		if isRetired { return .retired }
		if pass.contentGeneration != contentGeneration { return .staleContentGeneration }
		if !isAdmitted { return .standDownInProgress }
		if pass.slot != admittedSlot { return .slotChanged }
		return nil
	}

	public mutating func endPass() {
		guard isPassInFlight else { return }
		isPassInFlight = false
		completedPassCount &+= 1
	}
}

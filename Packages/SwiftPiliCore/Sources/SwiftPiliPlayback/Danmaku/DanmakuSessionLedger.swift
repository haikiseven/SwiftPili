import Foundation

public struct DanmakuSessionIdentity: Equatable, Sendable {
	public let oid: Int
	public let owner: String

	public init(oid: Int, owner: String) {
		self.oid = oid
		self.owner = owner
	}
}

public struct DanmakuSessionLedger: Equatable, Sendable {
	public enum Admission: Equatable, Sendable {
		case continuing
		case resumed
		case fresh
	}

	public enum Eviction: Equatable, Sendable, CustomStringConvertible {
		case memoryPressure
		case expired

		public var description: String {
			switch self {
			case .memoryPressure: "memory pressure"
			case .expired: "ttl expired"
			}
		}
	}

	public static let retentionTTL: TimeInterval = 90

	public private(set) var retained: DanmakuSessionIdentity?
	public private(set) var isLive = false
	public private(set) var suspendedAt: TimeInterval?

	public init() {}

	public var live: DanmakuSessionIdentity? { isLive ? retained : nil }

	public func liveSession(for currentOID: Int?) -> DanmakuSessionIdentity? {
		guard let live, live.oid == currentOID else { return nil }
		return live
	}

	public mutating func admit(_ incoming: DanmakuSessionIdentity, at now: TimeInterval) -> Admission {
		let expired = !isLive && isPastTTL(at: now)
		defer {
			retained = incoming
			isLive = true
			suspendedAt = nil
		}
		guard retained == incoming, !expired else { return .fresh }
		return isLive ? .continuing : .resumed
	}

	public mutating func suspend(at now: TimeInterval) {
		if isLive, retained != nil { suspendedAt = now }
		isLive = false
	}

	public mutating func release() {
		retained = nil
		isLive = false
		suspendedAt = nil
	}

	public mutating func evictRetained(_ reason: Eviction, at now: TimeInterval) -> DanmakuSessionIdentity? {
		guard !isLive, let dropped = retained else { return nil }
		if reason == .expired, !isPastTTL(at: now) { return nil }
		release()
		return dropped
	}

	private func isPastTTL(at now: TimeInterval) -> Bool {
		suspendedAt.map { now - $0 >= Self.retentionTTL } ?? false
	}
}

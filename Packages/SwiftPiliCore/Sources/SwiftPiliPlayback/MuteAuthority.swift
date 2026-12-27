import Foundation

public struct MuteAuthority: Equatable, Sendable {
	public enum Reason: String, CaseIterable, Sendable {
		case sponsorSegment
		case seekTravel
		case userMute
	}

	public private(set) var reasons: Set<Reason> = []

	public var isMuted: Bool { !reasons.isEmpty }

	public func holds(_ reason: Reason) -> Bool { reasons.contains(reason) }

	public mutating func set(_ reason: Reason, active: Bool) -> Bool? {
		let before = isMuted
		if active {
			reasons.insert(reason)
		} else {
			reasons.remove(reason)
		}
		return isMuted == before ? nil : isMuted
	}

	public mutating func releaseAll() -> Bool? {
		let before = isMuted
		reasons.removeAll()
		return isMuted == before ? nil : isMuted
	}

	public var reasonsDescription: String {
		reasons.isEmpty
			? "none"
			: Reason.allCases.filter(reasons.contains).map(\.rawValue).joined(separator: "+")
	}
}

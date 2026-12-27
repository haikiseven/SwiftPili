import Foundation

public struct PlayerOwnerLease: Equatable, Sendable {
	public let owner: String
	public let generation: UInt64

	public init(owner: String, generation: UInt64) {
		self.owner = owner
		self.generation = generation
	}

	public func matches(currentOwner: String, currentGeneration: UInt64) -> Bool {
		owner == currentOwner && generation == currentGeneration
	}
}

public enum PlayerSurfaceRole: String, Equatable, Sendable {
	case inline
	case fullscreen
	case miniPlayer
}

public struct PlayerSurfaceLease: Equatable, Sendable {
	public let ownerLease: PlayerOwnerLease
	public let token: UInt64
	public let role: PlayerSurfaceRole

	public init(ownerLease: PlayerOwnerLease, token: UInt64, role: PlayerSurfaceRole) {
		self.ownerLease = ownerLease
		self.token = token
		self.role = role
	}

	public func matches(_ other: PlayerSurfaceLease) -> Bool {
		self == other
	}
}

public struct PlayerSurfaceAuthority: Equatable, Sendable {
	public private(set) var active: PlayerSurfaceLease?
	private var nextToken: UInt64 = 0

	public init() {}

	public mutating func claim(
		ownerLease: PlayerOwnerLease,
		role: PlayerSurfaceRole
	) -> PlayerSurfaceLease? {
		if let active {
			guard active.ownerLease == ownerLease, active.role == role else {
				return nil
			}
			return active
		}
		nextToken &+= 1
		let lease = PlayerSurfaceLease(
			ownerLease: ownerLease,
			token: nextToken,
			role: role
		)
		active = lease
		return lease
	}

	public mutating func handoff(
		ownerLease: PlayerOwnerLease,
		to role: PlayerSurfaceRole
	) -> PlayerSurfaceLease? {
		guard let active,
			  active.ownerLease == ownerLease
		else { return nil }
		guard active.role != role else { return active }
		nextToken &+= 1
		let lease = PlayerSurfaceLease(
			ownerLease: ownerLease,
			token: nextToken,
			role: role
		)
		self.active = lease
		return lease
	}

	@discardableResult
	public mutating func release(_ lease: PlayerSurfaceLease) -> Bool {
		guard active == lease else { return false }
		active = nil
		return true
	}

	@discardableResult
	public mutating func invalidate(ownerLease: PlayerOwnerLease? = nil) -> Bool {
		guard let active,
			  ownerLease == nil || active.ownerLease == ownerLease
		else { return false }
		self.active = nil
		return true
	}

	public mutating func rekeyOrInvalidate(
		from outgoing: PlayerOwnerLease,
		to incoming: PlayerOwnerLease,
		hasAttachment: Bool
	) -> PlayerSurfaceLease? {
		guard let active, active.ownerLease == outgoing, hasAttachment else {
			self.active = nil
			return nil
		}
		nextToken &+= 1
		let upgraded = PlayerSurfaceLease(
			ownerLease: incoming,
			token: nextToken,
			role: active.role
		)
		self.active = upgraded
		return upgraded
	}
}

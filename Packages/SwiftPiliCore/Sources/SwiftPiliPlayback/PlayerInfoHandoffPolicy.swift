import Foundation

public struct PlayerInfoHandoffToken: Hashable, Sendable {
	public let requestID: UInt64
	public let aid: Int
	public let cid: Int
	public let owner: String
	public let ownerLeaseGeneration: UInt64

	public init(
		requestID: UInt64,
		aid: Int,
		cid: Int,
		owner: String,
		ownerLeaseGeneration: UInt64
	) {
		self.requestID = requestID
		self.aid = aid
		self.cid = cid
		self.owner = owner
		self.ownerLeaseGeneration = ownerLeaseGeneration
	}
}

public struct PlayerInfoHandoffPolicy: Sendable {
	public private(set) var nextRequestID: UInt64 = 0
	public private(set) var activeToken: PlayerInfoHandoffToken?

	public init() {}

	public mutating func issue(
		aid: Int,
		cid: Int,
		owner: String,
		ownerLeaseGeneration: UInt64
	) -> PlayerInfoHandoffToken? {
		guard !owner.isEmpty, ownerLeaseGeneration > 0 else { return nil }
		nextRequestID &+= 1
		let token = PlayerInfoHandoffToken(
			requestID: nextRequestID,
			aid: aid,
			cid: cid,
			owner: owner,
			ownerLeaseGeneration: ownerLeaseGeneration
		)
		activeToken = token
		return token
	}

	public mutating func consume(
		_ token: PlayerInfoHandoffToken,
		aid: Int,
		cid: Int,
		currentOwner: String,
		currentOwnerLeaseGeneration: UInt64,
		isScreenLoad: Bool
	) -> Bool {
		guard isScreenLoad,
			  token == activeToken,
			  token.aid == aid,
			  token.cid == cid,
			  token.owner == currentOwner,
			  token.ownerLeaseGeneration == currentOwnerLeaseGeneration
		else { return false }
		activeToken = nil
		return true
	}

	public mutating func invalidate() {
		activeToken = nil
	}
}

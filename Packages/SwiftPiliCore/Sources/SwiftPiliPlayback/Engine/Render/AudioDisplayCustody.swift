import Foundation

public struct AudioSupplyPull: Sendable {
	public let frames: Int
}

public struct AudioRendererPull: Sendable {
	public let frames: Int
	public let contentSeconds: TimeInterval
}

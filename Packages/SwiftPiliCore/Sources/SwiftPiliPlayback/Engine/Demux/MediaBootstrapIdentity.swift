public struct MediaBootstrapIdentity: Hashable, Sendable {
	public let asset: String
	public let track: MediaTrackKind
	public let representation: String

	public static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.track == rhs.track && lhs.asset.utf8.elementsEqual(rhs.asset.utf8) &&
			lhs.representation.utf8.elementsEqual(rhs.representation.utf8)
	}

	public func hash(into hasher: inout Hasher) {
		hasher.combine(track)
		hasher.combine(asset.utf8.count)
		for byte in asset.utf8 { hasher.combine(byte) }
		hasher.combine(representation.utf8.count)
		for byte in representation.utf8 { hasher.combine(byte) }
	}
}

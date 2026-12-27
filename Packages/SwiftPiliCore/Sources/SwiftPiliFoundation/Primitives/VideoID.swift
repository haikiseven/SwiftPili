import Foundation

public enum VideoID: Hashable, Sendable {
	case aid(Int)
	case bvid(String)

	public var queryParam: String {
		switch self {
		case .aid(let id): "aid=\(id)"
		case .bvid(let id): "bvid=\(id)"
		}
	}
}

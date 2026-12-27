import Foundation

public enum LiveCoverContext: Equatable, Sendable {
	case gridCard
	case roomPoster
}

public enum LiveCoverPolicy {
	public struct Candidates: Equatable, Sendable {
		public var keyframe: String?
		public var userCover: String?
		public var cover: String?
		public var coverFromUser: String?
		public var systemCover: String?
		public var face: String?

		public init(
			keyframe: String? = nil,
			userCover: String? = nil,
			cover: String? = nil,
			coverFromUser: String? = nil,
			systemCover: String? = nil,
			face: String? = nil
		) {
			self.keyframe = keyframe
			self.userCover = userCover
			self.cover = cover
			self.coverFromUser = coverFromUser
			self.systemCover = systemCover
			self.face = face
		}
	}

	public enum Source: String, Equatable, Sendable {
		case keyframe
		case userCover
		case cover
		case coverFromUser
		case systemCover
		case face
		case none
	}

	public struct Selection: Equatable, Sendable {
		public let url: String?
		public let source: Source

		public init(url: String?, source: Source) {
			self.url = url
			self.source = source
		}
	}

	public static func select(
		context: LiveCoverContext,
		liveStatus: Int?,
		candidates: Candidates
	) -> Selection {
		let isLive = LiveRoomStatusPolicy.state(liveStatus: liveStatus) == .live
		let keyframe = isLive ? nonEmpty(candidates.keyframe) : nil
		let systemCover = isLive ? nonEmpty(candidates.systemCover) : nil

		let ordered: [(Source, String?)]
		switch context {
		case .roomPoster:
			ordered = [
				(.keyframe, keyframe),
				(.userCover, nonEmpty(candidates.userCover)),
				(.cover, nonEmpty(candidates.cover)),
				(.coverFromUser, nonEmpty(candidates.coverFromUser)),
				(.systemCover, systemCover),
				(.face, nonEmpty(candidates.face)),
			]
		case .gridCard:
			ordered = [
				(.cover, nonEmpty(candidates.cover)),
				(.userCover, nonEmpty(candidates.userCover)),
				(.coverFromUser, nonEmpty(candidates.coverFromUser)),
				(.systemCover, systemCover),
				(.keyframe, keyframe),
				(.face, nonEmpty(candidates.face)),
			]
		}

		for (source, value) in ordered {
			if let value { return Selection(url: value, source: source) }
		}
		return Selection(url: nil, source: .none)
	}

	private static func nonEmpty(_ value: String?) -> String? {
		guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			return nil
		}
		return value
	}
}

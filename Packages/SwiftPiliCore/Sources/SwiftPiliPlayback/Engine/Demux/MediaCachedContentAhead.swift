import Foundation

public struct MediaCachedContentAhead: Equatable, Sendable {
	public let video: MediaCachedTrackContentAhead
	public let audio: MediaCachedTrackContentAhead

	public init(video: MediaCachedTrackContentAhead, audio: MediaCachedTrackContentAhead) {
		self.video = video
		self.audio = audio
	}

	public static let empty = MediaCachedContentAhead(video: .empty, audio: .empty)
}

public struct MediaCachedTrackContentAhead: Equatable, Sendable {
	private let measuredSeconds: TimeInterval
	private let validity: MediaByteRangeStore.ResidentValidity?

	public static let empty = MediaCachedTrackContentAhead(seconds: 0, validity: nil)

	public init(seconds: TimeInterval, validity: MediaByteRangeStore.ResidentValidity?) {
		measuredSeconds = seconds.isFinite && validity != nil ? max(0, seconds) : 0
		self.validity = measuredSeconds > 0 ? validity : nil
	}

	public var seconds: TimeInterval {
		validity?.isValid == true ? measuredSeconds : 0
	}

	public static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.measuredSeconds == rhs.measuredSeconds && lhs.validity === rhs.validity
	}
}

extension MediaDemuxing {
	public func cachedContentAhead() async -> MediaCachedContentAhead { .empty }

	public var measuresCachedContentAhead: Bool { false }
}

public enum PathACachedFragmentRunway {
	public struct Fragment: Equatable, Sendable {
		public let offset: Int64
		public let size: Int64
		public let duration: TimeInterval
	}

	public struct Measurement {
		public let seconds: TimeInterval
		public let bytes: Range<Int64>
	}

	public static func measurement<Fragments: Sequence>(
		from start: Int64,
		heldBytes: Int64,
		fragments: Fragments
	) -> Measurement? where Fragments.Element == Fragment {
		guard start >= 0, heldBytes > 0,
			  let heldEnd = MediaByteRange.checkedEndExclusive(offset: start, length: heldBytes)
		else { return nil }
		var total: TimeInterval = 0
		var contributingEnd = start
		for fragment in fragments {
			guard fragment.offset >= contributingEnd else { continue }
			guard fragment.offset == contributingEnd,
				  fragment.size > 0,
				  let end = MediaByteRange.checkedEndExclusive(offset: fragment.offset, length: fragment.size),
				  end <= heldEnd,
				  fragment.duration.isFinite, fragment.duration >= 0
			else { break }
			total += fragment.duration
			contributingEnd = end
		}
		guard total.isFinite, total > 0, contributingEnd > start else { return nil }
		return Measurement(seconds: total, bytes: start..<contributingEnd)
	}
}

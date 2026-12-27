import Foundation

public struct VideoChapterInfo: Identifiable, Equatable, Hashable, Sendable {
	public let id: String
	public let title: String
	public let from: TimeInterval
	public let to: TimeInterval
	public let imgURL: String?

	public var duration: TimeInterval { max(0, to - from) }

	public init(id: String, title: String, from: TimeInterval, to: TimeInterval, imgURL: String?) {
		self.id = id
		self.title = title
		self.from = from
		self.to = to
		self.imgURL = imgURL
	}

	public static func normalizedImageURL(_ rawURL: String) -> String? {
		let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		let candidate = trimmed.hasPrefix("//") ? "https:\(trimmed)" : trimmed
		guard let url = URL(string: candidate),
			  let scheme = url.scheme?.lowercased(),
			  scheme == "http" || scheme == "https" else { return nil }
		return candidate
	}

	public static func from(viewPoints: [PlayerV2Info.ViewPoint]?) -> [VideoChapterInfo] {
		guard let viewPoints, !viewPoints.isEmpty else { return [] }
		struct RawChapter {
			let title: String
			let from: TimeInterval
			let endTime: TimeInterval
			let imgURL: String?
		}

		let valid: [RawChapter] = viewPoints.compactMap { point in
			guard let rawTitle = point.content?.trimmingCharacters(in: .whitespacesAndNewlines),
				  !rawTitle.isEmpty,
				  let from = point.from, from >= 0, Int(exactly: from.rounded()) != nil else {
				return nil
			}
			let resolvedEnd: TimeInterval
			if let rawTo = point.to, rawTo > from, Int(exactly: rawTo.rounded()) != nil {
				resolvedEnd = rawTo
			} else {
				resolvedEnd = from
			}
			let normalizedImg = point.imgURL.flatMap(Self.normalizedImageURL)
			return RawChapter(title: rawTitle, from: from, endTime: resolvedEnd, imgURL: normalizedImg)
		}
		guard !valid.isEmpty else { return [] }

		let sorted = valid.sorted { lhs, rhs in
			if lhs.from != rhs.from { return lhs.from < rhs.from }
			return lhs.endTime < rhs.endTime
		}

		return sorted.indices.map { idx in
			let item = sorted[idx]
			let resolvedTo: TimeInterval
			if item.endTime > item.from {
				resolvedTo = item.endTime
			} else if idx + 1 < sorted.count, sorted[idx + 1].from > item.from {
				resolvedTo = sorted[idx + 1].from
			} else {
				resolvedTo = item.from
			}
			return VideoChapterInfo(
				id: "\(idx)-\(Int(item.from.rounded()))-\(item.title)",
				title: item.title,
				from: item.from,
				to: resolvedTo,
				imgURL: item.imgURL
			)
		}
	}

	public static func activeChapter(at time: TimeInterval, in chapters: [VideoChapterInfo]) -> VideoChapterInfo? {
		guard !chapters.isEmpty, time.isFinite, time >= 0 else { return nil }
		var low = 0
		var high = chapters.count - 1
		var candidateIndex: Int?
		while low <= high {
			let mid = low + (high - low) / 2
			if chapters[mid].from <= time {
				candidateIndex = mid
				low = mid + 1
			} else {
				high = mid - 1
			}
		}
		guard let idx = candidateIndex else { return nil }
		let candidate = chapters[idx]
		if candidate.to > candidate.from, time >= candidate.to {
			let isLastChapter = idx == chapters.count - 1
			if isLastChapter, time <= candidate.to + 1.0 {
				return candidate
			}
			return nil
		}
		return candidate
	}

	public static func tickFractions(for chapters: [VideoChapterInfo], duration: TimeInterval) -> [Double] {
		guard duration.isFinite, duration > 0, !chapters.isEmpty else { return [] }
		return chapters.compactMap { chapter in
			let fraction = chapter.from / duration
			guard fraction > 0.005, fraction < 0.995 else { return nil }
			return fraction
		}
	}
}

import Foundation
import Observation

// MARK: - Video Chapter Model

struct VideoChapter: Identifiable, Equatable, Hashable, Sendable {
	let id: String
	let title: String
	let from: TimeInterval
	// swiftlint:disable:next identifier_name
	let to: TimeInterval
	let imgURL: String?

	var duration: TimeInterval { max(0, to - from) }

	// Only an explicit empty list can clear chapters learned from another player-info request.
	static func update(from info: PlayerV2Info) -> [VideoChapter]? {
		guard let points = info.viewPoints else { return nil }
		let chapters = from(viewPoints: points)
		return points.isEmpty || !chapters.isEmpty ? chapters : nil
	}

	static func from(viewPoints: [PlayerV2Info.ViewPoint]?) -> [VideoChapter] {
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
			let normalizedImg = point.imgURL.flatMap(PlayerAmbientStoryboardFrame.normalizedURL)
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
			return VideoChapter(
				id: "\(idx)-\(Int(item.from.rounded()))-\(item.title)",
				title: item.title,
				from: item.from,
				to: resolvedTo,
				imgURL: item.imgURL
			)
		}
	}

	static func activeChapter(at time: TimeInterval, in chapters: [VideoChapter]) -> VideoChapter? {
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

	enum StepDirection: Equatable, Sendable {
		case previous
		case next
	}

	static let previousRestartThreshold: TimeInterval = 3.0

	static func previousChapterTarget(
		at time: TimeInterval,
		in chapters: [VideoChapter],
		restartThreshold: TimeInterval = previousRestartThreshold
	) -> VideoChapter? {
		guard !chapters.isEmpty, time.isFinite, time >= 0 else { return nil }
		guard time >= chapters[0].from else { return nil }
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
		let isLast = idx == chapters.count - 1
		let inCandidate: Bool
		if candidate.to > candidate.from {
			inCandidate = time < candidate.to || (isLast && time <= candidate.to + 1.0)
		} else {
			inCandidate = true
		}
		if inCandidate {
			if time - candidate.from > restartThreshold {
				return candidate
			}
			return idx > 0 ? chapters[idx - 1] : nil
		}
		return candidate
	}

	static func nextChapterTarget(
		at time: TimeInterval,
		in chapters: [VideoChapter]
	) -> VideoChapter? {
		guard !chapters.isEmpty, time.isFinite, time >= 0 else { return nil }
		if let active = activeChapter(at: time, in: chapters),
		   let idx = chapters.firstIndex(of: active) {
			return idx + 1 < chapters.count ? chapters[idx + 1] : nil
		}
		return chapters.first { $0.from > time }
	}

	static func stepTarget(
		_ direction: StepDirection,
		at time: TimeInterval,
		in chapters: [VideoChapter],
		restartThreshold: TimeInterval = previousRestartThreshold
	) -> VideoChapter? {
		switch direction {
		case .previous:
			return previousChapterTarget(at: time, in: chapters, restartThreshold: restartThreshold)
		case .next:
			return nextChapterTarget(at: time, in: chapters)
		}
	}

	static func tickFractions(for chapters: [VideoChapter], duration: TimeInterval) -> [Double] {
		guard duration.isFinite, duration > 0, !chapters.isEmpty else { return [] }
		return chapters.compactMap { chapter in
			let fraction = chapter.from / duration
			guard fraction > 0.005, fraction < 0.995 else { return nil }
			return fraction
		}
	}
}

// MARK: - Observable Chapter Cache Store

@MainActor
@Observable
final class PlayerChapterStore {
	struct ContentKey: Hashable, Sendable {
		let aid: Int
		let cid: Int
	}

	static let shared = PlayerChapterStore()
	private static let maxCachedVideos = 64

	private(set) var revision: UInt64 = 0
	@ObservationIgnored private var cache: [ContentKey: [VideoChapter]] = [:]
	@ObservationIgnored private var insertionOrder: [ContentKey] = []
	@ObservationIgnored private var offlineCache: [URL: [VideoChapter]] = [:]
	@ObservationIgnored private var offlineOrder: [URL] = []

	init() {}

	func record(_ chapters: [VideoChapter], aid: Int, cid: Int) {
		guard aid > 0, cid > 0 else { return }
		let key = ContentKey(aid: aid, cid: cid)
		if cache[key] == chapters { return }
		if cache[key] == nil {
			insertionOrder.append(key)
			while insertionOrder.count > Self.maxCachedVideos {
				let evicted = insertionOrder.removeFirst()
				cache.removeValue(forKey: evicted)
			}
		}
		cache[key] = chapters
		revision &+= 1
	}

	func chapters(aid: Int, cid: Int) -> [VideoChapter] {
		_ = revision
		guard aid > 0, cid > 0 else { return [] }
		return cache[ContentKey(aid: aid, cid: cid)] ?? []
	}

	func recordOffline(_ chapters: [VideoChapter], folderURL: URL) {
		let key = folderURL.standardizedFileURL
		if offlineCache[key] == chapters { return }
		if offlineCache[key] == nil {
			offlineOrder.append(key)
			while offlineOrder.count > Self.maxCachedVideos {
				let evicted = offlineOrder.removeFirst()
				offlineCache.removeValue(forKey: evicted)
			}
		}
		offlineCache[key] = chapters
		revision &+= 1
	}

	func offlineChapters(for folderURL: URL) -> [VideoChapter] {
		_ = revision
		return offlineCache[folderURL.standardizedFileURL] ?? []
	}

	func clear() {
		guard !cache.isEmpty || !offlineCache.isEmpty else { return }
		cache.removeAll()
		insertionOrder.removeAll()
		offlineCache.removeAll()
		offlineOrder.removeAll()
		revision &+= 1
	}
}

extension PlayerViewModel {
	struct ChapterSource: Equatable {
		let owner: PlayerOwnerLease?
		let generation: Int
		let account: UInt64
		let mode: PlayerMode
		let aid: Int?
		let cid: Int?
		let file: URL?
	}

	var chapterSource: ChapterSource {
		ChapterSource(owner: currentOwnerLease, generation: loadGeneration, account: AccountManager.shared.identityRevision,
					  mode: mode, aid: currentAid, cid: currentCid, file: mode == .offline ? offlineAsset?.videoURL : nil)
	}

	var videoChapters: [VideoChapter] {
		switch mode {
		case .vod:
			guard let aid = currentAid, let cid = currentCid else { return [] }
			return PlayerChapterStore.shared.chapters(aid: aid, cid: cid)
		case .offline:
			if let asset = offlineAsset {
				let folder = asset.videoURL.deletingLastPathComponent()
				let offline = PlayerChapterStore.shared.offlineChapters(for: folder)
				if !offline.isEmpty { return offline }
				if asset.aid > 0, asset.cid > 0 {
					return PlayerChapterStore.shared.chapters(aid: asset.aid, cid: asset.cid)
				}
			}
			return []
		case .live:
			return []
		}
	}

	func chapter(at time: TimeInterval) -> VideoChapter? {
		VideoChapter.activeChapter(at: time, in: videoChapters)
	}

	var canSeekChapters: Bool { mode.isSeekable && unavailability == nil }

	@discardableResult
	func jumpToChapter(_ chapter: VideoChapter) -> Bool {
		guard canSeekChapters, chapter.from.isFinite, chapter.from >= 0,
			  videoChapters.contains(chapter) else { return false }
		seek(to: duration.isFinite && duration > 0 ? min(chapter.from, duration) : chapter.from)
		return true
	}

	func adjacentChapter(_ direction: VideoChapter.StepDirection) -> VideoChapter? {
		guard canSeekChapters else { return nil }
		return VideoChapter.stepTarget(direction, at: displayTime, in: videoChapters)
	}

	@discardableResult
	func jumpToAdjacentChapter(_ direction: VideoChapter.StepDirection) -> VideoChapter? {
		guard let target = adjacentChapter(direction), jumpToChapter(target) else { return nil }
		return target
	}
}

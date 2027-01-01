import SwiftData
import Observation
import UIKit

// MARK: - Browse Mode & Sort Options

enum DownloadBrowseMode: String, CaseIterable, Identifiable, Sendable {
	case all
	case byUploader
	case series

	static let storageKey = "downloads_browse_mode"

	var id: String { rawValue }

	var label: String {
		switch self {
		case .all: String(localized: "All Videos")
		case .byUploader: String(localized: "By Uploader")
		case .series: String(localized: "Series & Multi-Part")
		}
	}

	var systemImage: String {
		switch self {
		case .all: "film.stack"
		case .byUploader: "person.2"
		case .series: "rectangle.stack"
		}
	}
}

enum DownloadSortOption: String, CaseIterable, Identifiable, Sendable {
	case recentlyAdded
	case largestSize
	case title
	case watchProgress

	static let storageKey = "downloads_sort_option"

	var id: String { rawValue }

	var label: String {
		switch self {
		case .recentlyAdded: String(localized: "Recently Added")
		case .largestSize: String(localized: "Largest Size")
		case .title: String(localized: "Title")
		case .watchProgress: String(localized: "Watch Progress")
		}
	}
}

// MARK: - Grouping Models

struct DownloadUploaderGroup: Identifiable {
	let id: String
	let ownerMid: Int?
	let ownerName: String
	let ownerAvatarURL: String?
	let videos: [DownloadedVideo]
	let totalBytes: Int64
	let latestAddedAt: Date
	let brokenCount: Int
	let maxWatchedFraction: Double?
}

struct DownloadUploaderGroupingResult {
	let groups: [DownloadUploaderGroup]
	let bangumiItems: [DownloadedVideo]
}

struct DownloadSeriesGroup: Identifiable {
	let id: String
	let title: String
	let subtitle: String?
	let coverURL: String
	let episodes: [DownloadedVideo]
	let totalBytes: Int64
	let latestAddedAt: Date
	let brokenCount: Int
	let isBangumiSeason: Bool
	let seasonId: Int?
	let maxWatchedFraction: Double?

	init(
		id: String,
		title: String,
		subtitle: String?,
		coverURL: String,
		episodes: [DownloadedVideo],
		totalBytes: Int64,
		latestAddedAt: Date,
		brokenCount: Int,
		isBangumiSeason: Bool,
		seasonId: Int? = nil,
		maxWatchedFraction: Double? = nil
	) {
		self.id = id
		self.title = title
		self.subtitle = subtitle
		self.coverURL = coverURL
		self.episodes = episodes
		self.totalBytes = totalBytes
		self.latestAddedAt = latestAddedAt
		self.brokenCount = brokenCount
		self.isBangumiSeason = isBangumiSeason
		self.seasonId = seasonId
		self.maxWatchedFraction = maxWatchedFraction
	}
}

// MARK: - Batch Selection & Storage Metrics

struct DownloadBatchSelectionState: Equatable, Sendable {
	private(set) var orderedIDs: [String] = []
	private var idSet: Set<String> = []

	var count: Int { orderedIDs.count }
	var isEmpty: Bool { orderedIDs.isEmpty }
	var selectedIDs: Set<String> { idSet }

	func contains(_ id: String) -> Bool {
		idSet.contains(id)
	}

	func allSelected(in candidateIDs: [String]) -> Bool {
		guard !candidateIDs.isEmpty else { return false }
		return candidateIDs.allSatisfy { idSet.contains($0) }
	}

	func selectedCount(in candidateIDs: [String]) -> Int {
		candidateIDs.reduce(into: 0) { count, id in
			if idSet.contains(id) { count += 1 }
		}
	}

	mutating func toggle(_ id: String) {
		if idSet.remove(id) != nil {
			orderedIDs.removeAll { $0 == id }
		} else {
			idSet.insert(id)
			orderedIDs.append(id)
		}
	}

	mutating func toggleGroup(_ ids: [String]) {
		guard !ids.isEmpty else { return }
		if allSelected(in: ids) {
			let removeSet = Set(ids)
			idSet.subtract(removeSet)
			orderedIDs.removeAll { removeSet.contains($0) }
		} else {
			for id in ids where idSet.insert(id).inserted {
				orderedIDs.append(id)
			}
		}
	}

	mutating func selectAll(_ ids: [String]) {
		for id in ids where idSet.insert(id).inserted {
			orderedIDs.append(id)
		}
	}

	mutating func deselectAll() {
		orderedIDs.removeAll()
		idSet.removeAll()
	}

	mutating func prune(validIDs: Set<String>) {
		idSet.formIntersection(validIDs)
		orderedIDs.removeAll { !idSet.contains($0) }
	}

	func selectedVideos(from downloads: [DownloadedVideo]) -> [DownloadedVideo] {
		guard !orderedIDs.isEmpty else { return [] }
		let byID = Dictionary(downloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
		return orderedIDs.compactMap { byID[$0] }
	}

	func playableSelectedVideos(
		from downloads: [DownloadedVideo],
		brokenIDs: Set<String>
	) -> [DownloadedVideo] {
		selectedVideos(from: downloads).filter { !brokenIDs.contains($0.id) }
	}

	func totalSelectedBytes(from downloads: [DownloadedVideo]) -> Int64 {
		selectedVideos(from: downloads).reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
	}
}

struct OfflineStorageOverviewMetrics: Equatable, Sendable {
	let offlineBytes: Int64
	let completedCount: Int
	let availableBytes: Int64?

	var offlineFraction: Double {
		let used = max(Int64(0), offlineBytes)
		guard used > 0 else { return 0 }
		guard let availableBytes, availableBytes > 0 else { return 1 }
		let total = Double(used) + Double(availableBytes)
		guard total > 0 else { return 0 }
		return min(1.0, max(0.03, Double(used) / total))
	}
}

// MARK: - Silent Metadata Backfill

@MainActor
final class OfflineMetadataBackfill {
	static let shared = OfflineMetadataBackfill()

	private var attemptedVideoKeys: Set<String> = []
	private var isRunning = false

	private init() {}

	func resetSessionAttempts() {
		attemptedVideoKeys.removeAll()
	}

	@discardableResult
	func backfillIfNeeded(
		items: [DownloadedVideo],
		context: ModelContext,
		forceRetry: Bool = false
	) async -> Int {
		guard !isRunning else { return 0 }
		if forceRetry {
			attemptedVideoKeys.removeAll()
		}
		isRunning = true
		defer { isRunning = false }
		var localAttempted = attemptedVideoKeys
		let updated = await Self.run(
			items: items,
			context: context,
			attemptedKeys: &localAttempted,
			maxConcurrency: 2,
			throttleNanoseconds: 120_000_000,
			isOffline: {
				PlayerViewModel.resolvedDownloadNetworkPath()?.satisfied == false
			},
			fetchVideoInfo: { videoID in
				try await VideoAPI.getVideoInfo(id: videoID)
			}
		)
		attemptedVideoKeys.formUnion(localAttempted)
		let details = await OfflineDetailSnapshot.backfill(items)
		return updated + details
	}

	@discardableResult
	static func run(
		items: [DownloadedVideo],
		context: ModelContext,
		attemptedKeys: inout Set<String>,
		maxConcurrency: Int = 2,
		throttleNanoseconds: UInt64 = 120_000_000,
		isOffline: @Sendable () -> Bool = { false },
		fetchVideoInfo: @escaping @Sendable (VideoID) async throws -> VideoInfo
	) async -> Int {
		guard !isOffline() else { return 0 }
		let candidates = items.filter {
			$0.modelContext === context && !$0.isDeleted && $0.needsUploaderMetadataBackfill
		}
		guard !candidates.isEmpty else { return 0 }

		var groupedByVideoKey: [String: (videoID: VideoID, rows: [DownloadedVideo])] = [:]
		var orderedKeys: [String] = []
		for item in candidates {
			guard let target = videoLookupTarget(for: item),
				  !attemptedKeys.contains(target.key) else { continue }
			if groupedByVideoKey[target.key] == nil {
				groupedByVideoKey[target.key] = (target.videoID, [item])
				orderedKeys.append(target.key)
			} else {
				groupedByVideoKey[target.key]?.rows.append(item)
			}
		}
		guard !orderedKeys.isEmpty else { return 0 }

		let batchSize = max(1, maxConcurrency)
		var updatedRows = 0
		var offset = 0

		while offset < orderedKeys.count {
			guard !Task.isCancelled, !isOffline() else { break }
			let end = min(offset + batchSize, orderedKeys.count)
			let slice = Array(orderedKeys[offset..<end])
			offset = end

			let requests: [(key: String, videoID: VideoID)] = slice.compactMap { key in
				guard let entry = groupedByVideoKey[key] else { return nil }
				return (key, entry.videoID)
			}

			let outcomes = await withTaskGroup(
				of: (String, Result<VideoInfo, Error>).self,
				returning: [(String, Result<VideoInfo, Error>)].self
			) { group in
				for request in requests {
					group.addTask {
						do {
							let info = try await fetchVideoInfo(request.videoID)
							return (request.key, .success(info))
						} catch {
							return (request.key, .failure(error))
						}
					}
				}
				var collected: [(String, Result<VideoInfo, Error>)] = []
				for await pair in group {
					collected.append(pair)
				}
				return collected
			}

			guard !Task.isCancelled else { return updatedRows }
			var hitConnectivityFailure = false
			var batchMutated = false
			for (key, outcome) in outcomes {
				switch outcome {
				case .success(let info):
					guard let rows = groupedByVideoKey[key]?.rows else { continue }
					// A user may delete the download in another window while this request is in flight.
					for row in rows where row.modelContext === context && !row.isDeleted {
						attemptedKeys.insert(key)
						if apply(info: info, to: row) {
							updatedRows += 1
							batchMutated = true
						}
					}
				case .failure(let error):
					if error is CancellationError {
						return updatedRows
					}
					if isOfflineError(error) {
						hitConnectivityFailure = true
					} else {
						attemptedKeys.insert(key)
					}
				}
			}

			if batchMutated {
				try? context.save()
			}
			if hitConnectivityFailure {
				break
			}
			if offset < orderedKeys.count, throttleNanoseconds > 0 {
				try? await Task.sleep(nanoseconds: throttleNanoseconds)
			}
		}

		return updatedRows
	}

	private static func videoLookupTarget(for item: DownloadedVideo) -> (key: String, videoID: VideoID)? {
		let trimmedBvid = item.bvid.trimmingCharacters(in: .whitespacesAndNewlines)
		if !trimmedBvid.isEmpty, !trimmedBvid.hasPrefix("ep") {
			return ("bv:\(trimmedBvid)", .bvid(trimmedBvid))
		}
		if item.aid > 0 {
			return ("av:\(item.aid)", .aid(item.aid))
		}
		return nil
	}

	private static func apply(info: VideoInfo, to row: DownloadedVideo) -> Bool {
		var changed = false
		if info.owner.mid > 0, row.ownerMid != info.owner.mid {
			row.ownerMid = info.owner.mid
			changed = true
		}
		let face = info.owner.face.trimmingCharacters(in: .whitespacesAndNewlines)
		if !face.isEmpty, row.ownerAvatarURL != face {
			row.ownerAvatarURL = face
			changed = true
		}
		let ownerName = info.owner.name.trimmingCharacters(in: .whitespacesAndNewlines)
		if !ownerName.isEmpty, row.ownerName != ownerName {
			row.ownerName = ownerName
			changed = true
		}
		if row.isBangumi != false {
			row.isBangumi = false
			changed = true
		}
		if let pages = info.pages, let matchedPage = pages.first(where: { $0.cid == row.cid }) {
			if matchedPage.page > 0, row.partIndex != matchedPage.page {
				row.partIndex = matchedPage.page
				changed = true
			}
			let part = matchedPage.part.trimmingCharacters(in: .whitespacesAndNewlines)
			if !part.isEmpty, row.partTitle != part {
				row.partTitle = part
				changed = true
			}
		}
		return changed
	}

	private static func isOfflineError(_ error: Error) -> Bool {
		if let biliError = error as? BiliError, case .network(let underlying) = biliError {
			return isOfflineError(underlying)
		}
		let nsError = error as NSError
		if nsError.domain == NSURLErrorDomain {
			let offlineCodes: Set<Int> = [
				URLError.notConnectedToInternet.rawValue,
				URLError.networkConnectionLost.rawValue,
				URLError.cannotFindHost.rawValue,
				URLError.cannotConnectToHost.rawValue,
				URLError.dnsLookupFailed.rawValue,
				URLError.dataNotAllowed.rawValue,
				URLError.internationalRoamingOff.rawValue,
			]
			if offlineCodes.contains(nsError.code) { return true }
		}
		if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
			return isOfflineError(underlying)
		}
		return false
	}
}

// MARK: - DownloadsView

@MainActor
enum DownloadsView {

	static let gridHorizontalHalfGap: CGFloat = AppSpacing.m / 2
	static let gridVerticalHalfGap: CGFloat = AppSpacing.compactRow / 2
	static let trailingMenuTitleInset: CGFloat = 36

	// MARK: - Pure Filtering, Sorting & Grouping

	static func filterAndSort(
		_ items: [DownloadedVideo],
		query: String,
		sort: DownloadSortOption
	) -> [DownloadedVideo] {
		let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
		var result = items
		if !trimmedQuery.isEmpty {
			result = result.filter { item in
				item.title.localizedCaseInsensitiveContains(trimmedQuery)
					|| item.ownerName.localizedCaseInsensitiveContains(trimmedQuery)
					|| (item.seasonTitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
					|| (item.partTitle?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
			}
		}
		return sortVideos(result, by: sort)
	}

	static func sortVideos(
		_ items: [DownloadedVideo],
		by sort: DownloadSortOption
	) -> [DownloadedVideo] {
		switch sort {
		case .recentlyAdded:
			return items.sorted { $0.addedAt > $1.addedAt }
		case .largestSize:
			return items.sorted {
				if $0.fileSizeBytes != $1.fileSizeBytes {
					return $0.fileSizeBytes > $1.fileSizeBytes
				}
				return $0.addedAt > $1.addedAt
			}
		case .title:
			return items.sorted {
				$0.title.localizedStandardCompare($1.title) == .orderedAscending
			}
		case .watchProgress:
			return items.sorted {
				let lhs = $0.watchedFraction ?? -1
				let rhs = $1.watchedFraction ?? -1
				if lhs != rhs {
					return lhs > rhs
				}
				return $0.addedAt > $1.addedAt
			}
		}
	}

	static func normalizedGroupKey(_ raw: String) -> String {
		raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
	}

	static func buildUploaderGroups(
		from items: [DownloadedVideo],
		sort: DownloadSortOption,
		brokenIDs: Set<String>
	) -> DownloadUploaderGroupingResult {
		var realCreatorItems: [DownloadedVideo] = []
		var bangumiItems: [DownloadedVideo] = []
		for item in items {
			if item.resolvedIsBangumi {
				bangumiItems.append(item)
			} else {
				realCreatorItems.append(item)
			}
		}

		// Unify legacy items lacking ownerMid with backfilled items sharing the same normalized ownerName.
		var midsByNormalizedName: [String: Set<Int>] = [:]
		for item in realCreatorItems {
			let nameKey = normalizedGroupKey(item.ownerName)
			if !nameKey.isEmpty, let mid = item.ownerMid, mid > 0 {
				midsByNormalizedName[nameKey, default: []].insert(mid)
			}
		}
		let uniqueMidByName: [String: Int] = midsByNormalizedName.compactMapValues { mids in
			mids.count == 1 ? mids.first : nil
		}

		var buckets: [String: [DownloadedVideo]] = [:]
		for item in realCreatorItems {
			let nameKey = normalizedGroupKey(item.ownerName)
			let bucketKey: String
			if let mid = item.ownerMid, mid > 0 {
				bucketKey = "mid:\(mid)"
			} else if !nameKey.isEmpty, let matchedMid = uniqueMidByName[nameKey] {
				bucketKey = "mid:\(matchedMid)"
			} else if !nameKey.isEmpty {
				bucketKey = "name:\(nameKey)"
			} else {
				bucketKey = "unknown"
			}
			buckets[bucketKey, default: []].append(item)
		}

		var groups: [DownloadUploaderGroup] = buckets.map { key, groupItems in
			let ordered = sortVideos(groupItems, by: sort)
			let byRecency = groupItems.sorted { $0.addedAt > $1.addedAt }
			let resolvedMid = byRecency.compactMap { ($0.ownerMid ?? 0) > 0 ? $0.ownerMid : nil }.first
			let resolvedName = byRecency
				.map { $0.ownerName.trimmingCharacters(in: .whitespacesAndNewlines) }
				.first(where: { !$0.isEmpty }) ?? String(localized: "Unknown Uploader")
			let resolvedAvatar = byRecency
				.compactMap { $0.ownerAvatarURL?.trimmingCharacters(in: .whitespacesAndNewlines) }
				.first(where: { !$0.isEmpty })
			let totalBytes = ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
			let latestAddedAt = ordered.map(\.addedAt).max() ?? .distantPast
			let brokenCount = ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) }
			let maxWatched = ordered.compactMap(\.watchedFraction).max()
			return DownloadUploaderGroup(
				id: key,
				ownerMid: resolvedMid,
				ownerName: resolvedName,
				ownerAvatarURL: resolvedAvatar,
				videos: ordered,
				totalBytes: totalBytes,
				latestAddedAt: latestAddedAt,
				brokenCount: brokenCount,
				maxWatchedFraction: maxWatched
			)
		}

		switch sort {
		case .recentlyAdded:
			groups.sort {
				if $0.latestAddedAt != $1.latestAddedAt {
					return $0.latestAddedAt > $1.latestAddedAt
				}
				return $0.ownerName.localizedStandardCompare($1.ownerName) == .orderedAscending
			}
		case .largestSize:
			groups.sort {
				if $0.totalBytes != $1.totalBytes {
					return $0.totalBytes > $1.totalBytes
				}
				return $0.latestAddedAt > $1.latestAddedAt
			}
		case .title:
			groups.sort {
				$0.ownerName.localizedStandardCompare($1.ownerName) == .orderedAscending
			}
		case .watchProgress:
			groups.sort {
				let lhs = $0.maxWatchedFraction ?? -1
				let rhs = $1.maxWatchedFraction ?? -1
				if lhs != rhs {
					return lhs > rhs
				}
				return $0.latestAddedAt > $1.latestAddedAt
			}
		}

		return DownloadUploaderGroupingResult(
			groups: groups,
			bangumiItems: sortVideos(bangumiItems, by: sort)
		)
	}

	static func buildSeriesGroups(
		from items: [DownloadedVideo],
		sort: DownloadSortOption,
		brokenIDs: Set<String>
	) -> [DownloadSeriesGroup] {
		var nonBangumiByBvid: [String: [DownloadedVideo]] = [:]
		var bangumiItems: [DownloadedVideo] = []

		for item in items {
			if item.resolvedIsBangumi {
				bangumiItems.append(item)
			} else if !item.bvid.isEmpty {
				nonBangumiByBvid[item.bvid, default: []].append(item)
			}
		}

		var groups: [DownloadSeriesGroup] = []

		for (bvid, parts) in nonBangumiByBvid where parts.count > 1 {
			let ordered = sortMultiPartEpisodes(parts)
			let groupTitle = multiPartSeriesTitle(from: ordered)
			let owner = ordered.first?.ownerName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			groups.append(
				DownloadSeriesGroup(
					id: "bvid:\(bvid)",
					title: groupTitle,
					subtitle: owner.isEmpty ? nil : owner,
					coverURL: ordered.first?.coverURL ?? "",
					episodes: ordered,
					totalBytes: ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
					latestAddedAt: ordered.map(\.addedAt).max() ?? .distantPast,
					brokenCount: ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) },
					isBangumiSeason: false,
					seasonId: nil,
					maxWatchedFraction: ordered.compactMap(\.watchedFraction).max()
				)
			)
		}

		var seasonIDsByTitle: [String: Set<Int>] = [:]
		for item in bangumiItems {
			let titleKey = normalizedGroupKey(item.resolvedSeasonTitle ?? item.ownerName)
			if !titleKey.isEmpty, let seasonId = item.seasonId, seasonId > 0 {
				seasonIDsByTitle[titleKey, default: []].insert(seasonId)
			}
		}
		let uniqueSeasonIDByTitle: [String: Int] = seasonIDsByTitle.compactMapValues { ids in
			ids.count == 1 ? ids.first : nil
		}

		var bangumiBuckets: [String: [DownloadedVideo]] = [:]
		for item in bangumiItems {
			let titleKey = normalizedGroupKey(item.resolvedSeasonTitle ?? item.ownerName)
			let key: String
			if let seasonId = item.seasonId, seasonId > 0 {
				key = "seasonId:\(seasonId)"
			} else if !titleKey.isEmpty, let matchedSeasonID = uniqueSeasonIDByTitle[titleKey] {
				key = "seasonId:\(matchedSeasonID)"
			} else if !titleKey.isEmpty {
				key = "season:\(titleKey)"
			} else {
				key = "season:ep:\(item.id)"
			}
			bangumiBuckets[key, default: []].append(item)
		}

		for (key, episodes) in bangumiBuckets {
			let ordered = sortBangumiEpisodes(episodes)
			let resolvedSeasonId = ordered.compactMap { ($0.seasonId ?? 0) > 0 ? $0.seasonId : nil }.first
			let resolvedTitle = ordered
				.compactMap(\.resolvedSeasonTitle)
				.first ?? String(localized: "Bangumi")
			groups.append(
				DownloadSeriesGroup(
					id: key,
					title: resolvedTitle,
					subtitle: nil,
					coverURL: ordered.first?.coverURL ?? "",
					episodes: ordered,
					totalBytes: ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) },
					latestAddedAt: ordered.map(\.addedAt).max() ?? .distantPast,
					brokenCount: ordered.reduce(0) { $0 + (brokenIDs.contains($1.id) ? 1 : 0) },
					isBangumiSeason: true,
					seasonId: resolvedSeasonId,
					maxWatchedFraction: ordered.compactMap(\.watchedFraction).max()
				)
			)
		}

		switch sort {
		case .recentlyAdded:
			groups.sort { $0.latestAddedAt > $1.latestAddedAt }
		case .largestSize:
			groups.sort {
				if $0.totalBytes != $1.totalBytes {
					return $0.totalBytes > $1.totalBytes
				}
				return $0.latestAddedAt > $1.latestAddedAt
			}
		case .title:
			groups.sort {
				$0.title.localizedStandardCompare($1.title) == .orderedAscending
			}
		case .watchProgress:
			groups.sort {
				let lhs = $0.maxWatchedFraction ?? -1
				let rhs = $1.maxWatchedFraction ?? -1
				if lhs != rhs {
					return lhs > rhs
				}
				return $0.latestAddedAt > $1.latestAddedAt
			}
		}

		return groups
	}

	static func sortMultiPartEpisodes(_ episodes: [DownloadedVideo]) -> [DownloadedVideo] {
		episodes.sorted { lhs, rhs in
			let lhsPart = resolvedPartIndex(for: lhs)
			let rhsPart = resolvedPartIndex(for: rhs)
			switch (lhsPart, rhsPart) {
			case let (l?, r?) where l != r:
				return l < r
			case (.some, .none):
				return true
			case (.none, .some):
				return false
			default:
				let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
				if titleOrder != .orderedSame {
					return titleOrder == .orderedAscending
				}
				return lhs.cid < rhs.cid
			}
		}
	}

	static func sortBangumiEpisodes(_ episodes: [DownloadedVideo]) -> [DownloadedVideo] {
		episodes.sorted { lhs, rhs in
			let lhsEp = resolvedBangumiEpId(for: lhs)
			let rhsEp = resolvedBangumiEpId(for: rhs)
			if let l = lhsEp, let r = rhsEp, l != r {
				return l < r
			}
			let lhsNum = extractedBangumiEpisodeNumber(from: lhs.title)
			let rhsNum = extractedBangumiEpisodeNumber(from: rhs.title)
			if let l = lhsNum, let r = rhsNum, l != r {
				return l < r
			}
			let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
			if titleOrder != .orderedSame {
				return titleOrder == .orderedAscending
			}
			return lhs.cid < rhs.cid
		}
	}

	static func resolvedPartIndex(for item: DownloadedVideo) -> Int? {
		if let explicit = item.partIndex, explicit > 0 {
			return explicit
		}
		return extractedPartNumber(from: item.title)
	}

	static func resolvedBangumiEpId(for item: DownloadedVideo) -> Int? {
		if let epId = item.epId, epId > 0 {
			return epId
		}
		if item.bvid.hasPrefix("ep"), let parsed = Int(item.bvid.dropFirst(2)), parsed > 0 {
			return parsed
		}
		return nil
	}

	private static func extractedPartNumber(from title: String) -> Int? {
		for marker in [" - P", " (P"] {
			if let range = title.range(of: marker, options: .backwards) {
				let tail = title[range.upperBound...]
				let digits = tail.prefix(while: \.isNumber)
				if let value = Int(digits), value > 0 {
					return value
				}
			}
		}
		return nil
	}

	private static let bangumiEpisodeRegexes: [NSRegularExpression] = [
		#"第\s*(\d+(?:\.\d+)?)\s*[话集話]"#,
		#"(?i)(?:EP|E)\s*(\d+(?:\.\d+)?)"#,
		#"^(\d+(?:\.\d+)?)\b"#,
	].compactMap { try? NSRegularExpression(pattern: $0) }

	private static func extractedBangumiEpisodeNumber(from title: String) -> Double? {
		let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		let suffix: Substring
		if let dashRange = trimmed.range(of: " - ", options: .backwards) {
			suffix = trimmed[dashRange.upperBound...]
		} else {
			suffix = trimmed[...]
		}
		let s = String(suffix)
		let fullRange = NSRange(s.startIndex..., in: s)
		for regex in bangumiEpisodeRegexes {
			if let match = regex.firstMatch(in: s, range: fullRange),
			   match.numberOfRanges > 1,
			   let numRange = Range(match.range(at: 1), in: s),
			   let value = Double(s[numRange]) {
				return value
			}
		}
		return nil
	}

	private static func multiPartSeriesTitle(from episodes: [DownloadedVideo]) -> String {
		guard let firstTitle = episodes.first?.title else { return "" }
		if let range = firstTitle.range(of: " - P", options: .backwards) {
			let prefix = firstTitle[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
			if !prefix.isEmpty { return prefix }
		}
		if let range = firstTitle.range(of: " (P", options: .backwards) {
			let prefix = firstTitle[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
			if !prefix.isEmpty { return prefix }
		}
		return firstTitle
	}

	static func episodeShortTitle(for item: DownloadedVideo, in group: DownloadSeriesGroup) -> String {
		if !group.isBangumiSeason {
			let partNumber = resolvedPartIndex(for: item)
			let trimmedPart = item.partTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			if let partNumber, !trimmedPart.isEmpty {
				return "P\(partNumber) \(trimmedPart)"
			}
			if !trimmedPart.isEmpty {
				return trimmedPart
			}
		}
		let prefixWithDash = "\(group.title) - "
		if item.title.hasPrefix(prefixWithDash) {
			let suffix = String(item.title.dropFirst(prefixWithDash.count))
				.trimmingCharacters(in: .whitespacesAndNewlines)
			if !suffix.isEmpty { return suffix }
		}
		let prefixWithParen = "\(group.title) ("
		if item.title.hasPrefix(prefixWithParen), item.title.hasSuffix(")") {
			let inner = String(item.title.dropFirst(prefixWithParen.count).dropLast())
				.trimmingCharacters(in: .whitespacesAndNewlines)
			if !inner.isEmpty { return inner }
		}
		return item.title
	}

	// MARK: - Shared row metrics and formatting

	private nonisolated(unsafe) static let fileByteFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		return formatter
	}()

	static func byteString(_ bytes: Int64) -> String {
		fileByteFormatter.string(fromByteCount: bytes)
	}
}

@MainActor @Observable
final class DownloadsRouteState {
	var zoomSession = DownloadsZoomSession()

	init() {}

	func completeZoom(_ id: UUID) {
		zoomSession.owner?.currentRouteModel()?.completeZoom(id)
	}
}

@MainActor
enum DownloadsRoutePage {
	static func make(_ input: NativeRouteInput, state: DownloadsRouteState) -> NativeRoutePage {
		NativeRoutePage(DownloadsPageController(search: input.coordinator.takeLibrarySearch())) { controller, input in
			guard case .downloads = input.destination else { return }
			controller.observeRoute(input)
		}
	}
}

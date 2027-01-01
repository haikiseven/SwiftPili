import Foundation
import Observation

extension DanmakuElem {
	var listText: String {
		if renderKind == .advanced, let script = DanmakuAdvancedScript.parse(content) { return script.text }
		return content
	}
}

/// Loads the whole danmaku pool for the current part, separately from the render window that evicts distant segments,
/// plus archived pools by date when signed in.
@MainActor
@Observable
final class DanmakuListModel {
	enum Phase: Equatable {
		case loading(loaded: Int, total: Int)
		case ready
		case failed
		case unavailable
	}

	struct Source: Equatable, Sendable {
		let oid: Int
		let duration: TimeInterval
		let pageSeconds: TimeInterval
		let offlineDirectory: URL?
		let isOfflineOnly: Bool
	}

	typealias SegmentFetcher = @Sendable (Int, Int) async throws -> [DanmakuElem]
	typealias HistoryFetcher = @Sendable (Int, String) async throws -> [DanmakuElem]

	private(set) var phase: Phase = .unavailable
	private(set) var rows: [DanmakuElem] = []
	private(set) var rowsRevision: UInt64 = 0
	private(set) var historyDate: String?
	private(set) var isLoadingHistory = false
	private(set) var isLoadingMore = false
	private(set) var filtering = false
	var query = "" {
		didSet {
			guard oldValue != query else { return }
			if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
				ensureFullPoolLoaded(force: true)
			}
			rebuild()
		}
	}
	var showsBlocked = false { didSet { if oldValue != showsBlocked { rebuild() } } }

	let source: Source?
	@ObservationIgnored private var liveElements: [DanmakuElem] = []
	@ObservationIgnored private var historyElements: [DanmakuElem] = []
	@ObservationIgnored private var historyDates: [String: [String]] = [:]
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var filterTask: Task<Void, Never>?
	@ObservationIgnored private var historyTask: Task<Void, Never>?
	@ObservationIgnored private var seed: [Int: [DanmakuElem]]
	@ObservationIgnored private var loadedSegments: [Int: [DanmakuElem]] = [:]
	@ObservationIgnored private var totalSegmentCount = 0
	@ObservationIgnored private var pendingQueue: [Int] = []
	@ObservationIgnored private var inFlightIndices: Set<Int> = []
	@ObservationIgnored private var lastRequestedTime: TimeInterval = 0
	@ObservationIgnored private var lastWindowCenter: Int?
	@ObservationIgnored private var hasStartedLoad = false
	@ObservationIgnored var fetchSegment: SegmentFetcher
	@ObservationIgnored var fetchHistory: HistoryFetcher
	@ObservationIgnored var onHistoryApplied: (([DanmakuElem]?, String?) -> Void)?
	@ObservationIgnored var isSignedIn: () -> Bool = { AuthManager.shared.isLoggedIn }
	@ObservationIgnored var isAutomaticBackfillAllowed: () -> Bool = {
		!ProcessInfo.processInfo.isLowPowerModeEnabled
	}
	private static let concurrency = 2
	private static let windowRadius = 2

	init(source: Source?, seed: [Int: [DanmakuElem]] = [:]) {
		self.source = source
		self.seed = seed
		fetchSegment = { oid, index in
			if let directory = source?.offlineDirectory,
			   let url = DanmakuSegmentStore.resolveOfflineSegmentFileURL(in: directory, segmentIndex: index),
			   let data = try? Data(contentsOf: url) {
				return try await DanmakuAPI.decodeElements(data)
			}
			if source?.isOfflineOnly == true { return [] }
			return try await DanmakuAPI.decodeElements(DanmakuAPI.segment(oid: oid, segmentIndex: index))
		}
		fetchHistory = { oid, date in
			try await DanmakuAPI.decodeElements(DanmakuAPI.historySegment(oid: oid, date: date))
		}
	}

	convenience init(player: PlayerViewModel) {
		let offline = player.hasRegisteredOfflineDanmaku
		let oid = player.danmakuSessionLedger.liveSession(for: player.currentCid)?.oid ?? player.currentCid
		let store = player.danmakuStore
		let supported = DanmakuFeatureGate.isEnabled() && (player.mode == .vod || offline)
		let source = oid.flatMap { oid -> Source? in
			guard supported, player.duration.isFinite, player.duration > 0 else { return nil }
			return Source(
				oid: oid, duration: player.duration,
				pageSeconds: store?.pageSeconds ?? DanmakuSegmentWindow.segmentSeconds,
				offlineDirectory: offline ? DanmakuSegmentStore.offlineDirectory(forOID: oid) : nil,
				isOfflineOnly: offline
			)
		}
		var seed: [Int: [DanmakuElem]] = [:]
		if store?.historyDate == nil {
			for (index, segment) in store?.segments ?? [:] { seed[index] = segment.elements }
		}
		self.init(source: source, seed: seed)
		historyDate = store?.historyDate
		onHistoryApplied = { [weak player] elements, date in player?.applyHistoryDanmaku(elements, date: date) }
	}

	var canBrowseHistory: Bool {
		source?.isOfflineOnly == false && isSignedIn()
	}

	var totalCount: Int { historyDate == nil ? liveElements.count : historyElements.count }

	var isFullPoolLoaded: Bool {
		totalSegmentCount > 0 && loadedSegments.count >= totalSegmentCount
	}

	func load(near time: TimeInterval = 0) {
		guard loadTask == nil, let source else {
			if source == nil { phase = .unavailable }
			return
		}
		lastRequestedTime = time
		hasStartedLoad = true
		let total = DanmakuSegmentWindow.lastIndex(duration: source.duration, pageSeconds: source.pageSeconds)
			?? max(1, Int((source.duration / source.pageSeconds).rounded(.up)))
		let count = max(1, total)
		totalSegmentCount = count
		for (index, elements) in seed where (1...count).contains(index) {
			if loadedSegments[index] == nil {
				loadedSegments[index] = elements
			}
		}
		seed = [:]
		let center = segmentIndex(for: time, source: source, count: count)
		lastWindowCenter = center
		let window = windowIndices(around: center, count: count)
		let missing = window.filter { loadedSegments[$0] == nil }
		phase = .loading(loaded: window.count - missing.count, total: window.count)
		enqueueSegments(missing, center: center, isInitialWindow: true, windowCount: window.count)
	}

	func loadWindow(near time: TimeInterval) {
		guard hasStartedLoad, historyDate == nil, let source, totalSegmentCount > 0 else { return }
		let center = segmentIndex(for: time, source: source, count: totalSegmentCount)
		guard center != lastWindowCenter else { return }
		lastWindowCenter = center
		let window = windowIndices(around: center, count: totalSegmentCount)
		let missing = window.filter { loadedSegments[$0] == nil }
		guard !missing.isEmpty else { return }
		enqueueSegments(missing, center: center, isInitialWindow: false, windowCount: window.count)
	}

	func loadAdjacentWindow(before: Bool) {
		guard hasStartedLoad, historyDate == nil, !isFullPoolLoaded, totalSegmentCount > 0 else { return }
		let keys = loadedSegments.keys
		guard let edge = before ? keys.min() : keys.max() else { return }
		let range: [Int]
		if before {
			guard edge > 1 else { return }
			let lower = max(1, edge - Self.windowRadius)
			range = Array((lower..<edge).reversed())
		} else {
			guard edge < totalSegmentCount else { return }
			let upper = min(totalSegmentCount, edge + Self.windowRadius)
			range = Array((edge + 1)...upper)
		}
		let missing = range.filter { loadedSegments[$0] == nil }
		if !missing.isEmpty {
			enqueueSegments(missing, center: nil, isInitialWindow: false, windowCount: missing.count)
		}
	}

	func ensureFullPoolLoaded(force: Bool = false) {
		guard hasStartedLoad, historyDate == nil, !isFullPoolLoaded, totalSegmentCount > 0 else { return }
		guard force || isAutomaticBackfillAllowed() else { return }
		let center = lastWindowCenter ?? 1
		var indices: [Int] = []
		indices.reserveCapacity(totalSegmentCount)
		if loadedSegments[center] == nil { indices.append(center) }
		for offset in 1..<totalSegmentCount {
			if center + offset <= totalSegmentCount, loadedSegments[center + offset] == nil {
				indices.append(center + offset)
			}
			if center - offset > 0, loadedSegments[center - offset] == nil {
				indices.append(center - offset)
			}
		}
		guard !indices.isEmpty else { return }
		enqueueSegments(indices, center: nil, isInitialWindow: false, windowCount: indices.count)
	}

	private func segmentIndex(for time: TimeInterval, source: Source, count: Int) -> Int {
		let position = time.isFinite ? min(max(0, time), source.duration) : 0
		return min(count, Int(position / source.pageSeconds) + 1)
	}

	private func windowIndices(around center: Int, count: Int) -> [Int] {
		var indices = [center]
		for offset in 1...Self.windowRadius {
			if center + offset <= count { indices.append(center + offset) }
			if center - offset > 0 { indices.append(center - offset) }
		}
		return indices
	}

	private func enqueueSegments(_ missing: [Int], center: Int?, isInitialWindow: Bool, windowCount: Int) {
		for index in missing where loadedSegments[index] == nil && !inFlightIndices.contains(index) && !pendingQueue.contains(index) {
			pendingQueue.append(index)
		}
		guard loadTask == nil else {
			if !pendingQueue.isEmpty { isLoadingMore = true }
			return
		}
		guard let source else { return }
		let initialCenter = isInitialWindow ? center : nil
		let initialTargetCount = max(1, windowCount)
		let initialLoadedCount = isInitialWindow ? max(0, windowCount - missing.count) : 0
		isLoadingMore = !isInitialWindow && !pendingQueue.isEmpty
		loadTask = Task { @MainActor [weak self] in
			guard let self else { return }
			var failures = 0
			var completed = initialLoadedCount
			if isInitialWindow, !self.pendingQueue.isEmpty, let c = initialCenter, let nearby = self.loadedSegments[c], !nearby.isEmpty {
				await self.showNearby(nearby)
			}
			guard !Task.isCancelled else { return }
			if isInitialWindow {
				self.phase = .loading(loaded: completed, total: initialTargetCount)
			}
			let fetch = self.fetchSegment
			await withTaskGroup(of: (Int, [DanmakuElem]?).self) { group in
				while self.inFlightIndices.count < Self.concurrency, !self.pendingQueue.isEmpty {
					let index = self.pendingQueue.removeFirst()
					self.inFlightIndices.insert(index)
					group.addTask { (index, try? await fetch(source.oid, index)) }
				}
				for await (index, elements) in group {
					self.inFlightIndices.remove(index)
					if let elements {
						self.loadedSegments[index] = elements
					} else {
						failures += 1
					}
					completed += 1
					if Task.isCancelled {
						group.cancelAll()
						break
					}
					if isInitialWindow {
						self.phase = .loading(loaded: min(completed, initialTargetCount), total: initialTargetCount)
					}
					while self.inFlightIndices.count < Self.concurrency, !self.pendingQueue.isEmpty {
						let next = self.pendingQueue.removeFirst()
						self.inFlightIndices.insert(next)
						group.addTask { (next, try? await fetch(source.oid, next)) }
					}
					if index == initialCenter, let elements, !elements.isEmpty, completed < initialTargetCount {
						await self.showNearby(elements)
						if Task.isCancelled {
							group.cancelAll()
							break
						}
					}
				}
			}
			guard !Task.isCancelled else { return }
			let merged = await Self.merged(self.loadedSegments)
			guard !Task.isCancelled else { return }
			self.liveElements = merged
			self.isLoadingMore = false
			self.phase = self.loadedSegments.isEmpty && failures > 0 ? .failed : .ready
			self.loadTask = nil
			if self.historyDate == nil { self.rebuild() }
			if !self.pendingQueue.isEmpty {
				self.enqueueSegments([], center: nil, isInitialWindow: false, windowCount: self.pendingQueue.count)
			}
		}
	}

	private func showNearby(_ elements: [DanmakuElem]) async {
		let nearby = await Self.merged([1: elements])
		guard !Task.isCancelled else { return }
		liveElements = nearby
		if historyDate == nil { rebuild() }
	}

	@concurrent private static func merged(_ segments: [Int: [DanmakuElem]]) async -> [DanmakuElem] {
		let trace = FeedPerformanceSignposts.start("DanmakuMerge")
		defer { FeedPerformanceSignposts.finish("DanmakuMerge", trace) }
		return merge(segments.keys.sorted().flatMap { segments[$0] ?? [] })
	}

	func retry() {
		loadTask?.cancel()
		loadTask = nil
		pendingQueue.removeAll()
		inFlightIndices.removeAll()
		loadedSegments.removeAll()
		lastWindowCenter = nil
		isLoadingMore = false
		load(near: lastRequestedTime)
	}

	func cancel() {
		filterTask?.cancel()
		filterTask = nil
		filtering = false
		loadTask?.cancel()
		loadTask = nil
		pendingQueue.removeAll()
		inFlightIndices.removeAll()
		isLoadingMore = false
		historyTask?.cancel()
		historyTask = nil
	}

	/// Days with archived danmaku for `month` (`yyyy-MM`), cached per month.
	func availableDates(month: String) async -> [String] {
		if let cached = historyDates[month] { return cached }
		guard let source, canBrowseHistory else { return [] }
		let dates = (try? await DanmakuAPI.historyDates(oid: source.oid, month: month)) ?? []
		historyDates[month] = dates
		return dates
	}

	func selectHistory(date: String?) {
		historyTask?.cancel()
		guard let date else {
			historyTask = nil
			isLoadingHistory = false
			historyDate = nil
			historyElements = []
			onHistoryApplied?(nil, nil)
			rebuild()
			return
		}
		guard let source, canBrowseHistory else { return }
		isLoadingHistory = true
		let fetch = fetchHistory
		historyTask = Task { @MainActor [weak self] in
			let elements = try? await fetch(source.oid, date)
			guard !Task.isCancelled, let self else { return }
			guard let elements else {
				self.isLoadingHistory = false
				self.historyTask = nil
				AppNoticeCenter.shared.showError(String(localized: "Failed to load history danmaku"))
				return
			}
			let merged = await Self.merged([1: elements])
			guard !Task.isCancelled else { return }
			self.historyTask = nil
			self.isLoadingHistory = false
			self.historyElements = merged
			self.historyDate = date
			self.onHistoryApplied?(self.historyElements, date)
			self.rebuild()
		}
	}

	private var cachedPreferences: DanmakuRenderPreferences = .load()

	func isBlocked(_ elem: DanmakuElem, preferences: DanmakuRenderPreferences? = nil) -> Bool {
		let resolved = preferences ?? cachedPreferences
		return resolved.blocks(elem.listText) || resolved.blocksSender(elem.midHash)
	}

	func rebuild() {
		let base = historyDate == nil ? liveElements : historyElements
		let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
		let preferences = DanmakuRenderPreferences.load()
		cachedPreferences = preferences
		filterTask?.cancel()
		filterTask = nil
		let includeBlocked = showsBlocked
		filtering = base.count > 128
		if !filtering {
			setRows(Self.filtered(base, term: term, all: includeBlocked, preferences: preferences))
			return
		}
		filterTask = Task { [weak self] in
			let next = await Self.filterPool(base, term: term, all: includeBlocked, preferences: preferences)
			guard !Task.isCancelled, let self else { return }
			self.setRows(next)
			self.filtering = false
		}
	}

	private func setRows(_ next: [DanmakuElem]) {
		rows = next
		rowsRevision &+= 1
	}

	@concurrent private static func filterPool(_ base: [DanmakuElem], term: String, all: Bool,
											   preferences: DanmakuRenderPreferences) async -> [DanmakuElem] {
		filtered(base, term: term, all: all, preferences: preferences)
	}

	private nonisolated static func filtered(_ base: [DanmakuElem], term: String, all: Bool,
											preferences: DanmakuRenderPreferences) -> [DanmakuElem] {
		if term.isEmpty, all { return base }
		var filtered: [DanmakuElem] = []
		for elem in base {
			if Task.isCancelled { return [] }
			let text = elem.listText
			guard term.isEmpty || text.localizedStandardContains(term) else { continue }
			if all || (!preferences.blocks(text) && !preferences.blocksSender(elem.midHash)) {
				filtered.append(elem)
			}
		}
		return filtered
	}

	/// Index of the last row at or before `time`, for follow-playback scrolling.
	func rowIndex(at time: TimeInterval) -> Int? {
		guard !rows.isEmpty else { return nil }
		var low = 0
		var high = rows.count
		while low < high {
			let mid = (low + high) / 2
			if rows[mid].progress <= time { low = mid + 1 } else { high = mid }
		}
		return max(0, low - 1)
	}

	nonisolated static func merge(_ elements: [DanmakuElem]) -> [DanmakuElem] {
		var seen = Set<String>()
		var unique: [DanmakuElem] = []
		unique.reserveCapacity(elements.count)
		for elem in elements where elem.renderKind != .unsupported {
			if Task.isCancelled { return [] }
			if let key = elem.identityKey, !seen.insert(key).inserted { continue }
			unique.append(elem)
		}
		unique.sort { $0.progress < $1.progress }
		return unique
	}
}

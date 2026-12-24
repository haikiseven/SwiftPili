import Foundation
import Observation
import QuartzCore
import UIKit

enum WatchKind: String, CaseIterable, Codable, Sendable {
	case video, bangumi, live, offline

	var localizedTitle: String {
		switch self {
		case .video: String(localized: "Videos")
		case .bangumi: String(localized: "Anime & Series")
		case .live: String(localized: "Live")
		case .offline: String(localized: "Offline")
		}
	}

	var symbol: String {
		switch self {
		case .video: "play.rectangle"
		case .bangumi: "tv"
		case .live: "dot.radiowaves.left.and.right"
		case .offline: "arrow.down.circle"
		}
	}
}

enum WatchLimitAction: String, CaseIterable, Sendable {
	case remind, pause

	var localizedTitle: String {
		switch self {
		case .remind: String(localized: "Remind Only")
		case .pause: String(localized: "Pause Playback")
		}
	}
}

/// Local-only daily watch time, aggregated per day, content type, creator/series and hour.
@MainActor
@Observable
final class WatchTimeStore {
	static let shared = WatchTimeStore(deferDiskLoad: true)

	static let limitKey = "watch_time_daily_limit_minutes"
	static let actionKey = "watch_time_limit_action"
	static let limitChoices = [0, 30, 60, 90, 120, 180, 240]
	static let snoozeSeconds: TimeInterval = 15 * 60
	private static let retentionDays = 90
	static let flushInterval: CFTimeInterval = 10

	struct SubjectTally: Codable, Equatable, Sendable {
		var title: String
		var seconds: Double
	}

	struct DayRecord: Codable, Equatable, Sendable {
		var day: String
		var seconds: Double = 0
		var kinds: [String: Double] = [:]
		var subjects: [String: SubjectTally] = [:]
		var hours: [Double] = Array(repeating: 0, count: 24)
	}

	private(set) var days: [String: DayRecord]
	var dailyLimitMinutes: Int {
		didSet {
			defaults.set(dailyLimitMinutes, forKey: Self.limitKey)
			nextLimitCheckpoint = nil
		}
	}
	var limitAction: WatchLimitAction { didSet { defaults.set(limitAction.rawValue, forKey: Self.actionKey) } }

	@ObservationIgnored var lastTick: CFTimeInterval?
	@ObservationIgnored private var pending: [PendingKey: Double] = [:]
	@ObservationIgnored private var lastFlush: CFTimeInterval = CACurrentMediaTime()
	@ObservationIgnored private var nextLimitCheckpoint: (day: String, seconds: Double)?
	@ObservationIgnored private var dirty = false
	@ObservationIgnored private var lastSave: CFTimeInterval = 0
	@ObservationIgnored private let defaults: UserDefaults
	@ObservationIgnored private let fileURL: URL?
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var clearedBeforeLoad = false
	@ObservationIgnored private var calendar = Calendar(identifier: .gregorian)

	init(
		defaults: UserDefaults = .standard,
		fileURL: URL? = WatchTimeStore.defaultFileURL,
		deferDiskLoad: Bool = false
	) {
		self.defaults = defaults
		self.fileURL = fileURL
		dailyLimitMinutes = defaults.integer(forKey: Self.limitKey)
		limitAction = defaults.string(forKey: Self.actionKey).flatMap(WatchLimitAction.init(rawValue:)) ?? .remind
		if deferDiskLoad, let fileURL {
			days = [:]
			loadTask = Task { @MainActor [weak self] in
				let loaded = await Self.readDaysFromDisk(url: fileURL)
				guard let self else { return }
				self.loadTask = nil
				if !self.clearedBeforeLoad, !loaded.isEmpty {
					self.mergeLoadedDays(loaded)
				}
				if self.dirty {
					self.save(force: true)
				}
			}
		} else {
			days = fileURL.flatMap { try? Data(contentsOf: $0) }
				.flatMap { try? JSONDecoder().decode([String: DayRecord].self, from: $0) } ?? [:]
		}
		if fileURL != nil {
			NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
												   queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					self?.flush()
					self?.save(force: true)
				}
			}
		}
	}

	func waitForInitialLoad() async {
		await loadTask?.value
	}

	@concurrent private static func readDaysFromDisk(url: URL) async -> [String: DayRecord] {
		(try? Data(contentsOf: url))
			.flatMap { try? JSONDecoder().decode([String: DayRecord].self, from: $0) } ?? [:]
	}

	private func mergeLoadedDays(_ loaded: [String: DayRecord]) {
		var merged = loaded
		for (key, live) in days {
			if var existing = merged[key] {
				existing.seconds += live.seconds
				for (kind, sec) in live.kinds {
					existing.kinds[kind, default: 0] += sec
				}
				for (subjectKey, tally) in live.subjects {
					var cur = existing.subjects[subjectKey] ?? SubjectTally(title: tally.title, seconds: 0)
					if !tally.title.isEmpty { cur.title = tally.title }
					cur.seconds += tally.seconds
					existing.subjects[subjectKey] = cur
				}
				for i in 0..<min(existing.hours.count, live.hours.count) {
					existing.hours[i] += live.hours[i]
				}
				merged[key] = existing
			} else {
				merged[key] = live
			}
		}
		days = merged
	}

	nonisolated static var defaultFileURL: URL? {
		FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
			.appendingPathComponent("watch-time-v1.json")
	}

	func dayKey(for date: Date) -> String {
		let parts = calendar.dateComponents([.year, .month, .day], from: date)
		return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
	}

	// MARK: Recording

	private struct PendingKey: Hashable {
		let kind: WatchKind
		let subject: PlaybackMemoryStore.Subject?
	}

	/// Playback-tick hot path: O(1) accumulation without touching observed state. Returns true
	/// when the batch was flushed into `days` (at most every `flushInterval` seconds).
	@discardableResult
	func accrue(_ seconds: TimeInterval, kind: WatchKind, subject: PlaybackMemoryStore.Subject?,
				now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
		guard seconds > 0, seconds.isFinite else { return false }
		pending[PendingKey(kind: kind, subject: subject), default: 0] += seconds
		guard now - lastFlush >= Self.flushInterval else { return false }
		flush()
		return true
	}

	func flush(at date: Date = .now) {
		lastFlush = CACurrentMediaTime()
		guard !pending.isEmpty else { return }
		let batch = pending
		pending.removeAll(keepingCapacity: true)
		for (key, seconds) in batch { record(seconds, kind: key.kind, subject: key.subject, at: date) }
	}

	func record(_ seconds: TimeInterval, kind: WatchKind, subject: PlaybackMemoryStore.Subject?, at date: Date = .now) {
		guard seconds > 0, seconds.isFinite else { return }
		let key = dayKey(for: date)
		var record = days[key] ?? DayRecord(day: key)
		record.seconds += seconds
		record.kinds[kind.rawValue, default: 0] += seconds
		if let subject {
			var tally = record.subjects[subject.key] ?? SubjectTally(title: subject.title, seconds: 0)
			tally.title = subject.title.isEmpty ? tally.title : subject.title
			tally.seconds += seconds
			record.subjects[subject.key] = tally
		}
		let hour = calendar.component(.hour, from: date)
		if record.hours.indices.contains(hour) { record.hours[hour] += seconds }
		days[key] = record
		dirty = true
		save(force: false)
	}

	/// Returns true once each time today's total crosses the limit (then every 15 minutes).
	func consumeLimitCrossing(at date: Date = .now) -> Bool {
		guard dailyLimitMinutes > 0 else { return false }
		let key = dayKey(for: date)
		let total = days[key]?.seconds ?? 0
		let threshold = nextLimitCheckpoint.flatMap { $0.day == key ? $0.seconds : nil }
			?? Double(dailyLimitMinutes * 60)
		guard total >= threshold else { return false }
		nextLimitCheckpoint = (key, total + Self.snoozeSeconds)
		return true
	}

	func clear() {
		if loadTask != nil { clearedBeforeLoad = true }
		pending.removeAll()
		days.removeAll()
		nextLimitCheckpoint = nil
		dirty = true
		save(force: true)
	}

	func save(force: Bool) {
		guard dirty, let fileURL, loadTask == nil else { return }
		let now = CACurrentMediaTime()
		guard force || now - lastSave > 30 else { return }
		lastSave = now
		dirty = false
		let cutoff = dayKey(for: Date(timeIntervalSinceNow: -Double(Self.retentionDays) * 86_400))
		days = days.filter { $0.key >= cutoff }
		let snapshot = days
		Task.detached(priority: .utility) {
			guard let data = try? JSONEncoder().encode(snapshot) else { return }
			try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
													 withIntermediateDirectories: true)
			try? data.write(to: fileURL, options: .atomic)
		}
	}

	// MARK: Queries

	func today(_ date: Date = .now) -> DayRecord {
		days[dayKey(for: date)] ?? DayRecord(day: dayKey(for: date))
	}

	/// Oldest first, including empty days.
	func recentDays(_ count: Int, endingAt date: Date = .now) -> [DayRecord] {
		(0 ..< count).reversed().compactMap { offset in
			calendar.date(byAdding: .day, value: -offset, to: date).map { day in
				days[dayKey(for: day)] ?? DayRecord(day: dayKey(for: day))
			}
		}
	}

	func topSubjects(in records: [DayRecord], limit: Int = 5) -> [SubjectTally] {
		var merged: [String: SubjectTally] = [:]
		for record in records {
			for (key, tally) in record.subjects {
				merged[key, default: SubjectTally(title: tally.title, seconds: 0)].seconds += tally.seconds
			}
		}
		return Array(merged.values.sorted { $0.seconds > $1.seconds }.prefix(limit))
	}

	func kindTotals(in records: [DayRecord]) -> [(kind: WatchKind, seconds: Double)] {
		WatchKind.allCases.compactMap { kind in
			let total = records.reduce(0) { $0 + ($1.kinds[kind.rawValue] ?? 0) }
			return total > 0 ? (kind, total) : nil
		}
	}

	static func formatted(_ seconds: Double) -> String {
		let formatter = DateComponentsFormatter()
		formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
		formatter.unitsStyle = .abbreviated
		formatter.zeroFormattingBehavior = .dropAll
		return formatter.string(from: max(60, seconds.rounded())) ?? "0"
	}
}

extension PlayerViewModel {
	var watchKind: WatchKind {
		switch mode {
		case .live: .live
		case .offline: .offline
		case .vod: if case .pgc = currentSource { .bangumi } else { .video }
		}
	}

	/// Accrues wall-clock watch time from the playback tick and enforces the daily limit.
	func noteWatchTime(now: CFTimeInterval = CACurrentMediaTime()) {
		let store = WatchTimeStore.shared
		guard isPlaying, !isBuffering, reversePlayback == nil else {
			store.lastTick = nil
			return
		}
		defer { store.lastTick = now }
		guard let last = store.lastTick else { return }
		let delta = now - last
		guard delta > 0, delta <= 2.5,
			  store.accrue(delta, kind: watchKind, subject: playbackMemorySubject, now: now),
			  store.consumeLimitCrossing() else { return }
		let total = WatchTimeStore.formatted(store.today().seconds)
		switch store.limitAction {
		case .remind:
			showNotice(String(localized: "You've watched \(total) today. Time for a break?"), duration: 5)
		case .pause:
			pause()
			showNotice(String(localized: "Daily limit reached (\(total)). Playback paused; resuming allows 15 more minutes."),
					   duration: 6)
		}
	}
}

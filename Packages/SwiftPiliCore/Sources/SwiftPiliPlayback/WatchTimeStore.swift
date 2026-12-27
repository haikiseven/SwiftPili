import Foundation
import Observation
import QuartzCore
import UIKit

public enum WatchKind: String, CaseIterable, Codable, Sendable {
	case video, bangumi, live, offline

	public var localizedTitle: String {
		switch self {
		case .video: String(localized: "Videos")
		case .bangumi: String(localized: "Anime & Series")
		case .live: String(localized: "Live")
		case .offline: String(localized: "Offline")
		}
	}

	public var symbol: String {
		switch self {
		case .video: "play.rectangle"
		case .bangumi: "tv"
		case .live: "dot.radiowaves.left.and.right"
		case .offline: "arrow.down.circle"
		}
	}
}

public enum WatchLimitAction: String, CaseIterable, Sendable {
	case remind, pause

	public var localizedTitle: String {
		switch self {
		case .remind: String(localized: "Remind Only")
		case .pause: String(localized: "Pause Playback")
		}
	}
}

/// Local-only daily watch time, aggregated per day, content type, creator/series and hour.
@MainActor
@Observable
public final class WatchTimeStore {
	public static let shared = WatchTimeStore(deferDiskLoad: true)

	public static let limitKey = "watch_time_daily_limit_minutes"
	public static let actionKey = "watch_time_limit_action"
	public static let limitChoices = [0, 30, 60, 90, 120, 180, 240]
	public static let snoozeSeconds: TimeInterval = 15 * 60
	private static let retentionDays = 90
	public static let flushInterval: CFTimeInterval = 10

	public struct SubjectTally: Codable, Equatable, Sendable {
		public var title: String
		public var seconds: Double

		public init(title: String, seconds: Double) {
			self.title = title
			self.seconds = seconds
		}
	}

	public struct DayRecord: Codable, Equatable, Sendable {
		public var day: String
		public var seconds: Double = 0
		public var kinds: [String: Double] = [:]
		public var subjects: [String: SubjectTally] = [:]
		public var hours: [Double] = Array(repeating: 0, count: 24)

		public init(
			day: String,
			seconds: Double = 0,
			kinds: [String: Double] = [:],
			subjects: [String: SubjectTally] = [:],
			hours: [Double] = Array(repeating: 0, count: 24)
		) {
			self.day = day
			self.seconds = seconds
			self.kinds = kinds
			self.subjects = subjects
			self.hours = hours
		}
	}

	public private(set) var days: [String: DayRecord]
	public var dailyLimitMinutes: Int {
		didSet {
			defaults.set(dailyLimitMinutes, forKey: Self.limitKey)
			nextLimitCheckpoint = nil
		}
	}
	public var limitAction: WatchLimitAction { didSet { defaults.set(limitAction.rawValue, forKey: Self.actionKey) } }

	@ObservationIgnored public var lastTick: CFTimeInterval?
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

	public init(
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

	public func waitForInitialLoad() async {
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

	public nonisolated static var defaultFileURL: URL? {
		#if os(tvOS)
		let directory: FileManager.SearchPathDirectory = .cachesDirectory
		#else
		let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
		#endif
		return FileManager.default.urls(for: directory, in: .userDomainMask).first?
			.appendingPathComponent("watch-time-v1.json")
	}

	public func dayKey(for date: Date) -> String {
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
	public func accrue(_ seconds: TimeInterval, kind: WatchKind, subject: PlaybackMemoryStore.Subject?,
				now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
		guard seconds > 0, seconds.isFinite else { return false }
		pending[PendingKey(kind: kind, subject: subject), default: 0] += seconds
		guard now - lastFlush >= Self.flushInterval else { return false }
		flush()
		return true
	}

	public func flush(at date: Date = .now) {
		lastFlush = CACurrentMediaTime()
		guard !pending.isEmpty else { return }
		let batch = pending
		pending.removeAll(keepingCapacity: true)
		for (key, seconds) in batch { record(seconds, kind: key.kind, subject: key.subject, at: date) }
	}

	public func record(_ seconds: TimeInterval, kind: WatchKind, subject: PlaybackMemoryStore.Subject?, at date: Date = .now) {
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
	public func consumeLimitCrossing(at date: Date = .now) -> Bool {
		guard dailyLimitMinutes > 0 else { return false }
		let key = dayKey(for: date)
		let total = days[key]?.seconds ?? 0
		let threshold = nextLimitCheckpoint.flatMap { $0.day == key ? $0.seconds : nil }
			?? Double(dailyLimitMinutes * 60)
		guard total >= threshold else { return false }
		nextLimitCheckpoint = (key, total + Self.snoozeSeconds)
		return true
	}

	public func clear() {
		if loadTask != nil { clearedBeforeLoad = true }
		pending.removeAll()
		days.removeAll()
		nextLimitCheckpoint = nil
		dirty = true
		save(force: true)
	}

	public func save(force: Bool) {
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

	public func today(_ date: Date = .now) -> DayRecord {
		days[dayKey(for: date)] ?? DayRecord(day: dayKey(for: date))
	}

	/// Oldest first, including empty days.
	public func recentDays(_ count: Int, endingAt date: Date = .now) -> [DayRecord] {
		(0 ..< count).reversed().compactMap { offset in
			calendar.date(byAdding: .day, value: -offset, to: date).map { day in
				days[dayKey(for: day)] ?? DayRecord(day: dayKey(for: day))
			}
		}
	}

	public func topSubjects(in records: [DayRecord], limit: Int = 5) -> [SubjectTally] {
		var merged: [String: SubjectTally] = [:]
		for record in records {
			for (key, tally) in record.subjects {
				merged[key, default: SubjectTally(title: tally.title, seconds: 0)].seconds += tally.seconds
			}
		}
		return Array(merged.values.sorted { $0.seconds > $1.seconds }.prefix(limit))
	}

	public func kindTotals(in records: [DayRecord]) -> [(kind: WatchKind, seconds: Double)] {
		WatchKind.allCases.compactMap { kind in
			let total = records.reduce(0) { $0 + ($1.kinds[kind.rawValue] ?? 0) }
			return total > 0 ? (kind, total) : nil
		}
	}

	public static func formatted(_ seconds: Double) -> String {
		let formatter = DateComponentsFormatter()
		formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
		formatter.unitsStyle = .abbreviated
		formatter.zeroFormattingBehavior = .dropAll
		return formatter.string(from: max(60, seconds.rounded())) ?? "0"
	}
}

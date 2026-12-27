import Foundation
import Observation

public enum PlaybackMemoryMode: String, CaseIterable, Sendable {
	case off
	case manual
	case automatic

	public static let defaultsKey = "playback_memory_mode"

	public var localizedTitle: String {
		switch self {
		case .off: String(localized: "Off")
		case .manual: String(localized: "Saved Only")
		case .automatic: String(localized: "Remember Automatically")
		}
	}
}

/// Per-creator (UGC) and per-series (PGC) playback speed and quality preferences.
@MainActor
@Observable
public final class PlaybackMemoryStore {
	public static let shared = PlaybackMemoryStore()

	public static let rulesKey = "playback_memory_rules_v1"
	public static let qualityKey = "playback_memory_includes_quality"
	private static let subjectLimit = 400

	public struct Subject: Equatable, Hashable, Sendable {
		public let key: String
		public let title: String

		public init(key: String, title: String) {
			self.key = key
			self.title = title
		}

		public static func uploader(mid: Int, name: String) -> Self { .init(key: "up:\(mid)", title: name) }
		public static func season(id: Int, title: String) -> Self { .init(key: "season:\(id)", title: title) }
	}

	public struct Rule: Codable, Equatable, Sendable {
		public var title: String
		public var speed: Float?
		public var quality: Int?
		public var updatedAt: Date

		public init(title: String, speed: Float? = nil, quality: Int? = nil, updatedAt: Date = .now) {
			self.title = title
			self.speed = speed
			self.quality = quality
			self.updatedAt = updatedAt
		}
	}

	public var mode: PlaybackMemoryMode { didSet { defaults.set(mode.rawValue, forKey: PlaybackMemoryMode.defaultsKey) } }
	public var includesQuality: Bool { didSet { defaults.set(includesQuality, forKey: Self.qualityKey) } }
	public private(set) var rules: [String: Rule]
	@ObservationIgnored public var onUploaderNoted: (@MainActor (_ aid: Int) -> Void)?
	@ObservationIgnored private var subjectsByAid: [Int: Subject] = [:]
	@ObservationIgnored private var subjectsByEpisode: [Int: Subject] = [:]
	/// Global speed to restore once playback leaves a remembered subject.
	@ObservationIgnored public var baselineRate: Float?
	@ObservationIgnored public var appliedKey: String?
	@ObservationIgnored private let defaults: UserDefaults

	public init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		mode = defaults.string(forKey: PlaybackMemoryMode.defaultsKey).flatMap(PlaybackMemoryMode.init(rawValue:)) ?? .manual
		includesQuality = defaults.object(forKey: Self.qualityKey) as? Bool ?? true
		rules = defaults.data(forKey: Self.rulesKey)
			.flatMap { try? JSONDecoder().decode([String: Rule].self, from: $0) } ?? [:]
	}

	// MARK: Subject resolution

	public func noteUploader(aid: Int, mid: Int, name: String) {
		guard aid > 0, mid > 0 else { return }
		trim(&subjectsByAid)
		let subject = Subject.uploader(mid: mid, name: name)
		guard subjectsByAid[aid] != subject else { return }
		subjectsByAid[aid] = subject
		onUploaderNoted?(aid)
	}

	public func noteSeason(id: Int, title: String, episodeIDs: [Int]) {
		guard id > 0 else { return }
		trim(&subjectsByEpisode)
		let subject = Subject.season(id: id, title: title)
		for episode in episodeIDs where episode > 0 { subjectsByEpisode[episode] = subject }
	}

	public func subject(aid: Int?, episodeID: Int?) -> Subject? {
		if let episodeID, let subject = subjectsByEpisode[episodeID] { return subject }
		return aid.flatMap { subjectsByAid[$0] }
	}

	// MARK: Rules

	public func rule(for subject: Subject?) -> Rule? {
		guard mode != .off, let subject else { return nil }
		return rules[subject.key]
	}

	public func save(_ subject: Subject, speed: Float?, quality: Int?) {
		let validSpeed = speed.flatMap { $0 > 0 ? $0 : nil }
		guard validSpeed != nil || quality != nil else { return }
		rules[subject.key] = Rule(title: subject.title, speed: validSpeed, quality: includesQuality ? quality : nil,
								  updatedAt: .now)
		persist()
	}

	/// Automatic mode records the last speed a person picked for the subject.
	public func recordUserSpeed(_ speed: Float, for subject: Subject?) {
		guard mode == .automatic, let subject, speed > 0 else { return }
		var rule = rules[subject.key] ?? Rule(title: subject.title, updatedAt: .now)
		rule.title = subject.title
		rule.speed = speed
		rule.updatedAt = .now
		rules[subject.key] = rule
		appliedKey = subject.key
		persist()
	}

	public func forget(_ subject: Subject) {
		guard rules.removeValue(forKey: subject.key) != nil else { return }
		persist()
	}

	public func forgetAll() {
		guard !rules.isEmpty else { return }
		rules.removeAll()
		persist()
	}

	/// Quality only overrides the default on Wi-Fi; the cellular cap always wins.
	public func preferredQuality(for subject: Subject?, network: NetworkType) -> Int? {
		guard includesQuality, network == .wifi else { return nil }
		return rule(for: subject)?.quality
	}

	private func persist() {
		if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.rulesKey) }
	}

	private func trim(_ table: inout [Int: Subject]) {
		if table.count >= Self.subjectLimit { table.removeAll(keepingCapacity: true) }
	}
}

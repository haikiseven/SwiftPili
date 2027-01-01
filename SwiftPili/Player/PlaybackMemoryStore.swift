import Foundation
import Observation

enum PlaybackMemoryMode: String, CaseIterable, Sendable {
	case off
	case manual
	case automatic

	static let defaultsKey = "playback_memory_mode"

	var localizedTitle: String {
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
final class PlaybackMemoryStore {
	static let shared = PlaybackMemoryStore()

	nonisolated static let rulesKey = "playback_memory_rules_v1"
	nonisolated static let qualityKey = "playback_memory_includes_quality"
	private static let subjectLimit = 400
	private static let ruleLimit = 500
	private static let persistQueue = DispatchQueue(label: "com.swiftpili.playbackMemory.persist", qos: .utility)

	struct Subject: Equatable, Hashable, Sendable {
		let key: String
		let title: String

		static func uploader(mid: Int, name: String) -> Self { .init(key: "up:\(mid)", title: name) }
		static func season(id: Int, title: String) -> Self { .init(key: "season:\(id)", title: title) }
	}

	struct Rule: Codable, Equatable, Sendable {
		var title: String
		var speed: Float?
		var quality: Int?
		var updatedAt: Date
	}

	var mode: PlaybackMemoryMode { didSet { defaults.set(mode.rawValue, forKey: PlaybackMemoryMode.defaultsKey) } }
	var includesQuality: Bool { didSet { defaults.set(includesQuality, forKey: Self.qualityKey) } }
	private(set) var rules: [String: Rule]
	@ObservationIgnored private var subjectsByAid: [Int: Subject] = [:]
	@ObservationIgnored private var subjectsByEpisode: [Int: Subject] = [:]
	/// Global speed to restore once playback leaves a remembered subject.
	@ObservationIgnored var baselineRate: Float?
	@ObservationIgnored var appliedKey: String?
	@ObservationIgnored private let defaults: UserDefaults

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		mode = defaults.string(forKey: PlaybackMemoryMode.defaultsKey).flatMap(PlaybackMemoryMode.init(rawValue:)) ?? .manual
		includesQuality = defaults.object(forKey: Self.qualityKey) as? Bool ?? true
		rules = defaults.data(forKey: Self.rulesKey)
			.flatMap { try? JSONDecoder().decode([String: Rule].self, from: $0) } ?? [:]
	}

	// MARK: Subject resolution

	func noteUploader(aid: Int, mid: Int, name: String) {
		guard aid > 0, mid > 0 else { return }
		trim(&subjectsByAid)
		let subject = Subject.uploader(mid: mid, name: name)
		guard subjectsByAid[aid] != subject else { return }
		subjectsByAid[aid] = subject
		// Metadata can arrive after playback started (queue advance, deep links).
		if let player = PlayerViewModel.existingShared, player.currentAid == aid { player.applyPlaybackMemory() }
	}

	func noteSeason(id: Int, title: String, episodeIDs: [Int]) {
		guard id > 0 else { return }
		trim(&subjectsByEpisode)
		let subject = Subject.season(id: id, title: title)
		for episode in episodeIDs where episode > 0 { subjectsByEpisode[episode] = subject }
	}

	func subject(aid: Int?, episodeID: Int?) -> Subject? {
		if let episodeID, let subject = subjectsByEpisode[episodeID] { return subject }
		return aid.flatMap { subjectsByAid[$0] }
	}

	// MARK: Rules

	func rule(for subject: Subject?) -> Rule? {
		guard mode != .off, let subject else { return nil }
		return rules[subject.key]
	}

	func save(_ subject: Subject, speed: Float?, quality: Int?) {
		let validSpeed = speed.flatMap { $0 > 0 ? $0 : nil }
		guard validSpeed != nil || quality != nil else { return }
		rules[subject.key] = Rule(title: subject.title, speed: validSpeed, quality: includesQuality ? quality : nil,
								  updatedAt: .now)
		evictRulesIfNeeded()
		persist()
	}

	/// Automatic mode records the last speed a person picked for the subject.
	func recordUserSpeed(_ speed: Float, for subject: Subject?) {
		guard mode == .automatic, let subject, speed > 0 else { return }
		var rule = rules[subject.key] ?? Rule(title: subject.title, updatedAt: .now)
		rule.title = subject.title
		rule.speed = speed
		rule.updatedAt = .now
		rules[subject.key] = rule
		appliedKey = subject.key
		evictRulesIfNeeded()
		persist()
	}

	func forget(_ subject: Subject) {
		guard rules.removeValue(forKey: subject.key) != nil else { return }
		persist()
	}

	func forgetAll() {
		guard !rules.isEmpty else { return }
		rules.removeAll()
		persist()
	}

	/// Quality only overrides the default on Wi-Fi; the cellular cap always wins.
	func preferredQuality(for subject: Subject?, network: NetworkType) -> Int? {
		guard includesQuality, network == .wifi else { return nil }
		return rule(for: subject)?.quality
	}

	private func evictRulesIfNeeded() {
		guard rules.count > Self.ruleLimit else { return }
		let overflow = rules.count - Self.ruleLimit
		let oldest = rules.sorted { $0.value.updatedAt < $1.value.updatedAt }.prefix(overflow).map(\.key)
		for key in oldest { rules.removeValue(forKey: key) }
	}

	private func persist() {
		let snapshot = rules
		if defaults === UserDefaults.standard {
			Self.persistQueue.async {
				if let data = try? JSONEncoder().encode(snapshot) {
					UserDefaults.standard.set(data, forKey: Self.rulesKey)
				}
			}
		} else if let data = try? JSONEncoder().encode(snapshot) {
			defaults.set(data, forKey: Self.rulesKey)
		}
	}

	private func trim(_ table: inout [Int: Subject]) {
		if table.count >= Self.subjectLimit { table.removeAll(keepingCapacity: true) }
	}
}

extension PlayerViewModel {
	var playbackMemorySubject: PlaybackMemoryStore.Subject? {
		let episode: Int? = if case .pgc(let id) = currentSource { id } else { nil }
		return PlaybackMemoryStore.shared.subject(aid: currentAid, episodeID: episode)
	}

	var playbackMemoryQuality: Int? {
		PlaybackMemoryStore.shared.preferredQuality(for: playbackMemorySubject, network: Self.currentNetwork)
	}

	/// Applies the subject's remembered speed, restoring the global speed for subjects without one.
	func applyPlaybackMemory() {
		guard mode.supportsPlaybackRate, reversePlayback == nil, !isHoldFastForwarding else { return }
		let store = PlaybackMemoryStore.shared
		let subject = playbackMemorySubject
		if let speed = store.rule(for: subject)?.speed, let subject {
			if store.appliedKey == nil { store.baselineRate = playbackRate }
			store.appliedKey = subject.key
			if abs(playbackRate - speed) > 0.001 { setRate(speed, flushPipeline: true) }
		} else if store.appliedKey != nil {
			store.appliedKey = nil
			if let baseline = store.baselineRate, abs(playbackRate - baseline) > 0.001 {
				setRate(baseline, flushPipeline: true)
			}
			store.baselineRate = nil
		}
	}

	/// Called by user-facing speed controls (menu, keyboard) only.
	func noteUserChosenPlaybackRate(_ rate: Float) {
		guard rate > 0 else { return }
		let store = PlaybackMemoryStore.shared
		store.recordUserSpeed(rate, for: playbackMemorySubject)
		if store.appliedKey == nil { store.baselineRate = nil }
	}
}

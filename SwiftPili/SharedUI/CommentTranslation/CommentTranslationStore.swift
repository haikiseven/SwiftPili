import Foundation
import Observation

enum CommentTranslationDisplayMode: String, CaseIterable, Sendable {
	case bilingual
	case replace

	var localizedTitle: String {
		switch self {
		case .bilingual: String(localized: "Bilingual")
		case .replace: String(localized: "Replace Original")
		}
	}
}

enum CommentTranslationScope: String, CaseIterable, Sendable {
	case foreignOnly
	case all

	var localizedTitle: String {
		switch self {
		case .foreignOnly: String(localized: "Foreign Comments Only")
		case .all: String(localized: "All Comments")
		}
	}
}

enum CommentTranslationLanguage: String, CaseIterable, Sendable {
	case system
	case simplifiedChinese
	case traditionalChinese
	case english
	case japanese
	case korean

	var localizedTitle: String {
		switch self {
		case .system: String(localized: "Follow System")
		case .simplifiedChinese: "简体中文"
		case .traditionalChinese: "繁體中文"
		case .english: "English"
		case .japanese: "日本語"
		case .korean: "한국어"
		}
	}

	func locale(preferredLanguages: [String] = Locale.preferredLanguages) -> BiliGRPCLocale {
		switch self {
		case .simplifiedChinese: BiliGRPCLocale(language: "zh", region: "CN")
		case .traditionalChinese: BiliGRPCLocale(language: "zh", region: "TW")
		case .english: BiliGRPCLocale(language: "en", region: "US")
		case .japanese: BiliGRPCLocale(language: "ja", region: "JP")
		case .korean: BiliGRPCLocale(language: "ko", region: "KR")
		case .system: Self.resolveSystem(preferredLanguages).locale(preferredLanguages: [])
		}
	}

	static func resolveSystem(_ preferredLanguages: [String]) -> Self {
		for identifier in preferredLanguages {
			let lowered = identifier.lowercased()
			if lowered.hasPrefix("zh") {
				let traditional = lowered.contains("hant") || lowered.hasSuffix("-tw") || lowered.hasSuffix("-hk")
					|| lowered.hasSuffix("-mo")
				return traditional ? .traditionalChinese : .simplifiedChinese
			}
			if lowered.hasPrefix("en") { return .english }
			if lowered.hasPrefix("ja") { return .japanese }
			if lowered.hasPrefix("ko") { return .korean }
		}
		return .simplifiedChinese
	}
}

enum CommentTranslationPreferenceKeys {
	static let enabled = "comment_translation_enabled"
	static let scope = "comment_translation_scope"
	static let displayMode = "comment_translation_display_mode"
	static let language = "comment_translation_language"
	static let autoTranslate = "comment_translation_auto"
}

@MainActor
@Observable
final class CommentTranslationStore {
	static let shared = CommentTranslationStore()

	typealias Keys = CommentTranslationPreferenceKeys

	/// `translation_switch` value Bilibili assigns to foreign or mixed-language replies.
	static let translatableSwitch = 2
	private static let batchLimit = 20
	private static let cacheLimit = 600

	enum Display: Hashable {
		case original
		case loading
		case translated(String)

		var text: String? {
			if case .translated(let text) = self { return text }
			return nil
		}
	}

	private struct ResultKey: Hashable {
		let rpid: Int
		let locale: String
	}

	private struct Subject: Hashable {
		let type: Int
		let oid: Int
	}

	var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Keys.enabled) } }
	var scope: CommentTranslationScope { didSet { defaults.set(scope.rawValue, forKey: Keys.scope) } }
	var displayMode: CommentTranslationDisplayMode {
		didSet { defaults.set(displayMode.rawValue, forKey: Keys.displayMode) }
	}
	var language: CommentTranslationLanguage {
		didSet {
			defaults.set(language.rawValue, forKey: Keys.language)
			guard oldValue != language else { return }
			generation &+= 1
			autoRequested.removeAll()
			manualRequests.removeAll()
			queue.removeAll()
			visible.removeAll()
			loading.removeAll()
			for row in rows.values { row.value?.revision &+= 1 }
		}
	}
	var autoTranslate: Bool { didSet { defaults.set(autoTranslate, forKey: Keys.autoTranslate) } }

	@Observable final class Row {
		fileprivate var revision = 0
	}

	private struct WeakRow {
		weak var value: Row?
	}

	@ObservationIgnored private var rows: [Int: WeakRow] = [:]
	@ObservationIgnored private var generation: UInt64 = 0
	@ObservationIgnored private var visible: Set<Int> = []
	@ObservationIgnored private var loading: Set<Int> = []

	func row(for id: Int) -> Row {
		if let existing = rows[id]?.value { return existing }
		if rows.count >= Self.cacheLimit { rows = rows.filter { $0.value.value != nil } }
		let result = Row()
		rows[id] = WeakRow(value: result)
		return result
	}

	private func publish(_ id: Int) {
		rows[id]?.value?.revision &+= 1
	}

	@ObservationIgnored private var results: [ResultKey: String?] = [:]
	@ObservationIgnored private var autoRequested: Set<Int> = []
	@ObservationIgnored private var manualRequests: Set<Int> = []
	@ObservationIgnored private var queue: [Subject: [Int]] = [:]
	@ObservationIgnored private var flushScheduled = false
	@ObservationIgnored private let defaults: UserDefaults
	@ObservationIgnored var translator: @Sendable (Int, Int, [Int], BiliGRPCLocale) async throws -> [Int: String] = {
		try await CommentTranslationAPI.translate(type: $0, oid: $1, rpids: $2, locale: $3)
	}

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
		scope = defaults.string(forKey: Keys.scope).flatMap(CommentTranslationScope.init(rawValue:)) ?? .foreignOnly
		displayMode = defaults.string(forKey: Keys.displayMode)
			.flatMap(CommentTranslationDisplayMode.init(rawValue:)) ?? .bilingual
		language = defaults.string(forKey: Keys.language).flatMap(CommentTranslationLanguage.init(rawValue:)) ?? .system
		autoTranslate = defaults.bool(forKey: Keys.autoTranslate)
	}

	private var localeID: String { language.locale().identifier }

	static func isForeign(_ comment: CommentResult.CommentItem) -> Bool {
		comment.replyControl?.translationSwitch == translatableSwitch
	}

	func offersButton(for comment: CommentResult.CommentItem) -> Bool {
		isEnabled && comment.oid != nil && (scope == .all || Self.isForeign(comment))
	}

	func canTranslate(_ comment: CommentResult.CommentItem) -> Bool {
		isEnabled && comment.oid != nil
	}

	/// Pure read; safe inside observation-tracked rendering.
	func display(for comment: CommentResult.CommentItem) -> Display {
		_ = rows[comment.rpid]?.value?.revision
		guard isEnabled, visible.contains(comment.rpid) else { return .original }
		if loading.contains(comment.rpid) { return .loading }
		guard let cached = results[ResultKey(rpid: comment.rpid, locale: localeID)], let text = cached else {
			return .original
		}
		return .translated(text)
	}

	func wantsAutomaticTranslation(_ comment: CommentResult.CommentItem) -> Bool {
		isEnabled && autoTranslate && comment.oid != nil && Self.isForeign(comment)
			&& !autoRequested.contains(comment.rpid)
	}

	func toggle(_ comment: CommentResult.CommentItem) {
		guard canTranslate(comment) else { return }
		if visible.contains(comment.rpid) {
			visible.remove(comment.rpid)
			publish(comment.rpid)
			return
		}
		show(comment, announceNoResult: true)
	}

	func requestAutomaticTranslation(_ comment: CommentResult.CommentItem) {
		guard wantsAutomaticTranslation(comment) else { return }
		autoRequested.insert(comment.rpid)
		show(comment, announceNoResult: false)
	}

	private func show(_ comment: CommentResult.CommentItem, announceNoResult: Bool) {
		guard let oid = comment.oid else { return }
		let key = ResultKey(rpid: comment.rpid, locale: localeID)
		defer { publish(comment.rpid) }
		if let cached = results[key] {
			if cached == nil {
				if announceNoResult { announceUnavailable() }
				return
			}
			visible.insert(comment.rpid)
			return
		}
		visible.insert(comment.rpid)
		guard !loading.contains(comment.rpid) else { return }
		loading.insert(comment.rpid)
		let subject = Subject(type: comment.type ?? 1, oid: oid)
		queue[subject, default: []].append(comment.rpid)
		if announceNoResult { manualRequests.insert(comment.rpid) }
		scheduleFlush()
	}

	private func scheduleFlush() {
		guard !flushScheduled else { return }
		flushScheduled = true
		Task { @MainActor [weak self] in
			try? await Task.sleep(for: .milliseconds(120))
			guard let self else { return }
			self.flushScheduled = false
			self.flush()
		}
	}

	private func flush() {
		let pending = queue
		queue.removeAll()
		let locale = language.locale()
		for (subject, rpids) in pending {
			for start in stride(from: 0, to: rpids.count, by: Self.batchLimit) {
				let batch = Array(rpids[start ..< min(start + Self.batchLimit, rpids.count)])
				request(batch, subject: subject, locale: locale)
			}
		}
	}

	private func request(_ rpids: [Int], subject: Subject, locale: BiliGRPCLocale, retry: Bool = false) {
		let translator = translator
		let generation = generation
		Task { @MainActor [weak self] in
			let outcome: Result<[Int: String], Error>
			do {
				outcome = .success(try await translator(subject.type, subject.oid, rpids, locale))
			} catch {
				outcome = .failure(error)
			}
			guard let self, generation == self.generation, locale.identifier == self.localeID else { return }
			if case .failure(let error) = outcome, !retry, BiliAPIRetryPolicy.isTransient(error) {
				let automatic = rpids.filter { !self.manualRequests.contains($0) && self.autoRequested.contains($0) }
				let other = rpids.filter { !automatic.contains($0) }
				if !other.isEmpty { self.finish(other, locale: locale, outcome: outcome) }
				guard !automatic.isEmpty else { return }
				do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
				guard generation == self.generation, locale.identifier == self.localeID else { return }
				let pending = automatic.filter {
					self.isEnabled && self.autoTranslate && self.visible.contains($0)
						&& (self.rows[$0] == nil || self.rows[$0]?.value != nil)
				}
				let expired = automatic.filter { !pending.contains($0) }
				if !expired.isEmpty { self.finish(expired, locale: locale, outcome: outcome) }
				if !pending.isEmpty { self.request(pending, subject: subject, locale: locale, retry: true) }
				return
			}
			self.finish(rpids, locale: locale, outcome: outcome)
		}
	}

	private func finish(_ rpids: [Int], locale: BiliGRPCLocale, outcome: Result<[Int: String], Error>) {
		defer { for id in rpids { publish(id) } }
		let manual = rpids.filter { manualRequests.contains($0) }
		manualRequests.subtract(rpids)
		guard locale.identifier == localeID else {
			loading.subtract(rpids)
			return
		}
		switch outcome {
		case .success(let translations):
			let overflow = results.count + rpids.count - Self.cacheLimit
			if overflow > 0 {
				let expired = results.keys.lazy.filter { key in
					key.locale != locale.identifier || self.rows[key.rpid]?.value == nil
				}.prefix(overflow)
				for key in Array(expired) {
					results.removeValue(forKey: key)
					if key.locale == locale.identifier {
						visible.remove(key.rpid)
						autoRequested.remove(key.rpid)
					}
				}
			}
			var unavailable = false
			for rpid in rpids {
				let text = translations[rpid]
				results[ResultKey(rpid: rpid, locale: locale.identifier)] = .some(text)
				if text == nil {
					visible.remove(rpid)
					if manual.contains(rpid) { unavailable = true }
				}
			}
			loading.subtract(rpids)
			if unavailable { announceUnavailable() }
		case .failure(let error):
			loading.subtract(rpids)
			visible.subtract(rpids)
			guard !manual.isEmpty, !BiliAPIRetryPolicy.isCancellation(error) else { return }
			PlayerLog.log("[CommentTranslation] request failed: \(error)")
			AppNoticeCenter.shared.showError(String(localized: "Translation failed"))
		}
	}

	private func announceUnavailable() {
		AppNoticeCenter.shared.show(String(localized: "Already in the target language"), style: .warning)
	}
}

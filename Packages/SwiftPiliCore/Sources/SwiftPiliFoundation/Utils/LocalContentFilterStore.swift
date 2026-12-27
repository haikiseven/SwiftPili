import Foundation
import Observation

// MARK: - Persisted Rule Models

public struct BlockedUPEntry: Codable, Sendable, Identifiable, Hashable {
	public let mid: Int
	public var name: String
	public var face: String?
	public let addedAt: Date

	public var id: Int { mid }

	public init(mid: Int, name: String, face: String? = nil, addedAt: Date = Date()) {
		self.mid = mid
		self.name = name
		self.face = face
		self.addedAt = addedAt
	}
}

public struct BlockedVideoEntry: Codable, Sendable, Identifiable, Hashable {
	public let id: String
	public let aid: Int?
	public let bvid: String?
	public var title: String
	public var ownerName: String?
	public let addedAt: Date

	public init(
		aid: Int?,
		bvid: String?,
		title: String,
		ownerName: String? = nil,
		addedAt: Date = Date()
	) {
		let normalizedBVID = LocalContentFilterStore.normalizedBVID(bvid)
		let normalizedAID = aid.flatMap { $0 > 0 ? $0 : nil }
		self.aid = normalizedAID
		self.bvid = normalizedBVID
		self.title = title
		self.ownerName = ownerName
		self.addedAt = addedAt
		if let normalizedBVID {
			self.id = "bv:\(normalizedBVID)"
		} else if let normalizedAID {
			self.id = "av:\(normalizedAID)"
		} else {
			self.id = "local:\(UUID().uuidString)"
		}
	}
}

public struct KeywordFilterRule: Codable, Sendable, Identifiable, Hashable {
	public let id: UUID
	public var pattern: String
	public var isRegex: Bool
	public var isEnabled: Bool
	public let addedAt: Date

	public init(
		id: UUID = UUID(),
		pattern: String,
		isRegex: Bool = false,
		isEnabled: Bool = true,
		addedAt: Date = Date()
	) {
		self.id = id
		self.pattern = pattern
		self.isRegex = isRegex
		self.isEnabled = isEnabled
		self.addedAt = addedAt
	}
}

public enum CommentFilterReason: Equatable, Sendable {
	case blockedUP(mid: Int, name: String)
	case cloudBlocked(mid: Int)
	case commentKeyword(pattern: String)
}

public enum CloudFilterImportTarget: String, CaseIterable, Identifiable, Sendable {
	case comment
	case title
	case both

	public var id: String { rawValue }
}

public struct LocalContentFilterBackup: Codable, Sendable, Equatable {
	public static let currentVersion = 1

	public let version: Int
	public let exportedAt: Date
	public let isEnabled: Bool
	public let collapseFilteredComments: Bool
	public let blockedUPs: [BlockedUPEntry]
	public let blockedVideos: [BlockedVideoEntry]
	public let titleKeywords: [KeywordFilterRule]
	public let commentKeywords: [KeywordFilterRule]

	public init(
		version: Int = Self.currentVersion,
		exportedAt: Date = Date(),
		isEnabled: Bool,
		collapseFilteredComments: Bool,
		blockedUPs: [BlockedUPEntry],
		blockedVideos: [BlockedVideoEntry],
		titleKeywords: [KeywordFilterRule],
		commentKeywords: [KeywordFilterRule]
	) {
		self.version = version
		self.exportedAt = exportedAt
		self.isEnabled = isEnabled
		self.collapseFilteredComments = collapseFilteredComments
		self.blockedUPs = blockedUPs
		self.blockedVideos = blockedVideos
		self.titleKeywords = titleKeywords
		self.commentKeywords = commentKeywords
	}
}

public struct LocalContentFilterImportSummary: Equatable, Sendable {
	public let addedUPs: Int
	public let addedVideos: Int
	public let addedTitleKeywords: Int
	public let addedCommentKeywords: Int

	public var totalAdded: Int {
		addedUPs + addedVideos + addedTitleKeywords + addedCommentKeywords
	}

	public init(
		addedUPs: Int,
		addedVideos: Int,
		addedTitleKeywords: Int,
		addedCommentKeywords: Int
	) {
		self.addedUPs = addedUPs
		self.addedVideos = addedVideos
		self.addedTitleKeywords = addedTitleKeywords
		self.addedCommentKeywords = addedCommentKeywords
	}
}

// MARK: - Video Card Metadata Registry

public struct VideoCardFilterMetadata: Sendable, Equatable {
	public let aid: Int?
	public let bvid: String?
	public let title: String
	public let ownerMid: Int?
	public let ownerName: String
	public let ownerFace: String?

	public init(
		aid: Int?,
		bvid: String?,
		title: String,
		ownerMid: Int?,
		ownerName: String,
		ownerFace: String?
	) {
		self.aid = aid
		self.bvid = bvid
		self.title = title
		self.ownerMid = ownerMid
		self.ownerName = ownerName
		self.ownerFace = ownerFace
	}
}

@MainActor
public final class VideoCardFilterMetadataStore {
	public static let shared = VideoCardFilterMetadataStore()

	private static let maxEntries = 1500
	private var byAID: [Int: VideoCardFilterMetadata] = [:]
	private var byBVID: [String: VideoCardFilterMetadata] = [:]
	private var insertionOrder: [(aid: Int?, bvid: String?)] = []

	private init() {}

	public func record(_ metadata: VideoCardFilterMetadata) {
		let normalizedBVID = LocalContentFilterStore.normalizedBVID(metadata.bvid)
		let normalizedAID = metadata.aid.flatMap { $0 > 0 ? $0 : nil }
		guard normalizedAID != nil || normalizedBVID != nil else { return }

		let existed = (normalizedAID.flatMap { byAID[$0] } != nil)
			|| (normalizedBVID.flatMap { byBVID[$0] } != nil)

		if let normalizedAID { byAID[normalizedAID] = metadata }
		if let normalizedBVID { byBVID[normalizedBVID] = metadata }

		if !existed {
			insertionOrder.append((aid: normalizedAID, bvid: normalizedBVID))
			while insertionOrder.count > Self.maxEntries {
				let evicted = insertionOrder.removeFirst()
				if let aid = evicted.aid { byAID.removeValue(forKey: aid) }
				if let bvid = evicted.bvid { byBVID.removeValue(forKey: bvid) }
			}
		}
	}

	public func lookup(aid: Int?, bvid: String?) -> VideoCardFilterMetadata? {
		if let aid, aid > 0, let found = byAID[aid] { return found }
		if let normalizedBVID = LocalContentFilterStore.normalizedBVID(bvid),
		   let found = byBVID[normalizedBVID] {
			return found
		}
		return nil
	}
}

// MARK: - LocalContentFilterStore

@MainActor
@Observable
public final class LocalContentFilterStore {
	public struct CompiledSubstring: Sendable {
		public let id: UUID
		public let originalPattern: String
		public let lowercased: String
	}

	public struct CompiledRegex: @unchecked Sendable {
		public let id: UUID
		public let pattern: String
		public let regex: NSRegularExpression
	}

	public struct CompiledSnapshot: Sendable {
		public let revision: UInt64
		public let isEnabled: Bool
		public let collapseFilteredComments: Bool
		public let blockedUPMIDs: Set<Int>
		public let blockedUPNamesByMID: [Int: String]
		public let blockedVideoAIDs: Set<Int>
		public let blockedVideoBVIDs: Set<String>
		public let sessionDislikedAIDs: Set<Int>
		public let sessionDislikedBVIDs: Set<String>
		public let titleSubstrings: [CompiledSubstring]
		public let titleRegexes: [CompiledRegex]
		public let commentSubstrings: [CompiledSubstring]
		public let commentRegexes: [CompiledRegex]

		public static let empty = CompiledSnapshot(
			revision: 0,
			isEnabled: true,
			collapseFilteredComments: false,
			blockedUPMIDs: [],
			blockedUPNamesByMID: [:],
			blockedVideoAIDs: [],
			blockedVideoBVIDs: [],
			sessionDislikedAIDs: [],
			sessionDislikedBVIDs: [],
			titleSubstrings: [],
			titleRegexes: [],
			commentSubstrings: [],
			commentRegexes: []
		)

		public func matchesSessionDisliked(aid: Int?, bvid: String?) -> Bool {
			if let aid, aid > 0, sessionDislikedAIDs.contains(aid) { return true }
			if let normalized = LocalContentFilterStore.normalizedBVID(bvid),
			   sessionDislikedBVIDs.contains(normalized) {
				return true
			}
			return false
		}

		public func matchesLocalVideo(aid: Int?, bvid: String?, mid: Int?, title: String?) -> Bool {
			guard isEnabled else { return false }
			if let mid, mid > 0, blockedUPMIDs.contains(mid) { return true }
			if let aid, aid > 0, blockedVideoAIDs.contains(aid) { return true }
			if let normalized = LocalContentFilterStore.normalizedBVID(bvid),
			   blockedVideoBVIDs.contains(normalized) {
				return true
			}
			if let title, !title.isEmpty, matchesTitle(title) { return true }
			return false
		}

		public func matchesTitle(_ title: String) -> Bool {
			guard isEnabled, !title.isEmpty else { return false }
			if !titleSubstrings.isEmpty {
				let lowered = title.lowercased()
				for sub in titleSubstrings where lowered.contains(sub.lowercased) { return true }
			}
			if !titleRegexes.isEmpty {
				let range = NSRange(location: 0, length: (title as NSString).length)
				for compiled in titleRegexes where compiled.regex.firstMatch(in: title, range: range) != nil {
					return true
				}
			}
			return false
		}

		public func matchLocalComment(mid: Int, content: String) -> CommentFilterReason? {
			guard isEnabled else { return nil }
			if mid > 0, let name = blockedUPNamesByMID[mid] {
				return .blockedUP(mid: mid, name: name)
			}
			guard !content.isEmpty else { return nil }
			if !commentSubstrings.isEmpty {
				let lowered = content.lowercased()
				for sub in commentSubstrings where lowered.contains(sub.lowercased) {
					return .commentKeyword(pattern: sub.originalPattern)
				}
			}
			if !commentRegexes.isEmpty {
				let range = NSRange(location: 0, length: (content as NSString).length)
				for compiled in commentRegexes where compiled.regex.firstMatch(in: content, range: range) != nil {
					return .commentKeyword(pattern: compiled.pattern)
				}
			}
			return nil
		}
	}

	private struct WeakObserver {
		let notify: @MainActor () -> Bool
	}

	public static let shared = LocalContentFilterStore(deferDiskLoad: true)

	private static let ioQueue = DispatchQueue(
		label: "com.swiftpili.local-content-filter.io",
		qos: .utility
	)

	public var isEnabled: Bool {
		didSet {
			guard isEnabled != oldValue, !isSuppressingPropertySideEffects else { return }
			userDefaults.set(isEnabled, forKey: enabledKey)
			commitChange(persistRules: true)
		}
	}

	public var collapseFilteredComments: Bool {
		didSet {
			guard collapseFilteredComments != oldValue, !isSuppressingPropertySideEffects else { return }
			userDefaults.set(collapseFilteredComments, forKey: collapseCommentsKey)
			commitChange(persistRules: true)
		}
	}

	public private(set) var blockedUPs: [BlockedUPEntry] = []
	public private(set) var blockedVideos: [BlockedVideoEntry] = []
	public private(set) var titleKeywords: [KeywordFilterRule] = []
	public private(set) var commentKeywords: [KeywordFilterRule] = []
	public private(set) var sessionDislikedAIDs: Set<Int> = []
	public private(set) var sessionDislikedBVIDs: Set<String> = []
	public private(set) var revision: UInt64 = 0
	public private(set) var snapshot: CompiledSnapshot = .empty

	public var totalRuleCount: Int {
		blockedUPs.count + blockedVideos.count + titleKeywords.count + commentKeywords.count
	}

	public var activeRuleCount: Int {
		blockedUPs.count
			+ blockedVideos.count
			+ titleKeywords.filter(\.isEnabled).count
			+ commentKeywords.filter(\.isEnabled).count
	}

	@ObservationIgnored private let storageURL: URL
	@ObservationIgnored private let userDefaults: UserDefaults
	@ObservationIgnored private let enabledKey: String
	@ObservationIgnored private let collapseCommentsKey: String
	@ObservationIgnored private let observesCloudBlocklist: Bool
	@ObservationIgnored private let usesAsyncIO: Bool
	@ObservationIgnored private var isSuppressingPropertySideEffects = false
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var mutatedBeforeLoadFinished = false
	@ObservationIgnored private var observers: [WeakObserver] = []

	public init(
		storageURL: URL? = nil,
		userDefaults: UserDefaults = .standard,
		keyPrefix: String = "local_content_filter",
		observesCloudBlocklist: Bool = true,
		deferDiskLoad: Bool = false
	) {
		self.storageURL = storageURL ?? Self.defaultStorageURL()
		self.userDefaults = userDefaults
		self.enabledKey = "\(keyPrefix)_enabled"
		self.collapseCommentsKey = "\(keyPrefix)_collapse_comments"
		self.observesCloudBlocklist = observesCloudBlocklist
		self.usesAsyncIO = deferDiskLoad
		self.isEnabled = userDefaults.object(forKey: self.enabledKey) as? Bool ?? true
		self.collapseFilteredComments = userDefaults.object(forKey: self.collapseCommentsKey) as? Bool ?? false

		if deferDiskLoad {
			snapshot = CompiledSnapshot(
				revision: 0,
				isEnabled: isEnabled,
				collapseFilteredComments: collapseFilteredComments,
				blockedUPMIDs: [],
				blockedUPNamesByMID: [:],
				blockedVideoAIDs: [],
				blockedVideoBVIDs: [],
				sessionDislikedAIDs: [],
				sessionDislikedBVIDs: [],
				titleSubstrings: [],
				titleRegexes: [],
				commentSubstrings: [],
				commentRegexes: []
			)
			let targetURL = self.storageURL
			loadTask = Task { @MainActor [weak self] in
				let loaded = await Self.readAndCompileFromDisk(url: targetURL)
				guard let self else { return }
				self.applyLoadedDiskState(loaded)
				self.loadTask = nil
			}
		} else {
			loadFromDisk()
			rebuildSnapshot()
		}
		if observesCloudBlocklist {
			startObservingCloudBlocklist()
		}
	}

	public func ensureLoaded() async {
		await loadTask?.value
	}

	public func waitForPendingIO() {
		Self.ioQueue.sync {}
	}

	public func addObserver<Owner: AnyObject>(
		_ owner: Owner,
		handler: @escaping @MainActor (Owner) -> Void
	) {
		observers.append(WeakObserver { [weak owner] in
			guard let owner else { return false }
			handler(owner)
			return true
		})
	}
}

// MARK: - Filtering Queries

extension LocalContentFilterStore {
	public func shouldHideVideo(
		aid: Int?,
		bvid: String?,
		mid: Int?,
		title: String?,
		includeCloudBlocklist: Bool = true
	) -> Bool {
		let current = snapshot
		if current.matchesSessionDisliked(aid: aid, bvid: bvid) { return true }
		if includeCloudBlocklist, let mid, mid > 0, BlocklistManager.shared.isBlocked(mid) {
			return true
		}
		return current.matchesLocalVideo(aid: aid, bvid: bvid, mid: mid, title: title)
	}

	public func matchComment(
		mid: Int,
		content: String,
		includeCloudBlocklist: Bool = true
	) -> CommentFilterReason? {
		if includeCloudBlocklist, mid > 0, BlocklistManager.shared.isBlocked(mid) {
			return .cloudBlocked(mid: mid)
		}
		return snapshot.matchLocalComment(mid: mid, content: content)
	}

	public func shouldHideCommentCompletely(
		mid: Int,
		content: String,
		includeCloudBlocklist: Bool = true
	) -> Bool {
		guard !collapseFilteredComments else { return false }
		return matchComment(mid: mid, content: content, includeCloudBlocklist: includeCloudBlocklist) != nil
	}

	public func isUPBlockedLocally(_ mid: Int) -> Bool {
		mid > 0 && snapshot.blockedUPMIDs.contains(mid)
	}

	public func isVideoBlockedLocally(aid: Int?, bvid: String?) -> Bool {
		if let aid, aid > 0, snapshot.blockedVideoAIDs.contains(aid) { return true }
		if let normalized = Self.normalizedBVID(bvid), snapshot.blockedVideoBVIDs.contains(normalized) {
			return true
		}
		return false
	}

	public func isSessionDisliked(aid: Int?, bvid: String?) -> Bool {
		snapshot.matchesSessionDisliked(aid: aid, bvid: bvid)
	}

	public func hasKeywordRule(pattern: String, isRegex: Bool, in target: CloudFilterImportTarget) -> Bool {
		let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return false }
		let inComment = Self.containsRule(trimmed, isRegex: isRegex, in: commentKeywords)
		let inTitle = Self.containsRule(trimmed, isRegex: isRegex, in: titleKeywords)
		switch target {
		case .comment: return inComment
		case .title: return inTitle
		case .both: return inComment && inTitle
		}
	}
}

// MARK: - Rule Mutations & Cloud Import

extension LocalContentFilterStore {
	public func markSessionDisliked(aid: Int?, bvid: String?) {
		var changed = false
		if let aid, aid > 0, sessionDislikedAIDs.insert(aid).inserted { changed = true }
		if let normalized = Self.normalizedBVID(bvid), sessionDislikedBVIDs.insert(normalized).inserted {
			changed = true
		}
		guard changed else { return }
		commitChange(persistRules: false)
	}

	public func unmarkSessionDisliked(aid: Int?, bvid: String?) {
		var changed = false
		if let aid, aid > 0, sessionDislikedAIDs.remove(aid) != nil { changed = true }
		if let normalized = Self.normalizedBVID(bvid), sessionDislikedBVIDs.remove(normalized) != nil {
			changed = true
		}
		guard changed else { return }
		commitChange(persistRules: false)
	}

	@discardableResult
	public func blockUP(mid: Int, name: String, face: String? = nil) -> Bool {
		guard mid > 0 else { return false }
		let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
		let resolvedName = trimmedName.isEmpty ? "UID \(mid)" : trimmedName
		if let idx = blockedUPs.firstIndex(where: { $0.mid == mid }) {
			var existing = blockedUPs[idx]
			var updated = false
			if existing.name != resolvedName, !trimmedName.isEmpty {
				existing.name = resolvedName
				updated = true
			}
			if let face, !face.isEmpty, existing.face != face {
				existing.face = face
				updated = true
			}
			if updated {
				blockedUPs[idx] = existing
				commitChange(persistRules: true)
			}
			return false
		}
		blockedUPs.insert(BlockedUPEntry(mid: mid, name: resolvedName, face: face), at: 0)
		commitChange(persistRules: true)
		return true
	}

	public func unblockUP(mid: Int) {
		guard let idx = blockedUPs.firstIndex(where: { $0.mid == mid }) else { return }
		blockedUPs.remove(at: idx)
		commitChange(persistRules: true)
	}

	@discardableResult
	public func blockVideo(
		aid: Int?,
		bvid: String?,
		title: String,
		ownerName: String? = nil
	) -> BlockedVideoEntry? {
		let normalizedAID = aid.flatMap { $0 > 0 ? $0 : nil }
		let normalizedBVID = Self.normalizedBVID(bvid)
		guard normalizedAID != nil || normalizedBVID != nil else { return nil }
		guard !isVideoBlockedLocally(aid: normalizedAID, bvid: normalizedBVID) else { return nil }
		let entry = BlockedVideoEntry(
			aid: normalizedAID,
			bvid: normalizedBVID,
			title: title.trimmingCharacters(in: .whitespacesAndNewlines),
			ownerName: ownerName?.trimmingCharacters(in: .whitespacesAndNewlines)
		)
		blockedVideos.insert(entry, at: 0)
		commitChange(persistRules: true)
		return entry
	}

	public func unblockVideo(id: String) {
		guard let idx = blockedVideos.firstIndex(where: { $0.id == id }) else { return }
		blockedVideos.remove(at: idx)
		commitChange(persistRules: true)
	}

	public func unblockVideo(aid: Int?, bvid: String?) {
		let normalizedAID = aid.flatMap { $0 > 0 ? $0 : nil }
		let normalizedBVID = Self.normalizedBVID(bvid)
		let before = blockedVideos.count
		blockedVideos.removeAll { entry in
			(normalizedAID != nil && entry.aid == normalizedAID)
				|| (normalizedBVID != nil && entry.bvid == normalizedBVID)
		}
		guard blockedVideos.count != before else { return }
		commitChange(persistRules: true)
	}

	@discardableResult
	public func addTitleKeyword(_ pattern: String, isRegex: Bool = false) -> KeywordFilterRule? {
		let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !Self.containsRule(trimmed, isRegex: isRegex, in: titleKeywords) else {
			return nil
		}
		let rule = KeywordFilterRule(pattern: trimmed, isRegex: isRegex, isEnabled: true)
		titleKeywords.insert(rule, at: 0)
		commitChange(persistRules: true)
		return rule
	}

	public func removeTitleKeyword(id: UUID) {
		guard let idx = titleKeywords.firstIndex(where: { $0.id == id }) else { return }
		titleKeywords.remove(at: idx)
		commitChange(persistRules: true)
	}

	public func toggleTitleKeyword(id: UUID, isEnabled: Bool) {
		guard let idx = titleKeywords.firstIndex(where: { $0.id == id }),
			  titleKeywords[idx].isEnabled != isEnabled else { return }
		titleKeywords[idx].isEnabled = isEnabled
		commitChange(persistRules: true)
	}

	@discardableResult
	public func addCommentKeyword(_ pattern: String, isRegex: Bool = false) -> KeywordFilterRule? {
		let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !Self.containsRule(trimmed, isRegex: isRegex, in: commentKeywords) else {
			return nil
		}
		let rule = KeywordFilterRule(pattern: trimmed, isRegex: isRegex, isEnabled: true)
		commentKeywords.insert(rule, at: 0)
		commitChange(persistRules: true)
		return rule
	}

	public func removeCommentKeyword(id: UUID) {
		guard let idx = commentKeywords.firstIndex(where: { $0.id == id }) else { return }
		commentKeywords.remove(at: idx)
		commitChange(persistRules: true)
	}

	public func toggleCommentKeyword(id: UUID, isEnabled: Bool) {
		guard let idx = commentKeywords.firstIndex(where: { $0.id == id }),
			  commentKeywords[idx].isEnabled != isEnabled else { return }
		commentKeywords[idx].isEnabled = isEnabled
		commitChange(persistRules: true)
	}

	@discardableResult
	public func importCloudDanmakuFilters(
		_ rules: [CloudDanmakuFilterRule],
		target: CloudFilterImportTarget = .both
	) -> Int {
		var addedCount = 0
		for cloudRule in rules where cloudRule.isImportableAsKeywordRule {
			let trimmed = cloudRule.filter.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty else { continue }
			let isRegex = cloudRule.isRegex
			let includeComments = target == .comment || target == .both
			if includeComments, !Self.containsRule(trimmed, isRegex: isRegex, in: commentKeywords) {
				commentKeywords.insert(
					KeywordFilterRule(pattern: trimmed, isRegex: isRegex, isEnabled: true),
					at: 0
				)
				addedCount += 1
			}
			let includeTitles = target == .title || target == .both
			if includeTitles, !Self.containsRule(trimmed, isRegex: isRegex, in: titleKeywords) {
				titleKeywords.insert(
					KeywordFilterRule(pattern: trimmed, isRegex: isRegex, isEnabled: true),
					at: 0
				)
				addedCount += 1
			}
		}
		if addedCount > 0 { commitChange(persistRules: true) }
		return addedCount
	}

	public func clearAllRules() {
		guard totalRuleCount > 0 else { return }
		blockedUPs = []
		blockedVideos = []
		titleKeywords = []
		commentKeywords = []
		commitChange(persistRules: true)
	}
}

// MARK: - Backup Export / Import & Validation

extension LocalContentFilterStore {
	public func makeBackup() -> LocalContentFilterBackup {
		LocalContentFilterBackup(
			isEnabled: isEnabled,
			collapseFilteredComments: collapseFilteredComments,
			blockedUPs: blockedUPs,
			blockedVideos: blockedVideos,
			titleKeywords: titleKeywords,
			commentKeywords: commentKeywords
		)
	}

	public func exportJSONData() throws -> Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		encoder.dateEncodingStrategy = .iso8601
		return try encoder.encode(makeBackup())
	}

	@discardableResult
	public func importJSONData(_ data: Data, merge: Bool = true) throws -> LocalContentFilterImportSummary {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		let backup = try decoder.decode(LocalContentFilterBackup.self, from: data)
		return applyBackup(backup, merge: merge)
	}

	@discardableResult
	public func applyBackup(_ backup: LocalContentFilterBackup, merge: Bool) -> LocalContentFilterImportSummary {
		merge ? mergeBackup(backup) : replaceWithBackup(backup)
	}

	public nonisolated static func validateRegex(_ pattern: String) -> String? {
		let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		do {
			_ = try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
			return nil
		} catch {
			return error.localizedDescription
		}
	}

	public nonisolated static func normalizedBVID(_ raw: String?) -> String? {
		guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !trimmed.isEmpty else { return nil }
		return trimmed.hasPrefix("bv") ? "BV" + trimmed.dropFirst(2) : trimmed
	}
}

// MARK: - Private Implementation

private extension LocalContentFilterStore {
	func replaceWithBackup(_ backup: LocalContentFilterBackup) -> LocalContentFilterImportSummary {
		isSuppressingPropertySideEffects = true
		blockedUPs = backup.blockedUPs
		blockedVideos = backup.blockedVideos
		titleKeywords = backup.titleKeywords
		commentKeywords = backup.commentKeywords
		isEnabled = backup.isEnabled
		collapseFilteredComments = backup.collapseFilteredComments
		isSuppressingPropertySideEffects = false
		userDefaults.set(isEnabled, forKey: enabledKey)
		userDefaults.set(collapseFilteredComments, forKey: collapseCommentsKey)
		commitChange(persistRules: true)
		return LocalContentFilterImportSummary(
			addedUPs: blockedUPs.count,
			addedVideos: blockedVideos.count,
			addedTitleKeywords: titleKeywords.count,
			addedCommentKeywords: commentKeywords.count
		)
	}

	func mergeBackup(_ backup: LocalContentFilterBackup) -> LocalContentFilterImportSummary {
		let addedUPs = mergeUPs(backup.blockedUPs)
		let addedVideos = mergeVideos(backup.blockedVideos)
		let addedTitles = mergeKeywords(backup.titleKeywords, into: &titleKeywords)
		let addedComments = mergeKeywords(backup.commentKeywords, into: &commentKeywords)
		let summary = LocalContentFilterImportSummary(
			addedUPs: addedUPs,
			addedVideos: addedVideos,
			addedTitleKeywords: addedTitles,
			addedCommentKeywords: addedComments
		)
		if summary.totalAdded > 0 { commitChange(persistRules: true) }
		return summary
	}

	func mergeUPs(_ incoming: [BlockedUPEntry]) -> Int {
		var added = 0
		var existingMIDs = Set(blockedUPs.map(\.mid))
		for entry in incoming where entry.mid > 0 && existingMIDs.insert(entry.mid).inserted {
			blockedUPs.append(entry)
			added += 1
		}
		return added
	}

	func mergeVideos(_ incoming: [BlockedVideoEntry]) -> Int {
		var added = 0
		var existingIDs = Set(blockedVideos.map(\.id))
		var existingAIDs = Set(blockedVideos.compactMap(\.aid))
		var existingBVIDs = Set(blockedVideos.compactMap(\.bvid))
		for entry in incoming {
			let duplicate = existingIDs.contains(entry.id)
				|| (entry.aid.map { existingAIDs.contains($0) } ?? false)
				|| (entry.bvid.map { existingBVIDs.contains($0) } ?? false)
			guard !duplicate else { continue }
			blockedVideos.append(entry)
			existingIDs.insert(entry.id)
			if let aid = entry.aid { existingAIDs.insert(aid) }
			if let bvid = entry.bvid { existingBVIDs.insert(bvid) }
			added += 1
		}
		return added
	}

	func mergeKeywords(_ incoming: [KeywordFilterRule], into target: inout [KeywordFilterRule]) -> Int {
		var added = 0
		for rule in incoming {
			let trimmed = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty, !Self.containsRule(trimmed, isRegex: rule.isRegex, in: target) else {
				continue
			}
			target.append(
				KeywordFilterRule(
					id: rule.id,
					pattern: trimmed,
					isRegex: rule.isRegex,
					isEnabled: rule.isEnabled,
					addedAt: rule.addedAt
				)
			)
			added += 1
		}
		return added
	}

	func commitChange(persistRules: Bool) {
		if loadTask != nil { mutatedBeforeLoadFinished = true }
		revision &+= 1
		rebuildSnapshot()
		if persistRules { saveToDisk() }
		notifyObservers()
	}

	func rebuildSnapshot() {
		var upMIDs: Set<Int> = []
		var upNames: [Int: String] = [:]
		for entry in blockedUPs where entry.mid > 0 {
			upMIDs.insert(entry.mid)
			upNames[entry.mid] = entry.name
		}
		var videoAIDs: Set<Int> = []
		var videoBVIDs: Set<String> = []
		for entry in blockedVideos {
			if let aid = entry.aid, aid > 0 { videoAIDs.insert(aid) }
			if let bvid = Self.normalizedBVID(entry.bvid) { videoBVIDs.insert(bvid) }
		}
		let compiledTitles = Self.compileKeywordRules(titleKeywords)
		let compiledComments = Self.compileKeywordRules(commentKeywords)
		snapshot = CompiledSnapshot(
			revision: revision,
			isEnabled: isEnabled,
			collapseFilteredComments: collapseFilteredComments,
			blockedUPMIDs: upMIDs,
			blockedUPNamesByMID: upNames,
			blockedVideoAIDs: videoAIDs,
			blockedVideoBVIDs: videoBVIDs,
			sessionDislikedAIDs: sessionDislikedAIDs,
			sessionDislikedBVIDs: sessionDislikedBVIDs,
			titleSubstrings: compiledTitles.substrings,
			titleRegexes: compiledTitles.regexes,
			commentSubstrings: compiledComments.substrings,
			commentRegexes: compiledComments.regexes
		)
	}

	func notifyObservers() {
		observers = observers.filter { $0.notify() }
	}

	func startObservingCloudBlocklist() {
		withObservationTracking {
			_ = BlocklistManager.shared.isEnabled
			_ = BlocklistManager.shared.blockedMids
		} onChange: { [weak self] in
			Task { @MainActor [weak self] in
				guard let self else { return }
				self.revision &+= 1
				self.rebuildSnapshot()
				self.notifyObservers()
				self.startObservingCloudBlocklist()
			}
		}
	}

	private struct DiskLoadResult: Sendable {
		let backup: LocalContentFilterBackup
		let titleSubstrings: [CompiledSubstring]
		let titleRegexes: [CompiledRegex]
		let commentSubstrings: [CompiledSubstring]
		let commentRegexes: [CompiledRegex]
	}

	@concurrent private static func readAndCompileFromDisk(url: URL) async -> DiskLoadResult? {
		guard FileManager.default.fileExists(atPath: url.path) else { return nil }
		do {
			let data = try Data(contentsOf: url)
			let decoder = JSONDecoder()
			decoder.dateDecodingStrategy = .iso8601
			let backup = try decoder.decode(LocalContentFilterBackup.self, from: data)
			let titles = compileKeywordRules(backup.titleKeywords)
			let comments = compileKeywordRules(backup.commentKeywords)
			return DiskLoadResult(
				backup: backup,
				titleSubstrings: titles.substrings,
				titleRegexes: titles.regexes,
				commentSubstrings: comments.substrings,
				commentRegexes: comments.regexes
			)
		} catch {
			PlayerLog.log("[LocalContentFilter] failed to load persisted rules: \(error)")
			return nil
		}
	}

	private func applyLoadedDiskState(_ loaded: DiskLoadResult?) {
		guard let loaded else { return }
		let backup = loaded.backup
		if mutatedBeforeLoadFinished {
			_ = mergeUPs(backup.blockedUPs)
			_ = mergeVideos(backup.blockedVideos)
			_ = mergeKeywords(backup.titleKeywords, into: &titleKeywords)
			_ = mergeKeywords(backup.commentKeywords, into: &commentKeywords)
			revision &+= 1
			rebuildSnapshot()
			saveToDisk()
			notifyObservers()
			return
		}
		blockedUPs = backup.blockedUPs
		blockedVideos = backup.blockedVideos
		titleKeywords = backup.titleKeywords
		commentKeywords = backup.commentKeywords
		isSuppressingPropertySideEffects = true
		if userDefaults.object(forKey: enabledKey) == nil { isEnabled = backup.isEnabled }
		if userDefaults.object(forKey: collapseCommentsKey) == nil {
			collapseFilteredComments = backup.collapseFilteredComments
		}
		isSuppressingPropertySideEffects = false
		revision &+= 1
		var upMIDs: Set<Int> = []
		var upNames: [Int: String] = [:]
		for entry in blockedUPs where entry.mid > 0 {
			upMIDs.insert(entry.mid)
			upNames[entry.mid] = entry.name
		}
		var videoAIDs: Set<Int> = []
		var videoBVIDs: Set<String> = []
		for entry in blockedVideos {
			if let aid = entry.aid, aid > 0 { videoAIDs.insert(aid) }
			if let bvid = Self.normalizedBVID(entry.bvid) { videoBVIDs.insert(bvid) }
		}
		snapshot = CompiledSnapshot(
			revision: revision,
			isEnabled: isEnabled,
			collapseFilteredComments: collapseFilteredComments,
			blockedUPMIDs: upMIDs,
			blockedUPNamesByMID: upNames,
			blockedVideoAIDs: videoAIDs,
			blockedVideoBVIDs: videoBVIDs,
			sessionDislikedAIDs: sessionDislikedAIDs,
			sessionDislikedBVIDs: sessionDislikedBVIDs,
			titleSubstrings: loaded.titleSubstrings,
			titleRegexes: loaded.titleRegexes,
			commentSubstrings: loaded.commentSubstrings,
			commentRegexes: loaded.commentRegexes
		)
		notifyObservers()
	}

	func loadFromDisk() {
		guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
		do {
			let data = try Data(contentsOf: storageURL)
			let decoder = JSONDecoder()
			decoder.dateDecodingStrategy = .iso8601
			let backup = try decoder.decode(LocalContentFilterBackup.self, from: data)
			blockedUPs = backup.blockedUPs
			blockedVideos = backup.blockedVideos
			titleKeywords = backup.titleKeywords
			commentKeywords = backup.commentKeywords
			isSuppressingPropertySideEffects = true
			if userDefaults.object(forKey: enabledKey) == nil { isEnabled = backup.isEnabled }
			if userDefaults.object(forKey: collapseCommentsKey) == nil {
				collapseFilteredComments = backup.collapseFilteredComments
			}
			isSuppressingPropertySideEffects = false
		} catch {
			PlayerLog.log("[LocalContentFilter] failed to load persisted rules: \(error)")
		}
	}

	func saveToDisk() {
		do {
			let data = try exportJSONData()
			let targetURL = storageURL
			if usesAsyncIO {
				Self.ioQueue.async {
					do {
						let parent = targetURL.deletingLastPathComponent()
						if !FileManager.default.fileExists(atPath: parent.path) {
							try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
						}
						try data.write(to: targetURL, options: [.atomic])
					} catch {
						PlayerLog.log("[LocalContentFilter] failed to save rules: \(error)")
					}
				}
			} else {
				let parent = targetURL.deletingLastPathComponent()
				if !FileManager.default.fileExists(atPath: parent.path) {
					try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
				}
				try data.write(to: targetURL, options: [.atomic])
			}
		} catch {
			PlayerLog.log("[LocalContentFilter] failed to save rules: \(error)")
		}
	}

	static func containsRule(_ trimmedPattern: String, isRegex: Bool, in rules: [KeywordFilterRule]) -> Bool {
		rules.contains {
			$0.isRegex == isRegex && $0.pattern.caseInsensitiveCompare(trimmedPattern) == .orderedSame
		}
	}

	nonisolated static func compileKeywordRules(
		_ rules: [KeywordFilterRule]
	) -> (substrings: [CompiledSubstring], regexes: [CompiledRegex]) {
		var substrings: [CompiledSubstring] = []
		var regexes: [CompiledRegex] = []
		for rule in rules where rule.isEnabled {
			let trimmed = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty else { continue }
			if rule.isRegex {
				if let compiled = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) {
					regexes.append(CompiledRegex(id: rule.id, pattern: trimmed, regex: compiled))
				}
			} else {
				substrings.append(
					CompiledSubstring(
						id: rule.id,
						originalPattern: trimmed,
						lowercased: trimmed.lowercased()
					)
				)
			}
		}
		return (substrings, regexes)
	}
}

public extension LocalContentFilterStore {
	static func defaultStorageURL() -> URL {
		#if os(tvOS)
		let directory: FileManager.SearchPathDirectory = .cachesDirectory
		#else
		let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
		#endif
		let base = FileManager.default.urls(for: directory, in: .userDomainMask).first
			?? FileManager.default.temporaryDirectory
		return base
			.appendingPathComponent("SwiftPili", isDirectory: true)
			.appendingPathComponent("local_content_filter_v1.json", isDirectory: false)
	}
}

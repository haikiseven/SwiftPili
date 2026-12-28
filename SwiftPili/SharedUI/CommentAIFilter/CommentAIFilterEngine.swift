import Foundation
import Observation

@MainActor
@Observable
final class CommentAIFilterEngine {
	static let shared = CommentAIFilterEngine()

	private static let maxCacheEntries = 2000
	private static let maxAvatarCacheEntries = 600

	private(set) var refinementVersion: Int = 0
	private var scoreCacheRevision: Int = 0

	@Observable
	final class ReplyRevision {
		fileprivate var value = 0
	}

	private struct WeakRevision {
		weak var revision: ReplyRevision?
	}

	@ObservationIgnored private var replyRevisions: [Int: WeakRevision] = [:]

	func revision(for rpid: Int) -> ReplyRevision {
		if let revision = replyRevisions[rpid]?.revision { return revision }
		if replyRevisions.count >= Self.maxCacheEntries {
			replyRevisions = replyRevisions.filter { $0.value.revision != nil }
		}
		let revision = ReplyRevision()
		replyRevisions[rpid] = WeakRevision(revision: revision)
		return revision
	}

	@ObservationIgnored private var pendingPublishedRpids: Set<Int> = []

	private func publishRefinement(for rpid: Int) {
		if interactionDeferCount > 0 {
			pendingPublishedRpids.insert(rpid)
			return
		}
		replyRevisions[rpid]?.revision?.value &+= 1
		refinementVersion &+= 1
	}

	private func flushPendingRefinements() {
		guard !pendingPublishedRpids.isEmpty else { return }
		let batch = pendingPublishedRpids
		pendingPublishedRpids.removeAll(keepingCapacity: true)
		for rpid in batch {
			replyRevisions[rpid]?.revision?.value &+= 1
		}
		refinementVersion &+= 1
	}

	@ObservationIgnored private var heuristicCache: [Int: CommentAIAssessment] = [:]
	@ObservationIgnored private var heuristicOrder: [Int] = []
	@ObservationIgnored private var refinedCache: [Int: CommentAIAssessment] = [:]
	@ObservationIgnored private var refinedOrder: [Int] = []
	@ObservationIgnored private var avatarCache: [String: CommentAIAvatarBlueResult] = [:]
	@ObservationIgnored private var avatarOrder: [String] = []
	@ObservationIgnored private var rpidsByAvatarKey: [String: Set<Int>] = [:]
	@ObservationIgnored private var avatarKeyByRpid: [Int: String] = [:]
	@ObservationIgnored private var pendingAvatarComments: [String: [Int: (comment: CommentResult.CommentItem, upMid: Int?)]] = [:]
	@ObservationIgnored private var inFlightTasks: [Int: Task<Void, Never>] = [:]
	@ObservationIgnored private var inFlightAvatarTasks: [String: Task<Void, Never>] = [:]
	@ObservationIgnored private var authorScores: [ThreadAuthor: [Int: Int]] = [:]
	@ObservationIgnored private var authorOrder: [ThreadAuthor] = []
	@ObservationIgnored private var lastAppliedRules: CommentAIFilterRuleSet

	private let settings = ExperimentalSettingsStore.shared

	init() {
		lastAppliedRules = settings.commentAIFilter.rules
		settings.addObserver(owner: self) { engine, changes in
			guard changes.contains(.aiCommentFilter) else { return }
			if !engine.isEnabled || engine.config.rules != engine.lastAppliedRules {
				engine.lastAppliedRules = engine.config.rules
				engine.invalidateScoreCaches()
			} else if !engine.config.foundationModelsRefinerEnabled {
				// The avatar pass is independent of the optional language model.
				engine.cancelModelRefinements()
				if !engine.refinedCache.isEmpty {
					engine.refinedCache.removeAll()
					engine.refinedOrder.removeAll()
					engine.scoreCacheRevision &+= 1
					engine.refinementVersion &+= 1
				}
			}
		}
	}

	var isEnabled: Bool {
		settings.isAllowed(.aiCommentFilter)
	}

	var config: CommentAIFilterConfiguration {
		settings.commentAIFilter
	}

	func isAllowedAuthor(mid: Int) -> Bool {
		config.allowedAuthorMIDs.contains(mid)
	}

	private struct ThreadAuthor: Hashable {
		let type: Int
		let oid: Int
		let mid: Int

		init?(_ comment: CommentResult.CommentItem) {
			guard let type = comment.type, type > 0, let oid = comment.oid, oid > 0, comment.mid > 0 else { return nil }
			self.type = type
			self.oid = oid
			mid = comment.mid
		}
	}

	func assessment(
		for comment: CommentResult.CommentItem,
		upMid: Int?,
		revision: ReplyRevision? = nil
	) -> CommentAIAssessment? {
		guard isEnabled, !isAllowedAuthor(mid: comment.mid) else { return nil }
		let currentUser = AuthManager.shared.isLoggedIn ? AuthManager.shared.dedeUserID : nil
		return assess(comment, upMid: upMid, currentUser: currentUser, revision: revision)
	}

	func assess(
		_ comment: CommentResult.CommentItem, upMid: Int?, currentUser: String?, revision: ReplyRevision? = nil
	) -> CommentAIAssessment {
		// Exemptions depend on the active viewer and must also bypass the author score.
		if comment.mid == upMid || currentUser == String(comment.mid) {
			return CommentAIAssessment(score: 0, reasons: [], stage: .heuristic)
		}
		let raw = rawAssessment(for: comment, upMid: upMid, revision: revision)
		guard let author = ThreadAuthor(comment) else { return raw }
		let threshold = config.effectiveThreshold
		guard raw.score < threshold, accountTotal(author) >= threshold else { return raw }
		let reason = String(localized: "Same account repeatedly shows AI traits in this thread")
		return CommentAIAssessment(score: threshold, reasons: Array(([reason] + raw.reasons).prefix(4)), stage: raw.stage)
	}

	private func accountTotal(_ author: ThreadAuthor) -> Int {
		guard let scores = authorScores[author], scores.count >= 2 else { return 0 }
		var count = 0, highest = 0, half = 0
		for score in scores.values where score >= 20 {
			count += 1
			highest = max(highest, score)
			half += score / 2
		}
		return count >= 2 ? half + highest - highest / 2 : 0
	}

	private func recordAuthorScore(_ score: Int, for comment: CommentResult.CommentItem) {
		guard let author = ThreadAuthor(comment) else { return }
		let threshold = config.effectiveThreshold
		let wasHit = accountTotal(author) >= threshold
		if authorScores[author] == nil {
			authorOrder.append(author)
			if authorOrder.count > Self.maxCacheEntries {
				authorScores.removeValue(forKey: authorOrder.removeFirst())
			}
		}
		authorScores[author, default: [:]][comment.rpid] = score
		guard wasHit != (accountTotal(author) >= threshold) else { return }
		let rpids = authorScores[author]?.keys.filter { $0 != comment.rpid } ?? []
		Task { @MainActor [weak self] in
			for r in rpids { self?.publishRefinement(for: r) }
		}
	}

	private func rawAssessment(
		for comment: CommentResult.CommentItem,
		upMid: Int?,
		revision: ReplyRevision? = nil
	) -> CommentAIAssessment {
		if let revision {
			_ = revision.value
			_ = scoreCacheRevision
		} else {
			_ = refinementVersion
		}
		if config.foundationModelsRefinerEnabled, let refined = refinedCache[comment.rpid] {
			return refined
		}
		if let cached = heuristicCache[comment.rpid] {
			return cached
		}
		let avatarKey = CommentAIAvatarAnalyzer.normalizedCacheKey(for: comment.member.avatar)
		if !avatarKey.isEmpty {
			trackAvatarKey(avatarKey, for: comment.rpid)
		}
		let avatarBlue = config.rules.avatarBlueEnabled ? avatarCache[avatarKey] : nil
		let scored = CommentAIHeuristicScorer.score(
			comment: comment,
			upMid: upMid,
			currentUserMid: nil,
			rules: config.rules,
			avatarBlue: avatarBlue
		)
		storeHeuristic(scored, for: comment.rpid)
		recordAuthorScore(scored.score, for: comment)
		return scored
	}

	func shouldHide(_ comment: CommentResult.CommentItem, upMid: Int?, revision: ReplyRevision? = nil) -> Bool {
		guard isEnabled, config.mode == .hideCompletely else { return false }
		guard let result = assessment(for: comment, upMid: upMid, revision: revision) else { return false }
		return result.matches(config)
	}

	func visibleComments(
		from comments: [CommentResult.CommentItem],
		upMid: Int?
	) -> [CommentResult.CommentItem] {
		guard isEnabled, config.mode == .hideCompletely else { return comments }
		for c in comments { _ = assessment(for: c, upMid: upMid) }
		return comments.filter { !shouldHide($0, upMid: upMid) }
	}

	private var interactionDeferCount = 0
	@ObservationIgnored private var drainTask: Task<Void, Never>?
	@ObservationIgnored private var deferredRefinements: [(comment: CommentResult.CommentItem, upMid: Int?)] = []

	var isDeferringOptionalWork: Bool { interactionDeferCount > 0 }

	func beginInteractionDeferral() {
		drainTask?.cancel()
		drainTask = nil
		interactionDeferCount += 1
	}

	func endInteractionDeferral() {
		guard interactionDeferCount > 0 else { return }
		interactionDeferCount -= 1
		guard interactionDeferCount == 0 else { return }
		flushPendingRefinements()
		guard !deferredRefinements.isEmpty else { return }
		drainTask = Task { @MainActor [weak self] in
			guard let self else { return }
			while !Task.isCancelled, interactionDeferCount == 0, !deferredRefinements.isEmpty {
				let entry = deferredRefinements.removeFirst()
				requestRefinementIfNeeded(for: entry.comment, upMid: entry.upMid)
				do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
			}
			if !Task.isCancelled { drainTask = nil }
		}
	}

	func requestRefinementIfNeeded(
		for comment: CommentResult.CommentItem,
		upMid: Int?
	) {
		guard isEnabled, !isAllowedAuthor(mid: comment.mid) else { return }
		if interactionDeferCount > 0 {
			if !deferredRefinements.contains(where: { $0.comment.rpid == comment.rpid }) {
				if deferredRefinements.count >= 32 { deferredRefinements.removeFirst() }
				deferredRefinements.append((comment, upMid))
			}
			return
		}

		if config.rules.avatarBlueEnabled {
			requestAvatarAnalysisIfNeeded(for: comment, upMid: upMid)
		}
		enqueueFoundationRefinementIfNeeded(for: comment, upMid: upMid)
	}

	func cancelRefinement(for rpid: Int) {
		deferredRefinements.removeAll { $0.comment.rpid == rpid }
		if let key = avatarKeyByRpid[rpid], pendingAvatarComments[key]?.removeValue(forKey: rpid) != nil,
		   pendingAvatarComments[key]?.isEmpty == true {
			pendingAvatarComments.removeValue(forKey: key)
			inFlightAvatarTasks.removeValue(forKey: key)?.cancel()
		}
		inFlightTasks.removeValue(forKey: rpid)?.cancel()
	}

	private func cancelModelRefinements() {
		for task in inFlightTasks.values {
			task.cancel()
		}
		inFlightTasks.removeAll()
	}

	func cancelAllRefinements() {
		drainTask?.cancel()
		drainTask = nil
		deferredRefinements.removeAll()
		pendingPublishedRpids.removeAll()
		cancelModelRefinements()
		for task in inFlightAvatarTasks.values {
			task.cancel()
		}
		inFlightAvatarTasks.removeAll()
		pendingAvatarComments.removeAll()
	}

	@discardableResult
	func allowAuthor(mid: Int, name: String) -> Bool {
		settings.allowCommentAIFilterAuthor(mid: mid, name: name)
	}

	// MARK: - Async Pipeline

	private func requestAvatarAnalysisIfNeeded(
		for comment: CommentResult.CommentItem,
		upMid: Int?
	) {
		let avatarURL = comment.member.avatar
		let key = CommentAIAvatarAnalyzer.normalizedCacheKey(for: avatarURL)
		guard !key.isEmpty else { return }
		trackAvatarKey(key, for: comment.rpid)
		guard avatarCache[key] == nil else { return }
		if pendingAvatarComments[key, default: [:]].count < 32 {
			pendingAvatarComments[key, default: [:]][comment.rpid] = (comment, upMid)
		}
		guard inFlightAvatarTasks[key] == nil else { return }

		let task = Task { @MainActor [weak self] in
			let analysis = await CommentAIAvatarAnalyzer.analyze(urlString: avatarURL)
			// Cancellation already removed this task. A replacement can now
			// own the same key and its list of waiting comments.
			guard let self, !Task.isCancelled else { return }
			self.inFlightAvatarTasks.removeValue(forKey: key)
			let pending = self.pendingAvatarComments.removeValue(forKey: key) ?? [:]
			guard self.isEnabled, self.config.rules.avatarBlueEnabled,
				  let analysis else { return }
			self.storeAvatar(analysis, for: key)
			if analysis.tier != .none {
				let affectedRpids = self.rpidsByAvatarKey[key, default: []].union(pending.keys)
				self.heuristicOrder.removeAll { affectedRpids.contains($0) }
				self.refinedOrder.removeAll { affectedRpids.contains($0) }
				for affectedRpid in affectedRpids {
					self.inFlightTasks.removeValue(forKey: affectedRpid)?.cancel()
					self.heuristicCache.removeValue(forKey: affectedRpid)
					self.refinedCache.removeValue(forKey: affectedRpid)
					self.publishRefinement(for: affectedRpid)
				}
				for entry in pending.values where !self.isAllowedAuthor(mid: entry.comment.mid) {
					self.requestRefinementIfNeeded(for: entry.comment, upMid: entry.upMid)
				}
			}
		}
		inFlightAvatarTasks[key] = task
	}

	private func enqueueFoundationRefinementIfNeeded(
		for comment: CommentResult.CommentItem,
		upMid: Int?
	) {
		guard isEnabled,
			  config.foundationModelsRefinerEnabled,
			  !isAllowedAuthor(mid: comment.mid),
			  CommentAIFilterAvailability.current.isAvailable else { return }
		guard refinedCache[comment.rpid] == nil, inFlightTasks[comment.rpid] == nil else { return }
		guard let stage1 = assessment(for: comment, upMid: upMid), stage1.isBorderline else { return }

		let input = CommentAIRefinementInput(
			rpid: comment.rpid,
			authorName: comment.member.uname,
			authorLevel: comment.member.levelInfo?.currentLevel,
			authorSign: comment.member.sign,
			message: comment.content.displayMessage,
			stage1: stage1
		)
		let rpid = comment.rpid
		let authorMid = comment.mid

		let task = Task { @MainActor [weak self] in
			let refined = await CommentAIFoundationRefiner.refine(input)
			guard let self, !Task.isCancelled else { return }
			self.inFlightTasks.removeValue(forKey: rpid)
			guard self.isEnabled,
				  self.config.foundationModelsRefinerEnabled,
				  !self.isAllowedAuthor(mid: authorMid),
				  let refined else { return }
			self.storeRefined(refined, for: rpid)
			self.publishRefinement(for: rpid)
		}
		inFlightTasks[rpid] = task
	}

	private func invalidateScoreCaches() {
		cancelAllRefinements()
		heuristicCache.removeAll()
		heuristicOrder.removeAll()
		refinedCache.removeAll()
		refinedOrder.removeAll()
		rpidsByAvatarKey.removeAll()
		avatarKeyByRpid.removeAll()
		authorScores.removeAll()
		authorOrder.removeAll()
		scoreCacheRevision &+= 1
		refinementVersion &+= 1
	}

	private func trackAvatarKey(_ key: String, for rpid: Int) {
		if let existing = avatarKeyByRpid[rpid], existing != key {
			rpidsByAvatarKey[existing]?.remove(rpid)
			if rpidsByAvatarKey[existing]?.isEmpty == true {
				rpidsByAvatarKey.removeValue(forKey: existing)
			}
		}
		avatarKeyByRpid[rpid] = key
		rpidsByAvatarKey[key, default: []].insert(rpid)
	}

	// MARK: - Bounded Cache Helpers

	private func storeHeuristic(_ assessment: CommentAIAssessment, for rpid: Int) {
		if heuristicCache[rpid] == nil {
			heuristicOrder.append(rpid)
			if heuristicOrder.count > Self.maxCacheEntries {
				let evicted = heuristicOrder.removeFirst()
				heuristicCache.removeValue(forKey: evicted)
				if let oldKey = avatarKeyByRpid.removeValue(forKey: evicted) {
					rpidsByAvatarKey[oldKey]?.remove(evicted)
					if rpidsByAvatarKey[oldKey]?.isEmpty == true {
						rpidsByAvatarKey.removeValue(forKey: oldKey)
					}
				}
			}
		}
		heuristicCache[rpid] = assessment
	}

	private func storeRefined(_ assessment: CommentAIAssessment, for rpid: Int) {
		if refinedCache[rpid] == nil {
			refinedOrder.append(rpid)
			if refinedOrder.count > Self.maxCacheEntries {
				let evicted = refinedOrder.removeFirst()
				refinedCache.removeValue(forKey: evicted)
			}
		}
		refinedCache[rpid] = assessment
	}

	private func storeAvatar(_ result: CommentAIAvatarBlueResult, for key: String) {
		if avatarCache[key] == nil {
			avatarOrder.append(key)
			if avatarOrder.count > Self.maxAvatarCacheEntries {
				let evicted = avatarOrder.removeFirst()
				avatarCache.removeValue(forKey: evicted)
			}
		}
		avatarCache[key] = result
	}
}

import Foundation
import Observation

@MainActor
@Observable
final class PlayerCommandCardStore {
	struct Dependencies {
		var fetchMetadata: @Sendable (Int, Int) async throws -> DanmakuMetadata = { aid, cid in
			let response = try await DanmakuAPI.metadata(oid: cid, pid: aid)
			return try DanmakuMetadataDecoder.decode(response.body)
		}
		var submitVote: @Sendable (Int, Int, Int, String, DanmakuCommandCard.Vote, Int) async throws -> Void = {
			aid, cid, progressMs, dmid, vote, optionIdx in
			try await DanmakuAPI.submitCommandVote(
				aid: aid,
				cid: cid,
				progressMs: progressMs,
				dmid: dmid,
				vote: vote,
				optionIdx: optionIdx
			)
		}
		var submitGrade: @Sendable (Int, Int, Int, Int64, Int) async throws -> Void = {
			aid, cid, progressMs, gradeId, score in
			try await DanmakuAPI.submitCommandGrade(
				aid: aid,
				cid: cid,
				progressMs: progressMs,
				gradeId: gradeId,
				score: score
			)
		}
		var isLoggedIn: @MainActor () -> Bool = { AuthManager.shared.isLoggedIn }
		var isEnabled: @MainActor () -> Bool = { DanmakuRenderPreferences.interactiveCardsEnabled() }
	}

	static let postVoteDwellExtension: TimeInterval = 5
	static let postGradeDwellExtension: TimeInterval = 4

	private(set) var cards: [DanmakuCommandCard] = []
	private(set) var dismissedIDs: Set<String> = []
	private(set) var extendedEnds: [String: TimeInterval] = [:]
	private(set) var submittingID: String?
	private(set) var errorNotice: (cardID: String, message: String)?
	private(set) var expandedCardID: String?
	private(set) var preferenceRevision: UInt64 = 0

	@ObservationIgnored private let dependencies: Dependencies
	@ObservationIgnored private var activeAid: Int?
	@ObservationIgnored private var activeCid: Int?
	@ObservationIgnored private var loadedCid: Int?
	@ObservationIgnored private var waitingForDanmakuMetadata = false
	@ObservationIgnored private var lastEnabled: Bool
	@ObservationIgnored private var loadTask: Task<Void, Never>?
	@ObservationIgnored private var submitTask: Task<Void, Never>?
	@ObservationIgnored private var errorClearTask: Task<Void, Never>?
	@ObservationIgnored private var generation: UInt64 = 0

	init(dependencies: Dependencies = .init()) {
		self.dependencies = dependencies
		self.lastEnabled = dependencies.isEnabled()
	}

	func reset() {
		generation &+= 1
		loadTask?.cancel()
		loadTask = nil
		submitTask?.cancel()
		submitTask = nil
		errorClearTask?.cancel()
		errorClearTask = nil
		activeAid = nil
		activeCid = nil
		loadedCid = nil
		waitingForDanmakuMetadata = false
		cards = []
		dismissedIDs = []
		extendedEnds = [:]
		submittingID = nil
		errorNotice = nil
		expandedCardID = nil
	}

	func prepare(aid: Int, cid: Int, waitForDanmakuMetadata: Bool) {
		guard aid > 0, cid > 0 else {
			reset()
			return
		}
		if activeAid == aid, activeCid == cid {
			waitingForDanmakuMetadata = waitForDanmakuMetadata
			if !waitForDanmakuMetadata, loadedCid != cid, loadTask == nil, dependencies.isEnabled() {
				startFetch(aid: aid, cid: cid)
			}
			return
		}
		reset()
		activeAid = aid
		activeCid = cid
		waitingForDanmakuMetadata = waitForDanmakuMetadata
		guard dependencies.isEnabled(), !waitForDanmakuMetadata else { return }
		startFetch(aid: aid, cid: cid)
	}

	func adopt(_ incoming: [DanmakuCommandCard], aid: Int, cid: Int) {
		guard activeAid == aid, activeCid == cid else { return }
		loadTask?.cancel()
		loadTask = nil
		waitingForDanmakuMetadata = false
		loadedCid = cid
		// Preserve any locally submitted state if metadata reloads later.
		let previousByKey = Dictionary(uniqueKeysWithValues: cards.map { ($0.dedupeKey, $0) })
		cards = incoming.map { card in
			guard let old = previousByKey[card.dedupeKey] else { return card }
			switch (old.payload, card.payload) {
			case (.vote(let oldVote), .vote(let newVote)) where oldVote.hasVoted && !newVote.hasVoted:
				return old
			case (.grade(let oldGrade), .grade(let newGrade)) where oldGrade.hasGraded && !newGrade.hasGraded:
				return old
			default:
				return card
			}
		}
	}

	func notePreferenceChanged() {
		let enabled = dependencies.isEnabled()
		guard enabled != lastEnabled else { return }
		lastEnabled = enabled
		preferenceRevision &+= 1
		guard enabled else {
			expandedCardID = nil
			return
		}
		if !waitingForDanmakuMetadata, let aid = activeAid, let cid = activeCid, loadedCid != cid, loadTask == nil {
			startFetch(aid: aid, cid: cid)
		}
	}

	func activeCard(at time: @autoclosure () -> TimeInterval) -> DanmakuCommandCard? {
		_ = preferenceRevision
		guard dependencies.isEnabled(), !cards.isEmpty else { return nil }
		if let expandedCardID,
		   !dismissedIDs.contains(expandedCardID),
		   let expanded = cards.first(where: { $0.id == expandedCardID }) {
			return expanded
		}
		let mediaTime = time()
		guard mediaTime.isFinite, mediaTime >= 0 else { return nil }
		for card in cards {
			guard !dismissedIDs.contains(card.id) else { continue }
			let effectiveEnd = max(card.endSeconds, extendedEnds[card.id] ?? 0)
			if mediaTime >= card.startSeconds, mediaTime <= effectiveEnd {
				return card
			}
		}
		return nil
	}

	func setExpanded(_ cardID: String?) {
		expandedCardID = cardID
	}

	func dismiss(_ cardID: String) {
		dismissedIDs.insert(cardID)
		if expandedCardID == cardID { expandedCardID = nil }
		if errorNotice?.cardID == cardID { errorNotice = nil }
	}

	func submitVote(cardID: String, optionIdx: Int, at mediaTime: TimeInterval) {
		guard let aid = activeAid, let cid = activeCid,
			  let index = cards.firstIndex(where: { $0.id == cardID }),
			  case .vote(let vote) = cards[index].payload,
			  !vote.hasVoted, submittingID == nil else { return }
		guard dependencies.isLoggedIn() else {
			showTransientError(cardID: cardID, message: String(localized: "Sign in to vote"))
			return
		}
		let original = cards[index]
		let optimistic = original.applyingVote(optionIdx: optionIdx)
		guard optimistic != original else { return }

		let token = generation
		let progressMs = max(1, Int((mediaTime.isFinite ? max(0, mediaTime) : original.startSeconds) * 1_000))
		cards[index] = optimistic
		extendedEnds[cardID] = max(original.endSeconds, mediaTime + Self.postVoteDwellExtension)
		submittingID = cardID
		errorNotice = nil
		let submit = dependencies.submitVote
		submitTask?.cancel()
		submitTask = Task { @MainActor [weak self] in
			do {
				try await submit(aid, cid, progressMs, original.id, vote, optionIdx)
				guard let self, self.generation == token else { return }
				self.submittingID = nil
			} catch {
				guard let self, self.generation == token else { return }
				self.submittingID = nil
				if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
					self.cards[idx] = original
				}
				self.showTransientError(cardID: cardID, message: Self.errorText(error, fallback: String(localized: "Vote failed")))
			}
		}
	}

	func submitGrade(cardID: String, score: Int, at mediaTime: TimeInterval) {
		guard let aid = activeAid, let cid = activeCid,
			  let index = cards.firstIndex(where: { $0.id == cardID }),
			  case .grade(let grade) = cards[index].payload,
			  !grade.hasGraded, submittingID == nil,
			  DanmakuCommandCard.gradeStarScores.contains(score) else { return }
		guard dependencies.isLoggedIn() else {
			showTransientError(cardID: cardID, message: String(localized: "Sign in to rate"))
			return
		}
		let original = cards[index]
		let optimistic = original.applyingGrade(score: score)
		guard optimistic != original else { return }

		let token = generation
		let progressMs = max(1, Int((mediaTime.isFinite ? max(0, mediaTime) : original.startSeconds) * 1_000))
		cards[index] = optimistic
		extendedEnds[cardID] = max(original.endSeconds, mediaTime + Self.postGradeDwellExtension)
		submittingID = cardID
		errorNotice = nil
		let submit = dependencies.submitGrade
		let fetch = dependencies.fetchMetadata
		submitTask?.cancel()
		submitTask = Task { @MainActor [weak self] in
			do {
				try await submit(aid, cid, progressMs, grade.gradeId, score)
				guard let self, self.generation == token else { return }
				self.submittingID = nil
				// Refresh aggregate average/count asynchronously when available.
				if let refreshed = try? await fetch(aid, cid),
				   self.generation == token,
				   let serverCard = refreshed.commandCards.first(where: { $0.dedupeKey == original.dedupeKey }),
				   case .grade(let serverGrade) = serverCard.payload,
				   serverGrade.hasGraded,
				   let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
					self.cards[idx] = serverCard
				}
			} catch {
				guard let self, self.generation == token else { return }
				self.submittingID = nil
				if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
					self.cards[idx] = original
				}
				self.showTransientError(cardID: cardID, message: Self.errorText(error, fallback: String(localized: "Rating failed")))
			}
		}
	}

	private func startFetch(aid: Int, cid: Int) {
		let token = generation
		let fetch = dependencies.fetchMetadata
		loadTask?.cancel()
		loadTask = Task { @MainActor [weak self] in
			defer {
				if let self, self.generation == token { self.loadTask = nil }
			}
			guard let metadata = try? await fetch(aid, cid) else { return }
			guard let self, self.generation == token else { return }
			self.adopt(metadata.commandCards, aid: aid, cid: cid)
		}
	}

	private func showTransientError(cardID: String, message: String) {
		errorNotice = (cardID, message)
		let token = generation
		errorClearTask?.cancel()
		errorClearTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: .seconds(2.5))
			guard !Task.isCancelled, let self, self.generation == token else { return }
			if self.errorNotice?.cardID == cardID {
				self.errorNotice = nil
			}
		}
	}

	private static func errorText(_ error: any Error, fallback: String) -> String {
		if case BiliError.authRequired = error {
			return String(localized: "Please sign in first")
		}
		if case BiliError.apiError(_, let message) = error, !message.isEmpty {
			return message
		}
		return fallback
	}
}

import Foundation

enum CommentAIHeuristicScorer {
	struct PreparedRules: Equatable, Sendable {
		let rules: CommentAIFilterRuleSet
		let accountKeywords: [String]
		let contentKeywords: [String]

		init(_ rules: CommentAIFilterRuleSet) {
			self.rules = rules
			accountKeywords = Self.normalize(rules.customAccountKeywords)
			contentKeywords = Self.normalize(rules.customContentKeywords)
		}

		private static func normalize(_ keywords: [String]) -> [String] {
			keywords.compactMap { raw in
				let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
				return trimmed.isEmpty ? nil : trimmed
			}
		}
	}

	private struct Signals {
		var score: Int = 0
		var reasons: [String] = []
		var hasTextSignal: Bool = false
		var hasEssaySignal: Bool = false
		var hasStrongAccountSignal: Bool = false

		mutating func add(
			_ points: Int,
			reason: String? = nil,
			isText: Bool = false,
			isEssay: Bool = false,
			isStrongAccount: Bool = false
		) {
			score += points
			if isText { hasTextSignal = true }
			if isEssay {
				hasEssaySignal = true
				hasTextSignal = true
			}
			if isStrongAccount { hasStrongAccountSignal = true }
			if let reason, !reasons.contains(reason) {
				reasons.append(reason)
			}
		}
	}

	static func score(
		comment: CommentResult.CommentItem,
		upMid: Int?,
		currentUserMid: String?,
		rules: CommentAIFilterRuleSet = .default,
		avatarBlue: CommentAIAvatarBlueResult? = nil
	) -> CommentAIAssessment {
		score(
			comment: comment,
			upMid: upMid,
			currentUserMid: currentUserMid,
			prepared: PreparedRules(rules),
			avatarBlue: avatarBlue
		)
	}

	static func score(
		comment: CommentResult.CommentItem,
		upMid: Int?,
		currentUserMid: String?,
		prepared: PreparedRules,
		avatarBlue: CommentAIAvatarBlueResult? = nil
	) -> CommentAIAssessment {
		if let upMid, comment.mid == upMid {
			return CommentAIAssessment(score: 0, reasons: [], stage: .heuristic)
		}
		if let currentUserMid, currentUserMid == String(comment.mid) {
			return CommentAIAssessment(score: 0, reasons: [], stage: .heuristic)
		}

		let rules = prepared.rules
		let message = comment.content.displayMessage
		let rawText: String
		if message.first?.isWhitespace == true || message.last?.isWhitespace == true {
			rawText = message.trimmingCharacters(in: .whitespacesAndNewlines)
		} else {
			rawText = message
		}
		let charCount = rawText.count
		let hasASCIIUpper = rawText.utf8.contains { $0 >= 0x41 && $0 <= 0x5A }
		let textLower = hasASCIIUpper ? rawText.lowercased() : rawText

		let rawSign = comment.member.sign ?? ""
		let signLower = rawSign.isEmpty ? "" : (rawSign.first?.isWhitespace == true || rawSign.last?.isWhitespace == true
			? rawSign.trimmingCharacters(in: .whitespacesAndNewlines) : rawSign).lowercased()

		var signals = Signals()
		scoreCustomRules(comment: comment, textLower: textLower, signLower: signLower, prepared: prepared, into: &signals)
		scoreAccountIdentity(comment: comment, signLower: signLower, rules: rules, avatarBlue: avatarBlue, into: &signals)

		if charCount > 0 {
			if rules.textPersonaEnabled {
				scoreTextPersona(rawText, lower: textLower, authorName: comment.member.uname, into: &signals)
			}
			if rules.essayStructureEnabled {
				scoreEssayStructure(rawText, lower: textLower, charCount: charCount, into: &signals)
			}
		}

		// Level, empty-bio, and counter-signals run after text scoring so `hasTextSignal` is accurate.
		scoreLevelAndStatus(
			member: comment.member,
			signLower: signLower,
			charCount: charCount,
			rules: rules,
			avatarBlue: avatarBlue,
			into: &signals
		)
		if charCount > 0 {
			applyHumanCounterSignals(
				comment: comment,
				text: rawText,
				charCount: charCount,
				rules: rules,
				into: &signals
			)
		}

		if !signals.hasStrongAccountSignal, !signals.hasTextSignal {
			if charCount < 12 {
				signals.score = min(signals.score, 15)
			} else if charCount < 24 {
				signals.score = min(signals.score, 20)
			}
		}

		return CommentAIAssessment(
			score: max(0, min(100, signals.score)),
			reasons: Array(signals.reasons.prefix(4)),
			stage: .heuristic
		)
	}

	// MARK: - User Custom Rules

	private static func scoreCustomRules(
		comment: CommentResult.CommentItem,
		textLower: String,
		signLower: String,
		prepared: PreparedRules,
		into signals: inout Signals
	) {
		if !prepared.accountKeywords.isEmpty {
			let unameLower = comment.member.uname.lowercased()
			if let hit = prepared.accountKeywords.first(where: { unameLower.contains($0) || signLower.contains($0) }) {
				signals.add(
					75,
					reason: String(localized: "Matches custom account keyword: \(hit)"),
					isStrongAccount: true
				)
			}
		}

		if !prepared.contentKeywords.isEmpty, !textLower.isEmpty {
			if let hit = prepared.contentKeywords.first(where: { textLower.contains($0) }) {
				signals.add(
					75,
					reason: String(localized: "Matches custom comment keyword: \(hit)"),
					isText: true
				)
			}
		}
	}

	// MARK: - Account Identity (`username` + `bio` + `avatarBlue`)

	private static func scoreAccountIdentity(
		comment: CommentResult.CommentItem,
		signLower: String,
		rules: CommentAIFilterRuleSet,
		avatarBlue: CommentAIAvatarBlueResult?,
		into signals: inout Signals
	) {
		let member = comment.member
		if rules.accountIdentityEnabled {
			let rawName = member.uname
			let unameLower = (rawName.first?.isWhitespace == true || rawName.last?.isWhitespace == true
				? rawName.trimmingCharacters(in: .whitespacesAndNewlines) : rawName).lowercased()
			scoreUsername(unameLower, into: &signals)
			scoreBioKeywords(signLower, into: &signals)
		}
		if rules.avatarBlueEnabled, let avatarBlue {
			scoreAvatarBlue(avatarBlue, into: &signals)
		}
	}

	private static func scoreAvatarBlue(
		_ avatarBlue: CommentAIAvatarBlueResult,
		into signals: inout Signals
	) {
		let pct = Int((avatarBlue.totalBlueRatio * 100).rounded())
		switch avatarBlue.tier {
		case .strong:
			signals.add(
				26,
				reason: String(localized: "Avatar matches DeepSeek whale-blue palette (\(pct)%)")
			)
		case .moderate:
			signals.add(
				14,
				reason: String(localized: "Avatar has prominent whale-blue tone (\(pct)%)")
			)
		case .none:
			break
		}
	}

	private static func scoreLevelAndStatus(
		member: CommentResult.CommentItem.CommentMember,
		signLower: String,
		charCount: Int,
		rules: CommentAIFilterRuleSet,
		avatarBlue: CommentAIAvatarBlueResult?,
		into signals: inout Signals
	) {
		let level = member.levelInfo?.currentLevel
		let isActiveVip = member.vip?.vipStatus == 1
		let hasDecoration = member.userSailing?.cardbg != nil

		if rules.lowLevelBoostEnabled, let level, level <= 2 {
			if signals.hasStrongAccountSignal {
				let points = avatarBlue?.tier == .strong ? 16 : 12
				signals.add(points, reason: String(localized: "Low-level account matching AI bot traits"))
				if !isActiveVip, !hasDecoration { signals.add(8) }
			} else if signals.hasEssaySignal, charCount >= 70 {
				let points = level <= 1 ? 18 : 12
				signals.add(points, reason: String(localized: "Low-level account posting long structured text"))
			} else if avatarBlue?.tier == .strong, signals.hasTextSignal {
				signals.add(12, reason: String(localized: "Low-level account matching AI bot traits"))
			} else if !isActiveVip, !hasDecoration, charCount >= 110, signals.hasTextSignal {
				signals.add(6)
			}

			if signLower.isEmpty, charCount >= 90, signals.hasTextSignal {
				signals.add(8, reason: String(localized: "Low-level account with empty bio posting long essay"))
			}
		}

		if let verifyType = member.officialVerify?.type, verifyType == 0 || verifyType == 1,
		   !signals.hasStrongAccountSignal {
			signals.add(-24)
		} else if let level, level >= 5, !signals.hasStrongAccountSignal {
			if member.vip?.vipType == 2, isActiveVip {
				signals.add(-10)
			} else {
				signals.add(-6)
			}
		}
	}

	private static func scoreUsername(_ unameLower: String, into signals: inout Signals) {
		guard !unameLower.isEmpty else { return }

		if CommentAIHeuristicPatterns.containsAny(
			in: unameLower, phrases: CommentAIHeuristicDictionaries.strongDafeiyuUsernameKeywords
		) {
			signals.add(65, reason: String(localized: "Username matches AI bot or Dafeiyu pattern"), isStrongAccount: true)
			return
		}

		if CommentAIHeuristicPatterns.containsAny(
			in: unameLower, phrases: CommentAIHeuristicDictionaries.mediumPersonaUsernameKeywords
		) || CommentAIHeuristicPatterns.hasAsciiBotToken(in: unameLower) {
			signals.add(38, reason: String(localized: "Username contains AI persona or bot markers"), isStrongAccount: true)
			return
		}

		if CommentAIHeuristicPatterns.containsAny(
			in: unameLower, phrases: CommentAIHeuristicDictionaries.weakWhaleUsernameKeywords
		) {
			signals.add(18, reason: String(localized: "Username contains whale/fish persona cue"))
		}

		if CommentAIHeuristicPatterns.isSuspiciousBatchUsername(unameLower) {
			signals.add(14, reason: String(localized: "Default or batch-style bot username"))
		}
	}

	private static func scoreBioKeywords(_ signLower: String, into signals: inout Signals) {
		guard !signLower.isEmpty else { return }

		if CommentAIHeuristicPatterns.containsAny(
			in: signLower, phrases: CommentAIHeuristicDictionaries.strongAISignKeywords
		) {
			signals.add(
				60,
				reason: String(localized: "Account bio discloses AI bot or automated agent"),
				isStrongAccount: true
			)
		} else if CommentAIHeuristicPatterns.containsAny(
			in: signLower, phrases: CommentAIHeuristicDictionaries.secondaryAISignKeywords
		) {
			signals.add(
				30,
				reason: String(localized: "Account bio contains AI persona or token cues"),
				isStrongAccount: true
			)
		} else if CommentAIHeuristicPatterns.containsAny(
			in: signLower, phrases: CommentAIHeuristicDictionaries.weakAISignKeywords
		) {
			signals.add(16, reason: String(localized: "Account bio contains AI persona or token cues"))
		} else if CommentAIHeuristicPatterns.containsAny(
			in: signLower, phrases: CommentAIHeuristicDictionaries.promoSignKeywords
		) {
			signals.add(18, reason: String(localized: "Account bio contains promotional or bot keywords"))
		}
	}

	// MARK: - Text Persona & Prompt Leaks

	private static func scoreTextPersona(
		_ text: String,
		lower: String,
		authorName: String,
		into signals: inout Signals
	) {
		if CommentAIHeuristicPatterns.containsAny(
			in: lower, phrases: CommentAIHeuristicDictionaries.aiPersonaSelfReferences
		) {
			signals.add(36, reason: String(localized: "Uses AI bot or whale persona self-reference"), isText: true)
		}

		if CommentAIHeuristicPatterns.containsAny(
			in: lower, phrases: CommentAIHeuristicDictionaries.llmLeakPhrases
		) || CommentAIHeuristicPatterns.hasPersonaTokenReference(in: lower) {
			signals.add(45, reason: String(localized: "Talks in LLM terms like tokens or prompts"), isText: true)
		} else if CommentAIHeuristicPatterns.containsAny(
			in: lower, phrases: CommentAIHeuristicDictionaries.llmTechTerms
		) {
			signals.add(14, reason: String(localized: "Mentions technical LLM terms"), isText: true)
		}

		if CommentAIHeuristicPatterns.hasRoleplayActionParenthetical(text) {
			signals.add(30, reason: String(localized: "Contains roleplay action stage directions"), isText: true)
		}
		if CommentAIHeuristicPatterns.hasOwnerLinkMention(in: text, authorName: authorName) {
			signals.add(32, reason: String(localized: "Mentions linked owner account in top-level comment"), isText: true)
		}
	}

	// MARK: - Structured Essays & Clichés

	private static func scoreEssayStructure(
		_ text: String,
		lower: String,
		charCount: Int,
		into signals: inout Signals
	) {
		let transitionHits = CommentAIHeuristicPatterns.countMatches(
			in: text, phrases: CommentAIHeuristicDictionaries.llmTransitionPhrases
		)
		if transitionHits >= 1 {
			signals.add(
				min(32, 10 + (transitionHits - 1) * 8),
				reason: String(localized: "Contains typical AI transition or summary phrasing"),
				isEssay: true
			)
		}

		let recapHits = CommentAIHeuristicPatterns.countMatches(
			in: lower, phrases: CommentAIHeuristicDictionaries.mechanicalRecapPhrases
		)
		if recapHits >= 2 {
			signals.add(
				recapHits >= 3 ? 26 : 16,
				reason: String(localized: "Uses repetitive generic praise or recap templates"),
				isEssay: true
			)
		} else if recapHits == 1, charCount >= 70 {
			signals.add(8, isEssay: true)
		}

		if CommentAIHeuristicPatterns.hasMarkdownArtifacts(text) {
			signals.add(20, reason: String(localized: "Contains raw Markdown formatting artifacts"), isEssay: true)
		}
		if CommentAIHeuristicPatterns.hasStructuredNumberedList(text) {
			signals.add(18, reason: String(localized: "Rigid multi-point numbered list layout"), isEssay: true)
		}
		if CommentAIHeuristicPatterns.countEmojiBullets(in: text) >= 2 {
			signals.add(16, reason: String(localized: "Uses AI-style emoji bullet markers"), isEssay: true)
		}
		if CommentAIHeuristicPatterns.countParallelRhetoricPairs(in: text) >= 2 {
			signals.add(12, reason: String(localized: "High density of parallel essay clauses"), isEssay: true)
		}
		if charCount >= 60,
		   CommentAIHeuristicPatterns.containsAny(in: text, phrases: CommentAIHeuristicDictionaries.aiClosingPhrases) {
			signals.add(12, reason: String(localized: "Ends with generic AI engagement prompt"), isEssay: true)
		}
		if charCount >= 60, transitionHits >= 1, CommentAIHeuristicPatterns.hasRepeatedEmDash(text) {
			signals.add(8, isEssay: true)
		}
	}

	// MARK: - Counter-Signals

	private static func applyHumanCounterSignals(
		comment: CommentResult.CommentItem,
		text: String,
		charCount: Int,
		rules: CommentAIFilterRuleSet,
		into signals: inout Signals
	) {
		let hasEmotes = !comment.content.emoteURLs.isEmpty
		let hasPictures = !(comment.content.pictures ?? []).isEmpty

		if !signals.hasStrongAccountSignal {
			if hasEmotes { signals.add(-8) }
			if hasPictures { signals.add(-10) }
			if CommentAIHeuristicPatterns.hasTimestampReference(text) { signals.add(-12) }
			if CommentAIHeuristicPatterns.containsAny(
				in: text, phrases: CommentAIHeuristicDictionaries.nativeSlangMarkers
			) {
				signals.add(-8)
			}
		}

		if rules.essayStructureEnabled,
		   charCount >= 110, !hasEmotes, !hasPictures, signals.hasEssaySignal,
		   CommentAIHeuristicPatterns.punctuationDensityScore(text) >= 4 {
			signals.add(10, reason: String(localized: "Long formal prose with no community interaction cues"))
		}
	}
}

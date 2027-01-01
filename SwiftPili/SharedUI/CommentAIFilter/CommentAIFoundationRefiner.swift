import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct CommentAIRefinementInput: Sendable {
	let rpid: Int
	let authorName: String
	let authorLevel: Int?
	let authorSign: String?
	let message: String
	let isReply: Bool
	let hasEmotes: Bool
	let hasPictures: Bool
	let avatarBlueTier: CommentAIAvatarBlueResult.Tier?
	let stage1: CommentAIAssessment
}

enum CommentAIFoundationRefiner {
	private static let inferenceTimeout: Duration = .seconds(12)

	static var isSystemConditionPermitted: Bool {
		let info = ProcessInfo.processInfo
		guard !info.isLowPowerModeEnabled else { return false }
		switch info.thermalState {
		case .serious, .critical: return false
		default: return true
		}
	}

	static func blendScore(stage1: Int, modelScore: Int) -> Int {
		let clampedModel = max(0, min(100, modelScore))
		let blended: Int
		if clampedModel <= 15 || clampedModel >= 85 {
			blended = (stage1 * 25 + clampedModel * 75) / 100
		} else {
			blended = (stage1 * 35 + clampedModel * 65) / 100
		}
		return max(0, min(100, blended))
	}

	static func refine(_ input: CommentAIRefinementInput) async -> CommentAIAssessment? {
		#if canImport(FoundationModels)
		guard #available(iOS 26.0, *) else { return nil }
		guard isSystemConditionPermitted else { return nil }
		guard SystemLanguageModel.default.isAvailable else { return nil }
		guard !Task.isCancelled else { return nil }

		do {
			return try await CommentAIFoundationRefinerGate.shared.run {
				try await performInferenceWithTimeout(input)
			}
		} catch {
			return nil
		}
		#else
		return nil
		#endif
	}

	#if canImport(FoundationModels)
	@available(iOS 26.0, *)
	private static func performInferenceWithTimeout(
		_ input: CommentAIRefinementInput
	) async throws -> CommentAIAssessment? {
		try await withThrowingTaskGroup(of: CommentAIAssessment?.self) { group in
			group.addTask {
				try await performInference(input)
			}
			group.addTask {
				try await Task.sleep(for: inferenceTimeout)
				throw CancellationError()
			}
			defer { group.cancelAll() }
			guard let result = try await group.next() else { return nil }
			return result
		}
	}

	@available(iOS 26.0, *)
	private static func performInference(
		_ input: CommentAIRefinementInput
	) async throws -> CommentAIAssessment? {
		try Task.checkCancellation()
		guard isSystemConditionPermitted, SystemLanguageModel.default.isAvailable else { return nil }

		let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
		let reasonLanguageRule = prefersChinese
			? "Write shortReason in concise Chinese (under 24 characters)."
			: "Write shortReason in concise English (under 48 characters)."

		let instructions = """
		You classify Bilibili comments to detect automated AI-bot accounts and LLM-generated spam
		(including "大肥鱼" / DeepSeek whale bots, OpenClaw/agent bots, prompt-leak replies, and formulaic AI recap essays).
		High-confidence AI cues: explicit AI/bot self-disclosure, whale/bot roleplay actions like (摇尾巴)/(拍肚皮),
		prompt/token banter, @owner links, or rigid Markdown/recap templates with generic engagement closings.
		Do NOT penalize genuine humans discussing GPUs, VRAM, LLMs, or tech terms, casual parenthetical jokes like (狗头)/(不是),
		authentic Bilibili slang, timestamps, or natural conversation.
		Give genuine human comments low scores (0-25) and clear AI comments high scores (70-100).
		\(reasonLanguageRule)
		"""
		let session = LanguageModelSession(instructions: instructions)
		let clippedMessage = String(input.message.prefix(420))
		let clippedSign = String((input.authorSign ?? "").prefix(120))
		let levelText = input.authorLevel.map { "Lv\($0)" } ?? "unknown"
		let stage1Summary = input.stage1.reasons.isEmpty
			? "none"
			: input.stage1.reasons.joined(separator: "; ")

		var contextBits: [String] = [input.isReply ? "reply" : "top-level"]
		if input.hasEmotes { contextBits.append("has-emotes") }
		if input.hasPictures { contextBits.append("has-pictures") }
		if let tier = input.avatarBlueTier, tier != .none {
			contextBits.append("whale-blue-avatar:\(tier)")
		}

		let prompt = """
		Author: \(input.authorName) (\(levelText))
		Bio: \(clippedSign.isEmpty ? "(empty)" : clippedSign)
		Context: \(contextBits.joined(separator: ", "))
		Offline heuristic score: \(input.stage1.score)/100 (signals: \(stage1Summary))
		Comment:
		\(clippedMessage)
		"""

		let response = try await session.respond(to: prompt, generating: CommentAIRefinementVerdict.self)
		try Task.checkCancellation()

		let blended = blendScore(stage1: input.stage1.score, modelScore: response.content.aiProbability)

		var reasons = input.stage1.reasons
		let trimmedReason = response.content.shortReason.trimmingCharacters(in: .whitespacesAndNewlines)
		if !trimmedReason.isEmpty {
			let formatted = String(localized: "On-device model: \(trimmedReason)")
			reasons.insert(formatted, at: 0)
		}
		return CommentAIAssessment(
			score: blended,
			reasons: Array(reasons.prefix(4)),
			stage: .refined
		)
	}
	#endif
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
private struct CommentAIRefinementVerdict {
	@Guide(description: "Integer score 0-100 estimating likelihood that this Bilibili comment is AI-bot generated.")
	var aiProbability: Int

	@Guide(description: "One concise reason summarizing the verdict in the requested language.")
	var shortReason: String
}
#endif

private actor CommentAIFoundationRefinerGate {
	static let shared = CommentAIFoundationRefinerGate()
	private static let maxPendingWaiters = 16

	private struct Waiter {
		let id: UUID
		let continuation: CheckedContinuation<Void, any Error>
	}

	private var isBusy = false
	private var waiters: [Waiter] = []

	func run<T: Sendable>(
		_ operation: @Sendable () async throws -> T
	) async throws -> T {
		try await acquire()
		defer { release() }
		try Task.checkCancellation()
		return try await operation()
	}

	private func acquire() async throws {
		try Task.checkCancellation()
		if !isBusy {
			isBusy = true
			return
		}
		let waiterID = UUID()
		try await withTaskCancellationHandler {
			try await self.waitForSlot(id: waiterID)
		} onCancel: {
			Task { await self.cancelWaiter(id: waiterID) }
		}
	}

	private func waitForSlot(id waiterID: UUID) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
			if Task.isCancelled {
				continuation.resume(throwing: CancellationError())
				return
			}
			if !isBusy {
				isBusy = true
				continuation.resume()
				return
			}
			// Drop oldest queued waiter if scrolled past when the queue is full.
			if waiters.count >= Self.maxPendingWaiters {
				let dropped = waiters.removeFirst()
				dropped.continuation.resume(throwing: CancellationError())
			}
			waiters.append(Waiter(id: waiterID, continuation: continuation))
		}
	}

	private func cancelWaiter(id: UUID) {
		guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
		let waiter = waiters.remove(at: index)
		waiter.continuation.resume(throwing: CancellationError())
	}

	private func release() {
		// LIFO prioritizes the most recently visible comment on screen.
		if let next = waiters.popLast() {
			next.continuation.resume()
			return
		}
		isBusy = false
	}
}

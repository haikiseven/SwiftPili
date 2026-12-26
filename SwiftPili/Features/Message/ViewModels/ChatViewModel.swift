import Foundation
import Observation

struct ChatAccountSource: Hashable, Sendable {
	let session: UUID
	let revision: UInt64
	let mid: String?
	let isLoggedIn: Bool

	@MainActor
	static func current(
		authManager: AuthManager = .shared,
		accountManager: AccountManager = .shared
	) -> Self {
		Self(
			session: authManager.sessionGeneration,
			revision: accountManager.identityRevision,
			mid: authManager.dedeUserID,
			isLoggedIn: authManager.isLoggedIn
		)
	}
}

@MainActor
@Observable
final class ChatViewModel {
	let talkerId: Int
	let source: ChatAccountSource
	@ObservationIgnored private let authManager: AuthManager
	@ObservationIgnored private let accountManager: AccountManager

	struct DisplayRow: Identifiable, Sendable {
		let message: SessionMsgsResult.ChatMessage
		let previousTimestamp: Int?

		var id: Int { message.id }
	}

	private(set) var messages: [SessionMsgsResult.ChatMessage] = []
	private(set) var displayRows: [DisplayRow] = []
	private(set) var rowsRevision: UInt64 = 0
	@ObservationIgnored private(set) var rowsSeries = UUID()
	@ObservationIgnored private var knownIDs = Set<Int>()
	private(set) var scrollTargetID: Int?
	private(set) var hasMore = false
	private(set) var loadedOnce = false
	private(set) var initialAttempted = false
	private(set) var initialFailure: String?
	private(set) var historyFailure: String?

	@ObservationIgnored private var minSeqno: Int?
	@ObservationIgnored private var latestSeqno: Int?
	@ObservationIgnored private var acknowledgedSeqno: Int?
	@ObservationIgnored private var runID: UUID?
	private var read: Read?
	@ObservationIgnored private var readWork: Task<Void, Never>?
	@ObservationIgnored private var catchUp: CatchUp?
	@ObservationIgnored private var failedKind: ReadKind?

	private enum ReadKind: Equatable { case initial, older, latest }
	private struct Read: Equatable {
		let id: UUID
		let run: UUID
		let kind: ReadKind
		let olderBoundary: Int?
	}
	private struct CatchUp {
		let boundary: Int?
		let knownIDs: Set<Int>
		var newestFirst: [SessionMsgsResult.ChatMessage] = []
		var nextEndSeqno: Int?
	}

	init(
		talkerId: Int,
		source: ChatAccountSource? = nil,
		authManager: AuthManager = .shared,
		accountManager: AccountManager = .shared
	) {
		self.talkerId = talkerId
		self.source = source ?? ChatAccountSource.current(
			authManager: authManager,
			accountManager: accountManager
		)
		self.authManager = authManager
		self.accountManager = accountManager
	}

	var myUID: Int? { source.mid.flatMap(Int.init) }
	var isAuthenticated: Bool {
		source.isLoggedIn && source == ChatAccountSource.current(
			authManager: authManager,
			accountManager: accountManager
		)
	}
	var isReading: Bool { read != nil }
	var isLoadingOlder: Bool { read?.kind == .older }

	func runWhileVisible() async {
		guard !Task.isCancelled, isAuthenticated else { return }
		let run = UUID()
		readWork?.cancel()
		read = nil
		readWork = nil
		runID = run
		defer {
			if runID == run { stopVisibleRun() }
		}
		await awaitRead(beginRead(loadedOnce ? .latest : .initial))
		var idlePolls = 0
		let backoffSeconds: [Int] = [5, 10, 20, 30]
		while isActive(run) {
			let intervalSeconds: Int
			if historyFailure != nil {
				intervalSeconds = 15
			} else {
				let base = backoffSeconds[min(idlePolls, backoffSeconds.count - 1)]
				intervalSeconds = ProcessInfo.processInfo.isLowPowerModeEnabled ? max(base, 15) : base
			}
			do {
				try await Task.sleep(for: .seconds(intervalSeconds))
			} catch { return }
			guard isActive(run) else { return }
			if loadedOnce {
				let previousSeqno = latestSeqno
				let previousCount = messages.count
				await awaitRead(beginRead(.latest))
				if latestSeqno != previousSeqno || messages.count != previousCount {
					idlePolls = 0
				} else {
					idlePolls = min(idlePolls + 1, backoffSeconds.count - 1)
				}
			}
		}
	}

	func stopVisibleRun() {
		runID = nil
		readWork?.cancel()
		read = nil
		readWork = nil
	}

	func retryInitial() { _ = beginRead(.initial) }
	func loadOlder() { _ = beginRead(.older) }
	func retryHistory() {
		guard let failedKind else { return }
		_ = beginRead(failedKind)
	}

	private func beginRead(_ kind: ReadKind) -> Task<Void, Never>? {
		guard let run = runID, isActive(run), read == nil || readWork?.isCancelled == true else { return nil }
		guard kind != .initial || !loadedOnce else { return nil }
		guard kind != .older || (hasMore && minSeqno != nil) else { return nil }
		let request = Read(id: UUID(), run: run, kind: kind, olderBoundary: minSeqno)
		read = request
		if kind == .initial {
			initialAttempted = true
			initialFailure = nil
		} else {
			historyFailure = nil
			failedKind = nil
		}
		let work = Task {
			defer {
				if read == request {
					read = nil
					readWork = nil
				}
			}
			await perform(request)
		}
		readWork = work
		return work
	}

	private func awaitRead(_ work: Task<Void, Never>?) async {
		guard let work else { return }
		await withTaskCancellationHandler {
			await work.value
		} onCancel: { work.cancel() }
	}

	private func isActive(_ run: UUID) -> Bool {
		!Task.isCancelled && runID == run && isAuthenticated
	}

	private func isCurrent(_ request: Read) -> Bool {
		read == request && isActive(request.run)
	}

	private func perform(_ request: Read) async {
		guard isCurrent(request) else { return }
		do {
			switch request.kind {
			case .initial, .older:
				let result = try await MessageAPI.getSessionMessages(
					talkerId: talkerId,
					endSeqno: request.kind == .older ? request.olderBoundary : nil
				)
				guard isCurrent(request) else { return }
				let incoming = try validMessages(result)
				let merged = mergingChatHistory(
					uniqueChatMessages(Array(incoming.reversed())), retaining: messages,
					preservingCurrentPayload: request.kind == .older,
					olderBoundary: request.kind == .older ? request.olderBoundary : nil
				)
				publishMessagesIfChanged(merged)
				minSeqno = result.minSeqno
				hasMore = result.hasMore == 1 && result.minSeqno != nil
					&& (request.kind == .initial || result.minSeqno != request.olderBoundary)
				if request.kind == .initial {
					latestSeqno = incoming.compactMap(\.msgSeqno).max()
					loadedOnce = true
					scrollTargetID = messages.last?.id
					await acknowledgeLatest(request)
				}
			case .latest:
				try await fetchLatest(request)
			}
		} catch {
			guard isCurrent(request), !(error is CancellationError),
				  (error as? BiliError)?.isCancellation != true else { return }
			if request.kind == .initial {
				initialFailure = error.localizedDescription
			} else {
				historyFailure = error.localizedDescription
				failedKind = request.kind
			}
			PlayerLog.log("[Chat] history failed talker=\(talkerId): \(error)")
		}
	}

	private func validMessages(_ result: SessionMsgsResult) throws -> [SessionMsgsResult.ChatMessage] {
		if let messages = result.messages { return messages }
		if result.hasMore == 0 { return [] }
		throw BiliError.decodingFailed(DecodingError.dataCorrupted(.init(
			codingPath: [], debugDescription: "Missing private-message history payload"
		)))
	}

	private func fetchLatest(_ request: Read) async throws {
		var pending: CatchUp
		if let existingCatchUp = catchUp {
			pending = existingCatchUp
		} else {
			pending = CatchUp(boundary: latestSeqno, knownIDs: knownIDs)
		}
		for _ in 0 ..< 4 {
			guard isCurrent(request) else { return }
			let result = try await MessageAPI.getSessionMessages(
				talkerId: talkerId, endSeqno: pending.nextEndSeqno
			)
			guard isCurrent(request) else { return }
			let incoming = try validMessages(result)
			pending.newestFirst.append(contentsOf: incoming)
			let reachedBoundary = incoming.contains { message in
				if let boundary = pending.boundary, let sequence = message.msgSeqno {
					return sequence <= boundary
				}
				return (message.msgKey != nil || message.msgSeqno != nil) && pending.knownIDs.contains(message.id)
			}
			if reachedBoundary || result.hasMore == 0 {
				let newestFirst = uniqueChatMessages(pending.newestFirst)
				mergeLatest(Array(newestFirst.reversed()))
				let nextLatest = max(latestSeqno ?? 0, newestFirst.compactMap(\.msgSeqno).max() ?? 0)
				if latestSeqno != nextLatest { latestSeqno = nextLatest }
				catchUp = nil
				await acknowledgeLatest(request)
				return
			}
			guard !incoming.isEmpty, let next = result.minSeqno,
				  next != pending.nextEndSeqno else {
				throw BiliError.decodingFailed(DecodingError.dataCorrupted(.init(
					codingPath: [], debugDescription: "Private-message history cursor did not advance"
				)))
			}
			pending.nextEndSeqno = next
			catchUp = pending
		}
	}

	private func acknowledgeLatest(_ request: Read) async {
		guard isCurrent(request), let latestSeqno, latestSeqno > (acknowledgedSeqno ?? 0) else { return }
		do {
			try await MessageAPI.markSessionRead(talkerId: talkerId, ackSeqno: latestSeqno)
			if source == .current() {
				MessageUnreadCenter.shared.acknowledge(talkerID: talkerId, through: latestSeqno)
			}
			guard isCurrent(request) else { return }
			acknowledgedSeqno = latestSeqno
		} catch {
			guard isCurrent(request), !error.isCancellation else { return }
			PlayerLog.log("[Chat] mark read failed: \(error)")
		}
	}

	func sendMessage(_ text: String) async throws {
		guard let run = runID, isActive(run) else { throw CancellationError() }
		let result = try await MessageAPI.sendMessage(receiverId: talkerId, content: text)
		guard isActive(run) else { return }
		let json = (try? JSONSerialization.data(withJSONObject: ["content": text]))
			.flatMap { String(data: $0, encoding: .utf8) }
		let message = SessionMsgsResult.ChatMessage(
			senderUid: myUID, receiverId: talkerId, msgType: 1, content: json ?? text,
			msgSeqno: nil, timestamp: Int(Date().timeIntervalSince1970),
			msgKey: result.msgKey ?? Int(Date().timeIntervalSince1970 * 1000), msgStatus: 0
		)
		if !messages.contains(where: { $0.id == message.id }) {
			let previousTimestamp = messages.last?.timestamp
			knownIDs.insert(message.id)
			messages.append(message)
			displayRows.append(DisplayRow(message: message, previousTimestamp: previousTimestamp))
			rowsRevision &+= 1
			scrollTargetID = message.id
		}
	}

	func sendImage(_ imageData: Data, width: Int, height: Int) async throws {
		guard let run = runID, isActive(run) else { throw CancellationError() }
		let uploaded = try await UploadAPI.uploadImage(imageData, filename: "dm_\(Int(Date().timeIntervalSince1970)).jpg")
		guard isActive(run) else { throw CancellationError() }
		let finalWidth = Int((uploaded.imageWidth ?? Double(width)).rounded())
		let finalHeight = Int((uploaded.imageHeight ?? Double(height)).rounded())
		let sizeKB = max(1.0, Double(imageData.count) / 1024.0)
		let result = try await MessageAPI.sendImageMessage(
			receiverId: talkerId,
			imageUrl: uploaded.imageUrl,
			width: finalWidth,
			height: finalHeight,
			sizeKB: sizeKB
		)
		guard isActive(run) else { return }
		let contentObj: [String: Any] = [
			"url": uploaded.imageUrl,
			"width": finalWidth,
			"height": finalHeight,
			"imageType": "jpeg",
			"original": 1,
			"size": sizeKB,
		]
		let json = (try? JSONSerialization.data(withJSONObject: contentObj))
			.flatMap { String(data: $0, encoding: .utf8) } ?? uploaded.imageUrl
		let message = SessionMsgsResult.ChatMessage(
			senderUid: myUID,
			receiverId: talkerId,
			msgType: 2,
			content: json,
			msgSeqno: nil,
			timestamp: Int(Date().timeIntervalSince1970),
			msgKey: result.msgKey ?? Int(Date().timeIntervalSince1970 * 1000),
			msgStatus: 0
		)
		if !messages.contains(where: { $0.id == message.id }) {
			let previousTimestamp = messages.last?.timestamp
			knownIDs.insert(message.id)
			messages.append(message)
			displayRows.append(DisplayRow(message: message, previousTimestamp: previousTimestamp))
			rowsRevision &+= 1
			scrollTargetID = message.id
		}
	}

	func recallMessage(_ message: SessionMsgsResult.ChatMessage) async {
		guard let run = runID, isActive(run),
			  ChatRecallPolicy.canRecall(message: message, myUID: myUID),
			  let msgKey = message.msgKey else { return }
		do {
			_ = try await MessageAPI.recallMessage(receiverId: talkerId, msgKey: msgKey)
			guard isActive(run) else { return }
			let updated = messages.map { item -> SessionMsgsResult.ChatMessage in
				guard item.id == message.id || item.msgKey == msgKey else { return item }
				return SessionMsgsResult.ChatMessage(
					senderUid: item.senderUid,
					receiverId: item.receiverId,
					msgType: 5,
					content: item.content,
					msgSeqno: item.msgSeqno,
					timestamp: item.timestamp,
					msgKey: item.msgKey,
					msgStatus: 1
				)
			}
			publishMessagesIfChanged(updated)
		} catch {
			guard isActive(run), !error.isCancellation else { return }
			AppNoticeCenter.shared.showError(error.localizedDescription)
		}
	}

	// The latest page usually repeats the existing tail. A recall, edit, gap or
	// unkeyed message needs the full reconciliation to preserve local messages.
	func mergeLatest(_ page: [SessionMsgsResult.ChatMessage]) {
		guard !page.isEmpty else { return }
		let overlap = page.prefix { knownIDs.contains($0.id) }.count
		let tail = page.dropFirst(overlap)
		let followsLast = if let last = messages.last?.msgSeqno, let first = page.first?.msgSeqno {
			first > last
		} else { false }
		if (overlap > 0 || messages.isEmpty || followsLast), overlap <= messages.count,
		   page.allSatisfy({ $0.msgKey != nil || $0.msgSeqno != nil }),
		   tail.allSatisfy({ !knownIDs.contains($0.id) }),
		   messages.suffix(overlap).elementsEqual(page.prefix(overlap), by: sameChatMessage) {
			guard !tail.isEmpty else { return }
			var previous = messages.last?.timestamp
			for message in tail {
				knownIDs.insert(message.id)
				displayRows.append(DisplayRow(message: message, previousTimestamp: previous))
				previous = message.timestamp
			}
			messages.append(contentsOf: tail)
			rowsRevision &+= 1
			return
		}
		publishMessagesIfChanged(mergingChatHistory(page, retaining: messages, preservingCurrentPayload: false))
	}

	private func publishMessagesIfChanged(_ next: [SessionMsgsResult.ChatMessage]) {
		guard !messages.elementsEqual(next, by: sameChatMessage) else { return }
		rowsSeries = UUID()
		knownIDs.removeAll(keepingCapacity: true)
		messages = next
		var rows: [DisplayRow] = []
		rows.reserveCapacity(next.count)
		var previousTimestamp: Int?
		for message in next {
			if message.msgKey != nil || message.msgSeqno != nil { knownIDs.insert(message.id) }
			rows.append(DisplayRow(message: message, previousTimestamp: previousTimestamp))
			previousTimestamp = message.timestamp
		}
		displayRows = rows
		rowsRevision &+= 1
	}
}

private func sameChatMessage(_ lhs: SessionMsgsResult.ChatMessage, _ rhs: SessionMsgsResult.ChatMessage) -> Bool {
	lhs.msgKey == rhs.msgKey && lhs.msgSeqno == rhs.msgSeqno && lhs.msgStatus == rhs.msgStatus
		&& lhs.msgType == rhs.msgType && lhs.timestamp == rhs.timestamp && lhs.senderUid == rhs.senderUid
		&& lhs.receiverId == rhs.receiverId && lhs.content == rhs.content
}

private func uniqueChatMessages(_ messages: [SessionMsgsResult.ChatMessage]) -> [SessionMsgsResult.ChatMessage] {
	var seen = Set<Int>()
	return messages.filter { message in
		(message.msgKey == nil && message.msgSeqno == nil) || seen.insert(message.id).inserted
	}
}

private func mergingChatHistory(
	_ fetched: [SessionMsgsResult.ChatMessage],
	retaining current: [SessionMsgsResult.ChatMessage],
	preservingCurrentPayload: Bool,
	olderBoundary: Int? = nil
) -> [SessionMsgsResult.ChatMessage] {
	let fetchedIDs = Set(fetched.map(\.id))
	var prefixes: [Int: [Int]] = [:]
	var commonRows: [Int: [SessionMsgsResult.ChatMessage]] = [:]
	var pending: [Int] = []
	var prefixedIndices = Set<Int>()
	for (index, message) in current.enumerated() {
		if fetchedIDs.contains(message.id) {
			if !pending.isEmpty {
				prefixes[message.id, default: []].append(contentsOf: pending)
				prefixedIndices.formUnion(pending)
				pending.removeAll(keepingCapacity: true)
			}
			if preservingCurrentPayload {
				commonRows[message.id, default: []].append(message)
			}
		} else {
			if let olderBoundary, let sequence = message.msgSeqno, sequence >= olderBoundary { continue }
			pending.append(index)
		}
	}

	var merged: [SessionMsgsResult.ChatMessage] = []
	var emittedCommonIDs = Set<Int>()
	merged.reserveCapacity(fetched.count + current.count)
	for message in fetched {
		if let prefix = prefixes.removeValue(forKey: message.id) {
			merged.append(contentsOf: prefix.map { current[$0] })
		}
		if let retained = commonRows[message.id] {
			if emittedCommonIDs.insert(message.id).inserted {
				merged.append(contentsOf: retained)
			}
		} else {
			merged.append(message)
		}
	}
	for (index, message) in current.enumerated()
		where !fetchedIDs.contains(message.id) && !prefixedIndices.contains(index) {
		merged.append(message)
	}
	return merged
}

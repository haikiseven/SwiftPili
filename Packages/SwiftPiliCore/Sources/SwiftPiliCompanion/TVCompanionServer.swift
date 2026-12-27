import Foundation
import Network
import os

public enum CompanionSessionEndReason: Equatable, Sendable {
	case stopped
	case expired
	case completed
}

public struct CompanionSession: Equatable, Sendable {
	public let id: UUID
	public let descriptor: CompanionPairingDescriptor
	public let createdAt: Date
	public let expiresAt: Date

	public init(
		id: UUID,
		descriptor: CompanionPairingDescriptor,
		createdAt: Date,
		expiresAt: Date
	) {
		self.id = id
		self.descriptor = descriptor
		self.createdAt = createdAt
		self.expiresAt = expiresAt
	}

	public var qrURL: URL? {
		try? descriptor.qrURL()
	}
}

public struct CompanionServerHandlers: Sendable {
	public var onConfigPush: (@Sendable (CompanionConfigPushPayload) async throws -> Void)?
	public var onGaiaValidation: (@Sendable (CompanionGaiaValidationPayload) async throws -> Void)?
	public var onRemoteInput: (@Sendable (CompanionRemoteInputPayload) async throws -> Void)?
	public var onSessionEnded: (@Sendable (CompanionSessionEndReason) async -> Void)?

	public init(
		onConfigPush: (@Sendable (CompanionConfigPushPayload) async throws -> Void)? = nil,
		onGaiaValidation: (@Sendable (CompanionGaiaValidationPayload) async throws -> Void)? = nil,
		onRemoteInput: (@Sendable (CompanionRemoteInputPayload) async throws -> Void)? = nil,
		onSessionEnded: (@Sendable (CompanionSessionEndReason) async -> Void)? = nil
	) {
		self.onConfigPush = onConfigPush
		self.onGaiaValidation = onGaiaValidation
		self.onRemoteInput = onRemoteInput
		self.onSessionEnded = onSessionEnded
	}
}

public actor TVCompanionServer {
	public static let defaultTTL: Duration = .seconds(300)
	private static let maxConcurrentConnections = 16
	private static let connectionIdleTimeout: Duration = .seconds(15)
	private static let maxInputCharacters = 2000

	private struct ActiveSession {
		let session: CompanionSession
		let handlers: CompanionServerHandlers
		var isConsumed: Bool = false
		var isProcessingGaia: Bool = false
	}

	private struct OKResponse: Codable, Sendable {
		let ok: Bool
	}

	private struct HealthResponse: Codable, Sendable {
		let ok: Bool
		let action: String
		let expiresAt: Date
	}

	private let queue = DispatchQueue(label: "com.swiftpili.companion.server")
	private var listener: NWListener?
	private var active: ActiveSession?
	private var connections: [UUID: NWConnection] = [:]
	private var ttlTask: Task<Void, Never>?

	public init() {}

	public var currentSession: CompanionSession? {
		active?.session
	}

	public var isRunning: Bool {
		listener != nil && active != nil
	}

	@discardableResult
	public func start(
		host: String? = nil,
		port: NWEndpoint.Port = .any,
		action: CompanionAction,
		gaiaChallenge: CompanionGaiaChallenge? = nil,
		inputContext: CompanionRemoteInputContext? = nil,
		ttl: Duration = TVCompanionServer.defaultTTL,
		handlers: CompanionServerHandlers = CompanionServerHandlers()
	) async throws -> CompanionSession {
		await stopInternal(reason: .stopped)

		let resolvedHost = host ?? CompanionLANAddress.currentLANIPv4Address() ?? "127.0.0.1"
		let token = try CompanionToken.generate()

		if action == .gaiaVerify {
			guard let gaiaChallenge,
				  !gaiaChallenge.gt.isEmpty,
				  !gaiaChallenge.challenge.isEmpty,
				  !gaiaChallenge.vtoken.isEmpty else {
				throw CompanionError.invalidPairingDescriptor
			}
		}

		let parameters = NWParameters.tcp
		parameters.allowLocalEndpointReuse = true

		let sessionID = UUID()
		let newListener = try NWListener(using: parameters, on: port)
		newListener.newConnectionHandler = { [weak self] connection in
			guard let self else {
				connection.cancel()
				return
			}
			Task { await self.acceptConnection(connection, sessionID: sessionID) }
		}
		let boundPort = try await awaitListenerReady(newListener)

		let now = Date()
		let ttlSeconds = Double(ttl.components.seconds) + Double(ttl.components.attoseconds) / 1e18
		let expiresAt = now.addingTimeInterval(max(0.05, ttlSeconds))
		let descriptor = CompanionPairingDescriptor(
			host: resolvedHost,
			port: boundPort,
			token: token,
			action: action,
			gaiaChallenge: gaiaChallenge,
			inputContext: inputContext
		)
		let session = CompanionSession(
			id: sessionID,
			descriptor: descriptor,
			createdAt: now,
			expiresAt: expiresAt
		)

		self.listener = newListener
		self.active = ActiveSession(session: session, handlers: handlers)

		newListener.stateUpdateHandler = { [weak self] state in
			guard let self else { return }
			if case .failed = state {
				Task { await self.stopInternalIfMatching(id: sessionID, reason: .stopped) }
			}
		}

		ttlTask = Task { [weak self] in
			do {
				try await Task.sleep(for: ttl)
			} catch {
				return
			}
			await self?.expireSessionIfMatching(id: sessionID)
		}

		return session
	}

	public func stop() async {
		await stopInternal(reason: .stopped)
	}

	private func expireSessionIfMatching(id: UUID) async {
		await stopInternalIfMatching(id: id, reason: .expired)
	}

	private func stopInternalIfMatching(id: UUID, reason: CompanionSessionEndReason) async {
		guard active?.session.id == id else { return }
		await stopInternal(reason: reason)
	}

	private func stopInternal(reason: CompanionSessionEndReason) async {
		ttlTask?.cancel()
		ttlTask = nil

		listener?.stateUpdateHandler = nil
		listener?.newConnectionHandler = nil
		listener?.cancel()
		listener = nil

		let openConnections = connections
		connections.removeAll()
		for connection in openConnections.values {
			connection.cancel()
		}

		let endedHandlers = active?.handlers
		active = nil
		if let onEnded = endedHandlers?.onSessionEnded {
			await onEnded(reason)
		}
	}

	private func awaitListenerReady(_ listener: NWListener) async throws -> UInt16 {
		try await withCheckedThrowingContinuation { continuation in
			let resolved = OSAllocatedUnfairLock(initialState: false)
			listener.stateUpdateHandler = { state in
				switch state {
				case .ready:
					let shouldResume = resolved.withLock { flag -> Bool in
						guard !flag else { return false }
						flag = true
						return true
					}
					guard shouldResume else { return }
					if let boundPort = listener.port?.rawValue, boundPort > 0 {
						continuation.resume(returning: boundPort)
					} else {
						listener.cancel()
						continuation.resume(throwing: CompanionError.serverUnavailable)
					}
				case .failed(let error):
					let shouldResume = resolved.withLock { flag -> Bool in
						guard !flag else { return false }
						flag = true
						return true
					}
					guard shouldResume else { return }
					listener.cancel()
					continuation.resume(throwing: CompanionError.serverBindFailed(error.localizedDescription))
				case .cancelled:
					let shouldResume = resolved.withLock { flag -> Bool in
						guard !flag else { return false }
						flag = true
						return true
					}
					guard shouldResume else { return }
					continuation.resume(throwing: CompanionError.serverUnavailable)
				default:
					break
				}
			}
			listener.start(queue: queue)
		}
	}

	private func acceptConnection(_ connection: NWConnection, sessionID: UUID) {
		guard active?.session.id == sessionID, connections.count < Self.maxConcurrentConnections else {
			connection.cancel()
			return
		}
		let connectionID = UUID()
		connections[connectionID] = connection

		Task {
			await runConnection(connection, id: connectionID, sessionID: sessionID)
		}
	}

	private func runConnection(_ connection: NWConnection, id: UUID, sessionID: UUID) async {
		defer {
			connections.removeValue(forKey: id)
			connection.cancel()
		}

		guard await waitUntilConnectionReady(connection) else {
			return
		}

		let readResult = await readHTTPRequest(from: connection)
		switch readResult {
		case .request(let request):
			let (response, closeAfterSend) = await routeRequest(request)
			let wireData = CompanionHTTPCodec.serialize(response)
			await sendAndFlush(wireData, on: connection)
			await awaitPeerClose(on: connection)
			if closeAfterSend {
				await stopInternalIfMatching(id: sessionID, reason: .completed)
			}
		case .errorResponse(let response):
			let wireData = CompanionHTTPCodec.serialize(response)
			await sendAndFlush(wireData, on: connection)
			await awaitPeerClose(on: connection)
		case .closed:
			break
		}
	}

	private enum ConnectionReadOutcome {
		case request(CompanionHTTPRequest)
		case errorResponse(CompanionHTTPResponse)
		case closed
	}

	private func waitUntilConnectionReady(_ connection: NWConnection) async -> Bool {
		await withCheckedContinuation { continuation in
			let resolved = OSAllocatedUnfairLock(initialState: false)
			connection.stateUpdateHandler = { state in
				switch state {
				case .ready:
					let shouldResume = resolved.withLock { flag -> Bool in
						guard !flag else { return false }
						flag = true
						return true
					}
					if shouldResume { continuation.resume(returning: true) }
				case .failed, .cancelled:
					let shouldResume = resolved.withLock { flag -> Bool in
						guard !flag else { return false }
						flag = true
						return true
					}
					if shouldResume { continuation.resume(returning: false) }
				default:
					break
				}
			}
			connection.start(queue: queue)
		}
	}

	private func readHTTPRequest(from connection: NWConnection) async -> ConnectionReadOutcome {
		let maxBufferBytes = CompanionHTTPCodec.maxHeaderBytes + CompanionHTTPCodec.maxBodyBytes
		var buffer = Data()

		let timeoutTask = Task {
			do {
				try await Task.sleep(for: Self.connectionIdleTimeout)
				connection.cancel()
			} catch {
				return
			}
		}
		defer { timeoutTask.cancel() }

		while true {
			let chunkResult = await receiveChunk(from: connection)
			if let data = chunkResult.data, !data.isEmpty {
				buffer.append(data)
				if buffer.count > maxBufferBytes {
					return .errorResponse(
						.error(statusCode: 413, code: "payload_too_large", message: "Request exceeds size limit.")
					)
				}
			}

			switch CompanionHTTPCodec.parseResult(from: buffer) {
			case .complete(let request, _):
				return .request(request)
			case .failure(let parseError):
				let statusCode = (parseError == .headerTooLarge || parseError == .bodyTooLarge) ? 413 : 400
				let code = (statusCode == 413) ? "payload_too_large" : "bad_request"
				return .errorResponse(
					.error(statusCode: statusCode, code: code, message: "Malformed or oversized HTTP request.")
				)
			case .incomplete:
				if chunkResult.isComplete || chunkResult.error != nil {
					if buffer.isEmpty {
						return .closed
					}
					return .errorResponse(
						.error(statusCode: 400, code: "bad_request", message: "Incomplete HTTP request.")
					)
				}
			}
		}
	}

	private func receiveChunk(
		from connection: NWConnection
	) async -> (data: Data?, isComplete: Bool, error: NWError?) {
		await withCheckedContinuation { continuation in
			connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
				continuation.resume(returning: (data, isComplete, error))
			}
		}
	}

	private func sendAndFlush(_ data: Data, on connection: NWConnection) async {
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			connection.send(
				content: data,
				contentContext: .finalMessage,
				isComplete: true,
				completion: .contentProcessed { _ in
					continuation.resume()
				}
			)
		}
	}

	private func awaitPeerClose(on connection: NWConnection) async {
		await withTaskGroup(of: Void.self) { group in
			group.addTask {
				_ = await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
					connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
						continuation.resume()
					}
				}
			}
			group.addTask {
				do {
					try await Task.sleep(for: .seconds(1))
					connection.cancel()
				} catch {
					return
				}
			}
			await group.next()
			group.cancelAll()
		}
	}

	private func routeRequest(_ request: CompanionHTTPRequest) async -> (CompanionHTTPResponse, Bool) {
		guard let current = active else {
			return (.error(statusCode: 410, code: "session_closed", message: "Pairing session is closed."), false)
		}

		if Date() >= current.session.expiresAt {
			await stopInternal(reason: .expired)
			return (.error(statusCode: 410, code: "session_expired", message: "Pairing session has expired."), false)
		}

		if current.isConsumed {
			return (.error(statusCode: 410, code: "session_consumed", message: "Pairing session already completed."), false)
		}

		switch (request.method, request.path) {
		case ("GET", "/health"):
			return (handleHealth(request, session: current.session), false)

		case ("GET", "/input"):
			return (handleWebInputPage(request, session: current.session), false)

		case ("POST", "/api/v1/config"):
			let response = await handleConfigPush(request, current: current)
			return (response, false)

		case ("POST", "/api/v1/gaia-result"):
			return await handleGaiaResult(request, sessionID: current.session.id)

		case ("POST", "/api/v1/input"):
			let response = await handleRemoteInput(request, current: current)
			return (response, false)

		case (_, "/health"), (_, "/input"), (_, "/api/v1/config"), (_, "/api/v1/gaia-result"), (_, "/api/v1/input"):
			return (.error(statusCode: 405, code: "method_not_allowed", message: "Method not allowed."), false)

		default:
			return (.error(statusCode: 404, code: "not_found", message: "Unknown companion endpoint."), false)
		}
	}

	private func isAuthorized(_ request: CompanionHTTPRequest, session: CompanionSession, allowQueryToken: Bool) -> Bool {
		let candidate = allowQueryToken ? request.extractedToken() : request.bearerToken
		guard let candidate else { return false }
		return CompanionHTTPCodec.constantTimeEquals(candidate, session.descriptor.token)
	}

	private func handleHealth(_ request: CompanionHTTPRequest, session: CompanionSession) -> CompanionHTTPResponse {
		guard isAuthorized(request, session: session, allowQueryToken: true) else {
			return .error(statusCode: 401, code: "unauthorized", message: "Invalid or missing companion token.")
		}
		let payload = HealthResponse(
			ok: true,
			action: session.descriptor.action.rawValue,
			expiresAt: session.expiresAt
		)
		return (try? .json(statusCode: 200, value: payload))
			?? .error(statusCode: 500, code: "encode_failed", message: "Failed to encode health response.")
	}

	private func handleWebInputPage(_ request: CompanionHTTPRequest, session: CompanionSession) -> CompanionHTTPResponse {
		guard isAuthorized(request, session: session, allowQueryToken: true) else {
			return .error(statusCode: 401, code: "unauthorized", message: "Invalid or missing companion token.")
		}
		guard session.descriptor.action == .remoteInput else {
			return .error(statusCode: 403, code: "action_mismatch", message: "Session is not configured for remote input.")
		}
		let html = CompanionWebInputPage.render(
			token: session.descriptor.token,
			context: session.descriptor.inputContext
		)
		return .html(html, statusCode: 200)
	}

	private func handleConfigPush(
		_ request: CompanionHTTPRequest,
		current: ActiveSession
	) async -> CompanionHTTPResponse {
		guard isAuthorized(request, session: current.session, allowQueryToken: false) else {
			return .error(statusCode: 401, code: "unauthorized", message: "Invalid or missing bearer token.")
		}
		guard current.session.descriptor.action == .configPush else {
			return .error(statusCode: 403, code: "action_mismatch", message: "Session is not configured for config push.")
		}
		let payload: CompanionConfigPushPayload
		do {
			payload = try CompanionJSONCoding.decoder.decode(CompanionConfigPushPayload.self, from: request.body)
		} catch {
			return .error(statusCode: 400, code: "invalid_json", message: "Invalid configuration payload.")
		}

		do {
			try CompanionStorageBudget.validate(payload)
		} catch let error as CompanionError {
			return .error(statusCode: 413, code: "payload_too_large", message: error.localizedDescription)
		} catch {
			return .error(statusCode: 422, code: "budget_check_failed", message: "Configuration budget check failed.")
		}

		do {
			try await current.handlers.onConfigPush?(payload)
			return (try? .json(statusCode: 200, value: OKResponse(ok: true)))
				?? .error(statusCode: 500, code: "encode_failed", message: "Failed to encode response.")
		} catch {
			return .error(statusCode: 422, code: "handler_rejected", message: error.localizedDescription)
		}
	}

	private func handleGaiaResult(
		_ request: CompanionHTTPRequest,
		sessionID: UUID
	) async -> (CompanionHTTPResponse, Bool) {
		guard let current = active, current.session.id == sessionID else {
			return (.error(statusCode: 410, code: "session_closed", message: "Pairing session is closed."), false)
		}
		guard isAuthorized(request, session: current.session, allowQueryToken: false) else {
			return (.error(statusCode: 401, code: "unauthorized", message: "Invalid or missing bearer token."), false)
		}
		guard current.session.descriptor.action == .gaiaVerify else {
			return (.error(statusCode: 403, code: "action_mismatch", message: "Session is not configured for Gaia verification."), false)
		}
		if current.isConsumed || current.isProcessingGaia {
			return (.error(statusCode: 410, code: "session_consumed", message: "Gaia session has already been used."), false)
		}

		let payload: CompanionGaiaValidationPayload
		do {
			payload = try CompanionJSONCoding.decoder.decode(CompanionGaiaValidationPayload.self, from: request.body)
		} catch {
			return (.error(statusCode: 400, code: "invalid_json", message: "Invalid Gaia validation payload."), false)
		}

		guard !payload.validate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  !payload.seccode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  !payload.challenge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  !payload.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			return (.error(statusCode: 422, code: "invalid_payload", message: "Gaia validation fields cannot be empty."), false)
		}

		if let expected = current.session.descriptor.gaiaChallenge,
		   payload.challenge != expected.challenge || payload.token != expected.vtoken {
			return (.error(statusCode: 422, code: "challenge_mismatch", message: "Gaia challenge or token does not match active session."), false)
		}

		active?.isProcessingGaia = true
		do {
			try await current.handlers.onGaiaValidation?(payload)
		} catch {
			if active?.session.id == sessionID {
				active?.isProcessingGaia = false
			}
			return (.error(statusCode: 422, code: "handler_rejected", message: error.localizedDescription), false)
		}

		if active?.session.id == sessionID {
			active?.isProcessingGaia = false
			active?.isConsumed = true
		}

		let okResponse = (try? CompanionHTTPResponse.json(statusCode: 200, value: OKResponse(ok: true)))
			?? .error(statusCode: 500, code: "encode_failed", message: "Failed to encode response.")
		return (okResponse, true)
	}

	private func handleRemoteInput(
		_ request: CompanionHTTPRequest,
		current: ActiveSession
	) async -> CompanionHTTPResponse {
		guard isAuthorized(request, session: current.session, allowQueryToken: false) else {
			return .error(statusCode: 401, code: "unauthorized", message: "Invalid or missing bearer token.")
		}
		guard current.session.descriptor.action == .remoteInput else {
			return .error(statusCode: 403, code: "action_mismatch", message: "Session is not configured for remote input.")
		}

		let payload: CompanionRemoteInputPayload
		do {
			payload = try CompanionJSONCoding.decoder.decode(CompanionRemoteInputPayload.self, from: request.body)
		} catch {
			return .error(statusCode: 400, code: "invalid_json", message: "Invalid remote input payload.")
		}

		let trimmedText = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmedText.isEmpty else {
			return .error(statusCode: 422, code: "empty_text", message: "Input text cannot be empty.")
		}
		guard trimmedText.count <= Self.maxInputCharacters else {
			return .error(statusCode: 422, code: "text_too_long", message: "Input text exceeds maximum length.")
		}

		let normalizedPayload = CompanionRemoteInputPayload(
			kind: payload.kind,
			text: trimmedText,
			danmakuColor: payload.danmakuColor,
			danmakuMode: payload.danmakuMode
		)

		do {
			try await current.handlers.onRemoteInput?(normalizedPayload)
			return (try? .json(statusCode: 200, value: OKResponse(ok: true)))
				?? .error(statusCode: 500, code: "encode_failed", message: "Failed to encode response.")
		} catch {
			return .error(statusCode: 422, code: "handler_rejected", message: error.localizedDescription)
		}
	}
}

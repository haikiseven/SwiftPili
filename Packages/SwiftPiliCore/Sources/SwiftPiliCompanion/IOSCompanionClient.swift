import Foundation

public final class IOSCompanionClient: Sendable {
	private let session: URLSession
	private let timeout: TimeInterval

	public init(
		session: URLSession = IOSCompanionClient.makeDefaultSession(),
		timeout: TimeInterval = 10
	) {
		self.session = session
		self.timeout = timeout
	}

	public static func makeDefaultSession() -> URLSession {
		let config = URLSessionConfiguration.ephemeral
		config.timeoutIntervalForRequest = 10
		config.timeoutIntervalForResource = 15
		config.waitsForConnectivity = false
		config.httpShouldSetCookies = false
		config.httpCookieAcceptPolicy = .never
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		config.urlCache = nil
		config.requestCachePolicy = .reloadIgnoringLocalCacheData
		return URLSession(configuration: config, delegate: NoCompanionRedirects(), delegateQueue: nil)
	}

	public func parsePairingURL(_ urlString: String) throws -> CompanionPairingDescriptor {
		guard let url = URL(string: urlString) else {
			throw CompanionError.invalidPairingURL
		}
		return try parsePairingURL(url)
	}

	public func parsePairingURL(_ url: URL) throws -> CompanionPairingDescriptor {
		guard url.scheme?.lowercased() == CompanionPairingDescriptor.customScheme else {
			throw CompanionError.invalidPairingURL
		}
		return try CompanionPairingDescriptor.parse(url: url)
	}

	public func checkHealth(descriptor: CompanionPairingDescriptor) async throws {
		let url = try endpointURL(path: "/health", descriptor: descriptor)
		var request = URLRequest(url: url, timeoutInterval: timeout)
		request.httpMethod = "GET"
		request.setValue("Bearer \(descriptor.token)", forHTTPHeaderField: "Authorization")
		try await perform(request)
	}

	public func pushConfig(
		_ payload: CompanionConfigPushPayload,
		to descriptor: CompanionPairingDescriptor
	) async throws {
		guard descriptor.action == .configPush else {
			throw CompanionError.actionMismatch(expected: .configPush, actual: descriptor.action)
		}
		try CompanionStorageBudget.validate(payload)
		let body = try CompanionJSONCoding.encoder.encode(payload)
		try await postJSON(path: "/api/v1/config", body: body, descriptor: descriptor)
	}

	public func submitGaiaValidation(
		_ payload: CompanionGaiaValidationPayload,
		to descriptor: CompanionPairingDescriptor
	) async throws {
		guard descriptor.action == .gaiaVerify else {
			throw CompanionError.actionMismatch(expected: .gaiaVerify, actual: descriptor.action)
		}
		let body = try CompanionJSONCoding.encoder.encode(payload)
		try await postJSON(path: "/api/v1/gaia-result", body: body, descriptor: descriptor)
	}

	public func submitRemoteInput(
		_ payload: CompanionRemoteInputPayload,
		to descriptor: CompanionPairingDescriptor
	) async throws {
		guard descriptor.action == .remoteInput else {
			throw CompanionError.actionMismatch(expected: .remoteInput, actual: descriptor.action)
		}
		let body = try CompanionJSONCoding.encoder.encode(payload)
		try await postJSON(path: "/api/v1/input", body: body, descriptor: descriptor)
	}

	private func postJSON(
		path: String,
		body: Data,
		descriptor: CompanionPairingDescriptor
	) async throws {
		let url = try endpointURL(path: path, descriptor: descriptor)
		var request = URLRequest(url: url, timeoutInterval: timeout)
		request.httpMethod = "POST"
		request.httpBody = body
		request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
		request.setValue("Bearer \(descriptor.token)", forHTTPHeaderField: "Authorization")
		try await perform(request)
	}

	private func endpointURL(path: String, descriptor: CompanionPairingDescriptor) throws -> URL {
		guard CompanionPairingDescriptor.isAllowedLocalNetworkHost(descriptor.host) else {
			throw CompanionError.untrustedHost(descriptor.host)
		}
		var components = URLComponents()
		components.scheme = "http"
		components.host = descriptor.host
		components.port = Int(descriptor.port)
		components.path = path
		guard let url = components.url else {
			throw CompanionError.invalidPairingDescriptor
		}
		return url
	}

	private func perform(_ request: URLRequest) async throws {
		let data: Data
		let response: URLResponse
		do {
			(data, response) = try await session.data(for: request)
		} catch {
			throw CompanionError.transportFailed(error.localizedDescription)
		}

		guard let httpResponse = response as? HTTPURLResponse else {
			throw CompanionError.invalidServerResponse
		}

		guard (200...299).contains(httpResponse.statusCode) else {
			let envelope = try? CompanionJSONCoding.decoder.decode(CompanionErrorEnvelope.self, from: data)
			throw CompanionError.serverRejected(
				statusCode: httpResponse.statusCode,
				code: envelope?.code,
				message: envelope?.message
			)
		}
	}
}

private final class NoCompanionRedirects: NSObject, URLSessionTaskDelegate, Sendable {
	func urlSession(
		_ session: URLSession,
		task: URLSessionTask,
		willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest,
		completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

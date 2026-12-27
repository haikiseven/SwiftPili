import Foundation

public final class BiliAPIClient: Sendable {
	public static let shared = BiliAPIClient()

	public static let defaultUserAgent =
		"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
		+ "(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
	public static let secCHUA = "\"Chromium\";v=\"134\", \"Not:A-Brand\";v=\"24\", \"Google Chrome\";v=\"134\""
	public static let secCHUAMobile = "?0"
	public static let secCHUAPlatform = "\"macOS\""
	public static let defaultAcceptLanguage = "zh-CN,zh;q=0.9,en;q=0.8"
	public static let defaultReferer = "https://www.bilibili.com/"
	public static let liveReferer = "https://live.bilibili.com/"
	public static let defaultOrigin = "https://www.bilibili.com"

	public static let defaultWebHeaders: [String: String] = [
		"User-Agent": defaultUserAgent,
		"Referer": defaultReferer,
		"Accept": "application/json, text/plain, */*",
		"Accept-Language": defaultAcceptLanguage,
		"Sec-CH-UA": secCHUA,
		"Sec-CH-UA-Mobile": secCHUAMobile,
		"Sec-CH-UA-Platform": secCHUAPlatform,
		"Sec-Fetch-Dest": "empty",
		"Sec-Fetch-Mode": "cors",
		"Sec-Fetch-Site": "same-site",
	]

	public static let defaultImageHeaders: [String: String] = [
		"User-Agent": defaultUserAgent,
		"Referer": defaultReferer,
		"Accept": "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
		"Accept-Language": defaultAcceptLanguage,
		"Sec-CH-UA": secCHUA,
		"Sec-CH-UA-Mobile": secCHUAMobile,
		"Sec-CH-UA-Platform": secCHUAPlatform,
		"Sec-Fetch-Dest": "image",
		"Sec-Fetch-Mode": "no-cors",
		"Sec-Fetch-Site": "cross-site",
	]

	public enum CookiePolicy: Sendable {
		case shared
		/// Keep the explicit account cookies and the app's device cookies.
		/// Ignore all other shared cookies and all response cookies.
		case isolated
		/// Android App API calls: ephemeral session with no Web Chrome headers and no Web cookies.
		case anonymousApp
	}

	private let isolatedSession: URLSession
	private let appSession: URLSession
	private let session: URLSession

	private init() {
		let config = URLSessionConfiguration.default
		config.httpAdditionalHeaders = Self.defaultWebHeaders
		config.httpCookieAcceptPolicy = .always
		config.httpShouldSetCookies = true
		config.httpCookieStorage = .shared
		config.urlCache = nil
		config.requestCachePolicy = .reloadIgnoringLocalCacheData
		config.timeoutIntervalForRequest = BiliAPIRetryPolicy.perAttemptInactivityTimeout
		self.session = URLSession(configuration: config)

		// URLSession copies its configuration. Only isolated requests use manual cookies.
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		config.httpShouldSetCookies = false
		config.httpCookieAcceptPolicy = .never
		isolatedSession = URLSession(configuration: config, delegate: NoAPIRedirects(), delegateQueue: nil)

		let appConfig = URLSessionConfiguration.ephemeral
		appConfig.httpCookieStorage = nil
		appConfig.urlCredentialStorage = nil
		appConfig.httpShouldSetCookies = false
		appConfig.httpCookieAcceptPolicy = .never
		appConfig.urlCache = nil
		appConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
		appConfig.timeoutIntervalForRequest = BiliAPIRetryPolicy.perAttemptInactivityTimeout
		appSession = URLSession(configuration: appConfig, delegate: NoAPIRedirects(), delegateQueue: nil)
	}

	fileprivate struct RequestResult: Sendable {
		let data: Data
		let response: HTTPURLResponse
		let didRefreshWBI: Bool
	}

	fileprivate enum TransientStatusAction: Sendable {
		case proceed
		case retry
		case retryWithWBIRefresh
	}

	public func request<T: Decodable>(
		_ endpoint: BiliEndpoint,
		type: T.Type = T.self,
		cookiePolicy: CookiePolicy = .shared
	) async throws(BiliError) -> T {
		var didRefreshWBI = false
		var didVerifyGaia = false
		let isInternal = BiliRiskControlCircuitBreaker.isInternalRecoveryPath(endpoint.path)

		while true {
			PlayerLog.log("[API] \(endpoint.method.rawValue) \(endpoint.path)")
			let result = try await performRequest(
				endpoint,
				allowHTTP412WBIRefresh: !didRefreshWBI,
				cookiePolicy: cookiePolicy
			)
			didRefreshWBI = didRefreshWBI || result.didRefreshWBI

			let httpResponse = result.response
			guard (200...299).contains(httpResponse.statusCode) else {
				if httpResponse.statusCode == 412 {
					let retryAfter = HTTPRetryAfter.delay(
						httpResponse.value(forHTTPHeaderField: "Retry-After")
					)
					let cooldown = await recordRiskControlAndRecover(
						for: endpoint,
						retryAfter: retryAfter,
						awaitRecovery: canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI)
					)
					if canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI) {
						if Task.isCancelled { throw .network(URLError(.cancelled)) }
						didRefreshWBI = true
						PlayerLog.log(
							"[API] HTTP 412 for WBI GET \(endpoint.path) — refreshed fingerprint & retrying once"
						)
						await WBISigner.shared.invalidate()
						if cooldown > 0 { try await sleepForRetry(cooldown) }
						continue
					}
				}
				PlayerLog.log("[API] HTTP \(httpResponse.statusCode) for \(endpoint.path)")
				throw httpError(from: httpResponse)
			}

			if !didVerifyGaia,
			   cookiePolicy == .shared,
			   !isInternal,
			   let voucher = BiliGaiaVoucherDetector.extractVoucher(from: result.data) {
				didVerifyGaia = true
				PlayerLog.log("[API] \(endpoint.path) returned v_voucher — starting Gaia verification")
				if await BiliGaiaVerifier.shared.verify(vVoucher: voucher) != nil {
					continue
				}
			}

			let decoder = JSONDecoder()
			let wrapper: BiliResponse<T>
			do {
				wrapper = try decoder.decode(BiliResponse<T>.self, from: result.data)
			} catch {
				let preview = String(data: result.data.prefix(500), encoding: .utf8) ?? "<binary>"
				PlayerLog.log("[API] Decode error for \(endpoint.path): \(error)\nResponse: \(preview)")
				throw .decodingFailed(error)
			}

			guard wrapper.code == 0 else {
				if wrapper.code == -352 || wrapper.code == -412 {
					let cooldown = await recordRiskControlAndRecover(
						for: endpoint,
						retryAfter: nil,
						awaitRecovery: canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI)
					)
					if canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI) {
						if Task.isCancelled { throw .network(URLError(.cancelled)) }
						didRefreshWBI = true
						PlayerLog.log(
							"[API] \(endpoint.path) WBI code=\(wrapper.code) — refreshed fingerprint & retrying once"
						)
						await WBISigner.shared.invalidate()
						if cooldown > 0 { try await sleepForRetry(cooldown) }
						continue
					}
				} else if canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI),
				   BiliAPIRetryPolicy.isRetryableWBIErrorCode(wrapper.code) {
					if Task.isCancelled { throw .network(URLError(.cancelled)) }
					didRefreshWBI = true
					PlayerLog.log(
						"[API] \(endpoint.path) WBI code=\(wrapper.code) — refreshing WBI key and retrying once"
					)
					await WBISigner.shared.invalidate()
					continue
				}
				let preview = String(data: result.data.prefix(300), encoding: .utf8) ?? "<binary>"
				PlayerLog.log("[API] \(endpoint.path) code=\(wrapper.code): \(preview)")
				throw .apiError(code: wrapper.code, message: wrapper.message)
			}

			if !isInternal {
				await BiliRiskControlCircuitBreaker.shared.recordSuccess()
			}

			return try unwrapResponseData(
				wrapper,
				rawData: result.data,
				endpoint: endpoint,
				decoder: decoder
			)
		}
	}

	public func requestRaw(_ endpoint: BiliEndpoint) async throws(BiliError) -> Data {
		let (data, httpResponse) = try await requestRawResponse(endpoint)

		guard (200...299).contains(httpResponse.statusCode) else {
			PlayerLog.log("[API] HTTP \(httpResponse.statusCode) for \(endpoint.path)")
			throw httpError(from: httpResponse)
		}

		return data
	}

	public func requestRawResponse(
		_ endpoint: BiliEndpoint
	) async throws(BiliError) -> (Data, HTTPURLResponse) {
		let result = try await performRequest(endpoint, allowHTTP412WBIRefresh: true)
		return (result.data, result.response)
	}

	private func performRequest(
		_ endpoint: BiliEndpoint,
		allowHTTP412WBIRefresh: Bool,
		cookiePolicy: CookiePolicy = .shared
	) async throws(BiliError) -> RequestResult {
		if cookiePolicy != .anonymousApp {
			await AuthManager.shared.ensureCookiesReady()
		}
		let maxAttempts = BiliAPIRetryPolicy.maxAttempts(for: endpoint.method)
		let requestSession: URLSession = switch cookiePolicy {
		case .shared: session
		case .isolated: isolatedSession
		case .anonymousApp: appSession
		}
		var cachedRequest: URLRequest?
		var didRefreshWBI = false
		let isInternal = BiliRiskControlCircuitBreaker.isInternalRecoveryPath(endpoint.path)

		for attempt in 1 ... maxAttempts {
			if Task.isCancelled { throw .network(URLError(.cancelled)) }

			if !isInternal {
				let cooldown = await BiliRiskControlCircuitBreaker.shared.cooldownRemaining()
				if cooldown > 0 {
					PlayerLog.log(
						"[API] Circuit breaker active for \(endpoint.path) — waiting "
							+ String(format: "%.2fs", cooldown)
					)
					try await sleepForRetry(cooldown)
				}
			}

			let urlRequest: URLRequest
			if let existing = cachedRequest {
				urlRequest = existing
			} else {
				guard let built = try await buildRequestOrRetry(
					endpoint,
					attempt: attempt,
					maxAttempts: maxAttempts
				) else {
					continue
				}
				switch cookiePolicy {
				case .shared, .anonymousApp:
					urlRequest = built
				case .isolated:
					guard let url = built.url, url.scheme == "https", url.host == "api.bilibili.com",
						  url.port == nil || url.port == 443 else { throw .network(URLError(.badURL)) }
					urlRequest = Self.isolatingCookies(in: built, for: url)
				}
				cachedRequest = urlRequest
			}

			guard let (data, httpResponse) = try await executeAttemptOrRetry(
				urlRequest,
				session: requestSession,
				endpoint: endpoint,
				attempt: attempt,
				maxAttempts: maxAttempts
			) else {
				continue
			}

			switch try await handleTransientHTTPStatus(
				httpResponse,
				endpoint: endpoint,
				attempt: attempt,
				maxAttempts: maxAttempts
			) {
			case .proceed:
				return RequestResult(data: data, response: httpResponse, didRefreshWBI: didRefreshWBI)
			case .retry:
				continue
			case .retryWithWBIRefresh:
				if allowHTTP412WBIRefresh,
				   canRefreshWBI(for: endpoint, didRefreshWBI: didRefreshWBI) {
					didRefreshWBI = true
					cachedRequest = nil
					PlayerLog.log(
						"[API] HTTP 412 for WBI GET \(endpoint.path) — refreshing WBI key before retry"
					)
					await WBISigner.shared.invalidate()
				}
				continue
			}
		}
		throw .network(URLError(.unknown))
	}

	private static var deviceCookieNames: Set<String> { BuvidManager.deviceCookieNames }

	private static func isolatingCookies(in original: URLRequest, for url: URL) -> URLRequest {
		var request = original
		request.httpShouldHandleCookies = false
		let deviceCookies = HTTPCookieStorage.shared.cookies(for: url)?.filter {
			deviceCookieNames.contains($0.name)
		} ?? []
		let deviceHeader = HTTPCookie.requestHeaderFields(with: deviceCookies)["Cookie"]
		let fields = [request.value(forHTTPHeaderField: "Cookie"), deviceHeader].compactMap { $0 }
			.filter { !$0.isEmpty }
		request.setValue(fields.isEmpty ? nil : fields.joined(separator: "; "), forHTTPHeaderField: "Cookie")
		return request
	}
}

private extension BiliAPIClient {
	func handleTransientHTTPStatus(
		_ httpResponse: HTTPURLResponse,
		endpoint: BiliEndpoint,
		attempt: Int,
		maxAttempts: Int
	) async throws(BiliError) -> TransientStatusAction {
		let statusCode = httpResponse.statusCode
		guard !(200...299).contains(statusCode),
			  BiliAPIRetryPolicy.shouldRetryHTTPStatus(
				  method: endpoint.method,
				  attempt: attempt,
				  statusCode: statusCode
			  ) else {
			return .proceed
		}

		let retryAfter = HTTPRetryAfter.delay(
			httpResponse.value(forHTTPHeaderField: "Retry-After")
		)
		var delay = BiliAPIRetryPolicy.retryDelay(attempt: attempt, retryAfter: retryAfter)
		if statusCode == 412 {
			let circuitCooldown = await recordRiskControlAndRecover(
				for: endpoint,
				retryAfter: retryAfter,
				awaitRecovery: false
			)
			delay = max(delay, circuitCooldown)
		}
		PlayerLog.log(
			"[API] transient HTTP \(statusCode) for \(endpoint.path) "
				+ "(attempt \(attempt)/\(maxAttempts)) — retrying in "
				+ String(format: "%.2fs", delay)
		)
		try await sleepForRetry(delay)
		return statusCode == 412 ? .retryWithWBIRefresh : .retry
	}

	func recordRiskControlAndRecover(
		for endpoint: BiliEndpoint,
		retryAfter: TimeInterval?,
		awaitRecovery: Bool
	) async -> TimeInterval {
		guard !BiliRiskControlCircuitBreaker.isInternalRecoveryPath(endpoint.path) else { return 0 }
		let decision = await BiliRiskControlCircuitBreaker.shared.recordRiskControlHit(retryAfter: retryAfter)
		if decision.shouldRecoverFingerprint {
			PlayerLog.log(
				"[API] Risk-control breaker opened (cooldown=\(String(format: "%.1fs", decision.cooldown))) "
					+ "— recovering fingerprint"
			)
			let recovery = Task.detached(priority: .utility) {
				defer {
					Task { await BiliRiskControlCircuitBreaker.shared.finishRecovery() }
				}
				await WBISigner.shared.invalidate()
				await BuvidManager.recoverFingerprintAfterRiskControl()
			}
			if awaitRecovery {
				await recovery.value
			}
		}
		return decision.cooldown
	}

	func buildRequestOrRetry(
		_ endpoint: BiliEndpoint,
		attempt: Int,
		maxAttempts: Int
	) async throws(BiliError) -> URLRequest? {
		do {
			return try await endpoint.buildRequest()
		} catch {
			guard BiliAPIRetryPolicy.shouldRetry(
				method: endpoint.method,
				attempt: attempt,
				error: error
			) else {
				if !BiliAPIRetryPolicy.isCancellation(error) {
					PlayerLog.log("[API] Request build error for \(endpoint.path): \(error)")
				}
				throw mapBuildError(error)
			}
			let delay = BiliAPIRetryPolicy.retryDelay(
				attempt: attempt,
				retryAfter: extractRetryAfter(from: error)
			)
			PlayerLog.log(
				"[API] transient build error \(error) for \(endpoint.path) "
					+ "(attempt \(attempt)/\(maxAttempts)) — retrying in "
					+ String(format: "%.2fs", delay)
			)
			try await sleepForRetry(delay)
			return nil
		}
	}

	func executeAttemptOrRetry(
		_ request: URLRequest,
		session: URLSession,
		endpoint: BiliEndpoint,
		attempt: Int,
		maxAttempts: Int
	) async throws(BiliError) -> (Data, HTTPURLResponse)? {
		do {
			let (data, response) = try await session.data(for: request)
			guard let httpResponse = response as? HTTPURLResponse else {
				throw URLError(.badServerResponse)
			}
			return (data, httpResponse)
		} catch {
			guard BiliAPIRetryPolicy.shouldRetry(
				method: endpoint.method,
				attempt: attempt,
				error: error
			) else {
				if !BiliAPIRetryPolicy.isCancellation(error) {
					PlayerLog.log("[API] Network error: \(error)")
				}
				throw .network(error)
			}
			let delay = BiliAPIRetryPolicy.retryDelay(attempt: attempt)
			PlayerLog.log(
				"[API] transient \(error) for \(endpoint.path) "
					+ "(attempt \(attempt)/\(maxAttempts)) — retrying in "
					+ String(format: "%.2fs", delay)
			)
			try await sleepForRetry(delay)
			return nil
		}
	}

	func unwrapResponseData<T: Decodable>(
		_ wrapper: BiliResponse<T>,
		rawData: Data,
		endpoint: BiliEndpoint,
		decoder: JSONDecoder
	) throws(BiliError) -> T {
		guard let result = wrapper.data else {
			if let empty = try? decoder.decode(T.self, from: Data("{}".utf8)) {
				if T.self != EmptyResult.self {
					PlayerLog.log(
						"[API] ⚠️ \(endpoint.path) returned no data/result payload — synthesized empty \(T.self)"
					)
				}
				return empty
			}
			let preview = String(data: rawData.prefix(500), encoding: .utf8) ?? "<binary>"
			PlayerLog.log("[API] Data is nil for \(endpoint.path) (code=0). Response: \(preview)")
			throw .apiError(code: wrapper.code, message: String(localized: "Data decode failed"))
		}
		return result
	}

	func canRefreshWBI(for endpoint: BiliEndpoint, didRefreshWBI: Bool) -> Bool {
		!didRefreshWBI && endpoint.method == .get && endpoint.signType == .wbi
	}

	func httpError(from response: HTTPURLResponse) -> BiliError {
		.httpError(
			statusCode: response.statusCode,
			retryAfter: [429, 503].contains(response.statusCode)
				? HTTPRetryAfter.delay(response.value(forHTTPHeaderField: "Retry-After")) : nil
		)
	}

	func mapBuildError(_ error: any Error) -> BiliError {
		if let biliError = error as? BiliError {
			return biliError
		}
		return .network(error)
	}

	func extractRetryAfter(from error: any Error) -> TimeInterval? {
		guard let biliError = error as? BiliError,
			  case .httpError(_, let retryAfter) = biliError else {
			return nil
		}
		return retryAfter
	}

	func sleepForRetry(_ delay: TimeInterval) async throws(BiliError) {
		do {
			try await Task.sleep(for: .seconds(delay))
		} catch {
			throw .network(URLError(.cancelled))
		}
	}
}

/// Keep manual cookies and POST bodies on their original request target.
private final class NoAPIRedirects: NSObject, URLSessionTaskDelegate, Sendable {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

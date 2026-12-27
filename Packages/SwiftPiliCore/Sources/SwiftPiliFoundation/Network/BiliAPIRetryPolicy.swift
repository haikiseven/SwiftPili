import Foundation

public struct BiliAPIRetryPolicy: Sendable {
	public static let perAttemptInactivityTimeout: TimeInterval = 15
	public static let minRetryAfterDelay: TimeInterval = 0.5
	public static let maxRetryAfterDelay: TimeInterval = 8.0

	private static let transientURLErrorCodes: Set<URLError.Code> = [
		.timedOut,
		.networkConnectionLost,
		.cannotConnectToHost,
		.dnsLookupFailed,
		.cannotFindHost,
		.secureConnectionFailed,
		.badServerResponse,
		.cannotLoadFromNetwork,
		.resourceUnavailable,
	]

	public static let transientHTTPStatusCodes: Set<Int> = [
		408, 412, 429, 500, 502, 503, 504,
	]

	public static let retryableWBIErrorCodes: Set<Int> = [
		-352, -403, -412,
	]

	public static func maxAttempts(for method: BiliEndpoint.HTTPMethod) -> Int {
		method == .get ? 3 : 1
	}

	public static func shouldRetry(
		method: BiliEndpoint.HTTPMethod,
		attempt: Int,
		error: Error
	) -> Bool {
		guard attempt < maxAttempts(for: method), isTransient(error) else {
			return false
		}
		return true
	}

	public static func shouldRetryHTTPStatus(
		method: BiliEndpoint.HTTPMethod,
		attempt: Int,
		statusCode: Int
	) -> Bool {
		guard attempt < maxAttempts(for: method) else {
			return false
		}
		return isTransientHTTPStatus(statusCode)
	}

	public static func isTransientHTTPStatus(_ statusCode: Int) -> Bool {
		transientHTTPStatusCodes.contains(statusCode)
	}

	public static func isRetryableWBIErrorCode(_ code: Int) -> Bool {
		retryableWBIErrorCodes.contains(code)
	}

	public static func retryDelay(
		attempt: Int,
		retryAfter: TimeInterval? = nil
	) -> TimeInterval {
		if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
			return min(max(retryAfter, minRetryAfterDelay), maxRetryAfterDelay)
		}
		let baseDelay: TimeInterval
		switch attempt {
		case ...1:
			baseDelay = 0.5
		case 2:
			baseDelay = 1.2
		default:
			baseDelay = min(0.5 * pow(2.4, Double(attempt - 1)), maxRetryAfterDelay)
		}
		let jitter = Double.random(in: 0 ... 0.15)
		return min(baseDelay + jitter, maxRetryAfterDelay)
	}

	public static func isCancellation(_ error: Error) -> Bool {
		if error is CancellationError { return true }
		if let biliError = error as? BiliError { return biliError.isCancellation }
		let nsError = error as NSError
		return nsError.domain == NSURLErrorDomain
			&& nsError.code == NSURLErrorCancelled
	}

	public static func isTransient(_ error: Error) -> Bool {
		guard !isCancellation(error) else { return false }
		if let biliError = error as? BiliError {
			switch biliError {
			case .network(let inner):
				return isTransient(inner)
			case .httpError(let statusCode, _):
				return isTransientHTTPStatus(statusCode)
			case .apiError, .authRequired, .decodingFailed:
				return false
			}
		}
		guard let urlError = error as? URLError else {
			return false
		}
		return transientURLErrorCodes.contains(urlError.code)
	}
}

public actor BiliRiskControlCircuitBreaker {
	public static let shared = BiliRiskControlCircuitBreaker()

	public struct HitDecision: Sendable, Equatable {
		public let cooldown: TimeInterval
		public let shouldRecoverFingerprint: Bool
	}

	private static let baseCooldown: TimeInterval = 2.0
	private static let maxCooldown: TimeInterval = 30.0
	private static let recoveryMinInterval: TimeInterval = 30.0
	private static let internalRecoveryPaths: Set<String> = [
		"/x/frontend/finger/spi",
		"/x/internal/gaia-gateway/ExClimbWuzhi",
		"/x/web-interface/nav",
		"/x/gaia-vgate/v1/register",
		"/x/gaia-vgate/v1/validate",
		"/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket",
	]

	private let now: @Sendable () -> Date
	private var consecutiveHits = 0
	private var openUntil: Date?
	private var lastRecoveryAt: Date?
	private var isRecovering = false

	public init(now: @Sendable @escaping () -> Date = Date.init) {
		self.now = now
	}

	public static func isInternalRecoveryPath(_ path: String) -> Bool {
		internalRecoveryPaths.contains(path)
	}

	public func cooldownRemaining() -> TimeInterval {
		guard let openUntil else { return 0 }
		let remaining = openUntil.timeIntervalSince(now())
		if remaining <= 0 {
			self.openUntil = nil
			return 0
		}
		return remaining
	}

	public func recordRiskControlHit(retryAfter: TimeInterval? = nil) -> HitDecision {
		let current = now()
		consecutiveHits = min(consecutiveHits + 1, 6)
		let computed: TimeInterval
		if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
			computed = min(max(retryAfter, Self.baseCooldown), Self.maxCooldown)
		} else {
			computed = min(Self.baseCooldown * pow(2.0, Double(consecutiveHits - 1)), Self.maxCooldown)
		}
		let candidateDeadline = current.addingTimeInterval(computed)
		if let existing = openUntil, existing > candidateDeadline {
			openUntil = existing
		} else {
			openUntil = candidateDeadline
		}

		let canRecover = !isRecovering
			&& (lastRecoveryAt == nil || current.timeIntervalSince(lastRecoveryAt!) >= Self.recoveryMinInterval)
		if canRecover {
			isRecovering = true
			lastRecoveryAt = current
		}
		return HitDecision(cooldown: computed, shouldRecoverFingerprint: canRecover)
	}

	public func finishRecovery() {
		isRecovering = false
	}

	public func recordSuccess() {
		consecutiveHits = 0
		if let openUntil, openUntil <= now() {
			self.openUntil = nil
		}
	}

	public func reset() {
		consecutiveHits = 0
		openUntil = nil
		lastRecoveryAt = nil
		isRecovering = false
	}
}

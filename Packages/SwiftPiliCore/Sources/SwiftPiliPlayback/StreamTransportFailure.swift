import Foundation
import SwiftPiliFoundation

public struct StreamTransportFailure: Error, Sendable, Equatable, LocalizedError {
	public enum Stage: String, Sendable {
		case resolver, probe, mediaRead, mediaOpen, mediaSeek, mediaSupply
	}

	public enum Reason: Sendable, Equatable {
		case url(Int)
		case http(Int)
	}

	public let stage: Stage
	public let reason: Reason
	public let retryAfter: TimeInterval?
	public var backendGeneration: UInt64?
	public var sessionGeneration: UInt64?

	public init(
		stage: Stage,
		reason: Reason,
		retryAfter: TimeInterval? = nil,
		backendGeneration: UInt64? = nil,
		sessionGeneration: UInt64? = nil
	) {
		self.stage = stage
		self.reason = reason
		self.retryAfter = retryAfter
		self.backendGeneration = backendGeneration
		self.sessionGeneration = sessionGeneration
	}

	public var isEligible: Bool {
		switch reason {
		case .url(let code):
			return [URLError.timedOut, .networkConnectionLost, .cannotFindHost,
					.cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet]
				.contains(URLError.Code(rawValue: code))
		case .http(let status):
			return [408, 429, 500, 502, 503, 504].contains(status)
		}
	}

	public var isCancellation: Bool { reason == .url(URLError.cancelled.rawValue) }

	public var diagnostic: String {
		switch reason {
		case .url(let code): return "\(stage.rawValue):url:\(code)"
		case .http(let status): return "\(stage.rawValue):http:\(status)"
		}
	}

	public var errorDescription: String? {
		switch reason {
		case .url(let code): return URLError(URLError.Code(rawValue: code)).localizedDescription
		case .http(let status): return "HTTP \(status)"
		}
	}

	public static func http(_ response: HTTPURLResponse, stage: Stage) -> Self {
		Self(stage: stage, reason: .http(response.statusCode), retryAfter:
			[429, 503].contains(response.statusCode)
				? HTTPRetryAfter.delay(response.value(forHTTPHeaderField: "Retry-After")) : nil)
	}

	public static func preserving(_ error: any Error, stage: Stage) -> Self? {
		if var failure = error as? Self {
			failure = Self(stage: stage, reason: failure.reason, retryAfter: failure.retryAfter,
				backendGeneration: failure.backendGeneration, sessionGeneration: failure.sessionGeneration)
			return failure
		}
		if let engine = error as? MediaEngineError, case .transportFailed(let failure) = engine {
			return preserving(failure, stage: stage)
		}
		if let api = error as? BiliError {
			switch api {
			case .network(let underlying): return preserving(underlying, stage: stage)
			case .httpError(let status, let delay):
				return Self(stage: stage, reason: .http(status), retryAfter: delay)
			default: return nil
			}
		}
		if error is CancellationError {
			return Self(stage: stage, reason: .url(URLError.cancelled.rawValue), retryAfter: nil)
		}
		let underlying = error as NSError
		guard underlying.domain == NSURLErrorDomain else { return nil }
		return Self(stage: stage, reason: .url(underlying.code), retryAfter: nil)
	}

	public func stamped(backend: UInt64, session: UInt64) -> Self {
		var copy = self
		copy.backendGeneration = backend
		copy.sessionGeneration = session
		return copy
	}
}

public struct StreamProbeOutcome: Sendable {
	public enum Rejection: String, Sendable {
		case structural, trustPolicy, unknown, cancelled
	}

	public let host: String?
	public let status: Int?
	public let failure: StreamTransportFailure?
	public let rejection: Rejection?

	public init(
		host: String? = nil,
		status: Int? = nil,
		failure: StreamTransportFailure? = nil,
		rejection: Rejection? = nil
	) {
		self.host = host
		self.status = status
		self.failure = failure
		self.rejection = rejection
	}

	public var diagnostic: String {
		failure?.diagnostic ?? rejection?.rawValue ?? "reachable"
	}
}

public struct StreamURLSelection: Sendable {
	public let url: URL?
	public let outcomes: [StreamProbeOutcome]
	public let cancelled: Bool

	public init(url: URL?, outcomes: [StreamProbeOutcome], cancelled: Bool) {
		self.url = url
		self.outcomes = outcomes
		self.cancelled = cancelled
	}
	public var failures: [StreamTransportFailure] { outcomes.compactMap(\.failure) }

	public var eligibleFailure: StreamTransportFailure? {
		guard !cancelled, url == nil else { return nil }
		return failures.filter(\.isEligible).max { ($0.retryAfter ?? 0) < ($1.retryAfter ?? 0) }
	}
}

@MainActor
public final class StreamProbeEvidence {
	public var outcomes: [StreamProbeOutcome] = []

	public init(outcomes: [StreamProbeOutcome] = []) {
		self.outcomes = outcomes
	}
}

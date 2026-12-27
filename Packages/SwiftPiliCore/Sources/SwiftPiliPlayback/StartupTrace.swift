import Foundation
import QuartzCore
import SwiftPiliFoundation

@MainActor
public enum StartupTrace {
	public struct Token: Hashable, Sendable {
		fileprivate let id: UInt64

		public var mediaEngineTraceID: MediaEngineTraceID { MediaEngineTraceID(rawValue: id) }
	}

	public struct SessionPolicy: Sendable {
		public enum Decision: Equatable, Sendable {
			case ignored
			case recorded
			case completed
			case lateBracket
		}

		public private(set) var nextID: UInt64 = 0
		public private(set) var activeToken: Token?
		public private(set) var completedToken: Token?
		private var seen: Set<String> = []

		public mutating func begin() -> Token {
			nextID &+= 1
			let token = Token(id: nextID)
			activeToken = token
			completedToken = nil
			seen.removeAll(keepingCapacity: true)
			return token
		}

		public static let lateBracketLabels: Set<String> = ["first-vout", "first-picture-displayed"]

		public mutating func mark(_ label: String, token: Token) -> Decision {
			guard token == activeToken else {
				guard token == completedToken,
					  Self.lateBracketLabels.contains(label),
					  seen.insert(label).inserted else { return .ignored }
				return .lateBracket
			}
			guard seen.insert(label).inserted else { return .ignored }
			guard label == StartupTrace.completionLabel else { return .recorded }
			activeToken = nil
			completedToken = token
			return .completed
		}

		public mutating func abort(token: Token) -> Bool {
			guard token == activeToken else { return false }
			activeToken = nil
			completedToken = nil
			return true
		}

		public func hasStreamingMark(for token: Token) -> Bool {
			token == activeToken && seen.contains(StartupTrace.streamOpenLabel)
		}

		public mutating func abortIfStreaming(token: Token) -> Bool {
			guard hasStreamingMark(for: token) else { return false }
			return abort(token: token)
		}
	}

	nonisolated private static let completionLabel = "first-clock-tick"
	nonisolated private static let streamOpenLabel = "stream-open-requested"
	public static let measuredFirstFrameLabel = "first-picture-displayed"

	private static var sessionID: UInt64 = 0
	private static var policy = SessionPolicy()
	private static var activeToken: Token?
	private static var t0: CFTimeInterval = 0
	private static var lastMarkAt: CFTimeInterval = 0
	private static var seen: Set<String> = []
	private static var active = false
	private static var completed = false

	@discardableResult
	public static func begin(_ context: String) -> Token {
		let now = CACurrentMediaTime()
		if active {
			PlayerLog.log("[Startup] sid=\(sessionID) abandoned at +\(elapsedMilliseconds(from: t0, to: now))ms")
		}
		let token = policy.begin()
		sessionID = token.id
		activeToken = token
		t0 = now
		lastMarkAt = now
		seen.removeAll(keepingCapacity: true)
		active = true
		completed = false
		PlayerLog.log("[Startup] sid=\(sessionID) T0 playback-requested (\(context))")
		return token
	}

	public static func mark(_ label: String, token: Token?) {
		guard let token else { return }
		let decision = policy.mark(label, token: token)
		guard decision != .ignored else { return }
		let now = CACurrentMediaTime()
		let total = elapsedMilliseconds(from: t0, to: now)
		let delta = elapsedMilliseconds(from: lastMarkAt, to: now)
		lastMarkAt = now
		seen.insert(label)
		PlayerLog.log("[Startup] sid=\(sessionID) \(label) +\(total)ms (Δ\(delta)ms)")
		if decision == .lateBracket {
			PlayerLog.log("[Startup] sid=\(sessionID) late bracket \(label) closes at +\(total)ms")
		}
		if label == Self.measuredFirstFrameLabel {
			PlayerLog.log("[Startup] sid=\(sessionID) ttff-measured=\(total)ms (first presented frame)")
		}
		if decision == .completed {
			PlayerLog.log("[Startup] sid=\(sessionID) COMPLETE ttff-proxy=\(total)ms")
			active = false
			completed = true
			onComplete?(total)
		}
	}

	public static var onComplete: (@MainActor (Int) -> Void)?

	public static func abort(_ reason: String, token: Token?) {
		guard let token, active, policy.abort(token: token) else { return }
		PlayerLog.log("[Startup] sid=\(sessionID) aborted (\(reason)) at +\(elapsedMilliseconds(from: t0, to: CACurrentMediaTime()))ms")
		active = false
		completed = false
	}

	public static func abortIfStreaming(_ reason: String, token: Token?) {
		guard let token, active, policy.hasStreamingMark(for: token) else { return }
		abort(reason, token: token)
	}

	private static func elapsedMilliseconds(from start: CFTimeInterval, to end: CFTimeInterval) -> Int {
		Int(((end - start) * 1000).rounded())
	}
}

@MainActor
public final class StartupTraceMediaEngineTracing: MediaEngineTracing {
	public func mark(_ milestone: MediaEngineTraceMilestone, token: MediaEngineTraceID?) {
		StartupTrace.mark(milestone.rawValue, token: token.map { StartupTrace.Token(id: $0.rawValue) })
	}
}

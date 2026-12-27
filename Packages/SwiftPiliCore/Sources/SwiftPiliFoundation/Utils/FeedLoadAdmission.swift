import Foundation
import os

public enum FeedPerformanceScreen: String, Sendable {
	case home
	case search
	case dynamics
	case liveList
}

public enum FeedLoadKind: String, Sendable {
	case initial
	case pagination
	case refresh
}

public enum FeedLoadOutcome: String, Sendable {
	case success
	case failed
	case cancelled
	case superseded
}

public struct FeedLoadToken: Hashable, Sendable {
	public let generation: UInt64
	public let kind: FeedLoadKind
	public let cursor: String

	public init(generation: UInt64, kind: FeedLoadKind, cursor: String) {
		self.generation = generation
		self.kind = kind
		self.cursor = cursor
	}
}

public struct FeedLoadAdmission: Sendable {
	public private(set) var generation: UInt64 = 0
	public private(set) var duplicateSuppressionCount = 0

	private var inFlight: Set<FeedLoadToken> = []
	private var completedPaginationCursors: Set<String> = []

	public init() {}

	public var hasInFlight: Bool { !inFlight.isEmpty }

	public mutating func admit(kind: FeedLoadKind, cursor: String) -> FeedLoadToken? {
		let token = FeedLoadToken(generation: generation, kind: kind, cursor: cursor)
		let isCompletedPagination = kind == .pagination
			&& completedPaginationCursors.contains(cursor)
		guard !inFlight.contains(token), !isCompletedPagination else {
			duplicateSuppressionCount += 1
			return nil
		}
		inFlight.insert(token)
		return token
	}

	public mutating func supersedeAndAdmit(
		kind: FeedLoadKind,
		cursor: String
	) -> FeedLoadToken {
		generation &+= 1
		inFlight.removeAll(keepingCapacity: true)
		completedPaginationCursors.removeAll(keepingCapacity: true)
		let token = FeedLoadToken(generation: generation, kind: kind, cursor: cursor)
		inFlight.insert(token)
		return token
	}

	public mutating func supersede() {
		generation &+= 1
		inFlight.removeAll(keepingCapacity: true)
		completedPaginationCursors.removeAll(keepingCapacity: true)
	}

	public func isCurrent(_ token: FeedLoadToken) -> Bool {
		token.generation == generation
	}

	public mutating func finish(_ token: FeedLoadToken, succeeded: Bool) {
		inFlight.remove(token)
		guard succeeded, isCurrent(token), token.kind == .pagination else { return }
		completedPaginationCursors.insert(token.cursor)
	}
}

public final class FeedLoadAdmissionGate {
	private var admission = FeedLoadAdmission()

	public var generation: UInt64 { admission.generation }
	public var duplicateSuppressionCount: Int { admission.duplicateSuppressionCount }
	public var hasInFlight: Bool { admission.hasInFlight }

	public func admit(kind: FeedLoadKind, cursor: String) -> FeedLoadToken? {
		admission.admit(kind: kind, cursor: cursor)
	}

	public func supersedeAndAdmit(kind: FeedLoadKind, cursor: String) -> FeedLoadToken {
		admission.supersedeAndAdmit(kind: kind, cursor: cursor)
	}

	public func supersede() {
		admission.supersede()
	}

	public func isCurrent(_ token: FeedLoadToken) -> Bool {
		admission.isCurrent(token)
	}

	public func finish(_ token: FeedLoadToken, succeeded: Bool) {
		admission.finish(token, succeeded: succeeded)
	}
}

public enum FeedCollectionPolicy {
	public struct PreparedRetainedAppend<Element: Sendable>: Sendable {
		public let rows: [Element]
		public let accepted: [Element]
	}

	@concurrent
	public static func appendingAgainstRetainedIDs<Element: Sendable, ID: Hashable & Sendable>(
		existing: [Element],
		incoming: [Element],
		id: @Sendable (Element) -> ID
	) async throws -> PreparedRetainedAppend<Element> {
		try Task.checkCancellation()
		guard !incoming.isEmpty else { return .init(rows: existing, accepted: []) }
		var retainedIDs: Set<ID> = []
		for item in existing {
			try Task.checkCancellation()
			retainedIDs.insert(id(item))
		}
		var accepted: [Element] = []
		for item in incoming {
			try Task.checkCancellation()
			if retainedIDs.insert(id(item)).inserted { accepted.append(item) }
		}
		var prepared = existing
		prepared.append(contentsOf: accepted)
		try Task.checkCancellation()
		return .init(rows: prepared, accepted: accepted)
	}

	public static func totalAfterLocalRemovals(_ serverTotal: Int, removals: UInt64) -> Int {
		guard removals > 0 else { return serverTotal }
		guard serverTotal > 0 else { return 0 }
		return serverTotal - Int(min(UInt64(serverTotal), removals))
	}

	public static func appendDeduplicated<Element, ID: Hashable>(
		existing: [Element],
		incoming: [Element],
		id: (Element) -> ID
	) -> [Element] {
		var result = existing
		appendDeduplicated(to: &result, incoming: incoming, id: id)
		return result
	}

	public static func appendDeduplicated<Element, ID: Hashable>(
		to existing: inout [Element],
		incoming: [Element],
		id: (Element) -> ID
	) {
		var seen = Set(existing.map(id))
		existing.reserveCapacity(existing.count + incoming.count)
		for item in incoming where seen.insert(id(item)).inserted {
			existing.append(item)
		}
	}

	public static func replaceDeduplicated<Element, ID: Hashable>(
		_ incoming: [Element],
		id: (Element) -> ID
	) -> [Element] {
		appendDeduplicated(existing: [], incoming: incoming, id: id)
	}
}

public enum FeedPerformanceStage: String, Sendable {
	case background
	case mainActorWait
	case ui
	case coverSharp
	case playerHandoff
}

public enum FeedPerformanceSignposts {
	private static let log = OSLog(
		subsystem: PlayerLog.subsystem,
		category: "FeedPerformance"
	)
	private static let sequence = OSAllocatedUnfairLock(initialState: UInt64(0))

	public static var isEnabled: Bool { log.signpostsEnabled }

	public static func nextOperationID() -> UInt64 {
		nextID()
	}

	public static func start(_ name: StaticString) -> OSSignpostID? {
		guard log.signpostsEnabled else { return nil }
		let id = OSSignpostID(log: log)
		os_signpost(.begin, log: log, name: name, signpostID: id)
		return id
	}

	public static func finish(_ name: StaticString, _ id: OSSignpostID?) {
		guard let id else { return }
		os_signpost(.end, log: log, name: name, signpostID: id)
	}

	public static func start(
		_ name: StaticString,
		stage: FeedPerformanceStage,
		opID: UInt64 = 0,
		count: Int = 0
	) -> OSSignpostID? {
		guard log.signpostsEnabled else { return nil }
		let resolvedOp = opID == 0 ? nextID() : opID
		let id = OSSignpostID(resolvedOp)
		os_signpost(
			.begin,
			log: log,
			name: name,
			signpostID: id,
			"stage=%{public}s op=%{public}llu count=%{public}d",
			stage.rawValue,
			resolvedOp,
			min(max(count, 0), 100_000)
		)
		return id
	}

	public static func finish(
		_ name: StaticString,
		_ id: OSSignpostID?,
		stage: FeedPerformanceStage,
		count: Int = 0
	) {
		guard let id, log.signpostsEnabled else { return }
		os_signpost(
			.end,
			log: log,
			name: name,
			signpostID: id,
			"stage=%{public}s count=%{public}d",
			stage.rawValue,
			min(max(count, 0), 100_000)
		)
	}

	public static func screenAdmission(_ screen: FeedPerformanceScreen) {
		guard log.signpostsEnabled else { return }
		emitEvent(screen: screen, kind: "screenAdmission", generation: 0, page: 0, count: 0, outcome: "accepted")
	}

	public static func begin(
		screen: FeedPerformanceScreen,
		kind: FeedLoadKind,
		generation: UInt64,
		page: Int?
	) -> UInt64 {
		guard log.signpostsEnabled else { return 0 }
		let id = nextID()
		os_signpost(
			.begin,
			log: log,
			name: "FeedLoad",
			signpostID: OSSignpostID(id),
			"screen=%{public}s kind=%{public}s generation=%{public}llu page=%{public}d",
			screen.rawValue,
			kind.rawValue,
			generation,
			page ?? 0
		)
		return id
	}

	public static func end(
		_ id: UInt64,
		screen: FeedPerformanceScreen,
		kind: FeedLoadKind,
		generation: UInt64,
		page: Int?,
		outcome: FeedLoadOutcome,
		count: Int
	) {
		guard id != 0, log.signpostsEnabled else { return }
		os_signpost(
			.end,
			log: log,
			name: "FeedLoad",
			signpostID: OSSignpostID(id),
			"screen=%{public}s kind=%{public}s generation=%{public}llu page=%{public}d outcome=%{public}s count=%{public}d",
			screen.rawValue,
			kind.rawValue,
			generation,
			page ?? 0,
			outcome.rawValue,
			count
		)
	}

	public static func firstContent(
		_ screen: FeedPerformanceScreen,
		generation: UInt64,
		count: Int
	) {
		guard log.signpostsEnabled else { return }
		emitEvent(screen: screen, kind: "firstContent", generation: generation, page: 0, count: count, outcome: "accepted")
	}

	public static func duplicateSuppressed(
		_ screen: FeedPerformanceScreen,
		kind: FeedLoadKind,
		generation: UInt64,
		count: Int
	) {
		guard log.signpostsEnabled else { return }
		emitEvent(screen: screen, kind: "duplicateSuppressed", generation: generation, page: 0, count: count, outcome: kind.rawValue)
	}

	private static func emitEvent(
		screen: FeedPerformanceScreen,
		kind: String,
		generation: UInt64,
		page: Int,
		count: Int,
		outcome: String
	) {
		os_signpost(
			.event,
			log: log,
			name: "FeedPerformance",
			signpostID: OSSignpostID(nextID()),
			"screen=%{public}s kind=%{public}s generation=%{public}llu page=%{public}d count=%{public}d outcome=%{public}s",
			screen.rawValue,
			kind,
			generation,
			page,
			count,
			outcome
		)
	}

	private static func nextID() -> UInt64 {
		sequence.withLock { value in
			value &+= 1
			return value
		}
	}
}

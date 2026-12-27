import Foundation

public struct MultiConnectionConcurrencyController: Sendable {
	public struct Tunables: Sendable, Equatable {
		public var saturationFraction = 0.6
		public var minRelativeGain = 0.10
		public var settleMax: TimeInterval = 2
		public var minWindow: TimeInterval = 1.5
		public var maxWindow: TimeInterval = 4
		public var maxExtensions = 2
		public var restDuration: TimeInterval = 60
		public var restMax: TimeInterval = 300
		public var hardRest: TimeInterval = 300
		public var hardRestMax: TimeInterval = 1800
		public var pruneRatio = 0.25
		public var pruneDuration: TimeInterval = 60
		public var pruneMinimumEdges = 3
		public var topTierRatio = 0.5
		public var resetStormCount = 3
		public var resetStormEdges = 2
		public var resetStormWindow: TimeInterval = 5
		public var refusalEventWindow: TimeInterval = 5

		public init() {}
	}

	public enum Decision: Equatable, Sendable {
		case stepUp(from: Int, target: Int, saturation: Double, base: Double)
		case keep(level: Int, base: Double, trial: Double, saturation: Double)
		case stepBack(from: Int, target: Int, base: Double, trial: Double, saturation: Double, restFor: TimeInterval)
		case inconclusive(level: Int, saturation: Double)
		case hardRest(from: Int, target: Int, ceiling: Int, restFor: TimeInterval)
	}

	public enum Phase: Equatable, Sendable {
		case holding
		case settling(since: TimeInterval, completions: Int)
		case trial(extensions: Int)
	}

	public struct Observation: Sendable {
		public var saturated: Bool
		public var backlog: Bool
		public var behind: Bool
		public var capacity: Int
	}

	public struct Edge: Sendable, Equatable {
		public let key: String
		public let rate: Double?
		public let samples: Int
		public var observations: [String: Int] = [:]
		public var maxSlots: Int?

		public var sampleIdentities: [String: Int] { observations.isEmpty ? [key: samples] : observations }
	}

	public struct Pruned: Sendable, Equatable {
		public let key: String
		public let rate: Double
		public let median: Double
	}

	public struct Allocation: Sendable, Equatable {
		public var slots: [String: Int] = [:]
		public var topTier: Set<String> = []
		public var ranked: [String] = []
		public var measured: [String: Double] = [:]
		public var newlyPruned: [Pruned] = []
		public var prunedCount = 0
		public var recoveryKey: String?
		public var capacity: Int { slots.values.reduce(0, +) }
	}

	public let policy: MultiConnectionPolicy
	public let tunables: Tunables
	public private(set) var level: Int
	public private(set) var phase: Phase = .holding
	public private(set) var baseline: Double?
	public private(set) var memo: MultiConnectionLadderMemo.Entry
	public private(set) var lastSaturation = 0.0
	private var previousLevel: Int?
	private var windowStart: TimeInterval
	private var windowBytes: Int64 = 0
	private var saturatedTime: TimeInterval = 0
	private var lastEventAt: TimeInterval
	private var current = Observation(saturated: false, backlog: false, behind: false, capacity: 0)
	private var pieceSeconds: [TimeInterval] = []
	private var rests: [Int: (until: TimeInterval, count: Int)] = [:]
	private var resets: [(at: TimeInterval, edge: String)] = []
	private var pruning = MultiConnectionPruneRecovery()
	private var refusalEventAt: TimeInterval?

	public init(
		policy: MultiConnectionPolicy, memo: MultiConnectionLadderMemo.Entry = .init(),
		now: TimeInterval, tunables: Tunables = .init()
	) {
		self.policy = policy
		self.tunables = tunables
		self.memo = memo
		windowStart = now
		lastEventAt = now
		let levels = policy.levels.isEmpty ? [max(1, policy.totalBound)] : policy.levels
		var start = policy.auto ? (memo.level ?? policy.startLevel) : policy.startLevel
		if policy.auto, let ceiling = memo.activeCeiling(now: now) { start = min(start, ceiling) }
		if policy.auto {
			start = levels.last { $0 <= start } ?? levels[0]
		}
		level = start
	}

	public var windowLength: TimeInterval {
		guard !pieceSeconds.isEmpty else { return min(tunables.maxWindow, max(tunables.minWindow, 2)) }
		let sorted = pieceSeconds.sorted()
		return min(tunables.maxWindow, max(tunables.minWindow, 2 * sorted[sorted.count / 2]))
	}

	public func ceiling(now: TimeInterval, capacity: Int) -> Int {
		var value = min(policy.totalBound, max(capacity, policy.levels.first ?? 1))
		if let hard = memo.activeCeiling(now: now) { value = min(value, hard) }
		for (rested, rest) in rests where rest.until > now {
			value = min(value, policy.levels.last { $0 < rested } ?? (policy.levels.first ?? 1))
		}
		return value
	}

	public func nextLevel(now: TimeInterval, capacity: Int) -> Int? {
		let limit = ceiling(now: now, capacity: capacity)
		return policy.levels.first { $0 > level && $0 <= limit }
	}

	// MARK: - Observations

	public mutating func noteCompletion(bytes: Int64, seconds: TimeInterval, now: TimeInterval) {
		guard policy.auto else { return }
		integrate(now: now)
		windowBytes += max(0, bytes)
		if seconds.isFinite, seconds > 0 {
			pieceSeconds.append(seconds)
			if pieceSeconds.count > 16 { pieceSeconds.removeFirst(pieceSeconds.count - 16) }
		}
		if case .settling(let since, let completions) = phase {
			phase = .settling(since: since, completions: completions + 1)
		}
	}

	public mutating func restartWindow(now: TimeInterval) {
		windowStart = now
		lastEventAt = now
		windowBytes = 0
		saturatedTime = 0
		if case .settling = phase { phase = .settling(since: now, completions: 0) }
	}

	public mutating func dropToStart(now: TimeInterval) {
		guard policy.auto else { return }
		level = policy.levels.last { $0 <= policy.startLevel } ?? (policy.levels.first ?? level)
		phase = .holding
		baseline = nil
		restartWindow(now: now)
	}

	public mutating func observe(_ observation: Observation, now: TimeInterval) -> [Decision] {
		guard policy.auto else { return [] }
		integrate(now: now)
		current = observation
		var decisions: [Decision] = []
		if case .settling(let since, let completions) = phase,
		   now - since >= tunables.settleMax || completions >= level {
			phase = .trial(extensions: 0)
			restartWindow(now: now)
			return decisions
		}
		let duration = now - windowStart
		guard duration >= windowLength, duration > 0 else { return decisions }
		let saturation = min(1, saturatedTime / duration)
		let rate = Double(windowBytes) / duration
		lastSaturation = saturation
		restartWindow(now: now)
		switch phase {
		case .settling:
			break
		case .holding:
			guard saturation >= tunables.saturationFraction else { break }
			baseline = rate
			if observation.backlog,
			   let step = stepUp(now: now, saturation: saturation, capacity: observation.capacity) {
				decisions.append(step)
			}
		case .trial(let extensions):
			decisions += judgeTrial(extensions: extensions, saturation: saturation, rate: rate, now: now)
		}
		return decisions
	}

	private mutating func judgeTrial(
		extensions: Int, saturation: Double, rate: Double, now: TimeInterval
	) -> [Decision] {
		guard saturation >= tunables.saturationFraction else {
			let used = current.behind ? extensions : extensions + 1
			phase = used > tunables.maxExtensions ? .holding : .trial(extensions: used)
			if used > tunables.maxExtensions { baseline = nil }
			return [.inconclusive(level: level, saturation: saturation)]
		}
		let base = baseline ?? 0
		if rate - base >= base * tunables.minRelativeGain * (1 - 1e-9) {
			baseline = rate
			rests[level] = nil
			phase = .holding
			memo.level = level
			var decisions: [Decision] = [.keep(level: level, base: base, trial: rate, saturation: saturation)]
			if current.behind, current.backlog,
			   let step = stepUp(now: now, saturation: saturation, capacity: current.capacity) {
				decisions.append(step)
			}
			return decisions
		}
		let from = level
		let target = previousLevel ?? (policy.levels.last { $0 < from } ?? from)
		let count = (rests[from]?.count ?? 0) + 1
		let restFor = min(tunables.restMax, tunables.restDuration * pow(2, Double(count - 1)))
		rests[from] = (now + restFor, count)
		level = target
		phase = .holding
		memo.level = level
		return [.stepBack(
			from: from, target: target, base: base, trial: rate, saturation: saturation, restFor: restFor
		)]
	}

	private mutating func stepUp(now: TimeInterval, saturation: Double, capacity: Int) -> Decision? {
		guard let next = nextLevel(now: now, capacity: capacity) else { return nil }
		let from = level
		previousLevel = from
		level = next
		phase = .settling(since: now, completions: 0)
		restartWindow(now: now)
		return .stepUp(from: from, target: next, saturation: saturation, base: baseline ?? 0)
	}

	private mutating func integrate(now: TimeInterval) {
		guard now > lastEventAt else { return }
		if current.saturated { saturatedTime += now - lastEventAt }
		lastEventAt = now
	}

	// MARK: - Refusal class (§3.6)

	public mutating func noteRefusal(now: TimeInterval) -> Decision? {
		guard policy.auto else { return nil }
		if let start = refusalEventAt, now >= start, now - start < tunables.refusalEventWindow { return nil }
		refusalEventAt = now
		let from = level
		let floor = policy.levels.first ?? from
		let ceiling = policy.levels.last { $0 < from } ?? floor
		let count = (memo.hardRest?.count ?? 0) + 1
		let restFor = min(tunables.hardRestMax, tunables.hardRest * pow(2, Double(count - 1)))
		let limit = min(ceiling, memo.activeCeiling(now: now) ?? ceiling)
		memo.hardRest = .init(ceiling: limit, until: now + restFor, count: count)
		level = min(level, limit)
		memo.level = level
		phase = .holding
		baseline = nil
		restartWindow(now: now)
		return .hardRest(from: from, target: level, ceiling: limit, restFor: restFor)
	}

	public mutating func noteTransportReset(edge: String, now: TimeInterval) -> Decision? {
		guard policy.auto else { return nil }
		resets.removeAll { now - $0.at > tunables.resetStormWindow }
		resets.append((now, edge))
		guard resets.count >= tunables.resetStormCount,
			  Set(resets.map(\.edge)).count >= tunables.resetStormEdges else { return nil }
		resets.removeAll()
		return noteRefusal(now: now)
	}

	// MARK: - Allocation (§3.7)

	public mutating func allocate(
		edges: [Edge], explore: String? = nil, now: TimeInterval,
		retainingSamples: Set<String>? = nil, inFlight: [String: Int] = [:], recoveryEligible: Set<String>? = nil
	) -> Allocation {
		var result = Allocation()
		result.newlyPruned = pruning.update(
			edges: edges, retainingSamples: retainingSamples, now: now, tunables: tunables
		)
		var admitted = edges.filter { !pruning.isPruned($0.key, now: now) }
		result.prunedCount = edges.count - admitted.count
		if admitted.isEmpty, let bestPruned = edges.enumerated().max(by: { lhs, rhs in
			let leftRate = lhs.element.rate ?? 0, rightRate = rhs.element.rate ?? 0
			return leftRate != rightRate ? leftRate < rightRate : lhs.offset > rhs.offset
		})?.element {
			admitted = [bestPruned]
		}
		for edge in admitted where edge.samples > 0 { result.measured[edge.key] = edge.rate ?? 0 }
		let known = Self.median(admitted.compactMap { $0.samples > 0 ? $0.rate : nil })
		func effective(_ edge: Edge) -> Double { (edge.samples > 0 ? edge.rate : nil) ?? known ?? 0 }
		let ordered = admitted.enumerated().sorted {
			let lhs = effective($0.element), rhs = effective($1.element)
			return lhs != rhs ? lhs > rhs : $0.offset < $1.offset
		}.map(\.element)
		result.ranked = ordered.map(\.key)
		result.recoveryKey = level >= 2
			? pruning.opportunity(edges: ordered, eligible: recoveryEligible, inFlight: inFlight, now: now) : nil
		let normal = ordered.filter { !pruning.isRecovering($0) }
		var breadth = Array(normal.prefix(min(level, policy.hostSlots)))
		let opportunity = result.recoveryKey ?? explore
		if let opportunity, !breadth.contains(where: { $0.key == opportunity }),
		   let candidate = ordered.first(where: { $0.key == opportunity }), !breadth.isEmpty, level >= 2 {
			if breadth.count < min(level, policy.hostSlots) { breadth.append(candidate) } else {
				breadth[breadth.count - 1] = candidate
			}
		}
		for edge in breadth { result.slots[edge.key] = 1 }
		distributeDepth(normal, slots: &result.slots, effective: effective)
		let best = admitted.filter { $0.samples > 0 }.compactMap(\.rate).max()
		if let best, best > 0 {
			result.topTier = Set(admitted.filter {
				$0.samples > 0 && ($0.rate ?? 0) >= tunables.topTierRatio * best
			}.map(\.key))
		} else {
			result.topTier = Set(admitted.map(\.key))
		}
		return result
	}

}

extension MultiConnectionConcurrencyController {
	public func rankZeroSlots(_ allocation: Allocation, eligible: Set<String>) -> [String: Int] {
		let scheduled = eligible.filter { allocation.slots[$0, default: 0] > 0 }
		var tier = allocation.topTier.intersection(scheduled)
		if tier.isEmpty {
			let best = scheduled.compactMap { allocation.measured[$0] }.max()
			if let best, best > 0 {
				tier = scheduled.filter { (allocation.measured[$0] ?? 0) >= tunables.topTierRatio * best }
			} else {
				tier = scheduled
			}
		}
		if !tier.isEmpty {
			return Dictionary(uniqueKeysWithValues: tier.map { ($0, allocation.slots[$0, default: 0]) })
		}
		guard let fallback = allocation.ranked.first(where: eligible.contains) else { return [:] }
		return [fallback: 1]
	}

	public func isPruned(_ key: String, now: TimeInterval) -> Bool { pruning.isPruned(key, now: now) }

	public static func median(_ values: [Double]) -> Double? {
		let sorted = values.filter { $0.isFinite && $0 > 0 }.sorted()
		guard !sorted.isEmpty else { return nil }
		let middle = sorted.count / 2
		return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
	}

	public mutating func noteRecoveryIssued(_ edge: String, now: TimeInterval) {
		pruning.noteIssued(edge, now: now, interval: tunables.pruneDuration)
	}

	private func distributeDepth(_ normal: [Edge], slots: inout [String: Int], effective: (Edge) -> Double) {
		var remaining = level - slots.values.reduce(0, +)
		let bound = max(1, policy.edgeBound)
		while remaining > 0 {
			let pick = normal.enumerated().filter {
				let limit = min(bound, $0.element.maxSlots ?? bound)
				return (slots[$0.element.key] ?? 0) < limit
			}.min {
				let lhs = effective($0.element), rhs = effective($1.element)
				if lhs != rhs { return lhs > rhs }
				let leftLoad = slots[$0.element.key] ?? 0, rightLoad = slots[$1.element.key] ?? 0
				return leftLoad != rightLoad ? leftLoad < rightLoad : $0.offset < $1.offset
			}
			guard let pick else { break }
			slots[pick.element.key, default: 0] += 1
			remaining -= 1
		}
	}
}

public final class MultiConnectionLadderMemo: @unchecked Sendable {
	public struct HardRest: Sendable, Equatable {
		public let ceiling: Int
		public let until: TimeInterval
		public let count: Int
	}

	public struct Entry: Sendable, Equatable {
		public var level: Int?
		public var hardRest: HardRest?

		public init(level: Int? = nil, hardRest: HardRest? = nil) {
			self.level = level
			self.hardRest = hardRest
		}

		public func activeCeiling(now: TimeInterval) -> Int? {
			guard let hardRest, hardRest.until > now else { return nil }
			return hardRest.ceiling
		}
	}

	// Each preset and the downloader learn independently. Refusals apply to the whole network.
	private struct History {
		var levels: [MultiConnectionPolicy.LearningScope: Int] = [:]
		var hardRest: HardRest?

		mutating func store(_ entry: Entry, scope: MultiConnectionPolicy.LearningScope, now: TimeInterval) {
			levels[scope] = entry.level
			guard let incoming = entry.hardRest, incoming.until > now else { return }
			// A concurrent session may still hold an older, less restrictive snapshot.
			if let current = hardRest, current.until > now {
				hardRest = HardRest(
					ceiling: min(current.ceiling, incoming.ceiling),
					until: max(current.until, incoming.until),
					count: max(current.count, incoming.count)
				)
			} else {
				hardRest = incoming
			}
		}
	}

	public static let shared = MultiConnectionLadderMemo()
	private let lock = NSLock()
	private var histories: [MultiConnectionNetworkClass: History] = [:]
	private var generation: UInt64 = 0

	public func entryAndGeneration(for policy: MultiConnectionPolicy) -> (entry: Entry, generation: UInt64) {
		lock.withLock {
			let history = histories[policy.networkClass]
			return (Entry(level: history?.levels[policy.learningScope], hardRest: history?.hardRest), generation)
		}
	}

	@discardableResult
	public func store(_ entry: Entry, for policy: MultiConnectionPolicy, generation: UInt64, now: TimeInterval) -> Bool {
		lock.withLock {
			guard generation == self.generation else { return false }
			histories[policy.networkClass, default: History()].store(entry, scope: policy.learningScope, now: now)
			return true
		}
	}

	public func reset() {
		lock.withLock {
			histories.removeAll()
			generation &+= 1
		}
	}
}

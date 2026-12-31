import Foundation

enum MultiConnectionNetworkClass: String, Sendable, Equatable, Hashable {
	case wifi
	case expensive
	case unavailable
}

struct MultiConnectionPolicy: Sendable, Equatable {
	enum LearningScope: Hashable, Sendable {
		case playback(MultiConnectionPreset)
		case download
		case fixed
	}

	static let autoEnvironmentKey = "PATHA_MULTI_CONNECTION_AUTO"
	static let sessionsEnvironmentKey = "PATHA_MULTI_CONNECTION_SESSIONS"
	static let defaultSessionsPerEdge = 4
	static let maximumSessionsPerEdge = 4
	static let ladder = [2, 3, 4, 6, 8, 12, 16, 24, 32]
	static let maxWorks = 8

	var networkClass: MultiConnectionNetworkClass
	var learningScope: LearningScope
	var auto: Bool
	var startLevel: Int
	var totalBound: Int
	var edgeBound: Int
	var hostSlots: Int
	var sessionsPerEdge: Int
	var explores: Bool
	var fixedRequestLimit: Int
	var fixedWorkLimit: Int
	var verifiedAPIHosts: Set<String> = []

	var allowsExpensive: Bool { networkClass == .expensive }

	static func make(
		networkClass: MultiConnectionNetworkClass,
		preset: MultiConnectionPreset = .standard,
		environment: [String: String] = ProcessInfo.processInfo.environment,
		verifiedAPIHosts: Set<String> = []
	) -> Self {
		let permitsOverrides = ExperimentalSettingsPolicy.isAllowed(.multiConnection)
		let auto = !permitsOverrides || environment[autoEnvironmentKey] != "0"
		let limits = preset.requestLimits
		let fixedLimit = MultiConnectionPlanner.requestLimit(environment: environment)
		return Self(
			networkClass: networkClass, learningScope: auto ? .playback(preset) : .fixed, auto: auto,
			startLevel: auto ? limits.start : fixedLimit,
			totalBound: auto ? limits.maximum : fixedLimit,
			edgeBound: auto ? 16 : 1,
			hostSlots: 8,
			sessionsPerEdge: resolvedSessionsPerEdge(
				auto: auto, permitsOverrides: permitsOverrides, environment: environment
			),
			explores: true,
			fixedRequestLimit: fixedLimit,
			fixedWorkLimit: MultiConnectionPlanner.workLimit(environment: environment),
			verifiedAPIHosts: verifiedAPIHosts
		)
	}

	private static func resolvedSessionsPerEdge(
		auto: Bool, permitsOverrides: Bool, environment: [String: String]
	) -> Int {
		guard auto else { return 1 }
		guard permitsOverrides, let raw = environment[sessionsEnvironmentKey],
			  let parsed = Int(raw), (1...maximumSessionsPerEdge).contains(parsed) else {
			return defaultSessionsPerEdge
		}
		return parsed
	}

	static func fixed(
		requestLimit: Int, workLimit: Int, networkClass: MultiConnectionNetworkClass = .wifi
	) -> Self {
		let limit = max(1, min(MultiConnectionPlanner.maximumConcurrentRequests, requestLimit))
		return Self(
			networkClass: networkClass, learningScope: .fixed, auto: false, startLevel: limit, totalBound: limit,
			edgeBound: 1, hostSlots: 8, sessionsPerEdge: 1, explores: true,
			fixedRequestLimit: limit, fixedWorkLimit: max(1, min(2, workLimit))
		)
	}

	var levels: [Int] { Self.ladder.filter { $0 <= totalBound } }
}

final class MultiConnectionAssistAvailability: @unchecked Sendable {
	private let lock = NSLock()
	private var suppressed = false
	private var parked = false
	private var policyBlocked = false
	private var trackAvailableAfter: [TimeInterval]

	init(trackCount: Int) {
		trackAvailableAfter = Array(repeating: 0, count: max(0, trackCount))
	}

	func update(
		suppressed: Bool,
		parked: Bool,
		policyBlocked: Bool,
		trackAvailableAfter: [TimeInterval]
	) {
		lock.lock()
		self.suppressed = suppressed
		self.parked = parked
		self.policyBlocked = policyBlocked
		self.trackAvailableAfter = trackAvailableAfter
		lock.unlock()
	}

	func isAvailable(track: Int, now: TimeInterval) -> Bool {
		lock.lock()
		defer { lock.unlock() }
		guard !suppressed, !parked, !policyBlocked,
			  track >= 0, track < trackAvailableAfter.count else { return false }
		return trackAvailableAfter[track] <= now
	}
}

extension MultiConnectionPrefetcher {
	func logTick() async {
		let now = clock()
		guard now - lastLog >= 5 else { return }
		lastLog = now
		let diagnostics = await store.diagnostics()
		let sample = telemetry()
		let baseline = diagnosticBaseline
		let inFlightHosts = works.values.flatMap { $0.allFlights.map(\.host) }
		let speeds = hosts.sorted { $0.key < $1.key }.map { entry in
			"\(entry.key):\(Int(entry.value.speed ?? 0))Bps,pieces=\(entry.value.pieces),fails=\(entry.value.failures)"
				+ (policy.auto ? ",k=\(inFlightHosts.filter { $0 == entry.key }.count)" : "")
		}.joined(separator: ";")
		PlayerLog.log("[Prefetch] tick hosts=[\(speeds)] inflight=\(sample.activeRequests) " +
					  "limit=\(concurrencyLimit) sampleUptime=\(String(format: "%.3f", sample.observedAt)) " +
					  "completedBytes=\(sample.completedBytes) completedFragments=\(sample.completedFragments) " +
					  "dupBytes=\(max(0, diagnostics.dupBytes - (baseline?.dupBytes ?? 0))) " +
					  "globalAdmissionOverlapBytes=\(diagnostics.dupBytes) " +
					  "dedupWaits=\(diagnostics.dedupWaits) dedupTimeouts=\(diagnostics.dedupTimeouts) " +
					  "hedges=\(hedges) drops=\(drops) cancelledStagingBytes=\(cancelledStagingBytes)" +
					  ladderTickDescription())
	}

	func ladderOpenDescription() -> String {
		let now = clock()
		let hardRest = controller.memo.hardRest.flatMap { rest in
			rest.until > now ? "\(rest.ceiling),\(Int(rest.until - now))s" : nil
		} ?? "none"
		return "policy=\(policy.networkClass.rawValue) auto=\(policy.auto ? 1 : 0) level=\(level) " +
			"bound=\(policy.totalBound) edgeBound=\(policy.edgeBound) sessions=\(policy.sessionsPerEdge) " +
			"memo=\(controller.memo.level.map(String.init) ?? "none") hardRest=\(hardRest)"
	}

	func ladderTickDescription() -> String {
		guard policy.auto else { return "" }
		var counts: [String: Int] = [:]
		for work in works.values {
			for flight in work.allFlights { counts[edgeKey(flight.host), default: 0] += 1 }
		}
		let edges = allocation.slots.keys.sorted().map { "\($0):\(counts[$0] ?? 0)/\(allocation.slots[$0] ?? 0)" }
		defer {
			tickEdgeMax = 0
			tickRankZeroWaitMs = 0
		}
		return " level=\(level) granted=\(activeRequests)/\(level) " +
			"sat=\(String(format: "%.2f", controller.lastSaturation)) works=\(works.count) " +
			"k=[\(edges.joined(separator: ","))] pruned=\(allocation.prunedCount) " +
			"rank0WaitMs=\(tickRankZeroWaitMs) edgeMax=\(tickEdgeMax) refusals=\(refusals)"
	}

	func logDecision(_ decision: MultiConnectionConcurrencyController.Decision) {
		switch decision {
		case let .stepUp(from, target, saturation, base):
			PlayerLog.log("[Prefetch] ladder up L=\(from)→\(target) sat=\(String(format: "%.2f", saturation)) " +
						  "backlog=\(backlog ? 1 : 0) behind=\(behind ? 1 : 0) base=\(Self.megabytes(base))MB/s")
		case let .keep(level, base, trial, saturation):
			PlayerLog.log(trialText(level: level, base: base, trial: trial, saturation: saturation, verdict: "keep"))
		case let .stepBack(from, _, base, trial, saturation, restFor):
			PlayerLog.log(trialText(level: from, base: base, trial: trial, saturation: saturation, verdict: "stepBack"))
			PlayerLog.log("[Prefetch] rest L>=\(from) for=\(Int(restFor))s")
		case let .inconclusive(level, saturation):
			PlayerLog.log("[Prefetch] trial L=\(level) sat=\(String(format: "%.2f", saturation)) verdict=inconclusive")
		case .hardRest:
			PlayerLog.log("[Prefetch] " + hardRestText(decision))
		}
	}

	private func trialText(level: Int, base: Double, trial: Double, saturation: Double, verdict: String) -> String {
		let gain = base > 0 ? Int(((trial / base) - 1) * 100) : 0
		return "[Prefetch] trial L=\(level) base=\(Self.megabytes(base))MB/s trial=\(Self.megabytes(trial))MB/s " +
			"gain=\(gain >= 0 ? "+" : "")\(gain)% sat=\(String(format: "%.2f", saturation)) verdict=\(verdict)"
	}

	func hardRestText(_ decision: MultiConnectionConcurrencyController.Decision?) -> String {
		guard case let .hardRest(from, target, ceiling, restFor)? = decision else { return "hardRest none" }
		return "hardRest L=\(from)→\(target) ceiling=\(ceiling) for=\(Int(restFor))s"
	}

	static func megabytes(_ bytesPerSecond: Double) -> String {
		String(format: "%.1f", bytesPerSecond / 1_000_000)
	}

	func logConnection(_ connection: MultiConnectionResponse.Connection?, host: String, known: Bool) {
		guard let connection else { return }
		let key = "\(host)@\(connection.identity)"
		guard !known || (policy.auto && !loggedConnections.contains(key)) else { return }
		if loggedConnections.count >= 256 { loggedConnections.removeAll(keepingCapacity: true) }
		loggedConnections.insert(key)
		PlayerLog.log("[Prefetch] host=\(host) proto=\(connection.networkProtocol) " +
					  "remote=\(connection.remote) localPort=\(connection.localPort) reused=\(connection.reused)")
	}
}

extension MultiConnectionPrefetcher {
	func isTier1Host(_ host: String, track: Int? = nil) -> Bool {
		let canonical = MultiConnectionPlanner.canonicalHost(host)
		if let track, tracks.indices.contains(track) {
			return tracks[track].tier1Hosts.contains(canonical)
		}
		return tracks.contains { $0.tier1Hosts.contains(canonical) }
	}

	func availableHosts(track: Int) -> [URL] {
		let now = clock()
		let nowTimestamp = Date().timeIntervalSince1970
		let hasSpeed = hosts.values.contains(where: { $0.speed != nil })
		let helpers = tracks[track].helpers
		if !hasSpeed {
			var eligible: [URL] = []
			eligible.reserveCapacity(helpers.count)
			for url in helpers {
				let meta = MultiConnectionPlanner.urlMeta(for: url)
				if meta.isFresh(at: nowTimestamp), (hosts[meta.host]?.demotedUntil ?? 0) <= now {
					eligible.append(url)
				}
			}
			return eligible
		}
		let tier1 = tracks[track].tier1Hosts
		var entries: [(url: URL, host: String, rank: Int, speed: Double)] = []
		entries.reserveCapacity(helpers.count)
		for url in helpers {
			let meta = MultiConnectionPlanner.urlMeta(for: url)
			let state = hosts[meta.host]
			guard meta.isFresh(at: nowTimestamp), (state?.demotedUntil ?? 0) <= now else { continue }
			let speed = state?.speed
			let rank = (tier1.contains(meta.canonicalHost) || speed != nil) ? 0 : 1
			entries.append((url, meta.host, rank, speed ?? 0))
		}
		entries.sort { lhs, rhs in
			if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
			return lhs.speed > rhs.speed
		}
		if !policy.auto {
			let pieces = hosts.values.reduce(0) { $0 + $1.pieces }
			if pieces % 6 == 0, let untried = entries.firstIndex(where: { hosts[$0.host] == nil }) {
				entries.insert(entries.remove(at: untried), at: 0)
			}
		}
		return entries.map(\.url)
	}

	func explorationEdge() -> String? {
		let pieces = hosts.values.reduce(0) { $0 + $1.pieces }
		guard policy.explores, hosts.values.contains(where: { $0.speed != nil }),
			  pieces > 0, pieces % 6 == 0, lastExploredPieces != pieces else { return nil }
		var fallbackHost: String?
		for track in tracks.indices {
			let tier1 = tracks[track].tier1Hosts
			for url in availableHosts(track: track) {
				let meta = MultiConnectionPlanner.urlMeta(for: url)
				guard hosts[meta.host] == nil else { continue }
				if tier1.contains(meta.canonicalHost) {
					return edgeKey(meta.host)
				}
				if fallbackHost == nil {
					fallbackHost = meta.host
				}
			}
		}
		return fallbackHost.map(edgeKey)
	}

	func recordFailure(host: String, error: any Error) {
		if case MultiConnectionTransportError.policyUnavailable(let reason) = error {
			policyBlocked = true
			PlayerLog.log("[Prefetch] policy-unavailable reason=\(reason) → quiet")
		} else if policy.auto {
			noteAutoFailure(host: host, error: error)
		} else {
			var state = hosts[host] ?? Host()
			state.failures += 1
			if state.failures >= 2 { state.demotedUntil = clock() + 60 }
			hosts[host] = state
			PlayerLog.log("[Prefetch] drop host=\(host) failures=\(state.failures) reason=transport_or_range")
		}
	}

	func shouldMarkCandidateFailed(
		track: Int, failedHosts: Set<String>, retries: Int
	) -> Bool {
		let now = clock()
		guard !allHelperHostsDemoted(now: now) else { return false }
		let nowTimestamp = Date().timeIntervalSince1970
		var configuredFresh: Set<String> = []
		for url in tracks[track].helpers {
			let meta = MultiConnectionPlanner.urlMeta(for: url)
			if meta.isFresh(at: nowTimestamp), let host = meta.rawHost {
				configuredFresh.insert(host)
			}
		}
		guard !configuredFresh.isEmpty else { return false }
		if configuredFresh.allSatisfy({ (hosts[$0]?.demotedUntil ?? 0) > now }) { return false }
		return retries > Work.maxRangeRetries || configuredFresh.isSubset(of: failedHosts)
	}

	func noteAutoFailure(host: String, error: any Error) {
		let now = clock()
		var state = hosts[host] ?? Host()
		switch error {
		case MultiConnectionTransportError.policyUnavailable(let reason):
			policyBlocked = true
			PlayerLog.log("[Prefetch] policy-unavailable reason=\(reason) → quiet")
			return
		case MultiConnectionTransportError.refused(let status):
			let isEstablished = isTier1Host(host) || state.pieces > 0
			let isRateLimit = (error as? MultiConnectionTransportError)?.isRateLimitRefusal ?? false
			if !isEstablished {
				// Unproven synthesized mirror rejected the request — sideline it without lowering concurrency.
				state.failures += 4
				state.demotedUntil = max(state.demotedUntil, now + 3600)
				hosts[host] = state
				PlayerLog.log("[Prefetch] mirror rejected host=\(host) status=\(status) — sidelined")
				return
			}
			state.failures += 2
			state.demotedUntil = max(state.demotedUntil, now + 60)
			hosts[host] = state
			guard isRateLimit else {
				PlayerLog.log("[Prefetch] host rejected host=\(host) status=\(status) — rotating host")
				return
			}
			refusals += 1
			let decision = controller.noteRefusal(now: now)
			PlayerLog.log("[Prefetch] refusal host=\(host) edge=\(edgeKey(host)) status=\(status) " +
						  "class=\(status == 200 ? "json" : "status") → " +
						  (decision == nil ? "coalesced" : hardRestText(decision)))
			if decision != nil { storeMemo() }
			return
		default:
			state.failures += 1
			if state.failures >= 2 { state.demotedUntil = max(state.demotedUntil, now + 60) }
			hosts[host] = state
			PlayerLog.log("[Prefetch] drop host=\(host) failures=\(state.failures) reason=transport_or_range")
		}
	}

	func storeMemo() {
		guard !memoFrozen else { return }
		if !memo.store(controller.memo, for: policy, generation: memoGeneration, now: clock()) {
			memoFrozen = true
			PlayerLog.log("[Prefetch] memo store dropped: reset since open")
		}
	}

	func updateAssistAvailability() {
		let nowTimestamp = Date().timeIntervalSince1970
		let trackAvailableAfter: [TimeInterval] = tracks.map { track in
			var earliest = TimeInterval.infinity
			for url in track.helpers {
				let meta = MultiConnectionPlanner.urlMeta(for: url)
				guard meta.isFresh(at: nowTimestamp), let host = meta.rawHost else { continue }
				let until = hosts[host]?.demotedUntil ?? 0
				if until < earliest { earliest = until }
			}
			return earliest
		}
		assistAvailability.update(
			suppressed: suppressed,
			parked: parked,
			policyBlocked: policyBlocked,
			trackAvailableAfter: trackAvailableAfter
		)
	}

	func allHelperHostsDemoted(now: TimeInterval) -> Bool {
		var hasAny = false
		for track in tracks {
			for url in track.helpers {
				guard let host = MultiConnectionPlanner.urlMeta(for: url).rawHost else { continue }
				hasAny = true
				if (hosts[host]?.demotedUntil ?? 0) <= now { return false }
			}
		}
		return hasAny
	}

	func hasDemotedTrackCooldown(now: TimeInterval) -> Bool {
		if allHelperHostsDemoted(now: now) { return true }
		guard cooldownWakeTask != nil else { return false }
		return tracks.contains { track in
			var hasAny = false
			for url in track.helpers {
				guard let host = MultiConnectionPlanner.urlMeta(for: url).rawHost else { continue }
				hasAny = true
				if (hosts[host]?.demotedUntil ?? 0) <= now { return false }
			}
			return hasAny
		}
	}

	func cancelCooldownWake() {
		cooldownWakeTask?.cancel()
		cooldownWakeTask = nil
	}

	func scheduleCooldownWakeIfNeeded(
		pending: [MultiConnectionPlanner.Candidate]?,
		fallbackTracks: Set<Int> = []
	) {
		guard canSchedule, activeRequests == 0, cooldownWakeTask == nil else { return }
		let neededTracks: Set<Int>
		if let pending {
			guard !pending.isEmpty else { return }
			neededTracks = Set(pending.map(\.track))
		} else {
			neededTracks = Set(failedCandidates.map(\.track)).union(fallbackTracks)
		}
		guard !neededTracks.isEmpty,
			  let delay = cooldownWakeDelay(for: neededTracks, pending: pending) else { return }
		let wakeEpoch = epoch
		cooldownWakeTask = Task { [weak self] in
			do { try await Task.sleep(for: .seconds(delay)) } catch { return }
			guard !Task.isCancelled else { return }
			await self?.handleCooldownWake(expectedEpoch: wakeEpoch)
		}
	}

	private func cooldownWakeDelay(
		for neededTracks: Set<Int>, pending: [MultiConnectionPlanner.Candidate]?
	) -> TimeInterval? {
		let now = clock()
		let nowTimestamp = Date().timeIntervalSince1970
		var earliestCooldown = TimeInterval.infinity
		var hasAvailableHost = false
		for trackIndex in neededTracks where tracks.indices.contains(trackIndex) {
			var trackHasAvailable = false
			var trackEarliest = TimeInterval.infinity
			for url in tracks[trackIndex].helpers {
				let meta = MultiConnectionPlanner.urlMeta(for: url)
				guard meta.isFresh(at: nowTimestamp), let host = meta.rawHost else { continue }
				let until = hosts[host]?.demotedUntil ?? 0
				if until <= now {
					trackHasAvailable = true
				} else if until < trackEarliest {
					trackEarliest = until
				}
			}
			if trackHasAvailable {
				hasAvailableHost = true
			} else {
				earliestCooldown = min(earliestCooldown, trackEarliest)
			}
		}
		if earliestCooldown.isFinite, earliestCooldown > now {
			return max(0.25, min(120, earliestCooldown - now))
		}
		if hasAvailableHost, !failedAutoRetryUsed, hasBlockedFailedCandidate(in: pending) {
			failedAutoRetryUsed = true
			return 3.0
		}
		return nil
	}

	private func hasBlockedFailedCandidate(in pending: [MultiConnectionPlanner.Candidate]?) -> Bool {
		guard !failedCandidates.isEmpty else { return false }
		guard let pending else { return true }
		return pending.contains { candidate in
			failedCandidates.contains {
				$0.track == candidate.track && $0.claimRange == candidate.claimRange
			}
		}
	}

	private func handleCooldownWake(expectedEpoch: UInt64) async {
		cooldownWakeTask = nil
		guard !Task.isCancelled, canSchedule, epoch == expectedEpoch else { return }
		failedCandidates.removeAll()
		updateAssistAvailability()
		await schedule()
	}
}

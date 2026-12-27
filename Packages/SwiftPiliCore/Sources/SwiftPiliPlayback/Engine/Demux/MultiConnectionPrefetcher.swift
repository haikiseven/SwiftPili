import Foundation
import SwiftPiliFoundation

public actor MultiConnectionPrefetcher {
	public struct StallPolicy: Sendable, Equatable {
		public var zeroByteDelay: TimeInterval = 0.75
		public var stallGapDelay: TimeInterval = 0.90
		public var slowDelay: TimeInterval = 1.10
		public var slowFloorBytesPerSec: Double = 256 * 1024
		public var demotionSeconds: TimeInterval = 15
		public var watchInterval: TimeInterval = 0.20

		public static let standard = Self()
	}

	private let telemetryIdentity = UUID()
	public let store: MediaByteRangeStore
	private let transport: any MultiConnectionTransport
	private let headers: [String: String]
	public let ahead: TimeInterval
	public let concurrencyLimit: Int
	public var tracks: [Track]
	public var hosts: [String: Host] = [:]
	public var works: [UUID: Work] = [:]
	public let workLimit: Int
	public var failedCandidates: Set<MultiConnectionPlanner.Candidate> = []
	private let quietGate: MultiConnectionQuietGate
	private let ownsQuietGate: Bool
	private var quiet: Bool { quietGate.isQuiet }
	public var suppressed = false
	public var parked = false
	public nonisolated let assistAvailability: MultiConnectionAssistAvailability
	public var cooldownWakeTask: Task<Void, Never>?
	public var stallWatchTask: Task<Void, Never>?
	public var stallWatchID: UInt64 = 0
	public let stallPolicy: StallPolicy
	public var failedAutoRetryUsed = false
	public var position: TimeInterval
	public var rate: Float
	public var epoch: UInt64 = 0
	public var completedFragments = 0
	public var hedges = 0
	public var drops = 0
	public var cancelledStagingBytes: Int64 = 0
	public var lastLog: TimeInterval = 0
	public var diagnosticBaseline: MediaByteRangeStore.ClaimDiagnostics?
	private var planning = false
	private var needsReschedule = false
	public let policy: MultiConnectionPolicy
	public var controller: MultiConnectionConcurrencyController
	public let memo: MultiConnectionLadderMemo
	public let memoGeneration: UInt64
	public var memoFrozen = false
	public let clock: @Sendable () -> TimeInterval
	public var allocation = MultiConnectionConcurrencyController.Allocation()
	public var admittedEdgeCount = 0
	public var admittedCapacity = 0
	public var rankZero: [Int: Range<Int64>] = [:]
	public var backlog = false
	public var claimable = false
	public var behind = false
	public var dedupSeen: (waits: Int64, timeouts: Int64)?
	public var policyBlocked = false
	public var refusals = 0
	public var peakEdgeRequests = 0
	public var tickEdgeMax = 0
	public var rankZeroWaitSince: TimeInterval?
	public var tickRankZeroWaitMs = 0
	public var loggedConnections: Set<String> = []

	public init(
		store: MediaByteRangeStore, tracks: [Track], ahead: TimeInterval, headers: [String: String] = [:],
		position: TimeInterval, rate: Float, quiet: Bool = false, quietGate: MultiConnectionQuietGate? = nil,
		transport: (any MultiConnectionTransport)? = nil,
		concurrencyLimit: Int = MultiConnectionPlanner.requestLimit(),
		workLimit: Int = MultiConnectionPlanner.workLimit(),
		policy: MultiConnectionPolicy? = nil,
		stallPolicy: StallPolicy = .standard,
		memo: MultiConnectionLadderMemo = .shared,
		clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
		networkBytes: MediaNetworkByteCounter? = nil
	) {
		let resolved = policy ?? .fixed(requestLimit: concurrencyLimit, workLimit: workLimit)
		self.policy = resolved
		self.stallPolicy = stallPolicy
		self.memo = memo
		self.clock = clock
		let learned = memo.entryAndGeneration(for: resolved)
		memoGeneration = learned.generation
		controller = MultiConnectionConcurrencyController(
			policy: resolved, memo: learned.entry, now: clock()
		)
		self.store = store
		self.headers = headers
		self.tracks = tracks
		self.ahead = ahead
		self.position = position
		self.rate = rate
		ownsQuietGate = quietGate == nil
		self.quietGate = quietGate ?? MultiConnectionQuietGate(quiet: quiet)
		self.transport = transport ?? MultiConnectionURLTransport(policy: resolved, networkBytes: networkBytes)
		self.concurrencyLimit = resolved.fixedRequestLimit
		self.workLimit = resolved.fixedWorkLimit
		assistAvailability = MultiConnectionAssistAvailability(trackCount: tracks.count)
	}

	deinit {
		cooldownWakeTask?.cancel()
		stallWatchTask?.cancel()
	}

	public nonisolated func isTailAssistAvailable(for trackIndex: Int) -> Bool {
		!quietGate.isQuiet && !quietGate.isParked && assistAvailability.isAvailable(track: trackIndex, now: clock())
	}

	public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
		ExperimentalSettingsPolicy.isAllowed(.multiConnection)
			&& environment["PATHA_MULTI_CONNECTION"] != "0"
			&& (!ExperimentalSettingsPolicy.diagnosticsEnabled || environment["PATHA_BYTE_CACHE"] != "0")
	}

	public func start() async {
		diagnosticBaseline = await store.diagnostics()
		updateAssistAvailability()
		PlayerLog.log("[Prefetch] on hosts=\(Set(tracks.flatMap { $0.helpers.compactMap(\.host) }).count) " +
					  "ahead=\(String(format: "%.0f", ahead))s limit=\(concurrencyLimit) works=\(workLimit) " +
					  ladderOpenDescription())
		await schedule()
	}

	public func update(cursors: [Int64], position: TimeInterval? = nil, rate: Float? = nil) async {
		var cursorChanged = false
		for index in tracks.indices where index < cursors.count {
			if tracks[index].cursor != cursors[index] { cursorChanged = true }
			tracks[index].cursor = cursors[index]
		}
		var rateChanged = false
		if let position, position.isFinite { self.position = position }
		if let rate, rate.isFinite, rate > 0 {
			if self.rate != rate { rateChanged = true }
			self.rate = rate
		}
		let wasParked = parked
		parked = false
		if cursorChanged || rateChanged || wasParked {
			failedCandidates.removeAll()
			failedAutoRetryUsed = false
		}
		updateAssistAvailability()
		await schedule()
	}

	public func setQuiet(_ value: Bool) async {
		if ownsQuietGate { quietGate.setQuiet(value) }
		if !value { policyBlocked = false }
		if value || quiet {
			needsReschedule = false
			cancelCooldownWake()
			cancelStallWatch()
		}
		if quietGate.quietReason == .policy, !works.isEmpty {
			PlayerLog.log("[Prefetch] policy quiet → cancel inflight=\(activeRequests) works=\(works.count)")
			cancelAllWork()
			controller.restartWindow(now: clock())
		}
		updateAssistAvailability()
		if !quiet { await schedule() }
	}

	public func seek(cursors: [Int64], position: TimeInterval) async {
		cancelCooldownWake()
		cancelAllWork()
		failedCandidates.removeAll()
		failedAutoRetryUsed = false
		controller.restartWindow(now: clock())
		await update(cursors: cursors, position: position)
	}

	public func park() async {
		parked = true
		needsReschedule = false
		cancelCooldownWake()
		cancelAllWork()
		controller.restartWindow(now: clock())
		updateAssistAvailability()
		await clearAheadBudgets()
	}

	public func cancel() async {
		suppressed = true
		needsReschedule = false
		cancelCooldownWake()
		cancelAllWork()
		controller.dropToStart(now: clock())
		memoFrozen = true
		updateAssistAvailability()
		await clearAheadBudgets()
	}

	private func clearAheadBudgets() async {
		for track in tracks { await store.setAheadBudget(track.key, bytes: 0) }
	}

	public func telemetry() -> MultiConnectionTelemetry {
		let active = activeRequests
		let state: MultiConnectionTelemetry.State
		if suppressed {
			state = .suppressed
		} else if parked || quietGate.isParked {
			state = .parked
		} else if quiet {
			state = .quiet
		} else if policyBlocked {
			state = .networkRestricted
		} else if active > 0 {
			state = .downloading
		} else if hasDemotedTrackCooldown(now: clock()) {
			state = .coolingDown
		} else {
			state = .idle
		}
		return MultiConnectionTelemetry(
			identity: telemetryIdentity, epoch: epoch,
			observedAt: ProcessInfo.processInfo.systemUptime, state: state,
			activeRequests: active, concurrencyLimit: level, level: level,
			activeHelperHosts: works.values.flatMap { $0.allFlights.map(\.host) }.sorted(),
			candidateHosts: Set(tracks.flatMap { $0.helpers.compactMap(\.host) }).count,
			completedBytes: hosts.values.reduce(0) { $0 + $1.bytes },
			completedFragments: completedFragments, stagedBytes: stagedBytes,
			discardedBytes: cancelledStagingBytes
		)
	}

	public func snapshot() -> Snapshot {
		Snapshot(
			inFlight: activeRequests, stagedBytes: Int(stagedBytes),
			completedFragments: completedFragments, drops: drops,
			cancelledStagingBytes: cancelledStagingBytes, hosts: hosts,
			activeWorks: works.count, activePayloadBytes: works.values.reduce(0) { $0 + $1.candidate.claimBytes },
			level: level, peakEdgeRequests: peakEdgeRequests, refusals: refusals, hedges: hedges
		)
	}

	public var activeRequests: Int { works.values.reduce(0) { $0 + $1.activeFlightCount } }
	public var level: Int { policy.auto ? controller.level : concurrencyLimit }
	private var stagedBytes: Int64 { works.values.reduce(0) { $0 + $1.stagingBytes } }

	private func cancelAllWork() {
		epoch &+= 1
		cancelStallWatch()
		for id in Array(works.keys) { cancelWork(id: id) }
	}

	public func cancelWork(id: UUID) {
		guard let work = works.removeValue(forKey: id) else { return }
		work.cancellation.cancel()
		store.release(work.claim)
		if !work.committing { settleRetiredWork(work) }
	}

	public func settleRetiredWork(_ work: Work) {
		guard !work.retirementSettled else { return }
		work.retirementSettled = true
		cancelledStagingBytes += work.stagingBytes
		work.stagingBytes = 0
		work.pieces.removeAll()
		work.flights.removeAll()
		work.hedgeFlights.removeAll()
		drops += 1
	}

}

extension MultiConnectionPrefetcher {
	public func schedule() async {
		guard canSchedule else { return }
		if planning {
			needsReschedule = true
			return
		}
		planning = true
		defer { planning = false }
		repeat {
			needsReschedule = false
			await scheduleOnce()
		} while needsReschedule && canSchedule
	}

	private func scheduleOnce() async {
		guard canSchedule else { return }
		pruneRetiredWork()
		refillQueues()
		let generation = epoch
		let cap = await store.caps.totalBytes
		guard generation == epoch, canSchedule else { return }
		let rates = tracks.map { track -> Double in
			let duration = track.fragments.reduce(0.0) { $0 + $1.durationSeconds }
			return duration.isFinite && duration > 0 ? Double(track.key.contentLength) / duration : 0
		}
		let budget = MultiConnectionPlanner.byteBudget(totalCap: cap, rates: rates, ahead: ahead)
		let shares = MultiConnectionPlanner.trackShares(budget: budget, rates: rates, ahead: ahead)
		let capShares = MultiConnectionPlanner.trackShares(
			budget: MultiConnectionPlanner.forwardCapCeiling(totalCap: cap), rates: rates, ahead: ahead
		)
		let snapshots = await resolvePlanningSnapshots()
		guard generation == epoch, canSchedule else { return }
		let context = PlanContext(
			cap: cap, budget: budget, shares: shares, capShares: capShares, rates: rates,
			heldByTrack: snapshots.heldByTrack, currentTailByTrack: snapshots.currentTailByTrack,
			generation: generation
		)
		for index in tracks.indices {
			let held = heldWindowBytes(track: index, heldRanges: snapshots.heldByTrack[index] ?? [])
			let protect = min(capShares[index], max(shares[index], held + shares[index]))
			await store.setAheadBudget(tracks[index].key, bytes: protect)
			guard generation == epoch, canSchedule else { return }
		}
		let pending = tracks.indices.flatMap { candidates(track: $0, context: context) }
		if policy.auto {
			await refreshLadderInputs(pending: pending, context: context)
			guard generation == epoch, canSchedule else { return }
		}
		await claimCandidates(pending, context: context)
		guard generation == epoch, canSchedule else { return }
		pruneRetiredWork()
		refillQueues()
		updateAssistAvailability()
		armStallWatchIfNeeded()
		if activeRequests > 0 {
			cancelCooldownWake()
		} else {
			scheduleCooldownWakeIfNeeded(pending: pending)
		}
	}

	public func claimCandidates(_ pending: [MultiConnectionPlanner.Candidate], context: PlanContext) async {
		var candidates = pending
		var blockedTracks: Set<Int> = []
		defer { if policy.auto { claimable = candidates.contains { !blockedTracks.contains($0.track) } } }
		while claimLoopAdmits(&candidates, blocked: blockedTracks) {
			let candidate = candidates.removeFirst()
			guard context.generation == epoch, canSchedule else { return }
			pruneRetiredWork()
			refillQueues()
			let rankZeroCandidate = isRankZero(candidate)
			guard rankZeroCandidate || claimAdmits(candidate) else { break }
			guard !availableHosts(track: candidate.track).isEmpty,
				  let missingRange = await resolveMissingSpan(for: candidate) else { continue }
			guard context.generation == epoch, canSchedule else { return }
			let resolved = MultiConnectionPlanner.Candidate(
				track: candidate.track, fragment: candidate.fragment,
				claimRange: missingRange, deadline: candidate.deadline
			)
			if rankZeroCandidate {
				ensureRoomForRankZero(for: resolved, context: context)
			}
			guard claimAdmits(resolved) else { break }
			await claimResolvedCandidate(resolved, context: context, blocked: &blockedTracks)
		}
	}

	public var canSchedule: Bool { !quiet && !quietGate.isParked && !suppressed && !parked && !policyBlocked }

	public func refillQueues() {
		for work in works.values where work.committing && work.hasQueuedBytes { work.refillAfterPublication = true }
		if policy.auto {
			refillByAllocation()
			return
		}
		let ordered = works.values.sorted { precedes($0.candidate, $1.candidate) }
		for work in ordered where !work.committing { launchPieces(work) }
	}

	public func launchPieces(_ work: Work) {
		guard canSchedule, !work.cancellation.isCancelled else { return }
		var occupied = Set(works.values.flatMap { $0.allFlights.map(\.host) })
		var connections = Set(occupied.compactMap { hosts[$0]?.connection?.identity })
		for url in availableHosts(track: work.candidate.track) {
			guard activeRequests < concurrencyLimit, work.hasQueuedBytes else { break }
			let host = url.host ?? ""
			guard work.canLaunch(on: host), !occupied.contains(host) else { continue }
			if let connection = hosts[host]?.connection?.identity, !connections.insert(connection).inserted { continue }
			startPiece(work, url: url, host: host, options: .init())
			occupied.insert(host)
		}
	}

	public func startPiece(_ work: Work, url: URL, host: String, options: MultiConnectionFetchOptions) {
		let range: Range<Int64>
		if let deferred = work.takeEligibleDeferredRange(for: host) {
			range = deferred
		} else {
			guard work.nextOffset < work.candidate.claimRange.upperBound else { return }
			var selected = min(work.pieceCap, MultiConnectionPlanner.pieceBytes(speed: hosts[host]?.speed))
			if work.nextOffset == work.candidate.claimRange.lowerBound {
				selected = min(
					selected, MultiConnectionPlanner.leadingPieceCeiling(claimBytes: work.candidate.claimBytes)
				)
			}
			let count = min(Int64(selected), work.candidate.claimRange.upperBound - work.nextOffset)
			range = work.nextOffset..<(work.nextOffset + count)
			work.nextOffset = range.upperBound
		}
		launchFlight(
			work, pieceKey: range.lowerBound, requestRange: range,
			url: url, host: host, options: options, isHedge: false
		)
	}

	public func launchFlight(
		_ work: Work, pieceKey: Int64, requestRange: Range<Int64>,
		url: URL, host: String, options: MultiConnectionFetchOptions, isHedge: Bool
	) {
		let id = work.id
		let flightID = UUID()
		let generation = work.epoch
		let key = tracks[work.candidate.track].key
		let started = clock()
		let task = Task { [transport, headers, quietGate] in
			do {
				var request = URLRequest(url: url)
				for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
				request.setValue(
					MediaByteRange.httpRangeHeader(
						offset: requestRange.lowerBound, length: requestRange.upperBound - requestRange.lowerBound
					),
					forHTTPHeaderField: "Range"
				)
				let response = try await transport.fetch(
					.init(request: request, range: requestRange, resourceLength: key.contentLength),
					quietGate: quietGate, options: options
				) { prefix in
					try await self.receivePrefix(
						id: id, flightID: flightID, generation: generation, pieceKey: pieceKey, prefix: prefix
					)
				}
				try Task.checkCancellation()
				try MultiConnectionValidation.headers(
					status: response.status, contentRange: response.contentRange,
					contentLength: response.contentLength,
					range: requestRange, resourceLength: key.contentLength, bodyCount: response.bodyCount
				)
				await finish(
					id: id, flightID: flightID, pieceKey: pieceKey,
					requestRange: requestRange, response: response, started: started
				)
			} catch {
				await finishFailure(
					id: id, flightID: flightID, host: host,
					pieceKey: pieceKey, range: requestRange, error: error
				)
			}
		}
		let flight = Flight(
			id: flightID, host: host, lane: options.lane,
			startedAt: started, lastProgressAt: started,
			requestRange: requestRange, task: task
		)
		if isHedge {
			work.hedgeFlights[pieceKey] = flight
			hedges += 1
		} else {
			work.pieces[pieceKey] = Piece(id: flightID, range: requestRange)
			work.flights[pieceKey] = flight
		}
		work.cancellation.insert(task)
		armStallWatchIfNeeded()
	}

	public func finish(
		id: UUID, flightID: UUID, pieceKey: Int64, requestRange: Range<Int64>,
		response: MultiConnectionResponse, started: TimeInterval
	) async {
		guard let work = works[id], ownsWork(work),
			  let piece = work.pieces[pieceKey] else { return }
		let isHedge = work.hedgeFlights[pieceKey]?.id == flightID
		let flight: Flight
		if isHedge, let activeHedge = work.hedgeFlights[pieceKey] {
			flight = activeHedge
			work.hedgeFlights[pieceKey] = nil
		} else if let activePrimary = work.flights[pieceKey], activePrimary.id == flightID, piece.id == flightID {
			flight = activePrimary
		} else {
			return
		}
		let host = flight.host
		let finishedAt = clock()
		let speed = Double(response.bodyCount) / max(0.001, finishedAt - started)
		var state = hosts[host] ?? Host()
		state.speed = MultiConnectionPlanner.updatedSpeed(previous: state.speed, sample: speed)
		state.failures = 0
		state.pieces += 1
		state.bytes += Int64(response.bodyCount)
		logConnection(response.connection, host: host, known: state.connection != nil)
		state.connection = response.connection ?? state.connection
		hosts[host] = state
		updateAssistAvailability()
		if policy.auto {
			controller.noteCompletion(bytes: Int64(response.bodyCount), seconds: finishedAt - started, now: finishedAt)
		}
		if isHedge {
			await logTick()
			return
		}
		guard piece.receivedThrough == piece.range.upperBound else {
			await fail(
				id: id, host: host, pieceKey: pieceKey, range: requestRange,
				error: PathAHTTPMediaSource.SourceError.invalidRange
			)
			return
		}
		let generation = epoch
		work.flights[pieceKey] = nil
		work.hedgeFlights.removeValue(forKey: pieceKey)?.task.cancel()
		if work.committing { work.refillAfterPublication = true }
		piece.terminalSucceeded = true
		work.completedResponseBytes += piece.range.upperBound - piece.range.lowerBound
		if piece.pending.isEmpty { work.pieces[pieceKey] = nil }
		await publishContiguousPieces(work)
		completeWorkIfReady(work)
		await logTick()
		guard generation == epoch, !work.cancellation.isCancelled,
			  works[id] === work || work.publishedThrough == work.candidate.claimRange.upperBound else { return }
		await schedule()
	}

}

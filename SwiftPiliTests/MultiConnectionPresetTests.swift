import Foundation
import os
import Testing
@testable import SwiftPili

@Suite("Online playback acceleration presets")
struct MultiConnectionPresetTests {
	/// Keep requests in flight until cancellation so we can inspect the first scheduling pass.
	private struct PendingTransport: MultiConnectionTransport {
		func fetch(
			_ request: MultiConnectionFetchRequest, quietGate: MultiConnectionQuietGate,
			options: MultiConnectionFetchOptions,
			consume: @escaping @Sendable (MultiConnectionPrefix) async throws -> Void
		) async throws -> MultiConnectionResponse {
			try await Task.sleep(for: .seconds(60))
			throw CancellationError()
		}
	}

	@Test("Adaptive playback uses the preset's starting level and ceiling on both network classes")
	func adaptiveLimits() {
		let limits: [MultiConnectionPreset: (start: Int, maximum: Int)] = [
			.aggressive: (16, 32), .standard: (8, 32), .gentle: (4, 8)
		]
		for network in [MultiConnectionNetworkClass.wifi, .expensive] {
			for (preset, (start, maximum)) in limits {
				let policy = MultiConnectionPolicy.make(networkClass: network, preset: preset, environment: [:])
				let controller = MultiConnectionConcurrencyController(policy: policy, now: 0)
				#expect(policy.auto)
				#expect(controller.level == start)
				#expect(controller.nextLevel(now: 0, capacity: 64) != nil)
				#expect(controller.ceiling(now: 0, capacity: 64) == maximum)
				#expect(policy.levels.last == maximum)
				let learned = MultiConnectionConcurrencyController(policy: policy, memo: .init(level: 32), now: 0)
				#expect(learned.level == maximum)
				#expect(learned.nextLevel(now: 0, capacity: 64) == nil)
			}
		}
	}

	@Test("A changed setting applies on the next load without changing the current prefetcher")
	func nextLoad() async throws {
		let suite = "test.playback.preset.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let store = MediaByteRangeStore(caps: .init(totalBytes: 64 << 20, backBytesPerKey: 0))
		let url = try #require(URL(string: "https://example.test/video.m4s"))
		let key = try #require(MediaByteRangeStore.Key.key(for: url, contentLength: 16 << 20))
		let track = MultiConnectionPrefetcher.Track(
			key: key, helpers: [url], tier1Hosts: ["example.test"],
			fragments: [
				.init(range: 0..<(8 << 20), startSeconds: 0, durationSeconds: 5),
				.init(range: (8 << 20)..<(16 << 20), startSeconds: 5, durationSeconds: 5)
			], cursor: 0
		)
		let memo = MultiConnectionLadderMemo()
		func load() -> MultiConnectionPrefetcher {
			let policy = MultiConnectionPolicy.make(
				networkClass: .wifi, preset: .load(defaults: defaults), environment: [:]
			)
			return MultiConnectionPrefetcher(
				store: store, tracks: [track], ahead: 60, headers: [:], position: 0, rate: 1,
				transport: PendingTransport(), policy: policy, memo: memo, clock: { 0 }
			)
		}
		let current = load()
		await current.start()
		MultiConnectionPreset.aggressive.save(defaults: defaults)
		#expect(await current.activeRequests == 8)
		await current.cancel()
		let next = load()
		await next.start()
		#expect(await next.activeRequests == 16)
		await next.cancel()
		MultiConnectionPreset.gentle.save(defaults: defaults)
		let gentle = load()
		await gentle.start()
		#expect(await gentle.activeRequests == 4)
		await gentle.cancel()
		#expect(!MultiConnectionFeatureGate.isEnabled(defaults: defaults))
		#expect(!MultiConnectionFeatureGate.cellularEnabled(defaults: defaults))
	}

	@Test("Learned levels and refusal cooldowns are isolated per scope and reset count after expiry")
	func scopedLearningAndIsolatedCooldown() {
		let memo = MultiConnectionLadderMemo()
		let standard = MultiConnectionPolicy.make(networkClass: .wifi, preset: .standard, environment: [:])
		let gentle = MultiConnectionPolicy.make(networkClass: .wifi, preset: .gentle, environment: [:])
		let aggressive = MultiConnectionPolicy.make(networkClass: .wifi, preset: .aggressive, environment: [:])
		let download = SegmentedFileDownloader.makePolicy(
			profile: .standardVideo, isCellular: false, verifiedAPIHosts: []
		)
		#expect(download.startLevel == 6 && download.totalBound == 16)
		let generation = memo.entryAndGeneration(for: standard).generation
		func controller(_ policy: MultiConnectionPolicy, at now: TimeInterval) -> MultiConnectionConcurrencyController {
			.init(policy: policy, memo: memo.entryAndGeneration(for: policy).entry, now: now)
		}
		memo.store(.init(level: 24), for: standard, generation: generation, now: 0)
		memo.store(.init(level: 12), for: download, generation: generation, now: 0)
		#expect(controller(standard, at: 1).level == 24)
		#expect(controller(download, at: 1).level == 12)
		#expect(controller(aggressive, at: 1).level == 16)

		// A download refusal must not poison playback scopes on the same network.
		var throttledDownload = controller(download, at: 1)
		let firstDecision = throttledDownload.noteRefusal(now: 2)
		#expect(firstDecision == .hardRest(from: 12, target: 8, ceiling: 8, restFor: 60))
		#expect(throttledDownload.memo.level == 12)
		memo.store(throttledDownload.memo, for: download, generation: generation, now: 2)
		#expect(controller(standard, at: 4).level == 24)
		#expect(controller(aggressive, at: 4).level == 16)
		#expect(controller(gentle, at: 4).level == 4)
		#expect(controller(download, at: 4).level == 8)

		// After the 60s cooldown expires, download restores its level and resets backoff count.
		var recovered = controller(download, at: 63)
		#expect(recovered.level == 12)
		#expect(!recovered.isThrottled(now: 63))
		let afterExpiryDecision = recovered.noteRefusal(now: 64)
		#expect(afterExpiryDecision == .hardRest(from: 12, target: 8, ceiling: 8, restFor: 60))

		memo.reset()
		let stored = memo.store(throttledDownload.memo, for: download, generation: generation, now: 5)
		#expect(!stored)
		#expect(controller(download, at: 5).level == 6)
	}

	@Test("Playback prefetcher isolates sessions from global memo and classifies 403 vs 412/429 and resets")
	func playbackSessionIsolationAndRefusalClassification() async throws {
		let memo = MultiConnectionLadderMemo()
		let policy = MultiConnectionPolicy.make(
			networkClass: .wifi,
			preset: .standard,
			environment: [:],
			verifiedAPIHosts: ["upos-sz-mirrorcos.bilivideo.com"]
		)
		let gen = memo.entryAndGeneration(for: policy).generation
		// Seed a poisoned global memo entry; playback must ignore it and start at preset startLevel (8).
		memo.store(
			.init(level: 2, hardRest: .init(ceiling: 2, until: 10_000, count: 4)),
			for: policy,
			generation: gen,
			now: 0
		)
		let nowBox = OSAllocatedUnfairLock(initialState: TimeInterval(100))
		let store = MediaByteRangeStore(caps: .init(totalBytes: 32 << 20, backBytesPerKey: 0))
		let primary = URL(string: "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/a.m4s")!
		let mirror = URL(string: "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/a.m4s")!
		let key = try #require(MediaByteRangeStore.Key.key(for: primary, contentLength: 16 << 20))
		let track = MultiConnectionPrefetcher.Track(
			key: key,
			helpers: [primary, mirror],
			tier1Hosts: ["upos-sz-mirrorcos.bilivideo.com"],
			fragments: [.init(range: 0..<(16 << 20), startSeconds: 0, durationSeconds: 20)],
			cursor: 0,
			primaryHost: primary.host
		)
		let prefetcher = MultiConnectionPrefetcher(
			store: store,
			tracks: [track],
			ahead: 30,
			position: 0,
			rate: 1,
			policy: policy,
			memo: memo,
			clock: { nowBox.withLock { $0 } }
		)
		#expect(await prefetcher.level == 8)

		// Unproven mirror 403/412/429 sidelines the mirror for 1 hour without reducing concurrency.
		await prefetcher.noteAutoFailure(
			host: "upos-sz-mirrorhw.bilivideo.com",
			error: MultiConnectionTransportError.refused(status: 403)
		)
		#expect(await prefetcher.level == 8)
		#expect(await prefetcher.hosts["upos-sz-mirrorhw.bilivideo.com"]?.demotedUntil == 3700)

		// Established host 403 rotates host without reducing concurrency.
		await prefetcher.noteAutoFailure(
			host: "upos-sz-mirrorcos.bilivideo.com",
			error: MultiConnectionTransportError.refused(status: 403)
		)
		#expect(await prefetcher.level == 8)
		#expect(await prefetcher.telemetry().throttled == false)

		// Connection resets only demote the failing host and never reduce concurrency.
		for _ in 0..<4 {
			await prefetcher.noteAutoFailure(
				host: "upos-sz-mirrorcos.bilivideo.com",
				error: URLError(.networkConnectionLost)
			)
		}
		#expect(await prefetcher.level == 8)

		// Established host 429 triggers session-scoped downgrade and marks telemetry as throttled.
		nowBox.withLock { $0 = 110 }
		await prefetcher.noteAutoFailure(
			host: "upos-sz-mirrorcos.bilivideo.com",
			error: MultiConnectionTransportError.refused(status: 429)
		)
		#expect(await prefetcher.level == 6)
		#expect(await prefetcher.telemetry().throttled == true)

		// A fresh playback prefetcher on the same memo still starts clean at 8.
		let nextPrefetcher = MultiConnectionPrefetcher(
			store: store,
			tracks: [track],
			ahead: 30,
			position: 0,
			rate: 1,
			policy: policy,
			memo: memo,
			clock: { nowBox.withLock { $0 } }
		)
		#expect(await nextPrefetcher.level == 8)
		#expect(await nextPrefetcher.telemetry().throttled == false)
	}

	@Test("MultiConnectionTransportError distinguishes 403 from rate-limit 412/429/200-json and display formats throttled text")
	func refusalClassificationAndThrottledDisplay() {
		#expect(MultiConnectionTransportError.refusal(status: 403, contentType: nil) == .refused(status: 403))
		#expect(MultiConnectionTransportError.refused(status: 403).isRateLimitRefusal == false)
		#expect(MultiConnectionTransportError.refused(status: 412).isRateLimitRefusal == true)
		#expect(MultiConnectionTransportError.refused(status: 429).isRateLimitRefusal == true)
		#expect(MultiConnectionTransportError.refusal(status: 200, contentType: "application/json")?.isRateLimitRefusal == true)

		let normal = MultiConnectionDisplay(
			state: .downloading, activeRequests: 8, concurrencyLimit: 8, isThrottled: false
		)
		#expect(normal.requestCountText == "8/8")

		let throttled = MultiConnectionDisplay(
			state: .downloading, activeRequests: 2, concurrencyLimit: 2, isThrottled: true
		)
		#expect(throttled.requestCountText == "2/2 (\(String(localized: "Throttled")))")
	}

	@Test("Normal trial stepBack never lowers concurrency below preset startLevel and exploration fires once per milestone")
	func startLevelFloorAndExplorationMilestone() async throws {
		let policy = MultiConnectionPolicy.make(networkClass: .wifi, preset: .standard, environment: [:])
		var controller = MultiConnectionConcurrencyController(policy: policy, now: 0)
		#expect(controller.level == 8)

		// Step up 8 -> 12, then fail trial -> must step back to 8 (never below startLevel).
		let obs = MultiConnectionConcurrencyController.Observation(
			saturated: true, backlog: true, behind: false, capacity: 16
		)
		_ = controller.observe(obs, now: 0)
		controller.noteCompletion(bytes: 10_000_000, seconds: 0.5, now: 1)
		let up = controller.observe(obs, now: 2.1)
		#expect(up.contains { if case .stepUp(from: 8, target: 12, _, _) = $0 { true } else { false } })
		#expect(controller.level == 12)
		// Finish settling
		_ = controller.observe(obs, now: 4.5)
		// Trial with zero gain -> stepBack to 8
		controller.noteCompletion(bytes: 10_000_000, seconds: 0.5, now: 5.5)
		let back = controller.observe(obs, now: 6.6)
		#expect(back.contains { if case .stepBack(from: 12, target: 8, _, _, _, _) = $0 { true } else { false } })
		#expect(controller.level == 8)

		// Exploration milestone only fires once per multiple-of-6 piece count.
		let store = MediaByteRangeStore(caps: .init(totalBytes: 32 << 20, backBytesPerKey: 0))
		let primary = URL(string: "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/a.m4s")!
		let mirrorA = URL(string: "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/a.m4s")!
		let key = try #require(MediaByteRangeStore.Key.key(for: primary, contentLength: 16 << 20))
		let track = MultiConnectionPrefetcher.Track(
			key: key,
			helpers: [primary, mirrorA],
			tier1Hosts: ["upos-sz-mirrorcos.bilivideo.com"],
			fragments: [.init(range: 0..<(16 << 20), startSeconds: 0, durationSeconds: 20)],
			cursor: 0,
			primaryHost: primary.host
		)
		let prefetcher = MultiConnectionPrefetcher(
			store: store, tracks: [track], ahead: 30, position: 0, rate: 1, policy: policy
		)
		await prefetcher.seedHostForTest(host: "upos-sz-mirrorcos.bilivideo.com", pieces: 6, speed: 5_000_000)
		let firstProbe = await prefetcher.explorationEdge()
		#expect(firstProbe == "upos-sz-mirrorhw.bilivideo.com")
		await prefetcher.markExploredForTest(6)
		let secondProbeSameMilestone = await prefetcher.explorationEdge()
		#expect(secondProbeSameMilestone == nil)
	}

	@MainActor
	@Test("Backup restores the preset, while missing and unknown presets resolve to standard")
	func backupCompatibility() throws {
		let suite = "test.backup.preset.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
		defer { try? FileManager.default.removeItem(at: file) }
		let filters = LocalContentFilterStore(storageURL: file, userDefaults: defaults, observesCloudBlocklist: false)
		func export() throws -> AppConfigurationBackupDocument {
			let data = try AppConfigurationBackupStore.exportJSONData(defaults: defaults, contentFilterStore: filters)
			return try AppConfigurationBackupStore.decodeBackup(from: data)
		}
		func restore(
			_ document: AppConfigurationBackupDocument, mode: AppConfigurationImportMode = .overwriteAll
		) throws {
			try AppConfigurationBackupStore.importBackup(
				document, mode: mode, defaults: defaults, contentFilterStore: filters, refreshLiveStores: false
			)
		}
		defaults.set(true, forKey: MultiConnectionFeatureGate.defaultsKey)
		let legacy = try export()
		#expect(MultiConnectionPreset.load(defaults: defaults) == .standard)
		MultiConnectionPreset.gentle.save(defaults: defaults)
		let saved = try export()
		defaults.set("unknown", forKey: MultiConnectionPreset.defaultsKey)
		#expect(MultiConnectionPreset.load(defaults: defaults) == .standard)
		try restore(saved)
		#expect(MultiConnectionPreset.load(defaults: defaults) == .gentle)
		try restore(legacy, mode: .mergeRulesOnly)
		#expect(MultiConnectionPreset.load(defaults: defaults) == .gentle)
		try restore(legacy)
		#expect(MultiConnectionPreset.load(defaults: defaults) == .standard)
		#expect(defaults.bool(forKey: MultiConnectionFeatureGate.defaultsKey))
	}
}

private extension MultiConnectionPrefetcher {
	func seedHostForTest(host: String, pieces: Int, speed: Double) {
		var state = hosts[host] ?? Host()
		state.pieces = pieces
		state.speed = speed
		hosts[host] = state
	}

	func markExploredForTest(_ pieces: Int) {
		lastExploredPieces = pieces
	}
}

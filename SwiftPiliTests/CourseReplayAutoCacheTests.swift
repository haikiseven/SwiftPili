import Foundation
import Testing
@testable import SwiftPili

@MainActor
@Suite("Courses, live replay and auto-cache", .serialized)
struct CourseReplayAutoCacheTests {
	private func makeDefaults() -> UserDefaults {
		let suite = "CourseReplayAutoCacheTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		return defaults
	}

	// MARK: Courses

	@Test func courseLinksResolveSeasonAndEpisodeTargets() throws {
		let season = try #require(URL(string: "https://www.bilibili.com/cheese/play/ss190?from=search"))
		let episode = try #require(URL(string: "https://m.bilibili.com/cheese/play/ep3237"))
		let video = try #require(URL(string: "https://www.bilibili.com/video/BV1GJ411x7h7"))
		let foreign = try #require(URL(string: "https://example.com/cheese/play/ss190"))
		#expect(CourseCatalog.linkTarget(for: season) == .season(190))
		#expect(CourseCatalog.linkTarget(for: episode) == .episode(3237))
		#expect(CourseCatalog.linkTarget(for: video) == nil)
		#expect(CourseCatalog.linkTarget(for: foreign) == nil)
	}

	@Test func courseSeasonBecomesVideoDetailWithPlayableEpisodesOnly() throws {
		let json = #"""
		{"season_id":190,"title":"Korean","subtitle":"TOPIK","cover":"https://c/s.jpg",
		 "up_info":{"mid":7,"uname":"Teacher","avatar":"https://c/a.jpg"},
		 "episodes":[
		  {"id":1,"aid":11,"cid":101,"title":"Intro","duration":120,"episode_can_view":true,"play":9},
		  {"id":2,"aid":12,"cid":102,"title":"Paid","duration":300,"episode_can_view":false},
		  {"id":3,"aid":13,"cid":103,"title":"Lesson 2","duration":600,"episode_can_view":true}
		 ]}
		"""#
		let season = try JSONDecoder().decode(PUGVSeason.self, from: Data(json.utf8))
		#expect(season.playableEpisodes.map(\.id) == [1, 3])
		let catalog = CourseCatalog()
		catalog.register(season)
		#expect(catalog.entry(forAid: 13) == .init(seasonID: 190, episodeID: 3))
		#expect(catalog.entry(forAid: 12) == nil)

		let info = try #require(catalog.videoInfo(forAid: 13))
		#expect(info.aid == 13 && info.cid == 103 && info.title == "Lesson 2")
		#expect(info.owner.mid == 7 && info.owner.name == "Teacher")
		#expect(info.pages?.count == 1)
		let collection = try #require(info.ugcSeason)
		#expect(collection.id == -190)
		#expect(collection.allEpisodes.map(\.aid) == [11, 13])
		let drawer = VideoDetailPartsPageState(
			source: .season(collection, currentAid: 13, currentCid: 103, owner: "Teacher"), mode: .list
		)
		#expect(drawer.subscriptionTarget == nil)
	}

	// MARK: Live replay

	@Test func hlsReplayKeepsInitSegmentAndRollingWindow() throws {
		let buffer = LiveReplayBuffer(window: 4, enabled: true)
		buffer.begin(.fragmentedMP4, header: Data("INIT".utf8))
		for index in 0..<8 { buffer.appendSegment(Data("S\(index)".utf8), duration: 1) }
		#expect(buffer.availableSeconds == 6)
		let clip = try #require(buffer.snapshot(lastSeconds: 3))
		#expect(clip.container == .fragmentedMP4)
		#expect(String(decoding: clip.data, as: UTF8.self) == "INITS5S6S7")
		#expect(clip.duration == 3)
		buffer.reset()
		#expect(buffer.snapshot() == nil)

		let disabled = LiveReplayBuffer(window: 4, enabled: false)
		disabled.begin(.mpegTS)
		disabled.appendSegment(Data([1]), duration: 1)
		#expect(disabled.snapshot() == nil)
	}

	private func flvTag(type: UInt8, timestamp: Int, payload: [UInt8]) -> Data {
		var bytes: [UInt8] = [type]
		let size = payload.count
		bytes += [UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
		bytes += [UInt8(timestamp >> 16 & 0xFF), UInt8(timestamp >> 8 & 0xFF), UInt8(timestamp & 0xFF), UInt8(timestamp >> 24 & 0xFF)]
		bytes += [0, 0, 0]
		bytes += payload
		let previous = 11 + size
		bytes += [UInt8(previous >> 24 & 0xFF), UInt8(previous >> 16 & 0xFF), UInt8(previous >> 8 & 0xFF), UInt8(previous & 0xFF)]
		return Data(bytes)
	}

	@Test func flvReplayStartsOnKeyframeWithSequenceHeaders() throws {
		let buffer = LiveReplayBuffer(window: 2, enabled: true)
		buffer.begin(.flv)
		let header = Data([0x46, 0x4C, 0x56, 1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
		let script = flvTag(type: 18, timestamp: 0, payload: [2, 0])
		let avcConfig = flvTag(type: 9, timestamp: 0, payload: [0x17, 0, 1])
		let aacConfig = flvTag(type: 8, timestamp: 0, payload: [0xAF, 0, 0x12])
		var stream = header + script + avcConfig + aacConfig
		for second in 0..<6 {
			stream += flvTag(type: 9, timestamp: second * 1000, payload: [second % 3 == 0 ? 0x17 : 0x27, 1, UInt8(second)])
			stream += flvTag(type: 8, timestamp: second * 1000 + 10, payload: [0xAF, 1, UInt8(second)])
		}
		// Feed in uneven chunks to exercise tag reassembly.
		var offset = 0
		for size in [5, 40, 3, 200, 7] where offset < stream.count {
			let end = min(stream.count, offset + size)
			buffer.appendFLV(stream.subdata(in: offset..<end))
			offset = end
		}
		if offset < stream.count { buffer.appendFLV(stream.subdata(in: offset..<stream.count)) }

		let clip = try #require(buffer.snapshot(lastSeconds: 2))
		#expect(clip.container == .flv)
		let prefix = header + script + avcConfig + aacConfig
		#expect(clip.data.prefix(prefix.count) == prefix)
		// The window covers seconds 4-5; the clip must rewind to the keyframe at second 3.
		let firstMedia = clip.data.subdata(in: prefix.count..<(prefix.count + 14))
		#expect(firstMedia[firstMedia.startIndex + 11] == 0x17)
		#expect(firstMedia[firstMedia.startIndex + 13] == 3)
	}

	@Test func morePolicyOffersReplayOnlyForLive() {
		var context = PlayerMoreSheetContext(mode: .live, canSaveLiveReplay: true)
		#expect(PlayerMoreSheetPolicy.topActions(for: context).contains(.saveLiveReplay))
		context.mode = .vod
		#expect(!PlayerMoreSheetPolicy.topActions(for: context).contains(.saveLiveReplay))
		let settings = SettingsCategoryController(screen: .category(.playbackBehavior)).liveReplaySection(defaults: makeDefaults())
		#expect(settings.rows.count == 2)
		#expect(settings.rows[1].enabled)
	}

	// MARK: Auto-cache

	@Test func autoCacheSetsBaselineThenQueuesNewUploadsWithinLimits() async {
		let service = AutoCacheService(defaults: makeDefaults())
		service.networkIsAllowed = { true }
		service.hasCapacity = { true }
		let uploads = UploadFeed()
		service.fetchUploads = { _ in await uploads.items }
		var queued: [Int] = []
		service.enqueue = { item, _, _ in
			queued.append(item.aid)
			return .started("BV\(item.aid)_1")
		}
		service.isEnabled = true
		service.setTracking(true, mid: 7, name: "Creator")
		#expect(service.isTracking(7))

		await uploads.set([.init(aid: 1, created: 100, length: "10:00")])
		#expect(await service.run() == 0)
		#expect(service.creators[7]?.lastSeenPubdate == 100)

		var capacity = false
		service.hasCapacity = { capacity }
		service.maxPerRun = 2
		service.maxMinutes = 30
		await uploads.set([
			.init(aid: 1, created: 100, length: "10:00"),
			.init(aid: 2, created: 200, length: "45:00"),
			.init(aid: 3, created: 300, length: "05:00"),
			.init(aid: 4, created: 400, length: "08:00"),
			.init(aid: 5, created: 500, length: "09:00"),
		])
		#expect(await service.run() == 0 && service.deferredForPressure)
		#expect(service.creators[7]?.lastSeenPubdate == 100)
		capacity = true
		#expect(await service.resumeIfDeferred() == 2 && !service.deferredForPressure)
		#expect(queued == [3, 4])
		#expect(service.creators[7]?.lastSeenPubdate == 500)
		#expect(Set(service.cachedItems.keys) == ["BV3_1", "BV4_1"])
		#expect(service.creators[7]?.pending?.map(\.aid) == [5])
		await uploads.set([])
		#expect(await service.run() == 1)
		#expect(queued == [3, 4, 5])
		#expect(service.creators[7]?.pending == nil)

		service.setTracking(false, mid: 7, name: "Creator")
		#expect(await service.run() == 0)
		service.isEnabled = false
	}

	@Test func sameTimestampAndFailedAdmissionsSurviveRestartWithoutClaimingManualDownloads() async {
		let defaults = makeDefaults()
		let service = AutoCacheService(defaults: defaults)
		service.networkIsAllowed = { true }
		service.hasCapacity = { true }
		service.isEnabled = true
		service.setTracking(true, mid: 7, name: "Test")
		service.fetchUploads = { _ in [.init(aid: 1, created: 1, length: "00:20")] }
		_ = await service.run()
		service.fetchUploads = { _ in (2...4).map { .init(aid: $0, created: 2, length: "00:20") } }
		service.enqueue = { item, _, _ in
			switch item.aid {
			case 2: .retry
			case 3: .existing
			default: .started("BV4_1")
			}
		}
		#expect(await service.run() == 1)
		let restored = AutoCacheService(defaults: defaults)
		restored.hasCapacity = { true }
		restored.networkIsAllowed = { true }
		restored.fetchUploads = { _ in [] }
		restored.enqueue = { item, _, _ in .started("BV\(item.aid)_1") }
		#expect(await restored.run() == 1)
		#expect(Set(restored.cachedItems.keys) == ["BV2_1", "BV4_1"])
		#expect(restored.creators[7]?.pending == nil)
		restored.isEnabled = false
	}

	@Test func automaticTransfersRespectBothNetworkPreferences() {
		let manual = DownloadNetworkPolicy(allowsCellular: true)
		#expect(manual.forTransfer(automaticCache: false, wifiOnly: true) == manual)
		let automatic = manual.forTransfer(automaticCache: true, wifiOnly: true)
		#expect(!automatic.allowsCellular && !automatic.multiConnectionEnabled)
		let restricted = DownloadNetworkPolicy(allowsCellular: false)
		#expect(!restricted.forTransfer(automaticCache: true, wifiOnly: false).allowsCellular)
	}

	@Test func autoCacheSettingsReflectServiceState() {
		let service = AutoCacheService(defaults: makeDefaults())
		let section = SettingsCategoryController(screen: .category(.networkStorage)).autoCacheSection(service: service)
		#expect(section.rows.count == 7)
		#expect(section.rows.last?.enabled == false)
		#expect(section.rows[2].enabled == false)
	}
}

private actor UploadFeed {
	private(set) var items: [UserVideoResult.UserVideoItem] = []
	func set(_ next: [UserVideoResult.UserVideoItem]) { items = next }
}

extension UserVideoResult.UserVideoItem {
	init(aid: Int, created: Int, length: String) {
		let json = #"{"aid":\#(aid),"bvid":"BV\#(aid)","title":"Video \#(aid)","length":"\#(length)","created":\#(created)}"#
		self = try! JSONDecoder().decode(Self.self, from: Data(json.utf8))
	}
}

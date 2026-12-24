import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Focus filter, watch time and App Intents", .serialized)
struct FocusAndWatchTimeTests {
	private func makeDefaults() -> UserDefaults {
		let suite = "FocusAndWatchTimeTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		return defaults
	}

	@Test func focusFilterMapsTabsAndPersists() {
		let defaults = makeDefaults()
		let state = FocusFilterState(defaults: defaults)
		#expect(state.hiddenTabs.isEmpty)
		#expect(!state.configuration.isActive)
		state.apply(.init(hidesHome: true, hidesMoments: false, hidesLive: true, stopsAutoplay: true))
		#expect(state.hiddenTabs == [.home, .live])
		#expect(FocusFilterState(defaults: defaults).configuration.stopsAutoplay)
		state.apply(.init())
		#expect(state.hiddenTabs.isEmpty)
	}

	@Test func focusFilterIntentDescribesEnabledFilters() async throws {
		var intent = SwiftPiliFocusFilter()
		intent.hidesHome = true
		intent.stopsAutoplay = true
		let subtitle = String(localized: intent.displayRepresentation.subtitle ?? "")
		#expect(subtitle.contains(String(localized: "Home")))
		#expect(subtitle.contains(String(localized: "Autoplay")))
	}

	@Test func stopAutoplayDowngradesPlayNextOnly() {
		let player = PlayerViewModel.shared
		let previous = player.playbackOrder
		let focus = FocusFilterState.shared.configuration
		defer {
			player.playbackOrder = previous
			FocusFilterState.shared.apply(focus)
		}
		player.playbackOrder = .playNext
		FocusFilterState.shared.apply(.init(stopsAutoplay: true))
		#expect(player.effectivePlaybackOrder == .pauseAtEnd)
		player.playbackOrder = .loopOne
		#expect(player.effectivePlaybackOrder == .loopOne)
		FocusFilterState.shared.apply(.init())
		player.playbackOrder = .playNext
		#expect(player.effectivePlaybackOrder == .playNext)
	}

	@Test func watchTimeAggregatesByDayKindSubjectAndHour() throws {
		let store = WatchTimeStore(defaults: makeDefaults(), fileURL: nil)
		let creator = PlaybackMemoryStore.Subject.uploader(mid: 1, name: "Creator")
		let series = PlaybackMemoryStore.Subject.season(id: 2, title: "Anime")
		let now = Date()
		store.record(600, kind: .video, subject: creator, at: now)
		store.record(300, kind: .bangumi, subject: series, at: now)
		store.record(1200, kind: .video, subject: creator, at: now.addingTimeInterval(-86_400))
		let today = store.today(now)
		#expect(today.seconds == 900)
		#expect(today.kinds["video"] == 600)
		#expect(today.hours.reduce(0, +) == 900)
		let week = store.recentDays(7, endingAt: now)
		#expect(week.count == 7)
		#expect(week.last?.seconds == 900)
		#expect(week.reduce(0) { $0 + $1.seconds } == 2100)
		#expect(store.topSubjects(in: week).map(\.title) == ["Creator", "Anime"])
		#expect(store.kindTotals(in: week).map(\.kind) == [.video, .bangumi])
		store.record(-5, kind: .live, subject: nil, at: now)
		#expect(store.today(now).seconds == 900)
		store.clear()
		#expect(store.days.isEmpty)
	}

	@Test func dailyLimitFiresOnceThenEveryFifteenMinutes() {
		let store = WatchTimeStore(defaults: makeDefaults(), fileURL: nil)
		let now = Date()
		store.record(29 * 60, kind: .video, subject: nil, at: now)
		#expect(!store.consumeLimitCrossing(at: now))
		store.dailyLimitMinutes = 30
		#expect(!store.consumeLimitCrossing(at: now))
		store.record(60, kind: .video, subject: nil, at: now)
		#expect(store.consumeLimitCrossing(at: now))
		#expect(!store.consumeLimitCrossing(at: now))
		store.record(14 * 60, kind: .video, subject: nil, at: now)
		#expect(!store.consumeLimitCrossing(at: now))
		store.record(60, kind: .video, subject: nil, at: now)
		#expect(store.consumeLimitCrossing(at: now))
	}

	@Test func statisticsPageAndSettingsExposeLimitControls() {
		let store = WatchTimeStore(defaults: makeDefaults(), fileURL: nil)
		store.record(120, kind: .live, subject: .uploader(mid: 3, name: "Streamer"))
		let page = WatchStatsPageController(store: store)
		page.loadViewIfNeeded()
		page.reload()
		#expect(page.tableView.numberOfSections == WatchStatsPageController.Section.allCases.count)
		#expect(page.tableView.numberOfRows(inSection: WatchStatsPageController.Section.subjects.rawValue) == 1)
		#expect(page.tableView.numberOfRows(inSection: WatchStatsPageController.Section.limit.rawValue) == 1)
		store.dailyLimitMinutes = 60
		page.reload()
		#expect(page.tableView.numberOfRows(inSection: WatchStatsPageController.Section.limit.rawValue) == 2)
		#expect(WatchStatsPageController.limitLabel(0) == String(localized: "Off"))

		let settings = SettingsCategoryController(screen: .category(.playbackBehavior))
		let section = settings.watchTimeSection(store: store)
		#expect(section.rows.count == 2)
		#expect(section.rows[1].enabled)
		#expect(SettingsSearchCatalog.search("防沉迷").contains { $0.id == "playback.dailyLimit" })
	}

	@Test func videoEntitiesBuildCanonicalLinks() {
		let video = VideoEntity(bvid: "BV1GJ411x7h7", title: "Never Gonna", creator: "Rick")
		#expect(video.url.absoluteString == "https://www.bilibili.com/video/BV1GJ411x7h7")
		#expect(UploaderEntity(id: 42, name: "UP").spaceURL.absoluteString == "https://space.bilibili.com/42")
	}

	@Test func deferredDiskLoadMergesEarlyWatchTime() async throws {
		let tempURL = FileManager.default.temporaryDirectory
			.appendingPathComponent("watch-time-deferred-\(UUID().uuidString).json")
		defer { try? FileManager.default.removeItem(at: tempURL) }
		let now = Date()
		let defaults = makeDefaults()
		let seeded = WatchTimeStore(defaults: defaults, fileURL: nil)
		let key = seeded.dayKey(for: now)
		let initial = [key: WatchTimeStore.DayRecord(day: key, seconds: 120, kinds: [WatchKind.video.rawValue: 120])]
		try JSONEncoder().encode(initial).write(to: tempURL, options: [.atomic])

		let store = WatchTimeStore(defaults: defaults, fileURL: tempURL, deferDiskLoad: true)
		store.record(30, kind: .video, subject: nil, at: now)
		await store.waitForInitialLoad()

		#expect(store.today(now).seconds == 150)
		#expect(store.today(now).kinds[WatchKind.video.rawValue] == 150)
	}
}

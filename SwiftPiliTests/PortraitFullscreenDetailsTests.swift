import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Portrait details presentation lifecycle")
struct PortraitFullscreenDetailsTests {
	@MainActor
	private final class Fixture {
		let model = VideoDetailViewModel()
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		let lifetime = ContentLinkLifetime()
		var active = true
		var events: [String] = []
		var routes: [Route] = []
		var episodes: [Int] = []
		var external: [URL] = []

		var request: PortraitDetailsRequest {
			PortraitDetailsRequest(
				model: model, coordinator: coordinator, isRouteActive: { self.active },
				onCollapseToStandardView: { self.events.append("standard") },
				onNavigateRoute: { self.routes.append($0); self.events.append("route") },
				onSelectSeasonEpisode: { episode, season, owner in
					self.episodes.append(episode.id)
					self.events.append("\(season.id):\(owner)")
				}, onSyncContext: { self.events.append("sync") }
			)
		}

		init() throws {
			let json = #"""
			{"aid":42,"cid":10,"bvid":"BV1test","title":"Demo","desc":"","pic":"","duration":75,"pubdate":1,
			 "owner":{"mid":7,"name":"Creator","face":""},
			 "stat":{"view":10,"danmaku":5,"reply":0,"favorite":0,"coin":0,"share":0,"like":1},
			 "pages":[{"cid":10,"page":1,"part":"One","duration":75},{"cid":20,"page":2,"part":"Two","duration":50}],
			 "ugc_season":{"id":4,"title":"Season","sections":[{"id":1,"episodes":[
			   {"id":1,"aid":42,"cid":10,"title":"A"},{"id":2,"aid":43,"cid":30,"title":"B"}]}]}}
			"""#
			model.videoInfo = try JSONDecoder().decode(VideoInfo.self, from: Data(json.utf8))
			model.currentCid = 10
		}

		func makePage(enabled: Bool = false) -> PortraitFullscreenDetailsController {
			let store = VideoAISummaryStore { _, cid, _ in
				let section = VideoConclusionResponse.ModelResult.OutlineSection(title: "Section", timestamp: 0, partOutline: [])
				return .available(.init(resultType: 1, summary: "Summary",
										outline: Array(repeating: section, count: cid == 10 ? 1 : 2)))
			}
			let page = PortraitFullscreenDetailsController(request: request, summaries: store)
			update(page, enabled: enabled)
			return page
		}

		func update(_ page: PortraitFullscreenDetailsController, enabled: Bool) {
			page.update(request: request, summaryEnabled: enabled, mode: .grid, style: .dark,
						tint: .systemPink, accent: .systemPink, animated: false,
						linkContext: lifetime.capture().preparingNavigation { self.events.append("prepare") },
						openExternal: { self.external.append($0) }, onMode: { _ in },
						onClose: { self.events.append("close") })
		}
	}

	@Test func chapterSelectionRequiresCurrentPartAndKeepsPlaybackPaused() throws {
		let fixture = try Fixture()
		let player = PlayerViewModel.shared
		player.stop()
		defer {
			player.stop()
			PlayerChapterStore.shared.clear()
		}
		fixture.model.adoptPlayerLease(player.claimOwnerLease(owner: "portrait-chapter"))
		player.mode = .vod
		player.currentAid = 42
		player.currentCid = 10
		player.duration = 75
		player.playbackIntent = .pausedByUser
		let chapter = VideoChapter(id: "next", title: "Demo", from: 23, to: 50, imgURL: nil)
		for cid in [10, 20] { PlayerChapterStore.shared.record([chapter], aid: 42, cid: cid) }
		let page = fixture.makePage()
		let before = player.lastSeekRequest
		player.currentCid = 20
		page.handle(.chapter(chapter))
		fixture.model.currentCid = 20
		page.handle(.chapter(chapter))
		#expect(player.lastSeekRequest == before)
		#expect(fixture.events.isEmpty)
		player.currentCid = 10
		fixture.model.currentCid = 10
		page.handle(.chapter(chapter))
		#expect(player.lastSeekRequest == 23)
		#expect(player.playbackIntent == .pausedByUser)
		#expect(!player.isPlaying)
		#expect(fixture.events == ["close"])
	}

	@Test func inactiveRouteRejectsActionsButDoneStillClosesOnce() throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		let root = try #require(page.topViewController as? PortraitDetailsPageController)
		let standard = try #require(root.navigationItem.rightBarButtonItem?.customView as? UIButton)
		#expect(page.overrideUserInterfaceStyle == .dark)
		#expect(page.mode == .grid)
		fixture.active = false
		standard.sendActions(for: .touchUpInside)
		page.handle(.user(7))
		page.handle(.search("test"))
		page.handle(.done)
		fixture.active = true
		standard.sendActions(for: .touchUpInside)
		page.handle(.done)
		page.handle(.user(7))
		#expect(fixture.events == ["close"])
		#expect(fixture.routes.isEmpty)
		#expect(page.state == nil)
	}

	@Test func nativeButtonClosesBeforeSwitchingToStandardView() throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		let button = try #require(page.topViewController?.navigationItem.rightBarButtonItem?.customView as? UIButton)
		button.sendActions(for: .touchUpInside)
		button.sendActions(for: .touchUpInside)
		#expect(fixture.events == ["close", "standard"])
	}

	@Test func stalePageCannotNavigateWhileVideoIsBeingReplaced() throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		let button = try #require(page.topViewController?.navigationItem.rightBarButtonItem?.customView as? UIButton)
		fixture.model.videoInfo = nil
		button.sendActions(for: .touchUpInside)
		page.handle(.user(7))
		#expect(fixture.routes.isEmpty)
		#expect(fixture.events.isEmpty)
		page.handle(.done)
		#expect(fixture.events == ["close"])
	}

	@Test func linksKeepParentPreparationAndSeparateExternalURLs() throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		let external = try #require(URL(string: "https://example.org/article"))
		let local = try #require(URL(string: "bilibili://space/42"))
		page.handle(.url(external))
		#expect(fixture.external == [external])
		#expect(fixture.events.isEmpty)
		fixture.lifetime.invalidate()
		page.handle(.url(local))
		#expect(fixture.routes.isEmpty)
		fixture.update(page, enabled: false)
		page.handle(.url(local))
		#expect(fixture.routes == [.userSpace(42)])
		#expect(fixture.events == ["prepare", "close", "route"])
	}

	@Test func episodeSelectionRequiresMatchingSeasonAndActiveRoute() throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		defer { page.tearDown() }
		let info = try #require(fixture.model.videoInfo)
		let episode = try #require(info.ugcSeason?.allEpisodes.last)
		let first = try #require(info.pages?.first)
		page.select(.part(first), from: .parts)
		#expect(page.pickedCid == nil)
		page.select(.episode(episode), from: .parts)
		page.select(.episode(episode), from: .season(99))
		fixture.active = false
		page.select(.episode(episode), from: .season(4))
		#expect(fixture.episodes.isEmpty)
		fixture.active = true
		page.select(.episode(episode), from: .season(4))
		#expect(fixture.episodes == [2])
		#expect(fixture.events == ["4:Creator"])
		#expect(page.isCurrent)
	}

	@Test func summariesTrackPartAndPreferenceWithoutRebuildingThePage() async throws {
		let fixture = try Fixture()
		let page = fixture.makePage()
		let root = try #require(page.topViewController)
		page.handle(.summary)
		#expect(fixture.events.isEmpty)
		fixture.update(page, enabled: true)
		try await waitUntil { page.state?.summaryCount == 1 }
		#expect(page.summaryEnabled)
		fixture.model.currentCid = 20
		try await waitUntil { page.state?.summaryCount == 2 }
		#expect(page.state?.parts?.currentItemTitle == "Two")
		#expect(page.topViewController === root)
		fixture.update(page, enabled: false)
		try await waitUntil { page.state?.summaryCount == nil }
		fixture.model.onlineCount = "100"
		page.tearDown()
		await Task.yield()
		#expect(page.state == nil)
		#expect(fixture.events.isEmpty)
	}

	@Test func nativeSummaryDoneAndDisableOnlyCloseCurrentChild() async throws {
		let fixture = try Fixture()
		let details = fixture.makePage(enabled: true)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = details
		window.isHidden = false
		defer { details.tearDown(); window.isHidden = true }
		try await waitUntil { details.state?.summaryCount == 1 }
		details.handle(.summary)
		let first = try #require(details.childSheet.root as? VideoSummaryPageController)
		try await waitUntil { first.viewIfLoaded?.window != nil && details.transitionCoordinator == nil }
		first.done()
		try await waitUntil { details.presentedViewController == nil && details.transitionCoordinator == nil }
		#expect(details.childSheet.root == nil && details.isCurrent)
		details.handle(.summary)
		let second = try #require(details.childSheet.root as? VideoSummaryPageController)
		try await waitUntil { second.viewIfLoaded?.window != nil && details.transitionCoordinator == nil }
		first.done()
		#expect(first !== second && details.childSheet.root === second)
		fixture.update(details, enabled: false)
		#expect(details.childSheet.root == nil)
		try await waitUntil { details.presentedViewController == nil }
		second.done()
		details.handle(.summary)
		#expect(details.isCurrent && details.childSheet.root == nil && fixture.events.isEmpty)
	}

	@Test func summaryBrowsingPreservesSelectionAndOnlyAcceptedSeekCloses() async throws {
		let fixture = try Fixture()
		let details = fixture.makePage(enabled: true)
		defer { details.tearDown() }
		let info = try #require(fixture.model.videoInfo)
		let session = VideoDetailAISummarySession(store: details.summaries)
		var attempts: [Int] = []
		var finishes: [Bool] = []
		func update(accept: Bool) {
			session.update(info: info, currentCid: { fixture.model.currentCid ?? info.cid },
						   accent: .orange, border: .separator, isCurrent: { details.summaryEnabled },
						   seek: { _, _, cid in
				attempts.append(cid)
				return accept
			}, finish: { finishes.append($0) })
		}
		update(accept: false)
		let view = try #require(session.page.view)
		try await waitUntil { self.first(view, VideoSummaryOutlineRow.self) != nil }
		let old = try #require(first(view, VideoSummaryOutlineRow.self))
		let chip = try #require(first(view, VideoSummaryPartChip.self, matching: { $0.cid == 20 }))
		chip.sendActions(for: .touchUpInside)
		#expect(fixture.model.currentCid == 10 && session.selectedCid == 20)
		#expect(first(view, UIActivityIndicatorView.self) != nil)
		old.sendActions(for: .touchUpInside)
		#expect(attempts.isEmpty)
		try await waitUntil { self.first(view, VideoSummaryOutlineRow.self) != nil }
		let row = try #require(first(view, VideoSummaryOutlineRow.self))
		row.sendActions(for: .touchUpInside)
		#expect(attempts == [20] && finishes.isEmpty)
		update(accept: true)
		#expect(session.selectedCid == 20)
		row.sendActions(for: .touchUpInside)
		row.sendActions(for: .touchUpInside)
		session.page.done()
		#expect(attempts == [20, 20] && finishes == [true])
	}

	@Test func playbackChangesRetargetSummaryAndDisableInvalidatesOldButtons() async throws {
		let fixture = try Fixture()
		let details = fixture.makePage(enabled: true)
		defer { details.tearDown() }
		let info = try #require(fixture.model.videoInfo)
		let session = VideoDetailAISummarySession(store: details.summaries)
		var finishes: [Bool] = []
		session.update(info: info, currentCid: { fixture.model.currentCid ?? info.cid },
					   accent: .blue, border: .separator, isCurrent: { details.summaryEnabled },
					   seek: { _, _, _ in Issue.record("Stale seek"); return true },
					   finish: { finishes.append($0) })
		let view = try #require(session.page.view)
		try await waitUntil { self.first(view, VideoSummaryOutlineRow.self) != nil }
		let previous = try #require(first(view, VideoSummaryOutlineRow.self))
		fixture.model.currentCid = 20
		previous.sendActions(for: .touchUpInside)
		try await waitUntil { session.selectedCid == 20 && self.first(view, VideoSummaryOutlineRow.self) != nil }
		let current = try #require(first(view, VideoSummaryOutlineRow.self))
		fixture.update(details, enabled: false)
		current.sendActions(for: .touchUpInside)
		try await waitUntil { finishes == [false] }
		session.page.done()
		#expect(finishes == [false] && fixture.events.isEmpty)
	}

	@Test func hostDeactivationBlocksLinksAndSummaryUntilReactivated() throws {
		let fixture = try Fixture()
		let details = fixture.makePage(enabled: true)
		defer { details.tearDown() }
		details.applyHostEnvironment(.init(isActive: false))
		let local = try #require(URL(string: "bilibili://space/42"))
		details.handle(.url(local))
		#expect(!details.summaryEnabled && fixture.events.isEmpty)
		details.applyHostEnvironment(.init())
		#expect(details.summaryEnabled)
		fixture.active = false
		#expect(!details.summaryEnabled)
		details.handle(.url(local))
		#expect(fixture.events.isEmpty)
	}

	@Test func accountChangeDiscardsPositiveAndNegativeSummaryCache() async {
		let fixture = AccountRevision()
		let store = VideoAISummaryStore(identity: { fixture.value }) { _, _, _ in .unavailable }
		store.record(.init(resultType: 1, summary: "First", outline: []), bvid: "BV", cid: 10)
		store.record(nil, bvid: "BV", cid: 20)
		fixture.value += 1
		#expect(store.summary(bvid: "BV", cid: 10) == nil)
		#expect(!store.isExplicitlyUnavailable(bvid: "BV", cid: 20))
		await store.load(bvid: "BV", cid: 10, upMid: 7)
		#expect(store.isExplicitlyUnavailable(bvid: "BV", cid: 10))
		#expect(store.cachedCount == 1)
	}

	@MainActor private final class AccountRevision {
		var value: UInt64 = 1
	}

	@Test func lateSummaryCannotOverwriteNewAccount() async throws {
		let account = AccountRevision()
		let pending = PendingFetch()
		let store = VideoAISummaryStore(identity: { account.value }) { _, _, _ in
			await pending.fetch()
		}
		let old = Task { await store.load(bvid: "BV", cid: 10, upMid: 7) }
		try await waitUntil { pending.resume != nil }
		account.value += 1
		store.record(nil, bvid: "BV", cid: 10)
		pending.resume?()
		let result = await old.value
		#expect(result == nil)
		#expect(store.isExplicitlyUnavailable(bvid: "BV", cid: 10))
	}

	@MainActor private final class PendingFetch {
		var resume: (() -> Void)?

		func fetch() async -> VideoConclusionFetchResult {
			await withCheckedContinuation { continuation in
				resume = {
					continuation.resume(returning: .available(.init(resultType: 1, summary: "Old", outline: [])))
				}
			}
		}
	}

	private func first<T: UIView>(_ root: UIView, _ type: T.Type, matching: (T) -> Bool = { _ in true }) -> T? {
		for child in root.subviews {
			if let match = child as? T, matching(match) { return match }
			if let match = first(child, type, matching: matching) { return match }
		}
		return nil
	}

	private func waitUntil(_ condition: () -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(2)
		while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
		try #require(condition())
	}
}

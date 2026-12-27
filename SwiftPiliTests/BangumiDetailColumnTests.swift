import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Bangumi native detail column")
struct BangumiDetailColumnTests {
	@Test func activeDivisionKeepsPlayerOnOnePaneWithoutChangingHeroPreference() throws {
		let state = BangumiDetailPageState(seasonId: 1, routePosition: nil, historyEpisode: nil)
		state.stageController.transition(to: .hero, isWideLayout: true, motion: .current)
		let bounds = CGRect(x: 0, y: 0, width: 950, height: 669)
		state.containerMetrics = PlayerDetailContainerMetrics(initialBounds: bounds)
		for active in [true, false] {
			let gap = CGRect(x: 460, y: 0, width: 30, height: 669)
			state.dividedStage = VideoDetailLayoutMetrics.DividedViewport(
				bounds: bounds, safeArea: .zero, division: active ? gap : nil,
				regularWidth: true, rtl: false
			)
			let geometry = BangumiRouteLifecycle.Host.pageLayout(state, wide: true).viewport.geometry
			#expect(state.effectiveStagePresentation == (active ? .stage : .hero))
			#expect(state.stageController.presentation == .hero)
			#expect(geometry.columnWidth == (active ? 426 : 950))
		}
		state.stageController.transition(to: .stage, isWideLayout: true, motion: .current)
		let flat = BangumiRouteLifecycle.Host.pageLayout(state, wide: true).viewport.geometry
		#expect(flat.columnWidth == 542)
		#expect(flat.panelWidth == 340)
		let horizontal = CGRect(x: 0, y: 310, width: 950, height: 24)
		state.hoverSplit = VideoDetailLayoutMetrics.HoverSplit(
			bounds: bounds, safeArea: .zero, division: horizontal
		)
		try #require(state.hoverSplit != nil)
		#expect(!state.usesWideLayout(regular: true))
		let stacked = BangumiRouteLifecycle.Host.pageLayout(state, wide: false)
		#expect(stacked.size.height == 310)
		#expect(stacked.viewport.playerAreaHeight == 334)
		#expect(state.stageController.presentation == .stage)
	}

	@Test func dividedStageRespectsReadingDirectionAndCompactFallback() throws {
		let state = BangumiDetailPageState(seasonId: 1, routePosition: nil, historyEpisode: nil)
		let bounds = CGRect(x: 0, y: 0, width: 950, height: 669)
		let safe = UIEdgeInsets(top: 48, left: 12, bottom: 20, right: 42)
		let gap = CGRect(x: 460, y: 0, width: 30, height: 669)
		state.stageController.transition(to: .stage, isWideLayout: true, motion: .current)
		for rtl in [false, true] {
			state.dividedStage = VideoDetailLayoutMetrics.DividedViewport(
				bounds: bounds, safeArea: safe, division: gap, regularWidth: true, rtl: rtl
			)
			try #require(state.dividedStage != nil)
			#expect(state.usesWideLayout(regular: true))
			#expect(!state.usesWideLayout(regular: false))
			let geometry = BangumiRouteLifecycle.Host.pageLayout(state, wide: true).viewport.geometry
			#expect(geometry.columnOriginX == (rtl ? 66 : 36))
			#expect(geometry.columnOriginX + geometry.columnWidth == 450)
			#expect(geometry.panelWidth == (rtl ? 414 : 384))
		}
		state.dividedStage = VideoDetailLayoutMetrics.DividedViewport(
			bounds: CGRect(x: 0, y: 0, width: 720, height: 669), safeArea: safe,
			division: gap, regularWidth: true, rtl: false)
		#expect(state.dividedStage == nil)
	}

	@Test func stageLinkFeedbackReusesControllerAndPassesThroughIdleTouches() throws {
		let host = BangumiRouteLifecycle.Host()
		host.loadViewIfNeeded()
		host.stage.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let app = AppCoordinator(playbackHookProvider: { nil })
		let feedback = ContentLinkFeedback(controller: app.contentLinks, scopeID: UUID(),
										   bottomPadding: 0, reducesMotion: true)
		host.updateLinkFeedback(feedback)
		let page = try #require(host.children.first as? ContentLinkFeedbackController)
		host.updateLinkFeedback(feedback)
		#expect(host.children.count == 1)
		#expect(host.stage.subviews.last === page.view)
		#expect(host.stage.hitTest(CGPoint(x: 40, y: 100), with: nil) == nil)
		host.detach()
		#expect(page.parent == nil)
		#expect(page.view.superview == nil)
	}

	@Test func compactUpdateReusesReplyNavigationAndRoot() throws {
		let host = BangumiRouteLifecycle.Host()
		host.loadViewIfNeeded()
		defer { host.detach() }
		let model = BangumiViewModel()
		let presenter = BangumiEpisodePresenter()
		let app = AppCoordinator(playbackHookProvider: { nil })
		host.bind(BangumiRouteLifecycle(
			source: model, readActivation: { .init(isActive: true, seasonId: 1, historyEpisode: nil) },
			readAccount: { AnyHashable(0) }, onAccount: {}, onDepart: {}, onActivate: {},
			onDisappearAction: {}, feedbackModel: model, episodePresenter: presenter
		))
		presenter.openComments()
		let content = CommentReplyContent(
			presentation: presenter.replies.presentation, root: .init(config: .init(), linksCurrent: { true }),
			destination: nil, ownsKeyboardSafeArea: true, onDismissed: {}
		)
		let stack = CommentReplyStack(
			content: content, reducesMotion: true, environment: .init(coordinator: app, openURL: { _ in }),
			parentLink: nil, defersLinks: false, threadLinks: ContentLinkLifetime()
		)
		host.updateCompactComments(top: 220, stack: stack, reduceMotion: true)
		let navigation = try #require(host.drawer?.children.first as? CommentReplyNavigationController)
		let root = try #require(navigation.topViewController)
		host.updateCompactComments(top: 260, stack: stack, reduceMotion: true)
		#expect(host.drawer?.children.first === navigation)
		#expect(navigation.topViewController === root)
	}

	@Test func compactDrawerReusesHostBelowPlayerAndDetaches() {
		let host = BangumiRouteLifecycle.Host()
		host.loadViewIfNeeded()
		let stage = host.stage
		stage.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		let drawer = host.mountDrawer(top: 220)
		stage.layoutIfNeeded()
		#expect(drawer.parent === host)
		#expect(drawer.view.frame.minY == stage.safeAreaInsets.top + 220)
		#expect(stage.hitTest(CGPoint(x: 40, y: 100), with: nil) == nil)
		let updated = host.mountDrawer(top: 260)
		stage.layoutIfNeeded()
		#expect(updated === drawer)
		#expect(drawer.view.frame.minY == stage.safeAreaInsets.top + 260)
		#expect(drawer.view.frame.maxY == stage.bounds.maxY)
		let wide = host.mountReplies()
		#expect(drawer.parent == nil)
		let compact = host.mountDrawer(top: 220)
		#expect(wide.parent == nil)
		host.detach()
		#expect(compact.parent == nil)
	}

	@Test func wideStagePreservesRepliesAndPassesToastTouchesThrough() {
		let host = BangumiRouteLifecycle.Host()
		host.loadViewIfNeeded()
		let stage = host.stage
		stage.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
		let replies = host.mountReplies()
		stage.setDismissAction {}
		stage.placePanel(width: 350, visible: true, docked: false, reduceMotion: true)
		stage.layoutIfNeeded()
		#expect(replies.parent === host)
		#expect(stage.panel.bounds.width == 350)
		#expect(stage.panel.bounds.height == stage.safeAreaLayoutGuide.layoutFrame.height - 2 * DetailStageLayout.outerMargin)
		#expect(stage.hitTest(stage.panel.center, with: nil)?.isDescendant(of: stage.panel) == true)
		stage.showToast(.init(text: "Saved", style: .success), reduceMotion: true)
		#expect(stage.subviews.last === stage.toast)
		#expect(!stage.toast.isUserInteractionEnabled)
		stage.placePanel(width: 350, visible: false, docked: false, reduceMotion: true)
		#expect(stage.panel.accessibilityElementsHidden)
		#expect(!stage.panel.isUserInteractionEnabled)
		#expect(host.mountReplies() === replies)
		host.detach()
		#expect(replies.parent == nil)
		#expect(stage.panel.isHidden)
	}

	@Test func portraitEpisodesSurviveSameSizeHoverRoundTrip() throws {
		let page = BangumiDetailPageState(seasonId: 7, routePosition: nil, historyEpisode: nil)
		let bounds = CGRect(x: 0, y: 0, width: 600, height: 852)
		let safe = UIEdgeInsets(top: 72, left: 0, bottom: 30, right: 0)
		let region = CGRect(x: 0, y: 416, width: 600, height: 20)
		page.containerMetrics = .init(initialBounds: bounds)
		page.canvas = .init(safeArea: safe)
		page.viewModel.selectedEpisodeId = 22
		let preference = page.stageController.presentation
		for fold: CGRect? in [nil, region, nil] {
			page.hoverSplit = .init(bounds: bounds, safeArea: safe, division: fold)
			let wide = page.usesWideLayout(regular: true)
			page.prepareCommentTransfer(toWide: wide)
			let layout = BangumiRouteLifecycle.Host.pageLayout(page, wide: wide)
			if let fold {
				#expect(layout.size.height + safe.top == fold.minY)
				#expect(layout.viewport.playerAreaHeight + safe.top == fold.maxY)
				#expect(!layout.viewport.commentsPresented)
			} else {
				#expect(!wide)
				#expect(layout.size.width == bounds.width)
				#expect(layout.radius == 0)
				#expect(page.effectiveStagePresentation == preference)
			}
			#expect(page.viewModel.selectedEpisodeId == 22)
			#expect(page.stageController.presentation == preference)
		}
	}

	@Test func portraitKeepsEpisodeSelectionForLandscapeCommentNavigation() throws {
		let host = BangumiRouteLifecycle.Host()
		host.loadViewIfNeeded()
		defer { host.detach() }
		let page = BangumiDetailPageState(seasonId: 7, routePosition: nil, historyEpisode: nil)
		page.viewModel.season = try fixture().season
		page.viewModel.selectedEpisodeId = 22
		page.stageController.transition(to: .hero, isWideLayout: true, motion: .current)
		let frame = CGRect(x: 0, y: 0, width: 669, height: 950)
		page.containerMetrics = PlayerDetailContainerMetrics(initialBounds: frame)
		let layout = BangumiRouteLifecycle.Host.pageLayout(page, wide: page.usesWideLayout(regular: true))
		#expect(!layout.wide)
		#expect(layout.size.width == frame.width)
		#expect(page.effectiveStagePresentation == .hero)
		#expect(page.stageController.presentation == .hero)

		host.bind(BangumiRouteLifecycle(
			source: page.viewModel, readActivation: { .init(isActive: true, seasonId: 7, historyEpisode: nil) },
			readAccount: { AnyHashable(0) }, onAccount: {}, onDepart: {}, onActivate: {},
			onDisappearAction: {}, pageState: page
		))
		let stage = host.stage
		stage.frame = frame
		let replies = host.mountReplies()
		stage.placePanel(width: 0, visible: false, docked: false, reduceMotion: true)
		#expect(!stage.panel.isUserInteractionEnabled)
		stage.frame = CGRect(x: 0, y: 0, width: 950, height: 669)
		page.containerMetrics = .init(initialBounds: stage.bounds)
		stage.placePanel(width: 340, visible: true, docked: false, reduceMotion: true)
		stage.layoutIfNeeded()
		#expect(stage.panel.frame.minY == DetailStageLayout.outerMargin)
		#expect(stage.panel.bounds.width == 340)
		#expect(page.viewModel.selectedEpisodeId == 22)
		#expect(stage.panel.subviews == [replies.view])
		#expect(host.mountReplies() === replies)
		#expect(replies.view.superview === stage.panel)
	}

	@Test func stageOverlayRoutesTapsAndAlignsResumeBanner() throws {
		let overlay = BangumiStageOverlayView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
		let geometry = DetailStageLayout.geometry(for: .stage, containerSize: overlay.bounds.size)
		overlay.setBannerColumn(geometry)
		overlay.banner.configure(title: "Episode", cinematic: false, reduced: true,
								 onResume: {}, onDismiss: {})
		overlay.setBannerVisible(true, reduceMotion: false)
		overlay.layoutIfNeeded()
		#expect(abs(overlay.banner.frame.minX - geometry.columnOriginX - 16) < 0.01)
		#expect(abs(overlay.banner.bounds.width - geometry.columnWidth + 32) < 0.01)
		overlay.setBannerColumn(nil)
		overlay.layoutIfNeeded()
		#expect(overlay.banner.frame.minX == 16)
		#expect(overlay.banner.frame.maxX == 884)
		let outside = CGPoint(x: 40, y: 40)
		#expect(overlay.hitTest(outside, with: nil) == nil)
		#expect(overlay.hitTest(overlay.banner.center, with: nil) != nil)
		var taps = 0
		overlay.setDismissAction { taps += 1 }
		let shield = try #require(overlay.hitTest(outside, with: nil) as? UIControl)
		shield.sendActions(for: .touchUpInside)
		#expect(taps == 1)
		overlay.setDismissAction(nil)
		overlay.setBannerVisible(false, reduceMotion: true)
		#expect(overlay.hitTest(overlay.banner.center, with: nil) == nil)
		#expect(overlay.banner.transform == .identity)
	}

	@Test func foldingPreservesTheVisibleBangumiPane() throws {
		let page = BangumiDetailPageState(seasonId: 1, routePosition: nil, historyEpisode: nil)
		let presenter = page.episodePresenter
		page.prepareCommentTransfer(toWide: true)
		page.prepareCommentTransfer(toWide: false)
		#expect(!presenter.comments.isPresented)
		page.prepareCommentTransfer(toWide: true)
		let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":51,"oid":123,"mid":8888,"rcount":1,"like":0,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
		""".utf8))
		let target = CommentThreadTarget(oid: 123, type: 1, root: root)
		presenter.openThread(target)
		page.prepareCommentTransfer(toWide: false)
		#expect(presenter.comments.isPresented)
		#expect(presenter.replies.target?.id == target.id)
		presenter.closeComments()
		page.prepareCommentTransfer(toWide: false)
		#expect(!presenter.comments.isPresented)
	}

	@Test func commentDismissalAndSourceChangesRespectReopening() throws {
		let presenter = BangumiEpisodePresenter()
		let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
		{"rpid":51,"oid":123,"mid":8888,"rcount":1,"like":0,"ctime":1700000000,
		 "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"Body"}}
		""".utf8))
		let target = CommentThreadTarget(oid: 123, type: 1, root: root)
		presenter.openComments()
		presenter.openThread(target)
		presenter.closeComments()
		#expect(!presenter.comments.isPresented)
		presenter.openComments()
		presenter.commentsDismissed()
		#expect(presenter.replies.target?.id == target.id)
		#expect(presenter.replies.presentation.isPresented)

		presenter.resetComments(changingSeason: false)
		#expect(presenter.comments.isPresented)
		#expect(presenter.replies.target == nil)
		#expect(!presenter.replies.presentation.isPresented)
		#expect(presenter.replies.presentation.anchors.sourceProvider == nil)

		presenter.openThread(target)
		presenter.resetComments(changingSeason: true)
		#expect(!presenter.comments.isPresented)
		#expect(presenter.replies.target == nil)
	}

	@Test func previewPreservesIndexAndRejectsStaleAccounts() {
		let account = BangumiPreviewAccount(session: UUID(), revision: 1)
		let urls = ["a", "b"].map { URL(fileURLWithPath: $0) }
		let item = ImagePreviewItem(urls: urls, index: 1)
		var received: [ImagePreviewItem] = []
		account.forward(item, current: account) { received.append($0) }
		account.forward(item, current: .init(session: UUID(), revision: 1)) { received.append($0) }
		account.forward(item, current: .init(session: account.session, revision: 2)) { received.append($0) }
		account.forward(.init(urls: urls, index: 2), current: account) { received.append($0) }
		#expect(received == [item])
		#expect(received.first?.index == 1)
	}

	@Test @MainActor func batchDownloadPreservesDefaultExpansion() throws {
		let nav = UINavigationController()
		BangumiEpisodePresenter.configureSheet(nav, idiom: .phone, width: .compact, content: .downloads)
		let sheet = try #require(nav.sheetPresentationController)
		#expect(sheet.detents.map(\.identifier) == [.medium, .large])
		#expect(sheet.largestUndimmedDetentIdentifier == nil)
		#expect(sheet.prefersScrollingExpandsWhenScrolledToEdge)
	}

	@Test @MainActor func compactPadEpisodeSheetPreservesMediumDetent() throws {
		let compact = UINavigationController()
		BangumiEpisodePresenter.configureSheet(compact, idiom: .pad, width: .compact)
		let sheet = try #require(compact.sheetPresentationController)
		#expect(compact.modalPresentationStyle == .pageSheet)
		#expect(sheet.detents.map(\.identifier) == [.medium, .large])
		#expect(sheet.largestUndimmedDetentIdentifier == .medium)
		#expect(!sheet.prefersScrollingExpandsWhenScrolledToEdge)
		let regular = UINavigationController()
		BangumiEpisodePresenter.configureSheet(regular, idiom: .pad, width: .regular)
		#expect(regular.modalPresentationStyle == .formSheet)
	}

	@MainActor @Observable
	fileprivate final class Playback {
		var cid = 1
		var fullscreen = true
		var revision: UInt64 = 0
	}

	@Test func downloadRequestIsolation() {
		let presenter = BangumiEpisodePresenter()
		let requests = presenter.requests
		let old = BatchDownloadPresentation(title: "Old", items: [], qualities: [])
		let next = BatchDownloadPresentation(title: "Next", items: [], qualities: [])
		let first = requests.begin()
		let second = requests.begin()
		requests.publish(old, for: first)
		#expect(requests.presentation == nil)
		requests.publish(next, for: second)
		presenter.closeDownload(old.id)
		#expect(requests.matches(next.id))
		presenter.closeDownload(next.id)
		requests.publish(next, for: second)
		#expect(requests.presentation == nil)
	}

	@Test func episodeDismissalSourceIsolation() {
		let source = Playback()
		let old = BangumiEpisodeTicket(season: 7, source: ObjectIdentifier(source))
		let reopened = BangumiEpisodeTicket(season: 7, source: ObjectIdentifier(source))
		#expect(old.accepts(old, season: 7, source: source, active: true))
		#expect(!old.accepts(reopened, season: 7, source: source, active: true))
		#expect(!old.accepts(nil, season: 7, source: source, active: true))
		#expect(!old.accepts(old, season: 8, source: source, active: true))
		#expect(!old.accepts(old, season: 7, source: Playback(), active: true))
		#expect(!old.accepts(old, season: 7, source: source, active: false))
	}

	@Test func departureClearsTemporaryAndPendingFeedback() {
		let model = BangumiViewModel()
		model.showContinueBanner = true
		model.showToast("progress", style: .progress)
		#expect(model.visibleToast?.text == "progress")
		model.showToast("failed", style: .error)
		#expect(model.visibleToast == nil)
		#expect(model.toast?.text == "failed")
		model.revokeLoadForRouteDeparture()
		#expect(model.toast == nil)
		#expect(!model.showContinueBanner)
	}

	@Test func errorFeedbackRouting() {
		let progress = ToastMessage(text: "added", style: .progress)
		let failure = ToastMessage(text: "failed", style: .error)
		#expect(BangumiErrorAlert.resolve(toast: progress, error: "load", hasEpisodes: false) == nil)
		#expect(BangumiErrorAlert.resolve(toast: progress, error: "load", hasEpisodes: true) == .episode("load"))
		#expect(BangumiErrorAlert.resolve(toast: failure, error: nil, hasEpisodes: false) == .operation("failed"))
	}

	@Test func routeAccountLifecycle() async {
		let host = BangumiRouteLifecycle.Host()
		let state = Playback()
		var accounts = 0
		var seasons: [Int] = []
		var departures = 0
		var releases = 0
		host.bind(BangumiRouteLifecycle(
			source: state,
			readActivation: {
				.init(isActive: state.fullscreen, seasonId: state.cid, historyEpisode: nil)
			},
			readAccount: { AnyHashable(state.revision) },
			onAccount: { accounts += 1 },
			onDepart: { departures += 1 },
			onActivate: { seasons.append(state.cid) },
			onDisappearAction: { releases += 1 }
		))
		host.beginAppearanceTransition(true, animated: false)
		host.endAppearanceTransition()
		for _ in 0..<100 where seasons.isEmpty { await Task.yield() }
		state.revision += 1
		for _ in 0..<100 where accounts < 2 { await Task.yield() }
		#expect(accounts == 2)
		#expect(seasons == [1])
		state.cid = 2
		for _ in 0..<100 where seasons.count < 2 { await Task.yield() }
		#expect(seasons == [1, 2])
		state.fullscreen = false
		for _ in 0..<100 where departures == 0 { await Task.yield() }
		#expect(departures == 1)
		host.beginAppearanceTransition(false, animated: false)
		host.endAppearanceTransition()
		host.detach()
		#expect(departures == 1)
		#expect(releases == 1)
	}

	@Test func playbackSyncSourceIsolation() async {
		let host = BangumiRouteLifecycle.Host()
		let old = Playback()
		let current = Playback()
		current.cid = 10
		var reads = 0
		var syncs: [String] = []
		func bind(_ state: Playback, _ label: String) {
			let playback = BangumiPlayerSync(
				source: state,
				read: {
					reads += 1
					return .init(currentCid: state.cid, isFullscreen: state.fullscreen,
								 danmakuSendFailure: nil, commentSourceRevision: state.revision)
				},
				onSync: { syncs.append(label) },
				onDanmakuFailure: { Issue.record("Unexpected failure") },
				onCommentSourceChanged: { Issue.record("Unexpected comment source change") }
			)
			host.bind(BangumiRouteLifecycle(
				source: state,
				readActivation: { .init(isActive: false, seasonId: 1, historyEpisode: nil) },
				readAccount: { AnyHashable(0) },
				onAccount: {}, onDepart: {}, onActivate: {}, onDisappearAction: {},
				playback: playback
			))
		}

		bind(old, "old")
		old.cid = 2 // Queue an invalidation before replacing the source.
		bind(current, "initial")
		for _ in 0..<10 { bind(current, "latest") }
		#expect(reads == 2)
		#expect(syncs.isEmpty)
		current.cid = 11
		for _ in 0..<100 where syncs.isEmpty { await Task.yield() }
		#expect(syncs == ["latest"])
		#expect(reads == 3)

		bind(old, "old")
		bind(current, "current")
		old.cid = 3
		current.cid = 12
		for _ in 0..<100 where syncs.count < 2 { await Task.yield() }
		#expect(syncs == ["latest", "current"])
		#expect(reads == 6)
		current.cid = 13
		host.detach()
		await Task.yield()
		#expect(reads == 6)
		#expect(syncs == ["latest", "current"])
	}

	@Test func playbackSyncLifecycle() async {
		let state = Playback()
		let observer = BangumiPlayerSync.Observer()
		var syncs = 0
		var changes = 0
		observer.bind(BangumiPlayerSync(
			source: state,
			read: {
				.init(currentCid: state.cid, isFullscreen: state.fullscreen,
					  danmakuSendFailure: nil, commentSourceRevision: state.revision)
			},
			onSync: {
				syncs += 1
				state.revision += 1
			},
			onDanmakuFailure: { Issue.record("Unexpected failure") },
			onCommentSourceChanged: { changes += 1 }
		))
		#expect(syncs == 0)
		state.cid = 2
		state.fullscreen = false
		for _ in 0..<100 where changes == 0 { await Task.yield() }
		#expect(syncs == 1)
		#expect(changes == 1)
		state.cid = 3
		observer.detach()
		await Task.yield()
		#expect(syncs == 1)
	}

	private func fixture() throws -> BangumiViewModel {
		let model = BangumiViewModel()
		let data = #"""
		{"season_id":7,"title":"Series","evaluate":"One\nTwo\nThree\nFour\nFive\nSix",
		 "rating":{"score":9.5,"count":105},"new_ep":{"desc":"Finale"},
		 "areas":[{"name":"Region"}],"styles":["A","B","C","D"],
		 "seasons":[{"season_id":7,"season_title":"  Season A "},{"season_id":8,"season_title":" "}],
		 "episodes":[{"id":11,"aid":12,"cid":13,"title":"1"}],
		 "section":[{"id":2,"title":"Extras","episodes":[{"id":22,"title":"Trailer"}]}]}
		"""#
		model.season = try JSONDecoder().decode(PGCSeasonInfo.self, from: Data(data.utf8))
		model.selectedEpisodeId = 22
		model.commentTotal = 15
		return model
	}

	private func state(_ model: BangumiViewModel, mode: DetailStagePresentation? = nil,
					   signedIn: Bool = true, download: Bool = true, expanded: Bool = false) -> BangumiDetailColumnState {
		let page = BangumiEpisodePageState(mainEpisodes: model.season?.episodes ?? [],
			extraSections: model.extraSections, selectedEpisodeId: model.selectedEpisodeId)
		return .init(model: model, seasonID: 7, presentation: mode, loggedIn: signedIn,
					 canDownload: download, expanded: expanded, episodes: page)
	}

	private func actions(_ send: @escaping (String) -> Void) -> BangumiDetailColumn.Actions {
		.init(onOffset: { send("offset:\(Int($0))") }, onHeroHeight: { _ in send("height") },
			  onSeason: { send("season:\($0)") }, onEpisodes: { send("episodes") }, onDownload: { send("download") },
			  onComments: { send("comments") }, onRetry: { send("retry") }, onToggleSynopsis: { send("toggle") },
			  onFollow: { send("follow") }, onStatus: { send($0.label) }, onUnfollow: { send("unfollow") })
	}

	private func find<T: UIView>(_ type: T.Type, in root: UIView, id: String? = nil) -> T? {
		if let match = root as? T, id == nil || match.accessibilityIdentifier == id { return match }
		for child in root.subviews {
			if let match = find(type, in: child, id: id) { return match }
		}
		return nil
	}

	@Test func metadataAndCommentEntryTrackPlayingEpisodeAndPresentation() throws {
		let model = try fixture()
		let compact = state(model, signedIn: false)
		#expect(compact.header?.canFollow == false)
		#expect(compact.header?.shareURL?.lastPathComponent == "ep22")
		#expect(compact.header?.tags == "Region / A / B / C")
		#expect(compact.header?.episode == "Trailer")
		#expect(compact.selector?.sectionTitle == "Extras")
		#expect(compact.selector?.currentItemTitle == compact.header?.episode)
		#expect(compact.seasons.map(\.title) == ["Season A", String(format: String(localized: "Season %lld"), 8)])
		#expect(compact.comments?.total == 15)
		#expect(compact.header?.heroComments == nil)
		let hero = state(model, mode: .hero)
		#expect(hero.comments == nil)
		#expect(hero.header?.heroComments == "15")
		let stage = state(model, mode: .stage)
		#expect(stage.comments == nil && stage.header?.heroComments == nil)
		model.commentsClosed = true
		model.selectedEpisodeId = nil
		#expect(state(model).comments == nil)
		#expect(state(model, mode: .hero).header?.heroComments == nil)
		#expect(state(model).header?.shareURL?.lastPathComponent == "ss7")
	}

	@Test func retryOnlyForFailedSeasonNotEpisodeFailures() throws {
		let model = BangumiViewModel()
		model.error = "offline"
		model.isLoading = true
		#expect(state(model).feedback == .loading)
		model.isLoading = false
		#expect(state(model).feedback == .failure("offline"))
		let column = BangumiDetailColumnView(frame: CGRect(x: 0, y: 0, width: 375, height: 400))
		var events: [String] = []
		let callbacks = actions { events.append($0) }
		let layout = BangumiDetailColumn.Layout(top: 12, bottom: 24, inset: 16)
		column.update(state(model), layout: layout, actions: callbacks, cinematic: true, reduced: false, animated: false)
		column.layoutIfNeeded()
		let error = try #require(find(UIContentUnavailableView.self, in: column))
		let failure = try #require(error.configuration as? UIContentUnavailableConfiguration)
		let retry = try #require(failure.buttonProperties.primaryAction)
		#expect(!error.isHidden && error.bounds.height > 0)
		UIButton().sendAction(retry)
		model.season = try JSONDecoder().decode(PGCSeasonInfo.self, from: Data("{}".utf8))
		let empty = state(model)
		#expect(empty.feedback == .unavailable("offline"))
		#expect(empty.selector == nil && !empty.canDownload)
		column.update(empty, layout: layout, actions: callbacks, cinematic: true, reduced: false, animated: false)
		let unavailable = try #require(error.configuration as? UIContentUnavailableConfiguration)
		#expect(unavailable.buttonProperties.primaryAction == nil)
		UIButton().sendAction(retry)
		#expect(events == ["retry"])
		model.season = try fixture().season
		#expect(state(model).feedback == nil)
	}

	@Test func nativeRowsMeasureExpandAndRebindWithoutReplayingStaleActions() throws {
		let model = try fixture()
		let column = BangumiDetailColumnView(frame: CGRect(x: 0, y: 0, width: 375, height: 400))
		let layout = BangumiDetailColumn.Layout(top: 12, bottom: 24, inset: 16)
		var taps: [String] = []
		let callbacks = actions { taps.append($0) }
		column.update(state(model), layout: layout, actions: actions { _ in Issue.record("Stale action") },
					  cinematic: true, reduced: false, animated: false)
		column.layoutIfNeeded()
		let selector = try #require(find(BangumiEpisodePageRow.self, in: column))
		let bar = try #require(find(UIKitVideoDockedEpisodeBarCell.self, in: selector))
		let open = try #require(find(UIButton.self, in: bar.contentView))
		let download = try #require(find(UIButton.self, in: column, id: "bangumi.batchDownload"))
		let follow = try #require(find(UIButton.self, in: column, id: "bangumi.followButton"))
		let toggle = try #require(find(UIButton.self, in: column, id: "bangumi.toggleSynopsis"))
		let summary = try #require(find(UILabel.self, in: column, id: "bangumi.synopsis"))
		let preview = try #require(find(HotCommentsCardView.self, in: column))
		let collapsedHeight = summary.bounds.height
		#expect(summary.numberOfLines == 3 && collapsedHeight > 0)
		#expect(selector.frame.width == 343 && selector.bounds.height >= 44)
		#expect(preview.frame.minY >= toggle.frame.maxY)
		column.update(state(model), layout: layout, actions: callbacks, cinematic: true, reduced: false, animated: false)
		follow.sendActions(for: .touchUpInside)
		toggle.sendActions(for: .touchUpInside)
		download.sendActions(for: .touchUpInside)
		open.sendActions(for: .touchUpInside)
		column.update(state(model, signedIn: false, download: false, expanded: true), layout: layout,
					  actions: callbacks, cinematic: true, reduced: false, animated: false)
		column.layoutIfNeeded()
		#expect(summary.numberOfLines == 0 && summary.bounds.height > collapsedHeight)
		#expect(download.isHidden)
		#expect(find(UIButton.self, in: column, id: "bangumi.followButton") == nil)
		follow.sendActions(for: .touchUpInside)
		download.sendActions(for: .touchUpInside)
		column.detach()
		open.sendActions(for: .touchUpInside)
		toggle.sendActions(for: .touchUpInside)
		#expect(taps == ["follow", "toggle", "download", "episodes"])
	}

	@Test func headerKeepsItsTreeForFollowAndTextChanges() throws {
		let model = try fixture()
		let column = BangumiDetailColumnView(frame: CGRect(x: 0, y: 0, width: 375, height: 600))
		let layout = BangumiDetailColumn.Layout(top: 12, bottom: 24, inset: 16)
		var taps: [String] = []
		let callbacks = actions { taps.append($0) }
		func render(signedIn: Bool = true) {
			column.update(state(model, signedIn: signedIn), layout: layout, actions: callbacks,
						  cinematic: true, reduced: false, animated: false)
			column.layoutIfNeeded()
		}
		render()
		let header = try #require(find(BangumiDetailColumnHeader.self, in: column))
		let title = try #require(find(UILabel.self, in: header, id: "bangumi.title"))
		let share = try #require(find(UIButton.self, in: column, id: "bangumi.share"))
		let follow = try #require(find(UIButton.self, in: column, id: "bangumi.followButton"))
		let frame = header.frame

		model.isUpdatingFollow = true
		render()
		#expect(find(UIButton.self, in: column, id: "bangumi.followButton") === follow)
		#expect(!follow.isEnabled && header.frame == frame)

		model.isFollowed = true
		model.followStatus = .watching
		model.isUpdatingFollow = false
		render()
		let menu = try #require(find(UIButton.self, in: column, id: "bangumi.followMenu"))
		#expect(menu === follow && menu.isEnabled && menu.showsMenuAsPrimaryAction)
		#expect(find(UIButton.self, in: column, id: "bangumi.followButton") == nil)
		#expect(find(UILabel.self, in: header, id: "bangumi.title") === title)
		#expect(find(UIButton.self, in: column, id: "bangumi.share") === share)
		#expect(header.frame.height == frame.height)
		follow.sendActions(for: .touchUpInside)
		#expect(taps.isEmpty)

		model.selectedEpisodeId = 11
		let episode = try #require(state(model).header?.episode)
		#expect(episode != "Trailer")
		render()
		#expect(find(UILabel.self, in: header, id: "bangumi.title") === title)
		#expect(find(UIButton.self, in: column, id: "bangumi.followMenu") === menu)
		#expect(labels(in: header).contains(episode) && !labels(in: header).contains("Trailer"))

		render(signedIn: false)
		#expect(find(UIButton.self, in: column, id: "bangumi.followMenu") == nil)
		#expect(find(UILabel.self, in: header, id: "bangumi.title") === title)
	}

	@Test func columnReusesRowHeightsUntilStateOrWidthChanges() throws {
		let model = try fixture()
		let column = BangumiDetailColumnView(frame: CGRect(x: 0, y: 0, width: 375, height: 600))
		let callbacks = actions { _ in }
		func render(_ top: CGFloat, inset: CGFloat = 16, expanded: Bool = false) {
			column.update(state(model, expanded: expanded), layout: .init(top: top, bottom: 24, inset: inset),
						  actions: callbacks, cinematic: true, reduced: false, animated: false)
			column.layoutIfNeeded()
		}
		render(12)
		let header = try #require(find(BangumiDetailColumnHeader.self, in: column))
		let summary = try #require(find(UILabel.self, in: column, id: "bangumi.synopsis"))
		let preview = try #require(find(HotCommentsCardView.self, in: column))
		let rows: [UIView] = [header, summary, preview]
		let frames = rows.map(\.frame)
		for top in [40, 80, 12] as [CGFloat] {
			render(top)
			column.setNeedsLayout()
			column.layoutIfNeeded()
			#expect(rows.map(\.frame) == frames)
		}
		render(12, expanded: true)
		#expect(summary.frame.height > frames[1].height && preview.frame.minY > frames[2].minY)
		render(12, inset: 100)
		#expect(header.frame.width == 175 && summary.frame.width == 175)
		#expect(summary.frame.height == ceil(summary.sizeThatFits(CGSize(width: 175, height: CGFloat.greatestFiniteMagnitude)).height))
	}

	private func labels(in root: UIView) -> [String] {
		var result = root.subviews.flatMap { labels(in: $0) }
		if let text = (root as? UILabel)?.text { result.append(text) }
		return result
	}

	@Test func bangumiViewportReusesChildAndProtectsReplacement() throws {
		let target = PlayerViewportTarget()
		let first = BangumiDetailColumn.Host()
		let second = BangumiDetailColumn.Host()
		first.loadViewIfNeeded()
		second.loadViewIfNeeded()
		first.install(target, mode: .live)
		let original = try #require(target.controller)
		first.install(target, mode: .live)
		#expect(first.children.count == 1 && target.controller === original)
		#expect(original.view.superview === first.container.slot)
		second.install(target, mode: .live)
		let replacement = try #require(target.controller)
		first.removeViewport()
		#expect(first.children.isEmpty && target.controller === replacement)
		second.install(target, mode: .hosted)
		#expect(second.children.isEmpty && target.controller == nil)
	}

	@Test func detailContainerReflowsOneColumnAndGatesCommentInteraction() throws {
		let model = try fixture()
		let container = BangumiDetailContainerView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
		container.semanticContentAttribute = .forceLeftToRight
		let callbacks = actions { _ in }
		func render(_ mode: DetailStagePresentation?, covered: Bool = false, header: CGFloat = 220) {
			let geometry = DetailStageLayout.geometry(for: mode ?? .hero, containerSize: container.bounds.size)
			let viewport = BangumiDetailColumn.Viewport(
				playerAreaHeight: header, geometry: geometry, restingHeight: 800,
				bottomSafeArea: 20, commentsPresented: covered
			)
			container.update(state(model, mode: mode), viewport: viewport, actions: callbacks,
							 cinematic: true, reduced: true, animated: false)
			container.layoutIfNeeded()
		}

		render(nil)
		let column = try #require(find(BangumiDetailColumnView.self, in: container))
		let scroll = try #require(find(UIScrollView.self, in: column))
		#expect(column.frame == CGRect(x: 0, y: 220, width: 390, height: 580))
		#expect(scroll.contentInset.top == DetailPlayerGeometry.contentTopGap)
		#expect(scroll.contentInset.bottom == 44)
		#expect(container.hitTest(CGPoint(x: 100, y: 100), with: nil) == nil)
		let contentPoint = CGPoint(x: 100, y: 350)
		#expect(container.hitTest(contentPoint, with: nil) != nil)
		render(nil, covered: true)
		#expect(container.hitTest(contentPoint, with: nil) == nil)
		#expect(container.accessibilityElementsHidden)

		container.frame.size = CGSize(width: 1024, height: 800)
		render(.hero, covered: true)
		#expect(container.isUserInteractionEnabled && !container.accessibilityElementsHidden)
		#expect(column.frame == container.bounds)
		#expect(scroll.contentInset.bottom == 324)
		let hero = DetailStageLayout.geometry(for: .hero, containerSize: container.bounds.size)
		#expect(scroll.contentInset.top == DetailStageLayout.contentTopInset(
			playerHeight: hero.playerSize.height, presentation: .hero))
		render(.stage)
		let stage = DetailStageLayout.geometry(for: .stage, containerSize: container.bounds.size)
		#expect(column.frame == CGRect(x: stage.columnOriginX, y: 0, width: stage.columnWidth, height: 800))
		#expect(scroll.contentInset.bottom == 44)
		#expect(container.hitTest(CGPoint(x: 990, y: 400), with: nil) == nil)

		container.frame.size = CGSize(width: 390, height: 800)
		render(nil, header: 140)
		#expect(column.frame == CGRect(x: 0, y: 140, width: 390, height: 660))
		#expect(column.layer.mask == nil)
		#expect(find(UIScrollView.self, in: container) === scroll)
		container.detach()
		#expect(scroll.delegate == nil)
		#expect(container.hitTest(contentPoint, with: nil) == nil)
	}

	@Test func wideColumnReportsRelativeOffsetAndSwitchesToPosterAndPanel() throws {
		let model = try fixture()
		model.isFollowed = true
		model.followStatus = .watching
		model.isUpdatingFollow = true
		let column = BangumiDetailColumnView(frame: CGRect(x: 0, y: 0, width: 768, height: 760))
		var events: [String] = []
		let callbacks = actions { events.append($0) }
		column.update(state(model, mode: .hero), layout: .init(top: 410, bottom: 300, inset: 24),
					  actions: callbacks, cinematic: true, reduced: true, animated: false)
		column.layoutIfNeeded()
		let menu = try #require(find(UIButton.self, in: column, id: "bangumi.followMenu"))
		#expect(!menu.isEnabled && menu.showsMenuAsPrimaryAction)
		let statuses = try #require(menu.menu?.children.first as? UIMenu)
		#expect(statuses.children.compactMap { $0 as? UIAction }.filter { $0.state == .on }.map(\.title) == [BangumiFollowStatus.watching.label])
		let comments = try #require(find(UIButton.self, in: column, id: "bangumi.comments"))
		let scroll = try #require(find(UIScrollView.self, in: column))
		#expect(column.layer.mask == nil && scroll.contentOffset.y == -410)
		comments.sendActions(for: .touchUpInside)
		scroll.contentOffset.y = -350
		column.scrollViewDidScroll(scroll)
		#expect(events.contains("comments") && events.last == "offset:60")
		column.update(state(model, mode: .stage), layout: .init(top: 260, bottom: 24, inset: 4),
					  actions: callbacks, cinematic: true, reduced: true, animated: false)
		column.layoutIfNeeded()
		#expect(scroll.contentOffset.y == -260)
		#expect(find(UIButton.self, in: column, id: "bangumi.comments") == nil)
		#expect(find(UILabel.self, in: column, id: "bangumi.title")?.numberOfLines == 2)
		column.detach()
		let count = events.count
		comments.sendActions(for: .touchUpInside)
		column.scrollViewDidScroll(scroll)
		#expect(events.count == count)
	}

	@Test func continueControlsUseLatestEpisodeAndDetachIndependently() throws {
		let banner = BangumiDetailColumnContinueView()
		var events: [String] = []
		banner.configure(title: "First", cinematic: true, reduced: true,
						 onResume: { events.append("old") }, onDismiss: { events.append("old close") })
		let resume = try #require(find(UIButton.self, in: banner, id: "bangumi.resume"))
		let dismiss = try #require(find(UIButton.self, in: banner, id: "bangumi.dismissResume"))
		let configuration = try #require(dismiss.configuration)
		#expect(configuration.contentInsets == NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
		for dimension in [NSLayoutConstraint.Attribute.width, .height] {
			#expect(dismiss.constraints.contains {
				$0.firstAttribute == dimension && $0.relation == .greaterThanOrEqual && $0.constant == 28
			})
		}
		banner.configure(title: "Second", cinematic: true, reduced: true,
						 onResume: { events.append("resume") }, onDismiss: { events.append("close") })
		#expect(resume.accessibilityValue == "Second")
		resume.sendActions(for: .touchUpInside)
		dismiss.sendActions(for: .touchUpInside)
		banner.detach()
		resume.sendActions(for: .touchUpInside)
		dismiss.sendActions(for: .touchUpInside)
		#expect(events == ["resume", "close"])
	}
}

import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct PlayerLandscapeSideDrawerTests {
	@Test func landscapeSettingsHeaderUsesCurrentCloseAction() throws {
		let form = PlayerSettingsFormController()
		var calls = 0
		form.onClose = { calls += 10 }
		let header = form.makeLandscapeHeader(title: "Equalizer")
		let label = try #require(header.arrangedSubviews.first as? UILabel)
		let done = try #require(header.arrangedSubviews.last as? UIButton)
		#expect(label.text == "Equalizer")
		#expect(header.directionalLayoutMargins == NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
		form.onClose = { calls += 1 }
		done.sendActions(for: .touchUpInside)
		#expect(calls == 1)
	}

	@Test func drawerOnlyReservesLeadingBackEdge() {
		let bounds = CGRect(x: 0, y: 0, width: 800, height: 360)
		for rtl in [false, true] {
			#expect(!PlayerLandscapeDrawerController.allowsDragStart(x: rtl ? 780 : 20, bounds: bounds, rtl: rtl))
			#expect(PlayerLandscapeDrawerController.allowsDragStart(x: rtl ? 8 : 792, bounds: bounds, rtl: rtl))
		}
	}

	@Test func drawerPresentationReentersAndKeepsRTLBackdropFixed() throws {
		let host = PlayerLandscapeDrawerController()
		defer { host.detach() }
		host.bind(.subtitles(player: .shared), chrome: .zero, reduced: false, opaque: true, dismiss: {})
		host.view.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
		host.view.semanticContentAttribute = .forceRightToLeft
		let panel = try #require(host.view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
		let backdrop = try #require(host.view.subviews.compactMap { $0 as? PlayerDrawerBackdropView }.first)
		var completed = 0
		host.animatePresentation(visible: false, duration: 0) {
			#expect(panel.frame.maxX == 0)
			#expect(backdrop.frame == host.view.bounds)
			completed += 1
			host.animatePresentation(visible: true, duration: 0) { completed += 1 }
		}
		#expect(completed == 2)
		#expect(panel.frame.minX == 12)
		#expect(panel.alpha == 1)
	}

	@Test func drawerReversalRetiresExitCompletion() {
		guard UIView.areAnimationsEnabled else { return }
		let host = PlayerLandscapeDrawerController()
		defer { host.detach() }
		host.bind(.subtitles(player: .shared), chrome: .zero, reduced: true, opaque: true, dismiss: {})
		host.view.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
		var calls: [Bool] = []
		host.animatePresentation(visible: false, duration: 1) { calls.append(false) }
		host.animatePresentation(visible: true, duration: 0) { calls.append(true) }
		#expect(calls == [true])
	}

	@Test func subtitleTransitionMovesOnlyPanelAndRespectsReducedMotion() throws {
		let host = PlayerLandscapeDrawerController()
		defer { host.detach() }
		let page = PlayerLandscapeDrawerPage.subtitles(player: .shared)
		host.bind(page, chrome: .zero, reduced: false, opaque: true, dismiss: {})
		host.view.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
		host.view.semanticContentAttribute = .forceLeftToRight
		host.view.layoutIfNeeded()
		let panel = try #require(host.view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
		let backdrop = try #require(host.view.subviews.compactMap { $0 as? PlayerDrawerBackdropView }.first)
		let resting = panel.frame
		#expect(resting.width == 344)
		host.setTransitionProgress(0.5)
		host.view.layoutIfNeeded()
		#expect(panel.frame.minX > resting.minX)
		#expect(panel.alpha == 0.5)
		#expect(backdrop.frame == host.view.bounds)
		#expect(host.view.hitTest(CGPoint(x: 10, y: 100), with: nil) === backdrop)
		host.bind(page, chrome: .zero, reduced: true, opaque: true, dismiss: {})
		host.setTransitionProgress(0.25)
		host.view.layoutIfNeeded()
		#expect(panel.frame == resting)
		#expect(panel.alpha == 0.25)
	}

	@Test func landscapeRebindKeepsCurrentPageAndRejectsRetiredClosures() throws {
		let host = PlayerLandscapeDrawerController()
		defer { host.detach() }
		var closed: [Int] = []
		func bind(_ token: Int) {
			let subtitles = PlayerLandscapeDrawerPage.subtitles(player: .shared, onClose: { closed.append(token) })
			host.bind(subtitles, chrome: .zero, reduced: false, opaque: token == 2,
					  dismiss: { closed.append(-token) })
		}
		bind(1)
		let nav = try #require(host.children.first as? UINavigationController)
		let form = try #require(nav.viewControllers.first as? PlayerSubtitleFormController)
		let stale = try #require(form.onClose)
		bind(2)
		#expect(host.children.first === nav)
		let current = try #require(form.onClose)
		stale()
		current()
		#expect(closed == [2])

		host.bind(.playlist(player: .shared), chrome: .zero, reduced: true, opaque: false,
				  dismiss: { closed.append(3) })
		#expect(nav.parent == nil)
		#expect(host.children.count == 1)
		current()
		let backdrop = try #require(host.view.subviews.compactMap { $0 as? PlayerDrawerBackdropView }.first)
		let retired = try #require(backdrop.onDismiss)
		host.detach()
		bind(4)
		retired()
		backdrop.dismiss()
		#expect(closed == [2, -4])
	}

	@Test func panelHostRetiresOnlyItsCurrentPresentation() async throws {
		let host = PlayerPanelHost()
		let panels = PlayerPanelSelection()
		var updates = 0
		func bind(_ aid: Int, drawer: Bool) async {
			let before = updates
			host.bind(panels, context: .init(aid: aid, drawer: drawer, active: true, danmakuEnabled: true)) {
				updates += 1
			}
			for _ in 0..<100 where updates == before { await Task.yield() }
		}
		panels.present(.sheet(.playlist))
		let first = try #require(panels.current?.id)
		await bind(1, drawer: false)
		await bind(1, drawer: true)
		panels.dismiss(first)
		#expect(panels.sheet == .playlist)
		panels.present(.comments)
		await bind(1, drawer: true)
		await bind(2, drawer: true)
		#expect(!panels.showsComments)
		panels.present(.sheet(.playlist))
		await bind(2, drawer: true)
		host.bind(panels, context: .init(aid: 2, drawer: true, active: false, danmakuEnabled: true)) {}
		await bind(2, drawer: true)
		#expect(panels.current == nil)
		panels.present(.sheet(.subtitles))
		host.bind(panels, context: .init(aid: 2, drawer: false, active: false, danmakuEnabled: true)) {
			Issue.record("Detached host updated settings hold")
		}
		host.detach()
		await Task.yield()
		#expect(panels.sheet == .subtitles)
	}

	@Test func subtitleSheetKeepsIndependentDetentsOnRegularPad() throws {
		let nav = UINavigationController()
		nav.modalPresentationStyle = .formSheet
		PlayerPanelHost.configure(nav, sheet: .subtitles, regular: true)
		let sheet = try #require(nav.sheetPresentationController)
		#expect(sheet.detents.map(\.identifier) == [.medium, .large])
		#expect(sheet.largestUndimmedDetentIdentifier == nil)
		#expect(!sheet.prefersScrollingExpandsWhenScrolledToEdge)
	}

	@Test func nativeDetailSheetsUseWindowWidthAndDeviceCapability() {
		#expect(!PageNavigationSheet.usesRegularSizing(width: .regular, supportsPadForm: false))
		#expect(!PageNavigationSheet.usesRegularSizing(width: .compact, supportsPadForm: true))
		#expect(!PageNavigationSheet.usesRegularSizing(width: .unspecified, supportsPadForm: true))
		#expect(PageNavigationSheet.usesRegularSizing(width: .regular, supportsPadForm: true))
	}

	@Test func nativePanelsKeepDifferentScrollAndHeightPolicies() throws {
		let nav = UINavigationController()
		PlayerPanelHost.configure(nav, sheet: .danmaku, regular: false)
		let sheet = try #require(nav.sheetPresentationController)
		#expect(!nav.isNavigationBarHidden && sheet.detents.count == 2)
		#expect(sheet.detents.last?.identifier == .large)
		#expect(sheet.largestUndimmedDetentIdentifier == nil)
		#expect(!sheet.prefersScrollingExpandsWhenScrolledToEdge)
		let list = UINavigationController()
		PlayerPanelHost.configure(list, sheet: .playlist, regular: false)
		#expect(!list.isNavigationBarHidden)
		#expect(list.sheetPresentationController?.largestUndimmedDetentIdentifier == nil)
		#expect(list.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge == false)
	}

	@Test func landscapeDrawersHideSystemNavigationBarUniformly() throws {
		let host = PlayerLandscapeDrawerController()
		defer { host.detach() }
		let pages: [PlayerLandscapeDrawerPage] = [
			.subtitles(player: .shared),
			.chapters(player: .shared),
			.danmakuList(player: .shared),
			.sponsor(player: .shared),
			.playlist(player: .shared),
		]
		for page in pages {
			host.bind(page, chrome: .zero, reduced: true, opaque: true, dismiss: {})
			let nav = try #require(host.children.first as? UINavigationController)
			#expect(nav.isNavigationBarHidden)
		}
	}

	@Test func portraitDanmakuListPlacesCloseOnLeftAndOptionsOnRight() throws {
		let controller = DanmakuListController(player: .shared, overlay: false)
		defer { controller.detach() }
		controller.loadViewIfNeeded()
		#expect(controller.navigationItem.leftBarButtonItem != nil)
		#expect(controller.navigationItem.rightBarButtonItem?.menu != nil)
		#expect(controller.navigationItem.rightBarButtonItems?.count == 1)
	}

	@Test func landscapeDanmakuListPinsSearchBarInsideHeaderInsteadOfTable() throws {
		let controller = DanmakuListController(player: .shared, overlay: true)
		defer { controller.detach() }
		let header = controller.makeOverlayHeader()
		controller.loadViewIfNeeded()
		#expect(controller.tableView.tableHeaderView == nil)
		#expect(header.arrangedSubviews.contains { $0 is UISearchBar })
	}

	@Test func nativePanelReplacementKeepsNewSelection() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = PlayerPanelHost()
		let first = UUID(), second = UUID()
		var closed: [UUID] = []
		func show(_ sheet: PlayerPanelSelection.Sheet, id: UUID) {
			host.update(.init(id: id, sheet: sheet, player: .shared, danmaku: .inline, accent: .orange)) {
				closed.append($0)
			}
		}
		func waitForPage<T: UIViewController>(_ type: T.Type) async throws -> T {
			let deadline = ContinuousClock.now + .seconds(4)
			while ContinuousClock.now < deadline {
				if let nav = host.presentedViewController as? UINavigationController,
				   !nav.isBeingPresented, !nav.isBeingDismissed, let page = nav.viewControllers.first as? T {
					return page
				}
				try await Task.sleep(for: .milliseconds(10))
			}
			return try #require(host.presentedViewController as? T)
		}
		window.rootViewController = host
		window.isHidden = false
		defer { host.detach(); window.isHidden = true; window.rootViewController = nil }
		show(.playlist, id: first)
		let playlist = try await waitForPage(PlaylistDrawerController.self)
		let oldClose = try #require(playlist.onClose)
		// The system can remove a presenter before the incoming sheet request is processed.
		await withCheckedContinuation { completion in
			host.dismiss(animated: false) { completion.resume() }
		}
		#expect(host.presentedViewController == nil)
		show(.subtitles, id: second)
		let subtitles = try await waitForPage(PlayerSubtitleFormController.self)
		oldClose()
		#expect(closed.isEmpty)
		subtitles.onClose?()
		#expect(closed == [second])
	}

	@Test func shortFlickUsesProjectedTravel() {
		let drag = PlayerDrawerDrag(translation: CGSize(width: 20, height: 0))
		#expect(drag.shouldDismiss(velocity: CGPoint(x: 400, y: 0)))
		#expect(!drag.shouldDismiss(velocity: CGPoint(x: 30, y: 0)))
		#expect(!drag.shouldDismiss(velocity: CGPoint(x: -400, y: 0)))
	}

	@Test func drawerYieldsToScrollingAndEditing() {
		let panel = UIView()
		let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
		list.contentInset.top = 16
		list.contentSize = CGSize(width: 300, height: 800)
		panel.addSubview(list)
		let slider = UISlider()
		list.addSubview(slider)
		let down = CGPoint(x: 0, y: 100)
		let right = CGPoint(x: 100, y: 0)
		func accepts(_ target: UIView, _ velocity: CGPoint) -> Bool {
			PlayerLandscapeDrawerController.canBegin(from: target, in: panel, velocity: velocity)
		}
		list.contentOffset.y = 80
		#expect(!accepts(list, down))
		#expect(accepts(list, right))
		list.contentOffset.y = -16
		#expect(accepts(list, down))
		#expect(!accepts(list, CGPoint(x: 0, y: -100)))
		#expect(!accepts(slider, right))
		list.contentSize.width = 600
		#expect(!accepts(list, right))
	}

	@Test func drawerDragRestingOffsetAndDismissThresholds() {
		let resting = PlayerDrawerDrag()
		#expect(resting.offset == .zero)
		let drag = PlayerDrawerDrag(translation: CGSize(width: -60, height: 44))
		#expect(drag.offset == CGSize(width: 0, height: 44))
		#expect(!drag.shouldDismiss(predicted: CGSize(width: 110, height: -120)))
		#expect(drag.shouldDismiss(predicted: CGSize(width: 111, height: 0)))
		#expect(PlayerDrawerDrag(translation: CGSize(width: 45, height: 0)).shouldDismiss(predicted: .zero))
	}

	@Test func rotationRetiresDrawerOnlyPanelsAndHandsOffSharedSheets() throws {
		let panels = PlayerPanelSelection()
		let scope = PlayerVideoEnhancementScope(
			screenLease: .init(owner: "rotation", generation: 1), receipt: nil, hostIdentity: nil,
			surfaceLease: nil, source: nil, loadGeneration: 1, backend: ObjectIdentifier(UIView.self),
			backendGeneration: 1,
			access: .init(feature: .videoEnhancement, id: UUID(), permit: ExperimentalAccessPermit())
		)
		panels.present(.enhancement(.init(scope: scope)))
		panels.changeDrawerMode(isDrawer: false)
		#expect(panels.current == nil)
		panels.changeDrawerMode(isDrawer: true)
		#expect(panels.current == nil)
		panels.present(.sheet(.subtitles))
		let drawer = try #require(panels.current?.id)
		panels.changeDrawerMode(isDrawer: false)
		panels.dismiss(drawer)
		#expect(panels.sheet == .subtitles)
		let sheet = try #require(panels.current?.id)
		panels.changeDrawerMode(isDrawer: true)
		panels.dismiss(sheet)
		#expect(panels.sheet == .subtitles)
	}

	@Test func switchingPanelsRetiresOnlyThePresentedInstance() throws {
		let panels = PlayerPanelSelection()
		panels.present(.sheet(.danmaku))
		let first = try #require(panels.current?.id)
		panels.present(.sheet(.danmaku))
		#expect(panels.current?.id == first)
		panels.present(.sheet(.subtitles))
		panels.dismiss(first)
		#expect(panels.sheet == .subtitles)
		panels.present(.comments)
		#expect(panels.showsComments && panels.sheet == nil)
		panels.present(.sheet(.playlist))
		#expect(!panels.showsComments && panels.sheet == .playlist)
		panels.present(.sheet(.sponsor))
		let sponsor = try #require(panels.current?.id)
		panels.dismiss(sponsor)
		#expect(panels.current == nil)
		panels.present(.sheet(.sponsor))
		panels.dismiss(sponsor)
		#expect(panels.sheet == .sponsor && panels.current?.id != sponsor)
	}

	@Test func backdropDismissal() {
		let view = PlayerDrawerBackdropView(frame: CGRect(x: 0, y: 0, width: 844, height: 390))
		#expect(view.hitTest(CGPoint(x: 24, y: 195), with: nil) === view)
		#expect(view.gestureRecognizers?.first is UITapGestureRecognizer)

		var calls: [Int] = []
		view.onDismiss = { calls.append(1) }
		view.onDismiss = { calls.append(2) }
		view.dismiss()
		view.onDismiss = nil
		view.dismiss()
		#expect(calls == [2])
	}
}

import Foundation
import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct LiveRoomTestWindow {
	private final class Host: UIViewController {
		private(set) var appeared = false

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			appeared = true
		}
	}

	let window: UIWindow
	private let controller: UIViewController

	init(_ controller: UIViewController) async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		self.controller = controller
		window = UIWindow(windowScene: scene)
		let root = Host()
		window.rootViewController = root
		root.addChild(controller)
		root.view.addSubview(controller.view)
		controller.didMove(toParent: root)
		window.isHidden = false

		// Window attachment precedes UIKit's first completed appearance.
		do {
			let deadline = ContinuousClock.now + .seconds(2)
			while !root.appeared && ContinuousClock.now < deadline {
				try await Task.sleep(for: .milliseconds(10))
			}
			try #require(root.appeared && controller.view.window === window)
		} catch {
			unmount()
			throw error
		}
	}

	func unmount() {
		controller.willMove(toParent: nil)
		controller.view.removeFromSuperview()
		controller.removeFromParent()
		// Let the hidden window release its root instead of starting a second transition.
		window.isHidden = true
	}
}

@MainActor
@Suite("Standard and split live room")
struct LiveRoomStandardControllerTests {
	@Test @MainActor
	func stackedLiveRoomResumesSideChatWhenFlat() {
		let fold = CGRect(x: 0, y: 324, width: 940, height: 26)
		func layout(_ division: CGRect?) -> LiveRoomStandardLayout {
			LiveRoomStandardLayout(size: CGSize(width: 940, height: 670), wide: true,
								   compactPlayerHeight: 300, portrait: false, heights: .init(),
								   hasInfo: true, offline: false, loggedIn: true, focused: false,
								   horizontalDivision: division)
		}
		let stacked = layout(fold)
		#expect(!stacked.wide)
		#expect(stacked.player.maxY == fold.minY)
		#expect(stacked.header.minY == fold.maxY)
		#expect(stacked.panel.minY >= stacked.header.maxY)
		#expect(stacked.inputReserve > 0)
		let flat = layout(nil)
		#expect(flat.wide)
		#expect(flat.panel.minX > flat.player.maxX)
	}

	@Test @MainActor
	func wideAndOfflineModesPreventImmersion() {
		typealias Mode = LiveRoomStageState.Mode
		#expect(Mode.resolve(wide: true, portraitFraming: true, offline: false) == .wide)
		#expect(Mode.resolve(wide: false, portraitFraming: true, offline: true) == .compact)
		#expect(Mode.resolve(wide: false, portraitFraming: true, offline: false) == .immersive)
	}

	@Test @MainActor
	func shortViewportStopsOuterScrollWhileEditing() {
		let state = LiveRoomStageState()
		func layout() -> LiveRoomStageState.OuterLayout {
			state.outerLayout(size: CGSize(width: 390, height: 200), insets: .zero,
							  window: nil, windowHeight: nil, immersive: false, wide: false,
							  portrait: false, hasInfo: true, offline: false,
							  loggedIn: true, transport: true) { _ in 220 }
		}
		let initial = layout()
		#expect(initial.viewportSize == CGSize(width: 390, height: 200))
		#expect(initial.scrolls && initial.stageHeight > 200)
		state.focused = true
		let editing = layout()
		#expect(!editing.scrolls && editing.stageHeight == 200)
		#expect(editing.frame == initial.frame)
	}

	@Test @MainActor
	func compactStageUsesSafeAreaFallbackAndPlayerFrame() {
		let state = LiveRoomStageState()
		let outer = state.outerLayout(
			size: CGSize(width: 390, height: 760),
			insets: UIEdgeInsets(top: 50, left: 0, bottom: 34, right: 0),
			window: nil, windowHeight: nil, immersive: false, wide: false, portrait: false,
			hasInfo: true, offline: false, loggedIn: true, transport: true
		) { _ in 220 }
		#expect(outer.boxHeight == 844)
		#expect(outer.frame == CGRect(x: 0, y: 0, width: 390, height: 220))
	}

	@Test @MainActor
	func inputEligibilityRequiresInfoOnlyOutsideImmersion() {
		let state = LiveRoomStageState()
		for immersive in [false, true] {
			let allowed = LiveRoomStageState.canEdit(active: true, loggedIn: true, offline: false,
													 immersive: immersive, hasInfo: false)
			state.setInputFocus(true, allowed: allowed)
			#expect(state.focused == immersive)
		}
		state.setInputFocus(false, allowed: false)
		#expect(!state.focused)
		#expect(!LiveRoomStageState.canEdit(active: true, loggedIn: true, offline: true,
										   immersive: true, hasInfo: true))
	}

	@Test @MainActor
	func inputEligibilityRecoveryKeepsFocusAndDraft() async {
		let state = LiveRoomStageState()
		let draft = state.draft
		var changes: [Bool] = []
		state.configureInput(allowed: true) { changes.append($0) }
		state.focused = true
		state.keyboardInset = 240
		state.configureInput(allowed: false) { changes.append($0) }
		let stale = state.focusUpdate
		state.configureInput(allowed: true) { changes.append($0) }
		await stale?.value
		#expect(state.focused && state.keyboardInset == 240)
		state.configureInput(allowed: false) { changes.append($0) }
		await state.focusUpdate?.value
		#expect(!state.focused && state.keyboardInset == 0)
		#expect(state.draft === draft && changes == [true, false])
	}

	@MainActor @Observable
	fileprivate final class RouteProbe {
		var active = false
	}

	@Test @MainActor
	func routeObservationRearmsAndDiscardsQueuedChangesAfterExit() async {
		let state = LiveRoomStageState()
		let route = RouteProbe()
		var loads = 0, departures = 0
		state.appear()
		state.observeRoute(admitted: { route.active }, activate: { loads += 1 },
						   depart: { departures += 1 })
		route.active = true
		for _ in 0..<100 where loads == 0 { await Task.yield() }
		#expect(loads == 1)
		route.active = false
		for _ in 0..<100 where departures == 0 { await Task.yield() }
		#expect(departures == 1)

		route.active = true
		state.disappear(foreground: false) { false }
		state.appear()
		let replacement = RouteProbe()
		var reads = 0
		state.observeRoute(admitted: { reads += 1; return replacement.active },
						   activate: { Issue.record("Inactive room loaded") },
						   depart: { Issue.record("Inactive room departed") })
		for _ in 0..<10 { await Task.yield() }
		#expect(reads == 1 && loads == 1 && departures == 1)
		state.disappear(foreground: false) { false }
	}

	@Test @MainActor
	func pageSurvivesSceneResumeScrollAndHostReplacement() async {
		let state = LiveRoomStageState()
		let first = UUID(), second = UUID()
		var entries = 0
		var exits: [Bool] = []
		func enter() {
			entries += 1
			state.appear()
		}
		state.attachPage(first)
		state.updateScene(false, host: first, enter: enter)
		#expect(entries == 0)
		state.updateScene(true, host: first, enter: enter)
		state.focused = true
		state.updateScene(true, host: first, enter: enter)
		#expect(state.focused)
		state.updateScene(false, host: first, enter: enter)
		#expect(!state.focused)
		state.updateScene(true, host: first, enter: enter)
		let pending = state.removePage(first) { exits.append($0) }
		state.attachPage(second)
		state.updateScene(true, host: second, enter: enter)
		await pending.value
		state.updateScene(false, host: first, enter: enter)
		await state.removePage(first) { exits.append($0) }.value
		#expect(entries == 1 && exits.isEmpty)
		await state.removePage(second) { exits.append($0) }.value
		#expect(exits == [true])
	}

	@Test @MainActor
	func backgroundPageRemovalDoesNotEndPlayback() async {
		let state = LiveRoomStageState()
		let host = UUID()
		state.attachPage(host)
		state.updateScene(true, host: host) { state.appear() }
		state.updateScene(false, host: host) { Issue.record("Background entry") }
		var exits = 0
		await state.removePage(host) { foreground in
			exits += 1
			state.disappear(foreground: foreground) {
				Issue.record("Ended background playback")
				return true
			}
		}.value
		#expect(exits == 1)
	}

	@Test @MainActor
	func routeSessionIgnoresLayoutUpdatesAndBackgroundExit() async {
		let state = LiveRoomStageState()
		var departures = 0
		state.appear()
		for _ in 0..<2 {
			state.updateRoute(active: true, activate: { Issue.record("Cancelled load started") },
							  depart: { departures += 1 })
		}
		state.focused = true
		state.keyboardInset = 240
		state.sceneInactive()
		#expect(!state.focused && state.keyboardInset == 0)
		for _ in 0..<2 {
			state.updateRoute(active: false, activate: {}, depart: { departures += 1 })
		}
		#expect(departures == 1)
		state.disappear(foreground: false) { Issue.record("Ended background playback"); return true }
		state.appear()
		var exits = 0
		for _ in 0..<2 {
			state.disappear(foreground: true) { exits += 1; return false }
		}
		#expect(exits == 1)
		await Task.yield()
	}

	@Test @MainActor
	func immersiveScaleRestoresOnceAndNeverOverwritesReplacementOwner() {
		let scale = LiveRoomStageController.ImmersiveScale()
		let lease = PlayerOwnerLease(owner: "live", generation: 1)
		let next = PlayerOwnerLease(owner: "live", generation: 2)
		#expect(scale.enter(lease, mode: .fit) == .fill)
		#expect(scale.enter(lease, mode: .fill) == nil)
		#expect(scale.restore(lease, current: lease) == .fit)
		#expect(scale.restore(lease, current: nil) == nil)
		_ = scale.enter(lease, mode: .stretch)
		#expect(scale.restore(lease, current: next) == nil)
		#expect(scale.restore(lease, current: nil) == nil)
		_ = scale.enter(next, mode: .stretch)
		#expect(scale.restore(next, current: nil) == .stretch)
	}

	private typealias Controller = LiveRoomStandardController

	private func layout(wide: Bool = false, height: CGFloat = 600, portrait: Bool = false,
						hasInfo: Bool = true, offline: Bool = false, loggedIn: Bool = true,
						focused: Bool = false) -> LiveRoomStandardLayout {
		LiveRoomStandardLayout(size: CGSize(width: wide ? 1024 : 390, height: height),
							   wide: wide, compactPlayerHeight: 220, portrait: portrait,
							   heights: .init(header: 104, input: 56), hasInfo: hasInfo,
							   offline: offline, loggedIn: loggedIn, focused: focused)
	}

	@Test @MainActor
	func viewportUsesScrollBoundsNotChatContent() {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 440))
		window.addSubview(scroll)
		let initial = LiveRoomStageState.Viewport.measure(scroll, window: window)
		scroll.contentSize = CGSize(width: 390, height: 1200)
		scroll.contentOffset.y = 250
		#expect(initial.size == CGSize(width: 390, height: 440))
		#expect(initial.windowHeight == window.bounds.height)
		#expect(initial == LiveRoomStageState.Viewport.measure(scroll, window: window))
	}

	@Test @MainActor
	func viewportRejectsRetiredHostInactiveSceneAndInvalidSize() {
		let state = LiveRoomStageState()
		let old = UUID(), current = UUID()
		let compact = LiveRoomStageState.Viewport(size: CGSize(width: 390, height: 440),
												  windowHeight: 510, insets: .zero)
		let wide = LiveRoomStageState.Viewport(size: CGSize(width: 1024, height: 720),
											   windowHeight: 768, insets: .zero)
		state.attachPage(old)
		state.updateScene(true, host: old) { state.appear() }
		state.publishViewport(compact, host: old)
		state.attachPage(current)
		state.updateScene(false, host: current) {}
		state.publishViewport(wide, host: current)
		#expect(state.viewport == compact)
		state.updateScene(true, host: current) {}
		state.publishViewport(wide, host: current)
		state.publishViewport(compact, host: old)
		state.publishViewport(.init(size: .zero, windowHeight: 768, insets: .zero), host: current)
		#expect(state.viewport == wide)
	}

	@Test func lockedViewportRestoresLatestTargetOnceOnActivation() async {
		let stage = LiveRoomStageController()
		var resets = 0
		stage.setScrollSceneActive(true)
		stage.updateScrolling(enabled: true) {}
		stage.updateScrolling(enabled: false) { Issue.record("Stale target") }
		let pending = stage.returnToTop
		stage.setScrollSceneActive(false)
		stage.updateScrolling(enabled: false) { resets += 1 }
		await pending?.value
		#expect(resets == 0 && stage.returnToTop == nil)
		stage.setScrollSceneActive(true)
		await stage.returnToTop?.value
		stage.setScrollSceneActive(true)
		#expect(resets == 1 && stage.returnToTop == nil)
	}

	@Test func outerScrollResetsOnceAndCancelsStaleTargets() async {
		let stage = LiveRoomStageController()
		stage.setScrollSceneActive(true)
		var resets = 0
		func update(_ enabled: Bool) {
			stage.updateScrolling(enabled: enabled) { resets += 1 }
		}
		update(false)
		#expect(stage.returnToTop == nil)
		update(true)
		update(false)
		update(false)
		await stage.returnToTop?.value
		#expect(resets == 1)
		update(true)
		update(false)
		let unlocked = stage.returnToTop
		update(true)
		await unlocked?.value
		update(false)
		let detached = stage.returnToTop
		stage.detachPage()
		await detached?.value
		#expect(resets == 1)
	}

	@Test func compactKeyboardClampsChatWithoutMovingSplitPanel() {
		let compact = layout(focused: true)
		let split = layout(wide: true, focused: true)
		let panel = LiveRoomStandardController.visiblePanel(compact, keyboardTop: 440, editing: true)
		#expect(panel.minY == compact.header.maxY && panel.maxY == 440)
		#expect(LiveRoomStandardController.visiblePanel(compact, keyboardTop: 200, editing: true).height == 0)
		#expect(LiveRoomStandardController.visiblePanel(compact, keyboardTop: 440, editing: false) == compact.panel)
		#expect(LiveRoomStandardController.visiblePanel(split, keyboardTop: 440, editing: true) == split.panel)
	}

	@Test func compactUsesRemainingViewportOnceAndScrollsOnlyWhenNecessary() {
		let fit = layout(height: 468)
		#expect(!fit.needsOuterScroll && fit.contentHeight == 468)
		#expect(fit.header.minY == fit.player.maxY && fit.panel.minY == fit.header.maxY)
		#expect(fit.panel.height - fit.inputReserve == 88)
		let short = layout(height: 440)
		#expect(short.needsOuterScroll && short.contentHeight == 468)
		let editing = layout(height: 440, focused: true)
		#expect(!editing.needsOuterScroll && editing.contentHeight == 440)
		#expect(editing.panel.height - editing.inputReserve == 60)
		let guest = layout(height: 440, loggedIn: false)
		#expect(!guest.needsOuterScroll && guest.inputReserve == 0)
		let loading = layout(height: 440, hasInfo: false)
		#expect(loading.header.height == 0 && loading.inputReserve == 0 && loading.panel.height == 220)
	}

	@Test func splitCentersVideoAndReservesOnlyVisibleRows() {
		let live = layout(wide: true, portrait: true)
		#expect(abs(live.player.midX - live.header.midX) < 0.001)
		#expect(abs(live.player.width / live.player.height - 9.0 / 16) < 0.001)
		#expect(abs(live.header.maxY - live.panel.maxY) < 0.001)
		#expect(live.header.minY == live.player.maxY + AppSpacing.l)
		#expect(abs(live.panel.minX - live.header.maxX - DetailStageLayout.columnGap) < 0.001)
		#expect(live.inputReserve == 56 + AppSpacing.m)
		let editing = layout(wide: true, portrait: true, focused: true)
		#expect(editing.player == live.player && editing.panel == live.panel)
		let offline = layout(wide: true, portrait: true, offline: true)
		#expect(abs(offline.player.width / offline.player.height - 16.0 / 9) < 0.001)
		#expect(offline.inputReserve == 0)
		let loading = layout(wide: true, height: 50, portrait: true, hasInfo: false)
		#expect(loading.header.height == 0 && loading.player.height > 0)
		#expect(layout(wide: true, height: 50).player.size == .zero)
	}

	private func room() throws -> LiveRoomInfo {
		let data = try JSONSerialization.data(withJSONObject: [
			"room_id": 7, "uid": 42, "title": "Live", "online": 123,
			"parent_area_name": "Games", "area_name": "Strategy",
		])
		return try JSONDecoder().decode(LiveRoomInfo.self, from: data)
	}

	private func bind(_ controller: Controller, model: LiveRoomViewModel, draft: LiveDanmakuDraftModel,
					  session: UUID, wide: Bool = false, loggedIn: Bool = true, offline: Bool = false,
					  event: @escaping (String) -> Void = { _ in }) {
		let stage = layout(wide: wide, hasInfo: model.roomInfo != nil, offline: offline, loggedIn: loggedIn)
		let config = Controller.Configuration(
			roomID: 7, session: session, layout: stage, availability: offline ? .offline : .live,
			active: true, focused: false, dark: true, accent: .systemPink, scale: 3,
			reduceTransparency: true, fill: .darkGray, border: .white
		)
		controller.view.frame = CGRect(x: 0, y: 0, width: wide ? 1024 : 390, height: 600)
		controller.bind(config, model: model, draft: draft, actions: .init(
			profile: { event("profile:\($0)") }, focus: { event("focus:\($0)") },
			submit: { event("submit") }, measured: { _ in event("measured") }
		))
		controller.view.layoutIfNeeded()
	}

	@Test func firstCompactLayoutUsesMeasuredHeaderAndInput() throws {
		let controller = Controller()
		let model = LiveRoomViewModel()
		model.roomInfo = try room()
		defer { controller.unbind() }
		bind(controller, model: model, draft: LiveDanmakuDraftModel(), session: UUID())
		let header = controller.header
		let height = header.sizeThatFits(CGSize(width: header.bounds.width, height: .greatestFiniteMagnitude)).height
		#expect(abs(header.frame.height - height) < 0.5)
		#expect(abs(controller.panel.frame.minY - header.frame.maxY) < 0.5)
		let reserve = LivePortraitOverlayMetrics.reservedInput(inputHeight: controller.input.intrinsicContentSize.height)
		#expect(abs(controller.chat.view.frame.height + reserve - controller.panel.bounds.height) < 0.5)
	}

	@Test func stageSwitchRetiresOldInputWithoutLosingDraftOrBlockingPlayer() async throws {
		let stage = LiveRoomStageController(), state = LiveRoomStageState()
		let fixture = try await LiveRoomTestWindow(stage)
		defer {
			stage.unbind()
			fixture.unmount()
		}
		stage.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
		let model = LiveRoomViewModel(), session = UUID()
		model.roomInfo = try room()
		let standard = stage.showStandard(state: state)
		bind(standard, model: model, draft: state.draft, session: session)
		#expect(stage.showStandard(state: state) === standard)
		#expect(stage.view.hitTest(CGPoint(x: 195, y: 110), with: nil) == nil)
		#expect(stage.view.hitTest(CGPoint(x: 195, y: 575), with: nil) != nil)
		let outgoing = standard.input.field
		outgoing.text = "draft"
		outgoing.sendActions(for: .editingChanged)
		state.focused = true
		let pending = try #require(standard.measurementTask)
		let portrait = stage.showPortrait(state: state)
		#expect(pending.isCancelled && standard.parent == nil && standard.view.superview == nil)
		#expect(stage.children.count == 1 && portrait.parent === stage)
		#expect(stage.showPortrait(state: state) === portrait)
		outgoing.text = "stale"
		outgoing.sendActions(for: .editingChanged)
		#expect(state.focused && state.draft.text == "draft")
		portrait.input.configure(style: .immersive, draft: state.draft, focused: state.focused,
								 reduceTransparency: true, onFocus: { _ in }, onSubmit: {})
		#expect(portrait.input.field.text == "draft")
		portrait.input.field.text = "updated"
		portrait.input.field.sendActions(for: .editingChanged)
		let next = stage.showStandard(state: state)
		bind(next, model: model, draft: state.draft, session: session)
		#expect(portrait.parent == nil && next.input.field.text == "updated")
		stage.unbind()
		#expect(stage.children.isEmpty && stage.standard == nil && stage.portrait == nil)
	}

	@Test func accountResetSeparatesDraftAndCancelsPendingSend() throws {
		let state = LiveRoomStageState()
		state.focused = true
		state.keyboardInset = 310
		let old = state.draft
		old.text = "sample"
		old.send { _ in Issue.record("Cancelled draft should not be delivered") }
		let pending = try #require(old.sendTask)
		state.resetAccount()
		#expect(pending.isCancelled && !old.isSending)
		#expect(!state.focused && state.keyboardInset == 0)
		#expect(state.draft !== old && state.draft.text.isEmpty)
	}

	@Test func rotatingReusesChatAndFieldAndRetiresHiddenControls() async throws {
		let controller = Controller(), model = LiveRoomViewModel(), draft = LiveDanmakuDraftModel()
		let session = UUID()
		let fixture = try await LiveRoomTestWindow(controller)
		defer {
			controller.unbind()
			fixture.unmount()
		}
		model.isLoading = true
		bind(controller, model: model, draft: draft, session: session)
		#expect(controller.spinner.isAnimating && controller.header.isHidden && controller.input.isHidden)
		model.roomInfo = try room()
		draft.text = "draft"
		var events: [String] = []
		bind(controller, model: model, draft: draft, session: session, event: { events.append("old:" + $0) })
		let table = try #require(controller.chat.children.first as? LiveChatTableViewController)
		let field = controller.input.field
		#expect(!controller.spinner.isAnimating && controller.chat.parent === controller)
		#expect(controller.panel.layer.cornerRadius == 0 && controller.header.divider.isHidden)
		#expect(controller.input.frame.maxY == 600)
		bind(controller, model: model, draft: draft, session: session, wide: true, event: { events.append($0) })
		#expect(controller.chat.children.first === table && controller.input.field === field)
		#expect(controller.panel.layer.cornerRadius == DetailStageLayout.panelCornerRadius)
		#expect(controller.header.divider.isHidden && field.text == "draft")
		#expect(abs(controller.input.frame.maxX - controller.panel.frame.maxX) < 1)
		#expect(abs(controller.input.frame.maxY - (controller.panel.frame.maxY - AppSpacing.xs)) < 1)
		controller.header.host.sendActions(for: .touchUpInside)
		controller.input.sendButton.sendActions(for: .touchUpInside)
		bind(controller, model: model, draft: draft, session: session, loggedIn: false, event: { events.append($0) })
		#expect(controller.input.isHidden && !controller.chat.view.isHidden)
		#expect(controller.chat.view.frame.height == controller.panel.bounds.height)
		controller.input.sendButton.sendActions(for: .touchUpInside)
		bind(controller, model: model, draft: draft, session: session, offline: true, event: { events.append($0) })
		#expect(controller.chat.view.isHidden && controller.input.isHidden && !controller.header.isHidden)
		#expect(events == ["profile:42", "submit"])
	}

	@Test func wideStageReservesHeaderHeightBeforeRoomInfoLoadsAndCachesRoomGeometry() {
		let size = CGSize(width: 1180, height: 820)
		let beforeInfo = LiveRoomWideStageLayout.metrics(
			in: size,
			hasRoomInfo: false,
			standardHeaderHeight: 56,
			streamIsPortraitContent: false,
			isRoomOffline: false
		)
		let afterInfo = LiveRoomWideStageLayout.metrics(
			in: size,
			hasRoomInfo: true,
			standardHeaderHeight: 96,
			streamIsPortraitContent: false,
			isRoomOffline: false
		)
		#expect(abs(beforeInfo.playerSize.width - afterInfo.playerSize.width) < 1)
		#expect(abs(beforeInfo.playerSize.height - afterInfo.playerSize.height) < 1)

		let cache = LiveRoomGeometryCache.shared
		cache.clear()
		defer { cache.clear() }
		cache.record(roomID: 990011, isPortrait: true, aspectRatio: 9.0 / 16.0)
		let model = LiveRoomViewModel()
		model.seedCachedGeometry(roomID: 990011)
		#expect(model.isPortraitHint == true)
		#expect(model.hasResolvedInitialOrientation == true)
		#expect(abs((model.cachedAspectRatio ?? 0) - (9.0 / 16.0)) < 0.01)
	}

	@Test func replacingSessionCancelsOldMeasurementsAndUnbindDisconnectsActions() async throws {
		let controller = Controller(), model = LiveRoomViewModel(), draft = LiveDanmakuDraftModel()
		let fixture = try await LiveRoomTestWindow(controller)
		defer {
			controller.unbind()
			fixture.unmount()
		}
		model.roomInfo = try room()
		draft.text = "draft"
		var events: [String] = []
		bind(controller, model: model, draft: draft, session: UUID(), event: { events.append("old:" + $0) })
		let first = try #require(controller.measurementTask)
		bind(controller, model: model, draft: draft, session: UUID(), event: { events.append($0) })
		let next = try #require(controller.measurementTask)
		#expect(first.isCancelled)
		await first.value
		await next.value
		#expect(events == ["measured"])
		let newModel = LiveRoomViewModel(), newDraft = LiveDanmakuDraftModel()
		bind(controller, model: newModel, draft: newDraft, session: UUID(), event: { events.append($0) })
		let last = try #require(controller.measurementTask)
		controller.unbind()
		controller.header.host.sendActions(for: .touchUpInside)
		controller.input.sendButton.sendActions(for: .touchUpInside)
		controller.input.field.text = "stale"
		controller.input.field.sendActions(for: .editingChanged)
		await last.value
		#expect(last.isCancelled && events == ["measured"])
		#expect(newDraft.text.isEmpty && draft.text == "draft")
		#expect(!controller.view.isUserInteractionEnabled)
	}
}

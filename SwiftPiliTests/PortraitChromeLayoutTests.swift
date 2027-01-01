import Testing
import SwiftUI
import UIKit
@testable import SwiftPili

@MainActor
struct PortraitChromeLayoutTests {
	@Test func portraitWindowChangeRetiresPlaylistAndPendingActions() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.attachHost(UUID())
		sheets.present(.playlist)
		let oldClose = sheets.closeAction(for: .playlist)
		let oldAdmission = sheets.admission(for: .playlist)
		let revision = sheets.revision
		sheets.replaceWindowHost(UUID())
		#expect(sheets.active == nil)
		#expect(!oldAdmission())
		#expect(!sheets.present(.favorite, ifUnchangedSince: revision))
		#expect(sheets.present(.playlist))
		oldClose()
		#expect(sheets.active == .playlist)
	}

	@Test func portraitPreviewUsesScrubAnimationOnlyForVisibilityChanges() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive })
		let window = UIWindow(windowScene: scene)
		let root = UIViewController()
		window.rootViewController = root
		defer { window.isHidden = true }
		let bar = PortraitHairlineSeekBar(frame: CGRect(x: 0, y: 136, width: 320, height: 24))
		root.view.addSubview(bar)
		window.isHidden = false
		var progress = 0.25
		let sampling = PortraitHairlineSeekBar.Sampling(
			generation: 1, live: nil, retain: false, allowed: false,
			interval: { _ in nil }, position: { _ in (progress, 1) }
		)
		var config = CompactSeekBar.Configuration(style: .portrait)
		bar.update(config, sampling: sampling, scrubAnimation: nil)
		window.layoutIfNeeded()
		let layer = bar.preview.layer
		func waitForOpacity(_ range: ClosedRange<Float>) async throws {
			let deadline = CACurrentMediaTime() + 2
			while CACurrentMediaTime() < deadline {
				if let opacity = layer.presentation()?.opacity, range.contains(opacity) { return }
				try await Task.sleep(for: .milliseconds(16))
			}
			Issue.record("Preview did not reach opacity \(range)")
		}
		try await waitForOpacity(0...0)
		config.scrubbing = true
		bar.update(config, sampling: sampling, scrubAnimation: .linear(duration: 0.8))
		bar.layoutIfNeeded()
		try await waitForOpacity(0.15...0.75)
		progress = 0.75
		bar.update(config, sampling: sampling, scrubAnimation: .linear(duration: 5))
		#expect(bar.track.accessibilityValue == "75%")
		try await waitForOpacity(1...1)
		config.scrubbing = false
		bar.update(config, sampling: sampling, scrubAnimation: nil)
		#expect(bar.preview.alpha == 0)
		try await waitForOpacity(0...0)
	}

	@Test func portraitSeekRejectsDelayedCancellation() throws {
		let session = PortraitSeekSession()
		let display = PlayerGestureDisplay()
		let source = PlayerBarScrub.Source(owner: "portrait", generation: 1, load: 1,
										  backend: ObjectIdentifier(display), runtime: 1)
		_ = session.update(0.25, source: source, duration: 100, display: display)
		let first = try #require(session.scrub.interactionID)
		#expect(session.cancel(first, display: display))
		_ = session.update(0.75, source: source, duration: 100, display: display)
		#expect(!session.cancel(first, display: display))
		#expect(display.isSeeking && display.seekValue == 75)
		var target: TimeInterval?
		let ended = session.finish(source, current: source, display: display) { target = $0 }
		#expect(ended && target == 75)
		#expect(session.scrub.active == nil)
	}

	@Test func portraitSeekRejectsCommitAfterSourceChange() {
		let session = PortraitSeekSession()
		let display = PlayerGestureDisplay()
		let source = PlayerBarScrub.Source(owner: "portrait", generation: 1, load: 1,
										  backend: ObjectIdentifier(display), runtime: 1)
		_ = session.update(0.5, source: source, duration: 100, display: display)
		let ended = session.finish(source, current: nil, display: display) { _ in
			Issue.record("Committed a seek after losing the source")
		}
		#expect(ended && !display.isSeeking)
		#expect(session.scrub.interactionID == nil)
	}

	@Test func portraitReplacementKeepsDraftAndRejectsOldBinding() {
		let sheets = PortraitChromeSheetCoordinator()
		let first = UUID(), next = UUID()
		let state = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil, hasQueue: true)
		sheets.attachHost(first)
		#expect(!sheets.needsUpdate(state, host: first))
		sheets.draft = "keep"
		sheets.present(.playlist)
		let binding = sheets.binding(.playlist)
		sheets.attachHost(next)
		#expect(!sheets.needsUpdate(state, host: next))
		binding.wrappedValue = false
		#expect(sheets.active == .playlist)
		#expect(sheets.draft == "keep")
		sheets.closeAction(for: .playlist)()
		binding.wrappedValue = true
		#expect(sheets.active == nil)
	}

	@Test func portraitReplacementAppliesPendingAccountChangeOnce() {
		let sheets = PortraitChromeSheetCoordinator()
		let first = UUID(), next = UUID()
		var state = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil, hasQueue: false, session: UUID())
		sheets.attachHost(first)
		#expect(!sheets.needsUpdate(state, host: first))
		sheets.draft = "old account"
		sheets.present(.favorite)
		state.session = UUID()
		#expect(sheets.needsUpdate(state, host: first))
		sheets.attachHost(next)
		_ = sheets.applySnapshot(state, host: first) { _, _ in Issue.record("Stale presenter") }
		#expect(sheets.needsUpdate(state, host: next))
		var cleared = false
		_ = sheets.applySnapshot(state, host: next) { video, login in cleared = login && !video }
		#expect(cleared)
		#expect(sheets.draft.isEmpty)
		#expect(sheets.active == nil)
		#expect(!sheets.needsUpdate(state, host: next))
	}

	@Test func portraitPanelRejectsPreviousHostCallbacks() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.attachHost(UUID())
		sheets.present(.favorite)
		let oldClose = sheets.closeAction(for: .favorite)
		let oldAdmission = sheets.admission(for: .favorite)
		#expect(oldAdmission())

		sheets.attachHost(UUID())
		#expect(!oldAdmission())
		oldClose()
		#expect(sheets.active == .favorite)
		#expect(sheets.admission(for: .favorite)())
		sheets.closeAction(for: .favorite)()
		#expect(sheets.active == nil)
	}

	@Test func portraitAccountSwitchInvalidatesInputAndPanel() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.draft = "previous account"
		sheets.present(.favorite)
		let old = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil, hasQueue: false, session: UUID())
		var next = old
		next.session = UUID()
		var accountChanged = false
		sheets.applyChange(from: old, to: next) { video, login in accountChanged = login && !video }
		#expect(accountChanged)
		#expect(sheets.draft.isEmpty)
		#expect(sheets.active == nil)
	}

	@Test func portraitAidChangeClearsDraftAndKeepsPlaylist() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.draft = "previous video"
		sheets.present(.playlist)
		let old = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil, hasQueue: true)
		let next = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 2, generation: 1, loggedIn: true, title: nil, hasQueue: true)
		var videoChanged = false
		sheets.applyChange(from: old, to: next) { video, login in videoChanged = video && !login }
		#expect(videoChanged)
		#expect(sheets.draft.isEmpty)
		#expect(sheets.active == .playlist)
	}

	@Test func portraitInputRespondsOnlyToExitAndDisable() {
		let active = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil,
			hasQueue: false, immersive: true, enabled: true)
		var off = active
		off.enabled = false
		#expect(off.disabledDanmaku(since: active))
		#expect(!off.exitedImmersion(since: active))
		#expect(!active.disabledDanmaku(since: off))
		var exited = off
		exited.immersive = false
		#expect(exited.exitedImmersion(since: off))
		#expect(!exited.disabledDanmaku(since: off))
		#expect(!off.exitedImmersion(since: exited))
	}

	@Test func portraitInputResetClearsDraftAndNotice() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.draft = "draft"
		sheets.notice = DanmakuNotice(text: "notice")
		sheets.resetInput()
		#expect(sheets.draft.isEmpty)
		#expect(sheets.notice == nil)
		#expect(!sheets.sendGate.isSending)
	}

	@Test func portraitTitleAndQueueChangesPreserveVideoScope() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.present(.playlist)
		sheets.isTitleExpanded = true
		let revision = sheets.revision
		let old = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: "A", hasQueue: true)
		sheets.applyChange(from: old, to: .init(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: "B", hasQueue: false)
		) { _, _ in Issue.record("Unexpected input reset") }
		#expect(!sheets.isTitleExpanded)
		#expect(sheets.active == nil)
		#expect(sheets.revision == revision)
	}

	@Test func portraitLoginChangeResetsSheetAndInput() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.present(.share)
		let old = PortraitChromeSheetCoordinator.Snapshot(
			owner: nil, aid: 1, generation: 1, loggedIn: true, title: nil, hasQueue: false)
		var cleared = false
		sheets.applyChange(from: old, to: .init(
			owner: nil, aid: 1, generation: 1, loggedIn: false, title: nil, hasQueue: false)
		) { generation, login in cleared = login && !generation }
		#expect(cleared)
		#expect(sheets.active == nil)
	}

	@Test func portraitVideoResetCollapsesTitleAndKeepsPlaylist() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.isTitleExpanded = true
		sheets.present(.playlist)
		let id = sheets.presentationID
		sheets.resetVideoScope()
		#expect(!sheets.isTitleExpanded)
		#expect(sheets.active == .playlist)
		#expect(sheets.presentationID == id)
	}

	@Test func portraitShareRechecksAdmission() async throws {
		let sheets = PortraitChromeSheetCoordinator()
		@MainActor final class Admission { var allowed = true }
		let admission = Admission()
		let task = sheets.recordShare(admit: { admission.allowed }) {
			Issue.record("Recorded a stale share")
		}
		admission.allowed = false
		let pending = try #require(task)
		await pending.value
	}

	@Test func portraitRequestsRespectAdmissionAndTripleExclusion() async throws {
		let sheets = PortraitChromeSheetCoordinator()
		let denied = sheets.run(.coin, admit: { false }) { Issue.record("Denied coin request ran") }
		#expect(denied == nil)
		let task = sheets.run(.triple, admit: { true }) {}
		let triple = try #require(task)
		#expect(!sheets.canStart(.like) && !sheets.canStart(.coin))
		#expect(!sheets.canStart(.favorite) && !sheets.canStart(.triple))
		#expect(sheets.canStart(.follow))
		await triple.value
		#expect(sheets.canStart(.favorite))
	}

	@Test func oldRequestCannotReleaseReplacementAfterVideoReset() async throws {
		let sheets = PortraitChromeSheetCoordinator()
		var replacement: Task<Void, Never>?
		var replacementRan = false
		let first = sheets.run(.favorite, admit: { true }) {
			sheets.resetVideoScope()
			replacement = sheets.run(.favorite, admit: { true }) {
				replacementRan = true
				#expect(!sheets.canStart(.favorite))
			}
		}
		let original = try #require(first)
		await original.value
		let next = try #require(replacement)
		await next.value
		#expect(replacementRan)
		#expect(sheets.canStart(.favorite))
	}

	@Test func coinAlertPreservesChoicesAndCancel() {
		let single = PortraitChromeSheetCoordinator.coinAlert(canGiveTwo: false) { _ in Issue.record("Unexpected selection") }
		#expect(single.actions.compactMap(\.title) == [String(localized: "Give 1 Coin"), String(localized: "Cancel")])
		#expect(single.actions.last?.style == .cancel)
		let alert = PortraitChromeSheetCoordinator.coinAlert { _ in Issue.record("Unexpected selection") }
		#expect(alert.preferredStyle == .actionSheet)
		#expect(alert.title == String(localized: "Coin this video"))
		#expect(alert.actions.compactMap { $0.title } == [
			String(localized: "Give 1 Coin"), String(localized: "Give 2 Coins"), String(localized: "Cancel")
		])
		#expect(alert.actions.map { $0.style } == [.default, .default, .cancel])
	}

	@Test func nativeActionCallbacksExpireOnReopenResetAndTeardown() {
		for route in [PortraitChromeSheetCoordinator.Route.coin, .favorite, .share] {
			let sheets = PortraitChromeSheetCoordinator()
			sheets.present(route)
			let original = sheets.admission(for: route)
			let close = sheets.closeAction(for: route)
			#expect(original())
			close()
			sheets.present(route)
			close()
			#expect(!original())
			let replacement = sheets.admission(for: route)
			#expect(replacement())
			sheets.resetVideoScope()
			#expect(!replacement())
			sheets.present(route)
			let pending = sheets.admission(for: route)
			sheets.invalidatePendingRequests()
			#expect(!pending())
		}
	}

	@Test func nativeCloseTracksPresentationRatherThanVideoRevision() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.present(.details)
		let stale = sheets.closeAction(for: .details)
		sheets.resetVideoScope()
		sheets.present(.details)
		stale()
		#expect(sheets.active == .details)
		sheets.resetVideoScope()
		sheets.present(.playlist)
		let close = sheets.closeAction(for: .playlist)
		sheets.resetVideoScope()
		close()
		#expect(sheets.active == nil)
		sheets.present(.playlist)
		close()
		#expect(sheets.active == .playlist)
	}

	@Test func staleDismissCannotCloseReopenedPlaylist() {
		let sheets = PortraitChromeSheetCoordinator()
		sheets.present(.playlist)
		let old = sheets.binding(.playlist)
		old.wrappedValue = false
		#expect(sheets.active == nil)
		sheets.present(.playlist)
		let current = sheets.binding(.playlist)
		sheets.resetVideoScope()
		old.wrappedValue = false
		#expect(sheets.active == .playlist)
		current.wrappedValue = false
		#expect(sheets.active == nil)
	}

	@Test func sheetsAreExclusiveAndPlaylistSurvivesVideoReset() {
		let sheets = PortraitChromeSheetCoordinator()
		let coin = sheets.binding(.coin)
		coin.wrappedValue = true
		#expect(!sheets.present(.share))
		sheets.resetVideoScope()
		#expect(!coin.wrappedValue)
		sheets.present(.playlist)
		coin.wrappedValue = false
		sheets.resetVideoScope()
		#expect(sheets.active == .playlist)
		sheets.dismiss(.playlist)
		#expect(sheets.active == nil)
	}

	@Test func lateFavoriteCannotReopenAfterPresentationResetOrTeardown() {
		let sheets = PortraitChromeSheetCoordinator()
		let beforeDetails = sheets.revision
		sheets.present(.details)
		sheets.dismiss(.details)
		#expect(!sheets.present(.favorite, ifUnchangedSince: beforeDetails))
		let beforeReset = sheets.revision
		sheets.resetVideoScope()
		#expect(!sheets.present(.favorite, ifUnchangedSince: beforeReset))
		let beforeRemoval = sheets.revision
		sheets.invalidatePendingRequests()
		#expect(!sheets.present(.favorite, ifUnchangedSince: beforeRemoval))
		#expect(sheets.present(.favorite, ifUnchangedSince: sheets.revision))
	}

	private typealias Content = PortraitChromeLayoutView.Content

	private func content() -> Content {
		var data = Content(insets: .init(top: 54, bottom: 34, horizontal: 16), mode: .standard, seekable: true)
		data.leading = [.init(id: "back", label: "Back", symbol: "chevron.backward", style: .portraitBack,
							  canCollapse: false, action: .tap {})]
		data.metadata = .init(owner: "Author", title: String(repeating: "Title ", count: 60), onTitle: {})
		let identity = PortraitActionRailView.Identity(owner: .init(owner: "video", generation: 1),
													   generation: 1, aid: 1, session: UUID())
		data.rail = .init(identity: identity, onLike: {}, onTriple: {}, onShare: {})
		data.dock = .init(online: true, supportsToggle: true, enabled: true, loggedIn: true,
						  draft: "Draft", onCompose: {}, onToggle: {})
		return data
	}

	private func render(_ content: Content, in view: PortraitChromeLayoutView) {
		view.configure(content, reduceMotion: true)
		view.layoutIfNeeded()
	}

	private func child<T: UIView>(_ type: T.Type, in view: UIView) throws -> T {
		try #require(view.subviews.flatMap(\.subviews).compactMap { $0 as? T }.first)
	}

	@Test(arguments: [320, 390])
	func compactTimelineClearsMetadataAndDock(width: Int) throws {
		let frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: width == 320 ? 568 : 844)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		let view = PortraitChromeLayoutView(frame: frame)
		host.view.addSubview(view)
		view.backgroundColor = UIColor(white: 0.32, alpha: 1)
		var data = content()
		if width == 320 { data.insets = .init(top: 20, bottom: 0, horizontal: 16) }
		render(data, in: view)
		let inset = PlayerPortraitChromePolicy.seekBarHorizontalInset
		let height = PlayerPortraitChromePolicy.seekBarHeight
		view.setSeekBar(visible: true, source: nil, animated: false) { bar in
			bar.configure(.init(progress: 0.35, buffered: 0.61, style: .portrait, reduceMotion: true))
		}
		let timeline = try #require(view.subviews.compactMap { $0 as? PortraitHairlineSeekBar }.first)
		timeline.layoutIfNeeded()
		#expect(timeline.frame == CGRect(x: inset, y: frame.height - data.layout.seekBottom - height,
										 width: frame.width - 2 * inset, height: height))
		#expect(view.hitTest(timeline.center, with: nil) === timeline.track)
		view.setComposer(visible: true, animated: false) { _ in }
		#expect(view.hitTest(timeline.center, with: nil) !== timeline.track)
		view.setComposer(visible: false, animated: false) { _ in }
		#expect(view.hitTest(timeline.center, with: nil) === timeline.track)
		let metadata = try child(PortraitMetadataView.self, in: view)
		let avatar = try child(PortraitAvatarImageView.self, in: metadata)
		#expect(avatar.image != nil && avatar.layer.cornerRadius == 14)
		let rail = try child(PortraitActionRailView.self, in: view)
		let dock = try child(PortraitDanmakuDockView.self, in: view)
		#expect(metadata.frame.maxY <= timeline.frame.minY && rail.frame.maxY <= timeline.frame.minY)
		#expect(timeline.frame.maxY <= dock.frame.minY)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).pngData { view.layer.render(in: $0.cgContext) }
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("portrait-preview-\(width).png")
		try image.write(to: url)
		print("Portrait preview: \(url.path)")
	}

	@Test func coinPopoverAnchorsOnlyToMountedVisibleButton() throws {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
		let view = PortraitChromeLayoutView(frame: window.bounds)
		var data = content()
		data.rail?.onCoin = {}
		render(data, in: view)
		#expect(view.visibleCoinButton == nil)

		window.addSubview(view)
		window.isHidden = false
		defer { window.isHidden = true }
		let button = try #require(view.visibleCoinButton)
		#expect(button.accessibilityIdentifier == "player.portrait.coin")
		data.rail = nil
		render(data, in: view)
		#expect(view.visibleCoinButton == nil)
	}

	@Test func seekSlotStaysAlignedWithPagerAndMirrorsRailAndMoreMenu() throws {
		let view = PortraitChromeLayoutView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		view.semanticContentAttribute = .forceLeftToRight
		var data = content()
		render(data, in: view)
		let top = try child(PlayerChromeButtonRow.self, in: view)
		let metadata = try child(PortraitMetadataView.self, in: view)
		let rail = try child(PortraitActionRailView.self, in: view)
		let dock = try child(PortraitDanmakuDockView.self, in: view)
		#expect(top.frame == CGRect(x: 16, y: 60, width: 306, height: 44))
		#expect(dock.frame == CGRect(x: 20, y: 766, width: 350, height: 44))
		#expect(data.layout.seekBottom == 82)
		#expect(metadata.frame.maxY == 730)
		#expect(metadata.frame.maxX == 314 && metadata.frame.minX == 16)
		#expect(rail.frame.minX == 326 && rail.frame.width == 48)
		#expect(abs(rail.frame.maxY - 712) < 0.001)
		#expect(rail.frame.height == rail.sizeThatFits(.zero).height)
		let collapsedHeight = metadata.frame.height
		data.metadata.expanded = true
		view.semanticContentAttribute = .forceRightToLeft
		render(data, in: view)
		#expect(top.frame.minX == 68 && top.frame.maxX == 374)
		#expect(rail.frame.minX == 16 && metadata.frame.minX == 76)
		#expect(metadata.frame.height > collapsedHeight)
		#expect(metadata.frame.maxY == 730)

		data.rail = nil
		data.dock = nil
		data.insets = .zero
		view.frame.size = CGSize(width: 320, height: 568)
		render(data, in: view)
		#expect(dock.isHidden && rail.isHidden)
		#expect(metadata.frame.width == 288 && metadata.frame.minX == 16)
		#expect(metadata.frame.maxY == 524)
		#expect(data.layout.metadataBottom == PlayerPortraitChromePolicy.metadataBottomClearance(
			bottomSafeArea: 0, showsDanmakuDock: false))
		data.seekable = false
		render(data, in: view)
		#expect(metadata.frame.maxY == 548)
	}

	@Test func gapsSeekSlotAndFadedControlsPassTouchesToPlayback() throws {
		let view = PortraitChromeLayoutView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		view.semanticContentAttribute = .forceLeftToRight
		var data = content()
		render(data, in: view)
		let rail = try child(PortraitActionRailView.self, in: view)
		let metadata = try child(PortraitMetadataView.self, in: view)
		let dock = try child(PortraitDanmakuDockView.self, in: view)
		func hit(_ x: CGFloat, _ y: CGFloat) -> String? {
			view.hitTest(CGPoint(x: x, y: y), with: nil)?.accessibilityIdentifier
		}
		let titleY = metadata.frame.minY + 42
		let actionY = rail.frame.maxY - 20
		#expect(hit(38, 82) == "back")
		#expect(hit(32, titleY) == "player.portrait.title")
		#expect(hit(350, actionY) == "player.portrait.share")
		#expect(hit(80, 788) == "player.portrait.sendDanmaku")
		for point in [CGPoint(x: 195, y: 422), CGPoint(x: 352, y: 82), CGPoint(x: 195, y: 750),
					  CGPoint(x: 350, y: rail.frame.minY + 54), CGPoint(x: 320, y: actionY),
					  CGPoint(x: 195, y: 820)] {
			#expect(view.hitTest(point, with: nil) == nil)
		}
		data.composing = true
		render(data, in: view)
		#expect(dock.alpha == 0 && dock.accessibilityElementsHidden)
		#expect(view.hitTest(CGPoint(x: 80, y: 788), with: nil) == nil)
		#expect(metadata.frame.maxY == 730 && hit(350, actionY) == "player.portrait.share")
		data.composing = false
		data.interacting = true
		render(data, in: view)
		for point in [CGPoint(x: 38, y: 82), CGPoint(x: 32, y: titleY), CGPoint(x: 350, y: actionY),
					  CGPoint(x: 80, y: 788)] {
			#expect(view.hitTest(point, with: nil) == nil)
		}
		#expect(abs(metadata.alpha - 0.14) < 0.001 && rail.alpha == metadata.alpha && dock.alpha == metadata.alpha)
		data.mode = .pure
		data.leading = []
		data.trailing = [.init(id: "exit", label: "Exit", symbol: "eye.slash", style: .pureView, action: .tap {})]
		render(data, in: view)
		#expect(hit(352, 82) == "exit")
		#expect(metadata.isHidden && rail.isHidden && dock.isHidden)
	}

	@Test func offlineToggleKeepsDockFloorWithoutBlockingTheMissingComposer() throws {
		let view = PortraitChromeLayoutView(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
		view.semanticContentAttribute = .forceLeftToRight
		var data = content()
		data.insets = .zero
		data.rail = nil
		data.dock = .init(online: false, supportsToggle: true, enabled: false, loggedIn: true,
						  draft: nil, onCompose: {}, onToggle: {})
		render(data, in: view)
		let dock = try child(PortraitDanmakuDockView.self, in: view)
		#expect(dock.frame == CGRect(x: 20, y: 510, width: 280, height: 44))
		#expect(view.hitTest(CGPoint(x: 100, y: 532), with: nil) == nil)
		let toggle = view.hitTest(CGPoint(x: 278, y: 532), with: nil)
		#expect(toggle?.accessibilityIdentifier == "player.portrait.danmakuToggle")
		data.dock = nil
		render(data, in: view)
		#expect(view.hitTest(CGPoint(x: 278, y: 532), with: nil) == nil)
	}

	@Test func topOnlyAndDismantleRetireActionsAndPrivateDraft() throws {
		let view = PortraitChromeLayoutView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		var data = content()
		var calls: [String] = []
		data.rail?.onLike = { calls.append("like") }
		data.metadata.onTitle = { calls.append("title") }
		data.dock = .init(online: true, supportsToggle: true, enabled: true, loggedIn: true, draft: "private",
						  onCompose: { calls.append("compose") }, onToggle: {})
		render(data, in: view)
		let metadata = try child(PortraitMetadataView.self, in: view)
		let rail = try child(PortraitActionRailView.self, in: view)
		let dock = try child(PortraitDanmakuDockView.self, in: view)
		let like = try #require(rail.subviews.compactMap { $0 as? TripleComboPillControl }.first)
		let send = try #require(dock.subviews.first { $0.accessibilityIdentifier == "player.portrait.sendDanmaku" } as? UIButton)
		let title = try #require(metadata.subviews.first { $0.accessibilityIdentifier == "player.portrait.title" } as? UIButton)
		func activate() -> Bool {
			send.sendActions(for: .touchUpInside)
			title.sendActions(for: .touchUpInside)
			return like.accessibilityActivate()
		}
		#expect(activate())
		#expect(send.accessibilityValue == "private")
		data.mode = .topOnly
		render(data, in: view)
		#expect(!activate())
		#expect(send.accessibilityValue == nil && send.configuration == nil)
		let top = try child(PlayerChromeButtonRow.self, in: view)
		#expect(top.isUserInteractionEnabled)
		data.mode = .standard
		data.rail?.onLike = { calls.append("new") }
		render(data, in: view)
		#expect(like.accessibilityActivate())
		view.reset()
		#expect(!activate())
		#expect(calls == ["compose", "title", "like", "new"])
	}
}

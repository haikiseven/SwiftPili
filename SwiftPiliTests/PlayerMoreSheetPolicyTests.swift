import Foundation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@Suite("Player More UIMenu Policy")
struct PlayerMoreSheetPolicyTests {
	@MainActor @Test
	func subtitleFittedSizeTracksContentAndWindowBounds() {
		let available = CGSize(width: 720, height: 640)
		let content = CGSize(width: 465.5, height: 840)
		#expect(PlayerSubtitleFormController.fittedSize(content: content, available: available)
				== CGSize(width: 466, height: 640))
		#expect(PlayerSubtitleFormController.fittedSize(content: CGSize(width: 560, height: 400), available: available)
				== CGSize(width: 560, height: 400))
		#expect(PlayerSubtitleFormController.fittedSize(content: content, available: CGSize(width: 420, height: 600))
				== CGSize(width: 420, height: 600))
	}

	@MainActor @Test
	func equalizerDrawerClosesOnAdmissionLoss() async {
		let form = PlayerSettingsFormController()
		let state = PlayerMorePanelController()
		var closes = 0
		form.observeEqualizer(overlay: true, admitted: { !state.occupied }, onClose: { closes += 1 }) {
			[PlayerFormSection(rows: [])]
		}
		#expect(form.tableView.numberOfSections == 1)
		#expect(state.present(.subtitles(UUID())))
		for _ in 0..<50 where closes == 0 { await Task.yield() }
		#expect(closes == 1)
		form.detach()
	}

	@MainActor @Test
	func equalizerDrawerRejectsStaleAndDetachedClose() {
		let form = PlayerSettingsFormController()
		var closes = 0
		form.observeEqualizer(overlay: true, admitted: { true }, onClose: { closes += 1 }, rows: { [] })
		let stale = form.onClose
		form.observeEqualizer(overlay: true, admitted: { true }, onClose: { closes += 1 }, rows: { [] })
		stale?()
		let current = form.onClose
		form.detach()
		current?()
		#expect(closes == 0)
	}

	@MainActor @Test
	func nativeSessionWaitsForMenuAndDismissesInvalidRequest() {
		let session = PlayerMorePanelController()
		let button = PlayerMoreUIKitButton(triggerStyle: .playerChrome)
		session.anchor = button
		let id = UUID()
		#expect(session.present(.subtitles(id)))
		var shown: [UUID] = []
		var dismissed: [UUID] = []
		func update(_ allowed: Bool) {
			session.reconcile(on: button, current: true, admitted: { _ in allowed },
							  show: { shown.append($0.id) }, dismiss: { dismissed.append($0) },
							  reset: { Issue.record("Unexpected reset") })
		}
		session.isMenuPresented = true
		update(true)
		#expect(shown.isEmpty)
		session.isMenuPresented = false
		update(true)
		#expect(shown == [id])
		update(false)
		#expect(dismissed == [id])
		#expect(session.subtitleID == nil)
		#expect(session.finishNative(id))
		#expect(session.subtitleID == nil)
	}

	@MainActor @Test
	func replacementAnchorUnblocksReservedPanelAndIgnoresOldButton() {
		let session = PlayerMorePanelController()
		let old = PlayerMoreUIKitButton(triggerStyle: .portraitFeather)
		let replacement = PlayerMoreUIKitButton(triggerStyle: .portraitFeather)
		session.anchor = old
		session.isMenuPresented = true
		let id = UUID()
		#expect(session.present(.subtitles(id)))
		session.anchor = replacement
		#expect(!session.isMenuPresented)
		session.detach(old, reset: { Issue.record("Old button reset active session") })
		var shown: [UUID] = []
		for button in [old, replacement] {
			session.reconcile(on: button, current: true, admitted: { _ in true },
							  show: { shown.append($0.id) },
							  dismiss: { _ in Issue.record("Unexpected dismissal") },
							  reset: { Issue.record("Unexpected reset") })
		}
		#expect(shown == [id])
	}

	@MainActor @Test
	func nativeSessionIgnoresStaleDetachAndPreservesExternalHold() {
		let session = PlayerMorePanelController()
		let button = PlayerMoreUIKitButton(triggerStyle: .playerChrome)
		session.anchor = button
		session.isMenuPresented = true
		var releases = 0
		func reset() {
			session.reset(dismiss: { _ in Issue.record("Unexpected panel") }, release: { releases += 1 })
		}
		session.detach(PlayerMoreUIKitButton(triggerStyle: .playerChrome), reset: reset)
		#expect(session.isMenuPresented)
		session.detach(button, reset: reset)
		session.detach(button, reset: reset)
		#expect(releases == 1)
		session.isMenuPresented = true
		session.handedOffToExternalPanel = true
		reset()
		#expect(releases == 1)
	}

	@MainActor @Test
	func nativeEnhancementRejectsOverlapStaleCloseAndRevokedAccess() {
		let panels = PlayerMorePanelController()
		let permit = ExperimentalAccessPermit()
		let scope = PlayerVideoEnhancementScope(
			screenLease: .init(owner: "more", generation: 1), receipt: nil, hostIdentity: nil,
			surfaceLease: nil, source: nil, loadGeneration: 1, backend: ObjectIdentifier(panels),
			backendGeneration: 1, access: .init(feature: .videoEnhancement, id: UUID(), permit: permit)
		)
		let first = PlayerVideoEnhancementPresentation(scope: scope)
		let next = PlayerVideoEnhancementPresentation(scope: scope)
		let subtitles = UUID()
		#expect(panels.present(.subtitles(subtitles)))
		#expect(!panels.reserveEnhancement(first))
		#expect(panels.finishNative(subtitles))
		#expect(panels.reserveEnhancement(first))
		#expect(panels.subtitleID == nil)
		#expect(!panels.present(.subtitles(subtitles)))
		#expect(!panels.reserveEnhancement(next))
		#expect(panels.finishNative(first.id))
		#expect(panels.reserveEnhancement(next))
		#expect(!panels.finishNative(first.id))
		#expect(panels.native?.id == next.id)
		permit.revoke()
		#expect(panels.finishNative(next.id))
		#expect(!panels.reserveEnhancement(first))
		#expect(!panels.occupied)
	}

	@MainActor @Test
	func nativeEqualizerRejectsOverlapStaleCloseAndRevokedAccess() {
		let panels = PlayerMorePanelController()
		let owner = PlayerOwnerLease(owner: "more", generation: 1)
		let identity = PlayerEqualizerPresentationIdentity(
			owner: owner, source: .live(roomID: 1, quality: 80),
			loadGeneration: 1, backend: ObjectIdentifier(panels)
		)
		let permit = ExperimentalAccessPermit()
		let access = ExperimentalAccessReceipt(feature: .equalizer, id: UUID(), permit: permit)
		func request() -> PlayerEqualizerDrawerRequest {
			.init(identity: identity, access: access, screenLease: owner, receipt: nil, hostIdentity: nil)
		}
		let first = request()
		let next = request()
		let subtitles = UUID()
		#expect(panels.present(.subtitles(subtitles)))
		#expect(!panels.reserveEqualizer(first))
		#expect(panels.finishNative(subtitles))
		#expect(panels.reserveEqualizer(first))
		#expect(panels.subtitleID == nil)
		#expect(!panels.present(.subtitles(subtitles)))
		#expect(!panels.reserveEqualizer(next))
		#expect(panels.finishNative(first.id))
		#expect(panels.reserveEqualizer(next))
		#expect(!panels.finishNative(first.id))
		#expect(panels.equalizer == next)
		permit.revoke()
		#expect(panels.finishNative(next.id))
		#expect(!panels.reserveEqualizer(request()))
		#expect(!panels.occupied)
	}

	@MainActor @Test
	func ownedPanelsRejectOverlapAndStaleDismissal() {
		let panels = PlayerMorePanelController()
		let first = UUID()
		let next = UUID()
		#expect(panels.present(.subtitles(first)))
		#expect(!panels.present(.subtitles(next)))
		#expect(panels.subtitleID == nil)
		let form = PlayerMoreFormController()
		panels.form = form
		panels.didPresentSubtitles(first, from: form)
		#expect(panels.subtitleID == first)
		let gif = PlayerMoreGIFCreatorRequest(
			source: .vod(aid: 1, cid: 2, epId: nil, title: "Test"),
			initialTime: 3, totalDuration: 10, initialPreviewImage: nil
		)
		#expect(!panels.present(.gif(gif)))
		#expect(!panels.finishNative(first))
		#expect(panels.finishNative(first, from: form))
		#expect(panels.present(.gif(gif)))
		#expect(panels.subtitleID == nil)
		#expect(!panels.finishNative(first))
		#expect(panels.native?.id == gif.id)
		#expect(!panels.present(.subtitles(next)))
		#expect(panels.finishNative(gif.id))
		#expect(panels.present(.subtitles(next)))
		#expect(!panels.finishNative(gif.id))
		let replacement = PlayerMoreFormController()
		panels.form = replacement
		panels.didPresentSubtitles(first, from: replacement)
		panels.didPresentSubtitles(next, from: form)
		#expect(panels.subtitleID == nil)
		panels.didPresentSubtitles(next, from: replacement)
		#expect(!panels.finishNative(next, from: form))
		#expect(panels.subtitleID == next)
		#expect(panels.finishNative(next, from: replacement))
		#expect(panels.subtitleID == nil)
		#expect(!panels.occupied)
	}

	@MainActor @Test
	func nativeMoreSheetUsesAppAppearanceOrWindowStyle() {
		#expect(PlayerMoreFormController.sheetStyle(.light, windowStyle: .dark) == .light)
		#expect(PlayerMoreFormController.sheetStyle(.dark, windowStyle: .light) == .dark)
		#expect(PlayerMoreFormController.sheetStyle(.system, windowStyle: .light) == .light)
		#expect(PlayerMoreFormController.sheetStyle(.system, windowStyle: .dark) == .dark)
	}

	@MainActor @Test
	func nativeMoreSheetsPreferScrollingAndKeepGIFLarge() throws {
		let compact = PlayerMoreFormController()
		compact.configureSheet(width: .compact, supportsPadForm: true, studio: false)
		let sheet = try #require(compact.sheetPresentationController)
		#expect(!sheet.prefersScrollingExpandsWhenScrolledToEdge)
		#expect(sheet.detents.map(\.identifier) == [.medium, .large])
		#expect(sheet.largestUndimmedDetentIdentifier == nil)
		let regular = PlayerMoreFormController()
		regular.configureSheet(width: .regular, supportsPadForm: true, studio: false)
		#expect(regular.modalPresentationStyle == .formSheet)
		let gif = PlayerMoreFormController()
		let widePhone = PlayerMoreFormController()
		widePhone.configureSheet(width: .regular, supportsPadForm: false, studio: false)
		#expect(widePhone.modalPresentationStyle == .pageSheet)
		let phoneSheet = try #require(widePhone.sheetPresentationController)
		#expect(phoneSheet.detents.map(\.identifier) == [.medium, .large])
		#expect(phoneSheet.largestUndimmedDetentIdentifier == nil)
		gif.configureSheet(width: .regular, supportsPadForm: true, studio: true)
		#expect(gif.modalPresentationStyle == .pageSheet)
		let studio = try #require(gif.sheetPresentationController)
		#expect(studio.detents.map(\.identifier) == [.large])
	}


	@Test @MainActor
	func chromeVisualFixture() throws {
		let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 224))
		canvas.backgroundColor = UIColor(red: 0.21, green: 0.28, blue: 0.32, alpha: 1)
		func button(_ id: String, _ symbol: String, _ title: String? = nil, style: PlayerChromeItem.Style = .tool) -> PlayerChromeItem {
			.init(id: "player.\(id)", label: id, symbol: symbol, title: title, style: style, action: .tap {})
		}
		func row(_ index: Int, _ leading: [PlayerChromeItem], _ trailing: [PlayerChromeItem]) {
			let view = PlayerChromeButtonRow(frame: CGRect(x: 12, y: 6 + index * 56, width: 366, height: 44))
			canvas.addSubview(view)
			view.configure(leading: leading, trailing: trailing, spacing: index == 1 ? 4 : 8)
			view.layoutIfNeeded()
		}
		row(0, [button("pageBack", "chevron.backward", style: .navigation), button("pageHome", "house", style: .navigation)],
			[button("playbackOptions", "chevron.down", "1080P", style: .quality), button("danmaku", DanmakuSymbolIcon.inactiveSymbolName, style: .danmaku), button("cast", "airplayvideo")])
		row(1, [button("previous", "backward.end.fill", style: .episode), button("playPause", "pause.fill", style: .transport),
				button("next", "forward.end.fill", style: .episode), button("rewind", "gobackward.10", style: .transport),
				button("forward", "goforward.10", style: .transport)], [button("fullscreen", "arrow.up.left.and.arrow.down.right", style: .transport)])
		row(2, [button("portrait.back", "chevron.backward", style: .portraitBack)], [button("portrait.collapse", "rectangle.topthird.inset.filled", "Standard View", style: .portraitMode),
			button("portrait.playlist", "list.bullet.rectangle", "5/12", style: .portraitQueue)])
		let dock = PortraitDanmakuDockView(frame: CGRect(x: 12, y: 174, width: 366, height: 44))
		canvas.addSubview(dock)
		dock.configure(online: true, supportsToggle: true, enabled: true, loggedIn: true, draft: nil, onCompose: {}, onToggle: {})
		canvas.layoutIfNeeded()
		let controls = canvas.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }.filter { !$0.isHidden }
		#expect(controls.count == 16)
		#expect(controls.allSatisfy { $0.bounds.width >= 44 && $0.bounds.height >= 44 })
		let quality = try #require(controls.first { $0.accessibilityIdentifier == "player.playbackOptions" })
		#expect(quality.configuration?.imagePlacement == .trailing)
		let back = try #require(controls.first { $0.accessibilityIdentifier == "player.portrait.back" })
		let insets = try #require(back.configuration?.background.backgroundInsets)
		#expect(back.bounds.height - insets.top - insets.bottom == 36)
		#expect(back.bounds.width - insets.leading - insets.trailing == 36)
		let image = UIGraphicsImageRenderer(bounds: canvas.bounds).image { canvas.layer.render(in: $0.cgContext) }
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("player-chrome.png")
		try image.pngData()?.write(to: url)
		print("Chrome render: \(url.path)")
	}

	@Test @MainActor
	func offlineSpeedDisclosureFollowsLayoutDirectionAndCollapsesWithTitle() throws {
		for direction in [UISemanticContentAttribute.forceLeftToRight, .forceRightToLeft] {
			let row = PlayerChromeButtonRow(frame: CGRect(x: 0, y: 0, width: 260, height: 44))
			let item = PlayerChromeItem(id: "speed", label: "Speed", symbol: "speedometer", title: "1.5x",
										style: .playbackMenu, action: .menu { [] })
			row.configure(leading: [], trailing: [item])
			let button = try #require(row.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "speed" })
			button.semanticContentAttribute = direction
			row.layoutIfNeeded()
			let arrow = try #require(button.subviews.compactMap { $0 as? UIImageView }.first { $0 !== button.imageView })
			let title = try #require(button.titleLabel)
			let frame = title.convert(title.bounds, to: button)
			#expect(!arrow.isHidden && !arrow.frame.intersects(frame))
			#expect((arrow.frame.midX < button.bounds.midX) == (direction == .forceRightToLeft))
			row.frame.size.width = 44
			row.layoutIfNeeded()
			#expect(arrow.isHidden && button.configuration?.attributedTitle == nil)
			#expect(button.showsMenuAsPrimaryAction && button.menu != nil)
		}
	}

	@Test @MainActor
	func chromeKeepsMenuIdentityAndRestoresTextAfterNarrowLayout() throws {
		let row = PlayerChromeButtonRow(frame: CGRect(x: 0, y: 0, width: 360, height: 44))
		let quality = PlayerChromeItem(id: "quality", label: "Quality", symbol: "chevron.down", title: "1080P 60FPS",
									   style: .quality, action: .menu { [] })
		let send = PlayerChromeItem(id: "send", label: "Send", symbol: "paperplane", title: "Send danmaku",
									style: .compose, action: .tap {})
		row.configure(leading: [send], trailing: [quality])
		row.layoutIfNeeded()
		let buttons = row.subviews.compactMap { $0 as? UIButton }
		let menu = try #require(buttons.first { $0.accessibilityIdentifier == "quality" })
		let compose = try #require(buttons.first { $0.accessibilityIdentifier == "send" })
		let original = try #require(menu.configuration?.image)
		#expect(compose.configuration?.image == nil)
		row.frame.size.width = 96
		row.layoutIfNeeded()
		#expect(menu.configuration?.attributedTitle == nil)
		#expect(menu.configuration?.image != nil && menu.configuration?.image != original)
		#expect(compose.configuration?.image != nil)
		#expect(!compose.frame.intersects(menu.frame))
		row.frame.size.width = 360
		row.layoutIfNeeded()
		#expect(menu.configuration?.image == original)
		#expect(menu.configuration?.attributedTitle != nil)
		#expect(compose.configuration?.image == nil)
	}

	@Test @MainActor
	func drawerNavigationUsesCurrentCloseActionUntilDetached() throws {
		for overlay in [true, false] {
			let root = PlayerSettingsFormController()
			root.installNavigation(title: "Settings", showsCancel: !overlay)
			let navigation = PlayerDrawerNavigation.make(root: root, overlay: overlay)
			#expect(navigation.topViewController === root)
			#expect((root.navigationItem.leftBarButtonItem == nil) == overlay)
			#expect((root.navigationItem.rightBarButtonItem != nil) == overlay)
			if overlay {
				#expect(navigation.overrideUserInterfaceStyle == .dark)
				#expect(navigation.view.backgroundColor == .clear)
				#expect(navigation.navigationBar.scrollEdgeAppearance != nil)
			}
			let item = try #require(root.navigationItem.rightBarButtonItem ?? root.navigationItem.leftBarButtonItem)
			let action = try #require(item.action)
			var closes = 0
			root.onClose = { closes += 10 }
			root.onClose = { closes += 1 }
			UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
			root.detach()
			UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
			#expect(closes == 1)
		}
	}

	@Test @MainActor
	func equalizerSnapsAndReusesSliderWithoutKeepingPreviousCallback() {
		let cell = PlayerAdjustmentCell(style: .default, reuseIdentifier: "adjustment")
		var changes: [Float] = []
		cell.configure(title: "125 Hz", value: 0, range: -12...12, step: 0.5,
					   showsStepper: false, enabled: true, format: PlayerEqualizerDisplay.gainLabel) {
			changes.append($0)
		}
		cell.slider.value = 2.26
		cell.slider.sendActions(for: .valueChanged)
		cell.slider.accessibilityDecrement()
		#expect(changes == [2.5, 2])
		#expect(cell.slider.accessibilityValue == PlayerEqualizerDisplay.gainLabel(2))
		cell.prepareForReuse()
		var attenuation: Float = 0
		cell.configure(title: "Preamp", value: 0, range: -12...0, step: 0.5,
					   showsStepper: false, enabled: true, format: PlayerEqualizerDisplay.gainLabel) {
			attenuation = $0
		}
		cell.slider.value = -3.2
		cell.slider.sendActions(for: .valueChanged)
		#expect(attenuation == -3)
		#expect(changes == [2.5, 2])
	}

	@Test @MainActor
	func resolutionTicksDisappearWhenReconfiguredForEqualizer() throws {
		let rows = PlayerFormSection.targetRows(.p1080) { _ in }
		let row = try #require(rows.last)
		guard case let .adjustment(value, range, step, stepper, format, change) = row.control else {
			Issue.record("Missing manual output adjustment")
			return
		}
		let cell = PlayerAdjustmentCell(style: .default, reuseIdentifier: "adjustment")
		cell.configure(title: row.title, value: value, range: range, step: step, showsStepper: stepper,
					   enabled: true, format: format, ticks: row.sliderTicks, change: change)
		let labels = cell.tickRow.arrangedSubviews.compactMap { ($0 as? UILabel)?.text }
		#expect(!cell.tickRow.isHidden)
		#expect(labels == ["720p", "1440p", "2160p"])

		cell.configure(title: "Gain", value: 0, range: -12...12, step: 0.5,
					   showsStepper: false, enabled: true, format: PlayerEqualizerDisplay.gainLabel) { _ in }
		#expect(cell.tickRow.isHidden)
		#expect(cell.tickRow.arrangedSubviews.isEmpty)
	}

	@Test
	@MainActor
	func resolutionDragCommitsOnceAndCancelRestoresLatestValue() throws {
		var commits: [VideoSuperResolutionTargetResolution] = []
		let rows = PlayerFormSection.targetRows(.p1080) { commits.append($0) }
		#expect(PlayerFormSection.targetRows(.auto) { _ in }.count == 1)
		let row = try #require(rows.last)
		guard case let .adjustment(value, range, step, stepper, format, change) = row.control else {
			Issue.record("Missing manual output adjustment")
			return
		}
		let cell = PlayerAdjustmentCell(style: .default, reuseIdentifier: "adjustment")
		cell.configure(title: row.title, value: value, range: range, step: step, showsStepper: stepper,
					   enabled: true, format: format, change: change)
		let slider = cell.slider
		slider.sendActions(for: .touchDown)
		slider.value = 1444
		slider.sendActions(for: .valueChanged)
		#expect(slider.accessibilityValue == "1440p")
		#expect(commits.isEmpty)
		slider.sendActions(for: .touchUpOutside)
		#expect(commits == [.p1440])
		slider.sendActions(for: .touchDown)
		slider.value = 1800
		slider.sendActions(for: .valueChanged)
		slider.sendActions(for: .touchCancel)
		#expect(slider.value == 1440)
		#expect(commits == [.p1440])
	}

	@MainActor
	private func mountForm(_ controller: PlayerSettingsFormController) throws -> UIWindow {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = UIViewController()
		window.rootViewController = host
		host.addChild(controller)
		controller.view.frame = CGRect(x: 0, y: 0, width: 348, height: 480)
		host.view.addSubview(controller.view)
		controller.didMove(toParent: host)
		window.isHidden = false
		return window
	}

	@Test @MainActor
	func settingsFormRejectsRevokedAndDetachedControls() throws {
		let controller = PlayerSettingsFormController()
		var allowed = true
		var values: [Bool] = []
		let toggle = PlayerFormRow(title: "Toggle", control: .toggle(false) { values.append($0) })
		let window = try mountForm(controller)
		defer { window.isHidden = true }
		controller.configure([.init(rows: [toggle])], overlay: true) { allowed }
		controller.tableView.layoutIfNeeded()
		let cell = try #require(controller.tableView.cellForRow(at: IndexPath(row: 0, section: 0)))
		let control = try #require(cell.accessoryView as? UISwitch)
		control.isOn = true
		control.sendActions(for: .valueChanged)
		allowed = false
		control.sendActions(for: .valueChanged)
		controller.detach()
		allowed = true
		control.sendActions(for: .valueChanged)
		#expect(values == [true])
	}

	@Test @MainActor
	func settingsMenuKeepsAnchorAndRejectsStaleChoices() throws {
		let controller = PlayerSettingsFormController()
		let window = try mountForm(controller)
		defer { window.isHidden = true }
		var allowed = true
		var chosen: [String] = []
		func render(_ selected: String, extraRow: Bool = false) {
			var rows: [PlayerFormRow] = [
				.menu("Preset", identifier: "player.test.preset", values: ["A", "B", "C"], selected: selected,
					  label: { $0 }, selectable: { $0 != "C" }) { chosen.append($0) }
			]
			if extraRow { rows.append(.init(title: "Details", control: .text("B"))) }
			controller.configure([.init(rows: rows)], overlay: true) { allowed }
			controller.tableView.layoutIfNeeded()
		}
		render("A")
		let table = try #require(controller.tableView)
		let path = IndexPath(row: 0, section: 0)
		let cell = try #require(table.cellForRow(at: path) as? SettingsHubMenuCell)
		let button = try #require(cell.contentView.hitTest(CGPoint(x: 10, y: 20), with: nil) as? UIButton)
		#expect(button.accessibilityIdentifier == "player.test.preset")
		#expect(button.preferredMenuElementOrder == .fixed)
		let actions = try #require(button.menu?.children.compactMap { $0 as? UIAction })
		try #require(actions.count == 3)
		#expect(actions[2].attributes.contains(.disabled))
		allowed = false
		button.sendAction(actions[1])
		#expect(chosen.isEmpty)
		allowed = true
		let presentation = try #require(cell.menuPresentationChanged)
		let id = ObjectIdentifier(button)
		presentation(id, true)
		button.sendAction(actions[1])
		render("B", extraRow: true)
		#expect(chosen == ["B"] && button.accessibilityValue == "B")
		#expect(table.cellForRow(at: path) === cell && table.numberOfRows(inSection: 0) == 1)
		presentation(id, false)
		table.layoutIfNeeded()
		#expect(table.numberOfRows(inSection: 0) == 2)
		button.sendAction(actions[1])
		controller.detach()
		button.sendAction(actions[0])
		#expect(chosen == ["B"])
	}

	@Test @MainActor
	func settingsFormMenuResetAndRevokedSlider() throws {
		let controller = PlayerSettingsFormController()
		var allowed = true
		var resets = 0
		let rows: [PlayerFormRow] = [
			.menu("Preset", values: ["A", "B"], selected: "B", label: { $0 }) { _ in },
			.init(title: "Reset", control: .button { resets += 1 }),
			.init(title: "Gain", control: .adjustment(2, -12...12, 0.5, stepper: false,
				PlayerEqualizerDisplay.gainLabel) { _ in Issue.record("Unauthorized gain change") })
		]
		let window = try mountForm(controller)
		defer { window.isHidden = true }
		controller.configure([.init(rows: rows)], overlay: true) { allowed }
		controller.tableView.layoutIfNeeded()
		func button(_ row: Int) throws -> UIButton {
			let cell = try #require(controller.tableView.cellForRow(at: IndexPath(row: row, section: 0)))
			let point = CGPoint(x: cell.contentView.bounds.midX, y: cell.contentView.bounds.midY)
			return try #require(cell.contentView.hitTest(point, with: nil) as? UIButton)
		}
		let menu = try button(0)
		#expect(menu.showsMenuAsPrimaryAction && menu.menu?.children.count == 2)
		#expect(menu.accessibilityValue == "B")
		let reset = try button(1)
		#expect(!reset.showsMenuAsPrimaryAction)
		reset.sendActions(for: .touchUpInside)
		allowed = false
		reset.sendActions(for: .touchUpInside)
		#expect(resets == 1)
		let gain = try #require(controller.tableView.cellForRow(at: IndexPath(row: 2, section: 0)) as? PlayerAdjustmentCell)
		gain.slider.value = 6
		gain.slider.sendActions(for: .valueChanged)
		#expect(gain.slider.value == 2)
	}

	@Test @MainActor
	func enhancementDefaultsKeepUnsupportedEnginesUnavailable() throws {
		let capabilities = VideoEnhancementCapabilities(metalFXSpatial: .unsupported,
														 frameInterpolation: .supportedVisionFallback)
		let form = PlayerFormSection.enhancement(player: nil, capabilities: capabilities)
		let row = try #require(form.flatMap(\.rows).first { $0.title == String(localized: "Interpolation Engine") })
		guard case let .menu(choices) = row.control else {
			Issue.record("Missing engine menu")
			return
		}
		#expect(choices.filter(\.selected).count == 1)
		#expect(choices.first { $0.label == VideoFrameInterpolationBackend.videoToolbox.label }?.enabled == false)
		#expect(choices.first { $0.label == VideoFrameInterpolationBackend.visionOpticalFlow.label }?.enabled == true)
		#expect(form.last?.rows.count == 2)
	}

	@Test @MainActor
	func sponsorButtonReplacesActionAndDropsItOnRemoval() {
		let button = SponsorSkipButton(frame: .zero)
		var calls: [SponsorCategory] = []
		button.configure(category: .intro) { calls.append(.intro) }
		button.configure(category: .outro) { calls.append(.outro) }
		#expect(button.accessibilityLabel == String(format: String(localized: "Skip %@"), SponsorCategory.outro.displayName))
		button.sendActions(for: .touchUpInside)
		button.reset()
		button.sendActions(for: .touchUpInside)
		#expect(calls == [.outro])
		#expect(!button.isEnabled)
	}

	@Test @MainActor
	func statsSnapshotKeepsOfflineBufferAndHidesRemoteSources() throws {
		var stats = PlaybackStats()
		stats.bufferHealth = 99
		stats.videoHost = "old.example.com"
		stats.lastSeek = "seek detail"
		stats.audioCodec = "aac"
		let display = PlayerStatsDisplaySnapshot(stats: stats, status: .init(), mode: .offline, enabled: true,
												 diagnostics: false, fullscreen: true, bufferedAhead: 3.25)
		let groups = display.groups(showsReceiveRate: true, allowsMultiConnection: true, showsBuffer: true)
		#expect(groups.count == 4)
		let network = try #require(groups.first { $0.secondary })
		#expect(network.rows.map(\.value) == [String(localized: "Downloaded")])
		#expect(groups.last?.rows.last?.value == String(format: "%.1fs", 3.25))
		#expect(groups[1].rows.last?.value == "—")
		let hidden = display.groups(showsReceiveRate: false, allowsMultiConnection: true, showsBuffer: false)
		#expect(hidden.last?.rows.count == 2)
	}

	@Test @MainActor
	func statsNetworkGroupsRespectModeAndExperiment() throws {
		var stats = PlaybackStats()
		stats.lastStartup = "startup detail"
		stats.bufferHealth = 9
		let status = MultiConnectionDisplay(state: .downloading, activeRequests: 2, concurrencyLimit: 4,
											 activeHelperHosts: ["a.example.com", "b.example.com"])
		func groups(_ mode: PlayerMode, _ allowed: Bool) -> [PlayerStatsGroup] {
			PlayerStatsDisplaySnapshot(stats: stats, status: status, mode: mode, enabled: true,
									   diagnostics: true, fullscreen: false, bufferedAhead: 1)
				.groups(showsReceiveRate: false, allowsMultiConnection: allowed, showsBuffer: true)
		}
		#expect(groups(.vod, false).count == 2)
		let live = try #require(groups(.live, true).last)
		#expect(live.rows.suffix(2).map(\.value) == ["9.0s", "startup detail"])
		stats.hasSeparateAudio = true
		stats.videoHost = "av.example.com"
		stats.audioHost = stats.videoHost
		let network = groups(.vod, true).first { $0.secondary }
		let rows = try #require(network?.rows)
		#expect(rows.contains { $0.value == "2/4" })
		#expect(rows.filter { $0.label == String(localized: "Main A/V") }.count == 1)
		#expect(rows.last?.value.contains("\n") == true)
	}

	@Test @MainActor
	func statsPanelWrapsMirrorsAndReusesLabels() throws {
		let panel = PlayerStatsPanelView()
		var video = PlayerStatsGroup(title: "Video")
		video.add("Codec", "H.264")
		var network = PlayerStatsGroup(title: "Network", secondary: true)
		network.add("Helpers", "very-long-helper-address.example.com\nb.example.com")
		panel.configure(groups: [video, network], compact: true)
		let wide = panel.sizeThatFits(CGSize(width: 720, height: 200))
		let narrow = panel.sizeThatFits(CGSize(width: 240, height: 200))
		#expect(narrow.height > wide.height)
		#expect(narrow.width <= 240)
		panel.semanticContentAttribute = .forceRightToLeft
		panel.frame.size = narrow
		panel.layoutIfNeeded()
		let labels = panel.subviews.compactMap { $0 as? UILabel }
		let first = try #require(labels.first)
		let second = try #require(labels.first { $0.text == "Network" })
		#expect(first.frame.minX > second.frame.maxX)
		#expect(first.frame.minY == second.frame.minY)
		#expect(labels.allSatisfy { panel.bounds.contains($0.frame) })
		#expect(labels.last?.accessibilityValue == "very-long-helper-address.example.com, b.example.com")
		panel.configure(groups: [video], compact: false)
		#expect(panel.subviews.first === first)
		#expect(first.font.pointSize == 10)
		#expect(second.superview == nil)
		#expect(!panel.isUserInteractionEnabled)
	}

	@Test @MainActor
	func statsPanelBalancesLopsidedGroupsAndDynamicallySizesLabels() throws {
		var video = PlayerStatsGroup(title: "Video")
		for idx in 1...5 { video.add("Video Bitrate \(idx)", "1080p") }
		var audio = PlayerStatsGroup(title: "Audio")
		audio.add("Track", "AAC")
		audio.add("Bitrate", "192 kbps")
		var enhancement = PlayerStatsGroup(title: "Enhancement")
		for idx in 1...5 { enhancement.add("Output \(idx)", "4K 60fps") }
		var network = PlayerStatsGroup(title: "Network", secondary: true)
		network.add("Video Host", "upos-sz-mirrorcoso1.bilivideo.com (Tencent)", truncatesMiddle: true)
		var performance = PlayerStatsGroup(title: "Performance", secondary: true)
		performance.add("FPS", "60.0")
		performance.add("Dropped", "0")

		let panel = PlayerStatsPanelView()
		panel.configure(groups: [video, audio, enhancement, network, performance], compact: true)
		let fitted = panel.sizeThatFits(CGSize(width: 374, height: 400))
		panel.frame.size = fitted
		panel.layoutIfNeeded()

		// Balanced partitioning places Enhancement into column 1 rather than stacking 15+ rows in column 0.
		#expect(panel.columnCount == 2)
		let labels = panel.subviews.compactMap { $0 as? UILabel }
		let videoHeader = try #require(labels.first { $0.text == "Video" })
		let enhancementHeader = try #require(labels.first { $0.text == "Enhancement" })
		#expect(enhancementHeader.frame.minX > videoHeader.frame.minX)

		// Long field names are measured dynamically rather than clipped to 58pt when width permits.
		let bitrateLabel = try #require(labels.first { $0.text == "Video Bitrate 1" })
		#expect(bitrateLabel.frame.width > 58)
	}

	@Test @MainActor
	func chromeRowReusesButtonsWithoutKeepingRemovedActions() throws {
		let row = PlayerChromeButtonRow(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
		var calls: [Int] = []
		func item(_ n: Int) -> PlayerChromeItem {
			.init(id: "play", label: "play \(n)", symbol: "play.fill", action: .tap { calls.append(n) })
		}
		row.configure(leading: [item(1)], trailing: [])
		row.layoutIfNeeded()
		let button = try #require(row.subviews.first { $0.accessibilityIdentifier == "play" } as? UIButton)
		button.sendActions(for: .touchUpInside)
		row.configure(leading: [item(2)], trailing: [])
		row.layoutIfNeeded()
		#expect(button.superview === row)
		#expect(button.accessibilityLabel == "play 2")
		#expect(row.hitTest(CGPoint(x: 100, y: 22), with: nil) == nil)
		button.sendActions(for: .touchUpInside)
		row.reset()
		button.sendActions(for: .touchUpInside)
		#expect(button.superview == nil)
		#expect(calls == [1, 2])
	}

	@Test @MainActor
	func chromeRowCollapsesAndRestoresWithoutOverlappingRequiredButtons() throws {
		let row = PlayerChromeButtonRow(frame: CGRect(x: 0, y: 0, width: 150, height: 44))
		row.semanticContentAttribute = .forceRightToLeft
		let items = (0..<6).map { i in
			PlayerChromeItem(id: "item\(i)", label: "label", symbol: "house", title: i == 2 ? "Long title" : nil,
							 canCollapse: i != 0 && i != 5, action: .tap {})
		}
		row.configure(leading: Array(items.prefix(5)), trailing: [items[5]])
		row.layoutIfNeeded()
		let buttons = row.subviews.compactMap { $0 as? UIButton }
		let visible = buttons.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
		#expect(visible.map(\.accessibilityIdentifier) == ["item5", "player.overflow", "item0"])
		#expect(visible.allSatisfy { $0.frame.width >= 44 && row.bounds.contains($0.frame) })
		#expect(zip(visible, visible.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX })
		let overflow = try #require(visible.first { $0.accessibilityIdentifier == "player.overflow" })
		#expect(overflow.menu != nil)
		row.frame.size.width = 700
		row.layoutIfNeeded()
		#expect(overflow.isHidden)
		#expect(buttons.filter { !$0.isHidden }.count == items.count)
		#expect(buttons.first { $0.accessibilityIdentifier == "item2" }?.configuration?.attributedTitle != nil)
	}

	@Test @MainActor
	func chromeMenusKeepDeferredInstanceAndCurrentSelection() throws {
		let control = LiveQualityControl(options: [.init(qn: 1, label: "Auto"), .init(qn: 2, label: "HD")],
										 current: 2, select: { _ in })
		let actions = PlayerPlaybackOptionsMenu.live(control, admit: { true }).compactMap { $0 as? UIAction }
		#expect(actions.map(\.title) == ["Auto", "HD"])
		#expect(actions.map(\.state) == [.off, .on])
		let row = PlayerChromeButtonRow(frame: CGRect(x: 0, y: 0, width: 256, height: 44))
		var item = PlayerChromeItem(id: "quality", label: "Quality", symbol: "chevron.down", title: "Auto",
									action: .menu { actions })
		row.configure(leading: [], trailing: [item])
		let button = try #require(row.subviews.first { $0.accessibilityIdentifier == "quality" } as? UIButton)
		let menu = try #require(button.menu)
		item.title = "HD"
		row.configure(leading: [], trailing: [item])
		#expect(button.menu === menu)
		#expect(button.showsMenuAsPrimaryAction)
		item.action = .tap {}
		row.configure(leading: [], trailing: [item])
		#expect(button.menu == nil)
		#expect(!button.showsMenuAsPrimaryAction)
	}

	@Test @MainActor
	func landscapeStatusHandlesUnknownAndFullBattery() throws {
		let view = PlayerLandscapeStatusView()
		let label = try #require(view.arrangedSubviews.last as? UILabel)
		let now = Date()
		view.update(date: now, level: .nan)
		#expect(label.isHidden)
		let width = view.reservedWidth
		view.update(date: now, level: 1.1)
		#expect(!label.isHidden)
		#expect(label.text == "100%")
		#expect(view.intrinsicContentSize.width <= width + 1)
		view.update(date: now, level: -1)
		#expect(label.isHidden && label.text == nil)
	}

	@Test("Online VOD standard mode exposes compact UIMenu top ControlGroup, current-video playback items, and feedback items")
	func onlineVODStandardMenuLayout() {
		let context = PlayerMoreSheetContext(
			mode: .vod,
			isPortraitFullscreen: false,
			canOpenDetails: true,
			canCreateGIF: true,
			hasAvailableQualities: true,
			hasVideoChapters: true,
			showsAnimeOptions: false,
			hasDanmakuSettings: true,
			hasSponsorBlock: true,
			isVideoEnhancementAllowed: true,
			isVideoEnhancementEligible: true,
			hasVideoEnhancementPresentation: true,
			isEqualizerAllowed: true,
			hasEqualizerPresentation: true,
			hasDownload: true,
			hasHideVideo: true,
			hasBlockOwner: true,
			hasReport: true
		)

		#expect(PlayerMoreSheetPolicy.portraitShortcuts(for: context).isEmpty)
		#expect(
			PlayerMoreSheetPolicy.topActions(for: context) == [
				.castToTV,
				.download,
				.createGIF,
			]
		)
		#expect(
			PlayerMoreSheetPolicy.playbackItems(for: context) == [
				.playbackSpeed,
				.playbackOrder,
				.audioBoost,
				.subtitles,
				.chapters,
				.displayAndAudio,
				.danmakuSettings,
				.sponsorBlock,
				.sleepTimer,
			]
		)
		#expect(
			PlayerMoreSheetPolicy.displayAudioFeatures(for: context) == [
				.aspectMode,
				.videoEnhancement,
				.equalizer,
				.dynamicVideoHaptics,
			]
		)
		#expect(
			PlayerMoreSheetPolicy.feedbackItems(for: context) == [
				.hideVideo,
				.blockOwner,
				.report,
			]
		)
	}

	@Test("Portrait fullscreen exposes top shortcuts and resolution submenu based on availability")
	func portraitFullscreenShortcutsAndResolution() {
		let withDetailsAndQualities = PlayerMoreSheetContext(
			mode: .vod,
			isPortraitFullscreen: true,
			canOpenDetails: true,
			hasAvailableQualities: true
		)
		#expect(
			PlayerMoreSheetPolicy.portraitShortcuts(for: withDetailsAndQualities) == [
				.switchToStandardView,
				.detailsAndEpisodes,
				.pureView,
			]
		)
		#expect(
			PlayerMoreSheetPolicy.playbackItems(for: withDetailsAndQualities).contains(.resolution)
		)

		let withoutDetailsOrQualities = PlayerMoreSheetContext(
			mode: .vod,
			isPortraitFullscreen: true,
			canOpenDetails: false,
			hasAvailableQualities: false
		)
		#expect(
			PlayerMoreSheetPolicy.portraitShortcuts(for: withoutDetailsOrQualities) == [
				.switchToStandardView,
				.pureView,
			]
		)
		#expect(
			!PlayerMoreSheetPolicy.playbackItems(for: withoutDetailsOrQualities).contains(.resolution)
		)
	}

	@Test("Offline playback omits Cast and portrait Resolution while retaining Speed, Subtitles, GIF, and End-of-Video sleep timer")
	func offlineModeVisibility() {
		let context = PlayerMoreSheetContext(
			mode: .offline,
			isPortraitFullscreen: true,
			canCreateGIF: true,
			hasAvailableQualities: true
		)

		let topActions = PlayerMoreSheetPolicy.topActions(for: context)
		#expect(topActions == [.createGIF])

		let items = PlayerMoreSheetPolicy.playbackItems(for: context)
		#expect(items.contains(.playbackSpeed))
		#expect(items.contains(.subtitles))
		#expect(!items.contains(.resolution))

		let displayFeatures = PlayerMoreSheetPolicy.displayAudioFeatures(for: context)
		#expect(displayFeatures.contains(.aspectMode))
		#expect(displayFeatures.contains(.dynamicVideoHaptics))

		#expect(PlayerMoreSheetPolicy.sleepTimerOptions(for: .offline).contains(.endOfVideo))
	}

	@Test("Live playback omits Speed, Subtitles, Dynamic Video Haptics, and End-of-Video sleep timer")
	func liveModeVisibility() {
		let context = PlayerMoreSheetContext(
			mode: .live,
			isPortraitFullscreen: false,
			canCreateGIF: false,
			hasAvailableQualities: true
		)

		#expect(PlayerMoreSheetPolicy.topActions(for: context) == [.castToTV])

		let items = PlayerMoreSheetPolicy.playbackItems(for: context)
		#expect(!items.contains(.playbackSpeed))
		#expect(!items.contains(.playbackOrder))
		#expect(items.contains(.audioBoost))
		#expect(!items.contains(.subtitles))
		#expect(!items.contains(.resolution))
		#expect(items == [.audioBoost, .displayAndAudio, .sleepTimer])

		let displayFeatures = PlayerMoreSheetPolicy.displayAudioFeatures(for: context)
		#expect(displayFeatures == [.aspectMode])

		let sleepOptions = PlayerMoreSheetPolicy.sleepTimerOptions(for: .live)
		#expect(!sleepOptions.contains(.endOfVideo))
		#expect(sleepOptions == [.off, .minutes(15), .minutes(30), .minutes(60)])
	}

	@Test("Video Enhancement and Equalizer menu sections respect experimental flags, eligibility, and presentation scope")
	func experimentalFeatureGating() {
		let disallowed = PlayerMoreSheetContext(
			mode: .vod,
			isVideoEnhancementAllowed: false,
			isVideoEnhancementEligible: true,
			hasVideoEnhancementPresentation: true,
			isEqualizerAllowed: false,
			hasEqualizerPresentation: true
		)
		#expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: disallowed).contains(.videoEnhancement))
		#expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: disallowed).contains(.equalizer))

		let ineligibleStream = PlayerMoreSheetContext(
			mode: .vod,
			isVideoEnhancementAllowed: true,
			isVideoEnhancementEligible: false,
			hasVideoEnhancementPresentation: true,
			isEqualizerAllowed: true,
			hasEqualizerPresentation: false
		)
		#expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: ineligibleStream).contains(.videoEnhancement))
		#expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: ineligibleStream).contains(.equalizer))

		let missingScope = PlayerMoreSheetContext(
			mode: .vod,
			isVideoEnhancementAllowed: true,
			isVideoEnhancementEligible: true,
			hasVideoEnhancementPresentation: false,
			isEqualizerAllowed: true,
			hasEqualizerPresentation: true
		)
		#expect(!PlayerMoreSheetPolicy.displayAudioFeatures(for: missingScope).contains(.videoEnhancement))
		#expect(PlayerMoreSheetPolicy.displayAudioFeatures(for: missingScope).contains(.equalizer))
	}

	@Test("Speed presets honor the playback range and both reverse gates")
	func playbackRateOptions() throws {
		let suite = "PlayerMoreSheetPolicyTests." + UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let forward: [Float] = [0.5, 1, 1.5, 2, 2.5, 3]
		#expect(PlayerMoreSheetPolicy.playbackRates(canReverse: true, defaults: defaults) == [-1] + forward)
		#expect(PlayerMoreSheetPolicy.playbackRates(canReverse: false, defaults: defaults) == forward)
		defaults.set(false, forKey: PlaybackRateOptions.reverseEnabledKey)
		defaults.set(1, forKey: PlaybackRateOptions.minimumKey)
		defaults.set(2, forKey: PlaybackRateOptions.maximumKey)
		#expect(PlayerMoreSheetPolicy.playbackRates(canReverse: true, defaults: defaults) == [1, 1.5, 2])
	}

	@Test("Aspect mode cycling and owned sub-sheet hold remain deterministic")
	func presetsAndSubSheetHold() {
		#expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fit) == .fill)
		#expect(PlayerMoreSheetPolicy.nextScaleMode(after: .fill) == .stretch)
		#expect(PlayerMoreSheetPolicy.nextScaleMode(after: .stretch) == .fit)
		#expect(PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: true, hasActiveOwnedSubSheet: false))
		#expect(PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: false, hasActiveOwnedSubSheet: true))
		#expect(!PlayerMoreSheetPolicy.shouldHoldControls(isMenuPresented: false, hasActiveOwnedSubSheet: false))
	}

	@Test("Wide landscape fullscreen deduplicates controls already visible on the expanded top bar so the menu fits without overflow")
	func wideFullscreenDeduplicatesToolbarControls() {
		let context = PlayerMoreSheetContext(
			mode: .vod,
			canCreateGIF: true,
			hasVideoChapters: true,
			hasDanmakuSettings: true,
			hasSponsorBlock: true,
			hasDownload: true,
			hasReport: true,
			omitsExpandedToolbarDuplicates: true
		)

		#expect(PlayerMoreSheetPolicy.topActions(for: context) == [.download, .createGIF])
		#expect(
			PlayerMoreSheetPolicy.playbackItems(for: context) == [
				.playbackSpeed,
				.playbackOrder,
				.audioBoost,
				.chapters,
				.displayAndAudio,
				.sleepTimer,
			]
		)
	}

	@Test("Audio boost soft limiter preserves linear headroom and bounds peaks within [-1, 1]")
	func audioBoostSoftLimiterMath() {
		#expect(abs(EngineAudioRenderer.applyBoostedSample(0.3, gain: 1.5) - 0.45) < 0.0001)
		#expect(abs(EngineAudioRenderer.applyBoostedSample(-0.4, gain: 2.0) - (-0.8)) < 0.0001)
		let peakPos = EngineAudioRenderer.applyBoostedSample(1.0, gain: 2.0)
		let peakNeg = EngineAudioRenderer.applyBoostedSample(-1.0, gain: 2.0)
		#expect(peakPos > 0.85 && peakPos < 1.0)
		#expect(abs(peakPos + peakNeg) < 0.0001)
		#expect(EngineAudioRenderer.applyBoostedSample(0.6, gain: 2.0) < EngineAudioRenderer.applyBoostedSample(0.9, gain: 2.0))
	}

	@Test("Audio boost defaults to per-video reset and loads remembered boost only when opted in")
	func audioBoostPersistence() throws {
		let suite = "test.audio.boost.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }

		#expect(PlayerAudioBoostPersistence.load(from: defaults) == .perVideo)
		defaults.set(PlayerAudioBoost.boost150.rawValue, forKey: PlayerAudioBoostPersistence.rememberedLevelKey)
		#expect(PlayerAudioBoostPersistence.loadRememberedBoost(from: defaults) == .normal)

		defaults.set(PlayerAudioBoostPersistence.remember.rawValue, forKey: PlayerAudioBoostPersistence.defaultsKey)
		#expect(PlayerAudioBoostPersistence.loadRememberedBoost(from: defaults) == .boost150)
	}

	@Test("PlayerMoreUIKitButton keeps its active UIMenu instance untouched across SwiftUI updates while presented")
	@MainActor
	func uikitMenuButtonFreezesMenuInstanceWhileOpen() {
		let button = PlayerMoreUIKitButton(triggerStyle: .playerChrome)
		button.buildMenuElements = {
			[UIAction(title: "Test") { _ in }]
		}
		button.refreshDeferredMenuIfIdle()
		let idleMenu = button.menu
		#expect(idleMenu != nil)

		button.refreshDeferredMenuIfIdle()
		#expect(button.menu !== idleMenu)
	}

	@Test("Standard sheet surface policy resolves uniform Light or Dark appearance from system traits or explicit app mode")
	func standardSheetSurfaceColorSchemeResolution() {
		#expect(
			AppStandardSheetSurfacePolicy.resolvedColorScheme(
				appearance: .system,
				systemInterfaceStyle: .light
			) == .light
		)
		#expect(
			AppStandardSheetSurfacePolicy.resolvedColorScheme(
				appearance: .system,
				systemInterfaceStyle: .dark
			) == .dark
		)
		#expect(
			AppStandardSheetSurfacePolicy.resolvedColorScheme(
				appearance: .light,
				systemInterfaceStyle: .dark
			) == .light
		)
		#expect(
			AppStandardSheetSurfacePolicy.resolvedColorScheme(
				appearance: .dark,
				systemInterfaceStyle: .light
			) == .dark
		)
	}

	@Test("Bezel-aware comment composer clears Home Indicator at rest and hugs keyboard when elevated while portrait sheet stays compact")
	@MainActor
	func composerBezelClearanceAndPortraitCommentsDetent() {
		#expect(PortraitFullscreenCommentsSheet.defaultCompactHeightFraction == 0.70)

		let restingOnNotchedPhone = CommentComposerDockView.resolvedBottomPadding(
			ignoresContainerBottomSafeArea: true,
			physicalBottomSafeArea: 34,
			keyboardEffectiveBottomInset: 34
		)
		#expect(restingOnNotchedPhone == 40)

		let elevatedWithKeyboard = CommentComposerDockView.resolvedBottomPadding(
			ignoresContainerBottomSafeArea: true,
			physicalBottomSafeArea: 34,
			keyboardEffectiveBottomInset: 336
		)
		#expect(elevatedWithKeyboard == IPadKeyboardComposerLayout.keyboardBottomSpacing)

		let standardSafeAreaRespecting = CommentComposerDockView.resolvedBottomPadding(
			ignoresContainerBottomSafeArea: false,
			physicalBottomSafeArea: 34,
			keyboardEffectiveBottomInset: 34
		)
		#expect(standardSafeAreaRespecting == IPadKeyboardComposerLayout.keyboardBottomSpacing)
	}

	@Test("KeyboardAnimation parses UIKit curve 7 notifications and falls back cleanly on zero duration")
	@MainActor
	func keyboardAnimationNotificationCurve7() {
		let showNote = Notification(
			name: UIResponder.keyboardWillChangeFrameNotification,
			object: nil,
			userInfo: [
				UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
				UIResponder.keyboardAnimationCurveUserInfoKey: 7,
			]
		)
		let resolved = KeyboardAnimation.animation(from: showNote)
		#expect(resolved == KeyboardAnimation.current)

		let zeroDurationNote = Notification(
			name: UIResponder.keyboardWillHideNotification,
			object: nil,
			userInfo: [
				UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
				UIResponder.keyboardAnimationCurveUserInfoKey: 7,
			]
		)
		let fallbackResolved = KeyboardAnimation.animation(from: zeroDurationNote)
		#expect(fallbackResolved == KeyboardAnimation.current)
	}
}

import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native secondary settings")
struct SecondarySettingsPageTests {
	private func cell(_ page: UITableViewController, _ section: Int, _ row: Int) -> UITableViewCell {
		page.tableView(page.tableView, cellForRowAt: .init(row: row, section: section))
	}

	private func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
		if let match = view as? T { return match }
		for child in view.subviews {
			if let match = find(type, in: child) { return match }
		}
		return nil
	}

	private func actions(_ cell: UITableViewCell) throws -> [UIAction] {
		let button = try #require(find(UIButton.self, in: cell.contentView))
		let menu = try #require(button.menu)
		return menu.children.compactMap { $0 as? UIAction }
	}

	@Test("SponsorBlock maps every category, score, display and server control to the correct preference")
	func sponsorPreferences() throws {
		let store = TestSponsorSettings()
		let page = SponsorBlockSettingsPageController(store: store)
		page.loadViewIfNeeded()
		#expect(page.tableView.numberOfSections == 7)
		#expect(page.tableView.numberOfRows(inSection: 1) == SponsorCategory.allCases.count)
		#expect(page.tableView.numberOfRows(inSection: 6) == 1)
		for (index, category) in SponsorCategory.allCases.enumerated() {
			let row = try #require(cell(page, 1, index) as? SettingsHubMenuCell)
			let content = try #require(find(UIListContentView.self, in: row.contentView))
			let config = try #require(content.configuration as? UIListContentConfiguration)
			#expect(config.image != nil && config.imageProperties.tintColor == category.color)
			let menu = try actions(row)
			#expect(menu.map(\.title) == SponsorAction.allCases.map(\.label))
			#expect(menu.filter { $0.state == .on }.map(\.title) == [category.defaultAction.label])
			let mute = try #require(menu.first { $0.title == SponsorAction.mute.label })
			UIButton().sendAction(mute)
			#expect(store.action(for: category) == .mute)
		}
		let master = try #require(cell(page, 0, 0).accessoryView as? UISwitch)
		master.isOn = false
		master.sendActions(for: .valueChanged)
		#expect(!store.isEnabled)
		let notice = try #require(cell(page, 3, 1).accessoryView as? UISwitch)
		notice.isOn = false
		notice.sendActions(for: .valueChanged)
		#expect(!store.showSkipNotice && store.showOnProgressBar)
		let scores = try actions(cell(page, 2, 0))
		#expect(scores.count == 3)
		UIButton().sendAction(try #require(scores.last))
		#expect(store.minVotes == 1)
		let servers = try actions(cell(page, 6, 0))
		#expect(servers.map(\.title) == SponsorBlockServerChoice.allCases.map { $0.hostname ?? String(localized: "Custom") })
		UIButton().sendAction(try #require(servers.last))
		#expect(store.serverChoice == .custom)
		#expect(store.customServer == "old.example")
		page.tearDown()
		master.isOn = true
		master.sendActions(for: .valueChanged)
		UIButton().sendAction(try #require(scores.first { $0.title == String(localized: "Hide Down-voted") }))
		#expect(!store.isEnabled && store.minVotes == 1)
	}

	@Test("SponsorBlock drafts survive live statistics, validate before saving and trim only on submit")
	func sponsorDrafts() async throws {
		let store = TestSponsorSettings()
		store.serverChoice = .custom
		let page = SponsorBlockSettingsPageController(store: store)
		page.loadViewIfNeeded()
		let userID = try #require(find(UITextField.self, in: cell(page, 5, 0)))
		let server = try #require(find(UITextField.self, in: cell(page, 6, 1)))
		let save = try #require(find(UIButton.self, in: cell(page, 6, 2)))
		#expect(!save.isEnabled && server.keyboardType == .URL)
		userID.text = "  contributor  "
		userID.sendActions(for: .editingChanged)
		server.text = "ftp://bad.example"
		server.sendActions(for: .editingChanged)
		server.sendActions(for: .editingDidEndOnExit)
		#expect(!save.isEnabled && store.customServer == "old.example")
		#expect(store.privateUserID == "initial")
		store.skippedCount = 42
		for _ in 0..<20 where page.sections[4].rows[0].value != "42" { await Task.yield() }
		#expect(page.sections[4].rows[0].value == "42")
		#expect(page.sections[4].rows[1].value == FormatUtils.duration(125))
		#expect(userID.text == "  contributor  " && server.text == "ftp://bad.example")
		userID.sendActions(for: .editingDidEndOnExit)
		#expect(store.privateUserID == "contributor" && userID.text == "contributor")
		server.text = "  old.example  "
		server.sendActions(for: .editingChanged)
		#expect(!save.isEnabled)
		server.text = "  new.example/path/  "
		server.sendActions(for: .editingChanged)
		#expect(save.isEnabled && store.customServer == "old.example")
		save.sendActions(for: .touchUpInside)
		#expect(!save.isEnabled && store.customServer == "new.example/path/")
		server.text = " https://other.example "
		server.sendActions(for: .editingDidEndOnExit)
		#expect(store.customServer == "https://other.example")
		page.tearDown()
		userID.text = "stale"
		userID.sendActions(for: .editingDidEndOnExit)
		#expect(store.privateUserID == "contributor")
	}

	@Test("Leaving the custom server disables pending saves and preserves the draft on return")
	func serverSelection() async throws {
		let store = TestSponsorSettings()
		store.serverChoice = .custom
		let page = SponsorBlockSettingsPageController(store: store)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let field = try #require(find(UITextField.self, in: cell(page, 6, 1)))
		field.text = "draft.example"
		field.sendActions(for: .editingChanged)
		let presets = try actions(cell(page, 6, 0))
		UIButton().sendAction(try #require(presets.first))
		field.sendActions(for: .editingDidEndOnExit)
		for _ in 0..<20 where page.sections[6].rows.count != 1 { await Task.yield() }
		#expect(page.tableView.numberOfRows(inSection: 6) == 1)
		#expect(store.customServer == "old.example")
		let menu = try actions(cell(page, 6, 0))
		UIButton().sendAction(try #require(menu.last))
		for _ in 0..<20 where page.sections[6].rows.count == 1 { await Task.yield() }
		try #require(page.tableView.numberOfRows(inSection: 6) == 3)
		let restored = try #require(find(UITextField.self, in: cell(page, 6, 1)))
		#expect(restored.text == "draft.example")
	}

	@Test("Legacy scope displays Controls and the preview separates navigation tint from content tint")
	func colorScope() throws {
		var saved: [AccentScope] = []
		let page = ColorSettingsPageController(preferences: .init(
			theme: .green, scope: .semanticAccent, syncIcon: false, supportsIcons: false,
			saveTheme: { _ in }, saveScope: { saved.append($0) }, saveSync: { _ in }, syncIfEnabled: { _ in }))
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		#expect(page.tableView.numberOfRows(inSection: 1) == 1)
		let menu = try actions(cell(page, 1, 0))
		#expect(menu.map(\.title) == AccentScope.selectableCases.map(\.label))
		#expect(menu.filter { $0.state == .on }.map(\.title) == [AccentScope.controls.label])
		#expect(saved.isEmpty)
		let preview = try #require(find(UIProgressView.self, in: cell(page, 2, 0)))
		#expect(preview.progress == 0.6)
		#expect(preview.progressTintColor == page.preferences.navigationColor)
		let navColor = page.preferences.navigationColor
		UIButton().sendAction(try #require(menu.first { $0.title == AccentScope.bottomNavigationOnly.label }))
		#expect(saved == [.bottomNavigationOnly])
		#expect(page.preferences.navigationColor == navColor)
		let updated = try #require(find(UIProgressView.self, in: cell(page, 2, 0)))
		#expect(updated.progressTintColor == page.preferences.controlColor)
		#expect(updated.progressTintColor != navColor)
	}

	@Test("Color selection moves the checkmark; enabling icon sync uses the new theme")
	func colorSelection() throws {
		var events: [String] = []
		let page = ColorSettingsPageController(preferences: .init(
			theme: .blue, scope: .controls, syncIcon: true, supportsIcons: true,
			saveTheme: { events.append($0.rawValue) }, saveScope: { _ in },
			saveSync: { events.append(String($0)) }, syncIfEnabled: { events.append($0?.alternateIconName ?? "default") },
			restoreIcon: { events.append("restore") }))
		page.loadViewIfNeeded()
		let previous = try #require(AccentTheme.allCases.firstIndex(of: .blue))
		let selected = try #require(AccentTheme.allCases.firstIndex(of: .orange))
		#expect(cell(page, 0, previous).accessibilityTraits.contains(.selected))
		page.tableView(page.tableView, didSelectRowAt: .init(row: selected, section: 0))
		#expect(cell(page, 0, previous).accessoryType == .none)
		#expect(cell(page, 0, selected).accessoryType == .checkmark)
		let sync = try #require(cell(page, 1, 1).accessoryView as? UISwitch)
		for value in [false, true] {
			sync.isOn = value
			sync.sendActions(for: .valueChanged)
		}
		#expect(events == [AccentTheme.orange.rawValue, "AppIconOrange", "false", "restore", "true", "AppIconOrange"])
		page.tableView(page.tableView, didSelectRowAt: .init(row: 2, section: 1))
		#expect(!page.preferences.syncIcon && page.preferences.theme == .orange)
		#expect(events.suffix(2) == ["false", "restore"])
		page.tearDown()
		page.tableView(page.tableView, didSelectRowAt: .init(row: previous, section: 0))
		#expect(events.count == 8)
	}

	@Test("A stale enhancement receipt locks defaults without hiding backend eligibility or device support")
	func enhancementAccess() throws {
		let receipt = ExperimentalAccessReceipt(feature: .videoEnhancement, id: UUID(), permit: ExperimentalAccessPermit())
		receipt.permit.revoke()
		let capabilities = VideoEnhancementCapabilities(metalFXSpatial: .supported, frameInterpolation: .supportedVisionFallback)
		let page = VideoEnhancementSettingsPageController(access: receipt, capabilities: capabilities)
		page.loadViewIfNeeded()
		let support = page.tableView.numberOfSections - 1
		#expect(page.tableView(page.tableView, titleForHeaderInSection: support) == String(localized: "Device Support"))
		#expect(cell(page, support, 1).accessibilityValue == capabilities.frameInterpolation.localizedText)
		#expect(page.tableView(page.tableView, titleForFooterInSection: support - 1) == String(localized: "VideoEnhancementForceFIFooter"))
		for section in [support - 2, support - 1] {
			let toggle = try #require(cell(page, section, 0).accessoryView as? UISwitch)
			#expect(!toggle.isEnabled)
		}
		let engines = try actions(cell(page, support - 1, 2))
		let vt = try #require(engines.first { $0.title == VideoFrameInterpolationBackend.videoToolbox.label })
		let vision = try #require(engines.first { $0.title == VideoFrameInterpolationBackend.visionOpticalFlow.label })
		#expect(vt.attributes.contains(.disabled))
		#expect(!vision.attributes.contains(.disabled))
		page.detach()
		#expect(page.tableView.numberOfSections == 0)
	}
}

@MainActor
@Observable
private final class TestSponsorSettings: SponsorBlockSettingsStore {
	var isEnabled = true
	var showOnProgressBar = true
	var showSkipNotice = true
	var minVotes = -1
	var skippedCount = 3
	var skippedSeconds = 125.9
	var privateUserID = "initial"
	var serverChoice = SponsorBlockServerChoice.primary
	var customServer = "old.example"
	var actions: [SponsorCategory: SponsorAction] = [:]

	func action(for category: SponsorCategory) -> SponsorAction { actions[category] ?? category.defaultAction }
	func setAction(_ action: SponsorAction, for category: SponsorCategory) { actions[category] = action }
	func resetStats() { skippedCount = 0; skippedSeconds = 0 }
}

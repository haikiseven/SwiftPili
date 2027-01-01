import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native settings categories", .serialized)
struct SettingsCategoryPageTests {
	@Test("All six settings categories render native controls, including dynamically gated rows")
	func categoryCoverage() {
		for category in SettingsCategory.allCases {
			let page = SettingsCategoryController(screen: .category(category))
			page.loadViewIfNeeded()
			#expect(page.title == category.localizedTitle)
			#expect(!page.sections.isEmpty)
			for (section, group) in page.sections.enumerated() {
				#expect(!group.rows.isEmpty)
				for (index, row) in group.rows.enumerated() {
					let cell = page.tableView(page.tableView, cellForRowAt: .init(row: index, section: section))
					switch row.control {
					case .toggle(let value, _):
						let toggle = cell.accessoryView as? UISwitch
						#expect(toggle?.isOn == value && toggle?.isEnabled == row.enabled)
					case .link: #expect(cell.accessoryType == .disclosureIndicator)
					case .menu(let choices):
						#expect(cell is SettingsHubMenuCell)
						#expect(!choices.isEmpty)
					default: break
					}
				}
			}
			page.tearDown()
			#expect(page.sections.isEmpty)
		}
	}

	@Test func coverPreviewFollowsControlsAndPreservesAdaptiveColor() throws {
		typealias Prefs = PlayerPlaybackPreferences
		let defaults = UserDefaults.standard
		let keys = [Prefs.coverFollowsControlsKey, Prefs.innerHidesStatusBarKey, Prefs.duoCoverAdaptiveStatusBarKey, Prefs.duoCoverPlayerBleedRatioKey]
		let originals = keys.map { defaults.object(forKey: $0) }
		defer { for (key, value) in zip(keys, originals) { defaults.set(value, forKey: key) } }
		defaults.set(false, forKey: Prefs.coverFollowsControlsKey)
		defaults.set(false, forKey: Prefs.innerHidesStatusBarKey)
		Prefs.duoCoverAdaptiveStatusBar = true
		Prefs.duoCoverPlayerMode = .fullWidth
		let page = DuoCoverPlayerSettingsController(style: .insetGrouped)
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		window.rootViewController = page
		window.isHidden = false
		defer { window.isHidden = true }
		page.view.layoutIfNeeded()
		let table = page.tableView!
		func toggle(_ row: Int) throws -> UISwitch {
			let cell = page.tableView(table, cellForRowAt: IndexPath(row: row, section: 2))
			let control = cell.accessoryView as? UISwitch
			return try #require(control)
		}
		let cell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
		let preview = try #require(cell.contentView.subviews.compactMap { $0 as? UIControl }.first)
		let clock = try #require(preview.subviews.flatMap(\.subviews).flatMap(\.subviews).compactMap { $0 as? UILabel }.first)
		preview.sendActions(for: .touchUpInside)
		#expect(clock.alpha == 1)
		let follow = try toggle(0)
		follow.isOn = true
		follow.sendActions(for: .valueChanged)
		let adaptive = try toggle(1)
		#expect(!adaptive.isEnabled && adaptive.isOn && clock.alpha == 0)
		preview.sendActions(for: .touchUpInside)
		#expect(clock.alpha == 1)
		let inner = try toggle(2)
		#expect(inner.isEnabled && !inner.isOn)
		inner.isOn = true
		inner.sendActions(for: .valueChanged)
		#expect(defaults.bool(forKey: Prefs.innerHidesStatusBarKey))
		follow.isOn = false
		follow.sendActions(for: .valueChanged)
		let restored = try toggle(1)
		#expect(restored.isEnabled && restored.isOn)
		#expect(try toggle(2).isOn)
	}

	@Test("Video & Audio quality rows open all four video and audio quality pickers")
	func qualityNavigation() {
		let page = SettingsCategoryController(screen: .category(.mediaAudio))
		var destinations: [SettingsDetail] = []
		page.onOpen = { destinations.append($0) }
		page.loadViewIfNeeded()
		for row in page.sections[0].rows.indices {
			page.tableView(page.tableView, didSelectRowAt: .init(row: row, section: 0))
		}
		let expected = QualityPreference.allCases
		#expect(destinations == expected.map(SettingsDetail.quality))
		page.tearDown()
		page.tableView(page.tableView, didSelectRowAt: .init(row: 0, section: 0))
		#expect(destinations.count == expected.count)
	}

	@Test("Pickers preserve player order, eligibility labels and audio tiers")
	func qualityChoices() {
		for key in QualityPreference.allCases {
			let page = SettingsCategoryController(screen: .picker(key))
			page.loadViewIfNeeded()
			let rows = page.sections[0].rows
			if key == .wifi || key == .cellular {
				#expect(rows.map(\.title) == PlayerViewModel.selectableQualities.map(\.desc))
				#expect(rows.map(\.value) == PlayerViewModel.selectableQualities.map { QualityPreference.note($0.id) })
			} else {
				#expect(rows.map(\.title) == AudioQualityTier.byRankDescending.map(\.label))
			}
			page.tearDown()
		}
		#expect(QualityPreference.note(127) == String(localized: "Requires VIP"))
		#expect(QualityPreference.note(80) == String(localized: "Requires login"))
		#expect(QualityPreference.note(32) == String(localized: "Free"))
	}

	@Test("Playback speed menus keep 1× and the independent reverse action")
	func playbackSpeedOptions() throws {
		let suite = "test.playback.rates.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		typealias Rates = PlaybackRateOptions
		let page = SettingsCategoryController(screen: .category(.playbackBehavior))
		let section = page.playbackSpeedSection(defaults: defaults)
		#expect(page.playbackSections().contains { $0.title == section.title })
		#expect(Rates.forwardRates(defaults: defaults) == [0.5, 1, 1.5, 2, 2.5, 3])
		#expect(Rates.rates(defaults: defaults) == [-1, 0.5, 1, 1.5, 2, 2.5, 3])
		guard section.rows.count == 4, case .menu(let holds) = section.rows[3].control,
			  case .menu(let lower) = section.rows[0].control,
			  case .menu(let upper) = section.rows[1].control,
			  case .toggle(let enabled, let setReverse) = section.rows[2].control else {
			Issue.record("Expected minimum and maximum menus and a reverse toggle")
			return
		}
		#expect(enabled)
		#expect(Rates.holdTarget(current: 1, defaults: defaults) == 2)
		#expect(Rates.holdTarget(current: 3, defaults: defaults) == nil)
		holds.first?.select()
		#expect(Rates.holdTarget(current: 1, defaults: defaults) == nil)
		holds[3].select()
		#expect(Rates.holdTarget(current: 1, defaults: defaults) == 1.75)
		#expect(lower.count == 2 && lower.first?.selected == true)
		#expect(upper.count == 5 && upper.last?.selected == true)
		lower.last?.select()
		upper.first?.select()
		#expect(Rates.rates(defaults: defaults) == [-1, 1])
		setReverse(false)
		#expect(Rates.rates(defaults: defaults) == [1])
		upper.dropLast().last?.select()
		#expect(Rates.rates(defaults: defaults) == [1, 1.5, 2, 2.5])
		setReverse(true)
		#expect(Rates.forwardRates(defaults: defaults) == [1, 1.5, 2, 2.5])
		#expect(Rates.rates(defaults: defaults) == [-1, 1, 1.5, 2, 2.5])
		defaults.set(2, forKey: Rates.minimumKey)
		defaults.set(0.75, forKey: Rates.maximumKey)
		#expect(Rates.forwardRates(defaults: defaults) == [0.5, 1, 1.5, 2, 2.5, 3])
	}

	@Test("Diagnostics and playback depend on current grants and continuation preferences")
	func dependentControls() throws {
		let page = SettingsCategoryController(screen: .category(.diagnosticsAbout))
		let experiments = ExperimentalSettingsStore.shared
		let allowed = experiments.storageError == nil && experiments.captureAccess(.diagnostics) != nil
		#expect(page.diagnosticsSections()[0].rows[1].enabled == allowed)
		let sections = page.playbackSections()
		let background = try #require(sections.first { $0.title == String(localized: "Background & Windows") })
		#expect(background.rows[1].enabled == PlayerPlaybackPreferences.backgroundAudioEnabled)
		let interface = try #require(sections.first { $0.title == String(localized: "Player Interface") }).rows
		#expect(interface.count == (PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule ? 4 : 3))
		#expect(SettingsCategoryController.cacheLabel(1024) == String(localized: "1 GB"))
		#expect(SettingsCategoryController.cacheLabel(0) == String(localized: "Unlimited"))
	}

	@Test("The playback preset menu follows the main switch and keeps the selection when disabled")
	func multiConnectionPresetMenu() throws {
		let defaults = UserDefaults.standard
		let key = MultiConnectionFeatureGate.defaultsKey
		let originalSwitch = defaults.object(forKey: key)
		let originalPreset = defaults.object(forKey: MultiConnectionPreset.defaultsKey)
		defer {
			defaults.set(originalSwitch, forKey: key)
			defaults.set(originalPreset, forKey: MultiConnectionPreset.defaultsKey)
		}

		let page = SettingsCategoryController(screen: .category(.networkStorage))
		func row(_ title: String) throws -> SettingsFormRow {
			try #require(page.networkSections()[0].rows.first { $0.title == title })
		}
		defaults.removeObject(forKey: MultiConnectionPreset.defaultsKey)
		defaults.set(true, forKey: key)
		let title = String(localized: "Acceleration Level")
		let menu = try row(title)
		#expect(menu.enabled)
		#expect(try row(String(localized: "Use on Cellular")).enabled)
		guard case let .menu(choices) = menu.control else {
			Issue.record("Expected a playback preset menu")
			return
		}
		#expect(choices.map(\.label) == MultiConnectionPreset.allCases.map(\.label))
		#expect(choices.filter(\.selected).map(\.label) == [MultiConnectionPreset.standard.label])
		try #require(choices.first).select()
		#expect(MultiConnectionPreset.load() == .aggressive)
		#expect(AppNoticeCenter.shared.message?.text == String(localized: "Applies the next time a video loads"))
		defaults.set(false, forKey: key)
		let disabled = try row(title)
		#expect(!disabled.enabled)
		#expect(disabled.value == MultiConnectionPreset.aggressive.label)
		#expect(try !row(String(localized: "Use on Cellular")).enabled)
	}

	@Test("The preset saves immediately while the menu keeps its anchor until dismissal")
	func presetMenuDismissal() throws {
		let defaults = UserDefaults.standard
		let key = MultiConnectionFeatureGate.defaultsKey
		let originalSwitch = defaults.object(forKey: key)
		let originalPreset = defaults.object(forKey: MultiConnectionPreset.defaultsKey)
		defaults.set(true, forKey: key)
		MultiConnectionPreset.standard.save()
		let page = SettingsCategoryController(screen: .category(.networkStorage))
		defer {
			page.tearDown()
			defaults.set(originalSwitch, forKey: key)
			defaults.set(originalPreset, forKey: MultiConnectionPreset.defaultsKey)
		}
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)
		table.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
		table.layoutIfNeeded()
		let row = try #require(page.sections[0].rows.firstIndex { $0.title == String(localized: "Acceleration Level") })
		let path = IndexPath(row: row, section: 0)
		let cell = try #require(table.cellForRow(at: path) as? SettingsHubMenuCell)
		let button = try #require(cell.contentView.subviews.compactMap { $0 as? UIButton }.first)
		let actions = try #require(button.menu?.children.compactMap { $0 as? UIAction })
		let choice = try #require(actions.first { $0.title == MultiConnectionPreset.gentle.label })
		let presentation = try #require(cell.menuPresentationChanged)
		let id = ObjectIdentifier(button)
		presentation(id, true)
		button.sendAction(choice)
		table.layoutIfNeeded()
		#expect(MultiConnectionPreset.load() == .gentle)
		#expect(table.cellForRow(at: path) === cell)
		#expect(button.accessibilityValue == MultiConnectionPreset.gentle.label)
		presentation(ObjectIdentifier(cell), false)
		#expect(page.sections[0].rows[row].value == MultiConnectionPreset.standard.label)
		presentation(id, false)
		#expect(page.sections[0].rows[row].value == MultiConnectionPreset.gentle.label)
	}

	@Test("Flipping one toggle keeps sibling toggles and menus interactive")
	func siblingTogglesAndMenusStayInteractiveAfterToggle() throws {
		let defaults = UserDefaults.standard
		let parallelKey = MultiConnectionFeatureGate.defaultsKey
		let cellularKey = MultiConnectionFeatureGate.cellularDefaultsKey
		let dlMultiKey = DownloadNetworkPolicy.multiConnectionSettingsKey
		let presetKey = MultiConnectionPreset.defaultsKey
		let saved = (
			defaults.object(forKey: parallelKey),
			defaults.object(forKey: cellularKey),
			defaults.object(forKey: dlMultiKey),
			defaults.object(forKey: presetKey)
		)
		defaults.set(true, forKey: parallelKey)
		defaults.set(false, forKey: cellularKey)
		defaults.set(true, forKey: dlMultiKey)
		MultiConnectionPreset.standard.save()

		let page = SettingsCategoryController(screen: .category(.networkStorage))
		defer {
			page.tearDown()
			defaults.set(saved.0, forKey: parallelKey)
			defaults.set(saved.1, forKey: cellularKey)
			defaults.set(saved.2, forKey: dlMultiKey)
			defaults.set(saved.3, forKey: presetKey)
		}
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)
		table.frame = CGRect(x: 0, y: 0, width: 390, height: 1200)
		table.layoutIfNeeded()

		let cellularRow = try #require(page.sections[0].rows.firstIndex { $0.title == String(localized: "Use on Cellular") })
		let dlMultiRow = try #require(page.sections[1].rows.firstIndex { $0.title == String(localized: "Multi-Connection Downloads") })
		let presetRow = try #require(page.sections[0].rows.firstIndex { $0.title == String(localized: "Acceleration Level") })

		let cellularCell = try #require(table.cellForRow(at: IndexPath(row: cellularRow, section: 0)))
		let cellularSwitch = try #require(cellularCell.accessoryView as? UISwitch)
		let dlMultiCell = try #require(table.cellForRow(at: IndexPath(row: dlMultiRow, section: 1)))
		let dlMultiSwitch = try #require(dlMultiCell.accessoryView as? UISwitch)
		let presetCell = try #require(table.cellForRow(at: IndexPath(row: presetRow, section: 0)) as? SettingsHubMenuCell)
		let presetButton = try #require(presetCell.contentView.subviews.compactMap { $0 as? UIButton }.first)

		// Flip first toggle.
		cellularSwitch.isOn = true
		cellularSwitch.sendActions(for: .valueChanged)
		#expect(defaults.bool(forKey: cellularKey) == true)

		// Sibling toggle must still work.
		dlMultiSwitch.isOn = false
		dlMultiSwitch.sendActions(for: .valueChanged)
		#expect(defaults.bool(forKey: dlMultiKey) == false)

		// Sibling menu must still work.
		let actions = try #require(presetButton.menu?.children.compactMap { $0 as? UIAction })
		let gentle = try #require(actions.first { $0.title == MultiConnectionPreset.gentle.label })
		presetButton.sendAction(gentle)
		#expect(MultiConnectionPreset.load() == .gentle)
	}
}

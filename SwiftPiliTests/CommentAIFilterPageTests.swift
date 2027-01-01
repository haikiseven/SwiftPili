import Observation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("AI comment filter settings")
struct CommentAIFilterPageTests {
	private func cell(_ page: CommentAIFilterPageController, _ section: Int, _ row: Int) -> UITableViewCell {
		page.tableView(page.tableView, cellForRowAt: .init(row: row, section: section))
	}

	private func menu(_ cell: UITableViewCell) throws -> [UIAction] {
		let button = try #require(cell.contentView.subviews.compactMap { $0 as? UIButton }.first)
		let menu = try #require(button.menu)
		return menu.children.compactMap { $0 as? UIAction }
	}

	@Test("The master grant reveals settings and both destinations receive the current AI receipt")
	func masterAndNavigation() throws {
		let store = FilterTestStore()
		let original = try #require(store.receipt)
		_ = store.setGranted(false, for: .aiCommentFilter)
		let state = CommentAIFilterPageState(screen: .settings, access: original, store: store, availability: { .modelNotReady })
		let page = CommentAIFilterPageController(state: state)
		var routes: [CommentAIFilterScreen] = []
		var receipts: [ExperimentalAccessReceipt] = []
		page.open = { routes.append($0); receipts.append($1) }
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)
		#expect(table.numberOfSections == 1)
		let master = try #require(cell(page, 0, 0).accessoryView as? UISwitch)
		master.isOn = true
		master.sendActions(for: .valueChanged)
		let current = try #require(store.receipt)
		#expect(!original.isValid && original != current)
		#expect(table.numberOfSections == 4)
		#expect(page.tableView(table, titleForFooterInSection: 2) == CommentAIFilterAvailability.modelNotReady.localizedStatusText)
		let refiner = try #require(cell(page, 2, 0).accessoryView as? UISwitch)
		#expect(!refiner.isOn && !refiner.isEnabled)
		refiner.sendActions(for: .valueChanged)
		#expect(store.commentAIFilter.foundationModelsRefinerEnabled)
		for row in 0...1 { page.tableView(table, didSelectRowAt: .init(row: row, section: 3)) }
		#expect(routes == [.rules, .allowlist])
		#expect(receipts == [current, current])
		page.tearDown()
		master.isOn = false
		master.sendActions(for: .valueChanged)
		#expect(store.receipt == current)
	}

	@Test("Menus update the stored mode, and the custom threshold snaps, clamps and respects presets")
	func threshold() throws {
		let store = FilterTestStore()
		let state = CommentAIFilterPageState(screen: .settings, access: nil, store: store, availability: { .available })
		let page = CommentAIFilterPageController(state: state)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let modes = try menu(cell(page, 1, 0))
		#expect(modes.map(\.title) == CommentAIFilterMode.allCases.map(\.localizedTitle))
		UIButton().sendAction(try #require(modes.last))
		#expect(store.commentAIFilter.mode == .hideCompletely)
		let options = try menu(cell(page, 1, 1))
		UIButton().sendAction(try #require(options.last))
		#expect(store.commentAIFilter.rules.customThresholdOverride == 60)
		try #require(page.tableView.numberOfRows(inSection: 1) == 3)
		let threshold = cell(page, 1, 2)
		let stack = try #require(threshold.contentView.subviews.compactMap { $0 as? UIStackView }.first)
		let slider = try #require(stack.arrangedSubviews.last as? UISlider)
		for (input, expected) in [(12, 30), (57, 55), (58, 60), (101, 90)] {
			slider.value = Float(input)
			slider.sendActions(for: .valueChanged)
			#expect(store.commentAIFilter.effectiveThreshold == expected)
			#expect(slider.accessibilityValue == "\(expected)%")
		}
		slider.accessibilityDecrement()
		#expect(store.commentAIFilter.effectiveThreshold == 85)
		let presets = try menu(cell(page, 1, 1))
		UIButton().sendAction(try #require(presets.first { $0.title == CommentAIFilterSensitivityOption.strict.localizedTitle }))
		#expect(page.tableView.numberOfRows(inSection: 1) == 2)
		slider.sendActions(for: .valueChanged)
		#expect(store.commentAIFilter.rules.customThresholdOverride == nil)
		#expect(store.commentAIFilter.effectiveThreshold == 42)
	}

	@Test("Account and comment keywords are trimmed, deduplicated independently and retained after save failure")
	func keywordEditors() throws {
		let store = FilterTestStore()
		let state = CommentAIFilterPageState(screen: .rules, access: store.receipt, store: store)
		let page = CommentAIFilterPageController(state: state)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let account = try #require(cell(page, 1, 0) as? CommentAIFilterKeywordCell)
		let content = try #require(cell(page, 2, 0) as? CommentAIFilterKeywordCell)
		account.field.text = "   "
		account.field.sendActions(for: .editingChanged)
		#expect(!account.add.isEnabled)
		account.field.text = "  Example  "
		account.field.sendActions(for: .editingChanged)
		store.rejectSave = true
		account.add.sendActions(for: .touchUpInside)
		#expect(account.field.text == "  Example  " && store.commentAIFilter.rules.customKeywordCount == 0)
		store.rejectSave = false
		account.add.sendActions(for: .touchUpInside)
		#expect(account.field.text == "" && !account.add.isEnabled)
		account.field.text = "EXAMPLE"
		account.field.sendActions(for: .editingDidEndOnExit)
		content.field.text = " example\n"
		content.field.sendActions(for: .editingDidEndOnExit)
		#expect(store.commentAIFilter.rules.customAccountKeywords == ["Example"])
		#expect(store.commentAIFilter.rules.customContentKeywords == ["example"])
		#expect(state.remove(.keyword(.account, "Example")))
		#expect(store.commentAIFilter.rules.customAccountKeywords.isEmpty)
		#expect(store.commentAIFilter.rules.customContentKeywords == ["example"])
	}

	@Test("Rule reset restores all dimensions and keywords without touching threshold, mode or whitelist")
	func ruleReset() throws {
		let store = FilterTestStore()
		store.commentAIFilter.rules.customThresholdOverride = 75
		store.commentAIFilter.mode = .badgeOnly
		store.commentAIFilter.allowedAuthorMIDs = [9]
		store.commentAIFilter.allowedAuthorNames = [9: "nine"]
		let before = store.commentAIFilter
		let state = CommentAIFilterPageState(screen: .rules, access: store.receipt, store: store)
		let page = CommentAIFilterPageController(state: state)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		#expect(!state.canReset)
		let total = CommentAIFilterRuleSet.totalDimensionCount
		for index in 0..<total {
			let toggle = try #require(cell(page, 0, index).accessoryView as? UISwitch)
			toggle.isOn = false
			toggle.sendActions(for: .valueChanged)
			#expect(store.commentAIFilter.rules.activeDimensionCount == total - 1 - index)
		}
		#expect(state.add("author", to: .account))
		#expect(state.add("comment", to: .content))
		let root = CommentAIFilterPageState(screen: .settings, access: nil, store: store, availability: { .available })
		#expect(root.sections.last?.rows == [.link(.rules, "0/\(total) (+2)"), .link(.allowlist, "1")])
		#expect(state.confirm(.reset))
		#expect(store.commentAIFilter == before)
		#expect(!state.canReset)
	}

	@Test("Whitelist deletion follows MID across reorder, cleans names, and clearing produces the empty state")
	func whitelist() throws {
		let store = FilterTestStore()
		store.commentAIFilter.allowedAuthorMIDs = [77, 12]
		store.commentAIFilter.allowedAuthorNames = [77: "author"]
		let state = CommentAIFilterPageState(screen: .allowlist, access: store.receipt, store: store)
		let page = CommentAIFilterPageController(state: state)
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let first = try #require(cell(page, 0, 0).contentConfiguration as? UIListContentConfiguration)
		#expect(first.text == "MID 12")
		let target = try #require(state.sections.first?.rows.last)
		#expect(target == .author(77, "author"))
		let swipe = page.tableView(page.tableView, trailingSwipeActionsConfigurationForRowAt: .init(row: 1, section: 0))
		#expect(swipe?.actions.first?.style == .destructive)
		store.commentAIFilter.allowedAuthorMIDs.insert(1)
		#expect(state.remove(target))
		#expect(store.commentAIFilter.allowedAuthorMIDs == [1, 12])
		#expect(store.commentAIFilter.allowedAuthorNames.isEmpty)
		#expect(!state.remove(target))
		store.commentAIFilter.allowedAuthorNames[12] = "twelve"
		#expect(state.confirm(.clear))
		#expect(store.commentAIFilter.allowedAuthorNames.isEmpty)
		#expect(state.sections == [.init(rows: [.empty])])
	}

	@Test("Regranting cannot revive old editors, destructive confirmations or swipe callbacks")
	func revokedAccess() throws {
		let store = FilterTestStore()
		store.commentAIFilter.rules.customAccountKeywords = ["saved"]
		store.commentAIFilter.allowedAuthorMIDs = [88]
		let original = try #require(store.receipt)
		let rules = CommentAIFilterPageState(screen: .rules, access: original, store: store)
		let list = CommentAIFilterPageState(screen: .allowlist, access: original, store: store)
		let before = store.commentAIFilter
		_ = store.setGranted(false, for: .aiCommentFilter)
		_ = store.setGranted(true, for: .aiCommentFilter)
		#expect(!rules.add("later", to: .content))
		#expect(!rules.confirm(.reset))
		#expect(!list.remove(.author(88, nil)))
		#expect(!list.confirm(.clear))
		#expect(list.sections.last?.rows == [.disabled])
		#expect(store.commentAIFilter == before)
		let standalone = CommentAIFilterPageState(screen: .allowlist, access: nil, store: store)
		#expect(standalone.canEdit)
		standalone.retire()
		#expect(!standalone.confirm(.clear))
	}

	@Test("Storage errors lock all writes and take precedence over the disabled message")
	func storageFailure() throws {
		let store = FilterTestStore()
		store.storageError = "offline"
		for screen in [CommentAIFilterScreen.settings, .rules, .allowlist] {
			let state = CommentAIFilterPageState(screen: screen, access: store.receipt, store: store, availability: { .available })
			#expect(!state.canEdit)
			#expect(!state.edit { $0.mode = .hideCompletely })
			#expect(!state.grant(false))
			#expect(state.sections.last?.rows == [.error("offline")])
		}
		#expect(store.writeAttempts == 0)
	}
}

@MainActor
@Observable
private final class FilterTestStore: CommentAIFilterPageStore {
	var storageError: String?
	var commentAIFilter = CommentAIFilterConfiguration.default
	var receipt: ExperimentalAccessReceipt? = .init(feature: .aiCommentFilter, id: UUID(), permit: ExperimentalAccessPermit())
	var rejectSave = false
	var writeAttempts = 0

	func isAllowed(_ feature: ExperimentalFeature) -> Bool { feature == .aiCommentFilter && receipt != nil }
	func captureAccess(_ feature: ExperimentalFeature) -> ExperimentalAccessReceipt? { isAllowed(feature) ? receipt : nil }
	func isCurrentAccess(_ access: ExperimentalAccessReceipt) -> Bool { receipt == access && access.isValid }

	func setGranted(_ granted: Bool, for feature: ExperimentalFeature) -> Bool {
		writeAttempts += 1
		guard feature == .aiCommentFilter, !rejectSave else { return false }
		receipt?.permit.revoke()
		receipt = granted ? .init(feature: feature, id: UUID(), permit: ExperimentalAccessPermit()) : nil
		return true
	}

	func updateCommentAIFilter(_ mutate: (inout CommentAIFilterConfiguration) -> Void) -> Bool {
		writeAttempts += 1
		guard !rejectSave else { return false }
		mutate(&commentAIFilter)
		return true
	}

	func removeCommentAIFilterAllowedAuthor(mid: Int) -> Bool {
		updateCommentAIFilter {
			$0.allowedAuthorMIDs.remove(mid)
			$0.allowedAuthorNames.removeValue(forKey: mid)
		}
	}

	func clearCommentAIFilterAllowlist() -> Bool {
		updateCommentAIFilter {
			$0.allowedAuthorMIDs.removeAll()
			$0.allowedAuthorNames.removeAll()
		}
	}
}

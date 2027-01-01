import Observation
import UIKit

extension SidebarSelection {
	var tabID: String {
		switch self {
		case .tab(let tab): tab.sidebarCustomizationID
		case .row(let row): row.id
		}
	}

	var tabTitle: String {
		switch self {
		case .tab(let tab): NSLocalizedString(tab.titleKey, comment: "")
		case .row(let row): NSLocalizedString(row.titleKey, comment: "")
		}
	}

	var tabSymbol: String {
		switch self {
		case .tab(let tab): tab.systemImage
		case .row(let row): row.systemImage
		}
	}
}

@MainActor
@Observable
final class BottomTabs {
	static let shared = BottomTabs()
	nonisolated static let key = "bottom_tab_order"
	static let standard = AppTab.allCases.map(SidebarSelection.tab)
	static let catalog = standard + SidebarDestination.myContent.map(SidebarSelection.row)
	private let defaults: UserDefaults
	private(set) var visible: [SidebarSelection] = standard

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		reload()
	}

	func reload() {
		let ids = defaults.stringArray(forKey: Self.key) ?? []
		let items = ids.compactMap { id in Self.catalog.first { $0.tabID == id } }
		visible = Self.valid(items) && ids.count == items.count ? items : Self.standard
	}

	static func valid(_ items: [SidebarSelection]) -> Bool {
		(3...5).contains(items.count) && Set(items).count == items.count
			&& items.contains(.tab(.home)) && items.contains(.tab(.mine))
			&& items.allSatisfy(catalog.contains)
	}

	func save(_ items: [SidebarSelection]) {
		guard Self.valid(items), items != visible else { return }
		visible = items
		defaults.set(items.map(\.tabID), forKey: Self.key)
	}

	// A deep link may target a hidden tab. Keep it reachable until the next selection.
	func compact(including selection: SidebarSelection) -> [SidebarSelection] {
		guard !visible.contains(selection) else { return visible }
		var items = visible
		if items.count == 5, let i = items.lastIndex(where: { $0 != .tab(.mine) && $0 != .tab(.home) }) {
			items.remove(at: i)
		}
		items.insert(selection, at: items.last == .tab(.search) ? items.count - 1 : items.count)
		return items
	}
}

@MainActor
final class BottomTabsController: UITableViewController {
	private let preferences: BottomTabs
	private var available: [SidebarSelection] { BottomTabs.catalog.filter { !preferences.visible.contains($0) } }
	private let binder = ObservationBinder<[SidebarSelection]>()

	init(preferences: BottomTabs = .shared) {
		self.preferences = preferences
		super.init(style: .insetGrouped)
	}

	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.isEditing = true
		tableView.allowsSelectionDuringEditing = true
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		binder.start(derive: { [preferences] in preferences.visible }, apply: { [weak self] _, _ in
			self?.tableView.reloadData()
		})
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		binder.stop()
	}

	func tearDown() { binder.stop() }

	override func numberOfSections(in tableView: UITableView) -> Int { 3 }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		switch section {
		case 0: preferences.visible.count
		case 1: available.count
		default: 1
		}
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		switch section {
		case 0: String(localized: "Visible Tabs")
		case 1: String(localized: "Available Tabs")
		default: nil
		}
	}

	override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
		section == 0 ? String(localized: "Show 3 to 5 tabs. Home and Mine are required.") : nil
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let cell = UITableViewCell()
		var content = UIListContentConfiguration.cell()
		if path.section == 2 {
			content.text = String(localized: "Restore Defaults")
			content.textProperties.color = .biliAccent
			cell.accessibilityTraits.insert(.button)
		} else {
			let item = path.section == 0 ? preferences.visible[path.row] : available[path.row]
			content.text = item.tabTitle
			content.image = UIImage(systemName: item.tabSymbol)
			content.imageProperties.tintColor = .biliAccent
			cell.showsReorderControl = path.section == 0
			cell.selectionStyle = .none
			cell.accessibilityIdentifier = "bottomTabs." + item.tabID
		}
		cell.contentConfiguration = content
		return cell
	}

	override func tableView(_ tableView: UITableView, editingStyleForRowAt path: IndexPath) -> UITableViewCell.EditingStyle {
		let items = preferences.visible
		if path.section == 1 { return items.count < 5 ? .insert : .none }
		guard path.section == 0, items.count > 3,
			  items[path.row] != .tab(.home), items[path.row] != .tab(.mine) else { return .none }
		return .delete
	}

	override func tableView(_ tableView: UITableView, commit style: UITableViewCell.EditingStyle, forRowAt path: IndexPath) {
		var items = preferences.visible
		if style == .delete, path.section == 0, items.indices.contains(path.row) {
			items.remove(at: path.row)
		} else if style == .insert, path.section == 1, available.indices.contains(path.row) {
			items.insert(available[path.row], at: items.last == .tab(.search) ? items.count - 1 : items.count)
		}
		preferences.save(items)
	}

	override func tableView(_ tableView: UITableView, canMoveRowAt path: IndexPath) -> Bool { path.section == 0 }

	override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath,
							toProposedIndexPath target: IndexPath) -> IndexPath {
		target.section == 0 ? target : IndexPath(row: preferences.visible.count - 1, section: 0)
	}

	override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to target: IndexPath) {
		var items = preferences.visible
		guard source.section == 0, target.section == 0, items.indices.contains(source.row),
			  items.indices.contains(target.row) else { return }
		let moved = items.remove(at: source.row)
		items.insert(moved, at: target.row)
		preferences.save(items)
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: true)
		if path.section == 2 { preferences.save(BottomTabs.standard) }
	}
}

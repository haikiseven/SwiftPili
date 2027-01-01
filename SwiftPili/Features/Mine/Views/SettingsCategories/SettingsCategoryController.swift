import Observation
import UIKit

enum SettingsDetail: Hashable {
	case quality(QualityPreference)
	case gridLayout, duoCoverPlayer, colors, bottomTabs, channels, equalizer, enhancement, danmaku, subtitles, sponsorBlock
	case localFilter, aiFilter, commentCheck, blocked, cdn, reports, experiments, wizard, backup, about, tvCompanion
}

enum SettingsScreen: Equatable {
	case category(SettingsCategory), picker(QualityPreference)

	var title: String {
		switch self {
		case .category(let category): category.localizedTitle
		case .picker(let preference): preference.title
		}
	}
}

@MainActor
struct SettingsFormRow {
	enum Control {
		case link(SettingsDetail)
		case toggle(Bool, (Bool) -> Void)
		case menu([SettingsMenuChoice])
		case choice(Bool, () -> Void)
		case destructive(() -> Void)
		case text
	}

	let title: String
	let symbol: String?
	let value: String?
	let enabled: Bool
	let control: Control

	init(_ title: String, _ symbol: String? = nil, value: String? = nil, enabled: Bool = true, _ control: Control) {
		self.title = title
		self.symbol = symbol
		self.value = value
		self.enabled = enabled
		self.control = control
	}

	static func menu<T: Equatable>(_ title: String, _ symbol: String, values: [T], selected: T,
								   label: (T) -> String, enabled: Bool = true, set: @escaping (T) -> Void) -> Self {
		let choices = values.map { value in
			SettingsMenuChoice(label: label(value), selected: value == selected, enabled: enabled) { set(value) }
		}
		return Self(title, symbol, value: label(selected), enabled: enabled, .menu(choices))
	}

	static func preference(_ title: String, _ symbol: String, key: String, fallback: Bool = false,
						   enabled: Bool = true, changed: @escaping (Bool) -> Void = { _ in }) -> Self {
		let current = UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
		return Self(title, symbol, enabled: enabled, .toggle(current) { value in
			UserDefaults.standard.set(value, forKey: key)
			changed(value)
		})
	}

	static func onOff(_ value: Bool) -> String { value ? String(localized: "On") : String(localized: "Off") }

	func sameControlKind(as other: Self) -> Bool {
		switch (control, other.control) {
		case (.link, .link), (.toggle, .toggle), (.menu, .menu),
			 (.choice, .choice), (.destructive, .destructive), (.text, .text):
			return true
		default:
			return false
		}
	}

	func matchesPresentation(of other: Self) -> Bool {
		guard title == other.title, value == other.value, symbol == other.symbol, enabled == other.enabled else { return false }
		switch (control, other.control) {
		case let (.toggle(lhs, _), .toggle(rhs, _)), let (.choice(lhs, _), .choice(rhs, _)): return lhs == rhs
		case let (.link(lhs), .link(rhs)): return lhs == rhs
		case let (.menu(lhs), .menu(rhs)):
			return lhs.elementsEqual(rhs) { $0.label == $1.label && $0.selected == $1.selected && $0.enabled == $1.enabled }
		case (.text, .text), (.destructive, .destructive): return true
		default: return false
		}
	}
}

@MainActor
struct SettingsFormSection {
	let title: String?
	let footer: String?
	let rows: [SettingsFormRow]

	init(_ title: String?, footer: String? = nil, _ rows: [SettingsFormRow]) {
		self.title = title
		self.footer = footer
		self.rows = rows
	}
}

@MainActor
final class SettingsCategoryController: UITableViewController {
	let screen: SettingsScreen
	let experiments = ExperimentalSettingsStore.shared
	var onOpen: ((SettingsDetail) -> Void)?
	private(set) var sections: [SettingsFormSection] = []
	private var revision = 0
	private let menuUpdates = SettingsMenuUpdates()
	private let stateBinder = ObservationBinder<[SettingsFormSection]>()
	private var pendingReload: (skipUnchanged: Bool, toggledPath: IndexPath?) = (false, nil)
	private var skipNextAppearReload = false
	private var retired = false
	private var refreshTask: Task<Void, Never>?
	private var cacheTask: Task<Void, Never>?
	private(set) var clearingCache = false
	private(set) var cacheSize = "…"
	private let sheet = PageNavigationSheet()

	init(screen: SettingsScreen) {
		self.screen = screen
		super.init(style: .insetGrouped)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout { [weak self] in self?.reload() }
		title = screen.title
		tableView.backgroundColor = .systemGroupedBackground
		SettingsHubMenuCell.register(in: tableView)
		tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
		tableView.register(SettingsToggleCell.self, forCellReuseIdentifier: SettingsToggleCell.identifier)
		NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
			name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
		reload()
		skipNextAppearReload = true
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		if skipNextAppearReload {
			skipNextAppearReload = false
			if stateBinder.isSuspended { stateBinder.resume(forceApply: false) }
		} else if stateBinder.isSuspended {
			pendingReload = (true, nil)
			stateBinder.resume(forceApply: true)
		} else {
			reload(skipUnchanged: true)
		}
		switch screen {
		case .category(.networkStorage): measureCache()
		case .category(.communityPrivacy):
			refreshTask?.cancel()
			refreshTask = Task {
				guard !Task.isCancelled else { return }
				await HistoryPrivacyStore.shared.syncFromCloud()
			}
		default: break
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if sheet.root == nil { stateBinder.suspend() }
		refreshTask?.cancel()
		if !clearingCache { cacheTask?.cancel() }
	}

	func tearDown() {
		retired = true
		stateBinder.stop()
		menuUpdates.reset()
		onOpen = nil
		refreshTask?.cancel()
		cacheTask?.cancel()
		NotificationCenter.default.removeObserver(self)
		sheet.dismiss(animated: false)
		sections = []
	}

	@objc nonisolated private func defaultsChanged() {
		Task { @MainActor [weak self] in
			guard let self, viewIfLoaded?.window != nil else { return }
			reload(skipUnchanged: true)
		}
	}

	private func build() -> [SettingsFormSection] {
		switch screen {
		case .category(.appearanceLayout): appearanceSections()
		case .category(.playbackBehavior): playbackSections()
		case .category(.mediaAudio): mediaAudioSections()
		case .category(.communityPrivacy): communitySections()
		case .category(.networkStorage): networkSections()
		case .category(.diagnosticsAbout): diagnosticsSections()
		case .picker(let preference): [SettingsFormSection(nil, preference.choices)]
		}
	}

	private func reload(skipUnchanged: Bool = false, preserveToggleAt toggledPath: IndexPath? = nil) {
		guard !retired else { return }
		if menuUpdates.deferIfPresented({ [weak self] in self?.reload(skipUnchanged: true) }) { return }
		pendingReload = (skipUnchanged, toggledPath)
		if stateBinder.isActive {
			if stateBinder.isSuspended {
				stateBinder.resume(forceApply: true)
			} else {
				stateBinder.invalidate(forceApply: true)
			}
		} else {
			stateBinder.start(derive: { [weak self] in
				guard let self, !self.retired else { return [] }
				return self.build()
			}, apply: { [weak self] rebuilt, _ in
				self?.applyBuiltSections(rebuilt)
			})
		}
	}

	private func applyBuiltSections(_ rebuilt: [SettingsFormSection]) {
		guard !retired else { return }
		let (skipUnchanged, toggledPath) = pendingReload
		pendingReload = (true, nil)
		if menuUpdates.deferIfPresented({ [weak self] in self?.reload(skipUnchanged: true) }) { return }
		let previous = sections
		if skipUnchanged, previous.elementsEqual(rebuilt, by: { lhs, rhs in
			lhs.title == rhs.title && lhs.footer == rhs.footer
				&& lhs.rows.elementsEqual(rhs.rows) { $0.matchesPresentation(of: $1) }
		}) { return }

		let sameStructure = previous.count == rebuilt.count && zip(previous, rebuilt).allSatisfy { lhs, rhs in
			lhs.title == rhs.title && lhs.footer == rhs.footer
				&& lhs.rows.count == rhs.rows.count
				&& zip(lhs.rows, rhs.rows).allSatisfy { $0.sameControlKind(as: $1) }
		}
		sections = rebuilt
		if let toggledPath, sameStructure {
			var pathsToReconfigure: [IndexPath] = []
			for (secIdx, section) in rebuilt.enumerated() {
				for (rowIdx, row) in section.rows.enumerated() {
					let path = IndexPath(row: rowIdx, section: secIdx)
					if path == toggledPath {
						if let toggleCell = tableView.cellForRow(at: path) as? SettingsToggleCell {
							configureToggleCell(toggleCell, row: row, at: path, animatedSwitch: true)
						}
					} else if !previous[secIdx].rows[rowIdx].matchesPresentation(of: row) {
						pathsToReconfigure.append(path)
					}
				}
			}
			if !pathsToReconfigure.isEmpty {
				tableView.reconfigureRows(at: pathsToReconfigure)
			}
		} else {
			revision &+= 1
			tableView.reloadData()
		}
	}

	func measureCache(clear: Bool = false) {
		guard !retired, !clearingCache else { return }
		cacheTask?.cancel()
		clearingCache = clear
		if clear { reload() }
		cacheTask = Task { [weak self] in
			if clear { await CacheManager.clearAll() }
			guard !Task.isCancelled else { return }
			let size = await CacheManager.currentDiskUsage()
			guard let self, !Task.isCancelled, !retired else { return }
			clearingCache = false
			cacheSize = CacheManager.format(size)
			reload()
		}
	}

	func confirmCacheClear() {
		guard !retired, !clearingCache, presentedViewController == nil else { return }
		let alert = UIAlertController(title: String(localized: "Clear all cached images and data?"), message: nil, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		alert.addAction(UIAlertAction(title: String(localized: "Clear Cache"), style: .destructive) { [weak self] _ in
			self?.measureCache(clear: true)
		})
		present(alert, animated: true)
	}

	override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
	override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let row = sections[path.section].rows[path.row]
		if case .menu(let choices) = row.control {
			let cell = SettingsHubMenuCell.dequeue(from: tableView, at: path)
			let config = SettingsHubMenuCell.content(
				title: row.title, symbol: row.symbol, tint: .biliAccent, value: row.value
			)
			cell.configure(config, choices: choices, updates: menuUpdates,
						   enabled: row.enabled) { [weak self, revision] choice in
				guard let self, !retired, self.revision == revision, !choice.selected else { return false }
				choice.select()
				reload()
				return true
			}
			return cell
		}
		if case .toggle = row.control {
			guard let cell = tableView.dequeueReusableCell(
				withIdentifier: SettingsToggleCell.identifier, for: path
			) as? SettingsToggleCell else {
				preconditionFailure("Unexpected settings toggle cell registration")
			}
			configureToggleCell(cell, row: row, at: path, animatedSwitch: false)
			return cell
		}
		let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: path)
		cell.accessoryView = nil
		cell.accessoryType = .none
		cell.selectionStyle = .default
		cell.accessibilityTraits.remove(.selected)
		var config = UIListContentConfiguration.valueCell()
		config.text = row.title
		config.image = row.symbol.flatMap { UIImage(systemName: $0) }
		config.imageProperties.tintColor = .biliAccent
		config.textProperties.numberOfLines = 0
		config.secondaryTextProperties.numberOfLines = 0
		config.secondaryText = row.value
		cell.isUserInteractionEnabled = row.enabled
		cell.contentView.alpha = row.enabled ? 1 : 0.5
		switch row.control {
		case .link: cell.accessoryType = .disclosureIndicator
		case .choice(let selected, _):
			config.prefersSideBySideTextAndSecondaryText = false
			if selected {
				cell.accessoryType = .checkmark
				cell.accessibilityTraits.insert(.selected)
			}
		case .destructive:
			config.textProperties.color = .systemRed
			config.imageProperties.tintColor = .systemRed
		case .text, .menu, .toggle: cell.selectionStyle = .none
		}
		cell.contentConfiguration = config
		return cell
	}

	private func configureToggleCell(_ cell: SettingsToggleCell, row: SettingsFormRow, at path: IndexPath, animatedSwitch: Bool) {
		guard case .toggle(let value, _) = row.control else { return }
		var config = UIListContentConfiguration.valueCell()
		config.text = row.title
		config.image = row.symbol.flatMap { UIImage(systemName: $0) }
		config.imageProperties.tintColor = .biliAccent
		config.textProperties.numberOfLines = 0
		config.secondaryTextProperties.numberOfLines = 0
		config.secondaryText = row.value
		cell.contentConfiguration = config
		cell.isUserInteractionEnabled = row.enabled
		cell.contentView.alpha = row.enabled ? 1 : 0.5
		cell.configureSwitch(isOn: value, isEnabled: row.enabled, title: row.title, animated: animatedSwitch) {
			[weak self, revision] isOn in
			guard let self, !self.retired, revision == self.revision,
				  self.sections.indices.contains(path.section),
				  self.sections[path.section].rows.indices.contains(path.row) else { return }
			let currentRow = self.sections[path.section].rows[path.row]
			guard currentRow.enabled, case .toggle(_, let currentSet) = currentRow.control else { return }
			currentSet(isOn)
			self.reload(preserveToggleAt: path)
		}
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: true)
		guard !retired, sections.indices.contains(path.section), sections[path.section].rows.indices.contains(path.row) else { return }
		let row = sections[path.section].rows[path.row]
		guard row.enabled else { return }
		switch row.control {
		case .link(.wizard):
			let wizard = SetupWizardPageController()
			wizard.onDismiss = { [weak self, weak wizard] in
				guard let self, let wizard, self.sheet.root === wizard else { return }
				self.sheet.dismiss()
			}
			sheet.present(wizard, from: self, form: false, detents: [.large()]) { [weak wizard] in
				wizard?.tearDown()
			}
		case .link(.channels):
			let editor = HomeChannelEditor()
			editor.onDone = { [weak self, weak editor] in
				guard let self, let editor, self.sheet.root === editor else { return }
				self.sheet.dismiss()
			}
			sheet.present(editor, from: self, detents: [.large()]) { [weak self] in self?.reload() }
		case .link(.tvCompanion):
			let companion = TVCompanionPairingSheet()
			companion.onDismiss = { [weak self, weak companion] in
				guard let self, let companion, self.sheet.root === companion else { return }
				self.sheet.dismiss()
			}
			sheet.present(companion, from: self, detents: [.large()]) { [weak companion] in
				companion?.tearDown()
			}
		case .link(let target): onOpen?(target)
		case .destructive(let perform): perform()
		case .choice(_, let select): select(); reload()
		default: break
		}
	}
}

@MainActor
private final class SettingsToggleCell: UITableViewCell {
	static let identifier = "SettingsToggleCell"
	private let toggle = UISwitch()
	private var onToggle: ((Bool) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		selectionStyle = .none
		toggle.addTarget(self, action: #selector(handleToggle), for: .valueChanged)
		accessoryView = toggle
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configureSwitch(isOn: Bool, isEnabled: Bool, title: String, animated: Bool, onToggle: @escaping (Bool) -> Void) {
		self.onToggle = onToggle
		toggle.isEnabled = isEnabled
		toggle.onTintColor = .biliAccent
		toggle.accessibilityLabel = title
		if toggle.isOn != isOn {
			toggle.setOn(isOn, animated: animated)
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onToggle = nil
	}

	@objc private func handleToggle() {
		onToggle?(toggle.isOn)
	}
}

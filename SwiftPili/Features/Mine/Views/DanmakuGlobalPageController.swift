import UIKit

@MainActor
final class DanmakuGlobalPageController: UITableViewController, UITextFieldDelegate {
	typealias Prefs = DanmakuRenderPreferences
	private enum Section: Int, CaseIterable { case master, display, keywords, senders, cloud }

	private let defaults: UserDefaults
	private let prune: @MainActor (String) -> Void
	let cloud: DanmakuGlobalCloud
	private let sheet = PageNavigationSheet()
	private weak var confirmation: UIAlertController?
	private var active = false
	private var retired = false
	private var enabled = false
	private var prefs: Prefs = .default
	private var senderCell: (hashes: [String], width: CGFloat, cell: UITableViewCell)?
	private let master = UISwitch()
	private let interactiveCards = UISwitch()
	private let smartMask = UISwitch()
	private let overlap = UISwitch()
	let keyword = UITextField()
	private let add = UIButton(type: .system)
	private lazy var input = DanmakuGlobalCell(DanmakuGlobalCell.stack([keyword, add]))
	private lazy var types = DanmakuGlobalChoices(String(localized: "Types"), symbol: "line.3.horizontal",
		titles: [String(localized: "Scroll"), String(localized: "Top Position"), String(localized: "Bottom")],
		icons: ["arrow.left.and.right", "arrow.up", "arrow.down"]) { [weak self] index in
			guard let self else { return }
			let keys = [Prefs.showScrollKey, Prefs.showTopKey, Prefs.showBottomKey]
			let current = Prefs.load(defaults)
			write(![current.showsScroll, current.showsTop, current.showsBottom][index], key: keys[index])
		}
	private lazy var area = DanmakuGlobalChoices(String(localized: "Display Area"), symbol: "rectangle.split.1x2",
		titles: DanmakuAreaPreset.allCases.map(\.globalTitle)) { [weak self] in
			self?.write(DanmakuAreaPreset.allCases[$0].fraction, key: Prefs.displayAreaKey)
		}
	private lazy var speed = DanmakuGlobalChoices(String(localized: "Danmaku Speed"), symbol: "hare",
		titles: DanmakuSpeedPreset.allCases.map(\.globalTitle)) { [weak self] in
			self?.write(DanmakuSpeedPreset.allCases[$0].scrollLifetime, key: Prefs.scrollLifetimeKey)
		}
	private lazy var opacity = DanmakuGlobalStepper(String(localized: "Opacity"), symbol: "circle.lefthalf.filled",
		range: Prefs.opacityRange, step: 0.05) { [weak self] in self?.write($0, key: Prefs.opacityKey) }
	private lazy var inline = DanmakuGlobalStepper(String(localized: "Font Size"), symbol: "textformat.size",
		range: Prefs.fontScaleRange, step: 0.1) { [weak self] value in
			guard let self, canEdit else { return }
			Prefs.setInlineFontScale(value, in: defaults)
			syncPreferences()
		}
	private lazy var fullscreen = DanmakuGlobalStepper(String(localized: "Fullscreen Font Size"),
		symbol: "arrow.up.left.and.arrow.down.right", range: Prefs.fontScaleRange, step: 0.1) { [weak self] in
			self?.write($0, key: Prefs.fullscreenFontScaleKey)
		}
	private lazy var masterCell = toggle(master, String(localized: "Show Danmaku"), "bubble.left.and.text.bubble.right", DanmakuFeatureGate.defaultsKey)
	private lazy var interactiveCardsCell = toggle(interactiveCards, String(localized: "Interactive Polls & Ratings"), "chart.bar.xaxis", Prefs.interactiveCardsKey)
	private lazy var display: [UITableViewCell] = [types, area, speed, opacity, inline, fullscreen,
		toggle(smartMask, String(localized: "Smart Anti-Occlusion"), "person.crop.rectangle", Prefs.smartMaskKey),
		toggle(overlap, String(localized: "Keep Subtitles Clear"), "captions.bubble", Prefs.avoidOverlapKey)]

	init(defaults: UserDefaults = .standard, client: DanmakuGlobalCloud.Client = .init(),
		 prune: @escaping @MainActor (String) -> Void = { DanmakuTapCoordinator.shared.pruneMatchingKeyword($0) }) {
		self.defaults = defaults
		self.prune = prune
		cloud = DanmakuGlobalCloud(defaults: defaults, client: client)
		super.init(style: .insetGrouped)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.backgroundColor = .systemGroupedBackground
		tableView.tintColor = .biliAccent
		tableView.sectionHeaderHeight = UITableView.automaticDimension
		tableView.estimatedSectionHeaderHeight = 40
		tableView.keyboardDismissMode = .interactive
		let control = UIRefreshControl()
		control.addTarget(self, action: #selector(refresh), for: .valueChanged)
		refreshControl = control
		keyword.placeholder = String(localized: "Blocked Keywords")
		keyword.autocapitalizationType = .none
		keyword.returnKeyType = .done
		keyword.delegate = self
		keyword.addTarget(self, action: #selector(draftChanged), for: .editingChanged)
		add.setTitle(String(localized: "Add"), for: .normal)
		add.setContentCompressionResistancePriority(.required, for: .horizontal)
		add.addTarget(self, action: #selector(addKeyword), for: .touchUpInside)
		draftChanged()
		cloud.changed = { [weak self] in self?.cloudChanged() }
		cloud.didAdd = { [weak self] kind, value in
			guard let self else { return }
			if kind == .keyword { saveKeyword(value) } else { commitFilters() }
			if defaults === UserDefaults.standard {
				AppNoticeCenter.shared.show(String(localized: "Cloud filter rule added"), style: .success)
			}
		}
		cloud.didDelete = { [weak self] success in
			guard let self else { return }
			if success { commitFilters() }
			guard defaults === UserDefaults.standard else { return }
			if success {
				AppNoticeCenter.shared.show(String(localized: "Cloud filter rule deleted"), style: .success)
			} else {
				AppNoticeCenter.shared.showError(String(localized: "Failed to delete cloud filter rule"))
			}
		}
		NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
			name: UserDefaults.didChangeNotification, object: defaults)
		NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
			name: .danmakuPreferencesCommit, object: nil)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		active = true
		syncPreferences()
		syncAccount()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if sheet.root == nil { deactivate() }
	}

	private func deactivate() {
		active = false
		cloud.reset()
		if isViewLoaded { tableView.reloadData() }
		refreshControl?.endRefreshing()
		confirmation?.dismiss(animated: false)
		sheet.dismiss(animated: false)
	}

	func tearDown() {
		retired = true
		NotificationCenter.default.removeObserver(self)
		deactivate()
	}

	private var canEdit: Bool { active && enabled && DanmakuFeatureGate.isEnabled(defaults) }

	@objc nonisolated private func preferencesChanged() {
		Task { @MainActor [weak self] in self?.syncPreferences() }
	}

	func syncAccount() {
		guard active else { return }
		cloud.sync()
	}

	func syncPreferences() {
		guard active else { return }
		let previous = prefs
		let wasEnabled = enabled
		enabled = DanmakuFeatureGate.isEnabled(defaults)
		master.isOn = enabled
		interactiveCards.isOn = Prefs.interactiveCardsEnabled(defaults)
		prefs = Prefs.load(defaults)
		smartMask.isOn = Prefs.smartMaskEnabled(defaults)
		overlap.isOn = prefs.avoidsOverlap
		if enabled && (!wasEnabled || previous != prefs) {
			types.update([prefs.showsScroll, prefs.showsTop, prefs.showsBottom])
			let matched = DanmakuAreaPreset.matching(prefs.displayArea)
			area.update(DanmakuAreaPreset.allCases.map { $0 == matched },
						custom: matched == nil ? "\(Int((prefs.displayArea * 100).rounded()))%" : nil)
			speed.update(DanmakuSpeedPreset.allCases.map { $0 == DanmakuSpeedPreset.nearest(for: prefs.scrollLifetime) })
			opacity.update(prefs.opacity)
			inline.update(prefs.fontScale)
			fullscreen.update(prefs.fullscreenFontScale)
		}
		if wasEnabled != enabled {
			if !enabled {
				sheet.dismiss(animated: false)
				confirmation?.dismiss(animated: false)
				keyword.resignFirstResponder()
			}
			tableView.reloadData()
			syncAccount()
		} else if enabled {
			var sections = IndexSet()
			if previous.blockedKeywords != prefs.blockedKeywords { sections.insert(Section.keywords.rawValue) }
			if previous.blockedSenderHashes != prefs.blockedSenderHashes { sections.insert(Section.senders.rawValue) }
			if !sections.isEmpty { tableView.reloadSections(sections, with: .none) }
		}
	}

	private func write(_ value: Any, key: String) {
		guard active, key == DanmakuFeatureGate.defaultsKey || key == Prefs.interactiveCardsKey || canEdit else { return }
		defaults.set(value, forKey: key)
		syncPreferences()
	}

	private func toggle(_ control: UISwitch, _ title: String, _ symbol: String, _ key: String) -> UITableViewCell {
		let cell = DanmakuGlobalCell(DanmakuGlobalCell.heading(title, symbol))
		control.onTintColor = .biliAccent
		control.accessibilityLabel = title
		control.addAction(UIAction { [weak self, weak control] _ in
			if let control { self?.write(control.isOn, key: key) }
		}, for: .valueChanged)
		cell.accessoryView = control
		return cell
	}

	@objc private func draftChanged() {
		add.isEnabled = keyword.markedTextRange == nil && keyword.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
	}

	func textFieldShouldReturn(_ textField: UITextField) -> Bool {
		addKeyword()
		return true
	}

	@objc private func addKeyword() {
		guard canEdit, keyword.markedTextRange == nil,
			  let value = keyword.text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
		keyword.text = ""
		draftChanged()
		saveKeyword(value)
	}

	private func saveKeyword(_ value: String) {
		Prefs.addBlockedKeyword(value, in: defaults)
		prune(value)
		syncPreferences()
	}

	private func commitFilters() {
		if defaults === UserDefaults.standard {
			NotificationCenter.default.post(name: .danmakuPreferencesCommit, object: nil)
		}
		syncPreferences()
	}

	private func confirmClear(from button: UIButton) {
		guard canEdit, presentedViewController == nil else { return }
		let dialog = UIAlertController(title: String(localized: "Clear all blocked danmaku senders?"),
									  message: nil, preferredStyle: .actionSheet)
		dialog.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		dialog.addAction(UIAlertAction(title: String(localized: "Clear All"), style: .destructive) { [weak self] _ in
			guard let self, canEdit else { return }
			Prefs.clearBlockedSenderHashes(in: defaults)
			syncPreferences()
		})
		dialog.popoverPresentationController?.sourceView = button
		dialog.popoverPresentationController?.sourceRect = button.bounds
		confirmation = dialog
		present(dialog, animated: true)
	}

	private func cloudChanged() {
		guard active else { return }
		if cloud.loadTask == nil { refreshControl?.endRefreshing() }
		if let editor = sheet.root as? DanmakuGlobalRuleEditor {
			if cloud.admits(editor.account) { editor.refresh() } else { sheet.dismiss(animated: false) }
		}
		if enabled { tableView.reloadSections(IndexSet(integer: Section.cloud.rawValue), with: .none) }
	}

	@objc private func refresh() {
		syncAccount()
		cloud.refresh()
		if cloud.loadTask == nil { refreshControl?.endRefreshing() }
	}

	override func numberOfSections(in tableView: UITableView) -> Int { enabled ? Section.allCases.count : 1 }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		switch Section(rawValue: section) {
		case .master: 2
		case .senders: 1
		case .display: display.count
		case .keywords: 1 + prefs.blockedKeywords.count
		case .cloud: cloud.source == nil ? 1 : 1 + max(1, cloud.rules.count)
		case nil: 0
		}
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		switch Section(rawValue: section) {
		case .display: String(localized: "Display")
		case .keywords: String(localized: "Blocked Keywords")
		default: nil
		}
	}

	override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
		let sender = section == Section.senders.rawValue
		guard sender || section == Section.cloud.rawValue else { return nil }
		let title = sender ? String(localized: "Blocked Senders") : String(localized: "Cloud Danmaku Filters")
		let count = sender ? prefs.blockedSenderHashes.count : cloud.rules.count
		let label = DanmakuGlobalCell.label(title + (count > 0 ? " (\(count))" : ""), .footnote, color: .secondaryLabel)
		label.accessibilityTraits.insert(.header)
		let header = DanmakuGlobalCell.stack([label])
		header.isLayoutMarginsRelativeArrangement = true
		header.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 5, trailing: 16)
		if sender && count > 0 {
			let button = UIButton(type: .system)
			button.setTitle(String(localized: "Clear All"), for: .normal)
			button.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
			button.tintColor = .systemRed
			button.addAction(UIAction { [weak self, weak button] _ in
				if let button { self?.confirmClear(from: button) }
			}, for: .touchUpInside)
			header.addArrangedSubview(button)
		} else if !sender, cloud.source != nil {
			if cloud.loadTask != nil {
				let spinner = UIActivityIndicatorView(style: .medium)
				spinner.startAnimating()
				header.addArrangedSubview(spinner)
			} else {
				let button = UIButton(type: .system)
				button.setImage(UIImage(systemName: "arrow.clockwise"), for: .normal)
				button.accessibilityLabel = String(localized: "Refresh Cloud Filters")
				button.addTarget(self, action: #selector(refresh), for: .touchUpInside)
				header.addArrangedSubview(button)
			}
		}
		return header
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		switch Section(rawValue: path.section) {
		case .master: return path.row == 0 ? masterCell : interactiveCardsCell
		case .display: return display[path.row]
		case .keywords:
			if path.row == 0 { return input }
			let cell = tableView.dequeueReusableCell(withIdentifier: "keyword") ?? UITableViewCell(style: .default, reuseIdentifier: "keyword")
			var content = cell.defaultContentConfiguration()
			content.text = prefs.blockedKeywords[path.row - 1]
			content.textProperties.numberOfLines = 0
			cell.contentConfiguration = content
			cell.selectionStyle = .none
			return cell
		case .senders:
			guard !prefs.blockedSenderHashes.isEmpty else {
				return DanmakuGlobalCell(DanmakuGlobalCell.label(String(localized: "Tap any danmaku in the player to block its sender."), .footnote, color: .secondaryLabel))
			}
			let hashes = prefs.blockedSenderHashes
			let width = tableView.bounds.width
			if let senderCell, senderCell.hashes == hashes, senderCell.width == width { return senderCell.cell }
			let grid = DanmakuGlobalSenderGrid(hashes, width: width - 72) { [weak self] hash in
				guard let self, canEdit else { return }
				Prefs.removeBlockedSenderHash(hash, in: defaults)
				syncPreferences()
			}
			let cell = DanmakuGlobalCell(grid)
			senderCell = (hashes, width, cell)
			return cell
		case .cloud: return cloudCell(path.row)
		case nil: preconditionFailure("Unexpected danmaku section")
		}
	}

	private func cloudCell(_ row: Int) -> UITableViewCell {
		guard cloud.source != nil else {
			let text = String(localized: "Sign in to sync and manage your Bilibili cloud danmaku filters.")
			let image = UIImageView(image: UIImage(systemName: "icloud"))
			image.tintColor = .secondaryLabel
			return DanmakuGlobalCell(DanmakuGlobalCell.stack([image, DanmakuGlobalCell.label(text, .footnote, color: .secondaryLabel)]))
		}
		if row == 0 {
			let cell = UITableViewCell()
			var content = cell.defaultContentConfiguration()
			content.text = String(localized: "Add Cloud Filter Rule")
			content.textProperties.color = .biliAccent
			content.image = UIImage(systemName: "plus.circle")
			content.imageProperties.tintColor = .biliAccent
			cell.contentConfiguration = content
			cell.accessibilityTraits.insert(.button)
			return cell
		}
		if cloud.initialLoad {
			let spinner = UIActivityIndicatorView(style: .medium)
			spinner.startAnimating()
			return DanmakuGlobalCell(spinner)
		}
		if cloud.rules.isEmpty {
			let text = DanmakuGlobalCell.label(cloud.failure ?? String(localized: "No Cloud Filter Rules"), .footnote, color: .secondaryLabel)
			guard cloud.failure != nil else { return DanmakuGlobalCell(text) }
			let retry = UIButton(type: .system)
			retry.setTitle(String(localized: "Retry"), for: .normal)
			retry.contentHorizontalAlignment = .leading
			retry.addTarget(self, action: #selector(refresh), for: .touchUpInside)
			return DanmakuGlobalCell(DanmakuGlobalCell.stack([text, retry], vertical: true))
		}
		let cell = tableView.dequeueReusableCell(withIdentifier: "rule") as? DanmakuGlobalRuleCell ?? DanmakuGlobalRuleCell()
		cell.configure(cloud.rules[row - 1])
		return cell
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: true)
		guard path == IndexPath(row: 0, section: Section.cloud.rawValue), canEdit,
			  let account = cloud.source, cloud.admits(account) else { return }
		let editor = DanmakuGlobalRuleEditor(cloud: cloud, account: account) { [weak self] in self?.sheet.dismiss() }
		sheet.present(editor, from: self, detents: [.custom { min(300, $0.maximumDetentValue) }, .medium()]) { [weak editor] in
			editor?.tearDown()
		}
	}

	override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
		guard canEdit, path.row > 0 else { return nil }
		let index = path.row - 1
		let remove: () -> Bool
		switch Section(rawValue: path.section) {
		case .keywords where prefs.blockedKeywords.indices.contains(index):
			let value = prefs.blockedKeywords[index]
			remove = { [weak self] in
				guard let self, canEdit else { return false }
				var keywords = Prefs.load(defaults).blockedKeywords
				guard let current = keywords.firstIndex(of: value) else { return false }
				keywords.remove(at: current)
				defaults.set(keywords, forKey: Prefs.blockKeywordsKey)
				commitFilters()
				return true
			}
		case .cloud where cloud.rules.indices.contains(index):
			let rule = cloud.rules[index]
			guard let account = cloud.source, rule.id > 0 else { return nil }
			remove = { [weak self] in self?.cloud.delete(rule, for: account) != nil }
		default: return nil
		}
		let action = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { _, _, done in done(remove()) }
		return UISwipeActionsConfiguration(actions: [action])
	}
}

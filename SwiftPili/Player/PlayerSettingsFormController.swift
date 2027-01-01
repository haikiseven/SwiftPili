import Observation
import UIKit

@MainActor
enum PlayerDrawerNavigation {
	struct OverlayHeader {
		let container: UIStackView
		let titleLabel: UILabel
		let closeButton: ContentActionButton
	}

	static func makeOverlayHeader(
		title: String?,
		trailing: [UIView] = [],
		showsDivider: Bool = true,
		onClose: @escaping () -> Void
	) -> OverlayHeader {
		let label = UILabel()
		label.text = title
		label.textColor = .white
		label.font = .preferredFont(forTextStyle: .headline)
		label.adjustsFontForContentSizeCategory = true
		label.accessibilityTraits.insert(.header)
		label.lineBreakMode = .byTruncatingMiddle
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		label.setContentHuggingPriority(.defaultLow, for: .horizontal)

		let close = ContentActionButton(type: .custom)
		NavigationButtonStyle.configureClose(close, overlay: true)
		close.addAction(UIAction { _ in onClose() }, for: .touchUpInside)

		let header = UIStackView(arrangedSubviews: [label] + trailing + [close])
		header.alignment = .center
		header.spacing = 0
		header.setCustomSpacing(8, after: label)
		header.isLayoutMarginsRelativeArrangement = true
		header.insetsLayoutMarginsFromSafeArea = false
		header.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)

		if showsDivider {
			let divider = UIView()
			divider.backgroundColor = .white.withAlphaComponent(0.12)
			divider.translatesAutoresizingMaskIntoConstraints = false
			header.addSubview(divider)
			NSLayoutConstraint.activate([
				divider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
				divider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
				divider.bottomAnchor.constraint(equalTo: header.bottomAnchor),
				AppDivider.constraint(for: divider)
			])
		}
		return OverlayHeader(container: header, titleLabel: label, closeButton: close)
	}

	static func make(root: UIViewController, overlay: Bool) -> UINavigationController {
		let navigation = UINavigationController(rootViewController: root)
		guard overlay else { return navigation }
		navigation.overrideUserInterfaceStyle = .dark
		navigation.view.backgroundColor = .clear
		let appearance = UINavigationBarAppearance()
		appearance.configureWithTransparentBackground()
		navigation.navigationBar.standardAppearance = appearance
		navigation.navigationBar.scrollEdgeAppearance = appearance
		navigation.navigationBar.compactAppearance = appearance
		navigation.navigationBar.compactScrollEdgeAppearance = appearance
		return navigation
	}
}

@MainActor
struct PlayerFormSection {
	var title: String?
	var footer: String?
	var rows: [PlayerFormRow]

	static func equalizer(player: PlayerViewModel, presentation: PlayerEqualizerPresentationIdentity? = nil,
						  access: ExperimentalAccessReceipt? = nil) -> [Self] {
		typealias EQ = PlayerEqualizerConfiguration
		typealias Display = PlayerEqualizerDisplay
		let current = player.equalizerConfiguration.normalized
		func update(_ edit: (inout EQ) -> Void) {
			var next = player.equalizerConfiguration.normalized
			edit(&next)
			player.updateEqualizer(next, presentation: presentation, access: access)
		}
		let presets = EQ.presets.map(\.id) + (current.presetID == "custom" ? ["custom"] : [])
		let bands = EQ.frequencies.enumerated().map { index, frequency in
			PlayerFormRow(title: Display.frequencyLabel(frequency), control: .adjustment(
				current.bandGains[index], -12...12, 0.5, stepper: false, Display.gainLabel
			) { gain in
				update {
					$0.bandGains[index] = gain
					$0.presetID = "custom"
				}
			})
		}
		return [
			Self(rows: [
				.init(title: String(localized: "Enable Equalizer"), control: .toggle(current.enabled) { enabled in
					update { $0.enabled = enabled }
				}),
				.init(title: String(localized: "Status"), control: .text(Display.statusLabel(player.equalizerStatus)))
			]),
			Self(title: String(localized: "Preset"), rows: [
				.menu(String(localized: "Preset"), values: presets, selected: current.presetID,
					  label: Display.presetLabel) { id in
					update { $0 = $0.selectingPreset(id) }
				}
			]),
			Self(title: String(localized: "Frequency Bands"), rows: bands),
			Self(title: String(localized: "Preamp"), rows: [
				.init(title: String(localized: "Automatic Headroom"), control: .text(Display.gainLabel(-current.autoHeadroom))),
				.init(title: String(localized: "Manual Attenuation"), control: .adjustment(
					current.userAttenuation, -12...0, 0.5, stepper: false, Display.gainLabel
				) { gain in update { $0.userAttenuation = gain } }),
				.init(title: String(localized: "Effective Preamp"), control: .text(Display.gainLabel(current.effectivePreamp)))
			]),
			Self(rows: [.init(title: String(localized: "Restore Defaults"), control: .button { update { $0 = .defaults } })])
		]
	}
}

@MainActor
struct PlayerFormRow {
	typealias Choice = SettingsMenuChoice

	enum Control {
		case text(String?, UIColor = .label)
		case toggle(Bool, (Bool) -> Void)
		case menu([Choice])
		case adjustment(Float, ClosedRange<Float>, Float, stepper: Bool, (Float) -> String, (Float) -> Void)
		case button(() -> Void)
		case track(selected: Bool, remove: (() -> Void)?, select: () -> Void)
		case progress(String?)
	}

	let title: String
	var symbol: String?
	var identifier: String?
	var enabled = true
	var sliderTicks: [Float] = []
	let control: Control

	var reuseIdentifier: String {
		if case .adjustment = control { return "adjustment" }
		if case .menu = control { return SettingsHubMenuCell.identifier }
		return "setting"
	}

	static func menu<Value: Equatable>(
		_ title: String, symbol: String? = nil, identifier: String? = nil,
		values: [Value], selected: Value, label: (Value) -> String,
		enabled: Bool = true, selectable: (Value) -> Bool = { _ in true },
		select: @escaping (Value) -> Void
	) -> Self {
		let choices = values.map { value in
			Choice(label: label(value), selected: value == selected, enabled: selectable(value)) { select(value) }
		}
		return Self(title: title, symbol: symbol, identifier: identifier, enabled: enabled, control: .menu(choices))
	}
}

class PlayerSettingsFormController: UITableViewController {
	private var sections: [PlayerFormSection] = []
	private var canEdit: () -> Bool = { false }
	private let menuUpdates = SettingsMenuUpdates()
	var onClose: (() -> Void)?

	func installNavigation(title: String, showsCancel: Bool) {
		self.title = title
		navigationItem.largeTitleDisplayMode = .never
		let item = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
		if showsCancel {
			navigationItem.leftBarButtonItem = item
		} else {
			navigationItem.rightBarButtonItem = item
		}
	}

	@objc private func close() { onClose?() }

	func makeLandscapeHeader(title: String) -> UIStackView {
		PlayerDrawerNavigation.makeOverlayHeader(title: title) { [weak self] in
			self?.close()
		}.container
	}

	init() { super.init(style: .insetGrouped) }
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.estimatedRowHeight = 58
		tableView.register(PlayerAdjustmentCell.self, forCellReuseIdentifier: "adjustment")
		tableView.register(PlayerSettingCell.self, forCellReuseIdentifier: "setting")
		SettingsHubMenuCell.register(in: tableView)
	}

	func configure(_ next: [PlayerFormSection], overlay: Bool, canEdit: @escaping () -> Bool) {
		self.canEdit = canEdit
		if menuUpdates.deferIfPresented({ [weak self] in
			self?.configure(next, overlay: overlay, canEdit: canEdit)
		}) { return }
		tableView.backgroundColor = overlay ? .clear : UINavigationController.readingSheetGroupedBackgroundColor
		if overlay {
			if tableView.tableHeaderView == nil {
				tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 8))
			}
		} else if tableView.tableHeaderView != nil {
			tableView.tableHeaderView = nil
		}
		let structureChanged = sections.map(\.title) != next.map(\.title)
			|| sections.map(\.footer) != next.map(\.footer)
			|| sections.map { $0.rows.map(\.title) } != next.map { $0.rows.map(\.title) }
			|| sections.map { $0.rows.map(\.reuseIdentifier) } != next.map { $0.rows.map(\.reuseIdentifier) }
		sections = next
		if structureChanged {
			tableView.reloadData()
		} else {
			// Don't replace a slider while a finger is tracking it.
			for path in tableView.indexPathsForVisibleRows ?? [] {
				if let cell = tableView.cellForRow(at: path) { configure(cell, at: path) }
			}
		}
	}

	private var equalizerRevision = 0
	private var reloadEqualizer: (() -> Void)?

	func observeEqualizer(overlay: Bool, admitted: @escaping () -> Bool,
						  onClose: @escaping () -> Void, rows: @escaping () -> [PlayerFormSection]) {
		equalizerRevision &+= 1
		let revision = equalizerRevision
		self.onClose = { [weak self] in
			guard let self, self.equalizerRevision == revision else { return }
			self.equalizerRevision &+= 1
			self.reloadEqualizer = nil
			self.onClose = nil
			onClose()
		}
		reloadEqualizer = { [weak self] in
			guard let self, self.equalizerRevision == revision else { return }
			let sections = withObservationTracking {
				admitted() ? rows() : nil
			} onChange: { [weak self] in
				Task { @MainActor in
					guard let self, self.equalizerRevision == revision else { return }
					self.reloadEqualizer?()
				}
			}
			guard let sections else {
				// Never mutate the presenting SwiftUI state during a representable update.
				self.canEdit = { false }
				self.tableView.isUserInteractionEnabled = false
				self.tableView.alpha = 0.5
				Task { @MainActor [weak self] in
					guard let self, self.equalizerRevision == revision else { return }
					if admitted() { self.reloadEqualizer?() } else { self.onClose?() }
				}
				return
			}
			self.tableView.isUserInteractionEnabled = true
			self.tableView.alpha = 1
			self.configure(sections, overlay: overlay) { [weak self] in
				self?.equalizerRevision == revision && admitted()
			}
		}
		reloadEqualizer?()
	}

	func detach() {
		menuUpdates.reset()
		equalizerRevision &+= 1
		reloadEqualizer = nil
		onClose = nil
		canEdit = { false }
		sections = []
		if isViewLoaded { tableView.reloadData() }
	}

	override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		sections[section].rows.count
	}
	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		sections[section].title
	}
	override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
		sections[section].footer
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let identifier = sections[path.section].rows[path.row].reuseIdentifier
		let cell = tableView.dequeueReusableCell(withIdentifier: identifier, for: path)
		configure(cell, at: path)
		return cell
	}

	private func configure(_ cell: UITableViewCell, at path: IndexPath) {
		let row = sections[path.section].rows[path.row]
		let editable = row.enabled && canEdit()
		let admitted = { [weak self, weak cell] in
			guard let self, let cell, self.sections.indices.contains(path.section),
				  self.sections[path.section].rows.indices.contains(path.row),
				  self.tableView.indexPath(for: cell) == path else { return false }
			return self.canEdit() && self.sections[path.section].rows[path.row].enabled
		}
		if case let .menu(choices) = row.control, let menu = cell as? SettingsHubMenuCell {
			var config = SettingsHubMenuCell.content(
				title: row.title, symbol: row.symbol, value: choices.first(where: \.selected)?.label
			)
			config.secondaryTextProperties.numberOfLines = 0
			menu.configure(config, choices: choices, updates: menuUpdates, enabled: editable,
						   identifier: row.identifier, order: .fixed) { choice in
				guard admitted() else { return false }
				choice.select()
				return true
			}
		} else if case let .adjustment(value, range, step, stepper, format, change) = row.control {
			(cell as? PlayerAdjustmentCell)?.configure(title: row.title, value: value, range: range,
				step: step, showsStepper: stepper, enabled: editable, format: format,
				ticks: row.sliderTicks, admitted: admitted, change: change)
		} else {
			(cell as? PlayerSettingCell)?.configure(row, editable: editable, admitted: admitted)
		}
	}
}

final class PlayerMoreFormController: UINavigationController, UIAdaptivePresentationControllerDelegate {
	static func sheetStyle(_ mode: AppearanceMode, windowStyle: UIUserInterfaceStyle) -> UIUserInterfaceStyle {
		switch mode {
		case .system: windowStyle
		case .light: .light
		case .dark: .dark
		}
	}

	private var finished: (() -> Void)?
	private var reloadForm: (() -> Void)?
	private var closing = false

	func show(from host: UIViewController, player: PlayerViewModel, panel: PlayerMorePanelController.Panel,
			  admitted: @escaping () -> Bool,
			  subtitlesPresented: @escaping (UUID, PlayerMoreFormController) -> Void,
			  finished: @escaping () -> Void) {
		self.finished = finished
		guard admitted(), let window = host.view.window else { finish(); return }
		let raw = UserDefaults.standard.string(forKey: AppearanceMode.storageKey)
		let baseStyle = Self.sheetStyle(raw.flatMap { AppearanceMode(rawValue: $0) } ?? .system,
										windowStyle: window.traitCollection.userInterfaceStyle)
		overrideUserInterfaceStyle = player.isFullscreen
			? baseStyle
			: DetailSurfacePolicy.resolvedInterfaceStyle(windowStyle: baseStyle)
		let close: () -> Void = { [weak self] in self?.requestClose() }
		let root: UIViewController
		let studio: Bool
		switch panel {
		case .subtitles:
			let form = PlayerSubtitleFormController(player: player, overlay: false)
			form.onClose = close
			root = form
			studio = false
		case .gif(let request):
			let session = VideoGIFCreatorSession(source: request.source, initialTime: request.initialTime,
												totalDuration: request.totalDuration, initialPreviewImage: request.initialPreviewImage)
			let page = GIFStudioController(session: session)
			page.close = close
			root = page
			studio = true
		case .equalizer(let request):
			root = makeForm(title: String(localized: "Equalizer"), cancel: true, close: close, admitted: admitted) {
				PlayerFormSection.equalizer(player: player, presentation: request.identity, access: request.access)
			}
			studio = false
		case .enhancement:
			root = makeForm(title: String(localized: "Video Enhancement"), cancel: true, close: close, admitted: admitted) {
				PlayerFormSection.enhancement(player: player)
			}
			studio = false
		}
		setViewControllers([root], animated: false)
		view.tintColor = .biliAccent
		configureSheet(width: window.traitCollection.horizontalSizeClass,
					   supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation, studio: studio)
		if case .subtitles = panel { PlayerSubtitleFormController.configurePresentation(self) }
		presentationController?.delegate = self
		reloadForm?()
		guard self.finished != nil else { return }
		host.present(self, animated: true) { [weak self] in
			guard case .subtitles(let id) = panel, let self, self.finished != nil,
				  !self.closing, !self.isBeingDismissed else { return }
			guard self.presentingViewController?.presentedViewController === self,
				  let subtitle = self.viewControllers.first as? PlayerSubtitleFormController,
				  subtitle.canHostTranslation, admitted() else {
				self.requestClose()
				return
			}
			subtitlesPresented(id, self)
		}
		if presentingViewController == nil { finish() }
	}

	func configureSheet(width: UIUserInterfaceSizeClass, supportsPadForm: Bool, studio: Bool) {
		let regular = !studio && PageNavigationSheet.usesRegularSizing(width: width, supportsPadForm: supportsPadForm)
		modalPresentationStyle = regular ? .formSheet : .pageSheet
		if !studio { configureReadingSheet() }
		guard let sheet = sheetPresentationController else { return }
		sheet.prefersGrabberVisible = true
		sheet.prefersScrollingExpandsWhenScrolledToEdge = false
		if studio {
			sheet.detents = [.large()]
		} else if !regular {
			sheet.detents = [.medium(), .large()]
			sheet.largestUndimmedDetentIdentifier = nil
		}
	}

	private func makeForm(title: String, cancel: Bool, close: @escaping () -> Void,
						  admitted: @escaping () -> Bool, rows: @escaping () -> [PlayerFormSection]) -> UIViewController {
		let form = PlayerSettingsFormController()
		form.installNavigation(title: title, showsCancel: cancel)
		form.onClose = close
		reloadForm = { [weak self, weak form] in
			guard let self, let form, !self.closing else { return }
			guard admitted() else { self.requestClose(); return }
			let sections = withObservationTracking {
				rows()
			} onChange: { [weak self] in
				Task { @MainActor in self?.reloadForm?() }
			}
			form.configure(sections, overlay: false) { [weak self] in
				self?.closing == false && admitted()
			}
		}
		return form
	}

	func requestClose() {
		guard finished != nil, !closing else { return }
		closing = true
		guard presentingViewController != nil else {
			finish()
			return
		}
		// Wait for presentation or an interrupted swipe before starting another transition.
		if let transition = transitionCoordinator,
		   transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
			   self?.dismissForm()
		   }) { return }
		dismissForm()
	}

	private func dismissForm() {
		guard finished != nil else { return }
		guard presentingViewController != nil else {
			finish()
			return
		}
		guard let presenter = presentingViewController, presenter.presentedViewController === self else {
			finish()
			return
		}
		presenter.dismiss(animated: true) { self.finish() }
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		if presentationController.presentedViewController === self { finish() }
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if isBeingDismissed { finish() }
	}

	private func finish() {
		guard let finished else { return }
		self.finished = nil
		reloadForm = nil
		(viewControllers.first as? PlayerSettingsFormController)?.detach()
		(viewControllers.first as? GIFStudioController)?.tearDown()
		finished()
	}
}

private final class PlayerSettingCell: UITableViewCell {
	private let button = UIButton(type: .system)
	private let toggle = UISwitch()
	private var action: (() -> Void)?
	private var revision = 0

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		selectionStyle = .none
		button.addTarget(self, action: #selector(activate), for: .touchUpInside)
		toggle.addTarget(self, action: #selector(activate), for: .valueChanged)
		contentView.addSubview(button)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		button.frame = contentView.bounds
		contentView.bringSubviewToFront(button)
	}

	@objc private func activate() { action?() }

	func configure(_ row: PlayerFormRow, editable: Bool, admitted: @escaping () -> Bool) {
		revision &+= 1
		action = nil
		button.isHidden = true
		button.isEnabled = editable
		button.accessibilityLabel = row.title
		button.accessibilityIdentifier = row.identifier
		button.accessibilityTraits = .button
		toggle.accessibilityIdentifier = row.identifier
		button.accessibilityValue = nil
		accessoryView = nil
		accessoryType = .none
		accessibilityElements = nil
		isAccessibilityElement = false
		var content = UIListContentConfiguration.valueCell()
		content.text = row.title
		content.image = row.symbol.flatMap { UIImage(systemName: $0) }
		content.imageProperties.tintColor = .secondaryLabel
		content.textProperties.numberOfLines = 0
		content.secondaryTextProperties.numberOfLines = 0
		contentView.alpha = editable ? 1 : 0.5
		switch row.control {
		case let .progress(value):
			content.secondaryText = value
			let progress = UIActivityIndicatorView(style: .medium)
			progress.startAnimating()
			accessoryView = progress
			isAccessibilityElement = true
			accessibilityLabel = row.title
			accessibilityValue = value
		case let .track(selected, remove, select):
			button.isHidden = false
			if selected {
				button.accessibilityTraits.insert(.selected)
				content.textProperties.color = .biliAccent
				if content.image == nil {
					content.image = UIImage(systemName: "checkmark")
				} else {
					let mark = UIImageView(image: UIImage(systemName: "checkmark"))
					mark.tintColor = .biliAccent
					mark.isAccessibilityElement = false
					accessoryView = mark
				}
				content.imageProperties.tintColor = .biliAccent
			}
			accessibilityElements = [button]
			action = { if admitted() { select() } }
			if let remove {
				let delete = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "xmark.circle.fill")) {
					[weak self, revision] _ in
					guard self?.revision == revision, admitted() else { return }
					remove()
				})
				delete.frame.size = CGSize(width: 44, height: 44)
				delete.isEnabled = editable
				delete.accessibilityLabel = String(localized: "Remove") + ", " + row.title
				delete.tintColor = .secondaryLabel
				if let mark = accessoryView {
					let stack = UIStackView(arrangedSubviews: [mark, delete])
					stack.alignment = .center
					delete.widthAnchor.constraint(equalToConstant: 44).isActive = true
					delete.heightAnchor.constraint(equalToConstant: 44).isActive = true
					stack.frame.size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
					accessoryView = stack
				} else {
					accessoryView = delete
				}
				accessibilityElements = [button, delete]
			}
		case let .text(value, color):
			contentView.alpha = 1
			content.textProperties.color = color
			content.secondaryText = value
			isAccessibilityElement = true
			accessibilityLabel = row.title
			accessibilityValue = value
		case let .toggle(value, change):
			toggle.isOn = value
			toggle.isEnabled = editable
			toggle.onTintColor = .biliAccent
			toggle.accessibilityLabel = row.title
			accessoryView = toggle
			accessibilityElements = [toggle]
			action = { [weak toggle] in
				guard let toggle else { return }
				guard admitted() else { toggle.isOn = value; return }
				change(toggle.isOn)
			}
		case let .button(perform):
			content.textProperties.color = .biliAccent
			button.isHidden = false
			accessibilityElements = [button]
			action = { if admitted() { perform() } }
		case .menu, .adjustment: break
		}
		contentConfiguration = content
		if button.superview !== contentView { contentView.addSubview(button) }
	}
}

private final class SteppedPlayerSlider: UISlider {
	var step: Float = 1
	override func accessibilityIncrement() { adjust(step) }
	override func accessibilityDecrement() { adjust(-step) }
	private func adjust(_ amount: Float) {
		guard isEnabled else { return }
		value += amount
		sendActions(for: .valueChanged)
	}
}

final class PlayerAdjustmentCell: UITableViewCell {
	private let name = UILabel()
	private let readout = UILabel()
	private let stepper = UIStepper()
	private let track = SteppedPlayerSlider()
	let tickRow = UIStackView()
	var slider: UISlider { track }
	private let header = UIStackView()
	private var change: ((Float) -> Void)?
	private var admitted: () -> Bool = { false }
	private var format: (Float) -> String = { String($0) }
	private var committed: Float = 0
	private var drafting = false

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		selectionStyle = .none
		isAccessibilityElement = false
		name.font = .preferredFont(forTextStyle: .body)
		name.numberOfLines = 0
		name.adjustsFontForContentSizeCategory = true
		readout.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .regular))
		readout.adjustsFontForContentSizeCategory = true
		readout.textColor = .secondaryLabel
		readout.setContentCompressionResistancePriority(.required, for: .horizontal)
		header.spacing = 8
		header.alignment = .center
		[name, readout, stepper].forEach(header.addArrangedSubview)
		tickRow.distribution = .equalCentering
		tickRow.isHidden = true
		let stack = UIStackView(arrangedSubviews: [header, track, tickRow])
		stack.axis = .vertical
		stack.spacing = 6
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)
		let margins = contentView.layoutMarginsGuide
		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
			stack.topAnchor.constraint(equalTo: margins.topAnchor),
			stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor)
		])
		track.addTarget(self, action: #selector(begin), for: .touchDown)
		track.addTarget(self, action: #selector(slide), for: .valueChanged)
		track.addTarget(self, action: #selector(end), for: [.touchUpInside, .touchUpOutside])
		track.addTarget(self, action: #selector(cancel), for: .touchCancel)
		stepper.addTarget(self, action: #selector(step), for: .valueChanged)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: PlayerAdjustmentCell, _) in
			cell.updateAxis()
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func prepareForReuse() {
		super.prepareForReuse()
		change = nil
		admitted = { false }
		drafting = false
		setTicks([])
	}

	private func setTicks(_ ticks: [Float]) {
		tickRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
		tickRow.isHidden = ticks.isEmpty
		for value in ticks {
			let label = UILabel()
			label.font = .preferredFont(forTextStyle: .caption2)
			label.adjustsFontForContentSizeCategory = true
			label.textColor = .secondaryLabel
			label.text = format(value)
			tickRow.addArrangedSubview(label)
		}
	}

	private func updateAxis() {
		header.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
	}

	func configure(title: String, value: Float, range: ClosedRange<Float>, step: Float,
				   showsStepper: Bool, enabled: Bool, format: @escaping (Float) -> String,
				   ticks: [Float] = [],
				   admitted: @escaping () -> Bool = { true }, change: @escaping (Float) -> Void) {
		if !enabled || name.text != title { drafting = false }
		self.change = change
		self.admitted = admitted
		self.format = format
		setTicks(ticks)
		committed = value
		name.text = title
		track.minimumValue = range.lowerBound
		track.maximumValue = range.upperBound
		track.step = step
		track.isEnabled = enabled
		track.accessibilityLabel = title
		stepper.isHidden = !showsStepper
		stepper.isEnabled = enabled
		stepper.minimumValue = Double(range.lowerBound)
		stepper.maximumValue = Double(range.upperBound)
		stepper.stepValue = Double(step)
		stepper.accessibilityLabel = title
		accessibilityElements = showsStepper ? [track, stepper] : [track]
		updateAxis()
		if !drafting { display(value) }
	}

	private func display(_ value: Float) {
		track.value = value
		stepper.value = Double(value)
		readout.text = format(value)
		track.accessibilityValue = readout.text
		stepper.accessibilityValue = readout.text
	}

	@objc private func begin() { drafting = !stepper.isHidden }
	@objc private func cancel() { drafting = false; display(committed) }
	@objc private func end() {
		guard drafting else { return }
		drafting = false
		commit(track.value)
	}
	@objc private func step() { commit(Float(stepper.value)) }
	@objc private func slide() {
		let offset = ((track.value - track.minimumValue) / track.step).rounded()
		display(track.minimumValue + offset * track.step)
		if !drafting { commit(track.value) }
	}
	private func commit(_ value: Float) {
		guard track.isEnabled, admitted() else { cancel(); return }
		guard value != committed else { return }
		committed = value
		display(value)
		change?(value)
	}
}

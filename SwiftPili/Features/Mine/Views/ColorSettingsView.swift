import SwiftUI
import UIKit

@MainActor
struct ColorSettingsPreferences {
	var theme: AccentTheme?
	var scope: AccentScope
	var syncIcon: Bool
	let supportsIcons: Bool
	let saveTheme: (AccentTheme) -> Void
	let saveScope: (AccentScope) -> Void
	let saveSync: (Bool) -> Void
	let syncIfEnabled: (AccentTheme?) -> Void
	var restoreIcon: @MainActor () -> Void = AppIconSync.restore

	static var live: Self {
		Self(theme: AccentTheme.current, scope: AccentScope.current, syncIcon: AppIconSync.isEnabled,
			 supportsIcons: UIApplication.shared.supportsAlternateIcons,
			 saveTheme: { AccentTheme.current = $0; AccentStore.shared.reload() },
			 saveScope: { AccentScope.current = $0; AccentStore.shared.reload() },
			 saveSync: { AppIconSync.isEnabled = $0 }, syncIfEnabled: AppIconSync.syncIfEnabled)
	}

	var navigationColor: UIColor { UIColor(theme?.color ?? .accentColor) }
	var controlColor: UIColor { scope.includesControls ? navigationColor : UIColor(Color.accentColor) }
}

@MainActor
final class ColorSettingsPageController: UITableViewController {
	private(set) var preferences: ColorSettingsPreferences
	private var retired = false

	init(preferences: ColorSettingsPreferences = .live) {
		self.preferences = preferences
		super.init(style: .insetGrouped)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Color")
		tableView.tintColor = preferences.controlColor
		SettingsHubMenuCell.register(in: tableView)
	}

	func tearDown() { retired = true }

	override func numberOfSections(in tableView: UITableView) -> Int { 3 }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		switch section {
		case 0: AccentTheme.allCases.count
		case 1: preferences.supportsIcons ? 3 : 1
		default: 1
		}
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		switch section {
		case 0: String(localized: "Accent Color")
		case 2: String(localized: "Preview")
		default: nil
		}
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		switch path.section {
		case 0: return themeCell(AccentTheme.allCases[path.row])
		case 1 where path.row == 0:
			let selected = preferences.scope.pickerEquivalent
			let actions = AccentScope.selectableCases.map { scope in
				UIAction(title: scope.label, state: selected == scope ? .on : .off) { [weak self] _ in
					self?.selectScope(scope)
				}
			}
			let cell = SettingsHubMenuCell.dequeue(from: tableView, at: path)
			cell.configure(title: String(localized: "Apply Color To"), symbol: "paintpalette", tint: .secondaryLabel,
						   value: selected.label, actions: actions)
			return cell
		case 1 where path.row == 1: return syncCell()
		case 1:
			let cell = UITableViewCell()
			var content = UIListContentConfiguration.cell()
			content.text = String(localized: "Restore Default App Icon")
			content.image = UIImage(systemName: "arrow.counterclockwise")
			content.imageProperties.tintColor = preferences.controlColor
			cell.contentConfiguration = content
			cell.accessibilityTraits.insert(.button)
			return cell
		default: return ColorSettingsPreviewCell(preferences: preferences)
		}
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: false)
		guard !retired else { return }
		if path.section == 1, path.row == 2, preferences.supportsIcons {
			if preferences.syncIcon {
				preferences.syncIcon = false
				preferences.saveSync(false)
				tableView.reloadRows(at: [IndexPath(row: 1, section: 1)], with: .none)
			}
			preferences.restoreIcon()
			return
		}
		guard path.section == 0, AccentTheme.allCases.indices.contains(path.row) else { return }
		let theme = AccentTheme.allCases[path.row]
		preferences.theme = theme
		preferences.saveTheme(theme)
		preferences.syncIfEnabled(theme)
		refreshColors()
	}

	func selectScope(_ scope: AccentScope) {
		guard !retired, AccentScope.selectableCases.contains(scope), preferences.scope.pickerEquivalent != scope else { return }
		preferences.scope = scope
		preferences.saveScope(scope)
		refreshColors()
	}

	private func refreshColors() {
		tableView.tintColor = preferences.controlColor
		guard !AppMotionPreferences.current.reducesGeometry, tableView.window != nil else {
			tableView.reloadData()
			return
		}
		UIView.transition(with: tableView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
			self.tableView.reloadData()
		}
	}

	private func themeCell(_ theme: AccentTheme) -> UITableViewCell {
		let cell = UITableViewCell()
		let selected = preferences.theme == theme
		let color = UIColor(theme.color)
		var content = UIListContentConfiguration.cell()
		content.text = String(localized: String.LocalizationValue(theme.rawValue))
		content.textProperties.numberOfLines = 0
		content.imageToTextPadding = AppSpacing.m
		content.image = UIGraphicsImageRenderer(size: CGSize(width: 26, height: 26)).image { _ in
			let dot = UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 22, height: 22))
			color.setFill()
			dot.fill()
			UIColor.label.withAlphaComponent(0.14).setStroke()
			dot.lineWidth = AppStroke.hairlineWidth
			dot.stroke()
			if selected {
				let ring = UIBezierPath(ovalIn: CGRect(x: 0.75, y: 0.75, width: 24.5, height: 24.5))
				color.withAlphaComponent(0.45).setStroke()
				ring.lineWidth = 1.5
				ring.stroke()
			}
		}.withRenderingMode(.alwaysOriginal)
		cell.contentConfiguration = content
		cell.accessibilityTraits.insert(.button)
		if selected {
			cell.tintColor = color
			cell.accessoryType = .checkmark
			cell.accessibilityTraits.insert(.selected)
		}
		return cell
	}

	private func syncCell() -> UITableViewCell {
		let cell = UITableViewCell()
		cell.selectionStyle = .none
		var content = UIListContentConfiguration.cell()
		content.text = String(localized: "Sync App Icon")
		content.textProperties.numberOfLines = 0
		content.image = UIImage(systemName: "app.badge")
		content.imageProperties.tintColor = .secondaryLabel
		cell.contentConfiguration = content
		let toggle = UISwitch()
		toggle.isOn = preferences.syncIcon
		toggle.onTintColor = preferences.controlColor
		toggle.accessibilityLabel = content.text
		toggle.addAction(UIAction { [weak self, weak toggle] _ in
			guard let self, !retired, let toggle, preferences.supportsIcons else { return }
			preferences.syncIcon = toggle.isOn
			preferences.saveSync(toggle.isOn)
			if toggle.isOn { preferences.syncIfEnabled(preferences.theme) } else { preferences.restoreIcon() }
		}, for: .valueChanged)
		cell.accessoryView = toggle
		return cell
	}
}

private final class ColorSettingsPreviewCell: UITableViewCell {
	private let tabs = UIStackView()

	init(preferences: ColorSettingsPreferences) {
		super.init(style: .default, reuseIdentifier: nil)
		selectionStyle = .none
		isAccessibilityElement = false
		let navColor = preferences.navigationColor
		let accent = preferences.controlColor
		tabs.spacing = AppSpacing.l
		tabs.isLayoutMarginsRelativeArrangement = true
		tabs.directionalLayoutMargins = .init(top: AppSpacing.s, leading: AppSpacing.l,
											  bottom: AppSpacing.s, trailing: AppSpacing.l)
		tabs.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .tertiarySystemFill
		tabs.layer.borderWidth = AppStroke.hairlineWidth
		tabs.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: ColorSettingsPreviewCell, _) in
			cell.tabs.layer.borderColor = UIColor.separator.resolvedColor(with: cell.traitCollection).cgColor
		}
		tabs.addArrangedSubview(chip("house.fill", color: navColor, fill: 0.14))
		tabs.addArrangedSubview(chip("bolt.horizontal.fill", color: .secondaryLabel))
		tabs.addArrangedSubview(chip("person.fill", color: .secondaryLabel))
		let centered = UIStackView(arrangedSubviews: [tabs])
		centered.axis = .vertical
		centered.alignment = .center

		let divider = UIView()
		divider.backgroundColor = AppDivider.standard.color
		AppDivider.constraint(for: divider).isActive = true
		let actions = UIStackView(arrangedSubviews: [
			chip(ContentActionKind.like.symbol(active: true), title: ContentActionKind.like.title, color: accent, fill: 0.12),
			chip("bitcoinsign.circle.fill", title: String(localized: "Coin"), color: accent, fill: 0.12),
			chip(ContentActionKind.favorite.symbol(active: true), title: ContentActionKind.favorite.title, color: accent, fill: 0.12)
		])
		actions.distribution = .fillEqually
		actions.spacing = AppSpacing.s
		let progress = UIProgressView(progressViewStyle: .default)
		progress.progress = 0.6
		progress.progressTintColor = accent
		let stack = UIStackView(arrangedSubviews: [centered, divider, actions, progress])
		stack.axis = .vertical
		stack.spacing = AppSpacing.m
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)
		let margins = contentView.layoutMarginsGuide
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: AppSpacing.s),
			stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -AppSpacing.s),
			stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor)
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		tabs.layer.cornerRadius = tabs.bounds.height / 2
	}

	private func chip(_ symbol: String, title: String? = nil, color: UIColor, fill: CGFloat = 0) -> UIButton {
		var config = UIButton.Configuration.plain()
		config.cornerStyle = .capsule
		config.image = UIImage(systemName: symbol)
		let size = UIFont.preferredFont(forTextStyle: title == nil ? .subheadline : .caption1).pointSize
		config.preferredSymbolConfigurationForImage = .init(pointSize: size, weight: .semibold)
		config.baseForegroundColor = color
		config.background.backgroundColor = color.withAlphaComponent(fill)
		config.contentInsets = .init(top: 6, leading: AppSpacing.m, bottom: 6, trailing: AppSpacing.m)
		if let title {
			config.title = title
			config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
				var result = attributes
				result.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
				return result
			}
			config.imagePadding = 5
			config.background.strokeWidth = AppStroke.hairlineWidth
			config.background.strokeColor = color.withAlphaComponent(0.24)
		}
		let button = UIButton(configuration: config)
		button.isUserInteractionEnabled = false
		button.isAccessibilityElement = title != nil
		button.accessibilityTraits = .staticText
		button.titleLabel?.numberOfLines = 1
		button.titleLabel?.adjustsFontSizeToFitWidth = true
		return button
	}
}

import UIKit

extension SettingsCategoryController {
	func appearanceSections() -> [SettingsFormSection] {
		let defaults = UserDefaults.standard
		let theme = AccentStore.shared.theme
		let appearance = SettingsFormSection(String(localized: "Theme & Appearance"), [
			.menu(String(localized: "Appearance Mode"), "circle.lefthalf.filled", values: AppearanceMode.allCases,
				  selected: SettingsHubSummary().appearanceMode, label: SettingsHubSummary.appearanceLabel) {
				defaults.set($0.rawValue, forKey: AppearanceMode.storageKey)
			},
			.init(String(localized: "Color"), "paintpalette",
				  value: theme.map { String(localized: String.LocalizationValue($0.rawValue)) } ?? String(localized: "System (accent)"),
				  .link(.colors)),
			.init(String(localized: "Ambient Mode"), "sun.haze", .toggle(experiments.ambientModeEnabled) { [experiments] in
				_ = experiments.setAmbientModeEnabled($0)
			}),
		])
		let haptics = PlayerHapticsManager.shared
		let navigation = SettingsFormSection(
			String(localized: "Navigation & Haptics"),
			footer: String(localized: "Full-Screen Swipe Back applies to standard navigation transitions. Zoom transition keeps leading-edge swipe."),
			[
				.init(String(localized: "Customize Bottom Tabs"), "rectangle.bottomthird.inset.filled", .link(.bottomTabs)),
				.menu(String(localized: "Detail Page Transition"), "rectangle.portrait.and.arrow.right",
					  values: DetailTransitionStyle.allCases, selected: DetailTransitionStyle.current, label: \.label) {
					DetailTransitionStyle.current = $0
				},
				.preference(String(localized: "Full-Screen Swipe Back"), "hand.draw",
							key: PlayerPlaybackPreferences.fullScreenSwipeBackEnabledKey, fallback: false),
				.init(String(localized: "Haptic Feedback"), "iphone.radiowaves.left.and.right",
					  .toggle(haptics.interactionHapticsEnabled) {
					PlayerPlaybackPreferences.interactionHapticsEnabled = $0
					haptics.interactionHapticsEnabled = $0
					if let player = PlayerViewModel.existingShared { haptics.syncPlaybackState(player: player) }
				}),
			]
		)
		let layout = HomeLayoutMode(rawValue: defaults.string(forKey: HomeLayoutMode.storageKey) ?? "") ?? .grid
		var feed: [SettingsFormRow] = [
			.menu(String(localized: "Homepage Layout"), "square.grid.2x2", values: HomeLayoutMode.allCases, selected: layout,
				  label: { $0 == .grid ? String(localized: "Grid") : String(localized: "List") }) {
				defaults.set($0.rawValue, forKey: HomeLayoutMode.storageKey)
			},
			.init(String(localized: "Grid Columns"), "rectangle.split.3x1", .link(.gridLayout)),
			.preference(String(localized: "Show Large First Video Card"), "rectangle.topthird.inset.filled",
						key: HomeLayoutMode.showsHeroKey, fallback: true),
			.init(String(localized: "Customize Home Channels"), "slider.horizontal.3",
				  value: String(format: String(localized: "%lld visible"), HomeChannelPreferences.shared.visibleSections.count),
				  .link(.channels)),
		]
		if (view.window ?? AppWindowMetrics.current)?.usesFoldingDetailLayout == true {
			let mode = PlayerPlaybackPreferences.duoCoverPlayerMode
			feed.append(.init(String(localized: "Cover Display Player Layout"), "rectangle.inset.filled.and.person.filled",
							  value: mode.localizedTitle, .link(.duoCoverPlayer)))
		}
		if DeviceCapability.supportsPadDetailSplit {
			feed.append(.menu(String(localized: "iPad Detail Layout"), "rectangle.split.2x1", values: [false, true],
							  selected: defaults.bool(forKey: DetailStagePreferences.startsInStageKey),
							  label: { $0 ? String(localized: "Direct Stage") : String(localized: "Hero First") }) {
				defaults.set($0, forKey: DetailStagePreferences.startsInStageKey)
			})
		}
		feed.append(.menu(String(localized: "Cover Aspect"), "rectangle.on.rectangle", values: CoverAspect.allCases,
						  selected: CoverAspect.current, label: \.label) {
			CoverAspect.current = $0
			CoverPresentationStore.shared.reload()
		})
		feed.append(.menu(String(localized: "Cover Display"), "aspectratio", values: CoverDisplayMode.allCases,
						  selected: CoverDisplayMode.current, label: \.label) {
			CoverDisplayMode.current = $0
			CoverPresentationStore.shared.reload()
		})
		let style = ShareCardStyle(rawValue: defaults.string(forKey: "share_card_style") ?? "") ?? .ambientDark
		let share = SettingsFormSection(String(localized: "Share Card"), [
			.menu(String(localized: "Share Card Style"), "rectangle.portrait.on.rectangle.portrait.angled",
				  values: ShareCardStyle.allCases, selected: style,
				  label: { $0 == .ambientDark ? String(localized: "Dark Glow") : String(localized: "Light Card") }) {
				defaults.set($0.rawValue, forKey: "share_card_style")
			},
			.preference(String(localized: "Include Intro on Share Card"), "text.alignleft", key: "share_card_includes_desc", fallback: true),
		])
		return [appearance, .init(String(localized: "Feed & Layout"), feed), navigation, share]
	}
}

final class FeedGridSettingsController: UITableViewController {
	private var profile = FeedGridProfile.phonePortrait
	private var geometry: CGSize = .zero
	private var pane: CGFloat?
	private var width: CGFloat = 0
	private var automatic = 0

	func tearDown() {}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let canvas = view.window ?? view!
		let next = FeedGridProfile.current(view)
		let inset = FeedColumnPolicy.feedMargin(for: canvas.safeAreaLayoutGuide.layoutFrame.width,
												divided: canvas.activeVerticalDivision != nil)
		let bounds = canvas.safeAreaLayoutGuide.layoutFrame.insetBy(dx: inset, dy: 0)
		let half = canvas.activeVerticalDivision.map {
			min($0.minX - bounds.minX, bounds.maxX - $0.maxX) - AppSpacing.column / 2
		}.flatMap { $0 >= 150 ? $0 : nil }
		let count = FeedColumnPolicy.homeGridColumns(width: bounds.width, divided: half != nil, traits: canvas.traitCollection)
		guard next != profile || geometry != bounds.size || half != pane || count != automatic else { return }
		profile = next
		geometry = bounds.size
		width = bounds.width
		pane = half
		automatic = count
		tableView.reloadData()
	}

	private var choices: [Int] { [0] + profile.choices }

	override func numberOfSections(in tableView: UITableView) -> Int { 4 }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		section == 1 ? choices.count : 1
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		guard section == 1 else { return nil }
		switch profile {
		case .phonePortrait: return String(localized: "iPhone Portrait")
		case .phoneLandscape: return String(localized: "iPhone Landscape")
		case .padPortrait: return String(localized: "iPad Portrait")
		case .padLandscape: return String(localized: "iPad Landscape")
		case .cover: return String(localized: "Duo Folded")
		case .unfolded: return String(localized: "Duo Unfolded")
		}
	}

	override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
		if section == 1 { return String(localized: "Home and Live share this setting. Narrow windows may show fewer columns. Accessibility text sizes use automatic layout.") }
		if section == 2 { return String(localized: "On iPad and unfolded Duo, pinch in for more columns or spread for fewer.") }
		return nil
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
		let selected = profile.preferred()
		switch path.section {
		case 0:
			let count = profile.resolve(selected, automatic: max(1, automatic), width: width, pane: pane,
										accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
			let row = UIStackView()
			row.distribution = .fillEqually
			row.spacing = 5
			for _ in 0..<count {
				let card = UIView()
				card.backgroundColor = .tintColor.withAlphaComponent(0.35)
				card.layer.cornerRadius = 5
				row.addArrangedSubview(card)
			}
			let title = UILabel()
			title.font = .preferredFont(forTextStyle: .subheadline)
			title.text = String(format: String(localized: "Preview (%lld columns)"), count)
			let stack = UIStackView(arrangedSubviews: [title, row])
			stack.axis = .vertical
			stack.spacing = 10
			stack.translatesAutoresizingMaskIntoConstraints = false
			cell.contentView.addSubview(stack)
			let guide = cell.contentView.layoutMarginsGuide
			NSLayoutConstraint.activate([
				stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
				stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
				stack.topAnchor.constraint(equalTo: guide.topAnchor),
				stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
				row.heightAnchor.constraint(equalToConstant: 52),
			])
			cell.selectionStyle = .none
		case 1:
			let choice = choices[path.row]
			var content = cell.defaultContentConfiguration()
			content.text = choice == 0 ? String(localized: "Automatic") : String(format: String(localized: "%lld columns"), choice)
			cell.contentConfiguration = content
			cell.accessoryType = choice == selected ? .checkmark : .none
		case 3:
			var content = cell.defaultContentConfiguration()
			content.text = String(localized: "Reset All Grid Layouts")
			content.textProperties.color = .tintColor
			cell.contentConfiguration = content
		default:
			var content = cell.defaultContentConfiguration()
			content.text = String(localized: "Pinch to Adjust Columns")
			cell.contentConfiguration = content
			let toggle = UISwitch()
			toggle.isOn = UserDefaults.standard.object(forKey: FeedGridProfile.pinchKey) as? Bool ?? true
			toggle.addAction(UIAction { action in
				guard let sender = action.sender as? UISwitch else { return }
				UserDefaults.standard.set(sender.isOn, forKey: FeedGridProfile.pinchKey)
			}, for: .valueChanged)
			cell.accessoryView = toggle
			cell.selectionStyle = .none
		}
		return cell
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: true)
		if path.section == 3 {
			for item in FeedGridProfile.allCases { UserDefaults.standard.removeObject(forKey: item.key) }
			NotificationCenter.default.post(name: FeedGridProfile.changed, object: UserDefaults.standard)
		} else if path.section == 1 {
			profile.save(choices[path.row])
		} else { return }
		tableView.reloadData()
	}
}

final class DuoCoverPlayerSettingsController: UITableViewController {
	private var mode: DuoCoverPlayerMode = PlayerPlaybackPreferences.duoCoverPlayerMode
	private var adaptiveStatusBar: Bool = PlayerPlaybackPreferences.duoCoverAdaptiveStatusBar
	private weak var previewView: DuoCoverPlayerPreviewView?
	private var followsControls = UserDefaults.standard.bool(forKey: PlayerPlaybackPreferences.coverFollowsControlsKey)
	private var innerHidesStatusBar = UserDefaults.standard.bool(forKey: PlayerPlaybackPreferences.innerHidesStatusBarKey)
	private var adaptiveAvailable: Bool { mode == .fullWidth && !followsControls }

	func tearDown() {}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout { [weak self] in
			self?.previewView?.setNeedsLayout()
		}
	}

	override func numberOfSections(in tableView: UITableView) -> Int { 3 }

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		switch section {
		case 0: 1
		case 1: DuoCoverPlayerMode.allCases.count
		case 2: 3
		default: 0
		}
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		switch section {
		case 0: return String(localized: "Preview")
		case 1: return String(localized: "Layout Mode")
		case 2: return String(localized: "Status Bar")
		default: return nil
		}
	}

	override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
		switch section {
		case 1:
			return String(localized: "Choose whether the cover display player extends beneath the vertical status bar or moves detail action buttons into the right side rail.")
		case 2:
			if followsControls {
				return String(localized: "Adaptive color is paused while the status bar follows playback controls. Hiding the status bar on the inner display gives split-screen comments more vertical space.")
			}
			return String(localized: "Automatically switches the cover status bar between light and dark styles in Full Width mode. Hiding the status bar on the inner display gives split-screen comments more vertical space.")
		default:
			return nil
		}
	}

	override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
		let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
		switch path.section {
		case 0:
			let preview = DuoCoverPlayerPreviewView()
			preview.mode = mode
			preview.followsControls = followsControls
			preview.translatesAutoresizingMaskIntoConstraints = false
			cell.contentView.addSubview(preview)
			let guide = cell.contentView.layoutMarginsGuide
			NSLayoutConstraint.activate([
				preview.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
				preview.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
				preview.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
				preview.widthAnchor.constraint(equalToConstant: 196),
				preview.heightAnchor.constraint(equalToConstant: 284),
			])
			previewView = preview
			cell.selectionStyle = .none
		case 1:
			let option = DuoCoverPlayerMode.allCases[path.row]
			var content = UIListContentConfiguration.subtitleCell()
			content.text = option.localizedTitle
			content.secondaryText = option.localizedSubtitle
			content.secondaryTextProperties.color = .secondaryLabel
			content.secondaryTextProperties.numberOfLines = 0
			content.textToSecondaryTextVerticalPadding = 3
			cell.contentConfiguration = content
			cell.accessoryType = option == mode ? .checkmark : .none
		default:
			var content = cell.defaultContentConfiguration()
			let row = path.row
			let enabled = row != 1 || adaptiveAvailable
			switch row {
			case 0:
				content.text = String(localized: "Hide Status Bar with Playback Controls")
			case 1:
				content.text = String(localized: "Adaptive Status Bar Color")
			default:
				content.text = String(localized: "Hide Status Bar on Inner Display")
			}
			content.textProperties.numberOfLines = 0
			content.textProperties.color = enabled ? .label : .secondaryLabel
			cell.contentConfiguration = content
			let toggle = UISwitch()
			switch row {
			case 0: toggle.isOn = followsControls
			case 1: toggle.isOn = adaptiveStatusBar
			default: toggle.isOn = innerHidesStatusBar
			}
			toggle.isEnabled = enabled
			toggle.addAction(UIAction { [weak self, weak toggle] _ in
				guard let self, let toggle else { return }
				switch row {
				case 0:
					self.followsControls = toggle.isOn
					UserDefaults.standard.set(toggle.isOn, forKey: PlayerPlaybackPreferences.coverFollowsControlsKey)
					self.previewView?.followsControls = toggle.isOn
					self.tableView.reloadSections(IndexSet(integer: 2), with: .none)
				case 1:
					self.adaptiveStatusBar = toggle.isOn
					PlayerPlaybackPreferences.duoCoverAdaptiveStatusBar = toggle.isOn
				default:
					self.innerHidesStatusBar = toggle.isOn
					UserDefaults.standard.set(toggle.isOn, forKey: PlayerPlaybackPreferences.innerHidesStatusBarKey)
				}
			}, for: .valueChanged)
			cell.accessoryView = toggle
			cell.selectionStyle = .none
		}
		return cell
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
		tableView.deselectRow(at: path, animated: true)
		guard path.section == 1 else { return }
		applyMode(DuoCoverPlayerMode.allCases[path.row])
	}

	private func applyMode(_ next: DuoCoverPlayerMode) {
		guard next != mode else { return }
		mode = next
		PlayerPlaybackPreferences.duoCoverPlayerMode = next
		UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
			self.previewView?.mode = next
			self.previewView?.layoutIfNeeded()
		}
		for row in DuoCoverPlayerMode.allCases.indices {
			let path = IndexPath(row: row, section: 1)
			tableView.cellForRow(at: path)?.accessoryType =
				DuoCoverPlayerMode.allCases[row] == next ? .checkmark : .none
		}
		tableView.reloadRows(at: [IndexPath(row: 1, section: 2)], with: .none)
	}
}

private final class DuoCoverPlayerPreviewView: UIControl {
	var followsControls = false {
		didSet { updateVisibility() }
	}
	private var controlsVisible = true

	private func updateVisibility() {
		let visible = controlsVisible
		let barVisible = visible || !followsControls
		let duration = AppMotionPolicy.duration(for: .control, reduceMotion: UIAccessibility.isReduceMotionEnabled)
		UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
			for chip in [self.backChip, self.qualityChip, self.seekTrack] { chip.alpha = visible ? 1 : 0 }
			self.scrim.opacity = visible ? 1 : 0
			self.timeLabel.alpha = barVisible ? 1 : 0
			self.wifiIcon.alpha = barVisible ? 1 : 0
		}
	}

	var mode: DuoCoverPlayerMode = .fullWidth {
		didSet { setNeedsLayout() }
	}

	private let screen = UIView()
	private let ambient = CAGradientLayer()
	private let video = UIView()
	private let videoGradient = CAGradientLayer()
	private let scrim = CAGradientLayer()
	private let backChip = UIView()
	private let qualityChip = UIView()
	private let seekTrack = UIView()
	private let seekFill = UIView()
	private let barBackdrop = UIView()
	private let cameraHole = UIView()
	private let timeLabel = UILabel()
	private let wifiIcon = UIImageView()
	private let titleLine1 = UIView()
	private let titleLine2 = UIView()
	private let avatarDot = UIView()
	private let authorLine = UIView()
	private let followPill = UIView()
	private let inlineActionDots: [UIView] = (0..<5).map { _ in UIView() }
	private let railActionDots: [UIView] = (0..<5).map { _ in UIView() }
	private let card = UIView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		isAccessibilityElement = true
		accessibilityTraits = .button
		accessibilityLabel = String(localized: "Toggle playback controls")
		screen.isUserInteractionEnabled = false
		addAction(UIAction { [weak self] _ in
			guard let self else { return }
			self.controlsVisible.toggle()
			self.updateVisibility()
		}, for: .touchUpInside)
		screen.backgroundColor = UIColor(white: 0.07, alpha: 1)
		screen.layer.cornerRadius = 24
		screen.layer.cornerCurve = .continuous
		screen.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
		screen.layer.borderWidth = 1.5
		screen.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
		screen.clipsToBounds = true
		addSubview(screen)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
			view.screen.layer.borderColor = UIColor.separator.resolvedColor(with: view.traitCollection).cgColor
		}

		ambient.colors = [
			UIColor.biliAccent.withAlphaComponent(0.24).cgColor,
			UIColor(white: 0.07, alpha: 1).cgColor,
		]
		ambient.startPoint = CGPoint(x: 0.5, y: 0)
		ambient.endPoint = CGPoint(x: 0.5, y: 0.65)
		screen.layer.addSublayer(ambient)

		video.clipsToBounds = true
		videoGradient.colors = [
			UIColor(red: 0.36, green: 0.52, blue: 0.78, alpha: 1).cgColor,
			UIColor(red: 0.22, green: 0.29, blue: 0.44, alpha: 1).cgColor,
		]
		videoGradient.startPoint = CGPoint(x: 0, y: 0)
		videoGradient.endPoint = CGPoint(x: 1, y: 1)
		video.layer.addSublayer(videoGradient)

		scrim.locations = [0, 0.22, 0.55, 0.80, 1]
		scrim.colors = [0.46, 0.12, 0.0, 0.26, 0.56].map {
			UIColor.black.withAlphaComponent($0).cgColor
		}
		video.layer.addSublayer(scrim)
		screen.addSubview(video)

		for chip in [backChip, qualityChip] {
			chip.backgroundColor = UIColor.white.withAlphaComponent(0.85)
			chip.layer.cornerRadius = 3.5
			video.addSubview(chip)
		}
		seekTrack.backgroundColor = UIColor.white.withAlphaComponent(0.32)
		seekTrack.layer.cornerRadius = 1.5
		video.addSubview(seekTrack)
		seekFill.backgroundColor = .biliAccent
		seekFill.layer.cornerRadius = 1.5
		seekTrack.addSubview(seekFill)

		barBackdrop.backgroundColor = .clear
		screen.addSubview(barBackdrop)

		cameraHole.backgroundColor = .black
		cameraHole.layer.borderWidth = 0.5
		cameraHole.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
		barBackdrop.addSubview(cameraHole)

		timeLabel.text = "11:03"
		timeLabel.font = .monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
		timeLabel.textColor = .white
		timeLabel.textAlignment = .center
		barBackdrop.addSubview(timeLabel)

		let symbolConfig = UIImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)
		wifiIcon.image = UIImage(systemName: "wifi", withConfiguration: symbolConfig)
		wifiIcon.tintColor = .white
		wifiIcon.contentMode = .scaleAspectFit
		barBackdrop.addSubview(wifiIcon)

		titleLine1.backgroundColor = UIColor.white.withAlphaComponent(0.82)
		titleLine1.layer.cornerRadius = 3
		screen.addSubview(titleLine1)

		titleLine2.backgroundColor = UIColor.white.withAlphaComponent(0.38)
		titleLine2.layer.cornerRadius = 2.5
		screen.addSubview(titleLine2)

		avatarDot.backgroundColor = UIColor.white.withAlphaComponent(0.55)
		screen.addSubview(avatarDot)

		authorLine.backgroundColor = UIColor.white.withAlphaComponent(0.65)
		authorLine.layer.cornerRadius = 2.5
		screen.addSubview(authorLine)

		followPill.backgroundColor = UIColor.biliAccent.withAlphaComponent(0.9)
		followPill.layer.cornerRadius = 6
		screen.addSubview(followPill)

		for dot in inlineActionDots {
			dot.backgroundColor = UIColor.white.withAlphaComponent(0.28)
			dot.layer.cornerRadius = 6
			screen.addSubview(dot)
		}
		for dot in railActionDots {
			dot.backgroundColor = UIColor.white.withAlphaComponent(0.28)
			dot.layer.cornerRadius = 7
			screen.addSubview(dot)
		}

		card.backgroundColor = UIColor.white.withAlphaComponent(0.09)
		card.layer.cornerRadius = 8
		card.layer.cornerCurve = .continuous
		screen.addSubview(card)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		screen.frame = bounds
		let barWidth: CGFloat = 34
		let safeWidth = max(0, bounds.width - barWidth)
		let isSideRail = mode == .sideRail
		let playerWidth = isSideRail ? safeWidth : bounds.width
		let playerHeight = (playerWidth * 9 / 16).rounded()

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		ambient.frame = screen.bounds
		video.frame = CGRect(x: 0, y: 0, width: playerWidth, height: playerHeight)
		videoGradient.frame = video.bounds
		scrim.frame = video.bounds
		CATransaction.commit()

		let controlWidth = min(safeWidth, playerWidth)
		backChip.frame = CGRect(x: 8, y: 8, width: 14, height: 7)
		qualityChip.frame = CGRect(x: max(26, controlWidth - 32), y: 8, width: 24, height: 9)
		seekTrack.frame = CGRect(x: 8, y: max(20, playerHeight - 9), width: max(20, controlWidth - 16), height: 3)
		seekFill.frame = CGRect(x: 0, y: 0, width: seekTrack.bounds.width * 0.42, height: 3)

		barBackdrop.frame = CGRect(x: bounds.width - barWidth, y: 0, width: barWidth, height: bounds.height)
		let holeSize: CGFloat = 13
		cameraHole.frame = CGRect(x: (barWidth - holeSize) / 2, y: 12, width: holeSize, height: holeSize)
		cameraHole.layer.cornerRadius = holeSize / 2
		timeLabel.frame = CGRect(x: 0, y: cameraHole.frame.maxY + 6, width: barWidth, height: 11)
		wifiIcon.frame = CGRect(x: (barWidth - 12) / 2, y: timeLabel.frame.maxY + 3, width: 12, height: 10)

		let contentColumnWidth = isSideRail ? safeWidth : bounds.width
		let pad: CGFloat = 10
		let innerWidth = max(0, contentColumnWidth - pad * 2)
		let bodyY = playerHeight + 10
		titleLine1.frame = CGRect(x: pad, y: bodyY, width: innerWidth, height: 7)
		titleLine2.frame = CGRect(x: pad, y: bodyY + 11, width: innerWidth * 0.62, height: 5.5)

		let authorY = bodyY + 24
		let avatarSize: CGFloat = 14
		avatarDot.frame = CGRect(x: pad, y: authorY, width: avatarSize, height: avatarSize)
		avatarDot.layer.cornerRadius = avatarSize / 2
		authorLine.frame = CGRect(x: avatarDot.frame.maxX + 6, y: authorY + 4, width: max(24, innerWidth * 0.34), height: 6)
		let followW: CGFloat = 28
		followPill.frame = CGRect(x: contentColumnWidth - pad - followW, y: authorY + 1, width: followW, height: 12)

		let inlineRowY = authorY + 22
		let dotSize: CGFloat = 12
		let slotWidth = innerWidth / CGFloat(inlineActionDots.count)
		for (index, dot) in inlineActionDots.enumerated() {
			let cx = pad + slotWidth * (CGFloat(index) + 0.5)
			dot.frame = CGRect(x: cx - dotSize / 2, y: inlineRowY, width: dotSize, height: dotSize)
			dot.alpha = isSideRail ? 0 : 1
		}

		let railTop = wifiIcon.frame.maxY + 18
		let railBottom = bounds.height - 22
		let railHeight = max(80, railBottom - railTop)
		let railStep = railHeight / CGFloat(railActionDots.count)
		let railDotSize: CGFloat = 14
		let railX = bounds.width - barWidth + (barWidth - railDotSize) / 2
		for (index, dot) in railActionDots.enumerated() {
			let cy = railTop + railStep * (CGFloat(index) + 0.5)
			dot.frame = CGRect(x: railX, y: cy - railDotSize / 2, width: railDotSize, height: railDotSize)
			dot.alpha = isSideRail ? 1 : 0
		}

		let cardY = isSideRail ? (authorY + 24) : (inlineRowY + 22)
		let cardHeight = max(24, bounds.height - cardY - 12)
		card.frame = CGRect(x: pad, y: cardY, width: innerWidth, height: cardHeight)
	}
}

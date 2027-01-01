import UIKit

@MainActor
enum OfflinePlayerPageContent {
	case playback(OfflinePlayerLayout, OfflineMetadata)
	case unavailable(OfflinePlayerPageState.Unavailable, PlayerPageNavigationActions)
}

@MainActor
final class OfflinePlayerPageController: UIViewController {
	private let column = UIView()
	private let actionRail = OfflineCoverActionRailView()
	private let panel = UIView()
	private let playlist = VideoDetailPlaylistView(frame: .zero)
	private var drawer: PlaylistDrawerController?
	private var companion: UIViewController?
	private var showsPlaylist = false
	private let message = UIContentUnavailableView(configuration: UIContentUnavailableConfiguration.empty())
	private let navigation = PlayerChromeButtonRow(frame: .zero)
	private var metadata: OfflineMetadataController?
	private var layout: OfflinePlayerLayout?
	private var unavailable: OfflinePlayerPageState.Unavailable?
	private var onBack: (() -> Void)?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear
		panel.clipsToBounds = true
		panel.layer.cornerCurve = .continuous
		message.tintColor = .biliAccent
		for child in [column, actionRail, panel, playlist, message, navigation] {
			child.isHidden = true
			view.addSubview(child)
		}
	}

	func update(_ content: OfflinePlayerPageContent, cinematic: Bool = true, reduceTransparency: Bool, motion: AppMotionPreferences = .current,
				animate: @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() }) {
		loadViewIfNeeded()
		let style: UIUserInterfaceStyle = cinematic ? .dark : .light
		if overrideUserInterfaceStyle != style {
			overrideUserInterfaceStyle = style
			updateTraitsIfNeeded()
		}
		switch content {
		case .playback(let next, var data):
			if unavailable != nil { clearUnavailable() }
			layout = next
			let hasQueue = (data.playlistQueue?.totalCount ?? 0) > 1
			showsPlaylist = hasQueue && next.presentation != .stage && !next.isImmersive
			playlist.isHidden = !showsPlaylist
			playlist.column = next.geometry
			playlist.update(showsPlaylist ? data.playlistQueue : nil, playing: data.isPlaying,
							motion: motion, accent: .biliAccent, opaque: reduceTransparency,
							animated: !next.isImmersive, tap: data.onOpenQueue ?? {})
			column.isHidden = false
			column.isUserInteractionEnabled = !next.isImmersive
			column.accessibilityElementsHidden = next.isImmersive
			let child = installMetadataIfNeeded()
			let staged = next.presentation == .stage
			data.isSplit = next.isSplit
			data.presentation = next.presentation
			data.columnLayout = next.columnLayout(hasPlaylist: showsPlaylist)
			if staged && companion == nil {
				panel.frame = next.companionFrame(in: view.bounds,
												  rightToLeft: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
			}
			if staged && !hasQueue {
				var related = data
				related.presentation = nil
				related.relatedOnly = true
				related.columnLayout = nil
				related.onScroll = nil
				related.onHeroHeight = nil
				let other = (companion as? OfflineMetadataController) ?? OfflineMetadataController()
				installCompanion(other)
				other.update(related)
				data.otherDownloads = []
			} else if staged {
				if drawer == nil {
					let controller = PlaylistDrawerController(player: .shared)
					controller.embeddedInPanel = true
					let navigation = PlayerDrawerNavigation.make(root: controller, overlay: cinematic)
					navigation.view.tintColor = .biliAccent
					installCompanion(navigation)
					drawer = controller
				} else if let nav = companion as? UINavigationController {
					nav.overrideUserInterfaceStyle = cinematic ? .dark : .light
				}
			} else {
				removeCompanion()
			}
			panel.isHidden = !staged
			DetailCompanionPanel.style(panel, cinematic: cinematic, reduced: reduceTransparency)
			animate { [self] in
				column.alpha = next.isImmersive ? 0 : 1
				layoutPanel(next)
			}
			child.update(data)
			let showRail = next.usesCoverSideRail && !next.isImmersive
			actionRail.isHidden = !showRail
			actionRail.isUserInteractionEnabled = showRail
			actionRail.accessibilityElementsHidden = !showRail
			if showRail {
				child.configureSideRail(actionRail)
			} else {
				actionRail.reset()
			}
		case .unavailable(let reason, let actions):
			removeMetadata()
			onBack = actions.onBack
			navigation.configure(leading: PlayerPageNavigationButtons.items(actions), trailing: [],
								 spacing: PlayerPageNavigationButtons.spacing)
			if unavailable != reason {
				unavailable = reason
				showUnavailable(reason)
			}
		}
		view.setNeedsLayout()
	}

	private func installMetadataIfNeeded() -> OfflineMetadataController {
		if let metadata { return metadata }
		let child = OfflineMetadataController()
		addChild(child)
		column.addSubview(child.view)
		child.didMove(toParent: self)
		metadata = child
		return child
	}

	func applyGeometry(_ next: OfflinePlayerLayout) {
		layout = next
		metadata?.applyGeometry(next.columnLayout(hasPlaylist: showsPlaylist))
	}

	private func installCompanion(_ child: UIViewController) {
		guard companion !== child else { return }
		removeCompanion()
		companion = child
		addChild(child)
		DetailCompanionPanel.embed(child.view, in: panel)
		child.didMove(toParent: self)
	}

	private func removeCompanion() {
		guard let companion else { return }
		companion.willMove(toParent: nil)
		drawer?.detach()
		drawer = nil
		(companion as? OfflineMetadataController)?.tearDown()
		companion.view.removeFromSuperview()
		companion.removeFromParent()
		self.companion = nil
	}

	private func removeMetadata() {
		layout = nil
		removeCompanion()
		column.isHidden = true
		actionRail.reset()
		actionRail.isHidden = true
		playlist.reset()
		playlist.isHidden = true
		panel.isHidden = true
		guard let metadata else { return }
		metadata.willMove(toParent: nil)
		metadata.tearDown()
		metadata.view.removeFromSuperview()
		metadata.removeFromParent()
		self.metadata = nil
	}

	private func showUnavailable(_ reason: OfflinePlayerPageState.Unavailable) {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		config.image = UIImage(systemName: "questionmark.folder")
		config.text = reason == .missing ? String(localized: "Not Available") : String(localized: "Download unavailable")
		config.secondaryText = String(localized: "Downloaded files are missing or corrupt.")
		config.button = .filled()
		config.button.title = String(localized: "Back")
		config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.onBack?() }
		message.configuration = config
		message.isHidden = false
		navigation.isHidden = false
	}

	private func clearUnavailable() {
		unavailable = nil
		onBack = nil
		navigation.reset()
		navigation.isHidden = true
		message.isHidden = true
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if let layout {
			layoutPanel(layout)
		} else if unavailable != nil {
			let bounds = view.bounds
			let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
			let inset = PlayerPageNavigationButtons.inlineHorizontalPadding
			let width = min(PlayerPageNavigationButtons.slotWidth, max(0, bounds.width - 2 * inset))
			navigation.frame = CGRect(x: rtl ? bounds.maxX - inset - width : bounds.minX + inset,
									  y: bounds.minY + view.safeAreaInsets.top + PlayerPageNavigationButtons.topPadding,
									  width: width, height: PlayerPageNavigationButtons.buttonSize)
			message.frame = CGRect(x: bounds.minX, y: navigation.frame.maxY, width: bounds.width,
								   height: max(0, bounds.maxY - navigation.frame.maxY))
		}
	}

	private func layoutPanel(_ layout: OfflinePlayerLayout) {
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		column.frame = layout.metadataFrame(in: view.bounds, rightToLeft: rtl)
		metadata?.view.frame = column.bounds
		if layout.usesCoverSideRail {
			actionRail.frame = DuoCoverActionRailView.railFrame(in: view, safeArea: view.playerSafeInsets)
		}
		if companion != nil {
			panel.frame = layout.companionFrame(in: view.bounds, rightToLeft: rtl)
			companion?.view.frame = panel.bounds
		}
		if showsPlaylist {
			let safe = view.safeAreaLayoutGuide.layoutFrame.intersection(column.frame)
			guard !safe.isNull else { return }
			let size = playlist.sizeThatFits(safe.size)
			playlist.frame = CGRect(x: safe.minX, y: safe.maxY - size.height, width: safe.width, height: size.height)
		}
	}

	func tearDown() {
		removeMetadata()
		clearUnavailable()
	}
}

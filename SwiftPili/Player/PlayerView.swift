import Combine
import SwiftUI
import UIKit

@MainActor @Observable
final class PlayerStagePreferences: NSObject {
	static let shared = PlayerStagePreferences()

	struct ControlValues: Equatable {
		let danmaku: Bool
		let highEnergy: Bool
		let loading: String
		let persistence: String
		let legacySpeed: Bool

		init(_ defaults: UserDefaults) {
			danmaku = DanmakuFeatureGate.isEnabled(defaults)
			highEnergy = defaults.object(forKey: PlayerPlaybackPreferences.highEnergyBarEnabledKey) as? Bool ?? true
			loading = defaults.string(forKey: PlayerPlaybackPreferences.loadingDisplayModeKey) ?? ""
			persistence = defaults.string(forKey: PlayerPlaybackPreferences.speedCapsulePersistenceKey) ?? ""
			legacySpeed = defaults.bool(forKey: "show_network_speed")
		}
	}

	struct Snapshot: Equatable {
		let controls: ControlValues
		var danmaku: Bool { controls.danmaku }
		var highEnergy: Bool { controls.highEnergy }
		var loading: String { controls.loading }
		var persistence: String { controls.persistence }
		var legacySpeed: Bool { controls.legacySpeed }
		let summaryEnabled: Bool
		let episodeMode: String
		let appearance: String
		let duoCoverPlayerMode: DuoCoverPlayerMode
		let duoCoverAdaptiveStatusBar: Bool
		let coverFollowsControls: Bool
		let innerHidesStatusBar: Bool
		let doubleTapStep: Int?
		let resistance: SeekBarResistance
		var duoCoverBleedRatio: Double { duoCoverPlayerMode.bleedRatio }
		let liveImmersiveMode: LiveImmersivePresentationMode

		init(_ defaults: UserDefaults) {
			controls = ControlValues(defaults)
			summaryEnabled = defaults.object(forKey: PlayerPlaybackPreferences.aiVideoSummaryEnabledKey) as? Bool ?? true
			episodeMode = defaults.string(forKey: VideoEpisodeDrawerDisplayMode.storageKey) ?? VideoEpisodeDrawerDisplayMode.list.rawValue
			appearance = defaults.string(forKey: AppearanceMode.storageKey) ?? AppearanceMode.system.rawValue
			typealias Prefs = PlayerPlaybackPreferences
			coverFollowsControls = defaults.bool(forKey: Prefs.coverFollowsControlsKey)
			innerHidesStatusBar = defaults.bool(forKey: Prefs.innerHidesStatusBarKey)
			doubleTapStep = defaults.bool(forKey: Prefs.doubleTapSeekKey) ? Prefs.doubleTapSeconds(from: defaults) : nil
			resistance = Prefs.seekResistance(from: defaults)
			duoCoverPlayerMode = PlayerPlaybackPreferences.duoCoverPlayerMode(from: defaults)
			duoCoverAdaptiveStatusBar = PlayerPlaybackPreferences.duoCoverAdaptiveStatusBar(from: defaults)
			liveImmersiveMode = PlayerPlaybackPreferences.liveImmersiveMode(from: defaults)
		}
	}

	private let defaults: UserDefaults
	private(set) var snapshot: Snapshot
	private var controlValues: ControlValues

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		let initial = Snapshot(defaults)
		snapshot = initial
		controlValues = initial.controls
		super.init()
		NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
											   name: UserDefaults.didChangeNotification, object: defaults)
	}

	@objc nonisolated private func defaultsChanged() {
		if Thread.isMainThread {
			MainActor.assumeIsolated { self.refresh() }
		} else {
			Task { @MainActor [weak self] in self?.refresh() }
		}
	}

	private func refresh() {
		let next = Snapshot(defaults)
		if next.controls != controlValues { controlValues = next.controls }
		if next != snapshot { snapshot = next }
	}

	var controls: PlayerControlsContainer.Preferences {
		makeControls(controlValues)
	}

	func currentControls() -> PlayerControlsContainer.Preferences {
		// Track only control changes, but don't depend on notification delivery for freshness.
		access(keyPath: \.controlValues)
		return makeControls(ControlValues(defaults))
	}

	private func makeControls(_ value: ControlValues) -> PlayerControlsContainer.Preferences {
		return .init(danmaku: Binding(get: { DanmakuFeatureGate.isEnabled(self.defaults) },
									   set: { self.defaults.set($0, forKey: DanmakuFeatureGate.defaultsKey) }),
					 highEnergy: value.highEnergy, loading: value.loading, persistence: value.persistence,
					 legacySpeed: value.legacySpeed)
	}
}

/// The native container and its environment can mount in either order. Neither
/// the current source nor the controller should be kept alive by the page state.
@MainActor
final class PlayerViewportTarget {
	@MainActor
	final class Source: UIView {
		weak var target: PlayerViewportTarget?
		var apply: ((PlayerViewportController) -> Void)?
		fileprivate var retired = false

		func disconnect() {
			if target?.source === self {
				target?.source = nil
				target?.controller?.detach()
			}
			target = nil
			apply = nil
		}
	}

	private weak var source: Source?
	weak var controller: PlayerViewportController? {
		didSet {
			guard oldValue !== controller else { return }
			oldValue?.detach()
			if let controller { source?.apply?(controller) }
		}
	}

	func bind(_ next: Source, apply: @escaping (PlayerViewportController) -> Void) {
		guard !next.retired else { return }
		if next.target !== self { next.disconnect() }
		if source !== next {
			source?.retired = true
			source?.disconnect()
		}
		source = next
		next.target = self
		next.apply = apply
		if let controller { apply(controller) }
	}
}

final class PlayerStageController: UIViewController {
	struct Drawer {
		let id: UUID
		let page: PlayerLandscapeDrawerPage
		let enhancementRows: [PlayerFormSection]?
		let dismiss: () -> Void
	}

	struct Overlays {
		let insets: PlayerChromeInsets
		let drawer: Drawer?
		let stats: PlayerGestureDisplay?
		let currentOwner: Bool
	}

	enum Chrome {
		case none
		case standard(PlayerControlsInput, visible: Bool)
		case portrait(PlayerPortraitChromeController.Configuration, visible: Bool)
		case cast(cover: String?, live: Bool, insets: PlayerChromeInsets, fullscreen: Bool,
				  reserved: Bool, back: (() -> Void)?, toggle: () -> Void)
	}

	private final class StageRoot: UIView {
		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			let hit = super.hitTest(point, with: event)
			return hit === self ? nil : hit
		}
	}

	let media = PlayerMediaStageView()
	private let keyboardBus = PlayerKeyboardBusView()
	private var activeForStatus = false
	var isInlineScrollCondensing = false {
		didSet {
			guard oldValue != isInlineScrollCondensing else { return }
			media.isInlineScrollCondensing = isInlineScrollCondensing
			if !isInlineScrollCondensing {
				if let standard {
					let next = frame(for: standard)
					if standard.frame != next { standard.frame = next }
				}
				if activeForStatus {
					DuoAdaptiveStatusBarController.shared.update(stage: self, active: true, animated: false)
				}
			}
		}
	}
	private(set) var standard: PlayerControlsContainer?
	private(set) var portrait: PlayerPortraitChromeController?
	private(set) var cast: CastStageController?
	private var fadingChrome: UIView?
	private(set) var drawer: PlayerLandscapeDrawerController?
	private var drawerID: UUID?
	private var stats: PlayerStatsOverlayView?
	var fullscreenPanes: DetailSplitPolicy.Panes? {
		didSet { viewIfLoaded?.setNeedsLayout() }
	}

	override func loadView() {
		view = StageRoot()
		overrideUserInterfaceStyle = .dark
		install(media)
		keyboardBus.isUserInteractionEnabled = false
		view.addSubview(keyboardBus)
	}

	private func frame(for layer: UIView) -> CGRect {
		guard let fullscreenPanes else { return view.bounds }
		return layer === media ? fullscreenPanes.primary : fullscreenPanes.companion
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if activeForStatus && !isInlineScrollCondensing {
			DuoAdaptiveStatusBarController.shared.update(stage: self, active: true, animated: false)
		}
		for layer in view.subviews where layer !== keyboardBus {
			if isInlineScrollCondensing, layer === standard, layer.isHidden { continue }
			let next = frame(for: layer)
			if layer.frame != next { layer.frame = next }
		}
	}

	private func install(_ layer: UIView) {
		layer.frame = frame(for: layer)
		layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(layer)
	}

	private func install(_ child: UIViewController) {
		addChild(child)
		install(child.view)
		child.didMove(toParent: self)
	}

	func bind(_ input: PlayerMediaStageView.Input, chrome: Chrome, panels: PlayerMorePanelController,
			  overlays: Overlays? = nil,
			  environment: AppServiceEnvironment, motion: AppMotionPreferences,
			  preferences: PlayerControlsContainer.Preferences, disablesAnimations: Bool = false) {
		loadViewIfNeeded()
		media.bind(input, scale: environment.displayScale, showNetworkSpeed: preferences.resolvedShowNetworkSpeed)
		keyboardBus.configure(active: input.active && !input.player.fullscreenDanmakuComposerPresented,
							  player: input.player, bus: .shared)
		let animated = !disablesAnimations && view.window != nil && !environment.effectiveReduceMotion
		let previous = standard ?? portrait?.viewIfLoaded ?? cast?.viewIfLoaded
		let replacing: Bool
		switch chrome {
		case .standard: replacing = standard == nil
		case .portrait: replacing = portrait == nil
		case .cast: replacing = cast == nil
		case .none: replacing = previous != nil
		}
		if replacing || disablesAnimations {
			fadingChrome?.removeFromSuperview()
			fadingChrome = nil
		}
		let fade: Bool
		if case .none = chrome { fade = false }
		else { fade = animated && replacing && previous != nil }
		if fade, let previous, previous.alpha > 0, let snapshot = previous.snapshotView(afterScreenUpdates: false) {
			fadingChrome = snapshot
			snapshot.isUserInteractionEnabled = false
			snapshot.accessibilityElementsHidden = true
			install(snapshot)
			UIView.animate(withDuration: AppMotionPolicy.duration(for: .control, reduceMotion: false),
						   delay: 0, options: [.allowUserInteraction, .curveEaseInOut]) {
				snapshot.alpha = 0
			} completion: { [weak self] _ in
				snapshot.removeFromSuperview()
				if self?.fadingChrome === snapshot { self?.fadingChrome = nil }
			}
		}
		switch chrome {
		case .none:
			removeStandard()
			removePortrait()
			removeCast()
		case .standard(let configuration, let visible):
			removePortrait()
			removeCast()
			let controls = standard ?? PlayerControlsContainer(frame: view.bounds)
			let fresh = standard == nil
			if fresh {
				standard = controls
				install(controls)
				controls.autoresizingMask = []
			}
			controls.setControlsVisible(visible)
			controls.bind(configuration, display: .init(environment, motion: motion), panels: panels,
						  preferences: preferences)
			if fade { controls.alpha = 0 }
			show(controls, visible: visible, enabled: environment.isEnabled, animated: fade || animated && !fresh)
		case .portrait(let configuration, let visible):
			removeStandard()
			removeCast()
			let controller = portrait ?? PlayerPortraitChromeController()
			let fresh = portrait == nil
			if fresh { portrait = controller; install(controller) }
			controller.configure(configuration, environment: environment, danmakuEnabled: preferences.danmaku,
								 motion: motion)
			if fade { controller.view.alpha = 0 }
			show(controller.view, visible: visible, enabled: environment.isEnabled, animated: fade || animated && !fresh)
		case .cast(let cover, let live, let insets, let fullscreen, let reserved, let back, let toggle):
			removeStandard()
			removePortrait()
			let controller = cast ?? CastStageController(source: PlayerCastingController.shared)
			if cast == nil { cast = controller; install(controller) }
			controller.bind(coverURL: cover, isLive: live, chromeInsets: insets, isFullscreen: fullscreen,
							reservesInlineLeadingNavigationSlot: reserved, onBack: back, onToggleFullscreen: toggle)
			if fade { controller.view.alpha = 0 }
			show(controller.view, visible: true, enabled: environment.isEnabled, animated: fade)
		}
		activeForStatus = input.active
		DuoAdaptiveStatusBarController.shared.update(stage: self, active: input.active, animated: animated)
		updateOverlays(overlays, player: input.player, environment: environment, disablesAnimations: disablesAnimations)
	}

	func updateOverlays(_ overlays: Overlays?, player: PlayerViewModel, environment: AppServiceEnvironment,
						disablesAnimations: Bool = false) {
		let reduced = environment.effectiveReduceMotion
		let duration = disablesAnimations || view.window == nil ? 0 : AppMotionPolicy.duration(for: .control, reduceMotion: reduced)
		if let overlays, let request = overlays.drawer {
			let entering = drawerID == nil
			let controller = drawer ?? PlayerLandscapeDrawerController()
			drawerID = request.id
			if drawer == nil {
				drawer = controller
				install(controller)
				controller.setTransitionProgress(0)
			}
			controller.view.isUserInteractionEnabled = true
			controller.view.accessibilityElementsHidden = false
			controller.bind(request.page, chrome: overlays.insets, reduced: reduced,
							opaque: environment.effectiveReduceTransparency,
							enhancementRows: request.enhancementRows, dismiss: request.dismiss)
			if entering || disablesAnimations {
				controller.animatePresentation(visible: true, duration: duration, completion: {})
			}
		} else if let drawer, drawerID != nil || disablesAnimations {
			drawerID = nil
			drawer.view.isUserInteractionEnabled = false
			drawer.view.accessibilityElementsHidden = true
			drawer.animatePresentation(visible: false, duration: duration) { [weak self, weak drawer] in
				guard let self, self.drawerID == nil, self.drawer === drawer else { return }
				self.removeDrawer()
			}
		}
		if let drawer { view.bringSubviewToFront(drawer.view) }
		if let overlays, let gestures = overlays.stats {
			let overlay = stats ?? PlayerStatsOverlayView(frame: view.bounds)
			if stats == nil {
				stats = overlay
				overlay.clipsToBounds = true
				install(overlay)
				view.insertSubview(overlay, aboveSubview: media)
			}
			overlay.bind(player: player, gestureDisplay: gestures, currentOwner: overlays.currentOwner,
						 snapshot: nil, insets: overlays.insets, onPanelBounds: nil)
		} else {
			removeStats()
		}
	}

	private func removeDrawer() {
		guard let drawer else { return }
		self.drawer = nil
		drawerID = nil
		drawer.willMove(toParent: nil)
		drawer.detach()
		drawer.viewIfLoaded?.removeFromSuperview()
		drawer.removeFromParent()
	}

	private func removeStats() {
		stats?.unbind()
		stats?.removeFromSuperview()
		stats = nil
	}

	private func show(_ controls: UIView, visible: Bool, enabled: Bool, animated: Bool) {
		controls.isUserInteractionEnabled = enabled && visible
		controls.accessibilityElementsHidden = !visible
		let target: CGFloat = visible ? 1 : 0
		if visible {
			let next = frame(for: controls)
			if controls.frame != next { controls.frame = next }
			controls.isHidden = false
		}
		guard animated else {
			controls.layer.removeAnimation(forKey: "opacity")
			controls.alpha = target
			controls.isHidden = !visible
			return
		}
		guard controls.alpha != target else {
			if !visible { controls.isHidden = true }
			return
		}
		UIView.animate(withDuration: AppMotionPolicy.duration(for: .control, reduceMotion: false),
					   delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut],
					   animations: {
			controls.alpha = target
		}, completion: { _ in
			if controls.alpha < 0.01 { controls.isHidden = true }
		})
	}

	private func removeStandard() {
		standard?.reset()
		standard?.removeFromSuperview()
		standard = nil
	}

	private func removePortrait() {
		guard let portrait else { return }
		self.portrait = nil
		portrait.willMove(toParent: nil)
		portrait.detach()
		portrait.viewIfLoaded?.removeFromSuperview()
		portrait.removeFromParent()
	}

	private func removeCast() {
		guard let cast else { return }
		self.cast = nil
		cast.willMove(toParent: nil)
		cast.detach()
		cast.viewIfLoaded?.removeFromSuperview()
		cast.removeFromParent()
	}

	func detach() {
		activeForStatus = false
		DuoAdaptiveStatusBarController.shared.update(stage: self, active: false, animated: false)
		removeStats()
		removeDrawer()
		fadingChrome?.removeFromSuperview()
		fadingChrome = nil
		keyboardBus.detach()
		removeStandard()
		removePortrait()
		removeCast()
		media.detach()
	}
}

final class PlayerVerticalPagingCoordinator {
	struct Handlers {
		var canPagePrevious: @MainActor () -> Bool = { false }
		let begin: @MainActor () -> Bool
		let change: @MainActor (CGFloat) -> Void
		let end: @MainActor (CGFloat, CGFloat) -> Void
		let cancel: @MainActor () -> Void
	}

	private var handlers: Handlers?

	@MainActor
	func install(_ handlers: Handlers) {
		self.handlers = handlers
	}

	@MainActor
	func canPagePrevious() -> Bool { handlers?.canPagePrevious() ?? false }
	@MainActor
	func begin() -> Bool { handlers?.begin() ?? false }
	@MainActor
	func change(_ translation: CGFloat) { handlers?.change(translation) }
	@MainActor
	func end(_ translation: CGFloat, _ predictedEnd: CGFloat) {
		handlers?.end(translation, predictedEnd)
	}

	@MainActor
	func cancel() { handlers?.cancel() }
}

struct PlayerPageNavigationActions {
	let onBack: () -> Void
	let onHome: () -> Void
	let onDownload: (() -> Void)?
	let onReport: (() -> Void)?
	var pageOwnsInlineNavigation = false
	var onHideVideo: (() -> Void)?
	var onBlockOwner: (() -> Void)?
}

final class PlayerPanelHost: UIViewController {
	struct Context: Equatable {
		let aid: Int?
		let drawer: Bool
		let active: Bool
		let danmakuEnabled: Bool
	}

	private var appliedContext: Context?
	private var appliedID: UUID?
	private var retiringID: UUID?
	private var pendingUpdate: Task<Void, Never>?
	private weak var selection: PlayerPanelSelection?

	func bind(_ panels: PlayerPanelSelection, context: Context, syncHold: @escaping () -> Void) {
		pendingUpdate?.cancel()
		if selection !== panels {
			selection = panels
			appliedContext = nil
			appliedID = nil
			retiringID = nil
		}
		let id = panels.current?.id
		if !context.active { retiringID = id }
		if retiringID != id { retiringID = nil }
		guard context != appliedContext || appliedID != id || retiringID != nil else { return }
		// Defer observable writes until UIKit has received the complete stage update.
		pendingUpdate = Task { @MainActor [weak self, weak panels] in
			guard !Task.isCancelled, let self, let panels, selection === panels,
				  panels.current?.id == id else { return }
			if let retiringID {
				panels.dismiss(retiringID)
				self.retiringID = nil
			} else if let previous = appliedContext {
				if previous.aid != context.aid && panels.showsComments {
					panels.dismiss(id)
				} else if previous.drawer != context.drawer {
					panels.changeDrawerMode(isDrawer: context.drawer)
				}
			}
			appliedContext = context
			appliedID = panels.current?.id
			pendingUpdate = nil
			if context.active { syncHold() }
		}
	}

	struct Request {
		let id: UUID
		let sheet: PlayerPanelSelection.Sheet
		let player: PlayerViewModel
		let danmaku: DanmakuPresentation
		let accent: UIColor
		var style: UIUserInterfaceStyle = .unspecified
	}

	private let sheet = PageNavigationSheet()
	private var request: Request?
	private var activeID: UUID?
	private var onClose: ((UUID) -> Void)?
	private var retry: Task<Void, Never>?
	private var dismissing = false

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		schedule()
	}

	func update(_ next: Request?, onClose: @escaping (UUID) -> Void) {
		self.onClose = onClose
		request = next
		if let next, next.id == activeID {
			if let nav = sheet.root?.navigationController {
				nav.view.tintColor = next.accent
				if next.style != .unspecified, nav.overrideUserInterfaceStyle != next.style {
					nav.overrideUserInterfaceStyle = next.style
					nav.syncReadingSheetSurface()
				}
			}
			if let controller = sheet.root as? DanmakuPanelSheetController {
				controller.configure(presentation: next.danmaku, accent: next.accent) { [weak self, id = next.id] in
					self?.close(id)
				}
			}
			return
		}
		if next != nil || activeID != nil { schedule() }
	}

	func detach() {
		pendingUpdate?.cancel()
		pendingUpdate = nil
		selection = nil
		retiringID = nil
		appliedContext = nil
		appliedID = nil
		retry?.cancel()
		retry = nil
		request = nil
		activeID = nil
		onClose = nil
		sheet.dismiss(animated: false)
	}

	private func schedule(after delay: Duration = .zero) {
		guard retry == nil, !dismissing else { return }
		retry = Task { @MainActor [weak self] in
			if delay != .zero { try? await Task.sleep(for: delay) }
			guard !Task.isCancelled, let self else { return }
			self.retry = nil
			self.reconcile()
		}
	}

	private func reconcile() {
		guard !dismissing, activeID != request?.id else { return }
		if activeID != nil {
			if let nav = sheet.root?.navigationController, nav.isBeingPresented || nav.isBeingDismissed {
				schedule(after: .milliseconds(100))
				return
			}
			activeID = nil
			dismissing = true
			let resume: () -> Void = { [weak self] in
				self?.dismissing = false
				self?.schedule()
			}
			if !sheet.dismiss(completion: resume) { resume() }
			return
		}
		guard let request, viewIfLoaded?.window != nil else { return }
		if let selection {
			guard selection.current?.id == request.id, retiringID != request.id,
				  appliedContext?.drawer == false, appliedContext?.active == true else { return }
		}
		var ancestor: UIViewController? = self
		while let host = ancestor {
			if host.isBeingDismissed || host.presentedViewController != nil {
				schedule(after: .milliseconds(200))
				return
			}
			ancestor = host.parent
		}
		presentPanel(request)
	}

	private func presentPanel(_ input: Request) {
		let id = input.id
		let close: () -> Void = { [weak self] in self?.close(id) }
		let root: UIViewController
		let cleanup: () -> Void
		switch input.sheet {
		case .playlist:
			let page = PlaylistDrawerController(player: input.player)
			page.onClose = close
			root = page
			cleanup = { page.detach() }
		case .chapters:
			let page = PlayerChapterListController(player: input.player, overlay: false)
			page.onClose = close
			root = page
			cleanup = { page.detach() }
		case .sponsor:
			let page = SponsorBlockPanelController(client: SponsorBlockPanelPlayer(vm: input.player), overlay: false)
			page.onClose = close
			root = page
			cleanup = { page.detach() }
		case .danmakuList:
			let page = DanmakuListController(player: input.player, overlay: false)
			page.onClose = close
			root = page
			cleanup = { page.detach() }
		case .subtitles:
			let page = PlayerSubtitleFormController(player: input.player, overlay: false)
			page.onClose = close
			root = page
			cleanup = { page.detach() }
		case .danmaku:
			let page = DanmakuPanelSheetController(presentation: input.danmaku)
			page.configure(presentation: input.danmaku, accent: input.accent, onClose: close)
			root = page
			cleanup = { page.detach() }
		}
		activeID = id
		let windowStyle = viewIfLoaded?.window?.traitCollection.userInterfaceStyle ?? .unspecified
		let resolvedStyle: UIUserInterfaceStyle
		if input.style != .unspecified {
			resolvedStyle = input.style
		} else {
			let rawAppearance = UserDefaults.standard.string(forKey: AppearanceMode.storageKey)
			let base = PlayerMoreFormController.sheetStyle(
				rawAppearance.flatMap { AppearanceMode(rawValue: $0) } ?? .system,
				windowStyle: windowStyle
			)
			resolvedStyle = input.player.isFullscreen
				? base
				: DetailSurfacePolicy.resolvedInterfaceStyle(windowStyle: base)
		}
		let accepted = sheet.present(root, from: self, detents: [.medium(), .large()], configure: { nav, regular in
			nav.overrideUserInterfaceStyle = resolvedStyle
			nav.view.tintColor = input.accent
			Self.configure(nav, sheet: input.sheet, regular: regular)
		}) { [weak self] in
			cleanup()
			guard let self, self.activeID == id else { return }
			self.activeID = nil
			if self.request?.id == id {
				self.request = nil
				self.onClose?(id)
			} else {
				self.schedule()
			}
		}
		if !accepted {
			activeID = nil
			cleanup()
			schedule(after: .milliseconds(200))
		}
	}

	static func configure(_ navigation: UINavigationController, sheet: PlayerPanelSelection.Sheet, regular: Bool) {
		navigation.configureReadingSheet()
		let danmaku = sheet == .danmaku
		navigation.setNavigationBarHidden(false, animated: false)
		if sheet == .subtitles {
			PlayerSubtitleFormController.configurePresentation(navigation)
			return
		}
		guard !regular, let presentation = navigation.sheetPresentationController else { return }
		presentation.prefersScrollingExpandsWhenScrolledToEdge = false
		presentation.largestUndimmedDetentIdentifier = nil
		if danmaku {
			let id = UISheetPresentationController.Detent.Identifier("player.danmaku")
			presentation.detents = [
				.custom(identifier: id) { [weak navigation] context in
					if let controller = navigation?.viewControllers.first as? DanmakuPanelSheetController {
						return controller.preferredSheetHeight(for: context)
					}
					return min(408, context.maximumDetentValue)
				},
				.large(),
			]
		}
	}

	private func close(_ id: UUID) {
		guard activeID == id, request?.id == id else { return }
		request = nil
		onClose?(id)
		schedule()
	}
}

@MainActor @Observable
final class PlayerPanelSelection {
	enum Sheet: Equatable { case danmaku, subtitles, playlist, chapters, sponsor, danmakuList }
	enum Destination {
		case sheet(Sheet)
		case comments
		case enhancement(PlayerVideoEnhancementPresentation)
		case equalizer(PlayerEqualizerDrawerRequest)
	}

	struct Presentation: Identifiable {
		let id = UUID()
		let destination: Destination
	}

	private(set) var current: Presentation?

	var sheet: Sheet? {
		guard case let .sheet(value) = current?.destination else { return nil }
		return value
	}

	var showsComments: Bool {
		if case .comments = current?.destination { return true }
		return false
	}

	func present(_ destination: Destination) {
		if case let .sheet(next) = destination, next == sheet { return }
		if case .comments = destination, showsComments { return }
		current = Presentation(destination: destination)
	}

	// A sheet may finish dismissing after a different panel (or a new copy) has opened.
	func dismiss(_ id: UUID?) {
		guard let id, current?.id == id else { return }
		current = nil
	}

	func changeDrawerMode(isDrawer: Bool) {
		guard let active = current else { return }
		switch active.destination {
		case .enhancement, .equalizer:
			if !isDrawer { current = nil }
		case .sheet:
			// Retire dismissal callbacks from the outgoing sheet or drawer.
			current = Presentation(destination: active.destination)
		case .comments:
			break
		}
	}
}

@MainActor @Observable
final class PlayerStageSession {
	let mountID = UUID()
	let panels = PlayerPanelSelection()
	let morePanels = PlayerMorePanelController()
	let gestures = PlayerSurfaceGestureSession()
	let display: PlayerGestureDisplay
	var swipeSeekBase: TimeInterval = 0
	@ObservationIgnored var swipeSeekHaptics: SeekScrubHaptics?
	@ObservationIgnored let seekSelectionFeedback = UISelectionFeedbackGenerator()
	@ObservationIgnored let seekLightImpact = UIImpactFeedbackGenerator(style: .light)
	@ObservationIgnored let seekBoundaryImpact = UIImpactFeedbackGenerator(style: .rigid)
	var verticalAdjustIsVolume = false
	@ObservationIgnored var verticalAdjustBase: Double = 0
	var portraitVerticalDragOffset: CGFloat = 0
	var isDraggingHairlineBar = false
	private(set) var doubleTapLikePulse: PortraitDoubleTapPulse?
	@ObservationIgnored private var pulseTask: Task<Void, Never>?
	private(set) var surfaceSize: CGSize = .zero

	init(display: PlayerGestureDisplay) { self.display = display }

	func publishSize(_ candidate: CGSize, context: PlayerSurfaceGeometryPublicationPolicy.Context) -> Bool {
		let decision = PlayerSurfaceGeometryPublicationPolicy.decision(
			for: candidate, context: context, currentPublishedSize: surfaceSize
		)
		if case let .publish(size) = decision { surfaceSize = size }
		return surfaceSize == candidate
	}

	func pulse(at location: CGPoint) {
		let pulse = PortraitDoubleTapPulse(location: location)
		doubleTapLikePulse = pulse
		pulseTask?.cancel()
		pulseTask = Task { @MainActor [weak self] in
			try? await Task.sleep(for: .milliseconds(650))
			guard !Task.isCancelled, let self, doubleTapLikePulse?.id == pulse.id else { return }
			doubleTapLikePulse = nil
			pulseTask = nil
		}
	}

	func clearTransientState() {
		panels.dismiss(panels.current?.id)
		portraitVerticalDragOffset = 0
		gestures.endPinch()
		isDraggingHairlineBar = false
		pulseTask?.cancel()
		pulseTask = nil
		doubleTapLikePulse = nil
	}
}

@MainActor
struct PlayerStageInput {
	let owner: String
	let surfaceRole: PlayerSurfaceRole
	let viewportTarget: PlayerViewportTarget
	let verticalPagingGestureSink: PlayerVerticalPagingCoordinator?
	let liveQualityControl: LiveQualityControl?
	let container: PlayerContainerPresentation
	let pageNavigationActions: PlayerPageNavigationActions?
	let showsAnimeOptions: Bool
	let fullscreenViewportAspect: CGFloat?
	let inlineViewportSize: CGSize?
	let inlineCornerRadius: CGFloat
	let isInlinePortraitImmersive: Bool
	let fullscreenSafeAreaInsets: EdgeInsets?
	let screenLease: PlayerOwnerLease?
	let presentationReceipt: PlayerPresentationReceipt?
	let fullscreenHostIdentity: UUID?
	let placeholderCoverURL: String?
	let showsLoadingIndicator: Bool
	var onStartDeferredPlayback: (@MainActor () -> Void)? = nil
	let endedRecommendations: [PlayerEndedRecommendation]
	let onSelectEndedRecommendation: ((PlayerEndedRecommendation) -> Void)?

	let appSceneID: UUID?
	let playerColorScheme: ColorScheme
	let stageContrast: ColorSchemeContrast
	let verticalSizeClass: UserInterfaceSizeClass?
	let reduceMotion: Bool
	let reduceTransparency: Bool
	let motion: AppMotionPreferences
	let session: PlayerStageSession

	private var vm: PlayerViewModel { PlayerViewModel.shared }
	private var appearanceRaw: String { PlayerStagePreferences.shared.snapshot.appearance }
	private var danmakuEnabled: Bool { PlayerStagePreferences.shared.snapshot.danmaku }
	private var panels: PlayerPanelSelection { session.panels }
	private var gestureDisplay: PlayerGestureDisplay { session.display }
	private var isSeeking: Bool {
		get { gestureDisplay.isSeeking }
		nonmutating set { gestureDisplay.isSeeking = newValue }
	}
	private var surfaceGestures: PlayerSurfaceGestureSession { session.gestures }
	private var swipeSeekActive: Bool { surfaceGestures.phase == .seek }
	private var verticalAdjustActive: Bool { surfaceGestures.phase == .adjust }
	private var portraitDismissDragActive: Bool { surfaceGestures.phase == .dismiss }
	private var surfaceHoldEngaged: Bool { surfaceGestures.phase == .hold }
	private var allocatedInlineViewport: CGSize? {
		PlayerViewportController.Layout.allocatedInlineSize(
			inlineViewportSize, role: surfaceRole, fullscreen: vm.isFullscreen
		)
	}

	private var resolvedContainerHeight: CGFloat {
		if let height = allocatedInlineViewport?.height, height > 0 { return height }
		return session.surfaceSize.height
	}

	private var isFullscreenPresentation: Bool {
		surfaceRole == .fullscreen || vm.isFullscreen
	}

	private var isImmersiveStagePresentation: Bool {
		isFullscreenPresentation || isInlinePortraitImmersive
	}

	private var isHovering: Bool {
		surfaceRole == .fullscreen && viewportTarget.controller?.fullscreenPanes != nil
	}

	private var isFullscreenLandscapePresentation: Bool {
		guard isFullscreenPresentation else { return false }
		if isHovering { return true }
		if DeviceCapability.supportsOrientationLock, AppOrientation.shared.mask.contains(.landscape) {
			return true
		}
		if let aspect = fullscreenViewportAspect, aspect > 1.02 {
			return true
		}
		return false
	}

	private var isPortraitImmersiveFullscreen: Bool {
		(isInlinePortraitImmersive
			|| (isFullscreenPresentation && vm.isPortraitContent && !isFullscreenLandscapePresentation && vm.portraitFullscreenContext != nil))
			&& vm.mode != .live
	}

	private var portraitCommentContext: PlayerPortraitFullscreenContext? {
		guard isOwner,
			  isInlinePortraitImmersive || (surfaceRole == .fullscreen && vm.isFullscreen && vm.isPortraitContent),
			  let context = vm.portraitFullscreenContext, context.ownerLease == screenLease,
			  !context.commentsClosed, context.commentsRequest != nil else { return nil }
		return context
	}

	private func openPortraitComments() {
		guard portraitCommentContext != nil else { return }
		panels.present(.comments)
	}

	private var usesLandscapeDanmakuDrawer: Bool {
		surfaceRole == .fullscreen && vm.isFullscreen && !isPortraitImmersiveFullscreen
	}

	private func panelBinding(_ sheet: PlayerPanelSelection.Sheet) -> Binding<Bool> {
		let id = panels.sheet == sheet ? panels.current?.id : nil
		return Binding(
			get: { panels.sheet == sheet },
			set: { presented in
				if presented { panels.present(.sheet(sheet)) }
				else { panels.dismiss(id) }
			}
		)
	}

	private var sheetRequest: PlayerPanelHost.Request? {
		guard !usesLandscapeDanmakuDrawer, surfaceLease != nil, let active = panels.current,
			  case let .sheet(sheet) = active.destination,
			  sheet != .danmaku || danmakuEnabled else { return nil }
		return .init(id: active.id, sheet: sheet, player: vm,
					 danmaku: DanmakuHostView.presentation(
						forViewportHeight: resolvedContainerHeight,
						isFullscreen: isImmersiveStagePresentation
					 ),
					 accent: sheet == .danmaku ? UIColor(AccentStore.shared.badgeFill) : .biliAccent,
					 style: playerColorScheme == .dark ? .dark : .light)
	}

	private func syncSettingsHoldIfOwner() {
		guard surfaceLease != nil else { return }
		vm.setDanmakuSettingsHold(panels.current != nil && (panels.sheet != .danmaku || danmakuEnabled))
	}

	private var isActiveCastingForOwner: Bool {
		isOwner && PlayerCastingController.shared.isActiveCasting
	}

	private var isActiveCastSheetHost: Bool {
		guard isOwner else { return false }
		switch surfaceRole {
		case .inline:
			return !vm.isFullscreen && !vm.isFullscreenPresentationActive
		case .fullscreen:
			return vm.isFullscreen
		case .miniPlayer:
			return false
		}
	}

	private func dismissAllSidePanels() {
		panels.dismiss(panels.current?.id)
		syncSettingsHoldIfOwner()
	}

	private func canEditLandscapeEnhancement(_ request: PlayerVideoEnhancementPresentation) -> Bool {
		guard isOwner, case let .enhancement(active) = panels.current?.destination,
			  active.id == request.id,
			  ExperimentalSettingsStore.shared.isCurrentAccess(request.scope.access),
			  screenLease == request.scope.screenLease,
			  presentationReceipt == request.scope.receipt,
			  fullscreenHostIdentity == request.scope.hostIdentity,
			  vm.activeSurfaceLease == request.scope.surfaceLease,
			  vm.decoderRecoverySource() == request.scope.source,
			  vm.loadGeneration == request.scope.loadGeneration else {
			return false
		}
		let backend = vm.backend
		return ObjectIdentifier(backend) == request.scope.backend
			&& backend.runtimeGeneration == request.scope.backendGeneration
	}

	private var activePortraitFullscreenContext: PlayerPortraitFullscreenContext? {
		guard let screenLease,
			  vm.portraitFullscreenContext?.ownerLease == screenLease else {
			return nil
		}
		return vm.portraitFullscreenContext
	}

	private var containerAspect: CGFloat {
		if isFullscreenPresentation {
			return fullscreenViewportAspect ?? PlayerFullscreenViewportPolicy.fallbackAspect
		}
		if let size = allocatedInlineViewport, size.width > 0, size.height > 0 {
			return size.width / size.height
		}
		if let aspect = vm.videoAspectRatio, aspect.isFinite, aspect > 0.1 {
			return aspect
		}
		if vm.isPortraitContent, vm.mode != .live {
			return vm.inlineCondensed ? 16.0 / 9.0 : 3.0 / 4.0
		}
		return 16.0 / 9.0
	}

	private var chromeInsets: PlayerChromeInsets {
		let insets: EdgeInsets
		if let fullscreenSafeAreaInsets {
			insets = fullscreenSafeAreaInsets
		} else {
			let window = AppWindowMetrics.safeAreaInsets
			insets = EdgeInsets(
				top: window.top,
				leading: window.left,
				bottom: window.bottom,
				trailing: window.right
			)
		}
		return PlayerChromeInsets.resolve(
			presentation: resolvedPresentation,
			windowTop: insets.top,
			windowBottom: insets.bottom,
			windowLeft: insets.leading,
			windowRight: insets.trailing,
			isPortraitViewport: isPortraitImmersiveFullscreen || containerAspect <= 1.0
		)
	}

	private var resolvedPresentation: PlayerContainerPresentation {
		(isFullscreenPresentation || isInlinePortraitImmersive) ? .fullscreen : container
	}

	private var transportPlacement: PlayerTransportPlacement {
		PlayerTransportPlacement.resolve(presentation: resolvedPresentation)
	}

	private var isOwner: Bool {
		guard let screenLease, vm.isCurrentOwner(screenLease, in: appSceneID) else { return false }
		guard let presentationReceipt else { return surfaceRole == .inline }
		guard let fullscreenHostIdentity else { return false }
		return vm.isCurrentPresentationReceipt(presentationReceipt, hostIdentity: fullscreenHostIdentity)
	}

	private var mountID: UUID { session.mountID }

	private var ownsMount: Bool {
		guard isOwner, let screenLease else { return false }
		return vm.routeOwnership.ownsMount(mountID, owner: screenLease, role: surfaceRole)
	}

	private var surfaceLease: PlayerSurfaceLease? {
		guard ownsMount, let screenLease else { return nil }
		return vm.surfaceLease(matching: screenLease, role: surfaceRole)
	}

	private func mountScreenSurface() {
		guard isOwner, let screenLease else {
			releaseScreenSurface()
			return
		}
		if let retiring = vm.routeOwnership.mount(mountID, owner: screenLease, role: surfaceRole, target: viewportTarget) {
			vm.releaseSurfaceSlot(lease: retiring)
		}
		let returning = surfaceLease != nil
		claimScreenSurfaceIfCurrent()
		if returning, UIApplication.shared.applicationState == .active {
			vm.restoreForegroundSurfaceIfNeeded()
		}
		syncInlineEndedRecommendationsIfNeeded()
	}

	private func releaseScreenSurface() {
		if let lease = vm.routeOwnership.unmount(mountID) {
			vm.releaseSurfaceSlot(lease: lease)
		}
	}

	private func claimScreenSurfaceIfCurrent() {
		guard ownsMount, let screenLease else { return }
		vm.routeOwnership.bindActiveSceneIfUnbound(appSceneID)
		guard vm.activeSurfaceLease == nil else { return }
		_ = vm.claimSurfaceSlot(ownerLease: screenLease, role: surfaceRole)
	}

	private var controlAnimation: Animation? {
		guard !reduceMotion else { return nil }
		return .easeInOut(
			duration: AppMotionPolicy.duration(for: .control, reduceMotion: false)
		)
	}

	private var microControlAnimation: Animation? {
		guard !reduceMotion else { return nil }
		return .easeInOut(
			duration: AppMotionPolicy.duration(for: .microControl, reduceMotion: false)
		)
	}

	private var ownerPlaybackError: String? {
		isOwner ? (vm.error ?? vm.videoPresentationFailureMessage) : nil
	}

	private var isPlaybackUnavailable: Bool {
		ownerPlaybackError != nil
	}

	private var isPlaybackEnded: Bool {
		isOwner && vm.playbackEnded && !isPlaybackUnavailable
	}

	private var resolvedEndedRecommendations: [PlayerEndedRecommendation] {
		if !endedRecommendations.isEmpty {
			return endedRecommendations
		}
		guard isOwner,
			  let screenLease,
			  vm.session.endedRecommendationsOwnerLease == screenLease else {
			return []
		}
		return vm.endedRecommendations
	}

	private var resolvedOnSelectEndedRecommendation: ((PlayerEndedRecommendation) -> Void)? {
		if let onSelectEndedRecommendation {
			return { recommendation in
				vm.cancelEndedAutoAdvance()
				onSelectEndedRecommendation(recommendation)
			}
		}
		guard isOwner,
			  let screenLease,
			  vm.session.endedRecommendationsOwnerLease == screenLease,
			  let handler = vm.onSelectEndedRecommendation else {
			return nil
		}
		return { recommendation in
			vm.cancelEndedAutoAdvance()
			handler(recommendation)
		}
	}

	private func syncInlineEndedRecommendationsIfNeeded() {
		guard surfaceRole == .inline,
			  ownsMount,
			  let screenLease,
			  !endedRecommendations.isEmpty || onSelectEndedRecommendation != nil else {
			return
		}
		vm.syncEndedRecommendations(
			endedRecommendations,
			ownerLease: screenLease,
			onSelect: onSelectEndedRecommendation
		)
	}

	private var hasRenderedFirstFrameForOwner: Bool {
		isOwner && vm.hasRenderedFirstFrame && vm.currentURL != nil
	}

	private var resolvedPlaceholderCoverURL: String? {
		if let placeholderCoverURL, !placeholderCoverURL.isEmpty {
			return placeholderCoverURL
		}
		if isOwner, let ambientCover = vm.ambientCoverURL, !ambientCover.isEmpty {
			return ambientCover
		}
		return nil
	}

	private var usableCoverViewportSize: CGSize? {
		if let size = allocatedInlineViewport, PlayerStageCover.usable(size) { return size }
		return PlayerStageCover.usable(session.surfaceSize) ? session.surfaceSize : nil
	}

	private var showsUnifiedInlineAmbient: Bool {
		guard surfaceRole == .inline, !isImmersiveStagePresentation,
			  isOwner, let screenLease,
			  !reduceTransparency,
			  vm.ambientModeEnabled,
			  ExperimentalSettingsPolicy.isAllowed(.ambient),
			  vm.isAmbientVideoLoaded(for: screenLease),
			  !isPlaybackUnavailable,
			  vm.unavailability == nil else { return false }
		return true
	}

	func makeConfiguration() -> PlayerViewportController.Configuration {
		let isFullscreenTransitioning = surfaceRole == .fullscreen
			&& PlayerFullscreenTransitionState.shared.isGeometryTransitioning
		let layout = PlayerViewportController.Layout.resolve(
			immersive: isImmersiveStagePresentation, portraitImmersive: isPortraitImmersiveFullscreen,
			aspect: containerAspect, dragOffset: session.portraitVerticalDragOffset,
			inlineRadius: inlineCornerRadius, restoringInline: vm.isPiPRestoringInline
		)
		let stageFrame = PlayerStageFrame.resolve(
			isOwner: isOwner, casting: isActiveCastingForOwner, unavailable: isPlaybackUnavailable,
			rendered: hasRenderedFirstFrameForOwner, freeze: vm.freezeFrame, outgoing: vm.outgoingRouteStill(for: owner)
		)
		let showsCoverProgress = showsLoadingIndicator
			&& onStartDeferredPlayback == nil
			&& (!isOwner || vm.playbackIntent != .pausedByUser)
		let leadingReserve: CGFloat = !isFullscreenPresentation || isPortraitImmersiveFullscreen
			? Self.systemBackEdgeReserve : 0
		let drawer = stageDrawer
		let insets = chromeInsets
		let stage = PlayerViewportController.Configuration(input: .init(
				player: vm,
				backdrop: .init(lease: isOwner && !isActiveCastingForOwner ? screenLease : nil,
								immersive: isImmersiveStagePresentation, portrait: isPortraitImmersiveFullscreen,
								inline: surfaceRole == .inline, unified: showsUnifiedInlineAmbient,
								fallbackCoverURL: resolvedPlaceholderCoverURL,
								reduceTransparency: reduceTransparency, increasedContrast: stageContrast == .increased,
								reduceMotion: reduceMotion, animateGround: !motion.reducesGeometry),
				generation: vm.playerGeneration,
				renderLease: vm.currentURL != nil || vm.retainsRecoveryRenderContainer(owner: owner) ? surfaceLease : nil,
				cornerRadius: layout.radius, casting: isActiveCastingForOwner,
				active: surfaceLease != nil,
				danmakuInset: !isActiveCastingForOwner && PlayerDanmakuMountPolicy.shouldMount(
					mode: vm.mode, source: vm.currentURL, isOwner: isOwner, hasSurfaceLease: surfaceLease != nil,
					enabled: danmakuEnabled, hasOfflineDanmaku: vm.hasRegisteredOfflineDanmaku
				) ? (isPortraitImmersiveFullscreen ? insets.top : 0) : nil,
				frame: stageFrame,
				cover: PlayerStageCover(url: resolvedPlaceholderCoverURL, viewport: usableCoverViewportSize,
										portraitImmersive: isPortraitImmersiveFullscreen),
				coverProgress: showsCoverProgress,
				buffering: isOwner && vm.isBuffering && stageFrame != .firstFrame && !isActiveCastingForOwner,
				suppressSpinner: PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
					isSeeking: isSeeking, isSwipeSeeking: swipeSeekActive,
					isDraggingHairlineBar: session.isDraggingHairlineBar, isVerticalAdjusting: verticalAdjustActive,
					hasDanmakuPopover: DanmakuTapCoordinator.shared.selectedBullet != nil,
					isPlaybackUnavailable: isPlaybackUnavailable, isPlaybackEnded: isPlaybackEnded
				),
				onSize: publishSurfaceSizeIfAllowed,
				touch: .init(leadingReserve: leadingReserve, paging: verticalPagingGestureSink != nil,
							 enabled: surfaceInputEnabled, send: handleSurfaceEvent),
				lifecycle: stageLifecycle, paging: pagingBinding(leadingReserve: leadingReserve), status: playbackStatus(insets: insets)
			), chrome: playbackControls(isFullscreenTransitioning: isFullscreenTransitioning, insets: insets),
			panels: session.morePanels,
			overlays: .init(insets: insets, drawer: drawer, stats: vm.showStats ? gestureDisplay : nil,
							currentOwner: isOwner && !isPlaybackUnavailable),
			layout: layout, allocatedInlineSize: allocatedInlineViewport, ownsTouch: surfaceGestures.ownsTouch,
			accessories: stageAccessories(insets: insets), interaction: interactionInput(insets: insets), motion: motion)
		return stage
	}

	private func playbackControls(isFullscreenTransitioning: Bool, insets: PlayerChromeInsets) -> PlayerStageController.Chrome {
		if isActiveCastingForOwner {
			let reserves = !isFullscreenPresentation && (pageNavigationActions?.pageOwnsInlineNavigation ?? false)
			return .cast(cover: resolvedPlaceholderCoverURL, live: vm.mode == .live, insets: insets,
						 fullscreen: isFullscreenPresentation, reserved: reserves,
						 back: !isFullscreenPresentation && !reserves ? pageNavigationActions?.onBack : nil,
						 toggle: {
				guard surfaceLease != nil, isActiveCastingForOwner else { return }
				vm.requestFullscreenTransition(target: !isFullscreenPresentation, source: .button)
			})
		}
		let openComments: (() -> Void)? = portraitCommentContext == nil ? nil : { openPortraitComments() }
		if isPortraitImmersiveFullscreen {
			guard isInlinePortraitImmersive || surfaceRole == .inline || vm.isFullscreen else { return .none }
			let visible = !isFullscreenTransitioning && (isInlinePortraitImmersive || vm.isFullscreen)
			return .portrait(.init(
					player: vm,
					owner: owner,
					isCurrentOwner: isOwner,
					screenLease: screenLease,
					presentationReceipt: presentationReceipt,
					fullscreenHostIdentity: fullscreenHostIdentity,
					gestureDisplay: gestureDisplay,
					chromeInsets: insets,
					isScrubbingOrFastForwarding: swipeSeekActive
						|| isSeeking
						|| surfaceHoldEngaged
						|| session.isDraggingHairlineBar,
					isPlaybackUnavailable: isPlaybackUnavailable,
					isPlaybackEnded: isPlaybackEnded,
					doubleTapLikePulse: session.doubleTapLikePulse,
					danmakuPanelPresented: panelBinding(.danmaku),
					subtitlePanelPresented: panelBinding(.subtitles),
					showSponsorBlock: panelBinding(.sponsor),
					isDraggingHairlineBar: Binding(get: { session.isDraggingHairlineBar }, set: { session.isDraggingHairlineBar = $0 }),
					onOpenComments: openComments,
					onOpenDanmakuList: openDanmakuList,
					onOpenChapters: openChapters
			), visible: visible)
		}
		guard surfaceRole == .inline || vm.isFullscreen else { return .none }
		let visible = !isFullscreenTransitioning && onStartDeferredPlayback == nil &&
			(isHovering || vm.showControls || gestureDisplay.isSeeking || isPlaybackUnavailable || isPlaybackEnded)
		return .standard(.init(
				player: vm,
				owner: owner,
				isCurrentOwner: isOwner,
				screenLease: screenLease,
				presentationReceipt: presentationReceipt,
				fullscreenHostIdentity: fullscreenHostIdentity,
				gestureDisplay: gestureDisplay,
				liveQualityControl: liveQualityControl,
				pageNavigationActions: pageNavigationActions,
				showsAnimeOptions: showsAnimeOptions,
				chromeInsets: insets,
				transportPlacement: transportPlacement,
				suppressTransportRow: isPlaybackUnavailable,
				containerHeight: resolvedContainerHeight,
				suppressScrubPreview: swipeSeekActive,
				controlAnimation: controlAnimation,
				danmakuPanelPresented: panelBinding(.danmaku),
				subtitlePanelPresented: panelBinding(.subtitles),
				showSponsorBlock: panelBinding(.sponsor),
				playlistPanelPresented: panelBinding(.playlist),
				onOpenComments: openComments,
				onOpenVideoEnhancementDrawer: usesLandscapeDanmakuDrawer ? { request in
					withAnimation(controlAnimation) {
						panels.present(.enhancement(request))
					}
				} : nil,
				onOpenEqualizerDrawer: usesLandscapeDanmakuDrawer ? { request in
					withAnimation(controlAnimation) {
						panels.present(.equalizer(request))
					}
				} : nil,
				onOpenDanmakuList: openDanmakuList,
				onOpenChapters: openChapters
		), visible: visible)
	}

	private func openDanmakuList() {
		withAnimation(controlAnimation) { panels.present(.sheet(.danmakuList)) }
	}

	private func openChapters() {
		withAnimation(controlAnimation) { panels.present(.sheet(.chapters)) }
	}

	private func playbackStatus(insets: PlayerChromeInsets) -> PlayerMediaStageView.Status? {
		guard !isActiveCastingForOwner, let lease = surfaceLease else { return nil }
		let generation = vm.loadGeneration
		if let error = ownerPlaybackError {
			return .error(error, vm.unavailability, isImmersiveStagePresentation, insets) {
				guard surfaceLease == lease, vm.loadGeneration == generation, ownerPlaybackError == error,
					  !isActiveCastingForOwner, vm.unavailability?.isRetryable != false else { return }
				vm.retryPlayback()
			}
		}
		if let startDeferred = onStartDeferredPlayback, vm.currentURL == nil {
			return .standby(reduceTransparency: reduceTransparency) {
				guard surfaceLease == lease, !isActiveCastingForOwner else { return }
				startDeferred()
			}
		}
		guard isPlaybackEnded else { return nil }
		let valid = {
			surfaceLease == lease && vm.loadGeneration == generation && isPlaybackEnded && !isActiveCastingForOwner
		}
		return .ended(.init(
			isFullscreen: isImmersiveStagePresentation, isPortraitFullscreen: isPortraitImmersiveFullscreen,
			chromeInsets: insets, transportPlacement: transportPlacement,
			autoAdvance: vm.endedAutoAdvance, recommendations: resolvedEndedRecommendations,
			onReplay: { if valid() { vm.play() } },
			onNextEpisode: vm.endedNextEpisodeAction.map { action in { if valid() { action() } } },
			onPlayAutoAdvanceNow: { if valid() { vm.playEndedAutoAdvanceNow() } },
			onCancelAutoAdvance: { if valid() { vm.cancelEndedAutoAdvance() } },
			onSelectRecommendation: resolvedOnSelectEndedRecommendation.map { action in
				{ recommendation in if valid() { action(recommendation) } }
			},
			reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, accent: .biliAccent
		))
	}

	private func stageAccessories(insets: PlayerChromeInsets) -> PlayerStageAccessories {
		let isFullscreenTransitioning = surfaceRole == .fullscreen
			&& PlayerFullscreenTransitionState.shared.isGeometryTransitioning
		let fullscreenControlsOverlayActive = !isHovering && (vm.showControls
			|| gestureDisplay.isSeeking
			|| isPlaybackUnavailable
			|| isPlaybackEnded
			|| isFullscreenTransitioning)
		let mountsInlineSeekStrip = PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(
			surfaceRoleIsInline: surfaceRole == .inline,
			isPlayerFullscreen: vm.isFullscreen
		)
		let isFullscreenStalled = isOwner
			&& (vm.isBuffering || !vm.hasRenderedFirstFrame)
			&& vm.playbackIntent != .pausedByUser
			&& !isPlaybackEnded
			&& !isPlaybackUnavailable
			&& !isActiveCastingForOwner
		let fullscreenSurface = surfaceRole == .fullscreen || isInlinePortraitImmersive
		let captions: PlayerSubtitleOverlayView.Presentation? = isActiveCastingForOwner ? nil : .init(
			fullscreenSurface: fullscreenSurface,
			portraitInset: isPortraitImmersiveFullscreen ? insets.bottom : 0,
			portraitImmersive: isPortraitImmersiveFullscreen,
			controlsVisible: !isHovering && !isPortraitImmersiveFullscreen &&
				(vm.showControls || gestureDisplay.isSeeking || isPlaybackUnavailable || isPlaybackEnded),
			bottomSafeArea: isHovering ? 0 : insets.bottom
		)
		let showStrip = mountsInlineSeekStrip && !isPlaybackUnavailable &&
			!isActiveCastingForOwner && !isPortraitImmersiveFullscreen
		let strip: PlayerStageAccessories.Strip? = showStrip ? .init(
			owner: owner, current: isOwner, radius: inlineCornerRadius,
			mode: .inline(gestureDisplay: gestureDisplay, chromeInsets: insets,
						  containerHeight: resolvedContainerHeight, suppressScrubPreview: swipeSeekActive,
						  animation: controlAnimation)
		) : nil
		return PlayerStageAccessories(
					player: vm, captions: captions, strip: strip, chrome: insets, fullscreen: isFullscreenPresentation,
					portrait: isPortraitImmersiveFullscreen, controls: fullscreenControlsOverlayActive,
					corner: surfaceRole == .fullscreen && vm.isFullscreen && !isActiveCastingForOwner,
					stalled: isFullscreenStalled,
					suppressed: PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
						isSeeking: isSeeking, isSwipeSeeking: swipeSeekActive,
						isDraggingHairlineBar: session.isDraggingHairlineBar, isVerticalAdjusting: verticalAdjustActive,
						hasDanmakuPopover: DanmakuTapCoordinator.shared.selectedBullet != nil,
						isPlaybackUnavailable: isPlaybackUnavailable, isPlaybackEnded: isPlaybackEnded
					),
					skip: sponsorSkipAction
				)
	}

	private var shouldMountInteractiveChoiceOverlay: Bool {
		InteractiveChoiceController.shouldMount(
			player: vm, ownerLease: screenLease, isOwner: isOwner, surfaceLease: surfaceLease,
			presentationReceipt: presentationReceipt, isPlaybackUnavailable: isPlaybackUnavailable,
			isActiveCastingForOwner: isActiveCastingForOwner
		)
	}

	private func interactionInput(insets: PlayerChromeInsets) -> PlayerInteractionMount {
		let comments = portraitCommentContext
		let request = sheetRequest
		let presentations = PlayerInteractionMount.Presentations(
			selection: panels,
			context: .init(aid: comments?.aid, drawer: usesLandscapeDanmakuDrawer,
						   active: surfaceLease != nil, danmakuEnabled: danmakuEnabled),
			request: request, syncHold: syncSettingsHoldIfOwner,
			castOwner: { surfaceLease != nil && isActiveCastSheetHost },
			comments: comments?.commentsRequest, commentID: panels.showsComments ? panels.current?.id : nil,
			colorScheme: AppearanceMode(rawValue: appearanceRaw)?.colorScheme ?? playerColorScheme,
			reducesGeometry: motion.reducesGeometry
		)
		return PlayerInteractionMount(
			player: vm, owner: screenLease, choices: shouldMountInteractiveChoiceOverlay,
			danmaku: surfaceLease != nil && !isActiveCastingForOwner,
			commandCards: surfaceLease != nil && !isActiveCastingForOwner && vm.mode.usesOnlineVODServices,
			fullscreen: isImmersiveStagePresentation, portrait: isPortraitImmersiveFullscreen,
			ended: isPlaybackEnded, chrome: insets, hud: stageHUD(insets: insets), presentations: presentations
		)
	}

	private var sponsorSkipAction: PlayerStageAccessoriesView.Skip? {
		guard let lease = surfaceLease, !isActiveCastingForOwner, vm.mode.usesOnlineVODServices,
			  let segment = vm.pendingSponsorManualSegment else { return nil }
		let generation = vm.loadGeneration
		return .init(category: segment.category, atTop: isPortraitImmersiveFullscreen && !vm.portraitPureViewEnabled,
					 notice: vm.activeNoticeBanner != nil,
					 controls: vm.showControls || isPlaybackEnded || gestureDisplay.isSeeking) {
			guard surfaceLease == lease, vm.loadGeneration == generation, !isActiveCastingForOwner,
				  vm.mode.usesOnlineVODServices, vm.pendingSponsorManualSegment == segment else { return }
			vm.skipSponsorSegment(segment)
		}
	}

	private func drawerPage(_ destination: PlayerPanelSelection.Destination) -> PlayerLandscapeDrawerPage? {
		switch destination {
		case .sheet(.subtitles): return .subtitles(player: vm)
		case .sheet(.danmaku): return danmakuEnabled ? .danmaku(presentation: .fullscreen) : nil
		case .sheet(.playlist): return .playlist(player: vm)
		case .sheet(.chapters): return .chapters(player: vm)
		case .sheet(.sponsor): return .sponsor(player: vm)
		case .sheet(.danmakuList): return .danmakuList(player: vm)
		case .comments: return nil
		case .enhancement(let request):
			return .enhancement(player: vm, canEdit: { canEditLandscapeEnhancement(request) })
		case .equalizer(let request):
			return .equalizer(player: vm, presentation: request.identity, access: request.access,
							  presentationAdmission: {
				surfaceLease != nil && screenLease == request.screenLease &&
					presentationReceipt == request.receipt && fullscreenHostIdentity == request.hostIdentity
			})
		}
	}

	private var stageDrawer: PlayerStageController.Drawer? {
		guard usesLandscapeDanmakuDrawer, surfaceLease != nil, let active = panels.current,
			  let page = drawerPage(active.destination) else { return nil }
		let rows: [PlayerFormSection]?
		if case .enhancement = page { rows = PlayerFormSection.enhancement(player: vm) }
		else { rows = nil }
		return .init(id: active.id, page: page, enhancementRows: rows) {
			withAnimation(controlAnimation) { panels.dismiss(active.id) }
		}
	}

	private func stageHUD(insets: PlayerChromeInsets) -> PlayerStageHUD {
		let showsMute = isOwner && surfaceLease != nil && !isPlaybackUnavailable && !isPlaybackEnded
			&& !isActiveCastingForOwner && vm.muteAuthority.holds(.userMute)
		let showsPreview = swipeSeekActive && (!isPortraitImmersiveFullscreen || vm.portraitPureViewEnabled)
		let gesture: PlayerStageHUD.Gesture? = if showsPreview {
			.swipe(gestureDisplay, base: session.swipeSeekBase)
		} else if verticalAdjustActive {
			.adjust(gestureDisplay)
		} else {
			nil
		}
		let scope = surfaceLease.map {
			PlayerStageHUD.KeyboardScope(surface: $0, load: vm.loadGeneration, fullscreen: vm.isFullscreen)
		}
		let unmute: (() -> Void)? = showsMute ? { unmuteFromBadge() } : nil
		return PlayerStageHUD(
			top: noticeTopPadding(insets: insets), muteTop: muteBadgeTopPadding(insets: insets), leading: insets.horizontal + 12,
			command: surfaceGestures.skipped.map { .skip($0) }, fastForward: vm.isHoldFastForwarding ? vm.playbackRate : nil,
			banner: isOwner ? vm.activeNoticeBanner : nil,
			isVolume: session.verticalAdjustIsVolume, onUnmute: unmute,
			onNotice: { banner in
				guard isOwner, vm.activeNoticeBanner?.id == banner.id else { return }
				vm.triggerNoticeBannerAction()
			},
			animation: microControlAnimation, controlAnimation: controlAnimation,
			playback: .init(
				gestures: gestureDisplay, owner: screenLease, ended: { vm.playbackEnded },
				preview: updateSeekPreview, playbackEnded: updateEndedControls,
				source: {
					.init(load: vm.loadGeneration, cid: vm.currentCid,
						  loggedIn: AuthManager.shared.isLoggedIn, rendered: vm.hasRenderedFirstFrame, url: vm.currentURL)
				},
				sourceChanged: stageSourceChanged,
				surface: { stageSurface }, surfaceChanged: stageSurfaceChanged,
				orientationChanged: deviceOrientationChanged, verticalSizeChanged: verticalSizeChanged
			),
			keyboardScope: scope,
			keyboardDuration: {
				guard let scope, isOwner, surfaceLease == scope.surface,
					  scope.load == vm.loadGeneration, scope.fullscreen == vm.isFullscreen else { return nil }
				return vm.duration
			},
			gesture: gesture
		)
	}

	private func muteBadgeTopPadding(insets: PlayerChromeInsets) -> CGFloat {
		if isPortraitImmersiveFullscreen {
			return insets.top + (vm.portraitPureViewEnabled ? 10 : 54)
		}
		if vm.showControls || isPlaybackUnavailable || isPlaybackEnded {
			return insets.top + (isFullscreenPresentation ? 54 : 46)
		}
		return insets.top + (isFullscreenPresentation ? 10 : 4)
	}

	private func unmuteFromBadge() {
		guard isOwner, surfaceLease != nil, vm.muteAuthority.holds(.userMute) else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		vm.setMute(.userMute, false)
	}

	private func noticeTopPadding(insets: PlayerChromeInsets) -> CGFloat {
		if isPortraitImmersiveFullscreen {
			return insets.top + 56
		}
		if vm.showControls || isPlaybackUnavailable || isPlaybackEnded {
			return insets.top + (isFullscreenPresentation ? 58 : 56)
		}
		return insets.top + (isFullscreenPresentation ? 14 : 12)
	}


	private func updateSeekPreview(_ target: TimeInterval?, began: Bool) {
		guard surfaceLease != nil else { return }
		guard let target else {
			PlayerStoryboardPreviewLoader.shared.clearActivePreview()
			scheduleHideControls()
			return
		}
		if began {
			surfaceGestures.resetTaps()
			vm.dismissNoticeBanner(onlyIfResume: true)
			vm.cancelEndedAutoAdvance()
			vm.hideControlsTask?.cancel()
			vm.hideControlsTask = nil
		}
		PlayerStoryboardPreviewLoader.shared.updatePreview(
			aid: vm.currentAid, cid: vm.currentCid, time: target,
			isSeekableOnlineVOD: vm.mode.usesOnlineVODServices && vm.currentURL != nil
		)
	}

	private func updateEndedControls(_ ended: Bool) {
		guard surfaceLease != nil else { return }
		if ended {
			vm.hideControlsTask?.cancel()
			vm.hideControlsTask = nil
		} else {
			scheduleHideControls()
		}
	}

	private var stageLifecycle: PlayerStageLifecycle.Input {
		.init(
			state: .init(mountID: mountID, owner: isOwner ? screenLease : nil, role: surfaceRole,
						 recommendations: endedRecommendations,
						 paging: verticalPagingGestureSink.map(ObjectIdentifier.init),
						 enabled: surfaceInputEnabled, fullscreen: vm.isFullscreen,
						 inlineImmersive: isInlinePortraitImmersive, portrait: isPortraitImmersiveFullscreen,
						 controls: vm.showControls),
			mount: mountScreenSurface, unmount: unmountStage,
			syncRecommendations: syncInlineEndedRecommendationsIfNeeded,
			resetInput: { resetSurfaceTouch(reason: "stage input changed") },
			resetPresentation: {
				if surfaceLease != nil { DanmakuTapCoordinator.shared.dismiss(allowPlaybackResume: false) }
				resetSurfaceTouch(reason: "stage presentation changed")
				dismissAllSidePanels()
				session.portraitVerticalDragOffset = 0
				session.isDraggingHairlineBar = false
				gestureDisplay.cancelSeek()
			},
			resetPortrait: {
				session.portraitVerticalDragOffset = 0
				if portraitDismissDragActive { resetSurfaceTouch(reason: "portrait ended") }
				session.isDraggingHairlineBar = false
			},
			scheduleControls: scheduleHideControls
		)
	}

	private func unmountStage() {
		let wasActive = surfaceLease != nil
		resetSurfaceTouch(reason: "view disappeared")
		releaseScreenSurface()
		session.clearTransientState()
		if wasActive {
			DanmakuTapCoordinator.shared.dismiss(allowPlaybackResume: false)
			vm.setDanmakuSettingsHold(false)
			PlayerStoryboardPreviewLoader.shared.clearActivePreview()
		}
		if wasActive || vm.ownerKey.isEmpty {
			if vm.activeSurfaceLease == nil || !vm.isPlaying {
				PlayerHapticsManager.shared.stopAllVideoHaptics()
			}
		}
	}

	private func stageSourceChanged(_ old: PlayerStagePlaybackObserver.Source,
									_ next: PlayerStagePlaybackObserver.Source) {
		if old.url != next.url, next.url != nil, surfaceRole == .inline, !vm.isFullscreen,
		   !vm.isPortraitContent, UIDevice.current.orientation.isLandscape {
			deviceOrientationChanged()
		}
		if old.load != next.load || old.cid != next.cid {
			surfaceGestures.resetTaps()
			DanmakuTapCoordinator.shared.dismiss(allowPlaybackResume: false)
		}
		if old.loggedIn != next.loggedIn { DanmakuTapCoordinator.shared.syncLikedSession() }
		guard !old.rendered, next.rendered, isOwner,
			  vm.backendKind != .demandPaced, vm.freezeFrame != nil,
			  vm.cdnFrameCover == nil, vm.recoveryCover == nil,
			  !InteractiveVideoController.shared.isHoldingEndFrame(for: screenLease, aid: vm.currentAid)
		else { return }
		vm.clearFreezeFrame()
	}

	private var stageSurface: PlayerStagePlaybackObserver.Surface {
		.init(ownerKey: vm.ownerKey, lease: vm.activeSurfaceLease,
			  active: isOwner && surfaceLease != nil, isPlaying: vm.isPlaying,
			  isMuted: vm.muteAuthority.isMuted, mode: vm.mode, loadGeneration: vm.loadGeneration,
			  playbackEnded: isPlaybackEnded, isActiveCasting: isActiveCastingForOwner)
	}

	private func stageSurfaceChanged(_ previous: PlayerStagePlaybackObserver.Surface?,
									 _ next: PlayerStagePlaybackObserver.Surface) {
		if let previous, previous.ownerKey != next.ownerKey || previous.lease != next.lease
			|| previous.active != next.active {
			if previous.lease != next.lease || !next.active { resetSurfaceTouch(reason: "surface lease changed") }
			claimScreenSurfaceIfCurrent()
			syncInlineEndedRecommendationsIfNeeded()
			if !previous.active, surfaceLease != nil { syncSettingsHoldIfOwner() }
		}
		// A claim can synchronously hand the surface to another role.
		if isOwner, surfaceLease != nil {
			PlayerHapticsManager.shared.syncPlaybackState(player: vm)
		} else if !vm.isPlaying || vm.ownerKey.isEmpty {
			PlayerHapticsManager.shared.stopAllVideoHaptics()
		}
	}


	private func deviceOrientationChanged() {
		guard isOwner, DeviceCapability.supportsOrientationLock else { return }
		let orientation = UIDevice.current.orientation
		if vm.isPortraitContent, !AppOrientation.shared.mask.contains(.landscape) { return }
		guard !FullscreenOrientationLatch.shared.shouldIgnoreDeviceOrientation(
			orientation, currentFullscreen: vm.isFullscreen
		) else { return }
		if orientation.isLandscape, vm.currentURL != nil, !vm.isFullscreen {
			vm.requestFullscreenTransition(target: true, source: .deviceOrientation)
		} else if orientation == .portrait, vm.isFullscreen {
			vm.requestFullscreenTransition(target: false, source: .deviceOrientation)
		}
	}

	private func verticalSizeChanged(_ size: UIUserInterfaceSizeClass) {
		guard isOwner, DeviceCapability.supportsOrientationLock else { return }
		if size == .regular, vm.isFullscreen, AppOrientation.shared.mask.contains(.landscape) {
			vm.requestFullscreenTransition(target: false, source: .verticalSizeClass)
		} else if size == .compact, !vm.isFullscreen, vm.currentURL != nil,
				  !PlayerFullscreenTransitionState.shared.isHostActive {
			vm.requestFullscreenTransition(target: true, source: .verticalSizeClass)
		}
	}

	// MARK: - Unified Surface Gesture (tap / hold speed / swipe-seek)

	private static let systemBackEdgeReserve: CGFloat = 24

	private var surfaceInputEnabled: Bool {
		surfaceLease != nil && !isPlaybackUnavailable && !isPlaybackEnded && !isActiveCastingForOwner
			&& !vm.fullscreenDanmakuComposerPresented && onStartDeferredPlayback == nil
	}

	private func resetSurfaceTouch(reason: String) {
		let cancelled = surfaceGestures.cancel()
		guard cancelled != .idle else { return }
		PlayerLog.log("[PlayerGesture] reset (\(reason))")
		switch cancelled {
		case .hold:
			if vm.endHoldFastForward(mount: mountID) { PlayerHapticsManager.shared.playSpeedHoldEnd() }
		case .seek:
			session.swipeSeekHaptics = nil
			gestureDisplay.cancelSeek()
		case .dismiss:
			restorePortraitOffset()
		default: break
		}
	}

	private func restorePortraitOffset() {
		withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) {
			session.portraitVerticalDragOffset = 0
		}
	}

	private func handleSurfaceEvent(_ event: PlayerSurfaceGestureView.Event) {
		switch event {
		case .began(let location): beginSurfaceTouch(at: location)
		case .moved(let delta): moveSurfaceTouch(delta)
		case .ended(let location, let delta): endSurfaceTouch(at: location, delta: delta)
		case .cancelled: resetSurfaceTouch(reason: "system-cancelled")
		case .pinch(let scale): handleSurfacePinch(scale)
		case .pinchEnded: surfaceGestures.endPinch()
		}
	}

	private func handleSurfacePinch(_ scale: CGFloat) {
		guard isOwner, surfaceLease != nil, surfaceInputEnabled, vm.mode != .live,
			  isPortraitImmersiveFullscreen || vm.isPortraitContent,
			  let action = surfaceGestures.pinch(scale: scale, immersive: isPortraitImmersiveFullscreen,
												 pureView: vm.portraitPureViewEnabled) else { return }
		resetSurfaceTouch(reason: "pinch \(action)")
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		switch action {
		case .enterImmersive:
			PlayerLog.log("[PlayerGesture] portrait pinch-out → immersive")
			vm.requestFullscreenTransition(target: true, source: .button)
		case .enterPureView:
			PlayerLog.log("[PlayerGesture] portrait pinch-out → pure view")
			vm.portraitPureViewEnabled = true
		case .exitPureView:
			PlayerLog.log("[PlayerGesture] portrait pinch-in → exit pure view")
			vm.portraitPureViewEnabled = false
		case .collapse:
			PlayerLog.log("[PlayerGesture] portrait pinch-in → collapse to detail")
			if let collapse = activePortraitFullscreenContext?.onCollapseToDetail {
				collapse()
			} else {
				vm.requestFullscreenTransition(target: false, source: .button)
			}
		}
	}

	private func pagingBinding(leadingReserve: CGFloat) -> PlayerStagePagingInput.Binding? {
		guard let sink = verticalPagingGestureSink, let lease = surfaceLease,
			  !isActiveCastingForOwner else { return nil }
		let status = isPlaybackUnavailable || isPlaybackEnded
		guard status ? isPortraitImmersiveFullscreen : surfaceInputEnabled else { return nil }
		let generation = vm.loadGeneration
		return .init(id: ObjectIdentifier(sink), lease: lease, generation: generation,
					 overlay: status, reserve: status ? 0 : leadingReserve) { event in
			guard surfaceLease == lease, vm.loadGeneration == generation else {
				resetSurfaceTouch(reason: "paging surface retired")
				return
			}
			switch event {
			case .began(let location, let overlay):
				if surfaceGestures.phase != .idle { resetSurfaceTouch(reason: "stale paging touch") }
				if overlay { surfaceGestures.beginOverlay(at: location) }
				else { beginSurfaceTouch(at: location) }
			case .moved(let delta, let overlay):
				if overlay {
					surfaceGestures.move(delta, portrait: true, paging: sink, canSeek: false)
				} else {
					moveSurfaceTouch(delta)
				}
			case .ended(let location, let delta, let predicted, let overlay):
				if surfaceGestures.phase == .tracking {
					if overlay {
						surfaceGestures.move(delta, portrait: true, paging: sink, canSeek: false)
					} else {
						moveSurfaceTouch(delta)
					}
				}
				endSurfaceTouch(at: location, delta: delta, predictedHeight: predicted, overlay: overlay)
			case .cancelled:
				resetSurfaceTouch(reason: "paging cancelled")
			}
		}
	}

	private func beginSurfaceTouch(at location: CGPoint) {
		guard surfaceInputEnabled, let lease = surfaceLease else { return }
		if surfaceGestures.phase != .idle { resetSurfaceTouch(reason: "stale touch") }
		surfaceGestures.begin(at: location, canHold: {
			surfaceLease == lease && surfaceInputEnabled && vm.supportsHoldFastForward && vm.isPlaying
		}, onHold: {
			PlayerLog.log(String(format: "[PlayerGesture] hold speed ON wall=%.3f", CFAbsoluteTimeGetCurrent()))
			vm.beginHoldFastForward(mount: mountID)
			if vm.isHoldFastForwarding { PlayerHapticsManager.shared.playSpeedHoldStart() }
		})
	}

	private func moveSurfaceTouch(_ delta: CGSize) {
		guard surfaceInputEnabled, surfaceLease != nil else { return }
		let previous = surfaceGestures.phase
		guard let update = surfaceGestures.move(
			delta, portrait: isPortraitImmersiveFullscreen, paging: verticalPagingGestureSink,
			canSeek: vm.mode.isSeekable && vm.currentURL != nil && vm.duration > 0
		) else { return }
		switch update {
		case .dismiss:
			session.portraitVerticalDragOffset = delta.height
		case .adjust:
			if previous != .adjust {
				let width = session.surfaceSize.width > 0 ? session.surfaceSize.width : WindowMetricsFallback.currentSize.width
				session.verticalAdjustIsVolume = surfaceGestures.start.x > width / 2
				session.verticalAdjustBase = session.verticalAdjustIsVolume
					? Double(SystemVolumeController.shared.volume)
					: Double(AppWindowMetrics.current?.windowScene?.screen.brightness ?? 0.5)
				gestureDisplay.verticalAdjustValue = session.verticalAdjustBase
				PlayerLog.log("[PlayerGesture] vertical \(session.verticalAdjustIsVolume ? "volume" : "brightness") engaged at \(Int(session.verticalAdjustBase * 100))%")
			}
			let height = session.surfaceSize.height > 0 ? session.surfaceSize.height : WindowMetricsFallback.currentSize.height
			let value = min(max(session.verticalAdjustBase - Double(delta.height) / Double(height), 0), 1)
			gestureDisplay.verticalAdjustValue = value
			guard surfaceGestures.shouldApplyAdjustment(value) else { return }
			if session.verticalAdjustIsVolume {
				SystemVolumeController.shared.setVolume(Float(value))
			} else {
				AppWindowMetrics.current?.windowScene?.screen.brightness = CGFloat(value)
			}
		case .seek:
			let now = CACurrentMediaTime()
			let width = max(session.surfaceSize.width > 0 ? session.surfaceSize.width : WindowMetricsFallback.currentWidth, 1)
			let span = min(max(vm.duration * 0.25, 60), 300)
			if previous != .seek {
				session.swipeSeekBase = vm.displayTime
				gestureDisplay.seekValue = session.swipeSeekBase
				isSeeking = true
				let startProgress = vm.duration > 0 ? min(max(session.swipeSeekBase / vm.duration, 0), 1) : 0
				session.swipeSeekHaptics = SeekScrubHaptics(position: delta.width, timestamp: now, progress: startProgress)
				if PlayerHapticsManager.shared.interactionHapticsEnabled {
					session.seekLightImpact.impactOccurred(intensity: 0.55)
					session.seekSelectionFeedback.prepare()
					session.seekBoundaryImpact.prepare()
				}
				PlayerLog.log("[PlayerGesture] swipe-seek engaged at \(Int(session.swipeSeekBase))s")
			}
			let target = min(max(session.swipeSeekBase + Double(delta.width / width) * span, 0), vm.duration)
			gestureDisplay.seekValue = target
			let progress = vm.duration > 0 ? min(max(target / vm.duration, 0), 1) : 0
			if let event = session.swipeSeekHaptics?.advance(position: delta.width, timestamp: now,
															 progress: progress, spacing: 12, minInterval: 0.05),
			   PlayerHapticsManager.shared.interactionHapticsEnabled {
				switch event {
				case .boundary:
					session.seekBoundaryImpact.impactOccurred(intensity: 0.6)
					session.seekBoundaryImpact.prepare()
				case .tick:
					session.seekSelectionFeedback.selectionChanged()
					session.seekSelectionFeedback.prepare()
				case .none: break
				}
			}
		default: break
		}
	}

	private func endSurfaceTouch(at location: CGPoint, delta: CGSize, predictedHeight: CGFloat? = nil,
								 overlay: Bool = false) {
		guard let lease = surfaceLease, overlay || surfaceInputEnabled else {
			resetSurfaceTouch(reason: "surface retired")
			return
		}
		switch surfaceGestures.end(delta, predictedHeight: predictedHeight) {
		case .hold:
			guard vm.endHoldFastForward(mount: mountID) else { return }
			PlayerHapticsManager.shared.playSpeedHoldEnd()
			PlayerLog.log(String(format: "[PlayerGesture] hold speed OFF wall=%.3f", CFAbsoluteTimeGetCurrent()))
		case .seek:
			session.swipeSeekHaptics = nil
			isSeeking = false
			PlayerLog.log("[PlayerGesture] swipe-seek commit → \(Int(gestureDisplay.seekValue))s")
			vm.seek(to: gestureDisplay.seekValue)
		case .dismiss:
			restorePortraitOffset()
		case .adjust:
			PlayerLog.log("[PlayerGesture] vertical adjust commit → \(Int(gestureDisplay.verticalAdjustValue * 100))%")
		case .tracking where !overlay:
			handleSurfaceTap(at: location, lease: lease)
		default: break
		}
	}

	private func handleSurfaceTap(at location: CGPoint, lease: PlayerSurfaceLease) {
		let portrait = isPortraitImmersiveFullscreen
		let step = PlayerStagePreferences.shared.snapshot.doubleTapStep
		let enabled = step != nil && !portrait && vm.mode.isSeekable && vm.currentURL != nil && vm.duration > 0
		let zone: PlayerSurfaceGestureSession.TapZone = enabled
			? .resolve(x: location.x, width: session.surfaceSize.width) : .normal
		surfaceGestures.tap(portrait: portrait, zone: zone, skip: { forward in
			guard let step, surfaceLease == lease, surfaceInputEnabled else { return 0 }
			let moved = vm.skipByTap(TimeInterval(forward ? step : -step))
			if moved != 0 && PlayerHapticsManager.shared.interactionHapticsEnabled {
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
			}
			return moved
		}, candidate: {
			guard DanmakuFeatureGate.isEnabled(), vm.danmakuCanDoVisibleWork else { return nil }
			return DanmakuTapCoordinator.shared.hitTestCandidate(
				at: CGPoint(x: location.x, y: location.y - (portrait ? chromeInsets.top : 0))
			)
		}, single: { bullet in
			guard surfaceLease == lease, surfaceInputEnabled else { return }
			if let bullet {
				DanmakuTapCoordinator.shared.presentCandidate(bullet, cid: vm.currentCid, mode: vm.mode, player: vm)
			} else if portrait {
				PlayerLog.log("[PlayerGesture] portrait single-tap → \(vm.isPlaying ? "pause" : "play")")
				vm.togglePlayPause()
			} else {
				withAnimation(.easeInOut(duration: 0.2)) { vm.showControls.toggle() }
				scheduleHideControls()
			}
		}, double: {
			if portrait, let onDoubleTapLike = activePortraitFullscreenContext?.onDoubleTapLike {
				PlayerHapticsManager.shared.playDoubleTapLikeHeartbeat()
				session.pulse(at: location)
				PlayerLog.log("[PlayerGesture] portrait double-tap → like")
				Task { await onDoubleTapLike() }
			} else {
				PlayerLog.log("[PlayerGesture] double-tap → \(vm.isPlaying ? "pause" : "play")")
				vm.togglePlayPause()
			}
		})
	}

	// MARK: - Helpers

	private var surfaceGeometryPublicationContext: PlayerSurfaceGeometryPublicationPolicy.Context {
		let deviceClass: PlayerSurfaceGeometryPublicationPolicy.DeviceClass
		if DeviceCapability.supportsOrientationLock {
			deviceClass = .iPhone
		} else if DeviceCapability.supportsPadDetailSplit {
			deviceClass = .iPad
		} else {
			deviceClass = .other
		}

		let sceneSizeClass: PlayerSurfaceGeometryPublicationPolicy.SceneSizeClass
		if verticalSizeClass == .compact {
			sceneSizeClass = .compact
		} else if verticalSizeClass == .regular {
			sceneSizeClass = .regular
		} else {
			sceneSizeClass = .unknown
		}

		return .init(
			isFullscreen: vm.isFullscreen,
			sceneSizeClass: sceneSizeClass,
			deviceClass: deviceClass
		)
	}

	private func publishSurfaceSizeIfAllowed(_ candidateSize: CGSize) -> Bool {
		session.publishSize(candidateSize, context: surfaceGeometryPublicationContext)
	}

	private func scheduleHideControls() {
		guard surfaceLease != nil else { return }
		if isPortraitImmersiveFullscreen {
			vm.hideControlsTask?.cancel()
			vm.hideControlsTask = nil
			if !vm.showControls { vm.showControls = true }
			return
		}
		vm.scheduleHideControls(isSeeking: gestureDisplay.isSeeking)
	}
}

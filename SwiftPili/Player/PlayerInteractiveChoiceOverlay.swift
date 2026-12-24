import Observation
import SwiftUI
import UIKit

struct InteractiveChoiceOverlayLayout: Equatable, Sendable {
	let pillTopPadding: CGFloat
	let pillTrailingPadding: CGFloat
	let stackedLeadingPadding: CGFloat
	let stackedTrailingPadding: CGFloat
	let stackedBottomPadding: CGFloat

	static func resolve(
		isFullscreen: Bool,
		isPortraitImmersive: Bool,
		portraitPureViewEnabled: Bool,
		showControls: Bool,
		isPlaybackEnded: Bool,
		hasActiveNotice: Bool,
		hasSponsorManualSkip: Bool,
		hasActiveSubtitle: Bool,
		hasDualSubtitle: Bool,
		chromeInsets: PlayerChromeInsets
	) -> Self {
		let pillTop: CGFloat
		if isPortraitImmersive {
			let noticeOffset: CGFloat = hasActiveNotice ? 104 : 56
			let sponsorOffset: CGFloat = (!portraitPureViewEnabled && hasSponsorManualSkip) ? 52 : 0
			pillTop = chromeInsets.top + noticeOffset + sponsorOffset
		} else if showControls || isPlaybackEnded {
			pillTop = chromeInsets.top + (isFullscreen ? 64 : 54)
		} else {
			pillTop = chromeInsets.top + 12
		}

		let pillTrailing: CGFloat = isPortraitImmersive ? 16 : (12 + chromeInsets.horizontal)

		let avoidsPortraitStoryChrome = isPortraitImmersive && !portraitPureViewEnabled
		let stackedLeading: CGFloat = avoidsPortraitStoryChrome
			? 16
			: max(16, chromeInsets.horizontal + 12)
		let stackedTrailing: CGFloat = avoidsPortraitStoryChrome
			? 76
			: max(16, chromeInsets.horizontal + 12)

		let baseBottom: CGFloat
		let subtitleLift: CGFloat
		if avoidsPortraitStoryChrome {
			let extraSafe = max(0, chromeInsets.bottom - PlayerChromeInsets.fullscreenBottomFloor)
			baseBottom = 224 + extraSafe
			subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 68 : 48) : 0
		} else if isPortraitImmersive {
			baseBottom = max(56, chromeInsets.bottom + 40)
			subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 64 : 46) : 0
		} else if isFullscreen {
			baseBottom = (showControls || isPlaybackEnded)
				? (chromeInsets.bottom + 104)
				: (chromeInsets.bottom + 36)
			subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 74 : 52) : 0
		} else {
			baseBottom = (showControls || isPlaybackEnded)
				? (chromeInsets.bottom + 66)
				: (chromeInsets.bottom + 18)
			subtitleLift = hasActiveSubtitle ? (hasDualSubtitle ? 44 : 32) : 0
		}

		return Self(
			pillTopPadding: pillTop,
			pillTrailingPadding: pillTrailing,
			stackedLeadingPadding: stackedLeading,
			stackedTrailingPadding: stackedTrailing,
			stackedBottomPadding: baseBottom + subtitleLift
		)
	}
}

struct PlayerInteractionMount {
	struct Presentations {
		let selection: PlayerPanelSelection
		let context: PlayerPanelHost.Context
		let request: PlayerPanelHost.Request?
		let syncHold: @MainActor () -> Void
		let castOwner: () -> Bool
		let comments: PortraitCommentsRequest?
		let commentID: UUID?
		let colorScheme: ColorScheme
		let reducesGeometry: Bool
	}

	let player: PlayerViewModel
	let owner: PlayerOwnerLease?
	let choices: Bool
	let danmaku: Bool
	var commandCards: Bool = false
	let fullscreen: Bool
	let portrait: Bool
	let ended: Bool
	let chrome: PlayerChromeInsets
	var hud: PlayerStageHUD? = nil
	var presentations: Presentations? = nil

	@MainActor
	func apply(to controller: PlayerInteractionController, environment: AppServiceEnvironment, animated: Bool) {
		controller.bind(self, reduced: environment.effectiveReduceMotion,
						opaque: environment.effectiveReduceTransparency, animated: animated)
		controller.updatePresentations(presentations, environment: environment)
	}
}

final class PlayerInteractionController: UIViewController {
	private final class PassThroughView: UIView {
		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			let hit = super.hitTest(point, with: event)
			return hit === self ? nil : hit
		}
	}

	private var choices: InteractiveChoiceController?
	private var commandCards: PlayerCommandCardOverlayView?
	private var popover: DanmakuPopoverView?
	private var hud: PlayerStageHUDView?
	private let panelHost = PlayerPanelHost()
	private var castPicker: CastPickerHost?
	private var comments: PortraitFullscreenCommentsSheet.NativeMount?
	private var commentSource: Int?

	override func loadView() { view = PassThroughView() }

	func bind(_ input: PlayerInteractionMount, reduced: Bool, opaque: Bool, animated: Bool) {
		if input.choices {
			if choices == nil {
				let controller = InteractiveChoiceController()
				controller.embed(in: self, container: view)
				choices = controller
				if let popover { view.bringSubviewToFront(popover) }
			}
			choices?.update(player: input.player, ownerLease: input.owner, isOwner: true,
							isFullscreen: input.fullscreen, isPortraitImmersive: input.portrait,
							isPlaybackEnded: input.ended, chromeInsets: input.chrome, reduceMotion: reduced)
		} else {
			choices?.removeFromHost()
			choices = nil
		}
		if input.commandCards {
			if commandCards == nil {
				let overlay = PlayerCommandCardOverlayView(frame: view.bounds)
				overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				view.addSubview(overlay)
				commandCards = overlay
			}
			commandCards?.bind(
				player: input.player,
				host: self,
				chromeInsets: input.chrome,
				isFullscreen: input.fullscreen,
				isPortraitImmersive: input.portrait,
				isPlaybackEnded: input.ended,
				reduceTransparency: opaque,
				reduceMotion: reduced
			)
		} else {
			removeCommandCards()
		}
		if input.danmaku {
			if popover == nil {
				let overlay = DanmakuPopoverView(frame: view.bounds)
				overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				view.addSubview(overlay)
				popover = overlay
			}
			if let popover { view.bringSubviewToFront(popover) }
			popover?.bind(player: input.player, chromeInsets: input.chrome,
						  topSafeInset: input.portrait ? input.chrome.top : 0,
						  fullscreen: input.fullscreen, immersive: input.portrait, accent: .biliAccent,
						  reduceTransparency: opaque, reduceMotion: reduced, animated: animated)
		} else {
			removePopover()
		}
		if let display = input.hud {
			if hud == nil {
				let overlay = PlayerStageHUDView(frame: view.bounds)
				overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				view.addSubview(overlay)
				hud = overlay
			}
			if let hud {
				if view.subviews.last !== hud { view.bringSubviewToFront(hud) }
				hud.display(display)
			}
		} else {
			removeHUD()
		}
	}

	private func removeHUD() {
		hud?.reset()
		hud?.removeFromSuperview()
		hud = nil
	}

	func updatePresentations(_ input: PlayerInteractionMount.Presentations?, environment: AppServiceEnvironment) {
		guard let input else { removePresentations(); return }
		if panelHost.parent == nil {
			addChild(panelHost)
			panelHost.view.frame = .zero
			panelHost.view.isUserInteractionEnabled = false
			panelHost.view.accessibilityElementsHidden = true
			view.addSubview(panelHost.view)
			panelHost.didMove(toParent: self)
		}
		let selection = input.selection
		panelHost.bind(selection, context: input.context, syncHold: input.syncHold)
		panelHost.update(input.request) { [weak selection] id in selection?.dismiss(id) }
		if castPicker == nil { castPicker = CastPickerHost.makeSharedSourceHost() }
		castPicker?.mount(in: self, request: { PlayerCastingController.shared.pickerSession.request },
						  isOwner: input.castOwner)

		guard let aid = input.context.aid, let request = input.comments, input.context.active else {
			removeComments()
			return
		}
		if aid != commentSource { removeComments() }
		if comments == nil, input.commentID != nil {
			let mount = PortraitFullscreenCommentsSheet.NativeMount()
			commentSource = aid
			comments = mount
			mount.mount(in: self, container: view)
		}
		guard let comments else { return }
		var values = environment
		values.colorScheme = input.colorScheme
		let id = input.commentID
		comments.update(request: request, isPresented: id != nil, contentKey: aid,
						environment: values, reducesGeometry: input.reducesGeometry,
						onRequestDismiss: { [weak selection] in selection?.dismiss(id) },
						onDismissed: input.syncHold)
		view.bringSubviewToFront(comments.controller.view)
	}

	private func removeComments() {
		comments?.tearDown()
		comments = nil
		commentSource = nil
	}

	private func removePresentations() {
		removeComments()
		castPicker?.unmount()
		castPicker = nil
		if panelHost.parent != nil {
			panelHost.willMove(toParent: nil)
			panelHost.detach()
			panelHost.viewIfLoaded?.removeFromSuperview()
			panelHost.removeFromParent()
		}
	}

	private func removeCommandCards() {
		commandCards?.detach()
		commandCards?.removeFromSuperview()
		commandCards = nil
	}

	private func removePopover() {
		popover?.detach()
		popover?.removeFromSuperview()
		popover = nil
	}

	func detach() {
		removePresentations()
		removeHUD()
		removePopover()
		removeCommandCards()
		choices?.removeFromHost()
		choices = nil
	}
}

@MainActor
protocol InteractiveChoicePlayer: AnyObject {
	var clock: PlaybackClockState { get }
	var session: PlayerSessionState { get }
	var routeOwnership: PlayerRouteOwnershipCoordinator { get }
	var chrome: PlayerChromeState { get }
	var videoResolution: String { get }
	var danmakuPortraitHint: Bool? { get }
	var hasAnyActiveSubtitle: Bool { get }
	var hasDualChoiceSubtitle: Bool { get }
	var hasChoiceNotice: Bool { get }
	var hasChoiceSponsorSkip: Bool { get }
}

extension PlayerViewModel: InteractiveChoicePlayer {
	var hasDualChoiceSubtitle: Bool {
		activeSubtitleLan != nil && (secondarySubtitleLan != nil || isAutoTranslationActive)
	}
	var hasChoiceNotice: Bool { activeNoticeBanner != nil }
	var hasChoiceSponsorSkip: Bool { mode.usesOnlineVODServices && pendingSponsorManualSegment != nil }
}

final class InteractiveChoiceController: UIViewController, UIAdaptivePresentationControllerDelegate {
	struct Surface: Equatable {
		let owner: PlayerOwnerLease?
		let isOwner: Bool
		let fullscreen: Bool
		let immersive: Bool
		let ended: Bool
		let insets: PlayerChromeInsets
		let reduceMotion: Bool
	}

	private struct Identity: Equatable {
		let owner: PlayerOwnerLease
		let aid: Int
		let generation: UInt64
		let fullscreen: Bool
	}

	private let story: InteractiveVideoController
	private let choices = InteractiveChoiceView()
	private var player: (any InteractiveChoicePlayer)?
	private var surface: Surface?
	private var identity: Identity?
	private var observationID: UInt64 = 0
	private var retired = false
	private weak var sheet: UINavigationController?

	init(story: InteractiveVideoController = .shared) {
		self.story = story
		super.init(nibName: nil, bundle: nil)
		choices.isHidden = true
		choices.onWindowChange = { [weak self] in self?.refresh() }
	}

	required init?(coder: NSCoder) { fatalError() }

	override func loadView() { view = choices }

	static func shouldMount(player: PlayerViewModel, ownerLease: PlayerOwnerLease?, isOwner: Bool,
							surfaceLease: PlayerSurfaceLease?, presentationReceipt: PlayerPresentationReceipt?,
							isPlaybackUnavailable: Bool, isActiveCastingForOwner: Bool) -> Bool {
		guard isOwner, surfaceLease != nil, !isPlaybackUnavailable, !isActiveCastingForOwner else { return false }
		return presentationReceipt != nil || (!player.isFullscreenPresentationActive &&
			!PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: ownerLease))
	}

	func embed(in parent: UIViewController, container: UIView) {
		guard !retired, self.parent == nil else { return }
		parent.addChild(self)
		choices.frame = container.bounds
		choices.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		container.addSubview(view)
		didMove(toParent: parent)
	}

	func update(player: any InteractiveChoicePlayer, ownerLease: PlayerOwnerLease?, isOwner: Bool,
				isFullscreen: Bool, isPortraitImmersive: Bool, isPlaybackEnded: Bool,
				chromeInsets: PlayerChromeInsets, reduceMotion: Bool) {
		configure(player: player, surface: Surface(
			owner: ownerLease, isOwner: isOwner, fullscreen: isFullscreen, immersive: isPortraitImmersive,
			ended: isPlaybackEnded, insets: chromeInsets, reduceMotion: reduceMotion
		))
	}

	func removeFromHost() {
		detach()
		guard parent != nil else { return }
		willMove(toParent: nil)
		viewIfLoaded?.removeFromSuperview()
		removeFromParent()
	}

	func configure(player: any InteractiveChoicePlayer, surface: Surface) {
		guard !retired, self.player !== player || self.surface != surface else { return }
		if self.player !== player || self.surface?.fullscreen != surface.fullscreen {
			deactivate()
		}
		self.player = player
		self.surface = surface
		refresh()
	}

	func detach() {
		guard !retired else { return }
		retired = true
		observationID &+= 1
		choices.onWindowChange = nil
		deactivate()
		player = nil
		surface = nil
	}

	private func deactivate() {
		identity = nil
		choices.unbindPlayback()
		dismissTree(animated: false)
	}

	private func currentIdentity(_ player: any InteractiveChoicePlayer, _ surface: Surface) -> Identity? {
		guard surface.isOwner, let owner = surface.owner, player.routeOwnership.isCurrentOwner(owner),
			  let aid = player.session.currentAid, story.isActive(for: owner, aid: aid) else { return nil }
		return Identity(owner: owner, aid: aid, generation: story.sessionGeneration, fullscreen: player.chrome.isFullscreen)
	}

	private func refresh() {
		observationID &+= 1
		guard choices.window != nil, let player, let surface else { deactivate(); return }
		let id = observationID
		let snapshot = withObservationTracking { () -> (Identity, InteractiveChoiceDisplay?, Double, Double)? in
			guard let current = currentIdentity(player, surface) else { return nil }
			let show = story.shouldShowChoices(for: current.owner, aid: current.aid)
			let visible = player.chrome.showControls || surface.ended || story.isAwaitingEndChoice || show
			let display = visible ? makeDisplay(player, surface, showChoices: show) : nil
			return (current, display, show ? story.countdownProgress : 0, show ? story.countdownRemainingSeconds : 0)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.observationID == id else { return }
				self.refresh()
			}
		}
		guard let (current, display, progress, remaining) = snapshot else { deactivate(); return }
		if identity != current {
			deactivate()
			identity = current
			choices.bindPlayback(clock: player.clock, session: player.session, ownership: player.routeOwnership,
								 owner: current.owner, story: story)
		}
		choices.isHidden = display == nil
		guard let display else { return }
		choices.onTree = { [weak self] in self?.openTree(for: current) }
		choices.onChoice = { [weak self] choice in
			guard let self, self.accepts(current) else { return }
			display.select(choice, in: self.story)
		}
		choices.configure(display, progress: progress, remaining: remaining, reduceMotion: surface.reduceMotion)
	}

	private func accepts(_ current: Identity) -> Bool {
		guard let player, let surface, choices.window != nil, !choices.isHidden, identity == current,
			  currentIdentity(player, surface) == current else { return false }
		return player.chrome.showControls || surface.ended || story.isAwaitingEndChoice
			|| story.shouldShowChoices(for: current.owner, aid: current.aid)
	}

	private func makeDisplay(_ player: any InteractiveChoicePlayer, _ surface: Surface,
							 showChoices: Bool) -> InteractiveChoiceDisplay {
		let layout = InteractiveChoiceOverlayLayout.resolve(
			isFullscreen: surface.fullscreen, isPortraitImmersive: surface.immersive,
			portraitPureViewEnabled: player.chrome.portraitPureViewEnabled, showControls: player.chrome.showControls,
			isPlaybackEnded: surface.ended, hasActiveNotice: player.hasChoiceNotice,
			hasSponsorManualSkip: player.hasChoiceSponsorSkip, hasActiveSubtitle: player.hasAnyActiveSubtitle,
			hasDualSubtitle: player.hasDualChoiceSubtitle, chromeInsets: surface.insets
		)
		let dimension = story.currentEdge?.edges?.dimension
		return InteractiveChoiceDisplay(
			generation: story.sessionGeneration, edgeID: story.currentEdgeId,
			question: showChoices ? story.activeQuestion : nil, choices: showChoices ? story.visibleChoices : [],
			variables: story.visibleVariables, countdown: showChoices && story.isCountdownActive,
			awaitingEnd: story.isAwaitingEndChoice,
			canvas: CGSize(width: dimension?.width ?? 1920, height: dimension?.height ?? 1080),
			scaleMode: player.session.scaleMode, resolution: player.videoResolution, portrait: player.chrome.isPortraitContent,
			portraitHint: player.danmakuPortraitHint, fullscreen: surface.fullscreen, immersive: surface.immersive, layout: layout
		)
	}

	private func openTree(for current: Identity) {
		guard accepts(current), sheet == nil, presentedViewController == nil, !isBeingDismissed else { return }
		let tree = InteractiveStoryTreeController(story: story)
		let navigation = UINavigationController(rootViewController: tree)
		navigation.modalPresentationStyle = .pageSheet
		navigation.sheetPresentationController?.detents = [.medium(), .large()]
		navigation.sheetPresentationController?.prefersGrabberVisible = true
		navigation.presentationController?.delegate = self
		let raw = UserDefaults.standard.string(forKey: AppearanceMode.storageKey) ?? AppearanceMode.system.rawValue
		switch AppearanceMode(rawValue: raw) ?? .system {
		case .system: navigation.overrideUserInterfaceStyle = choices.window?.traitCollection.userInterfaceStyle ?? .unspecified
		case .light: navigation.overrideUserInterfaceStyle = .light
		case .dark: navigation.overrideUserInterfaceStyle = .dark
		}
		tree.onDismiss = { [weak self, weak navigation] in
			guard let self, let navigation, self.sheet === navigation else { return }
			self.dismissTree(animated: self.surface?.reduceMotion == false)
		}
		sheet = navigation
		present(navigation, animated: surface?.reduceMotion == false) { [weak self, weak navigation] in
			// A fullscreen handoff can retire the tree during its presentation.
			// UIKit cannot reliably start a second transition until this one finishes.
			guard let navigation, self?.sheet !== navigation,
				  navigation.presentingViewController != nil, !navigation.isBeingDismissed else { return }
			navigation.dismiss(animated: false)
		}
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard presentationController.presentedViewController === sheet else { return }
		dismissTree(animated: false, alreadyDismissed: true)
	}

	private func dismissTree(animated: Bool, alreadyDismissed: Bool = false) {
		guard let navigation = sheet else { return }
		sheet = nil
		navigation.presentationController?.delegate = nil
		(navigation.viewControllers.first as? InteractiveStoryTreeController)?.detach()
		if !alreadyDismissed, navigation.presentingViewController != nil,
		   !navigation.isBeingPresented, !navigation.isBeingDismissed {
			navigation.dismiss(animated: animated)
		}
	}
}

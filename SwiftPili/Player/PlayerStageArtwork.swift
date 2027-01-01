import Observation
import UIKit

enum PlayerStageFrame: Equatable {
	case none
	case still(UIImage)
	case firstFrame

	static func resolve(isOwner: Bool, casting: Bool, unavailable: Bool, rendered: Bool,
						freeze: @autoclosure () -> UIImage?, outgoing: @autoclosure () -> UIImage?) -> Self {
		guard !casting else { return .none }
		if isOwner {
			if let image = freeze(), image.size.width > 0 { return .still(image) }
			if rendered { return .none }
		} else if let image = outgoing() {
			return .still(image)
		}
		return unavailable ? .none : .firstFrame
	}
}

enum PlayerStageBackground {
	case inline(unified: Bool)
	case clear
	case immersive(source: PlayerAmbientSource?, portrait: Bool)
}

@MainActor
final class PlayerStagePagingCoordinates {
	weak var view: UIView?
	private(set) var start: CGPoint?
	private var localStart = CGPoint.zero

	func begin(_ point: CGPoint, reserve: CGFloat) -> CGPoint? {
		guard let view, let window = view.window, view.bounds.width > 0 else { return nil }
		let local = view.convert(point, from: window)
		let leading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
			? view.bounds.maxX - local.x : local.x - view.bounds.minX
		guard local.x.isFinite, local.y.isFinite, reserve <= 0 || leading >= reserve else { return nil }
		start = point
		localStart = local
		return local
	}

	func finish(start point: CGPoint, translation: CGSize) -> CGPoint? {
		guard start == point else { return nil }
		start = nil
		return CGPoint(x: localStart.x + translation.width, y: localStart.y + translation.height)
	}

	func cancel() { start = nil }
}

/// Window attachment, not body evaluation, determines which stage may claim playback.
@MainActor
final class PlayerStageLifecycle {
	struct State: Equatable {
		let mountID: UUID
		let owner: PlayerOwnerLease?
		let role: PlayerSurfaceRole
		let recommendations: [PlayerEndedRecommendation]
		let paging: ObjectIdentifier?
		let enabled: Bool
		let fullscreen: Bool
		let inlineImmersive: Bool
		let portrait: Bool
		let controls: Bool
	}

	struct Input {
		let state: State
		let mount: () -> Void
		let unmount: () -> Void
		let syncRecommendations: () -> Void
		let resetInput: () -> Void
		let resetPresentation: () -> Void
		let resetPortrait: () -> Void
		let scheduleControls: () -> Void
	}

	private var input: Input?
	private var applied: State?
	private var appliedUnmount: (() -> Void)?
	private var visible = false
	private var pending: Task<Void, Never>?

	func bind(_ next: Input?) {
		if next == nil { detach(); return }
		input = next
		if visible, next?.state != applied { schedule() }
	}

	func setVisible(_ value: Bool) {
		guard visible != value else { return }
		visible = value
		schedule()
	}

	func ownsPresentation(_ id: UUID, owner: PlayerOwnerLease, role: PlayerSurfaceRole) -> Bool {
		guard visible, let state = input?.state, state.mountID == id, state.owner == owner, state.role == role else {
			return false
		}
		return applied?.mountID == id && applied?.owner == owner && applied?.role == role
	}

	private func schedule() {
		guard pending == nil else { return }
		// A stage can move between containers in a single layout pass.
		pending = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self else { return }
			pending = nil
			reconcile()
		}
	}

	private func reconcile() {
		guard let input else { return }
		let old = applied
		guard visible else {
			applied = nil
			releaseMount()
			return
		}
		let next = input.state
		guard next != old else { return }
		applied = next
		let remount = old?.mountID != next.mountID || old?.owner != next.owner || old?.role != next.role
		if remount {
			releaseMount()
			appliedUnmount = input.unmount
			input.mount()
		} else if old?.recommendations != next.recommendations {
			input.syncRecommendations()
		}
		if let old {
			if old.fullscreen != next.fullscreen || old.inlineImmersive != next.inlineImmersive {
				input.resetPresentation()
			} else if old.paging != next.paging || old.enabled != next.enabled || remount {
				input.resetInput()
			}
			if old.portrait && !next.portrait { input.resetPortrait() }
		}
		if remount || next.portrait && (old?.portrait != true || !next.controls) {
			input.scheduleControls()
		}
	}

	private func releaseMount() {
		let release = appliedUnmount
		appliedUnmount = nil
		release?()
	}

	func detach() {
		pending?.cancel()
		pending = nil
		input = nil
		applied = nil
		releaseMount()
	}
}

/// The backend owns only its render container. Its teardown must never remove
/// the outgoing still, ambient background, or a replacement danmaku renderer.
final class PlayerMediaStageView: UIView {
	struct Input {
		let player: PlayerViewModel
		let backdrop: PlayerStageBackdropConfiguration
		let generation: Int
		let renderLease: PlayerSurfaceLease?
		let cornerRadius: CGFloat
		let casting: Bool
		let active: Bool
		let danmakuInset: CGFloat?
		let frame: PlayerStageFrame
		let cover: PlayerStageCover
		let coverProgress: Bool
		let buffering: Bool
		let suppressSpinner: Bool
		var onSize: ((CGSize) -> Bool)? = nil
		var touch: Touch? = nil
		var lifecycle: PlayerStageLifecycle.Input? = nil
		var paging: PlayerStagePagingInput.Binding? = nil
		var status: Status? = nil
	}

	enum Status {
		case error(String, PlaybackUnavailability?, Bool, PlayerChromeInsets, () -> Void)
		case ended(PlayerEndedOverlayView.Configuration)
		case standby(reduceTransparency: Bool, () -> Void)
	}

	struct Touch {
		let leadingReserve: CGFloat
		let paging: Bool
		let enabled: Bool
		let send: (PlayerSurfaceGestureView.Event) -> Void
	}

	private let backdrop = PlayerStageArtworkView()
	private let lifecycle = PlayerStageLifecycle()
	private let paging = PlayerStagePagingInput()
	private let foreground = PlayerStageArtworkView()
	private let loading = PlayerStageLoadingView(frame: .zero)
	private var render: PlayerContainerView?
	private var airPlay: PlayerStageAirPlayView?
	private var danmaku: DanmakuViewportView?
	private var touchView: PlayerStageTouchView?
	private var failure: PlayerPlaybackErrorView?
	private var ended: PlayerEndedOverlayView?
	private var standby: PlayerDeferredPlayOverlayView?
	private var onSize: ((CGSize) -> Bool)?
	private var lastSize: CGSize?
	private var pendingSize: Task<Void, Never>?
	var isInlineScrollCondensing = false {
		didSet {
			guard oldValue != isInlineScrollCondensing else { return }
			render?.isInlineScrollCondensing = isInlineScrollCondensing
			danmaku?.isInlineScrollCondensing = isInlineScrollCondensing
			if !isInlineScrollCondensing {
				scheduleSize()
			}
		}
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		isOpaque = false
		addSubview(backdrop)
		addSubview(foreground)
		addSubview(loading)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func didMoveToWindow() {
		super.didMoveToWindow()
		lifecycle.setVisible(window != nil)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		backdrop.frame = bounds
		render?.frame = bounds
		airPlay?.center = CGPoint(x: bounds.midX, y: bounds.midY)
		danmaku?.frame = bounds
		foreground.frame = bounds
		loading.frame = bounds
		touchView?.frame = bounds
		failure?.frame = bounds
		ended?.frame = bounds
		standby?.frame = bounds
		scheduleSize()
	}

	private func scheduleSize() {
		guard !isInlineScrollCondensing, onSize != nil, lastSize != bounds.size, pendingSize == nil else { return }
		pendingSize = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self else { return }
			pendingSize = nil
			let size = bounds.size
			guard size != lastSize, PlayerStageCover.usable(size) else { return }
			if onSize?(size) == true { lastSize = size }
		}
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	func ownsPresentation(_ id: UUID, owner: PlayerOwnerLease, role: PlayerSurfaceRole) -> Bool {
		window != nil && lifecycle.ownsPresentation(id, owner: owner, role: role)
	}

	private func renderContainer() -> PlayerContainerView {
		let container = render ?? PlayerContainerView(frame: bounds)
		if container.superview !== self {
			container.frame = bounds
			insertSubview(container, aboveSubview: backdrop)
			render = container
		}
		return container
	}

	func restoreRenderSurface(player: PlayerViewModel, lease: PlayerSurfaceLease) {
		let container = renderContainer()
		container.frame = bounds
		container.alpha = 1
		container.isUserInteractionEnabled = true
		if player.renderAttachment === container, player.renderAttachmentSurfaceLease == lease {
			container.attach(hostedVC: player.backend.renderViewController, generation: player.playerGeneration)
			container.syncHostedSurfaceLayoutIfNeeded()
			player.renderAttachmentDidChange(container)
			return
		}
		container.bind(generation: player.playerGeneration, surfaceLease: lease,
					   cornerRadius: player.syncDemandPresentationCornerRadius())
	}

	func bind(_ input: Input, scale: CGFloat, showNetworkSpeed: Bool) {
		paging.bind(input.paging, to: self)
		lifecycle.bind(input.lifecycle)
		onSize = input.onSize
		scheduleSize()
		backdrop.bindBackdrop(player: input.player, configuration: input.backdrop)
		if let lease = input.renderLease {
			let container = renderContainer()
			container.isInlineScrollCondensing = isInlineScrollCondensing
			container.alpha = input.casting ? 0 : 1
			container.isUserInteractionEnabled = !input.casting
			container.bind(generation: input.generation, surfaceLease: lease, cornerRadius: input.cornerRadius)
		} else {
			removeRender()
		}
		if input.active {
			if airPlay == nil {
				let picker = PlayerStageAirPlayView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
				picker.isUserInteractionEnabled = false
				picker.accessibilityElementsHidden = true
				insertSubview(picker, aboveSubview: (render as UIView?) ?? backdrop)
				airPlay = picker
				setNeedsLayout()
			}
			airPlay?.bind()
		} else {
			removeAirPlay()
		}
		if let inset = input.danmakuInset {
			let viewport = danmaku ?? DanmakuViewportView(frame: bounds)
			if danmaku == nil {
				insertSubview(viewport, belowSubview: foreground)
				danmaku = viewport
			}
			viewport.isInlineScrollCondensing = isInlineScrollCondensing
			viewport.bind(player: input.player, topSafeInset: inset)
		} else {
			removeDanmaku()
		}
		foreground.bindForeground(frame: input.frame, cover: input.cover, buffering: input.coverProgress,
								  reports: input.active, scale: scale, reduceMotion: input.backdrop.reduceMotion,
								  showNetworkSpeed: showNetworkSpeed)
		loading.bind(player: input.player, isBuffering: input.buffering, isSuppressed: input.suppressSpinner,
					 reportsCenterVisibility: input.active, showNetworkSpeed: showNetworkSpeed,
					 reduceMotion: input.backdrop.reduceMotion)
		if let touch = input.touch {
			let view = touchView ?? PlayerStageTouchView(frame: bounds)
			if touchView == nil {
				insertSubview(view, aboveSubview: loading)
				touchView = view
			}
			view.bind(leadingReserve: touch.leadingReserve, usesPagingDrag: touch.paging,
					  enabled: touch.enabled, send: touch.send)
		} else {
			removeTouch()
		}
		updateStatus(input.status, reduceMotion: input.backdrop.reduceMotion)
	}

	private func updateStatus(_ status: Status?, reduceMotion: Bool) {
		if case let .error(message, unavailable, fullscreen, chrome, retry) = status {
			let view = failure ?? PlayerPlaybackErrorView(frame: bounds)
			if failure == nil {
				failure = view
				addSubview(view)
			}
			view.configure(message: message, unavailability: unavailable, fullscreen: fullscreen,
						   chrome: chrome, accent: .biliAccent, onRetry: retry)
		} else {
			failure?.detach()
			failure?.removeFromSuperview()
			failure = nil
		}
		let duration = AppMotionPolicy.duration(for: .control, reduceMotion: reduceMotion)
		if case let .ended(configuration) = status {
			let view = ended ?? PlayerEndedOverlayView(frame: bounds)
			view.configure(configuration)
			guard ended == nil else { return }
			ended = view
			addSubview(view)
			guard !reduceMotion, window != nil else { return }
			view.alpha = 0
			UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .curveEaseInOut]) {
				view.alpha = 1
			}
		} else if let view = ended {
			ended = nil
			view.isUserInteractionEnabled = false
			view.accessibilityElementsHidden = true
			let remove = {
				view.reset()
				view.removeFromSuperview()
			}
			guard !reduceMotion, window != nil, failure == nil else { remove(); return }
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
				view.alpha = 0
			} completion: { _ in remove() }
		}
		if case let .standby(reduceTransparency, play) = status {
			let view = standby ?? PlayerDeferredPlayOverlayView(frame: bounds)
			view.configure(reduceTransparency: reduceTransparency, onPlay: play)
			if standby == nil {
				standby = view
				addSubview(view)
			}
		} else if let view = standby {
			standby = nil
			view.isUserInteractionEnabled = false
			view.accessibilityElementsHidden = true
			let remove = {
				view.reset()
				view.removeFromSuperview()
			}
			guard !reduceMotion, window != nil, failure == nil else { remove(); return }
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
				view.alpha = 0
			} completion: { _ in remove() }
		}
	}

	private func removeTouch() {
		touchView?.detach()
		touchView?.removeFromSuperview()
		touchView = nil
	}

	private func removeRender() {
		render?.unbind()
		render?.removeFromSuperview()
		render = nil
	}

	private func removeAirPlay() {
		airPlay?.detach()
		airPlay?.removeFromSuperview()
		airPlay = nil
	}

	private func removeDanmaku() {
		danmaku?.detach()
		danmaku?.removeFromSuperview()
		danmaku = nil
	}

	func detach() {
		paging.detach()
		lifecycle.detach()
		updateStatus(nil, reduceMotion: true)
		pendingSize?.cancel()
		pendingSize = nil
		lastSize = nil
		onSize = nil
		removeTouch()
		removeDanmaku()
		removeAirPlay()
		removeRender()
		loading.detach()
		foreground.detach()
		backdrop.detach()
	}
}

@MainActor
private final class PlayerDeferredPlayOverlayView: UIControl {
	private static let buttonDiameter: CGFloat = 64
	private static let playImage = UIImage(
		systemName: "play.fill",
		withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
	)

	private let buttonContainer = UIView()
	private let circle = GlassBackdropSurface()
	private let glyph = UIImageView(image: playImage)
	private var onPlay: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = UIColor.black.withAlphaComponent(0.14)
		isAccessibilityElement = true
		accessibilityTraits = .button
		accessibilityLabel = String(localized: "Play")

		buttonContainer.isUserInteractionEnabled = false
		addSubview(buttonContainer)

		circle.overrideUserInterfaceStyle = .dark
		circle.isUserInteractionEnabled = false
		buttonContainer.addSubview(circle)

		glyph.isUserInteractionEnabled = false
		glyph.tintColor = .white
		glyph.contentMode = .center
		buttonContainer.addSubview(glyph)

		addTarget(self, action: #selector(handleTap), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var isHighlighted: Bool {
		didSet {
			let scale: CGFloat = isHighlighted ? 0.92 : 1
			let alpha: CGFloat = isHighlighted ? 0.88 : 1
			if UIAccessibility.isReduceMotionEnabled {
				buttonContainer.transform = CGAffineTransform(scaleX: scale, y: scale)
				buttonContainer.alpha = alpha
				return
			}
			UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.buttonContainer.transform = CGAffineTransform(scaleX: scale, y: scale)
				self.buttonContainer.alpha = alpha
			}
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let d = Self.buttonDiameter
		buttonContainer.bounds = CGRect(x: 0, y: 0, width: d, height: d)
		buttonContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
		circle.frame = buttonContainer.bounds
		glyph.frame = CGRect(x: 2, y: 0, width: d, height: d)
	}

	func configure(reduceTransparency: Bool, onPlay: @escaping () -> Void) {
		self.onPlay = onPlay
		circle.apply(.init(
			shape: .capsule,
			interactive: true,
			reduceTransparency: reduceTransparency,
			fallbackBlur: .systemUltraThinMaterialDark,
			reducedBackground: UIColor.black.withAlphaComponent(0.68),
			fallbackBorderWidth: 0
		))
	}

	func reset() {
		onPlay = nil
	}

	@objc private func handleTap() {
		onPlay?()
	}
}

enum PlayerStageArtwork {
	enum Content {
		case background(PlayerStageBackground)
		case still(UIImage, blackGround: Bool)
		case firstFrame(PlayerStageCover, buffering: Bool, reports: Bool, mode: PlayerMode, speed: Double, accent: UIColor)
	}

}

struct PlayerStageBackdropConfiguration: Equatable {
	let lease: PlayerOwnerLease?
	let immersive: Bool
	let portrait: Bool
	let inline: Bool
	let unified: Bool
	let fallbackCoverURL: String?
	let reduceTransparency: Bool
	let increasedContrast: Bool
	let reduceMotion: Bool
	let animateGround: Bool

	@MainActor func resolve(player: PlayerViewModel) -> PlayerStageBackground {
		guard immersive else { return inline ? .inline(unified: unified) : .clear }
		let backdrop = CinematicBackdrop(coverURL: fallbackCoverURL, player: player,
										 ownerLease: lease, isRouteActive: true)
		return .immersive(source: backdrop.sourceForDisplay, portrait: portrait)
	}
}

@MainActor
final class PlayerStageArtworkView: UIView {
	private var artwork: UIView?
	private var unified: Bool?
	private var fadingCover: UIView?
	private var backdrop: PlayerStageBackdropConfiguration?
	private var player: PlayerViewModel?
	private var observationID: UInt64 = 0
	private var foreground: Foreground?

	private struct Foreground: Equatable {
		let frame: PlayerStageFrame
		let cover: PlayerStageCover
		let buffering: Bool
		let reports: Bool
		let scale: CGFloat
		let reduceMotion: Bool
		let showNetworkSpeed: Bool
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		clipsToBounds = true
	}

	required init?(coder: NSCoder) { fatalError() }

	func routeSize(width: CGFloat?, height: CGFloat) -> CGSize {
		let width = width ?? bounds.width
		return CGSize(width: width.isFinite ? max(0, width) : 0, height: height.isFinite ? max(0, height) : 0)
	}

	func bindBackdrop(player: PlayerViewModel, configuration: PlayerStageBackdropConfiguration) {
		guard self.player !== player || backdrop != configuration else { return }
		self.player = player
		backdrop = configuration
		foreground = nil
		refresh()
	}

	func bindForeground(frame: PlayerStageFrame, cover: PlayerStageCover, buffering: Bool, reports: Bool,
						scale: CGFloat, reduceMotion: Bool, showNetworkSpeed: Bool) {
		let next = Foreground(frame: frame, cover: cover, buffering: buffering, reports: reports,
							  scale: scale, reduceMotion: reduceMotion, showNetworkSpeed: showNetworkSpeed)
		guard next != foreground else { return }
		backdrop = nil
		player = nil
		foreground = next
		refresh()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			observationID &+= 1
			cancelFade()
		} else {
			refresh()
		}
	}

	private func refresh() {
		observationID &+= 1
		guard window != nil else { return }
		let id = observationID
		let changed: @Sendable () -> Void = { [weak self] in
			Task { @MainActor in
				guard let self, self.observationID == id else { return }
				self.refresh()
			}
		}
		if let backdrop, let player {
			let background = withObservationTracking {
				backdrop.resolve(player: player)
			} onChange: { changed() }
			showBackground(background, reduceTransparency: backdrop.reduceTransparency,
						   increasedContrast: backdrop.increasedContrast, reduceMotion: backdrop.reduceMotion,
						   animateGround: backdrop.animateGround)
		} else if let foreground {
			guard foreground.frame == .firstFrame else {
				replaceCover(with: foreground.frame, reduceMotion: foreground.reduceMotion)
				return
			}
			let (mode, speed) = withObservationTracking {
				let player = PlayerViewModel.shared
				return (player.mode, player.stats.networkSpeed)
			} onChange: { changed() }
			let content = PlayerStageArtwork.Content.firstFrame(foreground.cover, buffering: foreground.buffering,
				reports: foreground.reports, mode: mode, speed: speed, accent: .biliAccent)
			render(content, scale: foreground.scale, reduceMotion: foreground.reduceMotion,
				   showNetworkSpeed: foreground.showNetworkSpeed)
		}
	}

	func render(_ content: PlayerStageArtwork.Content, scale: CGFloat, reduceTransparency: Bool = false,
				increasedContrast: Bool = false, reduceMotion: Bool, animateGround: Bool = false, showNetworkSpeed: Bool) {
		switch content {
		case .background(let background):
			showBackground(background, reduceTransparency: reduceTransparency, increasedContrast: increasedContrast,
						   reduceMotion: reduceMotion, animateGround: animateGround)
		case let .still(image, blackGround):
			showStill(image, blackGround: blackGround)
		case let .firstFrame(cover, buffering, reports, mode, speed, accent):
			firstFrame().configure(cover, scale: scale, reduceMotion: reduceMotion, buffering: buffering, reports: reports,
								   display: showNetworkSpeed ? .seekBarCapsule : .centerOverlay,
								   mode: mode, speed: speed, accent: accent)
		}
	}

	private func replaceCover(with frame: PlayerStageFrame, reduceMotion: Bool) {
		if reduceMotion { cancelFade() }
		// Release downloads and visibility reporting immediately; only the pixels fade.
		let snapshot = !reduceMotion && artwork is PlayerStageArtworkCoverView
			? artwork?.snapshotView(afterScreenUpdates: false) : nil
		if case .still(let image) = frame {
			showStill(image, blackGround: false)
		} else {
			clearArtwork()
		}
		guard let snapshot else { return }
		snapshot.frame = bounds
		snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		addSubview(snapshot)
		fadingCover = snapshot
		UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
			snapshot.alpha = 0
		} completion: { [weak self] _ in
			guard let self, self.fadingCover === snapshot else { return }
			self.cancelFade()
		}
	}

	private func cancelFade() {
		let snapshot = fadingCover
		fadingCover = nil
		snapshot?.layer.removeAllAnimations()
		snapshot?.removeFromSuperview()
	}

	private func mount<T: UIView>(_ make: @autoclosure () -> T) -> T {
		if let current = artwork as? T { return current }
		clearArtwork()
		let view = make()
		view.frame = bounds
		view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		addSubview(view)
		artwork = view
		return view
	}

	func showStill(_ image: UIImage, blackGround: Bool) {
		let view = mount(UIImageView())
		view.contentMode = .scaleAspectFit
		view.backgroundColor = blackGround ? .black : .clear
		view.image = image
	}

	func firstFrame() -> PlayerStageArtworkCoverView {
		cancelFade()
		return mount(PlayerStageArtworkCoverView())
	}

	func showBackground(_ background: PlayerStageBackground, reduceTransparency: Bool,
						increasedContrast: Bool, reduceMotion: Bool, animateGround: Bool) {
		cancelFade()
		switch background {
		case .clear:
			clearArtwork()
		case .inline(let next):
			if artwork != nil { clearArtwork() }
			let color = UIColor.black.withAlphaComponent(next ? 0 : 1)
			let animated = animateGround && !reduceMotion && window != nil
			if animated, let unified, unified != next {
				UIView.animate(withDuration: 0.45, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
					self.backgroundColor = color
				}
			} else if !animated || unified == nil {
				layer.removeAnimation(forKey: "backgroundColor")
				backgroundColor = color
			}
			unified = next
		case let .immersive(source, portrait):
			guard let source else {
				clearArtwork()
				backgroundColor = .black
				return
			}
			let view = mount(PlayerAmbientArtworkView())
			view.showBackdrop(source: source, style: .fullscreen(portrait: portrait), animateChanges: true,
							  reduceTransparency: reduceTransparency, increasedContrast: increasedContrast,
							  reduceMotion: reduceMotion)
		}
	}

	func detach() {
		observationID &+= 1
		player = nil
		backdrop = nil
		foreground = nil
		cancelFade()
		clearArtwork()
	}

	private func clearArtwork() {
		layer.removeAnimation(forKey: "backgroundColor")
		(artwork as? PlayerStageArtworkCoverView)?.detach()
		(artwork as? PlayerAmbientArtworkView)?.detach()
		(artwork as? UIImageView)?.image = nil
		artwork?.removeFromSuperview()
		artwork = nil
		unified = nil
		backgroundColor = .clear
	}
}

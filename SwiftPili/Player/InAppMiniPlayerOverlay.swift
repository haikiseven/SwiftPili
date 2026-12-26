import Observation
import SwiftUI
import UIKit

extension MiniPlayerStageView.Configuration {
	@MainActor
	static func shell(
		top: CGFloat, bottom: CGFloat, margin: CGFloat, covered: Bool,
		sceneID: UUID?, environment: AppServiceEnvironment, motion: AppMotionPreferences
	) -> Self {
		let scheme = environment.colorScheme
		let glass = scheme == .dark ? AppStroke.glassBorder(for: scheme) : Color.white.opacity(0.24)
		func resolve(_ color: Color) -> UIColor { environment.resolve(color) }
		return Self(
			top: top, bottom: bottom, margin: margin, covered: covered,
			sceneID: sceneID, enabled: environment.isEnabled,
			accent: resolve(.biliAccent), glassBorder: resolve(glass),
			cardBorder: resolve(AppStroke.cardBorder(for: scheme)),
			reduceMotion: motion.reduceMotion, reducesGeometry: motion.reducesGeometry,
			reduceTransparency: environment.effectiveReduceTransparency
		)
	}
}

final class MiniPlayerStageView: UIView {
	private typealias Policy = InAppMiniPlayerLayoutPolicy

	struct Configuration: Equatable {
		var top, bottom, margin: CGFloat
		var covered: Bool
		var sceneID: UUID?
		var enabled: Bool
		var accent, glassBorder, cardBorder: UIColor
		var reduceMotion, reducesGeometry, reduceTransparency: Bool
	}

	private struct Presentation {
		let activationID: UInt64
		let session: InAppMiniPlayerSession
		var dock: MiniPlayerDockPosition
		let aspect: CGFloat?
		let portrait: Bool
		let playback: MiniPlayerCardView.Playback
		let surface: MiniPlayerCardView.Surface?
	}

	private let state = InAppMiniPlayerState.shared
	private var configuration: Configuration?
	private var restore: ((InAppMiniPlayerSession) -> Void)?
	private var observationID: UInt64 = 0
	private var presentation: Presentation?
	private var card: MiniPlayerCardView?
	private var drag = MiniPlayerCardDrag.idle
	private var dragSize: CGSize?
	private var dismissing = false
	private var departure: (id: UInt64, view: UIView)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		trackDivisionLayout { [weak self] in self?.cancelDrag() }
	}

	required init?(coder: NSCoder) { fatalError() }

	func configure(_ next: Configuration, coordinator: AppCoordinator) {
		configure(next) { [weak coordinator] session in
			coordinator?.restoreFromMiniPlayer(session)
		}
	}

	func configure(_ next: Configuration, restore: @escaping (InAppMiniPlayerSession) -> Void) {
		self.restore = restore
		guard next != configuration else { return }
		let previous = configuration
		configuration = next
		isUserInteractionEnabled = next.enabled && !next.covered
		if next.reduceMotion || next.reducesGeometry { clearDeparture() }
		if previous?.sceneID != next.sceneID { unmount() }
		if !next.enabled || previous?.top != next.top || previous?.bottom != next.bottom ||
			previous?.margin != next.margin {
			cancelDrag()
		}
		if previous == nil || previous?.sceneID != next.sceneID || previous?.covered != next.covered {
			synchronizeVisibility()
		} else if let presentation, currentSession != nil {
			display(presentation, configuration: next)
		}
	}

	override func willMove(toWindow newWindow: UIWindow?) {
		if let window, window !== newWindow {
			observationID &+= 1
			unmount()
		}
		super.willMove(toWindow: newWindow)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		synchronizeVisibility()
	}

	override var isHidden: Bool {
		didSet { if oldValue != isHidden { synchronizeVisibility() } }
	}

	func reset() {
		configuration = nil
		restore = nil
		synchronizeVisibility()
	}

	private func synchronizeVisibility() {
		observationID &+= 1
		guard window != nil, !isHidden, let configuration else {
			unmount()
			return
		}
		if configuration.covered { return depart() }
		observe(observationID)
	}

	private func observe(_ id: UInt64) {
		guard observationID == id, let configuration else { return }
		let next = withObservationTracking {
			readPresentation(sceneID: configuration.sceneID)
		} onChange: { [weak self] in
			Task { @MainActor in self?.observe(id) }
		}
		guard let next else { return depart() }
		display(next, configuration: configuration)
	}

	private func readPresentation(sceneID: UUID?) -> Presentation? {
		guard let session = state.activeSession, let player = PlayerViewModel.existingShared,
			  player.isCurrentOwner(session.ownerLease, in: sceneID) else { return nil }
		let aspect = player.chrome.videoAspectRatio
		let lease = player.surfaceLease(matching: session.ownerLease, role: .miniPlayer)
		let surface = player.session.currentURL == nil ? nil : lease.map {
			MiniPlayerCardView.Surface(lease: $0, generation: player.routeOwnership.playerGeneration,
									   controller: player.backend.renderViewController.map(ObjectIdentifier.init))
		}
		return Presentation(
			activationID: state.activationID, session: session, dock: state.dockPosition, aspect: aspect,
			portrait: DetailPlayerGeometry.isPortraitAspect(
				aspect, fallback: session.isPortrait || player.chrome.isPortraitContent
			),
			playback: .init(session: player.session, clock: player.clock, coverURL: session.coverURL,
							pipActive: player.backend.isPiPActive),
			surface: surface
		)
	}

	private func clearDeparture() {
		let view = departure?.view
		departure = nil
		view?.layer.removeAllAnimations()
		view?.removeFromSuperview()
	}

	private func depart() {
		guard let card, let presentation else { return }
		guard !dismissing, let configuration, !configuration.reduceMotion,
			  !configuration.reducesGeometry, !card.bounds.isEmpty,
			  let snapshot = card.snapshotView(afterScreenUpdates: false) else { return unmount() }
		let visible = card.layer.presentation() ?? card.layer
		snapshot.bounds = card.bounds
		snapshot.center = visible.position
		snapshot.alpha = CGFloat(visible.opacity)
		snapshot.transform = visible.affineTransform()
		// Only pixels survive the handoff, never the player binding or pan recognizer.
		unmount()
		departure = (presentation.activationID, snapshot)
		addSubview(snapshot)
		MiniPlayerCardView.animateDeparture(snapshot) { [weak self, weak snapshot] in
			guard let self, let snapshot, self.departure?.view === snapshot else { return }
			self.clearDeparture()
		}
	}

	private func unmount() {
		clearDeparture()
		let previous = card
		card = nil
		presentation = nil
		dismissing = false
		drag = .idle
		dragSize = nil
		previous?.reset()
		previous?.removeFromSuperview()
	}

	private func display(_ next: Presentation, configuration: Configuration) {
		guard let player = PlayerViewModel.existingShared else { return }
		let returning = departure?.id == next.activationID
		if presentation?.activationID != next.activationID { unmount() }
		guard !dismissing else { return }
		let session = next.session
		let owner = session.ownerLease
		let entering = self.card == nil
		let card = self.card ?? MiniPlayerCardView()
		if entering {
			self.card = card
			let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
			pan.maximumNumberOfTouches = 1
			pan.cancelsTouchesInView = true
			card.addGestureRecognizer(pan)
			addSubview(card)
		}
		presentation = next
		if entering {
			positionCard(animated: false)
		}
		let style = MiniPlayerCardView.Configuration(
			owner: owner, title: session.title, mode: session.mode, playback: next.playback,
			accent: configuration.accent, glassBorder: configuration.glassBorder,
			cardBorder: configuration.cardBorder, reduceMotion: configuration.reduceMotion,
			reducesGeometry: configuration.reducesGeometry, reduceTransparency: configuration.reduceTransparency
		)
		card.configure(style, surface: next.surface, clock: player.clock,
					   resolveTime: { player.resolvedDisplayTime(mediaTime: $0) }) { [weak self] action in
			self?.performAction(action)
		}
		if !entering {
			positionCard(animated: !drag.isDragging)
		} else if !returning {
			card.animateEntrance()
		}

		// Claim outside observation. An inline return or another owner must never lose its surface.
		if currentSession != nil, player.surfaceLease(matching: owner, role: .miniPlayer) == nil,
		   player.activeSurfaceLease == nil || player.activeSurfaceLease?.ownerLease == owner {
			_ = player.prepareSurfaceHandoff(ownerLease: owner, to: .miniPlayer)
		}
	}

	private var currentSession: InAppMiniPlayerSession? {
		guard let configuration, !configuration.covered, window != nil, !isHidden,
			  presentation?.activationID == state.activationID, let session = state.activeSession,
			  PlayerViewModel.existingShared?.isCurrentOwner(session.ownerLease, in: configuration.sceneID) == true
		else { return nil }
		return session
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		guard configuration?.enabled == true, card != nil, !dismissing, currentSession != nil else { return nil }
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	override func safeAreaInsetsDidChange() {
		super.safeAreaInsetsDidChange()
		cancelDrag()
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if let dragSize, dragSize != bounds.size { cancelDrag() }
		positionCard(animated: false)
	}

	// The policy and pan velocity both use physical screen coordinates.
	private var safeArea: NSDirectionalEdgeInsets {
		let insets = safeAreaInsets
		return .init(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
	}

	private func positionCard(animated: Bool) {
		guard !dismissing, let card, let presentation, let configuration, !bounds.isEmpty else { return }
		let preferred = Policy.cardSize(isPortrait: presentation.portrait,
								   isPad: DeviceCapability.isExpandedRegularCanvas(for: traitCollection),
								   containerSize: bounds.size, videoAspectRatio: presentation.aspect)
		let division = activeDivision
		let usable = safeAreaLayoutGuide.layoutFrame.inset(by: UIEdgeInsets(
			top: configuration.top, left: configuration.margin, bottom: configuration.bottom, right: configuration.margin))
		let size = Policy.fittingCard(preferred, usable: usable, division: division)
		let anchor = Policy.anchorCenter(for: presentation.dock, cardSize: size, containerSize: bounds.size,
										 safeArea: safeArea, topBarClearance: configuration.top,
										 bottomBarClearance: configuration.bottom, horizontalMargin: configuration.margin,
										 division: division)
		let center = CGPoint(x: anchor.x + drag.offset.width, y: anchor.y + drag.offset.height)
		let progress = drag.isDragging
			? Policy.dismissProgress(currentCenterX: center.x, cardWidth: size.width, containerWidth: bounds.width)
			: nil
		let resized = card.bounds.size != size
		guard resized || card.center != center || drag.isDragging ||
			  !card.transform.isIdentity || card.alpha != 1 else { return }
		let changes = {
			if resized {
				card.bounds.size = size
				card.layoutIfNeeded()
			}
			card.center = center
			card.applyDragFeedback(edgeProgress: progress)
		}
		if animated && !configuration.reducesGeometry {
			UIView.animate(withDuration: 0.26, delay: 0,
						   options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut], animations: changes)
		} else {
			changes()
		}
	}

	private func performAction(_ action: MiniPlayerCardView.Action) {
		guard !dismissing, !drag.isDragging, configuration?.enabled == true,
			  let current = currentSession else { return }
		switch action {
		case .restore:
			restore?(current)
		case .close:
			dismiss(direction: nil)
		case .togglePlayback:
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			PlayerViewModel.existingShared?.togglePlayPause()
		}
	}

	private func cancelDrag() {
		guard drag.isDragging else { return }
		drag = .cancelled
		dragSize = nil
		positionCard(animated: false)
	}

	@objc private func handlePan(_ pan: UIPanGestureRecognizer) {
		guard let card, pan.view === card, !dismissing, configuration?.enabled == true,
			  currentSession != nil else { return }
		let delta = pan.translation(in: self)
		let translation = CGSize(width: delta.x, height: delta.y)
		switch pan.state {
		case .began:
			card.cancelButtonTracking()
			card.layer.removeAllAnimations()
			dragSize = bounds.size
			drag = .dragging(translation)
			positionCard(animated: false)
		case .changed:
			guard drag.isDragging, dragSize == bounds.size else { return cancelDrag() }
			drag.update(translation)
			positionCard(animated: false)
		case .ended:
			guard drag.isDragging, dragSize == bounds.size else { return cancelDrag() }
			dragSize = nil
			release(translation: translation, velocity: pan.velocity(in: self))
		case .cancelled, .failed:
			cancelDrag()
		default:
			break
		}
	}

	private func release(translation: CGSize, velocity: CGPoint) {
		guard let card, let configuration else { return }
		let anchor = CGPoint(x: card.center.x - drag.offset.width, y: card.center.y - drag.offset.height)
		let action = Policy.resolveRelease(
			anchorCenter: anchor, translation: translation,
			predictedEndTranslation: MiniPlayerCardDrag.predictedEndTranslation(translation, velocity: velocity),
			cardSize: card.bounds.size, containerSize: bounds.size, safeArea: safeArea,
			topBarClearance: configuration.top, bottomBarClearance: configuration.bottom,
			horizontalMargin: configuration.margin, snapsHorizontallyToCorners: true
		)
		switch action {
		case .dismiss(let direction):
			drag = .swiping(translation)
			card.center = CGPoint(x: anchor.x + translation.width, y: anchor.y + translation.height)
			dismiss(direction: direction)
		case .snap(let target):
			let changedEdge = target.edge != state.dockPosition.edge
			drag = .idle
			if target != state.dockPosition { state.dockPosition = target }
			presentation?.dock = target
			positionCard(animated: true)
			if changedEdge || hypot(translation.width, translation.height) > 14 {
				UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.65)
			}
		}
	}

	private func dismiss(direction: Policy.DismissDirection?) {
		guard let card, let session = currentSession else { return }
		dismissing = true
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		card.animateDismissal(direction: direction) { [weak self, weak card] in
			guard let self, let card, self.card === card, self.dismissing,
				  self.currentSession?.ownerLease == session.ownerLease else { return }
			PlayerViewModel.existingShared?.dismissMiniPlayer(matching: session.ownerLease)
			self.unmount()
		}
	}
}

import QuartzCore
import UIKit

enum PlayerPresentationCornerPolicy {
	static let pipRestoreRadius: CGFloat = 12

	static func cornerRadius(isPiPRestoringInline: Bool) -> CGFloat {
		isPiPRestoringInline ? pipRestoreRadius : 0
	}
}

final class PlayerContainerView: UIView, PlayerRenderAttachment {
	func bind(generation: Int, surfaceLease: PlayerSurfaceLease, cornerRadius: CGFloat) {
		let player = PlayerViewModel.shared
		guard generation == player.playerGeneration else { return }
		guard player.registerRenderAttachment(self, surfaceLease: surfaceLease) else {
			// A late update for a previous lease must not clear a newer binding.
			if player.renderAttachment !== self {
				update(hostedVC: nil, generation: -1, presentationCornerRadius: 0)
			}
			return
		}
		update(hostedVC: player.backend.renderViewController,
			   generation: attachedGeneration ?? player.playerGeneration,
			   presentationCornerRadius: cornerRadius)
		observeMirror(player.practice)
		syncHostedSurfaceLayoutIfNeeded()
		guard window != nil else { return }
		Task { @MainActor [weak self, weak player] in
			guard let self, let player, player.renderAttachmentSurfaceLease == surfaceLease else { return }
			player.renderAttachmentDidChange(self)
		}
	}

	func unbind() {
		PlayerViewModel.shared.unregisterRenderAttachment(self)
		update(hostedVC: nil, generation: -1, presentationCornerRadius: 0)
		removeSurfaceStill(animated: false)
		mirrorBinder.stop()
		applyMirror(false)
	}

	private let mirrorBinder = ObservationBinder<Bool>()

	/// Mirrors only the hosted video surface; danmaku and subtitle overlays are siblings.
	private func observeMirror(_ practice: PlayerPracticeController) {
		guard !mirrorBinder.isObserving else { return }
		mirrorBinder.start(derive: { practice.isMirrored }, apply: { [weak self] mirrored, _ in
			self?.applyMirror(mirrored)
		})
	}

	private func applyMirror(_ mirrored: Bool) {
		let transform = mirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
		guard !CATransform3DEqualToTransform(layer.sublayerTransform, transform) else { return }
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layer.sublayerTransform = transform
		CATransaction.commit()
	}

	private weak var hostedVC: UIViewController?
	private var attachedGeneration: Int?
	private var presentationCornerRadius: CGFloat = 0
	private var lastLoggedSurface: CGRect = .zero

	var currentPresentationCornerRadius: CGFloat { presentationCornerRadius }

	private var recoveryCoverView: UIImageView?
	private var recoveryCoverIdentity: UInt64?
	private var surfaceStillView: UIImageView?
	var isInlineScrollCondensing = false {
		didSet {
			guard oldValue != isInlineScrollCondensing, !isInlineScrollCondensing else { return }
			layoutSurface(layoutContainer: false)
			PlayerViewModel.shared.noteInlineVideoRect(from: self)
			PlayerViewModel.shared.renderAttachmentDidChange(self)
		}
	}

	func installSurfaceStill(_ image: UIImage, contentMode: UIView.ContentMode) {
		let still = surfaceStillView ?? UIImageView()
		still.layer.removeAllAnimations()
		still.image = image
		still.contentMode = contentMode
		still.alpha = 1
		still.backgroundColor = .black
		still.clipsToBounds = true
		still.isUserInteractionEnabled = false
		still.accessibilityElementsHidden = true
		still.frame = bounds
		still.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		surfaceStillView = still
		if still.superview !== self { addSubview(still) }
		keepCoversInFront()
	}

	func removeSurfaceStill(animated: Bool) {
		guard let still = surfaceStillView else { return }
		surfaceStillView = nil
		guard animated, window != nil else {
			still.removeFromSuperview()
			return
		}
		UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState]) {
			still.alpha = 0
		} completion: { _ in
			still.removeFromSuperview()
		}
	}

	private func keepCoversInFront() {
		if let surfaceStillView { bringSubviewToFront(surfaceStillView) }
		if let recoveryCoverView { bringSubviewToFront(recoveryCoverView) }
	}

	func installRecoveryCover(_ image: UIImage, identity: UInt64) -> PlayerRecoveryCoverMount {
		let snapshot = presentationSnapshot
		guard snapshot.isVisible, snapshot.boundsUsable,
			  window?.isHidden == false,
			  image.size.width > 1, image.size.height > 1 else { return .unavailable }
		if let current = recoveryCoverView, recoveryCoverIdentity == identity,
		   current.image === image, current.superview === self,
		   !current.isHidden, current.alpha > 0.001 {
			if current.frame != bounds { current.frame = bounds }
			if subviews.last !== current { bringSubviewToFront(current) }
			return .mounted
		}
		let cover = recoveryCoverView ?? UIImageView()
		cover.isHidden = false
		cover.alpha = 1
		cover.image = image
		cover.contentMode = .scaleAspectFit
		cover.backgroundColor = .clear
		cover.isOpaque = false
		cover.isUserInteractionEnabled = false
		if cover.frame != bounds { cover.frame = bounds }
		cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		recoveryCoverView = cover
		recoveryCoverIdentity = identity
		if cover.superview !== self { addSubview(cover) }
		if subviews.last !== cover { bringSubviewToFront(cover) }
		return .mounted
	}

	func removeRecoveryCover(identity: UInt64) {
		guard recoveryCoverIdentity == identity else { return }
		recoveryCoverView?.removeFromSuperview()
		recoveryCoverView?.image = nil
		recoveryCoverView = nil
		recoveryCoverIdentity = nil
	}

	private func logSurfaceIfMoved() {
		guard PlayerLog.isCapturing else { return }
		let surface = hostedVC?.view.frame ?? .zero
		let moved = abs(surface.minY - lastLoggedSurface.minY) > 0.5
			|| abs(surface.height - lastLoggedSurface.height) > 0.5
			|| abs(surface.width - lastLoggedSurface.width) > 0.5
		guard moved else { return }
		lastLoggedSurface = surface
		PlayerLog.log(
			"[PlayerChrome] surface container=\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded())) "
				+ "hosted=\(Int(surface.width.rounded()))x\(Int(surface.height.rounded())) "
				+ "at=\(Int(surface.minX.rounded())),\(Int(surface.minY.rounded()))"
		)
	}

	var presentationSnapshot: PlayerRenderAttachmentSnapshot {
		let hostedView = hostedVC?.view
		let isAttached = hostedView?.superview === self
		let containerBoundsUsable = bounds.width > 1 && bounds.height > 1
		let hostedBoundsUsable = (hostedView?.bounds.width ?? 0) > 1
			&& (hostedView?.bounds.height ?? 0) > 1
		return PlayerRenderAttachmentSnapshot(
			renderGeneration: attachedGeneration,
			isAttached: isAttached,
			isVisible: isAttached
				&& window != nil
				&& hostedView?.window != nil
				&& !isHidden
				&& alpha > 0.001,
			boundsUsable: containerBoundsUsable && hostedBoundsUsable
		)
	}

	private func surfaceFacts(
		incoming next: UIViewController?
	) -> InlineSurfaceBindingPolicy.InlineSurfaceFacts {
		let hosted = hostedVC
		return InlineSurfaceBindingPolicy.InlineSurfaceFacts(
			hasIncomingController: next != nil,
			hasHostedController: hosted != nil,
			controllerIdentityMatches: hosted === next,
			hostedViewIsAttached: hosted?.view.superview === self,
			hasLiveContainment: hosted?.parent != nil,
			containerIsInWindow: window != nil
		)
	}

	func attach(hostedVC: UIViewController?, generation: Int) {
		update(hostedVC: hostedVC, generation: generation)
	}

	func setPresentationCornerRadius(_ radius: CGFloat) {
		updatePresentationCornerRadius(
			radius,
			generation: attachedGeneration ?? -1
		)
	}

	@discardableResult
	func update(
		hostedVC next: UIViewController?,
		generation: Int,
		presentationCornerRadius: CGFloat? = nil
	) -> Bool {
		if generation < 0, let recoveryCoverIdentity {
			removeRecoveryCover(identity: recoveryCoverIdentity)
		}
		if let presentationCornerRadius {
			updatePresentationCornerRadius(
				presentationCornerRadius,
				generation: generation
			)
		}
		let facts = surfaceFacts(incoming: next)
		let needsReattach = InlineSurfaceBindingPolicy.needsReattach(facts)
		guard needsReattach else {
			let previousGeneration = attachedGeneration
			attachedGeneration = generation
			guard previousGeneration != generation else { return false }
			PlayerLog.log(
				"[Surface] inline generation advanced " +
					"\(previousGeneration.map { "\($0)" } ?? "-") → \(generation) " +
					"surface=kept controller=\(facts.hasIncomingController ? "y" : "n") " +
					"attached=\(facts.hostedViewIsAttached ? 1 : 0) " +
					"containment=\(facts.hasLiveContainment ? 1 : 0) " +
					"window=\(facts.containerIsInWindow ? 1 : 0)"
			)
			return false
		}
		if hostedVC != nil {
			PlayerLog.log(
				"[Surface] inline detach generation=\(attachedGeneration ?? -1) " +
					"attached=\(facts.hostedViewIsAttached ? 1 : 0) " +
					"containment=\(facts.hasLiveContainment ? 1 : 0)"
			)
		}
		removeCurrentChild()
		// A frame left from an earlier handoff must not sit over the video this container hosts again.
		if next != nil { removeSurfaceStill(animated: false) }
		hostedVC = next
		attachedGeneration = generation
		embedIfNeeded()
		if next != nil {
			PlayerLog.log(
				"[Surface] inline attached generation=\(generation) " +
					"embedded=\(next?.view.superview === self ? 1 : 0) " +
					"window=\(window != nil ? 1 : 0)"
			)
		}
		return true
	}

	private func updatePresentationCornerRadius(
		_ requestedRadius: CGFloat,
		generation: Int
	) {
		let radius = max(0, requestedRadius)
		guard presentationCornerRadius != radius else { return }
		presentationCornerRadius = radius
		layer.cornerRadius = radius
		layer.cornerCurve = .continuous
		clipsToBounds = radius > 0
		PlayerLog.log(
			"[Surface] PiP restore mask radius=\(Int(radius.rounded())) " +
				"clips=\(clipsToBounds ? 1 : 0) generation=\(generation) " +
				"bounds=\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded())) " +
				"window=\(window != nil ? 1 : 0) " +
				"hosted=\(hostedVC?.view.superview === self ? 1 : 0) " +
				"hostedBounds=\(Int((hostedVC?.view.bounds.width ?? 0).rounded()))x" +
				"\(Int((hostedVC?.view.bounds.height ?? 0).rounded()))"
		)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		embedIfNeeded()
		syncHostedSurfaceLayoutIfNeeded()
		PlayerViewModel.shared.renderAttachmentDidChange(self)
	}

	func syncHostedSurfaceLayoutIfNeeded() {
		layoutSurface(layoutContainer: true)
	}

	private func layoutSurface(layoutContainer: Bool) {
		guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
		embedIfNeeded()
		guard let hostedView = hostedVC?.view, hostedView.superview === self else { return }
		guard hostedView.bounds.size != bounds.size else {
			if !isInlineScrollCondensing { hostedView.layoutIfNeeded() }
			return
		}
		func resize() {
			hostedView.frame = bounds
			if !isInlineScrollCondensing {
				if layoutContainer { layoutIfNeeded() }
				hostedView.layoutIfNeeded()
			}
		}
		if UIView.inheritedAnimationDuration == 0 {
			UIView.performWithoutAnimation {
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				resize()
				CATransaction.commit()
			}
		} else {
			resize()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layoutSurface(layoutContainer: false)
		guard !isInlineScrollCondensing else { return }
		PlayerViewModel.shared.noteInlineVideoRect(from: self)
		PlayerViewModel.shared.renderAttachmentDidChange(self)
		logSurfaceIfMoved()
	}

	private func embedIfNeeded() {
		guard let vc = hostedVC, window != nil else { return }
		if vc.view.superview === self, vc.parent != nil { return }

		if vc.view.superview === self {
			if let parentVC = parentViewController {
				parentVC.addChild(vc)
				vc.didMove(toParent: parentVC)
			}
			return
		}

		if vc.parent != nil {
			vc.willMove(toParent: nil)
			vc.view.removeFromSuperview()
			vc.removeFromParent()
		}

		if let parentVC = parentViewController {
			parentVC.addChild(vc)
			addSubview(vc.view)
			pinEdges(vc.view)
			vc.didMove(toParent: parentVC)
		} else {
			addSubview(vc.view)
			pinEdges(vc.view)
		}
		if bounds.width > 1, bounds.height > 1 {
			UIView.performWithoutAnimation {
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				vc.view.frame = bounds
				vc.view.layoutIfNeeded()
				CATransaction.commit()
			}
		}
		keepCoversInFront()
	}

	private func removeCurrentChild() {
		for sub in subviews {
			if sub === recoveryCoverView || sub === surfaceStillView { continue }
			if let vc = sub.next as? UIViewController, vc.view === sub {
				vc.willMove(toParent: nil)
				sub.removeFromSuperview()
				vc.removeFromParent()
			} else {
				sub.removeFromSuperview()
			}
		}
	}

	private func pinEdges(_ view: UIView) {
		view.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			view.topAnchor.constraint(equalTo: topAnchor),
			view.bottomAnchor.constraint(equalTo: bottomAnchor),
			view.leadingAnchor.constraint(equalTo: leadingAnchor),
			view.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
	}

	private var parentViewController: UIViewController? {
		var responder: UIResponder? = self
		while let next = responder?.next {
			if let vc = next as? UIViewController { return vc }
			responder = next
		}
		return nil
	}
}

final class InlineSlotProbeView: UIView {
	var cornerRadius: CGFloat
	var isInlineScrollCondensing = false {
		didSet {
			guard oldValue != isInlineScrollCondensing, !isInlineScrollCondensing else { return }
			reportGeometry()
		}
	}

	init(cornerRadius: CGFloat) {
		self.cornerRadius = cornerRadius
		super.init(frame: .zero)
		isUserInteractionEnabled = false
		backgroundColor = .clear
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("InlineSlotProbeView is created in code only")
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		guard !isInlineScrollCondensing else { return }
		reportGeometry()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard !isInlineScrollCondensing else { return }
		reportGeometry()
	}

	func scheduleGeometryReport() {
		Task { @MainActor [weak self] in
			self?.reportGeometry()
		}
	}

	private func reportGeometry() {
		guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
		PlayerViewModel.shared.noteInlineSlotGeometry(from: self, cornerRadius: cornerRadius)
	}
}

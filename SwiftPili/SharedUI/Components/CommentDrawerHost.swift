import UIKit

final class CommentDrawerPassthroughView: UIView {
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}
}

/// Shared lifecycle, reply-stack hosting, and spring transition base for compact and portrait
/// fullscreen comment drawers.
@MainActor
class CommentDrawerHostBase: UIViewController, UIGestureRecognizerDelegate {
	var stack: CommentReplyStack?
	var host: CommentReplyNavigationController?
	var isShown = false
	var isAnimating = false
	var isDragging = false
	var transitionToken: UInt64 = 0

	var isBusy: Bool { isAnimating || isDragging }

	@discardableResult
	func mountReplyHost(
		_ stack: CommentReplyStack,
		in container: UIView,
		below sibling: UIView? = nil,
		backgroundColor: UIColor,
		interfaceStyle: UIUserInterfaceStyle
	) -> CommentReplyNavigationController {
		let controller = CommentReplyNavigationController()
		controller.apply(stack)
		controller.view.backgroundColor = backgroundColor
		controller.overrideUserInterfaceStyle = interfaceStyle
		controller.view.overrideUserInterfaceStyle = interfaceStyle
		controller.mount(in: self, container: container, below: sibling)
		host = controller
		return controller
	}

	func evictReplyHost() {
		guard let host else { return }
		self.host = nil
		if host.parent === self {
			host.evictFromDrawer()
		}
	}

	func animateDrawerTransition(
		reduces: Bool,
		bounce: CGFloat = 0.05,
		initialVelocity: CGFloat = 0,
		token: UInt64,
		animations: @escaping () -> Void,
		completion: @escaping @MainActor () -> Void
	) {
		let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]
		let done: (Bool) -> Void = { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self, self.transitionToken == token else { return }
				completion()
			}
		}
		if reduces {
			UIView.animate(
				withDuration: 0.18,
				delay: 0,
				options: options.union(.curveEaseInOut),
				animations: animations,
				completion: done
			)
		} else {
			UIView.animate(
				springDuration: 0.34,
				bounce: bounce,
				initialSpringVelocity: initialVelocity,
				delay: 0,
				options: options,
				animations: animations,
				completion: done
			)
		}
	}
}

@MainActor
final class CommentDrawerViewController: CommentDrawerHostBase, CommentZoomDismissalHost {
	private static var detachedTopCornerRadius: CGFloat { 20 }
	private static var maxScrimAlpha: CGFloat { 0.28 }

	private var props: CommentDrawerConfiguration?
	private let scrimView: UIView = {
		let view = UIView()
		view.backgroundColor = .black
		view.alpha = 0
		view.isHidden = true
		view.isUserInteractionEnabled = false
		view.isAccessibilityElement = false
		return view
	}()
	private weak var attachedPresentation: CommentZoomPresentation?
	private var needsRootFlush = false
	private var rootFlushTask: Task<Void, Never>?
	private var pendingAction: (@MainActor () -> Void)?
	private var lastPresented: Bool?
	private var lastAllowsInteractiveDismissal: Bool?
	private var lastInterfaceStyle: UIUserInterfaceStyle?
	private var isDetachingDrawer = false

	private var hiddenOffset: CGFloat { max(view.bounds.height, 480) }
	private var isMounted: Bool { host.map { !$0.view.isHidden } ?? false }

	override func loadView() {
		view = CommentDrawerPassthroughView()
		view.backgroundColor = .clear
		pin(scrimView, to: view)
	}

	private func pin(_ child: UIView, to container: UIView) {
		child.translatesAutoresizingMaskIntoConstraints = false
		container.addSubview(child)
		NSLayoutConstraint.activate([
			child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
			child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
			child.topAnchor.constraint(equalTo: container.topAnchor),
			child.bottomAnchor.constraint(equalTo: container.bottomAnchor)
		])
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard let host, !isShown, !isAnimating, props?.reducesMotion == false else { return }
		host.view.transform = CGAffineTransform(translationX: 0, y: hiddenOffset)
	}

	func mountDrawer(in owner: UIViewController, container: UIView) {
		guard parent !== owner || viewIfLoaded?.superview !== container else { return }
		detachDrawer()
		owner.addChild(self)
		pin(view, to: container)
		didMove(toParent: owner)
	}

	private func detachDrawer() {
		guard !isDetachingDrawer, parent != nil || viewIfLoaded?.superview != nil else { return }
		isDetachingDrawer = true
		defer { isDetachingDrawer = false }
		if parent != nil { willMove(toParent: nil) }
		viewIfLoaded?.removeFromSuperview()
		if parent != nil { removeFromParent() }
	}

	func update(_ new: CommentDrawerConfiguration, stack: CommentReplyStack?) {
		loadViewIfNeeded()
		self.stack = stack
		let previousAllowsInteractiveDismissal = lastAllowsInteractiveDismissal
		let previousInterfaceStyle = lastInterfaceStyle
		props = new
		lastAllowsInteractiveDismissal = new.allowsInteractiveDismissal
		lastInterfaceStyle = new.interfaceStyle
		if attachedPresentation !== new.presentation {
			attachedPresentation?.detach(self)
			attachedPresentation = new.presentation
			new.presentation.attach(self)
		}
		host?.view.overrideUserInterfaceStyle = new.interfaceStyle
		if new.isPresented || isShown {
			needsRootFlush = true
		} else {
			needsRootFlush = false
			rootFlushTask?.cancel()
			rootFlushTask = nil
		}
		let previous = lastPresented
		lastPresented = new.isPresented
		if previous == nil {
			if new.isPresented {
				new.onPresentationChanged(true)
				present()
			}
			return
		}
		if previous != new.isPresented {
			rootFlushTask?.cancel()
			rootFlushTask = nil
			new.onPresentationChanged(new.isPresented)
			if new.isPresented {
				cancelPendingAction()
				present()
			} else {
				dismiss()
			}
		} else if new.isPresented && !isShown && !isAnimating {
			cancelPendingAction()
			present()
		} else if isShown {
			let needsImmediateFlush = previousAllowsInteractiveDismissal != new.allowsInteractiveDismissal
				|| previousInterfaceStyle != new.interfaceStyle
			if needsImmediateFlush {
				rootFlushTask?.cancel()
				rootFlushTask = nil
				flushRoot()
			} else {
				scheduleRootFlush()
			}
		}
	}

	func teardown() {
		guard props != nil else { return }
		props = nil
		transitionToken &+= 1
		isShown = false
		isAnimating = false
		isDragging = false
		lastPresented = nil
		lastAllowsInteractiveDismissal = nil
		lastInterfaceStyle = nil
		scrimView.layer.removeAllAnimations()
		scrimView.alpha = 0
		scrimView.isHidden = true
		needsRootFlush = false
		rootFlushTask?.cancel()
		rootFlushTask = nil
		cancelPendingAction()
		let presentation = attachedPresentation
		attachedPresentation = nil
		presentation?.detach(self)
		evictHost()
		stack = nil
	}

	func unmountDrawer() {
		teardown()
		detachDrawer()
	}

	// MARK: CommentZoomDismissalHost

	func dismissThenPerform(_ action: @escaping @MainActor () -> Void) {
		if isMounted {
			pendingAction = action
		} else {
			pendingAction = nil
			action()
		}
	}

	func cancelPendingAction() { pendingAction = nil }

	// MARK: Content

	private func scheduleRootFlush() {
		guard !isBusy, needsRootFlush, rootFlushTask == nil else { return }
		rootFlushTask = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			self.rootFlushTask = nil
			self.flushRoot()
		}
	}

	private func flushRoot() {
		guard !isBusy, isShown || lastPresented == true, needsRootFlush, let host, let stack else { return }
		needsRootFlush = false
		host.apply(stack)
	}

	private func evictHost() {
		evictReplyHost()
	}

	private func mountHostIfNeeded(_ props: CommentDrawerConfiguration) -> Bool {
		guard host == nil, needsRootFlush, let stack else { return false }
		needsRootFlush = false
		// Keep the drawer surface opaque so underlying VideoDetail related videos can never
		// bleed through behind iOS 26's translucent Liquid Glass keyboard.
		let controller = mountReplyHost(
			stack,
			in: view,
			backgroundColor: .secondarySystemGroupedBackground,
			interfaceStyle: props.interfaceStyle
		)
		controller.view.layer.cornerRadius = 0
		controller.view.layer.cornerCurve = .continuous
		controller.view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
		controller.view.layer.masksToBounds = true
		let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
		pan.delegate = self
		controller.view.addGestureRecognizer(pan)
		return true
	}

	// MARK: Presentation

	private func present() {
		guard let props else { return }
		transitionToken &+= 1
		let token = transitionToken
		let reduces = props.reducesMotion
		evictHost()
		guard mountHostIfNeeded(props), let host else { return }
		isDragging = false
		scrimView.isHidden = false
		host.view.isHidden = false
		host.view.isUserInteractionEnabled = true
		host.view.transform = reduces ? .identity : CGAffineTransform(translationX: 0, y: hiddenOffset)
		host.view.alpha = reduces ? 0 : 1
		host.view.layer.cornerRadius = reduces ? 0 : Self.detachedTopCornerRadius
		scrimView.alpha = 0
		isShown = true
		isAnimating = true
		let start: @MainActor @Sendable () -> Void = { [weak self] in
			guard let self, transitionToken == token, lastPresented == true else { return }
			animate(
				reduces: reduces,
				transform: .identity,
				alpha: 1,
				cornerRadius: 0,
				scrimAlpha: Self.maxScrimAlpha,
				token: token
			) { [weak self] in
				self?.finishSettling()
			}
		}
		view.layoutIfNeeded()
		host.view.layoutIfNeeded()
		DispatchQueue.main.async { MainActor.assumeIsolated { start() } }
	}

	private func dismiss() {
		transitionToken &+= 1
		let token = transitionToken
		isDragging = false
		guard let host, isMounted, let props else {
			isShown = false
			isAnimating = false
			scrimView.alpha = 0
			scrimView.isHidden = true
			consumePendingAction()?()
			return
		}
		isShown = false
		isAnimating = true
		host.drawerWillClose()
		host.view.isUserInteractionEnabled = false
		animate(
			reduces: props.reducesMotion,
			transform: CGAffineTransform(translationX: 0, y: hiddenOffset),
			alpha: 0,
			cornerRadius: props.reducesMotion ? 0 : Self.detachedTopCornerRadius,
			scrimAlpha: 0,
			token: token
		) { [weak self] in
			guard let self, let host = self.host, lastPresented == false else { return }
			isAnimating = false
			needsRootFlush = false
			rootFlushTask?.cancel()
			rootFlushTask = nil
			scrimView.alpha = 0
			scrimView.isHidden = true
			host.view.isHidden = true
			host.view.alpha = 1
			host.view.layer.cornerRadius = 0
			host.view.transform = CGAffineTransform(translationX: 0, y: hiddenOffset)
			evictHost()
			props.onDismissed()
			consumePendingAction()?()
		}
	}

	private func animate(
		reduces: Bool,
		transform: CGAffineTransform,
		alpha: CGFloat,
		cornerRadius: CGFloat,
		scrimAlpha: CGFloat,
		token: UInt64,
		completion: @escaping @MainActor () -> Void
	) {
		guard let host else { return }
		animateDrawerTransition(
			reduces: reduces,
			bounce: 0.05,
			token: token,
			animations: {
				if reduces {
					host.view.alpha = alpha
				} else {
					host.view.transform = transform
					host.view.layer.cornerRadius = cornerRadius
				}
				self.scrimView.alpha = scrimAlpha
			},
			completion: completion
		)
	}

	private func finishSettling() {
		isAnimating = false
		if isShown { flushRoot() }
	}

	private func consumePendingAction() -> (@MainActor () -> Void)? {
		defer { pendingAction = nil }
		return pendingAction
	}

	// MARK: Interactive dismissal

	func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
		guard let props, let window = view.window else { return false }
		let velocity = pan.velocity(in: view)
		return props.allowsInteractiveDismissal
			&& !props.reducesMotion
			&& isShown
			&& velocity.y > abs(velocity.x)
			&& props.presentation.anchors.isDismissalOrigin(pan.location(in: window), in: window)
	}

	func gestureRecognizer(
		_ gestureRecognizer: UIGestureRecognizer,
		shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
	) -> Bool { true }

	@objc private func handlePan(_ pan: UIPanGestureRecognizer) {
		guard let host, let props else { return }
		switch pan.state {
		case .began:
			transitionToken &+= 1
			isAnimating = false
			isDragging = true
			rootFlushTask?.cancel()
			rootFlushTask = nil
			host.view.layer.removeAllAnimations()
			scrimView.layer.removeAllAnimations()
		case .changed:
			guard isDragging else { return }
			let dragY = max(0, pan.translation(in: view).y)
			host.view.transform = CGAffineTransform(translationX: 0, y: dragY)
			let detachProgress = min(1, dragY / 36)
			host.view.layer.cornerRadius = Self.detachedTopCornerRadius * detachProgress
			let dismissProgress = min(1, dragY / max(hiddenOffset * 0.6, 220))
			scrimView.alpha = Self.maxScrimAlpha * (1 - dismissProgress)
		case .ended, .cancelled, .failed:
			guard isDragging else { return }
			let dragY = max(0, pan.translation(in: view).y)
			let shouldDismiss = pan.state == .ended && props.allowsInteractiveDismissal
				&& (dragY > 90 || pan.velocity(in: view).y > 700)
			isDragging = false
			if shouldDismiss {
				props.presentation.isPresented = false
			} else {
				transitionToken &+= 1
				let token = transitionToken
				isAnimating = true
				animate(
					reduces: false,
					transform: .identity,
					alpha: 1,
					cornerRadius: 0,
					scrimAlpha: Self.maxScrimAlpha,
					token: token
				) { [weak self] in
					self?.finishSettling()
				}
			}
		default:
			break
		}
	}
}

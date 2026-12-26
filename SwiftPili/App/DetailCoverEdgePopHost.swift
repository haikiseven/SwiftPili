import SwiftUI
import UIKit

private extension AppSceneSession.DetailCover {
	var isCurrentPresentation: Bool {
		let input = request.input
		return presented.wrappedValue && cycle == session.detailPresentation.coverCycle
			&& request.generation == session.detailPresentation.generation
			&& session.acceptsShellUpdate(account: input.accountRevision)
			&& input == session.detailInput(account: input.accountRevision, sidebar: input.isEligible)
	}
}

final class DetailCoverAnchor: UIView, UIAdaptivePresentationControllerDelegate {
	// A page sheet can remain open indefinitely without a transition coordinator.
	// Follow its actual removal without taking over its presentation delegate.
	private final class DismissalProbe: UIView {
		var onRemoval: (() -> Void)?

		override func didMoveToWindow() {
			super.didMoveToWindow()
			if window == nil { onRemoval?() }
		}
	}

	private var desired: DetailCoverStack?
	private var environment = AppServiceEnvironment()
	private var animated = false
	private var active: DetailCoverNavigationController?
	private var origin: AppSceneSession.DetailCover?
	private var identity: DetailCoverStack.Identity?
	private var interactiveOrigin: AppSceneSession.DetailCover?
	private var moving = false
	private var scheduled = false
	private var retry: Task<Void, Never>?
	private var retryAttempts = 0
	private var dismissalProbe: DismissalProbe?
	var blocksRootInteraction: Bool { active != nil }
	var onPresentationStateChanged: (() -> Void)?

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			stopWaiting()
			return
		}
		schedule()
	}

	private func stopWaiting() {
		retry?.cancel()
		retry = nil
		retryAttempts = 0
		dismissalProbe?.onRemoval = nil
		dismissalProbe?.removeFromSuperview()
		dismissalProbe = nil
	}

	func update(_ stack: DetailCoverStack?, environment: AppServiceEnvironment, animated: Bool) {
		desired = stack
		self.environment = environment
		self.animated = animated
		if stack == nil { stopWaiting() }
		if stack == nil, active != nil, !moving, !scheduled {
			reconcile()
			return
		}
		schedule()
	}

	private func schedule() {
		guard !scheduled else { return }
		scheduled = true
		Task { @MainActor in
			scheduled = false
			reconcile()
		}
	}

	private func shell(in controller: UIViewController) -> ShellTabController? {
		if let tabs = controller as? ShellTabController { return tabs }
		for child in controller.children {
			if let tabs = shell(in: child) { return tabs }
		}
		return nil
	}

	private func scheduleRetry() {
		guard retry == nil else { return }
		let attempt = retryAttempts
		retryAttempts = min(attempt + 1, 4)
		let delayMs = 60 << attempt
		retry = Task { @MainActor [weak self] in
			try? await Task.sleep(for: .milliseconds(delayMs))
			guard !Task.isCancelled else { return }
			self?.retry = nil
			self?.schedule()
		}
	}

	private func activeTransitionCoordinator(from root: UIViewController) -> UIViewControllerTransitionCoordinator? {
		var cursor: UIViewController? = root
		var steps = 0
		while let current = cursor, steps < 16 {
			if let transition = current.transitionCoordinator {
				return transition
			}
			cursor = current.presentedViewController
			steps += 1
		}
		return nil
	}

	private func isTransitioningInChain(from root: UIViewController) -> Bool {
		var cursor: UIViewController? = root
		var steps = 0
		while let current = cursor, steps < 16 {
			if current.isBeingPresented || current.isBeingDismissed {
				return true
			}
			cursor = current.presentedViewController
			steps += 1
		}
		return false
	}

	private func reconcile() {
		guard !moving else { return }
		if let active {
			if let stack = desired, origin?.cycle == stack.cover.cycle,
			   identity == stack.identity, origin?.session === stack.cover.session {
				guard stack.cover.isCurrentPresentation else { return }
				origin = stack.cover
				active.bind(stack, environment: environment, animated: animated)
				return
			}
			// Dismiss from the presenter so any page-owned sheet leaves with the stack.
			guard let presenter = active.presentingViewController else { finish(active); return }
			if let transition = activeTransitionCoordinator(from: presenter),
			   transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
				   self?.schedule()
			   }) {
				return
			}
			if isTransitioningInChain(from: presenter) {
				scheduleRetry()
				return
			}
			stopWaiting()
			moving = true
			presenter.dismiss(animated: animated) { [weak self, weak active] in
				guard let self, let active else { return }
				self.finish(active)
			}
			if active.presentingViewController == nil {
				finish(active)
			} else if animated && active.transitionCoordinator == nil && !active.isBeingDismissed {
				// UIKit dropped the dismiss because another presentation/dismiss was mid-flight;
				// never leave `moving = true` and `blocksRootInteraction = true` wedged forever.
				moving = false
				scheduleRetry()
			}
			return
		}
		guard let stack = desired, stack.cover.isCurrentPresentation,
			  let root = window?.rootViewController, let route = stack.path.first?.route else { return }
		if let other = root.presentedViewController {
			var top = other
			while let next = top.presentedViewController { top = next }
			if top.transitionCoordinator?.animate(alongsideTransition: nil, completion: { [weak self] _ in
				self?.schedule()
			}) == true { return }
			if let surface = top.viewIfLoaded, surface.window != nil {
				guard dismissalProbe?.superview !== surface else { return }
				stopWaiting()
				let probe = DismissalProbe(frame: .zero)
				probe.isUserInteractionEnabled = false
				probe.accessibilityElementsHidden = true
				probe.onRemoval = { [weak self] in self?.schedule() }
				dismissalProbe = probe
				surface.addSubview(probe)
			} else if retry == nil, UIApplication.shared.applicationState == .active {
				// UIKit may have already removed the modal's view while its presenter
				// still reports it. Back off only for that short handoff.
				let attempt = retryAttempts
				retryAttempts = min(attempt + 1, 4)
				let delayMs = 100 << attempt
				retry = Task { @MainActor [weak self] in
					try? await Task.sleep(for: .milliseconds(delayMs))
					guard !Task.isCancelled else { return }
					self?.retry = nil
					self?.schedule()
				}
			}
			return
		}
		stopWaiting()
		let navigation = DetailCoverNavigationController()
		let usesZoom = DetailTransitionStyle.current.allowsZoom(stack.motion)
			&& shell(in: root)?.detailZoomSource(for: route) != nil
		// Always `.fullScreen`: `.overFullScreen` keeps the tab shell mounted, which breaks landscape rotation
		// in the fullscreen player and misaligns the status bar on entry.
		navigation.modalPresentationStyle = .fullScreen
		navigation.modalPresentationCapturesStatusBarAppearance = true
		navigation.bind(stack, environment: environment, animated: false)
		guard navigation.topViewController != nil else { navigation.detach(); return }
		if usesZoom, let tabs = shell(in: root) {
			navigation.preferredTransition = PlayerZoomTransition.make(for: navigation) { [weak tabs] in
				tabs?.detailZoomSource(for: route)
			}
		} else {
			navigation.transitioningDelegate = navigation
		}
		navigation.onInteractiveDismissFinished = { [weak self, weak navigation] in
			guard let self, let navigation else { return }
			self.finish(navigation)
		}
		active = navigation
		identity = stack.identity
		origin = stack.cover
		moving = true
		onPresentationStateChanged?()
		navigation.presentationController?.delegate = self
		root.present(navigation, animated: animated) { [weak self, weak navigation] in
			guard let self, let navigation, self.active === navigation else { return }
			self.moving = false
			self.schedule()
		}
		if navigation.presentingViewController == nil
			&& !navigation.isBeingPresented
			&& root.presentedViewController !== navigation {
			navigation.detach()
			active = nil
			identity = nil
			origin = nil
			moving = false
			onPresentationStateChanged?()
			scheduleRetry()
		}
	}

	func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
		guard let active, presentationController.presentedViewController === active,
			  let origin, origin.isCurrentPresentation, let root = origin.root else { return false }
		let edge = origin.edgePop(for: root)
		return !active.isModalInPresentation && edge.isAtRoot && !edge.isBlocked()
	}

	func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
		guard let active, presentationController.presentedViewController === active else { return }
		interactiveOrigin = origin
		active.transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in
			if context.isCancelled { self?.interactiveOrigin = nil }
		}
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard let active, presentationController.presentedViewController === active else { return }
		let request = interactiveOrigin ?? origin
		request?.presented.wrappedValue = false
		origin = request
		finish(active)
	}

	private func finish(_ navigation: DetailCoverNavigationController) {
		guard active === navigation else { return }
		navigation.detach()
		active = nil
		interactiveOrigin = nil
		moving = false
		onPresentationStateChanged?()
		origin?.dismissed()
		origin = nil
		schedule()
	}
}

final class DetailCoverNavigationController: UINavigationController, UINavigationControllerDelegate,
											 UIViewControllerTransitioningDelegate {
	private struct EntryBindKey: Equatable {
		let coverCycle: UInt64
		let occurrence: DetailRouteOccurrence
		let isTop: Bool
		let isSceneActive: Bool
		let scrollTick: Int
		let reducesMotion: Bool
		let covers: CoverPresentation
		let horizontalSizeClass: UserInterfaceSizeClass?
		let colorScheme: ColorScheme
		let dynamicTypeSize: DynamicTypeSize
		let reduceTransparency: Bool
		let liveFlagsID: ObjectIdentifier?
		let bangumiFlagsID: ObjectIdentifier?
	}

	private typealias Reconciler = RouteStackReconciler<DetailRouteOccurrence, EntryBindKey, AppSceneSession.DetailCover>

	private let reconciler = Reconciler()
	private var cover: AppSceneSession.DetailCover?
	private var lastOverlay: (mount: ShellOverlayMount, environment: AppServiceEnvironment)?
	private let edge = DetailCoverEdgePopHost.Coordinator()
	var onInteractiveDismissFinished: (@MainActor () -> Void)? {
		didSet { edge.onInteractiveDismissFinished = onInteractiveDismissFinished }
	}
	private var pendingMount: Task<Void, Never>?
	private let closeItem = DetailRootCloseItem()
	private let handoffBinder = RouteStackHandoffBinder()

	private let overlay = ShellOverlayController()
	private let gate = PresentationDismissGestureGate.ProbeView()
	private var hidesStatus = false
	private let dismissalBinder = ObservationBinder<Bool>()
	override var prefersStatusBarHidden: Bool { hidesStatus }
	override var childForStatusBarHidden: UIViewController? { hidesStatus ? nil : topViewController }

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if overlay.viewIfLoaded?.superview === view { view.bringSubviewToFront(overlay.view) }
	}

	override var childForStatusBarStyle: UIViewController? { topViewController }
	override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		addChild(overlay)
		overlay.view.frame = view.bounds
		overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(overlay.view)
		overlay.didMove(toParent: self)
		gate.isUserInteractionEnabled = false
		view.addSubview(gate)
		delegate = self
		NativeShellPopGesture.attach(to: self)
		reconciler.onPlayerTransitionStateChanged = { [weak self] in
			self?.rebindOverlay()
		}
	}

	private func rebindOverlay() {
		guard let lastOverlay else { return }
		var mount = lastOverlay.mount
		if reconciler.isTransitioningFromPlayerPage {
			mount = ShellOverlayMount(
				session: mount.session, links: mount.links, layout: mount.layout,
				activeDetailRoute: mount.activeDetailRoute, bangumiNotice: mount.bangumiNotice,
				bottomChrome: mount.bottomChrome, showsMini: mount.showsMini,
				covered: true, blocked: mount.blocked, motion: mount.motion
			)
		}
		mount.bind(overlay, environment: lastOverlay.environment)
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		mountEdge()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		updateVisiblePage()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		pendingMount?.cancel()
		handoffBinder.detach()
		edge.detach()
	}

	func bind(_ stack: DetailCoverStack, environment: AppServiceEnvironment, animated: Bool) {
		let cover = stack.cover
		let session = cover.session
		// Keep the outgoing pages intact while the outer cover is dismissing.
		guard let root = stack.path.first, cover.root == root, cover.isCurrentPresentation,
			  cover.request.input.navigation?.path == stack.path else { return }

		loadViewIfNeeded()
		if reconciler.deferIfNeeded(in: self, hasMountedControllers: !reconciler.entries.isEmpty, action: { [weak self] in
			self?.bind(stack, environment: environment, animated: animated)
		}) {
			return
		}

		let desired: [Reconciler.DesiredItem] = stack.path.enumerated().map { index, occurrence in
			let isTop = index == stack.path.count - 1
			let entryScrollTick = isTop ? stack.scrollTick : 0
			let entryKey = EntryBindKey(
				coverCycle: cover.cycle,
				occurrence: occurrence,
				isTop: isTop,
				isSceneActive: environment.isSceneActive,
				scrollTick: entryScrollTick,
				reducesMotion: stack.motion.reducesGeometry,
				covers: stack.covers,
				horizontalSizeClass: environment.horizontalSizeClass,
				colorScheme: environment.colorScheme,
				dynamicTypeSize: environment.dynamicTypeSize,
				reduceTransparency: environment.effectiveReduceTransparency,
				liveFlagsID: isTop ? stack.live.map(ObjectIdentifier.init) : nil,
				bangumiFlagsID: isTop ? stack.bangumi.map(ObjectIdentifier.init) : nil
			)
			return Reconciler.DesiredItem(
				key: occurrence,
				route: occurrence.route,
				bindKey: entryKey,
				resolveDestination: {
					NativeRouteDestination.stackPage(
						occurrence.route, parent: environment.contentLinkContext, position: occurrence.position
					)
				},
				makeInput: { destination, _, idx in
					var input = NativeRouteInput(
						destination: destination, coordinator: session.coordinator,
						environment: environment, motion: stack.motion, bottomInset: 0,
						scrollTick: idx == stack.path.count - 1 ? stack.scrollTick : 0, covers: stack.covers
					)
					if idx == stack.path.count - 1 {
						input.liveFlags = stack.live
						input.bangumiFlags = stack.bangumi
					}
					return input
				},
				attachNativeDismiss: { [weak self] input, controller, _ in
					input.nativeDismiss = { [weak self, weak controller] in
						guard let self, let controller, self.topViewController === controller,
							  self.reconciler.entries.last?.key == occurrence else { return }
						self.dismissPage(occurrence, from: cover)
					}
				}
			)
		}

		let result = reconciler.reconcile(
			in: self,
			prefixController: { nil },
			prefixChanged: false,
			desired: desired,
			motion: stack.motion,
			managesTabBar: false,
			shouldAnimate: { common, _, _ in
				animated && !stack.motion.reducesGeometry && common > 0 && self.view.window != nil
			},
			detachRetiredInReverse: true,
			beforeMutation: {
				self.hidesStatus = stack.hidesStatus
				self.dismissalBinder.start(derive: { [live = stack.live, bangumi = stack.bangumi, pushed = stack.path.count > 1] in
					pushed || live?.ownsTouch == true || bangumi?.ownsTouch == true
				}, apply: { [weak self] held, _ in
					self?.isModalInPresentation = held
				})
				self.gate.setHeld(stack.guardsContent, policy: .videoDetailBrowsing)
				self.lastOverlay = (stack.overlay, environment)
				self.rebindOverlay()
				self.cover = cover
			}
		)
		guard result != nil else { return }

		var gesture = cover.edgePop(for: root)
		let blocked = gesture.isBlocked
		gesture.isBlocked = { [weak self, live = stack.live, bangumi = stack.bangumi] in
			guard let self, self.viewControllers.count == 1, self.transitionCoordinator == nil,
				  self.topViewController?.isModalInPresentation != true else { return true }
			return blocked() || live?.ownsTouch == true || bangumi?.ownsTouch == true
		}
		edge.host = gesture
		mountEdge()
		updateVisiblePage()
	}

	private func dismissPage(_ occurrence: DetailRouteOccurrence, from origin: AppSceneSession.DetailCover) {
		let request = origin.request
		let session = origin.session
		guard transitionCoordinator == nil, cover?.cycle == origin.cycle,
			  let navigation = request.input.navigation, navigation.path.last == occurrence else { return }
		if occurrence != navigation.root {
			let pushed = Array(navigation.path.dropFirst().dropLast())
			session.returnDetail(.stack(navigation.root, pushed), request: request)
		} else if let close = origin.closeAction(for: occurrence) {
			close()
		} else if session.acceptsShellUpdate(account: request.input.accountRevision) {
			// Player and web controls request an animated exit. Only a completed
			// modal dismissal or root edge drag may suppress the exit animation.
			let current = session.detailInput(account: request.input.accountRevision, sidebar: request.input.isEligible)
			session.detailPresentation.pop(request, to: [], current: current, coordinator: session.coordinator)
		}
	}

	private func mountEdge() {
		pendingMount?.cancel()
		guard edge.host != nil, viewIfLoaded?.window != nil else { return }
		edge.attachIfNeeded(to: self)
		pendingMount = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self, viewIfLoaded?.window != nil else { return }
			edge.host?.onMounted?()
		}
	}

	private func updateVisiblePage() {
		guard let top = reconciler.entries.last, topViewController === top.controller, let cover else { return }
		reconciler.updateNavigationBar(
			in: self,
			showing: top.controller,
			animated: false,
			prefixController: nil,
			hidesRootBar: false,
			updatesStatusBar: true
		)
		closeItem.update(owner: top.controller, action: cover.closeAction(for: top.key))
		guard viewIfLoaded?.window != nil else {
			handoffBinder.detach()
			return
		}
		handoffBinder.bind(
			destination: top.destination,
			controller: top.controller,
			onDownloadZoomSource: { [weak self, weak controller = top.controller] id, state in
				Task { @MainActor [weak self, weak controller] in
					guard let self, let controller, self.topViewController === controller,
						  controller.viewIfLoaded?.window != nil, !self.reconciler.isReturning,
						  self.cover?.cycle == cover.cycle, cover.isCurrentPresentation else { return }
					state.completeZoom(id)
				}
			}
		)
	}

	func navigationController(_ navigationController: UINavigationController,
							  animationControllerFor operation: UINavigationController.Operation,
							  from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
		reconciler.animationController(in: navigationController, operation: operation, from: fromVC, to: toVC)
	}

	func navigationController(_ navigationController: UINavigationController,
							  interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning)
		-> (any UIViewControllerInteractiveTransitioning)? {
		reconciler.interactionController(for: animationController)
	}

	func navigationController(_ navigationController: UINavigationController, willShow controller: UIViewController,
							  animated: Bool) {
		reconciler.handleWillShow(
			controller,
			in: self,
			animated: animated,
			prefixController: nil,
			currentToken: cover,
			hidesRootBar: false,
			updatesStatusBar: true
		)
	}

	func navigationController(_ navigationController: UINavigationController, didShow controller: UIViewController,
							  animated: Bool) {
		reconciler.handleDidShow(
			controller,
			in: self,
			prefixController: nil,
			hidesRootBar: false,
			updatesStatusBar: true,
			detachRetiredInReverse: true,
			commitNativePop: { [weak self] origin, remainingCount in
				guard let self, let root = self.reconciler.entries.first?.key else { return false }
				let pushed = self.reconciler.entries.prefix(remainingCount).dropFirst().map(\.key)
				return origin.session.returnDetail(.stack(root, pushed), request: origin.request)
			},
			onSettled: { [weak self] in
				self?.updateVisiblePage()
			}
		)
	}

	func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
		guard dismissed === self, preferredTransition == nil else { return nil }
		let reduceMotion = AppMotionPreferences.current.reducesGeometry && edge.activeInteraction == nil
		return DetailCoverDismissAnimator(reduceMotion: reduceMotion)
	}

	func interactionControllerForDismissal(
		using animator: any UIViewControllerAnimatedTransitioning
	) -> (any UIViewControllerInteractiveTransitioning)? {
		guard animator is DetailCoverDismissAnimator else { return nil }
		return edge.activeInteraction
	}

	func detach() {
		pendingMount?.cancel()
		pendingMount = nil
		delegate = nil
		if transitioningDelegate === self { transitioningDelegate = nil }
		onInteractiveDismissFinished = nil
		NativeShellPopGesture.detach(from: self)
		edge.detach()
		edge.host = nil
		dismissalBinder.stop()
		gate.setHeld(false, policy: .videoDetailBrowsing)
		overlay.detach()
		overlay.willMove(toParent: nil)
		overlay.view.removeFromSuperview()
		overlay.removeFromParent()
		closeItem.detach()
		handoffBinder.detach()
		cover = nil
		lastOverlay = nil
		reconciler.onPlayerTransitionStateChanged = nil
		reconciler.detachAll(inReverse: true)
	}
}

@MainActor
private final class DetailCoverDismissAnimator: NSObject, UIViewControllerAnimatedTransitioning {
	private let reduceMotion: Bool

	init(reduceMotion: Bool) {
		self.reduceMotion = reduceMotion
	}

	func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
		reduceMotion ? 0.18 : 0.28
	}

	func animateTransition(using context: any UIViewControllerContextTransitioning) {
		guard let outgoing = context.view(forKey: .from),
			  let incoming = context.view(forKey: .to),
			  let destination = context.viewController(forKey: .to) else {
			context.completeTransition(false)
			return
		}
		let container = context.containerView
		let finalFrame = context.finalFrame(for: destination)
		let bounds = finalFrame.isEmpty ? container.bounds : finalFrame
		let isRTL = container.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let distance = isRTL ? -bounds.width : bounds.width
		let startCenter = outgoing.center
		let endCenter = CGPoint(x: bounds.midX, y: bounds.midY)

		let savedShadowColor = outgoing.layer.shadowColor
		let savedShadowOpacity = outgoing.layer.shadowOpacity
		let savedShadowRadius = outgoing.layer.shadowRadius
		let savedShadowOffset = outgoing.layer.shadowOffset
		let savedShadowPath = outgoing.layer.shadowPath

		UIView.performWithoutAnimation {
			incoming.isHidden = false
			incoming.alpha = 1
			incoming.transform = .identity
			incoming.frame = bounds
			container.insertSubview(incoming, belowSubview: outgoing)
			incoming.layoutIfNeeded()
			if !reduceMotion {
				incoming.center.x = endCenter.x - distance * 0.25
				outgoing.layer.shadowColor = UIColor.black.cgColor
				outgoing.layer.shadowOpacity = 0.22
				outgoing.layer.shadowRadius = 18
				outgoing.layer.shadowOffset = CGSize(width: isRTL ? 4 : -4, height: 0)
				outgoing.layer.shadowPath = UIBezierPath(rect: outgoing.bounds).cgPath
			}
		}

		let curve: UIView.AnimationOptions = context.isInteractive ? .curveLinear : .curveEaseOut
		UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: curve) {
			if self.reduceMotion {
				outgoing.alpha = 0
			} else {
				incoming.center = endCenter
				outgoing.center.x = startCenter.x + distance
			}
		} completion: { _ in
			outgoing.alpha = 1
			outgoing.layer.shadowColor = savedShadowColor
			outgoing.layer.shadowOpacity = savedShadowOpacity
			outgoing.layer.shadowRadius = savedShadowRadius
			outgoing.layer.shadowOffset = savedShadowOffset
			outgoing.layer.shadowPath = savedShadowPath
			let completed = !context.transitionWasCancelled
			if !completed {
				incoming.removeFromSuperview()
				outgoing.center = startCenter
			} else {
				incoming.center = endCenter
			}
			context.completeTransition(completed)
		}
	}
}

@MainActor
struct DetailCoverEdgePopHost {
	let isAtRoot: Bool
	var onMounted: (@MainActor () -> Void)?
	var isBlocked: @MainActor () -> Bool = { false }
	let onPop: @MainActor () -> Bool

	@MainActor
	final class Coordinator: NSObject, UIGestureRecognizerDelegate {
		private static let popTranslationThreshold: CGFloat = 56
		private static let popVelocityThreshold: CGFloat = 420

		var host: DetailCoverEdgePopHost? {
			didSet { updateRecognizerEnabledState() }
		}
		var onInteractiveDismissFinished: (@MainActor () -> Void)?
		private(set) var activeInteraction: UIPercentDrivenInteractiveTransition?

		private var isAtRoot: Bool { host?.isAtRoot == true }
		private func isBlocked() -> Bool { host?.isBlocked() ?? true }

		private let recognizer = UIScreenEdgePanGestureRecognizer()
		private let fullScreenRecognizer = UIPanGestureRecognizer()
		private weak var attachedView: UIView?
		private weak var coverController: UIViewController?
		private var activeGesture: UIPanGestureRecognizer?

		override init() {
			super.init()
			recognizer.edges = .left
			recognizer.delegate = self
			recognizer.addTarget(self, action: #selector(handlePan(_:)))
			fullScreenRecognizer.maximumNumberOfTouches = 1
			fullScreenRecognizer.delegate = self
			fullScreenRecognizer.addTarget(self, action: #selector(handlePan(_:)))
			updateRecognizerEnabledState()
		}

		private func updateRecognizerEnabledState() {
			recognizer.isEnabled = isAtRoot
			fullScreenRecognizer.isEnabled = isAtRoot
		}

		func attachIfNeeded(to navigation: UINavigationController) {
			// Move the modal surface, including the mini player and notice overlay.
			var controller: UIViewController = navigation
			while let parent = controller.parent { controller = parent }
			guard let targetView = controller.viewIfLoaded, targetView.window != nil else {
				detach()
				return
			}
			let isRTL = targetView.effectiveUserInterfaceLayoutDirection == .rightToLeft
			let leadingEdge: UIRectEdge = isRTL ? .right : .left
			if recognizer.edges != leadingEdge {
				recognizer.edges = leadingEdge
			}
			updateRecognizerEnabledState()
			if attachedView !== targetView {
				detach()
				targetView.addGestureRecognizer(recognizer)
				targetView.addGestureRecognizer(fullScreenRecognizer)
				attachedView = targetView
				coverController = controller
			}
		}

		func detach() {
			if let view = attachedView {
				view.removeGestureRecognizer(recognizer)
				view.removeGestureRecognizer(fullScreenRecognizer)
			}
			attachedView = nil
			coverController = nil
			activeGesture = nil
			activeInteraction = nil
		}

		@objc private func handlePan(_ sender: UIPanGestureRecognizer) {
			guard let targetView = sender.view else { return }
			let isRTL = targetView.effectiveUserInterfaceLayoutDirection == .rightToLeft
			let container = targetView.superview ?? targetView
			let rawTranslation = sender.translation(in: container).x
			let rawVelocity = sender.velocity(in: container).x
			let translation = isRTL ? -rawTranslation : rawTranslation
			let velocity = isRTL ? -rawVelocity : rawVelocity
			let width = max(targetView.bounds.width, 320)
			let progress = min(1, max(0, translation / width))

			switch sender.state {
			case .began:
				guard activeInteraction == nil, activeGesture == nil,
					  isAtRoot, !isBlocked(),
					  let cover = coverController,
					  cover.presentingViewController != nil,
					  cover.transitionCoordinator == nil else { return }
				let interaction = UIPercentDrivenInteractiveTransition()
				interaction.completionCurve = .easeOut
				activeInteraction = interaction
				activeGesture = sender
				let pop = host?.onPop
				let onFinished = onInteractiveDismissFinished
				cover.dismiss(animated: true) { [weak self, weak cover] in
					MainActor.assumeIsolated {
						guard let self else { return }
						self.activeInteraction = nil
						self.activeGesture = nil
						guard let cover, cover.presentingViewController == nil else { return }
						var transaction = Transaction()
						transaction.disablesAnimations = true
						_ = withTransaction(transaction) { pop?() }
						onFinished?()
					}
				}
				if cover.transitionCoordinator == nil {
					activeInteraction = nil
					activeGesture = nil
				}
			case .changed:
				guard activeGesture === sender, let interaction = activeInteraction else { return }
				interaction.update(progress)
			case .ended:
				guard activeGesture === sender, let interaction = activeInteraction else { return }
				let shouldPop = translation > max(Self.popTranslationThreshold, width * 0.22)
					|| velocity > Self.popVelocityThreshold
				if shouldPop {
					interaction.finish()
				} else {
					interaction.cancel()
				}
			case .cancelled, .failed:
				guard activeGesture === sender, let interaction = activeInteraction else { return }
				interaction.cancel()
			default:
				break
			}
		}

		func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
			guard isAtRoot, activeInteraction == nil, !isBlocked(),
				  coverController?.preferredTransition == nil,
				  coverController?.presentedViewController == nil,
				  coverController?.transitionCoordinator == nil else {
				return false
			}
			if gestureRecognizer === fullScreenRecognizer {
				guard FullScreenSwipeBackPolicy.isEnabled, let view = attachedView else { return false }
				return !FullScreenSwipeBackPolicy.blocksTouch(on: touch.view, inside: view)
			}
			return true
		}

		func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
			guard isAtRoot, activeInteraction == nil, !isBlocked(),
				  coverController?.preferredTransition == nil,
				  coverController?.presentedViewController == nil,
				  coverController?.transitionCoordinator == nil else {
				return false
			}
			if gestureRecognizer === recognizer, let edgePan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer {
				let velocity = edgePan.velocity(in: edgePan.view)
				let isRTL = edgePan.view?.effectiveUserInterfaceLayoutDirection == .rightToLeft
				let inwardVelocity = isRTL ? -velocity.x : velocity.x
				return inwardVelocity >= 0 && abs(velocity.x) >= abs(velocity.y) * 0.75
			}
			if gestureRecognizer === fullScreenRecognizer, let view = attachedView {
				let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
				return FullScreenSwipeBackPolicy.allowsStart(pan: fullScreenRecognizer, in: view, isRTL: isRTL)
			}
			return false
		}

		func gestureRecognizer(
			_ gestureRecognizer: UIGestureRecognizer,
			shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
		) -> Bool {
			gestureRecognizer === fullScreenRecognizer && otherGestureRecognizer === recognizer
		}

		func gestureRecognizer(
			_ gestureRecognizer: UIGestureRecognizer,
			shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
		) -> Bool {
			false
		}

		func gestureRecognizer(
			_ gestureRecognizer: UIGestureRecognizer,
			shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
		) -> Bool {
			guard isAtRoot, !isBlocked(),
				  coverController?.preferredTransition == nil,
				  coverController?.presentedViewController == nil,
				  otherGestureRecognizer !== gestureRecognizer else {
				return false
			}
			if gestureRecognizer === fullScreenRecognizer {
				guard FullScreenSwipeBackPolicy.isEnabled, otherGestureRecognizer !== recognizer else { return false }
				if let otherView = otherGestureRecognizer.view, let hostView = attachedView,
				   otherView !== hostView, otherView.isDescendant(of: hostView),
				   otherView is UIScrollView {
					return true
				}
				return false
			}
			return !(otherGestureRecognizer is UITapGestureRecognizer)
		}
	}
}

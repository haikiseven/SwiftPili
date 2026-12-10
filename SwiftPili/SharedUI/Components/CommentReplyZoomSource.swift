import Observation
import SwiftUI
import UIKit

struct CommentZoomEnvironment<Content: View>: View {
    let content: Content
    let values: EnvironmentValues

    var body: some View {
        content.environment(\.self, values)
    }
}

@MainActor
@Observable
final class CommentThreadNavigationSession {
    private(set) var isActive = true
    @ObservationIgnored private var exitHandler: (() -> Void)?

    // The editor can persist its caret here before focus is dismissed on a committed exit.
    func setExitHandler(_ handler: @escaping () -> Void) {
        guard isActive else { return }
        exitHandler = handler
    }

    func end() {
        guard isActive else { return }
        isActive = false
        let handler = exitHandler
        exitHandler = nil
        handler?()
    }
}

extension EnvironmentValues {
    @Entry var commentThreadNavigationSession: CommentThreadNavigationSession?
}

private typealias ReplyZoomContext = UIViewController.Transition.ZoomSourceViewProviderContext

struct CommentReplyZoomContainer<Root: View, Destination: View>: UIViewControllerRepresentable {
    @Environment(\.self) private var environment
    @AppMotion private var motion
    let presentation: CommentZoomPresentation
    let root: Root
    let destination: Destination
    var ownsKeyboardSafeArea = true
    var allowsEmbeddedInteractivePop = false
    var destinationID: CommentThreadTarget.Identity?
    let onDismissed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = CommentReplyNavigationController()
        controller.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        controller.setNavigationBarHidden(true, animated: false)
        controller.view.backgroundColor = .clear
        controller.view.clipsToBounds = true
        controller.allowsInteractivePop = ownsKeyboardSafeArea
        controller.delegate = context.coordinator
        context.coordinator.installEmbeddedPopGesture(on: controller.view)
        controller.onAppearance = { [weak coordinator = context.coordinator] in coordinator?.reconcile() }
        return controller
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let style: UIUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        if controller.overrideUserInterfaceStyle != style {
            controller.overrideUserInterfaceStyle = style
        }
        context.coordinator.update(
            navigation: controller, intent: presentation,
            configuration: CommentReplyZoomConfiguration(
                reducesMotion: motion.reducesGeometry,
                ownsKeyboardSafeArea: ownsKeyboardSafeArea,
                allowsEmbeddedInteractivePop: allowsEmbeddedInteractivePop,
                destinationID: destinationID,
                onDismissed: onDismissed
            ),
            root: CommentZoomEnvironment(content: root, values: environment),
            destination: CommentZoomEnvironment(content: destination, values: environment)
        )
    }

    static func dismantleUIViewController(_ controller: UINavigationController, coordinator: Coordinator) {
        (controller as? CommentReplyNavigationController)?.onAppearance = nil
        coordinator.retire()
    }

    @MainActor
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate,
        CommentZoomDismissalHost {
        private weak var navigation: UINavigationController?
        private weak var intent: CommentZoomPresentation?
        private var root: UIHostingController<CommentZoomEnvironment<Root>>?
        private var destination: UIHostingController<CommentZoomEnvironment<Destination>>?
        private var destinationContent: CommentZoomEnvironment<Destination>?
        private var destinationSession: CommentThreadNavigationSession?
        private var requestedDestinationID: CommentThreadTarget.Identity?
        private var hostedDestinationID: CommentThreadTarget.Identity?
        private var allowsEmbeddedInteractivePop = false
        private var embeddedPopInteraction: UIPercentDrivenInteractiveTransition?
        private var reducesMotion = false
        private var ownsKeyboardSafeArea = true
        private var onDismissed: (() -> Void)?
        private var isTransitioning = false
        private var transitionTarget: ObjectIdentifier?
        private var isProgrammaticPop = false
        private var hasCommittedPop = false
        private var isRetired = false
        private var pendingAction: (destination: ObjectIdentifier, perform: @MainActor () -> Void)?

        private var rootVisibility: CommentReplyRootVisibility?

        func update(
            navigation: UINavigationController, intent: CommentZoomPresentation,
            configuration: CommentReplyZoomConfiguration, root: CommentZoomEnvironment<Root>,
            destination: CommentZoomEnvironment<Destination>
        ) {
            self.navigation = navigation
            if self.intent !== intent {
                self.intent?.detach(self)
                cancelPendingAction()
                destinationSession?.end()
                self.intent = intent
                intent.attach(self)
            }
            self.reducesMotion = configuration.reducesMotion
            self.ownsKeyboardSafeArea = configuration.ownsKeyboardSafeArea
            self.allowsEmbeddedInteractivePop = configuration.allowsEmbeddedInteractivePop
            self.onDismissed = configuration.onDismissed
            requestedDestinationID = configuration.destinationID
            if !intent.isPresented { destinationSession?.end() }
            (navigation as? CommentReplyNavigationController)?.allowsInteractivePop = configuration.ownsKeyboardSafeArea
            destinationContent = destination
            let style: UIUserInterfaceStyle = root.values.colorScheme == .dark ? .dark : .light
            self.destination?.overrideUserInterfaceStyle = style
            navigation.view.backgroundColor = .clear
            self.destination?.view.backgroundColor = commentReplyDestinationSurface(
                ownsKeyboardSafeArea: self.ownsKeyboardSafeArea
            )
            self.root?.view.backgroundColor = .clear
            applyCommentKeyboardSafeAreaPolicy(self.ownsKeyboardSafeArea, to: self.destination)
            let rootID = self.root.map(ObjectIdentifier.init)
            let isPopping = isTransitioning && (isProgrammaticPop || transitionTarget == rootID)
            if let controller = self.destination, !isPopping, intent.isPresented {
                if requestedDestinationID != hostedDestinationID {
                    destinationSession?.end()
                    destinationSession = CommentThreadNavigationSession()
                    hostedDestinationID = requestedDestinationID
                }
                if let destinationSession {
                    controller.rootView = withNavigationSession(destination, session: destinationSession)
                }
            }
            if let controller = self.root {
                controller.overrideUserInterfaceStyle = style
                applyCommentKeyboardSafeAreaPolicy(self.ownsKeyboardSafeArea, to: controller)
                controller.rootView = root
            } else {
                let controller = UIHostingController(rootView: root)
                controller.overrideUserInterfaceStyle = style
                controller.view.backgroundColor = .clear
                applyCommentKeyboardSafeAreaPolicy(self.ownsKeyboardSafeArea, to: controller)
                self.root = controller
                navigation.setViewControllers([controller], animated: false)
            }
            reconcile()
        }

        func reconcile() {
            guard !isRetired, !isTransitioning, let navigation, let intent,
                  navigation.viewIfLoaded?.window != nil, let root else { return }
            let animated = !ownsKeyboardSafeArea || !reducesMotion
            if intent.isPresented {
                cancelPendingAction()
                guard destination == nil, navigation.topViewController === root,
                      let destinationContent else { return }
                let session = CommentThreadNavigationSession()
                let controller = makeDestination(
                    content: withNavigationSession(destinationContent, session: session), anchors: intent.anchors
                )
                destinationSession = session
                hostedDestinationID = requestedDestinationID
                destination = controller
                isProgrammaticPop = false
                isTransitioning = true
                navigation.pushViewController(
                    controller, animated: animated
                )
            } else if let destination, navigation.topViewController === destination {
                isProgrammaticPop = true
                isTransitioning = true
                commitPop()
                navigation.popToViewController(
                    root, animated: animated
                )
            }
        }

        func dismissThenPerform(_ action: @escaping @MainActor () -> Void) {
            guard !isRetired, let intent else { return }
            intent.isPresented = false
            destinationSession?.end()
            guard let destination else {
                action()
                return
            }
            pendingAction = (ObjectIdentifier(destination), action)
            reconcile()
        }

        func cancelPendingAction() { pendingAction = nil }

        private func withNavigationSession(
            _ content: CommentZoomEnvironment<Destination>, session: CommentThreadNavigationSession
        ) -> CommentZoomEnvironment<Destination> {
            var values = content.values
            values.commentThreadNavigationSession = session
            return CommentZoomEnvironment(content: content.content, values: values)
        }

        private func commitPop() {
            guard !hasCommittedPop else { return }
            hasCommittedPop = true
            if intent?.isPresented == true { intent?.isPresented = false }
            destinationSession?.end()
        }

        func installEmbeddedPopGesture(on view: UIView) {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleEmbeddedPop))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard allowsEmbeddedInteractivePop, !ownsKeyboardSafeArea, !isRetired, !isTransitioning,
                  intent?.isPresented == true, destinationSession?.isActive == true,
                  let navigation, navigation.transitionCoordinator == nil,
                  let destination, navigation.topViewController === destination,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            return isLeadingEdgeHorizontalSwipe(pan, in: view)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }

        @objc private func handleEmbeddedPop(_ pan: UIPanGestureRecognizer) {
            guard let navigation, let view = pan.view else { return }
            let direction: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            let distance = pan.translation(in: view).x * direction
            let progress = min(max(distance / max(view.bounds.width, 1), 0), 1)
            switch pan.state {
            case .began:
                let interaction = UIPercentDrivenInteractiveTransition()
                embeddedPopInteraction = interaction
                if navigation.popViewController(animated: true) == nil { embeddedPopInteraction = nil }
            case .changed:
                embeddedPopInteraction?.update(progress)
            case .ended, .cancelled, .failed:
                guard let interaction = embeddedPopInteraction else { return }
                let velocity = pan.velocity(in: view).x * direction
                let shouldFinish = progress >= 0.4 ? velocity > -500 : progress >= 0.08 && velocity >= 500
                if pan.state == .ended && shouldFinish {
                    commitPop()
                    interaction.finish()
                } else {
                    interaction.cancel()
                }
            default:
                break
            }
        }

        func navigationController(
            _ navigationController: UINavigationController,
            interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
        ) -> (any UIViewControllerInteractiveTransitioning)? {
            guard !isRetired, navigationController === navigation else { return nil }
            return embeddedPopInteraction
        }

        private func makeDestination(
            content: CommentZoomEnvironment<Destination>, anchors: CommentZoomAnchors
        ) -> UIHostingController<CommentZoomEnvironment<Destination>> {
            let controller = UIHostingController(rootView: content)
            controller.overrideUserInterfaceStyle = content.values.colorScheme == .dark ? .dark : .light
            controller.view.backgroundColor = commentReplyDestinationSurface(
                ownsKeyboardSafeArea: ownsKeyboardSafeArea
            )
            applyCommentKeyboardSafeAreaPolicy(ownsKeyboardSafeArea, to: controller)
            guard ownsKeyboardSafeArea else { return controller }
            let options = UIViewController.Transition.ZoomOptions()
            options.dimmingColor = .clear
            let origin = CommentZoomTouchOrigin(anchors: anchors)
            controller.view.addGestureRecognizer(origin)
            options.interactiveDismissShouldBegin = { [weak self, weak origin, weak controller] context in
                guard let self, !self.reducesMotion else { return false }
                if origin?.permitsDismissal == true, context.velocity.dy > abs(context.velocity.dx) {
                    return true
                }
                guard let view = controller?.viewIfLoaded, view.bounds.width > 0 else { return false }
                let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
                let edgeThreshold: CGFloat = 36
                let isLeadingEdge = isRTL
                    ? context.location.x >= view.bounds.width - edgeThreshold
                    : context.location.x <= edgeThreshold
                let isLeadingSwipe = isRTL
                    ? -context.velocity.dx > abs(context.velocity.dy)
                    : context.velocity.dx > abs(context.velocity.dy)
                return isLeadingEdge && isLeadingSwipe
            }
            if !reducesMotion, let sourceController = root, let source = anchors.transitionSource,
               source.isDescendant(of: sourceController.view) {
                let sourceRoot = sourceController
                let provider: (ReplyZoomContext) -> UIView? = { [weak anchors, weak sourceRoot] context in
                    guard let source = anchors?.transitionSource, let sourceRoot,
                          context.sourceViewController === sourceRoot,
                          source.isDescendant(of: sourceRoot.view) else { return nil }
                    return source
                }
                controller.preferredTransition = .zoom(options: options, sourceViewProvider: provider)
            }
            return controller
        }

        func navigationController(
            _ navigationController: UINavigationController,
            animationControllerFor operation: UINavigationController.Operation,
            from fromVC: UIViewController,
            to toVC: UIViewController
        ) -> (any UIViewControllerAnimatedTransitioning)? {
            guard !isRetired, navigationController === navigation,
                  !ownsKeyboardSafeArea,
                  operation == .push || operation == .pop,
                  fromVC.preferredTransition == nil,
                  toVC.preferredTransition == nil else {
                return nil
            }
            let interaction = embeddedPopInteraction
            return CommentReplySlideAnimator(isPush: operation == .push, reducesMotion: reducesMotion) { [weak self] completed in
                guard !completed, let self, let interaction, self.embeddedPopInteraction === interaction else { return }
                self.restoreCancelledPop()
            }
        }

        func navigationController(
            _ navigationController: UINavigationController,
            willShow viewController: UIViewController, animated: Bool
        ) {
            guard !isRetired, navigationController === navigation else { return }
            isTransitioning = true
            transitionTarget = ObjectIdentifier(viewController)
            if let root, viewController === root, let destination, !hasCommittedPop,
               let transition = navigationController.transitionCoordinator, transition.initiallyInteractive,
               transition.viewController(forKey: .from) === destination,
               transition.viewController(forKey: .to) === root {
                let session = destinationSession
                transition.notifyWhenInteractionChanges { [weak self] context in
                    guard let self, !self.isRetired, self.destinationSession === session,
                          !context.isCancelled else { return }
                    self.commitPop()
                }
                transition.animate(alongsideTransition: nil) { [weak self] context in
                    guard let self, !self.isRetired, self.destinationSession === session,
                          self.transitionTarget == ObjectIdentifier(root), context.isCancelled else { return }
                    self.restoreCancelledPop()
                }
            }
            coordinateRootVisibility(in: navigationController, showing: viewController, animated: animated)
        }

        private func restoreCancelledPop() {
            restoreRootVisibility()
            embeddedPopInteraction = nil
            transitionTarget = nil
            isProgrammaticPop = false
            isTransitioning = false
            // UIKit is still unwinding the cancelled transition in its completion callback.
            Task { @MainActor [weak self] in self?.reconcile() }
        }

        private func coordinateRootVisibility(
            in navigation: UINavigationController, showing controller: UIViewController, animated: Bool
        ) {
            guard let transition = navigation.transitionCoordinator else {
                restoreRootVisibility()
                return
            }
            let transitionID = ObjectIdentifier(transition)
            if rootVisibility?.transitionID == transitionID { return }
            restoreRootVisibility()
            guard ownsKeyboardSafeArea, animated, !reducesMotion, let root, let destination,
                  let fromController = transition.viewController(forKey: .from),
                  let toController = transition.viewController(forKey: .to), toController === controller,
                  (fromController === root && toController === destination)
                    || (fromController === destination && toController === root),
                  let view = root.viewIfLoaded else { return }
            let revealsRoot = toController === root
            if destination.preferredTransition != nil,
               view.mask == nil,
               let source = intent?.anchors.transitionSource,
               source.isDescendant(of: view) {
                installZoomRootMask(
                    in: transition, transitionID: transitionID, view: view, revealsRoot: revealsRoot
                )
                return
            }
        }

        private func installZoomRootMask(
            in transition: UIViewControllerTransitionCoordinator,
            transitionID: ObjectIdentifier,
            view: UIView,
            revealsRoot: Bool
        ) {
            let bounds = view.bounds
            guard bounds.origin.x.isFinite, bounds.origin.y.isFinite,
                  bounds.width.isFinite, bounds.height.isFinite,
                  !bounds.isEmpty else { return }
            let mask = UIView(frame: bounds)
            mask.backgroundColor = .white
            mask.alpha = 0
            let visibility = CommentReplyRootVisibility(
                transitionID: transitionID, view: view, mask: mask, originalMask: view.mask
            )
            rootVisibility = visibility
            let queued = transition.animateAlongsideTransition(in: mask, animation: { [weak self] _ in
                guard let self, self.rootVisibility?.id == visibility.id else { return }
                guard visibility.view.mask === visibility.originalMask else {
                    self.restoreRootVisibility(id: visibility.id)
                    return
                }
                UIView.performWithoutAnimation {
                    visibility.mask.alpha = 0
                    visibility.view.mask = visibility.mask
                }
                if revealsRoot { visibility.mask.alpha = 1 }
            }, completion: { [weak self] _ in
                self?.restoreRootVisibility(id: visibility.id)
            })
            if !queued { restoreRootVisibility(id: visibility.id) }
        }

        private func restoreRootVisibility(id: UUID? = nil) {
            root?.viewIfLoaded?.alpha = 1
            guard let visibility = rootVisibility,
                  id == nil || visibility.id == id else { return }
            rootVisibility = nil
            if visibility.view.mask === visibility.mask {
                UIView.performWithoutAnimation { visibility.view.mask = visibility.originalMask }
            }
        }

        func navigationController(
            _ navigationController: UINavigationController,
            didShow viewController: UIViewController, animated: Bool
        ) {
            guard !isRetired, navigationController === navigation, let intent else { return }
            if let destination, viewController === destination,
               let root, transitionTarget == ObjectIdentifier(root) {
                restoreCancelledPop()
                return
            }
            isTransitioning = false
            transitionTarget = nil
            embeddedPopInteraction = nil
            if let destination, viewController === destination {
                isProgrammaticPop = false
                reconcile()
                return
            }
            guard viewController === root, let destination,
                  !navigationController.viewControllers.contains(where: { $0 === destination }) else { return }
            // Some system transitions only report completion through didShow.
            commitPop()
            let reopen = intent.isPresented
            let action = !reopen && pendingAction?.destination == ObjectIdentifier(destination)
                ? pendingAction?.perform : nil
            cancelPendingAction()
            self.destination = nil
            destinationSession = nil
            hostedDestinationID = nil
            hasCommittedPop = false
            isProgrammaticPop = false
            if reopen {
                reconcile()
            } else {
                intent.isPresented = false
                onDismissed?()
                action?()
            }
        }

        func retire() {
            restoreRootVisibility()
            isRetired = true
            destinationSession?.end()
            destinationSession = nil
            embeddedPopInteraction?.cancel()
            embeddedPopInteraction = nil
            cancelPendingAction()
            intent?.detach(self)
            intent = nil
            navigation?.delegate = nil
            onDismissed = nil
            destinationContent = nil
            destination = nil
            root = nil
            navigation = nil
        }
    }
}

private struct CommentReplyRootVisibility {
    let id = UUID()
    let transitionID: ObjectIdentifier
    let view: UIView
    let mask: UIView
    let originalMask: UIView?
}

struct CommentReplyZoomConfiguration {
    let reducesMotion: Bool
    let ownsKeyboardSafeArea: Bool
    let allowsEmbeddedInteractivePop: Bool
    let destinationID: CommentThreadTarget.Identity?
    let onDismissed: () -> Void
}

@MainActor
private final class CommentReplyNavigationController: UINavigationController, UIGestureRecognizerDelegate {
    var onAppearance: (() -> Void)?
    var allowsInteractivePop = false

    override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.isEnabled = true
        interactivePopGestureRecognizer?.delegate = self
        if #available(iOS 26.0, *), let contentPop = interactiveContentPopGestureRecognizer {
            contentPop.isEnabled = true
            contentPop.delegate = self
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onAppearance?()
    }

    private var canBeginInteractivePop: Bool {
        allowsInteractivePop
            && viewControllers.count > 1
            && transitionCoordinator == nil
            && topViewController?.preferredTransition == nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === interactivePopGestureRecognizer {
            return canBeginInteractivePop
        }
        if #available(iOS 26.0, *), gestureRecognizer === interactiveContentPopGestureRecognizer {
            guard canBeginInteractivePop, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            return isLeadingEdgeHorizontalSwipe(pan, in: pan.view ?? view)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === interactivePopGestureRecognizer {
            if #available(iOS 26.0, *), otherGestureRecognizer === interactiveContentPopGestureRecognizer {
                return true
            }
            return otherGestureRecognizer.view is UIScrollView
        }
        if #available(iOS 26.0, *), gestureRecognizer === interactiveContentPopGestureRecognizer {
            return otherGestureRecognizer.view is UIScrollView
        }
        return false
    }

}

@MainActor
private func isLeadingEdgeHorizontalSwipe(_ pan: UIPanGestureRecognizer, in view: UIView) -> Bool {
    guard view.bounds.width > 0 else { return false }
    let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    let translation = pan.translation(in: view)
    let velocity = pan.velocity(in: view)
    let startX = pan.location(in: view).x - translation.x
    let edgeThreshold: CGFloat = 40
    let isLeadingEdge = isRTL
        ? startX >= view.bounds.width - edgeThreshold
        : startX <= edgeThreshold
    let isLeadingDirection = isRTL
        ? velocity.x < -abs(velocity.y)
        : velocity.x > abs(velocity.y)
    return isLeadingEdge && isLeadingDirection
}

private func commentReplyDestinationSurface(ownsKeyboardSafeArea: Bool) -> UIColor {
    ownsKeyboardSafeArea ? .secondarySystemGroupedBackground : .clear
}

@MainActor
private func applyCommentKeyboardSafeAreaPolicy<T: View>(
    _ ownsKeyboard: Bool,
    to controller: UIHostingController<T>?
) {
    guard let controller else { return }
    // The comment composer is mounted directly on UIKit's `keyboardLayoutGuide`, so underlying
    // comment lists and thread controllers must never resize/reload on keyboard or emote swaps.
    controller.safeAreaRegions.remove(.keyboard)
}

@MainActor
private final class CommentReplySlideAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPush: Bool
    private let reducesMotion: Bool
    private let onCompletion: (Bool) -> Void

    init(isPush: Bool, reducesMotion: Bool, onCompletion: @escaping (Bool) -> Void) {
        self.isPush = isPush
        self.reducesMotion = reducesMotion
        self.onCompletion = onCompletion
        super.init()
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        reducesMotion ? 0.18 : 0.28
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        guard let fromVC = transitionContext.viewController(forKey: .from),
              let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from) ?? fromVC.view,
              let toView = transitionContext.view(forKey: .to) ?? toVC.view else {
            transitionContext.completeTransition(false)
            onCompletion(false)
            return
        }

        let container = transitionContext.containerView
        container.clipsToBounds = true
        container.backgroundColor = .clear

        let finalFrame = transitionContext.finalFrame(for: toVC)
        let targetFrame = finalFrame.isEmpty ? container.bounds : finalFrame
        toView.frame = targetFrame
        if toView.superview !== container {
            container.addSubview(toView)
        }

        let width = targetFrame.width > 0 ? targetFrame.width : container.bounds.width
        let slide = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -width : width
        UIView.performWithoutAnimation {
            toView.layoutIfNeeded()
            fromView.transform = .identity
            fromView.alpha = 1
            if reducesMotion {
                toView.transform = .identity
            } else {
                toView.transform = CGAffineTransform(translationX: isPush ? slide : -slide, y: 0)
            }
            toView.alpha = 0
        }

        let duration = transitionDuration(using: transitionContext)
        let fromEndX = isPush ? -slide : slide
        let curve: UIView.AnimationOptions = transitionContext.isInteractive ? .curveLinear : .curveEaseOut
        UIView.animate(withDuration: duration, delay: 0, options: curve) {
            if !self.reducesMotion {
                fromView.transform = CGAffineTransform(translationX: fromEndX, y: 0)
            }
            fromView.alpha = 0
            toView.transform = .identity
            toView.alpha = 1
        } completion: { _ in
            let completed = !transitionContext.transitionWasCancelled
            fromView.transform = .identity
            fromView.alpha = 1
            toView.transform = .identity
            toView.alpha = 1
            if !completed {
                toView.removeFromSuperview()
            }
            transitionContext.completeTransition(completed)
            self.onCompletion(completed)
        }
    }
}

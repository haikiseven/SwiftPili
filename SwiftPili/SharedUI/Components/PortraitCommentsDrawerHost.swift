import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class PortraitCommentsDrawerController {
    private(set) var isPresented: Bool = false
    private(set) var isExpanded: Bool = false
    @ObservationIgnored var allowsInteractiveDismissal: Bool = true
    @ObservationIgnored fileprivate weak var host: PortraitCommentsDrawerViewController?

    func setExpanded(_ expanded: Bool, animated: Bool = true) {
        isExpanded = expanded
        host?.setExpanded(expanded, animated: animated)
    }

    fileprivate func syncExpandedFromHost(_ expanded: Bool) {
        if isExpanded != expanded {
            isExpanded = expanded
        }
    }

    fileprivate func syncPresentedFromHost(_ presented: Bool) {
        if isPresented != presented {
            isPresented = presented
        }
    }

    func dismiss() {
        host?.requestDismiss()
    }
}

private struct PortraitCommentsDrawerKey: EnvironmentKey {
    static let defaultValue: PortraitCommentsDrawerController? = nil
}

extension EnvironmentValues {
    var portraitCommentsDrawer: PortraitCommentsDrawerController? {
        get { self[PortraitCommentsDrawerKey.self] }
        set { self[PortraitCommentsDrawerKey.self] = newValue }
    }
}

/// Pure UIKit persistent bottom drawer for Portrait Immersive / Portrait Fullscreen comments.
/// Avoids SwiftUI `.sheet` modal cold-start teardown/recreation overhead, locks keyboard safe area
/// on its `UIHostingController`, and runs open/close/drag animations purely on GPU transforms at 120fps.
struct PortraitCommentsDrawerOverlay: View {
    @Binding var isPresented: Bool
    let contentKey: Int
    let contentBuilder: @MainActor () -> AnyView
    var onDismissed: @MainActor () -> Void = {}

    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawerController = PortraitCommentsDrawerController()

    private var resolvedInterfaceStyle: UIUserInterfaceStyle {
        let mode = AppearanceMode(rawValue: appearanceRaw) ?? .system
        switch mode {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }

    var body: some View {
        PortraitCommentsDrawerPresenter(
            isPresented: isPresented,
            contentKey: contentKey,
            interfaceStyle: resolvedInterfaceStyle,
            reducesMotion: reduceMotion,
            drawerController: drawerController,
            contentBuilder: {
                let controller = drawerController
                return AnyView(
                    contentBuilder()
                        .environment(\.portraitCommentsDrawer, controller)
                )
            },
            onRequestBindingDismiss: {
                if isPresented {
                    isPresented = false
                }
            },
            onDismissed: onDismissed
        )
        .ignoresSafeArea(.all, edges: .all)
    }
}

private struct PortraitCommentsDrawerPresenter: UIViewControllerRepresentable {
    let isPresented: Bool
    let contentKey: Int
    let interfaceStyle: UIUserInterfaceStyle
    let reducesMotion: Bool
    let drawerController: PortraitCommentsDrawerController
    let contentBuilder: @MainActor () -> AnyView
    let onRequestBindingDismiss: @MainActor () -> Void
    let onDismissed: @MainActor () -> Void

    func makeUIViewController(context: Context) -> PortraitCommentsDrawerViewController {
        PortraitCommentsDrawerViewController()
    }

    func updateUIViewController(_ controller: PortraitCommentsDrawerViewController, context: Context) {
        controller.update(self)
    }

    static func dismantleUIViewController(
        _ controller: PortraitCommentsDrawerViewController,
        coordinator: ()
    ) {
        controller.teardown()
    }
}

private final class PortraitDrawerPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

@MainActor
fileprivate final class PortraitCommentsDrawerViewController: UIViewController, UIGestureRecognizerDelegate {
    private static let compactHeightFraction: CGFloat = 0.70
    private static let expandedHeightFraction: CGFloat = 0.92
    private static let cornerRadius: CGFloat = 24
    private static let maxScrimAlpha: CGFloat = 0.36
    private static let headerDragZoneHeight: CGFloat = 68

    private var props: PortraitCommentsDrawerPresenter?
    private var host: UIHostingController<AnyView>?
    private var mountedContentKey: Int?

    private let scrimView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        view.alpha = 0
        view.isHidden = true
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "Close comments")
        view.accessibilityTraits = .button
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let drawerContainer: UIView = {
        let view = UIView()
        view.backgroundColor = .systemBackground
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.clipsToBounds = true
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let grabberView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.55)
        view.layer.cornerRadius = 2.5
        view.layer.cornerCurve = .continuous
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private var drawerTopConstraint: NSLayoutConstraint!
    private var drawerWidthConstraint: NSLayoutConstraint!

    private var lastPresented: Bool = false
    private var isShown = false
    private var isExpanded = false
    private var isAnimating = false
    private var isDragging = false
    private var dragStartedInHeader = false
    private weak var trackedScrollView: UIScrollView?
    private var transitionToken: UInt64 = 0
    private var lastLayoutSize: CGSize = .zero

    private var hiddenOffset: CGFloat {
        max(drawerContainer.bounds.height, view.bounds.height * 0.75, 480)
    }

    private func topInset(expanded: Bool) -> CGFloat {
        let h = max(view.bounds.height, WindowMetricsFallback.currentBounds.height)
        let safeTop = max(view.safeAreaInsets.top, AppWindowMetrics.safeAreaInsets.top)
        if expanded {
            return max(safeTop + 8, floor(h * (1 - Self.expandedHeightFraction)))
        }
        return floor(h * (1 - Self.compactHeightFraction))
    }

    private func targetDrawerWidth(for containerWidth: CGFloat) -> CGFloat {
        let isPadRegular = DeviceCapability.supportsPadFormSheetPresentation
            && containerWidth >= 700
        if isPadRegular {
            return min(containerWidth - 48, 520)
        }
        return containerWidth
    }

    override func loadView() {
        view = PortraitDrawerPassthroughView()
        view.backgroundColor = .clear

        view.addSubview(scrimView)
        view.addSubview(drawerContainer)
        drawerContainer.addSubview(grabberView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
        scrimView.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        drawerContainer.addGestureRecognizer(pan)

        drawerTopConstraint = drawerContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 240)
        drawerWidthConstraint = drawerContainer.widthAnchor.constraint(equalToConstant: max(320, WindowMetricsFallback.currentBounds.width))

        NSLayoutConstraint.activate([
            scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrimView.topAnchor.constraint(equalTo: view.topAnchor),
            scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            drawerTopConstraint,
            drawerContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            drawerContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            drawerWidthConstraint,

            grabberView.topAnchor.constraint(equalTo: drawerContainer.topAnchor, constant: 8),
            grabberView.centerXAnchor.constraint(equalTo: drawerContainer.centerXAnchor),
            grabberView.widthAnchor.constraint(equalToConstant: 36),
            grabberView.heightAnchor.constraint(equalToConstant: 5),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 1, size.height > 1 else { return }

        if size != lastLayoutSize {
            lastLayoutSize = size
            drawerWidthConstraint.constant = targetDrawerWidth(for: size.width)
            drawerTopConstraint.constant = topInset(expanded: isExpanded)
        }

        if !isShown, !isAnimating, !isDragging, props?.reducesMotion == false {
            drawerContainer.transform = CGAffineTransform(translationX: 0, y: hiddenOffset)
        }
    }

    func update(_ new: PortraitCommentsDrawerPresenter) {
        props = new
        new.drawerController.host = self
        applyInterfaceStyle(new.interfaceStyle)

        // If the underlying video changed (e.g. vertical swipe or episode switch),
        // evict the stale hosted view so the new video gets a fresh comment drawer.
        var evictedForContentChange = false
        if let mountedKey = mountedContentKey, mountedKey != new.contentKey {
            evictHost()
            evictedForContentChange = true
        }

        let wasPresented = lastPresented
        lastPresented = new.isPresented

        if new.isPresented && !wasPresented {
            present()
        } else if !new.isPresented && wasPresented {
            dismissDrawer(notifyBinding: false)
        } else if new.isPresented {
            if evictedForContentChange || host == nil {
                mountHostIfNeeded(new)
                view.layoutIfNeeded()
            } else if isShown, !isAnimating, !isDragging, let host {
                host.rootView = new.contentBuilder()
            }
        }
    }

    func teardown() {
        transitionToken &+= 1
        props?.drawerController.host = nil
        evictHost()
    }

    func requestDismiss() {
        dismissDrawer(notifyBinding: true)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard isShown else {
            isExpanded = expanded
            props?.drawerController.syncExpandedFromHost(expanded)
            return
        }
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        props?.drawerController.syncExpandedFromHost(expanded)

        let targetTop = topInset(expanded: expanded)
        drawerTopConstraint.constant = targetTop
        let reduces = props?.reducesMotion ?? UIAccessibility.isReduceMotionEnabled
        if animated && !reduces {
            UIView.animate(
                springDuration: 0.32,
                bounce: 0.04,
                initialSpringVelocity: 0,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.drawerContainer.transform = .identity
                self.view.layoutIfNeeded()
            }
        } else {
            drawerContainer.transform = .identity
            view.layoutIfNeeded()
        }
    }

    // MARK: - Host Lifecycle

    private func applyInterfaceStyle(_ style: UIUserInterfaceStyle) {
        if drawerContainer.overrideUserInterfaceStyle != style {
            drawerContainer.overrideUserInterfaceStyle = style
        }
        if let host, host.overrideUserInterfaceStyle != style {
            host.overrideUserInterfaceStyle = style
        }
    }

    @discardableResult
    private func mountHostIfNeeded(_ props: PortraitCommentsDrawerPresenter) -> Bool {
        guard host == nil else { return false }
        let controller = UIHostingController(rootView: props.contentBuilder())
        controller.safeAreaRegions.remove(.keyboard)
        controller.view.backgroundColor = .systemBackground
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        controller.overrideUserInterfaceStyle = props.interfaceStyle

        addChild(controller)
        drawerContainer.insertSubview(controller.view, belowSubview: grabberView)
        NSLayoutConstraint.activate([
            controller.view.leadingAnchor.constraint(equalTo: drawerContainer.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: drawerContainer.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: drawerContainer.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: drawerContainer.bottomAnchor),
        ])
        controller.didMove(toParent: self)
        host = controller
        mountedContentKey = props.contentKey
        applyInterfaceStyle(props.interfaceStyle)
        return true
    }

    private func evictHost() {
        guard let host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
        mountedContentKey = nil
    }

    // MARK: - Presentation & Dismissal

    private func present() {
        guard let props else { return }
        transitionToken &+= 1
        let token = transitionToken
        let reduces = props.reducesMotion

        isExpanded = false
        props.drawerController.syncExpandedFromHost(false)
        props.drawerController.syncPresentedFromHost(true)
        drawerWidthConstraint.constant = targetDrawerWidth(for: max(view.bounds.width, WindowMetricsFallback.currentBounds.width))
        drawerTopConstraint.constant = topInset(expanded: false)

        let mountedNow = mountHostIfNeeded(props)
        if !mountedNow, let host {
            host.rootView = props.contentBuilder()
        }

        isDragging = false
        isShown = true
        isAnimating = true
        scrimView.isHidden = false
        scrimView.isUserInteractionEnabled = true
        drawerContainer.isHidden = false
        drawerContainer.isUserInteractionEnabled = true

        if mountedNow {
            drawerContainer.transform = reduces ? .identity : CGAffineTransform(translationX: 0, y: hiddenOffset)
            drawerContainer.alpha = reduces ? 0 : 1
            scrimView.alpha = 0
            view.layoutIfNeeded()
        } else {
            drawerContainer.transform = reduces ? .identity : CGAffineTransform(translationX: 0, y: hiddenOffset)
            drawerContainer.alpha = reduces ? 0 : 1
            scrimView.alpha = 0
        }

        let startAnimation: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.transitionToken == token, self.isShown else { return }
            self.animateDrawer(
                reduces: reduces,
                transform: .identity,
                alpha: 1,
                scrimAlpha: Self.maxScrimAlpha,
                initialVelocity: 0,
                token: token
            ) { [weak self] in
                guard let self else { return }
                self.isAnimating = false
            }
        }

        if mountedNow {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { startAnimation() }
            }
        } else {
            startAnimation()
        }
    }

    private func dismissDrawer(notifyBinding: Bool, initialVelocity: CGFloat = 0) {
        guard isShown || !drawerContainer.isHidden else {
            if notifyBinding { props?.onRequestBindingDismiss() }
            return
        }
        AppWindowMetrics.endEditingAllWindows()
        transitionToken &+= 1
        let token = transitionToken
        let reduces = props?.reducesMotion ?? UIAccessibility.isReduceMotionEnabled

        isDragging = false
        isShown = false
        isAnimating = true
        props?.drawerController.syncPresentedFromHost(false)
        scrimView.isUserInteractionEnabled = false
        drawerContainer.isUserInteractionEnabled = false

        if notifyBinding {
            lastPresented = false
            props?.onRequestBindingDismiss()
        }

        let offscreenY = hiddenOffset
        animateDrawer(
            reduces: reduces,
            transform: CGAffineTransform(translationX: 0, y: offscreenY),
            alpha: 0,
            scrimAlpha: 0,
            initialVelocity: initialVelocity,
            token: token
        ) { [weak self] in
            guard let self, !self.isShown else { return }
            self.isAnimating = false
            self.isExpanded = false
            self.props?.drawerController.syncExpandedFromHost(false)
            self.scrimView.isHidden = true
            self.scrimView.alpha = 0
            self.drawerContainer.isHidden = true
            self.drawerContainer.alpha = 1
            self.drawerContainer.transform = CGAffineTransform(translationX: 0, y: self.hiddenOffset)
            self.drawerTopConstraint.constant = self.topInset(expanded: false)
            self.props?.onDismissed()
        }
    }

    private func animateDrawer(
        reduces: Bool,
        transform: CGAffineTransform,
        alpha: CGFloat,
        scrimAlpha: CGFloat,
        initialVelocity: CGFloat,
        token: UInt64,
        completion: @escaping @MainActor () -> Void
    ) {
        let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]
        let animations = {
            if reduces {
                self.drawerContainer.alpha = alpha
            } else {
                self.drawerContainer.transform = transform
            }
            self.scrimView.alpha = scrimAlpha
        }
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
                bounce: 0.04,
                initialSpringVelocity: initialVelocity,
                delay: 0,
                options: options,
                animations: animations,
                completion: done
            )
        }
    }

    // MARK: - Gestures

    @objc private func handleScrimTap() {
        dismissDrawer(notifyBinding: true)
    }

    private func findScrollView(under point: CGPoint, in root: UIView) -> UIScrollView? {
        guard let hit = root.hitTest(point, with: nil) else { return nil }
        var current: UIView? = hit
        while let view = current, view !== drawerContainer {
            if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled {
                return scrollView
            }
            current = view.superview
        }
        return nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              isShown,
              props?.reducesMotion == false else { return false }

        let velocity = pan.velocity(in: drawerContainer)
        guard abs(velocity.y) > abs(velocity.x) else { return false }

        let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
        let location = pan.location(in: drawerContainer)
        let inHeader = location.y <= Self.headerDragZoneHeight
        if inHeader {
            dragStartedInHeader = true
            trackedScrollView = nil
            // Allow dragging down only when interactive dismissal is allowed or collapsing from expanded detent,
            // and allow dragging up when in compact detent.
            if velocity.y > 0 {
                return allowsDismiss || isExpanded
            }
            return !isExpanded
        }

        // Outside header: only drag downward when the inner scroll view is at top.
        guard velocity.y > 0, allowsDismiss else { return false }

        let scrollView = findScrollView(under: location, in: drawerContainer)
        if let scrollView {
            let atTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1.5
            guard atTop else { return false }
            dragStartedInHeader = false
            trackedScrollView = scrollView
            return true
        }
        dragStartedInHeader = false
        trackedScrollView = nil
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        if other.view is UIScrollView {
            return true
        }
        return false
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            transitionToken &+= 1
            isAnimating = false
            isDragging = true
            drawerContainer.layer.removeAllAnimations()
            scrimView.layer.removeAllAnimations()
            if let sv = trackedScrollView {
                sv.panGestureRecognizer.isEnabled = false
                sv.panGestureRecognizer.isEnabled = true
            }

        case .changed:
            guard isDragging else { return }
            let rawY = pan.translation(in: view).y
            let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
            if rawY >= 0 {
                drawerContainer.transform = CGAffineTransform(translationX: 0, y: rawY)
                if allowsDismiss {
                    let progress = min(1, rawY / max(hiddenOffset * 0.65, 220))
                    scrimView.alpha = Self.maxScrimAlpha * (1 - progress)
                } else {
                    scrimView.alpha = Self.maxScrimAlpha
                }
            } else if !isExpanded && dragStartedInHeader {
                // Smooth rubber-band upward preview before snapping to expanded detent.
                let maxLift = max(0, topInset(expanded: false) - topInset(expanded: true))
                let lift = min(maxLift, -rawY * 0.65)
                drawerContainer.transform = CGAffineTransform(translationX: 0, y: -lift)
                scrimView.alpha = Self.maxScrimAlpha
            } else {
                let dampened = -pow(-rawY, 0.72)
                drawerContainer.transform = CGAffineTransform(translationX: 0, y: dampened)
            }

        case .ended, .cancelled, .failed:
            guard isDragging else { return }
            let rawY = pan.translation(in: view).y
            let velocityY = pan.velocity(in: view).y
            let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
            isDragging = false
            trackedScrollView = nil

            if pan.state == .ended {
                // Dragged upward in compact -> expand to large detent.
                if !isExpanded && dragStartedInHeader && (rawY < -52 || velocityY < -520) {
                    setExpanded(true, animated: true)
                    return
                }

                // Dragged downward from expanded detent:
                // Fast flick or deep drag dismisses outright when allowed; moderate drag (or disallowed dismissal) snaps back to compact.
                if isExpanded && (rawY > 60 || velocityY > 520) {
                    if allowsDismiss && (rawY > 220 || velocityY > 1150) {
                        dismissDrawer(notifyBinding: true, initialVelocity: min(4, max(0, velocityY / 500)))
                    } else {
                        setExpanded(false, animated: true)
                    }
                    return
                }

                // Dragged downward from compact detent -> dismiss if past threshold and allowed.
                if !isExpanded && allowsDismiss && (rawY > 88 || velocityY > 620) {
                    dismissDrawer(notifyBinding: true, initialVelocity: min(4, max(0, velocityY / 500)))
                    return
                }
            }

            // Snap back to resting detent.
            transitionToken &+= 1
            let token = transitionToken
            isAnimating = true
            animateDrawer(
                reduces: false,
                transform: .identity,
                alpha: 1,
                scrimAlpha: Self.maxScrimAlpha,
                initialVelocity: 0,
                token: token
            ) { [weak self] in
                self?.isAnimating = false
            }

        default:
            break
        }
    }
}

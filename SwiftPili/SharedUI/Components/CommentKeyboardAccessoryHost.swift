import SwiftUI
import UIKit

/// Pure animation & geometry helpers for the keyboard-locked comment composer host.
enum CommentKeyboardAccessoryPolicy {
    static let horizontalMargin: CGFloat = AppSpacing.l
    static let keyboardBottomGap: CGFloat = 8
    static let fallbackAnimationDuration: TimeInterval = 0.25
    static let hardwareKeyboardRevealDelayNs: UInt64 = 90_000_000

    static func offscreenTranslationY(composerHeight: CGFloat) -> CGFloat {
        max(composerHeight, 120) + 24
    }

    static func animationOptions(fromCurveRawValue rawValue: Int?) -> UIView.AnimationOptions {
        let curve = rawValue ?? 7
        return [
            UIView.AnimationOptions(rawValue: UInt(max(0, curve)) << 16),
            .beginFromCurrentState,
            .allowUserInteraction,
        ]
    }

    static func resolvedDuration(_ rawDuration: Double?) -> TimeInterval {
        guard let rawDuration, rawDuration.isFinite, rawDuration > 0 else {
            return fallbackAnimationDuration
        }
        return rawDuration
    }
}

/// Hosts a floating rounded-glass comment composer directly inside the nearest meaningful
/// `UIViewController` view, pinned to UIKit's native `keyboardLayoutGuide.topAnchor` so the
/// composer slides in and out from the bottom of the screen in 120Hz lockstep with the system
/// keyboard (including interactive scroll-to-dismiss and input-method height changes) with zero
/// floating-button morphing and zero separate `UIWindow`.
struct CommentKeyboardAccessoryPresenter<Content: View>: UIViewRepresentable {
    let isPresented: Bool
    let isAuxiliarySheetPresented: Bool
    let maxWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.self) private var environment

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        let root = AnyView(
            content()
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.self, environment)
        )
        view.update(
            isPresented: isPresented,
            isAuxiliarySheetPresented: isAuxiliarySheetPresented,
            maxWidth: maxWidth,
            root: root
        )
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.tearDown()
    }

    // MARK: - Passthrough Stage View

    private final class PassthroughStageView: UIView {
        weak var interactiveSubtree: UIView?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let target = interactiveSubtree,
                  !target.isHidden,
                  target.alpha > 0.01,
                  target.isUserInteractionEnabled else {
                return nil
            }
            let converted = convert(point, to: target)
            guard target.bounds.contains(converted) else { return nil }
            return target.hitTest(converted, with: event)
        }
    }

    // MARK: - Anchor & Lifecycle Controller

    @MainActor
    final class AnchorView: UIView {
        private weak var attachedHostVC: UIViewController?
        private var stageView: PassthroughStageView?
        private var hostingController: UIHostingController<AnyView>?
        private var maxWidthConstraint: NSLayoutConstraint?

        private var isPresented = false
        private var isAuxiliarySheetPresented = false
        private var currentMaxWidth: CGFloat = ReadableWidth.feed
        private var latestRoot: AnyView?
        private var isVisuallyShown = false
        private var hasKeyboardShowAnimatedCurrentSession = false
        private var hardwareFallbackTask: Task<Void, Never>?
        private nonisolated(unsafe) var keyboardTokens: [NSObjectProtocol] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            observeKeyboard()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            for token in keyboardTokens {
                NotificationCenter.default.removeObserver(token)
            }
            keyboardTokens.removeAll()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                hardwareFallbackTask?.cancel()
                hardwareFallbackTask = nil
                if !isAuxiliarySheetPresented {
                    tearDownStage()
                }
            } else if isPresented || isAuxiliarySheetPresented {
                ensureStageMounted()
                if isPresented {
                    prepareForKeyboardPresentationIfNeeded()
                }
            }
        }

        func update(
            isPresented: Bool,
            isAuxiliarySheetPresented: Bool,
            maxWidth: CGFloat,
            root: AnyView
        ) {
            let wasPresented = self.isPresented
            self.isPresented = isPresented
            self.isAuxiliarySheetPresented = isAuxiliarySheetPresented
            self.currentMaxWidth = maxWidth
            self.latestRoot = root

            if let maxWidthConstraint {
                let resolved = maxWidth.isFinite ? maxWidth : ReadableWidth.feed
                if abs(maxWidthConstraint.constant - resolved) > 0.5 {
                    maxWidthConstraint.constant = resolved
                }
            }

            if isPresented || isAuxiliarySheetPresented {
                ensureStageMounted()
                if isPresented && !wasPresented {
                    hasKeyboardShowAnimatedCurrentSession = false
                    prepareForKeyboardPresentationIfNeeded()
                }
                hostingController?.rootView = root
                if isPresented && wasPresented && isVisuallyShown, let stage = stageView {
                    UIView.animate(
                        withDuration: 0.20,
                        delay: 0,
                        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
                    ) {
                        stage.layoutIfNeeded()
                    }
                }
            } else {
                hostingController?.rootView = root
                if wasPresented {
                    hardwareFallbackTask?.cancel()
                    hardwareFallbackTask = nil
                    animateOut(
                        duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                        curveRawValue: 7
                    )
                }
            }
        }

        func tearDown() {
            hardwareFallbackTask?.cancel()
            hardwareFallbackTask = nil
            tearDownStage()
        }

        // MARK: - Stage Mounting

        private func ensureStageMounted() {
            guard stageView == nil, window != nil,
                  let hostVC = resolveHostViewController(),
                  let hostView = hostVC.view else {
                return
            }

            let stage = PassthroughStageView()
            stage.backgroundColor = .clear
            stage.translatesAutoresizingMaskIntoConstraints = false
            stage.keyboardLayoutGuide.usesBottomSafeArea = false
            stage.keyboardLayoutGuide.followsUndockedKeyboard = true
            hostView.addSubview(stage)
            NSLayoutConstraint.activate([
                stage.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
                stage.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
                stage.topAnchor.constraint(equalTo: hostView.topAnchor),
                stage.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            ])

            let controller = UIHostingController(rootView: latestRoot ?? AnyView(EmptyView()))
            controller.view.backgroundColor = .clear
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            controller.sizingOptions = .intrinsicContentSize
            controller.safeAreaRegions = []

            hostVC.addChild(controller)
            stage.addSubview(controller.view)
            controller.didMove(toParent: hostVC)

            controller.view.setContentHuggingPriority(.required, for: .vertical)
            controller.view.setContentCompressionResistancePriority(.required, for: .vertical)

            let margin = CommentKeyboardAccessoryPolicy.horizontalMargin
            let resolvedMax = currentMaxWidth.isFinite ? currentMaxWidth : ReadableWidth.feed
            let widthPreferred = controller.view.widthAnchor.constraint(
                equalTo: stage.widthAnchor,
                constant: -margin * 2
            )
            widthPreferred.priority = .defaultHigh
            let maxWidthConstraint = controller.view.widthAnchor.constraint(lessThanOrEqualToConstant: resolvedMax)

            NSLayoutConstraint.activate([
                controller.view.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
                controller.view.leadingAnchor.constraint(greaterThanOrEqualTo: stage.leadingAnchor, constant: margin),
                controller.view.trailingAnchor.constraint(lessThanOrEqualTo: stage.trailingAnchor, constant: -margin),
                widthPreferred,
                maxWidthConstraint,
                controller.view.bottomAnchor.constraint(
                    equalTo: stage.keyboardLayoutGuide.topAnchor,
                    constant: -CommentKeyboardAccessoryPolicy.keyboardBottomGap
                ),
            ])

            stage.interactiveSubtree = controller.view
            stage.layoutIfNeeded()

            controller.view.isHidden = true
            controller.view.isUserInteractionEnabled = false
            controller.view.alpha = 0
            controller.view.transform = CGAffineTransform(
                translationX: 0,
                y: CommentKeyboardAccessoryPolicy.offscreenTranslationY(composerHeight: controller.view.bounds.height)
            )

            self.attachedHostVC = hostVC
            self.stageView = stage
            self.hostingController = controller
            self.maxWidthConstraint = maxWidthConstraint
            self.isVisuallyShown = false
        }

        private func tearDownStage() {
            if let controller = hostingController {
                controller.view.endEditing(true)
                controller.willMove(toParent: nil)
                controller.view.removeFromSuperview()
                controller.removeFromParent()
            }
            stageView?.removeFromSuperview()
            hostingController = nil
            stageView = nil
            maxWidthConstraint = nil
            attachedHostVC = nil
            isVisuallyShown = false
            hasKeyboardShowAnimatedCurrentSession = false
        }

        private func resolveHostViewController() -> UIViewController? {
            var responder: UIResponder? = self
            var fallback: UIViewController?
            while let current = responder {
                if let vc = current as? UIViewController {
                    if fallback == nil { fallback = vc }
                    if vc.viewIfLoaded?.bounds.height ?? 0 >= 200 {
                        return vc
                    }
                }
                responder = current.next
            }
            return fallback ?? window?.rootViewController
        }

        // MARK: - Keyboard-Synchronized Bottom Slide

        private func prepareForKeyboardPresentationIfNeeded() {
            guard let stage = stageView, let composerView = hostingController?.view else { return }
            stage.superview?.bringSubviewToFront(stage)
            if !isVisuallyShown {
                composerView.isHidden = false
                composerView.isUserInteractionEnabled = true
                stage.layoutIfNeeded()
                let offset = CommentKeyboardAccessoryPolicy.offscreenTranslationY(
                    composerHeight: composerView.bounds.height
                )
                composerView.alpha = 0
                composerView.transform = CGAffineTransform(translationX: 0, y: offset)
            }
            // Fallback for hardware keyboard (e.g. iPad Magic Keyboard) where keyboardWillShow
            // might deliver zero height or skip if an external keyboard is attached.
            hardwareFallbackTask?.cancel()
            hardwareFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: CommentKeyboardAccessoryPolicy.hardwareKeyboardRevealDelayNs)
                guard !Task.isCancelled, let self, self.isPresented, !self.hasKeyboardShowAnimatedCurrentSession else {
                    return
                }
                self.animateIn(
                    duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                    curveRawValue: 7
                )
            }
        }

        private func animateIn(duration: TimeInterval, curveRawValue: Int?) {
            guard let stage = stageView, let composerView = hostingController?.view else { return }
            stage.superview?.bringSubviewToFront(stage)
            composerView.isHidden = false
            composerView.isUserInteractionEnabled = true
            isVisuallyShown = true
            hasKeyboardShowAnimatedCurrentSession = true
            hardwareFallbackTask?.cancel()
            hardwareFallbackTask = nil

            if UIAccessibility.isReduceMotionEnabled {
                composerView.alpha = 1
                composerView.transform = .identity
                stage.layoutIfNeeded()
                return
            }

            let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curveRawValue)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                composerView.alpha = 1
                composerView.transform = .identity
                stage.layoutIfNeeded()
            }
        }

        private func animateOut(duration: TimeInterval, curveRawValue: Int?) {
            guard let stage = stageView, let composerView = hostingController?.view else { return }
            guard isVisuallyShown || !composerView.isHidden else { return }
            isVisuallyShown = false
            hasKeyboardShowAnimatedCurrentSession = false
            composerView.isUserInteractionEnabled = false

            let offset = CommentKeyboardAccessoryPolicy.offscreenTranslationY(
                composerHeight: composerView.bounds.height
            )

            if UIAccessibility.isReduceMotionEnabled {
                composerView.alpha = 0
                composerView.transform = CGAffineTransform(translationX: 0, y: offset)
                composerView.isHidden = true
                return
            }

            let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curveRawValue)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                composerView.alpha = 0
                composerView.transform = CGAffineTransform(translationX: 0, y: offset)
                stage.layoutIfNeeded()
            } completion: { [weak self] _ in
                guard let self, !self.isPresented else { return }
                composerView.isHidden = true
            }
        }

        private func observeKeyboard() {
            let center = NotificationCenter.default
            let showToken = center.addObserver(
                forName: UIResponder.keyboardWillShowNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
                let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
                MainActor.assumeIsolated {
                    guard let self, self.isPresented else { return }
                    self.animateIn(
                        duration: CommentKeyboardAccessoryPolicy.resolvedDuration(duration),
                        curveRawValue: curve
                    )
                }
            }
            let hideToken = center.addObserver(
                forName: UIResponder.keyboardWillHideNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
                let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isAuxiliarySheetPresented {
                        return
                    }
                    self.animateOut(
                        duration: CommentKeyboardAccessoryPolicy.resolvedDuration(duration),
                        curveRawValue: curve
                    )
                }
            }
            keyboardTokens = [showToken, hideToken]
        }
    }
}

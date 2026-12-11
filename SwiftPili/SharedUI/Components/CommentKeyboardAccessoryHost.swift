import QuartzCore
import SwiftUI
import UIKit

/// Pure animation & geometry helpers for the keyboard-locked UIKit comment composer overlay.
enum CommentKeyboardAccessoryPolicy {
    static let horizontalMargin: CGFloat = AppSpacing.l
    static let keyboardBottomGap: CGFloat = 8
    static let topSafeGap: CGFloat = 8
    static let fallbackAnimationDuration: TimeInterval = 0.25
    static let hardwareKeyboardRevealDelayNs: UInt64 = 450_000_000
    static let modalResumeHideGraceSeconds: CFTimeInterval = 1.0
    static let minimumColumnWidth: CGFloat = 120
    static let minimumKeyboardRiseDelta: CGFloat = 40
    static let minimumPanelClearanceFromTop: CGFloat = 120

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

    static func resolvedHorizontalSpan(
        anchorFrameInHost: CGRect,
        hostBounds: CGRect
    ) -> (leading: CGFloat, width: CGFloat) {
        let clipped = anchorFrameInHost.intersection(hostBounds)
        guard !clipped.isNull, clipped.width >= minimumColumnWidth else {
            return (0, hostBounds.width)
        }
        return (clipped.minX, clipped.width)
    }

    static func resolvedKeyboardOverlap(
        endFrameInWindow: CGRect,
        windowBounds: CGRect,
        containerTopSafeArea: CGFloat
    ) -> CGFloat? {
        guard !endFrameInWindow.isNull,
              !endFrameInWindow.isEmpty,
              endFrameInWindow.width > 1,
              endFrameInWindow.height > 1,
              windowBounds.width > 1,
              windowBounds.height > 1 else {
            return nil
        }

        let visibleInWindow = endFrameInWindow.intersection(windowBounds)
        if visibleInWindow.isNull || visibleInWindow.height < 1 {
            return 0
        }

        // Floating/undocked iPad keyboard does not touch the bottom edge of the window.
        let isDockedToWindowBottom = visibleInWindow.maxY >= windowBounds.maxY - 24
            && visibleInWindow.width >= windowBounds.width * 0.6
        guard isDockedToWindowBottom else {
            return 0
        }

        let maxAllowed = max(0, windowBounds.height - containerTopSafeArea - minimumPanelClearanceFromTop)
        return min(visibleInWindow.height, maxAllowed)
    }
}

/// Shared UIKit dock slot owned by `CommentComposerMorphContainer` so `CommentComposerPanelView`
/// and `CommentEmotePanelView` are hosted directly inside a dedicated pure-UIKit
/// `CommentComposerOverlayController` with zero nested SwiftUI `UIHostingController` fighting.
@MainActor
final class CommentComposerDockSlot {
    weak var panel: CommentComposerPanelView?
    fileprivate weak var coordinator: CommentKeyboardAccessoryPresenter.AnchorView?

    private static var sharedPortraitKeyboardHeight: CGFloat?
    private static var sharedLandscapeKeyboardHeight: CGFloat?

    var portraitKeyboardHeight: CGFloat?
    var landscapeKeyboardHeight: CGFloat?

    var onKeyboardWillHide: (() -> Void)?

    var isPresentingModalPicker: Bool {
        coordinator?.overlayController?.mode == .modalPicker
    }

    var isShowingEmotePanel: Bool {
        if case .emote = coordinator?.overlayController?.mode { return true }
        return false
    }

    /// Direct UIKit presenter for modal pickers (`PHPickerViewController` / photo preview).
    var modalPresenter: UIViewController? {
        coordinator?.overlayController
    }

    func attach(_ panel: CommentComposerPanelView) {
        guard self.panel !== panel else { return }
        self.panel = panel
        coordinator?.syncPanel(panel)
    }

    func detach(_ panel: CommentComposerPanelView) {
        guard self.panel === panel else { return }
        coordinator?.detachPanel(panel)
        self.panel = nil
    }

    func beginModalPicker() {
        coordinator?.overlayController?.beginModalPicker()
    }

    func endModalPicker(resumeKeyboard: Bool = true) {
        coordinator?.overlayController?.endModalPicker(resumeKeyboard: resumeKeyboard)
    }

    func showEmotePanel(_ emoteView: CommentEmotePanelView) {
        coordinator?.overlayController?.showEmotePanel(emoteView)
    }

    func beginReturningFromEmoteToKeyboard() {
        coordinator?.overlayController?.beginReturningFromEmoteToKeyboard()
    }

    func hideEmotePanel(animated: Bool) {
        coordinator?.overlayController?.hideEmotePanel(animated: animated)
    }

    func preferredEmoteKeyboardHeight(for window: UIWindow?) -> CGFloat {
        let isLandscape = (window?.bounds.width ?? 0) > (window?.bounds.height ?? 1)
        if isLandscape, let recorded = landscapeKeyboardHeight ?? Self.sharedLandscapeKeyboardHeight {
            return recorded
        }
        if !isLandscape, let recorded = portraitKeyboardHeight ?? Self.sharedPortraitKeyboardHeight {
            return recorded
        }
        return isLandscape ? 216 : 292
    }

    func recordKeyboardHeight(_ height: CGFloat, in window: UIWindow) {
        guard height >= 140, height <= window.bounds.height * 0.65 else { return }
        if window.bounds.width > window.bounds.height {
            landscapeKeyboardHeight = height
            Self.sharedLandscapeKeyboardHeight = height
        } else {
            portraitKeyboardHeight = height
            Self.sharedPortraitKeyboardHeight = height
        }
    }
}

private struct CommentComposerDockSlotKey: EnvironmentKey {
    static let defaultValue: CommentComposerDockSlot? = nil
}

extension EnvironmentValues {
    var commentComposerDockSlot: CommentComposerDockSlot? {
        get { self[CommentComposerDockSlotKey.self] }
        set { self[CommentComposerDockSlotKey.self] = newValue }
    }
}

/// Thin SwiftUI anchor that measures the host column span and drives the dedicated pure-UIKit
/// `CommentComposerOverlayController`.
struct CommentKeyboardAccessoryPresenter: UIViewRepresentable {
    let isPresented: Bool
    let maxWidth: CGFloat
    let dockSlot: CommentComposerDockSlot
    var keyboardBackdropColor: UIColor?

    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView(dockSlot: dockSlot)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.backdropColor = keyboardBackdropColor
        view.preferredInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.update(isPresented: isPresented, maxWidth: maxWidth)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.tearDown()
    }

    @MainActor
    final class AnchorView: UIView {
        let dockSlot: CommentComposerDockSlot
        private(set) var overlayController: CommentComposerOverlayController?

        var backdropColor: UIColor?
        var preferredInterfaceStyle: UIUserInterfaceStyle = .unspecified
        private var isPresented = false
        private var currentMaxWidth: CGFloat = ReadableWidth.feed
        private var pendingPresentRetry = false

        init(dockSlot: CommentComposerDockSlot) {
            self.dockSlot = dockSlot
            super.init(frame: .zero)
            dockSlot.coordinator = self
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                if overlayController?.mode != .modalPicker {
                    dismissOverlay(animated: false, force: true)
                }
            } else {
                dockSlot.coordinator = self
                if isPresented {
                    presentOverlayIfNeeded()
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            syncColumnGeometry()
        }

        func update(isPresented: Bool, maxWidth: CGFloat) {
            dockSlot.coordinator = self
            let wasPresented = self.isPresented
            self.isPresented = isPresented
            self.currentMaxWidth = maxWidth.isFinite ? maxWidth : ReadableWidth.feed
            overlayController?.updateMaxWidth(currentMaxWidth)
            overlayController?.setKeyboardBackdropColor(backdropColor)
            overlayController?.overrideUserInterfaceStyle = preferredInterfaceStyle

            if isPresented {
                syncColumnGeometry()
                if !wasPresented || overlayController?.presentingViewController == nil {
                    presentOverlayIfNeeded()
                }
            } else if wasPresented {
                dismissOverlay(animated: true)
            }
        }

        func syncPanel(_ panel: CommentComposerPanelView) {
            overlayController?.mountPanel(panel)
            if isPresented, overlayController?.mode == .hidden {
                overlayController?.prepareForKeyboardPresentation()
            }
        }

        func detachPanel(_ panel: CommentComposerPanelView) {
            overlayController?.unmountPanel(panel)
        }

        func tearDown() {
            isPresented = false
            if dockSlot.coordinator === self {
                dockSlot.coordinator = nil
            }
            dismissOverlay(animated: false, force: true)
        }

        private func presentOverlayIfNeeded() {
            guard isPresented, window != nil else { return }
            let controller = overlayController ?? makeOverlayController()
            overlayController = controller
            controller.overrideUserInterfaceStyle = preferredInterfaceStyle
            controller.updateMaxWidth(currentMaxWidth)
            controller.setKeyboardBackdropColor(backdropColor)
            syncColumnGeometry()
            if let panel = dockSlot.panel {
                controller.mountPanel(panel)
            }

            if controller.presentingViewController != nil {
                controller.prepareForKeyboardPresentation()
                return
            }

            guard let presenter = resolvePresenter(excluding: controller) else {
                if !pendingPresentRetry {
                    pendingPresentRetry = true
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.pendingPresentRetry = false
                            self.presentOverlayIfNeeded()
                        }
                    }
                }
                return
            }

            presenter.present(controller, animated: false)
            controller.prepareForKeyboardPresentation()
        }

        private func dismissOverlay(animated: Bool, force: Bool = false) {
            guard let controller = overlayController else { return }
            controller.dismissOverlay(animated: animated) { [weak self, weak controller] in
                guard let controller else { return }
                if !force {
                    guard let self, self.overlayController === controller, !self.isPresented else {
                        return
                    }
                } else if let self, self.overlayController !== controller {
                    return
                }
                controller.presentingViewController?.dismiss(animated: false)
            }
        }

        private func makeOverlayController() -> CommentComposerOverlayController {
            let vc = CommentComposerOverlayController(dockSlot: dockSlot)
            vc.modalPresentationStyle = .overFullScreen
            vc.modalTransitionStyle = .crossDissolve
            vc.definesPresentationContext = true
            return vc
        }

        private func syncColumnGeometry() {
            guard let window, let controller = overlayController, window.bounds.width > 0 else { return }
            let span: (leading: CGFloat, width: CGFloat)
            if bounds.width > 0 {
                let rectInWindow = convert(bounds, to: window)
                span = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
                    anchorFrameInHost: rectInWindow,
                    hostBounds: window.bounds
                )
            } else {
                span = (0, window.bounds.width)
            }
            controller.updateColumnSpan(leading: span.leading, width: span.width)
        }

        private func resolvePresenter(excluding overlay: UIViewController) -> UIViewController? {
            guard let window, var presenter = window.rootViewController else { return nil }
            while let presented = presenter.presentedViewController {
                if presented === overlay { return presenter }
                if presented.isBeingDismissed || presented.isBeingPresented { return nil }
                presenter = presented
            }
            guard presenter.viewIfLoaded?.window === window,
                  !presenter.isBeingDismissed,
                  !presenter.isBeingPresented else { return nil }
            return presenter
        }
    }
}

// MARK: - Dedicated Pure-UIKit Overlay Controller

/// Dedicated `.overFullScreen` pure-UIKit container that owns the tap-to-dismiss scrim,
/// column-aligned composer panel, stage-docked emote panel, and modal picker presentation.
@MainActor
final class CommentComposerOverlayController: UIViewController {
    enum Mode: Equatable {
        case hidden
        case awaitingKeyboard
        case keyboard(height: CGFloat)
        case emote(height: CGFloat)
        case returningToKeyboard(previousEmoteHeight: CGFloat)
        case modalPicker
    }

    private final class PassthroughColumnView: UIView {
        weak var panelView: UIView?
        weak var emoteView: UIView?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            for candidate in [panelView, emoteView] {
                guard let target = candidate,
                      !target.isHidden,
                      target.alpha > 0.01,
                      target.isUserInteractionEnabled else {
                    continue
                }
                let converted = convert(point, to: target)
                if target.bounds.contains(converted), let hit = target.hitTest(converted, with: event) {
                    return hit
                }
            }
            return nil
        }
    }

    let dockSlot: CommentComposerDockSlot
    private(set) var mode: Mode = .hidden

    private let scrimView = UIView()
    private let columnContainer = PassthroughColumnView()
    /// Opaque strip pinned behind the keyboard so translucent keyboard glass can never reveal
    /// whatever sits beneath the host surface (e.g. related videos under the comment drawer).
    private let keyboardBackdrop = UIView()
    private var backdropHeightConstraint: NSLayoutConstraint!
    private var backdropColor: UIColor?

    private var columnLeadingConstraint: NSLayoutConstraint!
    private var columnWidthConstraint: NSLayoutConstraint!
    private var panelMaxWidthConstraint: NSLayoutConstraint?
    private var panelBottomConstraint: NSLayoutConstraint?
    private var emoteHeightConstraint: NSLayoutConstraint?
    private var emoteBottomConstraint: NSLayoutConstraint?

    private weak var mountedPanel: CommentComposerPanelView?
    private weak var mountedEmoteView: CommentEmotePanelView?

    private var currentMaxWidth: CGFloat = ReadableWidth.feed
    private var modalResumeGraceUntil: CFTimeInterval = 0
    private var lastKnownKeyboardEndFrameInScreen: CGRect?
    private var fallbackTask: Task<Void, Never>?
    private var transitionGeneration: UInt64 = 0
    private nonisolated(unsafe) var keyboardTokens: [NSObjectProtocol] = []

    override var childForStatusBarStyle: UIViewController? { presentingViewController }
    override var childForStatusBarHidden: UIViewController? { presentingViewController }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        presentingViewController?.supportedInterfaceOrientations ?? .all
    }

    init(dockSlot: CommentComposerDockSlot) {
        self.dockSlot = dockSlot
        super.init(nibName: nil, bundle: nil)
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

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrimView.backgroundColor = .clear
        scrimView.translatesAutoresizingMaskIntoConstraints = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
        scrimView.addGestureRecognizer(tap)
        view.addSubview(scrimView)

        columnContainer.backgroundColor = .clear
        columnContainer.clipsToBounds = false
        columnContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(columnContainer)

        keyboardBackdrop.isUserInteractionEnabled = false
        keyboardBackdrop.isHidden = true
        keyboardBackdrop.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.insertSubview(keyboardBackdrop, at: 0)
        backdropHeightConstraint = keyboardBackdrop.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            keyboardBackdrop.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
            keyboardBackdrop.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
            keyboardBackdrop.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
            backdropHeightConstraint,
        ])
        keyboardBackdrop.backgroundColor = backdropColor

        columnLeadingConstraint = columnContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        columnWidthConstraint = columnContainer.widthAnchor.constraint(equalToConstant: max(view.bounds.width, 320))

        NSLayoutConstraint.activate([
            scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrimView.topAnchor.constraint(equalTo: view.topAnchor),
            scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            columnLeadingConstraint,
            columnWidthConstraint,
            columnContainer.topAnchor.constraint(equalTo: view.topAnchor),
            columnContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.width > 0, columnLeadingConstraint.constant == 0,
           abs(columnWidthConstraint.constant - view.bounds.width) > 0.5,
           columnWidthConstraint.constant < CommentKeyboardAccessoryPolicy.minimumColumnWidth {
            columnWidthConstraint.constant = view.bounds.width
        }
    }

    func setKeyboardBackdropColor(_ color: UIColor?) {
        backdropColor = color
        guard isViewLoaded else { return }
        keyboardBackdrop.backgroundColor = color
        keyboardBackdrop.isHidden = color == nil || backdropHeightConstraint.constant < 1
    }

    private func setBackdropHeight(_ height: CGFloat) {
        guard isViewLoaded else { return }
        backdropHeightConstraint.constant = backdropColor == nil ? 0 : max(0, height)
        keyboardBackdrop.isHidden = backdropColor == nil || backdropHeightConstraint.constant < 1
    }

    @objc private func handleScrimTap() {
        guard mode != .modalPicker else { return }
        if let mountedPanel {
            mountedPanel.requestCollapseFromOverlay()
        } else {
            dockSlot.onKeyboardWillHide?()
        }
    }

    // MARK: - Geometry & Panel Mounting

    func updateColumnSpan(leading: CGFloat, width: CGFloat) {
        loadViewIfNeeded()
        if abs(columnLeadingConstraint.constant - leading) > 0.5 {
            columnLeadingConstraint.constant = leading
        }
        if width >= CommentKeyboardAccessoryPolicy.minimumColumnWidth,
           abs(columnWidthConstraint.constant - width) > 0.5 {
            columnWidthConstraint.constant = width
        }
    }

    func updateMaxWidth(_ maxWidth: CGFloat) {
        currentMaxWidth = maxWidth.isFinite ? maxWidth : ReadableWidth.feed
        if let panelMaxWidthConstraint, abs(panelMaxWidthConstraint.constant - currentMaxWidth) > 0.5 {
            panelMaxWidthConstraint.constant = currentMaxWidth
        }
    }

    func mountPanel(_ panel: CommentComposerPanelView) {
        loadViewIfNeeded()
        if mountedPanel === panel, panel.superview === columnContainer {
            return
        }
        if let previous = mountedPanel, previous !== panel {
            unmountPanel(previous)
        }

        panel.removeFromSuperview()
        panel.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(panel)

        let margin = CommentKeyboardAccessoryPolicy.horizontalMargin
        let widthPreferred = panel.widthAnchor.constraint(
            equalTo: columnContainer.widthAnchor,
            constant: -margin * 2
        )
        widthPreferred.priority = .defaultHigh
        let maxWidthConstraint = panel.widthAnchor.constraint(lessThanOrEqualToConstant: currentMaxWidth)
        let topLimit = panel.topAnchor.constraint(
            greaterThanOrEqualTo: columnContainer.safeAreaLayoutGuide.topAnchor,
            constant: CommentKeyboardAccessoryPolicy.topSafeGap
        )
        let bottomConstraint = panel.bottomAnchor.constraint(
            equalTo: columnContainer.bottomAnchor,
            constant: -(view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
        )
        bottomConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: columnContainer.centerXAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: columnContainer.leadingAnchor, constant: margin),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: columnContainer.trailingAnchor, constant: -margin),
            widthPreferred,
            maxWidthConstraint,
            topLimit,
            bottomConstraint,
        ])

        columnContainer.panelView = panel
        panelMaxWidthConstraint = maxWidthConstraint
        panelBottomConstraint = bottomConstraint
        mountedPanel = panel
        panel.alpha = 0
        panel.isHidden = false
        panel.isUserInteractionEnabled = true
        view.layoutIfNeeded()
    }

    func unmountPanel(_ panel: CommentComposerPanelView) {
        guard mountedPanel === panel else { return }
        panel.endEditing(true)
        panel.removeFromSuperview()
        if columnContainer.panelView === panel {
            columnContainer.panelView = nil
        }
        mountedPanel = nil
        panelMaxWidthConstraint = nil
        panelBottomConstraint = nil
    }

    // MARK: - Presentation & Mode Transitions

    func prepareForKeyboardPresentation() {
        guard mode != .modalPicker, let panel = mountedPanel else { return }
        panel.layer.removeAllAnimations()
        if case .keyboard = mode {
            panel.fulfillFocusIfReady()
            return
        }
        if case .emote = mode { return }

        transitionGeneration &+= 1
        mode = .awaitingKeyboard
        panel.isHidden = false
        panel.isUserInteractionEnabled = true
        panel.alpha = 0
        panel.transform = .identity
        panel.fulfillFocusIfReady()

        if let window = view.window,
           let cachedEndFrame = lastKnownKeyboardEndFrameInScreen {
            let endInWindow = window.convert(cachedEndFrame, from: window.screen.coordinateSpace)
            if let overlap = CommentKeyboardAccessoryPolicy.resolvedKeyboardOverlap(
                endFrameInWindow: endInWindow,
                windowBounds: window.bounds,
                containerTopSafeArea: view.safeAreaInsets.top
            ), overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta {
                revealPanel(
                    forKeyboardHeight: overlap,
                    duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                    curve: 7
                )
                return
            }
        }

        scheduleFallback(delayNs: CommentKeyboardAccessoryPolicy.hardwareKeyboardRevealDelayNs) { [weak self] in
            guard let self, self.mode == .awaitingKeyboard else { return }
            self.revealPanel(
                forKeyboardHeight: 0,
                duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                curve: 7
            )
        }
    }

    func dismissOverlay(animated: Bool, completion: @escaping @MainActor () -> Void) {
        cancelFallback()
        transitionGeneration &+= 1
        let generation = transitionGeneration
        mode = .hidden
        mountedPanel?.endEditing(true)
        mountedPanel?.isUserInteractionEnabled = false
        mountedEmoteView?.isUserInteractionEnabled = false

        guard animated, !UIAccessibility.isReduceMotionEnabled, let panel = mountedPanel else {
            setBackdropHeight(0)
            keyboardBackdrop.transform = .identity
            mountedPanel?.alpha = 0
            mountedPanel?.isHidden = true
            mountedEmoteView?.alpha = 0
            mountedEmoteView?.isHidden = true
            completion()
            return
        }

        let emoteVisible = mountedEmoteView?.isHidden == false
        let backdropHeight = backdropHeightConstraint.constant
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.curveEaseIn, .beginFromCurrentState]
        ) {
            panel.alpha = 0
            panel.transform = CGAffineTransform(translationX: 0, y: 8)
            if backdropHeight > 0 {
                self.keyboardBackdrop.transform = CGAffineTransform(translationX: 0, y: backdropHeight)
            }
            if emoteVisible {
                self.mountedEmoteView?.alpha = 0
            }
        } completion: { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .hidden, self.transitionGeneration == generation else { return }
                panel?.transform = .identity
                panel?.isHidden = true
                self.keyboardBackdrop.transform = .identity
                self.setBackdropHeight(0)
                self.mountedEmoteView?.isHidden = true
                completion()
            }
        }
    }

    // MARK: - Modal Picker Suspension

    func beginModalPicker() {
        cancelFallback()
        transitionGeneration &+= 1
        mode = .modalPicker
        setBackdropHeight(0)
        mountedEmoteView?.alpha = 0
        mountedEmoteView?.isHidden = true
        guard let panel = mountedPanel else { return }
        panel.layer.removeAllAnimations()
        panel.isUserInteractionEnabled = false
        panel.alpha = 0
        panel.isHidden = true
    }

    func endModalPicker(resumeKeyboard: Bool = true) {
        cancelFallback()
        transitionGeneration &+= 1
        guard mode == .modalPicker else { return }
        mode = .hidden
        guard resumeKeyboard else { return }
        modalResumeGraceUntil = CACurrentMediaTime() + CommentKeyboardAccessoryPolicy.modalResumeHideGraceSeconds
        prepareForKeyboardPresentation()
    }

    // MARK: - Emote Panel Docking (0.0px Height Jump)

    func showEmotePanel(_ emoteView: CommentEmotePanelView) {
        loadViewIfNeeded()
        cancelFallback()

        let currentKeyboardHeight: CGFloat? = if case .keyboard(let h) = mode,
            h > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta {
            h
        } else {
            nil
        }

        let rawHeight = currentKeyboardHeight ?? dockSlot.preferredEmoteKeyboardHeight(for: view.window)
        let maxAllowed = max(
            216,
            view.bounds.height - view.safeAreaInsets.top - CommentKeyboardAccessoryPolicy.minimumPanelClearanceFromTop
        )
        let targetHeight = max(216, min(rawHeight, maxAllowed))
        transitionGeneration &+= 1
        mode = .emote(height: targetHeight)
        setBackdropHeight(targetHeight + view.safeAreaInsets.bottom)

        if mountedEmoteView !== emoteView || emoteView.superview !== columnContainer {
            mountedEmoteView?.removeFromSuperview()
            emoteView.removeFromSuperview()
            emoteView.translatesAutoresizingMaskIntoConstraints = false
            if let panel = mountedPanel, panel.superview === columnContainer {
                columnContainer.insertSubview(emoteView, belowSubview: panel)
            } else {
                columnContainer.addSubview(emoteView)
            }
            let hConstraint = emoteView.heightAnchor.constraint(equalToConstant: targetHeight)
            let bConstraint = emoteView.bottomAnchor.constraint(
                equalTo: columnContainer.bottomAnchor,
                constant: currentKeyboardHeight != nil ? 0 : targetHeight
            )
            NSLayoutConstraint.activate([
                emoteView.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
                emoteView.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
                hConstraint,
                bConstraint,
            ])
            mountedEmoteView = emoteView
            emoteHeightConstraint = hConstraint
            emoteBottomConstraint = bConstraint
            columnContainer.emoteView = emoteView
        } else {
            emoteHeightConstraint?.constant = targetHeight
            if currentKeyboardHeight == nil {
                emoteBottomConstraint?.constant = targetHeight
            }
        }

        emoteView.isHidden = false
        emoteView.isUserInteractionEnabled = true
        mountedPanel?.alpha = 1
        mountedPanel?.isHidden = false
        mountedPanel?.isUserInteractionEnabled = true

        if currentKeyboardHeight != nil {
            emoteBottomConstraint?.constant = 0
            panelBottomConstraint?.constant = -(targetHeight + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
            view.layoutIfNeeded()
            if UIAccessibility.isReduceMotionEnabled {
                emoteView.alpha = 1
            } else {
                emoteView.alpha = 0
                UIView.animate(
                    withDuration: 0.16,
                    delay: 0.04,
                    options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
                ) {
                    emoteView.alpha = 1
                }
            }
        } else {
            emoteView.alpha = 1
            view.layoutIfNeeded()
            emoteBottomConstraint?.constant = 0
            panelBottomConstraint?.constant = -(targetHeight + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
            let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: 7)
            UIView.animate(
                withDuration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                delay: 0,
                options: options
            ) {
                self.view.layoutIfNeeded()
            }
        }
    }

    func beginReturningFromEmoteToKeyboard() {
        guard case .emote(let prevHeight) = mode else { return }
        mode = .returningToKeyboard(previousEmoteHeight: prevHeight)
        guard let emoteView = mountedEmoteView else { return }
        emoteView.isUserInteractionEnabled = false

        if UIAccessibility.isReduceMotionEnabled {
            emoteView.alpha = 0
            emoteView.isHidden = true
        } else {
            UIView.animate(
                withDuration: 0.12,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState]
            ) {
                emoteView.alpha = 0
            } completion: { [weak self, weak emoteView] _ in
                guard let self, case .emote = self.mode else {
                    emoteView?.isHidden = true
                    return
                }
            }
        }

        scheduleFallback(delayNs: CommentKeyboardAccessoryPolicy.hardwareKeyboardRevealDelayNs) { [weak self] in
            guard let self, case .returningToKeyboard = self.mode else { return }
            self.mode = .keyboard(height: 0)
            self.updateBottomOffset(
                forKeyboardHeight: 0,
                animated: true,
                duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
                curve: 7
            )
        }
    }

    func hideEmotePanel(animated: Bool) {
        cancelFallback()
        if case .emote = mode { mode = .keyboard(height: 0) }
        if case .returningToKeyboard = mode { mode = .keyboard(height: 0) }
        guard let emoteView = mountedEmoteView, !emoteView.isHidden else { return }
        emoteView.isUserInteractionEnabled = false
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                emoteView.alpha = 0
            } completion: { [weak self, weak emoteView] _ in
                guard let self, case .emote = self.mode else {
                    emoteView?.isHidden = true
                    return
                }
            }
        } else {
            emoteView.alpha = 0
            emoteView.isHidden = true
        }
    }

    // MARK: - Layout Helpers

    private func revealPanel(forKeyboardHeight height: CGFloat, duration: TimeInterval, curve: Int?) {
        guard let panel = mountedPanel, let panelBottomConstraint else { return }
        cancelFallback()
        transitionGeneration &+= 1
        mode = .keyboard(height: height)

        let inset = max(height, view.safeAreaInsets.bottom)
        panelBottomConstraint.constant = -(inset + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
        setBackdropHeight(inset)
        panel.isHidden = false
        panel.isUserInteractionEnabled = true
        view.layoutIfNeeded()

        if UIAccessibility.isReduceMotionEnabled {
            panel.transform = .identity
            panel.alpha = 1
            keyboardBackdrop.transform = .identity
            return
        }

        if !keyboardBackdrop.isHidden, inset > 0 {
            keyboardBackdrop.transform = CGAffineTransform(translationX: 0, y: inset)
            let backdropOptions = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curve)
            UIView.animate(withDuration: duration, delay: 0, options: backdropOptions) {
                self.keyboardBackdrop.transform = .identity
            }
        }

        panel.transform = CGAffineTransform(translationX: 0, y: 8)
        UIView.animate(
            withDuration: min(duration, 0.22),
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            panel.alpha = 1
            panel.transform = .identity
        }
    }

    private func updateBottomOffset(
        forKeyboardHeight height: CGFloat,
        animated: Bool,
        duration: TimeInterval,
        curve: Int?
    ) {
        guard let panelBottomConstraint else { return }
        let inset = max(height, view.safeAreaInsets.bottom)
        let target = -(inset + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
        guard abs(panelBottomConstraint.constant - target) > 0.5 else { return }
        panelBottomConstraint.constant = target
        setBackdropHeight(inset)
        if animated, !UIAccessibility.isReduceMotionEnabled {
            let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curve)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                self.view.layoutIfNeeded()
            }
        } else {
            view.layoutIfNeeded()
        }
    }

    private func scheduleFallback(delayNs: UInt64, action: @escaping @MainActor () -> Void) {
        fallbackTask?.cancel()
        fallbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func cancelFallback() {
        fallbackTask?.cancel()
        fallbackTask = nil
    }

    // MARK: - Keyboard Observation

    private func handleKeyboardFrame(screenEndFrame: CGRect?, duration: Double?, curve: Int?) {
        if let screenEndFrame {
            lastKnownKeyboardEndFrameInScreen = screenEndFrame
        }
        guard let window = view.window,
              let screenEndFrame,
              mode != .hidden,
              mode != .modalPicker else { return }
        if case .emote = mode { return }

        let endInWindow = window.convert(screenEndFrame, from: window.screen.coordinateSpace)
        guard let overlap = CommentKeyboardAccessoryPolicy.resolvedKeyboardOverlap(
            endFrameInWindow: endInWindow,
            windowBounds: window.bounds,
            containerTopSafeArea: view.safeAreaInsets.top
        ) else { return }

        if overlap > 0 {
            dockSlot.recordKeyboardHeight(overlap, in: window)
        }

        let resolvedDuration = CommentKeyboardAccessoryPolicy.resolvedDuration(duration)
        switch mode {
        case .awaitingKeyboard:
            guard overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta else {
                return
            }
            revealPanel(forKeyboardHeight: overlap, duration: resolvedDuration, curve: curve)

        case .returningToKeyboard(let prevHeight):
            guard overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta else {
                return
            }
            cancelFallback()
            mode = .keyboard(height: overlap)
            if abs(overlap - prevHeight) > 1 {
                updateBottomOffset(forKeyboardHeight: overlap, animated: true, duration: resolvedDuration, curve: curve)
            }

        case .keyboard:
            mode = .keyboard(height: overlap)
            updateBottomOffset(forKeyboardHeight: overlap, animated: true, duration: resolvedDuration, curve: curve)

        case .hidden, .emote, .modalPicker:
            break
        }
    }

    private func observeKeyboard() {
        let center = NotificationCenter.default
        let changeToken = center.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
            let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
            MainActor.assumeIsolated {
                self?.handleKeyboardFrame(screenEndFrame: endFrame, duration: duration, curve: curve)
            }
        }
        let showToken = center.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
            let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
            MainActor.assumeIsolated {
                self?.handleKeyboardFrame(screenEndFrame: endFrame, duration: duration, curve: curve)
            }
        }
        let hideToken = center.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastKnownKeyboardEndFrameInScreen = nil
                switch self.mode {
                case .hidden, .modalPicker, .emote:
                    return
                case .awaitingKeyboard, .keyboard, .returningToKeyboard:
                    break
                }
                if CACurrentMediaTime() < self.modalResumeGraceUntil {
                    if self.mountedPanel?.textView.isFirstResponder == false {
                        self.mountedPanel?.requestFocus()
                    }
                    return
                }
                if self.mountedPanel?.textView.isFirstResponder == true {
                    return
                }
                if self.mountedPanel?.hasStartedEditing == true {
                    self.dockSlot.onKeyboardWillHide?()
                }
            }
        }
        keyboardTokens = [changeToken, showToken, hideToken]
    }
}

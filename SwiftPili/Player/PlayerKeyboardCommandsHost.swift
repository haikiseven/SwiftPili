import SwiftUI
import UIKit

struct PlayerRightArrowPressStateMachine: Equatable, Sendable {
    static let holdThresholdSeconds: TimeInterval = 0.22

    enum Phase: Equatable, Sendable {
        case idle
        case pending(beganAt: TimeInterval)
        case holdingFastForward
    }

    enum Action: Equatable, Sendable {
        case none
        case scheduleHoldTimer(delay: TimeInterval)
        case beginHoldFastForward
        case seekForward
        case endHoldFastForward
    }

    private(set) var phase: Phase = .idle
    private(set) var generation: UInt64 = 0

    var isPressed: Bool { phase != .idle }
    var isHoldingFastForward: Bool { phase == .holdingFastForward }

    mutating func keyDown(
        at now: TimeInterval,
        canSeekForward: Bool,
        canHoldFastForward: Bool
    ) -> Action {
        guard canSeekForward || canHoldFastForward else {
            return .none
        }
        guard phase == .idle else {
            return .none
        }
        generation &+= 1
        phase = .pending(beganAt: now)
        if canHoldFastForward {
            return .scheduleHoldTimer(delay: Self.holdThresholdSeconds)
        }
        return .none
    }

    mutating func holdTimerFired(
        generation expectedGeneration: UInt64,
        canHoldFastForward: Bool
    ) -> Action {
        guard expectedGeneration == generation,
              case .pending = phase else {
            return .none
        }
        guard canHoldFastForward else {
            return .none
        }
        phase = .holdingFastForward
        return .beginHoldFastForward
    }

    mutating func keyUp(
        at now: TimeInterval,
        canSeekForward: Bool
    ) -> Action {
        switch phase {
        case .idle:
            return .none
        case .pending(let beganAt):
            generation &+= 1
            phase = .idle
            let elapsed = now - beganAt
            guard canSeekForward, elapsed.isFinite, elapsed < Self.holdThresholdSeconds else {
                return .none
            }
            return .seekForward
        case .holdingFastForward:
            generation &+= 1
            phase = .idle
            return .endHoldFastForward
        }
    }

    mutating func cancel() -> Action {
        let wasHolding = (phase == .holdingFastForward)
        generation &+= 1
        phase = .idle
        return wasHolding ? .endHoldFastForward : .none
    }
}

enum PlayerKeyboardShortcutPolicy {
    static let playbackRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    static let seekStepSeconds: TimeInterval = 10
    static let volumeStep: Float = 0.0625
    static let keyboardHUDNotification = Notification.Name("SwiftPili.PlayerKeyboardHUD")
    static let fullscreenHostDidDismissNotification = Notification.Name("SwiftPili.PlayerFullscreenHostDidDismiss")

    enum EscapeAction: Equatable, Sendable {
        case resignTextInput
        case dismissDanmakuComposer
        case dismissDanmakuPopover
        case exitFullscreen
        case collapsePortraitImmersive
        case navigateBack
    }

    @MainActor
    static func isTextInputResponder(_ responder: AnyObject?) -> Bool {
        guard let responder else { return false }
        if responder is UITextInput
            || responder is UITextField
            || responder is UITextView
            || responder is UISearchBar {
            return true
        }
        if let view = responder as? UIView {
            var ancestor = view.superview
            while let current = ancestor {
                if current is UITextField
                    || current is UITextView
                    || current is UISearchBar {
                    return true
                }
                ancestor = current.superview
            }
        }
        return false
    }

    @MainActor
    static func firstResponders(in window: UIWindow) -> [UIResponder] {
        var found: [UIResponder] = []
        if window.isFirstResponder {
            found.append(window)
        }
        collectFirstResponders(in: window, into: &found)
        if let root = window.rootViewController {
            collectFirstResponders(in: root, into: &found)
        }
        return found
    }

    @MainActor
    static func hasActiveTextInputResponder(in windows: [UIWindow]) -> Bool {
        for window in windows {
            for responder in firstResponders(in: window) where isTextInputResponder(responder) {
                return true
            }
        }
        return false
    }

    @MainActor
    static func hasActiveTextInputResponder(in scene: UIWindowScene?) -> Bool {
        hasActiveTextInputResponder(in: candidateWindows(in: scene))
    }

    @MainActor
    static func resignAllTextInputResponders(in scene: UIWindowScene?) {
        let windows = candidateWindows(in: scene)
        for window in windows {
            window.endEditing(true)
        }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        for window in windows {
            for responder in firstResponders(in: window) where isTextInputResponder(responder) {
                responder.resignFirstResponder()
            }
        }
    }

    static func clampedSeekTarget(
        currentTime: TimeInterval,
        delta: TimeInterval,
        duration: TimeInterval,
        isSeekable: Bool,
        isPlaybackEnded: Bool = false
    ) -> TimeInterval? {
        if delta > 0, isPlaybackEnded {
            return nil
        }
        guard isSeekable,
              currentTime.isFinite,
              delta.isFinite,
              duration.isFinite,
              duration > 0 else {
            return nil
        }
        return min(max(currentTime + delta, 0), duration)
    }

    static func steppedPlaybackRate(
        from current: Float,
        deltaSteps: Int,
        supportsPlaybackRate: Bool
    ) -> Float? {
        guard supportsPlaybackRate, current.isFinite, deltaSteps != 0 else { return nil }
        let epsilon: Float = 0.001
        if deltaSteps > 0 {
            let next = playbackRates.first { $0 > current + epsilon } ?? playbackRates.last
            guard let next else { return nil }
            let targetIndex = min(
                (playbackRates.firstIndex(of: next) ?? 0) + max(0, deltaSteps - 1),
                playbackRates.count - 1
            )
            return playbackRates[targetIndex]
        } else {
            let prev = playbackRates.last { $0 < current - epsilon } ?? playbackRates.first
            guard let prev else { return nil }
            let targetIndex = max(
                (playbackRates.firstIndex(of: prev) ?? 0) - max(0, (-deltaSteps) - 1),
                0
            )
            return playbackRates[targetIndex]
        }
    }

    static func clampedVolume(current: Float, delta: Float) -> Float {
        guard current.isFinite, delta.isFinite else { return min(max(current, 0), 1) }
        return min(max(current + delta, 0), 1)
    }

    static func escapeAction(
        hasActiveTextInput: Bool,
        hasFullscreenDanmakuComposer: Bool = false,
        hasDanmakuTapPopover: Bool = false,
        isFullscreen: Bool,
        isInlinePortraitImmersive: Bool
    ) -> EscapeAction {
        if hasActiveTextInput { return .resignTextInput }
        if hasFullscreenDanmakuComposer { return .dismissDanmakuComposer }
        if hasDanmakuTapPopover { return .dismissDanmakuPopover }
        if isFullscreen { return .exitFullscreen }
        if isInlinePortraitImmersive { return .collapsePortraitImmersive }
        return .navigateBack
    }

    @MainActor
    private static func candidateWindows(in scene: UIWindowScene?) -> [UIWindow] {
        if let scene {
            return scene.windows
        }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
    }

    @MainActor
    private static func collectFirstResponders(in view: UIView, into result: inout [UIResponder]) {
        for subview in view.subviews {
            if subview.isFirstResponder {
                result.append(subview)
            }
            if !subview.subviews.isEmpty {
                collectFirstResponders(in: subview, into: &result)
            }
        }
    }

    @MainActor
    private static func collectFirstResponders(
        in controller: UIViewController,
        into result: inout [UIResponder]
    ) {
        if controller.isFirstResponder {
            result.append(controller)
        }
        for child in controller.children {
            collectFirstResponders(in: child, into: &result)
        }
        if let presented = controller.presentedViewController, !presented.isBeingDismissed {
            collectFirstResponders(in: presented, into: &result)
        }
    }
}

@MainActor
private enum PlayerKeyboardCommandsRegistry {
    private struct WeakHost {
        weak var value: PlayerKeyboardCommandsViewController?
    }

    private static var hosts: [WeakHost] = []

    static func register(_ host: PlayerKeyboardCommandsViewController) {
        hosts.removeAll { $0.value == nil || $0.value === host }
        hosts.append(WeakHost(value: host))
    }

    static func unregister(_ host: PlayerKeyboardCommandsViewController) {
        hosts.removeAll { $0.value == nil || $0.value === host }
    }

    static func activeHost(for ancestor: UIViewController) -> PlayerKeyboardCommandsViewController? {
        hosts.removeAll { $0.value == nil }
        if let direct = hosts.last(where: {
            guard let host = $0.value else { return false }
            return host.matchesAncestorHost(ancestor) && host.canHandleEscapeFromAncestor
        })?.value {
            return direct
        }
        let scene = ancestor.viewIfLoaded?.window?.windowScene
        return hosts.last(where: {
            guard let host = $0.value else { return false }
            return host.viewIfLoaded?.window?.windowScene === scene && host.canHandleEscapeFromAncestor
        })?.value
    }
}

extension UIViewController {
    @objc fileprivate func swiftPili_handleAncestorEscapeKeyCommand(_ sender: Any?) {
        if let host = PlayerKeyboardCommandsRegistry.activeHost(for: self) {
            host.performEscapeFromAncestor()
            return
        }
        let scene = viewIfLoaded?.window?.windowScene
        if PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene) {
            PlayerKeyboardShortcutPolicy.resignAllTextInputResponders(in: scene)
        }
    }
}

@MainActor
final class PlayerKeyboardCommandsViewController: UIViewController {
    enum Scope {
        case inline
        case fullscreen
    }

    private let scope: Scope
    private var context: PlayerScreenPresentationContext?
    private weak var coordinator: AppCoordinator?
    private var isFullscreenPresentationActive: Bool
    private var pageNavigationActions: PlayerPageNavigationActions?

    private lazy var cachedKeyCommands: [UIKeyCommand] = buildKeyCommands()
    private lazy var ancestorEscapeCommand: UIKeyCommand = {
        let command = UIKeyCommand(
            input: UIKeyCommand.inputEscape,
            modifierFlags: [],
            action: #selector(UIViewController.swiftPili_handleAncestorEscapeKeyCommand(_:))
        )
        command.wantsPriorityOverSystemBehavior = true
        return command
    }()

    private weak var ancestorEscapeHost: UIViewController?
    private var rightArrowStateMachine = PlayerRightArrowPressStateMachine()
    private var rightArrowHoldTask: Task<Void, Never>?
    private var focusRecoveryTask: Task<Void, Never>?
    private nonisolated(unsafe) var focusObserverTokens: [NSObjectProtocol] = []

    private static let singleKeyPlaybackActions: Set<Selector> = [
        #selector(handleTogglePlayPause),
        #selector(handleSeekBackward),
        #selector(handleVolumeUp),
        #selector(handleVolumeDown),
        #selector(handleToggleFullscreen),
        #selector(handleToggleDanmaku),
        #selector(handleToggleMute),
        #selector(handlePreviousItem),
        #selector(handleNextItem),
        #selector(handleDecreaseSpeed),
        #selector(handleIncreaseSpeed),
    ]

    private static let allCommandActions: Set<Selector> =
        singleKeyPlaybackActions.union([#selector(handleEscape)])

    init(
        scope: Scope,
        context: PlayerScreenPresentationContext?,
        coordinator: AppCoordinator?,
        isFullscreenPresentationActive: Bool = false,
        pageNavigationActions: PlayerPageNavigationActions? = nil
    ) {
        self.scope = scope
        self.context = context
        self.coordinator = coordinator
        self.isFullscreenPresentationActive = isFullscreenPresentationActive
        self.pageNavigationActions = pageNavigationActions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PlayerKeyboardCommandsViewController is created in code only")
    }

    deinit {
        for token in focusObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        focusObserverTokens.removeAll()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.frame = .zero
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PlayerKeyboardCommandsRegistry.register(self)
        startObservingFocusRecovery()
        syncAncestorEscapeAttachment()
        syncFirstResponderIfEligible()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelRightArrowHoldIfNeeded()
        cancelFocusRecoveryMonitor()
        detachAncestorEscapeCommand()
        stopObservingFocusRecovery()
        PlayerKeyboardCommandsRegistry.unregister(self)
        if isFirstResponder {
            resignFirstResponder()
        }
    }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        if parent == nil {
            cancelRightArrowHoldIfNeeded()
            cancelFocusRecoveryMonitor()
            detachAncestorEscapeCommand()
            stopObservingFocusRecovery()
            PlayerKeyboardCommandsRegistry.unregister(self)
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil, viewIfLoaded?.window != nil {
            PlayerKeyboardCommandsRegistry.register(self)
            startObservingFocusRecovery()
            syncAncestorEscapeAttachment()
            scheduleFocusRecovery()
        }
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        cancelRightArrowHoldIfNeeded()
        let resigned = super.resignFirstResponder()
        if resigned, viewIfLoaded?.window != nil, isEligibleIgnoringModal {
            startFocusRecoveryMonitorIfNeeded()
        }
        return resigned
    }

    func update(
        context: PlayerScreenPresentationContext?,
        coordinator: AppCoordinator?,
        isFullscreenPresentationActive: Bool,
        pageNavigationActions: PlayerPageNavigationActions? = nil
    ) {
        let wasFullscreenPresentationActive = self.isFullscreenPresentationActive
        self.context = context
        self.coordinator = coordinator
        self.isFullscreenPresentationActive = isFullscreenPresentationActive
        self.pageNavigationActions = pageNavigationActions

        syncAncestorEscapeAttachment()

        if !isHostActive {
            cancelRightArrowHoldIfNeeded()
            if isFirstResponder {
                resignFirstResponder()
            }
            if isEligibleIgnoringModal {
                startFocusRecoveryMonitorIfNeeded()
            } else {
                cancelFocusRecoveryMonitor()
            }
            return
        }
        if wasFullscreenPresentationActive && !isFullscreenPresentationActive {
            scheduleFocusRecovery()
        } else {
            syncFirstResponderIfEligible()
        }
    }

    func activateForFullscreenPresentation() {
        PlayerKeyboardCommandsRegistry.register(self)
        startObservingFocusRecovery()
        syncAncestorEscapeAttachment()
        syncFirstResponderIfEligible()
        scheduleFocusRecovery()
    }

    func matchesAncestorHost(_ ancestor: UIViewController) -> Bool {
        ancestorEscapeHost === ancestor
    }

    var canHandleEscapeFromAncestor: Bool {
        isHostActive
    }

    func performEscapeFromAncestor() {
        handleEscape()
        scheduleFocusRecovery()
    }

    func handlesCommandAction(_ action: Selector) -> Bool {
        Self.allCommandActions.contains(action)
    }

    func consumeAncestorPressesBegan(_ presses: Set<UIPress>) -> Set<UIPress> {
        guard isHostActive else { return presses }
        let scene = viewIfLoaded?.window?.windowScene
        guard !PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene) else {
            return presses
        }
        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press) {
                handleRightArrowKeyDown()
            } else {
                unhandled.insert(press)
            }
        }
        return unhandled
    }

    func consumeAncestorPressesEnded(_ presses: Set<UIPress>) -> Set<UIPress> {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press), rightArrowStateMachine.isPressed {
                handleRightArrowKeyUp()
            } else {
                unhandled.insert(press)
            }
        }
        return unhandled
    }

    func consumeAncestorPressesCancelled(_ presses: Set<UIPress>) -> Set<UIPress> {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press), rightArrowStateMachine.isPressed {
                cancelRightArrowHoldIfNeeded()
            } else {
                unhandled.insert(press)
            }
        }
        return unhandled
    }

    override var canBecomeFirstResponder: Bool {
        isHostActive
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isHostActive else { return [] }
        return cachedKeyCommands
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard Self.allCommandActions.contains(action) else {
            return super.canPerformAction(action, withSender: sender)
        }
        guard isHostActive else { return false }

        let scene = viewIfLoaded?.window?.windowScene
        let hasTextInput = PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene)

        if Self.singleKeyPlaybackActions.contains(action), hasTextInput {
            return false
        }

        let player = PlayerViewModel.shared
        switch action {
        case #selector(handleTogglePlayPause):
            return true
        case #selector(handleSeekBackward):
            return player.mode.isSeekable && player.duration > 0
        case #selector(handleVolumeUp), #selector(handleVolumeDown):
            return true
        case #selector(handleToggleFullscreen):
            return true
        case #selector(handleToggleDanmaku):
            return player.supportsDanmakuControls
        case #selector(handleToggleMute):
            return true
        case #selector(handlePreviousItem):
            return player.onPreviousEpisode != nil || player.playbackQueue?.hasPrevious == true
        case #selector(handleNextItem):
            return player.onNextEpisode != nil || player.playbackQueue?.hasNext == true
        case #selector(handleDecreaseSpeed), #selector(handleIncreaseSpeed):
            return player.mode.supportsPlaybackRate
        case #selector(handleEscape):
            return true
        default:
            return false
        }
    }

    // MARK: - Right Arrow Press Handling (Tap +10s vs Hold 2x)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isHostActive else {
            super.pressesBegan(presses, with: event)
            return
        }
        let scene = viewIfLoaded?.window?.windowScene
        guard !PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene) else {
            super.pressesBegan(presses, with: event)
            return
        }

        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press) {
                handleRightArrowKeyDown()
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press), rightArrowStateMachine.isPressed {
                handleRightArrowKeyUp()
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if Self.isUnmodifiedRightArrow(press), rightArrowStateMachine.isPressed {
                cancelRightArrowHoldIfNeeded()
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    private static func isUnmodifiedRightArrow(_ press: UIPress) -> Bool {
        guard let key = press.key,
              key.keyCode == .keyboardRightArrow else {
            return false
        }
        let disallowedModifiers: UIKeyModifierFlags = [.command, .control, .alternate, .shift]
        return key.modifierFlags.intersection(disallowedModifiers).isEmpty
    }

    private func handleRightArrowKeyDown() {
        let player = PlayerViewModel.shared
        let canSeekForward = player.mode.isSeekable && player.duration > 0 && !player.playbackEnded
        let canHoldFastForward = player.supportsHoldFastForward && player.isPlaying && !player.playbackEnded
        let now = ProcessInfo.processInfo.systemUptime
        let action = rightArrowStateMachine.keyDown(
            at: now,
            canSeekForward: canSeekForward,
            canHoldFastForward: canHoldFastForward
        )
        if case .scheduleHoldTimer(let delay) = action {
            let expectedGeneration = rightArrowStateMachine.generation
            rightArrowHoldTask?.cancel()
            rightArrowHoldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.handleRightArrowHoldTimerFired(generation: expectedGeneration)
            }
        }
    }

    private func handleRightArrowHoldTimerFired(generation: UInt64) {
        rightArrowHoldTask = nil
        guard isHostActive else {
            cancelRightArrowHoldIfNeeded()
            return
        }
        let scene = viewIfLoaded?.window?.windowScene
        guard !PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene) else {
            cancelRightArrowHoldIfNeeded()
            return
        }
        let player = PlayerViewModel.shared
        let canHoldFastForward = player.supportsHoldFastForward && player.isPlaying && !player.playbackEnded
        let action = rightArrowStateMachine.holdTimerFired(
            generation: generation,
            canHoldFastForward: canHoldFastForward
        )
        if action == .beginHoldFastForward {
            player.beginHoldFastForward()
        }
    }

    private func handleRightArrowKeyUp() {
        rightArrowHoldTask?.cancel()
        rightArrowHoldTask = nil
        let player = PlayerViewModel.shared
        let canSeekForward = isHostActive
            && player.mode.isSeekable
            && player.duration > 0
            && !player.playbackEnded
        let now = ProcessInfo.processInfo.systemUptime
        let action = rightArrowStateMachine.keyUp(at: now, canSeekForward: canSeekForward)
        switch action {
        case .seekForward:
            seek(by: PlayerKeyboardShortcutPolicy.seekStepSeconds)
        case .endHoldFastForward:
            player.endHoldFastForward()
        default:
            break
        }
    }

    private func cancelRightArrowHoldIfNeeded() {
        rightArrowHoldTask?.cancel()
        rightArrowHoldTask = nil
        let action = rightArrowStateMachine.cancel()
        if action == .endHoldFastForward {
            PlayerViewModel.shared.endHoldFastForward()
        }
    }

    // MARK: - Active checks & Focus Recovery

    private var isEligibleIgnoringModal: Bool {
        guard viewIfLoaded?.window != nil else { return false }
        switch scope {
        case .inline:
            guard !isFullscreenPresentationActive,
                  let context,
                  coordinator?.isActivePlayerRoute(context.route, position: context.position) == true
            else {
                return false
            }
            return true
        case .fullscreen:
            guard PlayerViewModel.shared.isFullscreen,
                  let parent,
                  !parent.isBeingDismissed else {
                return false
            }
            return true
        }
    }

    private var isHostActive: Bool {
        guard isEligibleIgnoringModal else { return false }
        switch scope {
        case .inline:
            return !hasCoveringModalPresentation
        case .fullscreen:
            guard let parent else { return false }
            return !Self.hasPresentedModal(in: parent)
        }
    }

    private var hasCoveringModalPresentation: Bool {
        var root: UIViewController = self
        while let parent = root.parent {
            root = parent
        }
        return Self.hasPresentedModal(in: root)
    }

    private static func hasPresentedModal(in controller: UIViewController) -> Bool {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed {
            return true
        }
        for child in controller.children {
            if hasPresentedModal(in: child) {
                return true
            }
        }
        return false
    }

    private func syncAncestorEscapeAttachment() {
        guard isEligibleIgnoringModal,
              let targetHost = parent,
              !(targetHost is PlayerFullscreenHostController) else {
            detachAncestorEscapeCommand()
            return
        }
        if ancestorEscapeHost === targetHost { return }
        detachAncestorEscapeCommand()
        targetHost.addKeyCommand(ancestorEscapeCommand)
        ancestorEscapeHost = targetHost
    }

    private func detachAncestorEscapeCommand() {
        if let host = ancestorEscapeHost {
            host.removeKeyCommand(ancestorEscapeCommand)
            ancestorEscapeHost = nil
        }
    }

    private func startObservingFocusRecovery() {
        guard focusObserverTokens.isEmpty else { return }
        let center = NotificationCenter.default
        let recoveryNotifications: [Notification.Name] = [
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification,
            UIResponder.keyboardDidHideNotification,
            UIWindow.didBecomeKeyNotification,
            UIApplication.didBecomeActiveNotification,
            PlayerKeyboardShortcutPolicy.fullscreenHostDidDismissNotification,
        ]
        for name in recoveryNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleFocusRecovery()
                }
            }
            focusObserverTokens.append(token)
        }
        let deactivateNotifications: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
        ]
        for name in deactivateNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.cancelRightArrowHoldIfNeeded()
                }
            }
            focusObserverTokens.append(token)
        }
    }

    private func stopObservingFocusRecovery() {
        for token in focusObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        focusObserverTokens.removeAll()
    }

    func scheduleFocusRecovery() {
        guard viewIfLoaded?.window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.syncAncestorEscapeAttachment()
                if self.isHostActive {
                    self.syncFirstResponderIfEligible()
                }
                if !self.isFirstResponder, self.isEligibleIgnoringModal {
                    self.startFocusRecoveryMonitorIfNeeded()
                }
            }
        }
    }

    private func startFocusRecoveryMonitorIfNeeded() {
        guard focusRecoveryTask == nil, isEligibleIgnoringModal else { return }
        focusRecoveryTask = Task { @MainActor [weak self] in
            defer { self?.focusRecoveryTask = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self else { return }
                guard self.isEligibleIgnoringModal,
                      let window = self.viewIfLoaded?.window else {
                    return
                }
                if self.isFirstResponder {
                    return
                }
                if PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: window.windowScene) {
                    // Text editing notifications will trigger scheduleFocusRecovery when editing ends.
                    return
                }
                if self.isHostActive, window.isKeyWindow {
                    self.syncFirstResponderIfEligible()
                    if self.isFirstResponder {
                        return
                    }
                }
            }
        }
    }

    private func cancelFocusRecoveryMonitor() {
        focusRecoveryTask?.cancel()
        focusRecoveryTask = nil
    }

    private func syncFirstResponderIfEligible() {
        guard isHostActive,
              let window = viewIfLoaded?.window,
              window.isKeyWindow,
              !isFirstResponder else {
            return
        }
        guard !PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: window.windowScene) else {
            return
        }
        becomeFirstResponder()
    }

    // MARK: - Key Command Definitions

    private func buildKeyCommands() -> [UIKeyCommand] {
        [
            makeCommand(
                title: String(localized: "Play / Pause"),
                input: " ",
                action: #selector(handleTogglePlayPause)
            ),
            makeCommand(
                title: String(localized: "Rewind 10s"),
                input: UIKeyCommand.inputLeftArrow,
                action: #selector(handleSeekBackward),
                wantsPriorityOverSystemBehavior: true
            ),
            makeCommand(
                title: String(localized: "Volume Up"),
                input: UIKeyCommand.inputUpArrow,
                action: #selector(handleVolumeUp),
                wantsPriorityOverSystemBehavior: true
            ),
            makeCommand(
                title: String(localized: "Volume Down"),
                input: UIKeyCommand.inputDownArrow,
                action: #selector(handleVolumeDown),
                wantsPriorityOverSystemBehavior: true
            ),
            makeCommand(
                title: String(localized: "Toggle Fullscreen"),
                input: "f",
                action: #selector(handleToggleFullscreen)
            ),
            makeCommand(
                title: String(localized: "Toggle Danmaku"),
                input: "d",
                action: #selector(handleToggleDanmaku)
            ),
            makeCommand(
                title: String(localized: "Mute / Unmute"),
                input: "m",
                action: #selector(handleToggleMute)
            ),
            makeCommand(
                title: String(localized: "Previous Episode"),
                input: "[",
                action: #selector(handlePreviousItem)
            ),
            makeCommand(
                title: String(localized: "Next Episode"),
                input: "]",
                action: #selector(handleNextItem)
            ),
            makeCommand(
                title: String(localized: "Decrease Speed"),
                input: "<",
                action: #selector(handleDecreaseSpeed)
            ),
            makeHiddenCommand(
                input: ",",
                modifierFlags: .shift,
                action: #selector(handleDecreaseSpeed)
            ),
            makeCommand(
                title: String(localized: "Increase Speed"),
                input: ">",
                action: #selector(handleIncreaseSpeed)
            ),
            makeHiddenCommand(
                input: ".",
                modifierFlags: .shift,
                action: #selector(handleIncreaseSpeed)
            ),
            makeCommand(
                title: String(localized: "Back / Exit Fullscreen"),
                input: UIKeyCommand.inputEscape,
                action: #selector(handleEscape),
                wantsPriorityOverSystemBehavior: true
            ),
        ]
    }

    private func makeCommand(
        title: String,
        input: String,
        modifierFlags: UIKeyModifierFlags = [],
        action: Selector,
        wantsPriorityOverSystemBehavior: Bool = false
    ) -> UIKeyCommand {
        let command = UIKeyCommand(
            title: title,
            action: action,
            input: input,
            modifierFlags: modifierFlags
        )
        command.discoverabilityTitle = title
        command.wantsPriorityOverSystemBehavior = wantsPriorityOverSystemBehavior
        return command
    }

    private func makeHiddenCommand(
        input: String,
        modifierFlags: UIKeyModifierFlags,
        action: Selector
    ) -> UIKeyCommand {
        let command = UIKeyCommand(
            input: input,
            modifierFlags: modifierFlags,
            action: action
        )
        command.wantsPriorityOverSystemBehavior = false
        return command
    }

    // MARK: - Actions

    private static func postKeyboardHUD(_ userInfo: [AnyHashable: Any]) {
        NotificationCenter.default.post(
            name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification,
            object: nil,
            userInfo: userInfo
        )
    }

    @objc private func handleTogglePlayPause() {
        PlayerViewModel.shared.togglePlayPause()
    }

    @objc private func handleSeekBackward() {
        seek(by: -PlayerKeyboardShortcutPolicy.seekStepSeconds)
    }

    private func seek(by delta: TimeInterval) {
        let player = PlayerViewModel.shared
        guard let target = PlayerKeyboardShortcutPolicy.clampedSeekTarget(
            currentTime: player.displayTime,
            delta: delta,
            duration: player.duration,
            isSeekable: player.mode.isSeekable,
            isPlaybackEnded: player.playbackEnded
        ) else {
            return
        }
        player.seek(to: target)
        Self.postKeyboardHUD([
            "kind": "seek",
            "delta": Double(delta),
            "target": Double(target),
        ])
    }

    @objc private func handleVolumeUp() {
        adjustVolume(by: PlayerKeyboardShortcutPolicy.volumeStep)
    }

    @objc private func handleVolumeDown() {
        adjustVolume(by: -PlayerKeyboardShortcutPolicy.volumeStep)
    }

    private func adjustVolume(by delta: Float) {
        let player = PlayerViewModel.shared
        if delta > 0, player.muteAuthority.holds(.userMute) {
            player.setMute(.userMute, false)
        }
        let next = SystemVolumeController.shared.stepVolume(by: delta)
        Self.postKeyboardHUD([
            "kind": "volume",
            "value": Double(next),
        ])
    }

    @objc private func handleToggleFullscreen() {
        let player = PlayerViewModel.shared
        player.requestFullscreenTransition(target: !player.isFullscreen, source: .button)
    }

    @objc private func handleToggleDanmaku() {
        let player = PlayerViewModel.shared
        guard player.supportsDanmakuControls else { return }
        let next = !DanmakuFeatureGate.isEnabled()
        UserDefaults.standard.set(next, forKey: DanmakuFeatureGate.defaultsKey)
    }

    @objc private func handleToggleMute() {
        let player = PlayerViewModel.shared
        let next = !player.muteAuthority.holds(.userMute)
        player.setMute(.userMute, next)
        Self.postKeyboardHUD([
            "kind": "mute",
            "isMuted": next,
        ])
    }

    @objc private func handlePreviousItem() {
        let player = PlayerViewModel.shared
        if !player.playPreviousInQueue() {
            player.onPreviousEpisode?()
        }
    }

    @objc private func handleNextItem() {
        let player = PlayerViewModel.shared
        if !player.playNextInQueue() {
            player.onNextEpisode?()
        }
    }

    @objc private func handleDecreaseSpeed() {
        stepPlaybackRate(by: -1)
    }

    @objc private func handleIncreaseSpeed() {
        stepPlaybackRate(by: 1)
    }

    private func stepPlaybackRate(by deltaSteps: Int) {
        let player = PlayerViewModel.shared
        guard let nextRate = PlayerKeyboardShortcutPolicy.steppedPlaybackRate(
            from: player.playbackRate,
            deltaSteps: deltaSteps,
            supportsPlaybackRate: player.mode.supportsPlaybackRate
        ) else {
            return
        }
        if abs(nextRate - player.playbackRate) > 0.001 {
            player.setRate(nextRate, flushPipeline: true)
        }
    }

    @objc private func handleEscape() {
        let scene = viewIfLoaded?.window?.windowScene
        let player = PlayerViewModel.shared
        let action = PlayerKeyboardShortcutPolicy.escapeAction(
            hasActiveTextInput: PlayerKeyboardShortcutPolicy.hasActiveTextInputResponder(in: scene),
            hasFullscreenDanmakuComposer: player.fullscreenDanmakuComposerPresented,
            hasDanmakuTapPopover: DanmakuTapCoordinator.shared.selectedBullet != nil,
            isFullscreen: player.isFullscreen,
            isInlinePortraitImmersive: player.isInlinePortraitImmersiveActive
        )
        switch action {
        case .resignTextInput:
            PlayerKeyboardShortcutPolicy.resignAllTextInputResponders(in: scene)
            scheduleFocusRecovery()
        case .dismissDanmakuComposer:
            player.fullscreenDanmakuComposerPresented = false
            scheduleFocusRecovery()
        case .dismissDanmakuPopover:
            DanmakuTapCoordinator.shared.dismiss()
            scheduleFocusRecovery()
        case .exitFullscreen:
            player.exitFullscreen()
        case .collapsePortraitImmersive:
            player.requestFullscreenTransition(target: false, source: .button)
        case .navigateBack:
            if let pageNavigationActions {
                pageNavigationActions.onBack()
            } else {
                coordinator?.goBack()
            }
        }
    }
}

struct PlayerKeyboardCommandsHostMount: UIViewControllerRepresentable {
    let presentationContext: PlayerScreenPresentationContext?
    let coordinator: AppCoordinator
    let isFullscreenPresentationActive: Bool
    var pageNavigationActions: PlayerPageNavigationActions? = nil

    func makeUIViewController(context _: Context) -> PlayerKeyboardCommandsViewController {
        PlayerKeyboardCommandsViewController(
            scope: .inline,
            context: presentationContext,
            coordinator: coordinator,
            isFullscreenPresentationActive: isFullscreenPresentationActive,
            pageNavigationActions: pageNavigationActions
        )
    }

    func updateUIViewController(
        _ controller: PlayerKeyboardCommandsViewController,
        context _: Context
    ) {
        controller.update(
            context: presentationContext,
            coordinator: coordinator,
            isFullscreenPresentationActive: isFullscreenPresentationActive,
            pageNavigationActions: pageNavigationActions
        )
    }
}

struct PlayerKeyboardCommandsHost: View {
    let context: PlayerScreenPresentationContext?
    let coordinator: AppCoordinator
    let isFullscreenPresentationActive: Bool
    var pageNavigationActions: PlayerPageNavigationActions? = nil

    var body: some View {
        PlayerKeyboardCommandsHostMount(
            presentationContext: context,
            coordinator: coordinator,
            isFullscreenPresentationActive: isFullscreenPresentationActive,
            pageNavigationActions: pageNavigationActions
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }
}

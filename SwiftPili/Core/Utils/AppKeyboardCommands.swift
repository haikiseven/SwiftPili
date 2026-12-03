import Combine
import Observation
import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted when the user triggers the Refresh (`⌘R`) hardware keyboard shortcut.
    static let appKeyboardRefreshRequested = Notification.Name("SwiftPili.AppKeyboardRefreshRequested")

    /// Posted when the user triggers Open Search (`⌘K` / `⌘F`) so an active SearchView can focus its field.
    static let appKeyboardFocusSearchRequested = Notification.Name("SwiftPili.AppKeyboardFocusSearchRequested")
}

/// Global hardware keyboard actions dispatched from `AppKeyboardCommands`.
enum AppKeyboardAction: Equatable, Hashable, Sendable {
    case selectTab(Int)
    case openSearch
    case refreshCurrent
    case navigateBack
    case togglePlayPause
    case seekBackward
    case seekForward
    case toggleFullscreen
    case toggleDanmaku
    case toggleMute

    /// Unmodified single-key playback shortcuts that must never hijack text editing.
    var isSingleKeyPlaybackAction: Bool {
        switch self {
        case .togglePlayPause, .seekBackward, .seekForward,
             .toggleFullscreen, .toggleDanmaku, .toggleMute:
            true
        case .selectTab, .openSearch, .refreshCurrent, .navigateBack:
            false
        }
    }

    var isPlaybackAction: Bool {
        isSingleKeyPlaybackAction
    }

    var isNavigationAction: Bool {
        !isSingleKeyPlaybackAction
    }

    /// Maps 1-based hardware keyboard tab shortcut indices (`⌘1`–`⌘5`) to `AppTab`.
    static func tab(forShortcutIndex index: Int) -> AppTab? {
        switch index {
        case 1: .home
        case 2: .dynamics
        case 3: .live
        case 4: .mine
        case 5: .search
        default: nil
        }
    }

    /// Maps an `AppTab` back to its 1-based shortcut index (`1`–`5`).
    static func shortcutIndex(for tab: AppTab) -> Int {
        switch tab {
        case .home: 1
        case .dynamics: 2
        case .live: 3
        case .mine: 4
        case .search: 5
        }
    }

    /// Pure gating policy determining whether `action` may be dispatched given text-input and player state.
    static func shouldDispatch(
        _ action: AppKeyboardAction,
        isTextInputActive: Bool,
        hasActivePlayer: Bool = true
    ) -> Bool {
        if action.isSingleKeyPlaybackAction {
            return !isTextInputActive && hasActivePlayer
        }
        return true
    }
}

/// Main-actor command bus decoupling SwiftUI `Commands` from the active view hierarchy.
/// Uses O(1) notification-tracked text-input state and avoids `@Observable` root scene invalidations
/// so keyboard animations, sheets, and detail transitions never drop frames on the main thread.
@MainActor
final class AppKeyboardCommandBus {
    static let shared = AppKeyboardCommandBus()

    let actions = PassthroughSubject<AppKeyboardAction, Never>()

    private let textInputActiveProvider: (@MainActor () -> Bool)?
    private nonisolated(unsafe) var textInputObserverTokens: [NSObjectProtocol] = []
    private(set) var activePlayerIDs: Set<UUID> = []
    private weak var activeTextInputResponder: AnyObject?

    init(
        textInputActiveProvider: (@MainActor () -> Bool)? = nil,
        observeSystemNotifications: Bool = true
    ) {
        self.textInputActiveProvider = textInputActiveProvider
        if observeSystemNotifications {
            startObservingTextInputNotifications()
        }
    }

    deinit {
        for token in textInputObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        textInputObserverTokens.removeAll()
    }

    var hasActivePlayer: Bool {
        !activePlayerIDs.isEmpty
    }

    /// Returns `true` when any `UITextInput` / `UITextField` / `UITextView` / `UISearchBar` is first responder.
    var isTextInputActive: Bool {
        if let textInputActiveProvider {
            return textInputActiveProvider()
        }
        if let responder = activeTextInputResponder as? UIResponder, responder.isFirstResponder {
            return true
        }
        return false
    }

    /// Whether unmodified playback commands (`Space`, `←`, `→`, `F`, `D`, `M`) should be enabled.
    var allowsSingleKeyPlaybackShortcuts: Bool {
        hasActivePlayer && !isTextInputActive
    }

    func registerActivePlayer(_ id: UUID) {
        activePlayerIDs.insert(id)
    }

    func unregisterActivePlayer(_ id: UUID) {
        activePlayerIDs.remove(id)
    }

    func noteTextInputEnvironmentChanged() {
        if let responder = activeTextInputResponder as? UIResponder, !responder.isFirstResponder {
            activeTextInputResponder = nil
        }
    }

    @discardableResult
    func dispatch(_ action: AppKeyboardAction) -> Bool {
        guard AppKeyboardAction.shouldDispatch(
            action,
            isTextInputActive: isTextInputActive,
            hasActivePlayer: hasActivePlayer
        ) else {
            return false
        }
        actions.send(action)
        return true
    }

    // MARK: - First Responder Text Input Detection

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

    static func hasActiveTextInputResponder(in windows: [UIWindow]? = nil) -> Bool {
        if let responder = shared.activeTextInputResponder as? UIResponder, responder.isFirstResponder {
            return true
        }
        return false
    }

    private func startObservingTextInputNotifications() {
        let center = NotificationCenter.default
        let beginNames: [Notification.Name] = [
            UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification,
        ]
        for name in beginNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                nonisolated(unsafe) let obj = notification.object as AnyObject?
                MainActor.assumeIsolated {
                    self?.activeTextInputResponder = obj
                }
            }
            textInputObserverTokens.append(token)
        }
        let endNames: [Notification.Name] = [
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification,
        ]
        for name in endNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                nonisolated(unsafe) let obj = notification.object as AnyObject?
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.activeTextInputResponder === obj {
                        self.activeTextInputResponder = nil
                    }
                }
            }
            textInputObserverTokens.append(token)
        }
        let hideToken = center.addObserver(
            forName: UIResponder.keyboardDidHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.noteTextInputEnvironmentChanged()
            }
        }
        textInputObserverTokens.append(hideToken)
    }
}

/// Native iPadOS hardware keyboard commands surfaced in the system `⌘` hold overlay.
struct AppKeyboardCommands: Commands {
    private let bus: AppKeyboardCommandBus

    init(bus: AppKeyboardCommandBus = .shared) {
        self.bus = bus
    }

    var body: some Commands {
        CommandMenu(String(localized: "Navigation")) {
            Button(String(localized: "Home")) {
                bus.dispatch(.selectTab(1))
            }
            .keyboardShortcut("1", modifiers: .command)

            Button(String(localized: "Moments")) {
                bus.dispatch(.selectTab(2))
            }
            .keyboardShortcut("2", modifiers: .command)

            Button(String(localized: "Live")) {
                bus.dispatch(.selectTab(3))
            }
            .keyboardShortcut("3", modifiers: .command)

            Button(String(localized: "Mine")) {
                bus.dispatch(.selectTab(4))
            }
            .keyboardShortcut("4", modifiers: .command)

            Button(String(localized: "Search")) {
                bus.dispatch(.selectTab(5))
            }
            .keyboardShortcut("5", modifiers: .command)

            Divider()

            Button(String(localized: "Open Search")) {
                bus.dispatch(.openSearch)
            }
            .keyboardShortcut("k", modifiers: .command)

            Button(String(localized: "Find")) {
                bus.dispatch(.openSearch)
            }
            .keyboardShortcut("f", modifiers: .command)

            Divider()

            Button(String(localized: "Refresh")) {
                bus.dispatch(.refreshCurrent)
            }
            .keyboardShortcut("r", modifiers: .command)

            Button(String(localized: "Back")) {
                bus.dispatch(.navigateBack)
            }
            .keyboardShortcut("[", modifiers: .command)
        }

        CommandMenu(String(localized: "Playback")) {
            Button(String(localized: "Play / Pause")) {
                bus.dispatch(.togglePlayPause)
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button(String(localized: "Rewind 10s")) {
                bus.dispatch(.seekBackward)
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)

            Button(String(localized: "Forward 10s")) {
                bus.dispatch(.seekForward)
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)

            Divider()

            Button(String(localized: "Toggle Fullscreen")) {
                bus.dispatch(.toggleFullscreen)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Button(String(localized: "Toggle Danmaku")) {
                bus.dispatch(.toggleDanmaku)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Button(String(localized: "Mute / Unmute")) {
                bus.dispatch(.toggleMute)
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}

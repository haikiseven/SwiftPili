import Foundation
import SwiftUI

/// Pure planned playback effect produced by a hardware keyboard shortcut.
enum PlayerKeyboardActionEffect: Equatable, Sendable {
    case none
    case togglePlayPause
    case seek(delta: TimeInterval, target: TimeInterval)
    case setFullscreen(Bool)
    case setDanmakuEnabled(Bool)
    case setUserMute(Bool)
}

/// Resolves and executes global playback keyboard commands against `PlayerViewModel`.
enum PlayerKeyboardShortcutExecutor {
    static func canExecutePlaybackAction(
        isPlayerActive: Bool,
        isTextInputActive: Bool,
        isDanmakuComposerPresented: Bool
    ) -> Bool {
        isPlayerActive && !isTextInputActive && !isDanmakuComposerPresented
    }

    static func resolve(
        action: AppKeyboardAction,
        currentTime: TimeInterval,
        duration: TimeInterval,
        isSeekable: Bool,
        isPlaybackEnded: Bool,
        isFullscreen: Bool,
        supportsDanmakuControls: Bool,
        isDanmakuEnabled: Bool,
        isUserMuted: Bool,
        seekStepSeconds: TimeInterval = PlayerKeyboardShortcutPolicy.seekStepSeconds
    ) -> PlayerKeyboardActionEffect {
        switch action {
        case .togglePlayPause:
            return .togglePlayPause

        case .seekBackward:
            let delta = -abs(seekStepSeconds)
            guard let target = PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: currentTime,
                delta: delta,
                duration: duration,
                isSeekable: isSeekable,
                isPlaybackEnded: isPlaybackEnded
            ) else {
                return .none
            }
            return .seek(delta: delta, target: target)

        case .seekForward:
            let delta = abs(seekStepSeconds)
            guard let target = PlayerKeyboardShortcutPolicy.clampedSeekTarget(
                currentTime: currentTime,
                delta: delta,
                duration: duration,
                isSeekable: isSeekable,
                isPlaybackEnded: isPlaybackEnded
            ) else {
                return .none
            }
            return .seek(delta: delta, target: target)

        case .toggleFullscreen:
            return .setFullscreen(!isFullscreen)

        case .toggleDanmaku:
            guard supportsDanmakuControls else { return .none }
            return .setDanmakuEnabled(!isDanmakuEnabled)

        case .toggleMute:
            return .setUserMute(!isUserMuted)

        case .selectTab, .openSearch, .refreshCurrent, .navigateBack:
            return .none
        }
    }

    @MainActor
    @discardableResult
    static func execute(
        _ action: AppKeyboardAction,
        on player: PlayerViewModel,
        defaults: UserDefaults = .standard
    ) -> PlayerKeyboardActionEffect {
        let effect = resolve(
            action: action,
            currentTime: player.displayTime,
            duration: player.duration,
            isSeekable: player.mode.isSeekable,
            isPlaybackEnded: player.playbackEnded,
            isFullscreen: player.isFullscreen,
            supportsDanmakuControls: player.supportsDanmakuControls,
            isDanmakuEnabled: DanmakuFeatureGate.isEnabled(defaults),
            isUserMuted: player.muteAuthority.holds(.userMute)
        )

        switch effect {
        case .none:
            break
        case .togglePlayPause:
            player.togglePlayPause()
        case .seek(let delta, let target):
            player.seek(to: target)
            NotificationCenter.default.post(
                name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification,
                object: nil,
                userInfo: [
                    "kind": "seek",
                    "delta": Double(delta),
                    "target": Double(target),
                ]
            )
        case .setFullscreen(let targetFullscreen):
            player.requestFullscreenTransition(target: targetFullscreen, source: .button)
        case .setDanmakuEnabled(let enabled):
            defaults.set(enabled, forKey: DanmakuFeatureGate.defaultsKey)
        case .setUserMute(let muted):
            player.setMute(.userMute, muted)
            NotificationCenter.default.post(
                name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification,
                object: nil,
                userInfo: [
                    "kind": "mute",
                    "isMuted": muted,
                ]
            )
        }

        return effect
    }
}

/// Attaches active-player command-bus registration and playback keyboard action handling to `PlayerView`.
struct PlayerKeyboardShortcutsModifier: ViewModifier {
    let isActive: Bool
    private let player: PlayerViewModel
    private let bus: AppKeyboardCommandBus

    @State private var registrationID = UUID()

    init(
        isActive: Bool,
        player: PlayerViewModel = .shared,
        bus: AppKeyboardCommandBus = .shared
    ) {
        self.isActive = isActive
        self.player = player
        self.bus = bus
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                syncRegistration(isActive)
            }
            .onChange(of: isActive) { _, active in
                syncRegistration(active)
            }
            .onDisappear {
                bus.unregisterActivePlayer(registrationID)
            }
            .onReceive(bus.actions) { action in
                guard action.isPlaybackAction,
                      PlayerKeyboardShortcutExecutor.canExecutePlaybackAction(
                        isPlayerActive: isActive,
                        isTextInputActive: bus.isTextInputActive,
                        isDanmakuComposerPresented: player.fullscreenDanmakuComposerPresented
                      ) else {
                    return
                }
                PlayerKeyboardShortcutExecutor.execute(action, on: player)
            }
    }

    private func syncRegistration(_ active: Bool) {
        if active {
            bus.registerActivePlayer(registrationID)
        } else {
            bus.unregisterActivePlayer(registrationID)
        }
    }
}

extension View {
    func playerKeyboardShortcuts(
        isActive: Bool,
        player: PlayerViewModel = .shared,
        bus: AppKeyboardCommandBus = .shared
    ) -> some View {
        modifier(PlayerKeyboardShortcutsModifier(isActive: isActive, player: player, bus: bus))
    }
}

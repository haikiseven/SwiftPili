import SwiftUI

/// Routes global navigation keyboard shortcuts against `AppCoordinator`.
@MainActor
enum AppKeyboardNavigationRouter {
    @discardableResult
    static func handle(
        _ action: AppKeyboardAction,
        coordinator: AppCoordinator,
        isFullscreenActive: () -> Bool = {
            guard let player = PlayerViewModel.existingShared else { return false }
            return player.isFullscreen || player.isFullscreenPresentationActive
        },
        exitFullscreen: () -> Void = {
            PlayerViewModel.existingShared?.exitFullscreen()
        },
        postFocusSearch: () -> Void = {
            NotificationCenter.default.post(name: .appKeyboardFocusSearchRequested, object: nil)
        },
        postRefresh: (AppTab) -> Void = { tab in
            NotificationCenter.default.post(
                name: .appKeyboardRefreshRequested,
                object: nil,
                userInfo: ["tab": tab.sidebarCustomizationID]
            )
        }
    ) -> Bool {
        switch action {
        case .selectTab(let index):
            guard let targetTab = AppKeyboardAction.tab(forShortcutIndex: index) else {
                return false
            }
            if isFullscreenActive() {
                exitFullscreen()
            }
            if coordinator.selectedSidebarRow != nil {
                coordinator.selectedSidebarRow = nil
            } else if coordinator.selectedTab == targetTab {
                coordinator.handleTabReselect(targetTab)
            }
            coordinator.selectedTab = targetTab
            if targetTab == .search {
                postFocusSearch()
            }
            return true

        case .openSearch:
            if isFullscreenActive() {
                exitFullscreen()
            }
            if coordinator.selectedSidebarRow != nil {
                coordinator.selectedSidebarRow = nil
            }
            if coordinator.selectedTab != .search {
                coordinator.selectedTab = .search
            } else if !coordinator.stack(for: .search).isEmpty {
                coordinator.handleTabReselect(.search)
            }
            postFocusSearch()
            return true

        case .refreshCurrent:
            postRefresh(coordinator.selectedTab)
            return true

        case .navigateBack:
            if isFullscreenActive() {
                exitFullscreen()
                return true
            }
            coordinator.goBack()
            return true

        case .togglePlayPause, .seekBackward, .seekForward,
             .toggleFullscreen, .toggleDanmaku, .toggleMute:
            return false
        }
    }
}

/// Root-level modifier that subscribes to `AppKeyboardCommandBus` navigation commands.
struct AppGlobalKeyboardShortcutHandler: ViewModifier {
    @Environment(AppCoordinator.self) private var coordinator

    private let bus: AppKeyboardCommandBus
    private let onRefresh: (@MainActor () -> Void)?

    init(
        bus: AppKeyboardCommandBus = .shared,
        onRefresh: (@MainActor () -> Void)? = nil
    ) {
        self.bus = bus
        self.onRefresh = onRefresh
    }

    func body(content: Content) -> some View {
        content
            .onReceive(bus.actions) { action in
                guard action.isNavigationAction else { return }
                AppKeyboardNavigationRouter.handle(
                    action,
                    coordinator: coordinator,
                    postRefresh: { tab in
                        onRefresh?()
                        NotificationCenter.default.post(
                            name: .appKeyboardRefreshRequested,
                            object: nil,
                            userInfo: ["tab": tab.sidebarCustomizationID]
                        )
                    }
                )
            }
    }
}

extension View {
    func appGlobalKeyboardShortcuts(
        bus: AppKeyboardCommandBus = .shared,
        onRefresh: (@MainActor () -> Void)? = nil
    ) -> some View {
        modifier(AppGlobalKeyboardShortcutHandler(bus: bus, onRefresh: onRefresh))
    }
}

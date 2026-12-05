import SwiftUI
import UIKit

struct VideoNavigationAdmission: Equatable, Sendable {
    private(set) var pendingTarget: VideoID?

    mutating func begin(_ target: VideoID) -> Bool {
        guard pendingTarget == nil else { return false }
        pendingTarget = target
        return true
    }

    mutating func settle(_ target: VideoID) {
        guard pendingTarget == target else { return }
        pendingTarget = nil
    }

    mutating func cancel(_ target: VideoID) {
        guard pendingTarget == target else { return }
        pendingTarget = nil
    }

    mutating func cancel() {
        pendingTarget = nil
    }
}

struct CommentNavigationRequest: Hashable, Sendable {
    let sequence: UInt64
    let anchor: CommentAnchor
}

enum BangumiRouteSurfacePolicy {
    static func isActive(seasonID: Int, topRoute: Route?) -> Bool {
        PlayerScreenRoute(route: topRoute) == .bangumi(seasonID)
    }
}

@MainActor
@Observable
final class AppCoordinator {
    let contentLinks = ContentLinkController()
    @ObservationIgnored var rootLinkContext: ContentLinkContext?
    @ObservationIgnored var activeCoverLinkContext: ContentLinkContext?
    var contentLinkNavigationRevision: UInt64 = 0

    @ObservationIgnored
    private let playbackHookProvider: @MainActor () -> (any NavigationPlaybackHook)?

    init(
        playbackHookProvider: @escaping @MainActor () -> (any NavigationPlaybackHook)? = {
            PlayerViewModel.existingShared
        }
    ) {
        self.playbackHookProvider = playbackHookProvider
    }

    private var routePlayer: (any NavigationPlaybackHook)? {
        playbackHookProvider()
    }

    var selectedTab: AppTab = .home {
        willSet {
            if selectedTab != newValue {
                noteContentLinkNavigationChange()
                if layoutMigrationDepth == 0 {
                    videoNavigationAdmission.cancel()
                }
            }
            guard selectedSidebarRow == nil else { return }
            notifyPlayerRouteChange(to: playerDestination(stack: stack(for: newValue), tab: newValue))
        }
    }

    struct LoginPresentation: Identifiable {
        let id = UUID()
    }

    var loginPresentation: LoginPresentation?

    func presentLogin() {
        loginPresentation = LoginPresentation()
    }

    private var tabStacks: [AppTab: [Route]] = [:] {
        willSet {
            let changed = AppTab.allCases.contains { (tabStacks[$0] ?? []) != (newValue[$0] ?? []) }
            if changed { noteContentLinkNavigationChange() }
            guard selectedSidebarRow == nil else { return }
            let oldActive = tabStacks[selectedTab] ?? []
            let newActive = newValue[selectedTab] ?? []
            guard oldActive != newActive else { return }
            notifyPlayerRouteChange(to: playerDestination(stack: newActive, tab: selectedTab))
        }
        didSet {
            reconcileMiniPlayerMountedOriginAndInlineTargets()
        }
    }

    // MARK: - Sidebar rows

    var selectedSidebarRow: SidebarDestination? {
        willSet {
            if selectedSidebarRow != newValue {
                noteContentLinkNavigationChange()
                if layoutMigrationDepth == 0 {
                    videoNavigationAdmission.cancel()
                }
            }
            let destination = if let row = newValue {
                playerDestination(stack: SidebarDestination.folded(row, rowStack: sidebarRowStack(for: row)),
                                  tab: row.parentTab, sidebarID: row.id)
            } else {
                playerDestination(stack: stack(for: selectedTab), tab: selectedTab)
            }
            notifyPlayerRouteChange(to: destination)
        }
    }

    var sidebarRowStacks: [String: [Route]] = [:] {
        willSet {
            if sidebarRowStacks != newValue { noteContentLinkNavigationChange() }
            guard let row = selectedSidebarRow else { return }
            notifyPlayerRouteChange(to: playerDestination(
                stack: SidebarDestination.folded(row, rowStack: newValue[row.id] ?? []),
                tab: row.parentTab, sidebarID: row.id
            ))
        }
        didSet {
            reconcileMiniPlayerMountedOriginAndInlineTargets()
        }
    }
    @ObservationIgnored
    private var layoutMigrationDepth = 0

    private struct InlineVideoTargetEntry: Equatable {
        let baseVideoID: VideoID
        let liveTarget: VideoRouteTarget
    }

    @ObservationIgnored
    private var inlineVideoTargetsByPosition: [PlayerRoutePosition: InlineVideoTargetEntry] = [:]

    func updateInlineVideoTarget(
        _ liveTarget: VideoRouteTarget?,
        forBaseVideoID baseVideoID: VideoID,
        at position: PlayerRoutePosition?
    ) {
        guard let position else { return }
        if let liveTarget, liveTarget.videoID != baseVideoID {
            inlineVideoTargetsByPosition[position] = InlineVideoTargetEntry(
                baseVideoID: baseVideoID,
                liveTarget: liveTarget.withoutZoom
            )
        } else {
            inlineVideoTargetsByPosition.removeValue(forKey: position)
        }
    }

    func inlineVideoTarget(
        at position: PlayerRoutePosition,
        baseRoute: Route?
    ) -> VideoRouteTarget? {
        guard case .videoDetail(let baseTarget) = baseRoute,
              let entry = inlineVideoTargetsByPosition[position],
              entry.baseVideoID == baseTarget.videoID else {
            return nil
        }
        return entry.liveTarget
    }

    private func route(at position: PlayerRoutePosition) -> Route? {
        if let sidebarID = position.sidebarID,
           let row = SidebarDestination.myContent.first(where: { $0.id == sidebarID }) {
            let folded = SidebarDestination.folded(row, rowStack: sidebarRowStack(for: row))
            if folded.indices.contains(position.depth) {
                return folded[position.depth]
            }
        }
        let tabStack = stack(for: position.tab)
        if tabStack.indices.contains(position.depth) {
            return tabStack[position.depth]
        }
        return nil
    }

    private func reconcileMiniPlayerMountedOriginAndInlineTargets() {
        guard layoutMigrationDepth == 0 else { return }
        if !inlineVideoTargetsByPosition.isEmpty {
            inlineVideoTargetsByPosition = inlineVideoTargetsByPosition.filter { position, entry in
                guard let currentRoute = route(at: position),
                      case .videoDetail(let baseTarget) = currentRoute else {
                    return false
                }
                return baseTarget.videoID == entry.baseVideoID
            }
        }
        if let miniPlayer = PlayerViewModel.existingShared?.miniPlayer,
           let session = miniPlayer.activeSession,
           let mounted = session.mountedOriginScreenRoute,
           let position = session.originPosition {
            let stillMounted = route(at: position).flatMap(PlayerScreenRoute.init(route:)) == mounted
            if !stillMounted {
                miniPlayer.clearMountedOrigin(matching: session.ownerLease)
            }
        }
    }

    private func notifyPlayerRouteChange(to destination: PlayerRouteDestination?) {
        guard layoutMigrationDepth == 0 else { return }
        let previous = activePlayerDestination
        guard previous != destination else { return }
        let departingRoute: Route? = if let previous {
            if let top = activeTopRoute,
               let liveTarget = inlineVideoTarget(at: previous.position, baseRoute: top) {
                .videoDetail(liveTarget)
            } else {
                activeTopRoute
            }
        } else {
            nil
        }
        routePlayer?.playerRouteWillChange(
            from: previous,
            to: destination,
            departingRoute: departingRoute
        )
    }

    private func playerDestination(
        stack: [Route], tab: AppTab, sidebarID: String? = nil
    ) -> PlayerRouteDestination? {
        guard let route = PlayerScreenRoute(route: stack.last) else { return nil }
        let rowID = sidebarID ?? SidebarDestination.unfolded(tab: tab, stack: stack)?.row.id
        return .init(route: route, position: .init(tab: tab, sidebarID: rowID, depth: stack.count - 1))
    }

    var activePlayerDestination: PlayerRouteDestination? {
        if let row = selectedSidebarRow {
            return playerDestination(
                stack: SidebarDestination.folded(row, rowStack: sidebarRowStack(for: row)),
                tab: row.parentTab, sidebarID: row.id
            )
        }
        return playerDestination(stack: stack(for: selectedTab), tab: selectedTab)
    }

    func playerRoutePosition(
        for route: Route, tab: AppTab? = nil, sidebarRow: SidebarDestination? = nil
    ) -> PlayerRoutePosition? {
        let row = sidebarRow ?? (tab == nil ? selectedSidebarRow : nil)
        let originTab = row?.parentTab ?? tab ?? selectedTab
        let routes = row.map { SidebarDestination.folded($0, rowStack: sidebarRowStack(for: $0)) }
            ?? stack(for: originTab)
        guard let depth = routes.lastIndex(of: route) else { return nil }
        let rowID = row?.id ?? SidebarDestination.unfolded(tab: originTab, stack: routes)?.row.id
        return .init(tab: originTab, sidebarID: rowID, depth: depth)
    }
    @ObservationIgnored
    private var videoNavigationAdmission = VideoNavigationAdmission()
    @ObservationIgnored
    private var nextCommentNavigationSequence: UInt64 = 0
    private(set) var pendingCommentNavigation: CommentNavigationRequest?

    func sidebarRowStack(for row: SidebarDestination) -> [Route] {
        sidebarRowStacks[row.id] ?? []
    }

    func sidebarRowStackBinding(
        for row: SidebarDestination,
        hidingDetail: @escaping () -> Bool = { false }
    ) -> Binding<[Route]> {
        projectedStackBinding(
            get: { self.sidebarRowStacks[row.id] ?? [] },
            set: { self.setSidebarRowStack($0, for: row) },
            hidingDetail: hidingDetail
        )
    }

    func foldSidebarSelection() {
        guard let row = selectedSidebarRow else { return }
        layoutMigrationDepth += 1
        defer { layoutMigrationDepth -= 1 }
        setStack(SidebarDestination.folded(row, rowStack: sidebarRowStack(for: row)), for: row.parentTab)
        sidebarRowStacks[row.id] = []
        selectedSidebarRow = nil
        selectedTab = row.parentTab
    }

    func unfoldSidebarSelection() {
        guard selectedSidebarRow == nil,
              let unfolded = SidebarDestination.unfolded(tab: selectedTab, stack: stack(for: selectedTab))
        else { return }
        layoutMigrationDepth += 1
        defer { layoutMigrationDepth -= 1 }
        sidebarRowStacks[unfolded.row.id] = unfolded.rowStack
        setStack([], for: unfolded.row.parentTab)
        selectedSidebarRow = unfolded.row
    }

    private func setStack(_ stack: [Route], for tab: AppTab) {
        setStack(stack, for: tab, parkBeforeWrite: true)
    }

    private func setStack(
        _ stack: [Route],
        for tab: AppTab,
        parkBeforeWrite: Bool
    ) {
        let old = self.stack(for: tab)
        if layoutMigrationDepth == 0,
           selectedSidebarRow == nil,
           tab == selectedTab,
           stack.count < old.count {
            videoNavigationAdmission.cancel()
        }
        let shouldPark = parkBeforeWrite
            && selectedSidebarRow == nil
            && tab == selectedTab
            && stack.count < old.count
        if shouldPark {
            let departedOwner = routePlayer?.parkOutgoingRouteStill()
            tabStacks[tab] = stack
            if let departedOwner {
                routePlayer?.retireDepartedRouteStill(owner: departedOwner)
            }
            return
        }
        tabStacks[tab] = stack
    }

    private func setSidebarRowStack(
        _ stack: [Route],
        for row: SidebarDestination,
        parkBeforeWrite: Bool = true
    ) {
        let old = sidebarRowStacks[row.id] ?? []
        if layoutMigrationDepth == 0, selectedSidebarRow?.id == row.id, stack.count < old.count {
            videoNavigationAdmission.cancel()
        }
        let departedOwner = parkBeforeWrite
            && selectedSidebarRow?.id == row.id
            && stack.count < old.count
            ? routePlayer?.parkOutgoingRouteStill()
            : nil
        sidebarRowStacks[row.id] = stack
        if let departedOwner {
            routePlayer?.retireDepartedRouteStill(owner: departedOwner)
        }
    }

    func projection(for tab: AppTab) -> NavigationProjection {
        NavigationProjection.project(stack(for: tab))
    }

    func stackBinding(
        for tab: AppTab,
        hidingDetail: @escaping () -> Bool = { false }
    ) -> Binding<[Route]> {
        projectedStackBinding(
            get: { self.stack(for: tab) },
            set: { self.setStack($0, for: tab) },
            hidingDetail: hidingDetail
        )
    }

    private func projectedStackBinding(
        get fullStack: @escaping () -> [Route],
        set setFullStack: @escaping ([Route]) -> Void,
        hidingDetail: @escaping () -> Bool
    ) -> Binding<[Route]> {
        Binding(
            get: {
                hidingDetail()
                    ? NavigationProjection.contentStack(from: fullStack())
                    : fullStack()
            },
            set: { projectedStack in
                guard !hidingDetail() else { return }
                setFullStack(projectedStack)
            }
        )
    }

    func stack(for tab: AppTab) -> [Route] {
        tabStacks[tab] ?? []
    }

    private var activeTopRoute: Route? {
        if let row = selectedSidebarRow {
            return sidebarRowStacks[row.id]?.last ?? row.root
        }
        return stack(for: selectedTab).last
    }

    var activeDetailRoute: Route? {
        if let row = selectedSidebarRow {
            return NavigationProjection.activeDetailRoute(
                from: SidebarDestination.folded(
                    row,
                    rowStack: sidebarRowStack(for: row)
                )
            )
        }
        return NavigationProjection.activeDetailRoute(from: stack(for: selectedTab))
    }

    var activeRouteIsDetail: Bool {
        activeDetailRoute != nil
    }

    func isActiveBangumiRoute(_ seasonID: Int) -> Bool {
        BangumiRouteSurfacePolicy.isActive(seasonID: seasonID, topRoute: activeTopRoute)
    }

    func isActivePlayerRoute(_ route: PlayerScreenRoute) -> Bool {
        PlayerScreenRoute(route: activeTopRoute) == route
    }

    func isActivePlayerRoute(_ route: PlayerScreenRoute, position: PlayerRoutePosition?) -> Bool {
        guard let position else { return false }
        return activePlayerDestination == .init(route: route, position: position)
    }

    private(set) var scrollToTopTick = 0

    func handleSidebarRowReselect(_ row: SidebarDestination) {
        if !sidebarRowStack(for: row).isEmpty {
            if let departedOwner = routePlayer?.parkOutgoingRouteStill() {
                routePlayer?.retireDepartedRouteStill(owner: departedOwner)
            }
            sidebarRowStacks[row.id] = []
            videoNavigationAdmission.cancel()
            pendingCommentNavigation = nil
            return
        }
        scrollToTopTick += 1
    }

    func handleTabReselect(_ tab: AppTab) {
        if !stack(for: tab).isEmpty {
            setStack([], for: tab)
            videoNavigationAdmission.cancel()
            pendingCommentNavigation = nil
            return
        }
        scrollToTopTick += 1
    }

    func goBack() {
        videoNavigationAdmission.cancel()
        pendingCommentNavigation = nil
        if let row = selectedSidebarRow {
            guard var rowStack = sidebarRowStacks[row.id], !rowStack.isEmpty else { return }
            let departedOwner = routePlayer?.parkOutgoingRouteStill()
            rowStack.removeLast()
            sidebarRowStacks[row.id] = rowStack
            if let departedOwner {
                routePlayer?.retireDepartedRouteStill(owner: departedOwner)
            }
            return
        }

        var current = stack(for: selectedTab)
        guard !current.isEmpty else { return }
        let departedOwner = routePlayer?.parkOutgoingRouteStill()
        current.removeLast()
        setStack(current, for: selectedTab, parkBeforeWrite: false)
        if let departedOwner {
            routePlayer?.retireDepartedRouteStill(owner: departedOwner)
        }
    }

    func goHome() {
        videoNavigationAdmission.cancel()
        pendingCommentNavigation = nil
        routePlayer?.endCurrentOwnerPlayback()
        routePlayer?.clearAllOutgoingRouteStills()
        if selectedTab != .home {
            tabStacks[selectedTab] = []
        }
        tabStacks[.home] = []
        selectedSidebarRow = nil
        sidebarRowStacks.removeAll()
        inlineVideoTargetsByPosition.removeAll()
        selectedTab = .home
    }

    func resetForAccountChange() {
        contentLinks.cancel()
        videoNavigationAdmission.cancel()
        pendingCommentNavigation = nil
        routePlayer?.endCurrentOwnerPlayback()
        routePlayer?.clearAllOutgoingRouteStills()
        tabStacks.removeAll()
        selectedSidebarRow = nil
        sidebarRowStacks.removeAll()
        inlineVideoTargetsByPosition.removeAll()
        selectedTab = .home
        loginPresentation = nil
    }

    func navigate(to route: Route) {
        if case .videoDetail(let target) = route {
            navigateToVideo(target)
            return
        }
        if route == .downloads {
            navigateToDownloads()
            return
        }
        contentLinks.cancel()
        pendingCommentNavigation = nil
        append(route)
    }

    private func navigateToDownloads() {
        contentLinks.cancel()
        pendingCommentNavigation = nil
        if let player = PlayerViewModel.existingShared,
           player.isFullscreen || player.isFullscreenPresentationActive {
            player.exitFullscreen()
            Task { @MainActor [weak self] in
                let deadline = ContinuousClock.now + .milliseconds(450)
                while let currentPlayer = PlayerViewModel.existingShared,
                      currentPlayer.isFullscreenPresentationActive,
                      ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(30))
                }
                self?.commitNavigateToDownloads()
            }
            return
        }
        commitNavigateToDownloads()
    }

    private func commitNavigateToDownloads() {
        if activeTopRoute == .downloads {
            return
        }
        if let row = selectedSidebarRow {
            if row.root == .downloads {
                setSidebarRowStack([], for: row)
                return
            }
            let current = sidebarRowStack(for: row)
            if let existingIndex = current.lastIndex(of: .downloads) {
                setSidebarRowStack(Array(current.prefix(through: existingIndex)), for: row)
                return
            }
            append(.downloads)
            return
        }

        let current = stack(for: selectedTab)
        if let existingIndex = current.lastIndex(of: .downloads) {
            setStack(Array(current.prefix(through: existingIndex)), for: selectedTab)
            return
        }
        append(.downloads)
    }

    private func routeMatchesMiniPlayerSession(
        _ route: Route,
        atDepth depth: Int,
        tab: AppTab,
        sidebarID: String?,
        session: InAppMiniPlayerSession
    ) -> Bool {
        if PlayerScreenRoute(route: route) == session.originScreenRoute {
            return true
        }
        if let mounted = session.mountedOriginScreenRoute,
           let originPosition = session.originPosition,
           originPosition.tab == tab,
           originPosition.sidebarID == sidebarID,
           originPosition.depth == depth,
           PlayerScreenRoute(route: route) == mounted {
            return true
        }
        return false
    }

    func restoreFromMiniPlayer(_ session: InAppMiniPlayerSession) {
        contentLinks.cancel()
        pendingCommentNavigation = nil
        videoNavigationAdmission.cancel()

        if let position = session.originPosition {
            if let sidebarID = position.sidebarID,
               let row = SidebarDestination.myContent.first(where: { $0.id == sidebarID }),
               selectedSidebarRow != row,
               !sidebarRowStack(for: row).isEmpty {
                let rowStack = sidebarRowStack(for: row)
                if let index = rowStack.indices.last(where: { idx in
                    routeMatchesMiniPlayerSession(
                        rowStack[idx],
                        atDepth: idx + 1,
                        tab: row.parentTab,
                        sidebarID: row.id,
                        session: session
                    )
                }) {
                    if index < rowStack.count - 1 {
                        setSidebarRowStack(
                            Array(rowStack.prefix(through: index)),
                            for: row,
                            parkBeforeWrite: false
                        )
                    }
                    selectedSidebarRow = row
                    selectedTab = row.parentTab
                    return
                }
            }
            if selectedSidebarRow != nil || selectedTab != position.tab {
                let tabStack = stack(for: position.tab)
                let unfoldedSidebarID = SidebarDestination.unfolded(
                    tab: position.tab,
                    stack: tabStack
                )?.row.id
                if let index = tabStack.indices.last(where: { idx in
                    routeMatchesMiniPlayerSession(
                        tabStack[idx],
                        atDepth: idx,
                        tab: position.tab,
                        sidebarID: unfoldedSidebarID,
                        session: session
                    )
                }) {
                    if index < tabStack.count - 1 {
                        setStack(
                            Array(tabStack.prefix(through: index)),
                            for: position.tab,
                            parkBeforeWrite: false
                        )
                    }
                    if selectedTab != position.tab {
                        selectedTab = position.tab
                    }
                    if selectedSidebarRow != nil {
                        selectedSidebarRow = nil
                    }
                    return
                }
            }
        }

        if let row = selectedSidebarRow {
            let current = sidebarRowStack(for: row)
            if let index = current.indices.last(where: { idx in
                routeMatchesMiniPlayerSession(
                    current[idx],
                    atDepth: idx + 1,
                    tab: row.parentTab,
                    sidebarID: row.id,
                    session: session
                )
            }) {
                if index < current.count - 1 {
                    setSidebarRowStack(
                        Array(current.prefix(through: index)),
                        for: row,
                        parkBeforeWrite: false
                    )
                }
                return
            }
        } else {
            let current = stack(for: selectedTab)
            let unfoldedSidebarID = SidebarDestination.unfolded(
                tab: selectedTab,
                stack: current
            )?.row.id
            if let index = current.indices.last(where: { idx in
                routeMatchesMiniPlayerSession(
                    current[idx],
                    atDepth: idx,
                    tab: selectedTab,
                    sidebarID: unfoldedSidebarID,
                    session: session
                )
            }) {
                if index < current.count - 1 {
                    setStack(
                        Array(current.prefix(through: index)),
                        for: selectedTab,
                        parkBeforeWrite: false
                    )
                }
                return
            }
        }

        if case .bangumiHistory(let seasonID, _, _) = session.originRoute {
            navigate(to: .bangumiDetail(seasonID))
        } else {
            navigate(to: session.originRoute.withoutZoom)
        }
    }

    private func append(_ route: Route) {
        let resolvedRoute: Route
        if activePlayerDestination != nil {
            routePlayer?.parkOutgoingRouteStill()
            resolvedRoute = route.withoutZoom
        } else {
            resolvedRoute = route
        }
        if let row = selectedSidebarRow {
            sidebarRowStacks[row.id, default: []].append(resolvedRoute)
            return
        }
        tabStacks[selectedTab, default: []].append(resolvedRoute)
    }

    @discardableResult
    func navigateToVideo(_ target: VideoRouteTarget) -> Bool {
        guard videoNavigationAdmission.begin(target.videoID) else {
            PlayerLog.log("[Navigation] video route admission rejected — transition pending")
            return false
        }
        contentLinks.cancel()
        pendingCommentNavigation = nil
        append(.videoDetail(target))
        return true
    }

    func settleVideoNavigation(_ target: VideoID) {
        videoNavigationAdmission.settle(target)
    }

    func cancelVideoNavigation(_ target: VideoID) {
        videoNavigationAdmission.cancel(target)
    }

    func navigate(to anchor: CommentAnchor) {
        if isActiveVideoDestination(anchor.videoID) {
            contentLinks.cancel()
            nextCommentNavigationSequence &+= 1
            pendingCommentNavigation = CommentNavigationRequest(
                sequence: nextCommentNavigationSequence,
                anchor: anchor
            )
            return
        }
        guard videoNavigationAdmission.begin(anchor.videoID) else {
            PlayerLog.log("[Navigation] video route admission rejected — transition pending")
            return
        }
        contentLinks.cancel()
        nextCommentNavigationSequence &+= 1
        pendingCommentNavigation = CommentNavigationRequest(
            sequence: nextCommentNavigationSequence,
            anchor: anchor
        )
        append(.videoDetail(anchor.videoID))
    }

    private func isActiveVideoDestination(_ videoID: VideoID) -> Bool {
        if let destination = activePlayerDestination,
           let liveTarget = inlineVideoTarget(at: destination.position, baseRoute: activeTopRoute) {
            return liveTarget.videoID == videoID
        }
        switch activeTopRoute {
        case .videoDetail(let target):
            return target.videoID == videoID
        default:
            return false
        }
    }

    @discardableResult
    func consumeCommentNavigation(
        _ request: CommentNavigationRequest,
        for videoID: VideoID
    ) -> Bool {
        guard pendingCommentNavigation == request,
              request.anchor.videoID == videoID,
              isActiveVideoDestination(videoID)
        else { return false }
        pendingCommentNavigation = nil
        return true
    }

    func handle(url: URL, context: ContentLinkContext? = nil) {
        if BiliURLParser.isSwiftPiliClipboardCommand(url) {
            openClipboardLinkImmediately(context: context)
            return
        }
        if let route = BiliURLParser.parse(url) {
            navigate(to: route)
            return
        }
        if let unwrapped = BiliURLParser.unwrappedSwiftPiliOpenURL(from: url) {
            if BiliURLParser.handlesContent(unwrapped) {
                _ = openContentURL(unwrapped, context: context)
                return
            }
        }
        if BiliURLParser.handlesContent(url) {
            _ = openContentURL(url, context: context)
            return
        }
        contentLinks.cancel()
        guard (context ?? activeCoverLinkContext ?? rootLinkContext)?.isCurrent() != false else { return }
        if BiliLinkHostPolicy.isSupportedScheme(url.scheme) {
            UIApplication.shared.open(url)
        }
    }

    func openClipboardLinkImmediately(context: ContentLinkContext? = nil) {
        let content = UIPasteboard.general.hasStrings ? UIPasteboard.general.string : nil
        guard let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let suggestion = ClipboardLinkDetector.suggestion(for: content) else {
            AppNoticeCenter.shared.showError(String(localized: "No Bilibili link found in clipboard"))
            return
        }
        clipboardGate.noteHandled(content: suggestion.sourceContent)
        clipboardSuggestion = nil
        switch suggestion.action {
        case .target(let target):
            navigate(to: target.route)
        case .shortLink(let url):
            _ = openContentURL(url, context: context)
        }
    }

    // MARK: - Clipboard suggestion

    var clipboardSuggestion: ClipboardLinkSuggestion?
    private var clipboardGate = ClipboardSuggestionGate()

    func inspectClipboardForLink(
        changeCount: Int,
        readContent: () -> String?
    ) {
        guard UserDefaults.standard.bool(forKey: ClipboardLinkDetector.settingsKey) else { return }
        guard clipboardGate.shouldInspect(changeCount: changeCount) else { return }
        clipboardGate.noteInspected(changeCount: changeCount)
        guard let content = readContent(), !content.isEmpty else { return }
        guard clipboardGate.shouldSuggest(content: content) else { return }
        guard let suggestion = ClipboardLinkDetector.suggestion(for: content) else {
            clipboardGate.noteHandled(content: content)
            return
        }
        clipboardSuggestion = suggestion
        PlayerLog.log("[BiliLink] clipboard suggestion: \(suggestion.action)")
    }

    func acceptClipboardSuggestion() {
        guard let suggestion = clipboardSuggestion else { return }
        clipboardGate.noteHandled(content: suggestion.sourceContent)
        clipboardSuggestion = nil
        switch suggestion.action {
        case .target(let target):
            navigate(to: target.route)
        case .shortLink(let url):
            _ = openContentURL(url)
        }
    }

    func dismissClipboardSuggestion() {
        guard let suggestion = clipboardSuggestion else { return }
        clipboardGate.noteHandled(content: suggestion.sourceContent)
        clipboardSuggestion = nil
    }
}

extension AppCoordinator {
    @ViewBuilder
    func destination(for route: Route, position: PlayerRoutePosition? = nil) -> some View {
        let routePosition = position ?? playerRoutePosition(for: route)
        switch route {
        case .videoDetail(let target):
            VideoDetailView(target: target, routePosition: routePosition)
                .videoZoomDestination(sourceID: target.zoomSourceID)
        case .liveRoom(let roomID, let zoom):
            LiveRoomView(roomID: roomID, routePosition: routePosition)
                .zoomDestination(zoom)
        case .userSpace(let mid):
            UserSpaceView(mid: mid)
                .toolbar(.visible, for: .navigationBar)
        case .search(let type, let keyword):
            SearchView(initialType: type, initialKeyword: keyword)
                .toolbar(.visible, for: .navigationBar)
        case .favorites:
            FavoritesView()
                .toolbar(.visible, for: .navigationBar)
        case .myBangumi:
            MyBangumiView()
                .toolbar(.visible, for: .navigationBar)
        case .history:
            FullHistoryView()
                .toolbar(.visible, for: .navigationBar)
        case .following(let mid):
            FollowingListView(mode: .following, mid: mid)
                .toolbar(.visible, for: .navigationBar)
        case .followers(let mid):
            FollowingListView(mode: .followers, mid: mid)
                .toolbar(.visible, for: .navigationBar)
        case .watchLater:
            WatchLaterListView()
                .toolbar(.visible, for: .navigationBar)
        case .downloads:
            DownloadsView()
                .toolbar(.visible, for: .navigationBar)
        case .messages:
            MessageCenterView()
                .toolbar(.visible, for: .navigationBar)
        case .offlinePlayer(let id, let zoom):
            OfflinePlayerView(pagingContext: .single(id), routePosition: routePosition)
                .zoomDestination(zoom)
        case .offlinePager(let context, let zoom):
            OfflinePlayerView(pagingContext: context, routePosition: routePosition)
                .zoomDestination(zoom)
        case .chat(let talkerId, let name, let face):
            ChatView(talkerId: talkerId, name: name, face: face)
                .toolbar(.visible, for: .navigationBar)
        case .favoriteDetail(let mediaId, let title, let isSeason):
            FavoriteDetailView(mediaId: mediaId, title: title, isSeason: isSeason)
                .toolbar(.visible, for: .navigationBar)
        case .bangumiDetail(let seasonId, let zoom):
            BangumiDetailView(seasonId: seasonId, routePosition: routePosition)
                .zoomDestination(zoom)
        case .bangumiHistory(let seasonId, let episode, let zoom):
            BangumiDetailView(seasonId: seasonId, routePosition: routePosition, historyEpisode: episode)
                .zoomDestination(zoom)
        case .momentDetail(let dynamicId):
            MomentDetailView(dynamicId: dynamicId)
                .toolbar(.visible, for: .navigationBar)
        case .commentThread(let target):
            CommentThreadView(
                oid: target.oid,
                rootComment: target.root,
                highlightRpid: target.highlightRpid,
                type: target.type,
                upMid: target.upMid,
                isStandalonePage: true
            )
            .toolbar(.visible, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        case .articleReader(let cvid):
            ArticleReaderView(cvid: cvid)
                .toolbar(.visible, for: .navigationBar)
        case .musicInfo, .inAppWeb:
            contentLinkDestination(for: route)
        }
    }
    var detailNavigation: DetailNavigation? {
        if let row = selectedSidebarRow {
            return DetailNavigation(
                stack: SidebarDestination.folded(row, rowStack: sidebarRowStack(for: row)),
                tab: row.parentTab, sidebarID: row.id
            )
        }
        let routes = stack(for: selectedTab)
        return DetailNavigation(
            stack: routes, tab: selectedTab,
            sidebarID: SidebarDestination.unfolded(tab: selectedTab, stack: routes)?.row.id
        )
    }

    @discardableResult
    func popDetailNavigation(
        to path: [DetailRouteOccurrence], from navigation: DetailNavigation
    ) -> Bool {
        guard detailNavigation == navigation,
              path.count < navigation.path.count,
              navigation.path.prefix(path.count).elementsEqual(path)
        else { return false }
        videoNavigationAdmission.cancel()
        pendingCommentNavigation = nil
        let removedCount = navigation.path.count - path.count
        if let row = selectedSidebarRow {
            setSidebarRowStack(Array(sidebarRowStack(for: row).dropLast(removedCount)), for: row)
        } else {
            setStack(Array(stack(for: selectedTab).dropLast(removedCount)), for: selectedTab)
        }
        return true
    }
}

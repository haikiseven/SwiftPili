import SwiftUI
import UIKit

struct PortraitDoubleTapPulse: Equatable {
    let id = UUID()
    let location: CGPoint?
}

enum PlayerPortraitChromePolicy {
    static let interactionFadeOpacity: Double = 0.14
    static let interactionGradientOpacity: Double = 0.35
    static let burstMarginX: CGFloat = 52
    static let burstMarginY: CGFloat = 88
    static let rightRailExtraBottomLift: CGFloat = 18
    static let rightRailItemSpacing: CGFloat = 13
    static let bottomDockHeight: CGFloat = 44
    static let bottomDockHorizontalPadding: CGFloat = 20
    static let bottomDockFallbackFloor: CGFloat = 14
    static let seekBarHorizontalInset: CGFloat = 16
    static let bottomGradientBaseHeight: CGFloat = 240
    static let seekBarHeight: CGFloat = 24
    static let bottomSplitBottomPadding: CGFloat = 8
    static let bottomDockTopPadding: CGFloat = 4
    static let noDanmakuBottomFloor: CGFloat = 12

    static func bottomDockBottomPadding(bottomSafeArea: CGFloat) -> CGFloat {
        let safe = max(0, bottomSafeArea)
        return safe >= 20 ? safe : max(bottomDockFallbackFloor, safe)
    }

    static func metadataBottomClearance(
        bottomSafeArea: CGFloat,
        showsDanmakuDock: Bool
    ) -> CGFloat {
        let safe = max(0, bottomSafeArea)
        let dockAreaHeight: CGFloat = if showsDanmakuDock {
            bottomDockTopPadding
                + bottomDockHeight
                + bottomDockBottomPadding(bottomSafeArea: safe)
        } else {
            max(noDanmakuBottomFloor, safe)
        }
        return dockAreaHeight + seekBarHeight + bottomSplitBottomPadding
    }

    @MainActor
    static func matchedContext(
        _ candidate: PlayerPortraitFullscreenContext?,
        screenLease: PlayerOwnerLease?
    ) -> PlayerPortraitFullscreenContext? {
        guard let screenLease,
              candidate?.ownerLease == screenLease else {
            return nil
        }
        return candidate
    }

    static func isPureViewActive(
        pureViewEnabled: Bool,
        isPlaybackUnavailable: Bool,
        isPlaybackEnded: Bool
    ) -> Bool {
        pureViewEnabled && !isPlaybackUnavailable && !isPlaybackEnded
    }

    static func chromeOpacity(isInteracting: Bool) -> Double {
        isInteracting ? interactionFadeOpacity : 1.0
    }

    static func clampedBurstPosition(_ location: CGPoint?, in size: CGSize) -> CGPoint {
        guard let location,
              location.x.isFinite, location.y.isFinite,
              size.width > 1, size.height > 1 else {
            return CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        }
        let x = min(max(location.x, burstMarginX), max(burstMarginX, size.width - burstMarginX))
        let y = min(max(location.y, burstMarginY), max(burstMarginY, size.height - burstMarginY))
        return CGPoint(x: x, y: y)
    }
}

struct PlayerPortraitFullscreenChrome: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let screenLease: PlayerOwnerLease?
    let presentationReceipt: PlayerPresentationReceipt?
    let fullscreenHostIdentity: UUID?
    let gestureDisplay: PlayerGestureDisplay
    let chromeInsets: PlayerChromeInsets
    let isScrubbingOrFastForwarding: Bool
    let isPlaybackUnavailable: Bool
    let isPlaybackEnded: Bool
    let doubleTapLikePulse: PortraitDoubleTapPulse?
    @Binding var danmakuPanelPresented: Bool
    @Binding var subtitlePanelPresented: Bool
    @Binding var showSponsorBlock: Bool
    @Binding var isDraggingHairlineBar: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appSceneID) private var appSceneID
    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var danmakuEnabled = false
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

    @State private var isTitleExpanded = false
    @State private var followRequestInFlight = false
    @State private var coinRequestInFlight = false
    @State private var favoriteRequestInFlight = false
    @State private var tripleRequestInFlight = false
    @State private var tripleHoldProgress: CGFloat = 0

    @State private var showPlaylistSheet = false
    @State private var showDetailsSheet = false
    @State private var showCoinDialog = false
    @State private var showFavoriteSheet = false
    @State private var favoriteSheetFolders: [FavFolderListResult.FavFolder] = []
    @State private var favoriteSheetInitialSelection: Set<Int> = []
    @State private var showCommentsSheet = false
    @State private var showShareSheet = false
    @State private var inlineDanmakuDraft = ""
    @State private var inlineDanmakuNotice: DanmakuNotice?
    @State private var inlineKeyboardFrame: CGRect?
    @State private var inlineDanmakuSend = DanmakuComposerSendGate()

    private var context: PlayerPortraitFullscreenContext? {
        PlayerPortraitChromePolicy.matchedContext(
            player.portraitFullscreenContext,
            screenLease: screenLease
        )
    }

    private var hasDanmakuSupport: Bool {
        player.supportsDanmakuControls
            || (player.mode == .offline && player.hasRegisteredOfflineDanmaku)
    }

    private var isPureView: Bool {
        PlayerPortraitChromePolicy.isPureViewActive(
            pureViewEnabled: player.portraitPureViewEnabled,
            isPlaybackUnavailable: isPlaybackUnavailable,
            isPlaybackEnded: isPlaybackEnded
        )
    }

    private var shouldFadeChromeForInteraction: Bool {
        isScrubbingOrFastForwarding || isDraggingHairlineBar || gestureDisplay.isSeeking
    }

    private var chromeInteractionOpacity: Double {
        PlayerPortraitChromePolicy.chromeOpacity(isInteracting: shouldFadeChromeForInteraction)
    }

    private var interactionFadeAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    private var showsCenterPauseIndicator: Bool {
        isCurrentOwner
            && !player.isPlaying
            && !player.isBuffering
            && !isPlaybackEnded
            && !isPlaybackUnavailable
            && !shouldFadeChromeForInteraction
            && !DanmakuTapCoordinator.shared.hasActiveSelection
    }

    private var resolvedUpName: String? {
        context?.upName.portraitNonEmpty ?? player.nowPlayingMeta?.artist.portraitNonEmpty
    }

    private var resolvedTitle: String? {
        context?.title.portraitNonEmpty ?? player.nowPlayingMeta?.title.portraitNonEmpty
    }

    private var preferredSheetColorScheme: ColorScheme? {
        (AppearanceMode(rawValue: appearanceRaw) ?? .system).colorScheme
    }

    private var mountsInlineDanmakuComposer: Bool {
        isCurrentOwner
            && context?.isInRouteImmersiveStage == true
            && !player.isFullscreen
            && player.mode.usesOnlineVODServices
            && player.fullscreenDanmakuComposerPresented
    }

    private var canOpenDetails: Bool {
        (context?.hasExpandableDetails == true && context?.makeDetailsSheetView != nil)
            || context?.onOpenDetailsSheet != nil
    }

    private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
        _ = loadingDisplayModeRaw
        _ = legacyShowNetworkSpeed
        return PlayerPlaybackPreferences.loadingDisplayMode
    }

    private var showsSeekBar: Bool {
        let hasReadyMedia = player.currentURL != nil && player.duration > 0
        let showsLoadingSeekBar = effectiveLoadingDisplayMode == .seekBarCapsule
            && (player.isBuffering || !player.hasRenderedFirstFrame)
        return !isPlaybackUnavailable
            && !isPlaybackEnded
            && !isPureView
            && isCurrentOwner
            && player.mode.isSeekable
            && (hasReadyMedia || showsLoadingSeekBar)
    }

    var body: some View {
        return applySheetAndLifecycleModifiers(to: baseChrome)
    }

    private var baseChrome: some View {
        ZStack {
            if !isPureView && !isPlaybackUnavailable && !isPlaybackEnded {
                legibilityGradients
                    .opacity(shouldFadeChromeForInteraction ? PlayerPortraitChromePolicy.interactionGradientOpacity : 1.0)
                    .animation(interactionFadeAnimation, value: shouldFadeChromeForInteraction)
            }

            if showsCenterPauseIndicator {
                centerPauseIndicator
                    .transition(.scale(scale: 0.84).combined(with: .opacity))
            }

            if let pulse = doubleTapLikePulse {
                PortraitDoubleTapLikeBurstView(pulse: pulse)
                    .id(pulse.id)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                if isPureView {
                    pureViewExitBar
                } else {
                    topFeatherBar
                        .opacity(chromeInteractionOpacity)
                        .allowsHitTesting(!shouldFadeChromeForInteraction)
                        .animation(interactionFadeAnimation, value: shouldFadeChromeForInteraction)
                }

                Spacer(minLength: 0)

                if !isPureView && !isPlaybackUnavailable && !isPlaybackEnded {
                    bottomSplitArea
                        .opacity(chromeInteractionOpacity)
                        .allowsHitTesting(!shouldFadeChromeForInteraction)
                        .animation(interactionFadeAnimation, value: shouldFadeChromeForInteraction)

                    if showsSeekBar {
                        PortraitHairlineSeekBar(
                            player: player,
                            owner: owner,
                            isCurrentOwner: isCurrentOwner,
                            gestureDisplay: gestureDisplay,
                            isDraggingBar: $isDraggingHairlineBar
                        )
                        .padding(.horizontal, PlayerPortraitChromePolicy.seekBarHorizontalInset)
                        .transition(.opacity)
                    } else if player.mode.isSeekable {
                        Color.clear
                            .frame(height: PlayerPortraitChromePolicy.seekBarHeight)
                            .padding(.horizontal, PlayerPortraitChromePolicy.seekBarHorizontalInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    bottomDanmakuDock
                        .opacity(mountsInlineDanmakuComposer ? 0 : chromeInteractionOpacity)
                        .allowsHitTesting(!mountsInlineDanmakuComposer && !shouldFadeChromeForInteraction)
                        .animation(interactionFadeAnimation, value: shouldFadeChromeForInteraction)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: showsCenterPauseIndicator)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isPureView)
        .ignoresSafeArea(.keyboard, edges: .all)
        .overlay(alignment: .bottom) {
            inlineImmersiveDanmakuComposerOverlay
        }
        .danmakuNoticeToast($inlineDanmakuNotice)
    }

    @ViewBuilder
    private var inlineImmersiveDanmakuComposerOverlay: some View {
        if mountsInlineDanmakuComposer {
            ZStack(alignment: .bottom) {
                Color.white.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        AppWindowMetrics.current?.endEditing(true)
                        dismissInlineImmersiveDanmakuComposer(clearDraft: false)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onEnded { _ in
                                AppWindowMetrics.current?.endEditing(true)
                                dismissInlineImmersiveDanmakuComposer(clearDraft: false)
                            }
                    )

                FullscreenDanmakuComposer(
                    draft: $inlineDanmakuDraft,
                    notice: nil,
                    isSending: inlineDanmakuSend.isSending,
                    keyboardFrame: inlineKeyboardFrame,
                    onSubmit: submitInlineImmersiveDanmaku,
                    onClose: {
                        AppWindowMetrics.current?.endEditing(true)
                        dismissInlineImmersiveDanmakuComposer(clearDraft: true)
                    },
                    onFocusLost: inlineImmersiveDanmakuFocusLost
                )
            }
        }
    }

    private func applySheetAndLifecycleModifiers<Content: View>(to content: Content) -> some View {
        let withPrimarySheets = applyPrimarySheets(to: content)
        let withSecondarySheets = applySecondarySheets(to: withPrimarySheets)
        return applyLifecycleObservers(to: withSecondarySheets)
    }

    private func applyPrimarySheets<Content: View>(to content: Content) -> some View {
        content
            .confirmationDialog("Coin this video", isPresented: $showCoinDialog, titleVisibility: .visible) {
                Button("Give 1 Coin") { giveCoin(1) }
                Button("Give 2 Coins") { giveCoin(2) }
            }
            .sheet(isPresented: $showPlaylistSheet) {
                PlayerPlaylistDrawerSheet(player: player)
                    .preferredColorScheme(preferredSheetColorScheme)
            }
            .sheet(isPresented: $showDetailsSheet) {
                if let makeDetails = context?.makeDetailsSheetView {
                    makeDetails()
                        .preferredColorScheme(preferredSheetColorScheme)
                }
            }
            .sheet(isPresented: $showFavoriteSheet) {
                FavoriteFolderSheet(
                    folders: favoriteSheetFolders,
                    selection: favoriteSheetInitialSelection,
                    aid: context?.aid,
                    onReloadFolders: {
                        await reloadFavoriteSheetFolders()
                    }
                ) { selected in
                    guard let commit = context?.onCommitFavoriteFolders else { return }
                    Task {
                        favoriteRequestInFlight = true
                        await commit(selected)
                        favoriteRequestInFlight = false
                    }
                }
                .preferredColorScheme(preferredSheetColorScheme)
            }
    }

    private func applySecondarySheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $showCommentsSheet) {
                if let makeComments = context?.makeCommentsSheetView {
                    makeComments()
                        .preferredColorScheme(preferredSheetColorScheme)
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let makeShare = context?.makeShareSheetView {
                    makeShare()
                        .preferredColorScheme(preferredSheetColorScheme)
                }
            }
            .modifier(LiveKeyboardFrameTracker(frame: $inlineKeyboardFrame))
    }

    private func applyLifecycleObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: resolvedTitle) { _, _ in
                isTitleExpanded = false
            }
            .onChange(of: context?.ownerLease) { _, _ in
                resetVideoScopedSheets()
            }
            .onChange(of: context?.aid) { _, _ in
                resetVideoScopedSheets()
            }
            .onChange(of: !player.hasDrawerQueue && player.activePlaylistQueue == nil) { _, isGone in
                if isGone {
                    showPlaylistSheet = false
                }
            }
            .onChange(of: player.loadGeneration) { _, _ in
                guard context?.isInRouteImmersiveStage == true else { return }
                dismissInlineImmersiveDanmakuComposer(clearDraft: true)
            }
            .onChange(of: context?.isInRouteImmersiveStage ?? false) { _, active in
                if !active {
                    dismissInlineImmersiveDanmakuComposer(clearDraft: true)
                    inlineKeyboardFrame = nil
                }
            }
            .onChange(of: danmakuEnabled) { _, enabled in
                if !enabled {
                    danmakuPanelPresented = false
                    player.setDanmakuSettingsHold(false)
                    if context?.isInRouteImmersiveStage == true {
                        dismissInlineImmersiveDanmakuComposer(clearDraft: true)
                    }
                }
            }
            .onDisappear {
                isDraggingHairlineBar = false
                tripleHoldProgress = 0
                if context?.isInRouteImmersiveStage == true {
                    dismissInlineImmersiveDanmakuComposer(clearDraft: true)
                }
                inlineDanmakuNotice = nil
                inlineKeyboardFrame = nil
            }
    }

    private func resetVideoScopedSheets() {
        showCommentsSheet = false
        showDetailsSheet = false
        showFavoriteSheet = false
        showShareSheet = false
        showCoinDialog = false
    }

    // MARK: - Zone 1: Subtle Top & Bottom Legibility Gradients

    private var legibilityGradients: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.38), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: max(100, chromeInsets.top + 56))

            Spacer(minLength: 0)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.32), location: 0.55),
                    .init(color: .black.opacity(0.58), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: PlayerPortraitChromePolicy.bottomGradientBaseHeight + max(0, chromeInsets.bottom - 12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Zone 2: Top Feather Bar & Pure View Pill

    private var pureViewExitBar: some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                player.portraitPureViewEnabled = false
            } label: {
                pureViewExitLabel
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.portrait.exitPureView")
            .accessibilityLabel(Text("Exit Pure View"))
        }
        .padding(.top, chromeInsets.top + 6)
        .padding(.horizontal, 16)
    }

    private var pureViewExitLabel: some View {
        Image(systemName: "eye.slash")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background { pureViewExitSurface }
            .environment(\.colorScheme, .dark)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var pureViewExitSurface: some View {
        ZStack {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(Color.black.opacity(0.38))
        }
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
        }
    }

    private var topFeatherBar: some View {
        HStack(spacing: 10) {
            Button {
                if let back = context?.onBackToFeed {
                    back()
                } else {
                    player.requestFullscreenTransition(target: false, source: .button)
                }
            } label: {
                topFeatherGlyph("chevron.left", size: 16)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.portrait.back")
            .accessibilityLabel(Text("Back"))

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button {
                    collapseToStandardView()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.topthird.inset.filled")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Standard View")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 11)
                    .frame(height: 36)
                    .background { danmakuDockSurface(Capsule()) }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.portrait.collapse")
                .accessibilityLabel(Text("Switch to Standard View"))

                if player.hasDrawerQueue, let drawerQueue = player.activeDrawerQueue {
                    Button {
                        showPlaylistSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.system(size: 13, weight: .semibold))
                            Text(verbatim: "\(drawerQueue.displayIndex)/\(drawerQueue.totalCount)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background { danmakuDockSurface(Capsule()) }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player.portrait.playlist")
                    .accessibilityLabel(drawerQueue.isPlaylist ? Text("Playlist") : Text("Episodes"))
                    .accessibilityValue(Text(verbatim: "\(drawerQueue.displayIndex)/\(drawerQueue.totalCount)"))
                }

                topMoreMenu
            }
        }
        .padding(.top, chromeInsets.top + 6)
        .padding(.horizontal, 16)
    }

    private func collapseToStandardView() {
        if let collapse = context?.onCollapseToDetail {
            collapse()
        } else {
            player.requestFullscreenTransition(target: false, source: .button)
        }
    }

    private func topFeatherGlyph(_ systemName: String, size: CGFloat, tint: Color = .white) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background { danmakuDockSurface(Circle()) }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var topMoreMenu: some View {
        PlayerMoreControl(
            player: player,
            screenLease: screenLease,
            presentationReceipt: presentationReceipt,
            fullscreenHostIdentity: fullscreenHostIdentity,
            portraitConfig: PlayerMorePortraitConfig(
                canOpenDetails: canOpenDetails,
                onSwitchToStandardView: { collapseToStandardView() },
                onOpenDetails: canOpenDetails ? { openDetailsSheet() } : nil
            ),
            triggerStyle: .portraitFeather,
            preferredSheetColorScheme: preferredSheetColorScheme,
            onDanmakuSettings: (hasDanmakuSupport && danmakuEnabled) ? {
                danmakuPanelPresented = true
                player.setDanmakuSettingsHold(true)
            } : nil,
            onSubtitleSettings: {
                subtitlePanelPresented = true
                player.setDanmakuSettingsHold(true)
            },
            onSponsorBlock: (player.mode.usesOnlineVODServices && SponsorBlockManager.shared.isEnabled) ? {
                showSponsorBlock = true
            } : nil,
            onCast: player.mode != .offline ? {
                PlayerCastingController.shared.presentPicker()
            } : nil
        )
        .accessibilityIdentifier("player.portrait.more")
    }

    // MARK: - Zone 3: Bottom-Left Metadata + Lower-Right Action Rail

    private var bottomSplitArea: some View {
        HStack(alignment: .bottom, spacing: 12) {
            bottomMetadataStack
                .frame(maxWidth: .infinity, alignment: .leading)

            if let context, player.mode == .vod {
                rightActionRail(context: context)
                    .frame(width: 48)
                    .padding(.bottom, PlayerPortraitChromePolicy.rightRailExtraBottomLift)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, PlayerPortraitChromePolicy.bottomSplitBottomPadding)
    }

    private var bottomMetadataStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let upName = resolvedUpName {
                ownerIdentityRow(upName: upName)
            }

            if let title = resolvedTitle {
                titleRow(title: title)
            }

            portraitSummarySubRow
        }
    }

    private func ownerIdentityRow(upName: String) -> some View {
        let displayHandle = upName.hasPrefix("@") ? upName : "@\(upName)"
        let avatarURL = context?.upAvatarURL.portraitNonEmpty ?? ""
        return HStack(spacing: 8) {
            Button {
                context?.onTapOwner?()
            } label: {
                HStack(spacing: 7) {
                    PortraitChromeAvatarView(urlString: avatarURL, size: 28)
                    Text(verbatim: displayHandle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(context?.onTapOwner == nil)
            .accessibilityIdentifier("player.portrait.owner")

            followSlotView
        }
        .frame(height: 28, alignment: .leading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: context?.isFollowing)
    }

    @ViewBuilder
    private var followSlotView: some View {
        let shouldReserveWidth = context?.isFollowing == nil
            && context?.onToggleFollow != nil
            && AuthManager.shared.isLoggedIn
            && ((context?.upMid ?? 0) == 0 || String(context?.upMid ?? 0) != AuthManager.shared.dedeUserID)

        if context?.isFollowing == false, let toggleFollow = context?.onToggleFollow {
            Button {
                guard !followRequestInFlight else { return }
                Task {
                    followRequestInFlight = true
                    await toggleFollow()
                    followRequestInFlight = false
                }
            } label: {
                followPillLabel
            }
            .buttonStyle(.plain)
            .disabled(followRequestInFlight)
            .transition(.opacity)
            .accessibilityIdentifier("player.portrait.follow")
        } else if shouldReserveWidth {
            followPillLabel
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var followPillLabel: some View {
        Text("+ Follow")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.biliAccent, in: Capsule())
    }

    @ViewBuilder
    private func titleRow(title: String) -> some View {
        if canOpenDetails {
            Button {
                openDetailsSheet()
            } label: {
                titleLabel(title, lineLimit: 2)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.portrait.title")
        } else {
            titleLabel(title, lineLimit: isTitleExpanded ? 4 : 2)
                .onTapGesture {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        isTitleExpanded.toggle()
                    }
                }
                .accessibilityIdentifier("player.portrait.title")
        }
    }

    private func titleLabel(_ title: String, lineLimit: Int) -> some View {
        Text(verbatim: title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white.opacity(0.95))
            .lineLimit(lineLimit)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            .contentShape(Rectangle())
    }

    private var portraitSummarySubRow: some View {
        let badge = context?.summaryBadgeText?.portraitNonEmpty
        let descPreview = context?.descriptionPreview?.portraitNonEmpty
        let statsSummary = context?.statsSummary?.portraitNonEmpty
        let hasCapsule = badge != nil || descPreview != nil || canOpenDetails
        let accessibilityID = (badge != nil && descPreview == nil)
            ? "player.portrait.episodesBadge"
            : "player.portrait.descriptionEntry"

        return ZStack(alignment: .leading) {
            if hasCapsule {
                portraitSummaryCapsuleHost(
                    badge: badge,
                    descPreview: descPreview,
                    statsSummary: statsSummary,
                    accessibilityID: accessibilityID
                )
                .transition(.opacity)
            } else if let statsSummary {
                Text(verbatim: statsSummary)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .transition(.opacity)
            } else {
                Color.clear
                    .frame(height: 24)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: 24, alignment: .leading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: canOpenDetails)
    }

    @ViewBuilder
    private func portraitSummaryCapsuleHost(
        badge: String?,
        descPreview: String?,
        statsSummary: String?,
        accessibilityID: String
    ) -> some View {
        let row = portraitSummaryCapsuleContent(
            badge: badge,
            descPreview: descPreview,
            statsSummary: statsSummary
        )
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background { summaryCapsuleSurface }
        .contentShape(Capsule())

        if canOpenDetails {
            Button(action: openDetailsSheet) {
                row
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityID)
        } else {
            row
                .accessibilityIdentifier(accessibilityID)
        }
    }

    private var summaryCapsuleSurface: some View {
        Capsule()
            .fill(Color.black.opacity(0.32))
            .overlay {
                Capsule()
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            }
    }

    private func portraitSummaryCapsuleContent(
        badge: String?,
        descPreview: String?,
        statsSummary: String?
    ) -> some View {
        let middleText = descPreview ?? statsSummary
        return HStack(spacing: 6) {
            if let badge {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: badge)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                    if middleText == nil && !canOpenDetails {
                        Text("Episodes")
                            .font(.caption2.weight(.medium))
                    }
                }
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize()
            }

            if let middleText {
                if badge != nil {
                    Rectangle()
                        .fill(.white.opacity(0.22))
                        .frame(width: 1, height: 11)
                }
                Text(verbatim: middleText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if canOpenDetails {
                HStack(spacing: 2) {
                    Text(badge != nil && descPreview == nil ? "Episodes" : "Details")
                        .font(.caption2.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize()
            }
        }
    }

    private func rightActionRail(context: PlayerPortraitFullscreenContext) -> some View {
        VStack(spacing: PlayerPortraitChromePolicy.rightRailItemSpacing) {
            PortraitRailLikeButton(
                isLiked: context.isLiked,
                count: context.likeCount,
                externalActionInFlight: tripleRequestInFlight,
                holdProgress: $tripleHoldProgress,
                onTap: {
                    await context.onToggleLike?()
                },
                onTripleCombo: {
                    guard !tripleRequestInFlight, let triple = context.onTripleCombo else { return }
                    tripleRequestInFlight = true
                    _ = await triple()
                    tripleRequestInFlight = false
                }
            )

            railActionButton(
                systemName: (context.isCoined || tripleHoldProgress > 0.35) ? "b.circle.fill" : "b.circle",
                isActive: context.isCoined || tripleHoldProgress > 0.35,
                caption: context.coinCount > 0 ? FormatUtils.viewCount(context.coinCount) : String(localized: "Coin"),
                accessibilityTitle: "Coin",
                accessibilityValue: Text(context.coinCount, format: .number),
                accessibilityID: "player.portrait.coin",
                disabled: coinRequestInFlight || tripleRequestInFlight || context.onGiveCoin == nil
            ) {
                if context.canGiveTwoCoins {
                    showCoinDialog = true
                } else {
                    giveCoin(1)
                }
            }

            railActionButton(
                systemName: (context.isFavorited || tripleHoldProgress > 0.65) ? "star.fill" : "star",
                isActive: context.isFavorited || tripleHoldProgress > 0.65,
                caption: context.favoriteCount > 0
                    ? FormatUtils.viewCount(context.favoriteCount)
                    : String(localized: "Favorite"),
                accessibilityTitle: "Favorite",
                accessibilityValue: Text(context.favoriteCount, format: .number),
                accessibilityID: "player.portrait.favorite",
                disabled: favoriteRequestInFlight || tripleRequestInFlight || context.onRequestFavoriteSheet == nil
            ) {
                openFavoriteSheet(context: context)
            }

            railActionButton(
                systemName: "text.bubble",
                isActive: false,
                caption: context.replyCount > 0
                    ? FormatUtils.viewCount(context.replyCount)
                    : String(localized: "Comments"),
                accessibilityTitle: "Comments",
                accessibilityValue: Text(context.replyCount, format: .number),
                accessibilityID: "player.portrait.comments",
                disabled: context.commentsClosed || context.makeCommentsSheetView == nil
            ) {
                showCommentsSheet = true
            }
            .opacity(context.commentsClosed ? 0.45 : 1.0)

            railShareMenu(context: context)
        }
    }

    private func railActionButton(
        systemName: String,
        isActive: Bool,
        caption: String,
        accessibilityTitle: LocalizedStringKey,
        accessibilityValue: Text,
        accessibilityID: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isActive ? Color.biliAccent : .white)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                Text(verbatim: caption)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func railShareMenu(context: PlayerPortraitFullscreenContext) -> some View {
        let caption = context.shareCount > 0
            ? FormatUtils.viewCount(context.shareCount)
            : String(localized: "Share")

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if context.makeShareSheetView != nil {
                showShareSheet = true
            } else {
                let shareURLString = context.bvid.portraitNonEmpty.map { "https://www.bilibili.com/video/\($0)" }
                if let shareURLString, let url = URL(string: shareURLString) {
                    let accent = UIColor(Color.biliAccent).resolvedColor(with: UITraitCollection.current)
                    let source = SwiftPiliLinkActivityItemSource(
                        url: url,
                        title: resolvedTitle ?? "",
                        uploader: resolvedUpName ?? "",
                        accent: accent
                    )
                    ActivitySharePresenter.present(items: [source]) { completed in
                        guard completed else { return }
                        Task { await context.onRecordShare?() }
                    }
                }
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "arrowshape.turn.up.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                Text(verbatim: caption)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.portrait.share")
        .accessibilityLabel(Text("Share"))
        .accessibilityValue(Text(context.shareCount, format: .number))
    }

    // MARK: - Zone 4b: Floating Bottom Danmaku Dock

    @ViewBuilder
    private var bottomDanmakuDock: some View {
        let bottomPadding = PlayerPortraitChromePolicy.bottomDockBottomPadding(bottomSafeArea: chromeInsets.bottom)
        if player.mode.usesOnlineVODServices || hasDanmakuSupport {
            HStack(spacing: 10) {
                if player.mode.usesOnlineVODServices {
                    if AuthManager.shared.isLoggedIn {
                        let draftPreview = inlineDanmakuDraft.portraitNonEmpty
                        Button {
                            if !danmakuEnabled {
                                danmakuEnabled = true
                            }
                            player.fullscreenDanmakuComposerPresented = true
                        } label: {
                            if let draftPreview {
                                danmakuDockDraftCapsuleLabel(draft: draftPreview)
                            } else {
                                danmakuDockCapsuleLabel(
                                    text: danmakuEnabled ? "Send a friendly danmaku..." : "Danmaku Off"
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("player.portrait.sendDanmaku")
                        .accessibilityLabel(Text("Send danmaku"))
                    } else {
                        Button {
                            if player.isFullscreen {
                                player.requestLoginFromFullscreen(sceneID: appSceneID)
                            } else {
                                context?.onRequestLogin?()
                            }
                        } label: {
                            danmakuDockCapsuleLabel(text: "Log in to send danmaku")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("player.portrait.sendDanmaku")
                        .accessibilityLabel(Text("Log in to send danmaku"))
                    }
                } else {
                    Spacer(minLength: 0)
                }

                if hasDanmakuSupport {
                    Button {
                        danmakuEnabled.toggle()
                    } label: {
                        DanmakuSymbolIcon(
                            isOn: danmakuEnabled,
                            fontSize: 13.5,
                            activeColor: Color.biliAccent,
                            inactiveColor: .white.opacity(0.88)
                        )
                        .frame(width: 38, height: 38)
                        .background { danmakuDockSurface(Circle()) }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .danmakuToggleAccessibility(isOn: danmakuEnabled)
                    .accessibilityIdentifier("player.portrait.danmakuToggle")
                }
            }
            .padding(.horizontal, PlayerPortraitChromePolicy.bottomDockHorizontalPadding)
            .padding(.top, PlayerPortraitChromePolicy.bottomDockTopPadding)
            .padding(.bottom, bottomPadding)
        } else {
            Color.clear
                .frame(height: max(PlayerPortraitChromePolicy.noDanmakuBottomFloor, chromeInsets.bottom))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func danmakuDockDraftCapsuleLabel(draft: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.line")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.biliAccent)
            Text(verbatim: draft)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background { danmakuDockSurface(Capsule()) }
        .frame(minHeight: PlayerPortraitChromePolicy.bottomDockHeight)
        .contentShape(Rectangle())
    }

    private func danmakuDockCapsuleLabel(text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: DanmakuSymbolIcon.inactiveSymbolName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background { danmakuDockSurface(Capsule()) }
        .frame(minHeight: PlayerPortraitChromePolicy.bottomDockHeight)
        .contentShape(Rectangle())
    }

    private func danmakuDockSurface<S: InsettableShape>(_ shape: S) -> some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.black.opacity(0.28))
        }
        .overlay {
            shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Zone 5: Center Pause Indicator

    private var centerPauseIndicator: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.38))
                .frame(width: 54, height: 54)
            Image(systemName: "play.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.92))
                .offset(x: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Actions & Enhancement Scope

    private func openDetailsSheet() {
        if context?.makeDetailsSheetView != nil {
            context?.onOpenDetailsSheet?()
            showDetailsSheet = true
        } else if let onOpen = context?.onOpenDetailsSheet {
            onOpen()
        }
    }

    private func submitInlineImmersiveDanmaku() {
        guard isCurrentOwner,
              context?.isInRouteImmersiveStage == true,
              player.mode.usesOnlineVODServices,
              !inlineDanmakuSend.isSending else { return }
        let submittedLoadGeneration = player.loadGeneration
        let submittedOwnerLease = screenLease
        let submittedSession = AuthManager.shared.sessionGeneration
        guard let text = inlineDanmakuSend.begin(draft: inlineDanmakuDraft) else {
            dismissInlineImmersiveDanmakuComposer(clearDraft: true)
            return
        }
        Task {
            let message = await player.sendDanmaku(text: text)
            inlineDanmakuSend.settle()
            guard isCurrentOwner,
                  let submittedOwnerLease,
                  player.isCurrentOwner(submittedOwnerLease),
                  player.loadGeneration == submittedLoadGeneration,
                  AuthManager.shared.sessionGeneration == submittedSession else {
                inlineDanmakuDraft = ""
                return
            }
            if let message {
                inlineDanmakuDraft = text
                player.fullscreenDanmakuComposerPresented = false
                inlineDanmakuNotice = DanmakuNotice(text: message)
            } else {
                inlineDanmakuDraft = ""
                player.fullscreenDanmakuComposerPresented = false
                inlineDanmakuNotice = DanmakuNotice(text: String(localized: "Danmaku sent"))
            }
        }
    }

    private func inlineImmersiveDanmakuFocusLost() {
        guard isCurrentOwner,
              context?.isInRouteImmersiveStage == true,
              !inlineDanmakuSend.isSending,
              player.fullscreenDanmakuComposerPresented else { return }
        dismissInlineImmersiveDanmakuComposer(clearDraft: false)
    }

    private func dismissInlineImmersiveDanmakuComposer(clearDraft: Bool) {
        if clearDraft, !inlineDanmakuSend.isSending {
            inlineDanmakuDraft = ""
        }
        if isCurrentOwner, !player.isFullscreen, player.fullscreenDanmakuComposerPresented {
            player.fullscreenDanmakuComposerPresented = false
        }
    }

    private func giveCoin(_ count: Int) {
        guard !coinRequestInFlight, let onGiveCoin = context?.onGiveCoin else { return }
        Task {
            coinRequestInFlight = true
            await onGiveCoin(count)
            coinRequestInFlight = false
        }
    }

    private func openFavoriteSheet(context: PlayerPortraitFullscreenContext) {
        guard !favoriteRequestInFlight,
              let requestFolders = context.onRequestFavoriteSheet else { return }
        Task {
            favoriteRequestInFlight = true
            let fetched = await requestFolders()
            favoriteRequestInFlight = false
            let mapped = fetched.map { folder in
                FavFolderListResult.FavFolder(
                    id: folder.id,
                    title: folder.title,
                    mediaCount: folder.mediaCount,
                    favState: folder.attr
                )
            }
            favoriteSheetFolders = mapped
            favoriteSheetInitialSelection = Set(mapped.filter(\.containsVideo).map(\.id))
            showFavoriteSheet = true
        }
    }

    private func reloadFavoriteSheetFolders() async -> [FavFolderListResult.FavFolder] {
        if let requestFolders = context?.onRequestFavoriteSheet {
            let fetched = await requestFolders()
            let mapped = fetched.map { folder in
                FavFolderListResult.FavFolder(
                    id: folder.id,
                    title: folder.title,
                    mediaCount: folder.mediaCount,
                    favState: folder.attr
                )
            }
            favoriteSheetFolders = mapped
            return mapped
        }
        if let aid = context?.aid, aid > 0,
           let fetched = try? await VideoAPI.getFavFolders(aid: aid) {
            favoriteSheetFolders = fetched
            return fetched
        }
        return favoriteSheetFolders
    }
}

// MARK: - Portrait Rail Like + Triple-Combo Hold Button

private struct PortraitRailLikeButton: View {
    let isLiked: Bool
    let count: Int
    let externalActionInFlight: Bool
    @Binding var holdProgress: CGFloat
    let onTap: () async -> Void
    let onTripleCombo: () async -> Void

    @AppMotion private var motion
    @State private var tapInFlight = false
    @State private var holdTask: Task<Void, Never>?
    @State private var activePressID: UUID?
    @State private var didFireLongPress = false
    @State private var pressCancelledByDrag = false
    @State private var didEngageHoldHaptics = false
    @GestureState private var isPressing = false

    private static let holdDurationSeconds: Double = 0.85
    private static let ringDelayMs = 150
    private static let maxHoldDistance: CGFloat = 24

    var body: some View {
        let isCharging = holdProgress > 0.01
        let active = isLiked || isCharging
        let caption = count > 0 ? FormatUtils.viewCount(count) : String(localized: "Like")

        let base = VStack(spacing: 4) {
            likeIcon(isCharging: isCharging, active: active)
            Text(verbatim: caption)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .gesture(pressHoldGesture)
        .onChange(of: isPressing) { _, pressing in
            handlePressStateChange(pressing: pressing)
        }
        .onDisappear {
            cancelHoldAnimation(resetInstantly: true)
        }

        return applyAccessibility(to: base)
    }

    private func likeIcon(isCharging: Bool, active: Bool) -> some View {
        ZStack {
            if isCharging {
                Circle()
                    .stroke(Color.biliAccent.opacity(0.28), lineWidth: 2.2)
                    .frame(width: 28, height: 28)
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(
                        Color.biliAccent,
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 28, height: 28)
            }

            Image(systemName: active ? "hand.thumbsup.fill" : "hand.thumbsup")
                .font(.system(size: isCharging ? 17 : 22, weight: .semibold))
                .foregroundStyle(active ? Color.biliAccent : .white)
                .scaleEffect(isCharging ? (1.0 + 0.08 * holdProgress) : 1.0)
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        }
        .frame(width: 30, height: 30)
    }

    private var pressHoldGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPressing) { _, pressing, _ in
                pressing = true
            }
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if distance > Self.maxHoldDistance, !pressCancelledByDrag {
                    pressCancelledByDrag = true
                    cancelHoldAnimation(resetInstantly: false)
                }
            }
            .onEnded { value in
                let distance = hypot(value.translation.width, value.translation.height)
                cancelHoldAnimation(resetInstantly: false)
                guard !didFireLongPress,
                      !pressCancelledByDrag,
                      distance <= Self.maxHoldDistance else {
                    return
                }
                triggerLikeTap()
            }
    }

    private func applyAccessibility<Content: View>(to content: Content) -> some View {
        content
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.portrait.like")
            .accessibilityAddTraits(isLiked ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(Text("Like"))
            .accessibilityHint(Text("Hold for Triple Combo"))
            .accessibilityValue(Text(count, format: .number))
            .accessibilityAction {
                triggerLikeTap()
            }
            .accessibilityAction(named: Text("Triple Combo")) {
                Task { await onTripleCombo() }
            }
    }

    private func handlePressStateChange(pressing: Bool) {
        if pressing {
            let pressID = UUID()
            activePressID = pressID
            didFireLongPress = false
            pressCancelledByDrag = false
            startHoldAnimation(pressID: pressID)
        } else {
            activePressID = nil
            cancelHoldAnimation(resetInstantly: false)
        }
    }

    private func triggerLikeTap() {
        guard !tapInFlight, !externalActionInFlight else { return }
        Task {
            tapInFlight = true
            await onTap()
            tapInFlight = false
        }
    }

    private func startHoldAnimation(pressID: UUID) {
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Self.ringDelayMs))
            guard !Task.isCancelled, activePressID == pressID, !pressCancelledByDrag else { return }
            didEngageHoldHaptics = true
            let remaining = max(0.2, Self.holdDurationSeconds - Double(Self.ringDelayMs) / 1000.0)
            let totalSteps = 10
            let stepDuration = remaining / Double(totalSteps)
            let stepMilliseconds = max(16, Int((stepDuration * 1000).rounded()))
            for step in 1...totalSteps {
                let progress = CGFloat(step) / CGFloat(totalSteps)
                PlayerHapticsManager.shared.updateTripleComboHold(progress: progress)
                withAnimation(motion.animation(normal: .linear(duration: stepDuration))) {
                    holdProgress = progress
                }
                try? await Task.sleep(for: .milliseconds(stepMilliseconds))
                guard !Task.isCancelled, activePressID == pressID, !pressCancelledByDrag else { return }
            }
            didFireLongPress = true
            didEngageHoldHaptics = false
            activePressID = nil
            cancelHoldAnimation(resetInstantly: false, notifyHapticsCancel: false)
            PlayerHapticsManager.shared.playTripleComboSuccess()
            await onTripleCombo()
        }
    }

    private func cancelHoldAnimation(resetInstantly: Bool, notifyHapticsCancel: Bool = true) {
        holdTask?.cancel()
        holdTask = nil
        if notifyHapticsCancel, didEngageHoldHaptics {
            didEngageHoldHaptics = false
            PlayerHapticsManager.shared.cancelTripleComboHold()
        }
        if resetInstantly {
            holdProgress = 0
        } else {
            withAnimation(motion.animation(normal: .easeOut(duration: 0.16))) {
                holdProgress = 0
            }
        }
    }
}

// MARK: - Double-Tap Like Burst

private struct PortraitDoubleTapLikeBurstView: View {
    let pulse: PortraitDoubleTapPulse

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 0.45
    @State private var opacity: Double = 0.0
    @State private var yRise: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let point = clampedPosition(in: proxy.size)
            Image(systemName: "hand.thumbsup.fill")
                .font(.system(size: 56, weight: .bold))
                .foregroundStyle(Color.biliAccent)
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                .scaleEffect(scale)
                .opacity(opacity)
                .offset(y: yRise)
                .position(point)
        }
        .task(id: pulse.id) {
            if reduceMotion {
                scale = 1.0
                opacity = 0.95
                try? await Task.sleep(for: .milliseconds(360))
                guard !Task.isCancelled else { return }
                opacity = 0
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.56)) {
                    scale = 1.12
                    opacity = 1.0
                }
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.34)) {
                    scale = 1.24
                    yRise = -24
                    opacity = 0.0
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func clampedPosition(in size: CGSize) -> CGPoint {
        PlayerPortraitChromePolicy.clampedBurstPosition(pulse.location, in: size)
    }
}

// MARK: - Zone 4: Edge-to-Edge Portrait Hairline Seek Bar

private struct PortraitHairlineSeekBar: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let gestureDisplay: PlayerGestureDisplay
    @Binding var isDraggingBar: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @AppStorage(PlayerPlaybackPreferences.highEnergyBarEnabledKey) private var highEnergyBarEnabled = true
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage(PlayerPlaybackPreferences.speedCapsulePersistenceKey) private var speedCapsulePersistenceRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false
    @AppMotion private var motion

    @State private var barWidth: CGFloat = 0
    @State private var isVisible = false
    @State private var scrubInteraction: ScrubInteraction?
    @State private var scrubProgress: Double?
    @State private var lastDragX: CGFloat?
    @State private var currentSpeedMultiplier: Double = 1.0
    @State private var dragRejectedForVerticalPaging = false
    @State private var lastScrubFraction: Double?
    @State private var retainedSpeedCapsuleText: String?
    @State private var speedCapsuleCollapseTask: Task<Void, Never>?
    @State private var measuredSpeedCapsuleText: String?
    @State private var measuredSpeedCapsuleWidth: CGFloat = 0
    @GestureState private var isTouchingBar = false

    private static let speedCapsuleHeight: CGFloat = 16
    private static let speedCapsuleFontSize: CGFloat = 9.5
    private static let speedCapsuleHorizontalPadding: CGFloat = 7.5
    private static let speedCapsuleEdgeInset: CGFloat = 4

    private var isOwner: Bool { isCurrentOwner && player.ownerKey == owner }

    private var isActiveScrub: Bool {
        isDraggingBar || gestureDisplay.isSeeking
    }

    private var effectiveLoadingDisplayMode: PlayerLoadingDisplayMode {
        _ = loadingDisplayModeRaw
        _ = legacyShowNetworkSpeed
        return PlayerPlaybackPreferences.loadingDisplayMode
    }

    private var isLoadingTrack: Bool {
        player.isBuffering
            || (effectiveLoadingDisplayMode == .seekBarCapsule && !player.hasRenderedFirstFrame)
    }

    private var effectiveSpeedCapsulePersistence: PlayerSpeedCapsulePersistence {
        PlayerSpeedCapsulePersistence(rawValue: speedCapsulePersistenceRaw) ?? .bufferingOrControlsOnly
    }

    private var isSpeedCapsuleAllowed: Bool {
        PlayerSeekStripPresentationPolicy.shouldExpandThumbSpeedCapsule(
            loadingDisplayMode: effectiveLoadingDisplayMode,
            persistence: effectiveSpeedCapsulePersistence,
            mode: player.mode,
            isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
            playbackEnded: player.playbackEnded,
            isLoadingOrBuffering: (player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded,
            controlsOrScrubActive: isActiveScrub
        )
    }

    private var liveSpeedCapsuleText: String? {
        PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
            loadingDisplayMode: effectiveLoadingDisplayMode,
            persistence: effectiveSpeedCapsulePersistence,
            mode: player.mode,
            isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
            playbackEnded: player.playbackEnded,
            isLoadingOrBuffering: (player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded,
            controlsOrScrubActive: isActiveScrub,
            networkSpeedBytesPerSecond: player.stats.networkSpeed
        )
    }

    private var displayedSpeedCapsuleText: String? {
        guard isSpeedCapsuleAllowed else {
            return nil
        }
        return liveSpeedCapsuleText ?? retainedSpeedCapsuleText
    }

    private var scrubAnimation: Animation? {
        motion.animation(normal: .easeInOut(duration: 0.16))
    }

    private var thumbMorphAnimation: Animation? {
        motion.animation(normal: .spring(response: 0.28, dampingFraction: 0.84))
    }

    private struct HighEnergyFetchIdentity: Equatable {
        let key: PlayerHighEnergyStore.ContentKey?
        let hasDuration: Bool
        let isOffline: Bool
        let enabled: Bool
    }

    private var highEnergyFetchIdentity: HighEnergyFetchIdentity {
        HighEnergyFetchIdentity(
            key: highEnergyKey,
            hasDuration: player.duration.isFinite && player.duration > 0,
            isOffline: player.mode == .offline,
            enabled: highEnergyBarEnabled
        )
    }

    var body: some View {
        let interval = samplingInterval(
            sceneIsActive: scenePhase == .active,
            isVisible: isVisible,
            width: barWidth,
            displayScale: displayScale
        )
        let chapterFractions = VideoChapter.tickFractions(
            for: player.videoChapters,
            duration: player.duration
        )
        let highEnergyPoints = currentHighEnergyPoints

        let timeline = TimelineView(.animation(minimumInterval: interval ?? 0.25, paused: interval == nil)) { _ in
            let shown = projection(samplingClock: interval != nil)
            trackStrip(
                progress: shown.progress,
                buffered: shown.buffered,
                chapterFractions: chapterFractions,
                highEnergyPoints: highEnergyPoints
            )
        }
        .overlay(alignment: .bottom) {
            if isActiveScrub {
                scrubPreviewOverlay
                    .padding(.bottom, (highEnergyBarEnabled && highEnergyPoints.count >= 2) ? 34 : 28)
                    .transition(.opacity)
            }
        }
        .animation(scrubAnimation, value: isActiveScrub)

        return applySpeedCapsuleModifiers(to: applySeekLifecycleModifiers(to: timeline))
    }

    private func applySpeedCapsuleModifiers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: liveSpeedCapsuleText, initial: true) { _, nextText in
                syncSpeedCapsuleText(nextText)
            }
            .onChange(of: effectiveLoadingDisplayMode) { _, mode in
                if mode != .seekBarCapsule {
                    cancelSpeedCapsuleHold(clearRetained: true)
                } else {
                    syncSpeedCapsuleText(liveSpeedCapsuleText)
                }
            }
            .onChange(of: player.loadGeneration) { _, _ in
                cancelSpeedCapsuleHold(clearRetained: true)
                if let live = liveSpeedCapsuleText {
                    retainedSpeedCapsuleText = live
                }
            }
            .onDisappear {
                cancelSpeedCapsuleHold(clearRetained: true)
            }
    }

    private func syncSpeedCapsuleText(_ liveText: String?) {
        guard effectiveLoadingDisplayMode == .seekBarCapsule,
              player.mode != .offline else {
            cancelSpeedCapsuleHold(clearRetained: true)
            return
        }
        if let liveText {
            cancelSpeedCapsuleHold(clearRetained: false)
            retainedSpeedCapsuleText = liveText
            return
        }
        guard retainedSpeedCapsuleText != nil, speedCapsuleCollapseTask == nil else { return }
        speedCapsuleCollapseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlayerBufferingPresentationPolicy.thumbSpeedCollapseDelay))
            guard !Task.isCancelled else { return }
            retainedSpeedCapsuleText = nil
            speedCapsuleCollapseTask = nil
        }
    }

    private func cancelSpeedCapsuleHold(clearRetained: Bool) {
        speedCapsuleCollapseTask?.cancel()
        speedCapsuleCollapseTask = nil
        if clearRetained {
            retainedSpeedCapsuleText = nil
        }
    }

    private func applySeekLifecycleModifiers<Content: View>(to content: Content) -> some View {
        content
            .task(id: highEnergyFetchIdentity) {
                guard highEnergyBarEnabled, let key = highEnergyKey else { return }
                triggerHighEnergyFetch()
                while !Task.isCancelled {
                    guard PlayerHighEnergyStore.shared.canAcceptDanmakuFallback(
                        aid: key.aid,
                        cid: key.cid
                    ) else {
                        break
                    }
                    PlayerHighEnergyStore.shared.syncDanmakuFallback(
                        aid: key.aid,
                        cid: key.cid,
                        danmakuStore: player.danmakuStore,
                        duration: player.duration
                    )
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
            .onChange(of: isActiveScrub) { _, scrubbing in
                if scrubbing, highEnergyBarEnabled {
                    triggerHighEnergyFetch()
                }
            }
            .onAppear { isVisible = true }
            .onChange(of: isTouchingBar) { _, touching in
                if !touching {
                    finishScrub()
                }
            }
            .onChange(of: scrubSource) { _, current in
                guard case .active(let source) = scrubInteraction, source != current else { return }
                scrubInteraction = .retired
                resetLocalScrubState()
                isDraggingBar = false
                gestureDisplay.cancelSeek()
            }
            .onDisappear {
                isVisible = false
                if case .active = scrubInteraction {
                    gestureDisplay.cancelSeek()
                }
                scrubInteraction = nil
                resetLocalScrubState()
                isDraggingBar = false
            }
    }

    private var highEnergyKey: PlayerHighEnergyStore.ContentKey? {
        guard highEnergyBarEnabled,
              let cid = player.currentCid, cid > 0 else {
            return nil
        }
        switch player.mode {
        case .vod:
            guard let aid = player.currentAid, aid > 0 else { return nil }
            return PlayerHighEnergyStore.ContentKey(aid: aid, cid: cid)
        case .offline:
            return PlayerHighEnergyStore.ContentKey(aid: player.currentAid ?? 0, cid: cid)
        case .live:
            return nil
        }
    }

    private var currentHighEnergyPoints: [CGFloat] {
        guard highEnergyBarEnabled, let key = highEnergyKey else { return [] }
        return PlayerHighEnergyStore.shared.points(aid: key.aid, cid: key.cid)
    }

    private func triggerHighEnergyFetch() {
        guard highEnergyBarEnabled, let key = highEnergyKey else { return }
        PlayerHighEnergyStore.shared.loadIfNeeded(
            aid: key.aid,
            cid: key.cid,
            danmakuStore: player.danmakuStore,
            duration: player.duration,
            isOffline: player.mode == .offline
        )
    }

    private func trackStrip(
        progress: Double,
        buffered: Double,
        chapterFractions: [Double],
        highEnergyPoints: [CGFloat]
    ) -> some View {
        let clampedProgress = progress.isFinite ? min(max(progress, 0), 1) : 0
        let clampedBuffered = buffered.isFinite ? min(max(buffered, 0), 1) : 0
        let displayedBuffered = isActiveScrub ? clampedBuffered : max(clampedProgress, clampedBuffered)
        let knobSize: CGFloat = 15

        return GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let playedWidth = CGFloat(clampedProgress) * width
            let bufferedWidth = CGFloat(displayedBuffered) * width
            let chapterSegments = PlayerFineScrubbingPolicy.chapterSegments(
                fractions: chapterFractions,
                totalWidth: width,
                gapWidth: 2.5
            )
            let hasChapters = chapterSegments.count > 1
            let maxTrackHeight: CGFloat = if isActiveScrub {
                hasChapters ? 7.5 : 7.0
            } else {
                2.5
            }
            let activeChapterIndex = (isActiveScrub && hasChapters)
                ? PlayerFineScrubbingPolicy.activeChapterIndex(at: clampedProgress, segments: chapterSegments)
                : nil
            let activeSpeedText = displayedSpeedCapsuleText
            let isCapsule = activeSpeedText != nil
            let thumbCenterX = resolvedThumbCenterX(
                playedWidth: playedWidth,
                totalWidth: width,
                knobSize: knobSize,
                speedText: activeSpeedText
            )

            trackCapsule(
                width: width,
                playedWidth: playedWidth,
                bufferedWidth: bufferedWidth,
                maxTrackHeight: maxTrackHeight,
                chapterSegments: chapterSegments,
                activeChapterIndex: activeChapterIndex
            )
            .overlay(alignment: .bottom) {
                portraitHighEnergyOverlay(
                    points: highEnergyPoints,
                    playedWidth: playedWidth,
                    totalWidth: width,
                    trackHeight: maxTrackHeight
                )
            }
            .overlay(alignment: .leading) {
                ZStack {
                    if isActiveScrub || isCapsule {
                        portraitPlayheadThumb(
                            centerX: thumbCenterX,
                            knobSize: knobSize,
                            speedText: activeSpeedText
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .animation(thumbMorphAnimation, value: isCapsule)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(seekBarGesture(width: width, clampedProgress: clampedProgress, chapterFractions: chapterFractions))
            .onAppear { barWidth = width }
            .onChange(of: width) { _, newWidth in barWidth = newWidth }
        }
        .frame(height: PlayerPortraitChromePolicy.seekBarHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("player.portrait.seekBar")
        .accessibilityLabel(Text("Playback position"))
        .accessibilityValue(Text("\(Int((clampedProgress * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            let next: Double
            switch direction {
            case .increment:
                next = min(1, clampedProgress + 0.05)
            case .decrement:
                next = max(0, clampedProgress - 0.05)
            @unknown default:
                return
            }
            updateScrub(next, chapterFractions: chapterFractions)
            finishScrub()
        }
    }

    @ViewBuilder
    private func portraitHighEnergyOverlay(
        points: [CGFloat],
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        trackHeight: CGFloat
    ) -> some View {
        if isActiveScrub, highEnergyBarEnabled, points.count >= 2 {
            HighEnergyCurveOverlay(
                points: points,
                playedWidth: playedWidth,
                totalWidth: totalWidth,
                height: 13,
                showsTopContrastStroke: true
            )
            .padding(.bottom, trackHeight + 1)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func resolvedThumbCenterX(
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        knobSize: CGFloat,
        speedText: String?
    ) -> CGFloat {
        guard let speedText else {
            return PlayerFineScrubbingPolicy.clampedKnobCenterX(
                playedWidth: playedWidth,
                totalWidth: totalWidth,
                knobSize: knobSize
            )
        }
        let estimated = Self.estimatedSpeedCapsuleWidth(for: speedText)
        let measured = (measuredSpeedCapsuleText == speedText && measuredSpeedCapsuleWidth > 1)
            ? measuredSpeedCapsuleWidth
            : 0
        return Self.clampedSpeedCapsuleCenterX(
            playedWidth: playedWidth,
            totalWidth: totalWidth,
            capsuleWidth: max(estimated, measured)
        )
    }

    private static func estimatedSpeedCapsuleWidth(for text: String) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: speedCapsuleFontSize, weight: .bold)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        return max(speedCapsuleHeight, ceil(textWidth) + speedCapsuleHorizontalPadding * 2 + 2)
    }

    private static func clampedSpeedCapsuleCenterX(
        playedWidth: CGFloat,
        totalWidth: CGFloat,
        capsuleWidth: CGFloat
    ) -> CGFloat {
        let safeTotal = totalWidth.isFinite ? max(0, totalWidth) : 0
        let safeWidth = capsuleWidth.isFinite ? max(0, capsuleWidth) : 0
        let safePlayed = playedWidth.isFinite ? playedWidth : 0
        let halfWidth = safeWidth * 0.5
        let minCenter = min(halfWidth + speedCapsuleEdgeInset, safeTotal * 0.5)
        let maxCenter = max(minCenter, safeTotal - halfWidth - speedCapsuleEdgeInset)
        return min(max(safePlayed, minCenter), maxCenter)
    }

    private func portraitPlayheadThumb(
        centerX: CGFloat,
        knobSize: CGFloat,
        speedText: String?
    ) -> some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay {
                if let speedText {
                    portraitSpeedCapsuleSurface(speedText: speedText)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                } else {
                    portraitPlayheadDot(knobSize: knobSize)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .offset(x: centerX)
            .animation(thumbMorphAnimation, value: speedText)
            .transaction(value: centerX) { $0.animation = nil }
    }

    private func portraitPlayheadDot(knobSize: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.22))
                .frame(width: 22, height: 22)
            Circle()
                .fill(.white)
                .frame(width: knobSize, height: knobSize)
                .shadow(color: .black.opacity(0.45), radius: 2.5, y: 1)
        }
    }

    private func portraitSpeedCapsuleSurface(speedText: String) -> some View {
        portraitSpeedCapsuleLabel(speedText)
            .padding(.horizontal, Self.speedCapsuleHorizontalPadding)
            .frame(
                minWidth: Self.speedCapsuleHeight,
                minHeight: Self.speedCapsuleHeight,
                maxHeight: Self.speedCapsuleHeight
            )
            .fixedSize(horizontal: true, vertical: true)
            .background { portraitSpeedCapsuleBackground }
            .overlay { portraitSpeedCapsuleBorder }
            .shadow(color: .black.opacity(0.36), radius: 3, x: 0, y: 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
                guard measured.isFinite, measured > 1 else { return }
                if measuredSpeedCapsuleText != speedText || abs(measuredSpeedCapsuleWidth - measured) > 0.5 {
                    measuredSpeedCapsuleText = speedText
                    measuredSpeedCapsuleWidth = measured
                }
            }
    }

    private func portraitSpeedCapsuleLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Self.speedCapsuleFontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color.black.opacity(0.88))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
    }

    private var portraitSpeedCapsuleBackground: some View {
        ZStack {
            if isActiveScrub {
                Capsule(style: .continuous)
                    .fill(.white.opacity(0.22))
                    .padding(-3.5)
            }
            Capsule(style: .continuous)
                .fill(Color.white)
        }
    }

    private var portraitSpeedCapsuleBorder: some View {
        Capsule(style: .continuous)
            .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
    }

    private func trackCapsule(
        width: CGFloat,
        playedWidth: CGFloat,
        bufferedWidth: CGFloat,
        maxTrackHeight: CGFloat,
        chapterSegments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout],
        activeChapterIndex: Int?
    ) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.white.opacity(isActiveScrub ? 0.28 : 0.22))
            Rectangle()
                .fill(Color.white.opacity(isActiveScrub ? 0.45 : 0.38))
                .frame(width: max(0, bufferedWidth - playedWidth))
                .offset(x: playedWidth)
            Rectangle()
                .fill(Color.biliAccent.opacity(isActiveScrub ? 1.0 : 0.90))
                .frame(width: playedWidth)
            PlayerSeekBarBufferingShimmer(
                isActive: isLoadingTrack && !isActiveScrub,
                cornerRadius: maxTrackHeight * 0.5
            )
        }
        .frame(height: maxTrackHeight)
        .mask {
            chapterSegmentMask(
                segments: chapterSegments,
                activeIndex: activeChapterIndex,
                width: width,
                maxTrackHeight: maxTrackHeight
            )
        }
        .animation(scrubAnimation, value: isActiveScrub)
        .animation(scrubAnimation, value: activeChapterIndex)
    }

    @ViewBuilder
    private func chapterSegmentMask(
        segments: [PlayerFineScrubbingPolicy.ChapterSegmentLayout],
        activeIndex: Int?,
        width: CGFloat,
        maxTrackHeight: CGFloat
    ) -> some View {
        if segments.count <= 1 {
            Capsule()
                .frame(width: width, height: maxTrackHeight)
        } else {
            ZStack(alignment: .leading) {
                ForEach(segments, id: \.index) { seg in
                    let segHeight: CGFloat = if isActiveScrub {
                        seg.index == activeIndex ? 7.5 : 5.0
                    } else {
                        2.5
                    }
                    RoundedRectangle(cornerRadius: segHeight * 0.5, style: .continuous)
                        .frame(width: max(1, seg.width), height: segHeight)
                        .offset(x: seg.minX)
                }
            }
            .frame(width: width, height: maxTrackHeight, alignment: .leading)
            .transaction(value: width) { $0.animation = nil }
        }
    }

    private func seekBarGesture(
        width: CGFloat,
        clampedProgress: Double,
        chapterFractions: [Double]
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouchingBar) { _, touching, _ in touching = true }
            .onChanged { gesture in
                guard !dragRejectedForVerticalPaging else { return }
                if case .retired = scrubInteraction { return }
                let dx = abs(gesture.translation.width)
                let dy = abs(gesture.translation.height)
                if scrubInteraction == nil {
                    if dy >= 6, dy > dx {
                        dragRejectedForVerticalPaging = true
                        return
                    }
                    guard dx >= 6, dx >= dy else { return }
                    scrubProgress = clampedProgress
                    lastDragX = gesture.location.x
                    currentSpeedMultiplier = 1.0
                    gestureDisplay.scrubSpeedMultiplier = 1.0
                    updateScrub(clampedProgress, chapterFractions: chapterFractions)
                    return
                }
                let upwardOffset = max(0, -gesture.translation.height)
                let nextSpeed = PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: upwardOffset)
                if nextSpeed != currentSpeedMultiplier {
                    currentSpeedMultiplier = nextSpeed
                    gestureDisplay.scrubSpeedMultiplier = nextSpeed
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                let previousX = lastDragX ?? gesture.location.x
                let deltaX = gesture.location.x - previousX
                lastDragX = gesture.location.x
                let deltaFraction = Double(deltaX / width) * nextSpeed
                let baseProgress = scrubProgress ?? clampedProgress
                let fraction = min(max(baseProgress + deltaFraction, 0), 1)
                scrubProgress = fraction
                updateScrub(fraction, chapterFractions: chapterFractions)
            }
            .onEnded { gesture in
                if case .active = scrubInteraction {
                    finishScrub()
                    return
                }
                let isShortTap = !dragRejectedForVerticalPaging
                    && abs(gesture.translation.width) < 6
                    && abs(gesture.translation.height) < 6
                resetLocalScrubState()
                guard isShortTap,
                      scrubSource != nil,
                      !gestureDisplay.isSeeking,
                      player.duration.isFinite,
                      player.duration > 0 else {
                    return
                }
                let fraction = min(max(Double(gesture.location.x / width), 0), 1)
                UISelectionFeedbackGenerator().selectionChanged()
                player.seek(to: fraction * player.duration)
            }
    }

    private func resetLocalScrubState() {
        scrubProgress = nil
        lastDragX = nil
        currentSpeedMultiplier = 1.0
        dragRejectedForVerticalPaging = false
        lastScrubFraction = nil
    }

    private var scrubPreviewOverlay: some View {
        let loader = PlayerStoryboardPreviewLoader.shared
        let seekTime = gestureDisplay.seekValue
        let chapter = player.chapter(at: seekTime)
        let fineScrubBadge = PlayerFineScrubbingPolicy.localizedBadgeText(
            for: gestureDisplay.scrubSpeedMultiplier
        )
        return VStack(spacing: 6) {
            if let image = loader.previewImage {
                PlayerStoryboardThumbnailView(
                    image: image,
                    aspectRatio: loader.previewAspectRatio,
                    isFullscreen: true
                )
            }

            portraitTimeAndChapterPill(seekTime: seekTime, chapter: chapter)

            if let fineScrubBadge {
                PlayerFineScrubBadge(text: fineScrubBadge)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }

    private func portraitTimeAndChapterPill(
        seekTime: TimeInterval,
        chapter: VideoChapter?
    ) -> some View {
        VStack(spacing: 2) {
            Text(verbatim:
                "\(FormatUtils.duration(Int(seekTime))) / \(FormatUtils.duration(Int(player.duration)))"
            )
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)

            if let chapter {
                Text(verbatim: chapter.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .frame(maxWidth: 240)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Scrubbing State & Projection

    private struct ScrubSource: Equatable {
        let owner: PlayerOwnerLease
        let load: Int
        let backend: ObjectIdentifier
        let runtime: UInt64
    }

    private enum ScrubInteraction {
        case active(ScrubSource)
        case retired
    }

    private var scrubSource: ScrubSource? {
        guard isOwner,
              let lease = player.currentOwnerLease,
              lease.owner == owner,
              player.currentURL != nil,
              player.duration.isFinite,
              player.duration > 0,
              player.mode.isSeekable else {
            return nil
        }
        _ = player.playerGeneration
        let backend = player.backend
        return ScrubSource(
            owner: lease,
            load: player.loadGeneration,
            backend: ObjectIdentifier(backend),
            runtime: backend.runtimeGeneration
        )
    }

    private func updateScrub(_ fraction: Double, chapterFractions: [Double]) {
        guard let source = scrubSource else { return }
        switch scrubInteraction {
        case .none:
            guard !gestureDisplay.isSeeking else { return }
            scrubInteraction = .active(source)
            lastScrubFraction = fraction
            isDraggingBar = true
        case .active(let accepted):
            guard source == accepted, gestureDisplay.isSeeking else { return }
            if let previous = lastScrubFraction,
               Self.crossedChapterTick(from: previous, to: fraction, ticks: chapterFractions) {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            lastScrubFraction = fraction
        case .retired:
            return
        }
        gestureDisplay.scrub(fraction: fraction, duration: player.duration)
    }

    private static func crossedChapterTick(
        from previous: Double,
        to current: Double,
        ticks: [Double]
    ) -> Bool {
        guard previous != current, !ticks.isEmpty else { return false }
        return ticks.contains { tick in
            guard tick > 0.005, tick < 0.995 else { return false }
            return (previous < tick && current >= tick)
                || (previous > tick && current <= tick)
        }
    }

    private func finishScrub() {
        defer {
            scrubInteraction = nil
            resetLocalScrubState()
            isDraggingBar = false
        }
        guard case .active(let source) = scrubInteraction, gestureDisplay.isSeeking else { return }
        guard source == scrubSource else {
            gestureDisplay.cancelSeek()
            return
        }
        gestureDisplay.commitSeek { player.seek(to: $0) }
    }

    private struct Projection: Equatable {
        let progress: Double
        let buffered: Double
    }

    private func projection(samplingClock: Bool) -> Projection {
        guard isOwner, player.duration.isFinite, player.duration > 0 else {
            return Projection(progress: 0, buffered: 0)
        }
        let position = player.seekStripDisplayPosition(
            gestureDisplay: gestureDisplay,
            samplingClock: samplingClock
        )
        let end = player.seekStripBufferedEnd ?? 0
        return Projection(progress: position / player.duration, buffered: end / player.duration)
    }

    private func samplingInterval(
        sceneIsActive: Bool,
        isVisible: Bool,
        width: CGFloat,
        displayScale: CGFloat
    ) -> TimeInterval? {
        guard sceneIsActive, isVisible, isOwner,
              player.mode.isSeekable, player.currentURL != nil,
              player.duration.isFinite, player.duration > 0,
              width.isFinite, width > 0, displayScale.isFinite, displayScale > 0 else {
            return nil
        }
        if gestureDisplay.isSeeking { return BufferedTimeUIProjection.defaultCadence }
        guard player.canSampleSeekStripClock,
              player.playbackRate.isFinite, player.playbackRate > 0 else {
            return nil
        }
        let pixels = Double(width * displayScale)
        let interval = player.duration / pixels / Double(player.playbackRate)
        return min(max(interval, 1.0 / 60), BufferedTimeUIProjection.defaultCadence)
    }
}

private extension String {
    var portraitNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

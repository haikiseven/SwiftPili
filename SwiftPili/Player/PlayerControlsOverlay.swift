import SwiftUI

struct PlayerControlsScrim: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.46), location: 0),
                .init(color: .black.opacity(0.12), location: 0.14),
                .init(color: .clear, location: 0.30),
                .init(color: .clear, location: 0.54),
                .init(color: .black.opacity(0.18), location: 0.72),
                .init(color: .black.opacity(0.38), location: 0.86),
                .init(color: .black.opacity(0.56), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PlayerControlsOverlay: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let screenLease: PlayerOwnerLease?
    let presentationReceipt: PlayerPresentationReceipt?
    let fullscreenHostIdentity: UUID?
    let gestureDisplay: PlayerGestureDisplay
    let liveQualityControl: LiveQualityControl?
    let pageNavigationActions: PlayerPageNavigationActions?
    let showsAnimeOptions: Bool
    let chromeInsets: PlayerChromeInsets
    let transportPlacement: PlayerTransportPlacement
    let suppressTransportRow: Bool
    var containerHeight: CGFloat = 0
    var suppressScrubPreview: Bool = false
    var controlAnimation: Animation? = nil
    @Binding var danmakuPanelPresented: Bool
    @Binding var subtitlePanelPresented: Bool
    @Binding var showSponsorBlock: Bool

    var body: some View {
        ZStack {
            PlayerControlsScrim()

            VStack(spacing: 0) {
                PlayerTopControlBar(
                    player: player, screenLease: screenLease,
                    presentationReceipt: presentationReceipt, fullscreenHostIdentity: fullscreenHostIdentity,
                    liveQualityControl: liveQualityControl,
                    pageNavigationActions: pageNavigationActions,
                    showsAnimeOptions: showsAnimeOptions,
                    chromeInsets: chromeInsets,
                    danmakuPanelPresented: $danmakuPanelPresented,
                    subtitlePanelPresented: $subtitlePanelPresented,
                    showSponsorBlock: $showSponsorBlock
                )
                Spacer()
                if transportPlacement == .playerBottomEdge, !suppressTransportRow {
                    PlayerBottomControlBar(
                        player: player,
                        owner: owner,
                        isCurrentOwner: isCurrentOwner,
                        gestureDisplay: gestureDisplay,
                        chromeInsets: chromeInsets,
                        containerHeight: containerHeight,
                        suppressScrubPreview: suppressScrubPreview,
                        controlAnimation: controlAnimation
                    )
                }
            }
            .padding(.bottom, player.isFullscreen ? 8 : 0)
        }
        .ignoresSafeArea(.keyboard, edges: .all)
        .transition(.opacity)
    }
}

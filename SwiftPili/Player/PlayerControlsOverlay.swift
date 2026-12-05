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
    @Binding var playlistPanelPresented: Bool
    var onOpenComments: (() -> Void)? = nil
    var onOpenVideoEnhancementDrawer: ((PlayerVideoEnhancementPresentation) -> Void)? = nil
    var onOpenEqualizerDrawer: ((PlayerEqualizerDrawerRequest) -> Void)? = nil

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
                    showSponsorBlock: $showSponsorBlock,
                    playlistPanelPresented: $playlistPanelPresented,
                    onOpenComments: onOpenComments,
                    onOpenVideoEnhancementDrawer: onOpenVideoEnhancementDrawer,
                    onOpenEqualizerDrawer: onOpenEqualizerDrawer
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

struct PlayerLandscapeSideDrawerHost<Content: View>: View {
    let chromeInsets: PlayerChromeInsets
    let reduceMotion: Bool
    let controlAnimation: Animation?
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(controlAnimation) {
                        onDismiss()
                    }
                }

            drawerPanel
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .zIndex(3)
    }

    private var drawerPanel: some View {
        content()
            .offset(
                x: max(0, dragOffset.width),
                y: max(0, dragOffset.height)
            )
            .gesture(dismissDragGesture)
            .padding(.top, max(10, chromeInsets.top + 8))
            .padding(.trailing, 12 + chromeInsets.horizontal)
            .padding(.bottom, max(10, chromeInsets.bottom + 10))
    }

    private var dismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                dragOffset = value.translation
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedDx = value.predictedEndTranslation.width
                let predictedDy = value.predictedEndTranslation.height
                if dy > 44 || dx > 44 || predictedDy > 110 || predictedDx > 110 {
                    withAnimation(controlAnimation) {
                        onDismiss()
                    }
                } else {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.24)) {
                        dragOffset = .zero
                    }
                }
            }
    }
}

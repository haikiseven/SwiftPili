import SwiftUI

struct PlayerBottomControlBar: View {
    let player: PlayerViewModel
    let owner: String
    let isCurrentOwner: Bool
    let gestureDisplay: PlayerGestureDisplay
    let chromeInsets: PlayerChromeInsets
    var containerHeight: CGFloat = 0
    var suppressScrubPreview: Bool = false
    var controlAnimation: Animation? = nil
    @Environment(\.appSceneID) private var appSceneID
    @AppStorage(DanmakuFeatureGate.defaultsKey) private var danmakuEnabled = false

    var body: some View {
        VStack(spacing: 0) {
            PlayerTransportTimeRow(
                player: player,
                owner: owner,
                gestureDisplay: gestureDisplay
            )

            if player.isFullscreen && player.mode.isSeekable {
                PlayerSeekStrip(
                    player: player,
                    owner: owner,
                    isCurrentOwner: isCurrentOwner,
                    gestureDisplay: gestureDisplay,
                    chromeInsets: chromeInsets,
                    inlineCornerRadius: 0,
                    containerHeight: containerHeight,
                    suppressScrubPreview: suppressScrubPreview,
                    embeddedInBottomBar: true,
                    controlAnimation: controlAnimation
                )
            }

            transportButtonRow
        }
        .padding(.horizontal, (player.isFullscreen ? 0 : 12) + chromeInsets.horizontal)
        .padding(.bottom, bottomPadding)
        .padding(.top, player.isFullscreen ? 0 : 2)
    }

    private var transportButtonRow: some View {
        HStack(spacing: 4) {
            if let previousEpisode = player.onPreviousEpisode {
                Button {
                    player.cancelEndedAutoAdvance()
                    previousEpisode()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.body)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Previous Episode"))
            }

            Button { player.togglePlayPause() } label: {
                Image(
                    systemName: player.playbackEnded
                        ? "arrow.counterclockwise"
                        : (player.isPlaying ? "pause.fill" : "play.fill")
                )
                    .font(.title3)
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("player.playPause")
            .accessibilityLabel(
                player.playbackEnded
                    ? Text("Replay")
                    : (player.isPlaying ? Text("Pause") : Text("Play"))
            )

            if let nextEpisode = player.onNextEpisode {
                Button {
                    player.cancelEndedAutoAdvance()
                    nextEpisode()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.body)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Next Episode"))
            }

            if player.mode.isSeekable {
                Button { player.seek(to: max(0, player.displayTime - 10)) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(Text("Rewind 10 seconds"))

                Button { player.seek(to: min(player.duration, player.displayTime + 10)) } label: {
                    Image(systemName: "goforward.10")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(player.playbackEnded ? 0.35 : 1))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityHidden(true)
                }
                .disabled(player.playbackEnded)
                .accessibilityLabel(Text("Forward 10 seconds"))
            }

            if DetailDanmakuEntryPolicy.chromeShowsSendEntry(
                usesOnlineVODServices: player.mode.usesOnlineVODServices,
                danmakuEnabled: danmakuEnabled,
                isLoggedIn: AuthManager.shared.isLoggedIn,
                isFullscreen: player.isFullscreen
            ) {
                Button {
                    player.fullscreenDanmakuComposerPresented = true
                } label: {
                    Text("Send danmaku")
                        .playerChromeCapsule(minHeight: 44)
                }
                .accessibilityIdentifier("player.danmakuComposer")
                .accessibilityLabel(Text("Send danmaku"))
            } else if DetailDanmakuEntryPolicy.chromeShowsLoginToSend(
                usesOnlineVODServices: player.mode.usesOnlineVODServices,
                danmakuEnabled: danmakuEnabled,
                isLoggedIn: AuthManager.shared.isLoggedIn,
                isFullscreen: player.isFullscreen
            ) {
                Button {
                    player.requestLoginFromFullscreen(sceneID: appSceneID)
                } label: {
                    Text("Log in to send danmaku")
                        .playerChromeCapsule(minHeight: 44)
                }
                .accessibilityIdentifier("player.danmakuLoginToSend")
            }

            Spacer()

            Button {
                player.requestFullscreenTransition(target: !player.isFullscreen, source: .button)
            } label: {
                Image(systemName: player.isFullscreen
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("player.fullscreen")
            .accessibilityLabel(
                player.isFullscreen ? Text("Exit fullscreen") : Text("Enter fullscreen")
            )
        }
    }

    private var bottomPadding: CGFloat {
        if player.isFullscreen {
            return max(10, chromeInsets.bottom + 6)
        }
        return (player.mode.isSeekable ? 26 : 14) + chromeInsets.bottom
    }
}

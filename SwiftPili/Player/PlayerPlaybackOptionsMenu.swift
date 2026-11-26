import SwiftUI
import UIKit

struct PlayerPlaybackOptionsMenu: View {
    let player: PlayerViewModel

    var body: some View {
        if player.mode.supportsPlaybackRate {
            playbackMenu
        }
    }

    private var playbackMenu: some View {
        Menu {
            if player.mode.usesOnlineVODServices, !player.availableQualities.isEmpty {
                Menu {
                    ForEach(player.availableQualities, id: \.id) { quality in
                        Button { Task { await player.switchQuality(quality.id) } } label: {
                            HStack {
                                Text(quality.desc)
                                if quality.id == player.currentQuality {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label("Resolution", systemImage: "rectangle.on.rectangle")
                }
            }

            if player.mode.usesOnlineVODServices, player.availableAudioTiers.count > 1 {
                Menu {
                    ForEach(player.availableAudioTiers, id: \.self) { tier in
                        Button {
                            Task { await player.switchAudioQuality(tier) }
                        } label: {
                            HStack {
                                Text(tier.label)
                                if tier == player.playingAudioTier {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label("Audio Quality", systemImage: "waveform")
                }
            }

            if player.mode == .offline {
                playbackRateOptions
            } else {
                Menu {
                    playbackRateOptions
                } label: {
                    Label("Speed", systemImage: "speedometer")
                }
            }
        } label: {
            playbackMenuLabel
        }
    }

    private var playbackMenuLabel: some View {
        HStack(spacing: 4) {
            if player.mode.usesOnlineVODServices, !player.availableQualities.isEmpty {
                Text(PlayerViewModel.qualityMap[player.currentQuality] ?? "\(player.currentQuality)")
                    .lineLimit(1)
            } else if player.mode == .offline {
                Image(systemName: "speedometer")
                Text("\(player.playbackRate, specifier: "%.2g")x")
                    .lineLimit(1)
            } else {
                Image(systemName: "slider.horizontal.3")
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
        }
        .fixedSize(horizontal: true, vertical: false)
        .playerChromeCapsule()
    }

    @ViewBuilder
    private var playbackRateOptions: some View {
        ForEach(PlayerMoreSheetPolicy.playbackRates, id: \.self) { rate in
            Button { player.setRate(Float(rate), flushPipeline: true) } label: {
                HStack {
                    Text("\(rate, specifier: "%.2g")x")
                    if Float(rate) == player.playbackRate {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }
}

enum DetailDanmakuEntryPolicy {
    static func chromeShowsToggle(
        usesOnlineVODServices: Bool,
        hasOfflineDanmaku: Bool = false
    ) -> Bool {
        usesOnlineVODServices || hasOfflineDanmaku
    }

    static func chromeShowsSettings(
        usesOnlineVODServices: Bool,
        hasOfflineDanmaku: Bool = false,
        danmakuEnabled: Bool,
        isFullscreen: Bool
    ) -> Bool {
        (usesOnlineVODServices || hasOfflineDanmaku) && danmakuEnabled && isFullscreen
    }

    static func chromeShowsSendEntry(
        usesOnlineVODServices: Bool,
        danmakuEnabled: Bool,
        isLoggedIn: Bool,
        isFullscreen: Bool
    ) -> Bool {
        usesOnlineVODServices && danmakuEnabled && isLoggedIn && isFullscreen
    }

    static func chromeShowsLoginToSend(
        usesOnlineVODServices: Bool,
        danmakuEnabled: Bool,
        isLoggedIn: Bool,
        isFullscreen: Bool
    ) -> Bool {
        usesOnlineVODServices && danmakuEnabled && !isLoggedIn && isFullscreen
    }
}

extension View {
    func danmakuToggleAccessibility(isOn: Bool) -> some View {
        accessibilityLabel(Text("Danmaku"))
            .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }
}

struct LandscapeStatusInfo: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 8) {
                Text(context.date, format: .dateTime.hour().minute())
                    .monospacedDigit()
                batteryInfo
            }
            .font(.footnote)
            .fontWeight(.medium)
            .foregroundStyle(.white.opacity(0.9))
        }
        .onAppear {
            if !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
            }
        }
    }

    private var batteryInfo: some View {
        let level = UIDevice.current.batteryLevel
        let percent = level >= 0 ? Int(level * 100) : nil
        let symbol: String = switch percent {
        case .some(..<13): "battery.0percent"
        case .some(..<38): "battery.25percent"
        case .some(..<63): "battery.50percent"
        case .some(..<88): "battery.75percent"
        case .some: "battery.100percent"
        case nil: "battery.50percent"
        }
        return HStack(spacing: 3) {
            Image(systemName: symbol)
            if let percent {
                Text("\(percent)%")
                    .monospacedDigit()
            }
        }
    }
}

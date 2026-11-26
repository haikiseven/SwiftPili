import SwiftUI

private enum PlayerTransportReadout {
    case finite(elapsed: String, duration: String)
    case live(networkSpeed: Double?)
}

private struct PlayerTransportReadoutKey: Equatable {
    let player: ObjectIdentifier
    let backend: ObjectIdentifier
    let requestedOwner: String
    let currentOwner: String
    let ownerLeaseGeneration: UInt64
    let loadGeneration: Int
    let playerGeneration: Int
    let mode: PlayerMode
    let currentURL: URL?
    let currentAid: Int?
    let currentCid: Int?
    let showsNetworkSpeed: Bool
    let isBuffering: Bool
    let isCenterBufferingOverlayPresented: Bool
    let localeIdentifier: String
    let isSeeking: Bool
}

@MainActor
private final class PlayerTransportReadoutMemo {
    private struct Entry {
        let key: PlayerTransportReadoutKey
        let readout: PlayerTransportReadout
    }
    private var entry: Entry?

    func readout(
        for key: PlayerTransportReadoutKey,
        refresh: Bool,
        capture: () -> PlayerTransportReadout
    ) -> PlayerTransportReadout {
        if !refresh, let entry, entry.key == key { return entry.readout }
        let readout = capture()
        entry = Entry(key: key, readout: readout)
        return readout
    }
}

struct PlayerTransportTimeRow: View {
    let player: PlayerViewModel
    let owner: String
    let gestureDisplay: PlayerGestureDisplay
    @AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
    @AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled
    @Environment(\.locale) private var locale
    @State private var readoutMemo = PlayerTransportReadoutMemo()

    private var showNetworkSpeed: Bool {
        _ = loadingDisplayModeRaw
        _ = legacyShowNetworkSpeed
        return PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule
    }

    var body: some View {
        let isSeeking = gestureDisplay.isSeeking
        let isBuffering = player.isBuffering
        let isCenterBufferingOverlayPresented = player.isCenterBufferingOverlayPresented
        let key = PlayerTransportReadoutKey(
            player: ObjectIdentifier(player),
            backend: ObjectIdentifier(player.backend),
            requestedOwner: owner,
            currentOwner: player.ownerKey,
            ownerLeaseGeneration: player.ownerLeaseGeneration,
            loadGeneration: player.loadGeneration,
            playerGeneration: player.playerGeneration,
            mode: player.mode,
            currentURL: player.currentURL,
            currentAid: player.currentAid,
            currentCid: player.currentCid,
            showsNetworkSpeed: showNetworkSpeed,
            isBuffering: isBuffering,
            isCenterBufferingOverlayPresented: isCenterBufferingOverlayPresented,
            localeIdentifier: locale.identifier,
            isSeeking: isSeeking
        )
        let shouldRefresh = player.showControls || isSeeking || accessibilityEnabled
        let readout = readoutMemo.readout(
            for: key,
            refresh: shouldRefresh
        ) {
            captureCurrentReadout(for: key)
        }
        readoutContent(
            readout,
            mode: key.mode,
            isSeeking: isSeeking,
            reservesLiveBadgeHeight: key.showsNetworkSpeed && key.mode != .offline
        )
    }

    @ViewBuilder
    private func readoutContent(
        _ readout: PlayerTransportReadout,
        mode: PlayerMode,
        isSeeking: Bool,
        reservesLiveBadgeHeight: Bool
    ) -> some View {
        switch readout {
        case .finite(let elapsed, let duration):
            finiteRow(
                elapsed: elapsed,
                duration: duration,
                isSeeking: isSeeking
            )
        case .live(let networkSpeed):
            liveRow(
                networkSpeed: networkSpeed,
                mode: mode,
                reservesBadgeHeight: reservesLiveBadgeHeight
            )
        }
    }

    private func finiteRow(
        elapsed: String,
        duration: String,
        isSeeking: Bool
    ) -> some View {
        HStack {
            Text(elapsed)
                .font(.caption.weight(isSeeking ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(isSeeking ? Color.biliAccent : .white.opacity(0.95))
            Spacer()
            Text(duration)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.68))
        }
        .shadow(color: .black.opacity(0.45), radius: 1.5, x: 0, y: 0.5)
    }

    private func liveRow(
        networkSpeed: Double?,
        mode: PlayerMode,
        reservesBadgeHeight: Bool
    ) -> some View {
        HStack {
            Circle()
                .fill(.red)
                .frame(width: 8, height: 8)
            Text("LIVE")
                .font(.subheadline)
                .fontWeight(.bold)
                .foregroundStyle(.red)
            Spacer()
            if let networkSpeed {
                PlayerNetworkSpeedCapsuleBadge(
                    bytesPerSecond: networkSpeed,
                    mode: mode
                )
                .transition(.opacity)
            }
        }
        .frame(minHeight: reservesBadgeHeight ? 21 : nil)
        .shadow(color: .black.opacity(0.4), radius: 1.5, x: 0, y: 0.5)
    }

    private func captureCurrentReadout(for key: PlayerTransportReadoutKey) -> PlayerTransportReadout {
        if key.mode.isSeekable {
            let elapsed = key.isSeeking ? gestureDisplay.seekValue
                : (key.currentOwner == key.requestedOwner ? player.displayTime : 0)
            let elapsedText = FormatUtils.duration(Int(elapsed))
            let duration = FormatUtils.duration(Int(player.duration))
            return .finite(
                elapsed: elapsedText,
                duration: duration
            )
        }
        return .live(networkSpeed: captureLiveNetworkSpeed(for: key))
    }

    private func captureLiveNetworkSpeed(for key: PlayerTransportReadoutKey) -> Double? {
        guard key.showsNetworkSpeed,
              key.currentOwner == key.requestedOwner,
              key.mode != .offline,
              !key.isBuffering,
              !key.isCenterBufferingOverlayPresented else {
            return nil
        }
        return player.stats.networkSpeed
    }
}

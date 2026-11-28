import AVFoundation
import AVKit
import SwiftUI
import UIKit

// MARK: - Hidden External AirPlay Video Host

struct AirPlayExternalVideoLayerView: UIViewRepresentable {
    let player: AVPlayer?

    @MainActor
    final class HostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            // swiftlint:disable:next force_cast
            layer as! AVPlayerLayer
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
            playerLayer.videoGravity = .resizeAspect
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    func makeUIView(context _: Context) -> HostView {
        let view = HostView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: HostView, context _: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    static func dismantleUIView(_: HostView, coordinator _: Void) {
        // Window-level AVPlayerLayer hosting is owned by PlayerCastingController;
        // do not detach playerLayer.player on SwiftUI view dismantle.
    }
}

// MARK: - AirPlay Route Picker Trigger & Persistent Host

@MainActor
final class AirPlayRoutePickerHandle {
    weak var routePickerView: AVRoutePickerView?

    func presentSystemPicker() {
        presentSystemPickerIgnoringBridge()
    }

    func presentSystemPickerIgnoringBridge() {
        guard let pickerView = routePickerView else { return }
        if let button = Self.findButton(in: pickerView) {
            button.sendActions(for: .touchUpInside)
        }
    }

    private static func findButton(in view: UIView) -> UIButton? {
        for subview in view.subviews {
            if let button = subview as? UIButton {
                return button
            }
            if let nested = findButton(in: subview) {
                return nested
            }
        }
        return nil
    }
}

struct AirPlayRoutePickerTrigger: UIViewRepresentable {
    let handle: AirPlayRoutePickerHandle
    var tintColor: UIColor = .label
    var activeTintColor: UIColor = UIColor(Color.biliAccent)
    var onWillBeginPresenting: (() -> Void)?
    var onDidEndPresenting: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onWillBeginPresenting: onWillBeginPresenting,
            onDidEndPresenting: onDidEndPresenting
        )
    }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        picker.prioritizesVideoDevices = true
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.delegate = context.coordinator
        handle.routePickerView = picker
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = true
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
        context.coordinator.onWillBeginPresenting = onWillBeginPresenting
        context.coordinator.onDidEndPresenting = onDidEndPresenting
        handle.routePickerView = uiView
    }

    @MainActor
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onWillBeginPresenting: (() -> Void)?
        var onDidEndPresenting: (() -> Void)?

        init(
            onWillBeginPresenting: (() -> Void)?,
            onDidEndPresenting: (() -> Void)?
        ) {
            self.onWillBeginPresenting = onWillBeginPresenting
            self.onDidEndPresenting = onDidEndPresenting
        }

        nonisolated func routePickerViewWillBeginPresentingRoutes(_: AVRoutePickerView) {
            Task { @MainActor [weak self] in
                self?.onWillBeginPresenting?()
            }
        }

        nonisolated func routePickerViewDidEndPresentingRoutes(_: AVRoutePickerView) {
            Task { @MainActor [weak self] in
                self?.onDidEndPresenting?()
            }
        }
    }
}

struct PlayerSystemAirPlayRoutePickerHost: View {
    @State private var presenterID = UUID()
    @State private var handle = AirPlayRoutePickerHandle()

    var body: some View {
        AirPlayRoutePickerTrigger(
            handle: handle,
            onWillBeginPresenting: {
                PlayerCastingController.shared.noteSystemAirPlayPickerWillPresent()
            },
            onDidEndPresenting: {
                PlayerCastingController.shared.noteSystemAirPlayPickerDidDismiss()
            }
        )
        .frame(width: 1, height: 1)
        .opacity(0.01)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            let activeHandle = handle
            PlayerCastingController.shared.registerSystemAirPlayPickerPresenter(id: presenterID) {
                activeHandle.presentSystemPickerIgnoringBridge()
            }
        }
        .onDisappear {
            PlayerCastingController.shared.unregisterSystemAirPlayPickerPresenter(id: presenterID)
        }
    }
}

// MARK: - Lightweight Cast Quick Menu Items

struct PlayerCastQuickMenuItems: View {
    var actionAdmission: (() -> Bool)? = nil
    var onPresentDLNAPicker: (() -> Void)? = nil

    private var controller: PlayerCastingController { PlayerCastingController.shared }

    private var activeAirPlayRouteName: String? {
        if case .castingAirPlay(let routeName) = controller.state {
            return routeName
        }
        return nil
    }

    private var activeDLNADeviceName: String? {
        if case .castingDLNA(let device) = controller.state {
            return device.friendlyName
        }
        return nil
    }

    private func admit() -> Bool {
        actionAdmission?() ?? true
    }

    var body: some View {
        Button {
            guard admit() else { return }
            controller.beginAirPlaySelectionAndPresentSystemPicker()
        } label: {
            HStack {
                Label {
                    if let routeName = activeAirPlayRouteName {
                        Text("AirPlay Video") + Text(verbatim: " (\(routeName))")
                    } else {
                        Text("AirPlay Video")
                    }
                } icon: {
                    Image(systemName: "airplayvideo")
                }
                if activeAirPlayRouteName != nil {
                    Image(systemName: "checkmark")
                }
            }
        }
        .accessibilityIdentifier("player.castQuickAirPlay")

        Button {
            guard admit() else { return }
            if let onPresentDLNAPicker {
                onPresentDLNAPicker()
            } else {
                controller.presentPicker()
            }
        } label: {
            HStack {
                Label {
                    if let deviceName = activeDLNADeviceName {
                        Text("LAN TV (DLNA)") + Text(verbatim: " (\(deviceName))")
                    } else {
                        Text("LAN TV (DLNA)")
                    }
                } icon: {
                    Image(systemName: "tv")
                }
                if activeDLNADeviceName != nil {
                    Image(systemName: "checkmark")
                }
            }
        }
        .accessibilityIdentifier("player.castQuickDLNA")

        if controller.isActiveCasting {
            Divider()
            Button(role: .destructive) {
                guard admit() else { return }
                controller.requestDisconnectFromUI()
            } label: {
                Label("End Casting", systemImage: "xmark.circle")
            }
            .accessibilityIdentifier("player.castQuickEnd")
        }
    }
}

// MARK: - Dual-Mode Cast Device Picker Sheet

struct PlayerCastDeviceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var lastAttemptedDevice: DLNADevice?
    @State private var initiatedConnectionInSheet = false

    private var controller: PlayerCastingController { PlayerCastingController.shared }

    private var activeAirPlayRouteName: String? {
        if case .castingAirPlay(let routeName) = controller.state {
            return routeName
        }
        return nil
    }

    private var activeDLNADeviceID: String? {
        if case .castingDLNA(let device) = controller.state {
            return device.id
        }
        return nil
    }

    private var connectingDeviceName: String? {
        if case .connecting(let name) = controller.state {
            return name
        }
        return nil
    }

    private var failureMessage: String? {
        if case .failed(let message) = controller.state {
            return message
        }
        return nil
    }

    private var displayedDLNADevices: [DLNADevice] {
        var devices = controller.discoveredDevices
        if case .castingDLNA(let activeDevice) = controller.state,
           !devices.contains(where: { $0.id == activeDevice.id }) {
            devices.insert(activeDevice, at: 0)
        }
        return devices
    }

    var body: some View {
        NavigationStack {
            sheetScrollContent
                .navigationTitle("Cast to TV")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
        .accentContentBoundary()
        .onAppear {
            controller.startDiscovery()
        }
        .onDisappear {
            controller.stopDiscovery()
        }
        .onChange(of: controller.state) { _, newState in
            guard initiatedConnectionInSheet else { return }
            switch newState {
            case .castingDLNA, .castingAirPlay:
                initiatedConnectionInSheet = false
                dismiss()
            case .failed:
                initiatedConnectionInSheet = false
            case .idle, .connecting:
                break
            }
        }
    }

    private var sheetScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let failureMessage {
                    failureBanner(message: failureMessage)
                }
                airPlaySection
                dlnaSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func failureBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Casting Failed")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Retry") {
                    retryLastAction()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Color.biliAccent)
                .controlSize(.small)
            }
            if !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        )
    }

    private var airPlaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AirPlay")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            airPlayCard
        }
    }

    private var airPlayCard: some View {
        VStack(spacing: 0) {
            Button {
                switchToSystemAirPlayPicker()
            } label: {
                airPlayCardRowContent
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cast.airPlayCard")

            if activeAirPlayRouteName != nil {
                Divider()
                    .padding(.leading, 68)
                airPlayDisconnectRow
            }
        }
        .background(AppFill.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    activeAirPlayRouteName != nil ? Color.biliAccent.opacity(0.45) : Color.primary.opacity(0.08),
                    lineWidth: activeAirPlayRouteName != nil ? 1 : 0.6
                )
        )
    }

    private var airPlayCardRowContent: some View {
        HStack(spacing: 12) {
            airPlayIconBadge

            VStack(alignment: .leading, spacing: 3) {
                Text("AirPlay & Screen Mirroring")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let routeName = activeAirPlayRouteName {
                    Text(String(format: String(localized: "AirPlay to %@"), routeName))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.biliAccent)
                        .lineLimit(1)
                } else {
                    Text("Use Apple TV, HomePod, or AirPlay 2 TVs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }

            Spacer(minLength: 8)

            if activeAirPlayRouteName != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.biliAccent)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var airPlayIconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.biliAccent.opacity(activeAirPlayRouteName != nil ? 0.20 : 0.12))
            Image(systemName: "airplayvideo")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
        }
        .frame(width: 42, height: 42)
        .accessibilityHidden(true)
    }

    private var airPlayDisconnectRow: some View {
        HStack(spacing: 10) {
            Button {
                switchToSystemAirPlayPicker()
            } label: {
                Text("Choose AirPlay Device")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
            }
            .buttonStyle(.plain)

            Spacer()

            Button(role: .destructive) {
                endAirPlayCastingFromSheet()
            } label: {
                Text("End Casting")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func switchToSystemAirPlayPicker() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        initiatedConnectionInSheet = false
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            PlayerCastingController.shared.beginAirPlaySelectionAndPresentSystemPicker()
        }
    }

    private func endAirPlayCastingFromSheet() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        initiatedConnectionInSheet = false
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            PlayerCastingController.shared.requestDisconnectFromUI()
        }
    }

    private var dlnaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            dlnaSectionHeader
            dlnaDeviceListContainer
        }
    }

    private var dlnaSectionHeader: some View {
        HStack(spacing: 8) {
            Text("LAN TV & Projectors (DLNA)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if controller.isScanning {
                ProgressView()
                    .controlSize(.mini)
            }

            Spacer(minLength: 8)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                controller.startDiscovery()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                    Text("Rescan")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(Color.biliAccent)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cast.rescanDLNA")
        }
        .padding(.horizontal, 4)
    }

    private var dlnaDeviceListContainer: some View {
        Group {
            if displayedDLNADevices.isEmpty {
                dlnaEmptyOrScanningCard
            } else {
                dlnaDiscoveredDevicesCard
            }
        }
    }

    private var dlnaEmptyOrScanningCard: some View {
        VStack(spacing: 10) {
            if controller.isScanning {
                ProgressView()
                    .controlSize(.regular)
                    .padding(.bottom, 2)
                Text("Scanning local network…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: "tv.slash")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
                Text("No DLNA Devices Found")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Text("Make sure your phone and TV/projector are on the same Wi-Fi and Local Network access is allowed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if !controller.isScanning {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.startDiscovery()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 24)
        .background(AppFill.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }

    private var dlnaDiscoveredDevicesCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(displayedDLNADevices.enumerated()), id: \.element.id) { index, device in
                if index > 0 {
                    Divider()
                        .padding(.leading, 60)
                }
                dlnaDeviceRow(device)
            }
        }
        .background(AppFill.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }

    private func dlnaDeviceRow(_ device: DLNADevice) -> some View {
        let isConnected = activeDLNADeviceID == device.id
        let isConnecting = connectingDeviceName == device.friendlyName
        let subtitle = deviceSubtitle(for: device)

        return HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                guard !isConnected else { return }
                lastAttemptedDevice = device
                initiatedConnectionInSheet = true
                controller.connectDLNA(device)
            } label: {
                HStack(spacing: 12) {
                    dlnaDeviceIcon(isConnected: isConnected)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.friendlyName)
                            .font(.subheadline.weight(isConnected ? .semibold : .medium))
                            .foregroundStyle(isConnected ? Color.biliAccent : .primary)
                            .lineLimit(1)

                        if isConnecting {
                            Text(String(format: String(localized: "Connecting to %@…"), device.friendlyName))
                                .font(.caption)
                                .foregroundStyle(Color.biliAccent)
                                .lineLimit(1)
                        } else if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                    } else if isConnected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.biliAccent)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isConnected {
                Button(role: .destructive) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.requestDisconnectFromUI()
                } label: {
                    Text("End Casting")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(isConnected ? Color.biliAccent.opacity(0.08) : Color.clear)
    }

    private func dlnaDeviceIcon(isConnected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isConnected ? Color.biliAccent.opacity(0.18) : AppFill.inset)
            Image(systemName: isConnected ? "tv.fill" : "tv")
                .font(.body.weight(.semibold))
                .foregroundStyle(isConnected ? Color.biliAccent : .primary)
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private func deviceSubtitle(for device: DLNADevice) -> String? {
        let parts = [device.manufacturer, device.modelName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " - ")
    }

    private func retryLastAction() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let device = lastAttemptedDevice {
            initiatedConnectionInSheet = true
            controller.connectDLNA(device)
        } else {
            controller.startDiscovery()
        }
    }
}

// MARK: - Active Casting Remote Stage Overlay

private struct CastQualityOptionItem: Identifiable {
    let id: Int
    let desc: String
}

struct PlayerCastingStageOverlay: View {
    var coverURL: String? = nil
    var isLive: Bool = false
    var chromeInsets: PlayerChromeInsets = .zero
    var isFullscreen: Bool = false
    var showsTopLeadingBackButton: Bool = false
    var reservesInlineLeadingNavigationSlot: Bool = false
    var onBack: (() -> Void)? = nil
    var onToggleFullscreen: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDraggingSeek = false
    @State private var draftSeekTime: TimeInterval = 0
    @State private var isDraggingVolume = false
    @State private var draftVolume: Double = 50
    @State private var isVolumePopoverPresented = false
    @State private var lastObservedAirPlay = false

    private var controller: PlayerCastingController { PlayerCastingController.shared }

    private var isLiveStream: Bool {
        isLive || PlayerViewModel.existingShared?.mode == .live
    }

    private var isConnecting: Bool {
        if case .connecting = controller.state { return true }
        return false
    }

    private var isAirPlay: Bool {
        if case .castingAirPlay = controller.state { return true }
        return false
    }

    private var isDLNA: Bool {
        if case .castingDLNA = controller.state { return true }
        return false
    }

    private var failureMessage: String? {
        if case .failed(let message) = controller.state { return message }
        return nil
    }

    private var isFailed: Bool {
        failureMessage != nil
    }

    private var activeDeviceName: String {
        controller.state.activeDeviceName ?? String(localized: "Cast")
    }

    private var statusHeadline: String {
        if isFailed {
            return String(localized: "Casting Failed")
        }
        if isConnecting {
            return String(format: String(localized: "Connecting to %@…"), activeDeviceName)
        }
        if isAirPlay {
            return String(format: String(localized: "AirPlay to %@"), activeDeviceName)
        }
        return String(format: String(localized: "Casting to %@"), activeDeviceName)
    }

    private var qualityItems: [CastQualityOptionItem] {
        controller.availableQualities.map { CastQualityOptionItem(id: $0.id, desc: $0.desc) }
    }

    private var currentQualityLabel: String? {
        if let match = controller.availableQualities.first(where: { $0.id == controller.selectedQuality }) {
            return match.desc
        }
        if let fallback = PlayerViewModel.qualityMap[controller.selectedQuality] {
            return fallback
        }
        return qualityItems.isEmpty ? nil : String(localized: "Quality")
    }

    private var effectiveDuration: TimeInterval {
        let raw = controller.remoteDuration
        guard raw.isFinite, raw > 0 else { return 0 }
        return min(raw, 86_400 * 7)
    }

    private var displayedCurrentTime: TimeInterval {
        let raw = isDraggingSeek ? draftSeekTime : controller.remoteCurrentTime
        guard raw.isFinite, raw >= 0 else { return 0 }
        let clamped = min(raw, 86_400 * 7)
        if effectiveDuration > 0 {
            return min(clamped, effectiveDuration)
        }
        return clamped
    }

    private var seekProgress: Double {
        guard effectiveDuration > 0 else { return 0 }
        let ratio = displayedCurrentTime / effectiveDuration
        return ratio.isFinite ? min(max(ratio, 0), 1) : 0
    }

    private var displayedVolume: Int {
        let raw = isDraggingVolume ? Int(draftVolume.rounded()) : controller.remoteVolume
        return min(100, max(0, raw))
    }

    private var volumeSymbolName: String {
        switch displayedVolume {
        case 0: return "speaker.slash.fill"
        case 1 ... 33: return "speaker.wave.1.fill"
        case 34 ... 66: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { Double(displayedVolume) },
            set: { newValue in
                draftVolume = newValue
            }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let isCompact = proxy.size.height < 300
            ZStack {
                stageBackdrop(size: proxy.size)
                stageContent(size: proxy.size, compact: isCompact)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            draftSeekTime = controller.remoteCurrentTime
            draftVolume = Double(controller.remoteVolume)
            syncObservedTransportMode(controller.state)
        }
        .onChange(of: controller.state) { _, newState in
            syncObservedTransportMode(newState)
            if !isDLNA {
                isVolumePopoverPresented = false
            }
        }
        .onChange(of: isVolumePopoverPresented) { _, presented in
            if presented {
                draftVolume = Double(controller.remoteVolume)
            }
        }
    }

    private func syncObservedTransportMode(_ state: PlayerCastState) {
        switch state {
        case .castingAirPlay:
            lastObservedAirPlay = true
        case .castingDLNA:
            lastObservedAirPlay = false
        case .idle, .connecting, .failed:
            break
        }
    }

    // MARK: - 100% Opaque Stage Backdrop

    private func stageBackdrop(size: CGSize) -> some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.07)

            if let coverURL, !coverURL.isEmpty, size.width > 1, size.height > 1 {
                stageCoverLayer(urlString: coverURL, size: size)
            }

            Color.black.opacity(0.76)

            RadialGradient(
                colors: [
                    Color.biliAccent.opacity(0.14),
                    Color.clear
                ],
                center: .top,
                startRadius: 8,
                endRadius: max(220, size.height * 0.9)
            )
        }
        .ignoresSafeArea()
    }

    private func stageCoverLayer(urlString: String, size: CGSize) -> some View {
        CoverImage(
            urlString: urlString,
            displaySize: size,
            contentMode: .fill,
            groundColor: Color(red: 0.05, green: 0.05, blue: 0.07),
            isDecorative: true,
            fillsOfferedBox: true
        )
        .scaleEffect(1.12)
        .saturation(0.65)
        .blur(radius: 34)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Three-Section Stage Layout

    private func stageContent(size: CGSize, compact: Bool) -> some View {
        let topPad = compact ? max(6, chromeInsets.top + 4) : max(12, chromeInsets.top + 8)
        let bottomPad = compact ? max(5, chromeInsets.bottom + 3) : max(14, chromeInsets.bottom + 10)
        let horizontalPad = compact ? max(12, chromeInsets.horizontal + 10) : max(18, chromeInsets.horizontal + 16)
        let transportMaxWidth = compact ? size.width : min(720, max(300, size.width - horizontalPad * 2))

        return VStack(spacing: 0) {
            stageHeaderRow(compact: compact)

            Spacer(minLength: compact ? 4 : 14)

            centerHeroSection(compact: compact)
                .frame(maxWidth: compact ? 360 : 440)

            Spacer(minLength: compact ? 4 : 14)

            if !isFailed {
                bottomTransportSection(compact: compact)
                    .frame(maxWidth: transportMaxWidth)
            }
        }
        .padding(.top, topPad)
        .padding(.bottom, bottomPad)
        .padding(.horizontal, horizontalPad)
    }

    // MARK: - Header

    private func stageHeaderRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            headerLeadingSlot(compact: compact)

            Spacer(minLength: 8)

            if !isFailed, !qualityItems.isEmpty {
                qualityMenuPill(compact: compact)
            }

            if !isFailed, isDLNA {
                volumePopoverButton(compact: compact)
            }

            if let onToggleFullscreen {
                headerIconButton(
                    systemName: isFullscreen
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right",
                    label: isFullscreen
                        ? String(localized: "Exit fullscreen")
                        : String(localized: "Enter fullscreen"),
                    compact: compact,
                    action: onToggleFullscreen
                )
            }
        }
    }

    @ViewBuilder
    private func headerLeadingSlot(compact: Bool) -> some View {
        if isFullscreen, let onToggleFullscreen {
            headerIconButton(
                systemName: "chevron.left",
                label: String(localized: "Exit fullscreen"),
                compact: compact,
                action: onToggleFullscreen
            )
        } else if reservesInlineLeadingNavigationSlot {
            Color.clear
                .frame(width: PlayerPageNavigationButtons.slotWidth, height: 1)
                .allowsHitTesting(false)
        } else if showsTopLeadingBackButton, let onBack {
            headerIconButton(
                systemName: "chevron.backward",
                label: String(localized: "Back"),
                compact: compact,
                action: onBack
            )
        }
    }

    private func qualityMenuPill(compact: Bool) -> some View {
        let labelText = currentQualityLabel ?? String(localized: "Quality")
        return Menu {
            ForEach(qualityItems) { item in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.selectQuality(item.id)
                } label: {
                    HStack {
                        Text(item.desc)
                        if item.id == controller.selectedQuality {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(labelText)
                    .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 5 : 7)
            .background {
                stageGlassCapsuleBackground(
                    tint: Color.white.opacity(0.10),
                    borderColor: Color.white.opacity(0.16)
                )
            }
        }
        .accessibilityLabel(Text("Resolution"))
        .accessibilityValue(Text(labelText))
    }

    private func volumePopoverButton(compact: Bool) -> some View {
        let diameter: CGFloat = compact ? 28 : 34
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isVolumePopoverPresented.toggle()
        } label: {
            Image(systemName: volumeSymbolName)
                .font(.system(size: compact ? 12 : 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background { stageGlassCircleBackground }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(verbatim: "\(displayedVolume)%"))
        .popover(isPresented: $isVolumePopoverPresented, arrowEdge: .top) {
            volumePopoverContent
                .presentationCompactAdaptation(.popover)
        }
    }

    private var volumePopoverContent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: volumeSymbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
                Text("Volume")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 8)
                Text(verbatim: "\(displayedVolume)%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.84))
            }

            HStack(spacing: 8) {
                volumeStepButton(delta: -5, symbol: "speaker.minus.fill")
                volumePopoverSlider
                volumeStepButton(delta: 5, symbol: "speaker.plus.fill")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 236)
        .environment(\.colorScheme, .dark)
    }

    private var volumePopoverSlider: some View {
        Slider(
            value: volumeBinding,
            in: 0 ... 100,
            step: 1,
            onEditingChanged: { editing in
                if editing {
                    draftVolume = Double(controller.remoteVolume)
                    isDraggingVolume = true
                } else {
                    let committed = Int(draftVolume.rounded())
                    isDraggingVolume = false
                    controller.setVolume(committed)
                }
            }
        )
        .tint(Color.biliAccent)
        .controlSize(.small)
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(verbatim: "\(displayedVolume)%"))
    }

    private func volumeStepButton(delta: Int, symbol: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let next = min(100, max(0, controller.remoteVolume + delta))
            draftVolume = Double(next)
            controller.setVolume(next)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Volume") + Text(verbatim: delta < 0 ? " -" : " +"))
    }

    private func headerIconButton(
        systemName: String,
        label: String,
        compact: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let diameter: CGFloat = compact ? 28 : 34
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: compact ? 12 : 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background { stageGlassCircleBackground }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func stageGlassCapsuleBackground(
        tint: Color = Color.white.opacity(0.10),
        borderColor: Color = Color.white.opacity(0.18)
    ) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(tint)
        }
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.6)
        )
    }

    private var stageGlassCircleBackground: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
            Circle()
                .fill(Color.white.opacity(0.10))
        }
        .overlay(
            Circle()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
        )
    }

    // MARK: - Center Hero

    private func centerHeroSection(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 14) {
            heroTitleCluster(compact: compact)
            if let message = failureMessage, !message.isEmpty {
                Text(message)
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(compact ? 1 : 2)
                    .multilineTextAlignment(.center)
            }
            heroActionButtons(compact: compact)
        }
    }

    @ViewBuilder
    private func heroTitleCluster(compact: Bool) -> some View {
        if compact {
            HStack(spacing: 8) {
                heroBadgeIcon(compact: true)
                Text(statusHeadline)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isLiveStream, !isFailed {
                    liveDotBadge(compact: true)
                }
                if isConnecting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                }
            }
        } else {
            VStack(spacing: 12) {
                heroBadgeIcon(compact: false)
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(statusHeadline)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if isLiveStream, !isFailed {
                        liveDotBadge(compact: false)
                    }
                }
            }
        }
    }

    private func heroBadgeIcon(compact: Bool) -> some View {
        let boxSize: CGFloat = compact ? 26 : 56
        let accentColor: Color = isFailed ? .orange : Color.biliAccent
        return ZStack {
            Circle()
                .fill(.ultraThinMaterial)
            Circle()
                .fill(accentColor.opacity(0.14))
            Circle()
                .strokeBorder(accentColor.opacity(0.28), lineWidth: 0.75)
            if isFailed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: compact ? 12 : 22, weight: .semibold))
                    .foregroundStyle(.orange)
            } else {
                CastingPulseGlyph(
                    isAirPlay: isAirPlay,
                    isConnecting: isConnecting,
                    size: compact ? 12 : 23,
                    reduceMotion: reduceMotion
                )
            }
        }
        .frame(width: boxSize, height: boxSize)
        .accessibilityHidden(true)
    }

    private func liveDotBadge(compact: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(red: 1.0, green: 0.36, blue: 0.42))
                .frame(width: 5.5, height: 5.5)
            Text("LIVE")
                .font(.system(size: compact ? 9.5 : 10.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background {
            stageGlassCapsuleBackground(
                tint: Color.white.opacity(0.08),
                borderColor: Color.white.opacity(0.16)
            )
        }
    }

    private func heroActionButtons(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            primaryHeroActionButton(compact: compact)
            endCastingActionButton(compact: compact)
        }
    }

    private func primaryHeroActionButton(compact: Bool) -> some View {
        let title: String = if isFailed {
            String(localized: "Retry")
        } else if isAirPlay {
            String(localized: "AirPlay Device")
        } else {
            String(localized: "Switch Device")
        }
        let symbol: String = if isFailed {
            "arrow.clockwise"
        } else if isAirPlay {
            "airplayvideo"
        } else {
            "tv"
        }
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isFailed {
                if lastObservedAirPlay {
                    controller.beginAirPlaySelectionAndPresentSystemPicker()
                } else {
                    controller.presentPicker()
                }
            } else if isAirPlay {
                controller.beginAirPlaySelectionAndPresentSystemPicker()
            } else {
                controller.presentPicker()
            }
        } label: {
            Label(title, systemImage: symbol)
                .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .padding(.horizontal, compact ? 13 : 17)
                .padding(.vertical, compact ? 7 : 9)
                .background { stageGlassCapsuleBackground() }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cast.switchDevice")
    }

    private func endCastingActionButton(compact: Bool) -> some View {
        let coralTint = Color(red: 1.0, green: 0.46, blue: 0.50)
        return Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            controller.requestDisconnectFromUI()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "xmark")
                    .font(.system(size: compact ? 10.5 : 12, weight: .bold))
                    .foregroundStyle(coralTint)
                Text("End Casting")
                    .foregroundStyle(.white.opacity(0.94))
            }
            .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, compact ? 13 : 17)
            .padding(.vertical, compact ? 7 : 9)
            .background {
                stageGlassCapsuleBackground(
                    tint: Color.white.opacity(0.10),
                    borderColor: coralTint.opacity(0.28)
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cast.disconnect")
    }

    // MARK: - Bottom Native Seek Bar & Streamlined Transport

    private func bottomTransportSection(compact: Bool) -> some View {
        VStack(spacing: compact ? 1 : 6) {
            if !isLiveStream {
                stageSeekBar
            }
            transportControlRow(compact: compact)
        }
    }

    private var stageSeekBar: some View {
        CompactSeekBar(
            progress: seekProgress,
            isScrubbing: isDraggingSeek,
            prominent: true,
            isBuffering: isConnecting,
            onScrub: { fraction in
                guard effectiveDuration > 0, !isConnecting else { return }
                isDraggingSeek = true
                draftSeekTime = fraction * effectiveDuration
            },
            onCommit: {
                guard effectiveDuration > 0, !isConnecting else {
                    isDraggingSeek = false
                    return
                }
                let target = draftSeekTime
                isDraggingSeek = false
                controller.seek(to: target)
            }
        )
        .disabled(effectiveDuration <= 0 || isConnecting)
        .opacity(effectiveDuration > 0 && !isConnecting ? 1 : 0.45)
    }

    private func transportControlRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            playPauseButton(compact: compact)

            if !isLiveStream {
                stepSeekButton(delta: -15, symbol: "gobackward.15", label: "-15s", compact: compact)
                stepSeekButton(delta: 15, symbol: "goforward.15", label: "+15s", compact: compact)
            }

            Spacer(minLength: 8)

            if !isLiveStream {
                timeReadout(compact: compact)
            }
        }
    }

    private func playPauseButton(compact: Bool) -> some View {
        let size: CGFloat = compact ? 28 : 36
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.togglePlayPause()
        } label: {
            Image(systemName: controller.remoteIsPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: compact ? 13 : 16, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: size, height: size)
                .background(Color.white, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isConnecting)
        .opacity(isConnecting ? 0.5 : 1)
        .accessibilityLabel(controller.remoteIsPlaying ? Text("Pause") : Text("Play"))
    }

    private func stepSeekButton(
        delta: TimeInterval,
        symbol: String,
        label: String,
        compact: Bool
    ) -> some View {
        let size: CGFloat = compact ? 26 : 32
        let isEnabled = !isConnecting && effectiveDuration > 0
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.stepSeek(by: delta)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: compact ? 12 : 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(verbatim: label))
    }

    private func timeReadout(compact: Bool) -> some View {
        HStack(spacing: 4) {
            Text(FormatUtils.duration(Int(displayedCurrentTime)))
                .foregroundStyle(.white.opacity(0.92))
            Text(verbatim: "/")
                .foregroundStyle(.white.opacity(0.42))
            Text(effectiveDuration > 0 ? FormatUtils.duration(Int(effectiveDuration)) : "--:--")
                .foregroundStyle(.white.opacity(0.68))
        }
        .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
        .monospacedDigit()
    }
}

private struct CastingPulseGlyph: View {
    let isAirPlay: Bool
    let isConnecting: Bool
    let size: CGFloat
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            glyphImage(opacity: 1)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                let seconds = context.date.timeIntervalSinceReferenceDate
                let period = isConnecting ? 1.0 : 2.4
                let wave = 0.5 + 0.5 * sin(seconds * (2 * .pi / period))
                let opacity = isConnecting ? (0.45 + 0.55 * wave) : (0.78 + 0.22 * wave)
                glyphImage(opacity: opacity)
            }
        }
    }

    private func glyphImage(opacity: Double) -> some View {
        Image(systemName: isAirPlay ? "airplayvideo" : "tv.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Color.biliAccent)
            .opacity(opacity)
            .accessibilityHidden(true)
    }
}

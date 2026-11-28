import AVFoundation
import Foundation
import Observation
import UIKit
import os

private final class PersistentAirPlayPlayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        backgroundColor = .clear
        alpha = 0.01
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }
}

private enum AirPlayItemReadiness: Sendable {
    case readyToPlay
    case failed(String)
    case timedOut
    case cancelled
}

private final class PlayerItemReadinessGate: @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<AirPlayItemReadiness, Never>?
        var observation: NSKeyValueObservation?
        var timeoutTask: Task<Void, Never>?
        var finished = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func start(
        observing item: AVPlayerItem,
        timeout: Duration,
        continuation: CheckedContinuation<AirPlayItemReadiness, Never>
    ) {
        let installed = lock.withLock { state -> Bool in
            if state.finished { return false }
            state.continuation = continuation
            return true
        }
        guard installed else {
            continuation.resume(returning: .cancelled)
            return
        }

        let observation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            guard let self else { return }
            switch observedItem.status {
            case .readyToPlay:
                self.finish(.readyToPlay)
            case .failed:
                let message = observedItem.error?.localizedDescription
                    ?? CastStreamError.noPlayableStream.localizedDescription
                self.finish(.failed(message))
            case .unknown:
                break
            @unknown default:
                break
            }
        }

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finish(.timedOut)
        }

        let shouldCleanup = lock.withLock { state -> Bool in
            if state.finished { return true }
            state.observation = observation
            state.timeoutTask = timeoutTask
            return false
        }
        if shouldCleanup {
            observation.invalidate()
            timeoutTask.cancel()
        }
    }

    func finish(_ result: AirPlayItemReadiness) {
        let cleanup: (CheckedContinuation<AirPlayItemReadiness, Never>?, NSKeyValueObservation?, Task<Void, Never>?) = lock.withLock { state in
            guard !state.finished else { return (nil, nil, nil) }
            state.finished = true
            let cont = state.continuation
            let obs = state.observation
            let timeout = state.timeoutTask
            state.continuation = nil
            state.observation = nil
            state.timeoutTask = nil
            return (cont, obs, timeout)
        }
        cleanup.1?.invalidate()
        cleanup.2?.cancel()
        cleanup.0?.resume(returning: result)
    }
}

enum PreAirPlayAudioRoute: Equatable, Sendable {
    case builtInSpeaker
    case externalHeadphonesOrBluetooth(portTypeRaw: String, uid: String?)
    case receiverOrDefault
}

enum PlayerCastState: Equatable, Sendable {
    case idle
    case connecting(deviceName: String)
    case castingDLNA(device: DLNADevice)
    case castingAirPlay(routeName: String)
    case failed(message: String)

    var isActive: Bool {
        switch self {
        case .connecting, .castingDLNA, .castingAirPlay: return true
        case .idle, .failed: return false
        }
    }

    var activeDeviceName: String? {
        switch self {
        case .connecting(let name), .castingAirPlay(let name): return name
        case .castingDLNA(let dev): return dev.friendlyName
        case .idle, .failed: return nil
        }
    }
}

@MainActor
@Observable
final class PlayerCastingController {
    static let shared = PlayerCastingController()

    var isPickerPresented = false
    private(set) var state: PlayerCastState = .idle {
        didSet {
            handleCastStateDidChange()
        }
    }
    private(set) var discoveredDevices: [DLNADevice] = []
    private(set) var isScanning = false
    private(set) var remoteCurrentTime: TimeInterval = 0
    private(set) var remoteDuration: TimeInterval = 0
    private(set) var remoteIsPlaying = false
    private(set) var remoteVolume: Int = 50
    private(set) var selectedQuality: Int = 80
    private(set) var availableQualities: [(id: Int, desc: String)] = []
    private(set) var externalVideoPlayer: AVPlayer?

    var canCastCurrentPlayer: Bool {
        guard let player = PlayerViewModel.existingShared else { return false }
        switch player.mode {
        case .offline:
            return false
        case .vod:
            return player.currentAid != nil && player.currentCid != nil
        case .live:
            return player.currentRoomID != nil || player.currentURL != nil
        }
    }

    var isActiveCasting: Bool { state.isActive }

    // MARK: - Internal Media Snapshot

    private struct CastMediaKey: Equatable {
        let mode: PlayerMode
        let aid: Int?
        let cid: Int?
        let epId: Int?
        let roomID: Int?

        var isValid: Bool {
            switch mode {
            case .offline:
                return false
            case .vod:
                return aid != nil && cid != nil
            case .live:
                return roomID != nil
            }
        }
    }

    private struct CastMediaSnapshot {
        let key: CastMediaKey
        let liveURL: URL?
        let title: String
        let startPosition: TimeInterval
        let duration: TimeInterval
        let preferredQuality: Int
    }

    enum AirPlayDisconnectAction: Equatable, Sendable {
        case resumeLocalImmediately
        case suppressReconnectAndAwaitRouteLeave
    }

    nonisolated static let airPlayRouteLossDebounceDuration: Duration = .milliseconds(2500)
    nonisolated static let airPlayPickerDismissResumeDelay: Duration = .milliseconds(650)
    nonisolated static let airPlayItemReadinessTimeout: Duration = .seconds(8)
    nonisolated static let airPlayRouteRestoreSettleDuration: Duration = .milliseconds(180)

    private struct SystemAirPlayPickerPresenter {
        let id: UUID
        let present: @MainActor () -> Void
    }

    // MARK: - Private Runtime State

    @ObservationIgnored private let discovery = DLNADeviceDiscovery()
    @ObservationIgnored private let soapClient = DLNASOAPClient()
    @ObservationIgnored private let resolver = CastStreamResolver.shared

    @ObservationIgnored private var activeConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var contentPushTask: Task<Void, Never>?
    @ObservationIgnored private var routeLossConfirmTask: Task<Void, Never>?
    @ObservationIgnored private var pickerDismissResumeTask: Task<Void, Never>?
    @ObservationIgnored private var airPlayRouteRestoreTask: Task<Void, Never>?

    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var didEnterBackgroundObserver: NSObjectProtocol?
    @ObservationIgnored private var willEnterForegroundObserver: NSObjectProtocol?
    @ObservationIgnored private var keyWindowObserver: NSObjectProtocol?
    @ObservationIgnored private var externalPlaybackObservation: NSKeyValueObservation?
    @ObservationIgnored private var persistentAirPlayHostView: PersistentAirPlayPlayerHostView?
    @ObservationIgnored private var systemAirPlayPickerPresenters: [SystemAirPlayPickerPresenter] = []

    @ObservationIgnored private var wasAirPlayRouteActive = false
    @ObservationIgnored private var airPlayBridgeRequested = false
    @ObservationIgnored private var isConnectingAirPlay = false
    @ObservationIgnored private var wasLocalPlayingBeforeAirPlayPicker = false
    @ObservationIgnored private var isPreparingAirPlaySelection = false
    @ObservationIgnored private var isSystemAirPlayPickerPresented = false
    @ObservationIgnored private var isPresentingPickerForDisconnect = false
    @ObservationIgnored private var suppressAutoAirPlayReconnectUntilRouteLeaves = false
    @ObservationIgnored private var pendingLocalResumeAfterRouteLeaves: TimeInterval?
    @ObservationIgnored private var pendingLocalResumeWasLive = false
    @ObservationIgnored private var savedPreAirPlayRoute: PreAirPlayAudioRoute = .builtInSpeaker
    @ObservationIgnored private var isRestoringPreAirPlayRoute = false

    @ObservationIgnored private var castBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var castBackgroundTaskGeneration: UInt64 = 0

    @ObservationIgnored private var dlnaDevicesRequiringMP4Fallback: Set<String> = []
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    @ObservationIgnored private var contentObservationGeneration: UInt64 = 0
    @ObservationIgnored private var lastPushedMediaKey: CastMediaKey?
    @ObservationIgnored private var lastSeekCommandAt: ContinuousClock.Instant?
    @ObservationIgnored private var isCurrentStreamLive = false

    private init() {
        selectedQuality = PlayerViewModel.preferredQuality

        discovery.onDevicesChanged = { [weak self] devices in
            self?.discoveredDevices = devices
        }
        discovery.onScanningChanged = { [weak self] scanning in
            self?.isScanning = scanning
        }

        wasAirPlayRouteActive = Self.currentAirPlayOutput() != nil
        capturePreAirPlayAudioRouteIfNotAirPlay()
        ensureAudioRouteObserver()
        ensureLifecycleObservers()
    }

    // MARK: - Pure Helpers (Testable)

    nonisolated static func resolvedPreferredQuality(
        currentQuality: Int,
        fallbackPreferredQuality: Int
    ) -> Int {
        currentQuality > 0 ? currentQuality : fallbackPreferredQuality
    }

    nonisolated static func shouldAttachDirectHTTPHeaders(
        playbackURL: URL,
        sourceURL: URL
    ) -> Bool {
        playbackURL == sourceURL
    }

    nonisolated static func shouldFallbackDLNAToMP4(
        elapsedSeconds: Double,
        mediaSegmentRequestCount: Int,
        transportState: DLNATransportState?,
        relTime: TimeInterval
    ) -> Bool {
        guard elapsedSeconds >= 3.5 else { return false }
        guard mediaSegmentRequestCount == 0 else { return false }
        guard relTime <= 0 else { return false }
        switch transportState ?? .unknown {
        case .stopped, .noMediaPresent, .unknown:
            return true
        case .playing, .paused, .transitioning:
            return false
        }
    }

    nonisolated static func shouldConfirmAirPlayRouteLoss(
        isAudioAirPlay: Bool,
        isExternalPlaybackActive: Bool,
        isConnectingAirPlay: Bool
    ) -> Bool {
        !isAudioAirPlay && !isExternalPlaybackActive && !isConnectingAirPlay
    }

    nonisolated static func shouldAutoStartAirPlayBridge(
        isAirPlayRouteActive: Bool,
        wasAirPlayRouteActive: Bool,
        airPlayBridgeRequested: Bool,
        suppressAutoReconnectUntilRouteLeaves: Bool,
        canCastCurrentPlayer: Bool
    ) -> Bool {
        guard isAirPlayRouteActive, canCastCurrentPlayer else { return false }
        guard !suppressAutoReconnectUntilRouteLeaves else { return false }
        return airPlayBridgeRequested || !wasAirPlayRouteActive
    }

    nonisolated static func shouldClearAirPlayReconnectSuppression(
        suppressAutoReconnectUntilRouteLeaves: Bool,
        isAudioAirPlay: Bool,
        isExternalPlaybackActive: Bool
    ) -> Bool {
        suppressAutoReconnectUntilRouteLeaves && !isAudioAirPlay && !isExternalPlaybackActive
    }

    nonisolated static func resolveAirPlayDisconnectAction(
        isAudioAirPlayStillConnected: Bool
    ) -> AirPlayDisconnectAction {
        isAudioAirPlayStillConnected
            ? .suppressReconnectAndAwaitRouteLeave
            : .resumeLocalImmediately
    }

    nonisolated static func shouldUpdateAirPlayRouteName(
        currentName: String,
        candidateName: String,
        hasExplicitAudioOutput: Bool,
        genericFallbackName: String = "AirPlay"
    ) -> Bool {
        guard hasExplicitAudioOutput else { return false }
        let trimmedCandidate = candidateName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCandidate.isEmpty, trimmedCandidate != currentName else { return false }
        if currentName == genericFallbackName {
            return true
        }
        return trimmedCandidate != genericFallbackName
    }

    nonisolated static func classifyPreAirPlayRoute(
        portTypes: [AVAudioSession.Port],
        inputUIDs: [(portType: AVAudioSession.Port, uid: String)]
    ) -> PreAirPlayAudioRoute {
        let externalOutputPorts: Set<AVAudioSession.Port> = [
            .bluetoothA2DP,
            .bluetoothHFP,
            .bluetoothLE,
            .headphones,
            .usbAudio,
            .carAudio
        ]
        let bluetoothPorts: Set<AVAudioSession.Port> = [
            .bluetoothA2DP,
            .bluetoothHFP,
            .bluetoothLE
        ]

        if let matchedPort = portTypes.first(where: { externalOutputPorts.contains($0) }) {
            let matchedUID: String?
            if let exact = inputUIDs.first(where: { $0.portType == matchedPort }) {
                matchedUID = exact.uid
            } else if bluetoothPorts.contains(matchedPort),
                      let bluetoothInput = inputUIDs.first(where: { bluetoothPorts.contains($0.portType) }) {
                matchedUID = bluetoothInput.uid
            } else if matchedPort == .headphones,
                      let headsetMic = inputUIDs.first(where: { $0.portType == .headsetMic }) {
                matchedUID = headsetMic.uid
            } else {
                matchedUID = nil
            }
            return .externalHeadphonesOrBluetooth(
                portTypeRaw: matchedPort.rawValue,
                uid: matchedUID
            )
        }

        if portTypes.contains(.builtInSpeaker) {
            return .builtInSpeaker
        }

        return .receiverOrDefault
    }

    // MARK: - Public API

    func registerSystemAirPlayPickerPresenter(
        id: UUID,
        present: @escaping @MainActor () -> Void
    ) {
        systemAirPlayPickerPresenters.removeAll { $0.id == id }
        systemAirPlayPickerPresenters.append(
            SystemAirPlayPickerPresenter(id: id, present: present)
        )
    }

    func unregisterSystemAirPlayPickerPresenter(id: UUID) {
        systemAirPlayPickerPresenters.removeAll { $0.id == id }
    }

    func beginAirPlaySelectionAndPresentSystemPicker() {
        pickerDismissResumeTask?.cancel()
        pickerDismissResumeTask = nil
        cancelAirPlayRouteRestoreIfNeeded()
        capturePreAirPlayAudioRouteIfNotAirPlay()

        if !isSystemAirPlayPickerPresented && !isPreparingAirPlaySelection {
            wasLocalPlayingBeforeAirPlayPicker = PlayerViewModel.existingShared?.isPlaying == true
        }
        isPresentingPickerForDisconnect = false
        isPreparingAirPlaySelection = true

        // Pause local AVAudioEngine playback first so RAOP audio does not fight AVPlayer external video.
        PlayerViewModel.existingShared?.pause()
        _ = prepareAirPlayPlayer()

        suppressAutoAirPlayReconnectUntilRouteLeaves = false
        pendingLocalResumeAfterRouteLeaves = nil
        pendingLocalResumeWasLive = false
        airPlayBridgeRequested = true

        if !presentLatestSystemAirPlayPicker() {
            PlayerLog.log("[Cast] No system AirPlay picker presenter registered; falling back to picker sheet")
            isPreparingAirPlaySelection = false
            isPickerPresented = true
        }
    }

    func noteSystemAirPlayPickerWillPresent() {
        pickerDismissResumeTask?.cancel()
        pickerDismissResumeTask = nil
        isSystemAirPlayPickerPresented = true

        if isPresentingPickerForDisconnect {
            PlayerViewModel.existingShared?.pause()
            return
        }

        cancelAirPlayRouteRestoreIfNeeded()
        capturePreAirPlayAudioRouteIfNotAirPlay()

        if !isPreparingAirPlaySelection {
            wasLocalPlayingBeforeAirPlayPicker = PlayerViewModel.existingShared?.isPlaying == true
        }
        isPreparingAirPlaySelection = false

        PlayerViewModel.existingShared?.pause()
        _ = prepareAirPlayPlayer()

        suppressAutoAirPlayReconnectUntilRouteLeaves = false
        pendingLocalResumeAfterRouteLeaves = nil
        pendingLocalResumeWasLive = false
        airPlayBridgeRequested = true
    }

    func noteSystemAirPlayPickerDidDismiss() {
        isSystemAirPlayPickerPresented = false
        isPreparingAirPlaySelection = false

        if isPresentingPickerForDisconnect {
            isPresentingPickerForDisconnect = false
            reconcileAirPlayRouteState()
            pickerDismissResumeTask?.cancel()
            pickerDismissResumeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.airPlayPickerDismissResumeDelay)
                guard let self, !Task.isCancelled else { return }
                self.pickerDismissResumeTask = nil
                self.reconcileAirPlayRouteState()
            }
            return
        }

        let shouldResumeLocalIfCancelled = wasLocalPlayingBeforeAirPlayPicker
        wasLocalPlayingBeforeAirPlayPicker = false

        pickerDismissResumeTask?.cancel()
        pickerDismissResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.airPlayPickerDismissResumeDelay)
            guard let self, !Task.isCancelled else { return }
            self.pickerDismissResumeTask = nil
            self.handleAirPlayPickerDismissSettled(
                shouldResumeLocalIfCancelled: shouldResumeLocalIfCancelled
            )
        }
    }

    func requestDisconnectFromUI() {
        switch state {
        case .castingAirPlay:
            performSmartAirPlayDisconnectFromUI()
        case .connecting where isConnectingAirPlay:
            performSmartAirPlayDisconnectFromUI()
        case .castingDLNA, .connecting, .failed, .idle:
            disconnect(resumeLocalPlayback: true)
        }
    }

    func presentPicker() {
        isPickerPresented = true
    }

    func startDiscovery() {
        discovery.start(scanDuration: 6.0, clearExisting: false)
    }

    func stopDiscovery() {
        discovery.stop()
    }

    @discardableResult
    func prepareAirPlayPlayer() -> AVPlayer {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        ensureAudioRouteObserver()
        ensureLifecycleObservers()

        if let existing = externalVideoPlayer {
            existing.allowsExternalPlayback = true
            existing.usesExternalPlaybackWhileExternalScreenIsActive = true
            existing.automaticallyWaitsToMinimizeStalling = true
            attachPersistentAirPlayHostIfNeeded(for: existing)
            if externalPlaybackObservation == nil {
                ensureExternalPlaybackObservation(for: existing)
            }
            return existing
        }

        let created = AVPlayer()
        created.allowsExternalPlayback = true
        created.usesExternalPlaybackWhileExternalScreenIsActive = true
        created.automaticallyWaitsToMinimizeStalling = true
        externalVideoPlayer = created
        attachPersistentAirPlayHostIfNeeded(for: created)
        ensureExternalPlaybackObservation(for: created)
        return created
    }

    func connectDLNA(_ device: DLNADevice) {
        guard let snapshot = captureCurrentMediaSnapshot(overrideQuality: nil, startAtOverride: nil) else {
            state = .failed(message: CastStreamError.missingMediaIdentity.localizedDescription)
            return
        }

        teardownActiveTransport(sendRemoteStop: true, clearProxy: true)
        sessionGeneration &+= 1
        let generation = sessionGeneration

        airPlayBridgeRequested = false
        pendingLocalResumeAfterRouteLeaves = nil
        pendingLocalResumeWasLive = false
        state = .connecting(deviceName: device.friendlyName)
        remoteCurrentTime = snapshot.startPosition
        remoteDuration = snapshot.duration
        remoteIsPlaying = false
        isCurrentStreamLive = snapshot.key.mode == .live

        PlayerViewModel.existingShared?.pause()

        activeConnectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performDLNAConnect(
                device: device,
                snapshot: snapshot,
                generation: generation,
                closePickerOnSuccess: true
            )
        }
    }

    func activateAirPlayBridgeIfNeeded() {
        cancelAirPlayRouteRestoreIfNeeded()
        suppressAutoAirPlayReconnectUntilRouteLeaves = false
        pendingLocalResumeAfterRouteLeaves = nil
        pendingLocalResumeWasLive = false
        airPlayBridgeRequested = true
        let player = prepareAirPlayPlayer()
        let output = Self.currentAirPlayOutput()
        let externalActive = player.isExternalPlaybackActive
        guard output != nil || externalActive else { return }

        let routeName = output.map(Self.resolvedAirPlayRouteName(from:))
            ?? String(localized: "AirPlay")

        switch state {
        case .castingAirPlay:
            return
        case .connecting:
            guard !isConnectingAirPlay, canCastCurrentPlayer else { return }
            startAirPlayBridge(routeName: routeName)
        case .castingDLNA, .idle, .failed:
            guard canCastCurrentPlayer else { return }
            startAirPlayBridge(routeName: routeName)
        }
    }

    func togglePlayPause() {
        switch state {
        case .castingDLNA(let device):
            let shouldPause = remoteIsPlaying
            remoteIsPlaying = !shouldPause
            let client = soapClient
            Task { @MainActor [weak self] in
                do {
                    if shouldPause {
                        try await client.pause(controlURL: device.avTransportControlURL)
                    } else {
                        try await client.play(controlURL: device.avTransportControlURL)
                    }
                } catch {
                    PlayerLog.log("[Cast] DLNA play/pause failed: \(error.localizedDescription)")
                    self?.remoteIsPlaying = shouldPause
                }
            }
        case .castingAirPlay:
            guard let player = externalVideoPlayer else { return }
            if remoteIsPlaying {
                player.pause()
                remoteIsPlaying = false
            } else {
                player.play()
                remoteIsPlaying = true
            }
        case .idle, .connecting, .failed:
            break
        }
    }

    func seek(to seconds: TimeInterval) {
        guard !isCurrentStreamLive, seconds.isFinite else { return }
        let upperBound = remoteDuration > 0 ? remoteDuration : max(seconds, 0)
        let clamped = min(max(seconds, 0), upperBound)

        remoteCurrentTime = clamped
        lastSeekCommandAt = ContinuousClock.now

        switch state {
        case .castingDLNA(let device):
            let client = soapClient
            Task {
                do {
                    try await client.seek(controlURL: device.avTransportControlURL, to: clamped)
                } catch {
                    PlayerLog.log("[Cast] DLNA seek failed: \(error.localizedDescription)")
                }
            }
        case .castingAirPlay:
            guard let player = externalVideoPlayer else { return }
            let target = CMTime(seconds: clamped, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        case .idle, .connecting, .failed:
            break
        }
    }

    func stepSeek(by delta: TimeInterval) {
        seek(to: remoteCurrentTime + delta)
    }

    func setVolume(_ volume: Int) {
        let clamped = min(max(volume, 0), 100)
        remoteVolume = clamped

        switch state {
        case .castingDLNA(let device):
            guard let renderingURL = device.renderingControlURL else { return }
            volumeTask?.cancel()
            let client = soapClient
            volumeTask = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                do {
                    try await client.setVolume(controlURL: renderingURL, volume: clamped)
                } catch {
                    PlayerLog.log("[Cast] DLNA setVolume failed: \(error.localizedDescription)")
                }
            }
        case .castingAirPlay:
            externalVideoPlayer?.volume = Float(clamped) / 100.0
        case .idle, .connecting, .failed:
            break
        }
    }

    func selectQuality(_ qn: Int) {
        guard qn > 0 else { return }
        selectedQuality = qn

        let resumePosition = isCurrentStreamLive ? 0 : remoteCurrentTime
        guard let snapshot = captureCurrentMediaSnapshot(
            overrideQuality: qn,
            startAtOverride: resumePosition
        ) else { return }

        switch state {
        case .castingDLNA(let device):
            activeConnectionTask?.cancel()
            pollingTask?.cancel()
            sessionGeneration &+= 1
            let generation = sessionGeneration
            activeConnectionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performDLNAConnect(
                    device: device,
                    snapshot: snapshot,
                    generation: generation,
                    closePickerOnSuccess: false
                )
            }
        case .castingAirPlay(let routeName):
            activeConnectionTask?.cancel()
            pollingTask?.cancel()
            sessionGeneration &+= 1
            let generation = sessionGeneration
            activeConnectionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performAirPlayConnect(
                    routeName: routeName,
                    snapshot: snapshot,
                    generation: generation,
                    closePickerOnSuccess: false,
                    forceSingleFileMP4: false
                )
            }
        case .idle, .connecting, .failed:
            break
        }
    }

    func disconnect(resumeLocalPlayback: Bool = true) {
        let resumeTime = remoteCurrentTime
        let wasActive = state.isActive
        let wasLive = isCurrentStreamLive

        sessionGeneration &+= 1
        contentObservationGeneration &+= 1
        teardownActiveTransport(sendRemoteStop: true, clearProxy: true)

        state = .idle
        remoteIsPlaying = false
        remoteCurrentTime = 0
        remoteDuration = 0
        availableQualities = []
        lastPushedMediaKey = nil
        lastSeekCommandAt = nil
        airPlayBridgeRequested = false
        isCurrentStreamLive = false
        wasLocalPlayingBeforeAirPlayPicker = false
        isPreparingAirPlaySelection = false
        isPresentingPickerForDisconnect = false
        pendingLocalResumeAfterRouteLeaves = nil
        pendingLocalResumeWasLive = false

        guard resumeLocalPlayback, wasActive else { return }
        resumeLocalPlayer(at: resumeTime, wasLive: wasLive)
    }

    // MARK: - DLNA Execution

    private func performDLNAConnect(
        device: DLNADevice,
        snapshot: CastMediaSnapshot,
        generation: UInt64,
        closePickerOnSuccess: Bool,
        forceSingleFileMP4Override: Bool? = nil
    ) async {
        let forceSingleFileMP4 = forceSingleFileMP4Override
            ?? dlnaDevicesRequiringMP4Fallback.contains(device.id)
        let preservedQualities = (lastPushedMediaKey == snapshot.key) ? availableQualities : []

        do {
            let resolved = try await resolveStream(
                for: snapshot,
                useLANProxy: true,
                forceSingleFileMP4: forceSingleFileMP4,
                preferHLSForLive: false
            )
            guard !Task.isCancelled, sessionGeneration == generation else { return }

            let isDASHHLS = !resolved.isLive
                && !forceSingleFileMP4
                && resolved.mimeType == "application/vnd.apple.mpegurl"

            // Stop previous transport state before loading new URI on strict TV renderers
            try? await soapClient.stop(controlURL: device.avTransportControlURL)
            guard !Task.isCancelled, sessionGeneration == generation else { return }

            do {
                try await soapClient.setAVTransportURI(
                    controlURL: device.avTransportControlURL,
                    uri: resolved.playbackURL.absoluteString,
                    title: resolved.title,
                    mimeType: resolved.mimeType,
                    isLive: resolved.isLive
                )
                guard !Task.isCancelled, sessionGeneration == generation else { return }

                try await soapClient.play(controlURL: device.avTransportControlURL)
                guard !Task.isCancelled, sessionGeneration == generation else { return }
            } catch {
                guard !Task.isCancelled, sessionGeneration == generation else { return }
                if isDASHHLS {
                    PlayerLog.log("[Cast] DLNA TV rejected HLS (\(error.localizedDescription)); falling back to single-file MP4 for device=\(device.friendlyName)")
                    dlnaDevicesRequiringMP4Fallback.insert(device.id)
                    if !resolved.availableQualities.isEmpty {
                        availableQualities = resolved.availableQualities.map { (id: $0.id, desc: $0.desc) }
                        lastPushedMediaKey = snapshot.key
                    }
                    await performDLNAConnect(
                        device: device,
                        snapshot: snapshot,
                        generation: generation,
                        closePickerOnSuccess: closePickerOnSuccess,
                        forceSingleFileMP4Override: true
                    )
                    return
                }
                throw error
            }

            if !resolved.isLive, snapshot.startPosition > 2 {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, sessionGeneration == generation else { return }
                try? await soapClient.seek(
                    controlURL: device.avTransportControlURL,
                    to: snapshot.startPosition
                )
                lastSeekCommandAt = ContinuousClock.now
            }

            state = .castingDLNA(device: device)
            remoteIsPlaying = true
            remoteCurrentTime = resolved.isLive ? 0 : snapshot.startPosition
            remoteDuration = resolved.isLive ? 0 : snapshot.duration
            selectedQuality = resolved.quality

            let resolvedQualityList = resolved.availableQualities.map { (id: $0.id, desc: $0.desc) }
            if forceSingleFileMP4 && preservedQualities.count > resolvedQualityList.count {
                availableQualities = preservedQualities
            } else if !resolvedQualityList.isEmpty {
                availableQualities = resolvedQualityList
            }

            isCurrentStreamLive = resolved.isLive
            lastPushedMediaKey = snapshot.key

            if closePickerOnSuccess {
                isPickerPresented = false
            }

            PlayerViewModel.existingShared?.pause()

            if let renderingURL = device.renderingControlURL,
               let volume = try? await soapClient.getVolume(controlURL: renderingURL),
               sessionGeneration == generation {
                remoteVolume = volume
            }

            startDLNAPolling(
                device: device,
                snapshot: snapshot,
                generation: generation,
                monitorHLSFallback: isDASHHLS
            )
            beginContentObservation()
        } catch {
            guard !Task.isCancelled, sessionGeneration == generation else { return }
            PlayerLog.log("[Cast] DLNA connect failed: \(error.localizedDescription)")
            state = .failed(message: error.localizedDescription)
        }
    }

    private func startDLNAPolling(
        device: DLNADevice,
        snapshot: CastMediaSnapshot,
        generation: UInt64,
        monitorHLSFallback: Bool
    ) {
        pollingTask?.cancel()
        let startedAt = ContinuousClock.now
        pollingTask = Task { @MainActor [weak self] in
            var hlsFallbackResolved = !monitorHLSFallback
            while let self, !Task.isCancelled, self.sessionGeneration == generation {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, self.sessionGeneration == generation else { break }

                if let player = PlayerViewModel.existingShared, player.isPlaying {
                    player.pause()
                }
                self.reconcilePlayerContentIfChanged()

                async let positionResult = try? self.soapClient.getPositionInfo(
                    controlURL: device.avTransportControlURL
                )
                async let transportResult = try? self.soapClient.getTransportInfo(
                    controlURL: device.avTransportControlURL
                )

                let (position, transport) = await (positionResult, transportResult)
                guard !Task.isCancelled, self.sessionGeneration == generation else { break }

                if !hlsFallbackResolved {
                    let elapsed = ContinuousClock.now - startedAt
                    let elapsedSeconds = Double(elapsed.components.seconds)
                        + Double(elapsed.components.attoseconds) / 1e18
                    let segRequests = self.resolver.proxy.mediaSegmentRequestCount
                    let reportedRelTime = position?.relTime ?? 0

                    if segRequests > 0 || reportedRelTime > 0 {
                        hlsFallbackResolved = true
                    } else if Self.shouldFallbackDLNAToMP4(
                        elapsedSeconds: elapsedSeconds,
                        mediaSegmentRequestCount: segRequests,
                        transportState: transport,
                        relTime: reportedRelTime
                    ) {
                        hlsFallbackResolved = true
                        PlayerLog.log("[Cast] DLNA TV did not fetch HLS segments after \(String(format: "%.1f", elapsedSeconds))s (state=\(transport?.rawValue ?? "nil")); auto-falling back to MP4 for device=\(device.friendlyName)")
                        self.dlnaDevicesRequiringMP4Fallback.insert(device.id)
                        self.sessionGeneration &+= 1
                        let fallbackGeneration = self.sessionGeneration
                        self.activeConnectionTask?.cancel()
                        self.activeConnectionTask = Task { @MainActor [weak self] in
                            guard let self else { return }
                            await self.performDLNAConnect(
                                device: device,
                                snapshot: snapshot,
                                generation: fallbackGeneration,
                                closePickerOnSuccess: false,
                                forceSingleFileMP4Override: true
                            )
                        }
                        break
                    } else if elapsedSeconds >= 12.0 {
                        hlsFallbackResolved = true
                    }
                }

                if let position, !self.isCurrentStreamLive {
                    if position.trackDuration > 0 {
                        self.remoteDuration = position.trackDuration
                    }
                    let withinSeekGrace: Bool = {
                        guard let lastSeek = self.lastSeekCommandAt else { return false }
                        return (ContinuousClock.now - lastSeek) < .seconds(2)
                    }()
                    if !withinSeekGrace, position.relTime >= 0 {
                        self.remoteCurrentTime = position.relTime
                    }
                }

                if let transport {
                    switch transport {
                    case .playing, .transitioning:
                        self.remoteIsPlaying = true
                    case .paused, .stopped, .noMediaPresent:
                        self.remoteIsPlaying = false
                    case .unknown:
                        break
                    }
                }
            }
        }
    }

    // MARK: - AirPlay Video Bridge & Lifecycle

    private func handleCastStateDidChange() {
        UIApplication.shared.isIdleTimerDisabled = state.isActive
        if !state.isActive {
            endCastBackgroundTaskIfNeeded()
        }
    }

    @discardableResult
    private func presentLatestSystemAirPlayPicker() -> Bool {
        guard let presenter = systemAirPlayPickerPresenters.last else {
            return false
        }
        presenter.present()
        return true
    }

    private func handleAirPlayPickerDismissSettled(shouldResumeLocalIfCancelled: Bool) {
        switch state {
        case .connecting, .castingAirPlay, .castingDLNA:
            return
        case .idle, .failed:
            break
        }

        let isAudioAirPlay = Self.currentAirPlayOutput() != nil
        let isExternalActive = externalVideoPlayer?.isExternalPlaybackActive ?? false

        if !isAudioAirPlay && !isExternalActive {
            airPlayBridgeRequested = false
            if shouldResumeLocalIfCancelled {
                PlayerViewModel.existingShared?.play()
            }
            return
        }

        if airPlayBridgeRequested && !suppressAutoAirPlayReconnectUntilRouteLeaves {
            reconcileAirPlayRouteState()
        }
    }

    private func performSmartAirPlayDisconnectFromUI() {
        let resumeTime = remoteCurrentTime
        let wasLive = isCurrentStreamLive
        let targetRoute = savedPreAirPlayRoute

        releaseExternalVideoPlaybackOccupancy()
        suppressAutoAirPlayReconnectUntilRouteLeaves = true
        disconnect(resumeLocalPlayback: false)

        let isAudioAirPlayStillConnected = Self.currentAirPlayOutput() != nil
        switch Self.resolveAirPlayDisconnectAction(
            isAudioAirPlayStillConnected: isAudioAirPlayStillConnected
        ) {
        case .resumeLocalImmediately:
            suppressAutoAirPlayReconnectUntilRouteLeaves = false
            pendingLocalResumeAfterRouteLeaves = nil
            pendingLocalResumeWasLive = false
            wasAirPlayRouteActive = false
            capturePreAirPlayAudioRouteIfNotAirPlay()
            resumeLocalPlayer(at: wasLive ? 0 : resumeTime, wasLive: wasLive)

        case .suppressReconnectAndAwaitRouteLeave:
            pendingLocalResumeAfterRouteLeaves = nil
            pendingLocalResumeWasLive = false
            PlayerViewModel.existingShared?.pause()
            restorePreAirPlayAudioRouteAndResume(
                targetRoute: targetRoute,
                resumeTime: wasLive ? 0 : resumeTime,
                wasLive: wasLive
            )
        }
    }

    private func releaseExternalVideoPlaybackOccupancy() {
        if let avPlayer = externalVideoPlayer {
            avPlayer.pause()
            avPlayer.replaceCurrentItem(with: nil)
            avPlayer.allowsExternalPlayback = false
            avPlayer.usesExternalPlaybackWhileExternalScreenIsActive = false
        }
        persistentAirPlayHostView?.playerLayer.player = nil
    }

    private func cancelAirPlayRouteRestoreIfNeeded() {
        airPlayRouteRestoreTask?.cancel()
        airPlayRouteRestoreTask = nil
        isRestoringPreAirPlayRoute = false
    }

    private func capturePreAirPlayAudioRouteIfNotAirPlay() {
        guard !isRestoringPreAirPlayRoute else { return }
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        guard !outputs.contains(where: { $0.portType == .airPlay }) else { return }
        let portTypes = outputs.map(\.portType)
        let inputUIDs = (session.availableInputs ?? []).map { (portType: $0.portType, uid: $0.uid) }
        savedPreAirPlayRoute = Self.classifyPreAirPlayRoute(
            portTypes: portTypes,
            inputUIDs: inputUIDs
        )
    }

    private func restorePreAirPlayAudioRouteAndResume(
        targetRoute: PreAirPlayAudioRoute,
        resumeTime: TimeInterval,
        wasLive: Bool
    ) {
        let generation = sessionGeneration
        airPlayRouteRestoreTask?.cancel()
        isRestoringPreAirPlayRoute = true

        airPlayRouteRestoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let session = AVAudioSession.sharedInstance()
            var needsPlaybackCategoryRestore = false

            defer {
                if needsPlaybackCategoryRestore {
                    try? session.setPreferredInput(nil)
                    try? session.overrideOutputAudioPort(.none)
                    try? session.setCategory(.playback, mode: .moviePlayback, options: [])
                    try? session.setActive(true)
                }
                if self.sessionGeneration == generation {
                    self.isRestoringPreAirPlayRoute = false
                    self.airPlayRouteRestoreTask = nil
                }
            }

            do {
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: [.defaultToSpeaker, .allowBluetoothA2DP]
                )
                needsPlaybackCategoryRestore = true
                try session.setActive(true)

                switch targetRoute {
                case .builtInSpeaker, .receiverOrDefault:
                    try session.overrideOutputAudioPort(.speaker)
                case .externalHeadphonesOrBluetooth(_, let uid):
                    if let uid,
                       let matchedInput = session.availableInputs?.first(where: { $0.uid == uid }) {
                        try? session.setPreferredInput(matchedInput)
                    } else {
                        try? session.overrideOutputAudioPort(.speaker)
                        try? session.overrideOutputAudioPort(.none)
                    }
                }
            } catch {
                PlayerLog.log("[Cast] Failed to override AVAudioSession route out of AirPlay: \(error.localizedDescription)")
            }

            try? await Task.sleep(for: Self.airPlayRouteRestoreSettleDuration)

            if needsPlaybackCategoryRestore {
                try? session.setPreferredInput(nil)
                try? session.overrideOutputAudioPort(.none)
                try? session.setCategory(.playback, mode: .moviePlayback, options: [])
                try? session.setActive(true)
                needsPlaybackCategoryRestore = false
            }

            guard !Task.isCancelled, self.sessionGeneration == generation else { return }
            self.isRestoringPreAirPlayRoute = false
            self.airPlayRouteRestoreTask = nil

            let stillAirPlayAudio = Self.currentAirPlayOutput() != nil
            let stillExternalActive = self.externalVideoPlayer?.isExternalPlaybackActive ?? false
            if !stillAirPlayAudio && !stillExternalActive {
                self.suppressAutoAirPlayReconnectUntilRouteLeaves = false
                self.pendingLocalResumeAfterRouteLeaves = nil
                self.pendingLocalResumeWasLive = false
                self.wasAirPlayRouteActive = false
                self.capturePreAirPlayAudioRouteIfNotAirPlay()
                self.resumeLocalPlayer(at: resumeTime, wasLive: wasLive)
            } else {
                PlayerLog.log("[Cast] AirPlay route remained active after programmatic restore; falling back to system route picker")
                self.suppressAutoAirPlayReconnectUntilRouteLeaves = true
                self.pendingLocalResumeAfterRouteLeaves = resumeTime
                self.pendingLocalResumeWasLive = wasLive
                PlayerViewModel.existingShared?.pause()
                self.isPresentingPickerForDisconnect = true
                if !self.presentLatestSystemAirPlayPicker() {
                    self.isPresentingPickerForDisconnect = false
                }
            }
        }
    }

    private func resumeLocalPlayer(at resumeTime: TimeInterval, wasLive: Bool) {
        guard let player = PlayerViewModel.existingShared else { return }
        if !wasLive, player.mode == .vod, resumeTime.isFinite, resumeTime > 1 {
            player.seek(to: resumeTime)
        }
        player.play()
    }

    private func currentHostWindow() -> UIWindow? {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScenes = windowScenes.filter {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }
        let orderedScenes = activeScenes.isEmpty ? windowScenes : activeScenes

        for scene in orderedScenes {
            if let keyNormal = scene.windows.first(where: {
                $0.isKeyWindow && $0.windowLevel == .normal && !$0.isHidden
            }) {
                return keyNormal
            }
        }
        for scene in orderedScenes {
            if let normal = scene.windows.first(where: {
                $0.windowLevel == .normal && !$0.isHidden
            }) {
                return normal
            }
        }
        for scene in orderedScenes {
            if let keyWindow = scene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow
            }
        }
        for scene in orderedScenes {
            if let firstWindow = scene.windows.first {
                return firstWindow
            }
        }
        return nil
    }

    private func attachPersistentAirPlayHostIfNeeded(for player: AVPlayer) {
        let hostView: PersistentAirPlayPlayerHostView
        if let existing = persistentAirPlayHostView {
            hostView = existing
        } else {
            let created = PersistentAirPlayPlayerHostView(
                frame: CGRect(x: 0, y: 0, width: 1, height: 1)
            )
            persistentAirPlayHostView = created
            hostView = created
        }

        if hostView.playerLayer.player !== player {
            hostView.playerLayer.player = player
        }

        guard let window = currentHostWindow() else { return }
        if hostView.superview !== window {
            hostView.removeFromSuperview()
            hostView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            window.addSubview(hostView)
        }
    }

    private func ensureAudioRouteObserver() {
        guard routeChangeObserver == nil else { return }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileAirPlayRouteState()
            }
        }
    }

    private func ensureLifecycleObservers() {
        if didEnterBackgroundObserver == nil {
            didEnterBackgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppDidEnterBackground()
                }
            }
        }
        if willEnterForegroundObserver == nil {
            willEnterForegroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppWillEnterForeground()
                }
            }
        }
        if keyWindowObserver == nil {
            keyWindowObserver = NotificationCenter.default.addObserver(
                forName: UIWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleKeyWindowDidChange()
                }
            }
        }
    }

    private func handleAppDidEnterBackground() {
        guard state.isActive else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        beginCastBackgroundTaskIfNeeded()
    }

    private func handleAppWillEnterForeground() {
        endCastBackgroundTaskIfNeeded()
        if let player = externalVideoPlayer, player.allowsExternalPlayback {
            attachPersistentAirPlayHostIfNeeded(for: player)
        }
        reconcileAirPlayRouteState()
    }

    private func handleKeyWindowDidChange() {
        if let player = externalVideoPlayer, player.allowsExternalPlayback {
            attachPersistentAirPlayHostIfNeeded(for: player)
        }
    }

    private func beginCastBackgroundTaskIfNeeded() {
        guard state.isActive else { return }
        guard castBackgroundTaskID == .invalid else { return }

        castBackgroundTaskGeneration &+= 1
        let generation = castBackgroundTaskGeneration
        let taskID = UIApplication.shared.beginBackgroundTask(
            withName: "SwiftPiliCastKeepAlive"
        ) { [weak self] in
            MainActor.assumeIsolated {
                self?.expireCastBackgroundTask(generation: generation)
            }
        }
        guard castBackgroundTaskGeneration == generation else {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
            }
            return
        }
        castBackgroundTaskID = taskID
    }

    private func expireCastBackgroundTask(generation: UInt64) {
        guard castBackgroundTaskGeneration == generation else { return }
        endCastBackgroundTaskIfNeeded()
    }

    private func endCastBackgroundTaskIfNeeded() {
        castBackgroundTaskGeneration &+= 1
        guard castBackgroundTaskID != .invalid else { return }
        let taskID = castBackgroundTaskID
        castBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
    }

    private nonisolated static func observeExternalPlayback(
        of player: AVPlayer,
        onChange: @escaping @Sendable (Bool) -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.isExternalPlaybackActive, options: [.new]) { _, change in
            onChange(change.newValue ?? false)
        }
    }

    private func ensureExternalPlaybackObservation(for player: AVPlayer) {
        externalPlaybackObservation?.invalidate()
        externalPlaybackObservation = Self.observeExternalPlayback(of: player) { [weak self] isActive in
            Task { @MainActor [weak self] in
                self?.handleExternalPlaybackActiveChanged(isActive)
            }
        }
    }

    private func handleExternalPlaybackActiveChanged(_ isActive: Bool) {
        PlayerLog.log("[Cast] AVPlayer isExternalPlaybackActive changed: \(isActive)")
        reconcileAirPlayRouteState()
    }

    private func scheduleAirPlayRouteLossConfirmation() {
        guard routeLossConfirmTask == nil else { return }
        let generation = sessionGeneration
        PlayerLog.log("[Cast] AirPlay route appears lost; waiting 2.5s before disconnecting")
        routeLossConfirmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.airPlayRouteLossDebounceDuration)
            guard let self, !Task.isCancelled else { return }
            self.routeLossConfirmTask = nil
            guard self.sessionGeneration == generation,
                  case .castingAirPlay = self.state
            else { return }
            let stillAudioAirPlay = Self.currentAirPlayOutput() != nil
            let stillExternalActive = self.externalVideoPlayer?.isExternalPlaybackActive ?? false
            if Self.shouldConfirmAirPlayRouteLoss(
                isAudioAirPlay: stillAudioAirPlay,
                isExternalPlaybackActive: stillExternalActive,
                isConnectingAirPlay: self.isConnectingAirPlay
            ) {
                PlayerLog.log("[Cast] AirPlay route loss confirmed after 2.5s; disconnecting")
                self.disconnect(resumeLocalPlayback: true)
            }
        }
    }

    private func reconcileAirPlayRouteState() {
        guard !isRestoringPreAirPlayRoute else { return }

        let airPlayOutput = Self.currentAirPlayOutput()
        let isAudioAirPlay = airPlayOutput != nil
        let externalActive = externalVideoPlayer?.isExternalPlaybackActive ?? false
        let isNowAirPlay = isAudioAirPlay || externalActive
        defer { wasAirPlayRouteActive = isNowAirPlay }

        if isNowAirPlay {
            routeLossConfirmTask?.cancel()
            routeLossConfirmTask = nil

            let genericName = String(localized: "AirPlay")
            let routeName = airPlayOutput.map(Self.resolvedAirPlayRouteName(from:))
                ?? genericName

            switch state {
            case .castingAirPlay(let currentName):
                if Self.shouldUpdateAirPlayRouteName(
                    currentName: currentName,
                    candidateName: routeName,
                    hasExplicitAudioOutput: isAudioAirPlay,
                    genericFallbackName: genericName
                ) {
                    state = .castingAirPlay(routeName: routeName)
                }
                if let player = PlayerViewModel.existingShared,
                   let pushedKey = lastPushedMediaKey,
                   Self.mediaKey(from: player) == pushedKey {
                    return
                }
            case .connecting:
                guard !isConnectingAirPlay, !suppressAutoAirPlayReconnectUntilRouteLeaves else { return }
                if airPlayBridgeRequested, canCastCurrentPlayer {
                    startAirPlayBridge(routeName: routeName)
                }
            case .castingDLNA:
                guard !suppressAutoAirPlayReconnectUntilRouteLeaves else { return }
                if airPlayBridgeRequested, canCastCurrentPlayer {
                    startAirPlayBridge(routeName: routeName)
                }
            case .idle, .failed:
                let shouldBridge = Self.shouldAutoStartAirPlayBridge(
                    isAirPlayRouteActive: isNowAirPlay,
                    wasAirPlayRouteActive: wasAirPlayRouteActive,
                    airPlayBridgeRequested: airPlayBridgeRequested,
                    suppressAutoReconnectUntilRouteLeaves: suppressAutoAirPlayReconnectUntilRouteLeaves,
                    canCastCurrentPlayer: canCastCurrentPlayer
                )
                if shouldBridge {
                    startAirPlayBridge(routeName: routeName)
                }
            }
        } else {
            capturePreAirPlayAudioRouteIfNotAirPlay()

            if Self.shouldClearAirPlayReconnectSuppression(
                suppressAutoReconnectUntilRouteLeaves: suppressAutoAirPlayReconnectUntilRouteLeaves,
                isAudioAirPlay: isAudioAirPlay,
                isExternalPlaybackActive: externalActive
            ) {
                suppressAutoAirPlayReconnectUntilRouteLeaves = false
                let pendingResume = pendingLocalResumeAfterRouteLeaves
                let pendingWasLive = pendingLocalResumeWasLive
                pendingLocalResumeAfterRouteLeaves = nil
                pendingLocalResumeWasLive = false
                if !state.isActive, let pendingResume {
                    resumeLocalPlayer(at: pendingResume, wasLive: pendingWasLive)
                }
            }

            if case .castingAirPlay = state,
               Self.shouldConfirmAirPlayRouteLoss(
                   isAudioAirPlay: isAudioAirPlay,
                   isExternalPlaybackActive: externalActive,
                   isConnectingAirPlay: isConnectingAirPlay
               ) {
                scheduleAirPlayRouteLossConfirmation()
            }
        }
    }

    private func waitForPlayerItemReadiness(
        _ item: AVPlayerItem,
        timeout: Duration = PlayerCastingController.airPlayItemReadinessTimeout
    ) async -> AirPlayItemReadiness {
        switch item.status {
        case .readyToPlay:
            return .readyToPlay
        case .failed:
            let message = item.error?.localizedDescription
                ?? CastStreamError.noPlayableStream.localizedDescription
            return .failed(message)
        case .unknown:
            break
        @unknown default:
            break
        }

        let gate = PlayerItemReadinessGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.start(observing: item, timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            gate.finish(.cancelled)
        }
    }

    private func startAirPlayBridge(routeName: String) {
        guard let snapshot = captureCurrentMediaSnapshot(overrideQuality: nil, startAtOverride: nil) else {
            return
        }

        _ = prepareAirPlayPlayer()
        teardownActiveTransport(sendRemoteStop: true, clearProxy: true)
        sessionGeneration &+= 1
        let generation = sessionGeneration

        isConnectingAirPlay = true
        state = .connecting(deviceName: routeName)
        remoteCurrentTime = snapshot.startPosition
        remoteDuration = snapshot.duration
        remoteIsPlaying = false
        isCurrentStreamLive = snapshot.key.mode == .live

        PlayerViewModel.existingShared?.pause()

        activeConnectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performAirPlayConnect(
                routeName: routeName,
                snapshot: snapshot,
                generation: generation,
                closePickerOnSuccess: true,
                forceSingleFileMP4: false
            )
        }
    }

    private func performAirPlayConnect(
        routeName: String,
        snapshot: CastMediaSnapshot,
        generation: UInt64,
        closePickerOnSuccess: Bool,
        forceSingleFileMP4: Bool
    ) async {
        isConnectingAirPlay = true
        defer {
            if sessionGeneration == generation {
                isConnectingAirPlay = false
            }
        }

        let preservedQualities = (lastPushedMediaKey == snapshot.key) ? availableQualities : []

        do {
            let resolved = try await resolveStream(
                for: snapshot,
                useLANProxy: true,
                forceSingleFileMP4: forceSingleFileMP4,
                preferHLSForLive: true
            )
            guard !Task.isCancelled, sessionGeneration == generation else { return }

            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)

            let asset: AVURLAsset
            if Self.shouldAttachDirectHTTPHeaders(playbackURL: resolved.playbackURL, sourceURL: resolved.sourceURL) {
                asset = AVURLAsset(
                    url: resolved.playbackURL,
                    options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers]
                )
            } else {
                asset = AVURLAsset(url: resolved.playbackURL)
            }
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 10

            let player = prepareAirPlayPlayer()
            player.replaceCurrentItem(with: item)
            player.volume = Float(remoteVolume) / 100.0

            let readiness = await waitForPlayerItemReadiness(
                item,
                timeout: Self.airPlayItemReadinessTimeout
            )
            guard !Task.isCancelled, sessionGeneration == generation else { return }

            switch readiness {
            case .failed(let errorMessage):
                PlayerLog.log("[Cast] AirPlay AVPlayerItem failed during connect: \(errorMessage)")
                if !resolved.isLive && !forceSingleFileMP4 {
                    PlayerLog.log("[Cast] Immediately retrying AirPlay with single-file MP4 fallback")
                    await performAirPlayConnect(
                        routeName: routeName,
                        snapshot: snapshot,
                        generation: generation,
                        closePickerOnSuccess: closePickerOnSuccess,
                        forceSingleFileMP4: true
                    )
                    return
                }
                throw NSError(
                    domain: "SwiftPili.AirPlay",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: errorMessage]
                )
            case .cancelled:
                return
            case .readyToPlay:
                break
            case .timedOut:
                PlayerLog.log("[Cast] AirPlay AVPlayerItem readiness timed out after 8s; proceeding to play")
            }

            if !resolved.isLive, snapshot.startPosition > 2 {
                let target = CMTime(seconds: snapshot.startPosition, preferredTimescale: 600)
                await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                lastSeekCommandAt = ContinuousClock.now
            }

            guard !Task.isCancelled, sessionGeneration == generation else { return }
            player.play()

            state = .castingAirPlay(routeName: routeName)
            remoteIsPlaying = true
            remoteCurrentTime = resolved.isLive ? 0 : snapshot.startPosition
            remoteDuration = resolved.isLive ? 0 : snapshot.duration
            selectedQuality = resolved.quality

            let resolvedQualityList = resolved.availableQualities.map { (id: $0.id, desc: $0.desc) }
            if forceSingleFileMP4 && preservedQualities.count > resolvedQualityList.count {
                availableQualities = preservedQualities
            } else if !resolvedQualityList.isEmpty {
                availableQualities = resolvedQualityList
            }

            isCurrentStreamLive = resolved.isLive
            lastPushedMediaKey = snapshot.key

            if closePickerOnSuccess {
                isPickerPresented = false
            }

            PlayerViewModel.existingShared?.pause()
            startAirPlayPolling(
                routeName: routeName,
                snapshot: snapshot,
                generation: generation,
                canFallbackToSingleFileMP4: !resolved.isLive && !forceSingleFileMP4
            )
            beginContentObservation()
        } catch {
            guard !Task.isCancelled, sessionGeneration == generation else { return }
            PlayerLog.log("[Cast] AirPlay bridge failed: \(error.localizedDescription)")
            state = .failed(message: error.localizedDescription)
        }
    }

    private func startAirPlayPolling(
        routeName: String,
        snapshot: CastMediaSnapshot,
        generation: UInt64,
        canFallbackToSingleFileMP4: Bool
    ) {
        pollingTask?.cancel()
        pollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.sessionGeneration == generation {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, self.sessionGeneration == generation else { break }

                if let local = PlayerViewModel.existingShared, local.isPlaying {
                    local.pause()
                }
                self.reconcilePlayerContentIfChanged()

                guard let avPlayer = self.externalVideoPlayer else { continue }

                if let currentItem = avPlayer.currentItem, currentItem.status == .failed {
                    let errorMessage = currentItem.error?.localizedDescription
                        ?? CastStreamError.noPlayableStream.localizedDescription
                    PlayerLog.log("[Cast] AirPlay AVPlayerItem failed: \(errorMessage)")
                    if canFallbackToSingleFileMP4 && !self.isCurrentStreamLive {
                        PlayerLog.log("[Cast] Retrying AirPlay with single-file MP4 fallback")
                        let retrySnapshot = CastMediaSnapshot(
                            key: snapshot.key,
                            liveURL: snapshot.liveURL,
                            title: snapshot.title,
                            startPosition: max(self.remoteCurrentTime, snapshot.startPosition),
                            duration: snapshot.duration,
                            preferredQuality: snapshot.preferredQuality
                        )
                        self.sessionGeneration &+= 1
                        let retryGeneration = self.sessionGeneration
                        self.activeConnectionTask?.cancel()
                        self.activeConnectionTask = Task { @MainActor [weak self] in
                            guard let self else { return }
                            await self.performAirPlayConnect(
                                routeName: routeName,
                                snapshot: retrySnapshot,
                                generation: retryGeneration,
                                closePickerOnSuccess: false,
                                forceSingleFileMP4: true
                            )
                        }
                    } else {
                        self.remoteIsPlaying = false
                        self.state = .failed(message: errorMessage)
                    }
                    break
                }

                if !self.isCurrentStreamLive {
                    let current = avPlayer.currentTime().seconds
                    let withinSeekGrace: Bool = {
                        guard let lastSeek = self.lastSeekCommandAt else { return false }
                        return (ContinuousClock.now - lastSeek) < .seconds(2)
                    }()
                    if !withinSeekGrace, current.isFinite, current >= 0 {
                        self.remoteCurrentTime = current
                    }
                    if let itemDuration = avPlayer.currentItem?.duration.seconds,
                       itemDuration.isFinite, itemDuration > 0 {
                        self.remoteDuration = itemDuration
                    }
                }
                self.remoteIsPlaying = avPlayer.timeControlStatus == .playing
                    || avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
    }

    // MARK: - Episode / Part Auto-Follow

    private func beginContentObservation() {
        contentObservationGeneration &+= 1
        observePlayerContentChanges(generation: contentObservationGeneration)
    }

    private func observePlayerContentChanges(generation: UInt64) {
        guard contentObservationGeneration == generation,
              state.isActive,
              let player = PlayerViewModel.existingShared
        else { return }

        withObservationTracking {
            _ = player.mode
            _ = player.currentAid
            _ = player.currentCid
            _ = player.currentSource
            _ = player.currentRoomID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.contentObservationGeneration == generation else { return }
                self.reconcilePlayerContentIfChanged()
                self.observePlayerContentChanges(generation: generation)
            }
        }
    }

    private func reconcilePlayerContentIfChanged() {
        guard state.isActive,
              let player = PlayerViewModel.existingShared
        else { return }

        if player.mode == .offline {
            disconnect(resumeLocalPlayback: false)
            return
        }

        let currentKey = Self.mediaKey(from: player)
        guard currentKey.isValid,
              let previousKey = lastPushedMediaKey,
              currentKey != previousKey
        else { return }

        lastPushedMediaKey = currentKey
        player.pause()

        contentPushTask?.cancel()
        contentPushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled else { return }
            self.pushUpdatedContentToActiveDevice()
        }
    }

    private func pushUpdatedContentToActiveDevice() {
        guard let snapshot = captureCurrentMediaSnapshot(
            overrideQuality: selectedQuality,
            startAtOverride: 0
        ) else { return }

        PlayerViewModel.existingShared?.pause()

        switch state {
        case .castingDLNA(let device):
            activeConnectionTask?.cancel()
            pollingTask?.cancel()
            sessionGeneration &+= 1
            let generation = sessionGeneration
            activeConnectionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performDLNAConnect(
                    device: device,
                    snapshot: snapshot,
                    generation: generation,
                    closePickerOnSuccess: false
                )
            }
        case .castingAirPlay(let routeName):
            activeConnectionTask?.cancel()
            pollingTask?.cancel()
            sessionGeneration &+= 1
            let generation = sessionGeneration
            activeConnectionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performAirPlayConnect(
                    routeName: routeName,
                    snapshot: snapshot,
                    generation: generation,
                    closePickerOnSuccess: false,
                    forceSingleFileMP4: false
                )
            }
        case .idle, .connecting, .failed:
            break
        }
    }

    // MARK: - Helpers

    private func teardownActiveTransport(sendRemoteStop: Bool, clearProxy: Bool) {
        activeConnectionTask?.cancel()
        activeConnectionTask = nil
        pollingTask?.cancel()
        pollingTask = nil
        volumeTask?.cancel()
        volumeTask = nil
        contentPushTask?.cancel()
        contentPushTask = nil
        routeLossConfirmTask?.cancel()
        routeLossConfirmTask = nil
        pickerDismissResumeTask?.cancel()
        pickerDismissResumeTask = nil
        cancelAirPlayRouteRestoreIfNeeded()
        isConnectingAirPlay = false

        if sendRemoteStop, case .castingDLNA(let device) = state {
            let client = soapClient
            Task {
                try? await client.stop(controlURL: device.avTransportControlURL)
            }
        }

        if let avPlayer = externalVideoPlayer {
            avPlayer.pause()
            avPlayer.replaceCurrentItem(with: nil)
        }

        if clearProxy {
            resolver.clearActiveProxyStream()
        }
    }

    private func resolveStream(
        for snapshot: CastMediaSnapshot,
        useLANProxy: Bool,
        forceSingleFileMP4: Bool,
        preferHLSForLive: Bool
    ) async throws -> ResolvedCastStream {
        switch snapshot.key.mode {
        case .offline:
            throw CastStreamError.unsupportedMode
        case .vod:
            guard let aid = snapshot.key.aid, let cid = snapshot.key.cid else {
                throw CastStreamError.missingMediaIdentity
            }
            return try await resolver.resolveVOD(
                aid: aid,
                cid: cid,
                epId: snapshot.key.epId,
                title: snapshot.title,
                preferredQuality: snapshot.preferredQuality,
                useLANProxy: useLANProxy,
                forceSingleFileMP4: forceSingleFileMP4
            )
        case .live:
            guard let roomID = snapshot.key.roomID else {
                throw CastStreamError.missingMediaIdentity
            }
            return try await resolver.resolveLive(
                roomID: roomID,
                currentURL: snapshot.liveURL,
                title: snapshot.title,
                preferredQuality: snapshot.preferredQuality > 0 ? snapshot.preferredQuality : nil,
                useLANProxy: useLANProxy,
                preferHLSForLive: preferHLSForLive
            )
        }
    }

    private func captureCurrentMediaSnapshot(
        overrideQuality: Int?,
        startAtOverride: TimeInterval?
    ) -> CastMediaSnapshot? {
        guard let player = PlayerViewModel.existingShared else { return nil }
        let key = Self.mediaKey(from: player)
        guard key.isValid else { return nil }

        let title: String = {
            if let metaTitle = player.nowPlayingMeta?.title, !metaTitle.isEmpty {
                return metaTitle
            }
            if let bvid = player.currentBvid, !bvid.isEmpty {
                return bvid
            }
            return String(localized: "Cast")
        }()

        let startPosition: TimeInterval = {
            if let startAtOverride {
                return max(0, startAtOverride)
            }
            guard key.mode == .vod else { return 0 }
            let t = player.displayTime
            return (t.isFinite && t > 2) ? t : 0
        }()

        let duration = (key.mode == .vod && player.duration.isFinite && player.duration > 0)
            ? player.duration
            : 0

        let quality: Int = {
            if let overrideQuality { return overrideQuality }
            if key.mode == .live { return 0 }
            return Self.resolvedPreferredQuality(
                currentQuality: player.currentQuality,
                fallbackPreferredQuality: PlayerViewModel.preferredQuality
            )
        }()

        return CastMediaSnapshot(
            key: key,
            liveURL: key.mode == .live ? player.currentURL : nil,
            title: title,
            startPosition: startPosition,
            duration: duration,
            preferredQuality: quality
        )
    }

    private static func mediaKey(from player: PlayerViewModel) -> CastMediaKey {
        let epId: Int?
        if case .pgc(let id) = player.currentSource {
            epId = id
        } else {
            epId = nil
        }
        return CastMediaKey(
            mode: player.mode,
            aid: player.currentAid,
            cid: player.currentCid,
            epId: epId,
            roomID: player.currentRoomID
        )
    }

    private static func currentAirPlayOutput() -> AVAudioSessionPortDescription? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }
    }

    private static func resolvedAirPlayRouteName(from output: AVAudioSessionPortDescription) -> String {
        let trimmed = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "AirPlay") : trimmed
    }
}

import AVFoundation
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - Single-Flight Coalesced Seek Queue

struct GIFSingleFlightSeekQueue: Equatable, Sendable {
    struct Dispatch: Equatable, Sendable {
        let targetSeconds: TimeInterval
        let generation: UInt64
    }

    private(set) var isSeekInFlight: Bool = false
    private(set) var inFlightTarget: TimeInterval?
    private(set) var pendingTarget: TimeInterval?
    private(set) var generation: UInt64 = 0

    mutating func enqueue(targetSeconds: TimeInterval) -> Dispatch? {
        let clamped = max(0, targetSeconds.isFinite ? targetSeconds : 0)
        if isSeekInFlight {
            pendingTarget = clamped
            return nil
        }

        isSeekInFlight = true
        inFlightTarget = clamped
        pendingTarget = nil
        return Dispatch(targetSeconds: clamped, generation: generation)
    }

    mutating func completeInFlight(generation completedGeneration: UInt64) -> Dispatch? {
        guard completedGeneration == generation else { return nil }

        if let nextTarget = pendingTarget {
            pendingTarget = nil
            inFlightTarget = nextTarget
            isSeekInFlight = true
            return Dispatch(targetSeconds: nextTarget, generation: generation)
        }

        isSeekInFlight = false
        inFlightTarget = nil
        return nil
    }

    mutating func reset() {
        generation &+= 1
        isSeekInFlight = false
        inFlightTarget = nil
        pendingTarget = nil
    }
}

// MARK: - Loop Boundary Policy

enum GIFLivePreviewLoopPolicy: Sendable {
    static let upperBoundaryMargin: TimeInterval = 0.02
    static let lowerBoundaryMargin: TimeInterval = 0.05
    static let periodicInterval = CMTime(value: 1, timescale: 30)

    static func shouldLoopBackToStart(
        currentTime: TimeInterval,
        timeRange: GIFTimeRange,
        isScrubbing: Bool,
        isPlaying: Bool
    ) -> Bool {
        guard !isScrubbing,
              isPlaying,
              currentTime.isFinite,
              timeRange.end > timeRange.start
        else {
            return false
        }
        return currentTime >= timeRange.end - upperBoundaryMargin
            || currentTime < timeRange.start - lowerBoundaryMargin
    }
}

// MARK: - Live Preview Player Controller

@MainActor
@Observable
final class GIFLivePreviewPlayerController {
    typealias SeekCompletion = @MainActor @Sendable (Bool) -> Void
    typealias SeekExecutor = @MainActor (
        AVPlayer,
        CMTime,
        CMTime,
        CMTime,
        @escaping SeekCompletion
    ) -> Void

    let player: AVPlayer

    private(set) var isReadyToPlay: Bool = false
    private(set) var isPlaying: Bool = false
    private(set) var isUserPaused: Bool = false
    private(set) var isScrubbing: Bool = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var activeTimeRange: GIFTimeRange = GIFTimeRange(
        start: 0,
        end: GIFTimeRange.defaultDuration
    )
    private(set) var hasBoundAsset: Bool = false

    @ObservationIgnored private var currentAsset: AVURLAsset?
    @ObservationIgnored private var currentItem: AVPlayerItem?
    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemEndObserver: NSObjectProtocol?
    @ObservationIgnored private var seekQueue = GIFSingleFlightSeekQueue()
    @ObservationIgnored private var bindGeneration: UInt64 = 0
    @ObservationIgnored private var isEditingActive: Bool = true
    @ObservationIgnored private var resumeLoopAfterSeek: Bool = false
    @ObservationIgnored private var isLoopSeekInFlight: Bool = false
    @ObservationIgnored private var pendingReadyReveal: Bool = false
    @ObservationIgnored private let seekExecutor: SeekExecutor

    init(
        player: AVPlayer = AVPlayer(),
        seekExecutor: SeekExecutor? = nil
    ) {
        self.player = player
        self.seekExecutor = seekExecutor ?? Self.defaultSeekExecutor
        configurePlayerDefaults()
    }

    private static func defaultSeekExecutor(
        player: AVPlayer,
        targetTime: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completion: @escaping SeekCompletion
    ) {
        player.seek(
            to: targetTime,
            toleranceBefore: toleranceBefore,
            toleranceAfter: toleranceAfter
        ) { finished in
            Task { @MainActor in
                completion(finished)
            }
        }
    }

    private nonisolated static func observeItemStatus(
        of item: AVPlayerItem,
        onChange: @escaping @Sendable (AVPlayerItem.Status) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { observedItem, change in
            onChange(change.newValue ?? observedItem.status)
        }
    }

    private func configurePlayerDefaults() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .none
    }

    // MARK: - Binding & Lifecycle

    func bind(resolvedAsset: ResolvedGIFAsset, timeRange: GIFTimeRange) {
        bind(asset: resolvedAsset.asset, timeRange: timeRange)
    }

    func bind(asset: AVURLAsset, timeRange: GIFTimeRange) {
        if currentAsset === asset, hasBoundAsset {
            updateTimeRange(timeRange)
            return
        }

        detachCurrentItem(resetUserPause: false)

        configurePlayerDefaults()
        currentAsset = asset
        hasBoundAsset = true
        activeTimeRange = timeRange
        currentTime = max(0, timeRange.start)
        isReadyToPlay = false
        isPlaying = false
        isScrubbing = false
        pendingReadyReveal = false

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 6.0
        currentItem = item

        let expectedGeneration = bindGeneration

        itemStatusObservation = Self.observeItemStatus(of: item) { [weak self] status in
            Task { @MainActor [weak self] in
                self?.handleItemStatusChanged(status, generation: expectedGeneration)
            }
        }

        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleItemDidPlayToEnd(generation: expectedGeneration)
            }
        }

        player.replaceCurrentItem(with: item)

        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: GIFLivePreviewLoopPolicy.periodicInterval,
            queue: .main
        ) { [weak self] cmTime in
            let seconds = CMTimeGetSeconds(cmTime)
            Task { @MainActor [weak self] in
                self?.handlePeriodicTime(seconds, generation: expectedGeneration)
            }
        }
    }

    func tearDown() {
        detachCurrentItem(resetUserPause: true)
    }

    private func detachCurrentItem(resetUserPause: Bool) {
        bindGeneration &+= 1
        seekQueue.reset()
        resumeLoopAfterSeek = false
        isLoopSeekInFlight = false
        pendingReadyReveal = false

        player.pause()

        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }

        itemStatusObservation?.invalidate()
        itemStatusObservation = nil

        if let endObserver = itemEndObserver {
            NotificationCenter.default.removeObserver(endObserver)
            itemEndObserver = nil
        }

        player.replaceCurrentItem(with: nil)

        currentItem = nil
        currentAsset = nil
        hasBoundAsset = false
        isReadyToPlay = false
        isPlaying = false
        isScrubbing = false
        if resetUserPause {
            isUserPaused = false
        }
    }

    // MARK: - Playback & Range Controls

    func updateTimeRange(_ newRange: GIFTimeRange, previewAt targetTime: TimeInterval? = nil) {
        activeTimeRange = newRange
        guard hasBoundAsset, !isScrubbing else { return }

        if isUserPaused || !isEditingActive {
            if let targetTime {
                let clamped = clampedPreviewTime(targetTime)
                currentTime = clamped
                performCoalescedSeek(to: clamped, resumePlaybackWhenDone: false)
            }
            return
        }

        let desiredSeekTarget: TimeInterval?
        if let targetTime {
            let clamped = max(newRange.start, min(newRange.end, clampedPreviewTime(targetTime)))
            if clamped >= newRange.end - 0.15 {
                let leadIn = min(0.6, newRange.duration * 0.5)
                desiredSeekTarget = max(newRange.start, newRange.end - leadIn)
            } else {
                desiredSeekTarget = clamped
            }
        } else if currentTime < newRange.start - GIFLivePreviewLoopPolicy.lowerBoundaryMargin
                    || currentTime >= newRange.end - GIFLivePreviewLoopPolicy.upperBoundaryMargin {
            desiredSeekTarget = newRange.start
        } else {
            desiredSeekTarget = nil
        }

        if let seekTarget = desiredSeekTarget {
            currentTime = seekTarget
            isLoopSeekInFlight = true
            performCoalescedSeek(to: seekTarget, resumePlaybackWhenDone: true)
        }
    }

    func beginRangeScrub() {
        isScrubbing = true
        resumeLoopAfterSeek = false
        isLoopSeekInFlight = false
        if pendingReadyReveal {
            pendingReadyReveal = false
            isReadyToPlay = true
        }
        player.pause()
        isPlaying = false
        seekQueue.reset()
    }

    func scrub(to previewSeconds: TimeInterval) {
        let clamped = clampedPreviewTime(previewSeconds)
        if !isScrubbing {
            beginRangeScrub()
        }
        currentTime = clamped
        resumeLoopAfterSeek = false
        performCoalescedSeek(to: clamped, resumePlaybackWhenDone: false)
    }

    func endRangeScrub(timeRange: GIFTimeRange) {
        activeTimeRange = timeRange
        isScrubbing = false
        isLoopSeekInFlight = false
        seekQueue.reset()

        guard hasBoundAsset else {
            isPlaying = false
            return
        }

        if !isUserPaused && isEditingActive {
            currentTime = max(0, timeRange.start)
            isLoopSeekInFlight = true
            performCoalescedSeek(to: timeRange.start, resumePlaybackWhenDone: true)
        } else {
            isPlaying = false
            if currentTime < timeRange.start || currentTime > timeRange.end {
                let clamped = min(max(currentTime, timeRange.start), timeRange.end)
                currentTime = clamped
                performCoalescedSeek(to: clamped, resumePlaybackWhenDone: false)
            }
        }
    }

    func togglePlayPause() {
        guard hasBoundAsset else { return }

        if isUserPaused {
            isUserPaused = false
            guard !isScrubbing && isEditingActive else { return }
            if currentTime < activeTimeRange.start - GIFLivePreviewLoopPolicy.lowerBoundaryMargin
                || currentTime >= activeTimeRange.end - GIFLivePreviewLoopPolicy.upperBoundaryMargin {
                currentTime = activeTimeRange.start
                isLoopSeekInFlight = true
                performCoalescedSeek(to: activeTimeRange.start, resumePlaybackWhenDone: true)
            } else {
                startLoopPlayback()
            }
        } else {
            isUserPaused = true
            resumeLoopAfterSeek = false
            isLoopSeekInFlight = false
            player.pause()
            isPlaying = false
        }
    }

    func setEditingActive(_ active: Bool) {
        isEditingActive = active
        guard hasBoundAsset else { return }

        if active {
            if !isUserPaused && !isScrubbing && isReadyToPlay {
                if currentTime < activeTimeRange.start - GIFLivePreviewLoopPolicy.lowerBoundaryMargin
                    || currentTime >= activeTimeRange.end - GIFLivePreviewLoopPolicy.upperBoundaryMargin {
                    currentTime = activeTimeRange.start
                    isLoopSeekInFlight = true
                    performCoalescedSeek(to: activeTimeRange.start, resumePlaybackWhenDone: true)
                } else {
                    startLoopPlayback()
                }
            }
        } else {
            resumeLoopAfterSeek = false
            isLoopSeekInFlight = false
            player.pause()
            isPlaying = false
        }
    }

    // MARK: - Observer Handlers

    func handleItemStatusChanged(_ status: AVPlayerItem.Status, generation: UInt64? = nil) {
        if let generation, generation != bindGeneration {
            return
        }
        guard hasBoundAsset else { return }

        if status == .readyToPlay, !isReadyToPlay {
            if isScrubbing {
                isReadyToPlay = true
                performCoalescedSeek(to: currentTime, resumePlaybackWhenDone: false)
            } else {
                pendingReadyReveal = true
                currentTime = max(0, activeTimeRange.start)
                isLoopSeekInFlight = true
                performCoalescedSeek(
                    to: activeTimeRange.start,
                    resumePlaybackWhenDone: !isUserPaused && isEditingActive
                )
            }
        }
    }

    func handlePeriodicTime(_ seconds: TimeInterval, generation: UInt64? = nil) {
        if let generation, generation != bindGeneration {
            return
        }
        guard hasBoundAsset, !isScrubbing, seconds.isFinite else { return }

        let safeSeconds = max(0, seconds)
        if !isLoopSeekInFlight {
            currentTime = safeSeconds
        }

        if GIFLivePreviewLoopPolicy.shouldLoopBackToStart(
            currentTime: safeSeconds,
            timeRange: activeTimeRange,
            isScrubbing: isScrubbing,
            isPlaying: isPlaying
        ),
           !isLoopSeekInFlight {
            isLoopSeekInFlight = true
            currentTime = max(0, activeTimeRange.start)
            performCoalescedSeek(
                to: activeTimeRange.start,
                resumePlaybackWhenDone: !isUserPaused && isEditingActive
            )
        }
    }

    func handleItemDidPlayToEnd(generation: UInt64? = nil) {
        if let generation, generation != bindGeneration {
            return
        }
        guard hasBoundAsset, !isScrubbing, !isUserPaused, isEditingActive else { return }

        isLoopSeekInFlight = true
        currentTime = max(0, activeTimeRange.start)
        performCoalescedSeek(to: activeTimeRange.start, resumePlaybackWhenDone: true)
    }

    // MARK: - Single-Flight Seek Execution

    private func performCoalescedSeek(
        to targetSeconds: TimeInterval,
        resumePlaybackWhenDone: Bool
    ) {
        resumeLoopAfterSeek = resumePlaybackWhenDone
        guard let dispatch = seekQueue.enqueue(targetSeconds: targetSeconds) else {
            return
        }
        executeSeek(dispatch: dispatch, expectedBindGeneration: bindGeneration)
    }

    private func executeSeek(
        dispatch: GIFSingleFlightSeekQueue.Dispatch,
        expectedBindGeneration: UInt64
    ) {
        let targetCMTime = CMTime(seconds: dispatch.targetSeconds, preferredTimescale: 600)
        seekExecutor(
            player,
            targetCMTime,
            .zero,
            .zero
        ) { [weak self] _ in
            guard let self, expectedBindGeneration == self.bindGeneration else {
                return
            }

            if self.pendingReadyReveal {
                self.pendingReadyReveal = false
                self.isReadyToPlay = true
            }

            if let nextDispatch = self.seekQueue.completeInFlight(generation: dispatch.generation) {
                self.executeSeek(
                    dispatch: nextDispatch,
                    expectedBindGeneration: expectedBindGeneration
                )
                return
            }

            self.isLoopSeekInFlight = false
            if self.resumeLoopAfterSeek
                && !self.isScrubbing
                && !self.isUserPaused
                && self.isEditingActive {
                self.resumeLoopAfterSeek = false
                self.startLoopPlayback()
            }
        }
    }

    private func startLoopPlayback() {
        configurePlayerDefaults()
        player.play()
        isPlaying = true
    }

    private func clampedPreviewTime(_ seconds: TimeInterval) -> TimeInterval {
        max(0, seconds.isFinite ? seconds : 0)
    }
}

// MARK: - AVPlayerLayer UIViewRepresentable

final class GIFLiveVideoContainerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        guard let avLayer = layer as? AVPlayerLayer else {
            preconditionFailure("Expected AVPlayerLayer backing layer")
        }
        return avLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct GIFLiveVideoLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> GIFLiveVideoContainerView {
        let view = GIFLiveVideoContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ uiView: GIFLiveVideoContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != .resizeAspect {
            uiView.playerLayer.videoGravity = .resizeAspect
        }
    }

    static func dismantleUIView(_ uiView: GIFLiveVideoContainerView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

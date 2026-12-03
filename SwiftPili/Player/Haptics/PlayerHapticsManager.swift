import CoreGraphics
import CoreHaptics
import Foundation
import Observation
import UIKit

// MARK: - Official Haptic Timeline Model

struct HapticTimelineEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case transient
        case continuous(duration: TimeInterval)
    }

    let time: TimeInterval
    let kind: Kind
    let intensity: Float
    let sharpness: Float
}

// MARK: - Real-Time Audio Beat Haptic Analyzer

struct AudioBeatHapticPulse: Equatable, Sendable {
    let time: TimeInterval
    let intensity: Float
    let sharpness: Float
    let lowBandRMS: Float
    let onsetRatio: Float
}

/// Pure low-frequency transient detector that extracts kick drums, sub-bass drops,
/// and impact hits (~140 Hz first-order low-pass envelope) while rejecting steady
/// midrange speech and dialogue.
struct AudioBeatHapticAnalyzer: Sendable {
    let cutoffHz: Double
    let cooldownSeconds: TimeInterval
    let minLowBandRMS: Float
    let onsetThreshold: Float
    let minLowBandDominance: Float
    let noiseFloor: Float

    private var lowPassState: Float = 0
    private var baselineRMS: Float
    private var lastTriggerTime: TimeInterval?
    private var lastEvaluatedTime: TimeInterval?
    private var lastAnalyzedWindowPTS: TimeInterval?

    init(
        cutoffHz: Double = 140.0,
        cooldownSeconds: TimeInterval = 0.095,
        minLowBandRMS: Float = 0.065,
        onsetThreshold: Float = 1.65,
        minLowBandDominance: Float = 0.28,
        noiseFloor: Float = 0.045
    ) {
        self.cutoffHz = max(30.0, cutoffHz)
        self.cooldownSeconds = max(0.05, cooldownSeconds)
        self.minLowBandRMS = max(0.005, minLowBandRMS)
        self.onsetThreshold = max(1.1, onsetThreshold)
        self.minLowBandDominance = Self.clamp(minLowBandDominance, min: 0.05, max: 0.95)
        self.noiseFloor = max(0.005, noiseFloor)
        self.baselineRMS = self.noiseFloor
    }

    mutating func reset() {
        lowPassState = 0
        baselineRMS = noiseFloor
        lastTriggerTime = nil
        lastEvaluatedTime = nil
        lastAnalyzedWindowPTS = nil
    }

    mutating func analyze(
        samples: [Float],
        sampleRate: Double,
        timestamp: TimeInterval
    ) -> AudioBeatHapticPulse? {
        guard !samples.isEmpty,
              sampleRate.isFinite,
              sampleRate > 0,
              timestamp.isFinite else {
            return nil
        }

        if let lastEvaluated = lastEvaluatedTime,
           timestamp < lastEvaluated - 0.05 || timestamp > lastEvaluated + 0.65 {
            reset()
        }
        lastEvaluatedTime = timestamp

        var sum: Double = 0
        var validCount = 0
        for sample in samples where sample.isFinite {
            sum += Double(sample)
            validCount += 1
        }
        guard validCount > 0 else { return nil }
        let mean = Float(sum / Double(validCount))

        let rc = 1.0 / (2.0 * Double.pi * cutoffHz)
        let dt = 1.0 / sampleRate
        let alpha = Float(dt / (rc + dt))

        var fullSquareSum: Double = 0
        var lowSquareSum: Double = 0
        var lp = lowPassState

        for raw in samples {
            let centered = raw.isFinite ? (raw - mean) : 0
            lp += alpha * (centered - lp)
            let centeredDouble = Double(centered)
            let lowDouble = Double(lp)
            fullSquareSum += centeredDouble * centeredDouble
            lowSquareSum += lowDouble * lowDouble
        }
        lowPassState = lp.isFinite ? lp : 0

        let invCount = 1.0 / Double(validCount)
        let fullBandRMS = Float(sqrt(fullSquareSum * invCount))
        let lowBandRMS = Float(sqrt(lowSquareSum * invCount))
        let lowBandDominance = fullBandRMS > 1e-6 ? (lowBandRMS / fullBandRMS) : 0
        let effectiveBaseline = max(baselineRMS, noiseFloor)
        let onsetRatio = lowBandRMS / effectiveBaseline

        let cooldownSatisfied: Bool
        if let lastTrigger = lastTriggerTime {
            cooldownSatisfied = (timestamp - lastTrigger) >= (cooldownSeconds - 1e-6)
        } else {
            cooldownSatisfied = true
        }

        let shouldTrigger = cooldownSatisfied
            && lowBandRMS >= minLowBandRMS
            && lowBandDominance >= minLowBandDominance
            && onsetRatio >= onsetThreshold

        if shouldTrigger {
            lastTriggerTime = timestamp
            baselineRMS = max(baselineRMS * 0.5 + lowBandRMS * 0.5, lowBandRMS * 0.72)
        } else if lowBandRMS > baselineRMS {
            baselineRMS = baselineRMS * 0.65 + lowBandRMS * 0.35
        } else {
            baselineRMS = max(noiseFloor, baselineRMS * 0.84 + lowBandRMS * 0.16)
        }

        guard shouldTrigger else { return nil }

        let energyNorm = Self.clamp((lowBandRMS - minLowBandRMS) / 0.32, min: 0, max: 1)
        let onsetNorm = Self.clamp((onsetRatio - onsetThreshold) / 2.2, min: 0, max: 1)
        let intensity = Self.clamp(
            0.28 + 0.60 * (0.58 * energyNorm + 0.42 * onsetNorm),
            min: 0.28,
            max: 0.88
        )
        let punchNorm = Self.clamp(1.0 - lowBandDominance, min: 0, max: 1)
        let sharpness = Self.clamp(
            0.20 + 0.42 * (0.68 * onsetNorm + 0.32 * punchNorm),
            min: 0.20,
            max: 0.62
        )

        return AudioBeatHapticPulse(
            time: timestamp,
            intensity: intensity,
            sharpness: sharpness,
            lowBandRMS: lowBandRMS,
            onsetRatio: onsetRatio
        )
    }

    mutating func analyze(
        chunks: [AudioPCMSubtitleChunk],
        playbackTime: TimeInterval,
        windowDuration: TimeInterval = 0.05
    ) -> AudioBeatHapticPulse? {
        guard !chunks.isEmpty,
              playbackTime.isFinite,
              windowDuration.isFinite,
              windowDuration > 0 else {
            return nil
        }

        let clampedWindow = min(max(windowDuration, 0.04), 0.06)
        guard let extracted = Self.extractWindow(
            from: chunks,
            playbackTime: playbackTime,
            windowDuration: clampedWindow
        ) else {
            return nil
        }

        if let previousPTS = lastAnalyzedWindowPTS,
           abs(extracted.windowStartPTS - previousPTS) < 0.012 {
            return nil
        }
        lastAnalyzedWindowPTS = extracted.windowStartPTS

        return analyze(
            samples: extracted.samples,
            sampleRate: extracted.sampleRate,
            timestamp: extracted.windowStartPTS
        )
    }

    private struct ExtractedWindow {
        let samples: [Float]
        let sampleRate: Double
        let windowStartPTS: TimeInterval
    }

    private static func extractWindow(
        from chunks: [AudioPCMSubtitleChunk],
        playbackTime: TimeInterval,
        windowDuration: TimeInterval
    ) -> ExtractedWindow? {
        let validChunks = chunks.filter {
            !$0.monoSamples.isEmpty && $0.pts.isFinite && $0.sampleRate.isFinite && $0.sampleRate > 0
        }
        guard let first = validChunks.first else { return nil }

        let targetStart = playbackTime - 0.01
        let targetEnd = targetStart + windowDuration

        if let window = sliceChunks(validChunks, start: targetStart, end: targetEnd) {
            return window
        }

        // Unread PCM buffer starts slightly ahead of audible playbackTime by output latency.
        if first.pts >= playbackTime, first.pts <= playbackTime + 0.14 {
            return sliceChunks(validChunks, start: first.pts, end: first.pts + windowDuration)
        }

        return nil
    }

    private static func sliceChunks(
        _ chunks: [AudioPCMSubtitleChunk],
        start: TimeInterval,
        end: TimeInterval
    ) -> ExtractedWindow? {
        var collected: [Float] = []
        var sampleRate: Double?
        var actualStartPTS: TimeInterval?

        for chunk in chunks {
            guard chunk.endPTS > start, chunk.pts < end else { continue }
            if let rate = sampleRate, abs(rate - chunk.sampleRate) > 1.0 {
                break
            }
            sampleRate = chunk.sampleRate
            let sr = chunk.sampleRate
            let localStartOffset = max(0, start - chunk.pts)
            let localEndOffset = min(chunk.duration, end - chunk.pts)
            let startIndex = max(0, min(chunk.monoSamples.count, Int((localStartOffset * sr).rounded(.down))))
            let endIndex = max(startIndex, min(chunk.monoSamples.count, Int((localEndOffset * sr).rounded(.up))))
            guard endIndex > startIndex else { continue }
            if actualStartPTS == nil {
                actualStartPTS = chunk.pts + Double(startIndex) / sr
            }
            collected.append(contentsOf: chunk.monoSamples[startIndex..<endIndex])
        }

        guard !collected.isEmpty,
              let resolvedRate = sampleRate,
              let resolvedStart = actualStartPTS else {
            return nil
        }

        return ExtractedWindow(
            samples: collected,
            sampleRate: resolvedRate,
            windowStartPTS: resolvedStart
        )
    }

    private static func clamp(_ value: Float, min lower: Float, max upper: Float) -> Float {
        Swift.min(Swift.max(value, lower), upper)
    }
}

// MARK: - Notification Observer Helper

private final class HapticsObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []

    init(center: NotificationCenter) {
        self.center = center
    }

    func store(_ token: NSObjectProtocol) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    deinit {
        lock.lock()
        let current = tokens
        tokens.removeAll()
        lock.unlock()
        for token in current {
            center.removeObserver(token)
        }
    }
}

// MARK: - Player Haptics Manager

@MainActor
@Observable
final class PlayerHapticsManager {
    static let shared = PlayerHapticsManager()
    static let interactionHapticsEnabledKey = "player.interactionHapticsEnabled"
    static let dynamicVideoHapticsEnabledKey = "player.dynamicVideoHapticsEnabled"

    var interactionHapticsEnabled: Bool {
        didSet {
            guard !isSyncingDefaults, interactionHapticsEnabled != oldValue else { return }
            UserDefaults.standard.set(interactionHapticsEnabled, forKey: Self.interactionHapticsEnabledKey)
            if !interactionHapticsEnabled {
                cancelTripleComboHold()
            }
            refreshVideoHapticsState()
        }
    }

    var dynamicVideoHapticsEnabled: Bool {
        didSet {
            guard !isSyncingDefaults, dynamicVideoHapticsEnabled != oldValue else { return }
            UserDefaults.standard.set(dynamicVideoHapticsEnabled, forKey: Self.dynamicVideoHapticsEnabledKey)
            refreshVideoHapticsState()
        }
    }

    var supportsHardwareHaptics: Bool {
        hardwareSupportsHaptics
    }

    func reloadFromDefaults() {
        isSyncingDefaults = true
        defer { isSyncingDefaults = false }
        if let interaction = UserDefaults.standard.object(forKey: Self.interactionHapticsEnabledKey) as? Bool {
            interactionHapticsEnabled = interaction
        }
        if let dynamic = UserDefaults.standard.object(forKey: Self.dynamicVideoHapticsEnabledKey) as? Bool {
            dynamicVideoHapticsEnabled = dynamic
        }
        refreshVideoHapticsState()
    }

    private(set) var hasOfficialVibrationTrack: Bool = false

    @ObservationIgnored private let hardwareSupportsHaptics: Bool
    @ObservationIgnored private let observerBox = HapticsObserverBox(center: .default)
    @ObservationIgnored private var isSyncingDefaults = false
    @ObservationIgnored private var isAppActive = true

    @ObservationIgnored private var engine: CHHapticEngine?
    @ObservationIgnored private var engineRunning = false

    // Official timeline playback state
    @ObservationIgnored private var officialEvents: [HapticTimelineEvent] = []
    @ObservationIgnored private var nextOfficialEventIndex = 0
    @ObservationIgnored private var lastTimelineTime: TimeInterval?
    @ObservationIgnored private var loadedOfficialKey: String?
    @ObservationIgnored private var probedVideoKey: String?
    @ObservationIgnored private var officialLoadTask: Task<Void, Never>?

    // Video sync loop and dynamic beat analyzer state
    @ObservationIgnored private weak var trackedPlayer: PlayerViewModel?
    @ObservationIgnored private var videoSyncTask: Task<Void, Never>?
    @ObservationIgnored private var beatAnalyzer = AudioBeatHapticAnalyzer()

    // Triple-combo progressive hold state
    @ObservationIgnored private var tripleHoldPlayer: CHHapticAdvancedPatternPlayer?
    @ObservationIgnored private var tripleHoldLastMilestoneIndex = -1
    @ObservationIgnored private var lastPeakTickUptime: TimeInterval = 0

    private static let tripleHoldMilestones: [CGFloat] = [0.08, 0.28, 0.50, 0.72, 0.90]
    private nonisolated static let maxVibrationTrackBytes = 4 * 1024 * 1024

    private init() {
        hardwareSupportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        interactionHapticsEnabled = Self.readStoredBool(
            key: Self.interactionHapticsEnabledKey,
            defaultValue: true
        )
        dynamicVideoHapticsEnabled = Self.readStoredBool(
            key: Self.dynamicVideoHapticsEnabledKey,
            defaultValue: false
        )
        isAppActive = UIApplication.shared.applicationState != .background
        installLifecycleObservers()
    }

    // MARK: - Playback Haptics Sync

    func syncPlaybackState(player: PlayerViewModel) {
        trackedPlayer = player
        syncPreferencesFromDefaultsIfNeeded()

        if let aid = player.currentAid, let cid = player.currentCid, aid > 0, cid > 0 {
            let videoKey = "\(aid)-\(cid)"
            if let existing = loadedOfficialKey, !existing.hasPrefix("\(videoKey)|") {
                clearOfficialTrackState()
            }
            if !hasOfficialVibrationTrack,
               probedVideoKey != videoKey,
               player.mode != .live,
               player.offlineAsset == nil,
               hardwareSupportsHaptics,
               (interactionHapticsEnabled || dynamicVideoHapticsEnabled) {
                loadOfficialTrackIfAvailable(urlString: nil, aid: aid, cid: cid)
            }
        } else if player.mode == .live {
            clearOfficialTrackState()
        }

        refreshVideoHapticsState()
    }

    func loadOfficialTrackIfAvailable(urlString: String?, aid: Int?, cid: Int?) {
        let trimmedURL = urlString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = (trimmedURL?.isEmpty == false) ? trimmedURL : nil
        let videoKey: String? = {
            if let aid, let cid, aid > 0, cid > 0 { return "\(aid)-\(cid)" }
            return nil
        }()

        if let normalizedURL {
            let loadKey = "\(videoKey ?? "direct")|\(normalizedURL)"
            if loadedOfficialKey == loadKey { return }
            officialLoadTask?.cancel()
            loadedOfficialKey = loadKey
            if let videoKey { probedVideoKey = videoKey }
            clearTimelineEventsOnly()

            officialLoadTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let events = await Self.fetchAndParseOfficialTimeline(urlString: normalizedURL)
                guard !Task.isCancelled, self.loadedOfficialKey == loadKey else { return }
                self.applyOfficialTimeline(events)
            }
            return
        }

        guard let aid, let cid, aid > 0, cid > 0, let videoKey else {
            clearOfficialTrackState()
            return
        }

        if let existing = loadedOfficialKey, existing.hasPrefix("\(videoKey)|") {
            return
        }
        guard probedVideoKey != videoKey else { return }
        probedVideoKey = videoKey
        clearTimelineEventsOnly()

        guard hardwareSupportsHaptics,
              (interactionHapticsEnabled || dynamicVideoHapticsEnabled) else {
            return
        }

        officialLoadTask?.cancel()
        officialLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let info = try? await VideoAPI.getPlayerInfo(aid: aid, cid: cid),
                  !Task.isCancelled,
                  self.probedVideoKey == videoKey,
                  let resolvedURL = info.vibrationFileURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !resolvedURL.isEmpty else {
                return
            }
            let loadKey = "\(videoKey)|\(resolvedURL)"
            self.loadedOfficialKey = loadKey
            let events = await Self.fetchAndParseOfficialTimeline(urlString: resolvedURL)
            guard !Task.isCancelled, self.loadedOfficialKey == loadKey else { return }
            self.applyOfficialTimeline(events)
        }
    }

    func stopAllVideoHaptics() {
        videoSyncTask?.cancel()
        videoSyncTask = nil
        lastTimelineTime = nil
        beatAnalyzer.reset()
        cancelTripleComboHold()
    }

    // MARK: - Refined Apple Interaction Haptics

    func updateTripleComboHold(progress: CGFloat) {
        let clamped = min(max(progress, 0), 1)
        guard clamped > 0.02 else {
            cancelTripleComboHold()
            return
        }
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        guard ensureEngineRunning() else { return }

        let normalized = Float(min(max((clamped - 0.05) / 0.95, 0), 1))
        let intensity = 0.22 + 0.70 * normalized
        let sharpness = 0.25 + 0.60 * normalized

        updateContinuousTripleHold(intensity: intensity, sharpness: sharpness)

        for (index, threshold) in Self.tripleHoldMilestones.enumerated()
        where index > tripleHoldLastMilestoneIndex && clamped >= threshold {
            tripleHoldLastMilestoneIndex = index
            let tickIntensity = min(0.92, 0.28 + 0.58 * normalized)
            let tickSharpness = min(0.88, 0.35 + 0.50 * normalized)
            playTransient(intensity: tickIntensity, sharpness: tickSharpness)
            break
        }
    }

    func playTripleComboSuccess() {
        stopTripleHoldPlayerOnly()
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        guard ensureEngineRunning(), let engine else { return }

        let lead = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.88),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.82)
            ],
            relativeTime: 0
        )
        let burst = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.92)
            ],
            relativeTime: 0.085
        )
        let tail = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.32)
            ],
            relativeTime: 0.09,
            duration: 0.095
        )
        playPattern(events: [lead, burst, tail], using: engine)
    }

    func cancelTripleComboHold() {
        stopTripleHoldPlayerOnly()
    }

    func playDoubleTapLikeHeartbeat() {
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        guard ensureEngineRunning(), let engine else { return }

        let firstBeat = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.52),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.42)
            ],
            relativeTime: 0
        )
        let secondBeat = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.68)
            ],
            relativeTime: 0.085
        )
        playPattern(events: [firstBeat, secondBeat], using: engine)
    }

    func playSpeedHoldStart() {
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        guard ensureEngineRunning(), let engine else { return }

        let engage = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.78)
            ],
            relativeTime: 0
        )
        let echo = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.34),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.88)
            ],
            relativeTime: 0.036
        )
        playPattern(events: [engage, echo], using: engine)
    }

    func playSpeedHoldEnd() {
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        playTransient(intensity: 0.42, sharpness: 0.52)
    }

    func playHighEnergyPeakTick() {
        guard interactionHapticsEnabled, hardwareSupportsHaptics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPeakTickUptime >= 0.12 else { return }
        lastPeakTickUptime = now
        playTransient(intensity: 0.48, sharpness: 0.85)
    }

    // MARK: - Official Timeline Parser (.ahap & RichTap .he v1 / v2)

    nonisolated static func parseHapticTimeline(from data: Data) -> [HapticTimelineEvent] {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var indexedEvents: [(index: Int, event: HapticTimelineEvent)] = []
        var nextIndex = 0

        if let patternList = root["PatternList"] as? [[String: Any]] {
            for entry in patternList {
                let absoluteMs = doubleValue(entry["AbsoluteTime"]) ?? 0
                if let subPattern = entry["Pattern"] as? [[String: Any]] {
                    parsePatternArray(
                        subPattern,
                        baseTimeOffsetSeconds: max(0, absoluteMs / 1000.0),
                        into: &indexedEvents,
                        nextIndex: &nextIndex
                    )
                }
            }
        }

        if let pattern = root["Pattern"] as? [[String: Any]] {
            parsePatternArray(
                pattern,
                baseTimeOffsetSeconds: 0,
                into: &indexedEvents,
                nextIndex: &nextIndex
            )
        }

        indexedEvents.sort { lhs, rhs in
            if abs(lhs.event.time - rhs.event.time) > 1e-9 {
                return lhs.event.time < rhs.event.time
            }
            return lhs.index < rhs.index
        }
        return indexedEvents.map(\.event)
    }

    nonisolated private static func parsePatternArray(
        _ items: [[String: Any]],
        baseTimeOffsetSeconds: TimeInterval,
        into out: inout [(index: Int, event: HapticTimelineEvent)],
        nextIndex: inout Int
    ) {
        for item in items {
            let eventDict = (item["Event"] as? [String: Any]) ?? item
            if let parsed = parseAHAPEvent(eventDict, baseOffset: baseTimeOffsetSeconds)
                ?? parseRichTapEvent(eventDict, baseOffset: baseTimeOffsetSeconds) {
                out.append((nextIndex, parsed))
                nextIndex += 1
            }
        }
    }

    nonisolated private static func parseAHAPEvent(
        _ dict: [String: Any],
        baseOffset: TimeInterval
    ) -> HapticTimelineEvent? {
        guard let eventType = dict["EventType"] as? String else { return nil }
        let normalizedType = eventType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let kind: HapticTimelineEvent.Kind
        switch normalizedType {
        case "haptictransient":
            kind = .transient
        case "hapticcontinuous":
            let rawDuration = doubleValue(dict["EventDuration"]) ?? 0.08
            let duration = rawDuration.isFinite ? max(0.02, rawDuration) : 0.08
            kind = .continuous(duration: duration)
        default:
            return nil
        }

        let rawTime = doubleValue(dict["Time"]) ?? 0
        guard rawTime.isFinite, rawTime >= 0 else { return nil }
        let time = baseOffset + rawTime

        var intensity: Float = 0.70
        var sharpness: Float = 0.50
        if let params = dict["EventParameters"] as? [[String: Any]] {
            for param in params {
                guard let id = param["ParameterID"] as? String,
                      let rawVal = doubleValue(param["ParameterValue"]),
                      rawVal.isFinite else {
                    continue
                }
                let value = clampFloat(Float(rawVal), min: 0, max: 1)
                switch id.lowercased() {
                case "hapticintensity":
                    intensity = value
                case "hapticsharpness":
                    sharpness = value
                default:
                    break
                }
            }
        }

        guard intensity > 0 else { return nil }
        return HapticTimelineEvent(
            time: time,
            kind: kind,
            intensity: intensity,
            sharpness: sharpness
        )
    }

    nonisolated private static func parseRichTapEvent(
        _ dict: [String: Any],
        baseOffset: TimeInterval
    ) -> HapticTimelineEvent? {
        guard let rawType = dict["Type"] as? String else { return nil }
        let normalizedType = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let kind: HapticTimelineEvent.Kind
        switch normalizedType {
        case "transient":
            kind = .transient
        case "continuous":
            let durationMs = doubleValue(dict["Duration"]) ?? 80.0
            let durationSec = durationMs.isFinite ? max(0.02, durationMs / 1000.0) : 0.08
            kind = .continuous(duration: durationSec)
        default:
            return nil
        }

        let relativeMs = doubleValue(dict["RelativeTime"]) ?? 0
        guard relativeMs.isFinite, relativeMs >= 0 else { return nil }
        let time = baseOffset + (relativeMs / 1000.0)

        var intensity: Float = 0.70
        var sharpness: Float = 0.50

        if let params = dict["Parameters"] as? [String: Any] {
            if let rawIntensity = doubleValue(params["Intensity"]), rawIntensity.isFinite {
                intensity = clampFloat(Float(rawIntensity / 100.0), min: 0, max: 1)
            } else if let curve = params["Curve"] as? [[String: Any]] {
                let curveIntensities = curve.compactMap { doubleValue($0["Intensity"]) }.filter(\.isFinite)
                if let maxVal = curveIntensities.max() {
                    let normalized = maxVal > 1.0 ? (maxVal / 100.0) : maxVal
                    intensity = clampFloat(Float(normalized), min: 0, max: 1)
                }
            }

            if let rawFrequency = doubleValue(params["Frequency"]), rawFrequency.isFinite {
                sharpness = clampFloat(Float(rawFrequency / 100.0), min: 0, max: 1)
            } else if let curve = params["Curve"] as? [[String: Any]] {
                let curveFreqs = curve.compactMap { doubleValue($0["Frequency"]) }.filter(\.isFinite)
                if !curveFreqs.isEmpty {
                    let avg = curveFreqs.reduce(0, +) / Double(curveFreqs.count)
                    sharpness = clampFloat(Float(avg / 100.0), min: 0, max: 1)
                }
            }
        }

        guard intensity > 0 else { return nil }
        return HapticTimelineEvent(
            time: time,
            kind: kind,
            intensity: intensity,
            sharpness: sharpness
        )
    }

    nonisolated private static func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let value as Double:
            return value
        case let value as Int:
            return Double(value)
        case let value as Float:
            return Double(value)
        case let value as NSNumber:
            return value.doubleValue
        case let value as String:
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    nonisolated private static func clampFloat(_ value: Float, min lower: Float, max upper: Float) -> Float {
        Swift.min(Swift.max(value, lower), upper)
    }

    // MARK: - Private Video Sync Loop

    private func refreshVideoHapticsState() {
        guard let player = trackedPlayer, shouldRunVideoHaptics(for: player) else {
            videoSyncTask?.cancel()
            videoSyncTask = nil
            lastTimelineTime = nil
            beatAnalyzer.reset()
            return
        }

        guard videoSyncTask == nil else { return }
        videoSyncTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.trackedPlayer else { break }
                guard self.shouldRunVideoHaptics(for: player) else { break }
                self.stepVideoHaptics(for: player)
                try? await Task.sleep(for: .milliseconds(35))
            }
            if let self {
                self.videoSyncTask = nil
            }
        }
    }

    private func shouldRunVideoHaptics(for player: PlayerViewModel) -> Bool {
        guard hardwareSupportsHaptics,
              isAppActive,
              player.mode != .live,
              player.isPlaying,
              !player.isBuffering,
              !player.backend.isMuted,
              !player.muteAuthority.isMuted,
              !PlayerCastingController.shared.isActiveCasting else {
            return false
        }

        if hasOfficialVibrationTrack {
            return interactionHapticsEnabled || dynamicVideoHapticsEnabled
        }
        return dynamicVideoHapticsEnabled
    }

    private func stepVideoHaptics(for player: PlayerViewModel) {
        if hasOfficialVibrationTrack, !officialEvents.isEmpty {
            stepOfficialTimeline(currentTime: player.displayTime)
            return
        }

        guard dynamicVideoHapticsEnabled else { return }
        let chunks = player.backend.snapshotUpcomingAudioForHaptics(maxSeconds: 0.16)
        guard !chunks.isEmpty else { return }
        if let pulse = beatAnalyzer.analyze(
            chunks: chunks,
            playbackTime: player.displayTime,
            windowDuration: 0.05
        ) {
            playTransient(intensity: pulse.intensity, sharpness: pulse.sharpness)
        }
    }

    private func stepOfficialTimeline(currentTime: TimeInterval) {
        guard currentTime.isFinite, currentTime >= 0 else { return }

        if let previous = lastTimelineTime {
            if currentTime < previous - 0.15 || currentTime > previous + 0.65 {
                nextOfficialEventIndex = firstEventIndex(atOrAfter: currentTime)
                lastTimelineTime = currentTime
                return
            }
        } else {
            nextOfficialEventIndex = firstEventIndex(atOrAfter: currentTime)
            lastTimelineTime = currentTime
            return
        }
        lastTimelineTime = currentTime

        let lookaheadLimit = currentTime + 0.025
        let staleFloor = currentTime - 0.12
        var dueEvents: [HapticTimelineEvent] = []

        while nextOfficialEventIndex < officialEvents.count {
            let event = officialEvents[nextOfficialEventIndex]
            if event.time > lookaheadLimit {
                break
            }
            nextOfficialEventIndex += 1
            if event.time >= staleFloor {
                dueEvents.append(event)
            }
        }

        guard !dueEvents.isEmpty else { return }
        playTimelineEvents(Array(dueEvents.prefix(3)), referenceTime: currentTime)
    }

    private func firstEventIndex(atOrAfter time: TimeInterval) -> Int {
        var low = 0
        var high = officialEvents.count
        while low < high {
            let mid = (low + high) / 2
            if officialEvents[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private func playTimelineEvents(
        _ events: [HapticTimelineEvent],
        referenceTime: TimeInterval
    ) {
        guard ensureEngineRunning(), let engine else { return }
        let chEvents: [CHHapticEvent] = events.map { event in
            let offset = max(0, event.time - referenceTime)
            let params = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: event.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: event.sharpness)
            ]
            switch event.kind {
            case .transient:
                return CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: params,
                    relativeTime: offset
                )
            case .continuous(let duration):
                return CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: params,
                    relativeTime: offset,
                    duration: max(0.02, min(duration, 4.0))
                )
            }
        }
        playPattern(events: chEvents, using: engine)
    }

    // MARK: - Private Official Track Loading

    private func applyOfficialTimeline(_ events: [HapticTimelineEvent]) {
        officialEvents = events
        hasOfficialVibrationTrack = !events.isEmpty
        nextOfficialEventIndex = 0
        lastTimelineTime = nil
        if let player = trackedPlayer, !events.isEmpty {
            nextOfficialEventIndex = firstEventIndex(atOrAfter: max(0, player.displayTime))
            lastTimelineTime = player.displayTime
        }
        refreshVideoHapticsState()
    }

    private func clearOfficialTrackState() {
        officialLoadTask?.cancel()
        officialLoadTask = nil
        loadedOfficialKey = nil
        probedVideoKey = nil
        clearTimelineEventsOnly()
    }

    private func clearTimelineEventsOnly() {
        officialEvents = []
        hasOfficialVibrationTrack = false
        nextOfficialEventIndex = 0
        lastTimelineTime = nil
    }

    nonisolated private static func fetchAndParseOfficialTimeline(
        urlString: String
    ) async -> [HapticTimelineEvent] {
        let normalized = urlString.httpsURL
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return []
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return []
            }
            guard !data.isEmpty, data.count <= maxVibrationTrackBytes else { return [] }
            return parseHapticTimeline(from: data)
        } catch {
            return []
        }
    }

    // MARK: - Private CoreHaptics Engine Management

    private func ensureEngineRunning() -> Bool {
        guard hardwareSupportsHaptics else { return false }

        if engine == nil {
            do {
                let created = try CHHapticEngine()
                created.playsHapticsOnly = true
                created.isAutoShutdownEnabled = true
                created.stoppedHandler = { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleEngineStopped()
                    }
                }
                created.resetHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleEngineReset()
                    }
                }
                engine = created
                engineRunning = false
            } catch {
                return false
            }
        }

        guard let engine else { return false }
        if !engineRunning {
            do {
                try engine.start()
                engineRunning = true
            } catch {
                engineRunning = false
                return false
            }
        }
        return true
    }

    private func handleEngineStopped() {
        engineRunning = false
        tripleHoldPlayer = nil
    }

    private func handleEngineReset() {
        engineRunning = false
        tripleHoldPlayer = nil
    }

    private func playTransient(intensity: Float, sharpness: Float) {
        guard ensureEngineRunning(), let engine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Self.clampFloat(intensity, min: 0, max: 1)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: Self.clampFloat(sharpness, min: 0, max: 1))
            ],
            relativeTime: 0
        )
        playPattern(events: [event], using: engine)
    }

    private func playPattern(events: [CHHapticEvent], using engine: CHHapticEngine) {
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engineRunning = false
        }
    }

    private func updateContinuousTripleHold(intensity: Float, sharpness: Float) {
        guard let engine else { return }

        let clampedIntensity = Self.clampFloat(intensity, min: 0, max: 1)
        let baseSharpness: Float = 0.25
        let sharpnessDelta = Self.clampFloat(sharpness - baseSharpness, min: -1, max: 1)

        if tripleHoldPlayer == nil {
            let continuous = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: baseSharpness)
                ],
                relativeTime: 0,
                duration: 2.0
            )
            let initialParams = [
                CHHapticDynamicParameter(
                    parameterID: .hapticIntensityControl,
                    value: clampedIntensity,
                    relativeTime: 0
                ),
                CHHapticDynamicParameter(
                    parameterID: .hapticSharpnessControl,
                    value: sharpnessDelta,
                    relativeTime: 0
                )
            ]
            do {
                let pattern = try CHHapticPattern(events: [continuous], parameters: initialParams)
                let player = try engine.makeAdvancedPlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                tripleHoldPlayer = player
                return
            } catch {
                engineRunning = false
                tripleHoldPlayer = nil
                return
            }
        }

        guard let player = tripleHoldPlayer else { return }
        let intensityParam = CHHapticDynamicParameter(
            parameterID: .hapticIntensityControl,
            value: clampedIntensity,
            relativeTime: 0
        )
        let sharpnessParam = CHHapticDynamicParameter(
            parameterID: .hapticSharpnessControl,
            value: sharpnessDelta,
            relativeTime: 0
        )
        do {
            try player.sendParameters([intensityParam, sharpnessParam], atTime: CHHapticTimeImmediate)
        } catch {
            stopTripleHoldPlayerOnly()
        }
    }

    private func stopTripleHoldPlayerOnly() {
        tripleHoldLastMilestoneIndex = -1
        guard let player = tripleHoldPlayer else { return }
        tripleHoldPlayer = nil
        try? player.stop(atTime: CHHapticTimeImmediate)
    }

    // MARK: - Lifecycle & Defaults Synchronization

    private func installLifecycleObservers() {
        let center = NotificationCenter.default

        observerBox.store(center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppActive = false
                self.stopAllVideoHaptics()
            }
        })

        observerBox.store(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppActive = false
                self.stopAllVideoHaptics()
            }
        })

        observerBox.store(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppActive = true
                self.refreshVideoHapticsState()
            }
        })

        observerBox.store(center.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncPreferencesFromDefaultsIfNeeded()
            }
        })
    }

    private func syncPreferencesFromDefaultsIfNeeded() {
        let storedInteraction = Self.readStoredBool(
            key: Self.interactionHapticsEnabledKey,
            defaultValue: true
        )
        let storedDynamic = Self.readStoredBool(
            key: Self.dynamicVideoHapticsEnabledKey,
            defaultValue: false
        )
        guard storedInteraction != interactionHapticsEnabled
            || storedDynamic != dynamicVideoHapticsEnabled else {
            return
        }
        isSyncingDefaults = true
        interactionHapticsEnabled = storedInteraction
        dynamicVideoHapticsEnabled = storedDynamic
        isSyncingDefaults = false
        if !interactionHapticsEnabled {
            cancelTripleComboHold()
        }
        refreshVideoHapticsState()
    }

    private static func readStoredBool(key: String, defaultValue: Bool) -> Bool {
        guard let value = UserDefaults.standard.object(forKey: key) as? Bool else {
            return defaultValue
        }
        return value
    }
}

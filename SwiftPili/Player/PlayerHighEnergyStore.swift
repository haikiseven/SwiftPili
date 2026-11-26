import CoreGraphics
import Foundation
import Observation
import SwiftUI

// MARK: - PBP High-Energy API Response

struct HighEnergyPBPResponse: Decodable, Equatable, Sendable {
    struct Events: Decodable, Equatable, Sendable {
        let defaultEvents: [Double]?

        enum CodingKeys: String, CodingKey {
            case defaultEvents = "default"
        }
    }

    let stepSec: Double?
    let tagstr: String?
    let events: Events?

    enum CodingKeys: String, CodingKey {
        case stepSec = "step_sec"
        case tagstr
        case events
    }

    var isHidden: Bool {
        tagstr?.contains("pbphide_1") == true
    }

    var validEvents: [Double]? {
        guard !isHidden,
              let stepSec, stepSec.isFinite, stepSec > 0,
              let raw = events?.defaultEvents, !raw.isEmpty else {
            return nil
        }
        return raw.contains(where: { $0.isFinite && $0 > 0 }) ? raw : nil
    }
}

// MARK: - Observable High-Energy Store

@MainActor
@Observable
final class PlayerHighEnergyStore {
    struct ContentKey: Hashable, Sendable {
        let aid: Int
        let cid: Int
    }

    enum PBPDecodeOutcome: Equatable, Sendable {
        case points([CGFloat])
        case hidden
        case unavailable
    }

    private enum EntrySource: Equatable {
        case pbp
        case pbpHidden
        case danmakuFallback
    }

    private struct CacheEntry: Equatable {
        var points: [CGFloat]
        var source: EntrySource
        var segmentBuckets: [Int: [Int]]
        var bucketDuration: TimeInterval
        var bucketTargetCount: Int
        var scannedOfflineDirectory: URL?
    }

    typealias PBPFetcher = @Sendable (Int) async throws -> Data

    static let shared = PlayerHighEnergyStore()
    nonisolated static let maxCachedEntries = 32
    nonisolated static let minSampleCount = 64
    nonisolated static let defaultSampleCount = 80
    nonisolated static let maxSampleCount = 96

    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var cache: [ContentKey: CacheEntry] = [:]
    @ObservationIgnored private var lruOrder: [ContentKey] = []
    @ObservationIgnored private var inFlightTasks: [ContentKey: Task<Void, Never>] = [:]
    @ObservationIgnored private let pbpFetcher: PBPFetcher

    init(pbpFetcher: PBPFetcher? = nil) {
        self.pbpFetcher = pbpFetcher ?? { cid in
            try await BiliAPIClient.shared.requestRaw(
                BiliEndpoint(
                    path: "/pbp/data",
                    params: ["cid": String(cid)],
                    signType: .none,
                    baseURL: "https://bvc.bilivideo.com"
                )
            )
        }
    }

    var cachedCount: Int {
        cache.count
    }

    func points(aid: Int, cid: Int) -> [CGFloat] {
        _ = revision
        guard cid > 0 else { return [] }
        return cache[ContentKey(aid: aid, cid: cid)]?.points ?? []
    }

    func isHidden(aid: Int, cid: Int) -> Bool {
        guard cid > 0 else { return false }
        return cache[ContentKey(aid: aid, cid: cid)]?.source == .pbpHidden
    }

    func canAcceptDanmakuFallback(aid: Int, cid: Int) -> Bool {
        guard cid > 0 else { return false }
        guard let source = cache[ContentKey(aid: aid, cid: cid)]?.source else {
            return true
        }
        return source == .danmakuFallback
    }

    func accumulatedSegmentIndices(aid: Int, cid: Int) -> Set<Int> {
        guard cid > 0, let entry = cache[ContentKey(aid: aid, cid: cid)] else { return [] }
        return Set(entry.segmentBuckets.keys)
    }

    func record(_ points: [CGFloat], aid: Int, cid: Int, isFromPBP: Bool = true) {
        guard cid > 0 else { return }
        let key = ContentKey(aid: aid, cid: cid)
        let entry = CacheEntry(
            points: points,
            source: isFromPBP ? .pbp : .danmakuFallback,
            segmentBuckets: [:],
            bucketDuration: 0,
            bucketTargetCount: Self.defaultSampleCount,
            scannedOfflineDirectory: nil
        )
        storeEntry(entry, for: key)
    }

    func ingestDanmakuSegments(
        _ segments: [Int: DanmakuTimeIndex],
        aid: Int,
        cid: Int,
        duration: TimeInterval,
        targetCount: Int = defaultSampleCount
    ) {
        guard cid > 0, duration.isFinite, duration > 0, !segments.isEmpty else { return }
        let key = ContentKey(aid: aid, cid: cid)
        if let existing = cache[key], existing.source == .pbp || existing.source == .pbpHidden {
            touchLRU(key)
            return
        }

        let count = Self.clampedSampleCount(targetCount)
        var entry = cache[key] ?? CacheEntry(
            points: [],
            source: .danmakuFallback,
            segmentBuckets: [:],
            bucketDuration: duration,
            bucketTargetCount: count,
            scannedOfflineDirectory: nil
        )
        if abs(entry.bucketDuration - duration) > 1.0 || entry.bucketTargetCount != count {
            entry.segmentBuckets.removeAll()
            entry.bucketDuration = duration
            entry.bucketTargetCount = count
        }

        var didChange = false
        for (segmentIndex, index) in segments {
            if let existingBuckets = entry.segmentBuckets[segmentIndex] {
                let alreadyPopulated = existingBuckets.contains(where: { $0 > 0 })
                if alreadyPopulated || index.isEmpty {
                    continue
                }
            }
            var counts = [Int](repeating: 0, count: count)
            Self.accumulateCounts(elements: index.elements, into: &counts, duration: duration)
            entry.segmentBuckets[segmentIndex] = counts
            didChange = true
        }

        guard didChange || (entry.points.isEmpty && !entry.segmentBuckets.isEmpty) else {
            touchLRU(key)
            return
        }

        var combined = [Double](repeating: 0, count: count)
        for segmentCounts in entry.segmentBuckets.values where segmentCounts.count == count {
            for bucketIndex in 0 ..< count {
                combined[bucketIndex] += Double(segmentCounts[bucketIndex])
            }
        }
        let normalized = Self.normalizeSamples(combined, targetCount: count)
        if !normalized.isEmpty {
            entry.points = normalized
        }
        storeEntry(entry, for: key)
    }

    func syncDanmakuFallback(
        aid: Int,
        cid: Int,
        danmakuStore: DanmakuSegmentStore?,
        duration: TimeInterval
    ) {
        guard cid > 0, duration.isFinite, duration > 0,
              let danmakuStore,
              danmakuStore.oid == cid,
              !danmakuStore.segments.isEmpty else { return }
        let key = ContentKey(aid: aid, cid: cid)
        guard cache[key]?.source == .danmakuFallback else { return }
        ingestDanmakuSegments(danmakuStore.segments, aid: aid, cid: cid, duration: duration)
    }

    func loadIfNeeded(
        aid: Int,
        cid: Int,
        danmakuStore: DanmakuSegmentStore? = nil,
        duration: TimeInterval = 0,
        isOffline: Bool = false
    ) {
        guard cid > 0 else { return }
        let key = ContentKey(aid: aid, cid: cid)

        if let existing = cache[key] {
            touchLRU(key)
            switch existing.source {
            case .pbp, .pbpHidden:
                return
            case .danmakuFallback:
                if let danmakuStore, danmakuStore.oid == cid, duration.isFinite, duration > 0 {
                    ingestDanmakuSegments(danmakuStore.segments, aid: aid, cid: cid, duration: duration)
                }
                if isOffline,
                   duration.isFinite, duration > 0,
                   let offlineDir = DanmakuSegmentStore.offlineDirectory(forOID: cid),
                   existing.scannedOfflineDirectory?.standardizedFileURL != offlineDir.standardizedFileURL {
                    scanOfflineDanmakuDirectoryIfNeeded(
                        key: key,
                        directory: offlineDir,
                        duration: duration
                    )
                }
                return
            }
        }

        if isOffline {
            let entry = CacheEntry(
                points: [],
                source: .danmakuFallback,
                segmentBuckets: [:],
                bucketDuration: duration.isFinite && duration > 0 ? duration : 0,
                bucketTargetCount: Self.defaultSampleCount,
                scannedOfflineDirectory: nil
            )
            storeEntry(entry, for: key)
            if let danmakuStore, danmakuStore.oid == cid, duration.isFinite, duration > 0 {
                ingestDanmakuSegments(danmakuStore.segments, aid: aid, cid: cid, duration: duration)
            }
            if duration.isFinite, duration > 0,
               let offlineDir = DanmakuSegmentStore.offlineDirectory(forOID: cid) {
                scanOfflineDanmakuDirectoryIfNeeded(
                    key: key,
                    directory: offlineDir,
                    duration: duration
                )
            }
            return
        }

        guard inFlightTasks[key] == nil else { return }

        let fetcher = pbpFetcher
        inFlightTasks[key] = Task { [weak self, weak danmakuStore] in
            let outcome: PBPDecodeOutcome
            do {
                let data = try await fetcher(cid)
                outcome = Self.classifyPBPData(data)
            } catch {
                // Transient network error: do not write an empty cache entry so future attempts can retry.
                self?.inFlightTasks.removeValue(forKey: key)
                return
            }

            guard let self else { return }
            self.inFlightTasks.removeValue(forKey: key)
            guard !Task.isCancelled else { return }

            switch outcome {
            case .points(let pbpPoints):
                self.storeEntry(
                    CacheEntry(
                        points: pbpPoints,
                        source: .pbp,
                        segmentBuckets: [:],
                        bucketDuration: 0,
                        bucketTargetCount: Self.defaultSampleCount,
                        scannedOfflineDirectory: nil
                    ),
                    for: key
                )
            case .hidden:
                self.storeEntry(
                    CacheEntry(
                        points: [],
                        source: .pbpHidden,
                        segmentBuckets: [:],
                        bucketDuration: 0,
                        bucketTargetCount: Self.defaultSampleCount,
                        scannedOfflineDirectory: nil
                    ),
                    for: key
                )
            case .unavailable:
                self.storeEntry(
                    CacheEntry(
                        points: [],
                        source: .danmakuFallback,
                        segmentBuckets: [:],
                        bucketDuration: duration.isFinite && duration > 0 ? duration : 0,
                        bucketTargetCount: Self.defaultSampleCount,
                        scannedOfflineDirectory: nil
                    ),
                    for: key
                )
                if let danmakuStore,
                   danmakuStore.oid == cid,
                   duration.isFinite, duration > 0 {
                    self.ingestDanmakuSegments(
                        danmakuStore.segments,
                        aid: aid,
                        cid: cid,
                        duration: duration
                    )
                }
            }
        }
    }

    private func scanOfflineDanmakuDirectoryIfNeeded(
        key: ContentKey,
        directory: URL,
        duration: TimeInterval
    ) {
        guard inFlightTasks[key] == nil, duration.isFinite, duration > 0 else { return }
        let maxSegments = min(60, max(1, Int(ceil(duration / DanmakuSegmentWindow.segmentSeconds)) + 1))
        inFlightTasks[key] = Task { [weak self] in
            let decodedSegments = await Task.detached(priority: .utility) { () -> [Int: DanmakuTimeIndex] in
                var result: [Int: DanmakuTimeIndex] = [:]
                for segmentIndex in 1 ... maxSegments {
                    if Task.isCancelled { break }
                    guard let fileURL = DanmakuSegmentStore.resolveOfflineSegmentFileURL(
                        in: directory,
                        segmentIndex: segmentIndex
                    ),
                          let data = try? Data(contentsOf: fileURL),
                          !data.isEmpty,
                          let elems = try? DanmakuWireDecoder.decode(data, segmentIndex: segmentIndex) else {
                        continue
                    }
                    result[segmentIndex] = DanmakuTimeIndex(elems)
                }
                return result
            }.value

            guard let self else { return }
            self.inFlightTasks.removeValue(forKey: key)
            guard !Task.isCancelled else { return }
            if var entry = self.cache[key], entry.source == .danmakuFallback {
                entry.scannedOfflineDirectory = directory
                self.cache[key] = entry
            }
            if !decodedSegments.isEmpty {
                self.ingestDanmakuSegments(
                    decodedSegments,
                    aid: key.aid,
                    cid: key.cid,
                    duration: duration
                )
            }
        }
    }

    func clear() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        guard !cache.isEmpty else { return }
        cache.removeAll()
        lruOrder.removeAll()
        revision &+= 1
    }

    // MARK: - LRU Maintenance

    private func touchLRU(_ key: ContentKey) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func storeEntry(_ entry: CacheEntry, for key: ContentKey) {
        let changed = cache[key] != entry
        cache[key] = entry
        touchLRU(key)
        while lruOrder.count > Self.maxCachedEntries {
            let evicted = lruOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
        if changed {
            revision &+= 1
        }
    }

    // MARK: - Pure Parsing & Normalization

    nonisolated static func decodePBPResponse(from data: Data) -> HighEnergyPBPResponse? {
        try? JSONDecoder().decode(HighEnergyPBPResponse.self, from: data)
    }

    nonisolated static func classifyPBPData(
        _ data: Data,
        targetCount: Int = defaultSampleCount
    ) -> PBPDecodeOutcome {
        guard let response = decodePBPResponse(from: data) else {
            return .unavailable
        }
        if response.isHidden {
            return .hidden
        }
        guard let raw = response.validEvents else {
            return .unavailable
        }
        let normalized = normalizeSamples(raw, targetCount: targetCount)
        return normalized.isEmpty ? .unavailable : .points(normalized)
    }

    nonisolated static func parsePBPPoints(
        from data: Data,
        targetCount: Int = defaultSampleCount
    ) -> [CGFloat] {
        guard case .points(let normalized) = classifyPBPData(data, targetCount: targetCount) else {
            return []
        }
        return normalized
    }

    nonisolated static func samplesFromDanmaku(
        elements: [DanmakuElem],
        duration: TimeInterval,
        targetCount: Int = defaultSampleCount
    ) -> [CGFloat] {
        guard duration.isFinite, duration > 0, !elements.isEmpty else { return [] }
        let count = clampedSampleCount(targetCount)
        var buckets = [Double](repeating: 0, count: count)
        accumulate(elements: elements, into: &buckets, duration: duration)
        return normalizeSamples(buckets, targetCount: count)
    }

    nonisolated static func samplesFromDanmaku(
        indices: [DanmakuTimeIndex],
        duration: TimeInterval,
        targetCount: Int = defaultSampleCount
    ) -> [CGFloat] {
        guard duration.isFinite, duration > 0, !indices.isEmpty else { return [] }
        let count = clampedSampleCount(targetCount)
        var buckets = [Double](repeating: 0, count: count)
        for index in indices where !index.isEmpty {
            accumulate(elements: index.elements, into: &buckets, duration: duration)
        }
        return normalizeSamples(buckets, targetCount: count)
    }

    nonisolated static func normalizeSamples(
        _ raw: [Double],
        targetCount: Int = defaultSampleCount
    ) -> [CGFloat] {
        guard !raw.isEmpty else { return [] }
        let cleaned = raw.map { ($0.isFinite && $0 > 0) ? $0 : 0.0 }
        guard cleaned.contains(where: { $0 > 0 }) else { return [] }

        let count = clampedSampleCount(targetCount)
        let resampled = resample(cleaned, to: count)
        let smoothed = smoothThreeTap(resampled)

        guard let peak = smoothed.max(), peak.isFinite, peak > 0 else { return [] }
        return smoothed.map { CGFloat(min(max($0 / peak, 0), 1)) }
    }

    private nonisolated static func clampedSampleCount(_ requested: Int) -> Int {
        min(max(requested, minSampleCount), maxSampleCount)
    }

    private nonisolated static func accumulate(
        elements: [DanmakuElem],
        into buckets: inout [Double],
        duration: TimeInterval
    ) {
        let count = buckets.count
        for elem in elements {
            guard elem.progress.isFinite, elem.progress >= 0, elem.progress <= duration else {
                continue
            }
            let fraction = min(max(elem.progress / duration, 0), 1)
            let bucket = min(Int(fraction * Double(count)), count - 1)
            buckets[bucket] += 1
        }
    }

    private nonisolated static func accumulateCounts(
        elements: [DanmakuElem],
        into buckets: inout [Int],
        duration: TimeInterval
    ) {
        let count = buckets.count
        for elem in elements {
            guard elem.progress.isFinite, elem.progress >= 0, elem.progress <= duration else {
                continue
            }
            let fraction = min(max(elem.progress / duration, 0), 1)
            let bucket = min(Int(fraction * Double(count)), count - 1)
            buckets[bucket] += 1
        }
    }

    private nonisolated static func resample(_ input: [Double], to count: Int) -> [Double] {
        guard input.count != count else { return input }
        if input.count == 1 {
            return [Double](repeating: input[0], count: count)
        }

        var output = [Double](repeating: 0, count: count)
        if input.count > count {
            let ratio = Double(input.count) / Double(count)
            for outIdx in 0 ..< count {
                let start = Double(outIdx) * ratio
                let end = Double(outIdx + 1) * ratio
                let firstIdx = Int(floor(start))
                let lastIdx = min(Int(ceil(end)) - 1, input.count - 1)
                var weightedSum = 0.0
                var weightTotal = 0.0
                if firstIdx <= lastIdx {
                    for srcIdx in firstIdx ... lastIdx {
                        let overlapStart = max(start, Double(srcIdx))
                        let overlapEnd = min(end, Double(srcIdx + 1))
                        let weight = max(0, overlapEnd - overlapStart)
                        weightedSum += input[srcIdx] * weight
                        weightTotal += weight
                    }
                }
                output[outIdx] = weightTotal > 0 ? (weightedSum / weightTotal) : 0
            }
        } else {
            let scale = Double(input.count - 1) / Double(max(count - 1, 1))
            for outIdx in 0 ..< count {
                let pos = Double(outIdx) * scale
                let lower = Int(floor(pos))
                let upper = min(lower + 1, input.count - 1)
                let t = pos - Double(lower)
                output[outIdx] = input[lower] * (1 - t) + input[upper] * t
            }
        }
        return output
    }

    private nonisolated static func smoothThreeTap(_ values: [Double]) -> [Double] {
        let count = values.count
        guard count >= 3 else { return values }
        var smoothed = [Double](repeating: 0, count: count)
        for index in 0 ..< count {
            let prev = values[max(0, index - 1)]
            let curr = values[index]
            let next = values[min(count - 1, index + 1)]
            smoothed[index] = 0.25 * prev + 0.5 * curr + 0.25 * next
        }
        return smoothed
    }
}

// MARK: - Smooth High-Energy Curve Shape & Overlay

struct HighEnergyCurveShape: Shape {
    let points: [CGFloat]

    func path(in rect: CGRect) -> Path {
        guard points.count >= 2, rect.width > 0, rect.height > 0 else {
            return Path()
        }

        let stepX = rect.width / CGFloat(points.count - 1)
        var coords: [CGPoint] = []
        coords.reserveCapacity(points.count)
        for index in 0 ..< points.count {
            let raw = points[index]
            let clamped = raw.isFinite ? min(max(raw, 0), 1) : 0
            let x = rect.minX + CGFloat(index) * stepX
            let y = rect.maxY - clamped * rect.height
            coords.append(CGPoint(x: x, y: y))
        }

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: coords[0])

        if coords.count == 2 {
            path.addLine(to: coords[1])
        } else {
            let firstMid = Self.midpoint(coords[0], coords[1])
            path.addLine(to: firstMid)
            for index in 1 ..< (coords.count - 1) {
                let mid = Self.midpoint(coords[index], coords[index + 1])
                path.addQuadCurve(to: mid, control: coords[index])
            }
            path.addLine(to: coords[coords.count - 1])
        }

        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
    }
}

struct HighEnergyCurveStrokeShape: Shape {
    let points: [CGFloat]

    func path(in rect: CGRect) -> Path {
        guard points.count >= 2, rect.width > 0, rect.height > 0 else {
            return Path()
        }
        let stepX = rect.width / CGFloat(points.count - 1)
        var coords: [CGPoint] = []
        coords.reserveCapacity(points.count)
        for index in 0 ..< points.count {
            let raw = points[index]
            let clamped = raw.isFinite ? min(max(raw, 0), 1) : 0
            let x = rect.minX + CGFloat(index) * stepX
            let y = rect.maxY - clamped * rect.height
            coords.append(CGPoint(x: x, y: y))
        }

        var path = Path()
        path.move(to: coords[0])
        if coords.count == 2 {
            path.addLine(to: coords[1])
        } else {
            let firstMid = CGPoint(
                x: (coords[0].x + coords[1].x) * 0.5,
                y: (coords[0].y + coords[1].y) * 0.5
            )
            path.addLine(to: firstMid)
            for index in 1 ..< (coords.count - 1) {
                let mid = CGPoint(
                    x: (coords[index].x + coords[index + 1].x) * 0.5,
                    y: (coords[index].y + coords[index + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: coords[index])
            }
            path.addLine(to: coords[coords.count - 1])
        }
        return path
    }
}

struct HighEnergyCurveOverlay: View {
    struct PeakMarker: Equatable, Sendable {
        let index: Int
        let fraction: CGFloat
        let value: CGFloat
    }

    let points: [CGFloat]
    let playedWidth: CGFloat
    let totalWidth: CGFloat
    var height: CGFloat = 17
    var showsTopContrastStroke: Bool = false
    var showsPeakMarker: Bool = true

    static func peakMarker(
        in points: [CGFloat],
        threshold: CGFloat = 0.8
    ) -> PeakMarker? {
        guard points.count >= 2 else { return nil }
        var bestIndex: Int?
        var bestValue: CGFloat = -1
        for (index, raw) in points.enumerated() {
            guard raw.isFinite else { continue }
            let clamped = min(max(raw, 0), 1)
            if clamped > bestValue {
                bestValue = clamped
                bestIndex = index
            }
        }
        guard let index = bestIndex, bestValue >= threshold else { return nil }
        let fraction = CGFloat(index) / CGFloat(points.count - 1)
        return PeakMarker(index: index, fraction: fraction, value: bestValue)
    }

    var body: some View {
        let clampedPlayed = min(max(playedWidth.isFinite ? playedWidth : 0, 0), max(totalWidth, 0))
        let unplayedWidth = max(0, totalWidth - clampedPlayed)
        ZStack(alignment: .leading) {
            unplayedLayer(width: unplayedWidth)
            playedLayer(width: clampedPlayed)
            if showsTopContrastStroke {
                topContrastStrokeLayer
            }
            if showsPeakMarker, let peak = Self.peakMarker(in: points), totalWidth > 1 {
                peakMarkerLayer(peak: peak, playedWidth: clampedPlayed)
            }
        }
        .frame(width: totalWidth, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func unplayedLayer(width: CGFloat) -> some View {
        HighEnergyCurveShape(points: points)
            .fill(Color.white.opacity(0.28))
            .mask(alignment: .trailing) {
                Rectangle().frame(width: width)
            }
    }

    private func playedLayer(width: CGFloat) -> some View {
        HighEnergyCurveShape(points: points)
            .fill(Color.biliAccent.opacity(0.62))
            .mask(alignment: .leading) {
                Rectangle().frame(width: width)
            }
    }

    private var topContrastStrokeLayer: some View {
        ZStack {
            HighEnergyCurveStrokeShape(points: points)
                .stroke(Color.black.opacity(0.42), lineWidth: 1.8)
            HighEnergyCurveStrokeShape(points: points)
                .stroke(Color.white.opacity(0.68), lineWidth: 0.8)
        }
    }

    private func peakMarkerLayer(peak: PeakMarker, playedWidth: CGFloat) -> some View {
        let peakX = min(max(peak.fraction * totalWidth, 3), max(3, totalWidth - 3))
        let peakTopY = max(2, height - peak.value * height)
        let stemHeight = max(2, height - peakTopY)
        let isReached = peakX <= playedWidth
        let tint = isReached ? Color.biliAccent : Color.white
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(tint.opacity(isReached ? 0.92 : 0.72))
                .frame(width: 1.5, height: stemHeight)
                .offset(x: peakX - 0.75, y: peakTopY)

            Circle()
                .fill(Color.biliAccent)
                .overlay {
                    Circle().strokeBorder(Color.white, lineWidth: 1)
                }
                .frame(width: 5, height: 5)
                .shadow(color: .black.opacity(0.55), radius: 1.5)
                .offset(x: peakX - 2.5, y: peakTopY - 2.5)
        }
        .frame(width: totalWidth, height: height, alignment: .topLeading)
    }
}

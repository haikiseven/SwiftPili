import Foundation
import Observation

@MainActor
@Observable
final class DownloadActivityState {
    private struct TrackedBatchItem {
        let id: String
        var title: String
        var qualityLabel: String
        var bytesTransferred: Int64
        var expectedBytes: Int64?
        var fraction: Double?
        var isCompleted: Bool
    }

    @ObservationIgnored
    var onStateChange: (@MainActor (DownloadActivityState) -> Void)?

    @ObservationIgnored
    private var trackedItems: [String: TrackedBatchItem] = [:]
    @ObservationIgnored
    private var lastCompletedItem: (title: String, qualityLabel: String)?
    @ObservationIgnored
    private var highWaterMarkProgress: Double = 0
    @ObservationIgnored
    private var suppressObserver = false

    var active: [DownloadManager.ActiveDownload] = [] {
        didSet {
            guard !suppressObserver else { return }
            let previousHadInFlight = oldValue.contains { !$0.phase.isResumable }
            reconcileBatch(
                previousActiveWasEmpty: oldValue.isEmpty,
                previousHadInFlight: previousHadInFlight,
                allowCompletionTransition: false
            )
        }
    }

    private(set) var hasInFlightDownloads = false
    private(set) var hasRunningDownloads = false
    private(set) var batchTotalCount = 0
    private(set) var completedCount = 0
    private(set) var activeCount = 0
    private(set) var overallProgress: Double = 0
    private(set) var totalSpeedBytesPerSecond: Double?
    private(set) var batchBytesTransferred: Int64 = 0
    private(set) var batchExpectedBytes: Int64?
    private(set) var leadTitle = ""
    private(set) var leadQualityLabel = ""
    private(set) var batchStatus: DownloadActivityStatus?

    var contentState: DownloadActivityContentState? {
        guard let status = batchStatus, batchTotalCount > 0 else { return nil }
        return DownloadActivityContentState(
            batchTotalCount: batchTotalCount,
            completedCount: completedCount,
            activeCount: activeCount,
            overallProgress: overallProgress,
            speedBytesPerSecond: totalSpeedBytesPerSecond,
            bytesTransferred: batchBytesTransferred,
            expectedBytes: batchExpectedBytes,
            currentTitle: leadTitle,
            currentQualityLabel: leadQualityLabel,
            status: status
        )
    }

    func markCompleted(id: String, finalBytes: Int64? = nil) {
        let existingActive = active.first { $0.id == id }
        var tracked = trackedItems[id] ?? TrackedBatchItem(
            id: id,
            title: existingActive?.title ?? "",
            qualityLabel: existingActive?.qualityLabel ?? "",
            bytesTransferred: existingActive?.bytesTransferred ?? 0,
            expectedBytes: existingActive?.expectedBytes,
            fraction: 1.0,
            isCompleted: true
        )
        let resolvedBytes = max(
            finalBytes ?? 0,
            max(tracked.bytesTransferred, existingActive?.bytesTransferred ?? 0)
        )
        let resolvedExpected = max(
            resolvedBytes,
            max(tracked.expectedBytes ?? 0, existingActive?.expectedBytes ?? 0)
        )
        tracked.bytesTransferred = resolvedBytes
        tracked.expectedBytes = resolvedExpected > 0 ? resolvedExpected : nil
        tracked.fraction = 1.0
        tracked.isCompleted = true
        trackedItems[id] = tracked
        lastCompletedItem = (tracked.title, tracked.qualityLabel)

        let wasEmpty = active.isEmpty
        let previousHadInFlight = active.contains { !$0.phase.isResumable }
        if active.contains(where: { $0.id == id }) {
            suppressObserver = true
            active.removeAll { $0.id == id }
            suppressObserver = false
        }
        reconcileBatch(
            previousActiveWasEmpty: wasEmpty,
            previousHadInFlight: previousHadInFlight,
            allowCompletionTransition: true
        )
    }

    func markCancelled(id: String) {
        trackedItems.removeValue(forKey: id)
        let wasEmpty = active.isEmpty
        let previousHadInFlight = active.contains { !$0.phase.isResumable }
        if active.contains(where: { $0.id == id }) {
            suppressObserver = true
            active.removeAll { $0.id == id }
            suppressObserver = false
        }
        reconcileBatch(
            previousActiveWasEmpty: wasEmpty,
            previousHadInFlight: previousHadInFlight,
            allowCompletionTransition: false
        )
    }

    func resetBatch() {
        trackedItems.removeAll()
        lastCompletedItem = nil
        highWaterMarkProgress = 0
        recomputeDerivedMetrics(didAddNewItem: false)
    }

    private func reconcileBatch(
        previousActiveWasEmpty: Bool,
        previousHadInFlight: Bool,
        allowCompletionTransition: Bool
    ) {
        let nowHasInFlight = active.contains { !$0.phase.isResumable }
        let startingFreshAfterCompletedBatch = previousActiveWasEmpty
            && !active.isEmpty
            && !trackedItems.isEmpty
            && trackedItems.values.allSatisfy(\.isCompleted)
        let startingFreshBurstWithArchivedCompleted = !previousHadInFlight
            && nowHasInFlight
            && trackedItems.values.contains(where: \.isCompleted)

        if startingFreshAfterCompletedBatch {
            trackedItems.removeAll()
            lastCompletedItem = nil
            highWaterMarkProgress = 0
        } else if startingFreshBurstWithArchivedCompleted {
            trackedItems = trackedItems.filter { !$0.value.isCompleted }
            lastCompletedItem = nil
            highWaterMarkProgress = 0
        }

        var activeIDs: Set<String> = []
        var didAddNewItem = false

        for item in active {
            activeIDs.insert(item.id)
            if var existing = trackedItems[item.id] {
                existing.title = item.title
                existing.qualityLabel = item.qualityLabel
                existing.bytesTransferred = max(existing.bytesTransferred, item.bytesTransferred)
                if let expected = item.expectedBytes, expected > 0 {
                    existing.expectedBytes = expected
                }
                existing.fraction = item.fraction
                existing.isCompleted = false
                trackedItems[item.id] = existing
            } else {
                didAddNewItem = true
                trackedItems[item.id] = TrackedBatchItem(
                    id: item.id,
                    title: item.title,
                    qualityLabel: item.qualityLabel,
                    bytesTransferred: item.bytesTransferred,
                    expectedBytes: item.expectedBytes,
                    fraction: item.fraction,
                    isCompleted: false
                )
            }
        }

        for (id, tracked) in trackedItems where !tracked.isCompleted && !activeIDs.contains(id) {
            trackedItems.removeValue(forKey: id)
        }

        if active.isEmpty {
            if !allowCompletionTransition || trackedItems.isEmpty {
                trackedItems.removeAll()
                lastCompletedItem = nil
                highWaterMarkProgress = 0
            }
        }

        recomputeDerivedMetrics(didAddNewItem: didAddNewItem)
    }

    private func recomputeDerivedMetrics(didAddNewItem: Bool) {
        let hasInFlight = active.contains { !$0.phase.isResumable }
        if hasInFlightDownloads != hasInFlight {
            hasInFlightDownloads = hasInFlight
        }
        let hasRunning = active.contains { $0.phase.isActivelyRunning }
        if hasRunningDownloads != hasRunning {
            hasRunningDownloads = hasRunning
        }

        let totalCount = trackedItems.count
        let doneCount = trackedItems.values.reduce(into: 0) { count, item in
            if item.isCompleted { count += 1 }
        }
        let currentActiveCount = active.count

        batchTotalCount = totalCount
        completedCount = doneCount
        activeCount = currentActiveCount

        guard totalCount > 0 else {
            overallProgress = 0
            totalSpeedBytesPerSecond = nil
            batchBytesTransferred = 0
            batchExpectedBytes = nil
            leadTitle = ""
            leadQualityLabel = ""
            batchStatus = nil
            highWaterMarkProgress = 0
            onStateChange?(self)
            return
        }

        let allItems = Array(trackedItems.values)
        let knownExpectedValues = allItems.compactMap { item -> Int64? in
            guard let expected = item.expectedBytes, expected > 0 else { return nil }
            return expected
        }
        let meanKnownExpected: Double = knownExpectedValues.isEmpty
            ? 0
            : Double(knownExpectedValues.reduce(0, +)) / Double(knownExpectedValues.count)

        var weightedDone: Double = 0
        var weightedTotal: Double = 0
        var sumBytesTransferred: Int64 = 0
        var sumExpectedBytes: Int64 = 0
        var allHaveKnownExpected = true

        for item in allItems {
            let itemFraction = resolvedFraction(for: item)
            let weight: Double
            if let expected = item.expectedBytes, expected > 0 {
                weight = Double(expected)
                sumExpectedBytes += expected
            } else {
                allHaveKnownExpected = false
                weight = meanKnownExpected > 0 ? meanKnownExpected : 1.0
            }
            weightedDone += weight * itemFraction
            weightedTotal += weight
            if item.isCompleted, let expected = item.expectedBytes, expected > 0 {
                sumBytesTransferred += max(item.bytesTransferred, expected)
            } else {
                sumBytesTransferred += item.bytesTransferred
            }
        }

        let rawProgress: Double
        if active.isEmpty, doneCount == totalCount {
            rawProgress = 1.0
        } else if weightedTotal > 0 {
            rawProgress = min(max(weightedDone / weightedTotal, 0), 1)
        } else {
            rawProgress = 0
        }

        if didAddNewItem && doneCount < totalCount {
            highWaterMarkProgress = rawProgress
        } else {
            highWaterMarkProgress = max(highWaterMarkProgress, rawProgress)
        }

        overallProgress = active.isEmpty && doneCount == totalCount ? 1.0 : highWaterMarkProgress
        batchBytesTransferred = sumBytesTransferred
        batchExpectedBytes = allHaveKnownExpected && sumExpectedBytes > 0 ? sumExpectedBytes : nil

        let aggregateSpeed = active.reduce(into: 0.0) { total, item in
            guard item.phase.isActivelyRunning,
                  let speed = item.speedBytesPerSecond,
                  speed.isFinite,
                  speed > 0 else { return }
            total += speed
        }
        totalSpeedBytesPerSecond = aggregateSpeed > 0 ? aggregateSpeed : nil

        let lead = active.first(where: { $0.phase.isActivelyRunning })
            ?? active.first(where: { $0.phase == .queued })
            ?? active.first(where: {
                if case .failed = $0.phase { return true }
                return false
            })
            ?? active.first
        if let lead {
            leadTitle = lead.title
            leadQualityLabel = lead.qualityLabel
        } else if let lastCompletedItem {
            leadTitle = lastCompletedItem.title
            leadQualityLabel = lastCompletedItem.qualityLabel
        } else {
            leadTitle = ""
            leadQualityLabel = ""
        }

        batchStatus = resolvedBatchStatus(doneCount: doneCount)
        onStateChange?(self)
    }

    private func resolvedFraction(for item: TrackedBatchItem) -> Double {
        if item.isCompleted { return 1.0 }
        if let fraction = item.fraction, fraction.isFinite {
            return min(max(fraction, 0), 1)
        }
        if let expected = item.expectedBytes, expected > 0 {
            return min(max(Double(item.bytesTransferred) / Double(expected), 0), 1)
        }
        return 0
    }

    private func resolvedBatchStatus(doneCount: Int) -> DownloadActivityStatus? {
        if active.contains(where: { !$0.phase.isResumable }) {
            return .downloading
        }
        if active.isEmpty {
            return doneCount > 0 ? .completed : nil
        }
        if active.contains(where: {
            if case .failed = $0.phase { return true }
            return false
        }) {
            return .failed
        }
        if active.contains(where: { $0.phase == .paused }) {
            return .paused
        }
        return nil
    }
}

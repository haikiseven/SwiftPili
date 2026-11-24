import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

enum DownloadActivityStatus: String, Codable, Hashable, Sendable {
    case downloading
    case paused
    case completed
    case failed
}

struct DownloadActivityContentState: Codable, Hashable, Sendable {
    static let maxTitleLength = 80
    static let maxQualityLabelLength = 24

    let batchTotalCount: Int
    let completedCount: Int
    let activeCount: Int
    let overallProgress: Double
    let speedBytesPerSecond: Double?
    let bytesTransferred: Int64
    let expectedBytes: Int64?
    let currentTitle: String
    let currentQualityLabel: String
    let status: DownloadActivityStatus

    init(
        batchTotalCount: Int,
        completedCount: Int,
        activeCount: Int,
        overallProgress: Double,
        speedBytesPerSecond: Double?,
        bytesTransferred: Int64,
        expectedBytes: Int64?,
        currentTitle: String,
        currentQualityLabel: String,
        status: DownloadActivityStatus
    ) {
        self.batchTotalCount = max(0, batchTotalCount)
        self.completedCount = max(0, completedCount)
        self.activeCount = max(0, activeCount)
        self.overallProgress = overallProgress.isFinite ? min(max(overallProgress, 0), 1) : 0
        if let speedBytesPerSecond, speedBytesPerSecond.isFinite, speedBytesPerSecond > 0 {
            self.speedBytesPerSecond = speedBytesPerSecond
        } else {
            self.speedBytesPerSecond = nil
        }
        self.bytesTransferred = max(0, bytesTransferred)
        if let expectedBytes, expectedBytes > 0 {
            self.expectedBytes = expectedBytes
        } else {
            self.expectedBytes = nil
        }
        self.currentTitle = Self.truncated(currentTitle, limit: Self.maxTitleLength)
        self.currentQualityLabel = Self.truncated(currentQualityLabel, limit: Self.maxQualityLabelLength)
        self.status = status
    }

    var clampedProgress: Double {
        overallProgress.isFinite ? min(max(overallProgress, 0), 1) : 0
    }

    var percentValue: Int {
        Int((clampedProgress * 100).rounded())
    }

    var batchCountLabel: String {
        let total = max(batchTotalCount, 1)
        let done = min(completedCount, total)
        return "\(done)/\(total)"
    }

    var formattedSpeed: String? {
        guard status == .downloading, let speed = speedBytesPerSecond, speed >= 1 else {
            return nil
        }
        return "\(Self.formatByteCount(Int64(speed.rounded())))/s"
    }

    var formattedBytesSummary: String {
        let transferredText = Self.formatByteCount(bytesTransferred)
        if let expectedBytes, expectedBytes > 0 {
            return "\(transferredText) / \(Self.formatByteCount(expectedBytes))"
        }
        return transferredText
    }

    private static func truncated(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(max(0, limit - 1))) + "…"
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

#if canImport(ActivityKit)
struct DownloadActivityAttributes: ActivityAttributes {
    typealias ContentState = DownloadActivityContentState
    typealias Status = DownloadActivityStatus

    let batchID: String

    static let deepLinkURL = URL(string: "bilibili://downloads")!
}
#endif

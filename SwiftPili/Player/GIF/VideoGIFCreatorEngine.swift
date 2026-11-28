import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

// MARK: - Video GIF Source

enum VideoGIFSource: Equatable, Sendable {
    case vod(aid: Int, cid: Int, epId: Int?, title: String)
    case offline(fileURL: URL, title: String)

    var displayTitle: String {
        switch self {
        case .vod(_, _, _, let title):
            return title
        case .offline(_, let title):
            return title
        }
    }

    @MainActor
    static func fromCurrentPlayer(_ player: PlayerViewModel) -> VideoGIFSource? {
        switch player.mode {
        case .vod:
            guard let aid = player.currentAid, let cid = player.currentCid else {
                return nil
            }
            let epId: Int?
            if case .pgc(let id) = player.currentSource {
                epId = id
            } else {
                epId = nil
            }
            return .vod(aid: aid, cid: cid, epId: epId, title: resolvedTitle(from: player))
        case .offline:
            guard let url = player.currentURL, url.isFileURL else {
                return nil
            }
            return .offline(fileURL: url, title: resolvedTitle(from: player))
        case .live:
            return nil
        }
    }

    @MainActor
    private static func resolvedTitle(from player: PlayerViewModel) -> String {
        if let metaTitle = player.nowPlayingMeta?.title
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !metaTitle.isEmpty {
            return metaTitle
        }
        if let offlineTitle = player.offlineAsset?.title
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !offlineTitle.isEmpty {
            return offlineTitle
        }
        if let bvid = player.currentBvid?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !bvid.isEmpty {
            return bvid
        }
        return ""
    }
}

// MARK: - Freeform Normalized Crop Geometry

enum CropHandle: String, CaseIterable, Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case top
    case bottom
    case left
    case right
}

struct NormalizedCropRect: Equatable, Sendable {
    static let full = NormalizedCropRect(x: 0, y: 0, width: 1, height: 1)
    static let minSpan: CGFloat = 0.12

    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    var maxX: CGFloat { x + width }
    var maxY: CGFloat { y + height }

    var isFullFrame: Bool {
        abs(x) < 0.001
            && abs(y) < 0.001
            && abs(width - 1) < 0.001
            && abs(height - 1) < 0.001
    }

    func clamped() -> NormalizedCropRect {
        let safeX = x.isFinite ? x : 0
        let safeY = y.isFinite ? y : 0
        let safeW = width.isFinite ? width : 1
        let safeH = height.isFinite ? height : 1

        let clampedW = min(max(safeW, Self.minSpan), 1)
        let clampedH = min(max(safeH, Self.minSpan), 1)
        let clampedX = min(max(safeX, 0), 1 - clampedW)
        let clampedY = min(max(safeY, 0), 1 - clampedH)

        return NormalizedCropRect(
            x: clampedX,
            y: clampedY,
            width: clampedW,
            height: clampedH
        )
    }

    func translating(dx: CGFloat, dy: CGFloat) -> NormalizedCropRect {
        let base = clamped()
        let safeDX = dx.isFinite ? dx : 0
        let safeDY = dy.isFinite ? dy : 0
        let newX = min(max(base.x + safeDX, 0), 1 - base.width)
        let newY = min(max(base.y + safeDY, 0), 1 - base.height)
        return NormalizedCropRect(
            x: newX,
            y: newY,
            width: base.width,
            height: base.height
        )
    }

    func resizing(handle: CropHandle, dx: CGFloat, dy: CGFloat) -> NormalizedCropRect {
        let base = clamped()
        let safeDX = dx.isFinite ? dx : 0
        let safeDY = dy.isFinite ? dy : 0

        var left = base.x
        var right = base.maxX
        var top = base.y
        var bottom = base.maxY

        switch handle {
        case .topLeft:
            left = min(max(base.x + safeDX, 0), right - Self.minSpan)
            top = min(max(base.y + safeDY, 0), bottom - Self.minSpan)
        case .topRight:
            right = max(min(base.maxX + safeDX, 1), left + Self.minSpan)
            top = min(max(base.y + safeDY, 0), bottom - Self.minSpan)
        case .bottomLeft:
            left = min(max(base.x + safeDX, 0), right - Self.minSpan)
            bottom = max(min(base.maxY + safeDY, 1), top + Self.minSpan)
        case .bottomRight:
            right = max(min(base.maxX + safeDX, 1), left + Self.minSpan)
            bottom = max(min(base.maxY + safeDY, 1), top + Self.minSpan)
        case .top:
            top = min(max(base.y + safeDY, 0), bottom - Self.minSpan)
        case .bottom:
            bottom = max(min(base.maxY + safeDY, 1), top + Self.minSpan)
        case .left:
            left = min(max(base.x + safeDX, 0), right - Self.minSpan)
        case .right:
            right = max(min(base.maxX + safeDX, 1), left + Self.minSpan)
        }

        return NormalizedCropRect(
            x: left,
            y: top,
            width: right - left,
            height: bottom - top
        ).clamped()
    }

    func pixelRect(imageWidth: Int, imageHeight: Int) -> CGRect {
        let totalW = max(1, imageWidth)
        let totalH = max(1, imageHeight)
        let base = clamped()

        let minPixelW = min(16, totalW)
        let minPixelH = min(16, totalH)

        var px = Int(floor(base.x * CGFloat(totalW)))
        var py = Int(floor(base.y * CGFloat(totalH)))
        var pw = Int(round(base.width * CGFloat(totalW)))
        var ph = Int(round(base.height * CGFloat(totalH)))

        pw = min(max(pw, minPixelW), totalW)
        ph = min(max(ph, minPixelH), totalH)
        px = min(max(px, 0), totalW - pw)
        py = min(max(py, 0), totalH - ph)

        return CGRect(x: px, y: py, width: pw, height: ph)
    }
}

// MARK: - Time Range Model

struct GIFTimeRange: Equatable, Sendable {
    static let minDuration: TimeInterval = 0.5
    static let maxDuration: TimeInterval = 15.0
    static let defaultDuration: TimeInterval = 4.0

    var start: TimeInterval
    var end: TimeInterval

    var duration: TimeInterval {
        max(0, end - start)
    }

    static func initial(
        around currentTime: TimeInterval,
        totalDuration: TimeInterval
    ) -> GIFTimeRange {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0)
            ? totalDuration
            : defaultDuration
        let effectiveMin = min(minDuration, safeTotal)
        let clampedCurrent = currentTime.isFinite
            ? min(max(currentTime, 0), safeTotal)
            : 0

        if safeTotal <= effectiveMin {
            return GIFTimeRange(start: 0, end: safeTotal)
        }

        if safeTotal - clampedCurrent < effectiveMin {
            let start = max(0, safeTotal - min(defaultDuration, safeTotal))
            return GIFTimeRange(start: start, end: safeTotal)
        }

        let end = min(safeTotal, clampedCurrent + defaultDuration)
        return GIFTimeRange(start: clampedCurrent, end: end)
    }

    func clamped(totalDuration: TimeInterval) -> GIFTimeRange {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0)
            ? totalDuration
            : max(end.isFinite ? end : Self.minDuration, Self.minDuration)
        let effectiveMin = min(Self.minDuration, safeTotal)
        let effectiveMax = min(Self.maxDuration, safeTotal)

        var s = start.isFinite ? min(max(start, 0), safeTotal) : 0
        var e = end.isFinite ? min(max(end, 0), safeTotal) : safeTotal
        if e < s {
            swap(&s, &e)
        }

        if e - s < effectiveMin {
            e = min(safeTotal, s + effectiveMin)
            if e - s < effectiveMin {
                s = max(0, e - effectiveMin)
            }
        }
        if e - s > effectiveMax {
            e = s + effectiveMax
        }
        return GIFTimeRange(start: s, end: e)
    }

    func updatingStart(
        _ proposedStart: TimeInterval,
        totalDuration: TimeInterval
    ) -> GIFTimeRange {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0)
            ? totalDuration
            : max(end.isFinite ? end : Self.minDuration, Self.minDuration)
        let effectiveMin = min(Self.minDuration, safeTotal)
        let effectiveMax = min(Self.maxDuration, safeTotal)

        let safeEnd = min(max(end.isFinite ? end : safeTotal, effectiveMin), safeTotal)
        let clampedProposed = proposedStart.isFinite
            ? min(max(proposedStart, 0), safeTotal)
            : 0

        let maxAllowedStart = max(0, safeEnd - effectiveMin)
        let newStart = min(clampedProposed, maxAllowedStart)
        var newEnd = safeEnd
        if newEnd - newStart > effectiveMax {
            newEnd = min(safeTotal, newStart + effectiveMax)
        }
        return GIFTimeRange(start: newStart, end: newEnd)
    }

    func updatingEnd(
        _ proposedEnd: TimeInterval,
        totalDuration: TimeInterval
    ) -> GIFTimeRange {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0)
            ? totalDuration
            : max(end.isFinite ? end : Self.minDuration, Self.minDuration)
        let effectiveMin = min(Self.minDuration, safeTotal)
        let effectiveMax = min(Self.maxDuration, safeTotal)

        let safeStart = min(
            max(start.isFinite ? start : 0, 0),
            max(0, safeTotal - effectiveMin)
        )
        let clampedProposed = proposedEnd.isFinite
            ? min(max(proposedEnd, 0), safeTotal)
            : safeTotal

        let minAllowedEnd = min(safeTotal, safeStart + effectiveMin)
        let newEnd = max(clampedProposed, minAllowedEnd)
        var newStart = safeStart
        if newEnd - newStart > effectiveMax {
            newStart = max(0, newEnd - effectiveMax)
        }
        return GIFTimeRange(start: newStart, end: newEnd)
    }

    func nudgingStart(by delta: TimeInterval, totalDuration: TimeInterval) -> GIFTimeRange {
        updatingStart(start + delta, totalDuration: totalDuration)
    }

    func nudgingEnd(by delta: TimeInterval, totalDuration: TimeInterval) -> GIFTimeRange {
        updatingEnd(end + delta, totalDuration: totalDuration)
    }

    func shifting(by delta: TimeInterval, totalDuration: TimeInterval) -> GIFTimeRange {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0)
            ? totalDuration
            : max(end.isFinite ? end : Self.minDuration, Self.minDuration)
        let effectiveMin = min(Self.minDuration, safeTotal)
        let effectiveMax = min(Self.maxDuration, safeTotal)
        let span = min(max(duration, effectiveMin), effectiveMax)
        let safeDelta = delta.isFinite ? delta : 0
        let newStart = min(max(start + safeDelta, 0), max(0, safeTotal - span))
        return GIFTimeRange(start: newStart, end: newStart + span)
    }
}

// MARK: - Quality Presets & Result Models

enum GIFQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case hd

    var id: String { rawValue }

    var maxLongEdge: Int {
        switch self {
        case .compact: 320
        case .standard: 480
        case .hd: 600
        }
    }

    var fps: Int {
        switch self {
        case .compact: 10
        case .standard: 12
        case .hd: 15
        }
    }

    var frameDelay: Double {
        1.0 / Double(fps)
    }

    var shortLabel: String {
        switch self {
        case .compact: "320P 10FPS"
        case .standard: "480P 12FPS"
        case .hd: "600P 15FPS"
        }
    }
}

struct GeneratedGIFResult: Equatable, Sendable {
    let fileURL: URL
    let data: Data
    let pixelSize: CGSize
    let frameCount: Int
    let fileSizeBytes: Int
    let duration: TimeInterval
}

struct ResolvedGIFAsset: Sendable {
    let asset: AVURLAsset
    let duration: TimeInterval
    let naturalSize: CGSize
}

// MARK: - Tight Stage Layout Metrics

enum GIFStageLayoutMetrics: Sendable {
    static let defaultNaturalSize = CGSize(width: 1280, height: 720)
    static let defaultAspectRatio: CGFloat = 16.0 / 9.0
    static let portraitEditorMaxHeightFraction: CGFloat = 0.45
    static let portraitResultMaxHeightFraction: CGFloat = 0.46
    static let landscapeEditorMaxHeightFraction: CGFloat = 0.56
    static let landscapeResultMaxHeightFraction: CGFloat = 0.62

    static func orientedNaturalSize(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform
    ) -> CGSize {
        guard naturalSize.width.isFinite,
              naturalSize.height.isFinite,
              naturalSize.width > 0,
              naturalSize.height > 0
        else {
            return defaultNaturalSize
        }

        let transformed = naturalSize.applying(preferredTransform)
        let orientedWidth = abs(transformed.width)
        let orientedHeight = abs(transformed.height)
        guard orientedWidth.isFinite,
              orientedHeight.isFinite,
              orientedWidth > 0,
              orientedHeight > 0
        else {
            return defaultNaturalSize
        }

        return CGSize(
            width: max(16, orientedWidth),
            height: max(16, orientedHeight)
        )
    }

    static func resolvedMediaSize(
        resolvedNaturalSize: CGSize?,
        fallbackImageSize: CGSize?
    ) -> CGSize {
        if let resolved = resolvedNaturalSize,
           resolved.width.isFinite,
           resolved.height.isFinite,
           resolved.width > 0,
           resolved.height > 0 {
            return resolved
        }
        if let fallback = fallbackImageSize,
           fallback.width.isFinite,
           fallback.height.isFinite,
           fallback.width > 0,
           fallback.height > 0 {
            return fallback
        }
        return defaultNaturalSize
    }

    static func effectiveAspectRatio(for mediaSize: CGSize) -> CGFloat {
        guard mediaSize.width.isFinite,
              mediaSize.height.isFinite,
              mediaSize.width > 0,
              mediaSize.height > 0
        else {
            return defaultAspectRatio
        }
        let ratio = mediaSize.width / mediaSize.height
        return (ratio.isFinite && ratio > 0) ? ratio : defaultAspectRatio
    }

    static func maxStageHeight(
        forViewportSize viewportSize: CGSize,
        isResultMode: Bool = false
    ) -> CGFloat {
        let safeHeight = (viewportSize.height.isFinite && viewportSize.height > 0)
            ? viewportSize.height
            : 640
        let safeWidth = (viewportSize.width.isFinite && viewportSize.width > 0)
            ? viewportSize.width
            : 390
        let isLandscape = safeWidth > safeHeight
        let fraction: CGFloat
        if isLandscape {
            fraction = isResultMode
                ? landscapeResultMaxHeightFraction
                : landscapeEditorMaxHeightFraction
        } else {
            fraction = isResultMode
                ? portraitResultMaxHeightFraction
                : portraitEditorMaxHeightFraction
        }
        let rawCap = floor(safeHeight * fraction)
        return min(safeHeight, max(160, rawCap))
    }

    static func fittedStageSize(
        mediaSize: CGSize,
        availableWidth: CGFloat,
        maxStageHeight: CGFloat
    ) -> CGSize {
        let safeWidth = (availableWidth.isFinite && availableWidth > 0) ? availableWidth : 320
        let safeMaxHeight = (maxStageHeight.isFinite && maxStageHeight > 0) ? maxStageHeight : 320
        let aspect = effectiveAspectRatio(for: mediaSize)

        let heightAtFullWidth = safeWidth / aspect
        if heightAtFullWidth <= safeMaxHeight {
            return CGSize(width: safeWidth, height: heightAtFullWidth)
        }

        let tightenedWidth = min(safeWidth, safeMaxHeight * aspect)
        return CGSize(width: tightenedWidth, height: safeMaxHeight)
    }
}

struct DecodedGIFPreview: Sendable {
    let frames: [UIImage]
    let totalDuration: TimeInterval
}

enum VideoGIFCreatorError: LocalizedError, Sendable {
    case streamUnavailable
    case noFramesExtracted
    case destinationCreationFailed
    case encodingFinalizationFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .streamUnavailable:
            String(localized: "Unable to load video stream for GIF creation")
        case .noFramesExtracted:
            String(localized: "Failed to extract video frames")
        case .destinationCreationFailed:
            String(localized: "Unable to create GIF file")
        case .encodingFinalizationFailed:
            String(localized: "Failed to encode GIF animation")
        case .cancelled:
            String(localized: "GIF generation cancelled")
        }
    }
}

// MARK: - GIF Creator Engine

enum VideoGIFCreatorEngine {
    static let temporaryDirectoryName = "SwiftPiliGIFStudio"

    private static var defaultHeaders: [String: String] {
        [
            "Referer": BiliAPIClient.defaultReferer,
            "User-Agent": BiliAPIClient.defaultUserAgent,
        ]
    }

    // MARK: - Pure Sizing & Scheduling Helpers

    static func frameTimestamps(
        for timeRange: GIFTimeRange,
        fps: Int
    ) -> [TimeInterval] {
        let safeFPS = max(1, fps)
        let span = max(0, timeRange.duration)
        guard span > 0 else {
            return [max(0, timeRange.start)]
        }
        let step = 1.0 / Double(safeFPS)
        let count = max(2, Int(round(span * Double(safeFPS))))
        return (0..<count).map { index in
            min(timeRange.end, timeRange.start + Double(index) * step)
        }
    }

    static func targetOutputSize(
        sourceWidth: Int,
        sourceHeight: Int,
        cropRect: NormalizedCropRect,
        preset: GIFQualityPreset
    ) -> CGSize {
        let cropped = cropRect.pixelRect(imageWidth: sourceWidth, imageHeight: sourceHeight)
        let rawW = max(16, cropped.width)
        let rawH = max(16, cropped.height)
        let longEdge = max(rawW, rawH)
        let maxEdge = CGFloat(preset.maxLongEdge)
        let scale = longEdge > maxEdge ? (maxEdge / longEdge) : 1.0
        let outW = max(16, Int(round(rawW * scale)))
        let outH = max(16, Int(round(rawH * scale)))
        return CGSize(width: outW, height: outH)
    }

    static func extractionMaxSize(
        naturalSize: CGSize,
        cropRect: NormalizedCropRect,
        preset: GIFQualityPreset
    ) -> CGSize {
        let base = cropRect.clamped()
        let natW = (naturalSize.width.isFinite && naturalSize.width > 0) ? naturalSize.width : 1280
        let natH = (naturalSize.height.isFinite && naturalSize.height > 0) ? naturalSize.height : 720
        let croppedW = max(1, natW * base.width)
        let croppedH = max(1, natH * base.height)
        let croppedLong = max(croppedW, croppedH)
        let neededScale = min(1.0, CGFloat(preset.maxLongEdge) / croppedLong)
        let targetW = min(max(natW * neededScale, CGFloat(preset.maxLongEdge)), min(natW, 1920))
        let targetH = min(max(natH * neededScale, CGFloat(preset.maxLongEdge)), min(natH, 1920))
        return CGSize(width: ceil(targetW), height: ceil(targetH))
    }

    static func selectDurlURL(from result: PlayURLResult) -> URL? {
        guard let durl = result.durl else { return nil }
        for item in durl.sorted(by: { $0.order < $1.order }) {
            let trimmed = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                return url
            }
        }
        return nil
    }

    static func selectFallbackDASHStream(
        from streams: [PlayURLResult.DashInfo.DashStream]
    ) -> PlayURLResult.DashInfo.DashStream? {
        let playable = streams.filter { stream in
            stream.allURLs.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard !playable.isEmpty else { return nil }

        let avcStreams = playable.filter { $0.codecs.lowercased().contains("avc") }
        let hevcStreams = playable.filter {
            let lower = $0.codecs.lowercased()
            return lower.contains("hvc") || lower.contains("hev")
        }
        let nonAV1Streams = playable.filter { !$0.codecs.lowercased().contains("av01") }

        let pool = !avcStreams.isEmpty
            ? avcStreams
            : (!hevcStreams.isEmpty ? hevcStreams : nonAV1Streams)
        let candidates = pool.isEmpty ? playable : pool

        let preferredOrder = [64, 80, 32, 74, 16]
        for qn in preferredOrder {
            if let match = candidates.first(where: { $0.id == qn }) {
                return match
            }
        }
        if let underOrAt1080 = candidates.filter({ $0.id <= 80 }).max(by: { $0.id < $1.id }) {
            return underOrAt1080
        }
        return candidates.min(by: { $0.id < $1.id })
    }

    // MARK: - Asset Resolution

    static func resolveAsset(for source: VideoGIFSource) async throws -> ResolvedGIFAsset {
        try Task.checkCancellation()

        switch source {
        case .offline(let fileURL, _):
            let asset = AVURLAsset(url: fileURL)
            return try await inspectResolvedAsset(asset)

        case .vod(let aid, let cid, let epId, _):
            let headers = defaultHeaders
            // 1. Prefer compatible single-file H.264 MP4 stream via fnval=1 (720P then 1080P)
            for quality in [64, 80] {
                try Task.checkCancellation()
                if let playResult = try? await fetchPlayURL(
                    aid: aid,
                    cid: cid,
                    epId: epId,
                    quality: quality,
                    fnval: 1
                ),
                   let durlURL = selectDurlURL(from: playResult) {
                    let asset = AVURLAsset(
                        url: durlURL,
                        options: ["AVURLAssetHTTPHeaderFieldsKey": headers]
                    )
                    if let resolved = try? await inspectResolvedAsset(asset) {
                        return resolved
                    }
                }
            }

            // 2. Fallback to DASH fnval=4048 AVC stream with out-of-band video/mp4 MIME hint
            for quality in [64, 80] {
                try Task.checkCancellation()
                guard let dashResult = try? await fetchPlayURL(
                    aid: aid,
                    cid: cid,
                    epId: epId,
                    quality: quality,
                    fnval: 4048
                ),
                      let stream = selectFallbackDASHStream(from: dashResult.dash?.video ?? [])
                else {
                    continue
                }
                for rawURL in stream.allURLs {
                    try Task.checkCancellation()
                    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, let url = URL(string: trimmed) else { continue }
                    let asset = AVURLAsset(
                        url: url,
                        options: [
                            "AVURLAssetHTTPHeaderFieldsKey": headers,
                            "AVURLAssetOutOfBandMIMETypeKey": "video/mp4",
                        ]
                    )
                    if let resolved = try? await inspectResolvedAsset(asset) {
                        return resolved
                    }
                }
            }

            throw VideoGIFCreatorError.streamUnavailable
        }
    }

    private static func fetchPlayURL(
        aid: Int,
        cid: Int,
        epId: Int?,
        quality: Int,
        fnval: Int
    ) async throws -> PlayURLResult {
        if let epId {
            return try await PGCAPI.getPlayURL(
                epId: epId,
                cid: cid,
                quality: quality,
                fnval: fnval
            )
        }
        return try await VideoAPI.getPlayURL(
            aid: aid,
            cid: cid,
            quality: quality,
            fnval: fnval
        )
    }

    private static func inspectResolvedAsset(_ asset: AVURLAsset) async throws -> ResolvedGIFAsset {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = videoTracks.first else {
            throw VideoGIFCreatorError.streamUnavailable
        }
        let durationCM = try await asset.load(.duration)
        let rawSeconds = CMTimeGetSeconds(durationCM)
        let duration = (rawSeconds.isFinite && rawSeconds > 0) ? rawSeconds : 0

        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let orientedSize = GIFStageLayoutMetrics.orientedNaturalSize(
            naturalSize: natural,
            preferredTransform: transform
        )

        return ResolvedGIFAsset(
            asset: asset,
            duration: duration,
            naturalSize: orientedSize
        )
    }

    // MARK: - Preview & Filmstrip Extraction

    static func extractPreviewFrame(
        from asset: AVURLAsset,
        at time: TimeInterval,
        maxDimension: CGFloat = 960
    ) async throws -> UIImage {
        try Task.checkCancellation()
        let clampedTime = max(0, time.isFinite ? time : 0)
        let cmTime = CMTime(seconds: clampedTime, preferredTimescale: 600)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        do {
            let result = try await generator.image(at: cmTime)
            try Task.checkCancellation()
            return UIImage(cgImage: result.image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
            let fallback = try await generator.image(at: cmTime)
            try Task.checkCancellation()
            return UIImage(cgImage: fallback.image)
        }
    }

    static func extractFilmstrip(
        from asset: AVURLAsset,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        count: Int = 10,
        thumbnailMaxDimension: CGFloat = 200
    ) async -> [UIImage] {
        let safeCount = max(1, count)
        let start = max(0, windowStart.isFinite ? windowStart : 0)
        let end = max(start, windowEnd.isFinite ? windowEnd : start)
        let span = end - start

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: thumbnailMaxDimension, height: thumbnailMaxDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        var thumbnails: [UIImage] = []
        thumbnails.reserveCapacity(safeCount)

        for index in 0..<safeCount {
            if Task.isCancelled { break }
            let fraction = safeCount > 1 ? Double(index) / Double(safeCount - 1) : 0
            let t = start + span * fraction
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            if let result = try? await generator.image(at: cmTime) {
                thumbnails.append(UIImage(cgImage: result.image))
            }
        }
        return thumbnails
    }

    // MARK: - GIF Generation Pipeline

    static func generateGIF(
        asset: AVURLAsset,
        timeRange: GIFTimeRange,
        cropRect: NormalizedCropRect,
        preset: GIFQualityPreset,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> GeneratedGIFResult {
        try Task.checkCancellation()

        let normalizedCrop = cropRect.clamped()
        let timestamps = frameTimestamps(for: timeRange, fps: preset.fps)
        guard !timestamps.isEmpty else {
            throw VideoGIFCreatorError.noFramesExtracted
        }

        let naturalSize: CGSize
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let rawSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            naturalSize = GIFStageLayoutMetrics.orientedNaturalSize(
                naturalSize: rawSize,
                preferredTransform: transform
            )
        } else {
            naturalSize = GIFStageLayoutMetrics.defaultNaturalSize
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = extractionMaxSize(
            naturalSize: naturalSize,
            cropRect: normalizedCrop,
            preset: preset
        )
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)

        var processedFrames: [CGImage] = []
        processedFrames.reserveCapacity(timestamps.count)

        let totalCount = timestamps.count
        onProgress(0.02)

        for (index, timestamp) in timestamps.enumerated() {
            try Task.checkCancellation()
            let cmTime = CMTime(seconds: max(0, timestamp), preferredTimescale: 600)

            let rawCGImage: CGImage?
            if let result = try? await generator.image(at: cmTime) {
                rawCGImage = result.image
            } else {
                try Task.checkCancellation()
                let relaxed = AVAssetImageGenerator(asset: asset)
                relaxed.appliesPreferredTrackTransform = true
                relaxed.maximumSize = generator.maximumSize
                relaxed.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
                relaxed.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
                rawCGImage = try? await relaxed.image(at: cmTime).image
            }

            if let rawCGImage,
               let croppedScaled = cropAndScale(
                   rawCGImage,
                   cropRect: normalizedCrop,
                   preset: preset
               ) {
                processedFrames.append(croppedScaled)
            }

            // 85% budget for frame extraction, 15% for ImageIO GIF encoding
            let extractProgress = 0.02 + 0.83 * (Double(index + 1) / Double(totalCount))
            onProgress(min(0.85, extractProgress))
        }

        try Task.checkCancellation()
        guard let firstFrame = processedFrames.first else {
            throw VideoGIFCreatorError.noFramesExtracted
        }

        let outputURL = makeTemporaryGIFURL()
        try encodeAnimatedGIF(
            frames: processedFrames,
            frameDelay: preset.frameDelay,
            destinationURL: outputURL
        )
        onProgress(0.96)

        try Task.checkCancellation()
        let data = try Data(contentsOf: outputURL)
        onProgress(1.0)

        return GeneratedGIFResult(
            fileURL: outputURL,
            data: data,
            pixelSize: CGSize(width: firstFrame.width, height: firstFrame.height),
            frameCount: processedFrames.count,
            fileSizeBytes: data.count,
            duration: Double(processedFrames.count) * preset.frameDelay
        )
    }

    // MARK: - Pure Image Cropping, Scaling & ImageIO GIF Encoding

    static func cropAndScale(
        _ image: CGImage,
        cropRect: NormalizedCropRect,
        preset: GIFQualityPreset
    ) -> CGImage? {
        let pixelCrop = cropRect.pixelRect(imageWidth: image.width, imageHeight: image.height)
        guard let cropped = image.cropping(to: pixelCrop) else {
            return nil
        }

        let rawW = max(1, cropped.width)
        let rawH = max(1, cropped.height)
        let longEdge = max(rawW, rawH)
        let maxEdge = preset.maxLongEdge

        if longEdge <= maxEdge {
            return cropped
        }

        let scale = CGFloat(maxEdge) / CGFloat(longEdge)
        let outW = max(16, Int(round(CGFloat(rawW) * scale)))
        let outH = max(16, Int(round(CGFloat(rawH) * scale)))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cropped
        }

        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return context.makeImage()
    }

    static func encodeAnimatedGIF(
        frames: [CGImage],
        frameDelay: Double,
        destinationURL: URL
    ) throws {
        guard !frames.isEmpty else {
            throw VideoGIFCreatorError.noFramesExtracted
        }
        try Task.checkCancellation()

        let clampedDelay = max(0.02, frameDelay.isFinite ? frameDelay : 0.1)
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try? FileManager.default.removeItem(at: destinationURL)
        }

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw VideoGIFCreatorError.destinationCreationFailed
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ],
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: clampedDelay,
                kCGImagePropertyGIFUnclampedDelayTime: clampedDelay,
            ],
        ]

        for frame in frames {
            try Task.checkCancellation()
            CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
        }

        try Task.checkCancellation()
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw VideoGIFCreatorError.encodingFinalizationFailed
        }
    }

    static func decodeAnimatedGIFPreview(from data: Data) -> DecodedGIFPreview? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var images: [UIImage] = []
        images.reserveCapacity(count)
        var totalDuration: TimeInterval = 0

        for index in 0..<count {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                continue
            }
            images.append(UIImage(cgImage: cgImage))
            totalDuration += frameDelay(from: source, at: index)
        }

        guard !images.isEmpty else { return nil }
        return DecodedGIFPreview(
            frames: images,
            totalDuration: max(0.1, totalDuration)
        )
    }

    private static func frameDelay(from source: CGImageSource, at index: Int) -> TimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        else {
            return 0.1
        }
        if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
            return unclamped
        }
        if let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
            return clamped
        }
        return 0.1
    }

    // MARK: - Temporary File Management

    static func temporaryDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(temporaryDirectoryName, isDirectory: true)
    }

    static func makeTemporaryGIFURL() -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(8)
        return temporaryDirectoryURL()
            .appendingPathComponent("swiftpili_gif_\(stamp)_\(suffix).gif")
    }

    static func cleanupTemporaryFile(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

import Kingfisher
import UIKit

enum UIKitCoverPipeline {
    struct CoverRequest: Equatable, Sendable {
        let url: URL?
        let requestBox: CGSize
        let scale: CGFloat
        let displayMode: CoverDisplayMode
        let sourceURL: String
        let bypassesDownsampling: Bool

        init(
            url: URL?,
            requestBox: CGSize,
            scale: CGFloat,
            displayMode: CoverDisplayMode,
            sourceURL: String,
            bypassesDownsampling: Bool = false
        ) {
            self.url = url
            self.requestBox = requestBox
            self.scale = scale
            self.displayMode = displayMode
            self.sourceURL = sourceURL
            self.bypassesDownsampling = bypassesDownsampling
        }

        var contentMode: UIView.ContentMode {
            displayMode == .fill ? .scaleAspectFill : .scaleAspectFit
        }
    }

    private struct RequestSpec {
        let sourceURL: String
        let drawnBox: CGSize
        let displayMode: CoverDisplayMode
        let requestsServerCrop: Bool
        let headroom: CoverRequestHeadroom
        let scale: CGFloat
    }

    static func request(
        sources: VideoCoverSources,
        drawnBox: CGSize,
        presentation: CoverPresentation,
        scale: CGFloat,
        headroom: CoverRequestHeadroom = .officialCoverAspects
    ) -> CoverRequest {
        makeRequest(RequestSpec(
            sourceURL: presentation.url(for: sources),
            drawnBox: drawnBox,
            displayMode: presentation.display,
            requestsServerCrop: false,
            headroom: headroom,
            scale: scale
        ))
    }

    static func request(
        urlString: String,
        drawnBox: CGSize,
        displayMode: CoverDisplayMode = .fill,
        requestsServerCrop: Bool = false,
        scale: CGFloat
    ) -> CoverRequest {
        makeRequest(RequestSpec(
            sourceURL: urlString.trimmingCharacters(in: .whitespacesAndNewlines),
            drawnBox: drawnBox,
            displayMode: displayMode,
            requestsServerCrop: requestsServerCrop,
            headroom: .none,
            scale: scale
        ))
    }

    static func avatarRequest(
        urlString: String?,
        pointSize: CGFloat,
        scale: CGFloat
    ) -> CoverRequest {
        let safeScale = scale > 0 ? scale : 1
        let trimmed = urlString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let box = CGSize(width: pointSize, height: pointSize)
        guard !trimmed.isEmpty, pointSize > 1 else {
            return CoverRequest(
                url: nil,
                requestBox: box,
                scale: safeScale,
                displayMode: .fill,
                sourceURL: trimmed
            )
        }
        let pixelSize = CGSize(width: pointSize * safeScale, height: pointSize * safeScale)
        let resized = trimmed.biliResized(toPixel: pixelSize, crop: true)
        return CoverRequest(
            url: URL(string: resized),
            requestBox: box,
            scale: safeScale,
            displayMode: .fill,
            sourceURL: trimmed
        )
    }

    private struct OptionsCacheKey: Hashable, Sendable {
        let widthPoints: Int
        let heightPoints: Int
        let scaleTenths: Int
        let bypassesDownsampling: Bool
    }

    @MainActor private static var optionsCache: [OptionsCacheKey: KingfisherOptionsInfo] = [:]

    @MainActor
    static func invalidateOptionsCache() {
        optionsCache.removeAll(keepingCapacity: true)
    }

    @MainActor
    static func options(for request: CoverRequest) -> KingfisherOptionsInfo {
        let key = OptionsCacheKey(
            widthPoints: Int(request.requestBox.width.rounded()),
            heightPoints: Int(request.requestBox.height.rounded()),
            scaleTenths: Int((request.scale * 10).rounded()),
            bypassesDownsampling: request.bypassesDownsampling
        )
        if let cached = optionsCache[key] {
            return cached
        }
        var items = KingfisherManager.shared.defaultOptions
        if !request.bypassesDownsampling {
            items.append(.processor(DownsamplingImageProcessor(size: request.requestBox)))
        }
        items.append(contentsOf: [
            .backgroundDecode,
            .scaleFactor(request.scale),
            .transition(.none),
        ])
        if optionsCache.count >= 128 {
            optionsCache.removeAll(keepingCapacity: true)
        }
        optionsCache[key] = items
        return items
    }

    @MainActor
    static func apply(
        to imageView: UIImageView,
        request: CoverRequest,
        activeRequest: inout CoverRequest?,
        placeholderImage: UIImage? = nil
    ) {
        if imageView.contentMode != request.contentMode {
            imageView.contentMode = request.contentMode
        }
        if !imageView.clipsToBounds {
            imageView.clipsToBounds = true
        }
        if imageView.backgroundColor == nil {
            imageView.backgroundColor = .secondarySystemBackground
        }

        guard activeRequest != request else { return }
        activeRequest = request

        guard let url = request.url else {
            imageView.kf.cancelDownloadTask()
            imageView.image = placeholderImage
            return
        }
        imageView.kf.setImage(
            with: url,
            placeholder: placeholderImage,
            options: options(for: request)
        )
    }

    @MainActor
    static func cancel(
        on imageView: UIImageView,
        activeRequest: inout CoverRequest?,
        placeholderImage: UIImage? = nil
    ) {
        imageView.kf.cancelDownloadTask()
        imageView.image = placeholderImage
        activeRequest = nil
    }

    private static func makeRequest(_ spec: RequestSpec) -> CoverRequest {
        let safeScale = spec.scale > 0 ? spec.scale : 1
        let whole = CGSize(
            width: spec.drawnBox.width.rounded(),
            height: spec.drawnBox.height.rounded()
        )
        let quantized = ImagePipelinePolicy.quantizedRequestBox(whole)
        let requestBox: CGSize = if spec.requestsServerCrop && whole.width > 1 && whole.height > 1 {
            serverCropBox(quantized, drawnBox: whole)
        } else if spec.displayMode == .fill {
            spec.headroom.box(quantized, drawnBox: whole)
        } else {
            quantized
        }

        guard !spec.sourceURL.isEmpty, requestBox.width > 1, requestBox.height > 1 else {
            return CoverRequest(
                url: nil,
                requestBox: requestBox,
                scale: safeScale,
                displayMode: spec.displayMode,
                sourceURL: spec.sourceURL
            )
        }
        let pixelSize = CGSize(
            width: requestBox.width * safeScale,
            height: requestBox.height * safeScale
        )
        let resized = spec.sourceURL.biliResized(toPixel: pixelSize, crop: spec.requestsServerCrop)
        return CoverRequest(
            url: URL(string: resized),
            requestBox: requestBox,
            scale: safeScale,
            displayMode: spec.displayMode,
            sourceURL: spec.sourceURL
        )
    }

    private static func serverCropBox(_ requested: CGSize, drawnBox drawn: CGSize) -> CGSize {
        guard drawn.width > 1, drawn.height > 1,
              requested.width > 1, requested.height > 1,
              drawn.width.isFinite, drawn.height.isFinite,
              requested.width.isFinite, requested.height.isFinite
        else { return requested }
        let factor = max(1, requested.width / drawn.width, requested.height / drawn.height)
        return CGSize(
            width: (drawn.width * factor).rounded(),
            height: (drawn.height * factor).rounded()
        )
    }
}

@MainActor
final class UIKitPrefetchCoordinator {
    private static let maxConcurrentPrefetches = 4

    private struct QueuedJob {
        let token: UInt64
        let indexPath: IndexPath
        let url: URL
        let options: KingfisherOptionsInfo
    }

    private struct ActiveJob {
        let token: UInt64
        let indexPath: IndexPath
        let task: DownloadTask?
    }

    private var nextToken: UInt64 = 0
    private var trackedIndexPaths: Set<IndexPath> = []
    private var pendingQueue: [QueuedJob] = []
    private var activeJobs: [UInt64: ActiveJob] = [:]

    func prefetch(
        at indexPaths: [IndexPath],
        requestForIndexPath: (IndexPath) -> UIKitCoverPipeline.CoverRequest?
    ) {
        prefetch(at: indexPaths) { indexPath in
            requestForIndexPath(indexPath).map { [$0] } ?? []
        }
    }

    func prefetch(
        at indexPaths: [IndexPath],
        requestsForIndexPath: (IndexPath) -> [UIKitCoverPipeline.CoverRequest]
    ) {
        let memoryCache = KingfisherManager.shared.cache.memoryStorage
        for indexPath in indexPaths where !trackedIndexPaths.contains(indexPath) {
            let valid = requestsForIndexPath(indexPath).filter { $0.url != nil }
            guard !valid.isEmpty else { continue }
            var addedAny = false
            for request in valid {
                guard let url = request.url else { continue }
                let options = UIKitCoverPipeline.options(for: request)
                let parsed = KingfisherParsedOptionsInfo(options)
                let cacheKey = url.cacheKey
                let computedKey = parsed.processor.identifier.isEmpty
                    ? cacheKey
                    : "\(cacheKey)@\(parsed.processor.identifier)"
                if memoryCache.isCached(forKey: computedKey) {
                    continue
                }
                nextToken &+= 1
                pendingQueue.append(QueuedJob(
                    token: nextToken,
                    indexPath: indexPath,
                    url: url,
                    options: options
                ))
                addedAny = true
            }
            if addedAny {
                trackedIndexPaths.insert(indexPath)
            }
        }
        drainQueue()
    }

    func cancelPrefetching(at indexPaths: [IndexPath]) {
        guard !indexPaths.isEmpty else { return }
        let cancelSet = Set(indexPaths)
        trackedIndexPaths.subtract(cancelSet)
        if !pendingQueue.isEmpty {
            pendingQueue.removeAll { cancelSet.contains($0.indexPath) }
        }
        let tokensToCancel = activeJobs.values
            .filter { cancelSet.contains($0.indexPath) }
            .map(\.token)
        for token in tokensToCancel {
            if let job = activeJobs.removeValue(forKey: token) {
                job.task?.cancel()
            }
        }
        drainQueue()
    }

    func cancelAll() {
        trackedIndexPaths.removeAll(keepingCapacity: true)
        pendingQueue.removeAll(keepingCapacity: true)
        for job in activeJobs.values {
            job.task?.cancel()
        }
        activeJobs.removeAll(keepingCapacity: true)
    }

    private func drainQueue() {
        while activeJobs.count < Self.maxConcurrentPrefetches, !pendingQueue.isEmpty {
            let job = pendingQueue.removeFirst()
            guard trackedIndexPaths.contains(job.indexPath) else { continue }
            let token = job.token
            let indexPath = job.indexPath
            let task = KingfisherManager.shared.retrieveImage(
                with: job.url,
                options: job.options
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.completeJob(token: token, indexPath: indexPath)
                }
            }
            activeJobs[token] = ActiveJob(token: token, indexPath: indexPath, task: task)
        }
    }

    private func completeJob(token: UInt64, indexPath: IndexPath) {
        guard activeJobs.removeValue(forKey: token) != nil else { return }
        let stillHasWork = pendingQueue.contains { $0.indexPath == indexPath }
            || activeJobs.values.contains { $0.indexPath == indexPath }
        if !stillHasWork {
            trackedIndexPaths.remove(indexPath)
        }
        drainQueue()
    }
}

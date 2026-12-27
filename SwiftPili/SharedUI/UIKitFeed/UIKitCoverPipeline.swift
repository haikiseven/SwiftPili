import Kingfisher
import os
import UIKit

enum UIKitCoverPipeline {
	enum LoadState: Equatable {
		case empty
		case loading
		case loaded(fromMemory: Bool)
		case failed
	}

	struct CoverRequest: Equatable, Sendable {
		let url: URL?
		let requestBox: CGSize
		let scale: CGFloat
		let displayMode: CoverDisplayMode
		let sourceURL: String
		let bypassesDownsampling: Bool
		let onlyLoadFirstFrame: Bool

		init(
			url: URL?,
			requestBox: CGSize,
			scale: CGFloat,
			displayMode: CoverDisplayMode,
			sourceURL: String,
			bypassesDownsampling: Bool = false,
			onlyLoadFirstFrame: Bool = true
		) {
			let validBox = requestBox.width > 0 && requestBox.height > 0
				&& Int(exactly: requestBox.width.rounded()) != nil
				&& Int(exactly: requestBox.height.rounded()) != nil
			self.url = validBox || bypassesDownsampling ? url : nil
			self.requestBox = validBox ? requestBox : .zero
			self.scale = UIKitCoverPipeline.validScale(scale)
			self.displayMode = displayMode
			self.sourceURL = sourceURL
			self.bypassesDownsampling = bypassesDownsampling
			self.onlyLoadFirstFrame = onlyLoadFirstFrame
		}

		var contentMode: UIView.ContentMode {
			displayMode == .fill ? .scaleAspectFill : .scaleAspectFit
		}
	}

	private static let defaultScaleLock = OSAllocatedUnfairLock<CGFloat>(initialState: 3)

	static func recordDefaultDisplayScale(_ scale: CGFloat) {
		guard scale.isFinite, scale > 0, Int(exactly: (scale * 10).rounded()) != nil else { return }
		defaultScaleLock.withLock { $0 = scale }
	}

	static func validScale(_ scale: CGFloat) -> CGFloat {
		if scale == 0 {
			return defaultScaleLock.withLock { $0 }
		}
		return scale > 0 && Int(exactly: (scale * 10).rounded()) != nil ? scale : 1
	}

	@MainActor
	static func resolvedDisplayScale(for view: UIView? = nil, explicit: CGFloat? = nil) -> CGFloat {
		if let explicit, explicit.isFinite, explicit > 0 {
			recordDefaultDisplayScale(explicit)
			return explicit
		}
		if let view {
			let traitScale = view.traitCollection.displayScale
			if traitScale.isFinite, traitScale > 0 {
				recordDefaultDisplayScale(traitScale)
				return traitScale
			}
			if let screenScale = view.window?.windowScene?.screen.scale, screenScale.isFinite, screenScale > 0 {
				recordDefaultDisplayScale(screenScale)
				return screenScale
			}
		}
		let currentScale = UITraitCollection.current.displayScale
		if currentScale.isFinite, currentScale > 0 {
			recordDefaultDisplayScale(currentScale)
			return currentScale
		}
		for scene in UIApplication.shared.connectedScenes {
			if let windowScene = scene as? UIWindowScene {
				let scale = windowScene.screen.scale
				if scale.isFinite, scale > 0 {
					recordDefaultDisplayScale(scale)
					return scale
				}
			}
		}
		return defaultScaleLock.withLock { $0 }
	}

	private struct RequestSpec {
		let sourceURL: String
		let drawnBox: CGSize
		let displayMode: CoverDisplayMode
		let requestsServerCrop: Bool
		let headroom: CoverRequestHeadroom
		let scale: CGFloat
		let onlyLoadFirstFrame: Bool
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
			scale: scale,
			onlyLoadFirstFrame: true
		))
	}

	static func request(
		urlString: String,
		drawnBox: CGSize,
		displayMode: CoverDisplayMode = .fill,
		requestsServerCrop: Bool = false,
		scale: CGFloat,
		onlyLoadFirstFrame: Bool = true
	) -> CoverRequest {
		makeRequest(RequestSpec(
			sourceURL: urlString.trimmingCharacters(in: .whitespacesAndNewlines),
			drawnBox: drawnBox,
			displayMode: displayMode,
			requestsServerCrop: requestsServerCrop,
			headroom: .none,
			scale: scale,
			onlyLoadFirstFrame: onlyLoadFirstFrame
		))
	}

	static func avatarRequest(
		urlString: String?,
		pointSize: CGFloat,
		scale: CGFloat
	) -> CoverRequest {
		let safeScale = validScale(scale)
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
			sourceURL: trimmed,
			onlyLoadFirstFrame: true
		)
	}

	static func needsOriginalCache(_ request: CoverRequest) -> Bool {
		guard let url = request.url, request.onlyLoadFirstFrame,
			  ImagePreviewRasterPolicy.isBilibiliImageHost(url.host),
			  url.pathExtension.lowercased() == "webp",
			  hasBilibiliResizeSuffix(url.lastPathComponent) else { return true }
		return false
	}

	private static func hasBilibiliResizeSuffix(_ filename: String) -> Bool {
		guard let at = filename.lastIndex(of: "@") else { return false }
		let suffix = filename[filename.index(after: at)...]
		guard let w = suffix.firstIndex(of: "w"), w > suffix.startIndex,
			  suffix[..<w].allSatisfy(\.isNumber) else { return false }
		let afterW = suffix.index(after: w)
		guard afterW < suffix.endIndex, suffix[afterW] == "_" else { return false }
		let hStart = suffix.index(after: afterW)
		guard let h = suffix[hStart...].firstIndex(of: "h"), h > hStart,
			  suffix[hStart..<h].allSatisfy(\.isNumber) else { return false }
		return true
	}

	private struct OptionsCacheKey: Hashable, Sendable {
		let widthPoints: Int
		let heightPoints: Int
		let scaleTenths: Int
		let cacheOriginal: Bool
		let bypassesDownsampling: Bool
		let onlyLoadFirstFrame: Bool
	}

	private struct CachedOptionsEntry {
		let options: KingfisherOptionsInfo
		let processorIdentifier: String
	}

	// Downsample cached bytes directly, before Kingfisher promotes the image to memory.
	struct CoverSerializer: CacheSerializer {
		static let shared = CoverSerializer()

		var producesDecodableImageData: Bool { true }

		func data(with image: UIImage, original: Data?) -> Data? {
			FastCoverCacheSerializer.shared.data(with: image, original: original)
		}

		func image(with data: Data, options: KingfisherParsedOptionsInfo) -> UIImage? {
			options.processor.process(item: .data(data), options: options)
		}
	}

	@MainActor private static var optionsCache: [OptionsCacheKey: CachedOptionsEntry] = [:]

	@MainActor
	static func invalidateOptionsCache() {
		optionsCache.removeAll(keepingCapacity: true)
	}

	@MainActor
	private static func cachedOptionsEntry(for request: CoverRequest) -> CachedOptionsEntry {
		let key = OptionsCacheKey(
			widthPoints: Int(request.requestBox.width.rounded()),
			heightPoints: Int(request.requestBox.height.rounded()),
			scaleTenths: Int((request.scale * 10).rounded()),
			cacheOriginal: needsOriginalCache(request),
			bypassesDownsampling: request.bypassesDownsampling,
			onlyLoadFirstFrame: request.onlyLoadFirstFrame
		)
		if let cached = optionsCache[key] {
			return cached
		}
		// Kingfisher merges manager defaults at retrieval time.
		var items: KingfisherOptionsInfo = []
		let processorID: String
		if !request.bypassesDownsampling {
			let processor = DownsamplingImageProcessor(size: request.requestBox)
			processorID = processor.identifier
			items.append(.processor(processor))
			items.append(.cacheSerializer(CoverSerializer.shared))
			if key.cacheOriginal { items.append(.cacheOriginalImage) }
		} else {
			processorID = ""
			items.append(.backgroundDecode)
		}
		if request.onlyLoadFirstFrame {
			items.append(.onlyLoadFirstFrame)
		}
		items.append(contentsOf: [
			.scaleFactor(request.scale),
			.transition(.none),
		])
		let entry = CachedOptionsEntry(options: items, processorIdentifier: processorID)
		if optionsCache.count >= 512 {
			optionsCache.removeAll(keepingCapacity: true)
		}
		optionsCache[key] = entry
		return entry
	}

	@MainActor
	static func options(for request: CoverRequest) -> KingfisherOptionsInfo {
		cachedOptionsEntry(for: request).options
	}

	@MainActor
	static func memoryCacheKey(for url: URL, request: CoverRequest) -> String {
		let processorID = cachedOptionsEntry(for: request).processorIdentifier
		let base = url.cacheKey
		return processorID.isEmpty ? base : "\(base)@\(processorID)"
	}

	@MainActor private static let flingOwners = NSHashTable<UIKitPrefetchCoordinator>.weakObjects()
	@MainActor static var isFlinging: Bool { !flingOwners.allObjects.isEmpty }

	@MainActor static func beginFling(owner: UIKitPrefetchCoordinator) {
		flingOwners.add(owner)
	}

	@MainActor static func endFling(owner: UIKitPrefetchCoordinator? = nil) {
		if let owner { flingOwners.remove(owner) }
		if flingOwners.allObjects.isEmpty { AutoCacheService.shared.notifyPressureCleared() }
	}

	@MainActor
	static func apply(
		to imageView: UIImageView,
		request: CoverRequest,
		activeRequest: inout CoverRequest?,
		placeholderImage: UIImage? = nil,
		setsDefaultBackground: Bool = true,
		onStateChange: ((LoadState) -> Void)? = nil
	) {
		if imageView.contentMode != request.contentMode {
			imageView.contentMode = request.contentMode
		}
		if !imageView.clipsToBounds {
			imageView.clipsToBounds = true
		}
		if setsDefaultBackground, imageView.backgroundColor == nil {
			imageView.backgroundColor = .secondarySystemBackground
		}

		guard activeRequest != request else { return }
		UIKitPrefetchCoordinator.releaseVisible(imageView)
		activeRequest = request

		guard let url = request.url else {
			replaceImage(on: imageView, with: placeholderImage)
			onStateChange?(.empty)
			return
		}

		let trace = FeedPerformanceSignposts.start("CoverBind", stage: .ui)
		defer { FeedPerformanceSignposts.finish("CoverBind", trace, stage: .ui) }
		let entry = cachedOptionsEntry(for: request)
		let cacheKey = entry.processorIdentifier.isEmpty
			? url.cacheKey
			: "\(url.cacheKey)@\(entry.processorIdentifier)"

		// Synchronous memory lookup avoids a one-frame flicker and the Kingfisher task allocation.
		if let cached = KingfisherManager.shared.cache.memoryStorage.value(forKey: cacheKey) {
			replaceImage(on: imageView, with: cached)
			onStateChange?(.loaded(fromMemory: true))
			return
		}

		if imageView.kf.taskIdentifier != nil { imageView.kf.cancelDownloadTask() }
		onStateChange?(.loading)
		let sharpTrace = FeedPerformanceSignposts.start("CoverSharp", stage: .coverSharp)
		let joined = UIKitPrefetchCoordinator.claimVisible(key: cacheKey, view: imageView, request: request) { [weak imageView] result in
			FeedPerformanceSignposts.finish("CoverSharp", sharpTrace, stage: .coverSharp)
			guard let imageView, imageView.kf.taskIdentifier == nil else { return }
			switch result {
			case .loaded(let image):
				imageView.image = image
				onStateChange?(.loaded(fromMemory: false))
			case .failed:
				onStateChange?(.failed)
			case .cancelled:
				break
			}
		}
		if joined {
			replaceImage(on: imageView, with: placeholderImage)
			return
		}
		if onStateChange != nil || sharpTrace != nil {
			imageView.kf.setImage(
				with: url,
				placeholder: placeholderImage,
				options: entry.options
			) { result in
				FeedPerformanceSignposts.finish("CoverSharp", sharpTrace, stage: .coverSharp)
				switch result {
				case .success(let value):
					onStateChange?(.loaded(fromMemory: value.cacheType == .memory))
				case .failure(let error):
					guard !error.isTaskCancelled, !error.isNotCurrentTask else { return }
					onStateChange?(.failed)
				}
			}
		} else {
			imageView.kf.setImage(
				with: url,
				placeholder: placeholderImage,
				options: entry.options
			)
		}
	}

	@MainActor
	static func cancel(
		on imageView: UIImageView,
		activeRequest: inout CoverRequest?,
		placeholderImage: UIImage? = nil
	) {
		UIKitPrefetchCoordinator.releaseVisible(imageView)
		replaceImage(on: imageView, with: placeholderImage)
		activeRequest = nil
	}

	@MainActor
	private static func replaceImage(on imageView: UIImageView, with image: UIImage?) {
		if imageView.kf.taskIdentifier != nil {
			// A disk-cache hit can already have a main-thread completion queued. Retire its
			// identifier as well as the download so it cannot overwrite a reused cell.
			imageView.kf.cancelDownloadTask()
			imageView.kf.setImage(with: nil as URL?)
		}
		imageView.image = image
	}

	private static func makeRequest(_ spec: RequestSpec) -> CoverRequest {
		let safeScale = validScale(spec.scale)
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
				sourceURL: spec.sourceURL,
				onlyLoadFirstFrame: spec.onlyLoadFirstFrame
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
			sourceURL: spec.sourceURL,
			onlyLoadFirstFrame: spec.onlyLoadFirstFrame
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
	static func limit(path: MultiConnectionNetworkPath?, lowPower: Bool,
					  thermal: ProcessInfo.ThermalState, buffering: Bool) -> Int {
		guard !lowPower, thermal != .serious, thermal != .critical, !buffering,
			  let path, path.satisfied, !path.constrained else { return 0 }
		return path.expensive || path.cellular ? 2 : 6
	}

	static func capacity(for sceneID: UUID?) -> Int {
		let info = ProcessInfo.processInfo
		let buffering = PlayerViewModel.existingShared.map { player in
			player.isBuffering && (sceneID == nil || player.matchesScene(sceneID!))
		} ?? false
		return limit(path: PlayerViewModel.resolvedDownloadNetworkPath(), lowPower: info.isLowPowerModeEnabled,
					 thermal: info.thermalState, buffering: buffering)
	}

	static func allowsCrossPagePreload(for sceneID: UUID?) -> Bool {
		capacity(for: sceneID) > 2
	}

	static var allowsCrossPagePreload: Bool { allowsCrossPagePreload(for: nil) }

	private struct Interest {
		weak var owner: UIKitPrefetchCoordinator?
		let indexPath: IndexPath
	}

	enum Delivery {
		case loaded(UIImage), failed, cancelled
	}

	@MainActor private final class Job {
		let key: String
		let url: URL
		let options: KingfisherOptionsInfo
		let request: UIKitCoverPipeline.CoverRequest
		var visible: [ObjectIdentifier: (Delivery) -> Void] = [:]
		var interests: [Interest] = []
		var task: Task<Void, Never>?

		init(key: String, url: URL, request: UIKitCoverPipeline.CoverRequest) {
			self.key = key
			self.url = url
			self.request = request
			options = UIKitCoverPipeline.options(for: request)
		}
	}

	// Only in-flight prefetches can acquire visible consumers.
	private static var jobs: [Job] = []
	private static var claims: [ObjectIdentifier: Job] = [:]
	private static let queueLimit = 48
	private static let monitoring: Void = {
		for event in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification,
					  UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
			NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { _ in
				MainActor.assumeIsolated {
					if event == UIApplication.didReceiveMemoryWarningNotification || event == UIApplication.didEnterBackgroundNotification {
						jobs.removeAll { job in
							job.interests.removeAll()
							guard job.visible.isEmpty else { return false }
							job.task?.cancel()
							return true
						}
					} else {
						drain()
					}
				}
			}
		}
	}()
	var capacityForScene: @MainActor (UUID?) -> Int = UIKitPrefetchCoordinator.capacity(for:)
	var sceneID: UUID? {
		didSet {
			if sceneID != oldValue { Self.drain() }
		}
	}
	var isActive = true {
		didSet {
			if !isActive && oldValue {
				endScrolling()
				cancelAll()
			}
		}
	}
	private(set) var lookaheadMultiplier = 2
	var targetLandingY: CGFloat? { targetLandingOffset?.y }
	private var rampTask: Task<Void, Never>?
	private var registeredFling = false
	private var updateLink: UIUpdateLink?

	isolated deinit {
		updateLink?.isEnabled = false
		rampTask?.cancel()
		if registeredFling { UIKitCoverPipeline.endFling() }
	}

	func beginDragging(_ scroll: UIScrollView) {
		endScrolling()
		guard isActive, scroll.window != nil else { return }
		let link = UIUpdateLink(view: scroll)
		link.addAction(to: .afterCATransactionCommit) { [weak scroll] link, info in
			guard let scroll, scroll.window != nil, scroll.isDragging || scroll.isDecelerating else {
				link.isEnabled = false
				return
			}
			let now = CACurrentMediaTime()
			guard now > info.completionDeadlineTime else { return }
			let interval = info.estimatedPresentationTime - info.modelTime
			guard interval > 0 else { return }
			AppMotionPressureState.shared.recordFrameDuration(now - info.modelTime, expectedInterval: interval, now: now)
		}
		link.isEnabled = true
		updateLink = link
	}

	private func setFlingActive(_ active: Bool) {
		guard active != registeredFling else { return }
		registeredFling = active
		if active {
			UIKitCoverPipeline.beginFling(owner: self)
		} else {
			UIKitCoverPipeline.endFling(owner: self)
		}
	}

	private var targetLandingOffset: CGPoint?
	private var isHorizontalLanding = false

	func willEndDragging(_ scroll: UIScrollView, velocity: CGPoint, target: CGPoint) {
		rampTask?.cancel()
		rampTask = nil
		let horizontal = abs(velocity.x) > abs(velocity.y)
			|| (scroll.contentSize.width > scroll.bounds.width + 1
				&& scroll.contentSize.height <= scroll.bounds.height + 1)
		isHorizontalLanding = horizontal
		targetLandingOffset = target
		let speed = horizontal ? abs(velocity.x) : abs(velocity.y)
		let distance = horizontal
			? abs(target.x - scroll.contentOffset.x)
			: abs(target.y - scroll.contentOffset.y)
		let pageSpan = max(1, horizontal ? scroll.bounds.width : scroll.bounds.height)
		if speed > 1 && distance > pageSpan {
			lookaheadMultiplier = 0
			fastScroll = true
			setFlingActive(true)
		} else if speed > 0.55 {
			lookaheadMultiplier = 1
			fastScroll = false
			setFlingActive(false)
		} else {
			lookaheadMultiplier = 2
			fastScroll = false
			setFlingActive(false)
		}
	}

	func endScrolling() {
		updateLink?.isEnabled = false
		updateLink = nil
		let wasFlinging = fastScroll || registeredFling
		targetLandingOffset = nil
		isHorizontalLanding = false
		fastScroll = false
		setFlingActive(false)
		rampTask?.cancel()
		rampTask = nil
		if wasFlinging {
			lookaheadMultiplier = 1
			rampTask = Task { @MainActor [weak self] in
				do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
				guard let self, !Task.isCancelled, !self.fastScroll else { return }
				self.lookaheadMultiplier = 2
				self.rampTask = nil
			}
		} else {
			lookaheadMultiplier = 2
		}
	}

	func prioritized(_ indexPaths: [IndexPath], in collectionView: UICollectionView) -> [IndexPath] {
		guard isActive, !fastScroll, lookaheadMultiplier > 0,
			  let landing = targetLandingOffset, indexPaths.count > 1 else { return indexPaths }
		if isHorizontalLanding {
			let viewportMid = landing.x + collectionView.bounds.width * 0.5
			let scored: [(IndexPath, CGFloat)] = indexPaths.map { path in
				let midX = collectionView.layoutAttributesForItem(at: path)?.frame.midX ?? .greatestFiniteMagnitude
				return (path, abs(midX - viewportMid))
			}
			return scored.sorted { $0.1 < $1.1 }.map(\.0)
		}
		let viewportMid = landing.y + collectionView.bounds.height * 0.5
		let scored: [(IndexPath, CGFloat)] = indexPaths.map { path in
			let midY = collectionView.layoutAttributesForItem(at: path)?.frame.midY ?? .greatestFiniteMagnitude
			return (path, abs(midY - viewportMid))
		}
		return scored.sorted { $0.1 < $1.1 }.map(\.0)
	}

	func prioritized(_ indexPaths: [IndexPath], in tableView: UITableView) -> [IndexPath] {
		guard isActive, !fastScroll, lookaheadMultiplier > 0,
			  let landing = targetLandingOffset, indexPaths.count > 1 else { return indexPaths }
		let viewportMid = landing.y + tableView.bounds.height * 0.5
		let scored: [(IndexPath, CGFloat)] = indexPaths.map { path in
			guard path.section < tableView.numberOfSections,
				  path.row < tableView.numberOfRows(inSection: path.section) else {
				return (path, .greatestFiniteMagnitude)
			}
			let midY = tableView.rectForRow(at: path).midY
			return (path, abs(midY - viewportMid))
		}
		return scored.sorted { $0.1 < $1.1 }.map(\.0)
	}

	var fastScroll = false {
		didSet { if fastScroll && !oldValue { cancelAll() } }
	}

	static func claimVisible(key: String, view: UIImageView, request: UIKitCoverPipeline.CoverRequest,
							 completion: @escaping (Delivery) -> Void) -> Bool {
		guard let index = jobs.firstIndex(where: { $0.key == key }) else { return false }
		let job = jobs[index]
		guard job.task != nil else {
			jobs.remove(at: index)
			drain()
			return false
		}
		guard job.request.scale == request.scale, job.request.onlyLoadFirstFrame == request.onlyLoadFirstFrame else {
			return false
		}
		let id = ObjectIdentifier(view)
		claims[id] = job
		job.visible[id] = completion
		return true
	}

	static func releaseVisible(_ view: UIImageView) {
		let id = ObjectIdentifier(view)
		guard let job = claims.removeValue(forKey: id) else { return }
		job.visible.removeValue(forKey: id)?(.cancelled)
		drain()
	}

	func prefetch(
		at indexPaths: [IndexPath],
		in collectionView: UICollectionView,
		requestForIndexPath: (IndexPath) -> UIKitCoverPipeline.CoverRequest?
	) {
		guard isActive, !fastScroll, lookaheadMultiplier > 0 else { return }
		let ordered = prioritized(indexPaths, in: collectionView)
		enqueuePrefetch(at: ordered) { requestForIndexPath($0).map { [$0] } ?? [] }
	}

	func prefetch(
		at indexPaths: [IndexPath],
		in collectionView: UICollectionView,
		requestsForIndexPath: (IndexPath) -> [UIKitCoverPipeline.CoverRequest]
	) {
		guard isActive, !fastScroll, lookaheadMultiplier > 0 else { return }
		let ordered = prioritized(indexPaths, in: collectionView)
		enqueuePrefetch(at: ordered, requestsForIndexPath: requestsForIndexPath)
	}

	func prefetch(
		at indexPaths: [IndexPath],
		in tableView: UITableView,
		requestForIndexPath: (IndexPath) -> UIKitCoverPipeline.CoverRequest?
	) {
		guard isActive, !fastScroll, lookaheadMultiplier > 0 else { return }
		let ordered = prioritized(indexPaths, in: tableView)
		enqueuePrefetch(at: ordered) { requestForIndexPath($0).map { [$0] } ?? [] }
	}

	func prefetch(
		at indexPaths: [IndexPath],
		in tableView: UITableView,
		requestsForIndexPath: (IndexPath) -> [UIKitCoverPipeline.CoverRequest]
	) {
		guard isActive, !fastScroll, lookaheadMultiplier > 0 else { return }
		let ordered = prioritized(indexPaths, in: tableView)
		enqueuePrefetch(at: ordered, requestsForIndexPath: requestsForIndexPath)
	}

	private func enqueuePrefetch(
		at indexPaths: [IndexPath],
		requestsForIndexPath: (IndexPath) -> [UIKitCoverPipeline.CoverRequest]
	) {
		guard isActive, !fastScroll, lookaheadMultiplier > 0 else { return }
		_ = Self.monitoring
		let budget = capacityForScene(sceneID)
		guard budget > 0 else { Self.drain(); return }
		let memory = KingfisherManager.shared.cache.memoryStorage
		for path in indexPaths.prefix(max(1, budget * lookaheadMultiplier)) {
			for request in requestsForIndexPath(path) {
				guard let url = request.url else { continue }
				let key = UIKitCoverPipeline.memoryCacheKey(for: url, request: request)
				guard !memory.isCached(forKey: key) else { continue }
				let job: Job
				if let existing = Self.jobs.first(where: { $0.key == key }) {
					guard !existing.interests.contains(where: { $0.owner === self && $0.indexPath == path }) else { continue }
					job = existing
				} else {
					guard Self.jobs.count < Self.queueLimit else { continue }
					job = Job(key: key, url: url, request: request)
					Self.jobs.append(job)
				}
				job.interests.append(Interest(owner: self, indexPath: path))
			}
		}
		Self.drain()
	}

	func cancelPrefetching(at indexPaths: [IndexPath]) {
		guard !indexPaths.isEmpty else { return }
		removeInterest(at: Set(indexPaths))
	}

	func cancelAll() {
		removeInterest(at: nil)
	}

	private func removeInterest(at paths: Set<IndexPath>?) {
		guard !Self.jobs.isEmpty else { return }
		for job in Self.jobs {
			job.interests.removeAll { $0.owner === self && (paths?.contains($0.indexPath) ?? true) }
		}
		Self.drain()
	}

	private static func jobBudget(for job: Job) -> Int {
		var best = 0
		for interest in job.interests {
			guard let owner = interest.owner, owner.isActive, !owner.fastScroll else { continue }
			best = max(best, owner.capacityForScene(owner.sceneID))
		}
		return best
	}

	static func drain() {
		guard !jobs.isEmpty else { return }
		var active = 0
		jobs.removeAll { job in
			job.interests.removeAll { $0.owner == nil }
			if !job.visible.isEmpty {
				active += 1
				return false
			}
			let budget = jobBudget(for: job)
			if budget == 0 || job.interests.isEmpty {
				job.task?.cancel()
				return true
			}
			if job.task != nil {
				if active >= budget {
					job.task?.cancel()
					return true
				}
				active += 1
			}
			return false
		}
		for job in jobs where job.task == nil {
			let budget = jobBudget(for: job)
			guard active < budget else { continue }
			active += 1
			job.task = Task { @MainActor in
				var image: UIImage?
				defer {
					jobs.removeAll { $0 === job }
					for (id, complete) in job.visible where claims[id] === job {
						claims[id] = nil
						complete(image.map(Delivery.loaded) ?? .failed)
					}
					job.visible.removeAll()
					drain()
				}
				guard !Task.isCancelled, !job.visible.isEmpty || job.interests.contains(where: { $0.owner != nil }) else { return }
				image = KingfisherManager.shared.cache.memoryStorage.value(forKey: job.key)
				if image == nil {
					image = try? await KingfisherManager.shared.retrieveImage(with: job.url, options: job.options).image
				}
			}
		}
	}
}

import Foundation
import Kingfisher
import Testing
import UIKit
@testable import SwiftPili

@Suite("Shared native components")
struct SharedNativeComponentTests {
	@MainActor @Test func visiblePrefetchFinishesAfterScrollCancellationAndSkipsReusedView() async throws {
		let owner = UIKitPrefetchCoordinator()
		owner.capacityForScene = { _ in 1 }
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
		let request = UIKitCoverPipeline.CoverRequest(url: url, requestBox: .init(width: 32, height: 32),
													  scale: 2, displayMode: .fill, sourceURL: url.absoluteString)
		let cache = KingfisherManager.shared.cache
		let processor = KingfisherParsedOptionsInfo(UIKitCoverPipeline.options(for: request)).processor.identifier
		let bytes = UIGraphicsImageRenderer(size: .init(width: 160, height: 160)).pngData { context in
			UIColor.green.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
		}
		try await cache.storeToDisk(bytes, forKey: url.cacheKey, processorIdentifier: processor)
		defer { cache.removeImage(forKey: url.cacheKey, processorIdentifier: processor, completionHandler: nil) }
		let path = IndexPath(item: 0, section: 0)
		let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 320, height: 480),
									collectionViewLayout: UICollectionViewFlowLayout())
		owner.prefetch(at: [path], in: list, requestForIndexPath: { _ in request })
		let visible = UIImageView()
		let reused = UIImageView()
		var a: UIKitCoverPipeline.CoverRequest?
		var b: UIKitCoverPipeline.CoverRequest?
		UIKitCoverPipeline.apply(to: visible, request: request, activeRequest: &a)
		UIKitCoverPipeline.apply(to: reused, request: request, activeRequest: &b)
		#expect(visible.kf.taskIdentifier == nil && reused.kf.taskIdentifier == nil)
		owner.cancelPrefetching(at: [path])
		let placeholder = try #require(UIImage(systemName: "play.fill"))
		UIKitCoverPipeline.cancel(on: reused, activeRequest: &b, placeholderImage: placeholder)
		for _ in 0..<100 where visible.image == nil { try await Task.sleep(for: .milliseconds(10)) }
		#expect(visible.image?.cgImage?.width == 64)
		#expect(reused.image === placeholder)
	}

	@MainActor @Test func coverDiskHitUsesSameSizedPixelsAsFreshBytes() throws {
		let request = UIKitCoverPipeline.avatarRequest(urlString: "https://example.com/a.jpg", pointSize: 40, scale: 2)
		let options = KingfisherParsedOptionsInfo(UIKitCoverPipeline.options(for: request))
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let data = UIGraphicsImageRenderer(size: .init(width: 640, height: 320), format: format).jpegData(
			withCompressionQuality: 0.85
		) { context in
			UIColor.red.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
		}
		let first = try #require(options.processor.process(item: .data(data), options: options))
		let bytes = try #require(options.cacheSerializer.data(with: first, original: data))
		#expect(bytes == data)
		let restored = try #require(options.cacheSerializer.image(with: bytes, options: options))
		#expect(restored.cgImage?.width == 80 && restored.cgImage?.height == 40)
		#expect(restored.size == first.size && restored.scale == first.scale)
		#expect(!options.cacheSerializer.originalDataUsed)
	}

	@MainActor
	@Test func sizedCoverKeepsOneDiskEntryWithoutChangingOtherProcessorOptions() throws {
		let box = CGSize(width: 192, height: 108)
		func cachesOriginal(_ source: String) -> Bool {
			let request = UIKitCoverPipeline.request(urlString: source, drawnBox: box, scale: 2)
			return KingfisherParsedOptionsInfo(UIKitCoverPipeline.options(for: request)).cacheOriginalImage
		}
		#expect(!cachesOriginal("https://i0.hdslb.com/bfs/example.jpg"))
		#expect(cachesOriginal("https://example.com/example.jpg"))
		#expect(!cachesOriginal("https://i1.hdslb.com/bfs/another.jpg"))
	}

	@MainActor
	@Test func prefetchYieldsToBufferingAndSystemConstraints() {
		func limit(_ path: MultiConnectionNetworkPath, lowPower: Bool = false,
				   thermal: ProcessInfo.ThermalState = .nominal, buffering: Bool = false) -> Int {
			UIKitPrefetchCoordinator.limit(path: path, lowPower: lowPower, thermal: thermal, buffering: buffering)
		}
		let wifi = MultiConnectionNetworkPath(satisfied: true, wifi: true)
		let mobile = MultiConnectionNetworkPath(satisfied: true, cellular: true)
		#expect(limit(wifi) > limit(mobile) && limit(mobile) > 0)
		#expect(limit(.init(satisfied: true, wifi: true, constrained: true)) == 0)
		#expect(limit(wifi, buffering: true) == 0)
		#expect(limit(wifi, thermal: .serious) == 0)
		#expect(limit(wifi, lowPower: true) == 0)
		#expect(limit(.init()) == 0)
	}

	@Test func linkRunsPreferLongestTokenAndKeepRepeatedLinksDistinct() throws {
		let short = try #require(URL(string: "https://example.com/short"))
		let long = try #require(URL(string: "https://example.com/long"))
		let text = "开头 @作者甲、@作者@作者甲 结尾"
		let cache = EmoteLinkRunCache()
		let runs = cache.runs(text, links: ["@作者": short, "@作者甲": long, "": short])
		#expect(runs.map(\.text) == ["开头 ", "@作者甲", "、", "@作者", "@作者甲", " 结尾"])
		#expect(runs.compactMap(\.url) == [long, short, long])

		let changed = cache.runs(text, links: ["@作者甲": short])
		#expect(changed.map(\.text).joined() == text)
		#expect(changed.compactMap(\.url) == [short, short])
	}

	@MainActor
	@Test func nativeRichTextOnlyLinksTimestampsWhenRequested() throws {
		let text = "片段 1:02:03 和 1:72"
		func render(_ detect: Bool) -> NSAttributedString {
			UIKitDynamicRichTextBuilder.makePlainAttributedString(
				text, baseAttributes: [.foregroundColor: UIColor.label], accent: .systemPink,
				detectTimestamps: detect
			)
		}
		let valid = (text as NSString).range(of: "1:02:03")
		let invalid = (text as NSString).range(of: "1:72")
		let rendered = render(true)
		var range = NSRange()
		let value = rendered.attribute(.link, at: valid.location, effectiveRange: &range)
		let link = try #require(value as? URL)
		#expect(range == valid)
		#expect(EmoteText.seekSeconds(from: link) == 3723)
		#expect(rendered.attribute(.link, at: invalid.location, effectiveRange: nil) == nil)
		#expect(render(false).attribute(.link, at: valid.location, effectiveRange: nil) == nil)
	}

	@MainActor
	@Test func commentStickersUseFontMetricsAndReuseTheFittedImage() {
		let font = UIFont.systemFont(ofSize: 17)
		let side = font.emoteBoxHeight
		#expect(side >= font.ascender - font.descender)
		#expect(side < font.ascender - font.descender + 0.5)
		let center = font.emoteBaselineOffset + side / 2
		#expect(abs(center - (font.ascender + font.descender) / 2) < 0.001)

		let source = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { context in
			UIColor.red.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
		}
		let fitted = source.fittedInCommentEmoteBox(side: 24)
		#expect(fitted.size == CGSize(width: 24, height: 24))
		#expect(fitted.scale == source.scale)
		#expect(source.fittedInCommentEmoteBox(side: 24) === fitted)
		#expect(source.fittedInCommentEmoteBox(side: .nan) === source)
	}

	private let cover = "//i0.hdslb.com/bfs/archive/poster.jpg"

	@MainActor
	@Test func offlineGridReusesOnlineGeometryAndRejectsLegacyRemoteCovers() throws {
		let width: CGFloat = 156
		let presentation = CoverPresentation(aspect: .fourByThree, display: .entire)
		let cell = UIKitGridVideoCell(frame: CGRect(x: 0, y: 0, width: width, height: 290))
		let online = UIKitGridVideoCell.Model(
			title: "Video", sources: .absent, duration: 183, ownerName: "Creator", viewCount: 42,
			columnWidth: width, coverPresentation: presentation
		)
		cell.configure(online)
		cell.layoutIfNeeded()
		let box = try #require(cell.zoomCoverView as? UIKitCoverBoxView)
		let coverFrame = box.frame
		let onlineLabel = try #require(cell.accessibilityLabel)
		let offline = OfflineDiscoveryItem(
			id: "video", title: online.title, subtitle: online.ownerName, durationSeconds: online.duration,
			fileSizeBytes: 3_000_000, coverURL: "https://example.com/\(UUID()).jpg", quality: "1080P", progress: 0.5
		)
		cell.configure(offline: offline, columnWidth: width, coverPresentation: presentation)
		cell.layoutIfNeeded()
		#expect(box.frame == coverFrame && coverFrame.height == presentation.size(width: width).height)
		#expect(box.imageView.contentMode == .scaleAspectFit)
		#expect(box.imageView.kf.taskIdentifier == nil)
		let progress = try #require(box.subviews.compactMap { $0 as? UIKitWatchProgressBar }.first)
		#expect(!progress.isHidden && progress.frame.width == width)
		let offlineLabel = try #require(cell.accessibilityLabel)
		let watched = try #require(UIKitWatchProgressBar.spokenProgress(0.5))
		#expect(offlineLabel.contains("1080P") && offlineLabel.contains(watched))
		#expect(offlineLabel.contains(DownloadsView.byteString(offline.fileSizeBytes)))
		#expect(offlineLabel.contains(FormatUtils.duration(183)))
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("Cover \(UUID()).jpg")
		let request = UIKitCoverPipeline.request(
			sources: .officialWidescreen(url.absoluteString), drawnBox: presentation.size(width: width),
			presentation: presentation, scale: cell.traitCollection.displayScale
		)
		let cache = KingfisherManager.shared.cache
		let key = UIKitCoverPipeline.memoryCacheKey(for: url, request: request)
		let image = try #require(UIImage(systemName: "play.fill"))
		cache.store(image, forKey: key, toDisk: false, completionHandler: nil)
		defer { cache.removeImage(forKey: key, fromDisk: false) }
		let local = OfflineDiscoveryItem(
			id: "local", title: online.title, subtitle: online.ownerName, durationSeconds: 0,
			fileSizeBytes: 0, coverURL: url.absoluteString
		)
		cell.configure(offline: local, columnWidth: width, coverPresentation: presentation)
		#expect(box.imageView.image === image && progress.isHidden)
		cell.configure(online)
		#expect(box.imageView.image == nil && cell.accessibilityLabel == onlineLabel)
		cell.configure(offline: offline, columnWidth: width, coverPresentation: presentation)
		cell.prepareForReuse()
		#expect(progress.isHidden && box.imageView.image == nil)
	}

	@MainActor
	@Test func synchronousCoverReplacementRetiresPreviousRequest() async throws {
		let view = UIImageView()
		let renderer = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
		let red = renderer.image { context in
			UIColor.red.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
		}
		let previous = renderer.pngData { context in
			UIColor.blue.setFill()
			context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
		}
		let provider = RawImageDataProvider(data: previous, cacheKey: UUID().uuidString)
		let newRequest = UIKitCoverPipeline.avatarRequest(
			urlString: "https://example.com/\(UUID()).jpg", pointSize: 40, scale: 2
		)
		let url = try #require(newRequest.url)
		let key = UIKitCoverPipeline.memoryCacheKey(for: url, request: newRequest)
		let cache = KingfisherManager.shared.cache
		cache.store(red, forKey: key, toDisk: false, completionHandler: nil)
		defer {
			cache.removeImage(forKey: key, fromDisk: false)
			cache.removeImage(forKey: provider.cacheKey, fromDisk: false)
		}
		var active: UIKitCoverPipeline.CoverRequest?
		await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
			view.kf.setImage(with: provider, options: [.forceRefresh, .cacheMemoryOnly]) { result in
				if case .failure(let error) = result {
					#expect(error.isNotCurrentTask)
				} else {
					Issue.record("An obsolete request was allowed to display its image")
				}
				done.resume()
			}
			#expect(view.kf.taskIdentifier != nil)
			UIKitCoverPipeline.apply(to: view, request: newRequest, activeRequest: &active)
			#expect(view.kf.taskIdentifier == nil)
		}
		#expect(view.image === red)
		let empty = UIKitCoverPipeline.avatarRequest(urlString: nil, pointSize: 40, scale: 2)
		view.kf.setImage(with: provider, options: [.forceRefresh, .cacheMemoryOnly])
		UIKitCoverPipeline.apply(to: view, request: empty, activeRequest: &active, placeholderImage: red)
		#expect(view.kf.taskIdentifier == nil && view.image === red && active == empty)
		view.kf.setImage(with: provider, options: [.forceRefresh, .cacheMemoryOnly])
		UIKitCoverPipeline.cancel(on: view, activeRequest: &active)
		#expect(view.kf.taskIdentifier == nil && view.image == nil && active == nil)
	}

	@Test func malformedCoverGeometryNeverCreatesAnImageTask() {
		for value: CGFloat in [.nan, .infinity, .greatestFiniteMagnitude] {
			let request = UIKitCoverPipeline.request(
				urlString: cover, drawnBox: CGSize(width: value, height: 100), scale: value
			)
			#expect(request.url == nil && request.requestBox == .zero && request.scale == 1)
			let avatar = UIKitCoverPipeline.avatarRequest(urlString: cover, pointSize: value, scale: value)
			#expect(avatar.url == nil && avatar.requestBox == .zero && avatar.scale == 1)
		}
	}

	@Test func coverRequestsMatchNativeFeedGeometryAndCacheURLs() {
		let drawn = CGSize(width: 181.4, height: 102.2)
		for mode in CoverDisplayMode.allCases {
			let request = UIKitCoverPipeline.coverRequest(
				urlString: cover, drawnBox: drawn, requestSize: nil, displayMode: mode,
				requestsServerCrop: false, headroom: .officialCoverAspects, scale: 3
			)
			let feed = UIKitCoverPipeline.request(
				sources: .officialWidescreen(cover), drawnBox: drawn,
				presentation: CoverPresentation(aspect: .sixteenByNine, display: mode), scale: 3
			)
			#expect(request == feed)
			#expect(request.onlyLoadFirstFrame)
			#expect(request.url != nil)
			#expect(request.contentMode == (mode == .fill ? .scaleAspectFill : .scaleAspectFit))
		}
	}

	@Test func serverCropUsesDrawnAspectRatherThanSquareDownloadBudget() {
		let request = UIKitCoverPipeline.coverRequest(
			urlString: cover, drawnBox: CGSize(width: 160, height: 90),
			requestSize: CGSize(width: 144, height: 144), displayMode: .fill,
			requestsServerCrop: true, headroom: .officialCoverAspects, scale: 2
		)
		#expect(request.requestBox == CGSize(width: 256, height: 144))
		#expect(request.onlyLoadFirstFrame)
		#expect(request.url?.absoluteString == "https://i0.hdslb.com/bfs/archive/poster.jpg@512w_288h_1c.webp")
	}

	@Test func unmeasuredCoverDoesNotStartARequest() {
		let request = UIKitCoverPipeline.coverRequest(
			urlString: cover, drawnBox: .zero, requestSize: CGSize(width: CGFloat.infinity, height: 90),
			displayMode: .entire, requestsServerCrop: false, headroom: .none, scale: .nan
		)
		#expect(request.url == nil)
		#expect(request.requestBox == .zero)
		#expect(request.scale == 1)
	}

	@MainActor @Test func visibleCoverLoadsImmediatelyDuringFastScrollWithoutBlankCellDeferral() {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
		let scroll = UIScrollView(frame: window.bounds)
		window.addSubview(scroll)
		let coordinator = UIKitPrefetchCoordinator()
		coordinator.willEndDragging(scroll, velocity: .init(x: 0, y: 2), target: .init(x: 0, y: 1200))
		let boxes = (0..<4).map { _ in UIKitCoverBoxView(frame: .init(x: 0, y: 0, width: 60, height: 60)) }
		defer {
			coordinator.endScrolling()
			for box in boxes { box.resetCover() }
		}
		for box in boxes {
			scroll.addSubview(box)
			let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
			box.setCover(request: UIKitCoverPipeline.avatarRequest(urlString: file.absoluteString, pointSize: 60, scale: 2))
		}
		#expect(boxes.allSatisfy { $0.imageView.kf.taskIdentifier != nil })
		boxes[3].resetCover()
		#expect(boxes[3].imageView.kf.taskIdentifier == nil)
	}

	@MainActor @Test func fastCoverSerializerUsesRawBytesAndOriginalCacheRuleIsStrict() {
		#expect(FastCoverCacheSerializer.shared.originalDataUsed)
		#expect(FastCoverCacheSerializer.shared.producesDecodableImageData)

		let unresizedURL = "https://i0.hdslb.com/bfs/archive/new_cover.webp"
		let unresized = UIKitCoverPipeline.CoverRequest(
			url: URL(string: unresizedURL),
			requestBox: CGSize(width: 240, height: 135),
			scale: 2,
			displayMode: .fill,
			sourceURL: unresizedURL
		)
		let resizedURL = "https://i0.hdslb.com/bfs/archive/cover.jpg@512w_288h_1c.webp"
		let resized = UIKitCoverPipeline.CoverRequest(
			url: URL(string: resizedURL),
			requestBox: CGSize(width: 240, height: 135),
			scale: 2,
			displayMode: .fill,
			sourceURL: resizedURL
		)
		let hasCacheOriginal: (UIKitCoverPipeline.CoverRequest) -> Bool = { req in
			UIKitCoverPipeline.options(for: req).contains { option in
				if case .cacheOriginalImage = option { return true }
				return false
			}
		}
		#expect(hasCacheOriginal(unresized))
		#expect(!hasCacheOriginal(resized))
	}

	@MainActor @Test func prefetchLookaheadNarrowsWithScrollVelocityAndRampsSmoothlyOnSettle() async {
		let coordinator = UIKitPrefetchCoordinator()
		let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
		scroll.contentOffset = .zero

		coordinator.willEndDragging(scroll, velocity: CGPoint(x: 0, y: 0.3), target: CGPoint(x: 0, y: 120))
		#expect(coordinator.lookaheadMultiplier == 2 && !coordinator.fastScroll)

		coordinator.willEndDragging(scroll, velocity: CGPoint(x: 0, y: 0.7), target: CGPoint(x: 0, y: 400))
		#expect(coordinator.lookaheadMultiplier == 1 && !coordinator.fastScroll)

		coordinator.willEndDragging(scroll, velocity: CGPoint(x: 0, y: 1.5), target: CGPoint(x: 0, y: 1200))
		#expect(coordinator.lookaheadMultiplier == 0 && coordinator.fastScroll && UIKitCoverPipeline.isFlinging)

		coordinator.endScrolling()
		#expect(!coordinator.fastScroll && !UIKitCoverPipeline.isFlinging)
		#expect(coordinator.lookaheadMultiplier == 1)
		try? await Task.sleep(for: .milliseconds(160))
		#expect(coordinator.lookaheadMultiplier == 2)
	}

	@MainActor @Test func sustainedRenderingPressureDowngradesAndRecoversWithHysteresis() async {
		let state = AppMotionPressureState(recoveryDelay: .milliseconds(40), observeSystem: false)
		state.update(lowPower: false, thermal: .nominal)
		#expect(state.permitsOptionalEffects && !state.hasSustainedRenderingPressure)

		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 10.0)
		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 10.3)
		#expect(state.permitsOptionalEffects)

		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 10.6)
		#expect(!state.permitsOptionalEffects && state.hasSustainedRenderingPressure)

		try? await Task.sleep(for: .milliseconds(80))
		#expect(state.permitsOptionalEffects && !state.hasSustainedRenderingPressure)
	}

	@MainActor @Test func dynamicSourceContentViewCreatesOptionalSubviewsLazilyAndTrimsHiddenOnes() {
		let view = UIKitDynamicSourceContentView()
		#expect(view.mountedOptionalSubviewCount == 0)

		let items = PerformanceFixture.makeDynamicsItems(count: 2)
		view.configure(owner: items[0], quoted: false, expanded: false, availableWidth: 340, actions: .init())
		#expect(view.mountedOptionalSubviewCount == 1)

		view.prepareForReuse()
		view.trimUnusedSubtrees()
		#expect(view.mountedOptionalSubviewCount == 0)
	}

	@MainActor @Test func performanceFixtureProvidesDeterministicDynamicsAndComments() {
		let dynamics = PerformanceFixture.makeDynamicsItems(count: 4)
		#expect(dynamics.count == 4 && dynamics[0].idStr == "fixture-dyn-1")
		let comments = PerformanceFixture.makeCommentItems(count: 5)
		#expect(comments.count == 5 && comments[0].rpid == 800_001)
	}

	@MainActor @Test func motionPressureStopsActiveSkeletonPulseAndRecoversWithHysteresis() async {
		let state = AppMotionPressureState(recoveryDelay: .milliseconds(40), observeSystem: false)
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
		window.isHidden = false
		let view = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
		window.addSubview(view)

		state.update(lowPower: false, thermal: .nominal)
		state.attachPulse(to: view, key: "testPulse", from: 0.85, to: 0.45, duration: 0.9, fallbackAlpha: 0.85)
		if !UIAccessibility.isReduceMotionEnabled {
			#expect(view.layer.animation(forKey: "testPulse") != nil)
		}

		state.update(lowPower: true, thermal: .nominal)
		#expect(!state.permitsOptionalEffects)
		#expect(view.layer.animation(forKey: "testPulse") == nil)
		#expect(abs(view.alpha - 0.85) < 0.01)

		state.update(lowPower: false, thermal: .nominal)
		#expect(!state.permitsOptionalEffects)
		try? await Task.sleep(for: .milliseconds(80))
		#expect(state.permitsOptionalEffects)
		if !UIAccessibility.isReduceMotionEnabled {
			#expect(view.layer.animation(forKey: "testPulse") != nil)
		}
		state.detachPulse(from: view, key: "testPulse", resetAlpha: 1.0)
		#expect(view.layer.animation(forKey: "testPulse") == nil && abs(view.alpha - 1.0) < 0.01)
		window.isHidden = true
	}

	@MainActor @Test func aiFilterInteractionDeferralBalancesNestedCallers() {
		let engine = CommentAIFilterEngine.shared
		let initial = engine.isDeferringOptionalWork
		engine.beginInteractionDeferral()
		engine.beginInteractionDeferral()
		#expect(engine.isDeferringOptionalWork)
		engine.endInteractionDeferral()
		#expect(engine.isDeferringOptionalWork)
		engine.endInteractionDeferral()
		#expect(engine.isDeferringOptionalWork == initial)
	}

	@MainActor @Test func performanceFixtureSeedsDeterministicHomeFeedWithLocalCovers() async {
		let model = PerformanceFixture.makeHomeViewModel()
		await model.loadInitialRecommendedIfNeeded()
		#expect(model.recommendedItems.count >= 18)
		let first = model.recommendedItems[0]
		#expect(first.bvid == PerformanceFixture.bvid(for: 1))
		#expect(first.bvid?.bvIDs == [PerformanceFixture.bvid(for: 1)])
		#expect(first.pic.hasPrefix("file://"))
		let url = URL(string: first.pic)
		#expect(url.map { FileManager.default.fileExists(atPath: $0.path) } == true)
	}

	@MainActor @Test func motionPressurePausesInBackgroundAndRespectsDualPressureHysteresis() async {
		let state = AppMotionPressureState(recoveryDelay: .milliseconds(90), observeSystem: false)
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
		window.isHidden = false
		let view = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
		window.addSubview(view)

		state.update(lowPower: false, thermal: .nominal)
		state.attachPulse(to: view, key: "bgPulse", from: 0.85, to: 0.45, duration: 0.9, fallbackAlpha: 0.85)
		if !UIAccessibility.isReduceMotionEnabled {
			#expect(view.layer.animation(forKey: "bgPulse") != nil)
		}

		state.setBackgrounded(true)
		#expect(view.layer.animation(forKey: "bgPulse") == nil)
		state.setBackgrounded(false)
		if !UIAccessibility.isReduceMotionEnabled {
			#expect(view.layer.animation(forKey: "bgPulse") != nil)
		}

		// Engage both system pressure and rendering pressure, then clear system pressure late.
		state.update(lowPower: true, thermal: .nominal)
		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 1.0)
		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 1.2)
		state.recordFrameDuration(0.050, expectedInterval: 1.0 / 60.0, now: 1.4)
		try? await Task.sleep(for: .milliseconds(55))
		state.update(lowPower: false, thermal: .nominal)
		// Rendering pressure expires ~35ms later, but system pressure still needs ~55ms more hysteresis.
		try? await Task.sleep(for: .milliseconds(50))
		#expect(!state.hasSustainedRenderingPressure && !state.permitsOptionalEffects)
		try? await Task.sleep(for: .milliseconds(90))
		#expect(state.permitsOptionalEffects)

		state.detachPulse(from: view, key: "bgPulse", resetAlpha: 1.0)
		window.isHidden = true
	}

	@MainActor @Test func favoritesCollectionViewDeduplicatesDuplicateIDsInTailAppend() {
		let controller = FavoritesCollectionViewController()
		controller.loadViewIfNeeded()
		let f1 = FavoriteFolderResult.FavoriteFolder(id: 101, title: "A", mediaCount: 1, attr: 0, mid: 1)
		let f2 = FavoriteFolderResult.FavoriteFolder(id: 102, title: "B", mediaCount: 2, attr: 0, mid: 1)
		func makeConfig(_ rows: [FavoriteFolderRowData]) -> FavoritesCollectionConfig {
			FavoritesCollectionConfig(
				rows: rows, placeholderCount: 0, placeholderLabel: "", isMutating: false,
				previewGeneration: 1, coverPresentation: CoverPresentationStore.shared.presentation,
				onNeedPreview: { _ in }, onRetryPreview: nil, onNearEnd: nil,
				onOpenFolder: { _ in }, onSelectVideo: { _ in },
				onRequestEdit: nil, onRequestUnsubscribe: nil, onRequestDelete: { _ in }
			)
		}
		controller.update(makeConfig([FavoriteFolderRowData(folder: f1, previews: [], isPreviewLoaded: true)]))
		controller.update(makeConfig([
			FavoriteFolderRowData(folder: f1, previews: [], isPreviewLoaded: true),
			FavoriteFolderRowData(folder: f2, previews: [], isPreviewLoaded: true),
			FavoriteFolderRowData(folder: f2, previews: [], isPreviewLoaded: true),
		]))
		#expect(controller.collectionView.numberOfItems(inSection: 0) == 2)
		controller.tearDown()
	}

	@MainActor @Test func coverBoxAndDrawGridAvoidParentOffscreenClipping() {
		let cover = UIKitCoverBoxView(frame: CGRect(x: 0, y: 0, width: 160, height: 90))
		cover.configureStyle(cornerRadius: 10, scrim: .cardBottom, showsBorder: true)
		cover.layoutIfNeeded()
		#expect(!cover.clipsToBounds)
		#expect(cover.layer.cornerRadius == 0)
		#expect(cover.imageView.clipsToBounds)
		#expect(cover.imageView.layer.cornerRadius == 10)
		#expect(cover.cornerRadius == 10)

		let grid = UIKitDynamicDrawGridView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
		let url = URL(string: "https://i0.hdslb.com/bfs/archive/test.jpg")!
		grid.configure(
			items: [
				.init(url: url, pixelSize: CGSize(width: 400, height: 400)),
				.init(url: url, pixelSize: CGSize(width: 400, height: 400)),
			],
			availableWidth: 320
		)
		let visibleTiles = grid.subviews.filter { !$0.isHidden }
		#expect(visibleTiles.count == 2)
		for tile in visibleTiles {
			#expect(!tile.clipsToBounds)
			let imageView = tile.subviews.compactMap { $0 as? UIImageView }.first { $0.clipsToBounds }
			#expect(imageView != nil)
			#expect((imageView?.layer.cornerRadius ?? 0) > 0)
		}
	}

	@MainActor @Test func coverPipelineNeverDowngradesZeroDisplayScaleTo1x() {
		UIKitCoverPipeline.recordDefaultDisplayScale(3)
		#expect(UIKitCoverPipeline.validScale(0) == 3)
		let req = UIKitCoverPipeline.avatarRequest(
			urlString: "https://i0.hdslb.com/bfs/face/test.jpg",
			pointSize: 36,
			scale: 0
		)
		#expect(req.scale == 3)
		#expect(req.url?.absoluteString.contains("108w_108h") == true)
	}

	@MainActor @Test func articleBlocksReuseExistingViewsInPlace() throws {
		let style = ArticleReaderPreferences.shared.snapshot
		let p1 = ArticleBlock.paragraph(AttributedString("First paragraph"))
		let p2 = ArticleBlock.paragraph(AttributedString("Second paragraph"))
		let view = ArticleBlockView.makeNativeView(block: p1, typography: style, openURL: { _ in }, openImage: {})
		#expect(view is ArticleTextView)
		#expect(ArticleBlockView.updateNativeView(view, block: p2, typography: style, openURL: { _ in }, openImage: {}))
		#expect((view as? ArticleTextView)?.attributedText.string == "Second paragraph")

		let pic1 = try #require(ArticlePicture(source: "https://i0.hdslb.com/bfs/article/a.jpg", width: 800, height: 400))
		let pic2 = try #require(ArticlePicture(source: "https://i0.hdslb.com/bfs/article/b.jpg", width: 400, height: 400))
		let imgView = ArticleBlockView.makeNativeView(block: .image(pic1), typography: style, openURL: { _ in }, openImage: {})
		#expect(imgView is NativeArticleImage)
		#expect(!imgView.clipsToBounds)
		#expect(ArticleBlockView.updateNativeView(imgView, block: .image(pic2), typography: style, openURL: { _ in }, openImage: {}))
		let prefetch = try #require(NativeArticleImage.prefetchRequest(for: pic2, width: 320, scale: 3))
		#expect(prefetch.url != nil && prefetch.scale == 3)
	}

	@MainActor @Test func liveChatImmersiveAvoidsFullTableLayerMask() {
		let vc = LiveChatTableViewController(mode: .immersive)
		vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
		vc.view.layoutIfNeeded()
		#expect(vc.view.layer.mask == nil)
		for sub in vc.view.subviews {
			#expect(sub.layer.mask == nil)
		}
	}

	@MainActor @Test func textSelectionSheetAndPaddedContextPreviewDoNotClipText() throws {
		let sample = "Line 1: SwiftPili\nLine 2: 自由选择复制测试"
		let sheet = TextSelectionCopySheet(text: sample)
		sheet.loadViewIfNeeded()
		#expect(sheet.textView.text == sample)
		#expect(!sheet.textView.isEditable)
		#expect(sheet.textView.isSelectable)
		#expect(sheet.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "textSelectionCopySheet.copyAll")

		let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
		let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		window.isHidden = false
		defer { window.isHidden = true }
		let host = UIView(frame: window.bounds)
		window.addSubview(host)
		let label = UILabel(frame: CGRect(x: 16, y: 100, width: 260, height: 44))
		label.text = sample
		label.numberOfLines = 0
		host.addSubview(label)
		window.layoutIfNeeded()

		let actions = TextCopyMenu.actions(text: sample, sourceView: label)
		#expect(actions.map(\.title) == [String(localized: "Copy All"), String(localized: "Select Text")])

		let preview = try #require(TextContextMenuPreview.makePreview(for: label))
		#expect(preview.view.bounds.width > label.bounds.width)
		#expect(preview.view.bounds.height > label.bounds.height)
		#expect(preview.parameters.visiblePath != nil)
		let snapshot = try #require(preview.view.subviews.first)
		#expect(snapshot.frame.minX >= 6)
		#expect(snapshot.frame.minY >= TextContextMenuPreview.padding.top)
	}
}

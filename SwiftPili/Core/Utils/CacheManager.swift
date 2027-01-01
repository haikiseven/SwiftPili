import Foundation
import Kingfisher
import os
import UIKit

enum CacheManager {
	static let sizeLimitKey = "cache_size_limit_mb"
	static let sizeLimitChoices = [100, 250, 500, 1024, 0]

	static var sizeLimitMB: Int {
		normalizedSizeLimitMB(UserDefaults.standard.object(forKey: sizeLimitKey) as? Int)
	}

	static func normalizedSizeLimitMB(_ limit: Int?) -> Int {
		guard let limit, sizeLimitChoices.contains(limit) else { return 500 }
		return limit
	}

	static func apply() {
		let mb = sizeLimitMB
		ImageCache.default.diskStorage.config.sizeLimit = mb == 0 ? 0 : UInt(mb) * 1024 * 1024
		ImageCache.default.memoryStorage.config.totalCostLimit = 120 * 1024 * 1024

		let transition = ImagePipelinePolicy.fadeSeconds(reduceMotion: false)
			.map { ImageTransition.fade($0) } ?? ImageTransition.none
		KingfisherManager.shared.defaultOptions = [
			.transition(transition),
			.cacheSerializer(FastCoverCacheSerializer.shared),
			.diskCacheAccessExtendingExpiration(.none),
			.retryStrategy(DelayRetryStrategy(maxRetryCount: 2, retryInterval: .seconds(1))),
		]

		if ImagePipelinePolicy.usesAsyncCacheTypeCheck {
			KingfisherManager.shared.defaultOptions.append(.asyncCacheTypeCheck)
		}

		if Thread.isMainThread {
			MainActor.assumeIsolated {
				UIKitCoverPipeline.invalidateOptionsCache()
			}
		} else {
			Task { @MainActor in
				UIKitCoverPipeline.invalidateOptionsCache()
			}
		}

		let downloaderConfig = ImageDownloader.default.sessionConfiguration
		downloaderConfig.httpAdditionalHeaders = BiliAPIClient.defaultImageHeaders
		ImageDownloader.default.sessionConfiguration = downloaderConfig
		ImageDownloader.default.downloadTimeout = 8
	}

	static func cleanExpiredDiskCache() {
		ImageCache.default.cleanExpiredDiskCache()
	}

	private static let cleanupTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

	static func cancelDeferredDiskCleanup() {
		cleanupTaskLock.withLock { task in
			task?.cancel()
			task = nil
		}
	}

	static func scheduleDeferredDiskCleanup(delay: Duration = .seconds(10)) {
		let task = Task.detached(priority: .background) {
			do {
				try await Task.sleep(for: delay)
			} catch {
				return
			}
			guard !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
			let isActive = await MainActor.run { UIApplication.shared.applicationState == .active }
			guard isActive, !Task.isCancelled else { return }
			cleanExpiredDiskCache()
		}
		cleanupTaskLock.withLock { current in
			current?.cancel()
			current = task
		}
	}

	static func performLaunchCleanup() {
		apply()
		scheduleDeferredDiskCleanup()
	}

	static func currentDiskUsage() async -> UInt {
		await withCheckedContinuation { continuation in
			ImageCache.default.calculateDiskStorageSize { result in
				continuation.resume(returning: (try? result.get()) ?? 0)
			}
		}
	}

	static func clearAll() async {
		cancelDeferredDiskCleanup()
		ImageCache.default.clearMemoryCache()
		await withCheckedContinuation { continuation in
			ImageCache.default.clearDiskCache {
				continuation.resume()
			}
		}
		URLCache.shared.removeAllCachedResponses()
		HomeFeedSnapshotStore.shared.clear()
		await SmartCDNSelector.shared.invalidateCache(reason: "manual Clear Cache")
	}

	private nonisolated(unsafe) static let byteFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		return formatter
	}()

	static func format(_ bytes: UInt) -> String {
		byteFormatter.string(fromByteCount: Int64(clamping: bytes))
	}
}

struct FastCoverCacheSerializer: CacheSerializer {
	static let shared = FastCoverCacheSerializer()

	var originalDataUsed: Bool { true }
	var producesDecodableImageData: Bool { true }

	func data(with image: KFCrossPlatformImage, original: Data?) -> Data? {
		// Cache the already resized CDN bytes as they are; re-encoding them while scrolling costs CPU.
		if let original, !original.isEmpty {
			return original
		}
		return nil
	}

	func image(with data: Data, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
		DefaultCacheSerializer.default.image(with: data, options: options)
	}
}

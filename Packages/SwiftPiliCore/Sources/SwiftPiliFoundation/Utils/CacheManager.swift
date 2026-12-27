import Foundation
import os

public enum CacheManager {
	public struct ImageCacheHandlers: Sendable {
		public var applyPolicy: @Sendable (
			_ sizeLimitMB: Int,
			_ fadeSeconds: Double?,
			_ usesAsyncCacheTypeCheck: Bool,
			_ defaultImageHeaders: [String: String]
		) -> Void
		public var cleanExpiredDiskCache: @Sendable () -> Void
		public var currentDiskUsage: @Sendable () async -> UInt
		public var clearImageCache: @Sendable () async -> Void

		public init(
			applyPolicy: @escaping @Sendable (
				_ sizeLimitMB: Int,
				_ fadeSeconds: Double?,
				_ usesAsyncCacheTypeCheck: Bool,
				_ defaultImageHeaders: [String: String]
			) -> Void,
			cleanExpiredDiskCache: @escaping @Sendable () -> Void,
			currentDiskUsage: @escaping @Sendable () async -> UInt,
			clearImageCache: @escaping @Sendable () async -> Void
		) {
			self.applyPolicy = applyPolicy
			self.cleanExpiredDiskCache = cleanExpiredDiskCache
			self.currentDiskUsage = currentDiskUsage
			self.clearImageCache = clearImageCache
		}
	}

	private struct HookState: Sendable {
		var imageHandlers: ImageCacheHandlers?
		var additionalClearHandlers: [@Sendable () async -> Void] = []
	}

	private static let hooks = OSAllocatedUnfairLock(initialState: HookState())

	public static let sizeLimitKey = "cache_size_limit_mb"
	public static let sizeLimitChoices = [100, 250, 500, 1024, 0]

	public static var sizeLimitMB: Int {
		normalizedSizeLimitMB(UserDefaults.standard.object(forKey: sizeLimitKey) as? Int)
	}

	public static func normalizedSizeLimitMB(_ limit: Int?) -> Int {
		guard let limit, sizeLimitChoices.contains(limit) else { return 500 }
		return limit
	}

	public static func registerImageCacheHandlers(_ handlers: ImageCacheHandlers?) {
		hooks.withLock { $0.imageHandlers = handlers }
	}

	public static func registerAdditionalClearHandler(_ handler: @escaping @Sendable () async -> Void) {
		hooks.withLock { $0.additionalClearHandlers.append(handler) }
	}

	public static func apply() {
		let mb = sizeLimitMB
		let fadeSeconds = ImagePipelinePolicy.fadeSeconds(reduceMotion: false)
		let asyncCheck = ImagePipelinePolicy.usesAsyncCacheTypeCheck
		let headers = BiliAPIClient.defaultImageHeaders
		let handlers = hooks.withLock { $0.imageHandlers }
		handlers?.applyPolicy(mb, fadeSeconds, asyncCheck, headers)
	}

	public static func cleanExpiredDiskCache() {
		let handlers = hooks.withLock { $0.imageHandlers }
		handlers?.cleanExpiredDiskCache()
	}

	public static func performLaunchCleanup() {
		apply()
		cleanExpiredDiskCache()
	}

	public static func currentDiskUsage() async -> UInt {
		let handlers = hooks.withLock { $0.imageHandlers }
		guard let handlers else { return 0 }
		return await handlers.currentDiskUsage()
	}

	public static func clearAll() async {
		let state = hooks.withLock { $0 }
		if let handlers = state.imageHandlers {
			await handlers.clearImageCache()
		}
		URLCache.shared.removeAllCachedResponses()
		for clear in state.additionalClearHandlers {
			await clear()
		}
		await SmartCDNSelector.shared.invalidateCache(reason: "manual Clear Cache")
	}

	private nonisolated(unsafe) static let byteFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		return formatter
	}()

	public static func format(_ bytes: UInt) -> String {
		byteFormatter.string(fromByteCount: Int64(clamping: bytes))
	}
}

import CoreGraphics
import Foundation
import Kingfisher
import UIKit

struct CommentAIAvatarBlueResult: Equatable, Sendable {
	enum Tier: Equatable, Sendable {
		case none
		case moderate
		case strong
	}

	let totalBlueRatio: Double
	let chromaticBlueRatio: Double
	let tier: Tier
}

enum CommentAIAvatarAnalyzer {
	private static let sampleSize = 32

	static func normalizedCacheKey(for urlString: String) -> String {
		let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return "" }
		return trimmed.httpsURL
	}

	static func analyze(urlString: String) async -> CommentAIAvatarBlueResult? {
		let key = normalizedCacheKey(for: urlString)
		guard !key.isEmpty else { return nil }
		guard !Task.isCancelled else { return nil }

		guard let cgImage = await loadCGImage(for: key) else { return nil }
		guard !Task.isCancelled else { return nil }

		return await Task.detached(priority: .utility) {
			classifyWhaleBlue(cgImage: cgImage)
		}.value
	}

	@MainActor
	private final class FetchBox {
		var continuation: CheckedContinuation<CGImage?, Never>?
		var downloadTask: DownloadTask?

		func resume(with image: CGImage?) {
			guard let continuation else { return }
			self.continuation = nil
			downloadTask = nil
			continuation.resume(returning: image)
		}

		func cancel() {
			downloadTask?.cancel()
			downloadTask = nil
			resume(with: nil)
		}
	}

	@MainActor
	private static func loadCGImage(for key: String) async -> CGImage? {
		// Same URL and processor options as NativeCommentRow so this reuses the decoded avatar cache.
		let request = UIKitCoverPipeline.avatarRequest(
			urlString: key,
			pointSize: CommentRowView.defaultAvatarSize,
			scale: UIKitCoverPipeline.resolvedDisplayScale()
		)
		guard let url = request.url else { return nil }
		let memoryKey = UIKitCoverPipeline.memoryCacheKey(for: url, request: request)
		if let cached = KingfisherManager.shared.cache.memoryStorage.value(forKey: memoryKey)?.cgImage {
			return cached
		}

		var options = UIKitCoverPipeline.options(for: request)
		if ProcessInfo.processInfo.isLowPowerModeEnabled {
			// Avoid extra radio wakeups under Low Power Mode; use disk/memory cache only.
			options.append(.onlyFromCache)
		}

		let box = FetchBox()
		return await withTaskCancellationHandler {
			await withCheckedContinuation { continuation in
				if Task.isCancelled {
					continuation.resume(returning: nil)
					return
				}
				box.continuation = continuation
				box.downloadTask = KingfisherManager.shared.retrieveImage(with: url, options: options) { result in
					let image: CGImage?
					switch result {
					case .success(let value): image = value.image.cgImage
					case .failure: image = nil
					}
					Task { @MainActor in
						box.resume(with: image)
					}
				}
			}
		} onCancel: {
			Task { @MainActor in
				box.cancel()
			}
		}
	}

	static func classifyWhaleBlue(cgImage: CGImage) -> CommentAIAvatarBlueResult {
		guard let pixels = renderSampleRGBA(cgImage: cgImage) else {
			return CommentAIAvatarBlueResult(totalBlueRatio: 0, chromaticBlueRatio: 0, tier: .none)
		}
		let counts = countBluePixels(in: pixels)
		guard counts.visible > 0 else {
			return CommentAIAvatarBlueResult(totalBlueRatio: 0, chromaticBlueRatio: 0, tier: .none)
		}

		let visible = Double(counts.visible)
		let totalRatio = Double(counts.whaleBlue) / visible
		let chromaticRatio = counts.chromatic > 0
			? Double(counts.whaleBlue) / Double(counts.chromatic)
			: 0.0
		let lightNeutralRatio = Double(counts.lightNeutral) / visible

		let tier: CommentAIAvatarBlueResult.Tier
		if (totalRatio >= 0.22 && chromaticRatio >= 0.72 && lightNeutralRatio >= 0.22)
			|| (totalRatio >= 0.42 && chromaticRatio >= 0.72) {
			tier = .strong
		} else if totalRatio >= 0.20 && chromaticRatio >= 0.58 {
			tier = .moderate
		} else {
			tier = .none
		}

		return CommentAIAvatarBlueResult(
			totalBlueRatio: totalRatio,
			chromaticBlueRatio: chromaticRatio,
			tier: tier
		)
	}

	private static func renderSampleRGBA(cgImage: CGImage) -> [UInt8]? {
		let width = sampleSize
		let height = sampleSize
		let bytesPerRow = width * 4
		var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

		let colorSpace = CGColorSpaceCreateDeviceRGB()
		let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
		guard let context = CGContext(
			data: &pixels,
			width: width,
			height: height,
			bitsPerComponent: 8,
			bytesPerRow: bytesPerRow,
			space: colorSpace,
			bitmapInfo: bitmapInfo
		) else {
			return nil
		}

		context.interpolationQuality = .low
		context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
		return pixels
	}

	private struct PixelCounts {
		let visible: Int
		let chromatic: Int
		let whaleBlue: Int
		let lightNeutral: Int
	}

	private static func countBluePixels(in pixels: [UInt8]) -> PixelCounts {
		var visible = 0
		var chromatic = 0
		var whaleBlue = 0
		var lightNeutral = 0

		for idx in stride(from: 0, to: pixels.count, by: 4) {
			let alphaByte = pixels[idx + 3]
			if alphaByte < 32 { continue }
			visible += 1

			let invAlpha = alphaByte < 255 ? (255.0 / Double(alphaByte)) : 1.0
			let red = min(1.0, (Double(pixels[idx]) / 255.0) * invAlpha)
			let green = min(1.0, (Double(pixels[idx + 1]) / 255.0) * invAlpha)
			let blue = min(1.0, (Double(pixels[idx + 2]) / 255.0) * invAlpha)

			let maxChannel = max(red, max(green, blue))
			let minChannel = min(red, min(green, blue))
			let delta = maxChannel - minChannel
			let saturation = maxChannel > 0.001 ? (delta / maxChannel) : 0.0

			if saturation <= 0.14 && maxChannel >= 0.82 {
				lightNeutral += 1
			}
			if saturation >= 0.16 && maxChannel >= 0.15 {
				chromatic += 1
			}
			guard delta > 0.001, saturation >= 0.35, maxChannel >= 0.28 else { continue }
			let hue = computeHueDegrees(red: red, green: green, blue: blue, maxChannel: maxChannel, delta: delta)
			// Royal/cobalt blue band matching DeepSeek whale (#4D6BFE ≈ 230°), excluding cyan/sky.
			if hue >= 208.0 && hue <= 248.0 {
				whaleBlue += 1
			}
		}
		return PixelCounts(visible: visible, chromatic: chromatic, whaleBlue: whaleBlue, lightNeutral: lightNeutral)
	}

	private static func computeHueDegrees(
		red: Double,
		green: Double,
		blue: Double,
		maxChannel: Double,
		delta: Double
	) -> Double {
		var hue: Double
		if maxChannel == red {
			hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6.0)
		} else if maxChannel == green {
			hue = ((blue - red) / delta) + 2.0
		} else {
			hue = ((red - green) / delta) + 4.0
		}
		hue *= 60.0
		if hue < 0 { hue += 360.0 }
		return hue
	}
}

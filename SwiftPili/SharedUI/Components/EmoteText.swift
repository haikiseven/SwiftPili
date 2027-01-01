import ImageIO
import Kingfisher
import os
import UIKit

struct EmoteTextFont: Equatable {
	let size: CGFloat
	let weight: UIFont.Weight
	let textStyle: UIFont.TextStyle

	static func points(
		_ size: CGFloat,
		weight: UIFont.Weight = .regular,
		relativeTo textStyle: UIFont.TextStyle
	) -> Self {
		Self(size: size, weight: weight, textStyle: textStyle)
	}
}

extension AppTextStyle {
	var uiFontWeight: UIFont.Weight {
		switch self {
		case .headline: .semibold
		default: .regular
		}
	}

	var uiTextStyle: UIFont.TextStyle {
		switch self {
		case .title1: .title1
		case .title2: .title2
		case .title3: .title3
		case .headline: .headline
		case .body: .body
		case .callout: .callout
		case .subheadline: .subheadline
		case .footnote: .footnote
		case .caption: .caption1
		case .caption2: .caption2
		}
	}
}

extension UIFont {
	var emoteBoxHeight: CGFloat { ceil((ascender - descender) * 2) / 2 }
	var emoteBaselineOffset: CGFloat { (ascender + descender - emoteBoxHeight) * 0.5 }
}

extension UIImage {
	@MainActor private static let commentEmoteBoxCache = NSMapTable<UIImage, NSMutableDictionary>(
		keyOptions: [.weakMemory, .objectPointerPersonality],
		valueOptions: [.strongMemory]
	)

	@MainActor
	func fittedInCommentEmoteBox(side: CGFloat) -> UIImage {
		guard size.width > 0, size.height > 0, side > 0,
			  size.width.isFinite, size.height.isFinite, side.isFinite else {
			return self
		}
		if abs(size.width - side) < 0.5 && abs(size.height - side) < 0.5 {
			return self
		}
		let sideKey = NSNumber(value: Int((side * 10).rounded()))
		if let perImage = Self.commentEmoteBoxCache.object(forKey: self),
		   let cached = perImage[sideKey] as? UIImage {
			return cached
		}
		let ratio = side / max(size.width, size.height)
		let width = size.width * ratio
		let height = size.height * ratio
		let box = CGSize(width: side, height: side)
		let format = UIGraphicsImageRendererFormat()
		format.opaque = false
		format.scale = scale
		let rendered = UIGraphicsImageRenderer(size: box, format: format).image { _ in
			draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
		}
		let perImage: NSMutableDictionary
		if let existing = Self.commentEmoteBoxCache.object(forKey: self) {
			perImage = existing
		} else {
			perImage = NSMutableDictionary()
			Self.commentEmoteBoxCache.setObject(perImage, forKey: self)
		}
		if perImage.count >= 8 {
			perImage.removeAllObjects()
		}
		perImage[sideKey] = rendered
		return rendered
	}
}

actor EmoteImageLoader {
	static let shared = EmoteImageLoader()

	enum Source: Hashable, Sendable { case resized, original }

	private static let maxEntries = 256

	private struct CacheKey: Hashable, Sendable {
		let url: String
		let heightTenths: Int
		let baselineHundredths: Int
		let source: Source
		let squareBox: Bool

		init(_ urlString: String, height: CGFloat, baselineFromBottom: CGFloat, source: Source, squareBox: Bool) {
			url = urlString.httpsURL
			self.source = source
			self.squareBox = squareBox
			heightTenths = Int((height * 10).rounded())
			baselineHundredths = Int((baselineFromBottom * 100).rounded())
		}
	}

	private struct ResidentState: Sendable {
		var map: [CacheKey: UIImage] = [:]
		var accessGen: [CacheKey: UInt64] = [:]
		var nextGen: UInt64 = 0

		mutating func get(_ key: CacheKey) -> UIImage? {
			guard let image = map[key] else { return nil }
			nextGen &+= 1
			accessGen[key] = nextGen
			return image
		}

		mutating func store(_ key: CacheKey, image: UIImage, maxEntries: Int) {
			map[key] = image
			nextGen &+= 1
			accessGen[key] = nextGen
			while map.count > maxEntries {
				guard let oldestKey = accessGen.min(by: { $0.value < $1.value })?.key else { break }
				map.removeValue(forKey: oldestKey)
				accessGen.removeValue(forKey: oldestKey)
			}
		}

		mutating func clear() {
			map.removeAll()
			accessGen.removeAll()
			nextGen = 0
		}
	}

	private let resident = OSAllocatedUnfairLock(initialState: ResidentState())
	private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
	private struct Load {
		let task: Task<UIImage?, Never>
		var consumers: Set<UUID>
	}
	private var inflight: [CacheKey: Load] = [:]

	init() {
		let resident = self.resident
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { _ in
			resident.withLock { $0.clear() }
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func image(
		for urlString: String, height: CGFloat, baselineFromBottom: CGFloat = 0, scale: CGFloat = 3.0,
		source: Source = .resized, squareBox: Bool = false
	) async -> UIImage? {
		guard !Task.isCancelled else { return nil }
		let key = CacheKey(
			urlString, height: height, baselineFromBottom: baselineFromBottom,
			source: source, squareBox: squareBox
		)
		if let hit = resident.withLock({ $0.get(key) }) { return hit }
		let id = UUID()
		let task: Task<UIImage?, Never>
		if let existing = inflight[key]?.task {
			inflight[key]?.consumers.insert(id)
			task = existing
		} else {
			task = Task.detached(priority: .utility) {
				await Self.loadAndDecode(
					urlString: key.url, height: height, baselineFromBottom: baselineFromBottom,
					scale: scale, source: source, squareBox: squareBox
				)
			}
			inflight[key] = Load(task: task, consumers: [id])
		}
		let result = await withTaskCancellationHandler {
			await task.value
		} onCancel: {
			Task { await self.cancel(key, consumer: id) }
		}
		if inflight[key]?.task == task {
			inflight[key] = nil
			if let result { resident.withLock { $0.store(key, image: result, maxEntries: Self.maxEntries) } }
		}
		return Task.isCancelled ? nil : result
	}

	private func cancel(_ key: CacheKey, consumer: UUID) {
		guard inflight[key]?.consumers.remove(consumer) != nil, inflight[key]?.consumers.isEmpty == true else { return }
		inflight.removeValue(forKey: key)?.task.cancel()
	}

	nonisolated func residentImage(
		for urlString: String, height: CGFloat, baselineFromBottom: CGFloat = 0,
		source: Source = .resized, squareBox: Bool = false
	) -> UIImage? {
		let key = CacheKey(
			urlString, height: height, baselineFromBottom: baselineFromBottom,
			source: source, squareBox: squareBox
		)
		return resident.withLock { $0.get(key) }
	}

	private nonisolated static func loadAndDecode(
		urlString: String, height: CGFloat, baselineFromBottom: CGFloat, scale: CGFloat,
		source: Source, squareBox: Bool
	) async -> UIImage? {
		guard !Task.isCancelled, height > 0 else { return nil }
		let safeScale = scale.isFinite && scale > 0 ? scale : 3.0
		// Comment stickers need the original alpha channel. The generic CDN thumbnail can add a matte.
		let requested = source == .original ? urlString : urlString.biliResized(
			toPixel: CGSize(width: ceil(height * safeScale * 2), height: ceil(height * safeScale))
		)
		guard let url = URL(string: requested) else { return nil }
		let cacheKey = url.cacheKey
		let cache = ImageCache.default

		if let data = try? cache.diskStorage.value(forKey: cacheKey),
		   let cached = decodeEmote(
			   data: data, height: height, baselineFromBottom: baselineFromBottom,
			   scale: safeScale, squareBox: squareBox
		   ) {
			return cached
		}

		guard !Task.isCancelled,
			  let (data, response) = try? await URLSession.shared.data(from: url),
			  !data.isEmpty else { return nil }
		if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
			return nil
		}
		guard !Task.isCancelled,
			  let decoded = decodeEmote(
				  data: data, height: height, baselineFromBottom: baselineFromBottom,
				  scale: safeScale, squareBox: squareBox
			  ) else { return nil }
		guard !Task.isCancelled else { return nil }
		cache.storeToDisk(data, forKey: cacheKey, completionHandler: nil)
		return decoded
	}

	private nonisolated static func decodeEmote(
		data: Data,
		height: CGFloat,
		baselineFromBottom: CGFloat,
		scale: CGFloat,
		squareBox: Bool
	) -> UIImage? {
		guard height > 0, scale > 0 else { return nil }
		let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
		if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
		   CGImageSourceGetCount(source) > 0 {
			let props = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any]
			let rawW = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
			let rawH = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
			let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
			let (pixelW, pixelH) = (5 ... 8).contains(orientation) ? (rawH, rawW) : (rawW, rawH)
			let aspect: CGFloat = (pixelW > 0 && pixelH > 0) ? CGFloat(pixelW / pixelH) : 1
			let pointWidth = squareBox ? height : max(1, height * aspect)
			let maxPixel = max(1, Int(ceil(max(pointWidth, height) * scale)))
			let thumbOptions: [CFString: Any] = [
				kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceShouldCacheImmediately: true,
				kCGImageSourceCreateThumbnailWithTransform: true,
				kCGImageSourceThumbnailMaxPixelSize: maxPixel
			]
			if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
			   cgImage.height > 0, cgImage.width > 0 {
				if squareBox {
					let maxSide = max(cgImage.width, cgImage.height)
					let effectiveScale = CGFloat(maxSide) / height
					if abs(cgImage.width - cgImage.height) <= 1, effectiveScale > 0, effectiveScale.isFinite {
						let image = UIImage(cgImage: cgImage, scale: effectiveScale, orientation: .up)
						return baselineFromBottom > 0 ? image.withBaselineOffset(fromBottom: baselineFromBottom) : image
					}
					let base = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
					let fitted = renderSquareFitted(base, side: height, scale: scale)
					return baselineFromBottom > 0 ? fitted.withBaselineOffset(fromBottom: baselineFromBottom) : fitted
				}
				let effectiveScale = CGFloat(cgImage.height) / height
				if effectiveScale > 0, effectiveScale.isFinite {
					let image = UIImage(cgImage: cgImage, scale: effectiveScale, orientation: .up)
					return baselineFromBottom > 0 ? image.withBaselineOffset(fromBottom: baselineFromBottom) : image
				}
			}
		}

		guard let raw = UIImage(data: data), raw.size.height > 0, raw.size.width > 0 else { return nil }
		if squareBox {
			let fitted = renderSquareFitted(raw, side: height, scale: scale)
			return baselineFromBottom > 0 ? fitted.withBaselineOffset(fromBottom: baselineFromBottom) : fitted
		}
		let size = CGSize(width: max(1, height * raw.size.width / raw.size.height), height: height)
		let format = UIGraphicsImageRendererFormat()
		format.scale = scale
		format.opaque = false
		let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
			raw.draw(in: CGRect(origin: .zero, size: size))
		}
		return baselineFromBottom > 0 ? rendered.withBaselineOffset(fromBottom: baselineFromBottom) : rendered
	}

	private nonisolated static func renderSquareFitted(_ image: UIImage, side: CGFloat, scale: CGFloat) -> UIImage {
		let ratio = side / max(image.size.width, image.size.height)
		let width = image.size.width * ratio
		let height = image.size.height * ratio
		let format = UIGraphicsImageRendererFormat()
		format.opaque = false
		format.scale = scale
		return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
			image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
		}
	}
}

enum EmoteText {
	nonisolated private static let timestampRegex = try? NSRegularExpression(
		pattern: "(?<![A-Za-z0-9:.])(?:([0-9]{1,2}):([0-5][0-9]):([0-5][0-9])|([0-5]?[0-9]):([0-5][0-9]))(?![A-Za-z0-9:]|\\.[0-9])"
	)

	nonisolated private static let timestampCache = OSAllocatedUnfairLock(
		initialState: [String: [String: URL]]()
	)

	nonisolated private static func hasDigitColonDigit(_ text: String) -> Bool {
		var prevIsDigit = false
		var sawDigitColon = false
		for byte in text.utf8 {
			let isDigit = byte >= 0x30 && byte <= 0x39
			if sawDigitColon, isDigit { return true }
			sawDigitColon = prevIsDigit && byte == 0x3A // ':'
			prevIsDigit = isDigit
		}
		return false
	}

	nonisolated static func timestampLinks(in text: String) -> [String: URL] {
		guard hasDigitColonDigit(text) else { return [:] }
		if let cached = timestampCache.withLock({ $0[text] }) { return cached }
		guard let regex = timestampRegex else { return [:] }
		var found: [String: URL] = [:]
		let ns = text as NSString
		for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
			let token = ns.substring(with: match.range)
			let seconds: Int
			if match.range(at: 1).location != NSNotFound {
				let hours = Int(ns.substring(with: match.range(at: 1))) ?? 0
				let minutes = Int(ns.substring(with: match.range(at: 2))) ?? 0
				let secs = Int(ns.substring(with: match.range(at: 3))) ?? 0
				seconds = hours * 3600 + minutes * 60 + secs
			} else {
				let minutes = Int(ns.substring(with: match.range(at: 4))) ?? 0
				let secs = Int(ns.substring(with: match.range(at: 5))) ?? 0
				seconds = minutes * 60 + secs
			}
			found[token] = URL(string: "swiftpili://seek?t=\(seconds)")
		}
		let links = found
		timestampCache.withLock {
			if $0.count >= 1024 { $0.removeAll(keepingCapacity: true) }
			$0[text] = links
		}
		return links
	}

	nonisolated static func seekSeconds(from url: URL) -> TimeInterval? {
		guard url.scheme?.lowercased() == "swiftpili",
			  url.host()?.lowercased() == "seek" else { return nil }
		if let rawQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?
			.queryItems?
			.first(where: { $0.name == "t" })?
			.value,
		   let seconds = Double(rawQuery),
		   seconds.isFinite,
		   seconds >= 0 {
			return seconds
		}
		let last = url.lastPathComponent
		if !last.isEmpty, last != "/",
		   let seconds = Double(last),
		   seconds.isFinite,
		   seconds >= 0 {
			return seconds
		}
		return nil
	}

	@MainActor
	@discardableResult
	static func handleSeekURL(_ url: URL) -> Bool {
		guard let seconds = seekSeconds(from: url) else { return false }
		if let player = PlayerViewModel.existingShared,
		   player.mode.isSeekable,
		   player.currentURL != nil,
		   player.duration <= 0 || seconds <= player.duration {
			PlayerLog.log("[Player] timestamp tapped → seek \(Int(seconds))s")
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			player.seek(to: seconds)
			if !player.isPlaying {
				player.play()
			}
		} else {
			PlayerLog.log("[Player] timestamp ignored (no seekable playback or out of range)")
		}
		return true
	}

	struct LinkRun: Equatable, Sendable {
		let text: String
		let url: URL?
	}

	nonisolated static func linkRuns(_ text: String, links: [String: URL]) -> [LinkRun] {
		guard !text.isEmpty else { return [] }
		guard !links.isEmpty else { return [LinkRun(text: text, url: nil)] }

		if links.count == 1, let (key, url) = links.first, !key.isEmpty {
			if text == key {
				return [LinkRun(text: text, url: url)]
			}
			var runs: [LinkRun] = []
			var searchStart = text.startIndex
			while let range = text.range(of: key, options: .literal, range: searchStart ..< text.endIndex) {
				if searchStart < range.lowerBound {
					runs.append(LinkRun(text: String(text[searchStart ..< range.lowerBound]), url: nil))
				}
				runs.append(LinkRun(text: key, url: url))
				searchStart = range.upperBound
			}
			if runs.isEmpty {
				return [LinkRun(text: text, url: nil)]
			}
			if searchStart < text.endIndex {
				runs.append(LinkRun(text: String(text[searchStart...]), url: nil))
			}
			return runs
		}

		var buckets: [Character: [(key: String, url: URL)]] = [:]
		for (key, url) in links {
			guard let first = key.first else { continue }
			buckets[first, default: []].append((key, url))
		}
		for first in buckets.keys where buckets[first]!.count > 1 {
			buckets[first]!.sort { $0.key.count > $1.key.count }
		}

		var runs: [LinkRun] = []
		var plainStart = text.startIndex
		var index = text.startIndex
		while index < text.endIndex {
			guard let candidates = buckets[text[index]] else {
				text.formIndex(after: &index)
				continue
			}
			let tail = text[index...]
			guard let hit = candidates.first(where: { tail.hasPrefix($0.key) }) else {
				text.formIndex(after: &index)
				continue
			}
			if plainStart < index {
				runs.append(LinkRun(text: String(text[plainStart ..< index]), url: nil))
			}
			let end = text.index(index, offsetBy: hit.key.count)
			runs.append(LinkRun(text: String(text[index ..< end]), url: hit.url))
			index = end
			plainStart = end
		}
		if plainStart < text.endIndex {
			runs.append(LinkRun(text: String(text[plainStart...]), url: nil))
		}
		return runs
	}
}

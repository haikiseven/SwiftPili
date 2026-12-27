import Kingfisher
import UIKit

// MARK: - Waterfall Summary Extraction

struct DynamicsWaterfallSummary: Equatable, Sendable {
	enum PrimaryTarget: Equatable, Sendable {
		case video(VideoRouteTarget)
		case liveRoom(Int)
		case article(Int)
		case url(URL)
		case post
	}

	enum TopBadge: Equatable, Sendable {
		case photoCount(Int)
		case videoPlay
		case label(String, isAccent: Bool)
	}

	let postID: String?
	let primaryTarget: PrimaryTarget
	let coverURL: String?
	let coverAspectRatio: CGFloat
	let topBadge: TopBadge?
	let bottomDuration: String?
	let repostHeader: String?
	let headlineText: String?
	let bodyText: String?
	let pollTitle: String?
	let authorName: String
	let authorFace: String?
	let authorMID: Int?
	let fallbackLikeCount: Int
	let fallbackLiked: Bool
	let commentCount: Int
	var clockText: String = "—"
	var dayText: String? = nil

	private static let twoDigits: [String] = (0..<100).map { $0 < 10 ? "0\($0)" : "\($0)" }

	private static func formatTimestamp(pubTs: Int?, pubTime: String?) -> (clock: String, day: String?) {
		guard let stamp = pubTs, stamp > 0 else {
			return (pubTime ?? "—", nil)
		}
		let date = Date(timeIntervalSince1970: TimeInterval(stamp))
		let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
		let h = min(max(parts.hour ?? 0, 0), 99)
		let m = min(max(parts.minute ?? 0, 0), 99)
		let mo = min(max(parts.month ?? 1, 0), 99)
		let d = min(max(parts.day ?? 1, 0), 99)
		return ("\(twoDigits[h]):\(twoDigits[m])", "\(twoDigits[mo])/\(twoDigits[d])")
	}

	func hasSameLayout(as other: Self) -> Bool {
		(coverURL != nil) == (other.coverURL != nil)
			&& coverAspectRatio == other.coverAspectRatio
			&& repostHeader == other.repostHeader
			&& headlineText == other.headlineText
			&& bodyText == other.bodyText
			&& pollTitle == other.pollTitle
	}

	static func clampAspectRatio(width: Int?, height: Int?, fallback: CGFloat = 1.0) -> CGFloat {
		guard let w = width, let h = height, w > 0, h > 0 else { return fallback }
		let ratio = CGFloat(h) / CGFloat(w)
		return min(max(ratio, 0.65), 1.35)
	}

	static func extract(from item: DynamicFeedResult.DynamicItem) -> DynamicsWaterfallSummary {
		let author = item.modules?.moduleAuthor
		let authorName = Self.clean(author?.name) ?? ""
		let authorFace = Self.clean(author?.face)?.httpsURL
		let authorMID = (author?.mid ?? 0) > 0 ? author?.mid : nil

		let stat = item.modules?.moduleStat
		let likeCount = stat?.like?.count ?? 0
		let liked = stat?.like?.status ?? false
		let commentCount = stat?.comment?.count ?? 0
		let postID = Self.clean(item.idStr)

		let isRepost = item.orig != nil
		let mediaSource = Self.resolveMediaSource(item: item)
		let extractedMedia = Self.extractMedia(from: mediaSource, isRepost: isRepost)

		let ownComment = Self.extractPlainBody(from: item)
		let quotedAuthor = item.orig?.item.modules?.moduleAuthor?.name.flatMap(Self.clean)
		let repostHeader = quotedAuthor.map { "@\($0)" }

		let headline: String?
		let body: String?

		if isRepost {
			headline = extractedMedia.headline
			if let ownComment {
				body = ownComment
			} else {
				body = extractedMedia.body
			}
		} else {
			headline = extractedMedia.headline
			body = ownComment ?? extractedMedia.body
		}

		let voteDesc = Self.clean(item.modules?.moduleDynamic?.additional?.vote?.desc)
			?? Self.clean(item.orig?.item.modules?.moduleDynamic?.additional?.vote?.desc)
		let pinnedText = Self.clean(item.modules?.moduleTag?.text)
		let resolvedTopBadge: TopBadge? = extractedMedia.topBadge
			?? pinnedText.map { .label($0, isAccent: true) }

		let timestamp = Self.formatTimestamp(pubTs: author?.pubTs, pubTime: author?.pubTime)

		return DynamicsWaterfallSummary(
			postID: postID,
			primaryTarget: isRepost ? .post : extractedMedia.target,
			coverURL: extractedMedia.coverURL,
			coverAspectRatio: extractedMedia.aspectRatio,
			topBadge: resolvedTopBadge,
			bottomDuration: extractedMedia.bottomDuration,
			repostHeader: repostHeader,
			headlineText: headline,
			bodyText: (headline != nil && body == headline) ? nil : body,
			pollTitle: voteDesc,
			authorName: authorName,
			authorFace: authorFace,
			authorMID: authorMID,
			fallbackLikeCount: likeCount,
			fallbackLiked: liked,
			commentCount: commentCount,
			clockText: timestamp.clock,
			dayText: timestamp.day
		)
	}

	private struct ExtractedMedia {
		var target: PrimaryTarget = .post
		var coverURL: String?
		var aspectRatio: CGFloat = 1.0
		var topBadge: TopBadge?
		var bottomDuration: String?
		var headline: String?
		var body: String?
	}

	private static func resolveMediaSource(item: DynamicFeedResult.DynamicItem) -> DynamicFeedResult.DynamicItem {
		if item.modules?.moduleDynamic?.major != nil {
			return item
		}
		if let orig = item.orig?.item {
			return orig
		}
		return item
	}

	private static func extractMedia(
		from source: DynamicFeedResult.DynamicItem,
		isRepost: Bool
	) -> ExtractedMedia {
		var result = ExtractedMedia()
		let ownerName = Self.clean(source.modules?.moduleAuthor?.name) ?? ""
		guard let major = source.modules?.moduleDynamic?.major else {
			result.body = extractPlainBody(from: source)
			return result
		}

		if let archive = major.archive {
			result.coverURL = clean(archive.cover)?.httpsURL
			result.aspectRatio = 9.0 / 16.0
			result.topBadge = .videoPlay
			result.bottomDuration = clean(archive.durationText)
			result.headline = clean(archive.title)
			if !isRepost,
			   let target = VideoRouteTarget.make(
				   bvid: archive.bvid,
				   aid: archive.aid.flatMap(Int.init),
				   title: archive.title ?? "",
				   coverURL: archive.cover ?? "",
				   ownerName: ownerName,
				   durationSeconds: FormatUtils.parseDurationSeconds(archive.durationText)
			   ) {
				result.target = .video(target)
			}
		} else if let ugc = major.ugcSeason {
			result.coverURL = clean(ugc.cover)?.httpsURL
			result.aspectRatio = 9.0 / 16.0
			result.topBadge = .videoPlay
			result.bottomDuration = clean(ugc.durationText)
			result.headline = clean(ugc.title)
			if !isRepost,
			   let target = VideoRouteTarget.make(
				   bvid: nil,
				   aid: ugc.aid,
				   title: ugc.title ?? "",
				   coverURL: ugc.cover ?? "",
				   ownerName: ownerName,
				   durationSeconds: FormatUtils.parseDurationSeconds(ugc.durationText)
			   ) {
				result.target = .video(target)
			}
		} else if let draw = major.draw, let items = draw.items, !items.isEmpty {
			let valid = items.compactMap { item -> (String, Int?, Int?)? in
				guard let src = clean(item.src)?.httpsURL else { return nil }
				return (src, item.width, item.height)
			}
			if let first = valid.first {
				result.coverURL = first.0
				result.aspectRatio = clampAspectRatio(width: first.1, height: first.2, fallback: 1.0)
				if valid.count > 1 {
					result.topBadge = .photoCount(valid.count)
				} else if first.0.lowercased().hasSuffix(".gif") {
					result.topBadge = .label("GIF", isAccent: false)
				}
			}
			result.body = extractPlainBody(from: source)
		} else if let opus = major.opus {
			let validPics = (opus.pics ?? []).compactMap { pic -> (String, Int?, Int?)? in
				guard let url = clean(pic.url)?.httpsURL else { return nil }
				return (url, pic.width, pic.height)
			}
			if let first = validPics.first {
				result.coverURL = first.0
				result.aspectRatio = clampAspectRatio(width: first.1, height: first.2, fallback: 1.0)
				if validPics.count > 1 {
					result.topBadge = .photoCount(validPics.count)
				} else if first.0.lowercased().hasSuffix(".gif") {
					result.topBadge = .label("GIF", isAccent: false)
				}
			}
			result.headline = clean(opus.title)
			result.body = clean(opus.summary?.text) ?? extractPlainBody(from: source)
			if !isRepost, result.coverURL == nil, let cvid = source.articleCvid, cvid > 0 {
				result.target = .article(cvid)
			}
		} else if let article = major.article {
			result.coverURL = article.covers?.compactMap(clean).first?.httpsURL
			result.aspectRatio = 9.0 / 16.0
			result.topBadge = .label(clean(article.label) ?? String(localized: "Article"), isAccent: false)
			result.headline = clean(article.title)
			result.body = clean(article.desc)
			if !isRepost, let cvid = source.articleCvid, cvid > 0 {
				result.target = .article(cvid)
			}
		} else if let pgc = major.pgc {
			result.coverURL = clean(pgc.cover)?.httpsURL
			result.aspectRatio = 9.0 / 16.0
			result.topBadge = .label(String(localized: "Anime"), isAccent: false)
			result.headline = clean(pgc.title)
			if !isRepost, let url = pgc.resolvedURL {
				result.target = .url(url)
			}
		} else if let liveRcmd = major.liveRcmd, liveRcmd.content != nil {
			let parsed = liveRcmd.parsed
			result.coverURL = clean(parsed.cover)?.httpsURL
			result.aspectRatio = 9.0 / 16.0
			result.topBadge = .label(String(localized: "Live"), isAccent: false)
			result.headline = clean(parsed.title) ?? parsed.areaName
			if !isRepost, let roomID = parsed.roomID, roomID > 0 {
				result.target = .liveRoom(roomID)
			}
		} else if let common = major.common {
			result.coverURL = clean(common.cover)?.httpsURL
			result.aspectRatio = 1.0
			if let label = clean(common.label) {
				result.topBadge = .label(label, isAccent: false)
			}
			result.headline = clean(common.title)
			result.body = clean(common.desc)
			if !isRepost, let url = common.resolvedURL {
				result.target = .url(url)
			}
		} else {
			result.body = extractPlainBody(from: source)
		}
		return result
	}

	private static func extractPlainBody(from item: DynamicFeedResult.DynamicItem) -> String? {
		if let text = clean(item.modules?.moduleDynamic?.desc?.text) {
			return collapseWhitespace(text)
		}
		if let summary = clean(item.modules?.moduleDynamic?.major?.opus?.summary?.text) {
			return collapseWhitespace(summary)
		}
		return nil
	}

	private static func collapseWhitespace(_ raw: String) -> String? {
		let lines = raw
			.components(separatedBy: .newlines)
			.map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { !$0.isEmpty }
		let joined = lines.joined(separator: "\n")
		return joined.isEmpty ? nil : joined
	}

	private static func clean(_ value: String?) -> String? {
		let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed?.isEmpty == false ? trimmed : nil
	}
}

// MARK: - Deterministic Frame Metrics

@MainActor
enum DynamicsWaterfallMetrics {
	nonisolated static func railWidth(for width: CGFloat) -> CGFloat {
		width >= 320 ? 74 : 62
	}
	nonisolated static let horizontalPadding: CGFloat = 0
	nonisolated static let topTextPaddingWithCover: CGFloat = 8
	nonisolated static let bottomPadding: CGFloat = 18
	nonisolated static let textSpacing: CGFloat = AppSpacing.tight
	nonisolated static let authorHeight: CGFloat = 48
	nonisolated static let pollPillHeight: CGFloat = 24
	nonisolated static let avatarSize: CGFloat = 32

	struct LayoutFrames: Sendable {
		let totalHeight: CGFloat
		let coverFrame: CGRect
		let repostFrame: CGRect
		let headlineFrame: CGRect
		let bodyFrame: CGRect
		let pollFrame: CGRect
		let authorFrame: CGRect
		let headlineLines: Int
		let bodyLines: Int
		let headlineSingleLineWidth: CGFloat?
		let bodySingleLineWidth: CGFloat?
	}

	struct FontMetrics: Sendable {
		let columnWidth: CGFloat
		let widthBucket: Int
		let sizeCategory: UIContentSizeCategory
		let headlineFont: UIFont
		let bodyFontWithHeadline: UIFont
		let bodyFontWithoutHeadline: UIFont
		let repostFont: UIFont
	}

	static func captureFontMetrics(columnWidth: CGFloat, traits: UITraitCollection) -> FontMetrics {
		FontMetrics(
			columnWidth: columnWidth,
			widthBucket: Int((columnWidth * 2).rounded()),
			sizeCategory: traits.preferredContentSizeCategory,
			headlineFont: headlineFont(traits: traits),
			bodyFontWithHeadline: bodyFont(hasHeadline: true, traits: traits),
			bodyFontWithoutHeadline: bodyFont(hasHeadline: false, traits: traits),
			repostFont: repostFont(traits: traits)
		)
	}

	static func headlineFont(traits: UITraitCollection) -> UIFont {
		UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .semibold, traitCollection: traits)
	}

	static func bodyFont(hasHeadline: Bool, traits: UITraitCollection) -> UIFont {
		UIKitFeedFont.systemFont(
			textStyle: hasHeadline ? .footnote : .subheadline,
			weight: .regular,
			traitCollection: traits
		)
	}

	static func repostFont(traits: UITraitCollection) -> UIFont {
		UIKitFeedFont.systemFont(textStyle: .caption, weight: .semibold, traitCollection: traits)
	}

	static func computeLayout(
		summary: DynamicsWaterfallSummary,
		columnWidth: CGFloat,
		traits: UITraitCollection
	) -> LayoutFrames {
		computeLayout(
			summary: summary,
			metrics: captureFontMetrics(columnWidth: columnWidth, traits: traits)
		)
	}

	nonisolated static func computeLayout(
		summary: DynamicsWaterfallSummary,
		metrics: FontMetrics,
		previous: LayoutFrames? = nil
	) -> LayoutFrames {
		let width = max(60, metrics.columnWidth - railWidth(for: metrics.columnWidth))
		let innerWidth = max(20, width - horizontalPadding * 2)
		let hasCover = summary.coverURL != nil
		let coverHeight = hasCover ? (width * summary.coverAspectRatio).rounded() : 0
		let authorFrame = CGRect(x: 0, y: 0, width: width, height: authorHeight)
		let coverFrame = CGRect(x: 0, y: authorFrame.maxY, width: width, height: coverHeight)

		var y = coverFrame.maxY + (hasCover ? topTextPaddingWithCover : 0)
		var addedTextBlock = false

		var repostFrame: CGRect = .zero
		if let repost = summary.repostHeader, !repost.isEmpty {
			let h = ceil(metrics.repostFont.lineHeight)
			repostFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: h)
			y += h + 4
		}

		var headlineSingleLineWidth: CGFloat?
		var bodySingleLineWidth: CGFloat?
		let headlineLines = 2
		var headlineFrame: CGRect = .zero
		let hasHeadline = summary.headlineText != nil
		if let headline = summary.headlineText, !headline.isEmpty {
			let h = measuredTextHeight(
				text: headline,
				font: metrics.headlineFont,
				width: innerWidth,
				maxLines: headlineLines, previousWidth: previous?.headlineSingleLineWidth,
				singleLineWidth: &headlineSingleLineWidth
			)
			headlineFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: h)
			y += h
			addedTextBlock = true
		}

		let bodyLines: Int = if !hasCover && !hasHeadline {
			5
		} else if hasHeadline {
			2
		} else {
			3
		}
		var bodyFrame: CGRect = .zero
		if let body = summary.bodyText, !body.isEmpty {
			if hasHeadline { y += textSpacing }
			let font = hasHeadline ? metrics.bodyFontWithHeadline : metrics.bodyFontWithoutHeadline
			let h = measuredTextHeight(
				text: body, font: font, width: innerWidth, maxLines: bodyLines,
				previousWidth: previous?.bodySingleLineWidth, singleLineWidth: &bodySingleLineWidth
			)
			bodyFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: h)
			y += h
			addedTextBlock = true
		}

		var pollFrame: CGRect = .zero
		if let poll = summary.pollTitle, !poll.isEmpty {
			if addedTextBlock { y += textSpacing }
			pollFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: pollPillHeight)
			y += pollPillHeight
			addedTextBlock = true
		}

		let totalHeight = ceil(y + bottomPadding)

		return LayoutFrames(
			totalHeight: totalHeight,
			coverFrame: coverFrame,
			repostFrame: repostFrame,
			headlineFrame: headlineFrame,
			bodyFrame: bodyFrame,
			pollFrame: pollFrame,
			authorFrame: authorFrame,
			headlineLines: headlineLines,
			bodyLines: bodyLines,
			headlineSingleLineWidth: headlineSingleLineWidth,
			bodySingleLineWidth: bodySingleLineWidth
		)
	}

	private nonisolated static func measuredTextHeight(
		text: String,
		font: UIFont,
		width: CGFloat,
		maxLines: Int,
		previousWidth: CGFloat?,
		singleLineWidth: inout CGFloat?
	) -> CGFloat {
		let line = ceil(font.lineHeight)
		if let previousWidth, width >= previousWidth {
			singleLineWidth = previousWidth
			return line
		}
		let maxHeight = ceil(font.lineHeight * CGFloat(maxLines) + 2)
		let rect = (text as NSString).boundingRect(
			with: CGSize(width: width, height: maxHeight),
			options: [.usesLineFragmentOrigin, .usesFontLeading],
			attributes: [.font: font],
			context: nil
		)
		if ceil(rect.height) <= line, rect.width > 0 { singleLineWidth = ceil(rect.width) }
		return min(maxHeight, max(line, ceil(rect.height)))
	}
}

@MainActor
enum DynamicsWaterfallPrewarmCache {
	struct FrameKey: Hashable, Sendable {
		let revision: UUID
		let widthBucket: Int
		let sizeCategory: UIContentSizeCategory
	}

	private static let maxSummaries = 240
	private static let maxFrames = 240
	// A post ID is stable across edits and accounts. Only reuse work from the same decoded payload.
	private static var summaries: [UUID: DynamicsWaterfallSummary] = [:]
	private static var summaryOrder: [UUID] = []
	private static var frames: [FrameKey: DynamicsWaterfallMetrics.LayoutFrames] = [:]
	private static var frameOrder: [FrameKey] = []
	private static var activeMetrics: DynamicsWaterfallMetrics.FontMetrics?

	static func recordActiveMetrics(columnWidth: CGFloat, traits: UITraitCollection) {
		guard columnWidth > 60 else { return }
		let bucket = Int((columnWidth * 2).rounded())
		if let current = activeMetrics,
		   current.widthBucket == bucket,
		   current.sizeCategory == traits.preferredContentSizeCategory {
			return
		}
		activeMetrics = DynamicsWaterfallMetrics.captureFontMetrics(columnWidth: columnWidth, traits: traits)
	}

	static func summary(for revision: UUID) -> DynamicsWaterfallSummary? {
		summaries[revision]
	}

	static func frames(
		for revision: UUID,
		widthBucket: Int,
		sizeCategory: UIContentSizeCategory
	) -> DynamicsWaterfallMetrics.LayoutFrames? {
		frames[FrameKey(revision: revision, widthBucket: widthBucket, sizeCategory: sizeCategory)]
	}

	static func clear() {
		summaries.removeAll()
		summaryOrder.removeAll()
		frames.removeAll()
		frameOrder.removeAll()
	}

	static func prewarm(_ items: [DynamicFeedResult.DynamicItem]) async {
		guard !items.isEmpty, !Task.isCancelled else { return }
		// These measurements are required for layout even when animations are disabled.
		let metrics = activeMetrics
		let missing = items.filter { item in
			guard summaries[item.payloadRevision] != nil else { return true }
			guard let metrics else { return false }
			return frames(for: item.payloadRevision, widthBucket: metrics.widthBucket, sizeCategory: metrics.sizeCategory) == nil
		}
		guard !missing.isEmpty else { return }

		let work = Task.detached(priority: .userInitiated) {
			var newSummaries: [(UUID, DynamicsWaterfallSummary)] = []
			var newFrames: [(FrameKey, DynamicsWaterfallMetrics.LayoutFrames)] = []
			newSummaries.reserveCapacity(missing.count)
			if metrics != nil { newFrames.reserveCapacity(missing.count) }
			var seen: Set<String> = []
			for item in missing {
				if Task.isCancelled { break }
				let id = DynamicsViewModel.stableItemID(item)
				guard seen.insert(id).inserted else { continue }
				let summary = DynamicsWaterfallSummary.extract(from: item)
				newSummaries.append((item.payloadRevision, summary))
				if let metrics {
					let key = FrameKey(revision: item.payloadRevision, widthBucket: metrics.widthBucket,
									   sizeCategory: metrics.sizeCategory)
					newFrames.append((key, DynamicsWaterfallMetrics.computeLayout(summary: summary, metrics: metrics)))
				}
			}
			return (newSummaries, newFrames)
		}
		let computed = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }

		guard !Task.isCancelled else { return }
		for (id, summary) in computed.0 {
			if summaries[id] == nil {
				summaryOrder.append(id)
			}
			summaries[id] = summary
		}
		if summaryOrder.count > maxSummaries {
			let dropCount = summaryOrder.count - maxSummaries
			for oldID in summaryOrder.prefix(dropCount) {
				summaries.removeValue(forKey: oldID)
			}
			summaryOrder.removeFirst(dropCount)
		}

		for (key, layout) in computed.1 {
			if frames[key] == nil {
				frameOrder.append(key)
			}
			frames[key] = layout
		}
		if frameOrder.count > maxFrames {
			let dropCount = frameOrder.count - maxFrames
			for oldKey in frameOrder.prefix(dropCount) {
				frames.removeValue(forKey: oldKey)
			}
			frameOrder.removeFirst(dropCount)
		}
	}
}

// MARK: - Pure Frame-Based Like Control (Zero UIButton.Configuration / Auto Layout)

@MainActor
private final class WaterfallLikeControl: UIControl {
	override var isHighlighted: Bool {
		didSet { alpha = ContentActionStyle.opacity(enabled: isEnabled, highlighted: isHighlighted) }
	}

	private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
	private static let likeOutlineImage = UIImage(systemName: ContentActionKind.like.symbol(), withConfiguration: symbolConfig)?
		.withRenderingMode(.alwaysTemplate)
	private static let likeFilledImage = UIImage(systemName: ContentActionKind.like.symbol(active: true), withConfiguration: symbolConfig)?
		.withRenderingMode(.alwaysTemplate)
	private static let regularFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
	private static let semiboldFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
	private struct WidthCacheKey: Hashable {
		let text: String
		let liked: Bool
	}
	private static var widthCache: [WidthCacheKey: CGFloat] = [:]

	private let iconView = UIImageView()
	private let countLabel = UILabel()
	private(set) var requiredWidth: CGFloat = 38
	private var hasCountText = false
	private var textWidth: CGFloat = 0

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		iconView.contentMode = .scaleAspectFit
		iconView.isUserInteractionEnabled = false
		addSubview(iconView)

		countLabel.numberOfLines = 1
		countLabel.textAlignment = .left
		countLabel.isUserInteractionEnabled = false
		addSubview(countLabel)
		accessibilityTraits = .button
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(liked: Bool, count: Int, color: UIColor) {
		accessibilityTraits = liked ? [.button, .selected] : .button
		iconView.image = liked ? Self.likeFilledImage : Self.likeOutlineImage
		iconView.tintColor = color
		if count > 0 {
			let text = FormatUtils.viewCount(count)
			accessibilityValue = text
			let font = liked ? Self.semiboldFont : Self.regularFont
			countLabel.isHidden = false
			countLabel.font = font
			countLabel.textColor = color
			countLabel.text = text
			let key = WidthCacheKey(text: text, liked: liked)
			let measured: CGFloat
			if let cached = Self.widthCache[key] {
				measured = cached
			} else {
				measured = ceil((text as NSString).size(withAttributes: [.font: font]).width)
				if Self.widthCache.count >= 256 { Self.widthCache.removeAll(keepingCapacity: true) }
				Self.widthCache[key] = measured
			}
			hasCountText = true
			textWidth = measured
			requiredWidth = min(76, max(38, 4 + 13 + 3 + measured))
		} else {
			accessibilityValue = "0"
			countLabel.isHidden = true
			countLabel.text = nil
			hasCountText = false
			textWidth = 0
			requiredWidth = 38
		}
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let h = bounds.height
		let iconSize: CGFloat = 13
		if hasCountText {
			let contentW = iconSize + 3 + textWidth
			let startX = max(0, bounds.width - contentW)
			iconView.frame = CGRect(x: startX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
			countLabel.frame = CGRect(x: startX + iconSize + 3, y: 0, width: textWidth, height: h)
		} else {
			iconView.frame = CGRect(x: bounds.width - iconSize, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
		}
	}
}

// MARK: - Pure Frame-Based Waterfall Badges (Zero Auto Layout)

@MainActor
private final class WaterfallDurationBadge: UIView {
	private let label = UILabel()
	private var lastFontSizeCategory: UIContentSizeCategory?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = MediaBadgeStyle.fill
		layer.cornerCurve = .continuous
		layer.cornerRadius = AppRadius.badge
		isUserInteractionEnabled = false
		label.textColor = .white
		label.numberOfLines = 1
		label.isUserInteractionEnabled = false
		addSubview(label)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(text: String?, traits: UITraitCollection, measureSize: Bool) -> CGSize {
		guard let text, !text.isEmpty else {
			isHidden = true
			return .zero
		}
		isHidden = false
		let category = traits.preferredContentSizeCategory
		if lastFontSizeCategory != category {
			lastFontSizeCategory = category
			label.font = MediaBadgeStyle.standard.font(traits: traits)
		}
		label.text = text
		guard measureSize else { return .zero }
		let font = label.font ?? MediaBadgeStyle.standard.font(traits: traits)
		let textSize = (text as NSString).size(withAttributes: [.font: font])
		let w = ceil(textSize.width) + MediaBadgeStyle.standard.horizontal * 2
		let h = ceil(font.lineHeight) + MediaBadgeStyle.standard.vertical * 2
		return CGSize(width: w, height: h)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let hPad = MediaBadgeStyle.standard.horizontal
		let vPad = MediaBadgeStyle.standard.vertical
		label.frame = CGRect(
			x: hPad,
			y: vPad,
			width: max(0, bounds.width - hPad * 2),
			height: max(0, bounds.height - vPad * 2)
		)
	}
}

@MainActor
private final class WaterfallTopBadge: UIView {
	private static let photoSymbolImage = UIImage(systemName: "photo.on.rectangle")
	private static var symbolConfigCache: [Int: UIImage.SymbolConfiguration] = [:]

	private let iconView = UIImageView()
	private let label = UILabel()
	private var hasSymbol = false
	private var iconWidth: CGFloat = 0
	private var lastFontSizeCategory: UIContentSizeCategory?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.cornerCurve = .continuous
		layer.cornerRadius = AppRadius.badge
		iconView.tintColor = .white
		iconView.contentMode = .scaleAspectFit
		iconView.isUserInteractionEnabled = false
		iconView.isHidden = true
		addSubview(iconView)
		label.textColor = .white
		label.numberOfLines = 1
		label.isUserInteractionEnabled = false
		addSubview(label)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private static func cachedSymbolConfig(for font: UIFont) -> UIImage.SymbolConfiguration {
		let key = Int((font.pointSize * 10).rounded())
		if let cached = symbolConfigCache[key] { return cached }
		let config = UIImage.SymbolConfiguration(font: font, scale: .small)
		if symbolConfigCache.count >= 64 { symbolConfigCache.removeAll(keepingCapacity: true) }
		symbolConfigCache[key] = config
		return config
	}

	func configure(
		text: String,
		backgroundColor: UIColor,
		showsPhotoSymbol: Bool,
		traits: UITraitCollection,
		measureSize: Bool
	) -> CGSize {
		isHidden = false
		self.backgroundColor = backgroundColor
		let category = traits.preferredContentSizeCategory
		if lastFontSizeCategory != category {
			lastFontSizeCategory = category
			label.font = MediaBadgeStyle.standard.font(traits: traits, weight: .semibold)
		}
		let font = label.font ?? MediaBadgeStyle.standard.font(traits: traits, weight: .semibold)
		label.text = text
		hasSymbol = showsPhotoSymbol
		if showsPhotoSymbol {
			iconView.isHidden = false
			if iconView.image !== Self.photoSymbolImage {
				iconView.image = Self.photoSymbolImage
			}
			iconView.preferredSymbolConfiguration = Self.cachedSymbolConfig(for: font)
			iconWidth = ceil(font.pointSize * 1.15)
		} else {
			iconView.isHidden = true
			iconWidth = 0
		}
		guard measureSize else { return .zero }
		let textSize = (text as NSString).size(withAttributes: [.font: font])
		let symbolSpan = showsPhotoSymbol ? (iconWidth + MediaBadgeStyle.spacing) : 0
		let w = ceil(textSize.width) + symbolSpan + MediaBadgeStyle.standard.horizontal * 2
		let h = ceil(font.lineHeight) + MediaBadgeStyle.standard.vertical * 2
		return CGSize(width: w, height: h)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let hPad = MediaBadgeStyle.standard.horizontal
		let vPad = MediaBadgeStyle.standard.vertical
		let innerH = max(0, bounds.height - vPad * 2)
		if hasSymbol {
			iconView.frame = CGRect(x: hPad, y: vPad, width: iconWidth, height: innerH)
			let labelX = hPad + iconWidth + MediaBadgeStyle.spacing
			label.frame = CGRect(x: labelX, y: vPad, width: max(0, bounds.width - labelX - hPad), height: innerH)
		} else {
			label.frame = CGRect(x: hPad, y: vPad, width: max(0, bounds.width - hPad * 2), height: innerH)
		}
	}
}

// MARK: - Pure UIKit 120fps Waterfall Card Cell

@MainActor
final class UIKitDynamicWaterfallCardCell: UICollectionViewCell,
	UIContextMenuInteractionDelegate,
	UIGestureRecognizerDelegate,
	ZoomCoverCellProviding {
	var zoomCoverView: UIView { coverImageView.isHidden ? contentView : coverImageView }
	struct Actions {
		var onCardTap: (() -> Void)?
		var onDirectMediaPlay: (() -> Void)?
		var onOpenPost: (() -> Void)?
		var onOpenProfile: ((Int) -> Void)?
		var onRepost: (() -> Void)?
		var onLike: (() -> Void)?
		var onCopyLink: (() -> Void)? = nil
		var onDelete: (() -> Void)? = nil
	}

	private let platter = UIView()
	private let rail = UIView()
	private let node = UIView()
	private let clockLabel = UILabel()
	private let dayLabel = UILabel()
	private let coverImageView = UIImageView()
	private var coverScrimLayer: CAGradientLayer?
	private let topBadgeView = WaterfallTopBadge()
	private let directPlayButton = UIButton(type: .custom)
	private let durationBadge = WaterfallDurationBadge()

	private let repostLabel = UILabel()
	private let headlineLabel = UILabel()
	private let bodyLabel = UILabel()
	private let pollBadge = UIView()
	private let pollIcon = UIImageView()
	private let pollLabel = UILabel()

	private let authorControl = UIControl()
	private let avatarView = UIImageView()
	private let authorNameLabel = UILabel()
	private let likeButton = WaterfallLikeControl()

	private struct SurfaceStyleKey: Equatable {
		let style: UIUserInterfaceStyle
		let accentTheme: AccentTheme?
		let accentScope: AccentScope
	}

	private struct LikeRenderKey: Equatable {
		let liked: Bool
		let count: Int
		let style: UIUserInterfaceStyle
		let accentTheme: AccentTheme?
		let accentScope: AccentScope
	}

	private static let playSymbolImage = UIImage(
		systemName: "play.fill",
		withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
	)
	private static let pollChartImage = UIImage(systemName: "chart.bar.xaxis")
	private static let avatarPlaceholderImage = UIImage(systemName: "person.crop.circle.fill")

	private var activeCoverRequest: UIKitCoverPipeline.CoverRequest?
	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private weak var interactionStore: MomentInteractionStore?
	private var currentItem: DynamicFeedResult.DynamicItem?
	private var currentSummary: DynamicsWaterfallSummary?
	private var currentFrames: DynamicsWaterfallMetrics.LayoutFrames?
	private var lastAppliedWidth: CGFloat = 0
	private var lastSurfaceStyleKey: SurfaceStyleKey?
	private var lastRenderedLikeState: LikeRenderKey?
	private var lastFontSizeCategory: UIContentSizeCategory?
	private var lastBodyHasHeadline: Bool?
	private var cachedBodyFontWithHeadline: UIFont?
	private var cachedBodyFontWithoutHeadline: UIFont?
	private var durationBadgeSize: CGSize = .zero
	private var topBadgeSize: CGSize = .zero
	private var actions = Actions()

	override init(frame: CGRect) {
		super.init(frame: frame)
		setupViews()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setupViews() {
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		contentView.clipsToBounds = false
		clipsToBounds = false

		coverImageView.layer.cornerRadius = AppRadius.thumbnail
		coverImageView.layer.cornerCurve = .continuous
		platter.layer.allowsGroupOpacity = false
		contentView.addSubview(platter)
		rail.backgroundColor = AppDivider.standard.color
		node.layer.cornerRadius = 4
		clockLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
		dayLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
		dayLabel.textColor = .secondaryLabel
		for label in [clockLabel, dayLabel] {
			label.textAlignment = .right
		}
		for view in [rail, node, clockLabel, dayLabel] {
			view.isUserInteractionEnabled = false
			contentView.addSubview(view)
		}

		let cardTap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
		cardTap.delegate = self
		platter.addGestureRecognizer(cardTap)
		platter.addInteraction(UIContextMenuInteraction(delegate: self))

		coverImageView.contentMode = .scaleAspectFill
		coverImageView.clipsToBounds = true
		coverImageView.backgroundColor = .secondarySystemFill
		platter.addSubview(coverImageView)

		topBadgeView.isHidden = true
		platter.addSubview(topBadgeView)

		directPlayButton.backgroundColor = UIColor.black.withAlphaComponent(0.58)
		directPlayButton.layer.cornerRadius = 14
		directPlayButton.layer.cornerCurve = .continuous
		directPlayButton.layer.borderWidth = 0.5
		directPlayButton.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
		directPlayButton.setImage(Self.playSymbolImage, for: .normal)
		directPlayButton.tintColor = .white
		directPlayButton.isHidden = true
		directPlayButton.accessibilityLabel = String(localized: "Play Video")
		directPlayButton.addTarget(self, action: #selector(handleDirectPlayTap), for: .touchUpInside)
		platter.addSubview(directPlayButton)

		durationBadge.isHidden = true
		platter.addSubview(durationBadge)

		repostLabel.numberOfLines = 1
		repostLabel.lineBreakMode = .byTruncatingTail
		platter.addSubview(repostLabel)

		headlineLabel.textColor = .label
		headlineLabel.lineBreakMode = .byTruncatingTail
		platter.addSubview(headlineLabel)

		bodyLabel.lineBreakMode = .byTruncatingTail
		platter.addSubview(bodyLabel)

		pollBadge.backgroundColor = .tertiarySystemFill
		pollBadge.layer.cornerRadius = 6
		pollBadge.layer.cornerCurve = .continuous
		pollBadge.isUserInteractionEnabled = false
		pollBadge.isHidden = true
		platter.addSubview(pollBadge)

		pollIcon.image = Self.pollChartImage
		pollIcon.contentMode = .scaleAspectFit
		pollBadge.addSubview(pollIcon)

		pollLabel.font = .systemFont(ofSize: 11, weight: .medium)
		pollLabel.textColor = .secondaryLabel
		pollLabel.lineBreakMode = .byTruncatingTail
		pollBadge.addSubview(pollLabel)

		authorControl.addTarget(self, action: #selector(handleAuthorTap), for: .touchUpInside)
		platter.addSubview(authorControl)

		avatarView.contentMode = .scaleAspectFill
		avatarView.clipsToBounds = true
		avatarView.backgroundColor = .tertiarySystemFill
		avatarView.layer.cornerRadius = DynamicsWaterfallMetrics.avatarSize / 2
		avatarView.layer.borderWidth = 0.5
		avatarView.isUserInteractionEnabled = false
		authorControl.addSubview(avatarView)

		authorNameLabel.textColor = .label
		authorNameLabel.numberOfLines = 1
		authorNameLabel.lineBreakMode = .byTruncatingTail
		authorNameLabel.isUserInteractionEnabled = false
		authorControl.addSubview(authorNameLabel)

		likeButton.addTarget(self, action: #selector(handleLikeTap), for: .touchUpInside)
		platter.addSubview(likeButton)

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
		]) { (self: UIKitDynamicWaterfallCardCell, _) in
			self.applySurfaceColors()
			if let summary = self.currentSummary {
				self.currentFrames = nil
				self.applyTypography(summary: summary)
				self.configureBadges(summary)
				self.refreshLikeAppearance()
				self.setNeedsLayout()
			}
		}
		applySurfaceColors()
	}

	func configure(
		item: DynamicFeedResult.DynamicItem,
		summary: DynamicsWaterfallSummary,
		frames: DynamicsWaterfallMetrics.LayoutFrames,
		columnWidth: CGFloat,
		interactionStore: MomentInteractionStore?,
		actions: Actions
	) {
		self.currentItem = item
		self.currentSummary = summary
		self.currentFrames = frames
		self.lastAppliedWidth = columnWidth
		self.interactionStore = interactionStore
		self.actions = actions

		applySurfaceColors()
		applyTypography(summary: summary)
		configureCoverAndBadges(summary: summary, coverSize: frames.coverFrame.size)
		configureTimestamp(summary)
		configureAuthor(summary: summary)
		refreshLikeAppearance()
		setNeedsLayout()
	}

	var displayedItemID: String? { currentItem?.id }

	func refreshLikeStateFromStore() {
		if refreshLikeAppearance() {
			setNeedsLayout()
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		platter.layer.removeAllAnimations()
		platter.alpha = 1.0
		UIKitCoverPipeline.cancel(on: coverImageView, activeRequest: &activeCoverRequest)
		UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
		coverImageView.image = nil
		avatarView.image = nil
		currentItem = nil
		currentSummary = nil
		currentFrames = nil
		interactionStore = nil
		actions = Actions()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = contentView.bounds.width
		let gutter = DynamicsWaterfallMetrics.railWidth(for: width)
		let center = DynamicsWaterfallMetrics.authorHeight / 2
		let axis = gutter - 14
		let lineWidth = AppDivider.thickness(traitCollection)
		rail.frame = CGRect(x: axis, y: 0, width: lineWidth,
							height: contentView.bounds.height + DynamicsWaterfallCollectionLayout.rowSpacing)
		node.frame = CGRect(x: axis - 4, y: center - 4, width: 8, height: 8)
		clockLabel.frame = CGRect(x: 0, y: center - (dayLabel.text == nil ? 9 : 16), width: axis - 10, height: 18)
		dayLabel.frame = CGRect(x: 0, y: center + 3, width: axis - 10, height: 14)
		platter.frame = CGRect(x: gutter, y: 0, width: max(0, width - gutter), height: contentView.bounds.height)
		guard let summary = currentSummary else { return }
		let frames: DynamicsWaterfallMetrics.LayoutFrames
		if let cached = currentFrames, abs(width - lastAppliedWidth) < 0.5 {
			frames = cached
		} else {
			let recomputed = DynamicsWaterfallMetrics.computeLayout(
				summary: summary,
				columnWidth: width,
				traits: traitCollection
			)
			currentFrames = recomputed
			lastAppliedWidth = width
			frames = recomputed
		}

		coverImageView.frame = frames.coverFrame
		layoutCoverScrim(coverFrame: frames.coverFrame)
		layoutBadgesOnCover(coverFrame: frames.coverFrame)

		repostLabel.frame = frames.repostFrame
		headlineLabel.frame = frames.headlineFrame
		bodyLabel.frame = frames.bodyFrame

		if !pollBadge.isHidden {
			pollBadge.frame = frames.pollFrame
			pollIcon.frame = CGRect(x: 7, y: 5, width: 13, height: 14)
			pollLabel.frame = CGRect(
				x: 24,
				y: 0,
				width: max(0, frames.pollFrame.width - 30),
				height: frames.pollFrame.height
			)
		}

		let header = frames.authorFrame
		let likeWidth = max(44, likeButton.requiredWidth)
		likeButton.frame = CGRect(
			x: header.maxX - likeWidth,
			y: header.midY - 22,
			width: likeWidth,
			height: 44
		)

		let authorWidth = max(24, likeButton.frame.minX - header.minX - 6)
		authorControl.frame = CGRect(
			x: header.minX,
			y: header.midY - 22,
			width: authorWidth,
			height: 44
		)
		let avatarY = (authorControl.bounds.height - DynamicsWaterfallMetrics.avatarSize) / 2
		avatarView.frame = CGRect(
			x: 0,
			y: avatarY,
			width: DynamicsWaterfallMetrics.avatarSize,
			height: DynamicsWaterfallMetrics.avatarSize
		)
		let nameX = DynamicsWaterfallMetrics.avatarSize + 6
		authorNameLabel.frame = CGRect(
			x: nameX,
			y: 0,
			width: max(0, authorWidth - nameX),
			height: authorControl.bounds.height
		)
	}

	private func layoutCoverScrim(coverFrame: CGRect) {
		let needsScrim = coverFrame.height > 20 && (!durationBadge.isHidden || !directPlayButton.isHidden)
		guard needsScrim else {
			coverScrimLayer?.isHidden = true
			return
		}
		let gradient: CAGradientLayer
		if let existing = coverScrimLayer {
			gradient = existing
		} else {
			gradient = CAGradientLayer()
			gradient.startPoint = CGPoint(x: 0.5, y: 0.0)
			gradient.endPoint = CGPoint(x: 0.5, y: 1.0)
			gradient.colors = [
				UIColor.clear.cgColor,
				UIColor.black.withAlphaComponent(0.14).cgColor,
				UIColor.black.withAlphaComponent(0.48).cgColor,
			]
			gradient.locations = [0.0, 0.45, 1.0]
			gradient.cornerRadius = AppRadius.thumbnail
			gradient.cornerCurve = .continuous
			gradient.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
			// Sibling above coverImageView.layer so coverImageView stays sublayer-free (zero offscreen render pass).
			platter.layer.insertSublayer(gradient, above: coverImageView.layer)
			coverScrimLayer = gradient
		}
		gradient.isHidden = false
		let scrimH = min(44, coverFrame.height)
		let targetFrame = CGRect(
			x: coverFrame.minX,
			y: coverFrame.maxY - scrimH,
			width: coverFrame.width,
			height: scrimH
		)
		if gradient.frame != targetFrame {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			gradient.frame = targetFrame
			CATransaction.commit()
		}
	}

	// MARK: - Subview Configuration

	private func applySurfaceColors() {
		let accentStore = AccentStore.shared
		let styleKey = SurfaceStyleKey(
			style: traitCollection.userInterfaceStyle,
			accentTheme: accentStore.theme,
			accentScope: accentStore.scope
		)
		guard lastSurfaceStyleKey != styleKey else { return }
		lastSurfaceStyleKey = styleKey

		avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.30).resolvedColor(with: traitCollection).cgColor
		let accent = UIColor.biliAccent
		node.backgroundColor = accent
		repostLabel.textColor = accent
		pollIcon.tintColor = accent
	}

	private func applyTypography(summary: DynamicsWaterfallSummary) {
		let traits = traitCollection
		let category = traits.preferredContentSizeCategory
		if lastFontSizeCategory != category {
			lastFontSizeCategory = category
			lastBodyHasHeadline = nil
			repostLabel.font = DynamicsWaterfallMetrics.repostFont(traits: traits)
			headlineLabel.font = DynamicsWaterfallMetrics.headlineFont(traits: traits)
			cachedBodyFontWithHeadline = DynamicsWaterfallMetrics.bodyFont(hasHeadline: true, traits: traits)
			cachedBodyFontWithoutHeadline = DynamicsWaterfallMetrics.bodyFont(hasHeadline: false, traits: traits)
			authorNameLabel.font = UIKitFeedFont.systemFont(
				textStyle: .subheadline,
				weight: .semibold,
				traitCollection: traits
			)
		}

		repostLabel.isHidden = summary.repostHeader == nil
		repostLabel.text = summary.repostHeader

		let hasHeadline = summary.headlineText != nil
		headlineLabel.isHidden = !hasHeadline
		headlineLabel.text = summary.headlineText
		headlineLabel.numberOfLines = 2

		let hasBody = summary.bodyText != nil
		bodyLabel.isHidden = !hasBody
		bodyLabel.text = summary.bodyText
		if lastBodyHasHeadline != hasHeadline {
			lastBodyHasHeadline = hasHeadline
			bodyLabel.font = hasHeadline ? cachedBodyFontWithHeadline : cachedBodyFontWithoutHeadline
			bodyLabel.textColor = hasHeadline ? .secondaryLabel : .label
		}
		bodyLabel.numberOfLines = (!hasHeadline && summary.coverURL == nil) ? 5 : (hasHeadline ? 2 : 3)

		let hasPoll = summary.pollTitle != nil
		pollBadge.isHidden = !hasPoll
		pollLabel.text = summary.pollTitle
	}

	private func configureCoverAndBadges(summary: DynamicsWaterfallSummary, coverSize: CGSize) {
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		if let coverURL = summary.coverURL, coverSize.width > 1, coverSize.height > 1 {
			coverImageView.isHidden = false
			let req = UIKitCoverPipeline.request(
				urlString: coverURL,
				drawnBox: coverSize,
				displayMode: .fill,
				requestsServerCrop: true,
				scale: scale
			)
			UIKitCoverPipeline.apply(to: coverImageView, request: req, activeRequest: &activeCoverRequest)
		} else {
			UIKitCoverPipeline.cancel(on: coverImageView, activeRequest: &activeCoverRequest)
			coverImageView.image = nil
			coverImageView.isHidden = true
		}

		configureBadges(summary)
	}

	private struct BadgeSizeCacheKey: Hashable {
		let text: String
		let hasSymbol: Bool
		let sizeCategory: UIContentSizeCategory
	}

	private static var badgeSizeCache: [BadgeSizeCacheKey: CGSize] = [:]

	private func cachedBadgeSize(text: String, hasSymbol: Bool) -> CGSize? {
		let key = BadgeSizeCacheKey(
			text: text,
			hasSymbol: hasSymbol,
			sizeCategory: traitCollection.preferredContentSizeCategory
		)
		return Self.badgeSizeCache[key]
	}

	private func storeBadgeSize(_ size: CGSize, text: String, hasSymbol: Bool) {
		let key = BadgeSizeCacheKey(
			text: text,
			hasSymbol: hasSymbol,
			sizeCategory: traitCollection.preferredContentSizeCategory
		)
		if Self.badgeSizeCache.count >= 256 { Self.badgeSizeCache.removeAll(keepingCapacity: true) }
		Self.badgeSizeCache[key] = size
	}

	private func configureBadges(_ summary: DynamicsWaterfallSummary) {
		directPlayButton.isHidden = true
		topBadgeView.isHidden = true
		durationBadge.isHidden = true
		guard !coverImageView.isHidden else { return }

		if let durationText = summary.bottomDuration, !durationText.isEmpty {
			if let cached = cachedBadgeSize(text: durationText, hasSymbol: false) {
				_ = durationBadge.configure(text: durationText, traits: traitCollection, measureSize: false)
				durationBadgeSize = cached
			} else {
				let measured = durationBadge.configure(text: durationText, traits: traitCollection, measureSize: true)
				storeBadgeSize(measured, text: durationText, hasSymbol: false)
				durationBadgeSize = measured
			}
		}
		guard let badge = summary.topBadge else { return }
		switch badge {
		case .videoPlay:
			directPlayButton.isHidden = actions.onDirectMediaPlay == nil
			return
		case .photoCount(let count):
			let text = String(count)
			if let cached = cachedBadgeSize(text: text, hasSymbol: true) {
				_ = topBadgeView.configure(
					text: text, backgroundColor: MediaBadgeStyle.fill,
					showsPhotoSymbol: true, traits: traitCollection, measureSize: false
				)
				topBadgeSize = cached
			} else {
				let measured = topBadgeView.configure(
					text: text, backgroundColor: MediaBadgeStyle.fill,
					showsPhotoSymbol: true, traits: traitCollection, measureSize: true
				)
				storeBadgeSize(measured, text: text, hasSymbol: true)
				topBadgeSize = measured
			}
		case .label(let text, let isAccent):
			let bg: UIColor = isAccent ? .biliAccent : MediaBadgeStyle.fill
			if let cached = cachedBadgeSize(text: text, hasSymbol: false) {
				_ = topBadgeView.configure(
					text: text, backgroundColor: bg,
					showsPhotoSymbol: false, traits: traitCollection, measureSize: false
				)
				topBadgeSize = cached
			} else {
				let measured = topBadgeView.configure(
					text: text, backgroundColor: bg,
					showsPhotoSymbol: false, traits: traitCollection, measureSize: true
				)
				storeBadgeSize(measured, text: text, hasSymbol: false)
				topBadgeSize = measured
			}
		}
	}

	private func layoutBadgesOnCover(coverFrame: CGRect) {
		guard !coverImageView.isHidden, coverFrame.height > 1 else { return }

		if !durationBadge.isHidden, durationBadgeSize.width > 0, durationBadgeSize.height > 0 {
			durationBadge.frame = CGRect(
				x: coverFrame.maxX - durationBadgeSize.width - 6,
				y: coverFrame.maxY - durationBadgeSize.height - 6,
				width: durationBadgeSize.width,
				height: durationBadgeSize.height
			)
		}

		if !directPlayButton.isHidden {
			directPlayButton.frame = CGRect(
				x: coverFrame.maxX - 34,
				y: coverFrame.minY + 6,
				width: 28,
				height: 28
			)
		}

		if !topBadgeView.isHidden {
			topBadgeView.frame = CGRect(x: coverFrame.maxX - topBadgeSize.width - 6, y: coverFrame.minY + 6,
										width: topBadgeSize.width, height: topBadgeSize.height)
		}
	}

	private func configureTimestamp(_ summary: DynamicsWaterfallSummary) {
		clockLabel.text = summary.clockText
		dayLabel.text = summary.dayText
	}

	private func configureAuthor(summary: DynamicsWaterfallSummary) {
		authorNameLabel.text = summary.authorName
		authorControl.isEnabled = summary.authorMID != nil
		let scale = max(1, traitCollection.displayScale)
		if let face = summary.authorFace, !face.isEmpty {
			let req = UIKitCoverPipeline.avatarRequest(
				urlString: face,
				pointSize: DynamicsWaterfallMetrics.avatarSize,
				scale: scale
			)
			UIKitCoverPipeline.apply(
				to: avatarView,
				request: req,
				activeRequest: &activeAvatarRequest,
				placeholderImage: Self.avatarPlaceholderImage
			)
			avatarView.tintColor = .tertiaryLabel
		} else {
			UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
			avatarView.image = Self.avatarPlaceholderImage
			avatarView.tintColor = .tertiaryLabel
		}
	}

	private func currentLikeState() -> (liked: Bool, count: Int) {
		if let item = currentItem, let store = interactionStore {
			return store.likeState(for: item)
		}
		return (currentSummary?.fallbackLiked ?? false, currentSummary?.fallbackLikeCount ?? 0)
	}

	@discardableResult
	private func refreshLikeAppearance() -> Bool {
		let state = currentLikeState()
		let accentStore = AccentStore.shared
		let renderKey = LikeRenderKey(
			liked: state.liked,
			count: state.count,
			style: traitCollection.userInterfaceStyle,
			accentTheme: accentStore.theme,
			accentScope: accentStore.scope
		)
		guard lastRenderedLikeState != renderKey else { return false }
		lastRenderedLikeState = renderKey

		let accent = UIColor.biliAccent
		let color: UIColor = state.liked ? accent : .secondaryLabel
		likeButton.configure(liked: state.liked, count: state.count, color: color)
		likeButton.accessibilityLabel = ContentActionKind.like.title
		return true
	}

	// MARK: - Actions & Context Menu

	private func isTouchInsideControl(_ touch: UITouch) -> Bool {
		var view = touch.view
		while let current = view, current !== platter {
			if current is UIControl { return true }
			view = current.superview
		}
		return false
	}

	override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		true
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
		!isTouchInsideControl(touch)
	}

	@objc private func handleCardTap() {
		actions.onCardTap?()
	}

	@objc private func handleDirectPlayTap() {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		actions.onDirectMediaPlay?()
	}

	@objc private func handleAuthorTap() {
		guard let mid = currentSummary?.authorMID else { return }
		actions.onOpenProfile?(mid)
	}

	@objc private func handleLikeTap() {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		actions.onLike?()
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let summary = currentSummary else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return UIMenu(children: []) }
			var children: [UIMenuElement] = []
			if summary.postID != nil, let onOpenPost = self.actions.onOpenPost {
				children.append(UIAction(
					title: String(localized: "View Moment & Comments"),
					image: UIImage(systemName: "bubble.right")
				) { _ in onOpenPost() })
			}
			if let onCopyLink = self.actions.onCopyLink {
				children.append(UIAction(
					title: String(localized: "Copy Link"),
					image: UIImage(systemName: "link")
				) { _ in onCopyLink() })
			}
			if let onRepost = self.actions.onRepost {
				children.append(UIAction(
					title: ContentActionKind.repost.title,
					image: UIImage(systemName: ContentActionKind.repost.symbol())
				) { _ in onRepost() })
			}
			if let mid = summary.authorMID, let onOpenProfile = self.actions.onOpenProfile {
				children.append(UIAction(
					title: String(localized: "UP Space"),
					image: UIImage(systemName: "person.circle")
				) { _ in onOpenProfile(mid) })
			}
			if let onDelete = self.actions.onDelete {
				children.append(UIAction(
					title: String(localized: "Delete"),
					image: UIImage(systemName: "trash"),
					attributes: .destructive
				) { _ in onDelete() })
			}
			return UIMenu(children: children)
		}
	}
}

// MARK: - Compact Skeleton Cell for Waterfall Loading

@MainActor
final class UIKitDynamicWaterfallSkeletonCell: UICollectionViewCell {
	private let platter = UIView()
	private let coverBlock = UIView()
	private let titleLine1 = UIView()
	private let titleLine2 = UIView()
	private let avatarCircle = UIView()
	private let authorLine = UIView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		coverBlock.layer.cornerRadius = AppRadius.thumbnail
		coverBlock.layer.cornerCurve = .continuous
		contentView.addSubview(platter)

		for block in [coverBlock, titleLine1, titleLine2, avatarCircle, authorLine] {
			block.backgroundColor = .tertiarySystemFill
			platter.addSubview(block)
		}
		titleLine1.layer.cornerRadius = 4
		titleLine2.layer.cornerRadius = 4
		avatarCircle.layer.cornerRadius = 10
		authorLine.layer.cornerRadius = 4
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(accessibilityLabel: String?) {
		isAccessibilityElement = accessibilityLabel != nil
		self.accessibilityLabel = accessibilityLabel
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let gutter = DynamicsWaterfallMetrics.railWidth(for: contentView.bounds.width)
		platter.frame = CGRect(x: gutter, y: 0, width: max(0, contentView.bounds.width - gutter), height: contentView.bounds.height)
		let w = platter.bounds.width
		let h = platter.bounds.height
		let header = DynamicsWaterfallMetrics.authorHeight
		let avatar = DynamicsWaterfallMetrics.avatarSize
		avatarCircle.layer.cornerRadius = avatar / 2
		avatarCircle.frame = CGRect(x: 0, y: (header - avatar) / 2, width: avatar, height: avatar)
		authorLine.frame = CGRect(x: avatar + 6, y: header / 2 - 5, width: min(72, max(20, w - 56)), height: 10)
		coverBlock.frame = CGRect(x: 0, y: header, width: w, height: max(0, h - header - 48))
		titleLine1.frame = CGRect(x: 0, y: coverBlock.frame.maxY + 8, width: w, height: 12)
		titleLine2.frame = CGRect(x: 0, y: titleLine1.frame.maxY + 5, width: w * 0.65, height: 12)
	}
}

// MARK: - True Staggered Masonry Collection Layout

@MainActor
final class DynamicsWaterfallCollectionLayout: UICollectionViewLayout {
	struct MetricsProvider {
		struct ItemsIdentity {
			let ids: [String]
			let heightEpoch: UInt64
		}

		let sectionIdentifier: (Int) -> String?
		let peopleHeaderHeight: () -> CGFloat
		let itemHeight: (IndexPath, CGFloat) -> CGFloat
		// Identifiers of the "items" section in display order. While `heightEpoch` is unchanged, an
		// identifier's height for a given column width and content size category must never change.
		let itemsIdentity: () -> ItemsIdentity?
		let itemHeightForID: (String, CGFloat) -> CGFloat
		let skeletonHeight: (Int, CGFloat) -> CGFloat
		let feedbackHeight: (CGFloat) -> CGFloat
	}

	// Everything the frames of the "items" section depend on, so a later pass can prove they are still valid.
	private struct PreparedItems {
		let containerWidth: CGFloat
		let columns: Columns
		let sizeCategory: UIContentSizeCategory
		let section: Int
		let originY: CGFloat
		let leadingCount: Int
		let ids: [String]
		let heightEpoch: UInt64
		let columnHeights: [CGFloat]
		let trailing: [UICollectionViewLayoutAttributes]
	}

	var provider: MetricsProvider?

	private static let stripeHeight: CGFloat = 512

	private var cachedAttributes: [IndexPath: UICollectionViewLayoutAttributes] = [:]
	private var orderedAttributes: [UICollectionViewLayoutAttributes] = []
	private var stripeBuckets: [Int: [UICollectionViewLayoutAttributes]] = [:]
	private var contentHeight: CGFloat = 0
	private var lastPreparedWidth: CGFloat = 0
	private var preparedItems: PreparedItems?
	/// Whether the last `prepare()` kept the prepared items and laid out only an appended tail.
	private(set) var lastPrepareWasIncremental = false

	static let columnSpacing: CGFloat = 24
	private static let minimumColumnWidth: CGFloat = 300
	static let rowSpacing: CGFloat = 8

	static func columnCount(for availableWidth: CGFloat, isAccessibilityCategory: Bool) -> Int {
		guard availableWidth.isFinite, availableWidth > 0 else { return 1 }
		let minimum = isAccessibilityCategory ? 440 : minimumColumnWidth
		let usable = availableWidth - 2 * FeedColumnPolicy.horizontalMargin(for: availableWidth)
		return max(1, Int((usable + columnSpacing) / (minimum + columnSpacing)))
	}

	struct Columns: Equatable {
		let origins: [CGFloat]
		let width: CGFloat
	}

	static func columns(width: CGFloat, division: CGRect?, accessibility: Bool) -> Columns {
		let inset = FeedColumnPolicy.horizontalMargin(for: width)
		let gap = columnSpacing
		if let division, division.midX > 0, division.midX < width {
			let inset = AppSpacing.m
			let left = division.minX - AppSpacing.tight
			let right = division.maxX + AppSpacing.tight
			let side = min(left, width - right) - inset
			let widest = max(left, width - right) - inset
			if side >= minimumColumnWidth || (side >= 240 && widest < minimumColumnWidth) {
				let count = !accessibility && side >= 2 * minimumColumnWidth + gap ? 2 : 1
				let card = floor((side - CGFloat(count - 1) * gap) / CGFloat(count))
				let span = CGFloat(count) * card + CGFloat(count - 1) * gap
				let offsets = (0..<count).map { CGFloat($0) * (card + gap) }
				return Columns(origins: offsets.map { left - span + $0 } + offsets.map { right + $0 }, width: card)
			}
			// A partial window may leave only one usable pane. Keep every card in that pane.
			let useLeft = left >= width - right
			let origin = useLeft ? inset : right
			let available = (useLeft ? left : width - right) - inset
			if available > 0 {
				let count = !accessibility && available >= 2 * minimumColumnWidth + gap ? 2 : 1
				let card = floor((available - CGFloat(count - 1) * gap) / CGFloat(count))
				return Columns(origins: (0..<count).map { origin + CGFloat($0) * (card + gap) }, width: max(1, card))
			}
		}
		let count = columnCount(for: width, isAccessibilityCategory: accessibility)
		let card = max(1, floor((width - inset * 2 - CGFloat(count - 1) * gap) / CGFloat(count)))
		return Columns(origins: (0..<count).map { inset + CGFloat($0) * (card + gap) }, width: card)
	}

	static func columnWidth(for containerWidth: CGFloat, isAccessibilityCategory: Bool) -> CGFloat {
		columns(width: containerWidth, division: nil, accessibility: isAccessibilityCategory).width
	}

	static func columns(in view: UICollectionView) -> Columns {
		columns(width: view.bounds.width, division: view.activeVerticalDivision?.offsetBy(dx: -view.bounds.minX, dy: 0),
				accessibility: view.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}

	private static func stripes(for frame: CGRect) -> ClosedRange<Int> {
		let minStripe = Int(floor(frame.minY / stripeHeight))
		let maxStripe = Int(floor(max(frame.minY, frame.maxY) / stripeHeight))
		return minStripe...maxStripe
	}

	private func indexAttribute(_ attr: UICollectionViewLayoutAttributes) {
		cachedAttributes[attr.indexPath] = attr
		orderedAttributes.append(attr)
		for stripe in Self.stripes(for: attr.frame) {
			stripeBuckets[stripe, default: []].append(attr)
		}
	}

	private func removeTrailingAttributes(_ attributes: [UICollectionViewLayoutAttributes]) {
		for attr in attributes {
			cachedAttributes[attr.indexPath] = nil
			for stripe in Self.stripes(for: attr.frame) {
				stripeBuckets[stripe]?.removeAll { $0 === attr }
			}
		}
		orderedAttributes.removeLast(attributes.count)
	}

	private func placeWaterfallItem(
		at indexPath: IndexPath, height: CGFloat, columns: Columns, columnHeights: inout [CGFloat]
	) {
		let targetCol = columnHeights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
		let attr = UICollectionViewLayoutAttributes(forCellWith: indexPath)
		attr.frame = CGRect(
			x: columns.origins[targetCol], y: columnHeights[targetCol], width: columns.width, height: height
		)
		indexAttribute(attr)
		columnHeights[targetCol] = attr.frame.maxY + Self.rowSpacing
	}

	private static func fullWidthFrame(
		kind: String, y: CGFloat, fullWidth: CGFloat, horizontalInset: CGFloat, provider: MetricsProvider
	) -> (frame: CGRect, nextY: CGFloat) {
		switch kind {
		case "peopleHeader":
			let frame = CGRect(x: horizontalInset, y: y, width: fullWidth, height: provider.peopleHeaderHeight())
			return (frame, frame.maxY + 8)
		case "feedback":
			let frame = CGRect(x: horizontalInset, y: y + 12, width: fullWidth,
							   height: provider.feedbackHeight(fullWidth))
			return (frame, frame.maxY + 12)
		default:
			let frame = CGRect(x: horizontalInset, y: y, width: fullWidth, height: 64)
			return (frame, frame.maxY)
		}
	}

	private func placeFullWidthSection(
		_ section: Int, kind: String, y: CGFloat, fullWidth: CGFloat, horizontalInset: CGFloat, provider: MetricsProvider
	) -> CGFloat {
		let placed = Self.fullWidthFrame(kind: kind, y: y, fullWidth: fullWidth, horizontalInset: horizontalInset, provider: provider)
		let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: section))
		attr.frame = placed.frame
		indexAttribute(attr)
		return placed.nextY
	}

	override func prepare() {
		super.prepare()
		let trace = FeedPerformanceSignposts.start("WaterfallLayout")
		defer { FeedPerformanceSignposts.finish("WaterfallLayout", trace) }
		lastPrepareWasIncremental = false
		guard let collectionView, let provider, collectionView.bounds.width > 1 else {
			resetPreparedLayout()
			return
		}
		let containerWidth = collectionView.bounds.width
		lastPreparedWidth = containerWidth

		let columns = Self.columns(in: collectionView)
		let identity = provider.itemsIdentity()
		if let identity,
		   appendToPreparedItems(
			   identity, in: collectionView, provider: provider, columns: columns, containerWidth: containerWidth
		   ) {
			lastPrepareWasIncremental = true
			return
		}
		resetPreparedLayout()

		let colWidth = columns.width
		let horizontalInset = FeedColumnPolicy.feedMargin(for: containerWidth, divided: collectionView.activeVerticalDivision != nil)
		let fullWidth = max(1, containerWidth - horizontalInset * 2)

		var currentY: CGFloat = 6
		var canAppendLater = identity != nil
		var record: (section: Int, originY: CGFloat, leadingCount: Int, columnHeights: [CGFloat], endCount: Int)?

		for section in 0..<collectionView.numberOfSections {
			let itemCount = collectionView.numberOfItems(inSection: section)
			guard itemCount > 0 else { continue }
			let kind = provider.sectionIdentifier(section) ?? ""

			switch kind {
			case "items", "skeletons":
				// Heights come from the recorded identifiers, so the record stays true to these frames.
				let ids = kind == "items" && record == nil && identity?.ids.count == itemCount ? identity?.ids : nil
				let leadingCount = orderedAttributes.count
				var colHeights = Array(repeating: currentY, count: max(1, columns.origins.count))
				for item in 0..<itemCount {
					let indexPath = IndexPath(item: item, section: section)
					let h: CGFloat = if let ids {
						provider.itemHeightForID(ids[item], colWidth)
					} else if kind == "items" {
						provider.itemHeight(indexPath, colWidth)
					} else {
						provider.skeletonHeight(item, colWidth)
					}
					placeWaterfallItem(at: indexPath, height: h, columns: columns, columnHeights: &colHeights)
				}
				if ids != nil {
					record = (section, currentY, leadingCount, colHeights, orderedAttributes.count)
				} else {
					canAppendLater = false
				}
				currentY = (colHeights.max() ?? currentY) + 4

			default:
				currentY = placeFullWidthSection(
					section, kind: kind, y: currentY, fullWidth: fullWidth, horizontalInset: horizontalInset, provider: provider
				)
			}
		}

		contentHeight = currentY + 16
		if canAppendLater, let identity, let record {
			preparedItems = PreparedItems(
				containerWidth: containerWidth,
				columns: columns,
				sizeCategory: collectionView.traitCollection.preferredContentSizeCategory,
				section: record.section,
				originY: record.originY,
				leadingCount: record.leadingCount,
				ids: identity.ids,
				heightEpoch: identity.heightEpoch,
				columnHeights: record.columnHeights,
				trailing: Array(orderedAttributes[record.endCount...])
			)
		}
	}

	private func resetPreparedLayout() {
		cachedAttributes.removeAll(keepingCapacity: true)
		orderedAttributes.removeAll(keepingCapacity: true)
		stripeBuckets.removeAll(keepingCapacity: true)
		contentHeight = 0
		preparedItems = nil
	}

	/// Keeps the prepared frames and lays out only the appended tail. Returns false, leaving every
	/// cache untouched, unless the prepared items are provably an unchanged prefix of the current ones.
	private func appendToPreparedItems(
		_ identity: MetricsProvider.ItemsIdentity,
		in collectionView: UICollectionView,
		provider: MetricsProvider,
		columns: Columns,
		containerWidth: CGFloat
	) -> Bool {
		let sectionCount = collectionView.numberOfSections
		guard let prepared = preparedItems,
			  prepared.containerWidth == containerWidth,
			  prepared.columns == columns,
			  prepared.sizeCategory == collectionView.traitCollection.preferredContentSizeCategory,
			  prepared.heightEpoch == identity.heightEpoch,
			  prepared.section < sectionCount,
			  provider.sectionIdentifier(prepared.section) == "items",
			  collectionView.numberOfItems(inSection: prepared.section) == identity.ids.count,
			  identity.ids.count >= prepared.ids.count,
			  identity.ids.starts(with: prepared.ids) else { return false }

		let horizontalInset = FeedColumnPolicy.feedMargin(for: containerWidth, divided: collectionView.activeVerticalDivision != nil)
		let fullWidth = max(1, containerWidth - horizontalInset * 2)
		var currentY: CGFloat = 6
		var leadingCount = 0
		for section in 0..<prepared.section {
			guard collectionView.numberOfItems(inSection: section) > 0 else { continue }
			let kind = provider.sectionIdentifier(section) ?? ""
			guard kind != "items", kind != "skeletons" else { return false }
			let placed = Self.fullWidthFrame(kind: kind, y: currentY, fullWidth: fullWidth, horizontalInset: horizontalInset, provider: provider)
			guard cachedAttributes[IndexPath(item: 0, section: section)]?.frame == placed.frame else { return false }
			currentY = placed.nextY
			leadingCount += 1
		}
		guard currentY == prepared.originY, leadingCount == prepared.leadingCount else { return false }

		var trailingSections: [(section: Int, kind: String)] = []
		for section in (prepared.section + 1)..<sectionCount {
			guard collectionView.numberOfItems(inSection: section) > 0 else { continue }
			let kind = provider.sectionIdentifier(section) ?? ""
			guard kind != "items", kind != "skeletons" else { return false }
			trailingSections.append((section, kind))
		}

		// UIKit can invalidate the entire layout for a batch update. Only reuse
		// the verified prefix when items or a trailing loading section changed.
		guard identity.ids.count > prepared.ids.count ||
				trailingSections.count != prepared.trailing.count else { return false }
		removeTrailingAttributes(prepared.trailing)
		var colHeights = prepared.columnHeights
		for item in prepared.ids.count..<identity.ids.count {
			placeWaterfallItem(
				at: IndexPath(item: item, section: prepared.section),
				height: provider.itemHeightForID(identity.ids[item], columns.width),
				columns: columns,
				columnHeights: &colHeights
			)
		}
		let trailingStart = orderedAttributes.count
		currentY = (colHeights.max() ?? prepared.originY) + 4
		for trailing in trailingSections {
			currentY = placeFullWidthSection(
				trailing.section, kind: trailing.kind, y: currentY, fullWidth: fullWidth, horizontalInset: horizontalInset, provider: provider
			)
		}

		contentHeight = currentY + 16
		preparedItems = PreparedItems(
			containerWidth: containerWidth,
			columns: columns,
			sizeCategory: prepared.sizeCategory,
			section: prepared.section,
			originY: prepared.originY,
			leadingCount: prepared.leadingCount,
			ids: identity.ids,
			heightEpoch: identity.heightEpoch,
			columnHeights: colHeights,
			trailing: Array(orderedAttributes[trailingStart...])
		)
		return true
	}

	override var collectionViewContentSize: CGSize {
		guard let collectionView else { return .zero }
		return CGSize(width: collectionView.bounds.width, height: contentHeight)
	}

	override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
		guard !orderedAttributes.isEmpty, rect.height > 0, rect.width > 0 else { return [] }
		// Layout clients can request all items with CGRect.infinite. Bound the scan to actual content
		// before converting to integer stripe indexes, even for off-screen and overscrolled queries.
		let visible = rect.intersection(CGRect(origin: .zero, size: collectionViewContentSize))
		guard !visible.isEmpty, visible.minY.isFinite, visible.maxY.isFinite else { return [] }
		let minStripe = Int(floor(visible.minY / Self.stripeHeight))
		let maxStripe = Int(floor(visible.maxY / Self.stripeHeight))
		if minStripe == maxStripe {
			guard let bucket = stripeBuckets[minStripe] else { return [] }
			return bucket.filter { $0.frame.intersects(rect) }
		}
		var results: [UICollectionViewLayoutAttributes] = []
		results.reserveCapacity(16)
		var seen: Set<IndexPath> = []
		seen.reserveCapacity(16)
		for stripe in minStripe...maxStripe {
			guard let bucket = stripeBuckets[stripe] else { continue }
			for attr in bucket where attr.frame.intersects(rect) {
				if seen.insert(attr.indexPath).inserted {
					results.append(attr)
				}
			}
		}
		return results
	}

	override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
		cachedAttributes[indexPath]
	}

	override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
		abs(newBounds.width - lastPreparedWidth) > 0.5
	}
}

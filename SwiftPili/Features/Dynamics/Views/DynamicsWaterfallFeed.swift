import Kingfisher
import SwiftUI
import UIKit

// MARK: - Waterfall Summary Extraction

struct DynamicsWaterfallSummary: Sendable {
    enum PrimaryTarget: Sendable {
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

    static func clampAspectRatio(width: Int?, height: Int?, fallback: CGFloat = 1.0) -> CGFloat {
        guard let w = width, let h = height, w > 0, h > 0 else { return fallback }
        let ratio = CGFloat(h) / CGFloat(w)
        let clamped = min(max(ratio, 0.65), 1.35)
        // Quantize to 0.05 buckets so Kingfisher DownsamplingImageProcessor options cache stays hot
        return (clamped * 20).rounded() / 20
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
            commentCount: commentCount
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
            result.topBadge = .label(String(localized: "Anime"), isAccent: true)
            result.headline = clean(pgc.title)
            if !isRepost, let url = pgc.resolvedURL {
                result.target = .url(url)
            }
        } else if let liveRcmd = major.liveRcmd, liveRcmd.content != nil {
            let parsed = liveRcmd.parsed
            result.coverURL = clean(parsed.cover)?.httpsURL
            result.aspectRatio = 9.0 / 16.0
            result.topBadge = .label(String(localized: "Live"), isAccent: true)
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
    nonisolated static let horizontalPadding: CGFloat = 11
    nonisolated static let topTextPaddingWithCover: CGFloat = 10
    nonisolated static let topTextPaddingWithoutCover: CGFloat = 13
    nonisolated static let bottomPadding: CGFloat = 11
    nonisolated static let textSpacing: CGFloat = 5
    nonisolated static let footerTopSpacing: CGFloat = 10
    nonisolated static let footerHeight: CGFloat = 22
    nonisolated static let pollPillHeight: CGFloat = 24
    nonisolated static let avatarSize: CGFloat = 20
    nonisolated static let cardCornerRadius: CGFloat = 14

    struct LayoutFrames: Sendable {
        let totalHeight: CGFloat
        let coverFrame: CGRect
        let repostFrame: CGRect
        let headlineFrame: CGRect
        let bodyFrame: CGRect
        let pollFrame: CGRect
        let footerFrame: CGRect
        let headlineLines: Int
        let bodyLines: Int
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
        metrics: FontMetrics
    ) -> LayoutFrames {
        let width = max(60, metrics.columnWidth)
        let innerWidth = max(20, width - horizontalPadding * 2)
        let hasCover = summary.coverURL != nil
        let coverHeight = hasCover ? (width * summary.coverAspectRatio).rounded() : 0
        let coverFrame = CGRect(x: 0, y: 0, width: width, height: coverHeight)

        var y = hasCover ? coverHeight + topTextPaddingWithCover : topTextPaddingWithoutCover
        var addedTextBlock = false

        var repostFrame: CGRect = .zero
        if let repost = summary.repostHeader, !repost.isEmpty {
            let h = ceil(metrics.repostFont.lineHeight)
            repostFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: h)
            y += h + 4
            addedTextBlock = true
        }

        let headlineLines = 2
        var headlineFrame: CGRect = .zero
        let hasHeadline = summary.headlineText != nil
        if let headline = summary.headlineText, !headline.isEmpty {
            let h = measuredTextHeight(
                text: headline,
                font: metrics.headlineFont,
                width: innerWidth,
                maxLines: headlineLines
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
            let h = measuredTextHeight(text: body, font: font, width: innerWidth, maxLines: bodyLines)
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

        y += addedTextBlock ? footerTopSpacing : 2
        let footerFrame = CGRect(x: horizontalPadding, y: y, width: innerWidth, height: footerHeight)
        let totalHeight = ceil(footerFrame.maxY + bottomPadding)

        return LayoutFrames(
            totalHeight: totalHeight,
            coverFrame: coverFrame,
            repostFrame: repostFrame,
            headlineFrame: headlineFrame,
            bodyFrame: bodyFrame,
            pollFrame: pollFrame,
            footerFrame: footerFrame,
            headlineLines: headlineLines,
            bodyLines: bodyLines
        )
    }

    private nonisolated static func measuredTextHeight(
        text: String,
        font: UIFont,
        width: CGFloat,
        maxLines: Int
    ) -> CGFloat {
        let maxHeight = ceil(font.lineHeight * CGFloat(maxLines) + 2)
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: maxHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return min(maxHeight, max(ceil(font.lineHeight), ceil(rect.height)))
    }
}

@MainActor
enum DynamicsWaterfallPrewarmCache {
    struct FrameKey: Hashable, Sendable {
        let id: String
        let widthBucket: Int
        let sizeCategory: UIContentSizeCategory
    }

    private static let maxSummaries = 240
    private static let maxFrames = 240
    private static var summaries: [String: DynamicsWaterfallSummary] = [:]
    private static var summaryOrder: [String] = []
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

    static func summary(for id: String) -> DynamicsWaterfallSummary? {
        summaries[id]
    }

    static func frames(
        for id: String,
        widthBucket: Int,
        sizeCategory: UIContentSizeCategory
    ) -> DynamicsWaterfallMetrics.LayoutFrames? {
        frames[FrameKey(id: id, widthBucket: widthBucket, sizeCategory: sizeCategory)]
    }

    static func prewarm(_ items: [DynamicFeedResult.DynamicItem]) async {
        guard !items.isEmpty else { return }
        let metrics = activeMetrics
        let existingKeys = Set(summaries.keys)
        let missing = items.filter { !existingKeys.contains(DynamicsViewModel.stableItemID($0)) }
        guard !missing.isEmpty else { return }

        let computed = await Task.detached(priority: .userInitiated) {
            var newSummaries: [(String, DynamicsWaterfallSummary)] = []
            var newFrames: [(FrameKey, DynamicsWaterfallMetrics.LayoutFrames)] = []
            newSummaries.reserveCapacity(missing.count)
            if metrics != nil { newFrames.reserveCapacity(missing.count) }
            var seen: Set<String> = []
            for item in missing {
                let id = DynamicsViewModel.stableItemID(item)
                guard seen.insert(id).inserted else { continue }
                let summary = DynamicsWaterfallSummary.extract(from: item)
                newSummaries.append((id, summary))
                if let metrics {
                    let key = FrameKey(id: id, widthBucket: metrics.widthBucket, sizeCategory: metrics.sizeCategory)
                    newFrames.append((key, DynamicsWaterfallMetrics.computeLayout(summary: summary, metrics: metrics)))
                }
            }
            return (newSummaries, newFrames)
        }.value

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
    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
    private static let heartOutlineImage = UIImage(systemName: "heart", withConfiguration: symbolConfig)?
        .withRenderingMode(.alwaysTemplate)
    private static let heartFilledImage = UIImage(systemName: "heart.fill", withConfiguration: symbolConfig)?
        .withRenderingMode(.alwaysTemplate)
    private static let regularFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let semiboldFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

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
        iconView.image = liked ? Self.heartFilledImage : Self.heartOutlineImage
        iconView.tintColor = color
        if count > 0 {
            let text = FormatUtils.viewCount(count)
            let font = liked ? Self.semiboldFont : Self.regularFont
            countLabel.isHidden = false
            countLabel.font = font
            countLabel.textColor = color
            countLabel.text = text
            let measured = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            hasCountText = true
            textWidth = measured
            requiredWidth = min(76, max(38, 4 + 13 + 3 + measured))
        } else {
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

// MARK: - Pure UIKit 120fps Waterfall Card Cell

@MainActor
final class UIKitDynamicWaterfallCardCell: UICollectionViewCell,
    UIContextMenuInteractionDelegate,
    UIGestureRecognizerDelegate {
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
    private let coverImageView = UIImageView()
    private var coverScrimLayer: CAGradientLayer?
    private let topBadgeView = UIView()
    private let topBadgeIcon = UIImageView()
    private let topBadgeLabel = UILabel()
    private let directPlayButton = UIButton(type: .custom)
    private let durationBadge = UIKitDurationBadge(isCapsule: false, horizontalPadding: 5, verticalPadding: 2)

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

    private static let durationFont = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    private static let topBadgeFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let playSymbolImage = UIImage(
        systemName: "play.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
    )
    private static let photoStackImage = UIImage(systemName: "photo.on.rectangle")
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
    private var durationBadgeSize: CGSize = .zero
    private var topBadgeTextWidth: CGFloat = 0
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

        platter.layer.cornerRadius = DynamicsWaterfallMetrics.cardCornerRadius
        platter.layer.cornerCurve = .continuous
        platter.layer.allowsGroupOpacity = false
        platter.clipsToBounds = true
        contentView.addSubview(platter)

        let cardTap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
        cardTap.delegate = self
        platter.addGestureRecognizer(cardTap)
        platter.addInteraction(UIContextMenuInteraction(delegate: self))

        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        coverImageView.backgroundColor = .secondarySystemFill
        platter.addSubview(coverImageView)

        topBadgeView.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        topBadgeView.layer.cornerRadius = 6
        topBadgeView.layer.cornerCurve = .continuous
        topBadgeView.isUserInteractionEnabled = false
        topBadgeView.isHidden = true
        platter.addSubview(topBadgeView)

        topBadgeIcon.tintColor = .white
        topBadgeIcon.contentMode = .scaleAspectFit
        topBadgeView.addSubview(topBadgeIcon)

        topBadgeLabel.textColor = .white
        topBadgeLabel.font = Self.topBadgeFont
        topBadgeView.addSubview(topBadgeLabel)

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

        authorNameLabel.textColor = .secondaryLabel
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
        platter.frame = contentView.bounds
        guard let summary = currentSummary else { return }

        let width = platter.bounds.width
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

        let footer = frames.footerFrame
        let likeWidth = likeButton.requiredWidth
        likeButton.frame = CGRect(
            x: footer.maxX - likeWidth,
            y: footer.midY - 16,
            width: likeWidth,
            height: 32
        )

        let authorWidth = max(24, likeButton.frame.minX - footer.minX - 6)
        authorControl.frame = CGRect(
            x: footer.minX,
            y: footer.midY - 16,
            width: authorWidth,
            height: 32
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
            coverImageView.layer.addSublayer(gradient)
            coverScrimLayer = gradient
        }
        gradient.isHidden = false
        let scrimH = min(44, coverFrame.height)
        let targetFrame = CGRect(x: 0, y: coverFrame.height - scrimH, width: coverFrame.width, height: scrimH)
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

        let isDark = styleKey.style == .dark
        contentView.layer.shadowOpacity = 0
        contentView.layer.shadowPath = nil
        if isDark {
            platter.backgroundColor = UIColor(white: 0.12, alpha: 1.0)
            platter.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
            platter.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        } else {
            platter.backgroundColor = .systemBackground
            platter.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
            platter.layer.borderColor = UIColor.black.withAlphaComponent(0.065).cgColor
        }
        avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.30).cgColor
        let accent = UIColor(accentStore.semanticAccent)
        repostLabel.textColor = accent
        pollIcon.tintColor = accent
    }

    private func applyTypography(summary: DynamicsWaterfallSummary) {
        let traits = traitCollection
        repostLabel.isHidden = summary.repostHeader == nil
        repostLabel.text = summary.repostHeader
        repostLabel.font = DynamicsWaterfallMetrics.repostFont(traits: traits)

        let hasHeadline = summary.headlineText != nil
        headlineLabel.isHidden = !hasHeadline
        headlineLabel.text = summary.headlineText
        headlineLabel.font = DynamicsWaterfallMetrics.headlineFont(traits: traits)
        headlineLabel.numberOfLines = 2

        let hasBody = summary.bodyText != nil
        bodyLabel.isHidden = !hasBody
        bodyLabel.text = summary.bodyText
        bodyLabel.font = DynamicsWaterfallMetrics.bodyFont(hasHeadline: hasHeadline, traits: traits)
        bodyLabel.textColor = hasHeadline ? .secondaryLabel : .label
        bodyLabel.numberOfLines = (!hasHeadline && summary.coverURL == nil) ? 5 : (hasHeadline ? 2 : 3)

        let hasPoll = summary.pollTitle != nil
        pollBadge.isHidden = !hasPoll
        pollLabel.text = summary.pollTitle

        authorNameLabel.font = UIKitFeedFont.systemFont(
            textStyle: .caption,
            weight: .regular,
            traitCollection: traits
        )
    }

    private func configureCoverAndBadges(summary: DynamicsWaterfallSummary, coverSize: CGSize) {
        let scale = max(1, traitCollection.displayScale)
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

        if coverImageView.isHidden {
            topBadgeView.isHidden = true
            directPlayButton.isHidden = true
            durationBadge.isHidden = true
            return
        }

        if let duration = summary.bottomDuration, !duration.isEmpty {
            durationBadge.isHidden = false
            durationBadge.configure(
                text: duration,
                font: Self.durationFont
            )
            let textSize = (duration as NSString).size(withAttributes: [.font: Self.durationFont])
            durationBadgeSize = CGSize(
                width: ceil(textSize.width) + 10,
                height: ceil(textSize.height) + 4
            )
        } else {
            durationBadge.isHidden = true
            durationBadgeSize = .zero
        }

        if let badge = summary.topBadge {
            switch badge {
            case .videoPlay:
                topBadgeView.isHidden = true
                topBadgeTextWidth = 0
                directPlayButton.isHidden = actions.onDirectMediaPlay == nil
            case .photoCount(let count):
                directPlayButton.isHidden = true
                topBadgeView.isHidden = false
                topBadgeView.backgroundColor = UIColor.black.withAlphaComponent(0.62)
                topBadgeIcon.isHidden = false
                topBadgeIcon.image = Self.photoStackImage
                topBadgeLabel.isHidden = false
                let text = "\(count)"
                topBadgeLabel.text = text
                topBadgeTextWidth = ceil((text as NSString).size(withAttributes: [.font: Self.topBadgeFont]).width)
            case .label(let text, let isAccent):
                directPlayButton.isHidden = true
                topBadgeView.isHidden = false
                topBadgeView.backgroundColor = isAccent
                    ? UIColor(AccentStore.shared.semanticAccent).withAlphaComponent(0.90)
                    : UIColor.black.withAlphaComponent(0.62)
                topBadgeIcon.isHidden = true
                topBadgeLabel.isHidden = false
                topBadgeLabel.text = text
                topBadgeTextWidth = ceil((text as NSString).size(withAttributes: [.font: Self.topBadgeFont]).width)
            }
        } else {
            topBadgeView.isHidden = true
            topBadgeTextWidth = 0
            directPlayButton.isHidden = true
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
                y: 6,
                width: 28,
                height: 28
            )
        }

        if !topBadgeView.isHidden {
            if topBadgeIcon.isHidden {
                let textW = topBadgeTextWidth > 0 ? topBadgeTextWidth : 18
                let badgeW = textW + 10
                topBadgeView.layer.cornerRadius = 5
                topBadgeView.frame = CGRect(x: coverFrame.maxX - badgeW - 6, y: 6, width: badgeW, height: 18)
                topBadgeLabel.frame = CGRect(x: 5, y: 0, width: textW, height: 18)
            } else {
                let textW = topBadgeTextWidth > 0 ? topBadgeTextWidth : 12
                let badgeW = 18 + textW + 7
                topBadgeView.layer.cornerRadius = 6
                topBadgeView.frame = CGRect(x: coverFrame.maxX - badgeW - 6, y: 6, width: badgeW, height: 19)
                topBadgeIcon.frame = CGRect(x: 5, y: 4, width: 11, height: 11)
                topBadgeLabel.frame = CGRect(x: 18, y: 0, width: textW, height: 19)
            }
        }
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

        let accent = UIColor(accentStore.semanticAccent)
        let color: UIColor = state.liked ? accent : .secondaryLabel
        likeButton.configure(liked: state.liked, count: state.count, color: color)
        likeButton.accessibilityLabel = String(localized: "Like")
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
                    title: String(localized: "Repost"),
                    image: UIImage(systemName: "arrow.2.squarepath")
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

        platter.backgroundColor = .secondarySystemBackground
        platter.layer.cornerRadius = VideoCardMetrics.cornerRadius
        platter.layer.cornerCurve = .continuous
        platter.clipsToBounds = true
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
        platter.frame = contentView.bounds
        let w = platter.bounds.width
        let h = platter.bounds.height
        let coverH = max(80, h - 78)
        coverBlock.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        titleLine1.frame = CGRect(x: 10, y: coverH + 10, width: max(20, w - 24), height: 12)
        titleLine2.frame = CGRect(x: 10, y: coverH + 27, width: max(20, (w - 24) * 0.65), height: 12)
        avatarCircle.frame = CGRect(x: 10, y: h - 28, width: 20, height: 20)
        authorLine.frame = CGRect(x: 36, y: h - 23, width: min(72, max(20, w - 56)), height: 10)
    }
}

// MARK: - True Staggered Masonry Collection Layout

@MainActor
final class DynamicsWaterfallCollectionLayout: UICollectionViewLayout {
    struct MetricsProvider {
        let sectionIdentifier: (Int) -> String?
        let peopleHeaderHeight: () -> CGFloat
        let itemHeight: (IndexPath, CGFloat) -> CGFloat
        let skeletonHeight: (Int, CGFloat) -> CGFloat
    }

    var provider: MetricsProvider?

    private static let stripeHeight: CGFloat = 512

    private var cachedAttributes: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var orderedAttributes: [UICollectionViewLayoutAttributes] = []
    private var stripeBuckets: [Int: [UICollectionViewLayoutAttributes]] = [:]
    private var contentHeight: CGFloat = 0
    private var lastPreparedWidth: CGFloat = 0

    static let horizontalInset: CGFloat = 10
    static let columnSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 8

    static func columnCount(for availableWidth: CGFloat, isAccessibilityCategory: Bool) -> Int {
        guard availableWidth.isFinite, availableWidth > 0 else { return 2 }
        if isAccessibilityCategory && availableWidth < 620 {
            return 1
        }
        return FeedColumnPolicy.columnCount(.videoGrid, availableWidth: availableWidth)
    }

    static func columnWidth(for containerWidth: CGFloat, isAccessibilityCategory: Bool) -> CGFloat {
        let usable = max(1, containerWidth - horizontalInset * 2)
        let cols = columnCount(for: containerWidth, isAccessibilityCategory: isAccessibilityCategory)
        let totalSpacing = CGFloat(max(0, cols - 1)) * columnSpacing
        return floor((usable - totalSpacing) / CGFloat(max(1, cols)))
    }

    private func indexAttribute(_ attr: UICollectionViewLayoutAttributes) {
        cachedAttributes[attr.indexPath] = attr
        orderedAttributes.append(attr)
        let minStripe = Int(floor(attr.frame.minY / Self.stripeHeight))
        let maxStripe = Int(floor(max(attr.frame.minY, attr.frame.maxY) / Self.stripeHeight))
        for stripe in minStripe...maxStripe {
            stripeBuckets[stripe, default: []].append(attr)
        }
    }

    override func prepare() {
        super.prepare()
        cachedAttributes.removeAll(keepingCapacity: true)
        orderedAttributes.removeAll(keepingCapacity: true)
        stripeBuckets.removeAll(keepingCapacity: true)
        contentHeight = 0

        guard let collectionView, let provider else { return }
        let containerWidth = collectionView.bounds.width
        guard containerWidth > 1 else { return }
        lastPreparedWidth = containerWidth

        let isA11y = collectionView.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let cols = Self.columnCount(for: containerWidth, isAccessibilityCategory: isA11y)
        let colWidth = Self.columnWidth(for: containerWidth, isAccessibilityCategory: isA11y)
        let fullWidth = max(1, containerWidth - Self.horizontalInset * 2)

        var currentY: CGFloat = 6
        let sectionCount = collectionView.numberOfSections

        for section in 0..<sectionCount {
            let itemCount = collectionView.numberOfItems(inSection: section)
            guard itemCount > 0 else { continue }
            let kind = provider.sectionIdentifier(section) ?? ""

            switch kind {
            case "peopleHeader":
                let indexPath = IndexPath(item: 0, section: section)
                let h = provider.peopleHeaderHeight()
                let attr = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attr.frame = CGRect(x: Self.horizontalInset, y: currentY, width: fullWidth, height: h)
                indexAttribute(attr)
                currentY = attr.frame.maxY + 8

            case "items", "skeletons":
                var colHeights = Array(repeating: currentY, count: max(1, cols))
                for item in 0..<itemCount {
                    let indexPath = IndexPath(item: item, section: section)
                    let targetCol = colHeights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
                    let x = Self.horizontalInset + CGFloat(targetCol) * (colWidth + Self.columnSpacing)
                    let y = colHeights[targetCol]
                    let h = kind == "items"
                        ? provider.itemHeight(indexPath, colWidth)
                        : provider.skeletonHeight(item, colWidth)
                    let attr = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                    attr.frame = CGRect(x: x, y: y, width: colWidth, height: h)
                    indexAttribute(attr)
                    colHeights[targetCol] = attr.frame.maxY + Self.rowSpacing
                }
                currentY = (colHeights.max() ?? currentY) + 4

            case "feedback":
                let indexPath = IndexPath(item: 0, section: section)
                let attr = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attr.frame = CGRect(x: Self.horizontalInset, y: currentY + 12, width: fullWidth, height: 260)
                indexAttribute(attr)
                currentY = attr.frame.maxY + 12

            default:
                let indexPath = IndexPath(item: 0, section: section)
                let attr = UICollectionViewLayoutAttributes(forCellWith: indexPath)
                attr.frame = CGRect(x: Self.horizontalInset, y: currentY, width: fullWidth, height: 64)
                indexAttribute(attr)
                currentY = attr.frame.maxY
            }
        }

        contentHeight = currentY + 16
    }

    override var collectionViewContentSize: CGSize {
        guard let collectionView else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: contentHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !orderedAttributes.isEmpty, rect.height > 0, rect.width > 0 else { return [] }
        let minStripe = Int(floor(rect.minY / Self.stripeHeight))
        let maxStripe = Int(floor(rect.maxY / Self.stripeHeight))
        if minStripe == maxStripe {
            guard let bucket = stripeBuckets[minStripe] else { return [] }
            return bucket.filter { $0.frame.intersects(rect) }
        }
        var results: [UICollectionViewLayoutAttributes] = []
        var seen: Set<IndexPath> = []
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

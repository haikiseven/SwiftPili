import Kingfisher
import Observation
import SwiftUI
import UIKit

/// Callbacks are constructed by each surface so receipt and navigation checks
/// remain with their original owners.
@MainActor
struct CommentRowView {
    let comment: CommentResult.CommentItem
    var upMid: Int?
    var showsInlineReplies = true
    var bypassContentFilter = false
    var onReply: ((CommentResult.CommentItem) -> Void)?
    var onViewThread: ((CommentResult.CommentItem) -> Void)?
    var onOpenReply: ((CommentResult.CommentItem, Int) -> Void)?
    var onImageTap: ((ImagePreviewItem) -> Void)?
    var onAvatarTap: ((Int) -> Void)?
    var onDelete: (() -> Void)?
    var avatarSize: CGFloat = 36
    var inset: CGFloat = 0
    var showsPinned = true
    var isThreadReply = false

    var avatarSpacing: CGFloat { isThreadReply ? 10 : 12 }

    static func mediaItems(_ comment: CommentResult.CommentItem) -> [MediaGridView.Media] {
        if let pictures = comment.content.pictures, !pictures.isEmpty {
            return pictures.compactMap { pic -> MediaGridView.Media? in
                guard !pic.imgSrc.isEmpty, let url = URL(string: pic.imgSrc.httpsURL) else { return nil }
                var size: CGSize?
                if let w = pic.imgWidth, let h = pic.imgHeight, w > 0, h > 0 {
                    size = CGSize(width: w, height: h)
                }
                return MediaGridView.Media(url: url, pixelSize: size)
            }
        }
        return (comment.content.richText?.note?.images ?? []).compactMap { src in
            guard !src.isEmpty else { return nil }
            return URL(string: src.httpsURL).map { MediaGridView.Media(url: $0) }
        }
    }

    static func subReplyFont(isRegularWidth: Bool) -> EmoteTextFont {
        .points(
            CommentMetrics.subReplyPointSize(isRegularWidth: isRegularWidth),
            relativeTo: AppTypeScale.style(.commentBody, isRegularWidth: isRegularWidth).uiTextStyle
        )
    }

    static func emoteMap(_ comment: CommentResult.CommentItem) -> [String: String] {
        comment.content.emoteURLs
    }
}

@MainActor
struct NativeCommentCellConfiguration: UIContentConfiguration {
    let row: CommentRowView
    let openURL: (URL) -> Void
    let openProfile: (Int) -> Void
    var highlighted = false
    var divider = false
    var dividerInset: CGFloat = 0
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var initialWidth: CGFloat? = nil

    func makeContentView() -> any UIView & UIContentView { NativeCommentRow(configuration: self) }
    nonisolated func updated(for state: any UIConfigurationState) -> Self { self }
}

@MainActor
private enum CommentSymbolCache {
    private struct Key: Hashable {
        let name: String
        let sizeTenths: Int
        let weightRaw: Int
    }

    private static var images: [Key: UIImage] = [:]

    static func image(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .medium) -> UIImage? {
        let key = Key(name: name, sizeTenths: Int((pointSize * 10).rounded()), weightRaw: weight.rawValue)
        if let cached = images[key] { return cached }
        let img = UIImage(
            systemName: name,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        )
        if let img {
            if images.count >= 128 { images.removeAll(keepingCapacity: true) }
            images[key] = img
        }
        return img
    }
}

@MainActor
private final class CommentLiteActionButton: UIControl {
    private let rowStack = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private var trailingSymbol: Bool
    private var tapHandler: (() -> Void)?

    private var topConstraint: NSLayoutConstraint!
    private var leadingConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    private var lastSymbol: String?
    private var lastPointSizeTenths: Int = -1
    private var lastTitle: String?
    private var lastTint: UIColor?

    init(trailingSymbol: Bool = false, hugsContent: Bool = true) {
        self.trailingSymbol = trailingSymbol
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = trailingSymbol ? 3 : 5
        rowStack.isUserInteractionEnabled = false
        rowStack.translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        if trailingSymbol {
            rowStack.addArrangedSubview(titleLabel)
            rowStack.addArrangedSubview(iconView)
        } else {
            rowStack.addArrangedSubview(iconView)
            rowStack.addArrangedSubview(titleLabel)
        }
        addSubview(rowStack)

        let vPad: CGFloat = trailingSymbol ? 2 : 4
        topConstraint = rowStack.topAnchor.constraint(equalTo: topAnchor, constant: vPad)
        leadingConstraint = rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
        bottomConstraint = rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: trailingSymbol ? 0 : -vPad)
        trailingConstraint = hugsContent
            ? rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 0)
            : rowStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: 0)
        NSLayoutConstraint.activate([topConstraint, leadingConstraint, bottomConstraint, trailingConstraint])

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.52 : 1.0
        }
    }

    @objc private func handleTap() {
        tapHandler?()
    }

    func configure(
        title: String?,
        symbol: String,
        font: UIFont,
        color: UIColor,
        horizontalPadding: CGFloat = 0,
        onTap: @escaping () -> Void
    ) {
        tapHandler = onTap
        let symbolSize = trailingSymbol ? font.pointSize * 0.75 : font.pointSize
        let sizeTenths = Int((symbolSize * 10).rounded())
        if lastSymbol != symbol || lastPointSizeTenths != sizeTenths {
            lastSymbol = symbol
            lastPointSizeTenths = sizeTenths
            iconView.image = CommentSymbolCache.image(symbol, pointSize: symbolSize, weight: .medium)
        }
        if lastTitle != title {
            lastTitle = title
            titleLabel.text = title
            let hideTitle = (title == nil)
            if titleLabel.isHidden != hideTitle {
                titleLabel.isHidden = hideTitle
            }
        }
        if title != nil, titleLabel.font !== font {
            titleLabel.font = font
        }
        if lastTint !== color {
            lastTint = color
            iconView.tintColor = color
            titleLabel.textColor = color
        }
        let hPad = title == nil ? max(2, horizontalPadding) : horizontalPadding
        if leadingConstraint.constant != hPad {
            leadingConstraint.constant = hPad
            trailingConstraint.constant = -hPad
        }
    }
}

@MainActor
private final class CommentBadgePillView: UIView {
    private let label = UILabel()
    private let filled: Bool
    private var lastFontSizeTenths: Int = -1
    private var lastAccent: UIColor?
    private var lastStyle: UIUserInterfaceStyle = .unspecified

    init(text: String, filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
        layer.cornerRadius = AppRadius.badge
        layer.cornerCurve = .continuous
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        label.text = text
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        let hInset: CGFloat = filled ? 5 : 4
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hInset),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hInset),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applyAppearance(baseFont: UIFont, accent: UIColor, traitCollection: UITraitCollection) {
        let sizeTenths = Int((baseFont.pointSize * 10).rounded())
        let style = traitCollection.userInterfaceStyle
        if lastFontSizeTenths != sizeTenths {
            lastFontSizeTenths = sizeTenths
            if filled, let rounded = baseFont.fontDescriptor.withDesign(.rounded) {
                label.font = UIFont(descriptor: rounded, size: baseFont.pointSize)
            } else {
                label.font = baseFont
            }
        }
        if lastAccent !== accent || lastStyle != style {
            lastAccent = accent
            lastStyle = style
            if filled {
                label.textColor = .white
                backgroundColor = UIColor(AccentStore.shared.badgeFill)
                layer.borderWidth = 0
                layer.borderColor = nil
            } else {
                label.textColor = accent
                backgroundColor = .clear
                layer.borderWidth = AppStroke.hairlineWidth
                layer.borderColor = accent.withAlphaComponent(0.6).resolvedColor(with: traitCollection).cgColor
            }
        }
    }
}

@MainActor
final class NativeCommentRow: UIView, UIContentView, UIContextMenuInteractionDelegate {
    private struct HeightCacheKey: Hashable {
        let rpid: Int
        let widthHalfPt: Int
        let categoryRaw: String
        let sizeClassRaw: Int
        let insetHalfPt: Int
        let topInsetHalfPt: Int
        let bottomInsetHalfPt: Int
        let avatarSizeHalfPt: Int
        let isThreadReply: Bool
        let showsInlineReplies: Bool
        let rcount: Int
        let isExpanded: Bool
        let isCollapsed: Bool
        let mediaCount: Int
        let hasJumpCardTitle: Bool
        let hasPoll: Bool
        let hasNote: Bool
        let upLiked: Bool
        let shownReplyCount: Int
        let hasRareReplyExtras: Bool
        let showsAllReplies: Bool
        let hasAIButton: Bool
        let divider: Bool
    }

    private static var heightCache: [HeightCacheKey: CGFloat] = [:]
    private static let avatarPlaceholder = UIImage(systemName: "person.crop.circle.fill")
    private static let ellipsisImage = UIImage(systemName: "ellipsis")
    private static let localizedUpLiked = String(localized: "Liked by UP")
    private static let localizedPinned = String(localized: "Pinned")
    private static let localizedMoreActions = String(localized: "More comment actions")
    private static let localizedReply = String(localized: "Reply")
    private static let localizedLike = String(localized: "Like")
    private static let localizedUnlike = String(localized: "Unlike")
    private static let localizedDislike = String(localized: "Dislike")
    private static let localizedRemoveDislike = String(localized: "Remove dislike")
    private static let localizedOneReply = String(localized: "1 reply")
    private static let localizedLocalFiltered = String(localized: "Locally filtered a comment, tap to view")
    private static let localizedSuspectedAIReply = String(localized: "Suspected AI reply collapsed")
    private static var resolvedVideoTitles: [VideoID: String] = [:]

    private var config: NativeCommentCellConfiguration
    var configuration: any UIContentConfiguration {
        get { config }
        set {
            guard let next = newValue as? NativeCommentCellConfiguration else { return }
            let sameComment = next.row.comment.rpid == config.row.comment.rpid
            let wasHighlighted = config.highlighted
            if !sameComment {
                action = CommentActionState()
                revealedLocal = false
                revealedAI = false
                revealedPreviews.removeAll(keepingCapacity: true)
                primaryMessage.prepareForReuse()
                grid?.prepareForReuse()
                for preview in previewSlots {
                    preview.prepareForReuse()
                }
                UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
                polls.removeAll(keepingCapacity: true)
                activeJumpCardTitle = nil
            }
            config = next
            refresh(animateHighlightChange: sameComment && wasHighlighted != next.highlighted)
        }
    }

    private var action = CommentActionState()
    private var revealedLocal = false
    private var revealedAI = false
    private var revealedPreviews: Set<Int> = []
    private var observationGeneration = 0
    private var replyRevisions: [Int: CommentAIFilterEngine.ReplyRevision] = [:]
    private var fittedSize: (width: CGFloat, size: CGSize)?
    private var grid: UIKitDynamicDrawGridView?
    private var polls: [Int: NativeCommentPollView] = [:]
    private var videoPreviewTask: Task<Void, Never>?
    private var refinementID: Int?
    private var activeAssessment: CommentAIAssessment?
    private var activeJumpCardTitle: String?
    private var isCurrentlyCollapsed = false
    private var currentMediaCount = 0
    private var currentHasPoll = false
    private var currentHasNote = false
    private var currentShownReplyCount = 0
    private var currentHasRareReplyExtras = false
    private var currentShowsAllReplies = false

    // Persistent reusable view hierarchy (allocated ONCE per cell, never torn down on recycle)
    private let stack = UIStackView()
    private let collapsedButton = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
    private let bodyRow = UIStackView()
    private let avatar = UIButton(type: .system)
    private let avatarImage = UIImageView()
    private var avatarRequest: UIKitCoverPipeline.CoverRequest?
    private lazy var avatarWidth = avatar.widthAnchor.constraint(equalToConstant: row.avatarSize)
    private lazy var avatarHeight = avatar.heightAnchor.constraint(equalToConstant: row.avatarSize)

    private let columnStack = UIStackView()
    private let headerStack = UIStackView()
    private let authorRow = UIStackView()
    private let nameLabel = UILabel()
    private let upBadgeView = CommentBadgePillView(text: "UP", filled: true)
    private let pinnedBadgeView = CommentBadgePillView(text: NativeCommentRow.localizedPinned, filled: false)
    private let aiBadgeButton = CommentLiteActionButton(trailingSymbol: false)
    private let ornamentImageView = UIImageView()
    private var ornamentRequest: UIKitCoverPipeline.CoverRequest?
    private let moreButton = UIButton(type: .system)
    private let metaLabel = UILabel()

    private let primaryMessage = NativeCommentMessage()

    private let upLikedRow = UIStackView()
    private let upLikedTag = UIStackView()
    private let upLikedIcon = UIImageView()
    private let upLikedLabel = UILabel()

    private let extrasStack = UIStackView()
    private let reactionsRow = UIStackView()
    private let likeButton = CommentLiteActionButton(trailingSymbol: false)
    private let dislikeButton = CommentLiteActionButton(trailingSymbol: false)
    private let replyButton = CommentLiteActionButton(trailingSymbol: false)

    private let repliesBox = UIStackView()
    private let previewSlots: [NativeCommentMessage] = [
        NativeCommentMessage(),
        NativeCommentMessage(),
        NativeCommentMessage(),
    ]
    private let repliesExtrasStack = UIStackView()
    private let allRepliesButton = CommentLiteActionButton(trailingSymbol: true, hugsContent: false)

    private let divider = UIView()
    private let highlight = UIView()
    private let highlightAccentBar = UIView()
    private let dividerInset: NSLayoutConstraint
    private let dividerHeight: NSLayoutConstraint

    private var lastAppliedAvatarSize: CGFloat = -1
    private var lastAppliedTraitKey: (UIContentSizeCategory, UIUserInterfaceSizeClass, UIUserInterfaceStyle)?

    private var row: CommentRowView { config.row }
    private var accent: UIColor { UIColor(.biliAccent) }
    private var comment: CommentResult.CommentItem { row.comment }

    init(configuration: NativeCommentCellConfiguration) {
        config = configuration
        dividerInset = divider.leadingAnchor.constraint(equalTo: stack.leadingAnchor)
        dividerHeight = divider.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: .zero)
        accessibilityIdentifier = "comment.row"
        buildPersistentHierarchy()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitHorizontalSizeClass.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitDisplayScale.self,
        ]) { (self: NativeCommentRow, _) in
            self.lastAppliedTraitKey = nil
            self.refresh()
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        videoPreviewTask?.cancel()
    }

    private func buildPersistentHierarchy() {
        stack.axis = .vertical
        stack.isLayoutMarginsRelativeArrangement = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        divider.backgroundColor = .separator
        divider.alpha = 0.24
        divider.translatesAutoresizingMaskIntoConstraints = false

        highlight.accessibilityIdentifier = "comment.highlight"
        highlight.isUserInteractionEnabled = false
        highlight.clipsToBounds = true
        highlight.layer.cornerRadius = AppRadius.card
        highlight.layer.cornerCurve = .continuous
        highlight.layer.borderWidth = AppStroke.hairlineWidth
        highlightAccentBar.isUserInteractionEnabled = false
        highlight.addSubview(highlightAccentBar)

        addSubview(highlight)
        addSubview(stack)
        addSubview(divider)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: divider.topAnchor),
            dividerInset, dividerHeight,
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        // Collapsed banner (hidden for 99.5% of comments)
        styleInset(collapsedButton)
        collapsedButton.isHidden = true
        stack.addArrangedSubview(collapsedButton)

        // Avatar
        configureAvatarView()

        // Author Header
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.textColor = .label
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        upBadgeView.isHidden = true
        pinnedBadgeView.isHidden = true
        aiBadgeButton.isHidden = true

        ornamentImageView.contentMode = .scaleAspectFit
        ornamentImageView.backgroundColor = .clear
        ornamentImageView.isHidden = true
        ornamentImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            ornamentImageView.widthAnchor.constraint(equalToConstant: 80),
            ornamentImageView.heightAnchor.constraint(equalToConstant: 24),
        ])

        moreButton.setImage(Self.ellipsisImage, for: .normal)
        moreButton.tintColor = .secondaryLabel
        moreButton.accessibilityLabel = Self.localizedMoreActions
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            guard let self else { return complete([]) }
            complete(self.menu().children)
        }])
        moreButton.setContentHuggingPriority(.required, for: .horizontal)
        moreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            moreButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
            moreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])

        let authorSpacer = UIView()
        authorSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        authorSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = 6
        authorRow.addArrangedSubview(nameLabel)
        authorRow.addArrangedSubview(upBadgeView)
        authorRow.addArrangedSubview(pinnedBadgeView)
        authorRow.addArrangedSubview(aiBadgeButton)
        authorRow.addArrangedSubview(authorSpacer)
        authorRow.addArrangedSubview(ornamentImageView)
        authorRow.addArrangedSubview(moreButton)

        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.textColor = .secondaryLabel

        headerStack.axis = .vertical
        headerStack.spacing = 2
        headerStack.addArrangedSubview(authorRow)
        headerStack.addArrangedSubview(metaLabel)

        // Primary message (mounted once)
        primaryMessage.addInteraction(UIContextMenuInteraction(delegate: self))
        primaryMessage.onExpand = { [weak self] in
            guard let self else { return }
            Self.invalidateCachedHeights(for: self.comment.rpid)
            self.invalidateFittedSize()
        }

        // UP-liked pill (hidden unless upAction.like == true)
        upLikedLabel.text = Self.localizedUpLiked
        upLikedIcon.contentMode = .scaleAspectFit
        upLikedTag.axis = .horizontal
        upLikedTag.alignment = .center
        upLikedTag.spacing = 3
        upLikedTag.isLayoutMarginsRelativeArrangement = true
        upLikedTag.directionalLayoutMargins = .init(top: 2, leading: 6, bottom: 2, trailing: 6)
        upLikedTag.layer.cornerRadius = AppRadius.badge
        upLikedTag.layer.cornerCurve = .continuous
        upLikedTag.addArrangedSubview(upLikedIcon)
        upLikedTag.addArrangedSubview(upLikedLabel)
        upLikedRow.axis = .horizontal
        upLikedRow.addArrangedSubview(upLikedTag)
        upLikedRow.addArrangedSubview(UIView())
        upLikedRow.isHidden = true

        // Rare dynamic extras (poll / full note / video jump card)
        extrasStack.axis = .vertical
        extrasStack.spacing = 4
        extrasStack.isHidden = true

        // Reactions bar
        let reactionsSpacer = UIView()
        reactionsSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        reactionsSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
        reactionsRow.axis = .horizontal
        reactionsRow.alignment = .center
        reactionsRow.spacing = 20
        reactionsRow.addArrangedSubview(likeButton)
        reactionsRow.addArrangedSubview(dislikeButton)
        reactionsRow.addArrangedSubview(replyButton)
        reactionsRow.addArrangedSubview(reactionsSpacer)

        // Inline replies preview box (persistent 3-slot pool)
        repliesBox.axis = .vertical
        repliesBox.spacing = 7
        repliesBox.isLayoutMarginsRelativeArrangement = true
        repliesBox.directionalLayoutMargins = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
        styleInset(repliesBox)
        for slot in previewSlots {
            slot.isHidden = true
            repliesBox.addArrangedSubview(slot)
        }
        repliesExtrasStack.axis = .vertical
        repliesExtrasStack.spacing = 5
        repliesExtrasStack.isHidden = true
        repliesBox.addArrangedSubview(repliesExtrasStack)
        allRepliesButton.isHidden = true
        repliesBox.addArrangedSubview(allRepliesButton)
        repliesBox.isHidden = true

        // Column stack
        columnStack.axis = .vertical
        columnStack.spacing = 3
        columnStack.addArrangedSubview(headerStack)
        columnStack.addArrangedSubview(primaryMessage)
        columnStack.addArrangedSubview(upLikedRow)
        columnStack.addArrangedSubview(extrasStack)
        columnStack.addArrangedSubview(reactionsRow)
        columnStack.addArrangedSubview(repliesBox)

        bodyRow.axis = .horizontal
        bodyRow.alignment = .top
        bodyRow.spacing = 12
        bodyRow.addArrangedSubview(avatar)
        bodyRow.addArrangedSubview(columnStack)

        stack.addArrangedSubview(bodyRow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            videoPreviewTask?.cancel()
            videoPreviewTask = nil
        }
        syncRefinement()
        presentPendingReportResult()
    }

    private func syncRefinement() {
        let engine = CommentAIFilterEngine.shared
        guard engine.isEnabled else {
            if let refinementID {
                engine.cancelRefinement(for: refinementID)
                self.refinementID = nil
            }
            return
        }
        let next = window == nil ? nil : comment.rpid
        guard next != refinementID else { return }
        if let refinementID { engine.cancelRefinement(for: refinementID) }
        refinementID = next
        if next != nil { engine.requestRefinementIfNeeded(for: comment, upMid: row.upMid) }
    }

    private func refresh(animateHighlightChange: Bool = false) {
        syncRefinement()
        let engine = CommentAIFilterEngine.shared
        if engine.isEnabled {
            var revisions = [comment.rpid: engine.revision(for: comment.rpid)]
            if row.showsInlineReplies, comment.rcount > 0 {
                for reply in comment.replies ?? [] {
                    revisions[reply.rpid] = engine.revision(for: reply.rpid)
                }
            }
            replyRevisions = revisions
        } else if !replyRevisions.isEmpty {
            replyRevisions.removeAll(keepingCapacity: true)
        }
        observationGeneration += 1
        let generation = observationGeneration
        withObservationTracking {
            render(animateHighlightChange: animateHighlightChange)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, observationGeneration == generation else { return }
                let oldCollapsed = self.isCurrentlyCollapsed
                let oldMediaCount = self.currentMediaCount
                let oldHasPoll = self.currentHasPoll
                let oldHasNote = self.currentHasNote
                let oldShownReplies = self.currentShownReplyCount
                let oldHasRareExtras = self.currentHasRareReplyExtras
                let oldShowsAllReplies = self.currentShowsAllReplies
                let oldHasAI = self.activeAssessment != nil
                let oldReplyExtrasCount = self.repliesExtrasStack.arrangedSubviews.count
                self.refresh()
                if oldCollapsed != self.isCurrentlyCollapsed
                    || oldMediaCount != self.currentMediaCount
                    || oldHasPoll != self.currentHasPoll
                    || oldHasNote != self.currentHasNote
                    || oldShownReplies != self.currentShownReplyCount
                    || oldHasRareExtras != self.currentHasRareReplyExtras
                    || oldShowsAllReplies != self.currentShowsAllReplies
                    || oldHasAI != (self.activeAssessment != nil)
                    || oldReplyExtrasCount != self.repliesExtrasStack.arrangedSubviews.count {
                    Self.invalidateCachedHeights(for: self.comment.rpid)
                    self.invalidateFittedSize()
                }
            }
        }
    }

    private func render(animateHighlightChange: Bool = false) {
        fittedSize = nil
        videoPreviewTask?.cancel()
        videoPreviewTask = nil

        let engine = CommentAIFilterEngine.shared
        let filter = LocalContentFilterStore.shared
        let aiEnabled = engine.isEnabled
        let assessment = aiEnabled
            ? engine.assessment(for: comment, upMid: row.upMid, revision: replyRevisions[comment.rpid])
            : nil
        let matchesAI = assessment?.matches(engine.config) == true
        let isLocal = !row.bypassContentFilter
            && filter.matchComment(mid: comment.mid, content: comment.content.displayMessage) != nil

        let margins = NSDirectionalEdgeInsets(
            top: config.topInset + row.inset,
            leading: row.inset,
            bottom: config.bottomInset + row.inset,
            trailing: row.inset
        )
        if stack.directionalLayoutMargins != margins {
            stack.directionalLayoutMargins = margins
        }
        let targetDividerHeight: CGFloat = config.divider ? 1 / max(1, traitCollection.displayScale) : 0
        if dividerHeight.constant != targetDividerHeight {
            dividerHeight.constant = targetDividerHeight
        }
        if dividerInset.constant != config.dividerInset {
            dividerInset.constant = config.dividerInset
        }
        applyHighlightAppearance(highlighted: config.highlighted, animated: animateHighlightChange)

        let actionFont = roleFont(.commentAction, weight: .medium)
        let currentAccent = accent

        if isLocal && !revealedLocal {
            isCurrentlyCollapsed = true
            bodyRow.isHidden = true
            collapsedButton.isHidden = false
            collapsedButton.configure(
                title: Self.localizedLocalFiltered,
                symbol: "eye.slash",
                font: actionFont,
                color: currentAccent,
                horizontalPadding: 8
            ) { [weak self] in
                guard let self else { return }
                self.revealedLocal = true
                Self.invalidateCachedHeights(for: self.comment.rpid)
                self.refresh()
                self.invalidateFittedSize()
            }
            clearMediaAndPreviewsForCollapse()
            presentPendingReportResult()
            return
        }

        if matchesAI, engine.config.mode == .autoCollapse, !revealedAI, let assessment {
            isCurrentlyCollapsed = true
            bodyRow.isHidden = true
            collapsedButton.isHidden = false
            collapsedButton.configure(
                title: String(localized: "Collapsed suspected AI comment (\(assessment.score)%)"),
                symbol: "sparkles",
                font: actionFont,
                color: currentAccent,
                horizontalPadding: 8
            ) { [weak self] in
                guard let self else { return }
                self.revealedAI = true
                Self.invalidateCachedHeights(for: self.comment.rpid)
                self.refresh()
                self.invalidateFittedSize()
            }
            clearMediaAndPreviewsForCollapse()
            presentPendingReportResult()
            return
        }

        isCurrentlyCollapsed = false
        if !collapsedButton.isHidden { collapsedButton.isHidden = true }
        if bodyRow.isHidden { bodyRow.isHidden = false }

        configureCommentBody(ai: matchesAI ? assessment : nil, accent: currentAccent, actionFont: actionFont)
        presentPendingReportResult()
    }

    private func clearMediaAndPreviewsForCollapse() {
        primaryMessage.prepareForReuse()
        grid?.prepareForReuse()
        grid?.isHidden = true
        for slot in previewSlots {
            slot.prepareForReuse()
            slot.isHidden = true
        }
        UIKitCoverPipeline.cancel(on: avatarImage, activeRequest: &avatarRequest)
        UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
        ornamentImageView.isHidden = true
        activeAssessment = nil
        currentMediaCount = 0
        currentHasPoll = false
        currentHasNote = false
        currentShownReplyCount = 0
        currentHasRareReplyExtras = false
        currentShowsAllReplies = false
    }

    private func presentPendingReportResult() {
        guard window != nil, let message = action.reportResult,
              action.blockResultSource.map({ $0 == BlocklistManager.AccountSource.capture() }) ?? true else { return }
        let sourceAction = action
        scheduleMainRunloopTurn { [weak self] in
            guard let self, window != nil, action === sourceAction, action.reportResult == message,
                  action.blockResultSource.map({ $0 == BlocklistManager.AccountSource.capture() }) ?? true else { return }
            action.reportResult = nil
            showMessage(message)
        }
    }

    private func configureAvatarView() {
        avatarImage.tintColor = .tertiaryLabel
        avatarImage.isUserInteractionEnabled = false
        avatarImage.translatesAutoresizingMaskIntoConstraints = false
        avatar.addSubview(avatarImage)
        NSLayoutConstraint.activate([
            avatarWidth, avatarHeight,
            avatarImage.leadingAnchor.constraint(equalTo: avatar.leadingAnchor),
            avatarImage.topAnchor.constraint(equalTo: avatar.topAnchor),
            avatarImage.trailingAnchor.constraint(equalTo: avatar.trailingAnchor),
            avatarImage.bottomAnchor.constraint(equalTo: avatar.bottomAnchor),
        ])
        avatar.addAction(UIAction { [weak self] _ in
            guard let self, comment.mid > 0 else { return }
            (row.onAvatarTap ?? config.openProfile)(comment.mid)
        }, for: .touchUpInside)
    }

    private func configureCommentBody(ai: CommentAIAssessment?, accent: UIColor, actionFont: UIFont) {
        let size = row.avatarSize
        if lastAppliedAvatarSize != size {
            lastAppliedAvatarSize = size
            avatarWidth.constant = size
            avatarHeight.constant = size
            avatarImage.layer.cornerRadius = size / 2
        }
        avatar.accessibilityLabel = comment.member.uname
        UIKitCoverPipeline.apply(
            to: avatarImage,
            request: UIKitCoverPipeline.avatarRequest(
                urlString: comment.member.avatar.httpsURL,
                pointSize: size,
                scale: max(1, traitCollection.displayScale)
            ),
            activeRequest: &avatarRequest,
            placeholderImage: Self.avatarPlaceholder
        )
        avatarImage.backgroundColor = .clear

        let targetSpacing = row.avatarSpacing
        if bodyRow.spacing != targetSpacing { bodyRow.spacing = targetSpacing }
        let colSpacing: CGFloat = row.isThreadReply ? 5 : 4
        if columnStack.spacing != colSpacing { columnStack.spacing = colSpacing }
        columnStack.setCustomSpacing(6, after: headerStack)
        columnStack.setCustomSpacing(8, after: primaryMessage)
        columnStack.setCustomSpacing(8, after: reactionsRow)

        // 1. Author Header
        configureAuthorHeader(ai: ai, accent: accent, actionFont: actionFont)

        // 2. Primary Message
        primaryMessage.configure(comment, prefix: nil, lineLimit: 6, openURL: config.openURL) { [weak self] in
            guard let self else { return }
            row.onReply?(comment)
        }

        // 3. UP Liked tag
        let showUpLiked = comment.upAction?.like == true
        if upLikedRow.isHidden != !showUpLiked {
            upLikedRow.isHidden = !showUpLiked
        }
        if showUpLiked {
            let tagFont = roleFont(.overlayBadge, weight: .semibold)
            if upLikedLabel.font !== tagFont { upLikedLabel.font = tagFont }
            upLikedLabel.textColor = accent
            upLikedIcon.image = CommentSymbolCache.image("hand.thumbsup.fill", pointSize: tagFont.pointSize * 0.85, weight: .medium)
            upLikedIcon.tintColor = accent
            upLikedTag.backgroundColor = accent.withAlphaComponent(0.12)
        }

        // 4. Rare extras (poll / full note / video jump card)
        configureDynamicExtras(accent: accent, actionFont: actionFont)

        // 5. Media grid
        let media = CommentRowView.mediaItems(comment)
        currentMediaCount = media.count
        if !media.isEmpty {
            let mediaGrid: UIKitDynamicDrawGridView
            if let existing = grid {
                mediaGrid = existing
            } else {
                mediaGrid = UIKitDynamicDrawGridView()
                grid = mediaGrid
                if let idx = columnStack.arrangedSubviews.firstIndex(of: reactionsRow) {
                    columnStack.insertArrangedSubview(mediaGrid, at: idx)
                } else {
                    columnStack.addArrangedSubview(mediaGrid)
                }
            }
            if mediaGrid.isHidden { mediaGrid.isHidden = false }
            mediaGrid.onImageTap = row.onImageTap
            mediaGrid.configure(
                items: media.map { .init(url: $0.url, pixelSize: $0.pixelSize) },
                availableWidth: columnWidth(total: config.initialWidth ?? bounds.width),
                maxWidth: CommentMediaMetrics.maxWidth,
                commentLayout: true
            )
        } else if let grid {
            grid.prepareForReuse()
            if !grid.isHidden { grid.isHidden = true }
        }

        // 6. Reactions bar
        configureReactions(accent: accent, actionFont: actionFont)

        // 7. Inline replies preview box
        configureReplies(accent: accent)
    }

    private func configureAuthorHeader(ai: CommentAIAssessment?, accent: UIColor, actionFont: UIFont) {
        let traits = traitCollection
        let authorFont = roleFont(.commentAuthor, weight: .semibold)
        if nameLabel.font !== authorFont { nameLabel.font = authorFont }
        if nameLabel.text != comment.member.uname { nameLabel.text = comment.member.uname }

        let showUP = comment.mid == row.upMid
        if upBadgeView.isHidden != !showUP { upBadgeView.isHidden = !showUP }
        if showUP {
            upBadgeView.applyAppearance(baseFont: roleFont(.overlayBadge, weight: .heavy), accent: accent, traitCollection: traits)
        }

        let showPinned = row.showsPinned && comment.isPinned
        if pinnedBadgeView.isHidden != !showPinned { pinnedBadgeView.isHidden = !showPinned }
        if showPinned {
            pinnedBadgeView.applyAppearance(baseFont: roleFont(.overlayBadge, weight: .bold), accent: accent, traitCollection: traits)
        }

        activeAssessment = ai
        let showAI = ai != nil
        if aiBadgeButton.isHidden != !showAI { aiBadgeButton.isHidden = !showAI }
        if let ai {
            aiBadgeButton.configure(
                title: "\(ai.score)%",
                symbol: "sparkles",
                font: actionFont,
                color: accent,
                horizontalPadding: 4
            ) { [weak self] in
                guard let self, let current = self.activeAssessment else { return }
                self.showAssessment(current)
            }
        }

        if let rawImage = comment.member.userSailing?.cardbg?.image,
           !rawImage.isEmpty,
           UserDefaults.standard.bool(forKey: "show_comment_ornaments") {
            let request = UIKitCoverPipeline.request(
                urlString: rawImage.httpsURL,
                drawnBox: CGSize(width: 80, height: 24),
                displayMode: .entire,
                scale: max(1, traits.displayScale)
            )
            UIKitCoverPipeline.apply(
                to: ornamentImageView,
                request: request,
                activeRequest: &ornamentRequest
            )
            ornamentImageView.backgroundColor = .clear
            if ornamentImageView.isHidden { ornamentImageView.isHidden = false }
        } else {
            if ornamentRequest != nil {
                UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
            }
            if !ornamentImageView.isHidden { ornamentImageView.isHidden = true }
        }

        let metaFont = roleFont(.commentMeta)
        if metaLabel.font !== metaFont { metaLabel.font = metaFont }
        let timeStr = FormatUtils.timeAgo(from: comment.ctime)
        let metadata: String
        if let ip = comment.ipLocation, !ip.isEmpty {
            metadata = "\(timeStr)  \(ip)"
        } else {
            metadata = timeStr
        }
        if metaLabel.text != metadata { metaLabel.text = metadata }
    }

    private func configureDynamicExtras(accent: UIColor, actionFont: UIFont) {
        if !extrasStack.arrangedSubviews.isEmpty {
            for view in extrasStack.arrangedSubviews {
                extrasStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }
        var addedAny = false

        if let poll = pollView(for: comment) {
            extrasStack.addArrangedSubview(poll)
            currentHasPoll = true
            addedAny = true
        } else {
            currentHasPoll = false
        }

        if let note = comment.content.richText?.note,
           let url = note.clickUrl.flatMap(URL.init(string:)) {
            let title = [String(localized: "View Full Note"), note.lastMtimeText].compactMap { $0 }.joined(separator: " · ")
            let noteButton = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
            styleInset(noteButton)
            noteButton.configure(
                title: title,
                symbol: "note.text",
                font: actionFont,
                color: accent,
                horizontalPadding: 8
            ) { [weak self] in
                self?.config.openURL(url)
            }
            extrasStack.addArrangedSubview(noteButton)
            currentHasNote = true
            addedAny = true
        } else {
            currentHasNote = false
        }

        if addVideoTitle(to: extrasStack) {
            addedAny = true
        }

        if extrasStack.isHidden != !addedAny {
            extrasStack.isHidden = !addedAny
        }
    }

    private func configureReactions(accent: UIColor, actionFont: UIFont) {
        let state = action.currentReaction(for: comment)
        let neutralColor = UIColor.label.withAlphaComponent(0.68)
        let countFont = UIKitFeedFont.font(for: .commentAction, weight: .medium, monospacedDigit: true, traitCollection: traitCollection)

        likeButton.configure(
            title: FormatUtils.viewCount(state.likeCount),
            symbol: state.liked ? "hand.thumbsup.fill" : "hand.thumbsup",
            font: countFont,
            color: state.liked ? accent : neutralColor
        ) { [weak self] in
            guard let self else { return }
            self.action.toggleLike(for: self.comment)
        }
        likeButton.accessibilityLabel = state.liked ? Self.localizedUnlike : Self.localizedLike
        likeButton.accessibilityValue = String(state.likeCount)

        dislikeButton.configure(
            title: nil,
            symbol: state.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
            font: actionFont,
            color: state.disliked ? accent : neutralColor
        ) { [weak self] in
            guard let self else { return }
            self.action.toggleHate(for: self.comment)
        }
        dislikeButton.accessibilityLabel = state.disliked ? Self.localizedRemoveDislike : Self.localizedDislike

        let hasReply = row.onReply != nil
        if replyButton.isHidden != !hasReply { replyButton.isHidden = !hasReply }
        if hasReply {
            replyButton.configure(
                title: nil,
                symbol: "bubble.right",
                font: actionFont,
                color: neutralColor
            ) { [weak self] in
                guard let self else { return }
                self.row.onReply?(self.comment)
            }
            replyButton.accessibilityLabel = Self.localizedReply
        }
    }

    private func configureReplies(accent: UIColor) {
        guard row.showsInlineReplies, comment.rcount > 0 else {
            if !repliesBox.isHidden { repliesBox.isHidden = true }
            for slot in previewSlots where !slot.isHidden {
                slot.prepareForReuse()
                slot.isHidden = true
            }
            if !repliesExtrasStack.arrangedSubviews.isEmpty {
                for v in repliesExtrasStack.arrangedSubviews {
                    repliesExtrasStack.removeArrangedSubview(v)
                    v.removeFromSuperview()
                }
            }
            repliesExtrasStack.isHidden = true
            allRepliesButton.isHidden = true
            currentShownReplyCount = 0
            currentHasRareReplyExtras = false
            currentShowsAllReplies = false
            return
        }

        let engine = CommentAIFilterEngine.shared
        let aiEnabled = engine.isEnabled
        let entries = CommentInlineRepliesSection.replyPreviews(for: comment, upMid: row.upMid) {
            aiEnabled ? self.replyRevisions[$0] : nil
        }
        if !polls.isEmpty {
            polls = polls.filter { entry in entry.key == comment.rpid || entries.contains { $0.rpid == entry.key } }
        }

        if !repliesExtrasStack.arrangedSubviews.isEmpty {
            for v in repliesExtrasStack.arrangedSubviews {
                repliesExtrasStack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
        }

        let filter = LocalContentFilterStore.shared
        let actionFont = roleFont(.commentAction, weight: .medium)
        var usedPreviewCount = 0
        var hasRareExtras = false

        for reply in entries {
            let filtered = filter.matchComment(mid: reply.mid, content: reply.content.displayMessage) != nil
            if filtered, !revealedPreviews.contains(reply.rpid) {
                if filter.collapseFilteredComments {
                    let btn = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
                    btn.configure(title: Self.localizedLocalFiltered, symbol: "eye.slash", font: actionFont, color: accent, horizontalPadding: 4) { [weak self] in
                        guard let self else { return }
                        self.revealedPreviews.insert(reply.rpid)
                        Self.invalidateCachedHeights(for: self.comment.rpid)
                        self.refresh()
                        self.invalidateFittedSize()
                    }
                    repliesExtrasStack.addArrangedSubview(btn)
                    hasRareExtras = true
                }
            } else if aiEnabled,
                      engine.config.mode == .autoCollapse,
                      engine.assessment(for: reply, upMid: row.upMid, revision: replyRevisions[reply.rpid])?.matches(engine.config) == true {
                let btn = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
                btn.configure(title: Self.localizedSuspectedAIReply, symbol: "sparkles", font: actionFont, color: accent, horizontalPadding: 4) { [weak self] in
                    self?.openReply(reply.rpid)
                }
                repliesExtrasStack.addArrangedSubview(btn)
                hasRareExtras = true
            } else if usedPreviewCount < previewSlots.count {
                let slot = previewSlots[usedPreviewCount]
                usedPreviewCount += 1
                let assessment = aiEnabled
                    ? engine.assessment(for: reply, upMid: row.upMid, revision: replyRevisions[reply.rpid])
                    : nil
                let prefix = NativeCommentMessage.AuthorPrefix(
                    name: reply.member.uname,
                    isUP: reply.mid == row.upMid,
                    showsAI: aiEnabled && engine.config.mode == .badgeOnly && assessment?.matches(engine.config) == true
                )
                slot.configure(reply, prefix: prefix, lineLimit: 2, openURL: config.openURL) { [weak self] in
                    self?.openReply(reply.rpid)
                }
                if slot.isHidden { slot.isHidden = false }
                if let poll = pollView(for: reply) {
                    repliesExtrasStack.addArrangedSubview(poll)
                    hasRareExtras = true
                }
            }
        }

        for idx in usedPreviewCount..<previewSlots.count {
            let slot = previewSlots[idx]
            if !slot.isHidden {
                slot.prepareForReuse()
                slot.isHidden = true
            }
        }

        if repliesExtrasStack.isHidden != !hasRareExtras {
            repliesExtrasStack.isHidden = !hasRareExtras
        }

        let showsAll = row.onViewThread != nil
        if allRepliesButton.isHidden != !showsAll {
            allRepliesButton.isHidden = !showsAll
        }
        if showsAll {
            let count = comment.rcount
            let labelText = count == 1 ? Self.localizedOneReply : String(localized: "\(count) replies")
            let semiboldFont = roleFont(.commentAction, weight: .semibold)
            allRepliesButton.configure(
                title: labelText,
                symbol: "chevron.right",
                font: semiboldFont,
                color: accent
            ) { [weak self] in
                guard let self else { return }
                self.row.onViewThread?(self.comment)
            }
        }

        let hasContent = usedPreviewCount > 0 || hasRareExtras || showsAll
        currentShownReplyCount = usedPreviewCount
        currentHasRareReplyExtras = hasRareExtras
        currentShowsAllReplies = showsAll
        if repliesBox.isHidden != !hasContent {
            repliesBox.isHidden = !hasContent
        }
        if hasContent {
            columnStack.setCustomSpacing(8, after: reactionsRow)
        }
    }

    private func pollView(for item: CommentResult.CommentItem) -> NativeCommentPollView? {
        guard let vote = item.content.vote, let id = vote.id else {
            polls[item.rpid] = nil
            return nil
        }
        if let poll = polls[item.rpid], poll.id == id { return poll }
        let poll = NativeCommentPollView(id: id, initialTitle: vote.title)
        let rowRpid = comment.rpid
        poll.onHeightChange = { [weak self] in
            guard let self, self.comment.rpid == rowRpid else { return }
            Self.invalidateCachedHeights(for: rowRpid)
            self.invalidateFittedSize()
        }
        polls[item.rpid] = poll
        return poll
    }

    private func openReply(_ rpid: Int) {
        if let open = row.onOpenReply { open(comment, rpid) }
        else { row.onViewThread?(comment) }
    }

    @discardableResult
    private func addVideoTitle(to column: UIStackView) -> Bool {
        let source = comment.content.displayMessage
        guard case .resolved(let target, _) = BiliLinkResolver.resolve(text: source),
              case .video(let id) = target,
              let url = CommentVideoTitleChip.canonicalURL(for: id) else {
            activeJumpCardTitle = nil
            return false
        }

        if let cachedTitle = Self.resolvedVideoTitles[id] {
            activeJumpCardTitle = cachedTitle
            column.addArrangedSubview(makeVideoJumpCard(title: cachedTitle, url: url))
            return true
        }

        activeJumpCardTitle = nil
        let placeholder = makeVideoJumpCard(title: "", url: url)
        placeholder.isHidden = true
        column.addArrangedSubview(placeholder)
        let rpid = comment.rpid
        videoPreviewTask = Task { @MainActor [weak self, weak placeholder] in
            guard let title = await BiliVideoTitleCache.shared.title(for: id),
                  !Task.isCancelled,
                  let self,
                  self.comment.rpid == rpid,
                  let placeholder else { return }
            Self.resolvedVideoTitles[id] = title
            if Self.resolvedVideoTitles.count > 256 {
                Self.resolvedVideoTitles.removeAll(keepingCapacity: true)
                Self.resolvedVideoTitles[id] = title
            }
            self.activeJumpCardTitle = title
            placeholder.updateTitle(title)
            placeholder.isHidden = false
            Self.invalidateCachedHeights(for: rpid)
            self.invalidateFittedSize()
        }
        return true
    }

    private func makeVideoJumpCard(title: String, url: URL) -> CommentJumpCardButton {
        CommentJumpCardButton(
            title: title,
            symbol: "play.rectangle.fill",
            accent: accent,
            traitCollection: traitCollection
        ) { [weak self] in
            self?.config.openURL(url)
        }
    }

    private func applyHighlightAppearance(highlighted: Bool, animated: Bool) {
        if highlighted || !highlight.isHidden {
            let isDark = traitCollection.userInterfaceStyle == .dark
            highlight.backgroundColor = accent.withAlphaComponent(isDark ? 0.16 : 0.10)
            highlight.layer.borderColor = accent.withAlphaComponent(isDark ? 0.32 : 0.22)
                .resolvedColor(with: traitCollection).cgColor
            highlightAccentBar.backgroundColor = accent.withAlphaComponent(0.88)
        }

        highlight.layer.removeAllAnimations()
        if !animated || UIAccessibility.isReduceMotionEnabled {
            if highlight.isHidden != !highlighted { highlight.isHidden = !highlighted }
            let targetAlpha: CGFloat = highlighted ? 1 : 0
            if highlight.alpha != targetAlpha { highlight.alpha = targetAlpha }
            return
        }
        if highlighted {
            highlight.isHidden = false
            highlight.alpha = 0
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.highlight.alpha = 1
            }
        } else {
            guard !highlight.isHidden else { return }
            UIView.animate(
                withDuration: 0.45,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.highlight.alpha = 0
            } completion: { [weak self] finished in
                guard let self, finished, !self.config.highlighted else { return }
                self.highlight.isHidden = true
            }
        }
    }

    private func invalidateCollectionViewLayoutIfNeeded() {
        var view: UIView? = superview
        while let current = view {
            if let collectionView = current as? UICollectionView {
                UIView.performWithoutAnimation {
                    collectionView.collectionViewLayout.invalidateLayout()
                }
                return
            }
            view = current.superview
        }
    }

    private static func invalidateCachedHeights(for rpid: Int) {
        heightCache = heightCache.filter { $0.key.rpid != rpid }
    }

    private func heightCacheKey(for width: CGFloat) -> HeightCacheKey {
        HeightCacheKey(
            rpid: comment.rpid,
            widthHalfPt: Int((width * 2).rounded()),
            categoryRaw: traitCollection.preferredContentSizeCategory.rawValue,
            sizeClassRaw: traitCollection.horizontalSizeClass.rawValue,
            insetHalfPt: Int((row.inset * 2).rounded()),
            topInsetHalfPt: Int((config.topInset * 2).rounded()),
            bottomInsetHalfPt: Int((config.bottomInset * 2).rounded()),
            avatarSizeHalfPt: Int((row.avatarSize * 2).rounded()),
            isThreadReply: row.isThreadReply,
            showsInlineReplies: row.showsInlineReplies,
            rcount: comment.rcount,
            isExpanded: primaryMessage.isExpanded,
            isCollapsed: isCurrentlyCollapsed,
            mediaCount: currentMediaCount,
            hasJumpCardTitle: activeJumpCardTitle != nil,
            hasPoll: currentHasPoll,
            hasNote: currentHasNote,
            upLiked: comment.upAction?.like == true,
            shownReplyCount: currentShownReplyCount,
            hasRareReplyExtras: currentHasRareReplyExtras,
            showsAllReplies: currentShowsAllReplies,
            hasAIButton: activeAssessment != nil,
            divider: config.divider
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let grid, !grid.isHidden {
            grid.updateAvailableWidth(columnWidth(total: bounds.width))
        }
        guard !highlight.isHidden else { return }
        let contentFrame = stack.bounds.inset(
            by: UIEdgeInsets(top: config.topInset, left: 0, bottom: config.bottomInset, right: 0)
        )
        let converted = stack.convert(contentFrame, to: self)
        let frame: CGRect
        if row.inset > 0 {
            frame = converted
        } else {
            let leftOutset: CGFloat = 12
            let rightOutset: CGFloat = 10
            let topOutset: CGFloat = config.topInset > 0 ? min(8, config.topInset - 1) : 7
            let bottomOutset: CGFloat = config.bottomInset > 0 ? min(8, config.bottomInset - 2) : 7
            frame = CGRect(
                x: converted.minX - leftOutset,
                y: converted.minY - topOutset,
                width: max(0, converted.width + leftOutset + rightOutset),
                height: max(0, converted.height + topOutset + bottomOutset)
            )
        }
        highlight.frame = frame
        highlightAccentBar.frame = CGRect(
            x: 0,
            y: 0,
            width: 3,
            height: max(0, frame.height)
        )
    }

    func fittedSize(for width: CGFloat) -> CGSize {
        if let fittedSize, fittedSize.width == width { return fittedSize.size }
        let bypassHeightCache = currentHasPoll || !polls.isEmpty
        let key = bypassHeightCache ? nil : heightCacheKey(for: width)
        if let key, let cachedHeight = Self.heightCache[key] {
            let colW = columnWidth(total: width)
            if let grid, !grid.isHidden { grid.updateAvailableWidth(colW) }
            if !isCurrentlyCollapsed {
                primaryMessage.prepareForFitting(width: colW)
                if !repliesBox.isHidden {
                    let replyWidth = max(1, colW - 24)
                    for slot in previewSlots where !slot.isHidden {
                        slot.prepareForFitting(width: replyWidth)
                    }
                }
            }
            let size = CGSize(width: width, height: cachedHeight)
            fittedSize = (width, size)
            return size
        }
        let size = systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        if size.height.isFinite, size.height > 0, size.height < UIView.layoutFittingExpandedSize.height {
            fittedSize = (width, size)
            if let key {
                if Self.heightCache.count >= 512 {
                    Self.heightCache.removeAll(keepingCapacity: true)
                }
                Self.heightCache[key] = size.height
            }
        }
        return size
    }

    private func invalidateFittedSize() {
        fittedSize = nil
        invalidateIntrinsicContentSize()
        invalidateCollectionViewLayoutIfNeeded()
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
                                         verticalFittingPriority: UILayoutPriority) -> CGSize {
        if targetSize.width > 0 {
            let width = columnWidth(total: targetSize.width)
            if let grid, !grid.isHidden { grid.updateAvailableWidth(width) }
            if !isCurrentlyCollapsed {
                primaryMessage.prepareForFitting(width: width)
                if !repliesBox.isHidden {
                    let replyWidth = max(1, width - 24)
                    for slot in previewSlots where !slot.isHidden {
                        slot.prepareForFitting(width: replyWidth)
                    }
                }
            }
        }
        return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority,
                                            verticalFittingPriority: verticalFittingPriority)
    }

    private func columnWidth(total: CGFloat) -> CGFloat {
        total > 0 ? max(1, total - row.inset * 2 - row.avatarSize - row.avatarSpacing) : CommentMediaMetrics.maxWidth
    }

    private func roleFont(_ role: AppTextRole, weight: UIFont.Weight? = nil) -> UIFont {
        UIKitFeedFont.font(for: role, weight: weight, traitCollection: traitCollection)
    }

    private func styleInset(_ view: UIView) {
        view.layer.cornerRadius = AppRadius.card
        view.layer.cornerCurve = .continuous
        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.06)
                : .secondarySystemBackground
        }
    }
}

extension NativeCommentRow {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.menu() }
    }
}

private extension NativeCommentRow {
    var presenter: UIViewController? {
        guard window != nil else { return nil }
        var responder: UIResponder? = self
        while let node = responder {
            if let controller = node as? UIViewController {
                var top = controller
                while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
                return top
            }
            responder = node.next
        }
        return nil
    }

    func menu() -> UIMenu {
        let target = comment
        let own = AuthManager.shared.dedeUserID == String(target.mid)
        let loggedIn = AuthManager.shared.isLoggedIn
        var items: [UIMenuElement] = [UIAction(title: String(localized: "Copy Text"), image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = target.content.message
        }]
        if let reply = row.onReply {
            items.append(UIAction(title: String(localized: "Reply"), image: UIImage(systemName: "bubble.right")) { _ in reply(target) })
        }
        if loggedIn, target.oid != nil {
            let disliked = action.currentReaction(for: target).disliked
            items.append(UIAction(title: disliked ? String(localized: "Remove dislike") : String(localized: "Dislike"),
                                  image: UIImage(systemName: "hand.thumbsdown"),
                                  attributes: action.hateInFlight || action.likeInFlight ? .disabled : []) { [weak self] _ in
                guard let self, comment.rpid == target.rpid else { return }
                action.toggleHate(for: target)
            })
        }
        if !own {
            let blocked = LocalContentFilterStore.shared.isUPBlockedLocally(target.mid)
            items.append(UIAction(title: blocked ? String(localized: "Unblock User Locally") : String(localized: "Locally Block User"),
                                  image: UIImage(systemName: "person.slash"), attributes: blocked ? [] : .destructive) { [weak self] _ in
                guard let self, comment.rpid == target.rpid else { return }
                action.toggleLocalBlockUser(for: target)
            })
        }
        items.append(UIAction(title: String(localized: "Add Comment Filter Keyword…"), image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in
            guard let self, comment.rpid == target.rpid else { return }
            showKeywordEditor(for: target)
        })
        if loggedIn, let oid = target.oid {
            let reasons = CommentAPI.reportReasons.map { reason in
                UIAction(title: reason.label) { [weak self] _ in
                    guard let self, comment.rpid == target.rpid else { return }
                    if reason.code == 0 { showOtherReport(for: target, oid: oid) }
                    else { action.report(oid: oid, reason: reason.code, comment: target) }
                }
            }
            items.append(UIMenu(title: String(localized: "Report"), image: UIImage(systemName: "flag"), children: reasons))
        }
        if loggedIn && !own {
            let blocked = BlocklistManager.shared.blockedMids.contains(target.mid)
            let disabled = BlocklistManager.shared.isMutating(mid: target.mid)
            let title = blocked ? String(localized: "Remove from Bilibili Blacklist") : String(localized: "Add to Bilibili Blacklist")
            items.append(UIAction(title: title, image: UIImage(systemName: "hand.raised"),
                                  attributes: disabled ? .disabled : blocked ? [] : .destructive) { [weak self] _ in
                guard let self, comment.rpid == target.rpid else { return }
                action.setBlocked(!blocked, for: target)
            })
        }
        if own, let delete = row.onDelete, let oid = target.oid {
            items.append(UIAction(title: String(localized: "Delete Comment"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self, comment.rpid == target.rpid else { return }
                action.deleteOwn(oid: oid, comment: target, onDelete: delete)
            })
        }
        return UIMenu(children: items)
    }

    func showKeywordEditor(for target: CommentResult.CommentItem) {
        let text = target.content.displayMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = UIAlertController(title: String(localized: "Add Comment Filter Keyword"), message: text, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text.count <= 20 ? text : nil
            field.placeholder = String(localized: "Enter keyword or regex to filter")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        func add(regex: Bool, from alert: UIAlertController?) {
            guard let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            if regex, (try? NSRegularExpression(pattern: value)) == nil {
                scheduleMainRunloopTurn { [weak self] in self?.showMessage(String(localized: "Invalid regular expression")) }
                return
            }
            let store = LocalContentFilterStore.shared
            guard let rule = store.addCommentKeyword(value, isRegex: regex) else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            ContentFilterUndoToastCenter.shared.show(
                message: String(format: String(localized: "Added comment filter \"%@\""), rule.pattern),
                systemImage: "line.3.horizontal.decrease.circle"
            ) { store.removeCommentKeyword(id: rule.id) }
        }
        alert.addAction(UIAlertAction(title: String(localized: "Add"), style: .default) { [weak alert] _ in add(regex: false, from: alert) })
        alert.addAction(UIAlertAction(title: String(localized: "Regular Expression"), style: .default) { [weak alert] _ in add(regex: true, from: alert) })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        presenter?.present(alert, animated: true)
    }

    func showOtherReport(for target: CommentResult.CommentItem, oid: Int) {
        let alert = UIAlertController(title: String(localized: "Report"),
                                       message: String(localized: "A description is required for this report type."), preferredStyle: .alert)
        alert.addTextField { $0.placeholder = String(localized: "Describe the problem") }
        alert.addAction(UIAlertAction(title: String(localized: "Report"), style: .destructive) { [weak self, weak alert] _ in
            guard let self, comment.rpid == target.rpid,
                  let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            action.report(oid: oid, reason: 0, content: text, comment: target)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        presenter?.present(alert, animated: true)
    }

    func showAssessment(_ assessment: CommentAIAssessment) {
        let title = String(localized: "Suspected AI comment (\(assessment.score)%)")
        let alert = UIAlertController(title: title, message: assessment.reasons.joined(separator: "\n"), preferredStyle: .alert)
        if revealedAI {
            alert.addAction(UIAlertAction(title: String(localized: "Collapse"), style: .default) { [weak self] _ in
                guard let self else { return }
                self.revealedAI = false
                Self.invalidateCachedHeights(for: self.comment.rpid)
                self.refresh()
                self.invalidateFittedSize()
            })
        }
        let mid = comment.mid
        let name = comment.member.uname
        alert.addAction(UIAlertAction(title: String(localized: "Allow Author"), style: .default) { _ in
            _ = CommentAIFilterEngine.shared.allowAuthor(mid: mid, name: name)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Close"), style: .cancel))
        presenter?.present(alert, animated: true)
    }

    func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
        presenter?.present(alert, animated: true)
    }


}

@MainActor
private final class NativeCommentMessage: UIView {
    private struct AttributedCacheKey: Hashable {
        let rpid: Int
        let prefix: AuthorPrefix?
        let fontSizeTenths: Int
        let accentRGB: UInt32
        let isDark: Bool
    }

    private struct CachedMessage {
        let attributed: NSAttributedString
        let hasLinks: Bool
    }

    private static let linkAttributeKey = NSAttributedString.Key("SwiftPiliCommentLinkURL")
    private static var messageCache: [AttributedCacheKey: CachedMessage] = [:]

    private let label = UILabel()
    private let more = UIButton(type: .system)
    private let stack = UIStackView()
    private var comment: CommentResult.CommentItem?
    struct AuthorPrefix: Equatable, Hashable {
        let name: String
        let isUP: Bool
        let showsAI: Bool
    }

    private var prefix: AuthorPrefix?
    private var lineLimit = 6
    private var expanded = false
    var isExpanded: Bool { expanded }
    private var measuredWidth: CGFloat = 0
    private var renderedAccent: UIColor?
    private var renderedAttributed: NSAttributedString?
    private var hasLinks = false
    private var emoteAttachments: [String: NSTextAttachment] = [:]
    private var hasPendingEmotes = false
    private var load: Task<Void, Never>?
    private var open: ((URL) -> Void)?
    private var tap: (() -> Void)?
    var onExpand: (() -> Void)?

    init() {
        super.init(frame: .zero)
        label.backgroundColor = .clear
        label.numberOfLines = lineLimit
        label.lineBreakMode = .byTruncatingTail
        label.isUserInteractionEnabled = true
        label.setContentCompressionResistancePriority(.required, for: .vertical)

        let recognizer = UITapGestureRecognizer(target: self, action: #selector(didTap(_:)))
        label.addGestureRecognizer(recognizer)

        more.setTitle(String(localized: "View Full Text"), for: .normal)
        more.contentHorizontalAlignment = .leading
        more.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        more.isHidden = true
        more.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            expanded = true
            updateLimit(width: measuredWidth)
            onExpand?()
        }, for: .touchUpInside)

        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(more)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) { (self: NativeCommentMessage, _) in
            self.prepareEmotes()
            self.render()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        load?.cancel()
    }

    func prepareForReuse() {
        guard comment != nil || load != nil || open != nil || tap != nil else { return }
        load?.cancel()
        load = nil
        emoteAttachments.removeAll(keepingCapacity: true)
        hasPendingEmotes = false
        comment = nil
        prefix = nil
        expanded = false
        renderedAttributed = nil
        hasLinks = false
        open = nil
        tap = nil
    }

    func configure(_ comment: CommentResult.CommentItem, prefix: AuthorPrefix?, lineLimit: Int,
                   openURL: @escaping (URL) -> Void, onTap: @escaping () -> Void) {
        open = openURL
        tap = onTap
        label.accessibilityCustomActions = prefix == nil ? nil : [
            UIAccessibilityCustomAction(name: String(localized: "Open Reply")) { [weak self] _ in
                guard let self, let tap else { return false }
                tap()
                return true
            },
        ]
        let same = self.comment?.rpid == comment.rpid && self.comment?.content.displayMessage == comment.content.displayMessage
            && self.comment?.content.resolvedLinks == comment.content.resolvedLinks
            && self.comment?.content.emoteURLs == comment.content.emoteURLs && self.prefix == prefix
        self.comment = comment
        self.prefix = prefix
        let limitChanged = self.lineLimit != lineLimit
        self.lineLimit = lineLimit
        if !same {
            expanded = false
            prepareEmotes()
            render()
        } else if renderedAccent != UIColor(Color.biliAccent) {
            render()
        } else if limitChanged {
            updateLimit(width: measuredWidth)
        }
    }

    private struct SubReplyFontKey: Hashable {
        let isRegular: Bool
        let categoryRaw: String
    }
    private static var subReplyFontCache: [SubReplyFontKey: UIFont] = [:]

    private var messageFont: UIFont {
        let regularWidth = traitCollection.horizontalSizeClass == .regular
        if prefix != nil {
            let key = SubReplyFontKey(
                isRegular: regularWidth,
                categoryRaw: traitCollection.preferredContentSizeCategory.rawValue
            )
            if let cached = Self.subReplyFontCache[key] { return cached }
            let style = AppTypeScale.style(.commentBody, isRegularWidth: regularWidth)
            let font = UIFont.systemFont(ofSize: CommentMetrics.subReplyPointSize(isRegularWidth: regularWidth))
            let scaled = UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: font, compatibleWith: traitCollection)
            Self.subReplyFontCache[key] = scaled
            return scaled
        }
        return UIKitFeedFont.font(for: .commentBody, traitCollection: traitCollection)
    }

    private func accentKey(_ color: UIColor) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32(max(0, min(255, (r * 255).rounded())))
        let gi = UInt32(max(0, min(255, (g * 255).rounded())))
        let bi = UInt32(max(0, min(255, (b * 255).rounded())))
        return (ri << 16) | (gi << 8) | bi
    }

    private func render() {
        guard let comment else { return }
        let font = messageFont
        let accent = UIColor(Color.biliAccent)
        renderedAccent = accent
        more.tintColor = accent

        let cacheKey = AttributedCacheKey(
            rpid: comment.rpid,
            prefix: prefix,
            fontSizeTenths: Int((font.pointSize * 10).rounded()),
            accentRGB: accentKey(accent),
            isDark: traitCollection.userInterfaceStyle == .dark
        )

        if !hasPendingEmotes, let cached = Self.messageCache[cacheKey] {
            renderedAttributed = cached.attributed
            hasLinks = cached.hasLinks
            label.attributedText = cached.attributed
            updateLimit(width: measuredWidth)
            return
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = prefix == nil ? 2 : 1.5
        paragraph.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
        let result = NSMutableAttributedString()
        if let prefix {
            var authorAttributes = base
            authorAttributes[.font] = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
            authorAttributes[.foregroundColor] = UIColor.label.withAlphaComponent(0.88)
            result.append(NSAttributedString(string: prefix.name, attributes: authorAttributes))
            if prefix.isUP {
                result.append(NSAttributedString(string: " ", attributes: authorAttributes))
                let attachment = NSTextAttachment(image: UPBadge.inlineImage)
                attachment.bounds = CGRect(origin: CGPoint(x: 0, y: -1.5), size: UPBadge.inlineImage.size)
                result.append(NSAttributedString(attachment: attachment))
            }
            authorAttributes[.foregroundColor] = UIColor.secondaryLabel
            if prefix.showsAI {
                var badgeAttributes = authorAttributes
                badgeAttributes[.font] = UIKitFeedFont.font(for: .overlayBadge, weight: .medium, traitCollection: traitCollection)
                result.append(NSAttributedString(string: " [AI]", attributes: badgeAttributes))
            }
            result.append(NSAttributedString(string: "：", attributes: authorAttributes))
        }
        let body = comment.content.displayMessage
        var links = UIKitDynamicRichTextBuilder.inlineLinks(in: body)
        if !comment.content.resolvedLinks.isEmpty {
            links.merge(comment.content.resolvedLinks) { _, explicit in explicit }
        }
        let timestamps = EmoteText.timestampLinks(in: body)
        if !timestamps.isEmpty {
            links.merge(timestamps) { explicit, _ in explicit }
        }
        var foundLink = false
        if links.isEmpty {
            if emoteAttachments.isEmpty {
                result.append(NSAttributedString(string: body, attributes: base))
            } else {
                appendEmotes(in: body, attrs: base, to: result)
            }
        } else {
            for run in EmoteLinkRunCache.shared.runs(body, links: links) {
                var attrs = base
                if let url = run.url {
                    foundLink = true
                    attrs[Self.linkAttributeKey] = url
                    attrs[.foregroundColor] = accent
                    if url.scheme == "swiftpili", url.host == "seek" {
                        attrs[.font] = UIFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .medium)
                    }
                    result.append(NSAttributedString(string: run.text, attributes: attrs))
                } else if emoteAttachments.isEmpty {
                    result.append(NSAttributedString(string: run.text, attributes: attrs))
                } else {
                    appendEmotes(in: run.text, attrs: attrs, to: result)
                }
            }
        }

        renderedAttributed = result
        hasLinks = foundLink
        if !hasPendingEmotes {
            if Self.messageCache.count >= 512 {
                Self.messageCache.removeAll(keepingCapacity: true)
            }
            Self.messageCache[cacheKey] = CachedMessage(attributed: result, hasLinks: foundLink)
        }
        label.attributedText = result
        updateLimit(width: measuredWidth)
    }

    private func fragments(in text: String) -> [Substring] {
        var fragments: [Substring] = []
        var tail = text[...]
        while let start = tail.firstIndex(of: "["), let end = tail[start...].firstIndex(of: "]") {
            if start > tail.startIndex { fragments.append(tail[..<start]) }
            fragments.append(tail[start...end])
            tail = tail[tail.index(after: end)...]
        }
        if !tail.isEmpty { fragments.append(tail) }
        return fragments
    }

    private func appendEmotes(in text: String, attrs: [NSAttributedString.Key: Any], to result: NSMutableAttributedString) {
        for fragment in fragments(in: text) {
            let token = String(fragment)
            if let attachment = emoteAttachments[token] {
                let string = NSMutableAttributedString(attachment: attachment)
                string.addAttributes(attrs, range: NSRange(location: 0, length: string.length))
                result.append(string)
            } else {
                result.append(NSAttributedString(string: token, attributes: attrs))
            }
        }
    }

    private func prepareEmotes() {
        load?.cancel()
        load = nil
        emoteAttachments.removeAll(keepingCapacity: true)
        hasPendingEmotes = false
        guard let content = comment?.content, !content.emoteURLs.isEmpty else { return }
        let font = messageFont
        let height = font.emoteBoxHeight
        let scale = max(1, traitCollection.displayScale)
        var missing: [String: String] = [:]
        for (token, url) in content.emoteURLs where content.displayMessage.contains(token) {
            let attachment = NSTextAttachment()
            attachment.bounds = CGRect(x: 0, y: font.emoteBaselineOffset, width: height, height: height)
            attachment.accessibilityLabel = content.emote?[token]?.meta?.alias ?? token
            if let image = EmoteImageLoader.shared.residentImage(for: url, height: height, source: .original) {
                attachment.image = image.fittedInCommentEmoteBox(side: height)
            } else {
                attachment.image = CommentSymbolCache.image("face.smiling", pointSize: height * 0.78, weight: .regular)?
                    .withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
                missing[token] = url
            }
            emoteAttachments[token] = attachment
        }
        guard !missing.isEmpty else { return }
        hasPendingEmotes = true
        load = Task { @MainActor [weak self] in
            let loaded = await withTaskGroup(of: (String, UIImage?).self, returning: [String: UIImage].self) { group in
                for (token, url) in missing {
                    group.addTask {
                        (token, await EmoteImageLoader.shared.image(for: url, height: height, scale: scale, source: .original))
                    }
                }
                var loaded: [String: UIImage] = [:]
                for await (token, image) in group { loaded[token] = image }
                return loaded
            }
            guard !Task.isCancelled, let self else { return }
            var changed = false
            for (token, image) in loaded {
                guard let attachment = self.emoteAttachments[token] else { continue }
                attachment.image = image.fittedInCommentEmoteBox(side: height)
                changed = true
            }
            self.hasPendingEmotes = false
            if changed, let current = self.renderedAttributed {
                self.label.attributedText = current
                self.label.setNeedsDisplay()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        prepareForFitting(width: bounds.width)
    }

    func prepareForFitting(width: CGFloat) {
        guard width > 0 else { return }
        if abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
        }
        guard abs(width - measuredWidth) > 0.5 else { return }
        updateLimit(width: width)
    }

    private func updateLimit(width: CGFloat) {
        measuredWidth = width
        if width > 0, abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
        }
        let maximum = expanded ? 0 : lineLimit
        if label.numberOfLines != maximum {
            label.numberOfLines = maximum
            label.invalidateIntrinsicContentSize()
        }
        let truncated = !expanded && prefix == nil && width > 0 && UIKitDynamicRichTextBuilder.isAttributedText(
            renderedAttributed ?? NSAttributedString(), truncatedAtWidth: width, lineLimit: lineLimit
        )
        if more.isHidden == truncated { more.isHidden = !truncated }
    }

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        if hasLinks, let url = linkURL(at: recognizer.location(in: label)) {
            if !EmoteText.handleSeekURL(url) {
                open?(url)
            }
            return
        }
        tap?()
    }

    /// Lazy tap-only TextKit hit-test: zero NSLayoutManager cost during 120Hz scrolling.
    private func linkURL(at point: CGPoint) -> URL? {
        guard let attributed = renderedAttributed, attributed.length > 0,
              label.bounds.width > 1, label.bounds.height > 1 else { return nil }
        let storage = NSTextStorage(attributedString: attributed)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: label.bounds.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = label.numberOfLines
        container.lineBreakMode = label.lineBreakMode
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)

        let textRect = manager.usedRect(for: container)
        let yOffset = (label.bounds.height - textRect.height) * 0.5
        let adjustedPoint = CGPoint(x: point.x, y: point.y - yOffset)
        guard textRect.contains(adjustedPoint) else { return nil }
        let glyphIndex = manager.glyphIndex(for: adjustedPoint, in: container)
        guard glyphIndex < manager.numberOfGlyphs else { return nil }
        let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.contains(adjustedPoint) else { return nil }
        let charIndex = manager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < storage.length else { return nil }
        return storage.attribute(Self.linkAttributeKey, at: charIndex, effectiveRange: nil) as? URL
    }
}

@MainActor
private final class NativeCommentPollView: UIStackView {
    let id: Int
    var onHeightChange: (() -> Void)?
    private let initialTitle: String?
    private var info: VoteInfo?
    private var selection: Set<Int> = []
    private var task: Task<Void, Never>?
    private var isSubmitting = false
    private var loadFailed = false
    private var errorText: String?
    private var accent: UIColor { UIColor(.biliAccent) }

    init(id: Int, initialTitle: String?) {
        self.id = id
        self.initialTitle = initialTitle
        super.init(frame: .zero)
        accessibilityIdentifier = "comment.poll"
        axis = .vertical
        spacing = 10
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
        backgroundColor = UIColor(AppFill.inset)
        layer.cornerRadius = AppRadius.card
        layer.cornerCurve = .continuous
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: NativeCommentPollView, _) in self.render(notifyHeightChange: true) }
        render()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    deinit { task?.cancel() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, info == nil, task == nil, !loadFailed else { return }
        task = Task { [weak self, id] in
            do {
                let info = try await VoteAPI.getInfo(voteId: id)
                guard let self, !Task.isCancelled else { return }
                self.info = info
            } catch {
                guard let self, !Task.isCancelled else { return }
                loadFailed = true
            }
            self?.task = nil
            self?.render(notifyHeightChange: true)
        }
    }

    private func render(notifyHeightChange: Bool = false) {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        let symbol = UIImageView(image: UIImage(systemName: "chart.bar.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
        symbol.tintColor = accent
        let title = label(info?.title ?? initialTitle ?? String(localized: "Poll"), style: .subheadline, weight: .semibold)
        title.numberOfLines = 2
        let chip = row([label(String(localized: "Poll"), style: .caption2, weight: .medium, color: accent)], spacing: 0)
        chip.isLayoutMarginsRelativeArrangement = true
        chip.directionalLayoutMargins = .init(top: 2, leading: 6, bottom: 2, trailing: 6)
        chip.backgroundColor = accent.withAlphaComponent(0.12)
        chip.layer.cornerRadius = 8
        chip.setContentCompressionResistancePriority(.required, for: .horizontal)
        addArrangedSubview(row([symbol, title, UIView(), chip], spacing: 6))
        if let info {
            renderOptions(info)
        } else if loadFailed {
            addArrangedSubview(label(String(localized: "Couldn't load poll"), style: .caption, color: .secondaryLabel))
        } else {
            for _ in 0..<2 {
                let placeholder = UIView()
                placeholder.backgroundColor = .quaternarySystemFill
                placeholder.layer.cornerRadius = AppRadius.thumbnail
                placeholder.heightAnchor.constraint(equalToConstant: 34).isActive = true
                addArrangedSubview(placeholder)
            }
        }
        if let errorText { addArrangedSubview(label(errorText, style: .caption2, color: .systemRed)) }
        if notifyHeightChange { onHeightChange?() }
    }

    private func renderOptions(_ info: VoteInfo) {
        let ended = info.endTime.map { $0 > 0 && Double($0) < Date().timeIntervalSince1970 } ?? false
        let showsResults = ended || !info.myVotes.isEmpty
        let maximum = max(1, info.choiceCnt ?? 1)
        let ballots = info.options.reduce(0) { $0 + ($1.cnt ?? 0) }
        let denominator = maximum > 1 && (info.joinNum ?? 0) > 0 ? (info.joinNum ?? ballots) : ballots
        for option in info.options {
            let title = option.desc ?? ""
            if showsResults {
                let ratio = denominator > 0 ? min(1, max(0, Double(option.cnt ?? 0) / Double(denominator))) : 0
                addArrangedSubview(resultRow(title, selected: info.myVotes.contains(option.idx), ratio: ratio))
            } else {
                let selected = selection.contains(option.idx)
                var config = UIButton.Configuration.plain()
                config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle",
                                       withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
                config.imageColorTransformer = UIConfigurationColorTransformer { [accent] _ in selected ? accent : .quaternaryLabel }
                config.attributedTitle = AttributedString(title, attributes: AttributeContainer([
                    .font: UIKitFeedFont.systemFont(textStyle: .footnote, traitCollection: traitCollection), .foregroundColor: UIColor.label,
                ]))
                config.imagePadding = 8
                config.titleLineBreakMode = .byWordWrapping
                config.contentInsets = .init(top: 8, leading: 10, bottom: 8, trailing: 10)
                let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                    self?.toggle(option.idx, maximum: maximum)
                })
                button.contentHorizontalAlignment = .leading
                button.backgroundColor = selected ? accent.withAlphaComponent(0.10) : UIColor(AppFill.nested)
                button.layer.cornerRadius = AppRadius.thumbnail
                button.isEnabled = !isSubmitting
                if selected { button.accessibilityTraits.insert(.selected) }
                addArrangedSubview(button)
            }
        }
        let participants = info.joinNum ?? ballots
        let footer = row([label(String(localized: "\(participants) joined"), style: .caption2, color: .tertiaryLabel)], spacing: 8)
        if ended {
            footer.addArrangedSubview(label(String(localized: "Poll ended"), style: .caption2, color: .tertiaryLabel))
        } else if !showsResults, maximum > 1 {
            footer.addArrangedSubview(label(String(localized: "Choose up to \(maximum)"), style: .caption2, color: .tertiaryLabel))
        }
        footer.addArrangedSubview(UIView())
        if !showsResults {
            var config = UIButton.Configuration.filled()
            config.cornerStyle = .capsule
            config.contentInsets = .init(top: 5, leading: 16, bottom: 5, trailing: 16)
            config.baseBackgroundColor = selection.isEmpty ? UIColor(AppFill.inset) : accent
            config.baseForegroundColor = selection.isEmpty ? .secondaryLabel : .white
            config.showsActivityIndicator = isSubmitting
            config.attributedTitle = AttributedString(String(localized: "Vote"), attributes: AttributeContainer([
                .font: UIKitFeedFont.systemFont(textStyle: .footnote, weight: .semibold, traitCollection: traitCollection),
            ]))
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.submit() })
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.isEnabled = !selection.isEmpty && !isSubmitting
            footer.addArrangedSubview(button)
        }
        addArrangedSubview(footer)
    }

    private func resultRow(_ title: String, selected: Bool, ratio: Double) -> UIView {
        let percentage = label("\(Int((ratio * 100).rounded()))%", style: .caption, weight: .medium, color: .secondaryLabel)
        percentage.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = row([label(title, style: .footnote)], spacing: 8)
        if selected {
            let checkmark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
            checkmark.tintColor = accent
            line.addArrangedSubview(checkmark)
        }
        line.addArrangedSubview(UIView())
        line.addArrangedSubview(percentage)
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = .init(top: 8, leading: 10, bottom: 8, trailing: 10)
        line.backgroundColor = UIColor(AppFill.nested)
        line.layer.cornerRadius = AppRadius.thumbnail
        line.clipsToBounds = true
        let fill = UIView()
        fill.backgroundColor = accent.withAlphaComponent(selected ? 0.22 : 0.12)
        fill.layer.cornerRadius = AppRadius.thumbnail
        fill.translatesAutoresizingMaskIntoConstraints = false
        line.insertSubview(fill, at: 0)
        NSLayoutConstraint.activate([
            fill.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            fill.topAnchor.constraint(equalTo: line.topAnchor),
            fill.bottomAnchor.constraint(equalTo: line.bottomAnchor),
            fill.widthAnchor.constraint(equalTo: line.widthAnchor, multiplier: CGFloat(ratio), constant: ratio == 0 ? 4 : 0),
        ])
        return line
    }

    private func toggle(_ option: Int, maximum: Int) {
        if selection.remove(option) == nil {
            if maximum == 1 { selection = [option] }
            else if selection.count < maximum { selection.insert(option) }
        }
        render()
    }

    private func submit() {
        guard !isSubmitting, !selection.isEmpty else { return }
        guard AuthManager.shared.isLoggedIn else {
            errorText = String(localized: "Login required")
            render(notifyHeightChange: true)
            return
        }
        let hadError = errorText != nil
        isSubmitting = true
        errorText = nil
        render(notifyHeightChange: hadError)
        task = Task { [weak self, id, selection] in
            do {
                try await VoteAPI.vote(voteId: id, choices: selection.sorted())
                guard let self, !Task.isCancelled else { return }
                self.info = nil
                render(notifyHeightChange: true)
                do {
                    self.info = try await VoteAPI.getInfo(voteId: id)
                } catch {
                    guard !Task.isCancelled else { return }
                    loadFailed = true
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                errorText = String(format: String(localized: "Vote failed: %@"), error.localizedDescription)
            }
            self?.task = nil
            self?.isSubmitting = false
            self?.render(notifyHeightChange: true)
        }
    }

    private func row(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = spacing
        row.alignment = .center
        return row
    }

    private func label(_ text: String, style: AppTextStyle, weight: UIFont.Weight? = nil, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = UIKitFeedFont.systemFont(textStyle: style, weight: weight, traitCollection: traitCollection)
        label.numberOfLines = 0
        return label
    }
}

@MainActor
private final class CommentJumpCardButton: UIControl {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let chevronView = UIImageView()
    private let stack = UIStackView()
    private let onTap: () -> Void

    init(title: String, symbol: String, accent: UIColor, traitCollection: UITraitCollection, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button

        layer.cornerRadius = AppRadius.control
        layer.cornerCurve = .continuous
        layer.borderWidth = AppStroke.hairlineWidth

        let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: traitCollection)
        iconView.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
        )
        iconView.tintColor = accent
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = font
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        chevronView.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: max(10, font.pointSize * 0.78), weight: .semibold)
        )
        chevronView.tintColor = .tertiaryLabel
        chevronView.contentMode = .scaleAspectFit
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 7
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(chevronView)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])

        addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
        updateTitle(title)
        applyChrome()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: CommentJumpCardButton, _) in
            self.applyChrome()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateTitle(_ title: String) {
        titleLabel.text = title
        accessibilityLabel = title
    }

    private func applyChrome() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = UIColor(AppFill.nested).withAlphaComponent(isDark ? 0.85 : 0.72)
        layer.borderColor = UIColor.label.withAlphaComponent(isDark ? 0.14 : 0.09)
            .resolvedColor(with: traitCollection).cgColor
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            let target: CGFloat = isHighlighted ? 0.68 : 1.0
            if UIAccessibility.isReduceMotionEnabled {
                alpha = target
            } else {
                UIView.animate(withDuration: isHighlighted ? 0.08 : 0.16, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = target
                }
            }
        }
    }
}

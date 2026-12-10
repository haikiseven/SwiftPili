import UIKit

@MainActor
final class UIKitDynamicCardCell: UICollectionViewCell, UIGestureRecognizerDelegate {
    struct Actions {
        var onOpenPost: (() -> Void)?
        var onOpenQuotedPost: ((String) -> Void)?
        var onOpenProfile: ((Int) -> Void)?
        var onOpenVideo: ((VideoRouteTarget) -> Void)?
        var onOpenArticle: ((Int) -> Void)?
        var onOpenLiveRoom: ((Int) -> Void)?
        var onOpenURL: ((URL) -> Void)?
        var onImageTap: ((ImagePreviewItem) -> Void)?
        var onRepost: (() -> Void)?
        var onComment: (() -> Void)?
        var onLike: (() -> Void)?
        var onToggleFollow: (() -> Void)?
    }

    struct Model {
        let item: DynamicFeedResult.DynamicItem
        var interactionStore: MomentInteractionStore?
        var fallbackLikeState: (liked: Bool, count: Int) = (false, 0)
        var followState: UIKitDynamicAuthorRowView.FollowState?
        var availableWidth: CGFloat?
        var expanded: Bool = false
        var showsCardBackground: Bool = true
        var usesFlushHorizontalInsets: Bool = false
        var showsDetailMetaFooter: Bool = false
        var actions: Actions = .init()
    }

    var contextMenuPreviewView: UIView { platter }
    var contextMenuPreviewCornerRadius: CGFloat { AppRadius.panel }

    func resetHighlightForContextMenu() {
        platter.layer.removeAllAnimations()
        platter.alpha = 1.0
    }

    private final class QuotedSlotView: UIView, UIGestureRecognizerDelegate {
        let contentView = UIKitDynamicSourceContentView()
        var onTapPost: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contentView)
            NSLayoutConstraint.activate([
                contentView.topAnchor.constraint(equalTo: topAnchor),
                contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.delegate = self
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard onTapPost != nil, let touchView = touch.view else { return false }
            if contentView.containsInteractivePoll(at: touchView) { return false }
            var current: UIView? = touchView
            while let view = current, view !== self {
                if view is UIControl { return false }
                if let rich = view as? UIKitDynamicRichTextView,
                   rich.onOpenPost != nil || rich.isLinkTouch(touch) { return false }
                if let media = view as? UIKitDynamicMediaCardView, media.onTap != nil { return false }
                if view is UIKitDynamicDrawGridView { return false }
                current = view.superview
            }
            return true
        }

        @objc private func handleTap() { onTapPost?() }
    }

    private let platter = UIView()
    private let rootStack = UIStackView()
    private let authorRow = UIKitDynamicAuthorRowView()
    private let mainSourceView = UIKitDynamicSourceContentView()
    private let quoteContainer = UIView()
    private let quoteAccentBar = UIView()
    private let quoteStack = UIStackView()
    private var quotedSlots: [QuotedSlotView] = []
    private let detailMetaFooterLabel = UILabel()
    private let actionBar = UIKitDynamicActionBarView()

    private var rootLeadingConstraint: NSLayoutConstraint?
    private var rootTrailingConstraint: NSLayoutConstraint?
    private var rootTopConstraint: NSLayoutConstraint?
    private var rootBottomConstraint: NSLayoutConstraint?
    private var showsCardPlatter = true
    private var onOpenPost: (() -> Void)?
    private var lastPlatterStyleKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        platter.translatesAutoresizingMaskIntoConstraints = false
        platter.layer.cornerRadius = AppRadius.panel
        platter.layer.cornerCurve = .continuous
        contentView.addSubview(platter)

        let platterTap = UITapGestureRecognizer(target: self, action: #selector(handlePlatterTap))
        platterTap.delegate = self
        platter.addGestureRecognizer(platterTap)

        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 10
        platter.addSubview(rootStack)

        quoteContainer.backgroundColor = .tertiarySystemFill
        quoteContainer.layer.cornerRadius = AppRadius.card
        quoteContainer.layer.cornerCurve = .continuous
        quoteContainer.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
        quoteContainer.clipsToBounds = true
        quoteAccentBar.translatesAutoresizingMaskIntoConstraints = false
        quoteAccentBar.layer.cornerRadius = 1.5
        quoteAccentBar.isHidden = false
        quoteContainer.addSubview(quoteAccentBar)
        quoteStack.translatesAutoresizingMaskIntoConstraints = false
        quoteStack.axis = .vertical
        quoteStack.alignment = .fill
        quoteStack.spacing = 10
        quoteContainer.addSubview(quoteStack)

        detailMetaFooterLabel.isHidden = true
        detailMetaFooterLabel.numberOfLines = 2
        detailMetaFooterLabel.textColor = .tertiaryLabel
        detailMetaFooterLabel.adjustsFontForContentSizeCategory = true

        [authorRow, mainSourceView, quoteContainer, detailMetaFooterLabel, actionBar].forEach {
            rootStack.addArrangedSubview($0)
        }
        rootStack.setCustomSpacing(10, after: authorRow)

        let topC = rootStack.topAnchor.constraint(equalTo: platter.topAnchor, constant: 14)
        let leadC = rootStack.leadingAnchor.constraint(equalTo: platter.leadingAnchor, constant: 16)
        let trailC = rootStack.trailingAnchor.constraint(equalTo: platter.trailingAnchor, constant: -16)
        let botC = rootStack.bottomAnchor.constraint(equalTo: platter.bottomAnchor, constant: -4)
        rootTopConstraint = topC
        rootLeadingConstraint = leadC
        rootTrailingConstraint = trailC
        rootBottomConstraint = botC

        NSLayoutConstraint.activate([
            platter.topAnchor.constraint(equalTo: contentView.topAnchor),
            platter.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            platter.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            platter.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            topC,
            leadC,
            trailC,
            botC,
            quoteAccentBar.leadingAnchor.constraint(equalTo: quoteContainer.leadingAnchor, constant: 6),
            quoteAccentBar.topAnchor.constraint(equalTo: quoteContainer.topAnchor, constant: 12),
            quoteAccentBar.bottomAnchor.constraint(equalTo: quoteContainer.bottomAnchor, constant: -12),
            quoteAccentBar.widthAnchor.constraint(equalToConstant: 3),
            quoteStack.topAnchor.constraint(equalTo: quoteContainer.topAnchor, constant: 12),
            quoteStack.leadingAnchor.constraint(equalTo: quoteAccentBar.trailingAnchor, constant: 8),
            quoteStack.trailingAnchor.constraint(equalTo: quoteContainer.trailingAnchor, constant: -12),
            quoteStack.bottomAnchor.constraint(equalTo: quoteContainer.bottomAnchor, constant: -12),
        ])

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: UIKitDynamicCardCell, _) in
            self.applyPlatterStyle()
            self.detailMetaFooterLabel.font = UIKitFeedFont.systemFont(
                textStyle: .footnote, traitCollection: self.traitCollection
            )
        }
        detailMetaFooterLabel.font = UIKitFeedFont.systemFont(textStyle: .footnote, traitCollection: traitCollection)
        applyPlatterStyle()
    }

    func configure(_ model: Model) {
        let item = model.item
        let hasPostID = item.idStr.map { !$0.isEmpty } ?? false
        let resolvedOpenPost: (() -> Void)? = (!model.expanded && hasPostID) ? model.actions.onOpenPost : nil
        onOpenPost = resolvedOpenPost

        if showsCardPlatter != model.showsCardBackground {
            showsCardPlatter = model.showsCardBackground
            lastPlatterStyleKey = nil
        }
        platter.backgroundColor = model.showsCardBackground ? .secondarySystemBackground : .clear
        let hPad: CGFloat = model.usesFlushHorizontalInsets ? 0 : 16
        rootLeadingConstraint?.constant = hPad
        rootTrailingConstraint?.constant = -hPad
        rootTopConstraint?.constant = model.usesFlushHorizontalInsets ? 8 : 14
        applyPlatterStyle()

        let seedWidth = model.availableWidth
            ?? (bounds.width > 1 ? bounds.width : FeedWidth.fullContainerSeed(cappedTo: ReadableWidth.feed))
        let innerWidth = max(160, seedWidth - hPad * 2)

        if let author = item.modules?.moduleAuthor {
            authorRow.isHidden = false
            authorRow.onOpenProfile = model.actions.onOpenProfile
            authorRow.onToggleFollow = model.actions.onToggleFollow
            authorRow.configure(
                author: author,
                contentType: Self.contentType(for: item),
                isDetail: model.expanded,
                followState: model.followState
            )
        } else {
            authorRow.isHidden = true
            authorRow.prepareForReuse()
        }

        mainSourceView.configure(
            owner: item,
            quoted: false,
            expanded: model.expanded,
            availableWidth: innerWidth,
            actions: makeSourceActions(from: model.actions, postAction: resolvedOpenPost)
        )

        configureQuoteChain(item: item, model: model, innerWidth: innerWidth)

        if model.showsDetailMetaFooter,
           let footerText = item.modules?.moduleAuthor?.detailMetaFooterText {
            detailMetaFooterLabel.isHidden = false
            detailMetaFooterLabel.text = footerText
            detailMetaFooterLabel.font = UIKitFeedFont.systemFont(
                textStyle: .footnote, traitCollection: traitCollection
            )
        } else {
            detailMetaFooterLabel.isHidden = true
            detailMetaFooterLabel.text = nil
        }

        let showsActions = model.interactionStore != nil || model.actions.onLike != nil
            || model.actions.onComment != nil || model.actions.onRepost != nil
        actionBar.isHidden = !showsActions
        rootBottomConstraint?.constant = showsActions ? -4 : -10
        if showsActions {
            actionBar.configure(
                item: item,
                interactionStore: model.interactionStore,
                fallbackLikeState: model.fallbackLikeState,
                onRepost: model.actions.onRepost,
                onComment: model.actions.onComment,
                onLike: model.actions.onLike
            )
        } else {
            actionBar.prepareForReuse()
        }

        if let resolvedOpenPost {
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "View Post")) { _ in
                    resolvedOpenPost()
                    return true
                },
            ]
        } else {
            accessibilityCustomActions = nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onOpenPost = nil
        accessibilityCustomActions = nil
        platter.layer.removeAllAnimations()
        platter.alpha = 1.0
        authorRow.prepareForReuse()
        mainSourceView.prepareForReuse()
        detailMetaFooterLabel.isHidden = true
        detailMetaFooterLabel.text = nil
        for slot in quotedSlots {
            slot.contentView.prepareForReuse()
            slot.onTapPost = nil
            slot.isHidden = true
        }
        quoteContainer.isHidden = true
        actionBar.prepareForReuse()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard onOpenPost != nil, let touchView = touch.view else { return false }
        if mainSourceView.containsInteractivePoll(at: touchView) { return false }
        var current: UIView? = touchView
        while let view = current, view !== platter {
            if view is UIControl { return false }
            if let rich = view as? UIKitDynamicRichTextView,
               rich.onOpenPost != nil || rich.isLinkTouch(touch) { return false }
            if let media = view as? UIKitDynamicMediaCardView, media.onTap != nil { return false }
            if view is UIKitDynamicDrawGridView { return false }
            if let slot = view as? QuotedSlotView {
                if slot.contentView.containsInteractivePoll(at: touchView) { return false }
                if slot.onTapPost != nil { return false }
            }
            current = view.superview
        }
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard onOpenPost != nil, let touch = touches.first, shouldHighlightForTouch(touch) else { return }
        animatePlatterHighlight(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        animatePlatterHighlight(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        animatePlatterHighlight(false)
    }

    private func shouldHighlightForTouch(_ touch: UITouch) -> Bool {
        guard let touchView = touch.view else { return false }
        var current: UIView? = touchView
        while let view = current, view !== platter {
            if view is UIControl { return false }
            if view is UIKitDynamicDrawGridView { return false }
            current = view.superview
        }
        return true
    }

    private func animatePlatterHighlight(_ highlighted: Bool) {
        let target: CGFloat = highlighted ? 0.88 : 1.0
        if UIAccessibility.isReduceMotionEnabled {
            platter.alpha = target
            return
        }
        UIView.animate(
            withDuration: highlighted ? 0.08 : 0.18,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.platter.alpha = target
        }
    }

    @objc private func handlePlatterTap() { onOpenPost?() }
}

private extension UIKitDynamicCardCell {
    func applyPlatterStyle() {
        let traits = traitCollection
        let store = AccentStore.shared
        let key = "\(traits.userInterfaceStyle.rawValue):\(store.theme?.rawValue ?? ""):\(store.scope.rawValue):\(showsCardPlatter)"
        guard lastPlatterStyleKey != key else { return }
        lastPlatterStyleKey = key
        let isDark = traits.userInterfaceStyle == .dark
        platter.layer.borderWidth = showsCardPlatter ? UIKitFeedLayoutMetrics.hairlineWidth : 0
        platter.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.06)).cgColor
        quoteContainer.layer.borderColor = UIColor.separator
            .withAlphaComponent(0.24)
            .resolvedColor(with: traits)
            .cgColor
        let accent = UIColor(store.semanticAccent)
        quoteAccentBar.backgroundColor = accent.withAlphaComponent(0.45)
    }

    func makeSourceActions(
        from actions: Actions,
        postAction: (() -> Void)?
    ) -> UIKitDynamicSourceContentView.Actions {
        .init(
            onOpenPost: postAction,
            onOpenProfile: actions.onOpenProfile,
            onOpenVideo: actions.onOpenVideo,
            onOpenArticle: actions.onOpenArticle,
            onOpenLiveRoom: actions.onOpenLiveRoom,
            onOpenURL: actions.onOpenURL,
            onImageTap: actions.onImageTap
        )
    }

    func configureQuoteChain(item: DynamicFeedResult.DynamicItem, model: Model, innerWidth: CGFloat) {
        let sources = Self.quotedSources(for: item)
        quoteContainer.isHidden = sources.isEmpty
        guard !sources.isEmpty else {
            quotedSlots.forEach {
                $0.contentView.prepareForReuse()
                $0.onTapPost = nil
                $0.isHidden = true
            }
            return
        }

        while quotedSlots.count < sources.count {
            let slot = QuotedSlotView()
            quoteStack.addArrangedSubview(slot)
            quotedSlots.append(slot)
        }

        let quotedWidth = max(160, innerWidth - 26)
        for (index, slot) in quotedSlots.enumerated() {
            guard index < sources.count else {
                slot.contentView.prepareForReuse()
                slot.onTapPost = nil
                slot.isHidden = true
                continue
            }
            let source = sources[index]
            let quotedAction: (() -> Void)? = if let qid = source.idStr, !qid.isEmpty, qid != item.idStr,
                                                  let handler = model.actions.onOpenQuotedPost {
                { handler(qid) }
            } else {
                nil
            }
            slot.isHidden = false
            slot.onTapPost = quotedAction
            slot.contentView.configure(
                owner: source,
                quoted: true,
                expanded: model.expanded,
                availableWidth: quotedWidth,
                actions: makeSourceActions(from: model.actions, postAction: quotedAction)
            )
        }
    }

    static func quotedSources(for item: DynamicFeedResult.DynamicItem) -> [DynamicFeedResult.DynamicItem] {
        var sources: [DynamicFeedResult.DynamicItem] = []
        var next = item.orig?.item
        while let source = next {
            sources.append(source)
            next = source.orig?.item
        }
        return sources
    }

    static func contentType(for item: DynamicFeedResult.DynamicItem) -> String? {
        if item.orig != nil { return String(localized: "Repost") }
        guard let major = item.modules?.moduleDynamic?.major else { return nil }
        if major.archive != nil || major.ugcSeason != nil { return String(localized: "Video") }
        if major.article != nil || (item.articleCvid ?? 0) > 0 { return String(localized: "Article") }
        if major.pgc != nil { return String(localized: "Anime") }
        if major.liveRcmd != nil { return String(localized: "Live") }
        if major.draw?.items?.isEmpty == false || major.opus?.pics?.isEmpty == false {
            return String(localized: "Photos")
        }
        return nil
    }
}

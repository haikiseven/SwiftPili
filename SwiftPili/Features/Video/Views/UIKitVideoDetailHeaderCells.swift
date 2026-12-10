import Kingfisher
import UIKit

// MARK: - Pure UIKit Video Detail Snapshot & Actions

@MainActor
struct UIKitVideoDetailActions {
    let onToggleDescription: () -> Void
    let onOpenAISummary: (VideoInfo, Int) -> Void
    let onOpenUser: (Int) -> Void
    let onToggleFollow: () -> Void
    let onToggleLike: () -> Void
    let onTripleCombo: () -> Void
    let onCoin: (Int) -> Void
    let onPresentFavorite: () -> Void
    let onShare: (VideoInfo) -> Void
    let onToggleWatchLater: () -> Void
    let onOpenURL: (URL) -> Void
    let onSelectMusic: (MusicDestination) -> Void
    let onSelectTag: (VideoTag) -> Void
    let onOpenPartsSheet: () -> Void
    let onOpenSeasonSheet: () -> Void
    let onOpenComments: () -> Void
    let onRetry: () -> Void
}

// MARK: - 1. Title + Stats + AI Summary Cell

@MainActor
final class UIKitVideoTitleStatsCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoTitleStatsCell"

    struct Model: Equatable {
        let title: String
        let canExpand: Bool
        let isExpanded: Bool
        let playsText: String
        let danmakuText: String
        let onlineText: String?
        let timeAgoText: String
        let aiSummarySectionCount: Int?
        let horizontalInset: CGFloat
    }

    private let rootStack = UIStackView()
    private let titleRow = UIView()
    private let titleLabel = UILabel()
    private let chevronView = UIImageView()

    private let statsStack = UIStackView()
    private let playsLabel = UILabel()
    private let danmakuLabel = UILabel()
    private let onlineContainer = UIStackView()
    private let onlineDot = UIView()
    private let onlineLabel = UILabel()
    private let timeLabel = UILabel()

    private let aiSummaryWrapper = UIView()
    private let aiSummaryButton = AISummaryCapsuleButton()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var titleToChevronConstraint: NSLayoutConstraint!
    private var chevronWidthConstraint: NSLayoutConstraint!

    private var canExpand = false
    private var onToggleDescription: (() -> Void)?
    private var onOpenAISummary: (() -> Void)?
    private var lastModel: Model?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        titleLabel.textColor = .label
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.contentMode = .topLeft
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        chevronView.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        )
        chevronView.tintColor = .secondaryLabel
        chevronView.contentMode = .scaleAspectFit
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleRow.addSubview(titleLabel)
        titleRow.addSubview(chevronView)
        titleRow.isUserInteractionEnabled = true
        titleRow.isAccessibilityElement = true
        titleRow.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTitleTap)))

        titleToChevronConstraint = titleLabel.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -8)
        chevronWidthConstraint = chevronView.widthAnchor.constraint(equalToConstant: 14)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            titleToChevronConstraint,

            chevronView.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),
            chevronView.topAnchor.constraint(equalTo: titleRow.topAnchor, constant: 6),
            chevronWidthConstraint,
            chevronView.heightAnchor.constraint(equalToConstant: 14),
        ])

        for label in [playsLabel, danmakuLabel, onlineLabel, timeLabel] {
            label.textColor = .secondaryLabel
            label.numberOfLines = 1
            label.adjustsFontForContentSizeCategory = true
        }
        playsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        danmakuLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        onlineLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        onlineDot.backgroundColor = .systemGreen
        onlineDot.layer.cornerRadius = 2.5
        onlineDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            onlineDot.widthAnchor.constraint(equalToConstant: 5),
            onlineDot.heightAnchor.constraint(equalToConstant: 5),
        ])

        onlineContainer.axis = .horizontal
        onlineContainer.alignment = .center
        onlineContainer.spacing = 3
        onlineContainer.addArrangedSubview(onlineDot)
        onlineContainer.addArrangedSubview(onlineLabel)

        let statsSpacer = UIView()
        statsSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        statsStack.axis = .horizontal
        statsStack.alignment = .center
        statsStack.spacing = 10
        statsStack.addArrangedSubview(playsLabel)
        statsStack.addArrangedSubview(danmakuLabel)
        statsStack.addArrangedSubview(onlineContainer)
        statsStack.addArrangedSubview(statsSpacer)
        statsStack.addArrangedSubview(timeLabel)

        aiSummaryButton.translatesAutoresizingMaskIntoConstraints = false
        aiSummaryButton.accessibilityIdentifier = "video.detail.aiSummaryCapsule"
        aiSummaryButton.accessibilityLabel = String(localized: "AI Summary")
        aiSummaryButton.addTarget(self, action: #selector(handleAISummaryTap), for: .touchUpInside)
        aiSummaryWrapper.addSubview(aiSummaryButton)
        NSLayoutConstraint.activate([
            aiSummaryButton.topAnchor.constraint(equalTo: aiSummaryWrapper.topAnchor),
            aiSummaryButton.bottomAnchor.constraint(equalTo: aiSummaryWrapper.bottomAnchor),
            aiSummaryButton.leadingAnchor.constraint(equalTo: aiSummaryWrapper.leadingAnchor),
            aiSummaryButton.trailingAnchor.constraint(lessThanOrEqualTo: aiSummaryWrapper.trailingAnchor),
        ])

        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 8
        rootStack.addArrangedSubview(titleRow)
        rootStack.addArrangedSubview(statsStack)
        rootStack.addArrangedSubview(aiSummaryWrapper)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        leadingConstraint = rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        let bottomConstraint = rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottomConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottomConstraint,
            leadingConstraint,
            trailingConstraint,
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: UIKitVideoTitleStatsCell, _) in
            if let sectionCount = self.lastModel?.aiSummarySectionCount {
                self.aiSummaryButton.configure(sectionCount: sectionCount)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        // Keep titleLabel pinned to y = 0 during batch height changes instead of
        // letting UILabel's center-anchored frame animation jump the text upward.
        UIView.performWithoutAnimation {
            super.layoutSubviews()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggleDescription = nil
        onOpenAISummary = nil
        lastExpandedState = nil
        lastModel = nil
        chevronView.layer.removeAllAnimations()
        chevronView.transform = .identity
    }

    private var lastExpandedState: Bool?

    func configure(
        model: Model,
        animated: Bool = false,
        onToggleDescription: @escaping () -> Void,
        onOpenAISummary: @escaping () -> Void
    ) {
        self.lastModel = model
        self.canExpand = model.canExpand
        self.onToggleDescription = onToggleDescription
        self.onOpenAISummary = onOpenAISummary

        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset

        let traits = traitCollection
        titleLabel.layer.removeAllAnimations()
        titleLabel.font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traits)
        titleLabel.text = model.title
        titleLabel.numberOfLines = model.isExpanded ? 0 : 2

        chevronView.isHidden = !model.canExpand
        chevronWidthConstraint.constant = model.canExpand ? 14 : 0
        titleToChevronConstraint.constant = model.canExpand ? -8 : 0

        titleRow.accessibilityLabel = model.title
        titleRow.accessibilityTraits = model.canExpand ? .button : .staticText
        titleRow.accessibilityHint = model.canExpand
            ? (model.isExpanded ? String(localized: "Show Less") : String(localized: "Show More"))
            : nil

        let targetTransform = model.isExpanded ? CGAffineTransform(rotationAngle: .pi) : .identity
        let expandedChanged = lastExpandedState != nil && lastExpandedState != model.isExpanded
        lastExpandedState = model.isExpanded
        if animated && expandedChanged && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.chevronView.transform = targetTransform
            }
        } else {
            chevronView.transform = targetTransform
        }

        let statFont = UIKitFeedFont.font(for: .screenStat, traitCollection: traits)
        playsLabel.font = statFont
        danmakuLabel.font = statFont
        onlineLabel.font = statFont
        timeLabel.font = statFont

        playsLabel.text = model.playsText
        danmakuLabel.text = model.danmakuText
        if let online = model.onlineText, !online.isEmpty {
            onlineContainer.isHidden = false
            onlineLabel.text = online
        } else {
            onlineContainer.isHidden = true
        }
        timeLabel.text = model.timeAgoText

        if let sectionCount = model.aiSummarySectionCount {
            aiSummaryWrapper.isHidden = false
            aiSummaryButton.configure(sectionCount: sectionCount)
        } else {
            aiSummaryWrapper.isHidden = true
        }
    }

    @objc private func handleTitleTap() {
        guard canExpand else { return }
        onToggleDescription?()
    }

    @objc private func handleAISummaryTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onOpenAISummary?()
    }
}

@MainActor
private final class AISummaryCapsuleButton: UIButton {
    private let stack = UIStackView()
    private let sparkleView = UIImageView()
    private let titleLbl = UILabel()
    private let sectionsLbl = UILabel()
    private let chevronView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.75
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .button

        sparkleView.image = UIImage(
            systemName: "sparkles",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1, scale: .medium)
        )
        sparkleView.contentMode = .scaleAspectFit
        sparkleView.setContentHuggingPriority(.required, for: .horizontal)
        sparkleView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLbl.text = String(localized: "AI Summary")
        titleLbl.numberOfLines = 1
        titleLbl.setContentCompressionResistancePriority(.required, for: .horizontal)

        sectionsLbl.numberOfLines = 1
        sectionsLbl.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        chevronView.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        chevronView.tintColor = .tertiaryLabel
        chevronView.contentMode = .scaleAspectFit
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(sparkleView)
        stack.addArrangedSubview(titleLbl)
        stack.addArrangedSubview(sectionsLbl)
        stack.addArrangedSubview(chevronView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AISummaryCapsuleButton, _) in
            self.applySurfaceColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool {
        didSet {
            animatePress(pressed: isHighlighted)
        }
    }

    func configure(sectionCount: Int) {
        let accent = UIColor.biliAccent
        sparkleView.tintColor = accent
        titleLbl.font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize,
            weight: .semibold
        )
        titleLbl.textColor = accent
        if sectionCount > 0 {
            sectionsLbl.isHidden = false
            sectionsLbl.font = UIFont.systemFont(
                ofSize: UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection).pointSize,
                weight: .medium
            )
            sectionsLbl.textColor = .secondaryLabel
            sectionsLbl.text = String(localized: "\(sectionCount) sections")
            accessibilityValue = String(localized: "\(sectionCount) sections")
        } else {
            sectionsLbl.isHidden = true
            accessibilityValue = nil
        }
        applySurfaceColors()
    }

    private func applySurfaceColors() {
        let accent = UIColor.biliAccent
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = accent.withAlphaComponent(isDark ? 0.16 : 0.10)
        layer.borderColor = accent.withAlphaComponent(isDark ? 0.30 : 0.22).cgColor
    }
}

// MARK: - 2. Creator Row + Action Bar (with Triple-Combo Hold Ring) Cell

@MainActor
final class UIKitVideoCreatorActionsCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoCreatorActionsCell"

    struct Model: Equatable {
        let videoKey: String
        let ownerMid: Int
        let ownerName: String
        let ownerAvatarURL: String
        let isFollowing: Bool?
        let isFollowMutating: Bool
        let likeCount: Int
        let coinCount: Int
        let favoriteCount: Int
        let shareCount: Int
        let isLiked: Bool
        let isCoined: Bool
        let isFavorited: Bool
        let hasShared: Bool
        let isInWatchLater: Bool
        let compactActions: Bool
        let horizontalInset: CGFloat
    }

    var coinAnchorView: UIView { coinPill }

    private let rootStack = UIStackView()

    // Author row
    private let authorRow = UIStackView()
    private let profileControl = UIButton(type: .custom)
    private let avatarView = UIImageView()
    private let authorNameLabel = UILabel()
    private let followButton = UIButton(type: .system)

    // Action bar
    private let actionStack = UIStackView()
    private let likePill = TripleComboPillControl()
    private let coinPill = DetailActionPillControl()
    private let favPill = DetailActionPillControl()
    private let sharePill = DetailActionPillControl()
    private let watchPill = DetailActionPillControl()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var watchPillFixedWidthConstraint: NSLayoutConstraint!
    private var watchPillEqualWidthConstraint: NSLayoutConstraint!

    private var onOpenUser: (() -> Void)?
    private var onToggleFollow: (() -> Void)?
    private var onToggleLike: (() -> Void)?
    private var onTripleCombo: (() -> Void)?
    private var onTapCoin: (() -> Void)?
    private var onTapFavorite: (() -> Void)?
    private var onTapShare: (() -> Void)?
    private var onToggleWatchLater: (() -> Void)?

    private var currentModel: Model?
    private var lastConfiguredContentSizeCategory: UIContentSizeCategory?
    private var lastConfiguredAccent: UIColor?
    private var isPreviewingTripleCharge = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        avatarView.contentMode = .scaleAspectFill
        avatarView.backgroundColor = .tertiarySystemFill
        avatarView.layer.cornerRadius = 18
        avatarView.clipsToBounds = true
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatarView.widthAnchor.constraint(equalToConstant: 36),
            avatarView.heightAnchor.constraint(equalToConstant: 36),
        ])

        authorNameLabel.textColor = .label
        authorNameLabel.numberOfLines = 1
        authorNameLabel.lineBreakMode = .byTruncatingTail
        authorNameLabel.adjustsFontForContentSizeCategory = true

        let profileStack = UIStackView(arrangedSubviews: [avatarView, authorNameLabel])
        profileStack.axis = .horizontal
        profileStack.alignment = .center
        profileStack.spacing = 10
        profileStack.isUserInteractionEnabled = false
        profileStack.translatesAutoresizingMaskIntoConstraints = false
        profileControl.addSubview(profileStack)
        profileControl.isAccessibilityElement = true
        profileControl.accessibilityTraits = .button
        profileControl.addTarget(self, action: #selector(handleOpenUser), for: .touchUpInside)
        NSLayoutConstraint.activate([
            profileControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            profileStack.leadingAnchor.constraint(equalTo: profileControl.leadingAnchor),
            profileStack.trailingAnchor.constraint(equalTo: profileControl.trailingAnchor),
            profileStack.centerYAnchor.constraint(equalTo: profileControl.centerYAnchor),
        ])

        followButton.setContentHuggingPriority(.required, for: .horizontal)
        followButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        followButton.addTarget(self, action: #selector(handleToggleFollow), for: .touchUpInside)

        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = 10
        authorRow.addArrangedSubview(profileControl)
        authorRow.addArrangedSubview(followButton)

        actionStack.axis = .horizontal
        actionStack.alignment = .fill
        actionStack.distribution = .fill
        actionStack.spacing = 6
        for pill in [likePill as UIView, coinPill, favPill, sharePill, watchPill] {
            actionStack.addArrangedSubview(pill)
        }

        watchPillFixedWidthConstraint = watchPill.widthAnchor.constraint(equalToConstant: 40)
        watchPillEqualWidthConstraint = watchPill.widthAnchor.constraint(equalTo: likePill.widthAnchor)
        NSLayoutConstraint.activate([
            coinPill.widthAnchor.constraint(equalTo: likePill.widthAnchor),
            favPill.widthAnchor.constraint(equalTo: likePill.widthAnchor),
            sharePill.widthAnchor.constraint(equalTo: likePill.widthAnchor),
            watchPillFixedWidthConstraint,
        ])

        likePill.onTap = { [weak self] in self?.onToggleLike?() }
        likePill.onTripleCombo = { [weak self] in self?.onTripleCombo?() }
        likePill.onHoldProgressChanged = { [weak self] progress in
            self?.applyTripleChargePreview(progress: progress)
        }
        coinPill.addTarget(self, action: #selector(handleCoin), for: .touchUpInside)
        favPill.addTarget(self, action: #selector(handleFavorite), for: .touchUpInside)
        sharePill.addTarget(self, action: #selector(handleShare), for: .touchUpInside)
        watchPill.addTarget(self, action: #selector(handleWatchLater), for: .touchUpInside)

        sharePill.accessibilityIdentifier = "videoDetail.share"

        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 12
        rootStack.addArrangedSubview(authorRow)
        rootStack.addArrangedSubview(actionStack)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        leadingConstraint = rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            leadingConstraint,
            trailingConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        currentModel = nil
        lastConfiguredContentSizeCategory = nil
        lastConfiguredAccent = nil
        isPreviewingTripleCharge = false
        avatarView.kf.cancelDownloadTask()
        avatarView.image = nil
        likePill.cancelHold()
        followButton.layer.removeAllAnimations()
        followButton.transform = .identity
        for pill in [likePill as UIView, coinPill, favPill, sharePill, watchPill] {
            pill.layer.removeAllAnimations()
            pill.transform = .identity
            pill.alpha = 1.0
        }
        onOpenUser = nil
        onToggleFollow = nil
        onToggleLike = nil
        onTripleCombo = nil
        onTapCoin = nil
        onTapFavorite = nil
        onTapShare = nil
        onToggleWatchLater = nil
    }

    func configure(
        model: Model,
        animated: Bool = false,
        onOpenUser: @escaping () -> Void,
        onToggleFollow: @escaping () -> Void,
        onToggleLike: @escaping () -> Void,
        onTripleCombo: @escaping () -> Void,
        onTapCoin: @escaping () -> Void,
        onTapFavorite: @escaping () -> Void,
        onTapShare: @escaping () -> Void,
        onToggleWatchLater: @escaping () -> Void
    ) {
        let previous = self.currentModel
        self.currentModel = model
        self.onOpenUser = onOpenUser
        self.onToggleFollow = onToggleFollow
        self.onToggleLike = onToggleLike
        self.onTripleCombo = onTripleCombo
        self.onTapCoin = onTapCoin
        self.onTapFavorite = onTapFavorite
        self.onTapShare = onTapShare
        self.onToggleWatchLater = onToggleWatchLater

        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset

        let watchIconOnly = model.compactActions
        if watchPillFixedWidthConstraint.isActive != watchIconOnly {
            watchPillFixedWidthConstraint.isActive = watchIconOnly
            watchPillEqualWidthConstraint.isActive = !watchIconOnly
        }

        let traits = traitCollection
        let currentAccent = UIColor.biliAccent
        let contentSizeChanged = lastConfiguredContentSizeCategory != traits.preferredContentSizeCategory
        let accentChanged = lastConfiguredAccent != currentAccent
        lastConfiguredContentSizeCategory = traits.preferredContentSizeCategory
        lastConfiguredAccent = currentAccent
        let forceConfigure = previous == nil || contentSizeChanged || accentChanged

        if forceConfigure || previous?.ownerName != model.ownerName || previous?.ownerMid != model.ownerMid {
            authorNameLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .medium, traitCollection: traits)
            authorNameLabel.text = model.ownerName
            profileControl.isEnabled = model.ownerMid > 0
            profileControl.accessibilityLabel = model.ownerName
        }

        let scale = traits.displayScale > 0 ? traits.displayScale : 2
        if previous?.ownerAvatarURL != model.ownerAvatarURL || avatarView.image == nil {
            if !model.ownerAvatarURL.isEmpty {
                let resized = model.ownerAvatarURL.httpsURL.biliResized(
                    toPixel: CGSize(width: 36 * scale, height: 36 * scale)
                )
                if let url = URL(string: resized) {
                    avatarView.kf.setImage(
                        with: url,
                        options: [
                            .processor(DownsamplingImageProcessor(size: CGSize(width: 36, height: 36))),
                            .scaleFactor(scale),
                            .backgroundDecode,
                            .transition(.fade(0.15)),
                        ]
                    )
                }
            } else {
                avatarView.image = nil
            }
        }

        if forceConfigure
            || previous?.isFollowing != model.isFollowing
            || previous?.isFollowMutating != model.isFollowMutating {
            if let isFollowing = model.isFollowing {
                followButton.isHidden = false
                followButton.isEnabled = !model.isFollowMutating
                if forceConfigure || previous?.isFollowing != isFollowing {
                    let followChanged = animated && previous?.isFollowing != nil && previous?.isFollowing != isFollowing
                    let applyFollow = {
                        var cfg = UIButton.Configuration.plain()
                        cfg.cornerStyle = .capsule
                        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
                        cfg.baseForegroundColor = isFollowing ? .secondaryLabel : .white
                        cfg.background.backgroundColor = isFollowing ? .tertiarySystemFill : .biliAccent
                        let font = UIKitFeedFont.font(for: .controlLabel, weight: .semibold, traitCollection: traits)
                        cfg.attributedTitle = AttributedString(
                            isFollowing ? String(localized: "Following") : String(localized: "+ Follow"),
                            attributes: AttributeContainer([.font: font])
                        )
                        self.followButton.configuration = cfg
                    }
                    if followChanged && !UIAccessibility.isReduceMotionEnabled {
                        UIView.performWithoutAnimation {
                            applyFollow()
                            self.authorRow.layoutIfNeeded()
                        }
                        followButton.playPopBounce()
                    } else {
                        applyFollow()
                    }
                }
            } else {
                followButton.isHidden = true
            }
        }

        let sameVideo = previous?.videoKey == model.videoKey && previous != nil
        let compactChanged = previous?.compactActions != model.compactActions

        if forceConfigure || compactChanged
            || previous?.likeCount != model.likeCount
            || previous?.isLiked != model.isLiked {
            likePill.configure(
                label: FormatUtils.viewCount(model.likeCount),
                count: model.likeCount,
                isActive: model.isLiked,
                compact: model.compactActions,
                bounce: animated && sameVideo && previous?.isLiked != model.isLiked
            )
        }
        if forceConfigure || compactChanged || isPreviewingTripleCharge
            || previous?.coinCount != model.coinCount
            || previous?.isCoined != model.isCoined {
            coinPill.configure(
                icon: model.isCoined ? "b.circle.fill" : "b.circle",
                label: FormatUtils.viewCount(model.coinCount),
                isActive: model.isCoined,
                showsCaption: true,
                compact: model.compactActions,
                bounce: animated && sameVideo && previous?.isCoined != model.isCoined,
                accessibilityLabel: String(localized: "Coin"),
                accessibilityValue: "\(model.coinCount)"
            )
        }
        if forceConfigure || compactChanged || isPreviewingTripleCharge
            || previous?.favoriteCount != model.favoriteCount
            || previous?.isFavorited != model.isFavorited {
            favPill.configure(
                icon: model.isFavorited ? "star.fill" : "star",
                label: FormatUtils.viewCount(model.favoriteCount),
                isActive: model.isFavorited,
                showsCaption: true,
                compact: model.compactActions,
                bounce: animated && sameVideo && previous?.isFavorited != model.isFavorited,
                accessibilityLabel: String(localized: "Favorite"),
                accessibilityValue: "\(model.favoriteCount)"
            )
        }
        if forceConfigure || compactChanged
            || previous?.shareCount != model.shareCount
            || previous?.hasShared != model.hasShared {
            sharePill.configure(
                icon: model.hasShared ? "arrowshape.turn.up.right.fill" : "arrowshape.turn.up.right",
                label: FormatUtils.viewCount(model.shareCount),
                isActive: model.hasShared,
                tintNeutralWhenActive: true,
                showsCaption: true,
                compact: model.compactActions,
                bounce: animated && sameVideo && previous?.hasShared != model.hasShared,
                accessibilityLabel: String(localized: "Share"),
                accessibilityValue: "\(model.shareCount)"
            )
        }
        if forceConfigure || compactChanged
            || previous?.isInWatchLater != model.isInWatchLater {
            watchPill.configure(
                icon: model.isInWatchLater ? "clock.fill" : "clock",
                label: String(localized: "Watch"),
                isActive: model.isInWatchLater,
                showsCaption: !model.compactActions,
                compact: model.compactActions,
                bounce: animated && sameVideo && previous?.isInWatchLater != model.isInWatchLater,
                accessibilityLabel: String(localized: "Watch Later"),
                accessibilityValue: nil
            )
        }
    }

    private func applyTripleChargePreview(progress: CGFloat) {
        guard let model = currentModel else { return }
        isPreviewingTripleCharge = progress > 0
        coinPill.configure(
            icon: (model.isCoined || progress > 0.35) ? "b.circle.fill" : "b.circle",
            label: FormatUtils.viewCount(model.coinCount),
            isActive: model.isCoined || progress > 0.35,
            showsCaption: true,
            compact: model.compactActions,
            accessibilityLabel: String(localized: "Coin"),
            accessibilityValue: "\(model.coinCount)"
        )
        favPill.configure(
            icon: (model.isFavorited || progress > 0.65) ? "star.fill" : "star",
            label: FormatUtils.viewCount(model.favoriteCount),
            isActive: model.isFavorited || progress > 0.65,
            showsCaption: true,
            compact: model.compactActions,
            accessibilityLabel: String(localized: "Favorite"),
            accessibilityValue: "\(model.favoriteCount)"
        )
    }

    @objc private func handleOpenUser() { onOpenUser?() }
    @objc private func handleToggleFollow() { onToggleFollow?() }
    @objc private func handleCoin() { onTapCoin?() }
    @objc private func handleFavorite() { onTapFavorite?() }
    @objc private func handleShare() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onTapShare?()
    }
    @objc private func handleWatchLater() { onToggleWatchLater?() }
}

@MainActor
private final class DetailActionPillControl: UIButton {
    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let labelView = UILabel()

    private var isActiveState = false
    private var tintNeutralWhenActiveState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = AppStroke.hairlineWidth
        isAccessibilityElement = true
        accessibilityTraits = .button

        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        labelView.numberOfLines = 1
        labelView.adjustsFontSizeToFitWidth = true
        labelView.minimumScaleFactor = 0.82
        labelView.isUserInteractionEnabled = false
        labelView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(labelView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DetailActionPillControl, _) in
            self.applySurfaceColors(animated: false)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool {
        didSet {
            if UIAccessibility.isReduceMotionEnabled {
                alpha = isHighlighted ? 0.72 : 1.0
                return
            }
            UIView.animate(
                withDuration: isHighlighted ? 0.08 : 0.22,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
                self.alpha = self.isHighlighted ? 0.78 : 1.0
            }
        }
    }

    func configure(
        icon: String,
        label: String,
        isActive: Bool,
        tintNeutralWhenActive: Bool = false,
        showsCaption: Bool,
        compact: Bool,
        bounce: Bool = false,
        accessibilityLabel: String? = nil,
        accessibilityValue: String? = nil
    ) {
        self.isActiveState = isActive
        self.tintNeutralWhenActiveState = tintNeutralWhenActive

        let accent = UIColor.biliAccent
        let fg: UIColor = (isActive && !tintNeutralWhenActive) ? accent : .label

        let iconStyle: UIFont.TextStyle = compact ? .subheadline : .body
        iconView.image = UIImage(
            systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: iconStyle)
        )
        iconView.tintColor = fg

        labelView.isHidden = !showsCaption
        let textStyle: UIFont.TextStyle = compact ? .footnote : .subheadline
        labelView.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traitCollection).pointSize,
            weight: .medium
        )
        labelView.textColor = fg
        labelView.text = label

        if let accessibilityLabel {
            self.accessibilityLabel = accessibilityLabel
        }
        self.accessibilityValue = accessibilityValue
        self.accessibilityTraits = (isActive && !tintNeutralWhenActive) ? [.button, .selected] : [.button]

        let animateBounce = bounce && !UIAccessibility.isReduceMotionEnabled
        applySurfaceColors(animated: animateBounce)
        if animateBounce {
            iconView.playPopBounce()
        }
    }

    private func applySurfaceColors(animated: Bool) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = UIColor.biliAccent
        let highlightedAccent = isActiveState && !tintNeutralWhenActiveState

        let neutralBg: UIColor = isDark
            ? (UIAccessibility.isReduceTransparencyEnabled
                ? UIColor(white: 0.11, alpha: 1)
                : UIColor.white.withAlphaComponent(0.08))
            : .secondarySystemBackground
        let targetBg: UIColor = highlightedAccent
            ? accent.withAlphaComponent(isDark ? 0.22 : 0.13)
            : neutralBg
        let targetBorder: CGColor = highlightedAccent
            ? accent.withAlphaComponent(isDark ? 0.45 : 0.25).cgColor
            : (isDark ? UIColor.white.withAlphaComponent(0.11) : UIColor.black.withAlphaComponent(0.08)).cgColor

        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.backgroundColor = targetBg
                self.layer.borderColor = targetBorder
            }
        } else {
            backgroundColor = targetBg
            layer.borderColor = targetBorder
        }
    }
}

@MainActor
private final class TripleComboPillControl: UIButton {
    private static let holdThresholdSeconds: Double = 0.24
    private static let chargeDurationSeconds: Double = 0.75
    private static let rewindDurationSeconds: Double = 0.16
    private static let strokeAnimationKey = "tripleComboStrokeEnd"

    var onTap: (() -> Void)?
    var onTripleCombo: (() -> Void)?
    var onHoldProgressChanged: ((CGFloat) -> Void)?

    private let stack = UIStackView()
    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let labelView = UILabel()

    private var isActiveState = false
    private var isCompact = true
    private var isCharging = false
    private var didFireTripleCombo = false
    private var cancelledByMovement = false
    private var touchStartPoint: CGPoint = .zero
    private var holdTask: Task<Void, Never>?
    private var rewindHideTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = AppStroke.hairlineWidth
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Like")
        accessibilityHint = String(localized: "Hold for Triple Combo")
        accessibilityTraits = .button

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 22),
            iconContainer.heightAnchor.constraint(equalToConstant: 22),
        ])

        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.lineWidth = 2
        trackLayer.isHidden = true
        iconContainer.layer.addSublayer(trackLayer)

        progressLayer.fillColor = UIColor.clear.cgColor
        progressLayer.lineWidth = 2
        progressLayer.lineCap = .round
        progressLayer.strokeEnd = 0
        progressLayer.isHidden = true
        iconContainer.layer.addSublayer(progressLayer)

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
        ])

        labelView.numberOfLines = 1
        labelView.adjustsFontSizeToFitWidth = true
        labelView.minimumScaleFactor = 0.82
        labelView.isUserInteractionEnabled = false

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(iconContainer)
        stack.addArrangedSubview(labelView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Triple Combo")) { [weak self] _ in
                guard let self else { return false }
                PlayerHapticsManager.shared.playTripleComboSuccess()
                self.onTripleCombo?()
                return true
            },
        ]

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: TripleComboPillControl, _) in
            self.applyAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let path = UIBezierPath(
            arcCenter: CGPoint(x: 11, y: 11),
            radius: 10,
            startAngle: -.pi / 2,
            endAngle: .pi * 1.5,
            clockwise: true
        ).cgPath
        trackLayer.path = path
        progressLayer.path = path
    }

    override var isHighlighted: Bool {
        didSet {
            guard !isCharging else {
                transform = .identity
                alpha = 1.0
                return
            }
            if UIAccessibility.isReduceMotionEnabled {
                alpha = isHighlighted ? 0.72 : 1.0
                return
            }
            UIView.animate(
                withDuration: isHighlighted ? 0.08 : 0.22,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
                self.alpha = self.isHighlighted ? 0.78 : 1.0
            }
        }
    }

    func configure(label: String, count: Int, isActive: Bool, compact: Bool, bounce: Bool = false) {
        self.isActiveState = isActive
        self.isCompact = compact
        labelView.text = label
        accessibilityValue = "\(count)"
        accessibilityTraits = isActive ? [.button, .selected] : [.button]
        applyAppearance()
        if bounce && !UIAccessibility.isReduceMotionEnabled {
            iconView.playPopBounce()
        }
    }

    func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        rewindHideTask?.cancel()
        rewindHideTask = nil
        let wasCharging = isCharging
        isCharging = false
        didFireTripleCombo = false
        cancelledByMovement = false
        progressLayer.removeAnimation(forKey: Self.strokeAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayer.strokeEnd = 0
        progressLayer.isHidden = true
        trackLayer.isHidden = true
        CATransaction.commit()
        iconView.layer.removeAllAnimations()
        iconView.transform = .identity
        if wasCharging {
            onHoldProgressChanged?(0)
            PlayerHapticsManager.shared.cancelTripleComboHold()
        }
        applyAppearance()
    }

    // MARK: - Touch Tracking (Zero Swallowed Taps + 120fps Hold Ring)

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        touchStartPoint = touch.location(in: self)
        didFireTripleCombo = false
        cancelledByMovement = false
        rewindHideTask?.cancel()
        rewindHideTask = nil
        startHoldSequence()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        let dx = point.x - touchStartPoint.x
        let dy = point.y - touchStartPoint.y
        if hypot(dx, dy) > 24 {
            cancelledByMovement = true
            rewindHoldIfNeeded(notifyHapticsCancel: true)
            isHighlighted = false
            return false
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let wasCharging = isCharging
        let fired = didFireTripleCombo
        let movedAway = cancelledByMovement

        holdTask?.cancel()
        holdTask = nil

        if wasCharging {
            rewindHoldIfNeeded(notifyHapticsCancel: !fired)
        } else if !fired && !movedAway, let touch, bounds.insetBy(dx: -16, dy: -16).contains(touch.location(in: self)) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTap?()
        }
        super.endTracking(touch, with: event)
    }

    override func cancelTracking(with event: UIEvent?) {
        holdTask?.cancel()
        holdTask = nil
        rewindHoldIfNeeded(notifyHapticsCancel: !didFireTripleCombo)
        super.cancelTracking(with: event)
    }

    private func startHoldSequence() {
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            let thresholdNs = UInt64(Self.holdThresholdSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: thresholdNs)
            guard !Task.isCancelled, let self else { return }

            self.beginChargingRing()

            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            let hapticSteps = 12
            let stepDuration = Self.chargeDurationSeconds / Double(hapticSteps)
            let stepNs = UInt64(stepDuration * 1_000_000_000)
            for step in 1...hapticSteps {
                guard !Task.isCancelled else { return }
                let progress = CGFloat(step) / CGFloat(hapticSteps)
                self.onHoldProgressChanged?(progress)
                PlayerHapticsManager.shared.updateTripleComboHold(progress: progress)
                if step < hapticSteps {
                    try? await Task.sleep(nanoseconds: stepNs)
                }
            }
            guard !Task.isCancelled else { return }
            self.didFireTripleCombo = true
            self.isCharging = false
            self.progressLayer.removeAnimation(forKey: Self.strokeAnimationKey)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.progressLayer.strokeEnd = 0
            self.progressLayer.isHidden = true
            self.trackLayer.isHidden = true
            CATransaction.commit()
            self.iconView.transform = .identity
            self.onHoldProgressChanged?(0)
            self.applyAppearance()
            PlayerHapticsManager.shared.playTripleComboSuccess()
            if !reduceMotion {
                self.iconView.playPopBounce()
            }
            self.onTripleCombo?()
        }
    }

    private func beginChargingRing() {
        isCharging = true
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        // Release pressed shrink smoothly before charging pulse
        transform = .identity
        alpha = 1.0
        applyAppearance()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.isHidden = false
        progressLayer.isHidden = false
        progressLayer.removeAnimation(forKey: Self.strokeAnimationKey)
        progressLayer.strokeEnd = 1.0
        CATransaction.commit()

        if !reduceMotion {
            let strokeAnim = CABasicAnimation(keyPath: "strokeEnd")
            strokeAnim.fromValue = 0.0
            strokeAnim.toValue = 1.0
            strokeAnim.duration = Self.chargeDurationSeconds
            strokeAnim.timingFunction = CAMediaTimingFunction(name: .linear)
            progressLayer.add(strokeAnim, forKey: Self.strokeAnimationKey)

            UIView.animate(
                withDuration: Self.chargeDurationSeconds,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.2,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.iconView.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
            }
        }
    }

    private func rewindHoldIfNeeded(notifyHapticsCancel: Bool) {
        holdTask?.cancel()
        holdTask = nil
        guard isCharging else { return }
        isCharging = false
        onHoldProgressChanged?(0)
        if notifyHapticsCancel {
            PlayerHapticsManager.shared.cancelTripleComboHold()
        }
        applyAppearance()

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let currentStroke = progressLayer.presentation()?.strokeEnd ?? progressLayer.strokeEnd
        progressLayer.removeAnimation(forKey: Self.strokeAnimationKey)

        if reduceMotion || currentStroke <= 0.01 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progressLayer.strokeEnd = 0
            progressLayer.isHidden = true
            trackLayer.isHidden = true
            CATransaction.commit()
            iconView.transform = .identity
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayer.strokeEnd = 0
        CATransaction.commit()

        let rewind = CABasicAnimation(keyPath: "strokeEnd")
        rewind.fromValue = currentStroke
        rewind.toValue = 0.0
        rewind.duration = Self.rewindDurationSeconds
        rewind.timingFunction = CAMediaTimingFunction(name: .easeOut)
        progressLayer.add(rewind, forKey: Self.strokeAnimationKey)

        UIView.animate(
            withDuration: Self.rewindDurationSeconds,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]
        ) {
            self.iconView.transform = .identity
        }

        rewindHideTask?.cancel()
        rewindHideTask = Task { @MainActor [weak self] in
            let delayNs = UInt64(Self.rewindDurationSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self, !self.isCharging else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.progressLayer.isHidden = true
            self.trackLayer.isHidden = true
            CATransaction.commit()
        }
    }

    private func applyAppearance() {
        let active = isActiveState || isCharging
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = UIColor.biliAccent
        let fg: UIColor = active ? accent : .label

        let neutralBg: UIColor = isDark
            ? (UIAccessibility.isReduceTransparencyEnabled
                ? UIColor(white: 0.11, alpha: 1)
                : UIColor.white.withAlphaComponent(0.08))
            : .secondarySystemBackground
        backgroundColor = active
            ? accent.withAlphaComponent(isDark ? 0.22 : 0.13)
            : neutralBg
        layer.borderColor = active
            ? accent.withAlphaComponent(isDark ? 0.45 : 0.25).cgColor
            : (isDark ? UIColor.white.withAlphaComponent(0.11) : UIColor.black.withAlphaComponent(0.08)).cgColor

        let iconStyle: UIFont.TextStyle = isCompact ? .subheadline : .body
        iconView.image = UIImage(
            systemName: active ? "hand.thumbsup.fill" : "hand.thumbsup",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: iconStyle)
        )
        iconView.tintColor = fg

        trackLayer.strokeColor = accent.withAlphaComponent(0.22).cgColor
        progressLayer.strokeColor = accent.cgColor

        let textStyle: UIFont.TextStyle = isCompact ? .footnote : .subheadline
        labelView.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traitCollection).pointSize,
            weight: .medium
        )
        labelView.textColor = fg
    }
}

// MARK: - 3. Joint Creators Horizontal Strip Cell

@MainActor
final class UIKitVideoJointCreatorsCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoJointCreatorsCell"

    private let headerStack = UIStackView()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let scrollView = UIScrollView()
    private let chipsStack = UIStackView()

    private var headerLeading: NSLayoutConstraint!
    private var headerTrailing: NSLayoutConstraint!
    private var chipsLeading: NSLayoutConstraint!
    private var chipsTrailing: NSLayoutConstraint!

    private var staff: [VideoInfo.StaffMember] = []
    private var onOpenUser: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        titleLabel.text = String(localized: "Joint Creators")
        titleLabel.textColor = .label
        countLabel.textColor = .secondaryLabel
        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        headerStack.axis = .horizontal
        headerStack.alignment = .firstBaseline
        headerStack.spacing = 6
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(countLabel)
        headerStack.addArrangedSubview(spacer)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(headerStack)

        scrollView.scrollsToTop = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(scrollView)

        chipsStack.axis = .horizontal
        chipsStack.alignment = .center
        chipsStack.spacing = 8
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(chipsStack)

        headerLeading = headerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        headerTrailing = headerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        chipsLeading = chipsStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16)
        chipsTrailing = chipsStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            headerLeading,
            headerTrailing,

            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            chipsStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            chipsLeading,
            chipsTrailing,
            chipsStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        onOpenUser = nil
    }

    func configure(
        staff: [VideoInfo.StaffMember],
        horizontalInset: CGFloat,
        onOpenUser: @escaping (Int) -> Void
    ) {
        self.onOpenUser = onOpenUser
        headerLeading.constant = horizontalInset
        headerTrailing.constant = -horizontalInset
        chipsLeading.constant = horizontalInset
        chipsTrailing.constant = -horizontalInset

        let traits = traitCollection
        titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traits)
        countLabel.font = UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: traits)
        countLabel.text = "\(staff.count)"

        let newIDs = staff.map(\.mid)
        if self.staff.map(\.mid) == newIDs, !chipsStack.arrangedSubviews.isEmpty {
            return
        }
        self.staff = staff
        scrollView.setContentOffset(.zero, animated: false)

        chipsStack.arrangedSubviews.forEach { chipsStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        let scale = traits.displayScale > 0 ? traits.displayScale : 2
        let nameFont = UIKitFeedFont.font(for: .controlLabel, weight: .medium, traitCollection: traits)
        let roleFont = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).pointSize,
            weight: .semibold
        )

        for member in staff {
            let chip = JointCreatorChipButton()
            chip.isAccessibilityElement = true
            chip.accessibilityTraits = .button
            chip.accessibilityLabel = member.title.isEmpty ? member.name : "\(member.name), \(member.title)"
            chip.addAction(UIAction { [weak self] _ in
                self?.onOpenUser?(member.mid)
            }, for: .touchUpInside)

            let avatar = UIImageView()
            avatar.contentMode = .scaleAspectFill
            avatar.backgroundColor = .secondarySystemFill
            avatar.layer.cornerRadius = 15
            avatar.clipsToBounds = true
            avatar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                avatar.widthAnchor.constraint(equalToConstant: 30),
                avatar.heightAnchor.constraint(equalToConstant: 30),
            ])
            if !member.face.isEmpty {
                let resized = member.face.httpsURL.biliResized(toPixel: CGSize(width: 30 * scale, height: 30 * scale))
                if let url = URL(string: resized) {
                    avatar.kf.setImage(
                        with: url,
                        options: [
                            .processor(DownsamplingImageProcessor(size: CGSize(width: 30, height: 30))),
                            .scaleFactor(scale),
                            .backgroundDecode,
                        ]
                    )
                }
            }

            let nameLbl = UILabel()
            nameLbl.font = nameFont
            nameLbl.textColor = .label
            nameLbl.text = member.name
            nameLbl.numberOfLines = 1

            let textStack = UIStackView(arrangedSubviews: [nameLbl])
            textStack.axis = .vertical
            textStack.spacing = 2
            if !member.title.isEmpty {
                let roleLbl = UILabel()
                roleLbl.font = roleFont
                roleLbl.textColor = member.title == "UP主" ? .biliAccent : .secondaryLabel
                roleLbl.text = member.title
                roleLbl.numberOfLines = 1
                textStack.addArrangedSubview(roleLbl)
            }

            let inner = UIStackView(arrangedSubviews: [avatar, textStack])
            inner.axis = .horizontal
            inner.alignment = .center
            inner.spacing = 8
            inner.isUserInteractionEnabled = false
            inner.translatesAutoresizingMaskIntoConstraints = false
            chip.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: chip.topAnchor, constant: 6),
                inner.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -6),
                inner.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 10),
                inner.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -10),
            ])
            chipsStack.addArrangedSubview(chip)
        }
    }
}

@MainActor
private final class JointCreatorChipButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = AppRadius.control
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override var isHighlighted: Bool {
        didSet {
            animatePress(pressed: isHighlighted)
        }
    }
}

// MARK: - 4. Expanded Description + Music & Normal Tags Cell

@MainActor
final class UIKitVideoDescriptionCell: UICollectionViewCell, UITextViewDelegate, UIContextMenuInteractionDelegate {
    static let reuseIdentifier = "UIKitVideoDescriptionCell"

    private let rootStack = UIStackView()
    private let descTextView = UITextView()
    private let musicStack = UIStackView()
    private let tagFlowView = UIKitTagFlowView()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var currentHorizontalInset: CGFloat = 16

    private var rawDesc = ""
    private var onToggleCollapse: (() -> Void)?
    private var onOpenURL: ((URL) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = true
        contentView.clipsToBounds = true

        descTextView.backgroundColor = .clear
        descTextView.isEditable = false
        descTextView.isScrollEnabled = false
        descTextView.isSelectable = true
        descTextView.textContainerInset = .zero
        descTextView.textContainer.lineFragmentPadding = 0
        descTextView.delegate = self
        descTextView.addInteraction(UIContextMenuInteraction(delegate: self))
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDescTap(_:)))
        tap.cancelsTouchesInView = false
        descTextView.addGestureRecognizer(tap)

        musicStack.axis = .vertical
        musicStack.spacing = 6

        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 10
        rootStack.addArrangedSubview(descTextView)
        rootStack.addArrangedSubview(musicStack)
        rootStack.addArrangedSubview(tagFlowView)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        leadingConstraint = rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            leadingConstraint,
            trailingConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        onToggleCollapse = nil
        onOpenURL = nil
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let availableWidth = max(1, layoutAttributes.size.width - currentHorizontalInset * 2)
        if !tagFlowView.isHidden {
            tagFlowView.applyLayout(forWidth: availableWidth)
        }
        return super.preferredLayoutAttributesFitting(layoutAttributes)
    }

    static func measureHeight(
        desc: String,
        musicTagsCount: Int,
        normalTagNames: [String],
        containerWidth: CGFloat,
        horizontalInset: CGFloat,
        traitCollection: UITraitCollection
    ) -> CGFloat {
        let availableWidth = max(1, containerWidth - horizontalInset * 2)
        var visibleBlocks = 0
        var totalHeight: CGFloat = 0

        let hasDesc = !desc.isEmpty && desc != "-"
        if hasDesc {
            let font = UIKitFeedFont.font(for: .screenSummary, traitCollection: traitCollection)
            let rect = (desc as NSString).boundingRect(
                with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            )
            totalHeight += ceil(rect.height) + 2
            visibleBlocks += 1
        }

        if musicTagsCount > 0 {
            let captionFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
            let rowHeight = ceil(captionFont.lineHeight) + 14
            totalHeight += CGFloat(musicTagsCount) * rowHeight + CGFloat(max(0, musicTagsCount - 1)) * 6
            visibleBlocks += 1
        }

        if !normalTagNames.isEmpty {
            totalHeight += UIKitTagFlowView.measureLayout(
                tags: normalTagNames,
                maxWidth: availableWidth,
                traitCollection: traitCollection
            ).totalHeight
            visibleBlocks += 1
        }

        if visibleBlocks > 1 {
            totalHeight += CGFloat(visibleBlocks - 1) * 10
        }
        return max(32, ceil(totalHeight))
    }

    func configure(
        desc: String,
        descLinks: [String: URL],
        musicTags: [(tag: VideoTag, destination: MusicDestination?)],
        normalTags: [VideoTag],
        horizontalInset: CGFloat,
        onToggleCollapse: @escaping () -> Void,
        onOpenURL: @escaping (URL) -> Void,
        onSelectMusic: @escaping (MusicDestination) -> Void,
        onSelectTag: @escaping (VideoTag) -> Void
    ) {
        self.rawDesc = desc
        self.onToggleCollapse = onToggleCollapse
        self.onOpenURL = onOpenURL
        self.currentHorizontalInset = horizontalInset

        leadingConstraint.constant = horizontalInset
        trailingConstraint.constant = -horizontalInset

        let hasDesc = !desc.isEmpty && desc != "-"
        descTextView.isHidden = !hasDesc
        if hasDesc {
            let font = UIKitFeedFont.font(for: .screenSummary, traitCollection: traitCollection)
            descTextView.attributedText = Self.buildAttributedDescription(
                desc,
                links: descLinks,
                font: font
            )
            descTextView.linkTextAttributes = [.foregroundColor: UIColor.biliAccent]
        }

        musicStack.arrangedSubviews.forEach { musicStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        musicStack.isHidden = musicTags.isEmpty
        let captionFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        for entry in musicTags {
            let rowButton = MusicTagRowButton(
                title: entry.tag.tagName,
                font: captionFont,
                showsChevron: entry.destination != nil
            )
            rowButton.isEnabled = entry.destination != nil
            if let dest = entry.destination {
                rowButton.addAction(UIAction { _ in onSelectMusic(dest) }, for: .touchUpInside)
            }
            musicStack.addArrangedSubview(rowButton)
        }

        tagFlowView.isHidden = normalTags.isEmpty
        let knownWidth = max(0, bounds.width - horizontalInset * 2)
        tagFlowView.configure(tags: normalTags, availableWidth: knownWidth, onSelectTag: onSelectTag)
    }

    private static func buildAttributedDescription(
        _ desc: String,
        links: [String: URL],
        font: UIFont
    ) -> NSAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel,
        ]
        guard !links.isEmpty else {
            return NSAttributedString(string: desc, attributes: baseAttrs)
        }
        let runs = EmoteLinkRunCache.shared.runs(desc, links: links)
        let result = NSMutableAttributedString()
        for run in runs {
            var attrs = baseAttrs
            if let url = run.url {
                attrs[.link] = url
                attrs[.foregroundColor] = UIColor.biliAccent
            }
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return result
    }

    @objc private func handleDescTap(_ recognizer: UITapGestureRecognizer) {
        let location = recognizer.location(in: descTextView)
        if let position = descTextView.closestPosition(to: location) {
            let index = descTextView.offset(from: descTextView.beginningOfDocument, to: position)
            if index >= 0, index < descTextView.attributedText.length,
               descTextView.attributedText.attribute(.link, at: index, effectiveRange: nil) != nil {
                return
            }
        }
        onToggleCollapse?()
    }

    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        if case .link(let url) = textItem.content {
            return UIAction { [weak self] _ in
                self?.onOpenURL?(url)
            }
        }
        return defaultAction
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !rawDesc.isEmpty else { return nil }
        let text = rawDesc
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(
                    title: String(localized: "Copy Description"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = text
                }
            ])
        }
    }
}

@MainActor
private final class MusicTagRowButton: UIButton {
    init(title: String, font: UIFont, showsChevron: Bool) {
        super.init(frame: .zero)
        backgroundColor = UIColor.biliAccent.withAlphaComponent(0.12)
        layer.cornerRadius = AppRadius.thumbnail
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = showsChevron ? .button : .staticText

        let noteIcon = UIImageView(
            image: UIImage(
                systemName: "music.note",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
            )
        )
        noteIcon.tintColor = .biliAccent
        noteIcon.contentMode = .scaleAspectFit
        noteIcon.setContentHuggingPriority(.required, for: .horizontal)
        noteIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLbl = UILabel()
        titleLbl.font = font
        titleLbl.textColor = .biliAccent
        titleLbl.text = title
        titleLbl.numberOfLines = 1
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [noteIcon, titleLbl, spacer])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false

        if showsChevron {
            let chevron = UIImageView(
                image: UIImage(
                    systemName: "chevron.right",
                    withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
                )
            )
            chevron.tintColor = .tertiaryLabel
            chevron.contentMode = .scaleAspectFit
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(chevron)
        }

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override var isHighlighted: Bool {
        didSet {
            animatePress(pressed: isHighlighted)
        }
    }
}

@MainActor
private final class UIKitTagFlowView: UIView {
    private static let horizontalPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 7
    private static let interItemSpacing: CGFloat = 8
    private static let minPillHeight: CGFloat = 32

    private var buttons: [UIButton] = []
    private var currentTagIDs: [String] = []
    private var currentTagNames: [String] = []
    private var onSelectTag: ((VideoTag) -> Void)?
    private var lastMeasuredWidth: CGFloat = 0
    private var hasValidLayout = false
    private var computedHeight: CGFloat = 0
    private var heightConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        heightConstraint = heightAnchor.constraint(equalToConstant: 0)
        heightConstraint.priority = UILayoutPriority(999)
        heightConstraint.isActive = true

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: UIKitTagFlowView, _) in
            self.hasValidLayout = false
            if self.bounds.width > 1 {
                self.applyLayout(forWidth: self.bounds.width)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: computedHeight)
    }

    static func measureLayout(
        tags: [String],
        maxWidth: CGFloat,
        traitCollection: UITraitCollection
    ) -> (frames: [CGRect], totalHeight: CGFloat) {
        guard !tags.isEmpty, maxWidth > 1 else {
            return ([], 0)
        }
        let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let spacing = interItemSpacing
        var frames: [CGRect] = []
        frames.reserveCapacity(tags.count)

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for name in tags {
            let textSize = (name as NSString).size(withAttributes: attrs)
            let w = min(maxWidth, ceil(textSize.width) + horizontalPadding * 2)
            let h = max(minPillHeight, ceil(textSize.height) + verticalPadding * 2)
            if x > 0, x + w > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: w, height: h))
            x += w + spacing
            rowHeight = max(rowHeight, h)
        }

        return (frames, y + rowHeight)
    }

    func configure(
        tags: [VideoTag],
        availableWidth: CGFloat,
        onSelectTag: @escaping (VideoTag) -> Void
    ) {
        self.onSelectTag = onSelectTag
        let ids = tags.map(\.id)
        let names = tags.map(\.tagName)
        let unchanged = ids == currentTagIDs && names == currentTagNames && buttons.count == tags.count
        if !unchanged {
            currentTagIDs = ids
            currentTagNames = names

            buttons.forEach { $0.removeFromSuperview() }
            buttons.removeAll(keepingCapacity: true)

            let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
            for tag in tags {
                let button = UIButton(type: .system)
                var cfg = UIButton.Configuration.plain()
                cfg.cornerStyle = .capsule
                cfg.contentInsets = NSDirectionalEdgeInsets(
                    top: Self.verticalPadding,
                    leading: Self.horizontalPadding,
                    bottom: Self.verticalPadding,
                    trailing: Self.horizontalPadding
                )
                cfg.baseForegroundColor = .secondaryLabel
                cfg.background.backgroundColor = .tertiarySystemFill
                cfg.titleLineBreakMode = .byTruncatingTail
                cfg.attributedTitle = AttributedString(
                    tag.tagName,
                    attributes: AttributeContainer([.font: font])
                )
                button.configuration = cfg
                button.accessibilityLabel = tag.tagName
                button.addAction(UIAction { [weak self] _ in self?.onSelectTag?(tag) }, for: .touchUpInside)
                addSubview(button)
                buttons.append(button)
            }
            lastMeasuredWidth = 0
            hasValidLayout = false
        }

        if tags.isEmpty {
            computedHeight = 0
            lastMeasuredWidth = 0
            hasValidLayout = true
            heightConstraint.constant = 0
            invalidateIntrinsicContentSize()
            return
        }

        let targetWidth = availableWidth > 1 ? availableWidth : bounds.width
        if targetWidth > 1 {
            applyLayout(forWidth: targetWidth)
        } else {
            setNeedsLayout()
        }
    }

    func applyLayout(forWidth width: CGFloat) {
        guard width > 1 else { return }
        guard abs(width - lastMeasuredWidth) > 0.5 || !hasValidLayout else { return }
        let layout = Self.measureLayout(
            tags: currentTagNames,
            maxWidth: width,
            traitCollection: traitCollection
        )
        for (button, frame) in zip(buttons, layout.frames) {
            button.frame = frame
        }
        let changed = abs(layout.totalHeight - computedHeight) > 0.5 || abs(width - lastMeasuredWidth) > 0.5
        lastMeasuredWidth = width
        computedHeight = layout.totalHeight
        hasValidLayout = true
        if abs(heightConstraint.constant - layout.totalHeight) > 0.5 {
            heightConstraint.constant = layout.totalHeight
        }
        if changed {
            invalidateIntrinsicContentSize()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        applyLayout(forWidth: bounds.width)
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
        let width = targetSize.width > 1 ? targetSize.width : (bounds.width > 1 ? bounds.width : 320)
        applyLayout(forWidth: width)
        return CGSize(width: width, height: computedHeight)
    }
}

// MARK: - 5. Docked Episode Bar Cell (Parts / UGC Collection)

@MainActor
private final class CapsuleBadgeView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

@MainActor
final class UIKitVideoDockedEpisodeBarCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoDockedEpisodeBarCell"

    struct Model: Equatable {
        let iconName: String
        let sectionTitle: String
        let progressBadge: String
        let durationText: String?
        let currentItemTitle: String
        let horizontalInset: CGFloat
    }

    private let cardButton = UIButton(type: .custom)
    private let iconBg = UIView()
    private let iconView = UIImageView()
    private let sectionLabel = UILabel()
    private let badgeContainer = CapsuleBadgeView()
    private let badgeLabel = UILabel()
    private let durationLabel = UILabel()
    private let currentTitleLabel = UILabel()
    private let allLabel = UILabel()
    private let chevronView = UIImageView()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardButton.backgroundColor = .clear
        cardButton.layer.cornerRadius = AppRadius.card
        cardButton.layer.cornerCurve = .continuous
        cardButton.layer.borderWidth = AppStroke.hairlineWidth
        cardButton.isAccessibilityElement = true
        cardButton.accessibilityTraits = .button
        cardButton.translatesAutoresizingMaskIntoConstraints = false
        cardButton.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        cardButton.addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
        cardButton.addTarget(
            self,
            action: #selector(handlePressUp),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )
        contentView.addSubview(cardButton)

        iconBg.layer.cornerRadius = 17
        iconBg.isUserInteractionEnabled = false
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 34),
            iconBg.heightAnchor.constraint(equalToConstant: 34),
            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
        ])

        sectionLabel.font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
            weight: .semibold
        )
        sectionLabel.textColor = .secondaryLabel
        sectionLabel.numberOfLines = 1

        badgeLabel.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
            weight: .semibold
        )
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 1.5),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -1.5),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -6),
        ])

        durationLabel.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
            weight: .regular
        )
        durationLabel.textColor = .tertiaryLabel
        durationLabel.numberOfLines = 1

        let metaSpacer = UIView()
        metaSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        let topMeta = UIStackView(arrangedSubviews: [sectionLabel, badgeContainer, durationLabel, metaSpacer])
        topMeta.axis = .horizontal
        topMeta.alignment = .center
        topMeta.spacing = 6

        currentTitleLabel.font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
            weight: .medium
        )
        currentTitleLabel.textColor = .label
        currentTitleLabel.numberOfLines = 1
        currentTitleLabel.lineBreakMode = .byTruncatingTail

        let centerStack = UIStackView(arrangedSubviews: [topMeta, currentTitleLabel])
        centerStack.axis = .vertical
        centerStack.alignment = .fill
        centerStack.spacing = 3
        centerStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        allLabel.text = String(localized: "All")
        allLabel.font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize,
            weight: .medium
        )
        allLabel.textColor = .secondaryLabel
        allLabel.setContentHuggingPriority(.required, for: .horizontal)

        chevronView.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
        )
        chevronView.tintColor = .secondaryLabel
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        let trailingStack = UIStackView(arrangedSubviews: [allLabel, chevronView])
        trailingStack.axis = .horizontal
        trailingStack.alignment = .center
        trailingStack.spacing = 3
        trailingStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [iconBg, centerStack, trailingStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        cardButton.addSubview(row)

        leadingConstraint = cardButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = cardButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            cardButton.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            leadingConstraint,
            trailingConstraint,

            row.topAnchor.constraint(equalTo: cardButton.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: cardButton.bottomAnchor, constant: -11),
            row.leadingAnchor.constraint(equalTo: cardButton.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: cardButton.trailingAnchor, constant: -14),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: UIKitVideoDockedEpisodeBarCell, _) in
            self.applyBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        onTap = nil
        cardButton.layer.removeAllAnimations()
        cardButton.transform = .identity
        cardButton.alpha = 1.0
    }

    private func applyBorderColor() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        cardButton.backgroundColor = isDark
            ? (UIAccessibility.isReduceTransparencyEnabled
                ? UIColor(white: 0.11, alpha: 1)
                : UIColor.white.withAlphaComponent(0.075))
            : .secondarySystemBackground
        cardButton.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.06)).cgColor
    }

    func configure(model: Model, onTap: @escaping () -> Void) {
        self.onTap = onTap
        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset

        let accent = UIColor.biliAccent
        applyBorderColor()

        iconBg.backgroundColor = accent.withAlphaComponent(0.14)
        iconView.image = UIImage(
            systemName: model.iconName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        iconView.tintColor = accent

        sectionLabel.text = model.sectionTitle
        badgeLabel.text = model.progressBadge
        badgeLabel.textColor = accent
        badgeContainer.backgroundColor = accent.withAlphaComponent(0.12)

        durationLabel.text = model.durationText
        durationLabel.isHidden = (model.durationText ?? "").isEmpty
        currentTitleLabel.text = model.currentItemTitle

        cardButton.accessibilityLabel = "\(model.sectionTitle), \(model.progressBadge), \(model.currentItemTitle)"
        cardButton.accessibilityHint = String(localized: "All")
    }

    @objc private func handleTap() {
        onTap?()
    }

    @objc private func handlePressDown() {
        cardButton.animatePress(pressed: true)
    }

    @objc private func handlePressUp() {
        cardButton.animatePress(pressed: false)
    }
}

// MARK: - 6. Hot Comments Preview Card Cell

@MainActor
final class UIKitVideoHotCommentsCardCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoHotCommentsCardCell"

    struct CommentPreview: Equatable {
        let id: Int
        let authorName: String
        let avatarURL: String
        let messageText: String
        let emotes: [String: String]
    }

    struct Model: Equatable {
        let total: Int
        let isLoading: Bool
        let previews: [CommentPreview]
        let horizontalInset: CGFloat
    }

    private let cardControl = UIButton(type: .custom)
    private let rootStack = UIStackView()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let chevronView = UIImageView()
    private let bodyStack = UIStackView()

    private struct BodySignature: Equatable {
        let isLoading: Bool
        let hasTotalWhenEmpty: Bool
        let previews: [CommentPreview]
    }

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var onOpenComments: (() -> Void)?
    private var emoteLoadTask: Task<Void, Never>?
    private var lastBodySignature: BodySignature?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardControl.backgroundColor = .clear
        cardControl.layer.cornerRadius = AppRadius.panel
        cardControl.layer.cornerCurve = .continuous
        cardControl.layer.borderWidth = AppStroke.hairlineWidth
        cardControl.isAccessibilityElement = true
        cardControl.accessibilityTraits = .button
        cardControl.accessibilityLabel = String(localized: "Top Comments")
        cardControl.translatesAutoresizingMaskIntoConstraints = false
        cardControl.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        cardControl.addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
        cardControl.addTarget(
            self,
            action: #selector(handlePressUp),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )
        contentView.addSubview(cardControl)

        titleLabel.text = String(localized: "Top Comments")
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label

        countLabel.textColor = .secondaryLabel
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        chevronView.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
        )
        chevronView.tintColor = .secondaryLabel
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, headerSpacer, countLabel, chevronView])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 4

        bodyStack.axis = .vertical
        bodyStack.alignment = .fill
        bodyStack.spacing = 8

        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 10
        rootStack.isUserInteractionEnabled = false
        rootStack.addArrangedSubview(headerRow)
        rootStack.addArrangedSubview(bodyStack)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        cardControl.addSubview(rootStack)

        leadingConstraint = cardControl.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = cardControl.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            cardControl.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            leadingConstraint,
            trailingConstraint,

            rootStack.topAnchor.constraint(equalTo: cardControl.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: cardControl.bottomAnchor, constant: -12),
            rootStack.leadingAnchor.constraint(equalTo: cardControl.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: cardControl.trailingAnchor, constant: -14),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: UIKitVideoHotCommentsCardCell, _) in
            self.applyBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        emoteLoadTask?.cancel()
        emoteLoadTask = nil
        onOpenComments = nil
        lastBodySignature = nil
        cardControl.layer.removeAllAnimations()
        cardControl.transform = .identity
        cardControl.alpha = 1.0
    }

    private func applyBorderColor() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        cardControl.backgroundColor = isDark
            ? (UIAccessibility.isReduceTransparencyEnabled
                ? UIColor(white: 0.11, alpha: 1)
                : UIColor.white.withAlphaComponent(0.075))
            : .secondarySystemBackground
        cardControl.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.06)).cgColor
    }

    func configure(model: Model, onOpenComments: @escaping () -> Void) {
        self.onOpenComments = onOpenComments
        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset

        let traits = traitCollection
        applyBorderColor()

        let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
        let metaSemibold = UIKitFeedFont.font(for: .cardMeta, weight: .semibold, traitCollection: traits)
        let formattedTotal = FormatUtils.viewCount(model.total)
        countLabel.font = metaFont
        countLabel.text = formattedTotal
        cardControl.accessibilityLabel = String(localized: "Top Comments")
        cardControl.accessibilityValue = formattedTotal

        let signature = BodySignature(
            isLoading: model.isLoading,
            hasTotalWhenEmpty: model.previews.isEmpty && model.total > 0,
            previews: Array(model.previews.prefix(2))
        )
        if lastBodySignature == signature, !bodyStack.arrangedSubviews.isEmpty {
            return
        }
        lastBodySignature = signature

        emoteLoadTask?.cancel()
        emoteLoadTask = nil

        bodyStack.arrangedSubviews.forEach { bodyStack.removeArrangedSubview($0); $0.removeFromSuperview() }

        if model.previews.isEmpty {
            if model.isLoading, model.total > 0 {
                let skeletonCount = min(2, max(1, model.total))
                for idx in 0..<skeletonCount {
                    if idx > 0 { bodyStack.addArrangedSubview(makeDivider()) }
                    bodyStack.addArrangedSubview(makeSkeletonRow(first: idx == 0))
                }
            } else {
                let row = UIStackView()
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 8
                if model.isLoading {
                    let spinner = UIActivityIndicatorView(style: .medium)
                    spinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
                    spinner.startAnimating()
                    row.addArrangedSubview(spinner)
                }
                let lbl = UILabel()
                lbl.font = metaFont
                lbl.textColor = .secondaryLabel
                lbl.text = model.isLoading
                    ? String(localized: "Loading comments…")
                    : String(localized: "No Comments Yet")
                row.addArrangedSubview(lbl)
                bodyStack.addArrangedSubview(row)
            }
            return
        }

        let scale = traits.displayScale > 0 ? traits.displayScale : 2
        let emoteHeight = metaFont.emoteBoxHeight
        let emoteBaseline = metaFont.emoteBaselineOffset
        var pendingEmotes: [(label: UILabel, text: String, attachments: [String: NSTextAttachment], missing: [String: String])] = []

        for (idx, preview) in model.previews.prefix(2).enumerated() {
            if idx > 0 { bodyStack.addArrangedSubview(makeDivider()) }
            let avatar = UIImageView()
            avatar.contentMode = .scaleAspectFill
            avatar.backgroundColor = .tertiarySystemFill
            avatar.layer.cornerRadius = 14
            avatar.clipsToBounds = true
            avatar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                avatar.widthAnchor.constraint(equalToConstant: 28),
                avatar.heightAnchor.constraint(equalToConstant: 28),
            ])
            if !preview.avatarURL.isEmpty {
                let resized = preview.avatarURL.httpsURL.biliResized(toPixel: CGSize(width: 28 * scale, height: 28 * scale))
                if let url = URL(string: resized) {
                    avatar.kf.setImage(
                        with: url,
                        options: [
                            .processor(DownsamplingImageProcessor(size: CGSize(width: 28, height: 28))),
                            .scaleFactor(scale),
                            .backgroundDecode,
                        ]
                    )
                }
            }

            let authorLbl = UILabel()
            authorLbl.font = metaSemibold
            authorLbl.textColor = UIColor.label.withAlphaComponent(0.90)
            authorLbl.text = preview.authorName
            authorLbl.numberOfLines = 1

            let msgLbl = UILabel()
            msgLbl.font = metaFont
            msgLbl.textColor = .secondaryLabel
            msgLbl.numberOfLines = 1
            msgLbl.lineBreakMode = .byTruncatingTail

            let flattened = preview.messageText.replacingOccurrences(of: "\n", with: " ")
            if !preview.emotes.isEmpty {
                var attachments: [String: NSTextAttachment] = [:]
                var missing: [String: String] = [:]
                for (token, url) in preview.emotes where flattened.contains(token) {
                    let attachment = NSTextAttachment()
                    attachment.bounds = CGRect(x: 0, y: emoteBaseline, width: emoteHeight, height: emoteHeight)
                    if let cached = EmoteImageLoader.shared.residentImage(for: url, height: emoteHeight, source: .original) {
                        attachment.image = cached.fittedInCommentEmoteBox(side: emoteHeight)
                    } else {
                        attachment.image = UIImage(systemName: "face.smiling")?
                            .withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
                        missing[token] = url
                    }
                    attachments[token] = attachment
                }
                if !attachments.isEmpty {
                    msgLbl.attributedText = Self.buildEmoteAttributedPreview(
                        flattened,
                        font: metaFont,
                        attachments: attachments
                    )
                    if !missing.isEmpty {
                        pendingEmotes.append((msgLbl, flattened, attachments, missing))
                    }
                } else {
                    msgLbl.text = flattened
                }
            } else {
                msgLbl.text = flattened
            }

            let textCol = UIStackView(arrangedSubviews: [authorLbl, msgLbl])
            textCol.axis = .vertical
            textCol.spacing = 2

            let row = UIStackView(arrangedSubviews: [avatar, textCol])
            row.axis = .horizontal
            row.alignment = .top
            row.spacing = 10
            bodyStack.addArrangedSubview(row)
        }

        if !pendingEmotes.isEmpty {
            let uniqueMissing: [String: String] = pendingEmotes.reduce(into: [:]) { acc, entry in
                for (token, url) in entry.missing {
                    acc[token] = url
                }
            }
            emoteLoadTask = Task { @MainActor [weak self] in
                let loaded = await withTaskGroup(of: (String, UIImage?).self, returning: [String: UIImage].self) { group in
                    for (token, url) in uniqueMissing {
                        group.addTask {
                            let img = await EmoteImageLoader.shared.image(
                                for: url,
                                height: emoteHeight,
                                scale: scale,
                                source: .original
                            )
                            return (token, img)
                        }
                    }
                    var result: [String: UIImage] = [:]
                    for await (token, img) in group {
                        if let img { result[token] = img }
                    }
                    return result
                }
                guard !Task.isCancelled, self != nil, !loaded.isEmpty else { return }
                for entry in pendingEmotes {
                    var updated = false
                    for (token, attachment) in entry.attachments {
                        if let img = loaded[token] {
                            attachment.image = img.fittedInCommentEmoteBox(side: emoteHeight)
                            updated = true
                        }
                    }
                    if updated {
                        entry.label.attributedText = Self.buildEmoteAttributedPreview(
                            entry.text,
                            font: metaFont,
                            attachments: entry.attachments
                        )
                    }
                }
            }
        }
    }

    private static func buildEmoteAttributedPreview(
        _ text: String,
        font: UIFont,
        attachments: [String: NSTextAttachment]
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString()
        var tail = text[...]
        while let start = tail.firstIndex(of: "["), let end = tail[start...].firstIndex(of: "]") {
            if start > tail.startIndex {
                result.append(NSAttributedString(string: String(tail[..<start]), attributes: attrs))
            }
            let token = String(tail[start...end])
            if let attachment = attachments[token] {
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttributes(attrs, range: NSRange(location: 0, length: piece.length))
                result.append(piece)
            } else {
                result.append(NSAttributedString(string: token, attributes: attrs))
            }
            tail = tail[tail.index(after: end)...]
        }
        if !tail.isEmpty {
            result.append(NSAttributedString(string: String(tail), attributes: attrs))
        }
        return result
    }

    private func makeDivider() -> UIView {
        let wrap = UIView()
        let line = UIView()
        line.backgroundColor = .separator.withAlphaComponent(0.35)
        line.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: wrap.topAnchor),
            line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 38),
            line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        return wrap
    }

    private func makeSkeletonRow(first: Bool) -> UIView {
        let circle = UIView()
        circle.backgroundColor = .tertiarySystemFill
        circle.layer.cornerRadius = 14
        circle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: 28),
            circle.heightAnchor.constraint(equalToConstant: 28),
        ])

        let line1 = UIView()
        line1.backgroundColor = .tertiarySystemFill
        line1.layer.cornerRadius = 5.5
        line1.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line1.widthAnchor.constraint(equalToConstant: first ? 84 : 72),
            line1.heightAnchor.constraint(equalToConstant: 11),
        ])

        let line2 = UIView()
        line2.backgroundColor = .quaternarySystemFill
        line2.layer.cornerRadius = 5.5
        line2.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line2.widthAnchor.constraint(equalToConstant: first ? 200 : 164),
            line2.heightAnchor.constraint(equalToConstant: 11),
        ])

        let textCol = UIStackView(arrangedSubviews: [line1, line2])
        textCol.axis = .vertical
        textCol.alignment = .leading
        textCol.spacing = 6

        let row = UIStackView(arrangedSubviews: [circle, textCol])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        return row
    }

    @objc private func handleTap() {
        onOpenComments?()
    }

    @objc private func handlePressDown() {
        cardControl.animatePress(pressed: true)
    }

    @objc private func handlePressUp() {
        cardControl.animatePress(pressed: false)
    }
}

// MARK: - 7. Loading Skeleton Header Cell & Unavailable State Cell

@MainActor
final class UIKitVideoHeaderSkeletonCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoHeaderSkeletonCell"
    private static let pulseKey = "videoHeaderSkeletonPulse"

    private let rootStack = UIStackView()
    private let previewTitleLabel = UILabel()
    private let titleBar1 = UIView()
    private let titleBar2 = UIView()
    private let ownerPreviewLabel = UILabel()
    private let ownerBar = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Loading…")

        previewTitleLabel.textColor = .label
        previewTitleLabel.numberOfLines = 2

        titleBar1.backgroundColor = .secondarySystemFill
        titleBar1.layer.cornerRadius = 7
        titleBar1.translatesAutoresizingMaskIntoConstraints = false
        let titleBar1Height = titleBar1.heightAnchor.constraint(equalToConstant: 18)
        titleBar1Height.priority = UILayoutPriority(999)

        titleBar2.backgroundColor = .secondarySystemFill
        titleBar2.layer.cornerRadius = 7
        titleBar2.translatesAutoresizingMaskIntoConstraints = false
        let titleBar2Height = titleBar2.heightAnchor.constraint(equalToConstant: 18)
        titleBar2Height.priority = UILayoutPriority(999)
        let titleBar2Width = titleBar2.widthAnchor.constraint(equalToConstant: 210)
        titleBar2Width.priority = UILayoutPriority(999)

        let statsBar = UIView()
        statsBar.backgroundColor = .tertiarySystemFill
        statsBar.layer.cornerRadius = 5
        statsBar.translatesAutoresizingMaskIntoConstraints = false
        let statsBarWidth = statsBar.widthAnchor.constraint(equalToConstant: 180)
        statsBarWidth.priority = UILayoutPriority(999)

        let avatar = UIView()
        avatar.backgroundColor = .tertiarySystemFill
        avatar.layer.cornerRadius = 18
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 36),
            avatar.heightAnchor.constraint(equalToConstant: 36),
        ])

        ownerPreviewLabel.textColor = .secondaryLabel
        ownerPreviewLabel.numberOfLines = 1

        ownerBar.backgroundColor = .tertiarySystemFill
        ownerBar.layer.cornerRadius = 7
        ownerBar.translatesAutoresizingMaskIntoConstraints = false
        let ownerBarWidth = ownerBar.widthAnchor.constraint(equalToConstant: 112)
        ownerBarWidth.priority = UILayoutPriority(999)
        let ownerBarHeight = ownerBar.heightAnchor.constraint(equalToConstant: 14)
        ownerBarHeight.priority = UILayoutPriority(999)

        let followPill = UIView()
        followPill.backgroundColor = .tertiarySystemFill
        followPill.layer.cornerRadius = 14
        followPill.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            followPill.widthAnchor.constraint(equalToConstant: 70),
            followPill.heightAnchor.constraint(equalToConstant: 28),
        ])

        let ownerSpacer = UIView()
        ownerSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let ownerRow = UIStackView(arrangedSubviews: [avatar, ownerPreviewLabel, ownerBar, ownerSpacer, followPill])
        ownerRow.axis = .horizontal
        ownerRow.alignment = .center
        ownerRow.spacing = 10

        let actionsRow = UIStackView()
        actionsRow.axis = .horizontal
        actionsRow.distribution = .fillEqually
        actionsRow.spacing = 6
        for _ in 0..<5 {
            let pill = UIView()
            pill.backgroundColor = .tertiarySystemFill
            pill.layer.cornerRadius = 17
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.heightAnchor.constraint(equalToConstant: 34).isActive = true
            actionsRow.addArrangedSubview(pill)
        }

        let hotCard = UIView()
        hotCard.backgroundColor = UIColor.tertiarySystemFill.withAlphaComponent(0.65)
        hotCard.layer.cornerRadius = AppRadius.panel
        hotCard.layer.cornerCurve = .continuous
        hotCard.translatesAutoresizingMaskIntoConstraints = false
        hotCard.heightAnchor.constraint(equalToConstant: 120).isActive = true

        rootStack.axis = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.addArrangedSubview(previewTitleLabel)
        rootStack.addArrangedSubview(titleBar1)
        rootStack.addArrangedSubview(titleBar2)
        rootStack.addArrangedSubview(statsBar)
        rootStack.addArrangedSubview(ownerRow)
        rootStack.addArrangedSubview(actionsRow)
        rootStack.addArrangedSubview(hotCard)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        let previewWidth = previewTitleLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        previewWidth.priority = UILayoutPriority(999)
        let titleBar1Width = titleBar1.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        titleBar1Width.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            previewWidth,
            titleBar1Height,
            titleBar1Width,
            titleBar2Height,
            titleBar2Width,
            titleBar2.widthAnchor.constraint(lessThanOrEqualTo: rootStack.widthAnchor),
            statsBar.heightAnchor.constraint(equalToConstant: 12),
            statsBarWidth,
            statsBar.widthAnchor.constraint(lessThanOrEqualTo: rootStack.widthAnchor),
            ownerBarWidth,
            ownerBarHeight,
            ownerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            actionsRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            hotCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startPulseIfNeeded()
        } else {
            contentView.layer.removeAnimation(forKey: Self.pulseKey)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAnimation(forKey: Self.pulseKey)
    }

    private func startPulseIfNeeded() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            contentView.layer.removeAnimation(forKey: Self.pulseKey)
            contentView.alpha = 0.85
            return
        }
        guard contentView.layer.animation(forKey: Self.pulseKey) == nil else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 0.85
        anim.toValue = 0.45
        anim.duration = 0.95
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        contentView.layer.add(anim, forKey: Self.pulseKey)
    }

    func configure(previewTitle: String, previewOwnerName: String) {
        let traits = traitCollection
        let hasTitle = !previewTitle.isEmpty
        previewTitleLabel.isHidden = !hasTitle
        previewTitleLabel.font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traits)
        previewTitleLabel.text = previewTitle
        titleBar1.isHidden = hasTitle
        titleBar2.isHidden = hasTitle

        let hasOwner = !previewOwnerName.isEmpty
        ownerPreviewLabel.isHidden = !hasOwner
        ownerPreviewLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .medium, traitCollection: traits)
        ownerPreviewLabel.text = previewOwnerName
        ownerBar.isHidden = hasOwner
        if window != nil {
            startPulseIfNeeded()
        }
    }
}

@MainActor
final class UIKitVideoUnavailableCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitVideoUnavailableCell"

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .biliAccent
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 22, bottom: 8, trailing: 22)
        let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        cfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
        retryButton.configuration = cfg
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, messageLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 40),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -40),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }


    override func prepareForReuse() {
        super.prepareForReuse()
        onRetry = nil
    }

    func configure(
        symbolName: String,
        title: String,
        message: String,
        isRetryable: Bool,
        onRetry: @escaping () -> Void
    ) {
        self.onRetry = onRetry
        iconView.image = UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        )
        titleLabel.text = title
        messageLabel.text = message
        retryButton.isHidden = !isRetryable
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}

@MainActor
private extension UIView {
    func playPopBounce() {
        transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.52,
            initialSpringVelocity: 0.7,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.transform = .identity
        }
    }

    func animatePress(pressed: Bool) {
        if UIAccessibility.isReduceMotionEnabled {
            alpha = pressed ? 0.78 : 1.0
            return
        }
        UIView.animate(
            withDuration: pressed ? 0.08 : 0.22,
            delay: 0,
            usingSpringWithDamping: 0.85,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.transform = pressed ? CGAffineTransform(scaleX: 0.975, y: 0.975) : .identity
            self.alpha = pressed ? 0.82 : 1.0
        }
    }
}

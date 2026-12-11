import UIKit

@MainActor
final class UIKitGridVideoCell: UICollectionViewCell {
    struct Model {
        let title: String
        let sources: VideoCoverSources
        var duration: Int = 0
        var durationText: String?
        let ownerName: String
        let viewCount: Int
        var publishedAt: Int?
        var achievementBadge: String? = nil
        var editorialNote: String? = nil
        let columnWidth: CGFloat
        let coverPresentation: CoverPresentation
    }

    private let coverBox = UIKitCoverBoxView()
    private let achievementBadgeView = UIKitMediaBadgeView(horizontalPadding: 6, verticalPadding: 2)
    private let overlayBar = UIStackView()
    private let playIcon = UIImageView(image: UIImage(systemName: "play.fill"))
    private let viewsLabel = UILabel()
    private let overlaySpacer = UIView()
    private let durationLabel = UILabel()
    private let textStack = UIStackView()
    private let titleSlotView = UIView()
    private let titleLabel = UILabel()
    private let ownerLabel = UILabel()
    private let editorialNoteRow = UIStackView()
    private let editorialAccentBar = UIView()
    private let editorialNoteLabel = UILabel()

    private struct TraitKey: Equatable {
        let contentSizeCategory: UIContentSizeCategory
        let horizontalSizeClass: UIUserInterfaceSizeClass
    }

    private var coverHeightConstraint: NSLayoutConstraint?
    private var titleSlotMinHeightConstraint: NSLayoutConstraint?
    private var lastAppliedCoverHeight: CGFloat = 0
    private var lastAppliedTitleSlotHeight: CGFloat = 0
    private var lastAppliedTraitKey: TraitKey?
    private var lastAppliedBadgeText: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button

        setupCoverAndOverlay()
        setupTextAndLayout()
    }

    private func setupCoverAndOverlay() {
        coverBox.translatesAutoresizingMaskIntoConstraints = false
        coverBox.configureStyle(
            cornerRadius: VideoCardMetrics.cornerRadius,
            scrim: .cardBottom,
            showsBorder: true
        )
        contentView.addSubview(coverBox)

        achievementBadgeView.translatesAutoresizingMaskIntoConstraints = false
        achievementBadgeView.isHidden = true
        coverBox.addSubview(achievementBadgeView)

        overlayBar.translatesAutoresizingMaskIntoConstraints = false
        overlayBar.axis = .horizontal
        overlayBar.alignment = .center
        overlayBar.spacing = 4
        overlayBar.isUserInteractionEnabled = false
        coverBox.addSubview(overlayBar)

        let overlayColor = UIColor.white.withAlphaComponent(0.95)
        playIcon.tintColor = overlayColor
        playIcon.contentMode = .scaleAspectFit
        playIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        playIcon.setContentHuggingPriority(.required, for: .horizontal)

        viewsLabel.textColor = overlayColor
        viewsLabel.numberOfLines = 1
        viewsLabel.adjustsFontForContentSizeCategory = true
        viewsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        viewsLabel.setContentHuggingPriority(.required, for: .horizontal)

        overlaySpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        overlaySpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        durationLabel.textColor = overlayColor
        durationLabel.numberOfLines = 1
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        overlayBar.addArrangedSubview(playIcon)
        overlayBar.addArrangedSubview(viewsLabel)
        overlayBar.addArrangedSubview(overlaySpacer)
        overlayBar.addArrangedSubview(durationLabel)
    }

    private func setupTextAndLayout() {
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.alignment = .fill
        textStack.spacing = 4
        contentView.addSubview(textStack)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        titleLabel.setContentHuggingPriority(.required, for: .vertical)

        titleSlotView.addSubview(titleLabel)
        let minSlotHeight = titleSlotView.heightAnchor.constraint(equalToConstant: 36)
        minSlotHeight.priority = UILayoutPriority(999)
        titleSlotMinHeightConstraint = minSlotHeight

        ownerLabel.numberOfLines = 1
        ownerLabel.lineBreakMode = .byTruncatingTail
        ownerLabel.textColor = .secondaryLabel
        ownerLabel.adjustsFontForContentSizeCategory = true
        ownerLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        editorialNoteRow.axis = .horizontal
        editorialNoteRow.alignment = .fill
        editorialNoteRow.spacing = 5
        editorialNoteRow.isHidden = true

        editorialAccentBar.translatesAutoresizingMaskIntoConstraints = false
        editorialAccentBar.layer.cornerRadius = 1
        NSLayoutConstraint.activate([
            editorialAccentBar.widthAnchor.constraint(equalToConstant: 2),
        ])

        editorialNoteLabel.numberOfLines = 2
        editorialNoteLabel.lineBreakMode = .byTruncatingTail
        editorialNoteLabel.textColor = .secondaryLabel
        editorialNoteLabel.adjustsFontForContentSizeCategory = true
        editorialNoteLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        editorialNoteRow.addArrangedSubview(editorialAccentBar)
        editorialNoteRow.addArrangedSubview(editorialNoteLabel)

        textStack.addArrangedSubview(titleSlotView)
        textStack.addArrangedSubview(ownerLabel)
        textStack.addArrangedSubview(editorialNoteRow)
        textStack.setCustomSpacing(6, after: ownerLabel)

        let coverHeight = coverBox.heightAnchor.constraint(equalToConstant: 112)
        coverHeightConstraint = coverHeight

        NSLayoutConstraint.activate([
            coverBox.topAnchor.constraint(equalTo: contentView.topAnchor),
            coverBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            coverBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            coverHeight,
            achievementBadgeView.topAnchor.constraint(equalTo: coverBox.topAnchor, constant: 6),
            achievementBadgeView.leadingAnchor.constraint(equalTo: coverBox.leadingAnchor, constant: 6),
            achievementBadgeView.trailingAnchor.constraint(lessThanOrEqualTo: coverBox.trailingAnchor, constant: -6),
            overlayBar.leadingAnchor.constraint(equalTo: coverBox.leadingAnchor, constant: 8),
            overlayBar.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -8),
            overlayBar.bottomAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: titleSlotView.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: titleSlotView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: titleSlotView.trailingAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: titleSlotView.bottomAnchor),
            minSlotHeight,
            textStack.topAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: 7),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 1),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -1),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
    }

    func configure(_ model: Model) {
        let coverSize = model.coverPresentation.size(width: max(1, model.columnWidth))
        let targetCoverHeight = max(1, coverSize.height)
        if abs(lastAppliedCoverHeight - targetCoverHeight) > 0.5 {
            lastAppliedCoverHeight = targetCoverHeight
            coverHeightConstraint?.constant = targetCoverHeight
        }

        let traits = traitCollection
        let request = UIKitCoverPipeline.request(
            sources: model.sources,
            drawnBox: coverSize,
            presentation: model.coverPresentation,
            scale: traits.displayScale
        )
        coverBox.setCover(request: request)

        let traitKey = TraitKey(
            contentSizeCategory: traits.preferredContentSizeCategory,
            horizontalSizeClass: traits.horizontalSizeClass
        )
        let traitsChanged = lastAppliedTraitKey != traitKey
        if traitsChanged {
            lastAppliedTraitKey = traitKey
            let badgeFont = UIKitFeedFont.font(
                for: .overlayBadge,
                weight: .medium,
                monospacedDigit: true,
                traitCollection: traits
            )
            let iconFont = UIKitFeedFont.systemFont(textStyle: .caption2, traitCollection: traits)
            playIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: iconFont)
            viewsLabel.font = badgeFont
            durationLabel.font = badgeFont

            let titleFont = UIKitFeedFont.font(for: .cardTitle, weight: .semibold, traitCollection: traits)
            titleLabel.font = titleFont
            let slotHeight = ceil(titleFont.lineHeight * 2)
            if abs(lastAppliedTitleSlotHeight - slotHeight) > 0.5 {
                lastAppliedTitleSlotHeight = slotHeight
                titleSlotMinHeightConstraint?.constant = slotHeight
            }
            ownerLabel.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
            editorialNoteLabel.font = UIKitFeedFont.font(for: .libraryRowFooter, traitCollection: traits)
        }

        let trimmedBadge = model.achievementBadge?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBadge = (trimmedBadge?.isEmpty == false) ? trimmedBadge : nil
        if traitsChanged || lastAppliedBadgeText != normalizedBadge {
            lastAppliedBadgeText = normalizedBadge
            if let normalizedBadge {
                achievementBadgeView.configurePill(
                    text: normalizedBadge,
                    backgroundColor: UIColor.black.withAlphaComponent(0.68),
                    textColor: UIColor.white.withAlphaComponent(0.95),
                    traitCollection: traits
                )
                achievementBadgeView.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
                achievementBadgeView.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
            } else {
                achievementBadgeView.isHidden = true
            }
        }

        let formattedViewCount = FormatUtils.viewCount(model.viewCount)
        viewsLabel.text = formattedViewCount

        let resolvedDuration: String? = if let text = model.durationText, !text.isEmpty {
            text
        } else if model.duration > 0 {
            FormatUtils.duration(model.duration)
        } else {
            nil
        }
        let hidesDuration = resolvedDuration == nil
        if durationLabel.isHidden != hidesDuration {
            durationLabel.isHidden = hidesDuration
        }
        if let resolvedDuration {
            durationLabel.text = resolvedDuration
        }

        titleLabel.text = model.title

        let subtitle: String? = if !model.ownerName.isEmpty {
            model.ownerName
        } else if let publishedAt = model.publishedAt, publishedAt > 0 {
            FormatUtils.timeAgo(from: publishedAt)
        } else {
            nil
        }
        let hidesOwner = subtitle == nil
        if ownerLabel.isHidden != hidesOwner {
            ownerLabel.isHidden = hidesOwner
        }
        ownerLabel.text = subtitle

        let trimmedNote = model.editorialNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNote = trimmedNote.map { !$0.isEmpty } ?? false
        if editorialNoteRow.isHidden != !hasNote {
            editorialNoteRow.isHidden = !hasNote
        }
        if hasNote {
            editorialAccentBar.backgroundColor = UIColor(AccentStore.shared.semanticAccent).withAlphaComponent(0.75)
        }
        editorialNoteLabel.text = hasNote ? trimmedNote : nil

        var parts: [String] = []
        if let normalizedBadge { parts.append(normalizedBadge) }
        parts.append(model.title)
        if let subtitle { parts.append(subtitle) }
        if hasNote, let trimmedNote { parts.append(trimmedNote) }
        parts.append(formattedViewCount)
        if let resolvedDuration { parts.append(resolvedDuration) }
        accessibilityLabel = parts.joined(separator: ", ")
    }

    var contextMenuPreviewView: UIView { coverBox }
    var contextMenuPreviewCornerRadius: CGFloat { VideoCardMetrics.cornerRadius }

    func resetHighlightForContextMenu() {
        contentView.layer.removeAllAnimations()
        contentView.transform = .identity
        contentView.alpha = 1.0
    }

    override var isHighlighted: Bool {
        didSet {
            // Avoid applying a scale transform to contentView — UIContextMenuInteraction
            // snapshots cell bounds and clips/crops cells with non-identity transforms.
            let targetAlpha: CGFloat = isHighlighted ? 0.82 : 1.0
            if UIAccessibility.isReduceMotionEnabled {
                contentView.alpha = targetAlpha
                return
            }
            UIView.animate(
                withDuration: isHighlighted ? 0.08 : 0.18,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.contentView.alpha = targetAlpha
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAllAnimations()
        contentView.transform = .identity
        contentView.alpha = 1.0
        coverBox.resetCover()
        lastAppliedBadgeText = nil
        if !achievementBadgeView.isHidden {
            achievementBadgeView.isHidden = true
        }
        if !editorialNoteRow.isHidden {
            editorialNoteRow.isHidden = true
        }
        editorialNoteLabel.text = nil
    }
}

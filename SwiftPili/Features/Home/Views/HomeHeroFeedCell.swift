import UIKit

@MainActor
final class HomeHeroFeedCell: UICollectionViewCell {
    var contextMenuPreviewView: UIView { coverBox }
    var contextMenuPreviewCornerRadius: CGFloat { AppRadius.panel }

    private let coverBox = UIKitCoverBoxView()
    private let textStack = UIStackView()
    private let eyebrowRow = UIStackView()
    private let eyebrowDot = UIView()
    private let crownIcon = UIImageView(image: UIImage(systemName: "crown.fill"))
    private let eyebrowLabel = UILabel()
    private let titleLabel = UILabel()
    private let editorialNoteLabel = UILabel()
    private let narrowMetaRow = UIStackView()
    private let metaLineView = UIKitMetaLineView()
    private let topDurationBadge = UIKitDurationBadge(
        isCapsule: true,
        horizontalPadding: 7,
        verticalPadding: 3
    )
    private let playCueView = HomeHeroPlayCueView()
    private let wideFadeOverlay = CAGradientLayer()

    private var narrowConstraints: [NSLayoutConstraint] = []
    private var wideConstraints: [NSLayoutConstraint] = []
    private var narrowCoverHeightConstraint: NSLayoutConstraint?
    private var wideCoverWidthConstraint: NSLayoutConstraint?
    private var wideCoverHeightConstraint: NSLayoutConstraint?
    private var wideTextWidthConstraint: NSLayoutConstraint?
    private var isWideMode: Bool?
    private var lastShadowBounds: CGRect = .zero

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

        coverBox.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(coverBox)

        topDurationBadge.translatesAutoresizingMaskIntoConstraints = false
        coverBox.addSubview(topDurationBadge)
        NSLayoutConstraint.activate([
            topDurationBadge.topAnchor.constraint(equalTo: coverBox.topAnchor, constant: 12),
            topDurationBadge.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -12),
        ])

        wideFadeOverlay.startPoint = CGPoint(x: 0.0, y: 0.5)
        wideFadeOverlay.endPoint = CGPoint(x: 1.0, y: 0.5)
        wideFadeOverlay.isHidden = true
        coverBox.layer.insertSublayer(wideFadeOverlay, above: coverBox.imageView.layer)
        updateSurfaceAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateSurfaceAppearance()
        }

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.alignment = .leading
        contentView.addSubview(textStack)

        eyebrowRow.axis = .horizontal
        eyebrowRow.alignment = .center
        eyebrowRow.spacing = 5
        eyebrowDot.translatesAutoresizingMaskIntoConstraints = false
        eyebrowDot.layer.cornerRadius = 2.5
        NSLayoutConstraint.activate([
            eyebrowDot.widthAnchor.constraint(equalToConstant: 5),
            eyebrowDot.heightAnchor.constraint(equalToConstant: 5),
        ])
        crownIcon.contentMode = .scaleAspectFit
        crownIcon.isHidden = true
        eyebrowLabel.numberOfLines = 1
        eyebrowLabel.adjustsFontForContentSizeCategory = true
        eyebrowRow.addArrangedSubview(eyebrowDot)
        eyebrowRow.addArrangedSubview(crownIcon)
        eyebrowRow.addArrangedSubview(eyebrowLabel)

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail

        editorialNoteLabel.numberOfLines = 2
        editorialNoteLabel.lineBreakMode = .byTruncatingTail
        editorialNoteLabel.adjustsFontForContentSizeCategory = true
        editorialNoteLabel.isHidden = true

        narrowMetaRow.axis = .horizontal
        narrowMetaRow.alignment = .center
        narrowMetaRow.spacing = 8
        narrowMetaRow.addArrangedSubview(metaLineView)

        textStack.addArrangedSubview(eyebrowRow)
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(editorialNoteLabel)
        textStack.addArrangedSubview(narrowMetaRow)
        textStack.addArrangedSubview(playCueView)

        buildConstraints()
    }

    private func buildConstraints() {
        let narrowHeight = coverBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 180)
        narrowCoverHeightConstraint = narrowHeight

        narrowConstraints = [
            coverBox.topAnchor.constraint(equalTo: contentView.topAnchor),
            coverBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            coverBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            coverBox.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            narrowHeight,
            textStack.leadingAnchor.constraint(equalTo: coverBox.leadingAnchor, constant: 18),
            textStack.trailingAnchor.constraint(equalTo: coverBox.trailingAnchor, constant: -18),
            textStack.bottomAnchor.constraint(equalTo: coverBox.bottomAnchor, constant: -16),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: coverBox.topAnchor, constant: 16),
            narrowMetaRow.widthAnchor.constraint(equalTo: textStack.widthAnchor),
        ]

        let wideCoverWidth = coverBox.widthAnchor.constraint(equalToConstant: 360)
        let wideCoverHeight = coverBox.heightAnchor.constraint(equalToConstant: 202)
        let wideTextWidth = textStack.widthAnchor.constraint(equalToConstant: 240)
        wideCoverWidthConstraint = wideCoverWidth
        wideCoverHeightConstraint = wideCoverHeight
        wideTextWidthConstraint = wideTextWidth

        wideConstraints = [
            coverBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            coverBox.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            coverBox.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            coverBox.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            wideCoverWidth,
            wideCoverHeight,
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            wideTextWidth,
        ]
    }

    func configure(
        item: HomeFeedItemData,
        badgeText: String,
        isWide: Bool,
        containerWidth: CGFloat,
        coverPresentation: CoverPresentation
    ) {
        applyModeIfNeeded(isWide: isWide)

        let heroPresentation = CoverPresentation(
            aspect: .sixteenByNine,
            display: coverPresentation.display
        )
        let coverBoxSize = HomeHeroLayoutMetrics.coverBoxSize(
            containerWidth: containerWidth,
            isWide: isWide,
            presentation: heroPresentation
        )
        if isWide {
            let textWidth = max(1, (containerWidth * HomeHeroLayoutMetrics.heroWideTextFraction).rounded(.down))
            wideCoverWidthConstraint?.constant = coverBoxSize.width
            wideCoverHeightConstraint?.constant = coverBoxSize.height
            wideTextWidthConstraint?.constant = textWidth
        } else {
            narrowCoverHeightConstraint?.constant = coverBoxSize.height
        }

        let request = UIKitCoverPipeline.request(
            sources: item.sources,
            drawnBox: coverBoxSize,
            presentation: heroPresentation,
            scale: traitCollection.displayScale
        )
        coverBox.setCover(request: request)

        configureText(item: item, badgeText: badgeText, isWide: isWide)
        updateAccessibility(item: item, badgeText: badgeText)
        setNeedsLayout()
    }

    private func applyModeIfNeeded(isWide: Bool) {
        guard isWideMode != isWide else { return }
        isWideMode = isWide

        if isWide {
            NSLayoutConstraint.deactivate(narrowConstraints)
            NSLayoutConstraint.activate(wideConstraints)
            coverBox.configureStyle(cornerRadius: AppRadius.panel, scrim: .none, showsBorder: false)
            wideFadeOverlay.isHidden = false
            textStack.spacing = 10
            textStack.setCustomSpacing(6, after: eyebrowRow)
            textStack.setCustomSpacing(8, after: titleLabel)
            titleLabel.numberOfLines = 3
            playCueView.isHidden = false
        } else {
            NSLayoutConstraint.deactivate(wideConstraints)
            NSLayoutConstraint.activate(narrowConstraints)
            coverBox.configureStyle(cornerRadius: AppRadius.panel, scrim: .heroOverlay, showsBorder: true)
            wideFadeOverlay.isHidden = true
            textStack.spacing = 6
            textStack.setCustomSpacing(4, after: eyebrowRow)
            textStack.setCustomSpacing(7, after: titleLabel)
            titleLabel.numberOfLines = 2
            playCueView.isHidden = true
        }
        updateSurfaceAppearance()
    }

    private func configureText(item: HomeFeedItemData, badgeText: String, isWide: Bool) {
        let traits = traitCollection
        configureEyebrow(rank: item.rank, badgeText: badgeText, isWide: isWide, traits: traits)

        titleLabel.text = item.title
        if isWide {
            titleLabel.font = UIKitFeedFont.font(
                for: .editorialTitle,
                weight: .bold,
                traitCollection: traits
            )
            titleLabel.textColor = .label
        } else {
            titleLabel.font = UIKitFeedFont.systemFont(
                textStyle: .title3,
                weight: .bold,
                traitCollection: traits
            )
            titleLabel.textColor = .white
        }

        let trimmedNote = item.editorialNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedNote, !trimmedNote.isEmpty {
            editorialNoteLabel.isHidden = false
            editorialNoteLabel.text = trimmedNote
            editorialNoteLabel.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
            editorialNoteLabel.textColor = isWide
                ? .secondaryLabel
                : UIColor.white.withAlphaComponent(0.90)
        } else {
            editorialNoteLabel.isHidden = true
            editorialNoteLabel.text = nil
        }

        let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
        let metaColor: UIColor = isWide ? .secondaryLabel : UIColor.white.withAlphaComponent(0.86)
        metaLineView.configure(
            ownerName: item.ownerName,
            viewCount: item.viewCount,
            font: metaFont,
            color: metaColor
        )

        configureDuration(duration: item.duration, isWide: isWide, traits: traits)
        if isWide {
            playCueView.configure(traitCollection: traits)
        }
    }

    private func configureEyebrow(
        rank: Int?,
        badgeText: String,
        isWide: Bool,
        traits: UITraitCollection
    ) {
        let eyebrowFont = UIKitFeedFont.font(
            for: .overlayBadge,
            weight: .bold,
            monospacedDigit: rank != nil,
            traitCollection: traits
        )
        eyebrowLabel.font = eyebrowFont

        if let rank {
            let gold = UIColor(red: 1.00, green: 0.84, blue: 0.25, alpha: 1.0)
            eyebrowDot.isHidden = true
            crownIcon.isHidden = false
            crownIcon.tintColor = gold
            crownIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: eyebrowFont)
            eyebrowLabel.text = "TOP \(rank)"
            eyebrowLabel.textColor = gold
        } else {
            crownIcon.isHidden = true
            eyebrowDot.isHidden = false
            eyebrowDot.backgroundColor = UIColor(AccentStore.shared.semanticAccent)
            eyebrowLabel.text = badgeText
            eyebrowLabel.textColor = isWide
                ? UIColor(AccentStore.shared.semanticAccent)
                : UIColor.white.withAlphaComponent(0.92)
        }
    }

    private func configureDuration(duration: Int, isWide: Bool, traits: UITraitCollection) {
        let badgeFont = UIKitFeedFont.font(
            for: .overlayBadge,
            weight: .semibold,
            monospacedDigit: true,
            traitCollection: traits
        )
        topDurationBadge.configure(duration: duration, font: badgeFont)
    }

    private func updateAccessibility(item: HomeFeedItemData, badgeText: String) {
        let prefix = item.rank.map { "TOP \($0)" } ?? badgeText
        var parts = [prefix, item.title]
        if let note = item.editorialNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            parts.append(note)
        }
        if !item.ownerName.isEmpty { parts.append(item.ownerName) }
        parts.append(FormatUtils.viewCount(item.viewCount))
        if item.duration > 0 { parts.append(FormatUtils.duration(item.duration)) }
        accessibilityLabel = parts.joined(separator: ", ")
    }

    private func updateSurfaceAppearance() {
        let background = UIColor.systemBackground.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wideFadeOverlay.colors = [
            background.cgColor,
            background.withAlphaComponent(0).cgColor,
        ]
        CATransaction.commit()

        let showsNarrowLightShadow = (isWideMode == false) && (traitCollection.userInterfaceStyle != .dark)
        if showsNarrowLightShadow {
            contentView.layer.shadowColor = UIColor.black.cgColor
            contentView.layer.shadowOpacity = 0.14
            contentView.layer.shadowRadius = 16
            contentView.layer.shadowOffset = CGSize(width: 0, height: 6)
            if coverBox.bounds.width > 0, coverBox.bounds.height > 0 {
                lastShadowBounds = coverBox.frame
                contentView.layer.shadowPath = UIBezierPath(
                    roundedRect: coverBox.frame,
                    cornerRadius: AppRadius.panel
                ).cgPath
            }
        } else {
            contentView.layer.shadowOpacity = 0
            contentView.layer.shadowPath = nil
            lastShadowBounds = .zero
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isWideMode == true {
            let targetFrame = CGRect(
                x: 0,
                y: 0,
                width: (coverBox.bounds.width * 0.35).rounded(.up),
                height: coverBox.bounds.height
            )
            if wideFadeOverlay.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                wideFadeOverlay.frame = targetFrame
                CATransaction.commit()
            }
        } else if contentView.layer.shadowOpacity > 0, lastShadowBounds != coverBox.frame {
            lastShadowBounds = coverBox.frame
            contentView.layer.shadowPath = UIBezierPath(
                roundedRect: coverBox.frame,
                cornerRadius: AppRadius.panel
            ).cgPath
        }
    }

    override var isHighlighted: Bool {
        didSet {
            let targetAlpha: CGFloat = isHighlighted ? 0.86 : 1.0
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
        contentView.alpha = 1.0
        coverBox.resetCover()
        eyebrowDot.isHidden = true
        crownIcon.isHidden = true
        titleLabel.text = nil
        editorialNoteLabel.text = nil
        editorialNoteLabel.isHidden = true
        eyebrowLabel.text = nil
        topDurationBadge.isHidden = true
        accessibilityLabel = nil
    }
}

@MainActor
private final class HomeHeroPlayCueView: UIView {
    private let stack = UIStackView()
    private let iconView = UIImageView(image: UIImage(systemName: "play.fill"))
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])

        iconView.tintColor = .white
        iconView.contentMode = .scaleAspectFit
        label.textColor = .white
        label.text = String(localized: "Play")
        label.adjustsFontForContentSizeCategory = true

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
    }

    func configure(traitCollection: UITraitCollection) {
        backgroundColor = UIColor(AccentStore.shared.badgeFill)
        let iconFont = UIKitFeedFont.systemFont(
            textStyle: .subheadline,
            weight: .bold,
            traitCollection: traitCollection
        )
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: iconFont)
        label.font = UIKitFeedFont.font(
            for: .controlLabel,
            weight: .semibold,
            traitCollection: traitCollection
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

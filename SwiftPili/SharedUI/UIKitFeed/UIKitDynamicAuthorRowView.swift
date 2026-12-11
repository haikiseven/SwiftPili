import SwiftUI
import UIKit

@MainActor
final class UIKitDynamicAuthorRowView: UIView {
    struct FollowState: Equatable {
        let isFollowing: Bool
        var isBusy: Bool = false
    }

    var onOpenProfile: ((Int) -> Void)?
    var onToggleFollow: (() -> Void)?

    private let outerStack = UIStackView()
    private let identityButton = UIControl()
    private let avatarView = UIImageView()
    private let nameLabel = UILabel()
    private let metaStack = UIStackView()
    private let timeLabel = UILabel()
    private let typeLabel = UILabel()
    private let followButton = UIButton(type: .system)

    private static let avatarPlaceholder = UIImage(systemName: "person.crop.circle.fill")

    private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
    private var avatarWidthConstraint: NSLayoutConstraint?
    private var avatarHeightConstraint: NSLayoutConstraint?
    private var authorMID: Int?
    private var currentFollowState: FollowState?
    private var isDetailPresentation = false
    private var lastStyledTraitKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        backgroundColor = .clear

        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .horizontal
        outerStack.alignment = .center
        outerStack.spacing = 8
        addSubview(outerStack)

        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.backgroundColor = .secondarySystemFill
        avatarView.layer.cornerRadius = 19
        avatarView.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
        avatarView.isUserInteractionEnabled = false

        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaStack.axis = .horizontal
        metaStack.alignment = .firstBaseline
        metaStack.spacing = 8
        metaStack.isUserInteractionEnabled = false
        metaStack.addArrangedSubview(timeLabel)
        metaStack.addArrangedSubview(typeLabel)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, metaStack])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.isUserInteractionEnabled = false

        for label in [nameLabel, timeLabel, typeLabel] {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.adjustsFontForContentSizeCategory = true
        }
        nameLabel.textColor = .label
        timeLabel.textColor = .secondaryLabel
        typeLabel.textColor = .tertiaryLabel
        typeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let identityRow = UIStackView(arrangedSubviews: [avatarView, textStack])
        identityRow.translatesAutoresizingMaskIntoConstraints = false
        identityRow.axis = .horizontal
        identityRow.alignment = .center
        identityRow.spacing = 10
        identityRow.isUserInteractionEnabled = false

        identityButton.addSubview(identityRow)
        identityButton.addTarget(self, action: #selector(handleProfileTap), for: .touchUpInside)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        followButton.translatesAutoresizingMaskIntoConstraints = false
        followButton.isHidden = true
        followButton.setContentHuggingPriority(.required, for: .horizontal)
        followButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        followButton.addTarget(self, action: #selector(handleFollowTap), for: .touchUpInside)

        outerStack.addArrangedSubview(identityButton)
        outerStack.addArrangedSubview(spacer)
        outerStack.addArrangedSubview(followButton)

        activateConstraints(identityRow: identityRow)

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: UIKitDynamicAuthorRowView, _) in
            self.applyTraitStyling()
            self.applyFollowButtonStyle()
        }
        applyTraitStyling()
    }

    private func activateConstraints(identityRow: UIStackView) {
        let widthC = avatarView.widthAnchor.constraint(equalToConstant: 38)
        let heightC = avatarView.heightAnchor.constraint(equalToConstant: 38)
        avatarWidthConstraint = widthC
        avatarHeightConstraint = heightC
        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: topAnchor),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthC,
            heightC,
            identityButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            identityButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            followButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            identityRow.topAnchor.constraint(greaterThanOrEqualTo: identityButton.topAnchor),
            identityRow.bottomAnchor.constraint(lessThanOrEqualTo: identityButton.bottomAnchor),
            identityRow.centerYAnchor.constraint(equalTo: identityButton.centerYAnchor),
            identityRow.leadingAnchor.constraint(equalTo: identityButton.leadingAnchor),
            identityRow.trailingAnchor.constraint(equalTo: identityButton.trailingAnchor),
        ])
    }

    func configure(
        author: DynamicFeedResult.DynamicItem.DynamicModules.ModuleAuthor,
        contentType: String?,
        isDetail: Bool = false,
        followState: FollowState? = nil
    ) {
        let traits = traitCollection
        if isDetailPresentation != isDetail {
            isDetailPresentation = isDetail
            lastStyledTraitKey = nil
        }
        let avatarSize: CGFloat = isDetail ? 42 : 38
        avatarWidthConstraint?.constant = avatarSize
        avatarHeightConstraint?.constant = avatarSize
        avatarView.layer.cornerRadius = avatarSize * 0.5

        authorMID = (author.mid ?? 0) > 0 ? author.mid : nil
        identityButton.isEnabled = authorMID != nil
        if let name = author.name, authorMID != nil {
            identityButton.accessibilityLabel = String(format: String(localized: "View profile: %@"), name)
        } else {
            identityButton.accessibilityLabel = nil
        }

        avatarView.isHidden = author.face == nil
        if let face = author.face {
            let request = UIKitCoverPipeline.avatarRequest(
                urlString: face, pointSize: avatarSize, scale: traits.displayScale
            )
            UIKitCoverPipeline.apply(
                to: avatarView,
                request: request,
                activeRequest: &activeAvatarRequest,
                placeholderImage: Self.avatarPlaceholder
            )
            avatarView.tintColor = .tertiaryLabel
        } else {
            UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
        }

        nameLabel.text = author.name ?? ""
        let timeText = author.pubTs.map { FormatUtils.timeAgo(from: $0) }
        let hasTime = timeText?.isEmpty == false
        let resolvedType = contentType ?? author.pubAction
        let hasType = resolvedType?.isEmpty == false
        timeLabel.text = hasTime ? timeText : nil
        timeLabel.isHidden = !hasTime
        typeLabel.text = hasType ? resolvedType : nil
        typeLabel.isHidden = !hasType
        metaStack.isHidden = !hasTime && !hasType

        currentFollowState = followState
        applyTraitStyling()
        applyFollowButtonStyle()
    }

    func prepareForReuse() {
        authorMID = nil
        onOpenProfile = nil
        onToggleFollow = nil
        currentFollowState = nil
        followButton.isHidden = true
        UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
        nameLabel.text = nil
        timeLabel.text = nil
        typeLabel.text = nil
        timeLabel.isHidden = false
        typeLabel.isHidden = false
        metaStack.isHidden = false
    }

    private func applyTraitStyling() {
        let traits = traitCollection
        let key = "\(traits.preferredContentSizeCategory.rawValue):\(traits.userInterfaceStyle.rawValue):\(isDetailPresentation)"
        guard lastStyledTraitKey != key else { return }
        lastStyledTraitKey = key
        avatarView.layer.borderColor = UIColor.quaternaryLabel.resolvedColor(with: traits).cgColor
        nameLabel.font = UIKitFeedFont.systemFont(
            textStyle: isDetailPresentation ? .body : .callout,
            weight: .semibold,
            traitCollection: traits
        )
        let metaFont = UIKitFeedFont.systemFont(textStyle: .caption, traitCollection: traits)
        timeLabel.font = metaFont
        typeLabel.font = metaFont
        let isA11y = traits.preferredContentSizeCategory.isAccessibilityCategory
        nameLabel.numberOfLines = isA11y ? 2 : 1
        timeLabel.numberOfLines = isA11y ? 2 : 1
        typeLabel.numberOfLines = isA11y ? 2 : 1
    }

    private func applyFollowButtonStyle() {
        guard let state = currentFollowState, onToggleFollow != nil else {
            followButton.isHidden = true
            return
        }
        followButton.isHidden = false
        followButton.isEnabled = !state.isBusy
        let traits = traitCollection
        let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .semibold, traitCollection: traits)
        let accent = UIColor(AccentStore.shared.semanticAccent)
        var config = state.isFollowing ? UIButton.Configuration.tinted() : UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        if state.isFollowing {
            config.baseBackgroundColor = .secondarySystemFill
            config.baseForegroundColor = .secondaryLabel
            config.attributedTitle = AttributedString(
                String(localized: "Following"),
                attributes: AttributeContainer([.font: font, .foregroundColor: UIColor.secondaryLabel])
            )
        } else {
            config.baseBackgroundColor = accent
            config.baseForegroundColor = .white
            config.image = UIImage(
                systemName: "plus",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            )
            config.imagePadding = 4
            config.attributedTitle = AttributedString(
                String(localized: "Follow"),
                attributes: AttributeContainer([.font: font, .foregroundColor: UIColor.white])
            )
        }
        UIView.performWithoutAnimation {
            followButton.configuration = config
            followButton.layoutIfNeeded()
        }
    }

    @objc private func handleProfileTap() {
        if let authorMID { onOpenProfile?(authorMID) }
    }

    @objc private func handleFollowTap() {
        onToggleFollow?()
    }
}

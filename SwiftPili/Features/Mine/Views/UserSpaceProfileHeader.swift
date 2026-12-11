import SwiftUI
import UIKit

struct UserSpaceProfileHeader: View {
    enum SectionMode {
        case full
        case identityOnly
        case statsOnly
    }

    let mid: Int
    let userInfo: UserInfo?
    var seedProfile: UserSpaceSeedCache.ProfileSeed? = nil
    let showsRelationControls: Bool
    let isBlockedUser: Bool
    var isLocallyBlocked: Bool = false
    let isFollowing: Bool
    let followInFlight: Bool
    let blockInFlight: Bool
    let accentColor: Color
    let following: Int?
    let followers: Int?
    let likes: Int?
    let views: Int?
    let isLoadingStats: Bool
    var horizontalPadding: CGFloat = AppSpacing.l
    var sectionMode: SectionMode = .full
    var isDetailsExpanded: Bool = false
    var onToggleDetailsExpanded: (() -> Void)? = nil
    let onToggleFollow: () -> Void
    let onUnblock: () -> Void
    var onUnblockLocally: (() -> Void)?
    var onOpenLiveRoom: ((Int) -> Void)?
    var onTapAvatar: ((String) -> Void)?
    let openFollowing: () -> Void
    let openFollowers: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppMotion private var motion
    @State private var localDetailsExpanded = false

    private var effectiveDetailsExpanded: Bool {
        onToggleDetailsExpanded != nil ? isDetailsExpanded : localDetailsExpanded
    }

    private var avatarSize: CGFloat {
        sizeClass == .regular ? 80 : 72
    }

    var body: some View {
        switch sectionMode {
        case .full:
            VStack(alignment: .leading, spacing: 14) {
                identityRow

                bioAndMetadataSection
                    .frame(maxWidth: ReadableWidth.feed, alignment: .leading)

                if showsRelationControls, isBlockedUser {
                    blockedBanner
                }

                if isLocallyBlocked {
                    locallyBlockedBanner
                }

                UserSpaceStatsBar(
                    following: following,
                    followers: followers,
                    likes: likes,
                    views: views,
                    isLoading: isLoadingStats,
                    openFollowing: openFollowing,
                    openFollowers: openFollowers
                )
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .topLeading)

        case .identityOnly:
            VStack(alignment: .leading, spacing: 14) {
                identityRow

                if showsRelationControls, isBlockedUser {
                    blockedBanner
                }

                if isLocallyBlocked {
                    locallyBlockedBanner
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .topLeading)

        case .statsOnly:
            UserSpaceStatsBar(
                following: following,
                followers: followers,
                likes: likes,
                views: views,
                isLoading: isLoadingStats,
                openFollowing: openFollowing,
                openFollowers: openFollowers
            )
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var identityRow: some View {
        HStack(alignment: .center, spacing: AppSpacing.l) {
            profileAvatar

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(profileName)
                        .appFont(.profileTitle)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .redacted(reason: isProfilePlaceholder ? .placeholder : [])
                        .accessibilityLabel(
                            isProfilePlaceholder ? Text("Loading profile") : Text(verbatim: profileName)
                        )

                    if let tier = verificationTier {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.subheadline)
                            .foregroundStyle(tier == .personal ? Color.orange : Color.blue)
                            .accessibilityLabel(Text("Official Account"))
                    }
                }

                if let officialTitle {
                    Text(officialTitle)
                        .appFont(.cardMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let live = userInfo?.liveRoom, live.isLive, let roomId = live.activeRoomId {
                    Button {
                        onOpenLiveRoom?(roomId)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption2.weight(.semibold))
                            Text(live.title?.isEmpty == false ? (live.title ?? "") : String(localized: "Live Now"))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .opacity(0.65)
                        }
                        .foregroundStyle(.biliAccent)
                        .padding(.top, 1)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: AppSpacing.s)

            if showsRelationControls, !isBlockedUser {
                followButton
            }
        }
    }

    @ViewBuilder
    private var profileAvatar: some View {
        if isProfilePlaceholder {
            AvatarPlaceholder(size: avatarSize)
        } else {
            let liveRoom = userInfo?.liveRoom
            let roomID = liveRoom?.isLive == true ? liveRoom?.activeRoomId : nil
            let faceURL = effectiveFace?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasFace = faceURL?.isEmpty == false
            let avatar = avatarImage(isLive: roomID != nil)

            if let faceURL, hasFace, let onTapAvatar {
                Button {
                    onTapAvatar(faceURL)
                } label: {
                    avatar
                        .contentShape(Circle())
                }
                .buttonStyle(.appControl)
                .contextMenu {
                    if let roomID, let onOpenLiveRoom {
                        Button {
                            onOpenLiveRoom(roomID)
                        } label: {
                            Label("Live Now", systemImage: "dot.radiowaves.left.and.right")
                        }
                    }
                    Button {
                        onTapAvatar(faceURL)
                    } label: {
                        Label("Preview", systemImage: "photo")
                    }
                }
                .accessibilityLabel(Text(verbatim: profileName))
            } else if let roomID, let onOpenLiveRoom {
                Button {
                    onOpenLiveRoom(roomID)
                } label: {
                    avatar
                }
                .buttonStyle(.appControl)
            } else {
                avatar
            }
        }
    }

    private func avatarImage(isLive: Bool) -> some View {
        AvatarImage(urlString: effectiveFace, size: avatarSize)
            .overlay {
                Circle()
                    .strokeBorder(
                        isLive ? Color.biliAccent : accentColor.opacity(0.24),
                        lineWidth: isLive ? 2.5 : 1.0
                    )
            }
            .overlay(alignment: .bottom) {
                if isLive {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.biliAccent, in: Capsule())
                        .offset(y: 6)
                }
            }
    }

    private var followButton: some View {
        Button(action: onToggleFollow) {
            HStack(spacing: AppSpacing.xs) {
                if !isFollowing {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                }
                (isFollowing ? Text("Following") : Text("Follow"))
                    .appFont(.controlLabel)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            .padding(.horizontal, AppSpacing.l)
            .padding(.vertical, AppSpacing.s)
            .background(isFollowing ? AppFill.inset : accentColor, in: Capsule())
            .foregroundStyle(isFollowing ? Color.secondary : Color.white)
            .appStateLabelFeedback(isOn: isFollowing, userActionInFlight: followInFlight)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
        .disabled(followInFlight)
    }

    @ViewBuilder
    private var bioAndMetadataSection: some View {
        if isProfilePlaceholder {
            ProfileSignPlaceholder()
        } else {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                if let sign = trimmedSign {
                    Text(sign)
                        .appFont(.rowMeta)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(effectiveDetailsExpanded ? nil : 2)
                }

                if effectiveDetailsExpanded, let summary = secondaryMetadataSummary {
                    Text(verbatim: summary)
                        .appFont(.cardMeta, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 2)
                }

                Button {
                    if let onToggleDetailsExpanded {
                        onToggleDetailsExpanded()
                    } else {
                        var tx = Transaction()
                        tx.animation = nil
                        withTransaction(tx) {
                            localDetailsExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: AppSpacing.xs) {
                        Text(effectiveDetailsExpanded ? "Show Less" : "Show More")
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .imageScale(.small)
                            .appDisclosureRotation(isExpanded: effectiveDetailsExpanded)
                            .animation(motion.animation(normal: .snappy(duration: 0.20, extraBounce: 0)), value: effectiveDetailsExpanded)
                            .accessibilityHidden(true)
                    }
                    .appFont(.cardMeta)
                    .fontWeight(.medium)
                    .foregroundStyle(accentColor)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.appControl)
                .padding(.vertical, -AppSpacing.s)
            }
        }
    }

    private var blockedBanner: some View {
        HStack(spacing: AppSpacing.m) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                Text("In your Bilibili account blacklist")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.red)

            Spacer(minLength: AppSpacing.s)

            Button(action: onUnblock) {
                Text("Remove from Bilibili Blacklist")
                    .appFont(.controlLabel)
                    .fontWeight(.semibold)
                    .foregroundStyle(.red)
                    .padding(.horizontal, AppSpacing.m)
                    .padding(.vertical, 6)
                    .background(AppFill.inset, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)
            .disabled(blockInFlight)
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.xs)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(Color.red.opacity(0.20), lineWidth: AppStroke.hairlineWidth)
                .allowsHitTesting(false)
        )
    }

    private var locallyBlockedBanner: some View {
        HStack(spacing: AppSpacing.m) {
            HStack(spacing: 6) {
                Image(systemName: "person.slash.fill")
                Text("Locally blocked on this device")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.orange)

            Spacer(minLength: AppSpacing.s)

            if let onUnblockLocally {
                Button(action: onUnblockLocally) {
                    Text("Unblock Locally")
                        .appFont(.controlLabel)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, AppSpacing.m)
                        .padding(.vertical, 6)
                        .background(AppFill.inset, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.appControl)
            }
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.xs)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: AppStroke.hairlineWidth)
                .allowsHitTesting(false)
        )
    }

    private var effectiveName: String? {
        if let name = userInfo?.name, !name.isEmpty { return name }
        if let seedName = seedProfile?.name, !seedName.isEmpty { return seedName }
        return nil
    }

    private var effectiveFace: String? {
        if let face = userInfo?.face, !face.isEmpty { return face }
        if let seedFace = seedProfile?.face, !seedFace.isEmpty { return seedFace }
        return nil
    }

    private var isProfilePlaceholder: Bool { effectiveName == nil }

    private var profileName: String {
        effectiveName ?? "Placeholder name"
    }

    private var verificationTier: OfficialVerificationTier? {
        userInfo?.official?.verificationTier
    }

    private var officialTitle: String? {
        userInfo?.official?.displayTitle
    }

    private var trimmedSign: String? {
        guard let sign = userInfo?.sign?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sign.isEmpty else { return nil }
        return sign
    }

    private var secondaryMetadataSummary: String? {
        var parts = ["UID \(mid)"]
        if let level = userInfo?.level {
            parts.append("Lv.\(level)")
        }
        if let vip = userInfo?.vip, vip.status == 1,
           let label = vip.label?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty {
            parts.append(label)
        }
        if let ipLocation = userInfo?.ipLocation?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ipLocation.isEmpty {
            parts.append("IP \(ipLocation)")
        }
        if let birthday = userInfo?.birthday?.trimmingCharacters(in: .whitespacesAndNewlines),
           !birthday.isEmpty, birthday != "0000-00-00" {
            parts.append(birthday)
        }
        return parts.joined(separator: "  ")
    }
}


// MARK: - Pure UIKit Expandable Bio & Metadata Cells (Atomic Insert/Delete, Zero Visual Drift)

@MainActor
struct UIKitUserSpaceBioModel: Equatable {
    let isPlaceholder: Bool
    let sign: String?
    let isExpanded: Bool
    let horizontalInset: CGFloat
}

@MainActor
struct UIKitUserSpaceMetadataModel: Equatable {
    let mid: Int
    let summary: String
    let horizontalInset: CGFloat
}

@MainActor
final class UIKitUserSpaceBioCell: UICollectionViewCell {
    static let reuseIdentifier = "UIKitUserSpaceBioCell"

    private let stack = UIStackView()
    private let signLabel = UILabel()
    private let toggleRow = UIStackView()
    private let toggleButton = UIButton(type: .custom)
    private let toggleTitleLabel = UILabel()
    private let toggleChevronView = UIImageView()
    private let placeholderRow = UIStackView()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var onToggle: (() -> Void)?
    private var currentModel: UIKitUserSpaceBioModel?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        signLabel.textColor = .secondaryLabel
        signLabel.numberOfLines = 2
        signLabel.lineBreakMode = .byTruncatingTail
        signLabel.contentMode = .topLeft
        signLabel.adjustsFontForContentSizeCategory = true

        toggleTitleLabel.numberOfLines = 1
        toggleTitleLabel.adjustsFontForContentSizeCategory = true
        toggleTitleLabel.isUserInteractionEnabled = false

        toggleChevronView.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)
                .applying(UIImage.SymbolConfiguration(weight: .semibold))
        )
        toggleChevronView.contentMode = .scaleAspectFit
        toggleChevronView.isUserInteractionEnabled = false

        let inner = UIStackView(arrangedSubviews: [toggleTitleLabel, toggleChevronView])
        inner.axis = .horizontal
        inner.alignment = .center
        inner.spacing = AppSpacing.xs
        inner.isUserInteractionEnabled = false
        inner.translatesAutoresizingMaskIntoConstraints = false

        toggleButton.addSubview(inner)
        toggleButton.addTarget(self, action: #selector(handleToggle), for: .touchUpInside)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toggleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            inner.leadingAnchor.constraint(equalTo: toggleButton.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: toggleButton.trailingAnchor),
            inner.topAnchor.constraint(equalTo: toggleButton.topAnchor, constant: 2),
            inner.bottomAnchor.constraint(equalTo: toggleButton.bottomAnchor, constant: -2),
        ])

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        toggleRow.axis = .horizontal
        toggleRow.alignment = .center
        toggleRow.addArrangedSubview(toggleButton)
        toggleRow.addArrangedSubview(spacer)

        let bar = UIView()
        bar.backgroundColor = .tertiarySystemFill
        bar.layer.cornerRadius = 6
        bar.layer.cornerCurve = .continuous
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 14),
            bar.widthAnchor.constraint(equalToConstant: 210),
        ])
        placeholderRow.axis = .horizontal
        placeholderRow.addArrangedSubview(bar)
        placeholderRow.addArrangedSubview(UIView())
        placeholderRow.isHidden = true

        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = AppSpacing.xs
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(signLabel)
        stack.addArrangedSubview(toggleRow)
        stack.addArrangedSubview(placeholderRow)
        contentView.addSubview(stack)

        leadingConstraint = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottom,
            leadingConstraint,
            trailingConstraint,
        ])

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: UIKitUserSpaceBioCell, _) in
            if let model = self.currentModel, let onToggle = self.onToggle {
                self.configure(model: model, animated: false, onToggle: onToggle)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        UIView.performWithoutAnimation {
            super.layoutSubviews()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggle = nil
        currentModel = nil
        toggleChevronView.layer.removeAllAnimations()
        toggleChevronView.transform = .identity
    }

    func configure(model: UIKitUserSpaceBioModel, animated: Bool = false, onToggle: @escaping () -> Void) {
        let prevExpanded = currentModel?.isExpanded
        currentModel = model
        self.onToggle = onToggle

        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset

        let traits = traitCollection
        let accent = UIColor(AccentStore.shared.semanticAccent)
        signLabel.font = UIKitFeedFont.font(for: .rowMeta, traitCollection: traits)
        toggleTitleLabel.font = UIKitFeedFont.font(for: .cardMeta, weight: .medium, traitCollection: traits)
        toggleTitleLabel.textColor = accent
        toggleChevronView.tintColor = accent

        if model.isPlaceholder {
            signLabel.isHidden = true
            toggleRow.isHidden = true
            placeholderRow.isHidden = false
            return
        }

        placeholderRow.isHidden = true
        let hasSign = model.sign.map { !$0.isEmpty } ?? false
        signLabel.isHidden = !hasSign
        signLabel.text = model.sign
        toggleRow.isHidden = false
        applyExpanded(model.isExpanded, animated: animated && prevExpanded != nil && prevExpanded != model.isExpanded)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        if let model = currentModel {
            currentModel = UIKitUserSpaceBioModel(
                isPlaceholder: model.isPlaceholder,
                sign: model.sign,
                isExpanded: expanded,
                horizontalInset: model.horizontalInset
            )
        }
        applyExpanded(expanded, animated: animated)
    }

    private func applyExpanded(_ expanded: Bool, animated: Bool) {
        signLabel.numberOfLines = expanded ? 0 : 2
        toggleTitleLabel.text = expanded ? String(localized: "Show Less") : String(localized: "Show More")
        let target = expanded ? CGAffineTransform(rotationAngle: .pi) : .identity
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.20,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.toggleChevronView.transform = target
            }
        } else {
            toggleChevronView.transform = target
        }
    }

    @objc private func handleToggle() {
        onToggle?()
    }
}

@MainActor
final class UIKitUserSpaceMetadataCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
    static let reuseIdentifier = "UIKitUserSpaceMetadataCell"

    private let label = UILabel()
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var currentModel: UIKitUserSpaceMetadataModel?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.contentMode = .topLeft
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = true
        label.addInteraction(UIContextMenuInteraction(delegate: self))
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)

        leadingConstraint = label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        trailingConstraint = label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        let bottom = label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
        bottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            bottom,
            leadingConstraint,
            trailingConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(model: UIKitUserSpaceMetadataModel) {
        currentModel = model
        leadingConstraint.constant = model.horizontalInset
        trailingConstraint.constant = -model.horizontalInset
        label.font = UIKitFeedFont.font(for: .cardMeta, monospacedDigit: true, traitCollection: traitCollection)
        label.text = model.summary
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let mid = currentModel?.mid else { return nil }
        let uid = String(mid)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Copy UID"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = uid
                }
            ])
        }
    }
}

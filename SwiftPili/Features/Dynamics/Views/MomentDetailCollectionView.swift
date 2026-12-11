import SwiftUI
import UIKit

struct MomentDetailSnapshotInput: Equatable {
    let dynamicID: String
    let section: MomentDetailView.InteractionSection
    let stateFingerprint: StateFingerprint
    let cardFingerprint: CardFingerprint?
    let headerFingerprint: HeaderFingerprint
    let commentFingerprints: [UIKitCommentItemFingerprint]
    let forwardIDs: [String]
    let reactionIDs: [String]
    let footerFingerprint: FooterFingerprint?
    let showsReactionBanner: Bool
    let skeletonCount: Int
    let composerClearance: CGFloat

    struct StateFingerprint: Equatable, Hashable, Sendable {
        let isLoading: Bool
        let error: String?
    }

    struct CardFingerprint: Equatable, Hashable, Sendable {
        let id: String
        let liked: Bool
        let likeCount: Int
        let commentCount: Int?
        let forwardCount: Int?
        let isFollowingAuthor: Bool?
        let isTogglingFollow: Bool
    }

    struct HeaderFingerprint: Equatable, Hashable, Sendable {
        let section: MomentDetailView.InteractionSection
        let commentSort: CommentSort
        let hasCommentSource: Bool
        let commentTotal: Int
        let forwardCount: Int
        let likeCount: Int
        let isAccessibilitySize: Bool
    }

    struct CommentsFooterState: Equatable, Hashable, Sendable {
        let closed: Bool
        let hasOID: Bool
        let loading: Bool
        let empty: Bool
        let loaded: Bool
        let failure: CommentLoadFeedback.Failure?
    }

    struct ForwardsFooterState: Equatable, Hashable, Sendable {
        let loading: Bool
        let loaded: Bool
        let haveMore: Bool
        let empty: Bool
        let failure: MomentDetailViewModel.InteractionLoadFailure?
        let count: Int
        let reported: Int?
    }

    struct LikesFooterState: Equatable, Hashable, Sendable {
        let loggedIn: Bool
        let loading: Bool
        let loaded: Bool
        let haveMore: Bool
        let needCont: Bool
        let unclassified: Bool
        let empty: Bool
        let failure: MomentDetailViewModel.InteractionLoadFailure?
        let count: Int
        let reported: Int?
    }

    enum FooterFingerprint: Equatable, Hashable, Sendable {
        case comments(CommentsFooterState)
        case forwards(ForwardsFooterState)
        case likes(LikesFooterState)
    }
}

struct MomentDetailCollectionActions {
    let onRefresh: @MainActor () async -> Bool
    let onLoadMoreComments: () -> Void
    let onLoadMoreForwards: () -> Void
    let onLoadMoreReactions: () -> Void
    let onOpenPost: (String) -> Void
    let onOpenProfile: (Int) -> Void
    let onOpenVideo: (VideoRouteTarget) -> Void
    let onOpenArticle: (Int) -> Void
    let onOpenLiveRoom: (Int) -> Void
    let onImageTap: (ImagePreviewItem) -> Void
    let onToggleFollow: () -> Void
    let onScrolledPastAuthorChanged: (Bool) -> Void
    let onSelectSection: (MomentDetailView.InteractionSection) -> Void
    let onSelectCommentSort: (CommentSort) -> Void
    let makeStateView: () -> AnyView
    let makeHeaderView: () -> AnyView
    let makeCommentRow: (CommentResult.CommentItem) -> CommentRowView
    let makeForwardRow: (DynamicForwardItem) -> AnyView
    let makeReactionRow: (MomentDetailViewModel.ReactionEntry) -> AnyView
    let makeReactionBanner: () -> AnyView
    let makeFooterView: () -> AnyView
    let makeCommentFooter: @MainActor () -> UIView
}

@MainActor
struct MomentDetailCollectionView: View {
    let input: MomentDetailSnapshotInput
    let item: DynamicFeedResult.DynamicItem?
    let comments: [CommentResult.CommentItem]
    let forwards: [DynamicForwardItem]
    let reactions: [MomentDetailViewModel.ReactionEntry]
    let liked: Bool
    let likeCount: Int
    let followState: UIKitDynamicAuthorRowView.FollowState?
    let actions: MomentDetailCollectionActions

    @Environment(\.self) private var hostEnvironment
    @State private var bottomSafeAreaInset: CGFloat = 0

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateBottomSafeArea(proxy.safeAreaInsets.bottom) }
                    .onChange(of: proxy.safeAreaInsets.bottom) { _, inset in
                        updateBottomSafeArea(inset)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            MomentDetailCollectionRepresentable(
                view: self,
                hostEnvironment: hostEnvironment,
                externalBottomSafeAreaInset: bottomSafeAreaInset
            )
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
    }

    private func updateBottomSafeArea(_ inset: CGFloat) {
        let clamped = max(0, inset)
        guard abs(bottomSafeAreaInset - clamped) > 0.5 else { return }
        bottomSafeAreaInset = clamped
    }
}

private struct MomentDetailCollectionRepresentable: UIViewControllerRepresentable {
    let view: MomentDetailCollectionView
    let hostEnvironment: EnvironmentValues
    let externalBottomSafeAreaInset: CGFloat

    func makeUIViewController(context: Context) -> MomentDetailCollectionViewController {
        let controller = MomentDetailCollectionViewController()
        controller.apply(
            view: view,
            hostEnvironment: hostEnvironment,
            externalBottomSafeAreaInset: externalBottomSafeAreaInset
        )
        return controller
    }

    func updateUIViewController(_ uiViewController: MomentDetailCollectionViewController, context: Context) {
        uiViewController.apply(
            view: view,
            hostEnvironment: hostEnvironment,
            externalBottomSafeAreaInset: externalBottomSafeAreaInset
        )
    }

    static func dismantleUIViewController(_ uiViewController: MomentDetailCollectionViewController, coordinator: ()) {
        uiViewController.tearDown()
    }
}

enum MomentDetailSectionKey: Hashable, Sendable {
    case state, card, interactions
}

enum MomentDetailCellKey: Hashable, Sendable {
    case state
    case card(String)
    case comment(Int)
    case commentSkeleton(Int)
    case forward(String)
    case reaction(String)
    case reactionBanner
    case footer
}

@MainActor
final class MomentDetailStickyHeaderView: UICollectionReusableView {
    private final class TabButton: UIControl {
        let section: MomentDetailView.InteractionSection
        private let titleLabel = UILabel()
        private let countLabel = UILabel()
        private let stack = UIStackView()

        init(section: MomentDetailView.InteractionSection) {
            self.section = section
            super.init(frame: .zero)
            backgroundColor = .clear
            stack.axis = .horizontal
            stack.alignment = .firstBaseline
            stack.spacing = 4
            stack.isUserInteractionEnabled = false
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            titleLabel.numberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            countLabel.numberOfLines = 1
            stack.addArrangedSubview(titleLabel)
            stack.addArrangedSubview(countLabel)

            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            ])
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func configure(title: String, total: Int, isSelected: Bool, traits: UITraitCollection) {
            let titleFont = UIKitFeedFont.systemFont(
                textStyle: .subheadline,
                weight: isSelected ? .semibold : .medium,
                traitCollection: traits
            )
            let baseCount = UIKitFeedFont.systemFont(
                textStyle: .caption,
                weight: isSelected ? .semibold : .regular,
                traitCollection: traits
            )
            let countFont = UIFont.monospacedDigitSystemFont(
                ofSize: baseCount.pointSize,
                weight: isSelected ? .semibold : .regular
            )
            let color: UIColor = isSelected ? .label : .secondaryLabel
            titleLabel.font = titleFont
            titleLabel.textColor = color
            titleLabel.text = title
            if total > 0 {
                countLabel.isHidden = false
                countLabel.font = countFont
                countLabel.textColor = color
                countLabel.text = FormatUtils.viewCount(total)
            } else {
                countLabel.isHidden = true
                countLabel.text = nil
            }
            accessibilityLabel = total > 0 ? "\(title) \(FormatUtils.viewCount(total))" : title
            accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
    }

    private let solidBackdrop = UIView()
    private let topHairline = UIView()
    private let bottomHairline = UIView()
    private let contentContainer = UIView()
    private let tabsStack = UIStackView()
    private let tabButtons: [TabButton] = MomentDetailView.InteractionSection.allCases.map { TabButton(section: $0) }
    private let indicatorView = UIView()
    private let sortControl = CommentSortControl()
    private let selectionHaptic = UISelectionFeedbackGenerator()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var lastAppliedInset: CGFloat = -1
    private var lastFingerprint: MomentDetailSnapshotInput.HeaderFingerprint?
    private var onSelectSection: ((MomentDetailView.InteractionSection) -> Void)?
    private var onSelectCommentSort: ((CommentSort) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        solidBackdrop.translatesAutoresizingMaskIntoConstraints = false
        solidBackdrop.backgroundColor = .systemBackground
        addSubview(solidBackdrop)

        topHairline.translatesAutoresizingMaskIntoConstraints = false
        bottomHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)
        addSubview(bottomHairline)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.backgroundColor = .clear
        addSubview(contentContainer)

        tabsStack.axis = .horizontal
        tabsStack.alignment = .fill
        tabsStack.spacing = 18
        tabsStack.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(tabsStack)

        for button in tabButtons {
            button.addTarget(self, action: #selector(handleTabTap(_:)), for: .touchUpInside)
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            tabsStack.addArrangedSubview(button)
        }

        indicatorView.layer.cornerRadius = 1.25
        indicatorView.layer.cornerCurve = .continuous
        indicatorView.isUserInteractionEnabled = false
        contentContainer.addSubview(indicatorView)

        sortControl.translatesAutoresizingMaskIntoConstraints = false
        sortControl.setContentHuggingPriority(.required, for: .horizontal)
        sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        contentContainer.addSubview(sortControl)

        let hairline = UIKitFeedLayoutMetrics.hairlineWidth
        leadingConstraint = contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: AppSpacing.l)
        trailingConstraint = contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -AppSpacing.l)

        NSLayoutConstraint.activate([
            solidBackdrop.topAnchor.constraint(equalTo: topAnchor),
            solidBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            solidBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            solidBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            topHairline.topAnchor.constraint(equalTo: topAnchor),
            topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: hairline),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: hairline),

            leadingConstraint,
            trailingConstraint,
            contentContainer.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),

            tabsStack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            tabsStack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            tabsStack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            tabsStack.trailingAnchor.constraint(lessThanOrEqualTo: sortControl.leadingAnchor, constant: -8),

            sortControl.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            sortControl.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor, constant: -2),
        ])

        applyBackdropStyle()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: MomentDetailStickyHeaderView, _) in
            self.applyBackdropStyle()
            if let fp = self.lastFingerprint {
                self.renderTabs(fingerprint: fp, animated: false)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        fingerprint: MomentDetailSnapshotInput.HeaderFingerprint,
        horizontalInset: CGFloat,
        onSelectSection: @escaping (MomentDetailView.InteractionSection) -> Void,
        onSelectCommentSort: @escaping (CommentSort) -> Void
    ) {
        self.onSelectSection = onSelectSection
        self.onSelectCommentSort = onSelectCommentSort
        if abs(lastAppliedInset - horizontalInset) > 0.5 {
            lastAppliedInset = horizontalInset
            leadingConstraint.constant = horizontalInset
            trailingConstraint.constant = -horizontalInset
        }
        let sectionChanged = lastFingerprint != nil && lastFingerprint?.section != fingerprint.section
        let needsRender = lastFingerprint != fingerprint
        lastFingerprint = fingerprint

        applyBackdropStyle()
        if needsRender {
            renderTabs(fingerprint: fingerprint, animated: sectionChanged)
        }

        let showsSort = fingerprint.section == .comments && fingerprint.hasCommentSource
        sortControl.isHidden = !showsSort
        if showsSort {
            sortControl.update(fingerprint.commentSort, cinematic: false) { [weak self] sort in
                self?.onSelectCommentSort?(sort)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionIndicator(animated: false)
    }

    private func renderTabs(fingerprint: MomentDetailSnapshotInput.HeaderFingerprint, animated: Bool) {
        let traits = traitCollection
        for button in tabButtons {
            let (title, total): (String, Int) = switch button.section {
            case .comments: (String(localized: "Comments"), fingerprint.commentTotal)
            case .forwards: (String(localized: "Reposts"), fingerprint.forwardCount)
            case .likes: (String(localized: "Post Likes"), fingerprint.likeCount)
            }
            button.configure(
                title: title,
                total: total,
                isSelected: button.section == fingerprint.section,
                traits: traits
            )
        }
        indicatorView.backgroundColor = UIColor(AccentStore.shared.semanticAccent)
        contentContainer.layoutIfNeeded()
        positionIndicator(animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    private func positionIndicator(animated: Bool) {
        guard let selected = lastFingerprint?.section,
              let targetButton = tabButtons.first(where: { $0.section == selected }),
              targetButton.bounds.width > 0 else { return }
        let frameInContainer = targetButton.convert(targetButton.bounds, to: contentContainer)
        let targetFrame = CGRect(
            x: (frameInContainer.midX - 10).rounded(.toNearestOrAwayFromZero),
            y: contentContainer.bounds.height - 2.5,
            width: 20,
            height: 2.5
        )
        guard indicatorView.frame != targetFrame else { return }
        if animated && indicatorView.frame.width > 0 {
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.indicatorView.frame = targetFrame
            }
        } else {
            indicatorView.frame = targetFrame
        }
    }

    @objc private func handleTabTap(_ sender: TabButton) {
        guard lastFingerprint?.section != sender.section else { return }
        selectionHaptic.selectionChanged()
        onSelectSection?(sender.section)
    }

    private func applyBackdropStyle() {
        solidBackdrop.backgroundColor = .systemBackground
        let sep = UIColor.separator.resolvedColor(with: traitCollection)
        topHairline.backgroundColor = sep.withAlphaComponent(0.18)
        bottomHairline.backgroundColor = sep.withAlphaComponent(0.28)
        indicatorView.backgroundColor = UIColor(AccentStore.shared.semanticAccent)
    }
}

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
    let makeStateView: () -> AnyView
    let makeHeaderView: () -> AnyView
    let makeCommentRow: (CommentResult.CommentItem) -> AnyView
    let makeForwardRow: (DynamicForwardItem) -> AnyView
    let makeReactionRow: (MomentDetailViewModel.ReactionEntry) -> AnyView
    let makeReactionBanner: () -> AnyView
    let makeFooterView: () -> AnyView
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
            .ignoresSafeArea(.container, edges: .bottom)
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
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let solidBackdrop = UIView()
    private let topHairline = UIView()
    private let bottomHairline = UIView()
    private var hostController: UIHostingController<AnyView>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        solidBackdrop.translatesAutoresizingMaskIntoConstraints = false
        solidBackdrop.backgroundColor = .systemBackground
        addSubview(solidBackdrop)

        topHairline.translatesAutoresizingMaskIntoConstraints = false
        bottomHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)
        addSubview(bottomHairline)

        let hairline = UIKitFeedLayoutMetrics.hairlineWidth
        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        ])

        applyBackdropStyle()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MomentDetailStickyHeaderView, _) in
            self.applyBackdropStyle()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(content: AnyView) {
        applyBackdropStyle()
        if let host = hostController {
            host.rootView = content
            host.view.invalidateIntrinsicContentSize()
            return
        }
        let host = UIHostingController(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        bringSubviewToFront(topHairline)
        bringSubviewToFront(bottomHairline)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        hostController = host
    }

    private func applyBackdropStyle() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        blurView.isHidden = reduceTransparency
        solidBackdrop.isHidden = !reduceTransparency
        let sep = UIColor.separator.resolvedColor(with: traitCollection)
        topHairline.backgroundColor = sep.withAlphaComponent(0.32)
        bottomHairline.backgroundColor = sep.withAlphaComponent(0.45)
    }
}

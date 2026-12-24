import Observation
import UIKit

enum MomentDetailView {
	enum InteractionSection: CaseIterable, Hashable {
		case comments, forwards, likes
	}
}

@MainActor
enum MomentRoutePage {
	static func make(_ input: NativeRouteInput, dynamicID: String) -> NativeRoutePage {
		let context = CommentFeedContext()
		return NativeRoutePage(MomentDetailPageController(dynamicId: dynamicID)) { page, input in
			guard case .moment(let id) = input.destination, id == page.dynamicId else { return }
			let env = input.environment
			let nativeStack = input.nativeDismiss != nil
			let parentLink = env.contentLinkContext
			let origin = nativeStack ? page.detailLinkContext(parent: parentLink) : parentLink
			var scoped = context.environment(env, coordinator: input.coordinator)
			if nativeStack {
				scoped.openURL = { [weak coordinator = input.coordinator, origin,
									upstream = scoped.openURL,
									deferred = env.contentLinkDefersToParent] url in
					guard let origin, origin.isCurrent(), let coordinator else { return }
					if !deferred && BiliURLParser.handlesContent(url) {
						coordinator.openContentURL(url, context: origin)
					} else {
						upstream?(url)
					}
				}
			}
			page.update(environment: scoped,
						linkState: origin?.stateKey,
						reduceMotion: input.motion.reducesGeometry,
						dismiss: input.nativeDismiss ?? {})
		}
	}
}

// Rendering runs on every model mutation; these fingerprints only depend on the item and the comment list.
@MainActor
final class MomentDetailSnapshotCache {
	typealias Card = (content: MomentDetailSnapshotInput.CardContent, polls: [UIKitVoteCardView.Configuration])
	private var cachedCard: (revision: UInt64, value: Card)?
	private var cachedComments: (revision: UInt64, fingerprints: [UIKitCommentItemFingerprint])?

	func card(_ item: DynamicFeedResult.DynamicItem, revision: UInt64) -> Card {
		if let cachedCard, cachedCard.revision == revision { return cachedCard.value }
		let value: Card = (content: MomentDetailSnapshotInput.CardContent(item), polls: item.pollConfigurations)
		cachedCard = (revision: revision, value: value)
		return value
	}

	func commentFingerprints(
		_ visible: [CommentResult.CommentItem], unfilteredCount: Int, revision: UInt64
	) -> [UIKitCommentItemFingerprint] {
		// A filtered list also depends on filter state, which the revision does not cover.
		guard visible.count == unfilteredCount else { return visible.map { UIKitCommentItemFingerprint($0) } }
		if let cachedComments, cachedComments.revision == revision { return cachedComments.fingerprints }
		let fingerprints = visible.map { UIKitCommentItemFingerprint($0) }
		cachedComments = (revision: revision, fingerprints: fingerprints)
		return fingerprints
	}
}

@MainActor
struct MomentDetailContent {
	weak var page: MomentDetailPageController?
	let viewModel: MomentDetailViewModel
	let dynamicId: String
	let composerState: MomentCommentComposerState
	let coordinator: AppCoordinator
	let section: MomentDetailView.InteractionSection
	let usesSplit: Bool
	let traits: CommentFeedEnvironmentSnapshot
	let reduceMotion: Bool
	let snapshotCache: MomentDetailSnapshotCache

	private var resolvedFollowState: UIKitDynamicAuthorRowView.FollowState? {
		guard viewModel.canFollowAuthor else { return nil }
		guard usesSplit || viewModel.isFollowingAuthor != nil else {
			// The relation is only looked up when signed in; hold the button's place until it answers.
			return AuthManager.shared.isLoggedIn ? .init(isFollowing: false, isPending: true) : nil
		}
		return .init(
			isFollowing: viewModel.isFollowingAuthor ?? false,
			isBusy: viewModel.isTogglingFollow
		)
	}

	func collection() -> MomentDetailCollectionView {
		let model = viewModel
		let requestedID = dynamicId
		let source = viewModel.readyCommentSource
		let showsBottomBar = viewModel.item != nil
		let comments = section == .comments ? visibleComments : []
		return MomentDetailCollectionView(
			input: makeSnapshotInput(visibleComments: comments, showsBottomBar: showsBottomBar),
			item: model.item,
			comments: comments,
			liked: model.liked,
			likeCount: model.likeCount,
			followState: resolvedFollowState,
			actions: makeCollectionActions(source: source),
			dock: showsBottomBar ? MomentDockConfiguration(
				viewModel: model, dynamicId: requestedID, state: composerState,
				onRepost: { page?.repost() }, onLike: handleLikeTap, onRequireLogin: { coordinator.presentLogin() },
				reduceMotion: reduceMotion, reduceTransparency: traits.accessibilityReduceTransparency
			) : nil
		)
	}

	private func handleLikeTap() {
		guard page?.isCurrent == true else { return }
		guard AuthManager.shared.isLoggedIn else {
			coordinator.presentLogin()
			return
		}
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		Task { if page?.isCurrent == true { await viewModel.toggleLike() } }
	}

	private func handleFollowTap() {
		guard page?.isCurrent == true else { return }
		guard AuthManager.shared.isLoggedIn else {
			coordinator.presentLogin()
			return
		}
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		Task { if page?.isCurrent == true { await viewModel.toggleFollowAuthor() } }
	}

	private var visibleComments: [CommentResult.CommentItem] {
		CommentDisplayPipeline.visibleComments(
			from: viewModel.comments,
			upMid: viewModel.authorMid
		)
	}

	private var isInitialCommentsLoading: Bool {
		section == .comments
			&& !viewModel.commentsClosed && viewModel.oid != nil
			&& viewModel.comments.isEmpty
			&& (viewModel.isLoadingComments
				|| viewModel.isAwaitingInitialComments
				|| (!viewModel.commentFeedback.hasLoaded && viewModel.commentFeedback.failure == nil && viewModel.isLoading))
	}

	private func makeSnapshotInput(
		visibleComments: [CommentResult.CommentItem],
		showsBottomBar: Bool
	) -> MomentDetailSnapshotInput {
		let followState = resolvedFollowState
		let cardFP = viewModel.item.map { item in
			let stat = item.modules?.moduleStat
			let card = snapshotCache.card(item, revision: viewModel.itemRevision)
			return MomentDetailSnapshotInput.CardFingerprint(
				id: item.id,
				content: card.content,
				liked: viewModel.liked,
				likeCount: viewModel.likeCount,
				commentCount: stat?.comment?.count,
				forwardCount: viewModel.forwardCount,
				isFollowingAuthor: followState?.isFollowing,
				isFollowPending: followState?.isPending ?? false,
				isTogglingFollow: viewModel.isTogglingFollow,
				polls: card.polls
			)
		}
		let headerFP = MomentDetailSnapshotInput.HeaderFingerprint(
			section: section,
			commentSort: viewModel.commentSort,
			hasCommentSource: viewModel.readyCommentSource != nil,
			commentTotal: viewModel.commentTotal,
			forwardCount: viewModel.forwardCount,
			likeCount: viewModel.likeCount,
			isAccessibilitySize: traits.dynamicTypeSize.isAccessibilityCategory
		)
		return MomentDetailSnapshotInput(
			dynamicID: dynamicId,
			commentContext: .init(author: viewModel.authorMid, lineage: viewModel.commentListLineage,
								  source: viewModel.commentComposerContext.sourceIdentity,
								  isReady: headerFP.hasCommentSource),
			section: section,
			stateFingerprint: viewModel.item == nil
				? .init(isLoading: viewModel.isLoading, error: viewModel.error)
				: .init(isLoading: false, error: nil),
			cardFingerprint: cardFP,
			headerFingerprint: headerFP,
			commentFingerprints: section == .comments
				? snapshotCache.commentFingerprints(
					visibleComments, unfilteredCount: viewModel.comments.count, revision: viewModel.commentsRevision
				)
				: [],
			forwardRows: section == .forwards ? viewModel.forwards.map { MomentForwardRow($0) } : [],
			reactionRows: section == .likes ? viewModel.reactions.map { MomentReactionRow($0) } : [],
			footerFingerprint: currentFooterFingerprint,
			showsReactionBanner: section == .likes && AuthManager.shared.isLoggedIn
				&& viewModel.reactionsHaveUnclassifiedActions,
			skeletonCount: isInitialCommentsLoading ? 6 : 0,
			composerClearance: showsBottomBar ? MomentBottomDockView.height(for: traits.dynamicTypeSize) + 17 : 0
		)
	}

	private var currentFooterFingerprint: MomentDetailSnapshotInput.FooterFingerprint? {
		switch section {
		case .comments:
			let hasFooter = viewModel.commentsClosed
				|| viewModel.oid == nil
				|| (viewModel.isLoadingComments && !viewModel.comments.isEmpty)
				|| viewModel.commentFeedback.failure != nil
				|| (!viewModel.isLoadingComments && !isInitialCommentsLoading && viewModel.comments.isEmpty)
			guard hasFooter else { return nil }
			return .comments(.init(
				closed: viewModel.commentsClosed,
				hasOID: viewModel.oid != nil,
				loading: viewModel.isLoadingComments,
				empty: viewModel.comments.isEmpty,
				loaded: viewModel.commentFeedback.hasLoaded,
				failure: viewModel.commentFeedback.failure,
				source: viewModel.readyCommentSource,
				lineage: viewModel.commentListLineage
			))
		case .forwards:
			let hasFooter = viewModel.isLoadingForwards
				|| viewModel.forwardFailure != nil
				|| (viewModel.forwardsLoaded && (viewModel.forwardsHaveMore || viewModel.forwards.isEmpty))
			guard hasFooter else { return nil }
			return .forwards(.init(
				loading: viewModel.isLoadingForwards,
				loaded: viewModel.forwardsLoaded,
				haveMore: viewModel.forwardsHaveMore,
				empty: viewModel.forwards.isEmpty,
				failure: viewModel.forwardFailure,
				count: viewModel.forwardCount,
				hasKnownCount: viewModel.hasKnownForwardCount,
				reported: viewModel.forwardReportedTotal
			))
		case .likes:
			let loggedIn = AuthManager.shared.isLoggedIn
			let bannerOnly = viewModel.reactionsHaveUnclassifiedActions && !viewModel.reactionsHaveMore
				&& viewModel.likeCount <= 0 && (viewModel.reactionReportedTotal ?? 0) <= 0
			let hasFooter = !loggedIn
				|| viewModel.isLoadingReactions
				|| viewModel.reactionFailure != nil
				|| viewModel.reactionsNeedContinuation
				|| (viewModel.reactionsLoaded && viewModel.reactions.isEmpty && !bannerOnly)
			guard hasFooter else { return nil }
			return .likes(.init(
				loggedIn: loggedIn,
				loading: viewModel.isLoadingReactions,
				loaded: viewModel.reactionsLoaded,
				haveMore: viewModel.reactionsHaveMore,
				needCont: viewModel.reactionsNeedContinuation,
				unclassified: viewModel.reactionsHaveUnclassifiedActions,
				empty: viewModel.reactions.isEmpty,
				failure: viewModel.reactionFailure,
				count: viewModel.likeCount,
				hasKnownCount: viewModel.hasKnownLikeCount,
				reported: viewModel.reactionReportedTotal
			))
		}
	}

	private func makeCollectionActions(
		source: MomentDetailViewModel.CommentSourceReceipt?
	) -> MomentDetailCollectionActions {
		let model = viewModel
		let requestedID = dynamicId
		let lineage = viewModel.commentListLineage
		let thread = (viewModel.oid ?? 0, viewModel.commentType)
		return MomentDetailCollectionActions(
			onRefresh: { await refreshSelectedSection(); return false },
			onLoadMoreComments: {
				guard source != nil, viewModel.readyCommentSource == source,
					  lineage == viewModel.commentListLineage else { return }
				Task {
					guard viewModel.readyCommentSource == source,
						  lineage == viewModel.commentListLineage else { return }
					await viewModel.loadMoreComments()
				}
			},
			onLoadMoreForwards: { Task { await viewModel.loadMoreForwards() } },
			onLoadMoreReactions: {
				guard !viewModel.reactionsNeedContinuation else { return }
				Task { await viewModel.loadMoreReactions() }
			},
			onOpenPost: { id in
				if let orig = viewModel.item?.orig?.item, orig.idStr == id {
					MomentDetailSeedCache.seed(orig)
				}
				coordinator.navigate(to: .momentDetail(id))
			},
			onOpenProfile: { mid in
				if let author = viewModel.item?.modules?.moduleAuthor, author.mid == mid {
					UserSpaceSeedCache.seedProfile(mid: mid, name: author.name, face: author.face)
				} else if let origAuthor = viewModel.item?.orig?.item.modules?.moduleAuthor, origAuthor.mid == mid {
					UserSpaceSeedCache.seedProfile(mid: mid, name: origAuthor.name, face: origAuthor.face)
				}
				coordinator.navigate(to: .userSpace(mid))
			},
			onOpenVideo: { target in coordinator.navigateToVideo(target) },
			onOpenArticle: { cvid in coordinator.navigate(to: .articleReader(cvid)) },
			onOpenLiveRoom: { roomID in coordinator.navigate(to: .liveRoom(roomID)) },
			onImageTap: { page?.showPreview($0) },
			onToggleFollow: handleFollowTap,
			onScrolledPastAuthorChanged: { scrolledPast in
				page?.showAuthor(scrolledPast, animated: true)
			},
			onSelectSection: { target in
				page?.selectSection(target)
			},
			onSelectCommentSort: { sort in
				guard let source, viewModel.readyCommentSource == source else { return }
				Task {
					guard viewModel.readyCommentSource == source else { return }
					await viewModel.setCommentSort(sort)
				}
			},
			onRetryMoment: { Task { await model.load(dynamicId: requestedID) } },
			onOpenParticipant: { mid, user in
				UserSpaceSeedCache.seedProfile(mid: mid, name: user.name, face: user.face)
				coordinator.navigate(to: .userSpace(mid))
			},
			makeCommentRow: { comment in
				commentRow(comment, model: model, requestedID: requestedID, source: source, thread: thread)
			},
			makeFooterView: { footer in
				switch footer {
				case .comments: makeNativeCommentFooter(source: source, lineage: lineage)
				case .forwards(let state): forwardsFooter(state)
				case .likes(let state): likesFooter(state)
				}
			}
		)
	}

	private func makeNativeCommentFooter(
		source: MomentDetailViewModel.CommentSourceReceipt?, lineage: UUID?
	) -> UIView {
		if viewModel.commentsClosed { return CommentLoadFeedbackView.closed() }
		if viewModel.oid == nil {
			let label = UILabel()
			label.text = String(localized: "This post does not expose a comment thread.")
			label.font = .preferredFont(forTextStyle: .footnote)
			label.numberOfLines = 0
			label.adjustsFontForContentSizeCategory = true
			label.textColor = .secondaryLabel
			return label
		}
		return commentFeedback(source: source, lineage: lineage).makeView()
	}

	private func refreshSelectedSection() async {
		switch section {
		case .comments:
			await viewModel.refreshComments(from: viewModel.readyCommentSource)
		case .forwards:
			await viewModel.refreshForwards()
		case .likes:
			await viewModel.refreshReactions()
		}
	}

	private func isComposerSourceActive(
		model: MomentDetailViewModel,
		requestedID: String,
		source: MomentDetailViewModel.CommentSourceReceipt?
	) -> Bool {
		guard let source else { return false }
		return page?.isCurrent == true && viewModel === model
			&& dynamicId == requestedID
			&& model.commentSource(for: requestedID) == source
			&& !model.commentsClosed
			&& AuthManager.shared.isLoggedIn
			&& AuthManager.shared.sessionGeneration == composerState.commentSessionGeneration
	}

	private func commentRow(
		_ comment: CommentResult.CommentItem,
		model: MomentDetailViewModel,
		requestedID: String,
		source: MomentDetailViewModel.CommentSourceReceipt?,
		thread: (oid: Int, type: Int)
	) -> CommentRowView {
		CommentRowView(
			comment: comment,
			upMid: model.authorMid,
			onReply: { target in
				guard source != nil, model.readyCommentSource == source,
					  isComposerSourceActive(model: model, requestedID: requestedID, source: source) else { return }
				composerState.beginReply(target, model: model)
			},
			onViewThread: { root in
				openCommentThread(root, source: source, thread: thread)
			},
			onOpenReply: { root, rpid in
				openCommentThread(root, highlightRpid: rpid, source: source, thread: thread)
			},
			onImageTap: { item in
				openCommentImages(item, source: source)
			},
			onAvatarTap: { mid in
				guard source != nil, viewModel.readyCommentSource == source else { return }
				if Int(comment.member.mid) == mid {
					UserSpaceSeedCache.seedProfile(mid: mid, name: comment.member.uname, face: comment.member.avatar)
				}
				coordinator.navigate(to: .userSpace(mid))
			},
			onDelete: {
				guard source != nil, viewModel.readyCommentSource == source else { return }
				viewModel.removeComment(rpid: comment.rpid)
			}
		)
	}

	private func openCommentThread(
		_ root: CommentResult.CommentItem, highlightRpid: Int? = nil,
		source: MomentDetailViewModel.CommentSourceReceipt?, thread: (oid: Int, type: Int)
	) {
		guard source != nil, viewModel.readyCommentSource == source else { return }
		coordinator.contentLinks.cancel()
		composerState.collapse()
		coordinator.navigate(to: .commentThread(CommentThreadRouteTarget(
			oid: thread.oid,
			type: thread.type,
			upMid: viewModel.authorMid,
			highlightRpid: highlightRpid,
			root: root
		)))
	}

	private func openCommentImages(
		_ item: ImagePreviewItem, source: MomentDetailViewModel.CommentSourceReceipt?
	) {
		guard source != nil, viewModel.readyCommentSource == source else { return }
		page?.showPreview(item)
	}

	private func commentFeedback(
		source: MomentDetailViewModel.CommentSourceReceipt?, lineage: UUID?
	) -> CommentLoadFeedbackView {
		CommentLoadFeedbackView(
			feedback: viewModel.commentFeedback, isLoading: viewModel.isLoadingComments,
			isEmpty: viewModel.comments.isEmpty, retry: {
				Task {
					guard let activeSource = viewModel.readyCommentSource else { return }
					if viewModel.commentFeedback.failure == .pagination,
					   viewModel.commentListLineage != nil {
						await viewModel.loadMoreComments()
					} else {
						await viewModel.refreshComments(from: activeSource)
					}
				}
			}
		)
	}
}

@MainActor
final class MomentPrincipalTitleUIView: UIView {
	private let titleLabel = UILabel()
	private let authorButton = UIControl()
	private let avatarView = UIImageView()
	private let authorLabel = UILabel()

	private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
	private var authorMid: Int?
	private var hasAuthor = false
	private var showingAuthor = false
	private var onOpenAuthor: ((Int) -> Void)?
	private var lastRenderedAuthorKey: String?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		clipsToBounds = true

		titleLabel.text = String(localized: "Moment")
		titleLabel.font = .preferredFont(forTextStyle: .headline)
		titleLabel.textColor = .label
		titleLabel.textAlignment = .center
		titleLabel.numberOfLines = 1
		titleLabel.isUserInteractionEnabled = false
		titleLabel.translatesAutoresizingMaskIntoConstraints = false
		addSubview(titleLabel)

		authorButton.backgroundColor = .clear
		authorButton.alpha = 0
		authorButton.isUserInteractionEnabled = false
		authorButton.translatesAutoresizingMaskIntoConstraints = false
		authorButton.addTarget(self, action: #selector(handleAuthorTap), for: .touchUpInside)
		addSubview(authorButton)

		avatarView.contentMode = .scaleAspectFill
		avatarView.clipsToBounds = true
		avatarView.backgroundColor = .tertiarySystemFill
		avatarView.layer.cornerRadius = 11
		avatarView.layer.cornerCurve = .continuous
		avatarView.isUserInteractionEnabled = false
		avatarView.translatesAutoresizingMaskIntoConstraints = false
		authorButton.addSubview(avatarView)

		authorLabel.font = UIKitFeedFont.systemFont(
			textStyle: .subheadline,
			weight: .semibold,
			traitCollection: traitCollection
		)
		authorLabel.textColor = .label
		authorLabel.numberOfLines = 1
		authorLabel.lineBreakMode = .byTruncatingTail
		authorLabel.isUserInteractionEnabled = false
		authorLabel.translatesAutoresizingMaskIntoConstraints = false
		authorButton.addSubview(authorLabel)

		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: 30),

			titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
			titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
			titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
			titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

			authorButton.centerXAnchor.constraint(equalTo: centerXAnchor),
			authorButton.topAnchor.constraint(equalTo: topAnchor),
			authorButton.bottomAnchor.constraint(equalTo: bottomAnchor),
			authorButton.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
			authorButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

			avatarView.leadingAnchor.constraint(equalTo: authorButton.leadingAnchor),
			avatarView.centerYAnchor.constraint(equalTo: authorButton.centerYAnchor),
			avatarView.widthAnchor.constraint(equalToConstant: 22),
			avatarView.heightAnchor.constraint(equalToConstant: 22),

			authorLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 6),
			authorLabel.trailingAnchor.constraint(equalTo: authorButton.trailingAnchor),
			authorLabel.centerYAnchor.constraint(equalTo: authorButton.centerYAnchor),
			authorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
		])

		applyState(animated: false)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override var intrinsicContentSize: CGSize {
		let titleW = ceil(titleLabel.intrinsicContentSize.width)
		let authorW = hasAuthor ? (22 + 6 + min(180, ceil(authorLabel.intrinsicContentSize.width))) : 0
		return CGSize(width: max(titleW, authorW), height: 30)
	}

	func configure(
		authorMid: Int?,
		authorName: String?,
		authorFace: String?,
		showsAuthor: Bool,
		onOpenAuthor: @escaping (Int) -> Void
	) {
		self.authorMid = authorMid
		self.onOpenAuthor = onOpenAuthor
		let trimmed = authorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let key = "\(authorMid ?? 0)|\(trimmed)|\(authorFace ?? "")"
		if lastRenderedAuthorKey != key {
			lastRenderedAuthorKey = key
			hasAuthor = !trimmed.isEmpty
			authorLabel.text = trimmed
			authorButton.isHidden = !hasAuthor
			let scale = max(1, traitCollection.displayScale)
			if hasAuthor, let face = authorFace, !face.isEmpty {
				let req = UIKitCoverPipeline.avatarRequest(urlString: face, pointSize: 22, scale: scale)
				UIKitCoverPipeline.apply(to: avatarView, request: req, activeRequest: &activeAvatarRequest)
			} else {
				UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
			}
			invalidateIntrinsicContentSize()
		}
		setShowsAuthor(showsAuthor, animated: false)
	}

	func setShowsAuthor(_ next: Bool, animated: Bool) {
		let resolved = next && hasAuthor
		guard showingAuthor != resolved || !animated else { return }
		showingAuthor = resolved
		applyState(animated: animated)
	}

	private func applyState(animated: Bool) {
		let slide: CGFloat = UIAccessibility.isReduceMotionEnabled ? 0 : 10
		let updates = {
			self.titleLabel.alpha = self.showingAuthor ? 0 : 1
			self.titleLabel.transform = self.showingAuthor
				? CGAffineTransform(translationX: 0, y: -slide)
				: .identity
			self.authorButton.alpha = self.showingAuthor ? 1 : 0
			self.authorButton.transform = self.showingAuthor
				? .identity
				: CGAffineTransform(translationX: 0, y: slide)
		}
		authorButton.isUserInteractionEnabled = showingAuthor
		if animated && window != nil && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(
				withDuration: 0.2,
				delay: 0,
				options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction],
				animations: updates
			)
		} else {
			layer.removeAllAnimations()
			titleLabel.layer.removeAllAnimations()
			authorButton.layer.removeAllAnimations()
			updates()
		}
	}

	@objc private func handleAuthorTap() {
		if let authorMid, authorMid > 0 {
			onOpenAuthor?(authorMid)
		}
	}
}

@MainActor
@Observable
final class MomentCommentComposerState {
	struct Capture {
		let model: MomentDetailViewModel
		let requestedID: String
		let source: MomentDetailViewModel.CommentSourceReceipt?
		let context: CommentComposerUploadOwner.Context
	}

	var commentText = ""
	@ObservationIgnored var commentSelection: NSRange?
	var commentPictures: [ComposedPicture] = []
	var isExpanded = false
	var commentSubmission = CommentComposerSubmission()
	@ObservationIgnored let commentSessionGeneration = AuthManager.shared.sessionGeneration
	var replyTarget: CommentResult.CommentItem?
	@ObservationIgnored let commentFocus = CommentComposerFocus()

	var hasDraft: Bool {
		!commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			|| !commentPictures.isEmpty
			|| replyTarget != nil
	}

	func draftDidChange() {
		commentSubmission.draftDidChange()
	}

	func expandAndFocus() {
		isExpanded = true
		commentFocus.request()
	}

	func collapse() {
		isExpanded = false
		commentFocus.dismiss()
	}

	func beginReply(_ target: CommentResult.CommentItem, model: MomentDetailViewModel) {
		if replyTarget?.rpid != target.rpid {
			commentSubmission.draftDidChange()
			model.clearCommentSendError()
		}
		replyTarget = target
		isExpanded = true
		commentFocus.request()
	}
}


@MainActor
struct MomentDockConfiguration {
	let viewModel: MomentDetailViewModel
	let dynamicId: String
	let state: MomentCommentComposerState
	let onRepost: () -> Void
	let onLike: () -> Void
	let onRequireLogin: () -> Void
	let reduceMotion: Bool
	let reduceTransparency: Bool

	func render(in dock: MomentBottomDockView, style: UIUserInterfaceStyle) {
		let captured = currentCapture
		let loggedIn = AuthManager.shared.isLoggedIn
		let expanded = state.isExpanded && composerIsCurrent(captured)
		let prompt = MomentDockPrompt(loggedIn: loggedIn, canComment: viewModel.oid != nil && !viewModel.commentsClosed,
									  draft: state.commentText, hasPictures: !state.commentPictures.isEmpty,
									  replyName: state.replyTarget?.member.uname)
		let content = MomentBottomDockView.Content(
			prompt: prompt, forwards: viewModel.forwardCount, likes: viewModel.likeCount, liked: viewModel.liked,
			onInput: {
				guard AuthManager.shared.isLoggedIn else { onRequireLogin(); return }
				guard composerIsCurrent(captured) else { return }
				state.expandAndFocus()
			}, onRepost: onRepost, onLike: onLike
		)
		dock.apply(content, composer: configuration(for: captured), expanded: expanded,
				   style: style, reduceMotion: reduceMotion)
	}

	private func configuration(for captured: MomentCommentComposerState.Capture) -> CommentComposerPanelConfiguration {
		let current = { state.isExpanded && composerIsCurrent(captured) }
		let sending = state.commentSubmission.isSending
		return CommentComposerPanelConfiguration(
			text: state.commentText, pictures: state.commentPictures,
			placeholder: state.replyTarget.map { CommentComposerBar.replyPlaceholder(to: $0.member.uname) }
				?? String(localized: "Write a comment..."),
			replyBanner: state.replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
			isSending: sending, sendError: current() ? viewModel.commentSendError : nil,
			sendFeedback: nil, cooldownDeadline: nil, focusCommand: state.commentFocus.command,
			autoFocusOnAppear: current() && !sending, reduceTransparency: reduceTransparency,
			uploadScope: commentUploadScope(for: captured), isInteractionCurrent: current,
			savedSelection: state.commentSelection, readPictures: { state.commentPictures },
			onTextChange: { text in
				guard current(), text != state.commentText else { return }
				captured.model.clearCommentSendError()
				state.draftDidChange()
				state.commentText = text
			},
			onPicturesChange: { pictures in
				guard composerIsCurrent(captured), pictures != state.commentPictures else { return }
				captured.model.clearCommentSendError()
				state.draftDidChange()
				state.commentPictures = pictures
			},
			onSelectionChange: { if current() { state.commentSelection = $0 } },
			onCancelReply: {
				guard current() else { return }
				state.replyTarget = nil
				state.draftDidChange()
				captured.model.clearCommentSendError()
				if !state.hasDraft { state.collapse() }
			},
			onCollapse: { if current() { state.collapse() } },
			onSend: { if current() { sendComment(from: captured) } },
			onCheckDelivery: nil
		)
	}

	private var currentCapture: MomentCommentComposerState.Capture {
		MomentCommentComposerState.Capture(
			model: viewModel,
			requestedID: dynamicId,
			source: viewModel.commentSource(for: dynamicId),
			context: viewModel.commentComposerContext
		)
	}

	private func composerIsCurrent(_ captured: MomentCommentComposerState.Capture) -> Bool {
		guard let source = captured.source else { return false }
		return viewModel === captured.model && dynamicId == captured.requestedID
			&& captured.model.commentSource(for: captured.requestedID) == source
			&& captured.model.commentComposerContext == captured.context
			&& !captured.model.commentsClosed && AuthManager.shared.isLoggedIn
			&& AuthManager.shared.sessionGeneration == state.commentSessionGeneration
	}

	private func commentUploadScope(
		for captured: MomentCommentComposerState.Capture
	) -> CommentComposerUploadScope {
		CommentComposerUploadScope(
			owner: captured.model.commentUpload, context: captured.context,
			isCurrent: { composerIsCurrent(captured) },
			onAdmission: {
				captured.model.clearCommentSendError()
				state.draftDidChange()
			}
		)
	}

	private func sendComment(from captured: MomentCommentComposerState.Capture) {
		guard !Task.isCancelled, composerIsCurrent(captured),
			  !captured.model.commentUpload.isUploading, let source = captured.source else { return }
		let msg = state.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !msg.isEmpty || !state.commentPictures.isEmpty, let attempt = state.commentSubmission.begin() else { return }
		captured.model.clearCommentSendError()
		let target = state.replyTarget
		let pictures = state.commentPictures
		Task {
			defer { state.commentSubmission.finish(attempt) }
			guard !Task.isCancelled, composerIsCurrent(captured) else { return }
			let accepted = await captured.model.postComment(
				message: msg,
				root: target?.rpid,
				parent: target?.rpid,
				pictures: pictures,
				expectedSource: source
			)
			guard accepted, !Task.isCancelled, composerIsCurrent(captured),
				  state.commentSubmission.canApply(attempt) else { return }
			state.commentText = ""
			state.commentSelection = nil
			state.commentPictures = []
			state.replyTarget = nil
			state.draftDidChange()
			captured.model.commentDraftWasReplaced()
			state.collapse()
		}
	}
}

private extension MomentDetailContent {
	func forwardsFooter(_ state: MomentDetailSnapshotInput.ForwardsFooterState) -> UIView {
		if state.loading { return MomentInteractionFeedback.loading() }
		if let failure = state.failure {
			let message = failure == .pagination ? String(localized: "Couldn't load more reposts.")
				: String(localized: "Couldn't load reposts.")
			return MomentInteractionFeedback.failure(message) {
				Task {
					if failure == .pagination, viewModel.forwardsHaveMore {
						await viewModel.loadMoreForwards()
					} else {
						await viewModel.refreshForwards()
					}
				}
			}
		}
		if state.haveMore {
			return MomentInteractionFeedback.button("Load More Reposts") {
				Task { await viewModel.loadMoreForwards() }
			}
		}
		if state.count > 0 || (state.reported ?? 0) > 0 || (!state.hasKnownCount && state.reported == nil) {
			return MomentInteractionFeedback.unavailable(
				title: "Reposts Unavailable",
				message: String(localized: "No visible repost participants were returned."),
				systemImage: ContentActionKind.repost.symbol(),
				padding: 20,
				action: { Task { await viewModel.refreshForwards() } }
			)
		}
		return MomentInteractionFeedback.unavailable(title: "No reposts yet", systemImage: ContentActionKind.repost.symbol())
	}

	func likesFooter(_ state: MomentDetailSnapshotInput.LikesFooterState) -> UIView {
		if !state.loggedIn {
			return MomentInteractionFeedback.unavailable(
				title: "Sign In Required",
				message: String(localized: "Sign in to view likes."),
				systemImage: "person.crop.circle.badge.exclamationmark",
				actionTitle: "Sign In",
				action: { coordinator.presentLogin() }
			)
		}
		if state.loading { return MomentInteractionFeedback.loading() }
		if let failure = state.failure {
			let message = failure == .pagination ? String(localized: "Couldn't load more likes.")
				: String(localized: "Couldn't load likes.")
			return MomentInteractionFeedback.failure(message) {
				Task {
					if failure == .pagination {
						await viewModel.loadMoreReactions(
							continuing: viewModel.reactionsNeedContinuation
						)
					} else {
						await viewModel.refreshReactions()
					}
				}
			}
		}
		if state.needCont || state.haveMore {
			return MomentInteractionFeedback.button("Continue Loading") {
				Task { await viewModel.loadMoreReactions(continuing: state.needCont) }
			}
		}
		if state.unclassified {
			return MomentInteractionFeedback.button("Retry", padding: 16) {
				Task { await viewModel.refreshReactions() }
			}
		}
		if state.count > 0 || (state.reported ?? 0) > 0 || (!state.hasKnownCount && state.reported == nil) {
			return MomentInteractionFeedback.unavailable(
				title: "Likes Unavailable",
				message: String(localized: "No visible like participants were returned."),
				systemImage: "person.2",
				padding: 20,
				action: { Task { await viewModel.refreshReactions() } }
			)
		}
		return MomentInteractionFeedback.unavailable(title: "No likes yet", systemImage: ContentActionKind.like.symbol())
	}
}

import UIKit

struct MomentDetailSnapshotInput: Equatable {
	let dynamicID: String
	let commentContext: CommentContext
	let section: MomentDetailView.InteractionSection
	let stateFingerprint: StateFingerprint
	let cardFingerprint: CardFingerprint?
	let headerFingerprint: HeaderFingerprint
	let commentFingerprints: [UIKitCommentItemFingerprint]
	let forwardRows: [MomentForwardRow]
	let reactionRows: [MomentReactionRow]
	let footerFingerprint: FooterFingerprint?
	let showsReactionBanner: Bool
	let skeletonCount: Int
	let composerClearance: CGFloat

	struct StateFingerprint: Equatable, Hashable, Sendable {
		let isLoading: Bool
		let error: String?

		enum Feedback {
			case loading
			case failure(String)
		}

		var feedback: Feedback? {
			if isLoading { return .loading }
			return error.map(Feedback.failure)
		}
	}

	struct CommentContext: Hashable, Sendable {
		let author: Int?
		let lineage: UUID?
		let source: CommentComposerUploadOwner.SourceIdentity
		let isReady: Bool
	}

	struct CardFingerprint: Equatable, Sendable {
		let id: String
		let content: CardContent
		let liked: Bool
		let likeCount: Int
		let commentCount: Int?
		let forwardCount: Int?
		let isFollowingAuthor: Bool?
		let isFollowPending: Bool
		let isTogglingFollow: Bool
		let polls: [UIKitVoteCardView.Configuration]
	}

	// The seed and fetched detail can have identical IDs and counts but different render content.
	struct CardContent: Equatable, Sendable {
		private struct Source: Equatable, Sendable {
			let author: MomentParticipant
			let timestamp: Int?
			let articleCvid: Int?
			let text: [String?]
			let nodes: [DynamicRichTextNode]?
			let summaryNodes: [DynamicRichTextNode]?
			let images: [Image]
		}

		private struct Image: Equatable, Sendable {
			let url: String?
			let width: Int?
			let height: Int?
		}

		private var sources: [Source] = []

		init(_ item: DynamicFeedResult.DynamicItem) {
			var current: DynamicFeedResult.DynamicItem? = item
			while let post = current {
				let author = post.modules?.moduleAuthor
				let body = post.modules?.moduleDynamic
				let major = body?.major
				let archive = major?.archive
				let season = major?.ugcSeason
				let article = major?.article
				let pgc = major?.pgc
				let common = major?.common
				let text: [String?] = [
					post.id, post.type, author?.pubTime, author?.pubAction, author?.pubLocationText,
					body?.desc?.text, body?.additional?.type, major?.type, major?.opus?.title,
					major?.opus?.summary?.text, major?.liveRcmd?.content,
					archive?.aid, archive?.bvid, archive?.title, archive?.cover, archive?.desc,
					archive?.durationText, archive?.stat?.play, archive?.stat?.danmaku,
					season?.aid.map { String($0) }, season?.title, season?.cover, season?.desc,
					season?.durationText, season?.badge?.text,
					article?.title, article?.desc, article?.covers?.first, article?.label, article?.jumpUrl,
					pgc?.title, pgc?.cover, pgc?.resolvedURL?.absoluteString,
					common?.title, common?.cover, common?.desc, common?.label, common?.jumpUrl,
				]
				var images = (major?.draw?.items ?? []).map { Image(url: $0.src, width: $0.width, height: $0.height) }
				images += (major?.opus?.pics ?? []).map { Image(url: $0.url, width: $0.width, height: $0.height) }
				sources.append(Source(
					author: .init(mid: author?.mid, name: author?.name, face: author?.face),
					timestamp: author?.pubTs, articleCvid: post.articleCvid,
					text: text, nodes: body?.desc?.richTextNodes,
					summaryNodes: major?.opus?.summary?.richTextNodes, images: images
				))
				current = post.orig?.item
			}
		}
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
		let source: MomentDetailViewModel.CommentSourceReceipt?
		let lineage: UUID?
	}

	struct ForwardsFooterState: Equatable, Hashable, Sendable {
		let loading: Bool
		let loaded: Bool
		let haveMore: Bool
		let empty: Bool
		let failure: MomentDetailViewModel.InteractionLoadFailure?
		let count: Int
		let hasKnownCount: Bool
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
		let hasKnownCount: Bool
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
	let onRetryMoment: () -> Void
	let onOpenParticipant: (Int, MomentParticipant) -> Void
	let makeCommentRow: (CommentResult.CommentItem) -> CommentRowView
	let makeFooterView: @MainActor (MomentDetailSnapshotInput.FooterFingerprint) -> UIView
}

@MainActor
struct MomentDetailCollectionView {
	let input: MomentDetailSnapshotInput
	let item: DynamicFeedResult.DynamicItem?
	let comments: [CommentResult.CommentItem]
	let liked: Bool
	let likeCount: Int
	let followState: UIKitDynamicAuthorRowView.FollowState?
	let actions: MomentDetailCollectionActions
	var dock: MomentDockConfiguration? = nil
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
		private lazy var titleWidth = titleLabel.widthAnchor.constraint(equalToConstant: 40)
		var indicatorCenter: CGFloat { titleLabel.convert(titleLabel.bounds, to: self).midX }
		var idealWidth: CGFloat { titleWidth.constant + (countLabel.isHidden ? 0 : stack.spacing + ceil(countLabel.intrinsicContentSize.width)) }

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
				titleWidth,
				stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -2),
				heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
				stack.leadingAnchor.constraint(equalTo: leadingAnchor),
				stack.trailingAnchor.constraint(equalTo: trailingAnchor),
			])
			accessibilityTraits = .button
		}

		required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

		func configure(title: String, total: Int, isSelected: Bool, traits: UITraitCollection) {
			let titleFont = UIKitFeedFont.systemFont(
				textStyle: isSelected ? .title3 : .callout,
				weight: isSelected ? .bold : .medium,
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
			let activeFont = UIKitFeedFont.systemFont(textStyle: .title3, weight: .bold, traitCollection: traits)
			titleWidth.constant = ceil((title as NSString).size(withAttributes: [.font: activeFont]).width)
			titleLabel.textAlignment = .center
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

	private let divider = UIView()
	private let contentContainer = UIView()
	private let tabsStack = UIStackView()
	private let tabButtons: [TabButton] = MomentDetailView.InteractionSection.allCases.map { TabButton(section: $0) }
	private let indicatorView = UIView()
	private let sortControl = CommentSortControl(compactMenu: true)
	private let sectionMenu = UIButton(type: .system)
	private let selectionHaptic = UISelectionFeedbackGenerator()

	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!
	private var tabsToSort: NSLayoutConstraint!
	private var tabsToEdge: NSLayoutConstraint!
	private var menuToSort: NSLayoutConstraint!
	private var menuToEdge: NSLayoutConstraint!
	private let isCompanion: Bool
	private var measuredWidth: CGFloat = -1
	private var lastAppliedInset: CGFloat = -1
	private var lastFingerprint: MomentDetailSnapshotInput.HeaderFingerprint?
	private var onSelectSection: ((MomentDetailView.InteractionSection) -> Void)?
	private var onSelectCommentSort: ((CommentSort) -> Void)?

	override init(frame: CGRect) {
		isCompanion = false
		super.init(frame: frame)
		setup()
	}

	init(companionWidth: CGFloat) {
		isCompanion = true
		super.init(frame: CGRect(x: 0, y: 0, width: companionWidth, height: 49))
		setup()
	}

	private func setup() {
		backgroundColor = .clear
		if !isCompanion {
			let backdrop = UIView(frame: bounds)
			backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			backdrop.isUserInteractionEnabled = false
			backdrop.layer.backgroundColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
			backdrop.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitUserInterfaceLevel.self]) {
				(view: UIView, _) in
				view.layer.backgroundColor = UIColor.systemBackground.resolvedColor(with: view.traitCollection).cgColor
			}
			addSubview(backdrop)
		}
		divider.isUserInteractionEnabled = false
		divider.isHidden = isCompanion
		divider.backgroundColor = AppDivider.standard.color
		addSubview(divider)

		contentContainer.translatesAutoresizingMaskIntoConstraints = false
		contentContainer.backgroundColor = .clear
		addSubview(contentContainer)

		tabsStack.axis = .horizontal
		tabsStack.alignment = .fill
		tabsStack.spacing = 22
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

		sectionMenu.isHidden = true
		sectionMenu.showsMenuAsPrimaryAction = true
		sectionMenu.contentHorizontalAlignment = .leading
		sectionMenu.translatesAutoresizingMaskIntoConstraints = false
		contentContainer.addSubview(sectionMenu)

		leadingConstraint = contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: AppSpacing.l)
		trailingConstraint = contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -AppSpacing.l)
		tabsToSort = tabsStack.trailingAnchor.constraint(lessThanOrEqualTo: sortControl.leadingAnchor, constant: -8)
		tabsToEdge = tabsStack.trailingAnchor.constraint(lessThanOrEqualTo: contentContainer.trailingAnchor)
		menuToSort = sectionMenu.trailingAnchor.constraint(lessThanOrEqualTo: sortControl.leadingAnchor, constant: -8)
		menuToEdge = sectionMenu.trailingAnchor.constraint(lessThanOrEqualTo: contentContainer.trailingAnchor)

		NSLayoutConstraint.activate([
			leadingConstraint,
			trailingConstraint,
			contentContainer.topAnchor.constraint(equalTo: topAnchor, constant: isCompanion ? AppSpacing.m : 5),
			contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: isCompanion ? -AppSpacing.xs : -5),

			tabsStack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
			tabsStack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
			tabsStack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

			sectionMenu.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
			sectionMenu.topAnchor.constraint(equalTo: contentContainer.topAnchor),
			sectionMenu.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

			sortControl.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
			sortControl.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor, constant: isCompanion ? 0 : -2),
		])

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
		]) { (self: MomentDetailStickyHeaderView, _) in
			if let fp = self.lastFingerprint {
				self.renderTabs(fingerprint: fp, animated: false)
			}
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	var companionHeight: CGFloat {
		let isMenu = !sectionMenu.isHidden
		let selectorHeight = isMenu ? max(44, sectionMenu.intrinsicContentSize.height)
			: tabsStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
		let sortHeight = sortControl.isHidden ? 0 : sortControl.intrinsicContentSize.height
		return AppSpacing.m + ceil(max(selectorHeight, sortHeight)) + AppSpacing.xs + AppDivider.thickness(traitCollection)
	}

	func configure(
		fingerprint: MomentDetailSnapshotInput.HeaderFingerprint,
		horizontalInset: CGFloat,
		cinematic: Bool = false,
		onSelectSection: @escaping (MomentDetailView.InteractionSection) -> Void,
		onSelectCommentSort: @escaping (CommentSort) -> Void
	) {
		self.onSelectSection = onSelectSection
		self.onSelectCommentSort = onSelectCommentSort
		if abs(lastAppliedInset - horizontalInset) > 0.5 {
			measuredWidth = -1
			lastAppliedInset = horizontalInset
			leadingConstraint.constant = horizontalInset
			trailingConstraint.constant = -horizontalInset
		}
		let sectionChanged = lastFingerprint != nil && lastFingerprint?.section != fingerprint.section
		let needsRender = lastFingerprint != fingerprint
		lastFingerprint = fingerprint

		let showsSort = fingerprint.section == .comments && fingerprint.hasCommentSource
		sortControl.isHidden = !showsSort
		if showsSort {
			sortControl.update(fingerprint.commentSort, cinematic: cinematic) { [weak self] sort in
				self?.onSelectCommentSort?(sort)
			}
		}
		if needsRender {
			renderTabs(fingerprint: fingerprint, animated: sectionChanged)
		}
	}

	override func layoutSubviews() {
		if measuredWidth != bounds.width, let fingerprint = lastFingerprint {
			renderTabs(fingerprint: fingerprint, animated: false)
		}
		super.layoutSubviews()
		let line = AppDivider.thickness(traitCollection)
		divider.frame = CGRect(x: 0, y: bounds.height - line, width: bounds.width, height: line)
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
		measuredWidth = bounds.width
		let sortWidth = fingerprint.hasCommentSource ? sortControl.intrinsicContentSize.width + 8 : 0
		let room = bounds.width - 2 * lastAppliedInset - sortWidth
		let spare = room - tabButtons.reduce(CGFloat.zero) { $0 + $1.idealWidth }
		let menu = fingerprint.isAccessibilitySize || traits.preferredContentSizeCategory.isAccessibilityCategory
			|| (bounds.width > 0 && spare < 16)
		tabsStack.isHidden = menu
		tabsStack.spacing = min(22, max(8, floor(spare / 2)))
		indicatorView.isHidden = menu
		sectionMenu.isHidden = !menu
		if menu {
			var config = UIButton.Configuration.plain()
			config.title = tabButtons.first { $0.section == fingerprint.section }?.accessibilityLabel
			config.image = UIImage(systemName: "chevron.down")
			config.imagePlacement = .trailing
			config.imagePadding = AppSpacing.s
			config.contentInsets = .zero
			config.titleLineBreakMode = .byTruncatingTail
			sectionMenu.configuration = config
			sectionMenu.accessibilityLabel = String(localized: "Moment Interactions")
			sectionMenu.accessibilityValue = config.title
			sectionMenu.menu = UIMenu(children: tabButtons.map { button in
				let section = button.section
				return UIAction(title: button.accessibilityLabel ?? "",
								state: section == fingerprint.section ? .on : .off) { [weak self] _ in
					self?.select(section)
				}
			})
		}
		tabsToSort.isActive = !tabsStack.isHidden && !sortControl.isHidden
		tabsToEdge.isActive = !tabsStack.isHidden && sortControl.isHidden
		menuToSort.isActive = !sectionMenu.isHidden && !sortControl.isHidden
		menuToEdge.isActive = !sectionMenu.isHidden && sortControl.isHidden
		indicatorView.backgroundColor = .biliAccent
		contentContainer.layoutIfNeeded()
		positionIndicator(animated: animated && !UIAccessibility.isReduceMotionEnabled)
	}

	private func positionIndicator(animated: Bool) {
		guard let selected = lastFingerprint?.section,
			  let targetButton = tabButtons.first(where: { $0.section == selected }),
			  targetButton.bounds.width > 0 else { return }
		let frameInContainer = targetButton.convert(targetButton.bounds, to: contentContainer)
		let targetFrame = CGRect(
			x: (frameInContainer.minX + targetButton.indicatorCenter - 11).rounded(.toNearestOrAwayFromZero),
			y: contentContainer.bounds.height - 2.5,
			width: 22,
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
		select(sender.section)
	}

	private func select(_ section: MomentDetailView.InteractionSection) {
		guard lastFingerprint?.section != section else { return }
		selectionHaptic.selectionChanged()
		onSelectSection?(section)
	}

}

import Kingfisher
import Observation
import UIKit

@MainActor
private enum CommentOrnamentPreference {
	private static var cached: Bool?
	private static var observer: NSObjectProtocol?

	static var isEnabled: Bool {
		if let cached { return cached }
		let value = UserDefaults.standard.bool(forKey: "show_comment_ornaments")
		cached = value
		if observer == nil {
			observer = NotificationCenter.default.addObserver(
				forName: UserDefaults.didChangeNotification,
				object: UserDefaults.standard,
				queue: .main
			) { _ in
				MainActor.assumeIsolated {
					cached = UserDefaults.standard.bool(forKey: "show_comment_ornaments")
				}
			}
		}
		return value
	}
}

/// Callbacks are constructed by each surface so receipt and navigation checks
/// remain with their original owners.
@MainActor
struct CommentRowView {
	let comment: CommentResult.CommentItem
	var upMid: Int?
	var showsInlineReplies = true
	var bypassContentFilter = false
	var onReply: ((CommentResult.CommentItem) -> Void)?
	var onViewThread: ((CommentResult.CommentItem) -> Void)?
	var onOpenReply: ((CommentResult.CommentItem, Int) -> Void)?
	var onImageTap: ((ImagePreviewItem) -> Void)?
	var onAvatarTap: ((Int) -> Void)?
	var onDelete: (() -> Void)?
	static let defaultAvatarSize: CGFloat = 36
	var avatarSize: CGFloat = CommentRowView.defaultAvatarSize
	var inset: CGFloat = 0
	var showsPinned = true
	var isThreadReply = false
	var threadRootID: Int?

	var avatarSpacing: CGFloat { isThreadReply ? 10 : 12 }

	static func mediaItems(_ comment: CommentResult.CommentItem) -> [UIKitDynamicDrawGridView.MediaItem] {
		if let pictures = comment.content.pictures, !pictures.isEmpty {
			return pictures.compactMap { pic -> UIKitDynamicDrawGridView.MediaItem? in
				guard !pic.imgSrc.isEmpty, let url = URL(string: pic.imgSrc.httpsURL) else { return nil }
				var size: CGSize?
				if let w = pic.imgWidth, let h = pic.imgHeight, w > 0, h > 0 {
					size = CGSize(width: w, height: h)
				}
				return .init(url: url, pixelSize: size)
			}
		}
		return (comment.content.richText?.note?.images ?? []).compactMap { src in
			guard !src.isEmpty else { return nil }
			return URL(string: src.httpsURL).map { UIKitDynamicDrawGridView.MediaItem(url: $0) }
		}
	}

	static func subReplyFont(isRegularWidth: Bool) -> EmoteTextFont {
		.points(
			CommentMetrics.subReplyPointSize(isRegularWidth: isRegularWidth),
			relativeTo: AppTypeScale.style(.commentBody, isRegularWidth: isRegularWidth).uiTextStyle
		)
	}

	static func emoteMap(_ comment: CommentResult.CommentItem) -> [String: String] {
		comment.content.emoteURLs
	}
}

/// Interaction state kept outside the cells, so reuse and reconfiguration never lose expanded text or revealed collapses.
@MainActor
final class CommentRowInteractionState {
	private static let maxEntries = 512
	var panelActive = true

	private(set) var expandedMessageIDs: Set<Int> = []
	private(set) var revealedLocalIDs: Set<Int> = []
	private(set) var revealedAIIDs: Set<Int> = []
	private(set) var revealedPreviewIDs: Set<Int> = []

	func isMessageExpanded(_ rpid: Int) -> Bool { expandedMessageIDs.contains(rpid) }
	func markMessageExpanded(_ rpid: Int) { insert(rpid, into: &expandedMessageIDs) }

	func isLocalRevealed(_ rpid: Int) -> Bool { revealedLocalIDs.contains(rpid) }
	func setLocalRevealed(_ revealed: Bool, for rpid: Int) {
		if revealed { insert(rpid, into: &revealedLocalIDs) } else { revealedLocalIDs.remove(rpid) }
	}

	func isAIRevealed(_ rpid: Int) -> Bool { revealedAIIDs.contains(rpid) }
	func setAIRevealed(_ revealed: Bool, for rpid: Int) {
		if revealed { insert(rpid, into: &revealedAIIDs) } else { revealedAIIDs.remove(rpid) }
	}

	func isPreviewRevealed(_ rpid: Int) -> Bool { revealedPreviewIDs.contains(rpid) }
	func markPreviewRevealed(_ rpid: Int) { insert(rpid, into: &revealedPreviewIDs) }

	func reset() {
		expandedMessageIDs.removeAll(keepingCapacity: false)
		revealedLocalIDs.removeAll(keepingCapacity: false)
		revealedAIIDs.removeAll(keepingCapacity: false)
		revealedPreviewIDs.removeAll(keepingCapacity: false)
	}

	private func insert(_ id: Int, into set: inout Set<Int>) {
		if set.count >= Self.maxEntries {
			set.removeAll(keepingCapacity: true)
		}
		set.insert(id)
	}
}

@MainActor
struct NativeCommentCellConfiguration: UIContentConfiguration {
	let row: CommentRowView
	let openURL: (URL) -> Void
	let openProfile: (Int) -> Void
	var interactionState: CommentRowInteractionState = CommentRowInteractionState()
	// Copies of one configuration share their immutable payload and callbacks. An explicit
	// rebind (even for the same rpid) must deliver its new URL, menu and navigation handlers.
	private final class Binding {}
	private let binding = Binding()
	var highlighted = false
	var divider = false
	var dividerInset: CGFloat = 0
	var topInset: CGFloat = 0
	var bottomInset: CGFloat = 0
	var initialWidth: CGFloat? = nil

	func isSameBinding(as previous: Self) -> Bool {
		binding === previous.binding && interactionState === previous.interactionState
			&& highlighted == previous.highlighted && divider == previous.divider
			&& dividerInset == previous.dividerInset && topInset == previous.topInset
			&& bottomInset == previous.bottomInset && initialWidth == previous.initialWidth
	}

	func makeContentView() -> any UIView & UIContentView { NativeCommentRow(configuration: self) }
	nonisolated func updated(for state: any UIConfigurationState) -> Self { self }
}

@MainActor
private enum CommentSymbolCache {
	private struct Key: Hashable {
		let name: String
		let sizeTenths: Int
		let weightRaw: Int
	}

	private static var images: [Key: UIImage] = [:]

	static func image(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .medium) -> UIImage? {
		let key = Key(name: name, sizeTenths: Int((pointSize * 10).rounded()), weightRaw: weight.rawValue)
		if let cached = images[key] { return cached }
		let img = UIImage(
			systemName: name,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
		)
		if let img {
			if images.count >= 128 { images.removeAll(keepingCapacity: true) }
			images[key] = img
		}
		return img
	}
}

@MainActor
private final class CommentLiteActionButton: UIControl {
	private let rowStack = UIStackView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private var trailingSymbol: Bool
	private var tapHandler: (() -> Void)?

	private var topConstraint: NSLayoutConstraint!
	private var leadingConstraint: NSLayoutConstraint!
	private var bottomConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!

	private var lastSymbol: String?
	private var lastPointSizeTenths: Int = -1
	private var lastTitle: String?
	private var lastTint: UIColor?

	init(trailingSymbol: Bool = false, hugsContent: Bool = true) {
		self.trailingSymbol = trailingSymbol
		super.init(frame: .zero)
		isAccessibilityElement = true
		accessibilityTraits = .button
		setContentHuggingPriority(.required, for: .horizontal)
		setContentCompressionResistancePriority(.required, for: .horizontal)

		rowStack.axis = .horizontal
		rowStack.alignment = .center
		rowStack.spacing = trailingSymbol ? 3 : 5
		rowStack.isUserInteractionEnabled = false
		rowStack.translatesAutoresizingMaskIntoConstraints = false

		iconView.contentMode = .scaleAspectFit
		iconView.setContentHuggingPriority(.required, for: .horizontal)
		iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.setContentHuggingPriority(.required, for: .horizontal)
		titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		if trailingSymbol {
			rowStack.addArrangedSubview(titleLabel)
			rowStack.addArrangedSubview(iconView)
		} else {
			rowStack.addArrangedSubview(iconView)
			rowStack.addArrangedSubview(titleLabel)
		}
		addSubview(rowStack)

		let vPad: CGFloat = trailingSymbol ? 2 : 4
		topConstraint = rowStack.topAnchor.constraint(equalTo: topAnchor, constant: vPad)
		leadingConstraint = rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
		bottomConstraint = rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: trailingSymbol ? 0 : -vPad)
		trailingConstraint = hugsContent
			? rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 0)
			: rowStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: 0)
		NSLayoutConstraint.activate([topConstraint, leadingConstraint, bottomConstraint, trailingConstraint])

		addTarget(self, action: #selector(handleTap), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var isHighlighted: Bool {
		didSet {
			alpha = ContentActionStyle.opacity(enabled: isEnabled, highlighted: isHighlighted)
		}
	}

	@objc private func handleTap() {
		tapHandler?()
	}

	func configure(
		title: String?,
		symbol: String,
		font: UIFont,
		color: UIColor,
		horizontalPadding: CGFloat = 0,
		onTap: @escaping () -> Void
	) {
		tapHandler = onTap
		let symbolSize = trailingSymbol ? font.pointSize * 0.75 : font.pointSize
		let sizeTenths = Int((symbolSize * 10).rounded())
		if lastSymbol != symbol || lastPointSizeTenths != sizeTenths {
			lastSymbol = symbol
			lastPointSizeTenths = sizeTenths
			iconView.image = CommentSymbolCache.image(symbol, pointSize: symbolSize, weight: .medium)
		}
		if lastTitle != title {
			lastTitle = title
			titleLabel.text = title
			let hideTitle = (title == nil)
			if titleLabel.isHidden != hideTitle {
				titleLabel.isHidden = hideTitle
			}
		}
		if title != nil, titleLabel.font !== font {
			titleLabel.font = font
		}
		if lastTint !== color {
			lastTint = color
			iconView.tintColor = color
			titleLabel.textColor = color
		}
		let hPad = title == nil ? max(2, horizontalPadding) : horizontalPadding
		if leadingConstraint.constant != hPad {
			leadingConstraint.constant = hPad
			trailingConstraint.constant = -hPad
		}
	}
}

@MainActor
private final class CommentBadgePillView: UIView {
	private let label = UILabel()
	private let filled: Bool
	private var lastFontSizeTenths: Int = -1
	private var lastAccent: UIColor?
	private var lastStyle: UIUserInterfaceStyle = .unspecified

	init(text: String, filled: Bool) {
		self.filled = filled
		super.init(frame: .zero)
		layer.cornerRadius = AppRadius.badge
		layer.cornerCurve = .continuous
		setContentHuggingPriority(.required, for: .horizontal)
		setContentCompressionResistancePriority(.required, for: .horizontal)

		label.text = text
		label.lineBreakMode = .byTruncatingTail
		label.setContentHuggingPriority(.required, for: .horizontal)
		label.setContentCompressionResistancePriority(.required, for: .horizontal)
		label.translatesAutoresizingMaskIntoConstraints = false
		addSubview(label)

		let style: MediaBadgeStyle = filled ? .standard : .compact
		let hInset = style.horizontal
		NSLayoutConstraint.activate([
			label.topAnchor.constraint(equalTo: topAnchor, constant: style.vertical),
			label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -style.vertical),
			label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hInset),
			label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hInset),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func applyAppearance(baseFont: UIFont, accent: UIColor, traitCollection: UITraitCollection) {
		let sizeTenths = Int((baseFont.pointSize * 10).rounded())
		let style = traitCollection.userInterfaceStyle
		if lastFontSizeTenths != sizeTenths {
			lastFontSizeTenths = sizeTenths
			label.font = baseFont
		}
		if lastAccent != accent || lastStyle != style {
			lastAccent = accent
			lastStyle = style
			if filled {
				label.textColor = .white
				backgroundColor = .biliAccent
				layer.borderWidth = 0
				layer.borderColor = nil
			} else {
				label.textColor = accent
				backgroundColor = .clear
				layer.borderWidth = AppStroke.hairlineWidth
				layer.borderColor = accent.withAlphaComponent(0.6).resolvedColor(with: traitCollection).cgColor
			}
		}
	}
}

@MainActor
final class NativeCommentRow: UIView, UIContentView, UIContextMenuInteractionDelegate {
	private struct HeightCacheKey: Equatable {
		let message: UInt64
		let translation: UInt64
		let previews: [UInt64]
		let widthQuarterPt: Int
		let categoryRaw: String
		let sizeClassRaw: Int
		let verticalSizeClassRaw: Int
		let legibilityWeightRaw: Int
		let displayScale: Int
		let insetHalfPt: Int
		let topInsetHalfPt: Int
		let bottomInsetHalfPt: Int
		let avatarSizeHalfPt: Int
		let isThreadReply: Bool
		let showsInlineReplies: Bool
		let rcount: Int
		let isExpanded: Bool
		let isCollapsed: Bool
		let mediaCount: Int
		let firstMediaWidth: Int
		let firstMediaHeight: Int
		let jumpCardTitle: String?
		let hasPoll: Bool
		let hasNote: Bool
		let upLiked: Bool
		let shownReplyCount: Int
		let replyExtrasCount: Int
		let hasRareReplyExtras: Bool
		let showsAllReplies: Bool
		let subReplyAIBadgeMask: Int
		let hasAIButton: Bool
		let divider: Bool
	}

	// Keep only the last fit per comment. Rotating two bounded batches prevents both an
	// unbounded invalidation table and throwing away every recent fit at the capacity limit.
	private typealias HeightEntry = (key: HeightCacheKey, height: CGFloat)
	private static let maxHeightCacheBatch = 512
	private static var heightCache: [Int: HeightEntry] = [:]
	private static var previousHeights: [Int: HeightEntry] = [:]
	private static let heightMemoryWarning = NotificationCenter.default.addObserver(
		forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
	) { _ in
		Task { @MainActor in
			heightCache.removeAll()
			previousHeights.removeAll()
		}
	}
	private static let avatarPlaceholder = UIImage(systemName: "person.crop.circle.fill")
	private static let localizedUpLiked = String(localized: "Liked by UP")
	private static let localizedPinned = String(localized: "Pinned")
	private static let localizedMoreActions = String(localized: "More comment actions")
	private static let localizedReply = String(localized: "Reply")
	private static let localizedTranslate = String(localized: "Translate")
	private static let localizedShowOriginal = String(localized: "Show Original")
	private static let localizedTranslating = String(localized: "Translating…")
	private static let localizedTranslation = String(localized: "Translation")
	private static let localizedLike = ContentActionKind.like.title
	private static let localizedUnlike = String(localized: "Unlike")
	private static let localizedDislike = String(localized: "Dislike")
	private static let localizedRemoveDislike = String(localized: "Remove dislike")
	private static let localizedOneReply = String(localized: "1 reply")
	private static let localizedLocalFiltered = String(localized: "Locally filtered a comment, tap to view")
	private static let localizedSuspectedAIReply = String(localized: "Suspected AI reply collapsed")
	private static var resolvedVideoTitles: [VideoID: String] = [:]

	private var config: NativeCommentCellConfiguration
	private var needsRebind = false
	private var didPrepareForReuse = false
	var configuration: any UIContentConfiguration {
		get { config }
		set {
			guard let next = newValue as? NativeCommentCellConfiguration else { return }
			guard needsRebind || !next.isSameBinding(as: config) else { return }
			needsRebind = false
			let alreadyPrepared = didPrepareForReuse
			didPrepareForReuse = false
			let sameComment = next.row.comment.rpid == config.row.comment.rpid
			let wasHighlighted = config.highlighted
			if !sameComment {
				action = CommentActionState()
				if !alreadyPrepared {
					primaryMessage.prepareForReuse()
					translationMessage.prepareForReuse()
					mediaGrid.prepareForReuse()
					lastMediaColumnWidth = -1
					for preview in previewSlots {
						preview.prepareForReuse()
					}
					UIKitCoverPipeline.cancel(
						on: avatarImage,
						activeRequest: &avatarRequest,
						placeholderImage: Self.avatarPlaceholder
					)
					UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
					polls.removeAll(keepingCapacity: true)
					activeJumpCardTitle = nil
				}
			}
			config = next
			refresh(animateHighlightChange: sameComment && wasHighlighted != next.highlighted)
		}
	}

	private var action = CommentActionState()
	private var revealedLocal: Bool {
		get { config.interactionState.isLocalRevealed(comment.rpid) }
		set { config.interactionState.setLocalRevealed(newValue, for: comment.rpid) }
	}
	private var revealedAI: Bool {
		get { config.interactionState.isAIRevealed(comment.rpid) }
		set { config.interactionState.setAIRevealed(newValue, for: comment.rpid) }
	}
	private var observationGeneration = 0
	private var observationSuspendedForWindow = false
	private var replyRevisions: [Int: CommentAIFilterEngine.ReplyRevision] = [:]
	private var fittedSize: (width: CGFloat, size: CGSize)?
	private var polls: [Int: UIKitVoteCardView] = [:]
	private var videoPreviewTask: Task<Void, Never>?
	private var activeRefinementIDs: [Int] = []
	private var activeAssessment: CommentAIAssessment?
	private var activeJumpCardTitle: String?
	private var isCurrentlyCollapsed = false
	private var currentMediaCount = 0
	private var currentFirstMediaWidth = 0
	private var currentFirstMediaHeight = 0
	private var currentHasPoll = false
	private var currentHasNote = false
	private var currentShownReplyCount = 0
	private var currentHasRareReplyExtras = false
	private var currentShowsAllReplies = false
	private var currentSubReplyAIBadgeMask = 0
	private var translationRow: CommentTranslationStore.Row?
	private var autoTranslation: Task<Void, Never>?
	private var currentTranslationSignature = 0
	private var isRendering = false

	private let stack = UIStackView()
	private let collapsedButton = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
	private let bodyRow = UIStackView()
	private let avatar = UIButton(type: .system)
	private let avatarImage = UIImageView()
	private var avatarRequest: UIKitCoverPipeline.CoverRequest?
	private lazy var avatarWidth = avatar.widthAnchor.constraint(equalToConstant: row.avatarSize)
	private lazy var avatarHeight = avatar.heightAnchor.constraint(equalToConstant: row.avatarSize)

	private let columnContainer = UIView()
	private let mediaGrid = UIKitDynamicDrawGridView()
	private var columnVerticalConstraints: [NSLayoutConstraint] = []
	private var columnChains: [Int: [NSLayoutConstraint]] = [:]
	private var lastColumnLayoutSignature: Int = -1
	private let headerStack = UIStackView()
	private let authorRow = UIStackView()
	private let nameLabel = UILabel()
	private let upBadgeView = CommentBadgePillView(text: UPBadge.title, filled: true)
	private let pinnedBadgeView = CommentBadgePillView(text: NativeCommentRow.localizedPinned, filled: false)
	private let aiBadgeButton = CommentLiteActionButton(trailingSymbol: false)
	private let ornamentImageView = UIImageView()
	private var ornamentRequest: UIKitCoverPipeline.CoverRequest?
	private let moreButton = ContentActionButton(type: .custom)
	private let metaLabel = UILabel()

	private let primaryMessage = NativeCommentMessage(allowsExpansion: true)
	private let translationBox = UIStackView()
	private let translationHeader = UILabel()
	private let translationMessage = NativeCommentMessage(allowsExpansion: false)

	private let upLikedRow = UIStackView()
	private let upLikedTag = UIStackView()
	private let upLikedIcon = UIImageView()
	private let upLikedLabel = UILabel()

	private let extrasStack = UIStackView()
	private let reactionsRow = UIStackView()
	private let likeButton = CommentLiteActionButton(trailingSymbol: false)
	private let dislikeButton = CommentLiteActionButton(trailingSymbol: false)
	private let replyButton = CommentLiteActionButton(trailingSymbol: false)
	private let translateButton = CommentLiteActionButton(trailingSymbol: false)

	private let repliesBox = UIStackView()
	private var previewSlots: [NativeCommentMessage] = []
	private let repliesExtrasStack = UIStackView()
	private let allRepliesButton = CommentLiteActionButton(trailingSymbol: true, hugsContent: false)

	private let divider = UIView()
	private let highlight = UIView()
	private let highlightAccentBar = UIView()
	private let dividerInset: NSLayoutConstraint
	private let dividerHeight: NSLayoutConstraint

	private var lastAppliedAvatarSize: CGFloat = -1
	private var lastMediaColumnWidth: CGFloat = -1
	private struct TraitKey: Equatable {
		let category: UIContentSizeCategory
		let horizontal: UIUserInterfaceSizeClass
		let vertical: UIUserInterfaceSizeClass
		let style: UIUserInterfaceStyle
		let scale: Int
		let legibility: UILegibilityWeight
	}
	private var lastAppliedTraitKey: TraitKey?

	private var currentTraitKey: TraitKey {
		TraitKey(
			category: traitCollection.preferredContentSizeCategory,
			horizontal: traitCollection.horizontalSizeClass,
			vertical: traitCollection.verticalSizeClass,
			style: traitCollection.userInterfaceStyle,
			scale: Int(max(1, traitCollection.displayScale).rounded()),
			legibility: traitCollection.legibilityWeight
		)
	}

	private var row: CommentRowView { config.row }
	private var accent: UIColor { UIColor(.biliAccent) }
	private var comment: CommentResult.CommentItem { row.comment }

	init(configuration: NativeCommentCellConfiguration) {
		_ = Self.heightMemoryWarning
		config = configuration
		dividerInset = divider.leadingAnchor.constraint(equalTo: stack.leadingAnchor)
		dividerHeight = divider.heightAnchor.constraint(equalToConstant: 0)
		super.init(frame: .zero)
		accessibilityIdentifier = "comment.row"
		buildPersistentHierarchy()
		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitDisplayScale.self,
			UITraitLegibilityWeight.self,
		]) { (self: NativeCommentRow, previousTraits) in
			let nextKey = self.currentTraitKey
			guard self.lastAppliedTraitKey != nextKey else { return }
			// Only request a collection layout pass when traits actually change on an
			// already-mounted cell; initial .unspecified -> window traits resolve before sizing.
			let hadResolvedTraits = previousTraits.horizontalSizeClass != .unspecified
				&& previousTraits.preferredContentSizeCategory != .unspecified
			let affectsLayout = hadResolvedTraits && (
				previousTraits.horizontalSizeClass != self.traitCollection.horizontalSizeClass
					|| previousTraits.verticalSizeClass != self.traitCollection.verticalSizeClass
					|| previousTraits.preferredContentSizeCategory != self.traitCollection.preferredContentSizeCategory
					|| previousTraits.displayScale != self.traitCollection.displayScale
					|| previousTraits.legibilityWeight != self.traitCollection.legibilityWeight
			)
			self.refresh()
			if affectsLayout, self.window != nil {
				Self.invalidateCachedHeights(for: self.comment.rpid)
				self.invalidateFittedSize()
			}
		}
		refresh()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	deinit {
		videoPreviewTask?.cancel()
	}

	private func buildPersistentHierarchy() {
		stack.axis = .vertical
		// The feed already accounts for safe areas when it measures the cell.
		// A moving window edge must not narrow text after the height is cached.
		stack.insetsLayoutMarginsFromSafeArea = false
		stack.isLayoutMarginsRelativeArrangement = true
		stack.translatesAutoresizingMaskIntoConstraints = false

		divider.backgroundColor = AppDivider.subtle.color
		divider.translatesAutoresizingMaskIntoConstraints = false

		highlight.accessibilityIdentifier = "comment.highlight"
		highlight.isUserInteractionEnabled = false
		highlight.clipsToBounds = true
		highlight.layer.cornerRadius = AppRadius.card
		highlight.layer.cornerCurve = .continuous
		highlight.layer.borderWidth = AppStroke.hairlineWidth
		highlightAccentBar.isUserInteractionEnabled = false
		highlight.addSubview(highlightAccentBar)

		addSubview(highlight)
		addSubview(stack)
		addSubview(divider)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: divider.topAnchor),
			dividerInset, dividerHeight,
			divider.trailingAnchor.constraint(equalTo: trailingAnchor),
			divider.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		styleInset(collapsedButton)
		collapsedButton.isHidden = true
		stack.addArrangedSubview(collapsedButton)

		configureAvatarView()

		nameLabel.lineBreakMode = .byTruncatingTail
		nameLabel.textColor = .label
		nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		upBadgeView.isHidden = true
		pinnedBadgeView.isHidden = true
		aiBadgeButton.isHidden = true

		ornamentImageView.contentMode = .scaleAspectFit
		ornamentImageView.backgroundColor = .clear
		ornamentImageView.isHidden = true
		ornamentImageView.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			ornamentImageView.widthAnchor.constraint(equalToConstant: 80),
			ornamentImageView.heightAnchor.constraint(equalToConstant: 24),
		])

		moreButton.setImage(NavigationButtonStyle.moreImage, for: .normal)
		moreButton.tintColor = .secondaryLabel
		moreButton.accessibilityLabel = Self.localizedMoreActions
		moreButton.showsMenuAsPrimaryAction = true
		moreButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
			guard let self else { return complete([]) }
			complete(self.menu().children)
		}])
		moreButton.setContentHuggingPriority(.required, for: .horizontal)
		moreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
		moreButton.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			moreButton.widthAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
			moreButton.heightAnchor.constraint(equalToConstant: NavigationButtonStyle.hitSize),
		])

		let authorSpacer = UIView()
		authorSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		authorSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
		authorRow.axis = .horizontal
		authorRow.alignment = .center
		authorRow.spacing = 6
		authorRow.addArrangedSubview(nameLabel)
		authorRow.addArrangedSubview(upBadgeView)
		authorRow.addArrangedSubview(pinnedBadgeView)
		authorRow.addArrangedSubview(aiBadgeButton)
		authorRow.addArrangedSubview(authorSpacer)
		authorRow.addArrangedSubview(ornamentImageView)

		metaLabel.lineBreakMode = .byTruncatingTail
		metaLabel.textColor = .secondaryLabel

		let authorDetails = UIStackView(arrangedSubviews: [authorRow, metaLabel])
		authorDetails.axis = .vertical
		authorDetails.spacing = 2
		headerStack.axis = .horizontal
		headerStack.alignment = .center
		headerStack.spacing = AppSpacing.micro
		headerStack.addArrangedSubview(authorDetails)
		headerStack.addArrangedSubview(moreButton)

		primaryMessage.addInteraction(UIContextMenuInteraction(delegate: self))
		primaryMessage.onExpand = { [weak self] in
			guard let self else { return }
			self.config.interactionState.markMessageExpanded(self.comment.rpid)
			Self.invalidateCachedHeights(for: self.comment.rpid)
			self.invalidateFittedSize()
		}
		primaryMessage.onHeightChange = { [weak self] in
			guard let self, !self.isRendering, self.window != nil else { return }
			Self.invalidateCachedHeights(for: self.comment.rpid)
			self.invalidateFittedSize()
		}

		// Official translation, shown beneath the original in bilingual mode.
		translationHeader.numberOfLines = 1
		translationHeader.adjustsFontForContentSizeCategory = true
		translationMessage.onHeightChange = primaryMessage.onHeightChange
		translationBox.axis = .vertical
		translationBox.spacing = 4
		translationBox.insetsLayoutMarginsFromSafeArea = false
		translationBox.isLayoutMarginsRelativeArrangement = true
		translationBox.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
		translationBox.accessibilityIdentifier = "comment.translation"
		styleInset(translationBox)
		translationBox.addArrangedSubview(translationHeader)
		translationBox.addArrangedSubview(translationMessage)
		translationBox.isHidden = true

		upLikedLabel.text = Self.localizedUpLiked
		upLikedIcon.contentMode = .scaleAspectFit
		upLikedTag.axis = .horizontal
		upLikedTag.alignment = .center
		upLikedTag.spacing = MediaBadgeStyle.spacing
		upLikedTag.insetsLayoutMarginsFromSafeArea = false
		upLikedTag.isLayoutMarginsRelativeArrangement = true
		let badge = MediaBadgeStyle.standard
		upLikedTag.directionalLayoutMargins = .init(top: badge.vertical, leading: badge.horizontal,
													bottom: badge.vertical, trailing: badge.horizontal)
		upLikedTag.layer.cornerRadius = AppRadius.badge
		upLikedTag.layer.cornerCurve = .continuous
		upLikedTag.addArrangedSubview(upLikedIcon)
		upLikedTag.addArrangedSubview(upLikedLabel)
		upLikedRow.axis = .horizontal
		upLikedRow.addArrangedSubview(upLikedTag)
		upLikedRow.addArrangedSubview(UIView())
		upLikedRow.isHidden = true

		extrasStack.axis = .vertical
		extrasStack.spacing = 4
		extrasStack.isHidden = true

		let reactionsSpacer = UIView()
		reactionsSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		reactionsSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
		reactionsRow.axis = .horizontal
		reactionsRow.alignment = .center
		reactionsRow.spacing = 20
		reactionsRow.addArrangedSubview(likeButton)
		reactionsRow.addArrangedSubview(dislikeButton)
		reactionsRow.addArrangedSubview(replyButton)
		translateButton.accessibilityIdentifier = "comment.translate"
		translateButton.isHidden = true
		reactionsRow.addArrangedSubview(translateButton)
		reactionsRow.addArrangedSubview(reactionsSpacer)

		// Grow the reusable preview pool only when a comment actually shows replies.
		repliesBox.axis = .vertical
		repliesBox.spacing = 7
		repliesBox.insetsLayoutMarginsFromSafeArea = false
		repliesBox.isLayoutMarginsRelativeArrangement = true
		repliesBox.directionalLayoutMargins = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
		styleInset(repliesBox)
		repliesExtrasStack.axis = .vertical
		repliesExtrasStack.spacing = 5
		repliesExtrasStack.isHidden = true
		repliesBox.addArrangedSubview(repliesExtrasStack)
		allRepliesButton.accessibilityIdentifier = "comment.allReplies"
		allRepliesButton.isHidden = true
		repliesBox.addArrangedSubview(allRepliesButton)
		repliesBox.isHidden = true

		// Explicit constraints instead of UIStackView: with hidden arranged items, mediaGrid's top jumped to a negative Y.
		mediaGrid.isHidden = true
		let columnSlots: [UIView] = [
			headerStack, primaryMessage, translationBox, upLikedRow, extrasStack, mediaGrid, reactionsRow, repliesBox,
		]
		for slot in columnSlots {
			slot.translatesAutoresizingMaskIntoConstraints = false
			columnContainer.addSubview(slot)
			NSLayoutConstraint.activate([
				slot.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
				slot.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
			])
		}
		updateColumnVerticalLayout(defaultSpacing: 4)

		bodyRow.axis = .horizontal
		bodyRow.alignment = .top
		bodyRow.spacing = 12
		bodyRow.addArrangedSubview(avatar)
		bodyRow.addArrangedSubview(columnContainer)

		stack.addArrangedSubview(bodyRow)
	}

	private func updateColumnVerticalLayout(defaultSpacing: CGFloat) {
		let showTranslation = !translationBox.isHidden
		let showUpLiked = !upLikedRow.isHidden
		let showExtras = !extrasStack.isHidden
		let showMedia = !mediaGrid.isHidden
		let showReplies = !repliesBox.isHidden
		let spacingKey = Int((defaultSpacing * 2).rounded())
		let signature = (spacingKey << 5)
			| (showUpLiked ? 1 : 0)
			| (showExtras ? 2 : 0)
			| (showMedia ? 4 : 0)
			| (showReplies ? 8 : 0)
			| (showTranslation ? 16 : 0)
		guard signature != lastColumnLayoutSignature else { return }
		lastColumnLayoutSignature = signature

		if !columnVerticalConstraints.isEmpty {
			NSLayoutConstraint.deactivate(columnVerticalConstraints)
		}
		if let existing = columnChains[signature] {
			columnVerticalConstraints = existing
			NSLayoutConstraint.activate(existing)
			return
		}
		columnVerticalConstraints = []

		var visible: [UIView] = [headerStack, primaryMessage]
		if showTranslation { visible.append(translationBox) }
		if showUpLiked { visible.append(upLikedRow) }
		if showExtras { visible.append(extrasStack) }
		if showMedia { visible.append(mediaGrid) }
		visible.append(reactionsRow)
		if showReplies { visible.append(repliesBox) }

		if let first = visible.first {
			columnVerticalConstraints.append(first.topAnchor.constraint(equalTo: columnContainer.topAnchor))
		}
		for index in 1..<visible.count {
			let previous = visible[index - 1]
			let current = visible[index]
			let spacing: CGFloat = if previous === headerStack {
				6
			} else if previous === primaryMessage || previous === translationBox {
				8
			} else if previous === reactionsRow {
				8
			} else {
				defaultSpacing
			}
			columnVerticalConstraints.append(
				current.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: spacing)
			)
		}
		if let last = visible.last {
			columnVerticalConstraints.append(last.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor))
		}

		// Pin hidden optional slots to top only (never bottom) so they stay out of the height chain.
		let optionalSlots: [UIView] = [translationBox, upLikedRow, extrasStack, mediaGrid, repliesBox]
		for slot in optionalSlots where slot.isHidden {
			columnVerticalConstraints.append(slot.topAnchor.constraint(equalTo: columnContainer.topAnchor))
		}

		columnChains[signature] = columnVerticalConstraints
		NSLayoutConstraint.activate(columnVerticalConstraints)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		updateVisibility()
	}

	func updateVisibility() {
		if window == nil || !config.interactionState.panelActive {
			observationGeneration &+= 1
			observationSuspendedForWindow = true
			autoTranslation?.cancel()
			autoTranslation = nil
			videoPreviewTask?.cancel()
			videoPreviewTask = nil
		} else {
			if observationSuspendedForWindow {
				observationSuspendedForWindow = false
				if !needsRebind { refresh() }
			}
			scheduleTranslation()
		}
		syncRefinement()
		if config.interactionState.panelActive { presentPendingReportResult() }
	}

	private func scheduleTranslation() {
		autoTranslation?.cancel()
		autoTranslation = nil
		guard window != nil, config.interactionState.panelActive,
			  CommentTranslationStore.shared.wantsAutomaticTranslation(comment) else { return }
		let id = comment.rpid
		autoTranslation = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
			guard let self, window != nil, config.interactionState.panelActive, !needsRebind, comment.rpid == id else { return }
			CommentTranslationStore.shared.requestAutomaticTranslation(comment)
		}
	}

	private func syncRefinement() {
		let engine = CommentAIFilterEngine.shared
		guard engine.isEnabled else {
			if !activeRefinementIDs.isEmpty {
				for id in activeRefinementIDs { engine.cancelRefinement(for: id) }
				activeRefinementIDs.removeAll(keepingCapacity: true)
			}
			return
		}
		var targets: [CommentResult.CommentItem] = []
		if window != nil && config.interactionState.panelActive {
			targets.append(comment)
			if row.showsInlineReplies, comment.rcount > 0, let replies = comment.replies {
				targets.append(contentsOf: replies.prefix(3))
			}
		}
		let nextIDs = targets.map(\.rpid)
		guard nextIDs != activeRefinementIDs else { return }
		let nextSet = Set(nextIDs)
		let previousSet = Set(activeRefinementIDs)
		for oldID in activeRefinementIDs where !nextSet.contains(oldID) {
			engine.cancelRefinement(for: oldID)
		}
		activeRefinementIDs = nextIDs
		for target in targets where !previousSet.contains(target.rpid) {
			engine.requestRefinementIfNeeded(for: target, upMid: row.upMid)
		}
	}

	private func refresh(animateHighlightChange: Bool = false) {
		guard config.interactionState.panelActive || !observationSuspendedForWindow else { return }
		translationRow = CommentTranslationStore.shared.row(for: comment.rpid)
		syncRefinement()
		let engine = CommentAIFilterEngine.shared
		if engine.isEnabled {
			var revisions = [comment.rpid: engine.revision(for: comment.rpid)]
			if row.showsInlineReplies, comment.rcount > 0 {
				for reply in comment.replies ?? [] {
					revisions[reply.rpid] = engine.revision(for: reply.rpid)
				}
			}
			replyRevisions = revisions
		} else if !replyRevisions.isEmpty {
			replyRevisions.removeAll(keepingCapacity: true)
		}
		observationGeneration += 1
		let generation = observationGeneration
		withObservationTracking {
			render(animateHighlightChange: animateHighlightChange)
		} onChange: { [weak self] in
			Task { @MainActor [weak self] in
				guard let self, observationGeneration == generation else { return }
				let oldCollapsed = self.isCurrentlyCollapsed
				let oldMediaCount = self.currentMediaCount
				let oldHasPoll = self.currentHasPoll
				let oldHasNote = self.currentHasNote
				let oldShownReplies = self.currentShownReplyCount
				let oldHasRareExtras = self.currentHasRareReplyExtras
				let oldShowsAllReplies = self.currentShowsAllReplies
				let oldSubReplyAIMask = self.currentSubReplyAIBadgeMask
				let oldHasAI = self.activeAssessment != nil
				let oldReplyExtrasCount = self.repliesExtrasStack.arrangedSubviews.count
				let oldTranslation = self.currentTranslationSignature
				self.refresh()
				if oldCollapsed != self.isCurrentlyCollapsed
					|| oldMediaCount != self.currentMediaCount
					|| oldHasPoll != self.currentHasPoll
					|| oldHasNote != self.currentHasNote
					|| oldShownReplies != self.currentShownReplyCount
					|| oldHasRareExtras != self.currentHasRareReplyExtras
					|| oldShowsAllReplies != self.currentShowsAllReplies
					|| oldSubReplyAIMask != self.currentSubReplyAIBadgeMask
					|| oldHasAI != (self.activeAssessment != nil)
					|| oldReplyExtrasCount != self.repliesExtrasStack.arrangedSubviews.count
					|| oldTranslation != self.currentTranslationSignature {
					Self.invalidateCachedHeights(for: self.comment.rpid)
					self.invalidateFittedSize()
				}
			}
		}
	}

	private func render(animateHighlightChange: Bool = false) {
		isRendering = true
		defer { isRendering = false }
		lastAppliedTraitKey = currentTraitKey
		fittedSize = nil
		videoPreviewTask?.cancel()
		videoPreviewTask = nil

		let decision = CommentDisplayPipeline.decision(
			for: comment,
			upMid: row.upMid,
			bypassContentFilter: row.bypassContentFilter,
			revision: replyRevisions[comment.rpid]
		)
		let assessment: CommentAIAssessment?
		let matchesAI: Bool
		let isLocal: Bool
		switch decision {
		case .hidden:
			assessment = nil
			matchesAI = false
			isLocal = !row.bypassContentFilter
				&& LocalContentFilterStore.shared.matchComment(mid: comment.mid, content: comment.content.displayMessage) != nil
		case .collapsedLocal:
			assessment = nil
			matchesAI = false
			isLocal = true
		case .collapsedAI(let a):
			assessment = a
			matchesAI = true
			isLocal = false
		case .visible(let a, let showsAIBadge):
			assessment = a
			matchesAI = showsAIBadge
			isLocal = false
		}
		let engine = CommentAIFilterEngine.shared

		let margins = NSDirectionalEdgeInsets(
			top: config.topInset + row.inset,
			leading: row.inset,
			bottom: config.bottomInset + row.inset,
			trailing: row.inset
		)
		if stack.directionalLayoutMargins != margins {
			stack.directionalLayoutMargins = margins
		}
		let targetDividerHeight: CGFloat = config.divider ? AppDivider.thickness(traitCollection) : 0
		if dividerHeight.constant != targetDividerHeight {
			dividerHeight.constant = targetDividerHeight
		}
		if dividerInset.constant != config.dividerInset {
			dividerInset.constant = config.dividerInset
		}
		applyHighlightAppearance(highlighted: config.highlighted, animated: animateHighlightChange)

		let actionFont = roleFont(.commentAction, weight: .medium)
		let currentAccent = accent

		if isLocal && !revealedLocal {
			isCurrentlyCollapsed = true
			if !bodyRow.isHidden { bodyRow.isHidden = true }
			if collapsedButton.isHidden { collapsedButton.isHidden = false }
			collapsedButton.configure(
				title: Self.localizedLocalFiltered,
				symbol: "eye.slash",
				font: actionFont,
				color: currentAccent,
				horizontalPadding: 8
			) { [weak self] in
				guard let self else { return }
				self.revealedLocal = true
				Self.invalidateCachedHeights(for: self.comment.rpid)
				self.refresh()
				self.invalidateFittedSize()
			}
			clearMediaAndPreviewsForCollapse()
			presentPendingReportResult()
			return
		}

		if matchesAI, engine.config.mode == .autoCollapse, !revealedAI, let assessment {
			isCurrentlyCollapsed = true
			if !bodyRow.isHidden { bodyRow.isHidden = true }
			if collapsedButton.isHidden { collapsedButton.isHidden = false }
			collapsedButton.configure(
				title: String(localized: "Collapsed suspected AI comment (\(assessment.score)%)"),
				symbol: "sparkles",
				font: actionFont,
				color: currentAccent,
				horizontalPadding: 8
			) { [weak self] in
				guard let self else { return }
				self.revealedAI = true
				Self.invalidateCachedHeights(for: self.comment.rpid)
				self.refresh()
				self.invalidateFittedSize()
			}
			clearMediaAndPreviewsForCollapse()
			presentPendingReportResult()
			return
		}

		isCurrentlyCollapsed = false
		if !collapsedButton.isHidden { collapsedButton.isHidden = true }
		if bodyRow.isHidden { bodyRow.isHidden = false }

		configureCommentBody(ai: matchesAI ? assessment : nil, accent: currentAccent, actionFont: actionFont)
		presentPendingReportResult()
	}

	private func clearMediaAndPreviewsForCollapse() {
		primaryMessage.prepareForReuse()
		translationMessage.prepareForReuse()
		if !translationBox.isHidden { translationBox.isHidden = true }
		currentTranslationSignature = 0
		mediaGrid.prepareForReuse()
		lastMediaColumnWidth = -1
		if !mediaGrid.isHidden { mediaGrid.isHidden = true }
		for slot in previewSlots {
			slot.prepareForReuse()
			if !slot.isHidden { slot.isHidden = true }
		}
		UIKitCoverPipeline.cancel(on: avatarImage, activeRequest: &avatarRequest)
		UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
		if !ornamentImageView.isHidden { ornamentImageView.isHidden = true }
		activeAssessment = nil
		currentMediaCount = 0
		currentFirstMediaWidth = 0
		currentFirstMediaHeight = 0
		currentHasPoll = false
		currentHasNote = false
		currentShownReplyCount = 0
		currentHasRareReplyExtras = false
		currentShowsAllReplies = false
		currentSubReplyAIBadgeMask = 0
	}

	private func presentPendingReportResult() {
		guard window != nil, let message = action.reportResult,
			  action.blockResultSource.map({ $0 == BlocklistManager.AccountSource.capture() }) ?? true else { return }
		let sourceAction = action
		scheduleMainRunloopTurn { [weak self] in
			guard let self, window != nil, config.interactionState.panelActive,
				  action === sourceAction, action.reportResult == message,
				  action.blockResultSource.map({ $0 == BlocklistManager.AccountSource.capture() }) ?? true else { return }
			action.reportResult = nil
			showMessage(message)
		}
	}

	private func configureAvatarView() {
		avatarImage.tintColor = .tertiaryLabel
		avatarImage.isUserInteractionEnabled = false
		avatarImage.translatesAutoresizingMaskIntoConstraints = false
		avatar.addSubview(avatarImage)
		NSLayoutConstraint.activate([
			avatarWidth, avatarHeight,
			avatarImage.leadingAnchor.constraint(equalTo: avatar.leadingAnchor),
			avatarImage.topAnchor.constraint(equalTo: avatar.topAnchor),
			avatarImage.trailingAnchor.constraint(equalTo: avatar.trailingAnchor),
			avatarImage.bottomAnchor.constraint(equalTo: avatar.bottomAnchor),
		])
		avatar.addAction(UIAction { [weak self] _ in
			guard let self, comment.mid > 0 else { return }
			(row.onAvatarTap ?? config.openProfile)(comment.mid)
		}, for: .touchUpInside)
	}

	private func configureCommentBody(ai: CommentAIAssessment?, accent: UIColor, actionFont: UIFont) {
		let size = row.avatarSize
		if lastAppliedAvatarSize != size {
			lastAppliedAvatarSize = size
			avatarWidth.constant = size
			avatarHeight.constant = size
			avatarImage.layer.cornerRadius = size / 2
		}
		avatar.accessibilityLabel = comment.member.uname
		UIKitCoverPipeline.apply(
			to: avatarImage,
			request: UIKitCoverPipeline.avatarRequest(
				urlString: comment.member.avatar.httpsURL,
				pointSize: size,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
			),
			activeRequest: &avatarRequest,
			placeholderImage: Self.avatarPlaceholder,
			setsDefaultBackground: false
		)
		avatarImage.backgroundColor = .clear

		let targetSpacing = row.avatarSpacing
		if bodyRow.spacing != targetSpacing { bodyRow.spacing = targetSpacing }
		let colSpacing: CGFloat = row.isThreadReply ? 5 : 4

		configureAuthorHeader(ai: ai, accent: accent, actionFont: actionFont)

		let translation = CommentTranslationStore.shared
		let translated = translation.display(for: comment)
		let replaces = translation.displayMode == .replace
		primaryMessage.configure(
			comment,
			prefix: nil,
			lineLimit: 6,
			isExpanded: config.interactionState.isMessageExpanded(comment.rpid),
			bodyOverride: replaces ? translated.text : nil,
			openURL: config.openURL
		) { [weak self] in
			guard let self else { return }
			row.onReply?(comment)
		}
		configureTranslation(replaces ? nil : translated.text, accent: accent)
		var signature = Hasher()
		signature.combine(translated)
		signature.combine(replaces)
		currentTranslationSignature = signature.finalize()
		if translation.wantsAutomaticTranslation(comment) { scheduleTranslation() }

		let showUpLiked = comment.upAction?.like == true
		if upLikedRow.isHidden != !showUpLiked {
			upLikedRow.isHidden = !showUpLiked
		}
		if showUpLiked {
			let tagFont = roleFont(.overlayBadge, weight: .semibold)
			if upLikedLabel.font !== tagFont { upLikedLabel.font = tagFont }
			upLikedLabel.textColor = accent
			upLikedIcon.image = CommentSymbolCache.image(ContentActionKind.like.symbol(active: true), pointSize: tagFont.pointSize * 0.85, weight: .medium)
			upLikedIcon.tintColor = accent
			upLikedTag.backgroundColor = accent.withAlphaComponent(0.12)
		}

		configureDynamicExtras(accent: accent, actionFont: actionFont)

		let media = CommentRowView.mediaItems(comment)
		currentMediaCount = media.count
		if let firstSize = media.first?.pixelSize, firstSize.width.isFinite, firstSize.height.isFinite {
			currentFirstMediaWidth = Int(exactly: firstSize.width.rounded()) ?? 0
			currentFirstMediaHeight = Int(exactly: firstSize.height.rounded()) ?? 0
		} else {
			currentFirstMediaWidth = 0
			currentFirstMediaHeight = 0
		}
		if !media.isEmpty {
			if mediaGrid.isHidden { mediaGrid.isHidden = false }
			mediaGrid.onImageTap = row.onImageTap
			let resolvedTotalWidth: CGFloat = if window != nil, bounds.width > 120 {
				bounds.width
			} else if let initial = config.initialWidth, initial > 1 {
				initial
			} else {
				bounds.width
			}
			let mediaColW = columnWidth(total: resolvedTotalWidth)
			mediaGrid.configure(
				items: media,
				availableWidth: mediaColW,
				maxWidth: CommentMediaMetrics.maxWidth,
				commentLayout: true
			)
			lastMediaColumnWidth = resolvedTotalWidth > 1 ? mediaColW : -1
		} else {
			mediaGrid.prepareForReuse()
			lastMediaColumnWidth = -1
			if !mediaGrid.isHidden { mediaGrid.isHidden = true }
		}

		configureReactions(accent: accent, actionFont: actionFont)

		configureReplies(accent: accent)

		updateColumnVerticalLayout(defaultSpacing: colSpacing)
	}

	private func configureAuthorHeader(ai: CommentAIAssessment?, accent: UIColor, actionFont: UIFont) {
		let traits = traitCollection
		let authorFont = roleFont(.commentAuthor, weight: .semibold)
		if nameLabel.font !== authorFont { nameLabel.font = authorFont }
		if nameLabel.text != comment.member.uname { nameLabel.text = comment.member.uname }

		let showUP = comment.mid == row.upMid
		if upBadgeView.isHidden != !showUP { upBadgeView.isHidden = !showUP }
		if showUP {
			upBadgeView.applyAppearance(baseFont: UPBadge.font(traits: traits, compact: false), accent: accent, traitCollection: traits)
		}

		let showPinned = row.showsPinned && comment.isPinned
		if pinnedBadgeView.isHidden != !showPinned { pinnedBadgeView.isHidden = !showPinned }
		if showPinned {
			pinnedBadgeView.applyAppearance(baseFont: roleFont(.overlayBadge, weight: .bold), accent: accent, traitCollection: traits)
		}

		activeAssessment = ai
		let showAI = ai != nil
		if aiBadgeButton.isHidden != !showAI { aiBadgeButton.isHidden = !showAI }
		if let ai {
			aiBadgeButton.configure(
				title: "\(ai.score)%",
				symbol: "sparkles",
				font: actionFont,
				color: accent,
				horizontalPadding: 4
			) { [weak self] in
				guard let self, let current = self.activeAssessment else { return }
				self.showAssessment(current)
			}
		}

		if let rawImage = comment.member.userSailing?.cardbg?.image,
		   !rawImage.isEmpty,
		   CommentOrnamentPreference.isEnabled {
			let request = UIKitCoverPipeline.request(
				urlString: rawImage.httpsURL,
				drawnBox: CGSize(width: 80, height: 24),
				displayMode: .entire,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
			)
			UIKitCoverPipeline.apply(
				to: ornamentImageView,
				request: request,
				activeRequest: &ornamentRequest,
				setsDefaultBackground: false
			)
			ornamentImageView.backgroundColor = .clear
			if ornamentImageView.isHidden { ornamentImageView.isHidden = false }
		} else {
			if ornamentRequest != nil {
				UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
			}
			if !ornamentImageView.isHidden { ornamentImageView.isHidden = true }
		}

		let metaFont = roleFont(.commentMeta)
		if metaLabel.font !== metaFont { metaLabel.font = metaFont }
		let timeStr = FormatUtils.timeAgo(from: comment.ctime)
		let metadata: String
		if let ip = comment.ipLocation, !ip.isEmpty {
			metadata = "\(timeStr)  \(ip)"
		} else {
			metadata = timeStr
		}
		if metaLabel.text != metadata { metaLabel.text = metadata }
	}

	private func configureDynamicExtras(accent: UIColor, actionFont: UIFont) {
		if !extrasStack.arrangedSubviews.isEmpty {
			for view in extrasStack.arrangedSubviews {
				extrasStack.removeArrangedSubview(view)
				view.removeFromSuperview()
			}
		}
		var addedAny = false

		if let poll = pollView(for: comment) {
			extrasStack.addArrangedSubview(poll)
			currentHasPoll = true
			addedAny = true
		} else {
			currentHasPoll = false
		}

		if let note = comment.content.richText?.note,
		   let url = note.clickUrl.flatMap(URL.init(string:)) {
			let title = [String(localized: "View Full Note"), note.lastMtimeText].compactMap { $0 }.joined(separator: " / ")
			let noteButton = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
			styleInset(noteButton)
			noteButton.configure(
				title: title,
				symbol: "note.text",
				font: actionFont,
				color: accent,
				horizontalPadding: 8
			) { [weak self] in
				self?.config.openURL(url)
			}
			extrasStack.addArrangedSubview(noteButton)
			currentHasNote = true
			addedAny = true
		} else {
			currentHasNote = false
		}

		if addVideoTitle(to: extrasStack) {
			addedAny = true
		}

		if extrasStack.isHidden != !addedAny {
			extrasStack.isHidden = !addedAny
		}
	}

	private func configureReactions(accent: UIColor, actionFont: UIFont) {
		let state = action.currentReaction(for: comment)
		let neutralColor = UIColor.label.withAlphaComponent(0.68)
		let countFont = UIKitFeedFont.font(for: .commentAction, weight: .medium, monospacedDigit: true, traitCollection: traitCollection)

		likeButton.configure(
			title: FormatUtils.viewCount(state.likeCount),
			symbol: ContentActionKind.like.symbol(active: state.liked),
			font: countFont,
			color: state.liked ? accent : neutralColor
		) { [weak self] in
			guard let self else { return }
			self.action.toggleLike(for: self.comment)
		}
		likeButton.accessibilityLabel = state.liked ? Self.localizedUnlike : Self.localizedLike
		likeButton.accessibilityValue = String(state.likeCount)

		dislikeButton.configure(
			title: nil,
			symbol: state.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
			font: actionFont,
			color: state.disliked ? accent : neutralColor
		) { [weak self] in
			guard let self else { return }
			self.action.toggleHate(for: self.comment)
		}
		dislikeButton.accessibilityLabel = state.disliked ? Self.localizedRemoveDislike : Self.localizedDislike

		let hasReply = row.onReply != nil
		if replyButton.isHidden != !hasReply { replyButton.isHidden = !hasReply }
		if hasReply {
			replyButton.configure(
				title: nil,
				symbol: "bubble.right",
				font: actionFont,
				color: neutralColor
			) { [weak self] in
				guard let self else { return }
				self.row.onReply?(self.comment)
			}
			replyButton.accessibilityLabel = Self.localizedReply
		}

		let translation = CommentTranslationStore.shared
		let offersTranslation = translation.offersButton(for: comment)
		if translateButton.isHidden != !offersTranslation { translateButton.isHidden = !offersTranslation }
		if offersTranslation {
			let display = translation.display(for: comment)
			let active = display != .original
			translateButton.configure(
				title: nil,
				symbol: "translate",
				font: actionFont,
				color: active ? accent : neutralColor
			) { [weak self] in
				guard let self else { return }
				CommentTranslationStore.shared.toggle(self.comment)
			}
			translateButton.isEnabled = display != .loading
			translateButton.accessibilityLabel = switch display {
			case .original: Self.localizedTranslate
			case .loading: Self.localizedTranslating
			case .translated: Self.localizedShowOriginal
			}
		}
	}

	private func configureTranslation(_ text: String?, accent: UIColor) {
		guard let text else {
			if !translationBox.isHidden {
				translationBox.isHidden = true
				translationMessage.prepareForReuse()
			}
			return
		}
		if translationBox.isHidden { translationBox.isHidden = false }
		let headerFont = roleFont(.overlayBadge, weight: .semibold)
		if translationHeader.font !== headerFont { translationHeader.font = headerFont }
		translationHeader.textColor = accent
		translationHeader.text = Self.localizedTranslation
		translationMessage.configure(
			comment,
			prefix: nil,
			lineLimit: 0,
			bodyOverride: text,
			openURL: config.openURL
		) { [weak self] in
			guard let self else { return }
			row.onReply?(comment)
		}
	}

	private func previewSlot(at index: Int) -> NativeCommentMessage {
		if index < previewSlots.count { return previewSlots[index] }
		let slot = NativeCommentMessage(allowsExpansion: false)
		slot.onHeightChange = { [weak self] in
			guard let self, !isRendering, window != nil else { return }
			Self.invalidateCachedHeights(for: comment.rpid)
			invalidateFittedSize()
		}
		// Insert before the extras and the "all replies" control.
		repliesBox.insertArrangedSubview(slot, at: previewSlots.count)
		previewSlots.append(slot)
		return slot
	}

	private func configureReplies(accent: UIColor) {
		guard row.showsInlineReplies, comment.rcount > 0 else {
			if !repliesBox.isHidden { repliesBox.isHidden = true }
			for slot in previewSlots where !slot.isHidden {
				slot.prepareForReuse()
				slot.isHidden = true
			}
			if !repliesExtrasStack.arrangedSubviews.isEmpty {
				for v in repliesExtrasStack.arrangedSubviews {
					repliesExtrasStack.removeArrangedSubview(v)
					v.removeFromSuperview()
				}
			}
			if !repliesExtrasStack.isHidden { repliesExtrasStack.isHidden = true }
			if !allRepliesButton.isHidden { allRepliesButton.isHidden = true }
			currentShownReplyCount = 0
			currentHasRareReplyExtras = false
			currentShowsAllReplies = false
			currentSubReplyAIBadgeMask = 0
			return
		}

		let engine = CommentAIFilterEngine.shared
		let aiEnabled = engine.isEnabled
		let entries = CommentInlineRepliesSection.replyPreviews(for: comment, upMid: row.upMid) {
			aiEnabled ? self.replyRevisions[$0] : nil
		}
		if !polls.isEmpty {
			polls = polls.filter { entry in entry.key == comment.rpid || entries.contains { $0.rpid == entry.key } }
		}

		if !repliesExtrasStack.arrangedSubviews.isEmpty {
			for v in repliesExtrasStack.arrangedSubviews {
				repliesExtrasStack.removeArrangedSubview(v)
				v.removeFromSuperview()
			}
		}

		let actionFont = roleFont(.commentAction, weight: .medium)
		var usedPreviewCount = 0
		var hasRareExtras = false
		var subReplyAIMask = 0

		for reply in entries {
			let replyDecision = CommentDisplayPipeline.decision(
				for: reply,
				upMid: row.upMid,
				revision: replyRevisions[reply.rpid]
			)
			switch replyDecision {
			case .hidden:
				continue
			case .collapsedLocal where !config.interactionState.isPreviewRevealed(reply.rpid):
				let btn = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
				btn.configure(title: Self.localizedLocalFiltered, symbol: "eye.slash", font: actionFont, color: accent, horizontalPadding: 4) { [weak self] in
					guard let self else { return }
					self.config.interactionState.markPreviewRevealed(reply.rpid)
					Self.invalidateCachedHeights(for: self.comment.rpid)
					self.refresh()
					self.invalidateFittedSize()
				}
				repliesExtrasStack.addArrangedSubview(btn)
				hasRareExtras = true
			case .collapsedAI:
				let btn = CommentLiteActionButton(trailingSymbol: false, hugsContent: false)
				btn.configure(title: Self.localizedSuspectedAIReply, symbol: "sparkles", font: actionFont, color: accent, horizontalPadding: 4) { [weak self] in
					self?.openReply(reply.rpid)
				}
				repliesExtrasStack.addArrangedSubview(btn)
				hasRareExtras = true
			case .collapsedLocal, .visible:
				let showsSubReplyAI: Bool
				if case .visible(_, let badge) = replyDecision {
					showsSubReplyAI = badge
				} else {
					showsSubReplyAI = false
				}
				let slotIndex = usedPreviewCount
				let slot = previewSlot(at: slotIndex)
				usedPreviewCount += 1
				if showsSubReplyAI { subReplyAIMask |= (1 << slotIndex) }
				let prefix = NativeCommentMessage.AuthorPrefix(
					name: reply.member.uname,
					isUP: reply.mid == row.upMid,
					showsAI: showsSubReplyAI
				)
				slot.configure(reply, prefix: prefix, lineLimit: 2, openURL: config.openURL) { [weak self] in
					self?.openReply(reply.rpid)
				}
				if slot.isHidden { slot.isHidden = false }
				if let poll = pollView(for: reply) {
					repliesExtrasStack.addArrangedSubview(poll)
					hasRareExtras = true
				}
			}
		}

		for idx in usedPreviewCount..<previewSlots.count {
			let slot = previewSlots[idx]
			if !slot.isHidden {
				slot.prepareForReuse()
				slot.isHidden = true
			}
		}

		if repliesExtrasStack.isHidden != !hasRareExtras {
			repliesExtrasStack.isHidden = !hasRareExtras
		}

		let showsAll = row.onViewThread != nil
		if allRepliesButton.isHidden != !showsAll {
			allRepliesButton.isHidden = !showsAll
		}
		if showsAll {
			let count = comment.rcount
			let labelText = count == 1 ? Self.localizedOneReply : String(localized: "\(count) replies")
			let semiboldFont = roleFont(.commentAction, weight: .semibold)
			allRepliesButton.accessibilityLabel = labelText
			allRepliesButton.configure(
				title: labelText,
				symbol: "chevron.right",
				font: semiboldFont,
				color: accent
			) { [weak self] in
				guard let self else { return }
				self.row.onViewThread?(self.comment)
			}
		}

		let hasContent = usedPreviewCount > 0 || hasRareExtras || showsAll
		currentShownReplyCount = usedPreviewCount
		currentHasRareReplyExtras = hasRareExtras
		currentShowsAllReplies = showsAll
		currentSubReplyAIBadgeMask = subReplyAIMask
		if repliesBox.isHidden != !hasContent {
			repliesBox.isHidden = !hasContent
		}
	}

	private func pollView(for item: CommentResult.CommentItem) -> UIKitVoteCardView? {
		guard let configuration = item.pollConfiguration else {
			polls[item.rpid] = nil
			return nil
		}
		let poll = polls[item.rpid] ?? UIKitVoteCardView()
		poll.accessibilityIdentifier = "comment.poll"
		poll.configure(configuration)
		let rowRpid = comment.rpid
		poll.onHeightChange = { [weak self] in
			guard let self, self.comment.rpid == rowRpid else { return }
			Self.invalidateCachedHeights(for: rowRpid)
			self.invalidateFittedSize()
		}
		polls[item.rpid] = poll
		return poll
	}

	private func openReply(_ rpid: Int) {
		if let open = row.onOpenReply { open(comment, rpid) }
		else { row.onViewThread?(comment) }
	}

	@discardableResult
	private func addVideoTitle(to column: UIStackView) -> Bool {
		let source = comment.content.displayMessage
		guard case .resolved(let target, _) = BiliLinkResolver.resolve(text: source),
			  case .video(let id) = target,
			  let url = CommentVideoTitleChip.canonicalURL(for: id) else {
			activeJumpCardTitle = nil
			return false
		}

		if let cachedTitle = Self.resolvedVideoTitles[id] {
			activeJumpCardTitle = cachedTitle
			column.addArrangedSubview(makeVideoJumpCard(title: cachedTitle, url: url))
			return true
		}

		activeJumpCardTitle = nil
		let placeholder = makeVideoJumpCard(title: "", url: url)
		placeholder.isHidden = true
		column.addArrangedSubview(placeholder)
		let rpid = comment.rpid
		videoPreviewTask = Task { @MainActor [weak self, weak placeholder] in
			guard let title = await BiliVideoTitleCache.shared.title(for: id),
				  !Task.isCancelled,
				  let self,
				  self.comment.rpid == rpid,
				  let placeholder else { return }
			Self.resolvedVideoTitles[id] = title
			if Self.resolvedVideoTitles.count > 256 {
				Self.resolvedVideoTitles.removeAll(keepingCapacity: true)
				Self.resolvedVideoTitles[id] = title
			}
			self.activeJumpCardTitle = title
			placeholder.updateTitle(title)
			placeholder.isHidden = false
			Self.invalidateCachedHeights(for: rpid)
			self.invalidateFittedSize()
		}
		return true
	}

	private func makeVideoJumpCard(title: String, url: URL) -> CommentJumpCardButton {
		CommentJumpCardButton(
			title: title,
			symbol: "play.rectangle.fill",
			accent: accent,
			traitCollection: traitCollection
		) { [weak self] in
			self?.config.openURL(url)
		}
	}

	private func applyHighlightAppearance(highlighted: Bool, animated: Bool) {
		if highlighted || !highlight.isHidden {
			let isDark = traitCollection.userInterfaceStyle == .dark
			highlight.backgroundColor = accent.withAlphaComponent(isDark ? 0.16 : 0.10)
			highlight.layer.borderColor = accent.withAlphaComponent(isDark ? 0.32 : 0.22)
				.resolvedColor(with: traitCollection).cgColor
			highlightAccentBar.backgroundColor = accent.withAlphaComponent(0.88)
		}

		highlight.layer.removeAllAnimations()
		if !animated || UIAccessibility.isReduceMotionEnabled {
			if highlight.isHidden != !highlighted { highlight.isHidden = !highlighted }
			let targetAlpha: CGFloat = highlighted ? 1 : 0
			if highlight.alpha != targetAlpha { highlight.alpha = targetAlpha }
			return
		}
		if highlighted {
			highlight.isHidden = false
			highlight.alpha = 0
			UIView.animate(
				withDuration: 0.22,
				delay: 0,
				options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
			) {
				self.highlight.alpha = 1
			}
		} else {
			guard !highlight.isHidden else { return }
			UIView.animate(
				withDuration: 0.45,
				delay: 0,
				options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]
			) {
				self.highlight.alpha = 0
			} completion: { [weak self] finished in
				guard let self, finished, !self.config.highlighted else { return }
				self.highlight.isHidden = true
			}
		}
	}

	private func invalidateCollectionViewLayoutIfNeeded() {
		var enclosingCell: UICollectionViewCell?
		var view: UIView? = superview
		while let current = view {
			if enclosingCell == nil, let cell = current as? UICollectionViewCell {
				enclosingCell = cell
			}
			if let collectionView = current as? UICollectionView {
				guard collectionView.window != nil else { return }
				if !(collectionView.delegate is CommentRowRelayoutHost) {
					enclosingCell?.invalidateIntrinsicContentSize()
				}
				CommentRowRelayout.schedule(collectionView, cell: enclosingCell)
				return
			}
			view = current.superview
		}
	}

	private static func invalidateCachedHeights(for rpid: Int) {
		heightCache.removeValue(forKey: rpid)
		previousHeights.removeValue(forKey: rpid)
	}

	private func heightCacheKey(for width: CGFloat) -> HeightCacheKey? {
		guard traitCollection.preferredContentSizeCategory != .unspecified,
			  traitCollection.horizontalSizeClass != .unspecified else {
			return nil
		}
		return HeightCacheKey(
			message: primaryMessage.layoutID,
			translation: translationBox.isHidden ? 0 : translationMessage.layoutID,
			previews: currentShownReplyCount > 0 ? previewSlots.prefix(currentShownReplyCount).map(\.layoutID) : [],
			widthQuarterPt: Int((width * 4).rounded()),
			categoryRaw: traitCollection.preferredContentSizeCategory.rawValue,
			sizeClassRaw: traitCollection.horizontalSizeClass.rawValue,
			verticalSizeClassRaw: traitCollection.verticalSizeClass.rawValue,
			legibilityWeightRaw: traitCollection.legibilityWeight.rawValue,
			displayScale: Int(max(1, traitCollection.displayScale).rounded()),
			insetHalfPt: Int((row.inset * 2).rounded()),
			topInsetHalfPt: Int((config.topInset * 2).rounded()),
			bottomInsetHalfPt: Int((config.bottomInset * 2).rounded()),
			avatarSizeHalfPt: Int((row.avatarSize * 2).rounded()),
			isThreadReply: row.isThreadReply,
			showsInlineReplies: row.showsInlineReplies,
			rcount: comment.rcount,
			isExpanded: primaryMessage.isExpanded,
			isCollapsed: isCurrentlyCollapsed,
			mediaCount: currentMediaCount,
			firstMediaWidth: currentFirstMediaWidth,
			firstMediaHeight: currentFirstMediaHeight,
			jumpCardTitle: activeJumpCardTitle,
			hasPoll: currentHasPoll,
			hasNote: currentHasNote,
			upLiked: comment.upAction?.like == true,
			shownReplyCount: currentShownReplyCount,
			replyExtrasCount: repliesExtrasStack.arrangedSubviews.count,
			hasRareReplyExtras: currentHasRareReplyExtras,
			showsAllReplies: currentShowsAllReplies,
			subReplyAIBadgeMask: currentSubReplyAIBadgeMask,
			hasAIButton: activeAssessment != nil,
			divider: config.divider
		)
	}

	private func updateMediaWidthIfNeeded(_ colW: CGFloat) {
		guard !mediaGrid.isHidden, abs(colW - lastMediaColumnWidth) > 0.5 else { return }
		lastMediaColumnWidth = colW
		mediaGrid.updateAvailableWidth(colW)
	}

	override func layoutSubviews() {
		if bounds.width > 1, !mediaGrid.isHidden {
			updateMediaWidthIfNeeded(columnWidth(total: bounds.width))
		}
		super.layoutSubviews()
		guard !highlight.isHidden else { return }
		let contentFrame = stack.bounds.inset(
			by: UIEdgeInsets(top: config.topInset, left: 0, bottom: config.bottomInset, right: 0)
		)
		let converted = stack.convert(contentFrame, to: self)
		let frame: CGRect
		if row.inset > 0 {
			frame = converted
		} else {
			let leftOutset: CGFloat = 12
			let rightOutset: CGFloat = 10
			let topOutset: CGFloat = config.topInset > 0 ? min(8, config.topInset - 1) : 7
			let bottomOutset: CGFloat = config.bottomInset > 0 ? min(8, config.bottomInset - 2) : 7
			frame = CGRect(
				x: converted.minX - leftOutset,
				y: converted.minY - topOutset,
				width: max(0, converted.width + leftOutset + rightOutset),
				height: max(0, converted.height + topOutset + bottomOutset)
			)
		}
		highlight.frame = frame
		highlightAccentBar.frame = CGRect(
			x: 0,
			y: 0,
			width: 3,
			height: max(0, frame.height)
		)
	}

	func prepareMediaForReuse() {
		if !activeRefinementIDs.isEmpty {
			for id in activeRefinementIDs { CommentAIFilterEngine.shared.cancelRefinement(for: id) }
			activeRefinementIDs.removeAll(keepingCapacity: true)
		}
		translationRow = nil
		autoTranslation?.cancel()
		autoTranslation = nil
		needsRebind = true
		didPrepareForReuse = true
		observationGeneration &+= 1
		observationSuspendedForWindow = false
		videoPreviewTask?.cancel()
		videoPreviewTask = nil
		fittedSize = nil
		activeJumpCardTitle = nil
		polls.values.forEach { $0.prepareForReuse() }
		polls.removeAll(keepingCapacity: true)
		primaryMessage.prepareForReuse()
		translationMessage.prepareForReuse()
		mediaGrid.prepareForReuse()
		lastMediaColumnWidth = -1
		for preview in previewSlots {
			preview.prepareForReuse()
		}
		UIKitCoverPipeline.cancel(
			on: avatarImage,
			activeRequest: &avatarRequest,
			placeholderImage: Self.avatarPlaceholder
		)
		UIKitCoverPipeline.cancel(on: ornamentImageView, activeRequest: &ornamentRequest)
	}

	func fittedSize(for width: CGFloat) -> CGSize {
		if let fittedSize, abs(fittedSize.width - width) <= 0.25 {
			updateMediaWidthIfNeeded(columnWidth(total: width))
			return fittedSize.size
		}
		let bypassHeightCache = currentHasPoll || !polls.isEmpty
		let key = bypassHeightCache ? nil : heightCacheKey(for: width)
		let id = comment.rpid
		if let key, let cached = Self.heightCache[id] ?? Self.previousHeights[id], cached.key == key {
			let colW = columnWidth(total: width)
			updateMediaWidthIfNeeded(colW)
			if !isCurrentlyCollapsed {
				primaryMessage.prepareForFitting(width: colW)
				if !translationBox.isHidden { translationMessage.prepareForFitting(width: max(1, colW - 24)) }
				if !repliesBox.isHidden {
					let replyWidth = max(1, colW - 24)
					for slot in previewSlots where !slot.isHidden {
						slot.prepareForFitting(width: replyWidth)
					}
				}
			}
			let size = CGSize(width: width, height: cached.height)
			fittedSize = (width, size)
			return size
		}
		let size = systemLayoutSizeFitting(
			CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		)
		if size.height.isFinite, size.height > 0, size.height < UIView.layoutFittingExpandedSize.height {
			fittedSize = (width, size)
			if let key {
				if Self.heightCache.count >= Self.maxHeightCacheBatch {
					Self.previousHeights = Self.heightCache
					Self.heightCache = [:]
				}
				Self.previousHeights.removeValue(forKey: id)
				Self.heightCache[id] = (key, size.height)
			}
		}
		return size
	}

	private func invalidateFittedSize() {
		fittedSize = nil
		invalidateIntrinsicContentSize()
		invalidateCollectionViewLayoutIfNeeded()
	}

	override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
										 verticalFittingPriority: UILayoutPriority) -> CGSize {
		if targetSize.width > 0 {
			let width = columnWidth(total: targetSize.width)
			updateMediaWidthIfNeeded(width)
			if !isCurrentlyCollapsed {
				primaryMessage.prepareForFitting(width: width)
				if !translationBox.isHidden { translationMessage.prepareForFitting(width: max(1, width - 24)) }
				if !repliesBox.isHidden {
					let replyWidth = max(1, width - 24)
					for slot in previewSlots where !slot.isHidden {
						slot.prepareForFitting(width: replyWidth)
					}
				}
			}
		}
		return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority,
											verticalFittingPriority: verticalFittingPriority)
	}

	private func columnWidth(total: CGFloat) -> CGFloat {
		total > 0 ? max(1, total - row.inset * 2 - row.avatarSize - row.avatarSpacing) : CommentMediaMetrics.maxWidth
	}

	private func roleFont(_ role: AppTextRole, weight: UIFont.Weight? = nil) -> UIFont {
		UIKitFeedFont.font(for: role, weight: weight, traitCollection: traitCollection)
	}

	private func styleInset(_ view: UIView) {
		view.layer.cornerRadius = AppRadius.card
		view.layer.cornerCurve = .continuous
		view.backgroundColor = UIColor { traits in
			traits.userInterfaceStyle == .dark
				? UIColor.white.withAlphaComponent(0.06)
				: .secondarySystemBackground
		}
	}
}

extension NativeCommentRow {
	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
		UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.menu() }
	}

	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: primaryMessage)
	}

	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: primaryMessage)
	}
}

private extension NativeCommentRow {
	var presenter: UIViewController? {
		guard window != nil else { return nil }
		var responder: UIResponder? = self
		while let node = responder {
			if let controller = node as? UIViewController {
				var top = controller
				while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
				return top
			}
			responder = node.next
		}
		return nil
	}

	func menu() -> UIMenu {
		let target = comment
		let own = AuthManager.shared.dedeUserID == String(target.mid)
		let loggedIn = AuthManager.shared.isLoggedIn
		var items: [UIMenuElement] = TextCopyMenu.actions(
			text: target.content.message,
			sourceView: primaryMessage
		)
		let translation = CommentTranslationStore.shared
		if translation.canTranslate(target) {
			let display = translation.display(for: target)
			if let text = display.text {
				items.append(UIAction(title: String(localized: "Copy Translation"), image: UIImage(systemName: "doc.on.doc")) { _ in
					UIPasteboard.general.string = text
				})
			}
			items.append(UIAction(title: display == .original ? Self.localizedTranslate : Self.localizedShowOriginal,
								  image: UIImage(systemName: "translate"),
								  attributes: display == .loading ? .disabled : []) { _ in
				CommentTranslationStore.shared.toggle(target)
			})
		}
		if let reply = row.onReply {
			items.append(UIAction(title: String(localized: "Reply"), image: UIImage(systemName: "bubble.right")) { _ in reply(target) })
		}
		if loggedIn, target.oid != nil {
			let disliked = action.currentReaction(for: target).disliked
			items.append(UIAction(title: disliked ? String(localized: "Remove dislike") : String(localized: "Dislike"),
								  image: UIImage(systemName: "hand.thumbsdown"),
								  attributes: action.hateInFlight || action.likeInFlight ? .disabled : []) { [weak self] _ in
				guard let self, comment.rpid == target.rpid else { return }
				action.toggleHate(for: target)
			})
		}
		if !own {
			let blocked = LocalContentFilterStore.shared.isUPBlockedLocally(target.mid)
			items.append(UIAction(title: blocked ? String(localized: "Unblock User Locally") : String(localized: "Locally Block User"),
								  image: UIImage(systemName: "person.slash"), attributes: blocked ? [] : .destructive) { [weak self] _ in
				guard let self, comment.rpid == target.rpid else { return }
				action.toggleLocalBlockUser(for: target)
			})
		}
		items.append(UIAction(title: String(localized: "Add Comment Filter Keyword…"), image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in
			guard let self, comment.rpid == target.rpid else { return }
			showKeywordEditor(for: target)
		})
		if loggedIn, let oid = target.oid {
			let reasons = CommentAPI.reportReasons.map { reason in
				UIAction(title: reason.label) { [weak self] _ in
					guard let self, comment.rpid == target.rpid else { return }
					if reason.code == 0 { showOtherReport(for: target, oid: oid) }
					else { action.report(oid: oid, reason: reason.code, comment: target) }
				}
			}
			items.append(UIMenu(title: String(localized: "Report"), image: UIImage(systemName: "flag"), children: reasons))
		}
		if loggedIn && !own {
			let blocked = BlocklistManager.shared.blockedMids.contains(target.mid)
			let disabled = BlocklistManager.shared.isMutating(mid: target.mid)
			let title = blocked ? String(localized: "Remove from Bilibili Blacklist") : String(localized: "Add to Bilibili Blacklist")
			items.append(UIAction(title: title, image: UIImage(systemName: "hand.raised"),
								  attributes: disabled ? .disabled : blocked ? [] : .destructive) { [weak self] _ in
				guard let self, comment.rpid == target.rpid else { return }
				action.setBlocked(!blocked, for: target)
			})
		}
		if own, !row.isThreadReply || row.threadRootID != nil, let oid = target.oid {
			items.append(UIAction(title: String(localized: "Check Visibility"), image: UIImage(systemName: "eye.trianglebadge.exclamationmark")) { [weak self] _ in
				guard let self, comment.rpid == target.rpid else { return }
				let type = target.type ?? 1
				let root = row.threadRootID
				Task { @MainActor in
					await CommentVisibilityChecker.checkOwnComment(oid: oid, type: type, rpid: target.rpid, root: root)
				}
			})
		}
		if own, let delete = row.onDelete, let oid = target.oid {
			items.append(UIAction(title: String(localized: "Delete Comment"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
				guard let self, comment.rpid == target.rpid else { return }
				action.deleteOwn(oid: oid, comment: target, onDelete: delete)
			})
		}
		return UIMenu(children: items)
	}

	func showKeywordEditor(for target: CommentResult.CommentItem) {
		let text = target.content.displayMessage.trimmingCharacters(in: .whitespacesAndNewlines)
		let alert = UIAlertController(title: String(localized: "Add Comment Filter Keyword"), message: text, preferredStyle: .alert)
		alert.addTextField { field in
			field.text = text.count <= 20 ? text : nil
			field.placeholder = String(localized: "Enter keyword or regex to filter")
			field.autocapitalizationType = .none
			field.autocorrectionType = .no
		}
		func add(regex: Bool, from alert: UIAlertController?) {
			guard let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
			if regex, (try? NSRegularExpression(pattern: value)) == nil {
				scheduleMainRunloopTurn { [weak self] in self?.showMessage(String(localized: "Invalid regular expression")) }
				return
			}
			let store = LocalContentFilterStore.shared
			guard let rule = store.addCommentKeyword(value, isRegex: regex) else { return }
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			ContentFilterUndoToastCenter.shared.show(
				message: String(format: String(localized: "Added comment filter \"%@\""), rule.pattern),
				systemImage: "line.3.horizontal.decrease.circle"
			) { store.removeCommentKeyword(id: rule.id) }
		}
		alert.addAction(UIAlertAction(title: String(localized: "Add"), style: .default) { [weak alert] _ in add(regex: false, from: alert) })
		alert.addAction(UIAlertAction(title: String(localized: "Regular Expression"), style: .default) { [weak alert] _ in add(regex: true, from: alert) })
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		presenter?.present(alert, animated: true)
	}

	func showOtherReport(for target: CommentResult.CommentItem, oid: Int) {
		let alert = UIAlertController(title: String(localized: "Report"),
									   message: String(localized: "A description is required for this report type."), preferredStyle: .alert)
		alert.addTextField { $0.placeholder = String(localized: "Describe the problem") }
		alert.addAction(UIAlertAction(title: String(localized: "Report"), style: .destructive) { [weak self, weak alert] _ in
			guard let self, comment.rpid == target.rpid,
				  let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
			action.report(oid: oid, reason: 0, content: text, comment: target)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		presenter?.present(alert, animated: true)
	}

	func showAssessment(_ assessment: CommentAIAssessment) {
		let title = String(localized: "Suspected AI comment (\(assessment.score)%)")
		let alert = UIAlertController(title: title, message: assessment.reasons.joined(separator: "\n"), preferredStyle: .alert)
		if revealedAI {
			alert.addAction(UIAlertAction(title: String(localized: "Collapse"), style: .default) { [weak self] _ in
				guard let self else { return }
				self.revealedAI = false
				Self.invalidateCachedHeights(for: self.comment.rpid)
				self.refresh()
				self.invalidateFittedSize()
			})
		}
		let mid = comment.mid
		let name = comment.member.uname
		alert.addAction(UIAlertAction(title: String(localized: "Allow Author"), style: .default) { _ in
			_ = CommentAIFilterEngine.shared.allowAuthor(mid: mid, name: name)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Close"), style: .cancel))
		presenter?.present(alert, animated: true)
	}

	func showMessage(_ text: String) {
		let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
		presenter?.present(alert, animated: true)
	}


}

@MainActor
private final class NativeCommentMessage: UIView {
	private struct AttributedCacheKey: Hashable {
		let rpid: Int
		let message: String
		let resolvedLinks: [String: URL]
		let emoteURLs: [String: String]
		let prefix: AuthorPrefix?
		let fontSizeTenths: Int
		let sizeCategory: UIContentSizeCategory
		let displayScale: CGFloat
		let accentRGB: UInt32
		let isDark: Bool
	}

	private struct CachedMessage {
		let layoutID: UInt64
		let attributed: NSAttributedString
		let hasLinks: Bool
		let estimatedBytes: Int

		init(layoutID: UInt64, attributed: NSAttributedString, hasLinks: Bool, emoteCount: Int = 0) {
			self.layoutID = layoutID
			self.attributed = attributed
			self.hasLinks = hasLinks
			self.estimatedBytes = max(256, attributed.length * 4 + emoteCount * 2048 + 256)
		}
	}

	// Reuse the identity of the exact rendered text, including author prefix, links and emotes,
	// without retaining text in the height cache or sorting dictionaries during sizing.
	private static var nextLayoutID: UInt64 = 0
	private(set) var layoutID: UInt64 = 0
	private static let linkAttributeKey = NSAttributedString.Key("SwiftPiliCommentLinkURL")
	static let maxMessageCacheCount = 512
	static let maxMessageCacheBytes = 4 * 1024 * 1024
	private final class MessageEntry {
		let key: AttributedCacheKey
		let message: CachedMessage
		weak var previous: MessageEntry?
		var next: MessageEntry?

		init(_ message: CachedMessage, key: AttributedCacheKey) {
			self.key = key
			self.message = message
		}
	}

	private static var messageCache: [AttributedCacheKey: MessageEntry] = [:]
	private static var messageCacheBytes = 0
	private static var oldest: MessageEntry?
	private static var newest: MessageEntry?
	private static let memoryWarning = NotificationCenter.default.addObserver(
		forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
	) { _ in
		Task { @MainActor in
			resetMessageCache()
		}
	}

	static var messageCacheCount: Int { messageCache.count }
	static var messageCacheTotalBytes: Int { messageCacheBytes }

	private struct AccentCacheKey: Hashable {
		let color: UIColor
		let isDark: Bool
		let highContrast: Bool
	}
	private static var accentRGBCache: [AccentCacheKey: UInt32] = [:]

	static func resetMessageCache() {
		messageCache.removeAll()
		accentRGBCache.removeAll()
		messageCacheBytes = 0
		oldest = nil
		newest = nil
	}

	private static func unlink(_ entry: MessageEntry) {
		if oldest === entry { oldest = entry.next }
		if newest === entry { newest = entry.previous }
		entry.previous?.next = entry.next
		entry.next?.previous = entry.previous
		entry.previous = nil
		entry.next = nil
	}

	private static func touch(_ entry: MessageEntry) {
		guard newest !== entry else { return }
		unlink(entry)
		entry.previous = newest
		newest?.next = entry
		newest = entry
		if oldest == nil { oldest = entry }
	}

	private static func evict(_ entry: MessageEntry) {
		unlink(entry)
		messageCache[entry.key] = nil
		messageCacheBytes -= entry.message.estimatedBytes
	}

	private static func store(_ message: CachedMessage, for key: AttributedCacheKey) {
		_ = memoryWarning
		guard message.estimatedBytes <= maxMessageCacheBytes else { return }
		if let existing = messageCache[key] { evict(existing) }
		while let entry = oldest, messageCache.count >= maxMessageCacheCount || messageCacheBytes + message.estimatedBytes > maxMessageCacheBytes {
			evict(entry)
		}
		let entry = MessageEntry(message, key: key)
		messageCache[key] = entry
		messageCacheBytes += message.estimatedBytes
		touch(entry)
	}

	private let label = UILabel()
	private let more: UIButton?
	private var comment: CommentResult.CommentItem?
	struct AuthorPrefix: Equatable, Hashable {
		let name: String
		let isUP: Bool
		let showsAI: Bool
	}

	private var prefix: AuthorPrefix?
	private var bodyOverride: String?
	private var lineLimit = 6
	private var expanded = false
	var isExpanded: Bool { expanded }
	private var body: String { bodyOverride ?? comment?.content.displayMessage ?? "" }
	private var measuredWidth: CGFloat = 0
	private var renderedAccent: UIColor?
	private var renderedAttributed: NSAttributedString?
	private var lastCacheKey: AttributedCacheKey?
	private var hasLinks = false
	private struct EmoteSpec {
		var image: UIImage?
		let bounds: CGRect
		let accessibilityLabel: String
	}

	private var emoteSpecs: [String: EmoteSpec] = [:]
	private var emoteAttachments: [String: [NSTextAttachment]] = [:]
	private var hasPendingEmotes = false
	private var load: Task<Void, Never>?
	private var open: ((URL) -> Void)?
	private var tap: (() -> Void)?
	var onExpand: (() -> Void)?
	var onHeightChange: (() -> Void)?

	init(allowsExpansion: Bool) {
		more = allowsExpansion ? UIButton(type: .system) : nil
		super.init(frame: .zero)
		label.backgroundColor = .clear
		label.numberOfLines = lineLimit
		label.lineBreakMode = .byTruncatingTail
		label.isUserInteractionEnabled = true
		label.setContentCompressionResistancePriority(.required, for: .vertical)

		let recognizer = UITapGestureRecognizer(target: self, action: #selector(didTap(_:)))
		label.addGestureRecognizer(recognizer)

		let content: UIView
		if let more {
			more.setTitle(String(localized: "View Full Text"), for: .normal)
			more.contentHorizontalAlignment = .leading
			more.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
			more.titleLabel?.adjustsFontForContentSizeCategory = true
			more.isHidden = true
			more.addAction(UIAction { [weak self] _ in
				guard let self else { return }
				expanded = true
				updateLimit(width: measuredWidth)
				onExpand?()
			}, for: .touchUpInside)
			let stack = UIStackView(arrangedSubviews: [label, more])
			stack.axis = .vertical
			stack.spacing = 2
			content = stack
		} else {
			// Inline replies always open the thread. They have no disclosure button to lay out.
			content = label
		}
		content.translatesAutoresizingMaskIntoConstraints = false
		addSubview(content)
		NSLayoutConstraint.activate([
			content.leadingAnchor.constraint(equalTo: leadingAnchor),
			content.trailingAnchor.constraint(equalTo: trailingAnchor),
			content.topAnchor.constraint(equalTo: topAnchor),
			content.bottomAnchor.constraint(equalTo: bottomAnchor),
		])
		registerForTraitChanges([
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitDisplayScale.self,
			UITraitUserInterfaceStyle.self,
			UITraitLegibilityWeight.self,
		]) { (self: NativeCommentMessage, previousTraits) in
			let hadResolvedTraits = previousTraits.horizontalSizeClass != .unspecified
				&& previousTraits.preferredContentSizeCategory != .unspecified
			let affectsLayout = hadResolvedTraits && (
				previousTraits.horizontalSizeClass != self.traitCollection.horizontalSizeClass
					|| previousTraits.verticalSizeClass != self.traitCollection.verticalSizeClass
					|| previousTraits.preferredContentSizeCategory != self.traitCollection.preferredContentSizeCategory
					|| previousTraits.displayScale != self.traitCollection.displayScale
					|| previousTraits.legibilityWeight != self.traitCollection.legibilityWeight
			)
			guard self.comment != nil, !self.isHidden else { return }
			if affectsLayout || !hadResolvedTraits {
				self.prepareEmotes()
			}
			self.render()
			if affectsLayout, self.window != nil {
				self.onHeightChange?()
			}
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	deinit {
		load?.cancel()
	}

	func prepareForReuse() {
		guard comment != nil || load != nil || open != nil || tap != nil else { return }
		load?.cancel()
		load = nil
		emoteSpecs.removeAll(keepingCapacity: true)
		emoteAttachments.removeAll(keepingCapacity: true)
		hasPendingEmotes = false
		comment = nil
		layoutID = 0
		prefix = nil
		bodyOverride = nil
		expanded = false
		renderedAttributed = nil
		lastCacheKey = nil
		hasLinks = false
		open = nil
		tap = nil
	}

	func configure(_ comment: CommentResult.CommentItem, prefix: AuthorPrefix?, lineLimit: Int,
				   isExpanded: Bool = false, bodyOverride: String? = nil,
				   openURL: @escaping (URL) -> Void, onTap: @escaping () -> Void) {
		open = openURL
		tap = onTap
		label.accessibilityCustomActions = prefix == nil ? nil : [
			UIAccessibilityCustomAction(name: String(localized: "Open Reply")) { [weak self] _ in
				guard let self, let tap else { return false }
				tap()
				return true
			},
		]
		let same = self.comment?.rpid == comment.rpid && self.comment?.content.displayMessage == comment.content.displayMessage
			&& self.comment?.content.resolvedLinks == comment.content.resolvedLinks
			&& self.comment?.content.emoteURLs == comment.content.emoteURLs && self.prefix == prefix
			&& self.bodyOverride == bodyOverride
		self.comment = comment
		self.prefix = prefix
		self.bodyOverride = bodyOverride
		let limitChanged = self.lineLimit != lineLimit
		self.lineLimit = lineLimit
		let desiredExpanded = prefix == nil && isExpanded
		if !same {
			expanded = desiredExpanded
			prepareEmotes()
			render()
		} else if expanded != desiredExpanded {
			expanded = desiredExpanded
			updateLimit(width: measuredWidth)
		} else if renderedAccent != UIColor.biliAccent {
			render()
		} else if limitChanged {
			updateLimit(width: measuredWidth)
		}
	}

	private struct SubReplyFontKey: Hashable {
		let isRegular: Bool
		let categoryRaw: String
		let legibilityWeightRaw: Int
	}
	private static var subReplyFontCache: [SubReplyFontKey: UIFont] = [:]

	private var messageFont: UIFont {
		let regularWidth = DeviceCapability.isExpandedRegularCanvas(for: traitCollection)
		if prefix != nil {
			let key = SubReplyFontKey(
				isRegular: regularWidth,
				categoryRaw: traitCollection.preferredContentSizeCategory.rawValue,
				legibilityWeightRaw: traitCollection.legibilityWeight.rawValue
			)
			if let cached = Self.subReplyFontCache[key] { return cached }
			let style = AppTypeScale.style(.commentBody, isRegularWidth: regularWidth)
			let font = UIFont.systemFont(ofSize: CommentMetrics.subReplyPointSize(isRegularWidth: regularWidth))
			let scaled = UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: font, compatibleWith: traitCollection)
			Self.subReplyFontCache[key] = scaled
			return scaled
		}
		return UIKitFeedFont.font(for: .commentBody, traitCollection: traitCollection)
	}

	private func accentKey(_ color: UIColor) -> UInt32 {
		let isDark = traitCollection.userInterfaceStyle == .dark
		let highContrast = traitCollection.accessibilityContrast == .high
		let key = AccentCacheKey(color: color, isDark: isDark, highContrast: highContrast)
		if let cached = Self.accentRGBCache[key] { return cached }
		var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
		color.resolvedColor(with: traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
		let ri = UInt32(max(0, min(255, (r * 255).rounded())))
		let gi = UInt32(max(0, min(255, (g * 255).rounded())))
		let bi = UInt32(max(0, min(255, (b * 255).rounded())))
		let rgb = (ri << 16) | (gi << 8) | bi
		if Self.accentRGBCache.count >= 32 { Self.accentRGBCache.removeAll(keepingCapacity: true) }
		Self.accentRGBCache[key] = rgb
		return rgb
	}

	private func render() {
		guard let comment else { return }
		let font = messageFont
		let accent = UIColor.biliAccent
		renderedAccent = accent
		more?.tintColor = accent

		let body = body
		let hasBracket = body.utf8.contains(0x5B)
		let cacheKey = AttributedCacheKey(
			rpid: comment.rpid,
			message: body,
			resolvedLinks: comment.content.resolvedLinks,
			emoteURLs: hasBracket ? comment.content.emoteURLs : [:],
			prefix: prefix,
			fontSizeTenths: Int((font.pointSize * 10).rounded()),
			sizeCategory: traitCollection.preferredContentSizeCategory,
			displayScale: traitCollection.displayScale,
			accentRGB: accentKey(accent),
			isDark: traitCollection.userInterfaceStyle == .dark
		)
		if !hasPendingEmotes, lastCacheKey == cacheKey, renderedAttributed != nil {
			updateLimit(width: measuredWidth)
			return
		}
		lastCacheKey = cacheKey

		if !hasPendingEmotes, let entry = Self.messageCache[cacheKey] {
			Self.touch(entry)
			let cached = entry.message
			layoutID = cached.layoutID
			renderedAttributed = cached.attributed
			hasLinks = cached.hasLinks
			label.attributedText = cached.attributed
			updateLimit(width: measuredWidth)
			return
		}

		let paragraph = NSMutableParagraphStyle()
		paragraph.lineSpacing = prefix == nil ? 2 : 1.5
		paragraph.lineBreakMode = .byWordWrapping
		let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
		let result = NSMutableAttributedString()
		if let prefix {
			var authorAttributes = base
			authorAttributes[.font] = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
			authorAttributes[.foregroundColor] = UIColor.label.withAlphaComponent(0.88)
			result.append(NSAttributedString(string: prefix.name, attributes: authorAttributes))
			if prefix.isUP {
				result.append(NSAttributedString(string: " ", attributes: authorAttributes))
				let image = UPBadge.inlineImage(traits: traitCollection)
				let attachment = NSTextAttachment(image: image)
				attachment.bounds = CGRect(origin: CGPoint(x: 0, y: (font.capHeight - image.size.height) / 2), size: image.size)
				result.append(NSAttributedString(attachment: attachment))
			}
			authorAttributes[.foregroundColor] = UIColor.secondaryLabel
			if prefix.showsAI {
				var badgeAttributes = authorAttributes
				badgeAttributes[.font] = UIKitFeedFont.font(for: .overlayBadge, weight: .medium, traitCollection: traitCollection)
				result.append(NSAttributedString(string: " [AI]", attributes: badgeAttributes))
			}
			result.append(NSAttributedString(string: "：", attributes: authorAttributes))
		}
		var links = UIKitDynamicRichTextBuilder.inlineLinks(in: body)
		if !comment.content.resolvedLinks.isEmpty {
			links.merge(comment.content.resolvedLinks) { _, explicit in explicit }
		}
		let timestamps = EmoteText.timestampLinks(in: body)
		if !timestamps.isEmpty {
			links.merge(timestamps) { explicit, _ in explicit }
		}
		var foundLink = false
		emoteAttachments.removeAll(keepingCapacity: true)
		if links.isEmpty {
			if emoteSpecs.isEmpty {
				result.append(NSAttributedString(string: body, attributes: base))
			} else {
				appendEmotes(in: body, attrs: base, to: result)
			}
		} else {
			for run in EmoteLinkRunCache.shared.runs(body, links: links) {
				var attrs = base
				if let url = run.url {
					foundLink = true
					attrs[Self.linkAttributeKey] = url
					attrs[.foregroundColor] = accent
					if url.scheme == "swiftpili", url.host == "seek" {
						attrs[.font] = UIFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .medium)
					}
					result.append(NSAttributedString(string: run.text, attributes: attrs))
				} else if emoteSpecs.isEmpty {
					result.append(NSAttributedString(string: run.text, attributes: attrs))
				} else {
					appendEmotes(in: run.text, attrs: attrs, to: result)
				}
			}
		}

		Self.nextLayoutID &+= 1
		layoutID = Self.nextLayoutID
		renderedAttributed = result
		hasLinks = foundLink
		if !hasPendingEmotes {
			Self.store(
				CachedMessage(layoutID: layoutID, attributed: result, hasLinks: foundLink, emoteCount: emoteSpecs.count),
				for: cacheKey
			)
		}
		label.attributedText = result
		updateLimit(width: measuredWidth)
	}

	private func fragments(in text: String) -> [Substring] {
		var fragments: [Substring] = []
		var tail = text[...]
		while let start = tail.firstIndex(of: "["), let end = tail[start...].firstIndex(of: "]") {
			let afterStart = tail.index(after: start)
			if let nested = tail[afterStart..<end].lastIndex(of: "[") {
				fragments.append(tail[..<nested])
				fragments.append(tail[nested...end])
			} else {
				if start > tail.startIndex { fragments.append(tail[..<start]) }
				fragments.append(tail[start...end])
			}
			tail = tail[tail.index(after: end)...]
		}
		if !tail.isEmpty { fragments.append(tail) }
		return fragments
	}

	private func appendEmotes(in text: String, attrs: [NSAttributedString.Key: Any], to result: NSMutableAttributedString) {
		for fragment in fragments(in: text) {
			let token = String(fragment)
			if let spec = emoteSpecs[token] {
				// Each adjacent U+FFFC needs its own NSTextAttachment instance, or NSAttributedString
				// merges equal references into one run and UILabel collapses repeated emotes into one.
				let attachment = NSTextAttachment()
				attachment.bounds = spec.bounds
				attachment.accessibilityLabel = spec.accessibilityLabel
				attachment.image = spec.image
				emoteAttachments[token, default: []].append(attachment)
				let string = NSMutableAttributedString(attachment: attachment)
				string.addAttributes(attrs, range: NSRange(location: 0, length: string.length))
				result.append(string)
			} else {
				result.append(NSAttributedString(string: token, attributes: attrs))
			}
		}
	}

	private static var placeholderEmoteImage: UIImage?
	private static var placeholderEmoteHeight: CGFloat = 0

	private static func placeholderEmote(height: CGFloat) -> UIImage? {
		let key = (height * 10).rounded()
		if let cached = placeholderEmoteImage, abs(placeholderEmoteHeight - key) < 0.5 {
			return cached
		}
		let img = CommentSymbolCache.image("face.smiling", pointSize: height * 0.78, weight: .regular)?
			.withRenderingMode(.alwaysTemplate)
		placeholderEmoteImage = img
		placeholderEmoteHeight = key
		return img
	}

	private func prepareEmotes() {
		load?.cancel()
		load = nil
		emoteSpecs.removeAll(keepingCapacity: true)
		emoteAttachments.removeAll(keepingCapacity: true)
		hasPendingEmotes = false
		guard let content = comment?.content, !content.emoteURLs.isEmpty else { return }
		let body = body
		guard body.utf8.contains(0x5B) else { return }
		let font = messageFont
		let height = font.emoteBoxHeight
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		var missing: [String: String] = [:]
		let bounds = CGRect(x: 0, y: font.emoteBaselineOffset, width: height, height: height)
		for (token, url) in content.emoteURLs where body.contains(token) {
			let label = content.emote?[token]?.meta?.alias ?? token
			let image: UIImage?
			if let cached = EmoteImageLoader.shared.residentImage(
				for: url, height: height, source: .original, squareBox: true
			) {
				image = cached
			} else {
				image = Self.placeholderEmote(height: height)
				missing[token] = url
			}
			emoteSpecs[token] = EmoteSpec(image: image, bounds: bounds, accessibilityLabel: label)
		}
		guard !missing.isEmpty else { return }
		hasPendingEmotes = true
		load = Task { @MainActor [weak self] in
			let loaded = await withTaskGroup(of: (String, UIImage?).self, returning: [String: UIImage].self) { group in
				for (token, url) in missing {
					group.addTask {
						(
							token,
							await EmoteImageLoader.shared.image(
								for: url, height: height, scale: scale, source: .original, squareBox: true
							)
						)
					}
				}
				var loaded: [String: UIImage] = [:]
				for await (token, image) in group { loaded[token] = image }
				return loaded
			}
			guard !Task.isCancelled, let self else { return }
			var changed = false
			for (token, image) in loaded {
				self.emoteSpecs[token]?.image = image
				guard let attachments = self.emoteAttachments[token], !attachments.isEmpty else { continue }
				for attachment in attachments {
					attachment.image = image
				}
				changed = true
			}
			self.hasPendingEmotes = false
			if changed, let current = self.renderedAttributed {
				if let cacheKey = self.lastCacheKey {
					Self.store(
						CachedMessage(
							layoutID: self.layoutID,
							attributed: current,
							hasLinks: self.hasLinks,
							emoteCount: self.emoteSpecs.count
						),
						for: cacheKey
					)
				}
				self.label.attributedText = current
				self.label.setNeedsDisplay()
			}
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		prepareForFitting(width: bounds.width)
	}

	func prepareForFitting(width: CGFloat) {
		guard width > 0 else { return }
		if abs(label.preferredMaxLayoutWidth - width) > 0.5 {
			label.preferredMaxLayoutWidth = width
		}
		guard abs(width - measuredWidth) > 0.5 else { return }
		updateLimit(width: width)
	}

	private func updateLimit(width: CGFloat) {
		measuredWidth = width
		if width > 0, abs(label.preferredMaxLayoutWidth - width) > 0.5 {
			label.preferredMaxLayoutWidth = width
		}
		let maximum = expanded ? 0 : lineLimit
		if label.numberOfLines != maximum {
			label.numberOfLines = maximum
			label.invalidateIntrinsicContentSize()
		}
		let truncated = !expanded && prefix == nil && width > 0 && UIKitDynamicRichTextBuilder.isAttributedText(
			renderedAttributed ?? NSAttributedString(), truncatedAtWidth: width, lineLimit: lineLimit
		)
		if let more, more.isHidden == truncated { more.isHidden = !truncated }
	}

	@objc private func didTap(_ recognizer: UITapGestureRecognizer) {
		if hasLinks, let url = linkURL(at: recognizer.location(in: label)) {
			if !EmoteText.handleSeekURL(url) {
				open?(url)
			}
			return
		}
		tap?()
	}

	/// Lazy TextKit hit test, so scrolling never pays for a layout manager.
	private func linkURL(at point: CGPoint) -> URL? {
		guard let attributed = renderedAttributed, attributed.length > 0,
			  label.bounds.width > 1, label.bounds.height > 1 else { return nil }
		let storage = NSTextStorage(attributedString: attributed)
		let manager = NSLayoutManager()
		let container = NSTextContainer(size: label.bounds.size)
		container.lineFragmentPadding = 0
		container.maximumNumberOfLines = label.numberOfLines
		container.lineBreakMode = label.lineBreakMode
		manager.addTextContainer(container)
		storage.addLayoutManager(manager)
		manager.ensureLayout(for: container)

		let textRect = manager.usedRect(for: container)
		let yOffset = (label.bounds.height - textRect.height) * 0.5
		let adjustedPoint = CGPoint(x: point.x, y: point.y - yOffset)
		guard textRect.contains(adjustedPoint) else { return nil }
		let glyphIndex = manager.glyphIndex(for: adjustedPoint, in: container)
		guard glyphIndex < manager.numberOfGlyphs else { return nil }
		let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
		guard glyphRect.contains(adjustedPoint) else { return nil }
		let charIndex = manager.characterIndexForGlyph(at: glyphIndex)
		guard charIndex < storage.length else { return nil }
		return storage.attribute(Self.linkAttributeKey, at: charIndex, effectiveRange: nil) as? URL
	}
}

@MainActor
private final class CommentJumpCardButton: UIControl {
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let chevronView = UIImageView()
	private let stack = UIStackView()
	private let onTap: () -> Void

	init(title: String, symbol: String, accent: UIColor, traitCollection: UITraitCollection, onTap: @escaping () -> Void) {
		self.onTap = onTap
		super.init(frame: .zero)
		isAccessibilityElement = true
		accessibilityTraits = .button

		layer.cornerRadius = AppRadius.control
		layer.cornerCurve = .continuous
		layer.borderWidth = AppStroke.hairlineWidth

		let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: traitCollection)
		iconView.image = UIImage(
			systemName: symbol,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
		)
		iconView.tintColor = accent
		iconView.contentMode = .scaleAspectFit
		iconView.setContentHuggingPriority(.required, for: .horizontal)
		iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleLabel.font = font
		titleLabel.textColor = .label
		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

		chevronView.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: max(10, font.pointSize * 0.78), weight: .semibold)
		)
		chevronView.tintColor = .tertiaryLabel
		chevronView.contentMode = .scaleAspectFit
		chevronView.setContentHuggingPriority(.required, for: .horizontal)
		chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 7
		stack.isUserInteractionEnabled = false
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(titleLabel)
		stack.addArrangedSubview(chevronView)
		addSubview(stack)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
		])

		addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
		updateTitle(title)
		applyChrome()
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: CommentJumpCardButton, _) in
			self.applyChrome()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func updateTitle(_ title: String) {
		titleLabel.text = title
		accessibilityLabel = title
	}

	private func applyChrome() {
		let isDark = traitCollection.userInterfaceStyle == .dark
		backgroundColor = UIColor(AppFill.nested).withAlphaComponent(isDark ? 0.85 : 0.72)
		layer.borderColor = UIColor.label.withAlphaComponent(isDark ? 0.14 : 0.09)
			.resolvedColor(with: traitCollection).cgColor
	}

	override var isHighlighted: Bool {
		didSet {
			guard oldValue != isHighlighted else { return }
			let target: CGFloat = isHighlighted ? 0.68 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				alpha = target
			} else {
				UIView.animate(withDuration: isHighlighted ? 0.08 : 0.16, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.alpha = target
				}
			}
		}
	}
}

@MainActor
protocol CommentRowRelayoutHost: AnyObject {
	func reconfigureCommentCells(at indexPaths: [IndexPath])
	func invalidateCommentHeights(at indexPaths: [IndexPath])
}

extension CommentRowRelayoutHost {
	func invalidateCommentHeights(at indexPaths: [IndexPath]) {
		reconfigureCommentCells(at: indexPaths)
	}
}

// Link titles, polls and moderation results can change several rows in one run loop.
// The collection layout only needs to reconcile their fitted heights once, and never
// interrupts active dragging or deceleration.
@MainActor
enum CommentRowRelayout {
	private static let pending = NSHashTable<UICollectionView>.weakObjects()
	private static let deferred = NSHashTable<UICollectionView>.weakObjects()
	private static let pendingCells = NSMapTable<UICollectionView, NSHashTable<UICollectionViewCell>>.weakToStrongObjects()

	static func schedule(_ list: UICollectionView, cell: UICollectionViewCell? = nil) {
		if let cell {
			let set = pendingCells.object(forKey: list) ?? {
				let table = NSHashTable<UICollectionViewCell>.weakObjects()
				pendingCells.setObject(table, forKey: list)
				return table
			}()
			set.add(cell)
		}
		if list.isDragging || list.isDecelerating {
			deferred.add(list)
			return
		}
		guard !pending.contains(list) else { return }
		pending.add(list)
		scheduleMainRunloopTurn { [weak list] in
			guard let list else { return }
			pending.remove(list)
			if list.isDragging || list.isDecelerating {
				deferred.add(list)
				return
			}
			performFlush(list)
		}
	}

	static func flushIfNeeded(_ list: UICollectionView) {
		guard deferred.contains(list), !list.isDragging, !list.isDecelerating else { return }
		deferred.remove(list)
		performFlush(list)
	}

	private static func performFlush(_ list: UICollectionView) {
		let cells = pendingCells.object(forKey: list)?.allObjects ?? []
		pendingCells.removeObject(forKey: list)
		guard list.window != nil, list.dataSource != nil else { return }
		let indexPaths = cells.compactMap { list.indexPath(for: $0) }
		if !indexPaths.isEmpty, let host = list.delegate as? CommentRowRelayoutHost {
			host.invalidateCommentHeights(at: indexPaths)
		} else {
			UIView.performWithoutAnimation {
				list.performBatchUpdates(nil)
				list.layoutIfNeeded()
			}
		}
	}
}

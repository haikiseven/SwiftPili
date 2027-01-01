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
	var onToggleDislike: (() -> Void)? = nil
	let onTripleCombo: () -> Void
	let onCoin: (Int) -> Void
	let onPresentFavorite: () -> Void
	var onLongPressFavorite: (() -> Void)? = nil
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

// MARK: - Inline Collection Bar

struct VideoCollectionSummary: Equatable {
	let title: String
	let currentIndex: Int
	let totalCount: Int

	var progressText: String {
		String(localized: "Ep \(currentIndex)/\(totalCount)")
	}

	init(title: String, currentIndex: Int, totalCount: Int) {
		self.title = title
		self.currentIndex = currentIndex
		self.totalCount = totalCount
	}

	init?(season: VideoInfo.UGCSeason, aid: Int, cid: Int?) {
		let episodes = season.allEpisodes
		guard !episodes.isEmpty else { return nil }
		let index = episodes.firstIndex { $0.aid == aid && (cid == nil || $0.cid == cid) }
			?? episodes.firstIndex { $0.aid == aid } ?? 0
		let trimmed = season.title.trimmingCharacters(in: .whitespacesAndNewlines)
		self.title = trimmed.isEmpty ? String(localized: "Collection") : trimmed
		self.currentIndex = index + 1
		self.totalCount = episodes.count
	}
}

@MainActor
final class VideoCollectionInlineButton: UIControl {
	private let stack = UIStackView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let progressLabel = UILabel()
	private let chevronView = UIImageView()
	var onTap: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "videoDetail.collectionLine"
		isAccessibilityElement = true
		accessibilityTraits = .button

		iconView.image = UIImage(
			systemName: "rectangle.stack.fill",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
		)
		iconView.contentMode = .scaleAspectFit
		iconView.setContentHuggingPriority(.required, for: .horizontal)
		iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleLabel.textColor = .secondaryLabel
		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		progressLabel.textColor = .secondaryLabel
		progressLabel.numberOfLines = 1
		progressLabel.adjustsFontForContentSizeCategory = true
		progressLabel.setContentHuggingPriority(.required, for: .horizontal)
		progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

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
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(titleLabel)
		stack.addArrangedSubview(progressLabel)
		stack.addArrangedSubview(chevronView)
		stack.setCustomSpacing(4, after: progressLabel)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
			stack.topAnchor.constraint(equalTo: topAnchor),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		addTarget(self, action: #selector(handleTap), for: .touchUpInside)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override var isHighlighted: Bool {
		didSet {
			alpha = isHighlighted ? 0.55 : 1.0
		}
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		bounds.insetBy(dx: -4, dy: -8).contains(point)
	}

	func configure(_ summary: VideoCollectionSummary, accent: UIColor = .biliAccent) {
		let traits = traitCollection
		let titleFont = UIKitFeedFont.font(for: .screenStat, weight: .medium, traitCollection: traits)
		let progressBase = UIFont.monospacedDigitSystemFont(ofSize: titleFont.pointSize, weight: .semibold)
		iconView.tintColor = accent
		titleLabel.font = titleFont
		titleLabel.text = summary.title
		progressLabel.font = progressBase
		progressLabel.text = summary.progressText
		accessibilityLabel = "\(summary.title), \(summary.progressText)"
	}

	@objc private func handleTap() {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		onTap?()
	}
}

// MARK: - 1. Title + Stats + AI Summary Cell

@MainActor
final class UIKitVideoTitleStatsCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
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
		var showsTitle = true
		var isOffline = false
		var collection: VideoCollectionSummary? = nil
	}

	private let rootStack = UIStackView()
	private let collectionLine = VideoCollectionInlineButton()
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
	private var onOpenCollection: (() -> Void)?
	private var lastModel: Model?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		titleLabel.textColor = .label
		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.contentMode = .topLeft
		titleLabel.isUserInteractionEnabled = true
		titleLabel.addInteraction(UIContextMenuInteraction(delegate: self))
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

		collectionLine.isHidden = true
		collectionLine.onTap = { [weak self] in self?.onOpenCollection?() }

		rootStack.axis = .vertical
		rootStack.alignment = .fill
		rootStack.spacing = 8
		rootStack.addArrangedSubview(collectionLine)
		rootStack.addArrangedSubview(titleRow)
		rootStack.addArrangedSubview(statsStack)
		rootStack.addArrangedSubview(aiSummaryWrapper)
		rootStack.setCustomSpacing(6, after: collectionLine)
		rootStack.setCustomSpacing(10, after: statsStack)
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

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoTitleStatsCell, _) in
			self.applyTypographyTraits()
		}
	}

	private func applyTypographyTraits() {
		let traits = traitCollection
		titleLabel.font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traits)
		let statFont = UIKitFeedFont.font(for: .screenStat, traitCollection: traits)
		playsLabel.font = statFont
		danmakuLabel.font = statFont
		onlineLabel.font = statFont
		timeLabel.font = statFont
		if let model = lastModel {
			if model.showsTitle, let collection = model.collection {
				collectionLine.configure(collection)
			}
			if let sectionCount = model.aiSummarySectionCount {
				aiSummaryButton.configure(sectionCount: sectionCount)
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
		onOpenCollection = nil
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
		onOpenAISummary: @escaping () -> Void,
		onOpenCollection: (() -> Void)? = nil
	) {
		self.lastModel = model
		self.canExpand = model.canExpand
		self.onToggleDescription = onToggleDescription
		self.onOpenAISummary = onOpenAISummary
		self.onOpenCollection = onOpenCollection

		leadingConstraint.constant = model.horizontalInset
		trailingConstraint.constant = -model.horizontalInset

		let traits = traitCollection
		if model.showsTitle, let collection = model.collection {
			collectionLine.isHidden = false
			collectionLine.configure(collection)
		} else {
			collectionLine.isHidden = true
		}
		titleLabel.layer.removeAllAnimations()
		titleLabel.font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traits)
		titleRow.isHidden = !model.showsTitle
		titleLabel.text = model.showsTitle ? model.title : nil
		titleLabel.numberOfLines = model.isExpanded ? 0 : 2

		chevronView.isHidden = !model.canExpand
		chevronWidthConstraint.constant = model.canExpand ? 14 : 0
		titleToChevronConstraint.constant = model.canExpand ? -8 : 0

		titleRow.accessibilityIdentifier = model.isOffline ? "offlinePlayer.titleToggle" : nil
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
		// Legacy downloads may have only a quality label and a file size.
		playsLabel.isHidden = model.isOffline && model.playsText.isEmpty
		danmakuLabel.isHidden = model.isOffline && model.danmakuText.isEmpty
		timeLabel.isHidden = model.isOffline && model.timeAgoText.isEmpty
		danmakuLabel.setContentCompressionResistancePriority(model.isOffline ? .defaultHigh : .required, for: .horizontal)
		timeLabel.setContentCompressionResistancePriority(model.isOffline ? .defaultLow : .required, for: .horizontal)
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

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let title = lastModel?.title, !title.isEmpty, lastModel?.showsTitle == true else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return nil }
			return UIMenu(children: TextCopyMenu.actions(text: title, sourceView: self.titleLabel))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: titleLabel)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: titleLabel)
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
		layer.cornerRadius = AppRadius.control
		layer.cornerCurve = .continuous
		layer.borderWidth = AppStroke.hairlineWidth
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
		chevronView.tintColor = UIColor.biliAccent.withAlphaComponent(0.8)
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
		backgroundColor = accent.withAlphaComponent(isDark ? 0.14 : 0.08)
		layer.borderColor = accent.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
	}
}

// MARK: - 2. Creator Row + Action Bar (with Triple-Combo Hold Ring) Cell

@MainActor
final class UIKitVideoCreatorActionsCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
	static let reuseIdentifier = "UIKitVideoCreatorActionsCell"

	static func fitsSingleRow(
		width: CGFloat,
		inset: CGFloat,
		hero: Bool,
		accessibilityCategory: Bool = false
	) -> Bool {
		guard !accessibilityCategory else { return false }
		let usable = width - 2 * (inset + (hero ? AppSpacing.l : 0))
		return usable >= VideoDetailLayoutMetrics.wideHeaderSingleRowWidth
	}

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
		var isDisliked: Bool = false
		let isCoined: Bool
		let isFavorited: Bool
		let hasShared: Bool
		let isInWatchLater: Bool
		let compactActions: Bool
		let horizontalInset: CGFloat
		var presentation: DetailStagePresentation? = nil
		var singleRow = false
		var hidesInlineActions = false
		var heroTitle: UIKitVideoTitleStatsCell.Model? = nil
		var commentCount: Int? = nil
	}

	var coinAnchorView: UIView { coinPill }
	var offlineMoreButton: DetailActionPillControl? { offlineActions?.more }
	var onComments: (() -> Void)?
	var onToggleTitle: (() -> Void)?
	var onOpenCollection: (() -> Void)?
	var onHeroHeight: ((CGFloat) -> Void)?

	private let rootStack = UIStackView()
	private let bodyStack = UIStackView()
	private let heroCollectionLine = VideoCollectionInlineButton()
	private let heroTitle = UIButton(type: .system)
	private let titleLine = UIStackView()
	private let comments = DetailActionPillControl()
	private let actionScroll = UIScrollView()
	private var actionWidth: NSLayoutConstraint!
	private var inlineWidth: NSLayoutConstraint!
	private var inlineMinWidth: NSLayoutConstraint!

	private let authorRow = UIStackView()
	private let authorSpacer = UIView()
	private let profileControl = UIButton(type: .custom)
	private let avatarView = UIImageView()
	private let authorNameLabel = UILabel()
	private let followButton = ContentActionButton(type: .custom)

	private let actionSurface = UIView()
	private let actionStack = UIStackView()
	private let likePill = TripleComboPillControl()
	private let dislikePill = DetailActionPillControl()
	private let coinPill = DetailActionPillControl()
	private let favPill = DetailActionPillControl()
	private let sharePill = DetailActionPillControl()
	private let watchPill = DetailActionPillControl()
	private var onlinePills: [UIView] { [likePill, dislikePill, coinPill, favPill, sharePill, watchPill] }
	private var offlineActions: OfflineActions?
	private var presentation: DetailStagePresentation?
	private var currentHeroTitle: UIKitVideoTitleStatsCell.Model?

	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!

	private var onOpenUser: (() -> Void)?
	private var onToggleFollow: (() -> Void)?
	private var onToggleLike: (() -> Void)?
	private var onToggleDislike: (() -> Void)?
	private var onTripleCombo: (() -> Void)?
	private var onTapCoin: (() -> Void)?
	private var onTapFavorite: (() -> Void)?
	private var onLongPressFavorite: (() -> Void)?
	private var onTapShare: (() -> Void)?
	private var onToggleWatchLater: (() -> Void)?

	private struct TypographyTraitKey: Equatable {
		let contentSizeCategory: UIContentSizeCategory
		let horizontalSizeClass: UIUserInterfaceSizeClass
		let verticalSizeClass: UIUserInterfaceSizeClass
		let legibilityWeight: UILegibilityWeight
	}

	private var currentModel: Model?
	private var lastConfiguredTraits: TypographyTraitKey?
	private var lastConfiguredAccent: UIColor?
	private var isPreviewingTripleCharge = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		avatarView.contentMode = .scaleAspectFill
		avatarView.backgroundColor = .tertiarySystemFill
		avatarView.layer.cornerRadius = 19
		avatarView.layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
		avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.28).cgColor
		avatarView.clipsToBounds = true
		avatarView.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			avatarView.widthAnchor.constraint(equalToConstant: 38),
			avatarView.heightAnchor.constraint(equalToConstant: 38),
		])

		authorNameLabel.textColor = .label
		authorNameLabel.accessibilityIdentifier = "videoDetail.authorName"
		authorNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let minimumNameWidth = authorNameLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
		minimumNameWidth.priority = .init(950)
		minimumNameWidth.isActive = true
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

		authorSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
		authorSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
		authorSpacer.isHidden = true

		authorRow.axis = .horizontal
		authorRow.alignment = .center
		authorRow.spacing = 10
		authorRow.addArrangedSubview(profileControl)
		authorRow.addArrangedSubview(followButton)
		authorRow.addArrangedSubview(authorSpacer)

		actionSurface.backgroundColor = .clear
		actionSurface.translatesAutoresizingMaskIntoConstraints = false

		actionStack.axis = .horizontal
		actionStack.alignment = .fill
		actionStack.distribution = .fillEqually
		actionStack.spacing = 0
		actionStack.translatesAutoresizingMaskIntoConstraints = false
		for pill in onlinePills {
			actionStack.addArrangedSubview(pill)
		}
		actionSurface.addSubview(actionStack)
		NSLayoutConstraint.activate([
			actionStack.topAnchor.constraint(equalTo: actionSurface.topAnchor, constant: 2),
			actionStack.bottomAnchor.constraint(equalTo: actionSurface.bottomAnchor, constant: -2),
			actionStack.leadingAnchor.constraint(equalTo: actionSurface.leadingAnchor),
			actionStack.trailingAnchor.constraint(equalTo: actionSurface.trailingAnchor),
		])

		likePill.onTap = { [weak self] in self?.onToggleLike?() }
		likePill.onTripleCombo = { [weak self] in self?.onTripleCombo?() }
		likePill.onHoldProgressChanged = { [weak self] progress in
			self?.applyTripleChargePreview(progress: progress)
		}
		dislikePill.accessibilityIdentifier = "videoDetail.dislike"
		dislikePill.addTarget(self, action: #selector(handleDislike), for: .touchUpInside)
		coinPill.addTarget(self, action: #selector(handleCoin), for: .touchUpInside)
		favPill.addTarget(self, action: #selector(handleFavorite), for: .touchUpInside)
		let favHold = UILongPressGestureRecognizer(target: self, action: #selector(handleFavoriteLongPress(_:)))
		favHold.minimumPressDuration = 0.45
		favPill.addGestureRecognizer(favHold)
		sharePill.addTarget(self, action: #selector(handleShare), for: .touchUpInside)
		watchPill.addTarget(self, action: #selector(handleWatchLater), for: .touchUpInside)

		sharePill.accessibilityIdentifier = "videoDetail.share"

		heroTitle.contentHorizontalAlignment = .leading
		heroTitle.accessibilityIdentifier = "videoDetail.heroTitle"
		heroTitle.addAction(UIAction { [weak self] _ in
			guard self?.currentHeroTitle?.canExpand == true else { return }
			self?.onToggleTitle?()
		}, for: .touchUpInside)
		heroTitle.addInteraction(UIContextMenuInteraction(delegate: self))
		comments.accessibilityIdentifier = "videoDetail.comments"
		comments.accessibilityLabel = String(localized: "Comments")
		comments.addAction(UIAction { [weak self] _ in self?.onComments?() }, for: .touchUpInside)
		comments.isHidden = true
		actionStack.insertArrangedSubview(comments, at: 0)
		actionScroll.showsHorizontalScrollIndicator = false
		actionScroll.contentInsetAdjustmentBehavior = .never
		actionScroll.delaysContentTouches = false
		actionScroll.addSubview(actionSurface)
		let guide = actionScroll.contentLayoutGuide
		actionWidth = actionSurface.widthAnchor.constraint(equalTo: actionScroll.frameLayoutGuide.widthAnchor)
		inlineWidth = actionScroll.widthAnchor.constraint(equalToConstant: 0)
		inlineWidth.priority = .init(700)
		inlineMinWidth = actionScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 240)
		inlineMinWidth.priority = .init(850)
		NSLayoutConstraint.activate([
			actionSurface.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			actionSurface.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
			actionSurface.topAnchor.constraint(equalTo: guide.topAnchor),
			actionSurface.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
			actionSurface.heightAnchor.constraint(equalTo: actionScroll.frameLayoutGuide.heightAnchor),
			actionWidth,
		])
		bodyStack.addArrangedSubview(authorRow)
		bodyStack.addArrangedSubview(actionScroll)
		rootStack.axis = .vertical
		rootStack.spacing = AppSpacing.s
		rootStack.isLayoutMarginsRelativeArrangement = true
		rootStack.insetsLayoutMarginsFromSafeArea = false
		rootStack.layer.cornerRadius = AppRadius.panel
		rootStack.layer.cornerCurve = .continuous
		heroCollectionLine.isHidden = true
		heroCollectionLine.onTap = { [weak self] in self?.onOpenCollection?() }
		titleLine.spacing = AppSpacing.s
		titleLine.alignment = .center
		heroTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		titleLine.addArrangedSubview(heroTitle)
		rootStack.addArrangedSubview(heroCollectionLine)
		rootStack.addArrangedSubview(titleLine)
		rootStack.addArrangedSubview(bodyStack)
		rootStack.setCustomSpacing(4, after: heroCollectionLine)
		rootStack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(rootStack)

		leadingConstraint = rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
		trailingConstraint = rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)

		let bottom = rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
		bottom.priority = .init(999)
		NSLayoutConstraint.activate([
			rootStack.topAnchor.constraint(equalTo: contentView.topAnchor),
			bottom,
			leadingConstraint,
			trailingConstraint,
		])

		applyActionSurfaceColors()
		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoCreatorActionsCell, _) in
			self.applyActionSurfaceColors()
			self.refreshTypographyForTraitChange()
		}
	}

	private func refreshTypographyForTraitChange() {
		let traits = traitCollection
		let traitKey = TypographyTraitKey(
			contentSizeCategory: traits.preferredContentSizeCategory,
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass,
			legibilityWeight: traits.legibilityWeight
		)
		guard lastConfiguredTraits != traitKey else { return }
		lastConfiguredTraits = traitKey
		if let model = currentModel {
			configureLayout(
				presentation: model.presentation, singleRow: model.singleRow,
				title: model.heroTitle, commentCount: model.commentCount,
				hidesInlineActions: model.hidesInlineActions
			)
			configureAuthor(model.ownerName, canOpen: model.ownerMid > 0)
			if let isFollowing = model.isFollowing {
				followButton.configuration = FollowButtonStyle(following: isFollowing, traits: traits).configuration
			}
			measureInlineActions()
		} else if offlineActions != nil {
			authorNameLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .semibold, traitCollection: traits)
		}
	}

	private func applyActionSurfaceColors() {
		avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.28).resolvedColor(with: traitCollection).cgColor
		rootStack.layer.borderColor = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if presentation == .hero, bounds.height > 0 { onHeroHeight?(bounds.height) }
	}

	private func configureLayout(
		presentation: DetailStagePresentation?, singleRow inline: Bool,
		title: UIKitVideoTitleStatsCell.Model?, commentCount: Int?,
		hidesInlineActions: Bool = false
	) {
		self.presentation = presentation
		let hero = presentation == .hero
		let wide = presentation != nil
		let margins = NSDirectionalEdgeInsets(top: AppSpacing.m, leading: AppSpacing.l,
											  bottom: AppSpacing.m, trailing: AppSpacing.l)
		rootStack.directionalLayoutMargins = hero ? margins : .zero
		rootStack.backgroundColor = hero ? .secondarySystemGroupedBackground : .clear
		titleLine.isHidden = !hero
		titleLine.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
		titleLine.alignment = titleLine.axis == .vertical ? .leading : .center
		heroTitle.isHidden = !hero
		currentHeroTitle = hero ? title : nil
		if hero, let collection = title?.collection {
			heroCollectionLine.isHidden = false
			heroCollectionLine.configure(collection)
		} else {
			heroCollectionLine.isHidden = true
		}
		if let title {
			var config = UIButton.Configuration.plain()
			config.baseForegroundColor = .label
			config.contentInsets = .zero
			let font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traitCollection)
			config.attributedTitle = AttributedString(title.title, attributes: AttributeContainer([.font: font]))
			config.titleLineBreakMode = .byTruncatingTail
			config.image = title.canExpand ? UIImage(systemName: title.isExpanded ? "chevron.up" : "chevron.down") : nil
			config.preferredSymbolConfigurationForImage = .init(textStyle: .footnote)
			config.imagePlacement = .trailing
			config.imagePadding = 8
			heroTitle.configuration = config
			heroTitle.isEnabled = true
			heroTitle.accessibilityHint = title.canExpand
				? (title.isExpanded ? String(localized: "Show Less") : String(localized: "Show More"))
				: nil
		}
		let inline = inline && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		comments.isHidden = !hero || commentCount == nil
		comments.setHorizontalPill(wide, compactHorizontal: inline)
		if let count = commentCount {
			comments.configure(
				icon: "text.bubble",
				label: FormatUtils.viewCount(count),
				isActive: false,
				showsCaption: true,
				compact: false,
				accessibilityLabel: String(localized: "Comments"),
				accessibilityValue: String(count)
			)
		}
		bodyStack.axis = inline ? .horizontal : .vertical
		bodyStack.alignment = inline ? .center : .fill
		bodyStack.spacing = wide ? 12 : 14
		authorSpacer.isHidden = !inline
		authorNameLabel.setContentHuggingPriority(inline ? .defaultHigh : .defaultLow, for: .horizontal)
		authorNameLabel.setContentCompressionResistancePriority(inline ? .init(800) : .defaultLow, for: .horizontal)
		actionScroll.isHidden = hidesInlineActions
		inlineWidth.isActive = inline && !hidesInlineActions
		inlineMinWidth.isActive = inline && !hidesInlineActions
		actionWidth.isActive = !wide && !hidesInlineActions
		actionScroll.isScrollEnabled = wide && !hidesInlineActions
		actionStack.spacing = wide ? (inline ? 6 : 8) : 0
		actionStack.distribution = wide ? .fill : .fillEqually
		if let offlineActions {
			for button in offlineActions.buttons { button.setHorizontalPill(wide, compactHorizontal: inline) }
		} else {
			let ordered: [UIView] = inline
				? [likePill, coinPill, favPill, comments, sharePill, watchPill, dislikePill]
				: [comments, likePill, dislikePill, coinPill, favPill, sharePill, watchPill]
			if actionStack.arrangedSubviews != ordered {
				for view in ordered {
					actionStack.removeArrangedSubview(view)
					actionStack.addArrangedSubview(view)
				}
			}
			likePill.setHorizontalPill(wide, compactHorizontal: inline)
			for button in [dislikePill, coinPill, favPill, sharePill, watchPill] {
				button.setHorizontalPill(wide, compactHorizontal: inline)
			}
		}
	}

	private func configureAuthor(_ name: String, canOpen: Bool) {
		authorNameLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .semibold, traitCollection: traitCollection)
		authorNameLabel.text = name
		profileControl.isEnabled = canOpen
		profileControl.accessibilityLabel = name
		profileControl.accessibilityTraits = (canOpen || offlineActions == nil) ? .button : .staticText
	}

	private func measureInlineActions() {
		guard inlineWidth.isActive else { return }
		inlineWidth.constant = ceil(actionStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}


	override func prepareForReuse() {
		super.prepareForReuse()
		clearActions()
		onToggleTitle = nil
		onOpenCollection = nil
		onHeroHeight = nil
		onComments = nil
	}

	private func clearActions() {
		presentation = nil
		currentModel = nil
		lastConfiguredTraits = nil
		lastConfiguredAccent = nil
		isPreviewingTripleCharge = false
		avatarView.kf.cancelDownloadTask()
		avatarView.kf.setImage(with: nil as URL?)
		likePill.cancelHold()
		followButton.layer.removeAllAnimations()
		followButton.transform = .identity
		for pill in actionStack.arrangedSubviews {
			pill.layer.removeAllAnimations()
			pill.transform = .identity
			pill.alpha = 1.0
		}
		onOpenUser = nil
		onToggleFollow = nil
		onToggleLike = nil
		onToggleDislike = nil
		onTripleCombo = nil
		onTapCoin = nil
		onTapFavorite = nil
		onLongPressFavorite = nil
		onTapShare = nil
		onToggleWatchLater = nil
		offlineActions?.reset()
		actionScroll.contentOffset = .zero
	}

	func configure(
		model: Model,
		animated: Bool = false,
		onOpenUser: @escaping () -> Void,
		onToggleFollow: @escaping () -> Void,
		onToggleLike: @escaping () -> Void,
		onToggleDislike: (() -> Void)? = nil,
		onTripleCombo: @escaping () -> Void,
		onTapCoin: @escaping () -> Void,
		onTapFavorite: @escaping () -> Void,
		onLongPressFavorite: (() -> Void)? = nil,
		onTapShare: @escaping () -> Void,
		onToggleWatchLater: @escaping () -> Void
	) {
		if let controls = offlineActions {
			clearActions()
			for pill in controls.buttons { pill.removeFromSuperview() }
			offlineActions = nil
			for pill in onlinePills { actionStack.addArrangedSubview(pill) }
			profileControl.accessibilityIdentifier = nil
		}
		let previous = self.currentModel
		if previous?.videoKey != model.videoKey {
			likePill.cancelHold()
			actionScroll.contentOffset = .zero
		}
		self.currentModel = model
		self.onOpenUser = onOpenUser
		self.onToggleFollow = onToggleFollow
		self.onToggleLike = onToggleLike
		self.onToggleDislike = onToggleDislike
		self.onTripleCombo = onTripleCombo
		self.onTapCoin = onTapCoin
		self.onTapFavorite = onTapFavorite
		self.onLongPressFavorite = onLongPressFavorite
		self.onTapShare = onTapShare
		self.onToggleWatchLater = onToggleWatchLater

		leadingConstraint.constant = model.horizontalInset
		trailingConstraint.constant = -model.horizontalInset

		let traits = traitCollection
		let currentAccent = UIColor.biliAccent
		let traitKey = TypographyTraitKey(
			contentSizeCategory: traits.preferredContentSizeCategory,
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass,
			legibilityWeight: traits.legibilityWeight
		)
		let traitsChanged = lastConfiguredTraits != traitKey
		let accentChanged = lastConfiguredAccent != currentAccent
		lastConfiguredTraits = traitKey
		lastConfiguredAccent = currentAccent
		let forceConfigure = previous == nil || traitsChanged || accentChanged || previous?.presentation != model.presentation
		if forceConfigure || previous?.heroTitle != model.heroTitle || previous?.commentCount != model.commentCount
			|| previous?.singleRow != model.singleRow
			|| previous?.hidesInlineActions != model.hidesInlineActions
			|| previous?.compactActions != model.compactActions {
			configureLayout(presentation: model.presentation, singleRow: model.singleRow,
							title: model.heroTitle, commentCount: model.commentCount,
							hidesInlineActions: model.hidesInlineActions)
		}

		if forceConfigure || previous?.ownerName != model.ownerName || previous?.ownerMid != model.ownerMid {
			configureAuthor(model.ownerName, canOpen: model.ownerMid > 0)
		}

		let scale = traits.displayScale > 0 ? traits.displayScale : 2
		if previous?.ownerAvatarURL != model.ownerAvatarURL || avatarView.image == nil {
			if previous?.ownerAvatarURL != model.ownerAvatarURL {
				avatarView.kf.cancelDownloadTask()
				avatarView.image = nil
			}
			if !model.ownerAvatarURL.isEmpty {
				let resized = model.ownerAvatarURL.httpsURL.biliResized(
					toPixel: CGSize(width: 36 * scale, height: 36 * scale)
				)
				if let url = URL(string: resized) {
					avatarView.kf.setImage(
						with: url,
						options: [
							.processor(DownsamplingImageProcessor(size: CGSize(width: 36, height: 36))),
							.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
							.scaleFactor(scale),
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
						self.followButton.configuration = FollowButtonStyle(following: isFollowing, traits: traits).configuration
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
		if forceConfigure || compactChanged
			|| previous?.isDisliked != model.isDisliked {
			dislikePill.configure(
				icon: model.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
				label: String(localized: "Dislike"),
				isActive: model.isDisliked,
				showsCaption: model.presentation == nil,
				compact: model.compactActions,
				bounce: animated && sameVideo && previous?.isDisliked != model.isDisliked,
				accessibilityLabel: model.isDisliked ? String(localized: "Remove Dislike") : String(localized: "Dislike"),
				accessibilityValue: nil
			)
		}
		if forceConfigure || compactChanged || isPreviewingTripleCharge
			|| previous?.coinCount != model.coinCount
			|| previous?.isCoined != model.isCoined {
			coinPill.configure(
				icon: ContentActionKind.coin.symbol(active: model.isCoined),
				label: FormatUtils.viewCount(model.coinCount),
				isActive: model.isCoined,
				showsCaption: true,
				compact: model.compactActions,
				bounce: animated && sameVideo && previous?.isCoined != model.isCoined,
				accessibilityLabel: ContentActionKind.coin.title,
				accessibilityValue: "\(model.coinCount)"
			)
		}
		if forceConfigure || compactChanged || isPreviewingTripleCharge
			|| previous?.favoriteCount != model.favoriteCount
			|| previous?.isFavorited != model.isFavorited {
			favPill.configure(
				icon: ContentActionKind.favorite.symbol(active: model.isFavorited),
				label: FormatUtils.viewCount(model.favoriteCount),
				isActive: model.isFavorited,
				showsCaption: true,
				compact: model.compactActions,
				bounce: animated && sameVideo && previous?.isFavorited != model.isFavorited,
				accessibilityLabel: ContentActionKind.favorite.title,
				accessibilityValue: "\(model.favoriteCount)"
			)
		}
		if forceConfigure || compactChanged
			|| previous?.shareCount != model.shareCount
			|| previous?.hasShared != model.hasShared {
			sharePill.configure(
				icon: ContentActionKind.share.symbol(),
				label: FormatUtils.viewCount(model.shareCount),
				isActive: false,
				showsCaption: true,
				compact: model.compactActions,
				bounce: animated && sameVideo && previous?.hasShared != model.hasShared,
				accessibilityLabel: ContentActionKind.share.title,
				accessibilityValue: "\(model.shareCount)"
			)
		}
		if forceConfigure || compactChanged
			|| previous?.isInWatchLater != model.isInWatchLater {
			watchPill.configure(
				icon: model.isInWatchLater ? "clock.fill" : "clock",
				label: String(localized: "Watch"),
				isActive: model.isInWatchLater,
				showsCaption: true,
				compact: model.compactActions,
				bounce: animated && sameVideo && previous?.isInWatchLater != model.isInWatchLater,
				accessibilityLabel: String(localized: "Watch Later"),
				accessibilityValue: nil
			)
		}
		measureInlineActions()
	}

	private func applyTripleChargePreview(progress: CGFloat) {
		guard let model = currentModel else { return }
		isPreviewingTripleCharge = progress > 0
		let preview = TripleComboPreview(coined: model.isCoined, favorited: model.isFavorited, progress: progress)
		coinPill.configure(
			icon: ContentActionKind.coin.symbol(active: preview.coin),
			label: FormatUtils.viewCount(model.coinCount),
			isActive: preview.coin,
			showsCaption: true,
			compact: model.compactActions,
			accessibilityLabel: ContentActionKind.coin.title,
			accessibilityValue: "\(model.coinCount)"
		)
		favPill.configure(
			icon: ContentActionKind.favorite.symbol(active: preview.favorite),
			label: FormatUtils.viewCount(model.favoriteCount),
			isActive: preview.favorite,
			showsCaption: true,
			compact: model.compactActions,
			accessibilityLabel: ContentActionKind.favorite.title,
			accessibilityValue: "\(model.favoriteCount)"
		)
	}

	@objc private func handleOpenUser() { onOpenUser?() }
	@objc private func handleToggleFollow() { onToggleFollow?() }
	@objc private func handleDislike() { onToggleDislike?() }
	@objc private func handleCoin() { onTapCoin?() }
	@objc private func handleFavorite() { onTapFavorite?() }
	@objc private func handleFavoriteLongPress(_ gesture: UILongPressGestureRecognizer) {
		guard gesture.state == .began else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		(onLongPressFavorite ?? onTapFavorite)?()
	}
	@objc private func handleShare() {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		onTapShare?()
	}
	@objc private func handleWatchLater() { onToggleWatchLater?() }

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let title = currentHeroTitle?.title, !title.isEmpty else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return nil }
			return UIMenu(children: TextCopyMenu.actions(text: title, sourceView: self.heroTitle))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: heroTitle)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: heroTitle)
	}
}

extension UIKitVideoCreatorActionsCell {
	// Keep the controls with menus separate from the online long-press and triple-combo recognizers.
	@MainActor
	private final class OfflineActions {
		let timer = DetailActionPillControl()
		let order = DetailActionPillControl()
		let deleteAfter = DetailActionPillControl()
		let original = DetailActionPillControl()
		let more = DetailActionPillControl()
		var buttons: [DetailActionPillControl] { [timer, order, deleteAfter, original, more] }
		var identity: String?
		var avatarURL: URL?
		var onOpenOriginal: (() -> Void)?
		var onToggleDeletion: (() -> Void)?

		init() {
			timer.accessibilityIdentifier = "offlinePlayer.sleepTimer"
			order.accessibilityIdentifier = "offlinePlaylist.orderMenu"
			deleteAfter.accessibilityIdentifier = "offlinePlayer.deleteAfterWatching"
			original.accessibilityIdentifier = "offlinePlayer.openOriginal"
			more.accessibilityIdentifier = "offlinePlayer.more"
			for button in [timer, order, more] { button.showsMenuAsPrimaryAction = true }
			original.addAction(UIAction { [weak self] _ in self?.onOpenOriginal?() }, for: .touchUpInside)
			deleteAfter.addAction(UIAction { [weak self] _ in
				guard let toggle = self?.onToggleDeletion else { return }
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				toggle()
			}, for: .touchUpInside)
		}

		func reset() {
			identity = nil
			avatarURL = nil
			onOpenOriginal = nil
			onToggleDeletion = nil
			for button in [timer, order, more] { button.menu = nil }
		}

		func configure(data: OfflineMetadata, wide: Bool, sleepMenu: UIMenu, orderMenu: UIMenu, moreMenu: UIMenu) {
			onOpenOriginal = data.onOpenOriginal
			onToggleDeletion = data.onToggleDeleteAfterWatching
			timer.menu = sleepMenu
			order.menu = orderMenu
			more.menu = moreMenu
			timer.isEnabled = !sleepMenu.children.isEmpty
			order.isEnabled = !orderMenu.children.isEmpty
			more.isEnabled = !moreMenu.children.isEmpty
			deleteAfter.isEnabled = onToggleDeletion != nil
			original.isEnabled = onOpenOriginal != nil

			let active = data.sleepTimerOption != .off
			let timerName = String(localized: "Sleep Timer")
			let badge = active ? (data.sleepTimerBadge ?? data.sleepTimerOption.label) : nil
			let timerLabel = wide ? timerName : String(localized: "Timer")
			timer.configure(icon: active ? "moon.zzz.fill" : "moon.zzz",
							label: !wide && data.sleepTimerOption == .endOfVideo ? timerLabel : (badge ?? timerLabel),
							isActive: active, showsCaption: true, compact: !wide,
							accessibilityLabel: timerName, accessibilityValue: badge)
			order.configure(icon: data.orderOption.systemImage,
							label: wide ? data.orderOption.label : String(localized: "Order"),
							isActive: data.orderOption != .sequential, showsCaption: true, compact: !wide,
							accessibilityLabel: String(localized: "Playback Order"),
							accessibilityValue: data.orderOption.label)
			let deleteLabel = String(localized: "Delete After")
			deleteAfter.configure(icon: data.deleteAfterWatching ? "clock.badge.checkmark.fill" : "clock.badge.xmark",
								  label: wide ? deleteLabel : String(localized: "Auto-Delete"),
								  isActive: data.deleteAfterWatching, showsCaption: true, compact: !wide,
								  accessibilityLabel: deleteLabel)
			let name = data.isBangumi ? String(localized: "Original Bangumi") : String(localized: "Original Video")
			original.configure(icon: "arrow.up.forward.square",
							   label: wide ? name : String(localized: "Watch Online"),
							   isActive: false, showsCaption: true, compact: !wide, accessibilityLabel: name)
			let moreLabel = String(localized: "More")
			more.configure(icon: "ellipsis", label: moreLabel, isActive: false,
						   showsCaption: true, compact: !wide, accessibilityLabel: moreLabel)
		}
	}

	func configureOffline(
		data: OfflineMetadata, row: OfflineCreatorRow,
		sleepMenu: UIMenu, orderMenu: UIMenu, moreMenu: UIMenu,
		hidesInlineActions: Bool = false, onToggleTitle: @escaping () -> Void
	) {
		let title = row.title
		let columnWidth = row.columnWidth
		let presentation = data.presentation
		let avatarURL = row.avatar
		let controls: OfflineActions
		if let offlineActions {
			controls = offlineActions
		} else {
			clearActions()
			for pill in onlinePills { pill.removeFromSuperview() }
			controls = OfflineActions()
			offlineActions = controls
			for button in controls.buttons { actionStack.addArrangedSubview(button) }
			followButton.isHidden = true
			profileControl.accessibilityIdentifier = "offlinePlayer.ownerProfile"
		}
		let newItem = controls.identity != data.identityKey
		if newItem {
			actionScroll.contentOffset = .zero
			controls.identity = data.identityKey
		}
		self.onToggleTitle = onToggleTitle
		onComments = nil
		onOpenUser = data.onOpenOwner
		let fallback = data.isBangumi ? String(localized: "Bangumi") : String(localized: "Unknown Uploader")
		configureAuthor(data.ownerName.isEmpty ? fallback : data.ownerName, canOpen: onOpenUser != nil)

		let localAvatar = avatarURL?.isFileURL == true ? avatarURL : nil
		if newItem || controls.avatarURL != localAvatar {
			controls.avatarURL = localAvatar
			let placeholder = UIImage(systemName: data.isBangumi ? "tv.circle.fill" : "person.crop.circle.fill")?
				.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
			avatarView.kf.setImage(
				with: localAvatar, placeholder: placeholder,
				options: [
					.processor(DownsamplingImageProcessor(size: CGSize(width: 36, height: 36))),
					.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
					.scaleFactor(UIKitCoverPipeline.resolvedDisplayScale(for: avatarView)),
					.cacheMemoryOnly, .transition(.fade(0.15)),
				]
			)
		}
		let inset = title.horizontalInset
		leadingConstraint.constant = inset
		trailingConstraint.constant = -inset
		let hero = presentation == .hero
		let wide = presentation != nil
		let single = wide && Self.fitsSingleRow(
			width: columnWidth,
			inset: inset,
			hero: hero,
			accessibilityCategory: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		)
		configureLayout(presentation: presentation, singleRow: single, title: hero ? title : nil,
						commentCount: nil, hidesInlineActions: hidesInlineActions)
		controls.configure(data: data, wide: wide, sleepMenu: sleepMenu, orderMenu: orderMenu, moreMenu: moreMenu)
		measureInlineActions()
	}
}

@MainActor
private extension UIButton {
	func styleWideAction(_ stack: UIStackView, active: Bool) {
		let wide = stack.axis == .horizontal
		let fill: UIColor = ContentActionStyle.fill(active: active, accent: .biliAccent)
		stack.backgroundColor = wide ? fill : .clear
		stack.layer.borderWidth = wide ? AppStroke.hairlineWidth : 0
		let stroke: UIColor = ContentActionStyle.stroke(active: active, accent: .biliAccent)
		stack.layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
		stack.layer.cornerRadius = wide ? ContentActionStyle.capsuleHeight / 2 : 0
		invalidateIntrinsicContentSize()
	}
}

private extension UIStackView {
	func setPillLayout(_ horizontal: Bool, compactHorizontal: Bool = false) {
		axis = horizontal ? .horizontal : .vertical
		spacing = horizontal ? (compactHorizontal ? 5 : ContentActionStyle.iconSpacing) : AppSpacing.micro
		isLayoutMarginsRelativeArrangement = horizontal
		insetsLayoutMarginsFromSafeArea = false
		let inset: CGFloat = compactHorizontal ? 11 : ContentActionStyle.horizontalInset
		directionalLayoutMargins = horizontal ? .init(top: 0, leading: inset, bottom: 0, trailing: inset) : .zero
	}
}

@MainActor
final class DetailActionPillControl: ContentActionButton {
	private let stack = UIStackView()
	private lazy var pillHeight = stack.heightAnchor.constraint(equalToConstant: ContentActionStyle.capsuleHeight)

	func setHorizontalPill(_ horizontal: Bool, compactHorizontal: Bool = false) {
		stack.setPillLayout(horizontal, compactHorizontal: compactHorizontal)
		pillHeight.isActive = horizontal
		invalidateIntrinsicContentSize()
	}

	override var intrinsicContentSize: CGSize {
		guard stack.axis == .horizontal else { return super.intrinsicContentSize }
		let width = ceil(stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width) + 2
		return CGSize(width: max(44, width), height: ContentActionStyle.rowHeight)
	}
	private let iconView = UIImageView()
	private let labelView = UILabel()

	private var isActiveState = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		layer.cornerRadius = AppRadius.control
		layer.cornerCurve = .continuous
		isAccessibilityElement = true
		accessibilityTraits = .button

		iconView.contentMode = .scaleAspectFit
		iconView.isUserInteractionEnabled = false
		iconView.setContentHuggingPriority(.required, for: .vertical)
		iconView.setContentCompressionResistancePriority(.required, for: .vertical)

		labelView.numberOfLines = 1
		labelView.textAlignment = .center
		labelView.adjustsFontSizeToFitWidth = true
		labelView.minimumScaleFactor = 0.80
		labelView.isUserInteractionEnabled = false
		labelView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = AppSpacing.micro
		stack.isUserInteractionEnabled = false
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(labelView)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: ContentActionStyle.rowHeight),
			stack.centerXAnchor.constraint(equalTo: centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: centerYAnchor),
			stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 2),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
		])

		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DetailActionPillControl, _) in
			self.applySurfaceColors(animated: false)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}


	override var scalesOnPress: Bool { true }

	func configure(
		icon: String,
		label: String,
		isActive: Bool,
		showsCaption: Bool,
		compact: Bool,
		portrait: Bool = false,
		bounce: Bool = false,
		accessibilityLabel: String? = nil,
		accessibilityValue: String? = nil
	) {
		self.isActiveState = isActive

		let accent = UIColor.biliAccent
		let iconFg: UIColor = isActive ? accent : .label
		let labelFg: UIColor = portrait ? .white.withAlphaComponent(0.92) : (isActive ? accent : .secondaryLabel)

		iconView.image = UIImage(
			systemName: icon,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: portrait ? 22 : (stack.axis == .horizontal ? 17 : 19), weight: isActive || portrait ? .semibold : .regular)
		)
		iconView.tintColor = iconFg

		labelView.isHidden = !showsCaption
		labelView.font = ContentActionStyle.font(horizontal: stack.axis == .horizontal, active: isActive, traits: traitCollection)
		labelView.textColor = stack.axis == .horizontal ? iconFg : labelFg
		labelView.text = label

		if let accessibilityLabel {
			self.accessibilityLabel = accessibilityLabel
		}
		self.accessibilityValue = accessibilityValue
		self.accessibilityTraits = isActive ? [.button, .selected] : [.button]

		let animateBounce = bounce && !UIAccessibility.isReduceMotionEnabled
		applySurfaceColors(animated: animateBounce)
		if animateBounce {
			iconView.playPopBounce()
		}
	}

	private func applySurfaceColors(animated: Bool) {
		backgroundColor = .clear
		styleWideAction(stack, active: isActiveState)
	}
}

@MainActor
final class TripleComboPillControl: ContentActionButton {
	enum Style { case detail, portrait }
	private let style: Style
	private var holdThresholdSeconds: Double { style == .portrait ? 0.15 : 0.24 }
	private var chargeDurationSeconds: Double { style == .portrait ? 0.70 : 0.75 }
	private static let rewindDurationSeconds: Double = 0.16
	private static let strokeAnimationKey = "tripleComboStrokeEnd"

	var onTap: (() -> Void)?
	var onTripleCombo: (() -> Void)?
	var onHoldProgressChanged: ((CGFloat) -> Void)?

	private let stack = UIStackView()
	private lazy var pillHeight = stack.heightAnchor.constraint(equalToConstant: ContentActionStyle.capsuleHeight)

	func setHorizontalPill(_ horizontal: Bool, compactHorizontal: Bool = false) {
		stack.setPillLayout(horizontal, compactHorizontal: compactHorizontal)
		pillHeight.isActive = horizontal
		invalidateIntrinsicContentSize()
	}

	override var intrinsicContentSize: CGSize {
		guard stack.axis == .horizontal else { return super.intrinsicContentSize }
		return CGSize(width: ceil(stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width) + 2, height: ContentActionStyle.rowHeight)
	}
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

	init(style: Style = .detail) {
		self.style = style
		super.init(frame: .zero)
		if style == .portrait {
			overrideUserInterfaceStyle = .dark
			layer.shadowColor = UIColor.black.cgColor
			layer.shadowRadius = 3
			layer.shadowOpacity = 0.5
			layer.shadowOffset = CGSize(width: 0, height: 1)
		}
		layer.cornerRadius = AppRadius.control
		layer.cornerCurve = .continuous
		isAccessibilityElement = true
		accessibilityLabel = ContentActionKind.like.title
		accessibilityHint = String(localized: "Hold for Triple Combo")
		accessibilityTraits = .button

		iconContainer.translatesAutoresizingMaskIntoConstraints = false
		iconContainer.isUserInteractionEnabled = false
		NSLayoutConstraint.activate([
			iconContainer.widthAnchor.constraint(equalToConstant: 26),
			iconContainer.heightAnchor.constraint(equalToConstant: 26),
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
		labelView.textAlignment = .center
		labelView.adjustsFontSizeToFitWidth = true
		labelView.minimumScaleFactor = 0.80
		labelView.isUserInteractionEnabled = false

		stack.axis = .vertical
		stack.alignment = .center
		stack.spacing = AppSpacing.micro
		stack.isUserInteractionEnabled = false
		stack.addArrangedSubview(iconContainer)
		stack.addArrangedSubview(labelView)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: ContentActionStyle.rowHeight),
			stack.centerXAnchor.constraint(equalTo: centerXAnchor),
			stack.centerYAnchor.constraint(equalTo: centerYAnchor),
			stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 2),
			stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
		])

		accessibilityCustomActions = [
			UIAccessibilityCustomAction(name: String(localized: "Triple Combo")) { [weak self] _ in
				guard let self, self.isEnabled, self.onTripleCombo != nil else { return false }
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
		let path = UIBezierPath(
			arcCenter: CGPoint(x: 13, y: 13),
			radius: 12,
			startAngle: -.pi / 2,
			endAngle: .pi * 1.5,
			clockwise: true
		).cgPath
		trackLayer.path = path
		progressLayer.path = path
	}

	override var scalesOnPress: Bool { true }
	override var suppressesPressFeedback: Bool { isCharging }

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

	override func accessibilityActivate() -> Bool {
		guard isEnabled, let onTap else { return false }
		onTap()
		return true
	}

	func cancelHold() {
		holdTask?.cancel()
		holdTask = nil
		rewindHideTask?.cancel()
		rewindHideTask = nil
		let wasCharging = isCharging
		isCharging = false
		didFireTripleCombo = false
		cancelledByMovement = true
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
		if onTripleCombo != nil { startHoldSequence() }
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
		}
		if (!wasCharging || style == .portrait), !fired, !movedAway, let touch,
		   bounds.insetBy(dx: -16, dy: -16).contains(touch.location(in: self)) {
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
		let thresholdNs = UInt64(holdThresholdSeconds * 1_000_000_000)
		holdTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: thresholdNs)
			guard !Task.isCancelled, let self else { return }

			self.beginChargingRing()

			let reduceMotion = UIAccessibility.isReduceMotionEnabled
			let hapticSteps = 12
			let stepDuration = self.chargeDurationSeconds / Double(hapticSteps)
			let stepNs = UInt64(stepDuration * 1_000_000_000)
			for step in 1...hapticSteps {
				guard !Task.isCancelled else { return }
				let progress = CGFloat(step) / CGFloat(hapticSteps)
				self.onHoldProgressChanged?(progress)
				PlayerHapticsManager.shared.updateTripleComboHold(progress: progress)
				if step < hapticSteps || self.style == .portrait {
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
			strokeAnim.duration = chargeDurationSeconds
			strokeAnim.timingFunction = CAMediaTimingFunction(name: .linear)
			progressLayer.add(strokeAnim, forKey: Self.strokeAnimationKey)

			UIView.animate(
				withDuration: chargeDurationSeconds,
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
		let accent = UIColor.biliAccent
		let iconFg: UIColor = active ? accent : (style == .portrait ? .white : .label)
		let labelFg: UIColor = style == .portrait ? .white.withAlphaComponent(0.92) : (active ? accent : .secondaryLabel)

		backgroundColor = .clear

		iconView.image = UIImage(
			systemName: ContentActionKind.like.symbol(active: active),
			withConfiguration: UIImage.SymbolConfiguration(pointSize: style == .portrait ? (isCharging ? 17 : 22) : (stack.axis == .horizontal ? 17 : 19),
														  weight: active || style == .portrait ? .semibold : .regular)
		)
		iconView.tintColor = iconFg

		trackLayer.strokeColor = accent.withAlphaComponent(0.22).cgColor
		progressLayer.strokeColor = accent.cgColor

		labelView.font = ContentActionStyle.font(horizontal: stack.axis == .horizontal, active: active, traits: traitCollection)
		labelView.textColor = stack.axis == .horizontal ? iconFg : labelFg
		if style == .detail { styleWideAction(stack, active: active) }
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

	private struct TraitKey: Equatable {
		let contentSizeCategory: UIContentSizeCategory
		let horizontalSizeClass: UIUserInterfaceSizeClass
		let verticalSizeClass: UIUserInterfaceSizeClass
		let legibilityWeight: UILegibilityWeight
	}

	private var staff: [VideoInfo.StaffMember] = []
	private var lastHorizontalInset: CGFloat = 16
	private var lastTraitKey: TraitKey?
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

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoJointCreatorsCell, _) in
			guard !self.staff.isEmpty, let onOpenUser = self.onOpenUser else { return }
			self.configure(staff: self.staff, horizontalInset: self.lastHorizontalInset, onOpenUser: onOpenUser)
		}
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
		lastHorizontalInset = horizontalInset
		headerLeading.constant = horizontalInset
		headerTrailing.constant = -horizontalInset
		chipsLeading.constant = horizontalInset
		chipsTrailing.constant = -horizontalInset

		let traits = traitCollection
		titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traits)
		countLabel.font = UIKitFeedFont.font(for: .messageMeta, weight: .medium, traitCollection: traits)
		countLabel.text = "\(staff.count)"

		let traitKey = TraitKey(
			contentSizeCategory: traits.preferredContentSizeCategory,
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass,
			legibilityWeight: traits.legibilityWeight
		)
		if self.staff == staff, lastTraitKey == traitKey, !chipsStack.arrangedSubviews.isEmpty {
			return
		}
		lastTraitKey = traitKey
		let changedIDs = self.staff.map(\.mid) != staff.map(\.mid)
		self.staff = staff
		if changedIDs { scrollView.setContentOffset(.zero, animated: false) }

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
							.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
							.scaleFactor(scale),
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
	private var rawDescLinks: [String: URL] = [:]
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

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoDescriptionCell, _) in
			guard !self.rawDesc.isEmpty, self.rawDesc != "-" else { return }
			let font = UIKitFeedFont.font(for: .screenSummary, traitCollection: self.traitCollection)
			self.descTextView.attributedText = Self.buildAttributedDescription(
				self.rawDesc,
				links: self.rawDescLinks,
				font: font
			)
		}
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
		onSelectTag: @escaping (VideoTag) -> Void,
		allowsTagInteraction: Bool = true
	) {
		self.rawDesc = desc
		self.rawDescLinks = descLinks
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
		tagFlowView.isUserInteractionEnabled = allowsTagInteraction
		tagFlowView.isAccessibilityElement = !allowsTagInteraction
		tagFlowView.accessibilityLabel = allowsTagInteraction ? nil : normalTags.map(\.tagName).joined(separator: ", ")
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
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
			guard let self else { return nil }
			return UIMenu(children: TextCopyMenu.actions(text: text, sourceView: self.descTextView))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: descTextView)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		TextContextMenuPreview.makePreview(for: descTextView)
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
	private var currentTags: [UIKitVideoDetailHeaderRow.TagSignature] = []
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
		let signatures = tags.map(UIKitVideoDetailHeaderRow.TagSignature.init)
		let unchanged = signatures == currentTags && buttons.count == tags.count
		if !unchanged {
			currentTags = signatures
			currentTagNames = tags.map(\.tagName)

			buttons.forEach { $0.removeFromSuperview() }
			buttons.removeAll(keepingCapacity: true)

			let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
			for tag in tags {
				let button = UIButton(type: .system)
				var cfg = UIButton.Configuration.plain()
				cfg.cornerStyle = .fixed
				cfg.background.cornerRadius = AppRadius.thumbnail
				cfg.contentInsets = NSDirectionalEdgeInsets(
					top: Self.verticalPadding,
					leading: Self.horizontalPadding,
					bottom: Self.verticalPadding,
					trailing: Self.horizontalPadding
				)
				cfg.baseForegroundColor = .secondaryLabel
				cfg.background.backgroundColor = .quaternarySystemFill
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
final class VideoEpisodeCardCell: UICollectionViewCell {
	static let reuseIdentifier = "VideoEpisodeCardCell"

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
		cardButton.layer.cornerRadius = AppRadius.featuredCard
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
			badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor),
			badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor),
			badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor),
			badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor),
		])

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
			weight: .regular
		)
		durationLabel.textColor = .secondaryLabel
		durationLabel.numberOfLines = 1

		sectionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		currentTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		for label in [sectionLabel, badgeLabel, durationLabel, currentTitleLabel, allLabel] {
			label.adjustsFontForContentSizeCategory = true
		}
		let metaSpacer = UIView()
		metaSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

		let topMeta = UIStackView(arrangedSubviews: [sectionLabel, badgeContainer, durationLabel, metaSpacer])
		topMeta.axis = .horizontal
		topMeta.alignment = .center
		topMeta.spacing = 6

		currentTitleLabel.font = UIFont.systemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
			weight: .semibold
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
		allLabel.textColor = .biliAccent
		allLabel.setContentHuggingPriority(.required, for: .horizontal)

		chevronView.image = UIImage(
			systemName: "chevron.forward",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
		)
		chevronView.tintColor = .biliAccent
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
			row.leadingAnchor.constraint(equalTo: cardButton.leadingAnchor, constant: AppSpacing.inset),
			row.trailingAnchor.constraint(equalTo: cardButton.trailingAnchor, constant: -AppSpacing.inset),
		])

		updateTextLayout()
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
			(cell: VideoEpisodeCardCell, _) in cell.updateTextLayout()
		}
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: VideoEpisodeCardCell, _) in
			self.applyBorderColor()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}


	private func updateTextLayout() {
		let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		currentTitleLabel.numberOfLines = large ? 2 : 1
		allLabel.isHidden = large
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
		cardButton.layer.borderColor = AppStroke.cardBorder(for: traitCollection).cgColor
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
		badgeContainer.backgroundColor = .clear

		allLabel.textColor = accent
		chevronView.tintColor = accent
		durationLabel.text = model.durationText
		durationLabel.isHidden = (model.durationText ?? "").isEmpty
		currentTitleLabel.text = model.currentItemTitle

		cardButton.accessibilityLabel = [model.sectionTitle, model.progressBadge, model.currentItemTitle, model.durationText]
			.compactMap { $0 }.joined(separator: ", ")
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

@MainActor
final class UIKitVideoDockedEpisodeBarCell: UICollectionViewCell {
	static let reuseIdentifier = "UIKitVideoDockedEpisodeBarCell"

	struct Model: Equatable {
		let actionTitle: String
		let sectionTitle: String
		let progressBadge: String
		let durationText: String?
		let currentItemTitle: String
		let horizontalInset: CGFloat
	}

	private let button = UIButton(type: .system)
	private let progress = UILabel()
	private let current = UILabel()
	private let action = UILabel()
	private let details = UIStackView()
	private var onTap: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		button.translatesAutoresizingMaskIntoConstraints = false
		button.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
		contentView.addSubview(button)

		progress.textColor = .biliAccent
		progress.font = .preferredFont(forTextStyle: .subheadline)
		progress.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
		current.textColor = .label
		current.font = .preferredFont(forTextStyle: .subheadline)
		current.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		action.textColor = .secondaryLabel
		action.font = .preferredFont(forTextStyle: .footnote)
		action.setContentHuggingPriority(.required, for: .horizontal)
		action.setContentCompressionResistancePriority(.required, for: .horizontal)
		for label in [progress, current, action] {
			label.adjustsFontForContentSizeCategory = true
			label.isAccessibilityElement = false
		}
		details.addArrangedSubview(progress)
		details.addArrangedSubview(current)
		let chevron = UIImageView(image: UIImage(systemName: "chevron.forward",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
		chevron.tintColor = .tertiaryLabel
		chevron.setContentHuggingPriority(.required, for: .horizontal)
		chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
		let row = UIStackView(arrangedSubviews: [details, action, chevron])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 6
		row.isUserInteractionEnabled = false
		row.translatesAutoresizingMaskIntoConstraints = false
		button.addSubview(row)
		let margins = contentView.layoutMarginsGuide
		contentView.insetsLayoutMarginsFromSafeArea = false
		NSLayoutConstraint.activate([
			button.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
			button.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
			button.topAnchor.constraint(equalTo: contentView.topAnchor),
			button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			row.leadingAnchor.constraint(equalTo: button.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: button.trailingAnchor),
			row.centerYAnchor.constraint(equalTo: button.centerYAnchor),
			row.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: 6)
		])
		updateTextLayout()
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
			(cell: UIKitVideoDockedEpisodeBarCell, _) in cell.updateTextLayout()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	private func updateTextLayout() {
		let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		details.axis = large ? .vertical : .horizontal
		details.alignment = large ? .leading : .center
		details.spacing = large ? 3 : 8
		current.numberOfLines = large ? 2 : 1
		action.isHidden = large
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onTap = nil
	}

	func configure(model: Model, onTap: @escaping () -> Void) {
		self.onTap = onTap
		contentView.directionalLayoutMargins = .init(top: 0, leading: model.horizontalInset,
													 bottom: 0, trailing: model.horizontalInset)
		progress.text = model.progressBadge
		current.text = model.currentItemTitle
		action.text = model.actionTitle
		button.accessibilityLabel = [model.sectionTitle, model.progressBadge, model.currentItemTitle, model.durationText]
			.compactMap { $0 }.joined(separator: ", ")
		button.accessibilityHint = String(localized: "All")
	}
}

// MARK: - 6. Hot Comments Preview Card Cell

@MainActor
final class UIKitVideoHotCommentsCardCell: UICollectionViewCell {
	static let reuseIdentifier = "UIKitVideoHotCommentsCardCell"
	typealias Model = HotCommentsCardView.Model
	private let card = HotCommentsCardView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		card.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(card)
		NSLayoutConstraint.activate([
			card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			card.topAnchor.constraint(equalTo: contentView.topAnchor),
			card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func prepareForReuse() {
		super.prepareForReuse()
		card.reset()
	}

	func configure(model: Model, onOpenComments: @escaping () -> Void) {
		card.configure(model: model, onOpenComments: onOpenComments)
	}
}

@MainActor
final class HotCommentsCardView: UIView {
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
		let loadFailed: Bool
		let previews: [CommentPreview]
		let horizontalInset: CGFloat

		init(
			comments: [CommentResult.CommentItem], total: Int, isLoading: Bool,
			loadFailed: Bool = false, horizontalInset: CGFloat = 0
		) {
			self.total = total
			self.isLoading = isLoading
			self.loadFailed = loadFailed
			self.horizontalInset = horizontalInset
			previews = comments.prefix(2).map {
				CommentPreview(id: $0.rpid, authorName: $0.member.uname, avatarURL: $0.member.avatar,
							   messageText: $0.content.displayMessage, emotes: $0.content.emoteURLs)
			}
		}
	}

	private let cardControl = UIButton(type: .custom)
	private let rootStack = UIStackView()
	private let titleLabel = UILabel()
	private let countLabel = UILabel()
	private let chevronView = UIImageView()
	private let bodyStack = UIStackView()

	private struct ConfigSignature: Equatable {
		let model: Model
		let userInterfaceStyle: UIUserInterfaceStyle
		let preferredContentSizeCategory: UIContentSizeCategory
		let horizontalSizeClass: UIUserInterfaceSizeClass
		let verticalSizeClass: UIUserInterfaceSizeClass
		let displayScale: CGFloat
		let accessibilityContrast: UIAccessibilityContrast
		let legibilityWeight: UILegibilityWeight
		let reduceTransparency: Bool
	}

	private struct BodySignature: Equatable {
		let isLoading: Bool
		let loadFailed: Bool
		let skeletonCount: Int
		let previews: [CommentPreview]
		let fontSize: CGFloat
		let scale: CGFloat
		let legibilityWeight: UILegibilityWeight
	}

	private var leadingConstraint: NSLayoutConstraint!
	private var trailingConstraint: NSLayoutConstraint!
	private var onOpenComments: (() -> Void)?
	private var emoteLoadTask: Task<Void, Never>?
	private var lastConfigSignature: ConfigSignature?
	private var lastBodySignature: BodySignature?
	private var model: Model?
	private var avatars: [UIImageView] = []

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		cardControl.backgroundColor = .clear
		cardControl.layer.cornerRadius = AppRadius.featuredCard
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
		addSubview(cardControl)

		titleLabel.text = String(localized: "Top Comments")
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.font = .preferredFont(forTextStyle: .headline)
		titleLabel.textColor = .label

		countLabel.textColor = .secondaryLabel
		countLabel.setContentHuggingPriority(.required, for: .horizontal)

		chevronView.image = UIImage(
			systemName: "chevron.forward",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
		)
		chevronView.tintColor = .biliAccent
		chevronView.setContentHuggingPriority(.required, for: .horizontal)

		let headerSpacer = UIView()
		headerSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

		let headerRow = UIStackView(arrangedSubviews: [titleLabel, headerSpacer, countLabel, chevronView])
		headerRow.axis = .horizontal
		headerRow.alignment = .center
		headerRow.spacing = 4

		bodyStack.axis = .vertical
		bodyStack.alignment = .fill
		bodyStack.spacing = AppSpacing.block

		rootStack.axis = .vertical
		rootStack.alignment = .fill
		rootStack.spacing = 12
		rootStack.isUserInteractionEnabled = false
		rootStack.addArrangedSubview(headerRow)
		rootStack.addArrangedSubview(bodyStack)
		rootStack.translatesAutoresizingMaskIntoConstraints = false
		cardControl.addSubview(rootStack)

		leadingConstraint = cardControl.leadingAnchor.constraint(equalTo: leadingAnchor)
		trailingConstraint = cardControl.trailingAnchor.constraint(equalTo: trailingAnchor)

		NSLayoutConstraint.activate([
			cardControl.topAnchor.constraint(equalTo: topAnchor),
			cardControl.bottomAnchor.constraint(equalTo: bottomAnchor),
			leadingConstraint,
			trailingConstraint,

			rootStack.topAnchor.constraint(equalTo: cardControl.topAnchor, constant: AppSpacing.block),
			rootStack.bottomAnchor.constraint(equalTo: cardControl.bottomAnchor, constant: -AppSpacing.block),
			rootStack.leadingAnchor.constraint(equalTo: cardControl.leadingAnchor, constant: 16),
			rootStack.trailingAnchor.constraint(equalTo: cardControl.trailingAnchor, constant: -16),
		])

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitDisplayScale.self,
			UITraitAccessibilityContrast.self,
			UITraitLegibilityWeight.self,
		]) { (self: HotCommentsCardView, _) in
			guard let model = self.model, let action = self.onOpenComments else { return }
			self.configure(model: model, onOpenComments: action)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}


	private func cancelImages() {
		emoteLoadTask?.cancel()
		emoteLoadTask = nil
		avatars.forEach { $0.kf.cancelDownloadTask() }
		avatars.removeAll()
	}

	func reset() {
		cancelImages()
		model = nil
		onOpenComments = nil
		lastConfigSignature = nil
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
		cardControl.layer.borderColor = AppStroke.cardBorder(for: traitCollection).cgColor
	}

	func configure(model: Model, onOpenComments: @escaping () -> Void) {
		self.model = model
		self.onOpenComments = onOpenComments

		let traits = traitCollection
		let configSignature = ConfigSignature(
			model: model,
			userInterfaceStyle: traits.userInterfaceStyle,
			preferredContentSizeCategory: traits.preferredContentSizeCategory,
			horizontalSizeClass: traits.horizontalSizeClass,
			verticalSizeClass: traits.verticalSizeClass,
			displayScale: traits.displayScale,
			accessibilityContrast: traits.accessibilityContrast,
			legibilityWeight: traits.legibilityWeight,
			reduceTransparency: UIAccessibility.isReduceTransparencyEnabled
		)
		if lastConfigSignature == configSignature, !bodyStack.arrangedSubviews.isEmpty {
			return
		}
		lastConfigSignature = configSignature

		if leadingConstraint.constant != model.horizontalInset {
			leadingConstraint.constant = model.horizontalInset
		}
		if trailingConstraint.constant != -model.horizontalInset {
			trailingConstraint.constant = -model.horizontalInset
		}

		applyBorderColor()

		let metaFont = UIKitFeedFont.font(for: .cardMeta, traitCollection: traits)
		let metaSemibold = UIKitFeedFont.font(for: .cardMeta, weight: .semibold, traitCollection: traits)
		let formattedTotal = FormatUtils.viewCount(model.total)
		countLabel.font = metaFont
		countLabel.text = formattedTotal
		chevronView.tintColor = .biliAccent
		var descriptions = model.previews.map { "\($0.authorName): \($0.messageText)" }
		if descriptions.isEmpty, model.loadFailed, !model.isLoading {
			descriptions.append(String(localized: "Couldn't load comments."))
		}
		cardControl.accessibilityValue = ([formattedTotal] + descriptions).joined(separator: ", ")

		let signature = BodySignature(
			isLoading: model.isLoading,
			loadFailed: model.loadFailed,
			skeletonCount: model.isLoading && model.previews.isEmpty ? min(2, max(0, model.total)) : 0,
			previews: model.previews, fontSize: metaFont.pointSize, scale: traits.displayScale,
			legibilityWeight: traits.legibilityWeight
		)
		if lastBodySignature == signature, !bodyStack.arrangedSubviews.isEmpty {
			return
		}
		lastBodySignature = signature

		cancelImages()
		invalidateIntrinsicContentSize()
		bodyStack.arrangedSubviews.forEach { bodyStack.removeArrangedSubview($0); $0.removeFromSuperview() }

		if model.previews.isEmpty {
			if signature.skeletonCount > 0 {
				for idx in 0..<signature.skeletonCount {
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
				if model.isLoading {
					lbl.text = String(localized: "Loading comments…")
				} else if model.loadFailed {
					lbl.text = String(localized: "Couldn't load comments.")
				} else {
					lbl.text = String(localized: "No Comments Yet")
				}
				row.addArrangedSubview(lbl)
				bodyStack.addArrangedSubview(row)
			}
			return
		}

		let scale = traits.displayScale > 0 ? traits.displayScale : 2
		let emoteHeight = metaFont.emoteBoxHeight
		let emoteBaseline = metaFont.emoteBaselineOffset
		var placeholderEmote: UIImage?
		var pendingEmotes: [(label: UILabel, text: String, images: [String: UIImage], missing: [String: String])] = []

		for (idx, preview) in model.previews.enumerated() {
			if idx > 0 { bodyStack.addArrangedSubview(makeDivider()) }
			let avatar = UIImageView()
			avatars.append(avatar)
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
							.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
							.scaleFactor(scale),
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
				var images: [String: UIImage] = [:]
				var missing: [String: String] = [:]
				for (token, url) in preview.emotes where flattened.contains(token) {
					if let cached = EmoteImageLoader.shared.residentImage(for: url, height: emoteHeight, source: .original) {
						images[token] = cached.fittedInCommentEmoteBox(side: emoteHeight)
					} else {
						if placeholderEmote == nil {
							placeholderEmote = UIImage(
								systemName: "face.smiling",
								withConfiguration: UIImage.SymbolConfiguration(pointSize: emoteHeight * 0.78, weight: .regular)
							)?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
						}
						if let placeholderEmote {
							images[token] = placeholderEmote
						}
						missing[token] = url
					}
				}
				if !images.isEmpty || !missing.isEmpty {
					msgLbl.attributedText = Self.buildEmoteAttributedPreview(
						flattened,
						font: metaFont,
						emoteHeight: emoteHeight,
						emoteBaseline: emoteBaseline,
						images: images
					)
					if !missing.isEmpty {
						pendingEmotes.append((msgLbl, flattened, images, missing))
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
			// A newly inserted stack can be measured before its labels publish their intrinsic sizes.
			let lineHeight = ceil(metaSemibold.lineHeight) + ceil(metaFont.lineHeight) + textCol.spacing
			textCol.heightAnchor.constraint(greaterThanOrEqualToConstant: lineHeight).isActive = true

			bodyStack.addArrangedSubview(makePreviewRow(avatar: avatar, text: textCol))
		}

		if !pendingEmotes.isEmpty {
			let uniqueMissing = Set(pendingEmotes.flatMap { $0.missing.values })
			emoteLoadTask = Task { @MainActor [weak self] in
				let loaded = await withTaskGroup(of: (String, UIImage?).self, returning: [String: UIImage].self) { group in
					for url in uniqueMissing {
						group.addTask {
							let img = await EmoteImageLoader.shared.image(
								for: url,
								height: emoteHeight,
								scale: scale,
								source: .original
							)
							return (url, img)
						}
					}
					var result: [String: UIImage] = [:]
					for await (url, img) in group {
						if let img { result[url] = img }
					}
					return result
				}
				guard !Task.isCancelled, self != nil, !loaded.isEmpty else { return }
				for entry in pendingEmotes {
					var merged = entry.images
					var updated = false
					for (token, url) in entry.missing {
						if let img = loaded[url] {
							merged[token] = img.fittedInCommentEmoteBox(side: emoteHeight)
							updated = true
						}
					}
					if updated {
						entry.label.attributedText = Self.buildEmoteAttributedPreview(
							entry.text,
							font: metaFont,
							emoteHeight: emoteHeight,
							emoteBaseline: emoteBaseline,
							images: merged
						)
						entry.label.invalidateIntrinsicContentSize()
						entry.label.setNeedsDisplay()
					}
				}
			}
		}
	}

	private static func buildEmoteAttributedPreview(
		_ text: String,
		font: UIFont,
		emoteHeight: CGFloat,
		emoteBaseline: CGFloat,
		images: [String: UIImage]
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
			let token = String(tail[start...end])
			if let image = images[token] {
				if start > tail.startIndex {
					result.append(NSAttributedString(string: String(tail[..<start]), attributes: attrs))
				}
				let attachment = NSTextAttachment()
				attachment.image = image
				attachment.bounds = CGRect(x: 0, y: emoteBaseline, width: emoteHeight, height: emoteHeight)
				let piece = NSMutableAttributedString(attachment: attachment)
				piece.addAttributes(attrs, range: NSRange(location: 0, length: piece.length))
				result.append(piece)
				tail = tail[tail.index(after: end)...]
			} else {
				let afterOpen = tail.index(after: start)
				result.append(NSAttributedString(string: String(tail[..<afterOpen]), attributes: attrs))
				tail = tail[afterOpen...]
			}
		}
		if !tail.isEmpty {
			result.append(NSAttributedString(string: String(tail), attributes: attrs))
		}
		return result
	}

	private func makeDivider() -> UIView {
		let wrap = UIView()
		let line = UIView()
		line.backgroundColor = AppDivider.subtle.color
		line.translatesAutoresizingMaskIntoConstraints = false
		wrap.addSubview(line)
		NSLayoutConstraint.activate([
			line.topAnchor.constraint(equalTo: wrap.topAnchor),
			line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
			line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 38),
			line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
			AppDivider.constraint(for: line),
		])
		return wrap
	}

	// Keep both columns in the fitting chain even before newly inserted rows have laid out.
	private func makePreviewRow(avatar: UIView, text: UIView) -> UIView {
		let row = UIView()
		avatar.translatesAutoresizingMaskIntoConstraints = false
		text.translatesAutoresizingMaskIntoConstraints = false
		row.addSubview(avatar)
		row.addSubview(text)
		NSLayoutConstraint.activate([
			avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
			avatar.topAnchor.constraint(equalTo: row.topAnchor),
			avatar.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
			text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
			text.trailingAnchor.constraint(equalTo: row.trailingAnchor),
			text.topAnchor.constraint(equalTo: row.topAnchor),
			text.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
		])
		return row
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
		let preferredWidth = line2.widthAnchor.constraint(equalToConstant: first ? 200 : 164)
		preferredWidth.priority = .defaultHigh
		NSLayoutConstraint.activate([preferredWidth, line2.heightAnchor.constraint(equalToConstant: 11)])

		let textCol = UIStackView(arrangedSubviews: [line1, line2])
		textCol.axis = .vertical
		textCol.alignment = .leading
		textCol.spacing = 6

		return makePreviewRow(avatar: circle, text: textCol)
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

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitVideoHeaderSkeletonCell, _) in
			let traits = self.traitCollection
			self.previewTitleLabel.font = UIKitFeedFont.font(for: .editorialTitle, weight: .bold, traitCollection: traits)
			self.ownerPreviewLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .semibold, traitCollection: traits)
		}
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
			AppMotionPressureState.shared.detachPulse(from: contentView, key: Self.pulseKey)
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		AppMotionPressureState.shared.detachPulse(from: contentView, key: Self.pulseKey)
	}

	private func startPulseIfNeeded() {
		AppMotionPressureState.shared.attachPulse(
			to: contentView, key: Self.pulseKey, from: 0.85, to: 0.45, duration: 0.95, fallbackAlpha: 0.85
		)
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
		ownerPreviewLabel.font = UIKitFeedFont.font(for: .screenOwner, weight: .semibold, traitCollection: traits)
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

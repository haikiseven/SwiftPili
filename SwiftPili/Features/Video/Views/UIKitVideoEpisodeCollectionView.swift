import Kingfisher
import UIKit

// MARK: - Normalized Episode Item Model

struct UIKitVideoEpisodeItem: Equatable {
	enum Kind: Equatable {
		case part(
			badge: String,
			title: String,
			subtitle: String,
			showsGridSubtitle: Bool,
			durationText: String?
		)
		case seasonEpisode(
			badge: String,
			title: String,
			metaText: String,
			coverURL: String?,
			durationText: String?
		)
	}

	let id: String
	let isCurrent: Bool
	let kind: Kind
	var offlineAction: OfflineAction?
	var localCover: URL?

	enum OfflineAction: Equatable {
		case download, retry, downloading

		var symbol: String {
			switch self {
			case .download: "arrow.down.circle"
			case .retry: "arrow.clockwise"
			case .downloading: "clock"
			}
		}

		var label: String {
			switch self {
			case .download: String(localized: "Download")
			case .retry: String(localized: "Retry download")
			case .downloading: String(localized: "Download in progress")
			}
		}
	}
}

private extension UIImageView {
	func showEpisodeIndicator(for item: UIKitVideoEpisodeItem, playing: String, style: UIFont.TextStyle) {
		let action = item.offlineAction
		isHidden = action == nil && !item.isCurrent
		guard !isHidden else { return }
		image = UIImage(systemName: action?.symbol ?? playing,
						withConfiguration: UIImage.SymbolConfiguration(textStyle: style, scale: .medium))
		tintColor = action == nil ? .biliAccent : .secondaryLabel
	}
}

// MARK: - Pure UIKit Episode Collection View (List + Grid)

@MainActor
final class VideoEpisodeCollectionViewController: UIViewController,
	UICollectionViewDataSource, UICollectionViewDelegate
{
	private var collectionView: UICollectionView!
	private var items: [UIKitVideoEpisodeItem] = []
	private var displayMode: VideoEpisodeDrawerDisplayMode = .list
	private var gridColumnCount: Int = 2
	private var scrollContextKey: String = ""
	private var desiredBottomSafeAreaInset: CGFloat = 0
	private var pendingScrollTargetID: String?
	private var pendingResetToTopIfMissing = false
	private var hasPerformedInitialScroll = false
	private var onSelectIndex: ((Int) -> Void)?

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear

		collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
		collectionView.alwaysBounceVertical = true
		collectionView.keyboardDismissMode = .onDrag
		collectionView.registerUnavailableCell()
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.translatesAutoresizingMaskIntoConstraints = false

		collectionView.register(
			PartListEpisodeCell.self,
			forCellWithReuseIdentifier: PartListEpisodeCell.reuseIdentifier
		)
		collectionView.register(
			PartGridEpisodeCell.self,
			forCellWithReuseIdentifier: PartGridEpisodeCell.reuseIdentifier
		)
		collectionView.register(
			SeasonListEpisodeCell.self,
			forCellWithReuseIdentifier: SeasonListEpisodeCell.reuseIdentifier
		)
		collectionView.register(
			SeasonGridEpisodeCell.self,
			forCellWithReuseIdentifier: SeasonGridEpisodeCell.reuseIdentifier
		)

		view.addSubview(collectionView)
		NSLayoutConstraint.activate([
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		setContentScrollView(collectionView, for: .top)
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncAdditionalSafeAreaInsets()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		syncAdditionalSafeAreaInsets()
		if !hasPerformedInitialScroll,
		   collectionView.bounds.width > 1,
		   collectionView.bounds.height > 1 {
			performPendingScrollIfNeeded()
		}
	}

	private func syncAdditionalSafeAreaInsets() {
		let desiredAdditional = CollectionBottomInset.additional(
			required: desiredBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
			additionalSafeAreaInsets.bottom = desiredAdditional
		}
	}

	func update(
		items: [UIKitVideoEpisodeItem],
		displayMode: VideoEpisodeDrawerDisplayMode,
		gridColumnCount: Int,
		scrollToActiveID: String?,
		scrollContextKey: String,
		desiredBottomSafeAreaInset: CGFloat,
		onSelectIndex: @escaping (Int) -> Void
	) {
		loadViewIfNeeded()
		self.onSelectIndex = onSelectIndex
		self.desiredBottomSafeAreaInset = max(0, desiredBottomSafeAreaInset)
		syncAdditionalSafeAreaInsets()

		let modeChanged = self.displayMode != displayMode
		let columnsChanged = displayMode == .grid && self.gridColumnCount != max(1, gridColumnCount)
		let contextChanged = self.scrollContextKey != scrollContextKey
		let previous = self.items
		let itemsChanged = previous != items
		let loadedCount = collectionView.numberOfItems(inSection: 0)

		self.items = items
		self.displayMode = displayMode
		self.gridColumnCount = max(1, gridColumnCount)
		self.scrollContextKey = scrollContextKey

		collectionView.backgroundColor = .clear

		if modeChanged || contextChanged {
			hasPerformedInitialScroll = false
			pendingScrollTargetID = scrollToActiveID
			pendingResetToTopIfMissing = true
		} else if !hasPerformedInitialScroll {
			pendingScrollTargetID = scrollToActiveID
		}

		if modeChanged || columnsChanged || itemsChanged || contextChanged {
			if modeChanged && !UIAccessibility.isReduceMotionEnabled {
				let transition = CATransition()
				transition.type = .fade
				transition.duration = 0.18
				transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
				collectionView.layer.add(transition, forKey: "episodeModeFade")
			}
			UIView.performWithoutAnimation {
				if modeChanged || columnsChanged {
					collectionView.setCollectionViewLayout(makeLayout(), animated: false)
				}
				if !modeChanged, !columnsChanged, !contextChanged, previous.count == items.count,
				   loadedCount == previous.count,
				   zip(previous, items).allSatisfy({ $0.id == $1.id && $0.kind == $1.kind }) {
					let changed = items.indices.compactMap { items[$0] == previous[$0] ? nil : IndexPath(item: $0, section: 0) }
					collectionView.reconfigureItems(at: changed)
				} else {
					collectionView.reloadData()
				}
				performPendingScrollIfNeeded()
			}
		}
	}

	private func performPendingScrollIfNeeded() {
		guard !hasPerformedInitialScroll, !items.isEmpty,
			  collectionView.bounds.width > 1,
			  collectionView.bounds.height > 1 else { return }
		hasPerformedInitialScroll = true
		collectionView.layoutIfNeeded()

		if let targetID = pendingScrollTargetID,
		   let index = items.firstIndex(where: { $0.id == targetID }),
		   index < collectionView.numberOfItems(inSection: 0) {
			pendingResetToTopIfMissing = false
			collectionView.scrollToItem(
				at: IndexPath(item: index, section: 0),
				at: .centeredVertically,
				animated: false
			)
		} else if pendingResetToTopIfMissing {
			pendingResetToTopIfMissing = false
			let topY = -collectionView.adjustedContentInset.top
			collectionView.setContentOffset(CGPoint(x: 0, y: topY), animated: false)
		}
	}

	private func estimatedGridRowHeight(for traits: UITraitCollection) -> CGFloat {
		switch items.first?.kind {
		case .part(_, _, _, let showsGridSubtitle, _):
			let badgeFont = UIFont.monospacedDigitSystemFont(
				ofSize: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize,
				weight: .semibold
			)
			let subtitleHeight: CGFloat = showsGridSubtitle
				? (4 + UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight)
				: 0
			return max(showsGridSubtitle ? 60 : 44, ceil(20 + badgeFont.lineHeight + subtitleHeight + 2))

		case .seasonEpisode, .none:
			let badgeFont = UIFont.monospacedDigitSystemFont(
				ofSize: UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize,
				weight: .semibold
			)
			let titleFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
			return max(72, ceil(20 + badgeFont.lineHeight + 5 + max(30, titleFont.lineHeight * 2) + 2))
		}
	}

	static func readableColumns(preferred: Int, width: CGFloat, traits: UITraitCollection) -> Int {
		guard width.isFinite, width > 32, !traits.preferredContentSizeCategory.isAccessibilityCategory else { return 1 }
		let minimum = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: preferred >= 4 ? 72 : 136,
																		 compatibleWith: traits)
		// 16 pt margins and a 10 pt gap between adjacent cells.
		let capacity = floor((width - 32 + 10) / (minimum + 10))
		return max(1, Int(min(CGFloat(max(1, preferred)), capacity)))
	}

	private func makeLayout() -> UICollectionViewCompositionalLayout {
		let mode = displayMode
		let preferredColumns = max(1, gridColumnCount)
		return UICollectionViewCompositionalLayout { [weak self] _, env in
			switch mode {
			case .list:
				let itemSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(64)
				)
				let item = NSCollectionLayoutItem(layoutSize: itemSize)
				let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
				let section = NSCollectionLayoutSection(group: group)
				section.contentInsets = NSDirectionalEdgeInsets(
					top: 0,
					leading: 0,
					bottom: AppSpacing.l,
					trailing: 0
				)
				return section

			case .grid:
				let columns = Self.readableColumns(preferred: preferredColumns,
					width: env.container.effectiveContentSize.width, traits: env.traitCollection)
				let rowHeight = self?.estimatedGridRowHeight(for: env.traitCollection) ?? 72
				let itemSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
					heightDimension: .fractionalHeight(1.0)
				)
				let item = NSCollectionLayoutItem(layoutSize: itemSize)
				let groupSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(rowHeight)
				)
				let group = NSCollectionLayoutGroup.horizontal(
					layoutSize: groupSize,
					repeatingSubitem: item,
					count: columns
				)
				group.interItemSpacing = .fixed(10)
				let section = NSCollectionLayoutSection(group: group)
				section.interGroupSpacing = 10
				section.contentInsets = NSDirectionalEdgeInsets(
					top: 10,
					leading: 16,
					bottom: max(16, AppSpacing.l),
					trailing: 16
				)
				return section
			}
		}
	}

	// MARK: - UICollectionViewDataSource

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		items.count
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cellForItemAt indexPath: IndexPath
	) -> UICollectionViewCell {
		guard items.indices.contains(indexPath.item) else {
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		let item = items[indexPath.item]
		switch (displayMode, item.kind) {
		case (.list, .part(let badge, let title, _, _, let durationText)):
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: PartListEpisodeCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? PartListEpisodeCell else { return dequeued }
			cell.configure(
				badge: badge,
				title: title,
				durationText: durationText,
				item: item
			)
			return cell

		case (.grid, .part(let badge, _, let subtitle, let showsGridSubtitle, let durationText)):
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: PartGridEpisodeCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? PartGridEpisodeCell else { return dequeued }
			cell.configure(
				badge: badge,
				subtitle: subtitle,
				showsSubtitle: showsGridSubtitle,
				durationText: durationText,
				item: item
			)
			return cell

		case (.list, .seasonEpisode(let badge, let title, let metaText, let coverURL, let durationText)):
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: SeasonListEpisodeCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? SeasonListEpisodeCell else { return dequeued }
			cell.configure(
				badge: badge,
				title: title,
				metaText: metaText,
				coverURL: coverURL,
				durationText: durationText,
				item: item
			)
			return cell

		case (.grid, .seasonEpisode(let badge, let title, _, _, let durationText)):
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: SeasonGridEpisodeCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? SeasonGridEpisodeCell else { return dequeued }
			cell.configure(
				badge: badge,
				title: title,
				durationText: durationText,
				item: item
			)
			return cell
		}
	}

	// MARK: - UICollectionViewDelegate

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		guard indexPath.item < items.count else { return }
		onSelectIndex?(indexPath.item)
	}
}

// MARK: - Part List Cell

@MainActor
private final class PartListEpisodeCell: UICollectionViewCell {
	static let reuseIdentifier = "PartListEpisodeCell"

	private let badgeContainer = UIView()
	private let badgeLabel = UILabel()
	private let titleLabel = UILabel()
	private let durationLabel = UILabel()
	private let waveformIcon = UIImageView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		badgeContainer.layer.cornerRadius = 6
		badgeContainer.layer.cornerCurve = .continuous
		badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
		badgeContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

		badgeLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
			weight: .semibold
		)
		badgeLabel.translatesAutoresizingMaskIntoConstraints = false
		badgeContainer.addSubview(badgeLabel)
		let badgeWidth = badgeContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 46)
		badgeWidth.priority = .defaultHigh
		badgeLabel.textAlignment = .center
		NSLayoutConstraint.activate([
			badgeWidth,
			badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 4),
			badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -4),
			badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
			badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
		])

		titleLabel.numberOfLines = 2
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
			weight: .regular
		)
		durationLabel.textColor = .secondaryLabel
		durationLabel.setContentHuggingPriority(.required, for: .horizontal)
		durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		waveformIcon.tintColor = .biliAccent
		waveformIcon.setContentHuggingPriority(.required, for: .horizontal)
		waveformIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

		let row = UIStackView(arrangedSubviews: [badgeContainer, titleLabel, durationLabel, waveformIcon])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 10
		row.setCustomSpacing(14, after: badgeContainer)
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.65 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				contentView.alpha = targetAlpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.contentView.alpha = targetAlpha
				}
			}
		}
	}

	func configure(
		badge: String,
		title: String,
		durationText: String?,
		item: UIKitVideoEpisodeItem
	) {
		let isCurrent = item.isCurrent
		let accent = UIColor.biliAccent
		var background = UIBackgroundConfiguration.clear()
		background.backgroundInsets = .init(top: 2, leading: 8, bottom: 2, trailing: 8)
		background.cornerRadius = 12
		background.backgroundColor = isCurrent ? UIColor.label.withAlphaComponent(0.06) : .clear
		backgroundConfiguration = background

		badgeLabel.text = badge
		badgeLabel.textColor = isCurrent ? accent : .secondaryLabel
		badgeContainer.backgroundColor = isCurrent ? accent.withAlphaComponent(0.14) : .tertiarySystemFill

		let subheadlineSize = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
		titleLabel.font = .systemFont(ofSize: subheadlineSize, weight: isCurrent ? .semibold : .medium)
		titleLabel.textColor = isCurrent ? accent : .label
		titleLabel.text = title

		durationLabel.text = durationText
		durationLabel.isHidden = (durationText ?? "").isEmpty

		waveformIcon.showEpisodeIndicator(for: item, playing: "waveform", style: .caption1)

		isAccessibilityElement = true
		accessibilityValue = item.offlineAction?.label
		accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
		let parts = [badge, title, durationText].compactMap { $0 }.filter { !$0.isEmpty }
		accessibilityLabel = parts.joined(separator: ", ")
	}
}

// MARK: - Part Grid Cell

@MainActor
private final class PartGridEpisodeCell: UICollectionViewCell {
	static let reuseIdentifier = "PartGridEpisodeCell"

	private let cardView = UIView()
	private let playIcon = UIImageView()
	private let badgeLabel = UILabel()
	private let durationLabel = UILabel()
	private let subtitleLabel = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		cardView.layer.cornerRadius = AppRadius.control
		cardView.layer.cornerCurve = .continuous
		cardView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(cardView)

		playIcon.setContentHuggingPriority(.required, for: .horizontal)
		playIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

		badgeLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
			weight: .semibold
		)
		badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
		badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		let spacer = UIView()
		spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
			weight: .regular
		)
		durationLabel.setContentHuggingPriority(.required, for: .horizontal)
		durationLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

		let topRow = UIStackView(arrangedSubviews: [playIcon, badgeLabel, spacer, durationLabel])
		topRow.axis = .horizontal
		topRow.alignment = .center
		topRow.spacing = 4

		subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
		subtitleLabel.numberOfLines = 1
		subtitleLabel.lineBreakMode = .byTruncatingTail

		let vStack = UIStackView(arrangedSubviews: [topRow, subtitleLabel])
		vStack.axis = .vertical
		vStack.alignment = .fill
		vStack.spacing = 4
		vStack.translatesAutoresizingMaskIntoConstraints = false
		cardView.addSubview(vStack)

		NSLayoutConstraint.activate([
			cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
			cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

			vStack.topAnchor.constraint(greaterThanOrEqualTo: cardView.topAnchor, constant: 10),
			vStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
			vStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -10),
			vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
			vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		cardView.layer.removeAllAnimations()
		cardView.transform = .identity
		cardView.alpha = 1.0
	}

	override var isHighlighted: Bool {
		didSet {
			if UIAccessibility.isReduceMotionEnabled {
				cardView.alpha = isHighlighted ? 0.68 : 1.0
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.2,
				delay: 0,
				usingSpringWithDamping: 0.82,
				initialSpringVelocity: 0.3,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.cardView.transform = self.isHighlighted
					? CGAffineTransform(scaleX: 0.96, y: 0.96)
					: .identity
				self.cardView.alpha = self.isHighlighted ? 0.78 : 1.0
			}
		}
	}

	func configure(
		badge: String,
		subtitle: String,
		showsSubtitle: Bool,
		durationText: String?,
		item: UIKitVideoEpisodeItem
	) {
		let isCurrent = item.isCurrent
		let accent = UIColor.biliAccent
		cardView.backgroundColor = isCurrent ? accent.withAlphaComponent(0.14) : .quaternarySystemFill

		playIcon.showEpisodeIndicator(for: item, playing: "play.fill", style: .caption2)

		badgeLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize,
			weight: .semibold
		)
		badgeLabel.text = badge
		badgeLabel.textColor = isCurrent ? accent : .label

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection).pointSize,
			weight: .regular
		)
		durationLabel.text = durationText
		durationLabel.textColor = .secondaryLabel
		durationLabel.isHidden = (durationText ?? "").isEmpty

		subtitleLabel.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
		subtitleLabel.isHidden = !showsSubtitle
		subtitleLabel.text = subtitle.isEmpty ? " " : subtitle
		subtitleLabel.textColor = isCurrent ? .label : .secondaryLabel

		isAccessibilityElement = true
		accessibilityValue = item.offlineAction?.label
		accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
		let parts = [badge, showsSubtitle ? subtitle : nil, durationText].compactMap { $0 }.filter { !$0.isEmpty }
		accessibilityLabel = parts.joined(separator: ", ")
	}
}

// MARK: - Season List Cell

@MainActor
private final class SeasonListEpisodeCell: UICollectionViewCell {
	static let reuseIdentifier = "SeasonListEpisodeCell"

	private let thumbContainer = UIView()
	private let thumbImageView = UIImageView()
	private let fallbackBadgeLabel = UILabel()
	private let durationPill = UIKitDurationBadge()
	private let titleLabel = UILabel()
	private let metaLabel = UILabel()
	private let waveformIcon = UIImageView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		thumbContainer.backgroundColor = .tertiarySystemFill
		thumbContainer.layer.cornerRadius = AppRadius.thumbnail
		thumbContainer.layer.cornerCurve = .continuous
		thumbContainer.clipsToBounds = true
		thumbContainer.translatesAutoresizingMaskIntoConstraints = false

		thumbImageView.contentMode = .scaleAspectFill
		thumbImageView.translatesAutoresizingMaskIntoConstraints = false
		thumbContainer.addSubview(thumbImageView)

		fallbackBadgeLabel.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
		fallbackBadgeLabel.textColor = .secondaryLabel
		fallbackBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
		thumbContainer.addSubview(fallbackBadgeLabel)

		durationPill.translatesAutoresizingMaskIntoConstraints = false
		thumbContainer.addSubview(durationPill)

		NSLayoutConstraint.activate([
			thumbContainer.widthAnchor.constraint(equalToConstant: 96),
			thumbContainer.heightAnchor.constraint(equalToConstant: 54),

			thumbImageView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
			thumbImageView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),
			thumbImageView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
			thumbImageView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),

			fallbackBadgeLabel.centerXAnchor.constraint(equalTo: thumbContainer.centerXAnchor),
			fallbackBadgeLabel.centerYAnchor.constraint(equalTo: thumbContainer.centerYAnchor),

			durationPill.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -4),
			durationPill.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: -4),
		])

		titleLabel.numberOfLines = 2
		metaLabel.font = .preferredFont(forTextStyle: .caption1)
		metaLabel.adjustsFontForContentSizeCategory = true
		metaLabel.textColor = .secondaryLabel
		metaLabel.numberOfLines = 1

		let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel])
		textStack.axis = .vertical
		textStack.alignment = .fill
		textStack.spacing = 4
		textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		waveformIcon.tintColor = .biliAccent
		waveformIcon.setContentHuggingPriority(.required, for: .horizontal)
		waveformIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

		let row = UIStackView(arrangedSubviews: [thumbContainer, textStack, waveformIcon])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 12
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		thumbImageView.kf.cancelDownloadTask()
		thumbImageView.image = nil
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.65 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				contentView.alpha = targetAlpha
			} else {
				UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.contentView.alpha = targetAlpha
				}
			}
		}
	}

	func configure(
		badge: String,
		title: String,
		metaText: String,
		coverURL: String?,
		durationText: String?,
		item: UIKitVideoEpisodeItem
	) {
		let isCurrent = item.isCurrent
		let accent = UIColor.biliAccent
		var background = UIBackgroundConfiguration.clear()
		background.backgroundInsets = .init(top: 2, leading: 8, bottom: 2, trailing: 8)
		background.cornerRadius = 12
		background.backgroundColor = isCurrent ? UIColor.label.withAlphaComponent(0.06) : .clear
		backgroundConfiguration = background

		if let local = item.localCover, local.isFileURL {
			fallbackBadgeLabel.isHidden = true
			thumbImageView.kf.setImage(with: local, options: [
				.processor(DownsamplingImageProcessor(size: CGSize(width: 96, height: 54))),
				.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
				.scaleFactor(traitCollection.displayScale),
			])
		} else if let coverURL, !coverURL.isEmpty {
			fallbackBadgeLabel.isHidden = true
			let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
			let resized = coverURL.httpsURL.biliResized(
				toPixel: CGSize(width: 96 * scale, height: 54 * scale)
			)
			if let url = URL(string: resized) {
				thumbImageView.kf.setImage(
					with: url,
					options: [
						.processor(DownsamplingImageProcessor(size: CGSize(width: 96, height: 54))),
						.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
						.scaleFactor(scale),
						.transition(.fade(0.15)),
					]
				)
			}
		} else {
			thumbImageView.kf.cancelDownloadTask()
			thumbImageView.image = nil
			fallbackBadgeLabel.isHidden = false
			fallbackBadgeLabel.text = badge
		}

		durationPill.configure(text: durationText, traits: traitCollection)

		let subSize = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
		titleLabel.font = .systemFont(ofSize: subSize, weight: isCurrent ? .semibold : .medium)
		titleLabel.textColor = isCurrent ? accent : .label
		titleLabel.text = title

		metaLabel.text = metaText
		metaLabel.isHidden = metaText.isEmpty
		waveformIcon.showEpisodeIndicator(for: item, playing: "waveform", style: .subheadline)

		isAccessibilityElement = true
		accessibilityValue = item.offlineAction?.label
		accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
		let parts = [badge, title, metaText, durationText].compactMap { $0 }.filter { !$0.isEmpty }
		accessibilityLabel = parts.joined(separator: ", ")
	}
}

// MARK: - Season Grid Cell

@MainActor
private final class SeasonGridEpisodeCell: UICollectionViewCell {
	static let reuseIdentifier = "SeasonGridEpisodeCell"

	private let cardView = UIView()
	private let playIcon = UIImageView()
	private let badgeLabel = UILabel()
	private let durationLabel = UILabel()
	private let titleLabel = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		cardView.layer.cornerRadius = AppRadius.control
		cardView.layer.cornerCurve = .continuous
		cardView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(cardView)

		playIcon.setContentHuggingPriority(.required, for: .horizontal)
		playIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

		badgeLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
			weight: .semibold
		)
		badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
		badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		let spacer = UIView()
		spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
			weight: .regular
		)
		durationLabel.setContentHuggingPriority(.required, for: .horizontal)
		durationLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

		let topRow = UIStackView(arrangedSubviews: [playIcon, badgeLabel, spacer, durationLabel])
		topRow.axis = .horizontal
		topRow.alignment = .center
		topRow.spacing = 4

		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true

		let vStack = UIStackView(arrangedSubviews: [topRow, titleLabel])
		vStack.axis = .vertical
		vStack.alignment = .fill
		vStack.spacing = 5
		vStack.translatesAutoresizingMaskIntoConstraints = false
		cardView.addSubview(vStack)

		NSLayoutConstraint.activate([
			cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
			cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

			vStack.topAnchor.constraint(greaterThanOrEqualTo: cardView.topAnchor, constant: 10),
			vStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
			vStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -10),
			vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
			vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		cardView.layer.removeAllAnimations()
		cardView.transform = .identity
		cardView.alpha = 1.0
	}

	override var isHighlighted: Bool {
		didSet {
			if UIAccessibility.isReduceMotionEnabled {
				cardView.alpha = isHighlighted ? 0.68 : 1.0
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.2,
				delay: 0,
				usingSpringWithDamping: 0.82,
				initialSpringVelocity: 0.3,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.cardView.transform = self.isHighlighted
					? CGAffineTransform(scaleX: 0.96, y: 0.96)
					: .identity
				self.cardView.alpha = self.isHighlighted ? 0.78 : 1.0
			}
		}
	}

	func configure(
		badge: String,
		title: String,
		durationText: String?,
		item: UIKitVideoEpisodeItem
	) {
		let isCurrent = item.isCurrent
		let accent = UIColor.biliAccent
		cardView.backgroundColor = isCurrent ? accent.withAlphaComponent(0.14) : .quaternarySystemFill

		playIcon.showEpisodeIndicator(for: item, playing: "play.fill", style: .caption2)

		badgeLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize,
			weight: .semibold
		)
		badgeLabel.text = badge
		badgeLabel.textColor = isCurrent ? accent : .secondaryLabel

		durationLabel.font = UIFont.monospacedDigitSystemFont(
			ofSize: UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection).pointSize,
			weight: .regular
		)
		durationLabel.text = durationText
		durationLabel.textColor = .secondaryLabel
		durationLabel.isHidden = (durationText ?? "").isEmpty

		let captionSize = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
		titleLabel.font = .systemFont(ofSize: captionSize, weight: isCurrent ? .semibold : .regular)
		titleLabel.textColor = .label
		titleLabel.text = title

		isAccessibilityElement = true
		accessibilityValue = item.offlineAction?.label
		accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
		let parts = [badge, title, durationText].compactMap { $0 }.filter { !$0.isEmpty }
		accessibilityLabel = parts.joined(separator: ", ")
	}
}

private extension UIFont {
	func withWeight(_ weight: UIFont.Weight) -> UIFont {
		UIFont.systemFont(ofSize: pointSize, weight: weight)
	}
}

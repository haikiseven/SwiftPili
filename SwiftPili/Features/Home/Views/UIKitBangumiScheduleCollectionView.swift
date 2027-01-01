import UIKit

@MainActor
final class BangumiScheduleCollectionController: UIViewController,
	UICollectionViewDataSource,
	UICollectionViewDelegate,
	UICollectionViewDataSourcePrefetching,
	ZoomTransitionSourceProviding {
	private let zoomRegistry = ZoomSourceRegistry<Int>()

	func zoomTransitionSourceView(for token: UUID) -> UIView? {
		zoomRegistry.resolve(token: token) { [weak self] seasonID in
			guard let self, let collectionView else { return nil }
			for (section, group) in groups.enumerated() {
				if let item = group.episodes.firstIndex(where: { $0.seasonId == seasonID }),
				   let cell = collectionView.cellForItem(at: IndexPath(item: item, section: section)) {
					return (cell as? ZoomCoverCellProviding)?.zoomCoverView ?? cell.contentView
				}
			}
			return nil
		}
	}
	private var collectionView: UICollectionView!
	private let refreshControl = UIRefreshControl()
	private let prefetchCoordinator = UIKitPrefetchCoordinator()

	private var selectedDayKey: String?
	private var groups: [BangumiScheduleWindow.TimeGroup] = []
	private var followedIDs: Set<Int> = []
	private var isSelected = true
	private var desiredBottomSafeAreaInset: CGFloat = 0
	private var accentToken: ScheduleAccentToken?
	private var badgeRevision: UInt64 = 0
	var onSelectEpisode: ((TimelineEpisode) -> Void)?
	var onSelectEpisodeWithZoom: ((TimelineEpisode, RouteZoomSource) -> Void)?
	var onRefresh: (() -> Void)?
	private var lastColumns = 1
	private var margins = HomeFeedMargins(width: 0, division: nil)
	private let topFade = ScrollTopFade()

	func setTopFadeEnabled(_ enabled: Bool) {
		topFade.setEnabled(enabled)
	}

	static func scheduleColumns(width: CGFloat, margins: HomeFeedMargins) -> Int {
		if margins.divided { return 2 }
		return margins.contentWidth(width) >= 700 ? 2 : 1
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear
		view.trackDivisionLayout()

		collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
		collectionView.backgroundColor = .clear
		collectionView.alwaysBounceVertical = true
		collectionView.scrollsToTop = isSelected
		collectionView.registerUnavailableCell()
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.prefetchDataSource = self
		collectionView.register(
			BangumiScheduleEpisodeCell.self,
			forCellWithReuseIdentifier: BangumiScheduleEpisodeCell.reuseIdentifier
		)
		collectionView.register(
			BangumiScheduleTimeHeaderView.self,
			forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
			withReuseIdentifier: BangumiScheduleTimeHeaderView.reuseIdentifier
		)
		refreshControl.addAction(UIAction { [weak self] _ in
			self?.onRefresh?()
		}, for: .valueChanged)
		collectionView.refreshControl = refreshControl
		collectionView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(collectionView)

		NSLayoutConstraint.activate([
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		syncAdditionalSafeAreaInsets()
		setContentScrollView(collectionView, for: .bottom)
		topFade.attach(to: view, scrollView: collectionView)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: BangumiScheduleCollectionController, _) in
			page.topFade.updateColor()
		}
	}

	func endRefreshing() {
		refreshControl.endRefreshing()
	}

	func triggerProgrammaticRefresh() {
		guard isViewLoaded, onRefresh != nil else { return }
		let animated = !UIAccessibility.isReduceMotionEnabled
		if refreshControl.isRefreshing {
			let top = CGPoint(x: -collectionView.adjustedContentInset.left, y: -collectionView.adjustedContentInset.top)
			collectionView.setContentOffset(top, animated: animated)
			return
		}
		if PlayerPlaybackPreferences.interactionHapticsEnabled {
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
		}
		let refreshHeight = max(refreshControl.bounds.height, 60)
		let target = CGPoint(
			x: -collectionView.adjustedContentInset.left,
			y: -(collectionView.safeAreaInsets.top + collectionView.contentInset.top) - refreshHeight
		)
		refreshControl.beginRefreshing()
		collectionView.setContentOffset(target, animated: animated)
		onRefresh?()
	}

	func tearDown() {
		topFade.tearDown()
		onRefresh = nil
		onSelectEpisode = nil
		onSelectEpisodeWithZoom = nil
		endRefreshing()
		collectionView?.backgroundView = nil
		collectionView?.prefetchDataSource = nil
		collectionView?.delegate = nil
		collectionView?.dataSource = nil
		prefetchCoordinator.cancelAll()
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncAdditionalSafeAreaInsets()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		topFade.layout()
		syncAdditionalSafeAreaInsets()
		let safe = collectionView.safeAreaInsets
		let width = collectionView.bounds.width - safe.left - safe.right
		let padding = FeedColumnPolicy.scheduleMargin(for: width, divided: collectionView.activeVerticalDivision != nil)
		let next = HomeFeedMargins(in: collectionView, width: width - 2 * padding, inset: padding)
		let cols = Self.scheduleColumns(width: width, margins: next)
		if cols != lastColumns || margins != next {
			margins = next
			lastColumns = cols
			collectionView.collectionViewLayout.invalidateLayout()
		}
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		topFade.updateOpacity(for: scrollView)
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		isSelected = environment.isActive && environment.isTabSelected
		collectionView?.scrollsToTop = isSelected
		desiredBottomSafeAreaInset = environment.bottomSafeAreaInset
		syncAdditionalSafeAreaInsets()
	}

	func update(
		dayID: String?,
		groups: [BangumiScheduleWindow.TimeGroup],
		followedIDs: Set<Int>,
		accentToken: ScheduleAccentToken,
		feedback: UIContentUnavailableView?
	) {
		if collectionView.backgroundView !== feedback {
			collectionView.backgroundView = feedback
		}
		let dayChanged = selectedDayKey != nil && selectedDayKey != dayID
		selectedDayKey = dayID
		let groupsChanged = !Self.areGroupsEqual(self.groups, groups)
		let followedChanged = self.followedIDs != followedIDs
		let accentChanged = self.accentToken != nil && self.accentToken != accentToken
		self.groups = groups
		self.followedIDs = followedIDs
		self.accentToken = accentToken

		if dayChanged || groupsChanged {
			prefetchCoordinator.cancelAll()
			if dayChanged && !UIAccessibility.isReduceMotionEnabled, let collectionView {
				let transition = CATransition()
				transition.type = .fade
				transition.duration = 0.18
				transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
				collectionView.layer.add(transition, forKey: "scheduleDayFade")
			}
			collectionView?.reloadData()
			if dayChanged, let collectionView {
				let topY = -(collectionView.safeAreaInsets.top + collectionView.contentInset.top)
				collectionView.setContentOffset(CGPoint(x: -collectionView.adjustedContentInset.left, y: topY), animated: false)
			}
		} else if followedChanged || accentChanged {
			refreshVisibleBadges(includingHeaders: accentChanged)
		}
	}

	// Follow state and accent only change badges and tints, never a row's height,
	// so the views on screen are updated in place instead of reloading the list.
	private func refreshVisibleBadges(includingHeaders: Bool) {
		guard let collectionView else { return }
		badgeRevision &+= 1
		for case let cell as BangumiScheduleEpisodeCell in collectionView.visibleCells {
			guard let indexPath = collectionView.indexPath(for: cell) else { continue }
			configure(cell, at: indexPath)
		}
		guard includingHeaders else { return }
		let kind = UICollectionView.elementKindSectionHeader
		for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
			guard groups.indices.contains(indexPath.section),
				  let header = collectionView.supplementaryView(forElementKind: kind, at: indexPath)
					  as? BangumiScheduleTimeHeaderView else { continue }
			header.configure(pubTime: groups[indexPath.section].pubTime)
		}
	}

	private func configure(_ cell: BangumiScheduleEpisodeCell, at indexPath: IndexPath) {
		guard groups.indices.contains(indexPath.section),
			  groups[indexPath.section].episodes.indices.contains(indexPath.item) else { return }
		let episode = groups[indexPath.section].episodes[indexPath.item]
		cell.configure(episode: episode, isFollowed: followedIDs.contains(episode.seasonId))
		cell.badgeRevision = badgeRevision
	}

	private func syncAdditionalSafeAreaInsets() {
		guard isViewLoaded else { return }
		let desiredAdditional = CollectionBottomInset.additional(
			required: desiredBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		guard abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 else { return }
		additionalSafeAreaInsets.bottom = desiredAdditional
	}

	private static func areGroupsEqual(
		_ lhs: [BangumiScheduleWindow.TimeGroup],
		_ rhs: [BangumiScheduleWindow.TimeGroup]
	) -> Bool {
		guard lhs.count == rhs.count else { return false }
		for (a, b) in zip(lhs, rhs) {
			if a.id != b.id || a.pubTime != b.pubTime || a.episodes.count != b.episodes.count {
				return false
			}
			for (ea, eb) in zip(a.episodes, b.episodes) {
				if ea.id != eb.id
					|| ea.seasonId != eb.seasonId
					|| ea.title != eb.title
					|| ea.pubTime != eb.pubTime
					|| ea.isPublished != eb.isPublished
					|| ea.isDelayed != eb.isDelayed
					|| ea.delayReason != eb.delayReason
					|| ea.displayEpisodeIndex != eb.displayEpisodeIndex
					|| ea.displayFollows != eb.displayFollows
					|| ea.normalizedCoverURL != eb.normalizedCoverURL
				{
					return false
				}
			}
		}
		return true
	}

	private func makeLayout() -> UICollectionViewLayout {
		UICollectionViewCompositionalLayout { [weak self] _, env in
			guard let self else { return nil }
			let containerWidth = env.container.effectiveContentSize.width
			let columns = Self.scheduleColumns(width: containerWidth, margins: margins)
			let rtl = env.traitCollection.layoutDirection == .rightToLeft
			let horizontalPadding = FeedColumnPolicy.scheduleMargin(for: containerWidth, divided: collectionView.activeVerticalDivision != nil)

			// A one-line title leaves the 68 pt cover and its padding as the row height.
			let estimatedHeight = 68 + 2 * AppSpacing.m
			let itemSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
				heightDimension: .estimated(estimatedHeight)
			)
			let item = NSCollectionLayoutItem(layoutSize: itemSize)

			let groupSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(estimatedHeight)
			)
			let group = NSCollectionLayoutGroup.horizontal(
				layoutSize: groupSize,
				repeatingSubitem: item,
				count: columns
			)
			group.interItemSpacing = .fixed(margins.divided ? margins.spacing : AppSpacing.m)

			let section = NSCollectionLayoutSection(group: group)
			section.interGroupSpacing = AppSpacing.compactRow
			section.contentInsets = NSDirectionalEdgeInsets(
				top: AppSpacing.xs,
				leading: horizontalPadding + (rtl ? margins.right : margins.left),
				bottom: AppSpacing.m,
				trailing: horizontalPadding + (rtl ? margins.left : margins.right)
			)

			let headerSize = NSCollectionLayoutSize(
				widthDimension: .fractionalWidth(1.0),
				heightDimension: .estimated(36)
			)
			let header = NSCollectionLayoutBoundarySupplementaryItem(
				layoutSize: headerSize,
				elementKind: UICollectionView.elementKindSectionHeader,
				alignment: .top
			)
			section.boundarySupplementaryItems = [header]
			return section
		}
	}

	// MARK: - UICollectionViewDataSource & Delegate

	func numberOfSections(in collectionView: UICollectionView) -> Int {
		groups.count
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		groups[section].episodes.count
	}

	func collectionView(
		_ collectionView: UICollectionView,
		viewForSupplementaryElementOfKind kind: String,
		at indexPath: IndexPath
	) -> UICollectionReusableView {
		let dequeued = collectionView.dequeueReusableSupplementaryView(
			ofKind: kind, withReuseIdentifier: BangumiScheduleTimeHeaderView.reuseIdentifier, for: indexPath
		)
		guard let header = dequeued as? BangumiScheduleTimeHeaderView,
			  groups.indices.contains(indexPath.section) else { return dequeued }
		header.configure(pubTime: groups[indexPath.section].pubTime)
		return header
	}

	func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
		guard groups.indices.contains(indexPath.section),
			  groups[indexPath.section].episodes.indices.contains(indexPath.item) else {
			return collectionView.dequeueUnavailableCell(at: indexPath)
		}
		let dequeued = collectionView.dequeueReusableCell(
			withReuseIdentifier: BangumiScheduleEpisodeCell.reuseIdentifier,
			for: indexPath
		)
		guard let cell = dequeued as? BangumiScheduleEpisodeCell else { return dequeued }
		configure(cell, at: indexPath)
		return cell
	}

	func collectionView(
		_ collectionView: UICollectionView,
		willDisplay cell: UICollectionViewCell,
		forItemAt indexPath: IndexPath
	) {
		// A cell prepared ahead of display misses in-place badge updates made before it appears.
		guard let cell = cell as? BangumiScheduleEpisodeCell, cell.badgeRevision != badgeRevision else { return }
		configure(cell, at: indexPath)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		willDisplaySupplementaryView view: UICollectionReusableView,
		forElementKind elementKind: String,
		at indexPath: IndexPath
	) {
		guard let header = view as? BangumiScheduleTimeHeaderView, groups.indices.contains(indexPath.section) else { return }
		header.configure(pubTime: groups[indexPath.section].pubTime)
	}

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		let episode = groups[indexPath.section].episodes[indexPath.item]
		let zoom = RouteZoomSource(id: zoomRegistry.register(key: episode.seasonId))
		if let onSelectEpisodeWithZoom {
			onSelectEpisodeWithZoom(episode, zoom)
		} else {
			onSelectEpisode?(episode)
		}
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		prefetchCoordinator.beginDragging(scrollView)
	}

	func scrollViewWillEndDragging(
		_ scrollView: UIScrollView,
		withVelocity velocity: CGPoint,
		targetContentOffset: UnsafeMutablePointer<CGPoint>
	) {
		prefetchCoordinator.willEndDragging(scrollView, velocity: velocity, target: targetContentOffset.pointee)
	}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate { prefetchCoordinator.endScrolling() }
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
	}

	func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: view)
		prefetchCoordinator.prefetch(at: indexPaths, in: collectionView) { [weak self] indexPath in
			guard let self,
				  indexPath.section < groups.count,
				  indexPath.item < groups[indexPath.section].episodes.count else {
				return nil
			}
			let episode = groups[indexPath.section].episodes[indexPath.item]
			return BangumiScheduleEpisodeCell.coverRequest(for: episode, scale: scale)
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cancelPrefetchingForItemsAt indexPaths: [IndexPath]
	) {
		prefetchCoordinator.cancelPrefetching(at: indexPaths)
	}
}

// MARK: - Time Header

@MainActor
private final class BangumiScheduleTimeHeaderView: UICollectionReusableView {
	static let reuseIdentifier = "BangumiScheduleTimeHeaderView"

	private let iconView = UIImageView()
	private let titleLabel = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		iconView.image = UIImage(
			systemName: "clock",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1).applying(
				UIImage.SymbolConfiguration(weight: .semibold)
			)
		)
		iconView.tintColor = .biliAccent
		iconView.translatesAutoresizingMaskIntoConstraints = false

		let base = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
		titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: base)
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.textColor = .label
		titleLabel.accessibilityTraits.insert(.header)
		titleLabel.translatesAutoresizingMaskIntoConstraints = false

		addSubview(iconView)
		addSubview(titleLabel)

		NSLayoutConstraint.activate([
			iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
			iconView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
			titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
			titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
			titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: AppSpacing.m),
			titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -AppSpacing.xs),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(pubTime: String) {
		iconView.tintColor = .biliAccent
		titleLabel.text = pubTime
	}
}

// MARK: - Pure UIKit Episode Card Cell

@MainActor
private final class BangumiScheduleEpisodeCell: UICollectionViewCell, ZoomCoverCellProviding {
	var zoomCoverView: UIView { coverView }
	static let reuseIdentifier = "BangumiScheduleEpisodeCell"

	private let cardView = UIView()
	private let coverView = UIImageView()
	private let fallbackIcon = UIImageView()
	private let titleLabel = UILabel()
	private let metaLabel = UILabel()
	private let badgesStack = UIStackView()
	private let followedBadge = SchedulePillLabel()
	private let statusBadge = SchedulePillLabel()
	private let delayLabel = UILabel()
	private let chevronView = UIImageView()

	private var baseCardAlpha: CGFloat = 1.0
	private var activeCoverRequest: UIKitCoverPipeline.CoverRequest?
	var badgeRevision: UInt64 = 0

	static func coverRequest(
		for episode: TimelineEpisode,
		scale: CGFloat
	) -> UIKitCoverPipeline.CoverRequest? {
		guard let coverURL = episode.normalizedCoverURL else { return nil }
		return UIKitCoverPipeline.request(
			urlString: coverURL.httpsURL,
			drawnBox: CGSize(width: 68, height: 68),
			displayMode: .fill,
			requestsServerCrop: true,
			scale: scale
		)
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		setupViews()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override var isHighlighted: Bool {
		didSet {
			guard !UIAccessibility.isReduceMotionEnabled else {
				cardView.alpha = isHighlighted ? (baseCardAlpha * 0.72) : baseCardAlpha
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
					? CGAffineTransform(scaleX: 0.975, y: 0.975)
					: .identity
			}
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		UIKitCoverPipeline.cancel(on: coverView, activeRequest: &activeCoverRequest)
		if !fallbackIcon.isHidden { fallbackIcon.isHidden = true }
		baseCardAlpha = 1.0
		cardView.layer.removeAllAnimations()
		cardView.transform = .identity
		cardView.alpha = 1.0
	}

	private func setupViews() {
		isAccessibilityElement = true
		accessibilityTraits = .button

		cardView.backgroundColor = .secondarySystemBackground
		cardView.layer.cornerRadius = AppRadius.card
		cardView.layer.cornerCurve = .continuous
		cardView.layer.allowsGroupOpacity = false
		cardView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(cardView)

		coverView.contentMode = .scaleAspectFill
		coverView.clipsToBounds = true
		coverView.backgroundColor = .secondarySystemFill
		coverView.layer.cornerRadius = AppRadius.thumbnail
		coverView.layer.cornerCurve = .continuous
		coverView.translatesAutoresizingMaskIntoConstraints = false

		fallbackIcon.image = UIImage(systemName: "play.square.stack")
		fallbackIcon.tintColor = .secondaryLabel
		fallbackIcon.isHidden = true
		fallbackIcon.translatesAutoresizingMaskIntoConstraints = false
		coverView.addSubview(fallbackIcon)

		titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
			for: .systemFont(ofSize: 15, weight: .semibold)
		)
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.textColor = .label
		titleLabel.numberOfLines = 2

		metaLabel.font = .preferredFont(forTextStyle: .caption1)
		metaLabel.adjustsFontForContentSizeCategory = true
		metaLabel.textColor = .secondaryLabel
		metaLabel.numberOfLines = 1

		badgesStack.axis = .horizontal
		badgesStack.spacing = 6
		badgesStack.alignment = .center
		badgesStack.addArrangedSubview(followedBadge)
		badgesStack.addArrangedSubview(statusBadge)

		delayLabel.font = .preferredFont(forTextStyle: .caption2)
		delayLabel.adjustsFontForContentSizeCategory = true
		delayLabel.textColor = .systemOrange
		delayLabel.numberOfLines = 2

		let detailsStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel, badgesStack, delayLabel])
		detailsStack.axis = .vertical
		detailsStack.alignment = .leading
		detailsStack.spacing = 5
		detailsStack.translatesAutoresizingMaskIntoConstraints = false

		chevronView.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
		)
		chevronView.tintColor = .tertiaryLabel
		chevronView.setContentHuggingPriority(.required, for: .horizontal)
		chevronView.translatesAutoresizingMaskIntoConstraints = false

		cardView.addSubview(coverView)
		cardView.addSubview(detailsStack)
		cardView.addSubview(chevronView)

		NSLayoutConstraint.activate([
			cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
			cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

			coverView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: AppSpacing.m),
			coverView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: AppSpacing.m),
			coverView.widthAnchor.constraint(equalToConstant: 68),
			coverView.heightAnchor.constraint(equalToConstant: 68),
			coverView.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -AppSpacing.m),

			fallbackIcon.centerXAnchor.constraint(equalTo: coverView.centerXAnchor),
			fallbackIcon.centerYAnchor.constraint(equalTo: coverView.centerYAnchor),

			detailsStack.leadingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: AppSpacing.m),
			detailsStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: AppSpacing.m),
			detailsStack.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -AppSpacing.s),
			detailsStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -AppSpacing.m),

			chevronView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -AppSpacing.m),
			chevronView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: AppSpacing.m + 4),
		])
	}

	func configure(episode: TimelineEpisode, isFollowed: Bool) {
		let isReleased = episode.isPublished && !episode.isDelayed
		baseCardAlpha = isReleased ? 1.0 : 0.84
		cardView.alpha = baseCardAlpha

		titleLabel.text = episode.title

		var parts: [String] = []
		if !episode.pubTime.isEmpty { parts.append(episode.pubTime) }
		if let index = episode.displayEpisodeIndex { parts.append(index) }
		if let follows = episode.displayFollows { parts.append(follows) }
		metaLabel.text = parts.joined(separator: " • ")
		metaLabel.isHidden = parts.isEmpty

		let accent = UIColor.biliAccent
		let badgeFill = UIColor(AccentStore.shared.badgeFill)
		let followedText = String(localized: "Followed")
		followedBadge.isHidden = !isFollowed
		if isFollowed {
			followedBadge.configure(
				text: followedText,
				textColor: .white,
				backgroundColor: badgeFill
			)
		}

		let statusText: String
		if episode.isDelayed {
			statusText = String(localized: "Delayed")
			statusBadge.configure(
				text: statusText,
				textColor: .white,
				backgroundColor: .systemOrange
			)
		} else if isReleased {
			statusText = String(localized: "Released")
			statusBadge.configure(
				text: statusText,
				textColor: accent,
				backgroundColor: accent.withAlphaComponent(0.14)
			)
		} else {
			statusText = String(localized: "Upcoming")
			statusBadge.configure(
				text: statusText,
				textColor: .secondaryLabel,
				backgroundColor: .tertiarySystemFill
			)
		}

		let reason = episode.isDelayed
			? episode.delayReason?.trimmingCharacters(in: .whitespacesAndNewlines)
			: nil
		delayLabel.text = reason
		delayLabel.isHidden = reason?.isEmpty ?? true

		var accessibilityParts: [String] = [episode.title]
		accessibilityParts.append(contentsOf: parts)
		if isFollowed {
			accessibilityParts.append(followedText)
		}
		accessibilityParts.append(statusText)
		if let reason, !reason.isEmpty {
			accessibilityParts.append(reason)
		}
		accessibilityLabel = accessibilityParts.joined(separator: ", ")

		if let request = Self.coverRequest(for: episode, scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)),
		   request.url != nil {
			if !fallbackIcon.isHidden { fallbackIcon.isHidden = true }
			UIKitCoverPipeline.apply(
				to: coverView,
				request: request,
				activeRequest: &activeCoverRequest
			)
		} else {
			UIKitCoverPipeline.cancel(on: coverView, activeRequest: &activeCoverRequest)
			if fallbackIcon.isHidden { fallbackIcon.isHidden = false }
		}
	}
}

@MainActor
final class SchedulePillLabel: UILabel {
	private let padding = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)

	override init(frame: CGRect) {
		super.init(frame: frame)
		font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
			for: .systemFont(ofSize: 11, weight: .semibold)
		)
		adjustsFontForContentSizeCategory = true
		clipsToBounds = true
		layer.cornerCurve = .continuous
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func drawText(in rect: CGRect) {
		super.drawText(in: rect.inset(by: padding))
	}

	override var intrinsicContentSize: CGSize {
		let size = super.intrinsicContentSize
		return CGSize(
			width: size.width + padding.left + padding.right,
			height: size.height + padding.top + padding.bottom
		)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height * 0.5
	}

	func configure(text: String, textColor: UIColor, backgroundColor: UIColor) {
		self.text = text
		self.textColor = textColor
		self.backgroundColor = backgroundColor
	}
}

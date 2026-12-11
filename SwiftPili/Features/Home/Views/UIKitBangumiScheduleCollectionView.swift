import SwiftUI
import UIKit

/// Pure UIKit `UICollectionView` backing `BangumiScheduleView` (adaptive 1/2-column grid,
/// native section headers, Kingfisher downsampled thumbnails, zero SwiftUI `LazyVStack`/`LazyVGrid`).
struct UIKitBangumiScheduleCollectionView: View {
    let dayID: String
    let groups: [BangumiScheduleWindow.TimeGroup]
    let followedIDs: Set<Int>
    var isSelected: Bool = true
    let onSelectEpisode: (TimelineEpisode) -> Void
    let onRefresh: () async -> Void

    @State private var bottomSafeAreaInset: CGFloat = 0

    var body: some View {
        let accentStore = AccentStore.shared
        let accentToken = ScheduleAccentToken(theme: accentStore.theme, scope: accentStore.scope)
        ZStack {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateBottomInset(proxy.safeAreaInsets.bottom) }
                    .onChange(of: proxy.safeAreaInsets.bottom) { _, inset in
                        updateBottomInset(inset)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            BangumiScheduleCollectionRepresentable(
                dayID: dayID,
                groups: groups,
                followedIDs: followedIDs,
                isSelected: isSelected,
                bottomSafeAreaInset: bottomSafeAreaInset,
                accentToken: accentToken,
                onSelectEpisode: onSelectEpisode,
                onRefresh: onRefresh
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private func updateBottomInset(_ inset: CGFloat) {
        let clamped = max(0, inset)
        if abs(bottomSafeAreaInset - clamped) > 0.5 {
            bottomSafeAreaInset = clamped
        }
    }
}

private struct ScheduleAccentToken: Equatable {
    let theme: AccentTheme?
    let scope: AccentScope
}

private struct BangumiScheduleCollectionRepresentable: UIViewControllerRepresentable {
    let dayID: String
    let groups: [BangumiScheduleWindow.TimeGroup]
    let followedIDs: Set<Int>
    let isSelected: Bool
    let bottomSafeAreaInset: CGFloat
    let accentToken: ScheduleAccentToken
    let onSelectEpisode: (TimelineEpisode) -> Void
    let onRefresh: () async -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> BangumiScheduleCollectionController {
        BangumiScheduleCollectionController()
    }

    func updateUIViewController(_ controller: BangumiScheduleCollectionController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            dayID: dayID,
            groups: groups,
            followedIDs: followedIDs,
            isSelected: isSelected,
            bottomSafeAreaInset: bottomSafeAreaInset,
            accentToken: accentToken,
            onSelectEpisode: onSelectEpisode,
            onRefresh: onRefresh
        )
    }

    static func dismantleUIViewController(
        _ uiViewController: BangumiScheduleCollectionController,
        coordinator: ()
    ) {
        uiViewController.tearDown()
    }
}

@MainActor
final class BangumiScheduleCollectionController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching {
    private var collectionView: UICollectionView!
    private let refreshControl = UIRefreshControl()
    private let prefetchCoordinator = UIKitPrefetchCoordinator()

    private var selectedDayKey: String?
    private var groups: [BangumiScheduleWindow.TimeGroup] = []
    private var followedIDs: Set<Int> = []
    private var isSelected = true
    private var desiredBottomSafeAreaInset: CGFloat = 0
    private var accentToken: ScheduleAccentToken?
    private var onSelectEpisode: ((TimelineEpisode) -> Void)?
    private var onRefresh: (() async -> Void)?
    private var refreshTask: Task<Void, Never>?
    private var lastColumns = 1

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.scrollsToTop = isSelected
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
            self?.triggerRefresh()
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
    }

    deinit {
        refreshTask?.cancel()
    }

    func tearDown() {
        refreshTask?.cancel()
        refreshTask = nil
        prefetchCoordinator.cancelAll()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncAdditionalSafeAreaInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncAdditionalSafeAreaInsets()
        let cols = view.bounds.width >= 700 ? 2 : 1
        if cols != lastColumns {
            lastColumns = cols
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    fileprivate func update(
        dayID: String,
        groups: [BangumiScheduleWindow.TimeGroup],
        followedIDs: Set<Int>,
        isSelected: Bool,
        bottomSafeAreaInset: CGFloat,
        accentToken: ScheduleAccentToken,
        onSelectEpisode: @escaping (TimelineEpisode) -> Void,
        onRefresh: @escaping () async -> Void
    ) {
        self.onSelectEpisode = onSelectEpisode
        self.onRefresh = onRefresh
        self.isSelected = isSelected
        if isViewLoaded, collectionView.scrollsToTop != isSelected {
            collectionView.scrollsToTop = isSelected
        }

        if abs(desiredBottomSafeAreaInset - bottomSafeAreaInset) > 0.5 {
            desiredBottomSafeAreaInset = bottomSafeAreaInset
        }
        syncAdditionalSafeAreaInsets()

        let dayChanged = selectedDayKey != nil && selectedDayKey != dayID
        selectedDayKey = dayID
        let groupsChanged = !Self.areGroupsEqual(self.groups, groups)
        let followedChanged = self.followedIDs != followedIDs
        let accentChanged = self.accentToken != nil && self.accentToken != accentToken
        self.groups = groups
        self.followedIDs = followedIDs
        self.accentToken = accentToken

        if dayChanged || groupsChanged || followedChanged || accentChanged {
            if dayChanged || groupsChanged {
                prefetchCoordinator.cancelAll()
            }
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
                collectionView.setContentOffset(CGPoint(x: 0, y: topY), animated: false)
            }
        }
    }

    private func syncAdditionalSafeAreaInsets() {
        guard isViewLoaded else { return }
        let naturalBottom = max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
        let desiredAdditional = max(0, desiredBottomSafeAreaInset - naturalBottom)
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

    private func triggerRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            await self?.onRefresh?()
            self?.refreshControl.endRefreshing()
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, env in
            let containerWidth = env.container.effectiveContentSize.width
            let columns = containerWidth >= 700 ? 2 : 1
            let horizontalPadding = max(AppSpacing.m, (containerWidth - 1040) * 0.5)

            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(columns)),
                heightDimension: .estimated(104)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)

            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(104)
            )
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: groupSize,
                repeatingSubitem: item,
                count: columns
            )
            group.interItemSpacing = .fixed(AppSpacing.m)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = columns == 2 ? AppSpacing.m : AppSpacing.s
            section.contentInsets = NSDirectionalEdgeInsets(
                top: AppSpacing.xs,
                leading: horizontalPadding,
                bottom: AppSpacing.m,
                trailing: horizontalPadding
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
        guard kind == UICollectionView.elementKindSectionHeader,
              let header = collectionView.dequeueReusableSupplementaryView(
                  ofKind: kind,
                  withReuseIdentifier: BangumiScheduleTimeHeaderView.reuseIdentifier,
                  for: indexPath
              ) as? BangumiScheduleTimeHeaderView else {
            return UICollectionReusableView()
        }
        header.configure(pubTime: groups[indexPath.section].pubTime)
        return header
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: BangumiScheduleEpisodeCell.reuseIdentifier,
            for: indexPath
        ) as? BangumiScheduleEpisodeCell else {
            return UICollectionViewCell()
        }
        let episode = groups[indexPath.section].episodes[indexPath.item]
        cell.configure(episode: episode, isFollowed: followedIDs.contains(episode.seasonId))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let episode = groups[indexPath.section].episodes[indexPath.item]
        onSelectEpisode?(episode)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let scale = traitCollection.displayScale
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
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
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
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
private final class BangumiScheduleEpisodeCell: UICollectionViewCell {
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
        cardView.layer.borderWidth = AppStroke.hairlineWidth
        cardView.layer.allowsGroupOpacity = false
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        coverView.contentMode = .scaleAspectFill
        coverView.clipsToBounds = true
        coverView.backgroundColor = .secondarySystemFill
        coverView.layer.cornerRadius = AppRadius.thumbnail
        coverView.layer.cornerCurve = .continuous
        coverView.layer.borderWidth = AppStroke.hairlineWidth
        coverView.translatesAutoresizingMaskIntoConstraints = false

        refreshBorderColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.refreshBorderColors()
        }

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

    private func refreshBorderColors() {
        cardView.layer.borderColor = UIColor.separator
            .withAlphaComponent(0.3)
            .resolvedColor(with: traitCollection)
            .cgColor
        coverView.layer.borderColor = UIColor.separator
            .withAlphaComponent(0.25)
            .resolvedColor(with: traitCollection)
            .cgColor
    }

    func configure(episode: TimelineEpisode, isFollowed: Bool) {
        let isReleased = episode.isPublished && !episode.isDelayed
        baseCardAlpha = isReleased ? 1.0 : 0.84
        cardView.alpha = baseCardAlpha
        refreshBorderColors()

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

        if let request = Self.coverRequest(for: episode, scale: traitCollection.displayScale),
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
private final class SchedulePillLabel: UILabel {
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

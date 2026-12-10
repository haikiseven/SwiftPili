import Kingfisher
import SwiftUI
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
}

// MARK: - Pure UIKit Episode Collection View (List + Grid)

/// Pure UIKit `UICollectionView` backing both `VideoDetailPartsSheet` and
/// `VideoDetailUGCSeasonSheet` in both `.list` and `.grid` display modes.
/// Eliminates SwiftUI `List` / `LazyVGrid` / `ScrollViewReader` overhead on
/// 50–300+ episode collections and scrolls immediately to the active episode.
struct UIKitVideoEpisodeCollectionView: View {
    let items: [UIKitVideoEpisodeItem]
    let displayMode: VideoEpisodeDrawerDisplayMode
    let gridColumnCount: Int
    let scrollToActiveID: String?
    var scrollContextKey: String = ""
    let onSelectIndex: (Int) -> Void

    @State private var bottomSafeAreaInset: CGFloat = 0

    var body: some View {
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

            VideoEpisodeCollectionRepresentable(
                items: items,
                displayMode: displayMode,
                gridColumnCount: gridColumnCount,
                scrollToActiveID: scrollToActiveID,
                scrollContextKey: scrollContextKey,
                desiredBottomSafeAreaInset: bottomSafeAreaInset,
                onSelectIndex: onSelectIndex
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

private struct VideoEpisodeCollectionRepresentable: UIViewControllerRepresentable {
    let items: [UIKitVideoEpisodeItem]
    let displayMode: VideoEpisodeDrawerDisplayMode
    let gridColumnCount: Int
    let scrollToActiveID: String?
    let scrollContextKey: String
    let desiredBottomSafeAreaInset: CGFloat
    let onSelectIndex: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> VideoEpisodeCollectionViewController {
        VideoEpisodeCollectionViewController()
    }

    func updateUIViewController(_ controller: VideoEpisodeCollectionViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            items: items,
            displayMode: displayMode,
            gridColumnCount: gridColumnCount,
            scrollToActiveID: scrollToActiveID,
            scrollContextKey: scrollContextKey,
            desiredBottomSafeAreaInset: desiredBottomSafeAreaInset,
            onSelectIndex: onSelectIndex
        )
    }
}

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
        let naturalBottom = max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
        let desiredAdditional = max(0, desiredBottomSafeAreaInset - naturalBottom)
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
        let columnsChanged = self.gridColumnCount != gridColumnCount
        let contextChanged = self.scrollContextKey != scrollContextKey
        let itemsChanged = self.items != items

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
                collectionView.reloadData()
                if collectionView.bounds.width > 1, collectionView.bounds.height > 1 {
                    collectionView.layoutIfNeeded()
                    performPendingScrollIfNeeded()
                }
            }
        }
    }

    private func performPendingScrollIfNeeded() {
        guard !hasPerformedInitialScroll,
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

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        let mode = displayMode
        let columns = max(1, gridColumnCount)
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
                    top: 16,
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
        let item = items[indexPath.item]
        switch (displayMode, item.kind) {
        case (.list, .part(let badge, let title, _, _, let durationText)):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: PartListEpisodeCell.reuseIdentifier,
                for: indexPath
            ) as? PartListEpisodeCell else { return UICollectionViewCell() }
            cell.configure(
                badge: badge,
                title: title,
                durationText: durationText,
                isCurrent: item.isCurrent,
                showsDivider: indexPath.item < items.count - 1
            )
            return cell

        case (.grid, .part(let badge, _, let subtitle, let showsGridSubtitle, let durationText)):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: PartGridEpisodeCell.reuseIdentifier,
                for: indexPath
            ) as? PartGridEpisodeCell else { return UICollectionViewCell() }
            cell.configure(
                badge: badge,
                subtitle: subtitle,
                showsSubtitle: showsGridSubtitle,
                durationText: durationText,
                isCurrent: item.isCurrent
            )
            return cell

        case (.list, .seasonEpisode(let badge, let title, let metaText, let coverURL, let durationText)):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: SeasonListEpisodeCell.reuseIdentifier,
                for: indexPath
            ) as? SeasonListEpisodeCell else { return UICollectionViewCell() }
            cell.configure(
                badge: badge,
                title: title,
                metaText: metaText,
                coverURL: coverURL,
                durationText: durationText,
                isCurrent: item.isCurrent,
                showsDivider: indexPath.item < items.count - 1
            )
            return cell

        case (.grid, .seasonEpisode(let badge, let title, _, _, let durationText)):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: SeasonGridEpisodeCell.reuseIdentifier,
                for: indexPath
            ) as? SeasonGridEpisodeCell else { return UICollectionViewCell() }
            cell.configure(
                badge: badge,
                title: title,
                durationText: durationText,
                isCurrent: item.isCurrent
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
    private let divider = UIView()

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
        NSLayoutConstraint.activate([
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

        waveformIcon.image = UIImage(
            systemName: "waveform",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1, scale: .medium)
        )
        waveformIcon.tintColor = .biliAccent
        waveformIcon.setContentHuggingPriority(.required, for: .horizontal)
        waveformIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [badgeContainer, titleLabel, durationLabel, waveformIcon])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)

        divider.backgroundColor = .separator.withAlphaComponent(0.35)
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(divider)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            divider.heightAnchor.constraint(equalToConstant: 0.5),
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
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
        isCurrent: Bool,
        showsDivider: Bool
    ) {
        let accent = UIColor.biliAccent
        contentView.backgroundColor = isCurrent ? accent.withAlphaComponent(0.10) : .clear

        badgeLabel.text = badge
        badgeLabel.textColor = isCurrent ? .white : .secondaryLabel
        badgeContainer.backgroundColor = isCurrent ? accent : .tertiarySystemFill

        let subheadlineSize = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
        titleLabel.font = .systemFont(ofSize: subheadlineSize, weight: isCurrent ? .semibold : .regular)
        titleLabel.textColor = isCurrent ? accent : .label
        titleLabel.text = title

        durationLabel.text = durationText
        durationLabel.isHidden = (durationText ?? "").isEmpty

        waveformIcon.tintColor = accent
        waveformIcon.isHidden = !isCurrent
        divider.isHidden = !showsDivider

        isAccessibilityElement = true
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
    private var isCurrentState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardView.layer.cornerRadius = AppRadius.control
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = AppStroke.hairlineWidth
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        playIcon.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)
        )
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

            vStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            vStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -10),
            vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PartGridEpisodeCell, _) in
            self.applyCardSurface()
        }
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

    private func applyCardSurface() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = UIColor.biliAccent
        cardView.backgroundColor = isCurrentState
            ? accent.withAlphaComponent(0.14)
            : .secondarySystemBackground
        cardView.layer.borderColor = isCurrentState
            ? accent.withAlphaComponent(isDark ? 0.45 : 0.25).cgColor
            : (isDark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.08)).cgColor
    }

    func configure(
        badge: String,
        subtitle: String,
        showsSubtitle: Bool,
        durationText: String?,
        isCurrent: Bool
    ) {
        self.isCurrentState = isCurrent
        let accent = UIColor.biliAccent
        applyCardSurface()

        playIcon.isHidden = !isCurrent
        playIcon.tintColor = accent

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
        durationLabel.textColor = isCurrent ? accent.withAlphaComponent(0.85) : .secondaryLabel
        durationLabel.isHidden = (durationText ?? "").isEmpty

        subtitleLabel.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        subtitleLabel.isHidden = !showsSubtitle
        subtitleLabel.text = subtitle.isEmpty ? " " : subtitle
        subtitleLabel.textColor = isCurrent ? accent : .secondaryLabel

        isAccessibilityElement = true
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
    private let durationPill = UIView()
    private let durationLabel = UILabel()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let waveformIcon = UIImageView()
    private let divider = UIView()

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

        durationPill.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        durationPill.layer.cornerRadius = 4
        durationPill.layer.cornerCurve = .continuous
        durationPill.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(durationPill)

        durationLabel.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
            weight: .semibold
        )
        durationLabel.textColor = .white
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationPill.addSubview(durationLabel)

        NSLayoutConstraint.activate([
            thumbContainer.widthAnchor.constraint(equalToConstant: 104),
            thumbContainer.heightAnchor.constraint(equalToConstant: 58),

            thumbImageView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbImageView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),
            thumbImageView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbImageView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),

            fallbackBadgeLabel.centerXAnchor.constraint(equalTo: thumbContainer.centerXAnchor),
            fallbackBadgeLabel.centerYAnchor.constraint(equalTo: thumbContainer.centerYAnchor),

            durationPill.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -4),
            durationPill.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: -4),
            durationLabel.topAnchor.constraint(equalTo: durationPill.topAnchor, constant: 2),
            durationLabel.bottomAnchor.constraint(equalTo: durationPill.bottomAnchor, constant: -2),
            durationLabel.leadingAnchor.constraint(equalTo: durationPill.leadingAnchor, constant: 5),
            durationLabel.trailingAnchor.constraint(equalTo: durationPill.trailingAnchor, constant: -5),
        ])

        titleLabel.numberOfLines = 2
        metaLabel.font = .preferredFont(forTextStyle: .caption2)
        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 1

        let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel])
        textStack.axis = .vertical
        textStack.alignment = .fill
        textStack.spacing = 4
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        waveformIcon.image = UIImage(
            systemName: "waveform",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        )
        waveformIcon.tintColor = .biliAccent
        waveformIcon.setContentHuggingPriority(.required, for: .horizontal)
        waveformIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [thumbContainer, textStack, waveformIcon])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)

        divider.backgroundColor = .separator.withAlphaComponent(0.35)
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(divider)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            divider.heightAnchor.constraint(equalToConstant: 0.5),
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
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
        isCurrent: Bool,
        showsDivider: Bool
    ) {
        let accent = UIColor.biliAccent
        contentView.backgroundColor = isCurrent ? accent.withAlphaComponent(0.10) : .clear

        if let coverURL, !coverURL.isEmpty {
            fallbackBadgeLabel.isHidden = true
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
            let resized = coverURL.httpsURL.biliResized(
                toPixel: CGSize(width: 104 * scale, height: 58 * scale)
            )
            if let url = URL(string: resized) {
                thumbImageView.kf.setImage(
                    with: url,
                    options: [
                        .processor(DownsamplingImageProcessor(size: CGSize(width: 104, height: 58))),
                        .scaleFactor(scale),
                        .backgroundDecode,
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

        durationLabel.text = durationText
        durationPill.isHidden = (durationText ?? "").isEmpty

        let subSize = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
        titleLabel.font = .systemFont(ofSize: subSize, weight: isCurrent ? .semibold : .medium)
        titleLabel.textColor = isCurrent ? accent : .label
        titleLabel.text = title

        metaLabel.text = metaText
        waveformIcon.tintColor = accent
        waveformIcon.isHidden = !isCurrent
        divider.isHidden = !showsDivider

        isAccessibilityElement = true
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
    private var isCurrentState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardView.layer.cornerRadius = AppRadius.control
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = AppStroke.hairlineWidth
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        playIcon.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)
        )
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

            vStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            vStack.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -10),
            vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: SeasonGridEpisodeCell, _) in
            self.applyCardSurface()
        }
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

    private func applyCardSurface() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = UIColor.biliAccent
        cardView.backgroundColor = isCurrentState
            ? accent.withAlphaComponent(0.14)
            : .secondarySystemBackground
        cardView.layer.borderColor = isCurrentState
            ? accent.withAlphaComponent(isDark ? 0.45 : 0.25).cgColor
            : (isDark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.08)).cgColor
    }

    func configure(
        badge: String,
        title: String,
        durationText: String?,
        isCurrent: Bool
    ) {
        self.isCurrentState = isCurrent
        let accent = UIColor.biliAccent
        applyCardSurface()

        playIcon.isHidden = !isCurrent
        playIcon.tintColor = accent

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
        durationLabel.textColor = isCurrent ? accent.withAlphaComponent(0.85) : .secondaryLabel
        durationLabel.isHidden = (durationText ?? "").isEmpty

        let captionSize = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).pointSize
        titleLabel.font = .systemFont(ofSize: captionSize, weight: isCurrent ? .semibold : .regular)
        titleLabel.textColor = isCurrent ? accent : .label
        titleLabel.text = title

        isAccessibilityElement = true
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

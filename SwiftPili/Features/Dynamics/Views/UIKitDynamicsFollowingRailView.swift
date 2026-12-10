import Kingfisher
import SwiftUI
import UIKit

// MARK: - Dynamic Rail Metrics Helper

@MainActor
enum DynamicsFollowingRailMetrics {
    static func itemHeight(for traits: UITraitCollection) -> CGFloat {
        let metaLine = UIKitFeedFont.font(for: .messageMeta, traitCollection: traits).lineHeight
        return max(78, ceil(63 + metaLine))
    }

    static func railHeight(for traits: UITraitCollection) -> CGFloat {
        max(82, itemHeight(for: traits) + 4)
    }

    static func headerHeight(
        hasViewingBanner: Bool,
        usesAccessibilityLayout: Bool,
        traitCollection: UITraitCollection
    ) -> CGFloat {
        let metaLine = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection).lineHeight
        if usesAccessibilityLayout {
            let bodyLine = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
            let subLine = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).lineHeight
            let a11yRowHeight = max(108, ceil((bodyLine + subLine) * 1.45 + 24))
            if hasViewingBanner {
                let bannerHeight = max(44, ceil(metaLine + 20))
                return max(168, a11yRowHeight + 6 + bannerHeight + 10)
            }
            return max(116, a11yRowHeight + 8)
        }
        let rail = railHeight(for: traitCollection)
        if hasViewingBanner {
            let bannerHeight = max(28, ceil(metaLine + 12))
            return max(128, rail + 6 + bannerHeight + 12)
        }
        return max(94, rail + 12)
    }
}

@MainActor
private final class CapsuleBannerView: UIView {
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

// MARK: - Pure UIKit People Header Cell (ZERO UIHostingConfiguration)

struct UIKitDynamicsPeopleHeaderActions {
    let onSelectAll: () -> Void
    let onSelect: (DynamicFollowingPerson) -> Void
    let onMore: () -> Void
    let onLoadMore: () -> Void
    let onRetry: () -> Void
}

/// 100% pure UIKit `UICollectionViewCell` for the top following-UPs rail and
/// optional viewing-person banner in `DynamicsFeedCollectionView`.
/// Replaces `UIHostingConfiguration` completely so the horizontal rail preserves
/// scroll offset, never nests a `UIViewControllerRepresentable` inside a hosting
/// configuration, and animates selection changes in place.
@MainActor
final class UIKitDynamicsPeopleHeaderCell: UICollectionViewCell {
    private let rootStack = UIStackView()

    // Normal horizontal rail
    private let normalRailRow = UIStackView()
    private let allButton = DynamicsRailActionButton(
        title: String(localized: "All"),
        symbolName: "square.grid.2x2",
        symbolPointSize: 16,
        fixedWidth: 60,
        accessibilityTitle: String(localized: "All Dynamics")
    )
    private let peopleRailView = DynamicsFollowingRailView()
    private let moreButton = DynamicsRailActionButton(
        title: String(localized: "More"),
        symbolName: "person.2",
        symbolPointSize: 15,
        fixedWidth: 58,
        accessibilityTitle: String(localized: "More Following")
    )

    // Accessibility compact controls
    private let a11yRow = UIStackView()
    private let a11yAllButton = UIButton(type: .system)
    private let a11yMoreButton = UIButton(type: .system)

    // Viewing banner ("Viewing XXX's dynamics   × All")
    private let viewingBanner = CapsuleBannerView()
    private let viewingLabel = UILabel()
    private let viewingClearButton = UIButton(type: .system)

    private var normalRailHeightConstraint: NSLayoutConstraint!
    private var peopleRailHeightConstraint: NSLayoutConstraint!

    private var actions: UIKitDynamicsPeopleHeaderActions?
    private var lastSelectedAll: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = true
        contentView.clipsToBounds = true
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        viewingBanner.layer.cornerRadius = viewingBanner.bounds.height / 2
    }

    private func setupViews() {
        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        // Normal rail row
        normalRailRow.axis = .horizontal
        normalRailRow.alignment = .center
        normalRailRow.spacing = 2
        normalRailRow.translatesAutoresizingMaskIntoConstraints = false

        allButton.addTarget(self, action: #selector(handleSelectAll), for: .touchUpInside)
        moreButton.addTarget(self, action: #selector(handleMore), for: .touchUpInside)
        peopleRailView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        peopleRailView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        normalRailRow.addArrangedSubview(allButton)
        normalRailRow.addArrangedSubview(peopleRailView)
        normalRailRow.addArrangedSubview(moreButton)

        // Accessibility row
        a11yRow.axis = .horizontal
        a11yRow.distribution = .fillEqually
        a11yRow.spacing = 8
        a11yRow.isHidden = true

        a11yAllButton.addTarget(self, action: #selector(handleSelectAll), for: .touchUpInside)
        a11yMoreButton.addTarget(self, action: #selector(handleMore), for: .touchUpInside)
        a11yRow.addArrangedSubview(a11yAllButton)
        a11yRow.addArrangedSubview(a11yMoreButton)

        // Viewing banner
        viewingBanner.backgroundColor = .secondarySystemBackground
        viewingBanner.isHidden = true
        viewingBanner.translatesAutoresizingMaskIntoConstraints = false

        viewingLabel.textColor = .secondaryLabel
        viewingLabel.numberOfLines = 1
        viewingLabel.lineBreakMode = .byTruncatingTail
        viewingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        viewingLabel.translatesAutoresizingMaskIntoConstraints = false

        viewingClearButton.addTarget(self, action: #selector(handleSelectAll), for: .touchUpInside)
        viewingClearButton.setContentHuggingPriority(.required, for: .horizontal)
        viewingClearButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        viewingClearButton.translatesAutoresizingMaskIntoConstraints = false

        viewingBanner.addSubview(viewingLabel)
        viewingBanner.addSubview(viewingClearButton)

        rootStack.addArrangedSubview(normalRailRow)
        rootStack.addArrangedSubview(a11yRow)
        rootStack.addArrangedSubview(viewingBanner)

        let initialRailHeight = DynamicsFollowingRailMetrics.railHeight(for: traitCollection)
        normalRailHeightConstraint = normalRailRow.heightAnchor.constraint(equalToConstant: initialRailHeight)
        normalRailHeightConstraint.priority = UILayoutPriority(999)

        peopleRailHeightConstraint = peopleRailView.heightAnchor.constraint(equalToConstant: initialRailHeight)
        peopleRailHeightConstraint.priority = UILayoutPriority(999)

        let a11yMinHeight = a11yRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
        a11yMinHeight.priority = UILayoutPriority(999)

        let bannerMinHeight = viewingBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        bannerMinHeight.priority = UILayoutPriority(999)

        let labelTop = viewingLabel.topAnchor.constraint(greaterThanOrEqualTo: viewingBanner.topAnchor, constant: 4)
        labelTop.priority = UILayoutPriority(999)
        let labelBottom = viewingLabel.bottomAnchor.constraint(lessThanOrEqualTo: viewingBanner.bottomAnchor, constant: -4)
        labelBottom.priority = UILayoutPriority(999)

        let clearTop = viewingClearButton.topAnchor.constraint(greaterThanOrEqualTo: viewingBanner.topAnchor)
        clearTop.priority = UILayoutPriority(999)
        let clearBottom = viewingClearButton.bottomAnchor.constraint(lessThanOrEqualTo: viewingBanner.bottomAnchor)
        clearBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -4),

            normalRailHeightConstraint,
            peopleRailHeightConstraint,
            a11yMinHeight,
            bannerMinHeight,

            viewingLabel.leadingAnchor.constraint(equalTo: viewingBanner.leadingAnchor, constant: 12),
            viewingLabel.centerYAnchor.constraint(equalTo: viewingBanner.centerYAnchor),
            viewingLabel.trailingAnchor.constraint(lessThanOrEqualTo: viewingClearButton.leadingAnchor, constant: -4),
            labelTop,
            labelBottom,

            viewingClearButton.trailingAnchor.constraint(equalTo: viewingBanner.trailingAnchor, constant: -2),
            viewingClearButton.centerYAnchor.constraint(equalTo: viewingBanner.centerYAnchor),
            clearTop,
            clearBottom,
        ])
    }

    func configure(state: DynamicsPeopleHeaderState, actions: UIKitDynamicsPeopleHeaderActions) {
        self.actions = actions

        let railHeight = DynamicsFollowingRailMetrics.railHeight(for: traitCollection)
        if abs(normalRailHeightConstraint.constant - railHeight) > 0.5 {
            normalRailHeightConstraint.constant = railHeight
            peopleRailHeightConstraint.constant = railHeight
        }

        let isAllSelected = state.selectedMID == nil
        let animateAll = lastSelectedAll != nil && lastSelectedAll != isAllSelected
        lastSelectedAll = isAllSelected

        normalRailRow.isHidden = state.usesAccessibilityLayout
        a11yRow.isHidden = !state.usesAccessibilityLayout

        if state.usesAccessibilityLayout {
            configureAccessibilityButtons(state: state, isAllSelected: isAllSelected)
        } else {
            allButton.configure(isSelected: isAllSelected, animated: animateAll)
            moreButton.configure(isSelected: false, animated: false)
            moreButton.accessibilityValue = state.selectedPerson?.displayName ?? ""

            peopleRailView.update(
                people: state.people,
                selectedMID: state.selectedMID,
                isLoading: state.isLoading,
                hasLoaded: state.hasLoaded,
                hasMore: state.hasMore,
                failure: state.failure,
                onSelectAll: actions.onSelectAll,
                onSelect: actions.onSelect,
                onLoadMore: actions.onLoadMore,
                onRetry: actions.onRetry
            )
        }

        if let viewingName = state.viewingPersonName, !viewingName.isEmpty {
            viewingBanner.isHidden = false
            viewingLabel.font = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection)
            viewingLabel.text = String(localized: "Viewing \(viewingName)'s dynamics")

            let accent = UIColor.biliAccent
            var cfg = UIButton.Configuration.plain()
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 10)
            cfg.imagePadding = 3
            cfg.baseForegroundColor = accent
            cfg.image = UIImage(
                systemName: "xmark.circle.fill",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
            )
            var titleAttr = AttributedString(String(localized: "All"))
            titleAttr.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
            cfg.attributedTitle = titleAttr
            viewingClearButton.configuration = cfg
        } else {
            viewingBanner.isHidden = true
        }
    }

    private func configureAccessibilityButtons(state: DynamicsPeopleHeaderState, isAllSelected: Bool) {
        let accent = UIColor.biliAccent
        var allCfg = UIButton.Configuration.tinted()
        allCfg.cornerStyle = .medium
        allCfg.title = String(localized: "All Dynamics")
        allCfg.image = UIImage(systemName: "square.grid.2x2")
        allCfg.imagePadding = 6
        allCfg.baseForegroundColor = isAllSelected ? accent : .label
        allCfg.baseBackgroundColor = isAllSelected ? accent.withAlphaComponent(0.14) : .tertiarySystemFill
        a11yAllButton.configuration = allCfg
        a11yAllButton.accessibilityTraits = isAllSelected ? [.button, .selected] : [.button]

        var moreCfg = UIButton.Configuration.tinted()
        moreCfg.cornerStyle = .medium
        moreCfg.title = state.selectedPerson?.displayName ?? String(localized: "More Following")
        moreCfg.subtitle = String(localized: "Choose Following Person")
        moreCfg.titleAlignment = .leading
        moreCfg.baseForegroundColor = .label
        moreCfg.baseBackgroundColor = .tertiarySystemFill
        a11yMoreButton.configuration = moreCfg
    }

    @objc private func handleSelectAll() {
        actions?.onSelectAll()
    }

    @objc private func handleMore() {
        actions?.onMore()
    }
}

// MARK: - Pure UIKit Side Action Button ("All" / "More")

@MainActor
private final class DynamicsRailActionButton: UIButton {
    private let iconBox = UIView()
    private let ringView = UIView()
    private let circleView = UIView()
    private let iconView = UIImageView()
    private let titleLbl = UILabel()
    private let symbolName: String
    private let symbolPointSize: CGFloat
    private var heightConstraint: NSLayoutConstraint!
    private var isSelectedState = false

    init(
        title: String,
        symbolName: String,
        symbolPointSize: CGFloat,
        fixedWidth: CGFloat,
        accessibilityTitle: String
    ) {
        self.symbolName = symbolName
        self.symbolPointSize = symbolPointSize
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = true
        accessibilityLabel = accessibilityTitle
        accessibilityTraits = .button

        iconBox.isUserInteractionEnabled = false
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconBox)

        ringView.backgroundColor = .clear
        ringView.layer.cornerRadius = 25
        ringView.layer.borderWidth = 2
        ringView.isHidden = true
        ringView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(ringView)

        circleView.layer.cornerRadius = 22
        circleView.layer.borderWidth = 0.5
        circleView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(circleView)

        iconView.image = UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .semibold)
        )
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        circleView.addSubview(iconView)

        titleLbl.text = title
        titleLbl.textAlignment = .center
        titleLbl.numberOfLines = 1
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.isUserInteractionEnabled = false
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLbl)

        let itemH = DynamicsFollowingRailMetrics.itemHeight(for: traitCollection)
        heightConstraint = heightAnchor.constraint(equalToConstant: itemH)
        heightConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: fixedWidth),
            heightConstraint,

            iconBox.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            iconBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 52),
            iconBox.heightAnchor.constraint(equalToConstant: 52),

            ringView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            ringView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            ringView.widthAnchor.constraint(equalToConstant: 50),
            ringView.heightAnchor.constraint(equalToConstant: 50),

            circleView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            circleView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            circleView.widthAnchor.constraint(equalToConstant: 44),
            circleView.heightAnchor.constraint(equalToConstant: 44),

            iconView.centerXAnchor.constraint(equalTo: circleView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),

            titleLbl.topAnchor.constraint(equalTo: iconBox.bottomAnchor, constant: 5),
            titleLbl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleLbl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DynamicsRailActionButton, _) in
            self.applyBorderColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            if UIAccessibility.isReduceMotionEnabled {
                alpha = isHighlighted ? 0.72 : 1.0
                return
            }
            UIView.animate(
                withDuration: isHighlighted ? 0.08 : 0.22,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.94, y: 0.94)
                    : .identity
                self.alpha = self.isHighlighted ? 0.78 : 1.0
            }
        }
    }

    private func applyBorderColors() {
        let accent = UIColor.biliAccent
        ringView.layer.borderColor = accent.cgColor
        circleView.layer.borderColor = isSelectedState
            ? UIColor.clear.cgColor
            : UIColor.label.withAlphaComponent(0.10).cgColor
    }

    func configure(isSelected: Bool, animated: Bool) {
        self.isSelectedState = isSelected
        let itemH = DynamicsFollowingRailMetrics.itemHeight(for: traitCollection)
        if abs(heightConstraint.constant - itemH) > 0.5 {
            heightConstraint.constant = itemH
        }

        let accent = UIColor.biliAccent
        ringView.isHidden = !isSelected
        circleView.backgroundColor = isSelected
            ? accent.withAlphaComponent(0.14)
            : .tertiarySystemFill
        applyBorderColors()

        iconView.tintColor = isSelected ? accent : .secondaryLabel
        titleLbl.font = UIKitFeedFont.font(
            for: .messageMeta,
            weight: isSelected ? .semibold : .regular,
            traitCollection: traitCollection
        )
        titleLbl.textColor = isSelected ? accent : .secondaryLabel
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]

        if animated && !UIAccessibility.isReduceMotionEnabled {
            iconBox.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(
                withDuration: 0.3,
                delay: 0,
                usingSpringWithDamping: 0.6,
                initialSpringVelocity: 0.5,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.iconBox.transform = .identity
            }
        }
    }
}

// MARK: - SwiftUI Bridge (`UIViewRepresentable` — Safe Anywhere, Zero UIViewController)

struct UIKitDynamicsFollowingPeopleCollectionView: UIViewRepresentable {
    let people: [DynamicFollowingPerson]
    let selectedMID: Int?
    let isLoading: Bool
    let hasLoaded: Bool
    let hasMore: Bool
    let failure: String?
    let onSelectAll: () -> Void
    let onSelect: (DynamicFollowingPerson) -> Void
    let onLoadMore: () -> Void
    let onRetry: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> DynamicsFollowingRailView {
        DynamicsFollowingRailView()
    }

    func updateUIView(_ view: DynamicsFollowingRailView, context: Context) {
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.update(
            people: people,
            selectedMID: selectedMID,
            isLoading: isLoading,
            hasLoaded: hasLoaded,
            hasMore: hasMore,
            failure: failure,
            onSelectAll: onSelectAll,
            onSelect: onSelect,
            onLoadMore: onLoadMore,
            onRetry: onRetry
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: DynamicsFollowingRailView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        let height = DynamicsFollowingRailMetrics.railHeight(for: uiView.traitCollection)
        return CGSize(width: width.isFinite && width > 0 ? width : 200, height: height)
    }
}

// MARK: - Pure UIKit Horizontal Following Rail (`UIView` + `UICollectionView`)

@MainActor
final class DynamicsFollowingRailView: UIView,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching
{
    private enum Item: Equatable {
        case person(mid: Int, name: String, face: String, hasUpdate: Bool, isSelected: Bool)
        case skeleton(Int)
        case spinner
        case status(text: String?, buttonTitle: String?, isRetry: Bool)
    }

    private struct PaginationGateKey: Equatable {
        let count: Int
        let lastMID: Int?
    }

    private let collectionView: UICollectionView
    private let prefetchCoordinator = UIKitPrefetchCoordinator()
    private var items: [Item] = []
    private var peopleByMID: [Int: DynamicFollowingPerson] = [:]
    private var peopleOrder: [Int] = []
    private var isLoading = false
    private var hasMore = false
    private var failure: String?
    private var lastPaginationGateKey: PaginationGateKey?

    private var onSelectAll: (() -> Void)?
    private var onSelect: ((DynamicFollowingPerson) -> Void)?
    private var onLoadMore: (() -> Void)?
    private var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 4
        layout.minimumInteritemSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: frame)
        backgroundColor = .clear

        collectionView.backgroundColor = .clear
        collectionView.scrollsToTop = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        collectionView.register(
            DynamicsFollowingPersonCell.self,
            forCellWithReuseIdentifier: DynamicsFollowingPersonCell.reuseIdentifier
        )
        collectionView.register(
            DynamicsFollowingSkeletonCell.self,
            forCellWithReuseIdentifier: DynamicsFollowingSkeletonCell.reuseIdentifier
        )
        collectionView.register(
            DynamicsFollowingStatusCell.self,
            forCellWithReuseIdentifier: DynamicsFollowingStatusCell.reuseIdentifier
        )

        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        people: [DynamicFollowingPerson],
        selectedMID: Int?,
        isLoading: Bool,
        hasLoaded: Bool,
        hasMore: Bool,
        failure: String?,
        onSelectAll: @escaping () -> Void,
        onSelect: @escaping (DynamicFollowingPerson) -> Void,
        onLoadMore: @escaping () -> Void,
        onRetry: @escaping () -> Void
    ) {
        self.onSelectAll = onSelectAll
        self.onSelect = onSelect
        self.onLoadMore = onLoadMore
        self.onRetry = onRetry
        self.isLoading = isLoading
        self.hasMore = hasMore
        self.failure = failure

        let previousCount = peopleOrder.count
        let previousLastMID = peopleOrder.last
        var map: [Int: DynamicFollowingPerson] = [:]
        map.reserveCapacity(people.count)
        var order: [Int] = []
        order.reserveCapacity(people.count)
        for p in people {
            map[p.mid] = p
            order.append(p.mid)
        }
        self.peopleByMID = map
        self.peopleOrder = order

        if order.count != previousCount || order.last != previousLastMID || failure != nil {
            lastPaginationGateKey = nil
        }

        var nextItems: [Item] = []
        if !people.isEmpty {
            nextItems.reserveCapacity(people.count + 1)
            for p in people {
                nextItems.append(.person(
                    mid: p.mid,
                    name: p.displayName,
                    face: p.face ?? "",
                    hasUpdate: p.hasUpdate,
                    isSelected: selectedMID == p.mid
                ))
            }
            if isLoading {
                nextItems.append(.spinner)
            } else if let failure {
                nextItems.append(.status(text: failure, buttonTitle: String(localized: "Retry"), isRetry: true))
            } else if hasMore {
                nextItems.append(.status(text: nil, buttonTitle: String(localized: "Load More Updates"), isRetry: false))
            }
        } else if isLoading {
            nextItems = (0..<4).map { .skeleton($0) }
        } else if let failure {
            nextItems = [.status(text: failure, buttonTitle: String(localized: "Retry"), isRetry: true)]
        } else if hasLoaded {
            nextItems = [.status(
                text: String(localized: "No recent updates"),
                buttonTitle: hasMore ? String(localized: "Load More Updates") : nil,
                isRetry: false
            )]
        } else {
            nextItems = [.status(text: nil, buttonTitle: String(localized: "Retry"), isRetry: true)]
        }

        let oldItems = self.items
        guard oldItems != nextItems else { return }
        self.items = nextItems

        // Fast incremental path when the leading people prefix is preserved
        // (covers selection/update changes, spinner/status tail swaps, and tail pagination appends).
        let oldPeopleCount = leadingPersonCount(in: oldItems)
        let newPeopleCount = leadingPersonCount(in: nextItems)
        if oldPeopleCount > 0, newPeopleCount >= oldPeopleCount,
           prefixesMatchByMID(oldItems: oldItems, nextItems: nextItems, count: oldPeopleCount) {
            for idx in 0..<oldPeopleCount where oldItems[idx] != nextItems[idx] {
                let path = IndexPath(item: idx, section: 0)
                if let cell = collectionView.cellForItem(at: path) as? DynamicsFollowingPersonCell,
                   case .person(_, let name, let face, let hasUpdate, let isSelected) = nextItems[idx] {
                    cell.configure(
                        name: name,
                        face: face,
                        hasUpdate: hasUpdate,
                        isSelected: isSelected,
                        animated: true
                    )
                }
            }

            let oldTailStart = oldPeopleCount
            let oldTail = oldItems[oldTailStart...]
            let newTail = nextItems[oldTailStart...]
            if !oldTail.elementsEqual(newTail) {
                if collectionView.window != nil,
                   collectionView.numberOfItems(inSection: 0) == oldItems.count {
                    let deletePaths = (oldTailStart..<oldItems.count).map { IndexPath(item: $0, section: 0) }
                    let insertPaths = (oldTailStart..<nextItems.count).map { IndexPath(item: $0, section: 0) }
                    UIView.performWithoutAnimation {
                        collectionView.performBatchUpdates {
                            if !deletePaths.isEmpty {
                                collectionView.deleteItems(at: deletePaths)
                            }
                            if !insertPaths.isEmpty {
                                collectionView.insertItems(at: insertPaths)
                            }
                        }
                    }
                } else {
                    prefetchCoordinator.cancelAll()
                    UIView.performWithoutAnimation {
                        collectionView.reloadData()
                    }
                }
            }

            scrollSelectedPersonIntoViewIfNeeded(
                selectedMID: selectedMID,
                animated: !UIAccessibility.isReduceMotionEnabled
            )
            return
        }

        let wasSkeletonOrEmpty: Bool = oldItems.isEmpty || oldItems.allSatisfy {
            if case .skeleton = $0 { return true }
            return false
        }
        let hasPeopleNow = nextItems.contains {
            if case .person = $0 { return true }
            return false
        }
        if wasSkeletonOrEmpty && hasPeopleNow && !UIAccessibility.isReduceMotionEnabled {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.2
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            collectionView.layer.add(transition, forKey: "followingRailFade")
        }

        prefetchCoordinator.cancelAll()
        UIView.performWithoutAnimation {
            collectionView.reloadData()
        }
        scrollSelectedPersonIntoViewIfNeeded(
            selectedMID: selectedMID,
            animated: !wasSkeletonOrEmpty && !UIAccessibility.isReduceMotionEnabled
        )
    }

    private func leadingPersonCount(in list: [Item]) -> Int {
        var count = 0
        for item in list {
            guard case .person = item else { break }
            count += 1
        }
        return count
    }

    private func prefixesMatchByMID(oldItems: [Item], nextItems: [Item], count: Int) -> Bool {
        for idx in 0..<count {
            guard case .person(let oldMID, _, _, _, _) = oldItems[idx],
                  case .person(let newMID, _, _, _, _) = nextItems[idx],
                  oldMID == newMID else {
                return false
            }
        }
        return true
    }

    private func avatarRequest(for indexPath: IndexPath) -> UIKitCoverPipeline.CoverRequest? {
        guard indexPath.item >= 0, indexPath.item < items.count,
              case .person(_, _, let face, _, _) = items[indexPath.item],
              !face.isEmpty else { return nil }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        return UIKitCoverPipeline.avatarRequest(
            urlString: face.httpsURL,
            pointSize: 44,
            scale: scale
        )
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
            self?.avatarRequest(for: indexPath)
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }

    private func scrollSelectedPersonIntoViewIfNeeded(selectedMID: Int?, animated: Bool) {
        guard let selectedMID,
              collectionView.bounds.width > 1,
              let selectedIndex = items.firstIndex(where: {
                  if case .person(let mid, _, _, _, _) = $0 { return mid == selectedMID }
                  return false
              }),
              selectedIndex < collectionView.numberOfItems(inSection: 0) else { return }
        let path = IndexPath(item: selectedIndex, section: 0)
        if let attrs = collectionView.layoutAttributesForItem(at: path),
           !collectionView.bounds.contains(attrs.frame) {
            collectionView.scrollToItem(
                at: path,
                at: .centeredHorizontally,
                animated: animated
            )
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
        switch item {
        case .person(_, let name, let face, let hasUpdate, let isSelected):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: DynamicsFollowingPersonCell.reuseIdentifier,
                for: indexPath
            ) as? DynamicsFollowingPersonCell else { return UICollectionViewCell() }
            cell.configure(name: name, face: face, hasUpdate: hasUpdate, isSelected: isSelected, animated: false)
            return cell

        case .skeleton:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: DynamicsFollowingSkeletonCell.reuseIdentifier,
                for: indexPath
            ) as? DynamicsFollowingSkeletonCell else { return UICollectionViewCell() }
            return cell

        case .spinner:
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: DynamicsFollowingStatusCell.reuseIdentifier,
                for: indexPath
            ) as? DynamicsFollowingStatusCell else { return UICollectionViewCell() }
            cell.configureSpinner()
            return cell

        case .status(let text, let buttonTitle, let isRetry):
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: DynamicsFollowingStatusCell.reuseIdentifier,
                for: indexPath
            ) as? DynamicsFollowingStatusCell else { return UICollectionViewCell() }
            cell.configureStatus(text: text, buttonTitle: buttonTitle) { [weak self] in
                if isRetry { self?.onRetry?() } else { self?.onLoadMore?() }
            }
            return cell
        }
    }

    // MARK: - UICollectionViewDelegate & FlowLayout

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let itemHeight = DynamicsFollowingRailMetrics.itemHeight(for: traitCollection)
        switch items[indexPath.item] {
        case .person, .skeleton:
            return CGSize(width: 66, height: itemHeight)
        case .spinner:
            return CGSize(width: 32, height: itemHeight)
        case .status(let text, let buttonTitle, _):
            let font = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let textWidth = text.map { ceil(($0 as NSString).size(withAttributes: attrs).width) } ?? 0
            let btnWidth = buttonTitle.map { ceil(($0 as NSString).size(withAttributes: attrs).width) } ?? 0
            let width = max(108, max(textWidth, btnWidth) + 20)
            return CGSize(width: width, height: itemHeight)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard case .person(let mid, _, _, _, let isSelected) = items[indexPath.item] else { return }
        if isSelected {
            onSelectAll?()
        } else if let person = peopleByMID[mid] {
            onSelect?(person)
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard hasMore, !isLoading, failure == nil else { return }
        let personCount = peopleOrder.count
        guard personCount > 0 else { return }
        if indexPath.item >= max(0, personCount - 3) {
            let key = PaginationGateKey(count: personCount, lastMID: peopleOrder.last)
            guard lastPaginationGateKey != key else { return }
            lastPaginationGateKey = key
            onLoadMore?()
        }
    }
}

// MARK: - Cells

@MainActor
private final class DynamicsFollowingPersonCell: UICollectionViewCell {
    static let reuseIdentifier = "DynamicsFollowingPersonCell"

    private let avatarBox = UIView()
    private let ringView = UIView()
    private let avatarView = UIImageView()
    private let unreadDot = UIView()
    private let nameLabel = UILabel()
    private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
    private var isSelectedState = false
    private var hasUpdateState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isAccessibilityElement = true

        avatarBox.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(avatarBox)

        ringView.backgroundColor = .clear
        ringView.layer.cornerRadius = 25
        ringView.translatesAutoresizingMaskIntoConstraints = false
        avatarBox.addSubview(ringView)

        avatarView.contentMode = .scaleAspectFill
        avatarView.backgroundColor = .tertiarySystemFill
        avatarView.layer.cornerRadius = 22
        avatarView.clipsToBounds = true
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarBox.addSubview(avatarView)

        unreadDot.backgroundColor = .biliAccent
        unreadDot.layer.cornerRadius = 5
        unreadDot.layer.borderWidth = 2
        unreadDot.layer.borderColor = UIColor.systemBackground.cgColor
        unreadDot.translatesAutoresizingMaskIntoConstraints = false
        avatarBox.addSubview(unreadDot)

        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        NSLayoutConstraint.activate([
            avatarBox.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            avatarBox.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            avatarBox.widthAnchor.constraint(equalToConstant: 52),
            avatarBox.heightAnchor.constraint(equalToConstant: 52),

            ringView.centerXAnchor.constraint(equalTo: avatarBox.centerXAnchor),
            ringView.centerYAnchor.constraint(equalTo: avatarBox.centerYAnchor),
            ringView.widthAnchor.constraint(equalToConstant: 50),
            ringView.heightAnchor.constraint(equalToConstant: 50),

            avatarView.centerXAnchor.constraint(equalTo: avatarBox.centerXAnchor),
            avatarView.centerYAnchor.constraint(equalTo: avatarBox.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 44),
            avatarView.heightAnchor.constraint(equalToConstant: 44),

            unreadDot.topAnchor.constraint(equalTo: avatarBox.topAnchor, constant: 1),
            unreadDot.trailingAnchor.constraint(equalTo: avatarBox.trailingAnchor, constant: -1),
            unreadDot.widthAnchor.constraint(equalToConstant: 10),
            unreadDot.heightAnchor.constraint(equalToConstant: 10),

            nameLabel.topAnchor.constraint(equalTo: avatarBox.bottomAnchor, constant: 5),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DynamicsFollowingPersonCell, _) in
            self.applyBorderColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        UIKitCoverPipeline.cancel(on: avatarView, activeRequest: &activeAvatarRequest)
        layer.removeAllAnimations()
        contentView.layer.removeAllAnimations()
        avatarBox.layer.removeAllAnimations()
        contentView.transform = .identity
        contentView.alpha = 1.0
        avatarBox.transform = .identity
    }

    override var isHighlighted: Bool {
        didSet {
            if UIAccessibility.isReduceMotionEnabled {
                contentView.alpha = isHighlighted ? 0.72 : 1.0
                return
            }
            UIView.animate(
                withDuration: isHighlighted ? 0.08 : 0.22,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.contentView.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.94, y: 0.94)
                    : .identity
                self.contentView.alpha = self.isHighlighted ? 0.78 : 1.0
            }
        }
    }

    private func applyBorderColors() {
        let accent = UIColor.biliAccent
        if isSelectedState {
            ringView.isHidden = false
            ringView.layer.borderColor = accent.cgColor
            ringView.layer.borderWidth = 2
        } else if hasUpdateState {
            ringView.isHidden = false
            ringView.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
            ringView.layer.borderWidth = 1.5
        } else {
            ringView.isHidden = true
        }
        unreadDot.backgroundColor = accent
        unreadDot.layer.borderColor = UIColor.systemBackground.cgColor
    }

    func configure(
        name: String,
        face: String,
        hasUpdate: Bool,
        isSelected: Bool,
        animated: Bool
    ) {
        self.isSelectedState = isSelected
        self.hasUpdateState = hasUpdate
        applyBorderColors()

        unreadDot.isHidden = !hasUpdate

        let accent = UIColor.biliAccent
        let font = UIKitFeedFont.font(
            for: .messageMeta,
            weight: isSelected ? .semibold : .regular,
            traitCollection: traitCollection
        )
        nameLabel.font = font
        nameLabel.textColor = isSelected ? accent : .secondaryLabel
        nameLabel.text = name

        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let request = UIKitCoverPipeline.avatarRequest(
            urlString: face.isEmpty ? nil : face.httpsURL,
            pointSize: 44,
            scale: scale
        )
        UIKitCoverPipeline.apply(to: avatarView, request: request, activeRequest: &activeAvatarRequest)

        if animated && !UIAccessibility.isReduceMotionEnabled {
            avatarBox.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(
                withDuration: 0.3,
                delay: 0,
                usingSpringWithDamping: 0.6,
                initialSpringVelocity: 0.5,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.avatarBox.transform = .identity
            }
        }
        isAccessibilityElement = true
        accessibilityLabel = name
        accessibilityValue = isSelected ? String(localized: "Selected") : ""
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }
}

@MainActor
private final class DynamicsFollowingSkeletonCell: UICollectionViewCell {
    static let reuseIdentifier = "DynamicsFollowingSkeletonCell"

    private let circle = UIView()
    private let bar = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Loading recent people")

        circle.backgroundColor = .secondarySystemFill
        circle.layer.cornerRadius = 22
        circle.translatesAutoresizingMaskIntoConstraints = false

        bar.backgroundColor = .secondarySystemFill
        bar.layer.cornerRadius = AppRadius.badge
        bar.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(circle)
        contentView.addSubview(bar)

        NSLayoutConstraint.activate([
            circle.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            circle.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            circle.widthAnchor.constraint(equalToConstant: 44),
            circle.heightAnchor.constraint(equalToConstant: 44),

            bar.topAnchor.constraint(equalTo: circle.bottomAnchor, constant: 9),
            bar.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            bar.widthAnchor.constraint(equalToConstant: 42),
            bar.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startPulse()
        } else {
            contentView.layer.removeAnimation(forKey: "skeletonPulse")
        }
    }

    private func startPulse() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        guard contentView.layer.animation(forKey: "skeletonPulse") == nil else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.45
        anim.duration = 0.85
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        contentView.layer.add(anim, forKey: "skeletonPulse")
    }
}

@MainActor
private final class DynamicsFollowingStatusCell: UICollectionViewCell {
    static let reuseIdentifier = "DynamicsFollowingStatusCell"

    private let stack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var onAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)

        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 2

        actionButton.addTarget(self, action: #selector(handleAction), for: .touchUpInside)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(messageLabel)
        stack.addArrangedSubview(actionButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureSpinner() {
        onAction = nil
        spinner.startAnimating()
        messageLabel.isHidden = true
        actionButton.isHidden = true
    }

    func configureStatus(text: String?, buttonTitle: String?, onAction: @escaping () -> Void) {
        self.onAction = onAction
        spinner.stopAnimating()
        let font = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection)
        messageLabel.font = font
        messageLabel.text = text
        messageLabel.isHidden = (text ?? "").isEmpty

        if let buttonTitle, !buttonTitle.isEmpty {
            actionButton.isHidden = false
            actionButton.titleLabel?.font = font
            actionButton.setTitle(buttonTitle, for: .normal)
            actionButton.setTitleColor(.biliAccent, for: .normal)
        } else {
            actionButton.isHidden = true
        }
    }

    @objc private func handleAction() {
        onAction?()
    }
}

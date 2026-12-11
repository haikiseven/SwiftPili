import SwiftUI
import UIKit

/// Pure UIKit horizontal tab & pill selector bar (`UIScrollView` + reusable UIKit buttons)
/// matching the app's exact native styles with smooth auto-centering and zero SwiftUI scroll jitter:
/// - `.sectionTabs`: Matches `SectionTabBar` (plain text tabs + 18×3 sliding bottom capsule indicator)
/// - `.compact`: Matches `HomeSubTabPillBar` (solid accent capsule pills)
/// - `.filterChip`: Matches `UnifiedFilterChipLabel` (light tinted caption filter chips)
struct UIKitPillBar<Item: Hashable>: View {
    struct Entry: Equatable {
        let id: Item
        let title: String
        let subtitle: String?
        let showsDot: Bool

        init(id: Item, title: String, subtitle: String? = nil, showsDot: Bool = false) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.showsDot = showsDot
        }
    }

    enum Style {
        case sectionTabs
        case compact
        case filterChip
    }

    let entries: [Entry]
    let selection: Item?
    var style: Style = .compact
    var horizontalInset: CGFloat = AppSpacing.m
    var verticalInset: CGFloat = 6
    let onSelect: (Item) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let accentStore = AccentStore.shared
        let accentToken = PillBarAccentToken(theme: accentStore.theme, scope: accentStore.scope)
        PillBarRepresentable(
            entries: entries,
            selection: selection,
            style: style,
            horizontalInset: horizontalInset,
            verticalInset: verticalInset,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            accentToken: accentToken,
            onSelect: onSelect
        )
    }
}

private struct PillBarAccentToken: Equatable {
    let theme: AccentTheme?
    let scope: AccentScope
}

private struct PillBarRepresentable<Item: Hashable>: UIViewRepresentable {
    let entries: [UIKitPillBar<Item>.Entry]
    let selection: Item?
    let style: UIKitPillBar<Item>.Style
    let horizontalInset: CGFloat
    let verticalInset: CGFloat
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
    let accentToken: PillBarAccentToken
    let onSelect: (Item) -> Void

    func makeUIView(context: Context) -> PillBarView<Item> {
        PillBarView()
    }

    func updateUIView(_ view: PillBarView<Item>, context: Context) {
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.update(
            entries: entries,
            selection: selection,
            style: style,
            horizontalInset: horizontalInset,
            verticalInset: verticalInset,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            accentToken: accentToken,
            onSelect: onSelect
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PillBarView<Item>, context: Context) -> CGSize? {
        let height = uiView.intrinsicBarHeight(for: style, verticalInset: verticalInset)
        guard let proposedWidth = proposal.width else {
            return CGSize(width: max(1, uiView.idealContentWidth), height: height)
        }
        if proposedWidth == 0 {
            return CGSize(width: 0, height: height)
        }
        if proposedWidth.isFinite, proposedWidth > 0 {
            return CGSize(width: proposedWidth, height: height)
        }
        return CGSize(width: max(1, uiView.idealContentWidth), height: height)
    }
}

private final class PillBarScrollView: UIScrollView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollsToTop = false
        delaysContentTouches = true
        canCancelContentTouches = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        alwaysBounceHorizontal = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

@MainActor
private final class PillButton: UIButton {
    struct Appearance {
        let title: String
        let subtitle: String?
        let titleFont: UIFont
        let subtitleFont: UIFont
        let titleColor: UIColor
        let subtitleColor: UIColor
        let showsCapsule: Bool
        let cornerRadius: CGFloat?
        let capsuleFillColor: UIColor
        let capsuleBorderColor: UIColor
        let horizontalPadding: CGFloat
        let topPadding: CGFloat
        let bottomPadding: CGFloat
        let minWidth: CGFloat
        let minHeight: CGFloat
        let isActive: Bool
    }

    private let capsuleView = UIView()
    private let contentStack = UIStackView()
    private let pillTitleLabel = UILabel()
    private let pillSubtitleLabel = UILabel()

    private var showsCapsule = false
    private var explicitCornerRadius: CGFloat?
    private var borderColor: UIColor = .clear

    private var stackLeading: NSLayoutConstraint!
    private var stackTrailing: NSLayoutConstraint!
    private var stackTop: NSLayoutConstraint!
    private var stackBottom: NSLayoutConstraint!
    private var minWidthConstraint: NSLayoutConstraint!
    private var minHeightConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true

        capsuleView.isUserInteractionEnabled = false
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.layer.borderWidth = AppStroke.hairlineWidth
        capsuleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsuleView)

        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 1
        contentStack.isUserInteractionEnabled = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        pillTitleLabel.numberOfLines = 1
        pillTitleLabel.lineBreakMode = .byTruncatingTail
        pillTitleLabel.textAlignment = .center
        pillTitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        pillTitleLabel.setContentHuggingPriority(.required, for: .horizontal)

        pillSubtitleLabel.numberOfLines = 1
        pillSubtitleLabel.lineBreakMode = .byTruncatingTail
        pillSubtitleLabel.textAlignment = .center
        pillSubtitleLabel.isHidden = true
        pillSubtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        pillSubtitleLabel.setContentHuggingPriority(.required, for: .horizontal)

        contentStack.addArrangedSubview(pillTitleLabel)
        contentStack.addArrangedSubview(pillSubtitleLabel)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        stackLeading = contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12)
        stackTrailing = contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        stackTop = contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6)
        stackBottom = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6)
        minWidthConstraint = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        minHeightConstraint = heightAnchor.constraint(greaterThanOrEqualToConstant: 34)

        NSLayoutConstraint.activate([
            capsuleView.topAnchor.constraint(equalTo: topAnchor),
            capsuleView.bottomAnchor.constraint(equalTo: bottomAnchor),
            capsuleView.leadingAnchor.constraint(equalTo: leadingAnchor),
            capsuleView.trailingAnchor.constraint(equalTo: trailingAnchor),

            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackLeading,
            stackTrailing,
            stackTop,
            stackBottom,
            minWidthConstraint,
            minHeightConstraint,
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.refreshBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if showsCapsule {
            let radius = explicitCornerRadius ?? (capsuleView.bounds.height * 0.5)
            if abs(capsuleView.layer.cornerRadius - radius) > 0.25 {
                capsuleView.layer.cornerRadius = radius
            }
        }
    }

    func apply(_ appearance: Appearance, animated: Bool) {
        showsCapsule = appearance.showsCapsule
        explicitCornerRadius = appearance.cornerRadius
        borderColor = appearance.capsuleBorderColor

        stackLeading.constant = appearance.horizontalPadding
        stackTrailing.constant = -appearance.horizontalPadding
        stackTop.constant = appearance.topPadding
        stackBottom.constant = -appearance.bottomPadding
        minWidthConstraint.constant = appearance.minWidth
        minHeightConstraint.constant = appearance.minHeight

        capsuleView.isHidden = !appearance.showsCapsule
        let hasBorder = appearance.showsCapsule && appearance.capsuleBorderColor != .clear
        capsuleView.layer.borderWidth = hasBorder ? AppStroke.hairlineWidth : 0

        let hasSubtitle = !(appearance.subtitle?.isEmpty ?? true)
        pillSubtitleLabel.isHidden = !hasSubtitle

        let resolvedBorderCG = appearance.capsuleBorderColor.resolvedColor(with: traitCollection).cgColor
        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled

        if shouldAnimate {
            if appearance.showsCapsule {
                let fromBorder = capsuleView.layer.presentation()?.borderColor ?? capsuleView.layer.borderColor
                if fromBorder != resolvedBorderCG {
                    let borderAnim = CABasicAnimation(keyPath: "borderColor")
                    borderAnim.fromValue = fromBorder
                    borderAnim.toValue = resolvedBorderCG
                    borderAnim.duration = 0.18
                    borderAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    capsuleView.layer.add(borderAnim, forKey: "pillBorderColor")
                }
                capsuleView.layer.borderColor = resolvedBorderCG

                UIView.animate(
                    withDuration: 0.18,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.capsuleView.backgroundColor = appearance.capsuleFillColor
                }
            } else {
                capsuleView.layer.removeAnimation(forKey: "pillBorderColor")
                capsuleView.backgroundColor = .clear
                capsuleView.layer.borderColor = nil
            }

            UIView.transition(
                with: pillTitleLabel,
                duration: 0.18,
                options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.pillTitleLabel.text = appearance.title
                self.pillTitleLabel.font = appearance.titleFont
                self.pillTitleLabel.textColor = appearance.titleColor
            }

            if hasSubtitle {
                UIView.transition(
                    with: pillSubtitleLabel,
                    duration: 0.18,
                    options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.pillSubtitleLabel.text = appearance.subtitle
                    self.pillSubtitleLabel.font = appearance.subtitleFont
                    self.pillSubtitleLabel.textColor = appearance.subtitleColor
                }
            } else {
                pillSubtitleLabel.text = nil
            }
        } else {
            capsuleView.layer.removeAnimation(forKey: "pillBorderColor")
            capsuleView.backgroundColor = appearance.showsCapsule ? appearance.capsuleFillColor : .clear
            capsuleView.layer.borderColor = appearance.showsCapsule ? resolvedBorderCG : nil
            pillTitleLabel.text = appearance.title
            pillTitleLabel.font = appearance.titleFont
            pillTitleLabel.textColor = appearance.titleColor
            pillSubtitleLabel.text = hasSubtitle ? appearance.subtitle : nil
            pillSubtitleLabel.font = appearance.subtitleFont
            pillSubtitleLabel.textColor = appearance.subtitleColor
        }

        isSelected = appearance.isActive
        accessibilityLabel = hasSubtitle
            ? "\(appearance.title), \(appearance.subtitle ?? "")"
            : appearance.title
        accessibilityTraits = appearance.isActive ? [.button, .selected] : [.button]

        if appearance.showsCapsule {
            if let explicit = appearance.cornerRadius {
                capsuleView.layer.cornerRadius = explicit
            } else if capsuleView.bounds.height > 0 {
                capsuleView.layer.cornerRadius = capsuleView.bounds.height * 0.5
            }
        }
    }

    private func refreshBorderColor() {
        guard showsCapsule else { return }
        capsuleView.layer.borderColor = borderColor.resolvedColor(with: traitCollection).cgColor
    }
}

private final class PillContentHostView: UIView {
    var onDidLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onDidLayout?()
    }
}

@MainActor
final class PillBarView<Item: Hashable>: UIView {
    private let scrollView = PillBarScrollView()
    private let contentHost = PillContentHostView()
    private let stackView = UIStackView()
    private let indicatorView = UIView()

    private var buttons: [PillButton] = []
    private var renderedEntries: [UIKitPillBar<Item>.Entry] = []
    private var currentSelection: Item?
    private var currentStyle: UIKitPillBar<Item>.Style = .compact
    private var currentVerticalInset: CGFloat = 6
    private var currentHorizontalInset: CGFloat = AppSpacing.m
    private var lastColorScheme: ColorScheme?
    private var lastDynamicTypeSize: DynamicTypeSize?
    private var lastAccentToken: PillBarAccentToken?
    private var onSelect: ((Item) -> Void)?

    private var cachedBarHeight: CGFloat?
    private var cachedIdealWidth: CGFloat?

    private var hasPositionedIndicator = false
    private var isAnimatingIndicator = false
    private var suppressesLayoutIndicatorSync = false
    private var indicatorAnimationToken: UInt64 = 0
    private var hasCenteredInitialSelection = false
    private var pendingCenterIndex: Int?
    private var pendingCenterAnimated = false

    private var stackLeading: NSLayoutConstraint!
    private var stackTrailing: NSLayoutConstraint!
    private var stackTop: NSLayoutConstraint!
    private var stackBottom: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        contentHost.backgroundColor = .clear
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.onDidLayout = { [weak self] in
            guard let self else { return }
            if self.usesIndicator, !self.isAnimatingIndicator, !self.suppressesLayoutIndicatorSync {
                self.updateIndicatorFrame(animated: false)
            }
            if let pendingIndex = self.pendingCenterIndex, self.scrollView.bounds.width > 1 {
                self.pendingCenterIndex = nil
                self.centerButtonIfNeeded(at: pendingIndex, animated: self.pendingCenterAnimated)
            }
        }
        scrollView.addSubview(contentHost)

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = AppSpacing.s
        stackView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(stackView)

        indicatorView.layer.cornerRadius = 1.5
        indicatorView.layer.cornerCurve = .continuous
        indicatorView.isUserInteractionEnabled = false
        indicatorView.isHidden = true
        contentHost.addSubview(indicatorView)

        stackLeading = stackView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: AppSpacing.m)
        stackTrailing = stackView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: -AppSpacing.m)
        stackTop = stackView.topAnchor.constraint(greaterThanOrEqualTo: contentHost.topAnchor, constant: 6)
        stackTop.priority = UILayoutPriority(999)
        stackBottom = stackView.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor, constant: -6)
        stackBottom.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),

            contentHost.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentHost.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentHost.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            stackView.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
            stackLeading,
            stackTrailing,
            stackTop,
            stackBottom,
        ])

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (self: Self, _) in
            self.cachedBarHeight = nil
            self.cachedIdealWidth = nil
            self.applyStyles(animated: false)
            self.invalidateIntrinsicContentSize()
            self.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var usesIndicator: Bool {
        currentStyle == .sectionTabs || currentStyle == .compact
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        if usesIndicator, !isAnimatingIndicator, !suppressesLayoutIndicatorSync {
            updateIndicatorFrame(animated: false)
        }
        if let pendingIndex = pendingCenterIndex {
            pendingCenterIndex = nil
            centerButtonIfNeeded(at: pendingIndex, animated: pendingCenterAnimated)
        }
    }

    var idealContentWidth: CGFloat {
        if let cachedIdealWidth { return cachedIdealWidth }
        let horizontalInsets = max(0, stackLeading.constant) + max(0, -stackTrailing.constant)
        let spacing = stackView.spacing
        let titleFont: UIFont
        let hPad: CGFloat
        switch currentStyle {
        case .sectionTabs:
            titleFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title3).pointSize, weight: .bold)
            hPad = 0
        case .compact:
            titleFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
            hPad = 4
        case .filterChip:
            titleFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
            hPad = UnifiedFilterBarMetrics.chipHorizontalPadding
        }
        var totalWidth: CGFloat = horizontalInsets
        for (idx, entry) in renderedEntries.enumerated() {
            if idx > 0 { totalWidth += spacing }
            let textWidth = ceil((entry.title as NSString).size(withAttributes: [.font: titleFont]).width)
            totalWidth += textWidth + hPad * 2 + 2
        }
        let result = ceil(max(1, totalWidth))
        cachedIdealWidth = result
        return result
    }

    func intrinsicBarHeight(for style: UIKitPillBar<Item>.Style, verticalInset: CGFloat) -> CGFloat {
        if let cachedBarHeight, currentStyle == style, abs(currentVerticalInset - verticalInset) < 0.5 {
            return cachedBarHeight
        }
        let hasSubtitles = renderedEntries.contains { !($0.subtitle?.isEmpty ?? true) }
        let subtitleFont = UIFont.preferredFont(forTextStyle: .caption2)
        let subtitleExtra: CGFloat = hasSubtitles ? ceil(subtitleFont.lineHeight * 1.2) + 2 : 0

        let baselineButtonHeight: CGFloat
        switch style {
        case .sectionTabs:
            let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title3).pointSize, weight: .bold)
            baselineButtonHeight = max(AppTopBarCircleButton.visualDiameter, ceil(font.lineHeight * 1.22) + subtitleExtra + 14)
        case .compact:
            let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
            baselineButtonHeight = max(34, ceil(font.lineHeight * 1.2) + subtitleExtra + 14)
        case .filterChip:
            let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
            baselineButtonHeight = max(32, ceil(font.lineHeight * 1.2) + subtitleExtra + UnifiedFilterBarMetrics.chipVerticalPadding * 2)
        }

        let result = ceil(baselineButtonHeight + verticalInset * 2)
        if currentStyle == style, abs(currentVerticalInset - verticalInset) < 0.5 {
            cachedBarHeight = result
        }
        return result
    }

    func configure(
        entries: [UIKitPillBar<Item>.Entry],
        selection: Item?,
        style: UIKitPillBar<Item>.Style = .filterChip,
        horizontalInset: CGFloat = 0,
        verticalInset: CGFloat = 2,
        onSelect: @escaping (Item) -> Void
    ) {
        let colorScheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        let dynamicTypeSize = DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large
        let accentStore = AccentStore.shared
        let accentToken = PillBarAccentToken(theme: accentStore.theme, scope: accentStore.scope)
        update(
            entries: entries,
            selection: selection,
            style: style,
            horizontalInset: horizontalInset,
            verticalInset: verticalInset,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            accentToken: accentToken,
            onSelect: onSelect
        )
    }

    fileprivate func update(
        entries: [UIKitPillBar<Item>.Entry],
        selection: Item?,
        style: UIKitPillBar<Item>.Style,
        horizontalInset: CGFloat,
        verticalInset: CGFloat,
        colorScheme: ColorScheme,
        dynamicTypeSize: DynamicTypeSize,
        accentToken: PillBarAccentToken,
        onSelect: @escaping (Item) -> Void
    ) {
        self.onSelect = onSelect
        let effectiveHInset = horizontalInset
        stackLeading.constant = effectiveHInset
        stackTrailing.constant = -effectiveHInset
        stackTop.constant = verticalInset
        stackBottom.constant = -verticalInset
        stackView.spacing = style == .sectionTabs ? 22 : (style == .compact ? 20 : UnifiedFilterBarMetrics.itemSpacing)

        let entriesChanged = entries != renderedEntries
        let selectionChanged = selection != currentSelection
        let styleChanged = style != currentStyle
        let visualEnvironmentChanged =
            lastColorScheme != colorScheme
            || lastDynamicTypeSize != dynamicTypeSize
            || lastAccentToken != accentToken
            || abs(currentVerticalInset - verticalInset) > 0.5
            || abs(currentHorizontalInset - horizontalInset) > 0.5

        currentStyle = style
        currentSelection = selection
        currentVerticalInset = verticalInset
        currentHorizontalInset = horizontalInset
        lastColorScheme = colorScheme
        lastDynamicTypeSize = dynamicTypeSize
        lastAccentToken = accentToken

        if entriesChanged || styleChanged || visualEnvironmentChanged {
            cachedBarHeight = nil
            cachedIdealWidth = nil
        }

        if entriesChanged || styleChanged {
            renderedEntries = entries
            hasPositionedIndicator = false
            isAnimatingIndicator = false
            indicatorAnimationToken &+= 1
            rebuildButtons(entries)
            applyStyles(animated: false)
            invalidateIntrinsicContentSize()
        } else if selectionChanged {
            applyStyles(animated: true)
            if visualEnvironmentChanged {
                invalidateIntrinsicContentSize()
            }
        } else if visualEnvironmentChanged {
            applyStyles(animated: false)
            invalidateIntrinsicContentSize()
        }

        if usesIndicator,
           entriesChanged || selectionChanged || styleChanged || visualEnvironmentChanged {
            setNeedsLayout()
            if bounds.width > 1, bounds.height > 1 {
                suppressesLayoutIndicatorSync = true
                defer { suppressesLayoutIndicatorSync = false }
                layoutIfNeeded()
                updateIndicatorFrame(animated: selectionChanged && hasPositionedIndicator)
            }
        }

        if let index = entries.firstIndex(where: { $0.id == selection }), buttons.indices.contains(index) {
            if !hasCenteredInitialSelection {
                hasCenteredInitialSelection = true
                scheduleCentering(at: index, animated: false)
            } else if selectionChanged {
                scheduleCentering(at: index, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    private func scheduleCentering(at index: Int, animated: Bool) {
        if scrollView.bounds.width <= 1 {
            pendingCenterIndex = index
            pendingCenterAnimated = animated
            setNeedsLayout()
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.centerButtonIfNeeded(at: index, animated: animated)
            }
        }
    }

    private func rebuildButtons(_ entries: [UIKitPillBar<Item>.Entry]) {
        for button in buttons {
            stackView.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        buttons.removeAll(keepingCapacity: true)

        for index in entries.indices {
            let button = PillButton(type: .custom)
            button.tag = index
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.renderedEntries.indices.contains(index) else { return }
                let entry = self.renderedEntries[index]
                guard entry.id != self.currentSelection else { return }
                self.onSelect?(entry.id)
            }, for: .touchUpInside)
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                self.animateButtonPress(button, pressed: true)
            }, for: [.touchDown, .touchDragEnter])
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                self.animateButtonPress(button, pressed: false)
            }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
            stackView.addArrangedSubview(button)
            buttons.append(button)
        }
    }

    private func animateButtonPress(_ button: UIButton, pressed: Bool) {
        if UIAccessibility.isReduceMotionEnabled {
            button.transform = .identity
            button.alpha = pressed ? 0.72 : 1.0
            return
        }
        let targetScale: CGFloat = (pressed && currentStyle != .sectionTabs) ? 0.94 : 1.0
        let targetAlpha: CGFloat = pressed ? (currentStyle == .sectionTabs ? 0.65 : 0.84) : 1.0
        UIView.animate(
            withDuration: pressed ? 0.08 : 0.2,
            delay: 0,
            usingSpringWithDamping: 0.82,
            initialSpringVelocity: 0.3,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            button.transform = CGAffineTransform(scaleX: targetScale, y: targetScale)
            button.alpha = targetAlpha
        }
    }

    private func applyStyles(animated: Bool) {
        let accent = UIColor.biliAccent
        let badgeFill = UIColor(AccentStore.shared.badgeFill)
        let subtitleFont = UIFont.preferredFont(forTextStyle: .caption2)

        indicatorView.isHidden = !usesIndicator
        indicatorView.backgroundColor = badgeFill

        switch currentStyle {
        case .sectionTabs:
            let activeSize = UIFont.preferredFont(forTextStyle: .title3).pointSize
            let inactiveSize = UIFont.preferredFont(forTextStyle: .callout).pointSize
            let boldFont = UIFont.systemFont(ofSize: activeSize, weight: .bold)
            let mediumFont = UIFont.systemFont(ofSize: inactiveSize, weight: .medium)

            for (index, button) in buttons.enumerated() {
                guard renderedEntries.indices.contains(index) else { continue }
                let entry = renderedEntries[index]
                let active = entry.id == currentSelection

                // Measure bold width so toggling weight never shifts sibling tabs horizontally.
                let boldWidth = ceil((entry.title as NSString).size(withAttributes: [.font: boldFont]).width)

                button.apply(
                    PillButton.Appearance(
                        title: entry.title,
                        subtitle: entry.subtitle,
                        titleFont: active ? boldFont : mediumFont,
                        subtitleFont: subtitleFont,
                        titleColor: active ? .label : .secondaryLabel,
                        subtitleColor: .secondaryLabel,
                        showsCapsule: false,
                        cornerRadius: nil,
                        capsuleFillColor: .clear,
                        capsuleBorderColor: .clear,
                        horizontalPadding: 0,
                        topPadding: 4,
                        bottomPadding: 8,
                        minWidth: boldWidth,
                        minHeight: AppTopBarCircleButton.visualDiameter,
                        isActive: active
                    ),
                    animated: false
                )
            }

        case .compact, .filterChip:
            let isFilterChip = currentStyle == .filterChip
            let textStyle: UIFont.TextStyle = isFilterChip ? .footnote : .subheadline
            let baseSize = UIFont.preferredFont(forTextStyle: textStyle).pointSize
            let semiboldFont = UIFont.systemFont(ofSize: baseSize, weight: .semibold)
            let inactiveFont = UIFont.systemFont(ofSize: baseSize, weight: isFilterChip ? .regular : .medium)
            let hPad: CGFloat = isFilterChip ? UnifiedFilterBarMetrics.chipHorizontalPadding : 4
            let topPad: CGFloat = isFilterChip ? UnifiedFilterBarMetrics.chipVerticalPadding : 4
            let bottomPad: CGFloat = isFilterChip ? UnifiedFilterBarMetrics.chipVerticalPadding : 10
            let minHeight: CGFloat = isFilterChip ? 32 : 34

            for (index, button) in buttons.enumerated() {
                guard renderedEntries.indices.contains(index) else { continue }
                let entry = renderedEntries[index]
                let active = entry.id == currentSelection
                let hasSubtitle = !(entry.subtitle?.isEmpty ?? true)

                let semiboldWidth = ceil((entry.title as NSString).size(withAttributes: [.font: semiboldFont]).width)

                let titleColor: UIColor = active
                    ? accent
                    : (hasSubtitle ? .label : .secondaryLabel)
                let subtitleColor: UIColor = active ? accent : .tertiaryLabel

                button.apply(
                    PillButton.Appearance(
                        title: entry.title,
                        subtitle: entry.subtitle,
                        titleFont: active ? semiboldFont : inactiveFont,
                        subtitleFont: active ? UIFont.systemFont(ofSize: subtitleFont.pointSize, weight: .semibold) : subtitleFont,
                        titleColor: titleColor,
                        subtitleColor: subtitleColor,
                        showsCapsule: false,
                        cornerRadius: nil,
                        capsuleFillColor: .clear,
                        capsuleBorderColor: .clear,
                        horizontalPadding: hPad,
                        topPadding: topPad,
                        bottomPadding: bottomPad,
                        minWidth: semiboldWidth + hPad * 2,
                        minHeight: minHeight,
                        isActive: active
                    ),
                    animated: animated
                )
            }
        }
    }

    private func updateIndicatorFrame(animated: Bool) {
        guard usesIndicator,
              let index = renderedEntries.firstIndex(where: { $0.id == currentSelection }),
              buttons.indices.contains(index)
        else {
            indicatorView.isHidden = true
            isAnimatingIndicator = false
            indicatorAnimationToken &+= 1
            return
        }
        let button = buttons[index]
        guard button.bounds.width > 0 else { return }
        hasPositionedIndicator = true
        let frameInHost = button.convert(button.bounds, to: contentHost)
        let hasSubtitle = !(renderedEntries[index].subtitle?.isEmpty ?? true)
        let indicatorWidth: CGFloat
        let indicatorHeight: CGFloat
        let bottomMargin: CGFloat
        if currentStyle == .sectionTabs {
            indicatorWidth = min(max(frameInHost.width * 0.56, 16), 24)
            indicatorHeight = 2.5
            bottomMargin = 3
        } else if hasSubtitle {
            indicatorWidth = 4.5
            indicatorHeight = 4.5
            bottomMargin = 2
        } else {
            indicatorWidth = 14
            indicatorHeight = 2
            bottomMargin = 3
        }
        let targetFrame = CGRect(
            x: frameInHost.midX - indicatorWidth / 2,
            y: frameInHost.maxY - bottomMargin - indicatorHeight,
            width: indicatorWidth,
            height: indicatorHeight
        )
        indicatorView.layer.cornerRadius = indicatorHeight * 0.5
        indicatorView.isHidden = false
        indicatorAnimationToken &+= 1
        let token = indicatorAnimationToken

        if animated && !UIAccessibility.isReduceMotionEnabled {
            isAnimatingIndicator = true
            UIView.animate(
                withDuration: 0.26,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0.2,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.indicatorView.frame = targetFrame
            } completion: { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.indicatorAnimationToken == token else { return }
                    self.isAnimatingIndicator = false
                }
            }
        } else {
            isAnimatingIndicator = false
            indicatorView.frame = targetFrame
        }
    }

    private func centerButtonIfNeeded(at index: Int, animated: Bool) {
        guard buttons.indices.contains(index), scrollView.bounds.width > 1 else { return }
        scrollView.layoutIfNeeded()
        contentHost.layoutIfNeeded()
        let maxOffset = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        guard maxOffset > 1 else { return }
        let frame = buttons[index].convert(buttons[index].bounds, to: scrollView)
        let targetX = min(maxOffset, max(0, frame.midX - scrollView.bounds.width * 0.5))
        scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
    }
}

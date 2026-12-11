import SwiftUI
import UIKit

enum CommentSort: String, CaseIterable {
    case top, latest

    var apiValue: Int { self == .top ? 1 : 0 }
    var label: String {
        self == .top ? String(localized: "Top") : String(localized: "Latest")
    }
}

/// SwiftUI surfaces use the UIKit control without changing the comment sort pill's design.
struct CommentSortBar: UIViewRepresentable {
    let selection: CommentSort
    let onSelect: (CommentSort) -> Void

    @Environment(\.appSurface) private var surface

    func makeUIView(context: Context) -> CommentSortControl { CommentSortControl() }

    func updateUIView(_ view: CommentSortControl, context: Context) {
        view.update(selection, cinematic: surface == .cinematic, onSelect: onSelect)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CommentSortControl, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }
}

final class CommentSortControl: UIView {
    private let segments = UIStackView()
    private let divider = UIView()
    private let menu = UIButton(type: .system)
    private let feedback = UISelectionFeedbackGenerator()
    private var selection: CommentSort = .top
    private var cinematic = false
    private var onSelect: ((CommentSort) -> Void)?
    private var buttons: [UIButton] = []
    private var usesMenu: Bool { traitCollection.preferredContentSizeCategory.isAccessibilityCategory }

    init() {
        super.init(frame: .zero)
        segments.axis = .horizontal
        segments.alignment = .center
        segments.spacing = 0
        addSubview(segments)
        addSubview(menu)

        menu.showsMenuAsPrimaryAction = true
        menu.accessibilityLabel = String(localized: "Comment Sort")

        divider.isUserInteractionEnabled = false
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),
            divider.heightAnchor.constraint(equalToConstant: 11),
        ])

        for (index, sort) in CommentSort.allCases.enumerated() {
            if index > 0 {
                segments.addArrangedSubview(divider)
            }
            let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.select(sort) })
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            buttons.append(button)
            segments.addArrangedSubview(button)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (self: CommentSortControl, _) in
            self.render()
        }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ selection: CommentSort, cinematic: Bool, onSelect: @escaping (CommentSort) -> Void) {
        let didChangeSelection = self.selection != selection
        self.onSelect = onSelect
        guard didChangeSelection || self.cinematic != cinematic else { return }
        self.selection = selection
        self.cinematic = cinematic
        if didChangeSelection && window != nil && !usesMenu && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(
                with: segments,
                duration: 0.16,
                options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.render()
            }
        } else {
            render()
        }
    }

    private func select(_ sort: CommentSort) {
        guard sort != selection else { return }
        feedback.selectionChanged()
        onSelect?(sort)
    }

    private func render() {
        divider.backgroundColor = cinematic
            ? UIColor.white.withAlphaComponent(0.24)
            : UIColor.separator.withAlphaComponent(0.55)

        let baseFont = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .semibold, traitCollection: traitCollection)
        let activeColor: UIColor = cinematic ? .white : .label
        let inactiveColor: UIColor = cinematic
            ? UIColor.white.withAlphaComponent(0.54)
            : .secondaryLabel

        for (index, (sort, button)) in zip(CommentSort.allCases, buttons).enumerated() {
            let isSelected = sort == selection
            let textFont = isSelected ? baseFont : UIFont.systemFont(ofSize: baseFont.pointSize, weight: .regular)
            var configuration = UIButton.Configuration.plain()
            configuration.attributedTitle = AttributedString(sort.label, attributes: AttributeContainer([.font: textFont]))
            configuration.baseForegroundColor = isSelected ? activeColor : inactiveColor
            configuration.titleLineBreakMode = .byTruncatingTail
            let leading: CGFloat = index == 0 ? 4 : 9
            let trailing: CGFloat = index == CommentSort.allCases.count - 1 ? 2 : 9
            configuration.contentInsets = .init(top: 6, leading: leading, bottom: 6, trailing: trailing)
            button.configuration = configuration
            button.updateConfiguration()
            if isSelected { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
        if usesMenu {
            menu.setTitle(selection.label, for: .normal)
            menu.titleLabel?.font = .preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
            menu.accessibilityValue = selection.label
            menu.menu = UIMenu(children: CommentSort.allCases.map { sort in
                UIAction(title: sort.label, state: sort == selection ? .on : .off) { [weak self] _ in self?.select(sort) }
            })
        }
        menu.isHidden = !usesMenu
        segments.isHidden = usesMenu
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        if usesMenu {
            return CGSize(width: menu.intrinsicContentSize.width, height: max(44, menu.intrinsicContentSize.height))
        }
        let fitted = segments.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: ceil(fitted.width), height: max(32, ceil(fitted.height)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        menu.frame = bounds
        segments.frame = bounds
    }
}

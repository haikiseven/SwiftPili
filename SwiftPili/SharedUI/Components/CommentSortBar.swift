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
    private let track = UIView()
    private let indicator = UIView()
    private let menu = UIButton(type: .system)
    private let feedback = UISelectionFeedbackGenerator()
    private var selection: CommentSort = .top
    private var cinematic = false
    private var onSelect: ((CommentSort) -> Void)?
    private var usesMenu: Bool { traitCollection.preferredContentSizeCategory.isAccessibilityCategory }

    init() {
        super.init(frame: .zero)
        segments.spacing = 2
        addSubview(track)
        addSubview(indicator)
        addSubview(segments)
        addSubview(menu)
        menu.showsMenuAsPrimaryAction = true
        menu.accessibilityLabel = String(localized: "Comment Sort")
        for sort in CommentSort.allCases {
            let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.select(sort) })
            segments.addArrangedSubview(button)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: CommentSortControl, _) in self.render() }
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
        render()
        if didChangeSelection && window != nil && !usesMenu && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutIfNeeded()
            }
        }
    }

    private func select(_ sort: CommentSort) {
        guard sort != selection else { return }
        feedback.selectionChanged()
        onSelect?(sort)
    }

    private func render() {
        track.backgroundColor = cinematic ? UIColor.white.withAlphaComponent(0.08) : .quaternarySystemFill
        indicator.backgroundColor = cinematic ? UIColor.white.withAlphaComponent(0.18) : .secondarySystemGroupedBackground
        for (sort, view) in zip(CommentSort.allCases, segments.arrangedSubviews) {
            guard let button = view as? UIButton else { continue }
            let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .semibold, traitCollection: traitCollection)
            let textFont = sort == selection ? font : UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
            var configuration = UIButton.Configuration.plain()
            configuration.attributedTitle = AttributedString(sort.label, attributes: AttributeContainer([.font: textFont]))
            configuration.baseForegroundColor = sort == selection ? .label : .secondaryLabel
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.contentInsets = .init(top: 3, leading: 12, bottom: 3, trailing: 12)
            button.configuration = configuration
            if sort == selection { button.accessibilityTraits.insert(.selected) }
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
        track.isHidden = usesMenu
        indicator.isHidden = usesMenu
        segments.isHidden = usesMenu
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        if usesMenu {
            return CGSize(width: menu.intrinsicContentSize.width, height: max(44, menu.intrinsicContentSize.height))
        }
        let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .semibold, traitCollection: traitCollection)
        let widths = CommentSort.allCases.map { ceil(($0.label as NSString).size(withAttributes: [.font: font]).width) + 24 }
        return CGSize(width: widths.reduce(0, +) + 7, height: max(31, ceil(font.lineHeight) + 11))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        menu.frame = bounds
        track.frame = bounds
        track.layer.cornerRadius = bounds.height / 2
        segments.frame = bounds.insetBy(dx: 2.5, dy: 2.5)
        segments.layoutIfNeeded()
        if let index = CommentSort.allCases.firstIndex(of: selection) {
            indicator.frame = segments.convert(segments.arrangedSubviews[index].frame, to: self)
            indicator.layer.cornerRadius = indicator.bounds.height / 2
        }
    }
}

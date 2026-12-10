import SwiftUI
import UIKit

struct CommentHeaderCircleButton: UIViewRepresentable {
    let systemName: String
    let accessibilityLabel: LocalizedStringResource
    let anchors: CommentZoomAnchors
    let role: CommentZoomRegion.Role
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIView(context: Context) -> NativeCommentHeaderButton { NativeCommentHeaderButton() }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NativeCommentHeaderButton, context: Context) -> CGSize? {
        // SwiftUI must reserve the button's hit area independently of its layout proposal.
        uiView.intrinsicContentSize
    }
    func updateUIView(_ button: NativeCommentHeaderButton, context: Context) {
        button.update(symbol: systemName, label: String(localized: accessibilityLabel), reduceTransparency: reduceTransparency, action: action)
        anchors.setRegion(button, for: role)
    }
}

final class NativeCommentHeaderButton: UIButton {
    private static let hitSize: CGFloat = 44
    private static let discSize: CGFloat = 40
    private let disc = UIVisualEffectView()
    let glyphView = UIImageView()
    private var handler: (() -> Void)?
    private var usesGlass: Bool?

    init() {
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.handler?() }, for: .touchUpInside)
        heightAnchor.constraint(equalToConstant: Self.hitSize).isActive = true
        widthAnchor.constraint(equalToConstant: Self.hitSize).isActive = true
        disc.isUserInteractionEnabled = false
        disc.layer.cornerRadius = Self.discSize / 2
        disc.layer.cornerCurve = .continuous
        disc.clipsToBounds = true
        addSubview(disc)
        glyphView.isUserInteractionEnabled = false
        glyphView.tintColor = .label
        glyphView.contentMode = .scaleAspectFit
        addSubview(glyphView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: Self.hitSize, height: Self.hitSize) }

    override var isHighlighted: Bool {
        didSet { glyphView.alpha = isHighlighted ? 0.55 : 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = Self.discSize / 2
        disc.frame = CGRect(x: bounds.midX - radius, y: bounds.midY - radius, width: Self.discSize, height: Self.discSize)
        glyphView.frame = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
    }

    func update(symbol: String, label: String, reduceTransparency: Bool, action: @escaping () -> Void) {
        handler = action
        accessibilityLabel = label
        let pointSize: CGFloat = symbol == "xmark" ? 13 : 16
        glyphView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))
        if #available(iOS 26.0, *), !reduceTransparency {
            guard usesGlass != true else { return }
            usesGlass = true
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            disc.effect = glass
            disc.cornerConfiguration = .capsule()
            disc.backgroundColor = .clear
        } else {
            guard usesGlass != false else { return }
            usesGlass = false
            disc.effect = nil
            disc.backgroundColor = UIColor(AppFill.inset)
        }
    }
}

struct CommentThreadHeader: UIViewRepresentable {
    let isWideLayout: Bool
    let anchors: CommentZoomAnchors
    let onBack: () -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIView(context: Context) -> NativeCommentThreadHeader { NativeCommentThreadHeader() }
    func updateUIView(_ view: NativeCommentThreadHeader, context: Context) {
        view.update(isWide: isWideLayout, anchors: anchors, reduceTransparency: reduceTransparency, onBack: onBack, onClose: onClose)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NativeCommentThreadHeader, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiView.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                              verticalFittingPriority: .fittingSizeLevel)
    }
}

final class NativeCommentThreadHeader: UIView {
    private let back = NativeCommentHeaderButton()
    private let close = NativeCommentHeaderButton()
    private let title = UILabel()
    private let handleArea = UIView()
    private let row = UIStackView()

    init() {
        super.init(frame: .zero)
        let handle = UIView()
        handle.backgroundColor = .tertiaryLabel
        handle.layer.cornerRadius = 2.5
        handle.translatesAutoresizingMaskIntoConstraints = false
        handleArea.addSubview(handle)
        let handleHeight = handleArea.heightAnchor.constraint(equalToConstant: 17)
        handleHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            handleHeight, handle.widthAnchor.constraint(equalToConstant: 36), handle.heightAnchor.constraint(equalToConstant: 5),
            handle.centerXAnchor.constraint(equalTo: handleArea.centerXAnchor), handle.topAnchor.constraint(equalTo: handleArea.topAnchor, constant: 8),
        ])
        title.text = String(localized: "Thread")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        title.numberOfLines = 0
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        [back, title, UIView(), close].forEach(row.addArrangedSubview)
        row.alignment = .center
        row.spacing = 8
        row.isLayoutMarginsRelativeArrangement = true
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let stack = UIStackView(arrangedSubviews: [handleArea, row, separator])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(isWide: Bool, anchors: CommentZoomAnchors, reduceTransparency: Bool,
                onBack: @escaping () -> Void, onClose: @escaping () -> Void) {
        handleArea.isHidden = isWide
        close.isHidden = isWide
        row.directionalLayoutMargins = .init(top: isWide ? 10 : 0, leading: isWide ? 18 : 16, bottom: isWide ? 8 : 6, trailing: isWide ? 18 : 16)
        back.update(symbol: "chevron.left", label: String(localized: "Back"), reduceTransparency: reduceTransparency, action: onBack)
        close.update(symbol: "xmark", label: String(localized: "Close comments"), reduceTransparency: reduceTransparency, action: onClose)
        anchors.header = self
        anchors.backControl = back
        anchors.closeControl = isWide ? nil : close
    }
}

@MainActor
struct NativeCommentChromeConfiguration: UIContentConfiguration {
    let makeView: () -> UIView
    func makeContentView() -> any UIView & UIContentView { NativeCommentChromeContent(configuration: self) }
    nonisolated func updated(for state: any UIConfigurationState) -> Self { self }
}

@MainActor
private final class NativeCommentChromeContent: UIView, UIContentView {
    var configuration: any UIContentConfiguration { didSet { mount() } }

    init(configuration: NativeCommentChromeConfiguration) {
        self.configuration = configuration
        super.init(frame: .zero)
        mount()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func mount() {
        subviews.forEach { $0.removeFromSuperview() }
        guard let config = configuration as? NativeCommentChromeConfiguration else { return }
        let view = config.makeView()
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

extension CommentThreadHeader {
    static func makeSubtitle(count: Int) -> UIView {
        let title = UILabel()
        title.text = String(localized: "Thread Replies")
        title.font = UIKitFeedFont.font(for: .commentAuthor, weight: .semibold, traitCollection: title.traitCollection)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        let total = UILabel()
        total.text = count.formatted()
        total.font = .preferredFont(forTextStyle: .caption1)
        total.adjustsFontForContentSizeCategory = true
        total.textColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [title, total, UIView()])
        row.spacing = 6
        row.alignment = .firstBaseline
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.alpha = 0.45
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let stack = UIStackView(arrangedSubviews: [divider, row])
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
        return stack
    }
}

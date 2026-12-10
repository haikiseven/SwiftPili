import Observation
import SwiftUI
import UIKit

@MainActor
struct CommentLoadFeedbackView: UIViewRepresentable {
    let feedback: CommentLoadFeedback
    let isLoading: Bool
    let isEmpty: Bool
    var hasMore = false
    var showsMoreButton = false
    let retry: () -> Void

    func makeUIView(context: Context) -> UIStackView { UIStackView() }
    func updateUIView(_ view: UIStackView, context: Context) { populate(view) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIStackView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                              verticalFittingPriority: .fittingSizeLevel)
    }

    func makeView() -> UIView {
        let view = UIStackView()
        populate(view)
        return view
    }

    private func populate(_ stack: UIStackView) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard isLoading || feedback.failure != nil || isEmpty || hasMore else { return }
        Self.configure(stack, top: 18)
        if isLoading {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            spinner.startAnimating()
            spinner.isAccessibilityElement = false
            row.addArrangedSubview(spinner)
            row.addArrangedSubview(Self.label(String(localized: "Loading comments…")))
            stack.addArrangedSubview(row)
        } else if let failure = feedback.failure {
            Self.addSymbol("exclamationmark.bubble", to: stack)
            stack.addArrangedSubview(Self.label(String(localized: "Couldn't Load"), style: .subheadline, weight: .semibold, color: .label))
            let detail = switch failure {
            case .initial: String(localized: "Couldn't load comments.")
            case .refresh: String(localized: "Couldn't refresh comments. Previous results are still shown.")
            case .pagination: String(localized: "Couldn't load more comments.")
            }
            stack.addArrangedSubview(Self.label(detail))
            stack.addArrangedSubview(makeButton(String(localized: "Retry"), prominent: true))
        } else if isEmpty, feedback.hasLoaded {
            stack.addArrangedSubview(Self.label(String(localized: "Be the first to comment.")))
        } else if isEmpty || showsMoreButton {
            stack.addArrangedSubview(makeButton(isEmpty ? String(localized: "Load comments") : String(localized: "More")))
        } else {
            let spacer = UIView()
            spacer.heightAnchor.constraint(equalToConstant: 44).isActive = true
            stack.addArrangedSubview(spacer)
        }
    }

    static func closed(_ message: LocalizedStringResource = "Comments are turned off",
                       symbol: String = "exclamationmark.bubble", top: CGFloat = 18) -> UIView {
        let stack = UIStackView()
        configure(stack, top: top)
        addSymbol(symbol, to: stack)
        stack.addArrangedSubview(label(String(localized: message), style: .subheadline, weight: .semibold, color: .label))
        return stack
    }

    private static func configure(_ stack: UIStackView, top: CGFloat) {
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = AppSpacing.s
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: top, leading: 16, bottom: 20, trailing: 16)
    }

    private static func label(
        _ title: String,
        style: UIFont.TextStyle = .footnote,
        weight: UIFont.Weight? = nil,
        color: UIColor = .secondaryLabel
    ) -> UILabel {
        let label = UILabel()
        label.text = title
        label.textColor = color
        label.textAlignment = .center
        if let weight {
            let base = UIFont.preferredFont(forTextStyle: style)
            label.font = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
        } else {
            label.font = .preferredFont(forTextStyle: style)
        }
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    private static func addSymbol(_ symbol: String, to stack: UIStackView) {
        let image = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .title2)))
        image.tintColor = .tertiaryLabel
        stack.addArrangedSubview(image)
    }

    private func makeButton(_ title: String, prominent: Bool = false) -> UIButton {
        var config: UIButton.Configuration = prominent ? .filled() : .gray()
        config.cornerStyle = .capsule
        if prominent {
            config.baseBackgroundColor = UIColor.biliAccent
            config.baseForegroundColor = .white
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        } else {
            config.baseBackgroundColor = .tertiarySystemFill
            config.baseForegroundColor = .secondaryLabel
            config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
        }
        let baseFont = UIFont.preferredFont(forTextStyle: prominent ? .subheadline : .footnote)
        let titleFont = UIFont.systemFont(ofSize: baseFont.pointSize, weight: prominent ? .semibold : .medium)
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: titleFont]))
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in retry() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 36 : 34).isActive = true
        return button
    }
}

enum CommentListFooterFingerprint: Hashable, Sendable {
    case closed
    case feedback(
        hasLoaded: Bool,
        failure: CommentLoadFeedback.Failure?,
        isLoading: Bool,
        isEmpty: Bool,
        hasMore: Bool,
        lineage: UUID?
    )
}

@MainActor
enum CommentListFooter {
    struct State {
        let commentsClosed: Bool
        let showsInitialSkeletons: Bool
        let feedback: CommentLoadFeedback
        let isLoading: Bool
        let isEmpty: Bool
        var hasMore = false
        let lineage: UUID?
        var closedTopPadding: CGFloat = 40
    }

    static func make(
        _ state: State,
        retry: @escaping () -> Void
    ) -> (makeView: (@MainActor () -> UIView)?, fingerprint: AnyHashableSendable?) {
        if state.commentsClosed {
            return ({ CommentLoadFeedbackView.closed(top: state.closedTopPadding + 18) }, AnyHashableSendable(CommentListFooterFingerprint.closed))
        }
        if state.showsInitialSkeletons { return (nil, nil) }
        if !state.isLoading, state.feedback.failure == nil, !state.isEmpty, !state.hasMore {
            return (nil, nil)
        }
        let feedbackView = CommentLoadFeedbackView(
            feedback: state.feedback,
            isLoading: state.isLoading,
            isEmpty: state.isEmpty,
            hasMore: state.hasMore,
            retry: retry
        )
        let fingerprint = CommentListFooterFingerprint.feedback(
            hasLoaded: state.feedback.hasLoaded,
            failure: state.feedback.failure,
            isLoading: state.isLoading,
            isEmpty: state.isEmpty,
            hasMore: state.hasMore,
            lineage: state.lineage
        )
        return ({ feedbackView.makeView() }, AnyHashableSendable(fingerprint))
    }
}

struct CommentSheetListHeader: View {
    let total: Int
    let sortSelection: CommentSort?
    let anchors: CommentZoomAnchors
    let onSelectSort: ((CommentSort) -> Void)?
    let onClose: () -> Void

    var body: some View {
        CommentSheetHeaderBar {
            CommentSectionHeading(total: total)
        } trailing: {
            HStack(alignment: .center, spacing: AppSpacing.s) {
                if let sortSelection, let onSelectSort {
                    CommentSortBar(selection: sortSelection, onSelect: onSelectSort)
                }
                CommentHeaderCircleButton(
                    systemName: "xmark",
                    accessibilityLabel: "Close comments",
                    anchors: anchors,
                    role: .closeControl,
                    action: onClose
                )
            }
        }
    }
}

struct CommentListRowFingerprint: Hashable, Sendable {
    let upMid: Int?
    let oid: Int
    let type: Int
    let sort: CommentSort
    let lineage: UUID?
}

struct CommentSheetHeaderBar<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: AppSpacing.s) {
                leading()
                Spacer(minLength: 0)
                trailing()
            }
            .padding(.horizontal, AppSpacing.l)
            .padding(.top, AppSpacing.m)
            .padding(.bottom, AppSpacing.s)
            Divider()
                .opacity(0.35)
        }
        .frame(minHeight: 54)
    }
}

struct CommentSectionHeading: UIViewRepresentable {
    let total: Int

    func makeUIView(context: Context) -> UIStackView { Self.makeView(total: total) }
    func updateUIView(_ row: UIStackView, context: Context) {
        (row.arrangedSubviews.last as? UILabel)?.text = FormatUtils.viewCount(total)
        row.arrangedSubviews.last?.isHidden = total <= 0
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIStackView, context: Context) -> CGSize? {
        uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    static func makeView(total: Int) -> UIStackView {
        let title = UILabel()
        title.text = String(localized: "Comments")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        let count = UILabel()
        count.text = FormatUtils.viewCount(total)
        count.font = .preferredFont(forTextStyle: .caption1)
        count.adjustsFontForContentSizeCategory = true
        count.textColor = .secondaryLabel
        count.isHidden = total <= 0
        let row = UIStackView(arrangedSubviews: [title, count])
        row.alignment = .firstBaseline
        row.spacing = 6
        return row
    }
}

@MainActor
@Observable
final class InlineCommentReplyState {
    @ObservationIgnored let presentation = CommentZoomPresentation()
    var target: CommentThreadTarget?

    func open(_ next: CommentThreadTarget, presentInline: Bool) {
        presentation.cancelPendingAction()
        presentation.anchors.sourceProvider = { nil }
        target = next
        if presentInline {
            presentation.isPresented = true
        }
    }

    func close() {
        presentation.cancelPendingAction()
        let threadID = target?.id
        presentation.dismissThenPerform { [weak self] in
            self?.finishDismissal(threadID)
        }
    }

    func finishDismissal(_ threadID: CommentThreadTarget.Identity?) {
        guard !presentation.isPresented, target?.id == threadID else { return }
        target = nil
        presentation.anchors.sourceProvider = nil
    }

    func reset() {
        presentation.cancelPendingAction()
        presentation.isPresented = false
        target = nil
        presentation.anchors.sourceProvider = nil
    }

    func adaptPresentation(isInline: Bool) {
        presentation.cancelPendingAction()
        presentation.isPresented = isInline && target != nil
    }
}

struct CommentSheetReplyView: View {
    let target: CommentThreadTarget
    let upMid: Int?
    let anchors: CommentZoomAnchors
    let onBack: () -> Void
    let onClose: () -> Void
    let onAvatarTap: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            CommentThreadHeader(isWideLayout: false, anchors: anchors, onBack: onBack, onClose: onClose)
            CommentThreadView(
                oid: target.oid,
                rootComment: target.root,
                highlightRpid: target.highlightRpid,
                type: target.type,
                upMid: upMid,
                isStandalonePage: false,
                onAvatarTap: onAvatarTap
            )
            .id(target.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

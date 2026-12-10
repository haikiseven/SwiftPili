import SwiftUI
import UIKit

/// Pure UIKit high-frequency live chat list (`UITableView`) for both standard
/// and immersive live room layouts. Eliminates SwiftUI `LazyVStack` /
/// `ScrollViewReader` churn under rapid danmaku/chat bursts and preserves
/// scroll position when the user scrolls up to read history.
struct UIKitLiveChatTableView: UIViewControllerRepresentable {
    enum Mode: Equatable {
        case standard(isWide: Bool)
        case immersive
    }

    let messages: [ChatMessage]
    let mode: Mode
    let onSelectUser: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeUIViewController(context: Context) -> LiveChatTableViewController {
        LiveChatTableViewController(mode: mode)
    }

    func updateUIViewController(_ controller: LiveChatTableViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(messages: messages, mode: mode, onSelectUser: onSelectUser)
    }
}

// MARK: - LiveChatTableViewController

private final class LiveChatScrollFriendlyTableView: UITableView {
    override init(frame: CGRect, style: UITableView.Style) {
        super.init(frame: frame, style: style)
        canCancelContentTouches = true
        delaysContentTouches = true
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
final class LiveChatTableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let tableContainer = UIView()
    private let tableView = LiveChatScrollFriendlyTableView(frame: .zero, style: .plain)
    private let emptyStateView = LiveChatEmptyStateView()
    private var topFadeMaskLayer: CAGradientLayer?

    private var mode: UIKitLiveChatTableView.Mode
    private var messages: [ChatMessage] = []
    private var onSelectUser: ((Int) -> Void)?

    private var isPinnedToBottom = true
    private var hasPerformedInitialScroll = false
    private var lastTableBoundsHeight: CGFloat = 0
    private var lastSignature: (count: Int, firstID: UUID?, lastID: UUID?) = (0, nil, nil)

    init(mode: UIKitLiveChatTableView.Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        tableContainer.backgroundColor = .clear
        tableContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableContainer)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 30
        tableView.sectionHeaderTopPadding = 0
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false

        tableView.register(LiveChatMessageCell.self, forCellReuseIdentifier: LiveChatMessageCell.reuseIdentifier)
        tableView.register(LiveChatSuperChatCell.self, forCellReuseIdentifier: LiveChatSuperChatCell.reuseIdentifier)

        tableContainer.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableContainer.topAnchor.constraint(equalTo: view.topAnchor),
            tableContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            tableView.topAnchor.constraint(equalTo: tableContainer.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: tableContainer.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: tableContainer.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: tableContainer.bottomAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.emptyStateView.refreshFonts()
            UIView.performWithoutAnimation {
                self.tableView.reloadData()
                if self.isPinnedToBottom {
                    self.scrollToBottomIfNeeded()
                }
            }
        }

        applyModeStyling()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTopFadeMaskLayout()

        let currentHeight = tableView.bounds.height
        let boundsHeightChanged = abs(currentHeight - lastTableBoundsHeight) > 0.5
        if boundsHeightChanged {
            lastTableBoundsHeight = currentHeight
        }

        if !messages.isEmpty, currentHeight > 0 {
            if !hasPerformedInitialScroll {
                hasPerformedInitialScroll = true
                scrollToBottomIfNeeded()
            } else if boundsHeightChanged, isPinnedToBottom {
                scrollToBottomIfNeeded()
            }
        }
    }

    func update(
        messages: [ChatMessage],
        mode: UIKitLiveChatTableView.Mode,
        onSelectUser: @escaping (Int) -> Void
    ) {
        self.onSelectUser = onSelectUser

        let modeChanged = self.mode != mode
        self.mode = mode
        if modeChanged {
            applyModeStyling()
        }

        let newSignature = (count: messages.count, firstID: messages.first?.id, lastID: messages.last?.id)
        let dataChanged = newSignature.count != lastSignature.count
            || newSignature.firstID != lastSignature.firstID
            || newSignature.lastID != lastSignature.lastID

        guard dataChanged || modeChanged else { return }

        // Capture visible anchor if the user scrolled up to read history.
        let preservedAnchor: (id: UUID, offsetY: CGFloat)? = {
            guard !isPinnedToBottom, !self.messages.isEmpty,
                  let topIndex = tableView.indexPathsForVisibleRows?.first,
                  topIndex.row < self.messages.count
            else { return nil }
            let rowRect = tableView.rectForRow(at: topIndex)
            return (self.messages[topIndex.row].id, rowRect.minY - tableView.contentOffset.y)
        }()

        let oldMessages = self.messages
        self.lastSignature = newSignature

        if !modeChanged,
           let diff = Self.incrementalDiff(from: oldMessages, to: messages),
           tableView.window != nil,
           tableView.numberOfRows(inSection: 0) == oldMessages.count
        {
            UIView.performWithoutAnimation {
                tableView.performBatchUpdates {
                    self.messages = messages
                    if !diff.deletions.isEmpty {
                        tableView.deleteRows(at: diff.deletions, with: .none)
                    }
                    if !diff.insertions.isEmpty {
                        tableView.insertRows(at: diff.insertions, with: .none)
                    }
                }
                updateEmptyState()
                if isPinnedToBottom {
                    if tableView.bounds.height > 0 {
                        hasPerformedInitialScroll = true
                        scrollToBottomIfNeeded()
                    }
                } else if !diff.deletions.isEmpty,
                          let anchor = preservedAnchor,
                          let newRow = self.messages.firstIndex(where: { $0.id == anchor.id })
                {
                    restoreAnchor(row: newRow, offsetY: anchor.offsetY)
                }
            }
            return
        }

        self.messages = messages
        updateEmptyState()

        UIView.performWithoutAnimation {
            tableView.reloadData()
            if isPinnedToBottom {
                if tableView.bounds.height > 0 {
                    hasPerformedInitialScroll = true
                    scrollToBottomIfNeeded()
                }
            } else if let anchor = preservedAnchor,
                      let newRow = self.messages.firstIndex(where: { $0.id == anchor.id })
            {
                restoreAnchor(row: newRow, offsetY: anchor.offsetY)
            }
        }
    }

    private struct IncrementalDiff {
        let deletions: [IndexPath]
        let insertions: [IndexPath]
    }

    /// Detects append-only and ring-buffer (prefix eviction + suffix append) updates
    /// so incoming danmaku never reloads visible cells or cancels in-flight taps.
    private static func incrementalDiff(
        from oldMessages: [ChatMessage],
        to newMessages: [ChatMessage]
    ) -> IncrementalDiff? {
        guard !oldMessages.isEmpty, !newMessages.isEmpty else { return nil }
        let firstNewID = newMessages[0].id
        guard let dropCount = oldMessages.firstIndex(where: { $0.id == firstNewID }) else {
            return nil
        }
        let keptCount = oldMessages.count - dropCount
        guard keptCount > 0, keptCount <= newMessages.count else { return nil }
        for i in 0..<keptCount {
            if oldMessages[dropCount + i].id != newMessages[i].id {
                return nil
            }
        }
        let deletions = (0..<dropCount).map { IndexPath(row: $0, section: 0) }
        let insertions = (keptCount..<newMessages.count).map { IndexPath(row: $0, section: 0) }
        guard !deletions.isEmpty || !insertions.isEmpty else { return nil }
        return IncrementalDiff(deletions: deletions, insertions: insertions)
    }

    private func restoreAnchor(row: Int, offsetY: CGFloat) {
        tableView.layoutIfNeeded()
        let newRect = tableView.rectForRow(at: IndexPath(row: row, section: 0))
        let targetY = max(-tableView.adjustedContentInset.top, newRect.minY - offsetY)
        tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
    }

    private func updateTopFadeMaskLayout() {
        guard let maskLayer = topFadeMaskLayer else { return }
        let bounds = tableContainer.bounds
        let fadeFraction = bounds.height > 1 ? min(0.35, 24.0 / bounds.height) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        maskLayer.locations = [0, NSNumber(value: Double(fadeFraction)), 1]
        CATransaction.commit()
    }

    private func applyModeStyling() {
        switch mode {
        case .standard(let isWide):
            let vInset: CGFloat = isWide ? 8 : 4
            tableView.contentInset = UIEdgeInsets(top: vInset, left: 0, bottom: vInset, right: 0)
            tableView.showsVerticalScrollIndicator = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tableContainer.layer.mask = nil
            CATransaction.commit()
            topFadeMaskLayer = nil
        case .immersive:
            tableView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 4, right: 0)
            tableView.showsVerticalScrollIndicator = false
            let mask = topFadeMaskLayer ?? CAGradientLayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            mask.startPoint = CGPoint(x: 0.5, y: 0)
            mask.endPoint = CGPoint(x: 0.5, y: 1)
            tableContainer.layer.mask = mask
            CATransaction.commit()
            topFadeMaskLayer = mask
            updateTopFadeMaskLayout()
        }
        updateEmptyState()
    }

    private func updateEmptyState() {
        switch mode {
        case .standard:
            tableView.backgroundView = messages.isEmpty ? emptyStateView : nil
        case .immersive:
            tableView.backgroundView = nil
        }
    }

    private func scrollToBottomIfNeeded() {
        guard !messages.isEmpty, tableView.bounds.height > 0 else { return }
        let lastIndex = IndexPath(row: messages.count - 1, section: 0)

        tableView.layoutIfNeeded()
        let initialMaxY = max(
            -tableView.adjustedContentInset.top,
            tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
        )
        if abs(tableView.contentOffset.y - initialMaxY) > 0.5 {
            tableView.setContentOffset(CGPoint(x: 0, y: initialMaxY), animated: false)
        }

        // Re-layout after jumping so self-sized tall messages & SuperChat cards at the
        // bottom compute their true heights and are never clipped below the viewport.
        tableView.layoutIfNeeded()
        let settledMaxY = max(
            -tableView.adjustedContentInset.top,
            tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
        )
        if abs(tableView.contentOffset.y - settledMaxY) > 0.5 {
            tableView.setContentOffset(CGPoint(x: 0, y: settledMaxY), animated: false)
        } else if tableView.indexPathsForVisibleRows?.contains(lastIndex) != true {
            tableView.scrollToRow(at: lastIndex, at: .bottom, animated: false)
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        let maxOffsetY = max(
            -scrollView.adjustedContentInset.top,
            scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
        )
        let distanceFromBottom = maxOffsetY - scrollView.contentOffset.y
        if isPinnedToBottom {
            if distanceFromBottom > 52 {
                isPinnedToBottom = false
            }
        } else if distanceFromBottom <= 28 {
            isPinnedToBottom = true
        }
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        isPinnedToBottom = false
    }

    // MARK: - UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        messages.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let message = messages[indexPath.row]
        if let price = message.superChatPrice, price > 0 {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: LiveChatSuperChatCell.reuseIdentifier,
                for: indexPath
            ) as? LiveChatSuperChatCell else {
                return UITableViewCell()
            }
            cell.configure(
                message: message,
                price: price,
                mode: mode,
                onSelectUser: { [weak self] uid in self?.onSelectUser?(uid) }
            )
            return cell
        }

        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: LiveChatMessageCell.reuseIdentifier,
            for: indexPath
        ) as? LiveChatMessageCell else {
            return UITableViewCell()
        }
        cell.configure(
            message: message,
            mode: mode,
            onSelectUser: { [weak self] uid in self?.onSelectUser?(uid) }
        )
        return cell
    }
}

// MARK: - Shared Helpers

@MainActor
private enum LiveChatTypography {
    static func immersiveTextShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 2.0
        shadow.shadowOffset = CGSize(width: 0, height: 1)
        return shadow
    }

    static func scaledSystemFont(textStyle: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: textStyle)
        return UIFont.systemFont(ofSize: base.pointSize, weight: weight)
    }

    static func footnoteItalicFont() -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .footnote)
        if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: descriptor, size: base.pointSize)
        }
        return base
    }

    static func superChatBadgeFont() -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .caption2)
        return UIFont.monospacedDigitSystemFont(ofSize: base.pointSize, weight: .bold)
    }

    static func medalNameFont() -> UIFont {
        UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .medium))
    }

    static func medalLevelFont() -> UIFont {
        UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .bold))
    }

    static func attributedString(
        _ text: String,
        font: UIFont,
        color: UIColor,
        shadow: NSShadow?
    ) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        if let shadow {
            attrs[.shadow] = shadow
        }
        return NSAttributedString(string: text, attributes: attrs)
    }
}

/// Zero-inset `UILabel`-backed tap control that aligns identically on `.firstBaseline`
/// with adjacent `UILabel`s without `UIButton(type: .system)`'s vertical padding bloat.
@MainActor
private final class LiveChatSenderButton: UIControl {
    private let titleLabel = UILabel()

    override var forFirstBaselineLayout: UIView { titleLabel }
    override var forLastBaselineLayout: UIView { titleLabel }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.isUserInteractionEnabled = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            alpha = (isEnabled && isHighlighted) ? 0.55 : 1.0
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        return bounds.insetBy(dx: -4, dy: -6).contains(point)
    }

    func configure(text: String, font: UIFont, color: UIColor, shadow: NSShadow?, isEnabled: Bool) {
        self.isEnabled = isEnabled
        self.alpha = 1.0
        accessibilityTraits = isEnabled ? .button : .staticText
        if let shadow {
            titleLabel.attributedText = LiveChatTypography.attributedString(
                text,
                font: font,
                color: color,
                shadow: shadow
            )
        } else {
            titleLabel.attributedText = nil
            titleLabel.font = font
            titleLabel.textColor = color
            titleLabel.text = text
        }
    }
}

/// Self-rounding capsule container so badges are never square on frame 1.
@MainActor
private final class CapsuleBadgeContainer: UIView {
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

// MARK: - Empty State View

@MainActor
private final class LiveChatEmptyStateView: UIView {
    private let icon = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        icon.tintColor = .tertiaryLabel
        icon.contentMode = .scaleAspectFit

        label.text = String(localized: "Chat messages will appear here")
        label.textColor = .tertiaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true

        refreshFonts()

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = AppSpacing.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: AppSpacing.xl),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -AppSpacing.xl),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshFonts() {
        icon.image = UIImage(
            systemName: "bubble.left.and.bubble.right",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .title2)
        )
        label.font = .preferredFont(forTextStyle: .footnote)
    }
}

// MARK: - Medal Pill View

@MainActor
private final class LiveChatMedalPillView: UIView {
    private let nameLabel = UILabel()
    private let levelLabel = UILabel()
    private let stack = UIStackView()

    override var forFirstBaselineLayout: UIView { nameLabel }
    override var forLastBaselineLayout: UIView { nameLabel }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = AppRadius.badge
        layer.cornerCurve = .continuous
        clipsToBounds = true

        nameLabel.font = LiveChatTypography.medalNameFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .white
        nameLabel.numberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)

        levelLabel.font = LiveChatTypography.medalLevelFont()
        levelLabel.adjustsFontForContentSizeCategory = true
        levelLabel.textColor = .white
        levelLabel.numberOfLines = 1
        levelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        levelLabel.setContentHuggingPriority(.required, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 2
        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(levelLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
        ])
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(name: String, level: Int, color: Int?) {
        nameLabel.font = LiveChatTypography.medalNameFont()
        levelLabel.font = LiveChatTypography.medalLevelFont()
        nameLabel.text = name
        levelLabel.text = "\(level)"
        if let color {
            backgroundColor = UIColor(
                red: CGFloat((color >> 16) & 0xFF) / 255.0,
                green: CGFloat((color >> 8) & 0xFF) / 255.0,
                blue: CGFloat(color & 0xFF) / 255.0,
                alpha: 1
            )
        } else {
            backgroundColor = .secondaryLabel
        }
    }
}

// MARK: - Normal & System Message Cell

@MainActor
private final class LiveChatMessageCell: UITableViewCell {
    static let reuseIdentifier = "LiveChatMessageCell"

    private let systemIcon = UIImageView()
    private let medalView = LiveChatMedalPillView()
    private let senderButton = LiveChatSenderButton()
    private let messageLabel = UILabel()
    private let rowStack = UIStackView()

    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    private var senderMaxWidthConstraint: NSLayoutConstraint!

    private var currentUID: Int = 0
    private var onSelectUser: ((Int) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        systemIcon.image = UIImage(
            systemName: "info.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
        )
        systemIcon.contentMode = .scaleAspectFit
        systemIcon.setContentHuggingPriority(.required, for: .horizontal)
        systemIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        senderButton.setContentHuggingPriority(.required, for: .horizontal)
        senderButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        senderButton.addTarget(self, action: #selector(handleSenderTap), for: .touchUpInside)

        messageLabel.font = .preferredFont(forTextStyle: .callout)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        messageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        rowStack.axis = .horizontal
        rowStack.alignment = .firstBaseline
        rowStack.spacing = 7
        rowStack.addArrangedSubview(systemIcon)
        rowStack.addArrangedSubview(medalView)
        rowStack.addArrangedSubview(senderButton)
        rowStack.addArrangedSubview(messageLabel)
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rowStack)

        leadingConstraint = rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14)
        trailingConstraint = rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
        topConstraint = rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
        bottomConstraint = rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
        senderMaxWidthConstraint = senderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 130)

        NSLayoutConstraint.activate([
            leadingConstraint,
            trailingConstraint,
            topConstraint,
            bottomConstraint,
            senderMaxWidthConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onSelectUser = nil
        currentUID = 0
        senderButton.alpha = 1.0
    }

    func configure(
        message: ChatMessage,
        mode: UIKitLiveChatTableView.Mode,
        onSelectUser: @escaping (Int) -> Void
    ) {
        self.currentUID = message.uid
        self.onSelectUser = onSelectUser

        let isImmersive: Bool
        switch mode {
        case .standard(let isWide):
            isImmersive = false
            let hInset: CGFloat = isWide ? 18 : 14
            let vPad: CGFloat = isWide ? 5 : 4
            leadingConstraint.constant = hInset
            trailingConstraint.constant = -hInset
            topConstraint.constant = vPad
            bottomConstraint.constant = -vPad
        case .immersive:
            isImmersive = true
            leadingConstraint.constant = 12
            trailingConstraint.constant = -12
            topConstraint.constant = 3
            bottomConstraint.constant = -3
        }

        let textShadow = isImmersive ? LiveChatTypography.immersiveTextShadow() : nil
        senderMaxWidthConstraint.constant = UIFontMetrics(forTextStyle: .callout).scaledValue(for: 130)

        if message.isSystem {
            systemIcon.isHidden = false
            medalView.isHidden = true
            senderButton.isHidden = true
            systemIcon.image = UIImage(
                systemName: "info.circle.fill",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
            )
            systemIcon.tintColor = isImmersive ? UIColor.white.withAlphaComponent(0.85) : .secondaryLabel

            let font = LiveChatTypography.footnoteItalicFont()
            let color: UIColor = isImmersive ? UIColor.white.withAlphaComponent(0.88) : .secondaryLabel
            messageLabel.numberOfLines = 0
            if let textShadow {
                messageLabel.attributedText = LiveChatTypography.attributedString(
                    message.text,
                    font: font,
                    color: color,
                    shadow: textShadow
                )
            } else {
                messageLabel.attributedText = nil
                messageLabel.font = font
                messageLabel.textColor = color
                messageLabel.text = message.text
            }
        } else {
            systemIcon.isHidden = true
            if let name = message.medalName, let level = message.medalLevel {
                medalView.isHidden = false
                medalView.configure(name: name, level: level, color: message.medalColor)
            } else {
                medalView.isHidden = true
            }

            senderButton.isHidden = false
            let senderColor = isImmersive ? Self.immersiveAccentColor() : .biliAccent
            senderButton.configure(
                text: message.uname,
                font: LiveChatTypography.scaledSystemFont(textStyle: .callout, weight: .semibold),
                color: senderColor,
                shadow: textShadow,
                isEnabled: message.uid > 0
            )
            senderButton.accessibilityLabel = message.uid > 0
                ? String(localized: "Open \(message.uname)'s profile")
                : message.uname

            let msgFont = UIFont.preferredFont(forTextStyle: .callout)
            let msgColor: UIColor = isImmersive ? .white : .label
            messageLabel.numberOfLines = isImmersive ? 2 : 0
            if let textShadow {
                messageLabel.attributedText = LiveChatTypography.attributedString(
                    message.text,
                    font: msgFont,
                    color: msgColor,
                    shadow: textShadow
                )
            } else {
                messageLabel.attributedText = nil
                messageLabel.font = msgFont
                messageLabel.textColor = msgColor
                messageLabel.text = message.text
            }
        }
    }

    @objc private func handleSenderTap() {
        guard currentUID > 0 else { return }
        onSelectUser?(currentUID)
    }

    private static func immersiveAccentColor() -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor.biliAccent.getRed(&r, green: &g, blue: &b, alpha: &a)
        // Mix 25% toward white to match SwiftUI `Color.biliAccent.mix(with: .white, by: 0.25)`
        return UIColor(
            red: r + (1 - r) * 0.25,
            green: g + (1 - g) * 0.25,
            blue: b + (1 - b) * 0.25,
            alpha: a
        )
    }
}

// MARK: - SuperChat Message Cell

@MainActor
private final class LiveChatSuperChatCell: UITableViewCell {
    static let reuseIdentifier = "LiveChatSuperChatCell"

    private let cardView = UIView()

    // Standard hierarchy (built once)
    private let standardContainer = UIStackView()
    private let standardHeader = UIStackView()
    private let standardBadgeContainer = CapsuleBadgeContainer()
    private let standardBadgeLabel = UILabel()
    private let standardSenderButton = LiveChatSenderButton()
    private let standardBodyLabel = UILabel()

    // Immersive hierarchy (built once)
    private let immersiveContainer = UIView()
    private let immersiveBadgeContainer = CapsuleBadgeContainer()
    private let immersiveBadgeLabel = UILabel()
    private let immersiveSenderButton = LiveChatSenderButton()
    private let immersiveBodyLabel = UILabel()

    private var leadingConstraint: NSLayoutConstraint!
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    private var standardTrailingConstraint: NSLayoutConstraint!
    private var immersiveTrailingConstraint: NSLayoutConstraint!
    private var immersiveSenderMaxWidthConstraint: NSLayoutConstraint!

    private var standardConstraints: [NSLayoutConstraint] = []
    private var immersiveConstraints: [NSLayoutConstraint] = []
    private var activeIsImmersive: Bool?

    private var currentUID: Int = 0
    private var onSelectUser: ((Int) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        cardView.layer.cornerCurve = .continuous
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        // MARK: Standard hierarchy
        Self.configureBadge(container: standardBadgeContainer, label: standardBadgeLabel)

        standardSenderButton.setContentHuggingPriority(.required, for: .horizontal)
        standardSenderButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        standardSenderButton.addTarget(self, action: #selector(handleSenderTap), for: .touchUpInside)

        standardBodyLabel.font = .preferredFont(forTextStyle: .callout)
        standardBodyLabel.adjustsFontForContentSizeCategory = true
        standardBodyLabel.numberOfLines = 0
        standardBodyLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        standardHeader.axis = .horizontal
        standardHeader.alignment = .center
        standardHeader.spacing = 6
        standardHeader.addArrangedSubview(standardBadgeContainer)
        standardHeader.addArrangedSubview(standardSenderButton)
        standardHeader.addArrangedSubview(headerSpacer)

        standardContainer.axis = .vertical
        standardContainer.alignment = .fill
        standardContainer.spacing = 5
        standardContainer.translatesAutoresizingMaskIntoConstraints = false
        standardContainer.addArrangedSubview(standardHeader)
        standardContainer.addArrangedSubview(standardBodyLabel)
        cardView.addSubview(standardContainer)

        // MARK: Immersive hierarchy
        Self.configureBadge(container: immersiveBadgeContainer, label: immersiveBadgeLabel)
        immersiveBadgeContainer.translatesAutoresizingMaskIntoConstraints = false

        immersiveSenderButton.translatesAutoresizingMaskIntoConstraints = false
        immersiveSenderButton.setContentHuggingPriority(.required, for: .horizontal)
        immersiveSenderButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        immersiveSenderButton.addTarget(self, action: #selector(handleSenderTap), for: .touchUpInside)

        immersiveBodyLabel.font = .preferredFont(forTextStyle: .callout)
        immersiveBodyLabel.adjustsFontForContentSizeCategory = true
        immersiveBodyLabel.numberOfLines = 2
        immersiveBodyLabel.translatesAutoresizingMaskIntoConstraints = false
        immersiveBodyLabel.setContentHuggingPriority(.required, for: .horizontal)
        immersiveBodyLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        immersiveBodyLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        immersiveContainer.backgroundColor = .clear
        immersiveContainer.translatesAutoresizingMaskIntoConstraints = false
        immersiveContainer.addSubview(immersiveBadgeContainer)
        immersiveContainer.addSubview(immersiveSenderButton)
        immersiveContainer.addSubview(immersiveBodyLabel)
        cardView.addSubview(immersiveContainer)

        immersiveSenderMaxWidthConstraint = immersiveSenderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 120)
        let bodyTopPin = immersiveBodyLabel.topAnchor.constraint(equalTo: immersiveContainer.topAnchor)
        bodyTopPin.priority = UILayoutPriority(999)
        let bodyBottomPin = immersiveBodyLabel.bottomAnchor.constraint(equalTo: immersiveContainer.bottomAnchor)
        bodyBottomPin.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            immersiveBadgeContainer.leadingAnchor.constraint(equalTo: immersiveContainer.leadingAnchor),
            immersiveBadgeContainer.centerYAnchor.constraint(equalTo: immersiveSenderButton.centerYAnchor),
            immersiveBadgeContainer.topAnchor.constraint(greaterThanOrEqualTo: immersiveContainer.topAnchor),
            immersiveBadgeContainer.bottomAnchor.constraint(lessThanOrEqualTo: immersiveContainer.bottomAnchor),

            immersiveSenderButton.leadingAnchor.constraint(equalTo: immersiveBadgeContainer.trailingAnchor, constant: 6),
            immersiveSenderButton.firstBaselineAnchor.constraint(equalTo: immersiveBodyLabel.firstBaselineAnchor),
            immersiveSenderButton.topAnchor.constraint(greaterThanOrEqualTo: immersiveContainer.topAnchor),
            immersiveSenderButton.bottomAnchor.constraint(lessThanOrEqualTo: immersiveContainer.bottomAnchor),
            immersiveSenderMaxWidthConstraint,

            immersiveBodyLabel.leadingAnchor.constraint(equalTo: immersiveSenderButton.trailingAnchor, constant: 6),
            immersiveBodyLabel.trailingAnchor.constraint(equalTo: immersiveContainer.trailingAnchor),
            immersiveBodyLabel.topAnchor.constraint(greaterThanOrEqualTo: immersiveContainer.topAnchor),
            immersiveBodyLabel.bottomAnchor.constraint(lessThanOrEqualTo: immersiveContainer.bottomAnchor),
            bodyTopPin,
            bodyBottomPin,
        ])

        leadingConstraint = cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14)
        topConstraint = cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
        bottomConstraint = cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
        standardTrailingConstraint = cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
        immersiveTrailingConstraint = cardView.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -12)

        standardConstraints = [
            standardTrailingConstraint,
            standardContainer.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 8),
            standardContainer.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8),
            standardContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
            standardContainer.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
        ]

        immersiveConstraints = [
            immersiveTrailingConstraint,
            immersiveContainer.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 5),
            immersiveContainer.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -5),
            immersiveContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 8),
            immersiveContainer.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
        ]

        NSLayoutConstraint.activate([
            leadingConstraint,
            topConstraint,
            bottomConstraint,
        ])
        immersiveContainer.isHidden = true
        activeIsImmersive = false
        NSLayoutConstraint.activate(standardConstraints)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onSelectUser = nil
        currentUID = 0
        standardSenderButton.alpha = 1.0
        immersiveSenderButton.alpha = 1.0
    }

    private static func configureBadge(container: CapsuleBadgeContainer, label: UILabel) {
        container.setContentHuggingPriority(.required, for: .horizontal)
        container.setContentCompressionResistancePriority(.required, for: .horizontal)

        label.font = LiveChatTypography.superChatBadgeFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
        ])
    }

    func configure(
        message: ChatMessage,
        price: Int,
        mode: UIKitLiveChatTableView.Mode,
        onSelectUser: @escaping (Int) -> Void
    ) {
        self.currentUID = message.uid
        self.onSelectUser = onSelectUser

        let accent = UIColor(LiveSuperChatColorPolicy.accentColor(hex: message.superChatAccentHex, price: price))
        let badgeText = "SC ¥\(price)"
        let badgeFont = LiveChatTypography.superChatBadgeFont()
        let senderAccessibilityLabel = message.uid > 0
            ? String(localized: "Open \(message.uname)'s profile")
            : message.uname

        switch mode {
        case .standard(let isWide):
            if activeIsImmersive != false {
                activeIsImmersive = false
                NSLayoutConstraint.deactivate(immersiveConstraints)
                immersiveContainer.isHidden = true
                standardContainer.isHidden = false
                NSLayoutConstraint.activate(standardConstraints)
            }

            let hInset: CGFloat = isWide ? 18 : 14
            let vPad: CGFloat = isWide ? 5 : 4
            leadingConstraint.constant = hInset
            standardTrailingConstraint.constant = -hInset
            topConstraint.constant = vPad
            bottomConstraint.constant = -vPad

            cardView.backgroundColor = accent.withAlphaComponent(0.12)
            cardView.layer.cornerRadius = 10
            cardView.layer.borderWidth = 0.75
            cardView.layer.borderColor = accent.withAlphaComponent(0.32).cgColor

            standardBadgeContainer.backgroundColor = accent
            standardBadgeLabel.font = badgeFont
            standardBadgeLabel.text = badgeText

            standardSenderButton.configure(
                text: message.uname,
                font: LiveChatTypography.scaledSystemFont(textStyle: .caption1, weight: .semibold),
                color: accent,
                shadow: nil,
                isEnabled: message.uid > 0
            )
            standardSenderButton.accessibilityLabel = senderAccessibilityLabel

            standardBodyLabel.attributedText = nil
            standardBodyLabel.font = .preferredFont(forTextStyle: .callout)
            standardBodyLabel.textColor = .label
            standardBodyLabel.text = message.text

        case .immersive:
            if activeIsImmersive != true {
                activeIsImmersive = true
                NSLayoutConstraint.deactivate(standardConstraints)
                standardContainer.isHidden = true
                immersiveContainer.isHidden = false
                NSLayoutConstraint.activate(immersiveConstraints)
            }

            leadingConstraint.constant = 12
            immersiveTrailingConstraint.constant = -12
            topConstraint.constant = 3
            bottomConstraint.constant = -3
            immersiveSenderMaxWidthConstraint.constant = UIFontMetrics(forTextStyle: .callout).scaledValue(for: 120)

            cardView.backgroundColor = accent.withAlphaComponent(0.42)
            cardView.layer.cornerRadius = 8
            cardView.layer.borderWidth = 0
            cardView.layer.borderColor = nil

            immersiveBadgeContainer.backgroundColor = accent
            immersiveBadgeLabel.font = badgeFont
            immersiveBadgeLabel.text = badgeText

            let textShadow = LiveChatTypography.immersiveTextShadow()
            immersiveSenderButton.configure(
                text: message.uname,
                font: LiveChatTypography.scaledSystemFont(textStyle: .callout, weight: .semibold),
                color: .white,
                shadow: textShadow,
                isEnabled: message.uid > 0
            )
            immersiveSenderButton.accessibilityLabel = senderAccessibilityLabel

            immersiveBodyLabel.attributedText = LiveChatTypography.attributedString(
                message.text,
                font: .preferredFont(forTextStyle: .callout),
                color: .white,
                shadow: textShadow
            )
        }
    }

    @objc private func handleSenderTap() {
        guard currentUID > 0 else { return }
        onSelectUser?(currentUID)
    }
}

import SwiftUI
import UIKit

struct AnyHashableSendable: Hashable, @unchecked Sendable {
    let base: AnyHashable

    init<T: Hashable & Sendable>(_ value: T) {
        if let existing = value as? AnyHashableSendable {
            self = existing
        } else {
            self.base = AnyHashable(value)
        }
    }
}

struct UIKitCommentItemFingerprint: Hashable, Sendable {
    let rpid: Int
    let like: Int
    let action: Int?
    let rcount: Int
    let isPinned: Bool
    let replyPreviewCount: Int
    let message: String
    let upLiked: Bool?
    let extra: AnyHashableSendable?

    init(
        _ comment: CommentResult.CommentItem,
        extra: AnyHashableSendable? = nil
    ) {
        rpid = comment.rpid
        like = comment.like
        action = comment.action
        rcount = comment.rcount
        isPinned = comment.isPinned
        replyPreviewCount = comment.replies?.count ?? 0
        message = comment.content.displayMessage
        upLiked = comment.upAction?.like
        self.extra = extra
    }
}

struct UIKitCommentFeedItem: Identifiable {
    let id: AnyHashableSendable
    let fingerprint: AnyHashableSendable
    let hasExplicitFingerprint: Bool
    let comment: CommentResult.CommentItem?
    let prefetchAvatarPointSize: CGFloat
    let makeContent: (@MainActor () -> AnyView)?
    let makeNativeRow: (@MainActor () -> CommentRowView)?
    let makeNativeView: (@MainActor () -> UIView)?

    init<ID: Hashable & Sendable, F: Hashable & Sendable, Content: View>(
        id: ID,
        fingerprint: F,
        hasExplicitFingerprint: Bool = true,
        comment: CommentResult.CommentItem? = nil,
        prefetchAvatarPointSize: CGFloat = 36,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.id = AnyHashableSendable(id)
        self.fingerprint = AnyHashableSendable(fingerprint)
        self.hasExplicitFingerprint = hasExplicitFingerprint
        self.comment = comment
        self.prefetchAvatarPointSize = prefetchAvatarPointSize
        self.makeContent = { AnyView(content()) }
        self.makeNativeRow = nil
        self.makeNativeView = nil
    }

    init<Content: View>(
        comment: CommentResult.CommentItem,
        extraFingerprint: AnyHashableSendable? = nil,
        prefetchAvatarPointSize: CGFloat = 36,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.id = AnyHashableSendable(comment.rpid)
        self.fingerprint = AnyHashableSendable(
            UIKitCommentItemFingerprint(comment, extra: extraFingerprint)
        )
        self.hasExplicitFingerprint = true
        self.comment = comment
        self.prefetchAvatarPointSize = prefetchAvatarPointSize
        self.makeContent = { AnyView(content()) }
        self.makeNativeRow = nil
        self.makeNativeView = nil
    }
    init<ID: Hashable & Sendable, F: Hashable & Sendable>(
        id: ID, fingerprint: F, nativeView: @escaping @MainActor () -> UIView
    ) {
        self.id = AnyHashableSendable(id)
        self.fingerprint = AnyHashableSendable(fingerprint)
        self.hasExplicitFingerprint = true
        self.comment = nil
        self.prefetchAvatarPointSize = 36
        self.makeContent = nil
        self.makeNativeRow = nil
        self.makeNativeView = nativeView
    }

    init(
        comment: CommentResult.CommentItem, extraFingerprint: AnyHashableSendable? = nil,
        prefetchAvatarPointSize: CGFloat = 36, nativeRow: @escaping @MainActor () -> CommentRowView
    ) {
        self.id = AnyHashableSendable(comment.rpid)
        self.fingerprint = AnyHashableSendable(UIKitCommentItemFingerprint(comment, extra: extraFingerprint))
        self.hasExplicitFingerprint = true
        self.comment = comment
        self.prefetchAvatarPointSize = prefetchAvatarPointSize
        self.makeContent = nil
        self.makeNativeRow = nativeRow
        self.makeNativeView = nil
    }

}

enum UIKitCommentPrefetchExtractor {
    @MainActor
    static func coverRequests(
        for comment: CommentResult.CommentItem,
        scale: CGFloat
    ) -> [UIKitCoverPipeline.CoverRequest] {
        coverRequests(for: comment, avatarPointSize: 36, scale: scale)
    }

    @MainActor
    static func coverRequests(
        for comment: CommentResult.CommentItem,
        avatarPointSize: CGFloat,
        contentWidth: CGFloat = CommentMediaMetrics.maxWidth,
        scale: CGFloat
    ) -> [UIKitCoverPipeline.CoverRequest] {
        var requests: [UIKitCoverPipeline.CoverRequest] = []
        let safeScale = scale > 0 ? scale : 1

        let authorAvatar = UIKitCoverPipeline.avatarRequest(
            urlString: comment.member.avatar.httpsURL,
            pointSize: avatarPointSize,
            scale: safeScale
        )
        if authorAvatar.url != nil {
            requests.append(authorAvatar)
        }

        requests += UIKitDynamicDrawGridView.coverRequests(
            for: CommentRowView.mediaItems(comment).map { .init(url: $0.url, pixelSize: $0.pixelSize) },
            availableWidth: contentWidth, maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true, scale: safeScale
        )
        return requests
    }

}

@MainActor
final class UIKitCommentSkeletonCell: UICollectionViewCell {
    private let avatarShape = UIView()
    private let authorBar = UIView()
    private let bodyBar1 = UIView()
    private let bodyBar2 = UIView()
    private let actionBarStub = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(accessibilityLabel: String? = nil) {
        isAccessibilityElement = accessibilityLabel != nil
        self.accessibilityLabel = accessibilityLabel
    }

    private func setup() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isUserInteractionEnabled = false

        avatarShape.translatesAutoresizingMaskIntoConstraints = false
        avatarShape.backgroundColor = .secondarySystemFill
        avatarShape.layer.cornerRadius = 18
        avatarShape.layer.cornerCurve = .continuous

        for shape in [authorBar, bodyBar1, bodyBar2, actionBarStub] {
            shape.translatesAutoresizingMaskIntoConstraints = false
            shape.backgroundColor = .secondarySystemFill
            shape.layer.cornerRadius = AppRadius.badge
            shape.layer.cornerCurve = .continuous
        }
        actionBarStub.alpha = 0.65

        [avatarShape, authorBar, bodyBar1, bodyBar2, actionBarStub].forEach {
            contentView.addSubview($0)
        }
        activateConstraints()
    }

    private func activateConstraints() {
        let body2Trailing = bodyBar2.trailingAnchor.constraint(
            lessThanOrEqualTo: contentView.trailingAnchor, constant: -48
        )
        let body2Width = bodyBar2.widthAnchor.constraint(equalToConstant: 200)
        body2Width.priority = .defaultHigh

        NSLayoutConstraint.activate([
            avatarShape.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            avatarShape.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            avatarShape.widthAnchor.constraint(equalToConstant: 36),
            avatarShape.heightAnchor.constraint(equalToConstant: 36),

            authorBar.topAnchor.constraint(equalTo: avatarShape.topAnchor, constant: 2),
            authorBar.leadingAnchor.constraint(equalTo: avatarShape.trailingAnchor, constant: 12),
            authorBar.widthAnchor.constraint(equalToConstant: 112),
            authorBar.heightAnchor.constraint(equalToConstant: 14),

            bodyBar1.topAnchor.constraint(equalTo: authorBar.bottomAnchor, constant: 8),
            bodyBar1.leadingAnchor.constraint(equalTo: authorBar.leadingAnchor),
            bodyBar1.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            bodyBar1.heightAnchor.constraint(equalToConstant: 14),

            bodyBar2.topAnchor.constraint(equalTo: bodyBar1.bottomAnchor, constant: 6),
            bodyBar2.leadingAnchor.constraint(equalTo: authorBar.leadingAnchor),
            body2Trailing,
            body2Width,
            bodyBar2.heightAnchor.constraint(equalToConstant: 14),

            actionBarStub.topAnchor.constraint(equalTo: bodyBar2.bottomAnchor, constant: 10),
            actionBarStub.leadingAnchor.constraint(equalTo: authorBar.leadingAnchor),
            actionBarStub.widthAnchor.constraint(equalToConstant: 76),
            actionBarStub.heightAnchor.constraint(equalToConstant: 12),
            actionBarStub.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
        ])
    }
}

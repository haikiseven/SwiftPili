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

extension CommentResult.CommentItem {
	var pollConfiguration: UIKitVoteCardView.Configuration? {
		guard let vote = content.vote, let id = vote.id else { return nil }
		return .init(id: id, title: vote.title, joinNum: vote.cnt, ownerID: String(rpid))
	}
}

struct UIKitCommentItemFingerprint: Hashable, Sendable {
	private struct Reply: Hashable, Sendable {
		let rpid: Int
		let mid: Int
		let name: String
		let message: String
		let links: [String: URL]
		let emotes: [String: String]
	}

	private struct Picture: Hashable, Sendable {
		let url: String
		let width: Int?
		let height: Int?
	}

	let rpid: Int
	let like: Int
	let action: Int?
	let rcount: Int
	let isPinned: Bool
	private let replies: [Reply]
	private let pictures: [Picture]
	private let emotes: [String: String]
	private let links: [String: URL]
	private let author: String
	private let avatar: String
	private let ornament: String?
	private let location: String?
	private let date: Int
	private let noteLink: String?
	private let noteDate: String?
	let polls: [UIKitVoteCardView.Configuration]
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
		author = comment.member.uname
		avatar = comment.member.avatar
		ornament = comment.member.userSailing?.cardbg?.image
		location = comment.replyControl?.location
		date = comment.ctime
		emotes = comment.content.emoteURLs
		links = comment.content.resolvedLinks
		let note = comment.content.richText?.note
		noteLink = note?.clickUrl
		noteDate = note?.lastMtimeText
		if let media = comment.content.pictures, !media.isEmpty {
			pictures = media.map { Picture(url: $0.imgSrc, width: $0.imgWidth, height: $0.imgHeight) }
		} else {
			pictures = (note?.images ?? []).map { Picture(url: $0, width: nil, height: nil) }
		}
		// Filtering can promote later replies into the three visible preview slots.
		replies = (comment.replies ?? []).map {
			Reply(rpid: $0.rpid, mid: $0.mid, name: $0.member.uname, message: $0.content.displayMessage,
				  links: $0.content.resolvedLinks, emotes: $0.content.emoteURLs)
		}
		var configurations = [UIKitVoteCardView.Configuration]()
		if let poll = comment.pollConfiguration { configurations.append(poll) }
		for reply in comment.replies ?? [] {
			if let poll = reply.pollConfiguration { configurations.append(poll) }
		}
		polls = configurations
		message = comment.content.displayMessage
		upLiked = comment.upAction?.like
		self.extra = extra
	}
}

struct UIKitCommentFeedItem: Identifiable {
	let id: AnyHashableSendable
	let fingerprint: AnyHashableSendable
	let comment: CommentResult.CommentItem?
	let prefetchAvatarPointSize: CGFloat
	enum Content {
		case row(@MainActor () -> CommentRowView)
		case indexed
		case view(@MainActor () -> UIView, update: (@MainActor (UIView) -> Bool)?)
	}
	let content: Content
	// Variable-height long-form blocks opt in. Ordinary feeds retain a single header section.
	var estimatedHeight: (@MainActor (CGFloat) -> CGFloat)?
	var prefetchRequests: (@MainActor (CGFloat, CGFloat) -> [UIKitCoverPipeline.CoverRequest])?

	func needsUpdate(from previous: Self?) -> Bool {
		guard let previous, previous.fingerprint == fingerprint else { return true }
		switch (previous.content, content) {
		case (.row, .row), (.indexed, .indexed), (.view, .view): return false
		default: return true
		}
	}

	init<ID: Hashable & Sendable, F: Hashable & Sendable>(
		id: ID, fingerprint: F, estimatedHeight: (@MainActor (CGFloat) -> CGFloat)? = nil,
		prefetchRequests: (@MainActor (CGFloat, CGFloat) -> [UIKitCoverPipeline.CoverRequest])? = nil,
		updateNativeView: (@MainActor (UIView) -> Bool)? = nil,
		nativeView: @escaping @MainActor () -> UIView
	) {
		self.id = AnyHashableSendable(id)
		self.estimatedHeight = estimatedHeight
		self.prefetchRequests = prefetchRequests
		self.fingerprint = AnyHashableSendable(fingerprint)
		self.comment = nil
		self.prefetchAvatarPointSize = 36
		self.content = .view(nativeView, update: updateNativeView)
	}

	init(
		comment: CommentResult.CommentItem, extraFingerprint: AnyHashableSendable? = nil,
		prefetchAvatarPointSize: CGFloat = 36, nativeRow: (@MainActor () -> CommentRowView)? = nil
	) {
		self.id = AnyHashableSendable(comment.rpid)
		self.fingerprint = AnyHashableSendable(UIKitCommentItemFingerprint(comment, extra: extraFingerprint))
		self.comment = comment
		self.prefetchAvatarPointSize = prefetchAvatarPointSize
		self.content = nativeRow.map(Content.row) ?? .indexed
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
		let safeScale = UIKitCoverPipeline.resolvedDisplayScale(explicit: scale)

		// Prioritize comment media photos before avatars so large inline images warm first.
		requests += UIKitDynamicDrawGridView.coverRequests(
			for: CommentRowView.mediaItems(comment),
			availableWidth: contentWidth, maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true, scale: safeScale
		)

		let authorAvatar = UIKitCoverPipeline.avatarRequest(
			urlString: comment.member.avatar.httpsURL,
			pointSize: avatarPointSize,
			scale: safeScale
		)
		if authorAvatar.url != nil {
			requests.append(authorAvatar)
		}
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

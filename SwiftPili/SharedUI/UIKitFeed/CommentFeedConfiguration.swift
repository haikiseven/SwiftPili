import UIKit

@MainActor
struct UIKitCommentFeedConfiguration {
	struct Rows {
		let series: UUID
		let comments: [CommentResult.CommentItem]
		let extra: AnyHashableSendable
		let prefetchAvatarPointSize: CGFloat
		let makeRow: @MainActor (CommentResult.CommentItem) -> CommentRowView

		init(
			series: UUID,
			comments: [CommentResult.CommentItem],
			extra: AnyHashableSendable,
			prefetchAvatarPointSize: CGFloat = 36,
			makeRow: @escaping @MainActor (CommentResult.CommentItem) -> CommentRowView
		) {
			self.series = series
			self.comments = comments
			self.extra = extra
			self.prefetchAvatarPointSize = prefetchAvatarPointSize
			self.makeRow = makeRow
		}
	}

	var headerItems: [UIKitCommentFeedItem] = []
	var items: [UIKitCommentFeedItem] = []
	var rows: Rows?
	var nativeFooter: (@MainActor () -> UIView)?
	var hasFooter: Bool { nativeFooter != nil }
	var footerFingerprint: AnyHashableSendable?
	var skeletonCount: Int = 0
	var highlightedItemID: AnyHashableSendable?
	var scrollToItemID: AnyHashableSendable?
	var scrollToPosition: UICollectionView.ScrollPosition = .centeredVertically
	var showsItemDividers: Bool = false
	var dividerLeadingInset: CGFloat = 0
	var itemSpacing: CGFloat = AppSpacing.l
	var headerSpacing: CGFloat = AppSpacing.s
	var horizontalInset: CGFloat = AppSpacing.l
	var topInset: CGFloat = AppSpacing.s
	var maxContentWidth: CGFloat?
	var bottomClearance: CGFloat = 0
	var ignoresBottomSafeArea: Bool = false
	var showsScrollIndicators: Bool = true
	var keyboardDismissMode: UIScrollView.KeyboardDismissMode = .onDrag
	var thresholdOffset: Int = 4
	var onRefresh: (@MainActor () async -> Bool)?
	var onScrollOffsetChange: ((CGFloat) -> Void)?
	var onWillDisplayItemAt: ((Int) -> Void)?
}

struct CommentFeedEnvironmentSnapshot: Equatable {
	var colorScheme: UIUserInterfaceStyle = .light
	var dynamicTypeSize: UIContentSizeCategory = .large
	var horizontalSizeClass: UIUserInterfaceSizeClass = .unspecified
	var appSurface: AppSurface = .standard
	var layoutDirection: UIUserInterfaceLayoutDirection = .leftToRight
	var displayScale: CGFloat = 2
	var locale: Locale = .autoupdatingCurrent
	var accessibilityReduceMotion: Bool = false
	var accessibilityReduceTransparency: Bool = false
	var contentFilterRevision: UInt64 = 0
	var collapseFilteredComments: Bool = false
	var cloudBlocklistEnabled: Bool = true
	var cloudBlocklistCount: Int = 0
}

@MainActor
struct CommentFeedEnvironment {
	var snapshot = CommentFeedEnvironmentSnapshot()
	var coordinator: AppCoordinator?
	var openURL: (@MainActor (URL) -> Void)?
}

@MainActor
struct CommentFeedContext {
	// Capture these dependencies during body evaluation, even when the feed has no visible rows.
	let filterRevision = LocalContentFilterStore.shared.revision
	let collapseFiltered = LocalContentFilterStore.shared.collapseFilteredComments
	let blocklistEnabled = BlocklistManager.shared.isEnabled
	let blocklistCount = BlocklistManager.shared.blockedMids.count

	func filteredItems(_ items: [UIKitCommentFeedItem]) -> [UIKitCommentFeedItem] {
		guard !collapseFiltered else { return items }
		return items.filter { item in
			guard let comment = item.comment else { return true }
			return !LocalContentFilterStore.shared.shouldHideCommentCompletely(
				mid: comment.mid, content: comment.content.displayMessage
			)
		}
	}

	func filtered(_ config: UIKitCommentFeedConfiguration) -> UIKitCommentFeedConfiguration {
		var feed = config
		feed.items = filteredItems(config.items)
		return feed
	}
}


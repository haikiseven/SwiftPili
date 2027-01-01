import UIKit

struct VideoDetailCommentRowActions {
	let isRouteActive: () -> Bool
	let currentVideoID: () -> VideoID
	let reply: (CommentResult.CommentItem) -> Void
	let openThread: (CommentThreadTarget) -> Void
	let previewImages: (ImagePreviewItem) -> Void
	var onAvatarTap: ((Int) -> Void)? = nil
	var onCommentCountChanged: (() -> Void)? = nil
}

private struct VideoCommentHeaderFingerprint: Hashable, Sendable {
	let requestedID: VideoID
	let cinematic: Bool
	let replyCount: Int?
	let commentsClosed: Bool
	let commentSort: CommentSort
	let sourceAid: Int?
	let sourceGeneration: UInt64?
}

private struct VideoUnavailableFingerprint: Hashable, Sendable {
	let requestedID: VideoID
	let title: String
	let message: String
	let symbolName: String
	let isRetryable: Bool
}

// Wide video and season panels share the same in-feed controls. Compact
// overlays keep their separate header with the dismissal and zoom anchors.
@MainActor
enum DetailCommentChrome {
	static func header(
		total: Int, selection: CommentSort?, cinematic: Bool, isSeason: Bool,
		onSelect: @escaping (CommentSort) -> Void
	) -> UIView {
		let heading = CommentSectionHeading.makeView(total: total)
		if let title = heading.arrangedSubviews.first as? UILabel, isSeason {
			title.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: title.traitCollection)
			title.registerForTraitChanges([
				UITraitPreferredContentSizeCategory.self,
				UITraitHorizontalSizeClass.self,
				UITraitVerticalSizeClass.self,
				UITraitLegibilityWeight.self,
			]) { (label: UILabel, _) in
				label.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: label.traitCollection)
			}
		}
		if let count = heading.arrangedSubviews.last as? UILabel {
			count.font = UIKitFeedFont.systemFont(
				textStyle: .caption, weight: .medium, monospacedDigit: true, traitCollection: count.traitCollection
			)
			count.registerForTraitChanges([
				UITraitPreferredContentSizeCategory.self,
				UITraitLegibilityWeight.self,
			]) { (label: UILabel, _) in
				label.font = UIKitFeedFont.systemFont(
					textStyle: .caption, weight: .medium, monospacedDigit: true, traitCollection: label.traitCollection
				)
			}
		}
		let stack = UIStackView(arrangedSubviews: [heading, UIView()])
		stack.alignment = .center
		stack.insetsLayoutMarginsFromSafeArea = false
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .init(top: isSeason ? 12 : 4, leading: 0, bottom: isSeason ? 8 : 4, trailing: 0)
		if isSeason { stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true }
		if let selection {
			let control = CommentSortControl()
			control.update(selection, cinematic: cinematic, onSelect: onSelect)
			control.setContentHuggingPriority(.required, for: .horizontal)
			control.setContentCompressionResistancePriority(.required, for: .horizontal)
			stack.setCustomSpacing(8, after: heading)
			stack.addArrangedSubview(control)
		}
		return stack
	}

	static func unavailable(
		title: String, message: String, symbol: String, retryable: Bool, onRetry: @escaping () -> Void
	) -> UIView {
		var config = UIContentUnavailableConfiguration.empty()
		config.background = .clear()
		config.image = UIImage(systemName: symbol)
		config.text = title
		config.textProperties.numberOfLines = 0
		config.secondaryText = message
		config.secondaryTextProperties.numberOfLines = 0
		if retryable {
			config.button = .filled()
			config.button.title = String(localized: "Retry")
			config.button.baseBackgroundColor = .biliAccent
			config.buttonProperties.primaryAction = UIAction { _ in onRetry() }
		}
		let stack = UIStackView(arrangedSubviews: [UIContentUnavailableView(configuration: config)])
		stack.axis = .vertical
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .init(top: 24, leading: 0, bottom: 0, trailing: 0)
		return stack
	}
}

private struct VideoCommentRowFingerprint: Hashable, Sendable {
	let upMid: Int?
	let receiptSourceAid: Int?
	let receiptSourceGeneration: UInt64?
	let receiptSort: CommentSort?
	let receiptLineage: UUID?
	let requestedID: VideoID
}

private enum VideoCommentFooterFingerprint: Hashable, Sendable {
	case unavailable(VideoUnavailableFingerprint)
	case closed(topPadding: CGFloat)
	case filteredEmpty(topPadding: CGFloat)
	case feedback(
		hasLoaded: Bool,
		failureCode: Int?,
		isLoading: Bool,
		isEmpty: Bool,
		hasMore: Bool,
		showsMoreButton: Bool,
		sourceAid: Int?,
		sourceGeneration: UInt64?,
		receiptLineage: UUID?
	)

	static func failureCode(_ failure: CommentLoadFeedback.Failure?) -> Int? {
		switch failure {
		case nil: nil
		case .initial: 0
		case .refresh: 1
		case .pagination: 2
		}
	}
}

@MainActor
private enum VideoCommentVisibleFilterCache {
	struct Key: Equatable {
		let series: UUID
		let receiptLineage: UUID?
		let upMid: Int?
		let localFilterRevision: UInt64
		let collapseFiltered: Bool
		let blocklistEnabled: Bool
		let blockedMids: Set<Int>
		let aiEnabled: Bool
		let aiHideCompletely: Bool
		let aiThreshold: Int
		let aiAllowedAuthors: Set<Int>
		let aiRevision: Int
	}

	private static var lastKey: Key?
	private static var previousCount = 0
	private static var filteredSeries = UUID()
	private static var lastResult: [CommentResult.CommentItem] = []
	private static var memoryWarningInstalled = false

	private static func installMemoryWarningObserverIfNeeded() {
		guard !memoryWarningInstalled else { return }
		memoryWarningInstalled = true
		NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { _ in
			MainActor.assumeIsolated {
				lastKey = nil
				previousCount = 0
				lastResult = []
			}
		}
	}

	static func resolve(
		comments: [CommentResult.CommentItem],
		series: UUID,
		receiptLineage: UUID?,
		upMid: Int?,
		filterStore: LocalContentFilterStore,
		blocklistEnabled: Bool,
		blockedMids: Set<Int>,
		aiEngine: CommentAIFilterEngine
	) -> (items: [CommentResult.CommentItem], series: UUID) {
		installMemoryWarningObserverIfNeeded()
		let aiEnabled = aiEngine.isEnabled
		let aiHide = aiEnabled && aiEngine.config.mode == .hideCompletely
		let key = Key(
			series: series,
			receiptLineage: receiptLineage,
			upMid: upMid,
			localFilterRevision: filterStore.revision,
			collapseFiltered: filterStore.collapseFilteredComments,
			blocklistEnabled: blocklistEnabled,
			blockedMids: blockedMids,
			aiEnabled: aiEnabled,
			aiHideCompletely: aiHide,
			aiThreshold: aiHide ? aiEngine.config.effectiveThreshold : 0,
			aiAllowedAuthors: aiHide ? aiEngine.config.allowedAuthorMIDs : [],
			aiRevision: aiHide ? aiEngine.refinementVersion : 0
		)
		if lastKey == key, previousCount == comments.count {
			return (lastResult, filteredSeries)
		}
		// Complete hiding can retroactively hide earlier replies from the same author.
		let append = !aiHide && lastKey == key && comments.count > previousCount
		let input = append ? Array(comments.dropFirst(previousCount)) : comments
		let result = CommentDisplayPipeline.visibleComments(
			from: input, upMid: upMid, filterStore: filterStore, aiEngine: aiEngine
		)
		if append {
			lastResult.append(contentsOf: result)
		} else {
			lastResult = result
			filteredSeries = UUID()
		}
		previousCount = comments.count
		lastKey = key
		return (lastResult, filteredSeries)
	}
}

@MainActor
struct VideoDetailCommentList {
	let model: VideoDetailViewModel
	let requestedID: VideoID
	let highlightedRpid: Int?
	let scrollToRpid: Int?
	let showsHeader: Bool
	let showsInitialVideoSkeletons: Bool
	let closedTopPadding: CGFloat
	let bottomClearance: CGFloat
	let showsScrollIndicators: Bool
	let actions: VideoDetailCommentRowActions
	let onRetryUnavailable: (() -> Void)?
	let onRefresh: @MainActor () async -> Bool
	let onScrollOffsetChange: ((CGFloat) -> Void)?

	func linkValidator() -> @MainActor @Sendable () -> Bool {
		let receiptSource = model.commentListReceipt?.source
		return {
			actions.isRouteActive()
				&& actions.currentVideoID() == requestedID
				&& receiptSource != nil
				&& model.hasCommentSource(for: requestedID)
				&& model.currentCommentSource == receiptSource
		}
	}

	func configuration(cinematic: Bool) -> UIKitCommentFeedConfiguration {
		let receipt = model.commentListReceipt
		let currentComments = model.comments
		let filterStore = LocalContentFilterStore.shared
		let aiEngine = CommentAIFilterEngine.shared
		let blocklist = BlocklistManager.shared
		let blockedMids = blocklist.blockedMids
		let _ = (
			filterStore.revision,
			filterStore.collapseFilteredComments,
			blocklist.isEnabled,
			blockedMids,
			aiEngine.isEnabled
		)
		let (visibleComments, series) = VideoCommentVisibleFilterCache.resolve(
			comments: currentComments,
			series: model.commentSeries,
			receiptLineage: receipt?.lineage,
			upMid: model.videoInfo?.owner.mid,
			filterStore: filterStore,
			blocklistEnabled: blocklist.isEnabled,
			blockedMids: blockedMids,
			aiEngine: aiEngine
		)
		let footer = resolvedFooter(receipt: receipt, visibleCount: visibleComments.count)
		return UIKitCommentFeedConfiguration(
			headerItems: headerItems(cinematic: cinematic),
			rows: commentRows(visibleComments, series: series, receipt: receipt),
			nativeFooter: footer.native,
			footerFingerprint: footer.fingerprint,
			skeletonCount: resolvedSkeletonCount,
			highlightedItemID: highlightedRpid.map { AnyHashableSendable($0) },
			scrollToItemID: scrollToRpid.map { AnyHashableSendable($0) },
			showsItemDividers: true,
			dividerLeadingInset: 48,
			itemSpacing: AppSpacing.l,
			headerSpacing: AppSpacing.l,
			horizontalInset: AppSpacing.l,
			topInset: showsHeader && model.videoInfo != nil ? AppSpacing.s : AppSpacing.l,
			maxContentWidth: nil,
			bottomClearance: bottomClearance,
			ignoresBottomSafeArea: false,
			showsScrollIndicators: showsScrollIndicators,
			keyboardDismissMode: .interactive,
			thresholdOffset: 4,
			onRefresh: onRefresh,
			onScrollOffsetChange: onScrollOffsetChange,
			onWillDisplayItemAt: { index in
				triggerPagination(
					at: index,
					in: visibleComments,
					unfilteredCount: currentComments.count,
					receipt: receipt
				)
			}
		)
	}

	private func headerItems(cinematic: Bool) -> [UIKitCommentFeedItem] {
		guard showsHeader, let info = model.videoInfo else { return [] }
		let source = model.currentCommentSource
		let fingerprint = VideoCommentHeaderFingerprint(
			requestedID: requestedID, cinematic: cinematic,
			replyCount: info.stat.reply, commentsClosed: model.commentsClosed,
			commentSort: model.commentSort, sourceAid: source?.aid, sourceGeneration: source?.generation
		)
		return [
			UIKitCommentFeedItem(
				id: "video-comment-header",
				fingerprint: fingerprint,
				nativeView: {
					DetailCommentChrome.header(
						total: fingerprint.replyCount ?? 0,
						selection: fingerprint.commentsClosed ? nil : fingerprint.commentSort,
						cinematic: fingerprint.cinematic, isSeason: false
					) { sort in
						guard actions.isRouteActive(), actions.currentVideoID() == requestedID,
							  model.hasCommentSource(for: requestedID), model.currentCommentSource == source,
							  let request = model.prepareCommentSort(sort, from: source) else { return }
						Task { await model.performCommentRequest(request) }
					}
				}
			)
		]
	}

	private var isCommentAreaOpen: Bool {
		model.videoInfo != nil && !model.commentsClosed
	}

	private var isEmptyInitialCommentLoad: Bool {
		if model.videoInfo == nil {
			return showsInitialVideoSkeletons && unavailable == nil
		}
		return !model.commentsClosed
			&& model.comments.isEmpty
			&& (model.isLoadingComments || model.commentsAwaitingInitialResponse)
	}

	private var resolvedSkeletonCount: Int {
		isEmptyInitialCommentLoad ? 6 : 0
	}

	private func commentRows(
		_ comments: [CommentResult.CommentItem], series: UUID,
		receipt: VideoDetailViewModel.CommentListReceipt?
	) -> UIKitCommentFeedConfiguration.Rows? {
		guard isCommentAreaOpen else { return nil }
		let upMid = model.videoInfo?.owner.mid
		let extra = AnyHashableSendable(VideoCommentRowFingerprint(
			upMid: upMid,
			receiptSourceAid: receipt?.source.aid,
			receiptSourceGeneration: receipt?.source.generation,
			receiptSort: receipt?.sort,
			receiptLineage: receipt?.lineage,
			requestedID: requestedID
		))
		return .init(series: series, comments: comments, extra: extra) { [model, requestedID, actions] comment in
			VideoDetailCommentRow(
				comment: comment, upMid: upMid, receipt: receipt, requestedID: requestedID,
				model: model, actions: actions
			).configuration
		}
	}

	private var unavailable: VideoUnavailableFingerprint? {
		guard onRetryUnavailable != nil, model.videoInfo == nil, !model.isLoading, let message = model.error else { return nil }
		return VideoUnavailableFingerprint(
			requestedID: requestedID,
			title: model.unavailability == nil ? String(localized: "Couldn't Load") : String(localized: "Unavailable"),
			message: message, symbolName: model.unavailability?.symbolName ?? "exclamationmark.triangle",
			isRetryable: model.unavailability?.isRetryable ?? true
		)
	}

	private func resolvedFooter(
		receipt: VideoDetailViewModel.CommentListReceipt?,
		visibleCount: Int
	) -> (native: (@MainActor () -> UIView)?, fingerprint: AnyHashableSendable?) {
		if let state = unavailable {
			return ({
				DetailCommentChrome.unavailable(
					title: state.title, message: state.message, symbol: state.symbolName, retryable: state.isRetryable
				) {
					guard actions.isRouteActive(), actions.currentVideoID() == requestedID, unavailable == state else { return }
					onRetryUnavailable?()
				}
			}, AnyHashableSendable(VideoCommentFooterFingerprint.unavailable(state)))
		}
		guard model.videoInfo != nil else { return (nil, nil) }
		if model.commentsClosed {
			return ({ CommentLoadFeedbackView.closed(top: closedTopPadding + 18) }, AnyHashableSendable(VideoCommentFooterFingerprint.closed(topPadding: closedTopPadding)))
		}
		if isEmptyInitialCommentLoad { return (nil, nil) }
		let source = model.currentCommentSource
		let isLoading = model.isLoadingComments || model.commentsAwaitingInitialResponse
		let hasMore = model.commentsHaveMore
		if !isLoading, model.commentFeedback.failure == nil, !model.comments.isEmpty, !hasMore {
			if visibleCount == 0 {
				return (
					{ CommentLoadFeedbackView.closed("No visible comments", symbol: "line.3.horizontal.decrease.circle", top: closedTopPadding + 18) },
					AnyHashableSendable(VideoCommentFooterFingerprint.filteredEmpty(topPadding: closedTopPadding))
				)
			}
			return (nil, nil)
		}
		let needsShortListMoreButton = hasMore && receipt != nil && visibleCount < 5 && !model.comments.isEmpty
		let feedbackView = CommentLoadFeedbackView(
			feedback: model.commentFeedback,
			isLoading: isLoading,
			isEmpty: model.comments.isEmpty,
			hasMore: hasMore,
			showsMoreButton: needsShortListMoreButton
		) {
			guard actions.isRouteActive(), actions.currentVideoID() == requestedID,
				  let activeSource = model.ensureCommentSource(for: requestedID) else { return }
			let currentReceipt = model.commentListReceipt
			let appends = model.commentFeedback.failure == .pagination
				|| (model.commentFeedback.failure == nil && currentReceipt != nil && model.commentsHaveMore && !model.comments.isEmpty)
			let request = (appends ? model.prepareMoreComments(from: currentReceipt) : nil)
				?? model.prepareCommentRefresh(from: activeSource)
			if let request { Task { await model.performCommentRequest(request) } }
		}
		let fingerprint = VideoCommentFooterFingerprint.feedback(
			hasLoaded: model.commentFeedback.hasLoaded,
			failureCode: VideoCommentFooterFingerprint.failureCode(model.commentFeedback.failure),
			isLoading: isLoading,
			isEmpty: model.comments.isEmpty,
			hasMore: hasMore,
			showsMoreButton: needsShortListMoreButton,
			sourceAid: source?.aid,
			sourceGeneration: source?.generation,
			receiptLineage: receipt?.lineage
		)
		return ({ feedbackView.makeView() }, AnyHashableSendable(fingerprint))
	}

	private func triggerPagination(
		at index: Int,
		in comments: [CommentResult.CommentItem],
		unfilteredCount: Int,
		receipt: VideoDetailViewModel.CommentListReceipt?
	) {
		let receiptSource = receipt?.source
		guard actions.isRouteActive(),
			  actions.currentVideoID() == requestedID,
			  receiptSource != nil,
			  model.hasCommentSource(for: requestedID),
			  model.currentCommentSource == receiptSource,
			  comments.indices.contains(index) else { return }
		let appearingRpid = comments.count < unfilteredCount ? nil : comments[index].rpid
		guard let request = model.prepareMoreComments(
			from: receipt, appearingRpid: appearingRpid
		) else { return }
		Task { await model.performCommentRequest(request) }
	}
}

@MainActor
private struct VideoDetailCommentRow {
	let comment: CommentResult.CommentItem
	let upMid: Int?
	let receipt: VideoDetailViewModel.CommentListReceipt?
	let requestedID: VideoID
	let model: VideoDetailViewModel
	let actions: VideoDetailCommentRowActions

	var configuration: CommentRowView {
		let model = model
		let source = receipt?.source
		let requestedID = requestedID
		let actions = actions
		let comment = comment
		let sourceIsCurrent: @MainActor @Sendable () -> Bool = {
			actions.isRouteActive()
				&& actions.currentVideoID() == requestedID && source != nil
				&& model.hasCommentSource(for: requestedID)
				&& model.currentCommentSource == source
		}
		let actionIsCurrent: @MainActor @Sendable () -> Bool = { sourceIsCurrent() }
		return CommentRowView(
			comment: comment,
			upMid: upMid,
			onReply: { target in
				guard actionIsCurrent() else { return }
				actions.reply(target)
			},
			onViewThread: { root in
				guard actionIsCurrent() else { return }
				let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root)
				actions.openThread(target)
			},
			onOpenReply: { root, rpid in
				guard actionIsCurrent() else { return }
				let target = CommentThreadTarget(oid: source?.aid ?? 0, type: 1, root: root, highlightRpid: rpid)
				actions.openThread(target)
			},
			onImageTap: { item in
				guard actionIsCurrent() else { return }
				actions.previewImages(item)
			},
			onAvatarTap: actions.onAvatarTap.map { tap in
				{ mid in
					guard actionIsCurrent() else { return }
					tap(mid)
				}
			},
			onDelete: {
				guard sourceIsCurrent() else { return }
				model.removeComment(rpid: comment.rpid)
				actions.onCommentCountChanged?()
				model.showToast(String(localized: "Comment deleted"), style: .success)
			}
		)
	}
}

import Foundation

@MainActor
enum CommentDisplayDecision {
	case hidden
	case collapsedLocal
	case collapsedAI(CommentAIAssessment)
	case visible(aiAssessment: CommentAIAssessment?, showsAIBadge: Bool)

	var isHidden: Bool {
		if case .hidden = self { return true }
		return false
	}
}

/// Single source of truth for comment visibility and collapse decisions across all hosts,
/// thread lists, and inline reply previews.
@MainActor
enum CommentDisplayPipeline {
	static func decision(
		for comment: CommentResult.CommentItem,
		upMid: Int?,
		bypassContentFilter: Bool = false,
		filterStore: LocalContentFilterStore = .shared,
		aiEngine: CommentAIFilterEngine = .shared,
		revision: CommentAIFilterEngine.ReplyRevision? = nil
	) -> CommentDisplayDecision {
		if !bypassContentFilter,
		   filterStore.matchComment(mid: comment.mid, content: comment.content.displayMessage) != nil {
			return filterStore.collapseFilteredComments ? .collapsedLocal : .hidden
		}

		let aiEnabled = aiEngine.isEnabled
		let assessment = aiEnabled
			? aiEngine.assessment(for: comment, upMid: upMid, revision: revision)
			: nil
		let matchesAI = assessment?.matches(aiEngine.config) == true
		if matchesAI, let assessment {
			switch aiEngine.config.mode {
			case .hideCompletely:
				return .hidden
			case .autoCollapse:
				return .collapsedAI(assessment)
			case .badgeOnly:
				return .visible(aiAssessment: assessment, showsAIBadge: true)
			}
		}

		return .visible(aiAssessment: assessment, showsAIBadge: false)
	}

	static func shouldHide(
		_ comment: CommentResult.CommentItem,
		upMid: Int?,
		bypassContentFilter: Bool = false,
		filterStore: LocalContentFilterStore = .shared,
		aiEngine: CommentAIFilterEngine = .shared,
		revision: CommentAIFilterEngine.ReplyRevision? = nil
	) -> Bool {
		decision(
			for: comment,
			upMid: upMid,
			bypassContentFilter: bypassContentFilter,
			filterStore: filterStore,
			aiEngine: aiEngine,
			revision: revision
		).isHidden
	}

	static func visibleComments(
		from comments: [CommentResult.CommentItem],
		upMid: Int?,
		bypassContentFilter: Bool = false,
		filterStore: LocalContentFilterStore = .shared,
		aiEngine: CommentAIFilterEngine = .shared
	) -> [CommentResult.CommentItem] {
		// Always touch filter dependencies so ObservationBinder tracks rule and mode toggles
		// even when the comment array is currently empty.
		_ = filterStore.revision
		let collapseFiltered = filterStore.collapseFilteredComments
		_ = BlocklistManager.shared.isEnabled
		_ = BlocklistManager.shared.blockedMids.count
		let aiEnabled = aiEngine.isEnabled
		let aiHide = aiEnabled && aiEngine.config.mode == .hideCompletely
		if aiHide { _ = aiEngine.refinementVersion }

		guard !comments.isEmpty else { return [] }

		if aiHide {
			for item in comments {
				_ = aiEngine.assessment(for: item, upMid: upMid)
			}
		}

		if !aiHide {
			if bypassContentFilter || collapseFiltered { return comments }
			return comments.filter {
				filterStore.matchComment(mid: $0.mid, content: $0.content.displayMessage) == nil
			}
		}

		var hiddenForAI: [CommentResult.CommentItem] = []
		let visible = comments.filter { comment in
			if !bypassContentFilter,
			   filterStore.matchComment(mid: comment.mid, content: comment.content.displayMessage) != nil {
				return collapseFiltered
			}
			if aiEngine.shouldHide(comment, upMid: upMid) {
				hiddenForAI.append(comment)
				return false
			}
			return true
		}
		if !hiddenForAI.isEmpty {
			aiEngine.scheduleHiddenBorderlineRefinements(for: hiddenForAI, upMid: upMid)
		}
		return visible
	}

	static func shouldShowFilterLoadMore(
		rawCount: Int,
		visibleCount: Int,
		closed: Bool,
		hasMore: Bool,
		isLoading: Bool,
		minimumVisible: Int = 5
	) -> Bool {
		!closed && hasMore && !isLoading && rawCount > 0 && visibleCount < minimumVisible
	}
}

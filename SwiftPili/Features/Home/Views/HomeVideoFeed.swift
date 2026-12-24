import Foundation

enum HomeFeedPlaceholder {
	static let count = 12
}

enum HomeVideoFeed: Hashable {
	case recommended, popular, weekly, classics, ranking

	var key: HomeFeedKey {
		switch self {
		case .recommended: .recommended
		case .popular: .popular
		case .weekly: .weeklySeries
		case .classics: .mustWatchClassics
		case .ranking: .ranking
		}
	}

	var title: String {
		switch self {
		case .recommended: HomeSection.recommend.title
		case .popular: HomeSection.popular.title
		case .weekly: String(localized: "Weekly Must-Watch")
		case .classics: String(localized: "Must-Watch Classics")
		case .ranking: HomeSection.ranking.title
		}
	}

	@MainActor func revision(in model: HomeViewModel) -> UInt64 {
		// The revision counters are not observable. Read the backing feed to track changes.
		switch self {
		case .recommended: _ = model.recommendationFeed; return model.recommendedRevision
		case .popular: _ = model.popularItems; return model.popularRevision
		case .weekly: _ = model.weeklyItems; return model.weeklyRevision
		case .classics: _ = model.classicsItems; return model.classicsRevision
		case .ranking: _ = model.rankingItems; return model.rankingRevision
		}
	}

	@MainActor func sections(in model: HomeViewModel) -> [HomeFeedSectionData] {
		let rows: [HomeFeedItemData]
		switch self {
		case .recommended:
			return model.recommendationFeed.generations.compactMap { generation in
				guard !generation.items.isEmpty else { return nil }
				return HomeFeedSectionData(id: generation.id, items: generation.items.map(Self.recommendedRow))
			}
		case .popular:
			rows = model.popularItems.map { Self.row($0) }
		case .weekly, .classics:
			rows = (self == .weekly ? model.weeklyItems : model.classicsItems).map {
				Self.row($0.card, editorial: $0.rcmdReason, achievement: $0.achievement)
			}
		case .ranking:
			rows = model.rankingItems.enumerated().map { index, item in
				HomeFeedItemData(
					id: HomeFeedItemIdentifier(item.id), title: item.title,
					sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
					duration: item.duration ?? 0, ownerName: item.owner?.name ?? "", viewCount: item.stat?.view ?? 0,
					rank: index + 1,
					routeTarget: .make(bvid: item.bvid, aid: item.aid, title: item.title, coverURL: item.pic,
						mobileCoverURL: item.mobileCoverURL, ownerName: item.owner?.name ?? "", durationSeconds: item.duration ?? 0,
						isPortraitHint: item.dimension?.isPortrait, aspectRatioHint: item.dimension?.effectiveAspectRatio),
					ownerMid: item.owner?.mid, ownerFace: item.owner?.face
				)
			}
		}
		return rows.isEmpty ? [] : [HomeFeedSectionData(id: 0, items: rows)]
	}

	static func recommendedRow(_ item: RecommendResult.RecommendItem) -> HomeFeedItemData {
		HomeFeedItemData(
			id: HomeFeedItemIdentifier(item.id), title: item.title,
			sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
			duration: item.duration ?? 0, ownerName: item.owner?.name ?? "", viewCount: item.stat?.view ?? 0,
			routeTarget: .make(bvid: item.bvid, aid: nil, title: item.title, coverURL: item.pic,
				mobileCoverURL: item.mobileCoverURL, ownerName: item.owner?.name ?? "",
				durationSeconds: item.duration ?? 0, aspectRatioHint: item.aspectRatioHint)
		)
	}

	static func popularRow(_ item: VideoCard) -> HomeFeedItemData {
		row(item)
	}

	private static func row(_ item: VideoCard, editorial: String? = nil, achievement: String? = nil) -> HomeFeedItemData {
		HomeFeedItemData(
			id: HomeFeedItemIdentifier(item.id), title: item.title,
			sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
			duration: item.duration, ownerName: item.owner.name, viewCount: item.stat.view,
			routeTarget: target(item), ownerMid: item.owner.mid, ownerFace: item.owner.face,
			editorialNote: editorial, achievementBadge: achievement
		)
	}

	private static func target(_ item: VideoCard) -> VideoRouteTarget? {
		.make(bvid: item.bvid, aid: item.aid, title: item.title, coverURL: item.pic,
			  mobileCoverURL: item.mobileCoverURL, ownerName: item.owner.name, durationSeconds: item.duration,
			  isPortraitHint: item.dimension?.isPortrait, aspectRatioHint: item.dimension?.effectiveAspectRatio)
	}

	static func playlist(_ items: [CuratedVideoItem]) -> [PlaylistQueueEntry] {
		items.compactMap { item in
			guard let route = target(item.card) else { return nil }
			return PlaylistQueueEntry(
				aid: item.aid, bvid: item.bvid, cid: nil, title: item.title, artist: item.owner.name,
				coverURL: item.pic.isEmpty ? nil : item.pic, duration: item.duration > 0 ? TimeInterval(item.duration) : nil,
				isPortraitHint: item.dimension?.isPortrait, routeTarget: route, aspectRatioHint: item.dimension?.effectiveAspectRatio
			)
		}
	}
}

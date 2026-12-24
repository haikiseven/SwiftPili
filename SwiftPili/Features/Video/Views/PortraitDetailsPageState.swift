import UIKit

@MainActor
struct PortraitDetailsPageState {
	typealias Bar = VideoEpisodeCardCell.Model
	typealias Source = VideoDetailViewModel.TagSource

	enum Row: Equatable {
		case title, creator, staff, chapters, parts, season, description, tags, related
	}

	enum Action {
		case done, standardView, summary, follow, parts, season
		case copyID(String), copyDescription(String), user(Int), chapter(VideoChapter)
		case url(URL), search(String), music(VideoTag, Source), related(VideoCard)
	}

	@MainActor
	struct Tags {
		let source: Source?
		let music: [(tag: VideoTag, destination: MusicDestination?)]
		let normal: [VideoTag]

		init(model: VideoDetailViewModel) {
			let current = model.currentTagSource
			source = current
			music = model.tags.filter(\.isMusic).map { ($0, model.musicDestination(for: $0, source: current)) }
			normal = model.tags.filter { !$0.isMusic }
		}

		func action(for destination: MusicDestination) -> Action? {
			guard let source, let entry = music.first(where: { $0.destination == destination }) else { return nil }
			return .music(entry.tag, source)
		}

		func action(for tag: VideoTag) -> Action? {
			// The shared tag flow can keep its buttons when only a jump URL changes.
			guard let current = normal.first(where: { $0.id == tag.id && $0.tagName == tag.tagName }) else { return nil }
			if let jump = current.jumpUrl, jump.hasPrefix("http"), let url = URL(string: jump.httpsURL) {
				return .url(url)
			}
			return .search(current.tagName)
		}

		func matches(_ other: Tags) -> Bool {
			source == other.source && music.elementsEqual(other.music) {
				$0.tag.id == $1.tag.id && $0.tag.tagName == $1.tag.tagName && $0.destination == $1.destination
			} && normal.elementsEqual(other.normal) {
				$0.id == $1.id && $0.tagName == $1.tagName && $0.jumpUrl == $1.jumpUrl
			}
		}
	}

	let info: VideoInfo
	let online: String?
	let summaryCount: Int?
	let following: Bool?
	let followPending: Bool
	let showFollowPlaceholder: Bool
	let chapters: [VideoChapter]
	let parts: Bar?
	let season: Bar?
	let collection: VideoCollectionSummary?
	let tags: Tags
	let videos: [VideoCard]
	let cover: CoverPresentation
	let rows: [Row]

	init(info: VideoInfo, model: VideoDetailViewModel, chapters: [VideoChapter],
		 summaryCount: Int?, followPending: Bool, pickedCid: Int?) {
		self.info = info
		self.summaryCount = summaryCount
		online = model.onlineCount
		following = model.isFollowingUp
		self.followPending = followPending
		showFollowPlaceholder = following == nil && AuthManager.shared.isLoggedIn && info.owner.mid > 0
			&& String(info.owner.mid) != AuthManager.shared.dedeUserID
		self.chapters = chapters
		let activeCid = pickedCid ?? model.currentCid
		parts = Self.partsBar(info.pages ?? [], cid: activeCid)
		season = info.ugcSeason.flatMap { Self.seasonBar($0, aid: info.aid, cid: activeCid) }
		collection = info.ugcSeason.flatMap { VideoCollectionSummary(season: $0, aid: info.aid, cid: activeCid) }
		tags = Tags(model: model)
		videos = model.relatedVideos
		cover = CoverPresentationStore.shared.presentation

		var result: [Row] = [.title, .creator]
		if (info.staff?.count ?? 0) >= 2 { result.append(.staff) }
		if !chapters.isEmpty { result.append(.chapters) }
		if parts != nil { result.append(.parts) }
		if !info.desc.isEmpty, info.desc != "-" { result.append(.description) }
		if !tags.music.isEmpty || !tags.normal.isEmpty { result.append(.tags) }
		if !videos.isEmpty { result.append(.related) }
		rows = result
	}

	func changed(_ row: Row, from old: Self) -> Bool {
		switch row {
		case .title:
			info.bvid != old.info.bvid || info.title != old.info.title || info.stat.view != old.info.stat.view
				|| info.stat.danmaku != old.info.stat.danmaku || info.pubdate != old.info.pubdate
				|| online != old.online || summaryCount != old.summaryCount || collection != old.collection
		case .creator:
			info.owner.mid != old.info.owner.mid || info.owner.name != old.info.owner.name || info.owner.face != old.info.owner.face
				|| following != old.following || followPending != old.followPending || showFollowPlaceholder != old.showFollowPlaceholder
		case .staff: info.staff != old.info.staff
		case .chapters: chapters != old.chapters
		case .parts: parts != old.parts
		case .season: season != old.season
		case .description: info.desc != old.info.desc || info.descLinks != old.info.descLinks
		case .tags: !tags.matches(old.tags)
		case .related: videos.count != old.videos.count
		}
	}

	static func ownedChapters(lease: PlayerOwnerLease?, current: PlayerOwnerLease?,
							  chapters: @autoclosure () -> [VideoChapter]) -> [VideoChapter] {
		guard let lease, lease == current else { return [] }
		return chapters()
	}

	static func partsBar(_ pages: [VideoInfo.VideoPage], cid: Int?) -> Bar? {
		guard pages.count > 1 else { return nil }
		let page = pages.first { $0.cid == cid } ?? pages[0]
		let title = page.part.trimmingCharacters(in: .whitespacesAndNewlines)
		return Bar(iconName: "list.number", sectionTitle: String(localized: "Parts"),
				   progressBadge: "P\(page.page)/\(pages.count)",
				   durationText: page.duration > 0 ? FormatUtils.duration(page.duration) : nil,
				   currentItemTitle: title.isEmpty ? "P\(page.page)" : title, horizontalInset: 16)
	}

	static func seasonBar(_ season: VideoInfo.UGCSeason, aid: Int, cid: Int?) -> Bar? {
		let episodes = season.allEpisodes
		guard !episodes.isEmpty else { return nil }
		let index = episodes.firstIndex { $0.aid == aid && (cid == nil || $0.cid == cid) }
			?? episodes.firstIndex { $0.aid == aid } ?? 0
		let episode = episodes[index]
		let title = season.title.trimmingCharacters(in: .whitespacesAndNewlines)
		return Bar(iconName: "rectangle.stack.fill", sectionTitle: title.isEmpty ? String(localized: "Collection") : title,
				   progressBadge: "\(index + 1)/\(episodes.count)",
				   durationText: episode.durationSeconds.flatMap { $0 > 0 ? FormatUtils.duration($0) : nil },
				   currentItemTitle: episode.displayTitle, horizontalInset: 16)
	}

	static func columns(width: CGFloat) -> Int {
		width >= VideoDetailLayoutMetrics.compactCapsuleMinimumWidth ? 3 : 2
	}

	static func columnWidth(_ width: CGFloat) -> CGFloat {
		FeedColumnPolicy.columnWidth(availableWidth: max(0, width - 32), count: columns(width: width), spacing: 12)
	}
}

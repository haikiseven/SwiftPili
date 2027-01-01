import Foundation
import UIKit

/// Minimal course support: course episodes are presented through the regular video detail page.
/// The catalog maps course archives to their season so metadata and play URLs come from the
/// course (pugv) endpoints while the existing player, episode drawer and danmaku are reused.
@MainActor
final class CourseCatalog {
	static let shared = CourseCatalog()
	private static let maxCachedSeasons = 16

	struct Entry: Equatable {
		let seasonID: Int
		let episodeID: Int
	}

	private var entries: [Int: Entry] = [:]
	private var seasons: [Int: PUGVSeason] = [:]
	private var seasonOrder: [Int] = []
	private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

	init() {
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.clear()
			}
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func clear() {
		entries.removeAll()
		seasons.removeAll()
		seasonOrder.removeAll()
	}

	func entry(forAid aid: Int) -> Entry? { entries[aid] }

	func register(_ season: PUGVSeason) {
		seasons[season.seasonId] = season
		seasonOrder.removeAll { $0 == season.seasonId }
		seasonOrder.append(season.seasonId)
		for episode in season.playableEpisodes {
			entries[episode.aid] = Entry(seasonID: season.seasonId, episodeID: episode.id)
		}
		while seasonOrder.count > Self.maxCachedSeasons {
			let evicted = seasonOrder.removeFirst()
			seasons.removeValue(forKey: evicted)
			entries = entries.filter { $0.value.seasonID != evicted }
		}
	}

	// MARK: Links

	enum LinkTarget: Equatable {
		case season(Int)
		case episode(Int)
	}

	/// `bilibili.com/cheese/play/ss123` or `/cheese/play/ep456` (also `m.bilibili.com`).
	nonisolated static func linkTarget(for url: URL) -> LinkTarget? {
		guard BiliLinkHostPolicy.isBilibiliHost(url.host) else { return nil }
		let parts = url.pathComponents.filter { $0 != "/" }
		guard let index = parts.firstIndex(of: "cheese"), parts.count > index + 2, parts[index + 1] == "play" else {
			return nil
		}
		let token = parts[index + 2].lowercased()
		if token.hasPrefix("ss"), let id = Int(token.dropFirst(2)), id > 0 { return .season(id) }
		if token.hasPrefix("ep"), let id = Int(token.dropFirst(2)), id > 0 { return .episode(id) }
		return nil
	}

	enum ResolveError: Error, Equatable {
		case nothingPlayable
	}

	/// Loads the season and returns the route for the requested (or first playable) episode.
	func route(for target: LinkTarget) async throws -> Route {
		let season: PUGVSeason
		switch target {
		case .season(let id): season = try await PUGVAPI.season(seasonId: id)
		case .episode(let id): season = try await PUGVAPI.season(episodeId: id)
		}
		register(season)
		let playable = season.playableEpisodes
		let requested: PUGVSeason.Episode? = if case .episode(let id) = target {
			playable.first { $0.id == id }
		} else {
			nil
		}
		guard let episode = requested ?? playable.first,
			  let routeTarget = VideoRouteTarget.make(
				  bvid: nil, aid: episode.aid, title: episode.title,
				  coverURL: episode.cover ?? season.cover ?? "",
				  ownerName: season.upInfo?.uname ?? "", durationSeconds: episode.duration
			  ) else { throw ResolveError.nothingPlayable }
		return .videoDetail(routeTarget)
	}

	// MARK: Synthetic metadata

	/// A `VideoInfo` shaped like `/x/web-interface/view`, with the course's playable episodes
	/// exposed as a collection (negative id so collection subscription stays hidden).
	func videoInfo(forAid aid: Int) -> VideoInfo? {
		guard let entry = entries[aid], let season = seasons[entry.seasonID],
			  let episode = season.episodes.first(where: { $0.id == entry.episodeID }) else { return nil }
		return Self.videoInfo(season: season, episode: episode)
	}

	nonisolated static func videoInfo(season: PUGVSeason, episode: PUGVSeason.Episode) -> VideoInfo? {
		func page(_ ep: PUGVSeason.Episode) -> [String: Any] {
			["cid": ep.cid, "page": 1, "part": ep.title, "duration": ep.duration]
		}
		let owner: [String: Any] = [
			"mid": season.upInfo?.mid ?? 0, "name": season.upInfo?.uname ?? "", "face": season.upInfo?.avatar ?? "",
		]
		let episodes: [[String: Any]] = season.playableEpisodes.map { ep in
			[
				"id": ep.id, "aid": ep.aid, "cid": ep.cid, "title": ep.title,
				"arc": ["pic": ep.cover ?? season.cover ?? "", "title": ep.title, "duration": ep.duration,
						"stat": ["view": ep.play ?? 0]],
				"page": page(ep),
			]
		}
		let object: [String: Any] = [
			"aid": episode.aid, "bvid": "", "cid": episode.cid, "title": episode.title,
			"desc": season.subtitle ?? "", "pic": episode.cover ?? season.cover ?? "",
			"duration": episode.duration, "pubdate": episode.releaseDate ?? 0, "owner": owner,
			"stat": ["view": episode.play ?? 0, "danmaku": 0, "reply": 0, "favorite": 0, "coin": 0, "share": 0, "like": 0],
			"pages": [page(episode)],
			"ugc_season": [
				"id": -season.seasonId, "title": season.title, "cover": season.cover ?? "",
				"intro": season.subtitle ?? "", "ep_count": episodes.count,
				"sections": [["id": 1, "title": season.title, "episodes": episodes]],
			],
		]
		guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
		return try? JSONDecoder().decode(VideoInfo.self, from: data)
	}
}

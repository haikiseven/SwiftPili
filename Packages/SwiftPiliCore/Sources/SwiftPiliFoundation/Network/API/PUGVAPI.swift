import Foundation

/// Bilibili courses (课堂 / cheese).
public struct PUGVSeason: Decodable, Sendable {
	public let seasonId: Int
	public let title: String
	public let subtitle: String?
	public let cover: String?
	public let upInfo: UpInfo?
	public let episodes: [Episode]

	public struct UpInfo: Decodable, Sendable {
		public let mid: Int?
		public let uname: String?
		public let avatar: String?
	}

	public struct Episode: Decodable, Sendable, Equatable {
		public let id: Int
		public let aid: Int
		public let cid: Int
		public let title: String
		public let cover: String?
		public let duration: Int
		public let releaseDate: Int?
		public let play: Int?
		public let canView: Bool

		enum CodingKeys: String, CodingKey {
			case id, aid, cid, title, cover, duration, play
			case releaseDate = "release_date"
			case canView = "episode_can_view"
		}

		public init(id: Int, aid: Int, cid: Int, title: String, cover: String? = nil, duration: Int = 0,
			 releaseDate: Int? = nil, play: Int? = nil, canView: Bool) {
			self.id = id
			self.aid = aid
			self.cid = cid
			self.title = title
			self.cover = cover
			self.duration = duration
			self.releaseDate = releaseDate
			self.play = play
			self.canView = canView
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			id = (try? container.decode(Int.self, forKey: .id)) ?? 0
			aid = (try? container.decode(Int.self, forKey: .aid)) ?? 0
			cid = (try? container.decode(Int.self, forKey: .cid)) ?? 0
			title = (try? container.decode(String.self, forKey: .title)) ?? ""
			cover = try? container.decodeIfPresent(String.self, forKey: .cover)
			duration = (try? container.decode(Int.self, forKey: .duration)) ?? 0
			releaseDate = try? container.decodeIfPresent(Int.self, forKey: .releaseDate)
			play = try? container.decodeIfPresent(Int.self, forKey: .play)
			canView = (try? container.decode(Bool.self, forKey: .canView)) ?? false
		}
	}

	enum CodingKeys: String, CodingKey {
		case title, subtitle, cover, episodes
		case seasonId = "season_id"
		case upInfo = "up_info"
	}

	public init(seasonId: Int, title: String, subtitle: String? = nil, cover: String? = nil, upInfo: UpInfo? = nil,
		 episodes: [Episode]) {
		self.seasonId = seasonId
		self.title = title
		self.subtitle = subtitle
		self.cover = cover
		self.upInfo = upInfo
		self.episodes = episodes
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		seasonId = try container.decode(Int.self, forKey: .seasonId)
		title = (try? container.decode(String.self, forKey: .title)) ?? ""
		subtitle = try? container.decodeIfPresent(String.self, forKey: .subtitle)
		cover = try? container.decodeIfPresent(String.self, forKey: .cover)
		upInfo = try? container.decodeIfPresent(UpInfo.self, forKey: .upInfo)
		episodes = (try? container.decode([Episode].self, forKey: .episodes)) ?? []
	}

	/// Episodes the current account can actually play (free previews or purchased).
	public var playableEpisodes: [Episode] { episodes.filter { $0.canView && $0.aid > 0 && $0.cid > 0 } }
}

public enum PUGVAPI {
	public static func season(seasonId: Int? = nil, episodeId: Int? = nil) async throws(BiliError) -> PUGVSeason {
		var params: [String: String] = [:]
		if let seasonId { params["season_id"] = String(seasonId) }
		if let episodeId { params["ep_id"] = String(episodeId) }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/pugv/view/web/season", params: params, signType: .none),
			type: PUGVSeason.self
		)
	}

	public static func getPlayURL(aid: Int, cid: Int, epId: Int, quality: Int, fnval: Int) async throws(BiliError) -> PlayURLResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/pugv/player/web/playurl",
				params: [
					"avid": String(aid), "cid": String(cid), "ep_id": String(epId),
					"qn": String(quality), "fnval": String(fnval), "fnver": "0", "fourk": "1",
				],
				signType: .none
			),
			type: PlayURLResult.self
		)
	}
}

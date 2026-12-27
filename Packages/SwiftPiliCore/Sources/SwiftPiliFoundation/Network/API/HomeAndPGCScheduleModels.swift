import Foundation

// MARK: - Bangumi Weekly Timeline Models

public struct PGCTimelineDay: Decodable, Sendable, Equatable, Identifiable {
	public let date: String
	public let dateTs: Int
	public let dayOfWeek: Int
	public let isToday: Int
	public let episodes: [TimelineEpisode]

	public var id: String { "\(dateTs)-\(dayOfWeek)-\(date)" }
	public var isTodayDay: Bool { isToday == 1 }

	enum CodingKeys: String, CodingKey {
		case date
		case dateTs = "date_ts"
		case dayOfWeek = "day_of_week"
		case isToday = "is_today"
		case episodes
	}

	public init(
		date: String,
		dateTs: Int,
		dayOfWeek: Int,
		isToday: Int,
		episodes: [TimelineEpisode]
	) {
		self.date = date
		self.dateTs = dateTs
		self.dayOfWeek = dayOfWeek
		self.isToday = isToday
		self.episodes = episodes
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		date = (try? container.decode(String.self, forKey: .date)) ?? ""
		dateTs = (try? container.decode(Int.self, forKey: .dateTs)) ?? 0
		dayOfWeek = (try? container.decode(Int.self, forKey: .dayOfWeek)) ?? 1
		isToday = (try? container.decode(Int.self, forKey: .isToday)) ?? 0
		episodes = (try? container.decodeIfPresent([TimelineEpisode].self, forKey: .episodes)) ?? []
	}
}

public struct TimelineEpisode: Decodable, Sendable, Equatable, Identifiable {
	public let seasonId: Int
	public let episodeId: Int
	public let title: String
	public let pubIndex: String?
	public let pubTime: String
	public let pubTs: Int
	public let published: Int
	public let squareCover: String?
	public let cover: String?
	public let delay: Int
	public let delayIndex: String?
	public let delayReason: String?
	public let follows: String?

	public var id: String { "\(seasonId)-\(episodeId)-\(pubTs)-\(pubTime)" }
	public var isPublished: Bool { published == 1 }
	public var isDelayed: Bool { delay == 1 }

	public var normalizedCoverURL: String? {
		if let square = squareCover?.trimmingCharacters(in: .whitespacesAndNewlines), !square.isEmpty {
			return square.httpsURL
		}
		if let full = cover?.trimmingCharacters(in: .whitespacesAndNewlines), !full.isEmpty {
			return full.httpsURL
		}
		return nil
	}

	public var displayFollows: String? {
		guard let raw = follows?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !raw.isEmpty,
			  raw != "-" else {
			return nil
		}
		return raw
	}

	public var displayEpisodeIndex: String? {
		if let pubIndex = pubIndex?.trimmingCharacters(in: .whitespacesAndNewlines), !pubIndex.isEmpty {
			return pubIndex
		}
		if let delayIndex = delayIndex?.trimmingCharacters(in: .whitespacesAndNewlines), !delayIndex.isEmpty {
			return delayIndex
		}
		return nil
	}

	enum CodingKeys: String, CodingKey {
		case seasonId = "season_id"
		case episodeId = "episode_id"
		case title
		case pubIndex = "pub_index"
		case pubTime = "pub_time"
		case pubTs = "pub_ts"
		case published
		case squareCover = "square_cover"
		case cover
		case delay
		case delayIndex = "delay_index"
		case delayReason = "delay_reason"
		case follows
	}

	public init(
		seasonId: Int,
		episodeId: Int,
		title: String,
		pubIndex: String? = nil,
		pubTime: String,
		pubTs: Int,
		published: Int,
		squareCover: String? = nil,
		cover: String? = nil,
		delay: Int = 0,
		delayIndex: String? = nil,
		delayReason: String? = nil,
		follows: String? = nil
	) {
		self.seasonId = seasonId
		self.episodeId = episodeId
		self.title = title
		self.pubIndex = pubIndex
		self.pubTime = pubTime
		self.pubTs = pubTs
		self.published = published
		self.squareCover = squareCover
		self.cover = cover
		self.delay = delay
		self.delayIndex = delayIndex
		self.delayReason = delayReason
		self.follows = follows
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		seasonId = (try? container.decode(Int.self, forKey: .seasonId)) ?? 0
		episodeId = (try? container.decode(Int.self, forKey: .episodeId)) ?? 0
		title = (try? container.decode(String.self, forKey: .title)) ?? ""
		pubIndex = try? container.decodeIfPresent(String.self, forKey: .pubIndex)
		pubTime = (try? container.decode(String.self, forKey: .pubTime)) ?? ""
		pubTs = (try? container.decode(Int.self, forKey: .pubTs)) ?? 0
		published = (try? container.decode(Int.self, forKey: .published)) ?? 0
		squareCover = try? container.decodeIfPresent(String.self, forKey: .squareCover)
		cover = try? container.decodeIfPresent(String.self, forKey: .cover)
		delay = (try? container.decode(Int.self, forKey: .delay)) ?? 0
		delayIndex = try? container.decodeIfPresent(String.self, forKey: .delayIndex)
		delayReason = try? container.decodeIfPresent(String.self, forKey: .delayReason)
		if let stringFollows = try? container.decodeIfPresent(String.self, forKey: .follows) {
			follows = stringFollows
		} else if let intFollows = try? container.decodeIfPresent(Int.self, forKey: .follows) {
			follows = String(intFollows)
		} else {
			follows = nil
		}
	}
}

// MARK: - Curated Popular Series & Classics Models

public struct PopularSeriesIssue: Decodable, Sendable, Equatable, Identifiable {
	public let number: Int
	public let subject: String
	public let status: Int
	public let name: String

	public var id: Int { number }

	public static func localizedIssueNumber(_ number: Int) -> String {
		String(localized: "Issue \(number)")
	}

	public var displayLabel: String {
		let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
		if !trimmedName.isEmpty {
			return trimmedName
		}
		return Self.localizedIssueNumber(number)
	}

	public var formattedDisplayTitle: String {
		let localizedPrefix = Self.localizedIssueNumber(number)
		let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
		if trimmed.isEmpty { return localizedPrefix }
		if trimmed.contains(localizedPrefix) || trimmed.contains("第\(number)期") {
			return trimmed
		}
		return "\(localizedPrefix) • \(trimmed)"
	}

	enum CodingKeys: String, CodingKey {
		case number, subject, status, name
	}

	public init(number: Int, subject: String, status: Int, name: String) {
		self.number = number
		self.subject = subject
		self.status = status
		self.name = name
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		number = try container.decode(Int.self, forKey: .number)
		subject = (try? container.decode(String.self, forKey: .subject)) ?? ""
		status = (try? container.decode(Int.self, forKey: .status)) ?? 0
		name = (try? container.decode(String.self, forKey: .name)) ?? ""
	}
}

public struct PopularSeriesListResult: Decodable, Sendable, Equatable {
	public let list: [PopularSeriesIssue]

	enum CodingKeys: String, CodingKey {
		case list
	}

	public init(list: [PopularSeriesIssue]) {
		self.list = list
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		list = (try? container.decodeIfPresent([PopularSeriesIssue].self, forKey: .list)) ?? []
	}
}

public struct PopularSeriesConfig: Decodable, Sendable, Equatable {
	public let id: Int?
	public let type: String?
	public let number: Int?
	public let subject: String?
	public let stime: Int?
	public let etime: Int?
	public let status: Int?
	public let name: String?
	public let label: String?
	public let hint: String?
	public let color: Int?
	public let cover: String?
	public let shareTitle: String?
	public let shareSubtitle: String?
	public let mediaId: Int?

	enum CodingKeys: String, CodingKey {
		case id, type, number, subject, stime, etime, status, name, label, hint, color, cover
		case shareTitle = "share_title"
		case shareSubtitle = "share_subtitle"
		case mediaId = "media_id"
	}

	public init(
		id: Int? = nil,
		type: String? = nil,
		number: Int? = nil,
		subject: String? = nil,
		stime: Int? = nil,
		etime: Int? = nil,
		status: Int? = nil,
		name: String? = nil,
		label: String? = nil,
		hint: String? = nil,
		color: Int? = nil,
		cover: String? = nil,
		shareTitle: String? = nil,
		shareSubtitle: String? = nil,
		mediaId: Int? = nil
	) {
		self.id = id
		self.type = type
		self.number = number
		self.subject = subject
		self.stime = stime
		self.etime = etime
		self.status = status
		self.name = name
		self.label = label
		self.hint = hint
		self.color = color
		self.cover = cover
		self.shareTitle = shareTitle
		self.shareSubtitle = shareSubtitle
		self.mediaId = mediaId
	}
}

public struct CuratedVideoItem: Decodable, Sendable, Identifiable {
	public let card: VideoCard
	public let rcmdReason: String?
	public let achievement: String?

	public var id: Int { card.id }
	public var aid: Int { card.aid }
	public var bvid: String { card.bvid }
	public var title: String { card.title }
	public var pic: String { card.pic }
	public var cover43: String? { card.cover43 }
	public var duration: Int { card.duration }
	public var dimension: VideoInfo.Dimension? { card.dimension }
	public var owner: VideoInfo.VideoOwner { card.owner }
	public var stat: VideoInfo.VideoStat { card.stat }
	public var mobileCoverURL: String? { card.mobileCoverURL }

	private struct NestedRcmdReason: Decodable {
		let content: String?
	}

	public enum ExtraCodingKeys: String, CodingKey {
		case rcmdReason = "rcmd_reason"
		case achievement
	}

	public init(
		card: VideoCard,
		rcmdReason: String? = nil,
		achievement: String? = nil
	) {
		self.card = card
		self.rcmdReason = Self.cleanedText(rcmdReason)
		self.achievement = Self.cleanedText(achievement)
	}

	public init(from decoder: any Decoder) throws {
		card = try VideoCard(from: decoder)
		let extra = try decoder.container(keyedBy: ExtraCodingKeys.self)
		if let plainReason = try? extra.decodeIfPresent(String.self, forKey: .rcmdReason) {
			rcmdReason = Self.cleanedText(plainReason)
		} else if let nestedReason = try? extra.decodeIfPresent(NestedRcmdReason.self, forKey: .rcmdReason) {
			rcmdReason = Self.cleanedText(nestedReason.content)
		} else {
			rcmdReason = nil
		}
		let rawAchievement = try? extra.decodeIfPresent(String.self, forKey: .achievement)
		achievement = Self.cleanedText(rawAchievement)
	}

	private static func cleanedText(_ value: String?) -> String? {
		guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !trimmed.isEmpty else {
			return nil
		}
		return trimmed
	}
}

public struct PopularSeriesDetailResult: Decodable, Sendable {
	public let config: PopularSeriesConfig?
	public let reminder: String?
	public let list: [CuratedVideoItem]

	enum CodingKeys: String, CodingKey {
		case config, reminder, list
	}

	public init(
		config: PopularSeriesConfig? = nil,
		reminder: String? = nil,
		list: [CuratedVideoItem]
	) {
		self.config = config
		self.reminder = reminder
		self.list = list
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		config = try? container.decodeIfPresent(PopularSeriesConfig.self, forKey: .config)
		reminder = try? container.decodeIfPresent(String.self, forKey: .reminder)
		list = (try? container.decodeIfPresent([CuratedVideoItem].self, forKey: .list)) ?? []
	}
}

public struct MustWatchClassicsResult: Decodable, Sendable {
	public let title: String?
	public let mediaId: Int?
	public let explain: String?
	public let list: [CuratedVideoItem]

	enum CodingKeys: String, CodingKey {
		case title
		case mediaId = "media_id"
		case explain
		case list
	}

	public init(
		title: String? = nil,
		mediaId: Int? = nil,
		explain: String? = nil,
		list: [CuratedVideoItem]
	) {
		self.title = title
		self.mediaId = mediaId
		self.explain = explain
		self.list = list
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		title = try? container.decodeIfPresent(String.self, forKey: .title)
		mediaId = try? container.decodeIfPresent(Int.self, forKey: .mediaId)
		explain = try? container.decodeIfPresent(String.self, forKey: .explain)
		list = (try? container.decodeIfPresent([CuratedVideoItem].self, forKey: .list)) ?? []
	}
}

// MARK: - API Extensions

extension PGCAPI {
	public static func getTimeline(
		types: Int = 1,
		before: Int = 6,
		after: Int = 6
	) async throws(BiliError) -> [PGCTimelineDay] {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/pgc/web/timeline",
				params: [
					"types": String(types),
					"before": String(before),
					"after": String(after),
				],
				signType: .none
			),
			type: [PGCTimelineDay].self
		)
	}
}

extension HomeAPI {
	public static func getWeeklySeriesList() async throws(BiliError) -> PopularSeriesListResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/web-interface/popular/series/list"
			),
			type: PopularSeriesListResult.self
		)
	}

	public static func getWeeklySeriesDetail(number: Int) async throws(BiliError) -> PopularSeriesDetailResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/web-interface/popular/series/one",
				params: [
					"number": String(number),
				]
			),
			type: PopularSeriesDetailResult.self
		)
	}

	public static func getMustWatchClassics() async throws(BiliError) -> MustWatchClassicsResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/web-interface/popular/precious",
				params: [
					"page_size": "100",
					"page": "1",
				]
			),
			type: MustWatchClassicsResult.self
		)
	}
}

// MARK: - Bangumi Episode Jump Request

@MainActor
public final class BangumiEpisodeJumpRequest {
	public static let shared = BangumiEpisodeJumpRequest()

	private var pending: (seasonId: Int, episodeId: Int)?

	public init() {}

	public func request(seasonId: Int, episodeId: Int) {
		guard seasonId > 0, episodeId > 0 else {
			pending = nil
			return
		}
		pending = (seasonId: seasonId, episodeId: episodeId)
	}

	public func peekPreferredEpisodeId(forSeasonId seasonId: Int) -> Int? {
		guard let pending, pending.seasonId == seasonId else { return nil }
		return pending.episodeId
	}

	public func consumePreferredEpisodeId(forSeasonId seasonId: Int) -> Int? {
		guard let pending, pending.seasonId == seasonId else { return nil }
		self.pending = nil
		return pending.episodeId
	}

	public func clear() {
		pending = nil
	}
}

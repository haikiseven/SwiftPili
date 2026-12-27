import CoreGraphics
import Foundation

// MARK: - Video

public struct VideoInfo: Decodable, Sendable {
	public let aid: Int
	public let bvid: String
	public let cid: Int
	public let title: String
	public let desc: String
	public let pic: String
	public let duration: Int
	public let pubdate: Int
	public let copyright: Int?
	public let dimension: Dimension?
	public let owner: VideoOwner
	public var stat: VideoStat
	public let pages: [VideoPage]?
	public let staff: [StaffMember]?
	public let ugcSeason: UGCSeason?
	public let descV2: [DescV2Node]?
	public let descLinks: [String: URL]
	public let rights: Rights?

	public var isInteractiveVideo: Bool { rights?.isSteinGate == 1 }

	enum CodingKeys: String, CodingKey {
		case aid, bvid, cid, title, desc, pic, duration, pubdate
		case copyright, dimension, owner, stat, pages, staff
		case ugcSeason = "ugc_season"
		case descV2 = "desc_v2"
		case rights
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		aid = try container.decode(Int.self, forKey: .aid)
		bvid = try container.decode(String.self, forKey: .bvid)
		cid = try container.decode(Int.self, forKey: .cid)
		title = try container.decode(String.self, forKey: .title)
		desc = try container.decode(String.self, forKey: .desc)
		pic = try container.decode(String.self, forKey: .pic)
		duration = try container.decode(Int.self, forKey: .duration)
		pubdate = try container.decode(Int.self, forKey: .pubdate)
		copyright = try container.decodeIfPresent(Int.self, forKey: .copyright)
		dimension = try container.decodeIfPresent(Dimension.self, forKey: .dimension)
		owner = try container.decode(VideoOwner.self, forKey: .owner)
		stat = try container.decode(VideoStat.self, forKey: .stat)
		pages = try container.decodeIfPresent([VideoPage].self, forKey: .pages)
		staff = (try? container.decodeIfPresent([StaffMember].self, forKey: .staff)) ?? nil
		ugcSeason = (try? container.decodeIfPresent(UGCSeason.self, forKey: .ugcSeason)) ?? nil
		descV2 = try container.decodeIfPresent([DescV2Node].self, forKey: .descV2)
		descLinks = Self.prepareDescLinks(desc: desc, descV2: descV2)
		rights = (try? container.decodeIfPresent(Rights.self, forKey: .rights)) ?? nil
	}

	public struct Rights: Decodable, Sendable, Equatable {
		public let isSteinGate: Int?

		enum CodingKeys: String, CodingKey {
			case isSteinGate = "is_stein_gate"
		}
	}

	public struct DescV2Node: Decodable, Sendable {
		public let rawText: String
		public let type: Int
		public let bizId: Int?

		enum CodingKeys: String, CodingKey {
			case rawText = "raw_text"
			case type
			case bizId = "biz_id"
		}
	}

	private static let descLinkDetector: NSRegularExpression? = try? NSDataDetector(
		types: NSTextCheckingResult.CheckingType.link.rawValue
	)
	private static let descAVRegex = try? NSRegularExpression(
		pattern: #"(?<![A-Za-z0-9])([Aa][Vv]\d{1,12})(?![A-Za-z0-9])"#
	)
	private static let descCVRegex = try? NSRegularExpression(
		pattern: #"(?<![A-Za-z0-9])([Cc][Vv]\d{1,12})(?![A-Za-z0-9])"#
	)
	private static let descSSRegex = try? NSRegularExpression(
		pattern: #"(?<![A-Za-z0-9])([Ss][Ss]\d{1,12})(?![A-Za-z0-9])"#
	)
	private static let descEPRegex = try? NSRegularExpression(
		pattern: #"(?<![A-Za-z0-9])([Ee][Pp]\d{1,12})(?![A-Za-z0-9])"#
	)

	private static func prepareDescLinks(desc: String, descV2: [DescV2Node]?) -> [String: URL] {
		var out: [String: URL] = [:]
		for node in descV2 ?? [] where node.type == 2 {
			if let mid = node.bizId, mid > 0, !node.rawText.isEmpty {
				out["@\(node.rawText)"] = URL(string: "https://space.bilibili.com/\(mid)")
			}
		}
		let ns = desc as NSString
		let fullRange = NSRange(location: 0, length: ns.length)
		if let detector = Self.descLinkDetector {
			for match in detector.matches(in: desc, range: fullRange) {
				guard var url = match.url else { continue }
				var literal = ns.substring(with: match.range)
				while let last = literal.last, "。，！？；：】」》）".contains(last) {
					literal.removeLast()
				}
				guard !literal.isEmpty else { continue }
				if url.scheme?.lowercased() == "http",
				   BiliLinkHostPolicy.isBilibiliHost(url.host) || BiliLinkHostPolicy.isShortener(url.host),
				   var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
					comps.scheme = "https"
					if let upgraded = comps.url { url = upgraded }
				}
				if out[literal] == nil { out[literal] = url }
			}
		}
		for key in desc.bvIDs where out[key] == nil {
			if let bvid = BiliLinkResolver.normalizedBVID(key) {
				out[key] = URL(string: "https://www.bilibili.com/video/\(bvid)")
			}
		}
		if let descAVRegex {
			for match in descAVRegex.matches(in: desc, range: fullRange) {
				let token = ns.substring(with: match.range(at: 1))
				if out[token] == nil,
				   let aid = BiliLinkResolver.parsedAID(token, allowBareNumeric: false) {
					out[token] = URL(string: "https://www.bilibili.com/video/av\(aid)")
				}
			}
		}
		if let descCVRegex {
			for match in descCVRegex.matches(in: desc, range: fullRange) {
				let token = ns.substring(with: match.range(at: 1))
				if out[token] == nil,
				   let cvid = BiliLinkResolver.parsedPrefixedID(token, prefix: "cv") {
					out[token] = URL(string: "https://www.bilibili.com/read/cv\(cvid)")
				}
			}
		}
		if let descSSRegex {
			for match in descSSRegex.matches(in: desc, range: fullRange) {
				let token = ns.substring(with: match.range(at: 1))
				if out[token] == nil,
				   let sid = BiliLinkResolver.parsedPrefixedID(token, prefix: "ss") {
					out[token] = URL(string: "https://www.bilibili.com/bangumi/play/ss\(sid)")
				}
			}
		}
		if let descEPRegex {
			for match in descEPRegex.matches(in: desc, range: fullRange) {
				let token = ns.substring(with: match.range(at: 1))
				if out[token] == nil,
				   let epid = BiliLinkResolver.parsedPrefixedID(token, prefix: "ep") {
					out[token] = URL(string: "https://www.bilibili.com/bangumi/play/ep\(epid)")
				}
			}
		}
		for (token, url) in BiliTimestampLinkParser.timestampLinks(in: desc) where out[token] == nil {
			out[token] = url
		}
		return out
	}

	public struct Dimension: Decodable, Sendable {
		public let width: Int
		public let height: Int
		public let rotate: Int?

		public var isPortrait: Bool {
			rotate == 1 ? width > height : height > width
		}

		public var effectiveAspectRatio: CGFloat? {
			let effectiveWidth = rotate == 1 ? height : width
			let effectiveHeight = rotate == 1 ? width : height
			guard effectiveWidth > 0, effectiveHeight > 0 else { return nil }
			let ratio = CGFloat(effectiveWidth) / CGFloat(effectiveHeight)
			guard ratio.isFinite, ratio >= 0.15, ratio <= 5.0 else { return nil }
			return ratio
		}
	}

	public struct VideoOwner: Decodable, Sendable {
		public let mid: Int
		public let name: String
		public let face: String
	}

	public struct VideoStat: Decodable, Sendable {
		public var view: Int
		public var danmaku: Int
		public var reply: Int
		public var favorite: Int
		public var coin: Int
		public var share: Int
		public var like: Int
	}

	public struct VideoPage: Decodable, Sendable {
		public let cid: Int
		public let page: Int
		public let part: String
		public let duration: Int
		public let dimension: Dimension?
	}

	public struct StaffMember: Decodable, Sendable, Identifiable, Equatable {
		public let mid: Int
		public let title: String
		public let name: String
		public let face: String
		public let vip: VipInfo?
		public let official: OfficialInfo?
		public let follower: Int?

		public var id: Int { mid }

		public struct VipInfo: Decodable, Sendable, Equatable {
			public let type: Int?
			public let status: Int?
			public let label: VipLabel?

			public var isActive: Bool { status == 1 }

			public struct VipLabel: Decodable, Sendable, Equatable {
				public let text: String?
			}
		}

		public struct OfficialInfo: Decodable, Sendable, Equatable {
			public let role: Int?
			public let title: String?
			public let desc: String?
			public let type: Int?
		}

		enum CodingKeys: String, CodingKey {
			case mid, title, name, face, vip, official, follower
		}

		public init(
			mid: Int,
			title: String,
			name: String,
			face: String,
			vip: VipInfo? = nil,
			official: OfficialInfo? = nil,
			follower: Int? = nil
		) {
			self.mid = mid
			self.title = title
			self.name = name
			self.face = face
			self.vip = vip
			self.official = official
			self.follower = follower
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			mid = try container.decode(Int.self, forKey: .mid)
			title = (try? container.decode(String.self, forKey: .title)) ?? ""
			name = (try? container.decode(String.self, forKey: .name)) ?? ""
			face = (try? container.decode(String.self, forKey: .face)) ?? ""
			vip = (try? container.decodeIfPresent(VipInfo.self, forKey: .vip)) ?? nil
			official = (try? container.decodeIfPresent(OfficialInfo.self, forKey: .official)) ?? nil
			follower = (try? container.decodeIfPresent(Int.self, forKey: .follower)) ?? nil
		}
	}

	public struct UGCSeason: Decodable, Sendable, Identifiable {
		public let id: Int
		public let title: String
		public let cover: String?
		public let intro: String?
		public let epCount: Int?
		public let sections: [Section]?

		public var allEpisodes: [Episode] {
			(sections ?? []).flatMap { $0.episodes ?? [] }
		}

		public var totalEpisodeCount: Int {
			let flattened = allEpisodes.count
			if let epCount, epCount > 0 { return max(epCount, flattened) }
			return flattened
		}

		enum CodingKeys: String, CodingKey {
			case id, title, cover, intro, sections
			case epCount = "ep_count"
		}

		public struct Section: Decodable, Sendable, Identifiable {
			public let id: Int
			public let title: String
			public let episodes: [Episode]?

			enum CodingKeys: String, CodingKey {
				case id, title, episodes
			}

			public init(id: Int, title: String, episodes: [Episode]?) {
				self.id = id
				self.title = title
				self.episodes = episodes
			}

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				id = (try? container.decode(Int.self, forKey: .id)) ?? 0
				title = (try? container.decode(String.self, forKey: .title)) ?? ""
				episodes = (try? container.decodeIfPresent([Episode].self, forKey: .episodes)) ?? nil
			}
		}

		public struct Episode: Decodable, Sendable, Identifiable {
			public let id: Int
			public let aid: Int
			public let bvid: String?
			public let cid: Int
			public let title: String
			public let arc: Archive?
			public let page: VideoPage?

			public var displayTitle: String {
				let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
				if !trimmed.isEmpty { return trimmed }
				return arc?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			}

			public var durationSeconds: Int? {
				arc?.duration ?? page?.duration
			}

			public var coverURL: String? {
				arc?.pic
			}

			public var videoID: VideoID {
				if let bvid, !bvid.isEmpty { return .bvid(bvid) }
				return .aid(aid)
			}

			public struct Archive: Decodable, Sendable {
				public let pic: String?
				public let title: String?
				public let duration: Int?
				public let pubdate: Int?
				public let stat: Stat?

				public struct Stat: Decodable, Sendable {
					public let view: Int?
					public let danmaku: Int?
					public let reply: Int?
					public let favorite: Int?
					public let coin: Int?
					public let share: Int?
					public let like: Int?
				}
			}

			enum CodingKeys: String, CodingKey {
				case id, aid, bvid, cid, title, arc, page
			}

			public init(
				id: Int,
				aid: Int,
				bvid: String? = nil,
				cid: Int,
				title: String,
				arc: Archive? = nil,
				page: VideoPage? = nil
			) {
				self.id = id
				self.aid = aid
				self.bvid = bvid
				self.cid = cid
				self.title = title
				self.arc = arc
				self.page = page
			}

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				id = (try? container.decode(Int.self, forKey: .id)) ?? 0
				aid = (try? container.decode(Int.self, forKey: .aid)) ?? 0
				bvid = (try? container.decodeIfPresent(String.self, forKey: .bvid)) ?? nil
				cid = (try? container.decode(Int.self, forKey: .cid)) ?? 0
				title = (try? container.decode(String.self, forKey: .title)) ?? ""
				arc = (try? container.decodeIfPresent(Archive.self, forKey: .arc)) ?? nil
				page = (try? container.decodeIfPresent(VideoPage.self, forKey: .page)) ?? nil
			}
		}
	}
}

public struct VideoTag: Decodable, Sendable, Identifiable {
	public let tagId: Int
	public let tagName: String
	public let tagType: String?
	public let musicId: String?
	public let jumpUrl: String?

	public var id: String { tagId != 0 ? "t\(tagId)" : "m\(musicId ?? tagName)" }
	public var isMusic: Bool { tagType == "bgm" || (musicId?.isEmpty == false) }

	enum CodingKeys: String, CodingKey {
		case tagId = "tag_id"
		case tagName = "tag_name"
		case tagType = "tag_type"
		case musicId = "music_id"
		case jumpUrl = "jump_url"
	}
}

public struct OnlineTotalResult: Decodable, Sendable {
	public let total: String?
	public let count: String?
}

public struct VibrationAssetMetadata: Decodable, Sendable, Equatable {
	public let url: String?
	public let file: String?

	public var resolvedURL: String? {
		MobileCoverSelection.firstUsable(url, file)
	}

	private enum CodingKeys: String, CodingKey {
		case url
		case file
		case vibrateURL = "vibrate_url"
		case vibrationURL = "vibration_url"
		case vibrateFile = "vibrate_file"
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		url = MobileCoverSelection.firstUsable(
			try? container.decodeIfPresent(String.self, forKey: .url),
			try? container.decodeIfPresent(String.self, forKey: .vibrateURL),
			try? container.decodeIfPresent(String.self, forKey: .vibrationURL)
		)
		file = MobileCoverSelection.firstUsable(
			try? container.decodeIfPresent(String.self, forKey: .file),
			try? container.decodeIfPresent(String.self, forKey: .vibrateFile)
		)
	}
}

public struct PlayEventVibrationBox: Decodable, Sendable, Equatable {
	public let shake: VibrationAssetMetadata?
	public let vibration: VibrationAssetMetadata?

	public var resolvedURL: String? {
		MobileCoverSelection.firstUsable(shake?.resolvedURL, vibration?.resolvedURL)
	}

	private enum CodingKeys: String, CodingKey {
		case shake
		case vibration
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		shake = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .shake)) ?? nil
		vibration = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .vibration)) ?? nil
	}
}

public struct PlayerV2Info: Decodable, Sendable {
	public let lastPlayTime: Int?
	public let lastPlayCid: Int?
	public let subtitle: SubtitleBox?
	public let viewPoints: [ViewPoint]?
	public let dmMask: DanmakuMaskInfo?
	public let interaction: InteractionInfo?
	public var vibrationFileURL: String?

	public struct InteractionInfo: Decodable, Sendable, Equatable {
		public let graphVersion: Int?
		public let msg: String?
		public let mark: Int?
		public let historyNode: HistoryNode?

		public struct HistoryNode: Decodable, Sendable, Equatable {
			public let nodeId: Int?
			public let title: String?
			public let cid: Int?

			enum CodingKeys: String, CodingKey {
				case nodeId = "node_id"
				case title
				case cid
			}
		}

		enum CodingKeys: String, CodingKey {
			case graphVersion = "graph_version"
			case msg
			case mark
			case historyNode = "history_node"
		}
	}

	public struct ViewPoint: Decodable, Sendable, Equatable {
		public let from: Double?
		public let to: Double?
		public let imgURL: String?
		public let content: String?

		public init(from: Double?, to: Double?, imgURL: String?, content: String? = nil) {
			self.from = from
			self.to = to
			self.imgURL = imgURL
			self.content = content
		}

		private enum CodingKeys: String, CodingKey {
			case from
			case to
			case content
			case title
			case fromTime = "from_time"
			case toTime = "to_time"
			case imgURL = "imgUrl"
			case imgURLSnake = "img_url"
			case imageURL = "imageUrl"
			case imageURLSnake = "image_url"
		}

		public init(from decoder: Decoder) throws {
			guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
				from = nil
				to = nil
				imgURL = nil
				content = nil
				return
			}
			from = Self.decodeDouble(
				in: container,
				keys: [.from, .fromTime]
			)
			to = Self.decodeDouble(
				in: container,
				keys: [.to, .toTime]
			)
			imgURL = Self.decodeString(
				in: container,
				keys: [.imgURL, .imgURLSnake, .imageURL, .imageURLSnake]
			)
			let rawContent = Self.decodeString(
				in: container,
				keys: [.content, .title]
			)?.trimmingCharacters(in: .whitespacesAndNewlines)
			content = rawContent.flatMap { $0.isEmpty ? nil : $0 }
		}

		private static func decodeDouble(
			in container: KeyedDecodingContainer<CodingKeys>,
			keys: [CodingKeys]
		) -> Double? {
			for key in keys {
				if let value = try? container.decode(Double.self, forKey: key) {
					return value
				}
				if let value = try? container.decode(String.self, forKey: key),
				   let parsed = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
					return parsed
				}
			}
			return nil
		}

		private static func decodeString(
			in container: KeyedDecodingContainer<CodingKeys>,
			keys: [CodingKeys]
		) -> String? {
			for key in keys {
				if let value = try? container.decode(String.self, forKey: key) {
					return value
				}
			}
			return nil
		}
	}

	public struct SubtitleBox: Decodable, Sendable {
		public let subtitles: [SubtitleItem]?

		public struct SubtitleItem: Decodable, Sendable, Equatable {
			public let id: Int64?
			public let idStr: String?
			public let lan: String?
			public let lanDoc: String?
			public let subtitleUrl: String?
			public let aiType: Int?
			public let aiStatus: Int?

			public var isAIGenerated: Bool {
				(aiType ?? 0) > 0 || (lan?.hasPrefix("ai-") == true)
			}

			public var displayTitle: String {
				let trimmed = lanDoc?.trimmingCharacters(in: .whitespacesAndNewlines)
				if let trimmed, !trimmed.isEmpty {
					return trimmed
				}
				return lan ?? "?"
			}

			public var menuDisplayTitle: String {
				let base = displayTitle
				if isAIGenerated, !base.localizedCaseInsensitiveContains("AI") {
					return "\(base) (AI)"
				}
				return base
			}

			public init(
				lan: String?,
				lanDoc: String?,
				subtitleUrl: String?,
				id: Int64? = nil,
				idStr: String? = nil,
				aiType: Int? = nil,
				aiStatus: Int? = nil
			) {
				self.id = id
				self.idStr = idStr
				self.lan = lan
				self.lanDoc = lanDoc
				self.subtitleUrl = subtitleUrl
				self.aiType = aiType
				self.aiStatus = aiStatus
			}

			enum CodingKeys: String, CodingKey {
				case id
				case idStr = "id_str"
				case lan
				case lanDoc = "lan_doc"
				case subtitleUrl = "subtitle_url"
				case subtitleUrlV2 = "subtitle_url_v2"
				case aiType = "ai_type"
				case aiStatus = "ai_status"
			}

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				if let decodedID = try? container.decodeIfPresent(Int64.self, forKey: .id) {
					id = decodedID
				} else if let decodedIDString = try? container.decodeIfPresent(String.self, forKey: .id),
						  let parsedID = Int64(decodedIDString) {
					id = parsedID
				} else {
					id = nil
				}
				idStr = try? container.decodeIfPresent(String.self, forKey: .idStr)
				lan = try container.decodeIfPresent(String.self, forKey: .lan)
				lanDoc = try container.decodeIfPresent(String.self, forKey: .lanDoc)
				let primaryURL = (try? container.decodeIfPresent(String.self, forKey: .subtitleUrl))?
					.trimmingCharacters(in: .whitespacesAndNewlines)
				let fallbackURL = (try? container.decodeIfPresent(String.self, forKey: .subtitleUrlV2))?
					.trimmingCharacters(in: .whitespacesAndNewlines)
				if let primaryURL, !primaryURL.isEmpty {
					subtitleUrl = primaryURL
				} else if let fallbackURL, !fallbackURL.isEmpty {
					subtitleUrl = fallbackURL
				} else {
					subtitleUrl = nil
				}
				aiType = try? container.decodeIfPresent(Int.self, forKey: .aiType)
				aiStatus = try? container.decodeIfPresent(Int.self, forKey: .aiStatus)
			}
		}
	}

	enum CodingKeys: String, CodingKey {
		case subtitle
		case lastPlayTime = "last_play_time"
		case lastPlayCid = "last_play_cid"
		case viewPoints = "view_points"
		case dmMask = "dm_mask"
		case interaction
		case vibration
		case vibrateURL = "vibrate_url"
		case vibrationURL = "vibration_url"
		case vibrateFile = "vibrate_file"
		case shake
		case event
		case elec
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		lastPlayTime = try container.decodeIfPresent(Int.self, forKey: .lastPlayTime)
		lastPlayCid = try container.decodeIfPresent(Int.self, forKey: .lastPlayCid)
		subtitle = try container.decodeIfPresent(SubtitleBox.self, forKey: .subtitle)
		dmMask = (try? container.decodeIfPresent(DanmakuMaskInfo.self, forKey: .dmMask)) ?? nil
		interaction = (try? container.decodeIfPresent(InteractionInfo.self, forKey: .interaction)) ?? nil

		let vibrationBox = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .vibration)) ?? nil
		let vibrateURL = (try? container.decodeIfPresent(String.self, forKey: .vibrateURL)) ?? nil
		let vibrationURL = (try? container.decodeIfPresent(String.self, forKey: .vibrationURL)) ?? nil
		let vibrateFile = (try? container.decodeIfPresent(String.self, forKey: .vibrateFile)) ?? nil
		let shakeBox = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .shake)) ?? nil
		let eventBox = (try? container.decodeIfPresent(PlayEventVibrationBox.self, forKey: .event)) ?? nil
		let elecBox = (try? container.decodeIfPresent(PlayEventVibrationBox.self, forKey: .elec)) ?? nil
		let elecAsset = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .elec)) ?? nil
		vibrationFileURL = MobileCoverSelection.firstUsable(
			vibrationBox?.resolvedURL,
			vibrateURL,
			vibrationURL,
			vibrateFile,
			shakeBox?.resolvedURL,
			eventBox?.resolvedURL,
			elecBox?.resolvedURL,
			elecAsset?.resolvedURL
		)

		guard var points = try? container.nestedUnkeyedContainer(forKey: .viewPoints) else {
			viewPoints = nil
			return
		}
		var decoded: [ViewPoint] = []
		while !points.isAtEnd {
			guard let pointDecoder = try? points.superDecoder(),
				  let point = try? ViewPoint(from: pointDecoder) else {
				continue
			}
			decoded.append(point)
		}
		viewPoints = decoded
	}
}

public enum MobileCoverSelection {
	public static func firstUsable(_ candidates: String?...) -> String? {
		candidates
			.lazy
			.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
			.first { !$0.isEmpty }
	}
}

public struct VideoCard: Decodable, Sendable, Identifiable {
	public let aid: Int
	public let bvid: String
	public let title: String
	public let pic: String
	public let cover43: String?
	public let duration: Int
	public let dimension: VideoInfo.Dimension?
	public let owner: VideoInfo.VideoOwner
	public let stat: VideoInfo.VideoStat

	public var id: Int { aid }

	public var mobileCoverURL: String? { MobileCoverSelection.firstUsable(cover43) }
}

public struct PlayURLResult: Decodable, Sendable {
	public let quality: Int
	public let qualitySource: QualitySource
	public let acceptQuality: [Int]?
	public let dash: DashInfo?
	public let durl: [DurlInfo]?
	public var vibrationFileURL: String?

	public enum QualitySource: Equatable, Sendable {
		case explicit
		case dashAcceptQuality
		case dashStreamID
		case durlAcceptQuality
		case legacyDurlCompatibility
	}

	private static let legacyDurlCompatibilityQuality = 80

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let explicitQuality = try container.decodeIfPresent(Int.self, forKey: .quality)
		let acceptQuality = try container.decodeIfPresent([Int].self, forKey: .acceptQuality)
		let dash = try container.decodeIfPresent(DashInfo.self, forKey: .dash)
		let durl = try container.decodeIfPresent([DurlInfo].self, forKey: .durl)
		let clipInfo = try container.decodeIfPresent([ClipInfo].self, forKey: .clipInfo)

		let playableDashVideo = dash?.video.filter { stream in
			stream.allURLs.contains {
				!$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			}
		} ?? []
		let hasPlayableDurl = durl?.contains {
			!$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		} ?? false

		let hasPositiveExplicitQuality = explicitQuality.map { $0 > 0 } == true
		guard hasPositiveExplicitQuality
			|| !playableDashVideo.isEmpty
			|| hasPlayableDurl
		else {
			throw DecodingError.dataCorruptedError(
				forKey: .quality,
				in: container,
				debugDescription: "PlayURLResult has no playable DASH video or durl stream"
			)
		}

		let positiveAcceptQuality = (acceptQuality ?? []).filter { $0 > 0 }
		let playableDashQualityIDs = Set(
			playableDashVideo.map(\.id).filter { $0 > 0 }
		)
		let dashAcceptQuality = positiveAcceptQuality.first {
			playableDashQualityIDs.contains($0)
		}
		let qualityResolution: (quality: Int, source: QualitySource)? = {
			if let explicitQuality, explicitQuality > 0 {
				return (explicitQuality, .explicit)
			}
			if let dashAcceptQuality {
				return (dashAcceptQuality, .dashAcceptQuality)
			}
			if let dashQuality = playableDashQualityIDs.max() {
				return (dashQuality, .dashStreamID)
			}
			if hasPlayableDurl, let durlAcceptQuality = positiveAcceptQuality.first {
				return (durlAcceptQuality, .durlAcceptQuality)
			}
			guard hasPlayableDurl else { return nil }
			return (Self.legacyDurlCompatibilityQuality, .legacyDurlCompatibility)
		}()

		guard let qualityResolution else {
			throw DecodingError.dataCorruptedError(
				forKey: .quality,
				in: container,
				debugDescription: "PlayURLResult has no usable quality for its playable stream"
			)
		}

		let eventVibration = (try? container.decodeIfPresent(PlayEventVibrationBox.self, forKey: .event)) ?? nil
		let shakeVibration = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .shake)) ?? nil
		let vibrationBox = (try? container.decodeIfPresent(VibrationAssetMetadata.self, forKey: .vibration)) ?? nil
		let vibrateURL = (try? container.decodeIfPresent(String.self, forKey: .vibrateURL)) ?? nil
		let vibrationURL = (try? container.decodeIfPresent(String.self, forKey: .vibrationURL)) ?? nil

		self.quality = qualityResolution.quality
		self.qualitySource = qualityResolution.source
		self.acceptQuality = acceptQuality
		self.dash = dash
		self.durl = durl
		self.clipInfo = clipInfo
		self.vibrationFileURL = MobileCoverSelection.firstUsable(
			eventVibration?.resolvedURL,
			shakeVibration?.resolvedURL,
			vibrationBox?.resolvedURL,
			vibrateURL,
			vibrationURL
		)
	}

	public struct DashInfo: Decodable, Sendable {
		public let duration: Int?
		public let video: [DashStream]
		public let audio: [DashStream]?
		public let flac: FlacInfo?

		public struct DashStream: Decodable, Sendable {
			public let id: Int
			public let baseUrl: String
			public let backupUrl: [String]?
			public let bandwidth: Int
			public let codecs: String
			public let mimeType: String

			public var allURLs: [String] {
				[baseUrl] + (backupUrl ?? [])
			}

			enum CodingKeys: String, CodingKey {
				case id, bandwidth, codecs
				case baseUrl = "base_url"
				case backupUrl = "backup_url"
				case mimeType = "mime_type"
			}
		}
	}

	public struct DurlInfo: Decodable, Sendable {
		public let url: String
		public let length: Int
		public let size: Int
		public let order: Int
	}

	public let clipInfo: [ClipInfo]?

	public struct ClipInfo: Decodable, Sendable {
		public let clipType: String?
		public let start: Int?
		public let end: Int?

		enum CodingKeys: String, CodingKey {
			case start, end
			case clipType = "clip_type"
		}
	}

	enum CodingKeys: String, CodingKey {
		case quality
		case acceptQuality = "accept_quality"
		case dash
		case durl
		case clipInfo = "clip_info"
		case event
		case shake
		case vibration
		case vibrateURL = "vibrate_url"
		case vibrationURL = "vibration_url"
	}
}

// MARK: - Live

public struct LiveAnchorInfo: Decodable, Sendable {
	public let uid: Int
	public let uname: String
	public let face: String

	private enum RootKeys: String, CodingKey { case info }
	private enum InfoKeys: String, CodingKey { case uid, uname, face }

	public init(from decoder: Decoder) throws {
		let root = try decoder.container(keyedBy: RootKeys.self)
		let info = try root.nestedContainer(keyedBy: InfoKeys.self, forKey: .info)
		uid = (try? info.decode(Int.self, forKey: .uid)) ?? 0
		uname = (try? info.decode(String.self, forKey: .uname)) ?? ""
		face = (try? info.decode(String.self, forKey: .face)) ?? ""
	}
}

public struct LiveRoomInfo: Decodable, Sendable {
	public let roomId: Int
	public let uid: Int
	public let title: String
	public let liveStatus: Int
	public let areaName: String
	public let parentAreaName: String
	public let keyframe: String
	public let online: Int
	public let userCover: String
	public let isPortrait: Bool

	enum CodingKeys: String, CodingKey {
		case uid, title, online, keyframe
		case roomId = "room_id"
		case liveStatus = "live_status"
		case areaName = "area_name"
		case parentAreaName = "parent_area_name"
		case userCover = "user_cover"
		case isPortrait = "is_portrait"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		roomId = (try? container.decode(Int.self, forKey: .roomId)) ?? 0
		uid = (try? container.decode(Int.self, forKey: .uid)) ?? 0
		title = (try? container.decode(String.self, forKey: .title)) ?? ""
		liveStatus = (try? container.decode(Int.self, forKey: .liveStatus)) ?? 0
		areaName = (try? container.decode(String.self, forKey: .areaName)) ?? ""
		parentAreaName = (try? container.decode(String.self, forKey: .parentAreaName)) ?? ""
		keyframe = (try? container.decode(String.self, forKey: .keyframe)) ?? ""
		online = (try? container.decode(Int.self, forKey: .online)) ?? 0
		userCover = (try? container.decode(String.self, forKey: .userCover)) ?? ""
		isPortrait = (try? container.decode(Bool.self, forKey: .isPortrait)) ?? false
	}

	public func coverURL(for context: LiveCoverContext) -> String? {
		LiveCoverPolicy.select(
			context: context,
			liveStatus: liveStatus,
			candidates: .init(keyframe: keyframe, userCover: userCover)
		).url
	}
}

public struct LivePlayInfo: Decodable, Sendable {
	public let playurlInfo: PlayurlInfo?
	public let liveStatus: Int?
	public let isPortrait: Bool?

	public struct PlayurlInfo: Decodable, Sendable {
		public let playurl: Playurl?

		public struct Playurl: Decodable, Sendable {
			public let stream: [StreamInfo]?
			public let gQnDesc: [QnDesc]?

			public struct QnDesc: Decodable, Sendable {
				public let qn: Int
				public let desc: String

				enum CodingKeys: String, CodingKey {
					case qn, desc
				}
			}

			enum CodingKeys: String, CodingKey {
				case stream
				case gQnDesc = "g_qn_desc"
			}

			public struct StreamInfo: Decodable, Sendable {
				public let protocolName: String
				public let format: [FormatInfo]

				public struct FormatInfo: Decodable, Sendable {
					public let formatName: String
					public let codec: [CodecInfo]

					public struct CodecInfo: Decodable, Sendable {
						public let codecName: String
						public let currentQn: Int?
						public let acceptQn: [Int]?
						public let baseUrl: String
						public let urlInfo: [URLInfo]?

						public struct URLInfo: Decodable, Sendable {
							public let host: String
							public let extra: String
						}

						enum CodingKeys: String, CodingKey {
							case codecName = "codec_name"
							case currentQn = "current_qn"
							case acceptQn = "accept_qn"
							case baseUrl = "base_url"
							case urlInfo = "url_info"
						}
					}

					enum CodingKeys: String, CodingKey {
						case formatName = "format_name"
						case codec
					}
				}

				enum CodingKeys: String, CodingKey {
					case protocolName = "protocol_name"
					case format
				}
			}
		}
	}

	enum CodingKeys: String, CodingKey {
		case playurlInfo = "playurl_info"
		case liveStatus = "live_status"
		case isPortrait = "is_portrait"
	}

	public var hasPlayableStream: Bool {
		guard let streams = playurlInfo?.playurl?.stream, !streams.isEmpty else {
			return false
		}
		return streams.contains { stream in
			stream.format.contains { format in
				format.codec.contains { codec in
					!(codec.urlInfo ?? []).isEmpty || !codec.baseUrl.isEmpty
				}
			}
		}
	}
}

public struct DanmuInfo: Decodable, Sendable {
	public let token: String
	public let hostList: [HostInfo]?

	public struct HostInfo: Decodable, Sendable {
		public let host: String
		public let port: Int
		public let wssPort: Int
		public let wsPort: Int

		enum CodingKeys: String, CodingKey {
			case host, port
			case wssPort = "wss_port"
			case wsPort = "ws_port"
		}
	}

	enum CodingKeys: String, CodingKey {
		case token
		case hostList = "host_list"
	}
}

public struct SendLiveDanmakuResult: Decodable, Sendable {
	public let modeInfo: ModeInfo?

	public struct ModeInfo: Decodable, Sendable {
		public let extra: String?
	}

	enum CodingKeys: String, CodingKey {
		case modeInfo = "mode_info"
	}
}

public struct LiveListResult: Sendable {
	public let list: [LiveCard]?
	public let hasMore: Int?

	public struct LiveCard: Decodable, Sendable, Identifiable {
		public let roomid: Int
		public let uid: Int?
		public let title: String
		public let uname: String
		public let face: String
		public let cover: String?
		public let userCover: String?
		public let coverFromUser: String?
		public let systemCover: String?
		public let keyframe: String?
		public let areaName: String?
		public let online: Int?
		public let watchedShow: WatchedShow?
		public let liveStatus: Int?

		public var id: Int { roomid }

		public var coverCandidates: LiveCoverPolicy.Candidates {
			.init(
				keyframe: keyframe,
				userCover: userCover,
				cover: cover,
				coverFromUser: coverFromUser,
				systemCover: systemCover,
				face: face
			)
		}

		public var displayCover: String {
			LiveCoverPolicy.select(
				context: .gridCard,
				liveStatus: liveStatus,
				candidates: coverCandidates
			).url ?? ""
		}
		public var displayOnline: String {
			watchedShow?.textLarge ?? watchedShow?.textSmall
				?? (online.map { FormatUtils.viewCount($0) } ?? "")
		}

		public struct WatchedShow: Decodable, Sendable {
			public let textLarge: String?
			public let textSmall: String?

			enum CodingKeys: String, CodingKey {
				case textLarge = "text_large"
				case textSmall = "text_small"
			}
		}

		enum CodingKeys: String, CodingKey {
			case roomid, uid, title, uname, face, cover, online, keyframe
			case areaName = "area_name"
			case watchedShow = "watched_show"
			case appId = "id"
			case userCover = "user_cover"
			case coverFromUser = "cover_from_user"
			case systemCover = "system_cover"
			case liveStatus = "live_status"
			case areaV2Name = "area_v2_name"
		}

		public init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			if let rid = try? container.decode(Int.self, forKey: .roomid) {
				roomid = rid
			} else {
				roomid = try container.decode(Int.self, forKey: .appId)
			}
			uid = try container.decodeIfPresent(Int.self, forKey: .uid)
			title = (try? container.decode(String.self, forKey: .title)) ?? ""
			uname = (try? container.decode(String.self, forKey: .uname)) ?? ""
			face = (try? container.decode(String.self, forKey: .face)) ?? ""
			func firstString(_ keys: [CodingKeys]) -> String? {
				for key in keys {
					if let value = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil,
					   !value.isEmpty {
						return value
					}
				}
				return nil
			}
			cover = firstString([.cover])
			userCover = firstString([.userCover])
			coverFromUser = firstString([.coverFromUser])
			systemCover = firstString([.systemCover])
			keyframe = firstString([.keyframe])
			areaName = firstString([.areaName, .areaV2Name])
			online = try? container.decodeIfPresent(Int.self, forKey: .online)
			watchedShow = try? container.decodeIfPresent(WatchedShow.self, forKey: .watchedShow)
			liveStatus = try? container.decodeIfPresent(Int.self, forKey: .liveStatus)
		}
	}
}

extension LiveListResult: Decodable {
	enum CodingKeys: String, CodingKey {
		case list, cardList = "card_list"
		case hasMore = "has_more"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		hasMore = try container.decodeIfPresent(Int.self, forKey: .hasMore)

		if let webList = try? container.decodeIfPresent([LiveCard].self, forKey: .list) {
			list = webList
			return
		}

		if let cardList = try? container.decodeIfPresent([AppCardItem].self, forKey: .cardList) {
			list = cardList.compactMap { item -> LiveCard? in
				guard item.cardType == "small_card_v1",
					  let cardData = item.cardData?.smallCardV1 else { return nil }
				return cardData
			}
			return
		}

		list = nil
	}

	private struct AppCardItem: Decodable {
		let cardType: String?
		let cardData: AppCardData?

		struct AppCardData: Decodable {
			public let smallCardV1: LiveCard?

			enum CodingKeys: String, CodingKey {
				case smallCardV1 = "small_card_v1"
			}
		}

		enum CodingKeys: String, CodingKey {
			case cardType = "card_type"
			case cardData = "card_data"
		}
	}
}

public struct LiveParentArea: Sendable, Identifiable {
	public let id: Int
	public let name: String
	public let list: [LiveArea]

	public struct LiveArea: Sendable, Identifiable {
		public let id: Int
		public let parentId: Int
		public let name: String
		public let pic: String?

		public init(id: Int, parentId: Int, name: String, pic: String? = nil) {
			self.id = id
			self.parentId = parentId
			self.name = name
			let trimmedPic = pic?.trimmingCharacters(in: .whitespacesAndNewlines)
			self.pic = trimmedPic?.isEmpty == false ? trimmedPic : nil
		}
	}
}

extension LiveParentArea: Decodable {
	enum CodingKeys: String, CodingKey {
		case id, name, list
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = Self.flexibleInt(container, .id) ?? 0
		name = (try? container.decode(String.self, forKey: .name)) ?? ""
		list = (try? container.decodeIfPresent([LiveArea].self, forKey: .list)) ?? []
	}

	fileprivate static func flexibleInt<K: CodingKey>(
		_ container: KeyedDecodingContainer<K>,
		_ key: K
	) -> Int? {
		if let intValue = try? container.decode(Int.self, forKey: key) { return intValue }
		if let stringValue = try? container.decode(String.self, forKey: key) { return Int(stringValue) }
		return nil
	}
}

extension LiveParentArea.LiveArea: Decodable {
	enum CodingKeys: String, CodingKey {
		case id, name, pic
		case parentId = "parent_id"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = LiveParentArea.flexibleInt(container, .id) ?? 0
		parentId = LiveParentArea.flexibleInt(container, .parentId) ?? 0
		name = (try? container.decode(String.self, forKey: .name)) ?? ""
		let rawPic = ((try? container.decodeIfPresent(String.self, forKey: .pic)) ?? nil)?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		pic = rawPic?.isEmpty == false ? rawPic : nil
	}
}

public struct LiveFollowingResult: Decodable, Sendable {
	public let list: [LiveListResult.LiveCard]?
	public let totalPage: Int?
	public let count: Int?
}

// MARK: - Home

public struct RecommendResult: Decodable, Sendable {
	public let item: [RecommendItem]?

	public struct RecommendItem: Decodable, Sendable, Identifiable {
		public let id: Int
		public let bvid: String?
		public let title: String
		public let pic: String
		public let pic4By3: String?
		public let cover43: String?
		public let duration: Int?
		public let owner: VideoInfo.VideoOwner?
		public let stat: RecommendStat?
		public let goto: String?
		public let uri: String?
		public let roomId: Int?

		public struct RecommendStat: Decodable, Sendable {
			public let view: Int?
			public let like: Int?
			public let danmaku: Int?
		}

		public var mobileCoverURL: String? {
			MobileCoverSelection.firstUsable(pic4By3, cover43)
		}

		public var aspectRatioHint: CGFloat? {
			BiliAspectRatioURIParser.parseAspectRatio(from: uri)
		}

		enum CodingKeys: String, CodingKey {
			case id, bvid, title, pic, duration, owner, stat, cover43
			case pic4By3 = "pic_4_3"
			case goto = "goto"
			case uri
			case roomId = "room_id"
		}
	}
}

public struct PopularResult: Decodable, Sendable {
	public let list: [VideoCard]?
	public let noMore: Bool?

	enum CodingKeys: String, CodingKey {
		case list
		case noMore = "no_more"
	}
}

// MARK: - User

public struct UserInfo: Decodable, Sendable {
	public let mid: Int
	public let name: String
	public let face: String
	public let sign: String?
	public let level: Int?
	public let sex: String?
	public let vip: VipInfo?
	public let fansMedal: FansMedal?
	public let official: OfficialInfo?
	public let ipLocation: String?
	public let topPhoto: String?
	public let birthday: String?
	public let coins: Double?
	public let cardFollowing: Int?
	public let cardFollowers: Int?
	public let cardLikes: Int?
	public let liveRoom: LiveRoom?
	public let isBanned: Bool
	public let notice: String?

	private struct SysNotice: Decodable { let content: String? }

	public struct LiveRoom: Decodable, Sendable, Equatable {
		public let roomStatus: Int?
		public let liveStatus: Int?
		public let roomid: Int?
		public let title: String?
		public let cover: String?

		public var isLive: Bool { liveStatus == 1 }
		public var activeRoomId: Int? {
			guard let roomid, roomid > 0 else { return nil }
			return roomid
		}
	}

	public struct VipInfo: Decodable, Sendable {
		public let status: Int
		public let type: Int
		public let label: VipLabel?

		public struct VipLabel: Decodable, Sendable {
			public let text: String?
		}
	}

	public struct FansMedal: Decodable, Sendable {
		public let show: Bool?
		public let wear: Bool?
		public let medal: Medal?

		public struct Medal: Decodable, Sendable {
			public let uid: Int?
			public let targetId: Int?
			public let medalName: String?
			public let level: Int?
			public let color: Int?
			public let colorStart: Int?
			public let colorEnd: Int?
			public let colorBorder: Int?

			enum CodingKeys: String, CodingKey {
				case uid, level, color
				case targetId = "target_id"
				case medalName = "medal_name"
				case colorStart = "color_start"
				case colorEnd = "color_end"
				case colorBorder = "color_border"
			}
		}
	}

	public struct OfficialInfo: Decodable, Sendable {
		public let role: Int?
		public let title: String?
		public let desc: String?
		public let type: Int?

		public var verificationTier: OfficialVerificationTier? {
			if let type {
				switch type {
				case 0: return .personal
				case 1: return .organization
				default: if (role ?? 0) <= 0 { return nil }
				}
			}
			switch role ?? 0 {
			case 1, 2, 7, 9: return .personal
			case 3, 4, 5, 6: return .organization
			case let value where value > 0: return .personal
			default: return nil
			}
		}

		public var displayTitle: String? {
			for candidate in [title, desc] {
				if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
				   !trimmed.isEmpty {
					return trimmed
				}
			}
			return nil
		}
	}

	enum CodingKeys: String, CodingKey {
		case mid, name, face, sign, level, sex, vip, official, birthday, coins
		case fansMedal = "fans_medal"
		case ipLocation = "ip_location"
		case topPhoto = "top_photo"
		case liveRoom = "live_room"
		case silence
		case sysNotice = "sys_notice"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		mid = try container.decode(Int.self, forKey: .mid)
		name = try container.decode(String.self, forKey: .name)
		face = try container.decode(String.self, forKey: .face)
		sign = (try? container.decodeIfPresent(String.self, forKey: .sign)) ?? nil
		level = (try? container.decodeIfPresent(Int.self, forKey: .level)) ?? nil
		sex = (try? container.decodeIfPresent(String.self, forKey: .sex)) ?? nil
		vip = (try? container.decodeIfPresent(VipInfo.self, forKey: .vip)) ?? nil
		fansMedal = (try? container.decodeIfPresent(FansMedal.self, forKey: .fansMedal)) ?? nil
		official = (try? container.decodeIfPresent(OfficialInfo.self, forKey: .official)) ?? nil
		ipLocation = (try? container.decodeIfPresent(String.self, forKey: .ipLocation)) ?? nil
		topPhoto = (try? container.decodeIfPresent(String.self, forKey: .topPhoto)) ?? nil
		birthday = Self.decodeBirthday(container)
		if let value = try? container.decodeIfPresent(Double.self, forKey: .coins) {
			coins = value
		} else if let text = try? container.decodeIfPresent(String.self, forKey: .coins) {
			coins = Double(text)
		} else {
			coins = nil
		}
		cardFollowing = nil
		cardFollowers = nil
		cardLikes = nil
		liveRoom = (try? container.decodeIfPresent(LiveRoom.self, forKey: .liveRoom)) ?? nil
		isBanned = ((try? container.decodeIfPresent(Int.self, forKey: .silence)) ?? nil) == 1
		let text = ((try? container.decodeIfPresent(SysNotice.self, forKey: .sysNotice)) ?? nil)?.content?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		notice = text?.isEmpty == false ? text : nil
	}

	private static func decodeBirthday(_ container: KeyedDecodingContainer<CodingKeys>) -> String? {
		if let text = try? container.decodeIfPresent(String.self, forKey: .birthday) {
			return text
		}
		guard let seconds = try? container.decodeIfPresent(Int.self, forKey: .birthday),
			  seconds != 0 else { return nil }
		let formatter = DateFormatter()
		formatter.dateFormat = "MM-dd"
		formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
		return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
	}
}

public struct UserCardSpace: Decodable, Sendable {
	public let lImg: String?

	enum CodingKeys: String, CodingKey { case lImg = "l_img" }
}

public struct UserCardLevelInfo: Decodable, Sendable {
	public let currentLevel: Int?

	enum CodingKeys: String, CodingKey { case currentLevel = "current_level" }
}

public struct UserCardPayload: Decodable, Sendable {
	public let mid: Int
	public let name: String
	public let face: String
	public let sign: String?
	public let sex: String?
	public let birthday: String?
	public let level: Int?
	public let vip: UserInfo.VipInfo?
	public let official: UserInfo.OfficialInfo?
	public let fans: Int?
	public let friend: Int?
	public let isBanned: Bool

	enum CodingKeys: String, CodingKey {
		case mid, name, face, sign, sex, birthday, vip, fans, friend, spacesta
		case levelInfo = "level_info"
		case official = "Official"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		if let number = try? container.decode(Int.self, forKey: .mid) {
			mid = number
		} else {
			let text = try container.decode(String.self, forKey: .mid)
			guard let number = Int(text) else {
				throw DecodingError.dataCorruptedError(
					forKey: .mid, in: container, debugDescription: "mid is not numeric: \(text)"
				)
			}
			mid = number
		}
		name = try container.decode(String.self, forKey: .name)
		face = try container.decode(String.self, forKey: .face)
		sign = (try? container.decodeIfPresent(String.self, forKey: .sign)) ?? nil
		sex = (try? container.decodeIfPresent(String.self, forKey: .sex)) ?? nil
		birthday = (try? container.decodeIfPresent(String.self, forKey: .birthday)) ?? nil
		level = ((try? container.decodeIfPresent(UserCardLevelInfo.self, forKey: .levelInfo)) ?? nil)?.currentLevel
		vip = (try? container.decodeIfPresent(UserInfo.VipInfo.self, forKey: .vip)) ?? nil
		official = (try? container.decodeIfPresent(UserInfo.OfficialInfo.self, forKey: .official)) ?? nil
		fans = (try? container.decodeIfPresent(Int.self, forKey: .fans)) ?? nil
		friend = (try? container.decodeIfPresent(Int.self, forKey: .friend)) ?? nil
		isBanned = (((try? container.decodeIfPresent(Int.self, forKey: .spacesta)) ?? nil) ?? 0) < 0
	}
}

public struct UserCardResult: Decodable, Sendable {
	public let card: UserCardPayload
	public let space: UserCardSpace?
	public let follower: Int?
	public let likeNum: Int?

	enum CodingKeys: String, CodingKey {
		case card, space, follower
		case likeNum = "like_num"
	}
}

extension UserInfo {
	public init(card result: UserCardResult) {
		let card = result.card
		mid = card.mid
		name = card.name
		face = card.face
		sign = card.sign
		level = card.level
		sex = card.sex
		vip = card.vip
		fansMedal = nil
		official = card.official
		ipLocation = nil
		topPhoto = result.space?.lImg
		birthday = card.birthday
		coins = nil
		cardFollowing = card.friend
		cardFollowers = result.follower ?? card.fans
		cardLikes = result.likeNum
		liveRoom = nil
		isBanned = card.isBanned
		notice = nil
	}
}

public struct HistoryResult: Decodable, Sendable {
	public let list: [HistoryItem]?
	public let cursor: HistoryCursor?

	public struct HistoryItem: Decodable, Sendable, Identifiable {
		public struct HistoryEntry: Decodable, Sendable {
			public let oid: Int?
			public let epid: Int?
			public let cid: Int?
			public let bvid: String?
			public let business: String?
		}

		public let kid: Int
		public let title: String
		public let cover: String
		public let authorName: String
		public let authorMid: Int
		public let viewAt: Int
		public let progress: Int
		public let duration: Int
		public let badge: String?
		public let uri: String?
		public let history: HistoryEntry?
		public let covers: [String]?
		public let showTitle: String?

		public var id: String { "\(historyBusiness):\(kid):\(history?.epid ?? history?.cid ?? 0)" }

		public var coverURL: String {
			if !cover.isEmpty { return cover }
			return covers?.first(where: { !$0.isEmpty }) ?? ""
		}

		public var attribution: String { kind == .bangumi ? showTitle ?? authorName : authorName }

		public var bvid: String? {
			guard let value = history?.bvid, !value.isEmpty else { return nil }
			return value
		}

		public var historyBusiness: String {
			let value = history?.business?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			return value.isEmpty ? "archive" : value
		}

		public var kind: HistoryItemKind {
			HistoryItemKind.from(business: historyBusiness)
		}

		public var isWatched: Bool {
			if progress == -1 { return true }
			guard duration > 0, progress > 0 else { return false }
			return duration > 5 ? progress >= duration - 5 : progress >= duration
		}

		enum CodingKeys: String, CodingKey {
			case kid, title, cover, covers, progress, duration, badge, uri, history
			case authorName = "author_name"
			case authorMid = "author_mid"
			case viewAt = "view_at"
			case showTitle = "show_title"
		}

		public init(from decoder: any Decoder) throws {
			let fields = try decoder.container(keyedBy: CodingKeys.self)
			kid = try fields.decode(Int.self, forKey: .kid)
			title = try fields.decode(String.self, forKey: .title)
			cover = try fields.decodeIfPresent(String.self, forKey: .cover) ?? ""
			covers = try fields.decodeIfPresent([String].self, forKey: .covers)
			authorName = try fields.decodeIfPresent(String.self, forKey: .authorName) ?? ""
			authorMid = try fields.decodeIfPresent(Int.self, forKey: .authorMid) ?? 0
			viewAt = try fields.decodeIfPresent(Int.self, forKey: .viewAt) ?? 0
			progress = try fields.decodeIfPresent(Int.self, forKey: .progress) ?? 0
			duration = try fields.decodeIfPresent(Int.self, forKey: .duration) ?? 0
			badge = try fields.decodeIfPresent(String.self, forKey: .badge)
			uri = try fields.decodeIfPresent(String.self, forKey: .uri)
			history = try fields.decodeIfPresent(HistoryEntry.self, forKey: .history)
			showTitle = try fields.decodeIfPresent(String.self, forKey: .showTitle)
		}
	}

	public struct HistoryCursor: Decodable, Hashable, Sendable {
		public static let initial = Self(max: 0, viewAt: 0, business: nil)

		public let max: Int
		public let viewAt: Int
		public let business: String?

		enum CodingKeys: String, CodingKey {
			case max, business
			case viewAt = "view_at"
		}
	}
}

public struct FollowingResult: Decodable, Sendable {
	public let list: [FollowingItem]?
	public let total: Int?

	public struct FollowingItem: Decodable, Sendable, Identifiable {
		public let mid: Int
		public let uname: String
		public let face: String
		public let sign: String?
		public let attribute: Int?

		public var id: Int { mid }
	}
}

public struct WatchLaterResult: Decodable, Sendable {
	public let list: [WatchLaterItem]?
	public let count: Int?

	public struct WatchLaterItem: Decodable, Sendable, Identifiable {
		public let aid: Int
		public let bvid: String?
		public let title: String
		public let pic: String
		public let duration: Int?
		public let dimension: VideoInfo.Dimension?
		public let owner: VideoInfo.VideoOwner?
		public let stat: VideoInfo.VideoStat?
		public let progress: Int?
		public let state: Int?

		public var id: Int { aid }

		public var isWatched: Bool {
			guard let progress else { return false }
			if progress == -1 { return true }
			guard let duration, duration > 0, progress > 0 else { return false }
			return duration > 5 ? progress >= duration - 5 : progress >= duration
		}

		public var watchProgressFraction: Double? {
			guard let progress, progress != 0, let duration, duration > 0 else { return nil }
			return FormatUtils.historyProgressFraction(progress: progress, duration: duration)
		}

		public var isUnavailable: Bool {
			if let state, state < 0 { return true }
			return false
		}
	}
}

public struct FavoriteFolderResult: Decodable, Sendable {
	public let list: [FavoriteFolder]?
	public let count: Int?
	public let hasMore: Bool?

	public struct FavoriteFolder: Decodable, Sendable, Identifiable {
		public let id: Int
		public let title: String
		public let mediaCount: Int?
		public let attr: Int?
		public let mid: Int?
		public let cover: String?
		public let upper: FavoriteContentResult.FavoriteMedia.Upper?
		public let type: Int?
		public let intro: String?

		public init(
			id: Int,
			title: String,
			mediaCount: Int? = nil,
			attr: Int? = nil,
			mid: Int? = nil,
			cover: String? = nil,
			upper: FavoriteContentResult.FavoriteMedia.Upper? = nil,
			type: Int? = nil,
			intro: String? = nil
		) {
			self.id = id
			self.title = title
			self.mediaCount = mediaCount
			self.attr = attr
			self.mid = mid
			self.cover = cover
			self.upper = upper
			self.type = type
			self.intro = intro
		}

		public var isPrivate: Bool {
			((attr ?? 0) & 1) == 1
		}

		public var isDefault: Bool {
			guard let attr else { return false }
			return ((attr >> 1) & 1) == 0
		}

		public var isCollectedSeason: Bool {
			type == 21
		}

		enum CodingKeys: String, CodingKey {
			case id, title, attr, mid, cover, upper, type, intro
			case mediaCount = "media_count"
		}
	}

	enum CodingKeys: String, CodingKey {
		case list, count
		case hasMore = "has_more"
	}
}

public struct FavoriteResourceBrief: Decodable, Sendable, Identifiable, Equatable, Hashable {
	public let id: Int
	public let type: Int
	public let bvid: String?

	public var resourceKey: String { "\(type):\(id)" }
	public var isVideo: Bool { type == 2 && id > 0 }

	public init(id: Int, type: Int = 2, bvid: String? = nil) {
		self.id = id
		self.type = type
		self.bvid = bvid?.isEmpty == false ? bvid : nil
	}

	private enum CodingKeys: String, CodingKey {
		case id, type, bvid
		case bvId = "bv_id"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(Int.self, forKey: .id)
		type = try container.decodeIfPresent(Int.self, forKey: .type) ?? 2
		let primaryBvid = (try? container.decodeIfPresent(String.self, forKey: .bvid))?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		let alternateBvid = (try? container.decodeIfPresent(String.self, forKey: .bvId))?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		if let primaryBvid, !primaryBvid.isEmpty {
			bvid = primaryBvid
		} else if let alternateBvid, !alternateBvid.isEmpty {
			bvid = alternateBvid
		} else {
			bvid = nil
		}
	}
}

public struct FavoriteFolderCreateResponse: Decodable, Sendable {
	public let id: Int?
	public let fid: Int?
	public let title: String?
	public let mediaCount: Int?
	public let attr: Int?
	public let mid: Int?
	public let cover: String?
	public let upper: FavoriteContentResult.FavoriteMedia.Upper?
	public let type: Int?
	public let intro: String?

	enum CodingKeys: String, CodingKey {
		case id, fid, title, attr, mid, cover, upper, type, intro
		case mediaCount = "media_count"
	}

	public func resolvedFolder(
		fallbackTitle: String,
		fallbackIntro: String,
		fallbackIsPrivate: Bool
	) -> FavoriteFolderResult.FavoriteFolder? {
		guard let id, id > 0 else { return nil }
		let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
		let resolvedTitle = (trimmedTitle?.isEmpty == false ? trimmedTitle : nil) ?? fallbackTitle
		let resolvedAttr = attr ?? (fallbackIsPrivate ? 23 : 22)
		return FavoriteFolderResult.FavoriteFolder(
			id: id,
			title: resolvedTitle,
			mediaCount: mediaCount ?? 0,
			attr: resolvedAttr,
			mid: mid ?? upper?.mid,
			cover: cover,
			upper: upper,
			type: type,
			intro: intro ?? fallbackIntro
		)
	}
}

public struct FavoritePartitionCount: Decodable, Sendable, Identifiable, Equatable {
	public let tid: Int
	public let name: String
	public let count: Int
	public var id: Int { tid }
}

public struct FavoriteContentResult: Decodable, Sendable {
	public let info: FolderInfo?
	public let medias: [FavoriteMedia]?
	public let hasMore: Bool?

	public struct FolderInfo: Decodable, Sendable {
		public let id: Int?
		public let mid: Int?
		public let attr: Int?
		public let title: String?
		public let mediaCount: Int?
		public let intro: String?

		enum CodingKeys: String, CodingKey {
			case id, mid, attr, title, intro
			case mediaCount = "media_count"
		}
	}

	public struct FavoriteMedia: Decodable, Sendable, Identifiable {
		public let id: Int
		public let type: Int?
		public let attr: Int?
		public let title: String
		public let cover: String?
		public let intro: String?
		public let page: Int?
		public let duration: Int?
		public let dimension: VideoInfo.Dimension?
		public let upper: Upper?
		public let cntInfo: CntInfo?
		public let bvid: String?

		public var resourceKey: String { "\(type ?? -1):\(id)" }
		public var isVideo: Bool { type == 2 && id > 0 }
		public var isPlayableVideo: Bool { isVideo && (attr == nil || attr == 0 || attr == 16) }

		public struct Upper: Decodable, Sendable {
			public let mid: Int?
			public let name: String?
			public let face: String?
		}

		public struct CntInfo: Decodable, Sendable {
			public let collect: Int?
			public let play: Int?
			public let danmaku: Int?

			enum CodingKeys: String, CodingKey {
				case collect, play, danmaku
			}
		}

		enum CodingKeys: String, CodingKey {
			case id, type, attr, title, cover, intro, page, duration, dimension, upper, bvid
			case cntInfo = "cnt_info"
		}
	}

	enum CodingKeys: String, CodingKey {
		case info, medias
		case hasMore = "has_more"
	}
}

public struct UserStatResult: Decodable, Sendable {
	public let following: Int?
	public let follower: Int?
	public let dynamicCount: Int?

	enum CodingKeys: String, CodingKey {
		case following, follower
		case dynamicCount = "dynamic_count"
	}
}

public struct EmptyResult: Decodable, Sendable {}

public struct RelationResult: Decodable, Sendable {
	public let attribute: Int?
	public var isFollowing: Bool { [1, 2, 6].contains(attribute ?? 0) }
	public var isBlocked: Bool { attribute == 128 }
}

public struct BlacklistResult: Decodable, Sendable {
	public let list: [BlockedUser]?
	public let total: Int?

	public struct BlockedUser: Decodable, Sendable, Identifiable {
		public let mid: Int
		public let uname: String?
		public let face: String?
		public let sign: String?
		public let mtime: Int?

		public var id: Int { mid }
	}
}

// MARK: - Search

private enum SearchHTMLText {
	static func stripAndDecode(_ raw: String) -> String {
		guard raw.contains("<") || raw.contains("&") else { return raw }
		let stripped: String
		if raw.contains("<") {
			let scalars = raw.unicodeScalars
			var output = String.UnicodeScalarView()
			output.reserveCapacity(scalars.count)
			var index = scalars.startIndex
			while index < scalars.endIndex {
				if scalars[index] == "<" {
					let afterOpen = scalars.index(after: index)
					var close = afterOpen
					while close < scalars.endIndex, scalars[close] != ">" {
						close = scalars.index(after: close)
					}
					if close < scalars.endIndex, close > afterOpen {
						index = scalars.index(after: close)
						continue
					}
				}
				output.append(scalars[index])
				index = scalars.index(after: index)
			}
			stripped = String(output)
		} else {
			stripped = raw
		}
		return HTMLEntityDecoder.decode(stripped)
	}

	static func parseHighlightSegments(_ raw: String) -> [SearchSuggestion.Segment] {
		guard !raw.isEmpty else { return [] }
		var segments: [SearchSuggestion.Segment] = []
		var cursor = raw.startIndex
		while cursor < raw.endIndex {
			if let openRange = raw.range(of: "<em", range: cursor..<raw.endIndex),
			   let openEnd = raw.range(of: ">", range: openRange.upperBound..<raw.endIndex) {
				if openRange.lowerBound > cursor {
					let plain = stripAndDecode(String(raw[cursor..<openRange.lowerBound]))
					if !plain.isEmpty { segments.append(.init(text: plain, isHighlighted: false)) }
				}
				if let closeRange = raw.range(of: "</em>", range: openEnd.upperBound..<raw.endIndex) {
					let highlighted = stripAndDecode(String(raw[openEnd.upperBound..<closeRange.lowerBound]))
					if !highlighted.isEmpty { segments.append(.init(text: highlighted, isHighlighted: true)) }
					cursor = closeRange.upperBound
					continue
				}
			}
			let tail = stripAndDecode(String(raw[cursor..<raw.endIndex]))
			if !tail.isEmpty { segments.append(.init(text: tail, isHighlighted: false)) }
			break
		}
		return segments
	}
}

private struct AnyDecodableSkip: Decodable {}

private struct DynamicCodingKey: CodingKey {
	var stringValue: String
	var intValue: Int?

	init?(stringValue: String) {
		self.stringValue = stringValue
		self.intValue = Int(stringValue)
	}

	init?(intValue: Int) {
		self.stringValue = String(intValue)
		self.intValue = intValue
	}
}

public enum OfficialVerificationTier: Sendable, Equatable {
	case personal
	case organization
}

public struct SearchUserOfficialVerify: Decodable, Sendable, Equatable {
	public let type: Int?
	public let desc: String?

	public var verificationTier: OfficialVerificationTier? {
		switch type {
		case 0: .personal
		case 1: .organization
		default: nil
		}
	}
}

public struct SearchMediaScore: Decodable, Sendable, Equatable {
	public let score: Double?
	public let userCount: Int?

	enum CodingKeys: String, CodingKey {
		case score
		case userCount = "user_count"
	}
}

public struct SearchRepresentativeVideo: Decodable, Sendable, Identifiable, Equatable {
	public let aid: Int?
	public let bvid: String?
	public let title: String
	public let cleanTitle: String
	public let pic: String?
	public let play: Int?
	public let duration: String?
	public let durationSeconds: Int
	public let pubdate: Int?
	public let danmaku: Int?

	public var id: String { bvid ?? "\(aid ?? 0)" }

	enum CodingKeys: String, CodingKey {
		case aid, bvid, title, pic, play, duration, pubdate, danmaku
		case dmCount = "dm"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		aid = try? container.decodeIfPresent(Int.self, forKey: .aid)
		bvid = try? container.decodeIfPresent(String.self, forKey: .bvid)
		let decodedTitle = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
		title = decodedTitle
		cleanTitle = SearchHTMLText.stripAndDecode(decodedTitle)
		pic = try? container.decodeIfPresent(String.self, forKey: .pic)
		play = Self.decodePlayCount(container)
		let (rawDuration, seconds) = Self.decodeDuration(container)
		duration = rawDuration
		durationSeconds = seconds
		pubdate = try? container.decodeIfPresent(Int.self, forKey: .pubdate)
		danmaku = (try? container.decodeIfPresent(Int.self, forKey: .danmaku))
			?? (try? container.decodeIfPresent(Int.self, forKey: .dmCount))
	}

	private static func decodePlayCount(_ container: KeyedDecodingContainer<CodingKeys>) -> Int? {
		if let intVal = try? container.decodeIfPresent(Int.self, forKey: .play) {
			return intVal
		}
		guard let strVal = try? container.decodeIfPresent(String.self, forKey: .play) else {
			return nil
		}
		let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
		if let exact = Int(trimmed) { return exact }
		if trimmed.hasSuffix("万"), let num = Double(trimmed.dropLast()) {
			return Int(exactly: (num * 10_000).rounded(.towardZero))
		}
		if trimmed.hasSuffix("亿"), let num = Double(trimmed.dropLast()) {
			return Int(exactly: (num * 100_000_000).rounded(.towardZero))
		}
		return nil
	}

	private static func decodeDuration(_ container: KeyedDecodingContainer<CodingKeys>) -> (String?, Int) {
		if let str = try? container.decodeIfPresent(String.self, forKey: .duration) {
			return (str, FormatUtils.parseDurationSeconds(str))
		}
		if let secs = try? container.decodeIfPresent(Int.self, forKey: .duration), secs >= 0 {
			return (FormatUtils.duration(secs), secs)
		}
		return (nil, 0)
	}
}

public struct SearchResultItemModel: Decodable, Sendable, Identifiable, Equatable {
	public typealias OfficialVerify = SearchUserOfficialVerify
	public typealias MediaScore = SearchMediaScore
	public typealias RepresentativeVideo = SearchRepresentativeVideo

	public let resultType: String?
	public let aid: Int?
	public let bvid: String?
	public let title: String
	public let cleanTitle: String
	public let desc: String?
	public let cleanDesc: String
	public let pic: String?
	public let liveArtwork: String?
	public let cover: String?
	public let author: String?
	public let mid: Int?
	public let duration: String?
	public let play: Int?
	public let danmaku: Int?
	public let pubdate: Int?
	public let roomid: Int?

	public let uname: String?
	public let upic: String?
	public let usign: String?
	public let fans: Int?
	public let videos: Int?
	public let level: Int?
	public let officialVerify: OfficialVerify?
	public let isLive: Bool?
	public let res: [RepresentativeVideo]?

	public let seasonId: Int?
	public let mediaId: Int?
	public let seasonTypeName: String?
	public let areas: String?
	public let styles: String?
	public let indexShow: String?
	public let mediaScore: MediaScore?
	public let epSize: Int?
	public let pubtime: Int?

	public let uface: String?
	public let liveStatus: Int?
	public let cateName: String?
	public let areaName: String?
	public let online: Int?

	public let articleId: Int?
	public let imageUrls: [String]?
	public let categoryName: String?
	public let view: Int?
	public let like: Int?
	public let reply: Int?

	public var id: String {
		let prefix = inferredKindPrefix
		if let bvid, !bvid.isEmpty { return "\(prefix):\(bvid)" }
		if let seasonId { return "\(prefix):s\(seasonId)" }
		if let articleId, resultType == "article" || imageUrls != nil || categoryName != nil {
			return "\(prefix):cv\(articleId)"
		}
		if let roomid, roomid > 0 { return "\(prefix):r\(roomid)" }
		if let aid { return "\(prefix):a\(aid)" }
		if let mid { return "\(prefix):u\(mid)" }
		if let mediaId { return "\(prefix):m\(mediaId)" }
		if let articleId { return "\(prefix):cv\(articleId)" }
		return "\(prefix):\(cleanTitle)"
	}

	private var inferredKindPrefix: String {
		if let resultType, !resultType.isEmpty { return resultType }
		if seasonId != nil || mediaId != nil { return "bangumi" }
		if imageUrls != nil || categoryName != nil || (articleId != nil && bvid == nil && roomid == nil) {
			return "article"
		}
		if let roomid, roomid > 0 { return "live" }
		if bvid != nil || aid != nil { return "video" }
		if mid != nil { return "user" }
		return "item"
	}

	fileprivate func withBucketResultTypeIfMissing(_ bucketType: String) -> SearchResultItemModel {
		guard resultType == nil || resultType?.isEmpty == true else { return self }
		return SearchResultItemModel(copying: self, resultType: bucketType)
	}

	private init(copying other: SearchResultItemModel, resultType: String) {
		self.resultType = resultType
		aid = other.aid
		bvid = other.bvid
		title = other.title
		cleanTitle = other.cleanTitle
		desc = other.desc
		cleanDesc = other.cleanDesc
		pic = other.pic
		liveArtwork = other.liveArtwork
		cover = other.cover
		author = other.author
		mid = other.mid
		duration = other.duration
		play = other.play
		danmaku = other.danmaku
		pubdate = other.pubdate
		roomid = other.roomid
		uname = other.uname
		upic = other.upic
		usign = other.usign
		fans = other.fans
		videos = other.videos
		level = other.level
		officialVerify = other.officialVerify
		isLive = other.isLive
		res = other.res
		seasonId = other.seasonId
		mediaId = other.mediaId
		seasonTypeName = other.seasonTypeName
		areas = other.areas
		styles = other.styles
		indexShow = other.indexShow
		mediaScore = other.mediaScore
		epSize = other.epSize
		pubtime = other.pubtime
		uface = other.uface
		liveStatus = other.liveStatus
		cateName = other.cateName
		areaName = other.areaName
		online = other.online
		articleId = other.articleId
		imageUrls = other.imageUrls
		categoryName = other.categoryName
		view = other.view
		like = other.like
		reply = other.reply
	}

	enum CodingKeys: String, CodingKey {
		case aid, bvid, title, desc, pic, author, mid, duration, play, danmaku, pubdate, roomid
		case resultType = "result_type"
		case type
		case uname, upic, usign, fans, videos, level, res, cover, uid, online
		case officialVerify = "official_verify"
		case isLive = "is_live"
		case roomIdSnake = "room_id"
		case userCover = "user_cover"
		case uface
		case liveStatus = "live_status"
		case cateName = "cate_name"
		case areaName = "area_name"
		case areaV2Name = "area_v2_name"
		case seasonId = "season_id"
		case mediaId = "media_id"
		case seasonTypeName = "season_type_name"
		case areas, styles, pubtime
		case indexShow = "index_show"
		case mediaScore = "media_score"
		case epSize = "ep_size"
		case id, view, like, reply
		case imageUrls = "image_urls"
		case categoryName = "category_name"
		case pubTime = "pub_time"
		case videoReview = "video_review"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		resultType = Self.firstString(container, keys: [.resultType, .type])
		aid = Self.firstInt(container, keys: [.aid])
		bvid = Self.firstString(container, keys: [.bvid])
		let rawUname = Self.firstString(container, keys: [.uname])
		uname = rawUname.map(SearchHTMLText.stripAndDecode)
		let decodedTitle = Self.firstString(container, keys: [.title]) ?? rawUname ?? ""
		title = decodedTitle
		cleanTitle = SearchHTMLText.stripAndDecode(decodedTitle)
		let rawUsign = Self.firstString(container, keys: [.usign])
		usign = rawUsign.map(SearchHTMLText.stripAndDecode)
		let rawDesc = Self.firstString(container, keys: [.desc]) ?? rawUsign
		desc = rawDesc
		cleanDesc = rawDesc.map(SearchHTMLText.stripAndDecode) ?? ""
		let decodedImageUrls = try? container.decodeIfPresent([String].self, forKey: .imageUrls)
		imageUrls = decodedImageUrls
		upic = Self.firstString(container, keys: [.upic, .uface])
		uface = Self.firstString(container, keys: [.uface])
		cover = Self.firstString(container, keys: [.cover])
		liveArtwork = Self.firstString(container, keys: [.userCover, .cover, .uface])
		pic = Self.firstString(container, keys: [.pic, .upic, .userCover, .cover, .uface])
			?? decodedImageUrls?.first
		author = Self.firstString(container, keys: [.author, .uname]).map(SearchHTMLText.stripAndDecode)
		mid = Self.firstInt(container, keys: [.mid, .uid])
		duration = Self.decodeDurationString(container)
		online = Self.firstInt(container, keys: [.online])
		view = Self.firstInt(container, keys: [.view])
		play = Self.firstInt(container, keys: [.play, .online, .view])
		danmaku = Self.firstInt(container, keys: [.danmaku, .videoReview])
		pubtime = Self.firstInt(container, keys: [.pubtime])
		pubdate = Self.firstInt(container, keys: [.pubdate, .pubTime, .pubtime])
		roomid = Self.firstInt(container, keys: [.roomid, .roomIdSnake])
		fans = Self.firstInt(container, keys: [.fans])
		videos = Self.firstInt(container, keys: [.videos])
		level = Self.firstInt(container, keys: [.level])
		officialVerify = try? container.decodeIfPresent(OfficialVerify.self, forKey: .officialVerify)
		isLive = Self.decodeBool(container, key: .isLive)
		res = Self.decodeRepresentativeVideos(container)
		seasonId = Self.firstInt(container, keys: [.seasonId])
		mediaId = Self.firstInt(container, keys: [.mediaId])
		seasonTypeName = Self.firstString(container, keys: [.seasonTypeName])
		areas = Self.firstString(container, keys: [.areas])
		styles = Self.firstString(container, keys: [.styles])
		indexShow = Self.firstString(container, keys: [.indexShow])
		mediaScore = try? container.decodeIfPresent(MediaScore.self, forKey: .mediaScore)
		epSize = Self.firstInt(container, keys: [.epSize])
		liveStatus = Self.firstInt(container, keys: [.liveStatus])
		cateName = Self.firstString(container, keys: [.cateName])
		areaName = Self.firstString(container, keys: [.areaName, .areaV2Name, .cateName])
		articleId = Self.firstInt(container, keys: [.id])
		categoryName = Self.firstString(container, keys: [.categoryName])
		like = Self.firstInt(container, keys: [.like])
		reply = Self.firstInt(container, keys: [.reply])
	}
}

public struct SearchResult: Decodable, Sendable {
	public typealias SearchResultItem = SearchResultItemModel

	public let numResults: Int?
	public let numPages: Int?
	public let page: Int?
	public let pagesize: Int?
	public let result: [SearchResultItem]?

	enum CodingKeys: String, CodingKey {
		case result
		case numResults
		case numPages
		case page
		case pagesize
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		numResults = try? container.decodeIfPresent(Int.self, forKey: .numResults)
		numPages = try? container.decodeIfPresent(Int.self, forKey: .numPages)
		page = try? container.decodeIfPresent(Int.self, forKey: .page)
		pagesize = try? container.decodeIfPresent(Int.self, forKey: .pagesize)
		if container.contains(.result),
		   var array = try? container.nestedUnkeyedContainer(forKey: .result) {
			var decoded: [SearchResultItem] = []
			while !array.isAtEnd {
				if let item = try? array.decode(SearchResultItem.self) {
					decoded.append(item)
				} else {
					_ = try? array.decode(AnyDecodableSkip.self)
				}
			}
			result = decoded
		} else {
			result = nil
		}
	}
}

private extension SearchResultItemModel {
	static func firstString(
		_ container: KeyedDecodingContainer<CodingKeys>,
		keys: [CodingKeys]
	) -> String? {
		for key in keys {
			if let value = try? container.decodeIfPresent(String.self, forKey: key) {
				return value
			}
		}
		return nil
	}

	static func firstInt(
		_ container: KeyedDecodingContainer<CodingKeys>,
		keys: [CodingKeys]
	) -> Int? {
		for key in keys {
			if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
				return value
			}
			if let str = try? container.decodeIfPresent(String.self, forKey: key),
			   let value = Int(str) {
				return value
			}
		}
		return nil
	}

	static func decodeBool(
		_ container: KeyedDecodingContainer<CodingKeys>,
		key: CodingKeys
	) -> Bool? {
		if let value = try? container.decodeIfPresent(Bool.self, forKey: key) {
			return value
		}
		if let intValue = try? container.decodeIfPresent(Int.self, forKey: key) {
			return intValue != 0
		}
		return nil
	}

	static func decodeDurationString(_ container: KeyedDecodingContainer<CodingKeys>) -> String? {
		if let str = try? container.decodeIfPresent(String.self, forKey: .duration) {
			return str
		}
		if let secs = try? container.decodeIfPresent(Int.self, forKey: .duration), secs >= 0 {
			let hours = secs / 3600
			let mins = (secs % 3600) / 60
			let rem = secs % 60
			return hours > 0
				? String(format: "%d:%02d:%02d", hours, mins, rem)
				: String(format: "%d:%02d", mins, rem)
		}
		return nil
	}

	static func decodeRepresentativeVideos(
		_ container: KeyedDecodingContainer<CodingKeys>
	) -> [RepresentativeVideo]? {
		guard container.contains(.res),
			  var array = try? container.nestedUnkeyedContainer(forKey: .res)
		else { return nil }
		var items: [RepresentativeVideo] = []
		while !array.isAtEnd {
			if let video = try? array.decode(RepresentativeVideo.self) {
				items.append(video)
			} else {
				_ = try? array.decode(AnyDecodableSkip.self)
			}
		}
		return items
	}
}

public struct SearchAllBucketModel: Decodable, Sendable {
	public let resultType: String
	public let data: [SearchResult.SearchResultItem]

	enum CodingKeys: String, CodingKey {
		case resultType = "result_type"
		case data
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		resultType = try container.decode(String.self, forKey: .resultType)
		guard container.contains(.data),
			  var array = try? container.nestedUnkeyedContainer(forKey: .data)
		else {
			data = []
			return
		}
		var items: [SearchResult.SearchResultItem] = []
		while !array.isAtEnd {
			if let item = try? array.decode(SearchResult.SearchResultItem.self) {
				items.append(item.withBucketResultTypeIfMissing(resultType))
			} else {
				_ = try? array.decode(AnyDecodableSkip.self)
			}
		}
		data = items
	}
}

public struct SearchAllResult: Decodable, Sendable {
	public typealias SearchAllBucket = SearchAllBucketModel

	public let numResults: Int?
	public let numPages: Int?
	public let page: Int?
	public let pagesize: Int?
	public let topTlist: [String: Int]?
	public let result: [SearchAllBucket]?

	enum CodingKeys: String, CodingKey {
		case numResults
		case numPages
		case page
		case pagesize
		case topTlist = "top_tlist"
		case result
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		numResults = try? container.decodeIfPresent(Int.self, forKey: .numResults)
		numPages = try? container.decodeIfPresent(Int.self, forKey: .numPages)
		page = try? container.decodeIfPresent(Int.self, forKey: .page)
		pagesize = try? container.decodeIfPresent(Int.self, forKey: .pagesize)

		if container.contains(.topTlist),
		   let tlistContainer = try? container.nestedContainer(
			   keyedBy: DynamicCodingKey.self,
			   forKey: .topTlist
		   ) {
			var counts: [String: Int] = [:]
			for key in tlistContainer.allKeys {
				if let count = try? tlistContainer.decode(Int.self, forKey: key) {
					counts[key.stringValue] = count
				}
			}
			topTlist = counts
		} else {
			topTlist = nil
		}

		if container.contains(.result),
		   var array = try? container.nestedUnkeyedContainer(forKey: .result) {
			var buckets: [SearchAllBucket] = []
			while !array.isAtEnd {
				if let bucket = try? array.decode(SearchAllBucket.self) {
					buckets.append(bucket)
				} else {
					_ = try? array.decode(AnyDecodableSkip.self)
				}
			}
			result = buckets
		} else {
			result = nil
		}
	}
}

public struct SearchDefaultResult: Decodable, Sendable, Equatable {
	public let showName: String?
	public let name: String?
	public let url: String?
	public let gotoType: Int?
	public let gotoValue: String?

	enum CodingKeys: String, CodingKey {
		case showName = "show_name"
		case name
		case url
		case gotoType = "goto_type"
		case gotoValue = "goto_value"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawShowName = (try? container.decodeIfPresent(String.self, forKey: .showName))?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		let rawName = (try? container.decodeIfPresent(String.self, forKey: .name))?
			.trimmingCharacters(in: .whitespacesAndNewlines)
		let cleanShow = rawShowName.flatMap { $0.isEmpty ? nil : $0 }
		let cleanName = rawName.flatMap { $0.isEmpty ? nil : $0 }
		showName = cleanShow ?? cleanName
		name = cleanName ?? cleanShow
		url = try? container.decodeIfPresent(String.self, forKey: .url)
		gotoType = try? container.decodeIfPresent(Int.self, forKey: .gotoType)
		gotoValue = try? container.decodeIfPresent(String.self, forKey: .gotoValue)
	}
}

public struct SearchSuggestion: Decodable, Sendable, Identifiable, Equatable, Hashable {
	public struct Segment: Sendable, Equatable, Hashable {
		public let text: String
		public let isHighlighted: Bool
	}

	public let value: String
	public let term: String
	public let name: String
	public let cleanName: String
	public let segments: [Segment]

	public var id: String { value }

	enum CodingKeys: String, CodingKey {
		case value, term, name
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawName = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
		let parsedSegments = SearchHTMLText.parseHighlightSegments(rawName)
		let strippedName = parsedSegments.isEmpty
			? SearchHTMLText.stripAndDecode(rawName)
			: parsedSegments.map(\.text).joined()
		let rawValue = (try? container.decodeIfPresent(String.self, forKey: .value))
			?? (try? container.decodeIfPresent(String.self, forKey: .term))
			?? strippedName
		let decodedValue = HTMLEntityDecoder.decode(rawValue)
		let rawTerm = (try? container.decodeIfPresent(String.self, forKey: .term)) ?? decodedValue
		value = decodedValue
		term = HTMLEntityDecoder.decode(rawTerm)
		name = rawName
		cleanName = strippedName.isEmpty ? decodedValue : strippedName
		if parsedSegments.isEmpty, !cleanName.isEmpty {
			segments = [Segment(text: cleanName, isHighlighted: false)]
		} else {
			segments = parsedSegments
		}
	}
}

public struct HotSearchResult: Decodable, Sendable {
	public let trending: TrendingInfo?

	public struct TrendingInfo: Decodable, Sendable {
		public let list: [HotWord]?

		public struct HotWord: Decodable, Sendable, Identifiable {
			public let keyword: String
			public let showName: String?
			public let icon: String?
			public let position: Int?

			public var id: String { keyword }

			enum CodingKeys: String, CodingKey {
				case keyword, icon, position
				case showName = "show_name"
			}
		}
	}
}

// MARK: - Dynamic

public struct DynamicRichPicture: Decodable, Sendable, Equatable {
	public let src: String?
	public let url: String?
	public let width: Int?
	public let height: Int?

	public var source: String? {
		if let src, !src.isEmpty { return src }
		return url
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		src = try container.decodeIfPresent(String.self, forKey: .src)
		url = try container.decodeIfPresent(String.self, forKey: .url)
		width = (try? container.decodeIfPresent(Int.self, forKey: .width))
			?? Int((try? container.decodeIfPresent(String.self, forKey: .width)) ?? "")
		height = (try? container.decodeIfPresent(Int.self, forKey: .height))
			?? Int((try? container.decodeIfPresent(String.self, forKey: .height)) ?? "")
	}

	enum CodingKeys: String, CodingKey { case src, url, width, height }
}

public struct DynamicRichEmoji: Decodable, Sendable, Equatable {
	public let webpURL: String?
	public let gifURL: String?
	public let iconURL: String?
	public let size: Double?

	public var source: String? {
		[webpURL, gifURL, iconURL].compactMap { $0 }.first { !$0.isEmpty }
	}

	enum CodingKeys: String, CodingKey {
		case size
		case webpURL = "webp_url"
		case gifURL = "gif_url"
		case iconURL = "icon_url"
	}
}

public struct DynamicRichTextNode: Decodable, Sendable, Equatable {
	public let type: String?
	public let text: String?
	public let origText: String?
	public let jumpUrl: String?
	public let rid: String?
	public let pics: [Picture]?
	public let emoji: Emoji?

	public typealias Picture = DynamicRichPicture
	public typealias Emoji = DynamicRichEmoji

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		type = try container.decodeIfPresent(String.self, forKey: .type)
		text = try container.decodeIfPresent(String.self, forKey: .text)
		origText = try container.decodeIfPresent(String.self, forKey: .origText)
		jumpUrl = try container.decodeIfPresent(String.self, forKey: .jumpUrl)
		rid = (try? container.decodeIfPresent(String.self, forKey: .rid))
			?? (try? container.decodeIfPresent(Int.self, forKey: .rid)).map { String($0) }
		pics = try container.decodeIfPresent([Picture].self, forKey: .pics)
		emoji = try container.decodeIfPresent(Emoji.self, forKey: .emoji)
	}

	enum CodingKeys: String, CodingKey {
		case type, text, rid, pics, emoji
		case origText = "orig_text"
		case jumpUrl = "jump_url"
	}
}

public struct DynamicOpusSummary: Decodable, Sendable {
	public let text: String?
	public let richTextNodes: [DynamicRichTextNode]?

	enum CodingKeys: String, CodingKey {
		case text
		case richTextNodes = "rich_text_nodes"
	}
}

public struct DynamicFeedResult: Decodable, Sendable {
	public let items: [DynamicItem]?
	public let offset: String?
	public let hasMore: Bool?

	public struct DynamicItem: Decodable, Sendable, Identifiable {
		// Copies of a decoded post share a layout cache entry until its payload is refreshed.
		public let payloadRevision = UUID()
		public let idStr: String?
		public let type: String?
		public let modules: DynamicModules?
		public let basic: DynamicBasic?
		public let orig: DynamicOrig?

		public var id: String {
			if let idStr, !idStr.isEmpty {
				return idStr
			}
			if let commentId = basic?.commentIdStr, !commentId.isEmpty {
				return "comment:\(commentId)"
			}
			if let bvid = modules?.moduleDynamic?.major?.archive?.bvid, !bvid.isEmpty {
				return "archive:\(bvid)"
			}
			if let author = modules?.moduleAuthor, author.mid != nil || author.pubTs != nil {
				return "author:\(author.mid ?? 0):\(author.pubTs ?? 0)"
			}
			return "dynamic-empty"
		}

		public final class DynamicOrig: Decodable, Sendable {
			public let item: DynamicItem

			public init(from decoder: Decoder) throws {
				item = try DynamicItem(from: decoder)
			}
		}

		public struct DynamicBasic: Decodable, Sendable {
			public let commentIdStr: String?
			public let commentType: Int?

			enum CodingKeys: String, CodingKey {
				case commentIdStr = "comment_id_str"
				case commentType = "comment_type"
			}
		}

		public struct DynamicModules: Decodable, Sendable {
			public let moduleAuthor: ModuleAuthor?
			public let moduleDynamic: ModuleDynamic?
			public let moduleStat: ModuleStat?
			public let moduleTag: ModuleTag?

			public struct ModuleTag: Decodable, Sendable {
				public let text: String?
			}

			public struct ModuleStat: Decodable, Sendable {
				public let comment: StatItem?
				public let forward: StatItem?
				public let like: LikeStat?

				public struct StatItem: Decodable, Sendable {
					public let count: Int?
				}

				public struct LikeStat: Decodable, Sendable {
					public let count: Int?
					public let status: Bool?
				}
			}

			public struct ModuleAuthor: Decodable, Sendable {
				public let name: String?
				public let face: String?
				public let mid: Int?
				public let pubTs: Int?
				public let following: Bool?
				public let pubTime: String?
				public let pubAction: String?
				public let pubLocationText: String?

				enum CodingKeys: String, CodingKey {
					case name, face, mid, following
					case pubTs = "pub_ts"
					case pubTime = "pub_time"
					case pubAction = "pub_action"
					case pubLocationText = "pub_location_text"
				}

				public init(from decoder: Decoder) throws {
					let container = try decoder.container(keyedBy: CodingKeys.self)
					name = try container.decodeIfPresent(String.self, forKey: .name)
					face = try container.decodeIfPresent(String.self, forKey: .face)
					mid = try container.decodeIfPresent(Int.self, forKey: .mid)
					following = try? container.decodeIfPresent(Bool.self, forKey: .following)
					pubTime = try? container.decodeIfPresent(String.self, forKey: .pubTime)
					pubAction = try? container.decodeIfPresent(String.self, forKey: .pubAction)
					pubLocationText = try? container.decodeIfPresent(String.self, forKey: .pubLocationText)
					if let intVal = try? container.decodeIfPresent(Int.self, forKey: .pubTs) {
						pubTs = intVal
					} else if let strVal = try? container.decodeIfPresent(String.self, forKey: .pubTs) {
						pubTs = Int(strVal)
					} else {
						pubTs = nil
					}
				}

				public var detailMetaFooterText: String? {
					var parts: [String] = []
					if let pubTs, pubTs > 0 {
						let formatter = DateFormatter()
						formatter.locale = Locale(identifier: "en_US_POSIX")
						formatter.timeZone = .autoupdatingCurrent
						let date = Date(timeIntervalSince1970: TimeInterval(pubTs))
						let sameYear = Calendar.autoupdatingCurrent.isDate(
							date, equalTo: Date(), toGranularity: .year
						)
						formatter.dateFormat = sameYear ? "MM-dd HH:mm" : "yyyy-MM-dd HH:mm"
						parts.append(
							String(
								format: String(localized: "Posted %@"),
								formatter.string(from: date)
							)
						)
					} else if let pubTime = pubTime?.trimmingCharacters(in: .whitespacesAndNewlines),
							  !pubTime.isEmpty {
						parts.append(pubTime)
					}
					if let loc = pubLocationText?.trimmingCharacters(in: .whitespacesAndNewlines),
					   !loc.isEmpty {
						parts.append(loc)
					}
					return parts.isEmpty ? nil : parts.joined(separator: "  ")
				}
			}

			public struct ModuleDynamic: Decodable, Sendable {
				public let major: DynamicMajor?
				public let desc: DynamicDesc?
				public let additional: DynamicAdditional?

				public struct DynamicAdditional: Decodable, Sendable {
					public let type: String?
					public let vote: AdditionalVote?

					public struct AdditionalVote: Decodable, Sendable {
						public let voteId: Int?
						public let desc: String?
						public let joinNum: Int?
						public let endTime: Int?
						public let choiceCnt: Int?

						enum CodingKeys: String, CodingKey {
							case desc
							case voteId = "vote_id"
							case joinNum = "join_num"
							case endTime = "end_time"
							case choiceCnt = "choice_cnt"
						}
					}
				}

				public struct DynamicMajor: Decodable, Sendable {
					public let type: String?
					public let archive: ArchiveInfo?
					public let draw: DrawInfo?
					public let pgc: PGCInfo?
					public let common: CommonInfo?
					public let liveRcmd: LiveRcmdInfo?
					public let opus: OpusInfo?
					public let article: ArticleInfo?
					public let ugcSeason: UgcSeasonInfo?

					public struct ArchiveInfo: Decodable, Sendable {
						public struct ArchiveStat: Decodable, Sendable {
							public let play: String?
							public let danmaku: String?
						}

						public let aid: String?
						public let bvid: String?
						public let title: String?
						public let cover: String?
						public let desc: String?
						public let durationText: String?
						public let stat: ArchiveStat?

						public init(
							aid: String?,
							bvid: String?,
							title: String?,
							cover: String?,
							desc: String?,
							durationText: String?,
							stat: ArchiveStat? = nil
						) {
							self.aid = aid
							self.bvid = bvid
							self.title = title
							self.cover = cover
							self.desc = desc
							self.durationText = durationText
							self.stat = stat
						}

						enum CodingKeys: String, CodingKey {
							case aid, bvid, title, cover, desc, stat
							case durationText = "duration_text"
						}

						public var formattedStatSubtitle: String? {
							var parts: [String] = []
							if let play = stat?.play?.trimmingCharacters(in: .whitespacesAndNewlines),
							   !play.isEmpty, play != "-" {
								parts.append(String(format: String(localized: "%@ views"), play))
							}
							if let dm = stat?.danmaku?.trimmingCharacters(in: .whitespacesAndNewlines),
							   !dm.isEmpty, dm != "-" {
								parts.append(String(format: String(localized: "%@ danmaku"), dm))
							}
							return parts.isEmpty ? nil : parts.joined(separator: "  ")
						}
					}

					public struct DrawInfo: Decodable, Sendable {
						public let items: [DrawItem]?

						public struct DrawItem: Decodable, Sendable {
							public let src: String?
							public let width: Int?
							public let height: Int?

							public init(src: String?, width: Int?, height: Int?) {
								self.src = src; self.width = width; self.height = height
							}

							public init(from decoder: Decoder) throws {
								let container = try decoder.container(keyedBy: CodingKeys.self)
								src = try container.decodeIfPresent(String.self, forKey: .src)
								width = (try? container.decodeIfPresent(Int.self, forKey: .width))
									?? Int((try? container.decodeIfPresent(String.self, forKey: .width)) ?? "")
								height = (try? container.decodeIfPresent(Int.self, forKey: .height))
									?? Int((try? container.decodeIfPresent(String.self, forKey: .height)) ?? "")
							}

							enum CodingKeys: String, CodingKey {
								case src, width, height
							}
						}
					}

					public struct PGCInfo: Decodable, Sendable {
						public let title: String?
						public let cover: String?
						public let epid: Int?
						public let seasonId: Int?
						public let jumpUrl: String?

						enum CodingKeys: String, CodingKey {
							case title, cover, epid
							case seasonId = "season_id"
							case jumpUrl = "jump_url"
						}

						public var resolvedURL: URL? {
							if let raw = jumpUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
								let normalized = raw.hasPrefix("//") ? "https:\(raw)" : raw
								if let url = URL(string: normalized) { return url }
							}
							if let epid, epid > 0 {
								return URL(string: "https://www.bilibili.com/bangumi/play/ep\(epid)")
							}
							if let seasonId, seasonId > 0 {
								return URL(string: "https://www.bilibili.com/bangumi/play/ss\(seasonId)")
							}
							return nil
						}
					}

					public struct CommonInfo: Decodable, Sendable {
						public let title: String?
						public let cover: String?
						public let desc: String?
						public let label: String?
						public let jumpUrl: String?

						enum CodingKeys: String, CodingKey {
							case title, cover, desc, label
							case jumpUrl = "jump_url"
						}

						public var resolvedURL: URL? {
							guard let raw = jumpUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
								return nil
							}
							let normalized = raw.hasPrefix("//") ? "https:\(raw)" : raw
							return URL(string: normalized)
						}
					}

					public struct LiveRcmdInfo: Decodable, Sendable {
						public let content: String?
						public let parsed: Parsed

						public struct Parsed: Sendable {
							public let title: String?
							public let cover: String?
							public let areaName: String?
							public let roomID: Int?
						}

						public init(from decoder: Decoder) throws {
							let container = try decoder.container(keyedBy: CodingKeys.self)
							content = try container.decodeIfPresent(String.self, forKey: .content)
							if let content,
							   let data = content.data(using: .utf8),
							   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
							   let info = json["live_play_info"] as? [String: Any] {
								parsed = Parsed(
									title: info["title"] as? String,
									cover: info["cover"] as? String,
									areaName: info["area_name"] as? String,
									roomID: info["room_id"] as? Int
								)
							} else {
								parsed = Parsed(title: nil, cover: nil, areaName: nil, roomID: nil)
							}
						}

						private enum CodingKeys: String, CodingKey {
							case content
						}
					}

					public struct OpusInfo: Decodable, Sendable {
						public let title: String?
						public let summary: OpusSummary?
						public let pics: [OpusPic]?

						public typealias OpusSummary = DynamicOpusSummary

						public struct OpusPic: Decodable, Sendable {
							public let url: String?
							public let width: Int?
							public let height: Int?

							public init(from decoder: Decoder) throws {
								let container = try decoder.container(keyedBy: CodingKeys.self)
								url = try container.decodeIfPresent(String.self, forKey: .url)
								width = (try? container.decodeIfPresent(Int.self, forKey: .width))
									?? Int((try? container.decodeIfPresent(String.self, forKey: .width)) ?? "")
								height = (try? container.decodeIfPresent(Int.self, forKey: .height))
									?? Int((try? container.decodeIfPresent(String.self, forKey: .height)) ?? "")
							}

							enum CodingKeys: String, CodingKey {
								case url, width, height
							}
						}
					}

					public struct ArticleInfo: Decodable, Sendable {
						public let title: String?
						public let desc: String?
						public let covers: [String]?
						public let label: String?
						public let jumpUrl: String?

						enum CodingKeys: String, CodingKey {
							case title, desc, covers, label
							case jumpUrl = "jump_url"
						}
					}

					public struct UgcSeasonInfo: Decodable, Sendable {
						public let aid: Int?
						public let title: String?
						public let cover: String?
						public let desc: String?
						public let durationText: String?
						public let badge: BadgeInfo?

						public struct BadgeInfo: Decodable, Sendable {
							public let text: String?
						}

						enum CodingKeys: String, CodingKey {
							case aid, title, cover, desc, badge
							case durationText = "duration_text"
						}

						public init(from decoder: Decoder) throws {
							let container = try decoder.container(keyedBy: CodingKeys.self)
							if let intValue = try? container.decode(Int.self, forKey: .aid) {
								aid = intValue
							} else if let stringValue = try? container.decode(String.self, forKey: .aid) {
								aid = Int(stringValue)
							} else {
								aid = nil
							}
							title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
							cover = (try? container.decodeIfPresent(String.self, forKey: .cover)) ?? nil
							desc = (try? container.decodeIfPresent(String.self, forKey: .desc)) ?? nil
							durationText = (try? container.decodeIfPresent(String.self, forKey: .durationText)) ?? nil
							badge = (try? container.decodeIfPresent(BadgeInfo.self, forKey: .badge)) ?? nil
						}
					}

					enum CodingKeys: String, CodingKey {
						case type, archive, draw, pgc, common, opus, article
						case liveRcmd = "live_rcmd"
						case ugcSeason = "ugc_season"
					}
				}

				public struct DynamicDesc: Decodable, Sendable {
					public let text: String?
					public let richTextNodes: [RichTextNode]?

					public typealias RichTextNode = DynamicRichTextNode

					enum CodingKeys: String, CodingKey {
						case text
						case richTextNodes = "rich_text_nodes"
					}
				}
			}

			enum CodingKeys: String, CodingKey {
				case moduleAuthor = "module_author"
				case moduleDynamic = "module_dynamic"
				case moduleStat = "module_stat"
				case moduleTag = "module_tag"
			}
		}

		enum CodingKeys: String, CodingKey {
			case type, modules, basic, orig
			case idStr = "id_str"
		}
	}

	enum CodingKeys: String, CodingKey {
		case items, offset
		case hasMore = "has_more"
	}

	private struct AnyJSONValue: Decodable {
		init(from decoder: Decoder) throws {
			let container = try decoder.singleValueContainer()
			if container.decodeNil() { return }
			if (try? container.decode(Bool.self)) != nil { return }
			if (try? container.decode(Double.self)) != nil { return }
			if (try? container.decode(String.self)) != nil { return }
			if (try? container.decode([AnyJSONValue].self)) != nil { return }
			_ = try container.decode([String: AnyJSONValue].self)
		}
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		offset = try container.decodeIfPresent(String.self, forKey: .offset)
		hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore)
		guard container.contains(.items),
			  !((try? container.decodeNil(forKey: .items)) ?? false) else {
			items = nil
			return
		}
		var itemsC = try container.nestedUnkeyedContainer(forKey: .items)
		var decoded: [DynamicItem] = []
		while !itemsC.isAtEnd {
			do {
				decoded.append(try itemsC.decode(DynamicItem.self))
			} catch {
				let index = itemsC.currentIndex
				_ = try? itemsC.decode(AnyJSONValue.self)
				guard itemsC.currentIndex > index else { break }
				PlayerLog.log("[Dynamics] dropped undecodable feed item #\(index): \(error)")
			}
		}
		items = decoded
	}
}

public struct DynamicUpItem: Decodable, Sendable, Identifiable {
	public let mid: Int
	public let uname: String?
	public let face: String?
	public let hasUpdate: Bool?

	public var id: Int { mid }

	private enum CodingKeys: String, CodingKey {
		case mid, uname, face
		case hasUpdate = "has_update"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		if let value = try? container.decode(Int.self, forKey: .mid) {
			mid = value
		} else if let value = try? container.decode(Int64.self, forKey: .mid),
				  value > 0, value <= Int64(Int.max) {
			mid = Int(value)
		} else if let value = try? container.decode(String.self, forKey: .mid),
				  let parsed = Int(value), parsed > 0 {
			mid = parsed
		} else {
			throw DecodingError.dataCorruptedError(
				forKey: .mid,
				in: container,
				debugDescription: "Following update user mid must be a positive integer"
			)
		}
		guard mid > 0 else {
			throw DecodingError.dataCorruptedError(
				forKey: .mid,
				in: container,
				debugDescription: "Following update user mid must be a positive integer"
			)
		}
		uname = try? container.decode(String.self, forKey: .uname)
		face = try? container.decode(String.self, forKey: .face)
		if let value = try? container.decode(Bool.self, forKey: .hasUpdate) {
			hasUpdate = value
		} else if let value = try? container.decode(Int.self, forKey: .hasUpdate) {
			hasUpdate = value != 0
		} else if let value = try? container.decode(String.self, forKey: .hasUpdate),
				  let parsed = Int(value) {
			hasUpdate = parsed != 0
		} else {
			hasUpdate = nil
		}
	}
}

public struct DynamicFollowingUpdatePage: Decodable, Sendable {
	public let items: [DynamicUpItem]?
	public let hasMore: Bool?
	public let offset: String?

	private enum CodingKeys: String, CodingKey {
		case items, offset
		case hasMore = "has_more"
	}
}

public struct DynamicPortalResult: Decodable, Sendable {
	public let upList: DynamicFollowingUpdatePage?

	private enum CodingKeys: String, CodingKey {
		case upList = "up_list"
	}
}

public struct DynamicForwardResult: Decodable, Sendable {
	public let items: [DynamicForwardItem]
	public let offset: String?
	public let hasMore: Bool
	public let total: Int?

	private enum CodingKeys: String, CodingKey {
		case items, offset, total
		case hasMore = "has_more"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		items = try container.decode([DynamicForwardItem].self, forKey: .items)
		offset = try container.decodeIfPresent(String.self, forKey: .offset)
		hasMore = try container.decode(Bool.self, forKey: .hasMore)
		total = try container.decodeIfPresent(Int.self, forKey: .total)
	}
}

public struct DynamicForwardItem: Decodable, Sendable, Identifiable {
	public let idStr: String
	public let pubTime: String
	public let user: ForwardUser
	public let desc: ForwardDescription

	public var id: String { idStr }

	enum CodingKeys: String, CodingKey {
		case user, desc
		case idStr = "id_str"
		case pubTime = "pub_time"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		idStr = try container.decode(String.self, forKey: .idStr)
		guard !idStr.isEmpty else {
			throw DecodingError.dataCorruptedError(
				forKey: .idStr,
				in: container,
				debugDescription: "Forward item id_str must not be empty"
			)
		}
		pubTime = try container.decode(String.self, forKey: .pubTime)
		user = try container.decode(ForwardUser.self, forKey: .user)
		desc = try container.decode(ForwardDescription.self, forKey: .desc)
	}

	public struct ForwardUser: Decodable, Sendable {
		public let mid: String?
		public let name: String?
		public let face: String?

		public var numericMID: Int? { mid.flatMap(Int.init) }

		private enum CodingKeys: String, CodingKey { case mid, name, face }

		public init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			if let value = try? container.decode(String.self, forKey: .mid) {
				mid = value
			} else if let value = try? container.decode(Int64.self, forKey: .mid) {
				mid = String(value)
			} else {
				mid = nil
			}
			name = try? container.decode(String.self, forKey: .name)
			face = try? container.decode(String.self, forKey: .face)
		}
	}

	public struct ForwardDescription: Decodable, Sendable {
		public let text: String?
		public let richTextNodes: [DynamicRichTextNode]?

		enum CodingKeys: String, CodingKey {
			case text
			case richTextNodes = "rich_text_nodes"
		}
	}
}

public struct CreateDynamicResult: Decodable, Sendable {
	public let dynId: Int?
	public let dynIdStr: String?

	enum CodingKeys: String, CodingKey {
		case dynId = "dyn_id"
		case dynIdStr = "dyn_id_str"
	}
}

// MARK: - Comment

public struct CommentResult: Decodable, Sendable {
	public let replies: [CommentItem]?
	public let page: CommentPage?
	public let topReplies: [CommentItem]?
	public let cursorNextOffset: String?
	public let cursorIsEnd: Bool?

	enum CodingKeys: String, CodingKey {
		case replies, page, cursor
		case topReplies = "top_replies"
	}

	private struct CursorInfo: Decodable {
		let allCount: Int?
		let isEnd: Bool?
		let paginationReply: PaginationReply?

		struct PaginationReply: Decodable {
			public let nextOffset: String?

			enum CodingKeys: String, CodingKey {
				case nextOffset = "next_offset"
			}
		}

		enum CodingKeys: String, CodingKey {
			case allCount = "all_count"
			case isEnd = "is_end"
			case paginationReply = "pagination_reply"
		}
	}

	private struct LossyCommentItem: Decodable {
		let item: CommentItem?

		init(from decoder: any Decoder) throws {
			do {
				item = try CommentItem(from: decoder)
			} catch {
				PlayerLog.log("[CommentDecode] skipped malformed comment: \(error)")
				item = nil
			}
		}
	}

	public init(
		replies: [CommentItem]? = [],
		page: CommentPage? = nil,
		topReplies: [CommentItem]? = nil,
		cursorNextOffset: String? = nil,
		cursorIsEnd: Bool? = nil
	) {
		self.replies = replies
		self.page = page
		self.topReplies = topReplies
		self.cursorNextOffset = cursorNextOffset
		self.cursorIsEnd = cursorIsEnd
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		replies = try container.decodeIfPresent([LossyCommentItem].self, forKey: .replies)?.compactMap(\.item)
		topReplies = try container.decodeIfPresent([LossyCommentItem].self, forKey: .topReplies)?.compactMap(\.item)
		let cursor = try? container.decodeIfPresent(CursorInfo.self, forKey: .cursor)
		cursorNextOffset = cursor?.paginationReply?.nextOffset
		cursorIsEnd = cursor?.isEnd
		if let decodedPage = try container.decodeIfPresent(CommentPage.self, forKey: .page) {
			page = decodedPage
		} else if let allCount = cursor?.allCount {
			page = CommentPage(count: allCount, num: 1, size: nil)
		} else {
			page = nil
		}
	}

	public var repliesWithPinned: [CommentItem] {
		var seen: Set<Int> = []
		var result: [CommentItem] = []
		result.reserveCapacity((topReplies?.count ?? 0) + (replies?.count ?? 0))
		for var item in topReplies ?? [] where seen.insert(item.rpid).inserted {
			item.isPinned = true
			result.append(item)
		}
		for item in replies ?? [] where seen.insert(item.rpid).inserted {
			result.append(item)
		}
		return result
	}

	public struct CommentItem: Decodable, Sendable, Identifiable {
		public var isPinned = false
		public let rpid: Int
		public let mid: Int
		public let oid: Int?
		public let type: Int?
		public let content: CommentContent
		public let ctime: Int
		public let like: Int
		public let action: Int?
		public let rcount: Int
		public let member: CommentMember
		public let replies: [CommentItem]?
		public let replyControl: ReplyControl?
		public let upAction: UpAction?

		public var id: Int { rpid }

		public var ipLocation: String? {
			replyControl?.location.flatMap { loc in
				let cleaned = loc.replacingOccurrences(of: "IP属地：", with: "")
				return cleaned.isEmpty ? nil : cleaned
			}
		}

		public struct CommentContent: Decodable, Sendable {
			public let message: String
			public let pictures: [CommentPicture]?
			public let emote: [String: CommentEmote]?
			public let jumpUrl: [String: JumpTarget]?
			public let atNameToMid: [String: FlexibleID]?
			public let members: [AtMember]?
			public let vote: CommentVote?
			public let richText: RichTextInfo?

			public let displayMessage: String

			public let resolvedLinks: [String: URL]
			public let emoteURLs: [String: String]

			private static func prepareDisplayMessage(_ message: String) -> String {
				guard message.contains("{vote:") else { return message }
				return message
					.replacingOccurrences(of: #"\{vote:\d+\}"#, with: "", options: .regularExpression)
					.trimmingCharacters(in: .whitespacesAndNewlines)
			}

			public struct CommentVote: Decodable, Sendable {
				public let id: Int?
				public let title: String?
				public let cnt: Int?
			}

			public struct RichTextInfo: Decodable, Sendable {
				public let note: Note?

				public struct Note: Decodable, Sendable {
					public let summary: String?
					public let images: [String]?
					public let clickUrl: String?
					public let lastMtimeText: String?

					enum CodingKeys: String, CodingKey {
						case summary, images
						case clickUrl = "click_url"
						case lastMtimeText = "last_mtime_text"
					}
				}
			}

			public struct AtMember: Decodable, Sendable {
				public let mid: FlexibleID?
				public let uname: String?
			}

			public struct FlexibleID: Decodable, Sendable {
				public let value: Int?

				public init(from decoder: Decoder) throws {
					let container = try? decoder.singleValueContainer()
					if let intValue = try? container?.decode(Int.self) {
						value = intValue
					} else if let stringValue = try? container?.decode(String.self) {
						value = Int(stringValue)
					} else {
						value = nil
					}
				}
			}

			public struct CommentEmote: Decodable, Sendable {
				public let url: String
				public let meta: EmoteMeta?
			}

			public struct JumpTarget: Decodable, Sendable {
				public let title: String?
				public let pcUrl: String?
				public let appUrlSchema: String?

				enum CodingKeys: String, CodingKey {
					case title
					case pcUrl = "pc_url"
					case appUrlSchema = "app_url_schema"
				}
			}

			private static let commentURLRegex = try? NSRegularExpression(
				pattern: #"https?://[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+"#
			)
			private static let commentAVRegex = try? NSRegularExpression(
				pattern: #"(?<![A-Za-z0-9])([Aa][Vv]\d{1,12})(?![A-Za-z0-9])"#
			)

			private static func normalizedJumpURL(_ raw: String?) -> URL? {
				guard let raw else { return nil }
				var trimmed = HTMLEntityDecoder.decode(raw).trimmingCharacters(in: .whitespacesAndNewlines)
				guard !trimmed.isEmpty else { return nil }
				if trimmed.hasPrefix("//") {
					trimmed = "https:" + trimmed
				}
				let lower = trimmed.lowercased()
				guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("bilibili://") else {
					return nil
				}
				return URL(string: trimmed) ?? URL(string: trimmed, encodingInvalidCharacters: true)
			}

			private static func prepareLinks(
				message: String,
				jumpUrl: [String: JumpTarget]?,
				atNameToMid: [String: FlexibleID]?,
				members: [AtMember]?
			) -> [String: URL] {
				var out: [String: URL] = [:]
				for (rawKey, target) in jumpUrl ?? [:] {
					let key = HTMLEntityDecoder.decode(rawKey)
					guard !key.isEmpty else { continue }
					if let url = normalizedJumpURL(key) {
						out[key] = url
					} else if let url = normalizedJumpURL(target.pcUrl) {
						out[key] = url
					} else if let url = normalizedJumpURL(target.appUrlSchema) {
						out[key] = url
					} else if let bvid = BiliLinkResolver.normalizedBVID(key),
							  let url = URL(string: "https://www.bilibili.com/video/\(bvid)") {
						out[key] = url
					} else if let aid = BiliLinkResolver.parsedAID(key, allowBareNumeric: false),
							  let url = URL(string: "https://www.bilibili.com/video/av\(aid)") {
						out[key] = url
					}
				}
				for (name, id) in atNameToMid ?? [:] {
					if let mid = id.value {
						out["@\(name)"] = URL(string: "https://space.bilibili.com/\(mid)")
					}
				}
				for member in members ?? [] {
					if let mid = member.mid?.value, let name = member.uname,
					   out["@\(name)"] == nil {
						out["@\(name)"] = URL(string: "https://space.bilibili.com/\(mid)")
					}
				}
				let nsMessage = message as NSString
				let fullRange = NSRange(location: 0, length: nsMessage.length)
				if let commentURLRegex {
					for match in commentURLRegex.matches(in: message, range: fullRange) {
						var raw = nsMessage.substring(with: match.range)
						while let last = raw.last, ".,;:!?)]}。，！？；：】」》）".contains(last) {
							raw.removeLast()
						}
						if out[raw] == nil, let url = URL(string: raw) {
							out[raw] = url
						}
					}
				}
				for key in message.bvIDs where out[key] == nil {
					if let bvid = BiliLinkResolver.normalizedBVID(key) {
						out[key] = URL(string: "https://www.bilibili.com/video/\(bvid)")
					}
				}
				if let commentAVRegex {
					for match in commentAVRegex.matches(in: message, range: fullRange) {
						let token = nsMessage.substring(with: match.range(at: 1))
						if out[token] == nil,
						   let aid = BiliLinkResolver.parsedAID(token, allowBareNumeric: false) {
							out[token] = URL(string: "https://www.bilibili.com/video/av\(aid)")
						}
					}
				}
				return out
			}

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				message = HTMLEntityDecoder.decode(try container.decode(String.self, forKey: .message))
				pictures = try container.decodeIfPresent([CommentPicture].self, forKey: .pictures)
				emote = try container.decodeIfPresent([String: CommentEmote].self, forKey: .emote)
				jumpUrl = try container.decodeIfPresent([String: JumpTarget].self, forKey: .jumpUrl)
				atNameToMid = try container.decodeIfPresent([String: FlexibleID].self, forKey: .atNameToMid)
				members = try container.decodeIfPresent([AtMember].self, forKey: .members)
				vote = try container.decodeIfPresent(CommentVote.self, forKey: .vote)
				richText = try container.decodeIfPresent(RichTextInfo.self, forKey: .richText)
				displayMessage = Self.prepareDisplayMessage(message)
				resolvedLinks = Self.prepareLinks(
					message: message, jumpUrl: jumpUrl, atNameToMid: atNameToMid, members: members
				)
				emoteURLs = (emote ?? [:]).mapValues(\.url)
			}

			enum CodingKeys: String, CodingKey {
				case message, pictures, emote, members, vote
				case jumpUrl = "jump_url"
				case atNameToMid = "at_name_to_mid"
				case richText = "rich_text"
			}

			public struct CommentPicture: Decodable, Sendable {
				public let imgSrc: String
				public let imgWidth: Int?
				public let imgHeight: Int?

				enum CodingKeys: String, CodingKey {
					case imgSrc = "img_src"
					case imgWidth = "img_width"
					case imgHeight = "img_height"
				}
			}
		}

		public struct ReplyControl: Decodable, Sendable {
			public let location: String?
			public let translationSwitch: Int?

			enum CodingKeys: String, CodingKey {
				case location
				case translationSwitch = "translation_switch"
			}

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				location = try? container.decodeIfPresent(String.self, forKey: .location)
				translationSwitch = try? container.decodeIfPresent(Int.self, forKey: .translationSwitch)
			}
		}

		public struct CommentMember: Decodable, Sendable {
			public let mid: String
			public let uname: String
			public let avatar: String
			public let sign: String?
			public let levelInfo: LevelInfo?
			public let vip: CommentMemberVip?
			public let officialVerify: CommentMemberOfficialVerify?
			public let userSailing: UserSailing?

			public struct LevelInfo: Decodable, Sendable {
				public let currentLevel: Int?

				enum CodingKeys: String, CodingKey {
					case currentLevel = "current_level"
				}
			}

			public struct UserSailing: Decodable, Sendable {
				public let cardbg: CardBg?

				private enum CardBgKey: String, CodingKey {
					case cardBg = "card_bg"
					case cardbg
				}

				public init(from decoder: Decoder) throws {
					let container = try decoder.container(keyedBy: CardBgKey.self)
					if let bg = try container.decodeIfPresent(CardBg.self, forKey: .cardBg) {
						self.cardbg = bg
					} else {
						self.cardbg = try container.decodeIfPresent(CardBg.self, forKey: .cardbg)
					}
				}

				public struct CardBg: Decodable, Sendable {
					public let name: String?
					public let image: String?
					public let fan: Fan?

					public struct Fan: Decodable, Sendable {
						public let isFan: Int?
						public let number: Int?
						public let color: String?
						public let numDesc: String?

						enum CodingKeys: String, CodingKey {
							case number, color
							case isFan = "is_fan"
							case numDesc = "num_desc"
						}
					}
				}
			}

			enum CodingKeys: String, CodingKey {
				case mid, uname, avatar, sign, vip
				case levelInfo = "level_info"
				case officialVerify = "official_verify"
				case userSailing = "user_sailing"
			}
		}

		public struct UpAction: Decodable, Sendable {
			public let like: Bool?
			public let reply: Bool?
		}

		enum CodingKeys: String, CodingKey {
			case rpid, mid, oid, type, content, ctime, like, action, rcount, member, replies
			case replyControl = "reply_control"
			case upAction = "up_action"
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			rpid = try container.decode(Int.self, forKey: .rpid)
			mid = try container.decode(Int.self, forKey: .mid)
			oid = try container.decodeIfPresent(Int.self, forKey: .oid)
			type = try container.decodeIfPresent(Int.self, forKey: .type)
			content = try container.decode(CommentContent.self, forKey: .content)
			ctime = try container.decodeIfPresent(Int.self, forKey: .ctime) ?? 0
			like = try container.decodeIfPresent(Int.self, forKey: .like) ?? 0
			action = try container.decodeIfPresent(Int.self, forKey: .action)
			rcount = try container.decodeIfPresent(Int.self, forKey: .rcount) ?? 0
			member = try container.decode(CommentMember.self, forKey: .member)
			replies = try container.decodeIfPresent([LossyCommentItem].self, forKey: .replies)?.compactMap(\.item)
			replyControl = try container.decodeIfPresent(ReplyControl.self, forKey: .replyControl)
			upAction = try container.decodeIfPresent(UpAction.self, forKey: .upAction)
		}
	}

	public struct CommentPage: Decodable, Sendable {
		public let count: Int?
		public let num: Int?
		public let size: Int?
	}
}

public struct CommentMemberVip: Decodable, Sendable {
	public let vipType: Int?
	public let vipStatus: Int?

	private enum CodingKeys: String, CodingKey {
		case vipType
		case vipStatus
		case vipTypeSnake = "vip_type"
		case vipStatusSnake = "vip_status"
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		vipType = (try? container.decodeIfPresent(Int.self, forKey: .vipType))
			?? (try? container.decodeIfPresent(Int.self, forKey: .vipTypeSnake))
		vipStatus = (try? container.decodeIfPresent(Int.self, forKey: .vipStatus))
			?? (try? container.decodeIfPresent(Int.self, forKey: .vipStatusSnake))
	}
}

public struct CommentMemberOfficialVerify: Decodable, Sendable {
	public let type: Int?
	public let desc: String?
}

public struct PostCommentResult: Decodable, Sendable {
	public let rpid: Int?
	public let rpidStr: String?
	public let reply: CommentResult.CommentItem?

	enum CodingKeys: String, CodingKey {
		case rpid
		case rpidStr = "rpid_str"
		case reply
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		rpid = try container.decodeIfPresent(Int.self, forKey: .rpid)
		rpidStr = try container.decodeIfPresent(String.self, forKey: .rpidStr)
		reply = try? container.decode(CommentResult.CommentItem.self, forKey: .reply)
	}
}

extension PostCommentResult {
	public func acceptedTopLevelReply(
		matching rpid: Int?, root: Int?, parent: Int?
	) -> CommentResult.CommentItem? {
		guard root == nil, parent == nil, let rpid, let reply, reply.rpid == rpid else { return nil }
		return reply
	}
}

extension Array where Element == CommentResult.CommentItem {
	@discardableResult
	public mutating func insertAcceptedTopLevelCommentIfNeeded(_ item: CommentResult.CommentItem) -> Bool {
		guard !contains(where: { $0.rpid == item.rpid }) else { return false }
		let index = firstIndex(where: { !$0.isPinned }) ?? count
		insert(item, at: index)
		return true
	}
}

public struct LikeResult: Decodable, Sendable {}

public struct TripleLikeResult: Decodable, Sendable, Equatable {
	public let like: Bool?
	public let coin: Bool?
	public let fav: Bool?
	public let multiply: Int?
}

public struct CoinResult: Decodable, Sendable {
	public let like: Bool?
}

public struct FavoriteResult: Decodable, Sendable {
	public let prompt: Bool?
}

public struct ShareResult: Decodable, Sendable {}

public struct HasLikedResult: Decodable, Sendable {
	public let liked: Int?

	public init(from decoder: Decoder) throws {
		let container = try decoder.singleValueContainer()
		liked = try? container.decode(Int.self)
	}
}

public struct HasCoinedResult: Decodable, Sendable {
	public let multiply: Int?
}

public struct HasFavouredResult: Decodable, Sendable {
	public let favoured: Bool?
}

public struct DefaultFolderResult: Decodable, Sendable {
	public let list: [FolderItem]?

	public var firstId: Int? { list?.first?.id }

	public struct FolderItem: Decodable, Sendable {
		public let id: Int
	}
}

public struct FavFolderListResult: Decodable, Sendable {
	public let list: [FavFolder]?

	public struct FavFolder: Decodable, Sendable, Identifiable {
		public let id: Int
		public let title: String
		public let mediaCount: Int?
		public let favState: Int?

		public var containsVideo: Bool { (favState ?? 0) == 1 }

		enum CodingKeys: String, CodingKey {
			case id, title
			case mediaCount = "media_count"
			case favState = "fav_state"
		}
	}
}

// MARK: - Home Sections

public struct PGCIndexResult: Decodable, Sendable {
	public let list: [PGCItem]?
	public let hasNext: Int?

	public struct PGCItem: Decodable, Sendable, Identifiable {
		public let seasonId: Int
		public let title: String
		public let cover: String
		public let badge: String?
		public let badgeType: Int?
		public let order: String?
		public let indexShow: String?

		public var id: Int { seasonId }

		enum CodingKeys: String, CodingKey {
			case title, cover, badge, order
			case seasonId = "season_id"
			case badgeType = "badge_type"
			case indexShow = "index_show"
		}
	}

	enum CodingKeys: String, CodingKey {
		case list
		case hasNext = "has_next"
	}
}

// MARK: - Messages

public struct MessageUnreadCount: Decodable, Sendable {
	public let at: Int?
	public let reply: Int?
	public let like: Int?
	public let sysMsg: Int?
	public let up: Int?

	enum CodingKeys: String, CodingKey {
		case at, reply, like, up
		case sysMsg = "sys_msg"
	}
}

public struct ReplyMessageResult: Decodable, Sendable {
	public let cursor: MsgCursor?
	public let items: [ReplyMsgItem]?

	public struct MsgCursor: Decodable, Sendable {
		public let id: Int?
		public let time: Int?
		public let isEnd: Bool?

		enum CodingKeys: String, CodingKey {
			case id, time
			case isEnd = "is_end"
		}
	}

	public struct ReplyMsgItem: Decodable, Sendable, Identifiable {
		public let id: Int
		public let user: MsgUser?
		public let item: ReplyItem?
		public let counts: Int?
		public let replyTime: Int?
		public let isMulti: Int?

		public struct ReplyItem: Decodable, Sendable {
			public let subjectId: Int?
			public let rootId: Int?
			public let sourceId: Int?
			public let targetId: Int?
			public let sourceContent: String?
			public let targetReplyContent: String?
			public let title: String?
			public let uri: String?
			public let type: String?
			public let businessId: Int?
			public let business: String?
			public let desc: String?
			public let image: String?
			public let nativeUri: String?

			enum CodingKeys: String, CodingKey {
				case title, uri, type, business, desc, image
				case subjectId = "subject_id"
				case rootId = "root_id"
				case sourceId = "source_id"
				case targetId = "target_id"
				case sourceContent = "source_content"
				case targetReplyContent = "target_reply_content"
				case businessId = "business_id"
				case nativeUri = "native_uri"
			}
		}

		enum CodingKeys: String, CodingKey {
			case id, user, item, counts
			case replyTime = "reply_time"
			case isMulti = "is_multi"
		}
	}
}

public struct AtMessageResult: Decodable, Sendable {
	public let cursor: ReplyMessageResult.MsgCursor?
	public let items: [AtMsgItem]?

	public struct AtMsgItem: Decodable, Sendable, Identifiable {
		public let id: Int
		public let user: MsgUser?
		public let item: AtItem?
		public let atTime: Int?

		public struct AtItem: Decodable, Sendable {
			public let subjectId: Int?
			public let rootId: Int?
			public let sourceId: Int?
			public let targetId: Int?
			public let businessId: Int?
			public let sourceContent: String?
			public let title: String?
			public let uri: String?
			public let type: String?
			public let business: String?
			public let nativeUri: String?
			public let image: String?

			enum CodingKeys: String, CodingKey {
				case title, uri, type, business, image
				case subjectId = "subject_id"
				case rootId = "root_id"
				case sourceId = "source_id"
				case targetId = "target_id"
				case businessId = "business_id"
				case sourceContent = "source_content"
				case nativeUri = "native_uri"
			}
		}

		enum CodingKeys: String, CodingKey {
			case id, user, item
			case atTime = "at_time"
		}
	}
}

public struct LikeMessageResult: Decodable, Sendable {
	public let total: LikeTotal?
	public let latest: LikeLatest?

	public struct LikeTotal: Decodable, Sendable {
		public let cursor: ReplyMessageResult.MsgCursor?
		public let items: [LikeMsgItem]?
	}

	public struct LikeLatest: Decodable, Sendable {
		public let items: [LikeMsgItem]?
	}

	public struct LikeMsgItem: Decodable, Sendable, Identifiable {
		public let id: Int
		public let users: [MsgUser]?
		public let item: LikeItem?
		public let counts: Int?
		public let likeTime: Int?

		public struct LikeItem: Decodable, Sendable {
			public let itemId: Int?
			public let title: String?
			public let uri: String?
			public let type: String?
			public let business: String?
			public let image: String?
			public let nativeUri: String?
			public let desc: String?

			enum CodingKeys: String, CodingKey {
				case title, uri, type, business, image, desc
				case itemId = "item_id"
				case nativeUri = "native_uri"
			}
		}

		enum CodingKeys: String, CodingKey {
			case id, users, item, counts
			case likeTime = "like_time"
		}
	}
}

public struct IMUserInfo: Decodable, Sendable {
	public let mid: Int
	public let name: String?
	public let face: String?

	enum CodingKeys: String, CodingKey {
		case mid, uid, name, uname, face
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		mid = (try? container.decode(Int.self, forKey: .mid))
			?? (try? container.decode(Int.self, forKey: .uid))
			?? 0
		name = (try? container.decode(String.self, forKey: .name))
			?? (try? container.decode(String.self, forKey: .uname))
		face = try? container.decode(String.self, forKey: .face)
	}
}

public struct MsgUser: Decodable, Sendable {
	public let mid: Int
	public let nickname: String?
	public let avatar: String?

	public var displayName: String { nickname ?? "uid:\(mid)" }
	public var avatarURL: String { avatar?.httpsURL ?? "" }

	enum CodingKeys: String, CodingKey {
		case mid, nickname, avatar, face
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		mid = (try? container.decode(Int.self, forKey: .mid)) ?? 0
		nickname = try? container.decode(String.self, forKey: .nickname)
		let decodedAvatar = try? container.decode(String.self, forKey: .avatar)
		let decodedFace = try? container.decode(String.self, forKey: .face)
		avatar = decodedAvatar ?? decodedFace
	}
}

extension String {
	public var httpsURL: String {
		if hasPrefix("//") { return "https:" + self }
		if hasPrefix("http://") { return "https://" + dropFirst("http://".count) }
		return self
	}

	private static let bvIDRegex = try? NSRegularExpression(
		pattern: #"(?<![A-Za-z0-9])([Bb][Vv][A-HJ-NP-Za-km-z1-9]{10})(?![A-Za-z0-9])"#
	)

	public var bvIDs: [String] {
		guard let regex = Self.bvIDRegex else { return [] }
		let ns = self as NSString
		guard ns.length >= 12 else { return [] }
		return regex
			.matches(in: self, range: NSRange(location: 0, length: ns.length))
			.map { ns.substring(with: $0.range) }
	}

	public func biliResized(toPixel px: CGSize, crop: Bool = false) -> String {
		let normalized = httpsURL
		guard normalized.contains("hdslb.com") || normalized.contains("biliimg.com"),
			  px.width >= 1, px.height >= 1,
			  let width = Int(exactly: px.width.rounded()),
			  let height = Int(exactly: px.height.rounded()) else { return normalized }
		let base = normalized.firstIndex(of: "@").map { String(normalized[..<$0]) } ?? normalized
		let box = "\(width)w_\(height)h"
		return "\(base)@\(box)\(crop ? "_1c" : "").webp"
	}
}

public struct SystemNotifyResult: Decodable, Sendable {
	public let systemNotifyList: [SystemNotifyItem]?

	public struct ParsedContent: Equatable, Sendable {
		public let text: String
		public let url: String?
		public let linkLabel: String?
	}

	public struct Source: Decodable, Sendable {
		public let name: String?
		public let logo: String?
	}

	public struct Publisher: Decodable, Sendable {
		public let mid: Int?
		public let name: String?
		public let face: String?

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: PublisherCodingKeys.self)
			mid = SystemNotifyResult.decodeInt(container, forKey: .mid)
			name = try? container.decodeIfPresent(String.self, forKey: .name)
			face = try? container.decodeIfPresent(String.self, forKey: .face)
		}
	}

	private enum PublisherCodingKeys: String, CodingKey {
		case mid, name, face
	}

	public struct SystemNotifyItem: Decodable, Sendable, Identifiable {
		public let id: Int
		public let cursor: Int?
		public let title: String?
		public let content: String?
		public let displayContent: String
		public let notifyTime: Int?
		public let timeAtText: String?
		public let type: Int?
		public let isStation: Bool?
		public let cardType: Int?
		public let cardBrief: String?
		public let mcCode: String?
		public let mcId: Int?
		public let url: String?
		public let jumpUri: String?
		public let resolvedURL: String?
		public let linkLabel: String?
		public let source: Source?
		public let publisher: Publisher?

		public var displayTitle: String {
			for candidate in [title, source?.name, publisher?.name] {
				if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
					return trimmed
				}
			}
			return String(localized: "System")
		}

		public var avatarURL: String? {
			// Skip unusable values ("null", relative paths, the noface placeholder) so a later candidate can win.
			for candidate in [source?.logo, publisher?.face] {
				guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
					  !trimmed.isEmpty else { continue }
				let https = trimmed.httpsURL
				guard let url = URL(string: https),
					  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
					  let host = url.host, !host.isEmpty,
					  !https.localizedCaseInsensitiveContains("noface") else { continue }
				return https
			}
			return nil
		}

		public var timestampText: String? {
			if let notifyTime { return FormatUtils.timeAgo(from: notifyTime) }
			guard let timeAtText = timeAtText?.trimmingCharacters(in: .whitespacesAndNewlines),
				  !timeAtText.isEmpty else { return nil }
			return timeAtText
		}

		public var actionURL: URL? {
			resolvedURL.flatMap(URL.init(string:))
		}

		enum CodingKeys: String, CodingKey {
			case id, cursor, title, content, type, url, source, publisher
			case notifyTime = "notify_time"
			case timeAt = "time_at"
			case isStation = "is_station"
			case cardType = "card_type"
			case cardBrief = "card_brief"
			case mcCode = "mc"
			case mcId = "mc_id"
			case jumpUri = "jump_uri"
			case cardUri = "card_uri"
			case cardLinkUri = "card_link_uri"
			case notifyCursor = "notify_cursor"
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			let decodedCursor = SystemNotifyResult.decodeInt(container, forKey: .cursor)
				?? SystemNotifyResult.decodeInt(container, forKey: .notifyCursor)
			cursor = decodedCursor
			title = try? container.decodeIfPresent(String.self, forKey: .title)
			let rawContent = try? container.decodeIfPresent(String.self, forKey: .content)
			content = rawContent
			let rawTimeAtText = try? container.decodeIfPresent(String.self, forKey: .timeAt)
			timeAtText = rawTimeAtText
			notifyTime = SystemNotifyResult.decodeTimestamp(container, forKey: .notifyTime)
				?? SystemNotifyResult.decodeTimestamp(container, forKey: .timeAt)
				?? SystemNotifyResult.parseShanghaiTimestamp(rawTimeAtText)
			type = SystemNotifyResult.decodeInt(container, forKey: .type)
			isStation = SystemNotifyResult.decodeBool(container, forKey: .isStation)
			cardType = SystemNotifyResult.decodeInt(container, forKey: .cardType)
			cardBrief = try? container.decodeIfPresent(String.self, forKey: .cardBrief)
			mcCode = SystemNotifyResult.decodeStringOrInt(container, forKey: .mcCode)
			mcId = SystemNotifyResult.decodeInt(container, forKey: .mcId)
			let directURL = SystemNotifyResult.nonEmptyString(container, forKey: .url)
			let directJump = SystemNotifyResult.nonEmptyString(container, forKey: .jumpUri)
				?? SystemNotifyResult.nonEmptyString(container, forKey: .cardLinkUri)
				?? SystemNotifyResult.nonEmptyString(container, forKey: .cardUri)
			url = directURL
			jumpUri = directJump
			source = try? container.decodeIfPresent(Source.self, forKey: .source)
			publisher = try? container.decodeIfPresent(Publisher.self, forKey: .publisher)
			let parsed = SystemNotifyResult.parseContent(rawContent)
			displayContent = parsed.text
			linkLabel = parsed.linkLabel
			resolvedURL = BiliIMMessageParser.normalizeURL(directURL ?? directJump ?? parsed.url)
			id = SystemNotifyResult.decodeInt(container, forKey: .id)
				?? decodedCursor
				?? SystemNotifyResult.stableNotifyID(title: title, content: rawContent, timeAt: rawTimeAtText)
		}
	}

	enum CodingKeys: String, CodingKey {
		case systemNotifyList = "system_notify_list"
		case items
	}

	public init(from decoder: any Decoder) throws {
		if let single = try? decoder.singleValueContainer(), single.decodeNil() {
			systemNotifyList = []
			return
		}
		if let directItems = try? decoder.singleValueContainer().decode([SystemNotifyItem].self) {
			systemNotifyList = directItems
			return
		}
		guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
			systemNotifyList = []
			return
		}
		if let list = try? container.decode([SystemNotifyItem].self, forKey: .systemNotifyList) {
			systemNotifyList = list
		} else if let list = try? container.decode([SystemNotifyItem].self, forKey: .items) {
			systemNotifyList = list
		} else {
			systemNotifyList = []
		}
	}
}

extension SystemNotifyResult {
	private static let markdownLinkRegex = try? NSRegularExpression(
		pattern: "\\[([^\\]\\n]+)\\]\\(((?:https?:|//|bilibili://)[^)\\s]+)\\)"
	)

	public static func parseContent(_ raw: String?) -> ParsedContent {
		guard let raw else { return ParsedContent(text: "", url: nil, linkLabel: nil) }
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return ParsedContent(text: "", url: nil, linkLabel: nil) }

		if let fullDict = BiliIMMessageParser.parseJSONObject(from: trimmed) as? [String: Any] {
			let directURL = BiliIMMessageParser.extractActionURL(from: fullDict)
			let directLabel = BiliIMMessageParser.firstString(in: fullDict, keys: ["text", "title", "name", "label"])
			let body = BiliIMMessageParser.firstString(
				in: fullDict, keys: ["content", "text", "desc", "summary", "brief", "title"]
			) ?? ""
			let nested = parseInlineMarkup(body)
			return ParsedContent(
				text: nested.text.isEmpty ? (directLabel ?? "") : nested.text,
				url: directURL ?? nested.url,
				linkLabel: nested.linkLabel ?? (directURL != nil ? directLabel : nil)
			)
		}
		if let fullArray = BiliIMMessageParser.parseJSONObject(from: trimmed) as? [Any],
		   case .systemNotice(let text, let url) = BiliIMMessageParser.parseNoticeSegments(
			   fullArray, fallbackURL: nil
		   ) {
			return ParsedContent(
				text: text == String(localized: "[Notification]") ? "" : text,
				url: url,
				linkLabel: nil
			)
		}
		if BiliIMMessageParser.looksLikeTruncatedJSON(trimmed) {
			let extracted = BiliIMMessageParser.extractFirstTruncatedField(from: trimmed) ?? ""
			return ParsedContent(
				text: extracted,
				url: BiliIMMessageParser.extractFirstURL(in: trimmed),
				linkLabel: nil
			)
		}
		return parseInlineMarkup(trimmed)
	}

	private static func parseInlineMarkup(_ input: String) -> ParsedContent {
		var foundURL: String?
		var foundLabel: String?
		var text = replaceDoubleBraceLinks(in: input, url: &foundURL, label: &foundLabel)
		text = replaceEmbeddedJSONTokens(in: text, url: &foundURL, label: &foundLabel)
		text = replaceMarkdownLinks(in: text, url: &foundURL, label: &foundLabel)
		if foundURL == nil { foundURL = BiliIMMessageParser.extractFirstURL(in: text) }
		return ParsedContent(
			text: normalizeLines(text),
			url: foundURL.flatMap(BiliIMMessageParser.normalizeURL),
			linkLabel: foundLabel
		)
	}

	private static func replaceDoubleBraceLinks(
		in input: String, url: inout String?, label: inout String?
	) -> String {
		guard input.contains("#{") else { return input }
		let chars = Array(input)
		var output = ""
		output.reserveCapacity(chars.count)
		var index = 0
		while index < chars.count {
			if chars[index] == "#", index + 1 < chars.count, chars[index + 1] == "{",
			   let firstEnd = findMatchingBrace(in: chars, from: index + 1),
			   firstEnd + 1 < chars.count, chars[firstEnd + 1] == "{",
			   let secondEnd = findMatchingBrace(in: chars, from: firstEnd + 1) {
				let rawLabel = stripQuotes(String(chars[(index + 2) ..< firstEnd]))
				let secondBrace = String(chars[(firstEnd + 1) ... secondEnd])
				if let resolved = resolveDoubleBraceTarget(secondBrace) {
					if url == nil, let resolvedURL = resolved {
						url = resolvedURL
						if !rawLabel.isEmpty { label = rawLabel }
					}
					output.append(rawLabel)
					index = secondEnd + 1
					continue
				}
			}
			output.append(chars[index])
			index += 1
		}
		return output
	}

	private static func resolveDoubleBraceTarget(_ secondBrace: String) -> String?? {
		if let dict = BiliIMMessageParser.parseJSONObject(from: secondBrace) as? [String: Any],
		   isNotificationTokenDict(dict) {
			let resolved = BiliIMMessageParser.extractActionURL(from: dict)
				?? BiliIMMessageParser.firstString(in: dict, keys: ["all_uri", "web_uri", "ios", "ios_uri"])
					.flatMap(BiliIMMessageParser.normalizeURL)
			return .some(resolved)
		}
		guard secondBrace.count >= 2 else { return nil }
		let inner = String(secondBrace.dropFirst().dropLast())
		guard let normalized = BiliIMMessageParser.normalizeURL(stripQuotes(inner)) else { return nil }
		return .some(normalized)
	}

	private static func replaceEmbeddedJSONTokens(
		in input: String, url: inout String?, label: inout String?
	) -> String {
		guard input.contains("{") else { return input }
		let chars = Array(input)
		var output = ""
		output.reserveCapacity(chars.count)
		var index = 0
		while index < chars.count {
			let hasHash = chars[index] == "#" && index + 1 < chars.count && chars[index + 1] == "{"
			let start = hasHash ? index + 1 : index
			if chars[start] == "{", let end = findMatchingBrace(in: chars, from: start),
			   let dict = BiliIMMessageParser.parseJSONObject(from: String(chars[start ... end])) as? [String: Any],
			   isNotificationTokenDict(dict) {
				let tokenLabel = BiliIMMessageParser.firstString(in: dict, keys: ["text", "title", "name", "label"])
					?? ""
				if url == nil, let tokenURL = BiliIMMessageParser.extractActionURL(from: dict) {
					url = tokenURL
					if !tokenLabel.isEmpty { label = tokenLabel }
				}
				output.append(tokenLabel)
				index = end + 1 + (hasHash && end + 1 < chars.count && chars[end + 1] == "#" ? 1 : 0)
				continue
			}
			output.append(chars[index])
			index += 1
		}
		return output
	}

	private static func replaceMarkdownLinks(
		in input: String, url: inout String?, label: inout String?
	) -> String {
		guard let regex = markdownLinkRegex else { return input }
		let nsInput = input as NSString
		let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
		guard !matches.isEmpty else { return input }
		let result = NSMutableString(string: input)
		var firstURL: String?
		var firstLabel: String?
		for match in matches.reversed() {
			let textPart = nsInput.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
			let urlPart = nsInput.substring(with: match.range(at: 2))
			if let normalized = BiliIMMessageParser.normalizeURL(urlPart) {
				firstURL = normalized
				firstLabel = textPart.isEmpty ? nil : textPart
			}
			result.replaceCharacters(in: match.range, with: textPart)
		}
		if url == nil, let firstURL {
			url = firstURL
			label = firstLabel
		}
		return result as String
	}

	private static func findMatchingBrace(in chars: [Character], from start: Int) -> Int? {
		var depth = 0
		var inString = false
		var escaped = false
		for idx in start ..< chars.count {
			let char = chars[idx]
			if escaped { escaped = false; continue }
			if inString {
				if char == "\\" { escaped = true } else if char == "\"" { inString = false }
				continue
			}
			if char == "\"" { inString = true } else if char == "{" { depth += 1 } else if char == "}" {
				depth -= 1
				if depth == 0 { return idx }
			}
		}
		return nil
	}

	private static func isNotificationTokenDict(_ dict: [String: Any]) -> Bool {
		let tokenKeys: Set<String> = [
			"web", "url", "uri", "jump_uri", "jump_url", "link", "text", "ios", "android", "app", "name",
		]
		return dict.keys.contains { tokenKeys.contains($0) }
	}

	public static func parseShanghaiTimestamp(_ raw: String?) -> Int? {
		guard let raw else { return nil }
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		if let numeric = Int(trimmed) { return normalizeEpochSeconds(numeric) }

		let normalized = trimmed.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "T", with: " ")
		let sections = normalized.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
		guard sections.count == 2 else { return nil }
		let dateParts = sections[0].split(separator: "-").compactMap { Int($0) }
		let timeParts = sections[1].prefix { $0.isNumber || $0 == ":" }.split(separator: ":").compactMap { Int($0) }
		guard dateParts.count == 3, timeParts.count >= 2 else { return nil }
		let second = timeParts.count >= 3 ? timeParts[2] : 0
		guard (1 ... 12).contains(dateParts[1]), (1 ... 31).contains(dateParts[2]),
			  (0 ... 23).contains(timeParts[0]), (0 ... 59).contains(timeParts[1]),
			  (0 ... 59).contains(second) else { return nil }

		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
		let components = DateComponents(
			year: dateParts[0], month: dateParts[1], day: dateParts[2],
			hour: timeParts[0], minute: timeParts[1], second: second
		)
		return calendar.date(from: components).map { Int($0.timeIntervalSince1970) }
	}

	private static func normalizeEpochSeconds(_ value: Int) -> Int? {
		guard value > 0 else { return nil }
		if value > 4_000_000_000_000 { return value / 1_000_000 }
		if value > 4_000_000_000 { return value / 1_000 }
		return value
	}

	private static func decodeInt<Key: CodingKey>(
		_ container: KeyedDecodingContainer<Key>, forKey key: Key
	) -> Int? {
		if let value = try? container.decode(Int.self, forKey: key) { return value }
		if let value = try? container.decode(Int64.self, forKey: key) { return Int(exactly: value) }
		if let text = try? container.decode(String.self, forKey: key) {
			return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
		}
		return nil
	}

	private static func decodeTimestamp<Key: CodingKey>(
		_ container: KeyedDecodingContainer<Key>, forKey key: Key
	) -> Int? {
		decodeInt(container, forKey: key).flatMap(normalizeEpochSeconds)
	}

	private static func decodeBool<Key: CodingKey>(
		_ container: KeyedDecodingContainer<Key>, forKey key: Key
	) -> Bool? {
		if let value = try? container.decode(Bool.self, forKey: key) { return value }
		return decodeInt(container, forKey: key).map { $0 != 0 }
	}

	private static func decodeStringOrInt<Key: CodingKey>(
		_ container: KeyedDecodingContainer<Key>, forKey key: Key
	) -> String? {
		if let text = nonEmptyString(container, forKey: key) { return text }
		return decodeInt(container, forKey: key).map(String.init)
	}

	private static func nonEmptyString<Key: CodingKey>(
		_ container: KeyedDecodingContainer<Key>, forKey key: Key
	) -> String? {
		guard let text = try? container.decode(String.self, forKey: key) else { return nil }
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? nil : trimmed
	}

	private static func stableNotifyID(title: String?, content: String?, timeAt: String?) -> Int {
		var hash: UInt64 = 14_695_981_039_346_656_037
		for byte in "\(title ?? "")|\(content ?? "")|\(timeAt ?? "")".utf8 {
			hash ^= UInt64(byte)
			hash &*= 1_099_511_628_211
		}
		let positive = Int(bitPattern: UInt(truncatingIfNeeded: hash & 0x7FFF_FFFF_FFFF_FFFF))
		return positive == 0 ? 1 : positive
	}

	private static func stripQuotes(_ raw: String) -> String {
		var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		if result.hasPrefix("\""), result.hasSuffix("\""), result.count >= 2 {
			result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
		}
		return result
	}

	private static func normalizeLines(_ text: String) -> String {
		text.components(separatedBy: .newlines)
			.map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
			.joined(separator: "\n")
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}
}

public struct SessionListResult: Decodable, Sendable {
	public let sessionList: [SessionItem]?
	public let hasMore: Int?

	public struct SessionItem: Decodable, Sendable, Identifiable {
		public let talkerId: Int
		public let sessionType: Int?
		public let atSeqno: Int?
		public let topTs: Int?
		public let groupName: String?
		public let groupCover: String?
		public let isFollow: Int?
		public let isDnd: Int?
		public let ackSeqno: Int?
		public let ackTs: Int?
		public let sessionTs: Int?
		public let unreadCount: Int?
		public let lastMsg: LastMsg?
		public let systemMsgType: Int?
		public let accountInfo: AccountInfo?

		public var id: Int { talkerId }

		public struct LastMsg: Decodable, Sendable {
			public let senderUid: Int?
			public let receiverType: Int?
			public let receiverId: Int?
			public let msgType: Int?
			public let content: String?
			public let msgSeqno: Int?
			public let timestamp: Int?
			public let msgKey: Int?
			public let msgStatus: Int?
			public let notifyCode: String?
			public let displayContent: String

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				senderUid = try container.decodeIfPresent(Int.self, forKey: .senderUid)
				receiverType = try container.decodeIfPresent(Int.self, forKey: .receiverType)
				receiverId = try container.decodeIfPresent(Int.self, forKey: .receiverId)
				msgType = try container.decodeIfPresent(Int.self, forKey: .msgType)
				let rawContent = try container.decodeIfPresent(String.self, forKey: .content)
				content = rawContent
				msgSeqno = try container.decodeIfPresent(Int.self, forKey: .msgSeqno)
				timestamp = try container.decodeIfPresent(Int.self, forKey: .timestamp)
				msgKey = try container.decodeIfPresent(Int.self, forKey: .msgKey)
				msgStatus = try container.decodeIfPresent(Int.self, forKey: .msgStatus)
				notifyCode = try container.decodeIfPresent(String.self, forKey: .notifyCode)
				displayContent = BiliIMMessageParser.previewText(
					msgType: msgType,
					rawContent: rawContent
				)
			}

			enum CodingKeys: String, CodingKey {
				case content, timestamp
				case senderUid = "sender_uid"
				case receiverType = "receiver_type"
				case receiverId = "receiver_id"
				case msgType = "msg_type"
				case msgSeqno = "msg_seqno"
				case msgKey = "msg_key"
				case msgStatus = "msg_status"
				case notifyCode = "notify_code"
			}
		}

		public struct AccountInfo: Decodable, Sendable {
			public let name: String?
			public let face: String?
		}

		enum CodingKeys: String, CodingKey {
			case talkerId = "talker_id"
			case sessionType = "session_type"
			case atSeqno = "at_seqno"
			case topTs = "top_ts"
			case groupName = "group_name"
			case groupCover = "group_cover"
			case isFollow = "is_follow"
			case isDnd = "is_dnd"
			case ackSeqno = "ack_seqno"
			case ackTs = "ack_ts"
			case sessionTs = "session_ts"
			case unreadCount = "unread_count"
			case lastMsg = "last_msg"
			case systemMsgType = "system_msg_type"
			case accountInfo = "account_info"
		}
	}

	enum CodingKeys: String, CodingKey {
		case sessionList = "session_list"
		case hasMore = "has_more"
	}
}

public struct SessionMsgsResult: Decodable, Sendable {
	public let messages: [ChatMessage]?
	public let hasMore: Int?
	public let minSeqno: Int?
	public let maxSeqno: Int?

	public struct ChatMessage: Decodable, Sendable, Identifiable {
		public let senderUid: Int?
		public let receiverId: Int?
		public let msgType: Int?
		public let content: String?
		public let msgSeqno: Int?
		public let timestamp: Int?
		public let msgKey: Int?
		public let msgStatus: Int?

		public var id: Int { msgKey ?? msgSeqno ?? 0 }

		public var textContent: String {
			guard let content, let data = content.data(using: .utf8),
				  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
				return content ?? ""
			}
			return json["content"] as? String ?? content
		}

		public var imageURL: String? {
			guard msgType == 2, let content, let data = content.data(using: .utf8),
				  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
				return nil
			}
			return json["url"] as? String
		}

		public var cardInfo: (title: String, subtitle: String?, thumb: String?, url: String?)? {
			guard msgType != 1, msgType != 2, msgType != 5,
				  let content, let data = content.data(using: .utf8),
				  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
				  let title = (json["title"] as? String) ?? (json["headline"] as? String),
				  !title.isEmpty else {
				return nil
			}
			let subtitle = (json["text"] as? String)
				?? (json["desc"] as? String)
				?? (json["source_desc"] as? String)
				?? (json["author"] as? String)
			let thumb = (json["thumb"] as? String)
				?? (json["cover"] as? String)
				?? (json["pic"] as? String)
				?? (json["image_url"] as? String)
			let url = (json["url"] as? String)
				?? (json["jump_uri"] as? String)
				?? (json["jump_url"] as? String)
			return (title, subtitle, thumb, url)
		}

		enum CodingKeys: String, CodingKey {
			case content, timestamp
			case senderUid = "sender_uid"
			case receiverId = "receiver_id"
			case msgType = "msg_type"
			case msgSeqno = "msg_seqno"
			case msgKey = "msg_key"
			case msgStatus = "msg_status"
		}
	}

	enum CodingKeys: String, CodingKey {
		case messages
		case hasMore = "has_more"
		case minSeqno = "min_seqno"
		case maxSeqno = "max_seqno"
	}
}

public struct SendMsgResult: Decodable, Sendable {
	public let msgKey: Int?

	enum CodingKeys: String, CodingKey {
		case msgKey = "msg_key"
	}
}

// MARK: - User Space Extra

public struct RelationStatResult: Decodable, Sendable {
	public let mid: Int?
	public let following: Int?
	public let follower: Int?
	public let whisper: Int?
	public let black: Int?
}

public struct UpStatResult: Decodable, Sendable {
	public let likes: Int?
	public let archive: ArchiveView?

	public struct ArchiveView: Decodable, Sendable {
		public let view: Int?
	}
}

public struct UserVideoResult: Decodable, Sendable {
	public let list: VideoList?
	public let page: PageInfo?

	public struct VideoList: Decodable, Sendable {
		public let vlist: [UserVideoItem]?
	}

	public struct UserVideoItem: Decodable, Sendable, Identifiable {
		public let aid: Int
		public let bvid: String?
		public let title: String
		public let pic: String?
		public let length: String?
		public let play: Int?
		public let comment: Int?
		public let created: Int?
		public let description: String?

		public var id: Int { aid }
	}

	public struct PageInfo: Decodable, Sendable {
		public let pn: Int?
		public let ps: Int?
		public let count: Int?
	}
}

// MARK: - Rankings

public struct RankingResult: Decodable, Sendable {
	public let list: [RankItem]?
	public let note: String?

	public struct RankItem: Decodable, Sendable, Identifiable {
		public let aid: Int
		public let bvid: String
		public let title: String
		public let pic: String
		public let cover43: String?
		public let duration: Int?
		public let dimension: VideoInfo.Dimension?
		public let owner: VideoInfo.VideoOwner?
		public let stat: VideoInfo.VideoStat?
		public let score: Int?
		public let tname: String?

		public var id: Int { aid }

		public var mobileCoverURL: String? { MobileCoverSelection.firstUsable(cover43) }
	}
}

// MARK: - Emotes & Comment Images

public struct EmoteMeta: Decodable, Sendable {
	public let size: Int?
	public let alias: String?
}

public struct EmotePanelResult: Decodable, Sendable {
	public let packages: [EmotePackage]?

	public struct EmotePackage: Decodable, Sendable, Identifiable {
		public let id: Int
		public let text: String?
		public let url: String?
		public let type: Int?
		public let emote: [EmoteItem]?

		public var isTextPackage: Bool { type == 4 }

		public var usesLargeStickerGrid: Bool {
			type == 2 || type == 3 || (emote?.contains(where: \.isLargeSticker) ?? false)
		}

		public struct EmoteItem: Decodable, Sendable, Identifiable {
			public let id: Int
			public let text: String
			public let url: String
			public let type: Int?
			public let meta: EmoteMeta?

			public var isLargeSticker: Bool { meta?.size == 2 }

			public func hasImage(inTextPackage: Bool) -> Bool {
				!inTextPackage && type != 4 && !url.isEmpty
			}

			private enum CodingKeys: String, CodingKey { case id, text, url, type, meta }

			public init(from decoder: any Decoder) throws {
				let values = try decoder.container(keyedBy: CodingKeys.self)
				id = try values.decode(Int.self, forKey: .id)
				text = try values.decode(String.self, forKey: .text)
				url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
				type = try values.decodeIfPresent(Int.self, forKey: .type)
				meta = try values.decodeIfPresent(EmoteMeta.self, forKey: .meta)
			}
		}
	}
}

public struct BFSUploadResult: Decodable, Sendable {
	public let imageUrl: String
	public let imageWidth: Double?
	public let imageHeight: Double?

	enum CodingKeys: String, CodingKey {
		case imageUrl = "image_url"
		case imageWidth = "image_width"
		case imageHeight = "image_height"
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		imageUrl = try container.decode(String.self, forKey: .imageUrl)
		imageWidth = (try? container.decodeIfPresent(Double.self, forKey: .imageWidth))
			?? (try? container.decodeIfPresent(Int.self, forKey: .imageWidth)).map(Double.init)
		imageHeight = (try? container.decodeIfPresent(Double.self, forKey: .imageHeight))
			?? (try? container.decodeIfPresent(Int.self, forKey: .imageHeight)).map(Double.init)
	}
}

public struct ComposedPicture: Sendable, Equatable {
	public let imgSrc: String
	public let width: Double
	public let height: Double

	public var asJSONObject: [String: Any] {
		["img_src": imgSrc, "img_width": width, "img_height": height]
	}
}

public struct DynamicDetailResult: Decodable, Sendable {
	public let item: DynamicFeedResult.DynamicItem?
}

extension DynamicFeedResult.DynamicItem {
	public var articleCvid: Int? {
		if basic?.commentType == 12, let idStr = basic?.commentIdStr, let cvid = Int(idStr) {
			return cvid
		}
		let jump = modules?.moduleDynamic?.major?.article?.jumpUrl ?? ""
		if let range = jump.range(of: "cv[0-9]+", options: .regularExpression),
		   let cvid = Int(jump[range].dropFirst(2)) {
			return cvid
		}
		return nil
	}
}

public struct ArticleViewInfo: Decodable, Sendable {
	public let title: String?
	public let authorName: String?
	public let mid: Int?
	public let bannerUrl: String?
	public let like: Int?
	public let stats: ArticleStats?

	public struct ArticleStats: Decodable, Sendable {
		public let view: Int?
		public let like: Int?
		public let reply: Int?
	}

	enum CodingKeys: String, CodingKey {
		case title, stats, mid, like
		case authorName = "author_name"
		case bannerUrl = "banner_url"
	}
}

// MARK: - PGC Season (Bangumi / Anime detail)

public struct PGCSeasonInfo: Decodable, Sendable {
	public let seasonId: Int?
	public let type: Int?
	public let title: String?
	public let cover: String?
	public let evaluate: String?
	public let subtitle: String?
	public let rating: Rating?
	public let stat: Stat?
	public let newEp: NewEP?
	public let episodes: [Episode]?
	public let sections: [Section]?
	public let seasons: [SeasonBrief]?
	public let styles: [String]?
	public let areas: [Area]?
	public let userStatus: UserStatus?

	public struct Section: Decodable, Sendable {
		public let id: Int?
		public let title: String?
		public let type: Int?
		public let episodes: [Episode]?
	}

	public var allEpisodes: [Episode] {
		var combined = episodes ?? []
		if let sections {
			for section in sections {
				if let sectionEpisodes = section.episodes {
					combined.append(contentsOf: sectionEpisodes)
				}
			}
		}
		return combined
	}

	public func episode(withId episodeId: Int) -> Episode? {
		if let mainMatch = episodes?.first(where: { $0.id == episodeId }) {
			return mainMatch
		}
		if let sections {
			for section in sections {
				if let sectionMatch = section.episodes?.first(where: { $0.id == episodeId }) {
					return sectionMatch
				}
			}
		}
		return nil
	}

	public struct UserStatus: Decodable, Sendable {
		public let follow: Int?
		public let followStatus: Int?
		public let progress: WatchProgress?

		public var isFollowed: Bool { (follow ?? 0) != 0 }

		enum CodingKeys: String, CodingKey {
			case follow, progress
			case followStatus = "follow_status"
		}

		public struct WatchProgress: Decodable, Sendable {
			public let lastEpId: Int?
			public let lastEpIndex: String?
			public let lastTime: Int?

			enum CodingKeys: String, CodingKey {
				case lastEpId = "last_ep_id"
				case lastEpIndex = "last_ep_index"
				case lastTime = "last_time"
			}
		}
	}

	public struct Rating: Decodable, Sendable {
		public let score: Double?
		public let count: Int?
	}

	public struct Stat: Decodable, Sendable {
		public let views: Int?
		public let danmakus: Int?
		public let favorites: Int?
	}

	public struct NewEP: Decodable, Sendable {
		public let desc: String?
	}

	public struct Episode: Decodable, Sendable, Identifiable {
		public let id: Int
		public let aid: Int?
		public let cid: Int?
		public let bvid: String?
		public let title: String?
		public let longTitle: String?
		public let cover: String?
		public let badge: String?
		public let skip: SkipInfo?

		public struct SkipInfo: Decodable, Sendable {
			public let op: SkipRange?
			public let ed: SkipRange?

			public struct SkipRange: Decodable, Sendable {
				public let start: Int?
				public let end: Int?
			}
		}

		public var indexLabel: String {
			guard let title, !title.isEmpty else { return "EP" }
			return Int(title) != nil ? "第\(title)话" : title
		}

		public var displayTitle: String {
			if let longTitle, !longTitle.isEmpty {
				return "\(indexLabel) \(longTitle)"
			}
			return indexLabel
		}

		enum CodingKeys: String, CodingKey {
			case id, aid, cid, bvid, title, cover, badge, skip
			case longTitle = "long_title"
		}
	}

	public struct SeasonBrief: Decodable, Sendable, Identifiable {
		public let seasonId: Int
		public let seasonTitle: String?
		public let cover: String?

		public var id: Int { seasonId }

		enum CodingKeys: String, CodingKey {
			case cover
			case seasonId = "season_id"
			case seasonTitle = "season_title"
		}
	}

	public struct Area: Decodable, Sendable {
		public let name: String?
	}

	enum CodingKeys: String, CodingKey {
		case type, title, cover, evaluate, subtitle, rating, stat, episodes, seasons, styles, areas
		case section, sections
		case seasonId = "season_id"
		case newEp = "new_ep"
		case userStatus = "user_status"
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		seasonId = try container.decodeIfPresent(Int.self, forKey: .seasonId)
		type = try container.decodeIfPresent(Int.self, forKey: .type)
		title = try container.decodeIfPresent(String.self, forKey: .title)
		cover = try container.decodeIfPresent(String.self, forKey: .cover)
		evaluate = try container.decodeIfPresent(String.self, forKey: .evaluate)
		subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
		rating = try container.decodeIfPresent(Rating.self, forKey: .rating)
		stat = try container.decodeIfPresent(Stat.self, forKey: .stat)
		newEp = try container.decodeIfPresent(NewEP.self, forKey: .newEp)
		episodes = try container.decodeIfPresent([Episode].self, forKey: .episodes)
		let singularSections = try? container.decodeIfPresent([Section].self, forKey: .section)
		let pluralSections = try? container.decodeIfPresent([Section].self, forKey: .sections)
		sections = singularSections ?? pluralSections
		seasons = try container.decodeIfPresent([SeasonBrief].self, forKey: .seasons)
		styles = try container.decodeIfPresent([String].self, forKey: .styles)
		areas = try container.decodeIfPresent([Area].self, forKey: .areas)
		userStatus = try container.decodeIfPresent(UserStatus.self, forKey: .userStatus)
	}
}

public struct DynamicReactionResult: Decodable, Sendable {
	public let items: [ReactionItem]
	public let hasMore: Bool
	public let offset: String?
	public let total: Int?

	enum CodingKeys: String, CodingKey {
		case items, offset, total
		case hasMore = "has_more"
	}

	public struct ReactionItem: Decodable, Sendable {
		public let mid: String?
		public let name: String?
		public let face: String?
		public let action: String?
		public let desc: String?
		public let attend: Int?

		public var numericMID: Int? { mid.flatMap(Int.init) }

		private enum CodingKeys: String, CodingKey {
			case mid, name, face, action, desc, attend
		}

		public init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			if let value = try? container.decode(String.self, forKey: .mid) {
				mid = value
			} else if let value = try? container.decode(Int64.self, forKey: .mid) {
				mid = String(value)
			} else {
				mid = nil
			}
			name = try? container.decode(String.self, forKey: .name)
			face = try? container.decode(String.self, forKey: .face)
			action = try? container.decode(String.self, forKey: .action)
			desc = try? container.decode(String.self, forKey: .desc)
			attend = try? container.decode(Int.self, forKey: .attend)
		}
	}
}

public struct RelationTag: Decodable, Sendable, Identifiable {
	public let tagid: Int
	public let name: String?
	public let count: Int?

	public var id: Int { tagid }
}

public struct RelationTagCreated: Decodable, Sendable {
	public let tagid: Int?
}

public struct SpaceArchive: Decodable, Sendable, Identifiable {
	public let aid: Int
	public let bvid: String?
	public let title: String?
	public let pic: String?
	public let duration: Int?
	public let dimension: VideoInfo.Dimension?
	public let owner: Owner?
	public let stat: Stat?

	public var id: Int { aid }

	public struct Owner: Decodable, Sendable {
		public let mid: Int?
		public let name: String?
	}

	public struct Stat: Decodable, Sendable {
		public let view: Int?
	}
}

public struct SpaceLikeResult: Decodable, Sendable {
	public let list: [SpaceArchive]?
}

public struct UserArticlesResult: Decodable, Sendable {
	public let articles: [UserArticle]?
	public let count: Int?

	public struct UserArticle: Decodable, Sendable, Identifiable {
		public let id: Int
		public let title: String?
		public let summary: String?
		public let bannerUrl: String?
		public let imageUrls: [String]?
		public let publishTime: Int?
		public let stats: Stats?

		public struct Stats: Decodable, Sendable {
			public let view: Int?
		}

		enum CodingKeys: String, CodingKey {
			case id, title, summary, stats
			case bannerUrl = "banner_url"
			case imageUrls = "image_urls"
			case publishTime = "publish_time"
		}
	}
}

public struct BangumiFollowResult: Decodable, Sendable {
	public let list: [FollowedBangumi]?
	public let total: Int?

	public struct FollowedBangumi: Decodable, Sendable, Identifiable, Equatable {
		public let seasonId: Int
		public let title: String?
		public let cover: String?
		public let newEpShow: String?
		public let progressText: String?
		public let followStatus: Int?
		public let seasonTypeName: String?
		public let badge: String?
		public let isFinish: Int?
		public let totalCount: Int?
		public let lastEpId: Int?

		public var id: Int { seasonId }

		enum CodingKeys: String, CodingKey {
			case title, cover, progress, badge
			case seasonId = "season_id"
			case newEp = "new_ep"
			case followStatus = "follow_status"
			case seasonTypeName = "season_type_name"
			case isFinish = "is_finish"
			case totalCount = "total_count"
		}

		public enum NestedKeys: String, CodingKey {
			case indexShow = "index_show"
			case lastEpId = "last_ep_id"
		}

		public init(
			seasonId: Int,
			title: String? = nil,
			cover: String? = nil,
			newEpShow: String? = nil,
			progressText: String? = nil,
			followStatus: Int? = nil,
			seasonTypeName: String? = nil,
			badge: String? = nil,
			isFinish: Int? = nil,
			totalCount: Int? = nil,
			lastEpId: Int? = nil
		) {
			self.seasonId = seasonId
			self.title = title
			self.cover = cover
			self.newEpShow = newEpShow
			self.progressText = progressText
			self.followStatus = followStatus
			self.seasonTypeName = seasonTypeName
			self.badge = badge
			self.isFinish = isFinish
			self.totalCount = totalCount
			self.lastEpId = lastEpId
		}

		public init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			seasonId = try container.decode(Int.self, forKey: .seasonId)
			title = try? container.decodeIfPresent(String.self, forKey: .title)
			cover = try? container.decodeIfPresent(String.self, forKey: .cover)
			followStatus = try? container.decodeIfPresent(Int.self, forKey: .followStatus)
			seasonTypeName = try? container.decodeIfPresent(String.self, forKey: .seasonTypeName)
			badge = try? container.decodeIfPresent(String.self, forKey: .badge)
			isFinish = try? container.decodeIfPresent(Int.self, forKey: .isFinish)
			totalCount = try? container.decodeIfPresent(Int.self, forKey: .totalCount)
			if let nested = try? container.nestedContainer(keyedBy: NestedKeys.self, forKey: .newEp) {
				newEpShow = try? nested.decodeIfPresent(String.self, forKey: .indexShow)
			} else {
				newEpShow = nil
			}
			if let text = try? container.decodeIfPresent(String.self, forKey: .progress) {
				progressText = text
				lastEpId = nil
			} else if let nested = try? container.nestedContainer(keyedBy: NestedKeys.self, forKey: .progress) {
				progressText = try? nested.decodeIfPresent(String.self, forKey: .indexShow)
				lastEpId = try? nested.decodeIfPresent(Int.self, forKey: .lastEpId)
			} else {
				progressText = nil
				lastEpId = nil
			}
		}
	}
}

extension PlayURLResult.DashInfo {
	public struct FlacInfo: Decodable, Sendable {
		public let display: Bool?
		public let audio: DashStream?
	}

	enum CodingKeys: String, CodingKey {
		case duration, video, audio, flac
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		duration = try container.decodeIfPresent(Int.self, forKey: .duration)
		video = try container.decode([DashStream].self, forKey: .video)
		audio = try container.decodeIfPresent([DashStream].self, forKey: .audio)
		flac = (try? container.decodeIfPresent(FlacInfo.self, forKey: .flac)) ?? nil
	}
}

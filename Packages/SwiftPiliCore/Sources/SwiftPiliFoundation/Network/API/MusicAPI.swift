import CoreGraphics
import Foundation

public enum MusicCoverAspectPolicy {
	public static func isWidescreen(size: CGSize) -> Bool {
		guard size.width.isFinite, size.height.isFinite, size.height > 1 else {
			return false
		}
		return (size.width / size.height) > 1.25
	}
}

public enum MusicAPI {
	public static func detail(musicID: String) async throws(BiliError) -> MusicDetail {
		let trimmed = musicID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else {
			throw .apiError(code: -1, message: String(localized: "Data decode failed"))
		}
		let detail: MusicDetail = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/copyright-music-publicity/bgm/detail",
				params: ["music_id": trimmed]
			)
		)
		guard !detail.musicTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw .apiError(code: -1, message: String(localized: "Data decode failed"))
		}
		return detail
	}

	public static func recommendVideos(
		musicID: String,
		page: Int = 1,
		pageSize: Int = 20
	) async throws(BiliError) -> [MusicRecommendVideo] {
		let trimmed = musicID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return [] }
		let response: MusicRecommendListResponse = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/copyright-music-publicity/bgm/recommend_list",
				params: [
					"music_id": trimmed,
					"pn": String(max(1, page)),
					"ps": String(max(1, pageSize)),
				]
			)
		)
		return (response.list ?? []).filter { $0.videoID != nil && !$0.cleanTitle.isEmpty }
	}
}

private struct MusicRecommendListResponse: Decodable, Sendable {
	let list: [MusicRecommendVideo]?
}

public struct MusicRecommendVideo: Decodable, Sendable, Identifiable, Equatable {
	public let aid: Int?
	public let bvid: String?
	public let cid: Int?
	public let cover: String?
	public let title: String?
	public let mid: Int?
	public let upNickName: String?
	public let play: Int?
	public let danmu: Int?
	public let duration: Int?
	public let label: String?

	public var id: String {
		if let bvid = normalizedBvid { return bvid }
		if let aid, aid > 0 { return "av\(aid)" }
		return "\(title ?? "")-\(mid ?? 0)"
	}

	private var normalizedBvid: String? {
		guard let raw = bvid?.trimmingCharacters(in: .whitespacesAndNewlines),
			  case .bvid(let identified)? = BiliLinkScanner.firstMatch(in: raw),
			  identified == raw
		else { return nil }
		return raw
	}

	public var videoID: VideoID? {
		if let normalizedBvid { return .bvid(normalizedBvid) }
		if let aid, aid > 0 { return .aid(aid) }
		return nil
	}

	public var cleanTitle: String {
		(title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
	}

	public var cleanOwnerName: String {
		(upNickName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
	}

	public var coverURL: String {
		let raw = (cover ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
		return raw.isEmpty ? "" : raw.httpsURL
	}

	public var cleanBadgeLabel: String? {
		let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed?.isEmpty == false ? trimmed : nil
	}

	enum CodingKeys: String, CodingKey {
		case aid
		case bvid
		case cid
		case cover
		case title
		case mid
		case upNickName = "up_nick_name"
		case play
		case danmu
		case duration
		case label
	}
}

public struct MusicDetail: Decodable, Sendable {
	public let musicTitle: String
	public let mvCover: String?
	public let album: String?
	public let musicSource: String?
	public let originArtist: String?
	public let originArtistList: String?
	public let artists: [Artist]?
	public let artistsList: [Artist]?
	public let mvAid: Int?
	public let mvBvid: String?
	public let mvCid: Int?
	public let listenPv: Int?
	public let musicRank: String?

	public struct Artist: Decodable, Sendable, Equatable {
		public let mid: Int?
		public let name: String?
		public let face: String?
		public let identity: String?

		public init(mid: Int?, name: String?, face: String?, identity: String? = nil) {
			self.mid = mid
			self.name = name
			self.face = face
			self.identity = identity
		}

		public var cleanIdentity: String? {
			let trimmed = identity?.trimmingCharacters(in: .whitespacesAndNewlines)
			return trimmed?.isEmpty == false ? trimmed : nil
		}
	}

	public var cleanTitle: String {
		musicTitle.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	public var displayArtists: [Artist] {
		let preferred = artistsList?.filter {
			$0.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
		}
		if let preferred, !preferred.isEmpty { return preferred }
		return artists?.filter { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false } ?? []
	}

	public var artistText: String? {
		if let origin = [originArtistList, originArtist].compactMap({ value -> String? in
			let text = value?.trimmingCharacters(in: .whitespacesAndNewlines)
			return text?.isEmpty == false ? text : nil
		}).first {
			return origin
		}
		let names = displayArtists.compactMap {
			$0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
		}.filter { !$0.isEmpty }
		return names.isEmpty ? nil : names.joined(separator: " / ")
	}

	public var formattedArtistAndTitle: String {
		if let artist = artistText, !artist.isEmpty {
			return "\(artist) - \(cleanTitle)"
		}
		return cleanTitle
	}

	public var inAppSearchKeyword: String {
		if let artist = artistText, !artist.isEmpty, !cleanTitle.localizedCaseInsensitiveContains(artist) {
			return "\(cleanTitle) \(artist)"
		}
		return cleanTitle
	}

	public var cleanRank: String? {
		let trimmed = musicRank?.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed?.isEmpty == false ? trimmed : nil
	}

	public var mvVideoID: VideoID? {
		if let bvid = mvBvid?.trimmingCharacters(in: .whitespacesAndNewlines),
		   case .bvid(let identified)? = BiliLinkScanner.firstMatch(in: bvid), identified == bvid {
			return .bvid(bvid)
		}
		if let mvAid, mvAid > 0 { return .aid(mvAid) }
		return nil
	}

	enum CodingKeys: String, CodingKey {
		case musicTitle = "music_title"
		case mvCover = "mv_cover"
		case album
		case musicSource = "music_source"
		case originArtist = "origin_artist"
		case originArtistList = "origin_artist_list"
		case artists
		case artistsList = "artists_list"
		case mvAid = "mv_aid"
		case mvBvid = "mv_bvid"
		case mvCid = "mv_cid"
		case listenPv = "listen_pv"
		case musicRank = "music_rank"
	}
}

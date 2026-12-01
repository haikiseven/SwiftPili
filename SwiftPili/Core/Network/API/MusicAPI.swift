import CoreGraphics
import Foundation

enum MusicCoverAspectPolicy {
    static func isWidescreen(size: CGSize) -> Bool {
        guard size.width.isFinite, size.height.isFinite, size.height > 1 else {
            return false
        }
        return (size.width / size.height) > 1.25
    }
}

enum MusicAPI {
    static func detail(musicID: String) async throws(BiliError) -> MusicDetail {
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

    static func recommendVideos(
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

struct MusicRecommendVideo: Decodable, Sendable, Identifiable, Equatable {
    let aid: Int?
    let bvid: String?
    let cid: Int?
    let cover: String?
    let title: String?
    let mid: Int?
    let upNickName: String?
    let play: Int?
    let danmu: Int?
    let duration: Int?
    let label: String?

    var id: String {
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

    var videoID: VideoID? {
        if let normalizedBvid { return .bvid(normalizedBvid) }
        if let aid, aid > 0 { return .aid(aid) }
        return nil
    }

    var cleanTitle: String {
        (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var cleanOwnerName: String {
        (upNickName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var coverURL: String {
        let raw = (cover ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "" : raw.httpsURL
    }

    var cleanBadgeLabel: String? {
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

struct MusicDetail: Decodable, Sendable {
    let musicTitle: String
    let mvCover: String?
    let album: String?
    let musicSource: String?
    let originArtist: String?
    let originArtistList: String?
    let artists: [Artist]?
    let artistsList: [Artist]?
    let mvAid: Int?
    let mvBvid: String?
    let mvCid: Int?
    let listenPv: Int?
    let musicRank: String?

    struct Artist: Decodable, Sendable, Equatable {
        let mid: Int?
        let name: String?
        let face: String?
        let identity: String?

        init(mid: Int?, name: String?, face: String?, identity: String? = nil) {
            self.mid = mid
            self.name = name
            self.face = face
            self.identity = identity
        }

        var cleanIdentity: String? {
            let trimmed = identity?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
    }

    var cleanTitle: String {
        musicTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayArtists: [Artist] {
        let preferred = artistsList?.filter {
            $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        if let preferred, !preferred.isEmpty { return preferred }
        return artists?.filter { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false } ?? []
    }

    var artistText: String? {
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

    var formattedArtistAndTitle: String {
        if let artist = artistText, !artist.isEmpty {
            return "\(artist) - \(cleanTitle)"
        }
        return cleanTitle
    }

    var inAppSearchKeyword: String {
        if let artist = artistText, !artist.isEmpty, !cleanTitle.localizedCaseInsensitiveContains(artist) {
            return "\(cleanTitle) \(artist)"
        }
        return cleanTitle
    }

    var cleanRank: String? {
        let trimmed = musicRank?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var mvVideoID: VideoID? {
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

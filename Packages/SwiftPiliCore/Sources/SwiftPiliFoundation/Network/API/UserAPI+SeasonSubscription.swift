import Foundation

public struct ArchiveRelationResult: Decodable, Sendable {
	public let seasonFav: Bool?

	enum CodingKeys: String, CodingKey {
		case seasonFav = "season_fav"
	}

	public init(seasonFav: Bool?) {
		self.seasonFav = seasonFav
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		if let flag = try? container.decodeIfPresent(Bool.self, forKey: .seasonFav) {
			seasonFav = flag
		} else if let number = try? container.decodeIfPresent(Int.self, forKey: .seasonFav) {
			seasonFav = number != 0
		} else {
			seasonFav = nil
		}
	}
}

extension UserAPI {
	public static func collectFavoriteSeason(seasonId: Int) async throws(BiliError) {
		guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
		_ = try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/v3/fav/season/fav",
				method: .post,
				params: [
					"season_id": String(seasonId),
					"platform": "web",
					"csrf": csrf,
				]
			),
			type: EmptyResult.self
		)
	}

	public static func archiveRelation(aid: Int) async throws(BiliError) -> ArchiveRelationResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/web-interface/archive/relation", params: ["aid": String(aid)]),
			type: ArchiveRelationResult.self
		)
	}
}

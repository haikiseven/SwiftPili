import Foundation

public struct VideoStoryboardManifest: Decodable, Sendable {
	public let columns: Int
	public let rows: Int
	public let cellWidth: Int
	public let cellHeight: Int
	public let images: [String]
	public let index: [Double]

	enum CodingKeys: String, CodingKey {
		case columns = "img_x_len"
		case rows = "img_y_len"
		case cellWidth = "img_x_size"
		case cellHeight = "img_y_size"
		case images = "image"
		case index
	}
}

extension VideoAPI {
	public static func getStoryboard(aid: Int, cid: Int) async throws(BiliError) -> VideoStoryboardManifest {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/player/videoshot",
				params: ["aid": String(aid), "cid": String(cid), "index": "1"]
			),
			type: VideoStoryboardManifest.self
		)
	}
}

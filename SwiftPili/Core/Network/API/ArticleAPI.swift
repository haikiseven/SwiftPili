import Foundation

struct ArticleViewInfoDetail: Decodable, Sendable {
    let info: ArticleViewInfo
    let favorited: Bool
    let coinedCount: Int
    let favoriteCount: Int
    let coinCount: Int

    private enum CodingKeys: String, CodingKey {
        case favorite, coin, stats
    }

    private struct ExtraStats: Decodable, Sendable {
        let favorite: Int?
        let coin: Int?
    }

    init(
        info: ArticleViewInfo,
        favorited: Bool = false,
        coinedCount: Int = 0,
        favoriteCount: Int = 0,
        coinCount: Int = 0
    ) {
        self.info = info
        self.favorited = favorited
        self.coinedCount = max(0, coinedCount)
        self.favoriteCount = max(0, favoriteCount)
        self.coinCount = max(0, coinCount)
    }

    init(from decoder: any Decoder) throws {
        info = try ArticleViewInfo(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let boolFav = try? container.decodeIfPresent(Bool.self, forKey: .favorite) {
            favorited = boolFav
        } else if let intFav = try? container.decodeIfPresent(Int.self, forKey: .favorite) {
            favorited = intFav != 0
        } else {
            favorited = false
        }
        if let intCoin = try? container.decodeIfPresent(Int.self, forKey: .coin) {
            coinedCount = max(0, intCoin)
        } else if let boolCoin = try? container.decodeIfPresent(Bool.self, forKey: .coin) {
            coinedCount = boolCoin ? 1 : 0
        } else {
            coinedCount = 0
        }
        let extraStats = try? container.decodeIfPresent(ExtraStats.self, forKey: .stats)
        favoriteCount = max(0, extraStats?.favorite ?? 0)
        coinCount = max(0, extraStats?.coin ?? 0)
    }
}

enum ArticleAPI {
    static func getViewInfo(cvid: Int) async throws(BiliError) -> ArticleViewInfo {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/article/viewinfo",
                params: ["id": String(cvid)]
            ),
            type: ArticleViewInfo.self
        )
    }

    static func getViewInfoDetail(cvid: Int) async throws(BiliError) -> ArticleViewInfoDetail {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/article/viewinfo",
                params: ["id": String(cvid)]
            ),
            type: ArticleViewInfoDetail.self
        )
    }

    static func setLike(cvid: Int, like: Bool) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/article/like",
                method: .post,
                params: ["id": String(cvid), "type": like ? "1" : "2", "csrf": csrf]
            ),
            type: EmptyResult.self
        )
    }

    static func favoriteEndpoint(cvid: Int, favorite: Bool, csrf: String) -> BiliEndpoint {
        BiliEndpoint(
            path: favorite ? "/x/article/favorites/add" : "/x/article/favorites/del",
            method: .post,
            params: ["id": String(cvid), "csrf": csrf],
            headers: ["Referer": "https://www.bilibili.com/read/cv\(cvid)"]
        )
    }

    @discardableResult
    static func setFavorite(cvid: Int, favorite: Bool) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            favoriteEndpoint(cvid: cvid, favorite: favorite, csrf: csrf),
            type: EmptyResult.self
        )
    }

    static func coinEndpoint(cvid: Int, upMid: Int, count: Int = 1, csrf: String) -> BiliEndpoint {
        let clampedCount = min(2, max(1, count))
        return BiliEndpoint(
            path: "/x/web-interface/coin/add",
            method: .post,
            params: [
                "aid": String(cvid),
                "multiply": String(clampedCount),
                "avtype": "2",
                "upid": String(upMid),
                "csrf": csrf,
            ],
            headers: ["Referer": "https://www.bilibili.com/read/cv\(cvid)"]
        )
    }

    @discardableResult
    static func giveCoin(cvid: Int, upMid: Int, count: Int = 1) async throws(BiliError) -> EmptyResult {
        guard let csrf = AuthManager.shared.biliJct else { throw .authRequired }
        return try await BiliAPIClient.shared.request(
            coinEndpoint(cvid: cvid, upMid: upMid, count: count, csrf: csrf),
            type: EmptyResult.self
        )
    }

    static func fetchReadPageHTML(cvid: Int) async throws -> String {
        guard let url = URL(string: "https://www.bilibili.com/read/cv\(cvid)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue(BiliAPIClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliAPIClient.defaultReferer, forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

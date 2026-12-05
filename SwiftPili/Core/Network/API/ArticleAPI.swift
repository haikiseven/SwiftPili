import Foundation

struct ArticleViewInfoDetail: Decodable, Sendable {
    let info: ArticleViewInfo
    let coverURLs: [String]
    let originalCoverURLs: [String]
    let favorited: Bool
    let coinedCount: Int
    let favoriteCount: Int
    let coinCount: Int

    private enum CodingKeys: String, CodingKey {
        case favorite, coin, stats
        case coverURLs = "image_urls"
        case originalCoverURLs = "origin_image_urls"
    }

    private struct ExtraStats: Decodable, Sendable {
        let favorite: Int?
        let coin: Int?
    }

    init(
        info: ArticleViewInfo,
        coverURLs: [String] = [],
        originalCoverURLs: [String] = [],
        favorited: Bool = false,
        coinedCount: Int = 0,
        favoriteCount: Int = 0,
        coinCount: Int = 0
    ) {
        self.info = info
        self.coverURLs = coverURLs
        self.originalCoverURLs = originalCoverURLs
        self.favorited = favorited
        self.coinedCount = max(0, coinedCount)
        self.favoriteCount = max(0, favoriteCount)
        self.coinCount = max(0, coinCount)
    }

    init(from decoder: any Decoder) throws {
        info = try ArticleViewInfo(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        coverURLs = (try? container.decode([String].self, forKey: .coverURLs)) ?? []
        originalCoverURLs = (try? container.decode([String].self, forKey: .originalCoverURLs)) ?? []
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
    struct ReadPage: Sendable {
        let url: URL
        let html: String
    }

    static func readURL(cvid: Int) -> URL? {
        URL(string: "https://www.bilibili.com/read/cv\(cvid)")
    }

    static func getViewInfo(cvid: Int) async throws(BiliError) -> ArticleViewInfo {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/article/viewinfo",
                params: ["id": String(cvid)]
            ),
            type: ArticleViewInfo.self
        )
    }

    static func getViewInfoDetail(
        cvid: Int, authentication: UserAPI.RelationMutationAuthentication?
    ) async throws(BiliError) -> ArticleViewInfoDetail {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/article/viewinfo", params: ["id": String(cvid)], headers: authentication?.headers ?? [:]
            ),
            type: ArticleViewInfoDetail.self,
            cookiePolicy: .isolated
        )
    }

    static func setLike(
        cvid: Int, like: Bool, authentication: UserAPI.RelationMutationAuthentication
    ) async throws(BiliError) -> EmptyResult {
        try await BiliAPIClient.shared.request(
            authentication.post(path: "/x/article/like", params: ["id": String(cvid), "type": like ? "1" : "2"]),
            type: EmptyResult.self,
            cookiePolicy: .isolated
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
    static func setFavorite(
        cvid: Int, favorite: Bool, authentication: UserAPI.RelationMutationAuthentication
    ) async throws(BiliError) -> EmptyResult {
        try await perform(favoriteEndpoint(cvid: cvid, favorite: favorite, csrf: authentication.csrf), authentication)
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
    static func giveCoin(
        cvid: Int, upMid: Int, count: Int = 1, authentication: UserAPI.RelationMutationAuthentication
    ) async throws(BiliError) -> EmptyResult {
        try await perform(coinEndpoint(cvid: cvid, upMid: upMid, count: count, csrf: authentication.csrf), authentication)
    }

    private static func perform(
        _ endpoint: BiliEndpoint, _ authentication: UserAPI.RelationMutationAuthentication
    ) async throws(BiliError) -> EmptyResult {
        try await BiliAPIClient.shared.request(
            authentication.post(path: endpoint.path, params: endpoint.params, referer: endpoint.headers["Referer"]),
            type: EmptyResult.self,
            cookiePolicy: .isolated
        )
    }

    private static let readSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: ArticleReadRedirectPolicy(), delegateQueue: nil)
    }()

    /// A column may be served directly or redirect to an Opus document with a
    /// different ID. The parser verifies the latter against the requested cvid.
    static func fetchReadPage(
        cvid: Int, authentication: UserAPI.RelationMutationAuthentication?
    ) async throws -> ReadPage {
        guard let url = readURL(cvid: cvid) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(BiliAPIClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliAPIClient.defaultReferer, forHTTPHeaderField: "Referer")
        for (name, value) in authentication?.headers ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await readSession.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, let url = http.url,
              ArticleReadRedirectPolicy.isReadPageURL(url) else {
            throw URLError(.badServerResponse)
        }
        guard let html = String(bytes: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        return ReadPage(url: url, html: html)
    }
}

private final class ArticleReadRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    static func isReadPageURL(_ url: URL) -> Bool {
        url.scheme == "https" && (url.port == nil || url.port == 443)
            && (url.host == "www.bilibili.com" || url.host == "m.bilibili.com")
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, Self.isReadPageURL(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

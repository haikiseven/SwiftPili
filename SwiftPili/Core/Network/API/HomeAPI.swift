import Foundation

enum HomeAPI {
    static func getRecommended(
        freshIdx: Int = 1,
        ps: Int = 30
    ) async throws(BiliError) -> RecommendResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/web-interface/wbi/index/top/feed/rcmd",
                params: [
                    "version": "1",
                    "feed_version": "V8",
                    "homepage_ver": "1",
                    "fresh_idx": String(freshIdx),
                    "brush": String(freshIdx),
                    "ps": String(ps),
                    "fresh_type": "4",
                ]
            ),
            type: RecommendResult.self
        )
    }

    static func getPopular(
        page: Int = 1,
        pageSize: Int = 20
    ) async throws(BiliError) -> PopularResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/web-interface/popular",
                params: [
                    "pn": String(page),
                    "ps": String(pageSize),
                ],

            ),
            type: PopularResult.self
        )
    }

    static func getRanking(
        rid: Int = 0,
        type: String = "all"
    ) async throws(BiliError) -> RankingResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/web-interface/ranking/v2",
                params: [
                    "rid": String(rid),
                    "type": type,
                ],

            ),
            type: RankingResult.self
        )
    }

    static func getPGCIndexConditions(
        indexType: Int = 1
    ) async throws(BiliError) -> PGCIndexConditionResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/season/index/condition",
                params: [
                    "season_type": String(indexType),
                    "type": "1",
                ],
                signType: .none,
                baseURL: "https://api.bilibili.com"
            ),
            type: PGCIndexConditionResult.self
        )
    }

    static func pgcIndexQueryParameters(
        indexType: Int = 1,
        page: Int = 1,
        pageSize: Int = 20,
        order: String? = nil,
        sort: String? = nil,
        filters: [String: String] = [:]
    ) -> [String: String] {
        var params: [String: String] = [
            "season_type": String(indexType),
            "page": String(page),
            "pagesize": String(pageSize),
            "type": "1",
        ]
        let reservedKeys: Set<String> = [
            "season_type", "page", "pagesize", "type", "order", "sort",
        ]
        for (rawKey, rawValue) in filters {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty,
                  !value.isEmpty,
                  value != PGCIndexFilterSelection.allKeyword,
                  !reservedKeys.contains(key) else {
                continue
            }
            params[key] = value
        }
        if let trimmedOrder = order?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedOrder.isEmpty {
            params["order"] = trimmedOrder
        }
        if let trimmedSort = sort?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedSort.isEmpty {
            params["sort"] = PGCIndexSortDirection.normalize(trimmedSort)
        }
        return params
    }

    static func getPGCIndex(
        indexType: Int = 1,
        page: Int = 1,
        pageSize: Int = 20,
        order: String? = nil,
        sort: String? = nil,
        filters: [String: String] = [:]
    ) async throws(BiliError) -> PGCIndexResult {
        try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/pgc/season/index/result",
                params: pgcIndexQueryParameters(
                    indexType: indexType,
                    page: page,
                    pageSize: pageSize,
                    order: order,
                    sort: sort,
                    filters: filters
                ),
                baseURL: "https://api.bilibili.com"
            ),
            type: PGCIndexResult.self
        )
    }
}

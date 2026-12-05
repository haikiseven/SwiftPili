import Foundation

extension UserAPI {
    /// Opaque, immutable authentication for an admitted relation mutation.
    /// Explicit Cookie headers keep actor/signing hops from borrowing another account's jar.
    struct RelationMutationAuthentication: Sendable {
        let csrf: String
        fileprivate let cookie: String

        var headers: [String: String] { ["Cookie": cookie] }

        func post(path: String, params: [String: String], referer: String? = nil) -> BiliEndpoint {
            var form = params
            form["csrf"] = csrf
            var requestHeaders = headers
            requestHeaders["Referer"] = referer
            return BiliEndpoint(path: path, method: .post, params: form, headers: requestHeaders)
        }

        @MainActor
        static func capture(mid: String) -> Self? {
            let auth = AuthManager.shared
            guard auth.isLoggedIn, auth.dedeUserID == mid,
                  let sessData = auth.sessData, let csrf = auth.biliJct else { return nil }
            var cookies = [
                "SESSDATA=\(sessData)", "bili_jct=\(csrf)", "DedeUserID=\(mid)",
            ]
            if let ckMd5 = auth.ckMd5 { cookies.append("DedeUserID__ckMd5=\(ckMd5)") }
            return Self(csrf: csrf, cookie: cookies.joined(separator: "; "))
        }
    }

    /// Block also force-unfollows. Callers use BlocklistManager's synchronous admission.
    static func setBlocked(
        _ blocked: Bool, mid: Int, authentication: RelationMutationAuthentication
    ) async throws(BiliError) {
        try await setRelation(act: blocked ? "5" : "6", mid: mid, authentication: authentication, cookiePolicy: .shared)
    }

    static func setFollowing(
        _ following: Bool, mid: Int, authentication: RelationMutationAuthentication
    ) async throws(BiliError) {
        try await setRelation(act: following ? "1" : "2", mid: mid, authentication: authentication, cookiePolicy: .isolated)
    }

    private static func setRelation(
        act: String, mid: Int, authentication: RelationMutationAuthentication, cookiePolicy: BiliAPIClient.CookiePolicy
    ) async throws(BiliError) {
        _ = try await BiliAPIClient.shared.request(
            authentication.post(path: "/x/relation/modify", params: ["fid": String(mid), "act": act]),
            type: EmptyResult.self,
            cookiePolicy: cookiePolicy
        )
    }
}

import Foundation

extension UserAPI {
	/// Opaque, immutable authentication for an admitted relation mutation.
	/// Explicit Cookie headers keep actor/signing hops from borrowing another account's jar.
	struct RelationMutationAuthentication: Sendable {
		let csrf: String
		let sessionGeneration: UUID
		fileprivate let cookie: String

		var headers: [String: String] { ["Cookie": cookie] }

		static func makeForTesting(csrf: String, cookie: String, sessionGeneration: UUID = UUID()) -> Self {
			Self(csrf: csrf, sessionGeneration: sessionGeneration, cookie: cookie)
		}

		func post(
			path: String,
			params: [String: String],
			referer: String? = nil,
			queryParams: [String: String] = [:],
			signType: BiliEndpoint.SignType = .none,
			unsignedQueryParams: [String: String] = [:],
			extraHeaders: [String: String] = [:]
		) -> BiliEndpoint {
			var form = params
			form["csrf"] = csrf
			var requestHeaders = headers
			for (k, v) in extraHeaders { requestHeaders[k] = v }
			requestHeaders["Referer"] = referer
			return BiliEndpoint(
				path: path,
				method: .post,
				params: form,
				queryParams: queryParams,
				unsignedQueryParams: unsignedQueryParams,
				signType: signType,
				headers: requestHeaders
			)
		}

		@MainActor
		static func captureCurrent() -> Self? {
			guard let mid = AuthManager.shared.dedeUserID else { return nil }
			return capture(mid: mid)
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
			return Self(csrf: csrf, sessionGeneration: auth.sessionGeneration, cookie: cookies.joined(separator: "; "))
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

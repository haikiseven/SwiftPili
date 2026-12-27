import Foundation

public enum AuthAPI {
	private static let passportBase = "https://passport.bilibili.com"

	// MARK: - Captcha

	public static func getCaptcha() async throws(BiliError) -> CaptchaResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/passport-login/captcha",
				params: ["source": "main_web"],
				signType: .none,
				baseURL: passportBase
			),
			type: CaptchaResult.self
		)
	}

	// MARK: - SMS Login

	public static func sendSMS(
		cid: Int,
		tel: String,
		captcha: CaptchaValidation
	) async throws(BiliError) -> SMSSendResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/passport-login/web/sms/send",
				method: .post,
				params: [
					"cid": String(cid),
					"tel": tel,
					"source": "main_web",
					"token": captcha.token,
					"challenge": captcha.challenge,
					"validate": captcha.validate,
					"seccode": captcha.seccode,
				],
				signType: .none,
				baseURL: passportBase
			),
			type: SMSSendResult.self
		)
	}

	public static func loginWithSMS(
		cid: Int,
		tel: String,
		code: String,
		captchaKey: String
	) async throws(BiliError) -> LoginResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/passport-login/web/login/sms",
				method: .post,
				params: [
					"cid": String(cid),
					"tel": tel,
					"code": code,
					"source": "main_web",
					"captcha_key": captchaKey,
					"keep": "true",
				],
				signType: .none,
				baseURL: passportBase
			),
			type: LoginResult.self
		)
	}

	// MARK: - Password Login

	public static func getRSAKey() async throws(BiliError) -> RSAKeyResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/passport-login/web/key",
				signType: .none,
				baseURL: passportBase
			),
			type: RSAKeyResult.self
		)
	}

	public static func loginWithPassword(
		username: String,
		encryptedPassword: String,
		captcha: CaptchaValidation
	) async throws(BiliError) -> LoginResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/x/passport-login/web/login",
				method: .post,
				params: [
					"username": username,
					"password": encryptedPassword,
					"keep": "0",
					"source": "main_web",
					"token": captcha.token,
					"challenge": captcha.challenge,
					"validate": captcha.validate,
					"seccode": captcha.seccode,
				],
				signType: .none,
				baseURL: passportBase
			),
			type: LoginResult.self
		)
	}

	// MARK: - Country Codes

	public static func getCountryCodes() async throws(BiliError) -> CountryCodeResult {
		try await BiliAPIClient.shared.request(
			BiliEndpoint(
				path: "/web/generic/country/list",
				signType: .none,
				baseURL: passportBase
			),
			type: CountryCodeResult.self
		)
	}
}

// MARK: - Models

public struct CaptchaResult: Decodable, Sendable {
	public let token: String
	public let geetest: GeetestInfo

	public struct GeetestInfo: Decodable, Sendable {
		public let challenge: String
		public let gt: String
	}
}

public struct CaptchaValidation: Sendable {
	public let token: String
	public let challenge: String
	public let validate: String
	public var seccode: String { "\(validate)|jordan" }

	public init(token: String, challenge: String, validate: String) {
		self.token = token
		self.challenge = challenge
		self.validate = validate
	}
}

public struct SMSSendResult: Decodable, Sendable {
	public let captchaKey: String

	enum CodingKeys: String, CodingKey {
		case captchaKey = "captcha_key"
	}
}

public struct LoginResult: Decodable, Sendable {
	public let status: Int?
	public let url: String?
	public let refreshToken: String?
	public let message: String?

	enum CodingKeys: String, CodingKey {
		case status, url, message
		case refreshToken = "refresh_token"
	}
}

public struct RSAKeyResult: Decodable, Sendable {
	public let hash: String
	public let key: String
}

public struct CountryCodeResult: Decodable, Sendable {
	public let common: [CountryCode]?
	public let others: [CountryCode]?

	public struct CountryCode: Decodable, Sendable, Identifiable {
		public let id: Int
		public let cname: String
		public let countryId: String

		public var displayName: String { "\(cname) +\(countryId)" }

		enum CodingKeys: String, CodingKey {
			case id, cname
			case countryId = "country_id"
		}
	}
}

extension AuthAPI {
	public static func sessionIdentity() async throws(BiliError) -> SessionIdentity {
		do {
			return try await BiliAPIClient.shared.request(
				BiliEndpoint(path: "/x/web-interface/nav", signType: .none),
				type: SessionIdentity.self
			)
		} catch {
			if case .apiError(let code, _) = error, code == -101 {
				return SessionIdentity(isLogin: false, mid: nil)
			}
			throw error
		}
	}
}

public struct SessionIdentity: Decodable, Sendable {
	public let isLogin: Bool
	public let mid: Int?
}

import Foundation

struct BiliEndpoint: Sendable {
	let path: String
	let method: HTTPMethod
	let params: [String: String]
	let queryParams: [String: String]
	let unsignedQueryParams: [String: String]
	let signType: SignType
	let bodyEncoding: BodyEncoding
	let rawBody: Data?
	let baseURL: String
	let headers: [String: String]

	enum HTTPMethod: String, Sendable {
		case get = "GET"
		case post = "POST"
	}

	enum SignType: Sendable {
		case none
		case wbi
		case app
	}

	enum BodyEncoding: Sendable {
		case form
		case json
	}

	// Only GET endpoints default to WBI signing; official Bilibili Web POST forms
	// do not carry w_rid/wts unless explicitly requested.
	init(
		path: String,
		method: HTTPMethod = .get,
		params: [String: String] = [:],
		queryParams: [String: String] = [:],
		unsignedQueryParams: [String: String] = [:],
		bodyEncoding: BodyEncoding = .form,
		rawBody: Data? = nil,
		baseURL: String = "https://api.bilibili.com",
		headers: [String: String] = [:]
	) {
		self.init(
			path: path,
			method: method,
			params: params,
			queryParams: queryParams,
			unsignedQueryParams: unsignedQueryParams,
			signType: method == .get ? .wbi : .none,
			bodyEncoding: bodyEncoding,
			rawBody: rawBody,
			baseURL: baseURL,
			headers: headers
		)
	}

	// Non-optional on purpose: with `SignType?`, `signType: .none` silently meant nil and fell back to
	// WBI, which made the nav request that fetches the WBI key wait for that key.
	init(
		path: String,
		method: HTTPMethod = .get,
		params: [String: String] = [:],
		queryParams: [String: String] = [:],
		unsignedQueryParams: [String: String] = [:],
		signType: SignType,
		bodyEncoding: BodyEncoding = .form,
		rawBody: Data? = nil,
		baseURL: String = "https://api.bilibili.com",
		headers: [String: String] = [:]
	) {
		self.path = path
		self.method = method
		self.params = params
		self.queryParams = queryParams
		self.unsignedQueryParams = unsignedQueryParams
		self.signType = signType
		self.bodyEncoding = bodyEncoding
		self.rawBody = rawBody
		self.baseURL = baseURL
		self.headers = headers
	}

	func buildRequest(wbiSigner: WBISigner = .shared) async throws -> URLRequest {
		guard var components = URLComponents(string: baseURL + path) else {
			throw URLError(.badURL)
		}

		var request: URLRequest
		switch method {
		case .get:
			let signedParams: [String: String]
			switch signType {
			case .none:
				signedParams = params
			case .wbi:
				signedParams = try await wbiSigner.sign(
					params: params,
					includeAntiRiskParams: true
				)
			case .app:
				signedParams = try await AppSigner.shared.sign(params: params)
			}
			let allQuery = unsignedQueryParams.isEmpty
				? signedParams
				: signedParams.merging(unsignedQueryParams) { _, new in new }
			components.percentEncodedQuery = BiliQueryEncoding.encode(allQuery)
			guard let url = components.url else { throw URLError(.badURL) }
			request = URLRequest(url: url)

		case .post:
			let bodyParams: [String: String]
			var finalQuery = queryParams
			switch signType {
			case .none:
				bodyParams = params
			case .wbi:
				// Bilibili Web (unios) signs URL query params + risk user log (dm_img_*) with WBI,
				// leaving the form body untouched and appending post-WBI params like b_wet afterward.
				finalQuery = try await wbiSigner.sign(
					params: queryParams,
					includeAntiRiskParams: true
				)
				bodyParams = params
			case .app:
				bodyParams = try await AppSigner.shared.sign(params: params)
			}
			if !unsignedQueryParams.isEmpty {
				finalQuery.merge(unsignedQueryParams) { _, new in new }
			}
			if !finalQuery.isEmpty {
				components.percentEncodedQuery = BiliQueryEncoding.encode(finalQuery)
			}
			guard let url = components.url else { throw URLError(.badURL) }
			request = URLRequest(url: url)
			request.setValue(Self.originHeader(from: headers), forHTTPHeaderField: "Origin")
			if let rawBody {
				request.setValue(
					bodyEncoding == .json ? "application/json" : "application/x-www-form-urlencoded",
					forHTTPHeaderField: "Content-Type"
				)
				request.httpBody = rawBody
			} else {
				switch bodyEncoding {
				case .form:
					request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
					request.httpBody = BiliQueryEncoding.encode(bodyParams).data(using: .utf8)
				case .json:
					request.setValue("application/json", forHTTPHeaderField: "Content-Type")
					request.httpBody = try JSONSerialization.data(
						withJSONObject: bodyParams,
						options: .sortedKeys
					)
				}
			}
		}

		request.httpMethod = method.rawValue
		for (key, value) in headers {
			request.setValue(value, forHTTPHeaderField: key)
		}
		if request.value(forHTTPHeaderField: "x-bili-metadata-gaia-bin") == nil,
		   let gaiaBin = BuvidManager.autoGaiaMetadataHeader(for: path, method: method) {
			request.setValue(gaiaBin, forHTTPHeaderField: "x-bili-metadata-gaia-bin")
		}
		return request
	}

	private static func originHeader(from headers: [String: String]) -> String {
		if let explicit = headers["Origin"] ?? headers["origin"], !explicit.isEmpty {
			return explicit
		}
		if let referer = headers["Referer"] ?? headers["referer"],
		   let comps = URLComponents(string: referer),
		   let scheme = comps.scheme, let host = comps.host {
			return "\(scheme)://\(host)"
		}
		return BiliAPIClient.defaultOrigin
	}
}

enum BiliQueryEncoding {
	static func encode(_ params: [String: String]) -> String {
		params.sorted(by: { $0.key < $1.key })
			.map { "\(encodeComponent($0.key))=\(encodeComponent($0.value))" }
			.joined(separator: "&")
	}

	private static func encodeComponent(_ value: String) -> String {
		let hexDigits = Array("0123456789ABCDEF".utf8)
		var encoded = ""
		encoded.reserveCapacity(value.utf8.count)
		for byte in value.utf8 {
			switch byte {
			case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
				encoded.unicodeScalars.append(UnicodeScalar(byte))
			default:
				encoded.append("%")
				encoded.unicodeScalars.append(UnicodeScalar(hexDigits[Int(byte >> 4)]))
				encoded.unicodeScalars.append(UnicodeScalar(hexDigits[Int(byte & 0x0F)]))
			}
		}
		return encoded
	}
}

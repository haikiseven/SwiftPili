import Foundation

public struct BiliEndpoint: Sendable {
	public let path: String
	public let method: HTTPMethod
	public let params: [String: String]
	public let signType: SignType
	public let baseURL: String
	public let headers: [String: String]

	public enum HTTPMethod: String, Sendable {
		case get = "GET"
		case post = "POST"
	}

	public enum SignType: Sendable {
		case none
		case wbi
		case app
	}

	// Only GET endpoints default to WBI signing; official Bilibili Web POST forms
	// do not carry w_rid/wts unless explicitly requested.
	public init(
		path: String,
		method: HTTPMethod = .get,
		params: [String: String] = [:],
		baseURL: String = "https://api.bilibili.com",
		headers: [String: String] = [:]
	) {
		self.init(path: path, method: method, params: params, signType: method == .get ? .wbi : .none,
				  baseURL: baseURL, headers: headers)
	}

	// Non-optional on purpose: with `SignType?`, `signType: .none` silently meant nil and fell back to
	// WBI, which made the nav request that fetches the WBI key wait for that key.
	public init(
		path: String,
		method: HTTPMethod = .get,
		params: [String: String] = [:],
		signType: SignType,
		baseURL: String = "https://api.bilibili.com",
		headers: [String: String] = [:]
	) {
		self.path = path
		self.method = method
		self.params = params
		self.signType = signType
		self.baseURL = baseURL
		self.headers = headers
	}

	public func buildRequest() async throws -> URLRequest {
		let signedParams: [String: String]

		switch signType {
		case .none:
			signedParams = params
		case .wbi:
			signedParams = try await WBISigner.shared.sign(
				params: params,
				includeAntiRiskParams: method == .get
			)
		case .app:
			signedParams = try await AppSigner.shared.sign(params: params)
		}

		guard var components = URLComponents(string: baseURL + path) else {
			throw URLError(.badURL)
		}
		let encodedQuery = BiliQueryEncoding.encode(signedParams)

		var request: URLRequest
		switch method {
		case .get:
			components.percentEncodedQuery = encodedQuery
			guard let url = components.url else { throw URLError(.badURL) }
			request = URLRequest(url: url)

		case .post:
			guard let url = components.url else { throw URLError(.badURL) }
			request = URLRequest(url: url)
			request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
			request.setValue(Self.originHeader(from: headers), forHTTPHeaderField: "Origin")
			request.httpBody = encodedQuery.data(using: .utf8)
		}

		request.httpMethod = method.rawValue
		for (key, value) in headers {
			request.setValue(value, forHTTPHeaderField: key)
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

public enum BiliQueryEncoding {
	public static func encode(_ params: [String: String]) -> String {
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

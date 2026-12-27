import Darwin
import Foundation
import Security

public enum CompanionAction: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
	case configPush = "config"
	case gaiaVerify = "gaia"
	case remoteInput = "input"

	init?(queryValue: String) {
		switch queryValue {
		case "config", "configPush":
			self = .configPush
		case "gaia", "gaiaVerify":
			self = .gaiaVerify
		case "input", "remoteInput":
			self = .remoteInput
		default:
			return nil
		}
	}
}

public struct CompanionGaiaChallenge: Codable, Equatable, Hashable, Sendable {
	public let gt: String
	public let challenge: String
	public let vtoken: String

	public init(gt: String, challenge: String, vtoken: String) {
		self.gt = gt
		self.challenge = challenge
		self.vtoken = vtoken
	}
}

public enum CompanionRemoteInputKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
	case commentReply = "comment_reply"
	case danmaku = "danmaku"
}

public struct CompanionRemoteInputContext: Codable, Equatable, Hashable, Sendable {
	public let kind: CompanionRemoteInputKind
	public let title: String?
	public let targetID: String?
	public let oid: Int64?
	public let cid: Int64?
	public let rootID: Int64?
	public let parentID: Int64?
	public let mediaTimeSeconds: Double?

	public init(
		kind: CompanionRemoteInputKind,
		title: String? = nil,
		targetID: String? = nil,
		oid: Int64? = nil,
		cid: Int64? = nil,
		rootID: Int64? = nil,
		parentID: Int64? = nil,
		mediaTimeSeconds: Double? = nil
	) {
		self.kind = kind
		self.title = title
		self.targetID = targetID
		self.oid = oid
		self.cid = cid
		self.rootID = rootID
		self.parentID = parentID
		self.mediaTimeSeconds = mediaTimeSeconds
	}
}

public struct CompanionPairingDescriptor: Codable, Equatable, Hashable, Sendable {
	public static let customScheme = "swiftpili-companion"
	public static let pairHost = "pair"

	public let host: String
	public let port: UInt16
	public let token: String
	public let action: CompanionAction
	public let gaiaChallenge: CompanionGaiaChallenge?
	public let inputContext: CompanionRemoteInputContext?

	public init(
		host: String,
		port: UInt16,
		token: String,
		action: CompanionAction,
		gaiaChallenge: CompanionGaiaChallenge? = nil,
		inputContext: CompanionRemoteInputContext? = nil
	) {
		self.host = host
		self.port = port
		self.token = token
		self.action = action
		self.gaiaChallenge = gaiaChallenge
		self.inputContext = inputContext
	}

	public func qrURL() throws -> URL {
		guard !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  port > 0,
			  !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw CompanionError.invalidPairingDescriptor
		}

		var components = URLComponents()
		switch action {
		case .configPush, .gaiaVerify:
			components.scheme = Self.customScheme
			components.host = Self.pairHost
			var items = [
				URLQueryItem(name: "host", value: host),
				URLQueryItem(name: "port", value: String(port)),
				URLQueryItem(name: "token", value: token),
				URLQueryItem(name: "action", value: action.rawValue)
			]
			if action == .gaiaVerify {
				guard let gaia = gaiaChallenge,
					  !gaia.gt.isEmpty,
					  !gaia.challenge.isEmpty,
					  !gaia.vtoken.isEmpty else {
					throw CompanionError.invalidPairingDescriptor
				}
				items.append(URLQueryItem(name: "gt", value: gaia.gt))
				items.append(URLQueryItem(name: "challenge", value: gaia.challenge))
				items.append(URLQueryItem(name: "vtoken", value: gaia.vtoken))
			}
			components.queryItems = items

		case .remoteInput:
			components.scheme = "http"
			components.host = host
			components.port = Int(port)
			components.path = "/input"
			components.queryItems = [
				URLQueryItem(name: "t", value: token)
			]
		}

		guard let url = components.url else {
			throw CompanionError.invalidPairingDescriptor
		}
		return url
	}

	public var baseHTTPURL: URL? {
		var components = URLComponents()
		components.scheme = "http"
		components.host = host
		components.port = Int(port)
		return components.url
	}

	public static func parse(urlString: String) throws -> CompanionPairingDescriptor {
		guard let url = URL(string: urlString) else {
			throw CompanionError.invalidPairingURL
		}
		return try parse(url: url)
	}

	public static func isAllowedLocalNetworkHost(_ rawHost: String) -> Bool {
		let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		guard !trimmed.isEmpty,
			  !trimmed.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "@" || $0 == "?" || $0 == "#" }) else {
			return false
		}
		var bare = trimmed
		if bare.hasPrefix("["), bare.hasSuffix("]"), bare.count > 2 {
			bare = String(bare.dropFirst().dropLast())
		}
		if let percent = bare.firstIndex(of: "%") {
			let zone = bare[bare.index(after: percent)...]
			guard !zone.isEmpty,
				  zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }) else {
				return false
			}
			bare = String(bare[..<percent])
		}
		if bare == "localhost" {
			return true
		}
		if bare.hasSuffix(".local"), !bare.hasPrefix("."), !bare.contains(".."), bare.count > 6 {
			let labels = bare.split(separator: ".")
			return labels.count >= 2 && labels.allSatisfy { label in
				!label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
					&& label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
			}
		}
		var addr4 = in_addr()
		if bare.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
			return isLocalIPv4(addr4.s_addr)
		}
		var addr6 = in6_addr()
		if bare.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
			let bytes = withUnsafeBytes(of: addr6) { Array($0) }
			guard bytes.count == 16 else { return false }
			if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
				return true
			}
			if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 {
				return true
			}
			if (bytes[0] & 0xfe) == 0xfc {
				return true
			}
			if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
				let mapped = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
					| (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
				return isLocalIPv4(mapped.bigEndian)
			}
			return false
		}
		return false
	}

	private static func isLocalIPv4(_ networkOrderAddress: in_addr_t) -> Bool {
		let hostOrder = UInt32(bigEndian: networkOrderAddress)
		let b0 = (hostOrder >> 24) & 0xff
		let b1 = (hostOrder >> 16) & 0xff
		if b0 == 10 || b0 == 127 { return true }
		if b0 == 172 && (16...31).contains(b1) { return true }
		if b0 == 192 && b1 == 168 { return true }
		if b0 == 169 && b1 == 254 { return true }
		return false
	}

	public static func parse(url: URL) throws -> CompanionPairingDescriptor {
		guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			throw CompanionError.invalidPairingURL
		}

		let scheme = components.scheme?.lowercased()
		if scheme == customScheme {
			guard components.host?.lowercased() == pairHost else {
				throw CompanionError.invalidPairingURL
			}
			let query = queryDictionary(from: components.queryItems)
			guard let host = query["host"], !host.isEmpty,
				  let portString = query["port"], let port = UInt16(portString), port > 0,
				  let token = query["token"], !token.isEmpty,
				  let actionRaw = query["action"],
				  let action = CompanionAction(queryValue: actionRaw) else {
				throw CompanionError.invalidPairingURL
			}
			let gaiaChallenge: CompanionGaiaChallenge?
			if action == .gaiaVerify {
				guard let gt = query["gt"], !gt.isEmpty,
					  let challenge = query["challenge"], !challenge.isEmpty,
					  let vtoken = query["vtoken"], !vtoken.isEmpty else {
					throw CompanionError.invalidPairingURL
				}
				gaiaChallenge = CompanionGaiaChallenge(gt: gt, challenge: challenge, vtoken: vtoken)
			} else {
				gaiaChallenge = nil
			}
			guard isAllowedLocalNetworkHost(host) else {
				throw CompanionError.untrustedHost(host)
			}

			return CompanionPairingDescriptor(
				host: host,
				port: port,
				token: token,
				action: action,
				gaiaChallenge: gaiaChallenge,
				inputContext: nil
			)
		}

		if scheme == "http" {
			guard components.path == "/input",
				  let host = components.host, !host.isEmpty,
				  let rawPort = components.port, let port = UInt16(exactly: rawPort), port > 0 else {
				throw CompanionError.invalidPairingURL
			}
			let query = queryDictionary(from: components.queryItems)
			guard let token = query["t"], !token.isEmpty else {
				throw CompanionError.invalidPairingURL
			}
			guard isAllowedLocalNetworkHost(host) else {
				throw CompanionError.untrustedHost(host)
			}
			return CompanionPairingDescriptor(
				host: host,
				port: port,
				token: token,
				action: .remoteInput
			)
		}

		throw CompanionError.invalidPairingURL
	}

	private static func queryDictionary(from items: [URLQueryItem]?) -> [String: String] {
		var result: [String: String] = [:]
		for item in items ?? [] {
			if let value = item.value {
				result[item.name] = value
			}
		}
		return result
	}
}

public enum CompanionToken {
	public static let byteCount = 16

	public static func generate() throws -> String {
		var bytes = [UInt8](repeating: 0, count: byteCount)
		let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
		guard status == errSecSuccess else {
			throw CompanionError.tokenGenerationFailed(status)
		}
		return encodeBase64URL(Data(bytes))
	}

	public static func encodeBase64URL(_ data: Data) -> String {
		data.base64EncodedString()
			.replacingOccurrences(of: "+", with: "-")
			.replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}
}

public enum CompanionJSONValue: Codable, Equatable, Hashable, Sendable {
	case null
	case bool(Bool)
	case int(Int64)
	case double(Double)
	case string(String)
	case array([CompanionJSONValue])
	case object([String: CompanionJSONValue])

	public init(from decoder: Decoder) throws {
		let container = try decoder.singleValueContainer()
		if container.decodeNil() {
			self = .null
		} else if let bool = try? container.decode(Bool.self) {
			self = .bool(bool)
		} else if let int = try? container.decode(Int64.self) {
			self = .int(int)
		} else if let double = try? container.decode(Double.self) {
			self = .double(double)
		} else if let string = try? container.decode(String.self) {
			self = .string(string)
		} else if let array = try? container.decode([CompanionJSONValue].self) {
			self = .array(array)
		} else if let object = try? container.decode([String: CompanionJSONValue].self) {
			self = .object(object)
		} else {
			throw DecodingError.dataCorruptedError(
				in: container,
				debugDescription: "Unsupported JSON value"
			)
		}
	}

	public func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		switch self {
		case .null:
			try container.encodeNil()
		case .bool(let value):
			try container.encode(value)
		case .int(let value):
			try container.encode(value)
		case .double(let value):
			try container.encode(value)
		case .string(let value):
			try container.encode(value)
		case .array(let value):
			try container.encode(value)
		case .object(let value):
			try container.encode(value)
		}
	}
}

public struct CompanionConfigPushPayload: Codable, Equatable, Sendable {
	public static let currentVersion = 1

	public let version: Int
	public let preferences: [String: CompanionJSONValue]
	public let localFilterJSON: Data?
	public let pushedAt: Date

	public init(
		version: Int = CompanionConfigPushPayload.currentVersion,
		preferences: [String: CompanionJSONValue],
		localFilterJSON: Data? = nil,
		pushedAt: Date = Date()
	) {
		self.version = version
		self.preferences = preferences
		self.localFilterJSON = localFilterJSON
		self.pushedAt = pushedAt
	}
}

public enum CompanionStorageBudget {
	public static let maxUserDefaultsBytes = 500 * 1024

	public static func estimatedUserDefaultsBytes(for preferences: [String: CompanionJSONValue]) throws -> Int {
		let data = try CompanionJSONCoding.encoder.encode(preferences)
		return data.count
	}

	@discardableResult
	public static func validatePreferences(
		_ preferences: [String: CompanionJSONValue],
		maxBytes: Int = CompanionStorageBudget.maxUserDefaultsBytes
	) throws -> Int {
		let bytes = try estimatedUserDefaultsBytes(for: preferences)
		guard bytes <= maxBytes else {
			throw CompanionError.payloadExceedsStorageBudget(actualBytes: bytes, limitBytes: maxBytes)
		}
		return bytes
	}

	@discardableResult
	public static func validate(
		_ payload: CompanionConfigPushPayload,
		maxUserDefaultsBytes: Int = CompanionStorageBudget.maxUserDefaultsBytes
	) throws -> Int {
		try validatePreferences(payload.preferences, maxBytes: maxUserDefaultsBytes)
	}
}

public struct CompanionGaiaValidationPayload: Codable, Equatable, Hashable, Sendable {
	public let validate: String
	public let seccode: String
	public let challenge: String
	public let token: String

	public init(validate: String, seccode: String, challenge: String, token: String) {
		self.validate = validate
		self.seccode = seccode
		self.challenge = challenge
		self.token = token
	}
}

public struct CompanionRemoteInputPayload: Codable, Equatable, Hashable, Sendable {
	public let kind: CompanionRemoteInputKind
	public let text: String
	public let danmakuColor: UInt32?
	public let danmakuMode: Int?

	public init(
		kind: CompanionRemoteInputKind,
		text: String,
		danmakuColor: UInt32? = nil,
		danmakuMode: Int? = nil
	) {
		self.kind = kind
		self.text = text
		self.danmakuColor = danmakuColor
		self.danmakuMode = danmakuMode
	}
}

public struct CompanionHTTPResponse: Equatable, Sendable {
	public let statusCode: Int
	public let reasonPhrase: String
	public let contentType: String
	public let body: Data

	public init(
		statusCode: Int,
		reasonPhrase: String? = nil,
		contentType: String,
		body: Data
	) {
		self.statusCode = statusCode
		self.reasonPhrase = reasonPhrase ?? Self.defaultReasonPhrase(for: statusCode)
		self.contentType = contentType
		self.body = body
	}

	public static func json<T: Encodable>(
		statusCode: Int = 200,
		value: T
	) throws -> CompanionHTTPResponse {
		let data = try CompanionJSONCoding.encoder.encode(value)
		return CompanionHTTPResponse(
			statusCode: statusCode,
			contentType: "application/json; charset=utf-8",
			body: data
		)
	}

	public static func html(_ html: String, statusCode: Int = 200) -> CompanionHTTPResponse {
		CompanionHTTPResponse(
			statusCode: statusCode,
			contentType: "text/html; charset=utf-8",
			body: Data(html.utf8)
		)
	}

	public static func error(statusCode: Int, code: String, message: String) -> CompanionHTTPResponse {
		let payload = CompanionErrorEnvelope(ok: false, code: code, message: message)
		let data = (try? CompanionJSONCoding.encoder.encode(payload)) ?? Data("{\"ok\":false}".utf8)
		return CompanionHTTPResponse(
			statusCode: statusCode,
			contentType: "application/json; charset=utf-8",
			body: data
		)
	}

	public static func defaultReasonPhrase(for statusCode: Int) -> String {
		switch statusCode {
		case 200: "OK"
		case 201: "Created"
		case 204: "No Content"
		case 400: "Bad Request"
		case 401: "Unauthorized"
		case 403: "Forbidden"
		case 404: "Not Found"
		case 405: "Method Not Allowed"
		case 410: "Gone"
		case 413: "Payload Too Large"
		case 415: "Unsupported Media Type"
		case 422: "Unprocessable Entity"
		case 500: "Internal Server Error"
		default: "Status \(statusCode)"
		}
	}
}

public struct CompanionErrorEnvelope: Codable, Equatable, Sendable {
	public let ok: Bool
	public let code: String
	public let message: String

	public init(ok: Bool = false, code: String, message: String) {
		self.ok = ok
		self.code = code
		self.message = message
	}
}

public enum CompanionJSONCoding {
	public static var encoder: JSONEncoder {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.sortedKeys]
		return encoder
	}

	public static var decoder: JSONDecoder {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		return decoder
	}
}

public enum CompanionError: Error, LocalizedError, Equatable, Sendable {
	case invalidPairingDescriptor
	case invalidPairingURL
	case untrustedHost(String)
	case tokenGenerationFailed(Int32)
	case actionMismatch(expected: CompanionAction, actual: CompanionAction)
	case payloadExceedsStorageBudget(actualBytes: Int, limitBytes: Int)
	case serverUnavailable
	case serverBindFailed(String)
	case invalidServerResponse
	case serverRejected(statusCode: Int, code: String?, message: String?)
	case transportFailed(String)

	public var errorDescription: String? {
		switch self {
		case .invalidPairingDescriptor:
			"Invalid companion pairing descriptor."
		case .invalidPairingURL:
			"Invalid companion pairing URL."
		case .untrustedHost(let host):
			"Companion host '\(host)' is outside the local network."
		case .tokenGenerationFailed(let status):
			"Failed to generate companion pairing token (\(status))."
		case .actionMismatch(let expected, let actual):
			"Companion action mismatch (expected \(expected.rawValue), got \(actual.rawValue))."
		case .payloadExceedsStorageBudget(let actual, let limit):
			"Configuration payload (\(actual) bytes) exceeds the \(limit)-byte UserDefaults budget."
		case .serverUnavailable:
			"Companion server failed to become ready."
		case .serverBindFailed(let detail):
			"Companion server failed to start: \(detail)"
		case .invalidServerResponse:
			"Received an invalid response from the companion server."
		case .serverRejected(let statusCode, let code, let message):
			if let message, !message.isEmpty {
				"Companion server rejected request (\(statusCode)): \(message)"
			} else if let code, !code.isEmpty {
				"Companion server rejected request (\(statusCode)): \(code)"
			} else {
				"Companion server rejected request (\(statusCode))."
			}
		case .transportFailed(let detail):
			"Companion request failed: \(detail)"
		}
	}
}

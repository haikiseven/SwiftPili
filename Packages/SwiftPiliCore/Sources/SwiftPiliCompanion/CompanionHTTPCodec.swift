import CryptoKit
import Foundation

public struct CompanionHTTPRequest: Equatable, Sendable {
	public let method: String
	public let rawTarget: String
	public let path: String
	public let queryItems: [String: String]
	public let headers: [String: String]
	public let body: Data

	public init(
		method: String,
		rawTarget: String,
		path: String,
		queryItems: [String: String] = [:],
		headers: [String: String] = [:],
		body: Data = Data()
	) {
		self.method = method
		self.rawTarget = rawTarget
		self.path = path
		self.queryItems = queryItems
		self.headers = headers
		self.body = body
	}

	public var bearerToken: String? {
		guard let authorization = headers["authorization"] else { return nil }
		let parts = authorization.split(maxSplits: 1, omittingEmptySubsequences: true) {
			$0 == " " || $0 == "\t"
		}
		guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
		let token = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
		return token.isEmpty ? nil : token
	}

	public func extractedToken() -> String? {
		if let bearerToken {
			return bearerToken
		}
		guard let queryToken = queryItems["t"]?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !queryToken.isEmpty else {
			return nil
		}
		return queryToken
	}
}

public enum CompanionHTTPParseError: Error, Equatable, Sendable {
	case headerTooLarge
	case bodyTooLarge
	case malformedRequestLine
	case malformedHeader
	case invalidContentLength
	case unsupportedTransferEncoding
}

public enum CompanionHTTPParseResult: Equatable, Sendable {
	case incomplete
	case complete(CompanionHTTPRequest, consumedBytes: Int)
	case failure(CompanionHTTPParseError)
}

public enum CompanionHTTPCodec {
	public static let maxHeaderBytes = 16 * 1024
	public static let maxBodyBytes = 2 * 1024 * 1024

	private static let headerSeparator = Data("\r\n\r\n".utf8)
	private static let lfHeaderSeparator = Data("\n\n".utf8)

	public static func parse(_ data: Data) throws -> CompanionHTTPRequest {
		switch parseResult(from: data) {
		case .complete(let request, _):
			return request
		case .incomplete:
			throw CompanionHTTPParseError.malformedRequestLine
		case .failure(let error):
			throw error
		}
	}

	public static func parseResult(from buffer: Data) -> CompanionHTTPParseResult {
		let separatorRange: Range<Data.Index>
		let lineEnding: String
		if let crlf = buffer.range(of: headerSeparator) {
			separatorRange = crlf
			lineEnding = "\r\n"
		} else if let lf = buffer.range(of: lfHeaderSeparator), !buffer.contains(0x0D) {
			separatorRange = lf
			lineEnding = "\n"
		} else {
			if buffer.count > maxHeaderBytes {
				return .failure(.headerTooLarge)
			}
			return .incomplete
		}

		let headerByteCount = buffer.distance(from: buffer.startIndex, to: separatorRange.lowerBound)
		if headerByteCount > maxHeaderBytes {
			return .failure(.headerTooLarge)
		}

		let headerData = buffer[buffer.startIndex..<separatorRange.lowerBound]
		guard let headerString = String(data: headerData, encoding: .utf8) else {
			return .failure(.malformedRequestLine)
		}

		let lines = headerString.components(separatedBy: lineEnding)
		guard let requestLine = lines.first, !requestLine.isEmpty else {
			return .failure(.malformedRequestLine)
		}

		let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
		guard requestParts.count == 3,
			  !requestParts[0].isEmpty,
			  !requestParts[1].isEmpty,
			  requestParts[2].hasPrefix("HTTP/1.") else {
			return .failure(.malformedRequestLine)
		}

		let method = String(requestParts[0]).uppercased()
		let rawTarget = String(requestParts[1])
		guard let (path, queryItems) = parseTarget(rawTarget) else {
			return .failure(.malformedRequestLine)
		}

		var headers: [String: String] = [:]
		var contentLength: Int?
		for line in lines.dropFirst() {
			guard !line.isEmpty else { continue }
			guard let colonIndex = line.firstIndex(of: ":") else {
				return .failure(.malformedHeader)
			}
			let rawName = line[..<colonIndex].trimmingCharacters(in: .whitespaces)
			guard !rawName.isEmpty, !rawName.contains(where: \.isWhitespace) else {
				return .failure(.malformedHeader)
			}
			let name = rawName.lowercased()
			let value = line[line.index(after: colonIndex)...]
				.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))

			if name == "transfer-encoding" {
				let lowered = value.lowercased()
				if lowered != "identity" {
					return .failure(.unsupportedTransferEncoding)
				}
			}

			if name == "content-length" {
				guard let parsedLength = Int(value),
					  parsedLength >= 0,
					  value.allSatisfy(\.isNumber) else {
					return .failure(.invalidContentLength)
				}
				if let existing = contentLength, existing != parsedLength {
					return .failure(.invalidContentLength)
				}
				contentLength = parsedLength
			}

			if let existing = headers[name] {
				headers[name] = "\(existing), \(value)"
			} else {
				headers[name] = value
			}
		}

		let bodyLength = contentLength ?? 0
		if bodyLength > maxBodyBytes {
			return .failure(.bodyTooLarge)
		}

		let availableBodyBytes = buffer.distance(from: separatorRange.upperBound, to: buffer.endIndex)
		if availableBodyBytes < bodyLength {
			return .incomplete
		}

		let bodyEnd = buffer.index(separatorRange.upperBound, offsetBy: bodyLength)
		let body = Data(buffer[separatorRange.upperBound..<bodyEnd])
		let totalConsumed = buffer.distance(from: buffer.startIndex, to: bodyEnd)

		let request = CompanionHTTPRequest(
			method: method,
			rawTarget: rawTarget,
			path: path,
			queryItems: queryItems,
			headers: headers,
			body: body
		)
		return .complete(request, consumedBytes: totalConsumed)
	}

	public static func serialize(_ response: CompanionHTTPResponse) -> Data {
		var header = "HTTP/1.1 \(response.statusCode) \(response.reasonPhrase)\r\n"
		header += "Content-Type: \(response.contentType)\r\n"
		header += "Content-Length: \(response.body.count)\r\n"
		header += "Connection: close\r\n"
		header += "Cache-Control: no-store\r\n"
		header += "X-Content-Type-Options: nosniff\r\n"
		header += "\r\n"

		var output = Data(header.utf8)
		output.append(response.body)
		return output
	}

	/// Constant-time comparison via SHA-256 digests so token length and prefix mismatches take uniform time.
	public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
		guard !lhs.isEmpty, !rhs.isEmpty else { return false }
		let lhsDigest = Array(SHA256.hash(data: Data(lhs.utf8)))
		let rhsDigest = Array(SHA256.hash(data: Data(rhs.utf8)))
		var diff: UInt8 = 0
		for index in 0..<lhsDigest.count {
			diff |= lhsDigest[index] ^ rhsDigest[index]
		}
		return diff == 0 && lhs.utf8.count == rhs.utf8.count
	}

	private static func parseTarget(_ rawTarget: String) -> (String, [String: String])? {
		guard rawTarget.hasPrefix("/") else { return nil }
		guard let components = URLComponents(string: rawTarget) else { return nil }
		let path = components.path.isEmpty ? "/" : components.path
		var query: [String: String] = [:]
		for item in components.queryItems ?? [] {
			if let value = item.value {
				query[item.name] = value
			}
		}
		return (path, query)
	}
}

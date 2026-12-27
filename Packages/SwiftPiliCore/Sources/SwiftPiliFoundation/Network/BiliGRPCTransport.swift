import Compression
import Foundation

public struct ProtobufWriter {
	public private(set) var data = Data()

	public init() {}

	public mutating func varint(_ field: Int, _ value: UInt64) {
		appendKey(field, wire: 0)
		appendVarint(value)
	}

	public mutating func bytes(_ field: Int, _ payload: Data) {
		appendKey(field, wire: 2)
		appendVarint(UInt64(payload.count))
		data.append(payload)
	}

	public mutating func string(_ field: Int, _ value: String) {
		bytes(field, Data(value.utf8))
	}

	public mutating func packedVarints(_ field: Int, _ values: [UInt64]) {
		var packed = ProtobufWriter()
		for value in values { packed.appendVarint(value) }
		bytes(field, packed.data)
	}

	private mutating func appendKey(_ field: Int, wire: UInt64) {
		appendVarint(UInt64(field) << 3 | wire)
	}

	private mutating func appendVarint(_ value: UInt64) {
		var remaining = value
		while remaining >= 0x80 {
			data.append(UInt8(truncatingIfNeeded: remaining) | 0x80)
			remaining >>= 7
		}
		data.append(UInt8(remaining))
	}
}

public struct BiliGRPCLocale: Equatable, Hashable, Sendable {
	public let language: String
	public let region: String

	public var identifier: String { "\(language)-\(region)" }

	public init(language: String, region: String) {
		self.language = language
		self.region = region
	}
}

public enum BiliGRPCError: Error, Equatable {
	case http(Int)
	case status(Int)
	case malformedFrame
}

/// Anonymous App gRPC-over-HTTP transport. It never attaches cookies or credentials; the
/// only identity it sends is the device's existing buvid.
public final class BiliGRPCTransport: Sendable {
	public static let shared = BiliGRPCTransport()

	private static let baseURL = URL(string: "https://app.bilibili.com")!
	public static let appBuild: UInt64 = 9_220_300
	public static let appVersion = "9.22.0"
	public static let appChannel = "bili"
	public static let appUserAgent = "Mozilla/5.0 BiliDroid/\(appVersion) (bbcallen@gmail.com) os/android "
		+ "model/Pixel 7 mobi_app/android build/\(appBuild) channel/\(appChannel) innerVer/\(appBuild) osVer/14 network/2"
	private static let sessionID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()

	private let session: URLSession

	public init() {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.httpShouldSetCookies = false
		configuration.httpCookieAcceptPolicy = .never
		configuration.httpCookieStorage = nil
		configuration.urlCache = nil
		configuration.timeoutIntervalForRequest = 15
		session = URLSession(configuration: configuration)
	}

	public func call(path: String, message: Data, locale: BiliGRPCLocale) async throws -> Data {
		let buvid = BuvidManager.getAppBuvid()
		for attempt in 1...2 {
			var request = URLRequest(url: Self.baseURL.appendingPathComponent(path))
			request.httpMethod = "POST"
			request.httpBody = Self.frame(message)
			for (field, value) in Self.headers(locale: locale, buvid: buvid) {
				request.setValue(value, forHTTPHeaderField: field)
			}
			let (body, response) = try await session.data(for: request)
			guard let http = response as? HTTPURLResponse else { throw BiliGRPCError.malformedFrame }
			if attempt == 1, (500...599).contains(http.statusCode) || http.statusCode == 429 {
				try? await Task.sleep(for: .milliseconds(400))
				continue
			}
			guard http.statusCode == 200 else { throw BiliGRPCError.http(http.statusCode) }
			if let raw = http.value(forHTTPHeaderField: "grpc-status"), let status = Int(raw), status != 0 {
				let msg = http.value(forHTTPHeaderField: "grpc-message")?.removingPercentEncoding ?? ""
				PlayerLog.log("[gRPC] \(path) status=\(status) message=\(msg)")
				throw BiliGRPCError.status(status)
			}
			return try Self.unframe(body)
		}
		throw BiliGRPCError.malformedFrame
	}

	public static func frame(_ message: Data) -> Data {
		var framed = Data([0])
		var length = UInt32(message.count).bigEndian
		withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
		framed.append(message)
		return framed
	}

	public static func unframe(_ body: Data) throws -> Data {
		guard body.count >= 5 else {
			if body.isEmpty { return Data() }
			throw BiliGRPCError.malformedFrame
		}
		let bytes = [UInt8](body.prefix(5))
		let compressed = bytes[0] == 1
		let length = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
		guard length >= 0, body.count >= 5 + length else { throw BiliGRPCError.malformedFrame }
		let payload = body.subdata(in: body.startIndex + 5 ..< body.startIndex + 5 + length)
		guard compressed else { return payload }
		guard let inflated = gunzip(payload) else { throw BiliGRPCError.malformedFrame }
		return inflated
	}

	private static func makeTraceID(now: Date = Date()) -> String {
		let randomHex = (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
		let tsHex = String(format: "%08x", UInt32(truncatingIfNeeded: Int(now.timeIntervalSince1970)))
		let trace = randomHex + tsHex
		return "\(trace):\(trace.suffix(16)):0:0"
	}

	private static func deviceFingerprint(for buvid: String) -> String {
		let raw = buvid.replacingOccurrences(of: "XY", with: "").lowercased()
		return String((raw + "00000000000000000000000000000000").prefix(32))
	}

	public static func headers(locale: BiliGRPCLocale, buvid: String) -> [String: String] {
		let fp = deviceFingerprint(for: buvid)

		var metadata = ProtobufWriter()
		metadata.string(2, "android")
		metadata.varint(4, appBuild)
		metadata.string(5, appChannel)
		metadata.string(6, buvid)
		metadata.string(7, "android")

		var device = ProtobufWriter()
		device.varint(1, 1)
		device.varint(2, appBuild)
		device.string(3, buvid)
		device.string(4, "android")
		device.string(5, "android")
		device.string(7, appChannel)
		device.string(8, "Google")
		device.string(9, "Pixel 7")
		device.string(10, "14")
		device.string(13, appVersion)
		device.string(14, fp)
		device.string(15, fp)

		var fawkes = ProtobufWriter()
		fawkes.string(1, "android")
		fawkes.string(2, "prod")
		fawkes.string(3, sessionID)

		var network = ProtobufWriter()
		network.varint(1, 2)

		var item = ProtobufWriter()
		item.string(1, locale.language)
		item.string(3, locale.region)
		var localeMessage = ProtobufWriter()
		localeMessage.bytes(1, item.data)
		localeMessage.bytes(2, item.data)

		return [
			"Content-Type": "application/grpc",
			"Accept-Encoding": "identity",
			"grpc-accept-encoding": "identity",
			"User-Agent": appUserAgent,
			"x-bili-metadata-bin": metadata.data.base64EncodedString(),
			"x-bili-device-bin": device.data.base64EncodedString(),
			"x-bili-fawkes-req-bin": fawkes.data.base64EncodedString(),
			"x-bili-network-bin": network.data.base64EncodedString(),
			"x-bili-locale-bin": localeMessage.data.base64EncodedString(),
			"x-bili-trace-id": makeTraceID(),
			"buvid": buvid,
		]
	}

	/// Inflates an RFC 1952 gzip member using the system raw-DEFLATE decoder.
	public static func gunzip(_ data: Data) -> Data? {
		let bytes = [UInt8](data)
		guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
		let flags = bytes[3]
		var index = 10
		if flags & 0x04 != 0 {
			guard index + 2 <= bytes.count else { return nil }
			index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
		}
		for mask: UInt8 in [0x08, 0x10] where flags & mask != 0 {
			while index < bytes.count, bytes[index] != 0 { index += 1 }
			index += 1
		}
		if flags & 0x02 != 0 { index += 2 }
		guard index < bytes.count - 8 else { return nil }
		let deflated = Array(bytes[index ..< bytes.count - 8])
		let footer = bytes.suffix(4)
		let expected = footer.enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset * 8) }
		let capacity = min(max(expected, deflated.count * 4, 64), 8 << 20)
		var output = [UInt8](repeating: 0, count: capacity)
		let written = compression_decode_buffer(&output, capacity, deflated, deflated.count, nil, COMPRESSION_ZLIB)
		guard written > 0 else { return nil }
		return Data(output.prefix(written))
	}
}

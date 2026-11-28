import Darwin
import Foundation
import Network
import Security
import os

struct CastQualityOption: Equatable, Sendable {
    let id: Int
    let desc: String
}

struct ResolvedCastStream: Equatable, Sendable {
    let sourceURL: URL
    let playbackURL: URL
    let title: String
    let mimeType: String
    let isLive: Bool
    let quality: Int
    let availableQualities: [CastQualityOption]
    let headers: [String: String]
}

enum CastStreamError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedMode
    case missingMediaIdentity
    case noPlayableStream

    var errorDescription: String? {
        switch self {
        case .unsupportedMode:
            return String(localized: "Cannot cast offline video")
        case .missingMediaIdentity:
            return String(localized: "No active video to cast")
        case .noPlayableStream:
            return String(localized: "No playable cast stream available")
        }
    }
}

struct ParsedHTTPRequest: Equatable, Sendable {
    let method: String
    let path: String
    let headers: [String: String]

    var rangeHeader: String? { headers["range"] }
}

// MARK: - Local LAN Anti-Hotlink Range & HLS Proxy

final class CastLocalStreamProxy: @unchecked Sendable {
    enum ParsedByteRange: Equatable, Sendable {
        case range(start: Int64, end: Int64?)
        case suffix(Int64)
    }

    struct SegmentSubRange: Equatable, Sendable {
        let upstreamStart: Int64
        let upstreamEnd: Int64
        let contentLength: Int64
        let isPartial: Bool
        let clientContentRange: String?
    }

    enum SegmentSubRangeResolution: Equatable, Sendable {
        case valid(SegmentSubRange)
        case unsatisfiable(totalLength: Int64)
    }

    enum ProxyRoute: Equatable, Sendable {
        case singleFile
        case hlsMaster
        case hlsVideoPlaylist
        case hlsAudioPlaylist
        case hlsVideoInit
        case hlsAudioInit
        case hlsVideoSegment(start: Int64, end: Int64)
        case hlsAudioSegment(start: Int64, end: Int64)
        case liveHLSManifest
        case liveHLSProxy(encodedURL: String, isManifest: Bool)
    }

    private enum ActiveSessionKind: Sendable {
        case singleFile(upstreamURLs: [URL], mimeType: String)
        case vodHLS(
            masterPlaylist: Data,
            videoPlaylist: Data,
            audioPlaylist: Data?,
            videoInitData: Data,
            audioInitData: Data?,
            videoUpstreamURLs: [URL],
            audioUpstreamURLs: [URL]
        )
        case liveHLS(
            manifestURLs: [URL],
            proxyBaseURL: String
        )
    }

    private struct ActiveSession: Sendable {
        let token: String
        let headers: [String: String]
        let kind: ActiveSessionKind
    }

    static let maxRetainedSessions = 3

    private struct ListenerState {
        var listener: NWListener?
        var port: UInt16?
        var readyWaiters: [UUID: CheckedContinuation<UInt16?, Never>] = [:]
        var recentSessions: [ActiveSession] = []
        var connections: [ObjectIdentifier: NWConnection] = [:]
        var mediaSegmentRequestCount: Int = 0
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: ListenerState())
    private let queue = DispatchQueue(label: "com.swiftpili.cast.proxy", qos: .userInitiated)
    private let sessionDelegate = ProxySessionDelegate()
    private let upstreamSession: URLSession
    private let manifestFetchSession: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 0
        config.httpShouldSetCookies = false
        self.upstreamSession = URLSession(
            configuration: config,
            delegate: sessionDelegate,
            delegateQueue: nil
        )

        let manifestConfig = URLSessionConfiguration.ephemeral
        manifestConfig.urlCache = nil
        manifestConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        manifestConfig.timeoutIntervalForRequest = 10
        manifestConfig.timeoutIntervalForResource = 15
        manifestConfig.httpShouldSetCookies = false
        self.manifestFetchSession = URLSession(configuration: manifestConfig)
    }

    deinit {
        stop()
        upstreamSession.invalidateAndCancel()
        manifestFetchSession.invalidateAndCancel()
    }

    var mediaSegmentRequestCount: Int {
        stateLock.withLock { $0.mediaSegmentRequestCount }
    }

    var retainedSessionTokens: [String] {
        stateLock.withLock { $0.recentSessions.map(\.token) }
    }

    // MARK: - Pure Helpers (Testable)

    static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func httpReasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        default: return "OK"
        }
    }

    static func makeProxyURL(
        host: String,
        port: UInt16,
        token: String,
        fileExtension: String = "mp4"
    ) -> URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, port > 0, !trimmedToken.isEmpty else { return nil }
        let safeExt = fileExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        let suffix = safeExt.isEmpty ? "" : ".\(safeExt)"
        var components = URLComponents()
        components.scheme = "http"
        components.host = trimmedHost
        components.port = Int(port)
        components.path = "/cast/\(trimmedToken)\(suffix)"
        return components.url
    }

    static func makeSessionProxyURL(
        host: String,
        port: UInt16,
        token: String,
        relativePath: String
    ) -> URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\r\n"))
        guard !trimmedHost.isEmpty, port > 0, !trimmedToken.isEmpty, !cleanedRel.isEmpty else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = trimmedHost
        components.port = Int(port)
        components.path = "/cast/\(trimmedToken)/\(cleanedRel)"
        return components.url
    }

    static func extractToken(fromRequestPath path: String) -> String? {
        let cleanPath: String
        if let queryIndex = path.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            cleanPath = String(path[..<queryIndex])
        } else {
            cleanPath = path
        }

        let prefix = "/cast/"
        guard cleanPath.hasPrefix(prefix) else { return nil }
        let remainder = String(cleanPath.dropFirst(prefix.count))
        guard !remainder.isEmpty,
              !remainder.contains("/"),
              !remainder.contains("..")
        else { return nil }

        let tokenPart: String
        if let dotIndex = remainder.firstIndex(of: ".") {
            tokenPart = String(remainder[..<dotIndex])
        } else {
            tokenPart = remainder
        }

        guard isWellFormedToken(tokenPart) else { return nil }
        return tokenPart
    }

    static func parseRoute(fromRequestPath path: String) -> (token: String, route: ProxyRoute)? {
        let withoutFragment: String
        if let hashIndex = path.firstIndex(of: "#") {
            withoutFragment = String(path[..<hashIndex])
        } else {
            withoutFragment = path
        }

        let cleanPath: String
        let queryString: String?
        if let qIndex = withoutFragment.firstIndex(of: "?") {
            cleanPath = String(withoutFragment[..<qIndex])
            queryString = String(withoutFragment[withoutFragment.index(after: qIndex)...])
        } else {
            cleanPath = withoutFragment
            queryString = nil
        }

        let prefix = "/cast/"
        guard cleanPath.hasPrefix(prefix), !cleanPath.contains("..") else { return nil }
        let remainder = String(cleanPath.dropFirst(prefix.count))
        guard !remainder.isEmpty else { return nil }

        // Legacy single-file path: /cast/<token>[.<ext>]
        if !remainder.contains("/") {
            let tokenPart: String
            if let dotIndex = remainder.firstIndex(of: ".") {
                tokenPart = String(remainder[..<dotIndex])
            } else {
                tokenPart = remainder
            }
            guard isWellFormedToken(tokenPart) else { return nil }
            return (tokenPart, .singleFile)
        }

        // Session multi-route path: /cast/<token>/<subpath...>
        let parts = remainder.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let tokenPart = parts[0]
        guard isWellFormedToken(tokenPart) else { return nil }

        let subpath = parts.dropFirst()
        if subpath.count == 1 {
            let leaf = parts[1]
            switch leaf {
            case "master.m3u8":
                return (tokenPart, .hlsMaster)
            case "video.m3u8":
                return (tokenPart, .hlsVideoPlaylist)
            case "audio.m3u8":
                return (tokenPart, .hlsAudioPlaylist)
            case "video-init.mp4":
                return (tokenPart, .hlsVideoInit)
            case "audio-init.mp4":
                return (tokenPart, .hlsAudioInit)
            case "live.m3u8":
                return (tokenPart, .liveHLSManifest)
            case "live-proxy":
                guard let queryString else { return nil }
                var encodedURL: String?
                var isManifest = false
                for item in queryString.split(separator: "&") {
                    let kv = item.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let key = String(kv[0])
                    let val = String(kv[1])
                    if key == "u" {
                        encodedURL = val
                    } else if key == "m" {
                        isManifest = (val == "1" || val.lowercased() == "true")
                    }
                }
                guard let encodedURL, !encodedURL.isEmpty else { return nil }
                return (tokenPart, .liveHLSProxy(encodedURL: encodedURL, isManifest: isManifest))
            default:
                if leaf == "live.flv" || leaf == "stream.mp4" || leaf.hasPrefix("stream.") {
                    return (tokenPart, .singleFile)
                }
                return nil
            }
        }

        if subpath.count == 2 {
            let dir = parts[1]
            let segName = parts[2]
            guard (dir == "vseg" || dir == "aseg"),
                  segName.hasSuffix(".m4s")
            else { return nil }
            let rangeSpec = String(segName.dropLast(4))
            let bounds = rangeSpec.split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2,
                  let start = Int64(bounds[0]),
                  let end = Int64(bounds[1]),
                  start >= 0,
                  start <= end
            else { return nil }
            if dir == "vseg" {
                return (tokenPart, .hlsVideoSegment(start: start, end: end))
            } else {
                return (tokenPart, .hlsAudioSegment(start: start, end: end))
            }
        }

        return nil
    }

    private static func isWellFormedToken(_ token: String) -> Bool {
        !token.isEmpty
            && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isValidToken(_ candidate: String?, activeToken: String?) -> Bool {
        guard let candidate, let activeToken,
              !candidate.isEmpty, !activeToken.isEmpty
        else { return false }
        let lhs = Array(candidate.utf8)
        let rhs = Array(activeToken.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count {
            diff |= lhs[i] ^ rhs[i]
        }
        return diff == 0
    }

    static func isValidToken(_ candidate: String?, activeTokens: [String]) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        return activeTokens.contains { isValidToken(candidate, activeToken: $0) }
    }

    static func appendingRetainedToken(
        _ token: String,
        to existingTokens: [String],
        maxCount: Int = maxRetainedSessions
    ) -> [String] {
        guard maxCount > 0 else { return [] }
        var updated = existingTokens.filter { !isValidToken($0, activeToken: token) }
        updated.append(token)
        if updated.count > maxCount {
            updated.removeFirst(updated.count - maxCount)
        }
        return updated
    }

    static func parseHTTPRequestHead(_ raw: String) -> ParsedHTTPRequest? {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard let requestLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !requestLine.isEmpty
        else { return nil }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { break }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }
        return ParsedHTTPRequest(method: method, path: path, headers: headers)
    }

    static func formatHTTPResponseHead(
        statusCode: Int,
        contentType: String?,
        contentLength: Int64?,
        contentRange: String?,
        acceptRanges: String?
    ) -> Data {
        let reason = httpReasonPhrase(for: statusCode)
        var lines = ["HTTP/1.1 \(statusCode) \(reason)"]
        if let contentType, !contentType.isEmpty {
            lines.append("Content-Type: \(contentType)")
        }
        if let contentLength, contentLength >= 0 {
            lines.append("Content-Length: \(contentLength)")
        }
        if let contentRange, !contentRange.isEmpty {
            lines.append("Content-Range: \(contentRange)")
        }
        if let acceptRanges, !acceptRanges.isEmpty {
            lines.append("Accept-Ranges: \(acceptRanges)")
        } else {
            lines.append("Accept-Ranges: bytes")
        }
        lines.append("Connection: close")
        lines.append("")
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    static func parseContentRangeTotalLength(_ contentRange: String?) -> Int64? {
        guard let contentRange else { return nil }
        guard let slashIndex = contentRange.lastIndex(of: "/") else { return nil }
        let totalString = contentRange[contentRange.index(after: slashIndex)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let total = Int64(totalString), total >= 0 else { return nil }
        return total
    }

    static func parseByteRangeHeader(_ rangeHeader: String?) -> ParsedByteRange? {
        guard let raw = rangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        let lower = raw.lowercased()
        guard lower.hasPrefix("bytes=") else { return nil }
        let specList = raw.dropFirst("bytes=".count)
        let firstSpec = specList.split(separator: ",", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard let dashIndex = firstSpec.firstIndex(of: "-") else { return nil }

        let startPart = firstSpec[..<dashIndex].trimmingCharacters(in: .whitespaces)
        let endPart = firstSpec[firstSpec.index(after: dashIndex)...].trimmingCharacters(in: .whitespaces)

        if startPart.isEmpty {
            guard let suffixLen = Int64(endPart), suffixLen > 0 else { return nil }
            return .suffix(suffixLen)
        }

        guard let start = Int64(startPart), start >= 0 else { return nil }
        if endPart.isEmpty {
            return .range(start: start, end: nil)
        }
        guard let end = Int64(endPart), end >= start else { return nil }
        return .range(start: start, end: end)
    }

    static func resolveSegmentSubRange(
        clientRangeHeader: String?,
        segmentStart: Int64,
        segmentEnd: Int64
    ) -> SegmentSubRangeResolution {
        guard segmentStart >= 0, segmentStart <= segmentEnd else {
            return .unsatisfiable(totalLength: 0)
        }
        let segmentLength = segmentEnd - segmentStart + 1
        guard let trimmed = clientRangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return .valid(SegmentSubRange(
                upstreamStart: segmentStart,
                upstreamEnd: segmentEnd,
                contentLength: segmentLength,
                isPartial: false,
                clientContentRange: nil
            ))
        }

        guard let parsed = parseByteRangeHeader(trimmed) else {
            return .unsatisfiable(totalLength: segmentLength)
        }

        let relStart: Int64
        let relEnd: Int64
        switch parsed {
        case .range(let start, let end):
            guard start >= 0, start < segmentLength else {
                return .unsatisfiable(totalLength: segmentLength)
            }
            relStart = start
            relEnd = min(end ?? (segmentLength - 1), segmentLength - 1)
            guard relEnd >= relStart else {
                return .unsatisfiable(totalLength: segmentLength)
            }
        case .suffix(let suffixLen):
            guard suffixLen > 0 else {
                return .unsatisfiable(totalLength: segmentLength)
            }
            let clamped = min(suffixLen, segmentLength)
            relStart = segmentLength - clamped
            relEnd = segmentLength - 1
        }

        let length = relEnd - relStart + 1
        return .valid(SegmentSubRange(
            upstreamStart: segmentStart + relStart,
            upstreamEnd: segmentStart + relEnd,
            contentLength: length,
            isPartial: true,
            clientContentRange: "bytes \(relStart)-\(relEnd)/\(segmentLength)"
        ))
    }

    static func base64URLEncode(_ string: String) -> String {
        Data(string.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ encoded: String) -> String? {
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func rewriteLiveHLSManifest(
        _ manifest: String,
        manifestURL: URL,
        proxyBaseURL: String
    ) -> String {
        let base = proxyBaseURL.hasSuffix("/") ? String(proxyBaseURL.dropLast()) : proxyBaseURL
        let normalized = manifest.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var outputLines: [String] = []
        outputLines.reserveCapacity(lines.count)
        var nextURIIsManifest = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                outputLines.append("")
                continue
            }

            if trimmed.hasPrefix("#") {
                if trimmed.hasPrefix("#EXT-X-STREAM-INF") {
                    nextURIIsManifest = true
                }
                if trimmed.contains("URI=\"") {
                    let isMediaTag = trimmed.hasPrefix("#EXT-X-MEDIA")
                    let rewritten = rewriteURIAttributes(
                        in: trimmed,
                        manifestURL: manifestURL,
                        proxyBaseURL: base,
                        defaultIsManifest: isMediaTag
                    )
                    outputLines.append(rewritten)
                } else {
                    outputLines.append(trimmed)
                }
            } else {
                let isManifest = nextURIIsManifest || isLikelyPlaylistURI(trimmed)
                nextURIIsManifest = false
                if let resolved = URL(string: trimmed, relativeTo: manifestURL)?.absoluteURL,
                   let scheme = resolved.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    let encoded = base64URLEncode(resolved.absoluteString)
                    outputLines.append("\(base)/live-proxy?u=\(encoded)&m=\(isManifest ? "1" : "0")")
                } else {
                    outputLines.append(trimmed)
                }
            }
        }

        return outputLines.joined(separator: "\n")
    }

    private static func rewriteURIAttributes(
        in tagLine: String,
        manifestURL: URL,
        proxyBaseURL: String,
        defaultIsManifest: Bool
    ) -> String {
        var result = ""
        var searchStart = tagLine.startIndex
        let marker = "URI=\""

        while let markerRange = tagLine.range(of: marker, range: searchStart..<tagLine.endIndex) {
            result.append(contentsOf: tagLine[searchStart..<markerRange.upperBound])
            guard let closingQuote = tagLine[markerRange.upperBound...].firstIndex(of: "\"") else {
                result.append(contentsOf: tagLine[markerRange.upperBound...])
                return result
            }
            let rawURI = String(tagLine[markerRange.upperBound..<closingQuote])
            if let resolved = URL(string: rawURI, relativeTo: manifestURL)?.absoluteURL,
               let scheme = resolved.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                let isManifest = defaultIsManifest || isLikelyPlaylistURI(rawURI)
                let encoded = base64URLEncode(resolved.absoluteString)
                result.append("\(proxyBaseURL)/live-proxy?u=\(encoded)&m=\(isManifest ? "1" : "0")")
            } else {
                result.append(rawURI)
            }
            result.append("\"")
            searchStart = tagLine.index(after: closingQuote)
        }
        result.append(contentsOf: tagLine[searchStart..<tagLine.endIndex])
        return result
    }

    private static func isLikelyPlaylistURI(_ uri: String) -> Bool {
        let noQuery = uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
        return noQuery.lowercased().hasSuffix(".m3u8")
    }

    static func fileExtension(for url: URL, mimeType: String) -> String {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "flv", "m3u8", "ts", "mkv"].contains(ext) {
            return ext
        }
        switch mimeType.lowercased() {
        case "video/x-flv": return "flv"
        case "application/vnd.apple.mpegurl", "application/x-mpegurl": return "m3u8"
        default: return "mp4"
        }
    }

    static func localWiFiIPv4Address() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return nil
        }
        defer { freeifaddrs(ifaddrPointer) }

        var preferredAddress: String?
        var fallbackAddress: String?

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK

            if isUp && !isLoopback,
               let addrPtr = interface.ifa_addr,
               addrPtr.pointee.sa_family == UInt8(AF_INET) {
                let name = interface.ifa_name.map { String(cString: $0) } ?? ""
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addrPtr,
                    socklen_t(addrPtr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if result == 0 {
                    let nullIndex = hostname.firstIndex(of: 0) ?? hostname.endIndex
                    let ip = String(decoding: hostname[..<nullIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") {
                        if name == "en0" {
                            preferredAddress = ip
                            break
                        } else if name.hasPrefix("en") || name.hasPrefix("bridge") {
                            if fallbackAddress == nil {
                                fallbackAddress = ip
                            }
                        }
                    }
                }
            }
            cursor = interface.ifa_next
        }

        return preferredAddress ?? fallbackAddress
    }

    // MARK: - Stream Registration & Lifecycle

    func registerStream(
        upstreamURL: URL,
        backupURLs: [URL] = [],
        headers: [String: String],
        mimeType: String,
        pathName: String? = nil
    ) async -> URL? {
        guard let lanIP = Self.localWiFiIPv4Address() else {
            PlayerLog.log("[CastProxy] No LAN Wi-Fi IPv4 address available; falling back to direct URL")
            return nil
        }
        guard let port = await ensureListenerPort() else {
            PlayerLog.log("[CastProxy] Failed to bind local proxy listener; falling back to direct URL")
            return nil
        }

        let token = Self.generateToken()
        let allURLs = Self.deduplicatedURLs([upstreamURL] + backupURLs)
        let session = ActiveSession(
            token: token,
            headers: headers,
            kind: .singleFile(upstreamURLs: allURLs, mimeType: mimeType)
        )
        installActiveSession(session)

        let proxyURL: URL?
        if let pathName, !pathName.isEmpty {
            proxyURL = Self.makeSessionProxyURL(host: lanIP, port: port, token: token, relativePath: pathName)
        } else {
            let ext = Self.fileExtension(for: upstreamURL, mimeType: mimeType)
            proxyURL = Self.makeProxyURL(host: lanIP, port: port, token: token, fileExtension: ext)
        }
        if let proxyURL {
            PlayerLog.log("[CastProxy] Registered single-file LAN proxy URL path=\(proxyURL.path) cdns=\(allURLs.count)")
        }
        return proxyURL
    }

    func registerVODHLSSession(
        videoUpstreamURLs: [URL],
        audioUpstreamURLs: [URL],
        headers: [String: String],
        videoInitData: Data,
        audioInitData: Data?,
        videoSegments: [PathAFMP4.SidxEntry],
        audioSegments: [PathAFMP4.SidxEntry]?,
        bandwidth: Int,
        videoCodec: String,
        audioCodec: String?
    ) async -> URL? {
        guard !videoUpstreamURLs.isEmpty, !videoSegments.isEmpty else { return nil }
        guard let lanIP = Self.localWiFiIPv4Address() else {
            PlayerLog.log("[CastProxy] No LAN Wi-Fi IPv4 address available for HLS session")
            return nil
        }
        guard let port = await ensureListenerPort() else {
            PlayerLog.log("[CastProxy] Failed to bind local proxy listener for HLS session")
            return nil
        }

        let token = Self.generateToken()
        let baseURL = "http://\(lanIP):\(port)/cast/\(token)"
        let hasAudio = audioInitData != nil
            && !(audioSegments?.isEmpty ?? true)
            && !audioUpstreamURLs.isEmpty

        let masterText = CastStreamResolver.buildHLSMasterPlaylist(
            baseURL: baseURL,
            bandwidth: bandwidth,
            videoCodec: videoCodec,
            audioCodec: hasAudio ? audioCodec : nil,
            hasAudio: hasAudio
        )
        let videoPlaylistText = CastStreamResolver.buildHLSMediaPlaylist(
            baseURL: baseURL,
            initFileName: "video-init.mp4",
            segmentPrefix: "vseg",
            segments: videoSegments
        )
        let audioPlaylistData: Data? = {
            guard hasAudio, let audioSegments else { return nil }
            let text = CastStreamResolver.buildHLSMediaPlaylist(
                baseURL: baseURL,
                initFileName: "audio-init.mp4",
                segmentPrefix: "aseg",
                segments: audioSegments
            )
            return Data(text.utf8)
        }()

        let session = ActiveSession(
            token: token,
            headers: headers,
            kind: .vodHLS(
                masterPlaylist: Data(masterText.utf8),
                videoPlaylist: Data(videoPlaylistText.utf8),
                audioPlaylist: audioPlaylistData,
                videoInitData: videoInitData,
                audioInitData: hasAudio ? audioInitData : nil,
                videoUpstreamURLs: Self.deduplicatedURLs(videoUpstreamURLs),
                audioUpstreamURLs: hasAudio ? Self.deduplicatedURLs(audioUpstreamURLs) : []
            )
        )
        installActiveSession(session)

        let masterURL = Self.makeSessionProxyURL(host: lanIP, port: port, token: token, relativePath: "master.m3u8")
        if masterURL != nil {
            PlayerLog.log("[CastProxy] Registered DASH HLS v7 proxy host=\(lanIP) port=\(port) vSegs=\(videoSegments.count) aSegs=\(audioSegments?.count ?? 0)")
        }
        return masterURL
    }

    func registerLiveHLSSession(
        upstreamURLs: [URL],
        headers: [String: String]
    ) async -> URL? {
        let deduped = Self.deduplicatedURLs(upstreamURLs)
        guard !deduped.isEmpty else { return nil }
        guard let lanIP = Self.localWiFiIPv4Address() else {
            PlayerLog.log("[CastProxy] No LAN Wi-Fi IPv4 address available for live HLS")
            return nil
        }
        guard let port = await ensureListenerPort() else {
            PlayerLog.log("[CastProxy] Failed to bind local proxy listener for live HLS")
            return nil
        }

        let token = Self.generateToken()
        let baseURL = "http://\(lanIP):\(port)/cast/\(token)"
        let session = ActiveSession(
            token: token,
            headers: headers,
            kind: .liveHLS(manifestURLs: deduped, proxyBaseURL: baseURL)
        )
        installActiveSession(session)

        let playlistURL = Self.makeSessionProxyURL(host: lanIP, port: port, token: token, relativePath: "live.m3u8")
        if playlistURL != nil {
            PlayerLog.log("[CastProxy] Registered Live HLS proxy host=\(lanIP) port=\(port) cdns=\(deduped.count)")
        }
        return playlistURL
    }

    private func installActiveSession(_ session: ActiveSession) {
        stateLock.withLock { state in
            state.recentSessions.removeAll { Self.isValidToken($0.token, activeToken: session.token) }
            state.recentSessions.append(session)
            if state.recentSessions.count > Self.maxRetainedSessions {
                state.recentSessions.removeFirst(state.recentSessions.count - Self.maxRetainedSessions)
            }
            state.mediaSegmentRequestCount = 0
        }
    }

    func clearActiveStream() {
        let connections = stateLock.withLock { state -> [NWConnection] in
            state.recentSessions.removeAll()
            state.mediaSegmentRequestCount = 0
            let existing = Array(state.connections.values)
            state.connections.removeAll()
            return existing
        }
        for connection in connections {
            connection.cancel()
        }
        sessionDelegate.cancelAll()
    }

    func stop() {
        let (listener, connections, waiters) = stateLock.withLock { state -> (
            NWListener?,
            [NWConnection],
            [CheckedContinuation<UInt16?, Never>]
        ) in
            state.recentSessions.removeAll()
            state.mediaSegmentRequestCount = 0
            state.port = nil
            let listener = state.listener
            state.listener = nil
            let connections = Array(state.connections.values)
            state.connections.removeAll()
            let waiters = Array(state.readyWaiters.values)
            state.readyWaiters.removeAll()
            return (listener, connections, waiters)
        }
        listener?.cancel()
        for connection in connections {
            connection.cancel()
        }
        sessionDelegate.cancelAll()
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }

    private static func deduplicatedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }
        return result
    }

    private func ensureListenerPort() async -> UInt16? {
        if let existingPort = stateLock.withLock({ $0.port }) {
            return existingPort
        }

        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            let (immediatePort, needsStart): (UInt16?, Bool) = stateLock.withLock { state in
                if let port = state.port {
                    return (port, false)
                }
                state.readyWaiters[waiterID] = continuation
                return (nil, state.listener == nil)
            }

            if let immediatePort {
                continuation.resume(returning: immediatePort)
                return
            }

            if needsStart {
                startListener()
            }

            queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self else { return }
                let timedOut = self.stateLock.withLock { $0.readyWaiters.removeValue(forKey: waiterID) }
                timedOut?.resume(returning: nil)
            }
        }
    }

    private func startListener() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)

            let installed = stateLock.withLock { state -> Bool in
                if state.listener != nil { return false }
                state.listener = listener
                return true
            }
            guard installed else {
                listener.cancel()
                return
            }

            listener.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .ready:
                    let boundPort = listener.port?.rawValue
                    let waiters = self.stateLock.withLock { state -> [CheckedContinuation<UInt16?, Never>] in
                        state.port = boundPort
                        let all = Array(state.readyWaiters.values)
                        state.readyWaiters.removeAll()
                        return all
                    }
                    for waiter in waiters {
                        waiter.resume(returning: boundPort)
                    }
                case .failed, .cancelled:
                    let waiters = self.stateLock.withLock { state -> [CheckedContinuation<UInt16?, Never>] in
                        if state.listener === listener {
                            state.listener = nil
                            state.port = nil
                        }
                        let all = Array(state.readyWaiters.values)
                        state.readyWaiters.removeAll()
                        return all
                    }
                    for waiter in waiters {
                        waiter.resume(returning: nil)
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }

            listener.start(queue: queue)
        } catch {
            let waiters = stateLock.withLock { state -> [CheckedContinuation<UInt16?, Never>] in
                let all = Array(state.readyWaiters.values)
                state.readyWaiters.removeAll()
                return all
            }
            for waiter in waiters {
                waiter.resume(returning: nil)
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        stateLock.withLock { $0.connections[key] = connection }

        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .failed, .cancelled:
                self?.stateLock.withLock { _ = $0.connections.removeValue(forKey: key) }
            default:
                break
            }
        }

        connection.start(queue: queue)
        readRequestHead(from: connection, buffer: Data())
    }

    private func readRequestHead(from connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            let headerDelimiter = Data([13, 10, 13, 10]) // \r\n\r\n
            if let range = accumulated.range(of: headerDelimiter) {
                let headData = accumulated[..<range.lowerBound]
                let headString = String(data: headData, encoding: .utf8)
                    ?? String(data: headData, encoding: .isoLatin1)
                    ?? ""
                self.handleHTTPRequest(headString, on: connection)
                return
            }

            if accumulated.count > 16_384 || isComplete {
                self.sendSimpleResponse(status: 400, on: connection)
                return
            }

            self.readRequestHead(from: connection, buffer: accumulated)
        }
    }

    private func handleHTTPRequest(_ rawHead: String, on connection: NWConnection) {
        guard let request = Self.parseHTTPRequestHead(rawHead) else {
            sendSimpleResponse(status: 400, on: connection)
            return
        }

        guard request.method == "GET" || request.method == "HEAD" else {
            sendSimpleResponse(status: 405, on: connection)
            return
        }

        guard let parsedRoute = Self.parseRoute(fromRequestPath: request.path) else {
            sendSimpleResponse(status: 403, on: connection)
            return
        }

        let matchedSession: ActiveSession? = stateLock.withLock { state in
            state.recentSessions.last { Self.isValidToken(parsedRoute.token, activeToken: $0.token) }
        }
        guard let activeSession = matchedSession else {
            sendSimpleResponse(status: 403, on: connection)
            return
        }

        let isHead = request.method == "HEAD"

        switch (activeSession.kind, parsedRoute.route) {
        case (.singleFile(let upstreamURLs, let mimeType), .singleFile):
            startPassthroughRelay(
                upstreamURLs: upstreamURLs,
                headers: activeSession.headers,
                clientRangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                fallbackContentType: mimeType,
                on: connection
            )

        case (.vodHLS(let masterPlaylist, _, _, _, _, _, _), .hlsMaster):
            sendInMemoryResponse(
                data: masterPlaylist,
                contentType: "application/vnd.apple.mpegurl",
                rangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                on: connection
            )

        case (.vodHLS(_, let videoPlaylist, _, _, _, _, _), .hlsVideoPlaylist):
            sendInMemoryResponse(
                data: videoPlaylist,
                contentType: "application/vnd.apple.mpegurl",
                rangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                on: connection
            )

        case (.vodHLS(_, _, let audioPlaylist, _, _, _, _), .hlsAudioPlaylist):
            guard let audioPlaylist else {
                sendSimpleResponse(status: 404, on: connection)
                return
            }
            sendInMemoryResponse(
                data: audioPlaylist,
                contentType: "application/vnd.apple.mpegurl",
                rangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                on: connection
            )

        case (.vodHLS(_, _, _, let videoInitData, _, _, _), .hlsVideoInit):
            sendInMemoryResponse(
                data: videoInitData,
                contentType: "video/mp4",
                rangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                on: connection
            )

        case (.vodHLS(_, _, _, _, let audioInitData, _, _), .hlsAudioInit):
            guard let audioInitData else {
                sendSimpleResponse(status: 404, on: connection)
                return
            }
            sendInMemoryResponse(
                data: audioInitData,
                contentType: "audio/mp4",
                rangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                on: connection
            )

        case (.vodHLS(_, _, _, _, _, let videoURLs, _), .hlsVideoSegment(let start, let end)):
            handleSegmentRequest(
                sessionToken: activeSession.token,
                upstreamURLs: videoURLs,
                headers: activeSession.headers,
                segmentStart: start,
                segmentEnd: end,
                clientRangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                contentType: "video/mp4",
                on: connection
            )

        case (.vodHLS(_, _, _, _, _, _, let audioURLs), .hlsAudioSegment(let start, let end)):
            guard !audioURLs.isEmpty else {
                sendSimpleResponse(status: 404, on: connection)
                return
            }
            handleSegmentRequest(
                sessionToken: activeSession.token,
                upstreamURLs: audioURLs,
                headers: activeSession.headers,
                segmentStart: start,
                segmentEnd: end,
                clientRangeHeader: request.rangeHeader,
                isHeadRequest: isHead,
                contentType: "audio/mp4",
                on: connection
            )

        case (.liveHLS(let manifestURLs, let proxyBaseURL), .liveHLSManifest):
            serveLiveHLSManifest(
                candidateURLs: manifestURLs,
                headers: activeSession.headers,
                proxyBaseURL: proxyBaseURL,
                isHeadRequest: isHead,
                on: connection
            )

        case (.liveHLS(_, let proxyBaseURL), .liveHLSProxy(let encodedURL, let isManifest)):
            guard let decoded = Self.base64URLDecode(encodedURL),
                  let targetURL = URL(string: decoded),
                  let scheme = targetURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else {
                sendSimpleResponse(status: 400, on: connection)
                return
            }
            if isManifest {
                serveLiveHLSManifest(
                    candidateURLs: [targetURL],
                    headers: activeSession.headers,
                    proxyBaseURL: proxyBaseURL,
                    isHeadRequest: isHead,
                    on: connection
                )
            } else {
                let mime = CastStreamResolver.mimeType(for: targetURL, isLive: true)
                startPassthroughRelay(
                    upstreamURLs: [targetURL],
                    headers: activeSession.headers,
                    clientRangeHeader: request.rangeHeader,
                    isHeadRequest: isHead,
                    fallbackContentType: mime,
                    on: connection
                )
            }

        default:
            sendSimpleResponse(status: 404, on: connection)
        }
    }

    private func startPassthroughRelay(
        upstreamURLs: [URL],
        headers: [String: String],
        clientRangeHeader: String?,
        isHeadRequest: Bool,
        fallbackContentType: String,
        on connection: NWConnection
    ) {
        guard !upstreamURLs.isEmpty else {
            sendSimpleResponse(status: 502, on: connection)
            return
        }

        let trimmedClientRange = clientRangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasClientRange = !(trimmedClientRange?.isEmpty ?? true)
        let probeTotalLengthForHead = isHeadRequest && !hasClientRange
        let upstreamRange: String? = {
            if hasClientRange {
                return trimmedClientRange
            }
            if isHeadRequest {
                return "bytes=0-0"
            }
            return nil
        }()

        let relay = ProxyStreamRelay(
            connection: connection,
            upstreamSession: upstreamSession,
            sessionDelegate: sessionDelegate,
            upstreamURLs: upstreamURLs,
            headers: headers,
            upstreamRangeHeader: upstreamRange,
            mode: .passthrough(
                isHeadRequest: isHeadRequest,
                probeTotalLengthForHead: probeTotalLengthForHead
            ),
            fallbackContentType: fallbackContentType
        )
        bindConnectionLifecycle(connection, to: relay)
        relay.start()
    }

    private func handleSegmentRequest(
        sessionToken: String,
        upstreamURLs: [URL],
        headers: [String: String],
        segmentStart: Int64,
        segmentEnd: Int64,
        clientRangeHeader: String?,
        isHeadRequest: Bool,
        contentType: String,
        on connection: NWConnection
    ) {
        guard !upstreamURLs.isEmpty else {
            sendSimpleResponse(status: 502, on: connection)
            return
        }

        switch Self.resolveSegmentSubRange(
            clientRangeHeader: clientRangeHeader,
            segmentStart: segmentStart,
            segmentEnd: segmentEnd
        ) {
        case .unsatisfiable(let totalLength):
            let head = Self.formatHTTPResponseHead(
                statusCode: 416,
                contentType: nil,
                contentLength: 0,
                contentRange: "bytes */\(totalLength)",
                acceptRanges: "bytes"
            )
            connection.send(
                content: head,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in
                    connection.cancel()
                }
            )
        case .valid(let subRange):
            if !isHeadRequest {
                stateLock.withLock { state in
                    if Self.isValidToken(sessionToken, activeToken: state.recentSessions.last?.token) {
                        state.mediaSegmentRequestCount += 1
                    }
                }
            }
            let upstreamRange: String
            if isHeadRequest {
                upstreamRange = "bytes=\(subRange.upstreamStart)-\(subRange.upstreamStart)"
            } else {
                upstreamRange = "bytes=\(subRange.upstreamStart)-\(subRange.upstreamEnd)"
            }

            let relay = ProxyStreamRelay(
                connection: connection,
                upstreamSession: upstreamSession,
                sessionDelegate: sessionDelegate,
                upstreamURLs: upstreamURLs,
                headers: headers,
                upstreamRangeHeader: upstreamRange,
                mode: .segmentSlice(
                    isHeadRequest: isHeadRequest,
                    isPartial: subRange.isPartial,
                    contentLength: subRange.contentLength,
                    clientContentRange: subRange.clientContentRange
                ),
                fallbackContentType: contentType
            )
            bindConnectionLifecycle(connection, to: relay)
            relay.start()
        }
    }

    private func bindConnectionLifecycle(_ connection: NWConnection, to relay: ProxyStreamRelay) {
        let connectionKey = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self, weak relay] newState in
            switch newState {
            case .failed, .cancelled:
                relay?.cancelFromClient()
                self?.stateLock.withLock { _ = $0.connections.removeValue(forKey: connectionKey) }
            default:
                break
            }
        }
    }

    private func sendInMemoryResponse(
        data: Data,
        contentType: String,
        rangeHeader: String?,
        isHeadRequest: Bool,
        on connection: NWConnection
    ) {
        let totalLength = Int64(data.count)
        let trimmedRange = rangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines)

        let statusCode: Int
        let contentRange: String?
        let slice: Data

        if let trimmedRange, !trimmedRange.isEmpty {
            guard totalLength > 0 else {
                let head = Self.formatHTTPResponseHead(
                    statusCode: 416,
                    contentType: nil,
                    contentLength: 0,
                    contentRange: "bytes */0",
                    acceptRanges: "bytes"
                )
                connection.send(content: head, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            switch Self.resolveSegmentSubRange(
                clientRangeHeader: trimmedRange,
                segmentStart: 0,
                segmentEnd: totalLength - 1
            ) {
            case .unsatisfiable(let total):
                let head = Self.formatHTTPResponseHead(
                    statusCode: 416,
                    contentType: nil,
                    contentLength: 0,
                    contentRange: "bytes */\(total)",
                    acceptRanges: "bytes"
                )
                connection.send(content: head, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            case .valid(let sub):
                statusCode = 206
                contentRange = sub.clientContentRange
                let lower = data.startIndex + Int(sub.upstreamStart)
                let upper = data.startIndex + Int(sub.upstreamEnd) + 1
                slice = Data(data[lower..<upper])
            }
        } else {
            statusCode = 200
            contentRange = nil
            slice = data
        }

        let head = Self.formatHTTPResponseHead(
            statusCode: statusCode,
            contentType: contentType,
            contentLength: Int64(slice.count),
            contentRange: contentRange,
            acceptRanges: "bytes"
        )
        var payload = head
        if !isHeadRequest {
            payload.append(slice)
        }
        connection.send(
            content: payload,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in
                connection.cancel()
            }
        )
    }

    private struct SendableConnectionBox: @unchecked Sendable {
        let connection: NWConnection
    }

    private func serveLiveHLSManifest(
        candidateURLs: [URL],
        headers: [String: String],
        proxyBaseURL: String,
        isHeadRequest: Bool,
        on connection: NWConnection
    ) {
        let session = manifestFetchSession
        let box = SendableConnectionBox(connection: connection)
        Task { [weak self] in
            let conn = box.connection
            guard let self else {
                conn.cancel()
                return
            }
            for url in candidateURLs {
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.cachePolicy = .reloadIgnoringLocalCacheData
                for (k, v) in headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
                req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                do {
                    let (data, response) = try await session.data(for: req)
                    guard let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          let rawText = String(data: data, encoding: .utf8)
                              ?? String(data: data, encoding: .isoLatin1),
                          !rawText.isEmpty
                    else { continue }

                    let effectiveURL = http.url ?? url
                    let rewritten = Self.rewriteLiveHLSManifest(
                        rawText,
                        manifestURL: effectiveURL,
                        proxyBaseURL: proxyBaseURL
                    )
                    let bodyData = Data(rewritten.utf8)
                    let head = Self.formatHTTPResponseHead(
                        statusCode: 200,
                        contentType: "application/vnd.apple.mpegurl",
                        contentLength: Int64(bodyData.count),
                        contentRange: nil,
                        acceptRanges: "none"
                    )
                    var payload = head
                    if !isHeadRequest {
                        payload.append(bodyData)
                    }
                    conn.send(
                        content: payload,
                        contentContext: .finalMessage,
                        isComplete: true,
                        completion: .contentProcessed { _ in
                            box.connection.cancel()
                        }
                    )
                    return
                } catch {
                    continue
                }
            }
            self.sendSimpleResponse(status: 502, on: conn)
        }
    }

    private func sendSimpleResponse(status: Int, on connection: NWConnection) {
        let reason = Self.httpReasonPhrase(for: status)
        let payload = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private enum ProxyRelayMode: Sendable {
    case passthrough(isHeadRequest: Bool, probeTotalLengthForHead: Bool)
    case segmentSlice(
        isHeadRequest: Bool,
        isPartial: Bool,
        contentLength: Int64,
        clientContentRange: String?
    )

    var isHeadRequest: Bool {
        switch self {
        case .passthrough(let isHead, _): return isHead
        case .segmentSlice(let isHead, _, _, _): return isHead
        }
    }
}

private final class ProxyStreamRelay: @unchecked Sendable {
    private struct FlowState {
        var currentAttemptIndex = 0
        var currentTask: URLSessionDataTask?
        var inFlightBytes = 0
        var isSuspended = false
        var isClosed = false
        var sentHeaders = false
    }

    private static let highWaterMark = 1_048_576
    private static let lowWaterMark = 262_144

    private let connection: NWConnection
    private let upstreamSession: URLSession
    private let sessionDelegate: ProxySessionDelegate
    private let upstreamURLs: [URL]
    private let headers: [String: String]
    private let upstreamRangeHeader: String?
    private let mode: ProxyRelayMode
    private let fallbackContentType: String
    private let lock = OSAllocatedUnfairLock(initialState: FlowState())

    init(
        connection: NWConnection,
        upstreamSession: URLSession,
        sessionDelegate: ProxySessionDelegate,
        upstreamURLs: [URL],
        headers: [String: String],
        upstreamRangeHeader: String?,
        mode: ProxyRelayMode,
        fallbackContentType: String
    ) {
        self.connection = connection
        self.upstreamSession = upstreamSession
        self.sessionDelegate = sessionDelegate
        self.upstreamURLs = upstreamURLs
        self.headers = headers
        self.upstreamRangeHeader = upstreamRangeHeader
        self.mode = mode
        self.fallbackContentType = fallbackContentType
    }

    func start() {
        launchAttempt(index: 0)
    }

    private func launchAttempt(index: Int) {
        guard index < upstreamURLs.count else {
            sendBadGatewayAndClose()
            return
        }

        var upstreamRequest = URLRequest(url: upstreamURLs[index])
        upstreamRequest.httpMethod = "GET"
        upstreamRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (headerKey, headerValue) in headers {
            upstreamRequest.setValue(headerValue, forHTTPHeaderField: headerKey)
        }
        if let upstreamRangeHeader, !upstreamRangeHeader.isEmpty {
            upstreamRequest.setValue(upstreamRangeHeader, forHTTPHeaderField: "Range")
        }
        upstreamRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let dataTask = upstreamSession.dataTask(with: upstreamRequest)
        let shouldResume = lock.withLock { state -> Bool in
            if state.isClosed { return false }
            state.currentAttemptIndex = index
            state.currentTask = dataTask
            state.inFlightBytes = 0
            state.isSuspended = false
            return true
        }
        guard shouldResume else {
            dataTask.cancel()
            return
        }

        sessionDelegate.register(self, forTaskID: dataTask.taskIdentifier)
        dataTask.resume()
    }

    func handleResponse(
        _ response: HTTPURLResponse,
        from task: URLSessionDataTask
    ) -> URLSession.ResponseDisposition {
        enum Action {
            case ignore
            case retryNext(Int)
            case proceed
        }

        let action: Action = lock.withLock { state in
            if state.isClosed || state.currentTask !== task {
                return .ignore
            }
            if response.statusCode >= 400,
               !state.sentHeaders,
               state.currentAttemptIndex + 1 < upstreamURLs.count {
                let nextIndex = state.currentAttemptIndex + 1
                state.currentTask = nil
                return .retryNext(nextIndex)
            }
            state.sentHeaders = true
            if mode.isHeadRequest {
                state.isClosed = true
                state.currentTask = nil
            }
            return .proceed
        }

        switch action {
        case .ignore:
            return .cancel
        case .retryNext(let nextIndex):
            sessionDelegate.remove(taskID: task.taskIdentifier)
            launchAttempt(index: nextIndex)
            return .cancel
        case .proceed:
            break
        }

        let headData: Data
        let closeImmediatelyAfterHead: Bool

        switch mode {
        case .passthrough(let isHeadRequest, let probeTotalLengthForHead):
            let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? fallbackContentType
            let rawContentRange = response.value(forHTTPHeaderField: "Content-Range")
            let acceptRanges = response.value(forHTTPHeaderField: "Accept-Ranges") ?? "bytes"
            let rawContentLength: Int64? = {
                if let raw = response.value(forHTTPHeaderField: "Content-Length"),
                   let parsed = Int64(raw.trimmingCharacters(in: .whitespaces)) {
                    return parsed
                }
                return response.expectedContentLength >= 0 ? response.expectedContentLength : nil
            }()

            if probeTotalLengthForHead && (response.statusCode == 206 || response.statusCode == 200) {
                let totalLength = CastLocalStreamProxy.parseContentRangeTotalLength(rawContentRange)
                    ?? (response.statusCode == 200 ? rawContentLength : nil)
                headData = CastLocalStreamProxy.formatHTTPResponseHead(
                    statusCode: 200,
                    contentType: contentType,
                    contentLength: totalLength,
                    contentRange: nil,
                    acceptRanges: acceptRanges
                )
            } else {
                headData = CastLocalStreamProxy.formatHTTPResponseHead(
                    statusCode: response.statusCode,
                    contentType: contentType,
                    contentLength: rawContentLength,
                    contentRange: rawContentRange,
                    acceptRanges: acceptRanges
                )
            }
            closeImmediatelyAfterHead = isHeadRequest

        case .segmentSlice(let isHeadRequest, let isPartial, let contentLength, let clientContentRange):
            if response.statusCode >= 400 {
                lock.withLock {
                    $0.isClosed = true
                    $0.currentTask = nil
                }
                headData = CastLocalStreamProxy.formatHTTPResponseHead(
                    statusCode: response.statusCode,
                    contentType: nil,
                    contentLength: 0,
                    contentRange: nil,
                    acceptRanges: "bytes"
                )
                closeImmediatelyAfterHead = true
            } else {
                headData = CastLocalStreamProxy.formatHTTPResponseHead(
                    statusCode: isPartial ? 206 : 200,
                    contentType: fallbackContentType,
                    contentLength: contentLength,
                    contentRange: isPartial ? clientContentRange : nil,
                    acceptRanges: "bytes"
                )
                closeImmediatelyAfterHead = isHeadRequest
            }
        }

        if closeImmediatelyAfterHead {
            sessionDelegate.remove(taskID: task.taskIdentifier)
            connection.send(
                content: headData,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { [connection] _ in
                    connection.cancel()
                }
            )
            return .cancel
        }

        connection.send(content: headData, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.cancelFromClient()
            }
        })
        return .allow
    }

    func handleData(_ chunk: Data, from task: URLSessionDataTask) {
        guard !chunk.isEmpty else { return }
        let shouldSuspend: Bool? = lock.withLock { state in
            guard !state.isClosed, state.currentTask === task else { return nil }
            state.inFlightBytes += chunk.count
            if !state.isSuspended && state.inFlightBytes >= Self.highWaterMark {
                state.isSuspended = true
                return true
            }
            return false
        }
        guard let shouldSuspend else { return }
        if shouldSuspend {
            task.suspend()
        }

        let byteCount = chunk.count
        let taskID = task.taskIdentifier
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                self.cancelFromClient()
                return
            }
            let taskToResume = self.lock.withLock { state -> URLSessionDataTask? in
                guard state.currentTask?.taskIdentifier == taskID else { return nil }
                state.inFlightBytes = max(0, state.inFlightBytes - byteCount)
                if state.isSuspended && state.inFlightBytes <= Self.lowWaterMark && !state.isClosed {
                    state.isSuspended = false
                    return state.currentTask
                }
                return nil
            }
            taskToResume?.resume()
        })
    }

    func handleCompletion(error: Error?, from task: URLSessionTask) {
        enum Action {
            case ignore
            case retryNext(Int)
            case finish(sendBadGateway: Bool)
        }

        let action: Action = lock.withLock { state in
            if state.isClosed || state.currentTask !== task {
                return .ignore
            }
            if error != nil,
               !state.sentHeaders,
               state.currentAttemptIndex + 1 < upstreamURLs.count {
                let nextIndex = state.currentAttemptIndex + 1
                state.currentTask = nil
                return .retryNext(nextIndex)
            }
            state.isClosed = true
            state.currentTask = nil
            return .finish(sendBadGateway: error != nil && !state.sentHeaders)
        }

        switch action {
        case .ignore:
            return
        case .retryNext(let nextIndex):
            launchAttempt(index: nextIndex)
        case .finish(let sendBadGateway):
            if sendBadGateway {
                sendBadGatewayAndClose()
            } else {
                connection.send(
                    content: nil,
                    contentContext: .finalMessage,
                    isComplete: true,
                    completion: .contentProcessed { [connection] _ in
                        connection.cancel()
                    }
                )
            }
        }
    }

    func cancelFromClient() {
        let taskToCancel = lock.withLock { state -> URLSessionDataTask? in
            if state.isClosed { return nil }
            state.isClosed = true
            let task = state.currentTask
            state.currentTask = nil
            return task
        }
        if let taskToCancel {
            sessionDelegate.remove(taskID: taskToCancel.taskIdentifier)
            taskToCancel.cancel()
        }
    }

    private func sendBadGatewayAndClose() {
        let badGateway = Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(
            content: badGateway,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [connection] _ in
                connection.cancel()
            }
        )
    }
}

private final class ProxySessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let relaysLock = OSAllocatedUnfairLock(initialState: [Int: ProxyStreamRelay]())

    func register(_ relay: ProxyStreamRelay, forTaskID taskID: Int) {
        relaysLock.withLock { $0[taskID] = relay }
    }

    func remove(taskID: Int) {
        relaysLock.withLock { _ = $0.removeValue(forKey: taskID) }
    }

    func cancelAll() {
        let all = relaysLock.withLock { map -> [ProxyStreamRelay] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for relay in all {
            relay.cancelFromClient()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              let relay = relaysLock.withLock({ $0[dataTask.taskIdentifier] })
        else {
            completionHandler(.cancel)
            return
        }
        completionHandler(relay.handleResponse(http, from: dataTask))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let relay = relaysLock.withLock { $0[dataTask.taskIdentifier] }
        relay?.handleData(data, from: dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let relay = relaysLock.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        relay?.handleCompletion(error: error, from: task)
    }
}

// MARK: - Cast Stream Resolver

final class CastStreamResolver: Sendable {
    static let shared = CastStreamResolver()

    static let vodHeaders: [String: String] = [
        "Referer": BiliAPIClient.defaultReferer,
        "User-Agent": BiliAPIClient.defaultUserAgent,
    ]

    static let liveHeaders: [String: String] = [
        "Referer": "https://live.bilibili.com/",
        "User-Agent": BiliAPIClient.defaultUserAgent,
    ]

    enum DASHHeaderExtractResult: Equatable, Sendable {
        case success(initData: Data, sidxEntries: [PathAFMP4.SidxEntry])
        case needMoreData(requiredBytes: Int)
        case failed
    }

    let proxy = CastLocalStreamProxy()
    private let probeSession: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        self.probeSession = URLSession(configuration: config)
    }

    // MARK: - Pure Helpers (Testable)

    static func qualityDescription(for qn: Int) -> String {
        switch qn {
        case 127: return "8K"
        case 126: return String(localized: "Dolby Vision")
        case 125: return "HDR"
        case 120: return "4K"
        case 116: return "1080P60"
        case 112: return "1080P+"
        case 80: return "1080P"
        case 74: return "720P60"
        case 64: return "720P"
        case 32: return "480P"
        case 16: return "360P"
        default: return "\(qn)P"
        }
    }

    static func mimeType(for url: URL, isLive: Bool) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8":
            return "application/vnd.apple.mpegurl"
        case "flv":
            return "video/x-flv"
        case "ts":
            return "video/MP2T"
        case "mp4", "m4v":
            return "video/mp4"
        default:
            return isLive ? "video/x-flv" : "video/mp4"
        }
    }

    static func normalizeHLSCodecString(_ codec: String) -> String {
        let trimmed = codec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "hev1" {
            return "hvc1"
        }
        if trimmed.hasPrefix("hev1.") {
            return "hvc1." + trimmed.dropFirst("hev1.".count)
        }
        return trimmed
    }

    /// Rewrites HEVC sample entry fourCC `hev1` to `hvc1` inside `moov -> trak -> mdia -> minf -> stbl -> stsd`
    /// so Apple AVPlayer / AirPlay accepts Bilibili 4K/1080P60 HEVC fMP4 streams without error -12847.
    static func patchHEVCSampleEntryToHVC1IfNeeded(_ initData: Data) -> Data {
        let normalized = initData.startIndex == 0 ? initData : Data(initData)
        guard normalized.count >= 16 else { return normalized }

        var output = normalized
        var modified = false
        let hvc1Bytes: [UInt8] = [0x68, 0x76, 0x63, 0x31] // "hvc1"

        guard case .success(let topBoxes) = PathAFMP4.parseBoxesResult(normalized, range: 0..<normalized.count) else {
            return normalized
        }

        for moov in topBoxes where moov.type == "moov" {
            guard case .success(let moovChildren) = PathAFMP4.parseBoxesResult(normalized, range: moov.payload) else {
                continue
            }
            for trak in moovChildren where trak.type == "trak" {
                guard case .success(let trakChildren) = PathAFMP4.parseBoxesResult(normalized, range: trak.payload),
                      let mdia = trakChildren.first(where: { $0.type == "mdia" }),
                      case .success(let mdiaChildren) = PathAFMP4.parseBoxesResult(normalized, range: mdia.payload),
                      let minf = mdiaChildren.first(where: { $0.type == "minf" }),
                      case .success(let minfChildren) = PathAFMP4.parseBoxesResult(normalized, range: minf.payload),
                      let stbl = minfChildren.first(where: { $0.type == "stbl" }),
                      case .success(let stblChildren) = PathAFMP4.parseBoxesResult(normalized, range: stbl.payload),
                      let stsd = stblChildren.first(where: { $0.type == "stsd" })
                else { continue }

                // stsd FullBox header: 4 bytes version/flags + 4 bytes entry_count
                let entriesStart = stsd.payload.lowerBound + 8
                guard entriesStart < stsd.payload.upperBound else { continue }
                guard case .success(let sampleEntries) = PathAFMP4.parseBoxesResult(
                    normalized,
                    range: entriesStart..<stsd.payload.upperBound
                ) else { continue }

                for entry in sampleEntries where entry.type == "hev1" {
                    let fourCCStart = entry.range.lowerBound + 4
                    let fourCCEnd = fourCCStart + 4
                    guard fourCCEnd <= output.count else { continue }
                    output.replaceSubrange(fourCCStart..<fourCCEnd, with: hvc1Bytes)
                    modified = true
                }
            }
        }

        return modified ? output : normalized
    }

    static func selectDASHVideoStream(
        from streams: [PlayURLResult.DashInfo.DashStream],
        requestedQuality: Int
    ) -> PlayURLResult.DashInfo.DashStream? {
        let valid = streams.filter { !validHTTPURLs(from: $0.allURLs).isEmpty }
        guard !valid.isEmpty else { return nil }

        let targetQuality: Int = {
            if requestedQuality > 0 {
                if valid.contains(where: { $0.id == requestedQuality }) {
                    return requestedQuality
                }
                if let bestLower = valid.map(\.id).filter({ $0 <= requestedQuality }).max() {
                    return bestLower
                }
            }
            return valid[0].id
        }()

        let candidates = valid.filter { $0.id == targetQuality }
        guard !candidates.isEmpty else { return valid.first }

        return candidates.max { lhs, rhs in
            let lRank = videoCodecPriority(lhs.codecs, qualityID: targetQuality)
            let rRank = videoCodecPriority(rhs.codecs, qualityID: targetQuality)
            if lRank != rRank {
                return lRank < rRank
            }
            return lhs.bandwidth < rhs.bandwidth
        }
    }

    private static func videoCodecPriority(_ codecs: String, qualityID: Int) -> Int {
        let lower = codecs.lowercased()
        let isAV1 = lower.hasPrefix("av01")
        let isDolbyOrHVC1 = lower.hasPrefix("hvc1") || lower.hasPrefix("dvh1") || lower.hasPrefix("dvhe")
        let isHEV1 = lower.hasPrefix("hev1")
        let isAVC = lower.hasPrefix("avc1") || lower.hasPrefix("avc3")

        if qualityID >= 120 {
            if isDolbyOrHVC1 { return 40 }
            if isHEV1 { return 35 }
            if isAVC { return 25 }
            if !isAV1 { return 15 }
            return 5
        } else {
            if isAVC { return 40 }
            if isDolbyOrHVC1 { return 30 }
            if isHEV1 { return 25 }
            if !isAV1 { return 15 }
            return 5
        }
    }

    static func selectDASHAudioStream(
        from streams: [PlayURLResult.DashInfo.DashStream]?
    ) -> PlayURLResult.DashInfo.DashStream? {
        guard let streams else { return nil }
        let valid = streams.filter { !validHTTPURLs(from: $0.allURLs).isEmpty }
        guard !valid.isEmpty else { return nil }

        let aacStreams = valid.filter {
            let lower = $0.codecs.lowercased()
            return lower.hasPrefix("mp4a") && !lower.contains("flac")
        }
        if let bestAAC = aacStreams.max(by: { $0.bandwidth < $1.bandwidth }) {
            return bestAAC
        }

        let nonFlac = valid.filter { !$0.codecs.lowercased().contains("flac") }
        return nonFlac.max(by: { $0.bandwidth < $1.bandwidth })
    }

    static func extractDASHInitAndSidx(from headData: Data) -> DASHHeaderExtractResult {
        let data = headData.startIndex == 0 ? headData : Data(headData)
        guard !data.isEmpty else { return .needMoreData(requiredBytes: 32_768) }

        let boxes: [PathAFMP4.Box]
        switch PathAFMP4.movieHeaderBoxesResult(data) {
        case .success(let parsedBoxes):
            boxes = parsedBoxes
        case .needMoreData(let req):
            if case .needMoreData(let exactReq) = PathAFMP4.parseBoxesResult(data, range: 0..<data.count) {
                return .needMoreData(requiredBytes: data.count + exactReq + 16_384)
            }
            return .needMoreData(requiredBytes: data.count + max(req, 32_768))
        case .malformed, .unsupported:
            return .failed
        }

        guard let moovBox = boxes.first(where: { $0.type == "moov" }) else {
            return .failed
        }
        let initData = Data(data[0..<moovBox.range.upperBound])

        if let sidxBox = boxes.first(where: { $0.type == "sidx" && $0.range.lowerBound >= moovBox.range.upperBound })
            ?? boxes.first(where: { $0.type == "sidx" })
        {
            let sidxData = Data(data[sidxBox.range])
            switch PathAFMP4.parseSidxResult(sidxData, sidxAbsoluteStart: sidxBox.range.lowerBound) {
            case .success(let entries):
                guard !entries.isEmpty else { return .failed }
                return .success(initData: initData, sidxEntries: entries)
            case .needMoreData(let req):
                return .needMoreData(requiredBytes: data.count + req)
            case .malformed, .unsupported:
                return .failed
            }
        }

        let nextPos = boxes.last?.range.upperBound ?? moovBox.range.upperBound
        if nextPos >= data.count {
            return .needMoreData(requiredBytes: data.count + 32_768)
        }

        switch PathAFMP4.parseBoxesResult(data, range: nextPos..<data.count) {
        case .needMoreData(let exactReq):
            if data.count - nextPos >= 8 {
                let fourCC = String(decoding: data[(nextPos + 4)..<(nextPos + 8)], as: UTF8.self)
                if fourCC == "moof" || fourCC == "mdat" {
                    return .failed
                }
            }
            return .needMoreData(requiredBytes: data.count + exactReq)
        case .success(let trailingBoxes):
            if let sidxBox = trailingBoxes.first(where: { $0.type == "sidx" }) {
                let sidxData = Data(data[sidxBox.range])
                if case .success(let entries) = PathAFMP4.parseSidxResult(
                    sidxData,
                    sidxAbsoluteStart: sidxBox.range.lowerBound
                ), !entries.isEmpty {
                    return .success(initData: initData, sidxEntries: entries)
                }
            }
            return .failed
        case .malformed, .unsupported:
            return .failed
        }
    }

    static func buildHLSMasterPlaylist(
        baseURL: String,
        bandwidth: Int,
        videoCodec: String,
        audioCodec: String?,
        hasAudio: Bool
    ) -> String {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let normalizedVideoCodec = normalizeHLSCodecString(videoCodec)
        let normalizedAudioCodec = audioCodec?.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-INDEPENDENT-SEGMENTS",
        ]

        if hasAudio {
            lines.append(
                "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(base)/audio.m3u8\""
            )
        }

        var streamAttrs: [String] = ["BANDWIDTH=\(max(bandwidth, 1))"]
        var codecParts: [String] = []
        if !normalizedVideoCodec.isEmpty {
            codecParts.append(normalizedVideoCodec)
        }
        if hasAudio, let normalizedAudioCodec, !normalizedAudioCodec.isEmpty {
            codecParts.append(normalizedAudioCodec)
        }
        if !codecParts.isEmpty {
            streamAttrs.append("CODECS=\"\(codecParts.joined(separator: ","))\"")
        }
        if hasAudio {
            streamAttrs.append("AUDIO=\"audio\"")
        }

        lines.append("#EXT-X-STREAM-INF:\(streamAttrs.joined(separator: ","))")
        lines.append("\(base)/video.m3u8")
        return lines.joined(separator: "\n") + "\n"
    }

    static func buildHLSMediaPlaylist(
        baseURL: String,
        initFileName: String,
        segmentPrefix: String,
        segments: [PathAFMP4.SidxEntry]
    ) -> String {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let maxDuration = segments.map(\.durationSeconds).max() ?? 1.0
        let targetDuration = max(1, Int(ceil(maxDuration)))
        let posixLocale = Locale(identifier: "en_US_POSIX")

        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(targetDuration)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MAP:URI=\"\(base)/\(initFileName)\"",
        ]
        lines.reserveCapacity(lines.count + segments.count * 2 + 1)

        for entry in segments where entry.size > 0 && entry.offset >= 0 {
            let duration = max(0.001, entry.durationSeconds.isFinite ? entry.durationSeconds : 1.0)
            let formattedDur = String(format: "%.6f", locale: posixLocale, duration)
            let endByte = entry.offset + entry.size - 1
            lines.append("#EXTINF:\(formattedDur),")
            lines.append("\(base)/\(segmentPrefix)/\(entry.offset)-\(endByte).m4s")
        }

        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    static func validHTTPURLs(from rawURLs: [String]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for raw in rawURLs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  seen.insert(url.absoluteString).inserted
            else { continue }
            result.append(url)
        }
        return result
    }

    // MARK: - Stream Resolution

    func resolveVOD(
        aid: Int,
        cid: Int,
        epId: Int?,
        title: String,
        preferredQuality: Int,
        useLANProxy: Bool,
        forceSingleFileMP4: Bool = false
    ) async throws -> ResolvedCastStream {
        let requestedQuality = preferredQuality > 0 ? preferredQuality : 80

        if !forceSingleFileMP4 && useLANProxy {
            if let dashStream = await tryResolveVODDASHAsHLS(
                aid: aid,
                cid: cid,
                epId: epId,
                title: title,
                requestedQuality: requestedQuality
            ) {
                return dashStream
            }
            PlayerLog.log("[CastResolver] DASH HLS unavailable; falling back to single-file MP4 (fnval=1)")
        }

        return try await resolveVODSingleFileMP4(
            aid: aid,
            cid: cid,
            epId: epId,
            title: title,
            requestedQuality: requestedQuality,
            useLANProxy: useLANProxy
        )
    }

    private func tryResolveVODDASHAsHLS(
        aid: Int,
        cid: Int,
        epId: Int?,
        title: String,
        requestedQuality: Int
    ) async -> ResolvedCastStream? {
        guard let result = try? await fetchPlayURL(
            aid: aid,
            cid: cid,
            epId: epId,
            quality: requestedQuality,
            fnval: 4048
        ),
        let dash = result.dash,
        let videoStream = Self.selectDASHVideoStream(from: dash.video, requestedQuality: requestedQuality)
        else { return nil }

        let videoURLs = Self.validHTTPURLs(from: videoStream.allURLs)
        guard let primaryVideoURL = videoURLs.first else { return nil }

        let audioStream = Self.selectDASHAudioStream(from: dash.audio)
        let audioURLs = audioStream.map { Self.validHTTPURLs(from: $0.allURLs) } ?? []

        async let videoHeadTask = fetchAndExtractDASHTrack(urls: videoURLs, headers: Self.vodHeaders)
        async let audioHeadTask = fetchAndExtractOptionalDASHTrack(urls: audioURLs, headers: Self.vodHeaders)

        guard let videoExtracted = await videoHeadTask else {
            PlayerLog.log("[CastResolver] Failed to extract DASH video init/sidx for qn=\(videoStream.id)")
            return nil
        }
        let audioExtracted = await audioHeadTask

        let patchedVideoInit = Self.patchHEVCSampleEntryToHVC1IfNeeded(videoExtracted.initData)
        let normalizedVideoCodec = Self.normalizeHLSCodecString(videoStream.codecs)
        let totalBandwidth = videoStream.bandwidth + (audioExtracted != nil ? (audioStream?.bandwidth ?? 0) : 0)

        guard let masterURL = await proxy.registerVODHLSSession(
            videoUpstreamURLs: videoURLs,
            audioUpstreamURLs: audioExtracted != nil ? audioURLs : [],
            headers: Self.vodHeaders,
            videoInitData: patchedVideoInit,
            audioInitData: audioExtracted?.initData,
            videoSegments: videoExtracted.sidxEntries,
            audioSegments: audioExtracted?.sidxEntries,
            bandwidth: totalBandwidth,
            videoCodec: normalizedVideoCodec,
            audioCodec: audioStream?.codecs
        ) else {
            return nil
        }

        let qualities = buildVODQualityOptions(from: result, extraQualityIDs: dash.video.map(\.id))
        return ResolvedCastStream(
            sourceURL: primaryVideoURL,
            playbackURL: masterURL,
            title: title,
            mimeType: "application/vnd.apple.mpegurl",
            isLive: false,
            quality: videoStream.id,
            availableQualities: qualities,
            headers: Self.vodHeaders
        )
    }

    private func fetchAndExtractOptionalDASHTrack(
        urls: [URL],
        headers: [String: String]
    ) async -> (initData: Data, sidxEntries: [PathAFMP4.SidxEntry])? {
        guard !urls.isEmpty else { return nil }
        return await fetchAndExtractDASHTrack(urls: urls, headers: headers)
    }

    private func fetchAndExtractDASHTrack(
        urls: [URL],
        headers: [String: String]
    ) async -> (initData: Data, sidxEntries: [PathAFMP4.SidxEntry])? {
        let initialBytes = 32_768
        let maxExpandBytes = 262_144

        guard let firstHead = await fetchRangePrefix(
            urls: urls,
            headers: headers,
            byteCount: initialBytes
        ) else { return nil }

        switch Self.extractDASHInitAndSidx(from: firstHead) {
        case .success(let initData, let sidxEntries):
            return (initData, sidxEntries)
        case .needMoreData(let requiredBytes):
            let expandedTarget = min(max(requiredBytes, initialBytes * 2), maxExpandBytes)
            guard expandedTarget > firstHead.count else { return nil }
            guard let expandedHead = await fetchRangePrefix(
                urls: urls,
                headers: headers,
                byteCount: expandedTarget
            ) else { return nil }
            if case .success(let initData, let sidxEntries) = Self.extractDASHInitAndSidx(from: expandedHead) {
                return (initData, sidxEntries)
            }
            return nil
        case .failed:
            return nil
        }
    }

    private func fetchRangePrefix(
        urls: [URL],
        headers: [String: String],
        byteCount: Int
    ) async -> Data? {
        guard byteCount > 0 else { return nil }
        let rangeValue = "bytes=0-\(byteCount - 1)"
        for url in urls {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue(rangeValue, forHTTPHeaderField: "Range")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

            do {
                let (data, response) = try await probeSession.data(for: req)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      !data.isEmpty
                else { continue }
                return data
            } catch {
                continue
            }
        }
        return nil
    }

    private func resolveVODSingleFileMP4(
        aid: Int,
        cid: Int,
        epId: Int?,
        title: String,
        requestedQuality: Int,
        useLANProxy: Bool
    ) async throws -> ResolvedCastStream {
        var result = try await fetchPlayURL(
            aid: aid,
            cid: cid,
            epId: epId,
            quality: requestedQuality,
            fnval: 1
        )

        var durlString = firstValidDurlURL(in: result)
        if durlString == nil, requestedQuality != 80 {
            if let fallback80 = try? await fetchPlayURL(
                aid: aid,
                cid: cid,
                epId: epId,
                quality: 80,
                fnval: 1
            ), let candidate = firstValidDurlURL(in: fallback80) {
                result = fallback80
                durlString = candidate
            }
        }
        if durlString == nil, requestedQuality != 64 {
            if let fallback64 = try? await fetchPlayURL(
                aid: aid,
                cid: cid,
                epId: epId,
                quality: 64,
                fnval: 1
            ), let candidate = firstValidDurlURL(in: fallback64) {
                result = fallback64
                durlString = candidate
            }
        }

        guard let validURLString = durlString,
              let sourceURL = URL(string: validURLString)
        else {
            throw CastStreamError.noPlayableStream
        }

        let mime = Self.mimeType(for: sourceURL, isLive: false)
        let qualities = buildVODQualityOptions(from: result, extraQualityIDs: [])
        let playbackURL: URL
        if useLANProxy,
           let proxied = await proxy.registerStream(
               upstreamURL: sourceURL,
               headers: Self.vodHeaders,
               mimeType: mime,
               pathName: "stream.mp4"
           ) {
            playbackURL = proxied
        } else {
            playbackURL = sourceURL
        }

        return ResolvedCastStream(
            sourceURL: sourceURL,
            playbackURL: playbackURL,
            title: title,
            mimeType: mime,
            isLive: false,
            quality: result.quality,
            availableQualities: qualities,
            headers: Self.vodHeaders
        )
    }

    func resolveLive(
        roomID: Int,
        currentURL: URL?,
        title: String,
        preferredQuality: Int?,
        useLANProxy: Bool,
        preferHLSForLive: Bool = false
    ) async throws -> ResolvedCastStream {
        var resolvedURLs: [URL] = []
        var resolvedQuality = preferredQuality ?? LiveAPI.defaultLiveQuality
        var qualityOptions: [CastQualityOption] = []

        let existingIsValidHTTP: Bool = {
            guard let existing = currentURL,
                  let scheme = existing.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return false }
            return true
        }()

        if let playInfo = try? await LiveAPI.getPlayInfo(
            roomID: roomID,
            quality: resolvedQuality
        ) {
            let extracted = extractLiveStream(from: playInfo, preferHLS: preferHLSForLive)
            if !extracted.urls.isEmpty {
                resolvedURLs = extracted.urls
                resolvedQuality = extracted.quality ?? resolvedQuality
                qualityOptions = extracted.qualities
            }
        }

        if resolvedURLs.isEmpty, existingIsValidHTTP, let existing = currentURL {
            resolvedURLs = [existing]
        }

        guard let sourceURL = resolvedURLs.first else {
            throw CastStreamError.noPlayableStream
        }

        let mime = Self.mimeType(for: sourceURL, isLive: true)
        let isHLSPlaylist = sourceURL.pathExtension.lowercased() == "m3u8"
            || mime == "application/vnd.apple.mpegurl"

        let playbackURL: URL
        if useLANProxy {
            if isHLSPlaylist,
               let proxiedHLS = await proxy.registerLiveHLSSession(
                   upstreamURLs: resolvedURLs,
                   headers: Self.liveHeaders
               ) {
                playbackURL = proxiedHLS
            } else if !isHLSPlaylist,
                      let proxiedFLV = await proxy.registerStream(
                          upstreamURL: sourceURL,
                          backupURLs: Array(resolvedURLs.dropFirst()),
                          headers: Self.liveHeaders,
                          mimeType: mime,
                          pathName: "live.flv"
                      ) {
                playbackURL = proxiedFLV
            } else {
                playbackURL = sourceURL
            }
        } else {
            playbackURL = sourceURL
        }

        return ResolvedCastStream(
            sourceURL: sourceURL,
            playbackURL: playbackURL,
            title: title,
            mimeType: mime,
            isLive: true,
            quality: resolvedQuality,
            availableQualities: qualityOptions,
            headers: Self.liveHeaders
        )
    }

    func clearActiveProxyStream() {
        proxy.clearActiveStream()
    }

    func stopProxy() {
        proxy.stop()
    }

    // MARK: - Private Helpers

    private func fetchPlayURL(
        aid: Int,
        cid: Int,
        epId: Int?,
        quality: Int,
        fnval: Int
    ) async throws -> PlayURLResult {
        if let epId {
            return try await PGCAPI.getPlayURL(
                epId: epId,
                cid: cid,
                quality: quality,
                fnval: fnval
            )
        }
        return try await VideoAPI.getPlayURL(
            aid: aid,
            cid: cid,
            quality: quality,
            fnval: fnval
        )
    }

    private func firstValidDurlURL(in result: PlayURLResult) -> String? {
        result.durl?
            .sorted { $0.order < $1.order }
            .map { $0.url.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func buildVODQualityOptions(
        from result: PlayURLResult,
        extraQualityIDs: [Int]
    ) -> [CastQualityOption] {
        var seen = Set<Int>()
        let rawIDs = (result.acceptQuality ?? []) + extraQualityIDs + [result.quality]
        let uniqueDescending = rawIDs
            .filter { $0 > 0 && seen.insert($0).inserted }
            .sorted(by: >)
        return uniqueDescending.map { qn in
            CastQualityOption(id: qn, desc: Self.qualityDescription(for: qn))
        }
    }

    private func extractLiveStream(
        from playInfo: LivePlayInfo,
        preferHLS: Bool
    ) -> (urls: [URL], quality: Int?, qualities: [CastQualityOption]) {
        guard let playurl = playInfo.playurlInfo?.playurl,
              let streams = playurl.stream
        else {
            return ([], nil, [])
        }

        let descByQn = Dictionary(
            uniqueKeysWithValues: (playurl.gQnDesc ?? []).map { ($0.qn, $0.desc) }
        )

        var bestHLS: (urls: [URL], qn: Int?, acceptQn: [Int], isTS: Bool)?
        var bestFLV: (urls: [URL], qn: Int?, acceptQn: [Int])?

        for stream in streams {
            for format in stream.format {
                for codec in format.codec {
                    let urls: [URL] = (codec.urlInfo ?? []).compactMap { info in
                        URL(string: info.host + codec.baseUrl + info.extra)
                    }
                    guard let firstURL = urls.first else { continue }
                    let accept = codec.acceptQn ?? []
                    let isHLS = stream.protocolName == "http_hls"
                        || firstURL.pathExtension.lowercased() == "m3u8"
                    if isHLS {
                        let isTS = format.formatName == "ts"
                        let isBetter = bestHLS == nil
                            || (isTS && codec.codecName == "avc")
                            || (bestHLS?.isTS == false && isTS)
                        if isBetter {
                            bestHLS = (urls, codec.currentQn, accept, isTS)
                        }
                    } else if format.formatName == "flv" {
                        if bestFLV == nil || codec.codecName == "avc" {
                            bestFLV = (urls, codec.currentQn, accept)
                        }
                    }
                }
            }
        }

        let chosen: (urls: [URL], qn: Int?, acceptQn: [Int])? = {
            if preferHLS {
                if let hls = bestHLS { return (hls.urls, hls.qn, hls.acceptQn) }
                return bestFLV
            } else {
                if let flv = bestFLV { return flv }
                if let hls = bestHLS { return (hls.urls, hls.qn, hls.acceptQn) }
                return nil
            }
        }()
        guard let chosen else {
            return ([], nil, [])
        }

        var seen = Set<Int>()
        let qualities = chosen.acceptQn
            .filter { $0 > 0 && seen.insert($0).inserted }
            .sorted(by: >)
            .map { qn in
                CastQualityOption(id: qn, desc: descByQn[qn] ?? "\(qn)")
            }
        return (chosen.urls, chosen.qn, qualities)
    }
}

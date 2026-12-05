import CryptoKit
import Foundation

/// BilibiliSponsorBlock transport. Each operation receives its destination
/// from the manager. A lookup sends only the first four SHA-256 hex digits
/// of the BVID. Video and part filtering happen on the device.
actor SponsorBlockService {
    static let shared = SponsorBlockService()

    private static let userAgent = "SwiftPili/SponsorBlock"
    private let session: URLSession
    private let decoder = JSONDecoder()

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = BiliAPIRetryPolicy.perAttemptInactivityTimeout
        session = URLSession(configuration: config, delegate: SponsorBlockRedirectPolicy(), delegateQueue: nil)
    }

    // MARK: Fetch

    func fetchSegments(source: SponsorBlockSource, categories: [SponsorCategory]) async throws -> [SponsorSegment] {
        let hash = SHA256.hash(data: Data(source.videoID.utf8))
        let prefix = hash.prefix(2).map { String(format: "%02x", $0) }.joined()
        // Older custom servers may default to skip-only. Request the actions
        // this player supports and apply category preferences to the result.
        let request = try makeRequest(
            server: source.server, path: "api/skipSegments/\(prefix)", method: "GET",
            query: ["actionTypes": #"["skip","mute","poi"]"#]
        )
        let (data, http) = try await fetchData(for: request)
        if http.statusCode == 404 { return [] }
        guard (200 ... 299).contains(http.statusCode) else { throw SponsorBlockError.http(http.statusCode) }

        let videos = try decoder.decode([HashedVideo].self, from: data)
        let allowed = Set(categories)
        return videos.first(where: { $0.videoID == source.videoID })?.segments
            .compactMap { $0.raw?.toSegment(source: source) }
            .filter { allowed.contains($0.category) } ?? []
    }

    private func fetchData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 1
        while true {
            do {
                return try await response(for: request)
            } catch {
                try Task.checkCancellation()
                let deviceOffline = (error as? URLError)?.code == .notConnectedToInternet
                let hasAttemptsLeft = attempt < BiliAPIRetryPolicy.maxAttempts(for: .get)
                guard BiliAPIRetryPolicy.shouldRetry(method: .get, attempt: attempt, error: error)
                    || (deviceOffline && hasAttemptsLeft) else { throw error }
                try await Task.sleep(for: .milliseconds(400 * attempt))
                attempt += 1
            }
        }
    }

    // MARK: Writes

    func submit(_ submission: SponsorBlockSubmission, source: SponsorBlockSource, userID: String) async throws {
        var request = try makeRequest(server: source.server, path: "api/skipSegments", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(SubmissionBody(
            videoID: source.videoID,
            cid: String(source.cid),
            userID: userID,
            userAgent: Self.userAgent,
            videoDuration: submission.videoDuration,
            segments: [.init(
                segment: [submission.start, submission.end],
                category: submission.category.apiValue,
                actionType: submission.actionType.rawValue
            )]
        ))
        let (data, http) = try await response(for: request)
        switch http.statusCode {
        case 200 ... 299: return
        case 409: throw SponsorBlockError.duplicate
        case 429: throw SponsorBlockError.rateLimited
        case 403, 400: throw SponsorBlockError.rejected(String(data: data, encoding: .utf8) ?? "")
        default: throw SponsorBlockError.http(http.statusCode)
        }
    }

    /// Upstream uses 0 for downvote, 1 for upvote and 20 to retract.
    func vote(segment: SponsorSegment, userID: String, type: Int) async throws {
        let request = try makeRequest(
            server: segment.source.server, path: "api/voteOnSponsorTime", method: "POST",
            query: ["UUID": segment.serverUUID, "userID": userID, "type": String(type)]
        )
        let (data, http) = try await response(for: request)
        switch http.statusCode {
        case 200 ... 299: return
        case 429: throw SponsorBlockError.rateLimited
        case 400, 403: throw SponsorBlockError.rejected(String(data: data, encoding: .utf8) ?? "")
        default: throw SponsorBlockError.http(http.statusCode)
        }
    }

    /// View count reporting is best effort and never blocks playback.
    func reportViewed(segment: SponsorSegment) async {
        do {
            let request = try makeRequest(
                server: segment.source.server, path: "api/viewedVideoSponsorTime", method: "POST",
                query: ["UUID": segment.serverUUID]
            )
            let (_, http) = try await response(for: request)
            guard (200 ... 299).contains(http.statusCode) else { throw SponsorBlockError.http(http.statusCode) }
        } catch {
            guard !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) else { return }
            PlayerLog.log("[SponsorBlock] view report failed: \((error as NSError).code)")
        }
    }

    private func makeRequest(
        server: URL, path: String, method: String, query: [String: String] = [:]
    ) throws -> URLRequest {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            throw SponsorBlockError.invalidServer
        }
        components.percentEncodedPath += "/\(path)"
        if !query.isEmpty {
            components.percentEncodedQuery = BiliQueryEncoding.encode(query)
        }
        guard let url = components.url else { throw SponsorBlockError.invalidServer }
        var request = URLRequest(url: url)
        request.httpMethod = method
        return request
    }

    private func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SponsorBlockError.badResponse }
        return (data, http)
    }
}

/// Keep reads on the selected origin and never replay a contribution to a redirect target.
private final class SponsorBlockRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard task.originalRequest?.httpMethod == "GET", request.httpMethod == "GET",
              let source = task.originalRequest?.url, let target = request.url,
              source.scheme == target.scheme, source.host == target.host,
              effectivePort(of: source) == effectivePort(of: target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private func effectivePort(of url: URL) -> Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
}

// MARK: - Wire models

private struct SubmissionBody: Encodable {
    struct Segment: Encodable {
        let segment: [Double]
        let category: String
        let actionType: String
    }

    let videoID: String
    let cid: String?
    let userID: String
    let userAgent: String
    let videoDuration: Double
    let segments: [Segment]
}

private struct HashedVideo: Decodable {
    let videoID: String
    let segments: [SegmentEntry]
}

/// A malformed segment must not discard its valid neighbors in a hash bucket.
private struct SegmentEntry: Decodable {
    let raw: RawSegment?

    init(from decoder: Decoder) throws {
        raw = try? RawSegment(from: decoder)
    }
}

private struct RawSegment: Decodable {
    let UUID: String
    let category: String
    let actionType: String?
    let segment: [Double]
    let locked: Bool
    let votes: Int?
    let videoDuration: Double?
    let cid: String?

    private enum CodingKeys: String, CodingKey {
        case UUID, category, actionType, segment, locked, votes, videoDuration, cid
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        UUID = try values.decode(String.self, forKey: .UUID)
        category = try values.decode(String.self, forKey: .category)
        actionType = try values.decodeIfPresent(String.self, forKey: .actionType)
        segment = try values.decode([Double].self, forKey: .segment)
        votes = try values.decodeIfPresent(Int.self, forKey: .votes)
        videoDuration = try values.decodeIfPresent(Double.self, forKey: .videoDuration)
        if let flag = try? values.decode(Bool.self, forKey: .locked) {
            locked = flag
        } else {
            locked = (try values.decodeIfPresent(Int.self, forKey: .locked)) == 1
        }
        if let number = try? values.decode(Int.self, forKey: .cid) {
            cid = String(number)
        } else {
            cid = try values.decodeIfPresent(String.self, forKey: .cid)
        }
    }

    func toSegment(source: SponsorBlockSource) -> SponsorSegment? {
        guard !UUID.isEmpty, let category = SponsorCategory(rawValue: category),
              let action = SponsorActionType(rawValue: actionType ?? "skip"),
              action != .full, action != .chapter,
              segment.count == 2, segment[0] >= 0, segment[1] >= segment[0],
              Int(exactly: segment[1].rounded(.towardZero)) != nil else { return nil }
        if let cid, !cid.isEmpty, cid != String(source.cid) { return nil }
        return SponsorSegment(
            uuid: "\(source.id.uuidString):\(UUID)",
            serverUUID: UUID,
            source: source,
            category: category,
            actionType: action,
            start: segment[0],
            end: segment[1],
            videoDuration: videoDuration ?? 0,
            locked: locked,
            votes: votes ?? 0,
            cid: cid
        )
    }
}

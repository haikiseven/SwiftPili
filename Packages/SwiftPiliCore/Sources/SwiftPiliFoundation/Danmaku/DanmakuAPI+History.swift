import Foundation

public struct DanmakuHistoryDates: Decodable, Sendable {
	public let dates: [String]

	public init(dates: [String]) {
		self.dates = dates
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.singleValueContainer()
		dates = (try? container.decode([String].self)) ?? []
	}
}

public enum DanmakuListLoadError: Error, Equatable {
	case rejected(DanmakuSegmentFailureKind)
	case malformed
}

extension DanmakuAPI {
	/// Days in `month` (`yyyy-MM`) that have archived danmaku. Requires login.
	public static func historyDates(oid: Int, month: String) async throws(BiliError) -> [String] {
		guard AuthManager.shared.isLoggedIn else { throw .authRequired }
		return try await BiliAPIClient.shared.request(
			BiliEndpoint(path: "/x/v2/dm/history/index", params: ["type": "1", "oid": String(oid), "month": month]),
			type: DanmakuHistoryDates.self
		).dates
	}

	/// The whole danmaku pool as it was on `date` (`yyyy-MM-dd`). Requires login.
	public static func historySegment(oid: Int, date: String) async throws(BiliError) -> DanmakuSegmentResponse {
		guard AuthManager.shared.isLoggedIn else { throw .authRequired }
		let (body, response) = try await BiliAPIClient.shared.requestRawResponse(
			BiliEndpoint(path: "/x/v2/dm/web/history/seg.so", params: ["type": "1", "oid": String(oid), "date": date])
		)
		return DanmakuSegmentResponse(
			status: response.statusCode,
			contentType: response.value(forHTTPHeaderField: "Content-Type"),
			body: body
		)
	}

	public static func decodeElements(_ response: DanmakuSegmentResponse) async throws -> [DanmakuElem] {
		if case .failure(let kind) = DanmakuSegmentClassifier.classify(response) {
			throw DanmakuListLoadError.rejected(kind)
		}
		return try await decodeElements(response.body)
	}

	public static func decodeElements(_ data: Data) async throws -> [DanmakuElem] {
		let result = await Task.detached(priority: .utility) { () -> [DanmakuElem]? in
			try? DanmakuWireDecoder.decode(data, segmentIndex: 1)
		}.value
		guard let result else { throw DanmakuListLoadError.malformed }
		return result
	}
}

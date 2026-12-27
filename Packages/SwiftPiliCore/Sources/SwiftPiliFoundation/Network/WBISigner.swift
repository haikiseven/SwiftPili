import Foundation
import CryptoKit

public struct WBISignerInFlightPolicy: Sendable {
	public struct ProducerToken: Hashable, Sendable {
		fileprivate let id: UInt64
	}

	public enum Decision: Equatable, Sendable {
		case waiterCancelled
		case start(ProducerToken)
		case join(ProducerToken)
	}

	public private(set) var nextID: UInt64 = 0
	public private(set) var producer: ProducerToken?

	public mutating func request(waiterIsCancelled: Bool) -> Decision {
		guard !waiterIsCancelled else { return .waiterCancelled }
		if let producer { return .join(producer) }
		nextID &+= 1
		let token = ProducerToken(id: nextID)
		producer = token
		return .start(token)
	}

	public mutating func finish(_ token: ProducerToken) {
		guard producer == token else { return }
		producer = nil
	}
}

public struct WBIMixinKeyCacheEntry: Equatable, Sendable {
	public let mixinKey: String
	public let fetchedAt: Date
}

public struct WBIMixinKeyStorage: @unchecked Sendable {
	public static let mixinKeyDefaultsKey = "wbi_signer.mixin_key.v1"
	public static let fetchedAtDefaultsKey = "wbi_signer.fetched_at.v1"

	private let defaults: UserDefaults

	public init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
	}

	public func load() -> WBIMixinKeyCacheEntry? {
		guard let key = defaults.string(forKey: Self.mixinKeyDefaultsKey),
			  !key.isEmpty,
			  let timestamp = defaults.object(forKey: Self.fetchedAtDefaultsKey) as? TimeInterval,
			  timestamp.isFinite, timestamp > 0 else {
			return nil
		}
		return WBIMixinKeyCacheEntry(
			mixinKey: key,
			fetchedAt: Date(timeIntervalSince1970: timestamp)
		)
	}

	public func save(key: String, fetchedAt: Date) {
		defaults.set(key, forKey: Self.mixinKeyDefaultsKey)
		defaults.set(fetchedAt.timeIntervalSince1970, forKey: Self.fetchedAtDefaultsKey)
	}

	public func clear() {
		defaults.removeObject(forKey: Self.mixinKeyDefaultsKey)
		defaults.removeObject(forKey: Self.fetchedAtDefaultsKey)
	}
}

public actor WBISigner {
	public static let shared = WBISigner()

	public nonisolated static let mixinKeyTTL: TimeInterval = 12 * 3600
	private nonisolated static let beijingTimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt

	private let storage: WBIMixinKeyStorage
	private let now: @Sendable () -> Date
	private let fetchNavData: @Sendable () async throws -> Data

	private var generation: UInt64 = 0
	private var mixinKey: String?
	private var lastFetchDate: Date?
	private var inflightFetch: (
		token: WBISignerInFlightPolicy.ProducerToken,
		task: Task<String, Error>
	)?
	private var inflightPolicy = WBISignerInFlightPolicy()

	public init(
		storage: WBIMixinKeyStorage = WBIMixinKeyStorage(),
		now: @escaping @Sendable () -> Date = Date.init,
		fetchNavData: @escaping @Sendable () async throws -> Data = {
			try await BiliAPIClient.shared.requestRaw(
				BiliEndpoint(path: "/x/web-interface/nav", signType: .none)
			)
		}
	) {
		self.storage = storage
		self.now = now
		self.fetchNavData = fetchNavData
		if let cached = storage.load() {
			if Self.isValidMixinKey(fetchedAt: cached.fetchedAt, now: now()) {
				self.mixinKey = cached.mixinKey
				self.lastFetchDate = cached.fetchedAt
			} else {
				storage.clear()
			}
		}
	}

	public init(
		defaults: UserDefaults,
		now: @escaping @Sendable () -> Date = Date.init,
		fetchNavData: @escaping @Sendable () async throws -> Data = {
			try await BiliAPIClient.shared.requestRaw(
				BiliEndpoint(path: "/x/web-interface/nav", signType: .none)
			)
		}
	) {
		self.init(
			storage: WBIMixinKeyStorage(defaults: defaults),
			now: now,
			fetchNavData: fetchNavData
		)
	}

	public nonisolated static func isValidMixinKey(fetchedAt: Date, now: Date = Date()) -> Bool {
		let elapsed = now.timeIntervalSince(fetchedAt)
		guard elapsed >= 0, elapsed < mixinKeyTTL else { return false }
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = beijingTimeZone
		return calendar.isDate(fetchedAt, inSameDayAs: now)
	}

	private static let mixinKeyEncTab: [Int] = [
		46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
		27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
		37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
		22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
	]

	public func invalidate() {
		generation &+= 1
		mixinKey = nil
		lastFetchDate = nil
		storage.clear()
		if let inflight = inflightFetch {
			inflightPolicy.finish(inflight.token)
			inflightFetch = nil
		}
		PlayerLog.log("[WBI] mixin key invalidated")
	}

	/// Realistic macOS Chrome WebGL/ANGLE fingerprint parameters expected by Bilibili WBI endpoints.
	public nonisolated static let antiRiskParams: [String: String] = [
		"dm_img_list": "[]",
		"dm_img_str": "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ",
		"dm_cover_img_str": "QU5HTEUgKEFwcGxlLCBBTkdMRSBNZXRhbCBSZW5kZXJlcjogQXBwbGUgTTIsIFVuc3BlY2lmaWVkIFZlcnNpb24pQXBwbGU",
		"dm_img_inter": "{\"ds\":[],\"wh\":[3912,4296,60],\"of\":[214,428,214]}",
	]

	public func sign(params: [String: String], includeAntiRiskParams: Bool = false) async throws -> [String: String] {
		let key = try await getMixinKey()
		var mutableParams = params
		if includeAntiRiskParams {
			for (k, v) in Self.antiRiskParams where mutableParams[k] == nil {
				mutableParams[k] = v
			}
		}
		let wts = String(Int(now().timeIntervalSince1970))
		mutableParams["wts"] = wts

		let filteredCharacters = CharacterSet(charactersIn: "!'()*")
		let canonicalParams = mutableParams.mapValues {
			$0.components(separatedBy: filteredCharacters).joined()
		}
		let sortedQuery = BiliQueryEncoding.encode(canonicalParams)

		let toSign = sortedQuery + key
		let digest = Insecure.MD5.hash(data: Data(toSign.utf8))
		let wRid = digest.map { String(format: "%02x", $0) }.joined()

		mutableParams["w_rid"] = wRid
		return mutableParams
	}

	private func getMixinKey() async throws -> String {
		let currentDate = now()
		if let key = mixinKey,
		   let date = lastFetchDate,
		   Self.isValidMixinKey(fetchedAt: date, now: currentDate) {
			return key
		}

		let decision = inflightPolicy.request(waiterIsCancelled: Task.isCancelled)
		let producerToken: WBISignerInFlightPolicy.ProducerToken
		switch decision {
		case .waiterCancelled:
			throw CancellationError()
		case .join(let token):
			guard let inflight = inflightFetch, inflight.token == token else {
				inflightPolicy.finish(token)
				return try await getMixinKey()
			}
			let key = try await inflight.task.value
			try Task.checkCancellation()
			return key
		case .start(let token):
			producerToken = token
		}

		let fetchGeneration = generation
		let fetchNavData = self.fetchNavData
		PlayerLog.log("[WBI] mixin key cold — fetching nav (blocking this signed request)")
		let fetch = Task.detached(priority: nil) { () throws -> String in
			let data = try await fetchNavData()
			return try Self.decodeMixinKey(from: data)
		}
		inflightFetch = (token: producerToken, task: fetch)
		let key: String
		do {
			key = try await fetch.value
		} catch {
			inflightPolicy.finish(producerToken)
			if inflightFetch?.token == producerToken {
				inflightFetch = nil
			}
			throw error
		}
		if generation == fetchGeneration {
			let fetchedAt = now()
			mixinKey = key
			lastFetchDate = fetchedAt
			storage.save(key: key, fetchedAt: fetchedAt)
		}
		inflightPolicy.finish(producerToken)
		if inflightFetch?.token == producerToken {
			inflightFetch = nil
		}
		try Task.checkCancellation()
		return key
	}

	private nonisolated static func decodeMixinKey(from data: Data) throws -> String {
		let wrapper = try JSONDecoder().decode(BiliResponse<NavResponse>.self, from: data)
		guard let nav = wrapper.data else {
			throw BiliError.apiError(code: wrapper.code, message: wrapper.message)
		}

		let imgKey = extractKey(from: nav.wbiImg.imgUrl)
		let subKey = extractKey(from: nav.wbiImg.subUrl)
		let raw = imgKey + subKey
		let requiredLength = (mixinKeyEncTab.prefix(32).max() ?? 0) + 1
		guard raw.count >= requiredLength else {
			throw DecodingError.dataCorrupted(
				.init(codingPath: [], debugDescription: "Invalid WBI key material")
			)
		}
		return String(
			mixinKeyEncTab.prefix(32).map { raw[raw.index(raw.startIndex, offsetBy: $0)] }
		)
	}

	private nonisolated static func extractKey(from url: String) -> String {
		let filename = URL(string: url)?.deletingPathExtension().lastPathComponent ?? ""
		return filename
	}
}

public struct NavResponse: Decodable {
	public let wbiImg: WbiImg

	public struct WbiImg: Decodable {
		public let imgUrl: String
		public let subUrl: String

		enum CodingKeys: String, CodingKey {
			case imgUrl = "img_url"
			case subUrl = "sub_url"
		}
	}

	enum CodingKeys: String, CodingKey {
		case wbiImg = "wbi_img"
	}
}

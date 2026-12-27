import CryptoKit
import Foundation

public enum BuvidManager {
	private static let buvidKey = "buvid3"
	private static let buvid4Key = "buvid4"
	private static let appBuvidKey = "bili_app_buvid"
	private static let bNutKey = "bili_b_nut_v2"
	private static let webUUIDKey = "bili_web_uuid"
	private static let ticketKey = "bili_ticket"
	private static let ticketExpiresKey = "bili_ticket_expires"
	private static let activatedBuvidKey = "buvid_activated_for_buvid3"
	private static let activatedAtKey = "buvid_activated_at"
	private static let serverIssuedKey = "buvid_server_issued"
	private static let activationTTL: TimeInterval = 7 * 24 * 60 * 60
	private static let ticketRefreshLeadTime: TimeInterval = 12 * 60 * 60
	private static let ticketDefaultTTL: Int = 3 * 24 * 60 * 60
	private static let ticketHMACKey = "XgwSnGZ1p"
	private static let cookieLifetime: TimeInterval = 365 * 24 * 60 * 60

	public static let deviceCookieNames: Set<String> = [
		"buvid3",
		"buvid4",
		"b_nut",
		"_uuid",
		"b_lsid",
		"bili_ticket",
		"bili_ticket_expires",
		"CURRENT_FNVAL",
		"enable_web_push",
		"header_theme_version",
		"x-bili-gaia-vtoken",
	]

	private actor SingleFlight {
		private var syncTask: Task<Void, Never>?
		private var ticketTask: Task<Void, Never>?
		private var activateTask: Task<Void, Never>?

		func runSync(force: Bool, work: @Sendable @escaping () async -> Void) async {
			if let existing = syncTask {
				await existing.value
				if !force { return }
			}
			let task = Task { await work() }
			syncTask = task
			await task.value
			syncTask = nil
		}

		func runTicket(force: Bool, work: @Sendable @escaping () async -> Void) async {
			if let existing = ticketTask {
				await existing.value
				if !force { return }
			}
			let task = Task { await work() }
			ticketTask = task
			await task.value
			ticketTask = nil
		}

		func runActivate(force: Bool, work: @Sendable @escaping () async -> Void) async {
			if let existing = activateTask {
				await existing.value
				if !force { return }
			}
			let task = Task { await work() }
			activateTask = task
			await task.value
			activateTask = nil
		}
	}

	private static let coordinator = SingleFlight()

	public static func ensureBuvid() {
		let defaults = UserDefaults.standard
		let buvid3: String
		if let existing = getBuvid(), !existing.isEmpty {
			buvid3 = existing
		} else {
			buvid3 = generateBuvid3()
			defaults.set(buvid3, forKey: buvidKey)
		}
		setCookie(name: "buvid3", value: buvid3)

		let buvid4: String
		if let existing = defaults.string(forKey: buvid4Key), !existing.isEmpty {
			buvid4 = existing
		} else {
			buvid4 = "\(generateBuvid3())\(Int(Date().timeIntervalSince1970))"
			defaults.set(buvid4, forKey: buvid4Key)
		}
		setCookie(name: "buvid4", value: buvid4)

		let bNut = resolvedBNut(defaults: defaults)
		setCookie(name: "b_nut", value: bNut)

		let webUUID: String
		if let existing = defaults.string(forKey: webUUIDKey), !existing.isEmpty {
			webUUID = existing
		} else {
			webUUID = generateWebUUID()
			defaults.set(webUUID, forKey: webUUIDKey)
		}
		setCookie(name: "_uuid", value: webUUID)

		let lsid = generateBLsid()
		setCookie(name: "b_lsid", value: lsid)

		if let ticket = defaults.string(forKey: ticketKey), !ticket.isEmpty {
			setCookie(name: "bili_ticket", value: ticket)
			if let expires = defaults.string(forKey: ticketExpiresKey), !expires.isEmpty {
				setCookie(name: "bili_ticket_expires", value: expires)
			}
		}

		setCookie(name: "CURRENT_FNVAL", value: "4048")
		setCookie(name: "enable_web_push", value: "DISABLE")
		setCookie(name: "header_theme_version", value: "CLOSE")
		_ = getAppBuvid()
	}

	public static func getBuvid() -> String? {
		UserDefaults.standard.string(forKey: buvidKey)
	}

	/// Persistent 37-character Android/App-format buvid (`XY` + 35 uppercase hex) for App API & gRPC.
	public static func getAppBuvid(defaults: UserDefaults = .standard) -> String {
		if let existing = defaults.string(forKey: appBuvidKey),
		   existing.hasPrefix("XY"), existing.count == 37 {
			return existing
		}
		let digest = SHA256.hash(data: Data(UUID().uuidString.utf8))
		let hex = digest.map { String(format: "%02X", $0) }.joined()
		let buvid = "XY" + String(hex.prefix(35))
		defaults.set(buvid, forKey: appBuvidKey)
		return buvid
	}

	public static func deviceCookies(
		for url: URL = URL(string: "https://www.bilibili.com/")!
	) -> [HTTPCookie] {
		(HTTPCookieStorage.shared.cookies(for: url) ?? []).filter {
			deviceCookieNames.contains($0.name)
		}
	}

	public static func bootstrapNetworkIdentity() async {
		await syncServerBuvid(force: false)
		async let ticket: Void = ensureWebTicket(force: false)
		async let activation: Void = activateBuvid(force: false)
		_ = await (ticket, activation)
	}

	public static func recoverFingerprintAfterRiskControl() async {
		await syncServerBuvid(force: true)
		await ensureWebTicket(force: true)
		await activateBuvid(force: true)
	}

	public static func syncServerBuvid(force: Bool = false) async {
		await coordinator.runSync(force: force) {
			let defaults = UserDefaults.standard
			let hasCookies = hasStoredCookie(named: "buvid3") && hasStoredCookie(named: "buvid4")
			guard force || !defaults.bool(forKey: serverIssuedKey) || !hasCookies else { return }

			struct Wrapper: Decodable {
				public let code: Int
				public let data: SpiData?

				public struct SpiData: Decodable {
					public let b3: String?
					public let b4: String?

					enum CodingKeys: String, CodingKey {
						case b3 = "b_3"
						case b4 = "b_4"
					}
				}
			}

			do {
				let data = try await BiliAPIClient.shared.requestRaw(
					BiliEndpoint(path: "/x/frontend/finger/spi", signType: .none)
				)
				let wrapper = try JSONDecoder().decode(Wrapper.self, from: data)
				guard wrapper.code == 0, let b3 = wrapper.data?.b3, !b3.isEmpty else {
					PlayerLog.log("[Buvid] finger/spi gave no buvid (code \(wrapper.code))")
					return
				}
				defaults.set(b3, forKey: buvidKey)
				setCookie(name: "buvid3", value: b3)
				if let b4 = wrapper.data?.b4, !b4.isEmpty {
					defaults.set(b4, forKey: buvid4Key)
					setCookie(name: "buvid4", value: b4)
				}
				let bNut = resolvedBNut(defaults: defaults)
				setCookie(name: "b_nut", value: bNut)
				defaults.set(true, forKey: serverIssuedKey)
				PlayerLog.log("[Buvid] Installed server-issued buvid3 (\(b3.prefix(10))…)")
			} catch {
				PlayerLog.log("[Buvid] finger/spi failed, will retry later: \(error)")
			}
		}
	}

	public static func ticketHexSign(timestamp: Int) -> String {
		let key = SymmetricKey(data: Data(ticketHMACKey.utf8))
		let mac = HMAC<SHA256>.authenticationCode(for: Data("ts\(timestamp)".utf8), using: key)
		return mac.map { String(format: "%02x", $0) }.joined()
	}

	public static func ensureWebTicket(force: Bool = false) async {
		await coordinator.runTicket(force: force) {
			let defaults = UserDefaults.standard
			let now = Date().timeIntervalSince1970
			if !force,
			   let existing = defaults.string(forKey: ticketKey), !existing.isEmpty,
			   let expiresRaw = defaults.string(forKey: ticketExpiresKey),
			   let expires = Double(expiresRaw),
			   expires - now > ticketRefreshLeadTime {
				setCookie(name: "bili_ticket", value: existing)
				setCookie(name: "bili_ticket_expires", value: expiresRaw)
				return
			}

			let ts = Int(now)
			let hexsign = ticketHexSign(timestamp: ts)
			var queryItems = [
				URLQueryItem(name: "key_id", value: "ec02"),
				URLQueryItem(name: "hexsign", value: hexsign),
				URLQueryItem(name: "context[ts]", value: "\(ts)"),
			]
			if let csrf = AuthManager.shared.biliJct, !csrf.isEmpty {
				queryItems.append(URLQueryItem(name: "csrf", value: csrf))
			}

			var components = URLComponents(
				string: "https://api.bilibili.com/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket"
			)
			components?.queryItems = queryItems
			guard let url = components?.url else { return }

			var request = URLRequest(url: url, timeoutInterval: 10)
			request.httpMethod = "POST"
			for (key, value) in BiliAPIClient.defaultWebHeaders {
				request.setValue(value, forHTTPHeaderField: key)
			}
			request.setValue(BiliAPIClient.defaultOrigin, forHTTPHeaderField: "Origin")

			struct TicketEnvelope: Decodable {
				public let code: Int
				public let data: TicketData?
				public struct TicketData: Decodable {
					public let ticket: String?
					public let createdAt: Int?
					public let ttl: Int?
					enum CodingKeys: String, CodingKey {
						case ticket
						case createdAt = "created_at"
						case ttl
					}
				}
			}

			do {
				let (data, response) = try await URLSession.shared.data(for: request)
				guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
					return
				}
				let envelope = try JSONDecoder().decode(TicketEnvelope.self, from: data)
				guard envelope.code == 0, let ticket = envelope.data?.ticket, !ticket.isEmpty else {
					PlayerLog.log("[Buvid] GenWebTicket returned code \(envelope.code)")
					return
				}
				let created = envelope.data?.createdAt ?? ts
				let ttl = envelope.data?.ttl ?? ticketDefaultTTL
				let expires = "\(created + ttl)"
				defaults.set(ticket, forKey: ticketKey)
				defaults.set(expires, forKey: ticketExpiresKey)
				setCookie(name: "bili_ticket", value: ticket)
				setCookie(name: "bili_ticket_expires", value: expires)
				PlayerLog.log("[Buvid] Installed bili_ticket (ttl=\(ttl)s)")
			} catch {
				PlayerLog.log("[Buvid] GenWebTicket failed: \(error)")
			}
		}
	}

	public static func resolvedBNut(defaults: UserDefaults = .standard, now: Date = Date()) -> String {
		if let cookie = HTTPCookieStorage.shared.cookies?.first(where: {
			$0.name == "b_nut" && $0.domain.contains("bilibili.com")
		}), cookie.value.count >= 10, Int(cookie.value) != nil {
			defaults.set(cookie.value, forKey: bNutKey)
			return cookie.value
		}
		if let stored = defaults.string(forKey: bNutKey), stored.count >= 10, Int(stored) != nil {
			return stored
		}
		let epoch = "\(Int(now.timeIntervalSince1970))"
		defaults.set(epoch, forKey: bNutKey)
		return epoch
	}

	public static func generateWebUUID(now: Date = Date()) -> String {
		let ms = Int(now.timeIntervalSince1970 * 1000) % 100_000
		return String(format: "%@%05dinfoc", UUID().uuidString.uppercased(), ms)
	}

	public static func generateBLsid(now: Date = Date()) -> String {
		let prefix = (0..<8).map { _ in String(format: "%X", Int.random(in: 0..<16)) }.joined()
		let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
		return "\(prefix)_\(String(ms, radix: 16, uppercase: true))"
	}

	private static func generateBuvid3() -> String {
		let uuid = UUID().uuidString
		return "\(uuid)infoc"
	}

	private static func hasStoredCookie(named name: String) -> Bool {
		HTTPCookieStorage.shared.cookies?.contains(where: {
			$0.name == name && $0.domain == ".bilibili.com" && !$0.value.isEmpty
		}) ?? false
	}

	public static func setCookie(name: String, value: String) {
		let minValidExpiry = Date().addingTimeInterval(30 * 24 * 60 * 60)
		if let existing = HTTPCookieStorage.shared.cookies?.first(where: {
			$0.name == name && $0.domain == ".bilibili.com" && $0.path == "/"
		}), existing.value == value,
		   (existing.expiresDate ?? .distantFuture) > minValidExpiry {
			return
		}
		let properties: [HTTPCookiePropertyKey: Any] = [
			.name: name,
			.value: value,
			.domain: ".bilibili.com",
			.path: "/",
			.expires: Date().addingTimeInterval(cookieLifetime),
		]
		if let cookie = HTTPCookie(properties: properties) {
			HTTPCookieStorage.shared.setCookie(cookie)
		}
	}

	public static func exClimbWuzhiPayload(pngSuffix: String) -> [String: Any] {
		[
			"3064": 1,
			"39c8": "333.1387.fp.risk",
			"3c43": [
				"adca": "Mac",
				"bfe9": pngSuffix,
			],
		]
	}

	public static func activateBuvid(force: Bool = false) async {
		await coordinator.runActivate(force: force) {
			guard let buvid = getBuvid(), !buvid.isEmpty else { return }
			let defaults = UserDefaults.standard
			if !force,
			   defaults.string(forKey: activatedBuvidKey) == buvid,
			   let lastAt = defaults.object(forKey: activatedAtKey) as? Date,
			   Date().timeIntervalSince(lastAt) < activationTTL {
				return
			}

			let randomBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
			let iendMarker: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68]
			let trailBytes = (0..<4).map { _ in UInt8.random(in: 0...255) }
			let payload = Data(randomBytes + iendMarker + trailBytes)
			let randPngEnd = payload.base64EncodedString()
			let suffix = String(randPngEnd.suffix(50))

			let jsonPayload = exClimbWuzhiPayload(pngSuffix: suffix)

			guard let jsonData = try? JSONSerialization.data(withJSONObject: jsonPayload),
				  let jsonString = String(data: jsonData, encoding: .utf8) else { return }

			struct ActivationEnvelope: Decodable {
				public let code: Int
			}

			do {
				let data = try await BiliAPIClient.shared.requestRaw(
					BiliEndpoint(
						path: "/x/internal/gaia-gateway/ExClimbWuzhi",
						method: .post,
						params: ["payload": jsonString],
						signType: .none
					)
				)
				let envelope = try JSONDecoder().decode(ActivationEnvelope.self, from: data)
				guard envelope.code == 0 else {
					PlayerLog.log("[Buvid] ExClimbWuzhi rejected with code=\(envelope.code)")
					return
				}
				defaults.set(buvid, forKey: activatedBuvidKey)
				defaults.set(Date(), forKey: activatedAtKey)
				PlayerLog.log("[Buvid] Activated buvid: \(buvid)")
			} catch {
				PlayerLog.log("[Buvid] Activation failed (non-critical): \(error)")
			}
		}
	}
}

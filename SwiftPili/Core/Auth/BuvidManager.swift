import CommonCrypto
import CryptoKit
import Foundation
import Security
import WebKit

enum BuvidManager {
	private static let buvidKey = "buvid3"
	private static let buvid4Key = "buvid4"
	private static let buvidFPKey = "bili_buvid_fp"
	private static let canvasFPKey = "bili_canvas_fp"
	private static let webglFPKey = "bili_webgl_fp"
	private static let appBuvidKey = "bili_app_buvid"
	private static let bNutKey = "bili_b_nut_v2"
	private static let webUUIDKey = "bili_web_uuid"
	private static let ticketKey = "bili_ticket"
	private static let ticketExpiresKey = "bili_ticket_expires"
	private static let activatedBuvidKey = "buvid_activated_for_buvid3"
	private static let activatedAtKey = "buvid_activated_at"
	private static let serverIssuedKey = "buvid_server_issued"
	private static let identityMigratedV2Key = "bili_identity_migrated_v2"
	private static let axeVersionKey = "bili_axe_version"
	private static let axePublicKeyKey = "bili_axe_public_key"
	private static let axeDeadlineKey = "bili_axe_deadline"
	private static let congLingBuvidKey = "bili_congling_buvid3"
	private static let congLingAtKey = "bili_congling_at"
	private static let shumengTokenKey = "bili_shumeng_dfp_token"
	private static let shumengAtKey = "bili_shumeng_dfp_at"
	private static let shumengHostKey = "bili_shumeng_dfp_host"
	private static let shumengSDKVersionKey = "bili_shumeng_sdk_version"
	private static let shumengSDKAtKey = "bili_shumeng_sdk_at"
	private static let activationTTL: TimeInterval = 7 * 24 * 60 * 60
	private static let congLingTTL: TimeInterval = 60 * 60
	private static let shumengTTL: TimeInterval = 24 * 60 * 60
	private static let shumengDegradedCooldown: TimeInterval = 30 * 60
	private static let shumengSDKTTL: TimeInterval = 6 * 60 * 60

	/// Write paths matched by Bilibili's live KV `nscode=12` Shumeng DFP rules.
	static let shumengRuleWritePaths: Set<String> = [
		"/x/v2/reply/add",
		"/x/v2/reply/action",
		"/x/web-interface/archive/like",
		"/x/relation/modify",
		"/x/dynamic/feed/create/dyn",
		"/x/v3/fav/folder/add",
		"/x/v3/fav/folder/edit",
	]
	private static let ticketRefreshLeadTime: TimeInterval = 12 * 60 * 60
	private static let ticketDefaultTTL: Int = 3 * 24 * 60 * 60
	private static let ticketHMACKey = "XgwSnGZ1p"
	private static let cookieLifetime: TimeInterval = 365 * 24 * 60 * 60

	struct EnvPublicKey: Sendable, Equatable {
		let version: String
		let publicKey: String
		let deadline: Int
	}

	static let deviceCookieNames: Set<String> = [
		"buvid3",
		"buvid4",
		"buvid_fp",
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

	actor SingleFlight {
		private var syncTask: Task<Void, Never>?
		private var ticketTask: Task<Void, Never>?
		private var activateTask: Task<Void, Never>?
		private var axeTask: Task<EnvPublicKey?, Never>?
		private var congLingTask: Task<Void, Never>?
		private var shumengTask: Task<Void, Never>?
		private var shumengTaskID: UUID?
		private var shumengWaiters: [UUID: CheckedContinuation<String?, Never>] = [:]
		private var degradedShumeng: (token: String?, at: Date)?

		func activeDegradedShumeng(cooldown: TimeInterval) -> (inCooldown: Bool, token: String?) {
			guard let entry = degradedShumeng,
				  Date().timeIntervalSince(entry.at) < cooldown else {
				degradedShumeng = nil
				return (false, nil)
			}
			return (true, entry.token)
		}

		func recordDegradedShumeng(_ token: String?) {
			degradedShumeng = (token, Date())
		}

		func clearDegradedShumeng() {
			degradedShumeng = nil
		}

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

		func runAxe(force: Bool, work: @Sendable @escaping () async -> EnvPublicKey?) async -> EnvPublicKey? {
			if let existing = axeTask {
				let res = await existing.value
				if !force, res != nil { return res }
			}
			let task = Task { await work() }
			axeTask = task
			let res = await task.value
			axeTask = nil
			return res
		}

		func runCongLing(force: Bool, work: @Sendable @escaping () async -> Void) async {
			if let existing = congLingTask {
				await existing.value
				if !force { return }
			}
			let task = Task { await work() }
			congLingTask = task
			await task.value
			congLingTask = nil
		}

		func runShumeng(force: Bool, work: @Sendable @escaping () async -> String?) async -> String? {
			if let existingID = shumengTaskID {
				let res = await waitForShumeng(taskID: existingID)
				if !force || Task.isCancelled { return res }
			}
			guard !Task.isCancelled else { return nil }
			if shumengTaskID == nil {
				let taskID = UUID()
				shumengTaskID = taskID
				shumengTask = Task {
					let value = await work()
					self.finishShumeng(taskID: taskID, value: value)
				}
			}
			guard let activeID = shumengTaskID else { return nil }
			return await waitForShumeng(taskID: activeID)
		}

		private func waitForShumeng(taskID: UUID) async -> String? {
			guard !Task.isCancelled else { return nil }
			let waiterID = UUID()
			return await withTaskCancellationHandler {
				await withCheckedContinuation { continuation in
					if Task.isCancelled || shumengTaskID != taskID {
						continuation.resume(returning: nil)
						return
					}
					shumengWaiters[waiterID] = continuation
				}
			} onCancel: {
				Task { await self.cancelShumengWaiter(id: waiterID) }
			}
		}

		private func cancelShumengWaiter(id: UUID) {
			shumengWaiters.removeValue(forKey: id)?.resume(returning: nil)
		}

		private func finishShumeng(taskID: UUID, value: String?) {
			guard shumengTaskID == taskID else { return }
			shumengTaskID = nil
			shumengTask = nil
			let waiters = shumengWaiters
			shumengWaiters.removeAll()
			for continuation in waiters.values {
				continuation.resume(returning: value)
			}
		}
	}

	private static let coordinator = SingleFlight()

	static func ensureBuvid() {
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

		let buvidFP = getBuvidFP(defaults: defaults)
		setCookie(name: "buvid_fp", value: buvidFP)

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
		_ = canvasFingerprint(defaults: defaults)
		_ = webglFingerprint(defaults: defaults)
	}

	static func getBuvid() -> String? {
		UserDefaults.standard.string(forKey: buvidKey)
	}

	static func getBuvidFP(defaults: UserDefaults = .standard) -> String {
		if let existing = defaults.string(forKey: buvidFPKey), existing.count == 32 {
			return existing
		}
		let bytes = randomBytes(count: 16)
		let fp = bytes.map { String(format: "%02x", $0) }.joined()
		defaults.set(fp, forKey: buvidFPKey)
		return fp
	}

	static func canvasFingerprint(defaults: UserDefaults = .standard) -> String {
		if let existing = defaults.string(forKey: canvasFPKey), existing.count == 20 {
			return existing
		}
		let fp = randomPngTail(length: 20)
		defaults.set(fp, forKey: canvasFPKey)
		return fp
	}

	static func webglFingerprint(defaults: UserDefaults = .standard) -> String {
		if let existing = defaults.string(forKey: webglFPKey), existing.count == 50 {
			return existing
		}
		let fp = randomPngTail(length: 50)
		defaults.set(fp, forKey: webglFPKey)
		return fp
	}

	/// Persistent 37-character Android/App-format buvid (`XY` + 35 uppercase hex) for App API & gRPC.
	static func getAppBuvid(defaults: UserDefaults = .standard) -> String {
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

	static func deviceCookies(
		for url: URL = URL(string: "https://www.bilibili.com/")!
	) -> [HTTPCookie] {
		(HTTPCookieStorage.shared.cookies(for: url) ?? []).filter {
			deviceCookieNames.contains($0.name)
		}
	}

	static func bootstrapNetworkIdentity() async {
		let defaults = UserDefaults.standard
		let needsCleanIdentity = !defaults.bool(forKey: identityMigratedV2Key)
		await syncServerBuvid(force: needsCleanIdentity)
		await ensureWebTicket(force: needsCleanIdentity)
		await activateBuvid(force: needsCleanIdentity)
		await reportSecureCollect(force: needsCleanIdentity)
		if needsCleanIdentity,
		   defaults.string(forKey: activatedBuvidKey) != nil,
		   defaults.string(forKey: congLingBuvidKey) != nil {
			defaults.set(true, forKey: identityMigratedV2Key)
		}
	}

	static func warmShumengTokenIfLoggedIn() async {
		guard AuthManager.shared.sessData != nil else { return }
		guard cachedShumengToken() == nil else { return }
		_ = await ensureShumengToken(force: false)
	}

	static func recoverFingerprintAfterRiskControl() async {
		await syncServerBuvid(force: true)
		await ensureWebTicket(force: true)
		await activateBuvid(force: true)
		await reportSecureCollect(force: true)
		if AuthManager.shared.sessData != nil {
			_ = await ensureShumengToken(force: true)
		}
	}

	static func syncServerBuvid(force: Bool = false) async {
		await coordinator.runSync(force: force) {
			let defaults = UserDefaults.standard
			let hasCookies = hasStoredCookie(named: "buvid3") && hasStoredCookie(named: "buvid4")
			guard force || !defaults.bool(forKey: serverIssuedKey) || !hasCookies else { return }

			struct Wrapper: Decodable {
				let code: Int
				let data: SpiData?

				struct SpiData: Decodable {
					let b3: String?
					let b4: String?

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
				let bNut: String
				if force {
					bNut = "\(Int(Date().timeIntervalSince1970))"
					defaults.set(bNut, forKey: bNutKey)
				} else {
					bNut = resolvedBNut(defaults: defaults)
				}
				setCookie(name: "b_nut", value: bNut)
				defaults.set(true, forKey: serverIssuedKey)
				PlayerLog.log("[Buvid] Installed server-issued buvid3 (\(b3.prefix(10))…)")
			} catch {
				PlayerLog.log("[Buvid] finger/spi failed, will retry later: \(error)")
			}
		}
	}

	static func ticketHexSign(timestamp: Int) -> String {
		let key = SymmetricKey(data: Data(ticketHMACKey.utf8))
		let mac = HMAC<SHA256>.authenticationCode(for: Data("ts\(timestamp)".utf8), using: key)
		return mac.map { String(format: "%02x", $0) }.joined()
	}

	static func ensureWebTicket(force: Bool = false) async {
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
				let code: Int
				let data: TicketData?
				struct TicketData: Decodable {
					let ticket: String?
					let createdAt: Int?
					let ttl: Int?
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

	static func resolvedBNut(defaults: UserDefaults = .standard, now: Date = Date()) -> String {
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

	static func generateWebUUID(now: Date = Date()) -> String {
		let ms = Int(now.timeIntervalSince1970 * 1000) % 100_000
		return String(format: "%@%05dinfoc", UUID().uuidString.uppercased(), ms)
	}

	static func generateBLsid(now: Date = Date()) -> String {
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

	static func setCookie(name: String, value: String) {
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

	static func exClimbWuzhiPayload(pngSuffix: String) -> [String: Any] {
		[
			"3064": 1,
			"39c8": "333.1387.fp.risk",
			"3c43": [
				"adca": "Mac",
				"bfe9": pngSuffix,
			],
		]
	}

	static func activateBuvidEndpoint(payload: String) -> BiliEndpoint {
		BiliEndpoint(
			path: "/x/internal/gaia-gateway/ExClimbWuzhi",
			method: .post,
			params: ["payload": payload],
			signType: .none,
			bodyEncoding: .json
		)
	}

	static func activateBuvid(force: Bool = false) async {
		await coordinator.runActivate(force: force) {
			guard let buvid = getBuvid(), !buvid.isEmpty else { return }
			let defaults = UserDefaults.standard
			if !force,
			   defaults.string(forKey: activatedBuvidKey) == buvid,
			   let lastAt = defaults.object(forKey: activatedAtKey) as? Date,
			   Date().timeIntervalSince(lastAt) < activationTTL {
				return
			}

			let suffix = webglFingerprint(defaults: defaults)

			let jsonPayload = exClimbWuzhiPayload(pngSuffix: suffix)

			guard let jsonData = try? JSONSerialization.data(withJSONObject: jsonPayload),
				  let jsonString = String(data: jsonData, encoding: .utf8) else { return }

			struct ActivationEnvelope: Decodable {
				let code: Int
			}

			do {
				let data = try await BiliAPIClient.shared.requestRaw(
					activateBuvidEndpoint(payload: jsonString)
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

	static func ensureEnvPublicKey(force: Bool = false) async -> EnvPublicKey? {
		await coordinator.runAxe(force: force) {
			let defaults = UserDefaults.standard
			let nowSec = Int(Date().timeIntervalSince1970)
			if !force,
			   let version = defaults.string(forKey: axeVersionKey), !version.isEmpty,
			   let pubKey = defaults.string(forKey: axePublicKeyKey), !pubKey.isEmpty {
				let deadline = defaults.integer(forKey: axeDeadlineKey)
				if deadline > nowSec + 3600 {
					return EnvPublicKey(version: version, publicKey: pubKey, deadline: deadline)
				}
			}

			struct AxeEnvelope: Decodable {
				let code: Int
				let data: AxeData?
				struct AxeData: Decodable {
					let version: String?
					let publicKey: String?
					let deadline: Int?
					enum CodingKeys: String, CodingKey {
						case version
						case publicKey = "public_key"
						case deadline
					}
				}
			}

			do {
				let data = try await BiliAPIClient.shared.requestRaw(
					BiliEndpoint(path: "/x/internal/gaia-gateway/ExGetAxe", signType: .none)
				)
				let env = try JSONDecoder().decode(AxeEnvelope.self, from: data)
				guard env.code == 0,
					  let version = env.data?.version, !version.isEmpty,
					  let pubKey = env.data?.publicKey, !pubKey.isEmpty else {
					PlayerLog.log("[Buvid] ExGetAxe returned code=\(env.code)")
					return nil
				}
				let deadline = env.data?.deadline ?? (nowSec + 86_400)
				defaults.set(version, forKey: axeVersionKey)
				defaults.set(pubKey, forKey: axePublicKeyKey)
				defaults.set(deadline, forKey: axeDeadlineKey)
				return EnvPublicKey(version: version, publicKey: pubKey, deadline: deadline)
			} catch {
				PlayerLog.log("[Buvid] ExGetAxe failed: \(error)")
				return nil
			}
		}
	}

	/// Encrypts a SecureCollect JSON payload using Bilibili's exact hybrid scheme:
	/// AES-128-CBC (PKCS7, iv == key) for `data`, RSA-PKCS1v15 (`ExGetAxe` key) for `key`.
	static func encryptSecureCollectPayload(
		_ payloadJSON: Data,
		publicKeyPEM: String,
		aesKey: Data? = nil
	) -> (data: String, key: String)? {
		let keyData = aesKey ?? randomBytes(count: 16)
		guard keyData.count == 16,
			  let secKey = loadRSAPublicKey(from: publicKeyPEM) else {
			return nil
		}

		let outCapacity = payloadJSON.count + kCCBlockSizeAES128
		var outBytes = Data(count: outCapacity)
		var outLen: size_t = 0
		let status = outBytes.withUnsafeMutableBytes { outBuf in
			payloadJSON.withUnsafeBytes { inBuf in
				keyData.withUnsafeBytes { keyBuf in
					CCCrypt(
						CCOperation(kCCEncrypt),
						CCAlgorithm(kCCAlgorithmAES),
						CCOptions(kCCOptionPKCS7Padding),
						keyBuf.baseAddress, kCCKeySizeAES128,
						keyBuf.baseAddress,
						inBuf.baseAddress, payloadJSON.count,
						outBuf.baseAddress, outCapacity,
						&outLen
					)
				}
			}
		}
		guard status == kCCSuccess else { return nil }
		outBytes.count = outLen

		var rsaErr: Unmanaged<CFError>?
		guard let rsaEncrypted = SecKeyCreateEncryptedData(
			secKey,
			.rsaEncryptionPKCS1,
			keyData as CFData,
			&rsaErr
		) as Data? else {
			return nil
		}

		return (outBytes.base64EncodedString(), rsaEncrypted.base64EncodedString())
	}

	static func makeWebEnvToken(
		canvas: String,
		webgl: String,
		publicKey: EnvPublicKey,
		now: Date = Date(),
		aesKey: Data? = nil
	) -> String? {
		let payload: [String: String] = [
			"8b9b": "",
			"96cc": canvas,
			"e52e": webgl,
			"ts": String(Int(now.timeIntervalSince1970 * 1000)),
		]
		guard let json = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys),
			  let encrypted = encryptSecureCollectPayload(
				json,
				publicKeyPEM: publicKey.publicKey,
				aesKey: aesKey
			  ) else {
			return nil
		}
		return "\(encrypted.data).\(encrypted.key).\(publicKey.version)"
	}

	static func generateWebEnvToken(now: Date = Date()) async -> String? {
		guard let pubKey = await ensureEnvPublicKey(force: false) else { return nil }
		let defaults = UserDefaults.standard
		return makeWebEnvToken(
			canvas: canvasFingerprint(defaults: defaults),
			webgl: webglFingerprint(defaults: defaults),
			publicKey: pubKey,
			now: now
		)
	}

	static func reportSecureCollect(force: Bool = false) async {
		await coordinator.runCongLing(force: force) {
			guard let buvid = getBuvid(), !buvid.isEmpty else { return }
			let defaults = UserDefaults.standard
			if !force,
			   defaults.string(forKey: congLingBuvidKey) == buvid,
			   let lastAt = defaults.object(forKey: congLingAtKey) as? Date,
			   Date().timeIntervalSince(lastAt) < congLingTTL {
				return
			}
			guard let pubKey = await ensureEnvPublicKey(force: force) else { return }

			let now = Date()
			let nowMs = Int(now.timeIntervalSince1970 * 1000)
			let bNutRaw = resolvedBNut(defaults: defaults, now: now)
			let bNutHour: String = {
				guard let sec = TimeInterval(bNutRaw) else { return bNutRaw }
				let cal = Calendar.current
				let comps = cal.dateComponents([.year, .month, .day, .hour], from: Date(timeIntervalSince1970: sec))
				let floored = cal.date(from: comps)?.timeIntervalSince1970 ?? sec
				return String(Int(floored))
			}()
			let lsid = HTTPCookieStorage.shared.cookies?.first(where: {
				$0.name == "b_lsid" && $0.domain.contains("bilibili.com")
			})?.value ?? generateBLsid(now: now)
			let buvid4 = defaults.string(forKey: buvid4Key) ?? ""
			let buvidFP = getBuvidFP(defaults: defaults)
			setCookie(name: "buvid_fp", value: buvidFP)
			let mid = AuthManager.shared.dedeUserID ?? "0"

			// Exact obfuscated field map verified against Bilibili's bili-sc-sdk WASM.
			let envPayload: [String: String] = [
				"0137": bNutHour,
				"0fef": "default",
				"11d0": "8",
				"1b36": "33",
				"2233": "333.788",
				"22bc": "zh-CN",
				"2b31": "spontaneous",
				"2b3b": BiliAPIClient.defaultReferer,
				"3449": BiliAPIClient.defaultAcceptLanguage,
				"3664": "MacIntel",
				"38d9": "application/json, text/plain, */*",
				"422d": buvidFP,
				"4351": "[1728,1080]",
				"4ddd": "Apple~ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)",
				"4fab": #"["zh-CN","zh","en"]"#,
				"6365": "pc",
				"699d": mid,
				"7717": "[1728,1117]",
				"85a8": String(nowMs),
				"8b9b": "",
				"900b": "20030107",
				"9187": "8",
				"96cc": canvasFingerprint(defaults: defaults),
				"99b0": BiliAPIClient.defaultUserAgent,
				"a3dc": "5.0 (Macintosh; Intel Mac OS X 10_15_7)",
				"bca5": TimeZone.current.identifier,
				"buvid4": buvid4,
				"c4a4": "true",
				"c757": String(-TimeZone.current.secondsFromGMT() / 60),
				"cc62": "1117x1728x30x30x2",
				"cd52": "false",
				"d16f": "MacIntel",
				"d1e1": "30",
				"e52e": webglFingerprint(defaults: defaults),
				"ea99": "gzip, deflate, br, zstd",
				"ebfb": buvid,
				"f981": "1440x900x1440x900",
				"lsid": lsid,
				"sdk_version": "0.1.15",
			]

			guard let envJSON = try? JSONSerialization.data(withJSONObject: envPayload, options: .sortedKeys),
				  let encrypted = encryptSecureCollectPayload(envJSON, publicKeyPEM: pubKey.publicKey) else {
				return
			}

			let bodyObject: [String: Any] = [
				"header": [
					"encode_type": 2,
					"payload_type": 4,
					"encoded_aes_key": encrypted.key,
					"ts": nowMs,
					"encoded_version": pubKey.version,
				],
				"encrypt_payload": encrypted.data,
			]
			guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObject) else { return }

			struct CongLingEnvelope: Decodable {
				let code: Int
			}

			do {
				let data = try await BiliAPIClient.shared.requestRaw(
					BiliEndpoint(
						path: "/x/internal/gaia-gateway/ExClimbCongLing",
						method: .post,
						signType: .none,
						bodyEncoding: .json,
						rawBody: bodyData
					)
				)
				let env = try JSONDecoder().decode(CongLingEnvelope.self, from: data)
				guard env.code == 0 else {
					PlayerLog.log("[Buvid] ExClimbCongLing rejected with code=\(env.code)")
					return
				}
				defaults.set(buvid, forKey: congLingBuvidKey)
				defaults.set(now, forKey: congLingAtKey)
				PlayerLog.log("[Buvid] Reported SecureCollect environment for \(buvid.prefix(10))…")
			} catch {
				PlayerLog.log("[Buvid] ExClimbCongLing failed: \(error)")
			}
		}
	}

	/// Protobuf + Base64 wire format for `x-bili-metadata-gaia-bin` matching Bilibili's `bili-comments.js`.
	/// Field 1 (string): dfp_p ("web-shumeng"), Field 2 (string): dfp (Shumeng D2... token).
	static func encodeGaiaMetadataBin(provider: String = "web-shumeng", dfp: String) -> String {
		var out = Data()
		func appendStringField(_ fieldNumber: UInt8, _ value: String) {
			guard !value.isEmpty else { return }
			let utf8 = Data(value.utf8)
			out.append((fieldNumber << 3) | 2)
			var len = utf8.count
			while len >= 0x80 {
				out.append(UInt8((len & 0x7F) | 0x80))
				len >>= 7
			}
			out.append(UInt8(len))
			out.append(utf8)
		}
		appendStringField(1, provider)
		appendStringField(2, dfp)
		return out.base64EncodedString()
	}

	/// Generates realistic interaction points matching `bili-user-fingerprint.min.js` affine encoding:
	/// x_enc = 3*x + 2*y + z, y_enc = 4*x - 5*y + z, z = floor(114 * rand * idx) (so idx 0 => z == 0),
	/// type 0 = MouseMove, type 1 = Click.
	static func makeCommentInteractionLog() -> String {
		var points: [[String: Int]] = []
		let count = Int.random(in: 3...5)
		var ts = Int.random(in: 420...1100)
		var x = Int.random(in: 360...620)
		var y = Int.random(in: 480...680)
		for idx in 0..<count {
			x += Int.random(in: -35...45)
			y += Int.random(in: -25...35)
			let z = idx == 0 ? 0 : Int.random(in: 0..<(114 * idx))
			let xEnc = 3 * x + 2 * y + z
			let yEnc = 4 * x - 5 * y + z
			let k = Int.random(in: 60...126)
			points.append([
				"x": xEnc,
				"y": yEnc,
				"z": z,
				"timestamp": ts,
				"k": k,
				"type": idx == count - 1 ? 1 : 0,
			])
			ts += Int.random(in: 180...640)
		}
		guard let data = try? JSONSerialization.data(withJSONObject: points, options: .sortedKeys),
			  let json = String(data: data, encoding: .utf8) else {
			return "[]"
		}
		return json
	}

	static func cacheShumengToken(
		_ token: String,
		host: String? = nil,
		at date: Date = Date(),
		defaults: UserDefaults = .standard
	) {
		defaults.set(token, forKey: shumengTokenKey)
		defaults.set(date, forKey: shumengAtKey)
		if let host {
			defaults.set(host, forKey: shumengHostKey)
		}
	}

	static func cachedShumengToken(
		defaults: UserDefaults = .standard,
		now: Date = Date()
	) -> String? {
		guard let token = defaults.string(forKey: shumengTokenKey),
			  !token.isEmpty,
			  !token.hasPrefix("D2h_"),
			  let at = defaults.object(forKey: shumengAtKey) as? Date,
			  now.timeIntervalSince(at) < shumengTTL else {
			return nil
		}
		return token
	}

	static func autoGaiaMetadataHeader(
		for path: String,
		method: BiliEndpoint.HTTPMethod,
		defaults: UserDefaults = .standard,
		now: Date = Date()
	) -> String? {
		guard method == .post,
			  shumengRuleWritePaths.contains(path),
			  let token = cachedShumengToken(defaults: defaults, now: now) else {
			return nil
		}
		return encodeGaiaMetadataBin(dfp: token)
	}

	static func gaiaMetadataHeaderValue(maxWaitSeconds: Double? = nil) async -> String? {
		if let cached = cachedShumengToken() {
			return encodeGaiaMetadataBin(dfp: cached)
		}
		let token: String?
		if let maxWaitSeconds, maxWaitSeconds > 0 {
			token = await withTaskGroup(of: String?.self) { group in
				group.addTask { await ensureShumengToken(force: false) }
				group.addTask {
					try? await Task.sleep(for: .seconds(maxWaitSeconds))
					return nil
				}
				let first = await group.next() ?? nil
				group.cancelAll()
				return first
			}
		} else {
			token = await ensureShumengToken(force: false)
		}
		guard let token, !token.isEmpty else { return nil }
		return encodeGaiaMetadataBin(dfp: token)
	}

	static func ensureShumengToken(force: Bool = false) async -> String? {
		await coordinator.runShumeng(force: force) {
			guard !Task.isCancelled else { return nil }
			let defaults = UserDefaults.standard
			if !force, let cached = cachedShumengToken(defaults: defaults) {
				return cached
			}
			if !force {
				let backoff = await coordinator.activeDegradedShumeng(cooldown: shumengDegradedCooldown)
				if backoff.inCooldown {
					return backoff.token
				}
			}
			let sdkVersion = await fetchShumengSDKVersion(defaults: defaults)
			guard !Task.isCancelled else { return nil }

			var hosts = ["hdaa.shuzilm.cn", "global-h5uni.checktrustworthiness.com"]
			if let preferred = defaults.string(forKey: shumengHostKey),
			   let idx = hosts.firstIndex(of: preferred), idx != 0 {
				hosts.swapAt(0, idx)
			}

			var degradedFallback: String?
			for endpointHost in hosts {
				guard !Task.isCancelled else { return nil }
				// Fast-skip hosts whose DNS or TLS is blocked instead of waiting 6s inside WebView.
				guard await isShumengHostReachable(endpointHost) else {
					PlayerLog.log("[Buvid] Skipping unreachable Shumeng host \(endpointHost)")
					continue
				}
				let candidate = await ShumengWebCollector.collect(
					sdkVersion: sdkVersion,
					endpointHost: endpointHost,
					timeoutSeconds: 8.0
				)
				guard let candidate, !candidate.isEmpty else { continue }
				if !candidate.hasPrefix("D2h_") {
					cacheShumengToken(candidate, host: endpointHost, defaults: defaults)
					await coordinator.clearDegradedShumeng()
					PlayerLog.log("[Buvid] Obtained standard Shumeng DFP token via \(endpointHost) (len=\(candidate.count))")
					return candidate
				}
				if degradedFallback == nil { degradedFallback = candidate }
			}
			if !Task.isCancelled {
				await coordinator.recordDegradedShumeng(degradedFallback)
				if let degradedFallback {
					PlayerLog.log("[Buvid] Using degraded Shumeng DFP token (len=\(degradedFallback.count))")
				} else {
					PlayerLog.log("[Buvid] Shumeng du_web_sdk_\(sdkVersion) returned empty token")
				}
			}
			return degradedFallback
		}
	}

	private static func isShumengHostReachable(_ host: String) async -> Bool {
		guard let url = URL(string: "https://\(host)/") else { return false }
		var req = URLRequest(url: url, timeoutInterval: 1.5)
		req.httpMethod = "HEAD"
		let cfg = URLSessionConfiguration.ephemeral
		cfg.timeoutIntervalForRequest = 1.5
		cfg.timeoutIntervalForResource = 1.5
		let session = URLSession(configuration: cfg)
		defer { session.finishTasksAndInvalidate() }
		do {
			let (_, response) = try await session.data(for: req)
			return (response as? HTTPURLResponse) != nil
		} catch {
			return false
		}
	}

	private static func fetchShumengSDKVersion(defaults: UserDefaults) async -> String {
		if let cached = defaults.string(forKey: shumengSDKVersionKey),
		   !cached.isEmpty,
		   let at = defaults.object(forKey: shumengSDKAtKey) as? Date,
		   Date().timeIntervalSince(at) < shumengSDKTTL {
			return cached
		}
		struct KVEnvelope: Decodable {
			let code: Int
			let data: KVData?
			struct KVData: Decodable {
				let data: [String: String]?
			}
		}
		struct RegistryConfig: Decodable {
			let sdkVersion: String?
		}
		do {
			let raw = try await BiliAPIClient.shared.requestRaw(
				BiliEndpoint(
					path: "/x/kv-frontend/namespace/data",
					method: .get,
					params: ["appKey": "333.1339", "nscode": "12"],
					signType: .none
				)
			)
			let env = try JSONDecoder().decode(KVEnvelope.self, from: raw)
			if env.code == 0,
			   let cfgStr = env.data?.data?["registry.config"],
			   let cfg = try? JSONDecoder().decode(RegistryConfig.self, from: Data(cfgStr.utf8)),
			   let ver = cfg.sdkVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
			   ver.range(of: #"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$"#, options: .regularExpression) != nil {
				defaults.set(ver, forKey: shumengSDKVersionKey)
				defaults.set(Date(), forKey: shumengSDKAtKey)
				return ver
			}
		} catch {
			PlayerLog.log("[Buvid] Shumeng KV version fetch failed: \(error)")
		}
		return "3.0.0"
	}

	static func stripX509RSASPKIHeader(from der: Data) -> Data? {
		let rsaOID = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
		guard let range = der.range(of: rsaOID) else { return nil }
		var cursor = range.upperBound
		guard cursor < der.count, der[cursor] == 0x03 else { return nil }
		cursor += 1
		guard cursor < der.count else { return nil }
		let firstLen = der[cursor]
		cursor += 1
		if firstLen & 0x80 != 0 {
			let count = Int(firstLen & 0x7f)
			guard count > 0, cursor + count <= der.count else { return nil }
			cursor += count
		}
		guard cursor < der.count, der[cursor] == 0x00 else { return nil }
		cursor += 1
		guard cursor < der.count else { return nil }
		return der.subdata(in: cursor..<der.count)
	}

	private static func loadRSAPublicKey(from pem: String) -> SecKey? {
		let stripped = pem
			.replacingOccurrences(of: "-----BEGIN rsa public key-----", with: "")
			.replacingOccurrences(of: "-----END rsa public key-----", with: "")
			.replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
			.replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
			.replacingOccurrences(of: "\n", with: "")
			.replacingOccurrences(of: "\r", with: "")
			.trimmingCharacters(in: .whitespaces)
		guard let der = Data(base64Encoded: stripped) else { return nil }
		let attrs: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
		]
		if let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil) {
			return key
		}
		if let pkcs1 = stripX509RSASPKIHeader(from: der) {
			return SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, nil)
		}
		return nil
	}

	private static func randomBytes(count: Int) -> Data {
		var data = Data(count: count)
		let status = data.withUnsafeMutableBytes { buf -> OSStatus in
			guard let ptr = buf.baseAddress else { return errSecParam }
			return SecRandomCopyBytes(kSecRandomDefault, count, ptr)
		}
		if status != errSecSuccess {
			return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
		}
		return data
	}

	private static func randomPngTail(length: Int) -> String {
		let lead = randomBytes(count: 32)
		let iend: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68]
		let trail = randomBytes(count: 4)
		var raw = Data()
		raw.append(lead)
		raw.append(contentsOf: iend)
		raw.append(trail)
		return String(raw.base64EncodedString().suffix(length))
	}
}

@MainActor
private final class ShumengWebCollector: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
	private static let handlerName = "shumeng"
	private var webView: WKWebView?
	private var continuation: CheckedContinuation<String?, Never>?
	private var timeoutTask: Task<Void, Never>?
	private var cancelled = false

	static func collect(
		sdkVersion: String,
		endpointHost: String,
		timeoutSeconds: Double
	) async -> String? {
		guard !Task.isCancelled else { return nil }
		let collector = ShumengWebCollector()
		return await withTaskCancellationHandler {
			await withCheckedContinuation { continuation in
				collector.start(
					sdkVersion: sdkVersion,
					endpointHost: endpointHost,
					timeoutSeconds: timeoutSeconds,
					continuation: continuation
				)
			}
		} onCancel: {
			Task { @MainActor in
				collector.cancel()
			}
		}
	}

	private func cancel() {
		cancelled = true
		finish(with: nil)
	}

	private func start(
		sdkVersion: String,
		endpointHost: String,
		timeoutSeconds: Double,
		continuation: CheckedContinuation<String?, Never>
	) {
		if cancelled || Task.isCancelled {
			continuation.resume(returning: nil)
			return
		}
		self.continuation = continuation
		let config = InAppWebView.privateConfiguration()
		config.userContentController.add(self, name: Self.handlerName)
		let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
		view.customUserAgent = BiliAPIClient.defaultUserAgent
		view.navigationDelegate = self
		self.webView = view

		timeoutTask = Task { [weak self] in
			try? await Task.sleep(for: .seconds(timeoutSeconds))
			self?.finish(with: nil)
		}

		let scriptURL = "https://s1.hdslb.com/bfs/static/fingerprint/shm/lib/du_web_sdk_\(sdkVersion).js"
		let html = """
		<!doctype html><html><head><meta charset="utf-8">
		<script src="\(scriptURL)"></script>
		</head><body><script>
		(function() {
			var done = false;
			function send(v) {
				if (done) return;
				done = true;
				try { window.webkit.messageHandlers.\(Self.handlerName).postMessage(v || ""); } catch (e) {}
			}
			function run() {
				if (!window.du_web_sdk || !window.du_web_sdk.setConfig || !window.du_web_sdk.getBrowserID) {
					send("");
					return;
				}
				try {
					window.du_web_sdk.setConfig({ url: "\(endpointHost)", deb: "false" });
					window.du_web_sdk.getBrowserID("spepfwfb3iqfe97smmfnb64j8jq78atcxjn0", "h5_edkvbbbats", "", function(id) {
						send(typeof id === "string" ? id.trim() : "");
					});
				} catch (e) {
					send("");
				}
			}
			if (window.du_web_sdk) { run(); } else { window.addEventListener("load", run); }
		})();
		</script></body></html>
		"""
		view.loadHTMLString(html, baseURL: URL(string: "https://www.bilibili.com/")!)
	}

	func userContentController(
		_ userContentController: WKUserContentController,
		didReceive message: WKScriptMessage
	) {
		let value = (message.body as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		finish(with: value.isEmpty ? nil : value)
	}

	func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
		finish(with: nil)
	}

	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
		finish(with: nil)
	}

	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		finish(with: nil)
	}

	private func finish(with token: String?) {
		guard let cont = continuation else { return }
		continuation = nil
		timeoutTask?.cancel()
		timeoutTask = nil
		if let view = webView {
			view.navigationDelegate = nil
			view.stopLoading()
			view.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
			webView = nil
		}
		cont.resume(returning: token)
	}
}

import CommonCrypto
import CryptoKit
import Foundation
import os
import Security
import Testing
@testable import SwiftPili

@Suite("Client Masquerading & Risk Control")
struct ClientMasqueradingTests {

	private func makeIsolatedDefaults() -> UserDefaults {
		let suite = "ClientMasqueradingTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		return defaults
	}

	@Test func webHeadersMatchModernChromeAndOmitGlobalOriginOnGET() async throws {
		let headers = BiliAPIClient.defaultWebHeaders
		#expect(headers["User-Agent"]?.contains("Chrome/134.0.0.0") == true)
		#expect(headers["Sec-CH-UA"]?.contains("\"134\"") == true)
		#expect(headers["Sec-CH-UA-Platform"] == "\"macOS\"")
		#expect(headers["Sec-Fetch-Mode"] == "cors")
		#expect(headers["Accept-Language"]?.contains("zh-CN") == true)
		#expect(headers["Origin"] == nil)

		let getEndpoint = BiliEndpoint(path: "/x/test/get", method: .get, params: ["a": "1"], signType: .none)
		let getRequest = try await getEndpoint.buildRequest()
		#expect(getRequest.value(forHTTPHeaderField: "Origin") == nil)

		let postEndpoint = BiliEndpoint(
			path: "/x/test/post",
			method: .post,
			params: ["a": "1"],
			headers: ["Referer": "https://t.bilibili.com/123"]
		)
		#expect(postEndpoint.signType == .none)
		let postRequest = try await postEndpoint.buildRequest()
		#expect(postRequest.value(forHTTPHeaderField: "Origin") == "https://t.bilibili.com")
		let body = String(decoding: postRequest.httpBody ?? Data(), as: UTF8.self)
		#expect(!body.contains("w_rid="))
		#expect(!body.contains("wts="))
	}

	@Test func uploadBoundaryAndMediaHeadersAvoidClientLeaks() {
		let boundary = UploadAPI.webKitFormBoundary()
		#expect(boundary.hasPrefix("----WebKitFormBoundary"))
		#expect(!boundary.localizedCaseInsensitiveContains("SwiftPili"))
		#expect(boundary.count == "----WebKitFormBoundary".count + 16)

		#expect(PlayerBackendLoadConfiguration.biliHeaders["User-Agent"] == BiliAPIClient.defaultUserAgent)
		#expect(PlayerBackendLoadConfiguration.liveHeaders["Referer"] == "https://live.bilibili.com/")
		#expect(PlayerBackendLoadConfiguration.liveHeaders["Origin"] == "https://live.bilibili.com")
		#expect(PlayerBackendLoadConfiguration.liveHeaders["User-Agent"] == BiliAPIClient.defaultUserAgent)
	}

	@Test func buvidManagerGeneratesValidFingerprintArtifactsAndTicketHMAC() {
		let defaults = makeIsolatedDefaults()
		let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)

		let bNut = BuvidManager.resolvedBNut(defaults: defaults, now: fixedDate)
		#expect(bNut != "100")
		#expect(bNut.count >= 10)
		#expect(Int(bNut) != nil)

		let webUUID = BuvidManager.generateWebUUID(now: fixedDate)
		#expect(webUUID.hasSuffix("infoc"))
		#expect(webUUID.count == 36 + 5 + 5)

		let lsid = BuvidManager.generateBLsid(now: fixedDate)
		let parts = lsid.split(separator: "_")
		#expect(parts.count == 2)
		#expect(parts[0].count == 8)

		let appBuvid1 = BuvidManager.getAppBuvid(defaults: defaults)
		let appBuvid2 = BuvidManager.getAppBuvid(defaults: defaults)
		#expect(appBuvid1 == appBuvid2)
		#expect(appBuvid1.hasPrefix("XY"))
		#expect(appBuvid1.count == 37)

		// Verify HMAC-SHA256 matches Bilibili's GenWebTicket specification for key "XgwSnGZ1p"
		let ts = 1_700_000_000
		let expectedMac = HMAC<SHA256>.authenticationCode(
			for: Data("ts\(ts)".utf8),
			using: SymmetricKey(data: Data("XgwSnGZ1p".utf8))
		).map { String(format: "%02x", $0) }.joined()
		#expect(BuvidManager.ticketHexSign(timestamp: ts) == expectedMac)

		// Verify ExClimbWuzhi payload matches macOS Chrome UA (not Linux)
		let payload = BuvidManager.exClimbWuzhiPayload(pngSuffix: "test_suffix")
		let inner = payload["3c43"] as? [String: String]
		#expect(inner?["adca"] == "Mac")
		#expect(inner?["bfe9"] == "test_suffix")
	}

	@Test func exClimbWuzhiUsesJSONBodyAndReplyAddIncludesWbiQueryBWetAndReferer() async throws {
		let defaults = makeIsolatedDefaults()
		let fixedNow = Date(timeIntervalSince1970: 1_735_000_000)
		let navJSON = """
		{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}
		"""
		let signer = WBISigner(defaults: defaults, now: { fixedNow }, fetchNavData: { Data(navJSON.utf8) })

		let inner = #"{"3064":1,"39c8":"333.1387.fp.risk"}"#
		let activateReq = try await BuvidManager.activateBuvidEndpoint(payload: inner).buildRequest(wbiSigner: signer)
		#expect(activateReq.httpMethod == "POST")
		#expect(activateReq.url?.path == "/x/internal/gaia-gateway/ExClimbWuzhi")
		#expect(activateReq.value(forHTTPHeaderField: "Content-Type") == "application/json")
		#expect(activateReq.value(forHTTPHeaderField: "Origin") == "https://www.bilibili.com")
		let decoded = try JSONDecoder().decode([String: String].self, from: try #require(activateReq.httpBody))
		#expect(decoded == ["payload": inner])

		#expect(CommentAPI.aidToBvid(2) == "BV1xx411c7mD")
		#expect(CommentAPI.aidToBvid(170001) == "BV17x411w7KC")

		let gaiaHeader = BuvidManager.encodeGaiaMetadataBin(dfp: "D2abcdef0123456789abcdef0123456789abcdef012345")
		let gaiaBytes = try #require(Data(base64Encoded: gaiaHeader))
		// Protobuf wire: 0x0a len "web-shumeng", 0x12 len "D2..."
		#expect(gaiaBytes.prefix(2) == Data([0x0a, 11]))
		#expect(String(decoding: gaiaBytes[2..<13], as: UTF8.self) == "web-shumeng")
		#expect(gaiaBytes[13] == 0x12)
		#expect(Int(gaiaBytes[14]) == 46)

		let interactionLog = BuvidManager.makeCommentInteractionLog()
		let logPoints = try JSONDecoder().decode([[String: Int]].self, from: Data(interactionLog.utf8))
		#expect(logPoints.count >= 3 && logPoints.count <= 5)
		#expect(logPoints.first?["z"] == 0)
		#expect(logPoints.dropLast().allSatisfy { $0["type"] == 0 })
		#expect(logPoints.last?["type"] == 1)

		let videoEndpoint = try CommentAPI.postCommentEndpoint(
			oid: 170001,
			message: "hello",
			type: 1,
			csrf: "tok",
			webEnvToken: "aes+1/2=.rsa+3/4=.v1",
			gaiaMetadataBin: gaiaHeader,
			interactionLog: interactionLog
		)
		let videoReq = try await videoEndpoint.buildRequest(wbiSigner: signer)
		#expect(videoReq.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
		#expect(videoReq.value(forHTTPHeaderField: "Referer") == "https://www.bilibili.com/video/BV17x411w7KC/")
		#expect(videoReq.value(forHTTPHeaderField: "Origin") == "https://www.bilibili.com")
		#expect(videoReq.value(forHTTPHeaderField: "x-bili-metadata-gaia-bin") == gaiaHeader)
		let queryItems = URLComponents(url: try #require(videoReq.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
		let queryMap = Dictionary(uniqueKeysWithValues: queryItems.compactMap { item in
			item.value.map { (item.name, $0) }
		})
		#expect(queryMap["x-bili-locale-json"] == CommentAPI.webLocaleJSON)
		#expect(queryMap["dm_img_list"] == interactionLog)
		#expect(queryMap["dm_img_str"]?.isEmpty == false)
		#expect(queryMap["dm_cover_img_str"]?.isEmpty == false)
		#expect(queryMap["dm_img_inter"]?.isEmpty == false)
		#expect(queryMap["wts"] == "1735000000")
		#expect(queryMap["b_wet"] == "aes+1/2=.rsa+3/4=.v1")
		// Verify w_rid was signed BEFORE b_wet was appended (matching Bilibili unios middleware order).
		let expectedSigned = try await signer.sign(
			params: [
				"x-bili-locale-json": CommentAPI.webLocaleJSON,
				"dm_img_list": interactionLog,
			],
			includeAntiRiskParams: true
		)
		#expect(queryMap["w_rid"] == expectedSigned["w_rid"])

		let videoBody = String(decoding: videoReq.httpBody ?? Data(), as: UTF8.self)
		#expect(videoBody.contains("plat=1"))
		#expect(videoBody.contains("gaia_source=main_web"))
		#expect(videoBody.contains("statistics="))
		#expect(videoBody.contains("csrf=tok"))
		#expect(!videoBody.contains("w_rid="))
		#expect(!videoBody.contains("b_wet="))

		let dynEndpoint = try CommentAPI.postCommentEndpoint(
			oid: 9988, message: "hi", type: 17, csrf: "tok"
		)
		let dynReq = try await dynEndpoint.buildRequest(wbiSigner: signer)
		#expect(dynReq.value(forHTTPHeaderField: "Referer") == "https://t.bilibili.com/9988")
		#expect(dynReq.value(forHTTPHeaderField: "Origin") == "https://t.bilibili.com")

		let articleEndpoint = try CommentAPI.postCommentEndpoint(
			oid: 4242, message: "read", type: 12, csrf: "tok"
		)
		let articleReq = try await articleEndpoint.buildRequest(wbiSigner: signer)
		#expect(articleReq.value(forHTTPHeaderField: "Referer") == "https://www.bilibili.com/read/cv4242")
		#expect(articleReq.value(forHTTPHeaderField: "Origin") == "https://www.bilibili.com")
	}

	@Test func shumengAutoGaiaHeaderMatchesKVWriteRulesAndRejectsDegradedOrExpiredTokens() {
		let defaults = makeIsolatedDefaults()
		let baseNow = Date(timeIntervalSince1970: 1_735_000_000)
		let validToken = "D2vkph7gVX6zQCVmrXUmA2F9Q8M/i4YR5bklqD4osMESMX9a"
		BuvidManager.cacheShumengToken(validToken, host: "global-h5uni.checktrustworthiness.com", at: baseNow, defaults: defaults)

		let expected = BuvidManager.encodeGaiaMetadataBin(dfp: validToken)
		for path in BuvidManager.shumengRuleWritePaths {
			#expect(BuvidManager.autoGaiaMetadataHeader(for: path, method: .post, defaults: defaults, now: baseNow) == expected)
			#expect(BuvidManager.autoGaiaMetadataHeader(for: path, method: .get, defaults: defaults, now: baseNow) == nil)
		}
		#expect(BuvidManager.autoGaiaMetadataHeader(for: "/x/v2/reply/main", method: .post, defaults: defaults, now: baseNow) == nil)

		let expiredNow = baseNow.addingTimeInterval(24 * 60 * 60 + 1)
		#expect(BuvidManager.autoGaiaMetadataHeader(for: "/x/v2/reply/add", method: .post, defaults: defaults, now: expiredNow) == nil)

		let degradedDefaults = makeIsolatedDefaults()
		BuvidManager.cacheShumengToken("D2h_degraded_local_fallback", at: baseNow, defaults: degradedDefaults)
		#expect(BuvidManager.cachedShumengToken(defaults: degradedDefaults, now: baseNow) == nil)
		#expect(BuvidManager.autoGaiaMetadataHeader(for: "/x/v2/reply/add", method: .post, defaults: degradedDefaults, now: baseNow) == nil)
	}

	@Test func secureCollectWebEnvTokenRoundTripsHybridAESAndRSAPKCS1() throws {
		var err: Unmanaged<CFError>?
		let keyAttrs: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeySizeInBits as String: 2048,
		]
		let privateKey = try #require(SecKeyCreateRandomKey(keyAttrs as CFDictionary, &err))
		let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
		let publicDER = try #require(SecKeyCopyExternalRepresentation(publicKey, &err) as Data?)
		let biliPEM = "-----BEGIN rsa public key-----\n\(publicDER.base64EncodedString())\n-----END rsa public key-----"

		let fixedDate = Date(timeIntervalSince1970: 1_735_000_000)
		let canvas = "0123456789abcdefghij"
		let webgl = String(repeating: "W", count: 50)
		let token = try #require(BuvidManager.makeWebEnvToken(
			canvas: canvas,
			webgl: webgl,
			publicKey: .init(version: "v1", publicKey: biliPEM, deadline: 2_500_000_000),
			now: fixedDate
		))

		let parts = token.split(separator: ".").map(String.init)
		#expect(parts.count == 3)
		#expect(parts[2] == "v1")

		let encryptedKey = try #require(Data(base64Encoded: parts[1]))
		let aesKey = try #require(
			SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, encryptedKey as CFData, &err) as Data?
		)
		#expect(aesKey.count == 16)

		let ciphertext = try #require(Data(base64Encoded: parts[0]))
		var plaintext = Data(count: ciphertext.count + kCCBlockSizeAES128)
		var outLen: size_t = 0
		let status = plaintext.withUnsafeMutableBytes { outBuf in
			ciphertext.withUnsafeBytes { inBuf in
				aesKey.withUnsafeBytes { keyBuf in
					CCCrypt(
						CCOperation(kCCDecrypt),
						CCAlgorithm(kCCAlgorithmAES),
						CCOptions(kCCOptionPKCS7Padding),
						keyBuf.baseAddress, kCCKeySizeAES128,
						keyBuf.baseAddress,
						inBuf.baseAddress, ciphertext.count,
						outBuf.baseAddress, ciphertext.count + kCCBlockSizeAES128,
						&outLen
					)
				}
			}
		}
		#expect(status == kCCSuccess)
		plaintext.count = outLen
		let payload = try JSONDecoder().decode([String: String].self, from: plaintext)
		#expect(payload == [
			"8b9b": "",
			"96cc": canvas,
			"e52e": webgl,
			"ts": "1735000000000",
		])

		// Also verify Bilibili's real 4096-bit X.509 SPKI PEM from ExGetAxe loads cleanly on iOS!
		let realSPKIPEM = """
		-----BEGIN rsa public key-----
		MIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEA1SomDTbicibEZdRNTFIf
		G0MZI9Vm+VLvXvoS6YGtHkMexd+O8ImALMxiMkydZ0h5XPPfiUXGiyfWawVW1Q6Q
		L8E9HV8tXgI82zMc/2ZnAyAp5dACWfcsqF1lH4hh63W424c9EJ/Ryqk4ZFss+vDr
		n33+FN1LOyJtg8nPqCt9DN9PFaRvJTEXT0Bt2ZQTiSznHPIpalgHUNsg1OPV3ou9
		5ahf5CpRl89QeIptrbObEqsmRqC0rDwsMUhY1NnvPKGYnCqOWl006q6OBP77qHa9
		HRLZS0EuCEuLUnKRQq2vbbpqKrgIQln+HjMy4oIjV7Bdv9e6SJSxwausegaCQ+pt
		Izy6O41iIQSISCRf+2iywvKGxvi3Jhhc39GxvhBPl9W3QF4knJmWHHbqAb94mDNE
		T0GzjbU6c3j7FJcC2JjK7PeC44+VSyiY7N+9Dc0ulw7OIoigPl+R6zyWEPCdKems
		9Cd8vn/njM+o7BRaBzyqJSYSOjQQiQHJYzcMRhhue/2W1wSx2S9Ry/zNvpP/Qapw
		4Z6IlDt+wL9omIwcFMndUruAaRKQEDgDRKZHspUIRkXhCiaV4MwUH1rF6EFq8BRc
		IsoS5O0o8ew5mzW81q2I1Mkvx2wDRyX9+zlVBMkKAvv3xMzU5l7sUM1eP3tw3mhg
		6D6utwZfuFFb7Zj1oGJq4VMCAwEAAQ==
		-----END rsa public key-----
		"""
		let liveToken = try #require(BuvidManager.makeWebEnvToken(
			canvas: canvas,
			webgl: webgl,
			publicKey: .init(version: "v1", publicKey: realSPKIPEM, deadline: 2_500_000_000),
			now: fixedDate
		))
		let liveParts = liveToken.split(separator: ".").map(String.init)
		#expect(liveParts.count == 3)
		#expect(liveParts[1].count == 684)
		#expect(liveParts[2] == "v1")
	}

	@Test func wbiSignerAttachesAntiRiskParamsWhenRequestedAndAppSignerEncodesSpecialChars() async throws {
		let defaults = makeIsolatedDefaults()
		let fixedNow = Date(timeIntervalSince1970: 1_735_000_000)
		let navJSON = """
		{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}
		"""
		let signer = WBISigner(defaults: defaults, now: { fixedNow }, fetchNavData: { Data(navJSON.utf8) })

		let pure = try await signer.sign(params: ["mid": "123"], includeAntiRiskParams: false)
		#expect(pure["dm_img_list"] == nil)
		#expect(pure["w_rid"] != nil)

		let protected = try await signer.sign(params: ["mid": "123"], includeAntiRiskParams: true)
		#expect(protected["dm_img_list"] == "[]")
		#expect(protected["dm_img_str"]?.isEmpty == false)
		#expect(protected["dm_cover_img_str"]?.isEmpty == false)
		#expect(protected["dm_img_inter"]?.isEmpty == false)
		#expect(protected["w_rid"] != nil)

		let appSigned = try await AppSigner.shared.sign(params: ["q": "a b&c=1"])
		var verify = appSigned
		let rawSign = verify.removeValue(forKey: "sign")
		let sign = try #require(rawSign)
		let expectedDigest = Insecure.MD5.hash(
			data: Data((BiliQueryEncoding.encode(verify) + "b5475a8825547a4fc26c7d518eaaa02e").utf8)
		).map { String(format: "%02x", $0) }.joined()
		#expect(sign == expectedDigest)
	}

	@Test func grpcHeadersIncludeAndroidBuvidTraceIDAndConsistentVersion() {
		let defaults = makeIsolatedDefaults()
		let buvid = BuvidManager.getAppBuvid(defaults: defaults)
		let headers = BiliGRPCTransport.headers(locale: BiliGRPCLocale(language: "zh", region: "CN"), buvid: buvid)
		#expect(headers["buvid"] == buvid)
		#expect(headers["User-Agent"]?.contains("BiliDroid/\(BiliGRPCTransport.appVersion)") == true)
		#expect(headers["x-bili-trace-id"]?.split(separator: ":").count == 4)
		#expect(headers["x-bili-device-bin"]?.isEmpty == false)
		#expect(headers["x-bili-fawkes-req-bin"]?.isEmpty == false)
	}

	@Test func riskControlCircuitBreakerBacksOffExponentiallyAndCoalescesRecovery() async {
		final class ClockBox: @unchecked Sendable {
			var now = Date(timeIntervalSince1970: 1_735_000_000)
		}
		let clock = ClockBox()
		let breaker = BiliRiskControlCircuitBreaker(now: { clock.now })

		#expect(await breaker.cooldownRemaining() == 0)
		#expect(BiliRiskControlCircuitBreaker.isInternalRecoveryPath("/x/frontend/finger/spi"))
		#expect(BiliRiskControlCircuitBreaker.isInternalRecoveryPath("/x/gaia-vgate/v1/register"))
		#expect(!BiliRiskControlCircuitBreaker.isInternalRecoveryPath("/x/space/wbi/acc/info"))

		let hit1 = await breaker.recordRiskControlHit()
		#expect(hit1.cooldown == 2.0)
		#expect(hit1.shouldRecoverFingerprint)
		#expect(await breaker.cooldownRemaining() == 2.0)

		// Second immediate hit doubles cooldown but does NOT trigger duplicate fingerprint recovery
		let hit2 = await breaker.recordRiskControlHit()
		#expect(hit2.cooldown == 4.0)
		#expect(!hit2.shouldRecoverFingerprint)
		await breaker.finishRecovery()

		// Retry-After is respected and clamped
		let hit3 = await breaker.recordRiskControlHit(retryAfter: 12.0)
		#expect(hit3.cooldown == 12.0)

		// After cooldown expires and success is recorded, streak resets
		clock.now = clock.now.addingTimeInterval(35)
		await breaker.recordSuccess()
		#expect(await breaker.cooldownRemaining() == 0)
		let freshHit = await breaker.recordRiskControlHit()
		#expect(freshHit.cooldown == 2.0)
		#expect(freshHit.shouldRecoverFingerprint)
	}

	@Test func gaiaVoucherDetectorExtractsVoucherFromDataAndTopLevel() {
		let dataVoucher = Data(#"{"code":0,"data":{"v_voucher":"voucher_abc_123"}}"#.utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: dataVoucher) == "voucher_abc_123")

		let topVoucher = Data(#"{"code":-352,"v_voucher":"voucher_top_999"}"#.utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: topVoucher) == "voucher_top_999")

		let emptyVoucher = Data(#"{"code":0,"data":{"v_voucher":"   "}}"#.utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: emptyVoucher) == nil)

		let normal = Data(#"{"code":0,"data":{"mid":12345}}"#.utf8)
		#expect(BiliGaiaVoucherDetector.extractVoucher(from: normal) == nil)
	}

	@Test func shumengSingleFlightTimeoutDoesNotCancelSharedWorkForOtherWaiters() async {
		let flight = BuvidManager.SingleFlight()
		let starts = OSAllocatedUnfairLock(initialState: 0)
		let cancelledInsideWork = OSAllocatedUnfairLock(initialState: false)

		let work: @Sendable () async -> String? = {
			starts.withLock { $0 += 1 }
			do {
				try await Task.sleep(for: .milliseconds(160))
			} catch {
				cancelledInsideWork.withLock { $0 = true }
				return nil
			}
			return "shared-dfp-token"
		}

		let shortWaiter = Task<String?, Never> {
			await withTaskGroup(of: String?.self) { group in
				group.addTask { await flight.runShumeng(force: false, work: work) }
				group.addTask {
					try? await Task.sleep(for: .milliseconds(40))
					return nil
				}
				let first = await group.next() ?? nil
				group.cancelAll()
				return first
			}
		}

		try? await Task.sleep(for: .milliseconds(15))
		let longWaiter = Task<String?, Never> {
			await flight.runShumeng(force: false, work: work)
		}

		let shortResult = await shortWaiter.value
		let longResult = await longWaiter.value

		#expect(shortResult == nil)
		#expect(longResult == "shared-dfp-token")
		#expect(starts.withLock { $0 } == 1)
		#expect(!cancelledInsideWork.withLock { $0 })
	}
}

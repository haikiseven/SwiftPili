import Foundation
import os
import Testing
@testable import SwiftPiliCompanion

private final class LockedBox<Value: Sendable>: Sendable {
	private let lock: OSAllocatedUnfairLock<Value>

	init(_ initial: Value) {
		self.lock = OSAllocatedUnfairLock(initialState: initial)
	}

	func set(_ value: Value) {
		lock.withLock { $0 = value }
	}

	func get() -> Value {
		lock.withLock { $0 }
	}
}

@Suite("SwiftPiliCompanion")
struct SwiftPiliCompanionTests {

	@Test("QR URL round-trip for config push")
	func qrURLRoundTripConfigPush() throws {
		let token = try CompanionToken.generate()
		let descriptor = CompanionPairingDescriptor(
			host: "192.168.1.42",
			port: 54321,
			token: token,
			action: .configPush
		)
		let url = try descriptor.qrURL()
		#expect(url.scheme == "swiftpili-companion")
		#expect(url.host == "pair")

		let parsed = try CompanionPairingDescriptor.parse(url: url)
		#expect(parsed == descriptor)

		let clientParsed = try IOSCompanionClient().parsePairingURL(url)
		#expect(clientParsed == descriptor)
	}

	@Test("QR URL round-trip for Gaia verification")
	func qrURLRoundTripGaiaVerify() throws {
		let descriptor = CompanionPairingDescriptor(
			host: "10.0.0.15",
			port: 49812,
			token: try CompanionToken.generate(),
			action: .gaiaVerify,
			gaiaChallenge: CompanionGaiaChallenge(
				gt: "gt_abc_123",
				challenge: "challenge_xyz",
				vtoken: "vtoken_999"
			)
		)
		let url = try descriptor.qrURL()
		let parsed = try CompanionPairingDescriptor.parse(urlString: url.absoluteString)
		#expect(parsed == descriptor)
	}

	@Test("QR URL round-trip for remote input web URL")
	func qrURLRoundTripRemoteInput() throws {
		let token = try CompanionToken.generate()
		let descriptor = CompanionPairingDescriptor(
			host: "172.16.20.8",
			port: 51111,
			token: token,
			action: .remoteInput,
			inputContext: CompanionRemoteInputContext(
				kind: .danmaku,
				title: "Episode 1",
				oid: 1001,
				cid: 2002,
				mediaTimeSeconds: 95.5
			)
		)
		let url = try descriptor.qrURL()
		#expect(url.scheme == "http")
		#expect(url.path == "/input")
		#expect(url.query == "t=\(token)")

		let parsed = try CompanionPairingDescriptor.parse(url: url)
		#expect(parsed.host == "172.16.20.8")
		#expect(parsed.port == 51111)
		#expect(parsed.token == token)
		#expect(parsed.action == .remoteInput)

		#expect(throws: CompanionError.invalidPairingURL) {
			_ = try IOSCompanionClient().parsePairingURL(url)
		}
	}

	@Test("Invalid pairing URLs are rejected")
	func invalidPairingURLs() {
		let invalidURLs = [
			"https://example.com/pair?host=1.2.3.4&port=8080&token=abc&action=config",
			"swiftpili-companion://wrong?host=1.2.3.4&port=8080&token=abc&action=config",
			"swiftpili-companion://pair?host=1.2.3.4&port=0&token=abc&action=config",
			"swiftpili-companion://pair?host=1.2.3.4&port=8080&token=&action=config",
			"swiftpili-companion://pair?host=1.2.3.4&port=8080&token=abc&action=gaia",
			"http://192.168.1.2:8080/other?t=abc",
			"http://192.168.1.2:8080/input"
		]
		for urlString in invalidURLs {
			#expect(throws: CompanionError.invalidPairingURL) {
				_ = try CompanionPairingDescriptor.parse(urlString: urlString)
			}
		}
	}

	@Test("Token generation and constant-time equality")
	func tokenGenerationAndConstantTimeComparison() throws {
		let t1 = try CompanionToken.generate()
		let t2 = try CompanionToken.generate()
		#expect(t1 != t2)
		#expect(t1.count == 22)
		#expect(!t1.contains("+"))
		#expect(!t1.contains("/"))
		#expect(!t1.contains("="))

		#expect(CompanionHTTPCodec.constantTimeEquals(t1, String(t1)))
		#expect(!CompanionHTTPCodec.constantTimeEquals(t1, t2))
		#expect(!CompanionHTTPCodec.constantTimeEquals(t1, t1 + "a"))
		#expect(!CompanionHTTPCodec.constantTimeEquals("", ""))
		#expect(!CompanionHTTPCodec.constantTimeEquals(t1, ""))
	}

	@Test("HTTP/1.1 request parsing supports query, bearer auth, incremental buffers, and size limits")
	func httpRequestParsingAndLimits() throws {
		let body = Data("{\"ok\":true}".utf8)
		let rawPost = "POST /api/v1/config?foo=bar%20baz HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer my_secret_token\r\nContent-Length: \(body.count)\r\nContent-Type: application/json\r\n\r\n"
		var fullData = Data(rawPost.utf8)
		fullData.append(body)

		// Incremental check
		let splitIndex = rawPost.utf8.count - 2
		let partial = fullData.prefix(splitIndex)
		#expect(CompanionHTTPCodec.parseResult(from: partial) == .incomplete)

		let parsed = try CompanionHTTPCodec.parse(fullData)
		#expect(parsed.method == "POST")
		#expect(parsed.path == "/api/v1/config")
		#expect(parsed.queryItems["foo"] == "bar baz")
		#expect(parsed.bearerToken == "my_secret_token")
		#expect(parsed.extractedToken() == "my_secret_token")
		#expect(parsed.body == body)

		// Header > 16 KB
		let oversizedHeader = "GET /health HTTP/1.1\r\nX-Big: \(String(repeating: "a", count: CompanionHTTPCodec.maxHeaderBytes + 64))\r\n\r\n"
		#expect(CompanionHTTPCodec.parseResult(from: Data(oversizedHeader.utf8)) == .failure(.headerTooLarge))

		// Body > 2 MB
		let oversizedLength = "POST /api/v1/config HTTP/1.1\r\nContent-Length: \(CompanionHTTPCodec.maxBodyBytes + 1)\r\n\r\n"
		#expect(CompanionHTTPCodec.parseResult(from: Data(oversizedLength.utf8)) == .failure(.bodyTooLarge))

		// Conflicting Content-Length
		let conflicting = "POST /api/v1/config HTTP/1.1\r\nContent-Length: 4\r\nContent-Length: 8\r\n\r\n1234"
		#expect(CompanionHTTPCodec.parseResult(from: Data(conflicting.utf8)) == .failure(.invalidContentLength))

		// Unsupported Transfer-Encoding
		let chunked = "POST /api/v1/config HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
		#expect(CompanionHTTPCodec.parseResult(from: Data(chunked.utf8)) == .failure(.unsupportedTransferEncoding))
	}

	@Test("HTTP/1.1 response serialization includes security and close headers")
	func httpResponseSerialization() throws {
		let response = CompanionHTTPResponse.html("<h1>OK</h1>", statusCode: 200)
		let serialized = CompanionHTTPCodec.serialize(response)
		let text = try #require(String(data: serialized, encoding: .utf8))
		#expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
		#expect(text.contains("Content-Type: text/html; charset=utf-8\r\n"))
		#expect(text.contains("Content-Length: 11\r\n"))
		#expect(text.contains("Connection: close\r\n"))
		#expect(text.contains("Cache-Control: no-store\r\n"))
		#expect(text.contains("X-Content-Type-Options: nosniff\r\n"))
		#expect(text.hasSuffix("\r\n\r\n<h1>OK</h1>"))
	}

	@Test("Config storage budget enforces 500 KB UserDefaults limit")
	func configStorageBudgetEnforcement() throws {
		let smallPayload = CompanionConfigPushPayload(
			preferences: [
				"danmaku_opacity": .double(0.85),
				"preferred_codec": .string("hevc"),
				"auto_skip": .bool(true),
				"recent_ids": .array([.int(100), .int(200)])
			],
			localFilterJSON: Data(repeating: 0x41, count: 600 * 1024)
		)
		let measured = try CompanionStorageBudget.validate(smallPayload)
		#expect(measured > 0)
		#expect(measured < CompanionStorageBudget.maxUserDefaultsBytes)

		let oversizedValue = String(repeating: "x", count: CompanionStorageBudget.maxUserDefaultsBytes + 1024)
		let largePayload = CompanionConfigPushPayload(
			preferences: ["oversized_key": .string(oversizedValue)]
		)
		#expect {
			_ = try CompanionStorageBudget.validate(largePayload)
		} throws: { error in
			if case CompanionError.payloadExceedsStorageBudget(let actual, let limit) = error {
				return actual > limit && limit == CompanionStorageBudget.maxUserDefaultsBytes
			}
			return false
		}
	}

	@Test("LAN IPv4 selector filters loopback/link-local and prioritizes en0/en1")
	func lanAddressSelection() {
		let interfaces = [
			CompanionNetworkInterface(name: "lo0", address: "127.0.0.1", isLoopback: true),
			CompanionNetworkInterface(name: "en2", address: "169.254.12.34"),
			CompanionNetworkInterface(name: "utun3", address: "100.64.0.1"),
			CompanionNetworkInterface(name: "en1", address: "192.168.1.99"),
			CompanionNetworkInterface(name: "en0", address: "192.168.1.45")
		]
		#expect(CompanionLANAddress.selectBestAddress(from: interfaces) == "192.168.1.45")

		let withoutEn0 = interfaces.filter { $0.name != "en0" }
		#expect(CompanionLANAddress.selectBestAddress(from: withoutEn0) == "192.168.1.99")

		let onlyInvalid = [
			CompanionNetworkInterface(name: "lo0", address: "127.0.0.1", isLoopback: true),
			CompanionNetworkInterface(name: "en0", address: "169.254.1.2"),
			CompanionNetworkInterface(name: "en1", address: "192.168.1.2", isUp: false)
		]
		#expect(CompanionLANAddress.selectBestAddress(from: onlyInvalid) == nil)
	}

	@Test("Web input page renders comment and danmaku modes safely without external CDNs")
	func webInputHTMLGeneration() {
		let commentHTML = CompanionWebInputPage.render(
			token: "tok_\"</script><script>alert(1)</script>",
			context: CompanionRemoteInputContext(
				kind: .commentReply,
				title: "Reply to <Alice> & Bob",
				targetID: "rp_42",
				mediaTimeSeconds: 125
			)
		)
		#expect(commentHTML.contains("Reply to &lt;Alice&gt; &amp; Bob"))
		#expect(commentHTML.contains("At 02:05"))
		#expect(commentHTML.contains("/api/v1/input"))
		#expect(!commentHTML.contains("<script>alert(1)</script>"))
		#expect(!commentHTML.contains("https://"))
		#expect(!commentHTML.contains("http://"))

		let danmakuHTML = CompanionWebInputPage.render(
			token: "danmaku_tok",
			context: CompanionRemoteInputContext(
				kind: .danmaku,
				title: "Video Title"
			)
		)
		#expect(danmakuHTML.contains("id=\"color-swatches\""))
		#expect(danmakuHTML.contains("id=\"mode-buttons\""))
		#expect(!danmakuHTML.contains("danmaku-options\" class=\"options hidden\""))
	}

	@Test("End-to-end config push and health check over loopback")
	func endToEndConfigPush() async throws {
		let server = TVCompanionServer()
		let received = LockedBox<CompanionConfigPushPayload?>(nil)

		let session = try await server.start(
			host: "127.0.0.1",
			action: .configPush,
			handlers: CompanionServerHandlers(
				onConfigPush: { payload in
					received.set(payload)
				}
			)
		)
		defer {
			Task { await server.stop() }
		}

		let client = IOSCompanionClient()
		let qrURL = try #require(session.qrURL)
		let descriptor = try client.parsePairingURL(qrURL)

		try await client.checkHealth(descriptor: descriptor)

		// Wrong token must fail with 401
		let wrongDescriptor = CompanionPairingDescriptor(
			host: descriptor.host,
			port: descriptor.port,
			token: "wrong_token_value_1234",
			action: .configPush
		)
		await #expect {
			try await client.checkHealth(descriptor: wrongDescriptor)
		} throws: { error in
			if case CompanionError.serverRejected(let statusCode, _, _) = error {
				return statusCode == 401
			}
			return false
		}

		let expectedPayload = CompanionConfigPushPayload(
			version: 1,
			preferences: [
				"playback_speed": .double(1.25),
				"sponsorblock_enabled": .bool(true),
				"cdn_mode": .string("auto")
			],
			localFilterJSON: Data("{\"keywords\":[\"spoiler\"]}".utf8),
			pushedAt: Date(timeIntervalSince1970: 1_766_600_000)
		)
		try await client.pushConfig(expectedPayload, to: descriptor)
		#expect(received.get() == expectedPayload)

		// Direct oversized HTTP POST must be rejected by server with 413
		let oversizedPayload = CompanionConfigPushPayload(
			preferences: ["big": .string(String(repeating: "z", count: CompanionStorageBudget.maxUserDefaultsBytes + 512))]
		)
		let oversizedData = try CompanionJSONCoding.encoder.encode(oversizedPayload)
		let (status, _) = try await rawHTTPRequest(
			host: descriptor.host,
			port: descriptor.port,
			method: "POST",
			path: "/api/v1/config",
			bearerToken: descriptor.token,
			body: oversizedData
		)
		#expect(status == 413)
	}

	@Test("End-to-end Gaia verification handoff delivers result and auto-closes single-use session")
	func endToEndGaiaHandoff() async throws {
		let server = TVCompanionServer()
		let received = LockedBox<CompanionGaiaValidationPayload?>(nil)
		let endReason = LockedBox<CompanionSessionEndReason?>(nil)

		let challenge = CompanionGaiaChallenge(
			gt: "gt_live_01",
			challenge: "chal_live_01",
			vtoken: "vtok_live_01"
		)

		let session = try await server.start(
			host: "127.0.0.1",
			action: .gaiaVerify,
			gaiaChallenge: challenge,
			handlers: CompanionServerHandlers(
				onGaiaValidation: { payload in
					received.set(payload)
				},
				onSessionEnded: { reason in
					endReason.set(reason)
				}
			)
		)

		let client = IOSCompanionClient()
		let qrURL = try #require(session.qrURL)
		let descriptor = try client.parsePairingURL(qrURL)

		// Mismatched challenge must fail with 422 without closing session
		let mismatched = CompanionGaiaValidationPayload(
			validate: "val_1",
			seccode: "sec_1",
			challenge: "wrong_challenge",
			token: "vtok_live_01"
		)
		await #expect {
			try await client.submitGaiaValidation(mismatched, to: descriptor)
		} throws: { error in
			if case CompanionError.serverRejected(let statusCode, _, _) = error {
				return statusCode == 422
			}
			return false
		}
		#expect(await server.isRunning)

		// Valid submission succeeds and auto-closes single-use Gaia session
		let valid = CompanionGaiaValidationPayload(
			validate: "val_ok",
			seccode: "sec_ok|jordan",
			challenge: "chal_live_01",
			token: "vtok_live_01"
		)
		try await client.submitGaiaValidation(valid, to: descriptor)
		#expect(received.get() == valid)

		// Allow auto-close task completion
		for _ in 0..<20 where await server.isRunning {
			try await Task.sleep(for: .milliseconds(20))
		}
		#expect(await server.isRunning == false)
		#expect(endReason.get() == .completed)

		// Subsequent request must fail because listener is closed
		await #expect(throws: CompanionError.self) {
			try await client.submitGaiaValidation(valid, to: descriptor)
		}
	}

	@Test("End-to-end remote input serves HTML page and accepts comment/danmaku POSTs")
	func endToEndRemoteInput() async throws {
		let server = TVCompanionServer()
		let received = LockedBox<CompanionRemoteInputPayload?>(nil)

		let session = try await server.start(
			host: "127.0.0.1",
			action: .remoteInput,
			inputContext: CompanionRemoteInputContext(
				kind: .danmaku,
				title: "Test Video",
				oid: 123,
				cid: 456,
				mediaTimeSeconds: 42
			),
			handlers: CompanionServerHandlers(
				onRemoteInput: { payload in
					received.set(payload)
				}
			)
		)
		defer {
			Task { await server.stop() }
		}

		let qrURL = try #require(session.qrURL)
		let parsed = try CompanionPairingDescriptor.parse(url: qrURL)

		// Wrong query token -> 401
		let (badStatus, _) = try await rawHTTPRequest(
			host: parsed.host,
			port: parsed.port,
			method: "GET",
			path: "/input?t=bad_token"
		)
		#expect(badStatus == 401)

		// Valid query token -> 200 HTML
		let (pageStatus, pageData) = try await rawHTTPRequest(
			host: parsed.host,
			port: parsed.port,
			method: "GET",
			path: "/input?t=\(parsed.token)"
		)
		#expect(pageStatus == 200)
		let html = try #require(String(data: pageData, encoding: .utf8))
		#expect(html.contains("Test Video"))
		#expect(html.contains(parsed.token))

		// Empty whitespace text -> 422
		let client = IOSCompanionClient()
		await #expect {
			try await client.submitRemoteInput(
				CompanionRemoteInputPayload(kind: .danmaku, text: "   \n "),
				to: parsed
			)
		} throws: { error in
			if case CompanionError.serverRejected(let statusCode, _, _) = error {
				return statusCode == 422
			}
			return false
		}

		// Valid danmaku submission -> 200 and trimmed text delivered
		try await client.submitRemoteInput(
			CompanionRemoteInputPayload(
				kind: .danmaku,
				text: "  Hello Apple TV  ",
				danmakuColor: 0xFB7299,
				danmakuMode: 1
			),
			to: parsed
		)
		#expect(received.get() == CompanionRemoteInputPayload(
			kind: .danmaku,
			text: "Hello Apple TV",
			danmakuColor: 0xFB7299,
			danmakuMode: 1
		))
	}

	@Test("Server TTL auto-shutdown stops listener on expiration")
	func ttlAutoShutdown() async throws {
		let server = TVCompanionServer()
		let endReason = LockedBox<CompanionSessionEndReason?>(nil)

		_ = try await server.start(
			host: "127.0.0.1",
			action: .configPush,
			ttl: .milliseconds(120),
			handlers: CompanionServerHandlers(
				onSessionEnded: { reason in
					endReason.set(reason)
				}
			)
		)
		#expect(await server.isRunning)

		for _ in 0..<30 where await server.isRunning {
			try await Task.sleep(for: .milliseconds(25))
		}
		#expect(await server.isRunning == false)
		#expect(endReason.get() == .expired)
	}

	private func rawHTTPRequest(
		host: String,
		port: UInt16,
		method: String,
		path: String,
		bearerToken: String? = nil,
		body: Data? = nil
	) async throws -> (Int, Data) {
		let url = try #require(URL(string: "http://\(host):\(port)\(path)"))
		var request = URLRequest(url: url, timeoutInterval: 5)
		request.httpMethod = method
		if let bearerToken {
			request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
		}
		if let body {
			request.httpBody = body
			request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		}
		let (data, response) = try await IOSCompanionClient.makeDefaultSession().data(for: request)
		let http = try #require(response as? HTTPURLResponse)
		return (http.statusCode, data)
	}

	@Test func startingNewSessionDuringCompletionKeepsNewSession() async throws {
		let server = TVCompanionServer()
		let replacementID = LockedBox<UUID?>(nil)
		let challenge = CompanionGaiaChallenge(gt: "local", challenge: "local", vtoken: "local")
		let session = try await server.start(
			host: "127.0.0.1",
			action: .gaiaVerify,
			gaiaChallenge: challenge,
			handlers: CompanionServerHandlers(onGaiaValidation: { _ in
				let next = try await server.start(host: "127.0.0.1", action: .configPush)
				replacementID.set(next.id)
			})
		)
		let client = IOSCompanionClient()
		_ = try? await client.submitGaiaValidation(
			.init(validate: "local", seccode: "local", challenge: "local", token: "local"),
			to: session.descriptor
		)
		for _ in 0..<60 where replacementID.get() == nil { try await Task.sleep(for: .milliseconds(20)) }
		let expected = try #require(replacementID.get())
		try await Task.sleep(for: .milliseconds(400))
		let current = await server.currentSession?.id
		#expect(current == expected)
		await server.stop()
	}

	@Test func clientRejectsPublicHostEvenWithDirectDescriptor() async throws {
		let client = IOSCompanionClient()
		let descriptor = CompanionPairingDescriptor(
			host: "93.184.216.34",
			port: 8080,
			token: "tok",
			action: .configPush
		)
		let payload = CompanionConfigPushPayload(preferences: ["k": .bool(true)])
		do {
			try await client.pushConfig(payload, to: descriptor)
			Issue.record("Expected untrustedHost error")
		} catch let error as CompanionError {
			#expect(error == .untrustedHost("93.184.216.34"))
		}
	}
}

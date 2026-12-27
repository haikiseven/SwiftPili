import Foundation
import os
import SwiftPiliCompanion
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Apple TV Companion Pairing")
struct TVCompanionPairingTests {
	private func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suite: String) {
		let suite = "test.companion.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		return (defaults, suite)
	}

	private func makeIsolatedFilterStore(
		defaults: UserDefaults
	) throws -> (store: LocalContentFilterStore, directory: URL) {
		let dir = FileManager.default.temporaryDirectory
			.appendingPathComponent("tv-companion-tests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		let store = LocalContentFilterStore(
			storageURL: dir.appendingPathComponent("rules.json"),
			userDefaults: defaults,
			observesCloudBlocklist: false
		)
		return (store, dir)
	}

	@Test("Backup export converts allowed preferences and filter rules into CompanionConfigPushPayload")
	func backupExportConversion() throws {
		let (defaults, suite) = try makeIsolatedDefaults()
		defer { defaults.removePersistentDomain(forName: suite) }

		let (filterStore, filterDir) = try makeIsolatedFilterStore(defaults: defaults)
		defer { try? FileManager.default.removeItem(at: filterDir) }

		defaults.set(true, forKey: DanmakuFeatureGate.defaultsKey)
		defaults.set(112, forKey: "wifi_quality")
		defaults.set(0.75, forKey: DanmakuRenderPreferences.opacityKey)
		defaults.set("hevc", forKey: "preferred_codec")
		defaults.set(["spoiler", "ad"], forKey: DanmakuRenderPreferences.blockKeywordsKey)
		let rawEQ = Data([0x01, 0x02, 0x03, 0x04])
		defaults.set(rawEQ, forKey: "player_equalizer_configuration_v1")

		// Forbidden keys must never leak into companion payload
		defaults.set("secret-session", forKey: "accounts.v1")
		defaults.set("secret-buvid", forKey: "buvid3")
		defaults.set("private-sb-id", forKey: "sponsorblock_user_id")

		_ = filterStore.addTitleKeyword("clickbait")
		_ = filterStore.blockUP(mid: 9527, name: "Tester")

		let fixedDate = Date(timeIntervalSince1970: 1_766_600_000)
		let payload = try TVCompanionConfigExport.makePayload(
			defaults: defaults,
			contentFilterStore: filterStore,
			now: fixedDate
		)

		#expect(payload.version == CompanionConfigPushPayload.currentVersion)
		#expect(payload.pushedAt == fixedDate)
		#expect(payload.preferences[DanmakuFeatureGate.defaultsKey] == .bool(true))
		#expect(payload.preferences["wifi_quality"] == .int(112))
		#expect(payload.preferences[DanmakuRenderPreferences.opacityKey] == .double(0.75))
		#expect(payload.preferences["preferred_codec"] == .string("hevc"))
		#expect(
			payload.preferences[DanmakuRenderPreferences.blockKeywordsKey]
				== .array([.string("spoiler"), .string("ad")])
		)
		#expect(payload.preferences["player_equalizer_configuration_v1"] == .string(rawEQ.base64EncodedString()))

		#expect(payload.preferences["accounts.v1"] == nil)
		#expect(payload.preferences["buvid3"] == nil)
		#expect(payload.preferences["sponsorblock_user_id"] == nil)

		let filterJSON = try #require(payload.localFilterJSON)
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		let decodedFilter = try decoder.decode(LocalContentFilterBackup.self, from: filterJSON)
		#expect(decodedFilter.titleKeywords.map(\.pattern) == ["clickbait"])
		#expect(decodedFilter.blockedUPs.map(\.mid) == [9527])
		#expect(try CompanionStorageBudget.validate(payload) <= CompanionStorageBudget.maxUserDefaultsBytes)
	}

	@Test("Empty default filter store omits localFilterJSON and non-finite doubles are dropped")
	func emptyFilterStoreAndNonFiniteDoubles() throws {
		let (defaults, suite) = try makeIsolatedDefaults()
		defer { defaults.removePersistentDomain(forName: suite) }

		let (filterStore, filterDir) = try makeIsolatedFilterStore(defaults: defaults)
		defer { try? FileManager.default.removeItem(at: filterDir) }

		defaults.set("av1", forKey: "preferred_codec")
		let payload = try TVCompanionConfigExport.makePayload(
			defaults: defaults,
			contentFilterStore: filterStore
		)
		#expect(payload.preferences["preferred_codec"] == .string("av1"))
		#expect(payload.localFilterJSON == nil)

		#expect(TVCompanionConfigExport.convertPreferenceValue(.double(.nan)) == nil)
		#expect(TVCompanionConfigExport.convertPreferenceValue(.double(.infinity)) == nil)
		#expect(TVCompanionConfigExport.convertPreferenceValue(.double(1.5)) == .double(1.5))
	}

	@Test("Config export enforces the 500 KB UserDefaults storage budget")
	func storageBudgetEnforcement() throws {
		let (defaults, suite) = try makeIsolatedDefaults()
		defer { defaults.removePersistentDomain(forName: suite) }

		let (filterStore, filterDir) = try makeIsolatedFilterStore(defaults: defaults)
		defer { try? FileManager.default.removeItem(at: filterDir) }

		let oversized = String(repeating: "x", count: CompanionStorageBudget.maxUserDefaultsBytes + 2048)
		defaults.set(oversized, forKey: "preferred_codec")

		#expect {
			_ = try TVCompanionConfigExport.makePayload(defaults: defaults, contentFilterStore: filterStore)
		} throws: { error in
			if case CompanionError.payloadExceedsStorageBudget(let actual, let limit) = error {
				return actual > limit && limit == CompanionStorageBudget.maxUserDefaultsBytes
			}
			return false
		}
	}

	@Test("Pairing URL router handles config push, Gaia handoff, and rejects unsupported inputs")
	func pairingDescriptorRouting() throws {
		let configURL = "  swiftpili-companion://pair?host=192.168.1.50&port=51234&token=tok_cfg&action=config \n"
		let configRoute = try TVCompanionPairingRoute.route(for: configURL)
		#expect(
			configRoute
				== .configPush(
					CompanionPairingDescriptor(
						host: "192.168.1.50",
						port: 51234,
						token: "tok_cfg",
						action: .configPush
					)
				)
		)

		let gaiaURL = "swiftpili-companion://pair?host=10.0.0.12&port=48888&token=tok_gaia&action=gaia&gt=gt_123&challenge=chal_456&vtoken=vtok_789"
		let gaiaRoute = try TVCompanionPairingRoute.route(for: gaiaURL)
		let expectedChallenge = CompanionGaiaChallenge(gt: "gt_123", challenge: "chal_456", vtoken: "vtok_789")
		#expect(
			gaiaRoute
				== .gaiaVerify(
					CompanionPairingDescriptor(
						host: "10.0.0.12",
						port: 48888,
						token: "tok_gaia",
						action: .gaiaVerify,
						gaiaChallenge: expectedChallenge
					),
					expectedChallenge
				)
		)

		let validation = CaptchaValidation(token: "vtok_789", challenge: "chal_456", validate: "val_abc")
		let gaiaPayload = TVCompanionPairingRoute.makeGaiaPayload(
			from: validation,
			expectedChallenge: expectedChallenge
		)
		#expect(
			gaiaPayload
				== CompanionGaiaValidationPayload(
					validate: "val_abc",
					seccode: "val_abc|jordan",
					challenge: "chal_456",
					token: "vtok_789"
				)
		)

		#expect(throws: CompanionError.invalidPairingURL) {
			_ = try TVCompanionPairingRoute.route(for: "http://192.168.1.50:51234/input?t=abc")
		}
		#expect(throws: CompanionError.actionMismatch(expected: .configPush, actual: .remoteInput)) {
			_ = try TVCompanionPairingRoute.route(
				for: "swiftpili-companion://pair?host=192.168.1.50&port=51234&token=abc&action=input"
			)
		}
		#expect(throws: CompanionError.invalidPairingURL) {
			_ = try TVCompanionPairingRoute.route(for: "   ")
		}
	}

	@Test("Settings Network & Storage exposes Apple TV Companion at the end and search finds it")
	func settingsEntryAndSearchIntegration() throws {
		let page = SettingsCategoryController(screen: .category(.networkStorage))
		let sections = page.networkSections()
		#expect(sections.count == 4)
		let lastSection = try #require(sections.last)
		#expect(lastSection.title == String(localized: "Apple TV"))
		#expect(lastSection.rows.count == 1)
		let row = try #require(lastSection.rows.first)
		#expect(row.title == String(localized: "Apple TV Companion"))
		if case .link(let detail) = row.control {
			#expect(detail == .tvCompanion)
		} else {
			Issue.record("Expected .link(.tvCompanion) control")
		}

		let enResults = SettingsSearchCatalog.search("Apple TV")
		#expect(enResults.contains { $0.id == "network.appleTVCompanion" && $0.category == .networkStorage })

		let zhResults = SettingsSearchCatalog.search("伴侣")
		#expect(zhResults.contains { $0.id == "network.appleTVCompanion" && $0.category == .networkStorage })

		let sheet = TVCompanionPairingSheet()
		sheet.loadViewIfNeeded()
		#expect(sheet.title == String(localized: "Apple TV Companion"))
		sheet.tearDown()
	}

	@Test("Pairing rejects non-local hosts and requires explicit user confirmation before sending")
	func hostScopeAndConfirmationGate() async throws {
		#expect(throws: CompanionError.untrustedHost("evil.example.com")) {
			_ = try TVCompanionPairingRoute.route(
				for: "swiftpili-companion://pair?host=evil.example.com&port=51234&token=tok&action=config"
			)
		}
		#expect(throws: CompanionError.untrustedHost("8.8.8.8")) {
			_ = try TVCompanionPairingRoute.route(
				for: "swiftpili-companion://pair?host=8.8.8.8&port=51234&token=tok&action=config"
			)
		}
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("apple-tv.local"))
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("192.168.1.50"))
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("10.0.0.12"))
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("172.16.4.2"))
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("169.254.1.9"))
		#expect(CompanionPairingDescriptor.isAllowedLocalNetworkHost("fe80::1%en0"))
		#expect(!CompanionPairingDescriptor.isAllowedLocalNetworkHost("172.32.0.1"))
		#expect(!CompanionPairingDescriptor.isAllowedLocalNetworkHost("2001:4860:4860::8888"))

		let (defaults, suite) = try makeIsolatedDefaults()
		defer { defaults.removePersistentDomain(forName: suite) }
		let (filterStore, filterDir) = try makeIsolatedFilterStore(defaults: defaults)
		defer { try? FileManager.default.removeItem(at: filterDir) }
		defaults.set("hevc", forKey: "preferred_codec")
		_ = filterStore.addTitleKeyword("spam")

		let received = OSAllocatedUnfairLock(initialState: 0)
		let server = TVCompanionServer()
		defer { Task { await server.stop() } }
		let session = try await server.start(
			host: "127.0.0.1",
			action: .configPush,
			handlers: CompanionServerHandlers(onConfigPush: { _ in
				received.withLock { $0 += 1 }
			})
		)
		let qr = try session.descriptor.qrURL().absoluteString

		var seenConfirmations: [TVCompanionConfirmation] = []
		var shouldApprove = false
		let sheet = TVCompanionPairingSheet(
			defaults: defaults,
			contentFilterStore: filterStore,
			confirmDispatch: { confirmation in
				seenConfirmations.append(confirmation)
				return shouldApprove
			}
		)
		sheet.loadViewIfNeeded()
		defer { sheet.tearDown() }

		sheet.processPairingURL(qr)
		for _ in 0..<50 where seenConfirmations.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
		try await Task.sleep(for: .milliseconds(50))
		#expect(seenConfirmations.count == 1)
		#expect(seenConfirmations[0].destination == "127.0.0.1:\(session.descriptor.port)")
		#expect(seenConfirmations[0].includesFilterRules)
		#expect(seenConfirmations[0].filterRuleCount == 1)
		#expect(received.withLock { $0 } == 0)

		shouldApprove = true
		sheet.processPairingURL(qr)
		for _ in 0..<100 where received.withLock({ $0 }) == 0 {
			try await Task.sleep(for: .milliseconds(20))
		}
		#expect(received.withLock { $0 } == 1)
	}
}

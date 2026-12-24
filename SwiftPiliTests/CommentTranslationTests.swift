import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Official comment translation", .serialized)
struct CommentTranslationTests {
	private func comment(rpid: Int = 7, switchValue: Int? = 2, oid: Int? = 99) throws -> CommentResult.CommentItem {
		var control: [String: Any] = ["location": "IP属地：日本"]
		if let switchValue { control["translation_switch"] = switchValue }
		var object: [String: Any] = [
			"rpid": rpid, "mid": 1, "type": 1, "ctime": 0, "like": 0, "rcount": 0,
			"content": ["message": "こんにちは[笑]"],
			"member": ["mid": "1", "uname": "Viewer", "avatar": ""],
			"reply_control": control,
		]
		if let oid { object["oid"] = oid }
		let data = try JSONSerialization.data(withJSONObject: object)
		return try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
	}

	private func makeStore() -> (CommentTranslationStore, UserDefaults) {
		let suite = "CommentTranslationTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		return (CommentTranslationStore(defaults: defaults), defaults)
	}

	private func waitUntil(_ condition: () -> Bool) async {
		for _ in 0..<100 where !condition() {
			try? await Task.sleep(for: .milliseconds(20))
		}
	}

	@Test func replyControlDecodesTranslationSwitchLeniently() throws {
		#expect(try comment(switchValue: 2).replyControl?.translationSwitch == 2)
		#expect(try comment(switchValue: nil).replyControl?.translationSwitch == nil)
		#expect(try comment(switchValue: nil).ipLocation == "日本")
	}

	@Test func requestEncodesTypeOidAndPackedReplyIDs() {
		let bytes = [UInt8](CommentTranslationAPI.encodeRequest(type: 1, oid: 300, rpids: [1, 200]))
		#expect(bytes == [0x08, 0x01, 0x10, 0xAC, 0x02, 0x1A, 0x03, 0x01, 0xC8, 0x01])
	}

	@Test func responseDecodesTranslatedContentAndSkipsUntranslatedReplies() throws {
		func reply(translation: String?) -> Data {
			var content = ProtobufWriter()
			content.string(1, "original")
			var info = ProtobufWriter()
			info.varint(2, 1)
			info.bytes(12, content.data)
			if let translation {
				var translated = ProtobufWriter()
				translated.string(1, translation)
				info.bytes(17, translated.data)
			}
			return info.data
		}
		var response = ProtobufWriter()
		for (rpid, text) in [(3_760_801_399, "Bad news"), (42, nil)] as [(Int, String?)] {
			var entry = ProtobufWriter()
			entry.varint(1, UInt64(rpid))
			entry.bytes(2, reply(translation: text))
			response.bytes(1, entry.data)
		}
		let decoded = try CommentTranslationAPI.decodeResponse(response.data)
		#expect(decoded == [3_760_801_399: "Bad news"])
	}

	@Test func grpcFramesRoundTripIncludingGzipPayloads() throws {
		let message = Data("payload".utf8)
		let framed = BiliGRPCTransport.frame(message)
		#expect([UInt8](framed.prefix(5)) == [0, 0, 0, 0, 7])
		#expect(try BiliGRPCTransport.unframe(framed) == message)

		let gzip: [UInt8] = [
			0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x7B, 0xB1, 0x7E, 0xE2, 0xB3, 0x69, 0xED, 0x0A,
			0x25, 0x45, 0x89, 0x79, 0xC5, 0x39, 0x89, 0x25, 0xA9, 0x29, 0x00, 0xF9, 0xCF, 0xFB, 0xF4, 0x11, 0x00, 0x00, 0x00,
		]
		var compressed = Data([1, 0, 0, 0, UInt8(gzip.count)])
		compressed.append(contentsOf: gzip)
		#expect(String(decoding: try BiliGRPCTransport.unframe(compressed), as: UTF8.self) == "译文 translated")
		#expect(throws: BiliGRPCError.malformedFrame) { try BiliGRPCTransport.unframe(Data([0, 0, 0, 0, 9, 1])) }
	}

	@Test func systemLanguageMapsToOfficialLocales() {
		typealias Language = CommentTranslationLanguage
		#expect(Language.resolveSystem(["zh-Hant-TW"]) == .traditionalChinese)
		#expect(Language.resolveSystem(["zh-HK"]) == .traditionalChinese)
		#expect(Language.resolveSystem(["zh-Hans-CN"]) == .simplifiedChinese)
		#expect(Language.resolveSystem(["fr-FR", "ja-JP"]) == .japanese)
		#expect(Language.resolveSystem(["fr-FR"]) == .simplifiedChinese)
		#expect(Language.system.locale(preferredLanguages: ["en-GB"]).identifier == "en-US")
		#expect(Language.traditionalChinese.locale().identifier == "zh-TW")
	}

	@Test func defaultsShowForeignOnlyBilingualFollowingSystem() throws {
		let (store, defaults) = makeStore()
		#expect(store.isEnabled)
		#expect(store.scope == .foreignOnly)
		#expect(store.displayMode == .bilingual)
		#expect(store.language == .system)
		#expect(!store.autoTranslate)
		#expect(store.offersButton(for: try comment(switchValue: 2)))
		#expect(!store.offersButton(for: try comment(switchValue: 1)))
		#expect(!store.offersButton(for: try comment(oid: nil)))
		store.scope = .all
		#expect(store.offersButton(for: try comment(switchValue: 1)))
		#expect(defaults.string(forKey: CommentTranslationPreferenceKeys.scope) == "all")
		store.isEnabled = false
		#expect(!store.offersButton(for: try comment(switchValue: 2)))
	}

	@Test func toggleBatchesRequestsShowsTranslationAndRestoresOriginal() async throws {
		let (store, _) = makeStore()
		store.language = .english
		let calls = CallLog()
		store.translator = { type, oid, rpids, locale in
			await calls.record("\(type)/\(oid)/\(rpids.sorted())/\(locale.identifier)")
			return Dictionary(uniqueKeysWithValues: rpids.map { ($0, "translated \($0)") })
		}
		let first = try comment(rpid: 7)
		let second = try comment(rpid: 8)
		store.toggle(first)
		store.toggle(second)
		#expect(store.display(for: first) == .loading)
		await waitUntil { store.display(for: second) != .loading }
		#expect(store.display(for: first) == .translated("translated 7"))
		#expect(store.display(for: second) == .translated("translated 8"))
		#expect(await calls.entries == ["1/99/[7, 8]/en-US"])

		store.toggle(first)
		#expect(store.display(for: first) == .original)
		store.toggle(first)
		#expect(store.display(for: first) == .translated("translated 7"))
		#expect(await calls.entries.count == 1)

		store.language = .japanese
		#expect(store.display(for: second) == .original)
	}

	@Test func missingTranslationAndFailuresLeaveOriginalVisible() async throws {
		let (store, _) = makeStore()
		store.translator = { _, _, _, _ in [:] }
		let target = try comment(rpid: 11)
		store.toggle(target)
		await waitUntil { store.display(for: target) != .loading }
		#expect(store.display(for: target) == .original)

		let (failing, _) = makeStore()
		failing.translator = { _, _, _, _ in throw BiliGRPCError.status(13) }
		failing.toggle(target)
		await waitUntil { failing.display(for: target) != .loading }
		#expect(failing.display(for: target) == .original)
	}

	@Test func automaticTranslationRunsOncePerForeignReply() async throws {
		let (store, _) = makeStore()
		store.translator = { _, _, rpids, _ in Dictionary(uniqueKeysWithValues: rpids.map { ($0, "auto") }) }
		let foreign = try comment(rpid: 21)
		#expect(!store.wantsAutomaticTranslation(foreign))
		store.autoTranslate = true
		#expect(store.wantsAutomaticTranslation(foreign))
		#expect(!store.wantsAutomaticTranslation(try comment(rpid: 22, switchValue: 1)))
		store.requestAutomaticTranslation(foreign)
		#expect(!store.wantsAutomaticTranslation(foreign))
		await waitUntil { store.display(for: foreign) != .loading }
		#expect(store.display(for: foreign) == .translated("auto"))
	}

	@Test func automaticFailureStopsAfterOneRetryAndManualTranslationStillWorks() async throws {
		let (store, _) = makeStore()
		let calls = CallLog()
		let foreign = try comment()
		store.autoTranslate = true
		store.translator = { _, _, _, _ in
			await calls.record("attempt")
			throw URLError(.timedOut)
		}
		store.requestAutomaticTranslation(foreign)
		await waitUntil { store.display(for: foreign) != .loading }
		#expect(await calls.entries.count == 2)
		#expect(!store.wantsAutomaticTranslation(foreign))
		store.translator = { _, _, ids, _ in [ids[0]: "manual"] }
		store.toggle(foreign)
		await waitUntil { store.display(for: foreign) != .loading }
		#expect(store.display(for: foreign) == .translated("manual"))
	}

	@Test func oldLanguageCannotFinishTheNewRequestForTheSameReply() async throws {
		let (store, _) = makeStore()
		let calls = CallLog()
		let first = try comment(rpid: 31)
		let second = try comment(rpid: 32)
		let row = store.row(for: second.rpid)
		defer { withExtendedLifetime(row) {} }
		var updates = 0
		let binder = ObservationBinder<CommentTranslationStore.Display>()
		binder.start(derive: { store.display(for: second) }, equals: nil, apply: { _, _ in updates += 1 })
		defer { binder.stop() }
		store.language = .english
		store.translator = { _, _, ids, locale in
			await calls.record(locale.identifier)
			if locale.identifier == "en-US" { try await Task.sleep(for: .milliseconds(380)) }
			return [ids[0]: locale.identifier]
		}
		store.toggle(first)
		for _ in 0..<100 {
			if await !calls.entries.isEmpty { break }
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(await calls.entries == ["en-US"])
		store.language = .japanese
		store.toggle(first)
		await waitUntil { store.display(for: first) != .loading }
		let expected = CommentTranslationStore.Display.translated(store.language.locale().identifier)
		#expect(store.display(for: first) == expected)
		let unchanged = updates
		store.toggle(first)
		store.toggle(first)
		try await Task.sleep(for: .milliseconds(400))
		#expect(updates == unchanged)
		#expect(store.display(for: first) == expected)
	}

	@Test func communitySettingsExposeTranslationSection() {
		let page = SettingsCategoryController(screen: .category(.communityPrivacy))
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		let section = page.sections.first { $0.title == String(localized: "Comment Translation") }
		#expect(section?.rows.map(\.title) == [
			String(localized: "Official Comment Translation"),
			String(localized: "Show Translate Button"),
			String(localized: "Translation Display"),
			String(localized: "Translate To"),
			String(localized: "Auto-Translate Foreign Comments"),
		])
		#expect(SettingsSearchCatalog.search("评论翻译").contains { $0.id == "community.commentTranslation" })
	}
}

private actor CallLog {
	private(set) var entries: [String] = []

	func record(_ entry: String) {
		entries.append(entry)
	}
}

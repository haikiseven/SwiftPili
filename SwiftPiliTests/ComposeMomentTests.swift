import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Compose Moment", .serialized)
struct ComposeMomentTests {
	private let suite = "ComposeMomentTests.\(UUID().uuidString)"
	private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

	private func makeSession(
		current: @escaping () -> Bool = { true },
		upload: @escaping ComposeMomentSession.Upload = { _, _ in
			Issue.record("Unexpected upload")
			throw CancellationError()
		}
	) -> ComposeMomentSession {
		ComposeMomentSession(scope: "A", defaults: defaults, identityIsCurrent: current, upload: upload)
	}

	private func image(_ width: CGFloat = 12, _ height: CGFloat = 8) -> Data {
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let size = CGSize(width: width, height: height)
		return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
			UIColor.red.setFill()
			context.fill(CGRect(origin: .zero, size: size))
		}
	}

	private func uploaded(_ url: String) throws -> BFSUploadResult {
		try JSONDecoder().decode(BFSUploadResult.self, from: Data("""
		{"image_url":"\(url)","image_width":42}
		""".utf8))
	}

	@Test("Native editor restores once, keeps selection on updates and saves the original account's draft on cancel")
	func editorState() async {
		defer { defaults.removePersistentDomain(forName: suite) }
		MomentDraftStore.save("saved", accountScope: "A", defaults: defaults)
		let session = makeSession()
		var closed = 0
		let controller = ComposeMomentController(session: session, onPost: { _, _ in .cancelled }, onClose: { closed += 1 })
		controller.loadViewIfNeeded()
		let editor = controller.editor
		#expect(editor.text == "saved")
		#expect(controller.navigationItem.rightBarButtonItem?.isEnabled == true)
		editor.text = " \n "
		controller.textViewDidChange(editor)
		#expect(!session.canSubmit)
		#expect(controller.navigationItem.rightBarButtonItem?.isEnabled == false)
		editor.text = "  new\n"
		editor.selectedRange = NSRange(location: 2, length: 1)
		controller.textViewDidChange(editor)
		controller.onPost = { _, _ in .posted }
		controller.accent = .orange
		await session.loadPhotos(count: 1) { _ in image() }
		#expect(session.count == 3)
		#expect(editor.selectedRange == NSRange(location: 2, length: 1))
		#expect(editor.text == "  new\n")
		controller.cancel()
		#expect(closed == 1)
		#expect(makeSession().text == "  new\n")
	}

	@Test("Image-only posts, skipped invalid data, nine-photo limit and removal by ID")
	func attachments() async {
		let session = makeSession()
		let data = image()
		var reads = 0
		await session.loadPhotos(count: 12) { index in
			reads += 1
			#expect(session.isLoading && !session.canSubmit)
			return index == 0 ? Data() : data
		}
		#expect(reads == 10)
		#expect(session.photos.count == 9)
		#expect(session.remaining == 0)
		#expect(session.canSubmit)
		let ids = session.photos.map(\.id)
		guard let first = ids.first else { return }
		session.remove(first)
		#expect(session.photos.map(\.id) == Array(ids.dropFirst()))
		#expect(session.remaining == 1)
	}

	@Test("JPEG conversion caps long edge at 2048 pixels and does not upscale")
	func resize() throws {
		let large = try #require(ComposeMomentPhoto(image(4096, 40)))
		#expect(large.width == 2048 && large.height == 20)
		#expect(UIImage(data: large.jpegData)?.size == CGSize(width: 2048, height: 20))
		#expect(large.image.size == CGSize(width: 512, height: 5))
		let small = try #require(ComposeMomentPhoto(image()))
		#expect(small.width == 12 && small.height == 8)
		#expect(small.image.size == CGSize(width: 12, height: 8))
		#expect(small.jpegData.starts(with: [0xff, 0xd8]))
	}

	@Test("Clear invalidates outstanding picker reads and isolates other accounts")
	func clearDuringLoad() async {
		defer { defaults.removePersistentDomain(forName: suite) }
		MomentDraftStore.save("other", accountScope: "B", defaults: defaults)
		let session = makeSession()
		session.edit("draft")
		await session.loadPhotos(count: 2) { index in
			#expect(index == 0)
			session.clear()
			return image()
		}
		#expect(!session.isLoading && !session.canSubmit)
		#expect(session.photos.isEmpty && session.text.isEmpty)
		#expect(makeSession().text.isEmpty)
		#expect(MomentDraftStore.load(accountScope: "B", defaults: defaults) == "other")
	}

	@Test("Uploads in order, applies per-axis fallback, rejects duplicate submits and clears on success")
	func publish() async {
		defer { defaults.removePersistentDomain(forName: suite) }
		var files: [String] = []
		let session = makeSession(upload: { _, filename in
			files.append(filename)
			return try uploaded(filename)
		})
		session.edit("  text\n")
		await session.loadPhotos(count: 2) { image(10, $0 == 0 ? 8 : 9) }
		let result = await session.submit { text, pictures in
			#expect(session.status == String(localized: "Publishing..."))
			#expect(text == "  text\n")
			#expect(files == ["moment_1.jpg", "moment_2.jpg"])
			#expect(pictures == [
				ComposedPicture(imgSrc: "moment_1.jpg", width: 42, height: 8),
				ComposedPicture(imgSrc: "moment_2.jpg", width: 42, height: 9),
			])
			let duplicate = await session.submit { _, _ in .posted }
			guard case .cancelled = duplicate else {
				Issue.record("Duplicate submission admitted")
				return .cancelled
			}
			return .posted
		}
		guard case .posted = result else { Issue.record("Expected success"); return }
		#expect(!session.isPosting)
		#expect(makeSession().text.isEmpty)
	}

	@Test("A completed text-only post cannot clear later edits in this or a reopened sheet", arguments: [false, true])
	func editWhilePublishing(reopened: Bool) async {
		defer { defaults.removePersistentDomain(forName: suite) }
		let session = makeSession()
		session.edit("original")
		let outcome = await session.submit { text, pictures in
			#expect(text == "original" && pictures.isEmpty)
			let active = reopened ? makeSession() : session
			active.edit("next draft")
			return .posted
		}
		guard case .posted = outcome else { Issue.record("Expected success"); return }
		#expect(makeSession().text == "next draft")
	}

	@Test("Identity mismatch blocks the first upload, subsequent uploads and final publication")
	func staleIdentity() async {
		for count in 0...2 {
			var current = count != 0
			var uploads = 0
			let session = makeSession(current: { current }) { _, name in
				uploads += 1
				current = false
				return try uploaded(name)
			}
			await session.loadPhotos(count: max(1, count)) { _ in image() }
			let result = await session.submit { _, _ in
				Issue.record("Stale session reached post callback")
				return .posted
			}
			guard case .failed(let message) = result else { Issue.record("Expected auth failure"); return }
			#expect(message == BiliError.authRequired.localizedDescription)
			#expect(uploads == min(count, 1))
			#expect(session.canSubmit)
		}
	}

	@Test("Failed uploads, post errors and cancellation retain input and release the submission lock")
	func retry() async {
		defer { defaults.removePersistentDomain(forName: suite) }
		var attempt = 0
		let session = makeSession(upload: { _, name in
			attempt += 1
			if attempt == 1 { throw URLError(.notConnectedToInternet) }
			if attempt == 2 { throw CancellationError() }
			return try uploaded(name)
		})
		session.edit("keep")
		await session.loadPhotos(count: 1) { _ in image() }
		let failure = await session.submit { _, _ in .posted }
		guard case .failed(let message) = failure else { Issue.record("Expected upload error"); return }
		#expect(message.contains(URLError(.notConnectedToInternet).localizedDescription))
		let interrupted = await session.submit { _, _ in .posted }
		guard case .cancelled = interrupted else { Issue.record("Expected silent upload cancellation"); return }
		let rejected = await session.submit { _, _ in .failed("rejected") }
		guard case .failed("rejected") = rejected else { Issue.record("Expected post error"); return }
		let cancelled = await session.submit { _, _ in .cancelled }
		guard case .cancelled = cancelled else { Issue.record("Expected silent post cancellation"); return }
		#expect(session.canSubmit && session.status == nil)
		#expect(session.photos.count == 1 && session.text == "keep")
		#expect(makeSession().text == "keep")
	}

	@Test("Rich dynamic payload encodes @mentions with biz_id and composer toolbar exposes emote, mention and topic tools")
	func mentionsAndToolbarTools() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		let json = DynamicAPI.buildCreateMomentDynReq(
			text: "你好 @测试UP主 [doge] #话题#",
			mentions: ["测试UP主": 123456]
		)
		let obj = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
		let content = try #require(obj["content"] as? [String: Any])
		let nodes = try #require(content["contents"] as? [[String: Any]])
		#expect(nodes.count == 3)
		#expect((nodes[0]["type"] as? Int) == 1 && (nodes[0]["raw_text"] as? String) == "你好 ")
		#expect((nodes[1]["type"] as? Int) == 2 && (nodes[1]["biz_id"] as? String) == "123456")
		#expect((nodes[2]["type"] as? Int) == 1 && (nodes[2]["raw_text"] as? String) == "[doge] #话题#")

		let session = makeSession()
		let controller = ComposeMomentController(session: session, onPost: { _, _ in .cancelled }, onClose: {})
		controller.loadViewIfNeeded()
		func findButton(_ id: String, in view: UIView) -> UIButton? {
			if let btn = view as? UIButton, btn.accessibilityIdentifier == id { return btn }
			for child in view.subviews {
				if let found = findButton(id, in: child) { return found }
			}
			return nil
		}
		_ = try #require(findButton("composeMoment.photo", in: controller.view))
		_ = try #require(findButton("composeMoment.emote", in: controller.view))
		_ = try #require(findButton("composeMoment.mention", in: controller.view))
		let topic = try #require(findButton("composeMoment.topic", in: controller.view))
		topic.sendActions(for: .touchUpInside)
		#expect(controller.editor.text == "##")
		#expect(controller.editor.selectedRange == NSRange(location: 1, length: 0))
	}

	@Test("Reopening a draft restores valid mention IDs, prunes removed mentions, and isolates accounts")
	func mentionDraftPersistence() {
		defer { defaults.removePersistentDomain(forName: suite) }
		let session = makeSession()
		session.registerMention(name: "Alice", mid: 101)
		session.edit("Hi @Alice ")
		session.registerMention(name: "Bob", mid: 202)
		session.edit("Hi @Alice and @Bob ")

		let reopened = makeSession()
		#expect(reopened.text == "Hi @Alice and @Bob ")
		#expect(reopened.mentions == ["Alice": 101, "Bob": 202])

		let otherAccount = ComposeMomentSession(scope: "B", defaults: defaults, identityIsCurrent: { true }, upload: { _, _ in try uploaded("x.jpg") })
		#expect(otherAccount.mentions.isEmpty)

		reopened.edit("Hi @Alice only")
		#expect(reopened.mentions == ["Alice": 101])
		#expect(makeSession().mentions == ["Alice": 101])

		reopened.clear()
		#expect(makeSession().mentions.isEmpty)
	}
}

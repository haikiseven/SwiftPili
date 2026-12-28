import Photos
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Video share studio")
struct VideoShareStudioTests {
	private func payload(_ bv: String = "BV123", aid: Int = 42, description: String = "Intro") -> VideoSharePayload {
		VideoSharePayload(bvid: bv, aid: aid, title: "Title", uploader: "Author", avatarURL: "avatar",
						  coverURL: "cover", description: description, durationSeconds: 30, viewCount: 123,
						  likeCount: 45, isPortraitCover: true)
	}

	private func image() -> UIImage {
		UIGraphicsImageRenderer(size: CGSize(width: 50, height: 75)).image { _ in }
	}

	@Test func utilitySymbolsAndLabelsStayLegibleAcrossAppearanceChanges() async throws {
		let scene = try await activeMessageTestScene()
		let previous = scene.keyWindow
		let window = UIWindow(windowScene: scene)
		let controller = UIViewController()
		let studio = VideoShareStudioView()
		studio.backgroundColor = .systemBackground
		studio.updatePoster(image(), rendering: false)
		controller.view = studio
		window.rootViewController = controller
		window.makeKeyAndVisible()
		defer { window.isHidden = true; previous?.makeKey() }

		for style: UIUserInterfaceStyle in [.dark, .light] {
			window.overrideUserInterfaceStyle = style
			window.layoutIfNeeded()
			for button in [studio.shareLink, studio.savePoster, studio.copyPoster, studio.copyLink] {
				let label = try #require(button.subviews.compactMap { $0 as? UILabel }.first)
				#expect(label.text == button.accessibilityLabel)
				#expect(label.textColor == UIColor.label)
				// Sample inside the circle so the outline and caption cannot hide a missing glyph.
				let format = UIGraphicsImageRendererFormat()
				format.scale = 1
				let sample = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30), format: format).image { _ in
					let rect = button.convert(button.bounds, to: window)
					window.drawHierarchy(in: window.bounds.offsetBy(dx: 15 - rect.midX, dy: -rect.minY - 9), afterScreenUpdates: true)
				}
				let pixels = try #require(sample.cgImage)
				var gray = [UInt8](repeating: 0, count: 900)
				try gray.withUnsafeMutableBytes { bytes in
					let ctx = try #require(CGContext(data: bytes.baseAddress, width: 30, height: 30, bitsPerComponent: 8,
						bytesPerRow: 30, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
					ctx.draw(pixels, in: CGRect(x: 0, y: 0, width: 30, height: 30))
				}
				#expect(gray.filter { $0 > 175 }.count > 25)
				#expect(gray.filter { $0 < 100 }.count > 25)
			}
		}
	}

	@Test("The poster fits the available stage without cropping, including four points of vertical padding")
	func previewSize() {
		let preview = VideoShareStudioPreview(frame: CGRect(x: 0, y: 0, width: 250, height: 308))
		let poster = image()
		preview.update(image: poster, rendering: false)
		preview.layoutIfNeeded()
		#expect(preview.poster.bounds.size == CGSize(width: 200, height: 300))
		preview.frame.size = CGSize(width: 100, height: 308)
		preview.layoutIfNeeded()
		#expect(preview.poster.bounds.size == CGSize(width: 100, height: 150))
	}

	@Test("Appearance defaults, request fields and stored selections survive bridge refreshes")
	func appearance() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		defaults.set("unknown", forKey: "share_card_style")
		var requests: [ShareCardRenderer.Request] = []
		let poster = image()
		let services = VideoShareStudioServices(render: { requests.append($0); return poster })
		let page = VideoShareStudioController(payload: payload(), defaults: defaults, services: services)
		defer { page.stop() }
		page.loadViewIfNeeded()
		let ui = page.studio
		ui.frame = CGRect(x: 0, y: 0, width: 320, height: 560)
		#expect(!ui.sharePoster.isEnabled && !ui.savePoster.isEnabled && !ui.copyPoster.isEnabled)
		#expect(ui.shareLink.isEnabled && ui.copyLink.isEnabled && ui.preview.posterMenu?() == nil)
		await page.renderTask?.value
		ui.layoutIfNeeded()
		let styleBar = try #require(ui.intro.superview)
		#expect(styleBar.bounds.height > 0 && styleBar.layer.cornerRadius == styleBar.bounds.height / 2)
		#expect(ui.styles.allSatisfy { $0.layer.cornerRadius == $0.bounds.height / 2 })
		#expect(styleBar.convert(styleBar.bounds, to: ui).maxY < ui.sharePoster.convert(ui.sharePoster.bounds, to: ui).minY)
		let initial = try #require(requests.first)
		#expect(initial.style == .ambientDark && initial.includesDescription)
		#expect(initial.bvid == "BV123" && initial.isPortraitCover && initial.coverURL == "cover" && initial.avatarURL == "avatar")
		#expect(initial.durationSeconds == 30 && initial.viewCount == 123 && initial.likeCount == 45)
		#expect(initial.linkURL == payload().shareURLString && initial.linkDisplay == payload().linkDisplay)
		#expect(ui.sharePoster.isEnabled && ui.savePoster.isEnabled && ui.copyPoster.isEnabled)
		let light = try #require(ShareCardStyle.allCases.firstIndex(of: .editorialLight))
		ui.styles[light].sendActions(for: .touchUpInside)
		#expect(ui.preview.poster.image === poster)
		await page.renderTask?.value
		ui.styles[light].sendActions(for: .touchUpInside)
		await page.renderTask?.value
		ui.intro.sendActions(for: .touchUpInside)
		await page.renderTask?.value
		page.update(payload: payload(), onShared: nil, onClose: {})
		await page.renderTask?.value
		#expect(requests.map(\.style) == [.ambientDark, .editorialLight, .editorialLight])
		#expect(requests.map(\.includesDescription) == [true, true, false])
		#expect(defaults.string(forKey: "share_card_style") == "editorial_light")
		#expect(defaults.object(forKey: "share_card_includes_desc") as? Bool == false)
		#expect(ui.styles[light].accessibilityTraits.contains(.selected))
		#expect(!ui.intro.accessibilityTraits.contains(.selected))
	}

	@Test("Late posters never replace the current video, and unavailable metadata hides its controls")
	func replacement() async throws {
		let (started, signal) = AsyncStream<Void>.makeStream()
		var pending: CheckedContinuation<UIImage, Never>?
		let current = image()
		let services = VideoShareStudioServices(render: { request in
			if request.bvid.isEmpty { return current }
			return await withCheckedContinuation { pending = $0; signal.yield(()) }
		})
		let page = VideoShareStudioController(payload: payload(), services: services)
		defer { page.stop() }
		page.loadViewIfNeeded()
		let first = page.renderTask
		for await _ in started { break }
		page.update(payload: payload("", description: " \n- "), onShared: nil, onClose: {})
		#expect(first?.isCancelled == true)
		await page.renderTask?.value
		pending?.resume(returning: image())
		await first?.value
		let ui = page.studio
		#expect(ui.preview.poster.image === current)
		#expect(ui.intro.isHidden && ui.videoID.isHidden)
		#expect(ui.copyLink.menu?.children.count == 1)
		page.update(payload: payload("", aid: 0, description: "  "), onShared: nil, onClose: {})
		#expect(ui.preview.poster.image == nil && !ui.sharePoster.isEnabled)
		#expect(ui.copyLink.menu == nil && ui.intro.isHidden)
		let last = page.renderTask
		page.stop()
		await last?.value
		#expect(ui.preview.poster.image == nil)
	}

	@Test("Button and menu actions share only for completed activities and poster or link copies")
	func actions() async throws {
		let poster = image()
		var sources: [UIActivityItemSource] = []
		var completion: ((Bool) -> Void)?
		var text: [String] = []
		var copied: [UIImage] = []
		var shares = 0
		var closed = false
		let services = VideoShareStudioServices(render: { _ in poster }, present: { sources.append($0); completion = $1 },
												copyImage: { copied.append($0) }, copyText: { text.append($0) })
		let page = VideoShareStudioController(payload: payload(), services: services)
		defer { page.stop() }
		page.update(payload: payload(), onShared: { Issue.record("Outdated callback") }, onClose: {})
		page.update(payload: payload(), onShared: { shares += 1 }, onClose: { closed = true })
		let ui = page.studio
		ui.shareLink.sendActions(for: .touchUpInside)
		#expect(sources.first is SwiftPiliLinkActivityItemSource)
		completion?(false)
		await page.renderTask?.value
		ui.videoID.sendActions(for: .touchUpInside)
		let av = try #require(ui.copyLink.menu?.children.last as? UIAction)
		ui.copyLink.sendAction(av)
		#expect(text == ["BV123", "av42"] && shares == 0)
		ui.copyLink.sendActions(for: .touchUpInside)
		#expect(text.last == payload().shareURLString && shares == 1)
		let menu = try #require(ui.preview.posterMenu?())
		#expect(menu.children.count == 3)
		let copy = try #require(menu.children.last as? UIAction)
		ui.copyPoster.sendAction(copy)
		#expect(copied.first === poster && shares == 2)
		ui.sharePoster.sendActions(for: .touchUpInside)
		#expect(sources.last is SwiftPiliPosterActivityItemSource)
		#expect(shares == 2)
		completion?(true)
		#expect(shares == 3)
		ui.close.sendActions(for: .touchUpInside)
		#expect(closed)
	}

	@Test("Only an authorized and successful add-only write records a share", arguments: [false, true])
	func save(allowed: Bool) async {
		let poster = image()
		var attempts = 0
		var shares = 0
		let services = VideoShareStudioServices(render: { _ in poster }, authorize: { access in
			#expect(access == .addOnly)
			return allowed ? .authorized : .denied
		}, write: { image in
			#expect(image === poster)
			attempts += 1
			if attempts == 1 { throw CocoaError(.fileWriteUnknown) }
		})
		let page = VideoShareStudioController(payload: payload(), services: services)
		defer { page.stop() }
		page.update(payload: payload(), onShared: { shares += 1 }, onClose: {})
		await page.renderTask?.value
		let button = page.studio.savePoster
		button.sendActions(for: .touchUpInside)
		button.sendActions(for: .touchUpInside)
		await page.saveTask?.value
		#expect(shares == 0 && attempts == (allowed ? 1 : 0))
		#expect(!page.studio.toast.isHidden && button.accessibilityLabel == String(localized: "Save Poster"))
		button.sendActions(for: .touchUpInside)
		await page.saveTask?.value
		#expect(shares == (allowed ? 1 : 0) && attempts == (allowed ? 2 : 0))
		#expect(button.accessibilityLabel == (allowed ? String(localized: "Saved") : String(localized: "Save Poster")))
	}

	@Test("An in-flight save credits its original video without marking the replacement saved")
	func pendingSave() async {
		let poster = image()
		let (started, signal) = AsyncStream<Void>.makeStream()
		var pending: CheckedContinuation<Void, Never>?
		var originalShares = 0
		let services = VideoShareStudioServices(render: { _ in poster }, authorize: { _ in .limited }, write: { _ in
			await withCheckedContinuation { pending = $0; signal.yield(()) }
		})
		let page = VideoShareStudioController(payload: payload(), services: services)
		defer { page.stop() }
		page.update(payload: payload(), onShared: { originalShares += 1 }, onClose: {})
		await page.renderTask?.value
		page.studio.savePoster.sendActions(for: .touchUpInside)
		let save = page.saveTask
		for await _ in started { break }
		page.update(payload: payload("BV456"), onShared: { Issue.record("Wrong video credited") }, onClose: {})
		pending?.resume()
		await save?.value
		#expect(originalShares == 1 && page.studio.toast.isHidden)
		#expect(page.studio.savePoster.accessibilityLabel == String(localized: "Save Poster"))
	}
}

import UIKit
import WebKit

@MainActor
final class VideoActionSheetReportController: UIViewController {
	let url: URL
	var onDone: (() -> Void)?
	private var loadTask: Task<Void, Never>?

	init(aid: Int) {
		url = URL(string: "https://www.bilibili.com/appeal/?avid=\(aid)")!
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func loadView() {
		let configuration = InAppWebView.privateConfiguration()
		view = WKWebView(frame: .zero, configuration: configuration)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Report Video")
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			guard let self else { return }
			let done = onDone
			tearDown()
			done?()
		})
		guard let webView = view as? WKWebView else { return }
		let session = AuthManager.shared.sessionGeneration
		loadTask = Task { [weak webView, url] in
			guard !Task.isCancelled, let webView, session == AuthManager.shared.sessionGeneration else { return }
			let store = webView.configuration.websiteDataStore.httpCookieStore
			// Keep the report sheet's narrower auth scope while preserving device fingerprint cookies.
			let allowed = ["SESSDATA", "bili_jct", "DedeUserID"]
			let cookies = InAppWebView.bilibiliDeviceCookies()
				+ InAppWebView.bilibiliAuthCookies().filter { allowed.contains($0.name) }
			for cookie in cookies {
				guard !Task.isCancelled else { return }
				await store.setCookie(cookie)
			}
			guard !Task.isCancelled, session == AuthManager.shared.sessionGeneration else { return }
			webView.load(URLRequest(url: url))
		}
	}

	func tearDown() {
		onDone = nil
		loadTask?.cancel()
		loadTask = nil
		(viewIfLoaded as? WKWebView)?.stopLoading()
	}
}

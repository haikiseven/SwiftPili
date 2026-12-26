import UIKit
import WebKit

@MainActor
final class ArticleWebController: UIViewController, WKNavigationDelegate, WKUIDelegate {
	let initialURL: URL
	private let account = BlocklistManager.AccountSource.capture()
	private var loadTask: Task<Void, Never>?
	private(set) var webView: WKWebView?
	var onOpenNativeLink: (@MainActor (URL) -> Void)?

	init(url: URL) {
		initialURL = url
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func matches(_ url: URL) -> Bool {
		initialURL == url && account == BlocklistManager.AccountSource.capture()
	}

	override func loadView() {
		let config = InAppWebView.privateConfiguration()
		let readerCSS = """
		.m-navbar, .navbar, .international-header, .bili-header, \
		.openapp-dialog, .openapp-t, .m-open-app, .launch-app-btn, \
		.open-app, .fixed-openapp, .float-openapp, .agree-panel, \
		.up-card, .read-recommend, .recommend-list, .m-footer, \
		.comment-box, .b-cmt, .bottom-bar, .toolbar, .banner-link \
		{ display: none !important; }
		"""
		let script = """
		(function() {
		    var style = document.createElement('style');
		    style.innerHTML = `\(readerCSS)`;
		    document.head.appendChild(style);
		})();
		"""
		config.userContentController.addUserScript(
			WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
		)
		let webView = WKWebView(frame: .zero, configuration: config)
		self.webView = webView
		webView.navigationDelegate = self
		webView.uiDelegate = self
		view = webView

		let store = config.websiteDataStore.httpCookieStore
		loadTask = Task { [weak self, weak webView, initialURL] in
			guard !Task.isCancelled, self?.matches(initialURL) == true else { return }
			for cookie in InAppWebView.bilibiliDeviceCookies() + InAppWebView.bilibiliAuthCookies() {
				guard !Task.isCancelled else { return }
				await store.setCookie(cookie)
			}
			guard !Task.isCancelled, let webView, self?.webView === webView,
				  self?.matches(initialURL) == true else { return }
			webView.load(URLRequest(url: initialURL))
		}
	}

	func tearDown() {
		loadTask?.cancel()
		loadTask = nil
		onOpenNativeLink = nil
		webView?.stopLoading()
		webView?.navigationDelegate = nil
		webView?.uiDelegate = nil
		webView = nil
	}

	enum Destination { case native, web, blocked }

	func destination(for url: URL, activated: Bool, newWindow: Bool = false) -> Destination {
		let scheme = url.scheme?.lowercased()
		if scheme == "bilibili" {
			return activated && BiliURLParser.parse(url) != nil ? .native : .blocked
		}
		guard BiliLinkHostPolicy.isSupportedScheme(scheme) else {
			return !newWindow && scheme == "about" ? .web : .blocked
		}
		guard activated, BiliLinkSanitizer.sanitize(url) != BiliLinkSanitizer.sanitize(initialURL) else { return .web }
		if BiliLinkHostPolicy.isShortener(url.host) { return .native }
		guard let route = BiliURLParser.parse(url) else { return .web }
		if case .inAppWeb = route { return .web }
		return .native
	}

	func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
		guard self.webView === webView, matches(initialURL), let url = action.request.url else { return .cancel }
		switch destination(for: url, activated: action.navigationType == .linkActivated) {
		case .native: onOpenNativeLink?(url); return .cancel
		case .blocked: return .cancel
		case .web: return .allow
		}
	}

	func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
				 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
		guard self.webView === webView, matches(initialURL), action.targetFrame == nil,
			  let url = action.request.url else { return nil }
		switch destination(for: url, activated: action.navigationType == .linkActivated, newWindow: true) {
		case .native: onOpenNativeLink?(url)
		case .web: webView.load(action.request)
		case .blocked: break
		}
		return nil
	}
}

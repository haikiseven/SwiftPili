import UIKit
import WebKit

final class GeetestView: UIViewController {
	private let gt: String
	private let challenge: String
	private let handler: Handler
	private weak var webView: WKWebView?
	private var loadTask: Task<Void, Never>?

	init(gt: String, challenge: String, token: String, completion: @escaping (CaptchaValidation?) -> Void) {
		self.gt = gt
		self.challenge = challenge
		handler = Handler(token: token, completion: completion)
		super.init(nibName: nil, bundle: nil)
		title = String(localized: "Verify")
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func loadView() {
		let config = InAppWebView.privateConfiguration()
		config.userContentController.add(handler, name: "geetest")
		let webView = WKWebView(frame: .zero, configuration: config)
		webView.customUserAgent = BiliAPIClient.defaultUserAgent
		webView.isOpaque = false
		webView.backgroundColor = .systemBackground
		webView.scrollView.backgroundColor = .clear
		self.webView = webView
		view = webView
		let html = Self.geetestHTML(gt: gt, challenge: challenge)
		let baseURL = URL(string: "https://www.bilibili.com")
		let cookies = InAppWebView.bilibiliDeviceCookies() + InAppWebView.bilibiliAuthCookies()
		let store = config.websiteDataStore.httpCookieStore
		let session = AuthManager.shared.sessionGeneration
		loadTask = Task { @MainActor [weak webView] in
			for cookie in cookies {
				guard !Task.isCancelled, webView != nil, session == AuthManager.shared.sessionGeneration else { return }
				await store.setCookie(cookie)
			}
			guard !Task.isCancelled, let webView, session == AuthManager.shared.sessionGeneration else { return }
			webView.loadHTMLString(html, baseURL: baseURL)
		}
	}

	func invalidate() {
		loadTask?.cancel()
		loadTask = nil
		handler.completion = nil
		webView?.configuration.userContentController.removeScriptMessageHandler(forName: "geetest")
		webView?.stopLoading()
	}

	private static func literal(_ string: String) -> String {
		guard let data = try? JSONEncoder().encode(string) else { return "\"\"" }
		return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
	}

	static func geetestHTML(gt: String, challenge: String) -> String {
		"""
		<!DOCTYPE html>
		<html>
		<head>
		    <meta name="viewport" content="width=device-width, initial-scale=1.0">
		    <style>
		        body { margin: 0; padding: 20px; background: transparent; display: flex; justify-content: center; }
		        #captcha { width: 100%; }
		    </style>
		</head>
		<body>
		    <div id="captcha"></div>
		    <script src="https://static.geetest.com/static/js/gt.0.5.0.js"></script>
		    <script>
		        initGeetest({
		            gt: \(literal(gt)),
		            challenge: \(literal(challenge)),
		            offline: false,
		            new_captcha: true,
		            product: "bind",
		            width: "100%"
		        }, function(captchaObj) {
		            captchaObj.onReady(function() {
		                captchaObj.verify();
		            });
		            captchaObj.onSuccess(function() {
		                var result = captchaObj.getValidate();
		                window.webkit.messageHandlers.geetest.postMessage(JSON.stringify({
		                    "type": "success",
		                    "challenge": result.geetest_challenge,
		                    "validate": result.geetest_validate,
		                    "seccode": result.geetest_seccode
		                }));
		            });
		            captchaObj.onError(function() {
		                window.webkit.messageHandlers.geetest.postMessage(JSON.stringify({"type": "error"}));
		            });
		            captchaObj.onClose(function() {
		                window.webkit.messageHandlers.geetest.postMessage(JSON.stringify({"type": "close"}));
		            });
		        });
		    </script>
		</body>
		</html>
		"""
	}

	@MainActor
	final class Handler: NSObject, WKScriptMessageHandler {
		fileprivate var completion: ((CaptchaValidation?) -> Void)?
		private let token: String

		init(token: String, completion: @escaping (CaptchaValidation?) -> Void) {
			self.token = token
			self.completion = completion
		}

		func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
			guard message.name == "geetest", message.frameInfo.isMainFrame,
				  let body = message.body as? String else { return }
			receive(body)
		}

		func receive(_ body: String) {
			guard let completion,
				  let json = try? JSONDecoder().decode([String: String].self, from: Data(body.utf8)) else { return }
			self.completion = nil
			if json["type"] == "success",
			   let challenge = json["challenge"], !challenge.isEmpty,
			   let validate = json["validate"], !validate.isEmpty {
				completion(CaptchaValidation(token: token, challenge: challenge, validate: validate))
			} else {
				completion(nil)
			}
		}
	}
}

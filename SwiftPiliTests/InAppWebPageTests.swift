import Testing
import UIKit
import WebKit
@testable import SwiftPili

@MainActor
@Suite("In-app web UIKit page")
struct InAppWebPageTests {
	@Test func concurrentPagesKeepSeparateEphemeralSessionsAndCancelPendingLoads() async throws {
		let url = try #require(URL(string: "about:blank"))
		let browser = InAppWebPageController(url: url)
		let article = ArticleWebController(url: url)
		let report = VideoActionSheetReportController(aid: 1)
		let verification = GeetestView(gt: "local", challenge: "local", token: "local") { _ in
			Issue.record("An invalidated verification completed")
		}
		defer {
			browser.tearDown()
			article.tearDown()
			report.tearDown()
			verification.invalidate()
		}
		let views = [
			try #require(browser.view.subviews.compactMap { $0 as? WKWebView }.first),
			try #require(article.view as? WKWebView),
			try #require(report.view as? WKWebView),
			try #require(verification.view as? WKWebView)
		]
		let stores = views.map { $0.configuration.websiteDataStore }
		#expect(stores.allSatisfy { !$0.isPersistent })
		#expect(Set(stores.map(ObjectIdentifier.init)).count == views.count)
		verification.invalidate()
		report.tearDown()
		article.tearDown()
		_ = await stores[3].httpCookieStore.allCookies()
		#expect(views.allSatisfy { !$0.isLoading && $0.url == nil })
	}

	@Test func closingLastPageReleasesItsPrivateStoreAndDoesNotShareCookies() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let root = UIViewController()
		let nav = UINavigationController(rootViewController: root)
		window.rootViewController = nav
		window.isHidden = false
		defer { window.isHidden = true }
		let pages = NSHashTable<WKWebView>.weakObjects()
		let stores = NSHashTable<WKWebsiteDataStore>.weakObjects()
		let cookie = try #require(HTTPCookie(properties: [
			.name: "pageScope", .value: "first", .domain: "example.invalid", .path: "/"
		]))

		func visit(closeImmediately: Bool) async throws {
			let page = InAppWebPageController(url: try #require(URL(string: "about:blank")))
			nav.pushViewController(page, animated: false)
			defer {
				page.tearDown()
				nav.popViewController(animated: false)
			}
			let web = try #require(page.view.subviews.compactMap { $0 as? WKWebView }.first)
			let store = web.configuration.websiteDataStore
			pages.add(web)
			stores.add(store)
			#expect(!store.isPersistent)
			if closeImmediately {
				web.loadHTMLString("<p>Local page</p>", baseURL: nil)
				return
			}
			let cookies = store.httpCookieStore
			let before = await cookies.allCookies()
			#expect(!before.contains { $0.name == cookie.name })
			await cookies.setCookie(cookie)
			let after = await cookies.allCookies()
			#expect(after.contains { $0.name == cookie.name })
		}

		for closeImmediately in [true, false, false] {
			try await visit(closeImmediately: closeImmediately)
			let deadline = ContinuousClock.now + .seconds(5)
			while (!pages.allObjects.isEmpty || !stores.allObjects.isEmpty) && ContinuousClock.now < deadline {
				try await Task.sleep(for: .milliseconds(20))
			}
			try #require(pages.allObjects.isEmpty)
			try #require(stores.allObjects.isEmpty)
		}
	}

	@Test func dividedToolbarKeepsActionsAndMovesReloadOffCenter() throws {
		let page = InAppWebPageController(url: try #require(URL(string: "file:///unavailable")))
		defer { page.tearDown() }
		let toolbar = try #require(page.view.subviews.compactMap { $0 as? UIToolbar }.first)
		let items = try #require(toolbar.items)
		page.updateToolbar(division: CGRect(x: 420, y: 0, width: 24, height: 600))
		let grouped = try #require(toolbar.items)
		#expect(grouped[1].width == 16)
		#expect(grouped[2] === items[2])
		#expect(grouped.last === items.last)
		page.updateToolbar(division: nil)
		#expect(toolbar.items?[1] !== grouped[1])
	}

	@Test("Only user-activated native routes and short links leave the web page")
	func interception() throws {
		for raw in ["https://www.bilibili.com/video/BV1xx411c7mD", "https://b23.tv/abc", "bilibili://space/42"] {
			let url = try #require(URL(string: raw))
			#expect(InAppWebPageController.shouldInterceptNativeLink(url, type: .linkActivated))
			#expect(!InAppWebPageController.shouldInterceptNativeLink(url, type: .other))
			#expect(!InAppWebPageController.shouldInterceptNativeLink(url, type: .backForward))
		}
		for raw in ["https://www.bilibili.com/blackboard/activity.html", "https://example.org/", "bilibili://unknown/1"] {
			let url = try #require(URL(string: raw))
			#expect(!InAppWebPageController.shouldInterceptNativeLink(url, type: .linkActivated))
		}
	}

	@Test("Invalid links keep Retry and Close, without replacing the containing navigation controller's back item")
	func toolbar() throws {
		let url = try #require(URL(string: "file:///unavailable"))
		let page = InAppWebPageController(url: url)
		let nav = UINavigationController(rootViewController: page)
		var closed = 0
		page.update(close: { closed += 10 }, openNativeLink: { _ in })
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		let toolbar = try #require(page.view.subviews.compactMap { $0 as? UIToolbar }.first)
		let items = try #require(toolbar.items)
		#expect(items.first?.isEnabled == false)
		#expect(page.navigationItem.leftBarButtonItem == nil)
		#expect(nav.topViewController?.navigationItem.titleView != nil)
		let feedback = try #require(errorView(page))
		let config = try #require(feedback.configuration as? UIContentUnavailableConfiguration)
		#expect(config.secondaryText == String(localized: "Link Unavailable"))
		let retry = try #require(config.buttonProperties.primaryAction)
		UIButton().sendAction(retry)
		let nextFailure = try #require(errorView(page))
		#expect(nextFailure !== feedback)
		UIButton().sendAction(retry)
		#expect(errorView(page) === nextFailure)
		let close = try #require(items.last?.primaryAction)
		page.update(close: { closed += 1 }, openNativeLink: { _ in })
		UIButton().sendAction(close)
		#expect(closed == 1)
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		UIButton().sendAction(close)
		let replacement = UILabel()
		page.navigationItem.titleView = replacement
		page.tearDown()
		UIButton().sendAction(close)
		#expect(closed == 1)
		#expect(page.navigationItem.titleView === replacement)
	}

	@Test("Stale starts and failures cannot displace the current navigation; cancellation is silent")
	func callbacks() throws {
		let url = try #require(URL(string: "file:///unavailable"))
		let page = InAppWebPageController(url: url)
		let browser = try #require(page.view.subviews.compactMap { $0 as? WKWebView }.first)
		#expect(!browser.configuration.websiteDataStore.isPersistent)
		#expect(browser.allowsBackForwardNavigationGestures)
		let first = try #require(browser.loadHTMLString("first", baseURL: nil))
		page.webView(browser, didStartProvisionalNavigation: first)
		let next = try #require(browser.loadHTMLString("next", baseURL: nil))
		page.webView(browser, didStartProvisionalNavigation: next)
		let offline = URLError(.notConnectedToInternet)
		page.webView(browser, didStartProvisionalNavigation: first)
		page.webView(browser, didFailProvisionalNavigation: first, withError: offline)
		#expect(errorView(page) == nil)
		page.webView(browser, didFail: next, withError: URLError(.cancelled))
		#expect(errorView(page) == nil)
		let last = try #require(browser.loadHTMLString("last", baseURL: nil))
		page.webView(browser, didStartProvisionalNavigation: last)
		page.webView(browser, didFail: last, withError: offline)
		let config = try #require(errorView(page)?.configuration as? UIContentUnavailableConfiguration)
		#expect(config.secondaryText == offline.localizedDescription)
		page.webViewWebContentProcessDidTerminate(browser)
		let failure = try #require(errorView(page))
		let terminated = try #require(failure.configuration as? UIContentUnavailableConfiguration)
		#expect(terminated.secondaryText == String(localized: "Page Unavailable"))
		page.webView(browser, didFinish: last)
		page.tearDown()
		page.webViewWebContentProcessDidTerminate(browser)
		#expect(errorView(page) === failure)
		#expect(browser.navigationDelegate == nil)
		#expect(browser.uiDelegate == nil)
	}

	private func errorView(_ page: InAppWebPageController) -> UIContentUnavailableView? {
		page.view.subviews.compactMap { $0 as? UIContentUnavailableView }.first
	}
}

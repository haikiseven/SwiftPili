import UIKit
import WebKit

@MainActor
enum WebRoutePage {
	static func make(_ input: NativeRouteInput, url: URL) -> NativeRoutePage {
		NativeRoutePage(InAppWebPageController(url: url)) { page, input in
			guard case .web(let destination) = input.destination, destination == url else {
				page.tearDown()
				return
			}
			page.update(close: { [weak coordinator = input.coordinator, nativeDismiss = input.nativeDismiss] in
				guard let coordinator, coordinator.activeDetailRoute == .inAppWeb(url) else { return }
				if let nativeDismiss {
					nativeDismiss()
				} else {
					coordinator.goBack()
				}
			}, openNativeLink: { [openURL = input.environment.openURL] in openURL($0) })
		}
	}
}

enum InAppWebView {
	// On iOS 27.0 WebKit can abort when the last store releases its network process.
	// This empty store never belongs to a page and never receives account cookies.
	@MainActor private static let networkProcessAnchor = WKWebsiteDataStore.nonPersistent()

	@MainActor
	static func privateConfiguration() -> WKWebViewConfiguration {
		let version = ProcessInfo.processInfo.operatingSystemVersion
		if version.majorVersion == 27 && version.minorVersion == 0 {
			_ = networkProcessAnchor
		}
		let config = WKWebViewConfiguration()
		config.websiteDataStore = .nonPersistent()
		return config
	}

	@MainActor
	static func bilibiliAuthCookies() -> [HTTPCookie] {
		let pairs: [(name: String, value: String?)] = [
			("SESSDATA", AuthManager.shared.sessData),
			("bili_jct", AuthManager.shared.biliJct),
			("DedeUserID", AuthManager.shared.dedeUserID),
			("DedeUserID__ckMd5", AuthManager.shared.ckMd5),
		]
		return pairs.compactMap { name, value in
			guard let value, !value.isEmpty else { return nil }
			return HTTPCookie(properties: [
				.domain: ".bilibili.com",
				.path: "/",
				.name: name,
				.value: value,
				.secure: true,
			])
		}
	}

	@MainActor
	static func bilibiliDeviceCookies() -> [HTTPCookie] {
		BuvidManager.deviceCookies()
	}
}

@MainActor
final class InAppWebPageController: UIViewController, UIKitCollectionControllable, WKNavigationDelegate, WKUIDelegate {
	private let url: URL
	private let account = AccountManager.shared.identityRevision
	private let session = AuthManager.shared.sessionGeneration
	private var close: (() -> Void)?
	private var openNativeLink: ((URL) -> Void)?
	private var closed = false
	private var visible = false
	private var cookieTask: Task<Void, Never>?
	private var request: URLRequest?
	private var navigation: WKNavigation?
	private let retired = NSHashTable<WKNavigation>.weakObjects()

	private let browser: WKWebView
	private let toolbar = UIToolbar()
	private var groupedControls = false
	private let back = UIBarButtonItem(image: UIImage(systemName: NavigationButtonStyle.back), style: .plain, target: nil, action: nil)
	private let reload = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: nil, action: nil)
	private let progress = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
	private let spinner = UIActivityIndicatorView(style: .medium)
	private var failure: UIContentUnavailableView?
	private let heading = UILabel()
	private weak var titleOwner: UIViewController?

	init(url: URL) {
		self.url = url
		let config = InAppWebView.privateConfiguration()
		config.mediaTypesRequiringUserActionForPlayback = .all
		browser = WKWebView(frame: .zero, configuration: config)
		super.init(nibName: nil, bundle: nil)
		title = String(localized: "Web Page")
		navigationItem.largeTitleDisplayMode = .never
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private var current: Bool {
		!closed && account == AccountManager.shared.identityRevision && session == AuthManager.shared.sessionGeneration
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		if !current { tearDown() }
	}

	func update(close: @escaping @MainActor () -> Void, openNativeLink: @escaping @MainActor (URL) -> Void) {
		guard current else { return }
		self.close = close
		self.openNativeLink = openNativeLink
		installTitle()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		guard current else { return }
		view.backgroundColor = .systemBackground
		view.tintColor = .biliAccent
		browser.navigationDelegate = self
		browser.uiDelegate = self
		browser.allowsBackForwardNavigationGestures = true
		heading.font = .systemFont(ofSize: 17, weight: .semibold)
		heading.text = title
		heading.accessibilityTraits.insert(.header)
		heading.lineBreakMode = .byTruncatingTail
		configureToolbar()

		progress.layer.cornerRadius = 18
		progress.clipsToBounds = true
		progress.isUserInteractionEnabled = false
		for child in [browser, toolbar, progress] {
			child.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(child)
		}
		spinner.translatesAutoresizingMaskIntoConstraints = false
		progress.contentView.addSubview(spinner)
		let safe = view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			toolbar.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			toolbar.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			toolbar.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
			browser.topAnchor.constraint(equalTo: safe.topAnchor),
			browser.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			browser.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			browser.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
			progress.topAnchor.constraint(equalTo: safe.topAnchor),
			progress.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
			progress.widthAnchor.constraint(equalToConstant: 36),
			progress.heightAnchor.constraint(equalToConstant: 36),
			spinner.centerXAnchor.constraint(equalTo: progress.contentView.centerXAnchor),
			spinner.centerYAnchor.constraint(equalTo: progress.contentView.centerYAnchor),
		])
		start()
	}

	private func configureToolbar() {
		back.primaryAction = UIAction(image: back.image) { [weak self] _ in
			guard let self, current, visible, browser.canGoBack else { return }
			begin(browser.goBack())
		}
		back.accessibilityLabel = String(localized: "Back")
		reload.primaryAction = UIAction(image: reload.image) { [weak self] _ in
			self?.reloadPage()
		}
		reload.accessibilityLabel = String(localized: "Reload")
		let done = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
			guard let self, current, visible else { return }
			close?()
		})
		toolbar.items = [back, .flexibleSpace(), reload, .flexibleSpace(), done]
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		updateToolbar(division: view.activeVerticalDivision)
	}

	func updateToolbar(division: CGRect?) {
		let grouped = division != nil
		guard grouped != groupedControls, let done = toolbar.items?.last else { return }
		groupedControls = grouped
		let spacer = UIBarButtonItem(barButtonSystemItem: .fixedSpace, target: nil, action: nil)
		spacer.width = 16
		toolbar.items = grouped
			? [back, spacer, reload, .flexibleSpace(), done]
			: [back, .flexibleSpace(), reload, .flexibleSpace(), done]
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		visible = true
		installTitle()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		installTitle()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		visible = false
	}

	private func installTitle() {
		guard current, visible, let owner = libraryNavigationOwner else { return }
		if titleOwner !== owner {
			removeTitle()
			titleOwner = owner
		}
		if owner.navigationItem.titleView !== heading { owner.navigationItem.titleView = heading }
	}

	private func removeTitle() {
		if titleOwner?.navigationItem.titleView === heading { titleOwner?.navigationItem.titleView = nil }
		titleOwner = nil
	}

	func tearDown() {
		guard !closed else { return }
		closed = true
		viewIfLoaded?.isHidden = true
		cookieTask?.cancel()
		cookieTask = nil
		browser.navigationDelegate = nil
		browser.uiDelegate = nil
		browser.stopLoading()
		navigation = nil
		request = nil
		close = nil
		openNativeLink = nil
		removeTitle()
	}

	// MARK: - Session and loading

	private func start() {
		guard BiliLinkHostPolicy.isSupportedScheme(url.scheme) else {
			render(loading: false, error: String(localized: "Link Unavailable"))
			return
		}
		let initial = URLRequest(url: url)
		let store = browser.configuration.websiteDataStore.httpCookieStore
		cookieTask = Task { [weak self] in
			guard self?.current == true else { return }
			for cookie in InAppWebView.bilibiliDeviceCookies() + InAppWebView.bilibiliAuthCookies() {
				guard !Task.isCancelled, self?.current == true else { return }
				await store.setCookie(cookie)
			}
			guard !Task.isCancelled, let self, current else { return }
			cookieTask = nil
			request = initial
			begin(browser.load(initial))
		}
		render(loading: true)
	}

	private func reloadPage() {
		guard current, visible, cookieTask == nil else { return }
		guard let request else {
			start()
			return
		}
		begin(failure == nil ? (browser.reload() ?? browser.load(request)) : browser.load(request))
	}

	private func begin(_ next: WKNavigation?) {
		if next !== navigation { retireNavigation() }
		navigation = next
		render(loading: next != nil, error: next == nil ? String(localized: "Page Unavailable") : nil)
	}

	private func retireNavigation() {
		// A superseded load can still deliver its provisional start before cancellation.
		if let navigation { retired.add(navigation) }
		navigation = nil
	}

	private func render(loading: Bool, error: String? = nil) {
		back.isEnabled = browser.canGoBack
		reload.isEnabled = cookieTask == nil
		progress.isHidden = !loading
		if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
		failure?.removeFromSuperview()
		failure = nil
		browser.isHidden = error != nil
		guard let error else { return }
		var config = UIContentUnavailableConfiguration.empty()
		config.image = UIImage(systemName: "globe")
		config.text = String(localized: "Page Unavailable")
		config.secondaryText = error
		config.button = .filled()
		config.button.title = String(localized: "Retry")
		let feedback = UIContentUnavailableView(configuration: config)
		config.buttonProperties.primaryAction = UIAction { [weak self, weak feedback] _ in
			guard let self, let feedback, failure === feedback else { return }
			reloadPage()
		}
		feedback.configuration = config
		feedback.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(feedback)
		NSLayoutConstraint.activate([
			feedback.topAnchor.constraint(equalTo: browser.topAnchor),
			feedback.bottomAnchor.constraint(equalTo: browser.bottomAnchor),
			feedback.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
			feedback.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
		])
		failure = feedback
	}

	// MARK: - WebKit

	static func shouldInterceptNativeLink(_ url: URL, type: WKNavigationType) -> Bool {
		guard type == .linkActivated else { return false }
		if url.scheme?.lowercased() == "bilibili" { return BiliURLParser.parse(url) != nil }
		guard BiliLinkHostPolicy.isSupportedScheme(url.scheme) else { return false }
		if BiliLinkHostPolicy.isShortener(url.host) { return true }
		guard let route = BiliURLParser.parse(url) else { return false }
		if case .inAppWeb = route { return false }
		return true
	}

	private func allow(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
		guard current, webView === browser, let url = action.request.url else { return false }
		if Self.shouldInterceptNativeLink(url, type: action.navigationType) {
			if visible { openNativeLink?(url) }
			return false
		}
		return BiliLinkHostPolicy.isSupportedScheme(url.scheme)
	}

	func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
		guard allow(action, in: webView) else { return .cancel }
		if action.targetFrame?.isMainFrame == true { request = action.request }
		return .allow
	}

	func webView(
		_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
		for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
	) -> WKWebView? {
		guard navigationAction.targetFrame == nil, allow(navigationAction, in: webView) else { return nil }
		request = navigationAction.request
		begin(browser.load(navigationAction.request))
		return nil
	}

	func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
		guard current, browser === webView, let navigation, !retired.contains(navigation) else { return }
		begin(navigation)
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
		guard current, browser === webView, let navigation, navigation === self.navigation else { return }
		retireNavigation()
		render(loading: false)
		if let text = browser.title?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
			title = text
			heading.text = text
		}
	}

	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error) {
		finishFailure(webView, navigation: navigation, error: error)
	}

	func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
		finishFailure(webView, navigation: navigation, error: error)
	}

	private func finishFailure(_ view: WKWebView, navigation: WKNavigation?, error: any Error) {
		guard current, browser === view, let navigation, navigation === self.navigation else { return }
		retireNavigation()
		let failure = error as NSError
		let cancelled = failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled
		render(loading: false, error: cancelled ? nil : error.localizedDescription)
	}

	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		guard current, browser === webView else { return }
		cookieTask?.cancel()
		cookieTask = nil
		retireNavigation()
		render(loading: false, error: String(localized: "Page Unavailable"))
	}
}

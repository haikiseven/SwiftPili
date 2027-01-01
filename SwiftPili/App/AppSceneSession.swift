import Observation
import struct SwiftUI.Binding
import struct SwiftUI.OpenURLAction
import UIKit

/// Lives for a window, not for the account-specific root view inside that window.
@MainActor
final class AppSceneSession {
	let id = UUID()
	let coordinator: AppCoordinator
	let bottomTabs: BottomTabs
	let rootLinks = ContentLinkLifetime()
	private var rootLinksMounted = false
	let detailPresentation = RootDetailPresentationState()
	let notices = AppNoticeCenter()
	private let sheets: AppSceneSheets
	private let intents: AppIntentNavigationBridge
	private let login: FullscreenLoginHandoff
	private let inspect: (AppCoordinator) -> Void
	private let refresh: (Bool) async -> Void
	private let loadBlocklist: () async -> Void
	private let clearHome: () -> Void
	private let currentAccount: (() -> UInt64)?
	private var refreshTask: Task<Void, Never>?
	private var blocklistTask: Task<Void, Never>?
	private var revision: UInt64?
	private var active = false
	private var key = false
	private var attached = false
	private var needsInitialRefresh = true
	private var lastScrollTick = 0
	private var scrollTicks: [SidebarSelection: Int] = [:]
	private var lastRefreshTick = 0
	private var refreshTicks: [SidebarSelection: Int] = [:]
	private var observationID: UInt64 = 0
	private weak var activeProbe: AppSceneWindowView?
	private var sidebarMode: Bool?
	private var usesDetailCover = false
	var onActivityChanged: (() -> Void)?
	/// A window that has not attached its probe yet counts as active.
	var isSceneActive: Bool { !attached || active }

	init(coordinator: AppCoordinator = AppCoordinator(), intents: AppIntentNavigationBridge = .shared,
		 login: FullscreenLoginHandoff = .shared, bottomTabs: BottomTabs = .shared,
		 inspect: @escaping (AppCoordinator) -> Void = { coordinator in
			 guard ClipboardLinkDetector.mode(in: .standard) != .off else { return }
			 let pasteboard = UIPasteboard.general
			 let hasBlockingModal: Bool = {
				 guard let window = UIApplication.shared.connectedScenes
					 .compactMap({ $0 as? UIWindowScene })
					 .first(where: { $0.activationState == .foregroundActive })?
					 .windows.first(where: \.isKeyWindow),
					   let presented = window.rootViewController?.presentedViewController else {
					 return false
				 }
				 return !(presented is DetailCoverNavigationController)
			 }()
			 coordinator.inspectClipboardForLink(
				 changeCount: pasteboard.changeCount,
				 isBlockedByModal: hasBlockingModal
			 ) {
				 pasteboard.hasStrings ? pasteboard.string : nil
			 }
		 }, refresh: @escaping (Bool) async -> Void = { await MessageUnreadCenter.shared.refreshIfNeeded(force: $0) },
		 loadBlocklist: @escaping () async -> Void = { await BlocklistManager.shared.loadIfNeeded() },
		 clearHome: @escaping () -> Void = { HomeFeedSnapshotStore.shared.clear() },
		 currentAccount: (() -> UInt64)? = nil) {
		self.coordinator = coordinator
		self.bottomTabs = bottomTabs
		sheets = AppSceneSheets(coordinator: coordinator)
		self.intents = intents
		self.login = login
		self.inspect = inspect
		self.refresh = refresh
		self.loadBlocklist = loadBlocklist
		self.clearHome = clearHome
		self.currentAccount = currentAccount
	}

	func attach(account: UInt64, probe: AppSceneWindowView? = nil) {
		if attached, activeProbe !== probe {
			detailPresentation.retireShellBindings()
			active = false
			key = false
			sheets.update(window: activeProbe?.window, enabled: false)
		}
		activeProbe = probe
		guard !attached else { updateAccount(account); return }
		attached = true
		observeRequests(initial: true)
		if revision != account { updateAccount(account) } else { loadAccountData() }
	}

	func updateAccount(_ next: UInt64) {
		guard revision != next else { return }
		if revision != nil {
			retireLinks(rootLinks)
			rootLinks.activate()
			coordinator.activeCoverLinkContext = nil
			detailPresentation.detach()
			clearHome()
			coordinator.resetForAccountChange()
		}
		revision = next
		if rootLinksMounted { coordinator.rootLinkContext = rootLinks.capture() }
		needsInitialRefresh = true
		guard attached else { return }
		if usesDetailCover { detailPresentation.bind(coordinator, account: next, eligible: true) }
		loadAccountData()
		if active && key { refreshForeground() }
	}

	func acceptsShellUpdate(account: UInt64) -> Bool {
		attached && revision == account && (currentAccount?() ?? account) == account
	}

	struct ShellLayout: Equatable {
		let sidebar: Bool
		var verticalBar = false
		var noticePadding: CGFloat { sidebar || verticalBar ? 8 : 54 }
		var bottomOverlayPadding: CGFloat { sidebar ? 16 : 58 }
		var miniPlayerTop: CGFloat { sidebar ? 16 : 52 }
		var miniPlayerMargin: CGFloat { sidebar ? 16 : 12 }
		func miniPlayerBottom(hasBottomChrome: Bool) -> CGFloat {
			if sidebar { return 20 }
			return (verticalBar ? 20 : 68) + (hasBottomChrome ? 52 : 0)
		}
		func undoToastBottom(hasBottomChrome: Bool) -> CGFloat {
			if sidebar { return 24 }
			return (verticalBar ? 24 : 74) + (hasBottomChrome ? 54 : 0)
		}
	}

	var hasBottomChrome: Bool {
		coordinator.clipboardSuggestion != nil || DownloadManager.shared.hasInFlightDownloads
	}

	enum AccessoryAction {
		case openClipboard, dismissClipboard, downloads
	}

	func accessoryHandler(account: UInt64, suggestion: ClipboardLinkSuggestion?) -> (AccessoryAction) -> Void {
		let shell = detailPresentation.shellRevision
		return { [weak self] action in
			guard let self, self.acceptsShellUpdate(account: account),
				  self.detailPresentation.shellRevision == shell,
				  !self.detailPresentation.projectionHeld,
				  self.coordinator.clipboardSuggestion == suggestion else { return }
			switch action {
			case .openClipboard where suggestion != nil:
				self.coordinator.acceptClipboardSuggestion()
			case .dismissClipboard where suggestion != nil:
				self.coordinator.dismissClipboardSuggestion()
			case .downloads where suggestion == nil:
				if let row = SidebarDestination.myContent.first(where: { $0.root == .downloads }),
				   self.sidebarMode == true || self.bottomTabs.visible.contains(.row(row)) {
					self.coordinator.contentLinks.cancel()
					self.coordinator.select(.row(row))
				} else {
					self.coordinator.navigate(to: .downloads)
				}
			default:
				break
			}
		}
	}

	func shellLayout(fallbackRegularWidth: Bool) -> ShellLayout {
		ShellLayout(sidebar: sidebarMode ?? ShellNavigationPolicy.showsSidebar(
			isPad: DeviceCapability.supportsSidebarNavigation, isRegularWidth: fallbackRegularWidth
		))
	}

	func detailInput(account: UInt64, sidebar: Bool) -> RootDetailPresentationState.Input {
		let eligible = detailPresentation.usesDetailCover ?? sidebar
		return .init(navigation: eligible ? coordinator.detailNavigation : nil,
					 navigationRevision: eligible ? coordinator.contentLinkNavigationRevision : 0,
					 accountRevision: account, isEligible: eligible)
	}

	func projectedShellStack(for selection: SidebarSelection, account: UInt64, sidebar: Bool) -> [Route] {
		let input = detailInput(account: account, sidebar: sidebar)
		return coordinator.shellStack(for: selection, hidingDetail: detailPresentation.hidesDetailInRootShell(for: input))
	}

	func selectShell(_ selection: SidebarSelection, account: UInt64, sidebar: Bool, shellRevision: UInt64) {
		guard shellRevision == detailPresentation.shellRevision, acceptsShellUpdate(account: account) else { return }
		// A retiring TabView can write its previous selection after the window folds.
		if let current = sidebarMode, current != sidebar { return }
		if case .row = selection, !sidebar, !bottomTabs.visible.contains(selection) { return }
		recordScrollRequest()
		coordinator.select(selection)
		recordScrollRequest()
	}

	// UIKit can keep every previously visited tab alive. Remember the event on
	// its originating stack so changing tabs never replays another tab's scroll.
	func scrollTick(for selection: SidebarSelection) -> Int {
		return scrollTicks[selection] ?? 0
	}

	func refreshTick(for selection: SidebarSelection) -> Int {
		return refreshTicks[selection] ?? 0
	}

	func syncScrollTick() {
		recordScrollRequest()
	}

	private func recordScrollRequest() {
		let tick = coordinator.scrollToTopTick
		if tick != lastScrollTick {
			lastScrollTick = tick
			scrollTicks[coordinator.shellSelection] = tick
		}
		let refresh = coordinator.refreshTick
		if refresh != lastRefreshTick {
			lastRefreshTick = refresh
			refreshTicks[coordinator.shellSelection] = refresh
		}
	}

	@MainActor
	struct DetailCover {
		let session: AppSceneSession
		let request: RootDetailPresentationState.PopRequest
		let cycle: UInt64
		private var state: RootDetailPresentationState { session.detailPresentation }
		var root: DetailRouteOccurrence? { state.coverRoot }

		// Read live projections, but attribute writes to the original presentation.
		var presented: Binding<Bool> {
			Binding(get: { state.coverPresented }, set: {
				session.returnDetail(.presentation($0), request: request)
			})
		}

		func path(for root: DetailRouteOccurrence) -> Binding<[DetailRouteOccurrence]> {
			Binding(get: {
				let input = session.detailInput(account: request.input.accountRevision, sidebar: request.input.isEligible)
				return state.projectedStack(root: root, input: input)
			}, set: {
				session.returnDetail(.stack(root, $0), request: request)
			})
		}

		func appeared(_ root: DetailRouteOccurrence) {
			guard session.acceptsShellUpdate(account: request.input.accountRevision),
				  cycle == state.coverCycle, state.coverPresented,
				  state.generation == request.generation, state.navigation?.root == root,
				  let links = state.coverLinks else { return }
			state.retainCover(root, generation: request.generation)
			let context = links.capture()
			if session.currentCoverContext?.stateKey != context.stateKey {
				session.coverDidAppear(context)
			}
		}

		func dismissed() {
			session.dismissDetailCover(account: request.input.accountRevision, sidebar: request.input.isEligible, cycle: cycle)
		}

		func closeAction(for root: DetailRouteOccurrence) -> (@MainActor () -> Void)? {
			session.detailCloseAction(root: root, request: request)
		}

		func edgePop(for root: DetailRouteOccurrence) -> DetailCoverEdgePopHost {
			DetailCoverEdgePopHost(isAtRoot: state.isAtRoot(root, input: request.input),
								   onMounted: { appeared(root) }, isBlocked: {
				guard let player = PlayerViewModel.existingShared,
					  player.activeSceneID == nil || player.activeSceneID == session.id else { return false }
				return player.chrome.isFullscreen
			}, onPop: {
				session.returnDetail(.edge(root), request: request)
			})
		}
	}

	func detailCover(account: UInt64, sidebar: Bool) -> DetailCover {
		DetailCover(session: self, request: detailReturnRequest(account: account, sidebar: sidebar),
					cycle: detailPresentation.coverCycle)
	}

	func detailReturnRequest(account: UInt64, sidebar: Bool) -> RootDetailPresentationState.PopRequest {
		.init(generation: detailPresentation.generation, input: detailInput(account: account, sidebar: sidebar))
	}

	func detailCloseAction(root: DetailRouteOccurrence, request: RootDetailPresentationState.PopRequest)
		-> (@MainActor () -> Void)? {
		guard root.route.requiresCoverCloseButton,
			  detailPresentation.isAtRoot(root, input: request.input) else { return nil }
		return { [weak self] in
			_ = self?.returnDetail(.close(root), request: request)
		}
	}

	@discardableResult
	func returnDetail(_ action: RootDetailPresentationState.CoverReturn,
					  request: RootDetailPresentationState.PopRequest) -> Bool {
		let input = request.input
		guard acceptsShellUpdate(account: input.accountRevision) else { return false }
		return detailPresentation.handleReturn(action, request: request, coordinator: coordinator) { [weak self] in
			self?.detailInput(account: input.accountRevision, sidebar: input.isEligible) ?? input
		}
	}

	func dismissDetailCover(account: UInt64, sidebar: Bool, cycle: UInt64) {
		guard acceptsShellUpdate(account: account) else { return }
		detailPresentation.noteCoverDismissed(currentInput: detailInput(account: account, sidebar: sidebar), cycle: cycle)
	}

	struct ShellPathRequest {
		let shellRevision: UInt64
		let origin: [Route]
		let selection: SidebarSelection
		let account: UInt64
		let navigationRevision: UInt64
		let detailGeneration: Int
	}

	func shellPathRequest(for selection: SidebarSelection, account: UInt64) -> ShellPathRequest {
		ShellPathRequest(shellRevision: detailPresentation.shellRevision,
						 origin: coordinator.shellStack(for: selection, hidingDetail: false),
						 selection: selection, account: account,
						 navigationRevision: coordinator.contentLinkNavigationRevision,
						 detailGeneration: detailPresentation.generation)
	}

	@discardableResult
	func applyShellReturn(_ path: [Route], request: ShellPathRequest) -> Bool {
		guard acceptsShellUpdate(account: request.account),
			  request.shellRevision == detailPresentation.shellRevision,
			  request.selection == coordinator.shellSelection,
			  request.navigationRevision == coordinator.contentLinkNavigationRevision,
			  request.detailGeneration == detailPresentation.generation,
			  !detailPresentation.projectionHeld,
			  !usesDetailCover || coordinator.detailNavigation == nil else { return false }
		// All pushes are owned by AppCoordinator. An interactive pop can only shorten its path.
		let current = coordinator.shellStack(for: request.selection, hidingDetail: false)
		guard current == request.origin, path.count < current.count, current.starts(with: path) else { return false }
		coordinator.updateShellStack(path, for: request.selection, hidingDetail: false)
		return true
	}

	func matchesCurrentShellPath(_ path: [Route], request: ShellPathRequest) -> Bool {
		guard acceptsShellUpdate(account: request.account),
			  request.shellRevision == detailPresentation.shellRevision,
			  request.selection == coordinator.shellSelection,
			  request.detailGeneration == detailPresentation.generation,
			  !detailPresentation.projectionHeld,
			  !usesDetailCover || coordinator.detailNavigation == nil else { return false }
		let current = coordinator.shellStack(for: request.selection, hidingDetail: false)
		return current == path && path.count < request.origin.count && request.origin.starts(with: path)
	}

	private func loadAccountData() {
		blocklistTask?.cancel()
		blocklistTask = Task { [loadBlocklist] in
			guard !Task.isCancelled else { return }
			await loadBlocklist()
		}
	}

	func setActivity(active: Bool, key: Bool, probe: AppSceneWindowView? = nil) {
		guard attached, activeProbe === probe else { return }
		let wasForeground = self.active && self.key
		let wasActive = self.active
		self.active = active
		self.key = key
		// A window can activate before the account observation task runs.
		if let account = currentAccount?(), revision != account {
			updateAccount(account)
		} else if active && key && !wasForeground {
			refreshForeground()
		}
		dispatchRequests()
		if wasActive != active { onActivityChanged?() }
	}

	private func refreshForeground() {
		inspect(coordinator)
		let force = needsInitialRefresh
		needsInitialRefresh = false
		let previous = refreshTask
		refreshTask = Task { [weak self, refresh, revision] in
			// A refresh for a previous account must finish before the shared unread center accepts another.
			await previous?.value
			guard !Task.isCancelled, self?.revision == revision, self?.attached == true else { return }
			await refresh(force)
		}
	}

	private func observeRequests(initial: Bool = false) {
		observationID &+= 1
		let token = observationID
		let account = withObservationTracking {
			_ = intents.revision
			_ = login.isReady
			_ = login.targetSceneID
			_ = coordinator.loginPresentation?.id
			return currentAccount?()
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.observationID == token, self.attached else { return }
				self.observeRequests()
				self.dispatchRequests()
			}
		}
		if !initial, let account { updateAccount(account) }
	}

	private func dispatchRequests() {
		guard attached else { return }
		defer { sheets.update(window: activeProbe?.window, enabled: active && key) }
		guard active else { return }
		if (key || login.targetSceneID == id), login.consume(for: id) { coordinator.presentLogin() }
		guard key, let url = intents.pendingURL else { return }
		let origin = currentCoverContext ?? coordinator.rootLinkContext
		// Direct routes need no resolver. Short links and clipboard commands need a live scope.
		guard origin?.isCurrent() == true || BiliURLParser.parse(url) != nil else { return }
		_ = intents.consumePendingURL()
		coordinator.handle(url: url, context: origin)
	}

	private var currentCoverContext: ContentLinkContext? {
		guard let cover = coordinator.activeCoverLinkContext, cover.isCurrent() else { return nil }
		return cover
	}

	// Unlike launch URLs, in-app actions must still belong to the visible surface.
	@discardableResult
	func openPresentedURL(
		_ url: URL, account: UInt64, context: ContentLinkContext,
		openWeb: (URL, @escaping @MainActor @Sendable (Bool) -> Void) -> Void = { url, completion in
			UIApplication.shared.open(url, options: [:], completionHandler: completion)
		}
	) -> OpenURLAction.Result {
		guard acceptsLink(context, account: account) else { return .discarded }
		if handleCommentSeek(url) { return .handled }
		// UIKit pages invoke this action directly, outside a SwiftUI environment.
		if BiliLinkHostPolicy.isSupportedScheme(url.scheme), !BiliURLParser.handlesContent(url) {
			coordinator.contentLinks.cancel()
			openWeb(url) { [weak self] opened in
				guard !opened, let self, self.acceptsLink(context, account: account) else { return }
				self.notices.showError(String(localized: "Unable to Open Link"))
			}
			return .handled
		}
		return coordinator.openContentURL(url, context: context)
	}

	func openSceneURL(_ url: URL, account: UInt64) {
		// SwiftUI can deliver a launch URL before the window probe attaches.
		guard (currentAccount?() ?? revision ?? account) == account else { return }
		if revision != account { updateAccount(account) }
		let root = rootLinks.capture()
		if let mounted = coordinator.rootLinkContext, mounted.isCurrent(),
		   mounted.stateKey != root.stateKey { return }
		coordinator.handle(url: url, context: currentCoverContext ?? root)
	}

	func mountRootLinks(from probe: AppSceneWindowView) {
		guard attached, activeProbe === probe else { return }
		rootLinks.activate()
		rootLinksMounted = true
		rootDidAppear(rootLinks.capture())
	}

	func rootDidAppear(_ context: ContentLinkContext) {
		guard context.isCurrent() else { return }
		coordinator.rootLinkContext = context
		dispatchRequests()
	}

	func coverDidAppear(_ context: ContentLinkContext) {
		guard context.isCurrent() else { return }
		coordinator.activeCoverLinkContext = context
		dispatchRequests()
	}

	func retireLinks(_ lifetime: ContentLinkLifetime) {
		lifetime.deactivate()
		if coordinator.rootLinkContext?.presentationID == lifetime.id {
			coordinator.rootLinkContext = nil
		}
		if coordinator.activeCoverLinkContext?.presentationID == lifetime.id {
			coordinator.activeCoverLinkContext = nil
		}
		coordinator.contentLinks.cancel(lifetimeID: lifetime.id)
	}

	func acceptsLink(_ context: ContentLinkContext, account: UInt64) -> Bool {
		guard acceptsShellUpdate(account: account), context.isCurrent() else { return false }
		let current = currentCoverContext ?? coordinator.rootLinkContext
		return current?.stateKey == context.stateKey
	}

	func commentSeekTarget(_ url: URL, playerScene: UUID?, duration: TimeInterval) -> TimeInterval? {
		guard playerScene == nil || playerScene == id,
			  url.scheme == "swiftpili", url.host() == "seek",
			  let time = Double(url.lastPathComponent), time.isFinite, time >= 0,
			  duration.isFinite, time < duration else { return nil }
		return time
	}

	func handleCommentSeek(_ url: URL) -> Bool {
		guard url.scheme == "swiftpili", url.host() == "seek" else { return false }
		guard let player = PlayerViewModel.existingShared, player.mode == .vod, player.currentURL != nil,
			  let time = commentSeekTarget(url, playerScene: player.activeSceneID, duration: player.duration)
		else { return true }
		coordinator.contentLinks.cancel()
		player.seek(to: time)
		return true
	}

	func syncShellWidthIfAttached(_ width: UIUserInterfaceSizeClass,
								  supportsSidebar: Bool = DeviceCapability.supportsSidebarNavigation) {
		guard let probe = activeProbe else { return }
		updateShellWidth(width, probe: probe, supportsSidebar: supportsSidebar)
	}

	func updateShellWidth(_ width: UIUserInterfaceSizeClass, probe: AppSceneWindowView,
						  supportsSidebar: Bool = DeviceCapability.supportsSidebarNavigation) {
		guard attached, activeProbe === probe, width != .unspecified else { return }
		let next = ShellNavigationPolicy.showsSidebar(isPad: supportsSidebar, isRegularWidth: width == .regular)
		// A phone can cross size classes with the same tab stack. Retiring bindings
		// in that case would invalidate pending pops and in-flight content links.
		if let sidebarMode {
			guard next != sidebarMode else { return }
			detailPresentation.retireShellBindings()
			coordinator.noteContentLinkNavigationChange()
		}
		sidebarMode = next
		// Keep the same player host as the iPad window crosses size classes.
		usesDetailCover = supportsSidebar
		if next {
			coordinator.unfoldSidebarSelection()
		} else if !bottomTabs.visible.contains(coordinator.shellSelection) {
			coordinator.foldSidebarSelection()
		}
		if let revision { detailPresentation.bind(coordinator, account: revision, eligible: usesDetailCover) }
	}

	@discardableResult
	func handleNavigationCommand(_ action: AppKeyboardAction) -> Bool {
		guard attached, active, key, action.isNavigationAction else { return false }
		return AppKeyboardNavigationRouter.handle(action, coordinator: coordinator)
	}

	func detach(probe: AppSceneWindowView? = nil) {
		guard activeProbe === probe else { return }
		rootLinksMounted = false
		retireLinks(rootLinks)
		coordinator.activeCoverLinkContext = nil
		activeProbe = nil
		sidebarMode = nil
		usesDetailCover = false
		detailPresentation.detach()
		sheets.detach()
		attached = false
		active = false
		key = false
		observationID &+= 1
		blocklistTask?.cancel()
		blocklistTask = nil
		refreshTask?.cancel()
		refreshTask = nil
	}
}

/// Observe only this window's activation. A second foreground scene must not steal its intents.
final class AppSceneWindowView: UIView {
	private let session: AppSceneSession
	private var onFirstWindow: (() -> Void)?
	private var stopped = false
	private var sceneActive = false
	private var registration = 0

	private let defaults: UserDefaults

	init(session: AppSceneSession, defaults: UserDefaults = .standard, onFirstWindow: (() -> Void)? = nil) {
		self.defaults = defaults
		self.session = session
		self.onFirstWindow = onFirstWindow
		super.init(frame: .zero)
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: AppSceneWindowView, _) in
			view.syncShellWidthNow()
		}
	}

	required init?(coder: NSCoder) { fatalError() }

	func stop() {
		stopped = true
		onFirstWindow = nil
		NotificationCenter.default.removeObserver(self)
		session.detach(probe: self)
	}

	@objc private nonisolated func defaultsChanged(_ notification: Notification) {
		Task { @MainActor [weak self] in self?.applyAppearance() }
	}

	private func applyAppearance() {
		guard !stopped, let window else { return }
		let mode = defaults.string(forKey: AppearanceMode.storageKey).flatMap { AppearanceMode(rawValue: $0) }
		let style: UIUserInterfaceStyle = switch mode ?? .system {
		case .system: .unspecified
		case .light: .light
		case .dark: .dark
		}
		if window.overrideUserInterfaceStyle != style {
			window.overrideUserInterfaceStyle = style
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		guard !stopped else { return }
		registration &+= 1
		let token = registration
		let center = NotificationCenter.default
		center.removeObserver(self)
		if window != nil {
			center.addObserver(self, selector: #selector(defaultsChanged(_:)),
							   name: UserDefaults.didChangeNotification, object: defaults)
			applyAppearance()
		}
		guard let window, let scene = window.windowScene else {
			session.setActivity(active: false, key: false, probe: self)
			return
		}
		let start = onFirstWindow
		onFirstWindow = nil
		start?()
		sceneActive = scene.activationState == .foregroundActive
		center.addObserver(self, selector: #selector(activate), name: UIScene.didActivateNotification, object: scene)
		center.addObserver(self, selector: #selector(resign), name: UIScene.willDeactivateNotification, object: scene)
		center.addObserver(self, selector: #selector(resign), name: UIScene.didEnterBackgroundNotification, object: scene)
		center.addObserver(self, selector: #selector(disconnect), name: UIScene.didDisconnectNotification, object: scene)
		center.addObserver(self, selector: #selector(updateActivity), name: UIWindow.didBecomeKeyNotification, object: window)
		center.addObserver(self, selector: #selector(resignKey), name: UIWindow.didResignKeyNotification, object: window)
		// Defer navigation mutations until SwiftUI has finished mounting the root and its link scope.
		session.attach(account: AccountManager.shared.identityRevision, probe: self)
		scheduleShellUpdate()
		Task { @MainActor [weak self] in
			guard let self, !stopped, registration == token, self.window?.windowScene != nil else { return }
			session.mountRootLinks(from: self)
			updateActivity()
		}
	}

	private func syncShellWidthNow() {
		guard !stopped, window?.windowScene != nil else { return }
		session.updateShellWidth(traitCollection.horizontalSizeClass, probe: self,
								 supportsSidebar: traitCollection.userInterfaceIdiom == .pad)
	}

	private func scheduleShellUpdate() {
		let token = registration
		Task { @MainActor [weak self] in
			guard let self, !stopped, registration == token, window?.windowScene != nil else { return }
			session.updateShellWidth(traitCollection.horizontalSizeClass, probe: self,
									 supportsSidebar: traitCollection.userInterfaceIdiom == .pad)
		}
	}

	@objc func updateActivity() {
		guard !stopped, let window, window.windowScene != nil else { return }
		session.setActivity(active: sceneActive, key: window.isKeyWindow, probe: self)
	}

	@objc private func activate() {
		sceneActive = true
		updateActivity()
	}

	@objc private func resignKey() {
		session.setActivity(active: sceneActive, key: false, probe: self)
	}

	@objc private func resign() {
		sceneActive = false
		session.setActivity(active: false, key: false, probe: self)
	}

	@objc private func disconnect() {
		registration &+= 1
		sceneActive = false
		NotificationCenter.default.removeObserver(self)
		session.detach(probe: self)
	}
}

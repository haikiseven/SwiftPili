import CoreSpotlight
import os
import SwiftData
import UIKit

/// Opening or migrating a store can take several frames. Serialize it across windows
/// without running it on the main actor, and allow a failed open to be retried.
actor AppStorageBootstrap {
	static let shared = AppStorageBootstrap()
	private var cached: ModelContainer?

	func container(open: @Sendable () throws -> ModelContainer = {
		try AppStorageContainer.makeRecoveringModelContainer()
	}) throws -> ModelContainer {
		if let cached { return cached }
		let container = try open()
		cached = container
		return container
	}
}

final class AppSceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?
	private var session: AppSceneSession?
	private var rootShell: RootShellController?
	private var probe: AppSceneWindowView?
	private var startup: Task<Void, Never>?
	private var pendingActions: [(AppSceneSession) -> Void] = []

	func scene(_ scene: UIScene, willConnectTo sceneSession: UISceneSession,
			   options connectionOptions: UIScene.ConnectionOptions) {
		guard let scene = scene as? UIWindowScene else { return }
		let window = DivisionTrackingWindow(windowScene: scene)
		window.backgroundColor = .systemBackground
		window.startTrackingDivision()
		self.window = window
		let placeholder = UIViewController()
		placeholder.view.backgroundColor = .systemBackground
		window.rootViewController = placeholder
		window.makeKeyAndVisible()
		guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
		self.scene(scene, openURLContexts: connectionOptions.urlContexts)
		for activity in connectionOptions.userActivities {
			self.scene(scene, continue: activity)
		}
		NotificationCenter.default.addObserver(self, selector: #selector(startIfReady),
			name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
		startIfReady()
	}

	@objc private func startIfReady() {
		guard let window, let placeholder = window.rootViewController,
			  startup == nil, session == nil else { return }
		guard UIApplication.shared.isProtectedDataAvailable else {
			var locked = UIContentUnavailableConfiguration.empty()
			locked.image = UIImage(systemName: "lock")
			locked.text = String(localized: "Unlock your device to open SwiftPili.")
			placeholder.contentUnavailableConfiguration = locked
			return
		}
		placeholder.contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
		AppProcessBootstrap.configure()
		startup = Task { [weak self, weak window] in
			do {
				let container = try await AppStorageBootstrap.shared.container()
				await AppProcessBootstrap.cookiesReady.value
				await PerformanceFixture.prepareLaunchIfNeeded()
				guard let self, let window, self.window === window, !Task.isCancelled else { return }
				self.startup = nil
				guard UIApplication.shared.isProtectedDataAvailable else {
					self.startIfReady()
					return
				}
				self.mount(in: window, container: container)
			} catch {
				guard let self, let window, self.window === window, !Task.isCancelled else { return }
				self.startup = nil
				Logger(subsystem: "com.swiftpili.app", category: "Storage")
					.error("Could not start storage: \(error.localizedDescription)")
				var failure = UIContentUnavailableConfiguration.empty()
				failure.image = UIImage(systemName: "externaldrive.badge.exclamationmark")
				failure.text = String(localized: "Could not open local data.")
				failure.button = .filled()
				failure.button.title = String(localized: "Retry")
				failure.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.startIfReady() }
				window.rootViewController?.contentUnavailableConfiguration = failure
			}
		}
	}

	private func mount(in window: UIWindow, container: ModelContainer) {
		stopObservingUnlock()
		let session = AppSceneSession(currentAccount: { AccountManager.shared.identityRevision })
		self.session = session
		let root = AppKeyboardCommandController(session: session)
		root.view.backgroundColor = .systemBackground
		let probe = AppSceneWindowView(session: session) {
			AppProcessBootstrap.runIfNeeded(modelContainer: container)
			#if DEBUG
			SeekHarness.startIfRequested(coordinator: session.coordinator)
			#endif
		}
		self.probe = probe
		window.rootViewController = root
		// Mount the scene probe directly on the window so `.fullScreen` modals
		// (such as iPad detail covers) do not detach it and flip `isSceneActive`.
		window.addSubview(probe)
		AppOrientation.observeDisplayChanges(in: window)
		let shell = RootShellController(modelContainer: container, session: session)
		self.rootShell = shell
		root.addChild(shell)
		shell.view.frame = root.view.bounds
		shell.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		root.view.addSubview(shell.view)
		shell.didMove(toParent: root)
		if AppStorageContainer.isInMemory(container) {
			session.notices.showError(String(localized: "Local storage is unavailable. Downloads are disabled and search history will not be saved. Reopen SwiftPili to try again."))
		}
		let actions = pendingActions
		pendingActions.removeAll()
		for action in actions { action(session) }
	}

	private func whenReady(_ action: @escaping (AppSceneSession) -> Void) {
		if let session { action(session) } else { pendingActions.append(action) }
	}

	func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
		guard scene === window?.windowScene else { return }
		for context in contexts {
			whenReady { [url = context.url] session in
				session.openSceneURL(url, account: AccountManager.shared.identityRevision)
			}
		}
	}

	func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
		guard scene === window?.windowScene,
			  [CSSearchableItemActionType, HandoffActivityManager.activityType, NSUserActivityTypeBrowsingWeb]
				.contains(userActivity.activityType) else { return }
		whenReady { session in
			HandoffActivityManager.handleContinueUserActivity(userActivity, coordinator: session.coordinator)
		}
	}

	private func stopObservingUnlock() {
		NotificationCenter.default.removeObserver(self, name: UIApplication.protectedDataDidBecomeAvailableNotification,
												  object: nil)
	}

	func sceneDidDisconnect(_ scene: UIScene) {
		guard scene === window?.windowScene else { return }
		stopObservingUnlock()
		startup?.cancel()
		startup = nil
		pendingActions.removeAll()
		rootShell?.detach()
		rootShell = nil
		probe?.stop()
		probe = nil
		session = nil
		window = nil
	}
}

@MainActor
private enum AppProcessBootstrap {
	// HTTPCookieStorage's first synchronous write waits on a system service.
	// Use a utility queue so neither UIKit nor a cooperative executor is blocked.
	static let cookiesReady = Task<Void, Never> {
		await withCheckedContinuation { continuation in
			DispatchQueue.global(qos: .utility).async {
				BuvidManager.ensureBuvid()
				continuation.resume()
			}
		}
	}

	private static let configuration: Void = {
		_ = cookiesReady
		ExperimentalSettingsStore.shared.bootstrap()
		ExperimentalDiagnosticsRuntime.applyPolicy()
		CacheManager.apply()
		DownloadExportCoordinator.shared.configure(native: NativeMediaExportBackend())
		PlayerPlaybackPreferences.clearDebugOnlyPlaybackExperiments()
	}()

	static func configure() { _ = configuration }

	private static var hasStarted = false

	static func runIfNeeded(modelContainer: ModelContainer) {
		guard !hasStarted else { return }
		hasStarted = true
		guard !PerformanceFixture.isEnabled else { return }
		ExperimentalDiagnosticsRuntime.activateScene()
		KeyboardAnimation.beginObserving()
		HangDiagnosticsReporter.start()
		DownloadLiveActivityCoordinator.shared.cleanupOrphanedActivitiesOnLaunch()
		// A temporary store has no record of existing files. Never reconcile or
		// replace downloads until the persistent store is available.
		if !AppStorageContainer.isInMemory(modelContainer) {
			DownloadManager.shared.container = modelContainer
			OfflineProgressStore.shared.container = modelContainer
		}

		Task.detached(priority: .utility) {
			await BuvidManager.bootstrapNetworkIdentity()
			guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
			try? await Task.sleep(for: .seconds(2))
			await BuvidManager.warmShumengTokenIfLoggedIn()
		}

		let allowDecoderPrewarm = ExperimentalSettingsPolicy.isAllowed(.decoderPrewarm)
		Task.detached(priority: .utility) {
			try? await Task.sleep(for: .milliseconds(600))
			CacheManager.cleanExpiredDiskCache()
			if allowDecoderPrewarm {
				VideoHardwareCapabilities.prewarm()
			}
			await MainActor.run {
				PlayerViewModel.prewarmPlaybackEngine()
				SmartCDNSelector.shared.launch()
			}
		}
	}
}

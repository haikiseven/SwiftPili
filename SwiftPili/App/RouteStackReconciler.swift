import UIKit

/// Navigation stack reconciler shared by `SidebarStackDriver` and `DetailCoverNavigationController`.
@MainActor
final class RouteStackReconciler<Key: Equatable, BindKey: Equatable, ReturnToken> {
	struct Entry {
		let key: Key
		let route: Route
		let destination: NativeRouteDestination
		let page: NativeRoutePage
		var bindKey: BindKey?

		var controller: UIViewController { page.controller }
	}

	struct DesiredItem {
		let key: Key
		let route: Route
		/// When non-nil and equal to the existing entry's `bindKey`, `page.apply`
		/// is skipped for that unchanged entry. When nil, `page.apply` always runs.
		let bindKey: BindKey?
		let resolveDestination: () -> NativeRouteDestination?
		let makeInput: (_ destination: NativeRouteDestination, _ page: NativeRoutePage?, _ index: Int) -> NativeRouteInput
		let attachNativeDismiss: (_ input: inout NativeRouteInput, _ controller: UIViewController, _ index: Int) -> Void
	}

	struct SyncResult {
		let commonCount: Int
		let didMutateStack: Bool
		let didAnimate: Bool
	}

	private struct AppliedBarState: Equatable {
		let controllerID: ObjectIdentifier
		let navBarHidden: Bool
		let tabBarHidden: Bool?
		let isPlayer: Bool
	}

	private struct StatusBarState: Equatable {
		let isPlayer: Bool
		let prefersHidden: Bool
		let preferredStyle: UIStatusBarStyle
		let prefersHomeIndicatorAutoHidden: Bool
	}

	private(set) var entries: [Entry] = []
	private(set) var returning: ReturnToken?
	private var deferred: (() -> Void)?
	private(set) var isApplying = false
	private(set) var isTransitioningFromPlayerPage = false
	private(set) var holdingTabBarHiddenForPop = false
	private var lastAppliedBarState: AppliedBarState?
	private var lastStatusBarState: StatusBarState?
	var onPlayerTransitionStateChanged: (() -> Void)?

	var isReturning: Bool { returning != nil }

	func hidesTabBar(for controller: UIViewController?) -> Bool {
		guard let controller else { return false }
		if let entry = entries.first(where: { $0.controller === controller }) {
			return NativeRouteChrome.hidesBottomBar(for: entry.route)
		}
		return NativeRouteChrome.isPlayerPage(controller) || controller.hidesBottomBarWhenPushed
	}

	func hidesTabBarForVisibleController(in navigation: UINavigationController?) -> Bool {
		if holdingTabBarHiddenForPop { return true }
		return hidesTabBar(for: navigation?.topViewController)
	}

	private func setTransitioningFromPlayerPage(_ active: Bool) {
		guard isTransitioningFromPlayerPage != active else { return }
		isTransitioningFromPlayerPage = active
		onPlayerTransitionStateChanged?()
	}

	func allControllers(prefix: UIViewController?, preservedPrefix: [UIViewController] = []) -> [UIViewController] {
		var result: [UIViewController] = []
		result.reserveCapacity(entries.count + preservedPrefix.count + (prefix == nil ? 0 : 1))
		if let prefix {
			result.append(prefix)
		}
		result.append(contentsOf: preservedPrefix)
		result.append(contentsOf: entries.map(\.controller))
		return result
	}

	/// Defers while an interactive pop or a UIKit transition is in flight. Returns true when the caller should stop.
	func deferIfNeeded(
		in navigation: UINavigationController,
		hasMountedControllers: Bool,
		action: @escaping () -> Void
	) -> Bool {
		if returning != nil || (hasMountedControllers && navigation.transitionCoordinator != nil) {
			deferred = action
			// `didShow` (or interactive pop cancellation) flushes deferred updates once `returning` settles.
			if returning != nil {
				return true
			}
			if navigation.transitionCoordinator?.animate(alongsideTransition: nil, completion: { [weak self] _ in
				Task { @MainActor in self?.flushDeferred() }
			}) == true {
				return true
			}
		}
		deferred = nil
		return false
	}

	func flushDeferred() {
		let update = deferred
		deferred = nil
		update?()
	}

	// A library page changes navigation parents when its sidebar row folds into Mine.
	func moveEntries(to target: RouteStackReconciler, from navigation: UINavigationController,
					 prefix: UIViewController?) {
		deferred = nil
		lastAppliedBarState = nil
		lastStatusBarState = nil
		target.lastAppliedBarState = nil
		target.lastStatusBarState = nil
		target.detachAll(inReverse: true)
		applyControllers(prefix.map { [$0] } ?? [], in: navigation, animated: false)
		target.entries = entries
		entries = []
		for index in target.entries.indices { target.entries[index].bindKey = nil }
	}

	func clearDeferred() {
		deferred = nil
	}

	/// Resolve the whole suffix before committing a single navigation change.
	/// Returns nil, leaving the stack untouched, when any destination fails to resolve.
	@discardableResult
	func reconcile(
		in navigation: UINavigationController,
		prefixController: () -> UIViewController?,
		preservedPrefix: () -> [UIViewController] = { [] },
		prefixChanged: Bool,
		desired: [DesiredItem],
		motion: AppMotionPreferences,
		managesTabBar: Bool,
		shouldAnimate: (_ commonCount: Int, _ hasAdditions: Bool, _ hasRetirements: Bool) -> Bool,
		detachRetiredInReverse: Bool,
		beforeMutation: () -> Void = {}
	) -> SyncResult? {
		let common = zip(entries, desired).prefix { $0.0.key == $0.1.key }.count

		// Resolve the whole suffix before altering any live state. Skipping a route
		// would shift player positions and invalidate native pops.
		var additions: [NativeRouteDestination] = []
		additions.reserveCapacity(max(0, desired.count - common))
		for item in desired.dropFirst(common) {
			guard let destination = item.resolveDestination() else { return nil }
			additions.append(destination)
		}

		beforeMutation()
		let resolvedPrefix = prefixController()
		let resolvedPreserved = preservedPrefix()

		let retired = Array(entries.dropFirst(common))
		entries.removeLast(retired.count)

		for (index, item) in desired.enumerated() {
			let isNew = index >= common
			if !isNew, let desiredKey = item.bindKey, entries[index].bindKey == desiredKey {
				continue
			}
			let destination = isNew ? additions[index - common] : entries[index].destination
			let existingPage = isNew ? nil : entries[index].page
			var input = item.makeInput(destination, existingPage, index)
			let page = existingPage ?? input.makePage(after: entries.last?.page)
			let controller = page.controller
			item.attachNativeDismiss(&input, controller, index)

			if isNew {
				configureNewController(
					controller,
					route: item.route,
					motion: motion,
					zoomSourceHost: entries.last?.controller ?? resolvedPreserved.last ?? resolvedPrefix
				)
				entries.append(
					Entry(
						key: item.key,
						route: item.route,
						destination: destination,
						page: page,
						bindKey: item.bindKey
					)
				)
			} else {
				entries[index].bindKey = item.bindKey
			}

			page.apply(input, initial: isNew)
			if isNew {
				controller.didFinishHostUpdate()
			}
		}

		let didMutateStack = prefixChanged || !additions.isEmpty || !retired.isEmpty
		var didAnimate = false
		if didMutateStack {
			didAnimate = shouldAnimate(common, !additions.isEmpty, !retired.isEmpty)
			let controllers = allControllers(prefix: resolvedPrefix, preservedPrefix: resolvedPreserved)
			applyControllers(controllers, in: navigation, animated: didAnimate)
			if !retired.isEmpty {
				let retiringPlayer = didAnimate && retired.contains(where: { NativeRouteChrome.isPlayer($0.route) })
				let release: @MainActor () -> Void = { [weak self] in
					self?.setTransitioningFromPlayerPage(false)
					if detachRetiredInReverse {
						retired.reversed().forEach { $0.page.detach() }
					} else {
						retired.forEach { $0.page.detach() }
					}
				}
				if retiringPlayer {
					setTransitioningFromPlayerPage(true)
				}
				if navigation.transitionCoordinator?.animate(alongsideTransition: nil, completion: { _ in
					release()
				}) != true {
					release()
				}
			}
		}

		return SyncResult(commonCount: common, didMutateStack: didMutateStack, didAnimate: didAnimate)
	}

	func applyControllers(
		_ controllers: [UIViewController],
		in navigation: UINavigationController,
		animated: Bool
	) {
		isApplying = true
		defer { isApplying = false }
		let current = navigation.viewControllers
		if animated, !current.isEmpty, controllers.count == current.count + 1,
		   controllers.dropLast().elementsEqual(current, by: { $0 === $1 }),
		   let next = controllers.last, next.parent == nil {
			navigation.pushViewController(next, animated: true)
		} else {
			navigation.setViewControllers(controllers, animated: animated)
		}
	}

	private func desiredBarState(
		for controller: UIViewController,
		in navigation: UINavigationController,
		prefixController: UIViewController?,
		hidesRootBar: Bool,
		managesTabBar: Bool
	) -> AppliedBarState {
		let entry = entries.first(where: { $0.controller === controller })
		// A page that already left `entries` keeps the bar policy of its type.
		let isPlayer = entry.map { NativeRouteChrome.isPlayer($0.route) }
			?? NativeRouteChrome.isPlayerPage(controller)
		let isPrefix = prefixController != nil && controller === prefixController
		let hidden = isPlayer || (hidesRootBar && isPrefix)
		let tabHidden: Bool? = managesTabBar
			? effectiveTabBarHidden(in: navigation, hidden: holdingTabBarHiddenForPop || hidesTabBar(for: controller))
			: nil
		return AppliedBarState(
			controllerID: ObjectIdentifier(controller),
			navBarHidden: hidden,
			tabBarHidden: tabHidden,
			isPlayer: isPlayer
		)
	}

	func updateNavigationBar(
		in navigation: UINavigationController,
		showing controller: UIViewController,
		animated: Bool,
		prefixController: UIViewController?,
		hidesRootBar: Bool,
		updatesStatusBar: Bool,
		managesTabBar: Bool = false
	) {
		let state = desiredBarState(
			for: controller,
			in: navigation,
			prefixController: prefixController,
			hidesRootBar: hidesRootBar,
			managesTabBar: managesTabBar
		)
		if navigation.isNavigationBarHidden != state.navBarHidden {
			navigation.setNavigationBarHidden(state.navBarHidden, animated: animated)
		}
		if let effectiveHidden = state.tabBarHidden,
		   let tabs = navigation.tabBarController,
		   tabs.isTabBarHidden != effectiveHidden {
			tabs.setTabBarHidden(effectiveHidden, animated: animated)
		}
		lastAppliedBarState = state
		if updatesStatusBar {
			let statusState = StatusBarState(
				isPlayer: state.isPlayer,
				prefersHidden: controller.prefersStatusBarHidden,
				preferredStyle: controller.preferredStatusBarStyle,
				prefersHomeIndicatorAutoHidden: controller.prefersHomeIndicatorAutoHidden
			)
			if state.isPlayer || lastStatusBarState?.isPlayer == true || statusState != lastStatusBarState {
				lastStatusBarState = statusState
				navigation.setNeedsStatusBarAppearanceUpdate()
			}
		}
	}

	private func effectiveTabBarHidden(in navigation: UINavigationController, hidden: Bool) -> Bool? {
		guard let tabs = navigation.tabBarController,
			  tabs.selectedViewController === navigation else { return nil }
		let isSidebarRegular = tabs.mode == .tabSidebar
			&& tabs.traitCollection.horizontalSizeClass == .regular
		return hidden && !isSidebarRegular
	}

	private func syncTabBarVisibility(
		in navigation: UINavigationController,
		hidden: Bool,
		animated: Bool
	) {
		guard let effectiveHidden = effectiveTabBarHidden(in: navigation, hidden: hidden),
			  let tabs = navigation.tabBarController else { return }
		if tabs.isTabBarHidden != effectiveHidden {
			tabs.setTabBarHidden(effectiveHidden, animated: animated)
		}
	}

	// MARK: - UINavigationControllerDelegate Helpers

	func animationController(
		in navigation: UINavigationController,
		operation: UINavigationController.Operation,
		from fromVC: UIViewController,
		to toVC: UIViewController
	) -> (any UIViewControllerAnimatedTransitioning)? {
		ShellPopAnimator.make(in: navigation, operation: operation, from: fromVC, to: toVC)
	}

	func interactionController(
		for animationController: any UIViewControllerAnimatedTransitioning
	) -> (any UIViewControllerInteractiveTransitioning)? {
		(animationController as? ShellPopAnimator)?.interactionController()
	}

	func handleWillShow(
		_ controller: UIViewController,
		in navigation: UINavigationController,
		animated: Bool,
		prefixController: UIViewController?,
		preservedPrefix: [UIViewController] = [],
		currentToken: ReturnToken?,
		hidesRootBar: Bool,
		updatesStatusBar: Bool,
		managesTabBar: Bool = false
	) {
		let expected = allControllers(prefix: prefixController, preservedPrefix: preservedPrefix)
		let isPop = !isApplying && (navigation.viewControllers.count < expected.count
			|| expected.dropLast().contains(where: { $0 === controller }))
		let fromVC = navigation.transitionCoordinator?.viewController(forKey: .from)
		let fromHidesTabBar = fromVC.map { hidesTabBar(for: $0) }
			?? (entries.last.map { NativeRouteChrome.hidesBottomBar(for: $0.route) } ?? false)
		let toHidesTabBar = hidesTabBar(for: controller)
		let isInteractiveTabBarReveal = managesTabBar
			&& isPop
			&& navigation.transitionCoordinator?.isInteractive == true
			&& fromHidesTabBar
			&& !toHidesTabBar
		holdingTabBarHiddenForPop = isInteractiveTabBarReveal

		updateNavigationBar(
			in: navigation,
			showing: controller,
			animated: animated,
			prefixController: prefixController,
			hidesRootBar: hidesRootBar,
			updatesStatusBar: updatesStatusBar,
			managesTabBar: managesTabBar
		)
		guard !isApplying else { return }
		returning = isPop ? currentToken : nil
		guard isPop else { return }

		let poppingPlayer = fromVC.map { NativeRouteChrome.isPlayerPage($0) }
			?? entries.last.map { NativeRouteChrome.isPlayer($0.route) }
			?? false
		if poppingPlayer {
			setTransitioningFromPlayerPage(true)
		}

		if let transition = navigation.transitionCoordinator {
			let trace = FeedPerformanceSignposts.start("NavigationReturn")
			if !transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
				if let trace { FeedPerformanceSignposts.finish("NavigationReturn", trace) }
				self?.holdingTabBarHiddenForPop = false
				self?.setTransitioningFromPlayerPage(false)
			}) {
				if let trace { FeedPerformanceSignposts.finish("NavigationReturn", trace) }
				holdingTabBarHiddenForPop = false
				setTransitioningFromPlayerPage(false)
			}
		} else if poppingPlayer || isInteractiveTabBarReveal {
			holdingTabBarHiddenForPop = false
			setTransitioningFromPlayerPage(false)
		}
		navigation.transitionCoordinator?.notifyWhenInteractionChanges { [weak self, weak navigation] context in
			guard let self, let navigation else { return }
			if context.isInteractive {
				if isInteractiveTabBarReveal {
					self.holdingTabBarHiddenForPop = true
					self.syncTabBarVisibility(in: navigation, hidden: true, animated: context.isAnimated)
				}
				return
			}
			if context.isCancelled {
				guard let from = context.viewController(forKey: .from) else { return }
				self.returning = nil
				// Keep `holdingTabBarHiddenForPop` and `isTransitioningFromPlayerPage` held until
				// UIKit's transition completion restores `from` as `topViewController`.
				self.updateNavigationBar(
					in: navigation,
					showing: from,
					animated: context.isAnimated,
					prefixController: prefixController,
					hidesRootBar: hidesRootBar,
					updatesStatusBar: updatesStatusBar,
					managesTabBar: managesTabBar
				)
				if self.deferred != nil {
					Task { @MainActor [weak self] in self?.flushDeferred() }
				}
			} else {
				self.holdingTabBarHiddenForPop = false
				if isInteractiveTabBarReveal {
					self.syncTabBarVisibility(in: navigation, hidden: toHidesTabBar, animated: context.isAnimated)
				}
			}
		}
	}

	func handleDidShow(
		_ controller: UIViewController,
		in navigation: UINavigationController,
		prefixController: UIViewController?,
		preservedPrefix: [UIViewController] = [],
		hidesRootBar: Bool,
		updatesStatusBar: Bool,
		managesTabBar: Bool = false,
		detachRetiredInReverse: Bool,
		commitNativePop: (_ origin: ReturnToken, _ remainingControllerCount: Int) -> Bool,
		onSettled: () -> Void
	) {
		guard !isApplying else { return }
		holdingTabBarHiddenForPop = false
		let desired = desiredBarState(
			for: controller,
			in: navigation,
			prefixController: prefixController,
			hidesRootBar: hidesRootBar,
			managesTabBar: managesTabBar
		)
		let tabBarMatches = desired.tabBarHidden.map { navigation.tabBarController?.isTabBarHidden == $0 } ?? true
		if lastAppliedBarState != desired || navigation.isNavigationBarHidden != desired.navBarHidden || !tabBarMatches {
			updateNavigationBar(
				in: navigation,
				showing: controller,
				animated: false,
				prefixController: prefixController,
				hidesRootBar: hidesRootBar,
				updatesStatusBar: updatesStatusBar,
				managesTabBar: managesTabBar
			)
		}
		guard controller === navigation.topViewController else { return }
		defer {
			returning = nil
			setTransitioningFromPlayerPage(false)
			onSettled()
			if deferred != nil {
				Task { @MainActor [weak self] in self?.flushDeferred() }
			}
		}

		let expected = allControllers(prefix: prefixController, preservedPrefix: preservedPrefix)
		let count = navigation.viewControllers.count
		guard let origin = returning,
			  count > 0,
			  count < expected.count,
			  navigation.viewControllers.elementsEqual(expected.prefix(count), by: { $0 === $1 }) else {
			return
		}

		if commitNativePop(origin, count) {
			deferred = nil
			let prefixCount = (prefixController == nil ? 0 : 1) + preservedPrefix.count
			let remainingEntryCount = max(0, count - prefixCount)
			let retired = Array(entries.dropFirst(remainingEntryCount))
			entries.removeLast(retired.count)
			if detachRetiredInReverse {
				retired.reversed().forEach { $0.page.detach() }
			} else {
				retired.forEach { $0.page.detach() }
			}
		} else {
			// A newer coordinator change won the race with the native pop gesture.
			applyControllers(expected, in: navigation, animated: false)
		}
	}

	func detachAll(inReverse: Bool) {
		deferred = nil
		returning = nil
		isApplying = false
		holdingTabBarHiddenForPop = false
		lastAppliedBarState = nil
		lastStatusBarState = nil
		setTransitioningFromPlayerPage(false)
		if inReverse {
			entries.reversed().forEach { $0.page.detach() }
		} else {
			entries.forEach { $0.page.detach() }
		}
		entries.removeAll()
	}

	// MARK: - Private

	private func configureNewController(
		_ controller: UIViewController,
		route: Route,
		motion: AppMotionPreferences,
		zoomSourceHost: UIViewController?
	) {
		controller.navigationItem.largeTitleDisplayMode = .never
		if let title = NativeRouteChrome.title(for: route) {
			controller.title = title
		}
		if DetailTransitionStyle.current.allowsZoom(motion),
		   let id = route.zoomSourceID,
		   let zoomSourceHost,
		   zoomSourceHost.resolveZoomTransitionSource(for: id) != nil {
			controller.preferredTransition = PlayerZoomTransition.make(for: controller) { [weak zoomSourceHost] in
				zoomSourceHost?.resolveZoomTransitionSource(for: id)
			}
		}
	}
}

/// Observes the top destination's title, Handoff target and Downloads zoom source.
@MainActor
final class RouteStackHandoffBinder {
	private enum TitleUpdate: Equatable {
		case unchanged
		case set(String?)
	}

	private struct Snapshot: Equatable {
		let navigationTitle: TitleUpdate
		let handoff: HandoffTarget?
		let downloadZoomSourceID: UUID?
	}

	private let handoff = NativeShellHandoff()
	private let binder = ObservationBinder<Snapshot>()
	private var lastDownloadSourceID: UUID?

	func bind(
		destination: NativeRouteDestination,
		controller: UIViewController,
		onDownloadZoomSource: ((UUID, DownloadsRouteState) -> Void)? = nil
	) {
		binder.start(
			derive: {
				switch destination {
				case .userSpace(_, let state):
					return Snapshot(
						navigationTitle: .set(state.title),
						handoff: state.handoff,
						downloadZoomSourceID: nil
					)
				case .article(let cvid, let state):
					return Snapshot(
						navigationTitle: .set(state.navigationTitle),
						handoff: state.handoff(cvid: cvid),
						downloadZoomSourceID: nil
					)
				case .downloads(let state):
					return Snapshot(
						navigationTitle: .unchanged,
						handoff: nil,
						downloadZoomSourceID: state.zoomSession.source?.id
					)
				default:
					return Snapshot(
						navigationTitle: .unchanged,
						handoff: nil,
						downloadZoomSourceID: nil
					)
				}
			},
			apply: { [weak self, weak controller] snapshot, _ in
				guard let self, let controller else { return }
				if case .set(let title) = snapshot.navigationTitle,
				   controller.navigationItem.title != title {
					controller.navigationItem.title = title
				}
				self.handoff.update(snapshot.handoff, on: controller)
				if case .downloads(let state) = destination,
				   let id = snapshot.downloadZoomSourceID,
				   id != self.lastDownloadSourceID {
					self.lastDownloadSourceID = id
					onDownloadZoomSource?(id, state)
				}
			}
		)
	}

	func detach() {
		binder.stop()
		handoff.detach()
	}
}

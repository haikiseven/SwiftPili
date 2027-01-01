import ObjectiveC
import UIKit
import WebKit

@MainActor
final class DetailRootCloseItem {
	private weak var owner: UIViewController?
	private var item: UIBarButtonItem?
	private var action: (@MainActor () -> Void)?
	private var attachment: UUID?

	func update(owner: UIViewController?, action: (@MainActor () -> Void)?) {
		guard let owner, let action, let nav = owner.navigationController,
			  nav.viewControllers.first === owner, nav.topViewController === owner else {
			detach()
			return
		}
		if self.owner !== owner { detach() }
		self.owner = owner
		self.action = action
		let current = owner.navigationItem.leftBarButtonItems ?? []
		if let item, current.contains(where: { $0 === item }) { return }
		let token = UUID()
		attachment = token
		let button = UIBarButtonItem(image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in
			guard let self, self.attachment == token, let owner = self.owner, let item = self.item,
				  owner.navigationItem.leftBarButtonItems?.contains(where: { $0 === item }) == true,
				  owner.navigationController?.topViewController === owner,
				  owner.presentedViewController == nil else { return }
			self.action?()
		})
		button.accessibilityLabel = String(localized: "Close")
		button.tintColor = .label
		item = button
		owner.navigationItem.leftBarButtonItems = [button] + current
	}

	func detach() {
		if let owner, let item, let current = owner.navigationItem.leftBarButtonItems,
		   current.contains(where: { $0 === item }) {
			let remaining = current.filter { $0 !== item }
			owner.navigationItem.leftBarButtonItems = remaining.isEmpty ? nil : remaining
		}
		owner = nil
		attachment = nil
		action = nil
		item = nil
	}
}

@MainActor
enum FullScreenSwipeBackPolicy {
	static var isEnabled: Bool {
		PlayerPlaybackPreferences.fullScreenSwipeBackEnabled
	}

	static func isHorizontalPopVelocity(
		_ velocity: CGPoint,
		isRTL: Bool,
		minHorizontalRatio: CGFloat = 1.25
	) -> Bool {
		let inward = isRTL ? -velocity.x : velocity.x
		return inward > 0 && abs(velocity.x) > abs(velocity.y) * minHorizontalRatio
	}

	static func isScrollViewAtLeadingEdge(_ scrollView: UIScrollView, isRTL: Bool) -> Bool {
		let inset = scrollView.adjustedContentInset
		let minX = -inset.left
		let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
		if isRTL {
			return scrollView.contentOffset.x >= maxX - 1
		}
		return scrollView.contentOffset.x <= minX + 1
	}

	static func blocksTouch(on touchedView: UIView?, inside container: UIView) -> Bool {
		var cursor = touchedView
		while let current = cursor, current !== container {
			if current is UISlider
				|| current is UISwitch
				|| current is UISegmentedControl
				|| current is CompactSeekBar
				|| current is InlineSeekStripView
				|| current is PlayerSurfaceGestureView
				|| current is PlayerStageTouchView
				|| current is PlayerContainerView
				|| current is MiniPlayerCardView
				|| current is GIFTimelineTrimmer
				|| current is GIFCropStage {
				return true
			}
			if let webView = current as? WKWebView, webView.canGoBack {
				return true
			}
			if let nav = current.next as? UINavigationController,
			   nav.view === current,
			   nav.viewControllers.count > 1 {
				return true
			}
			cursor = current.superview
		}
		return false
	}

	static func allowsStart(
		pan: UIPanGestureRecognizer,
		in container: UIView,
		isRTL: Bool
	) -> Bool {
		guard isEnabled else { return false }
		let velocity = pan.velocity(in: container)
		guard isHorizontalPopVelocity(velocity, isRTL: isRTL) else { return false }
		let translation = pan.translation(in: container)
		let current = pan.location(in: container)
		let start = CGPoint(x: current.x - translation.x, y: current.y - translation.y)
		let hit = container.hitTest(start, with: nil)
		if blocksTouch(on: hit, inside: container) {
			return false
		}
		var cursor = hit
		while let currentView = cursor, currentView !== container {
			if let scroll = currentView as? UIScrollView,
			   scroll.isScrollEnabled,
			   scroll.contentSize.width > scroll.bounds.width + 1,
			   !isScrollViewAtLeadingEdge(scroll, isRTL: isRTL) {
				return false
			}
			cursor = currentView.superview
		}
		return true
	}
}

@MainActor
enum NativeShellPopGesture {
	static func attach(to navigation: UINavigationController) {
		NavigationPopGestureOwner.owner(for: navigation).adopt(probe: ObjectIdentifier(navigation))
	}

	static func reassertIfAttached(to navigation: UINavigationController) {
		guard let owner = NavigationPopGestureOwner.existingOwner(for: navigation),
			  owner.hasActiveProbes else { return }
		owner.adopt(probe: ObjectIdentifier(navigation))
	}

	static func detach(from navigation: UINavigationController) {
		NavigationPopGestureOwner.owner(for: navigation).relinquish(probe: ObjectIdentifier(navigation))
	}

	static func activeFullScreenPopGesture(for navigation: UINavigationController) -> UIPanGestureRecognizer? {
		NavigationPopGestureOwner.existingOwner(for: navigation)?.activeFullScreenPan
	}
}

@MainActor
private final class NavigationPopGestureOwner: NSObject, UIGestureRecognizerDelegate {
	private nonisolated(unsafe) static var associatedKey: UInt8 = 0
	private static var measuringPop = false

	private weak var navigation: UINavigationController?
	private weak var systemDelegate: (any UIGestureRecognizerDelegate)?
	private var hasAddedTarget = false
	private var activeProbes: Set<ObjectIdentifier> = []
	private var loggedCompetitors: Set<String> = []
	private let fullScreenPan = UIPanGestureRecognizer()
	private var hasInstalledFullScreenPan = false

	var hasActiveProbes: Bool { !activeProbes.isEmpty }

	var activeFullScreenPan: UIPanGestureRecognizer? {
		guard fullScreenPan.state == .began || fullScreenPan.state == .changed else { return nil }
		return fullScreenPan
	}

	init(navigation: UINavigationController) {
		self.navigation = navigation
		super.init()
		fullScreenPan.maximumNumberOfTouches = 1
		fullScreenPan.delegate = self
		fullScreenPan.addTarget(self, action: #selector(handleFullScreenPop(_:)))
	}

	static func existingOwner(for navigation: UINavigationController) -> NavigationPopGestureOwner? {
		objc_getAssociatedObject(navigation, &associatedKey) as? NavigationPopGestureOwner
	}

	static func owner(for navigation: UINavigationController) -> NavigationPopGestureOwner {
		if let existing = existingOwner(for: navigation) {
			return existing
		}
		let owner = NavigationPopGestureOwner(navigation: navigation)
		objc_setAssociatedObject(navigation, &associatedKey, owner, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
		return owner
	}

	func adopt(probe: ObjectIdentifier) {
		activeProbes.insert(probe)
		guard let navigation, let pop = navigation.interactivePopGestureRecognizer else {
			PlayerLog.log("[PopGesture] adopt: navigation has NO interactivePopGestureRecognizer")
			return
		}

		if !hasInstalledFullScreenPan, let view = pop.view ?? navigation.viewIfLoaded {
			view.addGestureRecognizer(fullScreenPan)
			hasInstalledFullScreenPan = true
		}

		if systemDelegate == nil, let existing = pop.delegate, !(existing is NavigationPopGestureOwner) {
			systemDelegate = existing
		}

		let isInitialAdopt = !hasAddedTarget
		if !hasAddedTarget {
			pop.addTarget(self, action: #selector(popStateChanged(_:)))
			hasAddedTarget = true
			PlayerLog.log(
				"[PopGesture] adopt: stack=\(navigation.viewControllers.count) " +
					"recognizer=\(type(of: pop)) enabled=\(pop.isEnabled) " +
					"delegate=\(pop.delegate.map { String(describing: type(of: $0)) } ?? "nil")"
			)
		}

		let delegateDrifted = pop.delegate !== self
		let wasDisabled = !pop.isEnabled
		if delegateDrifted { pop.delegate = self }
		if wasDisabled { pop.isEnabled = true }

		if !isInitialAdopt, delegateDrifted || wasDisabled {
			PlayerLog.log(
				"[PopGesture] re-asserted — delegate drifted: \(delegateDrifted), " +
					"was disabled: \(wasDisabled)"
			)
		}
	}

	func relinquish(probe: ObjectIdentifier) {
		activeProbes.remove(probe)
		guard activeProbes.isEmpty,
			  let navigation,
			  let pop = navigation.interactivePopGestureRecognizer else { return }
		if hasAddedTarget {
			pop.removeTarget(self, action: #selector(popStateChanged(_:)))
			hasAddedTarget = false
		}
		if hasInstalledFullScreenPan {
			fullScreenPan.view?.removeGestureRecognizer(fullScreenPan)
			hasInstalledFullScreenPan = false
		}
		if pop.delegate === self {
			pop.delegate = systemDelegate
			PlayerLog.log("[PopGesture] relinquished — restored system delegate")
		}
	}

	private var isNativeShell: Bool {
		guard let navigation else { return false }
		return activeProbes.contains(ObjectIdentifier(navigation))
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
		guard isNativeShell else { return gestureRecognizer !== fullScreenPan }
		guard let navigation else { return false }
		guard navigation.topViewController?.preferredTransition == nil else { return false }
		guard navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil else { return false }
		if gestureRecognizer === fullScreenPan {
			guard FullScreenSwipeBackPolicy.isEnabled, let view = navigation.viewIfLoaded else { return false }
			return !FullScreenSwipeBackPolicy.blocksTouch(on: touch.view, inside: view)
		}
		return true
	}

	func gestureRecognizer(
		_ gestureRecognizer: UIGestureRecognizer,
		shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
	) -> Bool {
		guard gestureRecognizer === fullScreenPan, let navigation else { return false }
		if otherGestureRecognizer === navigation.interactivePopGestureRecognizer {
			return true
		}
		if #available(iOS 26.0, *), otherGestureRecognizer === navigation.interactiveContentPopGestureRecognizer {
			return true
		}
		return false
	}

	func gestureRecognizer(
		_ gestureRecognizer: UIGestureRecognizer,
		shouldBeRequiredToFailBy other: UIGestureRecognizer
	) -> Bool {
		guard let navigation,
			  navigation.viewControllers.count > 1,
			  navigation.topViewController?.preferredTransition == nil,
			  navigation.transitionCoordinator == nil else {
			return false
		}
		if gestureRecognizer === fullScreenPan {
			guard FullScreenSwipeBackPolicy.isEnabled else { return false }
			if other === navigation.interactivePopGestureRecognizer { return false }
			if let otherView = other.view, let navView = navigation.viewIfLoaded,
			   otherView !== navView, otherView.isDescendant(of: navView),
			   otherView is UIScrollView {
				return true
			}
			return false
		}
		// Only the inner stack may claim priority; reciprocal failure requirements conflict.
		if let edge = gestureRecognizer as? UIScreenEdgePanGestureRecognizer,
		   let nested = other as? UIScreenEdgePanGestureRecognizer,
		   !edge.edges.intersection(nested.edges).isEmpty,
		   let outerView = edge.view, let innerView = nested.view,
		   innerView !== outerView, innerView.isDescendant(of: outerView),
		   isNativeShell || (nested.delegate as? NavigationPopGestureOwner)?.isNativeShell == true {
			return false
		}
		let name = String(describing: type(of: other))
		if loggedCompetitors.insert(name).inserted {
			PlayerLog.log("[PopGesture] competitor defers to the edge pan: \(name)")
		}
		return true
	}

	@objc private func handleFullScreenPop(_ sender: UIPanGestureRecognizer) {
		guard sender.state == .began,
			  let navigation,
			  navigation.viewControllers.count > 1,
			  navigation.transitionCoordinator == nil,
			  navigation.topViewController?.preferredTransition == nil else {
			return
		}
		_ = navigation.popViewController(animated: true)
	}

	@objc private func popStateChanged(_ recognizer: UIGestureRecognizer) {
		guard recognizer.state == .began, let navigation else { return }
		guard let transition = navigation.transitionCoordinator else {
			if PlayerLog.isCapturing {
				PlayerLog.log("[PopGesture] began with no transition coordinator — not measured")
			}
			return
		}
		guard PlayerLog.isCapturing, !Self.measuringPop else { return }
		Self.measuringPop = true
		PlayerLog.log("[PopGesture] interactive pop began")
		transition.notifyWhenInteractionChanges { context in
			PlayerLog.log(
				"[PopGesture] finger lifted — \(context.isCancelled ? "cancelling" : "completing")"
			)
		}
		transition.animate(alongsideTransition: nil) { _ in
			Self.measuringPop = false
		}
	}

	func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard let navigation else {
			PlayerLog.log("[PopGesture] shouldBegin: refused — no navigation controller held")
			return false
		}
		guard navigation.viewControllers.count > 1 else {
			PlayerLog.log(
				"[PopGesture] shouldBegin: refused — stack depth " +
					"\(navigation.viewControllers.count), nothing beneath"
			)
			return false
		}
		guard navigation.topViewController?.preferredTransition == nil else {
			PlayerLog.log("[PopGesture] shouldBegin: deferred to preferredTransition")
			return false
		}
		guard navigation.transitionCoordinator == nil else {
			PlayerLog.log("[PopGesture] shouldBegin: refused — a transition is still running")
			return false
		}
		if gestureRecognizer === fullScreenPan {
			guard let view = navigation.viewIfLoaded else { return false }
			let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
			return FullScreenSwipeBackPolicy.allowsStart(pan: fullScreenPan, in: view, isRTL: isRTL)
		}
		PlayerLog.log("[PopGesture] shouldBegin: admitted")
		return true
	}
}

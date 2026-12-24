import Observation
import UIKit

@MainActor
@Observable
final class PortraitCommentsDrawerController {
	private(set) var isPresented: Bool = false
	private(set) var isExpanded: Bool = false
	@ObservationIgnored var allowsInteractiveDismissal: Bool = true {
		didSet { host?.updateScrimAccessibility() }
	}
	@ObservationIgnored fileprivate weak var host: PortraitCommentsDrawerViewController?

	func setExpanded(_ expanded: Bool, animated: Bool = true) {
		isExpanded = expanded
		host?.setExpanded(expanded, animated: animated)
	}

	fileprivate func syncExpandedFromHost(_ expanded: Bool) {
		if isExpanded != expanded {
			isExpanded = expanded
		}
	}

	fileprivate func syncPresentedFromHost(_ presented: Bool) {
		if isPresented != presented {
			isPresented = presented
		}
	}

	func dismiss() {
		host?.requestDismiss()
	}
}

@MainActor
final class PortraitCommentsDrawerViewController: CommentDrawerHostBase {
	static let compactHeightFraction: CGFloat = 0.70
	private static let expandedHeightFraction: CGFloat = 0.92
	private static let cornerRadius: CGFloat = 24
	private static let maxScrimAlpha: CGFloat = 0.36
	private static let headerDragZoneHeight: CGFloat = 68

	private var props: PortraitCommentsDrawerConfiguration?
	private var mountedContentKey: Int?
	private var needsContentUpdate = false

	private let scrimView: UIButton = {
		let view = UIButton(type: .custom)
		view.backgroundColor = .black
		view.alpha = 0
		view.isHidden = true
		view.isAccessibilityElement = true
		view.accessibilityLabel = String(localized: "Close comments")
		view.accessibilityTraits = .button
		view.translatesAutoresizingMaskIntoConstraints = false
		return view
	}()

	private let drawerContainer: UIView = {
		let view = UIView()
		view.backgroundColor = .systemBackground
		view.layer.cornerRadius = cornerRadius
		view.layer.cornerCurve = .continuous
		view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
		view.clipsToBounds = true
		view.isHidden = true
		view.translatesAutoresizingMaskIntoConstraints = false
		return view
	}()

	private let grabberView: UIView = {
		let view = UIView()
		view.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.55)
		view.layer.cornerRadius = 2.5
		view.layer.cornerCurve = .continuous
		view.isUserInteractionEnabled = false
		view.isAccessibilityElement = false
		view.translatesAutoresizingMaskIntoConstraints = false
		return view
	}()

	private var drawerTopConstraint: NSLayoutConstraint!
	private var drawerWidthConstraint: NSLayoutConstraint!

	private var lastPresented: Bool = false
	private var isExpanded = false
	private var dragStartedInHeader = false
	private weak var trackedScrollView: UIScrollView?
	private var lastLayoutSize: CGSize = .zero

	private var hiddenOffset: CGFloat {
		max(drawerContainer.bounds.height, view.bounds.height * 0.75, 480)
	}

	private func topInset(expanded: Bool) -> CGFloat {
		let h = max(view.bounds.height, WindowMetricsFallback.currentBounds.height)
		let safeTop = max(view.safeAreaInsets.top, AppWindowMetrics.safeAreaInsets.top)
		if expanded {
			return max(safeTop + 8, floor(h * (1 - Self.expandedHeightFraction)))
		}
		return floor(h * (1 - Self.compactHeightFraction))
	}

	private func targetDrawerWidth(for containerWidth: CGFloat) -> CGFloat {
		let isPadRegular = DeviceCapability.supportsPadFormSheetPresentation
			&& containerWidth >= 700
		if isPadRegular {
			return min(containerWidth - 48, 520)
		}
		return containerWidth
	}

	override func loadView() {
		view = CommentDrawerPassthroughView()
		view.backgroundColor = .clear

		view.addSubview(scrimView)
		view.addSubview(drawerContainer)
		drawerContainer.addSubview(grabberView)

		scrimView.addTarget(self, action: #selector(handleScrimTap), for: .touchUpInside)

		let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
		pan.delegate = self
		drawerContainer.addGestureRecognizer(pan)

		drawerTopConstraint = drawerContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 240)
		drawerWidthConstraint = drawerContainer.widthAnchor.constraint(equalToConstant: max(320, WindowMetricsFallback.currentBounds.width))

		NSLayoutConstraint.activate([
			scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			scrimView.topAnchor.constraint(equalTo: view.topAnchor),
			scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

			drawerTopConstraint,
			drawerContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			drawerContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			drawerWidthConstraint,

			grabberView.topAnchor.constraint(equalTo: drawerContainer.topAnchor, constant: 8),
			grabberView.centerXAnchor.constraint(equalTo: drawerContainer.centerXAnchor),
			grabberView.widthAnchor.constraint(equalToConstant: 36),
			grabberView.heightAnchor.constraint(equalToConstant: 5),
		])
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let size = view.bounds.size
		guard size.width > 1, size.height > 1 else { return }

		if size != lastLayoutSize {
			lastLayoutSize = size
			drawerWidthConstraint.constant = targetDrawerWidth(for: size.width)
			drawerTopConstraint.constant = topInset(expanded: isExpanded)
		}

		if !isShown, !isAnimating, !isDragging, props?.reducesMotion == false {
			drawerContainer.transform = CGAffineTransform(translationX: 0, y: hiddenOffset)
		}
	}

	func update(_ new: PortraitCommentsDrawerConfiguration, stack: CommentReplyStack?) {
		loadViewIfNeeded()
		self.stack = stack
		if let old = props?.drawerController, old !== new.drawerController, old.host === self {
			old.host = nil
		}
		props = new
		new.drawerController.host = self
		new.drawerController.allowsInteractiveDismissal = new.allowsInteractiveDismissal
		applyInterfaceStyle(new.interfaceStyle)

		// If the underlying video changed (e.g. vertical swipe or episode switch),
		// evict the stale hosted view so the new video gets a fresh comment drawer.
		if let mountedKey = mountedContentKey, mountedKey != new.contentKey {
			evictHost()
		}

		let wasPresented = lastPresented
		lastPresented = new.isPresented

		if new.isPresented && !wasPresented {
			present()
		} else if !new.isPresented && wasPresented {
			dismissDrawer(notifyBinding: false)
		} else if new.isPresented {
			if mountHostIfNeeded(new) {
				view.layoutIfNeeded()
			} else {
				needsContentUpdate = true
				flushContentIfReady()
			}
		}
	}

	private func flushContentIfReady() {
		guard needsContentUpdate, isShown, !isAnimating, !isDragging,
			  let props, let host, let stack, mountedContentKey == props.contentKey else { return }
		needsContentUpdate = false
		host.apply(stack)
	}

	private func finishSettling() {
		isAnimating = false
		flushContentIfReady()
	}

	func teardown() {
		transitionToken &+= 1
		if props?.drawerController.host === self { props?.drawerController.host = nil }
		props = nil
		stack = nil
		trackedScrollView = nil
		isShown = false
		lastPresented = false
		isAnimating = false
		isDragging = false
		drawerContainer.isHidden = true
		scrimView.isHidden = true
		evictHost()
	}

	func requestDismiss() {
		dismissDrawer(notifyBinding: true)
	}

	func setExpanded(_ expanded: Bool, animated: Bool) {
		guard isShown else {
			isExpanded = expanded
			props?.drawerController.syncExpandedFromHost(expanded)
			return
		}
		guard isExpanded != expanded else { return }
		isExpanded = expanded
		props?.drawerController.syncExpandedFromHost(expanded)

		transitionToken &+= 1
		let token = transitionToken
		isAnimating = true
		drawerTopConstraint.constant = topInset(expanded: expanded)
		let changes = {
			self.drawerContainer.transform = .identity
			self.drawerContainer.alpha = 1
			self.scrimView.alpha = Self.maxScrimAlpha
			self.view.layoutIfNeeded()
		}
		let reduces = props?.reducesMotion ?? UIAccessibility.isReduceMotionEnabled
		if animated && !reduces {
			UIView.animate(
				springDuration: 0.32,
				bounce: 0.04,
				initialSpringVelocity: 0,
				delay: 0,
				options: [.beginFromCurrentState, .allowUserInteraction],
				animations: changes
			) { [weak self] _ in
				guard let self, self.transitionToken == token else { return }
				self.finishSettling()
			}
		} else {
			changes()
			finishSettling()
		}
	}

	// MARK: - Host Lifecycle

	private func applyInterfaceStyle(_ style: UIUserInterfaceStyle) {
		if drawerContainer.overrideUserInterfaceStyle != style {
			drawerContainer.overrideUserInterfaceStyle = style
		}
		if let host, host.overrideUserInterfaceStyle != style {
			host.overrideUserInterfaceStyle = style
		}
	}

	@discardableResult
	private func mountHostIfNeeded(_ props: PortraitCommentsDrawerConfiguration) -> Bool {
		guard host == nil, let stack else { return false }
		mountReplyHost(
			stack,
			in: drawerContainer,
			below: grabberView,
			backgroundColor: .systemBackground,
			interfaceStyle: props.interfaceStyle
		)
		mountedContentKey = props.contentKey
		applyInterfaceStyle(props.interfaceStyle)
		return true
	}

	private func evictHost() {
		needsContentUpdate = false
		evictReplyHost()
		mountedContentKey = nil
	}

	// MARK: - Presentation & Dismissal

	private func present() {
		guard let props else { return }
		needsContentUpdate = false
		transitionToken &+= 1
		let token = transitionToken
		let reduces = props.reducesMotion

		isExpanded = false
		props.drawerController.syncExpandedFromHost(false)
		props.drawerController.syncPresentedFromHost(true)
		drawerWidthConstraint.constant = targetDrawerWidth(for: max(view.bounds.width, WindowMetricsFallback.currentBounds.width))
		drawerTopConstraint.constant = topInset(expanded: false)

		if host?.needsReplacement == true { evictHost() }
		let mountedNow = mountHostIfNeeded(props)
		if !mountedNow, let stack {
			host?.apply(stack)
		}

		isDragging = false
		isShown = true
		isAnimating = true
		scrimView.isHidden = false
		scrimView.isUserInteractionEnabled = true
		drawerContainer.isHidden = false
		drawerContainer.isUserInteractionEnabled = true

		drawerContainer.transform = reduces ? .identity : CGAffineTransform(translationX: 0, y: hiddenOffset)
		drawerContainer.alpha = reduces ? 0 : 1
		scrimView.alpha = 0
		if mountedNow { view.layoutIfNeeded() }

		let startAnimation: @MainActor @Sendable () -> Void = { [weak self] in
			guard let self, self.transitionToken == token, self.isShown else { return }
			self.animateDrawer(
				reduces: reduces,
				transform: .identity,
				alpha: 1,
				scrimAlpha: Self.maxScrimAlpha,
				initialVelocity: 0,
				token: token
			) { [weak self] in
				self?.finishSettling()
			}
		}

		if mountedNow {
			DispatchQueue.main.async {
				MainActor.assumeIsolated { startAnimation() }
			}
		} else {
			startAnimation()
		}
	}

	private func dismissDrawer(notifyBinding: Bool, initialVelocity: CGFloat = 0) {
		guard isShown else { return }
		needsContentUpdate = false
		trackedScrollView = nil
		drawerContainer.window?.endEditing(true)
		transitionToken &+= 1
		let token = transitionToken
		let reduces = props?.reducesMotion ?? UIAccessibility.isReduceMotionEnabled

		isDragging = false
		isShown = false
		isAnimating = true
		host?.drawerWillClose()
		props?.drawerController.syncPresentedFromHost(false)
		scrimView.isUserInteractionEnabled = false
		drawerContainer.isUserInteractionEnabled = false

		if notifyBinding {
			lastPresented = false
			props?.onRequestBindingDismiss()
		}

		let offscreenY = hiddenOffset
		animateDrawer(
			reduces: reduces,
			transform: CGAffineTransform(translationX: 0, y: offscreenY),
			alpha: 0,
			scrimAlpha: 0,
			initialVelocity: initialVelocity,
			token: token
		) { [weak self] in
			guard let self, !self.isShown else { return }
			self.isAnimating = false
			self.isExpanded = false
			self.props?.drawerController.syncExpandedFromHost(false)
			self.scrimView.isHidden = true
			self.scrimView.alpha = 0
			self.drawerContainer.isHidden = true
			self.drawerContainer.alpha = 1
			self.drawerContainer.transform = CGAffineTransform(translationX: 0, y: self.hiddenOffset)
			self.drawerTopConstraint.constant = self.topInset(expanded: false)
			if self.host?.needsReplacement == true {
				self.evictHost()
			} else if let page = self.host?.topViewController as? CommentFeedPageController {
				page.applyComposer(nil, style: .unspecified)
			}
			self.props?.onDismissed()
		}
	}

	private func animateDrawer(
		reduces: Bool,
		transform: CGAffineTransform,
		alpha: CGFloat,
		scrimAlpha: CGFloat,
		initialVelocity: CGFloat,
		token: UInt64,
		completion: @escaping @MainActor () -> Void
	) {
		animateDrawerTransition(
			reduces: reduces,
			bounce: 0.04,
			initialVelocity: initialVelocity,
			token: token,
			animations: {
				if reduces {
					self.drawerContainer.alpha = alpha
				} else {
					self.drawerContainer.transform = transform
				}
				self.scrimView.alpha = scrimAlpha
			},
			completion: completion
		)
	}

	// MARK: - Gestures

	fileprivate func updateScrimAccessibility() {
		scrimView.isAccessibilityElement = props?.drawerController.allowsInteractiveDismissal == true
	}

	@objc private func handleScrimTap() {
		guard props?.drawerController.allowsInteractiveDismissal == true else { return }
		dismissDrawer(notifyBinding: true)
	}

	private func findScrollView(under point: CGPoint, in root: UIView) -> UIScrollView? {
		guard let hit = root.hitTest(point, with: nil) else { return nil }
		var current: UIView? = hit
		while let view = current, view !== drawerContainer {
			if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled {
				return scrollView
			}
			current = view.superview
		}
		return nil
	}

	func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
			  isShown,
			  props?.reducesMotion == false else { return false }

		let velocity = pan.velocity(in: drawerContainer)
		guard abs(velocity.y) > abs(velocity.x) else { return false }

		let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
		let location = pan.location(in: drawerContainer)
		let inHeader = location.y <= Self.headerDragZoneHeight
		if inHeader {
			dragStartedInHeader = true
			trackedScrollView = nil
			// Allow dragging down only when interactive dismissal is allowed or collapsing from expanded detent,
			// and allow dragging up when in compact detent.
			if velocity.y > 0 {
				return allowsDismiss || isExpanded
			}
			return !isExpanded
		}

		// Outside header: only drag downward when the inner scroll view is at top.
		guard velocity.y > 0, allowsDismiss else { return false }

		let scrollView = findScrollView(under: location, in: drawerContainer)
		if let scrollView {
			let atTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1.5
			guard atTop else { return false }
			dragStartedInHeader = false
			trackedScrollView = scrollView
			return true
		}
		dragStartedInHeader = false
		trackedScrollView = nil
		return true
	}

	func gestureRecognizer(
		_ gestureRecognizer: UIGestureRecognizer,
		shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
	) -> Bool {
		if other.view is UIScrollView {
			return true
		}
		return false
	}

	@objc private func handlePan(_ pan: UIPanGestureRecognizer) {
		switch pan.state {
		case .began:
			transitionToken &+= 1
			isAnimating = false
			isDragging = true
			drawerContainer.layer.removeAllAnimations()
			scrimView.layer.removeAllAnimations()
			if let sv = trackedScrollView {
				sv.panGestureRecognizer.isEnabled = false
				sv.panGestureRecognizer.isEnabled = true
			}

		case .changed:
			guard isDragging else { return }
			let rawY = pan.translation(in: view).y
			let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
			if rawY >= 0 {
				drawerContainer.transform = CGAffineTransform(translationX: 0, y: rawY)
				if allowsDismiss {
					let progress = min(1, rawY / max(hiddenOffset * 0.65, 220))
					scrimView.alpha = Self.maxScrimAlpha * (1 - progress)
				} else {
					scrimView.alpha = Self.maxScrimAlpha
				}
			} else if !isExpanded && dragStartedInHeader {
				let maxLift = max(0, topInset(expanded: false) - topInset(expanded: true))
				let lift = min(maxLift, -rawY * 0.65)
				drawerContainer.transform = CGAffineTransform(translationX: 0, y: -lift)
				scrimView.alpha = Self.maxScrimAlpha
			} else {
				let dampened = -pow(-rawY, 0.72)
				drawerContainer.transform = CGAffineTransform(translationX: 0, y: dampened)
			}

		case .ended, .cancelled, .failed:
			guard isDragging else { return }
			let rawY = pan.translation(in: view).y
			let velocityY = pan.velocity(in: view).y
			let allowsDismiss = props?.drawerController.allowsInteractiveDismissal ?? true
			isDragging = false
			trackedScrollView = nil

			if pan.state == .ended {
				if !isExpanded && dragStartedInHeader && (rawY < -52 || velocityY < -520) {
					setExpanded(true, animated: true)
					return
				}

				// From the expanded detent a fast or deep drag dismisses when allowed; otherwise it snaps back to compact.
				if isExpanded && (rawY > 60 || velocityY > 520) {
					if allowsDismiss && (rawY > 220 || velocityY > 1150) {
						dismissDrawer(notifyBinding: true, initialVelocity: min(4, max(0, velocityY / 500)))
					} else {
						setExpanded(false, animated: true)
					}
					return
				}

				if !isExpanded && allowsDismiss && (rawY > 88 || velocityY > 620) {
					dismissDrawer(notifyBinding: true, initialVelocity: min(4, max(0, velocityY / 500)))
					return
				}
			}

			transitionToken &+= 1
			let token = transitionToken
			isAnimating = true
			animateDrawer(
				reduces: false,
				transform: .identity,
				alpha: 1,
				scrimAlpha: Self.maxScrimAlpha,
				initialVelocity: 0,
				token: token
			) { [weak self] in
				self?.finishSettling()
			}

		default:
			break
		}
	}
}

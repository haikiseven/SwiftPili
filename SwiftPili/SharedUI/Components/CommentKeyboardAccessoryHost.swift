import QuartzCore
import UIKit

enum CommentKeyboardAccessoryPolicy {
	static let horizontalMargin: CGFloat = AppSpacing.l
	static let keyboardBottomGap: CGFloat = 8
	static let topSafeGap: CGFloat = 8
	static let fallbackAnimationDuration: TimeInterval = 0.25
	static let hardwareKeyboardRevealDelayNs: UInt64 = 450_000_000
	static let modalResumeHideGraceSeconds: CFTimeInterval = 1.0
	static let minimumColumnWidth: CGFloat = 120
	static let minimumKeyboardRiseDelta: CGFloat = 40
	static let minimumPanelClearanceFromTop: CGFloat = 120

	static func animationOptions(fromCurveRawValue rawValue: Int?) -> UIView.AnimationOptions {
		let curve = rawValue ?? 7
		return [
			UIView.AnimationOptions(rawValue: UInt(max(0, curve)) << 16),
			.beginFromCurrentState,
			.allowUserInteraction,
		]
	}

	static func resolvedDuration(_ rawDuration: Double?) -> TimeInterval {
		guard let rawDuration, rawDuration.isFinite, rawDuration > 0 else {
			return fallbackAnimationDuration
		}
		return rawDuration
	}

	static func resolvedHorizontalSpan(
		anchorFrameInHost: CGRect,
		hostBounds: CGRect
	) -> (leading: CGFloat, width: CGFloat) {
		let clipped = anchorFrameInHost.intersection(hostBounds)
		guard !clipped.isNull, clipped.width >= minimumColumnWidth else {
			return (0, hostBounds.width)
		}
		return (clipped.minX, clipped.width)
	}

	static func resolvedKeyboardOverlap(
		endFrameInWindow: CGRect,
		windowBounds: CGRect,
		containerTopSafeArea: CGFloat
	) -> CGFloat? {
		guard !endFrameInWindow.isNull,
			  !endFrameInWindow.isEmpty,
			  endFrameInWindow.width > 1,
			  endFrameInWindow.height > 1,
			  windowBounds.width > 1,
			  windowBounds.height > 1 else {
			return nil
		}

		let visibleInWindow = endFrameInWindow.intersection(windowBounds)
		if visibleInWindow.isNull || visibleInWindow.height < 1 {
			return 0
		}

		// Floating/undocked iPad keyboard does not touch the bottom edge of the window.
		let isDockedToWindowBottom = visibleInWindow.maxY >= windowBounds.maxY - 24
			&& visibleInWindow.width >= windowBounds.width * 0.6
		guard isDockedToWindowBottom else {
			return 0
		}

		let maxAllowed = max(0, windowBounds.height - containerTopSafeArea - minimumPanelClearanceFromTop)
		return min(visibleInWindow.height, maxAllowed)
	}
}

/// Keyboard dock slot shared by the composer and emote panels, hosted in `CommentComposerOverlayController`.
@MainActor
final class CommentComposerDockSlot {
	weak var panel: CommentComposerPanelView?
	fileprivate weak var coordinator: CommentKeyboardAccessoryPresenter.AnchorView?

	private weak var measuredWindow: UIWindow?
	private var portraitKeyboardHeight: CGFloat?
	private var landscapeKeyboardHeight: CGFloat?

	var onKeyboardWillHide: (() -> Void)?

	// The overlay can detach while the system picker owns the keyboard.
	private(set) var isPresentingModalPicker = false

	var isShowingEmotePanel: Bool {
		if case .emote = coordinator?.overlayController?.mode { return true }
		return false
	}

	var modalPresenter: UIViewController? {
		coordinator?.overlayController
	}

	func attach(_ panel: CommentComposerPanelView) {
		guard self.panel !== panel else { return }
		self.panel = panel
		coordinator?.syncPanel(panel)
	}

	func detach(_ panel: CommentComposerPanelView) {
		guard self.panel === panel else { return }
		coordinator?.detachPanel(panel)
		self.panel = nil
	}

	func beginModalPicker() {
		isPresentingModalPicker = true
		coordinator?.overlayController?.beginModalPicker()
	}

	func endModalPicker(resumeKeyboard: Bool = true) {
		isPresentingModalPicker = false
		coordinator?.overlayController?.endModalPicker(resumeKeyboard: resumeKeyboard)
	}

	func showEmotePanel(_ emoteView: CommentEmotePanelView) {
		coordinator?.overlayController?.showEmotePanel(emoteView)
	}

	func beginReturningFromEmoteToKeyboard() {
		coordinator?.overlayController?.beginReturningFromEmoteToKeyboard()
	}

	func hideEmotePanel(animated: Bool) {
		coordinator?.overlayController?.hideEmotePanel(animated: animated)
	}

	func preferredEmoteKeyboardHeight(for window: UIWindow?) -> CGFloat {
		let isLandscape = (window?.bounds.width ?? 0) > (window?.bounds.height ?? 1)
		if let window, measuredWindow === window {
			let recorded = isLandscape ? landscapeKeyboardHeight : portraitKeyboardHeight
			if let recorded, recorded <= window.bounds.height * 0.65 { return recorded }
		}
		return isLandscape ? 216 : 292
	}

	func recordKeyboardHeight(_ height: CGFloat, in window: UIWindow) {
		guard height >= 140, height <= window.bounds.height * 0.65 else { return }
		if measuredWindow !== window {
			measuredWindow = window
			landscapeKeyboardHeight = nil
			portraitKeyboardHeight = nil
		}
		if window.bounds.width > window.bounds.height {
			landscapeKeyboardHeight = height
		} else {
			portraitKeyboardHeight = height
		}
	}
}

enum CommentKeyboardAccessoryPresenter {
	@MainActor
	final class AnchorView: UIView {
		let dockSlot: CommentComposerDockSlot
		private(set) var overlayController: CommentComposerOverlayController?

		var backdropColor: UIColor?
		var preferredInterfaceStyle: UIUserInterfaceStyle = .unspecified
		private var isPresented = false
		private var currentMaxWidth: CGFloat = ReadableWidth.feed
		private var pendingPresentRetry = false

		init(dockSlot: CommentComposerDockSlot) {
			self.dockSlot = dockSlot
			super.init(frame: .zero)
			isUserInteractionEnabled = false
			accessibilityElementsHidden = true
			dockSlot.coordinator = self
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			if window == nil {
				let keepsActivePicker = overlayController?.mode == .modalPicker
					&& overlayController?.presentedViewController != nil
				if !keepsActivePicker {
					let wasPresented = isPresented
					isPresented = false
					dismissOverlay(animated: false, force: true)
					if wasPresented {
						dockSlot.onKeyboardWillHide?()
					}
				}
			} else {
				dockSlot.coordinator = self
				if isPresented {
					presentOverlayIfNeeded()
				}
			}
		}

		override func layoutSubviews() {
			super.layoutSubviews()
			syncColumnGeometry()
		}

		func update(isPresented: Bool, maxWidth: CGFloat) {
			dockSlot.coordinator = self
			let wasPresented = self.isPresented
			self.isPresented = isPresented
			self.currentMaxWidth = maxWidth.isFinite ? maxWidth : ReadableWidth.feed
			overlayController?.updateMaxWidth(currentMaxWidth)
			overlayController?.setKeyboardBackdropColor(backdropColor)
			overlayController?.overrideUserInterfaceStyle = preferredInterfaceStyle

			if isPresented {
				syncColumnGeometry()
				if !wasPresented || overlayController?.isMountedInHost != true {
					presentOverlayIfNeeded()
				}
			} else if wasPresented {
				dismissOverlay(animated: true)
			}
		}

		func syncPanel(_ panel: CommentComposerPanelView) {
			overlayController?.mountPanel(panel)
			if isPresented, overlayController?.mode == .hidden {
				overlayController?.prepareForKeyboardPresentation()
			}
		}

		func detachPanel(_ panel: CommentComposerPanelView) {
			overlayController?.unmountPanel(panel)
		}

		func forceDismissFromScrim() {
			isPresented = false
			dismissOverlay(animated: false, force: true)
		}

		func tearDown() {
			isPresented = false
			if dockSlot.coordinator === self {
				dockSlot.coordinator = nil
			}
			dismissOverlay(animated: false, force: true)
		}

		private func presentOverlayIfNeeded() {
			guard isPresented, window != nil else { return }
			let controller = overlayController ?? makeOverlayController()
			overlayController = controller
			controller.overrideUserInterfaceStyle = preferredInterfaceStyle
			controller.updateMaxWidth(currentMaxWidth)
			controller.setKeyboardBackdropColor(backdropColor)
			controller.setScrimInteractive(true)
			if let panel = dockSlot.panel {
				controller.mountPanel(panel)
			}

			guard let host = resolveOverlayHost() else {
				if !pendingPresentRetry {
					pendingPresentRetry = true
					DispatchQueue.main.async { [weak self] in
						MainActor.assumeIsolated {
							guard let self else { return }
							self.pendingPresentRetry = false
							self.presentOverlayIfNeeded()
						}
					}
				}
				return
			}

			if controller.parent !== host || controller.viewIfLoaded?.superview !== host.view {
				unmountOverlay(controller)
				host.addChild(controller)
				controller.view.frame = host.view.bounds
				controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				host.view.addSubview(controller.view)
				controller.didMove(toParent: host)
			} else {
				host.view.bringSubviewToFront(controller.view)
			}
			syncColumnGeometry()
			controller.prepareForKeyboardPresentation()
		}

		private func dismissOverlay(animated: Bool, force: Bool = false) {
			guard let controller = overlayController else { return }
			controller.dismissOverlay(animated: animated) { [weak self, weak controller] in
				guard let controller else { return }
				if !force {
					guard let self, self.overlayController === controller, !self.isPresented else {
						return
					}
				} else if let self, self.overlayController !== controller {
					return
				}
				self?.unmountOverlay(controller)
			}
		}

		private func unmountOverlay(_ controller: CommentComposerOverlayController) {
			if controller.presentedViewController != nil {
				controller.dismiss(animated: false)
			}
			guard controller.parent != nil || controller.viewIfLoaded?.superview != nil else { return }
			controller.willMove(toParent: nil)
			controller.viewIfLoaded?.removeFromSuperview()
			controller.removeFromParent()
		}

		private func makeOverlayController() -> CommentComposerOverlayController {
			CommentComposerOverlayController(dockSlot: dockSlot)
		}

		private func syncColumnGeometry() {
			guard let controller = overlayController,
				  let hostView = controller.viewIfLoaded?.superview ?? window,
				  hostView.bounds.width > 0 else { return }
			let span: (leading: CGFloat, width: CGFloat)
			if bounds.width > 0 {
				let rectInHost = convert(bounds, to: hostView)
				span = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
					anchorFrameInHost: rectInHost,
					hostBounds: hostView.bounds
				)
			} else {
				span = (0, hostView.bounds.width)
			}
			controller.updateColumnSpan(leading: span.leading, width: span.width)
		}

		/// Mount inside the enclosing route or sheet root VC instead of presenting a global
		/// `.overFullScreen` modal on `window.rootViewController`, so navigation pushes and
		/// edge-pop gestures stay unaffected and the overlay follows the route lifecycle.
		private func resolveOverlayHost() -> UIViewController? {
			var responder: UIResponder? = self
			var nearest: UIViewController?
			while let current = responder {
				if let vc = current as? UIViewController {
					nearest = vc
					break
				}
				responder = current.next
			}
			guard var host = nearest else { return nil }
			while let parent = host.parent {
				if parent is UITabBarController || parent is UISplitViewController {
					break
				}
				if let nav = parent as? UINavigationController, !(nav is CommentReplyNavigationController) {
					break
				}
				host = parent
			}
			guard host.viewIfLoaded?.window === window,
				  !host.isBeingDismissed else { return nil }
			return host
		}
	}
}

// MARK: - Dedicated Pure-UIKit Overlay Controller

/// `.overFullScreen` container for the dismiss scrim, the composer and emote panels and modal pickers.
@MainActor
final class CommentComposerOverlayController: UIViewController {
	enum Mode: Equatable {
		case hidden
		case awaitingKeyboard
		case keyboard(height: CGFloat)
		case emote(height: CGFloat)
		case returningToKeyboard(previousEmoteHeight: CGFloat)
		case modalPicker
	}

	private final class PassthroughColumnView: UIView {
		weak var panelView: UIView?
		weak var emoteView: UIView?

		override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
			for candidate in [panelView, emoteView] {
				guard let target = candidate,
					  !target.isHidden,
					  target.alpha > 0.01,
					  target.isUserInteractionEnabled else {
					continue
				}
				let converted = convert(point, to: target)
				if target.bounds.contains(converted), let hit = target.hitTest(converted, with: event) {
					return hit
				}
			}
			return nil
		}
	}

	let dockSlot: CommentComposerDockSlot
	private(set) var mode: Mode = .hidden
	var isMountedInHost: Bool { parent != nil && viewIfLoaded?.superview != nil }

	private let scrimView = UIView()
	private let columnContainer = PassthroughColumnView()
	/// Opaque strip behind the keyboard so translucent keyboard glass never shows the content beneath it.
	private let keyboardBackdrop = UIView()
	private var backdropHeightConstraint: NSLayoutConstraint!
	private var backdropColor: UIColor?

	private var columnLeadingConstraint: NSLayoutConstraint!
	private var columnWidthConstraint: NSLayoutConstraint!
	private var panelMaxWidthConstraint: NSLayoutConstraint?
	private var panelBottomConstraint: NSLayoutConstraint?
	private var emoteHeightConstraint: NSLayoutConstraint?
	private var emoteBottomConstraint: NSLayoutConstraint?

	private weak var mountedPanel: CommentComposerPanelView?
	private weak var mountedEmoteView: CommentEmotePanelView?

	private var currentMaxWidth: CGFloat = ReadableWidth.feed
	private var modalResumeGraceUntil: CFTimeInterval = 0
	private var lastKnownKeyboardEndFrameInScreen: CGRect?
	private var fallbackTask: Task<Void, Never>?
	private var transitionGeneration: UInt64 = 0
	private nonisolated(unsafe) var keyboardTokens: [NSObjectProtocol] = []

	private func resolvedStatusBarOwner() -> UIViewController? {
		var current = parent ?? presentingViewController
		while let next = current?.childForStatusBarStyle, next !== self {
			current = next
		}
		return current
	}

	override var preferredStatusBarStyle: UIStatusBarStyle {
		resolvedStatusBarOwner()?.preferredStatusBarStyle ?? .default
	}
	override var prefersStatusBarHidden: Bool {
		var current = parent ?? presentingViewController
		while let next = current?.childForStatusBarHidden, next !== self {
			current = next
		}
		return current?.prefersStatusBarHidden ?? false
	}
	override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
		(parent ?? presentingViewController)?.supportedInterfaceOrientations ?? .all
	}

	init(dockSlot: CommentComposerDockSlot) {
		self.dockSlot = dockSlot
		super.init(nibName: nil, bundle: nil)
		observeKeyboard()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	deinit {
		for token in keyboardTokens {
			NotificationCenter.default.removeObserver(token)
		}
		keyboardTokens.removeAll()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .clear
		view.keyboardLayoutGuide.followsUndockedKeyboard = traitCollection.userInterfaceIdiom == .pad

		scrimView.backgroundColor = .clear
		scrimView.translatesAutoresizingMaskIntoConstraints = false
		let tap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
		scrimView.addGestureRecognizer(tap)
		view.addSubview(scrimView)

		columnContainer.backgroundColor = .clear
		columnContainer.clipsToBounds = false
		columnContainer.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(columnContainer)

		keyboardBackdrop.isUserInteractionEnabled = false
		keyboardBackdrop.isHidden = true
		keyboardBackdrop.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.insertSubview(keyboardBackdrop, at: 0)
		backdropHeightConstraint = keyboardBackdrop.heightAnchor.constraint(equalToConstant: 0)
		NSLayoutConstraint.activate([
			keyboardBackdrop.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
			keyboardBackdrop.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
			keyboardBackdrop.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
			backdropHeightConstraint,
		])
		keyboardBackdrop.backgroundColor = backdropColor

		columnLeadingConstraint = columnContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor)
		columnWidthConstraint = columnContainer.widthAnchor.constraint(equalToConstant: max(view.bounds.width, 320))

		NSLayoutConstraint.activate([
			scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			scrimView.topAnchor.constraint(equalTo: view.topAnchor),
			scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

			columnLeadingConstraint,
			columnWidthConstraint,
			columnContainer.topAnchor.constraint(equalTo: view.topAnchor),
			columnContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if view.bounds.width > 0, columnLeadingConstraint.constant == 0,
		   abs(columnWidthConstraint.constant - view.bounds.width) > 0.5,
		   columnWidthConstraint.constant < CommentKeyboardAccessoryPolicy.minimumColumnWidth {
			columnWidthConstraint.constant = view.bounds.width
		}
		guard case .keyboard(height: 0) = mode, view.keyboardLayoutGuide.followsUndockedKeyboard,
			  let panelBottomConstraint else { return }
		let target = -(panelInset(dockedHeight: 0) + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
		if abs(panelBottomConstraint.constant - target) > 0.5 { panelBottomConstraint.constant = target }
	}

	func setKeyboardBackdropColor(_ color: UIColor?) {
		backdropColor = color
		guard isViewLoaded else { return }
		keyboardBackdrop.backgroundColor = color
		keyboardBackdrop.isHidden = color == nil || backdropHeightConstraint.constant < 1
	}

	private func setBackdropHeight(_ height: CGFloat) {
		guard isViewLoaded else { return }
		backdropHeightConstraint.constant = backdropColor == nil ? 0 : max(0, height)
		keyboardBackdrop.isHidden = backdropColor == nil || backdropHeightConstraint.constant < 1
	}

	func setScrimInteractive(_ interactive: Bool) {
		guard isViewLoaded else { return }
		view.isUserInteractionEnabled = interactive
		scrimView.isHidden = !interactive
		scrimView.isUserInteractionEnabled = interactive
	}

	@objc private func handleScrimTap() {
		guard mode != .modalPicker else { return }
		setScrimInteractive(false)
		if let mountedPanel {
			mountedPanel.requestCollapseFromOverlay()
		} else {
			dockSlot.onKeyboardWillHide?()
		}
		if mode != .hidden {
			dockSlot.coordinator?.forceDismissFromScrim()
		}
	}

	// MARK: - Geometry & Panel Mounting

	func updateColumnSpan(leading: CGFloat, width: CGFloat) {
		loadViewIfNeeded()
		if abs(columnLeadingConstraint.constant - leading) > 0.5 {
			columnLeadingConstraint.constant = leading
		}
		if width >= CommentKeyboardAccessoryPolicy.minimumColumnWidth,
		   abs(columnWidthConstraint.constant - width) > 0.5 {
			columnWidthConstraint.constant = width
		}
	}

	func updateMaxWidth(_ maxWidth: CGFloat) {
		currentMaxWidth = maxWidth.isFinite ? maxWidth : ReadableWidth.feed
		if let panelMaxWidthConstraint, abs(panelMaxWidthConstraint.constant - currentMaxWidth) > 0.5 {
			panelMaxWidthConstraint.constant = currentMaxWidth
		}
	}

	func mountPanel(_ panel: CommentComposerPanelView) {
		loadViewIfNeeded()
		if mountedPanel === panel, panel.superview === columnContainer {
			return
		}
		if let previous = mountedPanel, previous !== panel {
			unmountPanel(previous)
		}

		panel.removeFromSuperview()
		panel.translatesAutoresizingMaskIntoConstraints = false
		columnContainer.addSubview(panel)

		let margin = CommentKeyboardAccessoryPolicy.horizontalMargin
		let widthPreferred = panel.widthAnchor.constraint(
			equalTo: columnContainer.widthAnchor,
			constant: -margin * 2
		)
		widthPreferred.priority = .defaultHigh
		let maxWidthConstraint = panel.widthAnchor.constraint(lessThanOrEqualToConstant: currentMaxWidth)
		let topLimit = panel.topAnchor.constraint(
			greaterThanOrEqualTo: columnContainer.safeAreaLayoutGuide.topAnchor,
			constant: CommentKeyboardAccessoryPolicy.topSafeGap
		)
		let bottomConstraint = panel.bottomAnchor.constraint(
			equalTo: columnContainer.bottomAnchor,
			constant: -(panelInset(dockedHeight: 0) + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
		)
		bottomConstraint.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			panel.centerXAnchor.constraint(equalTo: columnContainer.centerXAnchor),
			panel.leadingAnchor.constraint(greaterThanOrEqualTo: columnContainer.leadingAnchor, constant: margin),
			panel.trailingAnchor.constraint(lessThanOrEqualTo: columnContainer.trailingAnchor, constant: -margin),
			widthPreferred,
			maxWidthConstraint,
			topLimit,
			bottomConstraint,
		])

		columnContainer.panelView = panel
		panelMaxWidthConstraint = maxWidthConstraint
		panelBottomConstraint = bottomConstraint
		mountedPanel = panel
		panel.alpha = 0
		panel.isHidden = false
		panel.isUserInteractionEnabled = true
		view.layoutIfNeeded()
	}

	func unmountPanel(_ panel: CommentComposerPanelView) {
		guard mountedPanel === panel else { return }
		panel.endEditing(true)
		panel.removeFromSuperview()
		if columnContainer.panelView === panel {
			columnContainer.panelView = nil
		}
		mountedPanel = nil
		panelMaxWidthConstraint = nil
		panelBottomConstraint = nil
	}

	// MARK: - Presentation & Mode Transitions

	func prepareForKeyboardPresentation() {
		guard mode != .modalPicker, let panel = mountedPanel else { return }
		panel.layer.removeAllAnimations()
		if case .keyboard = mode {
			panel.fulfillFocusIfReady()
			return
		}
		if case .emote = mode { return }

		transitionGeneration &+= 1
		mode = .awaitingKeyboard
		panel.isHidden = false
		panel.isUserInteractionEnabled = true
		panel.alpha = 0
		panel.transform = .identity
		panel.fulfillFocusIfReady()

		if let window = view.window, window.isKeyWindow,
		   let cachedEndFrame = lastKnownKeyboardEndFrameInScreen {
			let endInWindow = window.convert(cachedEndFrame, from: window.screen.coordinateSpace)
			if let overlap = CommentKeyboardAccessoryPolicy.resolvedKeyboardOverlap(
				endFrameInWindow: endInWindow,
				windowBounds: window.bounds,
				containerTopSafeArea: view.safeAreaInsets.top
			), overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta {
				revealPanel(
					forKeyboardHeight: overlap,
					duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
					curve: 7
				)
				return
			}
		}

		scheduleFallback(delayNs: CommentKeyboardAccessoryPolicy.hardwareKeyboardRevealDelayNs) { [weak self] in
			guard let self, self.mode == .awaitingKeyboard else { return }
			self.revealPanel(
				forKeyboardHeight: 0,
				duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
				curve: 7
			)
		}
	}

	func dismissOverlay(animated: Bool, completion: @escaping @MainActor () -> Void) {
		cancelFallback()
		transitionGeneration &+= 1
		let generation = transitionGeneration
		mode = .hidden
		setScrimInteractive(false)
		mountedPanel?.endEditing(true)
		mountedPanel?.isUserInteractionEnabled = false
		mountedEmoteView?.isUserInteractionEnabled = false

		guard animated, !UIAccessibility.isReduceMotionEnabled, let panel = mountedPanel else {
			setBackdropHeight(0)
			keyboardBackdrop.transform = .identity
			mountedPanel?.alpha = 0
			mountedPanel?.isHidden = true
			mountedEmoteView?.alpha = 0
			mountedEmoteView?.isHidden = true
			completion()
			return
		}

		let emoteVisible = mountedEmoteView?.isHidden == false
		let backdropHeight = backdropHeightConstraint.constant
		UIView.animate(
			withDuration: 0.18,
			delay: 0,
			options: [.curveEaseIn, .beginFromCurrentState]
		) {
			panel.alpha = 0
			panel.transform = CGAffineTransform(translationX: 0, y: 8)
			if backdropHeight > 0 {
				self.keyboardBackdrop.transform = CGAffineTransform(translationX: 0, y: backdropHeight)
			}
			if emoteVisible {
				self.mountedEmoteView?.alpha = 0
			}
		} completion: { [weak self, weak panel] _ in
			MainActor.assumeIsolated {
				guard let self, self.mode == .hidden, self.transitionGeneration == generation else { return }
				panel?.transform = .identity
				panel?.isHidden = true
				self.keyboardBackdrop.transform = .identity
				self.setBackdropHeight(0)
				self.mountedEmoteView?.isHidden = true
				completion()
			}
		}
	}

	// MARK: - Modal Picker Suspension

	func beginModalPicker() {
		cancelFallback()
		transitionGeneration &+= 1
		mode = .modalPicker
		setBackdropHeight(0)
		mountedEmoteView?.alpha = 0
		mountedEmoteView?.isHidden = true
		guard let panel = mountedPanel else { return }
		panel.layer.removeAllAnimations()
		panel.isUserInteractionEnabled = false
		panel.alpha = 0
		panel.isHidden = true
	}

	func endModalPicker(resumeKeyboard: Bool = true) {
		cancelFallback()
		transitionGeneration &+= 1
		guard mode == .modalPicker else { return }
		mode = .hidden
		guard resumeKeyboard else { return }
		modalResumeGraceUntil = CACurrentMediaTime() + CommentKeyboardAccessoryPolicy.modalResumeHideGraceSeconds
		prepareForKeyboardPresentation()
	}

	// MARK: - Emote Panel Docking (0.0px Height Jump)

	func showEmotePanel(_ emoteView: CommentEmotePanelView) {
		loadViewIfNeeded()
		cancelFallback()

		let currentKeyboardHeight: CGFloat? = if case .keyboard(let h) = mode,
			h > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta {
			h
		} else {
			nil
		}

		let rawHeight = currentKeyboardHeight ?? dockSlot.preferredEmoteKeyboardHeight(for: view.window)
		let maxAllowed = max(
			216,
			view.bounds.height - view.safeAreaInsets.top - CommentKeyboardAccessoryPolicy.minimumPanelClearanceFromTop
		)
		let targetHeight = max(216, min(rawHeight, maxAllowed))
		transitionGeneration &+= 1
		mode = .emote(height: targetHeight)
		setBackdropHeight(targetHeight + view.safeAreaInsets.bottom)

		if mountedEmoteView !== emoteView || emoteView.superview !== columnContainer {
			mountedEmoteView?.removeFromSuperview()
			emoteView.removeFromSuperview()
			emoteView.translatesAutoresizingMaskIntoConstraints = false
			if let panel = mountedPanel, panel.superview === columnContainer {
				columnContainer.insertSubview(emoteView, belowSubview: panel)
			} else {
				columnContainer.addSubview(emoteView)
			}
			let hConstraint = emoteView.heightAnchor.constraint(equalToConstant: targetHeight)
			let bConstraint = emoteView.bottomAnchor.constraint(
				equalTo: columnContainer.bottomAnchor,
				constant: currentKeyboardHeight != nil ? 0 : targetHeight
			)
			NSLayoutConstraint.activate([
				emoteView.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
				emoteView.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
				hConstraint,
				bConstraint,
			])
			mountedEmoteView = emoteView
			emoteHeightConstraint = hConstraint
			emoteBottomConstraint = bConstraint
			columnContainer.emoteView = emoteView
		} else {
			emoteHeightConstraint?.constant = targetHeight
			if currentKeyboardHeight == nil {
				emoteBottomConstraint?.constant = targetHeight
			}
		}

		emoteView.isHidden = false
		emoteView.isUserInteractionEnabled = true
		mountedPanel?.alpha = 1
		mountedPanel?.isHidden = false
		mountedPanel?.isUserInteractionEnabled = true

		if currentKeyboardHeight != nil {
			emoteBottomConstraint?.constant = 0
			panelBottomConstraint?.constant = -(targetHeight + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
			view.layoutIfNeeded()
			if UIAccessibility.isReduceMotionEnabled {
				emoteView.alpha = 1
			} else {
				emoteView.alpha = 0
				UIView.animate(
					withDuration: 0.16,
					delay: 0.04,
					options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
				) {
					emoteView.alpha = 1
				}
			}
		} else {
			emoteView.alpha = 1
			view.layoutIfNeeded()
			emoteBottomConstraint?.constant = 0
			panelBottomConstraint?.constant = -(targetHeight + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
			let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: 7)
			UIView.animate(
				withDuration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
				delay: 0,
				options: options
			) {
				self.view.layoutIfNeeded()
			}
		}
	}

	func beginReturningFromEmoteToKeyboard() {
		guard case .emote(let prevHeight) = mode else { return }
		mode = .returningToKeyboard(previousEmoteHeight: prevHeight)
		guard let emoteView = mountedEmoteView else { return }
		emoteView.isUserInteractionEnabled = false

		if UIAccessibility.isReduceMotionEnabled {
			emoteView.alpha = 0
			emoteView.isHidden = true
		} else {
			UIView.animate(
				withDuration: 0.12,
				delay: 0,
				options: [.curveEaseOut, .beginFromCurrentState]
			) {
				emoteView.alpha = 0
			} completion: { [weak self, weak emoteView] _ in
				guard let self, case .emote = self.mode else {
					emoteView?.isHidden = true
					return
				}
			}
		}

		scheduleFallback(delayNs: CommentKeyboardAccessoryPolicy.hardwareKeyboardRevealDelayNs) { [weak self] in
			guard let self, case .returningToKeyboard = self.mode else { return }
			self.mode = .keyboard(height: 0)
			self.updateBottomOffset(
				forKeyboardHeight: 0,
				animated: true,
				duration: CommentKeyboardAccessoryPolicy.fallbackAnimationDuration,
				curve: 7
			)
		}
	}

	func hideEmotePanel(animated: Bool) {
		cancelFallback()
		if case .emote = mode { mode = .keyboard(height: 0) }
		if case .returningToKeyboard = mode { mode = .keyboard(height: 0) }
		guard let emoteView = mountedEmoteView, !emoteView.isHidden else { return }
		emoteView.isUserInteractionEnabled = false
		if animated, !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
				emoteView.alpha = 0
			} completion: { [weak self, weak emoteView] _ in
				guard let self, case .emote = self.mode else {
					emoteView?.isHidden = true
					return
				}
			}
		} else {
			emoteView.alpha = 0
			emoteView.isHidden = true
		}
	}

	// MARK: - Layout Helpers

	private func panelInset(dockedHeight: CGFloat) -> CGFloat {
		let safeBottom = view.safeAreaInsets.bottom
		let base: CGFloat
		if dockedHeight == 0, view.keyboardLayoutGuide.followsUndockedKeyboard,
		   let panel = mountedPanel {
			base = safeBottom + IPadKeyboardComposerLayout.bottomLift(
				keyboard: view.keyboardLayoutGuide.layoutFrame, safeBounds: view.safeAreaLayoutGuide.layoutFrame,
				composer: panel.convert(panel.bounds, to: view))
		} else {
			base = max(safeBottom, dockedHeight)
		}
		guard view.isDuoCoverDisplay else { return base }
		let bezelBottom = max(
			CommentKeyboardAccessoryPolicy.horizontalMargin,
			DuoCoverBezelGeometry.minimumBottomOffset(
				horizontalMargin: CommentKeyboardAccessoryPolicy.horizontalMargin,
				elementCornerRadius: AppRadius.panel
			)
		)
		return max(base, max(0, bezelBottom - CommentKeyboardAccessoryPolicy.keyboardBottomGap))
	}

	private func revealPanel(forKeyboardHeight height: CGFloat, duration: TimeInterval, curve: Int?) {
		guard let panel = mountedPanel, let panelBottomConstraint else { return }
		cancelFallback()
		transitionGeneration &+= 1
		mode = .keyboard(height: height)

		let inset = max(height, view.safeAreaInsets.bottom)
		panelBottomConstraint.constant = -(panelInset(dockedHeight: height) + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
		setBackdropHeight(inset)
		panel.isHidden = false
		panel.isUserInteractionEnabled = true
		view.layoutIfNeeded()

		if UIAccessibility.isReduceMotionEnabled {
			panel.transform = .identity
			panel.alpha = 1
			keyboardBackdrop.transform = .identity
			return
		}

		if !keyboardBackdrop.isHidden, inset > 0 {
			keyboardBackdrop.transform = CGAffineTransform(translationX: 0, y: inset)
			let backdropOptions = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curve)
			UIView.animate(withDuration: duration, delay: 0, options: backdropOptions) {
				self.keyboardBackdrop.transform = .identity
			}
		}

		panel.transform = CGAffineTransform(translationX: 0, y: 8)
		UIView.animate(
			withDuration: min(duration, 0.22),
			delay: 0,
			options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
		) {
			panel.alpha = 1
			panel.transform = .identity
		}
	}

	private func updateBottomOffset(
		forKeyboardHeight height: CGFloat,
		animated: Bool,
		duration: TimeInterval,
		curve: Int?
	) {
		guard let panelBottomConstraint else { return }
		let inset = max(height, view.safeAreaInsets.bottom)
		let target = -(panelInset(dockedHeight: height) + CommentKeyboardAccessoryPolicy.keyboardBottomGap)
		setBackdropHeight(inset)
		guard abs(panelBottomConstraint.constant - target) > 0.5 else { return }
		panelBottomConstraint.constant = target
		if animated, !UIAccessibility.isReduceMotionEnabled {
			let options = CommentKeyboardAccessoryPolicy.animationOptions(fromCurveRawValue: curve)
			UIView.animate(withDuration: duration, delay: 0, options: options) {
				self.view.layoutIfNeeded()
			}
		} else {
			view.layoutIfNeeded()
		}
	}

	private func scheduleFallback(delayNs: UInt64, action: @escaping @MainActor () -> Void) {
		fallbackTask?.cancel()
		fallbackTask = Task { @MainActor in
			try? await Task.sleep(nanoseconds: delayNs)
			guard !Task.isCancelled else { return }
			action()
		}
	}

	private func cancelFallback() {
		fallbackTask?.cancel()
		fallbackTask = nil
	}

	// MARK: - Keyboard Observation

	private func handleKeyboardFrame(screenEndFrame: CGRect?, duration: Double?, curve: Int?) {
		// Keyboard notifications are process-wide, including inactive scenes.
		guard let window = viewIfLoaded?.window, window.isKeyWindow,
			  mountedPanel?.textView.isFirstResponder == true,
			  let screenEndFrame,
			  mode != .hidden,
			  mode != .modalPicker else { return }
		if case .emote = mode { return }
		lastKnownKeyboardEndFrameInScreen = screenEndFrame

		let endInWindow = window.convert(screenEndFrame, from: window.screen.coordinateSpace)
		guard let windowOverlap = CommentKeyboardAccessoryPolicy.resolvedKeyboardOverlap(
			endFrameInWindow: endInWindow,
			windowBounds: window.bounds,
			containerTopSafeArea: view.safeAreaInsets.top
		) else { return }
		let hostFrameInWindow = view.convert(view.bounds, to: window)
		let bottomInsetFromWindow = max(0, window.bounds.maxY - hostFrameInWindow.maxY)
		let overlap = max(0, windowOverlap - bottomInsetFromWindow)

		if windowOverlap > 0 {
			dockSlot.recordKeyboardHeight(windowOverlap, in: window)
		}

		let resolvedDuration = CommentKeyboardAccessoryPolicy.resolvedDuration(duration)
		switch mode {
		case .awaitingKeyboard:
			guard overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta else {
				return
			}
			revealPanel(forKeyboardHeight: overlap, duration: resolvedDuration, curve: curve)

		case .returningToKeyboard(let prevHeight):
			guard overlap > view.safeAreaInsets.bottom + CommentKeyboardAccessoryPolicy.minimumKeyboardRiseDelta else {
				return
			}
			cancelFallback()
			mode = .keyboard(height: overlap)
			if abs(overlap - prevHeight) > 1 {
				updateBottomOffset(forKeyboardHeight: overlap, animated: true, duration: resolvedDuration, curve: curve)
			}

		case .keyboard:
			mode = .keyboard(height: overlap)
			updateBottomOffset(forKeyboardHeight: overlap, animated: true, duration: resolvedDuration, curve: curve)

		case .hidden, .emote, .modalPicker:
			break
		}
	}

	private func observeKeyboard() {
		let center = NotificationCenter.default
		let changeToken = center.addObserver(
			forName: UIResponder.keyboardWillChangeFrameNotification,
			object: nil,
			queue: .main
		) { [weak self] notification in
			let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
			let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
			let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
			MainActor.assumeIsolated {
				self?.handleKeyboardFrame(screenEndFrame: endFrame, duration: duration, curve: curve)
			}
		}
		let showToken = center.addObserver(
			forName: UIResponder.keyboardWillShowNotification,
			object: nil,
			queue: .main
		) { [weak self] notification in
			let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
			let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
			let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
			MainActor.assumeIsolated {
				self?.handleKeyboardFrame(screenEndFrame: endFrame, duration: duration, curve: curve)
			}
		}
		let hideToken = center.addObserver(
			forName: UIResponder.keyboardWillHideNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.lastKnownKeyboardEndFrameInScreen = nil
				switch self.mode {
				case .hidden, .modalPicker, .emote:
					return
				case .awaitingKeyboard, .keyboard, .returningToKeyboard:
					break
				}
				if CACurrentMediaTime() < self.modalResumeGraceUntil {
					if self.mountedPanel?.textView.isFirstResponder == false {
						self.mountedPanel?.requestFocus()
					}
					return
				}
				if self.mountedPanel?.textView.isFirstResponder == true {
					return
				}
				if self.mountedPanel?.hasStartedEditing == true {
					self.dockSlot.onKeyboardWillHide?()
				}
			}
		}
		keyboardTokens = [changeToken, showToken, hideToken]
	}
}

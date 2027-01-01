import Observation
import SwiftUI
import UIKit

enum PlayerFullscreenViewportPolicy {
	static let fallbackAspect: CGFloat = 16.0 / 9.0

	static func valid(_ size: CGSize) -> Bool {
		size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
	}

	static func aspect(for size: CGSize) -> CGFloat {
		guard valid(size) else { return fallbackAspect }
		return size.width / size.height
	}

	static func insets(for size: CGSize, safeArea: UIEdgeInsets) -> EdgeInsets? {
		guard valid(size), [safeArea.top, safeArea.left, safeArea.bottom, safeArea.right]
			.allSatisfy({ $0.isFinite && $0 >= 0 }),
			  safeArea.left + safeArea.right < size.width,
			  safeArea.top + safeArea.bottom < size.height else { return nil }
		return EdgeInsets(top: safeArea.top, leading: safeArea.left,
						  bottom: safeArea.bottom, trailing: safeArea.right)
	}
}

@MainActor
final class PlayerFullscreenHostGeometry {
	private(set) var aspect = PlayerFullscreenViewportPolicy.fallbackAspect
	private(set) var resolvedInsets = EdgeInsets()
	private var windowInsets = UIEdgeInsets.zero

	func resolve(portrait: Bool, locked: Bool) {
		guard PlayerFullscreenViewportPolicy.valid(containerSize) else { return }
		let next = playerInsets(portraitContent: portrait, landscapeLocked: locked, windowInsets: windowInsets)
		guard next.top + next.bottom < containerSize.height,
			  next.leading + next.trailing < containerSize.width else { return }
		if resolvedInsets != next { resolvedInsets = next }
	}

	var safeAreaInsets = EdgeInsets()
	var containerSize: CGSize = .zero
	var frameInScreen: CGRect?
	var windowGeometry: PlayerWindowGeometry?

	func update(from view: UIView, stageSize: CGSize? = nil) {
		let size = stageSize ?? view.bounds.size
		guard let insets = PlayerFullscreenViewportPolicy.insets(for: size, safeArea: view.safeAreaInsets) else { return }
		if safeAreaInsets != insets { safeAreaInsets = insets }
		prepareForTransition(to: size)
		if let window = view.window {
			let safeArea = window.safeAreaInsets
			guard PlayerFullscreenViewportPolicy.insets(for: window.bounds.size, safeArea: safeArea) != nil else { return }
			if windowInsets != safeArea { windowInsets = safeArea }

			let frame = view.convert(view.bounds, to: window.screen.coordinateSpace)
			guard let metrics = PlayerWindowGeometry(window: window),
				  PlayerFullscreenViewportPolicy.valid(frame.size),
				  frame.origin.x.isFinite, frame.origin.y.isFinite, frame.maxX.isFinite, frame.maxY.isFinite
			else { return }
			if windowGeometry != metrics { windowGeometry = metrics }
			if frameInScreen != frame { frameInScreen = frame }
		}
	}

	func prepareForTransition(to size: CGSize) {
		guard PlayerFullscreenViewportPolicy.valid(size), containerSize != size else { return }
		containerSize = size
		let ratio = PlayerFullscreenViewportPolicy.aspect(for: size)
		if aspect != ratio { aspect = ratio }
	}

	func playerInsets(portraitContent: Bool, landscapeLocked: Bool, windowInsets: UIEdgeInsets) -> EdgeInsets {
		let immersive = portraitContent && !landscapeLocked && containerSize.width <= containerSize.height * 1.02
		let top = immersive ? max(safeAreaInsets.top, windowInsets.top) : max(0, safeAreaInsets.top)
		let bottom = immersive ? max(0, windowInsets.bottom)
			: max(0, min(safeAreaInsets.bottom, windowInsets.bottom))
		return EdgeInsets(top: top, leading: safeAreaInsets.leading,
						  bottom: bottom, trailing: safeAreaInsets.trailing)
	}
}

@MainActor
enum PlayerFullscreenTransitionCover {
	case image(UIImage, contentMode: UIView.ContentMode)
	case snapshotView(UIView)

	func makeView(frame: CGRect) -> UIView {
		switch self {
		case .image(let image, let contentMode):
			let imageView = UIImageView(image: image)
			imageView.frame = frame
			imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			imageView.contentMode = contentMode
			imageView.backgroundColor = .black
			imageView.clipsToBounds = true
			imageView.isUserInteractionEnabled = false
			return imageView
		case .snapshotView(let snapshot):
			snapshot.frame = frame
			snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			snapshot.clipsToBounds = true
			snapshot.isUserInteractionEnabled = false
			return snapshot
		}
	}
}

@MainActor
protocol PlayerFullscreenPresentation: AnyObject {
	var routeIsActive: Bool { get }
	var coverage: PlayerPresentationCoverage { get }
	var hasPresentedHost: Bool { get }
	func isCurrentHost(_ identity: UUID) -> Bool
	func reserveHost(
		receipt: PlayerPresentationReceipt,
		transitionCover: PlayerFullscreenTransitionCover?
	) -> Bool
	func cancelReservedHost(receipt: PlayerPresentationReceipt)
	func reconcile()
	func applyOrientation(mask: UIInterfaceOrientationMask, label: String)
	func surfaceAttachmentDidChange()
	func relinquishForOwnerReplacement()
}

@MainActor
final class PlayerFullscreenLiveControls {
	private weak var room: LiveRoomViewModel?
	private let receipt: PlayerPresentationReceipt
	private let hostIdentity: UUID
	private var context: PlayerScreenPresentationContext { receipt.context }

	init(room: LiveRoomViewModel?, receipt: PlayerPresentationReceipt, hostIdentity: UUID) {
		self.room = room
		self.receipt = receipt
		self.hostIdentity = hostIdentity
	}

	var qualityControl: LiveQualityControl? {
		guard case .live(let roomID) = context.source,
			  let room, room.playerOwnerLease == context.ownerLease,
			  PlayerViewModel.shared.isCurrentPresentationReceipt(receipt, hostIdentity: hostIdentity),
			  room.streamUnavailable == nil, !room.availableQualities.isEmpty else { return nil }
		return LiveQualityControl(
			options: room.availableQualities.map { .init(qn: $0.qn, label: $0.label) },
			current: room.currentQuality,
			select: { [weak self, weak room] quality in
				guard let self, let room, room.playerOwnerLease == self.context.ownerLease,
					  PlayerViewModel.shared.isCurrentPresentationReceipt(
						self.receipt, hostIdentity: self.hostIdentity
					  ), room.streamUnavailable == nil,
					  room.availableQualities.contains(where: { $0.qn == quality }) else { return }
				Task { @MainActor [weak self, weak room] in
					guard let self, let room, room.playerOwnerLease == self.context.ownerLease,
						  PlayerViewModel.shared.isCurrentPresentationReceipt(
							self.receipt, hostIdentity: self.hostIdentity
						  ), room.streamUnavailable == nil,
						  room.availableQualities.contains(where: { $0.qn == quality }) else { return }
					await room.switchQuality(roomID: roomID, quality: quality)
				}
			}
		)
	}
}

@MainActor
@Observable
final class PlayerFullscreenStageDriver {
	@ObservationIgnored private var publishedAspect = PlayerFullscreenViewportPolicy.fallbackAspect
	@ObservationIgnored private var publishedPanes: DetailSplitPolicy.Panes?
	@ObservationIgnored private var publishedInsets = EdgeInsets()
	private(set) var stage: PlayerViewportController.Configuration?
	@ObservationIgnored private var generation = 0
	private let target: PlayerViewportTarget
	private let geometry: PlayerFullscreenHostGeometry

	init(target: PlayerViewportTarget, geometry: PlayerFullscreenHostGeometry) {
		self.target = target
		self.geometry = geometry
	}

	@ObservationIgnored var onStageUpdated: (@MainActor (PlayerViewportController.Configuration?) -> Void)?
	@ObservationIgnored private var environment: AppServiceEnvironment?
	@ObservationIgnored private var motion = AppMotionPreferences.current
	@ObservationIgnored private var configuration: (@MainActor (CGFloat, EdgeInsets, AppServiceEnvironment, AppMotionPreferences) -> PlayerViewportController.Configuration)?

	func start(configuration: @escaping @MainActor (CGFloat, EdgeInsets, AppServiceEnvironment, AppMotionPreferences) -> PlayerViewportController.Configuration) {
		self.configuration = configuration
		refresh()
	}

	func updateEnvironment(_ environment: AppServiceEnvironment, motion: AppMotionPreferences) {
		guard target.controller != nil else { return }
		self.environment = environment
		self.motion = motion
		refresh()
	}

	private func refresh() {
		guard let configuration, let environment, let viewport = target.controller else { return }
		generation &+= 1
		let token = generation
		let next = withObservationTracking {
			var insets = geometry.resolvedInsets
			var aspect = geometry.aspect
			if let panes = viewport.fullscreenPanes {
				aspect = PlayerFullscreenViewportPolicy.aspect(for: panes.primary.size)
				let controls = panes.companion
				if controls.minY > panes.primary.maxY { insets.top = 0 }
				// The companion frame already excludes the physical side insets.
				// Applying them again would pad both ends of the transport row.
				if viewport.view.usesFoldingDetailLayout {
					insets.leading = 0
					insets.trailing = 0
				}
				if controls.minX > panes.primary.maxX { insets.leading = 0 }
				if controls.maxX < panes.primary.minX { insets.trailing = 0 }
			}
			return configuration(aspect, insets, environment, motion)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.generation == token else { return }
				self.refresh()
			}
		}
		viewport.apply(next, environment: environment, animated: false, disablesAnimations: false)
		guard generation == token else { return }
		stage = next
		onStageUpdated?(next)
	}

	func geometryDidChange() {
		let panes = target.controller?.fullscreenPanes
		guard publishedAspect != geometry.aspect || publishedInsets != geometry.resolvedInsets
				|| publishedPanes != panes else { return }
		publishedPanes = panes
		publishedAspect = geometry.aspect
		publishedInsets = geometry.resolvedInsets
		refresh()
	}

	func stop() {
		generation &+= 1
		configuration = nil
		environment = nil
		stage = nil
		onStageUpdated?(nil)
	}
}

// MARK: - The presented host

@MainActor
final class PlayerFullscreenHostController: UIViewController, PlayerPresentationHost {
	enum RotationTransitionKind: Equatable, Sendable {
		case entering
		case leaving
		case steadyFullscreen
	}

	enum RotationTransitionMode {
		case entering
		case leaving(PlayerFullscreenStageGeometry.InlineSnapshot?)
		case steadyFullscreen

		var kind: RotationTransitionKind {
			switch self {
			case .entering: .entering
			case .leaving: .leaving
			case .steadyFullscreen: .steadyFullscreen
			}
		}
	}

	struct RotationPlan {
		let generation: UInt64
		let mode: RotationTransitionMode
	}

	private weak var presenter: PlayerFullscreenHostCoordinator?
	private var fullscreenObservationGeneration = 0
	private var lastFullscreen: Bool?
	private var sceneActive = true
	private weak var lastPresentingController: UIViewController?
	private weak var presentationWindow: UIWindow?
	weak var keyboardController: PlayerKeyboardCommandsViewController?
	let receipt: PlayerPresentationReceipt
	let identity: UUID
	private let sceneID: UUID?
	private let translation = SystemTranslationHostController()
	private let viewport = PlayerViewportController()
	private let stageDriver: PlayerFullscreenStageDriver
	private let viewportTarget: PlayerViewportTarget
	private let liveControls: PlayerFullscreenLiveControls
	private let session = PlayerStageSession(display: PlayerGestureDisplay())
	private let danmaku: FullscreenDanmakuController
	private let geometry: PlayerFullscreenHostGeometry
	private let initialInlineSnapshot: PlayerFullscreenStageGeometry.InlineSnapshot?
	private var initialTransitionCover: PlayerFullscreenTransitionCover?

	private let backdropView = UIView()
	private let stageContainerView = UIView()
	var displayDivision: (UIView) -> CGRect? = { $0.activeDivision }
	private var transitionCoverView: UIView?
	private var currentAnimator: UIViewPropertyAnimator?
	private var transitionGeneration: UInt64 = 0
	private var stageIsPinnedToFullBounds = false
	// UIKit size transitions can overlap independently of the stage animator.
	private var sizeTransitionGeneration: UInt64 = 0
	private var isTransitioningSize = false
	private var lastOrientationLockSupport: Bool?

	private var prefersReducedMotion: Bool {
		UIAccessibility.isReduceMotionEnabled || UIAccessibility.prefersCrossFadeTransitions
	}

	var hasTransitionCover: Bool {
		transitionCoverView != nil || initialTransitionCover != nil
	}

	var isStageVisuallyVisible: Bool {
		isViewLoaded && view.window != nil && !stageContainerView.isHidden && stageContainerView.alpha > 0.01
	}

	func usesFadeOutLeave(to snapshot: PlayerFullscreenStageGeometry.InlineSnapshot?) -> Bool {
		prefersReducedMotion || resolvedInlineTarget(snapshot: snapshot, in: view.bounds.size) == nil
	}

	init(
		receipt: PlayerPresentationReceipt,
		presenter: PlayerFullscreenHostCoordinator,
		liveRoom: LiveRoomViewModel?,
		initialInlineSnapshot: PlayerFullscreenStageGeometry.InlineSnapshot?,
		initialTransitionCover: PlayerFullscreenTransitionCover? = nil
	) {
		self.receipt = receipt
		let identity = UUID()
		self.identity = identity
		danmaku = FullscreenDanmakuController(client: .live(receipt: receipt, hostID: identity))
		self.presenter = presenter
		self.initialInlineSnapshot = initialInlineSnapshot
		self.initialTransitionCover = initialTransitionCover
		let geometry = PlayerFullscreenHostGeometry()
		self.geometry = geometry
		let controls = PlayerFullscreenLiveControls(
			room: liveRoom, receipt: receipt, hostIdentity: identity
		)
		let target = PlayerViewportTarget()
		viewportTarget = target
		liveControls = controls
		stageDriver = PlayerFullscreenStageDriver(target: target, geometry: geometry)
		target.controller = viewport
		sceneID = presenter.sceneID
		super.init(nibName: nil, bundle: nil)
		modalPresentationStyle = .overFullScreen
		modalPresentationCapturesStatusBarAppearance = true
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("PlayerFullscreenHostController is created in code only")
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard PlayerFullscreenViewportPolicy.valid(view.bounds.size) else { return }
		syncPinnedStageBounds()
		publishStageGeometry()
		syncTransitionCoverFrame()
	}

	private func syncPinnedStageBounds() {
		guard stageIsPinnedToFullBounds, currentAnimator == nil, !isTransitioningSize,
			  PlayerFullscreenViewportPolicy.valid(view.bounds.size) else { return }
		if stageContainerView.frame != view.bounds { stageContainerView.frame = view.bounds }
		if stageContainerView.layer.cornerRadius != 0 { stageContainerView.layer.cornerRadius = 0 }
		if let root = viewport.viewIfLoaded,
		   root.superview === stageContainerView, root.transform.isIdentity, root.frame != stageContainerView.bounds {
			root.frame = stageContainerView.bounds
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		publishStageGeometry()
	}

	private func publishStageGeometry() {
		// Publish size and safe areas together once rotation settles.
		guard !isTransitioningSize, currentAnimator == nil, let window = stageContainerView.window else { return }
		presentationWindow = window
		updateDisplayOrientation(in: window)
		// The transition stage stays window-sized even when playback occupies only the upper pane.
		// An inline exit target can itself intersect the crease. It already
		// belongs to the detail layout and must never be subdivided again.
		viewport.fullscreenPanes = stageIsPinnedToFullBounds ? panesForStage() : nil
		syncTransitionCoverFrame()
		geometry.update(from: stageContainerView)
		resolveViewport()
	}

	static func displayOrientationRequest(previous: Bool?, locked: Bool, portrait: Bool) -> UIInterfaceOrientationMask? {
		guard let previous, previous != locked else { return nil }
		// During display handoff the sensor may still describe the cover.
		guard locked else { return [] }
		return portrait ? .portrait : .landscape
	}

	private func updateDisplayOrientation(in window: UIWindow) {
		guard window.traitCollection.userInterfaceIdiom == .phone, let scene = window.windowScene else { return }
		let locked = DeviceCapability.supportsOrientationLock(for: window)
		let previous = lastOrientationLockSupport
		lastOrientationLockSupport = locked
		let player = PlayerViewModel.shared
		guard player.isFullscreen, !isBeingDismissed,
			  let preference = Self.displayOrientationRequest(previous: previous, locked: locked,
															   portrait: player.isPortraitContent) else { return }
		// Keep the cover mask dormant while the expanded scene supports all orientations.
		if locked { AppOrientation.shared.set(preference) }
		setNeedsUpdateOfSupportedInterfaceOrientations()
		window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
		Task { @MainActor [weak self, weak scene] in
			guard let self, let scene, self.viewIfLoaded?.window?.windowScene === scene,
				  self.lastOrientationLockSupport == locked, player.isFullscreen, !self.isBeingDismissed,
				  DeviceCapability.supportsOrientationLock(for: self.viewIfLoaded?.window) == locked else { return }
			scene.requestGeometryUpdate(.iOS(interfaceOrientations: [])) { error in
				PlayerLog.log("[Fullscreen] display orientation update rejected: \(error.localizedDescription)")
			}
		}
	}

	private func panesForStage() -> DetailSplitPolicy.Panes? {
		let division = displayDivision(stageContainerView)
		let bounds = stageContainerView.bounds
		let folding = stageContainerView.usesFoldingDetailLayout
		let rtl = stageContainerView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		guard folding else {
			return DetailSplitPolicy.horizontalPanes(in: bounds, division: division)
				?? DetailSplitPolicy.panes(in: bounds, division: division, rtl: rtl)
		}
		let safe = bounds.inset(by: stageContainerView.safeAreaInsets)
		guard let panes = DetailSplitPolicy.horizontalPanes(in: bounds, division: division, minimumHeight: 180)
				?? DetailSplitPolicy.panes(in: bounds, division: division, rtl: rtl, minimumWidth: 332)
		else { return nil }
		let controls = panes.companion.intersection(CGRect(x: safe.minX, y: bounds.minY,
														  width: safe.width, height: bounds.height))
		guard !controls.isEmpty else { return nil }
		return .init(primary: panes.primary, companion: controls)
	}

	private func resolveViewport() {
		let player = PlayerViewModel.shared
		geometry.resolve(
			portrait: player.isPortraitContent && player.mode != .live,
			locked: DeviceCapability.supportsOrientationLock && AppOrientation.shared.mask.contains(.landscape)
		)
		stageDriver.geometryDidChange()
	}

	private func prepareViewport(_ size: CGSize) {
		guard !isTransitioningSize else { return }
		geometry.prepareForTransition(to: size)
		resolveViewport()
	}

	override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
		DeviceCapability.supportsOrientationLock(for: viewIfLoaded?.window) ? AppOrientation.shared.mask : .all
	}

	override var prefersStatusBarHidden: Bool { true }
	override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
	override var prefersHomeIndicatorAutoHidden: Bool { true }
	override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		syncAppearanceStyle()
		view.backgroundColor = .clear

		backdropView.backgroundColor = .black
		backdropView.overrideUserInterfaceStyle = .dark
		backdropView.alpha = 0
		backdropView.frame = view.bounds
		backdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(backdropView)

		stageContainerView.backgroundColor = .black
		stageContainerView.overrideUserInterfaceStyle = .dark
		stageContainerView.clipsToBounds = true
		stageContainerView.layer.cornerCurve = .continuous
		view.addSubview(stageContainerView)

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitDisplayScale.self,
			UITraitAccessibilityContrast.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitLayoutDirection.self,
		]) { (self: Self, _) in
			self.syncPresentedSheetAppearanceIfNeeded()
			self.syncStageEnvironment()
		}
		for name in [
			UIAccessibility.reduceMotionStatusDidChangeNotification,
			UIAccessibility.reduceTransparencyStatusDidChangeNotification,
			UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
			UIAccessibility.voiceOverStatusDidChangeNotification,
		] {
			NotificationCenter.default.addObserver(self, selector: #selector(accessibilityEnvironmentChanged),
												   name: name, object: nil)
		}
		for name in Self.sceneActivityNotifications {
			NotificationCenter.default.addObserver(self, selector: #selector(sceneActivityChanged(_:)),
												   name: name, object: nil)
		}

		applyInitialStageGeometry()

		// Keep the translation task in the window, below the native player.
		addChild(translation)
		translation.view.frame = .zero
		view.addSubview(translation.view)
		translation.didMove(toParent: self)
		mount(viewport)
		let sceneID = self.sceneID
		stageDriver.onStageUpdated = { [weak self, receipt, hostIdentity = identity, sceneID] stage in
			guard let self else { return }
			self.isModalInPresentation = stage?.ownsTouch == true
			self.translation.update(
				configuration: stage,
				immersive: true,
				sceneID: sceneID,
				admits: {
					stage?.input.player.isCurrentPresentationReceipt(receipt, hostIdentity: hostIdentity) == true
				}
			)
		}
		syncStageEnvironment()
		stageDriver.start { [receipt, hostIdentity = identity, target = viewportTarget, liveControls, session]
			aspect, insets, environment, motion in
			PlayerStageInput(
				owner: receipt.context.ownerLease.owner, surfaceRole: .fullscreen,
				viewportTarget: target, verticalPagingGestureSink: nil,
				liveQualityControl: liveControls.qualityControl, container: .inlineSafeArea,
				pageNavigationActions: nil, showsAnimeOptions: false,
				fullscreenViewportAspect: aspect, inlineViewportSize: nil,
				inlineCornerRadius: 0, isInlinePortraitImmersive: false,
				fullscreenSafeAreaInsets: insets,
				screenLease: receipt.context.ownerLease,
				presentationReceipt: receipt, fullscreenHostIdentity: hostIdentity,
				placeholderCoverURL: nil, showsLoadingIndicator: true,
				endedRecommendations: [], onSelectEndedRecommendation: nil,
				appSceneID: sceneID, playerColorScheme: environment.colorScheme, stageContrast: environment.effectiveColorSchemeContrast,
				verticalSizeClass: environment.verticalSizeClass, reduceMotion: motion.reduceMotion,
				reduceTransparency: environment.effectiveReduceTransparency, motion: motion, session: session
			).makeConfiguration()
		}

		if let cover = initialTransitionCover {
			initialTransitionCover = nil
			installTransitionCover(cover)
		}

		publishStageGeometry()
		synchronizeContentLayout()
	}

	private func mount(_ child: UIViewController) {
		addChild(child)
		child.view.backgroundColor = .clear
		child.view.frame = stageContainerView.bounds
		child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		stageContainerView.addSubview(child.view)
		child.didMove(toParent: self)
	}

	func installTransitionCover(_ cover: PlayerFullscreenTransitionCover) {
		clearTransitionCover()
		guard isViewLoaded, PlayerFullscreenViewportPolicy.valid(stageContainerView.bounds.size) else {
			initialTransitionCover = cover
			return
		}
		let coverView = cover.makeView(frame: viewport.fullscreenPanes?.primary ?? stageContainerView.bounds)
		coverView.autoresizingMask = []
		coverView.accessibilityElementsHidden = true
		stageContainerView.addSubview(coverView)
		stageContainerView.bringSubviewToFront(coverView)
		transitionCoverView = coverView
	}

	func clearTransitionCover() {
		initialTransitionCover = nil
		transitionCoverView?.removeFromSuperview()
		transitionCoverView = nil
	}

	func prepareContentForWindowPresentation() {
		guard isViewLoaded else { return }
		if !stageIsPinnedToFullBounds, currentAnimator == nil, !isTransitioningSize {
			applyInitialStageGeometry()
		}
		publishStageGeometry()
		synchronizeContentLayout()
	}

	func synchronizeContentLayout() {
		guard isViewLoaded else { return }
		view.layoutIfNeeded()
		stageContainerView.layoutIfNeeded()
		layoutStageChildren()
		syncTransitionCoverFrame()
	}

	private func layoutStageChildren() {
		viewport.view.layoutIfNeeded()
	}

	@objc private func accessibilityEnvironmentChanged() {
		syncStageEnvironment()
	}

	private static let sceneActivityNotifications = [
		UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
	]

	@objc private func sceneActivityChanged(_ notification: Notification) {
		guard let scene = notification.object as? UIScene, scene === viewIfLoaded?.window?.windowScene else { return }
		let active = notification.name == UIScene.didActivateNotification
		guard active != sceneActive else { return }
		sceneActive = active
		syncStageEnvironment()
	}

	private func syncStageEnvironment() {
		var values = AppServiceEnvironment()
		values.appSceneID = sceneID
		values.applyUIKitTraits(traitCollection)
		values.isSceneActive = sceneActive
		stageDriver.updateEnvironment(values, motion: .current)
	}

	private func syncTransitionCoverFrame() {
		guard PlayerFullscreenViewportPolicy.valid(stageContainerView.bounds.size) else { return }
		if let cover = initialTransitionCover { installTransitionCover(cover) }
		guard let transitionCoverView, transitionCoverView.superview === stageContainerView else { return }
		let frame = viewport.fullscreenPanes?.primary ?? stageContainerView.bounds
		if transitionCoverView.frame != frame {
			transitionCoverView.frame = frame
		}
		if stageContainerView.subviews.last !== transitionCoverView {
			stageContainerView.bringSubviewToFront(transitionCoverView)
		}
	}

	private func applyInitialStageGeometry() {
		guard PlayerFullscreenViewportPolicy.valid(view.bounds.size) else { return }
		let target = resolvedInlineTarget(snapshot: initialInlineSnapshot, in: view.bounds.size)
		stageIsPinnedToFullBounds = false
		if let target, !prefersReducedMotion {
			stageContainerView.autoresizingMask = []
			stageContainerView.frame = target.rect
			stageContainerView.layer.cornerRadius = target.cornerRadius
			stageContainerView.alpha = 1
		} else {
			stageContainerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			stageContainerView.frame = view.bounds
			stageContainerView.layer.cornerRadius = 0
			stageContainerView.alpha = 0
		}
		syncTransitionCoverFrame()
	}

	private func resolvedInlineTarget(
		snapshot: PlayerFullscreenStageGeometry.InlineSnapshot?,
		in containerSize: CGSize
	) -> PlayerFullscreenStageGeometry.ResolvedStageTarget? {
		let hostFrame = viewIfLoaded?.window.map {
			view.convert(view.bounds, to: $0.screen.coordinateSpace)
		}
		return PlayerFullscreenStageGeometry.resolvedInlineStageRect(
			snapshot: snapshot,
			containerSize: containerSize,
			hostFrameInScreen: hostFrame
		)
	}

	// The animator and its completion must agree on the media frame. Waiting for
	// publishStageGeometry() would first animate the video across both panes.
	private func layoutFullscreenStage(in bounds: CGRect) {
		stageContainerView.frame = bounds
		stageContainerView.layer.cornerRadius = 0
		viewport.fullscreenPanes = panesForStage()
		syncTransitionCoverFrame()
		stageContainerView.layoutIfNeeded()
		layoutStageChildren()
	}

	private func pinStageToFullBounds() {
		let bounds = view.bounds
		guard PlayerFullscreenViewportPolicy.valid(bounds.size) else { return }
		stageIsPinnedToFullBounds = true
		clearTransitionCover()
		stageContainerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		layoutFullscreenStage(in: bounds)
		stageContainerView.alpha = 1
		backdropView.alpha = 1
	}

	func cancelActiveTransition() {
		transitionGeneration &+= 1
		if let animator = currentAnimator {
			animator.stopAnimation(true)
			currentAnimator = nil
		}
	}

	func animateEnter(completion: @escaping @MainActor (Bool) -> Void) {
		cancelActiveTransition()
		let gen = transitionGeneration
		stageIsPinnedToFullBounds = false
		view.layoutIfNeeded()
		prepareViewport(view.bounds.size)

		let reduceMotion = prefersReducedMotion
		if reduceMotion {
			stageContainerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			layoutFullscreenStage(in: view.bounds)
		} else {
			stageContainerView.autoresizingMask = []
		}

		let animator = reduceMotion
			? UIViewPropertyAnimator(duration: 0.15, curve: .easeInOut)
			: UIViewPropertyAnimator(duration: 0.28, dampingRatio: 0.92)
		currentAnimator = animator
		animator.addAnimations { [weak self] in
			guard let self else { return }
			self.backdropView.alpha = 1
			self.stageContainerView.alpha = 1
			if !reduceMotion {
				self.layoutFullscreenStage(in: self.view.bounds)
			}
		}
		animator.addCompletion { [weak self] position in
			MainActor.assumeIsolated {
				guard let self, self.transitionGeneration == gen else { return }
				self.currentAnimator = nil
				let completed = position == .end
				if completed {
					self.pinStageToFullBounds()
				}
				self.publishStageGeometry()
				completion(completed)
			}
		}
		animator.startAnimation()
	}

	func animateLeave(
		to snapshot: PlayerFullscreenStageGeometry.InlineSnapshot?,
		completion: @escaping @MainActor (Bool) -> Void
	) {
		cancelActiveTransition()
		let gen = transitionGeneration
		stageIsPinnedToFullBounds = false
		stageContainerView.autoresizingMask = []
		view.layoutIfNeeded()

		let target = resolvedInlineTarget(snapshot: snapshot, in: view.bounds.size)
		let reduceMotion = prefersReducedMotion || target == nil
		if let target, !reduceMotion { prepareViewport(target.rect.size) }
		let animator = reduceMotion
			? UIViewPropertyAnimator(duration: prefersReducedMotion ? 0.15 : 0.20, curve: .easeInOut)
			: UIViewPropertyAnimator(duration: 0.28, dampingRatio: 0.92)
		currentAnimator = animator
		animator.addAnimations { [weak self] in
			guard let self else { return }
			self.applyExitLayout(reduceMotion ? nil : target)
		}
		animator.addCompletion { [weak self] position in
			MainActor.assumeIsolated {
				guard let self, self.transitionGeneration == gen else { return }
				self.currentAnimator = nil
				self.publishStageGeometry()
				completion(position == .end)
			}
		}
		animator.startAnimation()
	}

	private func applyExitLayout(_ target: PlayerFullscreenStageGeometry.ResolvedStageTarget?) {
		stageContainerView.autoresizingMask = []
		backdropView.alpha = 0
		guard let target else {
			stageContainerView.alpha = 0
			return
		}
		stageContainerView.frame = target.rect
		viewport.fullscreenPanes = nil
		stageContainerView.layer.cornerRadius = target.cornerRadius
		syncTransitionCoverFrame()
		stageContainerView.layoutIfNeeded()
		layoutStageChildren()
	}

	// A new enter animator may have already finished while UIKit was rotating.
	// Its publication was deferred by isTransitioningSize. Always reconcile
	// the current pinned stage, never the superseded animation's target.
	private func settleRotation() {
		guard currentAnimator == nil, stageIsPinnedToFullBounds else { return }
		syncPinnedStageBounds()
		publishStageGeometry()
		layoutStageChildren()
	}

	override func viewWillTransition(
		to size: CGSize,
		with coordinator: any UIViewControllerTransitionCoordinator
	) {
		super.viewWillTransition(to: size, with: coordinator)
		guard PlayerFullscreenViewportPolicy.valid(size) else { return }
		sizeTransitionGeneration &+= 1
		let sizeGeneration = sizeTransitionGeneration
		isTransitioningSize = true
		let plan = presenter?.hostRotationWillBegin(self, to: size)
			?? RotationPlan(generation: 0, mode: .steadyFullscreen)
		let rotationGen = plan.generation
		let completedKind = plan.mode.kind
		let targetBounds = CGRect(origin: .zero, size: size)

		switch plan.mode {
		case .entering:
			cancelActiveTransition()
			let gen = transitionGeneration
			stageIsPinnedToFullBounds = false
			let immediate = prefersReducedMotion || !coordinator.isAnimated
			stageContainerView.autoresizingMask = immediate ? [.flexibleWidth, .flexibleHeight] : []
			if immediate {
				backdropView.alpha = 1
				stageContainerView.alpha = 1
				layoutFullscreenStage(in: targetBounds)
			}
			let finishEntering: @MainActor (Bool) -> Void = { [weak self] cancelled in
				guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
				self.isTransitioningSize = false
				if self.transitionGeneration == gen, !cancelled,
				   PlayerViewModel.shared.isFullscreen,
				   self.presenter?.acceptsRotationPinning(self, generation: rotationGen) == true {
					self.pinStageToFullBounds()
				}
				self.settleRotation()
				self.presenter?.hostDidCompleteRotation(
					self,
					completedMode: completedKind,
					generation: rotationGen,
					cancelled: cancelled
				)
			}
			let scheduled = coordinator.animate(alongsideTransition: { [weak self] _ in
				guard let self, self.sizeTransitionGeneration == sizeGeneration,
					  self.transitionGeneration == gen else { return }
				self.backdropView.alpha = 1
				self.stageContainerView.alpha = 1
				self.layoutFullscreenStage(in: targetBounds)
			}, completion: { ctx in
				MainActor.assumeIsolated { finishEntering(ctx.isCancelled) }
			})
			if !scheduled {
				backdropView.alpha = 1
				stageContainerView.alpha = 1
				layoutFullscreenStage(in: targetBounds)
				finishEntering(false)
			} else {
				Task { @MainActor [weak self] in
					try? await Task.sleep(for: .milliseconds(500))
					guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
					self.backdropView.alpha = 1
					self.stageContainerView.alpha = 1
					self.layoutFullscreenStage(in: targetBounds)
					finishEntering(false)
				}
			}

		case .leaving(let snapshot):
			cancelActiveTransition()
			let gen = transitionGeneration
			stageIsPinnedToFullBounds = false
			let target = resolvedInlineTarget(snapshot: snapshot, in: size)
			let reduceMotion = prefersReducedMotion || target == nil || !coordinator.isAnimated
			let finishLeaving: @MainActor (Bool) -> Void = { [weak self] cancelled in
				guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
				self.isTransitioningSize = false
				self.settleRotation()
				self.presenter?.hostDidCompleteRotation(
					self,
					completedMode: completedKind,
					generation: rotationGen,
					cancelled: cancelled
				)
			}
			let scheduled = coordinator.animate(alongsideTransition: { [weak self] _ in
				guard let self, self.sizeTransitionGeneration == sizeGeneration,
					  self.transitionGeneration == gen else { return }
				self.applyExitLayout(reduceMotion ? nil : target)
			}, completion: { ctx in
				MainActor.assumeIsolated { finishLeaving(ctx.isCancelled) }
			})
			if !scheduled {
				applyExitLayout(reduceMotion ? nil : target)
				finishLeaving(false)
			} else {
				Task { @MainActor [weak self] in
					try? await Task.sleep(for: .milliseconds(500))
					guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
					self.applyExitLayout(reduceMotion ? nil : target)
					finishLeaving(false)
				}
			}

		case .steadyFullscreen:
			let gen = transitionGeneration
			let finishSteady: @MainActor (Bool) -> Void = { [weak self] cancelled in
				guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
				self.isTransitioningSize = false
				self.settleRotation()
				self.presenter?.hostDidCompleteRotation(
					self,
					completedMode: completedKind,
					generation: rotationGen,
					cancelled: cancelled
				)
			}
			let scheduled = coordinator.animate(alongsideTransition: { [weak self] _ in
				guard let self, self.sizeTransitionGeneration == sizeGeneration,
					  self.transitionGeneration == gen else { return }
				if self.stageIsPinnedToFullBounds {
					self.layoutFullscreenStage(in: targetBounds)
					return
				}
				guard !self.isBeingDismissed, self.view.window != nil else { return }
				self.stageContainerView.layoutIfNeeded()
				self.layoutStageChildren()
			}, completion: { ctx in
				MainActor.assumeIsolated { finishSteady(ctx.isCancelled) }
			})
			if !scheduled {
				if stageIsPinnedToFullBounds {
					layoutFullscreenStage(in: targetBounds)
				}
				finishSteady(false)
			} else {
				Task { @MainActor [weak self] in
					try? await Task.sleep(for: .milliseconds(500))
					guard let self, self.sizeTransitionGeneration == sizeGeneration, self.isTransitioningSize else { return }
					if self.stageIsPinnedToFullBounds {
						self.layoutFullscreenStage(in: targetBounds)
					}
					finishSteady(false)
				}
			}
		}
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		let center = NotificationCenter.default
		center.removeObserver(self, name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
		center.addObserver(self, selector: #selector(appearanceDefaultsChanged),
						   name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
		syncAppearanceStyle()
		danmaku.attach(to: stageContainerView)
		if let presentingViewController {
			lastPresentingController = presentingViewController
		}
		fullscreenObservationGeneration &+= 1
		observeFullscreen(generation: fullscreenObservationGeneration, appearing: true)
	}

	private func observeFullscreen(generation: Int, appearing: Bool = false) {
		let player = PlayerViewModel.shared
		guard generation == fullscreenObservationGeneration,
			  let presenter, presenter.isCurrentHost(identity),
			  player.isCurrentPresentationReceipt(receipt, hostIdentity: identity) else { return }

		let fullscreen = withObservationTracking {
			resolveViewport()
			return player.isFullscreen
		} onChange: { [weak self] in
			Task { @MainActor in
				self?.observeFullscreen(generation: generation)
			}
		}
		let previous = lastFullscreen
		lastFullscreen = fullscreen
		guard appearing || previous != fullscreen else { return }
		if previous == true && !fullscreen { player.portraitPureViewEnabled = false }
		presenter.reconcile()
	}

	override func present(
		_ viewControllerToPresent: UIViewController,
		animated flag: Bool,
		completion: (() -> Void)? = nil
	) {
		viewControllerToPresent.overrideUserInterfaceStyle = resolvedPresentedSheetInterfaceStyle()
		(viewControllerToPresent as? UINavigationController)?.syncReadingSheetSurface()
		super.present(viewControllerToPresent, animated: flag, completion: completion)
	}

	override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
		let hadChildModal = presentedViewController != nil || viewport.presentedViewController != nil
		super.dismiss(animated: flag) { [weak self] in
			completion?()
			if hadChildModal {
				self?.keyboardController?.scheduleFocusRecovery()
			}
		}
	}

	override var keyCommands: [UIKeyCommand]? {
		guard let keyboardController, !keyboardController.isFirstResponder else {
			return super.keyCommands
		}
		return keyboardController.keyCommands
	}

	override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		if let keyboardController,
		   keyboardController.handlesCommandAction(action) {
			guard !keyboardController.isFirstResponder else { return false }
			return keyboardController.canPerformAction(action, withSender: sender)
		}
		return super.canPerformAction(action, withSender: sender)
	}

	override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
		if let keyboardController,
		   !keyboardController.isFirstResponder,
		   keyboardController.handlesCommandAction(action) {
			return keyboardController.canPerformAction(action, withSender: sender)
				? keyboardController
				: nil
		}
		return super.target(forAction: action, withSender: sender)
	}

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard let keyboardController, !keyboardController.isFirstResponder else {
			super.pressesBegan(presses, with: event)
			return
		}
		let unhandled = keyboardController.consumeAncestorPressesBegan(presses)
		if !unhandled.isEmpty {
			super.pressesBegan(unhandled, with: event)
		}
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard let keyboardController, !keyboardController.isFirstResponder else {
			super.pressesEnded(presses, with: event)
			return
		}
		let unhandled = keyboardController.consumeAncestorPressesEnded(presses)
		if !unhandled.isEmpty {
			super.pressesEnded(unhandled, with: event)
		}
	}

	override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard let keyboardController, !keyboardController.isFirstResponder else {
			super.pressesCancelled(presses, with: event)
			return
		}
		let unhandled = keyboardController.consumeAncestorPressesCancelled(presses)
		if !unhandled.isEmpty {
			super.pressesCancelled(unhandled, with: event)
		}
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		if let presentingViewController {
			lastPresentingController = presentingViewController
		}
		if isBeingDismissed || presentingViewController == nil {
			restorePresentingAppearanceAndSafeArea()
		}
		presenter?.hostWillDisappear(self)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		guard isBeingDismissed || presentingViewController == nil else { return }
		NotificationCenter.default.removeObserver(self, name: UserDefaults.didChangeNotification,
												  object: UserDefaults.standard)
		for name in [
			UIAccessibility.reduceMotionStatusDidChangeNotification,
			UIAccessibility.reduceTransparencyStatusDidChangeNotification,
			UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
			UIAccessibility.voiceOverStatusDidChangeNotification,
		] + Self.sceneActivityNotifications {
			NotificationCenter.default.removeObserver(self, name: name, object: nil)
		}
		sizeTransitionGeneration &+= 1
		isTransitioningSize = false
		cancelActiveTransition()
		fullscreenObservationGeneration &+= 1
		clearTransitionCover()
		danmaku.detach()
		stageDriver.stop()
		translation.clear()
		viewportTarget.controller = nil
		restorePresentingAppearanceAndSafeArea()
		lastPresentingController = nil
		presenter?.hostDidDisappear(self)
	}

	@objc nonisolated private func appearanceDefaultsChanged() {
		Task { @MainActor [weak self] in
			guard let self, !self.isBeingDismissed,
				  self.presenter?.isCurrentHost(self.identity) == true,
				  self.overrideUserInterfaceStyle != Self.resolvedAppearanceInterfaceStyle() else { return }
			self.syncAppearanceStyle()
		}
	}

	private static func resolvedAppearanceInterfaceStyle() -> UIUserInterfaceStyle {
		let raw = UserDefaults.standard.string(forKey: AppearanceMode.storageKey)
			?? AppearanceMode.system.rawValue
		return switch AppearanceMode(rawValue: raw) ?? .system {
		case .system: .unspecified
		case .light: .light
		case .dark: .dark
		}
	}

	private func resolvedPresentedSheetInterfaceStyle() -> UIUserInterfaceStyle {
		let explicit = Self.resolvedAppearanceInterfaceStyle()
		if explicit != .unspecified {
			return explicit
		}
		if traitCollection.userInterfaceStyle != .unspecified {
			return traitCollection.userInterfaceStyle
		}
		return view.window?.traitCollection.userInterfaceStyle ?? .unspecified
	}

	private func syncAppearanceStyle() {
		let style = Self.resolvedAppearanceInterfaceStyle()
		if overrideUserInterfaceStyle != style {
			overrideUserInterfaceStyle = style
		}
		syncPresentedSheetAppearanceIfNeeded()
	}

	private func syncPresentedSheetAppearanceIfNeeded() {
		let style = resolvedPresentedSheetInterfaceStyle()
		if let presented = presentedViewController, presented.overrideUserInterfaceStyle != style {
			presented.overrideUserInterfaceStyle = style
		}
		if let modal = viewport.presentedViewController, modal.overrideUserInterfaceStyle != style {
			modal.overrideUserInterfaceStyle = style
		}
	}

	private func restorePresentingAppearanceAndSafeArea() {
		let window = viewIfLoaded?.window ?? presentationWindow
		let target = presentingViewController ?? lastPresentingController ?? window?.rootViewController
		guard let target, target !== self else { return }
		target.setNeedsStatusBarAppearanceUpdate()
		target.setNeedsUpdateOfHomeIndicatorAutoHidden()
		target.viewIfLoaded?.setNeedsLayout()
		if let windowRoot = (target.viewIfLoaded?.window ?? window)?.rootViewController,
		   windowRoot !== target, windowRoot !== self {
			windowRoot.setNeedsStatusBarAppearanceUpdate()
			windowRoot.setNeedsUpdateOfHomeIndicatorAutoHidden()
			windowRoot.viewIfLoaded?.setNeedsLayout()
		}
	}
}

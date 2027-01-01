import Observation
import UIKit

struct LiveRoomWideStageMetrics {
	let panelWidth: CGFloat
	let columnWidth: CGFloat
	let playerSize: CGSize
}

enum LiveRoomWideStageLayout {
	@MainActor
	static func metrics(
		in size: CGSize,
		hasRoomInfo: Bool,
		standardHeaderHeight: CGFloat,
		streamIsPortraitContent: Bool,
		isRoomOffline: Bool,
		division: CGRect? = nil,
		rtl: Bool = false
	) -> LiveRoomWideStageMetrics {
		let margin = DetailStageLayout.outerMargin
		let gap = DetailStageLayout.columnGap
		let headerGap = AppSpacing.l
		let divided = VideoDetailLayoutMetrics.dividedStage(
			bounds: CGRect(origin: .zero, size: size),
			safeArea: .zero,
			division: division,
			regularWidth: true,
			rtl: rtl
		)
		let panelWidth = divided?.panelWidth ?? DetailSplitPolicy.companionColumnWidth(containerWidth: size.width)
		let columnWidth = divided?.columnWidth ?? max(0, size.width - panelWidth - margin * 2 - gap)
		let reservePlaceholder = !hasRoomInfo && !isRoomOffline && size.height >= 260
		let infoReserve = hasRoomInfo
			? standardHeaderHeight + headerGap
			: (reservePlaceholder ? max(standardHeaderHeight, 96) + headerGap : 0)
		let maxHeight = max(0, size.height - margin * 2 - infoReserve)
		let playerSize: CGSize
		if streamIsPortraitContent, !isRoomOffline {
			let width = min(columnWidth, maxHeight * 9.0 / 16.0)
			playerSize = CGSize(width: width, height: width * 16.0 / 9.0)
		} else {
			let width = min(columnWidth, maxHeight * 16.0 / 9.0)
			playerSize = CGSize(width: width, height: width * 9.0 / 16.0)
		}
		return LiveRoomWideStageMetrics(panelWidth: panelWidth, columnWidth: columnWidth, playerSize: playerSize)
	}
}

struct LiveRoomStandardHeights: Equatable {
	var header: CGFloat = LivePortraitOverlayMetrics.minimumHeaderHeight
	var input: CGFloat = LivePortraitOverlayMetrics.minimumInputHeight
}

// The inline player stays in its original SwiftUI host. Both sides use this
// layout so a measured title cannot change the player without moving the header.
struct LiveRoomStandardLayout {
	let wide: Bool
	let player: CGRect
	let header: CGRect
	let panel: CGRect
	let inputReserve: CGFloat
	let contentHeight: CGFloat
	let needsOuterScroll: Bool

	@MainActor
	init(size: CGSize, wide: Bool, compactPlayerHeight: CGFloat, portrait: Bool,
		 heights: LiveRoomStandardHeights, hasInfo: Bool, offline: Bool, loggedIn: Bool, focused: Bool,
		 division: CGRect? = nil, horizontalDivision: CGRect? = nil, rtl: Bool = false,
		 safeHorizontalInsets: UIEdgeInsets = .zero, playerHorizontalInsets: UIEdgeInsets = .zero) {
		let panes = DetailSplitPolicy.horizontalPanes(in: CGRect(origin: .zero, size: size),
													  division: horizontalDivision, minimumHeight: 180)
		self.wide = wide && panes == nil
		let live = hasInfo && !offline
		let headerHeight = hasInfo ? heights.header : 0
		let hasInput = live && loggedIn
		if self.wide {
			let metrics = LiveRoomWideStageLayout.metrics(
				in: size, hasRoomInfo: hasInfo, standardHeaderHeight: headerHeight,
				streamIsPortraitContent: portrait, isRoomOffline: offline,
				division: division, rtl: rtl
			)
			let margin = DetailStageLayout.outerMargin
			player = CGRect(origin: CGPoint(x: margin + (metrics.columnWidth - metrics.playerSize.width) / 2,
											 y: margin), size: metrics.playerSize)
			header = CGRect(x: margin, y: player.maxY + AppSpacing.l,
							width: metrics.columnWidth, height: headerHeight)
			panel = CGRect(x: size.width - margin - metrics.panelWidth, y: margin,
						   width: metrics.panelWidth, height: max(0, size.height - 2 * margin))
			inputReserve = hasInput ? heights.input + AppSpacing.m : 0
			contentHeight = size.height
			needsOuterScroll = false
		} else if let panes {
			player = CGRect(x: 0, y: 0, width: size.width, height: panes.primary.height)
			header = CGRect(x: 0, y: panes.companion.minY, width: size.width, height: headerHeight)
			let reservedHeader = hasInfo ? LivePortraitOverlayMetrics.reservedHeader(headerHeight: headerHeight) : 0
			inputReserve = hasInput ? LivePortraitOverlayMetrics.reservedInput(inputHeight: heights.input) : 0
			contentHeight = size.height
			needsOuterScroll = false
			panel = CGRect(x: 0, y: panes.companion.minY + reservedHeader, width: size.width,
						   height: max(0, panes.companion.height - reservedHeader))
		} else {
			let playerLeft = max(0, playerHorizontalInsets.left)
			let playerRight = max(0, playerHorizontalInsets.right)
			let playerWidth = max(0, size.width - playerLeft - playerRight)
			let bodyLeft = max(0, safeHorizontalInsets.left)
			let bodyRight = max(0, safeHorizontalInsets.right)
			let bodyWidth = max(0, size.width - bodyLeft - bodyRight)
			player = CGRect(x: playerLeft, y: 0, width: playerWidth, height: compactPlayerHeight)
			header = CGRect(x: bodyLeft, y: player.maxY, width: bodyWidth, height: headerHeight)
			let minChat = live && !focused ? 2 * LivePortraitOverlayMetrics.minimumInputHeight : 0
			let reservedHeader = hasInfo ? LivePortraitOverlayMetrics.reservedHeader(headerHeight: headerHeight) : 0
			inputReserve = hasInput ? LivePortraitOverlayMetrics.reservedInput(inputHeight: heights.input) : 0
			let minimum = player.height + reservedHeader + minChat + inputReserve
			needsOuterScroll = !focused && minimum > size.height
			contentHeight = max(size.height, minimum)
			panel = CGRect(x: bodyLeft, y: header.maxY, width: bodyWidth,
						   height: max(0, contentHeight - player.height - reservedHeader))
		}
	}
}

// The player reads these measurements without owning either UIKit child.
@MainActor @Observable
final class LiveRoomStageState {
	struct Viewport: Equatable {
		let size: CGSize
		let windowHeight: CGFloat
		let insets: UIEdgeInsets
		var containerInsets: UIEdgeInsets = .zero
		var regularWidth = false
		var division: CGRect? = nil
		var horizontalDivision: CGRect? = nil
		var rtl = false
		var folding = false

		@MainActor static func measure(_ scroll: UIScrollView, window: UIWindow) -> Self {
			// UIScrollView's local origin moves with its content. Stage frames start at zero.
			let region = scroll.activeDivision?.offsetBy(dx: -scroll.bounds.minX, dy: -scroll.bounds.minY)
			return Self(size: scroll.bounds.size, windowHeight: window.bounds.height,
				 insets: window.safeAreaInsets, containerInsets: scroll.playerSafeInsets,
				 regularWidth: scroll.traitCollection.horizontalSizeClass == .regular,
				 division: region.flatMap { $0.height > $0.width ? $0 : nil },
				 horizontalDivision: region.flatMap { $0.width > $0.height ? $0 : nil },
				 rtl: scroll.effectiveUserInterfaceLayoutDirection == .rightToLeft,
				 folding: scroll.usesFoldingDetailLayout)
		}
	}

	private(set) var viewport: Viewport?

	func publishViewport(_ next: Viewport, host: UUID) {
		guard pageHost == host, sceneActive, next != viewport,
			  next.size.width.isFinite, next.size.width > 0,
			  next.size.height.isFinite, next.size.height > 0,
			  next.windowHeight.isFinite, next.windowHeight > 0 else { return }
		viewport = next
	}

	static func canEdit(active: Bool, loggedIn: Bool, offline: Bool, immersive: Bool, hasInfo: Bool) -> Bool {
		active && loggedIn && !offline && (immersive || hasInfo)
	}

	func setInputFocus(_ value: Bool, allowed: Bool) {
		if !value { endEditing() }
		else if allowed { focused = true }
	}

	enum Mode: Equatable {
		case compact, wide, immersive

		var isWide: Bool { self == .wide }

		static func resolve(
			wide: Bool,
			portraitFraming: Bool,
			offline: Bool,
			preference: LiveImmersivePresentationMode = .portraitOnly,
			compactImmersiveEligible: Bool = false
		) -> Self {
			if wide { return .wide }
			guard !offline else { return .compact }
			switch preference {
			case .standard:
				return .compact
			case .portraitOnly:
				return portraitFraming ? .immersive : .compact
			case .alwaysImmersive:
				return (portraitFraming || compactImmersiveEligible) ? .immersive : .compact
			}
		}
	}

	struct Presentation {
		let mode: Mode
		let portrait: Bool
		let portraitFraming: Bool
		let currentSource: Bool
		var immersiveFillsFrame: Bool { mode == .immersive && portrait }
	}

	func presentation(roomID: Int, model: LiveRoomViewModel, player: PlayerViewModel,
					  regular: Bool, size: CGSize, offline: Bool) -> Presentation {
		let current = player.isCurrentPresentationSource(lease: model.playerOwnerLease, source: .live(roomID: roomID))
		let portrait = current && player.portraitPropagation.hasValidVideoGeometry
			? player.isPortraitContent
			: (model.isPortraitHint ?? model.roomInfo?.isPortrait ?? (current && player.isPortraitContent))
		let compactEligible = !regular && viewport?.horizontalDivision == nil &&
			DeviceCapability.usesCompactPortraitVideoFraming
		let framing = compactEligible && portrait
		let divided = VideoDetailLayoutMetrics.dividedStage(
			bounds: CGRect(origin: .zero, size: size), safeArea: .zero, division: viewport?.division,
			regularWidth: regular, rtl: viewport?.rtl ?? false)
		let wide = divided != nil || DetailSplitPolicy.usesSplit(isRegularWidth: regular, containerSize: size)
		let preference = PlayerStagePreferences.shared.snapshot.liveImmersiveMode
		return Presentation(
			mode: .resolve(
				wide: wide,
				portraitFraming: framing,
				offline: offline,
				preference: preference,
				compactImmersiveEligible: compactEligible
			),
			portrait: portrait,
			portraitFraming: framing,
			currentSource: current
		)
	}

	struct OuterLayout {
		let boxHeight: CGFloat
		let windowInsets: UIEdgeInsets
		let safeArea: LivePortraitSafeAreaLayout
		let chrome: LiveHostChromeExtent
		let standard: LiveRoomStandardLayout?
		let frame: CGRect
		let viewportSize: CGSize
		let immersiveFillsFrame: Bool
		var scrolls: Bool { viewportSize.height > 0 && standard?.needsOuterScroll == true }
		var stageHeight: CGFloat {
			guard scrolls, let standard else { return viewportSize.height }
			return max(viewportSize.height, standard.contentHeight)
		}
	}

	func outerLayout(size: CGSize, insets: UIEdgeInsets, window: UIEdgeInsets?, windowHeight: CGFloat?,
					 presentation: Presentation, player: PlayerViewModel, hasInfo: Bool, offline: Bool,
					 loggedIn: Bool, transport: Bool, division: CGRect? = nil,
					 horizontalDivision: CGRect? = nil, rtl: Bool = false,
					 folding: Bool = false, duoCoverBleedRatio: Double = 1.0,
					 fallbackAspectRatio: CGFloat? = nil) -> OuterLayout {
		let horizontalSafe = folding && !presentation.mode.isWide
			? UIEdgeInsets(top: 0, left: max(0, insets.left), bottom: 0, right: max(0, insets.right))
			: .zero
		let playerHorizontal = folding && !presentation.mode.isWide
			? PlayerPlaybackPreferences.duoCoverHorizontalInsets(safeArea: horizontalSafe, bleedRatio: duoCoverBleedRatio)
			: .zero
		let compactWidth = max(0, size.width - playerHorizontal.left - playerHorizontal.right)
		let aspect = (presentation.currentSource ? DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) : nil)
			?? DetailPlayerGeometry.normalizedAspect(fallbackAspectRatio)
		return outerLayout(size: size, insets: insets, window: window, windowHeight: windowHeight,
						   immersive: presentation.mode == .immersive, wide: presentation.mode == .wide,
						   portrait: presentation.portrait, hasInfo: hasInfo, offline: offline,
						   loggedIn: loggedIn, transport: transport, division: division,
						   horizontalDivision: horizontalDivision, rtl: rtl,
						   videoAspectRatio: aspect,
						   safeHorizontalInsets: .zero,
						   playerHorizontalInsets: playerHorizontal) { box in
			DetailPlayerGeometry.expandedVideoHeight(
				containerWidth: compactWidth, primaryColumnWidth: nil, containerHeight: box,
				topSafeArea: window?.top ?? insets.top,
				videoAspectRatio: aspect,
				isPortraitFallback: presentation.portraitFraming)
		}
	}

	func outerLayout(size: CGSize, insets: UIEdgeInsets, window: UIEdgeInsets?, windowHeight: CGFloat?,
					 immersive: Bool, wide: Bool, portrait: Bool, hasInfo: Bool, offline: Bool,
					 loggedIn: Bool, transport: Bool, division: CGRect? = nil,
					 horizontalDivision: CGRect? = nil, rtl: Bool = false,
					 videoAspectRatio: CGFloat? = nil,
					 safeHorizontalInsets: UIEdgeInsets = .zero,
					 playerHorizontalInsets: UIEdgeInsets = .zero,
					 compactHeight: (CGFloat) -> CGFloat) -> OuterLayout {
		let box = windowHeight ?? (size.height + insets.top + insets.bottom)
		let safe = LivePortraitSafeAreaLayout.resolve(
			isImmersivePortrait: immersive, topSafeAreaInset: max(window?.top ?? 0, insets.top),
			physicalBottomSafeAreaInset: immersive ? max(window?.bottom ?? 0, insets.bottom)
				: (window?.bottom ?? insets.bottom), keyboardEffectiveBottomInset: keyboardInset)
		let metrics = portraitHeights.metrics(height: box, layout: safe, hasInput: loggedIn, hasTransport: transport)
		let chrome = safe.hostChromeExtent(metrics: metrics, hasInput: loggedIn, hasTransport: transport)
		let height = wide ? 0 : (immersive ? max(0, box).rounded() : compactHeight(box))
		let standard = immersive ? nil : LiveRoomStandardLayout(
			size: size, wide: wide, compactPlayerHeight: height, portrait: portrait,
			heights: standardHeights, hasInfo: hasInfo, offline: offline, loggedIn: loggedIn, focused: focused,
			division: division, horizontalDivision: horizontalDivision, rtl: rtl,
			safeHorizontalInsets: safeHorizontalInsets, playerHorizontalInsets: playerHorizontalInsets)
		let immersiveFills = immersive && portrait
		let frame: CGRect
		if let standard {
			frame = standard.player
		} else if immersiveFills {
			frame = CGRect(x: 0, y: 0, width: size.width, height: height)
		} else {
			let aspect = max(videoAspectRatio ?? (16.0 / 9.0), 1.0)
			let videoHeight = min(height, max(0, (size.width / aspect).rounded()))
			let headerClearance = max(portraitHeights.header, 56)
			let topClearance = safe.topOverlayPadding + headerClearance + 10
			let bottomClearance = chrome.bottom + 12
			let clearSpan = max(0, height - topClearance - bottomClearance)
			let idealY = clearSpan >= videoHeight
				? topClearance + (clearSpan - videoHeight) * 0.35
				: topClearance
			let maxY = max(safe.topOverlayPadding, height - videoHeight)
			let clampedY = min(max(idealY, safe.topOverlayPadding), maxY).rounded()
			frame = CGRect(x: 0, y: clampedY, width: size.width, height: videoHeight)
		}
		return OuterLayout(boxHeight: box, windowInsets: window ?? insets,
						   safeArea: safe, chrome: chrome, standard: standard, frame: frame,
						   viewportSize: size, immersiveFillsFrame: immersiveFills)
	}

	let broadcaster = LiveRoomBroadcasterObservation()
	@ObservationIgnored private var focusChanged: (@MainActor (Bool) -> Void)?
	@ObservationIgnored private(set) var focusUpdate: Task<Void, Never>?

	func configureInput(allowed: Bool, onFocus: @escaping @MainActor (Bool) -> Void) {
		focusChanged = onFocus
		focusUpdate?.cancel()
		focusUpdate = nil
		guard !allowed, focused || keyboardInset != 0 else { return }
		// Avoid publishing during updateUIViewController; a replacement layout can restore eligibility.
		focusUpdate = Task { @MainActor [weak self] in
			guard !Task.isCancelled else { return }
			self?.endEditing()
		}
	}

	@ObservationIgnored private var routeLoad: Task<Void, Never>?
	@ObservationIgnored private var visible = false

	func appear() { visible = true }

	@ObservationIgnored private var pageHost: UUID?
	@ObservationIgnored private var sceneActive = false

	struct ScrollFeedback: Equatable {
		let offset: CGFloat
		let viewport: CGSize
		let content: CGSize
	}


	func ownsPage(_ id: UUID) -> Bool { pageHost == id }

	var acceptsQualityChange: Bool { visible && sceneActive && routeLoad != nil }

	func attachPage(_ host: UUID) {
		pageHost = host
	}

	func updateScene(_ active: Bool, host: UUID, enter: () -> Void) {
		guard pageHost == host else { return }
		let wasActive = sceneActive
		sceneActive = active
		if active, !visible { enter() }
		if !active, wasActive { sceneInactive() }
	}

	@discardableResult
	func removePage(_ host: UUID, leave: @escaping @MainActor (Bool) -> Void) -> Task<Void, Never> {
		// A replacement controller can bind the same state during dismantling.
		Task { @MainActor [self] in
			finishRemoval(host, leave: leave)
		}
	}

	private func finishRemoval(_ host: UUID, leave: (Bool) -> Void) {
		guard pageHost == host else { return }
		pageHost = nil
		let foreground = sceneActive
		sceneActive = false
		if visible { leave(foreground) }
	}

	@ObservationIgnored private var routeRevision: UInt64 = 0
	@ObservationIgnored private var routeAdmission: (@MainActor () -> Bool)?
	@ObservationIgnored private var routeChanged: (@MainActor (Bool) -> Void)?

	func observeRoute(admitted: @escaping @MainActor () -> Bool,
					  activate: @escaping @MainActor () async -> Void,
					  depart: @escaping @MainActor () -> Void) {
		guard visible else { return }
		routeAdmission = admitted
		routeChanged = { [weak self] active in
			self?.updateRoute(active: active, activate: activate, depart: depart)
		}
		readRoute()
	}

	private func readRoute() {
		guard visible, let routeAdmission else { return }
		routeRevision &+= 1
		let revision = routeRevision
		let active = withObservationTracking {
			routeAdmission()
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.routeRevision == revision else { return }
				self.readRoute()
			}
		}
		routeChanged?(active)
	}

	func updateRoute(active: Bool, activate: @escaping @MainActor () async -> Void,
					 depart: () -> Void) {
		guard visible, active != (routeLoad != nil) else { return }
		if active {
			routeLoad = Task { @MainActor in
				guard !Task.isCancelled else { return }
				await activate()
			}
		} else {
			routeLoad?.cancel()
			routeLoad = nil
			endEditing()
			depart()
		}
	}

	func sceneInactive() {
		endEditing()
		draft.cancelSend()
	}

	func disappear(foreground: Bool, endPlayback: () -> Bool) {
		guard visible else { return }
		visible = false
		routeRevision &+= 1
		routeAdmission = nil
		routeChanged = nil
		broadcaster.stop()
		focusUpdate?.cancel()
		focusChanged = nil
		routeLoad?.cancel()
		routeLoad = nil
		endEditing()
		guard foreground, endPlayback() else { return }
		draft.cancelSend()
	}

	let scale = LiveRoomStageController.ImmersiveScale()
	private(set) var draft = LiveDanmakuDraftModel()
	var focused = false {
		didSet {
			if oldValue != focused { focusChanged?(focused) }
		}
	}
	var keyboardInset: CGFloat = 0
	var standardHeights = LiveRoomStandardHeights()
	var portraitHeights = LivePortraitChromeHeights()

	func endEditing() {
		focused = false
		keyboardInset = 0
	}

	func resetAccount() {
		endEditing()
		draft.cancelSend()
		draft = LiveDanmakuDraftModel()
	}
}

private final class LiveStageScrollView: UIScrollView {
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self && !isScrollEnabled ? nil : hit
	}
}

private final class LiveRoomStageSurface: UIView {
	weak var content: UIView?
	let navigation = LiveRoomInlineNavigationView()
	var feedback: UIContentUnavailableView?
	var playerFrame: CGRect = .zero

	override func layoutSubviews() {
		super.layoutSubviews()
		var frame = playerFrame
		if effectiveUserInterfaceLayoutDirection == .rightToLeft {
			frame.origin.x = bounds.width - frame.maxX
		}
		navigation.frame = frame
		navigation.featherSize = CGSize(width: frame.width, height: min(76, frame.height))
		feedback?.frame = frame
	}

	func clearOverlays() {
		navigation.configure(actions: nil, hasExitChrome: false, controlsVisible: false)
		feedback?.removeFromSuperview()
		feedback = nil
	}
	var sceneChanged: ((Bool) -> Void)?
	private weak var observedScene: UIWindowScene?

	override func didMoveToWindow() {
		super.didMoveToWindow()
		// A temporary removal during scrolling or reparenting isn't a page exit.
		guard let scene = window?.windowScene else { return }
		if observedScene !== scene {
			let center = NotificationCenter.default
			center.removeObserver(self, name: UIScene.didActivateNotification, object: observedScene)
			center.removeObserver(self, name: UIScene.willDeactivateNotification, object: observedScene)
			observedScene = scene
			for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
				center.addObserver(self, selector: #selector(sceneEvent(_:)), name: name, object: scene)
			}
		}
		sceneChanged?(scene.activationState == .foregroundActive)
	}

	@objc private func sceneEvent(_ notification: Notification) {
		guard let scene = notification.object as? UIWindowScene, scene === observedScene,
			  window?.windowScene === scene || notification.name == UIScene.willDeactivateNotification else { return }
		sceneChanged?(notification.name == UIScene.didActivateNotification)
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		guard hit === content, hit != nil else { return hit === self ? nil : hit }
		// The child's transparent root sits above the player overlays.
		if let button = navigation.hitTest(navigation.convert(point, from: self), with: event) {
			return button
		}
		guard let feedback else { return nil }
		return feedback.hitTest(feedback.convert(point, from: self), with: event)
	}
}

@MainActor
final class LiveRoomStageController: UIViewController, UIScrollViewDelegate {
	func configureInput(state: LiveRoomStageState, allowed: Bool, immersive: Bool,
						model: LiveRoomViewModel, player: PlayerViewModel) {
		let lease = model.playerOwnerLease
		state.configureInput(allowed: allowed) { [weak self, weak state, weak model, weak player] focused in
			guard immersive, let state, self?.state === state, let player, let lease,
				  model?.playerOwnerLease == lease, player.isCurrentOwner(lease),
				  !player.isFullscreenPresentationActive else { return }
			if focused {
				if !player.showControls { player.showControls = true }
			} else {
				player.scheduleHideControls()
			}
		}
	}

	// Keep the snapshot across child replacement and stage dismantling before route exit.
	@MainActor final class ImmersiveScale {
		private var saved: (lease: PlayerOwnerLease, mode: VideoScaleMode)?
		private var pending: Task<Void, Never>?

		func enter(_ lease: PlayerOwnerLease, mode: VideoScaleMode) -> VideoScaleMode? {
			guard saved?.lease != lease else { return nil }
			saved = (lease, mode)
			return .fill
		}

		func restore(_ lease: PlayerOwnerLease?, current: PlayerOwnerLease?) -> VideoScaleMode? {
			pending?.cancel()
			pending = nil
			defer { saved = nil }
			guard let saved, saved.lease == lease, current == nil || current == lease else { return nil }
			return saved.mode
		}

		func update(stage: LiveRoomStageController, immersive: Bool, lease: PlayerOwnerLease?, player: PlayerViewModel) {
			pending?.cancel()
			pending = Task { @MainActor [weak self, weak stage] in
				guard !Task.isCancelled, let self, stage?.state?.scale === self else { return }
				self.pending = nil
				guard let lease, player.isCurrentOwner(lease) else {
					self.saved = nil
					return
				}
				let mode = immersive && !player.isFullscreenPresentationActive
					? self.enter(lease, mode: player.scaleMode)
					: self.restore(lease, current: player.currentOwnerLease)
				if let mode { player.scaleMode = mode }
			}
		}
	}

	func updateScale(state: LiveRoomStageState, immersive: Bool, lease: PlayerOwnerLease?, player: PlayerViewModel) {
		state.scale.update(stage: self, immersive: immersive, lease: lease, player: player)
	}

	private let surface = LiveRoomStageSurface()
	private let scroll = LiveStageScrollView()
	private let slot = UIView()
	private let viewport = PlayerViewportController()
	private var ambientTap: UITapGestureRecognizer?
	private weak var tapPlayer: PlayerViewModel?
	private var playbackAttached = false

	func applyPlayback(_ configuration: PlayerViewportController.Configuration?, target: PlayerViewportTarget,
					   apply: (PlayerViewportController, PlayerViewportController.Configuration) -> Void) {
		guard target.controller === viewport else { return }
		guard let configuration else {
			if playbackAttached { viewport.detach() }
			playbackAttached = false
			return
		}
		playbackAttached = true
		apply(viewport, configuration)
	}
	private let placeholder = PlayerStageArtworkView()
	private weak var target: PlayerViewportTarget?
	private var outerLayout: LiveRoomStageState.OuterLayout?
	private var geometryUpdate: Task<Void, Never>?
	private var reportSlot: (() -> Void)?

	func mountPlayer(target: PlayerViewportTarget, outer: LiveRoomStageState.OuterLayout,
					 player: PlayerViewModel, room: LiveRoomViewModel, roomID: Int,
					 routeActive: Bool, active: Bool, scale: CGFloat) {
		loadViewIfNeeded()
		outerLayout = outer
		tapPlayer = player
		ambientTap?.isEnabled = active && outer.standard == nil && !outer.immersiveFillsFrame
		let radius = outer.standard?.wide == true ? DetailStageLayout.playerCornerRadius : 0
		if viewport.parent == nil {
			scroll.insertSubview(slot, belowSubview: surface)
			slot.overrideUserInterfaceStyle = .dark
			slot.layer.cornerCurve = .continuous
			addChild(viewport)
			slot.addSubview(viewport.view)
			placeholder.isUserInteractionEnabled = false
			placeholder.accessibilityElementsHidden = true
			slot.addSubview(placeholder)
			viewport.didMove(toParent: self)
		}
		if self.target !== target {
			if self.target?.controller === viewport { self.target?.controller = nil }
			self.target = target
			target.controller = viewport
		}
		let covered = PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: room.playerOwnerLease)
		let displaying = routeActive && !covered
		slot.layer.cornerRadius = radius
		slot.clipsToBounds = radius > 0
		slot.backgroundColor = covered || !routeActive || outer.immersiveFillsFrame ? .black : .clear
		slot.isUserInteractionEnabled = active && displaying
		viewport.view.isHidden = !displaying
		placeholder.isHidden = routeActive
		if !routeActive {
			if let still = player.outgoingRouteStill(for: PlayerViewModel.liveOwner(roomID)) {
				placeholder.showStill(still, blackGround: true)
			} else {
				placeholder.firstFrame().configure(
					.init(url: room.roomInfo?.coverURL(for: .roomPoster), viewport: nil, portraitImmersive: false),
					scale: scale, reduceMotion: true, buffering: false, reports: false,
					display: .centerOverlay, mode: .live, speed: 0, accent: .biliAccent)
			}
		} else {
			placeholder.detach()
		}
		let owner = room.playerOwnerLease
		reportSlot = { [weak self, weak player, weak room] in
			guard let self, let player, routeActive, let owner, room?.playerOwnerLease == owner,
				  player.isCurrentOwner(owner), self.target?.controller === self.viewport,
				  self.slot.window?.windowScene?.activationState == .foregroundActive else { return }
			if player.isFullscreenPresentationActive {
				player.noteInlineSlotGeometry(from: self.slot, cornerRadius: radius)
			} else if displaying, player.surfaceLease(matching: owner, role: .inline) != nil {
				player.refreshInlineVideoRect()
			}
		}
		scroll.isUserInteractionEnabled = active
		scroll.isScrollEnabled = outer.scrolls && active
		scroll.clipsToBounds = outer.scrolls
		updateScrolling(enabled: outer.scrolls, active: active) { [weak self] in
			self?.scroll.setContentOffset(.zero, animated: false)
		}
		view.setNeedsLayout()
	}

	private func layoutStage() {
		let size = scroll.bounds.size
		guard size.width > 0, size.height > 0 else { return }
		let height = scrolling ? max(size.height, outerLayout?.stageHeight ?? 0) : size.height
		let content = CGSize(width: size.width, height: height)
		if scroll.contentSize != content { scroll.contentSize = content }
		surface.frame = CGRect(origin: .zero, size: content)
		guard let outerLayout else { return }
		var frame = outerLayout.frame
		if outerLayout.standard?.wide == true, scroll.effectiveUserInterfaceLayoutDirection == .rightToLeft {
			frame.origin.x = size.width - frame.maxX
		}
		slot.frame = frame
		viewport.view.frame = slot.bounds
		placeholder.frame = slot.bounds
		scrollViewDidScroll(scroll)
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard scrollView === scroll, outerLayout != nil else { return }
		receiveScroll(.init(offset: scroll.contentOffset.y, viewport: scroll.bounds.size, content: scroll.contentSize))
		scheduleGeometry()
	}

	private func scheduleGeometry() {
		guard reportSlot != nil, geometryUpdate == nil else { return }
		geometryUpdate = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			self.geometryUpdate = nil
			self.reportSlot?()
		}
	}

	func removePlayer() {
		playbackAttached = false
		geometryUpdate?.cancel()
		geometryUpdate = nil
		reportSlot = nil
		outerLayout = nil
		if target?.controller === viewport { target?.controller = nil }
		target = nil
		placeholder.detach()
		guard viewport.parent === self else { return }
		viewport.willMove(toParent: nil)
		viewport.view.removeFromSuperview()
		viewport.removeFromParent()
		slot.removeFromSuperview()
	}

	func updatePlayerOverlays(outer: LiveRoomStageState.OuterLayout, active: Bool, offline: Bool,
							  player: PlayerViewModel, model: LiveRoomViewModel,
							  navigation: PlayerPageNavigationActions, retry: @escaping @MainActor () -> Void) {
		guard active else { surface.clearOverlays(); return }
		surface.playerFrame = outer.frame
		surface.setNeedsLayout()
		let standard = outer.standard != nil
		let hasExit = standard && !offline && model.streamUnavailable == nil && model.error == nil
			&& PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
				player: player, lease: model.playerOwnerLease, expectedMode: .live)
		surface.navigation.configure(actions: standard ? navigation : nil, hasExitChrome: hasExit,
									  controlsVisible: standard && (player.showControls || player.playbackEnded))
		let radius = outer.standard?.wide == true ? DetailStageLayout.playerCornerRadius : 0
		surface.navigation.layer.cornerRadius = radius
		let config: UIContentUnavailableConfiguration?
		if PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: model.playerOwnerLease) {
			config = nil
		} else if let refusal = model.streamUnavailable {
			config = LiveRoomFeedback.unavailable(refusal)
		} else if offline {
			config = LiveRoomFeedback.unavailable(.roomOffline)
		} else if let error = model.error, player.error == nil {
			config = LiveRoomFeedback.failure(message: error, canRetry: !model.isLoading, onRetry: retry)
		} else {
			config = nil
		}
		guard let config else {
			surface.feedback?.removeFromSuperview()
			surface.feedback = nil
			return
		}
		let feedback = surface.feedback ?? LiveRoomFeedback.makeView()
		if surface.feedback == nil {
			surface.feedback = feedback
			surface.insertSubview(feedback, belowSubview: surface.navigation)
		}
		feedback.clipsToBounds = true
		feedback.layer.cornerCurve = .continuous
		feedback.layer.cornerRadius = radius
		feedback.configuration = config
	}
	private var page: (id: UUID, state: LiveRoomStageState, leave: @MainActor (Bool) -> Void)?

	func bindRoom(state: LiveRoomStageState, model: LiveRoomViewModel, player: PlayerViewModel,
				  accounts: AccountManager, auth: AuthManager, coordinator: AppCoordinator,
				  roomID: Int, position: PlayerRoutePosition?) {
		bindPage(state: state, enter: {
			state.enter(model: model, accounts: accounts, auth: auth)
			state.bindRoute(roomID: roomID, model: model, player: player) {
				coordinator.isActivePlayerRoute(.live(roomID), position: position)
			}
		}, leave: { foreground in
			state.leave(foreground: foreground, model: model, player: player)
		})
	}

	func bindPage(state: LiveRoomStageState, enter: @escaping @MainActor () -> Void,
				  leave: @escaping @MainActor (Bool) -> Void) {
		guard page?.state !== state else { return }
		detachPage()
		let id = UUID()
		page = (id, state, leave)
		state.attachPage(id)
		surface.sceneChanged = { [weak self] active in
			guard let self, self.page?.id == id, state.ownsPage(id) else { return }
			state.updateScene(active, host: id, enter: enter)
			self.setScrollSceneActive(active)
			self.standard?.chat.sceneActive = active
			self.portrait?.chat.sceneActive = active
			if active {
				self.scroll.setNeedsLayout()
				self.scheduleViewport()
				self.scheduleGeometry()
			} else {
				self.viewportUpdate?.cancel()
				self.viewportUpdate = nil
				self.geometryUpdate?.cancel()
				self.geometryUpdate = nil
			}
		}
		if let scene = surface.window?.windowScene {
			surface.sceneChanged?(scene.activationState == .foregroundActive)
		}
	}

	private var measuresViewport = false
	private var viewportUpdate: Task<Void, Never>?

	func updateViewport(active: Bool, fullscreen: Bool) -> Bool {
		// The first measurement cannot depend on a mounted player or admitted route.
		loadViewIfNeeded()
		let ready = page?.state.viewport != nil
		measuresViewport = (active || !ready) && !(fullscreen && DeviceCapability.supportsOrientationLock)
		scheduleViewport()
		return ready
	}

	private func scheduleViewport() {
		guard let host = page?.id, scrollSceneActive, viewportUpdate == nil,
			  measuresViewport, scroll.window != nil else { return }
		viewportUpdate = Task { @MainActor [weak self] in
			guard let self, !Task.isCancelled else { return }
			viewportUpdate = nil
			guard let page, page.id == host, scrollSceneActive,
				  measuresViewport, let window = scroll.window,
				  window.windowScene?.activationState == .foregroundActive else { return }
			page.state.publishViewport(.measure(scroll, window: window), host: page.id)
		}
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		scheduleViewport()
		scheduleGeometry()
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		scheduleViewport()
	}

	private var scrolling = false
	private var scrollSceneActive = false
	private var resetTarget: (@MainActor () -> Void)?
	private var needsReset = false
	private var feedback: LiveRoomStageState.ScrollFeedback?
	private(set) var returnToTop: Task<Void, Never>?

	func receiveScroll(_ next: LiveRoomStageState.ScrollFeedback) {
		guard next.offset.isFinite, next.viewport.width > 0, next.viewport.height > 0 else { return }
		let previous = feedback
		feedback = next
		guard !scrolling else { return }
		if abs(next.offset) <= 0.5 {
			needsReset = false
			returnToTop?.cancel()
			returnToTop = nil
		} else if previous?.viewport != next.viewport || previous?.content != next.content
					|| abs(previous?.offset ?? 0) <= 0.5 {
			// Retry only on a new displacement or a changed layout, never on every scroll tick.
			needsReset = true
			scheduleReturnToTop()
		}
	}

	func setScrollSceneActive(_ active: Bool) {
		if active, !scrollSceneActive, !scrolling, let feedback, abs(feedback.offset) > 0.5 {
			needsReset = true
		}
		scrollSceneActive = active
		if active {
			scheduleReturnToTop()
		} else {
			returnToTop?.cancel()
			returnToTop = nil
		}
	}

	func updateScrolling(enabled: Bool, active: Bool = true, reset: @escaping @MainActor () -> Void) {
		let returning = !enabled && active && resetTarget == nil
		resetTarget = enabled || !active ? nil : reset
		if !enabled && scrolling {
			needsReset = feedback.map { abs($0.offset) > 0.5 } ?? true
		} else if returning, let feedback {
			needsReset = abs(feedback.offset) > 0.5
		}
		scrolling = enabled
		if enabled || !active {
			if enabled { needsReset = false }
			returnToTop?.cancel()
			returnToTop = nil
		} else {
			scheduleReturnToTop()
		}
	}

	private func scheduleReturnToTop() {
		guard scrollSceneActive, needsReset, resetTarget != nil, returnToTop == nil else { return }
		// Wait until the locked viewport has replaced the tall content.
		returnToTop = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self else { return }
			self.returnToTop = nil
			if let page = self.page {
				guard page.state.ownsPage(page.id),
					  self.surface.window?.windowScene?.activationState == .foregroundActive else { return }
			}
			guard self.needsReset, let reset = self.resetTarget else { return }
			self.needsReset = false
			reset()
		}
	}

	func detachPage() {
		// A reused stage must not inherit the previous room's scroll position.
		scroll.isScrollEnabled = false
		scroll.setContentOffset(.zero, animated: false)
		viewportUpdate?.cancel()
		viewportUpdate = nil
		measuresViewport = false
		resetTarget = nil
		feedback = nil
		needsReset = false
		scrollSceneActive = false
		returnToTop?.cancel()
		returnToTop = nil
		scrolling = false
		guard let page else { return }
		self.page = nil
		tapPlayer = nil
		ambientTap?.isEnabled = false
		surface.sceneChanged = nil
		page.state.removePage(page.id, leave: page.leave)
	}
	private var keyboardUpdate: Task<Void, Never>?
	private weak var state: LiveRoomStageState?
	private(set) var standard: LiveRoomStandardController?
	private(set) var portrait: LiveRoomPortraitController?

	override func loadView() {
		view = scroll
		scroll.trackDivisionLayout()
		scroll.registerForTraitChanges([UITraitHorizontalSizeClass.self]) { [weak self] (_: UIScrollView, _: UITraitCollection) in
			self?.scheduleViewport()
		}
		scroll.delegate = self
		// Leave status-bar taps to the embedded chat table.
		scroll.scrollsToTop = false
		scroll.contentInsetAdjustmentBehavior = .never
		scroll.showsVerticalScrollIndicator = false
		scroll.showsHorizontalScrollIndicator = false
		scroll.delaysContentTouches = false
		scroll.isScrollEnabled = false
		let tap = UITapGestureRecognizer(target: self, action: #selector(handleAmbientBackdropTap(_:)))
		tap.cancelsTouchesInView = false
		tap.isEnabled = false
		scroll.addGestureRecognizer(tap)
		ambientTap = tap
		scroll.addSubview(surface)
		surface.backgroundColor = .clear
		surface.isOpaque = false
		surface.navigation.isHidden = true
		surface.navigation.clipsToBounds = true
		surface.navigation.layer.cornerCurve = .continuous
		surface.addSubview(surface.navigation)
		// Track the keyboard in this room's coordinates, even when SwiftUI
		// ignores the keyboard safe area for full-bleed video.
		let guide = surface.keyboardLayoutGuide
		guide.usesBottomSafeArea = false
		let marker = UILayoutGuide()
		surface.addLayoutGuide(marker)
		NSLayoutConstraint.activate([
			marker.topAnchor.constraint(equalTo: guide.topAnchor),
			marker.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
			marker.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
			marker.widthAnchor.constraint(equalToConstant: 0),
		])
	}

	func showStandard(state: LiveRoomStageState) -> LiveRoomStandardController {
		if let standard, self.state === state { return standard }
		unbind()
		let child = LiveRoomStandardController()
		child.chat.sceneActive = page == nil || scrollSceneActive
		standard = child
		install(child, state: state)
		return child
	}

	func showPortrait(state: LiveRoomStageState) -> LiveRoomPortraitController {
		if let portrait, self.state === state { return portrait }
		unbind()
		let child = LiveRoomPortraitController()
		child.chat.sceneActive = page == nil || scrollSceneActive
		portrait = child
		install(child, state: state)
		return child
	}

	private func install(_ child: UIViewController, state: LiveRoomStageState) {
		loadViewIfNeeded()
		self.state = state
		// A layout switch can arrive after a resize but before UIKit's next layout pass.
		// Size the hit-testing surface before the incoming child inherits its bounds.
		layoutStage()
		addChild(child)
		child.view.frame = surface.bounds
		child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		surface.content = child.view
		surface.addSubview(child.view)
		child.didMove(toParent: self)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		if let page, page.state.viewport == nil, scrollSceneActive, measuresViewport,
		   let window = scroll.window, window.windowScene?.activationState == .foregroundActive,
		   scroll.bounds.width > 0, scroll.bounds.height > 0 {
			page.state.publishViewport(.measure(scroll, window: window), host: page.id)
		}
		layoutStage()
		scheduleViewport()
		keyboardUpdate?.cancel()
		guard let state, let portrait, state.focused, surface.window != nil else { return }
		let inset = LivePortraitKeyboardLayout.effectiveBottomInset(
			physicalBottomInset: 0, keyboardFrame: surface.keyboardLayoutGuide.layoutFrame,
			containerFrame: surface.bounds
		)
		guard state.keyboardInset != inset else { return }
		keyboardUpdate = Task { @MainActor [weak self, weak portrait] in
			guard !Task.isCancelled, let portrait, self?.portrait === portrait, state.focused else { return }
			state.keyboardInset = inset
		}
	}

	@objc private func handleAmbientBackdropTap(_ sender: UITapGestureRecognizer) {
		guard sender.state == .ended,
			  let outerLayout, outerLayout.standard == nil, !outerLayout.immersiveFillsFrame,
			  state?.focused != true, let tapPlayer else { return }
		let point = sender.location(in: scroll)
		guard !slot.frame.contains(point) else { return }
		let surfacePoint = surface.convert(point, from: scroll)
		guard surface.hitTest(surfacePoint, with: nil) == nil else { return }
		tapPlayer.showControls.toggle()
		if tapPlayer.showControls { tapPlayer.scheduleHideControls() }
	}

	func unbind() {
		surface.clearOverlays()
		keyboardUpdate?.cancel()
		keyboardUpdate = nil
		// Clear focus callbacks before resigning the outgoing field. The next
		// controller can then take over the same draft and first-responder intent.
		standard?.unbind()
		portrait?.unbind()
		for child in children where child !== viewport {
			child.willMove(toParent: nil)
			child.view.removeFromSuperview()
			child.removeFromParent()
		}
		surface.content = nil
		standard = nil
		portrait = nil
		state = nil
	}
}

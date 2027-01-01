import Observation
import SwiftUI
import UIKit
import SwiftData

@MainActor
final class OfflineSlotGeometry {
	weak var controller: OfflinePlayerSessionController?
	private weak var slot: UIView?
	private weak var lastWindow: UIWindow?
	private var lastFrame: CGRect?

	func bind(_ view: UIView) {
		if slot !== view { lastFrame = nil }
		slot = view
		controller?.scheduleSlotRefresh()
	}

	func unbind(_ view: UIView) {
		guard slot === view else { return }
		slot = nil
		lastFrame = nil
	}

	func changed(in window: UIWindow) -> Bool {
		guard let slot, slot.window === window else { return false }
		let frame = slot.convert(slot.bounds, to: window)
		guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite,
			  frame.width > 1, frame.height > 1,
			  window !== lastWindow || frame != lastFrame else { return false }
		lastWindow = window
		lastFrame = frame
		return true
	}
}

@MainActor
final class OfflineNeighbourDrag {
	weak var surface: OfflineNeighbourSurface?
	weak var slot: UIView?
	private(set) var offset: CGFloat = 0

	func move(to value: CGFloat) {
		offset = value
		UIView.performWithoutAnimation {
			self.slot?.transform = CGAffineTransform(translationX: 0, y: value)
			self.surface?.moveCovers(to: value)
		}
	}

	func reconcileLayout(_ reducer: PortraitPagingReducer, playerOffset: PortraitDragOffsetBox) {
		// Live translation bypasses the reducer until settlement. Width alone doesn't cancel it.
		guard reducer.phase != .dragging else { return }
		if playerOffset.y != reducer.offset { playerOffset.y = reducer.offset }
		if offset != reducer.offset { move(to: reducer.offset) }
	}
}

final class OfflineNeighbourSurface: UIView {
	private weak var drag: OfflineNeighbourDrag?
	private var pageSize: CGSize = .zero
	private var pageStride: CGFloat = 0

	func bind(_ next: OfflineNeighbourDrag) {
		if drag?.surface === self { drag?.surface = nil }
		drag = next
		next.surface = self
	}

	func moveCovers(to offset: CGFloat) {
		for case let cover as PortraitPagerCoverView in subviews {
			cover.frame = Self.coverFrame(size: pageSize, stride: pageStride,
										  offset: offset, previous: cover.tag == 1)
		}
	}

	static func coverFrame(size: CGSize, stride: CGFloat, offset: CGFloat, previous: Bool) -> CGRect {
		let distance = stride > 0 ? stride : size.height
		return CGRect(origin: CGPoint(x: 0, y: offset + (previous ? -distance : distance)), size: size)
	}

	func update(previous: OfflinePortraitPagingItem?, next: OfflinePortraitPagingItem?,
				size: CGSize, budget: CGSize, stride: CGFloat, offset: CGFloat, scale: CGFloat) {
		pageSize = size
		pageStride = stride
		for (index, item) in [previous, next].enumerated() {
			let existing = viewWithTag(index + 1) as? PortraitPagerCoverView
			guard let preview = item?.preview else {
				existing?.detach()
				existing?.removeFromSuperview()
				continue
			}
			let cover = existing ?? PortraitPagerCoverView()
			if existing == nil {
				cover.tag = index + 1
				cover.frame = Self.coverFrame(size: size, stride: stride, offset: offset, previous: index == 0)
				addSubview(cover)
			}
			cover.configure(url: preview.coverSource.url(preferring: .mobileVariant),
							pageSize: size, budget: budget, scale: scale,
							metadata: .init(title: preview.title, owner: preview.ownerName, avatar: "", showsDock: true))
		}
	}

	func detach() {
		if drag?.surface === self { drag?.surface = nil }
		drag = nil
		for case let cover as PortraitPagerCoverView in subviews {
			cover.detach()
			cover.removeFromSuperview()
		}
	}
}

@MainActor
final class OfflinePlayerSessionController: UIViewController, UIKitCollectionControllable {
	private var nativeMotion: AppMotionPreferences?
	private var hostActive = true

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		hostActive = environment.isActive
		syncFallbackDanmakuActivity()
		guard catalog != nil, !retired, environment.isActive else { return }
		scheduleRefresh()
	}

	func updateMotion(_ motion: AppMotionPreferences, environment: AppServiceEnvironment) {
		guard !retired else { return }
		playbackEnvironment = environment
		nativeMotion = motion
		scheduleRefresh()
	}
	// Capture once so the slot, metadata and covers use the same observation pass.
	@MainActor
	struct Stage {
		var layout: OfflinePlayerLayout
		let content: OfflinePlayerPageContent
		let compact: Bool
		let previous: OfflinePortraitPagingItem?
		let next: OfflinePortraitPagingItem?
		let budget: CGSize
		let stride: CGFloat
		let offset: CGFloat

		struct FallbackDanmakuTarget: Equatable {
			let cid: Int
			let folderURL: URL
		}

		let live: Bool
		let placeholder: VideoDetailSurfaceView.Mode
		let danmaku: FallbackDanmakuTarget?
		let danmakuEnabled: Bool

		init(_ source: OfflinePlayerSession, danmakuEnabled: Bool = false) {
			self.danmakuEnabled = danmakuEnabled
			let mode = source.stage
			let size = source.inlineContainerSize
			let viewport = size.width > 1 && size.height > 1 ? size : WindowMetricsFallback.currentSize
			let layout = source.stageLayout(size: viewport, stage: mode)
			self.layout = layout
			compact = !layout.isSplit && (mode == .inline || mode == .immersive)
			content = source.pageContent(item: source.item, stage: mode, layout: layout)
			let neighbours = source.pagingNeighbours
			previous = neighbours.previous
			next = neighbours.next
			budget = source.pagingReducer.coverResolutionBudget
			stride = source.pagingReducer.containerHeight
			offset = source.neighbourOffset
			let active = source.isActiveOfflineRoute
			live = source.ownsPlayback && !source.hostOwnsInlineSurface && source.item != nil && source.page.assetValid
			placeholder = active ? .hosted
				: (source.player.outgoingRouteStill(for: source.owner).map(VideoDetailSurfaceView.Mode.still)
					?? .cover(source.item.flatMap { OfflineDetailSnapshot.coverURL(for: $0)?.absoluteString }))
			if live, let item = source.item, source.showsFallbackDanmaku(enabled: danmakuEnabled) {
				danmaku = FallbackDanmakuTarget(cid: item.cid, folderURL: item.folderURL)
			} else {
				danmaku = nil
			}
		}
	}

	private struct FallbackDanmakuState {
		let aid: Int
		let cid: Int
		let folderURL: URL
		let scaleMode: VideoScaleMode
		let resolution: String
		let isPortraitContent: Bool
		let isFullscreen: Bool
		let playback: OfflineDanmakuHostView.PlaybackSnapshot
	}

	private var modelContext: ModelContext?
	private var catalog: DownloadCatalog?
	private var refreshPending = false
	let page = OfflinePlayerPageController()
	private let covers = OfflineNeighbourSurface()
	private let target: PlayerViewportTarget
	private let viewport = PlayerViewportController()
	private let slot = UIView()
	private let probe = InlineSlotProbeView(cornerRadius: 0)
	private let navigation = OfflineNavigationView()
	private let placeholder = VideoDetailSurfaceView(frame: .zero)
	private var danmaku: OfflineDanmakuHostView?
	private var fallbackDanmakuTarget: Stage.FallbackDanmakuTarget?
	private let fallbackDanmakuBinder = ObservationBinder<FallbackDanmakuState?>()
	private let attachment = UUID()
	private let session: OfflinePlayerSession
	private let exportSheet = DownloadExportSheet()
	private var retired = false
	private weak var lastScene: UIWindowScene?
	private var sceneActive: Bool {
		guard let scene = viewIfLoaded?.window?.windowScene ?? lastScene else { return true }
		return scene.activationState == .foregroundActive
	}
	private var displayedStage: Stage?
	private let backdrop = PlayerAmbientArtworkView()
	private let topSafeAreaBar = UIView()
	private var observingBackdrop = false
	private var previousNavigationBarHidden: Bool?
	private var pendingInteractiveAppearance = false
	private var statusBarHidden = false
	private var usesDarkStatusBar = false
	private var showsBlackTopSafeArea = false

	init(session: OfflinePlayerSession, target: PlayerViewportTarget? = nil) {
		self.session = session
		self.target = target ?? PlayerViewportTarget()
		super.init(nibName: nil, bundle: nil)
		navigationItem.largeTitleDisplayMode = .never
		session.onRequestExport = { [weak self] file, title in
			self?.presentOfflineExport(file: file, title: title)
		}
	}

	private func presentOfflineExport(file: DownloadFileSnapshot, title: String) {
		guard !retired, presentedViewController == nil else { return }
		let exports = DownloadExportCoordinator.shared
		guard !exports.hasActiveOperation else { return }
		do {
			let source = try exports.source(snapshot: file, title: title)
			exportSheet.present(source, file: file, from: self)
		} catch {
			present(downloadExportErrorAlert(error.localizedDescription), animated: true)
		}
	}

	convenience init(pagingContext: OfflinePortraitPagingContext, routePosition: PlayerRoutePosition? = nil,
					 coordinator: AppCoordinator, modelContext: ModelContext,
					 target: PlayerViewportTarget? = nil) {
		let catalog = DownloadCatalog.shared(for: modelContext)
		let session = OfflinePlayerSession(pagingContext: pagingContext, routePosition: routePosition,
										   coordinator: coordinator, downloads: catalog.items, regularWidth: false)
		self.init(session: session, target: target)
		self.modelContext = modelContext
		self.catalog = catalog
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func observeDownloads() {
		guard !retired, let catalog else { return }
		withObservationTracking {
			_ = catalog.items
		} onChange: { [weak self] in
			DispatchQueue.main.async { [weak self] in
				guard let self, !retired else { return }
				observeDownloads()
				scheduleRefresh()
			}
		}
	}

	// The slot and UIKit covers must inherit one transaction, including reduced motion.
	func settle(duration: Double, changes: () -> Void, completion: @escaping () -> Void) {
		guard !retired, session.isAttached(attachment) else { return }
		changes()
		let settleDuration = session.motion.reducesGeometry || view.window == nil ? 0 : max(0, duration)
		guard settleDuration > 0 else {
			renderCurrentStage()
			completion()
			scheduleSlotRefresh()
			return
		}
		UIView.animate(
			withDuration: settleDuration, delay: 0, usingSpringWithDamping: 0.95,
			initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction],
			animations: {
				self.renderCurrentStage()
			},
			completion: { [weak self] _ in
				guard let self, !self.retired, self.session.isAttached(self.attachment) else { return }
				completion()
				self.scheduleSlotRefresh()
			}
		)
	}

	func transition(promoting: Bool = false, changes: () -> Void) {
		changes()
		guard !retired, !session.departing, session.isAttached(attachment) else { return }
		let duration: TimeInterval = session.motion.reducesGeometry || view.window == nil ? 0 : (promoting ? 0.3 : 0.32)
		guard duration > 0 else {
			renderCurrentStage()
			return
		}
		UIView.animate(
			withDuration: duration, delay: 0, usingSpringWithDamping: promoting ? 1.0 : 0.94,
			initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]
		) {
			self.renderCurrentStage()
		}
	}

	@objc private func accessibilityChanged(_ notification: Notification) {
		scheduleRefresh()
	}

	@objc private func sceneLifecycleChanged() {
		syncFallbackDanmakuActivity()
	}

	func renderCurrentStage() {
		guard !retired, !session.departing, session.isAttached(attachment) else { return }
		let revision = playbackRevision &+ 1
		let stage = withObservationTracking {
			_ = session.presentationContext
			_ = session.player.isFullscreenPresentationActive
			_ = session.player.isFullscreen
			_ = session.player.sleepTimerOption
			_ = session.player.sleepTimerMenuBadge
			_ = session.offlineHasDanmaku
			_ = session.offlineHasSubtitles
			_ = session.deleteAfterWatchingIDs
			_ = DownloadExportCoordinator.shared.hasActiveOperation
			_ = ExperimentalSettingsStore.shared.ambientModeEnabled
			return Stage(session, danmakuEnabled: PlayerStagePreferences.shared.snapshot.danmaku)
		} onChange: { [weak self] in
			Task { @MainActor [weak self] in
				guard let self, playbackRevision == revision else { return }
				scheduleRefresh()
			}
		}
		let duration: TimeInterval
		if let old = displayedStage?.layout, old.isSplit, stage.layout.isSplit,
		   old.containerSize == stage.layout.containerSize, session.isActiveOfflineRoute,
		   !session.motion.reducesGeometry, !session.player.isFullscreenPresentationActive,
		   transitionCoordinator == nil, viewIfLoaded?.window != nil {
			duration = old.presentation != stage.layout.presentation ? 0.45
				: (old.playerSize != stage.layout.playerSize ? 0.32 : 0)
		} else {
			duration = 0
		}
		render(stage) { changes in
			guard duration > 0 else { changes(); return }
			UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.93,
						   initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction],
						   animations: changes)
		}
	}

	func render(_ stage: Stage,
				animate: @MainActor (@escaping @MainActor () -> Void) -> Void) {
		guard !retired, !session.departing else { return }
		loadViewIfNeeded()
		displayedStage = stage
		let reduced = UIAccessibility.isReduceTransparencyEnabled
		let scale = traitCollection.displayScale
		updatePlayback(stage)
		let immersive = stage.layout.isImmersive
		let valid = session.item != nil && session.page.assetValid
		let resolved = resolvedSurface()
		let isLight = resolved.colorScheme == .light && valid && !immersive
		let cinematic = valid && !immersive && resolved.surface == .cinematic
		overrideUserInterfaceStyle = isLight ? .light : .dark
		showsBlackTopSafeArea = isLight && !stage.layout.isSplit && !session.player.isFullscreen
		topSafeAreaBar.isHidden = !showsBlackTopSafeArea || view.safeAreaInsets.top <= 0
		if !topSafeAreaBar.isHidden {
			topSafeAreaBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.safeAreaInsets.top)
		}
		refreshBackdrop()
		let hidden = session.player.isFullscreen || immersive
		let nextDarkStatus = isLight && stage.layout.isSplit && !hidden
		if statusBarHidden != hidden || usesDarkStatusBar != nextDarkStatus {
			statusBarHidden = hidden
			usesDarkStatusBar = nextDarkStatus
			setNeedsStatusBarAppearanceUpdate()
		}
		animate { [self] in
			view.backgroundColor = valid && immersive
				? .black
				: (isLight ? .systemBackground : PlayerAmbientPolicy.groundColor)
			backdrop.alpha = cinematic ? 1 : 0
		}
		page.view.isUserInteractionEnabled = !immersive
		page.view.accessibilityElementsHidden = immersive
		var content = stage.content
		if case .playback(let layout, var data) = content, let id = session.item?.id {
			data.onScroll = { [weak self] offset in self?.trackScroll(offset, for: id) }
			data.onHeroHeight = { [weak self] height in
				guard let self, session.isAttached(attachment), !session.departing,
					  session.item?.id == id, displayedStage?.layout.presentation == .hero else { return }
				session.detailStage.updateHeroBarHeight(height, motion: session.motion)
			}
			content = .playback(layout, data)
		}
		page.update(content, cinematic: cinematic, reduceTransparency: reduced, motion: session.motion, animate: animate)
		renderSlot(stage, animate: animate)
		let showsNeighbours = immersive && (stage.previous != nil || stage.next != nil)
		covers.isHidden = !showsNeighbours
		guard showsNeighbours else {
			covers.detach()
			return
		}
		if session.isAttached(attachment) { covers.bind(session.neighbourDrag) }
		covers.update(previous: stage.previous, next: stage.next,
					  size: stage.layout.playerFrame.size, budget: stage.budget,
					  stride: stage.stride, offset: stage.offset, scale: scale)
		animate { [covers] in covers.moveCovers(to: stage.offset) }
	}

	private func trackScroll(_ offset: CGFloat, for id: String) {
		guard !retired, !session.departing, session.isAttached(attachment), session.isActiveOfflineRoute,
			  !session.player.isFullscreenPresentationActive, session.item?.id == id,
			  var stage = displayedStage, !stage.layout.isImmersive else { return }
		if stage.layout.isSplit {
			guard lastDivision == nil else { return }
			session.detailStage.handleScroll(offset: offset, isWideLayout: true,
											 motion: session.motion, logTag: "Offline")
			return
		}
		session.page.inlineScroll.record(offset, for: id)
		let next = session.stageLayout(size: stage.layout.containerSize, stage: .inline)
		guard !next.isSplit, next.playerSize != stage.layout.playerSize else { return }
		stage.layout = next
		displayedStage = stage
		// Keep the current payload and observation subscriptions while the finger moves.
		UIView.performWithoutAnimation {
			self.page.applyGeometry(next)
			self.layoutSlot(stage)
		}
		probe.scheduleGeometryReport()
	}

	private func renderSlot(_ stage: Stage, animate: @MainActor (@escaping @MainActor () -> Void) -> Void) {
		guard case .playback = stage.content else {
			slot.isHidden = true
			navigation.detach()
			placeholder.reset()
			session.slotGeometry.unbind(probe)
			probe.removeFromSuperview()
			clearDanmaku()
			return
		}
		slot.isHidden = false
		let radius = stage.layout.playerCornerRadius
		probe.cornerRadius = radius
		if probe.superview == nil {
			probe.frame = slot.bounds
			slot.insertSubview(probe, at: 0)
		}
		if session.isAttached(attachment) { session.slotGeometry.bind(probe) }
		navigation.bind(session, radius: radius)
		placeholder.isHidden = stage.live
		viewport.view.alpha = stage.live ? 1 : 0
		viewport.view.accessibilityElementsHidden = !stage.live
		if stage.live { placeholder.reset() }
		else { placeholder.apply(stage.placeholder, radius: radius, duration: 0) }
		if let target = stage.danmaku {
			let overlay = danmaku ?? OfflineDanmakuHostView()
			if danmaku == nil {
				danmaku = overlay
				overlay.isUserInteractionEnabled = false
				overlay.clipsToBounds = true
				overlay.layer.cornerCurve = .continuous
				overlay.frame = slot.bounds
				overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				slot.insertSubview(overlay, belowSubview: navigation)
			}
			bindFallbackDanmaku(target)
		} else { clearDanmaku() }
		animate { [self] in layoutSlot(stage) }
		probe.scheduleGeometryReport()
	}

	private func layoutSlot(_ stage: Stage) {
		let frame = stage.layout.playerFrame
		slot.bounds.size = frame.size
		let mirrored = stage.layout.isSplit && view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		slot.center = CGPoint(x: mirrored ? view.bounds.width - frame.midX : frame.midX, y: frame.midY)
		slot.transform = CGAffineTransform(translationX: 0, y: stage.offset)
		// The viewport clips the video itself. Its pinned seek thumb straddles the bottom edge.
		slot.clipsToBounds = stage.layout.isImmersive
		slot.layer.cornerRadius = stage.layout.playerCornerRadius
		danmaku?.layer.cornerRadius = stage.layout.playerCornerRadius
		slot.layoutIfNeeded()
	}

	private func bindFallbackDanmaku(_ target: Stage.FallbackDanmakuTarget) {
		let changed = fallbackDanmakuTarget != target
		fallbackDanmakuTarget = target
		let shouldObserve = hostActive && sceneActive
		if !fallbackDanmakuBinder.isActive {
			fallbackDanmakuBinder.start(initiallySuspended: !shouldObserve, derive: { [weak self] in
				guard let self, !self.retired, let target = self.fallbackDanmakuTarget else { return nil }
				let player = self.session.player
				let playback = OfflineDanmakuHostView.PlaybackSnapshot(
					mediaTime: player.mediaTime, duration: player.duration, rate: player.playbackRate,
					isPlaying: player.isPlaying, isBuffering: player.isBuffering,
					isSeekInFlight: player.isSeekInFlight, playbackEnded: player.playbackEnded
				)
				return FallbackDanmakuState(
					aid: player.currentAid ?? 0, cid: target.cid, folderURL: target.folderURL,
					scaleMode: player.scaleMode, resolution: player.videoResolution,
					isPortraitContent: player.isPortraitContent, isFullscreen: player.isFullscreen,
					playback: playback
				)
			}, apply: { [weak self] state, _ in
				guard let self, let state, let overlay = self.danmaku else { return }
				overlay.configure(
					aid: state.aid, cid: state.cid, folderURL: state.folderURL,
					scaleMode: state.scaleMode, resolution: state.resolution,
					isPortraitContent: state.isPortraitContent, isFullscreen: state.isFullscreen
				)
				overlay.syncPlayback(state.playback)
			})
		} else {
			syncFallbackDanmakuActivity()
			if changed, fallbackDanmakuBinder.isObserving {
				fallbackDanmakuBinder.invalidate(forceApply: true)
			}
		}
	}

	private func syncFallbackDanmakuActivity() {
		guard fallbackDanmakuBinder.isActive else { return }
		let shouldObserve = !retired && hostActive && sceneActive && danmaku != nil
		if shouldObserve {
			if fallbackDanmakuBinder.isSuspended { fallbackDanmakuBinder.resume(forceApply: true) }
		} else if !fallbackDanmakuBinder.isSuspended {
			fallbackDanmakuBinder.suspend()
		}
	}

	private func clearDanmaku() {
		fallbackDanmakuBinder.stop()
		fallbackDanmakuTarget = nil
		danmaku?.teardown()
		danmaku?.removeFromSuperview()
		danmaku = nil
	}

	private var lastLayoutSize: CGSize?
	private var lastCanvas = VideoDetailLayoutMetrics.Canvas()
	private var lastDivision: OfflinePlayerLayout.Division?
	private var lastHoverSplit: VideoDetailLayoutMetrics.HoverSplit?

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		DuoAdaptiveStatusBarController.shared.refresh(host: self)
		topSafeAreaBar.isHidden = !showsBlackTopSafeArea || view.safeAreaInsets.top <= 0
		if !topSafeAreaBar.isHidden {
			topSafeAreaBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.safeAreaInsets.top)
		}
		if let stage = displayedStage { layoutTranslationHost(stage) }
		let region = view.activeDivision
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: view.playerSafeInsets,
			rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft,
			singlePane: VideoDetailLayoutMetrics.singlePane(in: view, division: region),
			folding: view.usesFoldingDetailLayout, panelClearance: VideoDetailLayoutMetrics.panelClearance(in: view))
		let division = OfflinePlayerLayout.Division(
			bounds: view.bounds, safeArea: view.safeAreaInsets, division: region,
			regular: traitCollection.horizontalSizeClass == .regular,
			rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft, folding: canvas.folding
		)
		let hover = VideoDetailLayoutMetrics.HoverSplit(bounds: view.bounds, safeArea: view.safeAreaInsets, division: region)
		guard lastLayoutSize != view.bounds.size || lastDivision != division ||
			  lastHoverSplit != hover || lastCanvas != canvas else { return }
		lastCanvas = canvas
		lastDivision = division
		lastHoverSplit = hover
		lastLayoutSize = view.bounds.size
		scheduleRefresh()
	}

	// Coalesce layout and representable updates outside SwiftUI's render pass.
	private func scheduleRefresh() {
		guard !retired, !refreshPending else { return }
		refreshPending = true
		DispatchQueue.main.async { [weak self] in
			guard let self else { return }
			refreshPending = false
			guard !retired, !session.departing, session.isAttached(attachment) else { return }
			applyInputs()
			if let size = viewIfLoaded?.bounds.size {
				session.updateStageViewport(size, from: attachment, division: lastDivision,
											hoverSplit: lastHoverSplit, canvas: lastCanvas)
			}
			renderCurrentStage()
			refreshSlot()
		}
	}

	private var slotPending = false

	func scheduleSlotRefresh() {
		guard !retired, !slotPending else { return }
		slotPending = true
		DispatchQueue.main.async { [weak self] in
			guard let self else { return }
			slotPending = false
			refreshSlot()
		}
	}

	private func refreshSlot() {
		guard !retired, session.isAttached(attachment), session.ownsPlayback, let window = viewIfLoaded?.window,
			  session.isActiveOfflineRoute, !session.player.isFullscreenPresentationActive,
			  !session.hostOwnsInlineSurface, session.hasInlineExitChrome,
			  session.slotGeometry.changed(in: window) else { return }
		session.player.refreshInlineVideoRect()
	}

	private func applyInputs() {
		guard let catalog else { return }
		session.motion = nativeMotion ?? .current
		session.update(downloads: catalog.items, regularWidth: traitCollection.horizontalSizeClass == .regular)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		guard !retired else { return }
		observeDownloads()
		registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: OfflinePlayerSessionController, _: UITraitCollection) in
			controller.scheduleRefresh()
		}
		for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
					 UIAccessibility.reduceMotionStatusDidChangeNotification,
					 UIAccessibility.prefersCrossFadeTransitionsStatusDidChange] {
			NotificationCenter.default.addObserver(
				self, selector: #selector(accessibilityChanged(_:)), name: name, object: nil
			)
		}
		NotificationCenter.default.addObserver(
			self, selector: #selector(sceneLifecycleChanged), name: UIApplication.didEnterBackgroundNotification, object: nil
		)
		NotificationCenter.default.addObserver(
			self, selector: #selector(sceneLifecycleChanged), name: UIApplication.willEnterForegroundNotification, object: nil
		)
		registerForTraitChanges([
			UITraitDisplayScale.self, UITraitVerticalSizeClass.self, UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self, UITraitLayoutDirection.self, UITraitAccessibilityContrast.self
		]) { (controller: OfflinePlayerSessionController, _: UITraitCollection) in
			controller.scheduleRefresh()
		}
		overrideUserInterfaceStyle = .dark
		view.backgroundColor = PlayerAmbientPolicy.groundColor
		view.tintColor = .label
		backdrop.frame = view.bounds
		backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		backdrop.overrideUserInterfaceStyle = .dark
		backdrop.isUserInteractionEnabled = false
		backdrop.accessibilityElementsHidden = true
		backdrop.alpha = 0
		view.addSubview(backdrop)
		addChild(page)
		page.view.frame = view.bounds
		page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(page.view)
		page.didMove(toParent: self)
		topSafeAreaBar.backgroundColor = .black
		topSafeAreaBar.isUserInteractionEnabled = false
		topSafeAreaBar.accessibilityElementsHidden = true
		topSafeAreaBar.isHidden = true
		view.addSubview(topSafeAreaBar)
		covers.frame = view.bounds
		covers.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		covers.isUserInteractionEnabled = false
		covers.accessibilityElementsHidden = true
		covers.clipsToBounds = true
		covers.isHidden = true
		view.addSubview(covers)
		slot.isHidden = true
		slot.overrideUserInterfaceStyle = .dark
		slot.layer.cornerCurve = .continuous
		view.addSubview(slot)
		addChild(viewport)
		for child in [probe, viewport.view!, placeholder, navigation] {
			child.frame = slot.bounds
			child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			slot.addSubview(child)
		}
		viewport.didMove(toParent: self)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		guard !retired else { return }
		// Embedded SwiftUI routes keep their enclosing navigation policy.
		if let nav = navigationController, nav.topViewController === self {
			if previousNavigationBarHidden == nil {
				previousNavigationBarHidden = nav.isNavigationBarHidden
			}
			nav.setNavigationBarHidden(true, animated: animated)
		}
		// The stack may still report the outgoing controller during a pop preview.
		if let nav = navigationController, parent === nav,
		   let transition = nav.transitionCoordinator, transition.initiallyInteractive {
			if transition.viewController(forKey: .to) === self {
				pendingInteractiveAppearance = true
				return
			}
			if transition.viewController(forKey: .from) === self,
			   session.isAttached(attachment) { return }
		}
		attachVisibleSession()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !retired, let nav = navigationController, nav.topViewController === self else { return }
		if previousNavigationBarHidden == nil {
			previousNavigationBarHidden = nav.isNavigationBarHidden
		}
		nav.setNavigationBarHidden(true, animated: false)
		guard pendingInteractiveAppearance || session.departing else { return }
		pendingInteractiveAppearance = false
		attachVisibleSession()
	}

	private func attachVisibleSession() {
		view.isUserInteractionEnabled = true
		view.accessibilityElementsHidden = false
		applyInputs()
		session.presentingController = self
		session.appear(attachment)
		// A preloaded sibling must not detach the visible viewport.
		target.controller = viewport
		if !covers.isHidden { covers.bind(session.neighbourDrag) }
		session.slotGeometry.controller = self
		session.neighbourDrag.slot = slot
		if !slot.isHidden { session.slotGeometry.bind(probe) }
		scheduleRefresh()
	}

	private let chrome = PlayerDetailChromeController()
	private var translationHost: SystemTranslationHostController?
	private var playbackEnvironment: AppServiceEnvironment?
	private var playbackSession: PlayerStageSession?
	private var playbackRevision = 0
	private var lastFullscreen: Bool?

	private func applyPlayback(_ stage: Stage, environment: AppServiceEnvironment) -> PlayerViewportController.Configuration? {
		let playbackMotion = nativeMotion ?? .current
		playbackRevision &+= 1
		let revision = playbackRevision
		guard stage.live, session.ownsPlayback,
			  target.controller === viewport, let item = session.item else {
			if playbackSession != nil { viewport.detach() }
			playbackSession = nil
			lastFullscreen = nil
			return nil
		}
		let state = playbackSession ?? PlayerStageSession(display: PlayerGestureDisplay())
		playbackSession = state
		let configuration = withObservationTracking {
			PlayerStageInput(
				owner: session.owner, surfaceRole: .inline, viewportTarget: target,
				verticalPagingGestureSink: session.pagingSink, liveQualityControl: nil,
				container: .inlineSafeArea, pageNavigationActions: session.playerPageNavigation,
				showsAnimeOptions: false, fullscreenViewportAspect: nil,
				inlineViewportSize: stage.layout.playerFrame.size,
				inlineCornerRadius: stage.layout.playerCornerRadius,
				isInlinePortraitImmersive: stage.layout.isImmersive,
				fullscreenSafeAreaInsets: nil, screenLease: session.ownerLease,
				presentationReceipt: nil, fullscreenHostIdentity: nil,
				placeholderCoverURL: OfflineDetailSnapshot.coverURL(for: item)?.absoluteString,
				showsLoadingIndicator: true,
				endedRecommendations: [], onSelectEndedRecommendation: nil,
				appSceneID: environment.appSceneID, playerColorScheme: environment.colorScheme,
				stageContrast: playbackEnvironment?.effectiveColorSchemeContrast
					?? (traitCollection.accessibilityContrast == .high ? .increased : .standard),
				verticalSizeClass: environment.verticalSizeClass,
				reduceMotion: playbackMotion.reduceMotion,
				reduceTransparency: playbackEnvironment?.effectiveReduceTransparency
					?? UIAccessibility.isReduceTransparencyEnabled,
				motion: playbackMotion, session: state
			).makeConfiguration()
		} onChange: { [weak self] in
			Task { @MainActor [weak self] in
				guard let self, !retired, playbackRevision == revision,
					  session.isAttached(attachment), !session.departing else { return }
				scheduleRefresh()
			}
		}
		let fullscreen = session.player.isFullscreen
		let animated = lastFullscreen != nil && lastFullscreen != fullscreen
			&& session.player.fullscreenPresentation == nil && !PlayerFullscreenTransitionState.shared.isHostActive
		lastFullscreen = fullscreen
		viewport.apply(configuration, environment: environment, animated: animated,
					   disablesAnimations: playbackMotion.reducesGeometry)
		return configuration
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		guard !retired else { return }
		scheduleRefresh()
		refreshBackdrop()
	}

	private func refreshBackdrop() {
		guard !retired, let stage = displayedStage else { return }
		let source: PlayerAmbientSource?
		if stage.layout.isImmersive || session.item == nil || !session.page.assetValid {
			source = nil
		} else if observingBackdrop {
			source = backdropSource()
		} else {
			observingBackdrop = true
			source = withObservationTracking {
				backdropSource()
			} onChange: { [weak self] in
				DispatchQueue.main.async { [weak self] in
					self?.observingBackdrop = false
					self?.refreshBackdrop()
				}
			}
		}
		let playerHeight: CGFloat? = stage.layout.isSplit ? nil : stage.layout.playerFrame.height
		backdrop.showBackdrop(
			source: source,
			style: .cinematic(safeTop: view.safeAreaInsets.top, playerHeight: playerHeight),
			animateChanges: session.isActiveOfflineRoute,
			reduceTransparency: UIAccessibility.isReduceTransparencyEnabled,
			increasedContrast: traitCollection.accessibilityContrast == .high,
			reduceMotion: UIAccessibility.isReduceMotionEnabled
		)
	}

	private func backdropSource() -> PlayerAmbientSource? {
		guard session.ownsPlayback, session.player.mode == .offline, let item = session.item else { return nil }
		return CinematicBackdrop(
			coverURL: OfflineDetailSnapshot.coverURL(for: item)?.absoluteString,
			player: session.player, ownerLease: session.ownerLease, isRouteActive: true
		).sourceForDisplay
	}

	private func resolvedSurface() -> (surface: AppSurface, colorScheme: ColorScheme) {
		let base: ColorScheme
		if let playbackEnvironment {
			base = playbackEnvironment.colorScheme
		} else if let windowStyle = viewIfLoaded?.window?.traitCollection.userInterfaceStyle, windowStyle != .unspecified {
			base = windowStyle == .dark ? .dark : .light
		} else {
			base = .dark
		}
		return DetailSurfacePolicy.resolve(windowColorScheme: base)
	}

	private func updatePlayback(_ stage: Stage) {
		var environment = playbackEnvironment ?? AppServiceEnvironment()
		if playbackEnvironment == nil {
			environment.applyUIKitTraits(traitCollection)
		}
		let resolved = resolvedSurface()
		environment.colorScheme = resolved.colorScheme
		environment.appSurface = resolved.surface
		let configuration = applyPlayback(stage, environment: environment)
		isModalInPresentation = configuration?.ownsTouch == true
		if let presentation = session.presentationContext {
			chrome.attach(to: self)
			chrome.update(.init(
				presentation: presentation, navigation: session.coordinator, sceneID: environment.appSceneID,
				fullscreen: session.player.isFullscreen,
				presentationActive: session.player.isFullscreenPresentationActive,
				actions: session.playerPageNavigation
			))
		} else {
			chrome.detach()
		}

		let immersive = stage.layout.isImmersive
		if let configuration {
			let host = installTranslationHostIfNeeded()
			layoutTranslationHost(stage)
			host.update(configuration: configuration, immersive: immersive, sceneID: environment.appSceneID)
		} else {
			translationHost?.clear()
		}
	}

	private func installTranslationHostIfNeeded() -> SystemTranslationHostController {
		if let translationHost { return translationHost }
		let host = SystemTranslationHostController()
		addChild(host)
		host.view.frame = .zero
		view.insertSubview(host.view, aboveSubview: backdrop)
		host.didMove(toParent: self)
		translationHost = host
		return host
	}

	private func layoutTranslationHost(_ stage: Stage) {
		guard let host = translationHost else { return }
		var frame = view.bounds
		if DeviceCapability.requiresPadTopSafeAreaGuard, !stage.layout.isImmersive, let window = view.window {
			let origin = view.convert(view.bounds, to: window).minY
			let covered = max(origin, stage.compact ? 0 : view.safeAreaInsets.top)
			let missing = window.safeAreaInsets.top - covered
			if missing.isFinite, missing > 1 {
				frame = frame.inset(by: UIEdgeInsets(top: missing, left: 0, bottom: 0, right: 0))
			}
		}
		if host.view.frame != frame { host.view.frame = frame }
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		lastScene = view.window?.windowScene
		DuoAdaptiveStatusBarController.shared.register(host: self)
		setNeedsStatusBarAppearanceUpdate()
	}

	override var prefersStatusBarHidden: Bool {
		!retired && (session.player.isFullscreen || displayedStage?.layout.isImmersive == true
			|| DuoAdaptiveStatusBarController.shared.hidesStatus(for: self))
	}

	override var preferredStatusBarStyle: UIStatusBarStyle {
		usesDarkStatusBar ? .darkContent : DuoAdaptiveStatusBarController.shared.style(for: self)
	}
	override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		guard isMovingFromParent || navigationController?.topViewController !== self else { return }
		if let transition = navigationController?.transitionCoordinator,
		   transition.initiallyInteractive, transition.viewController(forKey: .from) === self {
			// A pop preview still owns the player and bar state until the user commits the gesture.
			transition.notifyWhenInteractionChanges { [weak self] context in
				guard !context.isCancelled else { return }
				self?.freezePlaybackForDeparture()
				self?.restoreOfflineChrome(animated: context.isAnimated)
			}
		} else {
			freezePlaybackForDeparture()
			restoreOfflineChrome(animated: animated)
		}
	}

	private func freezePlaybackForDeparture() {
		guard !retired, session.isAttached(attachment),
			  !(session.isActiveOfflineRoute && session.player.isFullscreenPresentationActive) else { return }
		playbackRevision &+= 1
		session.freezeDeparture(attachment)
		view.isUserInteractionEnabled = false
		view.accessibilityElementsHidden = true
	}

	private func restoreOfflineChrome(animated: Bool) {
		guard let previousNavigationBarHidden else { return }
		navigationController?.setNavigationBarHidden(previousNavigationBarHidden, animated: animated)
		setNeedsStatusBarAppearanceUpdate()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		DuoAdaptiveStatusBarController.shared.unregister(host: self)
		guard !retired else { return }
		// Keep the original bar state through a cancelled pop.
		if navigationController?.topViewController !== self {
			previousNavigationBarHidden = nil
		}
		if pendingInteractiveAppearance {
			pendingInteractiveAppearance = false
			return
		}
		// A fullscreen presentation covers the inline host without leaving its route.
		if session.isActiveOfflineRoute && session.player.isFullscreenPresentationActive { return }
		detachPlayback()
	}

	private func detachPlayback() {
		playbackRevision &+= 1
		session.disappear(attachment, sceneActive: sceneActive)
		if session.presentingController === self { session.presentingController = nil }
		if target.controller === viewport { target.controller = nil }
		playbackSession = nil
		lastFullscreen = nil
		isModalInPresentation = false
		chrome.detach()
		translationHost?.clear()
		if session.neighbourDrag.slot === slot { session.neighbourDrag.slot = nil }
		if session.slotGeometry.controller === self { session.slotGeometry.controller = nil }
		session.slotGeometry.unbind(probe)
		navigation.detach()
		clearDanmaku()
		covers.detach()
	}

	override func didMove(toParent parent: UIViewController?) {
		super.didMove(toParent: parent)
		if parent == nil, catalog != nil { tearDown() }
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		session.onRequestExport = nil
		exportSheet.dismiss()
		catalog = nil
		modelContext = nil
		if navigationController?.topViewController === self {
			restoreOfflineChrome(animated: false)
		}
		displayedStage = nil
		backdrop.detach()
		backdrop.removeFromSuperview()
		NotificationCenter.default.removeObserver(self)
		detachPlayback()
		playbackEnvironment = nil
		translationHost?.willMove(toParent: nil)
		translationHost?.view.removeFromSuperview()
		translationHost?.removeFromParent()
		translationHost = nil
		placeholder.reset()
		viewport.willMove(toParent: nil)
		viewport.viewIfLoaded?.removeFromSuperview()
		viewport.removeFromParent()
		slot.removeFromSuperview()
		page.willMove(toParent: nil)
		page.tearDown()
		page.viewIfLoaded?.removeFromSuperview()
		page.removeFromParent()
	}
}

import Observation
import UIKit

final class DanmakuViewportView: UIView {
	let host = DanmakuHostView()
	private weak var player: PlayerViewModel?
	private var revision: UInt64 = 0
	private var bound = false

	func bind(player next: PlayerViewModel, topSafeInset: CGFloat = 0) {
		let inset = topSafeInset.isFinite ? topSafeInset : 0
		if player === next {
			guard self.topSafeInset != inset else { return }
			self.topSafeInset = inset
			setNeedsLayout()
			return
		}
		detach()
		player = next
		bound = true
		self.topSafeInset = inset
		next.attachDanmakuSink(host.controller)
		observeViewport()
	}

	private func observeViewport() {
		guard let player else { return }
		revision &+= 1
		let token = revision
		let (mode, resolution, portrait, hint) = withObservationTracking {
			(player.scaleMode, player.videoResolution, player.isPortraitContent, player.danmakuPortraitHint)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.revision == token else { return }
				self.observeViewport()
			}
		}
		configure(scaleMode: mode, resolution: resolution, isPortraitContent: portrait,
				  portraitHint: hint, topSafeInset: topSafeInset)
	}

	func detach() {
		guard bound else { return }
		bound = false
		revision &+= 1
		let renderer = host.controller
		DanmakuTapCoordinator.shared.detachRenderer(renderer)
		player?.detachDanmakuSink(renderer)
		player = nil
		renderer.teardown()
	}

	private var resolution = ""
	private var isPortraitContent = false
	private var portraitHint: Bool?
	private var topSafeInset: CGFloat = 0

	var isInlineScrollCondensing: Bool {
		get { host.isInlineScrollCondensing }
		set { host.isInlineScrollCondensing = newValue }
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		addSubview(host)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(scaleMode: VideoScaleMode, resolution: String, isPortraitContent: Bool,
				   portraitHint: Bool?, topSafeInset: CGFloat) {
		host.scaleMode = scaleMode
		self.resolution = resolution
		self.isPortraitContent = isPortraitContent
		self.portraitHint = portraitHint
		self.topSafeInset = topSafeInset.isFinite ? topSafeInset : 0
		setNeedsLayout()
	}

	static func topInsetViewportHeight(totalHeight: CGFloat, topSafeInset: CGFloat) -> CGFloat {
		let clampedTop = min(max(0, topSafeInset), max(0, totalHeight - 1))
		return max(0, totalHeight - clampedTop)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let height = Self.topInsetViewportHeight(totalHeight: bounds.height, topSafeInset: topSafeInset)
		let top = bounds.height - height
		host.picture = PlayerDanmakuPicture.rect(
			in: bounds.size, scaleMode: host.scaleMode, resolution: resolution,
			isPortraitContent: isPortraitContent, portraitHint: portraitHint
		).offsetBy(dx: 0, dy: -top)
		host.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
		host.syncBounds()
	}
}

private final class DanmakuPreferenceObserver: @unchecked Sendable {
	private let lock = NSLock()
	private let center: NotificationCenter
	private var tokens: [NSObjectProtocol] = []
	nonisolated(unsafe) weak var host: DanmakuHostView?

	init(center: NotificationCenter = .default) {
		self.center = center
	}

	func install() {
		let names: [Notification.Name] = [
			UserDefaults.didChangeNotification,
			.danmakuPreferencesCommit,
		]
		let installed = names.map { name in
			center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
				if name == UserDefaults.didChangeNotification, note.object as? UserDefaults !== UserDefaults.standard {
					return
				}
				MainActor.assumeIsolated {
					self?.host?.applyRenderPreferenceChange()
				}
			}
		}
		lock.lock()
		tokens = installed
		lock.unlock()
	}

	func invalidate() {
		lock.lock()
		let installed = tokens
		tokens = []
		lock.unlock()
		for token in installed {
			center.removeObserver(token)
		}
	}

	deinit {
		invalidate()
	}
}

extension Notification.Name {
	static let danmakuPreferencesCommit = Notification.Name("SwiftPili.danmakuPreferencesCommit")
}

final class DanmakuHostView: UIView {
	private struct SyncSnapshot: Equatable {
		let bounds: CGRect
		let picture: CGRect?
		let scaleMode: VideoScaleMode
		let presentation: DanmakuPresentation
		let preferences: DanmakuRenderPreferences
	}

	let controller = DanmakuRenderController()
	private var appliedPreferences = DanmakuRenderPreferences.load()
	private var appliedSmartMask = DanmakuRenderPreferences.smartMaskEnabled()
	private var lastSync: SyncSnapshot?
	private var needsDeferredSync = false
	var isInlineScrollCondensing = false {
		didSet {
			guard oldValue != isInlineScrollCondensing, !isInlineScrollCondensing, needsDeferredSync else { return }
			needsDeferredSync = false
			syncBounds()
		}
	}
	var scaleMode: VideoScaleMode = .fit
	var picture: CGRect?
	nonisolated(unsafe) private var preferenceObserver: DanmakuPreferenceObserver?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.addSublayer(controller.container)
		let observer = DanmakuPreferenceObserver()
		preferenceObserver = observer
		observer.host = self
		observer.install()
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	deinit {
		preferenceObserver?.invalidate()
		preferenceObserver = nil
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window != nil {
			DanmakuTapCoordinator.shared.attachRenderer(controller)
		} else {
			DanmakuTapCoordinator.shared.detachRenderer(controller)
		}
		syncDisplayScale()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		syncDisplayScale()
		syncBounds()
	}

	private func syncDisplayScale() {
		let scale = window?.windowScene?.screen.scale
			?? (traitCollection.displayScale > 0 ? traitCollection.displayScale : 0)
		if scale > 0 {
			controller.setDisplayScale(scale)
		}
	}

	func syncBounds() {
		if isInlineScrollCondensing {
			needsDeferredSync = true
			if controller.container.frame != bounds {
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				controller.container.frame = bounds
				CATransaction.commit()
			}
			return
		}
		let presentation = Self.presentation(
			forViewportHeight: bounds.height,
			viewportWidth: bounds.width
		)
		let preferences = appliedPreferences
		let snapshot = SyncSnapshot(
			bounds: bounds,
			picture: picture,
			scaleMode: scaleMode,
			presentation: presentation,
			preferences: preferences
		)
		guard snapshot != lastSync else { return }
		lastSync = snapshot
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if controller.container.frame != bounds {
			controller.container.frame = bounds
		}
		controller.setContainerOpacity(preferences.opacity)
		CATransaction.commit()
		if controller.resize(
			viewport: bounds.size,
			picture: picture,
			presentation: presentation,
			preferences: preferences,
			maskFit: scaleMode
		) {
			PlayerViewModel.shared.noteDanmakuVisibleSetWiped()
			PlayerViewModel.shared.noteDanmakuLayoutDefaultsChange()
		}
	}

	static func presentation(
		forViewportHeight height: CGFloat,
		viewportWidth width: CGFloat? = nil,
		isFullscreen: Bool = PlayerViewModel.shared.isFullscreen
	) -> DanmakuPresentation {
		if isFullscreen { return .fullscreen }
		if let width, width.isFinite, width < 500 {
			return .inline
		}
		if height.isFinite && height >= DanmakuRenderPreferences.largeStageHeightThreshold {
			return .fullscreen
		}
		return .inline
	}

	fileprivate func applyRenderPreferenceChange() {
		let smartMask = DanmakuRenderPreferences.smartMaskEnabled()
		if smartMask != appliedSmartMask {
			appliedSmartMask = smartMask
			controller.mask.setEnabled(smartMask)
		}
		let preferences = DanmakuRenderPreferences.load()
		guard preferences != appliedPreferences else { return }
		let layout = preferences.layoutChanged(from: appliedPreferences)
		appliedPreferences = preferences
		lastSync = nil
		controller.setContainerOpacity(preferences.opacity)
		guard layout else { return }
		controller.retargetLayout(preferences: preferences)
	}
}

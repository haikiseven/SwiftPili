import Observation
import SwiftPiliFoundation
import UIKit

public enum PlayerDanmakuPicture {
	public static func rect(
		in playerSize: CGSize,
		scaleMode: VideoScaleMode,
		resolution: String,
		isPortraitContent: Bool,
		portraitHint: Bool? = nil
	) -> CGRect {
		guard playerSize.width > 0, playerSize.height > 0,
			  playerSize.width.isFinite, playerSize.height.isFinite
		else { return .zero }

		switch scaleMode {
		case .fill, .stretch:
			return CGRect(origin: .zero, size: playerSize)
		case .fit:
			break
		}

		let video = sourceSize(
			resolution: resolution,
			isPortraitContent: isPortraitContent,
			portraitHint: portraitHint
		)
		let scale = min(
			playerSize.width / video.width,
			playerSize.height / video.height
		)
		let fitted = CGSize(width: video.width * scale, height: video.height * scale)
		return CGRect(
			x: (playerSize.width - fitted.width) / 2,
			y: (playerSize.height - fitted.height) / 2,
			width: fitted.width,
			height: fitted.height
		)
	}

	private static func sourceSize(
		resolution: String,
		isPortraitContent: Bool,
		portraitHint: Bool?
	) -> CGSize {
		let parts = resolution.split(whereSeparator: { $0 == "×" || $0 == "x" || $0 == "X" })
		if parts.count == 2,
		   let width = Double(parts[0]),
		   let height = Double(parts[1]),
		   width > 0, height > 0,
		   width.isFinite, height.isFinite {
			let codedPortrait = height > width
			if let portraitHint, codedPortrait != portraitHint {
				return CGSize(width: height, height: width)
			}
			return CGSize(width: width, height: height)
		}
		let portrait = portraitHint ?? isPortraitContent
		return portrait ? CGSize(width: 9, height: 16) : CGSize(width: 16, height: 9)
	}
}

@MainActor
public final class DanmakuCanvasView: UIView {
	public let host = DanmakuHostView()
	private var resolution = ""
	private var isPortraitContent = false
	private var portraitHint: Bool?
	private var topSafeInset: CGFloat = 0
	private var bound = false
	public var onAttachSink: (@MainActor (any DanmakuTimelineSink) -> Void)?
	public var onDetachSink: (@MainActor (any DanmakuTimelineSink) -> Void)?

	public override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		addSubview(host)
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	public func attach() {
		guard !bound else { return }
		bound = true
		onAttachSink?(host.controller)
	}

	public func detach() {
		guard bound else { return }
		bound = false
		let renderer = host.controller
		host.onWindowAttachChanged?(false, renderer)
		onDetachSink?(renderer)
		renderer.teardown()
	}

	public func configure(
		scaleMode: VideoScaleMode,
		resolution: String,
		isPortraitContent: Bool,
		portraitHint: Bool?,
		topSafeInset: CGFloat = 0,
		isFullscreen: Bool = false
	) {
		host.scaleMode = scaleMode
		host.isFullscreen = isFullscreen
		self.resolution = resolution
		self.isPortraitContent = isPortraitContent
		self.portraitHint = portraitHint
		self.topSafeInset = topSafeInset.isFinite ? topSafeInset : 0
		setNeedsLayout()
	}

	public static func topInsetViewportHeight(totalHeight: CGFloat, topSafeInset: CGFloat) -> CGFloat {
		let clampedTop = min(max(0, topSafeInset), max(0, totalHeight - 1))
		return max(0, totalHeight - clampedTop)
	}

	public override func layoutSubviews() {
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
	public static let danmakuPreferencesCommit = Notification.Name("SwiftPili.danmakuPreferencesCommit")
}

@MainActor
public final class DanmakuHostView: UIView {
	private struct SyncSnapshot: Equatable {
		let bounds: CGRect
		let picture: CGRect?
		let scaleMode: VideoScaleMode
		let presentation: DanmakuPresentation
		let preferences: DanmakuRenderPreferences
	}

	public let controller = DanmakuRenderController()
	private var appliedPreferences = DanmakuRenderPreferences.load()
	private var appliedSmartMask = DanmakuRenderPreferences.smartMaskEnabled()
	private var lastSync: SyncSnapshot?
	public var scaleMode: VideoScaleMode = .fit
	public var picture: CGRect?
	public var isFullscreen = false
	public var onWindowAttachChanged: (@MainActor (_ attached: Bool, _ controller: DanmakuRenderController) -> Void)?
	public var onVisibleSetWiped: (@MainActor () -> Void)?
	nonisolated(unsafe) private var preferenceObserver: DanmakuPreferenceObserver?

	public override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.addSublayer(controller.container)
		let observer = DanmakuPreferenceObserver()
		preferenceObserver = observer
		observer.host = self
		observer.install()
	}

	@available(*, unavailable)
	public required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	deinit {
		preferenceObserver?.invalidate()
		preferenceObserver = nil
	}

	public override func didMoveToWindow() {
		super.didMoveToWindow()
		onWindowAttachChanged?(window != nil, controller)
		syncDisplayScale()
	}

	public override func layoutSubviews() {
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

	public func syncBounds() {
		let presentation = Self.presentation(forViewportHeight: bounds.height, isFullscreen: isFullscreen)
		let preferences = DanmakuRenderPreferences.load()
		let snapshot = SyncSnapshot(
			bounds: bounds,
			picture: picture,
			scaleMode: scaleMode,
			presentation: presentation,
			preferences: preferences
		)
		guard snapshot != lastSync else { return }
		lastSync = snapshot
		appliedPreferences = preferences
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
			onVisibleSetWiped?()
		}
	}

	public static func presentation(
		forViewportHeight height: CGFloat,
		isFullscreen: Bool = false
	) -> DanmakuPresentation {
		if isFullscreen || (height.isFinite && height >= DanmakuRenderPreferences.largeStageHeightThreshold) {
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

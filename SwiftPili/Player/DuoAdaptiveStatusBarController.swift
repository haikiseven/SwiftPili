import CoreVideo
import Foundation
import UIKit

enum DuoStatusBarLuminancePolicy {
	static let darkContentThreshold: Double = 0.60
	static let lightContentThreshold: Double = 0.45
	static let minimumHoldInterval: TimeInterval = 0.60
	static let sampleInterval: TimeInterval = 0.40

	static func nextStyle(
		current: UIStatusBarStyle,
		luminance: Double,
		elapsedSinceFlip: TimeInterval
	) -> UIStatusBarStyle {
		guard luminance.isFinite else { return .lightContent }
		let clamped = min(max(luminance, 0), 1)
		switch current {
		case .darkContent:
			if clamped < lightContentThreshold && elapsedSinceFlip >= minimumHoldInterval {
				return .lightContent
			}
			return .darkContent
		default:
			if clamped > darkContentThreshold && elapsedSinceFlip >= minimumHoldInterval {
				return .darkContent
			}
			return .lightContent
		}
	}

	static func normalizedSampleRect(
		trailingBar: Bool,
		barWidth: CGFloat,
		playerSize: CGSize,
		statusBarMaxY: CGFloat
	) -> CGRect {
		guard playerSize.width > 1, playerSize.height > 1 else {
			return trailingBar
				? CGRect(x: 0.82, y: 0, width: 0.18, height: 0.72)
				: CGRect(x: 0, y: 0, width: 0.18, height: 0.72)
		}
		let horizontalFraction = min(0.32, max(0.08, barWidth / playerSize.width))
		let verticalFraction = min(1.0, max(0.28, statusBarMaxY / playerSize.height))
		let x = trailingBar ? max(0, 1 - horizontalFraction) : 0
		return CGRect(x: x, y: 0, width: horizontalFraction, height: verticalFraction)
	}

	nonisolated static func averageLuminance(of pixelBuffer: CVPixelBuffer, normalizedRect: CGRect) -> Double? {
		let clampedRect = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
		guard !clampedRect.isNull, clampedRect.width > 0.01, clampedRect.height > 0.01 else { return nil }
		guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
		defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

		let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
		if CVPixelBufferGetPlaneCount(pixelBuffer) >= 2 {
			guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
			let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
			let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
			let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
			guard width > 0, height > 0, bytesPerRow > 0 else { return nil }
			let minX = max(0, min(width - 1, Int((clampedRect.minX * CGFloat(width)).rounded(.down))))
			let maxX = max(minX + 1, min(width, Int((clampedRect.maxX * CGFloat(width)).rounded(.up))))
			let minY = max(0, min(height - 1, Int((clampedRect.minY * CGFloat(height)).rounded(.down))))
			let maxY = max(minY + 1, min(height, Int((clampedRect.maxY * CGFloat(height)).rounded(.up))))
			let stepX = max(1, (maxX - minX) / 16)
			let stepY = max(1, (maxY - minY) / 16)

			let is10Bit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
				|| format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
			let isVideoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
				|| format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

			var sum: Double = 0
			var count = 0
			if is10Bit {
				for y in stride(from: minY, to: maxY, by: stepY) {
					let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
					for x in stride(from: minX, to: maxX, by: stepX) {
						let raw = Double(row[x] >> 6)
						let norm = isVideoRange ? min(max((raw - 64.0) / 876.0, 0), 1) : raw / 1023.0
						sum += norm
						count += 1
					}
				}
			} else {
				for y in stride(from: minY, to: maxY, by: stepY) {
					let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
					for x in stride(from: minX, to: maxX, by: stepX) {
						let raw = Double(row[x])
						let norm = isVideoRange ? min(max((raw - 16.0) / 219.0, 0), 1) : raw / 255.0
						sum += norm
						count += 1
					}
				}
			}
			return count > 0 ? sum / Double(count) : nil
		}

		guard format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB,
			  let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
		let width = CVPixelBufferGetWidth(pixelBuffer)
		let height = CVPixelBufferGetHeight(pixelBuffer)
		let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
		guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
		let minX = max(0, min(width - 1, Int((clampedRect.minX * CGFloat(width)).rounded(.down))))
		let maxX = max(minX + 1, min(width, Int((clampedRect.maxX * CGFloat(width)).rounded(.up))))
		let minY = max(0, min(height - 1, Int((clampedRect.minY * CGFloat(height)).rounded(.down))))
		let maxY = max(minY + 1, min(height, Int((clampedRect.maxY * CGFloat(height)).rounded(.up))))
		let stepX = max(1, (maxX - minX) / 16)
		let stepY = max(1, (maxY - minY) / 16)
		let isBGRA = format == kCVPixelFormatType_32BGRA

		var sum: Double = 0
		var count = 0
		for y in stride(from: minY, to: maxY, by: stepY) {
			let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
			for x in stride(from: minX, to: maxX, by: stepX) {
				let offset = x * 4
				let r: Double
				let g: Double
				let b: Double
				if isBGRA {
					b = Double(row[offset]) / 255.0
					g = Double(row[offset + 1]) / 255.0
					r = Double(row[offset + 2]) / 255.0
				} else {
					r = Double(row[offset + 1]) / 255.0
					g = Double(row[offset + 2]) / 255.0
					b = Double(row[offset + 3]) / 255.0
				}
				sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
				count += 1
			}
		}
		return count > 0 ? sum / Double(count) : nil
	}
}

@MainActor
final class DuoAdaptiveStatusBarController {
	static let shared = DuoAdaptiveStatusBarController()

	private static let queue = DispatchQueue(label: "swiftpili.duo.statusbar.luma", qos: .utility)

	private weak var activeHost: UIViewController?
	private weak var activeStage: PlayerStageController?
	private var hidden = false
	private var coverInsets = UIEdgeInsets.zero
	private weak var coverWindow: UIWindow?

	static func hidesStatus(enabled: Bool, cover: Bool, size: CGSize, controlsHidden: Bool) -> Bool {
		hidesStatus(
			coverEnabled: enabled, innerEnabled: false,
			cover: cover, inner: false,
			size: size, controlsHidden: controlsHidden
		)
	}

	static func hidesStatus(
		coverEnabled: Bool,
		innerEnabled: Bool,
		cover: Bool,
		inner: Bool,
		size: CGSize,
		controlsHidden: Bool
	) -> Bool {
		guard size.width > 0, size.height > 0 else { return false }
		if inner { return innerEnabled }
		return coverEnabled && cover && size.height > size.width && controlsHidden
	}

	func hidesStatus(for host: UIViewController) -> Bool {
		activeHost === host && hidden
	}

	func isHidingStatusBar(for view: UIView) -> Bool {
		guard hidden, let root = activeHost?.viewIfLoaded else { return false }
		return view === root || view.isDescendant(of: root)
	}

	func update(stage: PlayerStageController, active: Bool, animated: Bool) {
		guard active || activeStage === stage else { return }
		activeStage = active ? stage : nil
		guard let host = activeHost else { return }
		refresh(host: host, animated: animated)
	}

	private static func invalidateLayoutHierarchy(from host: UIViewController) {
		host.viewIfLoaded?.setNeedsLayout()
		for child in host.children {
			invalidateLayoutHierarchy(from: child)
		}
	}

	func refresh(host: UIViewController, animated: Bool = false) {
		guard activeHost === host, let root = host.viewIfLoaded else { return }
		let window = root.window
		let controls = activeStage?.standard
		let prefs = PlayerStagePreferences.shared.snapshot
		let inner = root.isDuoInnerDisplay
		let cover = root.isDuoCoverDisplay
		let next = Self.hidesStatus(
			coverEnabled: prefs.coverFollowsControls,
			innerEnabled: prefs.innerHidesStatusBar,
			cover: cover,
			inner: inner,
			size: window?.bounds.size ?? .zero,
			controlsHidden: controls?.controlsVisible == false && controls?.isDescendant(of: root) == true
		)
		if next, !inner, cover, !hidden || window !== coverWindow {
			coverWindow = window
			coverInsets = root.safeAreaInsets
		} else if !next || inner {
			coverWindow = nil
		}
		guard hidden != next else { return }
		hidden = next
		let change = {
			host.setNeedsStatusBarAppearanceUpdate()
			host.navigationController?.setNeedsStatusBarAppearanceUpdate()
			Self.invalidateLayoutHierarchy(from: host)
			root.layoutIfNeeded()
		}
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
		} else {
			change()
		}
	}

	func stableInsets(for view: UIView) -> UIEdgeInsets {
		var insets = view.safeAreaInsets
		guard hidden, let window = coverWindow, view.window === window,
			  window.isDuoCoverDisplay, !window.isDuoInnerDisplay,
			  window.bounds.height > window.bounds.width, let root = activeHost?.viewIfLoaded,
			  view.isDescendant(of: root) else { return insets }
		let frame = view.convert(view.bounds, to: window)
		insets.left = max(insets.left, coverInsets.left - frame.minX)
		insets.right = max(insets.right, coverInsets.right - (window.bounds.maxX - frame.maxX))
		return insets
	}

	private var currentStyle: UIStatusBarStyle = .lightContent
	private var lastSampleAt: TimeInterval = 0
	private var lastFlipAt: TimeInterval = 0
	private var isSampling = false
	private var generation: UInt64 = 0

	private init() {
		NotificationCenter.default.addObserver(
			forName: UserDefaults.didChangeNotification,
			object: UserDefaults.standard,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.reevaluateForPreferenceChange()
			}
		}
	}

	func register(host: UIViewController) {
		if activeHost !== host {
			activeHost = host
			hidden = false
			generation &+= 1
			isSampling = false
			lastSampleAt = 0
			lastFlipAt = 0
			applyStyle(.lightContent, animated: false)
		}
		refresh(host: host)
		if let player = PlayerViewModel.existingShared {
			sampleIfNeeded(player: player, at: CACurrentMediaTime(), force: true)
		}
	}

	func unregister(host: UIViewController) {
		guard activeHost === host else { return }
		activeHost = nil
		hidden = false
		coverWindow = nil
		generation &+= 1
		isSampling = false
		currentStyle = .lightContent
	}

	func style(for host: UIViewController) -> UIStatusBarStyle {
		guard activeHost === host else { return .lightContent }
		return currentStyle
	}

	func controlsVisibilityChanged(player: PlayerViewModel) {
		guard activeHost != nil else { return }
		if player.showControls {
			applyStyle(.lightContent, animated: true)
		} else {
			sampleIfNeeded(player: player, at: CACurrentMediaTime(), force: true)
		}
	}

	func sampleIfNeeded(player: PlayerViewModel, at now: TimeInterval, force: Bool = false) {
		guard let host = activeHost, let hostView = host.viewIfLoaded, hostView.window != nil else { return }
		guard shouldAdapt(hostView: hostView, player: player) else {
			applyStyle(.lightContent, animated: true)
			return
		}
		guard !isSampling else { return }
		guard force || (player.isPlaying && (now - lastSampleAt) >= DuoStatusBarLuminancePolicy.sampleInterval) else { return }
		guard !ProcessInfo.processInfo.isLowPowerModeEnabled,
			  ProcessInfo.processInfo.thermalState != .critical else {
			return
		}
		guard let source = player.backend.currentAmbientPixelBufferSource() else {
			applyStyle(.lightContent, animated: true)
			return
		}

		lastSampleAt = now
		isSampling = true
		let expectedGeneration = generation
		let sampleRect = resolveSampleRect(hostView: hostView, player: player)
		Self.queue.async { [weak self] in
			let luminance = DuoStatusBarLuminancePolicy.averageLuminance(
				of: source.pixelBuffer,
				normalizedRect: sampleRect
			)
			Task { @MainActor [weak self] in
				guard let self, self.generation == expectedGeneration else { return }
				self.isSampling = false
				guard let luminance, let currentHost = self.activeHost,
					  let currentView = currentHost.viewIfLoaded,
					  self.shouldAdapt(hostView: currentView, player: player) else {
					self.applyStyle(.lightContent, animated: true)
					return
				}
				let sampleTime = CACurrentMediaTime()
				let elapsed = self.lastFlipAt > 0 ? (sampleTime - self.lastFlipAt) : DuoStatusBarLuminancePolicy.minimumHoldInterval
				let next = DuoStatusBarLuminancePolicy.nextStyle(
					current: self.currentStyle,
					luminance: luminance,
					elapsedSinceFlip: elapsed
				)
				if next != self.currentStyle {
					self.lastFlipAt = sampleTime
					self.applyStyle(next, animated: true)
				}
			}
		}
	}

	private func reevaluateForPreferenceChange() {
		guard let host = activeHost, let hostView = host.viewIfLoaded,
			  let player = PlayerViewModel.existingShared else { return }
		refresh(host: host, animated: true)
		if !shouldAdapt(hostView: hostView, player: player) {
			applyStyle(.lightContent, animated: true)
		} else {
			sampleIfNeeded(player: player, at: CACurrentMediaTime(), force: true)
		}
	}

	private func shouldAdapt(hostView: UIView, player: PlayerViewModel) -> Bool {
		guard !hidden, hostView.isDuoCoverDisplay, !hostView.isDuoInnerDisplay else { return false }
		let prefs = PlayerStagePreferences.shared.snapshot
		guard !prefs.coverFollowsControls, prefs.duoCoverPlayerMode == .fullWidth, prefs.duoCoverAdaptiveStatusBar else { return false }
		guard !player.isFullscreen, !player.showControls else { return false }
		guard UIApplication.shared.applicationState == .active else { return false }
		return true
	}

	private func resolveSampleRect(hostView: UIView, player: PlayerViewModel) -> CGRect {
		var trailingBar = hostView.effectiveUserInterfaceLayoutDirection != .rightToLeft
		var barWidth = trailingBar ? hostView.safeAreaInsets.right : hostView.safeAreaInsets.left
		#if canImport(UIKit, _version: 9127.0.85)
		if #available(iOS 27.1, *), let window = hostView.window {
			let edge = window.traitCollection.verticalBarEdge
			if edge == .leading {
				trailingBar = false
				barWidth = window.safeAreaInsets.left
			} else if edge == .trailing {
				trailingBar = true
				barWidth = window.safeAreaInsets.right
			}
		}
		#endif
		let clearance = VideoDetailLayoutMetrics.panelClearance(in: hostView)
		let aspect = DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) ?? (16.0 / 9.0)
		let playerWidth = max(1, hostView.bounds.width)
		let playerHeight = max(1, playerWidth / aspect)
		return DuoStatusBarLuminancePolicy.normalizedSampleRect(
			trailingBar: trailingBar,
			barWidth: max(44, barWidth),
			playerSize: CGSize(width: playerWidth, height: playerHeight),
			statusBarMaxY: clearance > 0 ? clearance : 160
		)
	}

	private func applyStyle(_ next: UIStatusBarStyle, animated: Bool) {
		guard next != currentStyle else { return }
		currentStyle = next
		guard let host = activeHost else { return }
		let update = {
			host.setNeedsStatusBarAppearanceUpdate()
			host.navigationController?.setNeedsStatusBarAppearanceUpdate()
			host.presentedViewController?.setNeedsStatusBarAppearanceUpdate()
		}
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.25, animations: update)
		} else {
			update()
		}
	}
}

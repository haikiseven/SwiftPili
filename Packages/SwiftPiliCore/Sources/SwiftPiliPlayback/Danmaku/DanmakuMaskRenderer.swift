import QuartzCore
import SwiftPiliFoundation
import UIKit

@MainActor
public final class DanmakuMaskRenderer {
	private static let disabledLayerActions: [String: CAAction] = [
		"position": NSNull(),
		"bounds": NSNull(),
		"frame": NSNull(),
		"transform": NSNull(),
		"affineTransform": NSNull(),
		"hidden": NSNull(),
		"sublayers": NSNull(),
		"path": NSNull(),
	]

	private let container: CALayer
	private let maskLayer = CALayer()
	private let maskContentLayer = CAShapeLayer()
	private let letterboxLayers: [CALayer]
	private var segments: [Int: DanmakuMaskSegment] = [:]
	private var bounds: CGRect = .zero
	private var fit: VideoScaleMode = .fit
	private var appliedCanvas: CGSize?
	public private(set) var isEnabled: Bool
	private var hasLiveBullets = false
	nonisolated(unsafe) private var powerObservers: [NSObjectProtocol] = []

	public static var isPowerOrThermalConstrained: Bool {
		let info = ProcessInfo.processInfo
		return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
	}

	public init(container: CALayer, enabled: Bool) {
		self.container = container
		isEnabled = enabled
		maskLayer.masksToBounds = true
		maskLayer.actions = Self.disabledLayerActions
		maskContentLayer.anchorPoint = .zero
		maskContentLayer.fillColor = UIColor.black.cgColor
		maskContentLayer.fillRule = .nonZero
		maskContentLayer.contentsScale = 1.0
		maskContentLayer.actions = Self.disabledLayerActions
		maskLayer.addSublayer(maskContentLayer)
		letterboxLayers = (0..<4).map { _ in
			let bar = CALayer()
			bar.backgroundColor = UIColor.black.cgColor
			bar.isHidden = true
			bar.actions = Self.disabledLayerActions
			return bar
		}
		for bar in letterboxLayers {
			maskLayer.addSublayer(bar)
		}
		let center = NotificationCenter.default
		for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
			powerObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
				Task { @MainActor [weak self] in
					self?.withoutActions { self?.updateAttachment() }
				}
			})
		}
	}

	deinit {
		let center = NotificationCenter.default
		for observer in powerObservers { center.removeObserver(observer) }
	}

	public var segmentCount: Int { segments.count }

	public func sync(_ next: [Int: DanmakuMaskSegment]) {
		for index in segments.keys where next[index] == nil {
			maskContentLayer.removeAnimation(forKey: Self.key(index))
		}
		let added = next.filter { segments[$0.key] == nil }
		segments = next
		withoutActions {
			for segment in added.values { install(segment) }
			updateGeometryLayout()
			updateAttachment()
		}
	}

	public func clear() {
		segments.removeAll()
		appliedCanvas = nil
		withoutActions {
			maskContentLayer.removeAllAnimations()
			maskContentLayer.path = nil
			for bar in letterboxLayers { bar.isHidden = true }
			updateAttachment()
		}
	}

	public func setEnabled(_ enabled: Bool) {
		guard enabled != isEnabled else { return }
		isEnabled = enabled
		withoutActions { updateAttachment() }
	}

	public func setHasLiveBullets(_ hasLive: Bool) {
		guard hasLive != hasLiveBullets else { return }
		hasLiveBullets = hasLive
		withoutActions { updateAttachment() }
	}

	public func setGeometry(bounds newBounds: CGRect, fit newFit: VideoScaleMode) {
		guard newBounds != bounds || newFit != fit else { return }
		bounds = newBounds
		fit = newFit
		withoutActions {
			updateGeometryLayout()
			updateAttachment()
		}
	}

	private func updateAttachment() {
		let wanted = isEnabled && hasLiveBullets && !segments.isEmpty
			&& bounds.width > 0 && bounds.height > 0
			&& !Self.isPowerOrThermalConstrained
		if wanted, container.mask !== maskLayer {
			updateGeometryLayout()
			container.mask = maskLayer
		} else if !wanted, container.mask != nil {
			container.mask = nil
		}
	}

	private func updateGeometryLayout() {
		maskLayer.frame = bounds
		guard bounds.width > 0, bounds.height > 0,
			  let canvas = segments.values.first?.canvas else {
			for bar in letterboxLayers { bar.isHidden = true }
			return
		}
		let canvasWidth = max(canvas.width, 1)
		let canvasHeight = max(canvas.height - 1, 1)
		if appliedCanvas != canvas {
			appliedCanvas = canvas
			let canvasRect = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
			maskContentLayer.bounds = canvasRect
			maskContentLayer.path = CGPath(rect: canvasRect, transform: nil)
		}
		let rect = Self.picture(canvas: canvas, bounds: bounds.size, fit: fit)
		maskContentLayer.position = rect.origin
		maskContentLayer.setAffineTransform(
			CGAffineTransform(scaleX: rect.width / canvasWidth, y: rect.height / canvasHeight)
		)
		let bars = Self.letterbox(canvas: canvas, bounds: bounds.size, fit: fit)
		for (index, barLayer) in letterboxLayers.enumerated() {
			if index < bars.count {
				barLayer.frame = bars[index]
				barLayer.isHidden = false
			} else {
				barLayer.isHidden = true
			}
		}
	}

	private func install(_ segment: DanmakuMaskSegment) {
		guard !segment.frames.isEmpty, let timing = Self.timing(for: segment) else { return }
		let animation = CAKeyframeAnimation(keyPath: "path")
		animation.values = segment.frames.map(\.path)
		animation.keyTimes = timing.keyTimes.map { NSNumber(value: $0) }
		animation.calculationMode = .discrete
		animation.beginTime = timing.beginTime
		animation.duration = timing.duration
		animation.fillMode = .removed
		animation.isRemovedOnCompletion = false
		animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 24)
		maskContentLayer.add(animation, forKey: Self.key(segment.index))
	}

	private func withoutActions(_ body: () -> Void) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		body()
		CATransaction.commit()
	}

	private static func key(_ index: Int) -> String { "mask.\(index)" }

	// MARK: - Pure geometry and timing

	public struct Timing: Equatable, Sendable {
		public let beginTime: TimeInterval
		public let duration: TimeInterval
		public let keyTimes: [Double]
	}

	public nonisolated static let earliestBeginTime: TimeInterval = 0.000_001

	public nonisolated static func timing(for segment: DanmakuMaskSegment) -> Timing? {
		let begin = max(segment.start, earliestBeginTime)
		let duration = segment.end - begin
		guard duration > 0, !segment.frames.isEmpty else { return nil }
		var keyTimes: [Double] = []
		keyTimes.reserveCapacity(segment.frames.count + 1)
		keyTimes.append(0)
		var previous = 0.0
		for frame in segment.frames.dropFirst() {
			let fraction = min(1, max(previous, (frame.time - begin) / duration))
			keyTimes.append(fraction)
			previous = fraction
		}
		keyTimes.append(1)
		return Timing(beginTime: begin, duration: duration, keyTimes: keyTimes)
	}

	public nonisolated static func picture(canvas: CGSize, bounds: CGSize, fit: VideoScaleMode) -> CGRect {
		let width = max(canvas.width, 1)
		let height = max(canvas.height - 1, 1)
		let scale: CGFloat
		switch fit {
		case .stretch:
			return CGRect(origin: .zero, size: bounds)
		case .fit:
			scale = min(bounds.width / width, bounds.height / height)
		case .fill:
			scale = max(bounds.width / width, bounds.height / height)
		}
		let size = CGSize(width: width * scale, height: height * scale)
		return CGRect(
			x: (bounds.width - size.width) / 2,
			y: (bounds.height - size.height) / 2,
			width: size.width,
			height: size.height
		)
	}

	public nonisolated static func transform(canvas: CGSize, bounds: CGSize, fit: VideoScaleMode) -> CGAffineTransform {
		let rect = picture(canvas: canvas, bounds: bounds, fit: fit)
		let width = max(canvas.width, 1)
		let height = max(canvas.height - 1, 1)
		return CGAffineTransform(translationX: rect.minX, y: rect.minY)
			.scaledBy(x: rect.width / width, y: rect.height / height)
	}

	public nonisolated static func letterbox(canvas: CGSize, bounds: CGSize, fit: VideoScaleMode) -> [CGRect] {
		let container = CGRect(origin: .zero, size: bounds)
		let rect = picture(canvas: canvas, bounds: bounds, fit: fit).intersection(container)
		guard !rect.isNull, !rect.isEmpty else { return [container] }
		return [
			CGRect(x: 0, y: 0, width: bounds.width, height: rect.minY),
			CGRect(x: 0, y: rect.maxY, width: bounds.width, height: bounds.height - rect.maxY),
			CGRect(x: 0, y: rect.minY, width: rect.minX, height: rect.height),
			CGRect(x: rect.maxX, y: rect.minY, width: bounds.width - rect.maxX, height: rect.height),
		].filter { $0.width > 0.5 && $0.height > 0.5 }
	}
}

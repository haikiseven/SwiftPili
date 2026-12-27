import CoreVideo
import Foundation
import os
import UIKit

public enum VideoEnhancementGuardrails {
	public static let maxInputLongEdge = 1920
	public static let maxInputShortEdge = 1080

	private static let memoryPressureCooldown: Duration = .seconds(30)
	private static let lastMemoryWarning = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
	private nonisolated(unsafe) static let memoryWarningObserver: NSObjectProtocol =
		NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: nil
		) { _ in
			lastMemoryWarning.withLock { $0 = .now }
		}

	public static var isUnderMemoryPressure: Bool {
		_ = memoryWarningObserver
		guard let last = lastMemoryWarning.withLock({ $0 }) else { return false }
		return last.duration(to: .now) < memoryPressureCooldown
	}

	public static func isWithin(
		width: Int,
		height: Int,
		limit: VideoEnhancementMaxInputResolution
	) -> Bool {
		limit.contains(width: width, height: height)
	}

	public static func isWithin1080p(width: Int, height: Int) -> Bool {
		isWithin(width: width, height: height, limit: .p1080)
	}

	public static func isThermalThrottled(
		_ state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
	) -> Bool {
		state == .serious || state == .critical
	}

	/// When `forceFrameInterpolation` is active, ignores `.serious` thermal throttling and retains
	/// only `.critical` OS emergency shutdown protection.
	public static func isThermalBlocked(
		_ state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
		forceFrameInterpolation: Bool = false
	) -> Bool {
		forceFrameInterpolation ? (state == .critical) : isThermalThrottled(state)
	}

	public static func is10BitBiPlanar(_ pixelBuffer: CVPixelBuffer) -> Bool {
		let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
		return format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
			|| format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
	}

	public static func isHDRTransfer(_ pixelBuffer: CVPixelBuffer) -> Bool {
		if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferLogTransferFunctionKey, nil) != nil {
			return true
		}
		if let transfer = CVBufferCopyAttachment(
			pixelBuffer,
			kCVImageBufferTransferFunctionKey,
			nil
		) {
			if CFEqual(transfer, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)
				|| CFEqual(transfer, kCVImageBufferTransferFunction_ITU_R_2100_HLG)
				|| CFEqual(transfer, kCVImageBufferTransferFunction_Linear) {
				return true
			}
		}
		return false
	}

	public static func isSDR8Bit(_ pixelBuffer: CVPixelBuffer) -> Bool {
		let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
		let is8BitFormat = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
			|| format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
			|| format == kCVPixelFormatType_32BGRA
		guard is8BitFormat else { return false }
		return !isHDRTransfer(pixelBuffer)
	}

	/// True for both 8-bit SDR (`420v`, `420f`, `BGRA`) and 10-bit SDR (`x420`, `xf20`, e.g. Bilibili HEVC Main10 / AV1).
	public static func isSDR(_ pixelBuffer: CVPixelBuffer) -> Bool {
		guard isSupportedInterpolationBuffer(pixelBuffer) else { return false }
		return !isHDRTransfer(pixelBuffer)
	}

	/// Every progressive 8-bit and 10-bit format native interpolation supports, including HDR10 and Dolby Vision.
	public static func isSupportedInterpolationBuffer(_ pixelBuffer: CVPixelBuffer) -> Bool {
		let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
		return format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
			|| format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
			|| format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
			|| format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
			|| format == kCVPixelFormatType_32BGRA
	}

	/// Low Power Mode means the person asked the system to save energy; GPU enhancement
	/// yields to it unless frame interpolation is explicitly forced.
	public static func isLowPowerBlocked(
		_ lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
		forceFrameInterpolation: Bool = false
	) -> Bool {
		lowPowerMode && !forceFrameInterpolation
	}

	public static func commonBypassReason(
		configuration: VideoEnhancementConfiguration,
		pixelBuffer: CVPixelBuffer,
		thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
		memoryPressure: Bool = VideoEnhancementGuardrails.isUnderMemoryPressure,
		lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
	) -> String? {
		if configuration.isLiveStream {
			return "VOD only"
		}
		let forceFI = configuration.isForceInterpolationActive
		if isThermalBlocked(thermalState, forceFrameInterpolation: forceFI) {
			return "Thermal throttling"
		}
		if isLowPowerBlocked(lowPowerMode, forceFrameInterpolation: forceFI) {
			return "Low Power Mode"
		}
		if memoryPressure, !forceFI {
			return "Memory pressure"
		}
		if configuration.frameInterpolationEnabled {
			if !isSupportedInterpolationBuffer(pixelBuffer) {
				return "Unsupported pixel format"
			}
			if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferLogTransferFunctionKey, nil) != nil {
				return "HDR / log transfer"
			}
			return nil
		}
		if !isSDR(pixelBuffer) {
			return "HDR / 10-bit"
		}
		return nil
	}

	public static func superResolutionBypassReason(
		_ pixelBuffer: CVPixelBuffer,
		maxInputResolution: VideoEnhancementMaxInputResolution = .p1080
	) -> String? {
		if !isSDR(pixelBuffer) {
			return "HDR / 10-bit"
		}
		return isWithin(
			width: CVPixelBufferGetWidth(pixelBuffer),
			height: CVPixelBufferGetHeight(pixelBuffer),
			limit: maxInputResolution
		) ? nil : maxInputResolution.bypassReason
	}
}

public enum VideoFramePairFormat {
	private nonisolated(unsafe) static let fieldKeys: [CFString] = [
		kCVImageBufferFieldCountKey,
		kCVImageBufferFieldDetailKey,
		kCVImageBufferChromaLocationBottomFieldKey,
	]

	/// Static color and geometry attachments that must match across an interpolated pair. Per-frame HDR metadata is still
	/// copied onto synthesized frames without rejecting the pair.
	private nonisolated(unsafe) static let pairMatchKeys: [CFString] = [
		kCVImageBufferColorPrimariesKey,
		kCVImageBufferTransferFunctionKey,
		kCVImageBufferYCbCrMatrixKey,
		kCVImageBufferGammaLevelKey,
		kCVImageBufferCleanApertureKey,
		kCVImageBufferPreferredCleanApertureKey,
		kCVImageBufferPixelAspectRatioKey,
		kCVImageBufferDisplayDimensionsKey,
		kCVImageBufferChromaLocationTopFieldKey,
		kCVImageBufferLogTransferFunctionKey,
	]

	private nonisolated(unsafe) static let interpretationKeys: [CFString] = [
		kCVImageBufferColorPrimariesKey,
		kCVImageBufferTransferFunctionKey,
		kCVImageBufferYCbCrMatrixKey,
		kCVImageBufferGammaLevelKey,
		kCVImageBufferICCProfileKey,
		kCVImageBufferCGColorSpaceKey,
		kCVImageBufferCleanApertureKey,
		kCVImageBufferPreferredCleanApertureKey,
		kCVImageBufferPixelAspectRatioKey,
		kCVImageBufferDisplayDimensionsKey,
		kCVImageBufferChromaLocationTopFieldKey,
		kCVImageBufferLogTransferFunctionKey,
		kCVImageBufferMasteringDisplayColorVolumeKey,
		kCVImageBufferContentLightLevelInfoKey,
		kCVImageBufferAmbientViewingEnvironmentKey,
		kCVImageBufferAlphaChannelModeKey,
		kCVImageBufferAlphaChannelIsOpaque,
	]

	private nonisolated(unsafe) static let allKeys: [CFString] = interpretationKeys + fieldKeys

	public static func hasSameStorageFormat(_ source: CVPixelBuffer, _ destination: CVPixelBuffer) -> Bool {
		CVPixelBufferGetWidth(source) == CVPixelBufferGetWidth(destination)
			&& CVPixelBufferGetHeight(source) == CVPixelBufferGetHeight(destination)
			&& CVPixelBufferGetPixelFormatType(source) == CVPixelBufferGetPixelFormatType(destination)
	}

	public static func matches(_ previous: CVPixelBuffer, _ current: CVPixelBuffer) -> Bool {
		guard hasSameStorageFormat(previous, current) else { return false }
		let previousIsInterlaced = isInterlaced(previous)
		guard previousIsInterlaced == isInterlaced(current) else { return false }
		let keys = previousIsInterlaced ? (pairMatchKeys + fieldKeys) : pairMatchKeys
		for key in keys {
			switch (CVBufferCopyAttachment(previous, key, nil), CVBufferCopyAttachment(current, key, nil)) {
			case (nil, nil):
				continue
			case let (lhs?, rhs?):
				if !CFEqual(lhs, rhs) { return false }
			default:
				return false
			}
		}
		return true
	}

	public static func interpolationBypassReason(_ buffer: CVPixelBuffer) -> String? {
		if !VideoEnhancementGuardrails.isSupportedInterpolationBuffer(buffer) {
			return "Unsupported pixel format"
		}
		if CVBufferCopyAttachment(buffer, kCVImageBufferLogTransferFunctionKey, nil) != nil {
			return "HDR / log transfer"
		}
		return isInterlaced(buffer) ? "Interlaced input" : nil
	}

	private static func isInterlaced(_ buffer: CVPixelBuffer) -> Bool {
		if let value = CVBufferCopyAttachment(buffer, kCVImageBufferFieldCountKey, nil),
		   CFGetTypeID(value) == CFNumberGetTypeID(),
		   let number = value as? NSNumber,
		   let count = Int(exactly: number), count == 1 || count == 2 {
			return count == 2
		}
		guard let detail = CVBufferCopyAttachment(buffer, kCVImageBufferFieldDetailKey, nil) else { return false }
		return CFEqual(detail, kCVImageBufferFieldDetailTemporalTopFirst)
			|| CFEqual(detail, kCVImageBufferFieldDetailTemporalBottomFirst)
			|| CFEqual(detail, kCVImageBufferFieldDetailSpatialFirstLineEarly)
			|| CFEqual(detail, kCVImageBufferFieldDetailSpatialFirstLineLate)
	}

	public static func copyInterpretation(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
		precondition(hasSameStorageFormat(source, destination))
		CVBufferPropagateAttachments(source, destination)
		for key in allKeys {
			var mode = CVAttachmentMode.shouldPropagate
			if let value = CVBufferCopyAttachment(source, key, &mode) {
				CVBufferSetAttachment(destination, key, value, mode)
			} else {
				CVBufferRemoveAttachment(destination, key)
			}
		}
	}
}

/// Pixel size of the layer showing the video. SR beyond the on-screen magnification is wasted because the layer scales it back down.
public struct VideoEnhancementDisplaySurface: Equatable, Sendable {
	/// Below this on-screen magnification SR has no visible benefit and is skipped.
	public static let minimumUsefulMagnification: Float = 1.15

	public let pixelWidth: Int
	public let pixelHeight: Int
	/// Aspect-fill / stretch crops or distorts, so magnification follows the larger ratio.
	public let fills: Bool

	public init(pixelWidth: Int, pixelHeight: Int, fills: Bool) {
		self.pixelWidth = pixelWidth
		self.pixelHeight = pixelHeight
		self.fills = fills
	}

	/// How much the source is magnified on screen.
	public func magnification(inputWidth: Int, inputHeight: Int) -> Float? {
		guard pixelWidth > 0, pixelHeight > 0, inputWidth > 0, inputHeight > 0 else { return nil }
		let horizontal = Float(pixelWidth) / Float(inputWidth)
		let vertical = Float(pixelHeight) / Float(inputHeight)
		return fills ? max(horizontal, vertical) : min(horizontal, vertical)
	}

	/// Scale cap for a backend, or nil when SR would not be visible.
	public func superResolutionCap(
		inputWidth: Int, inputHeight: Int, requested: Float, mode: VideoSuperResolutionMode
	) -> Float? {
		guard let magnification = magnification(inputWidth: inputWidth, inputHeight: inputHeight) else {
			return requested
		}
		guard magnification >= Self.minimumUsefulMagnification else { return nil }
		switch mode {
		case .off: return nil
		// MetalFX supports arbitrary output sizes; match the screen.
		case .metalFXSpatial: return min(requested, magnification)
		}
	}
}

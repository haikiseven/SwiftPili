import CoreVideo
import Foundation
#if !os(tvOS)
import Metal
#if canImport(MetalFX)
import MetalFX
#endif
#if !targetEnvironment(simulator)
import VideoToolbox
#endif
#endif

public enum VideoSuperResolutionRasterBudget {
	public static let longestEdge = 3840
	public static let pixelCount = 3840 * 2160

	public static func contains(width: Int, height: Int) -> Bool {
		width > 0 && height > 0 && max(width, height) <= longestEdge && width * height <= pixelCount
	}
}

public enum VideoSuperResolutionMode: String, Codable, CaseIterable, Identifiable, Sendable {
	case off
	case metalFXSpatial

	public var id: String { rawValue }

	public var settingsLabel: String {
		switch self {
		case .off: String(localized: "Off")
		case .metalFXSpatial: String(localized: "MetalFX Spatial")
		}
	}

	public var shortLabel: String {
		switch self {
		case .off: String(localized: "Off")
		case .metalFXSpatial: "MetalFX"
		}
	}

	public var menuLabel: String { shortLabel }

	public var telemetryLabel: String {
		switch self {
		case .off: "Off"
		case .metalFXSpatial: "MetalFX SR"
		}
	}

	public var persistenceValue: String {
		switch self {
		case .off: "off"
		case .metalFXSpatial: "metalfx_spatial"
		}
	}

	public init?(persistedValue: String) {
		switch persistedValue {
		case "off":
			self = .off
		case "metalfx_spatial", "metalFXSpatial", "videotoolbox_ml", "videoToolboxML":
			self = .metalFXSpatial
		default:
			return nil
		}
	}
}

public enum VideoFrameInterpolationBackend: String, Codable, CaseIterable, Identifiable, Sendable {
	case auto = "auto"
	case videoToolbox = "videotoolbox"
	case visionOpticalFlow = "vision_optical_flow"

	public var id: Self { self }

	public var label: String {
		switch self {
		case .auto:
			String(localized: "Auto")
		case .videoToolbox:
			String(localized: "iOS 26 System", defaultValue: "iOS 26 System")
		case .visionOpticalFlow:
			String(localized: "Optical Flow (iOS 18+)", defaultValue: "Optical Flow (iOS 18+)")
		}
	}

	public var telemetryLabel: String {
		switch self {
		case .auto:
			resolved().telemetryLabel
		case .videoToolbox:
			"VT System"
		case .visionOpticalFlow:
			"Vision Flow"
		}
	}

	public var persistenceValue: String { rawValue }

	public init?(persistedValue: String) {
		switch persistedValue {
		case "auto":
			self = .auto
		case "videotoolbox", "videoToolbox":
			self = .videoToolbox
		case "vision_optical_flow", "visionOpticalFlow", "vision":
			self = .visionOpticalFlow
		default:
			return nil
		}
	}

	/// Resolves the preference to a runtime backend. `.auto` uses VideoToolbox when iOS 26 frame rate conversion is supported,
	/// otherwise Vision; `.videoToolbox` falls back to Vision when unsupported.
	public func resolved(
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> Self {
		switch self {
		case .auto, .videoToolbox:
			vtSupported ? .videoToolbox : .visionOpticalFlow
		case .visionOpticalFlow:
			.visionOpticalFlow
		}
	}

	public func supportsArbitraryPhases(
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> Bool {
		switch resolved(vtSupported: vtSupported) {
		case .videoToolbox, .auto:
			false
		case .visionOpticalFlow:
			true
		}
	}

	public func isSelectable(
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> Bool {
		switch self {
		case .auto, .visionOpticalFlow:
			true
		case .videoToolbox:
			vtSupported
		}
	}

	public static func selectableBackends(
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> [Self] {
		allCases.filter { $0.isSelectable(vtSupported: vtSupported) }
	}
}

public enum VideoInterpolationRate: Int, Codable, CaseIterable, Identifiable, Sendable {
	case doubleRate = 0
	case fps60 = 60
	case fps120 = 120

	public var id: Self { self }

	public init(persistedValue: Int) {
		switch persistedValue {
		case 0:
			self = .doubleRate
		case 1...75:
			self = .fps60
		case 76...:
			self = .fps120
		default:
			self = .doubleRate
		}
	}

	public var persistedValue: Int { rawValue }

	public var targetFPS: Int? {
		switch self {
		case .doubleRate: nil
		case .fps60: 60
		case .fps120: 120
		}
	}

	public var label: String {
		switch self {
		case .doubleRate: String(localized: "2× Source Frame Rate")
		case .fps60: String(localized: "Up to 60 fps")
		case .fps120: String(localized: "Up to 120 fps")
		}
	}

	public var shortStatsLabel: String {
		switch self {
		case .doubleRate: "2×"
		case .fps60: "60 fps"
		case .fps120: "120 fps"
		}
	}
}

public enum VideoSuperResolutionScale: Int, Codable, CaseIterable, Identifiable, Sendable {
	case two = 2
	case three = 3
	case four = 4

	public var id: Self { self }
	public var factor: Float { Float(rawValue) }

	public var label: String {
		switch self {
		case .two: String(localized: "Up to 2×")
		case .three: String(localized: "Up to 3×")
		case .four: String(localized: "Up to 4×")
		}
	}
}

public enum VideoSuperResolutionSharpness: String, Codable, CaseIterable, Identifiable, Sendable {
	case off
	case light
	case standard
	case strong

	public var id: Self { self }

	public var label: String {
		switch self {
		case .off: String(localized: "Off")
		case .light: String(localized: "VideoEnhancementSharpnessLight", defaultValue: "Light")
		case .standard: String(localized: "Standard")
		case .strong: String(localized: "Strong")
		}
	}

	public var rcasStrength: Float {
		switch self {
		case .off: 0
		case .light: 0.45
		case .standard: 0.80
		case .strong: 1.00
		}
	}
}

public struct VideoSuperResolutionDimensions: Equatable, Hashable, Sendable {
	public let width: Int
	public let height: Int
}

public enum VideoSuperResolutionTargetOutcome: Equatable, Sendable {
	case output(VideoSuperResolutionDimensions)
	case alreadyAtOrAboveTarget
	case exceedsRasterBudget
}

public enum VideoSuperResolutionTargetResolution: Equatable, Hashable, Codable, Sendable {
	case auto
	case p1080
	case p1440
	case p2160
	case custom(Int)

	public init(from decoder: any Decoder) throws {
		let container = try decoder.singleValueContainer()
		let raw = try container.decode(Int.self)
		self.init(persistedValue: raw)
	}

	public func encode(to encoder: any Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(persistedValue)
	}

	public static let minimumCustomShortEdge = 720
	public static let maximumCustomShortEdge = 2160
	public static let customStep = 60

	public enum Preset: String, CaseIterable, Identifiable, Sendable {
		case auto
		case p1080
		case p1440
		case p2160
		case custom

		public var id: Self { self }

		public var label: String {
			switch self {
			case .auto: String(localized: "Auto (Screen)")
			case .p1080: "1080p"
			case .p1440: String(localized: "1440p (2K)")
			case .p2160: String(localized: "2160p (4K)")
			case .custom: String(localized: "Custom")
			}
		}
	}

	public static func clampedCustomShortEdge(_ shortEdge: Int) -> Int {
		let clamped = min(maximumCustomShortEdge, max(minimumCustomShortEdge, shortEdge))
		return max(2, (clamped / 2) * 2)
	}

	public static func fromShortEdge(_ shortEdge: Int) -> Self {
		let normalized = clampedCustomShortEdge(shortEdge)
		switch normalized {
		case 1080: return .p1080
		case 1440: return .p1440
		case 2160: return .p2160
		default: return .custom(normalized)
		}
	}

	public init(persistedValue: Int) {
		guard persistedValue > 0 else {
			self = .auto
			return
		}
		self = Self.fromShortEdge(persistedValue)
	}

	public var persistedValue: Int { shortEdge ?? 0 }

	public var shortEdge: Int? {
		switch self {
		case .auto: nil
		case .p1080: 1080
		case .p1440: 1440
		case .p2160: 2160
		case let .custom(value): Self.clampedCustomShortEdge(value)
		}
	}

	public var isManual: Bool { shortEdge != nil }

	public var preset: Preset {
		switch self {
		case .auto: .auto
		case .p1080: .p1080
		case .p1440: .p1440
		case .p2160: .p2160
		case .custom: .custom
		}
	}

	public var label: String {
		switch self {
		case .auto: String(localized: "Auto (Screen)")
		case .p1080: "1080p"
		case .p1440: String(localized: "1440p (2K)")
		case .p2160: String(localized: "2160p (4K)")
		case let .custom(value): "\(Self.clampedCustomShortEdge(value))p"
		}
	}

	public static func customDefault(from current: Self) -> Self {
		switch current {
		case .custom: current
		case .auto, .p1080: .custom(1200)
		case .p1440: .custom(1620)
		case .p2160: .custom(1800)
		}
	}

	/// Even, aspect-preserving MetalFX output size within the 3840x2160 budget and the 4x scale cap.
	public static func resolveMetalFXOutput(
		inputWidth: Int,
		inputHeight: Int,
		targetShortEdge: Int
	) -> VideoSuperResolutionTargetOutcome {
		guard inputWidth > 0, inputHeight > 0, targetShortEdge > 0,
			  VideoSuperResolutionRasterBudget.contains(width: inputWidth, height: inputHeight) else {
			return .exceedsRasterBudget
		}
		let inputShort = min(inputWidth, inputHeight)
		guard inputShort < targetShortEdge else {
			return .alreadyAtOrAboveTarget
		}
		let inputLong = max(inputWidth, inputHeight)
		let desiredScale = Double(targetShortEdge) / Double(inputShort)
		let maxEdgeScale = Double(VideoSuperResolutionRasterBudget.longestEdge) / Double(inputLong)
		let maxAreaScale = (Double(VideoSuperResolutionRasterBudget.pixelCount)
			/ Double(inputWidth * inputHeight)).squareRoot()
		let scale = min(desiredScale, 4.0, maxEdgeScale, maxAreaScale)
		guard scale.isFinite, scale > 1.0 else {
			return .exceedsRasterBudget
		}

		func evenNearest(_ value: Double) -> Int { max(2, Int((value / 2.0).rounded()) * 2) }
		func evenDown(_ value: Double) -> Int { max(2, Int((value / 2.0).rounded(.down)) * 2) }

		var outWidth = evenNearest(Double(inputWidth) * scale)
		var outHeight = evenNearest(Double(inputHeight) * scale)
		if !VideoSuperResolutionRasterBudget.contains(width: outWidth, height: outHeight) {
			outWidth = evenDown(Double(inputWidth) * scale)
			outHeight = evenDown(Double(inputHeight) * scale)
		}
		guard outWidth > inputWidth, outHeight > inputHeight,
			  VideoSuperResolutionRasterBudget.contains(width: outWidth, height: outHeight) else {
			return .exceedsRasterBudget
		}
		return .output(VideoSuperResolutionDimensions(width: outWidth, height: outHeight))
	}
}

public enum VideoEnhancementMaxInputResolution: String, Codable, CaseIterable, Identifiable, Sendable {
	case p1080 = "1080p"
	case p1440 = "1440p"
	case unlimited = "unlimited"

	public var id: Self { self }

	public var label: String {
		switch self {
		case .p1080: String(localized: "Up to 1080p")
		case .p1440: String(localized: "Up to 1440p (2K)")
		case .unlimited: String(localized: "Up to 4K (Unlimited)")
		}
	}

	public var bypassReason: String {
		switch self {
		case .p1080: "Resolution > 1080p"
		case .p1440: "Resolution > 1440p"
		case .unlimited: "Resolution > 4K"
		}
	}

	public func contains(width: Int, height: Int) -> Bool {
		guard width > 0, height > 0 else { return false }
		let longEdge = max(width, height)
		let shortEdge = min(width, height)
		switch self {
		case .p1080:
			// Include standard 1920x1080, 16-aligned 1920x1088, DCI 2048x1080, and 21:9 cinema 1080p (up to 2560x1080).
			return shortEdge <= 1088 && longEdge <= 2560 && (width * height) <= (2560 * 1088)
		case .p1440:
			return shortEdge <= 1448 && longEdge <= 3440 && (width * height) <= (3440 * 1448)
		case .unlimited:
			return VideoSuperResolutionRasterBudget.contains(width: width, height: height)
		}
	}
}

public enum VideoEnhancementConfigurationChange: Equatable, Sendable {
	case unchanged
	case shaderUniformOnly
	case interpolationBackendAliasOnly
	case interpolationBackendHotSwap(
		outgoing: VideoFrameInterpolationBackend,
		incoming: VideoFrameInterpolationBackend
	)
	case fullPipelineReset
}

public struct VideoEnhancementConfiguration: Equatable, Codable, Sendable {
	public var superResolutionMode: VideoSuperResolutionMode = .off
	public var frameInterpolationEnabled: Bool = false
	public var frameInterpolationBackend: VideoFrameInterpolationBackend = .auto
	public var interpolationRate: VideoInterpolationRate = .doubleRate
	/// Locks optical flow to `.ultra`, extends the lookahead to 0.45 s and ignores fair or serious thermal and busy step-downs;
	/// only critical thermal state stops it.
	public var forceFrameInterpolation: Bool = false
	public var superResolutionScale: VideoSuperResolutionScale = .two
	public var superResolutionTargetResolution: VideoSuperResolutionTargetResolution = .auto
	public var superResolutionSharpness: VideoSuperResolutionSharpness = .standard
	/// Real-time split-screen A/B comparison (left: bilinear original, right: MetalFX + RCAS).
	public var superResolutionSplitCompare: Bool = false
	public var maxInputResolution: VideoEnhancementMaxInputResolution = .p1080
	public var isLiveStream: Bool = false
	/// Caps SR output at the on-screen pixel size and skips SR when it would not be visible. A manual MetalFX target overrides it.
	public var limitToScreenResolution: Bool = true

	public static let disabled = Self()

	public init(
		superResolutionMode: VideoSuperResolutionMode = .off,
		frameInterpolationEnabled: Bool = false,
		frameInterpolationBackend: VideoFrameInterpolationBackend = .auto,
		interpolationRate: VideoInterpolationRate = .doubleRate,
		forceFrameInterpolation: Bool = false,
		superResolutionScale: VideoSuperResolutionScale = .two,
		superResolutionTargetResolution: VideoSuperResolutionTargetResolution = .auto,
		superResolutionSharpness: VideoSuperResolutionSharpness = .standard,
		superResolutionSplitCompare: Bool = false,
		maxInputResolution: VideoEnhancementMaxInputResolution = .p1080,
		isLiveStream: Bool = false,
		limitToScreenResolution: Bool = true
	) {
		self.superResolutionMode = superResolutionMode
		self.frameInterpolationEnabled = frameInterpolationEnabled
		self.frameInterpolationBackend = frameInterpolationBackend
		self.interpolationRate = interpolationRate
		self.forceFrameInterpolation = forceFrameInterpolation
		self.superResolutionScale = superResolutionScale
		self.superResolutionTargetResolution = superResolutionTargetResolution
		self.superResolutionSharpness = superResolutionSharpness
		self.superResolutionSplitCompare = superResolutionSplitCompare
		self.maxInputResolution = maxInputResolution
		self.isLiveStream = isLiveStream
		self.limitToScreenResolution = limitToScreenResolution
	}

	private enum CodingKeys: String, CodingKey {
		case superResolutionMode
		case frameInterpolationEnabled
		case frameInterpolationBackend
		case interpolationRate
		case forceFrameInterpolation
		case superResolutionScale
		case superResolutionTargetResolution
		case superResolutionSharpness
		case superResolutionSplitCompare
		case maxInputResolution
		case isLiveStream
		case limitToScreenResolution
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		superResolutionMode = try container.decodeIfPresent(
			VideoSuperResolutionMode.self, forKey: .superResolutionMode
		) ?? .off
		frameInterpolationEnabled = try container.decodeIfPresent(
			Bool.self, forKey: .frameInterpolationEnabled
		) ?? false
		if let rawBackend = try container.decodeIfPresent(String.self, forKey: .frameInterpolationBackend) {
			frameInterpolationBackend = VideoFrameInterpolationBackend(persistedValue: rawBackend) ?? .auto
		} else {
			frameInterpolationBackend = .auto
		}
		interpolationRate = try container.decodeIfPresent(
			VideoInterpolationRate.self, forKey: .interpolationRate
		) ?? .doubleRate
		forceFrameInterpolation = try container.decodeIfPresent(
			Bool.self, forKey: .forceFrameInterpolation
		) ?? false
		superResolutionScale = try container.decodeIfPresent(
			VideoSuperResolutionScale.self, forKey: .superResolutionScale
		) ?? .two
		superResolutionTargetResolution = try container.decodeIfPresent(
			VideoSuperResolutionTargetResolution.self, forKey: .superResolutionTargetResolution
		) ?? .auto
		superResolutionSharpness = try container.decodeIfPresent(
			VideoSuperResolutionSharpness.self, forKey: .superResolutionSharpness
		) ?? .standard
		superResolutionSplitCompare = try container.decodeIfPresent(
			Bool.self, forKey: .superResolutionSplitCompare
		) ?? false
		maxInputResolution = try container.decodeIfPresent(
			VideoEnhancementMaxInputResolution.self, forKey: .maxInputResolution
		) ?? .p1080
		isLiveStream = try container.decodeIfPresent(Bool.self, forKey: .isLiveStream) ?? false
		limitToScreenResolution = try container.decodeIfPresent(
			Bool.self, forKey: .limitToScreenResolution
		) ?? true
	}

	public var isRequested: Bool {
		superResolutionMode != .off || frameInterpolationEnabled
	}

	public var isForceInterpolationActive: Bool {
		frameInterpolationEnabled && forceFrameInterpolation
	}

	public var resolvedFrameInterpolationBackend: VideoFrameInterpolationBackend {
		resolvedFrameInterpolationBackend()
	}

	public func resolvedFrameInterpolationBackend(
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> VideoFrameInterpolationBackend {
		frameInterpolationBackend.resolved(vtSupported: vtSupported)
	}

	public static var selectableFrameInterpolationBackends: [VideoFrameInterpolationBackend] {
		VideoFrameInterpolationBackend.selectableBackends()
	}

	public static func selectableFrameInterpolationBackends(
		vtSupported: Bool
	) -> [VideoFrameInterpolationBackend] {
		VideoFrameInterpolationBackend.selectableBackends(vtSupported: vtSupported)
	}

	/// True when the change only touches live uniforms or forced interpolation and needs no pipeline flush.
	public func isShaderUniformOnlyChange(from other: Self) -> Bool {
		superResolutionMode == other.superResolutionMode
			&& frameInterpolationEnabled == other.frameInterpolationEnabled
			&& frameInterpolationBackend == other.frameInterpolationBackend
			&& interpolationRate == other.interpolationRate
			&& superResolutionScale == other.superResolutionScale
			&& superResolutionTargetResolution == other.superResolutionTargetResolution
			&& maxInputResolution == other.maxInputResolution
			&& isLiveStream == other.isLiveStream
			&& limitToScreenResolution == other.limitToScreenResolution
	}

	/// Returns `true` when changing from `other` only alters `frameInterpolationBackend`
	/// while every other enhancement setting stays identical.
	public func isFrameInterpolationBackendOnlyChange(from other: Self) -> Bool {
		frameInterpolationBackend != other.frameInterpolationBackend
			&& superResolutionMode == other.superResolutionMode
			&& frameInterpolationEnabled == other.frameInterpolationEnabled
			&& interpolationRate == other.interpolationRate
			&& forceFrameInterpolation == other.forceFrameInterpolation
			&& superResolutionScale == other.superResolutionScale
			&& superResolutionTargetResolution == other.superResolutionTargetResolution
			&& superResolutionSharpness == other.superResolutionSharpness
			&& superResolutionSplitCompare == other.superResolutionSplitCompare
			&& maxInputResolution == other.maxInputResolution
			&& isLiveStream == other.isLiveStream
			&& limitToScreenResolution == other.limitToScreenResolution
	}

	public func changeKind(
		from other: Self,
		vtSupported: Bool = VideoEnhancementCapabilities.supportsVideoToolboxFrameInterpolation
	) -> VideoEnhancementConfigurationChange {
		guard self != other else { return .unchanged }
		if isShaderUniformOnlyChange(from: other) {
			return .shaderUniformOnly
		}
		if isFrameInterpolationBackendOnlyChange(from: other) {
			guard frameInterpolationEnabled else { return .interpolationBackendAliasOnly }
			let outgoing = other.resolvedFrameInterpolationBackend(vtSupported: vtSupported)
			let incoming = resolvedFrameInterpolationBackend(vtSupported: vtSupported)
			if outgoing == incoming {
				return .interpolationBackendAliasOnly
			}
			return .interpolationBackendHotSwap(outgoing: outgoing, incoming: incoming)
		}
		return .fullPipelineReset
	}
}

public enum VideoEnhancementCapabilityStatus: Equatable, Sendable {
	case supported
	case supportedVisionFallback
	case requiresIOS26
	case unsupported
	case simulatorUnsupported

	public var isSupported: Bool {
		switch self {
		case .supported, .supportedVisionFallback: true
		case .requiresIOS26, .unsupported, .simulatorUnsupported: false
		}
	}

	public var symbolName: String {
		isSupported ? "checkmark.circle.fill" : "minus.circle"
	}

	public var localizedText: String {
		switch self {
		case .supported: String(localized: "Supported")
		case .supportedVisionFallback: String(localized: "Supported (Vision)")
		case .requiresIOS26: String(localized: "Requires iOS 26")
		case .unsupported: String(localized: "Unsupported")
		case .simulatorUnsupported: String(localized: "Simulator")
		}
	}
}

public struct VideoEnhancementCapabilities: Equatable, Sendable {
	public let metalFXSpatial: VideoEnhancementCapabilityStatus
	public let frameInterpolation: VideoEnhancementCapabilityStatus

	public init(
		metalFXSpatial: VideoEnhancementCapabilityStatus,
		frameInterpolation: VideoEnhancementCapabilityStatus
	) {
		self.metalFXSpatial = metalFXSpatial
		self.frameInterpolation = frameInterpolation
	}

	public static var current: Self {
		#if os(tvOS)
		return Self(metalFXSpatial: .unsupported, frameInterpolation: .unsupported)
		#else
		return Self(
			metalFXSpatial: currentMetalFXSpatialSupport(),
			frameInterpolation: currentFrameInterpolationSupport()
		)
		#endif
	}

	public var supportsVideoToolboxFrameInterpolation: Bool {
		frameInterpolation == .supported
	}

	public var selectableFrameInterpolationBackends: [VideoFrameInterpolationBackend] {
		VideoFrameInterpolationBackend.selectableBackends(
			vtSupported: supportsVideoToolboxFrameInterpolation
		)
	}

	public static var supportsVideoToolboxFrameInterpolation: Bool {
		#if os(tvOS) || targetEnvironment(simulator)
		return false
		#else
		if #available(iOS 26.0, *) {
			return VTLowLatencyFrameInterpolationConfiguration.isSupported
		} else {
			return false
		}
		#endif
	}

	#if !os(tvOS)
	private static func currentMetalFXSpatialSupport() -> VideoEnhancementCapabilityStatus {
		#if canImport(MetalFX)
		let supported = MTLCreateSystemDefaultDevice().map {
			MTLFXSpatialScalerDescriptor.supportsDevice($0)
		} ?? false
		return supported ? .supported : .unsupported
		#else
		return .unsupported
		#endif
	}

	private static func currentFrameInterpolationSupport() -> VideoEnhancementCapabilityStatus {
		#if targetEnvironment(simulator)
		return .simulatorUnsupported
		#else
		if #available(iOS 26.0, *) {
			if VTLowLatencyFrameInterpolationConfiguration.isSupported {
				return .supported
			}
			return MTLCreateSystemDefaultDevice() != nil ? .supportedVisionFallback : .unsupported
		} else {
			return MTLCreateSystemDefaultDevice() != nil ? .supportedVisionFallback : .unsupported
		}
		#endif
	}
	#endif
}

public enum VideoEnhancementBypassDisplay {
	private static let mappings: [(needles: [String], label: @Sendable () -> String)] = [
		(["> 1080p", ">1080p"], { String(localized: ">1080p") }),
		(["> 1440p", ">1440p"], { String(localized: ">1440p") }),
		(["> 2160p", ">2160p", "> 4k", ">4k"], { String(localized: ">4K") }),
		(["hdr", "10-bit", "log transfer"], { String(localized: "HDR") }),
		(["thermal"], { String(localized: "Thermal") }),
		(["low power"], { String(localized: "Low Power Mode") }),
		(["warming"], { String(localized: "Warming up") }),
		(["memory"], { String(localized: "Memory limited") }),
		(["target resolution"], { String(localized: "Target resolution reached") }),
		(["target frame rate"], { String(localized: "Target FPS reached") }),
		(["display resolution"], { String(localized: "Screen resolution reached") }),
		(["raster budget"], { String(localized: "Max output size") }),
		(["performance", "worker busy"], { String(localized: "Performance limited") }),
		(["interlaced"], { String(localized: "Interlaced") }),
		(["vod only", "live unsupported"], { String(localized: "VOD only") }),
		(["libvlc", "demand only"], { String(localized: "Demand only") }),
		(["requires ios 26", "ios 26+"], { String(localized: "iOS 26+") }),
		(["simulator", "device required"], {
			String(localized: "VideoEnhancementBypassSimulator", defaultValue: "Simulator")
		}),
		(["deadline", "timeout"], { String(localized: "VideoEnhancementBypassTimeout", defaultValue: "Timeout") }),
		(["> 30fps", ">30fps"], { String(localized: ">30fps") }),
		(["downloading"], { String(localized: "Model downloading") }),
		(["download required"], { String(localized: "Model required") }),
		(["scene cut"], { String(localized: "Scene cut") }),
		(["ratio unsupported"], { String(localized: "Ratio unsupported") }),
		(["timing gap", "timing invalid"], { String(localized: "Frame timing gap") }),
		(["format changed"], { String(localized: "Format changed") }),
		(["unsupported", "unavailable"], { String(localized: "Unsupported") }),
	]

	public static func shortLabel(for rawReason: String) -> String {
		let lower = rawReason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		for entry in mappings where entry.needles.contains(where: { lower.contains($0) }) {
			return entry.label()
		}
		return String(localized: "Skipped")
	}

	public static func pausedMenuLabel(for rawReason: String) -> String {
		String(format: String(localized: "Paused (%@)"), shortLabel(for: rawReason))
	}

	public static func pausedStatsLabel(for rawReason: String) -> String {
		String(format: String(localized: "Paused (%@)"), shortLabel(for: rawReason))
	}
}

public struct VideoEnhancementTelemetry: Equatable, Sendable {
	public var activeModeLabel: String = "Off"
	public var inputWidth: Int = 0
	public var inputHeight: Int = 0
	public var outputWidth: Int = 0
	public var outputHeight: Int = 0
	public var inputFPS: Double = 0
	public var outputFPS: Double = 0
	public var smoothedProcessingMs: Double = 0
	public var bypassReason: String?
	public var isActive: Bool = false
	/// Set when the adaptive governor is running a reduced configuration (raw reason string).
	public var degradationNote: String?
	/// Share of recently presented originals that were actually upscaled / preceded by
	/// interpolated frames (nil when that feature is not running).
	public var superResolutionShare: Double?
	public var interpolationShare: Double?
	/// Dominant reason some recent frames were not fully enhanced while enhancement is active.
	public var partialReason: String?
	/// Active/resolved frame interpolation backend label (`"VT System"` vs `"Vision Flow"`),
	/// or `nil` when frame interpolation is off.
	public var activeFrameInterpolationBackendLabel: String?

	public init(
		activeModeLabel: String = "Off",
		inputWidth: Int = 0,
		inputHeight: Int = 0,
		outputWidth: Int = 0,
		outputHeight: Int = 0,
		inputFPS: Double = 0,
		outputFPS: Double = 0,
		smoothedProcessingMs: Double = 0,
		bypassReason: String? = nil,
		isActive: Bool = false,
		degradationNote: String? = nil,
		superResolutionShare: Double? = nil,
		interpolationShare: Double? = nil,
		partialReason: String? = nil,
		activeFrameInterpolationBackendLabel: String? = nil
	) {
		self.activeModeLabel = activeModeLabel
		self.inputWidth = inputWidth
		self.inputHeight = inputHeight
		self.outputWidth = outputWidth
		self.outputHeight = outputHeight
		self.inputFPS = inputFPS
		self.outputFPS = outputFPS
		self.smoothedProcessingMs = smoothedProcessingMs
		self.bypassReason = bypassReason
		self.isActive = isActive
		self.degradationNote = degradationNote
		self.superResolutionShare = superResolutionShare
		self.interpolationShare = interpolationShare
		self.partialReason = partialReason
		self.activeFrameInterpolationBackendLabel = activeFrameInterpolationBackendLabel
	}

	/// Interpolation engine label, from `activeFrameInterpolationBackendLabel` or else from `activeModeLabel`.
	public var resolvedFrameInterpolationBackendLabel: String? {
		if let explicit = activeFrameInterpolationBackendLabel, !explicit.isEmpty {
			return explicit
		}
		let tokens = activeModeLabel
			.split(separator: "+")
			.map { $0.trimmingCharacters(in: .whitespaces) }
		if tokens.contains("VT System") || tokens.contains("VT FI") {
			return VideoFrameInterpolationBackend.videoToolbox.telemetryLabel
		}
		if tokens.contains("Vision Flow") || tokens.contains("Vision FI") {
			return VideoFrameInterpolationBackend.visionOpticalFlow.telemetryLabel
		}
		return nil
	}

	public static func bypassed(reason: String) -> Self {
		Self(
			activeModeLabel: "Bypass",
			bypassReason: reason,
			isActive: false
		)
	}

	public var formattedSummary: String {
		if let reason = bypassReason {
			return VideoEnhancementBypassDisplay.pausedStatsLabel(for: reason)
		}
		guard isActive else { return String(localized: "Off") }
		var parts = [activeModeLabel]
		if inputWidth > 0, inputHeight > 0, outputWidth > 0, outputHeight > 0 {
			parts.append("\(inputWidth)×\(inputHeight)→\(outputWidth)×\(outputHeight)")
		}
		if inputFPS > 0.5, outputFPS > 0.5 {
			parts.append(String(format: "%.0f→%.0ffps", inputFPS, outputFPS))
		}
		if smoothedProcessingMs > 0.01 {
			parts.append(String(format: "%.1fms", smoothedProcessingMs))
		}
		if let degradationNote {
			parts.append(String(format: String(localized: "(Reduced: %@)"),
								VideoEnhancementBypassDisplay.shortLabel(for: degradationNote)))
		}
		return parts.joined(separator: " ")
	}

	public var compactSummary: String {
		if let reason = bypassReason {
			return VideoEnhancementBypassDisplay.pausedStatsLabel(for: reason)
		}
		guard isActive else { return String(localized: "Off") }
		var parts = [activeModeLabel]
		if inputHeight > 0, outputHeight > 0 {
			parts.append("\(inputHeight)p→\(outputHeight)p")
		}
		if inputFPS > 0.5, outputFPS > 0.5 {
			parts.append(String(format: "%.0f→%.0ffps", inputFPS, outputFPS))
		}
		if smoothedProcessingMs > 0.01 {
			parts.append(String(format: "%.1fms", smoothedProcessingMs))
		}
		if let degradationNote {
			parts.append(String(format: String(localized: "(Reduced: %@)"),
								VideoEnhancementBypassDisplay.shortLabel(for: degradationNote)))
		}
		return parts.joined(separator: " ")
	}
}

public enum VideoEnhancementPreferences {
	public static let defaultSRBackendKey = "experimental_video_enhancement_default_sr_backend"
	public static let defaultFrameInterpolationKey = "experimental_video_enhancement_default_frame_interpolation"
	public static let frameInterpolationBackendKey = "experimental_video_enhancement_frame_interpolation_backend"
	public static let forceFrameInterpolationKey = "experimental_video_enhancement_force_frame_interpolation"

	public static var defaultSRMode: VideoSuperResolutionMode {
		get {
			guard let raw = UserDefaults.standard.string(forKey: defaultSRBackendKey),
				  let mode = VideoSuperResolutionMode(persistedValue: raw) else {
				return .off
			}
			return mode
		}
		set {
			UserDefaults.standard.set(newValue.persistenceValue, forKey: defaultSRBackendKey)
		}
	}

	private static let interpolationRateKey = "experimental_video_enhancement_interpolation_rate"
	private static let superResolutionScaleKey = "experimental_video_enhancement_super_resolution_scale"
	private static let superResolutionTargetResolutionKey =
		"experimental_video_enhancement_super_resolution_target_resolution"
	private static let superResolutionSharpnessKey =
		"experimental_video_enhancement_super_resolution_sharpness"
	private static let maxInputResolutionKey = "experimental_video_enhancement_max_input_resolution"

	public static var interpolationRate: VideoInterpolationRate {
		get {
			let raw = UserDefaults.standard.integer(forKey: interpolationRateKey)
			return VideoInterpolationRate(persistedValue: raw)
		}
		set { UserDefaults.standard.set(newValue.persistedValue, forKey: interpolationRateKey) }
	}

	public static var superResolutionScale: VideoSuperResolutionScale {
		get {
			let raw = UserDefaults.standard.integer(forKey: superResolutionScaleKey)
			return VideoSuperResolutionScale(rawValue: raw) ?? .two
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: superResolutionScaleKey) }
	}

	public static var superResolutionTargetResolution: VideoSuperResolutionTargetResolution {
		get {
			let raw = UserDefaults.standard.integer(forKey: superResolutionTargetResolutionKey)
			return VideoSuperResolutionTargetResolution(persistedValue: raw)
		}
		set {
			UserDefaults.standard.set(newValue.persistedValue, forKey: superResolutionTargetResolutionKey)
		}
	}

	public static var superResolutionSharpness: VideoSuperResolutionSharpness {
		get {
			UserDefaults.standard.string(forKey: superResolutionSharpnessKey)
				.flatMap(VideoSuperResolutionSharpness.init(rawValue:)) ?? .standard
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: superResolutionSharpnessKey) }
	}

	public static var maxInputResolution: VideoEnhancementMaxInputResolution {
		get {
			UserDefaults.standard.string(forKey: maxInputResolutionKey)
				.flatMap(VideoEnhancementMaxInputResolution.init(rawValue:)) ?? .p1080
		}
		set { UserDefaults.standard.set(newValue.rawValue, forKey: maxInputResolutionKey) }
	}

	private static let limitToScreenKey = "experimental_video_enhancement_limit_to_screen"

	public static var limitToScreenResolution: Bool {
		get { UserDefaults.standard.object(forKey: limitToScreenKey) as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: limitToScreenKey) }
	}

	public static var defaultFrameInterpolationEnabled: Bool {
		get {
			UserDefaults.standard.bool(forKey: defaultFrameInterpolationKey)
		}
		set {
			UserDefaults.standard.set(newValue, forKey: defaultFrameInterpolationKey)
		}
	}

	public static var frameInterpolationBackend: VideoFrameInterpolationBackend {
		get { loadFrameInterpolationBackend() }
		set { saveFrameInterpolationBackend(newValue) }
	}

	public static func loadFrameInterpolationBackend(
		from defaults: UserDefaults = .standard
	) -> VideoFrameInterpolationBackend {
		guard let raw = defaults.string(forKey: frameInterpolationBackendKey),
			  let backend = VideoFrameInterpolationBackend(persistedValue: raw) else {
			return .auto
		}
		return backend
	}

	public static func saveFrameInterpolationBackend(
		_ backend: VideoFrameInterpolationBackend,
		to defaults: UserDefaults = .standard
	) {
		defaults.set(backend.persistenceValue, forKey: frameInterpolationBackendKey)
	}

	public static var forceFrameInterpolation: Bool {
		get { loadForceFrameInterpolation() }
		set { saveForceFrameInterpolation(newValue) }
	}

	public static func loadForceFrameInterpolation(from defaults: UserDefaults = .standard) -> Bool {
		defaults.bool(forKey: forceFrameInterpolationKey)
	}

	public static func saveForceFrameInterpolation(_ enabled: Bool, to defaults: UserDefaults = .standard) {
		defaults.set(enabled, forKey: forceFrameInterpolationKey)
	}
}

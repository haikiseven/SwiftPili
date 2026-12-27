import AVFoundation
import Foundation
import SwiftPiliFoundation
import UIKit

public enum PlayerMode: Sendable, Equatable {
	case vod
	case offline
	case live

	public var isSeekable: Bool {
		switch self {
		case .vod, .offline: true
		case .live: false
		}
	}

	public var supportsPlaybackRate: Bool { isSeekable }
	public var usesOnlineVODServices: Bool { self == .vod }
	public var usesPlaybackWatchdog: Bool { isSeekable }
}

public enum PlayerStartupTraceScope {
	public static func tokenForStream(
		mode: PlayerMode,
		retainedToken: StartupTrace.Token?
	) -> StartupTrace.Token? {
		mode == .vod ? retainedToken : nil
	}

	public static func tokenToAbortBeforeLoad(
		targetMode: PlayerMode,
		retainedToken: StartupTrace.Token?
	) -> StartupTrace.Token? {
		targetMode == .vod ? nil : retainedToken
	}
}

public struct PlayerEqualizerPresentationIdentity: Equatable {
	public let owner: PlayerOwnerLease
	public let source: DecoderRecoveryAdmission.Source
	public let loadGeneration: Int
	public let backend: ObjectIdentifier

	public init(
		owner: PlayerOwnerLease,
		source: DecoderRecoveryAdmission.Source,
		loadGeneration: Int,
		backend: ObjectIdentifier
	) {
		self.owner = owner
		self.source = source
		self.loadGeneration = loadGeneration
		self.backend = backend
	}
}

public enum PlaybackOrder: String, CaseIterable, Sendable {
	case playNext = "next"
	case loopOne = "loop"
	case pauseAtEnd = "pause"

	public var label: String {
		switch self {
		case .playNext: String(localized: "Play Next Part")
		case .loopOne: String(localized: "Loop Current")
		case .pauseAtEnd: String(localized: "Pause at End")
		}
	}

	public var icon: String {
		switch self {
		case .playNext: "text.line.first.and.arrowtriangle.forward"
		case .loopOne: "repeat.1"
		case .pauseAtEnd: "stop.circle"
		}
	}
}

public struct PlaybackStats: Equatable {
	public var codec = ""
	public var resolution = ""
	public var bitrate = 0
	public var lastStartup = ""
	public var lastSeek = ""
	public var fps: Double = 0
	public var quality = 0
	public var qualityDesc = ""
	public var audioCodec = ""
	public var audioBitrate = 0
	public var audioTier: AudioQualityTier?
	public var audioTrackName: String {
		AudioStreamSelection.trackName(codecs: audioCodec, tier: audioTier)
	}
	public var videoURL = ""
	public var decoderType = ""
	public var droppedFrames = 0
	public var dropRate: Double = 0
	public var bufferHealth: TimeInterval?
	public var hasSeparateAudio = false
	public var videoHost = ""
	public var audioHost = ""
	public var cdnSetting = ""
	public var networkSpeed: Double = 0
	public var videoEnhancement: VideoEnhancementTelemetry?

	public init() {}

	public var networkSpeedText: String {
		if networkSpeed >= 1_048_576 {
			return String(format: "%.1f MB/s", networkSpeed / 1_048_576)
		}
		if networkSpeed >= 1024 {
			return String(format: "%.0f KB/s", networkSpeed / 1024)
		}
		return String(format: "%.0f B/s", networkSpeed)
	}
}

public enum NetworkType: String, CaseIterable {
	case wifi = "Wi-Fi"
	case cellular = "Cellular"
}

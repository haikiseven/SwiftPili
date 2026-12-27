import Foundation
import Observation
import QuartzCore

public struct SettledSeekDisplaySample: Equatable, Sendable {
	public let position: TimeInterval
	public let loadGeneration: Int
	public let backend: ObjectIdentifier
	public let backendGeneration: UInt64
	public let owner: String
	public let url: URL?

	public init(
		position: TimeInterval,
		loadGeneration: Int,
		backend: ObjectIdentifier,
		backendGeneration: UInt64,
		owner: String,
		url: URL?
	) {
		self.position = position
		self.loadGeneration = loadGeneration
		self.backend = backend
		self.backendGeneration = backendGeneration
		self.owner = owner
		self.url = url
	}
}

public struct BufferedDisplayDiagnosticSample: Sendable {
	public let backendIdentity: ObjectIdentifier
	public let runtimeGeneration: UInt64
	public let loadGeneration: Int
	public let ownerLeaseGeneration: UInt64
	public let sampledAt: TimeInterval
	public let rawEndpoint: TimeInterval
	public let display: MediaBufferDisplaySample?

	public init(
		backendIdentity: ObjectIdentifier,
		runtimeGeneration: UInt64,
		loadGeneration: Int,
		ownerLeaseGeneration: UInt64,
		sampledAt: TimeInterval,
		rawEndpoint: TimeInterval,
		display: MediaBufferDisplaySample?
	) {
		self.backendIdentity = backendIdentity
		self.runtimeGeneration = runtimeGeneration
		self.loadGeneration = loadGeneration
		self.ownerLeaseGeneration = ownerLeaseGeneration
		self.sampledAt = sampledAt
		self.rawEndpoint = rawEndpoint
		self.display = display
	}
}

public struct BufferedDisplayRange: Equatable, Sendable {
	public let start: TimeInterval
	public let end: TimeInterval

	public init?(start: TimeInterval, end: TimeInterval) {
		guard start.isFinite, end.isFinite, start >= 0, end >= start else { return nil }
		self.start = start
		self.end = end
	}
}

public struct BufferedTimeUIProjection: Equatable, Sendable {
	public static let defaultCadence: TimeInterval = 0.25

	public let cadence: TimeInterval
	public private(set) var publishedRange: BufferedDisplayRange?
	private var lastSampleAt: TimeInterval?

	public init(cadence: TimeInterval = Self.defaultCadence) {
		self.cadence = max(0, cadence)
	}

	public func canAdmitSample(at now: TimeInterval, force: Bool = false) -> Bool {
		guard now.isFinite else { return false }
		if !force, let lastSampleAt, now >= lastSampleAt, now - lastSampleAt < cadence {
			return false
		}
		return true
	}

	public mutating func recordSample(at now: TimeInterval) {
		if now.isFinite {
			lastSampleAt = now
		} else {
			invalidateSampling()
		}
	}

	public mutating func invalidateSampling() {
		lastSampleAt = nil
	}

	public mutating func ingest(range: BufferedDisplayRange?) {
		publishedRange = range
	}

	public mutating func reset(range: BufferedDisplayRange? = nil) {
		publishedRange = range
		invalidateSampling()
	}
}

/// Playback timing in its own `@Observable` scope, so clock updates only invalidate seek bars and time readouts.
@MainActor
@Observable
public final class PlaybackClockState {
	public var mediaTime: TimeInterval = 0 {
		didSet {
			if mediaTime == 0 {
				mediaTimeMovedAt = 0
			} else if abs(mediaTime - oldValue) > 0.001 {
				mediaTimeMovedAt = CACurrentMediaTime()
			}
		}
	}

	@ObservationIgnored
	public var mediaTimeMovedAt: TimeInterval = 0

	@ObservationIgnored
	public var bufferedTimeStorage: TimeInterval = 0

	@ObservationIgnored
	public var bufferedTimeProjection = BufferedTimeUIProjection()

	@ObservationIgnored
	public var bufferedDisplayDiagnostic: BufferedDisplayDiagnosticSample?

	public var bufferedTime: TimeInterval {
		get {
			access(keyPath: \.bufferedTime)
			return bufferedTimeStorage
		}
		set {
			let value = Self.normalizedBufferedTime(newValue)
			resetBufferedTime(raw: value, displayedEnd: value > 0 ? value : nil, isOffline: false)
		}
	}

	public var publishedBufferedRange: BufferedDisplayRange? {
		access(keyPath: \.bufferedTime)
		return bufferedTimeProjection.publishedRange
	}

	public var duration: TimeInterval = 0
	public var isBuffering = false
	public var pendingSeekTarget: TimeInterval?
	public var nearEndDisplayTime: TimeInterval?
	public var settledSeekDisplaySample: SettledSeekDisplaySample?

	@ObservationIgnored
	public var lastDisplayUpdate: CFTimeInterval = 0

	public init() {}

	public static func normalizedBufferedTime(_ value: TimeInterval) -> TimeInterval {
		value.isFinite ? max(0, value) : 0
	}

	public func mutateBufferedTime(_ body: () -> Void) {
		withMutation(keyPath: \.bufferedTime, body)
	}

	public func resetBufferedTime(raw: TimeInterval, displayedEnd: TimeInterval?, isOffline: Bool) {
		withMutation(keyPath: \.bufferedTime) {
			bufferedTimeStorage = raw
			let range = displayedEnd.flatMap { end in
				BufferedDisplayRange(start: isOffline ? 0 : end, end: end)
			}
			bufferedTimeProjection.reset(range: range)
			bufferedDisplayDiagnostic = nil
		}
	}
}

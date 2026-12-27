import Foundation

public struct MediaAudioPresentationTiming: Sendable, Equatable {
	public enum Basis: Sendable, Equatable {
		case unavailable
		case logical
		case processingOnly
		case outputPipeline
	}

	public let basis: Basis
	public let wallLatencySeconds: TimeInterval
	public let appliedRate: Float
	public let contentTimeOffset: TimeInterval

	public static let unavailable = Self(basis: .unavailable)
	public static let logical = Self(basis: .logical)

	private init(basis: Basis) {
		self.basis = basis
		wallLatencySeconds = 0
		appliedRate = 0
		contentTimeOffset = 0
	}

	public init(outputLatency: TimeInterval, processingLatency: TimeInterval, appliedRate: Float) {
		let hasOutputLatency = outputLatency.isFinite && outputLatency > 0
		let wall = hasOutputLatency ? outputLatency : processingLatency
		let content = wall * TimeInterval(appliedRate)
		guard wall.isFinite, wall >= 0, appliedRate.isFinite, appliedRate >= 0,
			  content.isFinite else {
			self = .unavailable
			return
		}
		basis = hasOutputLatency ? .outputPipeline : .processingOnly
		wallLatencySeconds = wall
		self.appliedRate = appliedRate
		contentTimeOffset = content
	}

	public var isAvailable: Bool { basis != .unavailable }
}

public struct MediaAudioPresentationSnapshot: Sendable {
	public let timing: MediaAudioPresentationTiming
	public let mediaTime: TimeInterval

	public init(contentTime: TimeInterval, timing: MediaAudioPresentationTiming) {
		self.timing = timing
		mediaTime = AudioPresentationTiming.presentationMediaTime(
			mediaTime: contentTime, contentTimeOffset: timing.contentTimeOffset
		)
	}
}

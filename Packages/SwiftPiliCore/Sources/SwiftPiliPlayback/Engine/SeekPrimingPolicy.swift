import Foundation

public enum SeekPrimingFailure: String, Sendable, Equatable, Hashable, CaseIterable {
	case endOfStreamBeforeTarget
	case prerollBudgetExhausted
	case pipelineStalled
	case inputStarved
}

public struct SeekPrimingPass: Sendable, Equatable {
	public var videoDecodeFrontier: TimeInterval?
	public var audioDecodeFrontier: TimeInterval?
	public var bytesRead: Int64
	public var postPrerollVideoFrames: Int
	public var postPrerollPCMContentSeconds: TimeInterval
	public var videoDecoderOpened: Bool
	public var audioDecoderOpened: Bool
	public var demuxReachedEOF: Bool
	public var didAttemptDemuxPull: Bool
	public var demuxGateWaitSeconds: TimeInterval

	public init(
		videoDecodeFrontier: TimeInterval? = nil,
		audioDecodeFrontier: TimeInterval? = nil,
		bytesRead: Int64 = 0,
		postPrerollVideoFrames: Int = 0,
		postPrerollPCMContentSeconds: TimeInterval = 0,
		videoDecoderOpened: Bool = true,
		audioDecoderOpened: Bool = true,
		demuxReachedEOF: Bool = false,
		didAttemptDemuxPull: Bool = true,
		demuxGateWaitSeconds: TimeInterval = 0
	) {
		self.videoDecodeFrontier = videoDecodeFrontier
		self.audioDecodeFrontier = audioDecodeFrontier
		self.bytesRead = bytesRead
		self.postPrerollVideoFrames = postPrerollVideoFrames
		self.postPrerollPCMContentSeconds = postPrerollPCMContentSeconds
		self.videoDecoderOpened = videoDecoderOpened
		self.audioDecoderOpened = audioDecoderOpened
		self.demuxReachedEOF = demuxReachedEOF
		self.didAttemptDemuxPull = didAttemptDemuxPull
		self.demuxGateWaitSeconds = demuxGateWaitSeconds
	}
}

public struct SeekPrimingRequirements: Sendable, Equatable {
	public var target: TimeInterval
	public var hasAudioTrack: Bool
	public var requiresVideo: Bool
	public var requiredPCMContentSeconds: TimeInterval
	public var prerollSlackSeconds: TimeInterval
	public var minPrerollBudgetSeconds: TimeInterval
	public var maxPrerollBudgetSeconds: TimeInterval
	public var stalledPullLimit: Int
	public var maxDemuxGateWaitSeconds: TimeInterval

	public init(
		target: TimeInterval,
		hasAudioTrack: Bool,
		requiresVideo: Bool = true,
		requiredPCMContentSeconds: TimeInterval,
		prerollSlackSeconds: TimeInterval = 4,
		minPrerollBudgetSeconds: TimeInterval = 8,
		maxPrerollBudgetSeconds: TimeInterval = 60,
		stalledPullLimit: Int = 4,
		maxDemuxGateWaitSeconds: TimeInterval = 3
	) {
		self.target = target.isFinite ? max(0, target) : 0
		self.hasAudioTrack = hasAudioTrack
		self.requiresVideo = requiresVideo
		self.requiredPCMContentSeconds = requiredPCMContentSeconds
		self.prerollSlackSeconds = max(0, prerollSlackSeconds)
		self.minPrerollBudgetSeconds = max(0, minPrerollBudgetSeconds)
		self.maxPrerollBudgetSeconds = max(
			self.minPrerollBudgetSeconds,
			maxPrerollBudgetSeconds
		)
		self.stalledPullLimit = max(1, stalledPullLimit)
		self.maxDemuxGateWaitSeconds = max(0, maxDemuxGateWaitSeconds)
	}
}

public enum SeekPrimingVerdict: Sendable, Equatable {
	case launchReady
	case continuePriming
	case superseded
	case failed(SeekPrimingFailure)
}

public struct SeekPrimingGate: Sendable, Equatable {
	public static let frontierAdvanceEpsilon: TimeInterval = 1e-6

	public let requirements: SeekPrimingRequirements

	public private(set) var passCount = 0
	public private(set) var stalledPulls = 0
	public private(set) var demuxGateWaitSeconds: TimeInterval = 0
	public private(set) var videoAnchorFrontier: TimeInterval?
	public private(set) var audioAnchorFrontier: TimeInterval?
	public private(set) var videoFrontier: TimeInterval?
	public private(set) var audioFrontier: TimeInterval?
	public private(set) var observedBytesRead: Int64 = 0
	public private(set) var consumedPrerollSeconds: TimeInterval = 0
	public private(set) var prerollBudgetSeconds: TimeInterval = 0
	public private(set) var videoLaunchReady = false
	public private(set) var audioLaunchReady = false
	public private(set) var failure: SeekPrimingFailure?

	public init(requirements: SeekPrimingRequirements) {
		self.requirements = requirements
	}

	public func videoIsLaunchReady(_ pass: SeekPrimingPass) -> Bool {
		guard requirements.requiresVideo else { return true }
		return pass.videoDecoderOpened && pass.postPrerollVideoFrames > 0
	}

	public func audioIsLaunchReady(_ pass: SeekPrimingPass) -> Bool {
		guard requirements.hasAudioTrack else { return true }
		guard pass.audioDecoderOpened else { return false }
		return pass.postPrerollPCMContentSeconds + 1e-9
			>= requirements.requiredPCMContentSeconds
	}

	public mutating func evaluate(
		_ pass: SeekPrimingPass,
		isSuperseded: Bool
	) -> SeekPrimingVerdict {
		if isSuperseded { return .superseded }

		passCount += 1
		demuxGateWaitSeconds += max(0, sanitized(pass.demuxGateWaitSeconds) ?? 0)

		let videoReady = videoIsLaunchReady(pass)
		let audioReady = audioIsLaunchReady(pass)
		videoLaunchReady = videoReady
		audioLaunchReady = audioReady

		let observedVideo = sanitized(pass.videoDecodeFrontier)
		let observedAudio = sanitized(pass.audioDecodeFrontier)
		let videoAdvanced = advanced(from: videoFrontier, to: observedVideo)
		let audioAdvanced = advanced(from: audioFrontier, to: observedAudio)
		if videoAnchorFrontier == nil { videoAnchorFrontier = observedVideo }
		if audioAnchorFrontier == nil { audioAnchorFrontier = observedAudio }
		videoFrontier = later(videoFrontier, observedVideo)
		audioFrontier = later(audioFrontier, observedAudio)
		let bytesAdvanced = pass.bytesRead > observedBytesRead
		observedBytesRead = max(observedBytesRead, pass.bytesRead)

		recomputeRunUp(videoReady: videoReady, audioReady: audioReady)

		if videoReady, audioReady {
			failure = nil
			return .launchReady
		}

		var advancedTowardTarget = false
		if !videoReady, videoAdvanced { advancedTowardTarget = true }
		if requirements.hasAudioTrack, !audioReady, audioAdvanced {
			advancedTowardTarget = true
		}

		if pass.demuxReachedEOF, !advancedTowardTarget {
			return fail(.endOfStreamBeforeTarget)
		}

		if prerollBudgetSeconds > 0,
		   consumedPrerollSeconds > prerollBudgetSeconds + Self.frontierAdvanceEpsilon {
			return fail(.prerollBudgetExhausted)
		}

		if !pass.didAttemptDemuxPull, !advancedTowardTarget {
			guard demuxGateWaitSeconds
					>= requirements.maxDemuxGateWaitSeconds - Self.frontierAdvanceEpsilon
			else {
				return .continuePriming
			}
			return fail(bytesAdvanced ? .pipelineStalled : .inputStarved)
		}

		if advancedTowardTarget {
			stalledPulls = 0
			return .continuePriming
		}

		stalledPulls += 1
		guard stalledPulls >= requirements.stalledPullLimit else {
			return .continuePriming
		}
		return fail(bytesAdvanced ? .pipelineStalled : .inputStarved)
	}

	public var diagnosticSummary: String {
		func time(_ value: TimeInterval?) -> String {
			guard let value, value.isFinite else { return "none" }
			return String(format: "%.3f", value)
		}
		return "passes=\(passCount) vFrontier=\(time(videoFrontier)) " +
			"aFrontier=\(time(audioFrontier)) vAnchor=\(time(videoAnchorFrontier)) " +
			"aAnchor=\(time(audioAnchorFrontier)) " +
			"runUp=\(String(format: "%.2f", consumedPrerollSeconds)) " +
			"budget=\(String(format: "%.2f", prerollBudgetSeconds)) " +
			"stalled=\(stalledPulls) gateWait=" +
			String(format: "%.2f", demuxGateWaitSeconds)
	}

	// MARK: - Private

	private mutating func recomputeRunUp(videoReady: Bool, audioReady: Bool) {
		var earliestAnchor: TimeInterval?
		var consumed: TimeInterval = 0
		if !videoReady, let anchor = videoAnchorFrontier {
			earliestAnchor = min(earliestAnchor ?? anchor, anchor)
			if let frontier = videoFrontier {
				consumed = max(consumed, frontier - anchor)
			}
		}
		if requirements.hasAudioTrack, !audioReady, let anchor = audioAnchorFrontier {
			earliestAnchor = min(earliestAnchor ?? anchor, anchor)
			if let frontier = audioFrontier {
				consumed = max(consumed, frontier - anchor)
			}
		}
		guard let anchor = earliestAnchor else {
			return
		}
		consumedPrerollSeconds = max(0, consumed)
		let gap = max(0, requirements.target - anchor)
		prerollBudgetSeconds = min(
			max(gap + requirements.prerollSlackSeconds, requirements.minPrerollBudgetSeconds),
			requirements.maxPrerollBudgetSeconds
		)
	}

	private mutating func fail(_ reason: SeekPrimingFailure) -> SeekPrimingVerdict {
		failure = reason
		return .failed(reason)
	}

	private func sanitized(_ value: TimeInterval?) -> TimeInterval? {
		guard let value, value.isFinite else { return nil }
		return value
	}

	private func advanced(from previous: TimeInterval?, to observed: TimeInterval?) -> Bool {
		guard let observed else { return false }
		guard let previous else { return true }
		return observed > previous + Self.frontierAdvanceEpsilon
	}

	private func later(_ lhs: TimeInterval?, _ rhs: TimeInterval?) -> TimeInterval? {
		switch (lhs, rhs) {
		case (nil, nil): return nil
		case let (value?, nil): return value
		case let (nil, value?): return value
		case let (left?, right?): return max(left, right)
		}
	}
}

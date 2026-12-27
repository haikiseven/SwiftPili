import Foundation

public enum VideoToolboxTimingInputOrder: String, Equatable, Sendable {
	case decodeOrder
	case presentationOrder
	case unknown
}

public struct VideoToolboxTimingIdentity: Equatable, Hashable, Sendable {
	public let submissionID: UInt64
	public let decoderGeneration: UInt64

	public init(submissionID: UInt64, decoderGeneration: UInt64) {
		self.submissionID = submissionID
		self.decoderGeneration = decoderGeneration
	}
}

public struct VideoToolboxTimingSubmission: Equatable, Sendable {
	public let identity: VideoToolboxTimingIdentity
	public let inputPTS: TimeInterval?
	public let inputDTS: TimeInterval?
	public let inputDuration: TimeInterval?
	public let inputOrder: VideoToolboxTimingInputOrder

	public init(
		identity: VideoToolboxTimingIdentity,
		inputPTS: TimeInterval?,
		inputDTS: TimeInterval?,
		inputDuration: TimeInterval?,
		inputOrder: VideoToolboxTimingInputOrder
	) {
		self.identity = identity
		self.inputPTS = inputPTS
		self.inputDTS = inputDTS
		self.inputDuration = inputDuration
		self.inputOrder = inputOrder
	}

	public init(
		submissionID: UInt64,
		decoderGeneration: UInt64,
		inputPTS: TimeInterval?,
		inputDTS: TimeInterval?,
		inputDuration: TimeInterval?,
		inputOrder: VideoToolboxTimingInputOrder
	) {
		self.init(
			identity: VideoToolboxTimingIdentity(
				submissionID: submissionID,
				decoderGeneration: decoderGeneration
			),
			inputPTS: inputPTS,
			inputDTS: inputDTS,
			inputDuration: inputDuration,
			inputOrder: inputOrder
		)
	}
}

public struct VideoToolboxSampleTiming: Equatable, Sendable {
	public let duration: TimeInterval?
	public let presentationTimeStamp: TimeInterval?
	public let decodeTimeStamp: TimeInterval?
}

public struct VideoToolboxTimingOutputEvent: Equatable, Sendable {
	public let identity: VideoToolboxTimingIdentity
	public let callbackIndex: Int
	public let status: Int32
	public let imagePresent: Bool
	public let callbackPTS: TimeInterval?
	public let callbackDuration: TimeInterval?
	public let infoFlags: UInt32

	public init(
		identity: VideoToolboxTimingIdentity,
		callbackIndex: Int,
		status: Int32 = 0,
		imagePresent: Bool,
		callbackPTS: TimeInterval?,
		callbackDuration: TimeInterval?,
		infoFlags: UInt32 = 0
	) {
		self.identity = identity
		self.callbackIndex = callbackIndex
		self.status = status
		self.imagePresent = imagePresent
		self.callbackPTS = callbackPTS
		self.callbackDuration = callbackDuration
		self.infoFlags = infoFlags
	}

	public init(
		submissionID: UInt64,
		decoderGeneration: UInt64,
		callbackIndex: Int,
		status: Int32 = 0,
		imagePresent: Bool,
		callbackPTS: TimeInterval?,
		callbackDuration: TimeInterval?,
		infoFlags: UInt32 = 0
	) {
		self.init(
			identity: VideoToolboxTimingIdentity(
				submissionID: submissionID,
				decoderGeneration: decoderGeneration
			),
			callbackIndex: callbackIndex,
			status: status,
			imagePresent: imagePresent,
			callbackPTS: callbackPTS,
			callbackDuration: callbackDuration,
			infoFlags: infoFlags
		)
	}
}

public struct VideoToolboxTimingOutputCollector: Equatable, Sendable {
	public private(set) var events: [VideoToolboxTimingOutputEvent] = []
	public private(set) var firstFailureStatus: Int32?

	public init() {}

	@discardableResult
	public mutating func append(
		identity: VideoToolboxTimingIdentity,
		status: Int32,
		imagePresent: Bool,
		callbackPTS: TimeInterval?,
		callbackDuration: TimeInterval?,
		infoFlags: UInt32
	) -> VideoToolboxTimingOutputEvent {
		if firstFailureStatus == nil, status != VideoToolboxTimingPolicy.callbackSuccessStatus {
			firstFailureStatus = status
		}
		let event = VideoToolboxTimingOutputEvent(
			identity: identity,
			callbackIndex: events.count,
			status: status,
			imagePresent: imagePresent,
			callbackPTS: callbackPTS,
			callbackDuration: callbackDuration,
			infoFlags: infoFlags
		)
		events.append(event)
		return event
	}
}

public struct VideoToolboxTimingMissingFields: OptionSet, Equatable, Sendable {
	public let rawValue: UInt8

	public init(rawValue: UInt8) {
		self.rawValue = rawValue
	}

	public static let callbackPTS = Self(rawValue: 1 << 0)
	public static let callbackDuration = Self(rawValue: 1 << 1)
}

public enum VideoToolboxTimingUnknownReason: String, Equatable, Sendable {
	case staleIdentity
	case callbackFailure
	case noImage
	case missingCallbackPTS
	case missingCallbackDuration
	case missingCallbackPTSandDuration
	case ambiguousOutputTiming
	case invalidCallbackIndex
}

public enum VideoToolboxTimingResolution: Equatable, Sendable {
	case callback(pts: TimeInterval, duration: TimeInterval)
	case oneToOneInputFallback(
		pts: TimeInterval,
		duration: TimeInterval,
		missing: VideoToolboxTimingMissingFields
	)
	case unknown(VideoToolboxTimingUnknownReason)
}

public struct VideoToolboxTimingOutputResolution: Equatable, Sendable {
	public let event: VideoToolboxTimingOutputEvent
	public let resolution: VideoToolboxTimingResolution
}

public enum VideoToolboxTimingBatchOutcome: Equatable, Sendable {
	case noOutput
	case outputs([VideoToolboxTimingOutputResolution])
}

public struct VideoToolboxTimingBatchResolution: Equatable, Sendable {
	public let identity: VideoToolboxTimingIdentity
	public let outcome: VideoToolboxTimingBatchOutcome
	public let firstFailureStatus: Int32?

	public var outputResolutions: [VideoToolboxTimingOutputResolution] {
		switch outcome {
		case .noOutput:
			return []
		case .outputs(let outputs):
			return outputs
		}
	}

	public func resolution(
		for event: VideoToolboxTimingOutputEvent
	) -> VideoToolboxTimingResolution? {
		guard firstFailureStatus == nil else { return nil }
		return outputResolutions.first {
			$0.event == event
		}?.resolution
	}
}

public struct VideoToolboxTimingPolicy: Sendable {
	public static let callbackSuccessStatus: Int32 = 0

	public init() {}

	public func sampleTiming(for submission: VideoToolboxTimingSubmission) -> VideoToolboxSampleTiming {
		let presentationTimeStamp = Self.validTimestamp(submission.inputPTS)
		let duration = Self.validDuration(submission.inputDuration)
		let decodeTimeStamp: TimeInterval?
		switch submission.inputOrder {
		case .decodeOrder:
			decodeTimeStamp = Self.validTimestamp(submission.inputDTS)
		case .presentationOrder, .unknown:
			decodeTimeStamp = nil
		}
		return VideoToolboxSampleTiming(
			duration: duration,
			presentationTimeStamp: presentationTimeStamp,
			decodeTimeStamp: decodeTimeStamp
		)
	}

	public func resolve(
		submission: VideoToolboxTimingSubmission,
		outputEvents: [VideoToolboxTimingOutputEvent]
	) -> VideoToolboxTimingBatchResolution {
		guard !outputEvents.isEmpty else {
			return VideoToolboxTimingBatchResolution(
				identity: submission.identity,
				outcome: .noOutput,
				firstFailureStatus: nil
			)
		}

		var firstFailureStatus: Int32?
		var resolutions: [VideoToolboxTimingOutputResolution] = []
		resolutions.reserveCapacity(outputEvents.count)
		let imageOutputCount = outputEvents.reduce(into: 0) { count, event in
			if event.status == Self.callbackSuccessStatus && event.imagePresent {
				count += 1
			}
		}
		let allowsOneToOneFallback = imageOutputCount == 1
		let expectedCallbackIndices = Set(outputEvents.indices)
		let observedCallbackIndices = Set(outputEvents.map(\.callbackIndex))
		let callbackIndicesAreValid = observedCallbackIndices == expectedCallbackIndices

		for event in outputEvents {
			if event.identity != submission.identity {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(.staleIdentity)
				))
				continue
			}

			if event.status != Self.callbackSuccessStatus {
				if firstFailureStatus == nil {
					firstFailureStatus = event.status
				}
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(.callbackFailure)
				))
				continue
			}

			guard callbackIndicesAreValid else {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(.invalidCallbackIndex)
				))
				continue
			}

			guard event.imagePresent else {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(.noImage)
				))
				continue
			}

			let callbackPTS = Self.validTimestamp(event.callbackPTS)
			let callbackDuration = Self.validDuration(event.callbackDuration)
			if let callbackPTS, let callbackDuration {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .callback(
						pts: callbackPTS,
						duration: callbackDuration
					)
				))
				continue
			}

			if let callbackPTS,
			   !allowsOneToOneFallback,
			   let inputDuration = Self.validDuration(submission.inputDuration) {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .oneToOneInputFallback(
						pts: callbackPTS,
						duration: inputDuration / Double(max(1, imageOutputCount)),
						missing: .callbackDuration
					)
				))
				continue
			}

			guard allowsOneToOneFallback else {
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(.ambiguousOutputTiming)
				))
				continue
			}

			let inputPTS = Self.validTimestamp(submission.inputPTS)
			let inputDuration = Self.validDuration(submission.inputDuration)
			var missing = VideoToolboxTimingMissingFields()
			let resolvedPTS: TimeInterval?
			if let callbackPTS {
				resolvedPTS = callbackPTS
			} else if let inputPTS {
				resolvedPTS = inputPTS
				missing.insert(.callbackPTS)
			} else {
				resolvedPTS = nil
				missing.insert(.callbackPTS)
			}

			let resolvedDuration: TimeInterval?
			if let callbackDuration {
				resolvedDuration = callbackDuration
			} else if let inputDuration {
				resolvedDuration = inputDuration
				missing.insert(.callbackDuration)
			} else {
				resolvedDuration = nil
				missing.insert(.callbackDuration)
			}

			guard let resolvedPTS, let resolvedDuration else {
				let reason: VideoToolboxTimingUnknownReason
				if resolvedPTS == nil, resolvedDuration == nil {
					reason = .missingCallbackPTSandDuration
				} else if resolvedPTS == nil {
					reason = .missingCallbackPTS
				} else {
					reason = .missingCallbackDuration
				}
				resolutions.append(VideoToolboxTimingOutputResolution(
					event: event,
					resolution: .unknown(reason)
				))
				continue
			}

			resolutions.append(VideoToolboxTimingOutputResolution(
				event: event,
				resolution: .oneToOneInputFallback(
					pts: resolvedPTS,
					duration: resolvedDuration,
					missing: missing
				)
			))
		}

		return VideoToolboxTimingBatchResolution(
			identity: submission.identity,
			outcome: .outputs(resolutions),
			firstFailureStatus: firstFailureStatus
		)
	}

	public static func validTimestamp(_ value: TimeInterval?) -> TimeInterval? {
		guard let value, value.isFinite else { return nil }
		return value
	}

	public static func validDuration(_ value: TimeInterval?) -> TimeInterval? {
		guard let value, value.isFinite, value > 0 else { return nil }
		return value
	}
}

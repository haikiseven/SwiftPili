import Foundation

private func enumCaseName(_ value: Any) -> String {
	Mirror(reflecting: value).children.first?.label ?? String(describing: value)
}

public struct DemandPresentationFence: Equatable {
	public let lifecycleEpoch: UInt64
	public let ownerKey: String
	public let ownerLeaseGeneration: UInt64
	public let source: DecoderRecoveryAdmission.Source
	public let backendGeneration: UInt64
	public let sessionGeneration: UInt64
	public let renderGeneration: Int
	public let pipBindingGeneration: UInt64
	public var userWantsPlaying: Bool = true
	public var playAfterResume: Bool = false
	public var playbackSuppressed: Bool = false

	public func with(
		userWantsPlaying: Bool? = nil,
		playAfterResume: Bool? = nil
	) -> Self {
		var copy = self
		if let userWantsPlaying { copy.userWantsPlaying = userWantsPlaying }
		if let playAfterResume { copy.playAfterResume = playAfterResume }
		return copy
	}

	private func hasSameStreamBinding(as other: Self) -> Bool {
		ownerKey == other.ownerKey
			&& ownerLeaseGeneration == other.ownerLeaseGeneration
			&& source.hasSameAuthority(as: other.source)
			&& backendGeneration == other.backendGeneration
			&& pipBindingGeneration == other.pipBindingGeneration
	}

	public func hasSameResourceAuthority(as other: Self) -> Bool {
		hasSameStreamBinding(as: other) && sessionGeneration == other.sessionGeneration
	}

	public func hasSameContinuityAuthority(as other: Self) -> Bool {
		lifecycleEpoch == other.lifecycleEpoch && hasSameResourceAuthority(as: other)
	}

	public func isSameResourceAfterSeek(of earlier: Self) -> Bool {
		hasSameStreamBinding(as: earlier) && sessionGeneration > earlier.sessionGeneration
	}
}

public struct DemandVideoSuspendToken: Equatable, Sendable {
	public let reason: DemandVideoLaneSuspensionReason
	public let resumesPlayback: Bool
	public let generation: UInt64
	public let sessionGeneration: UInt64
	public let audioPosition: TimeInterval
	public let ownerGeneration: UInt64
	public let videoReadGeneration: UInt64
	public let videoReadBytesAtSuspend: Int

	public init(
		generation: UInt64,
		sessionGeneration: UInt64,
		audioPosition: TimeInterval,
		videoReadGeneration: UInt64 = 0,
		videoReadBytesAtSuspend: Int = 0,
		ownerGeneration: UInt64 = 0,
		reason: DemandVideoLaneSuspensionReason = .audioOnlyBackground,
		resumesPlayback: Bool = true
	) {
		self.reason = reason
		self.resumesPlayback = resumesPlayback
		self.generation = generation
		self.sessionGeneration = sessionGeneration
		self.audioPosition = audioPosition
		self.ownerGeneration = ownerGeneration
		self.videoReadGeneration = videoReadGeneration
		self.videoReadBytesAtSuspend = videoReadBytesAtSuspend
	}
}

public enum DemandVideoSuspensionResult: Equatable {
	case suspended(DemandVideoSuspendToken)
	case deferred
	case unsupported
}

public enum DemandVideoLaneSuspensionReason: String, Equatable, Sendable {
	case audioOnlyBackground
	case pipDidStop
}

public enum WarmVideoImageHoldReleaseOutcome: Equatable, Sendable {
	case waiting
	case released
	case refreshRequired
}

public struct DemandPresentationProof: Equatable {
	public let fence: DemandPresentationFence
	public let mediaTime: TimeInterval
	public let rendererReady: Bool
}

public struct DemandPresentationSample: Equatable, Sendable {
	public let sessionGeneration: UInt64
	public let renderGeneration: Int
	public let mediaTime: TimeInterval
	public let rendererReady: Bool
}

public struct DemandPresentationProgressWitness: Equatable, Sendable {
	public let serial: UInt64
	public let lastProgressUptime: TimeInterval?
}

public enum DemandPresentationProgressPolicy {
	public static let freshnessWindowSeconds: TimeInterval = 1.5

	public static func isRecent(
		current: DemandPresentationProgressWitness,
		since baseline: DemandPresentationProgressWitness,
		nowUptime: TimeInterval,
		within window: TimeInterval = freshnessWindowSeconds
	) -> Bool {
		guard current.serial != baseline.serial,
			  let lastProgress = current.lastProgressUptime,
			  lastProgress.isFinite,
			  nowUptime.isFinite,
			  window.isFinite,
			  window > 0,
			  lastProgress <= nowUptime else {
			return false
		}
		let age = nowUptime - lastProgress
		return age.isFinite && age >= 0 && age <= window
	}
}

public struct DemandPresentationLivenessAuthority: Equatable {
	private struct Scope: Equatable {
		let lifecycleEpoch: UInt64
		let sessionGeneration: UInt64
		let renderGeneration: Int

		init(_ fence: DemandPresentationFence) {
			lifecycleEpoch = fence.lifecycleEpoch
			sessionGeneration = fence.sessionGeneration
			renderGeneration = fence.renderGeneration
		}
	}

	private var expected: Scope?
	private var proved: Scope?

	public var hasCurrentProof: Bool {
		expected != nil && expected == proved
	}

	public mutating func begin(
		_ fence: DemandPresentationFence,
		preservingExistingProof: Bool = false
	) {
		let carriesProof = preservingExistingProof && hasCurrentProof
		let scope = Scope(fence)
		expected = scope
		proved = carriesProof ? scope : nil
	}

	public mutating func prove(_ fence: DemandPresentationFence) {
		let scope = Scope(fence)
		guard expected == scope else { return }
		proved = scope
	}

	public mutating func invalidate() {
		expected = nil
		proved = nil
	}
}

public enum DemandPresentationHealth: Equatable {
	case visible(DemandPresentationProof)
	case attachedButUnproven
	case warmSuspended
	case needsFlush
	case rendererFailed
	case decoderInvalid
	case missingSurface
}

public enum DemandPiPStopAuthority: Equatable, Sendable {
	case userRestore
	case userStop
	case capabilityRevocation
	case ownerTeardown
	case mediaEnded
	case systemStop

	public var isForcedRetirement: Bool {
		switch self {
		case .capabilityRevocation, .ownerTeardown, .mediaEnded:
			true
		case .userRestore, .userStop, .systemStop:
			false
		}
	}
}

public enum DemandPiPNativeEvent: String, Equatable, Sendable {
	case willStart
	case didStart
	case failedToStart
	case willStop
	case didStop
}

public struct DemandPiPNativeTransition: Equatable, Sendable {
	public let event: DemandPiPNativeEvent
	public let bindingGeneration: UInt64
}

public enum DemandPresentationFailure: String, Equatable, Sendable {
	case unsupportedVideoContinuity
	case rendererRecoveryExhausted
	case decoderRecoveryFailed
	case decoderPreparationExhausted
	case warmPreparationTimedOut
	case staleAuthority
	case retired
}

public enum DemandVideoLanePreparationResult: Equatable, Sendable {
	case prepared
	case cancelled
	case failed(DemandPresentationFailure)

	public var isPrepared: Bool { self == .prepared }
}

public struct DemandPiPStopTransaction: Equatable {
	public let fence: DemandPresentationFence
	public let authority: DemandPiPStopAuthority
	public var nativeDidStop: Bool
}

public struct DemandInlineRestoreTransaction: Equatable {
	public let fence: DemandPresentationFence
	public var completionToken: UInt64?
	public var nativeStopAuthority: DemandPiPStopAuthority?
	public var inlineAttached = false
	public var avKitCompletionSent = false
	public var nativeDidStop = false
	public var nativeStopRequested = false
}

public struct DemandWarmSuspensionState: Equatable {
	public var fence: DemandPresentationFence
	public var token: DemandVideoSuspendToken?
	public var prepareWhenSuspended: Bool
	public var isPrepared: Bool
	public var shouldResumePlayback: Bool = true
	public var reason: DemandVideoLaneSuspensionReason = .audioOnlyBackground
	public var explicitPlayRequested: Bool = false
	public var preparedWhileInactive = false
	public var activeValidationRequested = false
	public var attachRequested = false
	public var inlineAttached = false
	public var suspensionAcknowledgementFence: DemandPresentationFence?
	public var videoFailure: DemandPresentationFailure?

	public var suspendEffect: DemandPresentationEffect {
		reason == .pipDidStop
			? .suspendVideoLaneAfterPiPStop(fence)
			: .warmSuspendVideoLane(fence)
	}

	public mutating func resetForegroundPreparation(keepingInlineAttachment: Bool = false) {
		prepareWhenSuspended = false
		isPrepared = false
		preparedWhileInactive = false
		activeValidationRequested = false
		attachRequested = false
		if !keepingInlineAttachment {
			inlineAttached = false
		}
	}
}

public enum DemandVideoPresentationPhase: Equatable {
	case idle
	case pausedInline(DemandPresentationFence)
	case inlineVisible(DemandPresentationProof)
	case inlineNeedsAttachment(DemandPresentationFence)
	case inlineAttachPending(DemandPresentationFence)
	case inlineAttachedUnproven(DemandPresentationFence)
	case warmSuspendingForAudioOnly(DemandWarmSuspensionState)
	case warmSuspended(DemandWarmSuspensionState)
	case pipStarting(DemandPresentationFence)
	case pipStartFailed(DemandPresentationFence)
	case pipActive(DemandPresentationFence)
	case pipStopping(DemandPiPStopTransaction)
	case restoringInline(DemandInlineRestoreTransaction)
	case failed(DemandPresentationFence?, DemandPresentationFailure)

	public var fence: DemandPresentationFence? {
		switch self {
		case .idle:
			nil
		case .pausedInline(let fence),
			 .inlineNeedsAttachment(let fence),
			 .inlineAttachPending(let fence),
			 .inlineAttachedUnproven(let fence),
			 .pipStarting(let fence),
			 .pipStartFailed(let fence),
			 .pipActive(let fence),
			 .failed(let fence?, _):
			fence
		case .failed(nil, _):
			nil
		case .inlineVisible(let proof):
			proof.fence
		case .warmSuspendingForAudioOnly(let state), .warmSuspended(let state):
			state.fence
		case .pipStopping(let transaction):
			transaction.fence
		case .restoringInline(let transaction):
			transaction.fence
		}
	}

	public var diagnosticName: String { enumCaseName(self) }
}

public enum DemandPresentationApplicationPhase: Equatable, Sendable {
	case active
	case foregroundTransitioning
	case background
}

public enum DemandPresentationRecoveryStage: Int, Equatable, Comparable, Sendable {
	case retainedRenderer = 0
	case rendererFlushed = 1
	case decoderRecreated = 2
	case exhausted = 3

	public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum DemandPresentationEvent: Equatable {
	case playbackEnded
	case explicitReplay
	case installInline(fence: DemandPresentationFence)
	case didEnterBackground(
		configuration: PlaybackContinuationConfiguration,
		observedPiPLease: Bool,
		fence: DemandPresentationFence,
		userWantsPlaying: Bool
	)
	case foregroundTransitionBegan(fence: DemandPresentationFence)
	case didBecomeActive(fence: DemandPresentationFence)
	case videoLaneSuspended(fence: DemandPresentationFence, token: DemandVideoSuspendToken)
	case videoLaneSuspensionMayProceed(fence: DemandPresentationFence)
	case videoFailureKeptAudio(
		fence: DemandPresentationFence,
		token: DemandVideoSuspendToken,
		failure: DemandPresentationFailure
	)
	case videoLanePrepared(fence: DemandPresentationFence, token: DemandVideoSuspendToken)
	case videoLanePreparationFailed(
		fence: DemandPresentationFence,
		token: DemandVideoSuspendToken,
		failure: DemandPresentationFailure
	)
	case videoLaneResumed(fence: DemandPresentationFence, token: DemandVideoSuspendToken)
	case videoLaneResumeFailed(fence: DemandPresentationFence, failure: DemandPresentationFailure)
	case inlineAttached(fence: DemandPresentationFence)
	case inlineDetached(fence: DemandPresentationFence)
	case inlineAttachmentFailed(fence: DemandPresentationFence)
	case pipWillStart(fence: DemandPresentationFence)
	case pipDidStart(fence: DemandPresentationFence)
	case pipStartAbandoned(fence: DemandPresentationFence)
	case pipTransportIntent(fence: DemandPresentationFence, userWantsPlaying: Bool)
	case pipFailedToStart(fence: DemandPresentationFence)
	case requestPiPStop(fence: DemandPresentationFence, authority: DemandPiPStopAuthority)
	case forceRetirePiP(fence: DemandPresentationFence, authority: DemandPiPStopAuthority)
	case prepareInlineForPiPStop(
		fence: DemandPresentationFence,
		authority: DemandPiPStopAuthority
	)
	case restoreInlineRequested(fence: DemandPresentationFence, completionToken: UInt64)
	case pipWillStop(fence: DemandPresentationFence)
	case pipDidStop(fence: DemandPresentationFence)
	case pipPresentationNeedsReconcile(fence: DemandPresentationFence)
	case pipPresentationReconciled(fence: DemandPresentationFence)
	case pipPresentationReconcileFailed(
		fence: DemandPresentationFence,
		failure: DemandPresentationFailure
	)
	case rendererHealthChanged(fence: DemandPresentationFence, health: DemandPresentationHealth)
	case presentationProved(DemandPresentationProof)
	case runtimeVideoFault(fence: DemandPresentationFence, decoderInvalid: Bool)
	case teardown
	case transportSuppressed(fence: DemandPresentationFence)
	case explicitPlayRequested(fence: DemandPresentationFence)
	case videoLaneSeekCommitted(fence: DemandPresentationFence, resumesPlayback: Bool)

	public var diagnosticFence: DemandPresentationFence? {
		switch self {
		case .playbackEnded, .explicitReplay, .teardown:
			nil
		case .presentationProved(let proof):
			proof.fence
		case .didEnterBackground(_, _, let fence, _),
			 .installInline(let fence),
			 .foregroundTransitionBegan(let fence),
			 .didBecomeActive(let fence),
			 .inlineAttached(let fence),
			 .inlineDetached(let fence),
			 .inlineAttachmentFailed(let fence),
			 .pipWillStart(let fence),
			 .pipDidStart(let fence),
			 .pipStartAbandoned(let fence),
			 .pipFailedToStart(let fence),
			 .pipWillStop(let fence),
			 .pipDidStop(let fence),
			 .pipPresentationNeedsReconcile(let fence),
			 .pipPresentationReconciled(let fence),
			 .pipPresentationReconcileFailed(let fence, _),
			 .transportSuppressed(let fence),
			 .explicitPlayRequested(let fence),
			 .videoLaneSuspensionMayProceed(let fence),
			 .videoLaneSeekCommitted(let fence, _),
			 .videoLaneSuspended(let fence, _),
			 .videoLanePrepared(let fence, _),
			 .videoLaneResumed(let fence, _),
			 .videoLanePreparationFailed(let fence, _, _),
			 .videoFailureKeptAudio(let fence, _, _),
			 .videoLaneResumeFailed(let fence, _),
			 .pipTransportIntent(let fence, _),
			 .requestPiPStop(let fence, _),
			 .forceRetirePiP(let fence, _),
			 .prepareInlineForPiPStop(let fence, _),
			 .restoreInlineRequested(let fence, _),
			 .rendererHealthChanged(let fence, _),
			 .runtimeVideoFault(let fence, _):
			fence
		}
	}

	public var diagnosticName: String { enumCaseName(self) }
}

public enum DemandPresentationEffect: Equatable {
	case resumeSuspendedAudio(DemandPresentationFence, DemandVideoSuspendToken)
	case warmSuspendVideoLane(DemandPresentationFence)
	case suspendVideoLaneAfterPiPStop(DemandPresentationFence)
	case prepareVideoLaneForForeground(DemandPresentationFence, DemandVideoSuspendToken)
	case attachInline(DemandPresentationFence)
	case attachPausedInline(DemandPresentationFence)
	case resumeVideoLane(DemandPresentationFence, DemandVideoSuspendToken)
	case playDemandVideoLane(DemandPresentationFence)
	case restoreInlinePresentation(DemandPresentationFence)
	case requestPiPStop(DemandPresentationFence, DemandPiPStopAuthority)
	case forceRetirePiP(DemandPresentationFence, DemandPiPStopAuthority)
	case abandonPiPStart(DemandPresentationFence)
	case reconcilePiPPresentation(DemandPresentationFence)
	case completeAVKitRestore(token: UInt64, success: Bool)
	case flushAndPrimeRenderer(DemandPresentationFence)
	case recreateVideoDecoder(DemandPresentationFence)
	case settlePresentation(DemandPresentationProof)
	case settleFailure(DemandPresentationFence, DemandPresentationFailure)
	case pauseForContinuationPolicy(DemandPresentationFence)
}

public enum DemandForegroundPresentationDestination: Equatable, Sendable {
	case preservedPiP
	case retainedPassiveInline
	case unprovenPassiveInline
	case reservedNewInline
}

extension LifecycleRecoveryCoordinator {
	public var isPiPRestoringInline: Bool {
		switch presentationPhase {
		case .restoringInline: true
		case .pipActive, .pipStopping: presentationApplicationPhase == .active
		default: false
		}
	}

	public var hasPendingDemandExplicitPlay: Bool {
		switch presentationPhase {
		case .warmSuspendingForAudioOnly(let state), .warmSuspended(let state):
			state.explicitPlayRequested
		case .inlineAttachedUnproven(let fence):
			fence.playAfterResume
		default:
			false
		}
	}

	public var foregroundPresentationDestination: DemandForegroundPresentationDestination {
		if terminalState.isTerminal { return .unprovenPassiveInline }
		return RenderDestinationDecision(phase: presentationPhase).foregroundDestination
	}

	public var preservesPresentationLivenessAcrossEnvironmentChange: Bool {
		guard !terminalState.isTerminal else { return false }
		switch presentationPhase {
		case .pipActive, .pipStopping, .restoringInline:
			return true
		default:
			return false
		}
	}

	public mutating func reducePresentation(
		_ event: DemandPresentationEvent
	) -> [DemandPresentationEffect] {
		if terminalState.isTerminal {
			switch event {
			case .explicitReplay, .teardown: break
			default: return []
			}
		}

		switch event {
		case .playbackEnded:
			markPlaybackEnded()
			return []

		case .explicitReplay:
			clearTerminalForReplay()
			return []

		case .teardown:
			presentationPhase = .idle
			terminalState = .active
			presentationApplicationPhase = .active
			presentationRecoveryStage = .retainedRenderer
			pipStartWasAbandoned = false
			pipPresentationReconcilePending = false
			return []

		case .installInline(let fence):
			pipStartWasAbandoned = false
			pipPresentationReconcilePending = false
			presentationPhase = .inlineAttachedUnproven(fence.with(playAfterResume: false))
			presentationRecoveryStage = .retainedRenderer
			return []

		case let .didEnterBackground(configuration, observedPiPLease, fence, wantsPlaying):
			return reduceDidEnterBackground(
				configuration: configuration,
				observedPiPLease: observedPiPLease,
				fence: fence,
				wantsPlaying: wantsPlaying
			)

		case .foregroundTransitionBegan(let fence):
			return reduceForegroundTransitionBegan(fence)

		case .didBecomeActive(let fence):
			return reduceDidBecomeActive(fence)

		case .videoLaneSuspensionMayProceed(let fence):
			guard case .warmSuspendingForAudioOnly(var state) = presentationPhase,
				  state.token == nil,
				  state.fence.hasSameResourceAuthority(as: fence)
					|| fence.isSameResourceAfterSeek(of: state.fence) else { return [] }
			state.fence = fence
			state.suspensionAcknowledgementFence = fence
			presentationPhase = .warmSuspendingForAudioOnly(state)
			return [state.suspendEffect]

		case let .videoFailureKeptAudio(fence, token, failure):
			guard acceptsPresentationEvent(fence),
				  case .failed = presentationPhase,
				  token.sessionGeneration == fence.sessionGeneration,
				  token.ownerGeneration == fence.backendGeneration else { return [] }
			var state = DemandWarmSuspensionState(
				fence: fence,
				token: token,
				prepareWhenSuspended: false,
				isPrepared: false,
				shouldResumePlayback: fence.userWantsPlaying && !fence.playbackSuppressed,
				reason: token.reason
			)
			state.videoFailure = failure
			presentationPhase = .warmSuspended(state)
			presentationRecoveryStage = .exhausted
			return []

		case let .videoLaneSuspended(fence, token):
			guard token.sessionGeneration == fence.sessionGeneration,
				  case .warmSuspendingForAudioOnly(var state) = presentationPhase else { return [] }
			let pendingFence = state.suspensionAcknowledgementFence ?? state.fence
			guard state.fence.hasSameResourceAuthority(as: fence),
				  pendingFence.hasSameContinuityAuthority(as: fence) else { return [] }
			state.suspensionAcknowledgementFence = nil
			state.token = token
			state.reason = token.reason
			state.shouldResumePlayback = state.explicitPlayRequested
				? true
				: (state.shouldResumePlayback && token.resumesPlayback)
			presentationPhase = .warmSuspended(state)
			if state.explicitPlayRequested, presentationApplicationPhase == .background {
				return [.resumeSuspendedAudio(state.fence, token)]
			}
			if state.prepareWhenSuspended && state.shouldResumePlayback {
				return [.prepareVideoLaneForForeground(state.fence, token)]
			}
			return []

		case let .videoLanePrepared(fence, token):
			guard acceptsPresentationEvent(fence),
				  case .warmSuspended(var state) = presentationPhase,
				  state.token == token,
				  state.videoFailure == nil else { return [] }
			state.isPrepared = true
			state.preparedWhileInactive = presentationApplicationPhase != .active
			presentationPhase = .warmSuspended(state)
			guard presentationApplicationPhase == .active, state.shouldResumePlayback else {
				return []
			}
			if state.inlineAttached {
				return resumeWarmVideoLane(
					fence: state.fence,
					playAfterResume: state.explicitPlayRequested,
					token: token
				)
			}
			guard !state.attachRequested else { return [] }
			return requestWarmInlineAttach(&state)

		case let .videoLanePreparationFailed(fence, token, failure):
			guard acceptsPresentationEvent(fence),
				  case .warmSuspended(let state) = presentationPhase,
				  state.token == token else { return [] }
			presentationPhase = .failed(state.fence, failure)
			return [.settleFailure(state.fence, failure)]

		case let .videoLaneResumed(fence, token):
			guard acceptsExactRenderPresentationEvent(fence),
				  case .inlineAttachedUnproven(let currentFence) = presentationPhase,
				  token.sessionGeneration == fence.sessionGeneration,
				  currentFence.playAfterResume else { return [] }
			let playFence = currentFence.with(playAfterResume: false)
			presentationPhase = .inlineAttachedUnproven(playFence)
			return [.playDemandVideoLane(playFence)]

		case let .videoLaneResumeFailed(fence, failure):
			guard acceptsExactRenderPresentationEvent(fence) else { return [] }
			if case .failed = presentationPhase { return [] }
			presentationPhase = .failed(fence, failure)
			return [.settleFailure(fence, failure)]

		case .inlineAttached(let fence):
			return reduceInlineAttached(fence)

		case .inlineDetached(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			switch presentationPhase {
			case .warmSuspendingForAudioOnly(var state), .warmSuspended(var state):
				guard fence.renderGeneration == state.fence.renderGeneration else { return [] }
				state.inlineAttached = false
				setWarmPhase(state)
			default:
				break
			}
			return []

		case .inlineAttachmentFailed(let fence):
			guard acceptsExactRenderPresentationEvent(fence) else { return [] }
			var effects: [DemandPresentationEffect] = []
			if case .restoringInline(let transaction) = presentationPhase,
			   !transaction.avKitCompletionSent,
			   let completionToken = transaction.completionToken {
				effects.append(.completeAVKitRestore(token: completionToken, success: false))
			}
			presentationPhase = .failed(fence, .staleAuthority)
			effects.append(.settleFailure(fence, .staleAuthority))
			return effects

		case .pipWillStart(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			pipStartWasAbandoned = false
			pipPresentationReconcilePending = false
			presentationPhase = .pipStarting(fence)
			return []

		case .pipDidStart(let fence):
			guard !pipStartWasAbandoned, acceptsPresentationEvent(fence) else { return [] }
			pipPresentationReconcilePending = false
			presentationPhase = .pipActive(fence)
			presentationApplicationPhase = .background
			return []

		case .pipStartAbandoned(let fence):
			guard acceptsPresentationEvent(fence),
				  case .pipStarting = presentationPhase else { return [] }
			pipStartWasAbandoned = true
			pipPresentationReconcilePending = false
			presentationApplicationPhase = .active
			presentationRecoveryStage = .retainedRenderer
			presentationPhase = .inlineAttachPending(fence)
			return [.abandonPiPStart(fence), .attachInline(fence)]

		case let .pipTransportIntent(fence, userWantsPlaying):
			guard acceptsExactRenderPresentationEvent(fence) else { return [] }
			switch presentationPhase {
			case .pipActive(let currentFence):
				presentationPhase = .pipActive(currentFence.with(
					userWantsPlaying: userWantsPlaying,
					playAfterResume: false
				))
			case .pipStarting(let currentFence):
				presentationPhase = .pipStarting(currentFence.with(
					userWantsPlaying: userWantsPlaying,
					playAfterResume: false
				))
			case .pipStopping(let transaction):
				presentationPhase = .pipStopping(DemandPiPStopTransaction(
					fence: transaction.fence.with(
						userWantsPlaying: userWantsPlaying,
						playAfterResume: false
					),
					authority: transaction.authority,
					nativeDidStop: transaction.nativeDidStop
				))
			case .warmSuspendingForAudioOnly(var state), .warmSuspended(var state):
				guard state.reason == .pipDidStop, !state.explicitPlayRequested else { return [] }
				state.shouldResumePlayback = userWantsPlaying
				setWarmPhase(state)
			default:
				break
			}
			return []

		case .transportSuppressed(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			switch presentationPhase {
			case .warmSuspendingForAudioOnly(var state), .warmSuspended(var state):
				state.shouldResumePlayback = false
				state.explicitPlayRequested = false
				state.prepareWhenSuspended = false
				setWarmPhase(state)
			case .inlineAttachedUnproven(let current):
				presentationPhase = .inlineAttachedUnproven(current.with(playAfterResume: false))
			default:
				break
			}
			return []

		case .explicitPlayRequested(let fence):
			return reduceExplicitPlayRequested(fence)

		case let .videoLaneSeekCommitted(fence, resumesPlayback):
			switch presentationPhase {
			case .warmSuspendingForAudioOnly(var state), .warmSuspended(var state):
				guard fence.isSameResourceAfterSeek(of: state.fence) else { return [] }
				state.fence = fence
				state.token = nil
				state.videoFailure = nil
				state.suspensionAcknowledgementFence = fence
				state.resetForegroundPreparation(keepingInlineAttachment: true)
				state.shouldResumePlayback = resumesPlayback
				state.explicitPlayRequested = resumesPlayback
				state.prepareWhenSuspended = resumesPlayback
					&& presentationApplicationPhase != .background
				presentationPhase = .warmSuspendingForAudioOnly(state)
				return [state.suspendEffect]
			default:
				return []
			}

		case .pipFailedToStart(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			pipPresentationReconcilePending = false
			guard case .pipStarting = presentationPhase else { return [] }
			guard presentationApplicationPhase == .background else {
				presentationPhase = .pipStartFailed(fence)
				return []
			}
			return beginWarmSuspension(
				fence: fence,
				resumesPlayback: fence.userWantsPlaying && !fence.playbackSuppressed
			)

		case let .requestPiPStop(fence, authority):
			guard acceptsPresentationEvent(fence) else { return [] }
			pipPresentationReconcilePending = false
			guard !authority.isForcedRetirement else {
				presentationPhase = .failed(fence, .retired)
				return [.forceRetirePiP(fence, authority)]
			}
			switch presentationPhase {
			case .pipActive, .pipStarting:
				presentationPhase = .pipStopping(DemandPiPStopTransaction(
					fence: fence,
					authority: authority,
					nativeDidStop: false
				))
				return [.requestPiPStop(fence, authority)]
			default:
				return []
			}

		case let .prepareInlineForPiPStop(fence, authority):
			guard acceptsPresentationEvent(fence),
				  !authority.isForcedRetirement,
				  case .pipActive = presentationPhase else { return [] }
			pipPresentationReconcilePending = false
			presentationPhase = .restoringInline(DemandInlineRestoreTransaction(
				fence: fence,
				nativeStopAuthority: authority
			))
			return [.attachInline(fence)]

		case let .forceRetirePiP(fence, authority):
			guard acceptsPresentationEvent(fence), authority.isForcedRetirement else { return [] }
			presentationPhase = .failed(fence, .retired)
			return [.forceRetirePiP(fence, authority)]

		case let .restoreInlineRequested(fence, completionToken):
			return reduceRestoreInlineRequested(fence: fence, completionToken: completionToken)

		case .pipWillStop(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			pipPresentationReconcilePending = false
			return []

		case .pipDidStop(let fence):
			guard acceptsPresentationEvent(fence) else { return [] }
			pipPresentationReconcilePending = false
			let stopFence = fence.with(
				userWantsPlaying: presentationPhase.fence?.userWantsPlaying ?? fence.userWantsPlaying,
				playAfterResume: false
			)
			switch presentationPhase {
			case .restoringInline(var transaction):
				guard !transaction.nativeDidStop else { return [] }
				transaction.nativeDidStop = true
				if transaction.inlineAttached {
					presentationPhase = .inlineAttachedUnproven(stopFence)
					return [.restoreInlinePresentation(stopFence)]
				}
				presentationPhase = .restoringInline(transaction)
				return []
			case .pipStopping(let transaction):
				guard !transaction.nativeDidStop else { return [] }
				return completeStoppedPiP(stopFence)
			case .pipActive:
				return completeStoppedPiP(stopFence)
			default:
				return []
			}

		case .pipPresentationNeedsReconcile(let fence):
			guard acceptsExactRenderPresentationEvent(fence),
				  case .pipActive = presentationPhase,
				  !pipPresentationReconcilePending else { return [] }
			pipPresentationReconcilePending = true
			return [.reconcilePiPPresentation(fence)]

		case .pipPresentationReconciled(let fence):
			guard let currentFence = activeReconcilingPiPFence(matching: fence) else { return [] }
			pipPresentationReconcilePending = false
			return reducePresentation(.prepareInlineForPiPStop(
				fence: currentFence,
				authority: .userRestore
			))

		case let .pipPresentationReconcileFailed(fence, failure):
			guard let currentFence = activeReconcilingPiPFence(matching: fence) else { return [] }
			pipPresentationReconcilePending = false
			presentationPhase = .failed(currentFence, failure)
			return [.settleFailure(currentFence, failure)]

		case let .rendererHealthChanged(fence, health):
			guard acceptsExactRenderPresentationEvent(fence) else { return [] }
			if case .warmSuspended(let state) = presentationPhase, state.videoFailure != nil {
				return []
			}
			switch health {
			case .visible(let proof):
				return reducePresentation(.presentationProved(proof))
			case .attachedButUnproven, .warmSuspended, .missingSurface:
				return []
			case .needsFlush:
				return flushRendererIfRetained(fence)
			case .rendererFailed, .decoderInvalid:
				return recreateDecoderIfAllowed(fence)
			}

		case .presentationProved(let proof):
			guard proof.rendererReady,
				  acceptsExactRenderPresentationEvent(proof.fence) else { return [] }
			switch presentationPhase {
			case .inlineAttachedUnproven:
				presentationPhase = .inlineVisible(proof)
				presentationRecoveryStage = .retainedRenderer
				return [.settlePresentation(proof)]
			case .pausedInline:
				return [.settlePresentation(proof)]
			default:
				return []
			}

		case let .runtimeVideoFault(fence, decoderInvalid):
			guard acceptsPresentationEvent(fence) else { return [] }
			switch presentationPhase {
			case .warmSuspendingForAudioOnly, .warmSuspended:
				presentationRecoveryStage = decoderInvalid ? .decoderRecreated : .rendererFlushed
				return []
			case .inlineNeedsAttachment where presentationApplicationPhase != .active:
				return beginWarmSuspension(fence: fence, resumesPlayback: fence.userWantsPlaying)
			case .pipStarting, .pipActive, .pipStopping,
				 .inlineNeedsAttachment, .inlineAttachPending,
				 .inlineAttachedUnproven, .restoringInline:
				return decoderInvalid
					? recreateDecoderIfAllowed(fence)
					: flushRendererIfRetained(fence)
			default:
				return []
			}
		}
	}

	// MARK: - Multi-Branch Transition Reducers

	private mutating func reduceDidEnterBackground(
		configuration: PlaybackContinuationConfiguration,
		observedPiPLease: Bool,
		fence: DemandPresentationFence,
		wantsPlaying: Bool
	) -> [DemandPresentationEffect] {
		let nativePiPStartPending: Bool = if case .pipStarting(let current) = presentationPhase {
			current.hasSameResourceAuthority(as: fence)
		} else {
			false
		}
		presentationApplicationPhase = .background
		presentationRecoveryStage = .retainedRenderer
		pipPresentationReconcilePending = false

		if configuration.mode != .disabled, !observedPiPLease, !nativePiPStartPending {
			switch presentationPhase {
			case .warmSuspendingForAudioOnly(var state)
				where state.fence.hasSameResourceAuthority(as: fence),
				 .warmSuspended(var state)
				where state.fence.hasSameResourceAuthority(as: fence):
				if state.token == nil, state.suspensionAcknowledgementFence == nil {
					state.suspensionAcknowledgementFence = state.fence
				}
				let resumesPendingPlayAudio = state.explicitPlayRequested
					&& state.shouldResumePlayback && state.prepareWhenSuspended
					&& wantsPlaying && fence.userWantsPlaying && !fence.playbackSuppressed
				state.fence = fence
				state.resetForegroundPreparation()
				setWarmPhase(state)
				if resumesPendingPlayAudio, let token = state.token {
					return [.resumeSuspendedAudio(fence, token)]
				}
				return []
			default:
				break
			}
		}

		switch configuration.mode {
		case .disabled:
			presentationPhase = .pausedInline(fence)
			return [.pauseForContinuationPolicy(fence)]
		case .backgroundAudio, .pictureInPicture:
			if observedPiPLease {
				presentationPhase = .pipActive(fence)
				return []
			}
			if configuration.mode == .pictureInPicture,
			   case .pipActive(let current) = presentationPhase,
			   current.hasSameResourceAuthority(as: fence) {
				presentationPhase = .pipActive(current)
				return []
			}
			if nativePiPStartPending {
				presentationPhase = .pipStarting(fence)
				return []
			}
			return beginWarmSuspension(fence: fence, resumesPlayback: wantsPlaying)
		}
	}

	private mutating func reduceForegroundTransitionBegan(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		guard acceptsPresentationEvent(fence) else { return [] }
		presentationApplicationPhase = .foregroundTransitioning
		switch presentationPhase {
		case .warmSuspendingForAudioOnly(var state):
			if state.shouldResumePlayback { state.prepareWhenSuspended = true }
			presentationPhase = .warmSuspendingForAudioOnly(state)
			return []
		case .warmSuspended(var state):
			if state.videoFailure != nil { return [] }
			if !state.shouldResumePlayback {
				state.fence = fence
				guard !state.attachRequested else { return [] }
				return requestWarmInlineAttach(&state, paused: true)
			}
			guard let token = state.token,
				  !state.prepareWhenSuspended,
				  !state.isPrepared else { return [] }
			state.prepareWhenSuspended = true
			presentationPhase = .warmSuspended(state)
			return [.prepareVideoLaneForForeground(state.fence, token)]
		default:
			return []
		}
	}

	private mutating func reduceDidBecomeActive(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		guard acceptsPresentationEvent(fence) else { return [] }
		presentationApplicationPhase = .active
		switch presentationPhase {
		case .pipActive(let currentFence):
			if currentFence.renderGeneration != fence.renderGeneration {
				presentationPhase = .pipActive(fence)
			}
			return []
		case .pausedInline:
			presentationPhase = .pausedInline(fence)
			return [.attachPausedInline(fence)]
		case .warmSuspendingForAudioOnly(var state):
			state.fence = fence
			if state.shouldResumePlayback {
				state.prepareWhenSuspended = true
				presentationPhase = .warmSuspendingForAudioOnly(state)
				return []
			}
			guard !state.attachRequested else {
				presentationPhase = .warmSuspendingForAudioOnly(state)
				return []
			}
			return requestWarmInlineAttach(&state, paused: true)
		case .warmSuspended(var state):
			let destinationChanged = state.fence.renderGeneration != fence.renderGeneration
			state.fence = fence
			if destinationChanged {
				state.attachRequested = false
				state.inlineAttached = false
			}
			guard !state.attachRequested else { return [] }
			if state.videoFailure != nil || !state.shouldResumePlayback {
				return requestWarmInlineAttach(&state, paused: true)
			}
			guard state.isPrepared else {
				if !state.prepareWhenSuspended {
					state.prepareWhenSuspended = true
					presentationPhase = .warmSuspended(state)
					guard let token = state.token else { return [] }
					return [.prepareVideoLaneForForeground(fence, token)]
				}
				presentationPhase = .warmSuspended(state)
				return []
			}
			if state.preparedWhileInactive,
			   !state.activeValidationRequested,
			   let token = state.token {
				state.isPrepared = false
				state.activeValidationRequested = true
				presentationPhase = .warmSuspended(state)
				return [.prepareVideoLaneForForeground(fence, token)]
			}
			return requestWarmInlineAttach(&state)
		case .pipStarting, .pipStartFailed, .inlineNeedsAttachment:
			presentationPhase = .inlineAttachPending(fence)
			return [.attachInline(fence)]
		default:
			return []
		}
	}

	private mutating func reduceExplicitPlayRequested(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		if let previousFence = presentationPhase.fence,
		   fence.isSameResourceAfterSeek(of: previousFence) {
			switch presentationPhase {
			case .warmSuspendingForAudioOnly, .warmSuspended:
				return reducePresentation(.videoLaneSeekCommitted(fence: fence, resumesPlayback: true))
			default:
				break
			}
		}
		guard acceptsPresentationEvent(fence) else { return [] }
		let isSuspending: Bool
		var state: DemandWarmSuspensionState
		switch presentationPhase {
		case .warmSuspendingForAudioOnly(let current):
			isSuspending = true
			state = current
		case .warmSuspended(let current):
			isSuspending = false
			state = current
		default:
			return []
		}
		guard !state.shouldResumePlayback else { return [] }
		state.shouldResumePlayback = true
		state.explicitPlayRequested = true
		if presentationApplicationPhase == .background || state.videoFailure != nil {
			state.prepareWhenSuspended = false
			setWarmPhase(state)
			if let token = state.token {
				return [.resumeSuspendedAudio(state.fence, token)]
			}
			return [state.suspendEffect]
		}
		state.prepareWhenSuspended = true
		if isSuspending {
			presentationPhase = .warmSuspendingForAudioOnly(state)
			return [state.suspendEffect]
		}
		presentationPhase = .warmSuspended(state)
		guard let token = state.token else { return [] }
		if state.isPrepared {
			if state.inlineAttached {
				return resumeWarmVideoLane(fence: state.fence, playAfterResume: true, token: token)
			}
			return requestWarmInlineAttach(&state)
		}
		return [.prepareVideoLaneForForeground(state.fence, token)]
	}

	private mutating func reduceInlineAttached(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		guard acceptsPresentationEvent(fence) else { return [] }
		switch presentationPhase {
		case .warmSuspendingForAudioOnly(var state), .warmSuspended(var state):
			guard fence.renderGeneration == state.fence.renderGeneration else { return [] }
			if case .warmSuspended = presentationPhase,
			   presentationApplicationPhase == .active,
			   state.isPrepared,
			   let token = state.token {
				return resumeWarmVideoLane(
					fence: fence,
					playAfterResume: state.explicitPlayRequested,
					token: token
				)
			}
			state.inlineAttached = true
			setWarmPhase(state)
			return []
		case .restoringInline(var transaction):
			var effects: [DemandPresentationEffect] = []
			transaction.inlineAttached = true
			if !transaction.avKitCompletionSent,
			   let completionToken = transaction.completionToken {
				transaction.avKitCompletionSent = true
				effects.append(.completeAVKitRestore(token: completionToken, success: true))
			}
			if transaction.nativeDidStop {
				presentationPhase = .inlineAttachedUnproven(fence)
				effects.append(.restoreInlinePresentation(fence))
			} else if let nativeStopAuthority = transaction.nativeStopAuthority,
					  !transaction.nativeStopRequested {
				transaction.nativeStopRequested = true
				presentationPhase = .restoringInline(transaction)
				effects.append(.requestPiPStop(fence, nativeStopAuthority))
			} else {
				presentationPhase = .restoringInline(transaction)
			}
			return effects
		case .pausedInline:
			presentationPhase = .pausedInline(fence)
			return []
		case .inlineAttachPending, .inlineAttachedUnproven:
			presentationPhase = .inlineAttachedUnproven(fence)
			return []
		default:
			return []
		}
	}

	private mutating func reduceRestoreInlineRequested(
		fence: DemandPresentationFence,
		completionToken: UInt64
	) -> [DemandPresentationEffect] {
		guard acceptsPresentationEvent(fence) else { return [] }
		switch presentationPhase {
		case .pipActive, .pipStopping:
			presentationPhase = .restoringInline(DemandInlineRestoreTransaction(
				fence: fence,
				completionToken: completionToken
			))
			return [.attachInline(fence)]
		case .inlineNeedsAttachment:
			presentationPhase = .restoringInline(DemandInlineRestoreTransaction(
				fence: fence,
				completionToken: completionToken,
				nativeDidStop: true
			))
			return [.attachInline(fence)]
		case .inlineAttachPending:
			presentationPhase = .restoringInline(DemandInlineRestoreTransaction(
				fence: fence,
				completionToken: completionToken,
				nativeDidStop: true
			))
			return []
		case .inlineAttachedUnproven:
			presentationPhase = .inlineAttachedUnproven(fence)
			return [
				.completeAVKitRestore(token: completionToken, success: true),
				.restoreInlinePresentation(fence),
			]
		case .restoringInline(var transaction):
			if transaction.completionToken == nil {
				transaction.completionToken = completionToken
			}
			guard !transaction.avKitCompletionSent,
				  transaction.inlineAttached,
				  let token = transaction.completionToken else {
				presentationPhase = .restoringInline(transaction)
				return []
			}
			transaction.avKitCompletionSent = true
			presentationPhase = .restoringInline(transaction)
			return [.completeAVKitRestore(token: token, success: true)]
		default:
			return [.completeAVKitRestore(token: completionToken, success: false)]
		}
	}

	// MARK: - Shared State Helpers

	private func acceptsPresentationEvent(_ fence: DemandPresentationFence) -> Bool {
		guard let current = presentationPhase.fence else { return true }
		return current.hasSameContinuityAuthority(as: fence)
	}

	private func acceptsExactRenderPresentationEvent(_ fence: DemandPresentationFence) -> Bool {
		guard acceptsPresentationEvent(fence),
			  let current = presentationPhase.fence else {
			return false
		}
		return current.renderGeneration == fence.renderGeneration
	}

	private func activeReconcilingPiPFence(
		matching fence: DemandPresentationFence
	) -> DemandPresentationFence? {
		guard acceptsPresentationEvent(fence),
			  case .pipActive(let currentFence) = presentationPhase,
			  pipPresentationReconcilePending else {
			return nil
		}
		return currentFence
	}

	private mutating func setWarmPhase(_ state: DemandWarmSuspensionState) {
		presentationPhase = state.token == nil
			? .warmSuspendingForAudioOnly(state)
			: .warmSuspended(state)
	}

	private mutating func beginWarmSuspension(
		fence: DemandPresentationFence,
		resumesPlayback: Bool,
		reason: DemandVideoLaneSuspensionReason = .audioOnlyBackground
	) -> [DemandPresentationEffect] {
		let state = DemandWarmSuspensionState(
			fence: fence,
			token: nil,
			prepareWhenSuspended: presentationApplicationPhase == .active && resumesPlayback,
			isPrepared: false,
			shouldResumePlayback: resumesPlayback,
			reason: reason
		)
		presentationPhase = .warmSuspendingForAudioOnly(state)
		return [state.suspendEffect]
	}

	private mutating func requestWarmInlineAttach(
		_ state: inout DemandWarmSuspensionState,
		paused: Bool = false
	) -> [DemandPresentationEffect] {
		state.attachRequested = true
		setWarmPhase(state)
		return [paused ? .attachPausedInline(state.fence) : .attachInline(state.fence)]
	}

	private mutating func resumeWarmVideoLane(
		fence: DemandPresentationFence,
		playAfterResume: Bool,
		token: DemandVideoSuspendToken
	) -> [DemandPresentationEffect] {
		let resumeFence = fence.with(playAfterResume: playAfterResume)
		presentationPhase = .inlineAttachedUnproven(resumeFence)
		return [.resumeVideoLane(resumeFence, token)]
	}

	private mutating func completeStoppedPiP(
		_ stopFence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		if presentationApplicationPhase == .active {
			presentationPhase = .inlineAttachPending(stopFence)
			return [.attachInline(stopFence)]
		}
		return beginWarmSuspension(
			fence: stopFence,
			resumesPlayback: stopFence.userWantsPlaying,
			reason: .pipDidStop
		)
	}

	private mutating func flushRendererIfRetained(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		guard presentationRecoveryStage == .retainedRenderer else { return [] }
		presentationRecoveryStage = .rendererFlushed
		return [.flushAndPrimeRenderer(fence)]
	}

	private mutating func recreateDecoderIfAllowed(
		_ fence: DemandPresentationFence
	) -> [DemandPresentationEffect] {
		guard presentationRecoveryStage < .decoderRecreated else { return [] }
		presentationRecoveryStage = .decoderRecreated
		return [.recreateVideoDecoder(fence)]
	}
}

@MainActor
public protocol DemandContinuationEffectSink: AnyObject {
	func performDemandPresentationEffect(_ effect: DemandPresentationEffect)
}

public struct DemandContinuationReduction: Equatable {
	public let coordinator: LifecycleRecoveryCoordinator
	public let effects: [DemandPresentationEffect]
}

@MainActor
public final class DemandContinuationEffectAdapter {
	private weak var sink: (any DemandContinuationEffectSink)?

	public init(sink: any DemandContinuationEffectSink) {
		self.sink = sink
	}

	public func reduce(
		_ event: DemandPresentationEvent,
		coordinator: LifecycleRecoveryCoordinator
	) -> DemandContinuationReduction {
		var next = coordinator
		let effects = next.reducePresentation(event)
		return DemandContinuationReduction(coordinator: next, effects: effects)
	}

	public func perform(_ effects: [DemandPresentationEffect]) {
		for effect in effects {
			sink?.performDemandPresentationEffect(effect)
		}
	}
}

import Foundation

public enum ForegroundDecoderPolicy {
	public static let foregroundSettleSeconds: TimeInterval = 0.35

	public static let backgroundSettleSeconds: TimeInterval = 1.0

	public static func shouldReopenInPlace(
		sessionSuspect: Bool,
		userWantsPlaying: Bool,
		canAutoRevive: Bool,
		hasSurfacedFailure: Bool
	) -> Bool {
		sessionSuspect && userWantsPlaying && canAutoRevive && !hasSurfacedFailure
	}

	public static let foregroundSettleWithoutPiPSeconds: TimeInterval = 0.05

	public static func settleDelay(
		forBackground: Bool,
		pictureInPictureDismissalPending: Bool = true
	) -> TimeInterval {
		if forBackground { return backgroundSettleSeconds }
		return pictureInPictureDismissalPending
			? foregroundSettleSeconds
			: foregroundSettleWithoutPiPSeconds
	}
}

public enum RetainedSourceReopenPolicy {
	public enum Decision: Equatable {
		case reopenRetainedURL
		case refetchPlayURL(reason: String)
	}

	public static func decision(
		isManualRetry: Bool,
		replacementQuality: Int?,
		hasRetainedURL: Bool,
		retainedURLIsFresh: Bool
	) -> Decision {
		if let replacementQuality {
			return .refetchPlayURL(reason: "different encode qn=\(replacementQuality)")
		}
		if isManualRetry {
			return .refetchPlayURL(reason: "manual retry")
		}
		guard hasRetainedURL else {
			return .refetchPlayURL(reason: "no retained URL")
		}
		guard retainedURLIsFresh else {
			return .refetchPlayURL(reason: "signature expired")
		}
		return .reopenRetainedURL
	}
}

public struct LifecycleReadinessFence: Equatable {
	public let lifecycleEpoch: UInt64
	public let initialTrigger: LifecycleRecoveryCoordinator.Trigger
	public let admissionToken: UInt64
	public let ownerKey: String
	public let ownerLeaseGeneration: UInt64
	public let source: DecoderRecoveryAdmission.Source
	public let loadGeneration: Int
	public let backendGeneration: UInt64

	public func hasSameAuthority(as other: Self) -> Bool {
		lifecycleEpoch == other.lifecycleEpoch
			&& initialTrigger == other.initialTrigger
			&& admissionToken == other.admissionToken
			&& ownerKey == other.ownerKey
			&& ownerLeaseGeneration == other.ownerLeaseGeneration
			&& source.hasSameAuthority(as: other.source)
	}
}

public enum LifecycleReadinessOutcome: Equatable {
	case transportReady
	case terminalFailure
}

public enum LifecycleReadinessAcknowledgement: Equatable {
	case ignored
	case transportReady(LifecycleRecoveryCoordinator.Action)
	case terminalFailure(LifecycleRecoveryCoordinator.Action)
}

public struct RetainedPipelineHealth: Equatable, Sendable {
	public enum State: Equatable, Sendable {
		case playingWithProducer
		case pausedReady
		case requiresRecovery(Reason)
	}

	public enum Reason: String, Equatable, Sendable {
		case unverifiedBackend
		case staleGeneration
		case transportNotReady
		case seekInFlight
		case missingResources
		case missingProducer
		case terminal
	}

	public let backendGeneration: UInt64
	public let state: State

	public func provesReusable(
		for generation: UInt64,
		expectsPlaying: Bool
	) -> Bool {
		guard backendGeneration == generation else { return false }
		switch state {
		case .playingWithProducer:
			return expectsPlaying
		case .pausedReady:
			return !expectsPlaying
		case .requiresRecovery:
			return false
		}
	}
}

public enum DecoderRecoveryCompletion: Equatable {
	case backendReady
	case backendError
	case terminalLoaderFailure

	public var succeeded: Bool {
		self == .backendReady
	}
}

public struct LifecycleRecoveryCoordinator: Equatable {
	public enum Trigger: Equatable {
		case background
		case foreground
	}

	public enum Phase: Equatable {
		case idle
		case waiting(Trigger, UInt64)
		case reloading(Trigger, UInt64)
		case waitingForBackgroundReload(UInt64)
		case opening(LifecycleReadinessFence)
		case awaitingForeground(LifecycleReadinessFence)
		case ready(LifecycleReadinessFence)
		case failed(LifecycleReadinessFence)
	}

	public enum Action: Equatable {
		case none
		case schedule(Trigger, UInt64)
		case reload(Trigger, UInt64)
		case rebindInline(UInt64)
		case reattachAndAwait(UInt64)
	}

	public private(set) var epoch: UInt64 = 0
	public private(set) var phase: Phase = .idle
	public var terminalState: PlaybackTerminalState = .active
	public var presentationPhase: DemandVideoPresentationPhase = .idle
	public var presentationApplicationPhase: DemandPresentationApplicationPhase = .active
	public var presentationRecoveryStage: DemandPresentationRecoveryStage = .retainedRenderer
	public var pipStartWasAbandoned = false
	public var pipPresentationReconcilePending = false

	public mutating func enterTerminal(_ state: PlaybackTerminalState) {
		guard state.isTerminal,
			  terminalState == .active else {
			return
		}
		terminalState = state
		epoch &+= 1
		phase = .idle
		presentationPhase = .idle
		presentationApplicationPhase = .active
		presentationRecoveryStage = .retainedRenderer
		pipStartWasAbandoned = false
		pipPresentationReconcilePending = false
	}

	public mutating func beginExplicitReplay() {
		guard terminalState == .ended else { return }
		terminalState = .active
		epoch &+= 1
		phase = .idle
		presentationPhase = .idle
		presentationApplicationPhase = .active
		presentationRecoveryStage = .retainedRenderer
		pipStartWasAbandoned = false
		pipPresentationReconcilePending = false
	}

	public mutating func markPlaybackEnded() { enterTerminal(.ended) }
	public mutating func clearTerminalForReplay() { beginExplicitReplay() }

	public mutating func beginDemandPresentationEpoch() -> UInt64 {
		epoch &+= 1
		phase = .idle
		pipPresentationReconcilePending = false
		return epoch
	}

	public mutating func ensureDemandPresentationEpoch() -> UInt64 {
		if epoch == 0 { epoch = 1 }
		return epoch
	}

	public mutating func enteredBackground(
		reloadWhileBackgrounded: Bool = true,
		terminalState: PlaybackTerminalState? = nil
	) -> Action {
		if let terminalState, terminalState.isTerminal {
			enterTerminal(terminalState)
		}
		guard !self.terminalState.isTerminal else {
			phase = .idle
			return .none
		}
		switch phase {
		case .reloading, .waitingForBackgroundReload, .opening, .awaitingForeground:
			return .none
		case .idle, .waiting, .ready, .failed:
			break
		}
		epoch &+= 1
		phase = .waiting(.background, epoch)
		return reloadWhileBackgrounded ? .schedule(.background, epoch) : .none
	}

	public mutating func becameActive(
		retainedPipelineHealth: RetainedPipelineHealth? = nil,
		expectsPlaying: Bool = true,
		terminalState: PlaybackTerminalState? = nil
	) -> Action {
		if let terminalState, terminalState.isTerminal {
			enterTerminal(terminalState)
		}
		guard !self.terminalState.isTerminal else {
			phase = .idle
			return .none
		}
		switch phase {
		case .waiting(.background, _):
			phase = .waiting(.foreground, epoch)
			return .schedule(.foreground, epoch)
		case .reloading(.background, let activeEpoch):
			phase = .waitingForBackgroundReload(activeEpoch)
			return .reattachAndAwait(activeEpoch)
		case .waitingForBackgroundReload(let activeEpoch):
			return .reattachAndAwait(activeEpoch)
		case .opening(let fence), .awaitingForeground(let fence):
			phase = .awaitingForeground(fence)
			return .reattachAndAwait(fence.lifecycleEpoch)
		case .ready(let fence):
			if retainedPipelineHealth?.provesReusable(
				for: fence.backendGeneration,
				expectsPlaying: expectsPlaying
			) == true {
				phase = .idle
				return .rebindInline(fence.lifecycleEpoch)
			}
			epoch &+= 1
			phase = .waiting(.foreground, epoch)
			return .schedule(.foreground, epoch)
		case .failed:
			phase = .idle
			return .none
		case .idle, .waiting(.foreground, _), .reloading(.foreground, _):
			return .none
		}
	}

	public mutating func settleFinished(trigger: Trigger, epoch candidate: UInt64) -> Action {
		guard !terminalState.isTerminal,
			  candidate == epoch,
			  phase == .waiting(trigger, candidate) else { return .none }
		phase = .reloading(trigger, candidate)
		return .reload(trigger, candidate)
	}

	@discardableResult
	public mutating func beginOpening(_ fence: LifecycleReadinessFence) -> Bool {
		guard !terminalState.isTerminal,
			  fence.lifecycleEpoch == epoch else { return false }
		switch phase {
		case .reloading(let trigger, let candidate)
				where trigger == fence.initialTrigger && candidate == fence.lifecycleEpoch:
			phase = .opening(fence)
			return true
		case .waitingForBackgroundReload(let candidate)
				where candidate == fence.lifecycleEpoch && fence.initialTrigger == .background:
			phase = .awaitingForeground(fence)
			return true
		default:
			return false
		}
	}

	@discardableResult
	public mutating func replaceOpeningFence(_ fence: LifecycleReadinessFence) -> Bool {
		guard !terminalState.isTerminal,
			  fence.lifecycleEpoch == epoch else { return false }
		switch phase {
		case .opening(let current) where current.hasSameAuthority(as: fence):
			phase = .opening(fence)
			return true
		case .awaitingForeground(let current) where current.hasSameAuthority(as: fence):
			phase = .awaitingForeground(fence)
			return true
		default:
			return false
		}
	}

	public mutating func reloadFinished(
		fence: LifecycleReadinessFence,
		outcome: LifecycleReadinessOutcome,
		appIsActive: Bool
	) -> LifecycleReadinessAcknowledgement {
		guard !terminalState.isTerminal,
			  fence.lifecycleEpoch == epoch else { return .ignored }
		let accepted: Bool
		switch phase {
		case .opening(let current), .awaitingForeground(let current):
			accepted = current == fence
		default:
			accepted = false
		}
		guard accepted else { return .ignored }

		switch outcome {
		case .transportReady:
			phase = .ready(fence)
			if appIsActive {
				phase = .idle
				return .transportReady(.rebindInline(fence.lifecycleEpoch))
			}
			return .transportReady(.none)
		case .terminalFailure:
			phase = .failed(fence)
			if appIsActive {
				phase = .idle
			}
			return .terminalFailure(.none)
		}
	}

	public mutating func deferBackgroundReloadUntilForeground(epoch candidate: UInt64) {
		guard !terminalState.isTerminal,
			  candidate == epoch,
			  phase == .reloading(.background, candidate) else { return }
		phase = .waiting(.background, candidate)
	}

	public mutating func abandon(epoch candidate: UInt64) {
		guard candidate == epoch else { return }
		phase = .idle
	}

	public mutating func invalidate() {
		epoch &+= 1
		phase = .idle
		terminalState = .active
		presentationPhase = .idle
		presentationApplicationPhase = .active
		presentationRecoveryStage = .retainedRenderer
	}
}

public struct OfflinePlaybackAsset: Equatable, Sendable {
	public let videoURL: URL
	public let audioURL: URL?
	public let aid: Int
	public let cid: Int
	public let quality: Int
	public let codecs: String
	public let durationSeconds: Int
	public let title: String
	public let artist: String
	public let cover: String?

	public init(
		videoURL: URL,
		audioURL: URL?,
		aid: Int,
		cid: Int,
		quality: Int,
		codecs: String,
		durationSeconds: Int,
		title: String,
		artist: String,
		cover: String?
	) {
		self.videoURL = videoURL
		self.audioURL = audioURL
		self.aid = aid
		self.cid = cid
		self.quality = quality
		self.codecs = codecs
		self.durationSeconds = durationSeconds
		self.title = title
		self.artist = artist
		self.cover = cover
	}
}

public struct DecoderRecoveryAdmission: Equatable {
	public enum Source: Equatable {
		case vod(aid: Int, cid: Int, quality: Int, source: String)
		case live(roomID: Int, quality: Int)
		case offline(OfflinePlaybackAsset)

		public func hasSameAuthority(as other: Self) -> Bool {
			switch (self, other) {
			case let (
				.vod(aid: leftAid, cid: leftCid, quality: _, source: leftSource),
				.vod(aid: rightAid, cid: rightCid, quality: _, source: rightSource)
			):
				return leftAid == rightAid && leftCid == rightCid && leftSource == rightSource
			case let (
				.live(roomID: leftRoom, quality: _),
				.live(roomID: rightRoom, quality: _)
			):
				return leftRoom == rightRoom
			case let (.offline(left), .offline(right)):
				return left == right
			default:
				return false
			}
		}
	}

	public struct Context: Equatable {
		public let owner: String
		public let ownerLeaseGeneration: UInt64
		public let backendGeneration: UInt64
		public let source: Source

		public func hasSameAuthority(as other: Self) -> Bool {
			owner == other.owner
				&& ownerLeaseGeneration == other.ownerLeaseGeneration
				&& source.hasSameAuthority(as: other.source)
		}
	}

	public enum Trigger: Equatable {
		case runtimeFault
		case lifecycle(epoch: UInt64)
		case manualRetry
		case streamTransport(cycle: UUID, request: UUID)
		case differentEncode(quality: Int, reason: String)

		public var streamRequestID: UUID? {
			guard case .streamTransport(_, let request) = self else { return nil }
			return request
		}

		public var isLifecycle: Bool {
			if case .lifecycle = self { return true }
			return false
		}

		public var isRuntimeFault: Bool {
			self == .runtimeFault
		}

		public var spendsAutomaticRuntimeBudget: Bool {
			switch self {
			case .runtimeFault, .differentEncode:
				true
			case .lifecycle, .manualRetry, .streamTransport:
				false
			}
		}

		public var replacementQuality: Int? {
			guard case .differentEncode(let quality, _) = self else { return nil }
			return quality
		}

		public var lifecycleEpoch: UInt64? {
			guard case .lifecycle(let epoch) = self else { return nil }
			return epoch
		}
	}

	public struct Request: Equatable {
		public let context: Context
		public let trigger: Trigger
		public let position: TimeInterval
		public let fault: MediaRuntimeFault?
	}

	public struct Ticket: Equatable {
		public let token: UInt64
		public let request: Request
		public let originBackendGeneration: UInt64

		public init(
			token: UInt64,
			request: Request,
			originBackendGeneration: UInt64? = nil
		) {
			self.token = token
			self.request = request
			self.originBackendGeneration = originBackendGeneration
				?? request.context.backendGeneration
		}
	}

	public enum Rejection: Equatable {
		case noAuthority
		case staleContext
		case staleFault
		case invalidPosition
		case nonRecoverableFault
		case backoff
		case budgetExhausted
		case lifecycleEpochAlreadySpent

		public var endsAutomaticRecovery: Bool {
			switch self {
			case .budgetExhausted, .nonRecoverableFault:
				true
			case .noAuthority, .staleContext, .staleFault, .invalidPosition,
				 .backoff, .lifecycleEpochAlreadySpent:
				false
			}
		}
	}

	public enum Decision: Equatable {
		case admitted(UInt64)
		case coalesced(UInt64)
		case rejected(Rejection)
	}

	public static let retryBackoff: TimeInterval = 1

	public private(set) var context: Context?
	public private(set) var inFlight: Ticket?
	public private(set) var nextToken: UInt64 = 0
	public private(set) var runtimeBackoffUntil: TimeInterval = 0
	public private(set) var lastLifecycleEpoch: UInt64?

	public mutating func install(_ context: Context?) {
		guard let context else {
			invalidate()
			return
		}
		let authorityUnchanged = self.context?.hasSameAuthority(as: context) == true
		if let ticket = inFlight,
		   ticket.request.context.hasSameAuthority(as: context) {
			self.context = context
			inFlight = Ticket(
				token: ticket.token,
				request: Request(
					context: context,
					trigger: ticket.request.trigger,
					position: ticket.request.position,
					fault: ticket.request.fault
				),
				originBackendGeneration: ticket.originBackendGeneration
			)
			return
		}
		self.context = context
		inFlight = nil
		if !authorityUnchanged {
			runtimeBackoffUntil = 0
			lastLifecycleEpoch = nil
		}
	}

	public func authoritativeTicket(
		for token: UInt64,
		matchingAuthority authority: Context
	) -> Ticket? {
		guard let currentContext = context,
			  let ticket = inFlight,
			  ticket.token == token,
			  currentContext == ticket.request.context,
			  ticket.request.context.hasSameAuthority(as: authority) else {
			return nil
		}
		return ticket
	}

	public mutating func invalidate() {
		context = nil
		inFlight = nil
		runtimeBackoffUntil = 0
		lastLifecycleEpoch = nil
	}

	public mutating func prepareForManualRetry(context: Context, now: TimeInterval) -> UInt64? {
		let supersededToken = inFlight?.token
		if let prior = inFlight {
			let finished = finishAuthoritatively(
				token: prior.token,
				matchingAuthority: prior.request.context,
				now: now,
				outcome: .terminalLoaderFailure
			)
			if !finished || inFlight != nil {
				invalidate()
			}
		}
		if self.context != context {
			install(context)
		}
		return supersededToken
	}

	public mutating func admit(
		_ request: Request,
		now: TimeInterval,
		budget: inout RecoveryBudget
	) -> Decision {
		guard !request.context.owner.isEmpty,
			  request.context.backendGeneration > 0,
			  context != nil else {
			return .rejected(.noAuthority)
		}
		guard context == request.context else {
			return .rejected(.staleContext)
		}
		guard request.position.isFinite else {
			return .rejected(.invalidPosition)
		}
		if let fault = request.fault {
			guard fault.ownerGeneration == request.context.backendGeneration else {
				return .rejected(.staleFault)
			}
			guard fault.ownerLeaseGeneration == 0
					|| fault.ownerLeaseGeneration == request.context.ownerLeaseGeneration else {
				return .rejected(.staleFault)
			}
			guard fault.isRecoveryWorthy else {
				if let ticket = inFlight {
					finishAuthoritatively(
						token: ticket.token,
						matchingAuthority: request.context,
						now: now,
						outcome: .backendError
					)
				}
				return .rejected(.nonRecoverableFault)
			}
		}
		if let ticket = inFlight {
			guard ticket.request.context == request.context else {
				return .rejected(.staleContext)
			}
			if request.trigger.isRuntimeFault,
			   request.context.backendGeneration != ticket.originBackendGeneration {
				inFlight = nil
			} else {
				if let epoch = request.trigger.lifecycleEpoch {
					if !markLifecycleEpoch(epoch), lastLifecycleEpoch != epoch {
						return .rejected(.lifecycleEpochAlreadySpent)
					}
				}
				return .coalesced(ticket.token)
			}
		}

		switch request.trigger {
		case .lifecycle(let epoch):
			guard markLifecycleEpoch(epoch) else {
				return .rejected(.lifecycleEpochAlreadySpent)
			}
		case .runtimeFault, .differentEncode:
			guard now >= runtimeBackoffUntil else {
				return .rejected(.backoff)
			}
			if request.fault?.stage != .seekPriming {
				guard budget.spendDecoderReload(at: request.position) else {
					return .rejected(.budgetExhausted)
				}
			}
		case .manualRetry:
			runtimeBackoffUntil = 0
		case .streamTransport:
			break
		}

		nextToken &+= 1
		let ticket = Ticket(token: nextToken, request: request)
		inFlight = ticket
		return .admitted(ticket.token)
	}

	private mutating func markLifecycleEpoch(_ epoch: UInt64) -> Bool {
		guard lastLifecycleEpoch.map({ epoch > $0 }) ?? true else {
			return false
		}
		lastLifecycleEpoch = epoch
		return true
	}

	@discardableResult
	public mutating func finishAuthoritatively(
		token: UInt64,
		matchingAuthority authority: Context,
		now: TimeInterval,
		outcome: DecoderRecoveryCompletion
	) -> Bool {
		guard let ticket = authoritativeTicket(
			for: token,
			matchingAuthority: authority
		) else {
			return false
		}
		inFlight = nil
		if !outcome.succeeded, ticket.request.trigger.spendsAutomaticRuntimeBudget {
			runtimeBackoffUntil = max(runtimeBackoffUntil, now + Self.retryBackoff)
		}
		return true
	}
}

public enum PlayerOwnerExitPolicy {
	public static func shouldKeepPlayback(
		ownerMatches: Bool,
		hasObservedPiPLease: Bool,
		playerPresentationIsOnScreen: Bool,
		configuration: PlaybackContinuationConfiguration
	) -> Bool {
		guard ownerMatches else { return false }
		if playerPresentationIsOnScreen { return true }
		return hasObservedPiPLease && configuration.allowsAutomaticPiP
	}
}

public enum PlayerOwnerExitOutcome: Equatable {
	case ownershipEnded
	case leaseRetained
}

public struct DeferredPiPOwnerExit: Equatable {
	public private(set) var owner: String?

	public mutating func preserve(owner: String) {
		self.owner = owner
	}

	public mutating func cancel() {
		owner = nil
	}

	public mutating func consumeLeaseEnd(currentOwner: String) -> String? {
		defer { owner = nil }
		guard owner == currentOwner else { return nil }
		return owner
	}
}

public enum PlaybackContinuationPolicy {
	public static func allowsBackgroundPlayback(backgroundAudioEnabled: Bool) -> Bool {
		backgroundAudioEnabled
	}

	public static func allowsAutomaticPiP(
		backgroundAudioEnabled: Bool,
		pictureInPictureEnabled: Bool
	) -> Bool {
		backgroundAudioEnabled && pictureInPictureEnabled
	}
}

public struct PlaybackContinuationConfiguration: Equatable {
	public enum Mode: Equatable {
		case disabled
		case backgroundAudio
		case pictureInPicture
	}

	public let backgroundAudioEnabled: Bool
	public let pictureInPictureEnabled: Bool

	public var mode: Mode {
		guard backgroundAudioEnabled else { return .disabled }
		return pictureInPictureEnabled ? .pictureInPicture : .backgroundAudio
	}

	public var allowsBackgroundPlayback: Bool {
		PlaybackContinuationPolicy.allowsBackgroundPlayback(
			backgroundAudioEnabled: backgroundAudioEnabled
		)
	}

	public var allowsAutomaticPiP: Bool {
		PlaybackContinuationPolicy.allowsAutomaticPiP(
			backgroundAudioEnabled: backgroundAudioEnabled,
			pictureInPictureEnabled: pictureInPictureEnabled
		)
	}
}

public enum PlaybackContinuationApplyResult: Equatable {
	case unchanged(hostRevision: UInt64)
	case renderHostReplaced(hostRevision: UInt64)

	public var hostRevision: UInt64 {
		switch self {
		case .unchanged(let revision), .renderHostReplaced(let revision):
			revision
		}
	}

	public var requiresRenderAttachment: Bool {
		if case .renderHostReplaced = self { return true }
		return false
	}
}

public enum InlineSurfaceBindingPolicy {
	public struct InlineSurfaceFacts: Equatable {
		public let hasIncomingController: Bool
		public let hasHostedController: Bool
		public let controllerIdentityMatches: Bool
		public let hostedViewIsAttached: Bool
		public let hasLiveContainment: Bool
		public let containerIsInWindow: Bool
	}

	public static func needsReattach(_ facts: InlineSurfaceFacts) -> Bool {
		guard facts.hasIncomingController || facts.hasHostedController else {
			return false
		}
		guard facts.controllerIdentityMatches else { return true }
		guard facts.containerIsInWindow else { return false }
		guard facts.hostedViewIsAttached else { return true }
		return !facts.hasLiveContainment
	}

	public static func shouldRebindOnForeground(
		needsInlineSurfaceRebuild: Bool,
		userWantsPlaying: Bool,
		lifecycleAction: LifecycleRecoveryCoordinator.Action
	) -> Bool {
		guard needsInlineSurfaceRebuild, !userWantsPlaying else { return false }
		switch lifecycleAction {
		case .none, .schedule:
			return true
		case .reload, .rebindInline, .reattachAndAwait:
			return false
		}
	}
}

public enum ExplicitPlaybackResumePolicy {
	public static func shouldReloadBeforePlay(
		recoveryPending: Bool,
		hasVODIdentity: Bool
	) -> Bool {
		recoveryPending && hasVODIdentity
	}
}

public enum DemandVideoFaultLocalityPolicy {
	public static func isLocalPresentationDebt(
		subsystem: MediaRuntimeFaultSubsystem,
		videoLaneIsWarmSuspended: Bool,
		hasObservedPiPLease: Bool,
		appIsBackgrounded: Bool
	) -> Bool {
		guard subsystem == .videoDecoder || subsystem == .videoRenderer else {
			return false
		}
		return videoLaneIsWarmSuspended || hasObservedPiPLease || appIsBackgrounded
	}
}

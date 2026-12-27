import Foundation

public struct DemandContinuationInputs {
	public let phase: DemandVideoPresentationPhase

	public init(phase: DemandVideoPresentationPhase) {
		self.phase = phase
	}

	public var ownsLocalVideoFaultDebt: Bool {
		switch phase {
		case .warmSuspendingForAudioOnly, .warmSuspended,
			 .pipStarting, .pipActive, .pipStopping, .restoringInline,
			 .inlineNeedsAttachment, .inlineAttachPending,
			 .inlineAttachedUnproven:
			return true
		case .idle, .pausedInline, .inlineVisible, .pipStartFailed, .failed:
			return false
		}
	}
}

import Foundation
import SwiftPiliFoundation

@MainActor
public protocol PresentationFailureUI: AnyObject {
	func beginPresentationFailure(fence: DemandPresentationFence)
	func finishPresentationFailure(message: String)
}

@MainActor
public protocol PresentationFailureTransport: AnyObject {
	func pauseForPresentationFailure()
}

@MainActor
public protocol PresentationFailureProjection: AnyObject {
	func publishPresentationFailure(fence: DemandPresentationFence)
}

@MainActor
public final class PlaybackTerminalSettlement {
	public private(set) var suppressesPauseProjection = false

	public init() {}

	public func suppressingPauseProjection(_ body: () -> Void) {
		let previous = suppressesPauseProjection
		suppressesPauseProjection = true
		defer { suppressesPauseProjection = previous }
		body()
	}

	public func settle(
		fence: DemandPresentationFence,
		failure: DemandPresentationFailure,
		ui userInterface: any PresentationFailureUI,
		transport: any PresentationFailureTransport,
		projection: any PresentationFailureProjection
	) {
		userInterface.beginPresentationFailure(fence: fence)
		suppressingPauseProjection {
			transport.pauseForPresentationFailure()
		}
		userInterface.finishPresentationFailure(
			message: "Video presentation recovery failed (\(failure.rawValue)). Tap Retry."
		)
		projection.publishPresentationFailure(fence: fence)
		PlayerLog.log(
			"[Lifecycle] presentation failure=\(failure.rawValue) — no source reopen"
		)
	}
}

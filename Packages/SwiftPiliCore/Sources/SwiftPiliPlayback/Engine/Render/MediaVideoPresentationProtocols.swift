import UIKit

@MainActor
public protocol MediaVideoPresentation: MediaVideoRendering {
	var hostViewController: UIViewController { get }
	func setPresentationCornerRadius(_ radius: CGFloat)
	func currentAmbientPixelBufferSource() -> DisplayedFrameCaptureSource?
}

extension MediaVideoPresentation {
	public func currentAmbientPixelBufferSource() -> DisplayedFrameCaptureSource? { nil }

	public func setPresentationCornerRadius(_ radius: CGFloat) {
		_ = radius
	}
}

@MainActor
public protocol MediaPiPLeaseEventSource: AnyObject {
	var isPiPActive: Bool { get }
	@discardableResult
	func startPiP() -> Bool
	func stopPiP()
	func abandonPendingPiPStart()
	func setPiPLeaseChangeHandler(
		_ handler: (@MainActor @Sendable (Bool) -> Void)?
	)
	func setPiPNativeTransitionHandler(
		_ handler: (@MainActor @Sendable (DemandPiPNativeEvent) -> Void)?
	)
	func setPiPRestoreRequestHandler(
		_ handler: (@MainActor @Sendable (UInt64) -> Void)?
	)
	func completePiPRestore(token: UInt64, success: Bool)
}

extension MediaPiPLeaseEventSource {
	public func abandonPendingPiPStart() {}
}

extension MediaPiPLeaseEventSource {
	public func setPiPNativeTransitionHandler(
		_: (@MainActor @Sendable (DemandPiPNativeEvent) -> Void)?
	) {}

	public func setPiPRestoreRequestHandler(
		_: (@MainActor @Sendable (UInt64) -> Void)?
	) {}

	public func completePiPRestore(token _: UInt64, success _: Bool) {}
}

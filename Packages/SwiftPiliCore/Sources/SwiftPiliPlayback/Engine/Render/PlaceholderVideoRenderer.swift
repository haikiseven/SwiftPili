import UIKit

@MainActor
public final class PlaceholderVideoRenderer: MediaVideoPresentation {
	public let hostViewController: UIViewController

	public init() {
		let vc = UIViewController()
		vc.view.backgroundColor = .black
		hostViewController = vc
	}

	public func setScaleMode(_ mode: VideoScaleMode) {
		_ = mode
	}

	public func present(_ frame: MediaVideoFrame) throws {
		_ = frame
		throw MediaEngineError.notImplemented("AVSampleBufferDisplayLayer present")
	}

	public func setDisplayPlayback(rate: Float, mediaTime: TimeInterval) {
		_ = rate
		_ = mediaTime
	}

	public func flush() {}
	public func invalidate() {}
}

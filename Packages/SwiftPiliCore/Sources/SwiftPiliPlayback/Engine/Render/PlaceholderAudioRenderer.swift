import Foundation

@MainActor
public final class PlaceholderAudioRenderer: MediaAudioRendering {
	public private(set) var isRunning = false
	public var playbackRate: Float = 1
	public var volume: Float = 1
	public var isMuted = false
	public var hasPendingOutput: Bool { false }

	public func start(source: AudioPullSource) throws {
		_ = source
		throw MediaEngineError.notImplemented("audio pull renderer")
	}

	public func stop() {
		isRunning = false
	}

	public func flush() {}
}

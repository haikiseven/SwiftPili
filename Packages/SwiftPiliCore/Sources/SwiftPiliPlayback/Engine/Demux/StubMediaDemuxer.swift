import Foundation

public actor StubMediaDemuxer: MediaDemuxing {
	public func multiConnectionTelemetry() async -> MultiConnectionTelemetry { .unsupported }
	public func setMultiConnectionQuiet(_ quiet: Bool) async {}
	public func updateMultiConnectionPlayback(position: TimeInterval, rate: Float) async {}
	public func cancelMultiConnectionPrefetching() async {}

	public private(set) var duration: TimeInterval = 0
	public private(set) var isEOF = false
	private var opened = false

	public func open(_ request: MediaOpenRequest) async throws {
		_ = request
		opened = false
		duration = 0
		isEOF = true
		throw MediaEngineError.notImplemented(
			"FFmpeg demux not linked yet (Path A A1b). Use libVLC for VOD."
		)
	}

	public func pump(contentBudget: TimeInterval) async throws -> [MediaPacket] {
		_ = contentBudget
		guard opened else {
			throw MediaEngineError.stopped
		}
		return []
	}

	public func seek(to mediaTime: TimeInterval) async throws {
		_ = mediaTime
		throw MediaEngineError.notImplemented("demux seek")
	}

	public func close() async {
		opened = false
		isEOF = true
	}
}

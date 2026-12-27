import Foundation

public final class StubVideoDecoder: MediaVideoDecoding, @unchecked Sendable {
	public func open(formatHint: Data?) async throws {
		_ = formatHint
		throw MediaEngineError.notImplemented("VideoToolbox decoder")
	}

	public func decode(_ packet: MediaPacket) async throws -> [MediaVideoFrame] {
		_ = packet
		return []
	}

	public func flush() async {}
	public func close() async {}
}

public actor StubAudioDecoder: MediaAudioDecoding {
	public func open(formatHint: Data?) async throws {
		_ = formatHint
		throw MediaEngineError.notImplemented("audio decoder")
	}

	public func decode(_ packet: MediaPacket) async throws -> [MediaAudioFrame] {
		_ = packet
		return []
	}

	public func flush() async {}
	public func close() async {}
}

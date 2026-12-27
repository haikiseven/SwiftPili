import AVFoundation
import Foundation

public struct AudioEqualizerNativeGraph: @unchecked Sendable {
	public let engine: AVAudioEngine
	public let equalizer: AVAudioUnitEQ
	public let pitch: AVAudioUnitTimePitch?
	public let stamp: AudioNativeOutputBinding.Stamp
}

public struct AudioHardwareEngineTransfer: @unchecked Sendable {
	public let engine: AVAudioEngine
	public let nodes: [AVAudioNode]

	public init(_ engine: AVAudioEngine, nodes: [AVAudioNode] = []) {
		self.engine = engine
		self.nodes = nodes
	}
}

public enum AudioEqualizerNativeAction: Sendable {
	case pauseAndReset
	case resume(AudioMaintenancePermit, AudioMaintenancePermit.Ticket)
	case pause
}

public struct AudioEqualizerNativeResult: Sendable {
	public let running: Bool
	public let performedReset: Bool
	public let failure: String?
}

public enum AudioEqualizerNativeExecution {
	public nonisolated static func perform(
		_ action: AudioEqualizerNativeAction, graph: AudioEqualizerNativeGraph
	) -> AudioEqualizerNativeResult {
		graph.engine.mainMixerNode.outputVolume = 0
		switch action {
		case .pauseAndReset:
			graph.engine.pause()
			guard !graph.engine.isRunning else {
				return AudioEqualizerNativeResult(running: true, performedReset: false, failure: "Audio did not pause")
			}
			graph.equalizer.reset()
			graph.pitch?.reset()
			return AudioEqualizerNativeResult(running: false, performedReset: true, failure: nil)
		case .resume(let permit, let ticket):
			guard permit.permits(ticket) else {
				return AudioEqualizerNativeResult(running: graph.engine.isRunning, performedReset: false, failure: nil)
			}
			do {
				try graph.engine.start()
				return AudioEqualizerNativeResult(
					running: graph.engine.isRunning, performedReset: false, failure: nil
				)
			} catch {
				return AudioEqualizerNativeResult(
					running: graph.engine.isRunning, performedReset: false, failure: error.localizedDescription
				)
			}
		case .pause:
			graph.engine.pause()
			return AudioEqualizerNativeResult(
				running: graph.engine.isRunning, performedReset: false, failure: nil
			)
		}
	}
}

public enum AudioProcessingLatency: Equatable, Sendable {
	case bypassed
	case unreported
	case reported(TimeInterval)

	public var wallSeconds: TimeInterval {
		if case .reported(let value) = self { return value }
		return 0
	}
}

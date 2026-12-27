import Foundation

public enum MediaQueueFillInitiator: String {
	case openPrime = "open-prime"
	case seekPrime = "seek-prime"
	case supplyLoop = "supply-loop"
	case audioRefill = "audio-refill"
	case preroll = "preroll"
	case postPreroll = "post-preroll"
}

public enum MediaQueueFillPhase: String {
	case open, seek, playback
}

public struct MediaQueueFillSnapshot {
	public let videoSeconds: TimeInterval
	public let audioSeconds: TimeInterval
	public let pcmSeconds: TimeInterval
	public let ringSeconds: TimeInterval?
	public let videoFrameSeconds: TimeInterval
	public let sourceUnderflows: UInt64?

	public static func seconds(_ value: TimeInterval?) -> String {
		value.map { String(format: "%.3f", $0) + "s" } ?? "n/a"
	}

	public var fields: String {
		"vQ=\(Self.seconds(videoSeconds)) aQ=\(Self.seconds(audioSeconds)) "
			+ "pcmSec=\(Self.seconds(pcmSeconds)) rBuf=\(Self.seconds(ringSeconds)) "
			+ "vFramesSec=\(Self.seconds(videoFrameSeconds)) "
			+ "srcUF=\(sourceUnderflows.map(String.init) ?? "n/a")"
	}
}

public struct MediaQueueFillTrace {
	public enum Outcome: String {
		case completed, empty, error, cancelled, superseded
	}

	public let generation: Int
	public let fillID: UInt64
	public let initiator: MediaQueueFillInitiator
	public let phase: MediaQueueFillPhase
	public let priming: Bool
	public let seeking: Bool
	public let playing: Bool
	public let warmSuspended: Bool
	public let entry: MediaQueueFillSnapshot
	public let start: ContinuousClock.Instant = .now
	public var attempts = 0
	public var pumps = 0
	public var packets = 0
	public var gathered: TimeInterval = 0
	public var outcome: Outcome = .completed
	public var initiatedRuntimeFault = false

	private var identityFields: String {
		"gen=\(generation) fillID=\(fillID) initiator=\(initiator.rawValue) "
			+ "phase=\(phase.rawValue) priming=\(priming ? 1 : 0) "
			+ "seek=\(seeking ? 1 : 0) playing=\(playing ? 1 : 0) "
			+ "warm=\(warmSuspended ? 1 : 0)"
	}

	public var beginLine: String {
		"[PathA][pace] fill-begin v=\(String(format: "%.1f", entry.videoSeconds))s "
			+ "a=\(String(format: "%.1f", entry.audioSeconds))s "
			+ identityFields + " " + entry.fields
	}

	public func endLine(outcome: Outcome, exit: MediaQueueFillSnapshot?) -> String {
		let elapsedMilliseconds = Int(start.duration(to: .now) / .milliseconds(1))
		let videoExit = exit.map { String(format: "%.1f", $0.videoSeconds) } ?? "n/a"
		let audioExit = exit.map { String(format: "%.1f", $0.audioSeconds) } ?? "n/a"
		let exitFields = exit?.fields
			?? "vQ=n/a aQ=n/a pcmSec=n/a rBuf=n/a vFramesSec=n/a srcUF=n/a"
		return "[PathA][pace] fill v=\(String(format: "%.1f", entry.videoSeconds))→\(videoExit)s "
			+ "a=\(String(format: "%.1f", entry.audioSeconds))→\(audioExit)s "
			+ "gathered=\(String(format: "%.2f", gathered))s pkts=\(packets) "
			+ "pumps=\(pumps) attempts=\(attempts) in=\(elapsedMilliseconds)ms "
			+ identityFields + " outcome=\(outcome.rawValue) " + exitFields
	}
}

import Foundation
import SwiftPiliFoundation

public enum OutputFloorPolicy {
	public static func isUsable(
		pts: TimeInterval,
		duration: TimeInterval,
		floor: TimeInterval,
		epsilon: TimeInterval
	) -> Bool {
		guard pts.isFinite, duration.isFinite, duration > 0 else { return false }
		let end = pts + duration
		guard end.isFinite else { return false }
		return pts + epsilon >= floor && end + epsilon >= floor
	}

	public static func isPreTarget(
		pts: TimeInterval,
		floor: TimeInterval,
		epsilon: TimeInterval
	) -> Bool {
		guard pts.isFinite, floor.isFinite else { return false }
		return pts + epsilon < floor
	}
}

public enum SeekFastPrerollSwitch {
	public static let environmentKey = "PATHA_SEEK_FAST_PREROLL"

	public static func isEnabled(environment: [String: String]) -> Bool {
		!ExperimentalSettingsPolicy.diagnosticsEnabled || environment[environmentKey] != "0"
	}

	public static var processDefault: Bool {
		isEnabled(environment: ProcessInfo.processInfo.environment)
	}
}

public struct VideoDecodeAnomalyCounters: Equatable, Sendable {
	public static let referenceMissingStatus: Int32 = -17694
	public static let frameDroppedInfoFlag: UInt32 = 1 << 1

	public var referenceMissing = 0
	public var frameDropped = 0
	public var decodeErrors = 0
	public var noImageOutputs = 0

	public init(
		referenceMissing: Int = 0,
		frameDropped: Int = 0,
		decodeErrors: Int = 0,
		noImageOutputs: Int = 0
	) {
		self.referenceMissing = referenceMissing
		self.frameDropped = frameDropped
		self.decodeErrors = decodeErrors
		self.noImageOutputs = noImageOutputs
	}

	public mutating func noteCallback(
		status: Int32,
		infoFlags: UInt32,
		imagePresent: Bool,
		truncated: Bool,
		isFault: Bool
	) {
		if status == Self.referenceMissingStatus {
			referenceMissing += 1
		} else if isFault {
			decodeErrors += 1
		}
		let dropped = infoFlags & Self.frameDroppedInfoFlag != 0
		if dropped {
			frameDropped += 1
		}
		if status == 0, !imagePresent, !dropped, !truncated {
			noImageOutputs += 1
		}
	}

	public mutating func noteSubmissionFault() {
		decodeErrors += 1
	}

	public func delta(since baseline: VideoDecodeAnomalyCounters?) -> VideoDecodeAnomalyCounters {
		guard let baseline else { return self }
		return VideoDecodeAnomalyCounters(
			referenceMissing: max(0, referenceMissing - baseline.referenceMissing),
			frameDropped: max(0, frameDropped - baseline.frameDropped),
			decodeErrors: max(0, decodeErrors - baseline.decodeErrors),
			noImageOutputs: max(0, noImageOutputs - baseline.noImageOutputs)
		)
	}
}

public struct SeekPrerollStats: Equatable, Sendable {
	public enum Mode: String, Sendable { case fast, legacy }
	public enum Context: String, Sendable { case seek, open }

	public var context: Context
	public var mode: Mode
	public var codec: String
	public var target: TimeInterval
	public var anchor: TimeInterval?
	public var batches = 0
	public var items = 0
	public var submitted = 0
	public var skipped = 0
	public var truncated = 0
	public var truncatedBytes = 0
	public var discarded = 0
	public var kept = 0
	public var decodeSeconds: TimeInterval = 0
	public var fillSeconds: TimeInterval = 0
	public var fills = 0
	public var firstTargetSidePTS: TimeInterval?
	public var anomalies = VideoDecodeAnomalyCounters()

	public init(context: Context, mode: Mode, codec: String, target: TimeInterval) {
		self.context = context
		self.mode = mode
		self.codec = codec
		self.target = target
	}

	public mutating func noteAnchor(_ pts: TimeInterval) {
		guard pts.isFinite, anchor == nil else { return }
		anchor = pts
	}

	public var framesPerSecond: Double? {
		guard decodeSeconds > 0, items > 0 else { return nil }
		return Double(items) / decodeSeconds
	}

	public func logLine(token: UInt64?) -> String {
		func t(_ value: TimeInterval?) -> String {
			guard let value, value.isFinite else { return "n/a" }
			return String(format: "%.3f", value)
		}
		func ms(_ seconds: TimeInterval) -> String {
			String(Int((seconds * 1_000).rounded()))
		}
		let runUp = anchor.map { max(0, target - $0) }
		let tokenField = token.map { " token=\($0)" } ?? ""
		return "[PathASeekPreroll] ctx=\(context.rawValue)\(tokenField) mode=\(mode.rawValue) " +
			"codec=\(codec) target=\(t(target)) anchor=\(t(anchor)) " +
			"runUp=\(runUp.map { String(format: "%.3fs", $0) } ?? "n/a") " +
			"batches=\(batches) items=\(items) submitted=\(submitted) " +
			"skipped=\(skipped) truncated=\(truncated) truncBytes=\(truncatedBytes) " +
			"discarded=\(discarded) kept=\(kept) decodeMs=\(ms(decodeSeconds)) " +
			"fillMs=\(ms(fillSeconds)) fills=\(fills) " +
			"fps=\(framesPerSecond.map { String(Int($0.rounded())) } ?? "n/a") " +
			"firstTargetSidePTS=\(t(firstTargetSidePTS)) " +
			"refMissing=\(anomalies.referenceMissing) " +
			"frameDropped=\(anomalies.frameDropped) " +
			"decodeErrors=\(anomalies.decodeErrors) " +
			"noImage=\(anomalies.noImageOutputs)"
	}
}

public struct SeekPhaseStopwatch: Sendable {
	public enum Mark: Sendable {
		case demux, flush, gate, stage, commitAck
	}

	public let token: UInt64
	public let isEnabled: Bool
	private let started: ContinuousClock.Instant?
	private var last: ContinuousClock.Instant?
	public private(set) var demuxSeconds: TimeInterval = 0
	public private(set) var flushSeconds: TimeInterval = 0
	public private(set) var prerollSeconds: TimeInterval = 0
	public private(set) var runwaySeconds: TimeInterval = 0
	public private(set) var audioSeconds: TimeInterval = 0
	public private(set) var gateSeconds: TimeInterval = 0
	public private(set) var stageSeconds: TimeInterval = 0
	public private(set) var commitAckSeconds: TimeInterval = 0

	public init(token: UInt64, isEnabled: Bool) {
		self.token = token
		self.isEnabled = isEnabled
		let now: ContinuousClock.Instant? = isEnabled ? .now : nil
		started = now
		last = now
	}

	public static func seconds(_ duration: Duration) -> TimeInterval {
		let parts = duration.components
		return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
	}

	public mutating func mark(_ mark: Mark) {
		guard isEnabled, let last else { return }
		let now = ContinuousClock.now
		let elapsed = Self.seconds(last.duration(to: now))
		switch mark {
		case .demux: demuxSeconds += elapsed
		case .flush: flushSeconds += elapsed
		case .gate: gateSeconds += elapsed
		case .stage: stageSeconds += elapsed
		case .commitAck: commitAckSeconds += elapsed
		}
		self.last = now
	}

	public mutating func addPreroll(_ seconds: TimeInterval) { prerollSeconds += max(0, seconds) }
	public mutating func addRunway(_ seconds: TimeInterval) { runwaySeconds += max(0, seconds) }
	public mutating func addAudio(_ seconds: TimeInterval) { audioSeconds += max(0, seconds) }

	public func logLine(result: Bool, presented: Bool) -> String {
		func ms(_ seconds: TimeInterval) -> String { String(Int((seconds * 1_000).rounded())) }
		let total = started.map { Self.seconds($0.duration(to: .now)) } ?? 0
		return "[PathASeekPhase] token=\(token) result=\(result ? 1 : 0) " +
			"demuxMs=\(ms(demuxSeconds)) flushMs=\(ms(flushSeconds)) " +
			"prerollMs=\(ms(prerollSeconds)) runwayMs=\(ms(runwaySeconds)) " +
			"audioMs=\(ms(audioSeconds)) gateMs=\(ms(gateSeconds)) " +
			"stageMs=\(ms(stageSeconds)) commitAckMs=\(ms(commitAckSeconds)) " +
			"totalMs=\(ms(total)) presented=\(presented ? 1 : 0)"
	}
}

public struct SeekPhaseLap {
	private var last: ContinuousClock.Instant?

	public init(isEnabled: Bool) {
		last = isEnabled ? .now : nil
	}

	public mutating func split() -> TimeInterval {
		guard let last else { return 0 }
		let now = ContinuousClock.now
		self.last = now
		return SeekPhaseStopwatch.seconds(last.duration(to: now))
	}
}

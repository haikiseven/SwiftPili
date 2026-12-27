import CoreMedia
import CoreVideo
import Foundation
import Synchronization

public protocol MediaVideoDecodeTimingReporting: AnyObject, Sendable {
	func setDecodeTimingEnabled(_ enabled: Bool)
	func decodeTimingSnapshot() -> MediaVideoDecodeTimingSnapshot?
}

public struct MediaVideoDecodeTimingSnapshot: Equatable, Sendable {
	public var observationID: UInt64 = 0
	public var decoderSessionID: UInt64 = 0
	public var decodeCalls = 0
	public var failures = 0
	public var outputFrames = 0
	public var body: Duration = .zero
	public var lockWait: Duration = .zero
	public var integrity: Duration = .zero
	public var sampleConstruction: Duration = .zero
	public var nativeCall: Duration = .zero
	public var postprocess: Duration = .zero
	public var firstCall: Duration?
	public var firstImageCall: Int?
	public var firstImageCallOffset: Duration?

	public var logSummary: String {
		func ms(_ duration: Duration) -> String {
			let value = duration.components
			return String(format: "%.3f", Double(value.seconds) * 1_000
				+ Double(value.attoseconds) / 1e15)
		}
		return "observation=\(observationID) decoder=\(decoderSessionID) "
			+ "calls=\(decodeCalls) failures=\(failures) outputs=\(outputFrames) "
			+ "bodyMs=\(ms(body)) lockMs=\(ms(lockWait)) integrityMs=\(ms(integrity)) "
			+ "sampleMs=\(ms(sampleConstruction)) nativeMs=\(ms(nativeCall)) "
			+ "postMs=\(ms(postprocess)) firstCallMs=\(firstCall.map(ms) ?? "n/a") "
			+ "firstImageCall=\(firstImageCall.map(String.init) ?? "n/a") "
			+ "firstImageOffsetMs=\(firstImageCallOffset.map(ms) ?? "n/a")"
	}

	public mutating func append(_ call: Self) {
		decodeCalls += 1
		failures += call.failures
		outputFrames += call.outputFrames
		body += call.body
		lockWait += call.lockWait
		integrity += call.integrity
		sampleConstruction += call.sampleConstruction
		nativeCall += call.nativeCall
		postprocess += call.postprocess
		if firstCall == nil { firstCall = call.body }
		if firstImageCall == nil, let offset = call.firstImageCallOffset {
			firstImageCall = decodeCalls
			firstImageCallOffset = offset
		}
	}
}

public final class MediaVideoDecodeTimingStore: @unchecked Sendable {
	private let enabledAtomic = Atomic<Bool>(false)
	private let lock = NSLock()
	private var enabled = false
	private var value = MediaVideoDecodeTimingSnapshot()

	public func setEnabled(_ enabled: Bool) {
		lock.withLock {
			guard self.enabled != enabled else { return }
			self.enabled = enabled
			if enabled {
				let next = value.observationID &+ 1
				value = MediaVideoDecodeTimingSnapshot(observationID: next)
			}
			enabledAtomic.store(enabled, ordering: .releasing)
		}
	}

	public func observationID() -> UInt64? {
		guard enabledAtomic.load(ordering: .acquiring) else { return nil }
		return lock.withLock { enabled ? value.observationID : nil }
	}

	public func snapshot() -> MediaVideoDecodeTimingSnapshot? {
		guard lock.try() else { return nil }
		defer { lock.unlock() }
		return enabled ? value : nil
	}

	public func record(_ call: MediaVideoDecodeTimingSnapshot) {
		lock.withLock {
			guard enabled, call.observationID == value.observationID else { return }
			if value.decodeCalls == 0 {
				value.decoderSessionID = call.decoderSessionID
			}
			guard value.decoderSessionID == call.decoderSessionID else { return }
			value.append(call)
		}
	}
}

public struct VideoToolboxDecodeTimingTrace {
	public enum Phase { case lockWait, integrity, sampleConstruction, nativeCall, postprocess }
	public let started = ContinuousClock.now
	private var last: ContinuousClock.Instant
	private var phase: Phase = .lockWait
	public var value: MediaVideoDecodeTimingSnapshot

	public init(observationID: UInt64) {
		last = started
		value = MediaVideoDecodeTimingSnapshot(observationID: observationID, failures: 1)
	}

	public mutating func advance(to next: Phase, at now: ContinuousClock.Instant = .now) {
		let elapsed = now - last
		switch phase {
		case .lockWait: value.lockWait += elapsed
		case .integrity: value.integrity += elapsed
		case .sampleConstruction: value.sampleConstruction += elapsed
		case .nativeCall: value.nativeCall += elapsed
		case .postprocess: value.postprocess += elapsed
		}
		last = now
		phase = next
	}

	public mutating func finish() -> MediaVideoDecodeTimingSnapshot {
		let now = ContinuousClock.now
		advance(to: .postprocess, at: now)
		value.body = now - started
		return value
	}
}

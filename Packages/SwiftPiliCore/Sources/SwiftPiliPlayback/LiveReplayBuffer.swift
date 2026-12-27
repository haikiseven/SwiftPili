import Foundation
import os
import UIKit

/// Rolling copy of the bytes the live pipeline already downloaded, so saving a replay never refetches or re-encodes.
/// HLS keeps whole segments with the fMP4 init; FLV keeps whole tags plus the codec headers.
public final class LiveReplayBuffer: @unchecked Sendable {
	public static let shared = LiveReplayBuffer(observesApp: true)

	public enum Container: String, Sendable {
		case fragmentedMP4, mpegTS, flv

		public var fileExtension: String {
			switch self {
			case .fragmentedMP4: "mp4"
			case .mpegTS: "ts"
			case .flv: "flv"
			}
		}
	}

	public struct Clip: Sendable {
		public let container: Container
		public let data: Data
		public let duration: TimeInterval

		public init(container: Container, data: Data, duration: TimeInterval) {
			self.container = container
			self.data = data
			self.duration = duration
		}
	}

	public enum Preferences {
		public static let enabledKey = "live_replay_enabled"
		public static let windowKey = "live_replay_seconds"
		public static let windowChoices = [30, 60, 120]

		public static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

		public static var windowSeconds: Int {
			let stored = UserDefaults.standard.integer(forKey: windowKey)
			return windowChoices.contains(stored) ? stored : 60
		}
	}

	private struct Chunk {
		let data: Data
		/// Seconds; HLS uses cumulative segment durations, FLV uses tag timestamps.
		let start: TimeInterval
		let end: TimeInterval
		let isKeyframe: Bool
	}

	private struct State {
		var suspended = false
		var container: Container?
		var header = Data()
		var chunks: [Chunk] = []
		var bytes = 0
		var clock: TimeInterval = 0
		var flvPending = Data()
		var flvHeader: Data?
		var flvScript: Data?
		var flvVideoConfig: Data?
		var flvAudioConfig: Data?
	}

	private static let maxBytes = 128 * 1024 * 1024
	private let state = OSAllocatedUnfairLock(initialState: State())
	private let windowOverride: TimeInterval?
	private let enabledOverride: Bool?
	private let pictureInPictureCheck = OSAllocatedUnfairLock<(@MainActor @Sendable () -> Bool)?>(initialState: nil)

	public var isPictureInPictureActive: (@MainActor @Sendable () -> Bool)? {
		get { pictureInPictureCheck.withLock { $0 } }
		set { pictureInPictureCheck.withLock { $0 = newValue } }
	}

	public init(window: TimeInterval? = nil, enabled: Bool? = nil, observesApp: Bool = false) {
		windowOverride = window
		enabledOverride = enabled
		guard observesApp else { return }
		let center = NotificationCenter.default
		center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) {
			[weak self] _ in self?.dropFootage()
		}
		// Saving needs the UI, so background audio-only listening does not need to keep footage.
		center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
			[weak self] _ in
			guard let self else { return }
			let pictureInPicture = MainActor.assumeIsolated {
				self.isPictureInPictureActive?() ?? false
			}
			if !pictureInPicture { self.setSuspended(true) }
		}
		center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) {
			[weak self] _ in self?.setSuspended(false)
		}
	}

	/// Stops collecting and frees buffered media while keeping container headers for the next clip.
	public func setSuspended(_ suspended: Bool) {
		state.withLock { state in
			state.suspended = suspended
			if suspended { Self.clearChunks(&state) }
		}
	}

	public func dropFootage() {
		state.withLock { Self.clearChunks(&$0) }
	}

	private static func clearChunks(_ state: inout State) {
		state.chunks.removeAll()
		state.bytes = 0
	}

	private var window: TimeInterval { windowOverride ?? TimeInterval(Preferences.windowSeconds) }
	private var enabled: Bool { enabledOverride ?? Preferences.isEnabled }

	// MARK: Ingest (demux worker threads)

	public func begin(_ container: Container, header: Data = Data()) {
		let active = enabled
		state.withLock { state in
			state = State(suspended: state.suspended)
			if active {
				state.container = container
				state.header = header
			}
		}
	}

	public func reset() {
		state.withLock { $0 = State(suspended: $0.suspended) }
	}

	public func appendSegment(_ data: Data, duration: TimeInterval) {
		guard !data.isEmpty, duration.isFinite, duration > 0 else { return }
		let window = window
		state.withLock { state in
			guard !state.suspended, let container = state.container, container != .flv else { return }
			let chunk = Chunk(data: data, start: state.clock, end: state.clock + duration, isKeyframe: true)
			state.clock = chunk.end
			Self.push(chunk, into: &state, window: window)
		}
	}

	public func appendFLV(_ bytes: Data) {
		guard !bytes.isEmpty else { return }
		let window = window
		state.withLock { state in
			// Keep splitting tags while suspended so the parser stays aligned on tag boundaries.
			guard state.container == .flv else { return }
			state.flvPending.append(bytes)
			Self.drainFLV(&state, window: window)
		}
	}

	// MARK: Snapshot

	public var availableSeconds: TimeInterval {
		state.withLock { state in
			guard state.container != nil, let first = state.chunks.first, let last = state.chunks.last else { return 0 }
			return max(0, last.end - first.start)
		}
	}

	public func snapshot(lastSeconds requested: TimeInterval? = nil) -> Clip? {
		let seconds = requested ?? window
		return state.withLock { state -> Clip? in
			guard let container = state.container, let last = state.chunks.last else { return nil }
			let cutoff = last.end - seconds
			guard let startIndex = Self.startIndex(in: state.chunks, cutoff: cutoff, container: container) else {
				return nil
			}
			var output = Data()
			switch container {
			case .fragmentedMP4, .mpegTS:
				output.append(state.header)
			case .flv:
				guard let header = state.flvHeader else { return nil }
				output.append(header)
				for tag in [state.flvScript, state.flvVideoConfig, state.flvAudioConfig].compactMap({ $0 }) {
					output.append(tag)
				}
			}
			let selected = state.chunks[startIndex...]
			for chunk in selected { output.append(chunk.data) }
			let duration = (selected.last?.end ?? 0) - (selected.first?.start ?? 0)
			return Clip(container: container, data: output, duration: duration)
		}
	}

	private static func startIndex(in chunks: [Chunk], cutoff: TimeInterval, container: Container) -> Int? {
		let candidate = chunks.firstIndex { $0.end > cutoff } ?? 0
		guard container == .flv else { return candidate }
		// FLV clips must begin on a video keyframe; fall back to the oldest keyframe kept.
		return chunks[candidate...].firstIndex(where: \.isKeyframe) ?? chunks.firstIndex(where: \.isKeyframe)
	}

	private static func push(_ chunk: Chunk, into state: inout State, window: TimeInterval) {
		guard !state.suspended else { return }
		state.chunks.append(chunk)
		state.bytes += chunk.data.count
		let latest = chunk.end
		// Keep one extra second so a keyframe-aligned start still covers the full window.
		while let first = state.chunks.first, state.chunks.count > 1,
			  latest - first.end > window + 1 || state.bytes > maxBytes {
			state.bytes -= first.data.count
			state.chunks.removeFirst()
		}
	}

	// MARK: FLV tags

	private static func drainFLV(_ state: inout State, window: TimeInterval) {
		if state.flvHeader == nil {
			guard state.flvPending.count >= 13 else { return }
			let bytes = [UInt8](state.flvPending.prefix(13))
			guard bytes[0] == 0x46, bytes[1] == 0x4C, bytes[2] == 0x56 else {
				state.container = nil
				return
			}
			let offset = Int(bytes[5]) << 24 | Int(bytes[6]) << 16 | Int(bytes[7]) << 8 | Int(bytes[8])
			let headerLength = max(9, offset) + 4
			guard state.flvPending.count >= headerLength else { return }
			state.flvHeader = Data(state.flvPending.prefix(headerLength))
			state.flvPending.removeFirst(headerLength)
		}
		let pending = state.flvPending
		var cursor = pending.startIndex
		while pending.endIndex - cursor >= 11 {
			let size = Int(pending[cursor + 1]) << 16 | Int(pending[cursor + 2]) << 8 | Int(pending[cursor + 3])
			guard size < 16 << 20 else {
				state.container = nil
				state.flvPending = Data()
				return
			}
			let total = 11 + size + 4
			guard pending.endIndex - cursor >= total else { break }
			let tag = Data(pending[cursor ..< cursor + total])
			cursor += total
			classifyFLVTag(tag, size: size, into: &state, window: window)
		}
		state.flvPending = cursor == pending.startIndex ? pending : Data(pending[cursor...])
	}

	private static func classifyFLVTag(_ tag: Data, size: Int, into state: inout State, window: TimeInterval) {
		let bytes = [UInt8](tag.prefix(13))
		guard bytes.count >= 11 else { return }
		let type = bytes[0] & 0x1F
		let timestamp = Int(bytes[4]) << 16 | Int(bytes[5]) << 8 | Int(bytes[6]) | Int(bytes[7]) << 24
		let time = TimeInterval(timestamp) / 1000
		let first = bytes.count > 11 ? bytes[11] : 0
		let second = bytes.count > 12 ? bytes[12] : 0xFF
		switch type {
		case 18:
			if state.flvScript == nil { state.flvScript = tag }
			return
		case 9 where size >= 2:
			let codec = first & 0x0F
			if (codec == 7 || codec == 12), second == 0 {
				state.flvVideoConfig = tag
				return
			}
			push(Chunk(data: tag, start: time, end: time, isKeyframe: first >> 4 == 1), into: &state, window: window)
		case 8 where size >= 2:
			if first >> 4 == 10, second == 0 {
				state.flvAudioConfig = tag
				return
			}
			push(Chunk(data: tag, start: time, end: time, isKeyframe: false), into: &state, window: window)
		default:
			return
		}
	}
}

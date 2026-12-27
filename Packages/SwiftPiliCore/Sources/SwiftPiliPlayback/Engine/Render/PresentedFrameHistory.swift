import CoreVideo
import Foundation

/// Frames handed to the display layer, kept until a later frame is due. AVFoundation only exposes the
/// displayed buffer at rate zero, so captures during playback resolve the on-screen frame from here.
/// Entries ahead of the clock are already retained by the renderer queue, so this adds almost no memory.
public struct PresentedFrameHistory {
	private struct Entry {
		let pts: TimeInterval
		let pixelBuffer: CVPixelBuffer
	}

	private static let capacity = 64
	private var entries: [Entry] = []

	public var latest: CVPixelBuffer? { entries.last?.pixelBuffer }
	public var count: Int { entries.count }

	public mutating func append(_ pixelBuffer: CVPixelBuffer, pts: TimeInterval, now: TimeInterval) {
		guard pts.isFinite else { return }
		// Seeks and reverse playback restart the timeline.
		if let last = entries.last, pts < last.pts { entries.removeAll(keepingCapacity: true) }
		entries.append(Entry(pts: pts, pixelBuffer: pixelBuffer))
		prune(at: now)
		if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
	}

	/// A paused preview is on screen as soon as it is enqueued.
	public mutating func showImmediately(_ pixelBuffer: CVPixelBuffer) {
		entries = [Entry(pts: -.infinity, pixelBuffer: pixelBuffer)]
	}

	public mutating func removeAll() {
		entries.removeAll()
	}

	/// The newest frame whose presentation time has arrived, or the earliest queued one before that.
	public mutating func displayed(at now: TimeInterval) -> CVPixelBuffer? {
		prune(at: now)
		return entries.first?.pixelBuffer
	}

	private mutating func prune(at now: TimeInterval) {
		guard now.isFinite, let due = entries.lastIndex(where: { $0.pts <= now }), due > 0 else { return }
		entries.removeFirst(due)
	}
}

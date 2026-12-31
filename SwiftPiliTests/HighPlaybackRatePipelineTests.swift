import CoreVideo
import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("High Playback Rate Pipeline")
struct HighPlaybackRatePipelineTests {
	private final class SpyVideoDecoder: MediaVideoDecoding, @unchecked Sendable {
		var singleCalls = 0
		var batchSizes: [Int] = []
		var submittedPTS: [TimeInterval] = []
		let pixelBuffer: CVPixelBuffer

		init() {
			var buffer: CVPixelBuffer?
			CVPixelBufferCreate(
				kCFAllocatorDefault, 64, 36,
				kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
				nil, &buffer
			)
			self.pixelBuffer = buffer!
		}

		func open(formatHint: Data?) async throws {}
		func open(format: MediaVideoFormat) async throws {}

		func decode(_ packet: MediaPacket) async throws -> [MediaVideoFrame] {
			singleCalls += 1
			submittedPTS.append(packet.pts)
			return [MediaVideoFrame(pts: packet.pts, duration: packet.duration, pixelBuffer: pixelBuffer)]
		}

		func decodeBatch(_ packets: [MediaPacket]) async throws -> [MediaVideoFrame] {
			batchSizes.append(packets.count)
			var out: [MediaVideoFrame] = []
			for packet in packets {
				submittedPTS.append(packet.pts)
				out.append(MediaVideoFrame(pts: packet.pts, duration: packet.duration, pixelBuffer: pixelBuffer))
			}
			return out
		}

		func flush() async {}
		func close() async {}
	}

	private final class SpyVideoRenderer: MediaVideoPresentation {
		let hostViewController = UIViewController()
		var displayMaximumFramesPerSecond: Int
		var presentedPTS: [TimeInterval] = []

		init(maxFPS: Int) {
			displayMaximumFramesPerSecond = maxFPS
		}

		func setScaleMode(_ mode: VideoScaleMode) {}

		func present(_ frame: MediaVideoFrame) throws {
			presentedPTS.append(frame.pts)
		}

		func setDisplayPlayback(rate: Float, mediaTime: TimeInterval) {}
		func flush() {}
		func invalidate() {}
	}

	private final class DummyDemuxer: MediaDemuxing, @unchecked Sendable {
		var duration: TimeInterval { get async { 120 } }
		var isEOF: Bool { get async { false } }
		func open(_ request: MediaOpenRequest) async throws {}
		func pump(contentBudget: TimeInterval) async throws -> [MediaPacket] { [] }
		func seek(to mediaTime: TimeInterval) async throws {}
		func close() async {}
		func setMultiConnectionQuiet(_ quiet: Bool) async {}
		func updateMultiConnectionPlayback(position: TimeInterval, rate: Float) async {}
		func cancelMultiConnectionPrefetching() async {}
	}

	private final class DummyDiagnostics: MediaEngineDiagnostics {
		var isCapturing: Bool { false }
		func log(_ message: @autoclosure () -> String) {}
		func diagnostic(_ message: @autoclosure () -> String) {}
	}

	private final class DummyTracing: MediaEngineTracing {
		func mark(_ milestone: MediaEngineTraceMilestone, token: MediaEngineTraceID?) {}
	}

	private func makeSession(
		decoder: SpyVideoDecoder = SpyVideoDecoder(),
		renderer: SpyVideoRenderer = SpyVideoRenderer(maxFPS: 120)
	) -> MediaEngineSession {
		let session = MediaEngineSession(
			demux: DummyDemuxer(),
			videoDecoder: decoder,
			audioDecoder: StubAudioDecoder(),
			videoRender: renderer,
			audioRender: PlaceholderAudioRenderer(),
			seekFastPreroll: true,
			videoPrerollClassifierFactory: { codec, config in
				VideoSampleDependencyClassifier(codec: codec, config: config)
			},
			diagnostics: DummyDiagnostics(),
			tracing: DummyTracing()
		)
		session.isReady = true
		session.isPlaying = true
		session.videoDecoderOpened = true
		session.clock.reset(start: 0, duration: 120)
		session.resetPipeInstrumentWindow()
		return session
	}

	private func makeSDRPixelBuffer() throws -> CVPixelBuffer {
		var buffer: CVPixelBuffer?
		let status = CVPixelBufferCreate(
			kCFAllocatorDefault, 1280, 720,
			kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
			nil, &buffer
		)
		try #require(status == kCVReturnSuccess)
		return try #require(buffer)
	}

	@Test func pacingBudgetsAudioDrainPeriodAndResyncThresholdScaleWithPlaybackRate() {
		let session = makeSession()

		session.clock.setPlaybackRate(1.0)
		#expect(abs(session.videoPresentLeadSeconds - 0.30) < 1e-6)
		#expect(abs(session.videoFrameQueueHighWater - 0.45) < 1e-6)
		#expect(abs(session.effectiveDisplayDriftResyncSeconds - 0.08) < 1e-6)
		#expect(session.effectiveVideoDecodeBatchSize == 4)

		session.clock.setPlaybackRate(2.0)
		#expect(abs(session.videoPresentLeadSeconds - 0.60) < 1e-6)
		#expect(abs(session.videoFrameQueueHighWater - 0.90) < 1e-6)
		#expect(abs(session.effectiveDisplayDriftResyncSeconds - 0.16) < 1e-6)
		#expect(session.effectiveVideoDecodeBatchSize == 12)

		session.clock.setPlaybackRate(3.0)
		#expect(abs(session.videoPresentLeadSeconds - 0.90) < 1e-6)
		#expect(abs(session.videoFrameQueueHighWater - 1.35) < 1e-6)
		#expect(abs(session.effectiveDisplayDriftResyncSeconds - 0.24) < 1e-6)
		#expect(session.effectiveVideoDecodeBatchSize == 16)

		// Audio drain report cadence speeds up proportionally at >1x in foreground, stays conservative in background.
		#expect(abs(EngineAudioRenderer.drainPeriod(base: 0.08, playbackRate: 1.0, isBackground: false) - 0.08) < 1e-6)
		#expect(abs(EngineAudioRenderer.drainPeriod(base: 0.08, playbackRate: 2.0, isBackground: false) - 0.04) < 1e-6)
		#expect(EngineAudioRenderer.drainPeriod(base: 0.08, playbackRate: 3.0, isBackground: false) <= 0.027)
		#expect(EngineAudioRenderer.drainPeriod(base: 0.08, playbackRate: 3.0, isBackground: true) >= 0.20)
	}

	@Test func steadyStateDecodeUsesBatchesAtHighPlaybackRate() async {
		let decoder = SpyVideoDecoder()
		let renderer = SpyVideoRenderer(maxFPS: 120)
		let session = makeSession(decoder: decoder, renderer: renderer)
		session.clock.setPlaybackRate(3.0)

		for i in 0..<18 {
			let pts = Double(i) / 60.0
			session.videoPackets.append(MediaPacket(
				track: .video,
				pts: pts,
				dts: pts,
				duration: 1.0 / 60.0,
				data: Data([0, 0, 0, 1, 0x65]),
				isKeyframe: i == 0
			))
			session.videoPacketQueue.enqueue(content: 1.0 / 60.0)
		}

		await session.drainVideoDecodeBurst(generation: session.generation)

		#expect(decoder.singleCalls == 0)
		#expect(!decoder.batchSizes.isEmpty)
		#expect((decoder.batchSizes.first ?? 0) >= 8)
		#expect(session.decodedVideoFrameCount == 18)
	}

	@Test func laggingHighRateDecodeSkipsNonReferencePacketsButKeepsReferences() async {
		let decoder = SpyVideoDecoder()
		let renderer = SpyVideoRenderer(maxFPS: 120)
		let session = makeSession(decoder: decoder, renderer: renderer)
		session.clock.setPlaybackRate(3.0)
		session.presentedVideoFrameCount = 10
		session.clock.seek(to: 2.0)

		// Minimal valid avcC (lengthSize = 4 -> byte[4] & 0x03 == 3).
		let avcC = Data([0x01, 0x64, 0x00, 0x28, 0xFF, 0xE0, 0x00])
		session.installVideoPrerollClassifier(
			codec: "avc1", config: avcC, decoder: ObjectIdentifier(decoder)
		)

		// 4-byte length-prefixed NALs:
		// IDR reference (nal_ref_idc = 3, type = 5 -> 0x65)
		let keyData = Data([0x00, 0x00, 0x00, 0x02, 0x65, 0x88])
		// Non-reference slice (nal_ref_idc = 0, type = 1 -> 0x01)
		let nonRefData = Data([0x00, 0x00, 0x00, 0x02, 0x01, 0x9A])
		// Reference P-slice (nal_ref_idc = 2, type = 1 -> 0x41)
		let refPData = Data([0x00, 0x00, 0x00, 0x02, 0x41, 0x9A])

		let specs: [(Double, Bool, Data)] = [
			(1.90, true, keyData),
			(1.92, false, nonRefData),
			(1.94, false, nonRefData),
			(1.96, false, refPData),
			(1.98, false, nonRefData),
			(2.50, false, nonRefData), // well ahead of lag horizon (2.0 + 0.15) -> must NOT be skipped
		]
		for (pts, isKey, data) in specs {
			session.videoPackets.append(MediaPacket(
				track: .video, pts: pts, dts: pts, duration: 1.0 / 60.0, data: data, isKeyframe: isKey
			))
			session.videoPacketQueue.enqueue(content: 1.0 / 60.0)
		}

		await session.drainVideoDecodeBurst(generation: session.generation)

		#expect(session.pipeWindowSkippedNonRefPackets == 3)
		#expect(session.totalSkippedNonRefVideoPackets == 3)
		#expect(decoder.submittedPTS == [1.90, 1.96, 2.50])
	}

	@Test func renderThinningMatchesDisplayRefreshAndDropsLateBacklog() throws {
		let buffer = try makeSDRPixelBuffer()

		// 1) 60fps @ 2.0x on 120Hz -> 120fps, zero frames thinned.
		let r120 = SpyVideoRenderer(maxFPS: 120)
		let s120 = makeSession(renderer: r120)
		s120.clock.setPlaybackRate(2.0)
		for i in 0..<24 {
			s120.enqueuePendingVideoFrame(MediaVideoFrame(
				pts: Double(i) / 60.0, duration: 1.0 / 60.0, pixelBuffer: buffer
			))
		}
		s120.presentDueVideoFrames()
		#expect(r120.presentedPTS.count == 24)
		#expect(s120.pipeWindowThinnedFrames == 0)

		// 2) 60fps @ 3.0x on 120Hz -> 180fps > 120Hz, thinned uniformly (~half).
		let r120At3x = SpyVideoRenderer(maxFPS: 120)
		let s120At3x = makeSession(renderer: r120At3x)
		s120At3x.clock.setPlaybackRate(3.0)
		for i in 0..<30 {
			s120At3x.enqueuePendingVideoFrame(MediaVideoFrame(
				pts: Double(i) / 60.0, duration: 1.0 / 60.0, pixelBuffer: buffer
			))
		}
		s120At3x.presentDueVideoFrames()
		#expect(s120At3x.totalThinnedVideoFrames > 0)
		#expect(r120At3x.presentedPTS.count < 20)
		#expect(r120At3x.presentedPTS.count >= 12)

		// 3) 60fps @ 2.0x on 60Hz -> 120fps > 60Hz, thinned uniformly (~60fps).
		let r60 = SpyVideoRenderer(maxFPS: 60)
		let s60 = makeSession(renderer: r60)
		s60.clock.setPlaybackRate(2.0)
		for i in 0..<24 {
			s60.enqueuePendingVideoFrame(MediaVideoFrame(
				pts: Double(i) / 60.0, duration: 1.0 / 60.0, pixelBuffer: buffer
			))
		}
		s60.presentDueVideoFrames()
		#expect(s60.totalThinnedVideoFrames > 0)
		#expect(r60.presentedPTS.count <= 14)

		// 4) Late backlog drops stale frames and presents current frame directly.
		let rLate = SpyVideoRenderer(maxFPS: 120)
		let sLate = makeSession(renderer: rLate)
		sLate.clock.setPlaybackRate(2.0)
		sLate.presentedVideoFrameCount = 5
		sLate.clock.seek(to: 5.0)
		for i in 0..<10 {
			let pts = 4.5 + Double(i) * 0.05 // 4.50 .. 4.95 (all behind 5.0), plus 5.05
			sLate.enqueuePendingVideoFrame(MediaVideoFrame(
				pts: pts, duration: 0.05, pixelBuffer: buffer
			))
		}
		sLate.enqueuePendingVideoFrame(MediaVideoFrame(pts: 5.05, duration: 0.05, pixelBuffer: buffer))
		sLate.presentDueVideoFrames()
		#expect(sLate.totalLateDroppedVideoFrames >= 8)
		#expect(rLate.presentedPTS.last == 5.05)
	}

	@Test func enhancementGuardrailBypassesAboveOnePointFiveXAndResumesAtNormalRate() throws {
		let buffer = try makeSDRPixelBuffer()
		var srConfig = VideoEnhancementConfiguration.disabled
		srConfig.superResolutionMode = .metalFXSpatial
		var fiConfig = VideoEnhancementConfiguration.disabled
		fiConfig.frameInterpolationEnabled = true
		fiConfig.interpolationRate = .doubleRate
		fiConfig.forceFrameInterpolation = true

		#expect(VideoEnhancementGuardrails.commonBypassReason(
			configuration: srConfig, pixelBuffer: buffer, playbackRate: 1.0,
			thermalState: .nominal, memoryPressure: false, lowPowerMode: false
		) == nil)
		#expect(VideoEnhancementGuardrails.commonBypassReason(
			configuration: srConfig, pixelBuffer: buffer, playbackRate: 1.5,
			thermalState: .nominal, memoryPressure: false, lowPowerMode: false
		) == nil)
		#expect(VideoEnhancementGuardrails.commonBypassReason(
			configuration: srConfig, pixelBuffer: buffer, playbackRate: 2.0,
			thermalState: .nominal, memoryPressure: false, lowPowerMode: false
		) == "High playback speed")
		#expect(VideoEnhancementGuardrails.commonBypassReason(
			configuration: fiConfig, pixelBuffer: buffer, playbackRate: 2.0,
			thermalState: .nominal, memoryPressure: false, lowPowerMode: false
		) == "High playback speed")
		#expect(VideoEnhancementBypassDisplay.shortLabel(for: "High playback speed") != String(localized: "Skipped"))
	}
}

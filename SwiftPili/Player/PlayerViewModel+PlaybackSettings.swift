import AVFoundation
import Foundation
import UIKit

/// Reverse decoding uses its own cursor so the forward transport stays paused.
@MainActor
final class ReverseFrameReader {
	private let demux: PathAFMP4Demuxer
	private let decoder = VideoToolboxDecoder()
	private let audioDecoder = AudioToolboxAudioDecoder()
	private var hasAudio = false
	private var request: MediaOpenRequest
	private var opened = false

	init(source: MediaOpenRequest, store: MediaByteRangeStore?) {
		demux = PathAFMP4Demuxer(byteStore: store)
		request = source
		request.startPosition = 0
		request.startupTraceToken = nil
		request.multiConnectionPolicy = nil
		request.readAheadSeconds = nil
	}

	func close() async {
		await decoder.close()
		await audioDecoder.close()
		await demux.close()
	}

	struct Segment: @unchecked Sendable {
		let video: [MediaVideoFrame]
		let audio: AVAudioPCMBuffer?
		let audioTail: AVAudioPCMBuffer?
	}

	func segment(from lower: Double, to upper: Double) async throws -> Segment {
		if !opened {
			try await demux.open(request)
			guard let track = await demux.videoTrackConfiguration() else { throw MediaEngineError.stopped }
			try await decoder.open(format: .codecConfig(codec: track.codec, config: track.config,
				codedDimensions: track.codedDimensions, extensionAtoms: track.extensionAtoms))
			hasAudio = await demux.providesAudioTrack
			if hasAudio {
				do {
					let config = await demux.formatConfig(for: .audio)
					try await audioDecoder.open(codec: demux.codec(for: .audio), formatHint: config.isEmpty ? nil : config)
				} catch {
					PlayerLog.log("[Player] reverse audio decoder open failed: \(error)")
					hasAudio = false
				}
			}
			opened = true
		}
		try Task.checkCancellation()
		// Preroll audio before `lower` so the AAC overlap and resampler are warm at the boundary; otherwise segments pop every second.
		let overlapSeconds = (hasAudio && lower > 0)
			? min(lower, Double(ReversePCM.seamOverlapFrames) / ReversePCM.rate)
			: 0
		let audioLower = lower - overlapSeconds
		let seekTarget = hasAudio ? max(0, audioLower - 0.15) : lower
		try await demux.seek(to: seekTarget)
		await decoder.flush()
		if hasAudio { await audioDecoder.flush() }
		var audio: [MediaAudioFrame] = []
		var audioDone = !hasAudio
		var videoDone = false
		var samples: [Int: MediaVideoFrame] = [:]
		var limit = 12
		// Keep at most one frame per display slot. Reduce the sampling rate for large buffers.
		for _ in 0..<64 {
			try Task.checkCancellation()
			let packets = try await demux.pump(videoBudget: videoDone ? 0 : 0.5, audioBudget: audioDone ? 0 : 0.5)
			if packets.isEmpty { break }
			for packet in packets {
				try Task.checkCancellation()
				if packet.track == .audio {
					guard !audioDone else { continue }
					for frame in try await audioDecoder.decode(packet) {
						if frame.pts < upper + 0.05 && frame.pts + frame.duration > audioLower {
							audio.append(frame)
						}
						if frame.pts + frame.duration >= upper + 0.05 { audioDone = true }
					}
					continue
				}
				guard !videoDone else { continue }
				for frame in try await decoder.decode(packet) where frame.pts.isFinite && frame.pts >= lower && frame.pts < upper {
					if samples.isEmpty {
						let bytes = max(1, CVPixelBufferGetDataSize(frame.pixelBuffer))
						limit = min(12, max(1, 40 * 1024 * 1024 / bytes))
					}
					let slot = Int((frame.pts - lower) * Double(limit))
					samples[slot] = frame
				}
				if packet.pts > upper + 0.25 { videoDone = true }
			}
			if videoDone && audioDone { break }
		}
		let pcm = hasAudio && ((upper - lower) * ReversePCM.rate).rounded() >= 1
			? try ReversePCM.buffer(from: lower, to: upper, frames: audio)
			: nil
		let tail = hasAudio && overlapSeconds > 0 && (overlapSeconds * ReversePCM.rate).rounded() >= 1
			? try ReversePCM.buffer(from: audioLower, to: lower, frames: audio)
			: nil
		return Segment(video: samples.values.sorted { $0.pts > $1.pts }, audio: pcm, audioTail: tail)
	}

	func prefetchBackward(before time: TimeInterval, horizon: TimeInterval = 12) async -> TimeInterval {
		guard opened else { return time }
		return await demux.prefetchBackward(before: time, horizon: horizon)
	}

	func cachedBackwardFloor(before time: TimeInterval) async -> TimeInterval {
		guard opened else { return time }
		return await demux.cachedBackwardFloor(before: time)
	}
}

@MainActor
final class ReversePlaybackDriver {
	private let origin: TimeInterval
	private let started = CACurrentMediaTime()
	private var nextStep: Task<Void, Never>?
	private var backwardPrefetchTask: Task<Void, Never>?
	private var bufferingArmTask: Task<Void, Never>?
	private var audio: ReverseAudioOutput?
	private var muted = false

	init(from origin: TimeInterval) { self.origin = origin }

	func setMuted(_ muted: Bool) {
		self.muted = muted
		audio?.volume = muted ? 0 : 1
	}

	func target(atElapsed elapsed: TimeInterval) -> TimeInterval {
		max(0, origin - max(0, elapsed))
	}

	func schedule(_ step: @escaping @MainActor (TimeInterval) -> Void) {
		nextStep?.cancel()
		let elapsed = CACurrentMediaTime() - started
		let deadline = (floor(elapsed * 12) + 1) / 12
		nextStep = Task { @MainActor [weak self] in
			try? await Task.sleep(for: .seconds(deadline - elapsed))
			guard !Task.isCancelled, let self else { return }
			step(target(atElapsed: CACurrentMediaTime() - started))
		}
	}

	private(set) var previewFailure: String?
	private(set) var displayedTime: Double?
	private(set) var audioScheduledSegments = 0

	func start(reader: ReverseFrameReader,
			   onBufferingChanged: (@MainActor (Bool) -> Void)? = nil,
			   onBufferedFloorChanged: (@MainActor (TimeInterval) -> Void)? = nil,
			   display: @escaping @MainActor (MediaVideoFrame, Bool) async throws -> Void,
			   finished: @escaping @MainActor (Bool) -> Void) {
		nextStep = Task { @MainActor [weak self] in
			var prefetch: Task<ReverseFrameReader.Segment, Error>?
			var isReportingBuffering = false
			@MainActor func armBuffering() {
				self?.bufferingArmTask?.cancel()
				self?.bufferingArmTask = Task { @MainActor [weak self] in
					try? await Task.sleep(for: .milliseconds(150))
					guard !Task.isCancelled, self != nil else { return }
					if !isReportingBuffering {
						isReportingBuffering = true
						onBufferingChanged?(true)
					}
				}
			}
			@MainActor func clearBuffering() {
				self?.bufferingArmTask?.cancel()
				self?.bufferingArmTask = nil
				if isReportingBuffering {
					isReportingBuffering = false
					onBufferingChanged?(false)
				}
			}
			defer {
				clearBuffering()
				self?.audio?.stop()
				self?.audio = nil
				prefetch?.cancel()
				self?.backwardPrefetchTask?.cancel()
				let pending = prefetch
				let backward = self?.backwardPrefetchTask
				self?.backwardPrefetchTask = nil
				Task {
					_ = try? await pending?.value
					_ = await backward?.value
					await reader.close()
				}
			}
			guard let self else { return }
			var upper = origin
			var start: Double?
			var previousTail: AVAudioPCMBuffer?
			var lastPrefetchAnchor: Double?
			do {
				while upper > 0 {
					let lower = max(0, upper - 1)
					armBuffering()
					let segment: ReverseFrameReader.Segment
					if let pending = prefetch {
						prefetch = nil
						segment = try await pending.value
					} else {
						segment = try await reader.segment(from: lower, to: upper)
					}
					try Task.checkCancellation()
					clearBuffering()
					if segment.video.isEmpty && upper > 0.2 { throw MediaEngineError.stopped }

					if lower > 0 {
						let nextLower = max(0, lower - 1)
						prefetch = Task { @MainActor in
							try await reader.segment(from: nextLower, to: lower)
						}
						if lastPrefetchAnchor == nil || (lastPrefetchAnchor ?? 0) - lower >= 2 {
							lastPrefetchAnchor = lower
							self.backwardPrefetchTask?.cancel()
							let anchorLower = lower
							self.backwardPrefetchTask = Task { @MainActor [weak self] in
								let floor = await reader.prefetchBackward(before: anchorLower, horizon: 12)
								guard !Task.isCancelled, self != nil else { return }
								onBufferedFloorChanged?(floor)
							}
						} else {
							let anchorLower = lower
							Task { @MainActor [weak self] in
								let floor = await reader.cachedBackwardFloor(before: anchorLower)
								guard !Task.isCancelled, self != nil else { return }
								onBufferedFloorChanged?(floor)
							}
						}
					} else {
						onBufferedFloorChanged?(0)
					}

					if let pcm = segment.audio {
						if let tail = previousTail {
							ReversePCM.crossfadeHead(of: pcm, withTail: tail)
						} else {
							ReversePCM.applyFadeIn(pcm)
						}
						if lower == 0 {
							ReversePCM.applyFadeOut(pcm)
						}
						previousTail = segment.audioTail
						let output = self.audio ?? {
							let created = ReverseAudioOutput()
							created.volume = self.muted ? 0 : 1
							self.audio = created
							return created
						}()
						do {
							try output.enqueue(pcm)
							audioScheduledSegments += 1
						} catch {
							PlayerLog.log("[Player] reverse audio output failed: \(error)")
							output.stop()
							self.audio = nil
						}
					} else {
						previousTail = nil
					}

					let now = CACurrentMediaTime()
					let anchor = max(start ?? now, now - (origin - upper))
					start = anchor
					for frame in segment.video {
						let delay: Double
						if let elapsed = self.audio?.elapsed {
							delay = (origin - frame.pts) - elapsed
						} else {
							delay = anchor + origin - frame.pts - CACurrentMediaTime()
						}
						if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
						try Task.checkCancellation()
						try await display(frame, displayedTime == nil)
						displayedTime = frame.pts
					}
					upper = lower
				}
				if let elapsed = self.audio?.elapsed {
					let tail = min(0.5, origin - elapsed)
					if tail > 0.01 { try await Task.sleep(for: .seconds(tail)) }
				}
				try Task.checkCancellation()
				finished(true)
			} catch {
				guard !Task.isCancelled else { return }
				previewFailure = String(describing: error)
				PlayerLog.log("[Player] reverse preview failed: \(error)")
				finished(false)
			}
		}
	}

	func cancel() {
		nextStep?.cancel()
		bufferingArmTask?.cancel()
		bufferingArmTask = nil
		backwardPrefetchTask?.cancel()
		backwardPrefetchTask = nil
		audio?.stop()
		audio = nil
	}
}

extension PlayerViewModel {

	func beginHoldFastForward(mount: UUID? = nil) {
		guard reversePlayback == nil, supportsHoldFastForward, isPlaying, !isHoldFastForwarding,
			  !isSeekInFlight, pendingSeekTarget == nil else { return }
		let saved = playbackRate
		guard let target = PlaybackRateOptions.holdTarget(current: saved) else { return }
		setRate(target)
		session.rateHold = .init(previousRate: saved, mount: mount)
	}

	@discardableResult
	func endHoldFastForward(mount: UUID? = nil) -> Bool {
		guard let saved = session.finishRateHold(mount: mount) else { return false }
		setRate(saved)
		return true
	}

	func applyScaleMode() {
		backend.setScaleMode(scaleMode)
	}

	func applyPlaybackContinuationSettings() {
		let configuration = PlayerPlaybackPreferences.playbackContinuationConfiguration
		if usesDemandPresentationContinuity,
		   !configuration.allowsAutomaticPiP,
		   (backend.isPiPActive || backend.hasObservedPiPLease) {
			let epoch = lifecycleRecovery.ensureDemandPresentationEpoch()
			if let fence = makeDemandPresentationFence(epoch: epoch) {
				dispatchDemandPresentation(.forceRetirePiP(
					fence: fence,
					authority: .capabilityRevocation
				))
			}
		}
		let result = backend.applyPlaybackContinuationConfiguration(configuration)
		PlayerLog.log(
			"[PiP] configuration applied backgroundAudio=" +
			"\(configuration.backgroundAudioEnabled ? 1 : 0) pictureInPicture=" +
			"\(configuration.pictureInPictureEnabled ? 1 : 0) " +
			"hostRevision=\(result.hostRevision)"
		)
		if result.requiresRenderAttachment {
			reattachInlineSurface()
			PlayerLog.log(
				"[PiP] continuation setting rebuilt inline host " +
				"revision=\(result.hostRevision) generation=\(playerGeneration)"
			)
		}
		guard configuration.allowsAutomaticPiP else {
			if activeBackendKind == .demandPaced { return }
			if backend.isPiPActive || backend.hasObservedPiPLease {
				PlayerLog.log("[PiP] continuation setting disabled — dismissing PiP")
				backend.stopPiP()
			}
			return
		}
	}

	var canReversePlayback: Bool {
		mode.isSeekable && nativeSeekIsReady && duration.isFinite && duration > 0
			&& !currentPlaybackTerminalState.isTerminal && unavailability == nil
			&& !backend.isPiPActive && !PlayerCastingController.shared.isActiveCasting
			&& !audioSessionInterrupted && !streamRecoveryOwnsWork
			&& backendKind == .demandPaced
	}

	func stopReversePlayback() {
		guard let driver = reversePlayback else { return }
		reversePlayback = nil
		reverseBufferedFloor = nil
		isBuffering = false
		driver.cancel()
		(backend as? DemandPacedPlayerBackend)?.setReverseLoadingActive(false)
		if backend.pendingSeekTarget != nil { backend.pause() }
		noteDanmakuSeekSettled(at: mediaTime)
	}

	private func scheduleReverseStep(_ driver: ReversePlaybackDriver) {
		driver.schedule { [weak self, weak driver] target in
			guard let self, let driver, reversePlayback === driver else { return }
			guard canReversePlayback, PlaybackRateOptions.reverseEnabled() else {
				pause()
				return
			}
			let target = SeekTargetAdmission.admissibleTarget(requested: target, duration: duration,
															   reserve: backend.seekLaunchReserve)
			backend.seek(to: target) { [weak self, weak driver] arrived in
				guard let self, let driver, reversePlayback === driver else { return }
				guard arrived else { pause(); return }
				mediaTime = target
				if target > 0 { scheduleReverseStep(driver) } else { pause() }
			}
		}
	}

	func setRate(_ requested: Float, flushPipeline: Bool = false) {
		guard mode.supportsPlaybackRate, requested.isFinite else { return }
		if requested == -1 {
			guard canReversePlayback, reversePlayback == nil, !isSeekInFlight,
				  pendingSeekTarget == nil, PlaybackRateOptions.reverseEnabled() else { return }
			let start = displayTime
			guard start.isFinite else { return }
			guard authorizeAudioPlayback() else { return }
			session.rateHold = nil
			playbackIntent = .pausedByUser
			suspendPlayback()
			settledSeekDisplaySample = nil
			isBuffering = false
			let startTime = start > 0 ? min(start, duration) : duration
			let driver = ReversePlaybackDriver(from: startTime)
			driver.setMuted(muteAuthority.isMuted)
			reversePlayback = driver
			reverseBufferedFloor = startTime
			nearEndDisplayTime = nil
			if let engine = backend as? DemandPacedPlayerBackend, let reader = engine.makeReverseReader() {
				let generation = engine.runtimeGeneration
				engine.setReverseLoadingActive(true)
				driver.start(
					reader: reader,
					onBufferingChanged: { [weak self, weak driver] buffering in
						guard let self, let driver, reversePlayback === driver else { return }
						if isBuffering != buffering { isBuffering = buffering }
					},
					onBufferedFloorChanged: { [weak self, weak driver] floor in
						guard let self, let driver, reversePlayback === driver else { return }
						reverseBufferedFloor = floor
					},
					display: { [weak self, weak engine, weak driver] frame, first in
						guard let self, let engine, let driver, reversePlayback === driver, backend === engine,
							  engine.runtimeGeneration == generation, canReversePlayback,
							  PlaybackRateOptions.reverseEnabled() else { throw CancellationError() }
						try await engine.displayReverseFrame(frame, first: first)
						guard reversePlayback === driver else { throw CancellationError() }
						mediaTime = frame.pts
					},
					finished: { [weak self, weak driver] reachedStart in
						guard let self, let driver, reversePlayback === driver else { return }
						if !reachedStart, driver.displayedTime == nil, canReversePlayback {
							scheduleReverseStep(driver)
						} else {
							if reachedStart { mediaTime = 0 }
							pause()
						}
					}
				)
				return
			}
			scheduleReverseStep(driver)
			return
		}
		guard requested > 0 else { return }
		let rate = min(PlaybackRateOptions.maximum(), max(PlaybackRateOptions.minimum(), requested))
		let wasReversing = reversePlayback != nil
		let reverseTime = reversePlayback?.displayedTime
		stopReversePlayback()
		session.rateHold = nil
		let changed = playbackRate != rate
		let wall = CFAbsoluteTimeGetCurrent()
		if changed {
			PlayerLog.log(String(
				format: "[Player] setRate %.2f→%.2f flush=%@ wall=%.3f",
				playbackRate, rate,
				flushPipeline ? "y" : "n",
				wall
			))
		}
		playbackRate = rate
		backend.playbackRate = rate
		if let reverseTime {
			resumeAfterReverse(at: reverseTime)
		} else if wasReversing { play() }
		syncDanmakuTransport()
		pushNowPlayingPlayback(edge: .rateChanged)

		if reverseTime == nil, flushPipeline, changed, backend.isReadyToPlay,
		   !isSeekInFlight, pendingSeekTarget == nil {
			seek(to: resumeTargetTime)
		}
	}

	func resumeAfterReverse(at time: Double) {
		playbackIntent = .playing
		seek(to: time) { [weak self] outcome in
			guard let self, case .arrived = outcome, playbackIntent == .playing,
				  reversePlayback == nil else { return }
			play()
		}
	}

	func switchAudioQuality(_ tier: AudioQualityTier) async {
		guard mode.usesOnlineVODServices else {
			PlayerLog.log("[Player] audio quality switch ignored for offline/local playback")
			return
		}
		guard tier != playingAudioTier else { return }
		retireCDNSwitchForNewIntent()
		let savedTime = resumeTargetTime
		audioTierOverride = tier
		let reloadOwnerLease = currentOwnerLease

		if let aid = currentAid, let cid = currentCid {
			resumeAtTime = savedTime > 2 ? savedTime : nil
			await loadVOD(
				aid: aid,
				cid: cid,
				quality: currentQuality,
				source: currentSource,
				preservePlayState: true,
				ownerLease: reloadOwnerLease
			)
		}
	}

	func switchQuality(_ quality: Int) async {
		guard mode.usesOnlineVODServices else {
			PlayerLog.log("[Player] quality switch ignored for offline/local playback")
			return
		}
		retireCDNSwitchForNewIntent()
		let savedTime = resumeTargetTime
		currentQuality = quality
		let reloadOwnerLease = currentOwnerLease

		if let aid = currentAid, let cid = currentCid {
			resumeAtTime = savedTime > 2 ? savedTime : nil
			await loadVOD(
				aid: aid,
				cid: cid,
				quality: quality,
				source: currentSource,
				preservePlayState: true,
				ownerLease: reloadOwnerLease
			)
		}
	}

	static func qualityLabel(for code: Int) -> String {
		qualityMap[code] ?? "\(code)"
	}
}

extension PlayerViewModel {

	func autoSkipIfNeeded(at time: TimeInterval) {
		guard mode.usesOnlineVODServices, !skipSegments.isEmpty, PlayerPlaybackPreferences.animeSkipIntroOutro,
			  pendingSeekTarget == nil,
			  CACurrentMediaTime() - lastAutoSkipAt > 2.0,
			  let seg = skipSegments.first(where: {
				  time >= $0.start && time < $0.end - 1.5
					  && !autoSkippedSegmentKeys.contains("\($0.label)@\($0.start)")
			  })
		else { return }
		lastAutoSkipAt = CACurrentMediaTime()
		autoSkippedSegmentKeys.insert("\(seg.label)@\(seg.start)")
		PlayerLog.log("[Player] auto-skip \(seg.label) (\(Int(seg.start))s → \(Int(seg.end))s)")
		showNotice(seg.label == "OP" ? String(localized: "Skipped intro") : String(localized: "Skipped outro"))
		Task { @MainActor [weak self] in
			self?.seek(to: seg.end)
		}
	}

	var sponsorBlockPlayback: SponsorBlockSource.Playback? {
		guard mode == .vod, currentSource == .ugc, let owner = currentOwnerLease,
			  let currentBvid, let currentCid else { return nil }
		return .init(owner: owner, videoID: currentBvid, cid: currentCid)
	}

	var sponsorBlockSource: SponsorBlockSource? {
		guard let selection = SponsorBlockManager.shared.contributionSource,
			  selection.playback == sponsorBlockPlayback else { return nil }
		return selection
	}

	private func setSponsorAudioMuted(_ muted: Bool) {
		setMute(.sponsorSegment, muted)
	}

	func autoSkipSponsorIfNeeded(at time: TimeInterval) {
		guard mode.usesOnlineVODServices, pendingSeekTarget == nil else { return }
		let manager = SponsorBlockManager.shared
		guard sponsorBlockSource != nil else {
			if sponsorManualCandidate != nil { sponsorManualCandidate = nil }
			if sponsorMutedUUID != nil {
				sponsorMutedUUID = nil
				setSponsorAudioMuted(false)
			}
			return
		}

		let manual = manager.manualSegment(at: time)
		if manual != sponsorManualCandidate {
			sponsorManualCandidate = manual
		}

		if let muteSeg = manager.muteSegment(at: time) {
			if sponsorMutedUUID != muteSeg.uuid {
				sponsorMutedUUID = muteSeg.uuid
				setSponsorAudioMuted(true)
				if !sponsorSkippedUUIDs.contains(muteSeg.uuid) {
					sponsorSkippedUUIDs.insert(muteSeg.uuid)
					manager.recordMute(uuid: muteSeg.uuid)
					PlayerLog.log("[SponsorBlock] mute \(muteSeg.category.apiValue) (\(Int(muteSeg.start))s → \(Int(muteSeg.end))s)")
					if manager.showSkipNotice {
						showNotice(String(format: String(localized: "Muted %@"), muteSeg.category.displayName))
					}
				}
			}
		} else if sponsorMutedUUID != nil {
			sponsorMutedUUID = nil
			setSponsorAudioMuted(false)
		}

		guard CACurrentMediaTime() - lastSponsorSkipAt > 1.0 else { return }
		guard let seg = manager.autoSkipSegment(at: time, excluding: sponsorSkippedUUIDs) else { return }
		lastSponsorSkipAt = CACurrentMediaTime()
		let skipLoadGen = loadGeneration
		Task { @MainActor [weak self] in
			guard let self, self.loadGeneration == skipLoadGen, self.pendingSeekTarget == nil,
				  self.sponsorBlockSource == seg.source else { return }
			self.sponsorSkippedUUIDs.insert(seg.uuid)
			manager.recordSkip(seconds: seg.duration, uuid: seg.uuid)
			PlayerLog.log(
				"[SponsorBlock] auto-skip \(seg.category.apiValue) (\(Int(seg.start))s → \(Int(seg.end))s)"
			)
			if manager.showSkipNotice {
				self.showInteractiveNotice(
					text: String(format: String(localized: "Skipped %@"), seg.category.displayName),
					actionTitle: String(localized: "Undo"),
					duration: 5.0
				) { [weak self] in
					guard let self, self.loadGeneration == skipLoadGen,
						  self.sponsorBlockSource == seg.source else { return }
					manager.revertSkip(seconds: seg.duration)
					self.seek(to: seg.start)
				}
			}
			self.seek(to: seg.end)
		}
	}

	func skipSponsorSegment(_ seg: SponsorSegment) {
		guard sponsorBlockSource == seg.source else { return }
		sponsorSkippedUUIDs.insert(seg.uuid)
		sponsorManualCandidate = nil
		SponsorBlockManager.shared.recordSkip(seconds: seg.duration, uuid: seg.uuid)
		seek(to: seg.end)
	}
}

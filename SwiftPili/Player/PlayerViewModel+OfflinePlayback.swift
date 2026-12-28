import AVFoundation
import Foundation
import QuartzCore
import SwiftData
import UIKit

extension PlayerViewModel {

	@discardableResult
	func playOffline(
		videoURL: URL,
		audioURL: URL?,
		aid: Int,
		cid: Int,
		quality: Int,
		codecs: String,
		durationSeconds: Int,
		title: String,
		artist: String,
		cover: String?,
		resumeAt: TimeInterval?,
		aspectRatioHint: CGFloat? = nil,
		owner: String
	) -> PlayerOwnerLease? {
		let asset = OfflinePlaybackAsset(
			videoURL: videoURL,
			audioURL: audioURL,
			aid: aid,
			cid: cid,
			quality: quality,
			codecs: codecs,
			durationSeconds: durationSeconds,
			title: title,
			artist: artist,
			cover: cover
		)
		guard OfflinePlaybackAssetValidator.allows(
			videoURL: asset.videoURL,
			audioURL: asset.audioURL
		) else {
			markTerminalNoReachableStreamFailure()
			return nil
		}

		let lease = claimOwnerLease(owner: owner)
		guard ownerKey == owner else { return nil }

		if mode != .offline || offlineAsset != asset || currentURL == nil {
			let effectiveResumeAt: TimeInterval = PlayerPlaybackPreferences.resumePlayback ? (resumeAt ?? 0) : 0
			startOfflinePlayback(
				asset,
				at: effectiveResumeAt,
				preservePlayState: false,
				aspectRatioHint: aspectRatioHint,
				isHistoryResume: PlayerPlaybackPreferences.resumePlayback
			)
		} else {
			presentationResetPendingForOwnerChange = false
			applyAspectRatioHint(aspectRatioHint)
			ensureOfflineSidecarsLoaded(for: asset)
			if stats.decoderType.isEmpty {
				prepareOfflineDecoderLabel(for: asset)
			}
		}
		return lease
	}

	@discardableResult
	func playOffline(
		videoURL: URL,
		audioURL: URL?,
		aid: Int,
		cid: Int,
		quality: Int,
		codecs: String,
		durationSeconds: Int,
		title: String,
		artist: String,
		cover: String?,
		resumeAt: TimeInterval?,
		aspectRatioHint: CGFloat? = nil,
		explicitReturn: OfflinePlaybackPoint? = nil,
		lease: PlayerOwnerLease
	) -> Bool {
		let asset = OfflinePlaybackAsset(
			videoURL: videoURL,
			audioURL: audioURL,
			aid: aid,
			cid: cid,
			quality: quality,
			codecs: codecs,
			durationSeconds: durationSeconds,
			title: title,
			artist: artist,
			cover: cover
		)
		guard OfflinePlaybackAssetValidator.allows(
			videoURL: asset.videoURL,
			audioURL: asset.audioURL
		), isCurrentOwner(lease) else {
			return false
		}
		if explicitReturn == nil, consumeMiniPlayerReturnIfLiveOffline(asset: asset, ownerLease: lease) {
			applyAspectRatioHint(aspectRatioHint)
			ensureOfflineSidecarsLoaded(for: asset)
			if stats.decoderType.isEmpty {
				prepareOfflineDecoderLabel(for: asset)
			}
			return isCurrentOwner(lease)
		}
		let effectiveResumeAt: TimeInterval = PlayerPlaybackPreferences.resumePlayback ? (resumeAt ?? 0) : 0
		startOfflinePlayback(
			asset,
			at: explicitReturn?.position ?? effectiveResumeAt,
			preservePlayState: false,
			aspectRatioHint: aspectRatioHint,
			isHistoryResume: explicitReturn == nil && PlayerPlaybackPreferences.resumePlayback,
			explicitPlaying: explicitReturn?.playing
		)
		if explicitReturn?.onlineFailed == true, isCurrentOwner(lease) {
			showNotice(OfflinePlaybackPoint.failureMessage)
		}
		return isCurrentOwner(lease)
	}

	func startOfflinePlayback(
		_ asset: OfflinePlaybackAsset,
		at requestedPosition: TimeInterval,
		preservePlayState: Bool,
		aspectRatioHint: CGFloat? = nil,
		mediaResetID: UUID? = nil,
		isHistoryResume: Bool = false,
		explicitPlaying: Bool? = nil
	) {
		if let mediaResetID,
		   !mediaResetRecovery.accepts(mediaResetID, owner: currentOwnerLease) { return }
		guard OfflinePlaybackAssetValidator.allows(
			videoURL: asset.videoURL,
			audioURL: asset.audioURL
		) else {
			markTerminalNoReachableStreamFailure()
			return
		}
		retireStartupTraceBeforeNonVODLoad(.offline)
		let startAt = OfflinePlaybackRecoveryPolicy.request(
			for: asset,
			position: requestedPosition
		).position
		let sameContent = mode == .offline && offlineAsset == asset
		let initialAspectHint = DetailPlayerGeometry.normalizedAspect(aspectRatioHint)
		let retainedAspectRatio = sameContent ? videoAspectRatio : nil
		let teardownReason = PlayerReloadPresentationPolicy.reason(
			targetMode: .offline,
			currentMode: mode,
			sameContent: sameContent,
			newOwner: presentationResetPendingForOwnerChange
		)
		playbackTerminalState = .active
		if !sameContent {
			nowPlayingMeta = nil
			portraitPureViewEnabled = false
			if portraitFullscreenContext?.ownerLease != currentOwnerLease {
				portraitFullscreenContext = nil
			}
		}
		let previousOfflineAsset = offlineAsset
		if let previousOfflineAsset, previousOfflineAsset != asset {
			unregisterOfflineDanmakuDirectory(for: previousOfflineAsset)
		}
		let fallbackContentKey = Self.offlineDecodeFallbackContentKey(asset: asset)
		if !sameContent || session.decodeFallback.contentKey != fallbackContentKey {
			session.decodeFallback = PlayerDecodeFallbackState(contentKey: fallbackContentKey)
		}
		stop(reason: teardownReason, mediaResetID: mediaResetID)
		presentationResetPendingForOwnerChange = false
		restorePreferredBackendForLoad("offline load")
		resetMultiConnectionDisplay()
		loadGeneration += 1
		if let mediaResetID { mediaResetRecovery.bind(mediaResetID, loadGeneration: loadGeneration) }
		mode = .offline
		armDurableResumeTarget(nil, source: "offline-load")
		offlineAsset = asset
		ensureOfflineSidecarsLoaded(for: asset)
		currentAid = asset.aid
		currentCid = asset.cid
		currentBvid = nil
		currentSource = .ugc
		currentRoomID = nil
		currentQuality = asset.quality
		currentVideoIsAV1 = VideoCodecPreference.av1.matches(asset.codecs)
		videoAspectRatio = sameContent ? (retainedAspectRatio ?? initialAspectHint) : initialAspectHint
		if !sameContent {
			isPortraitContent = DeviceCapability.usesCompactPortraitVideoFraming
				&& DetailPlayerGeometry.isPortraitAspect(initialAspectHint, fallback: false)
		} else if let initialAspectHint, !portraitPropagation.hasValidVideoGeometry {
			isPortraitContent = DeviceCapability.usesCompactPortraitVideoFraming
				&& DetailPlayerGeometry.isPortraitAspect(initialAspectHint, fallback: isPortraitContent)
		}
		portraitPropagation = PlayerPortraitPropagationState(
			mode: .offline,
			apiHint: nil,
			initialIsPortrait: isPortraitContent
		)
		inlineCondensed = false
		portraitCondenseLocked = false
		if !preservePlayState {
			playbackIntent = explicitPlaying == false ? .pausedByUser : .playing
		}
		error = nil
		unavailability = nil
		availableQualities = []
		availableCodecs = []
		availableAudioTiers = []
		playingAudioTier = nil
		skipSegments = []
		streamNominalBitrate = 0
		duration = TimeInterval(asset.durationSeconds)
		stats.codec = asset.codecs
		prepareOfflineDecoderLabel(for: asset)
		stats.quality = asset.quality
		stats.qualityDesc = Self.qualityMap[asset.quality] ?? "\(asset.quality)"
		stats.hasSeparateAudio = asset.audioURL != nil
		stats.videoURL = ""
		stats.videoHost = ""
		stats.audioHost = ""
		stats.cdnSetting = ""
		stats.networkSpeed = 0
		let shouldSeek = startAt > 2 || (explicitPlaying != nil && startAt > 0)
		if shouldSeek {
			resumeAtTime = startAt
			resumeIsFromHistory = isHistoryResume
			mediaTime = startAt
		}
		if isHistoryResume,
		   mediaResetID == nil,
		   !preservePlayState,
		   PlayerPlaybackPreferences.resumePlayback,
		   startAt > 5 {
			pendingHistoryResumeNotice = PendingHistoryResumeNotice(
				resumedSeconds: startAt,
				partNumber: nil
			)
			pendingPartLocationNotice = nil
		}
		if let lease = currentOwnerLease {
			setAmbientCoverURL(asset.cover, ownerLease: lease)
		}
		setNowPlaying(title: asset.title, artist: asset.artist, cover: asset.cover)
		playURL(
			asset.videoURL,
			audioURL: asset.audioURL,
			startAt: shouldSeek ? startAt : 0
		)
		startOfflineProgressPersistence()
		if playbackQueue != nil {
			syncPlaybackQueueCallbacks()
		}
		PlayerLog.log(
			"[Player] offline asset opened qn=\(asset.quality) split=\(asset.audioURL == nil ? 0 : 1)"
		)
	}

	// MARK: - Autonomous Offline Queue Playback

	func storedOfflineResumePosition(downloadID: String, aid: Int, cid: Int) -> TimeInterval {
		guard PlayerPlaybackPreferences.resumePlayback,
			  let context = OfflineProgressStore.shared.container?.mainContext else {
			return 0
		}
		if !downloadID.isEmpty {
			let targetID = downloadID
			var descriptor = FetchDescriptor<DownloadedVideo>(
				predicate: #Predicate { $0.id == targetID }
			)
			descriptor.fetchLimit = 1
			if let row = try? context.fetch(descriptor).first {
				return TimeInterval(row.playbackResumeSeconds)
			}
		}
		if aid > 0 && cid > 0 {
			let targetAid = aid
			let targetCid = cid
			var descriptor = FetchDescriptor<DownloadedVideo>(
				predicate: #Predicate { $0.aid == targetAid && $0.cid == targetCid }
			)
			descriptor.fetchLimit = 1
			if let row = try? context.fetch(descriptor).first {
				return TimeInterval(row.playbackResumeSeconds)
			}
		}
		return 0
	}

	func playOfflineFromQueueItem(
		_ item: PlaybackQueueItem,
		payload: OfflinePlaybackQueuePayload
	) {
		guard let ownerLease = currentOwnerLease else { return }
		let wasAutonomous = isAutonomousQueueAdvanceInFlight
		isAutonomousQueueAdvanceInFlight = true
		defer { isAutonomousQueueAdvanceInFlight = wasAutonomous }

		let resumeAt = storedOfflineResumePosition(
			downloadID: payload.downloadID,
			aid: item.aid,
			cid: item.cid
		)
		let folderURL = payload.videoURL.deletingLastPathComponent()
		// The queue can predate a metadata backfill. Resolve the current local file on each handoff.
		let localCover = OfflineDetailSnapshot.coverURL(in: folderURL)?.absoluteString
		let asset = OfflinePlaybackAsset(
			videoURL: payload.videoURL,
			audioURL: payload.audioURL,
			aid: item.aid,
			cid: item.cid,
			quality: payload.quality,
			codecs: payload.codecs,
			durationSeconds: payload.durationSeconds,
			title: item.title,
			artist: item.artist,
			cover: localCover
		)
		syncOfflineDanmakuRegistration(for: asset, folderURL: folderURL)
		let opened = playOffline(
			videoURL: payload.videoURL,
			audioURL: payload.audioURL,
			aid: item.aid,
			cid: item.cid,
			quality: payload.quality,
			codecs: payload.codecs,
			durationSeconds: payload.durationSeconds,
			title: item.title,
			artist: item.artist,
			cover: localCover,
			resumeAt: resumeAt > 0 ? resumeAt : nil,
			aspectRatioHint: item.aspectRatioHint,
			lease: ownerLease
		)
		guard opened else {
			unregisterOfflineDanmakuDirectory(for: asset)
			markTerminalNoReachableStreamFailure()
			syncPlaybackQueueCallbacks()
			PlayerLog.log("[Queue] offline item unavailable downloadID=\(payload.downloadID)")
			return
		}
		let updatedContext = OfflinePlaybackQueuePolicy.pagingContext(
			forQueue: playbackQueue,
			activeItem: item,
			payload: payload,
			fallbackRoute: miniPlayer.activeSession?.originRoute
		)
		let updatedPortrait = item.isPortraitHint.map {
			DeviceCapability.usesCompactPortraitVideoFraming && $0
		} ?? isPortraitContent
		InAppMiniPlayerState.shared.updateActiveSession(
			matching: ownerLease,
			title: item.title,
			coverURL: localCover,
			originRoute: .offlinePager(updatedContext, zoom: .none),
			originScreenRoute: .offline(updatedContext),
			isPortrait: updatedPortrait
		)
		syncPlaybackQueueCallbacks()
		PlayerLog.log(
			"[Queue] offline item started downloadID=\(payload.downloadID) " +
			"resume=\(Int(resumeAt))s"
		)
	}

	private func prepareOfflineDecoderLabel(for asset: OfflinePlaybackAsset) {
		offlineDecoderLabelTask?.cancel()
		let requestID = UUID()
		offlineDecoderLabelRequestID = requestID
		let generation = loadGeneration
		let ownerLease = currentOwnerLease
		let codecs = asset.codecs
		stats.decoderType = ""
		offlineDecoderLabelTask = Task { [weak self] in
			let hardwareCapabilities = await VideoHardwareCapabilities.snapshot()
			guard let self else { return }
			defer {
				if self.offlineDecoderLabelRequestID == requestID {
					self.offlineDecoderLabelTask = nil
					self.offlineDecoderLabelRequestID = nil
				}
			}
			guard !Task.isCancelled,
				  self.offlineDecoderLabelRequestID == requestID,
				  self.loadGeneration == generation,
				  self.currentOwnerLease == ownerLease,
				  self.mode == .offline,
				  self.offlineAsset == asset,
				  self.stats.codec == codecs else { return }
			self.stats.decoderType = self.decoderLabel(
				codecs: codecs,
				hardwareSupported: hardwareCapabilities.supports(codecs: codecs)
			)
		}
	}

	// MARK: - Offline Sidecars (Danmaku & CC Subtitles)

	func syncOfflineDanmakuRegistration(for asset: OfflinePlaybackAsset, folderURL: URL) {
		if OfflineDanmakuSidecar.hasDanmaku(in: folderURL) {
			DanmakuSegmentStore.registerOfflineDirectory(folderURL, forOID: asset.cid)
		} else {
			DanmakuSegmentStore.unregisterOfflineDirectory(forOID: asset.cid, matching: folderURL)
		}
	}

	func unregisterOfflineDanmakuDirectory(for asset: OfflinePlaybackAsset?) {
		guard let asset else { return }
		let folderURL = asset.videoURL.deletingLastPathComponent()
		DanmakuSegmentStore.unregisterOfflineDirectory(forOID: asset.cid, matching: folderURL)
	}

	func ensureOfflineSidecarsLoaded(for asset: OfflinePlaybackAsset) {
		let folderURL = asset.videoURL.deletingLastPathComponent()
		syncOfflineDanmakuRegistration(for: asset, folderURL: folderURL)
		loadOfflineChapters(
			from: folderURL,
			asset: asset,
			generation: loadGeneration,
			ownerLease: currentOwnerLease
		)
		if availableSubtitles.isEmpty {
			loadOfflineSubtitles(
				from: folderURL,
				asset: asset,
				generation: loadGeneration,
				ownerLease: currentOwnerLease
			)
		}
	}

	func loadOfflineChapters(
		from folderURL: URL,
		asset: OfflinePlaybackAsset,
		generation: Int,
		ownerLease: PlayerOwnerLease?
	) {
		Task { [weak self] in
			let chapters = await Task.detached(priority: .userInitiated) {
				OfflineChapterSidecar.loadChapters(in: folderURL)
			}.value
			guard let self,
				  !Task.isCancelled,
				  self.loadGeneration == generation,
				  self.mode == .offline,
				  self.offlineAsset == asset,
				  self.currentOwnerLease == ownerLease else { return }
			PlayerChapterStore.shared.recordOffline(chapters, folderURL: folderURL)
		}
	}

	@discardableResult
	func mountOfflineSubtitles(from folderURL: URL) -> [PlayerV2Info.SubtitleBox.SubtitleItem] {
		let items = OfflineSubtitleSidecar.loadSubtitleItems(in: folderURL)
		availableSubtitles = items
		if !items.isEmpty {
			let labels = items.map { $0.lanDoc ?? $0.lan ?? "?" }.joined(separator: ", ")
			PlayerLog.log("[Player] offline CC subtitles mounted: \(labels)")
		}
		return items
	}

	func loadOfflineSubtitles(
		from folderURL: URL,
		asset: OfflinePlaybackAsset,
		generation: Int,
		ownerLease: PlayerOwnerLease?
	) {
		Task { [weak self] in
			let items = await Task.detached(priority: .userInitiated) {
				OfflineSubtitleSidecar.loadSubtitleItems(in: folderURL)
			}.value
			guard let self,
				  !Task.isCancelled,
				  self.loadGeneration == generation,
				  self.mode == .offline,
				  self.offlineAsset == asset,
				  ownerLease.map({ self.isCurrentOwner($0) }) ?? true else { return }
			self.availableSubtitles = items
			if !items.isEmpty {
				let labels = items.map { $0.lanDoc ?? $0.lan ?? "?" }.joined(separator: ", ")
				PlayerLog.log("[Player] offline CC subtitles loaded: \(labels)")
			}
			await self.applyPersistedSubtitlePreferences(
				for: items,
				expectedGeneration: generation,
				ownerLease: ownerLease
			)
		}
	}
}

private final class OfflineDanmakuPreferenceObserver: @unchecked Sendable {
	private let lock = NSLock()
	private let center: NotificationCenter
	private var tokens: [NSObjectProtocol] = []
	nonisolated(unsafe) weak var host: OfflineDanmakuHostView?

	init(center: NotificationCenter = .default) {
		self.center = center
	}

	func install() {
		let names: [Notification.Name] = [
			UserDefaults.didChangeNotification,
			.danmakuPreferencesCommit,
		]
		let installed = names.map { name in
			center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
				if name == UserDefaults.didChangeNotification,
				   note.object as? UserDefaults !== UserDefaults.standard {
					return
				}
				MainActor.assumeIsolated {
					self?.host?.applyRenderPreferenceChange()
				}
			}
		}
		lock.lock()
		tokens = installed
		lock.unlock()
	}

	func invalidate() {
		lock.lock()
		let installed = tokens
		tokens = []
		lock.unlock()
		for token in installed {
			center.removeObserver(token)
		}
	}

	deinit {
		invalidate()
	}
}

@MainActor
final class OfflineDanmakuHostView: UIView {
	private struct SyncSnapshot: Equatable {
		let bounds: CGRect
		let picture: CGRect?
		let scaleMode: VideoScaleMode
		let presentation: DanmakuPresentation
		let preferences: DanmakuRenderPreferences
	}

	struct PlaybackSnapshot {
		var mediaTime: TimeInterval = 0
		var duration: TimeInterval = 0
		var rate: Float = 1
		var isPlaying = false
		var isBuffering = false
		var isSeekInFlight = false
		var playbackEnded = false
	}

	private let controller = DanmakuRenderController()
	private let store = DanmakuSegmentStore(isOfflineOnly: true)
	private var activeAid: Int = 0
	private var activeCid: Int?
	private var activeFolderURL: URL?
	private var scaleMode: VideoScaleMode = .fit
	private var resolution = ""
	private var isPortraitContent = false
	private(set) var picture: CGRect = .zero
	private var isFullscreen = false
	private var appliedPreferences = DanmakuRenderPreferences.load()
	private var lastSync: SyncSnapshot?
	private var timing: DanmakuClockSync.LayerTiming?
	private var admittedUntil: TimeInterval = 0
	private var admittedIDs: [String: TimeInterval] = [:]
	private var lastSampledMediaTime: TimeInterval = 0
	private var realignPending = true
	private var playback = PlaybackSnapshot()
	nonisolated(unsafe) private var preferenceObserver: OfflineDanmakuPreferenceObserver?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.addSublayer(controller.container)
		store.onSegmentsLoaded = { [weak self] in
			self?.handleSegmentsLoaded()
		}
		store.onMetadataChanged = { [weak self] in
			self?.handleMetadataChanged()
		}
		let observer = OfflineDanmakuPreferenceObserver()
		preferenceObserver = observer
		observer.host = self
		observer.install()
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	deinit {
		preferenceObserver?.invalidate()
		preferenceObserver = nil
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window != nil {
			DanmakuTapCoordinator.shared.attachRenderer(controller)
		} else {
			DanmakuTapCoordinator.shared.detachRenderer(controller)
		}
		syncDisplayScale()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		syncDisplayScale()
		syncBounds()
	}

	func configure(
		aid: Int,
		cid: Int,
		folderURL: URL,
		scaleMode: VideoScaleMode,
		resolution: String,
		isPortraitContent: Bool,
		isFullscreen: Bool
	) {
		activeAid = aid
		if activeCid != cid
			|| activeFolderURL?.standardizedFileURL != folderURL.standardizedFileURL {
			activeCid = cid
			activeFolderURL = folderURL
			store.offlineDirectoryURL = folderURL
			store.isOfflineOnly = true
			store.reset(oid: cid)
			admittedUntil = 0
			admittedIDs.removeAll()
			timing = nil
			realignPending = true
			lastSync = nil
			controller.teardown()
		}
		self.scaleMode = scaleMode
		self.resolution = resolution
		self.isPortraitContent = isPortraitContent
		self.isFullscreen = isFullscreen
		syncBounds()
	}

	func syncPlayback(_ snapshot: PlaybackSnapshot) {
		playback = snapshot
		playback.mediaTime = snapshot.mediaTime.isFinite ? max(0, snapshot.mediaTime) : 0
		playback.duration = snapshot.duration.isFinite ? max(0, snapshot.duration) : 0
		pumpClock()
	}

	func teardown() {
		DanmakuTapCoordinator.shared.detachRenderer(controller)
		store.suspend()
		admittedIDs.removeAll()
		timing = nil
		realignPending = true
		controller.teardown()
	}

	private func syncDisplayScale() {
		let scale = window?.windowScene?.screen.scale
			?? (traitCollection.displayScale > 0 ? traitCollection.displayScale : 0)
		if scale > 0 {
			controller.setDisplayScale(scale)
		}
	}

	private func syncBounds() {
		picture = PlayerDanmakuPicture.rect(
			in: bounds.size, scaleMode: scaleMode, resolution: resolution, isPortraitContent: isPortraitContent
		)
		let presentation = DanmakuHostView.presentation(
			forViewportHeight: bounds.height,
			isFullscreen: isFullscreen
		)
		let preferences = DanmakuRenderPreferences.load()
		let snapshot = SyncSnapshot(
			bounds: bounds,
			picture: picture,
			scaleMode: scaleMode,
			presentation: presentation,
			preferences: preferences
		)
		guard snapshot != lastSync else { return }
		lastSync = snapshot
		appliedPreferences = preferences
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if controller.container.frame != bounds {
			controller.container.frame = bounds
		}
		controller.setContainerOpacity(preferences.opacity)
		CATransaction.commit()
		if controller.resize(
			viewport: bounds.size,
			picture: picture,
			presentation: presentation,
			preferences: preferences,
			maskFit: scaleMode
		) {
			realignPending = true
			admittedIDs.removeAll()
			pumpClock()
		}
	}

	fileprivate func applyRenderPreferenceChange() {
		let preferences = DanmakuRenderPreferences.load()
		guard preferences != appliedPreferences else { return }
		let layout = preferences.layoutChanged(from: appliedPreferences)
		appliedPreferences = preferences
		lastSync = nil
		controller.setContainerOpacity(preferences.opacity)
		if layout {
			controller.retargetLayout(preferences: preferences)
		}
		syncBounds()
		pumpClock()
	}

	private func handleSegmentsLoaded() {
		guard !store.isServerClosed else { return }
		if let cid = activeCid, playback.duration > 0 {
			PlayerHighEnergyStore.shared.ingestDanmakuSegments(
				store.segments,
				aid: activeAid,
				cid: cid,
				duration: playback.duration
			)
		}
		let lookback = Self.visibleLookback()
		admittedUntil = playback.mediaTime - lookback
		pumpClock()
	}

	private func handleMetadataChanged() {
		if store.isServerClosed {
			controller.teardown()
			admittedIDs.removeAll()
			timing = nil
			return
		}
		realignPending = true
		pumpClock()
	}

	private func pumpClock() {
		guard activeCid != nil, !store.isServerClosed else { return }
		guard bounds.width > 0, bounds.height > 0 else { return }

		let mediaTime = playback.mediaTime
		let lookback = Self.visibleLookback()
		if realignPending
			|| mediaTime + 1 < admittedUntil
			|| abs(mediaTime - lastSampledMediaTime) > 2.5 {
			realignPending = false
			admittedUntil = mediaTime - lookback
			admittedIDs.removeAll()
			timing = nil
			controller.seeked(to: mediaTime)
		}
		lastSampledMediaTime = mediaTime

		store.advance(to: mediaTime, duration: playback.duration)
		controller.reclaimFinished(at: mediaTime)

		let from = admittedUntil
		let end = store.admitCursor(from: from, to: mediaTime)
		let bullets = store.elements(from: from, to: end)
		admitUnique(bullets, at: mediaTime, lookback: lookback)
		admittedUntil = end

		syncTransport(at: mediaTime)
	}

	private func admitUnique(
		_ items: [DanmakuElem],
		at mediaTime: TimeInterval,
		lookback: TimeInterval
	) {
		let oldestVisible = mediaTime - lookback
		admittedIDs = admittedIDs.filter { $0.value >= oldestVisible }
		let unique = items.filter { item in
			guard let key = item.identityKey else { return true }
			if admittedIDs[key] != nil { return false }
			admittedIDs[key] = item.progress
			return true
		}
		if !unique.isEmpty {
			controller.admit(unique, laneHeight: 28)
		}
	}

	private func syncTransport(at mediaTime: TimeInterval) {
		let host = CACurrentMediaTime()
		let effectiveRate = playback.rate.isFinite && playback.rate > 0 ? Double(playback.rate) : 0
		let transportPlaying = playback.isPlaying
			&& !playback.isBuffering
			&& !playback.isSeekInFlight
			&& !playback.playbackEnded
			&& effectiveRate > 0
		if let applied = timing {
			let expectedSpeed = transportPlaying ? effectiveRate : 0
			if applied.speed == expectedSpeed,
			   !DanmakuClockSync.needsResync(under: applied, mediaTime: mediaTime, atHostTime: host) {
				return
			}
		}
		let next = DanmakuClockSync.transitionTiming(
			previous: timing,
			mediaTime: mediaTime,
			rate: effectiveRate,
			isPlaying: transportPlaying,
			hostTime: host
		)
		guard next != timing else { return }
		let anchorTime = DanmakuClockSync.localTime(under: next, atHostTime: host)
		controller.applyTiming(next, mediaTime: anchorTime)
		timing = next
	}

	private static func visibleLookback() -> TimeInterval {
		let fixedLifetime = DanmakuTrackLayout.Metrics(width: 1, laneCount: 1).fixedLifetime
		let scrollLifetime = DanmakuRenderPreferences.load().scrollLifetime
		return max(scrollLifetime, fixedLifetime, PlayerViewModel.danmakuMode7LifetimeCeiling)
	}
}

struct OfflinePlaybackAsset: Equatable {
	let videoURL: URL
	let audioURL: URL?
	let aid: Int
	let cid: Int
	let quality: Int
	let codecs: String
	let durationSeconds: Int
	let title: String
	let artist: String
	let cover: String?
}

struct OfflinePlaybackRecoveryRequest: Equatable {
	let asset: OfflinePlaybackAsset
	let position: TimeInterval
}

enum OfflinePlaybackRecoveryPolicy {
	static func request(
		for asset: OfflinePlaybackAsset,
		position: TimeInterval
	) -> OfflinePlaybackRecoveryRequest {
		let finitePosition = position.isFinite ? position : 0
		let upperBound = max(0, TimeInterval(asset.durationSeconds))
		return OfflinePlaybackRecoveryRequest(
			asset: asset,
			position: min(max(0, finitePosition), upperBound)
		)
	}
}

enum OfflineResumePolicy {
	static let completedPosition = -1

	/// Keep the observed watch time even when the next playback should start at zero.
	static func historyPosition(position: TimeInterval, ended: Bool) -> Int {
		if ended { return completedPosition }
		guard position > 5, let second = Int(exactly: position.rounded(.down)) else { return 0 }
		return second
	}

	static func storedPosition(position: TimeInterval, durationSeconds: Int) -> Int {
		guard case .resume = ServerResumeLookup.classify(seconds: position, duration: TimeInterval(durationSeconds)) else {
			return 0
		}
		return historyPosition(position: position, ended: false)
	}
}

enum OfflinePlaybackAssetValidator {
	static func allows(videoURL: URL, audioURL: URL?) -> Bool {
		allowsFile(videoURL) && (audioURL == nil || allowsFile(audioURL!))
	}

	private static func allowsFile(_ url: URL) -> Bool {
		guard url.isFileURL,
			  let values = try? url.resourceValues(forKeys: [
				  .isRegularFileKey, .fileSizeKey
			  ]),
			  values.isRegularFile == true,
			  let size = values.fileSize,
			  size > 0 else {
			return false
		}
		return true
	}
}

enum OfflinePlaylistOrderOption: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
	case sequential
	case pauseAtEnd
	case loopList
	case loopOne
	case shuffle

	var id: String { rawValue }

	var label: String {
		switch self {
		case .sequential: String(localized: "Sequential")
		case .pauseAtEnd: String(localized: "Pause at End")
		case .loopList: String(localized: "Loop List")
		case .loopOne: String(localized: "Loop Current")
		case .shuffle: String(localized: "Shuffle")
		}
	}

	var systemImage: String {
		switch self {
		case .sequential: "arrow.right"
		case .pauseAtEnd: "stop.circle"
		case .loopList: "repeat"
		case .loopOne: "repeat.1"
		case .shuffle: "shuffle"
		}
	}

	var playlistOrderMode: PlaylistOrderMode? {
		switch self {
		case .sequential: .sequential
		case .pauseAtEnd: nil
		case .loopList: .loopList
		case .loopOne: nil
		case .shuffle: .shuffle
		}
	}

	static func current(
		playbackOrder: PlaybackOrder,
		playlistOrderMode: PlaylistOrderMode
	) -> Self {
		if playbackOrder == .loopOne {
			return .loopOne
		}
		if playbackOrder == .pauseAtEnd {
			return .pauseAtEnd
		}
		switch playlistOrderMode {
		case .sequential: return .sequential
		case .loopList: return .loopList
		case .shuffle: return .shuffle
		}
	}
}

enum OfflineOriginalVideoDestination: Equatable, Sendable {
	case bangumiSeason(Int)
	case bangumiEpisode(Int)
	case video(VideoRouteTarget)

	static func parsedEpisodeID(from rawBVID: String) -> Int? {
		let trimmed = rawBVID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.lowercased().hasPrefix("ep") else { return nil }
		let digits = trimmed.dropFirst(2)
		guard !digits.isEmpty,
			  digits.allSatisfy({ $0.isASCII && $0.isNumber }),
			  let value = Int(digits),
			  value > 0 else {
			return nil
		}
		return value
	}

	static func resolve(
		isBangumi: Bool,
		seasonId: Int?,
		epId: Int?,
		bvid: String,
		aid: Int,
		title: String,
		coverURL: String,
		ownerName: String,
		durationSeconds: Int
	) -> Self? {
		if isBangumi {
			if let seasonId, seasonId > 0 {
				return .bangumiSeason(seasonId)
			}
			if let epId, epId > 0 {
				return .bangumiEpisode(epId)
			}
			if let parsedEp = parsedEpisodeID(from: bvid) {
				return .bangumiEpisode(parsedEp)
			}
			return nil
		}
		if let parsedEp = parsedEpisodeID(from: bvid) {
			return .bangumiEpisode(parsedEp)
		}
		guard let target = VideoRouteTarget.make(
			bvid: bvid,
			aid: aid,
			title: title,
			coverURL: coverURL,
			ownerName: ownerName,
			durationSeconds: durationSeconds
		) else {
			return nil
		}
		return .video(target)
	}

	static func resolve(for item: DownloadedVideo) -> Self? {
		let legacyEpId: Int? = if (item.epId ?? 0) > 0 {
			item.epId
		} else {
			DownloadStore.readPGCEpisodeID(folder: item.folderURL)
		}
		return resolve(
			isBangumi: item.resolvedIsBangumi,
			seasonId: item.seasonId,
			epId: legacyEpId,
			bvid: item.bvid,
			aid: item.aid,
			title: item.title,
			coverURL: item.coverURL,
			ownerName: item.ownerName,
			durationSeconds: item.durationSeconds
		)
	}
}

enum OfflinePlaybackQueuePolicy {
	static func resolvedQueueName(
		pagingContext: OfflinePortraitPagingContext,
		videos: [DownloadedVideo]
	) -> String {
		if let explicit = pagingContext.queueTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !explicit.isEmpty {
			return explicit
		}
		if !videos.isEmpty, videos.allSatisfy(\.resolvedIsBangumi) {
			let titles = Set(videos.compactMap { video -> String? in
				let candidate = video.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
				if let candidate, !candidate.isEmpty { return candidate }
				let owner = video.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
				return owner.isEmpty ? nil : owner
			})
			if titles.count == 1, let only = titles.first {
				return only
			}
		}
		if videos.count > 1, videos.allSatisfy({ !$0.resolvedIsBangumi }) {
			let owners = Set(videos.compactMap { video -> String? in
				let owner = video.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
				return owner.isEmpty ? nil : owner
			})
			if owners.count == 1, let only = owners.first {
				return only
			}
		}
		return String(localized: "Offline Playlist")
	}

	private static func makeQueueItem(
		from video: DownloadedVideo,
		itemContext: OfflinePortraitPagingContext,
		partCount: Int? = nil
	) -> PlaybackQueueItem {
		let preview = itemContext.items[itemContext.initialIndex].preview
		let aspect = video.aspectRatioHint ?? preview.aspectRatioHint
		let portraitHint = aspect.map { $0 < 0.95 } ?? preview.isPortraitHint
		let artist: String = if video.resolvedIsBangumi {
			if let seasonTitle = video.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
			   !seasonTitle.isEmpty {
				seasonTitle
			} else {
				video.ownerName
			}
		} else {
			video.ownerName
		}
		let cleanBvid: String? = {
			let trimmed = video.bvid.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty, OfflineOriginalVideoDestination.parsedEpisodeID(from: trimmed) == nil else {
				return nil
			}
			return trimmed
		}()
		let resolvedEpId: Int? = if let epId = video.epId, epId > 0 {
			epId
		} else {
			OfflineOriginalVideoDestination.parsedEpisodeID(from: video.bvid)
		}
		let payload = OfflinePlaybackQueuePayload(
			downloadID: video.id,
			videoURL: video.videoFileURL,
			audioURL: video.audioFileURL,
			quality: video.qualityCode,
			codecs: video.codecs,
			durationSeconds: video.durationSeconds,
			isBangumi: video.resolvedIsBangumi,
			seasonId: video.seasonId,
			epId: resolvedEpId
		)
		return PlaybackQueueItem(
			id: video.id,
			aid: video.aid,
			cid: video.cid,
			bvid: cleanBvid,
			title: video.title,
			artist: artist,
			coverURL: OfflineDetailSnapshot.coverURL(in: video.folderURL)?.absoluteString,
			duration: video.durationSeconds > 0 ? TimeInterval(video.durationSeconds) : nil,
			isPortraitHint: portraitHint,
			aspectRatioHint: aspect,
			source: .ugc,
			originRoute: .offlinePager(itemContext, zoom: .none),
			originScreenRoute: .offline(itemContext),
			opEdSegments: [],
			pgcSeasonType: nil,
			partIndex: video.partIndex,
			partCount: (partCount ?? 0) > 1 ? partCount : nil,
			partTitle: video.partTitle,
			offlinePayload: payload
		)
	}

	static func makeQueueContext(
		pagingContext: OfflinePortraitPagingContext,
		validVideos: [DownloadedVideo],
		selectedDownloadID: String,
		orderMode: PlaylistOrderMode = PlaylistOrderMode.loadPreferred()
	) -> PlaybackQueueContext? {
		let byID = Dictionary(validVideos.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
		let orderedVideos = pagingContext.items.compactMap { byID[$0.downloadID] }
		guard !orderedVideos.isEmpty else { return nil }

		var partCountByAid: [Int: Int] = [:]
		for video in orderedVideos where !video.resolvedIsBangumi && video.aid > 0 {
			partCountByAid[video.aid, default: 0] += 1
		}

		let queueItems = pagingContext.items.enumerated().compactMap { index, item -> PlaybackQueueItem? in
			guard let video = byID[item.downloadID] else { return nil }
			return makeQueueItem(
				from: video,
				itemContext: pagingContext.updatingSelectedIndex(index),
				partCount: !video.resolvedIsBangumi && video.aid > 0 ? partCountByAid[video.aid] : nil
			)
		}
		let queueName = resolvedQueueName(pagingContext: pagingContext, videos: orderedVideos)
		let currentIndex = queueItems.firstIndex(where: { $0.id == selectedDownloadID }) ?? 0
		return PlaybackQueueContext(
			kind: .offline(name: queueName),
			items: queueItems,
			currentIndex: currentIndex,
			playlistOrderMode: orderMode
		)
	}

	static func canReuseExistingQueue(
		_ existing: PlaybackQueueContext?,
		for pagingContext: OfflinePortraitPagingContext
	) -> Bool {
		guard let existing, existing.isOfflineQueue, !existing.isEmpty else { return false }
		let contextIDs = Set(pagingContext.items.map(\.downloadID))
		let existingIDs = existing.items.map { $0.offlinePayload?.downloadID ?? $0.id }
		guard !existingIDs.isEmpty else { return false }
		return existingIDs.allSatisfy { contextIDs.contains($0) }
	}

	static func pagingContext(
		forQueue queue: PlaybackQueueContext?,
		activeItem: PlaybackQueueItem,
		payload: OfflinePlaybackQueuePayload,
		fallbackRoute: Route?
	) -> OfflinePortraitPagingContext {
		if let queue, queue.isOfflineQueue {
			let pagingItems = queue.items.map { queueItem -> OfflinePortraitPagingItem in
				let downloadID = queueItem.offlinePayload?.downloadID ?? queueItem.id
				let durationSeconds = queueItem.offlinePayload?.durationSeconds
					?? queueItem.duration.map { max(0, Int($0.rounded())) }
					?? 0
				return OfflinePortraitPagingItem(
					downloadID: downloadID,
					preview: PortraitPagingPreview(
						title: queueItem.title,
						coverURL: queueItem.coverURL ?? "",
						ownerName: queueItem.artist,
						durationSeconds: durationSeconds,
						isPortraitHint: queueItem.isPortraitHint,
						aspectRatioHint: queueItem.aspectRatioHint
					)
				)
			}
			if let context = OfflinePortraitPagingContext(
				items: pagingItems,
				selectedID: payload.downloadID,
				queueTitle: queue.offlineQueueName ?? queue.queueTitle
			) {
				return context
			}
		}
		if case .offlinePager(let existing, _) = fallbackRoute {
			return existing.updatingSelectedID(payload.downloadID)
		}
		if case .offlinePager(let itemContext, _) = activeItem.originRoute {
			return itemContext.updatingSelectedID(payload.downloadID)
		}
		let preview = PortraitPagingPreview(
			title: activeItem.title,
			coverURL: activeItem.coverURL ?? "",
			ownerName: activeItem.artist,
			durationSeconds: payload.durationSeconds,
			isPortraitHint: activeItem.isPortraitHint,
			aspectRatioHint: activeItem.aspectRatioHint
		)
		return OfflinePortraitPagingContext(
			items: [OfflinePortraitPagingItem(downloadID: payload.downloadID, preview: preview)],
			selectedID: payload.downloadID
		) ?? .single(payload.downloadID)
	}
}

import Observation
import SwiftData
import UIKit

@MainActor
@Observable
final class OfflinePlayerSession {
	let detailStage = DetailStageController()

	func stageLayout(size: CGSize, stage: OfflinePlayerPageState.Stage) -> OfflinePlayerLayout {
		let wide = isSplitLayout && displayDivision == nil
		return OfflinePlayerLayout(
			containerSize: size, isSplit: isSplitLayout,
			isPortraitContent: pageIsPortraitContent,
			isCondensed: playerShapeIsCurrent && player.inlineCondensed,
			videoAspectRatio: resolvedOfflineAspectRatio,
			topSafeArea: canvas.top,
			immersiveSize: stage == .immersive ? offlineImmersiveStageSize : nil,
			division: displayDivision,
			hoverSplit: hoverSplit, canvas: canvas,
			scrollOffset: page.inlineScroll.offset(for: currentRouteItem.downloadID),
			wide: wide ? (detailStage.presentation, canvas.geometry(for: detailStage, width: size.width, height: size.height)) : nil,
			duoCoverBleedRatio: PlayerStagePreferences.shared.snapshot.duoCoverBleedRatio
		)
	}

	var allowsStageHeightAnimation: Bool {
		DetailDepartureHeightFreezePolicy.allowsInlineHeightAnimation(
			isActiveRoute: isActiveOfflineRoute, isWideLayout: isSplitLayout,
			isFullscreenPresentationActive: player.isFullscreenPresentationActive,
			isFullscreen: player.isFullscreen
		)
	}

	let pagingContext: OfflinePortraitPagingContext
	private let routeItemsByID: [String: OfflinePortraitPagingItem]
	let routePosition: PlayerRoutePosition?
	let coordinator: AppCoordinator
	let owner = "offline-pager-\(UUID().uuidString)"
	private let presentationScreenID = UUID()
	private let pageActions = OfflinePlayerPageActions()
	private(set) var ownerLease: PlayerOwnerLease?
	private(set) var pagingReducer: PortraitPagingReducer
	private(set) var page: OfflinePlayerPageState
	let dragOffsetBox = PortraitDragOffsetBox()
	let neighbourDrag = OfflineNeighbourDrag()
	let slotGeometry = OfflineSlotGeometry()

	// During a drag UIKit moves the covers directly. Settlement still uses
	// the same animation transaction as the player slot.
	var neighbourOffset: CGFloat {
		pagingReducer.phase == .dragging ? neighbourDrag.offset : dragOffsetBox.y
	}
	private var downloadedItems: [DownloadedVideo]
	private var downloadedByID: [String: DownloadedVideo]
	private var regularWidth: Bool
	var inlineContainerSize: CGSize = .zero
	private var displayDivision: OfflinePlayerLayout.Division?
	private var canvas = VideoDetailLayoutMetrics.Canvas()
	private var hoverSplit: VideoDetailLayoutMetrics.HoverSplit?
	private var immersiveViewportSize: CGSize = WindowMetricsFallback.currentBounds.size
	private(set) var offlineHasDanmaku = false
	private(set) var offlineHasSubtitles = false
	private(set) var deleteAfterWatchingIDs: Set<String> = []
	@ObservationIgnored weak var presentingController: UIViewController?
	private var suspendedQueue: PlaybackQueueContext?
	@ObservationIgnored var onRequestExport: ((DownloadFileSnapshot, String) -> Void)?
	@ObservationIgnored var motion: AppMotionPreferences = .current
	@ObservationIgnored private var sidecarTask: Task<Void, Never>?
	@ObservationIgnored private var observationID = 0
	@ObservationIgnored private var previous: Snapshot?
	@ObservationIgnored private var attachment: UUID?
	@ObservationIgnored private(set) var pagingLayoutRevision: UInt64 = 0
	private var mounted: Bool { attachment != nil }

	init(pagingContext: OfflinePortraitPagingContext, routePosition: PlayerRoutePosition?,
		 coordinator: AppCoordinator, downloads: [DownloadedVideo], regularWidth: Bool) {
		self.pagingContext = pagingContext
		routeItemsByID = Dictionary(uniqueKeysWithValues: pagingContext.items.map { ($0.downloadID, $0) })
		self.routePosition = routePosition
		self.coordinator = coordinator
		downloadedItems = downloads
		downloadedByID = Self.indexDownloads(downloads)
		self.regularWidth = regularWidth
		pagingReducer = PortraitPagingReducer(itemCount: pagingContext.items.count, initialIndex: pagingContext.initialIndex)
		let initialItem = pagingContext.items[pagingContext.initialIndex]
		let initialImmersive = PortraitImmersiveStagePolicy.shouldEnterOnInitialOpen(
			mode: PlayerPlaybackPreferences.portraitVideoMode,
			isWideLayout: false,
			usesCompactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
			aspectRatio: initialItem.preview.aspectRatioHint,
			isPortraitFallback: initialItem.preview.isPortraitHint ?? false
		)
		page = OfflinePlayerPageState(isImmersive: initialImmersive)
		installPagingHandlers()
	}

	func update(downloads: [DownloadedVideo], regularWidth: Bool) {
		if !downloadedItems.elementsEqual(downloads, by: { $0 === $1 }) {
			downloadedItems = downloads
			downloadedByID = Self.indexDownloads(downloads)
		}
		if self.regularWidth != regularWidth { self.regularWidth = regularWidth }
	}

	// An offline playlist can contain the entire library. Build this index once per
	// catalog change instead of scanning the library for every queue entry.
	private static func indexDownloads(_ downloads: [DownloadedVideo]) -> [String: DownloadedVideo] {
		var indexed: [String: DownloadedVideo] = [:]
		indexed.reserveCapacity(downloads.count)
		for video in downloads where video.modelContext != nil && !video.isDeleted {
			if indexed[video.id] == nil { indexed[video.id] = video }
		}
		return indexed
	}

	// Only the UIKit page owning this attachment may stop or resume this session.
	func isAttached(_ id: UUID) -> Bool { attachment == id }

	@ObservationIgnored private(set) var departing = false

	func freezeDeparture(_ id: UUID) {
		guard isAttached(id) else { return }
		departing = true
		observationID &+= 1
		pageActions.cancelResolution()
		resetPaging()
	}

	func appear(_ id: UUID) {
		let alreadyMounted = mounted
		if alreadyMounted && attachment != id { resetPaging() }
		attachment = id
		guard !alreadyMounted || departing else { return }
		departing = false
		observe()
	}

	func disappear(_ id: UUID, sceneActive: Bool) {
		guard attachment == id else { return }
		attachment = nil
		departing = false
		observationID &+= 1
		let wasActive = previous?.active == true
		previous = nil
		sidecarTask?.cancel()
		sidecarTask = nil
		pageActions.cancelResolution()
		resetPaging()
		syncMiniPlayerOriginIfDepartingToMiniPlayer()
		if wasActive && !isActiveOfflineRoute { player.pauseForRouteDeparture(lease: ownerLease) }
		if sceneActive { releaseOwnerLease() }
	}

	private struct Snapshot {
		let active: Bool
		let queue: OfflineQueueSyncFingerprint?
		let asset: OfflinePlaybackAsset?
		let downloadID: String
		let immersive: Bool
		let split: Bool
		let aspect: Int?
		let url: URL?
		let rendered: Bool
		let looping: Bool
		let lease: PlayerOwnerLease?
	}

	private func observe() {
		guard mounted else { return }
		observationID &+= 1
		let ticket = observationID
		let next = withObservationTracking {
			Snapshot(active: isActiveOfflineRoute, queue: offlineQueueSyncFingerprint, asset: currentAsset,
					 downloadID: currentRouteItem.downloadID, immersive: showsInRouteOfflineImmersive,
					 split: isSplitLayout, aspect: resolvedOfflineAspectRatioKey, url: player.currentURL,
					 rendered: player.hasRenderedFirstFrame, looping: player.playbackOrder == .loopOne, lease: ownerLease)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.observationID == ticket else { return }
				self.observe()
			}
		}
		let old = previous
		previous = next
		if old?.active != next.active {
			page.routeChanged(wasActive: old?.active == true, isActive: next.active, isSplit: next.split)
		}
		if old?.downloadID != next.downloadID {
			pageActions.cancelResolution()
			if old != nil { page.resetCollapse() }
		}
		if old?.queue != next.queue || old?.immersive != next.immersive || old?.active != next.active {
			resetPaging()
			syncReducerToActiveQueue()
		}
		if !next.active {
			if old?.active == true {
				pageActions.cancelResolution()
				sidecarTask?.cancel()
				syncMiniPlayerOriginIfDepartingToMiniPlayer()
				clearBindings()
				player.pauseForRouteDeparture(lease: ownerLease)
			}
			return
		}

		let entering = old?.active != true
		let assetChanged = old?.asset != next.asset
		if entering || assetChanged {
			if let oldAsset = old?.asset, player.offlineAsset != oldAsset, ownsPlayback {
				player.unregisterOfflineDanmakuDirectory(for: oldAsset)
			}
			loadSidecar(for: next.asset)
			if entering || (old?.asset == nil && next.asset != nil && ownerLease == nil) {
				startSessionIfNeeded()
				return
			}
			guard next.asset != nil, validatedItem(for: next.downloadID) != nil else {
				invalidateCurrentAsset()
				return
			}
		}
		guard ownsPlayback else { return }
		if old?.queue != next.queue, !page.assetValid, validatedItem(for: next.downloadID) != nil {
			page.assetValid = true
		}
		if assetChanged || old?.lease != next.lease || old?.queue != next.queue
			|| old?.immersive != next.immersive || old?.split != next.split {
			syncBindings()
		}
		if assetChanged || old?.aspect != next.aspect || old?.rendered != next.rendered
			|| old?.url != next.url || old?.queue != next.queue || old?.split != next.split {
			applyModeDPortraitFullscreenIfNeeded()
		}
		if next.looping, deleteAfterWatchingIDs.contains(next.downloadID) {
			deleteAfterWatchingIDs.remove(next.downloadID)
		}
	}

	func toggleDeleteAfterWatching(for downloadID: String) {
		guard ownsPlayback, item?.id == downloadID else { return }
		if deleteAfterWatchingIDs.remove(downloadID) != nil { return }
		guard player.playbackOrder == .loopOne else {
			deleteAfterWatchingIDs.insert(downloadID)
			return
		}
		guard let host = presentingController, host.presentedViewController == nil else { return }
		let confirmation = UIAlertController(
			title: String(localized: "Turn off Loop Current?"),
			message: String(localized: "Switch to sequential playback to delete this download when it finishes."),
			preferredStyle: .alert
		)
		confirmation.addAction(UIAlertAction(title: String(localized: "Switch to Sequential"), style: .default) { [weak self] _ in
			guard let self, ownsPlayback, item?.id == downloadID else { return }
			player.setOfflineOrder(.sequential)
			deleteAfterWatchingIDs.insert(downloadID)
		})
		confirmation.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		host.present(confirmation, animated: true)
	}

	@discardableResult
	func deleteLocalVideo(for downloadID: String, stopAtEnd: Bool = false) -> Bool {
		guard ownsPlayback, currentRouteItem.downloadID == downloadID,
			  let video = downloadedItem(for: downloadID) else { return false }
		let queue = activeOfflineQueue
		let next = Self.successorAfterDeletion(queue: queue, playbackOrder: player.playbackOrder, stopAtEnd: stopAtEnd)
		guard DownloadManager.shared.delete(video) else {
			AppNoticeCenter.shared.showError(String(localized: "Could not delete this download."))
			return false
		}
		deleteAfterWatchingIDs.remove(downloadID)
		if stopAtEnd { player.handleSleepTimerExpired(reason: .endOfVideo) }
		if let queue, let next, let updated = queue.removingItem(id: downloadID).context,
		   let selection = updated.selecting(id: next), validatedItem(for: next) != nil {
			player.setPlaybackQueue(selection.0)
			syncReducerToActiveQueue(preferredDownloadID: next)
			if activateDownload(id: next) { return true }
		}
		player.clearPlaybackQueue()
		navigate(home: false)
		return true
	}

	static func successorAfterDeletion(queue: PlaybackQueueContext?, playbackOrder: PlaybackOrder,
									   stopAtEnd: Bool) -> String? {
		guard let queue, queue.isOfflineQueue, queue.totalCount > 1, queue.hasNext,
			  playbackOrder == .playNext, !stopAtEnd else { return nil }
		return queue.upNextItem?.id
	}

	private func handleDeleteAfterWatchingIfArmed(stopAtEnd: Bool) -> Bool {
		guard ownsPlayback, let item, player.offlineAsset?.videoURL == item.videoFileURL,
			  deleteAfterWatchingIDs.remove(item.id) != nil, player.playbackOrder != .loopOne else { return false }
		return deleteLocalVideo(for: item.id, stopAtEnd: stopAtEnd)
	}

	private func loadSidecar(for asset: OfflinePlaybackAsset?) {
		sidecarTask?.cancel()
		offlineHasDanmaku = false
		offlineHasSubtitles = false
		guard let asset else { return }
		let folderURL = asset.videoURL.deletingLastPathComponent()
		sidecarTask = Task { [weak self] in
			let (hasDanmaku, hasSubtitles) = await Task.detached(priority: .utility) {
				(
					OfflineDanmakuSidecar.hasDanmaku(in: folderURL),
					OfflineSubtitleSidecar.hasSubtitles(in: folderURL)
				)
			}.value
			guard !Task.isCancelled, let self, mounted, isActiveOfflineRoute, currentAsset == asset else { return }
			offlineHasDanmaku = hasDanmaku
			offlineHasSubtitles = hasSubtitles
			sidecarTask = nil
		}
	}

	var ownsPlayback: Bool {
		guard let ownerLease else { return false }
		return mounted && !departing && isActiveOfflineRoute && player.isCurrentOwner(ownerLease)
	}

	private func syncBindings() {
		syncOfflineInlinePortraitImmersiveBinding()
		syncOfflinePortraitFullscreenContext()
		syncOfflineEpisodeNavigationCallbacks()
	}

	private func clearBindings() {
		unbindOfflineQueueViewClosuresIfOwned()
		clearOfflineEpisodeNavigationCallbacksIfOwned()
		clearOfflineInlinePortraitImmersiveBindingIfOwned()
		clearOfflinePortraitFullscreenContextIfOwned()
	}

	// MARK: - Stage and selected download

	var player: PlayerViewModel { .shared }
	var isActiveOfflineRoute: Bool {
		coordinator.isActivePlayerRoute(.offline(pagingContext), position: routePosition)
	}
	var stage: OfflinePlayerPageState.Stage {
		page.stage(hasItem: item != nil, isSplit: isSplitLayout || hoverSplit != nil || canvas.singlePane != nil,
				   isActive: isActiveOfflineRoute)
	}
	private var showsInRouteOfflineImmersive: Bool {
		isActiveOfflineRoute && stage == .immersive
	}
	var offlineImmersiveStageSize: CGSize {
		if immersiveViewportSize.width > 1, immersiveViewportSize.height > 1 {
			return immersiveViewportSize
		}
		return WindowMetricsFallback.currentBounds.size
	}
	var presentationContext: PlayerScreenPresentationContext? {
		guard isActiveOfflineRoute, page.assetValid, let asset = currentAsset else { return nil }
		return player.presentationContext(
			screenID: presentationScreenID, lease: ownerLease,
			route: .offline(pagingContext), position: routePosition, source: .offline(asset)
		)
	}
	var playerPageNavigation: PlayerPageNavigationActions {
		.init(
			onBack: { [weak self] in self?.navigate(home: false) },
			onHome: { [weak self] in self?.navigate(home: true) },
			onDownload: nil,
			onReport: nil,
			pageOwnsInlineNavigation: true
		)
	}
	var hasInlineExitChrome: Bool {
		guard isActiveOfflineRoute, item != nil, page.assetValid else { return false }
		return PlayerDetailSurfacePolicy.hasUsableInlineExitChrome(
			player: player,
			lease: ownerLease,
			expectedMode: .offline
		)
	}
	private var currentAsset: OfflinePlaybackAsset? {
		guard let item else { return nil }
		return offlineAsset(for: item)
	}
	private func offlineAsset(for item: DownloadedVideo) -> OfflinePlaybackAsset {
		OfflinePlaybackAsset(
			videoURL: item.videoFileURL, audioURL: item.audioFileURL,
			aid: item.aid, cid: item.cid, quality: item.qualityCode, codecs: item.codecs,
			durationSeconds: item.durationSeconds, title: item.title,
			artist: displayOwnerName(for: item),
			cover: OfflineDetailSnapshot.coverURL(for: item)?.absoluteString
		)
	}
	var playerShapeIsCurrent: Bool {
		guard let asset = currentAsset else { return false }
		return player.isCurrentPresentationSource(lease: ownerLease, source: .offline(asset))
	}
	var resolvedOfflineAspectRatio: CGFloat? {
		let fallback = item?.aspectRatioHint ?? currentRouteItem.preview.aspectRatioHint
		if playerShapeIsCurrent {
			return DetailPlayerGeometry.normalizedAspect(player.videoAspectRatio) ?? fallback
		}
		return fallback
	}
	var resolvedOfflineAspectRatioKey: Int? {
		resolvedOfflineAspectRatio.map { Int(($0 * 100).rounded()) }
	}
	var isSplitLayout: Bool {
		if hoverSplit != nil || canvas.singlePane != nil { return false }
		if displayDivision != nil { return true }
		let referenceSize = (inlineContainerSize.width > 0 && inlineContainerSize.height > 0)
			? inlineContainerSize
			: WindowMetricsFallback.currentSize
		return DetailSplitPolicy.usesSplit(isRegularWidth: regularWidth, containerSize: referenceSize)
	}
	var pageIsPortraitContent: Bool {
		guard DeviceCapability.usesCompactPortraitVideoFraming else { return false }
		return DetailPlayerGeometry.isPortraitAspect(
			resolvedOfflineAspectRatio,
			fallback: (playerShapeIsCurrent && player.isPortraitContent)
				|| (currentRouteItem.preview.isPortraitHint ?? false)
		)
	}
	private func navigate(home: Bool) {
		guard mounted, !departing, isActiveOfflineRoute else { return }
		if home { coordinator.goHome() } else { coordinator.goBack() }
	}

	private struct OfflineQueueSyncFingerprint: Equatable {
		let itemIDs: [String]
		let currentIndex: Int
		let currentItemID: String?
	}
	private var activeOfflineQueue: PlaybackQueueContext? {
		guard let queue = player.playbackQueue,
			  queue.isOfflineQueue,
			  !queue.isEmpty else { return nil }
		if let ownerLease, !player.isCurrentOwner(ownerLease) {
			return nil
		}
		guard ownerLease != nil else { return nil }
		return queue
	}
	private var offlineQueueSyncFingerprint: OfflineQueueSyncFingerprint? {
		guard let queue = activeOfflineQueue else { return nil }
		return OfflineQueueSyncFingerprint(
			itemIDs: queue.items.map { $0.offlinePayload?.downloadID ?? $0.id },
			currentIndex: queue.currentIndex,
			currentItemID: queue.currentItem?.offlinePayload?.downloadID ?? queue.currentItem?.id
		)
	}
	var effectivePagingItems: [OfflinePortraitPagingItem] {
		guard let queue = activeOfflineQueue ?? suspendedQueue else { return pagingContext.items }
		return queue.items.map { pagingItem(for: $0) }
	}
	private func pagingItem(for queueItem: PlaybackQueueItem) -> OfflinePortraitPagingItem {
		let downloadID = queueItem.offlinePayload?.downloadID ?? queueItem.id
		if let existing = routeItemsByID[downloadID] { return existing }
		let durationSeconds = queueItem.offlinePayload?.durationSeconds
			?? queueItem.duration.flatMap { Int(exactly: $0.rounded()) }
			?? 0
		return OfflinePortraitPagingItem(
			downloadID: downloadID,
			preview: PortraitPagingPreview(
				title: queueItem.title,
				coverURL: queueItem.coverURL ?? "",
				ownerName: queueItem.artist,
				durationSeconds: max(0, durationSeconds),
				isPortraitHint: queueItem.isPortraitHint,
				aspectRatioHint: queueItem.aspectRatioHint
			)
		)
	}
	private var currentRouteItem: OfflinePortraitPagingItem {
		if let active = (activeOfflineQueue ?? suspendedQueue)?.currentItem { return pagingItem(for: active) }
		let index = pagingReducer.currentIndex
		return pagingContext.items[pagingContext.items.indices.contains(index) ? index : 0]
	}
	var item: DownloadedVideo? {
		downloadedItem(for: currentRouteItem.downloadID)
	}

	func downloadedItem(for downloadID: String) -> DownloadedVideo? {
		guard let video = downloadedByID[downloadID], video.modelContext != nil,
			  !video.isDeleted, video.id == downloadID else { return nil }
		return video
	}
	private func displayOwnerName(for video: DownloadedVideo) -> String {
		if video.resolvedIsBangumi,
		   let seasonTitle = video.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !seasonTitle.isEmpty {
			return seasonTitle
		}
		return video.ownerName
	}
	private func validatedItem(for downloadID: String) -> DownloadedVideo? {
		guard let candidate = downloadedItem(for: downloadID),
			  candidate.filesExist
		else { return nil }
		return candidate
	}

	func pageContent(
		item: DownloadedVideo?, stage: OfflinePlayerPageState.Stage, layout: OfflinePlayerLayout
	) -> OfflinePlayerPageContent {
		if case .unavailable(let reason) = stage { return .unavailable(reason, playerPageNavigation) }
		guard let item else { return .unavailable(.missing, playerPageNavigation) }
		let lease = ownerLease
		let downloadID = item.id
		let file = item.fileSnapshot
		let title = item.title
		let queue = activeOfflineQueue
		let excluded = Set(queue?.items.map(\.id) ?? pagingContext.items.map(\.downloadID))
		let discovery = otherDiscoveryItems(excluding: item, queueIDs: excluded)
		let canExport = !DownloadExportCoordinator.shared.hasActiveOperation && item.filesExist
		let canDeleteLocal = !DownloadExportCoordinator.shared.sourceIsLocked(downloadID: downloadID)
		var data = pageActions.metadata(
			for: item, asset: offlineAsset(for: item), player: player,
			queue: queue, coordinator: coordinator,
			hasOfflineDanmaku: offlineHasDanmaku,
			hasOfflineSubtitles: offlineHasSubtitles,
			canExport: canExport,
			onExport: onRequestExport != nil ? { [weak self] in
				guard let self, mounted, !departing, isActiveOfflineRoute, page.assetValid else { return }
				onRequestExport?(file, title)
			} : nil,
			deleteAfterWatching: deleteAfterWatchingIDs.contains(downloadID),
			onToggleDeleteAfterWatching: { [weak self] in
				guard let self, mounted, !departing, isActiveOfflineRoute else { return }
				toggleDeleteAfterWatching(for: downloadID)
			},
			canDeleteLocal: canDeleteLocal,
			onDeleteLocal: { [weak self] in
				self?.deleteLocalVideo(for: downloadID)
			},
			otherDownloads: discovery,
			onSelectOtherDownload: discovery.isEmpty ? nil : { [weak self] targetID in
				self?.openOtherDownload(id: targetID)
			}
		) { [weak self] in
			guard let self, mounted, !departing, isActiveOfflineRoute, page.assetValid, let lease, lease == ownerLease,
				  player.isCurrentOwner(lease) else { return false }
			return currentRouteItem.downloadID == downloadID
		}
		if let open = data.onOpenOriginal {
			data.onOpenOriginal = { [weak self] in
				guard let self, ownsPlayback, self.item?.id == downloadID else { return }
				suspendedQueue = activeOfflineQueue
				open()
			}
		}
		data.localAvatarURL = OfflineDetailSnapshot.avatarURL(for: item)
		data.snapshot = OfflineDetailSnapshot.load(for: item)
		data.currentCID = item.cid
		data.downloadID = downloadID
		let currentHost: () -> UIViewController? = { [weak self] in
			guard let self, ownsPlayback, self.item?.id == downloadID else { return nil }
			return presentingController
		}
		data.onOpenQueue = { [weak self] in
			guard let self, let host = currentHost(), host.presentedViewController == nil,
				  let live = activeOfflineQueue, live.totalCount > 1 else { return }
			let drawer = PlaylistDrawerController(player: player)
			let nav = drawer.makeNavigation(overlay: false)
			nav.overrideUserInterfaceStyle = host.traitCollection.userInterfaceStyle
			nav.view.tintColor = .biliAccent
			let regular = PageNavigationSheet.usesRegularSizing(
				width: host.traitCollection.horizontalSizeClass, supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation
			)
			nav.modalPresentationStyle = regular ? .formSheet : .pageSheet
			if !regular { nav.sheetPresentationController?.detents = [.medium(), .large()] }
			nav.sheetPresentationController?.prefersGrabberVisible = true
			VideoDetailPartsPage.configureList(nav, regular: regular)
			drawer.onClose = { [weak nav] in nav?.dismiss(animated: true) }
			host.present(nav, animated: true)
		}
		data.onRedownload = {
			guard let host = currentHost() else { return }
			OfflineEpisodes.redownload(from: host, item: item)
		}
		data.onOpenEpisodes = { [weak self] in
			guard let self, let host = currentHost() else { return }
			OfflineEpisodes.present(from: host, current: item, downloads: downloadedItems) { [weak self] id in
				guard let self, currentHost() != nil else { return }
				if activeOfflineQueue?.items.contains(where: { $0.id == id }) == true {
					_ = player.jumpToPlaylistItem(id: id)
				} else {
					openOtherDownload(id: id)
				}
			}
		}
		return .playback(layout, data)
	}

	private func otherDiscoveryItems(excluding current: DownloadedVideo, queueIDs: Set<String>) -> [OfflineDiscoveryItem] {
		// The catalog is ordered newest first. Stable grouping avoids sorting it on every timer tick.
		var series: [OfflineDiscoveryItem] = []
		var creator: [OfflineDiscoveryItem] = []
		var other: [OfflineDiscoveryItem] = []
		for video in downloadedItems where video.modelContext != nil && !video.isDeleted
			&& video.id != current.id && !queueIDs.contains(video.id) {
			let entry = OfflineDiscoveryItem(
				id: video.id, title: video.title, subtitle: displayOwnerName(for: video),
				durationSeconds: video.durationSeconds, fileSizeBytes: video.fileSizeBytes,
				coverURL: OfflineDetailSnapshot.coverURL(for: video)?.absoluteString ?? "",
				quality: video.qualityLabel, progress: video.watchedFraction
			)
			if (current.seasonId != nil && video.seasonId == current.seasonId)
				|| (current.aid > 0 && video.aid == current.aid) {
				series.append(entry)
			} else if current.ownerMid.map({ $0 > 0 && video.ownerMid == $0 })
				?? (!current.ownerName.isEmpty && video.ownerName == current.ownerName) {
				creator.append(entry)
			} else {
				other.append(entry)
			}
		}
		return series + creator + other
	}

	private func openOtherDownload(id: String) {
		guard ownsPlayback, let target = downloadedItem(for: id) else { return }
		guard target.filesExist else {
			if let host = presentingController { OfflineEpisodes.unavailable(from: host, item: target) }
			return
		}
		// A related item gets a new route. Keep the caller's edited order and current item intact.
		let preview = PortraitPagingPreview(title: target.title,
			coverURL: OfflineDetailSnapshot.coverURL(for: target)?.absoluteString ?? "",
			ownerName: displayOwnerName(for: target), durationSeconds: target.durationSeconds,
			isPortraitHint: target.aspectRatioHint.map { $0 < 0.95 }, aspectRatioHint: target.aspectRatioHint)
		guard let context = OfflinePortraitPagingContext(items: [.init(downloadID: id, preview: preview)],
														 selectedID: id) else { return }
		suspendedQueue = activeOfflineQueue
		player.persistOfflineProgressNow()
		coordinator.navigate(to: .offlinePager(context, zoom: .none))
	}

	// MARK: - Playback and queue

	@discardableResult
	private func activateCurrent() -> Bool {
		activateDownload(id: currentRouteItem.downloadID)
	}
	@discardableResult
	private func activateDownload(id downloadID: String) -> Bool {
		guard isActiveOfflineRoute, let ownerLease, player.isCurrentOwner(ownerLease) else { return false }
		guard let item = validatedItem(for: downloadID)
		else {
			page.assetValid = false
			return false
		}
		page.assetValid = true
		let previewHint = routeItemsByID[downloadID]?.preview.aspectRatioHint
			?? activeOfflineQueue?.currentItem?.aspectRatioHint
		let handoff = coordinator.offlineHandoff.consumeReturn(downloadID: item.id)
		let opened = player.playOffline(
			videoURL: item.videoFileURL,
			audioURL: item.audioFileURL,
			aid: item.aid,
			cid: item.cid,
			quality: item.qualityCode,
			codecs: item.codecs,
			durationSeconds: item.durationSeconds,
			title: item.title,
			artist: displayOwnerName(for: item),
			cover: OfflineDetailSnapshot.coverURL(for: item)?.absoluteString,
			resumeAt: TimeInterval(item.playbackResumeSeconds),
			aspectRatioHint: item.aspectRatioHint ?? previewHint,
			explicitReturn: handoff,
			lease: ownerLease
		)
		if !opened {
			page.assetValid = false
		} else {
			PlayerHapticsManager.shared.loadOfficialTrackIfAvailable(
				urlString: nil,
				aid: nil,
				cid: nil
			)
			PlayerHapticsManager.shared.syncPlaybackState(player: player)
			syncBindings()
			applyModeDPortraitFullscreenIfNeeded()
		}
		return opened
	}
	private func installOrReuseOfflineQueue() {
		guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else { return }
		if let saved = suspendedQueue {
			suspendedQueue = nil
			var restored: PlaybackQueueContext? = saved
			for item in saved.items where validatedItem(for: item.id) == nil {
				restored = restored?.removingItem(id: item.id).context
			}
			if let restored {
				player.setPlaybackQueue(restored)
				bindOfflineQueueSelectionHandler()
				syncReducerToActiveQueue()
				return
			}
		}
		if OfflinePlaybackQueuePolicy.canReuseExistingQueue(player.playbackQueue, for: pagingContext) {
			player.liveQueueNavigationHandler = nil
			bindOfflineQueueSelectionHandler()
			player.syncPlaybackQueueCallbacks()
			syncReducerToActiveQueue()
			return
		}
		let validVideos = pagingContext.items.compactMap { validatedItem(for: $0.downloadID) }
		guard let queue = OfflinePlaybackQueuePolicy.makeQueueContext(
			pagingContext: pagingContext,
			validVideos: validVideos,
			selectedDownloadID: currentRouteItem.downloadID,
			orderMode: PlaylistOrderMode.loadPreferred()
		) else {
			return
		}
		player.setPlaybackQueue(queue, liveNavigationHandler: nil)
		bindOfflineQueueSelectionHandler()
		syncReducerToActiveQueue()
	}
	private func bindOfflineQueueSelectionHandler() {
		guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else { return }
		player.offlineEndHandler = { [weak self] stopAtEnd in
			guard let self, ownerLease == lease else { return false }
			return handleDeleteAfterWatchingIfArmed(stopAtEnd: stopAtEnd)
		}
		player.liveQueueItemSelectionHandler = { [weak self] selectedItem in
			guard let self, ownsPlayback, ownerLease == lease else { return false }
			return handleOfflineQueueItemSelection(selectedItem)
		}
	}
	private func unbindOfflineQueueViewClosuresIfOwned() {
		guard let lease = ownerLease, player.isCurrentOwner(lease) else { return }
		player.offlineEndHandler = nil
		player.liveQueueNavigationHandler = nil
		player.liveQueueItemSelectionHandler = nil
	}
	private func handleOfflineQueueItemSelection(_ selectedItem: PlaybackQueueItem) -> Bool {
		guard isActiveOfflineRoute, let lease = ownerLease, player.isCurrentOwner(lease) else {
			return false
		}
		let targetID = selectedItem.offlinePayload?.downloadID ?? selectedItem.id
		guard activeOfflineQueue?.currentItem?.id == selectedItem.id else { return false }
		resetPaging()
		syncReducerToActiveQueue(preferredDownloadID: targetID)
		dragOffsetBox.y = 0
		player.portraitPureViewEnabled = false
		page.resetCollapse()
		return activateDownload(id: targetID)
	}
	private func syncReducerToActiveQueue(preferredDownloadID: String? = nil) {
		let items = effectivePagingItems
		guard !items.isEmpty else { return }
		let targetID = preferredDownloadID
			?? activeOfflineQueue?.currentItem?.offlinePayload?.downloadID
			?? activeOfflineQueue?.currentItem?.id
		let targetIndex = targetID.flatMap { id in
			items.firstIndex(where: { $0.downloadID == id })
		} ?? min(pagingReducer.currentIndex, items.count - 1)
		var next = pagingReducer
		next.syncItems(count: items.count, currentIndex: targetIndex)
		if next != pagingReducer {
			pagingReducer = next
		}
	}
	private func syncMiniPlayerOriginIfDepartingToMiniPlayer() {
		guard let lease = ownerLease,
			  player.miniPlayer.activeSession?.ownerLease == lease,
			  let queue = player.playbackQueue,
			  queue.isOfflineQueue,
			  let activeItem = queue.currentItem,
			  let payload = activeItem.offlinePayload else {
			return
		}
		let updatedContext = OfflinePlaybackQueuePolicy.pagingContext(
			forQueue: queue,
			activeItem: activeItem,
			payload: payload,
			fallbackRoute: player.miniPlayer.activeSession?.originRoute
		)
		InAppMiniPlayerState.shared.updateActiveSession(
			matching: lease,
			title: activeItem.title,
			coverURL: activeItem.coverURL,
			originRoute: .offlinePager(updatedContext, zoom: .none),
			originScreenRoute: .offline(updatedContext),
			isPortrait: pageIsPortraitContent
		)
	}
	private func releaseOwnerLease() {
		pageActions.cancelResolution()
		clearBindings()
		guard let ownerLease else { return }
		guard player.isCurrentOwner(ownerLease) else {
			self.ownerLease = nil
			return
		}
		let asset = player.offlineAsset ?? currentAsset
		guard player.endOwnerPlayback(lease: ownerLease) == .ownershipEnded else { return }
		PlayerHapticsManager.shared.stopAllVideoHaptics()
		player.unregisterOfflineDanmakuDirectory(for: asset)
		self.ownerLease = nil
	}

	private func nextValidOfflinePageIndex(stepping offset: Int) -> Int? {
		guard offset != 0 else { return nil }
		let items = effectivePagingItems
		var candidate = pagingReducer.currentIndex + offset
		while items.indices.contains(candidate) {
			if validatedItem(for: items[candidate].downloadID) != nil {
				return candidate
			}
			candidate += offset
		}
		return nil
	}

	private func stepOfflinePage(by offset: Int) {
		guard isActiveOfflineRoute,
			  let lease = ownerLease,
			  player.isCurrentOwner(lease),
			  player.playbackQueue == nil,
			  let targetIndex = nextValidOfflinePageIndex(stepping: offset) else {
			return
		}
		var next = pagingReducer
		next.syncItems(count: effectivePagingItems.count, currentIndex: targetIndex)
		pagingReducer = next
		dragOffsetBox.y = 0
		player.portraitPureViewEnabled = false
		page.resetCollapse()
		_ = activateCurrent()
	}

	private func syncOfflineEpisodeNavigationCallbacks() {
		guard isActiveOfflineRoute,
			  let lease = ownerLease,
			  player.isCurrentOwner(lease),
			  player.playbackQueue == nil else {
			return
		}
		player.onPreviousEpisode = nextValidOfflinePageIndex(stepping: -1) != nil
			? { [weak self] in
				guard let self, ownsPlayback, ownerLease == lease else { return }
				stepOfflinePage(by: -1)
			}
			: nil
		player.onNextEpisode = nextValidOfflinePageIndex(stepping: 1) != nil
			? { [weak self] in
				guard let self, ownsPlayback, ownerLease == lease else { return }
				stepOfflinePage(by: 1)
			}
			: nil
	}

	private func clearOfflineEpisodeNavigationCallbacksIfOwned() {
		guard let lease = ownerLease,
			  player.isCurrentOwner(lease),
			  player.playbackQueue == nil else {
			return
		}
		player.onPreviousEpisode = nil
		player.onNextEpisode = nil
	}


	// MARK: - Inline and fullscreen controls

	private func syncOfflineInlinePortraitImmersiveBinding() {
		guard isActiveOfflineRoute,
			  let lease = ownerLease,
			  player.isCurrentOwner(lease) else { return }
		let active = showsInRouteOfflineImmersive
		if player.isInlinePortraitImmersiveActive != active {
			player.isInlinePortraitImmersiveActive = active
		}
		player.onRequestInlinePortraitImmersive = { [weak self] target in
			guard let self, ownerLease == lease, ownsPlayback else { return false }
			return handleOfflineInlinePortraitImmersiveRequest(target)
		}
	}

	private func clearOfflineInlinePortraitImmersiveBindingIfOwned() {
		guard let lease = ownerLease,
			  player.isCurrentOwner(lease) else { return }
		player.isInlinePortraitImmersiveActive = false
		player.onRequestInlinePortraitImmersive = nil
	}

	@discardableResult
	private func handleOfflineInlinePortraitImmersiveRequest(_ target: Bool) -> Bool {
		guard isActiveOfflineRoute,
			  !isSplitLayout,
			  DeviceCapability.usesCompactPortraitVideoFraming,
			  page.assetValid,
			  item != nil else { return false }
		if target {
			guard !page.isImmersive else { return true }
			dragOffsetBox.y = 0
			player.portraitPureViewEnabled = false
			let perform = {
				self.page.enterImmersive()
				self.player.isInlinePortraitImmersiveActive = true
			}
			if let controller = slotGeometry.controller {
				controller.transition(changes: perform)
			} else {
				perform()
			}
			syncOfflinePortraitFullscreenContext()
			return true
		} else {
			guard page.isImmersive else { return false }
			collapseFromOfflinePortraitImmersiveStage()
			return true
		}
	}

	private func collapseFromOfflinePortraitImmersiveStage() {
		player.portraitPureViewEnabled = false
		dragOffsetBox.y = 0
		let ownsPlayer: Bool = if let lease = ownerLease {
			player.isCurrentOwner(lease)
		} else {
			false
		}
		let perform = {
			self.page.collapse(downloadID: self.currentRouteItem.downloadID)
			if ownsPlayer {
				self.player.isInlinePortraitImmersiveActive = false
			}
		}
		if let controller = slotGeometry.controller {
			controller.transition(changes: perform)
		} else {
			perform()
		}
		syncOfflinePortraitFullscreenContext()
	}

	// A split layout can hide an immersive page behind a separate fullscreen host.
	// Restore the destination before dismissing the host in the same gesture.
	static func collapseToStandardView(
		page: OfflinePlayerPageState, isFullscreen: Bool,
		collapseInline: () -> Void, exitFullscreen: () -> Void
	) {
		if page.isImmersive { collapseInline() }
		if isFullscreen { exitFullscreen() }
	}

	private func syncOfflinePortraitFullscreenContext() {
		guard isActiveOfflineRoute,
			  let lease = ownerLease,
			  player.isCurrentOwner(lease),
			  let item else { return }
		let context: PlayerPortraitFullscreenContext
		if let existing = player.portraitFullscreenContext, existing.ownerLease == lease {
			context = existing
		} else {
			context = PlayerPortraitFullscreenContext(ownerLease: lease)
			player.portraitFullscreenContext = context
		}
		context.title = item.title
		context.upName = displayOwnerName(for: item)
		context.isInRouteImmersiveStage = showsInRouteOfflineImmersive
		context.summaryBadgeText = nil
		context.descriptionPreview = nil
		let sizeText = item.fileSizeBytes > 0
			? ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file)
			: ""
		let summaryParts = [item.qualityLabel, sizeText]
			.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
			.filter { !$0.isEmpty }
		context.statsSummary = summaryParts.isEmpty ? nil : summaryParts.joined(separator: "  ")
		context.hasExpandableDetails = false
		context.detailsRequest = nil
		context.onBackToFeed = { [weak self] in
			guard let self, ownerLease == lease, ownsPlayback else { return }
			if player.isFullscreen { player.exitFullscreen() }
			coordinator.goBack()
		}
		context.onCollapseToDetail = { [weak self] in
			guard let self, ownerLease == lease, ownsPlayback else { return }
			Self.collapseToStandardView(
				page: page, isFullscreen: player.isFullscreen,
				collapseInline: collapseFromOfflinePortraitImmersiveStage,
				exitFullscreen: { self.player.requestFullscreenTransition(target: false, source: .button) }
			)
		}
	}

	private func clearOfflinePortraitFullscreenContextIfOwned() {
		guard let lease = ownerLease,
			  player.portraitFullscreenContext?.ownerLease == lease else { return }
		player.portraitFullscreenContext = nil
	}

	private func applyModeDPortraitFullscreenIfNeeded() {
		guard ownsPlayback,
			  page.assetValid,
			  item != nil,
			  !player.isFullscreen,
			  !player.isFullscreenPresentationActive else { return }

		let shouldPromote = page.shouldPromote(
			downloadID: currentRouteItem.downloadID,
			mode: PlayerPlaybackPreferences.portraitVideoMode,
			isSplit: isSplitLayout || hoverSplit != nil || canvas.singlePane != nil,
			compactFraming: DeviceCapability.usesCompactPortraitVideoFraming,
			aspectRatio: resolvedOfflineAspectRatio,
			portraitFallback: pageIsPortraitContent
		)
		guard shouldPromote else { return }

		if let aspect = resolvedOfflineAspectRatio {
			player.applyAspectRatioHint(aspect)
		} else if !player.portraitPropagation.hasValidVideoGeometry {
			player.isPortraitContent = true
		}
		dragOffsetBox.y = 0
		let perform = {
			self.page.enterImmersive()
			if let lease = self.ownerLease, self.player.isCurrentOwner(lease) {
				self.player.isInlinePortraitImmersiveActive = true
			}
		}
		if let controller = slotGeometry.controller {
			controller.transition(promoting: true, changes: perform)
		} else {
			perform()
		}
		syncOfflineInlinePortraitImmersiveBinding()
		syncOfflinePortraitFullscreenContext()
	}

	func playerMountsNativeDanmaku(enabled danmakuEnabled: Bool) -> Bool {
		guard let ownerLease else { return false }
		return PlayerDanmakuMountPolicy.shouldMount(
			mode: player.mode,
			source: player.currentURL,
			isOwner: player.isCurrentOwner(ownerLease),
			hasSurfaceLease: player.surfaceLease(matching: ownerLease, role: .inline) != nil,
			enabled: danmakuEnabled,
			hasOfflineDanmaku: player.hasRegisteredOfflineDanmaku
		)
	}

	private func startSessionIfNeeded() {
		guard isActiveOfflineRoute else { return }
		guard let asset = currentAsset,
			  validatedItem(for: currentRouteItem.downloadID) != nil else {
			invalidateCurrentAsset()
			return
		}
		if player.isAlreadyLivePresentation(lease: ownerLease, source: .offline(asset)) {
			installOrReuseOfflineQueue()
			page.assetValid = true
			syncBindings()
			applyModeDPortraitFullscreenIfNeeded()
			return
		}
		player.endForeignOwnerForRouteActivation(incomingOwner: owner)
		if let ownerLease, !player.isCurrentOwner(ownerLease) { self.ownerLease = nil }
		if ownerLease == nil { ownerLease = player.claimOwnerLease(owner: owner) }
		installOrReuseOfflineQueue()
		if !activateCurrent() { releaseOwnerLease() }
	}

	private func invalidateCurrentAsset() {
		if let ownerLease { player.retirePresentation(screenID: presentationScreenID, lease: ownerLease) }
		releaseOwnerLease()
		page.assetValid = false
	}

	// MARK: - Immersive paging

	private let pagingCoordinator = PlayerVerticalPagingCoordinator()

	var pagingNeighbours: (previous: OfflinePortraitPagingItem?, next: OfflinePortraitPagingItem?) {
		guard pagingNeighboursReachable else { return (nil, nil) }
		let items = effectivePagingItems
		func neighbour(_ index: Int?) -> OfflinePortraitPagingItem? {
			guard let index, items.indices.contains(index) else { return nil }
			return items[index]
		}
		return (neighbour(pagingReducer.previousIndex), neighbour(pagingReducer.nextIndex))
	}

	func showsFallbackDanmaku(enabled: Bool) -> Bool {
		!player.isFullscreenPresentationActive && enabled && offlineHasDanmaku
			&& playerShapeIsCurrent && !playerMountsNativeDanmaku(enabled: enabled)
	}

	var pagingSink: PlayerVerticalPagingCoordinator? {
		pagingNeighboursReachable ? pagingCoordinator : nil
	}

	private func installPagingHandlers() {
		pagingCoordinator.install(.init(
			canPagePrevious: { [weak self] in self?.pagingReducer.previousIndex != nil },
			begin: { [weak self] in self?.beginPagingDrag() ?? false },
			change: { [weak self] in self?.updatePagingDrag($0) },
			end: { [weak self] in self?.endPagingDrag($0, $1) },
			cancel: { [weak self] in self?.cancelPagingDrag() }
		))
	}

	private func resetPaging() {
		pagingLayoutRevision &+= 1
		if case .settling(let settlement) = pagingReducer.phase {
			pagingReducer.abandonSettlement(token: settlement.token)
		} else if pagingReducer.phase == .dragging, let settlement = pagingReducer.cancelDrag() {
			pagingReducer.abandonSettlement(token: settlement.token)
		}
		neighbourDrag.reconcileLayout(pagingReducer, playerOffset: dragOffsetBox)
	}

	var pagingNeighboursReachable: Bool {
		PortraitPagingPolicy.allowsVerticalPaging(
			on: .offlinePlayback,
			isImmersiveStage: showsInRouteOfflineImmersive,
			itemCount: activeOfflineQueue?.items.count ?? pagingContext.items.count
		) && isActiveOfflineRoute && !player.isFullscreenPresentationActive
	}

	var hostOwnsInlineSurface: Bool {
		PlayerDetailSurfacePolicy.hostOwnsInlineSurface(player: player, lease: ownerLease)
	}

	func updateStageViewport(_ size: CGSize, from id: UUID, division: OfflinePlayerLayout.Division? = nil,
							 hoverSplit: VideoDetailLayoutMetrics.HoverSplit? = nil,
							 canvas: VideoDetailLayoutMetrics.Canvas = .init()) {
		guard isAttached(id), isActiveOfflineRoute,
			  size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1,
			  !(DeviceCapability.supportsOrientationLock && player.isFullscreenPresentationActive) else { return }
		let wasSplit = isSplitLayout
		if self.canvas != canvas { self.canvas = canvas }
		if displayDivision != division { displayDivision = division }
		if self.hoverSplit != hoverSplit { self.hoverSplit = hoverSplit }
		if inlineContainerSize != size { inlineContainerSize = size }
		if isSplitLayout {
			if !wasSplit { resetPaging() }
		} else {
			updateImmersiveViewportSize(size)
		}
	}

	func updateImmersiveViewportSize(_ size: CGSize, from id: UUID) {
		guard isAttached(id), !isSplitLayout else { return }
		updateImmersiveViewportSize(size)
	}

	func updateImmersiveViewportSize(_ size: CGSize) {
		guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
		if DeviceCapability.supportsOrientationLock, player.isFullscreenPresentationActive { return }
		let rounded = CGSize(width: size.width.rounded(), height: size.height.rounded())
		guard immersiveViewportSize != rounded || pagingReducer.containerHeight != rounded.height else { return }
		if case .settling = pagingReducer.phase {
			resetPaging()
		} else {
			pagingLayoutRevision &+= 1
		}
		immersiveViewportSize = rounded
		pagingReducer.updateContainerHeight(rounded.height)
		pagingReducer.noteCoverResolution(width: rounded.width, height: rounded.height)
		neighbourDrag.reconcileLayout(pagingReducer, playerOffset: dragOffsetBox)
	}

	private func beginPagingDrag() -> Bool {
		guard ownsPlayback, pagingNeighboursReachable else { return false }
		let stageSize = offlineImmersiveStageSize
		pagingReducer.updateContainerHeight(stageSize.height)
		pagingReducer.noteCoverResolution(width: stageSize.width, height: stageSize.height)
		let began = pagingReducer.beginDrag()
		if began {
			dragOffsetBox.y = pagingReducer.offset
			neighbourDrag.move(to: pagingReducer.offset)
		}
		return began
	}

	private func updatePagingDrag(_ translation: CGFloat) {
		guard pagingReducer.phase == .dragging else { return }
		let offset = pagingReducer.dragOffset(for: translation)
		dragOffsetBox.y = offset
		neighbourDrag.move(to: offset)
		slotGeometry.controller?.scheduleSlotRefresh()
	}

	private func endPagingDrag(_ translation: CGFloat, _ predicted: CGFloat) {
		var next = pagingReducer
		guard let settlement = next.endDrag(
			translation: translation,
			predictedEndTranslation: predicted
		) else { return }
		settlePaging(next, token: settlement.token, duration: 0.24)
	}

	private func cancelPagingDrag() {
		var next = pagingReducer
		guard let settlement = next.cancelDrag() else { return }
		settlePaging(next, token: settlement.token, duration: 0.2)
	}

	private func settlePaging(_ next: PortraitPagingReducer, token: PortraitPagingToken, duration: Double) {
		guard mounted, ownsPlayback, pagingNeighboursReachable,
			  let controller = slotGeometry.controller else { return resetPaging() }
		let revision = pagingLayoutRevision
		controller.settle(duration: duration) {
			pagingReducer = next
			dragOffsetBox.y = next.offset
		} completion: { [weak self] in
			guard let self, self.pagingLayoutRevision == revision,
				  self.pagingReducer.settlement(for: token) != nil else { return }
			self.completePagingSettlement(token)
		}
	}

	private func completePagingSettlement(_ token: PortraitPagingToken) {
		let items = effectivePagingItems
		let switched = PortraitPagingSettlementDispatcher.complete(
			token: token,
			getReducer: { pagingReducer },
			setReducer: { pagingReducer = $0 },
			itemIDAtIndex: { index in
				items.indices.contains(index) ? items[index].downloadID : nil
			},
			handoff: {
				guard ownsPlayback, pagingNeighboursReachable, let settlement = pagingReducer.settlement(for: token),
					  case .switchPage(let targetIndex) = settlement.kind,
					  items.indices.contains(targetIndex),
					  let ownerLease,
					  validatedItem(for: items[targetIndex].downloadID) != nil
				else { return false }
				return player.beginPortraitPagingHandoff(lease: ownerLease)
			},
			activate: { _, targetDownloadID in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				player.portraitPureViewEnabled = false
				page.resetCollapse()
				dragOffsetBox.y = 0
				if activeOfflineQueue != nil {
					_ = player.jumpToPlaylistItem(id: targetDownloadID)
				} else {
					_ = activateDownload(id: targetDownloadID)
				}
			}
		)
		if !switched, pagingReducer.phase == .idle {
			dragOffsetBox.y = pagingReducer.offset
		}
	}
}

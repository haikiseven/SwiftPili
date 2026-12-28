import Foundation

@MainActor
final class OfflinePlayerPageActions {
	private var episodeTask: Task<Void, Never>?

	func cancelResolution() {
		episodeTask?.cancel()
		episodeTask = nil
	}

	func metadata(
		for item: DownloadedVideo, asset: OfflinePlaybackAsset, player: PlayerViewModel,
		queue: PlaybackQueueContext?, coordinator: AppCoordinator,
		hasOfflineDanmaku: Bool = false,
		hasOfflineSubtitles: Bool = false,
		canExport: Bool = false,
		onExport: (() -> Void)? = nil,
		deleteAfterWatching: Bool = false,
		onToggleDeleteAfterWatching: (() -> Void)? = nil,
		canDeleteLocal: Bool = false,
		onDeleteLocal: (() -> Void)? = nil,
		otherDownloads: [OfflineDiscoveryItem] = [],
		onSelectOtherDownload: ((String) -> Void)? = nil,
		isCurrent: @escaping @MainActor () -> Bool
	) -> OfflineMetadata {
		let destination = OfflineOriginalVideoDestination.resolve(for: item)
		let order = OfflinePlaylistOrderOption.current(
			playbackOrder: player.playbackOrder,
			playlistOrderMode: queue?.playlistOrderMode ?? PlaylistOrderMode.loadPreferred()
		)
		let ownerMid = item.ownerMid.flatMap { $0 > 0 ? $0 : nil }
		var data = OfflineMetadata(
			title: item.title, ownerName: asset.artist, qualityLabel: item.qualityLabel,
			fileSizeBytes: item.fileSizeBytes, isBangumi: item.resolvedIsBangumi,
			ownerAvatarURL: item.ownerAvatarURL,
			ownerMid: ownerMid,
			codecs: item.codecs,
			videoWidth: item.videoWidth,
			videoHeight: item.videoHeight,
			addedAt: item.addedAt,
			bvid: item.bvid,
			partTitle: item.partTitle,
			seasonTitle: item.seasonTitle,
			hasOfflineDanmaku: hasOfflineDanmaku,
			hasOfflineSubtitles: hasOfflineSubtitles,
			canExport: canExport,
			onExport: onExport,
			sleepTimerOption: player.sleepTimerOption,
			sleepTimerBadge: player.sleepTimerMenuBadge,
			onSelectSleepTimer: { option in
				guard isCurrent() else { return }
				player.setSleepTimer(option)
			},
			deleteAfterWatching: deleteAfterWatching,
			onToggleDeleteAfterWatching: onToggleDeleteAfterWatching,
			canDeleteLocal: canDeleteLocal,
			onDeleteLocal: onDeleteLocal,
			playlistQueue: queue, isPlaying: player.isPlaying, orderOption: order,
			onSelectOrderOption: { option in
				guard isCurrent() else { return }
				player.setOfflineOrder(option)
			},
			otherDownloads: otherDownloads,
			onSelectOtherDownload: onSelectOtherDownload
		)
		let folder = asset.videoURL.deletingLastPathComponent()
		let offlineChapters = PlayerChapterStore.shared.offlineChapters(for: folder)
		if !offlineChapters.isEmpty {
			data.chapters = offlineChapters
		} else if asset.aid > 0, asset.cid > 0 {
			data.chapters = PlayerChapterStore.shared.chapters(aid: asset.aid, cid: asset.cid)
		}
		if !data.chapters.isEmpty {
			data.onSelectChapter = { chapter in
				guard isCurrent() else { return }
				player.jumpToChapter(chapter)
			}
		}
		if let ownerMid, !item.resolvedIsBangumi {
			let ownerName = item.ownerName
			let ownerAvatar = item.ownerAvatarURL ?? ""
			data.onOpenOwner = {
				guard isCurrent() else { return }
				guard PlayerViewModel.resolvedDownloadNetworkPath()?.satisfied != false else {
					AppNoticeCenter.shared.showError(String(localized: "Connect to the internet to open this page."))
					return
				}
				UserSpaceSeedCache.seedProfile(mid: ownerMid, name: ownerName, face: ownerAvatar)
				coordinator.navigate(to: .userSpace(ownerMid))
			}
		}
		if let destination {
			data.onOpenOriginal = { [weak self] in
				guard let self, isCurrent() else { return }
				cancelResolution()
				guard PlayerViewModel.resolvedDownloadNetworkPath()?.satisfied != false else {
					player.showNotice(OfflinePlaybackPoint.failureMessage)
					return
				}
				let downloadID = item.id
				let open: @MainActor (Route, Int?) -> Void = { route, episodeID in
					guard isCurrent(), let origin = coordinator.activePlayerDestination,
						  case .offline = origin.route else { return }
					let point = OfflinePlaybackPoint(player: player)
					coordinator.navigate(to: route)
					guard let online = coordinator.activePlayerDestination, online != origin else { return }
					player.unregisterOfflineDanmakuDirectory(for: asset)
					coordinator.offlineHandoff.begin(.init(
						downloadID: downloadID, aid: asset.aid, cid: asset.cid, episodeID: episodeID,
						point: point, origin: origin, destination: online, coordinator: coordinator
					))
				}
				switch destination {
				case .video(let target):
					open(.videoDetail(target), nil)
				case .bangumiSeason(let seasonID):
					let episodeID = item.epId.flatMap { $0 > 0 ? $0 : nil }
						?? OfflineOriginalVideoDestination.parsedEpisodeID(from: item.bvid)
						?? DownloadStore.readPGCEpisodeID(folder: item.folderURL)
					open(.bangumiDetail(seasonID, zoom: .none), episodeID)
				case .bangumiEpisode(let episodeID):
					resolveEpisode(episodeID, player: player, isCurrent: isCurrent, open: open)
				}
			}
		}
		return data
	}

	private func resolveEpisode(
		_ id: Int, player: PlayerViewModel, isCurrent: @escaping @MainActor () -> Bool,
		open: @escaping @MainActor (Route, Int?) -> Void
	) {
		episodeTask = Task {
			let season = try? await PGCAPI.getSeason(seasonId: 0, episodeId: id)
			guard !Task.isCancelled, isCurrent() else { return }
			guard let seasonID = season?.seasonId, seasonID > 0 else {
				player.showNotice(OfflinePlaybackPoint.failureMessage)
				return
			}
			open(.bangumiDetail(seasonID, zoom: .none), id)
		}
	}
}

import Observation
import SwiftData
import UIKit

/// The directory contains all episodes. Only the playback queue is restricted to playable downloads.
@MainActor
enum OfflineEpisodes {
	static func matches(_ episode: BatchDownloadEpisodeItem, _ local: DownloadedVideo) -> Bool {
		// Older Bangumi downloads may have an ep-prefixed ID instead of the BV number.
		episode.id == local.id || (episode.aid > 0 && episode.cid > 0
			&& episode.aid == local.aid && episode.cid == local.cid)
	}

	static func present(from host: UIViewController, current: DownloadedVideo, downloads: [DownloadedVideo],
						onPlay: @escaping (String) -> Void) {
		guard let window = host.viewIfLoaded?.window, host.presentedViewController == nil,
			  host.libraryNavigationOwner?.presentedViewController == nil,
			  let context = current.modelContext, !current.isDeleted,
			  let snapshot = OfflineDetailSnapshot.load(for: current), !snapshot.episodes.isEmpty else { return }
		let page = VideoDetailPartsPageController()
		let directory = OfflineEpisodeDirectory(page: page, catalog: .shared(for: context),
												current: current, episodes: snapshot.episodes, onPlay: onPlay)
		page.onOfflineSelection = { id in directory.select(id) }
		directory.start(downloads: downloads)
		let nav = UINavigationController(rootViewController: page)
		let regular = PageNavigationSheet.usesRegularSizing(
			width: window.traitCollection.horizontalSizeClass,
			supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation
		)
		nav.overrideUserInterfaceStyle = host.traitCollection.userInterfaceStyle
		nav.modalPresentationStyle = regular ? .formSheet : .pageSheet
		nav.view.tintColor = .biliAccent
		if !regular { nav.sheetPresentationController?.detents = [.medium(), .large()] }
		nav.sheetPresentationController?.prefersGrabberVisible = true
		VideoDetailPartsPage.configureList(nav, regular: regular)
		host.present(nav, animated: true)
	}

	static func redownload(from host: UIViewController, item: DownloadedVideo) {
		guard item.modelContext != nil, !item.isDeleted, canPresent(host) else { return }
		let file = item.fileSnapshot
		guard editable(file), connected(replacing: true) else { return }
		let identity = DownloadsIdentity.current
		let message = String(localized: "The local copy will be removed before downloading again.")
		let alert = UIAlertController(title: String(localized: "Re-download"), message: message, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Re-download"), style: .destructive) { [weak host] _ in
			guard let host else { return }
			replace(file, item: item, identity: identity, host: host)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		host.present(alert, animated: true)
	}

	static func unavailable(from host: UIViewController, item: DownloadedVideo) {
		guard item.modelContext != nil, !item.isDeleted, canPresent(host) else { return }
		let file = item.fileSnapshot
		guard editable(file) else { return }
		let identity = DownloadsIdentity.current
		let alert = DownloadsAlerts.unavailable { [weak host] download in
			guard let host, host.viewIfLoaded?.window != nil, identity == .current,
				  item.modelContext != nil, !item.isDeleted, item.fileSnapshot == file,
				  !file.filesExist, editable(file) else { return }
			if download {
				replace(file, item: item, identity: identity, host: host)
			} else if !DownloadManager.shared.delete(item) {
				AppNoticeCenter.shared.showError(String(localized: "Download unavailable"))
			}
		}
		host.present(alert, animated: true)
	}

	private static func canPresent(_ host: UIViewController) -> Bool {
		host.viewIfLoaded?.window != nil && host.presentedViewController == nil && !host.isBeingDismissed
	}

	private static func editable(_ file: DownloadFileSnapshot) -> Bool {
		guard !DownloadExportCoordinator.shared.sourceIsLocked(downloadID: file.id) else {
			AppNoticeCenter.shared.showError(String(localized: "Download is being exported"))
			return false
		}
		return true
	}

	fileprivate static func connected(replacing: Bool, from host: UIViewController? = nil) -> Bool {
		guard PlayerViewModel.resolvedDownloadNetworkPath()?.satisfied == true else {
			let message = replacing
				? String(localized: "Reconnect to download this video.")
				: String(localized: "This episode is not downloaded. Connect to the internet to download it.")
			if let host, canPresent(host) {
				let alert = UIAlertController(title: String(localized: "Download unavailable"),
											  message: message, preferredStyle: .alert)
				alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
				host.present(alert, animated: true)
			} else {
				AppNoticeCenter.shared.showError(message)
			}
			return false
		}
		return true
	}

	private static func replace(_ file: DownloadFileSnapshot, item: DownloadedVideo,
								identity: DownloadsIdentity, host: UIViewController) {
		guard identity == .current, item.modelContext != nil, !item.isDeleted,
			  item.fileSnapshot == file, connected(replacing: true), editable(file) else { return }
		let manager = DownloadManager.shared
		let quality = item.qualityCode
		let episode = BatchDownloadEpisodeItem(
			aid: item.aid, bvid: item.bvid, cid: item.cid, epId: DownloadsView.resolvedBangumiEpId(for: item),
			indexLabel: "", title: item.title, durationSeconds: item.durationSeconds,
			coverURL: item.coverURL, ownerName: item.ownerName, ownerMid: item.ownerMid,
			ownerAvatarURL: item.ownerAvatarURL, isBangumi: item.isBangumi ?? item.resolvedIsBangumi,
			seasonId: item.seasonId, seasonTitle: item.seasonTitle,
			partIndex: item.partIndex, partTitle: item.partTitle
		)
		Task { [weak host] in
			// Check actual stream availability before removing a usable copy.
			if file.filesExist {
				do {
					manager.invalidateQualityCache(aid: episode.aid, cid: episode.cid)
					let qualities = try await manager.availableQualities(
						aid: episode.aid, cid: episode.cid, epId: episode.epId
					)
					guard qualities.contains(where: { $0.code == quality }) else {
						AppNoticeCenter.shared.showError(String(localized: "No downloadable stream for this quality."))
						return
					}
				} catch {
					AppNoticeCenter.shared.showError(error.localizedDescription)
					return
				}
			}
			guard !Task.isCancelled, host?.viewIfLoaded?.window != nil, identity == .current,
				  item.modelContext != nil, !item.isDeleted, item.fileSnapshot == file,
				  !manager.isActive(bvid: episode.bvid, cid: episode.cid),
				  connected(replacing: true), editable(file) else { return }
			guard manager.delete(item) else {
				AppNoticeCenter.shared.showError(String(localized: "Download unavailable"))
				return
			}
			await enqueue(episode, quality: quality)
		}
	}

	fileprivate static func enqueue(_ episode: BatchDownloadEpisodeItem, quality: Int) async {
		let manager = DownloadManager.shared
		await manager.startDownload(
			aid: episode.aid, cid: episode.cid, bvid: episode.bvid,
			title: episode.downloadTitle, coverURL: episode.coverURL,
			ownerName: episode.ownerName, durationSeconds: episode.durationSeconds,
			quality: quality, epId: episode.epId, ownerMid: episode.ownerMid,
			ownerAvatarURL: episode.ownerAvatarURL, isBangumi: episode.isBangumi,
			seasonId: episode.seasonId, seasonTitle: episode.seasonTitle,
			partIndex: episode.partIndex, partTitle: episode.partTitle
		)
		if manager.isActive(bvid: episode.bvid, cid: episode.cid) {
			AppNoticeCenter.shared.show(String(localized: "Download started"), style: .success)
		}
	}
}

@MainActor
private final class OfflineEpisodeDirectory {
	private weak var page: VideoDetailPartsPageController?
	private let catalog: DownloadCatalog
	private let identity = DownloadsIdentity.current
	private let currentID: String
	private let title: String
	private let quality: Int
	private let episodes: [BatchDownloadEpisodeItem]
	private let onPlay: (String) -> Void
	private var local: [String: DownloadedVideo] = [:]
	private var broken: Set<String> = []
	private var tasks: [String: UIKitVideoEpisodeItem.OfflineAction] = [:]
	private var validation: Task<Void, Never>?

	init(page: VideoDetailPartsPageController, catalog: DownloadCatalog, current: DownloadedVideo,
		 episodes: [BatchDownloadEpisodeItem], onPlay: @escaping (String) -> Void) {
		self.page = page
		self.catalog = catalog
		self.episodes = episodes
		currentID = current.id
		title = current.resolvedSeasonTitle ?? String(localized: "Parts")
		quality = current.qualityCode
		self.onPlay = onPlay
	}

	func start(downloads: [DownloadedVideo]) {
		observeTasks()
		observeLibrary(initial: downloads)
	}

	private func observeTasks() {
		let pending = withObservationTracking {
			DownloadManager.shared.active
		} onChange: { [weak self] in
			Task { @MainActor in self?.observeTasks() }
		}
		let next = Dictionary(pending.map { ($0.id, $0.phase.isResumable
			? UIKitVideoEpisodeItem.OfflineAction.retry : .downloading) }, uniquingKeysWith: { first, _ in first })
		guard tasks != next else { return }
		tasks = next
		render()
	}

	private func observeLibrary(initial: [DownloadedVideo]? = nil) {
		let records = withObservationTracking {
			catalog.items
		} onChange: { [weak self] in
			Task { @MainActor in self?.observeLibrary() }
		}
		let downloads = (initial ?? records).filter { $0.modelContext != nil && !$0.isDeleted }
		let byID = Dictionary(downloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
		let byCID = Dictionary(downloads.map { ($0.cid, $0) }, uniquingKeysWith: { first, _ in first })
		local.removeAll(keepingCapacity: true)
		for episode in episodes {
			if let item = byID[episode.id] ?? byCID[episode.cid], OfflineEpisodes.matches(episode, item) {
				local[episode.id] = item
			}
		}
		broken.removeAll()
		render()
		validation?.cancel()
		let snapshots = local.mapValues(\.fileSnapshot)
		validation = Task { [weak self] in
			guard let valid = try? await DownloadFileSnapshot.validSnapshots(in: Array(snapshots.values)),
				  !Task.isCancelled, let self else { return }
			broken = Set(snapshots.compactMap { valid.contains($0.value) ? nil : $0.key })
			if !broken.isEmpty { render() }
		}
	}

	private func render() {
		guard let page else { return }
		let items = episodes.map { episode -> UIKitVideoEpisodeItem in
			let video = local[episode.id].flatMap { $0.modelContext != nil && !$0.isDeleted ? $0 : nil }
			let available = video != nil && !broken.contains(episode.id)
			let duration = video?.durationSeconds ?? episode.durationSeconds
			let text = duration > 0 ? FormatUtils.duration(duration) : nil
			let kind: UIKitVideoEpisodeItem.Kind
			if episode.isBangumi == true {
				kind = .seasonEpisode(badge: episode.indexLabel, title: episode.title,
									  metaText: episode.indexLabel, coverURL: nil, durationText: text)
			} else {
				kind = .part(badge: episode.indexLabel, title: episode.title, subtitle: episode.title,
							 showsGridSubtitle: true, durationText: text)
			}
			return UIKitVideoEpisodeItem(
				id: episode.id, isCurrent: video?.id == currentID, kind: kind,
				offlineAction: available ? nil : tasks[episode.id] ?? .download,
				localCover: episode.isBangumi == true ? video.flatMap { OfflineDetailSnapshot.coverURL(for: $0) } : nil
			)
		}
		let key = VideoEpisodeDrawerDisplayMode.storageKey
		let mode = UserDefaults.standard.string(forKey: key).flatMap(VideoEpisodeDrawerDisplayMode.init(rawValue:))
		page.update(source: .offline(title: title, episodes: items), mode: mode ?? .list, onMode: {
			UserDefaults.standard.set($0.rawValue, forKey: key)
		}, onFinish: { [weak page] _ in page?.navigationController?.dismiss(animated: true) })
	}

	func select(_ id: String) {
		guard let page, let nav = page.navigationController, !nav.isBeingDismissed,
			  identity == .current, let episode = episodes.first(where: { $0.id == id }) else { return }
		let presenter = (page.presentedViewController as? UISearchController) ?? page as UIViewController
		guard presenter.presentedViewController == nil else { return }
		if let video = local[id], video.modelContext != nil, !video.isDeleted {
			guard video.filesExist else {
				OfflineEpisodes.unavailable(from: presenter, item: video)
				return
			}
			let selected = video.id
			page.tearDown()
			nav.dismiss(animated: true) { [onPlay] in onPlay(selected) }
			return
		}
		let manager = DownloadManager.shared
		let task = manager.active.first { $0.id == id }
		if let task, !task.phase.isResumable {
			AppNoticeCenter.shared.showError(String(localized: "Download in progress"))
			return
		}
		guard OfflineEpisodes.connected(replacing: false, from: presenter) else { return }
		let action = task == nil ? String(localized: "Download") : String(localized: "Retry download")
		let alert = UIAlertController(title: episode.downloadTitle,
									  message: PlayerViewModel.qualityLabel(for: quality), preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: action, style: .default) { [weak self] _ in
			Task { @MainActor [weak self] in
				guard let self, pageIsVisible, identity == .current, OfflineEpisodes.connected(replacing: false),
					  !DownloadExportCoordinator.shared.sourceIsLocked(downloadID: id),
					  !catalog.items.contains(where: { OfflineEpisodes.matches(episode, $0) }) else { return }
				if manager.isActive(bvid: episode.bvid, cid: episode.cid) {
					manager.retry(id: id)
				} else {
					await OfflineEpisodes.enqueue(episode, quality: quality)
				}
			}
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		presenter.present(alert, animated: true)
	}

	private var pageIsVisible: Bool {
		page?.viewIfLoaded?.window != nil && page?.navigationController?.isBeingDismissed == false
	}
}

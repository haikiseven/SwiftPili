import Observation
import UIKit

struct WatchLaterPage: LibraryPageSource {
	private let model: WatchLaterListModel
	let coordinator: AppCoordinator

	init(coordinator: AppCoordinator, fetch: @escaping @MainActor () async throws -> WatchLaterResult = {
		try LibraryReadSession.current().validate()
		return try await UserAPI.getWatchLater(ps: 100)
	}) {
		self.coordinator = coordinator
		model = WatchLaterListModel(fetch: fetch)
	}

	private var trimmedQuery: String {
		model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private var filteredItems: [WatchLaterResult.WatchLaterItem] {
		let query = trimmedQuery
		guard !query.isEmpty else { return model.items }
		return model.items.filter {
			$0.title.localizedCaseInsensitiveContains(query)
				|| ($0.owner?.name.localizedCaseInsensitiveContains(query) ?? false)
		}
	}

	private func sections(for visible: [WatchLaterResult.WatchLaterItem]) -> [MineLibraryRowSection] {
		guard !visible.isEmpty else { return [] }
		let isMenuEnabled = !model.isBusy
		let cardItems = visible.map { Self.card(for: $0, menuEnabled: isMenuEnabled) }
		return [MineLibraryRowSection(id: "watchLater", title: nil, items: cardItems)]
	}

	static func card(for item: WatchLaterResult.WatchLaterItem, menuEnabled: Bool) -> MineLibraryCardItem {
		let primary = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
		let title = primary.isEmpty ? String(localized: "Video") : primary
		let author = item.owner?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let footer: UIKitRowVideoCell.FooterMode
		if let stat = item.stat, !item.isUnavailable, stat.view >= 0 || stat.danmaku >= 0 {
			footer = .stats(play: stat.view >= 0 ? stat.view : nil, danmaku: stat.danmaku >= 0 ? stat.danmaku : nil)
		} else {
			footer = .none
		}
		return MineLibraryCardItem(
			id: .int(item.id), title: title, sources: VideoCoverSources(widescreen: item.pic),
			duration: item.duration ?? 0, subtitle: author.isEmpty || author == title ? nil : author,
			footer: footer, watchProgress: item.watchProgressFraction, isSelectable: !item.isUnavailable,
			statusBadge: item.isUnavailable ? String(localized: "Unavailable") : nil, statusBadgeStyle: .warning,
			hasTrailingMenu: true, trailingMenuAccessibilityLabel: String(localized: "More actions for \(title)"),
			isTrailingMenuEnabled: menuEnabled, allowsSwipeDelete: menuEnabled, swipeDeleteTitle: String(localized: "Remove")
		)
	}

	var page: LibraryPage {
		let visible = filteredItems
		let visibleSections = sections(for: visible)
		return LibraryPage(
			sections: visibleSections,
			state: model.needsLogin ? .loginRequired : .watchLater(
				hasItems: !model.items.isEmpty, hasVisibleItems: !visibleSections.isEmpty, query: trimmedQuery,
				loaded: model.hasLoaded, busy: model.isBusy, error: model.loadError
			),
			loadingTitle: String(localized: "Watch Later"),
			query: model.searchText, onSearch: { model.searchText = $0 },
			toolbar: .watchLater(
				canPlay: !model.isBusy && visible.contains { !$0.isUnavailable && routeTarget($0) != nil },
				canManage: !model.isBusy && !model.items.isEmpty,
				hasWatched: model.items.contains(where: \.isWatched),
				play: playAll, removeWatched: { model.startAction(.removeWatched) },
				clear: { model.startAction(.clearAll) }
			),
			notice: model.notice, error: model.actionError, clearError: model.clearActionError,
			onRetry: {
				if model.needsLogin { coordinator.presentLogin(); return }
				Task { await model.reload() }
			},
			onSelectItem: { id in
				guard case .int(let aid) = id,
					  let item = model.items.first(where: { $0.id == aid }),
					  !item.isUnavailable,
					  let target = routeTarget(item) else { return }
				coordinator.navigateToVideo(target)
			},
			onSelectItemWithZoom: { id, zoom in
				guard case .int(let aid) = id,
					  let item = model.items.first(where: { $0.id == aid }),
					  !item.isUnavailable,
					  let target = routeTarget(item) else { return }
				coordinator.navigateToVideo(zoom.id.map(target.opening(from:)) ?? target)
			},
			makeMenu: { id, sourceView, page in
				guard !model.isBusy,
					  case .int(let aid) = id,
					  let item = model.items.first(where: { $0.id == aid }) else {
					return nil
				}
				return makeItemMenu(for: item, sourceView: sourceView, page: page)
			},
			onSwipeDelete: { id in
				guard case .int(let aid) = id else { return }
				model.startAction(.remove(aid))
			}
		)
	}

	func refresh() async { await model.reload() }
	func loadOnAppearance() async { await model.reload() }

	func clearNotice(_ id: UUID) {
		if model.notice?.id == id { model.notice = nil }
	}

	private func videoURL(for item: WatchLaterResult.WatchLaterItem) -> URL? {
		if let bvid = item.bvid, !bvid.isEmpty {
			return URL(string: "https://www.bilibili.com/video/\(bvid)")
		}
		return URL(string: "https://www.bilibili.com/video/av\(item.aid)")
	}

	private func makeItemMenu(
		for item: WatchLaterResult.WatchLaterItem,
		sourceView: UIView?, page: LibraryPageController
	) -> UIMenu {
		var children: [UIMenuElement] = []

		if !item.isUnavailable, let url = videoURL(for: item) {
			children.append(UIAction(
				title: ContentActionKind.share.title,
				image: UIImage(systemName: ContentActionKind.share.symbol())
			) { [weak sourceView] _ in
				let source = SwiftPiliLinkActivityItemSource(
					url: url,
					title: item.title,
					uploader: item.owner?.name ?? ""
				)
				ActivitySharePresenter.present(items: [source], sourceView: sourceView)
			})
			children.append(UIAction(
				title: String(localized: "Copy Link"),
				image: UIImage(systemName: "link")
			) { _ in
				UIPasteboard.general.url = url
				model.notice = ToastMessage(text: String(localized: "Copied"), style: .success)
			})
			children.append(UIAction(
				title: String(localized: "Add to Favorites"),
				image: UIImage(systemName: ContentActionKind.favorite.symbol())
			) { [weak page, model] _ in
				guard let page, model.isCurrentSource, !model.isBusy,
					  let mid = AuthManager.shared.dedeUserID.flatMap(Int.init), mid > 0 else { return }
				page.presentFolderSheet(FavoriteFolderPickerController(
					isCurrent: { model.isCurrentSource },
					load: { try await UserAPI.getFavorites(mid: mid).list ?? [] },
					save: { folderID in
						_ = try await VideoAPI.dealFavorite(aid: item.aid, addIds: [folderID], delIds: [])
					},
					onSaved: { model.notice = ToastMessage(text: String(localized: "Saved"), style: .success) }
				))
			})
		}

		if let mid = item.owner?.mid, mid > 0 {
			children.append(UIAction(
				title: String(localized: "View Uploader"),
				image: UIImage(systemName: "person.crop.circle")
			) { _ in
				coordinator.navigate(to: .userSpace(mid))
			})
		}

		children.append(UIAction(
			title: String(localized: "Remove from Watch Later"),
			image: UIImage(systemName: "trash"),
			attributes: .destructive
		) { [weak page, weak sourceView, model] action in
			guard !model.isBusy else { return }
			page?.confirm(title: item.title, action: action.title, source: sourceView) {
				model.startAction(.remove(item.aid))
			}
		})

		return UIMenu(children: children)
	}

	private var playableEntries: [PlaylistQueueEntry] {
		filteredItems.compactMap { item in
			guard !item.isUnavailable, let target = routeTarget(item) else { return nil }
			return PlaylistQueueEntry(
				aid: item.aid,
				bvid: item.bvid,
				cid: nil,
				title: item.title,
				artist: item.owner?.name ?? "",
				coverURL: item.pic.isEmpty ? nil : item.pic,
				duration: item.duration.map(TimeInterval.init),
				isPortraitHint: nil,
				routeTarget: target
			)
		}
	}

	private func playAll() {
		let entries = playableEntries
		guard !entries.isEmpty else { return }
		_ = PlaylistQueueLauncher.shared.launch(
			playlistName: String(localized: "Watch Later"),
			entries: entries,
			coordinator: coordinator
		)
	}

	private func routeTarget(_ item: WatchLaterResult.WatchLaterItem) -> VideoRouteTarget? {
		.make(
			bvid: item.bvid,
			aid: item.aid,
			title: item.title,
			coverURL: item.pic,
			ownerName: item.owner?.name ?? "",
			durationSeconds: item.duration ?? 0,
			isPortraitHint: item.dimension?.isPortrait,
			aspectRatioHint: item.dimension?.effectiveAspectRatio
		)
	}
}

@MainActor
@Observable
private final class WatchLaterListModel {
	private let fetch: @MainActor () async throws -> WatchLaterResult

	init(fetch: @escaping @MainActor () async throws -> WatchLaterResult) {
		self.fetch = fetch
	}

	var searchText = ""
	enum Action {
		case remove(Int)
		case removeWatched
		case clearAll
	}

	private enum Request: Equatable {
		case load(UUID)
		case action(UUID)
	}

	private(set) var items: [WatchLaterResult.WatchLaterItem] = []
	var isBusy: Bool { loadRequestID != nil || actionID != nil }
	private(set) var hasLoaded = false
	private(set) var needsLogin = false
	private(set) var loadError: String?
	private(set) var actionError: String?
	var notice: ToastMessage?
	private var loadRequestID: UUID?
	private var actionID: UUID?
	@ObservationIgnored private var loadWork: Task<Void, Never>?
	private let accountRevision = AccountManager.shared.identityRevision
	private let accountID = AccountManager.shared.activeMid
	private let sessionGeneration = AuthManager.shared.sessionGeneration

	var isCurrentSource: Bool {
		AccountManager.shared.identityRevision == accountRevision
			&& AccountManager.shared.activeMid == accountID
			&& AuthManager.shared.dedeUserID == accountID
			&& AuthManager.shared.sessionGeneration == sessionGeneration
	}

	func clearActionError() { actionError = nil }

	func reload() async {
		guard !Task.isCancelled, isCurrentSource, actionID == nil else { return }
		guard loadRequestID == nil || loadWork?.isCancelled == true else { return }
		loadWork?.cancel()
		let requestID = UUID()
		loadRequestID = requestID
		let work = Task { await fetchList(for: .load(requestID)) }
		loadWork = work
		defer {
			if loadRequestID == requestID {
				loadRequestID = nil
				loadWork = nil
			}
		}
		await withTaskCancellationHandler {
			await work.value
		} onCancel: {
			work.cancel()
		}
	}

	func startAction(_ action: Action) {
		guard isCurrentSource, !isBusy else { return }
		if case .remove(let aid) = action, !items.contains(where: { $0.aid == aid }) { return }
		let requestID = UUID()
		actionID = requestID
		actionError = nil
		Task {
			defer { if actionID == requestID { actionID = nil } }
			let request = Request.action(requestID)
			guard isCurrent(request) else { return }
			do {
				try await perform(action)
				guard isCurrent(request) else { return }
				await publishAccepted(action, for: request)
			} catch {
				guard isCurrent(request), shouldPresent(error) else { return }
				actionError = error.localizedDescription
				PlayerLog.log("[WatchLater] action failed: \(error)")
			}
		}
	}

	private func perform(_ action: Action) async throws(BiliError) {
		switch action {
		case .remove(let aid): _ = try await UserAPI.removeFromWatchLater(aid: aid)
		case .removeWatched: _ = try await UserAPI.removeWatchedFromWatchLater()
		case .clearAll: _ = try await UserAPI.clearWatchLater()
		}
	}

	private func publishAccepted(_ action: Action, for request: Request) async {
		guard isCurrent(request) else { return }
		switch action {
		case .remove(let aid):
			let removedItem = items.first { $0.aid == aid }
			items.removeAll { $0.aid == aid }
			if let removedItem,
			   let identifier = SpotlightIndexManager.videoIdentifier(
				   bvid: removedItem.bvid,
				   aid: removedItem.aid
			   ) {
				Task { await SpotlightIndexManager.shared.removeItem(identifier: identifier) }
			}
			notice = ToastMessage(text: String(localized: "Removed"), style: .success)
		case .removeWatched:
			await fetchList(for: request)
			notice = ToastMessage(text: String(localized: "Removed"), style: .success)
		case .clearAll:
			items = []
			hasLoaded = true
			loadError = nil
			Task { await SpotlightIndexManager.shared.clearDomain(.watchLater) }
			notice = ToastMessage(text: String(localized: "Cleared"), style: .success)
		}
	}

	private func fetchList(for request: Request) async {
		guard isCurrent(request) else { return }
		loadError = nil
		do {
			let result = try await fetch()
			guard isCurrent(request) else { return }
			guard let list = result.list else {
				throw BiliError.decodingFailed(DecodingError.dataCorrupted(.init(
					codingPath: [], debugDescription: "Missing watch-later list"
				)))
			}
			items = list
			needsLogin = false
			hasLoaded = true
			Task { await SpotlightIndexManager.shared.indexWatchLaterItems(list, replaceDomain: true) }
		} catch {
			guard isCurrent(request), shouldPresent(error) else { return }
			needsLogin = LibraryReadSession.requiresLogin(error)
			if needsLogin {
				items = []
				return
			}
			loadError = error.localizedDescription
			PlayerLog.log("[WatchLater] load failed: \(error)")
		}
	}

	private func shouldPresent(_ error: any Error) -> Bool {
		!(error is CancellationError)
			&& (error as? BiliError)?.isCancellation != true
	}

	private func isCurrent(_ request: Request) -> Bool {
		guard !Task.isCancelled, isCurrentSource else { return false }
		switch request {
		case .load(let requestID): return loadRequestID == requestID
		case .action(let requestID): return actionID == requestID
		}
	}
}

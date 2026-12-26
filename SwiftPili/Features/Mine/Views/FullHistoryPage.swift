import Observation
import UIKit

struct FullHistoryPage: LibraryPageSource {
	private let model = FullHistoryListModel()
	let coordinator: AppCoordinator
	private let historyPrivacy = HistoryPrivacyStore.shared

	private var trimmedQuery: String {
		model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private var filteredItems: [HistoryResult.HistoryItem] {
		let query = trimmedQuery
		guard !query.isEmpty else { return model.items }
		return model.items.filter {
			$0.title.localizedCaseInsensitiveContains(query)
				|| $0.authorName.localizedCaseInsensitiveContains(query)
				|| ($0.kind == .bangumi && $0.attribution.localizedCaseInsensitiveContains(query))
		}
	}

	private var sections: [MineLibraryRowSection] {
		let isMenuEnabled = !model.isMutating
		let query = trimmedQuery
		let revision = model.itemsRevision
		let minute = Int(Date.now.timeIntervalSince1970 / 60)
		if let cached = model.cachedSections, cached.revision == revision, cached.query == query,
		   cached.minute == minute, cached.enabled == isMenuEnabled { return cached.sections }
		let cards = filteredItems.map { Self.card(for: $0, menuEnabled: isMenuEnabled) }
		let result = cards.isEmpty ? [] : [MineLibraryRowSection(id: "history", title: nil, items: cards)]
		model.cachedSections = (revision, query, minute, isMenuEnabled, result)
		return result
	}

	static func card(for item: HistoryResult.HistoryItem, menuEnabled: Bool) -> MineLibraryCardItem {
		let primary = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
		let series = item.attribution.trimmingCharacters(in: .whitespacesAndNewlines)
		let title = primary.isEmpty ? (series.isEmpty ? item.kind.label : series) : primary
		let credit = series.isEmpty || series == title
			? item.authorName.trimmingCharacters(in: .whitespacesAndNewlines) : series
		let hasCredit = !credit.isEmpty && credit != title
		let time = item.viewAt > 0 ? FormatUtils.timeAgo(from: item.viewAt) : nil
		let badge = item.badge?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let progress = item.duration > 0 && item.progress != 0
			? FormatUtils.historyProgressFraction(progress: item.progress, duration: item.duration) : nil
		return MineLibraryCardItem(
			id: .string(item.id), title: title, sources: HistoryItemRouting.coverSources(for: item),
			duration: item.duration, subtitle: hasCredit ? credit : time,
			footer: hasCredit ? time.map { .text($0) } ?? .none : .none,
			watchProgress: progress,
			statusBadge: badge.isEmpty ? (item.kind == .video ? nil : item.kind.label) : badge,
			hasTrailingMenu: true, trailingMenuAccessibilityLabel: String(localized: "More actions for \(title)"),
			isTrailingMenuEnabled: menuEnabled, allowsSwipeDelete: menuEnabled, swipeDeleteTitle: String(localized: "Delete")
		)
	}

	var page: LibraryPage {
		let visibleSections = sections
		return LibraryPage(
			sections: visibleSections,
			state: .history(
				hasItems: !model.items.isEmpty, hasVisibleItems: !visibleSections.isEmpty, query: trimmedQuery,
				loaded: model.hasLoaded, loading: model.isLoadingForFooter, hasMore: model.hasMore, error: model.loadError
			),
			loadingTitle: String(localized: "Watch History"),
			query: model.searchText, onSearch: { model.searchText = $0 },
			toolbar: .history(
				paused: historyPrivacy.isPaused, updating: historyPrivacy.isUpdating,
				canClear: !model.isMutating && !model.items.isEmpty,
				toggle: togglePrivacy, clear: model.clearHistory
			),
			notice: model.notice, error: model.actionError, clearError: model.clearActionError,
			history: LibraryPageHistoryHeader(
				kind: model.selectedKind, paused: historyPrivacy.isPaused, updating: historyPrivacy.isUpdating,
				onSelect: { kind in Task { await model.selectKind(kind) } },
				onResume: { Task { _ = await historyPrivacy.setPaused(false) } },
				onContinue: { Task { await model.loadMore() } }
			),
			onNearEndAppear: {
				guard trimmedQuery.isEmpty else { return }
				Task { await model.loadMore() }
			},
			onRetry: { Task { await model.retry() } },
			onSelectItem: { id in
				guard case .string(let key) = id,
					  let item = model.items.first(where: { $0.id == key }) else { return }
				HistoryItemRouting.open(item, in: coordinator, account: model.account)
			},
			onSelectItemWithZoom: { id, zoom in
				guard case .string(let key) = id,
					  let item = model.items.first(where: { $0.id == key }) else { return }
				HistoryItemRouting.open(item, in: coordinator, account: model.account, zoom: zoom)
			},
			makeMenu: { id, sourceView, _ in
				guard !model.isMutating, case .string(let key) = id,
					  let item = model.items.first(where: { $0.id == key }) else { return nil }
				return makeItemMenu(for: item, sourceView: sourceView)
			},
			onSwipeDelete: { id in
				guard case .string(let key) = id,
					  let item = model.items.first(where: { $0.id == key }) else { return }
				model.deleteItem(item)
			}
		)
	}

	func clearNotice(_ id: UUID) {
		if model.notice?.id == id { model.notice = nil }
	}

	func refresh() async { await model.refresh() }

	func loadOnAppearance() async {
		async let cloudSync: () = historyPrivacy.syncFromCloud()
		if !model.hasLoaded { await model.loadMore() }
		_ = await cloudSync
		if historyPrivacy.isPaused {
			await SpotlightIndexManager.shared.clearDomain(.history)
		}
	}

	private func togglePrivacy() {
		Task {
			let next = !historyPrivacy.isPaused
			guard await historyPrivacy.setPaused(next) else { return }
			if next { Task { await SpotlightIndexManager.shared.clearDomain(.history) } }
			model.notice = ToastMessage(
				text: next ? String(localized: "Watch history paused") : String(localized: "Watch history resumed"),
				style: .success
			)
		}
	}

	private func videoURL(for item: HistoryResult.HistoryItem) -> URL? {
		HistoryItemRouting.shareURL(for: item)
	}

	private func makeItemMenu(
		for item: HistoryResult.HistoryItem,
		sourceView: UIView?
	) -> UIMenu {
		var children: [UIMenuElement] = []

		if let url = videoURL(for: item) {
			children.append(UIAction(
				title: ContentActionKind.share.title,
				image: UIImage(systemName: ContentActionKind.share.symbol())
			) { [weak sourceView] _ in
				let source = SwiftPiliLinkActivityItemSource(
					url: url,
					title: item.title,
					uploader: item.authorName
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
		}

		if item.kind == .video, item.kid > 0 {
			children.append(UIAction(
				title: String(localized: "Watch Later"),
				image: UIImage(systemName: "clock")
			) { _ in
				model.addToWatchLater(item)
			})
		}

		if item.authorMid > 0 {
			children.append(UIAction(
				title: String(localized: "View Uploader"),
				image: UIImage(systemName: "person.crop.circle")
			) { _ in
				coordinator.navigate(to: .userSpace(item.authorMid))
			})
		}

		children.append(UIAction(
			title: String(localized: "Delete from History"),
			image: UIImage(systemName: "trash"),
			attributes: .destructive
		) { _ in
			model.deleteItem(item)
		})

		return UIMenu(children: children)
	}
}

@MainActor
@Observable
private final class FullHistoryListModel {
	var searchText = ""
	private(set) var items: [HistoryResult.HistoryItem] = [] {
		didSet { itemsRevision &+= 1 }
	}
	private(set) var itemsRevision: UInt64 = 0
	@ObservationIgnored var cachedSections: (revision: UInt64, query: String, minute: Int, enabled: Bool,
											 sections: [MineLibraryRowSection])?
	private(set) var selectedKind: HistoryItemKind = .all
	var isLoading: Bool { loadRequestID != nil }
	var isLoadingForFooter: Bool { loadRequestID != nil && (!activeLoadIsRefresh || items.isEmpty) }
	var isMutating: Bool { mutationID != nil }
	private(set) var hasLoaded = false
	private(set) var loadError: String?
	private(set) var actionError: String?
	var notice: ToastMessage?
	private var cursor: HistoryResult.HistoryCursor?
	private var seenCursors: Set<HistoryResult.HistoryCursor> = []
	private(set) var hasMore = true
	private var lastFailureWasRefresh = false
	private var activeLoadIsRefresh = false
	private var loadRequestID: UUID?
	private var mutationID: UUID?
	@ObservationIgnored private var loadWork: Task<Void, Never>?
	let account = BlocklistManager.AccountSource.capture()

	private var isCurrentSource: Bool {
		account != nil && account == BlocklistManager.AccountSource.capture()
	}

	func clearActionError() { actionError = nil }

	func deleteItem(_ item: HistoryResult.HistoryItem) {
		guard isCurrentSource, !isMutating else { return }
		let token = UUID()
		mutationID = token
		actionError = nil
		Task {
			defer { if mutationID == token { mutationID = nil } }
			do {
				_ = try await UserAPI.deleteHistoryItem(kid: item.kid, business: item.historyBusiness)
				guard !Task.isCancelled, isCurrentSource, mutationID == token else { return }
				items.removeAll { $0.id == item.id }
				if let identifier = SpotlightIndexManager.historyItemIdentifier(for: item) {
					Task { await SpotlightIndexManager.shared.removeItem(identifier: identifier) }
				}
				notice = ToastMessage(text: String(localized: "Removed"), style: .success)
			} catch {
				guard !Task.isCancelled, isCurrentSource, mutationID == token,
					  !(error is CancellationError),
					  (error as? BiliError)?.isCancellation != true else { return }
				actionError = error.localizedDescription
			}
		}
	}

	func clearHistory() {
		guard isCurrentSource, !isMutating else { return }
		let token = UUID()
		mutationID = token
		actionError = nil
		Task {
			defer { if mutationID == token { mutationID = nil } }
			do {
				_ = try await UserAPI.clearHistory()
				guard !Task.isCancelled, isCurrentSource, mutationID == token else { return }
				items = []
				cursor = nil
				hasMore = false
				hasLoaded = true
				loadError = nil
				Task { await SpotlightIndexManager.shared.clearDomain(.history) }
				notice = ToastMessage(text: String(localized: "History Cleared"), style: .success)
			} catch {
				guard !Task.isCancelled, isCurrentSource, mutationID == token,
					  !(error is CancellationError),
					  (error as? BiliError)?.isCancellation != true else { return }
				actionError = error.localizedDescription
			}
		}
	}

	func addToWatchLater(_ item: HistoryResult.HistoryItem) {
		guard isCurrentSource, !isMutating, item.kid > 0 else { return }
		let token = UUID()
		mutationID = token
		actionError = nil
		Task {
			defer { if mutationID == token { mutationID = nil } }
			do {
				_ = try await UserAPI.addToWatchLater(aid: item.kid)
				guard !Task.isCancelled, isCurrentSource, mutationID == token else { return }
				notice = ToastMessage(text: String(localized: "Added to Watch Later"), style: .success)
			} catch {
				guard !Task.isCancelled, isCurrentSource, mutationID == token,
					  !(error is CancellationError),
					  (error as? BiliError)?.isCancellation != true else { return }
				actionError = error.localizedDescription
			}
		}
	}

	func selectKind(_ kind: HistoryItemKind) async {
		guard selectedKind != kind else { return }
		selectedKind = kind
		items = []
		cursor = nil
		hasMore = true
		hasLoaded = false
		loadError = nil
		await refresh()
	}

	func refresh() async {
		guard !Task.isCancelled, isCurrentSource else { return }
		loadWork?.cancel()
		let requestID = UUID()
		let previousError = loadError
		let previousFailureWasRefresh = lastFailureWasRefresh
		activeLoadIsRefresh = true
		loadRequestID = requestID
		loadError = nil
		lastFailureWasRefresh = false
		let work = Task { await fetchPage(requestID, cursor: .initial, replaces: true) }
		loadWork = work
		defer {
			if loadRequestID == requestID {
				activeLoadIsRefresh = false
				loadRequestID = nil
				loadWork = nil
				if Task.isCancelled, !hasLoaded, items.isEmpty, loadError == nil {
					loadError = previousError
					lastFailureWasRefresh = previousFailureWasRefresh
				}
			}
		}
		await withTaskCancellationHandler {
			await work.value
		} onCancel: {
			work.cancel()
		}
	}

	func retry() async {
		if lastFailureWasRefresh {
			await refresh()
		} else {
			await loadMore(retrying: true)
		}
	}

	func loadMore(retrying: Bool = false) async {
		guard !Task.isCancelled, isCurrentSource, hasMore,
			  loadError == nil || retrying else { return }
		guard loadRequestID == nil || loadWork?.isCancelled == true else { return }
		loadWork?.cancel()
		let requestID = UUID()
		let requestedCursor = cursor ?? .initial
		activeLoadIsRefresh = false
		loadRequestID = requestID
		loadError = nil
		lastFailureWasRefresh = false
		let work = Task {
			await fetchPage(requestID, cursor: requestedCursor, replaces: false)
		}
		loadWork = work
		defer {
			if loadRequestID == requestID {
				activeLoadIsRefresh = false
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

	private func fetchPage(
		_ requestID: UUID,
		cursor requestedCursor: HistoryResult.HistoryCursor,
		replaces: Bool
	) async {
		guard isCurrent(requestID) else { return }
		do {
			let kind = selectedKind
			let result = try await UserAPI.getHistory(cursor: requestedCursor, kind: kind)
			guard isCurrent(requestID) else { return }
			guard let rawPage = result.list else {
				throw BiliError.decodingFailed(DecodingError.dataCorrupted(.init(
					codingPath: [], debugDescription: "Missing history list"
				)))
			}
			let page = rawPage.filter { kind == .all || $0.kind == kind }
			if replaces {
				seenCursors.removeAll()
				items = FeedCollectionPolicy.replaceDeduplicated(page, id: \.id)
			} else {
				FeedCollectionPolicy.appendDeduplicated(to: &items, incoming: page, id: \.id)
			}
			seenCursors.insert(requestedCursor)
			cursor = result.cursor
			hasLoaded = true
			hasMore = !rawPage.isEmpty && result.cursor.map { !seenCursors.contains($0) } == true
			loadError = nil
			lastFailureWasRefresh = false
			let snapshot = items
			let shouldReplaceDomain = replaces && selectedKind == .all
			Task {
				await SpotlightIndexManager.shared.indexHistoryItems(
					snapshot,
					replaceDomain: shouldReplaceDomain
				)
			}
		} catch {
			guard isCurrent(requestID), !(error is CancellationError),
				  (error as? BiliError)?.isCancellation != true else { return }
			loadError = error.localizedDescription
			lastFailureWasRefresh = replaces
			PlayerLog.log("[History] load failed: \(error)")
		}
	}

	private func isCurrent(_ requestID: UUID) -> Bool {
		!Task.isCancelled && isCurrentSource && loadRequestID == requestID
	}
}

import Foundation
import Observation

@MainActor
@Observable
final class FavoritesViewModel {
	enum Change {
		case unsubscribed(id: Int, isSeason: Bool)
		case contents(Set<Int>)
	}

	enum FolderTab: String, CaseIterable, Identifiable, Sendable {
		case created
		case collected

		var id: String { rawValue }

		var title: String {
			switch self {
			case .created: String(localized: "Created")
			case .collected: String(localized: "Subscribed")
			}
		}
	}

	var selectedTab: FolderTab = .created
	private(set) var folders: [FavoriteFolderResult.FavoriteFolder] = []
	private(set) var collectedFolders: [FavoriteFolderResult.FavoriteFolder] = []
	private(set) var previewsByFolderID: [Int: [FavoriteContentResult.FavoriteMedia]] = [:]
	private(set) var loadedFolderIDs: Set<Int> = []
	private(set) var failedPreviewIDs: Set<Int> = []
	private(set) var loadingPreviewIDs: Set<Int> = []
	private(set) var previewGeneration: UInt64 = 0
	private(set) var isLoading = true
	private(set) var isLoadingCollected = false
	private(set) var hasLoadedCollected = false
	private(set) var collectedHasMore = false
	private(set) var loadError: String?
	private(set) var collectedLoadError: String?
	private(set) var needsLogin = false
	private(set) var isMutating = false
	var errorText: String?
	var notice: ToastMessage?

	// MARK: - Cross-folder global search state

	private(set) var activeSearchKeyword: String?
	private(set) var searchResults: [FavoriteContentResult.FavoriteMedia] = []
	private(set) var isSearching = false
	private(set) var isLoadingMoreSearch = false
	private(set) var searchHasMore = false
	private(set) var searchError: String?
	private(set) var hasCompletedSearch = false

	private var collectedPage = 1
	private var searchPage = 1
	private var searchGeneration: UInt64 = 0
	@ObservationIgnored private var folderGeneration: UInt64 = 0
	@ObservationIgnored private var collectedGeneration: UInt64 = 0
	@ObservationIgnored private var previewTasks: [Int: Task<Void, Never>] = [:]
	@ObservationIgnored private var searchTask: Task<Void, Never>?
	@ObservationIgnored private var authManager: AuthManager
	@ObservationIgnored private var accountManager: AccountManager
	private let ownerLookup: (@MainActor () async throws -> Int)?

	init(
		authManager: AuthManager = .shared,
		accountManager: AccountManager = .shared,
		resolveOwner: (@MainActor () async throws -> Int)? = nil
	) {
		self.authManager = authManager
		self.accountManager = accountManager
		self.ownerLookup = resolveOwner
	}

	func bind(authManager: AuthManager, accountManager: AccountManager) {
		self.authManager = authManager
		self.accountManager = accountManager
	}

	private func resolveOwner() async throws -> Int {
		if let ownerLookup { return try await ownerLookup() }
		let session = LibraryReadSession.current(auth: authManager, accounts: accountManager)
		return try await session.favoriteOwner()
	}

	var activeFolders: [FavoriteFolderResult.FavoriteFolder] {
		selectedTab == .created ? folders : collectedFolders
	}

	var activeLoadError: String? {
		selectedTab == .created ? loadError : collectedLoadError
	}

	var showsInitialPlaceholder: Bool {
		switch selectedTab {
		case .created:
			folders.isEmpty && isLoading
		case .collected:
			collectedFolders.isEmpty && (isLoadingCollected || (!hasLoadedCollected && collectedLoadError == nil))
		}
	}

	var isSearchMode: Bool {
		activeSearchKeyword != nil
	}

	var showsSearchInitialPlaceholder: Bool {
		isSearchMode
			&& searchResults.isEmpty
			&& (isSearching || !hasCompletedSearch)
			&& searchError == nil
	}

	private var defaultFolderID: Int? {
		folders.first(where: \.isDefault)?.id ?? folders.first?.id
	}

	var folderRows: [FavoriteFolderRowData] {
		let isOwned = selectedTab == .created
		return activeFolders.map { folder in
			let cached = previewsByFolderID[folder.id]
			let isFresh = loadedFolderIDs.contains(folder.id)
			let hasFailed = failedPreviewIDs.contains(folder.id)
			let displayLoaded = isFresh || cached != nil
			return FavoriteFolderRowData(
				folder: folder,
				previews: cached ?? [],
				isPreviewLoaded: displayLoaded,
				isPreviewFailed: hasFailed && cached == nil,
				needsPreview: !isFresh && !hasFailed,
				isOwned: isOwned
			)
		}
	}

	func loadInitial() async {
		await reload()
		isLoading = false
	}

	func loadCollectedIfNeeded() async {
		guard !hasLoadedCollected, !isLoadingCollected else { return }
		await reloadCollected()
	}

	func refreshActiveTab() async {
		let revision = accountManager.identityRevision
		switch selectedTab {
		case .created:
			await reload()
		case .collected:
			await reloadCollected()
		}
		guard !Task.isCancelled, accountManager.identityRevision == revision else { return }
		resetPreviewState(clearCache: false)
	}

	func retryActiveTab() async {
		switch selectedTab {
		case .created:
			isLoading = folders.isEmpty
			await reload()
			isLoading = false
		case .collected:
			await reloadCollected()
		}
	}

	func refreshAll() async {
		await refreshActiveTab()
	}

	func stopLoading() {
		folderGeneration &+= 1
		collectedGeneration &+= 1
		isLoadingCollected = false
		searchGeneration &+= 1
		searchTask?.cancel()
		searchTask = nil
		resetPreviewState(clearCache: true)
	}

	func resetPreviewState(clearCache: Bool) {
		previewGeneration &+= 1
		previewTasks.values.forEach { $0.cancel() }
		previewTasks = [:]
		loadedFolderIDs = []
		failedPreviewIDs = []
		loadingPreviewIDs = []
		if clearCache {
			previewsByFolderID = [:]
		}
	}

	func reload() async {
		await reloadFolders { mid in try await UserAPI.getFavorites(mid: mid).list ?? [] }
	}

	func reloadFolders(fetch: (Int) async throws -> [FavoriteFolderResult.FavoriteFolder]) async {
		folderGeneration &+= 1
		let generation = folderGeneration
		let revision = accountManager.identityRevision
		loadError = nil
		do {
			let mid = try await resolveOwner()
			guard !Task.isCancelled, folderGeneration == generation, accountManager.identityRevision == revision else { return }
			let result = try await fetch(mid)
			guard !Task.isCancelled, folderGeneration == generation, accountManager.identityRevision == revision else { return }
			needsLogin = false
			folders = FeedCollectionPolicy.replaceDeduplicated(result, id: \.id)
			prunePreviewCaches()
		} catch {
			guard !Task.isCancelled, folderGeneration == generation,
				  accountManager.identityRevision == revision,
				  !BiliAPIRetryPolicy.isCancellation(error) else { return }
			needsLogin = LibraryReadSession.requiresLogin(error)
			if needsLogin { return }
			loadError = error.localizedDescription
			PlayerLog.log("[FavoritesView] failed: \(error)")
		}
	}

	func reloadCollected() async {
		await loadCollectedPage(replacing: true)
	}

	func loadMoreCollectedIfNeeded() async {
		await loadCollectedPage(replacing: false)
	}

	func loadCollectedPage(
		replacing: Bool,
		fetch: (Int, Int) async throws -> FavoriteFolderResult = {
			try await UserAPI.getCollectedFavoriteFolders(upMid: $0, pn: $1, ps: 20)
		}
	) async {
		guard replacing || (selectedTab == .collected && collectedHasMore && !isLoadingCollected) else { return }
		collectedGeneration &+= 1
		let generation = collectedGeneration
		let revision = accountManager.identityRevision
		let nextPage = replacing ? 1 : collectedPage + 1
		isLoadingCollected = true
		if replacing { collectedLoadError = nil }
		defer {
			if collectedGeneration == generation { isLoadingCollected = false }
		}
		do {
			let mid = try await resolveOwner()
			guard !Task.isCancelled, collectedGeneration == generation, accountManager.identityRevision == revision else { return }
			let result = try await fetch(mid, nextPage)
			guard !Task.isCancelled, collectedGeneration == generation, accountManager.identityRevision == revision else { return }
			needsLogin = false
			let incoming = result.list ?? []
			let previousCount = replacing ? 0 : collectedFolders.count
			collectedFolders = FeedCollectionPolicy.appendDeduplicated(
				existing: replacing ? [] : collectedFolders,
				incoming: incoming,
				id: \.id
			)
			collectedPage = nextPage
			collectedHasMore = (result.hasMore ?? false) && collectedFolders.count > previousCount
			hasLoadedCollected = true
			if replacing { prunePreviewCaches() }
		} catch {
			guard !Task.isCancelled, collectedGeneration == generation,
				  accountManager.identityRevision == revision,
				  !BiliAPIRetryPolicy.isCancellation(error) else { return }
			needsLogin = LibraryReadSession.requiresLogin(error)
			if needsLogin { return }
			if replacing { collectedLoadError = error.localizedDescription }
			PlayerLog.log("[FavoritesView] collected page \(nextPage) failed: \(error)")
		}
	}

	private func prunePreviewCaches() {
		let validIDs = Set(folders.map(\.id)).union(collectedFolders.map(\.id))
		previewsByFolderID = previewsByFolderID.filter { validIDs.contains($0.key) }
		loadedFolderIDs = loadedFolderIDs.intersection(validIDs)
		failedPreviewIDs = failedPreviewIDs.intersection(validIDs)
	}

	func loadPreviewIfNeeded(for folderID: Int) {
		loadPreviewIfNeeded(for: folderID) { id, season in
			if season { return try await UserAPI.getCollectedSeasonContent(seasonId: id, pn: 1, ps: 10) }
			return try await UserAPI.getFavoriteContent(mediaId: id, ps: 10)
		}
	}

	@discardableResult
	func loadPreviewIfNeeded(for folderID: Int, fetch: @escaping @MainActor (Int, Bool) async throws -> FavoriteContentResult) -> Task<Void, Never>? {
		guard !loadedFolderIDs.contains(folderID),
			  !failedPreviewIDs.contains(folderID),
			  !loadingPreviewIDs.contains(folderID) else { return nil }
		let revision = accountManager.identityRevision
		let generation = previewGeneration
		let isSeason = collectedFolders.first(where: { $0.id == folderID })?.isCollectedSeason == true
		loadingPreviewIDs.insert(folderID)
		let task = Task {
			defer {
				if !Task.isCancelled, previewGeneration == generation, accountManager.identityRevision == revision {
					loadingPreviewIDs.remove(folderID)
					previewTasks.removeValue(forKey: folderID)
				}
			}
			do {
				let result = try await fetch(folderID, isSeason)
				guard !Task.isCancelled,
					  accountManager.identityRevision == revision,
					  previewGeneration == generation else { return }
				previewsByFolderID[folderID] = result.medias ?? []
				failedPreviewIDs.remove(folderID)
				loadedFolderIDs.insert(folderID)
			} catch {
				guard !Task.isCancelled,
					  accountManager.identityRevision == revision,
					  previewGeneration == generation,
					  !BiliAPIRetryPolicy.isCancellation(error) else { return }
				failedPreviewIDs.insert(folderID)
				PlayerLog.log("[FavPreview] folder \(folderID) preview failed: \(error)")
			}
		}
		previewTasks[folderID] = task
		return task
	}

	func retryPreview(for folderID: Int) {
		previewTasks.removeValue(forKey: folderID)?.cancel()
		loadingPreviewIDs.remove(folderID)
		failedPreviewIDs.remove(folderID)
		loadedFolderIDs.remove(folderID)
		loadPreviewIfNeeded(for: folderID)
	}

	// MARK: - Folder Mutations

	var folderAccountRevision: UInt64 { accountManager.identityRevision }

	func performCreateFolder(
		title rawTitle: String,
		intro rawIntro: String,
		isPrivate: Bool
	) async throws {
		let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
		let intro = rawIntro.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !title.isEmpty, !isMutating else { throw CancellationError() }
		let revision = folderAccountRevision
		isMutating = true
		defer { isMutating = false }
		try await UserAPI.createFavoriteFolder(title: title, intro: intro, isPrivate: isPrivate)
		guard revision == folderAccountRevision else { throw CancellationError() }
		await reload()
	}

	func performEditFolder(
		_ folder: FavoriteFolderResult.FavoriteFolder,
		title rawTitle: String,
		intro rawIntro: String,
		isPrivate: Bool
	) async throws {
		let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
		let intro = rawIntro.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !title.isEmpty, !isMutating else { throw CancellationError() }
		let revision = folderAccountRevision
		let effectivePrivate = folder.isDefault ? folder.isPrivate : isPrivate
		isMutating = true
		defer { isMutating = false }
		try await UserAPI.editFavoriteFolder(
			mediaId: folder.id,
			title: title,
			intro: intro,
			isPrivate: effectivePrivate
		)
		guard revision == folderAccountRevision else { throw CancellationError() }
		await reload()
	}

	func performSortFolders(
		ids: [Int],
		save: ([Int]) async throws -> Void = { try await UserAPI.sortFavoriteFolders(orderedIds: $0) }
	) async throws {
		guard !isMutating, ids.count == folders.count, Set(ids) == Set(folders.map(\.id)) else {
			throw CancellationError()
		}
		let revision = folderAccountRevision
		isMutating = true
		defer { isMutating = false }
		try await save(ids)
		guard revision == folderAccountRevision else { throw CancellationError() }
		let current = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
		guard Set(ids) == Set(current.keys) else { return await reload() }
		folderGeneration &+= 1
		folders = ids.compactMap { current[$0] }
	}

	func performDeleteFolder(_ folder: FavoriteFolderResult.FavoriteFolder) async throws {
		guard !isMutating, !folder.isDefault else { throw CancellationError() }
		let revision = folderAccountRevision
		isMutating = true
		defer { isMutating = false }
		try await UserAPI.deleteFavoriteFolder(mediaId: folder.id)
		guard revision == folderAccountRevision else { throw CancellationError() }
		folders.removeAll { $0.id == folder.id }
		removeCachedPreview(for: folder.id)
		await reload()
	}

	func deleteFolder(_ folder: FavoriteFolderResult.FavoriteFolder) {
		guard !isMutating, !folder.isDefault else { return }
		let revision = folderAccountRevision
		Task {
			guard revision == folderAccountRevision else { return }
			do {
				try await performDeleteFolder(folder)
			} catch {
				guard revision == folderAccountRevision, !BiliAPIRetryPolicy.isCancellation(error) else { return }
				errorText = error.localizedDescription
			}
		}
	}

	func unsubscribe(_ folder: FavoriteFolderResult.FavoriteFolder) {
		guard !isMutating else { return }
		let revision = accountManager.identityRevision
		isMutating = true
		Task {
			defer { isMutating = false }
			do {
				if folder.isCollectedSeason {
					try await UserAPI.uncollectFavoriteSeason(seasonId: folder.id)
					SeasonSubscriptionStore.shared.record(seasonId: folder.id, subscribed: false)
				} else {
					try await UserAPI.uncollectFavoriteFolder(mediaId: folder.id)
				}
				guard accountManager.identityRevision == revision else { return }
				apply(.unsubscribed(id: folder.id, isSeason: folder.isCollectedSeason))
				notice = ToastMessage(text: String(localized: "Unsubscribed"), style: .success)
			} catch {
				guard accountManager.identityRevision == revision else { return }
				errorText = error.localizedDescription
			}
		}
	}

	func apply(_ change: Change) {
		switch change {
		case let .unsubscribed(id, isSeason):
			guard let index = collectedFolders.firstIndex(where: { $0.id == id && $0.isCollectedSeason == isSeason }) else { return }
			collectedGeneration &+= 1
			isLoadingCollected = false
			collectedFolders.remove(at: index)
			removeCachedPreview(for: id)
		case .contents(let ids):
			for id in ids { removeCachedPreview(for: id) }
		}
	}

	private func removeCachedPreview(for folderID: Int) {
		previewTasks.removeValue(forKey: folderID)?.cancel()
		previewsByFolderID.removeValue(forKey: folderID)
		loadedFolderIDs.remove(folderID)
		failedPreviewIDs.remove(folderID)
		loadingPreviewIDs.remove(folderID)
	}

	// MARK: - Cross-Folder Global Search

	func submitSearch(_ rawKeyword: String) {
		let keyword = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !keyword.isEmpty else {
			clearSearch()
			return
		}
		searchTask?.cancel()
		searchGeneration &+= 1
		let generation = searchGeneration
		activeSearchKeyword = keyword
		searchResults = []
		searchPage = 1
		searchHasMore = false
		searchError = nil
		hasCompletedSearch = false
		isSearching = true
		isLoadingMoreSearch = false
		searchTask = Task {
			await executeInitialSearch(keyword: keyword, generation: generation)
		}
	}

	func clearSearch() {
		searchTask?.cancel()
		searchTask = nil
		searchGeneration &+= 1
		activeSearchKeyword = nil
		searchResults = []
		searchPage = 1
		searchHasMore = false
		searchError = nil
		hasCompletedSearch = false
		isSearching = false
		isLoadingMoreSearch = false
	}

	func refreshSearch() async {
		guard let keyword = activeSearchKeyword else { return }
		searchTask?.cancel()
		searchTask = nil
		searchGeneration &+= 1
		let generation = searchGeneration
		searchPage = 1
		searchError = nil
		isSearching = true
		isLoadingMoreSearch = false
		await executeInitialSearch(keyword: keyword, generation: generation)
	}

	func retrySearch() async {
		if searchResults.isEmpty {
			await refreshSearch()
		} else {
			await loadMoreSearchIfNeeded()
		}
	}

	func loadMoreSearchIfNeeded() async {
		guard let keyword = activeSearchKeyword,
			  searchHasMore,
			  !isSearching,
			  !isLoadingMoreSearch,
			  let mediaID = defaultFolderID else { return }
		let revision = accountManager.identityRevision
		let generation = searchGeneration
		let nextPage = searchPage + 1
		isLoadingMoreSearch = true
		searchError = nil
		defer {
			if searchGeneration == generation {
				isLoadingMoreSearch = false
			}
		}
		do {
			let result = try await UserAPI.getFavoriteContent(
				mediaId: mediaID,
				pn: nextPage,
				ps: 20,
				keyword: keyword,
				searchAllFolders: true
			)
			guard !Task.isCancelled,
				  accountManager.identityRevision == revision,
				  searchGeneration == generation else { return }
			let incoming = result.medias ?? []
			searchResults = FeedCollectionPolicy.appendDeduplicated(
				existing: searchResults,
				incoming: incoming,
				id: \.resourceKey
			)
			searchPage = nextPage
			searchHasMore = (result.hasMore ?? false) && !incoming.isEmpty
		} catch {
			guard !Task.isCancelled,
				  accountManager.identityRevision == revision,
				  searchGeneration == generation,
				  !error.isCancellation else { return }
			if LibraryReadSession.requiresLogin(error) { needsLogin = true; return }
			searchError = error.localizedDescription
			PlayerLog.log("[FavoritesSearch] page \(nextPage) failed: \(error)")
		}
	}

	private func executeInitialSearch(keyword: String, generation: UInt64) async {
		let revision = accountManager.identityRevision
		defer {
			if searchGeneration == generation {
				isSearching = false
			}
		}
		if defaultFolderID == nil {
			await reload()
			guard !Task.isCancelled,
				  accountManager.identityRevision == revision,
				  searchGeneration == generation else { return }
		}
		guard let mediaID = defaultFolderID else {
			searchResults = []
			searchError = loadError
			searchHasMore = false
			hasCompletedSearch = true
			return
		}
		do {
			let result = try await UserAPI.getFavoriteContent(
				mediaId: mediaID,
				pn: 1,
				ps: 20,
				keyword: keyword,
				searchAllFolders: true
			)
			guard !Task.isCancelled,
				  accountManager.identityRevision == revision,
				  searchGeneration == generation else { return }
			let incoming = result.medias ?? []
			searchResults = FeedCollectionPolicy.replaceDeduplicated(incoming, id: \.resourceKey)
			searchPage = 1
			searchHasMore = (result.hasMore ?? false) && !incoming.isEmpty
			hasCompletedSearch = true
			searchError = nil
		} catch {
			guard !Task.isCancelled,
				  accountManager.identityRevision == revision,
				  searchGeneration == generation,
				  !error.isCancellation else { return }
			if LibraryReadSession.requiresLogin(error) { needsLogin = true; return }
			searchError = error.localizedDescription
			hasCompletedSearch = true
			PlayerLog.log("[FavoritesSearch] query failed: \(error)")
		}
	}
}

@MainActor
@Observable
final class FavoriteFolderPreviewViewModel {
	private(set) var previews: [FavoriteContentResult.FavoriteMedia]
	private(set) var loaded: Bool
	private(set) var loadFailed = false

	init(cachedPreviews: [FavoriteContentResult.FavoriteMedia]? = nil) {
		self.previews = cachedPreviews ?? []
		self.loaded = cachedPreviews != nil
	}

	func loadIfNeeded(
		folderID: Int,
		isSeason: Bool = false,
		onPreviewsLoaded: (([FavoriteContentResult.FavoriteMedia]) -> Void)?
	) async {
		guard !loaded else { return }
		loadFailed = false
		do {
			let result: FavoriteContentResult
			if isSeason {
				result = try await UserAPI.getCollectedSeasonContent(seasonId: folderID, pn: 1, ps: 10)
			} else {
				result = try await UserAPI.getFavoriteContent(mediaId: folderID, ps: 10)
			}
			guard !Task.isCancelled else { return }
			let fetched = result.medias ?? []
			previews = fetched
			onPreviewsLoaded?(fetched)
			loaded = true
		} catch {
			guard !Task.isCancelled, !error.isCancellation else { return }
			loadFailed = true
			loaded = true
			PlayerLog.log("[FavPreview] folder \(folderID) preview failed: \(error)")
		}
	}

	func retry(
		folderID: Int,
		isSeason: Bool = false,
		onPreviewsLoaded: (([FavoriteContentResult.FavoriteMedia]) -> Void)?
	) async {
		loaded = false
		loadFailed = false
		await loadIfNeeded(folderID: folderID, isSeason: isSeason, onPreviewsLoaded: onPreviewsLoaded)
	}
}

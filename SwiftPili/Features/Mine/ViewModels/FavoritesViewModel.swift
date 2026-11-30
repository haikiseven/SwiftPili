import Foundation
import Observation

@MainActor
@Observable
final class FavoritesViewModel {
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
    @ObservationIgnored private var previewTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var authManager: AuthManager
    @ObservationIgnored private var accountManager: AccountManager

    init(
        authManager: AuthManager = .shared,
        accountManager: AccountManager = .shared
    ) {
        self.authManager = authManager
        self.accountManager = accountManager
    }

    func bind(authManager: AuthManager, accountManager: AccountManager) {
        self.authManager = authManager
        self.accountManager = accountManager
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
        let revision = accountManager.identityRevision
        let mid = Int(authManager.dedeUserID ?? "0") ?? 0
        loadError = nil
        do {
            let result = try await UserAPI.getFavorites(mid: mid)
            guard accountManager.identityRevision == revision else { return }
            folders = result.list ?? []
            prunePreviewCaches()
        } catch {
            guard !Task.isCancelled,
                  accountManager.identityRevision == revision,
                  !error.isCancellation else { return }
            loadError = error.localizedDescription
            PlayerLog.log("[FavoritesView] failed: \(error)")
        }
    }

    func reloadCollected() async {
        let revision = accountManager.identityRevision
        let mid = Int(authManager.dedeUserID ?? "0") ?? 0
        guard mid > 0 else {
            hasLoadedCollected = true
            return
        }
        isLoadingCollected = true
        collectedLoadError = nil
        defer { isLoadingCollected = false }
        do {
            let result = try await UserAPI.getCollectedFavoriteFolders(upMid: mid, pn: 1, ps: 20)
            guard !Task.isCancelled, accountManager.identityRevision == revision else { return }
            collectedFolders = result.list ?? []
            collectedPage = 1
            collectedHasMore = result.hasMore ?? false
            hasLoadedCollected = true
            prunePreviewCaches()
        } catch {
            guard !Task.isCancelled,
                  accountManager.identityRevision == revision,
                  !error.isCancellation else { return }
            collectedLoadError = error.localizedDescription
            PlayerLog.log("[FavoritesView] collected failed: \(error)")
        }
    }

    func loadMoreCollectedIfNeeded() async {
        guard selectedTab == .collected,
              collectedHasMore,
              !isLoadingCollected else { return }
        let revision = accountManager.identityRevision
        let mid = Int(authManager.dedeUserID ?? "0") ?? 0
        guard mid > 0 else { return }
        let nextPage = collectedPage + 1
        isLoadingCollected = true
        defer { isLoadingCollected = false }
        do {
            let result = try await UserAPI.getCollectedFavoriteFolders(upMid: mid, pn: nextPage, ps: 20)
            guard !Task.isCancelled, accountManager.identityRevision == revision else { return }
            let incoming = result.list ?? []
            collectedFolders = FeedCollectionPolicy.appendDeduplicated(
                existing: collectedFolders,
                incoming: incoming,
                id: \.id
            )
            collectedPage = nextPage
            collectedHasMore = (result.hasMore ?? false) && !incoming.isEmpty
        } catch {
            guard !Task.isCancelled,
                  accountManager.identityRevision == revision,
                  !error.isCancellation else { return }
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
        guard !loadedFolderIDs.contains(folderID),
              !failedPreviewIDs.contains(folderID),
              !loadingPreviewIDs.contains(folderID) else { return }
        let revision = accountManager.identityRevision
        let generation = previewGeneration
        let isSeason = collectedFolders.first(where: { $0.id == folderID })?.isCollectedSeason == true
        loadingPreviewIDs.insert(folderID)
        previewTasks[folderID] = Task {
            defer {
                if previewGeneration == generation, accountManager.identityRevision == revision {
                    loadingPreviewIDs.remove(folderID)
                    previewTasks.removeValue(forKey: folderID)
                }
            }
            do {
                let result: FavoriteContentResult
                if isSeason {
                    result = try await UserAPI.getCollectedSeasonContent(seasonId: folderID, pn: 1, ps: 10)
                } else {
                    result = try await UserAPI.getFavoriteContent(mediaId: folderID, ps: 10)
                }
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
    }

    func retryPreview(for folderID: Int) {
        previewTasks.removeValue(forKey: folderID)?.cancel()
        loadingPreviewIDs.remove(folderID)
        failedPreviewIDs.remove(folderID)
        loadedFolderIDs.remove(folderID)
        loadPreviewIfNeeded(for: folderID)
    }

    // MARK: - Folder Mutations

    func createFolder(name rawName: String, intro rawIntro: String = "", isPrivate: Bool) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = rawIntro.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isMutating else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await UserAPI.createFavoriteFolder(title: name, intro: intro, isPrivate: isPrivate)
            } catch {
                errorText = error.localizedDescription
            }
            await reload()
        }
    }

    func performCreateFolder(
        title rawTitle: String,
        intro rawIntro: String,
        isPrivate: Bool
    ) async throws {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = rawIntro.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        isMutating = true
        defer { isMutating = false }
        try await UserAPI.createFavoriteFolder(title: title, intro: intro, isPrivate: isPrivate)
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
        guard !title.isEmpty else { return }
        let effectivePrivate = folder.isDefault ? folder.isPrivate : isPrivate
        isMutating = true
        defer { isMutating = false }
        try await UserAPI.editFavoriteFolder(
            mediaId: folder.id,
            title: title,
            intro: intro,
            isPrivate: effectivePrivate
        )
        await reload()
    }

    func deleteFolder(_ folder: FavoriteFolderResult.FavoriteFolder) {
        guard !isMutating, !folder.isDefault else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await UserAPI.deleteFavoriteFolder(mediaId: folder.id)
                removeCachedPreview(for: folder.id)
            } catch {
                errorText = error.localizedDescription
            }
            await reload()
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
                } else {
                    try await UserAPI.uncollectFavoriteFolder(mediaId: folder.id)
                }
                guard accountManager.identityRevision == revision else { return }
                collectedFolders.removeAll { $0.id == folder.id }
                removeCachedPreview(for: folder.id)
                notice = ToastMessage(text: String(localized: "Unsubscribed"), style: .success)
            } catch {
                guard accountManager.identityRevision == revision else { return }
                errorText = error.localizedDescription
            }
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
            searchResults = incoming
            searchPage = 1
            searchHasMore = (result.hasMore ?? false) && !incoming.isEmpty
            hasCompletedSearch = true
            searchError = nil
        } catch {
            guard !Task.isCancelled,
                  accountManager.identityRevision == revision,
                  searchGeneration == generation,
                  !error.isCancellation else { return }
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

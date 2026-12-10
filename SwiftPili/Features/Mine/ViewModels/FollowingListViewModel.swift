import Foundation
import Observation

enum FollowingSortOrder: String, CaseIterable, Identifiable, Hashable, Sendable {
    case recent
    case mostVisited

    var id: String { rawValue }

    var apiOrderType: String {
        switch self {
        case .recent: ""
        case .mostVisited: "attention"
        }
    }

    var title: String {
        switch self {
        case .recent: String(localized: "Recently Followed")
        case .mostVisited: String(localized: "Most Visited")
        }
    }
}

@MainActor
@Observable
final class FollowingListViewModel {
    typealias Mode = FollowingListView.Mode
    typealias FollowingItem = FollowingListView.FollowingItem
    typealias LoadFailure = FollowingFailureOverlay.Kind

    static let defaultPageSize = 20
    static let searchPageSize = 50
    static let searchDebounceDuration: Duration = .milliseconds(350)

    struct FailureReceipt: Equatable {
        let id = UUID()
        let source: ListSource
        let page: Int
        let replaces: Bool
        let failure: LoadFailure
    }

    struct ListSource: Equatable {
        let mode: Mode
        let mid: Int
        let tag: Int?
        let sortOrder: FollowingSortOrder
        let remoteSearchQuery: String
        let account: String?
        let revision: UInt64
        let session: UUID
        let ownFollowing: Bool
    }

    private struct PageRequest: Equatable {
        let id = UUID()
        let token: FeedLoadToken
        let source: ListSource
        let page: Int
        let replaces: Bool
    }

    private struct FollowRequest {
        let id: UUID
        let mid: Int
        let following: Bool
        let source: ListSource
        let generation: UInt64
    }

    private struct DisplayedItemsCacheKey: Equatable {
        let itemsRevision: UInt64
        let usesRemoteSearch: Bool
        let searchQuery: String
        let selectedTagID: Int?
    }

    let mode: Mode
    let mid: Int?

    private(set) var items: [FollowingItem] = [] {
        didSet { itemsRevision &+= 1 }
    }
    @ObservationIgnored private var itemsRevision: UInt64 = 0
    @ObservationIgnored private var displayedItemsCache: (key: DisplayedItemsCacheKey, items: [FollowingItem])?
    private(set) var page = 1
    private(set) var hasMore = true
    private(set) var isLoading = false
    private(set) var paginationGeneration: UInt64 = 0
    private(set) var followOperations: [Int: UUID] = [:]
    private(set) var loadFailure: FailureReceipt?
    private(set) var tags: [RelationTag] = []
    private(set) var selectedTag: Int?
    private(set) var sortOrder: FollowingSortOrder = .recent
    var searchQuery = ""
    private(set) var activeRemoteSearchQuery = ""
    private(set) var isMutatingGroup = false
    private(set) var groupActionError: String?

    @ObservationIgnored private var loadAdmission = FeedLoadAdmissionGate()
    @ObservationIgnored private var loadingRequest: PageRequest?
    @ObservationIgnored private var pageWork: Task<Void, Never>?
    @ObservationIgnored private var searchDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var authManager: AuthManager
    @ObservationIgnored private var accountManager: AccountManager

    init(
        mode: Mode = .following,
        mid: Int? = nil,
        authManager: AuthManager = .shared,
        accountManager: AccountManager = .shared
    ) {
        self.mode = mode
        self.mid = mid
        self.authManager = authManager
        self.accountManager = accountManager
    }

    func bind(authManager: AuthManager, accountManager: AccountManager) {
        self.authManager = authManager
        self.accountManager = accountManager
    }

    var isOwnList: Bool {
        mid == nil || mid.map(String.init) == authManager.dedeUserID
    }

    var supportsGroups: Bool {
        mode == .following && isOwnList && authManager.isLoggedIn
    }

    var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isSearchActive: Bool {
        !trimmedSearchQuery.isEmpty
    }

    var usesRemoteSearch: Bool {
        supportsGroups && selectedTag == nil
    }

    var isRemoteSearchActive: Bool {
        usesRemoteSearch && !activeRemoteSearchQuery.isEmpty
    }

    var supportsSorting: Bool {
        supportsGroups && selectedTag == nil && !isSearchActive
    }

    var customTags: [RelationTag] {
        Self.customGroups(from: tags)
    }

    var builtInTags: [RelationTag] {
        tags.filter { !Self.isCustomGroup($0) }
    }

    var displayedItems: [FollowingItem] {
        let currentItems = items
        let remote = usesRemoteSearch
        let query = searchQuery
        let tagID = selectedTag
        if remote {
            return currentItems
        }
        let key = DisplayedItemsCacheKey(
            itemsRevision: itemsRevision,
            usesRemoteSearch: remote,
            searchQuery: query,
            selectedTagID: tagID
        )
        if let cached = displayedItemsCache, cached.key == key {
            return cached.items
        }
        let filtered = Self.filterItems(currentItems, matching: query)
        displayedItemsCache = (key, filtered)
        return filtered
    }

    var showsInitialPlaceholder: Bool {
        displayedItems.isEmpty && items.isEmpty && (isLoading || (page == 1 && loadFailure == nil))
    }

    var rowModels: [FollowingRowData] {
        let visible = displayedItems
        let lastIndex = visible.count - 1
        return visible.enumerated().map { index, user in
            FollowingRowData(
                mid: user.mid,
                uname: user.uname,
                face: user.face,
                sign: user.sign,
                isFollowing: user.isFollowing,
                isFollowBusy: followOperations[user.mid] != nil,
                showsGroupButton: supportsGroups,
                showsSeparator: index < lastIndex
            )
        }
    }

    var footerState: MineFeedFooterState {
        guard !displayedItems.isEmpty else { return .none }
        if let receipt = loadFailure {
            let message: String
            switch receipt.failure {
            case .privacy:
                message = mode == .following
                    ? String(localized: "This user's following list is private.")
                    : String(localized: "This user's followers list is private.")
            case .cancelled:
                message = ""
            case .other(let text):
                message = text
            }
            return .error(message: message, retryTitle: String(localized: "Retry"))
        }
        if isLoading {
            return .loading
        }
        return .none
    }

    private var listSource: ListSource {
        let account = authManager.dedeUserID
        let activeTag = supportsGroups ? selectedTag : nil
        let activeRemoteQuery = (supportsGroups && activeTag == nil) ? activeRemoteSearchQuery : ""
        let activeSort: FollowingSortOrder = (supportsGroups && activeTag == nil && activeRemoteQuery.isEmpty)
            ? sortOrder
            : .recent
        return ListSource(
            mode: mode,
            mid: mid ?? Int(account ?? "0") ?? 0,
            tag: activeTag,
            sortOrder: activeSort,
            remoteSearchQuery: activeRemoteQuery,
            account: account,
            revision: accountManager.identityRevision,
            session: authManager.sessionGeneration,
            ownFollowing: mode == .following && isOwnList
        )
    }

    // MARK: - Pure helpers

    static func isCustomGroup(tagID: Int) -> Bool {
        tagID > 0
    }

    static func isCustomGroup(_ tag: RelationTag) -> Bool {
        isCustomGroup(tagID: tag.tagid)
    }

    static func customGroups(from tags: [RelationTag]) -> [RelationTag] {
        tags.filter { isCustomGroup($0) }
    }

    static func normalizedGroupName(_ rawName: String) -> String? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func filterItems(_ items: [FollowingItem], matching query: String) -> [FollowingItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter { item in
            item.uname.localizedCaseInsensitiveContains(trimmed)
                || (item.sign?.localizedCaseInsensitiveContains(trimmed) ?? false)
                || String(item.mid).contains(trimmed)
        }
    }

    static func tagsAfterRenaming(_ tags: [RelationTag], tagID: Int, name: String) -> [RelationTag] {
        guard isCustomGroup(tagID: tagID), let normalized = normalizedGroupName(name) else {
            return tags
        }
        return tags.map { tag in
            guard tag.tagid == tagID else { return tag }
            return RelationTag(tagid: tag.tagid, name: normalized, count: tag.count)
        }
    }

    static func tagsAfterDeleting(_ tags: [RelationTag], tagID: Int) -> [RelationTag] {
        guard isCustomGroup(tagID: tagID) else { return tags }
        return tags.filter { $0.tagid != tagID }
    }

    static func selectedTagAfterDeleting(_ selectedTag: Int?, deletedTagID: Int) -> Int? {
        selectedTag == deletedTagID ? nil : selectedTag
    }

    static func resolvedHasMore(
        listCount: Int,
        addedAny: Bool,
        totalItemsCount: Int,
        reportedTotal: Int?,
        pageSize: Int
    ) -> Bool {
        guard listCount > 0, addedAny else { return false }
        if let reportedTotal {
            return totalItemsCount < reportedTotal
        }
        return listCount >= pageSize
    }

    // MARK: - Loading, sorting & search

    func loadInitialIfNeeded() async {
        if items.isEmpty { await loadMore() }
        if supportsGroups, tags.isEmpty { await loadTags() }
    }

    func selectSortOrder(_ order: FollowingSortOrder) {
        guard sortOrder != order else { return }
        sortOrder = order
        if supportsGroups, selectedTag == nil, !isRemoteSearchActive {
            reloadList()
        }
    }

    func selectTag(_ tagid: Int?) {
        guard selectedTag != tagid else { return }
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        selectedTag = tagid
        activeRemoteSearchQuery = (supportsGroups && tagid == nil) ? trimmedSearchQuery : ""
        reloadForSelectedTag()
    }

    func handleSearchQueryChange(_ newValue: String) {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard usesRemoteSearch else {
            if !activeRemoteSearchQuery.isEmpty {
                activeRemoteSearchQuery = ""
            }
            return
        }
        if trimmed.isEmpty {
            guard !activeRemoteSearchQuery.isEmpty else { return }
            activeRemoteSearchQuery = ""
            reloadList()
            return
        }
        guard trimmed != activeRemoteSearchQuery else { return }
        searchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.searchDebounceDuration)
            guard !Task.isCancelled, let self, self.usesRemoteSearch else { return }
            let currentTrimmed = self.trimmedSearchQuery
            guard !currentTrimmed.isEmpty, currentTrimmed != self.activeRemoteSearchQuery else { return }
            self.activeRemoteSearchQuery = currentTrimmed
            self.reloadList()
        }
    }

    func submitSearch() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        guard usesRemoteSearch else { return }
        let trimmed = trimmedSearchQuery
        if trimmed != activeRemoteSearchQuery || loadFailure != nil {
            activeRemoteSearchQuery = trimmed
            reloadList()
        }
    }

    func cancelPendingSearch() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
    }

    func clearGroupActionError() {
        groupActionError = nil
    }

    func loadTags() async {
        let source = listSource
        do {
            let result = try await UserAPI.getRelationTags()
            guard !Task.isCancelled, isSameAccountSession(as: source) else { return }
            tags = result
            if let currentTag = selectedTag, !result.contains(where: { $0.tagid == currentTag }) {
                selectedTag = nil
                activeRemoteSearchQuery = usesRemoteSearch ? trimmedSearchQuery : ""
                reloadList()
            }
            PlayerLog.log(
                "[FollowGroups] \(tags.count) group(s): "
                    + "\(tags.map { "\($0.tagid)/\($0.name ?? "?")(\($0.count ?? 0))" }.joined(separator: ", "))"
            )
        } catch {
            PlayerLog.log("[FollowGroups] tag list failed: \(error)")
        }
    }

    func reloadForSelectedTag() {
        reloadList()
    }

    func reloadList() {
        items = []
        page = 1
        hasMore = true
        _ = startReplacement(for: listSource)
    }

    func refresh() async {
        guard !Task.isCancelled else { return }
        let source = listSource
        let work = startReplacement(for: source)
        await withTaskCancellationHandler {
            if supportsGroups {
                async let tagsTask: Void = loadTags()
                await work.value
                await tagsTask
            } else {
                await work.value
            }
        } onCancel: {
            work.cancel()
        }
    }

    // MARK: - Group management

    @discardableResult
    func createGroup(name rawName: String) async -> Bool {
        guard supportsGroups, !isMutatingGroup, let name = Self.normalizedGroupName(rawName) else {
            return false
        }
        isMutatingGroup = true
        groupActionError = nil
        defer { isMutatingGroup = false }

        let source = listSource
        do {
            let created = try await UserAPI.createRelationTag(name: name)
            PlayerLog.log("[FollowGroups] created group '\(name)' → tagid \(created.tagid.map(String.init) ?? "?")")
            guard !Task.isCancelled, isSameAccountSession(as: source) else { return false }
            if let tagID = created.tagid, !tags.contains(where: { $0.tagid == tagID }) {
                tags.append(RelationTag(tagid: tagID, name: name, count: 0))
            }
            await loadTags()
            AppNoticeCenter.shared.show(String(localized: "Group created"), style: .success)
            return true
        } catch {
            PlayerLog.log("[FollowGroups] create group failed: \(error)")
            guard !Task.isCancelled, !error.isCancellation else { return false }
            groupActionError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func renameGroup(tagID: Int, name rawName: String) async -> Bool {
        guard supportsGroups,
              !isMutatingGroup,
              Self.isCustomGroup(tagID: tagID),
              let name = Self.normalizedGroupName(rawName) else {
            return false
        }
        if let existing = tags.first(where: { $0.tagid == tagID }),
           existing.name?.trimmingCharacters(in: .whitespacesAndNewlines) == name {
            return true
        }
        isMutatingGroup = true
        groupActionError = nil
        defer { isMutatingGroup = false }

        let source = listSource
        do {
            _ = try await UserAPI.renameRelationTag(tagID: tagID, name: name)
            PlayerLog.log("[FollowGroups] renamed group \(tagID) → '\(name)'")
            guard !Task.isCancelled, isSameAccountSession(as: source) else { return false }
            tags = Self.tagsAfterRenaming(tags, tagID: tagID, name: name)
            await loadTags()
            AppNoticeCenter.shared.show(String(localized: "Group renamed"), style: .success)
            return true
        } catch {
            PlayerLog.log("[FollowGroups] rename group \(tagID) failed: \(error)")
            guard !Task.isCancelled, !error.isCancellation else { return false }
            groupActionError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func deleteGroup(tagID: Int) async -> Bool {
        guard supportsGroups,
              !isMutatingGroup,
              Self.isCustomGroup(tagID: tagID) else {
            return false
        }
        isMutatingGroup = true
        groupActionError = nil
        defer { isMutatingGroup = false }

        let source = listSource
        do {
            _ = try await UserAPI.deleteRelationTag(tagID: tagID)
            PlayerLog.log("[FollowGroups] deleted group \(tagID)")
            guard !Task.isCancelled, isSameAccountSession(as: source) else { return false }
            tags = Self.tagsAfterDeleting(tags, tagID: tagID)
            let updatedSelection = Self.selectedTagAfterDeleting(selectedTag, deletedTagID: tagID)
            if updatedSelection != selectedTag {
                searchDebounceTask?.cancel()
                searchDebounceTask = nil
                selectedTag = updatedSelection
                activeRemoteSearchQuery = usesRemoteSearch ? trimmedSearchQuery : ""
                reloadList()
            }
            await loadTags()
            AppNoticeCenter.shared.show(String(localized: "Group deleted"), style: .success)
            return true
        } catch {
            PlayerLog.log("[FollowGroups] delete group \(tagID) failed: \(error)")
            guard !Task.isCancelled, !error.isCancellation else { return false }
            groupActionError = error.localizedDescription
            return false
        }
    }

    // MARK: - Pagination & follow actions

    func requestMore(retrying receipt: FailureReceipt? = nil) {
        if let receipt, receipt.replaces {
            guard !isLoading || pageWork?.isCancelled == true,
                  loadFailure == receipt, receipt.source == listSource else { return }
            _ = startReplacement(for: listSource)
            return
        }
        guard let request = admitPage(retrying: receipt) else { return }
        _ = startPage(request)
    }

    func item(withMid userMid: Int) -> FollowingItem? {
        items.first(where: { $0.mid == userMid })
    }

    func toggleFollow(userMid: Int) {
        guard followOperations[userMid] == nil,
              let current = items.first(where: { $0.mid == userMid }) else { return }
        let request = FollowRequest(
            id: UUID(), mid: userMid, following: !current.isFollowing,
            source: listSource, generation: loadAdmission.generation
        )
        followOperations[userMid] = request.id
        Task { await performFollow(request) }
    }

    // MARK: - Private pagination & mutation helpers

    private func isSameAccountSession(as source: ListSource) -> Bool {
        let current = listSource
        return current.mode == source.mode
            && current.mid == source.mid
            && current.account == source.account
            && current.revision == source.revision
            && current.session == source.session
            && current.ownFollowing == source.ownFollowing
    }

    private func startReplacement(for source: ListSource) -> Task<Void, Never> {
        pageWork?.cancel()
        hasMore = true
        let token = loadAdmission.supersedeAndAdmit(kind: .refresh, cursor: "1")
        paginationGeneration = loadAdmission.generation
        let request = PageRequest(token: token, source: source, page: 1, replaces: true)
        loadingRequest = request
        loadFailure = nil
        isLoading = true
        return startPage(request)
    }

    private func startPage(_ request: PageRequest) -> Task<Void, Never> {
        let work = Task { await load(request) }
        pageWork = work
        return work
    }

    private func loadMore() async {
        guard !Task.isCancelled, let request = admitPage() else { return }
        let work = startPage(request)
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func admitPage(retrying receipt: FailureReceipt? = nil) -> PageRequest? {
        guard !isLoading || pageWork?.isCancelled == true else { return nil }
        if let receipt {
            guard loadFailure == receipt, receipt.source == listSource,
                  receipt.page == page else { return nil }
        } else if loadFailure != nil {
            return nil
        } else if !hasMore, page > 1 {
            return nil
        }
        if loadingRequest != nil {
            loadAdmission.supersede()
            paginationGeneration = loadAdmission.generation
            pageWork?.cancel()
        }
        guard let token = loadAdmission.admit(
            kind: page == 1 ? .initial : .pagination, cursor: String(page)
        ) else { return nil }
        let request = PageRequest(token: token, source: listSource, page: page, replaces: false)
        loadingRequest = request
        loadFailure = nil
        isLoading = true
        return request
    }

    private func isCurrent(_ request: PageRequest) -> Bool {
        loadingRequest == request && loadAdmission.isCurrent(request.token)
            && listSource == request.source
    }

    private func finishPage(_ request: PageRequest, succeeded: Bool) {
        loadAdmission.finish(request.token, succeeded: succeeded)
        guard loadingRequest == request else { return }
        if !succeeded, loadFailure == nil, listSource == request.source, !request.replaces || items.isEmpty {
            loadFailure = FailureReceipt(
                source: request.source, page: request.page, replaces: request.replaces, failure: .cancelled
            )
        }
        loadingRequest = nil
        pageWork = nil
        isLoading = false
    }

    private func load(_ request: PageRequest) async {
        var succeeded = false
        defer { finishPage(request, succeeded: succeeded) }
        guard !Task.isCancelled, isCurrent(request) else { return }

        do {
            let list: [FollowingResult.FollowingItem]
            let reportedTotal: Int?
            let pageSize: Int

            if !request.source.remoteSearchQuery.isEmpty {
                pageSize = Self.searchPageSize
                let result = try await UserAPI.searchFollowings(
                    mid: request.source.mid,
                    name: request.source.remoteSearchQuery,
                    pn: request.page,
                    ps: pageSize
                )
                list = result.list ?? []
                reportedTotal = result.total
            } else if let tagid = request.source.tag {
                pageSize = Self.defaultPageSize
                list = try await UserAPI.getRelationTagMembers(
                    tagid: tagid,
                    pn: request.page,
                    ps: pageSize
                )
                reportedTotal = nil
            } else {
                pageSize = Self.defaultPageSize
                let result = switch request.source.mode {
                case .following:
                    try await UserAPI.getFollowing(
                        mid: request.source.mid,
                        pn: request.page,
                        ps: pageSize,
                        orderType: request.source.sortOrder.apiOrderType
                    )
                case .followers:
                    try await UserAPI.getFollowers(
                        mid: request.source.mid,
                        pn: request.page,
                        ps: pageSize
                    )
                }
                list = result.list ?? []
                reportedTotal = result.total
            }

            guard !Task.isCancelled, isCurrent(request) else { return }
            let newItems = list.map { user in
                FollowingItem(
                    mid: user.mid, uname: user.uname,
                    face: user.face, sign: user.sign,
                    isFollowing: request.source.ownFollowing
                        || user.attribute == 2 || user.attribute == 6
                )
            }
            let previousCount = items.count
            if request.replaces {
                items = FeedCollectionPolicy.replaceDeduplicated(newItems, id: \.mid)
            } else {
                FeedCollectionPolicy.appendDeduplicated(to: &items, incoming: newItems, id: \.mid)
            }
            let addedAny = request.replaces ? !items.isEmpty : items.count > previousCount
            hasMore = Self.resolvedHasMore(
                listCount: list.count,
                addedAny: addedAny,
                totalItemsCount: items.count,
                reportedTotal: reportedTotal,
                pageSize: pageSize
            )
            page = request.page + 1
            loadFailure = nil
            succeeded = true
        } catch let BiliError.apiError(code, message) {
            guard !Task.isCancelled, isCurrent(request) else { return }
            loadFailure = FailureReceipt(
                source: request.source, page: request.page, replaces: request.replaces,
                failure: code == 22115 ? .privacy : .other(message)
            )
        } catch {
            guard !Task.isCancelled, isCurrent(request), !error.isCancellation else { return }
            loadFailure = FailureReceipt(
                source: request.source, page: request.page, replaces: request.replaces,
                failure: .other(error.localizedDescription)
            )
        }
    }

    private func performFollow(_ request: FollowRequest) async {
        defer {
            if followOperations[request.mid] == request.id { followOperations[request.mid] = nil }
        }
        guard !Task.isCancelled, listSource == request.source,
              loadAdmission.generation == request.generation else { return }
        do {
            if request.following {
                try await UserAPI.follow(mid: request.mid)
            } else {
                try await UserAPI.unfollow(mid: request.mid)
            }
            guard !Task.isCancelled, followOperations[request.mid] == request.id,
                  listSource == request.source, loadAdmission.generation == request.generation,
                  let index = items.firstIndex(where: { $0.mid == request.mid }) else { return }
            items[index].isFollowing = request.following
        } catch {
            PlayerLog.log("[Following] toggle failed: \(error)")
            guard !Task.isCancelled, !error.isCancellation else { return }
            AppNoticeCenter.shared.showError(String(localized: "Follow failed"))
        }
    }
}

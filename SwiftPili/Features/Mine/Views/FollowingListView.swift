import SwiftUI

struct FollowingListView: View {
    enum Mode: Equatable, Sendable {
        case following
        case followers
    }

    struct FollowingItem: Identifiable, Equatable, Sendable {
        let mid: Int
        let uname: String
        let face: String
        let sign: String?
        var isFollowing: Bool
        var id: Int { mid }
    }

    var mode: Mode = .following
    var mid: Int?

    @State private var viewModel: FollowingListViewModel
    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var showManageGroups = false
    @State private var renameTarget: RelationTag?
    @State private var renameGroupName = ""
    @State private var deleteTarget: RelationTag?
    @State private var groupTarget: FollowingItem?
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.authManager) private var authManager
    @Environment(\.accountManager) private var accountManager

    init(mode: Mode = .following, mid: Int? = nil) {
        self.mode = mode
        self.mid = mid
        _viewModel = State(initialValue: FollowingListViewModel(mode: mode, mid: mid))
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.supportsGroups, !viewModel.tags.isEmpty {
                FollowingGroupChipsBar(
                    tags: viewModel.tags,
                    selectedTag: viewModel.selectedTag,
                    labelForTag: Self.tagDisplayName,
                    onSelectTag: { tagid in
                        viewModel.bind(authManager: authManager, accountManager: accountManager)
                        viewModel.selectTag(tagid)
                    },
                    onRenameTag: { tag in
                        guard FollowingListViewModel.isCustomGroup(tag) else { return }
                        renameGroupName = tag.name ?? ""
                        renameTarget = tag
                    },
                    onDeleteTag: { tag in
                        guard FollowingListViewModel.isCustomGroup(tag) else { return }
                        deleteTarget = tag
                    }
                )
                .frame(maxWidth: ReadableWidth.feed, alignment: .leading)
                .frame(maxWidth: .infinity)
            }

            FollowingCollectionView(
                rows: viewModel.rowModels,
                placeholderCount: viewModel.showsInitialPlaceholder ? 6 : 0,
                placeholderLabel: loadingAccessibilityLabel,
                footerState: viewModel.footerState,
                paginationGeneration: viewModel.paginationGeneration,
                onRefresh: {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    await viewModel.refresh()
                    return false
                },
                onNearEndAppear: {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    viewModel.requestMore()
                },
                onFooterAction: {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    if let failure = viewModel.loadFailure {
                        viewModel.requestMore(retrying: failure)
                    }
                },
                onSelectUser: { userMid in
                    if let user = viewModel.item(withMid: userMid) {
                        UserSpaceSeedCache.seedProfile(mid: userMid, name: user.uname, face: user.face)
                    }
                    coordinator.navigate(to: .userSpace(userMid))
                },
                onGroupTap: { userMid in
                    if let user = viewModel.item(withMid: userMid) {
                        groupTarget = user
                    }
                },
                onFollowTap: { userMid in
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    viewModel.toggleFollow(userMid: userMid)
                }
            )
            .overlay {
                if viewModel.displayedItems.isEmpty, !viewModel.showsInitialPlaceholder {
                    if let failure = viewModel.loadFailure {
                        failureView(failure)
                    } else if viewModel.isSearchActive {
                        ContentUnavailableView.search(text: viewModel.trimmedSearchQuery)
                    } else if viewModel.page > 1 {
                        if mode == .following {
                            ContentUnavailableView("No People You Follow", systemImage: "person.2")
                        } else {
                            ContentUnavailableView("Followers", systemImage: "person.2")
                        }
                    }
                }
            }
        }
        .appAmbientBrowseBackground()
        .navigationTitle(mode == .following ? Text("Following") : Text("Followers"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchQuery, prompt: Text(searchPrompt))
        .onChange(of: viewModel.searchQuery) { _, newValue in
            viewModel.bind(authManager: authManager, accountManager: accountManager)
            viewModel.handleSearchQueryChange(newValue)
        }
        .onSubmit(of: .search) {
            viewModel.bind(authManager: authManager, accountManager: accountManager)
            viewModel.submitSearch()
        }
        .toolbar {
            if viewModel.supportsGroups {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    sortMenuButton
                    groupActionsMenu
                }
            }
        }
        .alert(Text("New Group"), isPresented: $showCreateGroup) {
            TextField(String(localized: "Group Name"), text: $newGroupName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newGroupName
                Task {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    await viewModel.createGroup(name: name)
                }
            }
            .disabled(FollowingListViewModel.normalizedGroupName(newGroupName) == nil)
        }
        .alert(Text("Rename Group"), isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField(String(localized: "Group Name"), text: $renameGroupName)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Save") {
                guard let target = renameTarget else { return }
                let name = renameGroupName
                renameTarget = nil
                Task {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    await viewModel.renameGroup(tagID: target.tagid, name: name)
                }
            }
            .disabled(FollowingListViewModel.normalizedGroupName(renameGroupName) == nil)
        }
        .confirmationDialog(
            deleteDialogTitle(for: deleteTarget),
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete Group"), role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                Task {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    await viewModel.deleteGroup(tagID: target.tagid)
                }
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("Members in this group will remain followed.")
        }
        .alert("Operation Failed", isPresented: Binding(
            get: { !showManageGroups && viewModel.groupActionError != nil },
            set: { if !$0 { viewModel.clearGroupActionError() } }
        )) {
            Button("OK") { viewModel.clearGroupActionError() }
        } message: {
            Text(viewModel.groupActionError ?? "")
        }
        .sheet(isPresented: $showManageGroups) {
            ManageFollowGroupsSheet(viewModel: viewModel)
                .appStandardSheetSurface()
                .appAdaptiveSheet(padSizing: .form)
        }
        .sheet(item: $groupTarget) { user in
            FollowGroupSheet(user: user, tags: viewModel.tags) {
                Task {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    await viewModel.loadTags()
                    if viewModel.selectedTag != nil { viewModel.reloadForSelectedTag() }
                }
            }
            .appStandardSheetSurface()
            .appAdaptiveSheet(padSizing: .form)
        }
        .task {
            viewModel.bind(authManager: authManager, accountManager: accountManager)
            await viewModel.loadInitialIfNeeded()
        }
        .onDisappear {
            viewModel.cancelPendingSearch()
        }
    }

    // MARK: - Follow groups

    static func tagDisplayName(_ tag: RelationTag) -> String {
        switch tag.tagid {
        case -10: String(localized: "Special Follow")
        case 0: String(localized: "Default Group")
        default: tag.name ?? "\(tag.tagid)"
        }
    }
}

private extension FollowingListView {
    var searchPrompt: String {
        mode == .following
            ? String(localized: "Search following")
            : String(localized: "Search followers")
    }

    var loadingAccessibilityLabel: String {
        let title = mode == .following ? String(localized: "Following") : String(localized: "Followers")
        return String(format: String(localized: "Loading %@"), title)
    }

    var sortMenuButton: some View {
        Menu {
            ForEach(FollowingSortOrder.allCases) { order in
                Button {
                    viewModel.bind(authManager: authManager, accountManager: accountManager)
                    viewModel.selectSortOrder(order)
                } label: {
                    if viewModel.sortOrder == order {
                        Label(order.title, systemImage: "checkmark")
                    } else {
                        Text(order.title)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .foregroundStyle(viewModel.sortOrder == .mostVisited ? Color.biliAccent : Color.primary)
        }
        .disabled(!viewModel.supportsSorting)
        .accessibilityLabel(Text("Sort"))
    }

    var groupActionsMenu: some View {
        Menu {
            Button {
                newGroupName = ""
                showCreateGroup = true
            } label: {
                Label(String(localized: "New Group"), systemImage: "folder.badge.plus")
            }
            Button {
                showManageGroups = true
            } label: {
                Label(String(localized: "Manage Groups"), systemImage: "folder.badge.gearshape")
            }
        } label: {
            Image(systemName: "folder.badge.gearshape")
        }
        .disabled(viewModel.isMutatingGroup)
        .accessibilityLabel(Text("Manage Groups"))
    }

    func deleteDialogTitle(for tag: RelationTag?) -> String {
        guard let tag else { return String(localized: "Delete Group") }
        return String(format: String(localized: "Delete “%@”?"), Self.tagDisplayName(tag))
    }

    @ViewBuilder
    func failureView(_ receipt: FollowingListViewModel.FailureReceipt) -> some View {
        FollowingFailureOverlay(
            kind: receipt.failure,
            isFollowingMode: mode == .following,
            onRetry: {
                viewModel.bind(authManager: authManager, accountManager: accountManager)
                viewModel.requestMore(retrying: receipt)
            }
        )
    }
}

private struct ManageFollowGroupsSheet: View {
    let viewModel: FollowingListViewModel

    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var renameTarget: RelationTag?
    @State private var renameGroupName = ""
    @State private var deleteTarget: RelationTag?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.authManager) private var authManager
    @Environment(\.accountManager) private var accountManager

    var body: some View {
        NavigationStack {
            List {
                Section(header: Text("Custom Groups")) {
                    if viewModel.customTags.isEmpty {
                        Text("No custom groups yet")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.customTags) { tag in
                            customGroupRow(tag)
                        }
                    }

                    Button {
                        newGroupName = ""
                        showCreateGroup = true
                    } label: {
                        Label("New Group", systemImage: "folder.badge.plus")
                            .frame(minHeight: 44)
                    }
                    .disabled(viewModel.isMutatingGroup)
                }

                if !viewModel.builtInTags.isEmpty {
                    Section(header: Text("Built-in Groups")) {
                        ForEach(viewModel.builtInTags) { tag in
                            builtInGroupRow(tag)
                        }
                    }
                }
            }
            .readableFormWidth(.grouped)
            .navigationTitle(Text("Manage Groups"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if viewModel.isMutatingGroup {
                    ToolbarItem(placement: .topBarLeading) {
                        ProgressView().controlSize(.small)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(Text("New Group"), isPresented: $showCreateGroup) {
                TextField(String(localized: "Group Name"), text: $newGroupName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let name = newGroupName
                    Task {
                        viewModel.bind(authManager: authManager, accountManager: accountManager)
                        await viewModel.createGroup(name: name)
                    }
                }
                .disabled(FollowingListViewModel.normalizedGroupName(newGroupName) == nil)
            }
            .alert(Text("Rename Group"), isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField(String(localized: "Group Name"), text: $renameGroupName)
                Button("Cancel", role: .cancel) { renameTarget = nil }
                Button("Save") {
                    guard let target = renameTarget else { return }
                    let name = renameGroupName
                    renameTarget = nil
                    Task {
                        viewModel.bind(authManager: authManager, accountManager: accountManager)
                        await viewModel.renameGroup(tagID: target.tagid, name: name)
                    }
                }
                .disabled(FollowingListViewModel.normalizedGroupName(renameGroupName) == nil)
            }
            .confirmationDialog(
                deleteDialogTitle(for: deleteTarget),
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete Group"), role: .destructive) {
                    guard let target = deleteTarget else { return }
                    deleteTarget = nil
                    Task {
                        viewModel.bind(authManager: authManager, accountManager: accountManager)
                        await viewModel.deleteGroup(tagID: target.tagid)
                    }
                }
                Button("Cancel", role: .cancel) { deleteTarget = nil }
            } message: {
                Text("Members in this group will remain followed.")
            }
            .alert("Operation Failed", isPresented: Binding(
                get: { viewModel.groupActionError != nil },
                set: { if !$0 { viewModel.clearGroupActionError() } }
            )) {
                Button("OK") { viewModel.clearGroupActionError() }
            } message: {
                Text(viewModel.groupActionError ?? "")
            }
        }
        .accentContentBoundary()
        .task {
            viewModel.bind(authManager: authManager, accountManager: accountManager)
            if viewModel.tags.isEmpty {
                await viewModel.loadTags()
            }
        }
    }

    private func customGroupRow(_ tag: RelationTag) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(FollowingListView.tagDisplayName(tag))
                    .foregroundStyle(.primary)
                if let count = tag.count {
                    Text(verbatim: "\(count)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                renameGroupName = tag.name ?? ""
                renameTarget = tag
            } label: {
                Image(systemName: "pencil")
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.isMutatingGroup)
            .accessibilityLabel(Text("Rename Group"))

            Button(role: .destructive) {
                deleteTarget = tag
            } label: {
                Image(systemName: "trash")
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.isMutatingGroup)
            .accessibilityLabel(Text("Delete Group"))
        }
        .frame(minHeight: 44)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteTarget = tag
            } label: {
                Label(String(localized: "Delete Group"), systemImage: "trash")
            }
            .disabled(viewModel.isMutatingGroup)

            Button {
                renameGroupName = tag.name ?? ""
                renameTarget = tag
            } label: {
                Label(String(localized: "Rename Group"), systemImage: "pencil")
            }
            .tint(Color.biliAccent)
            .disabled(viewModel.isMutatingGroup)
        }
    }

    private func builtInGroupRow(_ tag: RelationTag) -> some View {
        HStack(spacing: 10) {
            Image(systemName: tag.tagid == -10 ? "star.fill" : "folder")
                .font(.subheadline)
                .foregroundStyle(tag.tagid == -10 ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                .frame(width: 22)

            Text(FollowingListView.tagDisplayName(tag))
                .foregroundStyle(.secondary)

            Spacer()

            if let count = tag.count {
                Text(verbatim: "\(count)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 44)
    }

    private func deleteDialogTitle(for tag: RelationTag?) -> String {
        guard let tag else { return String(localized: "Delete Group") }
        return String(format: String(localized: "Delete “%@”?"), FollowingListView.tagDisplayName(tag))
    }
}

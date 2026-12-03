import SwiftUI

private struct MomentComposeSession: Identifiable {
    let id = UUID()
    let sessionGeneration: UUID
    let identityRevision: UInt64
}

private enum DynamicsPrimaryTab: String, Hashable, Sendable {
    case all
    case bangumi
    case article

    init(selection: DynamicFeedSelection) {
        switch selection {
        case .category(.bangumi): self = .bangumi
        case .category(.article): self = .article
        case .category(.all), .people: self = .all
        }
    }
}

struct DynamicsView: View {
    @State private var viewModel = DynamicsViewModel()
    @State private var visitedTabs: [DynamicsPrimaryTab] = [.all]
    @State private var allTabAuthorMID: Int?
    @State private var peopleCatalog = DynamicsFollowingPeopleCatalog()
    @State private var followGroupStore = DynamicsFollowGroupStore()
    @State private var followGroupPickCount = 0
    @State private var composeSession: MomentComposeSession?
    @State private var showFollowingPeople = false
    @State private var previewImages: ImagePreviewItem?
    @State private var commentTarget: DynamicFeedResult.DynamicItem?
    @State private var repostTarget: DynamicFeedResult.DynamicItem?
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesRegularChrome: Bool { horizontalSizeClass == .regular }
    private var activePrimaryTab: DynamicsPrimaryTab { DynamicsPrimaryTab(selection: viewModel.selection) }

    private func selection(for tab: DynamicsPrimaryTab) -> DynamicFeedSelection {
        switch tab {
        case .all:
            if let mid = allTabAuthorMID {
                return .people(authorMID: mid)
            }
            return .category(.all)
        case .bangumi:
            return .category(.bangumi)
        case .article:
            return .category(.article)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            DynamicsTopHeaderBar(
                activeTab: activePrimaryTab,
                hasActiveAuthorFilter: allTabAuthorMID != nil,
                showsComposeButton: !usesRegularChrome && AuthManager.shared.isLoggedIn,
                onSelectTab: { tab in
                    selectPrimaryTab(tab)
                },
                onCompose: beginComposeMoment
            )

            if AuthManager.shared.isLoggedIn,
               activePrimaryTab == .all,
               allTabAuthorMID == nil,
               followGroupStore.tags.contains(where: { $0.tagid != 0 })
            {
                followGroupFilterStrip
            }

            ZStack {
                ForEach(visitedTabs, id: \.self) { tab in
                    let isSelected = activePrimaryTab == tab
                    let resolvedSelection = selection(for: tab)
                    DynamicsFeedTabView(
                        primaryTab: tab,
                        tabSelection: resolvedSelection,
                        selectionKey: DynamicsSelectionKey(resolvedSelection),
                        isSelected: isSelected,
                        viewModel: viewModel,
                        peopleCatalog: peopleCatalog,
                        coordinator: coordinator,
                        onSelectAuthor: { authorMID in
                            selectAllTabAuthor(authorMID)
                        },
                        onMoreFollowing: { showFollowingPeople = true },
                        onPreviewImage: { previewImages = $0 },
                        onCommentFallback: { commentTarget = $0 },
                        onRepost: { repostTarget = $0 }
                    )
                    .opacity(isSelected ? 1 : 0)
                    .allowsHitTesting(isSelected)
                    .accessibilityHidden(!isSelected)
                    .zIndex(isSelected ? 1 : 0)
                }
            }
            .transaction { $0.animation = nil }
        }
        .appAmbientBrowseBackground()
        .navigationTitle("Moments")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(usesRegularChrome ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if usesRegularChrome, AuthManager.shared.isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        beginComposeMoment()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .tint(Color.primary)
                    .accessibilityLabel(Text("New Moment"))
                }
            }
        }
        .sheet(item: $composeSession) { session in
            ComposeMomentView { text, pictures in
                let outcome = await viewModel.postMoment(
                    text: text,
                    pictures: pictures,
                    expectedSession: session.sessionGeneration,
                    expectedIdentityRevision: session.identityRevision
                )
                if case .posted = outcome,
                   AuthManager.shared.isLoggedIn,
                   AuthManager.shared.sessionGeneration == session.sessionGeneration,
                   AccountManager.shared.identityRevision == session.identityRevision {
                    Task { await viewModel.refresh() }
                }
                return outcome
            }
        }
        .sheet(item: $commentTarget) { item in
            DynamicCommentSheet(item: item)
                .appAdaptiveSheet(padSizing: .page)
        }
        .sheet(item: $repostTarget) { item in
            RepostSheet(item: item) { text in
                await viewModel.repost(item: item, content: text)
            }
        }
        .sheet(isPresented: $showFollowingPeople) {
            DynamicsFollowingPeoplePickerSheet(
                catalog: peopleCatalog,
                selectedMID: allTabAuthorMID,
                onSelect: { authorMID in
                    selectAllTabAuthor(authorMID)
                }
            )
            .appAdaptiveSheet(padSizing: .form)
        }
        .imagePreview(item: $previewImages)
        .task {
            FeedPerformanceSignposts.screenAdmission(.dynamics)
            if viewModel.items.isEmpty {
                await viewModel.load()
            }
        }
        .task(id: AuthManager.shared.isLoggedIn) {
            if AuthManager.shared.isLoggedIn {
                async let people: () = peopleCatalog.loadRecentPeopleIfNeeded()
                async let groups: () = followGroupStore.loadTagsIfNeeded()
                _ = await (people, groups)
            } else {
                allTabAuthorMID = nil
                followGroupStore.reset()
                viewModel.activeFollowGroupMIDs = nil
            }
        }
    }

    private var followGroupFilterStrip: some View {
        let selectedTagKey = followGroupStore.selectedTag?.tagid ?? Int.min
        return UnifiedSingleRowFilterBar(
            scrollTargetID: AnyHashable(selectedTagKey),
            selectionHapticTrigger: followGroupPickCount
        ) {
            let isAllSelected = followGroupStore.selectedTag == nil
            Button {
                guard !isAllSelected else { return }
                followGroupPickCount &+= 1
                Task {
                    _ = await followGroupStore.selectTag(nil)
                    viewModel.activeFollowGroupMIDs = nil
                }
            } label: {
                UnifiedFilterChipLabel(
                    title: String(localized: "All Following"),
                    isSelected: isAllSelected
                )
            }
            .buttonStyle(.appControl)
            .id(AnyHashable(Int.min))

            ForEach(followGroupStore.tags) { tag in
                let isSelected = followGroupStore.selectedTag?.tagid == tag.tagid
                let isSpecial = tag.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID
                Button {
                    guard !isSelected else { return }
                    followGroupPickCount &+= 1
                    Task {
                        let mids = await followGroupStore.selectTag(tag)
                        viewModel.activeFollowGroupMIDs = mids
                    }
                } label: {
                    UnifiedFilterChipLabel(
                        title: isSpecial ? String(localized: "Special Follow") : (tag.name ?? ""),
                        leadingSystemImage: isSpecial ? "star.fill" : nil,
                        isSelected: isSelected,
                        isLoading: followGroupStore.isLoadingMembers && isSelected
                    )
                }
                .buttonStyle(.appControl)
                .id(AnyHashable(tag.tagid))
            }
        }
    }

    private func beginComposeMoment() {
        guard AuthManager.shared.isLoggedIn else { return }
        composeSession = MomentComposeSession(
            sessionGeneration: AuthManager.shared.sessionGeneration,
            identityRevision: AccountManager.shared.identityRevision
        )
    }

    private func selectPrimaryTab(_ tab: DynamicsPrimaryTab) {
        if !visitedTabs.contains(tab) {
            visitedTabs.append(tab)
        }
        if tab == .all, activePrimaryTab == .all, allTabAuthorMID != nil {
            allTabAuthorMID = nil
            viewModel.select(.category(.all))
            return
        }
        viewModel.select(selection(for: tab))
    }

    private func selectAllTabAuthor(_ authorMID: Int?) {
        allTabAuthorMID = authorMID
        if !visitedTabs.contains(.all) {
            visitedTabs.append(.all)
        }
        let target: DynamicFeedSelection = if let authorMID {
            .people(authorMID: authorMID)
        } else {
            .category(.all)
        }
        viewModel.select(target)
    }
}

private enum DynamicsSelectionKey: Equatable, Sendable {
    case category(DynamicsViewModel.FeedFilter), people(Int?)
    init(_ selection: DynamicFeedSelection) {
        switch selection {
        case .category(let filter): self = .category(filter)
        case .people(let mid): self = .people(mid)
        }
    }
}

private enum DynamicsFeedbackKey: Equatable, Sendable {
    case none, signIn, error(String), empty(DynamicsSelectionKey)
    init(_ state: DynamicsEmptyFeedbackState) {
        switch state {
        case .none: self = .none
        case .signIn: self = .signIn
        case .error(let msg): self = .error(msg)
        case .empty(let sel): self = .empty(DynamicsSelectionKey(sel))
        }
    }
}

private struct DynamicsRenderKey: Equatable {
    let itemsRevision: UInt64
    let peopleHeader: DynamicsPeopleHeaderState?
    let inlineFeedback: DynamicsFeedbackKey
    let placeholderCount, scrollToTopTick: Int
    let showsPaginationSpinner, isActive, isDynamicsTabSelected: Bool
}

private struct EquatableDynamicsCollectionHost<Content: View>: View, Equatable {
    let key: DynamicsRenderKey
    @ViewBuilder let content: () -> Content
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    var body: some View { content() }
}

@MainActor
private final class DynamicsTabCache {
    struct Snapshot {
        let items: [DynamicFeedResult.DynamicItem]
        let fingerprints: [DynamicsItemFingerprint]
        let itemsRevision: UInt64
        let peopleHeader: DynamicsPeopleHeaderState?
        let feedbackState: DynamicsEmptyFeedbackState
        let usesInlinePeopleFeedback, showsPaginationSpinner: Bool
        let placeholderCount: Int
    }

    private var hasSynced = false
    private var lastSelection: DynamicFeedSelection?
    private var lastSourceRevision: UInt64 = 0
    private var localRevision: UInt64 = 0
    var snapshot = Snapshot(
        items: [], fingerprints: [], itemsRevision: 0, peopleHeader: nil, feedbackState: .none,
        usesInlinePeopleFeedback: false, showsPaginationSpinner: false, placeholderCount: 0
    )

    func sync(
        primaryTab: DynamicsPrimaryTab,
        tabSelection: DynamicFeedSelection,
        viewModel: DynamicsViewModel,
        peopleCatalog: DynamicsFollowingPeopleCatalog,
        isAccessibilitySize: Bool
    ) -> Snapshot {
        let tabItems = viewModel.displayedItems(for: tabSelection)
        let sourceRevision = viewModel.itemsRevision
        let isLoggedIn = AuthManager.shared.isLoggedIn
        let showsPeopleRail = isLoggedIn && primaryTab == .all
        let feedbackState: DynamicsEmptyFeedbackState = if !isLoggedIn {
            .signIn
        } else if tabItems.isEmpty, let tabError = viewModel.displayedError(for: tabSelection) {
            .error(tabError)
        } else if tabItems.isEmpty, viewModel.displayedHasLoaded(for: tabSelection) {
            .empty(tabSelection)
        } else {
            .none
        }
        let usesInline = showsPeopleRail && feedbackState != .none
        let peopleHeader: DynamicsPeopleHeaderState?
        if showsPeopleRail {
            let activeMID = tabSelection.authorMID
            let selectedPerson = peopleCatalog.person(for: activeMID)
            peopleHeader = DynamicsPeopleHeaderState(
                people: peopleCatalog.recentPeople,
                selectedMID: activeMID,
                selectedPerson: selectedPerson,
                viewingPersonName: selectedPerson?.displayName,
                isLoading: peopleCatalog.isLoadingRecent,
                hasLoaded: peopleCatalog.recentHasLoaded,
                hasMore: peopleCatalog.recentHasMore,
                failure: peopleCatalog.recentFailure,
                usesAccessibilityLayout: isAccessibilitySize
            )
        } else {
            peopleHeader = nil
        }

        let fingerprints: [DynamicsItemFingerprint]
        if hasSynced, lastSelection == tabSelection, lastSourceRevision == sourceRevision {
            fingerprints = snapshot.fingerprints
        } else {
            hasSynced = true
            lastSelection = tabSelection
            lastSourceRevision = sourceRevision
            localRevision &+= 1
            fingerprints = tabItems.map(DynamicsItemFingerprint.init)
        }

        snapshot = Snapshot(
            items: tabItems,
            fingerprints: fingerprints,
            itemsRevision: localRevision,
            peopleHeader: peopleHeader,
            feedbackState: feedbackState,
            usesInlinePeopleFeedback: usesInline,
            showsPaginationSpinner: viewModel.displayedIsLoading(for: tabSelection) && !tabItems.isEmpty,
            placeholderCount: (isLoggedIn && tabItems.isEmpty && feedbackState == .none) ? 6 : 0
        )
        return snapshot
    }
}

private struct DynamicsFeedTabView: View, Equatable {
    let primaryTab: DynamicsPrimaryTab
    let tabSelection: DynamicFeedSelection
    let selectionKey: DynamicsSelectionKey
    let isSelected: Bool
    let viewModel: DynamicsViewModel
    let peopleCatalog: DynamicsFollowingPeopleCatalog
    let coordinator: AppCoordinator
    let onSelectAuthor: (Int?) -> Void
    let onMoreFollowing: () -> Void
    let onPreviewImage: (ImagePreviewItem) -> Void
    let onCommentFallback: (DynamicFeedResult.DynamicItem) -> Void
    let onRepost: (DynamicFeedResult.DynamicItem) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var cache = DynamicsTabCache()

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.primaryTab == rhs.primaryTab
            && lhs.selectionKey == rhs.selectionKey
            && lhs.isSelected == rhs.isSelected
            && lhs.viewModel === rhs.viewModel
            && lhs.peopleCatalog === rhs.peopleCatalog
            && lhs.coordinator === rhs.coordinator
    }

    var body: some View {
        let snap = isSelected
            ? cache.sync(
                primaryTab: primaryTab,
                tabSelection: tabSelection,
                viewModel: viewModel,
                peopleCatalog: peopleCatalog,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
            : cache.snapshot
        let showsOverlay = !snap.usesInlinePeopleFeedback && snap.feedbackState != .none
        let inlineFeedback = snap.usesInlinePeopleFeedback ? snap.feedbackState : .none
        let renderKey = DynamicsRenderKey(
            itemsRevision: snap.itemsRevision,
            peopleHeader: snap.peopleHeader,
            inlineFeedback: DynamicsFeedbackKey(inlineFeedback),
            placeholderCount: snap.placeholderCount,
            scrollToTopTick: coordinator.scrollToTopTick,
            showsPaginationSpinner: snap.showsPaginationSpinner,
            isActive: isSelected,
            isDynamicsTabSelected: coordinator.selectedTab == .dynamics
        )

        ZStack {
            EquatableDynamicsCollectionHost(key: renderKey) {
                DynamicsFeedCollectionView(
                    items: snap.items,
                    fingerprints: snap.fingerprints,
                    itemsRevision: snap.itemsRevision,
                    interactionStore: viewModel.interactions,
                    peopleHeader: snap.peopleHeader,
                    inlineFeedback: inlineFeedback,
                    placeholderCount: snap.placeholderCount,
                    showsPaginationSpinner: snap.showsPaginationSpinner,
                    isActive: renderKey.isActive,
                    isDynamicsTabSelected: renderKey.isDynamicsTabSelected,
                    scrollToTopTick: renderKey.scrollToTopTick,
                    actions: makeCollectionActions()
                )
            }
            .contentLinks(presentsFeedback: false, isCurrent: { isSelected })
            .opacity(showsOverlay ? 0 : 1)
            .allowsHitTesting(!showsOverlay)
            .accessibilityHidden(showsOverlay)

            if showsOverlay {
                feedbackView(for: snap.feedbackState)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func makeCollectionActions() -> DynamicsFeedCollectionActions {
        DynamicsFeedCollectionActions(
            onRefresh: {
                if primaryTab == .all {
                    async let feedRefresh: Void = viewModel.refresh()
                    async let peopleRefresh: Void = peopleCatalog.refreshRecentPeople()
                    _ = await (feedRefresh, peopleRefresh)
                } else {
                    await viewModel.refresh()
                }
                return false
            },
            onNearEndAppear: {
                guard tabSelection == viewModel.selection else { return }
                Task { await viewModel.load() }
            },
            onOpenPost: { postID in
                coordinator.navigate(to: .momentDetail(postID))
            },
            onOpenProfile: { mid in
                coordinator.navigate(to: .userSpace(mid))
            },
            onOpenVideo: { target in
                coordinator.navigateToVideo(target)
            },
            onOpenArticle: { cvid in
                coordinator.navigate(to: .articleReader(cvid))
            },
            onOpenLiveRoom: { roomID in
                coordinator.navigate(to: .liveRoom(roomID))
            },
            onImageTap: onPreviewImage,
            onRepost: onRepost,
            onComment: { item in
                if let postID = item.idStr, !postID.isEmpty {
                    coordinator.navigate(to: .momentDetail(postID))
                } else {
                    onCommentFallback(item)
                }
            },
            onLike: { item in
                Task { await viewModel.toggleLike(for: item) }
            },
            makePeopleHeader: { state in
                AnyView(peopleHeaderView(for: state))
            },
            makeFeedbackView: { state in
                AnyView(feedbackView(for: state))
            }
        )
    }

    private func peopleHeaderView(for state: DynamicsPeopleHeaderState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DynamicsFollowingPeopleRail(
                people: state.people,
                selectedMID: state.selectedMID,
                selectedPerson: state.selectedPerson,
                isLoading: state.isLoading,
                hasLoaded: state.hasLoaded,
                hasMore: state.hasMore,
                failure: state.failure,
                usesAccessibilityLayout: state.usesAccessibilityLayout,
                onSelectAll: { onSelectAuthor(nil) },
                onSelect: { onSelectAuthor($0.mid) },
                onMore: onMoreFollowing,
                onLoadMore: { Task { await peopleCatalog.loadMoreRecentPeople() } },
                onRetry: { Task { await peopleCatalog.loadMoreRecentPeople() } }
            )

            if let viewingName = state.viewingPersonName {
                HStack(spacing: 8) {
                    Text("Viewing \(viewingName)'s dynamics")
                        .appFont(.messageMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        onSelectAuthor(nil)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                            Text("All")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(Color.biliAccent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(AppFill.card, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func feedbackView(for state: DynamicsEmptyFeedbackState) -> some View {
        switch state {
        case .none:
            EmptyView()
        case .signIn:
            signInState
        case .error(let message):
            errorState(message)
        case .empty(let selection):
            emptyState(for: selection)
        }
    }

    private func errorState(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't Load Feed", systemImage: "exclamationmark.triangle")
        } description: {
            Text(tabSelection == .category(.bangumi)
                ? message + "\n" + String(localized: "This usually means the account isn't following any anime yet.")
                : message)
        } actions: {
            Button("Retry") {
                Task { await viewModel.refresh() }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private func emptyState(for selection: DynamicFeedSelection) -> some View {
        switch selection {
        case .category(.all), .people(authorMID: nil):
            ContentUnavailableView(
                "No Moments",
                systemImage: "bolt.horizontal",
                description: Text("Posts from people you follow will appear here.")
            )
        case .category(.bangumi):
            ContentUnavailableView(
                "No Anime Updates",
                systemImage: "sparkles.tv",
                description: Text("Follow some anime and their updates will appear here.")
            )
        case .category(.article):
            ContentUnavailableView(
                "No Articles",
                systemImage: "doc.richtext",
                description: Text("Articles from people you follow will appear here.")
            )
        case .people:
            ContentUnavailableView(
                "No Moments",
                systemImage: "bolt.horizontal",
                description: Text("No dynamics from this person yet.")
            )
        }
    }

    private var signInState: some View {
        ContentUnavailableView {
            Label("Sign In Required", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text("Sign in to view dynamics.")
        } actions: {
            Button("Sign In") { coordinator.presentLogin() }
        }
    }
}

private struct DynamicsTopHeaderBar: View, Equatable {
    let activeTab: DynamicsPrimaryTab
    let hasActiveAuthorFilter: Bool
    let showsComposeButton: Bool
    let onSelectTab: (DynamicsPrimaryTab) -> Void
    let onCompose: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.activeTab == rhs.activeTab
            && lhs.hasActiveAuthorFilter == rhs.hasActiveAuthorFilter
            && lhs.showsComposeButton == rhs.showsComposeButton
    }

    private var tabItems: [SectionTabBar<String>.Item] {
        [
            .init(
                id: "all",
                label: Text(DynamicsViewModel.FeedFilter.all.title),
                isSelected: activeTab == .all
            ) { onSelectTab(.all) },
            .init(
                id: "bangumi",
                label: Text(DynamicsViewModel.FeedFilter.bangumi.title),
                isSelected: activeTab == .bangumi
            ) { onSelectTab(.bangumi) },
            .init(
                id: "article",
                label: Text(DynamicsViewModel.FeedFilter.article.title),
                isSelected: activeTab == .article
            ) { onSelectTab(.article) },
        ]
    }

    var body: some View {
        HStack(spacing: 10) {
            SectionTabBar(items: tabItems, isScrollable: true, enablesSelectionHaptic: true)

            Spacer(minLength: 0)

            if showsComposeButton {
                AppTopBarCircleButton(
                    systemImage: "square.and.pencil",
                    accessibilityLabel: "New Moment",
                    action: onCompose
                )
            }
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

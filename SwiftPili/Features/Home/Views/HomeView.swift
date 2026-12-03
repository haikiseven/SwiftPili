import SwiftUI

enum HomeSection: String, CaseIterable {
    case recommend = "Recommend"
    case popular = "Popular"
    case ranking = "Ranking"
    case anime = "Anime"
    case movies = "Movies"

    var title: String {
        switch self {
        case .recommend: String(localized: "Recommend")
        case .popular: String(localized: "Popular")
        case .ranking: String(localized: "Ranking")
        case .anime: String(localized: "Anime")
        case .movies: String(localized: "Movies")
        }
    }

    var icon: String {
        switch self {
        case .recommend: "sparkles"
        case .popular: "flame"
        case .ranking: "chart.bar"
        case .anime: "sparkles.tv"
        case .movies: "film"
        }
    }
}

struct HomeView: View {
    @State private var selectedSection: HomeSection = HomeChannelPreferences.shared.visibleSections.first ?? .recommend
    @State private var visitedSections: [HomeSection] = [HomeChannelPreferences.shared.visibleSections.first ?? .recommend]
    @State private var recentSections: [HomeSection] = [HomeChannelPreferences.shared.visibleSections.first ?? .recommend]
    @State private var viewModel = HomeViewModel()
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppMotion private var motion
    private let channelPreferences = HomeChannelPreferences.shared

    private static let maxVisitedSections = 3
    private var usesRegularChrome: Bool { horizontalSizeClass == .regular }

    var body: some View {
        VStack(spacing: 0) {
            homeHeaderBar
            sectionContent
        }
        .appAmbientBrowseBackground()
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(usesRegularChrome ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if usesRegularChrome, AuthManager.shared.isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    HomeUnreadBellButton(style: .toolbar) {
                        coordinator.navigate(to: .messages)
                    }
                }
            }
        }
        .onChange(of: channelPreferences.visibleSections) { _, visible in
            if !visible.contains(selectedSection), let first = visible.first {
                selectSection(first)
            }
        }
        .background {
            HomePopularPreloader(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var homeHeaderBar: some View {
        let visibleSections = channelPreferences.visibleSections
        return Group {
            if usesRegularChrome {
                HomeSectionPillBar(
                    sections: visibleSections,
                    selection: selectedSection,
                    onSelect: selectSection
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSpacing.l)
                .padding(.vertical, AppSpacing.xs)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    HomeSectionPillBar(
                        sections: visibleSections,
                        selection: selectedSection,
                        onSelect: selectSection
                    )
                    Spacer(minLength: 0)
                    if AuthManager.shared.isLoggedIn {
                        HomeUnreadBellButton(style: .circle) {
                            coordinator.navigate(to: .messages)
                        }
                    }
                }
                .padding(.horizontal, AppSpacing.m)
                .padding(.vertical, 6)
            }
        }
    }

    private func selectSection(_ newSection: HomeSection) {
        recentSections.removeAll { $0 == newSection }
        recentSections.append(newSection)
        if !visitedSections.contains(newSection) {
            visitedSections.append(newSection)
            if visitedSections.count > Self.maxVisitedSections,
               let evictTarget = recentSections.first(where: { $0 != newSection && $0 != .recommend }) {
                visitedSections.removeAll { $0 == evictTarget }
                recentSections.removeAll { $0 == evictTarget }
            }
        }
        selectedSection = newSection
    }

    private var sectionContent: some View {
        ZStack {
            ForEach(HomeSection.allCases, id: \.self) { section in
                if visitedSections.contains(section) {
                    let isSelected = selectedSection == section
                    HomeSectionTabContainer(
                        section: section,
                        isSelected: isSelected,
                        viewModel: viewModel,
                        coordinator: coordinator
                    )
                    .opacity(isSelected ? 1 : 0)
                    .animation(motion.animation(normal: .smooth(duration: 0.18, extraBounce: 0)), value: isSelected)
                    .allowsHitTesting(isSelected)
                    .accessibilityHidden(!isSelected)
                    .zIndex(isSelected ? 1 : 0)
                }
            }
        }
    }
}

private struct HomeUnreadBellButton: View {
    enum Style {
        case toolbar
        case circle
    }

    let style: Style
    let action: () -> Void

    var body: some View {
        let badge = MessageUnreadCenter.shared.badgeText
        switch style {
        case .toolbar:
            Button(action: action) {
                Image(systemName: "bell")
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            badgeView(badge)
                                .offset(x: 8, y: -6)
                        }
                    }
            }
            .tint(Color.primary)
            .accessibilityLabel(Text("Messages"))
        case .circle:
            AppTopBarCircleButton(systemImage: "bell", accessibilityLabel: "Messages", action: action)
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        badgeView(badge)
                            .offset(x: 2, y: -2)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private func badgeView(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.red, in: Capsule())
    }
}

private struct HomePopularPreloader: View {
    let viewModel: HomeViewModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: viewModel.feedback(for: .recommended).hasSucceeded) {
                await preloadPopularIfIdle()
            }
    }

    private func preloadPopularIfIdle() async {
        guard viewModel.feedback(for: .recommended).hasSucceeded,
              viewModel.popularItems.isEmpty else { return }
        let popularFeedback = viewModel.feedback(for: .popular)
        guard !popularFeedback.hasSucceeded, !popularFeedback.isLoading, popularFeedback.failure == nil else {
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, viewModel.popularItems.isEmpty else { return }
        await viewModel.loadPopular()
    }
}

private struct HomeSectionTabContainer: View, Equatable {
    let section: HomeSection
    let isSelected: Bool
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.section == rhs.section
            && lhs.isSelected == rhs.isSelected
            && lhs.viewModel === rhs.viewModel
            && lhs.coordinator === rhs.coordinator
    }

    @ViewBuilder
    var body: some View {
        switch section {
        case .recommend:
            RecommendedListView(viewModel: viewModel, coordinator: coordinator, isSelected: isSelected)
        case .popular:
            PopularListView(viewModel: viewModel, coordinator: coordinator, isSelected: isSelected)
        case .ranking:
            RankingListView(viewModel: viewModel, coordinator: coordinator, isSelected: isSelected)
        case .anime:
            PGCListView(viewModel: viewModel, coordinator: coordinator, indexType: 1, isSelected: isSelected)
        case .movies:
            PGCListView(viewModel: viewModel, coordinator: coordinator, indexType: 2, isSelected: isSelected)
        }
    }
}

private struct HomeFeedRenderKey: Equatable {
    let contentRevision: UInt64
    let placeholderCount: Int
    let isActive: Bool
    let isHomeTabSelected: Bool
    let scrollToTopTick: Int
    let layoutRaw: String
    let coverPresentation: CoverPresentation
}

private struct EquatableHomeFeedHost<Content: View>: View, Equatable {
    let key: HomeFeedRenderKey
    @ViewBuilder let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }

    var body: some View {
        content()
    }
}

enum HomeFeedPlaceholder {
    static let count = 12
}

@MainActor
private final class RecommendedTabCache {
    struct Snapshot {
        let sections: [HomeFeedSectionData]
        let hasContent: Bool
        let revision: UInt64
        let feedback: HomeFeedFeedback
    }

    private var hasSynced = false
    var snapshot = Snapshot(
        sections: [], hasContent: false, revision: 0, feedback: HomeFeedFeedback()
    )

    func sync(from viewModel: HomeViewModel) -> Snapshot {
        let feed = viewModel.recommendationFeed
        let feedback = viewModel.feedback(for: .recommended)
        let rev = viewModel.recommendedRevision
        if hasSynced, rev == snapshot.revision {
            snapshot = Snapshot(
                sections: snapshot.sections,
                hasContent: snapshot.hasContent,
                revision: rev,
                feedback: feedback
            )
            return snapshot
        }
        hasSynced = true
        let sections: [HomeFeedSectionData] = feed.generations.compactMap { gen in
            guard !gen.items.isEmpty else { return nil }
            let mapped = gen.items.map { item in
                HomeFeedItemData(
                    id: HomeFeedItemIdentifier(item.id),
                    title: item.title,
                    sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
                    duration: item.duration ?? 0,
                    ownerName: item.owner?.name ?? "",
                    viewCount: item.stat?.view ?? 0,
                    routeTarget: .make(
                        bvid: item.bvid,
                        aid: nil,
                        title: item.title,
                        coverURL: item.pic,
                        mobileCoverURL: item.mobileCoverURL,
                        ownerName: item.owner?.name ?? "",
                        durationSeconds: item.duration ?? 0,
                        aspectRatioHint: item.aspectRatioHint
                    )
                )
            }
            return HomeFeedSectionData(id: gen.id, items: mapped)
        }
        snapshot = Snapshot(
            sections: sections,
            hasContent: !feed.items.isEmpty,
            revision: rev,
            feedback: feedback
        )
        return snapshot
    }
}

private struct RecommendedListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var cache = RecommendedTabCache()
    @AppStorage(HomeLayoutMode.storageKey) private var layoutRaw = HomeLayoutMode.grid.rawValue

    var body: some View {
        let snap = isSelected ? cache.sync(from: viewModel) : cache.snapshot
        let hasContent = snap.hasContent
        let title = String(localized: "Recommend")
        let placeholderCount = snap.feedback.showsPlaceholder(hasContent: hasContent)
            ? HomeFeedPlaceholder.count : 0
        let renderKey = HomeFeedRenderKey(
            contentRevision: snap.revision,
            placeholderCount: placeholderCount,
            isActive: isSelected,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick,
            layoutRaw: layoutRaw,
            coverPresentation: CoverPresentationStore.shared.presentation
        )

        HomeFeedSurfaceContainer(
            feedback: snap.feedback,
            hasContent: hasContent,
            isSelected: isSelected,
            title: title,
            onRetry: { failure in Task { await viewModel.retry(failure) } },
            content: {
                EquatableHomeFeedHost(key: renderKey) {
                    HomeFeedCollectionView(
                        preconvertedSections: snap.sections,
                        contentRevision: snap.revision,
                        placeholderCount: placeholderCount,
                        placeholderLabel: String(format: String(localized: "Loading %@"), title),
                        heroBadge: title,
                        isActive: renderKey.isActive,
                        isHomeTabSelected: renderKey.isHomeTabSelected,
                        scrollToTopTick: renderKey.scrollToTopTick,
                        onRefresh: {
                            let result = await viewModel.refresh()
                            guard case .published = result else { return false }
                            return true
                        },
                        onLastAppear: {
                            Task { await viewModel.loadRecommended() }
                        },
                        onSelectVideo: { target in
                            coordinator.navigateToVideo(target)
                        }
                    )
                }
            }
        )
        .task {
            FeedPerformanceSignposts.screenAdmission(.home)
            await viewModel.loadInitialRecommendedIfNeeded()
        }
    }
}

@MainActor
private final class PopularTabCache {
    struct Snapshot {
        let sections: [HomeFeedSectionData]
        let hasContent: Bool
        let revision: UInt64
        let feedback: HomeFeedFeedback
    }

    private var hasSynced = false
    var snapshot = Snapshot(sections: [], hasContent: false, revision: 0, feedback: HomeFeedFeedback())

    func sync(from viewModel: HomeViewModel) -> Snapshot {
        let items = viewModel.popularItems
        let feedback = viewModel.feedback(for: .popular)
        let rev = viewModel.popularRevision
        if hasSynced, rev == snapshot.revision {
            snapshot = Snapshot(
                sections: snapshot.sections,
                hasContent: snapshot.hasContent,
                revision: rev,
                feedback: feedback
            )
            return snapshot
        }
        hasSynced = true
        let sections: [HomeFeedSectionData]
        if items.isEmpty {
            sections = []
        } else {
            let mapped = items.map { item in
                HomeFeedItemData(
                    id: HomeFeedItemIdentifier(item.id),
                    title: item.title,
                    sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
                    duration: item.duration,
                    ownerName: item.owner.name,
                    viewCount: item.stat.view,
                    routeTarget: .make(
                        bvid: item.bvid,
                        aid: nil,
                        title: item.title,
                        coverURL: item.pic,
                        mobileCoverURL: item.mobileCoverURL,
                        ownerName: item.owner.name,
                        durationSeconds: item.duration,
                        isPortraitHint: item.dimension?.isPortrait,
                        aspectRatioHint: item.dimension?.effectiveAspectRatio
                    )
                )
            }
            sections = [HomeFeedSectionData(id: 0, items: mapped)]
        }
        snapshot = Snapshot(sections: sections, hasContent: !items.isEmpty, revision: rev, feedback: feedback)
        return snapshot
    }
}

private enum PopularSubTab: String, CaseIterable, Identifiable {
    case all
    case weekly
    case classics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All Popular")
        case .weekly: String(localized: "Weekly Must-Watch")
        case .classics: String(localized: "Must-Watch Classics")
        }
    }
}

private enum AnimeSubTab: String, CaseIterable, Identifiable {
    case catalog
    case schedule

    var id: String { rawValue }

    var title: String {
        switch self {
        case .catalog: String(localized: "Catalog")
        case .schedule: String(localized: "Broadcast Schedule")
        }
    }
}

private struct HomeSubTabPillBar<Tab: Hashable & Identifiable>: View {
    let tabs: [Tab]
    let selection: Tab
    let title: (Tab) -> String
    let onSelect: (Tab) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.s) {
                ForEach(tabs) { tab in
                    pillButton(tab)
                }
            }
            .padding(.horizontal, AppSpacing.m)
            .padding(.vertical, 6)
        }
    }

    private func pillButton(_ tab: Tab) -> some View {
        let active = tab == selection
        let tint = AccentStore.shared.semanticAccent
        return Button {
            onSelect(tab)
        } label: {
            Text(title(tab))
                .font(.subheadline.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    active ? AccentStore.shared.badgeFill : AppFill.inset,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        AppStroke.chipBorder(isSelected: active, tint: tint, colorScheme: colorScheme),
                        lineWidth: AppStroke.hairlineWidth
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor
private final class CuratedTabCache {
    struct Snapshot {
        let sections: [HomeFeedSectionData]
        let hasContent: Bool
        let revision: UInt64
        let feedback: HomeFeedFeedback
    }

    private var hasSynced = false
    var snapshot = Snapshot(sections: [], hasContent: false, revision: 0, feedback: HomeFeedFeedback())

    func sync(
        items: [CuratedVideoItem],
        revision: UInt64,
        feedback: HomeFeedFeedback
    ) -> Snapshot {
        if hasSynced, revision == snapshot.revision {
            snapshot = Snapshot(
                sections: snapshot.sections,
                hasContent: snapshot.hasContent,
                revision: revision,
                feedback: feedback
            )
            return snapshot
        }
        hasSynced = true
        let sections: [HomeFeedSectionData]
        if items.isEmpty {
            sections = []
        } else {
            let mapped = items.map { item in
                HomeFeedItemData(
                    id: HomeFeedItemIdentifier(item.id),
                    title: item.title,
                    sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
                    duration: item.duration,
                    ownerName: item.owner.name,
                    viewCount: item.stat.view,
                    routeTarget: .make(
                        bvid: item.bvid,
                        aid: item.aid,
                        title: item.title,
                        coverURL: item.pic,
                        mobileCoverURL: item.mobileCoverURL,
                        ownerName: item.owner.name,
                        durationSeconds: item.duration,
                        isPortraitHint: item.dimension?.isPortrait,
                        aspectRatioHint: item.dimension?.effectiveAspectRatio
                    ),
                    ownerMid: item.owner.mid,
                    ownerFace: item.owner.face,
                    editorialNote: item.rcmdReason,
                    achievementBadge: item.achievement
                )
            }
            sections = [HomeFeedSectionData(id: 0, items: mapped)]
        }
        snapshot = Snapshot(sections: sections, hasContent: !items.isEmpty, revision: revision, feedback: feedback)
        return snapshot
    }
}

private struct CuratedPlayAllButton: View {
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            buttonLabel
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var buttonLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.caption2.weight(.semibold))
            Text("Play All")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(AccentStore.shared.badgeFill, in: Capsule())
    }
}

private func makeCuratedPlaylistEntries(from items: [CuratedVideoItem]) -> [PlaylistQueueEntry] {
    items.compactMap { item in
        guard let target = VideoRouteTarget.make(
            bvid: item.bvid,
            aid: item.aid,
            title: item.title,
            coverURL: item.pic,
            mobileCoverURL: item.mobileCoverURL,
            ownerName: item.owner.name,
            durationSeconds: item.duration,
            isPortraitHint: item.dimension?.isPortrait,
            aspectRatioHint: item.dimension?.effectiveAspectRatio
        ) else { return nil }
        return PlaylistQueueEntry(
            aid: item.aid,
            bvid: item.bvid,
            cid: nil,
            title: item.title,
            artist: item.owner.name,
            coverURL: item.pic.isEmpty ? nil : item.pic,
            duration: item.duration > 0 ? TimeInterval(item.duration) : nil,
            isPortraitHint: item.dimension?.isPortrait,
            routeTarget: target,
            aspectRatioHint: item.dimension?.effectiveAspectRatio
        )
    }
}

private struct PopularListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var selectedSubTab: PopularSubTab = .all
    @State private var visitedSubTabs: [PopularSubTab] = [.all]
    @State private var cache = PopularTabCache()
    @AppStorage(HomeLayoutMode.storageKey) private var layoutRaw = HomeLayoutMode.grid.rawValue

    var body: some View {
        VStack(spacing: 0) {
            HomeSubTabPillBar(
                tabs: Array(PopularSubTab.allCases),
                selection: selectedSubTab,
                title: \.title,
                onSelect: selectSubTab
            )
            subTabContent
        }
    }

    private func selectSubTab(_ newTab: PopularSubTab) {
        if !visitedSubTabs.contains(newTab) {
            visitedSubTabs.append(newTab)
        }
        selectedSubTab = newTab
    }

    private var subTabContent: some View {
        ZStack {
            ForEach(PopularSubTab.allCases) { tab in
                if visitedSubTabs.contains(tab) {
                    let isTabVisible = selectedSubTab == tab
                    popularSubTabView(tab, isTabSelected: isSelected && isTabVisible)
                        .opacity(isTabVisible ? 1 : 0)
                        .allowsHitTesting(isTabVisible)
                        .accessibilityHidden(!isTabVisible)
                        .zIndex(isTabVisible ? 1 : 0)
                }
            }
        }
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private func popularSubTabView(_ tab: PopularSubTab, isTabSelected: Bool) -> some View {
        switch tab {
        case .all:
            allPopularFeed
        case .weekly:
            WeeklySeriesListView(
                viewModel: viewModel,
                coordinator: coordinator,
                isSelected: isTabSelected
            )
        case .classics:
            MustWatchClassicsListView(
                viewModel: viewModel,
                coordinator: coordinator,
                isSelected: isTabSelected
            )
        }
    }

    private var allPopularFeed: some View {
        let isTabSelected = isSelected && selectedSubTab == .all
        let snap = isTabSelected ? cache.sync(from: viewModel) : cache.snapshot
        let hasContent = snap.hasContent
        let title = String(localized: "Popular")
        let placeholderCount = snap.feedback.showsPlaceholder(hasContent: hasContent)
            ? HomeFeedPlaceholder.count : 0
        let renderKey = HomeFeedRenderKey(
            contentRevision: snap.revision,
            placeholderCount: placeholderCount,
            isActive: isTabSelected,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick,
            layoutRaw: layoutRaw,
            coverPresentation: CoverPresentationStore.shared.presentation
        )

        return HomeFeedSurfaceContainer(
            feedback: snap.feedback,
            hasContent: hasContent,
            isSelected: isTabSelected,
            title: title,
            onRetry: { failure in Task { await viewModel.retry(failure) } },
            content: {
                EquatableHomeFeedHost(key: renderKey) {
                    HomeFeedCollectionView(
                        preconvertedSections: snap.sections,
                        contentRevision: snap.revision,
                        placeholderCount: placeholderCount,
                        placeholderLabel: String(format: String(localized: "Loading %@"), title),
                        heroBadge: title,
                        isActive: renderKey.isActive,
                        isHomeTabSelected: renderKey.isHomeTabSelected,
                        scrollToTopTick: renderKey.scrollToTopTick,
                        onRefresh: {
                            await viewModel.refreshPopular()
                        },
                        onLastAppear: {
                            Task { await viewModel.loadPopular() }
                        },
                        onSelectVideo: { target in
                            coordinator.navigateToVideo(target)
                        }
                    )
                }
            }
        )
        .task {
            FeedPerformanceSignposts.screenAdmission(.home)
            if viewModel.popularItems.isEmpty {
                await viewModel.loadPopular()
            }
        }
    }
}

private struct WeeklySeriesListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var cache = CuratedTabCache()
    @AppStorage(HomeLayoutMode.storageKey) private var layoutRaw = HomeLayoutMode.grid.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var selectedIssue: PopularSeriesIssue? {
        if let number = viewModel.selectedWeeklyIssueNumber {
            return viewModel.weeklyIssues.first(where: { $0.number == number })
        }
        return viewModel.weeklyIssues.first
    }

    private var issueTitleText: String {
        if let issue = selectedIssue {
            return issue.formattedDisplayTitle
        }
        if let number = viewModel.weeklyConfig?.number {
            return PopularSeriesIssue.localizedIssueNumber(number)
        }
        return String(localized: "Weekly Must-Watch")
    }

    private var calloutText: String? {
        let subject = viewModel.weeklyConfig?.subject?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? selectedIssue?.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let reminder = viewModel.weeklyReminder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [subject, reminder].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        VStack(spacing: 0) {
            if !viewModel.weeklyIssues.isEmpty || calloutText != nil || !viewModel.weeklyItems.isEmpty {
                weeklyHeaderBar
            }
            weeklyFeedBody
        }
        .task {
            if viewModel.weeklyItems.isEmpty && !viewModel.feedback(for: .weeklySeries).hasSucceeded {
                await viewModel.loadWeeklySeries()
            }
        }
    }

    private var weeklyHeaderBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: AppSpacing.s) {
                if !viewModel.weeklyIssues.isEmpty || viewModel.weeklyConfig?.number != nil {
                    issuePickerMenu
                }
                Spacer(minLength: 0)
                if !viewModel.weeklyItems.isEmpty {
                    CuratedPlayAllButton(accessibilityIdentifier: "weeklySeries.playAll") {
                        playAllWeekly()
                    }
                }
            }
            if let callout = calloutText {
                Text(callout)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
        .background(AppFill.card)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func playAllWeekly() {
        let entries = makeCuratedPlaylistEntries(from: viewModel.weeklyItems)
        guard !entries.isEmpty else { return }
        _ = PlaylistQueueLauncher.shared.launch(
            playlistName: issueTitleText,
            entries: entries,
            coordinator: coordinator
        )
    }

    private var issuePickerMenu: some View {
        Menu {
            ForEach(viewModel.weeklyIssues) { issue in
                Button {
                    Task { await viewModel.selectWeeklyIssue(number: issue.number) }
                } label: {
                    issueMenuItemLabel(issue)
                }
            }
        } label: {
            issuePickerLabel
        }
    }

    private func issueMenuItemLabel(_ issue: PopularSeriesIssue) -> some View {
        let base = issue.formattedDisplayTitle
        let subject = issue.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = subject.isEmpty ? base : "\(base) • \(subject)"
        return Group {
            if issue.number == viewModel.selectedWeeklyIssueNumber {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var issuePickerLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "flame.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AccentStore.shared.semanticAccent)
            Text(issueTitleText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(AppFill.inset, in: Capsule())
        .overlay(
            Capsule().strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        )
    }

    private var weeklyFeedBody: some View {
        let snap = isSelected
            ? cache.sync(
                items: viewModel.weeklyItems,
                revision: viewModel.weeklyRevision,
                feedback: viewModel.feedback(for: .weeklySeries)
            )
            : cache.snapshot
        let title = String(localized: "Weekly Must-Watch")
        let placeholderCount = snap.feedback.showsPlaceholder(hasContent: snap.hasContent) ? 7 : 0
        let renderKey = HomeFeedRenderKey(
            contentRevision: snap.revision,
            placeholderCount: placeholderCount,
            isActive: isSelected,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick,
            layoutRaw: layoutRaw,
            coverPresentation: CoverPresentationStore.shared.presentation
        )

        return HomeFeedSurfaceContainer(
            feedback: snap.feedback,
            hasContent: snap.hasContent,
            isSelected: isSelected,
            title: title,
            onRetry: { failure in Task { await viewModel.retry(failure) } },
            content: {
                EquatableHomeFeedHost(key: renderKey) {
                    HomeFeedCollectionView(
                        preconvertedSections: snap.sections,
                        contentRevision: snap.revision,
                        placeholderCount: placeholderCount,
                        placeholderLabel: String(format: String(localized: "Loading %@"), title),
                        heroBadge: title,
                        isActive: renderKey.isActive,
                        isHomeTabSelected: renderKey.isHomeTabSelected,
                        scrollToTopTick: renderKey.scrollToTopTick,
                        onRefresh: {
                            await viewModel.loadWeeklySeries(
                                number: nil,
                                forceRefresh: true
                            )
                        },
                        onLastAppear: {},
                        onSelectVideo: { target in
                            coordinator.navigateToVideo(target)
                        }
                    )
                }
            }
        )
    }
}

private struct MustWatchClassicsListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var cache = CuratedTabCache()
    @AppStorage(HomeLayoutMode.storageKey) private var layoutRaw = HomeLayoutMode.grid.rawValue

    private var cleanedExplain: String? {
        guard let explain = viewModel.classicsExplain?.trimmingCharacters(in: .whitespacesAndNewlines),
              !explain.isEmpty else {
            return nil
        }
        return explain
    }

    var body: some View {
        VStack(spacing: 0) {
            if cleanedExplain != nil || !viewModel.classicsItems.isEmpty {
                classicsCalloutHeader
            }
            classicsFeedBody
        }
        .task {
            if viewModel.classicsItems.isEmpty && !viewModel.feedback(for: .mustWatchClassics).hasSucceeded {
                await viewModel.loadMustWatchClassics()
            }
        }
    }

    private var classicsCalloutHeader: some View {
        HStack(alignment: .center, spacing: AppSpacing.s) {
            Image(systemName: "trophy.fill")
                .font(.subheadline)
                .foregroundStyle(AccentStore.shared.semanticAccent)
            Text(cleanedExplain ?? String(localized: "Must-Watch Classics"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !viewModel.classicsItems.isEmpty {
                CuratedPlayAllButton(accessibilityIdentifier: "mustWatchClassics.playAll") {
                    playAllClassics()
                }
            }
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
        .background(AppFill.card)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func playAllClassics() {
        let entries = makeCuratedPlaylistEntries(from: viewModel.classicsItems)
        guard !entries.isEmpty else { return }
        let rawTitle = viewModel.classicsTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlistName = (rawTitle?.isEmpty == false) ? rawTitle! : String(localized: "Must-Watch Classics")
        _ = PlaylistQueueLauncher.shared.launch(
            playlistName: playlistName,
            entries: entries,
            coordinator: coordinator
        )
    }

    private var classicsFeedBody: some View {
        let snap = isSelected
            ? cache.sync(
                items: viewModel.classicsItems,
                revision: viewModel.classicsRevision,
                feedback: viewModel.feedback(for: .mustWatchClassics)
            )
            : cache.snapshot
        let title = String(localized: "Must-Watch Classics")
        let placeholderCount = snap.feedback.showsPlaceholder(hasContent: snap.hasContent) ? 7 : 0
        let renderKey = HomeFeedRenderKey(
            contentRevision: snap.revision,
            placeholderCount: placeholderCount,
            isActive: isSelected,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick,
            layoutRaw: layoutRaw,
            coverPresentation: CoverPresentationStore.shared.presentation
        )

        return HomeFeedSurfaceContainer(
            feedback: snap.feedback,
            hasContent: snap.hasContent,
            isSelected: isSelected,
            title: title,
            onRetry: { failure in Task { await viewModel.retry(failure) } },
            content: {
                EquatableHomeFeedHost(key: renderKey) {
                    HomeFeedCollectionView(
                        preconvertedSections: snap.sections,
                        contentRevision: snap.revision,
                        placeholderCount: placeholderCount,
                        placeholderLabel: String(format: String(localized: "Loading %@"), title),
                        heroBadge: title,
                        isActive: renderKey.isActive,
                        isHomeTabSelected: renderKey.isHomeTabSelected,
                        scrollToTopTick: renderKey.scrollToTopTick,
                        onRefresh: {
                            await viewModel.loadMustWatchClassics(forceRefresh: true)
                        },
                        onLastAppear: {},
                        onSelectVideo: { target in
                            coordinator.navigateToVideo(target)
                        }
                    )
                }
            }
        )
    }
}

private struct HomeFeedSurfaceContainer<Content: View>: View {
    let feedback: HomeFeedFeedback
    let hasContent: Bool
    let isSelected: Bool
    let title: String
    var secondaryFailure: (title: String, failure: HomeFeedFailure)? = nil
    let onRetry: (HomeFeedFailure) -> Void
    @ViewBuilder var content: () -> Content

    @State private var dismissedReceipts: Set<UUID> = []

    var body: some View {
        let showsEmptyFeedback = !hasContent && (feedback.failure != nil || feedback.hasSucceeded)
        let activeAlertFailure: (title: String, failure: HomeFeedFailure)? = {
            guard isSelected, !showsEmptyFeedback else { return nil }
            if hasContent, let failure = feedback.failure, !dismissedReceipts.contains(failure.receipt) {
                return (title, failure)
            }
            if let secondary = secondaryFailure, !dismissedReceipts.contains(secondary.failure.receipt) {
                return secondary
            }
            return nil
        }()

        ZStack {
            content()
                .opacity(showsEmptyFeedback ? 0 : 1)
                .allowsHitTesting(!showsEmptyFeedback)
                .accessibilityHidden(showsEmptyFeedback)
            if showsEmptyFeedback {
                HomeFeedFeedbackView(
                    feedback: feedback,
                    hasContent: false,
                    title: title,
                    emptyTitle: String(localized: "No Videos"),
                    showsLoadingIndicator: false,
                    retry: onRetry
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert(
            "Load Failed",
            isPresented: Binding(
                get: { activeAlertFailure != nil },
                set: { isPresented in
                    if !isPresented, let alert = activeAlertFailure {
                        dismissedReceipts.insert(alert.failure.receipt)
                    }
                }
            ),
            presenting: activeAlertFailure
        ) { alert in
            Button("Retry") {
                dismissedReceipts.insert(alert.failure.receipt)
                onRetry(alert.failure)
            }
            Button("Dismiss", role: .cancel) {
                dismissedReceipts.insert(alert.failure.receipt)
            }
        } message: { alert in
            Text(verbatim: "\(alert.title)\n\(alert.failure.message)")
        }
    }
}

@MainActor
private final class RankingTabCache {
    struct Snapshot {
        let sections: [HomeFeedSectionData]
        let hasContent: Bool
        let revision: UInt64
        let feedback: HomeFeedFeedback
    }

    private var hasSynced = false
    var snapshot = Snapshot(sections: [], hasContent: false, revision: 0, feedback: HomeFeedFeedback())

    func sync(from viewModel: HomeViewModel) -> Snapshot {
        let rawItems = viewModel.rankingItems
        let feedback = viewModel.feedback(for: .ranking)
        let rev = viewModel.rankingRevision
        if hasSynced, rev == snapshot.revision {
            snapshot = Snapshot(
                sections: snapshot.sections,
                hasContent: snapshot.hasContent,
                revision: rev,
                feedback: feedback
            )
            return snapshot
        }
        hasSynced = true
        let sections: [HomeFeedSectionData]
        if rawItems.isEmpty {
            sections = []
        } else {
            let mapped = rawItems.enumerated().map { offset, item in
                HomeFeedItemData(
                    id: HomeFeedItemIdentifier(item.id),
                    title: item.title,
                    sources: VideoCoverSources(widescreen: item.pic, fourByThree: item.mobileCoverURL),
                    duration: item.duration ?? 0,
                    ownerName: item.owner?.name ?? "",
                    viewCount: item.stat?.view ?? 0,
                    rank: offset + 1,
                    routeTarget: .make(
                        bvid: item.bvid,
                        aid: item.aid,
                        title: item.title,
                        coverURL: item.pic,
                        mobileCoverURL: item.mobileCoverURL,
                        ownerName: item.owner?.name ?? "",
                        durationSeconds: item.duration ?? 0,
                        isPortraitHint: item.dimension?.isPortrait,
                        aspectRatioHint: item.dimension?.effectiveAspectRatio
                    )
                )
            }
            sections = [HomeFeedSectionData(id: 0, items: mapped)]
        }
        snapshot = Snapshot(sections: sections, hasContent: !rawItems.isEmpty, revision: rev, feedback: feedback)
        return snapshot
    }
}

private struct RankingListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var cache = RankingTabCache()
    @State private var partitionPickCount = 0
    @AppMotion private var motion

    var body: some View {
        let snap = isSelected ? cache.sync(from: viewModel) : cache.snapshot
        let hasContent = snap.hasContent
        let title = String(localized: "Ranking")
        let placeholderCount = snap.feedback.showsPlaceholder(hasContent: hasContent) ? 7 : 0
        let renderKey = HomeFeedRenderKey(
            contentRevision: snap.revision,
            placeholderCount: placeholderCount,
            isActive: isSelected,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick,
            layoutRaw: HomeLayoutMode.list.rawValue,
            coverPresentation: CoverPresentationStore.shared.presentation
        )

        VStack(spacing: 0) {
            UnifiedSingleRowFilterBar(
                scrollTargetID: AnyHashable(viewModel.selectedRankingPartition),
                selectionHapticTrigger: partitionPickCount
            ) {
                ForEach(HomeRankingPartition.allCases) { partition in
                    let isPicked = viewModel.selectedRankingPartition == partition
                    Button {
                        guard !isPicked else { return }
                        partitionPickCount &+= 1
                        Task { await viewModel.selectRankingPartition(partition) }
                    } label: {
                        UnifiedFilterChipLabel(
                            title: partition.label,
                            isSelected: isPicked
                        )
                    }
                    .buttonStyle(.appControl)
                    .id(AnyHashable(partition))
                }
            }

            HomeFeedSurfaceContainer(
                feedback: snap.feedback,
                hasContent: hasContent,
                isSelected: isSelected,
                title: title,
                onRetry: { failure in Task { await viewModel.retry(failure) } },
                content: {
                    EquatableHomeFeedHost(key: renderKey) {
                        HomeFeedCollectionView(
                            preconvertedSections: snap.sections,
                            contentRevision: snap.revision,
                            fixedLayoutMode: .list,
                            placeholderCount: placeholderCount,
                            placeholderLabel: String(format: String(localized: "Loading %@"), title),
                            heroBadge: viewModel.selectedRankingPartition.label,
                            isActive: renderKey.isActive,
                            isHomeTabSelected: renderKey.isHomeTabSelected,
                            scrollToTopTick: renderKey.scrollToTopTick,
                            onRefresh: {
                                await viewModel.loadRanking()
                            },
                            onLastAppear: {},
                            onSelectVideo: { target in
                                coordinator.navigateToVideo(target)
                            }
                        )
                    }
                }
            )
        }
        .task {
            FeedPerformanceSignposts.screenAdmission(.home)
            if viewModel.rankingItems.isEmpty {
                await viewModel.loadRanking()
            }
        }
    }
}

private struct PGCFeedRenderKey: Equatable {
    let followedRevision: UInt64
    let itemsRevision: UInt64
    let placeholderCount: Int
    let isActive: Bool
    let isHomeTabSelected: Bool
    let scrollToTopTick: Int
}

private struct EquatablePGCFeedHost<Content: View>: View, Equatable {
    let key: PGCFeedRenderKey
    @ViewBuilder let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }

    var body: some View {
        content()
    }
}

@MainActor
private final class PGCTabCache {
    struct Snapshot {
        let followedItems: [PGCFollowedPosterData]
        let followedRevision: UInt64
        let items: [PGCPosterItemData]
        let itemsRevision: UInt64
        let followedFeedback: HomeFeedFeedback
        let pgcFeedback: HomeFeedFeedback
        let canLoadFollowed: Bool
    }

    private var hasSynced = false
    var snapshot = Snapshot(
        followedItems: [],
        followedRevision: 0,
        items: [],
        itemsRevision: 0,
        followedFeedback: HomeFeedFeedback(),
        pgcFeedback: HomeFeedFeedback(),
        canLoadFollowed: false
    )

    func sync(
        rawFollowed: [BangumiFollowResult.FollowedBangumi],
        followedRevision: UInt64,
        rawItems: [PGCIndexResult.PGCItem],
        itemsRevision: UInt64,
        followedFeedback: HomeFeedFeedback,
        pgcFeedback: HomeFeedFeedback,
        canLoadFollowed: Bool
    ) -> Snapshot {
        let mappedFollowed: [PGCFollowedPosterData]
        if hasSynced, followedRevision == snapshot.followedRevision {
            mappedFollowed = snapshot.followedItems
        } else {
            mappedFollowed = rawFollowed.map {
                PGCFollowedPosterData(
                    id: $0.seasonId,
                    title: $0.title ?? "",
                    cover: $0.cover ?? "",
                    meta: $0.progressText ?? $0.newEpShow ?? " "
                )
            }
        }
        let mappedItems: [PGCPosterItemData]
        if hasSynced, itemsRevision == snapshot.itemsRevision {
            mappedItems = snapshot.items
        } else {
            mappedItems = rawItems.map {
                PGCPosterItemData(
                    id: $0.seasonId,
                    title: $0.title,
                    cover: $0.cover,
                    badge: $0.badge,
                    meta: $0.indexShow ?? $0.order
                )
            }
        }
        hasSynced = true
        snapshot = Snapshot(
            followedItems: mappedFollowed,
            followedRevision: followedRevision,
            items: mappedItems,
            itemsRevision: itemsRevision,
            followedFeedback: followedFeedback,
            pgcFeedback: pgcFeedback,
            canLoadFollowed: canLoadFollowed
        )
        return snapshot
    }
}

private struct PGCListView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let indexType: Int
    let isSelected: Bool

    @State private var cache = PGCTabCache()
    @State private var animeSubTab: AnimeSubTab = .catalog
    @State private var visitedAnimeSubTabs: [AnimeSubTab] = [.catalog]
    @State private var filterScrollToTopTick = 0

    private var showsScheduleSubBar: Bool { indexType == 1 }

    private var items: [PGCIndexResult.PGCItem] {
        indexType == 1 ? viewModel.animeItems : viewModel.movieItems
    }

    private var followed: [BangumiFollowResult.FollowedBangumi] {
        indexType == 1 ? viewModel.followedAnime : viewModel.followedShows
    }

    private var itemsRevision: UInt64 {
        indexType == 1 ? viewModel.animeRevision : viewModel.movieRevision
    }

    private var followedRevision: UInt64 {
        indexType == 1 ? viewModel.followedAnimeRevision : viewModel.followedShowsRevision
    }

    private var canLoadFollowed: Bool {
        guard let midString = AuthManager.shared.dedeUserID else { return false }
        return Int(midString) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsScheduleSubBar {
                HomeSubTabPillBar(
                    tabs: Array(AnimeSubTab.allCases),
                    selection: animeSubTab,
                    title: \.title,
                    onSelect: selectAnimeSubTab
                )
            }
            if showsScheduleSubBar {
                animeSubTabContent
            } else {
                pgcCatalogFeed
            }
        }
        .task {
            FeedPerformanceSignposts.screenAdmission(.home)
            async let conditionsLoad: Void = viewModel.loadPGCConditions(indexType: indexType)
            if canLoadFollowed, followed.isEmpty, !viewModel.feedback(for: .followed(indexType)).hasSucceeded {
                await viewModel.loadFollowedBangumi(indexType: indexType)
            }
            if items.isEmpty, !viewModel.feedback(for: .pgc(indexType)).hasSucceeded {
                await viewModel.loadPGC(indexType: indexType)
            }
            await conditionsLoad
        }
    }

    private func selectAnimeSubTab(_ newTab: AnimeSubTab) {
        if !visitedAnimeSubTabs.contains(newTab) {
            visitedAnimeSubTabs.append(newTab)
        }
        animeSubTab = newTab
    }

    private var animeSubTabContent: some View {
        ZStack {
            if visitedAnimeSubTabs.contains(.catalog) {
                let isVisible = animeSubTab == .catalog
                pgcCatalogFeed
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    .zIndex(isVisible ? 1 : 0)
            }
            if visitedAnimeSubTabs.contains(.schedule) {
                let isVisible = animeSubTab == .schedule
                BangumiScheduleView(
                    viewModel: viewModel,
                    coordinator: coordinator,
                    isSelected: isSelected && isVisible
                )
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isVisible)
                .accessibilityHidden(!isVisible)
                .zIndex(isVisible ? 1 : 0)
            }
        }
        .transaction { $0.animation = nil }
    }

    private var pgcCatalogFeed: some View {
        let followedTitle = indexType == 1 ? String(localized: "My Anime") : String(localized: "My Shows")
        let pgcTitle = indexType == 1 ? String(localized: "Anime") : String(localized: "Movies")
        let catalogActive = isSelected && (!showsScheduleSubBar || animeSubTab == .catalog)
        let snap = catalogActive
            ? cache.sync(
                rawFollowed: followed,
                followedRevision: followedRevision,
                rawItems: items,
                itemsRevision: itemsRevision,
                followedFeedback: viewModel.feedback(for: .followed(indexType)),
                pgcFeedback: viewModel.feedback(for: .pgc(indexType)),
                canLoadFollowed: canLoadFollowed
            )
            : cache.snapshot
        let hasItems = !snap.items.isEmpty
        let placeholderCount = snap.pgcFeedback.showsPlaceholder(hasContent: hasItems) ? 6 : 0
        let condition = viewModel.pgcCondition(for: indexType)
        let filterSelection = viewModel.pgcFilterSelection(for: indexType)
        let renderKey = PGCFeedRenderKey(
            followedRevision: snap.followedRevision,
            itemsRevision: snap.itemsRevision,
            placeholderCount: placeholderCount,
            isActive: catalogActive,
            isHomeTabSelected: coordinator.selectedTab == .home,
            scrollToTopTick: coordinator.scrollToTopTick &+ filterScrollToTopTick
        )

        return VStack(spacing: 0) {
            if let condition, condition.hasOptions {
                PGCIndexFilterBar(
                    condition: condition,
                    selection: filterSelection,
                    onSelectionChange: { nextSelection in
                        guard nextSelection != filterSelection else { return }
                        filterScrollToTopTick &+= 1
                        Task {
                            await viewModel.updatePGCFilterSelection(nextSelection, for: indexType)
                        }
                    }
                )
            } else {
                UnifiedSingleRowFilterBar {
                    UnifiedFilterChipLabel(
                        title: String(localized: "Sort"),
                        showsChevron: true,
                        isSelected: false
                    )
                    .opacity(0.45)
                    UnifiedFilterChipLabel(
                        title: String(localized: "Filters"),
                        leadingSystemImage: "slider.horizontal.3",
                        isSelected: false
                    )
                    .opacity(0.45)
                }
                .allowsHitTesting(false)
            }
            HomeFeedSurfaceContainer(
                feedback: snap.pgcFeedback,
                hasContent: hasItems,
                isSelected: catalogActive,
                title: pgcTitle,
                secondaryFailure: snap.canLoadFollowed
                    ? snap.followedFeedback.failure.map { (title: followedTitle, failure: $0) }
                    : nil,
                onRetry: { failure in Task { await viewModel.retry(failure) } },
                content: {
                    EquatablePGCFeedHost(key: renderKey) {
                        PGCFeedCollectionView(
                            followedTitle: followedTitle,
                            followedItems: snap.followedItems,
                            followedRevision: snap.followedRevision,
                            items: snap.items,
                            itemsRevision: snap.itemsRevision,
                            placeholderCount: placeholderCount,
                            placeholderLabel: String(format: String(localized: "Loading %@"), pgcTitle),
                            isActive: renderKey.isActive,
                            isHomeTabSelected: renderKey.isHomeTabSelected,
                            scrollToTopTick: renderKey.scrollToTopTick,
                            onRefresh: {
                                async let rail: Void = viewModel.loadFollowedBangumi(indexType: indexType)
                                async let conditions: Void = viewModel.loadPGCConditions(indexType: indexType)
                                await viewModel.refreshPGC(indexType: indexType)
                                _ = await (rail, conditions)
                                return true
                            },
                            onLastAppear: {
                                Task { await viewModel.loadPGC(indexType: indexType) }
                            },
                            onSelectBangumi: { seasonID in
                                coordinator.navigate(to: .bangumiDetail(seasonID, zoom: .none))
                            }
                        )
                    }
                }
            )
        }
    }
}

private struct HomeFeedFeedbackView: View {
    let feedback: HomeFeedFeedback
    let hasContent: Bool
    let title: String
    let emptyTitle: String?
    var showsLoadingIndicator = true
    let retry: (HomeFeedFailure) -> Void

    var body: some View {
        if let failure = feedback.failure {
            ContentUnavailableView {
                Label("Load Failed", systemImage: "wifi.exclamationmark")
            } description: {
                Text(title)
                Text(failure.message)
            } actions: {
                retryButton(failure)
            }
        } else if !hasContent, feedback.isLoading, showsLoadingIndicator {
            VStack(spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ProgressView()
                    .accessibilityLabel(Text(String(format: String(localized: "Loading %@"), title)))
            }
            .frame(maxWidth: .infinity)
            .padding()
        } else if !hasContent, feedback.hasSucceeded, let emptyTitle {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: "rectangle.stack")
            } description: {
                Text(title)
            }
        }
    }

    private func retryButton(_ failure: HomeFeedFailure) -> some View {
        Button("Retry") { retry(failure) }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(Text(verbatim: "\(String(localized: "Retry")): \(title)"))
    }
}

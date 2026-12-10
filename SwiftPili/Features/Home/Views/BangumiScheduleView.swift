import SwiftUI

enum BangumiTimelineCategory: Int, CaseIterable, Identifiable, Sendable {
    case anime = 1
    case guochuang = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .anime: String(localized: "Anime")
        case .guochuang: String(localized: "Guochuang")
        }
    }
}

enum BangumiScheduleWindow {
    struct TimeGroup: Identifiable, Equatable, Sendable {
        let pubTime: String
        let episodes: [TimelineEpisode]

        var id: String { pubTime }
    }

    static func selectWeekDays(from days: [PGCTimelineDay]) -> [PGCTimelineDay] {
        let sorted = days.sorted { lhs, rhs in
            if lhs.dateTs != rhs.dateTs { return lhs.dateTs < rhs.dateTs }
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.dayOfWeek < rhs.dayOfWeek
        }
        var deduplicated: [PGCTimelineDay] = []
        var indexByKey: [String: Int] = [:]
        for day in sorted {
            let key = day.dateTs > 0 ? "ts:\(day.dateTs)" : "id:\(day.id)"
            if let existingIndex = indexByKey[key] {
                let existing = deduplicated[existingIndex]
                let prefersIncoming = (!existing.isTodayDay && day.isTodayDay)
                    || (existing.isTodayDay == day.isTodayDay && existing.episodes.isEmpty && !day.episodes.isEmpty)
                if prefersIncoming {
                    deduplicated[existingIndex] = day
                }
            } else {
                indexByKey[key] = deduplicated.count
                deduplicated.append(day)
            }
        }
        guard deduplicated.count > 7 else { return deduplicated }
        if let todayIndex = deduplicated.firstIndex(where: \.isTodayDay) {
            let weekdayOffset = max(0, min(6, deduplicated[todayIndex].dayOfWeek - 1))
            let preferredStart = todayIndex - weekdayOffset
            let clampedStart = max(0, min(deduplicated.count - 7, preferredStart))
            return Array(deduplicated[clampedStart..<(clampedStart + 7)])
        }
        return Array(deduplicated.prefix(7))
    }

    static func defaultSelectedDayID(in days: [PGCTimelineDay]) -> String? {
        days.first(where: \.isTodayDay)?.id ?? days.first?.id
    }

    static func groupByTime(_ episodes: [TimelineEpisode]) -> [TimeGroup] {
        let sorted = episodes.sorted { lhs, rhs in
            if lhs.pubTs != rhs.pubTs { return lhs.pubTs < rhs.pubTs }
            if lhs.pubTime != rhs.pubTime { return lhs.pubTime < rhs.pubTime }
            return lhs.seasonId < rhs.seasonId
        }
        var groups: [TimeGroup] = []
        var indexByTime: [String: Int] = [:]
        for episode in sorted {
            let key = episode.pubTime.isEmpty ? "--:--" : episode.pubTime
            if let index = indexByTime[key] {
                let updated = groups[index].episodes + [episode]
                groups[index] = TimeGroup(pubTime: key, episodes: updated)
            } else {
                indexByTime[key] = groups.count
                groups.append(TimeGroup(pubTime: key, episodes: [episode]))
            }
        }
        return groups
    }

    static func weekdayShortLabel(for dayOfWeek: Int) -> String {
        switch dayOfWeek {
        case 1: String(localized: "Mon")
        case 2: String(localized: "Tue")
        case 3: String(localized: "Wed")
        case 4: String(localized: "Thu")
        case 5: String(localized: "Fri")
        case 6: String(localized: "Sat")
        case 7: String(localized: "Sun")
        default: ""
        }
    }
}

@MainActor
private final class ScheduleFollowedIDsCache {
    var ids: Set<Int> = []

    func sync(from viewModel: HomeViewModel) -> Set<Int> {
        let current = viewModel.followedSeasonIDs
        ids = current
        return current
    }
}

struct BangumiScheduleView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var category: BangumiTimelineCategory = .anime
    @State private var daysByCategory: [BangumiTimelineCategory: [PGCTimelineDay]] = [:]
    @State private var selectedDayIDByCategory: [BangumiTimelineCategory: String] = [:]
    @State private var loadingCategories: Set<BangumiTimelineCategory> = []
    @State private var errorsByCategory: [BangumiTimelineCategory: String] = [:]
    @State private var followedCache = ScheduleFollowedIDsCache()
    @Environment(\.colorScheme) private var colorScheme

    private var visibleDays: [PGCTimelineDay] {
        BangumiScheduleWindow.selectWeekDays(from: daysByCategory[category] ?? [])
    }

    private var selectedDay: PGCTimelineDay? {
        if let id = selectedDayIDByCategory[category],
           let matched = visibleDays.first(where: { $0.id == id }) {
            return matched
        }
        return visibleDays.first(where: \.isTodayDay) ?? visibleDays.first
    }

    private var isLoadingCurrent: Bool {
        loadingCategories.contains(category) && visibleDays.isEmpty
    }

    private var currentError: String? {
        errorsByCategory[category]
    }

    var body: some View {
        VStack(spacing: 0) {
            headerControls
            Divider()
            scheduleBody
        }
        .task(id: category) {
            async let timeline: Void = loadTimeline(for: category, force: false)
            async let followed: Void = viewModel.loadAllFollowedSeasonIDs(indexType: 1, forceRefresh: false)
            _ = await (timeline, followed)
        }
    }

    private var headerControls: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            categoryBar
            if !visibleDays.isEmpty {
                weekdayStrip(visibleDays)
            }
        }
        .padding(.horizontal, AppSpacing.m)
        .padding(.vertical, AppSpacing.s)
    }

    private var categoryBar: some View {
        UIKitPillBar(
            entries: BangumiTimelineCategory.allCases.map {
                .init(id: $0, title: $0.title)
            },
            selection: category,
            style: .compact,
            horizontalInset: 0,
            verticalInset: 0
        ) { selected in
            category = selected
        }
    }

    private func weekdayStrip(_ days: [PGCTimelineDay]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.s) {
                ForEach(days) { day in
                    dayChip(day)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func dayChip(_ day: PGCTimelineDay) -> some View {
        let active = selectedDay?.id == day.id
        let tint = AccentStore.shared.semanticAccent
        return Button {
            selectedDayIDByCategory[category] = day.id
        } label: {
            dayChipLabel(day: day, active: active, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func dayChipLabel(day: PGCTimelineDay, active: Bool, tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(BangumiScheduleWindow.weekdayShortLabel(for: day.dayOfWeek))
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
            Text(day.date)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(active ? Color.white.opacity(0.88) : Color.secondary)
            if day.isTodayDay {
                todayIndicatorPill(active: active)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 58)
        .background(
            active ? AccentStore.shared.badgeFill : AppFill.card,
            in: RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .strokeBorder(
                    AppStroke.chipBorder(isSelected: active, tint: tint, colorScheme: colorScheme),
                    lineWidth: AppStroke.hairlineWidth
                )
        )
    }

    private func todayIndicatorPill(active: Bool) -> some View {
        Text("Today")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(active ? AccentStore.shared.semanticAccent : Color.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                active ? Color.white : AccentStore.shared.badgeFill,
                in: Capsule()
            )
    }

    @ViewBuilder
    private var scheduleBody: some View {
        if isLoadingCurrent {
            loadingView
        } else if let error = currentError, visibleDays.isEmpty {
            errorView(message: error)
        } else if let day = selectedDay {
            let groups = BangumiScheduleWindow.groupByTime(day.episodes)
            if groups.isEmpty {
                emptyDayView(day: day)
            } else {
                timeGroupedList(groups, dayID: "\(category.rawValue)-\(day.id)")
            }
        } else {
            emptyScheduleView
        }
    }

    private var loadingView: some View {
        VStack(spacing: AppSpacing.s) {
            ProgressView()
            Text("Loading Broadcast Schedule")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refreshableFeedbackContainer<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical)
        }
        .refreshable {
            await refreshSchedule()
        }
    }

    private func errorView(message: String) -> some View {
        refreshableFeedbackContainer {
            ContentUnavailableView {
                Label("Load Failed", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") {
                    Task { await refreshSchedule() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func emptyDayView(day: PGCTimelineDay) -> some View {
        refreshableFeedbackContainer {
            ContentUnavailableView {
                Label("No Releases Scheduled", systemImage: "calendar.badge.clock")
            } description: {
                Text(verbatim: "\(BangumiScheduleWindow.weekdayShortLabel(for: day.dayOfWeek)) • \(day.date)")
            }
        }
    }

    private var emptyScheduleView: some View {
        refreshableFeedbackContainer {
            ContentUnavailableView {
                Label("No Schedule Available", systemImage: "calendar")
            }
        }
    }

    private func timeGroupedList(
        _ groups: [BangumiScheduleWindow.TimeGroup],
        dayID: String
    ) -> some View {
        let followedIDs = isSelected ? followedCache.sync(from: viewModel) : followedCache.ids
        return UIKitBangumiScheduleCollectionView(
            dayID: dayID,
            groups: groups,
            followedIDs: followedIDs,
            isSelected: isSelected && coordinator.selectedTab == .home,
            onSelectEpisode: openEpisode,
            onRefresh: refreshSchedule
        )
    }

    private func openEpisode(_ episode: TimelineEpisode) {
        guard episode.seasonId > 0 else { return }
        if episode.isPublished && !episode.isDelayed && episode.episodeId > 0 {
            BangumiEpisodeJumpRequest.shared.request(
                seasonId: episode.seasonId,
                episodeId: episode.episodeId
            )
        } else {
            BangumiEpisodeJumpRequest.shared.clear()
        }
        coordinator.navigate(to: .bangumiDetail(episode.seasonId, zoom: .none))
    }

    private func refreshSchedule() async {
        async let timeline: Void = loadTimeline(for: category, force: true)
        async let followed: Void = viewModel.loadAllFollowedSeasonIDs(indexType: 1, forceRefresh: true)
        _ = await (timeline, followed)
    }

    private func loadTimeline(for targetCategory: BangumiTimelineCategory, force: Bool) async {
        if !force, let cached = daysByCategory[targetCategory], !cached.isEmpty {
            if selectedDayIDByCategory[targetCategory] == nil {
                selectedDayIDByCategory[targetCategory] = BangumiScheduleWindow.defaultSelectedDayID(
                    in: BangumiScheduleWindow.selectWeekDays(from: cached)
                )
            }
            return
        }
        guard !loadingCategories.contains(targetCategory) else { return }
        loadingCategories.insert(targetCategory)
        errorsByCategory[targetCategory] = nil
        defer { loadingCategories.remove(targetCategory) }

        do {
            let days = try await PGCAPI.getTimeline(types: targetCategory.rawValue)
            guard !Task.isCancelled else { return }
            daysByCategory[targetCategory] = days
            let window = BangumiScheduleWindow.selectWeekDays(from: days)
            if let existing = selectedDayIDByCategory[targetCategory],
               window.contains(where: { $0.id == existing }) {
                return
            }
            selectedDayIDByCategory[targetCategory] = BangumiScheduleWindow.defaultSelectedDayID(in: window)
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            errorsByCategory[targetCategory] = error.localizedDescription
            PlayerLog.log("[BangumiSchedule] loadTimeline(\(targetCategory.rawValue)) failed: \(error)")
        }
    }
}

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

struct BangumiScheduleView: View {
    let viewModel: HomeViewModel
    let coordinator: AppCoordinator
    let isSelected: Bool

    @State private var category: BangumiTimelineCategory = .anime
    @State private var daysByCategory: [BangumiTimelineCategory: [PGCTimelineDay]] = [:]
    @State private var selectedDayIDByCategory: [BangumiTimelineCategory: String] = [:]
    @State private var loadingCategories: Set<BangumiTimelineCategory> = []
    @State private var errorsByCategory: [BangumiTimelineCategory: String] = [:]
    @State private var containerWidth: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    private var usesTwoColumnGrid: Bool {
        containerWidth >= 700
    }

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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            containerWidth = width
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
        HStack(spacing: AppSpacing.s) {
            ForEach(BangumiTimelineCategory.allCases) { item in
                categoryPill(item)
            }
            Spacer(minLength: 0)
        }
    }

    private func categoryPill(_ item: BangumiTimelineCategory) -> some View {
        let active = category == item
        let tint = AccentStore.shared.semanticAccent
        return Button {
            category = item
        } label: {
            Text(item.title)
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
                timeGroupedList(groups)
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

    private func timeGroupedList(_ groups: [BangumiScheduleWindow.TimeGroup]) -> some View {
        let followedIDs = viewModel.followedSeasonIDs
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.l) {
                ForEach(groups) { group in
                    timeGroupSection(group, followedIDs: followedIDs)
                }
            }
            .frame(maxWidth: 1040, alignment: .leading)
            .padding(.horizontal, AppSpacing.m)
            .padding(.vertical, AppSpacing.m)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await refreshSchedule()
        }
    }

    private func timeGroupSection(
        _ group: BangumiScheduleWindow.TimeGroup,
        followedIDs: Set<Int>
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            timeGroupHeader(group.pubTime)
            if usesTwoColumnGrid {
                twoColumnEpisodeGrid(group.episodes, followedIDs: followedIDs)
            } else {
                VStack(spacing: AppSpacing.s) {
                    ForEach(group.episodes) { episode in
                        episodeCard(episode, isFollowed: followedIDs.contains(episode.seasonId))
                    }
                }
            }
        }
    }

    private func twoColumnEpisodeGrid(
        _ episodes: [TimelineEpisode],
        followedIDs: Set<Int>
    ) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: AppSpacing.m, alignment: .top),
            GridItem(.flexible(), spacing: AppSpacing.m, alignment: .top),
        ]
        return LazyVGrid(columns: columns, spacing: AppSpacing.m) {
            ForEach(episodes) { episode in
                episodeCard(episode, isFollowed: followedIDs.contains(episode.seasonId))
            }
        }
    }

    private func timeGroupHeader(_ pubTime: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AccentStore.shared.semanticAccent)
            Text(pubTime)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 2)
    }

    private func episodeCard(_ episode: TimelineEpisode, isFollowed: Bool) -> some View {
        let isReleased = episode.isPublished && !episode.isDelayed
        return Button {
            openEpisode(episode)
        } label: {
            episodeCardContent(episode, isFollowed: isFollowed, isReleased: isReleased)
        }
        .buttonStyle(.plain)
    }

    private func episodeCardContent(
        _ episode: TimelineEpisode,
        isFollowed: Bool,
        isReleased: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            episodeCover(episode)
            episodeDetails(episode, isFollowed: isFollowed, isReleased: isReleased)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(AppSpacing.m)
        .background(
            AppFill.card,
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                .strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        )
        .opacity(isReleased ? 1.0 : 0.84)
    }

    private func episodeCover(_ episode: TimelineEpisode) -> some View {
        Group {
            if let coverURL = episode.normalizedCoverURL {
                CoverImage(
                    urlString: coverURL,
                    displaySize: CGSize(width: 68, height: 68),
                    contentMode: .fill,
                    requestsServerCrop: true
                )
            } else {
                ZStack {
                    Color.imagePlaceholderOpaque
                    Image(systemName: "tv")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 68, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                .strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth)
        )
    }

    private func episodeDetails(
        _ episode: TimelineEpisode,
        isFollowed: Bool,
        isReleased: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(episode.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            episodeMetaLine(episode)
            episodeBadges(episode, isFollowed: isFollowed, isReleased: isReleased)

            if episode.isDelayed,
               let reason = episode.delayReason?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reason.isEmpty {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(Color.orange)
                    .lineLimit(2)
            }
        }
    }

    private func episodeMetaLine(_ episode: TimelineEpisode) -> some View {
        var parts: [String] = []
        if !episode.pubTime.isEmpty {
            parts.append(episode.pubTime)
        }
        if let index = episode.displayEpisodeIndex {
            parts.append(index)
        }
        if let follows = episode.displayFollows {
            parts.append(follows)
        }
        return Text(parts.joined(separator: " • "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func episodeBadges(
        _ episode: TimelineEpisode,
        isFollowed: Bool,
        isReleased: Bool
    ) -> some View {
        HStack(spacing: 6) {
            if isFollowed {
                statusBadge(
                    String(localized: "Followed"),
                    foreground: .white,
                    background: AccentStore.shared.badgeFill
                )
            }
            if episode.isDelayed {
                statusBadge(
                    String(localized: "Delayed"),
                    foreground: .white,
                    background: Color.orange
                )
            } else if isReleased {
                statusBadge(
                    String(localized: "Released"),
                    foreground: AccentStore.shared.semanticAccent,
                    background: AccentStore.shared.semanticAccent.opacity(0.14)
                )
            } else {
                statusBadge(
                    String(localized: "Upcoming"),
                    foreground: .secondary,
                    background: AppFill.inset
                )
            }
        }
    }

    private func statusBadge(
        _ text: String,
        foreground: Color,
        background: Color
    ) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background, in: Capsule())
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

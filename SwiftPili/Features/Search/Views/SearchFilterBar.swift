import SwiftUI

// MARK: - Filter Bar

struct SearchFilterBar: View {
    let viewModel: SearchViewModel
    let onRunRequest: (SearchViewModel.PreparedRequest) -> Void

    @State private var showVideoFilterSheet = false
    @State private var selectionPicks = 0
    @AppMotion private var motion

    private var activeVideoFilterCount: Int {
        (viewModel.duration != .all ? 1 : 0)
            + (viewModel.publishTime != .all ? 1 : 0)
            + (viewModel.partition != .all ? 1 : 0)
    }

    var body: some View {
        filters
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                if hasFilters { Divider().opacity(0.24) }
            }
            .appSelectionHaptic(userPicks: selectionPicks)
            .sheet(isPresented: $showVideoFilterSheet) {
                SearchVideoFilterSheet(
                    duration: viewModel.duration,
                    publishTime: viewModel.publishTime,
                    partition: viewModel.partition,
                    onApply: { duration, publishTime, partition in
                        selectionPicks &+= 1
                        if let req = viewModel.prepareFilterChange(
                            duration: duration,
                            partition: partition,
                            publishTime: publishTime
                        ) {
                            onRunRequest(req)
                        }
                    },
                    onReset: {
                        selectionPicks &+= 1
                        if let req = viewModel.resetVideoFilters() {
                            onRunRequest(req)
                        }
                    }
                )
                .appStandardSheetSurface()
                .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
            }
    }

    private var hasFilters: Bool {
        switch viewModel.selectedType {
        case .all, .video, .user, .article: true
        case .bangumi, .mediaFT, .liveRoom: false
        }
    }

    @ViewBuilder
    private var filters: some View {
        switch viewModel.selectedType {
        case .all, .video:
            HStack(spacing: 12) {
                Menu {
                    ForEach(SearchVideoOrder.allCases, id: \.self) { option in
                        Button {
                            guard option != viewModel.videoOrder else { return }
                            selectionPicks &+= 1
                            if let req = viewModel.prepareFilterChange(videoOrder: option) {
                                onRunRequest(req)
                            }
                        } label: {
                            if option == viewModel.videoOrder {
                                Label(option.localizedTitle, systemImage: "checkmark")
                            } else {
                                Text(option.localizedTitle)
                            }
                        }
                    }
                } label: {
                    UnifiedFilterChipLabel(
                        title: viewModel.videoOrder.localizedTitle,
                        showsChevron: true,
                        isSelected: viewModel.videoOrder != .totalrank
                    )
                }
                .buttonStyle(.appControl)

                Spacer(minLength: 8)

                Button {
                    showVideoFilterSheet = true
                } label: {
                    UnifiedFilterChipLabel(
                        title: String(localized: "Filters"),
                        leadingSystemImage: "slider.horizontal.3",
                        badgeCount: activeVideoFilterCount,
                        isSelected: activeVideoFilterCount > 0
                    )
                }
                .buttonStyle(.appControl)
                .accessibilityLabel(Text("Filters"))
            }
            .padding(.horizontal, UnifiedFilterBarMetrics.horizontalInset)
            .frame(height: 38)

        case .user:
            HStack(spacing: 12) {
                Menu {
                    ForEach(SearchUserOrder.allCases, id: \.self) { option in
                        Button {
                            guard option != viewModel.userOrder else { return }
                            selectionPicks &+= 1
                            if let req = viewModel.prepareFilterChange(userOrder: option) {
                                onRunRequest(req)
                            }
                        } label: {
                            if option == viewModel.userOrder {
                                Label(option.localizedTitle, systemImage: "checkmark")
                            } else {
                                Text(option.localizedTitle)
                            }
                        }
                    }
                } label: {
                    UnifiedFilterChipLabel(
                        title: viewModel.userOrder.localizedTitle,
                        showsChevron: true,
                        isSelected: viewModel.userOrder != .defaultOrder
                    )
                }
                .buttonStyle(.appControl)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, UnifiedFilterBarMetrics.horizontalInset)
            .frame(height: 38)

        case .article:
            HStack(spacing: 12) {
                Menu {
                    ForEach(SearchArticleOrder.allCases, id: \.self) { option in
                        Button {
                            guard option != viewModel.articleOrder else { return }
                            selectionPicks &+= 1
                            if let req = viewModel.prepareFilterChange(articleOrder: option) {
                                onRunRequest(req)
                            }
                        } label: {
                            if option == viewModel.articleOrder {
                                Label(option.localizedTitle, systemImage: "checkmark")
                            } else {
                                Text(option.localizedTitle)
                            }
                        }
                    }
                } label: {
                    UnifiedFilterChipLabel(
                        title: viewModel.articleOrder.localizedTitle,
                        showsChevron: true,
                        isSelected: viewModel.articleOrder != .totalrank
                    )
                }
                .buttonStyle(.appControl)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, UnifiedFilterBarMetrics.horizontalInset)
            .frame(height: 38)

        case .bangumi, .mediaFT, .liveRoom:
            EmptyView()
        }
    }
}

private struct SearchVideoFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var duration: SearchDuration
    @State private var publishTime: SearchPublishTime
    @State private var partition: SearchVideoPartition

    let onApply: (SearchDuration, SearchPublishTime, SearchVideoPartition) -> Void
    let onReset: () -> Void

    init(
        duration: SearchDuration,
        publishTime: SearchPublishTime,
        partition: SearchVideoPartition,
        onApply: @escaping (SearchDuration, SearchPublishTime, SearchVideoPartition) -> Void,
        onReset: @escaping () -> Void
    ) {
        _duration = State(initialValue: duration)
        _publishTime = State(initialValue: publishTime)
        _partition = State(initialValue: partition)
        self.onApply = onApply
        self.onReset = onReset
    }

    private var hasNonDefault: Bool {
        duration != .all || publishTime != .all || partition != .all
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    filterSection(title: String(localized: "Filter by duration")) {
                        FlowLayout(spacing: 8) {
                            ForEach(SearchDuration.allCases, id: \.self) { option in
                                Button {
                                    duration = option
                                } label: {
                                    UnifiedFilterChipLabel(
                                        title: option.localizedTitle,
                                        isSelected: duration == option,
                                        surface: .sheetOption
                                    )
                                }
                                .buttonStyle(.appControl)
                            }
                        }
                    }

                    filterSection(title: String(localized: "Filter by publish time")) {
                        FlowLayout(spacing: 8) {
                            ForEach(SearchPublishTime.allCases) { option in
                                Button {
                                    publishTime = option
                                } label: {
                                    UnifiedFilterChipLabel(
                                        title: option.localizedTitle,
                                        isSelected: publishTime == option,
                                        surface: .sheetOption
                                    )
                                }
                                .buttonStyle(.appControl)
                            }
                        }
                    }

                    filterSection(title: String(localized: "Filter by partition")) {
                        FlowLayout(spacing: 8) {
                            ForEach(SearchVideoPartition.allCases) { option in
                                Button {
                                    partition = option
                                } label: {
                                    UnifiedFilterChipLabel(
                                        title: option.localizedTitle,
                                        isSelected: partition == option,
                                        surface: .sheetOption
                                    )
                                }
                                .buttonStyle(.appControl)
                            }
                        }
                    }
                }
                .padding(AppSpacing.l)
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if hasNonDefault {
                        Button("Reset") {
                            duration = .all
                            publishTime = .all
                            partition = .all
                            onReset()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onApply(duration, publishTime, partition)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func filterSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            content()
        }
    }
}

private extension SearchVideoOrder {
    var localizedTitle: String {
        switch self {
        case .totalrank: String(localized: "SearchSortComprehensive")
        case .click: String(localized: "Most Played")
        case .pubdate: String(localized: "Newest")
        case .danmaku: String(localized: "Most Danmaku")
        }
    }
}

private extension SearchDuration {
    var localizedTitle: String {
        switch self {
        case .all: String(localized: "All Durations")
        case .under10: String(localized: "Under 10 min")
        case .tenTo30: String(localized: "10-30 min")
        case .thirtyTo60: String(localized: "30-60 min")
        case .over60: String(localized: "Over 60 min")
        }
    }
}

private extension SearchPublishTime {
    var localizedTitle: String {
        switch self {
        case .all: String(localized: "All Time")
        case .pastDay: String(localized: "Past Day")
        case .pastWeek: String(localized: "Past Week")
        case .pastHalfYear: String(localized: "Past 6 Months")
        }
    }
}

private extension SearchVideoPartition {
    var localizedTitle: String {
        switch self {
        case .all: String(localized: "All Partitions")
        case .anime: String(localized: "SearchPartitionAnime", defaultValue: "Anime")
        case .music: String(localized: "Music")
        case .dance: String(localized: "Dance")
        case .games: String(localized: "Games")
        case .knowledge: String(localized: "Knowledge")
        case .tech: String(localized: "Tech")
        case .sports: String(localized: "Sports")
        case .auto: String(localized: "SearchPartitionAuto", defaultValue: "Auto")
        case .life: String(localized: "Life")
        case .food: String(localized: "Food")
        case .animals: String(localized: "Animals")
        case .kichiku: String(localized: "Kichiku")
        case .fashion: String(localized: "Fashion")
        case .entertainment: String(localized: "Entertainment")
        case .cinephile: String(localized: "Cinephile")
        case .documentary: String(localized: "Documentary")
        case .movie: String(localized: "Movie")
        case .tvDrama: String(localized: "TV Drama")
        }
    }
}

private extension SearchUserOrder {
    var localizedTitle: String {
        switch self {
        case .defaultOrder: String(localized: "SearchSortDefault")
        case .fans: String(localized: "SearchSortFans")
        case .level: String(localized: "Level")
        }
    }
}

private extension SearchArticleOrder {
    var localizedTitle: String {
        switch self {
        case .totalrank: String(localized: "SearchSortComprehensive")
        case .click: String(localized: "Most Read")
        case .pubdate: String(localized: "Newest")
        case .attention: String(localized: "Most Liked")
        }
    }
}

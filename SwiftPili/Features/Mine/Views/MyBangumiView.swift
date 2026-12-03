import Kingfisher
import Observation
import SwiftUI

enum MyBangumiStatusFilter: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case all = 0
    case wantToWatch = 1
    case watching = 2
    case watched = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .all: String(localized: "All")
        case .wantToWatch: String(localized: "Want to Watch")
        case .watching: String(localized: "Watching")
        case .watched: String(localized: "Watched")
        }
    }
}

@MainActor
@Observable
final class MyBangumiViewModel {
    var category: BangumiFollowCategory = .anime
    var statusFilter: MyBangumiStatusFilter = .all
    var items: [BangumiFollowResult.FollowedBangumi] = []
    var totalCount = 0
    var isLoading = false
    var isLoadingMore = false
    var hasMore = true
    var error: String?

    private var currentPage = 1
    private var loadGeneration: UInt64 = 0
    private let pageSize = 24

    init() {
        BangumiFollowSyncCenter.shared.addObserver(self) { viewModel, event in
            viewModel.applySyncEvent(event)
        }
    }

    func loadInitial(force: Bool = false) async {
        if !force, !items.isEmpty { return }
        guard let mid = AuthManager.shared.dedeUserID.flatMap(Int.init) else {
            items = []
            totalCount = 0
            hasMore = false
            return
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        currentPage = 1

        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }

        do {
            let result = try await PGCAPI.getFollowedBangumi(
                mid: mid,
                type: category.rawValue,
                followStatus: statusFilter.rawValue,
                pn: 1,
                ps: pageSize
            )
            guard !Task.isCancelled, loadGeneration == generation else { return }
            let list = result.list ?? []
            items = FeedCollectionPolicy.replaceDeduplicated(list, id: \.seasonId)
            totalCount = result.total ?? items.count
            currentPage = 2
            hasMore = list.count >= pageSize && items.count < totalCount
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            self.error = error.localizedDescription
            PlayerLog.log("[MyBangumiVM] loadInitial failed: \(error)")
        }
    }

    func loadMoreIfNeeded(currentItem: BangumiFollowResult.FollowedBangumi) async {
        guard let index = items.firstIndex(where: { $0.seasonId == currentItem.seasonId }),
              index >= items.count - 5 else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        guard let mid = AuthManager.shared.dedeUserID.flatMap(Int.init) else { return }
        let generation = loadGeneration
        let page = currentPage
        isLoadingMore = true
        defer {
            if loadGeneration == generation {
                isLoadingMore = false
            }
        }

        do {
            let result = try await PGCAPI.getFollowedBangumi(
                mid: mid,
                type: category.rawValue,
                followStatus: statusFilter.rawValue,
                pn: page,
                ps: pageSize
            )
            guard !Task.isCancelled, loadGeneration == generation else { return }
            let incoming = result.list ?? []
            FeedCollectionPolicy.appendDeduplicated(to: &items, incoming: incoming, id: \.seasonId)
            if let total = result.total {
                totalCount = total
            }
            currentPage = page + 1
            hasMore = incoming.count >= pageSize && (totalCount == 0 || items.count < totalCount)
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            PlayerLog.log("[MyBangumiVM] loadMore failed: \(error)")
        }
    }

    func updateStatus(
        for item: BangumiFollowResult.FollowedBangumi,
        to newStatus: BangumiFollowStatus
    ) async {
        do {
            try await PGCAPI.updateFollowStatus(seasonId: item.seasonId, status: newStatus)
            let updated = BangumiFollowResult.FollowedBangumi(
                seasonId: item.seasonId,
                title: item.title,
                cover: item.cover,
                newEpShow: item.newEpShow,
                progressText: item.progressText,
                followStatus: newStatus.rawValue,
                seasonTypeName: item.seasonTypeName,
                badge: item.badge,
                isFinish: item.isFinish,
                totalCount: item.totalCount,
                lastEpId: item.lastEpId
            )
            BangumiFollowSyncCenter.shared.publish(
                BangumiFollowSyncEvent(
                    seasonId: item.seasonId,
                    isFollowed: true,
                    status: newStatus,
                    category: category,
                    summary: updated
                )
            )
            AppNoticeCenter.shared.show(newStatus.label, style: .success)
        } catch {
            PlayerLog.log("[MyBangumiVM] updateStatus failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
        }
    }

    func unfollow(_ item: BangumiFollowResult.FollowedBangumi) async {
        do {
            try await PGCAPI.unfollowSeason(seasonId: item.seasonId)
            BangumiFollowSyncCenter.shared.publish(
                BangumiFollowSyncEvent(
                    seasonId: item.seasonId,
                    isFollowed: false,
                    status: nil,
                    category: category,
                    summary: nil
                )
            )
            AppNoticeCenter.shared.show(String(localized: "Unfollowed"), style: .success)
        } catch {
            PlayerLog.log("[MyBangumiVM] unfollow failed: \(error)")
            AppNoticeCenter.shared.showError(error.localizedDescription)
        }
    }

    func applySyncEvent(_ event: BangumiFollowSyncEvent) {
        guard event.category == category else { return }
        if !event.isFollowed {
            let before = items.count
            items.removeAll { $0.seasonId == event.seasonId }
            if items.count < before, totalCount > 0 {
                totalCount -= 1
            }
            return
        }

        let matchesCurrentFilter = statusFilter == .all
            || (event.status?.rawValue == statusFilter.rawValue)

        if !matchesCurrentFilter {
            items.removeAll { $0.seasonId == event.seasonId }
            return
        }

        if let summary = event.summary {
            if let idx = items.firstIndex(where: { $0.seasonId == event.seasonId }) {
                items[idx] = summary
            } else {
                items.insert(summary, at: 0)
                totalCount += 1
            }
        }
    }
}

struct MyBangumiView: View {
    @State private var viewModel = MyBangumiViewModel()
    @State private var statusPickCount = 0
    @Environment(AppCoordinator.self) private var coordinator
    @AppMotion private var motion

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            contentBody
        }
        .appAmbientBrowseBackground()
        .navigationTitle("My Bangumi")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadInitial()
        }
        .onChange(of: viewModel.category) { _, _ in
            Task { await viewModel.loadInitial(force: true) }
        }
        .onChange(of: viewModel.statusFilter) { _, _ in
            Task { await viewModel.loadInitial(force: true) }
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 8) {
            Picker("Category", selection: $viewModel.category) {
                ForEach(BangumiFollowCategory.allCases) { category in
                    Text(category.label).tag(category)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, UnifiedFilterBarMetrics.horizontalInset)

            UnifiedSingleRowFilterBar(
                scrollTargetID: AnyHashable(viewModel.statusFilter),
                selectionHapticTrigger: statusPickCount
            ) {
                ForEach(MyBangumiStatusFilter.allCases) { filter in
                    let isSelected = viewModel.statusFilter == filter
                    Button {
                        guard !isSelected else { return }
                        statusPickCount &+= 1
                        viewModel.statusFilter = filter
                    } label: {
                        UnifiedFilterChipLabel(
                            title: filter.label,
                            isSelected: isSelected
                        )
                    }
                    .buttonStyle(.appControl)
                    .id(AnyHashable(filter))
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var contentBody: some View {
        if viewModel.isLoading, viewModel.items.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = viewModel.error, viewModel.items.isEmpty {
            ContentUnavailableView {
                Label("Failed to Load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") {
                    Task { await viewModel.loadInitial(force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if viewModel.items.isEmpty {
            ContentUnavailableView(
                "No Followed Titles",
                systemImage: "tv.slash",
                description: Text("Titles you chase will appear here.")
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(viewModel.items) { item in
                        bangumiRow(item)
                            .task {
                                await viewModel.loadMoreIfNeeded(currentItem: item)
                            }
                    }

                    if viewModel.isLoadingMore {
                        ProgressView()
                            .padding(.vertical, 16)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .opacity(viewModel.isLoading ? 0.55 : 1.0)
            .animation(motion.animation(normal: .spring(AppTransitionMotion.contentSpring)), value: viewModel.isLoading)
            .overlay {
                if viewModel.isLoading {
                    ProgressView()
                }
            }
            .refreshable {
                await viewModel.loadInitial(force: true)
            }
        }
    }

    private func bangumiRow(_ item: BangumiFollowResult.FollowedBangumi) -> some View {
        let currentStatus = item.followStatus.flatMap(BangumiFollowStatus.init(rawValue:))

        return HStack(alignment: .top, spacing: 12) {
            Button {
                openSeason(item)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    coverView(item)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(item.title ?? "")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            if let badge = item.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.biliAccent, in: Capsule())
                            }
                        }

                        if let newEp = item.newEpShow, !newEp.isEmpty {
                            Text(newEp)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 8) {
                            if let progress = item.progressText, !progress.isEmpty {
                                Label(progress, systemImage: "play.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.biliAccent)
                                    .lineLimit(1)
                            } else {
                                Text("Not started")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)

            Menu {
                ForEach(BangumiFollowStatus.allCases) { status in
                    Button {
                        Task { await viewModel.updateStatus(for: item, to: status) }
                    } label: {
                        Label {
                            Text(status.label)
                        } icon: {
                            Image(systemName: currentStatus == status ? "checkmark" : status.systemImage)
                        }
                    }
                }
                Divider()
                Button(role: .destructive) {
                    Task { await viewModel.unfollow(item) }
                } label: {
                    Label("Unfollow", systemImage: "heart.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .accessibilityLabel(Text("Follow Status"))
        }
        .padding(12)
        .background(AppFill.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func coverView(_ item: BangumiFollowResult.FollowedBangumi) -> some View {
        Group {
            if let cover = item.cover, let url = URL(string: cover.httpsURL) {
                KFImage(url)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.18))
            }
        }
        .frame(width: 78, height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func openSeason(_ item: BangumiFollowResult.FollowedBangumi) {
        if let lastEpId = item.lastEpId, lastEpId > 0 {
            BangumiEpisodeJumpRequest.shared.request(seasonId: item.seasonId, episodeId: lastEpId)
        } else {
            BangumiEpisodeJumpRequest.shared.clear()
        }
        coordinator.navigate(to: .bangumiDetail(item.seasonId))
    }
}

import Observation
import SwiftUI

enum UserSpaceVideoOrder: String, CaseIterable, Identifiable, Hashable, Sendable {
    case pubdate = "pubdate"
    case click = "click"
    case stow = "stow"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pubdate: String(localized: "Newest")
        case .click: String(localized: "Most Played")
        case .stow: String(localized: "Most Favorited")
        }
    }

    var systemImage: String {
        switch self {
        case .pubdate: "clock"
        case .click: "play.circle"
        case .stow: "star"
        }
    }
}

struct UserSpaceCollection: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case season
        case series

        var badgeLabel: String {
            switch self {
            case .season: String(localized: "Collection")
            case .series: String(localized: "Series")
            }
        }
    }

    let kind: Kind
    let collectionId: Int
    let mid: Int
    let name: String
    let description: String?
    let cover: String?
    let total: Int
    let recentCount: Int

    var id: String { "\(kind.rawValue):\(collectionId)" }
}

struct UserSpaceCollectionArchive: Identifiable, Decodable, Hashable, Sendable {
    let aid: Int
    let bvid: String?
    let title: String
    let pic: String?
    let duration: Int?
    let pubdate: Int?
    let stat: ArchiveStat?

    var id: Int { aid }

    struct ArchiveStat: Decodable, Hashable, Sendable {
        let view: Int?
    }
}

private struct UserSpaceCollectionsEnvelope: Decodable, Sendable {
    let itemsLists: ItemsLists?

    enum CodingKeys: String, CodingKey {
        case itemsLists = "items_lists"
    }

    struct ItemsLists: Decodable, Sendable {
        let seasonsList: [SeasonEntry]?
        let seriesList: [SeriesEntry]?

        enum CodingKeys: String, CodingKey {
            case seasonsList = "seasons_list"
            case seriesList = "series_list"
        }
    }

    struct SeasonEntry: Decodable, Sendable {
        let meta: SeasonMeta?
        let recentAids: [Int]?

        enum CodingKeys: String, CodingKey {
            case meta
            case recentAids = "recent_aids"
        }
    }

    struct SeasonMeta: Decodable, Sendable {
        let seasonId: Int
        let mid: Int?
        let name: String?
        let description: String?
        let cover: String?
        let total: Int?

        enum CodingKeys: String, CodingKey {
            case mid, name, description, cover, total
            case seasonId = "season_id"
        }
    }

    struct SeriesEntry: Decodable, Sendable {
        let meta: SeriesMeta?
        let recentAids: [Int]?
        let archives: [ArchiveCoverStub]?

        enum CodingKeys: String, CodingKey {
            case meta, archives
            case recentAids = "recent_aids"
        }
    }

    struct SeriesMeta: Decodable, Sendable {
        let seriesId: Int
        let mid: Int?
        let name: String?
        let description: String?
        let total: Int?

        enum CodingKeys: String, CodingKey {
            case mid, name, description, total
            case seriesId = "series_id"
        }
    }

    struct ArchiveCoverStub: Decodable, Sendable {
        let pic: String?
    }
}

private struct UserSpaceCollectionArchivesEnvelope: Decodable, Sendable {
    let archives: [UserSpaceCollectionArchive]?
    let page: PageInfo?

    struct PageInfo: Decodable, Sendable {
        let total: Int?
        let num: Int?
        let size: Int?
    }
}

extension UserAPI {
    static func getUserCollections(
        mid: Int,
        pn: Int = 1,
        ps: Int = 20
    ) async throws(BiliError) -> [UserSpaceCollection] {
        let result = try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/polymer/web-space/seasons_series_list",
                params: [
                    "mid": String(mid),
                    "page_num": String(pn),
                    "page_size": String(ps),
                ],
                signType: .wbi
            ),
            type: UserSpaceCollectionsEnvelope.self
        )
        return parseCollections(result, fallbackMID: mid)
    }

    static func getCollectionArchives(
        collection: UserSpaceCollection,
        pn: Int = 1,
        ps: Int = 30
    ) async throws(BiliError) -> (items: [UserSpaceCollectionArchive], total: Int) {
        let endpoint: BiliEndpoint
        switch collection.kind {
        case .season:
            endpoint = BiliEndpoint(
                path: "/x/polymer/web-space/seasons_archives_list",
                params: [
                    "mid": String(collection.mid),
                    "season_id": String(collection.collectionId),
                    "sort_reverse": "false",
                    "page_num": String(pn),
                    "page_size": String(ps),
                ],
                signType: .wbi
            )
        case .series:
            endpoint = BiliEndpoint(
                path: "/x/series/archives",
                params: [
                    "mid": String(collection.mid),
                    "series_id": String(collection.collectionId),
                    "only_normal": "true",
                    "sort": "desc",
                    "pn": String(pn),
                    "ps": String(ps),
                ],
                signType: .wbi
            )
        }
        let result = try await BiliAPIClient.shared.request(
            endpoint,
            type: UserSpaceCollectionArchivesEnvelope.self
        )
        let list = result.archives ?? []
        return (list, result.page?.total ?? list.count)
    }

    private static func parseCollections(
        _ envelope: UserSpaceCollectionsEnvelope,
        fallbackMID: Int
    ) -> [UserSpaceCollection] {
        var combined: [UserSpaceCollection] = []
        if let seasons = envelope.itemsLists?.seasonsList {
            for entry in seasons {
                guard let meta = entry.meta else { continue }
                combined.append(UserSpaceCollection(
                    kind: .season,
                    collectionId: meta.seasonId,
                    mid: meta.mid ?? fallbackMID,
                    name: meta.name ?? String(localized: "Collection"),
                    description: meta.description,
                    cover: meta.cover,
                    total: meta.total ?? entry.recentAids?.count ?? 0,
                    recentCount: entry.recentAids?.count ?? 0
                ))
            }
        }
        if let series = envelope.itemsLists?.seriesList {
            for entry in series {
                guard let meta = entry.meta else { continue }
                combined.append(UserSpaceCollection(
                    kind: .series,
                    collectionId: meta.seriesId,
                    mid: meta.mid ?? fallbackMID,
                    name: meta.name ?? String(localized: "Series"),
                    description: meta.description,
                    cover: entry.archives?.first?.pic,
                    total: meta.total ?? entry.recentAids?.count ?? 0,
                    recentCount: entry.recentAids?.count ?? 0
                ))
            }
        }
        return combined
    }
}

struct UserSpaceCollectionsSheet: View {
    let mid: Int
    let ownerName: String
    let collections: [UserSpaceCollection]
    let isLoading: Bool
    let onRefresh: () async -> Void
    let onOpenVideo: (VideoRouteTarget) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && collections.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if collections.isEmpty {
                    ContentUnavailableView(
                        "No Collections",
                        systemImage: "rectangle.stack.badge.play",
                        description: Text("This creator has no public collections or series.")
                    )
                } else {
                    List {
                        ForEach(collections) { collection in
                            NavigationLink {
                                UserSpaceCollectionDetailView(
                                    collection: collection,
                                    ownerName: ownerName,
                                    onOpenVideo: { target in
                                        dismiss()
                                        onOpenVideo(target)
                                    }
                                )
                            } label: {
                                collectionRow(collection)
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(Color(.systemBackground))
                    .refreshable {
                        await onRefresh()
                    }
                }
            }
            .navigationTitle("Collections & Series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .appStandardSheetSurface()
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .page)
    }

    private func collectionRow(_ collection: UserSpaceCollection) -> some View {
        HStack(spacing: 12) {
            Group {
                if let cover = collection.cover, !cover.isEmpty {
                    CoverImage(
                        urlString: cover.httpsURL,
                        displaySize: CGSize(width: 96, height: 60),
                        contentMode: .fill,
                        requestsServerCrop: true
                    )
                } else {
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "rectangle.stack.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 96, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(collection.kind.badgeLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.biliAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.biliAccent.opacity(0.14), in: Capsule())
                    Text(collection.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                if let desc = collection.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty
                {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(String(format: String(localized: "%lld videos"), collection.total))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
    }
}

private struct UserSpaceCollectionDetailView: View {
    let collection: UserSpaceCollection
    let ownerName: String
    let onOpenVideo: (VideoRouteTarget) -> Void

    @State private var archives: [UserSpaceCollectionArchive] = []
    @State private var total = 0
    @State private var page = 1
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && archives.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, archives.isEmpty {
                ContentUnavailableView {
                    Label("Failed to Load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") { Task { await loadPage(reset: true) } }
                        .buttonStyle(.borderedProminent)
                }
            } else if archives.isEmpty {
                ContentUnavailableView("No Videos", systemImage: "film.stack")
            } else {
                List {
                    ForEach(archives) { item in
                        Button {
                            openItem(item)
                        } label: {
                            archiveRow(item)
                        }
                        .buttonStyle(.appControl)
                        .listRowBackground(Color.clear)
                        .task {
                            if item.id == archives.last?.id, hasMore, !isLoading {
                                await loadPage(reset: false)
                            }
                        }
                    }

                    if isLoading {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(.systemBackground))
            }
        }
        .navigationTitle(collection.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !archives.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        playAll()
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                    }
                }
            }
        }
        .task {
            await loadPage(reset: true)
        }
    }

    private func archiveRow(_ item: UserSpaceCollectionArchive) -> some View {
        HStack(spacing: 12) {
            Group {
                if let pic = item.pic, !pic.isEmpty {
                    CoverImage(
                        urlString: pic.httpsURL,
                        displaySize: CGSize(width: 108, height: 64),
                        contentMode: .fill,
                        requestsServerCrop: true
                    )
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(width: 108, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if let duration = item.duration, duration > 0 {
                    Text(FormatUtils.duration(duration))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if let view = item.stat?.view {
                        Label(FormatUtils.viewCount(view), systemImage: "play")
                    }
                    if let pubdate = item.pubdate, pubdate > 0 {
                        Text(FormatUtils.timeAgo(from: pubdate))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func loadPage(reset: Bool) async {
        guard !isLoading else { return }
        if !reset && !hasMore { return }
        isLoading = true
        if reset {
            errorMessage = nil
            page = 1
        }
        defer { isLoading = false }

        do {
            let result = try await UserAPI.getCollectionArchives(collection: collection, pn: page, ps: 30)
            if reset {
                archives = FeedCollectionPolicy.replaceDeduplicated(result.items, id: \.aid)
            } else {
                FeedCollectionPolicy.appendDeduplicated(to: &archives, incoming: result.items, id: \.aid)
            }
            total = result.total
            page += 1
            hasMore = !result.items.isEmpty && archives.count < total
        } catch {
            if archives.isEmpty {
                errorMessage = error.localizedDescription
            }
            PlayerLog.log("[UserSpaceCollections] load failed: \(error)")
        }
    }

    private func openItem(_ item: UserSpaceCollectionArchive) {
        guard let target = VideoRouteTarget.make(
            bvid: item.bvid,
            aid: item.aid,
            title: item.title,
            coverURL: item.pic ?? "",
            ownerName: ownerName,
            durationSeconds: item.duration ?? 0
        ) else { return }
        onOpenVideo(target)
    }

    private func playAll() {
        guard let first = archives.first,
              let firstTarget = VideoRouteTarget.make(
                  bvid: first.bvid,
                  aid: first.aid,
                  title: first.title,
                  coverURL: first.pic ?? "",
                  ownerName: ownerName,
                  durationSeconds: first.duration ?? 0
              ) else { return }

        let queueItems: [PlaybackQueueItem] = archives.compactMap { item -> PlaybackQueueItem? in
            guard let target = VideoRouteTarget.make(
                bvid: item.bvid,
                aid: item.aid,
                title: item.title,
                coverURL: item.pic ?? "",
                ownerName: ownerName,
                durationSeconds: item.duration ?? 0
            ) else { return nil }
            let resolvedID: VideoID = target.videoID
            return PlaybackQueueItem(
                id: "collection:\(collection.id):\(item.aid)",
                aid: item.aid,
                cid: 0,
                bvid: item.bvid ?? "",
                title: item.title,
                artist: ownerName,
                coverURL: item.pic,
                duration: TimeInterval(item.duration ?? 0),
                source: .ugc,
                originRoute: .videoDetail(target),
                originScreenRoute: .video(resolvedID)
            )
        }
        if queueItems.count > 1 {
            PlayerViewModel.shared.setPlaybackQueue(
                PlaybackQueueContext(
                    kind: collection.kind == .season
                        ? .ugcSeason(seasonId: collection.collectionId)
                        : .playlist(name: collection.name),
                    items: queueItems,
                    currentIndex: 0,
                    queueTitle: collection.name
                )
            )
        }
        onOpenVideo(firstTarget)
    }
}

import SwiftUI
import WidgetKit

struct WidgetPopularVideo: Identifiable, Hashable, Sendable {
    let bvid: String
    let title: String
    let ownerName: String
    let viewCount: Int

    var id: String { bvid }

    var deepLinkURL: URL {
        URL(string: "swiftpili://video/\(bvid)")!
    }

    var formattedViews: String {
        if viewCount >= 10_000 {
            let wan = Double(viewCount) / 10_000.0
            return String(format: "%.1f万", wan)
        }
        return "\(viewCount)"
    }
}

struct PopularFeedWidgetEntry: TimelineEntry {
    let date: Date
    let videos: [WidgetPopularVideo]
}

private enum PopularWidgetFetcher {
    private struct Envelope: Decodable {
        let code: Int
        let data: Payload?

        struct Payload: Decodable {
            let list: [Item]?
        }

        struct Item: Decodable {
            let bvid: String?
            let title: String?
            let owner: Owner?
            let stat: Stat?

            struct Owner: Decodable {
                let name: String?
            }

            struct Stat: Decodable {
                let view: Int?
            }
        }
    }

    static func fetchTrending() async -> [WidgetPopularVideo] {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/popular?pn=1&ps=8") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(Envelope.self, from: data)
            guard decoded.code == 0, let list = decoded.data?.list else { return [] }
            return list.compactMap { item -> WidgetPopularVideo? in
                guard let bvid = item.bvid, !bvid.isEmpty,
                      let title = item.title, !title.isEmpty else { return nil }
                return WidgetPopularVideo(
                    bvid: bvid,
                    title: title,
                    ownerName: item.owner?.name ?? "",
                    viewCount: item.stat?.view ?? 0
                )
            }
        } catch {
            return []
        }
    }

    static let sampleVideos: [WidgetPopularVideo] = [
        WidgetPopularVideo(bvid: "BV1xx411c7mD", title: "Building a 120fps Native iOS Video Engine in Swift", ownerName: "SwiftLab", viewCount: 245_000),
        WidgetPopularVideo(bvid: "BV1yy411c7mE", title: "Weekly Top Tech & Design Highlights", ownerName: "TechDaily", viewCount: 182_000),
        WidgetPopularVideo(bvid: "BV1zz411c7mF", title: "4K HDR Acoustic Live Session", ownerName: "HiFiStudio", viewCount: 98_400),
    ]
}

struct PopularFeedProvider: TimelineProvider {
    func placeholder(in context: Context) -> PopularFeedWidgetEntry {
        PopularFeedWidgetEntry(date: .now, videos: PopularWidgetFetcher.sampleVideos)
    }

    func getSnapshot(in context: Context, completion: @escaping (PopularFeedWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        nonisolated(unsafe) let finish = completion
        Task {
            let items = await PopularWidgetFetcher.fetchTrending()
            finish(PopularFeedWidgetEntry(
                date: .now,
                videos: items.isEmpty ? PopularWidgetFetcher.sampleVideos : items
            ))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PopularFeedWidgetEntry>) -> Void) {
        nonisolated(unsafe) let finish = completion
        Task {
            let now = Date()
            let items = await PopularWidgetFetcher.fetchTrending()
            let entry = PopularFeedWidgetEntry(date: now, videos: items)
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: now)
                ?? now.addingTimeInterval(1800)
            finish(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }
}

struct PopularFeedWidget: Widget {
    static let kind = "SwiftPiliPopularFeedWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: PopularFeedProvider()) { entry in
            PopularFeedWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Trending Now")
        .description("See what's trending on Bilibili and jump straight into playback.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PopularFeedWidgetView: View {
    let entry: PopularFeedWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var brandPink: Color {
        Color(red: 0.984, green: 0.447, blue: 0.600)
    }

    private var maxRows: Int {
        family == .systemLarge ? 6 : 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(brandPink)
                Text("Trending Now")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("SwiftPili")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if entry.videos.isEmpty {
                Spacer(minLength: 0)
                Text("Unable to load trending videos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: family == .systemLarge ? 9 : 7) {
                    ForEach(Array(entry.videos.prefix(maxRows).enumerated()), id: \.element.id) { index, video in
                        Link(destination: video.deepLinkURL) {
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(index < 3 ? .white : .secondary)
                                    .frame(width: 17, height: 17)
                                    .background(
                                        index < 3 ? brandPink : Color.secondary.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(video.title)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        if !video.ownerName.isEmpty {
                                            Text(video.ownerName)
                                                .lineLimit(1)
                                        }
                                        if video.viewCount > 0 {
                                            Text(video.formattedViews)
                                                .monospacedDigit()
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 2)
    }
}

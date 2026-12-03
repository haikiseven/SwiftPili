import SwiftUI
import WidgetKit

struct WidgetBangumiItem: Identifiable, Hashable, Sendable {
    let seasonId: Int
    let title: String
    let pubTime: String
    let pubIndex: String
    let isPublished: Bool

    var id: Int { seasonId }

    var deepLinkURL: URL {
        URL(string: "swiftpili://bangumi/\(seasonId)")!
    }
}

struct BangumiScheduleWidgetEntry: TimelineEntry {
    let date: Date
    let dayLabel: String
    let items: [WidgetBangumiItem]
    let isPlaceholder: Bool
}

private enum BangumiWidgetFetcher {
    private struct TimelineEnvelope: Decodable {
        let code: Int
        let result: [TimelineDay]?
    }

    private struct TimelineDay: Decodable {
        let date: String?
        let isToday: Int?
        let episodes: [Episode]?

        enum CodingKeys: String, CodingKey {
            case date, episodes
            case isToday = "is_today"
        }

        struct Episode: Decodable {
            let seasonId: Int?
            let title: String?
            let pubTime: String?
            let pubIndex: String?
            let published: Int?

            enum CodingKeys: String, CodingKey {
                case title, published
                case seasonId = "season_id"
                case pubTime = "pub_time"
                case pubIndex = "pub_index"
            }
        }
    }

    static func fetchToday() async -> (dayLabel: String, items: [WidgetBangumiItem]) {
        guard let url = URL(string: "https://api.bilibili.com/pgc/web/timeline?types=1&before=0&after=0") else {
            return (String(localized: "Today's Anime"), [])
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
            let decoded = try JSONDecoder().decode(TimelineEnvelope.self, from: data)
            guard decoded.code == 0, let days = decoded.result else {
                return (String(localized: "Today's Anime"), [])
            }
            let today = days.first(where: { $0.isToday == 1 }) ?? days.first
            let mapped = (today?.episodes ?? []).compactMap { ep -> WidgetBangumiItem? in
                guard let seasonId = ep.seasonId, seasonId > 0,
                      let title = ep.title, !title.isEmpty else { return nil }
                return WidgetBangumiItem(
                    seasonId: seasonId,
                    title: title,
                    pubTime: ep.pubTime ?? "--:--",
                    pubIndex: ep.pubIndex ?? "",
                    isPublished: (ep.published ?? 0) == 1
                )
            }
            let label = today?.date.map { "\(String(localized: "Today's Anime")) · \($0)" }
                ?? String(localized: "Today's Anime")
            return (label, mapped)
        } catch {
            return (String(localized: "Today's Anime"), [])
        }
    }

    static let sampleItems: [WidgetBangumiItem] = [
        WidgetBangumiItem(seasonId: 1, title: "Frieren: Beyond Journey's End", pubTime: "23:00", pubIndex: "EP 12", isPublished: true),
        WidgetBangumiItem(seasonId: 2, title: "Delicious in Dungeon", pubTime: "22:30", pubIndex: "EP 8", isPublished: true),
        WidgetBangumiItem(seasonId: 3, title: "The Apothecary Diaries", pubTime: "01:05", pubIndex: "EP 19", isPublished: false),
        WidgetBangumiItem(seasonId: 4, title: "Solo Leveling", pubTime: "00:30", pubIndex: "EP 10", isPublished: false),
    ]
}

struct BangumiScheduleProvider: TimelineProvider {
    func placeholder(in context: Context) -> BangumiScheduleWidgetEntry {
        BangumiScheduleWidgetEntry(
            date: .now,
            dayLabel: String(localized: "Today's Anime"),
            items: BangumiWidgetFetcher.sampleItems,
            isPlaceholder: true
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (BangumiScheduleWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        nonisolated(unsafe) let finish = completion
        Task {
            let result = await BangumiWidgetFetcher.fetchToday()
            finish(BangumiScheduleWidgetEntry(
                date: .now,
                dayLabel: result.dayLabel,
                items: result.items.isEmpty ? BangumiWidgetFetcher.sampleItems : result.items,
                isPlaceholder: result.items.isEmpty
            ))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BangumiScheduleWidgetEntry>) -> Void) {
        nonisolated(unsafe) let finish = completion
        Task {
            let now = Date()
            let result = await BangumiWidgetFetcher.fetchToday()
            let entry = BangumiScheduleWidgetEntry(
                date: now,
                dayLabel: result.dayLabel,
                items: result.items,
                isPlaceholder: false
            )
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: now)
                ?? now.addingTimeInterval(1800)
            finish(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }
}

struct BangumiScheduleWidget: Widget {
    static let kind = "SwiftPiliBangumiScheduleWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: BangumiScheduleProvider()) { entry in
            BangumiScheduleWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Today's Anime")
        .description("Browse today's anime broadcast schedule and jump right in.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct BangumiScheduleWidgetView: View {
    let entry: BangumiScheduleWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var brandPink: Color {
        Color(red: 0.984, green: 0.447, blue: 0.600)
    }

    private var maxRows: Int {
        family == .systemLarge ? 7 : 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "calendar.badge.clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(brandPink)
                Text(entry.dayLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text("SwiftPili")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if entry.items.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Image(systemName: "tv")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("No updates scheduled today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 6) {
                    ForEach(entry.items.prefix(maxRows)) { item in
                        Link(destination: item.deepLinkURL) {
                            HStack(spacing: 8) {
                                Text(item.pubTime)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(item.isPublished ? brandPink : .secondary)
                                    .frame(width: 38, alignment: .leading)

                                Circle()
                                    .fill(item.isPublished ? brandPink : Color.secondary.opacity(0.4))
                                    .frame(width: 5, height: 5)

                                Text(item.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                if !item.pubIndex.isEmpty {
                                    Text(item.pubIndex)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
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

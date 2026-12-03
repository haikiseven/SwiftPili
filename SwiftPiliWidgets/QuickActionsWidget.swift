import SwiftUI
import WidgetKit

struct QuickActionsWidgetEntry: TimelineEntry {
    let date: Date
}

struct QuickActionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickActionsWidgetEntry {
        QuickActionsWidgetEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickActionsWidgetEntry) -> Void) {
        completion(QuickActionsWidgetEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickActionsWidgetEntry>) -> Void) {
        completion(Timeline(entries: [QuickActionsWidgetEntry(date: .now)], policy: .never))
    }
}

struct QuickActionsWidget: Widget {
    static let kind = "SwiftPiliQuickActionsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: QuickActionsProvider()) { entry in
            QuickActionsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Quick Actions")
        .description("Jump straight to Clipboard Link, Search, Watch Later, My Bangumi, or Downloads.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct QuickActionsWidgetView: View {
    let entry: QuickActionsWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var brandPink: Color {
        Color(red: 0.984, green: 0.447, blue: 0.600)
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "link.badge.plus")
                    .font(.title3.weight(.semibold))
            }
            .widgetURL(URL(string: "swiftpili://clipboard")!)

        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "link.badge.plus")
                    .font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("SwiftPili")
                        .font(.caption.weight(.bold))
                    Text("Open Clipboard Link")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .widgetURL(URL(string: "swiftpili://clipboard")!)

        case .systemSmall:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "play.tv.fill")
                        .foregroundStyle(brandPink)
                    Text("SwiftPili")
                        .font(.caption.weight(.bold))
                    Spacer()
                }

                Spacer(minLength: 0)

                VStack(spacing: 6) {
                    smallLinkRow("Open Clipboard", symbol: "link.badge.plus", tint: brandPink, url: "swiftpili://clipboard")
                    smallLinkRow("Search", symbol: "magnifyingglass", tint: .blue, url: "swiftpili://search")
                    smallLinkRow("Downloads", symbol: "arrow.down.circle.fill", tint: .teal, url: "swiftpili://downloads")
                }
            }

        default:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "play.tv.fill")
                        .foregroundStyle(brandPink)
                    Text("SwiftPili")
                        .font(.caption.weight(.bold))
                    Spacer()
                    Link(destination: URL(string: "swiftpili://clipboard")!) {
                        Label("Clipboard", systemImage: "link.badge.plus")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(brandPink, in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    mediumTile("Search", symbol: "magnifyingglass", tint: .blue, url: "swiftpili://search")
                    mediumTile("Watch Later", symbol: "clock.fill", tint: .indigo, url: "swiftpili://watchlater")
                    mediumTile("My Bangumi", symbol: "tv.fill", tint: brandPink, url: "swiftpili://mybangumi")
                    mediumTile("Downloads", symbol: "arrow.down.circle.fill", tint: .teal, url: "swiftpili://downloads")
                }
            }
        }
    }

    private func smallLinkRow(_ title: LocalizedStringKey, symbol: String, tint: Color, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func mediumTile(_ title: LocalizedStringKey, symbol: String, tint: Color, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

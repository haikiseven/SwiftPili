import AppIntents
import SwiftUI
import WidgetKit

struct OpenClipboardControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Clipboard Link"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "swiftpili://clipboard")!))
    }
}

struct OpenSearchControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Search SwiftPili"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "swiftpili://search")!))
    }
}

struct OpenDownloadsControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Offline Downloads"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "swiftpili://downloads")!))
    }
}

struct ClipboardLinkControlWidget: ControlWidget {
    static let kind = "SwiftPiliClipboardControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenClipboardControlIntent()) {
                Label("Open Bilibili Link", systemImage: "link.badge.plus")
            }
        }
        .displayName("Open Clipboard Link")
        .description("Open the Bilibili link currently in your clipboard with SwiftPili.")
    }
}

struct SearchControlWidget: ControlWidget {
    static let kind = "SwiftPiliSearchControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenSearchControlIntent()) {
                Label("Search SwiftPili", systemImage: "magnifyingglass")
            }
        }
        .displayName("Search SwiftPili")
        .description("Open SwiftPili search directly from Control Center.")
    }
}

struct DownloadsControlWidget: ControlWidget {
    static let kind = "SwiftPiliDownloadsControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenDownloadsControlIntent()) {
                Label("Offline Downloads", systemImage: "arrow.down.circle.fill")
            }
        }
        .displayName("Offline Downloads")
        .description("Jump directly to your SwiftPili offline downloads.")
    }
}

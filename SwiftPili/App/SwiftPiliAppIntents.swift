import AppIntents
import Foundation
import Observation

@MainActor
@Observable
final class AppIntentNavigationBridge {
    static let shared = AppIntentNavigationBridge()

    private(set) var pendingURL: URL?
    private(set) var revision: UInt64 = 0

    func enqueue(_ url: URL) {
        pendingURL = url
        revision &+= 1
    }

    func consumePendingURL() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }
}

enum SwiftPiliQuickDestination: String, AppEnum, Sendable {
    case search
    case watchLater
    case downloads
    case myBangumi
    case favorites
    case history
    case clipboard

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Destination")
    }

    static var caseDisplayRepresentations: [SwiftPiliQuickDestination: DisplayRepresentation] {
        [
            .search: DisplayRepresentation(title: "Search"),
            .watchLater: DisplayRepresentation(title: "Watch Later"),
            .downloads: DisplayRepresentation(title: "Downloads"),
            .myBangumi: DisplayRepresentation(title: "My Bangumi"),
            .favorites: DisplayRepresentation(title: "Favorites"),
            .history: DisplayRepresentation(title: "History"),
            .clipboard: DisplayRepresentation(title: "Clipboard Link"),
        ]
    }

    var deepLinkURL: URL {
        switch self {
        case .search: URL(string: "swiftpili://search")!
        case .watchLater: URL(string: "swiftpili://watchlater")!
        case .downloads: URL(string: "swiftpili://downloads")!
        case .myBangumi: URL(string: "swiftpili://mybangumi")!
        case .favorites: URL(string: "swiftpili://favorites")!
        case .history: URL(string: "swiftpili://history")!
        case .clipboard: URL(string: "swiftpili://clipboard")!
        }
    }
}

struct OpenBiliLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Bilibili Link in SwiftPili"
    static let description = IntentDescription(
        "Resolves a Bilibili URL, b23.tv short link, BV/AV ID, or shared text and opens it in SwiftPili."
    )
    static let openAppWhenRun = true

    @Parameter(title: "Link or Text")
    var input: String

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$input) in SwiftPili")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        var components = URLComponents()
        components.scheme = "swiftpili"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: trimmed)]
        if let deepLink = components.url {
            AppIntentNavigationBridge.shared.enqueue(deepLink)
        }
        return .result()
    }
}

struct OpenClipboardBiliLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Clipboard Link in SwiftPili"
    static let description = IntentDescription(
        "Reads the current clipboard and opens any Bilibili video, live room, moment, or bangumi link."
    )
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppIntentNavigationBridge.shared.enqueue(URL(string: "swiftpili://clipboard")!)
        return .result()
    }
}

struct SearchBiliIntent: AppIntent {
    static let title: LocalizedStringResource = "Search on SwiftPili"
    static let description = IntentDescription("Opens SwiftPili search with an optional keyword.")
    static let openAppWhenRun = true

    @Parameter(title: "Keyword")
    var keyword: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Search \(\.$keyword) on SwiftPili")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        var components = URLComponents()
        components.scheme = "swiftpili"
        components.host = "search"
        if let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        }
        if let deepLink = components.url {
            AppIntentNavigationBridge.shared.enqueue(deepLink)
        }
        return .result()
    }
}

struct OpenSwiftPiliDestinationIntent: AppIntent {
    static let title: LocalizedStringResource = "Open SwiftPili Section"
    static let description = IntentDescription("Jump straight to a section in SwiftPili.")
    static let openAppWhenRun = true

    @Parameter(title: "Section")
    var destination: SwiftPiliQuickDestination

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$destination) in SwiftPili")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppIntentNavigationBridge.shared.enqueue(destination.deepLinkURL)
        return .result()
    }
}

struct SwiftPiliAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenClipboardBiliLinkIntent(),
            phrases: [
                "Open clipboard link in \(.applicationName)",
                "Open Bilibili link in \(.applicationName)",
            ],
            shortTitle: "Open Clipboard Link",
            systemImageName: "link.badge.plus"
        )
        AppShortcut(
            intent: SearchBiliIntent(),
            phrases: [
                "Search in \(.applicationName)",
                "Search Bilibili in \(.applicationName)",
            ],
            shortTitle: "Search SwiftPili",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenSwiftPiliDestinationIntent(),
            phrases: [
                "Open \(\.$destination) in \(.applicationName)",
            ],
            shortTitle: "Open Section",
            systemImageName: "arrow.up.forward.app"
        )
    }
}

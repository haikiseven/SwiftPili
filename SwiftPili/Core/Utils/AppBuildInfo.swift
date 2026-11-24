import Foundation
import SwiftUI
import UIKit

struct AppBuildInfo: Sendable {
    let displayName: String
    let version: String?
    let build: String?
    let gitCommit: String?
    let gitDirty: Bool?
    let buildDate: Date?
    let iconFileStems: [String]

    static let current = AppBuildInfo(info: Bundle.main.infoDictionary ?? [:])

    private init(info: [String: Any]) {
        displayName = info["CFBundleDisplayName"] as? String
            ?? info["CFBundleName"] as? String
            ?? "SwiftPili"
        version = info["CFBundleShortVersionString"] as? String
        build = info["CFBundleVersion"] as? String

        let commit = info["SPBuildGitCommit"] as? String
        gitCommit = (commit?.isEmpty == false && commit != "unknown") ? commit : nil
        gitDirty = gitCommit == nil ? nil : info["SPBuildGitDirty"] as? Bool
        buildDate = (info["SPBuildDate"] as? String).flatMap {
            try? Date($0, strategy: .iso8601)
        }

        // Note: Never pass iOS 26+ Icon Composer CFBundleIconName (e.g. "AppIcon",
        // "AppIconBlue") into UIImage(named:), which asserts inside CUINamedImage
        // when the compiled .icon stack has no flat backing CGImage.
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primaryIcon = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        iconFileStems = ((primaryIcon?["CFBundleIconFiles"] as? [String]) ?? []).reversed()
    }

    static func resolvedAccentTheme(for activeAlternateIconName: String?) -> AccentTheme {
        guard let activeAlternateIconName else {
            return .bilibiliPink
        }
        return AccentTheme.allCases.first { $0.alternateIconName == activeAlternateIconName }
            ?? .bilibiliPink
    }

    static func safeAppIconImage(
        activeAlternateIconName: String?,
        isDark: Bool,
        side: CGFloat = 264
    ) -> UIImage {
        let theme = resolvedAccentTheme(for: activeAlternateIconName)
        return SwiftPiliBrandArt.appIconImage(
            side: side,
            accent: UIColor(theme.color),
            isDark: isDark
        )
    }
}

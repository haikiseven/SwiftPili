import Foundation
import Observation

enum SideloadInstallerTarget: String, CaseIterable, Identifiable, Sendable {
    case sideStore
    case altStore
    case feather

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .sideStore: "shippingbox.and.arrow.backward"
        case .altStore: "arrow.down.app"
        case .feather: "sparkles.square.filled.on.square"
        }
    }

    func deepLinkURL(sourceURLString: String = SwiftPiliProjectLinks.altSourceURLString) -> URL? {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = sourceURLString.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            return nil
        }
        switch self {
        case .sideStore:
            return URL(string: "sidestore://source?url=\(encoded)")
        case .altStore:
            return URL(string: "altstore://source?url=\(encoded)")
        case .feather:
            return URL(string: "feather://source/\(sourceURLString)")
        }
    }
}

struct OpenSourceCreditItem: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let roleKey: String
    let url: URL
}

enum SwiftPiliProjectLinks {
    static let repositoryURL = URL(string: "https://github.com/haikiseven/SwiftPili")!
    static let releasesURL = URL(string: "https://github.com/haikiseven/SwiftPili/releases")!
    static let issuesURL = URL(string: "https://github.com/haikiseven/SwiftPili/issues")!
    static let licenseURL = URL(string: "https://github.com/haikiseven/SwiftPili/blob/main/LICENSE")!
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/haikiseven/SwiftPili/releases?per_page=10")!
    static let altSourceURLString = "https://github.com/haikiseven/SwiftPili/releases/download/nightly/altsource.json"

    static let openSourceCredits: [OpenSourceCreditItem] = [
        OpenSourceCreditItem(
            id: "piliplus",
            name: "PiliPlus",
            roleKey: "Upstream Flutter client inspiration",
            url: URL(string: "https://github.com/bggRGjQaUbCoE/PiliPlus")!
        ),
        OpenSourceCreditItem(
            id: "sponsorblock",
            name: "BilibiliSponsorBlock",
            roleKey: "Community ad / intro skip database",
            url: URL(string: "https://github.com/BilibiliSponsorBlock/plugin")!
        ),
        OpenSourceCreditItem(
            id: "bilibili-api-collect",
            name: "bilibili-API-collect",
            roleKey: "Community Bilibili API documentation",
            url: URL(string: "https://github.com/SocialSisterYi/bilibili-API-collect")!
        ),
        OpenSourceCreditItem(
            id: "swiftvlc",
            name: "SwiftVLC",
            roleKey: "Swift wrapper for libVLC",
            url: URL(string: "https://github.com/harflabs/SwiftVLC")!
        ),
        OpenSourceCreditItem(
            id: "kingfisher",
            name: "Kingfisher",
            roleKey: "Async image downloading and caching",
            url: URL(string: "https://github.com/onevcat/Kingfisher")!
        ),
        OpenSourceCreditItem(
            id: "libvlc",
            name: "VLC / libVLC",
            roleKey: "Cross-platform multimedia playback engine",
            url: URL(string: "https://www.videolan.org/vlc/")!
        ),
        OpenSourceCreditItem(
            id: "ffmpeg",
            name: "FFmpeg",
            roleKey: "Demuxing and media export pipeline",
            url: URL(string: "https://ffmpeg.org/")!
        ),
        OpenSourceCreditItem(
            id: "dav1d",
            name: "dav1d",
            roleKey: "High-efficiency AV1 software decoder",
            url: URL(string: "https://code.videolan.org/videolan/dav1d")!
        ),
        OpenSourceCreditItem(
            id: "libplacebo",
            name: "libplacebo",
            roleKey: "GPU-accelerated video rendering library",
            url: URL(string: "https://code.videolan.org/videolan/libplacebo")!
        ),
        OpenSourceCreditItem(
            id: "moltenvk",
            name: "MoltenVK",
            roleKey: "Vulkan portability layer on Metal",
            url: URL(string: "https://github.com/KhronosGroup/MoltenVK")!
        ),
    ]
}

struct GitHubReleaseAssetDTO: Decodable, Sendable, Equatable {
    let name: String
    let browserDownloadURL: URL
    let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}

struct GitHubReleaseDTO: Decodable, Sendable, Equatable {
    let tagName: String
    let name: String?
    let htmlURL: URL
    let targetCommitish: String?
    let prerelease: Bool
    let draft: Bool
    let publishedAt: Date?
    let body: String?
    let assets: [GitHubReleaseAssetDTO]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case targetCommitish = "target_commitish"
        case prerelease
        case draft
        case publishedAt = "published_at"
        case body
        case assets
    }
}

struct RemoteAppRelease: Sendable, Equatable {
    let tagName: String
    let displayTitle: String
    let htmlURL: URL
    let ipaDownloadURL: URL?
    let shortCommitSHA: String?
    let semanticVersion: String?
    let publishedAt: Date?
    let isPrerelease: Bool
}

enum AboutUpdateComparison: Sendable, Equatable {
    case upToDate(RemoteAppRelease)
    case updateAvailable(RemoteAppRelease)
}

enum AboutReleaseChecker {
    static func decodeReleases(from data: Data) throws -> [GitHubReleaseDTO] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubReleaseDTO].self, from: data)
    }

    static func selectLatestAppRelease(from releases: [GitHubReleaseDTO]) -> RemoteAppRelease? {
        let candidates = releases.filter { release in
            guard !release.draft else { return false }
            let lowerTag = release.tagName.lowercased()
            if lowerTag.hasPrefix("deps-") {
                return false
            }
            return release.assets.contains { $0.name.lowercased().hasSuffix(".ipa") }
        }

        guard let newest = candidates.max(by: { lhs, rhs in
            (lhs.publishedAt ?? .distantPast) < (rhs.publishedAt ?? .distantPast)
        }) else {
            return nil
        }

        let ipaAsset = newest.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
        let shortSHA = extractShortCommitSHA(from: newest)
        let semver = parseSemanticVersionTag(newest.tagName)
        let displayTitle: String
        if let semver {
            if let shortSHA {
                displayTitle = "v\(semver) (\(shortSHA))"
            } else {
                displayTitle = "v\(semver)"
            }
        } else if let shortSHA {
            displayTitle = "\(newest.tagName) (\(shortSHA))"
        } else {
            displayTitle = newest.tagName
        }

        return RemoteAppRelease(
            tagName: newest.tagName,
            displayTitle: displayTitle,
            htmlURL: newest.htmlURL,
            ipaDownloadURL: ipaAsset?.browserDownloadURL,
            shortCommitSHA: shortSHA,
            semanticVersion: semver,
            publishedAt: newest.publishedAt,
            isPrerelease: newest.prerelease
        )
    }

    static func compare(
        remote: RemoteAppRelease,
        localVersion: String?,
        localCommit: String?,
        localBuildDate: Date?
    ) -> AboutUpdateComparison {
        let normalizedLocalCommit = normalizeHexPrefix(localCommit)
        let normalizedRemoteCommit = normalizeHexPrefix(remote.shortCommitSHA)

        if let localSHA = normalizedLocalCommit,
           let remoteSHA = normalizedRemoteCommit,
           (localSHA.hasPrefix(remoteSHA) || remoteSHA.hasPrefix(localSHA)) {
            return .upToDate(remote)
        }

        if let remoteSemver = remote.semanticVersion,
           let localVersion,
           compareSemanticVersions(remoteSemver, localVersion) == .orderedDescending {
            return .updateAvailable(remote)
        }

        if let remotePublished = remote.publishedAt,
           let localBuildDate {
            if remotePublished > localBuildDate.addingTimeInterval(120) {
                return .updateAvailable(remote)
            }
            return .upToDate(remote)
        }

        if normalizedLocalCommit != nil,
           normalizedRemoteCommit != nil,
           normalizedLocalCommit != normalizedRemoteCommit {
            return .updateAvailable(remote)
        }

        return .upToDate(remote)
    }

    static func extractShortCommitSHA(from release: GitHubReleaseDTO) -> String? {
        if let target = release.targetCommitish, isHexCommit(target, minLength: 7, maxLength: 40) {
            return String(target.lowercased().prefix(7))
        }
        if let body = release.body {
            if let match = firstRegexCapture(
                pattern: #"(?:Commit|\*\*Commit\*\*)\s*:\s*`([0-9a-fA-F]{7,40})`"#,
                in: body
            ) {
                return String(match.lowercased().prefix(7))
            }
        }
        if let title = release.name {
            if let match = firstRegexCapture(
                pattern: #"\(([0-9a-fA-F]{7,12})(?:[^0-9a-fA-F]|\))"#,
                in: title
            ) {
                return String(match.lowercased().prefix(7))
            }
        }
        return nil
    }

    static func parseSemanticVersionTag(_ tag: String) -> String? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            candidate = String(trimmed.dropFirst())
        } else {
            candidate = trimmed
        }
        guard firstRegexCapture(pattern: #"^(\d+\.\d+(?:\.\d+)?)"#, in: candidate) != nil else {
            return nil
        }
        return candidate
    }

    static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsCore = lhs.split(separator: "-", maxSplits: 1).first.map(String.init) ?? lhs
        let rhsCore = rhs.split(separator: "-", maxSplits: 1).first.map(String.init) ?? rhs
        let lhsParts = lhsCore.split(separator: ".").map { Int($0) ?? 0 }
        let rhsParts = rhsCore.split(separator: ".").map { Int($0) ?? 0 }
        let maxCount = max(lhsParts.count, rhsParts.count)
        for index in 0 ..< maxCount {
            let lVal = index < lhsParts.count ? lhsParts[index] : 0
            let rVal = index < rhsParts.count ? rhsParts[index] : 0
            if lVal != rVal {
                return lVal < rVal ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    private static func normalizeHexPrefix(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              isHexCommit(raw, minLength: 7, maxLength: 40)
        else {
            return nil
        }
        return raw.lowercased()
    }

    private static func isHexCommit(_ text: String, minLength: Int, maxLength: Int) -> Bool {
        guard text.count >= minLength, text.count <= maxLength else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar)
                || ("a"..."f").contains(scalar)
                || ("A"..."F").contains(scalar)
        }
    }

    private static func firstRegexCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[range])
    }
}

@MainActor
@Observable
final class AboutUpdateViewModel {
    enum State: Equatable {
        case idle
        case checking
        case resolved(AboutUpdateComparison)
        case failed
    }

    private(set) var state: State = .idle

    func checkLatestRelease(info: AppBuildInfo = .current) async {
        guard state != .checking else { return }
        state = .checking
        var request = URLRequest(url: SwiftPiliProjectLinks.releasesAPIURL)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SwiftPili-iOS", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                state = .failed
                return
            }
            let releases = try AboutReleaseChecker.decodeReleases(from: data)
            guard let latest = AboutReleaseChecker.selectLatestAppRelease(from: releases) else {
                state = .failed
                return
            }
            let comparison = AboutReleaseChecker.compare(
                remote: latest,
                localVersion: info.version,
                localCommit: info.gitCommit,
                localBuildDate: info.buildDate
            )
            state = .resolved(comparison)
        } catch {
            state = .failed
        }
    }
}

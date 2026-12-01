import Foundation
import Testing
@testable import SwiftPili

@Suite("About Release Checker & Sideload Links")
struct AboutReleaseCheckerTests {
    private static let forbiddenMiddleDot = "\u{00B7}"

    @Test("Filters out deps-v1 and drafts, selecting newest release with an IPA asset")
    func selectsNewestAppReleaseAndSkipsDeps() throws {
        let json = """
        [
          {
            "tag_name": "deps-v1",
            "name": "Prebuilt Native Dependencies (deps-v1)",
            "html_url": "https://github.com/haikiseven/SwiftPili/releases/tag/deps-v1",
            "target_commitish": "main",
            "prerelease": true,
            "draft": false,
            "published_at": "2026-12-01T10:00:00Z",
            "body": "",
            "assets": [
              {
                "name": "libvlc.xcframework.zip",
                "browser_download_url": "https://github.com/haikiseven/SwiftPili/releases/download/deps-v1/libvlc.xcframework.zip",
                "size": 586136294
              }
            ]
          },
          {
            "tag_name": "nightly",
            "name": "SwiftPili Nightly (2f93b9a)",
            "html_url": "https://github.com/haikiseven/SwiftPili/releases/tag/nightly",
            "target_commitish": "main",
            "prerelease": true,
            "draft": false,
            "published_at": "2026-11-22T06:08:25Z",
            "body": "- **Commit**: `2f93b9a`",
            "assets": [
              {
                "name": "SwiftPili.ipa",
                "browser_download_url": "https://github.com/haikiseven/SwiftPili/releases/download/nightly/SwiftPili.ipa",
                "size": 39771969
              }
            ]
          },
          {
            "tag_name": "nightly-develop",
            "name": "SwiftPili Test Nightly (ea6b5e7 / Release)",
            "html_url": "https://github.com/haikiseven/SwiftPili/releases/tag/nightly-develop",
            "target_commitish": "ea6b5e70ffb60f8fd72a532f90ff65551061c321",
            "prerelease": true,
            "draft": false,
            "published_at": "2026-12-01T00:50:00Z",
            "body": "### Nightly Test Build Info\\n- **Commit**: `ea6b5e7`",
            "assets": [
              {
                "name": "SwiftPili-nightly-develop.ipa",
                "browser_download_url": "https://github.com/haikiseven/SwiftPili/releases/download/nightly-develop/SwiftPili-nightly-develop.ipa",
                "size": 69206016
              }
            ]
          }
        ]
        """

        let decoded = try AboutReleaseChecker.decodeReleases(from: Data(json.utf8))
        let selected = try #require(AboutReleaseChecker.selectLatestAppRelease(from: decoded))
        #expect(selected.tagName == "nightly-develop")
        #expect(selected.shortCommitSHA == "ea6b5e7")
        #expect(selected.displayTitle == "nightly-develop (ea6b5e7)")
        #expect(!selected.displayTitle.contains(Self.forbiddenMiddleDot))
    }

    @Test("Compares local commit, semantic version, and build date accurately against remote releases")
    func comparesVersionsAndCommitsAccurately() throws {
        let remoteDate = try Date("2026-12-01T01:00:00Z", strategy: .iso8601)
        let olderDate = try Date("2026-11-29T01:00:00Z", strategy: .iso8601)
        let newerDate = try Date("2026-12-01T05:00:00Z", strategy: .iso8601)

        let nightly = RemoteAppRelease(
            tagName: "nightly",
            displayTitle: "nightly (ea6b5e7)",
            htmlURL: SwiftPiliProjectLinks.releasesURL,
            ipaDownloadURL: nil,
            shortCommitSHA: "ea6b5e7",
            semanticVersion: nil,
            publishedAt: remoteDate,
            isPrerelease: true
        )

        #expect(
            AboutReleaseChecker.compare(
                remote: nightly,
                localVersion: "1.0.0",
                localCommit: "ea6b5e7",
                localBuildDate: olderDate
            ) == .upToDate(nightly)
        )

        #expect(
            AboutReleaseChecker.compare(
                remote: nightly,
                localVersion: "1.0.0",
                localCommit: "2f93b9a",
                localBuildDate: olderDate
            ) == .updateAvailable(nightly)
        )

        #expect(
            AboutReleaseChecker.compare(
                remote: nightly,
                localVersion: "1.0.0",
                localCommit: "9999999",
                localBuildDate: newerDate
            ) == .upToDate(nightly)
        )

        let stable = RemoteAppRelease(
            tagName: "v1.1.0",
            displayTitle: "v1.1.0",
            htmlURL: SwiftPiliProjectLinks.releasesURL,
            ipaDownloadURL: nil,
            shortCommitSHA: "abcdef1",
            semanticVersion: "1.1.0",
            publishedAt: olderDate,
            isPrerelease: false
        )

        #expect(
            AboutReleaseChecker.compare(
                remote: stable,
                localVersion: "1.0.0",
                localCommit: "2f93b9a",
                localBuildDate: newerDate
            ) == .updateAvailable(stable)
        )
    }

    @Test("Builds valid SideStore, AltStore, and Feather deep links and complete credits list")
    func buildsSideloadDeepLinksAndCredits() {
        let sideStoreURL = SideloadInstallerTarget.sideStore.deepLinkURL()?.absoluteString ?? ""
        let altStoreURL = SideloadInstallerTarget.altStore.deepLinkURL()?.absoluteString ?? ""
        let featherURL = SideloadInstallerTarget.feather.deepLinkURL()?.absoluteString ?? ""

        #expect(sideStoreURL.hasPrefix("sidestore://source?url=https%3A%2F%2Fgithub.com%2Fhaikiseven%2FSwiftPili"))
        #expect(altStoreURL.hasPrefix("altstore://source?url=https%3A%2F%2Fgithub.com%2Fhaikiseven%2FSwiftPili"))
        #expect(featherURL == "feather://source/\(SwiftPiliProjectLinks.altSourceURLString)")

        #expect(SwiftPiliProjectLinks.openSourceCredits.count == 10)
        for item in SwiftPiliProjectLinks.openSourceCredits {
            #expect(!item.name.contains(Self.forbiddenMiddleDot))
            #expect(!item.roleKey.contains(Self.forbiddenMiddleDot))
        }
    }
}

import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Native About settings")
struct AboutPageTests {
	private func cell(_ page: AboutPageController, _ section: Int, _ row: Int) -> UITableViewCell {
		page.tableView(page.tableView, cellForRowAt: .init(row: row, section: section))
	}

	private func tap(_ page: AboutPageController, _ section: Int, _ row: Int) {
		page.tableView(page.tableView, didSelectRowAt: .init(row: row, section: section))
	}

	private var release: RemoteAppRelease {
		RemoteAppRelease(tagName: "nightly", displayTitle: "nightly (ea6b5e7)",
						 htmlURL: SwiftPiliProjectLinks.releasesURL.appendingPathComponent("tag/nightly"),
						 ipaDownloadURL: SwiftPiliProjectLinks.releasesURL.appendingPathComponent("client.ipa"),
						 shortCommitSHA: "ea6b5e7", semanticVersion: nil,
						 publishedAt: Date(timeIntervalSince1970: 1_800_000_000), isPrerelease: true)
	}

	@Test("The header, project rows and all localized credits preserve the original destinations")
	func destinations() throws {
		let page = AboutPageController()
		var opened: [URL] = []
		page.openLink = { opened.append($0) }
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)
		let credits = SwiftPiliProjectLinks.openSourceCredits
		#expect(table.numberOfSections == 5)
		#expect(table.numberOfRows(inSection: 3) == 4)
		#expect(table.numberOfRows(inSection: 4) == credits.count)
		#expect(cell(page, 0, 0).accessibilityLabel?.contains(AppBuildInfo.current.displayName) == true)
		let license = try #require(cell(page, 1, 3).contentConfiguration as? UIListContentConfiguration)
		#expect(license.secondaryText == "GPL-3.0")
		for row in [0, 2, 3] { tap(page, 1, row) }
		for (index, item) in credits.enumerated() {
			let credit = cell(page, 4, index)
			let content = try #require(credit.contentConfiguration as? UIListContentConfiguration)
			#expect(content.text == item.name)
			#expect(content.secondaryText == String(localized: String.LocalizationValue(item.roleKey)))
			#expect(credit.accessibilityTraits.contains(.link))
			tap(page, 4, index)
		}
		let project = [SwiftPiliProjectLinks.repositoryURL, SwiftPiliProjectLinks.issuesURL, SwiftPiliProjectLinks.licenseURL]
		#expect(opened == project + credits.map(\.url))
		#expect(page.tableView(table, titleForFooterInSection: 4)?.contains("PiliPlus") == true)
		page.tearDown()
		tap(page, 1, 0)
		#expect(opened.count == credits.count + 3)
	}

	@Test func aboutRowsOpenExternalPagesOnceFromTheLiveSettingsStack() async throws {
		let scene = AppSceneSession(coordinator: AppCoordinator(playbackHookProvider: { nil }),
									inspect: { _ in }, refresh: { _ in }, loadBlocklist: {}, clearHome: {})
		scene.attach(account: 1)
		let context = scene.rootLinks.capture()
		scene.rootDidAppear(context)
		let hub = SettingsHubPageController(style: .insetGrouped)
		let nav = UINavigationController(rootViewController: MinePageSettingsContainer(hub))
		defer { hub.tearDown(); scene.detach() }
		nav.loadViewIfNeeded()
		nav.topViewController?.loadViewIfNeeded()
		var opened: [URL] = []
		var finish: (@MainActor @Sendable (Bool) -> Void)?
		hub.updateRoutes(openUser: { _ in }, openVideo: { _ in }, openLink: { url in
			scene.openPresentedURL(url, account: 1, context: context) { web, completion in
				opened.append(web)
				finish = completion
			}
		}, accounts: .shared, auth: .shared)
		hub.open(.detail(.about))
		nav.topViewController?.loadViewIfNeeded()
		let page = try #require(nav.topViewController?.children.first as? AboutPageController)
		let item = release
		page.checkRelease = { _ in .resolved(.updateAvailable(item)) }
		tap(page, 1, 0)
		finish?(true)
		#expect(scene.notices.alert == nil)
		tap(page, 2, 0)
		await page.checkTask?.value
		tap(page, 2, 1)
		#expect(opened == [SwiftPiliProjectLinks.repositoryURL, item.htmlURL])
		finish?(false)
		#expect(scene.notices.alert?.text == String(localized: "Unable to Open Link"))
		scene.notices.dismissAlert()
		scene.updateAccount(2)
		finish?(false)
		tap(page, 1, 0)
		#expect(scene.notices.alert == nil && opened.count == 2)
	}

	@Test("Sharing includes the localized message, repository URL and SwiftPili subject")
	func sharing() throws {
		let page = AboutPageController()
		let items = page.shareItems
		let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
		let message = try #require(items.first as? String)
		let source = try #require(items.last as? SwiftPiliLinkActivityItemSource)
		#expect(message == String(localized: "SwiftPili: Native Bilibili Client for iOS and iPadOS"))
		let url = source.activityViewController(sheet, itemForActivityType: .mail) as? URL
		#expect(url == SwiftPiliProjectLinks.repositoryURL)
		#expect(source.activityViewController(sheet, subjectForActivityType: .mail) == "SwiftPili")
	}

	@Test("Checking is single-flight, then the release links to its page and Copy moves down one row")
	func update() async throws {
		let page = AboutPageController()
		let item = release
		var checks = 0
		var opened: [URL] = []
		var copied: [String] = []
		page.checkRelease = { info in
			#expect(info.gitCommit == AppBuildInfo.current.gitCommit)
			checks += 1
			return .resolved(.updateAvailable(item))
		}
		page.openLink = { opened.append($0) }
		page.copySource = { copied.append($0) }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		let table = try #require(page.tableView)
		#expect(table.numberOfRows(inSection: 2) == 2 + SideloadInstallerTarget.allCases.count)
		tap(page, 2, 0)
		tap(page, 2, 0)
		tap(page, 2, 1)
		let checking = cell(page, 2, 0)
		#expect(!checking.isUserInteractionEnabled)
		#expect((checking.accessoryView as? UIActivityIndicatorView)?.isAnimating == true)
		#expect(opened.isEmpty && copied.isEmpty)
		await page.checkTask?.value
		#expect(checks == 1)
		#expect(table.numberOfRows(inSection: 2) == 3 + SideloadInstallerTarget.allCases.count)
		#expect(cell(page, 2, 0).accessibilityValue == String(localized: "Update Available"))
		let result = cell(page, 2, 1)
		#expect(result.accessibilityLabel?.contains(item.displayTitle) == true)
		#expect(result.accessibilityValue == String(localized: "Open Release Download"))
		tap(page, 2, 1)
		#expect(opened == [item.htmlURL])
		tap(page, 2, 2)
		#expect(copied == [SwiftPiliProjectLinks.altSourceURLString])
		#expect(cell(page, 2, 2).accessibilityValue == String(localized: "Copied"))
	}

	@Test("Failure opens the release index; a successful retry replaces it with the current release")
	func retry() async {
		let page = AboutPageController()
		let item = release
		var opened: [URL] = []
		page.openLink = { opened.append($0) }
		page.checkRelease = { _ in .failed }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		tap(page, 2, 0)
		await page.checkTask?.value
		tap(page, 2, 1)
		#expect(opened == [SwiftPiliProjectLinks.releasesURL])
		page.checkRelease = { _ in .resolved(.upToDate(item)) }
		tap(page, 2, 0)
		await page.checkTask?.value
		#expect(cell(page, 2, 0).accessibilityValue == String(localized: "Up to Date"))
		#expect(cell(page, 2, 1).accessibilityValue != String(localized: "Open Release Download"))
		tap(page, 2, 1)
		#expect(opened == [SwiftPiliProjectLinks.releasesURL, item.htmlURL])
	}

	@Test("Each installer receives its own deep link and only a failed open copies the source")
	func installers() async {
		let page = AboutPageController()
		var urls: [URL] = []
		var copied: [String] = []
		page.copySource = { copied.append($0) }
		page.openInstaller = { url in urls.append(url); return true }
		page.loadViewIfNeeded()
		defer { page.tearDown() }
		for index in SideloadInstallerTarget.allCases.indices {
			tap(page, 2, index + 2)
			await page.installerTask?.value
		}
		#expect(urls == SideloadInstallerTarget.allCases.compactMap { $0.deepLinkURL() })
		#expect(copied.isEmpty)
		page.openInstaller = { _ in false }
		tap(page, 2, 2)
		await page.installerTask?.value
		#expect(copied == [SwiftPiliProjectLinks.altSourceURLString])
		#expect(cell(page, 2, 1).accessibilityValue == String(localized: "Copied"))
	}

	@Test("An installer failure delivered after teardown cannot write the clipboard")
	func installerLifetime() async {
		let page = AboutPageController()
		var copies = 0
		var attempted = false
		page.copySource = { _ in copies += 1 }
		page.openInstaller = { [weak page] _ in
			attempted = true
			page?.tearDown()
			return false
		}
		page.loadViewIfNeeded()
		tap(page, 2, 2)
		await page.installerTask?.value
		tap(page, 2, 1)
		#expect(attempted && copies == 0)
	}

	@Test("Commit text remains selectable and unknown builds do not show Modified")
	func buildValues() throws {
		for value in ["abc1234", nil] {
			let cell = AboutPageCells.value(String(localized: "Commit"), value, monospaced: true, modified: true)
			let row = try #require(cell.contentView.subviews.compactMap { $0 as? UIStackView }.first)
			let text = try #require(row.arrangedSubviews.compactMap { $0 as? UITextView }.first)
			#expect(!text.isEditable && text.isSelectable == (value != nil))
			#expect(text.text == (value ?? String(localized: "Unknown")))
			let labels = row.arrangedSubviews.compactMap { ($0 as? UILabel)?.text }
			#expect(labels.contains(String(localized: "Modified")) == (value != nil))
		}
	}
}

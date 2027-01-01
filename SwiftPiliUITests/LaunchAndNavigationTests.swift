import UIKit
import XCTest

/// Starts the production scene without the unit-test host's storage and UI bypass.
@MainActor
final class LaunchAndNavigationTests: XCTestCase {
	private func launch(_ arguments: [String] = []) -> XCUIApplication {
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
		app.launch()
		XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
		return app
	}

	private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing \(element)", file: file, line: line)
		XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5),
					  "Obstructed \(element)", file: file, line: line)
		element.tap()
	}

	private func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
		// iPad's floating tab buttons are exposed outside the tabBar accessibility container.
		let standard = app.tabBars.buttons[title].firstMatch
		return standard.exists ? standard : app.buttons[title].firstMatch
	}

	private func snapshot(_ name: String, of app: XCUIApplication) {
		let attachment = XCTAttachment(screenshot: app.screenshot())
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}

	func testDetailEdgeSwipe() {
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off",
						  "-home_shows_leading_video", "YES", "-detail_transition_style", "edgeSwipe"])
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		tap(hero)
		XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: false, timeout: 5))
		let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.55))
		let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55))
		edge.press(forDuration: 0.1, thenDragTo: end)
		XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 6))
	}

	func testCancelledReturnKeepsDetailAndCanFinishNextSwipe() {
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off",
						  "-home_shows_leading_video", "YES", "-detail_transition_style", "edgeSwipe"])
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		tap(hero)
		let detail = app.buttons["videoDetail.share"].firstMatch
		XCTAssertTrue(detail.waitForExistence(timeout: 10))
		let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.55))
		let partial = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.55))
		edge.press(forDuration: 0.1, thenDragTo: partial, withVelocity: .slow, thenHoldForDuration: 0.4)
		XCTAssertTrue(detail.isHittable)
		XCTAssertFalse(hero.isHittable)
		edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55)))
		XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 6))
	}

	func testMiniPlayerAfterEdgeSwipe() { verifyMiniPlayer(swipe: true) }
	func testMiniPlayerAfterBackButton() { verifyMiniPlayer(swipe: false) }

	private func verifyMiniPlayer(swipe: Bool) {
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off",
						  "-home_shows_leading_video", "YES", "-in_app_mini_player_enabled", "YES",
						  "-detail_transition_style", "edgeSwipe"])
		tap(app.descendants(matching: .any)["home.heroVideo"].firstMatch)
		let pause = app.buttons["Pause"].firstMatch
		let back = app.buttons["player.pageBack"].firstMatch
		XCTAssertTrue(pause.waitForExistence(timeout: 15))
		snapshot("Playing before return", of: app)
		if swipe {
			let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.55))
			edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55)))
		} else {
			back.tap()
		}
		let close = app.buttons["Close mini player"].firstMatch
		XCTAssertTrue(close.waitForExistence(timeout: 6))
		snapshot("After return", of: app)
		tap(pause)
		tap(app.buttons["Play"].firstMatch)
		tap(close)
		XCTAssertTrue(close.waitForNonExistence(timeout: 5))
	}

	func testPadCommentsOpenScrollAndReturn() throws {
		guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip() }
		let device = XCUIDevice.shared
		let original = device.orientation
		defer { device.orientation = original }
		for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
			device.orientation = orientation
			let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])
			app.open(try XCTUnwrap(URL(string: "swiftpili://video/170001")))
			let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
			let prompt = springboard.alerts.containing(NSPredicate(format: "label CONTAINS %@", "SwiftPili"))
			let cancel = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
			if cancel.waitForExistence(timeout: 2) { cancel.tap() }
			let replies = app.buttons["comment.allReplies"].firstMatch
			if !replies.waitForExistence(timeout: 2) {
				let comments = app.buttons["videoDetail.comments"].firstMatch
				tap(comments.exists ? comments : app.buttons["Top Comments"].firstMatch)
			}
			snapshot("Comments", of: app)
			for pass in 0..<2 {
				tap(replies)
				XCTAssertTrue(app.staticTexts["Thread"].firstMatch.waitForExistence(timeout: 8))
				if pass == 1 {
					let more = app.buttons["More comment actions"].firstMatch
					tap(more)
					XCTAssertTrue(app.buttons["Copy Text"].firstMatch.waitForExistence(timeout: 4))
					app.staticTexts["Thread"].firstMatch.coordinate(withNormalizedOffset: .zero).tap()
					let list = app.collectionViews.containing(.button, identifier: "More comment actions").firstMatch
					for _ in 0..<4 { list.swipeUp() }
					snapshot("Scrolled replies", of: app)
				}
				tap(try XCTUnwrap(app.buttons.matching(identifier: "Back").allElementsBoundByIndex.last))
				XCTAssertTrue(replies.waitForExistence(timeout: 5))
			}
		}
	}

	func testLaunchAndBrowse() {
		let app = launch()
		if app.navigationBars["Setup Wizard"].waitForExistence(timeout: 5) {
			for step in ["Welcome to SwiftPili", "Appearance & Home", "Playback & Experience", "Network & Community"] {
				let header = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", step)).firstMatch
				XCTAssertTrue(header.waitForExistence(timeout: 5))
				snapshot(step, of: app)
				tap(app.buttons["Next"].firstMatch)
			}
			tap(app.buttons["Get Started"].firstMatch)
		}
		for title in ["Home", "Moments", "Live", "Home"] {
			let tab = tab(title, in: app)
			tap(tab)
			XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 5))
			snapshot(title, of: app)
		}
		XCTAssertEqual(app.state, .runningForeground)
	}

	func testLargeTextSearch() {
		let app = launch(["-setup_wizard_completed_v1", "YES",
						  "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue])
		tap(tab("Search", in: app))
		let field = app.searchFields.firstMatch
		tap(field)
		field.typeText("Swift")
		XCTAssertEqual(field.value as? String, "Swift")
		snapshot("Search with large text", of: app)
		tap(app.buttons["Clear"].firstMatch)
		XCTAssertNotEqual(field.value as? String, "Swift")
		XCTAssertEqual(app.state, .runningForeground)
	}

	private func narrowPadWindow(_ window: XCUIElement) {
		let handle = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
			.withOffset(CGVector(dx: -8, dy: -8))
		let target = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
			.withOffset(CGVector(dx: 430, dy: 0))
		handle.press(forDuration: 0.2, thenDragTo: target)
	}

	private func expandPadWindow(_ window: XCUIElement) {
		window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
			.withOffset(CGVector(dx: 0, dy: 6)).doubleTap()
	}

	func testPadResizePausedVideo() throws {
		guard #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip() }
		let device = XCUIDevice.shared
		let previous = device.orientation
		defer { device.orientation = previous }
		device.orientation = .portrait
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])
		app.open(try XCTUnwrap(URL(string: "swiftpili://video/170001")))
		let pause = app.buttons["Pause"].firstMatch
		guard pause.waitForExistence(timeout: 15) else {
			snapshot("Video unavailable", of: app)
			throw XCTSkip("Requires playable online video")
		}
		let controls = app.buttons["player.playPause"].firstMatch
		let window = app.windows.containing(.button, identifier: "videoDetail.share").firstMatch
		let parts = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Parts,")).firstMatch
		let episode = parts.label
		func showControls() {
			if controls.exists && controls.isHittable { return }
			window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
			XCTAssertTrue(controls.waitForExistence(timeout: 4))
		}
		showControls()
		if controls.label == "Pause" { controls.tap() }
		let initial = window.frame
		snapshot("Paused video", of: app)
		narrowPadWindow(window)
		guard window.frame.width < initial.width - 100 else {
			throw XCTSkip("Requires iPad windowed apps.")
		}
		showControls()
		snapshot("Paused in narrow window", of: app)
		XCTAssertEqual(controls.label, "Play")
		controls.tap()
		XCTAssertEqual(parts.label, episode)
		XCTAssertTrue(pause.waitForExistence(timeout: 5))
		expandPadWindow(window)
		XCTAssertTrue(window.wait(for: \.frame, toEqual: initial, timeout: 5))
		showControls()
		XCTAssertEqual(controls.label, "Pause")
		XCTAssertEqual(parts.label, episode)
		snapshot("Playing after resize", of: app)
		XCTAssertEqual(app.state, .runningForeground)
	}

	func testPadWindowResizeFromHistory() throws {
		guard #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip() }
		let device = XCUIDevice.shared
		let previous = device.orientation
		defer { device.orientation = previous }
		device.orientation = .portrait
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])
		let hide = app.buttons["ToggleSidebar"].firstMatch
		if hide.exists && hide.isHittable { tap(hide) }
		tap(app.buttons["sidebar.history"].firstMatch)
		let videos = app.buttons["Videos"].firstMatch
		tap(videos)
		let window = app.windows.containing(.navigationBar, identifier: "Watch History").firstMatch
		let initial = window.frame
		narrowPadWindow(window)
		XCTAssertEqual(app.state, .runningForeground)
		let mine = tab("Mine", in: app)
		guard mine.waitForExistence(timeout: 5) else {
			if window.frame == initial { throw XCTSkip("Requires iPad windowed apps.") }
			return XCTFail("The narrow window lost its Mine tab")
		}
		XCTAssertTrue(videos.isSelected)
		snapshot("Narrow history", of: app)
		expandPadWindow(window)
		XCTAssertTrue(app.buttons["sidebar.history"].firstMatch.waitForExistence(timeout: 5))
		snapshot("Restored history", of: app)
		XCTAssertTrue(videos.isSelected)
	}

	func testPadHistoryFiltersStayVisibleBesideSidebar() throws {
		guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip() }
		let device = XCUIDevice.shared
		let original = device.orientation
		defer { device.orientation = original }
		device.orientation = .landscapeLeft
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])
		let hide = app.buttons["ToggleSidebar"].firstMatch
		let sidebar = app.cells["sidebar.history"].firstMatch
		if !sidebar.waitForExistence(timeout: 2) { tap(app.buttons["ToggleSideBar"].firstMatch) }
		tap(sidebar)
		let videos = app.buttons["Videos"].firstMatch
		tap(videos)
		if hide.exists && hide.isHittable { tap(hide) }
		XCTAssertTrue(videos.isSelected)
		tap(app.buttons["ToggleSideBar"].firstMatch)
		XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
		let all = app.buttons["All"].firstMatch
		XCTAssertTrue(all.wait(for: \.isHittable, toEqual: true, timeout: 5))
		XCTAssertGreaterThanOrEqual(all.frame.minX, sidebar.frame.maxX)
		XCTAssertTrue(videos.isSelected)
		snapshot("History beside sidebar", of: app)
		tap(hide)
		XCTAssertTrue(all.wait(for: \.isHittable, toEqual: true, timeout: 5))
		XCTAssertTrue(videos.isSelected)
	}

	func testPadLibraryTabs() throws {
		guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip() }
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])
		let toggle = app.buttons["ToggleSideBar"].firstMatch
		let hide = app.buttons["ToggleSidebar"].firstMatch
		let header = app.buttons["sidebar.profile.header"].firstMatch
		let avatar = app.buttons["sidebar.profile.top"].firstMatch
		if header.exists && header.isHittable { tap(hide) }
		XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 8))
		snapshot("Library shortcuts", of: app)
		let download = app.buttons["sidebar.downloads"].firstMatch
		if !download.exists || !download.isHittable { tap(app.buttons["Next Page"].firstMatch) }
		tap(download)
		XCTAssertTrue(app.navigationBars["Downloads"].firstMatch.waitForExistence(timeout: 5))
		snapshot("Downloads tab", of: app)
		tap(toggle)
		XCTAssertTrue(header.wait(for: \.isHittable, toEqual: true, timeout: 5))
		snapshot("Expanded sidebar", of: app)
		tap(app.buttons["Edit"].firstMatch)
		snapshot("Customize library tabs", of: app)
		tap(app.buttons["Done"].firstMatch)
		tap(app.staticTexts["Favorites"].firstMatch)
		if header.exists && header.isHittable { tap(hide) }
		XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5))
		XCTAssertTrue(app.buttons["sidebar.favorites"].firstMatch.isSelected)
		snapshot("Collapsed sidebar", of: app)
		let device = XCUIDevice.shared
		let original = device.orientation
		defer { device.orientation = original }
		device.orientation = .landscapeLeft
		if header.waitForExistence(timeout: 2), header.isHittable {
			XCTAssertFalse(avatar.exists && avatar.isHittable)
			tap(hide)
		}
		XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5))
		snapshot("Landscape shortcuts", of: app)
		if avatar.label == "Log In" {
			tap(avatar)
			XCTAssertTrue(app.navigationBars["Login"].firstMatch.waitForExistence(timeout: 5))
		}
	}

	func testDownloadLinkAndSettings() throws {
		let app = launch(["-setup_wizard_completed_v1", "YES"])
		app.open(try XCTUnwrap(URL(string: "swiftpili://downloads")))
		XCTAssertTrue(app.navigationBars["Downloads"].firstMatch.waitForExistence(timeout: 12))
		snapshot("Downloads", of: app)
		if app.buttons["ToggleSideBar"].firstMatch.exists {
			tap(app.buttons["ToggleSideBar"].firstMatch)
			XCTAssertTrue(app.staticTexts["Downloads"].firstMatch.waitForExistence(timeout: 5))
			snapshot("Library sidebar", of: app)
		} else {
			tap(tab("Mine", in: app))
			let settings = app.cells.containing(.staticText, identifier: "Settings").firstMatch
			if !settings.waitForExistence(timeout: 2) {
				tap(app.navigationBars["Downloads"].buttons.firstMatch)
			}
			tap(settings)
			XCTAssertTrue(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 8))
			snapshot("Settings", of: app)
		}
		XCTAssertEqual(app.state, .runningForeground)
	}

	private func openSettingsCategory(_ title: String) throws -> XCUIApplication {
		guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Uses the phone settings route.") }
		let app = launch(["-setup_wizard_completed_v1", "YES", "-multi_connection_enabled", "YES",
						  "-clipboard_link_detection_mode", "off"])
		tap(tab("Mine", in: app))
		tap(app.cells.containing(.staticText, identifier: "Settings").firstMatch)
		let category = app.cells.containing(.staticText, identifier: title).firstMatch
		if !category.isHittable { app.tables.firstMatch.swipeUp() }
		tap(category)
		return app
	}

	private func exerciseMenu(_ name: String, options: [String], in app: XCUIApplication) throws {
		let trigger = app.buttons[name].firstMatch
		XCTAssertTrue(trigger.waitForExistence(timeout: 5))
		let original = try XCTUnwrap(trigger.value as? String)
		let values = options.filter { $0 != original } + [original]
		let origin = trigger.frame.minY
		for (value, offset) in zip(values, [CGFloat(0.2), 0.93, 0.5]) {
			let row = trigger.frame
			trigger.coordinate(withNormalizedOffset: CGVector(dx: offset, dy: 0.5)).tap()
			let option = app.buttons[value].firstMatch
			XCTAssertTrue(option.waitForExistence(timeout: 5))
			XCTAssertGreaterThan(option.frame.midX, row.midX, "The menu should open toward the chevron")
			if offset == 0.2 { snapshot(name, of: app) }
			tap(option)
			let predicate = NSPredicate(format: "value == %@", value)
			let selected = XCTNSPredicateExpectation(predicate: predicate, object: trigger)
			XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 4), .completed)
			XCTAssertEqual(trigger.frame.minY, origin, accuracy: 1)
		}
	}

	func testCustomBottomBarAndSettings() throws {
		guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip() }
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off",
						  "-bottom_tab_order", "(root-tab.search,sidebar.downloads,root-tab.mine,root-tab.home)"])
		let downloads = tab("Downloads", in: app)
		XCTAssertTrue(downloads.waitForExistence(timeout: 8))
		let search = tab("Search", in: app)
		XCTAssertLessThan(search.frame.midX, downloads.frame.midX)
		tap(downloads)
		XCTAssertTrue(app.navigationBars["Downloads"].firstMatch.waitForExistence(timeout: 5))
		tap(tab("Mine", in: app))
		// Tapping Downloads inside Mine should switch the tabBar to the Downloads tab instead of pushing onto Mine.
		tap(app.cells.containing(.staticText, identifier: "Downloads").firstMatch)
		XCTAssertTrue(app.navigationBars["Downloads"].firstMatch.waitForExistence(timeout: 5))
		XCTAssertTrue(downloads.isSelected)
		tap(tab("Mine", in: app))
		XCTAssertTrue(app.cells.containing(.staticText, identifier: "Settings").firstMatch.waitForExistence(timeout: 5))
		tap(app.cells.containing(.staticText, identifier: "Settings").firstMatch)
		tap(app.cells.containing(.staticText, identifier: "Appearance & Interaction").firstMatch)
		let editor = app.cells.containing(.staticText, identifier: "Customize Bottom Tabs").firstMatch
		if !editor.isHittable { app.tables.firstMatch.swipeUp() }
		tap(editor)
		XCTAssertTrue(app.cells["bottomTabs.sidebar.downloads"].firstMatch.waitForExistence(timeout: 5))
		if !downloads.exists {
			app.cells["bottomTabs.sidebar.downloads"].firstMatch.swipeDown()
		}
		if !downloads.exists { tap(tab("Mine", in: app)) }
		tap(downloads)
		tap(tab("Mine", in: app))
		XCTAssertTrue(app.navigationBars["Customize Bottom Tabs"].firstMatch.waitForExistence(timeout: 5))
	}

	private func expandTabBarIfNeeded(in app: XCUIApplication, lookingFor title: String) {
		if !tab(title, in: app).exists {
			app.tabBars.buttons.firstMatch.tap()
			XCTAssertTrue(tab(title, in: app).waitForExistence(timeout: 5))
		}
	}

	private func scrollDownToMinimize(_ scrollView: XCUIElement, in app: XCUIApplication, expectedButtonCount: Int,
									  file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertTrue(scrollView.waitForExistence(timeout: 8), file: file, line: line)
		for _ in 0..<4 {
			if app.tabBars.buttons.count == expectedButtonCount { break }
			scrollView.swipeUp(velocity: .fast)
			usleep(400_000)
		}
		let minimized = NSPredicate { _, _ in app.tabBars.buttons.count == expectedButtonCount }
		let exp = XCTNSPredicateExpectation(predicate: minimized, object: app)
		XCTAssertEqual(XCTWaiter.wait(for: [exp], timeout: 5), .completed,
					   "Expected tab bar to minimize to \(expectedButtonCount) buttons, got \(app.tabBars.buttons.count)",
					   file: file, line: line)
	}

	func testBottomTabAutoCollapseAcrossCustomizations() throws {
		guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip() }
		guard #available(iOS 26.0, *) else { throw XCTSkip("Tab bar minimize behavior requires iOS 26.") }
		let app = launch(["-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off"])

		// Home (Recommend) minimizes on scroll down.
		let homeCollection = app.collectionViews.firstMatch
		scrollDownToMinimize(homeCollection, in: app, expectedButtonCount: 2)

		// Switching Home channel (Popular) keeps minimizing.
		homeCollection.swipeDown(velocity: .fast)
		homeCollection.swipeDown(velocity: .fast)
		expandTabBarIfNeeded(in: app, lookingFor: "Live")
		let popular = app.buttons["Popular"].firstMatch
		if popular.waitForExistence(timeout: 5) {
			tap(popular)
			scrollDownToMinimize(app.collectionViews.firstMatch, in: app, expectedButtonCount: 2)
		}

		// Live tab minimizes on scroll down.
		expandTabBarIfNeeded(in: app, lookingFor: "Live")
		tap(tab("Live", in: app))
		scrollDownToMinimize(app.collectionViews.firstMatch, in: app, expectedButtonCount: 2)

		// Open Customize Bottom Tabs and delete Live (keeps Search last).
		expandTabBarIfNeeded(in: app, lookingFor: "Mine")
		tap(tab("Mine", in: app))
		tap(app.cells.containing(.staticText, identifier: "Settings").firstMatch)
		tap(app.cells.containing(.staticText, identifier: "Appearance & Interaction").firstMatch)
		let editor = app.cells.containing(.staticText, identifier: "Customize Bottom Tabs").firstMatch
		if !editor.isHittable { app.tables.firstMatch.swipeUp() }
		tap(editor)

		let liveCell = app.cells["bottomTabs.root-tab.live"].firstMatch
		XCTAssertTrue(liveCell.waitForExistence(timeout: 5))
		liveCell.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
		let deleteButton = app.buttons["Delete"].firstMatch
		XCTAssertTrue(deleteButton.waitForExistence(timeout: 3))
		deleteButton.tap()

		expandTabBarIfNeeded(in: app, lookingFor: "Home")
		tap(tab("Home", in: app))
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		scrollDownToMinimize(app.collectionViews.firstMatch, in: app, expectedButtonCount: 2)

		// Delete Search and verify Home still minimizes to a single tab button.
		expandTabBarIfNeeded(in: app, lookingFor: "Mine")
		tap(tab("Mine", in: app))
		let searchCell = app.cells["bottomTabs.root-tab.search"].firstMatch
		XCTAssertTrue(searchCell.waitForExistence(timeout: 5))
		searchCell.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
		XCTAssertTrue(deleteButton.waitForExistence(timeout: 3))
		deleteButton.tap()

		expandTabBarIfNeeded(in: app, lookingFor: "Home")
		tap(tab("Home", in: app))
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		scrollDownToMinimize(app.collectionViews.firstMatch, in: app, expectedButtonCount: 1)

		// Restore Defaults so subsequent launches start clean, and verify minimization survives.
		expandTabBarIfNeeded(in: app, lookingFor: "Mine")
		tap(tab("Mine", in: app))
		let restore = app.cells.containing(.staticText, identifier: "Restore Defaults").firstMatch
		if !restore.isHittable { app.tables.firstMatch.swipeUp() }
		tap(restore)
		expandTabBarIfNeeded(in: app, lookingFor: "Home")
		tap(tab("Home", in: app))
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		app.collectionViews.firstMatch.swipeDown(velocity: .fast)
		scrollDownToMinimize(app.collectionViews.firstMatch, in: app, expectedButtonCount: 2)
	}

	func testHoldRateAndRestoreIconControls() throws {
		let app = try openSettingsCategory("Playback & Controls")
		let speed = app.buttons["Long-Press Speed"].firstMatch
		if !speed.isHittable { app.tables.firstMatch.swipeUp() }
		let original = try XCTUnwrap(speed.value as? String)
		tap(speed)
		XCTAssertTrue(app.buttons["Off"].firstMatch.waitForExistence(timeout: 3))
		tap(app.buttons["1.75×"].firstMatch)
		XCTAssertEqual(speed.value as? String, "1.75×")
		tap(speed)
		tap(app.buttons[original].firstMatch)
		tap(app.navigationBars["Playback & Controls"].buttons.firstMatch)
		tap(app.cells.containing(.staticText, identifier: "Appearance & Interaction").firstMatch)
		tap(app.cells.containing(.staticText, identifier: "Color").firstMatch)
		XCTAssertTrue(app.staticTexts["Restore Default App Icon"].firstMatch.waitForExistence(timeout: 4))
	}

	func testPlaybackAccelerationMenu() throws {
		let app = try openSettingsCategory("Network & Storage")
		try exerciseMenu("Acceleration Level", options: ["Aggressive", "Gentle", "Standard"], in: app)
	}

	func testSharedSettingsMenus() throws {
		let app = try openSettingsCategory("Danmaku & Subtitles")
		tap(app.cells.containing(.staticText, identifier: "Subtitles").firstMatch)
		try exerciseMenu("settings.subtitles.autoSpeechMode", options: ["Always", "When No Cloud Subtitles"], in: app)
		tap(app.navigationBars["Subtitles"].buttons.firstMatch)
		tap(app.cells.containing(.staticText, identifier: "SponsorBlock").firstMatch)
		try exerciseMenu("Sponsor", options: ["Mute Audio", "Show Skip Button"], in: app)
	}

	func testPadRotationKeepsSearchDraft() throws {
		guard UIDevice.current.userInterfaceIdiom == .pad else {
			throw XCTSkip("This rotation test covers iPad windows.")
		}
		let original = XCUIDevice.shared.orientation
		defer { XCUIDevice.shared.orientation = original }
		let app = launch(["-setup_wizard_completed_v1", "YES"])
		tap(tab("Search", in: app))
		let field = app.searchFields.firstMatch
		tap(field)
		field.typeText("Duo")
		for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
			XCUIDevice.shared.orientation = orientation
			let expectedShape = NSPredicate { element, _ in
				guard let window = element as? XCUIElement else { return false }
				return (window.frame.width > window.frame.height) == orientation.isLandscape
			}
			let rotated = XCTNSPredicateExpectation(predicate: expectedShape, object: app)
			XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 8), .completed)
			XCTAssertTrue(field.waitForExistence(timeout: 6))
			XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
			XCTAssertEqual(field.value as? String, "Duo")
			XCTAssertTrue(app.frame.contains(field.frame))
			let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
			screen.name = orientation.isLandscape ? "Landscape search" : "Portrait search"
			screen.lifetime = .keepAlways
			add(screen)
		}
	}
}

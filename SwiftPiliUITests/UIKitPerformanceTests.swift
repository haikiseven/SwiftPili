import UIKit
import XCTest

@MainActor
final class UIKitPerformanceTests: XCTestCase {
	private func home(clearCache: Bool = false) throws -> XCUIApplication {
		continueAfterFailure = false
		let app = XCUIApplication()
		var args = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-setup_wizard_completed_v1", "YES", "-clipboard_link_detection_mode", "off",
					"-home_shows_leading_video", "YES", "-detail_transition_style", "edgeSwipe",
					"-in_app_mini_player_enabled", "NO", "-uikit_perf_fixture", "YES"]
		if clearCache { args.append(contentsOf: ["-uikit_perf_clear_cache", "YES"]) }
		app.launchArguments = args
		app.launch()
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		guard hero.waitForExistence(timeout: 15), hero.isHittable else {
			XCTFail("Expected deterministic fixture Home feed with visible leading video")
			return app
		}
		return app
	}

	func testHomeScrollAndReverseWarm() throws {
		let app = try home(clearCache: false)
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		let feed = app.collectionViews["home.feedCollection"].firstMatch
		XCTAssertTrue(feed.exists)
		let options = XCTMeasureOptions()
		options.invocationOptions = [.manuallyStart, .manuallyStop]
		measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app),
						  XCTMemoryMetric(application: app)], options: options) {
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 5))
			startMeasuring()
			feed.swipeUp(velocity: .fast)
			feed.swipeDown(velocity: .fast)
			stopMeasuring()
			if !hero.isHittable { feed.swipeDown(velocity: .fast) }
		}
	}

	func testHomeScrollAndReverseCold() throws {
		let app = try home(clearCache: true)
		var warmup = true
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		let feed = app.collectionViews["home.feedCollection"].firstMatch
		XCTAssertTrue(feed.exists)
		let options = XCTMeasureOptions()
		options.iterationCount = 1
		options.invocationOptions = [.manuallyStart, .manuallyStop]
		measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app),
						  XCTMemoryMetric(application: app)], options: options) {
			// XCTest discards the first invocation. Relaunch to give the measured pass a clean cache.
			if !warmup { app.launch() }
			warmup = false
			XCTAssertTrue(hero.waitForExistence(timeout: 15))
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 5))
			startMeasuring()
			feed.swipeUp(velocity: .fast)
			feed.swipeDown(velocity: .fast)
			stopMeasuring()
		}
	}

	private func scrollFixture(_ id: String, in app: XCUIApplication) {
		let feed = app.collectionViews[id].firstMatch
		XCTAssertTrue(feed.waitForExistence(timeout: 8))
		XCTAssertTrue(feed.cells.firstMatch.waitForExistence(timeout: 5))
		let options = XCTMeasureOptions()
		options.iterationCount = 3
		measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app),
						  XCTMemoryMetric(application: app)], options: options) {
			feed.swipeUp(velocity: .fast)
			feed.swipeDown(velocity: .fast)
		}
	}

	func testDynamicsScroll() throws {
		let app = try home()
		let moments = app.buttons["Moments"].firstMatch
		XCTAssertTrue(moments.waitForExistence(timeout: 5))
		moments.tap()
		scrollFixture("fixture.dynamics", in: app)
	}

	func testCommentScroll() throws {
		let app = try home()
		app.descendants(matching: .any)["home.heroVideo"].firstMatch.tap()
		let list = app.collectionViews["fixture.comments"].firstMatch
		if !list.waitForExistence(timeout: 2) || !list.isHittable {
			let button = app.buttons["videoDetail.comments"].firstMatch
			let comments = button.exists && button.isHittable ? button : app.buttons["Top Comments"].firstMatch
			XCTAssertTrue(comments.waitForExistence(timeout: 8))
			comments.tap()
		}
		scrollFixture("fixture.comments", in: app)
	}

	func testDetailReturn() throws {
		let app = try home()
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.55))
		let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55))
		let options = XCTMeasureOptions()
		options.invocationOptions = [.manuallyStart, .manuallyStop]
		measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app)], options: options) {
			hero.tap()
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: false, timeout: 5))
			startMeasuring()
			edge.press(forDuration: 0.1, thenDragTo: end)
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 6))
			stopMeasuring()
		}
	}

	func testDetailReturnCancelledThenFinished() throws {
		let app = try home()
		let hero = app.descendants(matching: .any)["home.heroVideo"].firstMatch
		let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.55))
		let halfway = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.55))
		let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55))
		let options = XCTMeasureOptions()
		options.invocationOptions = [.manuallyStart, .manuallyStop]
		measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app)], options: options) {
			hero.tap()
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: false, timeout: 5))
			startMeasuring()
			edge.press(forDuration: 0.1, thenDragTo: halfway, withVelocity: .slow, thenHoldForDuration: 0.2)
			XCTAssertFalse(hero.isHittable)
			edge.press(forDuration: 0.1, thenDragTo: end)
			XCTAssertTrue(hero.wait(for: \.isHittable, toEqual: true, timeout: 6))
			stopMeasuring()
		}
	}

	func testSignedInLibraryTransitions() throws {
		guard #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip() }
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-clipboard_link_detection_mode", "off"]
		app.launch()
		let mine = app.tabBars.buttons["Mine"].firstMatch
		guard mine.waitForExistence(timeout: 10) else { throw XCTSkip("Requires the phone tab bar") }
		mine.tap()
		let favorites = app.buttons["Favorites"].firstMatch
		guard favorites.waitForExistence(timeout: 5) else { throw XCTSkip("Requires a signed-in library") }
		let back = {
			let button = app.navigationBars.buttons.firstMatch
			XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
			guard button.frame.midX < app.frame.width * 0.28 else {
				XCTFail("Expected a leading navigation button")
				return
			}
			button.tap()
		}
		let options = XCTMeasureOptions()
		options.iterationCount = 2
		measure(metrics: [XCTHitchMetric(application: app)], options: options) {
			favorites.tap()
			XCTAssertTrue(app.navigationBars["Favorites"].firstMatch.waitForExistence(timeout: 5))
			let folder = app.buttons["favoriteFolder.open"].firstMatch
			if folder.waitForExistence(timeout: 5), folder.isHittable {
				folder.tap()
				XCTAssertTrue(app.buttons["favoriteDetail.playAll"].firstMatch.waitForExistence(timeout: 5))
				back()
			}
			back()
			for name in ["History", "Watch Later", "My Bangumi", "Downloads"] {
				let item = app.buttons[name].firstMatch
				XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5))
				item.tap()
				XCTAssertTrue(app.navigationBars[name == "History" ? "Watch History" : name].firstMatch.waitForExistence(timeout: 5))
				back()
			}
			let settings = app.cells.containing(.staticText, identifier: "Settings").firstMatch
			if !settings.isHittable { app.swipeUp() }
			settings.tap()
			XCTAssertTrue(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 5))
			back()
			if !favorites.isHittable { app.swipeDown() }
		}
	}

	func testIdleHome() throws {
		let app = try home()
		let options = XCTMeasureOptions()
		options.iterationCount = 3
		measure(metrics: [XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
			Thread.sleep(forTimeInterval: 5)
		}
		XCTAssertEqual(app.state, .runningForeground)
	}
}

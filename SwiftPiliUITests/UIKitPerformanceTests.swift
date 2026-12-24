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

import CoreVideo
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Issue #5 Feedback & iPad Transition")
struct Issue5FeedbackTests {

	private func makeIsolatedDefaults() -> UserDefaults {
		let suite = "Issue5FeedbackTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		return defaults
	}

	// MARK: - 1. Scrim Decoupling & Duo Cover Display Bleed

	@Test func bottomChromeScrimStaysFullWidthWhileControlsInsetHorizontally() {
		let chrome = PlayerBottomChromeView(frame: CGRect(x: 0, y: 0, width: 420, height: 240))
		let layout = PlayerBottomChromeLayout(insets: .zero, fullscreen: false, seekable: true, mountsSeekStrip: false)
		chrome.configure(layout: layout, leading: [], trailing: [])
		chrome.controlHorizontalInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 64)
		chrome.layoutIfNeeded()

		let expectedMaxX: CGFloat = 420 - 64 - 12
		#expect(chrome.bounds.width == 420)
		#expect(chrome.buttons.frame.minX == 12)
		#expect(chrome.buttons.frame.maxX == expectedMaxX)
		#expect(chrome.readout.frame.minX == 12)
		#expect(chrome.readout.frame.maxX == expectedMaxX)
	}

	@Test func duoCoverBleedRatioInterpolatesHorizontalInsetsAndClamps() {
		let defaults = makeIsolatedDefaults()
		#expect(PlayerPlaybackPreferences.duoCoverPlayerBleedRatio(from: defaults) == 1.0)

		let safe = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 60)
		let fullBleed = PlayerPlaybackPreferences.duoCoverHorizontalInsets(safeArea: safe, bleedRatio: 1.0)
		let halfBleed = PlayerPlaybackPreferences.duoCoverHorizontalInsets(safeArea: safe, bleedRatio: 0.5)
		let noBleed = PlayerPlaybackPreferences.duoCoverHorizontalInsets(safeArea: safe, bleedRatio: 0.0)

		#expect(fullBleed.right == 0)
		#expect(halfBleed.right == 30)
		#expect(noBleed.right == 60)

		PlayerPlaybackPreferences.setDuoCoverPlayerBleedRatio(1.8, in: defaults)
		#expect(PlayerPlaybackPreferences.duoCoverPlayerBleedRatio(from: defaults) == 1.0)
		PlayerPlaybackPreferences.setDuoCoverPlayerBleedRatio(-0.4, in: defaults)
		#expect(PlayerPlaybackPreferences.duoCoverPlayerBleedRatio(from: defaults) == 0.0)
	}

	@Test func canvasCoverPlayerInsetsOnlyApplyOnFoldingWithoutSinglePane() {
		let safe = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 64)
		let foldingCanvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, folding: true)
		#expect(foldingCanvas.coverPlayerInsets(bleedRatio: 1.0) == .zero)
		#expect(foldingCanvas.coverPlayerInsets(bleedRatio: 0.0).right == 64)
		#expect(foldingCanvas.coverPlayerInsets(bleedRatio: 0.5).right == 32)

		let nonFoldingCanvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, folding: false)
		#expect(nonFoldingCanvas.coverPlayerInsets(bleedRatio: 0.0) == .zero)

		let singlePaneCanvas = VideoDetailLayoutMetrics.Canvas(
			safeArea: safe,
			singlePane: CGRect(x: 0, y: 0, width: 320, height: 600),
			folding: true
		)
		#expect(singlePaneCanvas.coverPlayerInsets(bleedRatio: 0.0) == .zero)
	}

	@Test func liveStandardLayoutKeepsBodyFullWidthWhilePlayerUsesBleedInsets() {
		let safe = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 64)
		let playerInsets = PlayerPlaybackPreferences.duoCoverHorizontalInsets(safeArea: safe, bleedRatio: 0.0)
		let layout = LiveRoomStandardLayout(
			size: CGSize(width: 400, height: 700),
			wide: false,
			compactPlayerHeight: 225,
			portrait: false,
			heights: LiveRoomStandardHeights(header: 80, input: 44),
			hasInfo: true,
			offline: false,
			loggedIn: true,
			focused: false,
			safeHorizontalInsets: .zero,
			playerHorizontalInsets: playerInsets
		)

		#expect(layout.player.width == 336)
		#expect(layout.header.width == 400)
		#expect(layout.panel.width == 400)
	}

	// MARK: - 2. Live Immersive Mode & Landscape Layout

	@Test func liveImmersiveModeResolutionRespectsPreference() {
		// Default: portraitOnly
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: true, offline: false,
			preference: .portraitOnly, compactImmersiveEligible: true
		) == .immersive)
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: false, offline: false,
			preference: .portraitOnly, compactImmersiveEligible: true
		) == .compact)

		// Always immersive: both portrait and landscape compact enter immersive
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: false, offline: false,
			preference: .alwaysImmersive, compactImmersiveEligible: true
		) == .immersive)
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: true, offline: false,
			preference: .alwaysImmersive, compactImmersiveEligible: true
		) == .immersive)

		// Standard: disables auto-immersive even for portrait streams
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: true, offline: false,
			preference: .standard, compactImmersiveEligible: true
		) == .compact)

		// Wide & offline always override
		#expect(LiveRoomStageState.Mode.resolve(
			wide: true, portraitFraming: true, offline: false,
			preference: .alwaysImmersive, compactImmersiveEligible: true
		) == .wide)
		#expect(LiveRoomStageState.Mode.resolve(
			wide: false, portraitFraming: true, offline: true,
			preference: .alwaysImmersive, compactImmersiveEligible: true
		) == .compact)
	}

	@Test func landscapeImmersiveOuterLayoutPlaces16By9VideoInUpperRegionWithoutFill() {
		let state = LiveRoomStageState()
		let outer = state.outerLayout(
			size: CGSize(width: 390, height: 844),
			insets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
			window: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
			windowHeight: 844,
			immersive: true,
			wide: false,
			portrait: false,
			hasInfo: true,
			offline: false,
			loggedIn: true,
			transport: true,
			videoAspectRatio: 16.0 / 9.0,
			compactHeight: { _ in 220 }
		)

		#expect(outer.standard == nil)
		#expect(!outer.immersiveFillsFrame)
		#expect(outer.frame.width == 390)
		#expect(abs(outer.frame.height - (390 / (16.0 / 9.0)).rounded()) <= 1)
		#expect(outer.frame.minY >= outer.safeArea.topOverlayPadding)
		#expect(outer.frame.maxY < 844 * 0.65)
	}

	// MARK: - 3. Full-Screen Swipe Back Policy

	@Test func fullScreenSwipeBackDefaultsToDisabledAndFiltersGestures() {
		let defaults = makeIsolatedDefaults()
		#expect(!PlayerPlaybackPreferences.fullScreenSwipeBackEnabled(from: defaults))
		PlayerPlaybackPreferences.setFullScreenSwipeBackEnabled(true, in: defaults)
		#expect(PlayerPlaybackPreferences.fullScreenSwipeBackEnabled(from: defaults))

		#expect(FullScreenSwipeBackPolicy.isHorizontalPopVelocity(CGPoint(x: 400, y: 100), isRTL: false))
		#expect(!FullScreenSwipeBackPolicy.isHorizontalPopVelocity(CGPoint(x: -400, y: 0), isRTL: false))
		#expect(!FullScreenSwipeBackPolicy.isHorizontalPopVelocity(CGPoint(x: 200, y: 300), isRTL: false))
		#expect(FullScreenSwipeBackPolicy.isHorizontalPopVelocity(CGPoint(x: -400, y: 50), isRTL: true))

		let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		let slider = UISlider()
		let content = UIView()
		container.addSubview(slider)
		container.addSubview(content)
		#expect(FullScreenSwipeBackPolicy.blocksTouch(on: slider, inside: container))
		#expect(!FullScreenSwipeBackPolicy.blocksTouch(on: content, inside: container))

		let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
		scroll.contentSize = CGSize(width: 900, height: 100)
		scroll.contentOffset = .zero
		#expect(FullScreenSwipeBackPolicy.isScrollViewAtLeadingEdge(scroll, isRTL: false))
		scroll.contentOffset = CGPoint(x: 40, y: 0)
		#expect(!FullScreenSwipeBackPolicy.isScrollViewAtLeadingEdge(scroll, isRTL: false))
	}

	// MARK: - 4. Double-Tap Feed Tab Refresh

	@Test func doubleTapAtRootTriggersRefreshOnlyForBrowseTabsAndNotAfterPopToRoot() {
		let coordinator = AppCoordinator()
		let session = AppSceneSession(coordinator: coordinator)

		// Single re-tap at root -> scroll to top only
		coordinator.handleTabReselect(.home, now: 10.0)
		session.syncScrollTick()
		#expect(coordinator.scrollToTopTick == 1)
		#expect(coordinator.refreshTick == 0)
		#expect(session.refreshTick(for: .tab(.home)) == 0)

		// Rapid second tap within 0.32s -> refresh! (scrollToTopTick also increments monotonically)
		coordinator.handleTabReselect(.home, now: 10.20)
		session.syncScrollTick()
		#expect(coordinator.scrollToTopTick == 2)
		#expect(coordinator.refreshTick == 1)
		#expect(session.refreshTick(for: .tab(.home)) == 1)

		// Immediate 3rd tap must NOT trigger another refresh (restarts scroll-to-top cycle)
		coordinator.handleTabReselect(.home, now: 10.30)
		#expect(coordinator.refreshTick == 1)
		#expect(coordinator.scrollToTopTick == 3)

		// Slow tap (> 0.32s) -> scroll to top only
		coordinator.handleTabReselect(.home, now: 11.00)
		#expect(coordinator.refreshTick == 1)
		#expect(coordinator.scrollToTopTick == 4)

		// Non-empty stack: first tap pops to root; immediate second tap only scrolls to top (no accidental refresh)
		coordinator.navigate(to: .userSpace(42))
		#expect(!coordinator.stack(for: .home).isEmpty)
		coordinator.handleTabReselect(.home, now: 12.00)
		#expect(coordinator.stack(for: .home).isEmpty)
		#expect(coordinator.refreshTick == 1)
		coordinator.handleTabReselect(.home, now: 12.15)
		#expect(coordinator.refreshTick == 1)
		#expect(coordinator.scrollToTopTick == 5)

		// Dynamics & Live also support double-tap refresh
		coordinator.select(.tab(.dynamics))
		coordinator.handleTabReselect(.dynamics, now: 20.00)
		coordinator.handleTabReselect(.dynamics, now: 20.20)
		session.syncScrollTick()
		#expect(coordinator.refreshTick == 2)
		#expect(session.refreshTick(for: .tab(.dynamics)) == 2)

		coordinator.select(.tab(.live))
		coordinator.handleTabReselect(.live, now: 30.00)
		coordinator.handleTabReselect(.live, now: 30.20)
		session.syncScrollTick()
		#expect(coordinator.refreshTick == 3)
		#expect(session.refreshTick(for: .tab(.live)) == 3)

		// Non-browse tab (.mine) never triggers refreshTick
		coordinator.select(.tab(.mine))
		coordinator.handleTabReselect(.mine, now: 40.00)
		coordinator.handleTabReselect(.mine, now: 40.15)
		#expect(coordinator.refreshTick == 3)
	}

	// MARK: - 5. iPad Detail Cover Dismissal & Backup Keys

	@Test func detailCoverProvidesDismissAnimatorWhenNotUsingZoom() {
		let cover = DetailCoverNavigationController()
		#expect(cover.animationController(forDismissed: cover) != nil)
		#expect(cover.animationController(forDismissed: UIViewController()) == nil)
	}

	@Test func coverFollowsControlsOnlyInUprightCoverLayout() {
		let portrait = CGSize(width: 360, height: 540)
		let landscape = CGSize(width: 540, height: 360)
		let hide = DuoAdaptiveStatusBarController.hidesStatus(enabled:cover:size:controlsHidden:)
		#expect(hide(true, true, portrait, true))
		#expect(!hide(true, true, portrait, false))
		#expect(!hide(true, true, landscape, true))
		#expect(!hide(true, false, portrait, true))
		#expect(!hide(false, true, portrait, true))
	}

	@Test func innerDisplayStatusBarHidesIndependentlyOfControlsAndCoverMode() {
		let unfolded = CGSize(width: 951, height: 669)
		let hide = DuoAdaptiveStatusBarController.hidesStatus(
			coverEnabled:innerEnabled:cover:inner:size:controlsHidden:
		)
		#expect(hide(false, true, false, true, unfolded, false))
		#expect(hide(false, true, true, true, unfolded, false))
		#expect(hide(false, true, true, true, unfolded, true))
		#expect(!hide(true, false, true, true, unfolded, true))
		#expect(!hide(false, true, false, false, unfolded, true))
		#expect(!hide(false, true, true, true, .zero, true))
	}

	@Test func seekScrubHapticsThrottleTicksAndFireOnceAtEachBoundary() {
		var haptics = SeekScrubHaptics(position: 100, timestamp: 1.0, progress: 0.5)
		#expect(haptics.advance(position: 104, timestamp: 1.05, progress: 0.52) == .none)
		#expect(haptics.advance(position: 112, timestamp: 1.02, progress: 0.56) == .none)
		#expect(haptics.advance(position: 112, timestamp: 1.06, progress: 0.56) == .tick)
		#expect(haptics.advance(position: 118, timestamp: 1.12, progress: 0.59) == .none)
		#expect(haptics.advance(position: 124, timestamp: 1.12, progress: 0.62) == .tick)
		#expect(haptics.advance(position: 200, timestamp: 1.13, progress: 1.0) == .boundary)
		#expect(haptics.advance(position: 210, timestamp: 1.25, progress: 1.0) == .none)
		#expect(haptics.advance(position: 185, timestamp: 1.32, progress: 0.92) == .tick)
		#expect(haptics.advance(position: 0, timestamp: 1.33, progress: 0.0) == .boundary)
		#expect(haptics.advance(position: -10, timestamp: 1.45, progress: 0.0) == .none)
	}

	@Test func gestureSettingsSurviveTogglingAndRejectBadImports() throws {
		typealias Prefs = PlayerPlaybackPreferences
		let defaults = makeIsolatedDefaults()
		let page = SettingsCategoryController(screen: .category(.playbackBehavior))
		let first = page.gestureSection(defaults: defaults)
		let snapshot = PlayerStagePreferences.Snapshot(defaults)
		#expect(!snapshot.coverFollowsControls && snapshot.doubleTapStep == nil && snapshot.resistance == .standard)
		guard first.rows.count == 2, case let .toggle(_, enable) = first.rows[0].control else {
			Issue.record("Unexpected initial gesture settings")
			return
		}
		enable(true)
		let enabled = page.gestureSection(defaults: defaults)
		guard enabled.rows.count == 3, case let .menu(steps) = enabled.rows[1].control,
			  case let .menu(levels) = enabled.rows[2].control else {
			Issue.record("Missing skip interval or resistance")
			return
		}
		#expect(steps.count == 4 && levels.count == 4)
		#expect(PlayerStagePreferences.Snapshot(defaults).doubleTapStep == 10)
		steps.last?.select()
		levels.last?.select()
		enable(false)
		#expect(PlayerStagePreferences.Snapshot(defaults).doubleTapStep == nil)
		enable(true)
		#expect(PlayerStagePreferences.Snapshot(defaults).doubleTapStep == 30)
		#expect(PlayerStagePreferences.Snapshot(defaults).resistance == .strong)
		defaults.set(900, forKey: Prefs.doubleTapSecondsKey)
		defaults.set("unknown", forKey: Prefs.seekResistanceKey)
		#expect(PlayerStagePreferences.Snapshot(defaults).doubleTapStep == 10)
		#expect(PlayerStagePreferences.Snapshot(defaults).resistance == .standard)
		#expect(SettingsSearchCatalog.search("快进快退").first?.id == "playback.doubleTapSeek")
		#expect(SettingsSearchCatalog.search("阻尼").first?.id == "playback.resistance")
		#expect(SettingsSearchCatalog.search("hide status bar").first?.id == "appearance.duoCoverPlayer")
	}

	@Test func backupStoreIncludesNewPreferenceKeys() {
		let keys = AppConfigurationBackupStore.allowedPreferenceKeys
		#expect(keys.contains(PlayerPlaybackPreferences.duoCoverPlayerBleedRatioKey))
		#expect(keys.contains(PlayerPlaybackPreferences.duoCoverAdaptiveStatusBarKey))
		#expect(keys.contains(PlayerPlaybackPreferences.coverFollowsControlsKey))
		#expect(keys.contains(PlayerPlaybackPreferences.innerHidesStatusBarKey))
		#expect(keys.contains(PlayerPlaybackPreferences.doubleTapSeekKey))
		#expect(keys.contains(PlayerPlaybackPreferences.doubleTapSecondsKey))
		#expect(keys.contains(PlayerPlaybackPreferences.seekResistanceKey))
		#expect(keys.contains(PlayerPlaybackPreferences.liveImmersiveModeKey))
		#expect(keys.contains(PlayerPlaybackPreferences.fullScreenSwipeBackEnabledKey))
	}

	// MARK: - 6. Duo Cover Polish: Live Tags, 2-Mode Layout, Side Rail, Bezel & Adaptive Status Bar

	@Test func liveListHeaderFadesOnlyTheTrailingEdgeWithoutMaskingTheTabStrip() throws {
		for rtl in [false, true] {
			let header = LiveListHeader(frame: CGRect(x: 0, y: 0, width: 420, height: 60))
			header.configure(section: .recommended, areas: [], loggedIn: true)
			let primary = try #require(header.arrangedSubviews.first as? UIStackView)
			let tabs = try #require(primary.arrangedSubviews.first)
			tabs.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
			header.layoutIfNeeded()
			let fade = try #require(tabs.layer.sublayers?.last as? CAGradientLayer)
			#expect(tabs.layer.mask == nil && !fade.isHidden)
			#expect(tabs.bounds.width > 100 && fade.frame.height >= 40)
			#expect(fade.frame.width == 20 && fade.frame.height == tabs.bounds.height)
			#expect(rtl ? fade.frame.minX == 0 : fade.frame.maxX == tabs.bounds.maxX)
			let colors = try #require(fade.colors as? [CGColor])
			#expect(colors.map(\.alpha) == (rtl ? [1, 0] : [0, 1]))
			header.configure(section: .recommended, areas: [], loggedIn: true, showsInlineAreas: false)
			header.layoutIfNeeded()
			#expect(fade.isHidden)
		}
	}

	@Test func duoCoverModePreferenceMapsTwoModesAndAdaptiveStatusBarDefaultsOn() {
		let defaults = makeIsolatedDefaults()
		#expect(PlayerPlaybackPreferences.duoCoverPlayerMode(from: defaults) == .fullWidth)
		#expect(PlayerPlaybackPreferences.duoCoverAdaptiveStatusBar(from: defaults) == true)

		PlayerPlaybackPreferences.setDuoCoverPlayerMode(.sideRail, in: defaults)
		#expect(PlayerPlaybackPreferences.duoCoverPlayerMode(from: defaults) == .sideRail)
		#expect(PlayerPlaybackPreferences.duoCoverPlayerBleedRatio(from: defaults) == 0.0)

		PlayerPlaybackPreferences.setDuoCoverPlayerBleedRatio(0.75, in: defaults)
		#expect(PlayerPlaybackPreferences.duoCoverPlayerMode(from: defaults) == .fullWidth)

		PlayerPlaybackPreferences.setDuoCoverAdaptiveStatusBar(false, in: defaults)
		#expect(PlayerPlaybackPreferences.duoCoverAdaptiveStatusBar(from: defaults) == false)
	}

	@Test func duoCoverBezelGeometryComputesClearanceNearCornerAndZeroAboveCurve() {
		let aboveCurve = DuoCoverBezelGeometry.minimumEdgeInset(
			bottomOffset: 240,
			elementCornerRadius: AppRadius.panel
		)
		#expect(aboveCurve == 0)

		let restingBottom = DuoCoverBezelGeometry.minimumBottomOffset(
			horizontalMargin: 16,
			elementCornerRadius: AppRadius.panel
		)
		#expect(restingBottom >= 10)
		#expect(restingBottom < 30)

		let cornerEdge = DuoCoverBezelGeometry.minimumEdgeInset(
			bottomOffset: 4,
			elementCornerRadius: 24
		)
		#expect(cornerEdge > 12)
	}

	@Test func sideRailColumnLayoutAlignsToZeroBleedPlayerWidth() {
		let safe = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 78)
		let canvas = VideoDetailLayoutMetrics.Canvas(safeArea: safe, folding: true)
		#expect(canvas.usesCoverSideRail(mode: .sideRail))
		#expect(!canvas.usesCoverSideRail(mode: .fullWidth))

		let sideInsets = canvas.coverPlayerInsets(bleedRatio: DuoCoverPlayerMode.sideRail.bleedRatio)
		let layout = VideoDetailColumnController.Layout(
			compactTop: 0,
			expandedInset: 240,
			visibleInset: 240,
			bottomInset: 0,
			hasPlaylist: false,
			compactSideInsets: sideInsets,
			usesCoverSideRail: true
		)
		let frame = layout.frame(in: CGRect(x: 0, y: 0, width: 466, height: 678), rtl: false)
		#expect(frame.minX == 0)
		#expect(frame.width == 388)

		let offline = OfflinePlayerLayout(
			containerSize: CGSize(width: 466, height: 678),
			isSplit: false,
			isPortraitContent: false,
			isCondensed: false,
			videoAspectRatio: 16.0 / 9.0,
			topSafeArea: 0,
			immersiveSize: nil,
			canvas: canvas,
			duoCoverBleedRatio: DuoCoverPlayerMode.sideRail.bleedRatio
		)
		#expect(offline.usesCoverSideRail)
		#expect(offline.playerFrame.width == 388)
		#expect(offline.metadataFrame(in: CGRect(x: 0, y: 0, width: 466, height: 678), rightToLeft: false).width == 388)
	}

	@Test func duoAdaptiveStatusBarLuminancePolicyAppliesHysteresisAndSamplesPixelBuffers() throws {
		// Bright luminance flips to darkContent once hold interval elapsed
		#expect(DuoStatusBarLuminancePolicy.nextStyle(current: .lightContent, luminance: 0.78, elapsedSinceFlip: 0.8) == .darkContent)
		// Too soon since last flip stays put
		#expect(DuoStatusBarLuminancePolicy.nextStyle(current: .lightContent, luminance: 0.78, elapsedSinceFlip: 0.2) == .lightContent)
		// Middle gray stays in hysteresis band
		#expect(DuoStatusBarLuminancePolicy.nextStyle(current: .darkContent, luminance: 0.52, elapsedSinceFlip: 1.0) == .darkContent)
		#expect(DuoStatusBarLuminancePolicy.nextStyle(current: .lightContent, luminance: 0.52, elapsedSinceFlip: 1.0) == .lightContent)
		// Dark luminance flips back to lightContent
		#expect(DuoStatusBarLuminancePolicy.nextStyle(current: .darkContent, luminance: 0.22, elapsedSinceFlip: 0.8) == .lightContent)

		// Sample a solid white BGRA CVPixelBuffer -> luminance near 1.0
		var pixelBuffer: CVPixelBuffer?
		let status = CVPixelBufferCreate(
			kCFAllocatorDefault,
			64,
			36,
			kCVPixelFormatType_32BGRA,
			nil,
			&pixelBuffer
		)
		#expect(status == kCVReturnSuccess)
		let buffer = try #require(pixelBuffer)
		CVPixelBufferLockBaseAddress(buffer, [])
		if let base = CVPixelBufferGetBaseAddress(buffer) {
			let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
			memset(base, 255, bytesPerRow * 36)
		}
		CVPixelBufferUnlockBaseAddress(buffer, [])

		let whiteLuma = try #require(
			DuoStatusBarLuminancePolicy.averageLuminance(
				of: buffer,
				normalizedRect: CGRect(x: 0.8, y: 0, width: 0.2, height: 0.7)
			)
		)
		#expect(whiteLuma > 0.98)

		CVPixelBufferLockBaseAddress(buffer, [])
		if let base = CVPixelBufferGetBaseAddress(buffer) {
			let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
			memset(base, 0, bytesPerRow * 36)
		}
		CVPixelBufferUnlockBaseAddress(buffer, [])

		let blackLuma = try #require(
			DuoStatusBarLuminancePolicy.averageLuminance(
				of: buffer,
				normalizedRect: CGRect(x: 0.8, y: 0, width: 0.2, height: 0.7)
			)
		)
		#expect(blackLuma < 0.02)
	}
}

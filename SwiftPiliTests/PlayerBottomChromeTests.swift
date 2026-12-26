import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct PlayerBottomChromeTests {
	@Test func hiddenControlsIgnoreAlreadyQueuedStripAndResizeWork() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = UIViewController()
		window.isHidden = false
		let controls = PlayerControlsContainer(frame: window.bounds)
		window.rootViewController?.view.addSubview(controls)
		defer {
			controls.reset()
			window.isHidden = true
		}
		let player = PlayerViewModel.shared
		var refreshes = 0
		let input = SeekStripRuntime.Lifecycle(
			runtime: controls.seekRuntime, player: player, energyEnabled: false, mounted: true,
			clock: .init(player: player, active: false, seeking: false, scale: 2),
			refresh: { refreshes += 1 }
		)
		controls.bottom.mount.bind(input, to: controls.bottom)
		controls.setControlsVisible(false)
		controls.bottom.mount.resize(390)
		for _ in 0..<10 { await Task.yield() }
		#expect(refreshes == 0)
		controls.setControlsVisible(true)
		controls.bottom.mount.bind(input, to: controls.bottom)
		for _ in 0..<30 where refreshes == 0 { await Task.yield() }
		#expect(refreshes == 1)
	}

	@Test func onlyFullscreenTransportReservesAStripForMediaOrLoadingCapsule() {
		func layout(transport: Bool = true, fullscreen: Bool = true, seekable: Bool = true,
					owner: Bool = true, url: Bool = true, capsule: Bool = false) -> PlayerBottomChromeLayout? {
			.resolve(insets: .zero, showsTransport: transport, fullscreen: fullscreen,
					 seekable: seekable, isOwner: owner, hasURL: url, loadingCapsule: capsule)
		}
		#expect(layout(transport: false) == nil)
		#expect(layout(fullscreen: false)?.seekHeight == 0)
		#expect(layout(seekable: false)?.seekHeight == 0)
		#expect(layout(owner: false, capsule: true)?.seekHeight == 0)
		#expect(layout(url: false)?.seekHeight == 0)
		#expect(layout(url: false, capsule: true)?.seekHeight == CompactSeekBar.rowHeight)
		#expect(layout()?.seekHeight == CompactSeekBar.rowHeight)
	}

	@Test func mountedStripReusesItsBarUntilSourceChangesAndCancelsRetiredTouches() throws {
		let view = PlayerBottomChromeView(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
		let layout = PlayerBottomChromeLayout(insets: .init(top: 0, bottom: 12, horizontal: 24),
											  fullscreen: true, seekable: true, mountsSeekStrip: true)
		view.configure(layout: layout, leading: [], trailing: [])
		func source(_ load: Int) -> PlayerBarScrub.Source {
			.init(owner: "test", generation: 1, load: load, backend: ObjectIdentifier(view), runtime: 1)
		}
		var commits = 0
		var cancellations = 0
		var bar = CompactSeekBar.Configuration(onCommit: { commits += 1 }, onCancel: { cancellations += 1 })
		view.updateStrip(.init(bar: bar, source: nil))
		view.layoutIfNeeded()
		let point = CGPoint(x: 80, y: 160)
		let loading = try #require(view.seekBar)
		#expect(loading.frame == CGRect(x: 24, y: 146, width: 352, height: 24))
		#expect(loading.accessibilityElementsHidden && view.hitTest(point, with: nil) == nil)

		view.updateStrip(.init(bar: bar, source: source(1)))
		view.layoutIfNeeded()
		let first = try #require(view.seekBar)
		#expect(loading.superview == nil && first.isAccessibilityElement)
		#expect(view.hitTest(point, with: nil) === first)
		#expect(first.frame.minY == view.readout.frame.maxY && first.frame.maxY == view.buttons.frame.minY)
		first.accessibilityIncrement()
		#expect(commits == 1)
		first.scrub(to: 100, upward: 0)
		bar.scrubbing = true
		view.updateStrip(.init(bar: bar, source: source(1)))
		#expect(view.seekBar === first && cancellations == 0)
		bar.scrubbing = false
		view.updateStrip(.init(bar: bar, source: source(2)))
		view.layoutIfNeeded()
		first.finishDrag()
		first.accessibilityIncrement()
		#expect(first.superview == nil && cancellations == 1 && commits == 1)
		let second = try #require(view.seekBar)
		second.scrub(to: 40, upward: 0)
		view.reset()
		second.finishDrag()
		#expect(cancellations == 2 && commits == 1)
		#expect(view.seekBar == nil && view.hitTest(point, with: nil) == nil)
	}

	@Test func previewFollowsClampedProgressWithoutInterceptingStageGestures() throws {
		let view = PlayerBottomChromeView(frame: CGRect(x: 0, y: 0, width: 400, height: 320))
		let layout = PlayerBottomChromeLayout(insets: .zero, fullscreen: true, seekable: true, mountsSeekStrip: true)
		view.configure(layout: layout, leading: [], trailing: [])
		var strip = PlayerBottomChromeView.Strip(bar: .init(scrubbing: true), source: nil,
												 preview: PlayerScrubPreviewBubble(player: .shared, seekTime: 0))
		view.updateStrip(strip)
		view.layoutIfNeeded()
		let bubble = try #require(view.preview)
		#expect(bubble.frame.midX == 100 && bubble.frame.maxY == view.buttons.frame.minY - 54)
		#expect(view.hitTest(bubble.center, with: nil) == nil)
		strip.bar.progress = 1
		strip.containerHeight = 120
		strip.topClearance = 54
		view.updateStrip(strip)
		view.layoutIfNeeded()
		#expect(view.preview === bubble && bubble.frame.midX == 300)
		#expect(bubble.frame.maxY == view.buttons.frame.minY - 28)
		strip.containerHeight = strip.topClearance + 44 + 10 + bubble.bounds.height + 40
		view.updateStrip(strip)
		view.layoutIfNeeded()
		let expectedButtonY: CGFloat = view.bounds.height - 44 - 10 - 8
		#expect(view.buttons.frame.minY == expectedButtonY)
		#expect(bubble.frame.maxY == view.buttons.frame.minY - 40)
		view.bounds.size.width = 160
		bubble.configure(style: .strip, target: 60, duration: 900, title: String(repeating: "Chapter", count: 8),
						 image: UIImage(), aspect: 2, fullscreen: true, speed: 1, accent: .orange)
		view.layoutIfNeeded()
		#expect(bubble.frame.midX == 80)
		#expect(bubble.frame.minX >= 0 && bubble.frame.maxX <= view.bounds.width)
		strip.preview = nil
		view.updateStrip(strip)
		#expect(bubble.superview == nil && view.seekBar != nil)
		view.configure(layout: .init(insets: .zero, fullscreen: false, seekable: true, mountsSeekStrip: false),
					   leading: [], trailing: [])
		#expect(view.seekBar == nil)
	}

	@Test func inlineAndFullscreenShareTheSameTimeAndButtonViews() {
		let view = PlayerBottomChromeView(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
		let row = view.readout
		let buttons = view.buttons
		row.configure(.finite(elapsed: "0:23", duration: "12:34:56"), mode: .vod,
					  seeking: false, reserveHeight: false, accent: .orange)
		let insets = PlayerChromeInsets(top: 0, bottom: 12, horizontal: 24)
		func render(fullscreen: Bool, seekable: Bool, strip: Bool) {
			let layout = PlayerBottomChromeLayout(insets: insets, fullscreen: fullscreen,
												  seekable: seekable, mountsSeekStrip: strip)
			view.configure(layout: layout, leading: [], trailing: [])
			view.layoutIfNeeded()
		}

		render(fullscreen: false, seekable: true, strip: false)
		#expect(buttons.frame == CGRect(x: 36, y: 158, width: 328, height: 44))
		#expect(row.frame.maxY == buttons.frame.minY && row.frame.width == 328)
		render(fullscreen: true, seekable: true, strip: true)
		#expect(buttons.frame == CGRect(x: 24, y: 170, width: 352, height: 44))
		#expect(row.frame.maxY == buttons.frame.minY - CompactSeekBar.rowHeight)
		#expect(row.frame.minX == 24 && row.frame.width == 352)
		#expect(view.hitTest(CGPoint(x: 80, y: 160), with: nil) == nil)
		render(fullscreen: true, seekable: true, strip: false)
		#expect(row.frame.maxY == buttons.frame.minY)
		row.configure(.live(networkSpeed: nil), mode: .live, seeking: false, reserveHeight: true, accent: .orange)
		render(fullscreen: false, seekable: false, strip: false)
		#expect(row.frame.height >= 21 && row.frame.maxY == 170)
		#expect(view.readout === row && view.buttons === buttons)
	}

	@Test func scrimAndButtonGapsPassThroughAndResetRetiresActions() throws {
		let view = PlayerBottomChromeView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
		let gradient = try #require(view.layer as? CAGradientLayer)
		let locations: [NSNumber] = [0, 0.14, 0.30, 0.54, 0.72, 0.86, 1]
		#expect(gradient.locations == locations)
		let colors = try #require(gradient.colors as? [CGColor])
		let alphas: [CGFloat] = [0.46, 0.12, 0, 0, 0.18, 0.38, 0.56]
		#expect(colors.count == alphas.count)
		for (color, alpha) in zip(colors, alphas) {
			#expect(abs(color.alpha - alpha) < 0.0001)
		}
		var taps = 0
		let item = PlayerChromeItem(id: "player.playPause", label: "Play", symbol: "play.fill",
									style: .transport, canCollapse: false, action: .tap { taps += 1 })
		let layout = PlayerBottomChromeLayout(insets: .zero, fullscreen: false, seekable: true, mountsSeekStrip: false)
		view.semanticContentAttribute = .forceLeftToRight
		view.buttons.semanticContentAttribute = .forceLeftToRight
		view.configure(layout: layout, leading: [item], trailing: [])
		view.layoutIfNeeded()
		let center = CGPoint(x: 34, y: view.buttons.frame.midY)
		let button = try #require(view.hitTest(center, with: nil) as? UIButton)
		#expect(button.accessibilityIdentifier == item.id && button.bounds.width == 44)
		#expect(view.hitTest(CGPoint(x: 160, y: center.y), with: nil) == nil)
		#expect(view.hitTest(CGPoint(x: 34, y: view.readout.frame.midY), with: nil) == nil)
		#expect(view.hitTest(CGPoint(x: 34, y: 50), with: nil) == nil)
		button.sendActions(for: .touchUpInside)
		#expect(taps == 1)
		view.reset()
		button.sendActions(for: .touchUpInside)
		#expect(taps == 1 && view.hitTest(center, with: nil) == nil)
		#expect(view.readout.isHidden && view.buttons.isHidden)
	}

	@Test func hiddenClockOnlyTracksActiveScrubsOrAccessibilityAndRejectsRetiredLeases() {
		let player = PlayerViewModel.shared
		let route = player.routeOwnership
		let saved = (route.ownerKey, route.ownerLeaseGeneration, route.activeSceneID, player.session.mode,
					 player.showControls, player.duration)
		defer {
			route.ownerKey = saved.0
			route.ownerLeaseGeneration = saved.1
			route.activeSceneID = saved.2
			player.session.mode = saved.3
			player.showControls = saved.4
			player.duration = saved.5
		}
		let scene = UUID()
		let lease = route.claimOwnership(owner: "bottom-chrome", sceneID: scene).lease
		let scope = PlayerBottomChromeOwner(owner: lease.owner, lease: lease, sceneID: scene,
											receipt: nil, hostIdentity: nil)
		let gesture = PlayerGestureDisplay()
		func source(accessible: Bool = false) -> PlayerTransportTimeRow {
			PlayerTransportTimeRow(player: player, owner: scope, gestureDisplay: gesture,
								   showNetworkSpeed: true, accessibilityEnabled: accessible,
								   localeIdentifier: "en", accent: .orange, reduceMotion: true)
		}
		player.session.mode = .vod
		player.duration = 120
		player.showControls = false
		let row = source()
		#expect(row.trackedSample().value == nil)
		#expect(source(accessible: true).trackedSample().value != nil)
		gesture.scrub(fraction: 0.25, duration: 120)
		#expect(row.trackedSample().value == .finite(elapsed: "0:30", duration: "2:00"))
		gesture.scrub(fraction: 0.75, duration: 120)
		#expect(row.trackedSample().value == .finite(elapsed: "1:30", duration: "2:00"))
		gesture.cancelSeek()
		#expect(row.trackedSample().value == nil)
		player.showControls = true
		gesture.scrub(fraction: 0.5, duration: 120)
		route.activeSceneID = UUID()
		#expect(row.trackedSample().value == .finite(elapsed: "0:00", duration: "0:00"))
		route.claimOwnership(owner: lease.owner, sceneID: scene)
		#expect(!scope.isCurrent(for: player))
		#expect(row.trackedSample().value == .finite(elapsed: "0:00", duration: "0:00"))
		player.session.mode = .live
		#expect(row.trackedSample().value == .live(networkSpeed: nil))
	}
}

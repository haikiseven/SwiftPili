import CoreGraphics
import Foundation
import Observation
import Testing
import UIKit
@testable import SwiftPili

@Suite("SeekBar & Buffering Polish")
struct SeekBarAndBufferingPolishTests {
	@Test @MainActor
	func idleStripCancellationDoesNotInvalidateItsHostingPage() {
		let runtime = SeekStripRuntime()
		let session = SeekStripRuntime.Session(
			runtime: runtime, player: .shared, owner: "idle", isCurrentOwner: false,
			gestureDisplay: PlayerGestureDisplay(), chromeInsets: .zero, controlAnimation: nil,
			highEnergyBarEnabled: false, loadingDisplayModeRaw: "", speedCapsulePersistenceRaw: "",
			legacyShowNetworkSpeed: false
		)
		let plan = session.plan(active: false, scale: 2)
		withObservationTracking {
			_ = runtime.scrub.interactionID
		} onChange: {
			Issue.record("An idle seek strip must not schedule a new render when cancelled")
		}
		plan.lifecycle.cancel()
	}

	@Test @MainActor
	func cachedChapterTicksFollowDurationSourceAndChapterRevision() {
		let store = PlayerChapterStore()
		let runtime = SeekStripRuntime()
		store.record([.init(id: "A", title: "First", from: 10, to: 20, imgURL: nil)], aid: 1, cid: 2)
		#expect(runtime.chapterTicks(aid: 1, cid: 2, duration: 100, store: store) == [0.1])
		#expect(runtime.chapterTicks(aid: 1, cid: 2, duration: 100, store: store) == [0.1])
		#expect(runtime.chapterTicks(aid: 1, cid: 2, duration: 40, store: store) == [0.25])
		#expect(runtime.chapterTicks(aid: 1, cid: 3, duration: 40, store: store).isEmpty)
		store.record([.init(id: "B", title: "Next", from: 20, to: 30, imgURL: nil)], aid: 1, cid: 3)
		#expect(runtime.chapterTicks(aid: 1, cid: 3, duration: 40, store: store) == [0.5])
		store.clear()
		#expect(runtime.chapterTicks(aid: 1, cid: 3, duration: 40, store: store).isEmpty)
	}

	@Test @MainActor
	func thumbReusesLocalShadowWhileMovingAndRebuildsItForANewSize() throws {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 300, height: 24))
		var config = CompactSeekBar.Configuration(progress: 0.25)
		bar.configure(config)
		bar.layoutIfNeeded()
		let thumb = try #require(bar.subviews.compactMap { $0 as? UILabel }.first)
		let path = try #require(thumb.layer.shadowPath)
		#expect(path.boundingBoxOfPath.size == thumb.bounds.size)
		config.progress = 0.75
		bar.configure(config)
		bar.layoutIfNeeded()
		#expect(thumb.layer.shadowPath === path)
		config.scrubbing = true
		bar.configure(config)
		bar.layoutIfNeeded()
		#expect(thumb.layer.shadowPath?.boundingBoxOfPath.size == thumb.bounds.size)
		#expect(thumb.bounds.size != path.boundingBoxOfPath.size)
	}

	@Test @MainActor
	func mountedStripDoesNotSubscribeItsHostToScrubbing() async {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
		let view = InlineSeekStripView(frame: window.bounds)
		window.addSubview(view)
		let gesture = PlayerGestureDisplay()
		let display = PlayerControlsDisplay(sceneID: nil, active: true, scale: 2, accent: .orange,
											motion: .current, accessibilityEnabled: false, localeIdentifier: "en_US")
		withObservationTracking {
			view.bind(.inline(gestureDisplay: gesture, chromeInsets: .zero, containerHeight: 180),
					  player: .shared, owner: "test-strip", isCurrentOwner: true, display: display)
		} onChange: {
			Issue.record("The strip must observe its own drag state outside the hosting page")
		}
		await Task.yield()
		gesture.scrub(fraction: 0.25, duration: 60)
		view.detach()
		await Task.yield()
		#expect(view.isHidden && !view.isUserInteractionEnabled)
	}

	@Test @MainActor
	func laterBindRendersWhileAnEarlierDeferredBindIsPending() async {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
		let view = InlineSeekStripView(frame: window.bounds)
		window.addSubview(view)
		let mode = InlineSeekStripView.Mode.inline(gestureDisplay: PlayerGestureDisplay(), chromeInsets: .zero,
												   containerHeight: 180)
		var display = PlayerControlsDisplay(sceneID: nil, active: false, scale: 2, accent: .orange,
											motion: .current, accessibilityEnabled: false, localeIdentifier: "en_US")
		view.bind(mode, player: .shared, owner: "test-strip", isCurrentOwner: false, display: display)
		view.isHidden = false
		display.active = true
		view.bind(mode, player: .shared, owner: "test-strip", isCurrentOwner: true, display: display)
		view.bind(mode, player: .shared, owner: "test-strip", isCurrentOwner: false, display: display)
		#expect(view.isHidden, "The latest bind must render even while an earlier deferred bind is pending")
		await Task.yield()
		#expect(view.isHidden)
		view.detach()
	}

	@Test @MainActor
	func nativeStripSwitchesModesAndDetachesWithoutOwnership() {
		let view = InlineSeekStripView(frame: CGRect(x: 0, y: 0, width: 320, height: 24))
		let display = PlayerControlsDisplay(sceneID: nil, active: false, scale: 2, accent: .orange,
											motion: .current, accessibilityEnabled: false, localeIdentifier: "en_US")
		view.bind(.ambient, player: .shared, owner: "test-strip", isCurrentOwner: false, display: display)
		#expect(view.intrinsicContentSize.height == 2.5)
		#expect(view.isHidden && !view.isUserInteractionEnabled)
		view.bind(.inline(gestureDisplay: PlayerGestureDisplay(), chromeInsets: .zero, containerHeight: 180),
				  player: .shared, owner: "test-strip", isCurrentOwner: false, display: display)
		#expect(view.intrinsicContentSize.height == CompactSeekBar.rowHeight)
		view.updatePreview(true, animation: nil) { _ in }
		view.detach()
		view.detach()
		#expect(view.overlay == nil)
		#expect(view.isHidden && !view.isUserInteractionEnabled)
	}

	@Test @MainActor
	func seekClockTargetsOnlyCurrentNativeBar() {
		let runtime = SeekStripRuntime()
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
		let old = CompactSeekBar()
		let current = CompactSeekBar()
		window.addSubview(old)
		window.addSubview(current)
		var reads = 0
		old.configure(.init(sampling: .init(runtime: runtime) {
			Issue.record("Sampled a replaced bar")
			return nil
		}))
		current.configure(.init(sampling: .init(runtime: runtime) {
			reads += 1
			return (0.25, 0.75)
		}))
		old.reset()
		runtime.samplePosition()
		#expect(reads == 1)
		#expect(current.accessibilityValue == "25%")
		#expect(runtime.tick == 0)
		current.reset()
		runtime.samplePosition()
		#expect(reads == 1)
	}

	@Test @MainActor
	func seekStripUnmountClearsPendingSpeedAndCurve() {
		let runtime = SeekStripRuntime()
		runtime.retainSpeed("2 MB/s", allowed: true)
		runtime.retainSpeed(nil, allowed: true)
		#expect(runtime.retainedSpeed == "2 MB/s")
		runtime.points = [0.2, 0.6]
		runtime.stop()
		#expect(runtime.retainedSpeed == nil)
		#expect(runtime.points.isEmpty)
		runtime.retainSpeed("1 MB/s", allowed: true)
		#expect(runtime.retainedSpeed == "1 MB/s")
		runtime.retainSpeed(nil, allowed: false)
		#expect(runtime.retainedSpeed == nil)
	}

	@MainActor private func descendants<T: UIView>(_ root: UIView, of type: T.Type) -> [T] {
		root.subviews.flatMap { child in
			[child as? T].compactMap { $0 } + descendants(child, of: type)
		}
	}

	@Test @MainActor
	func seekSessionCadenceSeparatesScrubbingFromPlayback() {
		func interval(width: CGFloat = 300, seeking: Bool = false, rate: Double = 1) -> TimeInterval? {
			SeekStripRuntime.cadence(duration: 6, width: width, scale: 2, seeking: seeking,
									 canSample: !seeking, rate: rate)
		}
		let expected = ProcessInfo.processInfo.isLowPowerModeEnabled ? BufferedTimeUIProjection.defaultCadence : 1.0 / 15
		#expect(interval() == expected)
		#expect(interval(rate: 0) == nil)
		#expect(interval(rate: .nan) == nil)
		#expect(interval(seeking: true, rate: 0) == BufferedTimeUIProjection.defaultCadence)
		#expect(interval(width: 0, seeking: true) == nil)
		#expect(interval(width: .infinity) == nil)
	}

	@Test @MainActor
	func inlineInsetKeepsPreviewAndExtendedHitAreaAligned() {
		let strip = InlineSeekStripView(frame: CGRect(x: 0, y: 0, width: 320, height: 24))
		strip.setGeometry(inset: 20, ambient: false)
		strip.configure(.init(prominent: true, pinned: true), visible: true, animation: nil)
		strip.updatePreview(true, animation: nil) { _ in }
		strip.layoutIfNeeded()
		#expect(strip.bar.frame == CGRect(x: 20, y: 0, width: 280, height: 34))
		#expect(strip.overlay?.frame == CGRect(x: 20, y: 0, width: 280, height: 24))
		#expect(strip.hitTest(CGPoint(x: 19, y: 12), with: nil) == nil)
		#expect(strip.hitTest(CGPoint(x: 160, y: 33), with: nil) === strip.bar)
		strip.bounds.size.width = 400
		strip.layoutIfNeeded()
		#expect(strip.overlay?.frame.width == 360 && strip.bar.frame.width == 360)
	}

	@Test @MainActor
	func inlineSeekExtensionDependsOnAncestorBounds() {
		let parent = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
		let strip = InlineSeekStripView(frame: CGRect(x: 0, y: 0, width: 320, height: 24))
		parent.addSubview(strip)
		strip.configure(.init(prominent: true, pinned: true), visible: true, animation: nil)
		strip.layoutIfNeeded()

		let below = CGPoint(x: 160, y: 33)
		#expect(strip.bar.frame.height == 34)
		#expect(parent.hitTest(below, with: nil) === strip.bar)
		strip.configure(.init(prominent: false, pinned: true), visible: true, animation: nil)
		strip.layoutIfNeeded()
		#expect(strip.bar.frame.height == 24)
		#expect(parent.hitTest(below, with: nil) === parent)
		strip.configure(.init(scrubbing: true, prominent: false, pinned: true), visible: true, animation: nil)
		strip.layoutIfNeeded()
		#expect(strip.bar.frame.height == 34)
		#expect(parent.hitTest(below, with: nil) === strip.bar)
		#expect(parent.hitTest(CGPoint(x: 160, y: 34), with: nil) === parent)
		let button = UIButton(frame: CGRect(x: 0, y: 24, width: 44, height: 20))
		parent.addSubview(button)
		#expect(parent.hitTest(CGPoint(x: 22, y: 30), with: nil) === button)

		parent.frame.size.height = 24
		#expect(strip.hitTest(below, with: nil) === strip.bar)
		#expect(parent.hitTest(below, with: nil) == nil)
	}

	@Test @MainActor
	func inlineStripOwnsPreviewAndVisibility() throws {
		let strip = InlineSeekStripView(frame: CGRect(x: 0, y: 0, width: 320, height: 32))
		strip.updateVisibility(true, interactive: true, animation: nil)
		strip.updatePreview(true, animation: nil) { _ in }
		let first = try #require(strip.overlay)
		#expect(first.superview === strip && first.alpha == 1)
		strip.updatePreview(true, animation: nil) { _ in }
		#expect(strip.overlay === first)
		strip.updatePreview(false, animation: nil) { _ in }
		#expect(strip.overlay == nil && first.superview == nil)
		strip.updateVisibility(false, interactive: true, animation: nil)
		#expect(strip.alpha == 0 && !strip.isUserInteractionEnabled && strip.accessibilityElementsHidden)
		strip.updateVisibility(true, interactive: false, animation: nil)
		#expect(strip.alpha == 1 && !strip.isUserInteractionEnabled)
		strip.updateVisibility(true, interactive: true, animation: nil)
		#expect(strip.isUserInteractionEnabled && !strip.accessibilityElementsHidden)
	}

	@Test @MainActor
	func inlinePreviewClampsAndRelayoutsOnResize() {
		let view = InlineSeekPreviewView(frame: CGRect(x: 0, y: 0, width: 320, height: 32))
		let preview = view.preview
		let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
		func update(_ target: Double, compact: Bool) {
			preview.configure(style: .strip, target: target, duration: 90, title: nil,
							  image: compact ? image : nil, aspect: 1.6, fullscreen: false,
							  speed: 1, accent: .orange)
			view.configuration = .init(target: target, duration: 90, fullscreen: false,
									   controls: true, embedded: false, containerHeight: compact ? 100 : 400,
									   insets: .zero, hasImage: compact)
			view.layoutIfNeeded()
		}
		update(0, compact: false)
		#expect(preview.center.x == 78)
		#expect(abs(preview.frame.maxY - (view.bounds.maxY - 72)) < 0.01)
		update(90, compact: true)
		#expect(preview.center.x == 242)
		#expect(abs(preview.transform.a - 0.84) < 0.001)
		#expect(abs(preview.frame.maxY - (view.bounds.maxY - 28)) < 0.01)
		view.frame.size.width = 120
		view.layoutIfNeeded()
		#expect(preview.center.x == 60)
		update(45, compact: false)
		#expect(preview.transform == .identity)
		#expect(!view.isUserInteractionEnabled)
		view.frame.size.width = 76
		update(90, compact: true)
		#expect(preview.frame.minX >= 0 && preview.frame.maxX <= view.bounds.width)
	}

	@Test @MainActor
	func nativePreviewSwitchesBetweenPortraitSwipeAndStrip() throws {
		let view = PlayerSeekPreviewView()
		let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
		let limit = CGSize(width: 320, height: 400)
		view.configure(style: .portrait, target: 66, duration: 90, title: "第一章", image: image,
					   aspect: 3, fullscreen: false, speed: 0.25, accent: .orange)
		let full = view.sizeThatFits(limit)
		view.frame = CGRect(origin: .zero, size: full)
		view.layoutIfNeeded()
		let thumbnail = try #require(descendants(view, of: UIImageView.self).first { $0.image === image })
		#expect(thumbnail.bounds.size == CGSize(width: 184, height: 96))
		#expect(full.height > 120)
		let labels = descendants(view, of: UILabel.self)
		#expect(labels.contains { $0.text == "1:06 / 1:30" })
		view.configure(style: .swipe(base: 76), target: 66, duration: 90, title: "第二章", image: nil,
					   aspect: .nan, fullscreen: true, speed: 0.25, accent: .orange)
		#expect(thumbnail.image == nil)
		#expect(labels.contains { $0.text == "-0:10" })
		#expect(labels.contains { $0.text == "第二章" })
		#expect(!labels.contains { $0.text == "第一章" })
		view.configure(style: .strip, target: 0, duration: .nan, title: nil, image: nil,
					   aspect: 1, fullscreen: false, speed: 1, accent: .orange)
		let small = view.sizeThatFits(CGSize(width: 76, height: 300))
		#expect(small.width <= 76 && small.height > 0 && small.height < full.height)
		#expect(labels.compactMap(\.text) == ["0:00 / 0:00"])
		#expect(!view.isUserInteractionEnabled)
	}

	@Test @MainActor
	func nativeHUDClampsAdjustmentAndClearsKeyboardPosition() {
		let adjustment = PlayerAdjustmentView()
		adjustment.configure(volume: true, value: 1.4)
		#expect(adjustment.accessibilityValue == "100%")
		adjustment.configure(volume: false, value: .nan)
		#expect(adjustment.accessibilityValue == "0%")
		let command = PlayerCommandHUDView()
		command.configure(.seek(delta: -9.9, target: -1, duration: 3600))
		let labels = descendants(command, of: UILabel.self)
		#expect(labels.compactMap(\.text) == ["-10s", "0:00 / 1:00:00"])
		command.configure(.seek(delta: 5, target: .infinity, duration: .nan))
		#expect(labels.compactMap(\.text) == ["+5s"])
		command.configure(.mute(true))
		#expect(labels.compactMap(\.text) == [String(localized: "Muted")])
	}

	@Test @MainActor
	func nativeNoticeAndMuteButtonsUseOnlyCurrentCallbacks() throws {
		let notice = PlayerNoticeView()
		var actions = 0
		let banner = PlayerNoticeBanner(text: "Continue", actionTitle: "Play", onAction: {})
		notice.configure(banner, color: .orange) { actions += 10 }
		let button = try #require(descendants(notice, of: UIButton.self).first { $0.accessibilityIdentifier == "player.noticeBanner.action" })
		notice.configure(banner, color: .blue) { actions += 1 }
		button.sendActions(for: .primaryActionTriggered)
		notice.configure(.init(text: "Done"), color: .orange) { actions += 10 }
		button.sendActions(for: .primaryActionTriggered)
		#expect(!notice.isUserInteractionEnabled && button.isHidden && actions == 1)
		let mute = PlayerMuteButton(frame: .zero)
		#expect(mute.sizeThatFits(CGSize(width: 200, height: 100)).height >= 44)
		let symbol = try #require(descendants(mute, of: UIImageView.self).first { $0.image != nil })
		#expect(abs(symbol.tintColor.cgColor.alpha - 0.95) < 0.001)
		mute.onUnmute = { actions += 1 }
		mute.sendActions(for: .primaryActionTriggered)
		mute.onUnmute = nil
		mute.sendActions(for: .primaryActionTriggered)
		#expect(actions == 2)
	}

	@Test @MainActor
	func inlineAndFullscreenSeekChromeMatchesTrackAndHitGeometry() throws {
		#expect(CompactSeekBar.rowHeight == 24)
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 240, height: CompactSeekBar.rowHeight))
		var props = CompactSeekBar.Configuration(progress: 0.25, buffered: 0.75, prominent: false,
												pinned: true, accent: .orange, reduceMotion: true)
		bar.configure(props)
		bar.layoutIfNeeded()
		let track = try #require(bar.layer.sublayers?.first { $0.mask is CAShapeLayer || ($0.sublayers?.count ?? 0) >= 2 })
		let fills = try #require(track.sublayers)
		try #require(fills.count >= 2)
		let buffer = fills[0], played = fills[1]
		let thumb = try #require(descendants(bar, of: UILabel.self).first)
		let below = CGPoint(x: 120, y: 32)
		#expect(track.frame == CGRect(x: 0, y: 21.5, width: 240, height: 2.5))
		#expect(played.frame.width == 60 && buffer.frame.minX == 60 && buffer.frame.maxX == 180)
		#expect(Self.approxEqual(track.backgroundColor?.alpha ?? 0, 0.20))
		#expect(Self.approxEqual(buffer.backgroundColor?.alpha ?? 0, 0.35))
		#expect(Self.approxEqual(played.backgroundColor?.alpha ?? 0, 0.85))
		#expect(thumb.alpha == 0 && !bar.point(inside: below, with: nil))

		props.prominent = true
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.frame.height == 3.5 && track.frame.maxY == 24)
		#expect(Self.approxEqual(track.backgroundColor?.alpha ?? 0, 0.30))
		#expect(Self.approxEqual(buffer.backgroundColor?.alpha ?? 0, 0.50))
		#expect(played.backgroundColor == UIColor.orange.cgColor)
		#expect(thumb.alpha == 1 && thumb.bounds.height == 11 && thumb.center.y == track.frame.midY)
		#expect(bar.point(inside: below, with: nil))

		bar.frame.size.height = CompactSeekBar.rowHeight + CompactSeekBar.hitExtension
		bar.layoutIfNeeded()
		#expect(track.frame.maxY == 24 && bar.hitTest(below, with: nil) === bar)
		#expect(!bar.point(inside: CGPoint(x: 120, y: 1), with: nil))
		#expect(!bar.point(inside: CGPoint(x: 120, y: 34), with: nil))
		bar.frame.size.height = CompactSeekBar.rowHeight
		props.pinned = false
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.frame.height == 3.5 && track.frame.midY == 12)
		#expect(!bar.point(inside: below, with: nil))
		props.scrubbing = true
		props.points = [0, 1, 0]
		props.progress = 0.875
		bar.configure(props)
		bar.layoutIfNeeded()
		let curve = try #require(descendants(bar, of: HighEnergyCurveView.self).first)
		#expect(track.frame.height == 6 && track.frame.midY == 12)
		#expect(thumb.bounds.height == 15 && thumb.center == CGPoint(x: 210, y: 12))
		#expect(buffer.bounds.width == 0)
		#expect(curve.frame.height == 16 && curve.frame.maxY == track.frame.minY - 2)
		props.style = .portrait
		props.prominent = false
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.frame.height == 7 && track.frame.midY == 12)
		#expect(curve.frame.height == 13 && curve.frame.maxY == track.frame.minY - 1)
		#expect(thumb.layer.shadowOpacity == 0.45 && thumb.layer.shadowRadius == 2.5)
	}

	@Test @MainActor
	func curveEndpointsUseOnlyTheVisibleFillAndReuseTheMask() throws {
		let curve = HighEnergyCurveView(frame: CGRect(x: 0, y: 0, width: 200, height: 16))
		let points: [CGFloat] = [0.1, 1, 0.3]
		curve.configure(points: points, playedWidth: 0, showsStroke: true, accent: .red)
		curve.layoutIfNeeded()
		let fill = try #require(curve.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
		let mask = try #require(fill.mask as? CAShapeLayer)
		let path = try #require(mask.path)
		let empty = try #require(fill.colors as? [CGColor])
		#expect(empty == Array(repeating: UIColor.white.withAlphaComponent(0.28).cgColor, count: 4))
		curve.configure(points: points, playedWidth: 200, showsStroke: false, accent: .red)
		curve.layoutIfNeeded()
		let full = try #require(fill.colors as? [CGColor])
		#expect(full == Array(repeating: UIColor.red.withAlphaComponent(0.62).cgColor, count: 4))
		#expect(mask.path === path)
	}

	@Test @MainActor
	func activeDragKeepsThumbFillChapterAndCurveInSyncAcrossClockUpdates() throws {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		var props = CompactSeekBar.Configuration(progress: 0.1, chapters: [0.5], points: [0, 1, 0],
												pinned: true, reduceMotion: true)
		bar.configure(props)
		bar.layoutIfNeeded()
		bar.scrub(to: 80, upward: 0)
		props.scrubbing = true
		bar.configure(props)
		bar.layoutIfNeeded()
		let track = try #require(bar.layer.sublayers?.first { $0.mask is CAShapeLayer || ($0.sublayers?.count ?? 0) >= 2 })
		let mask = try #require(track.mask as? CAShapeLayer)
		let first = try #require(mask.path)
		#expect(track.frame.height == 7.5 && track.frame.maxY == 24)
		#expect(first.contains(CGPoint(x: 50, y: 0.5)))
		#expect(!first.contains(CGPoint(x: 150, y: 0.5)))
		#expect(!first.contains(CGPoint(x: 100, y: 4)))

		bar.scrub(to: 170, upward: 36)
		props.progress = 0.15
		bar.configure(props)
		bar.layoutIfNeeded()
		let second = try #require(mask.path)
		let thumb = try #require(descendants(bar, of: UILabel.self).first)
		let curve = try #require(descendants(bar, of: HighEnergyCurveView.self).first)
		let fill = try #require(curve.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
		#expect(thumb.center.x == 125)
		#expect(track.sublayers?.dropFirst().first?.bounds.width == 125)
		#expect(fill.locations == [0, 0.625, 0.625, 1])
		#expect(!second.contains(CGPoint(x: 50, y: 0.5)))
		#expect(second.contains(CGPoint(x: 150, y: 0.5)))
		bar.finishDrag()
		props.scrubbing = false
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(thumb.center.x == 30 && curve.isHidden)
	}

	@Test @MainActor
	func seekChromeAnimatesThicknessButNeverPlaybackPosition() throws {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		window.addSubview(bar)
		var props = CompactSeekBar.Configuration(progress: 0.25, prominent: false, pinned: true)
		bar.configure(props)
		bar.layoutIfNeeded()
		let track = try #require(bar.layer.sublayers?.first { $0.mask is CAShapeLayer || ($0.sublayers?.count ?? 0) >= 2 })
		let thumb = try #require(descendants(bar, of: UILabel.self).first)
		props.prominent = true
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.animation(forKey: "bounds.size.height")?.duration == 0.2)
		#expect(track.mask?.animation(forKey: "path")?.duration == 0.2 || track.animation(forKey: "cornerRadius")?.duration == 0.2)
		props.scrubbing = true
		props.progress = 0.75
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.animation(forKey: "bounds.size.height")?.duration == 0.15)
		#expect(thumb.layer.animation(forKey: "bounds.size")?.duration == 0.15)
		#expect(thumb.center.x == 150 && thumb.layer.animation(forKey: "position") == nil)
		props.speedText = "512 KB/s"
		props.progress = 0.5
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(thumb.layer.animation(forKey: "bounds.size") is CASpringAnimation)
		#expect(thumb.center.x == 100 && thumb.layer.animation(forKey: "position.x") == nil)
		props.progress = 0
		bar.configure(props)
		bar.layoutIfNeeded()
		props.speedText = nil
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(thumb.layer.animation(forKey: "position.x") is CASpringAnimation)
		props.progress = 0.25
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(thumb.center.x == 50 && thumb.layer.animation(forKey: "position.x") == nil)
		props.reduceMotion = true
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(track.animationKeys()?.isEmpty != false)
		#expect(track.mask?.animationKeys()?.isEmpty != false)
		#expect(thumb.layer.animationKeys()?.isEmpty != false)
	}

	@Test @MainActor
	func draggingOutsideTheTrackHoldsTheBoundaryUntilReentry() {
		for edge: CGFloat in [0, 200] {
			let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
			var values: [Double] = []
			var commits = 0
			bar.configure(.init(progress: 0.5, duration: 90, onScrub: { values.append($0) }, onCommit: { commits += 1 }))
			let direction: CGFloat = edge == 0 ? -1 : 1
			bar.scrub(to: 100, upward: 0, timestamp: 1)
			bar.scrub(to: edge + direction * 60, upward: 0, timestamp: 1.05)
			bar.scrub(to: edge + direction * 25, upward: 0, timestamp: 1.1)
			bar.finishDrag(at: edge + direction * 10, timestamp: 1.15)
			#expect(values == [0.5, Double(edge / 200)])
			#expect(commits == 1)
			bar.scrub(to: 100, upward: 0, timestamp: 2)
			bar.scrub(to: edge + direction * 60, upward: 0, timestamp: 2.05)
			bar.finishDrag(at: edge - direction * 20, timestamp: 2.08)
			#expect(abs((values.last ?? -1) - (edge == 0 ? 0.1 : 0.9)) < 0.0001)
			#expect(commits == 2)
		}
	}

	@Test @MainActor
	func fineScrubbingKeepsTravelBeyondTheTrackUntilPlaybackReachesTheEnd() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		var values: [Double] = []
		bar.configure(.init(progress: 0.5, onScrub: { values.append($0) }))
		bar.scrub(to: 100, upward: 84)
		bar.scrub(to: 260, upward: 84)
		bar.scrub(to: 260, upward: 84)
		bar.finishDrag(at: 220, upward: 84)
		#expect(values.count == 3)
		#expect(abs((values.last ?? 0) - 0.65) < 0.0001)
	}

	@Test @MainActor
	func thumbPickupAndFastTravelToBothEnds() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 360, height: 24))
		var values: [Double] = []
		var commits = 0
		bar.configure(.init(progress: 0.5, duration: 7200, onScrub: { values.append($0) }, onCommit: { commits += 1 }))
		bar.scrub(to: 202, upward: 0, timestamp: 1, origin: 196)
		#expect(values.last == 0.5)
		bar.scrub(to: 210, upward: 0, timestamp: 1.2)
		#expect((values.last ?? 0) > 0.5)
		bar.scrub(to: 360, upward: 0, timestamp: 1.35)
		#expect(values.last == 1)
		bar.finishDrag(at: 0, timestamp: 1.7)
		#expect(values.last == 0 && commits == 1)
		bar.scrub(to: 318, upward: 0, origin: 312)
		#expect(values.last == 312.0 / 360)
		bar.cancelDrag()
		#expect(commits == 1)
	}

	@Test func longVideoDragPrecisionAndFastTravel() {
		func gain(_ strength: SeekBarResistance, _ velocity: CGFloat, duration: Double = 7200) -> Double {
			PlayerFineScrubbingPolicy.dragScale(duration: duration, width: 360, velocity: velocity, resistance: strength)
		}
		#expect(gain(.off, 30) == 1)
		#expect(gain(.strong, 30) < gain(.standard, 30))
		#expect(gain(.standard, 30) < gain(.light, 30))
		#expect(gain(.standard, -30) == gain(.standard, 30))
		#expect(gain(.standard, 30) < gain(.standard, 30, duration: 90))
		#expect(gain(.standard, 30) < gain(.standard, 200))
		#expect(gain(.strong, 600) == 1)
	}

	@Test @MainActor
	func nativeSeekBarTracksDeltasAcrossReconfigurationAndCommitsOnce() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		var values: [Double] = [], speeds: [Double] = []
		var commits = 0
		var props = CompactSeekBar.Configuration(progress: 0.1, chapters: [0.5], onScrub: { values.append($0) },
												onCommit: { commits += 10 }, onSpeed: { speeds.append($0) })
		bar.configure(props)
		bar.layoutIfNeeded()
		bar.scrub(to: 80, upward: 0)
		props.scrubbing = true
		props.onCommit = { commits += 1 }
		bar.configure(props)
		bar.scrub(to: 120, upward: 36)
		bar.scrub(to: 160, upward: 84)
		bar.finishDrag()
		bar.finishDrag()
		#expect(values == [0.4, 0.5, 0.55])
		#expect(speeds == [1, 0.5, 0.25, 1])
		#expect(commits == 1)
		bar.tap(at: -8)
		#expect(values.last == 0)
		#expect(commits == 2)
		bar.scrub(to: 50, upward: 0)
		bar.reset()
		bar.finishDrag()
		#expect(commits == 2)
	}

	@Test @MainActor
	func seekCancellationResetsFineSpeedWithoutCommittingOrReplayingTheLastTouch() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		var values: [Double] = [], speeds: [Double] = []
		var commits = 0, cancellations = 0
		let props = CompactSeekBar.Configuration(
			progress: 0.25, onScrub: { values.append($0) }, onCommit: { commits += 1 },
			onSpeed: { speeds.append($0) }, onCancel: { cancellations += 1 }
		)
		bar.configure(props)
		bar.scrub(to: 150, upward: 84)
		bar.accessibilityIncrement()
		bar.tap(at: 75)
		#expect(bar.accessibilityValue == "75%")
		bar.cancelDrag()
		bar.cancelDrag()
		bar.finishDrag(at: 190)
		#expect(bar.accessibilityValue == "25%")
		#expect(values == [0.75] && speeds == [0.25, 1])
		#expect(cancellations == 1 && commits == 0)

		bar.scrub(to: 50, upward: 36)
		bar.finishDrag(at: 100, upward: 36)
		bar.finishDrag(at: 100)
		#expect(values == [0.75, 0.25, 0.375])
		#expect(commits == 1 && cancellations == 1)
		bar.accessibilityDecrement()
		#expect(values.last == 0.20 && commits == 2)
	}

	@Test @MainActor
	func interruptedDragRetiresOnlyThePreviousCallbacks() {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		window.addSubview(bar)
		var commits = 0, cancellations = 0
		let props = CompactSeekBar.Configuration(onCommit: { commits += 1 }, onCancel: { cancellations += 1 })
		for replacement in [CompactSeekBar.Configuration(enabled: false), .init(style: .portrait)] {
			bar.configure(props)
			bar.scrub(to: 50, upward: 0)
			bar.configure(replacement)
			bar.finishDrag()
		}
		bar.configure(props)
		bar.scrub(to: 50, upward: 0)
		bar.removeFromSuperview()
		bar.finishDrag()
		#expect(cancellations == 3 && commits == 0)
		window.addSubview(bar)
		bar.scrub(to: 50, upward: 0)
		bar.reset()
		bar.finishDrag()
		#expect(cancellations == 4 && commits == 0)
	}

	@Test @MainActor
	func portraitPagingAndTapUseTheSameThreshold() {
		typealias Intent = CompactSeekBar.TouchIntent
		#expect(Intent.resolve(dx: 5, dy: -5, portrait: true) == .pending)
		#expect(Intent.resolve(dx: 5, dy: -5, portrait: false) == .scrub)
		#expect(Intent.resolve(dx: 5, dy: -6, portrait: true) == .page)
		#expect(Intent.resolve(dx: -6, dy: 6, portrait: true) == .scrub)
		#expect(Intent.resolve(dx: 0, dy: -6, portrait: false) == .scrub)
	}

	@Test @MainActor
	func portraitCancellationEndsPreviewWithoutSeekingAndAllowsTheNextAdjustment() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		let display = PlayerGestureDisplay()
		let source = PlayerBarScrub.Source(owner: "portrait", generation: 1, load: 1,
										   backend: ObjectIdentifier(display), runtime: 1)
		var scrub = PlayerBarScrub()
		var seeks: [Double] = []
		bar.configure(.init(
			progress: 0.25, style: .portrait,
			onScrub: { _ = scrub.update($0, from: source, duration: 100, display: display) },
			onCommit: {
				_ = scrub.finish(from: source, current: source, display: display) { seeks.append($0) }
			},
			onSpeed: { display.scrubSpeedMultiplier = $0 },
			onTap: { seeks.append($0 * 100) },
			onCancel: { _ = scrub.cancel(from: source, display: display) }
		))
		bar.scrub(to: 50, upward: 0)
		bar.scrub(to: 150, upward: 84)
		#expect(display.isSeeking && display.seekValue == 37.5 && display.scrubSpeedMultiplier == 0.25)
		bar.cancelDrag()
		bar.finishDrag(at: 185)
		#expect(scrub.active == nil && !display.isSeeking && display.scrubSpeedMultiplier == 1)
		#expect(seeks.isEmpty)
		bar.accessibilityIncrement()
		#expect(seeks == [30])
	}

	@Test @MainActor
	func staleObserverCannotCancelSameSourceDragOrReplacementPreview() {
		let display = PlayerGestureDisplay()
		let source = PlayerBarScrub.Source(owner: "video", generation: 1, load: 1,
										   backend: ObjectIdentifier(display), runtime: 1)
		var scrub = PlayerBarScrub()
		_ = scrub.update(0.25, from: source, duration: 100, display: display)
		let old = scrub.interactionID
		_ = scrub.cancel(from: source, display: display)
		_ = scrub.update(0.25, from: source, duration: 100, display: display)
		let current = scrub.interactionID
		_ = scrub.cancelObserved(old, display: display)
		#expect(scrub.active == source && display.isSeeking && display.seekValue == 25)
		_ = scrub.update(0.5, from: source, duration: 100, display: display)
		#expect(current != nil && scrub.interactionID == current)
		display.scrub(fraction: 0.75, duration: 100)
		_ = scrub.cancelObserved(current, display: display)
		#expect(scrub.active == nil && display.isSeeking && display.seekValue == 75)
	}

	@Test @MainActor
	func staleBarEventsCannotCommitOrCancelAReplacementPreview() {
		let display = PlayerGestureDisplay()
		let backend = ObjectIdentifier(display)
		let old = PlayerBarScrub.Source(owner: "video", generation: 1, load: 1, backend: backend, runtime: 1)
		let next = PlayerBarScrub.Source(owner: "video", generation: 1, load: 1, backend: backend, runtime: 2)
		var scrub = PlayerBarScrub()
		var seeks: [Double] = []
		_ = scrub.update(0.25, from: old, duration: 100, display: display)
		_ = scrub.finish(from: old, current: next, display: display) { seeks.append($0) }
		#expect(!display.isSeeking && seeks.isEmpty)

		_ = scrub.update(0.75, from: next, duration: 100, display: display)
		_ = scrub.cancel(from: old, display: display)
		_ = scrub.finish(from: old, current: next, display: display) { seeks.append($0) }
		#expect(scrub.active == next && display.isSeeking && seeks.isEmpty)
		_ = scrub.finish(from: next, current: next, display: display) { seeks.append($0) }
		#expect(seeks == [75])

		display.scrub(fraction: 0.5, duration: 100)
		_ = scrub.update(0.1, from: next, duration: 100, display: display)
		_ = scrub.cancel(from: next, display: display)
		#expect(display.isSeeking && display.seekValue == 50 && scrub.active == nil)
	}

	@Test @MainActor
	func portraitSeekStartsAtDistantTouchAndSeparatesTapsFromDrags() {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
		var values: [Double] = [], taps: [Double] = []
		var commits = 0
		bar.configure(.init(progress: 0.25, style: .portrait, onScrub: { values.append($0) },
							onCommit: { commits += 1 }, onTap: { taps.append($0) }))
		bar.tap(at: 190)
		bar.scrub(to: 150, upward: 0)
		bar.scrub(to: 170, upward: 0)
		bar.finishDrag()
		#expect(taps == [0.95])
		#expect(values == [0.75, 0.85])
		#expect(commits == 1)
		#expect(bar.accessibilityIdentifier == "player.portrait.seekBar")
		bar.accessibilityIncrement()
		#expect(values.last == 0.30)
		#expect(commits == 2)
		bar.configure(.init(progress: .nan, enabled: false, onCommit: { commits += 1 }))
		bar.accessibilityDecrement()
		bar.tap(at: 50)
		#expect(commits == 2)
		#expect(bar.accessibilityValue == "0%")
	}

	@Test @MainActor
	func seekBarReusesCurveAndClampsSpeedLabelOnResize() throws {
		let bar = CompactSeekBar(frame: CGRect(x: 0, y: 0, width: 240, height: 24))
		var props = CompactSeekBar.Configuration(progress: 1, points: [0, 1, 0], scrubbing: true,
												pinned: true, speedText: "128.5 MB/s", reduceMotion: true)
		bar.configure(props)
		bar.layoutIfNeeded()
		let curve = try #require(bar.subviews.compactMap { $0 as? HighEnergyCurveView }.first)
		let thumb = try #require(bar.subviews.compactMap { $0 as? UILabel }.first)
		#expect(curve.frame.height == 16)
		#expect(thumb.frame.maxX == 236)
		#expect(bar.point(inside: CGPoint(x: 50, y: 32), with: nil))
		props.style = .portrait
		props.pinned = false
		bar.frame.size.width = 100
		bar.configure(props)
		bar.layoutIfNeeded()
		#expect(curve.frame.size == CGSize(width: 100, height: 13))
		#expect(thumb.frame.maxX == 96)
		#expect(!bar.point(inside: CGPoint(x: 50, y: 32), with: nil))
		bar.configure(.init(style: .ambient))
		bar.layoutIfNeeded()
		#expect(curve.isHidden && thumb.alpha == 0 && thumb.text == nil)
		#expect(!bar.isUserInteractionEnabled && !bar.isAccessibilityElement)
	}

	@discardableResult
	private static func approxEqual(
		_ lhs: CGFloat,
		_ rhs: CGFloat,
		tolerance: CGFloat = 0.01
	) -> Bool {
		abs(lhs - rhs) <= tolerance
	}

	// MARK: - PlayerBufferingPresentationPolicy

	@Test @MainActor
	func nativeBufferingRespectsDwellSuppressionAndDetachment() async throws {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
		let view = PlayerBufferingView(frame: window.bounds)
		window.addSubview(view)
		func configure(_ buffering: Bool, suppressed: Bool = false, style: PlayerBufferingView.Style = .center) {
			view.configure(style: style, buffering: buffering, suppressed: suppressed, speed: "12 KB/s",
						   reports: false, reduceMotion: true, accent: .orange)
		}
		configure(true)
		#expect(!view.isPresented)
		try await Task.sleep(for: .milliseconds(260))
		#expect(view.isPresented && view.isAccessibilityElement)
		configure(false)
		#expect(view.isPresented)
		configure(true, suppressed: true)
		#expect(!view.isPresented && !view.isAccessibilityElement)
		configure(true, style: .corner)
		#expect(view.sizeThatFits(window.bounds.size).height == 28)
		try await Task.sleep(for: .milliseconds(240))
		#expect(!view.isPresented)
		configure(true, style: .mini)
		#expect(view.sizeThatFits(window.bounds.size) == CGSize(width: 30, height: 30))
		view.removeFromSuperview()
		try await Task.sleep(for: .milliseconds(260))
		#expect(!view.isPresented)
	}

	@Test @MainActor
	func transportPreservesBothTimeWidthsAndLiveHeight() throws {
		let row = PlayerTransportReadoutView()
		let times = PlayerTransportReadout.finite(elapsed: "0:23", duration: "12:34:56")
		row.configure(times, mode: .vod, seeking: false, reserveHeight: false, accent: .orange)
		row.frame.size = row.intrinsicContentSize
		row.layoutIfNeeded()
		let labels = descendants(row, of: UILabel.self)
		let start = try #require(labels.first { $0.text == "0:23" })
		let end = try #require(labels.first { $0.text == "12:34:56" })
		#expect(start.bounds.width == start.intrinsicContentSize.width)
		#expect(end.bounds.width == end.intrinsicContentSize.width)
		#expect(Self.approxEqual(start.textColor.cgColor.alpha, 0.95))
		#expect(Self.approxEqual(end.textColor.cgColor.alpha, 0.68))
		#expect(row.layer.shadowOpacity == 0.45)
		let height = row.bounds.height
		row.semanticContentAttribute = .forceRightToLeft
		row.configure(times, mode: .vod, seeking: true, reserveHeight: false, accent: .orange)
		row.layoutIfNeeded()
		#expect(start.frame.maxX == row.bounds.width && end.frame.minX == 0)
		#expect(start.textColor == .orange && row.intrinsicContentSize.height == height)

		row.configure(.live(networkSpeed: 2048), mode: .live, seeking: false, reserveHeight: true, accent: .orange)
		row.frame.size = row.intrinsicContentSize
		row.layoutIfNeeded()
		let badge = try #require(descendants(row, of: PlayerHUDCapsule.self).first)
		#expect(badge.bounds.height == 21 && badge.frame.minX == 0)
		#expect(Self.approxEqual(badge.layer.borderWidth, 0.65) && row.layer.shadowOpacity == 0.40)
		row.configure(.live(networkSpeed: nil), mode: .live, seeking: false, reserveHeight: true, accent: .orange)
		#expect(badge.isHidden && row.intrinsicContentSize.height == row.bounds.height)
	}

	@Test @MainActor
	func nativeTransportReadoutSwitchesBetweenLiveAndFinite() {
		let row = PlayerTransportReadoutView(frame: CGRect(x: 0, y: 0, width: 240, height: 24))
		row.configure(.live(networkSpeed: 2048), mode: .live, seeking: false, reserveHeight: true, accent: .orange)
		row.layoutIfNeeded()
		let labels = descendants(row, of: UILabel.self)
		#expect(labels.contains { $0.text == "2 KB/s" })
		#expect(row.intrinsicContentSize.height >= 21)
		row.configure(.finite(elapsed: "0:23", duration: "2:00"), mode: .vod, seeking: true,
					  reserveHeight: false, accent: .orange)
		row.layoutIfNeeded()
		#expect(!labels.contains { $0.text == "2 KB/s" })
		#expect(labels.contains { $0.text == "0:23" && $0.textColor == .orange })
		row.configure(.live(networkSpeed: nil), mode: .live, seeking: false, reserveHeight: true, accent: .orange)
		#expect(!labels.contains { $0.text == "0:23" || $0.text == "2:00" })
		#expect(row.intrinsicContentSize.height >= 21)
	}

	@Test("Buffering policy uses 180ms debounce delay and 300ms minimum visible dwell")
	func bufferingTimingConstants() {
		#expect(PlayerBufferingPresentationPolicy.centerSpinnerDelay == 0.18)
		#expect(PlayerBufferingPresentationPolicy.minimumVisibleDuration == 0.30)
	}

	@Test("Center buffering spinner is suppressed during interactive gestures, popovers, or terminal playback states")
	func bufferingSuppressionMatrix() {
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == false
		)

		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: true,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: true,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: true,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: true,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: true,
				isPlaybackUnavailable: false,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: true,
				isPlaybackEnded: false
			) == true
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterSpinner(
				isSeeking: false,
				isSwipeSeeking: false,
				isDraggingHairlineBar: false,
				isVerticalAdjusting: false,
				hasDanmakuPopover: false,
				isPlaybackUnavailable: false,
				isPlaybackEnded: true
			) == true
		)
	}

	@Test("Buffering network speed formats B/s, KB/s, MB/s, and 0 KB/s online and returns nil offline")
	func bufferingNetworkSpeedFormatting() {
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2_516_582.4, mode: .vod) == "2.4 MB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(1_048_576, mode: .live) == "1.0 MB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(696_320, mode: .vod) == "680 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2048, mode: .vod) == "2 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(1024, mode: .vod) == "1 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(512, mode: .vod) == "512 B/s")

		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .vod) == "0 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .live) == "0 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(-5000, mode: .vod) == "0 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(.nan, mode: .vod) == "0 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(.infinity, mode: .vod) == "0 KB/s")

		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(2_516_582.4, mode: .offline) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .offline) == nil)
	}

	@Test("Active thumb speed hides sub-1KB/s traffic while formattedNetworkSpeed still reports 0 KB/s")
	func activeThumbSpeedFormattingThreshold() {
		#expect(PlayerBufferingPresentationPolicy.thumbSpeedCollapseDelay == 0.45)

		// Sub-1KB/s and invalid values collapse to nil on thumb capsule
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(0, mode: .vod) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(512, mode: .vod) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(1023, mode: .vod) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(-2048, mode: .vod) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(.nan, mode: .vod) == nil)
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(.infinity, mode: .vod) == nil)

		// Active download rates >= 1024 B/s format cleanly
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(1024, mode: .vod) == "1 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2048, mode: .vod) == "2 KB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .vod) == "2.5 MB/s")
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .live) == "2.5 MB/s")

		// Offline always returns nil
		#expect(PlayerBufferingPresentationPolicy.formattedActiveThumbSpeed(2_621_440, mode: .offline) == nil)

		// formattedNetworkSpeed continues returning "0 KB/s" at 0 B/s online
		#expect(PlayerBufferingPresentationPolicy.formattedNetworkSpeed(0, mode: .vod) == "0 KB/s")
	}

	@Test("Center buffering overlay suppression respects PlayerLoadingDisplayMode and compact mode")
	func centerOverlaySuppressionForLoadingDisplayMode() {
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
				isSuppressed: false,
				compact: false,
				loadingDisplayMode: .centerOverlay
			) == false
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
				isSuppressed: false,
				compact: false,
				loadingDisplayMode: .seekBarCapsule
			) == true
		)
		// Compact thumbnails/cards are not suppressed by seekBarCapsule mode
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
				isSuppressed: false,
				compact: true,
				loadingDisplayMode: .seekBarCapsule
			) == false
		)
		// Explicit suppression always wins
		#expect(
			PlayerBufferingPresentationPolicy.shouldSuppressCenterOverlay(
				isSuppressed: true,
				compact: true,
				loadingDisplayMode: .centerOverlay
			) == true
		)
	}

	@Test("PlayerPlaybackPreferences loadingDisplayMode migrates legacy show_network_speed and syncs both keys")
	func loadingDisplayModePreferenceMigrationAndSync() throws {
		let suiteName = "com.swiftpili.tests.loadingDisplayMode.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }

		// Default when neither key is set is .centerOverlay
		#expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .centerOverlay)

		// Legacy show_network_speed == true migrates to .seekBarCapsule when new key is absent
		defaults.set(true, forKey: "show_network_speed")
		#expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .seekBarCapsule)

		// Explicit set writes new key and keeps legacy key synchronized
		PlayerPlaybackPreferences.setLoadingDisplayMode(.centerOverlay, in: defaults)
		#expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .centerOverlay)
		#expect(defaults.string(forKey: PlayerPlaybackPreferences.loadingDisplayModeKey) == "center_overlay")
		#expect(defaults.bool(forKey: "show_network_speed") == false)

		PlayerPlaybackPreferences.setLoadingDisplayMode(.seekBarCapsule, in: defaults)
		#expect(PlayerPlaybackPreferences.loadingDisplayMode(from: defaults) == .seekBarCapsule)
		#expect(defaults.string(forKey: PlayerPlaybackPreferences.loadingDisplayModeKey) == "seek_bar_capsule")
		#expect(defaults.bool(forKey: "show_network_speed") == true)
	}

	@Test("CompactSeekBar capsule width estimation and 0%/100% pinned edge-inset clamping prevent overflow")
	func compactSeekBarCapsuleWidthAndEdgeClamping() {
		#expect(Self.approxEqual(CompactSeekBar.capsuleHeight, 16))
		let zeroWidth = CompactSeekBar.estimatedCapsuleWidth(for: "0 KB/s")
		let mediumWidth = CompactSeekBar.estimatedCapsuleWidth(for: "640 KB/s")
		let wideWidth = CompactSeekBar.estimatedCapsuleWidth(for: "128.5 MB/s")

		#expect(zeroWidth >= CompactSeekBar.capsuleHeight)
		#expect(mediumWidth > zeroWidth)
		#expect(wideWidth > mediumWidth)

		let totalWidth: CGFloat = 390
		let edgeInset = CompactSeekBar.pinnedCapsuleEdgeInset
		#expect(Self.approxEqual(edgeInset, 4))

		let leftClamped = CompactSeekBar.clampedThumbCenterX(
			playedWidth: 0,
			totalWidth: totalWidth,
			thumbWidth: wideWidth,
			edgeInset: edgeInset
		)
		#expect(Self.approxEqual(leftClamped, wideWidth * 0.5 + edgeInset))
		#expect(leftClamped - wideWidth * 0.5 >= edgeInset - 0.01)

		let midCenter = CompactSeekBar.clampedThumbCenterX(
			playedWidth: totalWidth * 0.5,
			totalWidth: totalWidth,
			thumbWidth: wideWidth,
			edgeInset: edgeInset
		)
		#expect(Self.approxEqual(midCenter, totalWidth * 0.5))

		let rightClamped = CompactSeekBar.clampedThumbCenterX(
			playedWidth: totalWidth,
			totalWidth: totalWidth,
			thumbWidth: wideWidth,
			edgeInset: edgeInset
		)
		#expect(Self.approxEqual(rightClamped, totalWidth - wideWidth * 0.5 - edgeInset))
		#expect(rightClamped + wideWidth * 0.5 <= totalWidth - edgeInset + 0.01)

		// Zero edgeInset delegates cleanly to standard track bounds
		let flushLeft = CompactSeekBar.clampedThumbCenterX(
			playedWidth: 0,
			totalWidth: totalWidth,
			thumbWidth: mediumWidth,
			edgeInset: 0
		)
		#expect(Self.approxEqual(flushLeft, mediumWidth * 0.5))
	}

	// MARK: - PlaybackByteRateSampler

	@Test("Byte-rate sampler seed yields first-tick network rate immediately and applies EWMA smoothing")
	func byteRateSamplerSeedProducesFirstTickRate() {
		var sampler = PlaybackByteRateSampler()
		sampler.seed(
			.init(networkBytes: 100_000, pipelineBytes: 50_000),
			at: 10.0
		)

		let first = sampler.sample(
			.init(networkBytes: 356_000, pipelineBytes: 50_000),
			at: 10.25
		)
		#expect(first != nil)
		#expect(first?.pipelineAdvanced == false)
		#expect(first?.goodput == 0)
		#expect(abs((first?.network ?? -1) - 1_024_000) <= 1.0)

		let second = sampler.sample(
			.init(networkBytes: 484_000, pipelineBytes: 50_000),
			at: 10.50
		)
		let expectedSmoothed = 0.65 * 512_000 + 0.35 * 1_024_000
		#expect(abs((second?.network ?? -1) - expectedSmoothed) <= 1.0)

		var idleRate = second?.network ?? 0
		var timestamp = 10.50
		for _ in 0..<8 {
			timestamp += 0.25
			let idle = sampler.sample(
				.init(networkBytes: 484_000, pipelineBytes: 50_000),
				at: timestamp
			)
			idleRate = idle?.network ?? -1
		}
		#expect(idleRate == 0)
	}

	@Test("Byte-rate sampler falls back to pipelineBytes goodput when networkBytes stays zero")
	func byteRateSamplerFallsBackToPipelineBytes() {
		var sampler = PlaybackByteRateSampler()
		sampler.seed(
			.init(networkBytes: 0, pipelineBytes: 10_000),
			at: 20.0
		)

		let rates = sampler.sample(
			.init(networkBytes: 0, pipelineBytes: 138_000),
			at: 20.25
		)
		#expect(rates != nil)
		#expect(rates?.pipelineAdvanced == true)
		#expect(abs((rates?.goodput ?? -1) - 512_000) <= 1.0)
		#expect(abs((rates?.network ?? -1) - 512_000) <= 1.0)
	}

	// MARK: - PlayerFineScrubbingPolicy & PlayerGestureDisplay

	@Test("Fine scrubbing speed tiers map <36pt to 1.0x, 36..<84pt to 0.5x, and >=84pt to 0.25x")
	func fineScrubbingSpeedTiers() {
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: -10) == 1.0)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 0) == 1.0)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 35.9) == 1.0)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: .nan) == 1.0)

		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 36) == 0.5)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 60) == 0.5)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 83.9) == 0.5)

		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 84) == 0.25)
		#expect(PlayerFineScrubbingPolicy.speedMultiplier(forUpwardOffset: 150) == 0.25)
	}

	@Test("Fine scrubbing localized badge returns nil at 1x and distinct labels for 0.5x and 0.25x")
	func fineScrubbingBadgeLocalization() {
		#expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: 1.0) == nil)
		#expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.8) == nil)
		#expect(PlayerFineScrubbingPolicy.localizedBadgeText(for: .nan) == nil)

		let halfBadge = PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.5)
		let quarterBadge = PlayerFineScrubbingPolicy.localizedBadgeText(for: 0.25)
		#expect(halfBadge == String(localized: "0.5x Fine Scrubbing"))
		#expect(quarterBadge == String(localized: "0.25x Fine Scrubbing"))
		#expect(halfBadge != nil)
		#expect(quarterBadge != nil)
		#expect(halfBadge != quarterBadge)
	}

	@Test("Chapter segment layout produces single span without internal dividers and gapped spans with chapters")
	func chapterSegmentsLayoutAndGaps() {
		let single = PlayerFineScrubbingPolicy.chapterSegments(
			fractions: [],
			totalWidth: 320,
			gapWidth: 2.5
		)
		#expect(single.count == 1)
		#expect(single[0].index == 0)
		#expect(single[0].startFraction == 0)
		#expect(single[0].endFraction == 1)
		#expect(Self.approxEqual(single[0].minX, 0))
		#expect(Self.approxEqual(single[0].maxX, 320))

		let edgeOnly = PlayerFineScrubbingPolicy.chapterSegments(
			fractions: [0.0, 0.002, 0.998, 1.0],
			totalWidth: 320,
			gapWidth: 2.5
		)
		#expect(edgeOnly.count == 1)

		let multi = PlayerFineScrubbingPolicy.chapterSegments(
			fractions: [0.60, 0.25],
			totalWidth: 300,
			gapWidth: 2.5
		)
		#expect(multi.count == 3)
		#expect(Self.approxEqual(multi[0].minX, 0))
		#expect(Self.approxEqual(multi[2].maxX, 300))
		#expect(Self.approxEqual(multi[1].minX - multi[0].maxX, 2.5))
		#expect(Self.approxEqual(multi[2].minX - multi[1].maxX, 2.5))
		#expect(multi[0].startFraction == 0 && multi[0].endFraction == 0.25)
		#expect(multi[1].startFraction == 0.25 && multi[1].endFraction == 0.60)
		#expect(multi[2].startFraction == 0.60 && multi[2].endFraction == 1.0)

		#expect(PlayerFineScrubbingPolicy.chapterSegments(fractions: [0.5], totalWidth: 0).isEmpty)
	}

	@Test("Ultra-short chapters preserve minimum 3pt visible width without overflowing total width")
	func chapterSegmentsUltraShortFloorWidth() {
		let segments = PlayerFineScrubbingPolicy.chapterSegments(
			fractions: [0.50, 0.506],
			totalWidth: 300,
			gapWidth: 2.5
		)
		#expect(segments.count == 3)
		#expect(segments[1].width >= PlayerFineScrubbingPolicy.minimumChapterSegmentWidth - 0.01)
		#expect(Self.approxEqual(segments[0].minX, 0))
		#expect(Self.approxEqual(segments[2].maxX, 300))
		#expect(Self.approxEqual(segments[1].minX - segments[0].maxX, 2.5))
		#expect(Self.approxEqual(segments[2].minX - segments[1].maxX, 2.5))
	}

	@Test("Active chapter hit-testing resolves interior boundaries and clamps ends cleanly")
	func activeChapterHitTesting() {
		let segments = PlayerFineScrubbingPolicy.chapterSegments(
			fractions: [0.25, 0.60],
			totalWidth: 300,
			gapWidth: 2.5
		)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: -0.1, segments: segments) == 0)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.0, segments: segments) == 0)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.249, segments: segments) == 0)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.25, segments: segments) == 1)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.599, segments: segments) == 1)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.60, segments: segments) == 2)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 1.0, segments: segments) == 2)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 1.2, segments: segments) == 2)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: .nan, segments: segments) == nil)
		#expect(PlayerFineScrubbingPolicy.activeChapterIndex(at: 0.5, segments: []) == nil)
	}

	@Test("Knob center X clamps at 0% and 100% edges to prevent half-circle clipping")
	func knobCenterClamping() {
		let knob: CGFloat = 15
		let width: CGFloat = 300
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 0, totalWidth: width, knobSize: knob), 7.5))
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: -12, totalWidth: width, knobSize: knob), 7.5))
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 150, totalWidth: width, knobSize: knob), 150))
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 300, totalWidth: width, knobSize: knob), 292.5))
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 340, totalWidth: width, knobSize: knob), 292.5))
		#expect(Self.approxEqual(PlayerFineScrubbingPolicy.clampedKnobCenterX(playedWidth: 5, totalWidth: 10, knobSize: knob), 7.5))
	}

	@Test("Wide thumb capsule center X clamps cleanly at 0%, 50%, and 100% without overflowing track bounds")
	func wideThumbCapsuleCenterClamping() {
		let thumbWidth: CGFloat = 56
		let width: CGFloat = 300
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 0,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				28
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: -20,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				28
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 15,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				28
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 150,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				150
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 285,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				272
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 300,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				272
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 360,
					totalWidth: width,
					thumbWidth: thumbWidth
				),
				272
			)
		)
		#expect(
			Self.approxEqual(
				PlayerFineScrubbingPolicy.clampedThumbCenterX(
					playedWidth: 20,
					totalWidth: 40,
					thumbWidth: thumbWidth
				),
				28
			)
		)
	}

	@MainActor
	@Test("Center buffering overlay visibility tracks multiple concurrent overlay IDs via reference counting")
	func centerBufferingOverlayVisibilityReferenceCounting() {
		let vm = PlayerViewModel.shared
		let savedIDs = vm.chrome.activeCenterBufferingOverlayIDs
		vm.chrome.activeCenterBufferingOverlayIDs = []
		defer { vm.chrome.activeCenterBufferingOverlayIDs = savedIDs }

		let firstOverlayID = UUID()
		let secondOverlayID = UUID()
		let unrelatedOverlayID = UUID()

		#expect(vm.isCenterBufferingOverlayPresented == false)

		vm.setCenterBufferingOverlayPresented(true, id: firstOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == true)

		vm.setCenterBufferingOverlayPresented(true, id: firstOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == true)

		vm.setCenterBufferingOverlayPresented(true, id: secondOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == true)

		vm.setCenterBufferingOverlayPresented(false, id: firstOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == true)

		vm.setCenterBufferingOverlayPresented(false, id: unrelatedOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == true)

		vm.setCenterBufferingOverlayPresented(false, id: secondOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == false)

		vm.setCenterBufferingOverlayPresented(false, id: secondOverlayID)
		#expect(vm.isCenterBufferingOverlayPresented == false)
	}

	@Test("PlayerGestureDisplay resets scrubSpeedMultiplier back to 1.0 on commit and cancel")
	func gestureDisplayResetsScrubSpeedMultiplier() {
		let display = PlayerGestureDisplay()
		#expect(display.scrubSpeedMultiplier == 1.0)

		display.scrub(fraction: 0.5, duration: 120)
		display.scrubSpeedMultiplier = 0.25
		var committed: TimeInterval?
		display.commitSeek { committed = $0 }
		#expect(committed == 60)
		#expect(display.isSeeking == false)
		#expect(display.scrubSpeedMultiplier == 1.0)

		display.scrub(fraction: 0.25, duration: 120)
		display.scrubSpeedMultiplier = 0.5
		display.cancelSeek()
		#expect(display.isSeeking == false)
		#expect(display.scrubSpeedMultiplier == 1.0)
	}

	// MARK: - PlayerSubtitleLayoutPadding

	@Test("Subtitle bottom padding lifts cleanly above unified bottom bar when controls expand and lowers when collapsed")
	func subtitlePaddingClearanceExpandedAndCollapsed() {
		let fullscreenExpanded = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: true,
			isPlayerFullscreen: true,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .vod,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: true,
			bottomSafeArea: 21,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(fullscreenExpanded.bottom, 123))

		let fullscreenCollapsed = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: true,
			isPlayerFullscreen: true,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .vod,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: false,
			bottomSafeArea: 21,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(fullscreenCollapsed.bottom, 39))
		#expect(fullscreenExpanded.bottom > fullscreenCollapsed.bottom)

		let inlineExpandedSeekable = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: false,
			isPlayerFullscreen: false,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .vod,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: true,
			bottomSafeArea: 0,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(inlineExpandedSeekable.bottom, 88))

		let inlineExpandedSeekableWithInset = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: false,
			isPlayerFullscreen: false,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .vod,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: true,
			bottomSafeArea: 12,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(inlineExpandedSeekableWithInset.bottom, 100))

		let inlineExpandedLive = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: false,
			isPlayerFullscreen: false,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .live,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: true,
			bottomSafeArea: 0,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(inlineExpandedLive.bottom, 74))

		let inlineCollapsed = PlayerSubtitleLayoutPadding.resolve(
			isFullscreenHost: false,
			isPlayerFullscreen: false,
			isPortraitContent: false,
			isPortraitImmersive: false,
			mode: .vod,
			portraitPureViewEnabled: false,
			portraitChromeBottomInset: 0,
			controlsVisible: false,
			bottomSafeArea: 0,
			styleBottomOffset: 0
		)
		#expect(Self.approxEqual(inlineCollapsed.bottom, 28))
		#expect(inlineExpandedSeekable.bottom > inlineCollapsed.bottom)
	}

	@Test("Three-tier Speed Capsule persistence covers on-demand, active-traffic, and always-pinned modes")
	func threeTierSpeedCapsulePersistenceMatrix() throws {
		let suiteName = "com.swiftpili.tests.speedPersistence.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }

		#expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .bufferingOrControlsOnly)
		PlayerPlaybackPreferences.setSpeedCapsulePersistence(.alwaysPinned, in: defaults)
		#expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .alwaysPinned)
		PlayerPlaybackPreferences.setSpeedCapsulePersistence(.onActiveTraffic, in: defaults)
		#expect(PlayerPlaybackPreferences.speedCapsulePersistence(from: defaults) == .onActiveTraffic)

		// Tier 1 (.bufferingOrControlsOnly): hidden during smooth playback when controls collapsed, even at 2 MB/s
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .bufferingOrControlsOnly,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: false,
				controlsOrScrubActive: false,
				networkSpeedBytesPerSecond: 2_097_152
			) == nil
		)
		// Tier 1: expands immediately during buffering (including 0 KB/s) or when controls open with traffic
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .bufferingOrControlsOnly,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: true,
				controlsOrScrubActive: false,
				networkSpeedBytesPerSecond: 0
			) == "0 KB/s"
		)
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .bufferingOrControlsOnly,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: false,
				controlsOrScrubActive: true,
				networkSpeedBytesPerSecond: 1_048_576
			) == "1.0 MB/s"
		)

		// Tier 2 (.onActiveTraffic): shows when traffic >= 1 KB/s even with controls collapsed, nil when idle
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .onActiveTraffic,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: false,
				controlsOrScrubActive: false,
				networkSpeedBytesPerSecond: 512_000
			) == "500 KB/s"
		)
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .onActiveTraffic,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: false,
				controlsOrScrubActive: false,
				networkSpeedBytesPerSecond: 0
			) == nil
		)

		// Tier 3 (.alwaysPinned): stays pinned with "0 KB/s" even when idle and controls collapsed
		#expect(
			PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
				loadingDisplayMode: .seekBarCapsule,
				persistence: .alwaysPinned,
				mode: .vod,
				isCenterBufferingOverlayPresented: false,
				playbackEnded: false,
				isLoadingOrBuffering: false,
				controlsOrScrubActive: false,
				networkSpeedBytesPerSecond: 0
			) == "0 KB/s"
		)
	}

	@Test("Fullscreen never mounts a stage seek strip and shows 1s corner stall badge only when controls are collapsed")
	func fullscreenSingleSeekStripAndLongStallCornerPolicy() {
		#expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: true, isPlayerFullscreen: false) == true)
		#expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: true, isPlayerFullscreen: true) == false)
		#expect(PlayerSeekStripPresentationPolicy.shouldMountStageSeekStrip(surfaceRoleIsInline: false, isPlayerFullscreen: true) == false)

		#expect(PlayerBufferingPresentationPolicy.fullscreenLongStallCornerDelay == 1.0)
		#expect(
			PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
				isFullscreen: true,
				isPortraitImmersive: false,
				loadingDisplayMode: .seekBarCapsule,
				controlsOrSeekVisible: false,
				isSuppressed: false
			) == true
		)
		// Hidden when controls or scrubbing are visible (bottom bar seek strip takes over)
		#expect(
			PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
				isFullscreen: true,
				isPortraitImmersive: false,
				loadingDisplayMode: .seekBarCapsule,
				controlsOrSeekVisible: true,
				isSuppressed: false
			) == false
		)
		// Hidden in centerOverlay mode (center spinner handles it) or portrait immersive
		#expect(
			PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
				isFullscreen: true,
				isPortraitImmersive: false,
				loadingDisplayMode: .centerOverlay,
				controlsOrSeekVisible: false,
				isSuppressed: false
			) == false
		)
		#expect(
			PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
				isFullscreen: true,
				isPortraitImmersive: true,
				loadingDisplayMode: .seekBarCapsule,
				controlsOrSeekVisible: false,
				isSuppressed: false
			) == false
		)
	}

	@Test @MainActor
	func bufferingViewTearsDownBlurAndHidesWhenIdle() async throws {
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
		let view = PlayerBufferingView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
		window.addSubview(view)
		let material = try #require(view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
		#expect(view.isHidden && material.effect == nil)
		view.configure(style: .center, buffering: true, suppressed: false, speed: nil,
					   reports: false, reduceMotion: true, accent: .orange)
		try await Task.sleep(for: .milliseconds(260))
		#expect(view.isPresented && !view.isHidden && material.effect != nil)
		view.configure(style: .center, buffering: true, suppressed: true, speed: nil,
					   reports: false, reduceMotion: true, accent: .orange)
		#expect(!view.isPresented && view.isHidden && material.effect == nil)
	}

	@Test @MainActor
	func sampleBufferHostViewFramesOpaqueVideoRectInsidePillarboxBounds() {
		let display = SampleBufferDisplayView(frame: .zero)
		let hold = PresentationImageHoldView(frame: .zero)
		let host = SampleBufferHostView(displayView: display, holdView: hold)
		host.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
		host.layoutIfNeeded()
		#expect(!display.isOpaque && display.frame == host.bounds)
		host.updateVideoNaturalSize(CGSize(width: 1920, height: 1080))
		host.layoutIfNeeded()
		#expect(display.isOpaque && display.backgroundColor == .black)
		#expect(display.frame.width < host.bounds.width && abs(display.frame.height - host.bounds.height) <= 1)
		#expect(abs(display.frame.midX - host.bounds.midX) <= 1)
		host.updateScaleMode(.fill)
		host.layoutIfNeeded()
		#expect(display.isOpaque && display.frame == host.bounds)
	}

	@Test @MainActor
	func ambientHiddenViewUnregistersLiveSinkAndDanmakuDisablesGroupOpacity() throws {
		#expect(PlayerAmbientPolicy.sampleInterval > PlayerAmbientPolicy.crossFadeDuration)
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		let ambient = PlayerAmbientArtworkView(frame: window.bounds)
		window.addSubview(ambient)
		defer { ambient.detach() }
		let source = PlayerAmbientSource(artwork: .init(url: "ambient://live-frame"), fallbackCover: nil)
		ambient.configure(source: source, style: .fullscreen(portrait: false), increasedContrast: false, reduceMotion: true)
		ambient.layoutIfNeeded()
		let content = try #require(ambient.subviews.first)
		let live = try #require(content.subviews.compactMap { $0 as? AmbientLiveLayerHostView }.first)
		#expect(live.window === window)
		ambient.isHidden = true
		#expect(content.isHidden && live.window == nil)

		let danmaku = DanmakuRenderController(viewport: CGSize(width: 852, height: 393))
		#expect(!danmaku.container.allowsGroupOpacity)
	}
}

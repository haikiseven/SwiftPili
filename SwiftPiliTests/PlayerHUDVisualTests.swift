import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct PlayerHUDVisualTests {
	@Test func gestureHUDObservesOnlyTheCurrentGestureAndIgnoresQueuedUpdatesAfterReset() async throws {
		let stage = PlayerStageHUDView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
		let first = PlayerGestureDisplay()
		first.verticalAdjustValue = 0.25
		var input = PlayerStageHUD(top: 0, muteTop: 0, leading: 0, fastForward: nil, isVolume: true,
								   onNotice: { _ in }, animation: nil, controlAnimation: nil,
								   gesture: .adjust(first))
		stage.display(input)
		for _ in 0..<100 where stage.subviews.isEmpty { await Task.yield() }
		let adjustment = try #require(stage.subviews.compactMap { $0 as? PlayerAdjustmentView }.first)
		#expect(adjustment.accessibilityValue == "25%")
		first.verticalAdjustValue = 0.65
		for _ in 0..<100 where adjustment.accessibilityValue != "65%" { await Task.yield() }
		#expect(adjustment.accessibilityValue == "65%")
		first.verticalAdjustValue = 0.90
		let second = PlayerGestureDisplay()
		second.verticalAdjustValue = 0.40
		input.gesture = .adjust(second)
		stage.display(input)
		for _ in 0..<100 where adjustment.accessibilityValue != "40%" { await Task.yield() }
		#expect(adjustment.accessibilityValue == "40%")
		input.gesture = .swipe(second, base: 20)
		second.seekValue = 32
		stage.display(input)
		for _ in 0..<100 where adjustment.superview != nil { await Task.yield() }
		let preview = try #require(stage.subviews.compactMap { $0 as? PlayerSeekPreviewView }.first)
		func contains(_ value: String) -> Bool {
			preview.subviews.compactMap { $0 as? PlayerHUDCapsule }.flatMap { $0.stack.arrangedSubviews }
				.contains { ($0 as? UILabel)?.text == value }
		}
		#expect(contains("+0:12"))
		second.seekValue = 14
		for _ in 0..<100 where !contains("-0:06") { await Task.yield() }
		#expect(contains("-0:06"))
		second.seekValue = 18
		stage.reset()
		await Task.yield()
		#expect(stage.subviews.isEmpty)
	}

	@Test func tapFeedbackMovesBetweenSidesAndClears() throws {
		let hud = PlayerStageHUDView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
		var input = PlayerStageHUD(top: 0, muteTop: 0, leading: 0, command: .skip(-3),
								   fastForward: nil, isVolume: false, onNotice: { _ in },
								   animation: nil, controlAnimation: nil)
		hud.display(input)
		hud.layoutIfNeeded()
		let pill = try #require(hud.subviews.compactMap { $0 as? PlayerCommandHUDView }.first)
		#expect(pill.frame.maxX < hud.bounds.midX && pill.frame.minX >= 0)
		input.command = .skip(30)
		hud.display(input)
		hud.layoutIfNeeded()
		#expect(pill.frame.minX > hud.bounds.midX && pill.frame.maxX <= hud.bounds.width)
		input.command = nil
		hud.display(input)
		#expect(pill.superview == nil)
	}

	@Test func keyboardVolumeDoesNotRetargetBrightnessDrag() throws {
		let stage = PlayerStageHUDView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
		let gestures = PlayerGestureDisplay()
		gestures.verticalAdjustValue = 0.25
		let owner = PlayerOwnerLease(owner: "video", generation: 1)
		let lease = PlayerSurfaceLease(ownerLease: owner, token: 1, role: .inline)
		var input = PlayerStageHUD(
			top: 0, muteTop: 0, leading: 0, fastForward: nil,
			adjustment: gestures.verticalAdjustValue, isVolume: false, onNotice: { _ in },
			animation: nil, controlAnimation: nil,
			playback: .init(gestures: gestures, owner: owner, ended: { false },
							preview: { _, _ in }, playbackEnded: { _ in }),
			keyboardScope: .init(surface: lease, load: 1, fullscreen: false),
			keyboardDuration: { 120 }
		)
		stage.display(input)
		defer { stage.reset() }
		let adjustment = try #require(stage.subviews.compactMap { $0 as? PlayerAdjustmentView }.first)
		NotificationCenter.default.post(name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification,
										object: nil, userInfo: ["kind": "volume", "value": 0.75])
		#expect(adjustment.accessibilityValue == "25%")
		#expect(gestures.verticalAdjustValue == 0.25)
		input.adjustment = nil
		stage.display(input)
		#expect(adjustment.accessibilityValue == "75%")
		input.keyboardScope = .init(surface: lease, load: 2, fullscreen: false)
		stage.display(input)
		#expect(adjustment.superview == nil)
	}

	@Test func orientationEventsFollowOnlyCurrentStage() {
		let stage = PlayerStagePlaybackObserver()
		let gestures = PlayerGestureDisplay()
		var rotations: [UInt64] = []
		var sizes: [UIUserInterfaceSizeClass] = []
		func bind(_ generation: UInt64) {
			stage.bind(.init(gestures: gestures, owner: .init(owner: "video", generation: generation),
							 ended: { false }, preview: { _, _ in }, playbackEnded: { _ in },
							 orientationChanged: { rotations.append(generation) },
							 verticalSizeChanged: { sizes.append($0) }))
		}
		bind(1)
		bind(1)
		bind(2)
		NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: nil)
		stage.verticalSizeChanged(.unspecified)
		stage.verticalSizeChanged(.compact)
		stage.bind(nil)
		NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: nil)
		stage.verticalSizeChanged(.regular)
		#expect(rotations == [2] && sizes == [.compact])
	}

	@Test func stageSurfaceIgnoresSeekTicksAndRetiresPendingSync() async {
		let stage = PlayerStagePlaybackObserver()
		let gestures = PlayerGestureDisplay()
		let playback = PlayerGestureDisplay()
		var updates: [Bool] = []
		func input(_ generation: UInt64) -> PlayerStagePlaybackObserver.Input {
			.init(gestures: gestures, owner: .init(owner: "video", generation: generation),
				  ended: { false }, preview: { _, _ in }, playbackEnded: { _ in },
				  surface: {
					  .init(ownerKey: "video", lease: nil, active: true, isPlaying: true,
							isMuted: playback.isSeeking, mode: .vod, loadGeneration: 1,
							playbackEnded: false, isActiveCasting: false)
				  }, surfaceChanged: { _, current in updates.append(current.isMuted) })
		}
		stage.bind(input(1))
		stage.bind(input(2))
		for _ in 0..<100 where updates.isEmpty { await Task.yield() }
		#expect(updates == [false])
		gestures.scrub(fraction: 0.25, duration: 100)
		gestures.seekValue = 40
		playback.isSeeking = true
		for _ in 0..<100 where updates.count < 2 { await Task.yield() }
		#expect(updates == [false, true])
		playback.isSeeking = false
		stage.bind(nil)
		await Task.yield()
		#expect(updates == [false, true])
	}

	@Test func sourceAndKeyboardEventsFollowTheMountedStage() async {
		let stage = PlayerStagePlaybackObserver()
		let gestures = PlayerGestureDisplay()
		let state = PlayerGestureDisplay()
		var changes: [Int] = []
		var keys = 0
		let input = PlayerStagePlaybackObserver.Input(
			gestures: gestures, owner: .init(owner: "video", generation: 1), ended: { false },
			preview: { _, _ in }, playbackEnded: { _ in },
			source: { .init(load: Int(state.seekValue), cid: nil, loggedIn: false, rendered: state.isSeeking) },
			sourceChanged: { _, next in changes.append(next.load) },
			keyboard: { _ in keys += 1 }
		)
		stage.bind(input)
		stage.bind(input)
		state.seekValue = 2
		state.isSeeking = true
		for _ in 0..<100 where changes.isEmpty { await Task.yield() }
		NotificationCenter.default.post(name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification, object: nil)
		state.seekValue = 3
		stage.bind(nil)
		NotificationCenter.default.post(name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification, object: nil)
		await Task.yield()
		#expect(changes == [2] && keys == 1)
	}

	@Test func stagePlaybackDropsStaleSeekAndEndEvents() async {
		let observer = PlayerStagePlaybackObserver()
		let first = PlayerGestureDisplay()
		let second = PlayerGestureDisplay()
		let status = PlayerGestureDisplay()
		var previews: [TimeInterval?] = []
		var began: [Bool] = []
		var endings: [Bool] = []
		func bind(_ gestures: PlayerGestureDisplay, _ generation: UInt64) {
			observer.bind(.init(
				gestures: gestures, owner: .init(owner: "stage", generation: generation),
				ended: { status.isSeeking },
				preview: { previews.append($0); began.append($1) },
				playbackEnded: { endings.append($0) }
			))
		}
		bind(first, 1)
		first.scrub(fraction: 0.1, duration: 100)
		bind(second, 2)
		second.scrub(fraction: 0.25, duration: 100)
		second.seekValue = 30
		for _ in 0..<50 where previews.isEmpty { await Task.yield() }
		#expect(previews == [30] && began == [true])
		second.cancelSeek()
		status.isSeeking = true
		for _ in 0..<50 where endings.isEmpty { await Task.yield() }
		#expect(previews == [30, nil] && endings == [true])
		status.isSeeking = false
		observer.bind(nil)
		await Task.yield()
		#expect(endings == [true])
	}

	@Test func fullscreenUsesStageBoundsAcrossRotation() {
		let geometry = PlayerFullscreenHostGeometry()
		let stage = UIView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
		let windowInsets = UIEdgeInsets(top: 54, left: 0, bottom: 34, right: 0)
		geometry.update(from: stage, stageSize: CGSize(width: 360, height: 640))
		geometry.safeAreaInsets = .init(top: 20, leading: 8, bottom: 10, trailing: 12)
		let portrait = geometry.playerInsets(portraitContent: true, landscapeLocked: false, windowInsets: windowInsets)
		#expect(portrait.top == 54 && portrait.bottom == 34)
		#expect(portrait.leading == 8 && portrait.trailing == 12)
		let locked = geometry.playerInsets(portraitContent: true, landscapeLocked: true, windowInsets: windowInsets)
		#expect(locked.top == 20 && locked.bottom == 10)
		geometry.prepareForTransition(to: CGSize(width: 640, height: 360))
		geometry.prepareForTransition(to: .zero)
		#expect(geometry.containerSize == CGSize(width: 640, height: 360))
		#expect(geometry.playerInsets(portraitContent: true, landscapeLocked: false, windowInsets: windowInsets) == locked)
	}

	@Test func adjustmentMirrorsWithoutChangingValue() throws {
		let hud = PlayerAdjustmentView()
		hud.bounds.size = hud.intrinsicContentSize
		let icon = try #require(hud.contentView.subviews.first { $0 is UIImageView })
		let track = try #require(hud.contentView.subviews.first { $0 !== icon })
		let fill = try #require(track.subviews.first)
		for rtl in [true, false] {
			hud.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
			hud.configure(volume: rtl, value: 0.25)
			hud.layoutIfNeeded()
			#expect(icon.frame.minX == (rtl ? 122 : 16))
			#expect(track.frame.minX == (rtl ? 16 : 48))
			#expect(fill.frame.width == 24)
			#expect(fill.frame.minX == (rtl ? 72 : 0))
			#expect(hud.accessibilityValue == "25%")
		}
	}

	@Test func stagePositionsAndRetiresInteractiveHUDs() throws {
		let stage = PlayerStageHUDView(frame: CGRect(x: 0, y: 0, width: 520, height: 300))
		var actions = 0
		var input = PlayerStageHUD(
			top: 24, muteTop: 16, leading: 12, command: .mute(true), fastForward: 2,
			banner: .init(text: "Resume", actionTitle: "Play", onAction: {}),
			adjustment: 0.6, isVolume: true, onUnmute: { actions += 1 },
			onNotice: { _ in actions += 1 }, animation: nil, controlAnimation: nil
		)
		stage.display(input)
		stage.layoutIfNeeded()
		let rows = stage.subviews.compactMap { $0 as? PlayerCommandHUDView }
		let mute = try #require(stage.subviews.compactMap { $0 as? PlayerMuteButton }.first)
		let notice = try #require(stage.subviews.compactMap { $0 as? PlayerNoticeView }.first)
		let center = try #require(stage.subviews.compactMap { $0 as? PlayerAdjustmentView }.first)
		try #require(rows.count == 2)
		#expect(rows[0].frame.minY == 24)
		#expect(rows[1].frame.minY == rows[0].frame.maxY + 6)
		#expect(notice.frame.minY == rows[1].frame.maxY + 6)
		#expect(mute.frame.minX == 12 && mute.frame.minY == 16 && mute.frame.height >= 44)
		#expect(center.center == CGPoint(x: 260, y: 150))
		#expect(stage.hitTest(center.center, with: nil) == nil)
		#expect(stage.hitTest(mute.center, with: nil) === mute)
		mute.sendActions(for: .primaryActionTriggered)
		stage.semanticContentAttribute = .forceRightToLeft
		input.command = nil
		input.fastForward = nil
		input.top = 56
		stage.display(input)
		stage.layoutIfNeeded()
		#expect(mute.frame.maxX == 508 && notice.frame.minY == 56)
		input.banner = nil
		input.onUnmute = nil
		stage.display(input)
		mute.sendActions(for: .primaryActionTriggered)
		#expect(actions == 1 && !notice.isUserInteractionEnabled)
		#expect(notice.superview == nil && mute.superview == nil)
		stage.reset()
		#expect(stage.subviews.isEmpty)
	}

	@Test func commandReuseRestoresSpacingAndEmphasis() throws {
		let hud = PlayerCommandHUDView()
		let pill = try #require(hud.subviews.compactMap { $0 as? PlayerHUDCapsule }.first)
		hud.configure(.seek(delta: -10, target: 20, duration: 60))
		let labels = pill.stack.arrangedSubviews.compactMap { $0 as? UILabel }
		let delta = try #require(labels.first { $0.text == "-10s" })
		let position = try #require(labels.first { $0.text == "0:20 / 1:00" })
		#expect(delta.font == PlayerHUDCapsule.font(.subheadline, weight: .bold, digits: true))
		#expect(position.textColor == UIColor.white.withAlphaComponent(0.75))
		hud.configure(.fastForward(1.75))
		#expect(delta.text == Float(1.75).formatted() + "×")
		#expect(pill.stack.spacing == 5 && position.isHidden)
		#expect(delta.font == PlayerHUDCapsule.font(.subheadline))
		hud.configure(.mute(true))
		#expect(pill.stack.spacing == 6 && position.isHidden)
		#expect(!hud.isUserInteractionEnabled)
	}

	@Test func noticeMirrorsInteractivePaddingAndResetsForPlainText() throws {
		let view = PlayerNoticeView()
		let pill = try #require(view.subviews.compactMap { $0 as? PlayerHUDCapsule }.first)
		let banner = PlayerNoticeBanner(text: "Continue", actionTitle: "Play", onAction: {})
		view.semanticContentAttribute = .forceRightToLeft
		view.configure(banner, color: .orange, action: {})
		#expect(pill.insets == UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 14))
		view.semanticContentAttribute = .forceLeftToRight
		view.configure(banner, color: .orange, action: {})
		#expect(pill.insets == UIEdgeInsets(top: 3, left: 14, bottom: 3, right: 6))
		view.configure(.init(text: "Done"), color: .orange, action: {})
		#expect(pill.insets == UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12))
		#expect(!view.isUserInteractionEnabled)
	}

	@Test func bufferingRestoresCenterAppearanceAfterCornerAndMini() throws {
		let view = PlayerBufferingView()
		func render(_ style: PlayerBufferingView.Style, speed: String? = nil) {
			view.configure(style: style, buffering: false, suppressed: false, speed: speed,
						   reports: false, reduceMotion: true, accent: .orange)
			view.frame.size = view.sizeThatFits(CGSize(width: 320, height: 100))
			view.layoutIfNeeded()
		}
		render(.corner)
		let material = try #require(view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
		let label = try #require(material.contentView.subviews.compactMap { $0 as? UILabel }.first)
		#expect(view.bounds.size == CGSize(width: 36, height: 28))
		#expect(material.layer.borderWidth == 0.5 && view.layer.shadowRadius == 8)
		render(.corner, speed: "12 KB/s")
		#expect(!label.isHidden && label.font.pointSize == 11.5)
		#expect(label.textColor == UIColor.white.withAlphaComponent(0.95))
		render(.mini, speed: "12 KB/s")
		#expect(label.isHidden && view.bounds.size == CGSize(width: 30, height: 30))
		render(.center, speed: "12 KB/s")
		#expect(material.layer.borderWidth == 0.75 && view.layer.shadowRadius == 12)
		#expect(label.adjustsFontForContentSizeCategory && !label.isHidden)
		#expect(label.textColor == UIColor.white.withAlphaComponent(0.94))
		let track = try #require(material.contentView.subviews.flatMap { $0.layer.sublayers ?? [] }
			.compactMap { $0 as? CAShapeLayer }.first)
		let path = try #require(track.path)
		#expect(abs(path.boundingBoxOfPath.width - 20) < 0.001)
		#expect(abs(track.bounds.width - 22.8) < 0.001)
	}
}

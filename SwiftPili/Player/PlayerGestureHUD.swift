import SwiftUI
import UIKit

@MainActor
struct PlayerScrubPreviewBubble {
	let duration: TimeInterval
	let title: String?
	let image: UIImage?
	let aspect: CGFloat
	let fullscreen: Bool
	let accent: UIColor
	let seekTime: TimeInterval
	let scrubSpeedMultiplier: Double
	let style: PlayerSeekPreviewView.Style

	init(player: PlayerViewModel, seekTime: TimeInterval, scrubSpeedMultiplier: Double = 1,
		 style: PlayerSeekPreviewView.Style = .strip) {
		let loader = PlayerStoryboardPreviewLoader.shared
		duration = player.duration
		title = player.chapter(at: seekTime)?.title
		image = loader.previewImage
		aspect = loader.previewAspectRatio
		fullscreen = player.isFullscreen
		accent = .biliAccent
		self.seekTime = seekTime
		self.scrubSpeedMultiplier = scrubSpeedMultiplier
		self.style = style
	}
}

@MainActor
final class PlayerStagePlaybackObserver {
	struct Surface: Equatable {
		let ownerKey: String
		let lease: PlayerSurfaceLease?
		let active: Bool
		let isPlaying: Bool
		let isMuted: Bool
		let mode: PlayerMode
		let loadGeneration: Int
		let playbackEnded: Bool
		let isActiveCasting: Bool
	}

	struct Source: Equatable {
		let load: Int
		let cid: Int?
		let loggedIn: Bool
		let rendered: Bool
		var url: URL? = nil
	}

	struct Input {
		let gestures: PlayerGestureDisplay
		let owner: PlayerOwnerLease?
		let ended: () -> Bool
		let preview: (_ time: TimeInterval?, _ began: Bool) -> Void
		let playbackEnded: (Bool) -> Void
		var source: (() -> Source)? = nil
		var sourceChanged: ((Source, Source) -> Void)? = nil
		var keyboard: ((Notification) -> Void)? = nil
		var surface: (() -> Surface)? = nil
		var surfaceChanged: ((Surface?, Surface) -> Void)? = nil
		var orientationChanged: (() -> Void)? = nil
		var verticalSizeChanged: ((UIUserInterfaceSizeClass) -> Void)? = nil
	}

	private struct PlaybackSnapshot: Equatable {
		let time: TimeInterval?
		let ended: Bool
		let source: Source?
	}

	private var input: Input?
	private var revision = 0
	private let playbackBinder = ObservationBinder<PlaybackSnapshot>()
	private let surfaceBinder = ObservationBinder<Surface>()

	func bind(_ next: Input?) {
		let replaced = next?.gestures !== input?.gestures || next?.owner != input?.owner
			|| (next?.source == nil) != (input?.source == nil)
			|| (next?.surface == nil) != (input?.surface == nil)
		input = next
		guard replaced else { return }
		revision &+= 1
		playbackBinder.stop()
		surfaceBinder.stop()
		NotificationCenter.default.removeObserver(self, name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification, object: nil)
		NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
		guard let next else { return }
		NotificationCenter.default.addObserver(self, selector: #selector(orientationDidChange),
			name: UIDevice.orientationDidChangeNotification, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(keyboard(_:)),
			name: PlayerKeyboardShortcutPolicy.keyboardHUDNotification, object: nil)
		let expected = revision
		playbackBinder.start {
			PlaybackSnapshot(time: next.gestures.isSeeking ? next.gestures.seekValue : nil,
							 ended: next.ended(),
							 source: next.source?())
		} apply: { [weak self] state, previous in
			guard let self, let input = self.input, let previous else { return }
			if let source = state.source, let previousSource = previous.source, previousSource != source {
				input.sourceChanged?(previousSource, source)
			}
			guard self.revision == expected else { return }
			if state.time != previous.time { input.preview(state.time, previous.time == nil) }
			if state.ended != previous.ended, self.revision == expected { input.playbackEnded(state.ended) }
		}
		if let read = next.surface {
			// Keep ownership and haptics independent of the high-frequency seek clock.
			Task { @MainActor [weak self] in
				guard let self, self.revision == expected else { return }
				self.surfaceBinder.start(derive: read) { [weak self] state, previous in
					guard let self, self.revision == expected else { return }
					self.input?.surfaceChanged?(previous, state)
				}
			}
		}
	}

	func suspend() {
		playbackBinder.suspend()
		surfaceBinder.suspend()
	}

	func resume() {
		playbackBinder.resume()
		surfaceBinder.resume()
	}

	@objc private func keyboard(_ notification: Notification) {
		input?.keyboard?(notification)
	}

	@objc private func orientationDidChange() {
		input?.orientationChanged?()
	}

	func verticalSizeChanged(_ size: UIUserInterfaceSizeClass) {
		guard size != .unspecified else { return }
		input?.verticalSizeChanged?(size)
	}
}

@MainActor
struct PlayerStageHUD {
	enum Gesture {
		case swipe(PlayerGestureDisplay, base: TimeInterval)
		case adjust(PlayerGestureDisplay)
	}

	struct KeyboardScope: Equatable {
		let surface: PlayerSurfaceLease
		let load: Int
		let fullscreen: Bool
	}

	var top: CGFloat
	var muteTop: CGFloat
	var leading: CGFloat
	var preview: PlayerScrubPreviewBubble?
	var command: PlayerCommandHUDView.Command?
	var fastForward: Float?
	var banner: PlayerNoticeBanner?
	var adjustment: Double?
	var isVolume: Bool
	var onUnmute: (() -> Void)?
	var onNotice: (PlayerNoticeBanner) -> Void
	var animation: Animation?
	var controlAnimation: Animation?
	var playback: PlayerStagePlaybackObserver.Input? = nil
	var keyboardScope: KeyboardScope? = nil
	var keyboardDuration: (() -> TimeInterval?)? = nil
	var gesture: Gesture? = nil
	let color = UIColor(AccentStore.shared.badgeFill)

}

final class PlayerStageHUDView: UIView {
	private let playbackObserver = PlayerStagePlaybackObserver()
	private var preview: PlayerSeekPreviewView?
	private var command: PlayerCommandHUDView?
	private var fastForward: PlayerCommandHUDView?
	private var notice: PlayerNoticeView?
	private var mute: PlayerMuteButton?
	private var adjustment: PlayerAdjustmentView?
	private var top: CGFloat = 0
	private var muteTop: CGFloat = 0
	private var leading: CGFloat = 0
	private var keyboardScope: PlayerStageHUD.KeyboardScope?
	private var keyboardDuration: (() -> TimeInterval?)?
	private var keyboardDismiss: Task<Void, Never>?
	private var keyboardCommand: PlayerCommandHUDView.Command?
	private var keyboardVolume: Double?
	private var suppliedCommand: PlayerCommandHUDView.Command?
	private var gestureAdjustment: Double?
	private var gestureIsVolume = false
	private var gestureRevision: UInt64 = 0
	private var gesture: PlayerStageHUD.Gesture?
	private let gestureBinder = ObservationBinder<(bubble: PlayerScrubPreviewBubble?, value: Double?)>()
	private var hudAnimation: Animation?

	override init(frame: CGRect) {
		super.init(frame: frame)
		registerForTraitChanges([UITraitVerticalSizeClass.self]) { (view: PlayerStageHUDView, old: UITraitCollection) in
			guard old.verticalSizeClass != .unspecified, let window = view.window,
				  DeviceCapability.supportsOrientationLock(for: window),
				  !DeviceCapability.isExpandedRegularCanvas(
					horizontalSizeClass: view.traitCollection.horizontalSizeClass,
					verticalSizeClass: view.traitCollection.verticalSizeClass
				  ) else { return }
			view.playbackObserver.verticalSizeChanged(view.traitCollection.verticalSizeClass)
		}
	}

	required init?(coder: NSCoder) { fatalError() }

	func display(_ input: PlayerStageHUD) {
		if input.keyboardScope != keyboardScope { clearKeyboard() }
		keyboardScope = input.keyboardScope
		keyboardDuration = input.keyboardDuration
		var playback = input.playback
		if keyboardScope != nil {
			playback?.keyboard = { [weak self] notification in self?.receiveKeyboard(notification) }
		}
		playbackObserver.bind(playback)
		suppliedCommand = input.command
		gestureIsVolume = input.isVolume
		hudAnimation = input.animation
		let moveTop = top != input.top
		let moveMute = muteTop != input.muteTop
		top = input.top
		muteTop = input.muteTop
		leading = input.leading

		gestureRevision &+= 1
		gesture = input.gesture
		if let activeGesture = gesture {
			// Read continuous values outside the enclosing route's observation scope.
			gestureBinder.stop()
			let expected = gestureRevision
			Task { @MainActor [weak self] in
				guard let self, self.gestureRevision == expected else { return }
				self.startGestureObservation(activeGesture)
			}
		} else {
			gestureBinder.stop()
			gestureAdjustment = input.adjustment
			displayPreview(input.preview)
		}
		displayCommand()
		if let rate = input.fastForward {
			fastForward = mount(fastForward, PlayerCommandHUDView(), animation: input.animation)
			fastForward?.configure(.fastForward(rate))
		} else {
			retire(fastForward, animation: input.animation)
			fastForward = nil
		}
		if let banner = input.banner {
			notice = mount(notice, PlayerNoticeView(), animation: input.animation)
			notice?.configure(banner, color: input.color) { [onNotice = input.onNotice] in onNotice(banner) }
		} else {
			notice?.cancelInteraction()
			retire(notice, animation: input.animation)
			notice = nil
		}
		if let action = input.onUnmute {
			mute = mount(mute, PlayerMuteButton(frame: .zero), animation: input.animation)
			mute?.onUnmute = { [weak self] in
				action()
				if self?.keyboardDuration?() != nil {
					self?.showKeyboard(command: .mute(false), volume: nil)
				}
			}
			if let mute { bringSubviewToFront(mute) }
		} else {
			mute?.onUnmute = nil
			retire(mute, animation: input.animation)
			mute = nil
		}
		displayAdjustment()
		setNeedsLayout()
		if (moveTop || moveMute), window != nil, let animation = moveMute ? input.controlAnimation : input.animation {
			UIView.animate(animation) { self.layoutIfNeeded() }
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			gestureBinder.suspend()
			playbackObserver.suspend()
		} else {
			gestureBinder.resume()
			playbackObserver.resume()
		}
	}

	private func startGestureObservation(_ activeGesture: PlayerStageHUD.Gesture) {
		gestureBinder.start(derive: {
			switch activeGesture {
			case .swipe(let display, let base):
				return (PlayerScrubPreviewBubble(player: .shared, seekTime: display.seekValue,
												 style: .swipe(base: base)), nil)
			case .adjust(let display):
				return (nil, display.verticalAdjustValue)
			}
		}, apply: { [weak self] snapshot, _ in
			guard let self else { return }
			self.displayPreview(snapshot.bubble)
			if self.gestureAdjustment != snapshot.value {
				self.gestureAdjustment = snapshot.value
				self.displayAdjustment()
			}
			self.setNeedsLayout()
		})
	}

	private func displayPreview(_ bubble: PlayerScrubPreviewBubble?) {
		guard let bubble else {
			retire(preview, animation: hudAnimation)
			preview = nil
			return
		}
		let view = mount(preview, PlayerSeekPreviewView(), animation: hudAnimation)
		preview = view
		view.configure(style: bubble.style, target: bubble.seekTime, duration: bubble.duration,
					   title: bubble.title, image: bubble.image, aspect: bubble.aspect,
					   fullscreen: bubble.fullscreen, speed: bubble.scrubSpeedMultiplier, accent: bubble.accent)
	}

	private func displayCommand() {
		if let value = keyboardCommand ?? suppliedCommand {
			command = mount(command, PlayerCommandHUDView(), animation: hudAnimation)
			command?.configure(value)
		} else {
			retire(command, animation: hudAnimation)
			command = nil
		}
	}

	private func displayAdjustment() {
		if let value = gestureAdjustment ?? keyboardVolume {
			adjustment = mount(adjustment, PlayerAdjustmentView(), animation: hudAnimation)
			adjustment?.configure(volume: gestureAdjustment == nil || gestureIsVolume, value: value)
			if let adjustment { bringSubviewToFront(adjustment) }
		} else {
			retire(adjustment, animation: hudAnimation)
			adjustment = nil
		}
	}

	private func receiveKeyboard(_ notification: Notification) {
		guard let duration = keyboardDuration?(), let info = notification.userInfo,
			  let kind = info["kind"] as? String else { return }
		switch kind {
		case "volume":
			guard let value = (info["value"] as? NSNumber)?.doubleValue, value.isFinite else { return }
			showKeyboard(command: nil, volume: min(1, max(0, value)))
		case "mute":
			guard let value = (info["isMuted"] as? NSNumber)?.boolValue else { return }
			showKeyboard(command: .mute(value), volume: nil)
		case "seek":
			guard let delta = (info["delta"] as? NSNumber)?.doubleValue, delta.isFinite,
				  let target = (info["target"] as? NSNumber)?.doubleValue, target.isFinite else { return }
			showKeyboard(command: .seek(delta: delta, target: target, duration: duration), volume: nil)
		case "chapter":
			guard let title = info["title"] as? String, !title.isEmpty,
				  let time = (info["time"] as? NSNumber)?.doubleValue, time.isFinite else { return }
			let isNext = (info["isNext"] as? NSNumber)?.boolValue ?? true
			showKeyboard(command: .chapter(title: title, time: time, isNext: isNext), volume: nil)
		default: break
		}
	}

	private func showKeyboard(command: PlayerCommandHUDView.Command?, volume: Double?) {
		keyboardDismiss?.cancel()
		keyboardCommand = command
		keyboardVolume = volume
		displayCommand()
		displayAdjustment()
		setNeedsLayout()
		keyboardDismiss = Task { @MainActor [weak self] in
			do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
			guard let self else { return }
			self.keyboardCommand = nil
			self.keyboardVolume = nil
			self.keyboardDismiss = nil
			self.displayCommand()
			self.displayAdjustment()
			self.setNeedsLayout()
		}
	}

	private func clearKeyboard() {
		keyboardDismiss?.cancel()
		keyboardDismiss = nil
		keyboardCommand = nil
		keyboardVolume = nil
		keyboardDuration = nil
		keyboardScope = nil
	}

	private func mount<V: UIView>(_ current: V?, _ create: @autoclosure () -> V, animation: Animation?) -> V {
		if let current { return current }
		let view = create()
		addSubview(view)
		if let animation, window != nil {
			view.alpha = 0
			UIView.animate(animation) { view.alpha = 1 }
		}
		return view
	}

	private func retire(_ view: UIView?, animation: Animation?) {
		guard let view else { return }
		view.isUserInteractionEnabled = false
		view.accessibilityElementsHidden = true
		if let animation, window != nil {
			UIView.animate(animation) { view.alpha = 0 } completion: { view.removeFromSuperview() }
		} else {
			view.removeFromSuperview()
		}
	}

	func reset() {
		gestureRevision &+= 1
		gesture = nil
		gestureBinder.stop()
		playbackObserver.bind(nil)
		clearKeyboard()
		suppliedCommand = nil
		gestureAdjustment = nil
		mute?.onUnmute = nil
		notice?.clearAction()
		for view in subviews {
			view.layer.removeAllAnimations()
			view.removeFromSuperview()
		}
		preview = nil
		command = nil
		fastForward = nil
		notice = nil
		mute = nil
		adjustment = nil
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		var y = top
		let limit = CGSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude)
		let rows: [UIView?] = [preview, command, fastForward, notice]
		for case let row? in rows {
			let size = row.sizeThatFits(limit)
			if row === command, case let .skip(delta) = keyboardCommand ?? suppliedCommand {
				let area = foldingInlineSafeFrame
				let x = area.minX + area.width * (delta < 0 ? 0.2 : 0.8)
				row.frame = CGRect(x: min(max(area.minX, x - size.width / 2), area.maxX - size.width),
								   y: area.midY - size.height / 2, width: size.width, height: size.height)
				continue
			}
			row.frame = CGRect(x: bounds.midX - size.width / 2, y: y, width: size.width, height: size.height)
			y += size.height + 6
		}
		if let mute {
			let size = mute.sizeThatFits(CGSize(width: max(0, bounds.width - leading), height: limit.height))
			let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
			mute.frame = CGRect(x: rtl ? bounds.width - leading - size.width : leading,
								y: muteTop, width: size.width, height: size.height)
		}
		if let adjustment {
			adjustment.bounds.size = adjustment.intrinsicContentSize
			adjustment.center = CGPoint(x: bounds.midX, y: bounds.midY)
		}
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}
}

struct PlayerStageAccessories {
	struct Strip {
		let owner: String
		let current: Bool
		let radius: CGFloat
		let mode: InlineSeekStripView.Mode
	}

	let player: PlayerViewModel
	let captions: PlayerSubtitleOverlayView.Presentation?
	let strip: Strip?
	let chrome: PlayerChromeInsets
	let fullscreen: Bool
	let portrait: Bool
	let controls: Bool
	let corner: Bool
	let stalled: Bool
	let suppressed: Bool
	let skip: PlayerStageAccessoriesView.Skip?

	@MainActor
	func apply(to view: PlayerStageAccessoriesView, display: PlayerControlsDisplay,
			   preferences: PlayerControlsContainer.Preferences, reduceMotion: Bool) {
		view.bindMedia(player: player, captions: captions, strip: strip,
					   display: display, preferences: preferences,
					   reduceMotion: reduceMotion)
		let loadingMode = PlayerLoadingDisplayMode(rawValue: preferences.loading)
			?? (preferences.legacySpeed ? .seekBarCapsule : .centerOverlay)
		let visible = corner && PlayerBufferingPresentationPolicy.shouldShowFullscreenCornerStallBadge(
			isFullscreen: fullscreen, isPortraitImmersive: portrait,
			loadingDisplayMode: loadingMode, controlsOrSeekVisible: controls, isSuppressed: suppressed)
		view.configure(player: player, chrome: chrome, fullscreen: fullscreen, portrait: portrait,
					   cornerVisible: visible, stalled: stalled, skip: skip, reduceMotion: reduceMotion)
	}

}

final class PlayerStageAccessoriesView: UIView {
	struct Skip {
		let category: SponsorCategory
		let atTop: Bool
		let notice: Bool
		let controls: Bool
		let perform: () -> Void
	}

	private let corner = PlayerBufferingView()
	private var subtitles: PlayerSubtitleOverlayView?
	private var seekStrip: InlineSeekStripView?

	func bindMedia(player: PlayerViewModel, captions: PlayerSubtitleOverlayView.Presentation?,
				   strip: PlayerStageAccessories.Strip?, display: PlayerControlsDisplay,
				   preferences: PlayerControlsContainer.Preferences, reduceMotion: Bool) {
		if let captions {
			let overlay = subtitles ?? PlayerSubtitleOverlayView(frame: bounds)
			if subtitles == nil {
				insertSubview(overlay, at: 0)
				subtitles = overlay
			}
			overlay.bind(player: player, presentation: captions, reduceMotion: reduceMotion)
		} else {
			removeSubtitles()
		}
		if let strip {
			let bar = seekStrip ?? InlineSeekStripView(frame: .zero)
			if seekStrip == nil {
				insertSubview(bar, belowSubview: corner)
				seekStrip = bar
			}
			bar.bind(strip.mode, player: player, owner: strip.owner, isCurrentOwner: strip.current,
					 inlineCornerRadius: strip.radius, display: display, preferences: preferences)
		} else {
			removeSeekStrip()
		}
		setNeedsLayout()
	}

	private func removeSubtitles() {
		subtitles?.unbind()
		subtitles?.removeFromSuperview()
		subtitles = nil
	}

	private func removeSeekStrip() {
		seekStrip?.detach()
		seekStrip?.removeFromSuperview()
		seekStrip = nil
	}
	private var button: SponsorSkipButton?
	private var chrome = PlayerChromeInsets.zero
	private var fullscreen = false
	private var portrait = false
	private var skip: Skip?
	private let speedBinder = ObservationBinder<String?>()
	private weak var player: PlayerViewModel?
	private var stalled = false
	private var reduced = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(corner)
		registerForTraitChanges([UITraitLayoutDirection.self, UITraitPreferredContentSizeCategory.self]) {
			(view: PlayerStageAccessoriesView, _) in view.setNeedsLayout()
		}
	}

	required init?(coder: NSCoder) { nil }

	func configure(player: PlayerViewModel, chrome: PlayerChromeInsets, fullscreen: Bool, portrait: Bool,
				   cornerVisible: Bool, stalled: Bool, skip: Skip?, reduceMotion: Bool) {
		let old = self.skip
		self.skip = skip
		self.chrome = chrome
		self.fullscreen = fullscreen
		self.portrait = portrait
		self.reduced = reduceMotion
		self.stalled = stalled
		if self.player !== player { speedBinder.stop() }
		self.player = player
		if cornerVisible {
			updateCorner()
		} else {
			speedBinder.stop()
			corner.reset()
		}
		let animate = !reduceMotion && window != nil && bounds.width > 0
		let duration = AppMotionPolicy.duration(for: .microControl, reduceMotion: reduceMotion)
		setNeedsLayout()
		if let skip {
			let item = button ?? SponsorSkipButton(frame: .zero)
			if button == nil { button = item; addSubview(item) }
			item.configure(category: skip.category, perform: skip.perform)
			if old == nil && animate {
				layoutIfNeeded()
				item.alpha = 0
				item.transform = CGAffineTransform(translationX: exitOffset(item), y: 0)
				UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .curveEaseInOut]) {
					item.alpha = 1
					item.transform = .identity
				}
			} else if let old, animate, old.notice != skip.notice || old.controls != skip.controls {
				let time = old.controls != skip.controls
					? AppMotionPolicy.duration(for: .control, reduceMotion: false) : duration
				UIView.animate(withDuration: time, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
					self.layoutIfNeeded()
				}
			}
		} else if let item = button {
			button = nil
			item.reset()
			item.isUserInteractionEnabled = false
			item.accessibilityElementsHidden = true
			guard animate else { item.removeFromSuperview(); return }
			let offset = exitOffset(item)
			UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
				item.alpha = 0
				item.transform = CGAffineTransform(translationX: offset, y: 0)
			} completion: { _ in item.removeFromSuperview() }
		}
	}

	private func exitOffset(_ item: UIView) -> CGFloat {
		effectiveUserInterfaceLayoutDirection == .rightToLeft ? -item.frame.maxX : bounds.width - item.frame.minX
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			speedBinder.suspend()
		} else {
			speedBinder.resume()
		}
	}

	private func updateCorner() {
		guard let player else { return }
		if player.mode != .offline && (stalled || corner.isPresented) {
			speedBinder.start(derive: {
				PlayerBufferingPresentationPolicy.formattedNetworkSpeed(player.stats.networkSpeed, mode: player.mode)
			}, apply: { [weak self] speed, _ in
				guard let self else { return }
				self.corner.configure(style: .corner, buffering: self.stalled, suppressed: false, speed: speed,
									  reports: false, reduceMotion: self.reduced, accent: .biliAccent)
				self.setNeedsLayout()
			})
		} else {
			speedBinder.stop()
			corner.configure(style: .corner, buffering: stalled, suppressed: false, speed: nil,
							 reports: false, reduceMotion: reduced, accent: .biliAccent)
			setNeedsLayout()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		subtitles?.frame = bounds
		let area = fullscreen ? bounds : foldingInlineSafeFrame
		if let seekStrip {
			let height = seekStrip.intrinsicContentSize.height
			seekStrip.frame = CGRect(x: area.minX, y: bounds.maxY - height, width: area.width, height: height)
		}
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let leading = max(16, chrome.horizontal + 12)
		let badge = corner.sizeThatFits(CGSize(width: max(0, area.width - leading), height: bounds.height))
		corner.frame = CGRect(x: rtl ? area.maxX - leading - badge.width : area.minX + leading,
							  y: bounds.height - max(14, chrome.bottom + 8) - badge.height,
							  width: badge.width, height: badge.height)
		guard let button, let skip else { return }
		let trailing: CGFloat = skip.atTop ? 16 : portrait ? 20 : (fullscreen ? 4 : 12) + chrome.horizontal
		let bottom: CGFloat = portrait ? 24 : skip.controls ? (fullscreen ? 104 : 88) : (fullscreen ? 28 : 16)
		let width = min(max(0, area.width - trailing), button.intrinsicContentSize.width)
		let height = max(44, button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
		let y = skip.atTop ? chrome.top + (skip.notice ? 102 : 54) : bounds.height - bottom - chrome.bottom - height
		button.bounds.size = CGSize(width: width, height: height)
		button.center = CGPoint(x: rtl ? area.minX + trailing + width / 2 : area.maxX - trailing - width / 2, y: y + height / 2)
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		if let hit = super.hitTest(point, with: event) {
			return hit === self ? nil : hit
		}
		guard point.y >= bounds.maxY, point.x >= bounds.minX, point.x < bounds.maxX,
			  isUserInteractionEnabled, !isHidden, alpha > 0.01, let seekStrip else { return nil }
		return seekStrip.extendedBarHit(at: seekStrip.convert(point, from: self), with: event)
	}

	func detach() {
		removeSubtitles()
		removeSeekStrip()
		speedBinder.stop()
		player = nil
		corner.reset()
		skip = nil
		button?.reset()
		button?.removeFromSuperview()
		button = nil
	}
}

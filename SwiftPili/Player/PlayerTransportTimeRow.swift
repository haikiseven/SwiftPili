import Observation
import SwiftUI
import UIKit

enum PlayerTransportReadout: Equatable {
	case finite(elapsed: String, duration: String, chapterTitle: String? = nil)
	case live(networkSpeed: Double?)
}

struct PlayerTransportReadoutKey: Equatable {
	let player: ObjectIdentifier
	let backend: ObjectIdentifier
	let isCurrentOwner: Bool
	let currentOwner: String
	let ownerLeaseGeneration: UInt64
	let loadGeneration: Int
	let playerGeneration: Int
	let mode: PlayerMode
	let currentURL: URL?
	let currentAid: Int?
	let currentCid: Int?
	let chapterRevision: UInt64
	let showsNetworkSpeed: Bool
	let isBuffering: Bool
	let isCenterBufferingOverlayPresented: Bool
	let localeIdentifier: String
	let isSeeking: Bool
}

struct PlayerTransportPreferences: DynamicProperty {
	@AppStorage(PlayerPlaybackPreferences.loadingDisplayModeKey) private var loadingDisplayModeRaw = ""
	@AppStorage("show_network_speed") private var legacyShowNetworkSpeed = false

	var showNetworkSpeed: Bool {
		_ = loadingDisplayModeRaw
		_ = legacyShowNetworkSpeed
		return PlayerPlaybackPreferences.loadingDisplayMode == .seekBarCapsule
	}
}

@MainActor
struct PlayerTransportTimeRow {
	let player: PlayerViewModel
	let owner: PlayerBottomChromeOwner
	let gestureDisplay: PlayerGestureDisplay
	let showNetworkSpeed: Bool
	let accessibilityEnabled: Bool
	let localeIdentifier: String
	let accent: UIColor
	let reduceMotion: Bool
	var onOpenChapters: (() -> Void)? = nil

	func matches(_ other: Self) -> Bool {
		player === other.player && owner == other.owner && gestureDisplay === other.gestureDisplay
			&& showNetworkSpeed == other.showNetworkSpeed && accessibilityEnabled == other.accessibilityEnabled
			&& localeIdentifier == other.localeIdentifier && accent == other.accent && reduceMotion == other.reduceMotion
			&& (onOpenChapters == nil) == (other.onOpenChapters == nil)
	}

	func trackedSample() -> (key: PlayerTransportReadoutKey, value: PlayerTransportReadout?) {
		let current = owner.isCurrent(for: player)
		let key = PlayerTransportReadoutKey(
			player: ObjectIdentifier(player),
			backend: ObjectIdentifier(player.backend),
			isCurrentOwner: current,
			currentOwner: player.ownerKey,
			ownerLeaseGeneration: player.ownerLeaseGeneration,
			loadGeneration: player.loadGeneration,
			playerGeneration: player.playerGeneration,
			mode: player.mode,
			currentURL: player.currentURL,
			currentAid: player.currentAid,
			currentCid: player.currentCid,
			chapterRevision: PlayerChapterStore.shared.revision,
			showsNetworkSpeed: showNetworkSpeed,
			isBuffering: player.isBuffering,
			isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
			localeIdentifier: localeIdentifier,
			isSeeking: current && gestureDisplay.isSeeking
		)
		let active = player.showControls || key.isSeeking || accessibilityEnabled
		return (key, active ? captureCurrentReadout(for: key) : nil)
	}

	fileprivate func captureCurrentReadout(for key: PlayerTransportReadoutKey) -> PlayerTransportReadout {
		if key.mode.isSeekable {
			let elapsed = key.isSeeking ? gestureDisplay.seekValue
				: (key.isCurrentOwner ? player.displayTime : 0)
			let elapsedText = FormatUtils.duration(max(0, PlayerHUDTime.seconds(elapsed)))
			let duration = FormatUtils.duration(max(0, PlayerHUDTime.seconds(key.isCurrentOwner ? player.duration : 0)))
			let chapterTitle: String?
			if key.isCurrentOwner {
				let chapters = player.videoChapters
				if !chapters.isEmpty {
					chapterTitle = VideoChapter.activeChapter(at: elapsed, in: chapters)?.title
						?? String(localized: "Chapters")
				} else {
					chapterTitle = nil
				}
			} else {
				chapterTitle = nil
			}
			return .finite(
				elapsed: elapsedText,
				duration: duration,
				chapterTitle: chapterTitle
			)
		}
		return .live(networkSpeed: captureLiveNetworkSpeed(for: key))
	}

	private func captureLiveNetworkSpeed(for key: PlayerTransportReadoutKey) -> Double? {
		guard key.showsNetworkSpeed,
			  key.isCurrentOwner,
			  key.mode != .offline,
			  !key.isBuffering,
			  !key.isCenterBufferingOverlayPresented else {
			return nil
		}
		return player.stats.networkSpeed
	}
}

@MainActor
private final class PlayerTransportChapterButton: UIButton {
	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		// Extend upward so taps stay comfortable without stealing touches from the seek bar below.
		let expanded = CGRect(
			x: bounds.minX - 6,
			y: bounds.minY - 14,
			width: bounds.width + 12,
			height: bounds.height + 16
		)
		return expanded.contains(point)
	}
}

@MainActor
final class PlayerTransportReadoutView: UIView {
	private static let badgeHeight: CGFloat = 21
	private let elapsed = PlayerHUDCapsule.label(.caption1, weight: .medium, digits: true)
	private let chapterButton = PlayerTransportChapterButton(type: .system)
	private let duration = PlayerHUDCapsule.label(.caption1, weight: .medium, digits: true, alpha: 0.68)
	private let live = PlayerHUDCapsule.label(.subheadline, weight: .bold)
	private let dot = UIView()
	private let speed = PlayerHUDCapsule.label(.caption2, digits: true)
	private let arrow = PlayerHUDCapsule.symbol("arrow.down.circle.fill", size: 11)
	private lazy var badge = PlayerHUDCapsule([arrow, speed], spacing: 4, border: 0.18)
	private var reserveHeight = false
	private var source: PlayerTransportTimeRow?
	private var onOpenChapters: (() -> Void)?
	private var currentChapterTitle: String?
	private var observationID: UInt64 = 0
	private var memo: (key: PlayerTransportReadoutKey, value: PlayerTransportReadout)?

	func bind(_ next: PlayerTransportTimeRow) {
		onOpenChapters = next.onOpenChapters
		chapterButton.isEnabled = next.onOpenChapters != nil
		if let source, source.matches(next) { return }
		isHidden = true
		source = next
		memo = nil
		restartObservation()
	}

	func unbind() {
		observationID &+= 1
		source = nil
		onOpenChapters = nil
		currentChapterTitle = nil
		memo = nil
		chapterButton.isHidden = true
		speed.layer.removeAnimation(forKey: "speed")
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		restartObservation()
	}

	private func restartObservation() {
		observationID &+= 1
		guard window != nil, source != nil else { return }
		// Never subscribe the surrounding SwiftUI update to the playback clock or scrub position.
		Task { @MainActor [weak self, observationID] in self?.refresh(observationID) }
	}

	private func refresh(_ id: UInt64) {
		guard observationID == id, window != nil, let source else { return }
		let (key, sample) = withObservationTracking {
			source.trackedSample()
		} onChange: { [weak self] in
			Task { @MainActor in self?.refresh(id) }
		}
		// A hidden row only samples once per identity, outside the tracked scope.
		if memo?.key == key, sample == nil || memo?.value == sample { return }
		let value = sample ?? source.captureCurrentReadout(for: key)
		memo = (key, value)
		let oldHeight = intrinsicContentSize.height
		configure(value, mode: key.mode, seeking: key.isSeeking,
				  reserveHeight: key.showsNetworkSpeed && key.mode != .offline,
				  accent: source.accent, reduceMotion: source.reduceMotion)
		isHidden = false
		if oldHeight != intrinsicContentSize.height { superview?.setNeedsLayout() }
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = true
		dot.backgroundColor = .systemRed
		dot.layer.cornerRadius = 4
		live.textColor = .systemRed
		live.text = LiveRoomPlaybackState.live.listBadgeText
		badge.insets = .init(top: 0, left: 7, bottom: 0, right: 7)
		badge.layer.borderWidth = 0.65
		badge.overrideUserInterfaceStyle = .dark
		badge.contentView.backgroundColor = .black.withAlphaComponent(0.32)
		for label in [elapsed, duration] {
			label.adjustsFontSizeToFitWidth = true
			label.minimumScaleFactor = 0.8
			label.isUserInteractionEnabled = false
		}
		chapterButton.isHidden = true
		chapterButton.contentHorizontalAlignment = .leading
		chapterButton.accessibilityIdentifier = "player.transport.chapter"
		chapterButton.accessibilityLabel = String(localized: "Chapters")
		chapterButton.addAction(UIAction { [weak self] _ in
			self?.onOpenChapters?()
		}, for: .touchUpInside)
		layer.shadowOffset = CGSize(width: 0, height: 0.5)
		layer.shadowRadius = 1.5
		layer.shadowOpacity = 0.45
		layer.shadowColor = UIColor.black.cgColor
		for item in [elapsed, chapterButton, duration, live, dot, badge] { addSubview(item) }
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	private func applyChapterTitle(_ title: String?, seeking: Bool, accent: UIColor) {
		currentChapterTitle = title
		guard let title, !title.isEmpty else {
			chapterButton.isHidden = true
			chapterButton.accessibilityValue = nil
			return
		}
		var config = UIButton.Configuration.plain()
		config.contentInsets = .zero
		config.title = title
		config.titleLineBreakMode = .byTruncatingTail
		config.image = UIImage(
			systemName: "chevron.right",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
		)
		config.imagePlacement = .trailing
		config.imagePadding = 3
		config.baseForegroundColor = seeking ? accent : UIColor.white.withAlphaComponent(0.86)
		let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
			for: .systemFont(ofSize: 12, weight: .medium),
			compatibleWith: traitCollection
		)
		config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
			var out = incoming
			out.font = font
			return out
		}
		chapterButton.configuration = config
		chapterButton.isHidden = false
		chapterButton.isEnabled = onOpenChapters != nil
		chapterButton.accessibilityValue = title
	}

	func configure(_ readout: PlayerTransportReadout, mode: PlayerMode, seeking: Bool,
				   reserveHeight: Bool, accent: UIColor, reduceMotion: Bool = false) {
		self.reserveHeight = reserveHeight
		let previousSpeed = speed.text
		if reduceMotion { speed.layer.removeAnimation(forKey: "speed") }
		switch readout {
		case let .finite(current, total, chapterTitle):
			layer.shadowOpacity = 0.45
			elapsed.text = current
			duration.text = total
			elapsed.textColor = seeking ? accent : .white.withAlphaComponent(0.95)
			if seeking {
				let base = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
				elapsed.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: base, compatibleWith: traitCollection)
			} else {
				elapsed.font = duration.font
			}
			applyChapterTitle(chapterTitle, seeking: seeking, accent: accent)
			speed.text = nil
			live.isHidden = true
		case .live(let rate):
			layer.shadowOpacity = 0.40
			elapsed.text = nil
			duration.text = nil
			applyChapterTitle(nil, seeking: false, accent: accent)
			live.isHidden = false
			let text = rate.flatMap { PlayerBufferingPresentationPolicy.formattedNetworkSpeed($0, mode: mode) }
			if previousSpeed != text, previousSpeed != nil, text != nil, !reduceMotion,
			   window != nil, UIView.areAnimationsEnabled {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = 0.18
				fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
				speed.layer.add(fade, forKey: "speed")
			}
			speed.text = text
			let active = rate.map { $0.isFinite && $0 >= 1 } ?? false
			arrow.tintColor = active ? accent : .white.withAlphaComponent(0.55)
			speed.textColor = .white.withAlphaComponent(active ? 0.94 : 0.76)
		}
		dot.isHidden = live.isHidden
		elapsed.isHidden = !live.isHidden
		duration.isHidden = !live.isHidden
		badge.isHidden = speed.text == nil
		if badge.isHidden { speed.layer.removeAnimation(forKey: "speed") }
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		guard !isHidden, alpha > 0.01, !chapterButton.isHidden, chapterButton.isEnabled else { return nil }
		let local = convert(point, to: chapterButton)
		return chapterButton.point(inside: local, with: event) ? chapterButton : nil
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		guard !isHidden, alpha > 0.01, !chapterButton.isHidden, chapterButton.isEnabled else { return false }
		let local = convert(point, to: chapterButton)
		return chapterButton.point(inside: local, with: event)
	}

	override var intrinsicContentSize: CGSize {
		if live.isHidden {
			return CGSize(width: elapsed.intrinsicContentSize.width + duration.intrinsicContentSize.width + 8,
						  height: max(elapsed.intrinsicContentSize.height, duration.intrinsicContentSize.height))
		}
		let badgeSize = badge.sizeThatFits(CGSize(width: 500, height: 100))
		return CGSize(width: 16 + live.intrinsicContentSize.width + (badge.isHidden ? 0 : badgeSize.width + 8),
					  height: max(live.intrinsicContentSize.height, reserveHeight || !badge.isHidden ? Self.badgeHeight : 0))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		func place(_ item: UIView, leading: CGFloat, width: CGFloat, height: CGFloat) {
			item.frame = CGRect(x: rtl ? bounds.width - leading - width : leading, y: (bounds.height - height) / 2,
								width: width, height: height)
		}
		if live.isHidden {
			// A short elapsed time must leave room for an hour-long duration (and vice versa).
			let available = max(0, bounds.width - 8)
			let start = elapsed.intrinsicContentSize.width
			let end = duration.intrinsicContentSize.width
			let scale = min(1, available / max(1, start + end))
			let startWidth = start * scale
			let endWidth = end * scale
			place(elapsed, leading: 0, width: startWidth, height: bounds.height)
			place(duration, leading: bounds.width - endWidth, width: endWidth, height: bounds.height)
			if let title = currentChapterTitle, !title.isEmpty {
				let gap: CGFloat = 10
				let middleStart = startWidth + gap
				let middleLimit = bounds.width - endWidth - middleStart - gap
				if middleLimit >= 36 {
					let fit = chapterButton.sizeThatFits(CGSize(width: middleLimit, height: bounds.height))
					chapterButton.isHidden = false
					place(chapterButton, leading: middleStart, width: min(ceil(fit.width), middleLimit), height: bounds.height)
				} else {
					chapterButton.isHidden = true
				}
			} else {
				chapterButton.isHidden = true
			}
		} else {
			let titleWidth = min(live.intrinsicContentSize.width, max(0, bounds.width - 16))
			place(dot, leading: 0, width: 8, height: 8)
			place(live, leading: 16, width: titleWidth, height: bounds.height)
			if !badge.isHidden {
				let fit = badge.sizeThatFits(bounds.size)
				let width = min(fit.width, max(0, bounds.width - titleWidth - 24))
				place(badge, leading: bounds.width - width, width: width, height: Self.badgeHeight)
			}
		}
	}
}

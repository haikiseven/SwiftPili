import UIKit

@MainActor
final class PlayerHUDCapsule: UIVisualEffectView {
	let stack = UIStackView()
	var insets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
	var maximumWidth: CGFloat = .greatestFiniteMagnitude

	init(_ views: [UIView], spacing: CGFloat = 6, border: CGFloat = 0) {
		super.init(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
		clipsToBounds = true
		layer.cornerCurve = .continuous
		layer.borderWidth = border > 0 ? 0.5 : 0
		layer.borderColor = UIColor.white.withAlphaComponent(border).cgColor
		stack.alignment = .center
		stack.spacing = spacing
		views.forEach { stack.addArrangedSubview($0) }
		contentView.addSubview(stack)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let fit = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return CGSize(width: min(size.width, maximumWidth, ceil(fit.width) + insets.left + insets.right),
					  height: ceil(fit.height) + insets.top + insets.bottom)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
		stack.frame = bounds.inset(by: insets)
	}

	static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .semibold, digits: Bool = false) -> UIFont {
		let size = UIFont.preferredFont(forTextStyle: style, compatibleWith:
			UITraitCollection(preferredContentSizeCategory: .large)).pointSize
		let base: UIFont = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
								 : .systemFont(ofSize: size, weight: weight)
		return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
	}

	static func label(_ style: UIFont.TextStyle, weight: UIFont.Weight = .semibold,
					  digits: Bool = false, alpha: CGFloat = 1) -> UILabel {
		let label = UILabel()
		label.font = font(style, weight: weight, digits: digits)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = .white.withAlphaComponent(alpha)
		label.textAlignment = .center
		return label
	}

	static func symbol(_ name: String, size: CGFloat = 15) -> UIImageView {
		let image = UIImageView(image: UIImage(systemName: name))
		image.preferredSymbolConfiguration = .init(pointSize: size, weight: .semibold)
		image.tintColor = .white
		image.contentMode = .scaleAspectFit
		image.setContentCompressionResistancePriority(.required, for: .horizontal)
		return image
	}
}

enum PlayerHUDTime {
	static func seconds(_ value: TimeInterval) -> Int {
		guard value.isFinite else { return 0 }
		return Int(min(max(value, -Double(Int32.max)), Double(Int32.max)))
	}

	static func position(_ target: TimeInterval, _ duration: TimeInterval) -> String {
		"\(FormatUtils.duration(max(0, seconds(target)))) / \(FormatUtils.duration(max(0, seconds(duration))))"
	}
}

@MainActor
final class PlayerCommandHUDView: UIView {
	enum Command {
		case seek(delta: TimeInterval, target: TimeInterval, duration: TimeInterval)
		case skip(TimeInterval)
		case mute(Bool)
		case fastForward(Float)
		case chapter(title: String, time: TimeInterval, isNext: Bool)
	}

	private let icon = PlayerHUDCapsule.symbol("forward.fill")
	private let text = PlayerHUDCapsule.label(.subheadline)
	private let position = PlayerHUDCapsule.label(.subheadline, digits: true, alpha: 0.75)
	private lazy var pill = PlayerHUDCapsule([icon, text, position])

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		position.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		addSubview(pill)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ command: Command) {
		position.text = nil
		pill.maximumWidth = .greatestFiniteMagnitude
		pill.stack.spacing = 6
		let name: String
		switch command {
		case .skip(let delta):
			text.font = PlayerHUDCapsule.font(.subheadline, weight: .bold, digits: true)
			name = delta < 0 ? "backward.fill" : "forward.fill"
			let seconds = abs(delta).formatted(.number.precision(.fractionLength(0...1)))
			let signed = (delta < 0 ? "-" : "+") + seconds
			text.text = String(localized: "\(signed)s")
		case let .seek(delta, target, duration):
			text.font = PlayerHUDCapsule.font(.subheadline, weight: .bold, digits: true)
			let seconds = PlayerHUDTime.seconds(delta.rounded())
			if abs(seconds) == 10 {
				name = seconds < 0 ? "gobackward.10" : "goforward.10"
			} else {
				name = seconds < 0 ? "backward.fill" : "forward.fill"
			}
			text.text = (seconds < 0 ? "-" : "+") + "\(abs(seconds))s"
			if duration.isFinite, duration > 0 { position.text = PlayerHUDTime.position(target, duration) }
		case .mute(let muted):
			text.font = PlayerHUDCapsule.font(.subheadline)
			name = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
			text.text = muted ? String(localized: "Muted") : String(localized: "Unmuted")
		case .fastForward(let rate):
			pill.stack.spacing = 5
			text.font = PlayerHUDCapsule.font(.subheadline)
			name = "forward.fill"
			text.text = rate.formatted() + "×"
		case let .chapter(title, time, isNext):
			pill.maximumWidth = 320
			text.font = PlayerHUDCapsule.font(.subheadline, weight: .semibold)
			text.lineBreakMode = .byTruncatingTail
			name = isNext ? "forward.end.fill" : "backward.end.fill"
			text.text = title
			position.text = FormatUtils.duration(max(0, PlayerHUDTime.seconds(time)))
		}
		icon.image = UIImage(systemName: name)
		icon.preferredSymbolConfiguration = .init(font: position.font)
		position.isHidden = position.text == nil
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize { pill.sizeThatFits(size) }

	override func layoutSubviews() {
		super.layoutSubviews()
		pill.frame = bounds
	}
}

@MainActor
final class PlayerAdjustmentView: UIVisualEffectView {
	private let icon = PlayerHUDCapsule.symbol("sun.max.fill")
	private let track = UIView()
	private let fill = UIView()
	private var fraction: CGFloat = 0

	init() {
		super.init(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
		isUserInteractionEnabled = false
		layer.cornerRadius = 14
		clipsToBounds = true
		track.backgroundColor = .white.withAlphaComponent(0.25)
		fill.backgroundColor = .white
		track.layer.cornerRadius = 2
		fill.layer.cornerRadius = 2
		contentView.addSubview(icon)
		contentView.addSubview(track)
		track.addSubview(fill)
		isAccessibilityElement = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(volume: Bool, value: Double) {
		fraction = value.isFinite ? min(1, max(0, value)) : 0
		let name = volume
			? (fraction <= 0.001 ? "speaker.slash.fill" : fraction < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
			: (fraction < 0.5 ? "sun.min.fill" : "sun.max.fill")
		icon.image = UIImage(systemName: name)
		accessibilityLabel = volume ? String(localized: "Volume") : String(localized: "Brightness")
		accessibilityValue = "\(Int((fraction * 100).rounded()))%"
		setNeedsLayout()
	}

	override var intrinsicContentSize: CGSize { CGSize(width: 160, height: 42) }

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		icon.frame = CGRect(x: rtl ? bounds.width - 38 : 16, y: bounds.midY - 11, width: 22, height: 22)
		track.frame = CGRect(x: rtl ? 16 : 48, y: bounds.midY - 2, width: max(0, bounds.width - 64), height: 4)
		let width = track.bounds.width * fraction
		fill.frame = CGRect(x: rtl ? track.bounds.width - width : 0, y: 0, width: width, height: 4)
	}
}

@MainActor
final class PlayerMuteButton: UIButton {
	var onUnmute: (() -> Void)?
	private let label = PlayerHUDCapsule.label(.caption1, alpha: 0.95)
	private lazy var pill: PlayerHUDCapsule = {
		let icon = PlayerHUDCapsule.symbol("speaker.slash.fill", size: 12)
		icon.tintColor = label.textColor
		return PlayerHUDCapsule([icon, label], spacing: 5, border: 0.18)
	}()

	override init(frame: CGRect) {
		super.init(frame: frame)
		label.text = String(localized: "Muted")
		pill.insets = .init(top: 6, left: 10, bottom: 6, right: 10)
		pill.isUserInteractionEnabled = false
		addSubview(pill)
		accessibilityIdentifier = "player.userMuteBadge"
		accessibilityLabel = String(localized: "Mute / Unmute")
		accessibilityValue = label.text
		addAction(UIAction { [weak self] _ in self?.onUnmute?() }, for: .primaryActionTriggered)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let fit = pill.sizeThatFits(size)
		return CGSize(width: fit.width, height: max(44, fit.height))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let fit = pill.sizeThatFits(bounds.size)
		pill.frame = CGRect(x: 0, y: (bounds.height - fit.height) / 2, width: bounds.width, height: fit.height)
	}
}

@MainActor
final class PlayerSeekPreviewView: UIView {
	enum Style: Equatable { case strip, portrait, swipe(base: TimeInterval) }

	private let thumbnail = UIImageView()
	private let shadow = UIView()
	private let direction = PlayerHUDCapsule.symbol("forward.fill")
	private let offset = PlayerHUDCapsule.label(.subheadline, weight: .bold, digits: true)
	private let compactTime = PlayerHUDCapsule.label(.caption2, digits: true)
	private let largeTime = PlayerHUDCapsule.label(.subheadline, digits: true)
	private let chapter = PlayerHUDCapsule.label(.caption2, weight: .medium, alpha: 0.88)
	private let swipeChapter = PlayerHUDCapsule.label(.caption2, alpha: 0.92)
	private let fineIcon = PlayerHUDCapsule.symbol("tortoise.fill", size: 10)
	private let fineText = PlayerHUDCapsule.label(.caption2, alpha: 0.92)
	private lazy var timePill = PlayerHUDCapsule([direction, offset, compactTime, largeTime, chapter])
	private lazy var chapterPill = PlayerHUDCapsule([swipeChapter])
	private lazy var finePill = PlayerHUDCapsule([fineIcon, fineText], spacing: 4)
	private var thumbnailSize = CGSize.zero
	private var spacing: CGFloat = 4
	private struct Display: Equatable {
		let style: Style
		let position: Int
		let duration: Int
		let delta: Int
		let title: String?
		let speed: Double
		let full: Bool
		let thumbnailSize: CGSize?
	}
	private var display: Display?
	private var measurements: [(view: UIView, size: CGSize)]?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		shadow.layer.shadowColor = UIColor.black.cgColor
		shadow.layer.shadowOpacity = 0.42
		shadow.layer.shadowRadius = 8
		shadow.layer.shadowOffset = CGSize(width: 0, height: 3)
		thumbnail.contentMode = .scaleAspectFill
		thumbnail.clipsToBounds = true
		thumbnail.layer.cornerRadius = 8
		thumbnail.layer.cornerCurve = .continuous
		thumbnail.layer.borderWidth = 0.75
		thumbnail.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
		shadow.addSubview(thumbnail)
		chapterPill.insets = .init(top: 4, left: 10, bottom: 4, right: 10)
		finePill.insets = .init(top: 3, left: 8, bottom: 3, right: 8)
		largeTime.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		for view in [shadow, timePill, chapterPill, finePill] { addSubview(view) }
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) {
			(view: PlayerSeekPreviewView, _) in
			view.measurements = nil
			view.invalidateIntrinsicContentSize()
			view.setNeedsLayout()
			view.superview?.setNeedsLayout()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(style: Style, target: TimeInterval, duration: TimeInterval, title: String?,
				   image: UIImage?, aspect: CGFloat, fullscreen: Bool, speed: Double, accent: UIColor) {
		let full = fullscreen || style == .portrait
		let height: CGFloat = full ? 96 : 68
		let ratio = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9.0
		thumbnailSize = CGSize(width: min(max(height * ratio, height * 0.6), full ? 184 : 132), height: height)
		if thumbnail.image !== image { thumbnail.image = image }
		if fineIcon.tintColor != accent { fineIcon.tintColor = accent }
		let delta: Int = if case .swipe(let base) = style { PlayerHUDTime.seconds(target - base) } else { 0 }
		let next = Display(style: style, position: PlayerHUDTime.seconds(target),
						   duration: PlayerHUDTime.seconds(duration), delta: delta, title: title,
						   speed: speed, full: full, thumbnailSize: image == nil ? nil : thumbnailSize)
		guard display != next else { return }
		display = next
		measurements = nil
		shadow.isHidden = image == nil
		spacing = style == .strip ? 4 : 6
		let position = PlayerHUDTime.position(target, duration)
		let swipe: Bool
		if case .swipe = style {
			swipe = true
			direction.preferredSymbolConfiguration = .init(font: largeTime.font)
			direction.image = UIImage(systemName: delta < 0 ? "backward.fill" : "forward.fill")
			offset.text = (delta < 0 ? "-" : "+") + FormatUtils.duration(abs(delta))
		} else {
			swipe = false
			offset.text = nil
		}
		timePill.stack.axis = swipe ? .horizontal : .vertical
		timePill.stack.spacing = swipe ? 5 : 2
		timePill.insets = switch style {
		case .strip: .init(top: 4, left: 10, bottom: 4, right: 10)
		case .portrait: .init(top: 6, left: 14, bottom: 6, right: 14)
		case .swipe: .init(top: 6, left: 12, bottom: 6, right: 12)
		}
		timePill.maximumWidth = swipe ? .greatestFiniteMagnitude : (style == .portrait ? 268 : full ? 208 : 164)
		direction.isHidden = !swipe
		offset.isHidden = !swipe
		compactTime.text = style == .strip ? position : nil
		compactTime.isHidden = style != .strip
		largeTime.text = style == .strip ? nil : position
		largeTime.isHidden = style == .strip
		largeTime.textColor = .white.withAlphaComponent(swipe ? 0.75 : 1)
		chapter.text = swipe ? nil : title
		chapter.isHidden = chapter.text?.isEmpty != false
		swipeChapter.text = swipe ? title : nil
		chapterPill.isHidden = swipeChapter.text?.isEmpty != false
		chapterPill.maximumWidth = full ? 280 : 220
		fineText.text = swipe ? nil : PlayerFineScrubbingPolicy.localizedBadgeText(for: speed)
		finePill.isHidden = fineText.text == nil
		setNeedsLayout()
		invalidateIntrinsicContentSize()
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize { measure(width: size.width, layout: false) }

	override func layoutSubviews() {
		super.layoutSubviews()
		_ = measure(width: bounds.width, layout: true)
	}

	private func measure(width: CGFloat, layout: Bool) -> CGSize {
		guard width > 0 else { return .zero }
		var result = CGSize.zero
		// The capsules measure their unconstrained stack and clamp only its width.
		// Both the parent's fitting pass and our layout can reuse those measurements.
		if measurements == nil {
			let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
			measurements = [shadow, timePill, chapterPill, finePill].compactMap { view in
				guard !view.isHidden else { return nil }
				return (view, view === shadow ? thumbnailSize : view.sizeThatFits(unlimited))
			}
		}
		for (view, measured) in measurements ?? [] {
			var size = measured
			size.width = min(width, size.width)
			if result.height > 0 { result.height += spacing }
			if layout {
				view.frame = CGRect(x: (width - size.width) / 2, y: result.height, width: size.width, height: size.height)
				if view === shadow { thumbnail.frame = shadow.bounds }
			}
			result.height += size.height
			result.width = max(result.width, size.width)
		}
		return result
	}
}

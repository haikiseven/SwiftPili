import UIKit

@MainActor
enum DanmakuPanelControls {
	static func caption(_ title: String, overlay: Bool) -> UILabel {
		let label = UILabel()
		label.text = title
		label.font = UIKitFeedFont.systemFont(textStyle: .caption, weight: .medium, traitCollection: label.traitCollection)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = overlay ? .white.withAlphaComponent(0.78) : .secondaryLabel
		label.adjustsFontSizeToFitWidth = true
		label.minimumScaleFactor = 0.8
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		return label
	}

	static func row(_ views: [UIView], spacing: CGFloat, equal: Bool = false) -> UIStackView {
		let row = UIStackView(arrangedSubviews: views)
		row.spacing = spacing
		row.alignment = .center
		if equal { row.distribution = .fillEqually }
		return row
	}
}

final class DanmakuPanelPill: UIButton {
	private let text = UILabel()
	private let icon = UIImageView()
	private let symbol: String?
	private let overlay: Bool

	init(_ title: String, symbol: String? = nil, overlay: Bool) {
		self.overlay = overlay
		self.symbol = symbol
		super.init(frame: .zero)
		accessibilityLabel = title
		text.text = title
		text.adjustsFontForContentSizeCategory = true
		text.adjustsFontSizeToFitWidth = true
		text.minimumScaleFactor = symbol == nil ? 0.78 : 0.82
		text.textAlignment = .center
		icon.contentMode = .scaleAspectFit
		icon.preferredSymbolConfiguration = .init(font: UIKitFeedFont.systemFont(
			textStyle: .caption2, weight: .semibold, traitCollection: traitCollection))
		let content = UIStackView()
		content.alignment = .center
		content.spacing = 4
		content.isUserInteractionEnabled = false
		if symbol != nil {
			content.addArrangedSubview(icon)
			icon.widthAnchor.constraint(equalToConstant: 12).isActive = true
		}
		content.addArrangedSubview(text)
		addSubview(content)
		content.translatesAutoresizingMaskIntoConstraints = false
		let horizontal: CGFloat = symbol == nil ? 4 : 6
		let vertical: CGFloat = symbol == nil ? (overlay ? 5 : 6.5) : (overlay ? 5.5 : 7)
		NSLayoutConstraint.activate([
			content.centerXAnchor.constraint(equalTo: centerXAnchor),
			content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: horizontal),
			content.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
			content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical)
		])
		layer.borderWidth = 0.8
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var intrinsicContentSize: CGSize {
		CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
	}

	override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

	func update(active: Bool, accent: UIColor) {
		isSelected = active
		accessibilityTraits = active ? [.button, .selected] : .button
		if let symbol {
			icon.image = UIImage(systemName: active ? "checkmark" : symbol)
			accessibilityValue = active ? String(localized: "On") : String(localized: "Off")
		}
		text.font = UIKitFeedFont.systemFont(textStyle: .caption, weight: active ? .semibold : .medium,
											 traitCollection: traitCollection)
		if overlay {
			text.textColor = .white.withAlphaComponent(active ? 1 : 0.72)
			backgroundColor = active ? accent : .white.withAlphaComponent(0.10)
			layer.borderWidth = 0.8
			layer.borderColor = UIColor.white.withAlphaComponent(active ? 0.26 : 0.14).cgColor
		} else {
			text.textColor = active ? accent : .secondaryLabel
			backgroundColor = active ? accent.withAlphaComponent(0.15) : .tertiarySystemFill
			layer.borderWidth = active ? 0.8 : 0
			layer.borderColor = active
				? accent.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor
				: UIColor.clear.cgColor
		}
		icon.tintColor = text.textColor
	}
}

final class DanmakuPanelStepper: UIStackView {
	private let label: UILabel
	private let readout = UILabel()
	private let minus = UIButton(type: .custom)
	private let plus = UIButton(type: .custom)
	private let overlay: Bool
	private let range: ClosedRange<Double>
	private let step: Double
	private var value = 0.0
	private var repeating: Task<Void, Never>?
	private var didRepeat = false
	var onChange: ((Double) -> Void)?

	init(overlay: Bool, range: ClosedRange<Double>, step: Double) {
		self.overlay = overlay
		self.range = range
		self.step = step
		label = DanmakuPanelControls.caption("", overlay: overlay)
		super.init(frame: .zero)
		alignment = .center
		spacing = 8
		isAccessibilityElement = true
		accessibilityTraits = .adjustable
		readout.font = UIKitFeedFont.systemFont(textStyle: .caption, weight: .semibold, monospacedDigit: true,
											   traitCollection: traitCollection)
		readout.adjustsFontForContentSizeCategory = true
		readout.textColor = overlay ? .white : .label
		readout.textAlignment = .center
		readout.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		readout.widthAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
		addArrangedSubview(label)
		addArrangedSubview(DanmakuPanelControls.row([minus, readout, plus], spacing: 6))
		let symbol = UIImage.SymbolConfiguration(font: UIKitFeedFont.systemFont(
			textStyle: .caption, weight: .bold, traitCollection: traitCollection))
		for button in [minus, plus] {
			button.setImage(UIImage(systemName: button === plus ? "plus" : "minus",
									withConfiguration: symbol),
							for: .normal)
			button.widthAnchor.constraint(equalToConstant: overlay ? 32 : 36).isActive = true
			button.heightAnchor.constraint(equalToConstant: overlay ? 26 : 30).isActive = true
			button.layer.cornerRadius = overlay ? 13 : 15
			button.layer.borderWidth = overlay ? 0.8 : 0
			button.addTarget(self, action: #selector(start(_:)), for: .touchDown)
			button.addTarget(self, action: #selector(finish(_:)), for: .touchUpInside)
			button.addTarget(self, action: #selector(stop), for: [.touchCancel, .touchUpOutside, .touchDragExit])
		}
	}

	@available(*, unavailable)
	required init(coder: NSCoder) { fatalError() }

	func update(title: String, value: Double, accent: UIColor) {
		if label.text != title { stop() }
		label.text = title
		accessibilityLabel = title
		self.value = value
		readout.text = "\(Int((value * 100).rounded()))%"
		accessibilityValue = readout.text
		minus.accessibilityLabel = String(format: String(localized: "Decrease %@"), title)
		plus.accessibilityLabel = String(format: String(localized: "Increase %@"), title)
		for button in [minus, plus] {
			let enabled = button === plus ? value < range.upperBound - 0.0001 : value > range.lowerBound + 0.0001
			button.isEnabled = enabled
			if overlay {
				button.tintColor = .white.withAlphaComponent(enabled ? 1 : 0.28)
				button.backgroundColor = .white.withAlphaComponent(enabled ? 0.14 : 0.05)
				button.layer.borderColor = UIColor.white.withAlphaComponent(enabled ? 0.18 : 0.08).cgColor
			} else {
				button.tintColor = enabled ? accent : .secondaryLabel.withAlphaComponent(0.35)
				button.backgroundColor = enabled ? accent.withAlphaComponent(0.14) : .tertiarySystemFill
			}
		}
	}

	override func accessibilityIncrement() { nudge(plus) }
	override func accessibilityDecrement() { nudge(minus) }

	private func nudge(_ button: UIButton) {
		guard button.isEnabled else { return }
		let raw = value + (button === plus ? step : -step)
		let next = min(range.upperBound, max(range.lowerBound, (raw / step).rounded() * step))
		guard abs(next - value) > 0.0001 else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		onChange?(next)
	}

	@objc private func start(_ button: UIButton) {
		stop()
		didRepeat = false
		repeating = Task { [weak self, weak button] in
			try? await Task.sleep(for: .milliseconds(450))
			while !Task.isCancelled, let button, button.isEnabled, button.isTracking, self?.window != nil {
				self?.didRepeat = true
				self?.nudge(button)
				try? await Task.sleep(for: .milliseconds(110))
			}
		}
	}

	@objc private func finish(_ button: UIButton) {
		stop()
		if !didRepeat { nudge(button) }
		didRepeat = false
	}

	@objc func stop() {
		repeating?.cancel()
		repeating = nil
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil { stop() }
	}
}

import UIKit

@MainActor
public final class SubtitleCaptionView: UIView {
	private let primaryLine = CaptionLine(weight: .medium, alpha: 1)
	private let secondaryLine = CaptionLine(weight: .regular, alpha: 0.88)
	private var padding = UIEdgeInsets.zero
	private var spacing: CGFloat = 0

	public override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.cornerRadius = 7
		layer.cornerCurve = .continuous
		addSubview(primaryLine.label)
		addSubview(secondaryLine.label)
	}

	@available(*, unavailable)
	public required init?(coder: NSCoder) { fatalError() }

	public func configure(primary: String?, secondary: String?, fullscreen: Bool, scale: SubtitleFontSizeScale,
				   background: SubtitleBackgroundStyle, opacity: Double) {
		let unboxed = background == .noneWithStroke
		padding = unboxed ? UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
						  : UIEdgeInsets(top: 5, left: 11, bottom: 5, right: 11)
		spacing = fullscreen ? 4 : 2
		backgroundColor = switch background {
		case .noneWithStroke: .clear
		case .translucentBox: .black.withAlphaComponent(SubtitleStylePreferences.clampOpacity(opacity))
		case .solidBox: .black
		}
		primaryLine.update(in: self, unboxed: unboxed, text: primary,
						   size: (fullscreen ? 20 : 13) * scale.multiplier)
		secondaryLine.update(in: self, unboxed: unboxed, text: secondary,
							 size: max(10, (fullscreen ? 17 : 11) * scale.multiplier))
		isHidden = primaryLine.label.isHidden && secondaryLine.label.isHidden
		if isHidden { backgroundColor = .clear }
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	public override func sizeThatFits(_ size: CGSize) -> CGSize {
		measure(width: size.width, layout: false)
	}

	public override func layoutSubviews() {
		super.layoutSubviews()
		_ = measure(width: bounds.width, layout: true)
	}

	private func measure(width: CGFloat, layout: Bool) -> CGSize {
		guard !isHidden, width > 0 else { return .zero }
		let horizontal = padding.left + padding.right
		let available = max(1, width - horizontal)
		var widest: CGFloat = 0
		var y = padding.top
		for line in [primaryLine, secondaryLine] where !line.label.isHidden {
			if y > padding.top { y += spacing }
			let size = line.label.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
			let height = ceil(size.height)
			if layout { line.layout(in: CGRect(x: padding.left, y: y, width: available, height: height)) }
			y += height
			widest = max(widest, ceil(size.width))
		}
		return CGSize(width: min(width, widest + horizontal), height: y + padding.bottom)
	}
}

@MainActor
private final class CaptionLine {
	let label = UILabel()
	private let weight: UIFont.Weight
	private let alpha: CGFloat
	private var fontSize: CGFloat?
	private var unboxed = false
	private var renderedText: String?

	init(weight: UIFont.Weight, alpha: CGFloat) {
		self.weight = weight
		self.alpha = alpha
		label.isAccessibilityElement = true
		label.accessibilityTraits = .staticText
		label.textColor = UIColor.white.withAlphaComponent(alpha)
		label.clipsToBounds = false
		label.numberOfLines = 0
		label.textAlignment = .center
		label.lineBreakMode = .byWordWrapping
	}

	func update(in parent: UIView, unboxed: Bool, text: String?, size: CGFloat) {
		if label.superview !== parent { parent.addSubview(label) }
		let styleChanged = self.unboxed != unboxed
		self.unboxed = unboxed
		let content = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		label.isHidden = content.isEmpty
		guard !content.isEmpty else {
			renderedText = nil
			label.attributedText = nil
			label.text = nil
			layout(in: .zero)
			return
		}
		let sizeChanged = fontSize != size
		if sizeChanged {
			fontSize = size
			label.font = .systemFont(ofSize: size, weight: weight)
		}
		guard styleChanged || sizeChanged || renderedText != content else { return }
		renderedText = content
		// Bake shadow into the text bitmap once per cue instead of per-frame CALayer offscreen shadow passes.
		let shadow = NSShadow()
		shadow.shadowColor = UIColor.black.withAlphaComponent(unboxed ? 0.92 : 0.45)
		shadow.shadowBlurRadius = unboxed ? 2.8 : 1.0
		shadow.shadowOffset = CGSize(width: 0, height: unboxed ? 1.0 : 0.5)
		let paragraph = NSMutableParagraphStyle()
		paragraph.alignment = .center
		paragraph.lineBreakMode = .byWordWrapping
		label.attributedText = NSAttributedString(string: content, attributes: [
			.font: label.font as Any,
			.foregroundColor: UIColor.white.withAlphaComponent(alpha),
			.shadow: shadow,
			.paragraphStyle: paragraph
		])
	}

	func layout(in frame: CGRect) {
		label.frame = frame
	}
}

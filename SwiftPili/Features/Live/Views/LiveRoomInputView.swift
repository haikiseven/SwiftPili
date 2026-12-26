import UIKit

@MainActor
final class LiveRoomPillSurface: UIView {
	private let backdrop = UIVisualEffectView()
	private var usesGlass: Bool?
	private var reduced = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		backdrop.isUserInteractionEnabled = false
		if #available(iOS 26.0, *) {
			backdrop.cornerConfiguration = .capsule()
			backdrop.clipsToBounds = false
		} else {
			backdrop.clipsToBounds = true
		}
		addSubview(backdrop)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(glass: Bool, interactive: Bool, reduceTransparency: Bool) {
		guard glass != usesGlass || reduceTransparency != reduced else { return }
		usesGlass = glass
		reduced = reduceTransparency
		layer.shadowOpacity = 0
		backdrop.backgroundColor = nil
		if !glass || reduceTransparency {
			backdrop.effect = nil
			backdrop.clipsToBounds = true
			backdrop.backgroundColor = glass ? .secondarySystemGroupedBackground : .tertiarySystemFill
		} else if #available(iOS 26, *) {
			let effect = UIGlassEffect(style: .regular)
			effect.isInteractive = interactive
			backdrop.clipsToBounds = false
			backdrop.effect = effect
		} else {
			backdrop.clipsToBounds = true
			backdrop.effect = UIBlurEffect(style: .regular)
			layer.shadowOpacity = 0.14
			layer.shadowRadius = 12
			layer.shadowOffset = CGSize(width: 0, height: 4)
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		UIView.performWithoutAnimation {
			if backdrop.frame != bounds {
				backdrop.frame = bounds
			}
			if #unavailable(iOS 26.0) {
				backdrop.layer.cornerRadius = bounds.height / 2
			}
			if layer.shadowOpacity > 0 {
				layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
			}
		}
	}
}

@MainActor
final class LiveRoomInputView: UIView, UITextFieldDelegate {
	let pill = LiveRoomPillSurface()
	let field = UITextField()
	let sendButton = UIButton(type: .custom)
	private let bubble = UIImageView(image: UIImage(systemName: "bubble.left"))
	private let circle = UIView()
	private let arrow = UIImageView(image: UIImage(systemName: "arrow.up", withConfiguration:
		UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)))
	private let spinner = UIActivityIndicatorView(style: .medium)
	private var style: LiveDanmakuInputBar.Style?
	private var draft: LiveDanmakuDraftModel?
	private var onFocus: ((Bool) -> Void)?
	private var onSubmit: (() -> Void)?
	private var wantsFocus = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		field.delegate = self
		field.returnKeyType = .send
		field.font = .preferredFont(forTextStyle: .callout)
		field.adjustsFontForContentSizeCategory = true
		field.accessibilityLabel = String(localized: "Live chat message")
		field.addTarget(self, action: #selector(edited), for: .editingChanged)
		bubble.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .callout)
		bubble.adjustsImageSizeForAccessibilityContentSizeCategory = true
		bubble.isAccessibilityElement = false
		sendButton.addTarget(self, action: #selector(activateButton), for: .touchUpInside)
		circle.isUserInteractionEnabled = false
		circle.layer.cornerRadius = UnifiedComposerMetrics.sendButtonDiameter / 2
		spinner.color = .secondaryLabel
		addSubview(pill)
		[bubble, field, sendButton].forEach { pill.addSubview($0) }
		sendButton.addSubview(circle)
		[arrow, spinner].forEach { circle.addSubview($0) }
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.invalidateIntrinsicContentSize()
			self.setNeedsLayout()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var intrinsicContentSize: CGSize {
		let line = max(field.intrinsicContentSize.height, bubble.intrinsicContentSize.height)
		let height = max(UnifiedComposerMetrics.barMinHeight, line + 2 * UnifiedComposerMetrics.fieldVerticalPadding)
		return CGSize(width: UIView.noIntrinsicMetric, height: ceil(height) + 2 * AppSpacing.xs)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let inset = style == .floating ? 0 : AppSpacing.m
		pill.frame = bounds.insetBy(dx: inset, dy: AppSpacing.xs)
		let target = UnifiedComposerMetrics.hitTargetSize
		let diameter = UnifiedComposerMetrics.sendButtonDiameter
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let leading = UnifiedComposerMetrics.fieldHorizontalPadding
		bubble.sizeToFit()
		bubble.center = CGPoint(x: rtl ? pill.bounds.width - leading - bubble.bounds.width / 2
									   : leading + bubble.bounds.width / 2, y: pill.bounds.midY)
		let start = leading + bubble.bounds.width + AppSpacing.s
		let end = target + 1 + AppSpacing.xs
		field.frame = CGRect(x: rtl ? end : start, y: 0, width: max(0, pill.bounds.width - start - end),
							 height: pill.bounds.height)
		sendButton.frame = CGRect(x: rtl ? 1 : pill.bounds.width - target - 1, y: pill.bounds.midY - target / 2,
								  width: target, height: target)
		circle.frame = sendButton.bounds.insetBy(dx: (target - diameter) / 2, dy: (target - diameter) / 2)
		arrow.sizeToFit()
		arrow.center = CGPoint(x: diameter / 2, y: diameter / 2)
		spinner.center = arrow.center
	}

	func configure(style: LiveDanmakuInputBar.Style, draft: LiveDanmakuDraftModel, focused: Bool,
				   reduceTransparency: Bool, onFocus: @escaping (Bool) -> Void, onSubmit: @escaping () -> Void) {
		self.draft = draft
		self.onFocus = onFocus
		self.onSubmit = onSubmit
		let immersive = style == .immersive
		pill.configure(glass: immersive, interactive: true, reduceTransparency: reduceTransparency)
		if self.style != style {
			self.style = style
			bubble.tintColor = immersive ? .white.withAlphaComponent(0.76) : .secondaryLabel
			field.textColor = immersive ? .white : .label
			let placeholder: UIColor = immersive ? .white.withAlphaComponent(0.66) : .placeholderText
			field.attributedPlaceholder = NSAttributedString(string: String(localized: "Say something..."),
															 attributes: [.foregroundColor: placeholder])
			setNeedsLayout()
		}
		if field.markedTextRange == nil, field.text != draft.text { field.text = draft.text }
		updateButton()
		wantsFocus = focused
		syncFocus()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		syncFocus()
	}

	// Let the room's layout settle before changing first responder. The room owns keyboard insets.
	private func syncFocus() {
		guard window != nil, field.isFirstResponder != wantsFocus else { return }
		DispatchQueue.main.async { [weak self] in
			guard let self, self.window != nil, self.draft != nil,
				  self.field.isFirstResponder != self.wantsFocus else { return }
			if self.wantsFocus { self.field.becomeFirstResponder() } else { self.field.resignFirstResponder() }
		}
	}

	func textFieldDidBeginEditing(_ textField: UITextField) {
		wantsFocus = true
		onFocus?(true)
	}

	func textFieldDidEndEditing(_ textField: UITextField) {
		wantsFocus = false
		onFocus?(false)
	}

	func tearDown() {
		onFocus = nil
		onSubmit = nil
		draft = nil
		wantsFocus = false
		field.resignFirstResponder()
	}

	override var keyCommands: [UIKeyCommand]? {
		[UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(activateButton))]
	}

	func textFieldShouldReturn(_ textField: UITextField) -> Bool {
		if draft?.isSending == false { activateButton() }
		return false
	}

	@objc private func edited() {
		draft?.text = field.text ?? ""
		updateButton()
	}

	@objc private func activateButton() {
		guard let draft else { return }
		if draft.isSending {
			draft.cancelSend()
		} else if field.markedTextRange == nil, draft.canSend {
			onSubmit?()
		}
		updateButton()
	}

	private func updateButton() {
		guard let draft else { return }
		let busy = draft.isSending
		let ready = draft.canSend
		let changed = arrow.isHidden != busy || sendButton.isEnabled != (busy || ready)
		sendButton.isEnabled = busy || ready
		sendButton.accessibilityLabel = busy ? String(localized: "Cancel sending") : String(localized: "Send message")
		arrow.isHidden = busy
		if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
		let duration = changed && window != nil && !AppMotionPreferences.current.reducesGeometry ? 0.2 : 0
		UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
			self.circle.backgroundColor = ready ? .biliAccent : .tertiarySystemFill
			self.arrow.tintColor = ready ? .white : .tertiaryLabel
		}
	}
}

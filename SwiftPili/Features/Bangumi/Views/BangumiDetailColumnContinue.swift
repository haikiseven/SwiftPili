import UIKit

@MainActor
struct BangumiStageOverlay {
	let model: BangumiViewModel
	let presenter: BangumiEpisodePresenter
	let season: Int
	let geometry: DetailStageLayout.Geometry
	let wide: Bool
	var panelVisible: Bool { wide && presentation == .stage }
	let presentation: DetailStagePresentation
	let reduceMotion: Bool

	let docked: Bool
	let drawerTop: CGFloat
	let comments: CommentReplyContent?
	let context: CommentPresentationContext.Values
	let links: ContentLinkLifetime
}

@MainActor
final class BangumiStageOverlayView: UIView {
	let banner = BangumiDetailColumnContinueView()
	let panel = UIView()
	let toast = NativeToastView(effect: nil)
	private var message: ToastMessage?
	private lazy var panelWidth = panel.widthAnchor.constraint(equalToConstant: 0)
	private lazy var panelTop = panel.topAnchor.constraint(
		equalTo: safeAreaLayoutGuide.topAnchor, constant: DetailStageLayout.outerMargin)
	private lazy var panelTrailing = panel.trailingAnchor.constraint(
		equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -DetailStageLayout.outerMargin)
	private lazy var panelBottom = panel.bottomAnchor.constraint(
		equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -DetailStageLayout.outerMargin)
	private lazy var keyboardBottom = panel.bottomAnchor.constraint(
		equalTo: keyboardLayoutGuide.topAnchor, constant: -AppSpacing.s)
	private let shield = UIControl()
	private var dismissAction: (() -> Void)?
	private var column: CGRect? { didSet { if column != oldValue { setNeedsLayout() } } }

	func setBannerColumn(_ geometry: DetailStageLayout.Geometry?) {
		column = geometry.map {
			CGRect(x: $0.columnOriginX, y: 0, width: $0.columnWidth, height: 0)
		}
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(banner)
		addSubview(shield)
		addSubview(panel)
		addSubview(toast)
		panel.isHidden = true
		panel.clipsToBounds = true
		panel.translatesAutoresizingMaskIntoConstraints = false
		toast.translatesAutoresizingMaskIntoConstraints = false
		toast.alpha = 0
		panelTop.priority = UILayoutPriority(999)
		panelBottom.priority = UILayoutPriority(999.75)
		keyboardBottom.priority = UILayoutPriority(999.75)
		let minimum = panel.heightAnchor.constraint(
			greaterThanOrEqualToConstant: VideoDetailLayoutMetrics.Canvas.minimumPanelHeight)
		minimum.priority = UILayoutPriority(999.5)
		NSLayoutConstraint.activate([
			panelWidth, panelBottom, minimum,
			panel.topAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.topAnchor),
			panelTrailing,
			panelTop,
			panel.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
			toast.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
			toast.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor),
			toast.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
		])
		shield.isHidden = true
		shield.addAction(UIAction { [weak self] _ in self?.dismissAction?() }, for: .touchUpInside)
		setBannerVisible(false, reduceMotion: true)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func showToast(_ next: ToastMessage?, reduceMotion: Bool) {
		guard message != next else { return }
		message = next
		if let next {
			toast.configure(next)
			layoutIfNeeded()
			if toast.alpha == 0, !reduceMotion {
				toast.transform = CGAffineTransform(translationX: 0, y: toast.bounds.height)
			}
		}
		UIView.animate(withDuration: reduceMotion ? 0.15 : 0.3, delay: 0,
					   options: [.beginFromCurrentState, .allowUserInteraction]) {
			self.toast.alpha = next == nil ? 0 : 1
			self.toast.transform = next == nil && !reduceMotion
				? CGAffineTransform(translationX: 0, y: self.toast.bounds.height) : .identity
		} completion: { [weak self] _ in
			guard let self, self.message == nil else { return }
			self.toast.configure(nil)
		}
	}

	func placePanel(width: CGFloat, visible: Bool, docked: Bool, reduceMotion: Bool) {
		let margin = DetailStageLayout.outerMargin
		panelWidth.constant = width
		if keyboardBottom.isActive != docked {
			keyboardBottom.isActive = false
			panelBottom.isActive = !docked
			keyboardBottom.isActive = docked
		}
		if !visible, panel.isUserInteractionEnabled { panel.endEditing(true) }
		panel.isUserInteractionEnabled = visible
		panel.accessibilityElementsHidden = !visible
		panel.alpha = visible ? 1 : 0
		panel.transform = visible || reduceMotion ? .identity
			: CGAffineTransform(translationX: width + margin * 2, y: 0)
	}

	func setDismissAction(_ action: (() -> Void)?) {
		dismissAction = action
		shield.isHidden = action == nil
	}

	func transitionBanner(visible: Bool, reduceMotion: Bool) {
		guard banner.isUserInteractionEnabled != visible else { return }
		guard window != nil else {
			setBannerVisible(visible, reduceMotion: reduceMotion)
			return
		}
		if visible, !reduceMotion {
			banner.transform = CGAffineTransform(translationX: 0, y: banner.bounds.height)
		}
		UIView.animate(withDuration: reduceMotion ? 0.15 : 0.3, delay: 0,
					   usingSpringWithDamping: 1, initialSpringVelocity: 0,
					   options: [.beginFromCurrentState, .allowUserInteraction]) {
			self.setBannerVisible(visible, reduceMotion: reduceMotion)
		}
	}

	func setBannerVisible(_ visible: Bool, reduceMotion: Bool) {
		banner.isUserInteractionEnabled = visible
		banner.accessibilityElementsHidden = !visible
		banner.alpha = visible ? 1 : 0
		banner.transform = visible || reduceMotion ? .identity
			: CGAffineTransform(translationX: 0, y: banner.bounds.height)
	}

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		VideoDetailLayoutMetrics.positionPanel(panel, in: self, top: panelTop, trailing: panelTrailing, bottom: panelBottom)
		shield.frame = bounds
		let area = column ?? bounds
		let width = max(0, area.width - 32)
		guard width > 0 else { banner.bounds = .zero; return }
		let size = banner.systemLayoutSizeFitting(CGSize(width: width, height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		banner.bounds = CGRect(origin: .zero, size: size)
		let centerX = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - area.midX : area.midX
		let bottom = bounds.maxY - safeAreaInsets.bottom
		banner.center = CGPoint(x: centerX, y: bottom - size.height / 2)
	}
}

@MainActor
final class BangumiDetailColumnContinueView: UIView {
	private let glass = UIVisualEffectView()
	private let play = UIImageView(image: UIImage(systemName: "play.circle.fill"))
	private let caption = UILabel()
	private let episode = UILabel()
	private let resume = UIButton(type: .custom)
	private let close = UIButton(type: .system)
	private var onResume: (() -> Void)?
	private var onDismiss: (() -> Void)?
	private var lastCinematic = false
	private var lastReduced = false
	private var hasConfigured = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		glass.isUserInteractionEnabled = false
		glass.layer.cornerCurve = .continuous
		glass.layer.cornerRadius = AppRadius.card
		glass.clipsToBounds = true
		glass.translatesAutoresizingMaskIntoConstraints = false
		addSubview(glass)
		play.preferredSymbolConfiguration = .init(textStyle: .title3)
		play.setContentHuggingPriority(.required, for: .horizontal)
		play.setContentCompressionResistancePriority(.required, for: .horizontal)
		caption.text = String(localized: "Continue Watching")
		caption.textColor = .secondaryLabel
		for label in [caption, episode] {
			label.adjustsFontForContentSizeCategory = true
			label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		}
		let text = BangumiDetailColumnStyle.stack([caption, episode], spacing: 1, vertical: true)
		let body = BangumiDetailColumnStyle.stack([play, text], spacing: 10)
		body.isUserInteractionEnabled = false
		body.translatesAutoresizingMaskIntoConstraints = false
		resume.addSubview(body)
		resume.accessibilityIdentifier = "bangumi.resume"
		resume.accessibilityLabel = caption.text
		resume.addAction(UIAction { [weak self] _ in self?.onResume?() }, for: .touchUpInside)
		resume.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.6 : 1 }
		close.accessibilityIdentifier = "bangumi.dismissResume"
		close.accessibilityLabel = String(localized: "Close")
		close.tintColor = .secondaryLabel
		var configuration = UIButton.Configuration.plain()
		configuration.image = UIImage(systemName: "xmark")
		configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
			.applying(UIImage.SymbolConfiguration(weight: .semibold))
		configuration.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
		close.configuration = configuration
		close.imageView?.adjustsImageSizeForAccessibilityContentSizeCategory = true
		close.setContentCompressionResistancePriority(.required, for: .horizontal)
		close.setContentCompressionResistancePriority(.required, for: .vertical)
		close.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
		let row = BangumiDetailColumnStyle.stack([resume, close], spacing: 12)
		row.translatesAutoresizingMaskIntoConstraints = false
		addSubview(row)
		NSLayoutConstraint.activate([
			glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
			glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
			row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
			row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
			row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
			row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
			body.leadingAnchor.constraint(equalTo: resume.leadingAnchor), body.trailingAnchor.constraint(equalTo: resume.trailingAnchor),
			body.topAnchor.constraint(equalTo: resume.topAnchor), body.bottomAnchor.constraint(equalTo: resume.bottomAnchor),
			close.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
			close.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
		])
		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitAccessibilityContrast.self,
			UITraitLegibilityWeight.self,
		]) { (view: BangumiDetailColumnContinueView, _) in
			guard view.hasConfigured else { return }
			view.applyStyleAndTypography(cinematic: view.lastCinematic, reduced: view.lastReduced)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(title: String, cinematic: Bool, reduced: Bool,
				   onResume: @escaping () -> Void, onDismiss: @escaping () -> Void) {
		self.onResume = onResume
		self.onDismiss = onDismiss
		hasConfigured = true
		lastCinematic = cinematic
		lastReduced = reduced
		resume.accessibilityValue = title
		episode.text = title
		play.tintColor = .biliAccent
		applyStyleAndTypography(cinematic: cinematic, reduced: reduced)
	}

	private func applyStyleAndTypography(cinematic: Bool, reduced: Bool) {
		caption.font = UIKitFeedFont.font(for: .messageMeta, traitCollection: traitCollection)
		episode.font = UIKitFeedFont.font(for: .controlLabel, weight: .medium, traitCollection: traitCollection)
		if !reduced, #available(iOS 26, *) {
			layer.borderWidth = 0
			backgroundColor = .clear
			if glass.effect == nil {
				let effect = UIGlassEffect(style: .regular)
				effect.isInteractive = true
				glass.cornerConfiguration = .corners(radius: .fixed(AppRadius.card))
				glass.effect = effect
			}
		} else {
			glass.effect = nil
			BangumiDetailColumnStyle.card(self, radius: AppRadius.card, cinematic: cinematic, reduced: reduced)
		}
	}

	func detach() {
		onResume = nil
		onDismiss = nil
	}
}

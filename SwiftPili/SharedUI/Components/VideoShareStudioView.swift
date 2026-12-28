import UIKit

private final class VideoShareStyleBar: UIStackView {
	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = bounds.height / 2
		layer.borderColor = UIColor.label.withAlphaComponent(0.06).resolvedColor(with: traitCollection).cgColor
		for button in arrangedSubviews where button is UIButton {
			button.layer.cornerRadius = button.bounds.height / 2
		}
	}
}

final class VideoShareStudioView: UIView {
	let preview = VideoShareStudioPreview()
	let close = ContentActionButton(type: .custom)
	let videoID = UIButton(type: .system)
	let styles = ShareCardStyle.allCases.map { _ in UIButton(type: .system) }
	let intro = UIButton(type: .system)
	let sharePoster = VideoShareStudioButton()
	let shareLink = VideoShareStudioUtility()
	let savePoster = VideoShareStudioUtility()
	let copyPoster = VideoShareStudioUtility()
	let copyLink = VideoShareStudioUtility()
	let toast = NativeToastView(effect: nil)
	private let capsule = VideoShareStyleBar()
	private let divider = UIView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		let scroll = UIScrollView()
		scroll.translatesAutoresizingMaskIntoConstraints = false
		scroll.delaysContentTouches = false
		scroll.contentInsetAdjustmentBehavior = .never
		addSubview(scroll)
		let header = makeHeader()
		configureCapsule()
		let dock = makeDock()
		let column = UIStackView(arrangedSubviews: [header, preview, capsule, dock])
		column.axis = .vertical
		column.alignment = .center
		column.setCustomSpacing(8, after: header)
		column.setCustomSpacing(10, after: preview)
		column.setCustomSpacing(16, after: capsule)
		column.translatesAutoresizingMaskIntoConstraints = false
		scroll.addSubview(column)
		toast.translatesAutoresizingMaskIntoConstraints = false
		toast.isHidden = true
		addSubview(toast)

		let safe = safeAreaLayoutGuide
		let content = scroll.contentLayoutGuide
		let viewport = scroll.frameLayoutGuide
		let fill = content.heightAnchor.constraint(equalTo: viewport.heightAnchor)
		fill.priority = .defaultLow
		NSLayoutConstraint.activate([
			scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			scroll.topAnchor.constraint(equalTo: safe.topAnchor),
			scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
			column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
			column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
			column.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
			column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
			content.widthAnchor.constraint(equalTo: viewport.widthAnchor), fill,
			header.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -40),
			preview.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -48),
			preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 76),
			capsule.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor, constant: -8),
			dock.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -40),
			toast.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
			toast.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -32),
			toast.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -18),
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func makeHeader() -> UIStackView {
		let title = UILabel()
		title.text = String(localized: "Share Video")
		title.font = .preferredFont(forTextStyle: .headline)
		title.adjustsFontForContentSizeCategory = true
		title.setContentCompressionResistancePriority(UILayoutPriority(751), for: .horizontal)
		let spacer = UIView()
		spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
		NavigationButtonStyle.configureClose(close)
		let row = UIStackView(arrangedSubviews: [title, videoID, spacer, close])
		row.alignment = .center
		row.spacing = 10
		return row
	}

	func configureID(_ bvid: String, menu: UIMenu?) {
		videoID.isHidden = bvid.isEmpty
		videoID.menu = menu
		copyLink.menu = menu
		var config = UIButton.Configuration.plain()
		config.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
		config.imagePlacement = .trailing
		config.imagePadding = 4
		config.title = bvid
		config.titleLineBreakMode = .byTruncatingTail
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11, weight: .medium))
			return result
		}
		config.contentInsets = .init(top: 4, leading: 8, bottom: 4, trailing: 8)
		config.baseForegroundColor = .secondaryLabel
		config.background.backgroundColor = .tertiarySystemFill
		config.cornerStyle = .capsule
		videoID.configuration = config
	}

	private func configureCapsule() {
		capsule.alignment = .center
		capsule.spacing = 4
		capsule.isLayoutMarginsRelativeArrangement = true
		capsule.directionalLayoutMargins = .init(top: 4, leading: 4, bottom: 4, trailing: 4)
		capsule.backgroundColor = .tertiarySystemFill
		capsule.layer.borderWidth = 0.5
		for button in styles {
			button.layer.shadowColor = UIColor.black.cgColor
			button.layer.shadowRadius = 4
			button.layer.shadowOffset = CGSize(width: 0, height: 1)
			capsule.addArrangedSubview(button)
		}
		divider.backgroundColor = UIColor.label.withAlphaComponent(0.10)
		let line = divider.widthAnchor.constraint(equalToConstant: 1)
		line.priority = UILayoutPriority(999)
		line.isActive = true
		divider.heightAnchor.constraint(equalToConstant: 14).isActive = true
		capsule.addArrangedSubview(divider)
		capsule.addArrangedSubview(intro)
		capsule.setCustomSpacing(7, after: divider)
	}

	func configureStyle(_ selected: ShareCardStyle, includesDescription: Bool, hasDescription: Bool) {
		for (button, style) in zip(styles, ShareCardStyle.allCases) {
			let active = style == selected
			let title = style == .ambientDark ? String(localized: "Dark Glow") : String(localized: "Light Card")
			configureChip(button, title: title, symbol: style.symbolName, active: active)
			button.backgroundColor = active ? .systemBackground : .clear
			button.layer.shadowOpacity = active ? 0.08 : 0
		}
		if let last = styles.last { capsule.setCustomSpacing(hasDescription ? 7 : 4, after: last) }
		divider.isHidden = !hasDescription
		intro.isHidden = !hasDescription
		configureChip(intro, title: String(localized: "Include Intro"),
					  symbol: includesDescription ? "checkmark.circle.fill" : "circle", active: includesDescription)
		capsule.setNeedsLayout()
	}

	private func configureChip(_ button: UIButton, title: String, symbol: String, active: Bool) {
		let isIntro = button === intro
		let inset: CGFloat = isIntro ? 10 : 12
		var config = UIButton.Configuration.plain()
		config.contentInsets = .init(top: 7, leading: inset, bottom: 7, trailing: inset)
		config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
		config.imagePadding = isIntro ? 4 : 5
		config.title = title
		config.titleLineBreakMode = .byClipping
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: active ? .semibold : .medium))
			return result
		}
		config.baseForegroundColor = active ? (isIntro ? .biliAccent : .label) : .secondaryLabel
		button.configuration = config
		button.titleLabel?.adjustsFontSizeToFitWidth = true
		button.titleLabel?.minimumScaleFactor = 0.8
		button.accessibilityTraits = active ? [.button, .selected] : .button
	}

	private func makeDock() -> UIStackView {
		var config = UIButton.Configuration.filled()
		config.baseForegroundColor = .white
		config.baseBackgroundColor = .biliAccent
		config.cornerStyle = .capsule
		config.image = UIImage(systemName: ContentActionKind.share.symbol(), withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
		config.imagePadding = 7
		config.title = String(localized: "Share Poster")
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
			return result
		}
		sharePoster.configuration = config
		sharePoster.automaticallyUpdatesConfiguration = false
		sharePoster.accessibilityIdentifier = "shareStudio.sharePoster"
		sharePoster.heightAnchor.constraint(equalToConstant: 48).isActive = true
		shareLink.configure(String(localized: "Share Link"), symbol: "paperplane.fill")
		shareLink.accessibilityIdentifier = "shareStudio.shareLink"
		setSaved(false)
		copyPoster.configure(String(localized: "Copy Poster"), symbol: "photo.on.rectangle")
		copyLink.configure(String(localized: "Copy Link"), symbol: "link")
		let actions = UIStackView(arrangedSubviews: [shareLink, savePoster, copyPoster, copyLink])
		actions.distribution = .fillEqually
		let dock = UIStackView(arrangedSubviews: [sharePoster, actions])
		dock.axis = .vertical
		dock.spacing = 14
		return dock
	}

	func setSaved(_ saved: Bool) {
		savePoster.configure(saved ? String(localized: "Saved") : String(localized: "Save Poster"),
							 symbol: saved ? "checkmark" : "arrow.down.to.line", highlighted: saved)
	}

	func updatePoster(_ image: UIImage?, rendering: Bool) {
		preview.update(image: image, rendering: rendering)
		for button in [sharePoster, savePoster, copyPoster] {
			button.isEnabled = image != nil
			button.alpha = image != nil ? 1 : (button === sharePoster ? 0.55 : 0.45)
		}
	}
}

class VideoShareStudioButton: UIButton {
	override var isHighlighted: Bool {
		didSet { if isEnabled { alpha = isHighlighted ? 0.6 : 1 } }
	}
}

final class VideoShareStudioUtility: VideoShareStudioButton {
	private let disc = UIView()
	private let icon = UIImageView()
	private let caption = UILabel()
	private var stroke: UIColor = .clear

	override init(frame: CGRect) {
		super.init(frame: frame)
		disc.isUserInteractionEnabled = false
		icon.contentMode = .center
		disc.layer.cornerRadius = 24
		disc.layer.borderWidth = 0.6
		icon.preferredSymbolConfiguration = .init(pointSize: 17, weight: .semibold)
		caption.textAlignment = .center
		caption.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .medium))
		caption.adjustsFontForContentSizeCategory = true
		caption.adjustsFontSizeToFitWidth = true
		caption.minimumScaleFactor = 0.8
		disc.translatesAutoresizingMaskIntoConstraints = false
		icon.translatesAutoresizingMaskIntoConstraints = false
		caption.translatesAutoresizingMaskIntoConstraints = false
		addSubview(disc)
		disc.addSubview(icon)
		addSubview(caption)
		NSLayoutConstraint.activate([
			disc.widthAnchor.constraint(equalToConstant: 48), disc.heightAnchor.constraint(equalToConstant: 48),
			disc.centerXAnchor.constraint(equalTo: centerXAnchor), disc.topAnchor.constraint(equalTo: topAnchor),
			icon.centerXAnchor.constraint(equalTo: disc.centerXAnchor),
			icon.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
			caption.topAnchor.constraint(equalTo: disc.bottomAnchor, constant: 6),
			caption.leadingAnchor.constraint(equalTo: leadingAnchor), caption.trailingAnchor.constraint(equalTo: trailingAnchor),
			caption.bottomAnchor.constraint(equalTo: bottomAnchor),
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		disc.layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
	}

	func configure(_ title: String, symbol: String, highlighted: Bool = false) {
		caption.text = title
		accessibilityLabel = title
		caption.textColor = highlighted ? .biliAccent : .label
		icon.image = UIImage(systemName: symbol)?.withRenderingMode(.alwaysTemplate)
		icon.tintColor = highlighted ? .biliAccent : .label
		disc.backgroundColor = highlighted ? UIColor.biliAccent.withAlphaComponent(0.16) : .secondarySystemBackground
		stroke = highlighted ? UIColor.biliAccent.withAlphaComponent(0.45) : UIColor.label.withAlphaComponent(0.07)
		setNeedsLayout()
	}
}

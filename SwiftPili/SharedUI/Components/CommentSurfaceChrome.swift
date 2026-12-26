import UIKit

@MainActor
struct CommentSheetListHeader {
	let total: Int
	let sortSelection: CommentSort?
	let anchors: CommentZoomAnchors
	let onSelectSort: ((CommentSort) -> Void)?
	let onClose: () -> Void
	var style: NativeCommentSheetHeader.Style = .sheet

	func apply(to view: NativeCommentSheetHeader, environment: CommentFeedEnvironmentSnapshot) {
		view.update(total: total, sort: sortSelection, style: style, anchors: anchors,
					cinematic: environment.appSurface == .cinematic,
					reduceTransparency: environment.accessibilityReduceTransparency,
					onSelect: onSelectSort, onClose: onClose)
	}
}

final class NativeCommentSheetHeader: UIView {
	enum Style: Equatable { case sheet, drawer, portrait(compact: Bool) }
	private let heading = CommentSectionHeading.makeView(total: 0)
	private let sortControl = CommentSortControl()
	private let close = NativeCommentHeaderButton()
	private let handle = UIView()
	private let row = UIStackView()
	private weak var anchors: CommentZoomAnchors?

	init() {
		super.init(frame: .zero)
		handle.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.6)
		handle.layer.cornerRadius = 2.5
		handle.translatesAutoresizingMaskIntoConstraints = false
		addSubview(handle)
		row.alignment = .center
		row.spacing = AppSpacing.s
		row.isLayoutMarginsRelativeArrangement = true
		let spacer = UIView()
		spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
		[heading, spacer, sortControl, close].forEach(row.addArrangedSubview)
		row.setCustomSpacing(0, after: heading)
		sortControl.setContentHuggingPriority(.required, for: .horizontal)
		sortControl.setContentCompressionResistancePriority(.init(999), for: .horizontal)
		let separator = UIView()
		separator.backgroundColor = AppDivider.standard.color
		let stack = UIStackView(arrangedSubviews: [row, separator])
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)
		NSLayoutConstraint.activate([
			handle.widthAnchor.constraint(equalToConstant: 36), handle.heightAnchor.constraint(equalToConstant: 5),
			handle.topAnchor.constraint(equalTo: topAnchor, constant: 11), handle.centerXAnchor.constraint(equalTo: centerXAnchor),
			AppDivider.constraint(for: separator),
			stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func detach() {
		if anchors?.header === self { anchors?.header = nil }
		if anchors?.sortControl === sortControl { anchors?.sortControl = nil }
		if anchors?.closeControl === close { anchors?.closeControl = nil }
		anchors = nil
	}

	func update(total: Int, sort: CommentSort?, style: Style, anchors: CommentZoomAnchors,
				cinematic: Bool, reduceTransparency: Bool,
				onSelect: ((CommentSort) -> Void)?, onClose: @escaping () -> Void) {
		detach()
		self.anchors = anchors
		let top: CGFloat = switch style {
		case .sheet: AppSpacing.m
		case .drawer: 20
		case .portrait(let compact): compact ? 18 : 10
		}
		handle.isHidden = style != .drawer
		row.directionalLayoutMargins = .init(top: top, leading: 16, bottom: style == .drawer ? 6 : 8, trailing: 16)
		CommentSectionHeading.update(heading, total: total)
		sortControl.isHidden = sort == nil || onSelect == nil
		sortControl.update(sort ?? .top, cinematic: cinematic, onSelect: sort == nil ? { _ in } : onSelect ?? { _ in })
		close.update(symbol: NavigationButtonStyle.close, label: String(localized: "Close comments"),
					 reduceTransparency: reduceTransparency, action: onClose)
		anchors.closeControl = close
		if style == .drawer {
			anchors.header = self
			anchors.sortControl = sortControl.isHidden ? nil : sortControl
		}
	}
}

final class NativeCommentHeaderButton: ContentActionButton {
	private static let hitSize = NavigationButtonStyle.hitSize
	private static let discSize = NavigationButtonStyle.discSize
	private let disc = UIVisualEffectView()
	let glyphView = UIImageView()
	private var handler: (() -> Void)?
	private var usesGlass: Bool?

	init() {
		super.init(frame: .zero)
		addAction(UIAction { [weak self] _ in self?.handler?() }, for: .touchUpInside)
		heightAnchor.constraint(equalToConstant: Self.hitSize).isActive = true
		widthAnchor.constraint(equalToConstant: Self.hitSize).isActive = true
		disc.isUserInteractionEnabled = false
		disc.layer.cornerRadius = Self.discSize / 2
		disc.layer.cornerCurve = .continuous
		disc.clipsToBounds = true
		addSubview(disc)
		glyphView.isUserInteractionEnabled = false
		glyphView.tintColor = .label
		glyphView.contentMode = .scaleAspectFit
		addSubview(glyphView)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var intrinsicContentSize: CGSize { CGSize(width: Self.hitSize, height: Self.hitSize) }

	override func layoutSubviews() {
		super.layoutSubviews()
		let radius = Self.discSize / 2
		disc.frame = CGRect(x: bounds.midX - radius, y: bounds.midY - radius, width: Self.discSize, height: Self.discSize)
		glyphView.frame = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
	}

	func update(symbol: String, label: String, reduceTransparency: Bool, action: @escaping () -> Void) {
		handler = action
		accessibilityLabel = label
		let pointSize: CGFloat = symbol == NavigationButtonStyle.close ? 13 : 17
		glyphView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))
		if #available(iOS 26.0, *), !reduceTransparency {
			guard usesGlass != true else { return }
			usesGlass = true
			let glass = UIGlassEffect(style: .regular)
			glass.isInteractive = true
			disc.effect = glass
			disc.cornerConfiguration = .capsule()
			disc.backgroundColor = .clear
		} else {
			guard usesGlass != false else { return }
			usesGlass = false
			disc.effect = nil
			disc.backgroundColor = .tertiarySystemFill
		}
	}
}

@MainActor
struct CommentThreadHeader {
	let isWideLayout: Bool
	let anchors: CommentZoomAnchors
	let onBack: () -> Void
	let onClose: () -> Void
}

final class NativeCommentThreadHeader: UIView {
	private weak var anchors: CommentZoomAnchors?
	private let back = NativeCommentHeaderButton()
	private let close = NativeCommentHeaderButton()
	private let title = UILabel()
	private let handleArea = UIView()
	private let row = UIStackView()

	init() {
		super.init(frame: .zero)
		let handle = UIView()
		handle.backgroundColor = .tertiaryLabel
		handle.layer.cornerRadius = 2.5
		handle.translatesAutoresizingMaskIntoConstraints = false
		handleArea.addSubview(handle)
		let handleHeight = handleArea.heightAnchor.constraint(equalToConstant: 17)
		handleHeight.priority = .defaultHigh
		NSLayoutConstraint.activate([
			handleHeight, handle.widthAnchor.constraint(equalToConstant: 36), handle.heightAnchor.constraint(equalToConstant: 5),
			handle.centerXAnchor.constraint(equalTo: handleArea.centerXAnchor), handle.topAnchor.constraint(equalTo: handleArea.topAnchor, constant: 8),
		])
		title.text = String(localized: "Thread")
		title.font = .preferredFont(forTextStyle: .headline)
		title.adjustsFontForContentSizeCategory = true
		title.accessibilityTraits = .header
		title.numberOfLines = 0
		title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		[back, title, UIView(), close].forEach(row.addArrangedSubview)
		row.alignment = .center
		row.spacing = 8
		row.isLayoutMarginsRelativeArrangement = true
		let separator = UIView()
		separator.backgroundColor = AppDivider.standard.color
		AppDivider.constraint(for: separator).isActive = true
		let stack = UIStackView(arrangedSubviews: [handleArea, row, separator])
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func update(isWide: Bool, anchors: CommentZoomAnchors, reduceTransparency: Bool,
				onBack: @escaping () -> Void, onClose: @escaping () -> Void) {
		detach()
		self.anchors = anchors
		handleArea.isHidden = isWide
		close.isHidden = isWide
		row.directionalLayoutMargins = .init(top: isWide ? 10 : 0, leading: isWide ? 18 : 16, bottom: isWide ? 8 : 6, trailing: isWide ? 18 : 16)
		back.update(symbol: NavigationButtonStyle.back, label: String(localized: "Back"), reduceTransparency: reduceTransparency, action: onBack)
		close.update(symbol: NavigationButtonStyle.close, label: String(localized: "Close comments"), reduceTransparency: reduceTransparency, action: onClose)
		anchors.header = self
		anchors.backControl = back
		anchors.closeControl = isWide ? nil : close
	}

	func detach() {
		if anchors?.header === self { anchors?.header = nil }
		if anchors?.backControl === back { anchors?.backControl = nil }
		if anchors?.closeControl === close { anchors?.closeControl = nil }
		anchors = nil
	}
}

@MainActor
struct NativeCommentChromeConfiguration: UIContentConfiguration {
	var updateView: (@MainActor (UIView) -> Bool)? = nil
	let makeView: () -> UIView
	func makeContentView() -> any UIView & UIContentView { NativeCommentChromeContent(configuration: self) }
	nonisolated func updated(for state: any UIConfigurationState) -> Self { self }
}

@MainActor
private final class NativeCommentChromeContent: UIView, UIContentView {
	var configuration: any UIContentConfiguration { didSet { mount() } }

	init(configuration: NativeCommentChromeConfiguration) {
		self.configuration = configuration
		super.init(frame: .zero)
		mount()
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	private func mount() {
		guard let config = configuration as? NativeCommentChromeConfiguration else { return }
		if let current = subviews.first, config.updateView?(current) == true { return }
		subviews.forEach { $0.removeFromSuperview() }
		let view = config.makeView()
		view.translatesAutoresizingMaskIntoConstraints = false
		addSubview(view)
		NSLayoutConstraint.activate([
			view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
			view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
		])
	}
}

extension CommentThreadHeader {
	static func makeSubtitle(count: Int) -> UIView {
		let title = UILabel()
		title.text = String(localized: "Thread Replies")
		title.font = UIKitFeedFont.font(for: .commentAuthor, weight: .semibold, traitCollection: title.traitCollection)
		title.adjustsFontForContentSizeCategory = true
		title.accessibilityTraits = .header
		title.registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (label: UILabel, _) in
			label.font = UIKitFeedFont.font(for: .commentAuthor, weight: .semibold, traitCollection: label.traitCollection)
		}
		let total = UILabel()
		total.text = count.formatted()
		total.font = .preferredFont(forTextStyle: .caption1)
		total.adjustsFontForContentSizeCategory = true
		total.textColor = .secondaryLabel
		let row = UIStackView(arrangedSubviews: [title, total, UIView()])
		row.spacing = 6
		row.alignment = .firstBaseline
		let divider = UIView()
		divider.backgroundColor = AppDivider.standard.color
		AppDivider.constraint(for: divider).isActive = true
		let stack = UIStackView(arrangedSubviews: [divider, row])
		stack.axis = .vertical
		stack.spacing = 12
		stack.isLayoutMarginsRelativeArrangement = true
		stack.directionalLayoutMargins = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
		return stack
	}
}

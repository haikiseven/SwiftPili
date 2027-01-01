import UIKit

@MainActor
final class UIKitRowVideoCell: UICollectionViewListCell, ZoomCoverCellProviding {
	private lazy var row = UIKitVideoRowLayout(in: contentView)
	var zoomCoverView: UIView { row.contextMenuPreviewView }
	var contextMenuPreviewView: UIView { row.contextMenuPreviewView }
	var contextMenuPreviewCornerRadius: CGFloat { row.contextMenuPreviewCornerRadius }

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private func setup() {
		automaticallyUpdatesBackgroundConfiguration = false
		automaticallyUpdatesContentConfiguration = false
		backgroundConfiguration = .clear()
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		contentView.layer.cornerRadius = 0
		contentView.layer.borderWidth = 0
		contentView.layer.borderColor = nil
		isAccessibilityElement = true
		accessibilityTraits = .button

		_ = row
	}

	func configure(_ model: Model) {
		row.configure(model)
		isAccessibilityElement = model.trailingMenu == nil
		updateAccessibility(model)
	}

	private func updateAccessibility(_ model: Model) {
		guard model.trailingMenu == nil else {
			accessibilityLabel = nil
			return
		}
		var parts: [String] = []
		if let rank = model.rank { parts.append("#\(rank)") }
		if let statusBadge = model.statusBadge, !statusBadge.isEmpty { parts.append(statusBadge) }
		parts.append(model.title)
		switch model.subtitle {
		case .metaLine(let ownerName, let viewCount, _):
			if !ownerName.isEmpty { parts.append(ownerName) }
			parts.append(FormatUtils.viewCount(viewCount))
		case .text(let text):
			if let text, !text.isEmpty { parts.append(text) }
		}
		if let durationText = model.durationText, !durationText.isEmpty {
			parts.append(durationText)
		} else if model.duration > 0 {
			parts.append(FormatUtils.duration(model.duration))
		}
		if let watched = UIKitWatchProgressBar.spokenProgress(model.watchProgress) { parts.append(watched) }
		accessibilityLabel = parts.joined(separator: ", ")
	}

	override var isHighlighted: Bool {
		didSet {
			let targetAlpha: CGFloat = isHighlighted ? 0.82 : 1.0
			if UIAccessibility.isReduceMotionEnabled {
				contentView.alpha = targetAlpha
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.18,
				delay: 0,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.contentView.alpha = targetAlpha
			}
		}
	}

	override func preferredLayoutAttributesFitting(
		_ layoutAttributes: UICollectionViewLayoutAttributes
	) -> UICollectionViewLayoutAttributes {
		let targetWidth = layoutAttributes.size.width
		guard targetWidth > 0 else { return layoutAttributes }
		let contentWidth: CGFloat
		if accessories.isEmpty {
			contentWidth = targetWidth
		} else if bounds.width > 1, contentView.bounds.width > 1 {
			contentWidth = max(1, targetWidth - (bounds.width - contentView.bounds.width))
		} else {
			contentWidth = max(1, row.preferredContentWidth(fallback: targetWidth))
		}
		let height = row.fittedHeight(for: contentWidth)
		if abs(layoutAttributes.size.height - height) < 0.5 {
			return layoutAttributes
		}
		let result = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
		result.size.height = height
		return result
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		row.layout(in: contentView.bounds)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		contentView.layer.removeAllAnimations()
		contentView.alpha = 1.0
		row.reset()
	}
}

/// Manual frame layout for title, cover and metadata in list cells and offline rows.
@MainActor
final class UIKitVideoRowLayout {
	typealias Model = UIKitRowVideoCell.Model
	private typealias RowStyle = UIKitRowVideoCell.RowStyle
	private unowned let contentView: UIView
	private var traitCollection: UITraitCollection { contentView.traitCollection }

	private enum LayoutMode: Equatable {
		case horizontal
		case libraryVertical
	}

	private struct RowMetrics {
		var width: CGFloat = -1
		var rtl: Bool = false
		var titleHeight: CGFloat = 0
		var metaLineHeight: CGFloat = 0
		var subtitleHeight: CGFloat = 0
		var footerLabelHeight: CGFloat = 0
		var footerStatsHeight: CGFloat = 0
		var metaBlockHeight: CGFloat = 0
		var totalHeight: CGFloat = 0
	}

	var contextMenuPreviewView: UIView { coverBox }
	var contextMenuPreviewCornerRadius: CGFloat { coverBox.cornerRadius }

	private let coverBox = UIKitCoverBoxView()
	private var rankBadge: UIKitRankBadgeView?
	private var rankBadgeSize: CGSize = .zero
	private var statusBadgeView: RowPillBadge?
	private var progressBar: UIKitWatchProgressBar?
	private var durationBadge: RowPillBadge?
	private let titleLabel = UILabel()
	private var metaLineView: UIKitMetaLineView?
	private var subtitleLabel: UILabel?
	private var footerLabel: UILabel?
	private var footerStatsView: UIKitRowFooterStatsView?
	private var menuButton: ContentActionButton?

	private var coverSize: CGSize = CGSize(width: RowCardMetrics.compactCoverWidth, height: 90)
	private var activeStyle: RowStyle?
	private var layoutMode: LayoutMode = .horizontal
	private var reservesMenuSpace = false
	private var configuredColumnWidth: CGFloat = 0
	private var metrics = RowMetrics()
	private var needsCoverOverlayLayout = true
	private var isUnavailable = false

	init(in view: UIView) {
		contentView = view
		coverBox.configureStyle(
			cornerRadius: VideoCardMetrics.cornerRadius,
			scrim: .cardBottom,
			showsBorder: true
		)
		contentView.addSubview(coverBox)

		titleLabel.numberOfLines = 2
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.textColor = .label
		titleLabel.adjustsFontForContentSizeCategory = true
		contentView.addSubview(titleLabel)
	}

	private func ensureRankBadge() -> UIKitRankBadgeView {
		if let rankBadge { return rankBadge }
		let badge = UIKitRankBadgeView()
		coverBox.addSubview(badge)
		rankBadge = badge
		needsCoverOverlayLayout = true
		return badge
	}

	private func ensureStatusBadge() -> RowPillBadge {
		if let statusBadgeView { return statusBadgeView }
		let badge = RowPillBadge()
		coverBox.addSubview(badge)
		statusBadgeView = badge
		needsCoverOverlayLayout = true
		return badge
	}

	private func ensureProgressBar() -> UIKitWatchProgressBar {
		if let progressBar { return progressBar }
		let bar = UIKitWatchProgressBar()
		coverBox.addSubview(bar)
		progressBar = bar
		needsCoverOverlayLayout = true
		return bar
	}

	private func ensureDurationBadge() -> RowPillBadge {
		if let durationBadge { return durationBadge }
		let badge = RowPillBadge()
		coverBox.addSubview(badge)
		durationBadge = badge
		needsCoverOverlayLayout = true
		return badge
	}

	private func ensureMetaLineView() -> UIKitMetaLineView {
		if let metaLineView { return metaLineView }
		let view = UIKitMetaLineView()
		contentView.addSubview(view)
		metaLineView = view
		return view
	}

	private func ensureSubtitleLabel() -> UILabel {
		if let subtitleLabel { return subtitleLabel }
		let label = UILabel()
		label.numberOfLines = 1
		label.lineBreakMode = .byTruncatingTail
		label.textColor = .secondaryLabel
		label.adjustsFontForContentSizeCategory = true
		label.alpha = isUnavailable ? 0.58 : 1.0
		contentView.addSubview(label)
		subtitleLabel = label
		return label
	}

	private func ensureFooterLabel() -> UILabel {
		if let footerLabel { return footerLabel }
		let label = UILabel()
		label.numberOfLines = 2
		label.lineBreakMode = .byTruncatingTail
		label.textColor = .tertiaryLabel
		label.adjustsFontForContentSizeCategory = true
		label.alpha = isUnavailable ? 0.58 : 1.0
		contentView.addSubview(label)
		footerLabel = label
		return label
	}

	private func ensureFooterStatsView() -> UIKitRowFooterStatsView {
		if let footerStatsView { return footerStatsView }
		let view = UIKitRowFooterStatsView()
		view.alpha = isUnavailable ? 0.58 : 1.0
		contentView.addSubview(view)
		footerStatsView = view
		return view
	}

	private func ensureMenuButton() -> ContentActionButton {
		if let menuButton { return menuButton }
		let button = ContentActionButton(type: .custom)
		button.tintColor = .secondaryLabel
		button.showsMenuAsPrimaryAction = true
		button.setImage(NavigationButtonStyle.moreImage, for: .normal)
		contentView.addSubview(button)
		menuButton = button
		return button
	}

	func preferredContentWidth(fallback: CGFloat) -> CGFloat {
		configuredColumnWidth > 1 ? configuredColumnWidth : fallback
	}

	func configure(_ model: Model) {
		let traits = traitCollection
		applyStyleIfNeeded(model.style)
		let usesVertical = model.style == .library
			&& traits.preferredContentSizeCategory.isAccessibilityCategory
		layoutMode = usesVertical ? .libraryVertical : .horizontal
		configuredColumnWidth = model.columnWidth

		let isRegular = traits.horizontalSizeClass == .regular
			|| (traits.horizontalSizeClass == .unspecified
				&& (contentView.window?.traitCollection.horizontalSizeClass == .regular || model.columnWidth >= 600))
		let coverWidth = model.style == .feed
			? RowCardMetrics.coverWidth(columnWidth: model.columnWidth, isRegularWidth: isRegular)
			: LibraryRowMetrics.coverWidth(columnWidth: model.columnWidth, isRegularWidth: isRegular)
		let rawCoverSize = model.coverPresentation.size(width: max(1, coverWidth))
		let targetSize = CGSize(width: max(1, rawCoverSize.width), height: max(1, rawCoverSize.height))
		if abs(coverSize.width - targetSize.width) > 0.5
			|| abs(coverSize.height - targetSize.height) > 0.5 {
			coverSize = targetSize
			needsCoverOverlayLayout = true
		}

		let request = UIKitCoverPipeline.request(
			sources: model.sources,
			drawnBox: rawCoverSize,
			presentation: model.coverPresentation,
			scale: UIKitCoverPipeline.resolvedDisplayScale(for: contentView)
		)
		coverBox.setCover(request: request)

		configureOverlays(model, traits: traits)
		titleLabel.numberOfLines = usesVertical ? 3 : 2
		titleLabel.text = model.title
		titleLabel.font = UIKitFeedFont.font(
			for: model.style == .feed ? .rowTitle : .libraryRowTitle,
			weight: .semibold,
			traitCollection: traits
		)
		configureSubtitleAndFooter(model, traits: traits)
		configureTrailingMenu(model)
		applyAvailabilityPresentation(isUnavailable: model.isUnavailable)
		metrics.width = -1
		needsCoverOverlayLayout = true
		contentView.setNeedsLayout()
	}

	func fittedHeight(for width: CGFloat) -> CGFloat {
		let safeWidth = max(0, width)
		let rtl = contentView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		ensureMetrics(for: safeWidth, rtl: rtl)
		return ceil(metrics.totalHeight)
	}

	func layout(in bounds: CGRect) {
		let width = max(0, bounds.width)
		guard width > 0 else { return }
		let rtl = contentView.effectiveUserInterfaceLayoutDirection == .rightToLeft
		ensureMetrics(for: width, rtl: rtl)

		func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
			CGRect(x: bounds.minX + (rtl ? width - x - w : x), y: bounds.minY + y, width: w, height: h)
		}

		let coverFrame = rect(0, 0, coverSize.width, coverSize.height)
		if coverBox.frame != coverFrame {
			coverBox.frame = coverFrame
			needsCoverOverlayLayout = true
		}
		if needsCoverOverlayLayout {
			layoutCoverOverlays(rtl: rtl)
			needsCoverOverlayLayout = false
		}

		let contentHeight = max(bounds.height, metrics.totalHeight)
		let titleFrame: CGRect
		let metaLeading: CGFloat
		let metaWidth: CGFloat
		let metaY: CGFloat

		switch layoutMode {
		case .horizontal:
			let textLeading = coverSize.width + RowGeometry.coverToTextSpacing
			let titleTrailing: CGFloat = reservesMenuSpace ? 44 : 8
			let titleWidth = max(0, width - textLeading - titleTrailing)
			titleFrame = rect(textLeading, 2, titleWidth, metrics.titleHeight)
			metaLeading = textLeading
			metaWidth = max(0, width - textLeading - 8)
			metaY = max(2 + metrics.titleHeight + 6, contentHeight - 2 - metrics.metaBlockHeight)
		case .libraryVertical:
			let titleY = coverSize.height + 10
			titleFrame = rect(0, titleY, width, metrics.titleHeight)
			metaLeading = 0
			metaWidth = width
			metaY = titleY + metrics.titleHeight + 6
		}

		if titleLabel.frame != titleFrame {
			titleLabel.frame = titleFrame
		}

		var cursorY = metaY
		if let metaLineView, !metaLineView.isHidden {
			let f = rect(metaLeading, cursorY, metaWidth, metrics.metaLineHeight)
			if metaLineView.frame != f { metaLineView.frame = f }
			cursorY += metrics.metaLineHeight + 4
		}
		if let subtitleLabel, !subtitleLabel.isHidden {
			let f = rect(metaLeading, cursorY, metaWidth, metrics.subtitleHeight)
			if subtitleLabel.frame != f { subtitleLabel.frame = f }
			cursorY += metrics.subtitleHeight + 4
		}
		if let footerLabel, !footerLabel.isHidden {
			let f = rect(metaLeading, cursorY, metaWidth, metrics.footerLabelHeight)
			if footerLabel.frame != f { footerLabel.frame = f }
			cursorY += metrics.footerLabelHeight + 4
		}
		if let footerStatsView, !footerStatsView.isHidden {
			let f = rect(metaLeading, cursorY, metaWidth, metrics.footerStatsHeight)
			if footerStatsView.frame != f { footerStatsView.frame = f }
		}

		if let menuButton, !menuButton.isHidden {
			let f = rect(width - 44, 0, 44, 44)
			if menuButton.frame != f { menuButton.frame = f }
		}
	}

	private func layoutCoverOverlays(rtl: Bool) {
		let cw = coverSize.width
		let ch = coverSize.height
		func coverRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
			CGRect(x: rtl ? cw - x - w : x, y: y, width: w, height: h)
		}

		if let rankBadge, !rankBadge.isHidden {
			let size = rankBadgeSize
			let f = coverRect(6, 6, size.width, size.height)
			if rankBadge.frame != f { rankBadge.frame = f }
		}
		if let statusBadgeView, !statusBadgeView.isHidden {
			let maxW = max(0, cw - 12)
			let size = statusBadgeView.sizeThatFits(CGSize(width: maxW, height: .greatestFiniteMagnitude))
			let f = coverRect(6, 6, min(maxW, size.width), size.height)
			if statusBadgeView.frame != f { statusBadgeView.frame = f }
		}
		if let progressBar, !progressBar.isHidden {
			let f = CGRect(x: 0, y: ch - UIKitWatchProgressBar.height, width: cw, height: UIKitWatchProgressBar.height)
			if progressBar.frame != f { progressBar.frame = f }
		}
		if let durationBadge, !durationBadge.isHidden {
			let size = durationBadge.sizeThatFits(CGSize(width: max(0, cw - 12), height: .greatestFiniteMagnitude))
			let f = coverRect(cw - 6 - size.width, ch - 6 - size.height, size.width, size.height)
			if durationBadge.frame != f { durationBadge.frame = f }
		}
	}

	private func ensureMetrics(for width: CGFloat, rtl: Bool) {
		if abs(metrics.width - width) < 0.25 && metrics.rtl == rtl {
			return
		}
		let titleWidth: CGFloat
		let metaWidth: CGFloat
		switch layoutMode {
		case .horizontal:
			let textLeading = coverSize.width + RowGeometry.coverToTextSpacing
			let titleTrailing: CGFloat = reservesMenuSpace ? 44 : 8
			titleWidth = max(0, width - textLeading - titleTrailing)
			metaWidth = max(0, width - textLeading - 8)
		case .libraryVertical:
			titleWidth = width
			metaWidth = width
		}

		let titleHeight = Self.labelHeight(titleLabel, width: titleWidth)
		var metaLineH: CGFloat = 0
		var subtitleH: CGFloat = 0
		var footerLabelH: CGFloat = 0
		var footerStatsH: CGFloat = 0
		var blockH: CGFloat = 0
		var visibleCount = 0

		if let metaLineView, !metaLineView.isHidden, metaWidth > 0 {
			let measured = metaLineView.systemLayoutSizeFitting(
				CGSize(width: metaWidth, height: 0),
				withHorizontalFittingPriority: .required,
				verticalFittingPriority: .fittingSizeLevel
			)
			metaLineH = ceil(measured.height)
			blockH += metaLineH
			visibleCount += 1
		}
		if let subtitleLabel, !subtitleLabel.isHidden {
			subtitleH = Self.labelHeight(subtitleLabel, width: metaWidth)
			blockH += subtitleH
			visibleCount += 1
		}
		if let footerLabel, !footerLabel.isHidden {
			footerLabelH = Self.labelHeight(footerLabel, width: metaWidth)
			blockH += footerLabelH
			visibleCount += 1
		}
		if let footerStatsView, !footerStatsView.isHidden, metaWidth > 0 {
			footerStatsH = ceil(footerStatsView.sizeThatFits(CGSize(width: metaWidth, height: .greatestFiniteMagnitude)).height)
			blockH += footerStatsH
			visibleCount += 1
		}
		if visibleCount > 1 {
			blockH += CGFloat(visibleCount - 1) * 4
		}

		let totalHeight: CGFloat
		switch layoutMode {
		case .horizontal:
			totalHeight = max(coverSize.height, 2 + titleHeight + 6 + blockH + 2)
		case .libraryVertical:
			totalHeight = max(coverSize.height, coverSize.height + 10 + titleHeight + 6 + blockH)
		}

		metrics = RowMetrics(
			width: width,
			rtl: rtl,
			titleHeight: titleHeight,
			metaLineHeight: metaLineH,
			subtitleHeight: subtitleH,
			footerLabelHeight: footerLabelH,
			footerStatsHeight: footerStatsH,
			metaBlockHeight: blockH,
			totalHeight: totalHeight
		)
	}

	private static func labelHeight(_ label: UILabel, width: CGFloat) -> CGFloat {
		guard width > 0, let text = label.text, !text.isEmpty else { return 0 }
		return ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
	}

	private func applyStyleIfNeeded(_ style: RowStyle) {
		guard activeStyle != style else { return }
		activeStyle = style
		coverBox.configureStyle(cornerRadius: style.coverRadius, scrim: .cardBottom, showsBorder: true)
		contentView.backgroundColor = .clear
		contentView.layer.cornerRadius = 0
		contentView.layer.borderWidth = 0
		contentView.layer.borderColor = nil
	}

	private func applyAvailabilityPresentation(isUnavailable: Bool) {
		guard self.isUnavailable != isUnavailable else { return }
		self.isUnavailable = isUnavailable
		let alpha: CGFloat = isUnavailable ? 0.58 : 1.0
		coverBox.imageView.alpha = alpha
		titleLabel.alpha = alpha
		metaLineView?.alpha = alpha
		subtitleLabel?.alpha = alpha
		footerLabel?.alpha = alpha
		footerStatsView?.alpha = alpha
		menuButton?.alpha = 1.0
	}

	private func configureOverlays(_ model: Model, traits: UITraitCollection) {
		if let rank = model.rank {
			let badge = ensureRankBadge()
			badge.isHidden = false
			badge.configure(rank: rank, traitCollection: traits)
			rankBadgeSize = badge.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
			statusBadgeView?.isHidden = true
		} else {
			rankBadge?.isHidden = true
			if let text = model.statusBadge, !text.isEmpty {
				let bgColor: UIColor = switch model.statusBadgeStyle {
				case .neutral, .accent: MediaBadgeStyle.fill
				case .warning: UIColor.systemRed.withAlphaComponent(0.84)
				}
				let badge = ensureStatusBadge()
				badge.isHidden = false
				badge.configure(
					text: text,
					backgroundColor: bgColor,
					textColor: UIColor.white.withAlphaComponent(0.95),
					font: MediaBadgeStyle.standard.font(traits: traits),
					borderColor: UIColor.white.withAlphaComponent(0.16).cgColor
				)
			} else {
				statusBadgeView?.isHidden = true
			}
		}

		if UIKitWatchProgressBar.fraction(model.watchProgress) != nil {
			ensureProgressBar().configure(progress: model.watchProgress)
		} else if let progressBar, !progressBar.isHidden {
			progressBar.configure(progress: nil)
		}

		let resolvedDuration: String? = if let durationText = model.durationText, !durationText.isEmpty {
			durationText
		} else if model.duration > 0 {
			FormatUtils.duration(model.duration)
		} else {
			nil
		}
		if let resolvedDuration {
			let badge = ensureDurationBadge()
			badge.isHidden = false
			badge.configure(
				text: resolvedDuration,
				backgroundColor: MediaBadgeStyle.fill,
				textColor: .white,
				font: MediaBadgeStyle.standard.font(traits: traits),
				borderColor: nil
			)
		} else {
			durationBadge?.isHidden = true
		}
	}

	private func configureSubtitleAndFooter(_ model: Model, traits: UITraitCollection) {
		let metaFont = UIKitFeedFont.font(
			for: model.style == .feed ? .rowMeta : .libraryRowMeta,
			traitCollection: traits
		)
		switch model.subtitle {
		case .metaLine(let ownerName, let viewCount, let publishedAt):
			let view = ensureMetaLineView()
			if view.isHidden { view.isHidden = false }
			view.alpha = model.isUnavailable ? 0.58 : 1.0
			view.configure(
				ownerName: ownerName,
				viewCount: viewCount,
				publishedAt: publishedAt,
				font: metaFont,
				color: .secondaryLabel
			)
			subtitleLabel?.isHidden = true
		case .text(let text):
			metaLineView?.isHidden = true
			if let text, !text.isEmpty {
				let label = ensureSubtitleLabel()
				if label.isHidden { label.isHidden = false }
				label.text = text
				label.font = metaFont
			} else {
				subtitleLabel?.isHidden = true
			}
		}

		let footerFont = UIKitFeedFont.font(for: .libraryRowFooter, traitCollection: traits)
		switch model.footer {
		case .none:
			footerLabel?.isHidden = true
			footerStatsView?.isHidden = true
		case .text(let value):
			footerStatsView?.isHidden = true
			if !value.isEmpty {
				let label = ensureFooterLabel()
				if label.isHidden { label.isHidden = false }
				label.textColor = model.footerColor
				label.text = value
				label.font = footerFont
			} else {
				footerLabel?.isHidden = true
			}
		case .stats(let play, let danmaku):
			footerLabel?.isHidden = true
			if play != nil || danmaku != nil {
				ensureFooterStatsView().configure(play: play, danmaku: danmaku, font: footerFont)
			} else {
				footerStatsView?.isHidden = true
			}
		}
	}

	private func configureTrailingMenu(_ model: Model) {
		if let menu = model.trailingMenu {
			let button = ensureMenuButton()
			button.isHidden = false
			button.menu = menu
			button.isEnabled = model.isTrailingMenuEnabled
			button.accessibilityLabel = model.trailingMenuAccessibilityLabel ?? NavigationButtonStyle.moreLabel
			reservesMenuSpace = true
		} else {
			if let menuButton {
				menuButton.isHidden = true
				menuButton.menu = nil
			}
			reservesMenuSpace = model.reservesMenuSpace
		}
	}

	func reset() {
		coverBox.resetCover()
		applyAvailabilityPresentation(isUnavailable: false)
		rankBadge?.isHidden = true
		statusBadgeView?.isHidden = true
		if let progressBar, !progressBar.isHidden { progressBar.configure(progress: nil) }
		durationBadge?.isHidden = true
		if let menuButton {
			menuButton.menu = nil
			menuButton.isHidden = true
		}
		metrics.width = -1
	}
}

extension UIKitRowVideoCell {
	enum RowStyle: Equatable, Sendable {
		case feed
		case library

		var coverRadius: CGFloat {
			self == .feed ? VideoCardMetrics.cornerRadius : AppRadius.thumbnail
		}
	}

	enum StatusBadgeStyle: Equatable, Sendable {
		case neutral
		case warning
		case accent
	}

	enum SubtitleMode: Equatable, Sendable {
		case metaLine(ownerName: String, viewCount: Int, publishedAt: Int? = nil)
		case text(String?)
	}

	enum FooterMode: Equatable, Sendable {
		case none
		case text(String)
		case stats(play: Int?, danmaku: Int?)
	}

	struct Model {
		var style: RowStyle = .feed
		let title: String
		let sources: VideoCoverSources
		var duration: Int = 0
		var durationText: String?
		let subtitle: SubtitleMode
		var footer: FooterMode = .none
		var footerColor: UIColor = .tertiaryLabel
		var rank: Int?
		var watchProgress: Double?
		var isUnavailable: Bool = false
		var statusBadge: String?
		var statusBadgeStyle: StatusBadgeStyle = .neutral
		var reservesMenuSpace = false
		var trailingMenu: UIMenu?
		var trailingMenuAccessibilityLabel: String?
		var isTrailingMenuEnabled: Bool = true
		let columnWidth: CGFloat
		let coverPresentation: CoverPresentation
	}
}

@MainActor
private final class RowPillBadge: UIView {
	private static let hPad = MediaBadgeStyle.standard.horizontal
	private static let vPad = MediaBadgeStyle.standard.vertical
	private let label = UILabel()
	private var cachedUnconstrained: CGSize?
	private var lastText: String?
	private var lastFont: UIFont?
	private var lastHasBorder = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		layer.cornerCurve = .continuous
		layer.cornerRadius = AppRadius.badge
		label.numberOfLines = 1
		label.lineBreakMode = .byTruncatingTail
		label.adjustsFontForContentSizeCategory = true
		addSubview(label)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(
		text: String,
		backgroundColor: UIColor,
		textColor: UIColor,
		font: UIFont,
		borderColor: CGColor?
	) {
		self.backgroundColor = backgroundColor
		label.textColor = textColor
		if lastText != text || lastFont !== font {
			label.text = text
			label.font = font
			lastText = text
			lastFont = font
			cachedUnconstrained = nil
			setNeedsLayout()
		}
		if let borderColor {
			layer.borderWidth = UIKitFeedLayoutMetrics.hairlineWidth
			layer.borderColor = borderColor
			lastHasBorder = true
		} else if lastHasBorder {
			layer.borderWidth = 0
			layer.borderColor = nil
			lastHasBorder = false
		}
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let maxTextWidth = max(0, size.width - Self.hPad * 2)
		let natural: CGSize
		if let cachedUnconstrained {
			natural = cachedUnconstrained
		} else {
			let measured = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
			natural = CGSize(width: ceil(measured.width) + Self.hPad * 2, height: ceil(measured.height) + Self.vPad * 2)
			cachedUnconstrained = natural
		}
		if natural.width <= size.width {
			return natural
		}
		let wrapped = label.sizeThatFits(CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude))
		return CGSize(width: min(size.width, ceil(wrapped.width) + Self.hPad * 2), height: ceil(wrapped.height) + Self.vPad * 2)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		label.frame = bounds.insetBy(dx: Self.hPad, dy: Self.vPad)
	}
}

@MainActor
private final class UIKitRowFooterStatsView: UIView {
	private static var symbols: (font: UIFont, play: UIImage?, danmaku: UIImage?)?
	private static let iconSpacing: CGFloat = 3
	private static let groupSpacing: CGFloat = 10

	private let playIcon = UIImageView()
	private let playLabel = UILabel()
	private let danmakuIcon = UIImageView()
	private let danmakuLabel = UILabel()
	private var lastFont: UIFont?
	private var cachedPlayIconSize: CGSize = .zero
	private var cachedPlayLabelSize: CGSize = .zero
	private var cachedDanmakuIconSize: CGSize = .zero
	private var cachedDanmakuLabelSize: CGSize = .zero
	private var hasPlay = false
	private var hasDanmaku = false
	private var needsMeasure = true

	override init(frame: CGRect) {
		super.init(frame: frame)
		for (icon, label) in [(playIcon, playLabel), (danmakuIcon, danmakuLabel)] {
			icon.tintColor = .tertiaryLabel
			icon.contentMode = .scaleAspectFit
			icon.isHidden = true
			label.textColor = .tertiaryLabel
			label.numberOfLines = 1
			label.adjustsFontForContentSizeCategory = true
			label.isHidden = true
			addSubview(icon)
			addSubview(label)
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(play: Int?, danmaku: Int?, font: UIFont) {
		hasPlay = play != nil
		hasDanmaku = danmaku != nil
		isHidden = !hasPlay && !hasDanmaku
		guard !isHidden else { return }

		let fontChanged = lastFont !== font
		if fontChanged {
			lastFont = font
			if Self.symbols?.font != font {
				let config = UIImage.SymbolConfiguration(font: font, scale: .small)
				Self.symbols = (font, UIImage(systemName: "play.fill", withConfiguration: config),
								UIImage(systemName: "text.bubble", withConfiguration: config))
			}
			playIcon.image = Self.symbols?.play
			danmakuIcon.image = Self.symbols?.danmaku
			playLabel.font = font
			danmakuLabel.font = font
		}

		playIcon.isHidden = !hasPlay
		playLabel.isHidden = !hasPlay
		if let play {
			let text = FormatUtils.viewCount(play)
			if playLabel.text != text { playLabel.text = text }
		}

		danmakuIcon.isHidden = !hasDanmaku
		danmakuLabel.isHidden = !hasDanmaku
		if let danmaku {
			let text = FormatUtils.viewCount(danmaku)
			if danmakuLabel.text != text { danmakuLabel.text = text }
		}

		needsMeasure = true
		setNeedsLayout()
	}

	private func ensureMeasured() {
		guard needsMeasure else { return }
		needsMeasure = false
		let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
		if hasPlay {
			cachedPlayIconSize = playIcon.sizeThatFits(unbounded)
			let labelSize = playLabel.sizeThatFits(unbounded)
			cachedPlayLabelSize = CGSize(width: ceil(labelSize.width), height: ceil(labelSize.height))
		} else {
			cachedPlayIconSize = .zero
			cachedPlayLabelSize = .zero
		}
		if hasDanmaku {
			cachedDanmakuIconSize = danmakuIcon.sizeThatFits(unbounded)
			let labelSize = danmakuLabel.sizeThatFits(unbounded)
			cachedDanmakuLabelSize = CGSize(width: ceil(labelSize.width), height: ceil(labelSize.height))
		} else {
			cachedDanmakuIconSize = .zero
			cachedDanmakuLabelSize = .zero
		}
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		guard hasPlay || hasDanmaku else { return .zero }
		ensureMeasured()
		var width: CGFloat = 0
		var height: CGFloat = 0
		if hasPlay {
			width += cachedPlayIconSize.width + Self.iconSpacing + cachedPlayLabelSize.width
			height = max(height, cachedPlayIconSize.height, cachedPlayLabelSize.height)
		}
		if hasDanmaku {
			if hasPlay { width += Self.groupSpacing }
			width += cachedDanmakuIconSize.width + Self.iconSpacing + cachedDanmakuLabelSize.width
			height = max(height, cachedDanmakuIconSize.height, cachedDanmakuLabelSize.height)
		}
		return CGSize(width: min(size.width, ceil(width)), height: ceil(height))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard hasPlay || hasDanmaku else { return }
		ensureMeasured()
		let width = bounds.width
		let height = bounds.height
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		func place(_ x: CGFloat, _ size: CGSize) -> CGRect {
			let y = (height - size.height) * 0.5
			return CGRect(x: rtl ? width - x - size.width : x, y: y, width: size.width, height: size.height)
		}

		var cursorX: CGFloat = 0
		if hasPlay {
			playIcon.frame = place(cursorX, cachedPlayIconSize)
			cursorX += cachedPlayIconSize.width + Self.iconSpacing
			let labelW = min(cachedPlayLabelSize.width, max(0, width - cursorX))
			playLabel.frame = place(cursorX, CGSize(width: labelW, height: cachedPlayLabelSize.height))
			cursorX += labelW + Self.groupSpacing
		}
		if hasDanmaku {
			danmakuIcon.frame = place(cursorX, cachedDanmakuIconSize)
			cursorX += cachedDanmakuIconSize.width + Self.iconSpacing
			let labelW = min(cachedDanmakuLabelSize.width, max(0, width - cursorX))
			danmakuLabel.frame = place(cursorX, CGSize(width: labelW, height: cachedDanmakuLabelSize.height))
		}
	}
}

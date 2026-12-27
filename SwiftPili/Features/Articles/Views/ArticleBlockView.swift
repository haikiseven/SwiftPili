import UIKit

@MainActor
enum ArticleBlockView {
	static func estimatedHeight(
		_ block: ArticleBlock,
		typography style: ArticleTypographySnapshot,
		width: CGFloat
	) -> CGFloat {
		// Match the text container and paragraph metrics without allocating a view per block.
		func measure(
			_ text: AttributedString,
			_ size: CGFloat,
			_ role: UIFont.TextStyle,
			_ spacing: CGFloat,
			inset: CGFloat = 0,
			weight: UIFont.Weight = .regular
		) -> CGFloat {
			let font = UIFontMetrics(forTextStyle: role).scaledFont(for: .systemFont(ofSize: size, weight: weight))
			let paragraph = NSMutableParagraphStyle()
			paragraph.lineSpacing = spacing
			let body = String(text.characters) as NSString
			let bounds = body.boundingRect(
				with: CGSize(width: max(1, width - inset), height: .greatestFiniteMagnitude),
				options: [.usesLineFragmentOrigin, .usesFontLeading],
				attributes: [.font: font, .paragraphStyle: paragraph],
				context: nil
			)
			return ceil(max(font.lineHeight, bounds.height))
		}
		switch block {
		case .heading(let text):
			return AppSpacing.m + measure(text, style.headingPointSize, .title3, style.quoteLineSpacing, weight: .semibold)
		case .paragraph(let text):
			return measure(text, style.bodyPointSize, .body, style.paragraphLineSpacing)
		case .quote(let text):
			return 2 * AppSpacing.m + measure(text, style.quotePointSize, .callout, style.quoteLineSpacing, inset: 2 * AppSpacing.l)
		case .listItem(let text):
			let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: style.bodyPointSize))
			let inset = ceil(("•" as NSString).size(withAttributes: [.font: font]).width) + 8
			return measure(text, style.bodyPointSize, .body, style.listItemLineSpacing, inset: inset)
		case .caption(let text):
			return measure(text, style.captionPointSize, .caption1, 0)
		case .image(let picture):
			return width / picture.readerAspect(fallback: 4 / 3)
		}
	}

	static func makeNativeView(
		block: ArticleBlock,
		typography style: ArticleTypographySnapshot,
		openURL: @escaping (URL) -> Void,
		openImage: @escaping () -> Void
	) -> UIView {
		switch block {
		case .heading, .paragraph, .quote, .caption:
			let view = ArticleTextView()
			applyTextBlock(block, typography: style, to: view, openURL: openURL)
			return view
		case .listItem(let text):
			let view = ArticleListItemView()
			view.configure(text: text, typography: style, openURL: openURL)
			return view
		case .image(let picture):
			return NativeArticleImage(picture: picture, openImage: openImage)
		}
	}

	static func updateNativeView(
		_ existing: UIView,
		block: ArticleBlock,
		typography style: ArticleTypographySnapshot,
		openURL: @escaping (URL) -> Void,
		openImage: @escaping () -> Void
	) -> Bool {
		switch block {
		case .heading, .paragraph, .quote, .caption:
			guard let textView = existing as? ArticleTextView else { return false }
			applyTextBlock(block, typography: style, to: textView, openURL: openURL)
			return true
		case .listItem(let text):
			guard let listItem = existing as? ArticleListItemView else { return false }
			listItem.configure(text: text, typography: style, openURL: openURL)
			return true
		case .image(let picture):
			guard let image = existing as? NativeArticleImage else { return false }
			image.configure(picture: picture, openImage: openImage)
			return true
		}
	}

	private static func applyTextBlock(
		_ block: ArticleBlock,
		typography style: ArticleTypographySnapshot,
		to view: ArticleTextView,
		openURL: @escaping (URL) -> Void
	) {
		switch block {
		case .heading(let text):
			let font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: style.headingPointSize, weight: .semibold))
			view.configure(
				text, font: font, color: .label, spacing: style.quoteLineSpacing,
				insets: UIEdgeInsets(top: AppSpacing.m, left: 0, bottom: 0, right: 0),
				backgroundColor: .clear, cornerRadius: 0, isHeader: true, openURL: openURL
			)
		case .paragraph(let text):
			let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: style.bodyPointSize, weight: .regular))
			view.configure(
				text, font: font, color: .label, spacing: style.paragraphLineSpacing,
				insets: .zero, backgroundColor: .clear, cornerRadius: 0, isHeader: false, openURL: openURL
			)
		case .quote(let text):
			let font = UIFontMetrics(forTextStyle: .callout).scaledFont(for: .systemFont(ofSize: style.quotePointSize, weight: .regular))
			view.configure(
				text, font: font, color: .secondaryLabel, spacing: style.quoteLineSpacing,
				insets: UIEdgeInsets(top: AppSpacing.m, left: AppSpacing.l, bottom: AppSpacing.m, right: AppSpacing.l),
				backgroundColor: .secondarySystemBackground, cornerRadius: AppRadius.control, isHeader: false, openURL: openURL
			)
		case .caption(let text):
			let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: style.captionPointSize, weight: .regular))
			view.configure(
				text, font: font, color: .secondaryLabel, spacing: 0, alignment: .center,
				insets: .zero, backgroundColor: .clear, cornerRadius: 0, isHeader: false, openURL: openURL
			)
		case .listItem, .image:
			break
		}
	}
}

final class ArticleListItemView: UIStackView {
	private let bullet = UILabel()
	private let item = ArticleTextView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		spacing = 8
		alignment = .top
		bullet.text = "•"
		bullet.textColor = .secondaryLabel
		bullet.setContentHuggingPriority(.required, for: .horizontal)
		bullet.setContentCompressionResistancePriority(.required, for: .horizontal)
		addArrangedSubview(bullet)
		addArrangedSubview(item)
	}

	@available(*, unavailable)
	required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(text: AttributedString, typography style: ArticleTypographySnapshot, openURL: @escaping (URL) -> Void) {
		let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: style.bodyPointSize))
		item.configure(text, font: font, color: .label, spacing: style.listItemLineSpacing, openURL: openURL)
		bullet.font = font
	}
}

final class ArticleTextView: UITextView, UITextViewDelegate {
	private struct AttributedCacheKey: Hashable {
		let text: AttributedString
		let fontName: String
		let fontSizeTenths: Int
		let spacingTenths: Int
		let alignmentRaw: Int
		let isSecondary: Bool
	}

	private static var attributedCacheCurrent: [AttributedCacheKey: NSAttributedString] = [:]
	private static var attributedCachePrevious: [AttributedCacheKey: NSAttributedString] = [:]

	private var openLink: ((URL) -> Void)?

	override init(frame: CGRect, textContainer: NSTextContainer?) {
		super.init(frame: frame, textContainer: textContainer)
		delegate = self
		backgroundColor = .clear
		isScrollEnabled = false
		scrollsToTop = false
		isEditable = false
		isSelectable = true
		textContainerInset = .zero
		self.textContainer.lineFragmentPadding = 0
		setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		layer.cornerCurve = .continuous
		linkTextAttributes = [.foregroundColor: UIColor.biliAccent]
	}

	convenience init(
		_ text: AttributedString, font: UIFont, color: UIColor = .label, spacing: CGFloat = 0,
		alignment: NSTextAlignment = .natural, openURL: ((URL) -> Void)? = nil
	) {
		self.init(frame: .zero, textContainer: nil)
		configure(text, font: font, color: color, spacing: spacing, alignment: alignment, openURL: openURL)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(
		_ text: AttributedString,
		font: UIFont,
		color: UIColor = .label,
		spacing: CGFloat = 0,
		alignment: NSTextAlignment = .natural,
		insets: UIEdgeInsets = .zero,
		backgroundColor: UIColor = .clear,
		cornerRadius: CGFloat = 0,
		isHeader: Bool = false,
		openURL: ((URL) -> Void)? = nil
	) {
		openLink = openURL
		self.backgroundColor = backgroundColor
		layer.cornerRadius = cornerRadius
		textContainerInset = insets
		if isHeader {
			accessibilityTraits.insert(.header)
		} else {
			accessibilityTraits.remove(.header)
		}
		linkTextAttributes = [.foregroundColor: UIColor.biliAccent]

		let key = AttributedCacheKey(
			text: text,
			fontName: font.fontName,
			fontSizeTenths: Int((font.pointSize * 10).rounded()),
			spacingTenths: Int((spacing * 10).rounded()),
			alignmentRaw: alignment.rawValue,
			isSecondary: color === UIColor.secondaryLabel
		)
		if let cached = Self.attributedCacheCurrent[key] {
			attributedText = cached
			return
		}
		if let cached = Self.attributedCachePrevious[key] {
			Self.attributedCacheCurrent[key] = cached
			attributedText = cached
			return
		}
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineSpacing = spacing
		paragraph.alignment = alignment
		let value = NSMutableAttributedString(attributedString: NSAttributedString(text))
		value.addAttributes(
			[.font: font, .foregroundColor: color, .paragraphStyle: paragraph],
			range: NSRange(location: 0, length: value.length)
		)
		if Self.attributedCacheCurrent.count >= 256 {
			Self.attributedCachePrevious = Self.attributedCacheCurrent
			Self.attributedCacheCurrent.removeAll(keepingCapacity: true)
		}
		Self.attributedCacheCurrent[key] = value
		attributedText = value
	}

	func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
		guard case let .link(url) = textItem.content, let openLink else { return defaultAction }
		return UIAction { _ in openLink(url) }
	}
}

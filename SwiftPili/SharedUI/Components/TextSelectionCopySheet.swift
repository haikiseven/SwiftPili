import UIKit

@MainActor
final class TextSelectionCopySheet: UIViewController {
	let rawText: String
	let textView = UITextView()

	init(text: String, title: String = String(localized: "Select Text")) {
		self.rawText = text
		super.init(nibName: nil, bundle: nil)
		self.title = title
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			systemItem: .close,
			primaryAction: UIAction { [weak self] _ in
				self?.dismiss(animated: true)
			}
		)
		let copyAllItem = UIBarButtonItem(
			title: String(localized: "Copy All"),
			primaryAction: UIAction { [weak self] _ in
				self?.copyAllAndDismiss()
			}
		)
		copyAllItem.accessibilityIdentifier = "textSelectionCopySheet.copyAll"
		navigationItem.rightBarButtonItem = copyAllItem

		textView.text = rawText
		textView.font = .preferredFont(forTextStyle: .body)
		textView.textColor = .label
		textView.backgroundColor = .clear
		textView.isEditable = false
		textView.isSelectable = true
		textView.isScrollEnabled = true
		textView.alwaysBounceVertical = true
		textView.adjustsFontForContentSizeCategory = true
		textView.textContainerInset = UIEdgeInsets(top: 16, left: 20, bottom: 24, right: 20)
		textView.textContainer.lineFragmentPadding = 0
		textView.accessibilityIdentifier = "textSelectionCopySheet.textView"
		textView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(textView)

		NSLayoutConstraint.activate([
			textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
			textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
	}

	private func copyAllAndDismiss() {
		UIPasteboard.general.string = rawText
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
		dismiss(animated: true)
	}

	static func present(
		text: String,
		title: String = String(localized: "Select Text"),
		from sourceView: UIView
	) {
		guard let host = topPresenter(from: sourceView) else { return }
		present(text: text, title: title, from: host)
	}

	static func present(
		text: String,
		title: String = String(localized: "Select Text"),
		from presenter: UIViewController
	) {
		guard !text.isEmpty else { return }
		var top = presenter
		while let presented = top.presentedViewController, !presented.isBeingDismissed {
			top = presented
		}
		let sheet = TextSelectionCopySheet(text: text, title: title)
		let nav = UINavigationController(rootViewController: sheet)
		nav.modalPresentationStyle = .pageSheet
		if let presentation = nav.sheetPresentationController {
			presentation.detents = [.medium(), .large()]
			presentation.prefersGrabberVisible = true
			presentation.prefersScrollingExpandsWhenScrolledToEdge = true
			presentation.prefersEdgeAttachedInCompactHeight = true
		}
		top.present(nav, animated: true)
	}

	static func topPresenter(from view: UIView) -> UIViewController? {
		guard view.window != nil else { return nil }
		var responder: UIResponder? = view
		while let node = responder {
			if let controller = node as? UIViewController {
				var top = controller
				while let presented = top.presentedViewController, !presented.isBeingDismissed {
					top = presented
				}
				return top
			}
			responder = node.next
		}
		return view.window?.rootViewController
	}
}

@MainActor
enum TextContextMenuPreview {
	static let padding = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
	static let cornerRadius: CGFloat = 14

	static func makePreview(for sourceView: UIView) -> UITargetedPreview? {
		guard let window = sourceView.window,
			  let superview = sourceView.superview,
			  sourceView.bounds.width > 1,
			  sourceView.bounds.height > 1 else {
			return nil
		}
		let content: UIView
		if let snapshot = sourceView.snapshotView(afterScreenUpdates: false)
			?? sourceView.snapshotView(afterScreenUpdates: true) {
			content = snapshot
		} else {
			let format = UIGraphicsImageRendererFormat()
			format.scale = max(window.screen.scale, 1)
			let image = UIGraphicsImageRenderer(bounds: sourceView.bounds, format: format).image { context in
				sourceView.layer.render(in: context.cgContext)
			}
			let imageView = UIImageView(image: image)
			imageView.contentMode = .scaleToFill
			content = imageView
		}
		let horizontalPad = min(
			padding.left,
			max(6, (window.bounds.width - sourceView.bounds.width) / 2 - 4)
		)
		let verticalPad = padding.top
		let wrapperSize = CGSize(
			width: sourceView.bounds.width + horizontalPad * 2,
			height: sourceView.bounds.height + verticalPad * 2
		)
		let wrapper = UIView(frame: CGRect(origin: .zero, size: wrapperSize))
		let platterColor = sourceView.traitCollection.userInterfaceStyle == .dark
			? UIColor.secondarySystemBackground.resolvedColor(with: sourceView.traitCollection)
			: UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection)
		wrapper.backgroundColor = platterColor
		content.frame = CGRect(
			x: horizontalPad,
			y: verticalPad,
			width: sourceView.bounds.width,
			height: sourceView.bounds.height
		)
		wrapper.addSubview(content)

		let parameters = UIPreviewParameters()
		parameters.backgroundColor = platterColor
		parameters.visiblePath = UIBezierPath(
			roundedRect: wrapper.bounds,
			cornerRadius: cornerRadius
		)
		return UITargetedPreview(
			view: wrapper,
			parameters: parameters,
			target: UIPreviewTarget(container: superview, center: sourceView.center)
		)
	}
}

@MainActor
enum TextCopyMenu {
	static func actions(
		text: String,
		sourceView: UIView,
		onCopyAll: (@MainActor (String) -> Void)? = nil
	) -> [UIAction] {
		actions(
			text: text,
			presenter: { [weak sourceView] in
				guard let sourceView else { return nil }
				return TextSelectionCopySheet.topPresenter(from: sourceView)
			},
			onCopyAll: onCopyAll
		)
	}

	static func actions(
		text: String,
		presenter: @escaping @MainActor () -> UIViewController?,
		onCopyAll: (@MainActor (String) -> Void)? = nil
	) -> [UIAction] {
		[
			UIAction(title: String(localized: "Copy All"), image: UIImage(systemName: "doc.on.doc")) { _ in
				if let onCopyAll {
					onCopyAll(text)
				} else {
					UIPasteboard.general.string = text
					UIImpactFeedbackGenerator(style: .light).impactOccurred()
					AppNoticeCenter.shared.show(String(localized: "Copied"), style: .success)
				}
			},
			UIAction(title: String(localized: "Select Text"), image: UIImage(systemName: "text.cursor")) { _ in
				guard let host = presenter() else { return }
				TextSelectionCopySheet.present(text: text, from: host)
			},
		]
	}
}

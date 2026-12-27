import Kingfisher
import UIKit

extension ArticlePicture {
	func readerAspect(fallback: CGFloat) -> CGFloat {
		max(1 / 6, aspectRatio.map { CGFloat($0) } ?? fallback)
	}
}

final class NativeArticleImage: UIControl {
	private var picture: ArticlePicture
	private var fallbackAspect: CGFloat
	private var openImage: (() -> Void)?
	private let imageView = UIImageView()
	private var ratioConstraint: NSLayoutConstraint?
	private var appliedAspect: CGFloat = 0
	private var requestBox: CGSize = .zero
	private var requestScale: CGFloat = 0
	private var appliedURL: URL?

	init(picture: ArticlePicture, fallbackAspect: CGFloat = 4 / 3, openImage: (() -> Void)? = nil) {
		self.picture = picture
		self.fallbackAspect = fallbackAspect
		self.openImage = openImage
		super.init(frame: .zero)
		backgroundColor = .clear
		clipsToBounds = false
		imageView.backgroundColor = .secondarySystemFill
		imageView.layer.cornerRadius = AppRadius.control
		imageView.layer.cornerCurve = .continuous
		imageView.clipsToBounds = true
		imageView.contentMode = .scaleAspectFit
		addSubview(imageView)
		NSLayoutConstraint.activate([heightAnchor.constraint(greaterThanOrEqualToConstant: 1)])
		addAction(UIAction { [weak self] _ in self?.openImage?() }, for: .touchUpInside)
		configure(picture: picture, fallbackAspect: fallbackAspect, openImage: openImage)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(picture: ArticlePicture, fallbackAspect: CGFloat = 4 / 3, openImage: (() -> Void)? = nil) {
		let urlChanged = appliedURL != picture.url
		self.picture = picture
		self.fallbackAspect = fallbackAspect
		self.openImage = openImage
		appliedURL = picture.url

		let aspect = picture.readerAspect(fallback: fallbackAspect)
		if abs(appliedAspect - aspect) > 0.001 {
			appliedAspect = aspect
			ratioConstraint?.isActive = false
			let ratio = heightAnchor.constraint(equalTo: widthAnchor, multiplier: 1 / aspect)
			ratio.priority = UILayoutPriority(999)
			ratio.isActive = true
			ratioConstraint = ratio
		}

		let interactive = openImage != nil
		isUserInteractionEnabled = interactive
		isAccessibilityElement = interactive
		accessibilityTraits = interactive ? [.button, .image] : [.image]
		accessibilityLabel = interactive ? String(localized: "Image preview") : nil

		if urlChanged {
			imageView.kf.cancelDownloadTask()
			imageView.image = nil
			requestBox = .zero
			requestScale = 0
			setNeedsLayout()
		}
	}

	static func prefetchRequest(
		for picture: ArticlePicture,
		width: CGFloat,
		scale: CGFloat,
		fallbackAspect: CGFloat = 4 / 3
	) -> UIKitCoverPipeline.CoverRequest? {
		guard width > 1 else { return nil }
		let safeScale = UIKitCoverPipeline.resolvedDisplayScale(explicit: scale)
		let height = max(1, (width / picture.readerAspect(fallback: fallbackAspect)).rounded())
		let box = ImagePipelinePolicy.quantizedRequestBox(CGSize(width: width.rounded(), height: height))
		let url = picture.displayURL(pixelSize: CGSize(width: box.width * safeScale, height: box.height * safeScale))
		return UIKitCoverPipeline.CoverRequest(
			url: url,
			requestBox: box,
			scale: safeScale,
			displayMode: .entire,
			sourceURL: picture.url.absoluteString
		)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			imageView.kf.cancelDownloadTask()
			requestBox = .zero
		} else {
			setNeedsLayout()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		imageView.frame = bounds
		guard window != nil, bounds.width > 1, bounds.height > 0 else { return }
		let box = ImagePipelinePolicy.quantizedRequestBox(
			CGSize(width: bounds.width.rounded(), height: max(1, bounds.height.rounded()))
		)
		let scale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
		guard box != requestBox || scale != requestScale else { return }
		requestBox = box
		requestScale = scale
		let url = picture.displayURL(pixelSize: CGSize(width: box.width * scale, height: box.height * scale))
		var options: KingfisherOptionsInfo = [
			.processor(DownsamplingImageProcessor(size: box)),
			.cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
			.scaleFactor(scale),
			.keepCurrentImageWhileLoading
		]
		if url != picture.url { options.append(.alternativeSources([.network(picture.url)])) }
		if let fade = ImagePipelinePolicy.fadeSeconds(reduceMotion: UIAccessibility.isReduceMotionEnabled) {
			options.append(.transition(.fade(fade)))
		}
		imageView.kf.setImage(with: url, options: options)
	}
}

import Kingfisher
import UIKit

extension ArticlePicture {
	func readerAspect(fallback: CGFloat) -> CGFloat {
		max(1 / 6, aspectRatio.map { CGFloat($0) } ?? fallback)
	}
}

final class NativeArticleImage: UIControl {
	private let picture: ArticlePicture
	private let imageView = UIImageView()
	private var requestBox: CGSize = .zero
	private var requestScale: CGFloat = 0

	init(picture: ArticlePicture, fallbackAspect: CGFloat = 4 / 3, openImage: (() -> Void)? = nil) {
		self.picture = picture
		super.init(frame: .zero)
		backgroundColor = .secondarySystemFill
		layer.cornerRadius = AppRadius.control
		clipsToBounds = true
		imageView.contentMode = .scaleAspectFit
		addSubview(imageView)
		// The downloaded bitmap must never change the collection cell's fitted height.
		let aspect = picture.readerAspect(fallback: fallbackAspect)
		let ratio = heightAnchor.constraint(equalTo: widthAnchor, multiplier: 1 / aspect)
		ratio.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([ratio, heightAnchor.constraint(greaterThanOrEqualToConstant: 1)])
		isUserInteractionEnabled = openImage != nil
		if let openImage {
			isAccessibilityElement = true
			accessibilityTraits = [.button, .image]
			accessibilityLabel = String(localized: "Image preview")
			addAction(UIAction { _ in openImage() }, for: .touchUpInside)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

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

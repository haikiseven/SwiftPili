import Kingfisher
import SwiftUI

struct CoverImage: View {
	let urlString: String
	var displaySize: CGSize?
	var contentMode: SwiftUI.ContentMode = .fit
	var requestsServerCrop: Bool = false
	var fillAlignment: Alignment = .center
	var requestHeadroom: CoverRequestHeadroom = .none
	var requestSize: CGSize?
	var groundColor: Color = .imagePlaceholderOpaque
	var isDecorative: Bool = false
	var sourceRelation: CoverSourceFrameRelation?
	var fillsOfferedBox: Bool = false
	var onLoadedImage: ((UIImage) -> Void)?

	@State private var measuredBox: CGSize = .zero

	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.displayScale) private var displayScale

	init(
		urlString: String,
		displaySize: CGSize? = nil,
		contentMode: SwiftUI.ContentMode = .fit,
		requestsServerCrop: Bool = false,
		fillAlignment: Alignment = .center,
		requestHeadroom: CoverRequestHeadroom = .none,
		requestSize: CGSize? = nil,
		groundColor: Color = .imagePlaceholderOpaque,
		isDecorative: Bool = false,
		sourceRelation: CoverSourceFrameRelation? = nil,
		fillsOfferedBox: Bool = false,
		onLoadedImage: ((UIImage) -> Void)? = nil
	) {
		self.urlString = urlString
		self.displaySize = displaySize
		self.contentMode = contentMode
		self.requestsServerCrop = requestsServerCrop
		self.fillAlignment = fillAlignment
		self.requestHeadroom = requestHeadroom
		self.requestSize = requestSize
		self.groundColor = groundColor
		self.isDecorative = isDecorative
		self.sourceRelation = sourceRelation
		self.fillsOfferedBox = fillsOfferedBox
		self.onLoadedImage = onLoadedImage
	}

	var body: some View {
		let drawn = displayBox
		let request = UIKitCoverPipeline.coverRequest(
			urlString: urlString, drawnBox: drawn, requestSize: requestSize,
			displayMode: contentMode == .fill ? .fill : .entire,
			requestsServerCrop: requestsServerCrop, headroom: requestHeadroom, scale: displayScale
		)
		inOfferedBox(
			image(request: request, drawn: drawn)
				.background(groundColor)
		)
		.frame(width: fixedSide(drawn.width), height: fixedSide(drawn.height))
	}

	private var displayBox: CGSize {
		let pt = displaySize ?? measuredBox
		return CGSize(width: pt.width.rounded(), height: pt.height.rounded())
	}

	@ViewBuilder
	private func image(request: UIKitCoverPipeline.CoverRequest, drawn: CGSize) -> some View {
		let box = request.requestBox
		if box.width > 1, box.height > 1 {
			let chromeSide = min(drawn.width, drawn.height) > 1
				? min(drawn.width, drawn.height)
				: min(box.width, box.height)
			let kf = RequestedCoverImage(
				request: request,
				reduceMotion: reduceMotion,
				isDecorative: isDecorative,
				chromeSide: chromeSide,
				hasLoadedCallback: onLoadedImage != nil,
				onLoadedImage: onLoadedImage
			)
			.equatable()

			if contentMode == .fill {
				kf.scaledToFill()
					.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: fillAlignment)
					.clipped()
			} else {
				kf.scaledToFit()
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		} else {
			Color.clear
		}
	}

	@ViewBuilder
	private func inOfferedBox<V: View>(_ content: V) -> some View {
		if displaySize == nil {
			sizeProbe.overlay { content }
		} else if fillsOfferedBox {
			Color.clear.overlay { content }.clipped()
		} else {
			content
		}
	}

	private var sizeProbe: some View {
		GeometryReader { geo in
			Color.clear
				.onAppear { updateMeasured(geo.size) }
				.onChange(of: geo.size) { _, size in updateMeasured(size) }
		}
	}

	private func updateMeasured(_ size: CGSize) {
		guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
		guard abs(size.width - measuredBox.width) > 0.5 || abs(size.height - measuredBox.height) > 0.5 else {
			return
		}
		measuredBox = size
	}

	private func fixedSide(_ side: CGFloat) -> CGFloat? {
		displaySize == nil || fillsOfferedBox ? nil : side
	}
}

private struct RequestedCoverImage: View, Equatable {
	let request: UIKitCoverPipeline.CoverRequest
	let reduceMotion: Bool
	let isDecorative: Bool
	let chromeSide: CGFloat
	let hasLoadedCallback: Bool
	let onLoadedImage: ((UIImage) -> Void)?

	nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.request == rhs.request
			&& lhs.reduceMotion == rhs.reduceMotion
			&& lhs.isDecorative == rhs.isDecorative
			&& lhs.chromeSide == rhs.chromeSide
			&& lhs.hasLoadedCallback == rhs.hasLoadedCallback
	}

	var body: some View {
		var kf = KFImage(request.url)
			.setProcessor(DownsamplingImageProcessor(size: request.requestBox))
			.serialize(by: UIKitCoverPipeline.CoverSerializer.shared)
			.scaleFactor(request.scale)
			.cancelOnDisappear(true)
			.imageFadePolicy(reduceMotion: reduceMotion)
		if let onLoadedImage {
			kf = kf.onSuccess { onLoadedImage($0.image) }
		}
		return covered(kf.resizable(), shorterSide: chromeSide)
	}

	@ViewBuilder
	private func covered<Img: KFImageProtocol>(_ kf: Img, shorterSide: CGFloat) -> some View {
		if isDecorative {
			kf
		} else {
			kf.imageLoadingCover(ground: .clear, shorterSide: shorterSide)
		}
	}
}

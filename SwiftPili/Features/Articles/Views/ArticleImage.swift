import Kingfisher
import SwiftUI

/// An uncropped picture with a reservation shared by loading and loaded states.
struct ArticleImage: View {
    let picture: ArticlePicture
    var availableWidth: CGFloat?
    var fallbackAspect: CGFloat = 4 / 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var aspect: CGFloat {
        // Keep extremely tall strip images scrollable. They remain uncropped
        // and the previewer receives the original for full-resolution reading.
        max(1 / 6, picture.aspectRatio.map { CGFloat($0) } ?? fallbackAspect)
    }

    var body: some View {
        if let width = availableWidth, width > 1 {
            let box = CGSize(width: width.rounded(), height: max(1, (width / aspect).rounded()))
            Color.imagePlaceholder
                .frame(width: box.width, height: box.height)
                .overlay { loadedImage(box: box) }
        } else {
            Color.imagePlaceholder
                .aspectRatio(aspect, contentMode: .fit)
                .frame(minHeight: 1)
                .overlay {
                    GeometryReader { proxy in
                        let box = CGSize(width: proxy.size.width.rounded(), height: max(1, proxy.size.height.rounded()))
                        if box.width > 1 { loadedImage(box: box) }
                    }
                }
        }
    }

    private func loadedImage(box: CGSize) -> some View {
        let requestBox = ImagePipelinePolicy.quantizedRequestBox(box)
        let pixels = CGSize(width: requestBox.width * displayScale, height: requestBox.height * displayScale)
        let url = picture.displayURL(pixelSize: pixels)
        return KFImage(url)
            .alternativeSources(url == picture.url ? nil : [.network(picture.url)])
            .setProcessor(DownsamplingImageProcessor(size: requestBox))
            .backgroundDecode()
            .scaleFactor(displayScale)
            .cancelOnDisappear(true)
            .imageFadePolicy(reduceMotion: reduceMotion)
            .resizable()
            .imageLoadingCover(ground: .clear, shorterSide: min(box.width, box.height), showsIndicator: false)
            .scaledToFit()
            .frame(width: box.width, height: box.height)
    }
}

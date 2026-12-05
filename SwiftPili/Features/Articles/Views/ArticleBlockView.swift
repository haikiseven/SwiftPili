import SwiftUI
import UIKit

struct ArticleBlockView: View {
    let block: ArticleBlock
    var availableWidth: CGFloat?
    var typography: ArticleTypographySnapshot?
    let openImage: () -> Void

    private var resolvedTypography: ArticleTypographySnapshot {
        typography ?? ArticleReaderPreferences.shared.snapshot
    }

    private func scaledFont(
        baseSize: CGFloat,
        textStyle: UIFont.TextStyle,
        weight: Font.Weight = .regular
    ) -> Font {
        let size = UIFontMetrics(forTextStyle: textStyle).scaledValue(for: baseSize)
        return .system(size: size, weight: weight)
    }

    @ViewBuilder
    var body: some View {
        let style = resolvedTypography
        switch block {
        case .heading(let text):
            Text(text)
                .font(scaledFont(baseSize: style.headingPointSize, textStyle: .title3, weight: .semibold))
                .lineSpacing(style.quoteLineSpacing)
                .padding(.top, 8)
                .textSelection(.enabled)
        case .paragraph(let text):
            Text(text)
                .font(scaledFont(baseSize: style.bodyPointSize, textStyle: .body))
                .lineSpacing(style.paragraphLineSpacing)
                .textSelection(.enabled)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(Color.biliAccent.opacity(0.5))
                    .frame(width: 3)
                Text(text)
                    .font(scaledFont(baseSize: style.quotePointSize, textStyle: .callout))
                    .foregroundStyle(.secondary)
                    .lineSpacing(style.quoteLineSpacing)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        case .listItem(let text):
            HStack(alignment: .top, spacing: 8) {
                Text("•")
                    .font(scaledFont(baseSize: style.bodyPointSize, textStyle: .body))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(scaledFont(baseSize: style.bodyPointSize, textStyle: .body))
                    .lineSpacing(style.listItemLineSpacing)
                    .textSelection(.enabled)
            }
        case .caption(let text):
            Text(text)
                .font(scaledFont(baseSize: style.captionPointSize, textStyle: .caption1))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        case .image(let picture):
            Button(action: openImage) {
                ArticleImage(picture: picture, availableWidth: availableWidth)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.control))
            }
            .buttonStyle(.plain)
        }
    }
}

import SwiftUI

struct ArticleReaderHeader: View {
    struct Content: Hashable, Sendable {
        var title: String?
        var banner: ArticlePicture?
        var author: DetailAuthor?
        var reads: Int?
    }

    let content: Content
    var availableWidth: CGFloat?
    let relationship: DetailAuthorRelationship.Presentation
    let onAuthor: () -> Void
    let onFollow: () -> Void
    let onRetry: () -> Void

    @ViewBuilder
    var body: some View {
        if let banner = content.banner {
            ArticleImage(picture: banner, availableWidth: availableWidth, fallbackAspect: 2.5)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.control))
        }
        if let title = content.title, !title.isEmpty {
            Text(title)
                .font(.title2.weight(.bold))
                .textSelection(.enabled)
        }
        if let author = content.author {
            DetailAuthorRow(
                author: author, fillsWidth: true, relationship: relationship,
                onProfile: onAuthor, onFollow: onFollow, onRetry: onRetry
            )
        }
        if let views = content.reads {
            Text("\(FormatUtils.viewCount(views)) reads")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Divider()
    }
}

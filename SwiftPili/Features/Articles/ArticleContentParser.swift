import Foundation

struct ArticlePicture: Sendable, Hashable {
    let url: URL
    let aspectRatio: Double?

    init?(source: String?, width: Double? = nil, height: Double? = nil) {
        guard let coordinates = source?.trimmingCharacters(in: .whitespacesAndNewlines),
              var url = URLComponents(string: coordinates.httpsURL), url.scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        // Only strip recognized Bilibili raster transforms. Leave queries,
        // signed paths and unrelated hosts byte-for-byte as URLs.
        if Self.isBiliImageHost(host), url.percentEncodedQuery == nil,
           let suffix = url.percentEncodedPath.range(of: Self.transformPattern, options: .regularExpression),
           let separator = url.percentEncodedPath[suffix].firstIndex(of: "@") {
            url.percentEncodedPath = String(url.percentEncodedPath[..<separator])
        }
        guard let original = url.url else { return nil }
        self.url = original
        if let width, let height, width.isFinite, height.isFinite, width > 0, height > 0,
           (0.001...1000).contains(width / height) {
            aspectRatio = width / height
        } else {
            aspectRatio = nil
        }
    }

    private static let transformPattern = #"(?i)\.(?:jpe?g|png|gif|webp|avif)@"#
        + #"(?:\d+[a-z](?:_\d+[a-z])*(?:\.(?:webp|avif|png|jpe?g))?|\.(?:webp|avif|png|jpe?g))$"#

    private static func isBiliImageHost(_ host: String) -> Bool {
        host == "hdslb.com" || host.hasSuffix(".hdslb.com")
            || host == "biliimg.com" || host.hasSuffix(".biliimg.com")
    }

    func displayURL(pixelSize: CGSize) -> URL {
        guard url.query == nil, !url.path.contains("@"),
              let host = url.host, Self.isBiliImageHost(host.lowercased()) else { return url }
        return URL(string: url.absoluteString.biliResized(toPixel: pixelSize)) ?? url
    }
}

enum ArticleBlock: Sendable, Hashable {
    case heading(AttributedString)
    case paragraph(AttributedString)
    case quote(AttributedString)
    case listItem(AttributedString)
    case caption(AttributedString)
    case image(ArticlePicture)
}

struct IndexedArticleBlock: Identifiable, Sendable, Equatable {
    let id: String
    let block: ArticleBlock
    let imageIndex: Int?
}

struct ParsedArticleContent: Sendable {
    let blocks: [ArticleBlock]
    let indexedBlocks: [IndexedArticleBlock]
    let imageURLs: [URL]
}

struct ParsedArticle: Sendable {
    var content: ParsedArticleContent
    var title: String?
    var banner: ArticlePicture?
    var author: DetailAuthor?
    var mid: Int?
}

/// Reads just the article subtree. Opus state supplies identity and media
/// metadata, while the rendered markup provides the authoritative reading order.
enum ArticleContentParser {
    private static let tags = try? NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<(/?)([a-zA-Z][a-zA-Z0-9:-]*)\b((?:"[^"]*"|'[^']*'|[^'">])*)>"#
    )
    private static let attributes = try? NSRegularExpression(
        pattern: #"([^\s/=>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
    )
    private static let ignoredTags: Set<String> = ["script", "style", "svg", "template", "noscript"]
    private static let containers: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "figcaption", "figure", "div"
    ]

    private static let anchorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "<a\\b[^>]*?\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')[^>]*>(.*?)</a>",
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let lineBreakRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "<br[^>]*>",
        options: .caseInsensitive
    )
    private static let htmlTagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "<[^>]+>"
    )

    static func parse(_ page: ArticleAPI.ReadPage, cvid: Int) -> ParsedArticle {
        let parts = page.url.path.split(separator: "/")
        if parts.first == "opus", parts.count == 2 {
            guard let detail = OpusArticleState.decode(from: page.html),
                  detail.basic.rid == String(cvid), detail.id == parts[1] else { return ParsedArticle(content: indexedContent([])) }
            let blocks = parseBody(page.html, isOpus: true, pictures: detail.bodyPictures)
            return ParsedArticle(
                content: indexedContent(blocks), title: detail.title, banner: detail.banner,
                author: detail.author, mid: detail.basic.uid.flatMap(Int.init)
            )
        }
        guard parts == ["read", Substring("cv\(cvid)")]
            || parts == ["read", "mobile", Substring(String(cvid))] else { return ParsedArticle(content: indexedContent([])) }
        return ParsedArticle(content: parseIndexed(pageHTML: page.html))
    }

    static func parseIndexed(pageHTML: String) -> ParsedArticleContent {
        return indexedContent(parseBody(pageHTML, isOpus: false, pictures: [:]))
    }

    private static func indexedContent(_ blocks: [ArticleBlock]) -> ParsedArticleContent {
        let (indexed, imageURLs) = indexBlocksWithImages(blocks)
        return ParsedArticleContent(blocks: blocks, indexedBlocks: indexed, imageURLs: imageURLs)
    }

    static func indexBlocks(_ blocks: [ArticleBlock]) -> [IndexedArticleBlock] {
        indexBlocksWithImages(blocks).indexed
    }

    static func indexBlocksWithImages(
        _ blocks: [ArticleBlock]
    ) -> (indexed: [IndexedArticleBlock], imageURLs: [URL]) {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(blocks.count)
        var indexed: [IndexedArticleBlock] = []
        indexed.reserveCapacity(blocks.count)
        var imageURLs: [URL] = []

        for block in blocks {
            let imageIndex: Int?
            let baseID: String
            switch block {
            case .heading(let text):
                imageIndex = nil
                baseID = "h:\(stableHash(text))"
            case .paragraph(let text):
                imageIndex = nil
                baseID = "p:\(stableHash(text))"
            case .quote(let text):
                imageIndex = nil
                baseID = "q:\(stableHash(text))"
            case .listItem(let text):
                imageIndex = nil
                baseID = "li:\(stableHash(text))"
            case .caption(let text):
                imageIndex = nil
                baseID = "cap:\(stableHash(text))"
            case .image(let picture):
                imageIndex = imageURLs.count
                imageURLs.append(picture.url)
                baseID = "img:\(picture.url.absoluteString)"
            }
            let occurrence = counts[baseID, default: 0]
            counts[baseID] = occurrence + 1
            indexed.append(IndexedArticleBlock(
                id: "\(baseID)#\(occurrence)",
                block: block,
                imageIndex: imageIndex
            ))
        }
        return (indexed, imageURLs)
    }

    private static func stableHash(_ text: AttributedString) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for character in text.characters {
            for byte in character.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x100000001b3
            }
        }
        return hash
    }

    private static func bodyRange(_ page: String, isOpus: Bool) -> NSRange? {
        guard let tags else { return nil }
        let text = page as NSString
        var root: String?
        var start = 0
        var range: NSRange?
        var depth = 0
        var ignored: String?
        tags.enumerateMatches(in: page, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard !Task.isCancelled else { stop.pointee = true; return }
            guard let match, match.range(at: 2).location != NSNotFound else { return }
            let tag = text.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            guard isBodyToken(tag, closing: closing, ignored: &ignored) else { return }
            if let root {
                guard tag == root else { return }
                depth += closing ? -1 : 1
                if depth == 0 {
                    range = NSRange(location: start, length: match.range.location - start)
                    stop.pointee = true
                }
            } else if !closing, tag == "div" || tag == "article" || tag == "section" {
                let fields = parseAttributes(text.substring(with: match.range(at: 3)))
                let isBody = isOpus ? hasClass("opus-module-content", in: fields)
                    : fields["id"] == "read-article-holder" || hasClass("article-holder", in: fields)
                if isBody {
                    root = tag
                    start = NSMaxRange(match.range)
                    depth = 1
                }
            }
        }
        return range
    }

    private static func isBodyToken(_ tag: String, closing: Bool, ignored: inout String?) -> Bool {
        if let ignoredTag = ignored {
            if closing, tag == ignoredTag { ignored = nil }
            return false
        }
        if !closing, ignoredTags.contains(tag) {
            ignored = tag
            return false
        }
        return true
    }

    private static func parseBody(_ page: String, isOpus: Bool, pictures: [URL: ArticlePicture]) -> [ArticleBlock] {
        guard let tags, let range = bodyRange(page, isOpus: isOpus) else { return [] }
        let text = page as NSString
        var reader = BodyReader()
        var offset = range.location
        tags.enumerateMatches(in: page, range: range) { match, _, stop in
            guard !Task.isCancelled else { stop.pointee = true; return }
            guard let match else { return }
            if reader.ignored == nil {
                reader.text += text.substring(with: NSRange(location: offset, length: match.range.location - offset))
            }
            offset = NSMaxRange(match.range)
            guard match.range(at: 2).location != NSNotFound else { return }
            let tag = text.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            guard isBodyToken(tag, closing: closing, ignored: &reader.ignored) else { return }
            if containers.contains(tag) {
                if closing {
                    reader.close(tag)
                } else {
                    reader.open(tag, fields: parseAttributes(text.substring(with: match.range(at: 3))))
                }
            } else if tag == "img", !closing {
                let fields = parseAttributes(text.substring(with: match.range(at: 3)))
                if let image = picture(fields) {
                    reader.append(pictures[image.url]?.aspectRatio != nil ? pictures[image.url] ?? image : image)
                }
            } else {
                reader.text += text.substring(with: match.range)
            }
        }
        if reader.ignored == nil {
            reader.text += text.substring(with: NSRange(location: offset, length: NSMaxRange(range) - offset))
        }
        reader.flush()
        return reader.blocks
    }

    private struct Container {
        let tag: String
        let caption: Bool
    }

    private struct BodyReader {
        var blocks: [ArticleBlock] = []
        var text = ""
        var ignored: String?
        var stack: [Container] = []

        mutating func open(_ tag: String, fields: [String: String]) {
            flush()
            stack.append(Container(tag: tag, caption: tag == "figcaption"
                || hasClass("opus-pic-view__desc", in: fields)))
        }

        mutating func append(_ picture: ArticlePicture) {
            flush()
            blocks.append(.image(picture))
        }

        mutating func close(_ tag: String) {
            guard let index = stack.lastIndex(where: { $0.tag == tag }) else { return }
            flush()
            stack.removeSubrange(index...)
        }

        mutating func flush() {
            let value = parseRichText(text)
            text = ""
            guard !value.characters.isEmpty else { return }
            if stack.contains(where: { $0.caption || $0.tag == "figure" }) {
                blocks.append(.caption(value))
            } else if stack.contains(where: { $0.tag == "li" }) {
                blocks.append(.listItem(value))
            } else if stack.contains(where: { $0.tag == "blockquote" }) {
                blocks.append(.quote(value))
            } else if stack.contains(where: { ["h1", "h2", "h3", "h4", "h5", "h6"].contains($0.tag) }) {
                blocks.append(.heading(value))
            } else {
                blocks.append(.paragraph(value))
            }
        }
    }

    private static func picture(_ fields: [String: String]) -> ArticlePicture? {
        for key in ["data-original", "data-original-src", "data-src", "src"] {
            if let picture = ArticlePicture(
                source: fields[key],
                width: fields["width"].flatMap(Double.init), height: fields["height"].flatMap(Double.init)
            ) { return picture }
        }
        return nil
    }

    private static func hasClass(_ name: String, in fields: [String: String]) -> Bool {
        fields["class"]?.split(whereSeparator: \.isWhitespace).contains(Substring(name)) == true
    }

    private static func parseAttributes(_ value: String) -> [String: String] {
        let text = value as NSString
        var fields: [String: String] = [:]
        attributes?.enumerateMatches(in: value, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match,
                  let index = (2...4).first(where: { match.range(at: $0).location != NSNotFound }) else { return }
            let key = text.substring(with: match.range(at: 1)).lowercased()
            fields[key] = HTMLEntityDecoder.decode(text.substring(with: match.range(at: index)))
        }
        return fields
    }

    static func parseRichText(_ html: String) -> AttributedString {
        guard let anchorRegex, html.range(of: "<a", options: .caseInsensitive) != nil else {
            let plain = cleanText(html)
            return plain.isEmpty ? AttributedString() : linkifiedPlainText(plain)
        }

        let nsHTML = html as NSString
        let matches = anchorRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else {
            let plain = cleanText(html)
            return plain.isEmpty ? AttributedString() : linkifiedPlainText(plain)
        }

        var result = AttributedString()
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let prefixHTML = nsHTML.substring(
                    with: NSRange(location: cursor, length: match.range.location - cursor)
                )
                let prefixText = cleanRawFragment(prefixHTML)
                if !prefixText.isEmpty {
                    result.append(linkifiedPlainText(prefixText))
                }
            }

            let rawHref: String
            if match.range(at: 1).location != NSNotFound {
                rawHref = nsHTML.substring(with: match.range(at: 1))
            } else if match.range(at: 2).location != NSNotFound {
                rawHref = nsHTML.substring(with: match.range(at: 2))
            } else {
                rawHref = ""
            }
            let innerHTML = nsHTML.substring(with: match.range(at: 3))
            let label = cleanRawFragment(innerHTML)
            if !label.isEmpty {
                var piece = AttributedString(label)
                if let url = normalizedHref(rawHref) {
                    piece.link = url
                }
                result.append(piece)
            }
            cursor = match.range.location + match.range.length
        }

        if cursor < nsHTML.length {
            let suffixHTML = nsHTML.substring(from: cursor)
            let suffixText = cleanRawFragment(suffixHTML)
            if !suffixText.isEmpty {
                result.append(linkifiedPlainText(suffixText))
            }
        }
        return trimmed(result)
    }

    private static func linkifiedPlainText(_ text: String) -> AttributedString {
        let links = UIKitDynamicRichTextBuilder.inlineLinks(in: text)
        guard !links.isEmpty else { return AttributedString(text) }
        let runs = EmoteText.linkRuns(text, links: links)
        var attributed = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            if let url = run.url {
                piece.link = url
            }
            attributed.append(piece)
        }
        return attributed
    }

    private static func normalizedHref(_ raw: String) -> URL? {
        var decoded = HTMLEntityDecoder.decode(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        if decoded.hasPrefix("//") {
            decoded = "https:" + decoded
        }
        let lower = decoded.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("bilibili://") else {
            return nil
        }
        return URL(string: decoded) ?? URL(string: decoded, encodingInvalidCharacters: true)
    }

    private static func trimmed(_ attributed: AttributedString) -> AttributedString {
        let chars = attributed.characters
        guard let start = chars.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return AttributedString()
        }
        var end = chars.endIndex
        while end > start {
            let prev = chars.index(before: end)
            if !chars[prev].isWhitespace && !chars[prev].isNewline {
                break
            }
            end = prev
        }
        return AttributedString(attributed[start..<end])
    }

    private static func cleanRawFragment(_ html: String) -> String {
        var working = html
        if working.contains("<") {
            if let lineBreakRegex, working.range(of: "<br", options: .caseInsensitive) != nil {
                working = lineBreakRegex.stringByReplacingMatches(
                    in: working,
                    range: NSRange(working.startIndex..., in: working),
                    withTemplate: "\n"
                )
            }
            if let htmlTagRegex {
                working = htmlTagRegex.stringByReplacingMatches(
                    in: working,
                    range: NSRange(working.startIndex..., in: working),
                    withTemplate: ""
                )
            }
        }
        return HTMLEntityDecoder.decode(working)
    }

    static func cleanText(_ html: String) -> String {
        cleanRawFragment(html).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

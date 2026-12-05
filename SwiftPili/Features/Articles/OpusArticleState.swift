import Foundation

/// Only the structured fields required to identify the document and render its
/// author/photography. Body HTML retains native reading order and styling roles.
enum OpusArticleState {
    private struct Envelope: Decodable { let detail: Detail }

    private enum DetailKeys: String, CodingKey {
        case id = "id_str"
        case basic, modules
    }

    private enum BasicKeys: String, CodingKey {
        case rid = "rid_str"
        case uid
    }

    private enum ModuleKeys: String, CodingKey {
        case title = "module_title"
        case top = "module_top"
        case author = "module_author"
        case content = "module_content"
    }

    private enum PictureKeys: String, CodingKey { case url, width, height }

    struct Detail: Decodable {
        let id: String
        let basic: Basic
        let modules: [Module]

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: DetailKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            basic = try fields.decode(Basic.self, forKey: .basic)
            modules = try fields.decode([Module].self, forKey: .modules)
        }

        var title: String? { modules.lazy.compactMap(\.title?.text).first }
        var banner: ArticlePicture? {
            modules.lazy.compactMap { module in
                module.top?.display?.album?.pics?.lazy.compactMap(\.picture).first
            }.first
        }
        var author: DetailAuthor? {
            guard let author = modules.lazy.compactMap(\.author).first, author.mid > 0,
                  basic.uid == String(author.mid) else { return nil }
            return DetailAuthor(mid: author.mid, name: author.name, avatarURL: author.face)
        }
        var bodyPictures: [URL: ArticlePicture] {
            var result: [URL: ArticlePicture] = [:]
            for module in modules {
                for paragraph in module.content?.paragraphs ?? [] {
                    paragraph.collectPictures(into: &result)
                }
            }
            return result
        }
    }

    struct Basic: Decodable {
        let rid: String
        let uid: String?

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: BasicKeys.self)
            rid = try fields.decode(String.self, forKey: .rid)
            uid = try? fields.decode(String.self, forKey: .uid)
        }
    }

    struct Module: Decodable {
        let title: Title?
        let top: Top?
        let author: Author?
        let content: Content?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: ModuleKeys.self)
            title = try? container.decode(Title.self, forKey: .title)
            top = try? container.decode(Top.self, forKey: .top)
            author = try? container.decode(Author.self, forKey: .author)
            content = try? container.decode(Content.self, forKey: .content)
        }
    }

    struct Title: Decodable { let text: String? }
    struct Top: Decodable { let display: Display? }
    struct Display: Decodable { let album: Album? }
    struct Album: Decodable { let pics: [Picture]? }
    struct Author: Decodable {
        let mid: Int
        let name: String
        let face: String?
    }
    struct Content: Decodable { let paragraphs: [Paragraph]? }
    struct Picture: Decodable {
        let picture: ArticlePicture?

        init(from decoder: any Decoder) throws {
            guard let fields = try? decoder.container(keyedBy: PictureKeys.self) else {
                picture = nil
                return
            }
            picture = ArticlePicture(
                source: try? fields.decode(String.self, forKey: .url),
                width: try? fields.decode(Double.self, forKey: .width),
                height: try? fields.decode(Double.self, forKey: .height)
            )
        }
    }
    struct List: Decodable { let children: [ListItem]? }
    struct ListItem: Decodable { let children: [Paragraph]? }

    struct Paragraph: Decodable {
        let pic: Album?
        let list: List?

        func collectPictures(into result: inout [URL: ArticlePicture]) {
            for value in pic?.pics ?? [] {
                guard let picture = value.picture else { continue }
                if result[picture.url]?.aspectRatio == nil { result[picture.url] = picture }
            }
            for item in list?.children ?? [] {
                for paragraph in item.children ?? [] { paragraph.collectPictures(into: &result) }
            }
        }
    }

    static func decode(from html: String) -> Detail? {
        guard let marker = html.range(of: "window.__INITIAL_STATE__="),
              let end = html.range(of: "</script>", range: marker.upperBound..<html.endIndex) else { return nil }
        guard let payload = assignedObject(in: html[marker.upperBound..<end.lowerBound]) else { return nil }
        return (try? JSONDecoder().decode(Envelope.self, from: Data(payload)))?.detail
    }

    /// Bilibili appends script housekeeping after the assignment. Braces in
    /// quoted JSON text do not end the object and the suffix is never executed.
    private static func assignedObject(in script: Substring) -> Substring.UTF8View.SubSequence? {
        let bytes = script.utf8
        guard let start = bytes.firstIndex(where: { ![9, 10, 13, 32].contains($0) }), bytes[start] == 0x7B else {
            return nil
        }
        var depth = 0
        var escaped = false
        var quoted = false
        var index = start
        while index < bytes.endIndex {
            switch bytes[index] {
            case _ where escaped: escaped = false
            case 0x5C where quoted: escaped = true
            case 0x22: quoted.toggle()
            case 0x7B where !quoted: depth += 1
            case 0x7D where !quoted:
                depth -= 1
                if depth == 0 { return bytes[start...index] }
            default: break
            }
            bytes.formIndex(after: &index)
        }
        return nil
    }
}

import CoreGraphics
import Foundation

struct SteinEdgeInfo: Decodable, Sendable, Equatable {
    let title: String?
    let edgeId: Int?
    let isLeaf: Int?
    let storyList: [StoryNode]?
    let edges: Edges?
    let hiddenVars: [HiddenVar]?

    var isLeafNode: Bool { isLeaf == 1 }

    init(
        title: String? = nil,
        edgeId: Int? = nil,
        isLeaf: Int? = nil,
        storyList: [StoryNode]? = nil,
        edges: Edges? = nil,
        hiddenVars: [HiddenVar]? = nil
    ) {
        self.title = title
        self.edgeId = edgeId
        self.isLeaf = isLeaf
        self.storyList = storyList
        self.edges = edges
        self.hiddenVars = hiddenVars
    }

    enum CodingKeys: String, CodingKey {
        case title
        case edgeId = "edge_id"
        case isLeaf = "is_leaf"
        case storyList = "story_list"
        case edges
        case hiddenVars = "hidden_vars"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
        edgeId = Self.decodeFlexibleInt(in: container, forKey: .edgeId)
        isLeaf = Self.decodeFlexibleInt(in: container, forKey: .isLeaf)
        storyList = (try? container.decodeIfPresent([StoryNode].self, forKey: .storyList)) ?? nil
        edges = (try? container.decodeIfPresent(Edges.self, forKey: .edges)) ?? nil
        hiddenVars = (try? container.decodeIfPresent([HiddenVar].self, forKey: .hiddenVars)) ?? nil
    }

    struct StoryNode: Decodable, Sendable, Equatable, Identifiable {
        let nodeId: Int
        let edgeId: Int?
        let title: String
        let cid: Int
        let startPos: Int?
        let cover: String?
        let isCurrent: Int?
        let cursor: Int?

        var id: String { "\(nodeId)-\(edgeId ?? 0)-\(cid)-\(cursor ?? 0)" }
        var resolvedEdgeId: Int { edgeId ?? nodeId }
        var isCurrentNode: Bool { isCurrent == 1 }

        init(
            nodeId: Int,
            edgeId: Int? = nil,
            title: String,
            cid: Int,
            startPos: Int? = nil,
            cover: String? = nil,
            isCurrent: Int? = nil,
            cursor: Int? = nil
        ) {
            self.nodeId = nodeId
            self.edgeId = edgeId
            self.title = title
            self.cid = cid
            self.startPos = startPos
            self.cover = cover
            self.isCurrent = isCurrent
            self.cursor = cursor
        }

        enum CodingKeys: String, CodingKey {
            case nodeId = "node_id"
            case edgeId = "edge_id"
            case title
            case cid
            case startPos = "start_pos"
            case cover
            case isCurrent = "is_current"
            case cursor
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            nodeId = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .nodeId) ?? 0
            edgeId = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .edgeId)
            title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
            cid = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .cid) ?? 0
            startPos = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .startPos)
            cover = (try? container.decodeIfPresent(String.self, forKey: .cover)) ?? nil
            isCurrent = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .isCurrent)
            cursor = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .cursor)
        }
    }

    struct Edges: Decodable, Sendable, Equatable {
        let dimension: Dimension?
        let questions: [Question]?

        init(dimension: Dimension? = nil, questions: [Question]? = nil) {
            self.dimension = dimension
            self.questions = questions
        }

        enum CodingKeys: String, CodingKey {
            case dimension
            case questions
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            dimension = (try? container.decodeIfPresent(Dimension.self, forKey: .dimension)) ?? nil
            questions = (try? container.decodeIfPresent([Question].self, forKey: .questions)) ?? nil
        }
    }

    struct Dimension: Decodable, Sendable, Equatable {
        let width: Int?
        let height: Int?
        let rotate: Int?
        let sar: String?

        init(width: Int? = nil, height: Int? = nil, rotate: Int? = nil, sar: String? = nil) {
            self.width = width
            self.height = height
            self.rotate = rotate
            self.sar = sar
        }

        var isPortrait: Bool? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return rotate == 1 ? width > height : height > width
        }

        var effectiveAspectRatio: CGFloat? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            let effectiveWidth = rotate == 1 ? height : width
            let effectiveHeight = rotate == 1 ? width : height
            guard effectiveWidth > 0, effectiveHeight > 0 else { return nil }
            let ratio = CGFloat(effectiveWidth) / CGFloat(effectiveHeight)
            guard ratio.isFinite, ratio >= 0.15, ratio <= 5.0 else { return nil }
            return ratio
        }
    }

    struct Question: Decodable, Sendable, Equatable, Identifiable {
        let id: Int
        let type: Int
        let startTimeR: Int?
        let duration: Int?
        let pauseVideo: Int?
        let title: String?
        let choices: [Choice]?

        var pausesVideoAtEnd: Bool { pauseVideo == 1 }

        var durationSeconds: TimeInterval {
            guard let duration, duration > 0 else { return 0 }
            return TimeInterval(duration) / 1000.0
        }

        init(
            id: Int,
            type: Int = 1,
            startTimeR: Int? = nil,
            duration: Int? = nil,
            pauseVideo: Int? = nil,
            title: String? = nil,
            choices: [Choice]? = nil
        ) {
            self.id = id
            self.type = type
            self.startTimeR = startTimeR
            self.duration = duration
            self.pauseVideo = pauseVideo
            self.title = title
            self.choices = choices
        }

        enum CodingKeys: String, CodingKey {
            case id
            case type
            case startTimeR = "start_time_r"
            case duration
            case pauseVideo = "pause_video"
            case title
            case choices
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .id) ?? 0
            type = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .type) ?? 1
            startTimeR = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .startTimeR)
            duration = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .duration)
            pauseVideo = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .pauseVideo)
            title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
            choices = (try? container.decodeIfPresent([Choice].self, forKey: .choices)) ?? nil
        }
    }

    struct Choice: Decodable, Sendable, Equatable, Identifiable {
        let id: Int
        let cid: Int
        let option: String
        let condition: String?
        let nativeAction: String?
        let platformAction: String?
        let x: Int?
        let y: Int?
        let textAlign: Int?
        let isDefault: Int?
        let isHidden: Int?

        var isDefaultChoice: Bool { isDefault == 1 }
        var isHiddenChoice: Bool { isHidden == 1 }

        init(
            id: Int,
            cid: Int,
            option: String,
            condition: String? = nil,
            nativeAction: String? = nil,
            platformAction: String? = nil,
            x: Int? = nil,
            y: Int? = nil,
            textAlign: Int? = nil,
            isDefault: Int? = nil,
            isHidden: Int? = nil
        ) {
            self.id = id
            self.cid = cid
            self.option = option
            self.condition = condition
            self.nativeAction = nativeAction
            self.platformAction = platformAction
            self.x = x
            self.y = y
            self.textAlign = textAlign
            self.isDefault = isDefault
            self.isHidden = isHidden
        }

        enum CodingKeys: String, CodingKey {
            case id
            case cid
            case option
            case condition
            case nativeAction = "native_action"
            case platformAction = "platform_action"
            case x
            case y
            case textAlign = "text_align"
            case isDefault = "is_default"
            case isHidden = "is_hidden"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .id) ?? 0
            cid = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .cid) ?? 0
            option = (try? container.decodeIfPresent(String.self, forKey: .option)) ?? ""
            condition = (try? container.decodeIfPresent(String.self, forKey: .condition)) ?? nil
            nativeAction = (try? container.decodeIfPresent(String.self, forKey: .nativeAction)) ?? nil
            platformAction = (try? container.decodeIfPresent(String.self, forKey: .platformAction)) ?? nil
            x = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .x)
            y = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .y)
            textAlign = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .textAlign)
            isDefault = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .isDefault)
            isHidden = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .isHidden)
        }
    }

    struct HiddenVar: Decodable, Sendable, Equatable {
        let value: Double
        let id: String?
        let idV2: String?
        let type: Int?
        let isShow: Int?
        let name: String?
        let skipOverwrite: Int?

        var isRandom: Bool { type == 2 }
        var shouldSkipOverwrite: Bool { skipOverwrite == 1 }
        var isVisibleVariable: Bool { isShow == 1 }

        init(
            value: Double,
            id: String? = nil,
            idV2: String? = nil,
            type: Int? = 1,
            isShow: Int? = nil,
            name: String? = nil,
            skipOverwrite: Int? = nil
        ) {
            self.value = value
            self.id = id
            self.idV2 = idV2
            self.type = type
            self.isShow = isShow
            self.name = name
            self.skipOverwrite = skipOverwrite
        }

        enum CodingKeys: String, CodingKey {
            case value
            case id
            case idV2 = "id_v2"
            case type
            case isShow = "is_show"
            case name
            case skipOverwrite = "skip_overwrite"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let dbl = try? container.decode(Double.self, forKey: .value) {
                value = dbl
            } else if let intVal = try? container.decode(Int.self, forKey: .value) {
                value = Double(intVal)
            } else if let str = try? container.decode(String.self, forKey: .value),
                      let parsed = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                value = parsed
            } else {
                value = 0
            }
            id = SteinEdgeInfo.decodeFlexibleString(in: container, forKey: .id)
            idV2 = SteinEdgeInfo.decodeFlexibleString(in: container, forKey: .idV2)
            type = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .type)
            isShow = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .isShow)
            name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
            skipOverwrite = SteinEdgeInfo.decodeFlexibleInt(in: container, forKey: .skipOverwrite)
        }
    }

    fileprivate static func decodeFlexibleInt<Key: CodingKey>(
        in container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> Int? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return Int(value.rounded())
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: key),
           let parsed = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return nil
    }

    fileprivate static func decodeFlexibleString<Key: CodingKey>(
        in container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> String? {
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        return nil
    }
}

extension VideoAPI {
    static func getSteinEdgeInfo(
        aid: Int,
        bvid: String,
        graphVersion: Int,
        edgeId: Int?,
        portal: Int = 0
    ) async throws(BiliError) -> SteinEdgeInfo {
        var params: [String: String] = [
            "graph_version": String(graphVersion),
            "portal": String(portal),
            "screen": "0",
            "platform": "pc",
        ]
        if aid > 0 {
            params["aid"] = String(aid)
        }
        let trimmedBvid = bvid.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBvid.isEmpty {
            params["bvid"] = trimmedBvid
        }
        if let edgeId, edgeId > 0 {
            params["edge_id"] = String(edgeId)
        }
        return try await BiliAPIClient.shared.request(
            BiliEndpoint(
                path: "/x/stein/edgeinfo_v2",
                params: params,
                signType: .wbi
            ),
            type: SteinEdgeInfo.self
        )
    }
}

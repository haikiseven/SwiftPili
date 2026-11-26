import Foundation
import Observation

// MARK: - Stein Variable & Expression Engine

struct SteinVariableEngine: Sendable, Equatable {
    private(set) var values: [String: Double] = [:]
    private var aliasGroups: [String: Set<String>] = [:]

    init(values: [String: Double] = [:]) {
        self.values = values
    }

    static func normalizedKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    mutating func reset() {
        values.removeAll()
        aliasGroups.removeAll()
    }

    func value(for key: String) -> Double? {
        let normalized = Self.normalizedKey(key)
        if let direct = values[normalized] {
            return direct
        }
        if let aliases = aliasGroups[normalized] {
            for alias in aliases {
                if let existing = values[alias] {
                    return existing
                }
            }
        }
        return nil
    }

    mutating func setValue(_ newValue: Double, for key: String) {
        let normalized = Self.normalizedKey(key)
        guard !normalized.isEmpty else { return }
        values[normalized] = newValue
        if let aliases = aliasGroups[normalized] {
            for alias in aliases {
                values[alias] = newValue
            }
        }
    }

    mutating func applyHiddenVars(
        _ hiddenVars: [SteinEdgeInfo.HiddenVar],
        isInitialSeed: Bool,
        randomRoll: () -> Int = { Int.random(in: 0...99) }
    ) {
        for item in hiddenVars {
            let keys = [item.id, item.idV2]
                .compactMap { $0.map(Self.normalizedKey) }
                .filter { !$0.isEmpty }
            guard !keys.isEmpty else { continue }

            var mergedGroup = Set(keys)
            for key in keys {
                if let existing = aliasGroups[key] {
                    mergedGroup.formUnion(existing)
                }
            }
            for key in mergedGroup {
                aliasGroups[key] = mergedGroup
            }

            let hasExisting = mergedGroup.contains { values[$0] != nil }
            if item.shouldSkipOverwrite && hasExisting {
                continue
            }

            if item.isRandom {
                let rolled = Double(min(max(randomRoll(), 0), 99))
                for key in mergedGroup {
                    values[key] = rolled
                }
                continue
            }

            if isInitialSeed || !hasExisting {
                for key in mergedGroup {
                    values[key] = item.value
                }
            }
        }
    }

    func evaluateCondition(_ condition: String?) -> Bool {
        guard let raw = condition?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return true
        }
        var parser = Parser(tokens: Tokenizer.tokenize(raw), engine: self)
        guard let result = parser.parseLogicalOr() else {
            return true
        }
        return result != 0
    }

    func evaluateNumericExpression(_ expression: String) -> Double? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var parser = Parser(tokens: Tokenizer.tokenize(trimmed), engine: self)
        return parser.parseLogicalOr()
    }

    mutating func applyAction(_ action: String?) {
        guard let raw = action?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return
        }
        let statements = raw.split(whereSeparator: { $0 == ";" || $0 == "\n" })
        for statementSlice in statements {
            let statement = statementSlice.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !statement.isEmpty else { continue }
            applySingleAssignment(statement)
        }
    }

    private mutating func applySingleAssignment(_ statement: String) {
        enum AssignOp { case set, addAssign, subAssign }
        let op: AssignOp
        let lhs: String
        let rhs: String

        if let range = statement.range(of: "+=") {
            op = .addAssign
            lhs = String(statement[..<range.lowerBound])
            rhs = String(statement[range.upperBound...])
        } else if let range = statement.range(of: "-=") {
            op = .subAssign
            lhs = String(statement[..<range.lowerBound])
            rhs = String(statement[range.upperBound...])
        } else if let eqIndex = findSingleEqualsIndex(in: statement) {
            op = .set
            lhs = String(statement[..<eqIndex])
            rhs = String(statement[statement.index(after: eqIndex)...])
        } else {
            return
        }

        let key = Self.normalizedKey(lhs)
        guard !key.isEmpty, let evaluated = evaluateNumericExpression(rhs) else { return }
        switch op {
        case .set:
            setValue(evaluated, for: key)
        case .addAssign:
            setValue((value(for: key) ?? 0) + evaluated, for: key)
        case .subAssign:
            setValue((value(for: key) ?? 0) - evaluated, for: key)
        }
    }

    private func findSingleEqualsIndex(in text: String) -> String.Index? {
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "=" {
                let prevIsOp = idx > text.startIndex && ["=", "!", "<", ">"].contains(text[text.index(before: idx)])
                let nextIdx = text.index(after: idx)
                let nextIsEq = nextIdx < text.endIndex && text[nextIdx] == "="
                if !prevIsOp && !nextIsEq {
                    return idx
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    // MARK: - Tokenizer & Recursive Descent Parser

    private enum Token: Equatable {
        case number(Double)
        case variable(String)
        case or
        case and
        case eq
        case neq
        case gte
        case lte
        case gt
        case lt
        case plus
        case minus
        case star
        case slash
        case bang
        case lparen
        case rparen
    }

    private enum Tokenizer {
        static func tokenize(_ input: String) -> [Token] {
            var tokens: [Token] = []
            let chars = Array(input)
            var index = 0

            while index < chars.count {
                let ch = chars[index]
                if ch.isWhitespace {
                    index += 1
                    continue
                }
                if ch == "$" {
                    index += 1
                    let start = index
                    while index < chars.count, isIdentChar(chars[index]) {
                        index += 1
                    }
                    if index > start {
                        tokens.append(.variable(String(chars[start..<index])))
                    }
                    continue
                }
                if ch.isNumber || (ch == "." && index + 1 < chars.count && chars[index + 1].isNumber) {
                    let start = index
                    var sawDot = ch == "."
                    index += 1
                    while index < chars.count {
                        let next = chars[index]
                        if next.isNumber {
                            index += 1
                        } else if next == ".", !sawDot {
                            sawDot = true
                            index += 1
                        } else {
                            break
                        }
                    }
                    if let number = Double(String(chars[start..<index])) {
                        tokens.append(.number(number))
                    }
                    continue
                }
                if ch.isLetter || ch == "_" {
                    let start = index
                    index += 1
                    while index < chars.count, isIdentChar(chars[index]) {
                        index += 1
                    }
                    let word = String(chars[start..<index])
                    switch word.lowercased() {
                    case "true":
                        tokens.append(.number(1))
                    case "false":
                        tokens.append(.number(0))
                    case "and":
                        tokens.append(.and)
                    case "or":
                        tokens.append(.or)
                    default:
                        tokens.append(.variable(word))
                    }
                    continue
                }
                let next: Character? = (index + 1 < chars.count) ? chars[index + 1] : nil
                switch (ch, next) {
                case ("|", "|"):
                    tokens.append(.or); index += 2
                case ("&", "&"):
                    tokens.append(.and); index += 2
                case ("=", "="):
                    tokens.append(.eq); index += 2
                case ("!", "="):
                    tokens.append(.neq); index += 2
                case (">", "="):
                    tokens.append(.gte); index += 2
                case ("<", "="):
                    tokens.append(.lte); index += 2
                default:
                    switch ch {
                    case ">": tokens.append(.gt)
                    case "<": tokens.append(.lt)
                    case "+": tokens.append(.plus)
                    case "-": tokens.append(.minus)
                    case "*": tokens.append(.star)
                    case "/": tokens.append(.slash)
                    case "!": tokens.append(.bang)
                    case "(": tokens.append(.lparen)
                    case ")": tokens.append(.rparen)
                    default: break
                    }
                    index += 1
                }
            }
            return tokens
        }

        private static func isIdentChar(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == "_"
        }
    }

    private struct Parser {
        let tokens: [Token]
        let engine: SteinVariableEngine
        var index: Int = 0

        private var current: Token? {
            index < tokens.count ? tokens[index] : nil
        }

        private mutating func advance() {
            if index < tokens.count {
                index += 1
            }
        }

        mutating func parseLogicalOr() -> Double? {
            guard var left = parseLogicalAnd() else { return nil }
            while current == .or {
                advance()
                guard let right = parseLogicalAnd() else { return nil }
                left = (left != 0 || right != 0) ? 1 : 0
            }
            return left
        }

        private mutating func parseLogicalAnd() -> Double? {
            guard var left = parseEquality() else { return nil }
            while current == .and {
                advance()
                guard let right = parseEquality() else { return nil }
                left = (left != 0 && right != 0) ? 1 : 0
            }
            return left
        }

        private mutating func parseEquality() -> Double? {
            guard var left = parseComparison() else { return nil }
            while let tok = current, tok == .eq || tok == .neq {
                advance()
                guard let right = parseComparison() else { return nil }
                if tok == .eq {
                    left = abs(left - right) < 1e-9 ? 1 : 0
                } else {
                    left = abs(left - right) >= 1e-9 ? 1 : 0
                }
            }
            return left
        }

        private mutating func parseComparison() -> Double? {
            guard var left = parseAdditive() else { return nil }
            while let tok = current, tok == .gt || tok == .gte || tok == .lt || tok == .lte {
                advance()
                guard let right = parseAdditive() else { return nil }
                switch tok {
                case .gt: left = left > right ? 1 : 0
                case .gte: left = left >= right - 1e-9 ? 1 : 0
                case .lt: left = left < right ? 1 : 0
                case .lte: left = left <= right + 1e-9 ? 1 : 0
                default: break
                }
            }
            return left
        }

        private mutating func parseAdditive() -> Double? {
            guard var left = parseMultiplicative() else { return nil }
            while let tok = current, tok == .plus || tok == .minus {
                advance()
                guard let right = parseMultiplicative() else { return nil }
                left = tok == .plus ? (left + right) : (left - right)
            }
            return left
        }

        private mutating func parseMultiplicative() -> Double? {
            guard var left = parseUnary() else { return nil }
            while let tok = current, tok == .star || tok == .slash {
                advance()
                guard let right = parseUnary() else { return nil }
                if tok == .star {
                    left *= right
                } else {
                    left = abs(right) < 1e-12 ? 0 : (left / right)
                }
            }
            return left
        }

        private mutating func parseUnary() -> Double? {
            guard let tok = current else { return nil }
            switch tok {
            case .minus:
                advance()
                return parseUnary().map { -$0 }
            case .plus:
                advance()
                return parseUnary()
            case .bang:
                advance()
                return parseUnary().map { $0 == 0 ? 1 : 0 }
            default:
                return parsePrimary()
            }
        }

        private mutating func parsePrimary() -> Double? {
            guard let tok = current else { return nil }
            switch tok {
            case .number(let val):
                advance()
                return val
            case .variable(let name):
                advance()
                return engine.value(for: name) ?? 0
            case .lparen:
                advance()
                let inner = parseLogicalOr()
                if current == .rparen {
                    advance()
                }
                return inner
            default:
                return nil
            }
        }
    }
}

// MARK: - Interactive Video Controller

@MainActor
@Observable
final class InteractiveVideoController {
    typealias EdgeFetcher = @Sendable (Int, String, Int, Int?, Int) async throws -> SteinEdgeInfo
    typealias BranchSwitchHandler = @MainActor (Int, Int) async -> Void

    struct VisibleVariable: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let value: Double

        var formattedValue: String {
            if abs(value - value.rounded()) < 1e-6 {
                return String(Int(value.rounded()))
            }
            return String(format: "%.1f", value)
        }
    }

    struct VisibleVariableSpec: Equatable, Sendable {
        let key: String
        let name: String
    }

    struct VariableSnapshot: Equatable, Sendable {
        let engine: SteinVariableEngine
        let visibleSpecs: [VisibleVariableSpec]
    }

    static let shared = InteractiveVideoController()

    private(set) var sessionAid: Int?
    private(set) var sessionBvid: String = ""
    private(set) var graphVersion: Int?
    private(set) var sessionOwnerLease: PlayerOwnerLease?
    private(set) var currentCid: Int?
    private(set) var currentEdgeId: Int?
    private(set) var currentEdge: SteinEdgeInfo?
    private(set) var storyList: [SteinEdgeInfo.StoryNode] = []
    private(set) var isLeaf: Bool = false

    private(set) var activeQuestion: SteinEdgeInfo.Question?
    private(set) var visibleChoices: [SteinEdgeInfo.Choice] = []
    private(set) var visibleVariables: [VisibleVariable] = []
    private(set) var countdownProgress: Double = 0
    private(set) var countdownRemainingSeconds: Double = 0
    private(set) var isCountdownActive: Bool = false
    private(set) var isCountdownPaused: Bool = false
    private(set) var isAwaitingEndChoice: Bool = false
    private(set) var isSwitchingBranch: Bool = false
    private(set) var isLoadingEdge: Bool = false

    @ObservationIgnored var variableEngine = SteinVariableEngine()
    @ObservationIgnored private var visibleVariableSpecs: [VisibleVariableSpec] = []
    @ObservationIgnored private var nodeVariableSnapshots: [String: VariableSnapshot] = [:]
    @ObservationIgnored private var pendingFallbackEdgeId: (cid: Int, edgeId: Int)?
    @ObservationIgnored private var randomRoller: () -> Int
    @ObservationIgnored private let edgeFetcher: EdgeFetcher
    @ObservationIgnored private var branchSwitchRegistration: (aid: Int, ownerLease: PlayerOwnerLease?, handler: BranchSwitchHandler)?
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTotalSeconds: TimeInterval = 0
    @ObservationIgnored private var lastActivatedQuestionId: Int?
    @ObservationIgnored private var activeTriggerTime: TimeInterval?
    @ObservationIgnored private var lastKnownIsPlaying: Bool = true
    @ObservationIgnored private var lastKnownDuration: TimeInterval = 0

    init(
        edgeFetcher: @escaping EdgeFetcher = { aid, bvid, graphVersion, edgeId, portal in
            try await VideoAPI.getSteinEdgeInfo(
                aid: aid,
                bvid: bvid,
                graphVersion: graphVersion,
                edgeId: edgeId,
                portal: portal
            )
        },
        randomRoller: @escaping () -> Int = { Int.random(in: 0...99) }
    ) {
        self.edgeFetcher = edgeFetcher
        self.randomRoller = randomRoller
    }

    // MARK: - Session Scope & Queries

    func isActive(for ownerLease: PlayerOwnerLease?, aid: Int?) -> Bool {
        guard let sessionAid, let aid, sessionAid == aid, graphVersion != nil else {
            return false
        }
        if let sessionOwnerLease, let ownerLease {
            return sessionOwnerLease == ownerLease
        }
        return true
    }

    func shouldShowChoices(for ownerLease: PlayerOwnerLease?, aid: Int?) -> Bool {
        isActive(for: ownerLease, aid: aid)
            && activeQuestion != nil
            && !visibleChoices.isEmpty
            && !isSwitchingBranch
    }

    func isHoldingEndFrame(for ownerLease: PlayerOwnerLease?, aid: Int?) -> Bool {
        isActive(for: ownerLease, aid: aid) && (isAwaitingEndChoice || isSwitchingBranch)
    }

    func holdsPlaybackEnd(for ownerLease: PlayerOwnerLease?, aid: Int?) -> Bool {
        guard isActive(for: ownerLease, aid: aid) else { return false }
        if isSwitchingBranch { return true }
        guard !isLeaf else { return false }
        if !visibleChoices.isEmpty { return true }
        return !resolvedVisibleChoicesForCurrentEdge().isEmpty
    }

    // MARK: - Branch Handler Registration

    func registerBranchSwitchHandler(
        aid: Int,
        ownerLease: PlayerOwnerLease?,
        handler: @escaping BranchSwitchHandler
    ) {
        branchSwitchRegistration = (aid: aid, ownerLease: ownerLease, handler: handler)
    }

    func clearBranchSwitchHandler(matching ownerLease: PlayerOwnerLease) {
        guard branchSwitchRegistration?.ownerLease == ownerLease else { return }
        branchSwitchRegistration = nil
    }

    // MARK: - Session Bootstrap & Reset

    func noteBranchPlaybackTarget(edgeId: Int, cid: Int) {
        guard edgeId > 0, cid > 0 else { return }
        pendingFallbackEdgeId = (cid: cid, edgeId: edgeId)
    }

    func bootstrap(
        aid: Int,
        bvid: String,
        cid: Int,
        graphVersion: Int,
        historyNode: PlayerV2Info.InteractionInfo.HistoryNode?,
        ownerLease: PlayerOwnerLease?
    ) {
        let sameSession = sessionAid == aid
            && self.graphVersion == graphVersion
            && sessionOwnerLease == ownerLease

        let fallbackEdgeForCid: Int? = if let pending = pendingFallbackEdgeId, pending.cid == cid {
            pending.edgeId
        } else {
            nil
        }

        if sameSession {
            if !bvid.isEmpty {
                sessionBvid = bvid
            }
            if fallbackEdgeForCid == nil, currentCid == cid, currentEdge != nil {
                return
            }
            currentCid = cid
            if fallbackEdgeForCid == nil,
               let currentEdge, currentEdge.edgeId != nil,
               storyList.first(where: { $0.isCurrentNode })?.cid == cid {
                return
            }
        } else {
            resetStateOnly()
            sessionGeneration &+= 1
            sessionAid = aid
            sessionBvid = bvid
            self.graphVersion = graphVersion
            sessionOwnerLease = ownerLease
            currentCid = cid
        }

        if fallbackEdgeForCid != nil {
            pendingFallbackEdgeId = nil
        }

        let initialEdgeId: Int? = if let fallbackEdgeForCid, fallbackEdgeForCid > 0 {
            fallbackEdgeForCid
        } else if let historyNode, let nodeId = historyNode.nodeId, nodeId > 0,
                  (!sameSession || historyNode.cid == nil || historyNode.cid == cid) {
            nodeId
        } else {
            nil
        }

        let expectedGeneration = sessionGeneration
        fetchTask?.cancel()
        isLoadingEdge = true
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let edge = try await self.edgeFetcher(aid, bvid, graphVersion, initialEdgeId, 0)
                guard !Task.isCancelled, self.sessionGeneration == expectedGeneration else { return }
                self.isLoadingEdge = false
                let resolvedCid = cid > 0
                    ? cid
                    : (historyNode?.cid ?? edge.storyList?.first(where: \.isCurrentNode)?.cid ?? cid)
                self.applyLoadedEdge(edge, cid: resolvedCid, isInitialSeed: !sameSession)
            } catch {
                guard !Task.isCancelled, self.sessionGeneration == expectedGeneration else { return }
                self.isLoadingEdge = false
                PlayerLog.log("[Stein] edgeinfo bootstrap failed aid=\(aid) cid=\(cid): \(error)")
            }
        }
    }

    func clearIfDifferentSession(aid: Int, ownerLease: PlayerOwnerLease?) {
        guard let sessionAid else { return }
        if sessionAid != aid || sessionOwnerLease != ownerLease {
            reset()
        }
    }

    func reset() {
        sessionGeneration &+= 1
        resetStateOnly()
        sessionAid = nil
        sessionBvid = ""
        graphVersion = nil
        sessionOwnerLease = nil
        currentCid = nil
    }

    private func resetStateOnly() {
        fetchTask?.cancel()
        fetchTask = nil
        cancelCountdown()
        currentEdgeId = nil
        currentEdge = nil
        storyList = []
        isLeaf = false
        activeQuestion = nil
        visibleChoices = []
        visibleVariables = []
        visibleVariableSpecs = []
        nodeVariableSnapshots = [:]
        pendingFallbackEdgeId = nil
        isAwaitingEndChoice = false
        isSwitchingBranch = false
        isLoadingEdge = false
        lastActivatedQuestionId = nil
        activeTriggerTime = nil
        lastKnownIsPlaying = true
        lastKnownDuration = 0
        variableEngine.reset()
    }

    // MARK: - Edge Application (also callable directly in unit tests)

    func configureSessionForTesting(
        aid: Int,
        bvid: String = "BV1test",
        cid: Int,
        graphVersion: Int = 1,
        ownerLease: PlayerOwnerLease? = nil,
        edge: SteinEdgeInfo
    ) {
        resetStateOnly()
        sessionGeneration &+= 1
        sessionAid = aid
        sessionBvid = bvid
        self.graphVersion = graphVersion
        sessionOwnerLease = ownerLease
        currentCid = cid
        applyLoadedEdge(edge, cid: cid, isInitialSeed: true)
    }

    func applyLoadedEdge(
        _ edge: SteinEdgeInfo,
        cid: Int,
        isInitialSeed: Bool,
        preserveSwitchingState: Bool = false,
        restoredSnapshot: VariableSnapshot? = nil
    ) {
        cancelCountdown()
        currentCid = cid
        currentEdge = edge
        currentEdgeId = edge.edgeId
        isLeaf = edge.isLeafNode
        activeQuestion = nil
        visibleChoices = []
        isAwaitingEndChoice = false
        if !preserveSwitchingState {
            isSwitchingBranch = false
        }
        lastActivatedQuestionId = nil
        activeTriggerTime = nil
        lastKnownDuration = 0

        if let restoredSnapshot {
            variableEngine = restoredSnapshot.engine
            visibleVariableSpecs = restoredSnapshot.visibleSpecs
        } else if let hiddenVars = edge.hiddenVars, !hiddenVars.isEmpty {
            variableEngine.applyHiddenVars(
                hiddenVars,
                isInitialSeed: isInitialSeed,
                randomRoll: randomRoller
            )
            registerVisibleVars(from: hiddenVars)
        }
        refreshVisibleVariables()

        if let incomingStory = edge.storyList, !incomingStory.isEmpty {
            storyList = incomingStory
        } else {
            let fallbackNode = SteinEdgeInfo.StoryNode(
                nodeId: edge.edgeId ?? cid,
                edgeId: edge.edgeId,
                title: edge.title ?? String(localized: "Node"),
                cid: cid,
                isCurrent: 1,
                cursor: storyList.count
            )
            if !storyList.contains(where: { $0.resolvedEdgeId == fallbackNode.resolvedEdgeId && $0.cid == cid }) {
                storyList.append(fallbackNode)
            }
        }

        recordSnapshotForCurrentNode(edgeId: edge.edgeId, cid: cid)
    }

    private static func snapshotKey(edgeId: Int?, cid: Int) -> String {
        if let edgeId, edgeId > 0 {
            return "edge:\(edgeId)"
        }
        return "cid:\(cid)"
    }

    private func recordSnapshotForCurrentNode(edgeId: Int?, cid: Int) {
        let snapshot = VariableSnapshot(
            engine: variableEngine,
            visibleSpecs: visibleVariableSpecs
        )
        nodeVariableSnapshots[Self.snapshotKey(edgeId: edgeId, cid: cid)] = snapshot
        if cid > 0 {
            nodeVariableSnapshots["cid:\(cid)"] = snapshot
        }
        if let currentNode = storyList.first(where: \.isCurrentNode) {
            nodeVariableSnapshots[Self.snapshotKey(edgeId: currentNode.resolvedEdgeId, cid: currentNode.cid)] = snapshot
        }
    }

    func variableSnapshot(for node: SteinEdgeInfo.StoryNode) -> VariableSnapshot? {
        if let byEdge = nodeVariableSnapshots[Self.snapshotKey(edgeId: node.resolvedEdgeId, cid: node.cid)] {
            return byEdge
        }
        if node.cid > 0, let byCid = nodeVariableSnapshots["cid:\(node.cid)"] {
            return byCid
        }
        return nil
    }

    func isCurrentStoryNode(_ node: SteinEdgeInfo.StoryNode) -> Bool {
        if node.isCurrentNode {
            return true
        }
        if let currentEdgeId, node.resolvedEdgeId > 0, node.resolvedEdgeId == currentEdgeId {
            return true
        }
        if currentEdgeId == nil, let currentCid, node.cid > 0, node.cid == currentCid {
            return true
        }
        return false
    }

    private func registerVisibleVars(from hiddenVars: [SteinEdgeInfo.HiddenVar]) {
        for item in hiddenVars where item.isVisibleVariable {
            let rawKey = item.id ?? item.idV2 ?? ""
            let key = SteinVariableEngine.normalizedKey(rawKey)
            guard !key.isEmpty else { continue }
            let trimmedName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = trimmedName.isEmpty ? key : trimmedName
            if let existingIdx = visibleVariableSpecs.firstIndex(where: { $0.key == key }) {
                visibleVariableSpecs[existingIdx] = VisibleVariableSpec(key: key, name: displayName)
            } else {
                visibleVariableSpecs.append(VisibleVariableSpec(key: key, name: displayName))
            }
        }
    }

    private func refreshVisibleVariables() {
        visibleVariables = visibleVariableSpecs.compactMap { spec in
            guard let val = variableEngine.value(for: spec.key) else { return nil }
            return VisibleVariable(id: spec.key, name: spec.name, value: val)
        }
    }

    // MARK: - Choice Filtering & Timing

    func filteredChoices(for question: SteinEdgeInfo.Question) -> [SteinEdgeInfo.Choice] {
        (question.choices ?? []).filter { choice in
            !choice.isHiddenChoice && variableEngine.evaluateCondition(choice.condition)
        }
    }

    private func orderedQuestionsWithVisibleChoices(
        videoDuration: TimeInterval
    ) -> [(question: SteinEdgeInfo.Question, choices: [SteinEdgeInfo.Choice], trigger: TimeInterval?)] {
        guard let questions = currentEdge?.edges?.questions else { return [] }
        let entries: [(index: Int, question: SteinEdgeInfo.Question, choices: [SteinEdgeInfo.Choice], trigger: TimeInterval?)] = questions
            .enumerated()
            .compactMap { index, question in
                let choices = filteredChoices(for: question)
                guard !choices.isEmpty else { return nil }
                let trigger = Self.triggerTime(for: question, videoDuration: videoDuration)
                return (index: index, question: question, choices: choices, trigger: trigger)
            }
        return entries.sorted { lhs, rhs in
            let lTime = lhs.trigger ?? .greatestFiniteMagnitude
            let rTime = rhs.trigger ?? .greatestFiniteMagnitude
            if abs(lTime - rTime) > 1e-6 {
                return lTime < rTime
            }
            return lhs.index < rhs.index
        }.map { ($0.question, $0.choices, $0.trigger) }
    }

    private func primaryQuestionWithVisibleChoices() -> (SteinEdgeInfo.Question, [SteinEdgeInfo.Choice])? {
        guard let first = orderedQuestionsWithVisibleChoices(videoDuration: lastKnownDuration).first else {
            return nil
        }
        return (first.question, first.choices)
    }

    func resolvedVisibleChoicesForCurrentEdge() -> [SteinEdgeInfo.Choice] {
        primaryQuestionWithVisibleChoices()?.1 ?? []
    }

    func defaultChoice(from choices: [SteinEdgeInfo.Choice]) -> SteinEdgeInfo.Choice? {
        choices.first(where: \.isDefaultChoice) ?? choices.first
    }

    static func triggerTime(
        for question: SteinEdgeInfo.Question,
        videoDuration: TimeInterval
    ) -> TimeInterval? {
        if let startMs = question.startTimeR, startMs >= 0 {
            let startSec = TimeInterval(startMs) / 1000.0
            if videoDuration > 0 {
                return min(startSec, max(0, videoDuration - 0.25))
            }
            return startSec
        }
        guard videoDuration > 0 else { return nil }
        let qDur = question.durationSeconds
        if qDur > 0 {
            return max(0, videoDuration - qDur)
        }
        let endLeadMargin = min(1.5, videoDuration * 0.25)
        return max(0, videoDuration - endLeadMargin)
    }

    func setPlaybackRunning(_ isPlaying: Bool) {
        lastKnownIsPlaying = isPlaying
        guard activeQuestion != nil, isCountdownActive else { return }
        if !isPlaying && !isAwaitingEndChoice {
            pauseCountdownIfNeeded()
        } else if isPlaying && isCountdownPaused {
            resumeCountdownIfNeeded()
        }
    }

    func clearEndChoiceHoldForReplay() {
        cancelCountdown()
        isAwaitingEndChoice = false
        activeQuestion = nil
        visibleChoices = []
        activeTriggerTime = nil
    }

    func updatePlaybackProgress(
        mediaTime: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool
    ) {
        lastKnownIsPlaying = isPlaying
        if duration > 0 {
            lastKnownDuration = duration
        }
        guard sessionAid != nil, !isLeaf, !isSwitchingBranch else { return }

        let effectiveDuration = duration > 0 ? duration : lastKnownDuration
        if isAwaitingEndChoice, effectiveDuration > 0 {
            let endReleaseMargin = min(2.0, max(0.2, effectiveDuration * 0.25))
            if mediaTime < max(0, effectiveDuration - endReleaseMargin) {
                isAwaitingEndChoice = false
                dismissActiveQuestionForRewind()
                clearInteractiveHoldFreezeFrameIfSafe()
            }
        }

        if !isAwaitingEndChoice, !isSwitchingBranch, isPlaying {
            clearLingeringInteractiveFreezeFrameIfProven(mediaTime: mediaTime)
        }

        let ordered = orderedQuestionsWithVisibleChoices(videoDuration: effectiveDuration)
        let latestTriggered = ordered.last { entry in
            guard let trigger = entry.trigger else { return false }
            return mediaTime >= trigger
        }

        if activeQuestion != nil {
            if let trigger = activeTriggerTime {
                let rewindTolerance = effectiveDuration > 0
                    ? min(0.75, max(0.15, trigger * 0.35))
                    : 0.75
                if mediaTime + rewindTolerance < trigger {
                    dismissActiveQuestionForRewind()
                    clearInteractiveHoldFreezeFrameIfSafe()
                }
            }
            if let active = activeQuestion {
                if let candidate = latestTriggered, candidate.question.id != active.id {
                    activateQuestion(
                        candidate.question,
                        choices: candidate.choices,
                        triggerTime: candidate.trigger
                    )
                    return
                }
                if isCountdownActive {
                    if !isPlaying && !isAwaitingEndChoice {
                        pauseCountdownIfNeeded()
                    } else if isPlaying && isCountdownPaused {
                        resumeCountdownIfNeeded()
                    }
                }
                return
            }
        }

        if let candidate = latestTriggered {
            activateQuestion(
                candidate.question,
                choices: candidate.choices,
                triggerTime: candidate.trigger
            )
        }
    }

    func activateChoiceAtPlaybackEnd(duration: TimeInterval = 0) {
        if duration > 0 {
            lastKnownDuration = duration
        }
        guard !isLeaf, !isSwitchingBranch else { return }
        let resolvedDuration = duration > 0 ? duration : lastKnownDuration
        let endTrigger: TimeInterval? = if resolvedDuration > 0 {
            max(0, resolvedDuration - min(0.5, resolvedDuration * 0.25))
        } else {
            nil
        }

        if activeQuestion == nil {
            let ordered = orderedQuestionsWithVisibleChoices(videoDuration: resolvedDuration)
            guard let chosen = ordered.last else { return }
            activateQuestion(
                chosen.question,
                choices: chosen.choices,
                triggerTime: chosen.trigger ?? endTrigger,
                forceRunCountdown: true
            )
        } else if activeTriggerTime == nil {
            activeTriggerTime = endTrigger
        }

        guard let question = activeQuestion, !visibleChoices.isEmpty else { return }
        if question.pausesVideoAtEnd || question.durationSeconds <= 0 {
            cancelCountdown()
            isAwaitingEndChoice = true
        } else if !isCountdownActive {
            startCountdown(seconds: question.durationSeconds, allowWhilePaused: true)
        } else if isCountdownPaused {
            resumeCountdownIfNeeded()
        }
    }

    private func activateQuestion(
        _ question: SteinEdgeInfo.Question,
        choices: [SteinEdgeInfo.Choice],
        triggerTime: TimeInterval?,
        forceRunCountdown: Bool = false
    ) {
        activeQuestion = question
        visibleChoices = choices
        lastActivatedQuestionId = question.id
        activeTriggerTime = triggerTime

        if !question.pausesVideoAtEnd, question.durationSeconds > 0 {
            startCountdown(
                seconds: question.durationSeconds,
                allowWhilePaused: forceRunCountdown || isAwaitingEndChoice
            )
        } else {
            cancelCountdown()
        }
    }

    private func dismissActiveQuestionForRewind() {
        cancelCountdown()
        activeQuestion = nil
        visibleChoices = []
        activeTriggerTime = nil
    }

    private func clearInteractiveHoldFreezeFrameIfSafe() {
        guard let player = PlayerViewModel.existingShared,
              player.freezeFrame != nil,
              player.recoveryCover == nil,
              player.cdnFrameCover == nil else {
            return
        }
        player.clearFreezeFrame()
    }

    private func clearLingeringInteractiveFreezeFrameIfProven(mediaTime: TimeInterval) {
        guard let player = PlayerViewModel.existingShared,
              player.freezeFrame != nil,
              player.recoveryCover == nil else {
            return
        }
        if player.cdnFrameCover == nil {
            player.clearFreezeFrame()
        } else if mediaTime > 0.2, player.hasRenderedFirstFrame {
            player.clearFreezeFrame()
        }
    }

    private func startCountdown(
        seconds: TimeInterval,
        totalSeconds: TimeInterval? = nil,
        allowWhilePaused: Bool = false
    ) {
        cancelCountdown()
        let total = max(0.5, totalSeconds ?? seconds)
        let initialRemaining = min(total, max(0, seconds))
        countdownTotalSeconds = total
        countdownRemainingSeconds = initialRemaining
        countdownProgress = total > 0 ? (initialRemaining / total) : 0
        isCountdownActive = true

        if !allowWhilePaused && !lastKnownIsPlaying && !isAwaitingEndChoice {
            isCountdownPaused = true
            return
        }

        isCountdownPaused = false
        launchCountdownTask(remaining: initialRemaining, total: total)
    }

    private func launchCountdownTask(remaining startRemaining: TimeInterval, total: TimeInterval) {
        countdownTask?.cancel()
        let expectedGeneration = sessionGeneration
        let expectedQuestionId = activeQuestion?.id
        let startInstant = ContinuousClock.now
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let elapsed = startInstant.duration(to: .now)
                let elapsedSec = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                let remaining = max(0, startRemaining - elapsedSec)
                guard self.sessionGeneration == expectedGeneration,
                      self.activeQuestion?.id == expectedQuestionId,
                      !self.isSwitchingBranch,
                      !self.isCountdownPaused else { return }
                self.countdownRemainingSeconds = remaining
                self.countdownProgress = total > 0 ? (remaining / total) : 0
                if remaining <= 0 {
                    self.isCountdownActive = false
                    self.isCountdownPaused = false
                    self.countdownTask = nil
                    self.handleCountdownExpired()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func pauseCountdownIfNeeded() {
        guard isCountdownActive, !isCountdownPaused else { return }
        countdownTask?.cancel()
        countdownTask = nil
        isCountdownPaused = true
    }

    private func resumeCountdownIfNeeded() {
        guard isCountdownActive,
              isCountdownPaused,
              activeQuestion != nil,
              !isSwitchingBranch else { return }
        isCountdownPaused = false
        if countdownRemainingSeconds <= 0 {
            isCountdownActive = false
            handleCountdownExpired()
            return
        }
        let total = max(0.5, countdownTotalSeconds)
        launchCountdownTask(remaining: countdownRemainingSeconds, total: total)
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        isCountdownActive = false
        isCountdownPaused = false
        countdownTotalSeconds = 0
        countdownProgress = 0
        countdownRemainingSeconds = 0
    }

    func handleCountdownExpired() {
        guard !isSwitchingBranch, let choice = defaultChoice(from: visibleChoices) else { return }
        PlayerLog.log("[Stein] countdown expired — auto-selecting choice id=\(choice.id) option=\(choice.option)")
        selectChoice(choice)
    }

    @discardableResult
    func selectDefaultChoiceIfAvailable() -> Bool {
        let choices = !visibleChoices.isEmpty ? visibleChoices : resolvedVisibleChoicesForCurrentEdge()
        guard let choice = defaultChoice(from: choices) else { return false }
        selectChoice(choice)
        return true
    }

    // MARK: - Choice Selection & Story Tree Jumps

    func selectChoice(_ choice: SteinEdgeInfo.Choice) {
        guard !isSwitchingBranch,
              let aid = sessionAid,
              let graphVersion else { return }

        cancelCountdown()
        isSwitchingBranch = true
        activeQuestion = nil
        visibleChoices = []
        isAwaitingEndChoice = false

        variableEngine.applyAction(choice.nativeAction)
        variableEngine.applyAction(choice.platformAction)
        refreshVisibleVariables()

        let expectedGeneration = sessionGeneration
        let bvid = sessionBvid
        let targetEdgeId = choice.id
        let targetCid = choice.cid

        fetchTask?.cancel()
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBranchTransition(
                aid: aid,
                bvid: bvid,
                graphVersion: graphVersion,
                edgeId: targetEdgeId,
                cid: targetCid,
                portal: 0,
                resetVariables: false,
                restoredSnapshot: nil,
                expectedGeneration: expectedGeneration
            )
        }
    }

    func jumpToStoryNode(_ node: SteinEdgeInfo.StoryNode) {
        guard !isCurrentStoryNode(node) else { return }
        performStoryNodeJump(node, forceRestart: false)
    }

    private func performStoryNodeJump(_ node: SteinEdgeInfo.StoryNode, forceRestart: Bool) {
        guard !isSwitchingBranch,
              let aid = sessionAid,
              let graphVersion else { return }

        let isRoot = storyList.first?.id == node.id
        let restoredSnapshot = forceRestart ? nil : variableSnapshot(for: node)
        if forceRestart {
            nodeVariableSnapshots = [:]
        }

        cancelCountdown()
        isSwitchingBranch = true
        activeQuestion = nil
        visibleChoices = []
        isAwaitingEndChoice = false

        let expectedGeneration = sessionGeneration
        let bvid = sessionBvid
        let targetEdgeId = node.resolvedEdgeId
        let targetCid = node.cid

        fetchTask?.cancel()
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBranchTransition(
                aid: aid,
                bvid: bvid,
                graphVersion: graphVersion,
                edgeId: targetEdgeId > 0 ? targetEdgeId : nil,
                cid: targetCid,
                portal: 1,
                resetVariables: forceRestart || (restoredSnapshot == nil && isRoot),
                restoredSnapshot: restoredSnapshot,
                expectedGeneration: expectedGeneration
            )
        }
    }

    func restartFromRoot() {
        if let rootNode = storyList.first {
            performStoryNodeJump(rootNode, forceRestart: true)
            return
        }
        guard !isSwitchingBranch,
              let aid = sessionAid,
              let graphVersion else { return }

        nodeVariableSnapshots = [:]
        cancelCountdown()
        isSwitchingBranch = true
        activeQuestion = nil
        visibleChoices = []
        isAwaitingEndChoice = false

        let expectedGeneration = sessionGeneration
        let bvid = sessionBvid
        let fallbackCid = currentCid ?? 0

        fetchTask?.cancel()
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBranchTransition(
                aid: aid,
                bvid: bvid,
                graphVersion: graphVersion,
                edgeId: nil,
                cid: fallbackCid,
                portal: 1,
                resetVariables: true,
                restoredSnapshot: nil,
                expectedGeneration: expectedGeneration
            )
        }
    }

    private func performBranchTransition(
        aid: Int,
        bvid: String,
        graphVersion: Int,
        edgeId: Int?,
        cid: Int,
        portal: Int,
        resetVariables: Bool,
        restoredSnapshot: VariableSnapshot?,
        expectedGeneration: UInt64
    ) async {
        defer {
            if sessionGeneration == expectedGeneration {
                isSwitchingBranch = false
            }
        }
        do {
            let nextEdge = try await edgeFetcher(aid, bvid, graphVersion, edgeId, portal)
            guard !Task.isCancelled, sessionGeneration == expectedGeneration else { return }
            if resetVariables, restoredSnapshot == nil {
                variableEngine.reset()
                visibleVariableSpecs = []
                visibleVariables = []
            }
            let resolvedCid = cid > 0
                ? cid
                : (nextEdge.storyList?.first(where: \.isCurrentNode)?.cid
                    ?? nextEdge.storyList?.first?.cid
                    ?? currentCid
                    ?? 0)
            let resolvedEdgeId = nextEdge.edgeId ?? edgeId ?? 0
            applyLoadedEdge(
                nextEdge,
                cid: resolvedCid,
                isInitialSeed: resetVariables && restoredSnapshot == nil,
                preserveSwitchingState: true,
                restoredSnapshot: restoredSnapshot
            )
            guard resolvedCid > 0 else { return }
            await dispatchBranchPlayback(aid: aid, bvid: bvid, edgeId: resolvedEdgeId, cid: resolvedCid)
        } catch {
            guard !Task.isCancelled, sessionGeneration == expectedGeneration else { return }
            PlayerLog.log("[Stein] branch transition failed edge=\(edgeId ?? -1) cid=\(cid): \(error)")
            if cid > 0 {
                if let edgeId, edgeId > 0 {
                    noteBranchPlaybackTarget(edgeId: edgeId, cid: cid)
                }
                await dispatchBranchPlayback(aid: aid, bvid: bvid, edgeId: edgeId ?? 0, cid: cid)
            }
        }
    }

    private func dispatchBranchPlayback(aid: Int, bvid: String, edgeId: Int, cid: Int) async {
        let player = PlayerViewModel.existingShared
        let previousInFlight = player?.isInteractiveBranchTransitionInFlight ?? false
        player?.isInteractiveBranchTransitionInFlight = true
        defer {
            player?.isInteractiveBranchTransitionInFlight = previousInFlight
        }

        if let registration = branchSwitchRegistration,
           registration.aid == aid,
           (registration.ownerLease == nil || registration.ownerLease == sessionOwnerLease) {
            await registration.handler(edgeId, cid)
            return
        }

        let sharedPlayer = PlayerViewModel.shared
        let previousSharedInFlight = sharedPlayer.isInteractiveBranchTransitionInFlight
        sharedPlayer.isInteractiveBranchTransitionInFlight = true
        defer {
            sharedPlayer.isInteractiveBranchTransitionInFlight = previousSharedInFlight
        }
        let ownerLease = sessionOwnerLease ?? sharedPlayer.currentOwnerLease
        let previousMeta = sharedPlayer.nowPlayingMeta
        let edgeDimension = currentEdge?.edges?.dimension
        await sharedPlayer.loadVOD(
            aid: aid,
            cid: cid,
            bvid: bvid.isEmpty ? nil : bvid,
            resumeAt: nil,
            portraitHint: edgeDimension?.isPortrait,
            aspectRatioHint: edgeDimension?.effectiveAspectRatio,
            owner: ownerLease?.owner,
            ownerLease: ownerLease,
            preserveInteractiveFreezeFrame: true
        )
        if let previousMeta {
            sharedPlayer.setNowPlaying(
                title: previousMeta.title,
                artist: previousMeta.artist,
                cover: previousMeta.cover
            )
        }
        if let ownerLease,
           let activeMini = sharedPlayer.miniPlayer.activeSession,
           activeMini.ownerLease == ownerLease {
            sharedPlayer.miniPlayer.updateActiveSession(
                matching: ownerLease,
                title: activeMini.title,
                coverURL: activeMini.coverURL,
                originRoute: activeMini.originRoute,
                originScreenRoute: activeMini.originScreenRoute,
                isPortrait: edgeDimension?.isPortrait.map { DeviceCapability.usesCompactPortraitVideoFraming && $0 }
                    ?? sharedPlayer.isPortraitContent
            )
        }
    }
}

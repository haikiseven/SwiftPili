import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - AI Conclusion Response Model

struct VideoConclusionResponse: Decodable, Equatable, Sendable {
    struct ModelResult: Decodable, Equatable, Sendable {
        struct ActiveOutlinePosition: Equatable, Sendable {
            let sectionIndex: Int
            let partIndex: Int?
        }

        struct OutlineSection: Decodable, Equatable, Identifiable, Sendable {
            let title: String
            let timestamp: TimeInterval
            let partOutline: [PartOutline]

            var id: String {
                "\(Int(timestamp.rounded()))-\(title)"
            }

            enum CodingKeys: String, CodingKey {
                case title
                case timestamp
                case partOutline = "part_outline"
            }

            init(title: String, timestamp: TimeInterval, partOutline: [PartOutline]) {
                self.title = title
                self.timestamp = timestamp
                self.partOutline = partOutline
            }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
                timestamp = VideoConclusionResponse.decodeTimestamp(from: container, forKey: .timestamp)
                partOutline = (try? container.decodeIfPresent([PartOutline].self, forKey: .partOutline)) ?? []
            }
        }

        struct PartOutline: Decodable, Equatable, Identifiable, Sendable {
            let timestamp: TimeInterval
            let content: String

            var id: String {
                "\(Int(timestamp.rounded()))-\(content)"
            }

            enum CodingKeys: String, CodingKey {
                case timestamp
                case content
            }

            init(timestamp: TimeInterval, content: String) {
                self.timestamp = timestamp
                self.content = content
            }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                timestamp = VideoConclusionResponse.decodeTimestamp(from: container, forKey: .timestamp)
                content = (try? container.decodeIfPresent(String.self, forKey: .content)) ?? ""
            }
        }

        let resultType: Int
        let summary: String
        let outline: [OutlineSection]

        enum CodingKeys: String, CodingKey {
            case resultType = "result_type"
            case summary
            case outline
        }

        init(resultType: Int, summary: String, outline: [OutlineSection]) {
            self.resultType = resultType
            self.summary = summary
            self.outline = outline
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            resultType = (try? container.decodeIfPresent(Int.self, forKey: .resultType)) ?? 0
            summary = (try? container.decodeIfPresent(String.self, forKey: .summary)) ?? ""
            outline = (try? container.decodeIfPresent([OutlineSection].self, forKey: .outline)) ?? []
        }

        var trimmedSummary: String {
            summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var hasContent: Bool {
            resultType != 0 && (!trimmedSummary.isEmpty || !outline.isEmpty)
        }

        func activeOutlinePosition(at time: TimeInterval) -> ActiveOutlinePosition? {
            guard time.isFinite, time >= 0, !outline.isEmpty else { return nil }
            var bestSectionIndex: Int?
            var bestSectionTimestamp: TimeInterval = -.greatestFiniteMagnitude

            for (index, section) in outline.enumerated() {
                let sectionStart = section.timestamp
                guard sectionStart.isFinite, sectionStart >= 0, sectionStart <= time else { continue }
                if sectionStart >= bestSectionTimestamp {
                    bestSectionTimestamp = sectionStart
                    bestSectionIndex = index
                }
            }

            guard let sectionIndex = bestSectionIndex else { return nil }
            let parts = outline[sectionIndex].partOutline
            var bestPartIndex: Int?
            var bestPartTimestamp: TimeInterval = -.greatestFiniteMagnitude

            for (index, part) in parts.enumerated() {
                guard part.timestamp.isFinite, part.timestamp >= 0, part.timestamp <= time else { continue }
                if part.timestamp >= bestPartTimestamp {
                    bestPartTimestamp = part.timestamp
                    bestPartIndex = index
                }
            }

            return ActiveOutlinePosition(sectionIndex: sectionIndex, partIndex: bestPartIndex)
        }
    }

    let code: Int
    let modelResult: ModelResult?

    enum CodingKeys: String, CodingKey {
        case code
        case modelResult = "model_result"
    }

    init(code: Int, modelResult: ModelResult?) {
        self.code = code
        self.modelResult = modelResult
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? container.decodeIfPresent(Int.self, forKey: .code)) ?? 0
        modelResult = try? container.decodeIfPresent(ModelResult.self, forKey: .modelResult)
    }

    var validModelResult: ModelResult? {
        guard code == 0, let modelResult, modelResult.hasContent else { return nil }
        return modelResult
    }

    fileprivate static func decodeTimestamp<Key: CodingKey>(
        from container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> TimeInterval {
        if let doubleValue = try? container.decodeIfPresent(Double.self, forKey: key),
           doubleValue.isFinite, doubleValue >= 0 {
            return doubleValue
        }
        if let intValue = try? container.decodeIfPresent(Int.self, forKey: key), intValue >= 0 {
            return TimeInterval(intValue)
        }
        if let stringValue = try? container.decodeIfPresent(String.self, forKey: key),
           let parsed = Double(stringValue), parsed.isFinite, parsed >= 0 {
            return parsed
        }
        return 0
    }
}

// MARK: - Fetch Outcome & Seek Policy

enum VideoConclusionFetchResult: Equatable, Sendable {
    case available(VideoConclusionResponse.ModelResult)
    case unavailable
    case transientFailure

    var modelResult: VideoConclusionResponse.ModelResult? {
        if case .available(let result) = self {
            return result
        }
        return nil
    }
}

enum VideoAISummarySeekAction: Equatable, Sendable {
    case seekCurrent(TimeInterval)
    case switchPartAndSeek(cid: Int, timestamp: TimeInterval)
}

enum VideoAISummarySeekPolicy {
    static func resolvedSeekTimestamp(
        _ timestamp: TimeInterval,
        playerMode: PlayerMode,
        playerAid: Int?,
        playerCid: Int?,
        hasCurrentURL: Bool,
        playerDuration: TimeInterval,
        targetAid: Int,
        targetCid: Int
    ) -> TimeInterval? {
        guard timestamp.isFinite, timestamp >= 0 else { return nil }
        guard playerMode == .vod,
              playerAid == targetAid,
              playerCid == targetCid,
              hasCurrentURL else {
            return nil
        }
        if playerDuration > 0 {
            guard timestamp <= playerDuration else { return nil }
            let upperBound = max(0, playerDuration - 0.1)
            return min(timestamp, upperBound)
        }
        return timestamp
    }

    static func resolvedSeekAction(
        _ timestamp: TimeInterval,
        playerMode: PlayerMode,
        playerAid: Int?,
        playerCid: Int?,
        hasCurrentURL: Bool,
        playerDuration: TimeInterval,
        targetAid: Int,
        targetCid: Int,
        targetPartDuration: TimeInterval? = nil,
        availablePartCids: Set<Int> = []
    ) -> VideoAISummarySeekAction? {
        if let currentSeek = resolvedSeekTimestamp(
            timestamp,
            playerMode: playerMode,
            playerAid: playerAid,
            playerCid: playerCid,
            hasCurrentURL: hasCurrentURL,
            playerDuration: playerDuration,
            targetAid: targetAid,
            targetCid: targetCid
        ) {
            return .seekCurrent(currentSeek)
        }
        guard timestamp.isFinite, timestamp >= 0,
              playerMode == .vod,
              playerAid == targetAid,
              targetCid > 0,
              playerCid != targetCid,
              availablePartCids.contains(targetCid) else {
            return nil
        }
        if let targetPartDuration, targetPartDuration > 0 {
            guard timestamp <= targetPartDuration else { return nil }
            let upperBound = max(0, targetPartDuration - 0.1)
            return .switchPartAndSeek(cid: targetCid, timestamp: min(timestamp, upperBound))
        }
        return .switchPartAndSeek(cid: targetCid, timestamp: timestamp)
    }
}

// MARK: - VideoAPI Extension

extension VideoAPI {
    static func fetchConclusion(
        bvid: String,
        cid: Int,
        upMid: Int
    ) async -> VideoConclusionFetchResult {
        guard !bvid.isEmpty, cid > 0, upMid > 0 else { return .unavailable }
        do {
            let response = try await BiliAPIClient.shared.request(
                BiliEndpoint(
                    path: "/x/web-interface/view/conclusion/get",
                    params: [
                        "bvid": bvid,
                        "cid": String(cid),
                        "up_mid": String(upMid),
                    ],
                    signType: .wbi
                ),
                type: VideoConclusionResponse.self
            )
            if let valid = response.validModelResult {
                return .available(valid)
            }
            return .unavailable
        } catch {
            return .transientFailure
        }
    }

    static func getConclusion(
        bvid: String,
        cid: Int,
        upMid: Int
    ) async -> VideoConclusionResponse.ModelResult? {
        await fetchConclusion(bvid: bvid, cid: cid, upMid: upMid).modelResult
    }
}

// MARK: - Observable AI Summary Cache Store

@MainActor
@Observable
final class VideoAISummaryStore {
    typealias Fetcher = @Sendable (String, Int, Int) async -> VideoConclusionFetchResult

    private enum CachedValue: Equatable {
        case available(VideoConclusionResponse.ModelResult)
        case unavailable

        var result: VideoConclusionResponse.ModelResult? {
            switch self {
            case .available(let value): value
            case .unavailable: nil
            }
        }
    }

    static let shared = VideoAISummaryStore()
    nonisolated static let maxCachedEntries = 48

    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var cache: [String: CachedValue] = [:]
    @ObservationIgnored private var lruOrder: [String] = []
    @ObservationIgnored private var inFlightTasks: [String: Task<VideoConclusionFetchResult, Never>] = [:]
    @ObservationIgnored private let fetcher: Fetcher

    init(
        fetcher: @escaping Fetcher = { bvid, cid, upMid in
            await VideoAPI.fetchConclusion(bvid: bvid, cid: cid, upMid: upMid)
        }
    ) {
        self.fetcher = fetcher
    }

    nonisolated static func cacheKey(bvid: String, cid: Int) -> String {
        "\(bvid)-\(cid)"
    }

    var cachedCount: Int {
        cache.count
    }

    func summary(bvid: String, cid: Int) -> VideoConclusionResponse.ModelResult? {
        _ = revision
        guard !bvid.isEmpty, cid > 0 else { return nil }
        return cache[Self.cacheKey(bvid: bvid, cid: cid)]?.result
    }

    func isLoading(bvid: String, cid: Int) -> Bool {
        _ = revision
        guard !bvid.isEmpty, cid > 0 else { return false }
        return inFlightTasks[Self.cacheKey(bvid: bvid, cid: cid)] != nil
    }

    func isExplicitlyUnavailable(bvid: String, cid: Int) -> Bool {
        _ = revision
        guard !bvid.isEmpty, cid > 0 else { return false }
        return cache[Self.cacheKey(bvid: bvid, cid: cid)] == .unavailable
    }

    func record(_ result: VideoConclusionResponse.ModelResult?, bvid: String, cid: Int) {
        guard !bvid.isEmpty, cid > 0 else { return }
        let key = Self.cacheKey(bvid: bvid, cid: cid)
        let wrapped: CachedValue = result.map { .available($0) } ?? .unavailable
        storeValue(wrapped, for: key)
    }

    @discardableResult
    func load(bvid: String, cid: Int, upMid: Int) async -> VideoConclusionResponse.ModelResult? {
        guard !bvid.isEmpty, cid > 0, upMid > 0 else { return nil }
        let key = Self.cacheKey(bvid: bvid, cid: cid)

        if let cached = cache[key] {
            touchLRU(key)
            return cached.result
        }

        if let existingTask = inFlightTasks[key] {
            return await existingTask.value.modelResult
        }

        let fetch = fetcher
        let task = Task<VideoConclusionFetchResult, Never> {
            await fetch(bvid, cid, upMid)
        }
        inFlightTasks[key] = task
        revision &+= 1

        let outcome = await task.value
        if inFlightTasks[key] == task {
            inFlightTasks.removeValue(forKey: key)
        }
        guard !task.isCancelled else {
            revision &+= 1
            return nil
        }

        switch outcome {
        case .available(let model):
            storeValue(.available(model), for: key)
            return model
        case .unavailable:
            if !Task.isCancelled {
                storeValue(.unavailable, for: key)
            } else {
                revision &+= 1
            }
            return nil
        case .transientFailure:
            // Do not permanently negative-cache transient network failures so retries succeed.
            revision &+= 1
            return nil
        }
    }

    func clear() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        cache.removeAll()
        lruOrder.removeAll()
        revision &+= 1
    }

    private func touchLRU(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func storeValue(_ value: CachedValue, for key: String) {
        cache[key] = value
        touchLRU(key)
        while lruOrder.count > Self.maxCachedEntries {
            let evicted = lruOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
        revision &+= 1
    }
}

// MARK: - Compact AI Summary Capsule Entry

struct VideoDetailAISummaryCard: View {
    let info: VideoInfo
    let cid: Int
    var horizontalInset: CGFloat = 0
    var onAfterSeek: (@MainActor () -> Void)? = nil

    @AppStorage("player.aiVideoSummaryEnabled") private var aiVideoSummaryEnabled = true
    @AppMotion private var motion
    @State private var showSummarySheet = false

    private var store: VideoAISummaryStore { VideoAISummaryStore.shared }
    private var cacheID: String { VideoAISummaryStore.cacheKey(bvid: info.bvid, cid: cid) }
    private var taskID: String { aiVideoSummaryEnabled ? cacheID : "disabled" }

    var body: some View {
        let result = aiVideoSummaryEnabled ? store.summary(bvid: info.bvid, cid: cid) : nil
        Group {
            if let result {
                capsuleEntry(result)
                    .padding(.horizontal, horizontalInset)
                    .transition(motion.transition(normal: .opacity))
            }
        }
        .animation(motion.feedbackAnimation(normal: .easeOut(duration: 0.2)), value: result != nil)
        .task(id: taskID) {
            guard aiVideoSummaryEnabled else { return }
            _ = await store.load(bvid: info.bvid, cid: cid, upMid: info.owner.mid)
        }
        .sheet(isPresented: $showSummarySheet) {
            VideoAISummarySheetView(
                info: info,
                initialCid: cid,
                onAfterSeek: {
                    showSummarySheet = false
                    onAfterSeek?()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .appStandardSheetSurface()
        }
    }

    private func capsuleEntry(_ result: VideoConclusionResponse.ModelResult) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showSummarySheet = true
        } label: {
            capsuleLabel(sectionCount: result.outline.count)
        }
        .buttonStyle(.appControl)
        .accessibilityLabel(Text("AI Summary"))
        .accessibilityIdentifier("video.detail.aiSummaryCapsule")
    }

    private func capsuleLabel(sectionCount: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
            Text("AI Summary")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.biliAccent)
            if sectionCount > 0 {
                Text("\(sectionCount) sections")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Color.biliAccent.opacity(0.1), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.biliAccent.opacity(0.22), lineWidth: 0.75))
        .contentShape(Capsule())
    }
}

// MARK: - AI Summary Detail Sheet

private struct VideoAISummarySheetView: View {
    let info: VideoInfo
    let initialCid: Int
    let onAfterSeek: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedCid: Int

    private var store: VideoAISummaryStore { VideoAISummaryStore.shared }
    private var player: PlayerViewModel { PlayerViewModel.shared }

    init(
        info: VideoInfo,
        initialCid: Int,
        onAfterSeek: @escaping @MainActor () -> Void
    ) {
        self.info = info
        self.initialCid = initialCid
        self.onAfterSeek = onAfterSeek
        _selectedCid = State(initialValue: initialCid)
    }

    private var activeSummary: VideoConclusionResponse.ModelResult? {
        store.summary(bvid: info.bvid, cid: selectedCid)
    }

    private var isSyncingWithCurrentPlayback: Bool {
        player.mode == .vod
            && player.currentAid == info.aid
            && player.currentCid == selectedCid
            && player.currentURL != nil
    }

    var body: some View {
        NavigationStack {
            sheetContent
                .navigationTitle("AI Summary")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onChange(of: info.aid) { _, _ in
            selectedCid = initialCid
        }
        .onChange(of: initialCid) { _, newCid in
            selectedCid = newCid
        }
        .task(id: "\(info.bvid)-\(selectedCid)") {
            _ = await store.load(bvid: info.bvid, cid: selectedCid, upMid: info.owner.mid)
        }
    }

    private var sheetContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let pages = info.pages, pages.count > 1 {
                    partsSwitcherSection(pages: pages)
                }
                summaryBodySection
            }
            .padding(.vertical, 14)
        }
    }

    @ViewBuilder
    private var summaryBodySection: some View {
        if let result = activeSummary {
            VStack(alignment: .leading, spacing: 16) {
                if !result.trimmedSummary.isEmpty {
                    summaryCard(result.trimmedSummary)
                }
                if !result.outline.isEmpty {
                    outlineSection(result: result)
                }
            }
            .padding(.horizontal, 16)
        } else if store.isLoading(bvid: info.bvid, cid: selectedCid) {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            ContentUnavailableView(
                "AI Summary",
                systemImage: "sparkles"
            )
            .padding(.vertical, 24)
        }
    }

    private func partsSwitcherSection(pages: [VideoInfo.VideoPage]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader("Parts", count: pages.count)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pages, id: \.cid) { page in
                        partChip(page)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func partChip(_ page: VideoInfo.VideoPage) -> some View {
        let isSelected = page.cid == selectedCid
        let labelText = page.part.isEmpty ? "P\(page.page)" : "P\(page.page) \(page.part)"
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selectedCid = page.cid
        } label: {
            Text(verbatim: labelText)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.biliAccent : .primary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(isSelected ? Color.biliAccent.opacity(0.14) : AppFill.inset, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        isSelected ? Color.biliAccent.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.appControl)
        .frame(maxWidth: 180)
    }

    private func summaryCard(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        return Text(text)
            .appFont(.screenSummary)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(AppFill.inset, in: shape)
            .overlay(shape.strokeBorder(AppStroke.cardBorder(for: colorScheme), lineWidth: AppStroke.hairlineWidth))
    }

    private func outlineSection(result: VideoConclusionResponse.ModelResult) -> some View {
        let activePos = isSyncingWithCurrentPlayback
            ? result.activeOutlinePosition(at: player.displayTime)
            : nil
        return VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Outline", count: result.outline.count)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(result.outline.enumerated()), id: \.offset) { sectionIdx, section in
                    let isActiveSection = activePos?.sectionIndex == sectionIdx
                    let activePartIdx = isActiveSection ? activePos?.partIndex : nil
                    outlineSectionView(
                        section,
                        isActive: isActiveSection,
                        activePartIndex: activePartIdx
                    )
                }
            }
        }
    }

    private func outlineSectionView(
        _ section: VideoConclusionResponse.ModelResult.OutlineSection,
        isActive: Bool,
        activePartIndex: Int?
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            outlineHeaderRow(section: section, isActive: isActive)
            if !section.partOutline.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(section.partOutline.enumerated()), id: \.offset) { partIdx, part in
                        partOutlineRow(part, isActive: activePartIndex == partIdx)
                    }
                }
                .padding(.leading, 8)
            }
        }
        .padding(12)
        .background(isActive ? Color.biliAccent.opacity(0.08) : AppFill.inset, in: shape)
        .overlay(
            shape.strokeBorder(
                isActive ? Color.biliAccent.opacity(0.35) : AppStroke.cardBorder(for: colorScheme),
                lineWidth: isActive ? 1 : AppStroke.hairlineWidth
            )
        )
    }

    private func outlineHeaderRow(
        section: VideoConclusionResponse.ModelResult.OutlineSection,
        isActive: Bool
    ) -> some View {
        Button {
            seekToTimestamp(section.timestamp)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                timestampPill(section.timestamp, prominent: true, isActive: isActive)
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isActive ? Color.biliAccent : .primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
    }

    private func partOutlineRow(
        _ part: VideoConclusionResponse.ModelResult.PartOutline,
        isActive: Bool
    ) -> some View {
        Button {
            seekToTimestamp(part.timestamp)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                timestampPill(part.timestamp, prominent: false, isActive: isActive)
                Text(part.content)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Color.biliAccent : .secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
    }

    private func timestampPill(
        _ timestamp: TimeInterval,
        prominent: Bool,
        isActive: Bool
    ) -> some View {
        let highlighted = isActive || prominent
        let textStyle: Color = isActive ? .white : (prominent ? Color.biliAccent : .secondary)
        let bgStyle: Color = isActive
            ? Color.biliAccent
            : (prominent ? Color.biliAccent.opacity(0.12) : AppFill.nested)
        return Text(verbatim: FormatUtils.duration(Int(max(0, timestamp))))
            .font(.caption2.monospacedDigit().weight(highlighted ? .semibold : .medium))
            .foregroundStyle(textStyle)
            .padding(.horizontal, prominent ? 7 : 6)
            .padding(.vertical, prominent ? 3 : 2)
            .background(bgStyle, in: Capsule())
    }

    private func seekToTimestamp(_ timestamp: TimeInterval) {
        let pages = info.pages ?? []
        let targetPage = pages.first(where: { $0.cid == selectedCid })
        let availableCids = Set(pages.map(\.cid))
        let targetPartDuration = targetPage.map { TimeInterval($0.duration) }
        guard let action = VideoAISummarySeekPolicy.resolvedSeekAction(
            timestamp,
            playerMode: player.mode,
            playerAid: player.currentAid,
            playerCid: player.currentCid,
            hasCurrentURL: player.currentURL != nil,
            playerDuration: player.duration,
            targetAid: info.aid,
            targetCid: selectedCid,
            targetPartDuration: targetPartDuration,
            availablePartCids: availableCids
        ) else {
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch action {
        case .seekCurrent(let resolved):
            player.seek(to: resolved)
            if !player.isPlaying {
                player.play()
            }
            onAfterSeek()
        case .switchPartAndSeek(let targetCid, let resolved):
            switchPartAndSeek(
                targetCid: targetCid,
                targetPage: targetPage,
                timestamp: resolved
            )
            onAfterSeek()
        }
    }

    private func switchPartAndSeek(
        targetCid: Int,
        targetPage: VideoInfo.VideoPage?,
        timestamp: TimeInterval
    ) {
        let activePlayer = player
        let expectedLease = activePlayer.currentOwnerLease
        let targetAid = info.aid
        let targetBvid = info.bvid
        let portraitHint = targetPage?.dimension?.isPortrait ?? info.dimension?.isPortrait
        let aspectRatioHint = targetPage?.dimension?.effectiveAspectRatio
            ?? info.dimension?.effectiveAspectRatio

        if let queueItem = activePlayer.playbackQueue?.items.first(where: {
            $0.aid == targetAid && $0.cid == targetCid && $0.source == .ugc
        }),
           activePlayer.jumpToDrawerQueueItem(id: queueItem.id) {
            Task { @MainActor in
                let deadline = ContinuousClock.now + .seconds(10)
                while ContinuousClock.now < deadline {
                    if let expectedLease, !activePlayer.isCurrentOwner(expectedLease) {
                        return
                    }
                    if activePlayer.mode != .vod || activePlayer.currentAid != targetAid {
                        return
                    }
                    if activePlayer.currentCid == targetCid,
                       activePlayer.currentURL != nil,
                       activePlayer.error == nil,
                       activePlayer.unavailability == nil {
                        activePlayer.seek(to: timestamp)
                        if !activePlayer.isPlaying {
                            activePlayer.play()
                        }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
            return
        }

        guard let ownerLease = expectedLease else { return }
        Task { @MainActor in
            await activePlayer.loadVOD(
                aid: targetAid,
                cid: targetCid,
                bvid: targetBvid,
                resumeAt: timestamp,
                portraitHint: portraitHint,
                aspectRatioHint: aspectRatioHint,
                owner: ownerLease.owner,
                ownerLease: ownerLease
            )
        }
    }
}

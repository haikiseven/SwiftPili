import AVFoundation
import Observation
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - GIF Creator Session State

@MainActor
@Observable
final class VideoGIFCreatorSession {
    static let maxTimelineWindow: TimeInterval = 30.0

    let source: VideoGIFSource
    let initialTime: TimeInterval
    let livePreviewController = GIFLivePreviewPlayerController()

    var resolvedAsset: ResolvedGIFAsset?
    var effectiveDuration: TimeInterval
    var videoNaturalSize: CGSize
    var timeRange: GIFTimeRange
    var windowStart: TimeInterval
    var cropRect: NormalizedCropRect = .full
    var qualityPreset: GIFQualityPreset = .standard

    var previewImage: UIImage?
    var filmstripImages: [UIImage] = []
    var activePreviewTime: TimeInterval
    var isLoadingStream = true
    var streamErrorMessage: String?

    var isGenerating = false
    var generationProgress: Double = 0
    var generationErrorMessage: String?
    var generatedResult: GeneratedGIFResult?

    var isSavingToPhotos = false
    var toastMessage: String?
    var toastIsError = false

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var filmstripTask: Task<Void, Never>?
    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(
        source: VideoGIFSource,
        initialTime: TimeInterval,
        totalDuration: TimeInterval,
        initialPreviewImage: UIImage?
    ) {
        self.source = source
        self.initialTime = initialTime

        let safeDuration = (totalDuration.isFinite && totalDuration > 0) ? totalDuration : 30.0
        let initialRange = GIFTimeRange.initial(around: initialTime, totalDuration: safeDuration)
        let fallbackPreview = initialPreviewImage
            ?? PlayerViewModel.existingShared?.backend.currentAmbientSampleImage(
                targetSize: CGSize(width: 640, height: 360)
            )
        let fallbackSize = GIFStageLayoutMetrics.resolvedMediaSize(
            resolvedNaturalSize: nil,
            fallbackImageSize: fallbackPreview?.size
        )

        self.effectiveDuration = safeDuration
        self.videoNaturalSize = fallbackSize
        self.timeRange = initialRange
        self.windowStart = Self.centeredWindowStart(
            around: initialRange.start,
            totalDuration: safeDuration
        )
        self.previewImage = fallbackPreview
        self.activePreviewTime = initialRange.start
    }

    var naturalSize: CGSize {
        videoNaturalSize
    }

    var windowDuration: TimeInterval {
        min(effectiveDuration, Self.maxTimelineWindow)
    }

    var windowEnd: TimeInterval {
        min(effectiveDuration, windowStart + windowDuration)
    }

    var estimatedOutputSize: CGSize {
        let baseW = max(16, Int(round(videoNaturalSize.width)))
        let baseH = max(16, Int(round(videoNaturalSize.height)))
        return VideoGIFCreatorEngine.targetOutputSize(
            sourceWidth: baseW,
            sourceHeight: baseH,
            cropRect: cropRect,
            preset: qualityPreset
        )
    }

    // MARK: - Lifecycle

    func handleAppear() {
        PlayerViewModel.existingShared?.pause()
        if previewImage == nil {
            previewImage = PlayerViewModel.shared.backend.currentAmbientSampleImage(
                targetSize: CGSize(width: 640, height: 360)
            )
            if resolvedAsset == nil {
                videoNaturalSize = GIFStageLayoutMetrics.resolvedMediaSize(
                    resolvedNaturalSize: nil,
                    fallbackImageSize: previewImage?.size
                )
            }
        }
        livePreviewController.setEditingActive(generatedResult == nil && !isGenerating)
    }

    func handleDisappear() {
        previewTask?.cancel()
        filmstripTask?.cancel()
        generationTask?.cancel()
        toastTask?.cancel()
        livePreviewController.tearDown()
        VideoGIFCreatorEngine.cleanupTemporaryFile(at: generatedResult?.fileURL)
    }

    func loadVideoSource() async {
        livePreviewController.tearDown()
        isLoadingStream = true
        streamErrorMessage = nil

        do {
            let assetInfo = try await VideoGIFCreatorEngine.resolveAsset(for: source)
            guard !Task.isCancelled else { return }

            resolvedAsset = assetInfo
            if assetInfo.duration > 0 {
                effectiveDuration = assetInfo.duration
                timeRange = GIFTimeRange.initial(
                    around: initialTime,
                    totalDuration: assetInfo.duration
                )
                windowStart = Self.centeredWindowStart(
                    around: timeRange.start,
                    totalDuration: assetInfo.duration
                )
            }
            videoNaturalSize = GIFStageLayoutMetrics.resolvedMediaSize(
                resolvedNaturalSize: assetInfo.naturalSize,
                fallbackImageSize: previewImage?.size
            )

            isLoadingStream = false
            livePreviewController.setEditingActive(generatedResult == nil && !isGenerating)
            livePreviewController.bind(resolvedAsset: assetInfo, timeRange: timeRange)
            if previewImage == nil {
                schedulePreviewFrame(at: timeRange.start)
            }
            reloadFilmstrip()
        } catch is CancellationError {
            return
        } catch {
            isLoadingStream = false
            streamErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Preview & Timeline Actions

    func beginTimelineScrub() {
        previewTask?.cancel()
        livePreviewController.beginRangeScrub()
    }

    func scrubTimeline(to time: TimeInterval) {
        activePreviewTime = time
        livePreviewController.scrub(to: time)
        if !livePreviewController.isReadyToPlay && previewImage == nil {
            schedulePreviewFrame(at: time)
        }
    }

    func endTimelineScrub(timeRange updatedRange: GIFTimeRange) {
        timeRange = updatedRange
        activePreviewTime = updatedRange.start
        livePreviewController.endRangeScrub(timeRange: updatedRange)
    }

    func schedulePreviewFrame(at time: TimeInterval) {
        activePreviewTime = time
        guard let asset = resolvedAsset?.asset else { return }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            if let frame = try? await VideoGIFCreatorEngine.extractPreviewFrame(
                from: asset,
                at: time
            ),
               !Task.isCancelled {
                self?.previewImage = frame
            }
        }
    }

    func reloadFilmstrip() {
        guard let asset = resolvedAsset?.asset else { return }
        let start = windowStart
        let end = windowEnd
        filmstripTask?.cancel()
        filmstripTask = Task { [weak self] in
            let thumbs = await VideoGIFCreatorEngine.extractFilmstrip(
                from: asset,
                windowStart: start,
                windowEnd: end,
                count: 10
            )
            guard !Task.isCancelled, !thumbs.isEmpty else { return }
            self?.filmstripImages = thumbs
        }
    }

    func shiftTimelineWindow(by delta: TimeInterval) {
        let maxStart = max(0, effectiveDuration - windowDuration)
        let nextWindowStart = min(max(windowStart + delta, 0), maxStart)
        guard abs(nextWindowStart - windowStart) > 0.01 else { return }
        windowStart = nextWindowStart

        let targetEnd = min(effectiveDuration, nextWindowStart + windowDuration)
        if timeRange.end < nextWindowStart || timeRange.start > targetEnd {
            let span = timeRange.duration
            let clampedStart = min(
                max(nextWindowStart + (windowDuration - span) * 0.5, 0),
                max(0, effectiveDuration - span)
            )
            timeRange = GIFTimeRange(start: clampedStart, end: clampedStart + span)
                .clamped(totalDuration: effectiveDuration)
            activePreviewTime = timeRange.start
            livePreviewController.updateTimeRange(timeRange, previewAt: timeRange.start)
            if !livePreviewController.isReadyToPlay {
                schedulePreviewFrame(at: timeRange.start)
            }
        }
        reloadFilmstrip()
    }

    func nudgeStart(by delta: TimeInterval) {
        let updated = timeRange.nudgingStart(by: delta, totalDuration: effectiveDuration)
        guard updated != timeRange else { return }
        timeRange = updated
        activePreviewTime = updated.start
        ensureTimeVisibleInWindow(updated.start)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        livePreviewController.updateTimeRange(updated, previewAt: updated.start)
        if !livePreviewController.isReadyToPlay {
            schedulePreviewFrame(at: updated.start)
        }
    }

    func nudgeEnd(by delta: TimeInterval) {
        let updated = timeRange.nudgingEnd(by: delta, totalDuration: effectiveDuration)
        guard updated != timeRange else { return }
        timeRange = updated
        activePreviewTime = updated.end
        ensureTimeVisibleInWindow(updated.end)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        livePreviewController.updateTimeRange(updated, previewAt: updated.end)
        if !livePreviewController.isReadyToPlay {
            schedulePreviewFrame(at: updated.end)
        }
    }

    private func ensureTimeVisibleInWindow(_ time: TimeInterval) {
        guard effectiveDuration > Self.maxTimelineWindow else { return }
        if time < windowStart || time > windowEnd {
            windowStart = Self.centeredWindowStart(
                around: time,
                totalDuration: effectiveDuration
            )
            reloadFilmstrip()
        }
    }

    // MARK: - GIF Generation

    func startGIFGeneration() {
        guard let asset = resolvedAsset?.asset, !isGenerating else { return }
        generationErrorMessage = nil
        isGenerating = true
        generationProgress = 0.02
        livePreviewController.setEditingActive(false)

        let currentRange = timeRange.clamped(totalDuration: effectiveDuration)
        let currentCrop = cropRect.clamped()
        let currentPreset = qualityPreset

        generationTask?.cancel()
        generationTask = Task { [weak self] in
            do {
                let result = try await VideoGIFCreatorEngine.generateGIF(
                    asset: asset,
                    timeRange: currentRange,
                    cropRect: currentCrop,
                    preset: currentPreset
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.generationProgress = progress
                    }
                }
                guard let self else {
                    VideoGIFCreatorEngine.cleanupTemporaryFile(at: result.fileURL)
                    return
                }
                guard !Task.isCancelled else {
                    VideoGIFCreatorEngine.cleanupTemporaryFile(at: result.fileURL)
                    return
                }
                self.isGenerating = false
                self.generatedResult = result
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch is CancellationError {
                self?.isGenerating = false
                self?.livePreviewController.setEditingActive(true)
            } catch {
                self?.isGenerating = false
                self?.generationErrorMessage = error.localizedDescription
                self?.livePreviewController.setEditingActive(true)
            }
        }
    }

    func cancelGIFGeneration() {
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
        generationProgress = 0
        livePreviewController.setEditingActive(true)
    }

    func returnToEditor() {
        VideoGIFCreatorEngine.cleanupTemporaryFile(at: generatedResult?.fileURL)
        generatedResult = nil
        livePreviewController.setEditingActive(true)
        if !livePreviewController.isReadyToPlay {
            schedulePreviewFrame(at: activePreviewTime)
        }
    }

    // MARK: - Export Actions

    func saveGIFToPhotos(_ result: GeneratedGIFResult) {
        guard !isSavingToPhotos else { return }
        isSavingToPhotos = true
        let fileURL = result.fileURL

        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.isSavingToPhotos = false
                self.showToast(
                    String(localized: "Photo Library permission required"),
                    isError: true
                )
                return
            }

            do {
                try await Self.writeGIFToPhotoLibrary(fileURL: fileURL)
                self.isSavingToPhotos = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.showToast(String(localized: "Saved to Photos"), isError: false)
            } catch {
                self.isSavingToPhotos = false
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                self.showToast(String(localized: "Failed to save GIF"), isError: true)
            }
        }
    }

    private nonisolated static func writeGIFToPhotoLibrary(fileURL: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = UTType.gif.identifier
            options.originalFilename = fileURL.lastPathComponent
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: fileURL, options: options)
        }
    }

    func copyGIFToPasteboard(_ result: GeneratedGIFResult) {
        UIPasteboard.general.setData(result.data, forPasteboardType: UTType.gif.identifier)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(String(localized: "GIF Copied"), isError: false)
    }

    func shareGIF(_ result: GeneratedGIFResult) {
        ActivitySharePresenter.present(items: [result.fileURL])
    }

    private func showToast(_ text: String, isError: Bool) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = text
            toastIsError = isError
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Formatting & Window Helpers

    static func centeredWindowStart(
        around time: TimeInterval,
        totalDuration: TimeInterval
    ) -> TimeInterval {
        guard totalDuration > maxTimelineWindow else { return 0 }
        let centered = time - maxTimelineWindow * 0.35
        return min(max(centered, 0), totalDuration - maxTimelineWindow)
    }

    static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let totalTenths = Int(round(clamped * 10))
        let tenths = totalTenths % 10
        let totalSeconds = totalTenths / 10
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }

    static func formatByteCount(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - Video GIF Creator Sheet

struct VideoGIFCreatorSheet: View {
    let source: VideoGIFSource
    let initialTime: TimeInterval
    let totalDuration: TimeInterval
    let initialPreviewImage: UIImage?

    @Environment(\.dismiss) private var dismiss
    @State private var session: VideoGIFCreatorSession

    init(
        source: VideoGIFSource,
        initialTime: TimeInterval,
        totalDuration: TimeInterval,
        initialPreviewImage: UIImage? = nil
    ) {
        self.source = source
        self.initialTime = initialTime
        self.totalDuration = totalDuration
        self.initialPreviewImage = initialPreviewImage
        _session = State(
            initialValue: VideoGIFCreatorSession(
                source: source,
                initialTime: initialTime,
                totalDuration: totalDuration,
                initialPreviewImage: initialPreviewImage
            )
        )
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                mainContent

                if let toast = session.toastMessage {
                    toastBanner(text: toast, isError: session.toastIsError)
                }
            }
            .navigationTitle(String(localized: "GIF Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .appStandardSheetSurface()
        .onAppear { session.handleAppear() }
        .task(id: source) { await session.loadVideoSource() }
        .onDisappear { session.handleDisappear() }
    }

    private var mainContent: some View {
        GeometryReader { proxy in
            viewportContent(viewportSize: proxy.size)
        }
    }

    @ViewBuilder
    private func viewportContent(viewportSize: CGSize) -> some View {
        let availableWidth = max(120, viewportSize.width - 32)
        if let result = session.generatedResult {
            resultView(
                for: result,
                availableWidth: availableWidth,
                viewportSize: viewportSize
            )
        } else {
            editorView(
                availableWidth: availableWidth,
                viewportSize: viewportSize
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Close")) {
                dismiss()
            }
        }
        if session.generatedResult != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Re-edit")) {
                    session.returnToEditor()
                }
            }
        }
    }

    // MARK: - Editor Mode

    private func editorView(
        availableWidth: CGFloat,
        viewportSize: CGSize
    ) -> some View {
        let maxStageHeight = GIFStageLayoutMetrics.maxStageHeight(
            forViewportSize: viewportSize,
            isResultMode: false
        )
        let stageSize = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: session.naturalSize,
            availableWidth: availableWidth,
            maxStageHeight: maxStageHeight
        )

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                previewStageCard(stageSize: stageSize)

                if let streamError = session.streamErrorMessage {
                    errorRetryCard(message: streamError)
                } else {
                    controlsCard
                    bottomActionArea
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func previewStageCard(stageSize: CGSize) -> some View {
        let controller = session.livePreviewController
        return GIFFreeformCropCanvas(
            stageSize: stageSize,
            fallbackImage: session.previewImage,
            livePlayer: controller.player,
            hasLiveVideo: controller.hasBoundAsset,
            isLiveVideoReady: controller.isReadyToPlay,
            isPlaying: controller.isPlaying,
            currentPlaybackTime: controller.hasBoundAsset
                ? controller.currentTime
                : session.activePreviewTime,
            clipDuration: session.timeRange.duration,
            isLoadingStream: session.isLoadingStream,
            cropRect: $session.cropRect,
            outputSize: session.estimatedOutputSize,
            onTogglePlayPause: {
                controller.togglePlayPause()
            }
        )
        .frame(width: stageSize.width, height: stageSize.height)
    }

    private func errorRetryCard(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(String(localized: "Retry")) {
                Task { await session.loadVideoSource() }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.biliAccent)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var controlsCard: some View {
        VStack(spacing: 12) {
            if session.effectiveDuration > VideoGIFCreatorSession.maxTimelineWindow {
                timelineWindowShiftRow
            }

            GIFTimelineTrimmerView(
                filmstrip: session.filmstripImages,
                windowStart: session.windowStart,
                windowEnd: session.windowEnd,
                totalDuration: session.effectiveDuration,
                playheadTime: session.livePreviewController.hasBoundAsset
                    ? session.livePreviewController.currentTime
                    : nil,
                timeRange: $session.timeRange,
                onScrubBegin: {
                    session.beginTimelineScrub()
                },
                onScrubTime: { targetTime in
                    session.scrubTimeline(to: targetTime)
                },
                onScrubEnd: { updatedRange in
                    session.endTimelineScrub(timeRange: updatedRange)
                }
            )
            .frame(height: 52)

            fineTuneRow
            qualityPresetRow
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .disabled(session.isGenerating)
        .opacity(session.isGenerating ? 0.65 : 1)
    }

    private var timelineWindowShiftRow: some View {
        HStack {
            Button {
                session.shiftTimelineWindow(by: -15)
            } label: {
                Label("-15s", systemImage: "chevron.left")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(session.windowStart <= 0.01)

            Spacer()

            Text(
                "\(VideoGIFCreatorSession.formatTimestamp(session.windowStart)) - "
                    + "\(VideoGIFCreatorSession.formatTimestamp(session.windowEnd))"
            )
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            Spacer()

            Button {
                session.shiftTimelineWindow(by: 15)
            } label: {
                HStack(spacing: 3) {
                    Text("+15s")
                    Image(systemName: "chevron.right")
                }
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(session.windowEnd >= session.effectiveDuration - 0.01)
        }
    }

    private var fineTuneRow: some View {
        HStack(spacing: 8) {
            fineTuneGroup(
                label: String(localized: "Start"),
                timestamp: session.timeRange.start,
                onDecrement: { session.nudgeStart(by: -0.2) },
                onIncrement: { session.nudgeStart(by: 0.2) }
            )

            Spacer(minLength: 4)

            durationBadge

            Spacer(minLength: 4)

            fineTuneGroup(
                label: String(localized: "End"),
                timestamp: session.timeRange.end,
                onDecrement: { session.nudgeEnd(by: -0.2) },
                onIncrement: { session.nudgeEnd(by: 0.2) }
            )
        }
    }

    private var durationBadge: some View {
        Text(String(format: "%.1fs", session.timeRange.duration))
            .font(.subheadline.weight(.bold).monospacedDigit())
            .foregroundStyle(Color.biliAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.biliAccent.opacity(0.14), in: Capsule())
    }

    private func fineTuneGroup(
        label: String,
        timestamp: TimeInterval,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(VideoGIFCreatorSession.formatTimestamp(timestamp))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 6) {
                nudgeButton(title: "-0.2s", action: onDecrement)
                nudgeButton(title: "+0.2s", action: onIncrement)
            }
        }
    }

    private func nudgeButton(title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .foregroundStyle(.primary)
    }

    private var qualityPresetRow: some View {
        Picker(String(localized: "Quality"), selection: $session.qualityPreset) {
            ForEach(GIFQualityPreset.allCases) { preset in
                Text(preset.shortLabel).tag(preset)
            }
        }
        .pickerStyle(.segmented)
    }

    private var bottomActionArea: some View {
        VStack(spacing: 8) {
            if let generationError = session.generationErrorMessage {
                Text(generationError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            if session.isGenerating {
                generatingProgressBar
            } else {
                generateButton
            }
        }
    }

    private var generateButton: some View {
        Button {
            session.startGIFGeneration()
        } label: {
            Label(String(localized: "Generate GIF"), systemImage: "sparkles.rectangle.stack")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.biliAccent)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .disabled(session.resolvedAsset == nil || session.isLoadingStream)
    }

    private var generatingProgressBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text(String(localized: "Generating GIF…"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(round(session.generationProgress * 100)))%")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.biliAccent)
            }

            ProgressView(value: session.generationProgress, total: 1.0)
                .tint(Color.biliAccent)

            Button(role: .cancel) {
                session.cancelGIFGeneration()
            } label: {
                Text(String(localized: "Cancel"))
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    // MARK: - Result Preview Mode

    private func resultView(
        for result: GeneratedGIFResult,
        availableWidth: CGFloat,
        viewportSize: CGSize
    ) -> some View {
        let maxStageHeight = GIFStageLayoutMetrics.maxStageHeight(
            forViewportSize: viewportSize,
            isResultMode: true
        )
        let stageSize = GIFStageLayoutMetrics.fittedStageSize(
            mediaSize: result.pixelSize,
            availableWidth: availableWidth,
            maxStageHeight: maxStageHeight
        )

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
                resultMediaStage(for: result, stageSize: stageSize)
                resultMetadataBar(for: result)
                resultActionButtons(for: result)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func resultMediaStage(
        for result: GeneratedGIFResult,
        stageSize: CGSize
    ) -> some View {
        AnimatedGIFPreviewView(gifData: result.data)
            .frame(width: stageSize.width, height: stageSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            }
    }

    private func resultMetadataBar(for result: GeneratedGIFResult) -> some View {
        HStack(spacing: 10) {
            metadataChip(
                icon: "aspectratio",
                text: "\(Int(result.pixelSize.width)) x \(Int(result.pixelSize.height))"
            )
            metadataChip(
                icon: "film.stack",
                text: String(
                    format: String(localized: "%lld frames"),
                    Int64(result.frameCount)
                )
            )
            metadataChip(
                icon: "doc",
                text: VideoGIFCreatorSession.formatByteCount(result.fileSizeBytes)
            )
        }
        .frame(maxWidth: .infinity)
    }

    private func metadataChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: Capsule()
        )
    }

    private func resultActionButtons(for result: GeneratedGIFResult) -> some View {
        VStack(spacing: 10) {
            Button {
                session.saveGIFToPhotos(result)
            } label: {
                HStack(spacing: 8) {
                    if session.isSavingToPhotos {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "photo.badge.arrow.down")
                    }
                    Text(String(localized: "Save to Photos"))
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.biliAccent)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .disabled(session.isSavingToPhotos)

            HStack(spacing: 10) {
                secondaryExportButton(
                    title: String(localized: "Copy GIF"),
                    systemImage: "doc.on.doc"
                ) {
                    session.copyGIFToPasteboard(result)
                }

                secondaryExportButton(
                    title: String(localized: "Share GIF"),
                    systemImage: "square.and.arrow.up"
                ) {
                    session.shareGIF(result)
                }
            }
        }
    }

    private func secondaryExportButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .tint(.primary)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Toast Banner

    private func toastBanner(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.84), in: Capsule())
        .padding(.top, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - Freeform Crop Canvas (Zero Aspect Ratio Presets)

private struct GIFFreeformCropCanvas: View {
    let stageSize: CGSize
    let fallbackImage: UIImage?
    let livePlayer: AVPlayer
    let hasLiveVideo: Bool
    let isLiveVideoReady: Bool
    let isPlaying: Bool
    let currentPlaybackTime: TimeInterval
    let clipDuration: TimeInterval
    let isLoadingStream: Bool
    @Binding var cropRect: NormalizedCropRect
    let outputSize: CGSize
    let onTogglePlayPause: () -> Void

    @State private var dragStartCrop: NormalizedCropRect?
    @State private var isDraggingCrop = false

    private let coordinateSpaceName = "gifFreeformCropImageSpace"
    private let stageCornerRadius: CGFloat = 14
    private let handleEdgeInset: CGFloat = 3.5

    var body: some View {
        let cropFrame = CGRect(
            x: cropRect.x * stageSize.width,
            y: cropRect.y * stageSize.height,
            width: cropRect.width * stageSize.width,
            height: cropRect.height * stageSize.height
        )

        ZStack(alignment: .topLeading) {
            liveMediaLayer
            dimmedCutoutMask(containerSize: stageSize, cropFrame: cropFrame)
            stageBorderOverlay
            cropBoxOverlay(cropFrame: cropFrame, imageSize: stageSize)
            allHandles(cropFrame: cropFrame, imageSize: stageSize)
            stageOverlayHUD
        }
        .frame(width: stageSize.width, height: stageSize.height)
        .coordinateSpace(name: coordinateSpaceName)
    }

    private var liveMediaLayer: some View {
        ZStack {
            fallbackMediaBackdrop

            if hasLiveVideo {
                GIFLiveVideoLayerView(player: livePlayer)
                    .frame(width: stageSize.width, height: stageSize.height)
                    .opacity(isLiveVideoReady ? 1 : 0)
                    .animation(.easeInOut(duration: 0.18), value: isLiveVideoReady)
            }

            if isLoadingStream && fallbackImage == nil && !isLiveVideoReady {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: stageSize.width, height: stageSize.height)
        .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var fallbackMediaBackdrop: some View {
        if let fallbackImage {
            Image(uiImage: fallbackImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: stageSize.width, height: stageSize.height)
                .clipped()
        } else {
            Rectangle()
                .fill(Color.black.opacity(0.2))
                .frame(width: stageSize.width, height: stageSize.height)
        }
    }

    private var stageBorderOverlay: some View {
        RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
            .allowsHitTesting(false)
    }

    private func dimmedCutoutMask(containerSize: CGSize, cropFrame: CGRect) -> some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: containerSize))
            path.addRect(cropFrame)
        }
        .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
        .clipShape(RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous))
        .allowsHitTesting(false)
    }

    private func cropBoxOverlay(cropFrame: CGRect, imageSize: CGSize) -> some View {
        ZStack {
            if !cropRect.isFullFrame {
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .highPriorityGesture(boxTranslateGesture(imageSize: imageSize))
            }

            cropOutlineStroke

            ruleOfThirdsGrid(size: cropFrame.size)
                .opacity(isDraggingCrop ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: isDraggingCrop)
                .allowsHitTesting(false)
        }
        .frame(width: cropFrame.width, height: cropFrame.height)
        .offset(x: cropFrame.minX, y: cropFrame.minY)
    }

    @ViewBuilder
    private var cropOutlineStroke: some View {
        if cropRect.isFullFrame {
            RoundedRectangle(cornerRadius: stageCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                .allowsHitTesting(false)
        } else {
            Rectangle()
                .stroke(Color.white, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }

    private func ruleOfThirdsGrid(size: CGSize) -> some View {
        Path { path in
            let thirdW = size.width / 3.0
            let thirdH = size.height / 3.0
            for idx in 1...2 {
                let x = thirdW * CGFloat(idx)
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                let y = thirdH * CGFloat(idx)
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(Color.white.opacity(0.45), lineWidth: 0.7)
    }

    private func allHandles(cropFrame: CGRect, imageSize: CGSize) -> some View {
        let minX = max(cropFrame.minX, handleEdgeInset)
        let maxX = min(cropFrame.maxX, max(handleEdgeInset, imageSize.width - handleEdgeInset))
        let minY = max(cropFrame.minY, handleEdgeInset)
        let maxY = min(cropFrame.maxY, max(handleEdgeInset, imageSize.height - handleEdgeInset))

        return ZStack(alignment: .topLeading) {
            cornerHandle(.topLeft, at: CGPoint(x: minX, y: minY), imageSize: imageSize)
            cornerHandle(.topRight, at: CGPoint(x: maxX, y: minY), imageSize: imageSize)
            cornerHandle(.bottomLeft, at: CGPoint(x: minX, y: maxY), imageSize: imageSize)
            cornerHandle(.bottomRight, at: CGPoint(x: maxX, y: maxY), imageSize: imageSize)

            edgeHandle(.top, at: CGPoint(x: cropFrame.midX, y: minY), horizontal: true, imageSize: imageSize)
            edgeHandle(.bottom, at: CGPoint(x: cropFrame.midX, y: maxY), horizontal: true, imageSize: imageSize)
            edgeHandle(.left, at: CGPoint(x: minX, y: cropFrame.midY), horizontal: false, imageSize: imageSize)
            edgeHandle(.right, at: CGPoint(x: maxX, y: cropFrame.midY), horizontal: false, imageSize: imageSize)
        }
    }

    private func cornerHandle(
        _ handle: CropHandle,
        at point: CGPoint,
        imageSize: CGSize
    ) -> some View {
        CornerBracketShape(handle: handle, armLength: 16)
            .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
            .position(point)
            .highPriorityGesture(handleResizeGesture(handle: handle, imageSize: imageSize))
    }

    private func edgeHandle(
        _ handle: CropHandle,
        at point: CGPoint,
        horizontal: Bool,
        imageSize: CGSize
    ) -> some View {
        ZStack {
            Capsule()
                .fill(Color.white)
                .frame(width: horizontal ? 24 : 4, height: horizontal ? 4 : 24)
        }
        .frame(width: horizontal ? 44 : 36, height: horizontal ? 36 : 44)
        .contentShape(Rectangle())
        .position(point)
        .highPriorityGesture(handleResizeGesture(handle: handle, imageSize: imageSize))
    }

    private var stageOverlayHUD: some View {
        VStack(spacing: 0) {
            topOverlayBar
            Spacer(minLength: 0)
            bottomOverlayBar
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: stageSize.width, height: stageSize.height)
    }

    private var topOverlayBar: some View {
        HStack {
            Text("\(Int(outputSize.width)) x \(Int(outputSize.height))")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.62), in: Capsule())
                .allowsHitTesting(false)

            Spacer()

            if !cropRect.isFullFrame {
                resetCropButton
            }
        }
    }

    private var resetCropButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                cropRect = .full
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Label(String(localized: "Reset Crop"), systemImage: "arrow.counterclockwise")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.68), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var bottomOverlayBar: some View {
        HStack {
            if hasLiveVideo {
                playbackToggleCapsule
            }

            Spacer()

            if isLoadingStream {
                loadingStreamCapsule
            }
        }
    }

    private var playbackToggleCapsule: some View {
        Button(action: onTogglePlayPause) {
            HStack(spacing: 5) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption2.weight(.bold))
                Text(VideoGIFCreatorSession.formatTimestamp(currentPlaybackTime))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                Text("/")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.6))
                Text(String(format: "%.1fs", clipDuration))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.64), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isPlaying
                ? String(localized: "Pause live preview")
                : String(localized: "Play live preview")
        )
    }

    private var loadingStreamCapsule: some View {
        HStack(spacing: 6) {
            ProgressView()
                .tint(.white)
                .scaleEffect(0.75)
            Text(String(localized: "Loading video…"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.68), in: Capsule())
        .allowsHitTesting(false)
    }

    private func boxTranslateGesture(imageSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                let start = dragStartCrop ?? cropRect
                if dragStartCrop == nil {
                    dragStartCrop = start
                    isDraggingCrop = true
                }
                guard imageSize.width > 1, imageSize.height > 1 else { return }
                let dx = value.translation.width / imageSize.width
                let dy = value.translation.height / imageSize.height
                cropRect = start.translating(dx: dx, dy: dy)
            }
            .onEnded { _ in
                dragStartCrop = nil
                isDraggingCrop = false
            }
    }

    private func handleResizeGesture(handle: CropHandle, imageSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                let start = dragStartCrop ?? cropRect
                if dragStartCrop == nil {
                    dragStartCrop = start
                    isDraggingCrop = true
                }
                guard imageSize.width > 1, imageSize.height > 1 else { return }
                let dx = value.translation.width / imageSize.width
                let dy = value.translation.height / imageSize.height
                cropRect = start.resizing(handle: handle, dx: dx, dy: dy)
            }
            .onEnded { _ in
                dragStartCrop = nil
                isDraggingCrop = false
            }
    }
}

private struct CornerBracketShape: Shape {
    let handle: CropHandle
    let armLength: CGFloat

    func path(in rect: CGRect) -> Path {
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        switch handle {
        case .topLeft:
            path.move(to: CGPoint(x: mid.x, y: mid.y + armLength))
            path.addLine(to: mid)
            path.addLine(to: CGPoint(x: mid.x + armLength, y: mid.y))
        case .topRight:
            path.move(to: CGPoint(x: mid.x - armLength, y: mid.y))
            path.addLine(to: mid)
            path.addLine(to: CGPoint(x: mid.x, y: mid.y + armLength))
        case .bottomLeft:
            path.move(to: CGPoint(x: mid.x, y: mid.y - armLength))
            path.addLine(to: mid)
            path.addLine(to: CGPoint(x: mid.x + armLength, y: mid.y))
        case .bottomRight:
            path.move(to: CGPoint(x: mid.x - armLength, y: mid.y))
            path.addLine(to: mid)
            path.addLine(to: CGPoint(x: mid.x, y: mid.y - armLength))
        default:
            break
        }
        return path
    }
}

// MARK: - Filmstrip Timeline Trimmer

private struct GIFTimelineTrimmerView: View {
    let filmstrip: [UIImage]
    let windowStart: TimeInterval
    let windowEnd: TimeInterval
    let totalDuration: TimeInterval
    let playheadTime: TimeInterval?
    @Binding var timeRange: GIFTimeRange
    let onScrubBegin: () -> Void
    let onScrubTime: (TimeInterval) -> Void
    let onScrubEnd: (GIFTimeRange) -> Void

    @State private var dragStartRange: GIFTimeRange?

    private let trackSpaceName = "gifTimelineTrackSpace"
    private let handleVisualWidth: CGFloat = 14

    private var windowSpan: TimeInterval {
        max(0.1, windowEnd - windowStart)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let height = proxy.size.height
            let startX = xPosition(for: timeRange.start, trackWidth: width)
            let endX = xPosition(for: timeRange.end, trackWidth: width)
            let selectedWidth = max(handleVisualWidth * 2, endX - startX)
            let clampedStartX = min(startX, width - selectedWidth)
            let clampedEndX = min(width, clampedStartX + selectedWidth)

            ZStack(alignment: .leading) {
                filmstripBackground(width: width, height: height)
                dimmedSideMasks(startX: clampedStartX, endX: clampedEndX, width: width, height: height)
                selectionBody(startX: clampedStartX, width: selectedWidth, height: height, trackWidth: width)
                if let playheadTime {
                    playheadIndicator(
                        time: playheadTime,
                        minX: clampedStartX + handleVisualWidth,
                        maxX: max(clampedStartX + handleVisualWidth, clampedEndX - handleVisualWidth),
                        trackWidth: width,
                        height: height
                    )
                }
                trimHandle(isLeft: true, xPosition: clampedStartX, height: height, trackWidth: width)
                trimHandle(isLeft: false, xPosition: clampedEndX - handleVisualWidth, height: height, trackWidth: width)
            }
            .frame(width: width, height: height)
            .coordinateSpace(name: trackSpaceName)
        }
    }

    private func playheadIndicator(
        time: TimeInterval,
        minX: CGFloat,
        maxX: CGFloat,
        trackWidth: CGFloat,
        height: CGFloat
    ) -> some View {
        let rawX = xPosition(for: time, trackWidth: trackWidth)
        let clampedX = min(max(rawX, minX), maxX)
        return Capsule()
            .fill(Color.white)
            .frame(width: 2.5, height: max(8, height - 8))
            .shadow(color: .black.opacity(0.45), radius: 1.5, x: 0, y: 0)
            .offset(x: clampedX - 1.25)
            .allowsHitTesting(false)
    }

    private func filmstripBackground(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            if filmstrip.isEmpty {
                Rectangle()
                    .fill(Color(uiColor: .tertiarySystemFill))
            } else {
                ForEach(Array(filmstrip.enumerated()), id: \.offset) { _, thumb in
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width / CGFloat(filmstrip.count), height: height)
                        .clipped()
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func dimmedSideMasks(
        startX: CGFloat,
        endX: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ZStack(alignment: .leading) {
            if startX > 0 {
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: startX, height: height)
            }
            if endX < width {
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: max(0, width - endX), height: height)
                    .offset(x: endX)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .allowsHitTesting(false)
    }

    private func selectionBody(
        startX: CGFloat,
        width: CGFloat,
        height: CGFloat,
        trackWidth: CGFloat
    ) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.biliAccent).frame(height: 3)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.biliAccent).frame(height: 3)
            }
            .frame(width: width, height: height)
            .offset(x: startX)
            .highPriorityGesture(shiftRangeGesture(trackWidth: trackWidth))
    }

    private func trimHandle(
        isLeft: Bool,
        xPosition: CGFloat,
        height: CGFloat,
        trackWidth: CGFloat
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.biliAccent)
                .overlay {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: 18)
                }
                .frame(width: handleVisualWidth, height: height)
        }
        .frame(width: 36, height: height)
        .contentShape(Rectangle())
        .offset(x: xPosition - (36 - handleVisualWidth) * 0.5)
        .highPriorityGesture(edgeDragGesture(isLeft: isLeft, trackWidth: trackWidth))
    }

    private func edgeDragGesture(isLeft: Bool, trackWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(trackSpaceName))
            .onChanged { value in
                let start = dragStartRange ?? timeRange
                if dragStartRange == nil {
                    dragStartRange = start
                    onScrubBegin()
                }
                let deltaSeconds = Double(value.translation.width / max(1, trackWidth)) * windowSpan
                let updated = isLeft
                    ? start.updatingStart(start.start + deltaSeconds, totalDuration: totalDuration)
                    : start.updatingEnd(start.end + deltaSeconds, totalDuration: totalDuration)
                timeRange = updated
                onScrubTime(isLeft ? updated.start : updated.end)
            }
            .onEnded { _ in
                if dragStartRange != nil {
                    dragStartRange = nil
                    onScrubEnd(timeRange)
                }
            }
    }

    private func shiftRangeGesture(trackWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(trackSpaceName))
            .onChanged { value in
                let start = dragStartRange ?? timeRange
                if dragStartRange == nil {
                    dragStartRange = start
                    onScrubBegin()
                }
                let deltaSeconds = Double(value.translation.width / max(1, trackWidth)) * windowSpan
                let updated = start.shifting(by: deltaSeconds, totalDuration: totalDuration)
                timeRange = updated
                onScrubTime(updated.start)
            }
            .onEnded { _ in
                if dragStartRange != nil {
                    dragStartRange = nil
                    onScrubEnd(timeRange)
                }
            }
    }

    private func xPosition(for time: TimeInterval, trackWidth: CGFloat) -> CGFloat {
        let fraction = (time - windowStart) / windowSpan
        return CGFloat(min(max(fraction, 0), 1)) * trackWidth
    }
}

// MARK: - Animated GIF Preview (CGImageSource -> Looping UIImageView)

private struct AnimatedGIFPreviewView: UIViewRepresentable {
    let gifData: Data

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .clear
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        applyGIF(to: imageView, coordinator: context.coordinator)
        return imageView
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        applyGIF(to: uiView, coordinator: context.coordinator)
    }

    private func applyGIF(to imageView: UIImageView, coordinator: Coordinator) {
        guard coordinator.loadedByteCount != gifData.count
                || coordinator.loadedPrefix != gifData.prefix(32)
        else {
            return
        }
        coordinator.loadedByteCount = gifData.count
        coordinator.loadedPrefix = Data(gifData.prefix(32))

        if let decoded = VideoGIFCreatorEngine.decodeAnimatedGIFPreview(from: gifData) {
            imageView.image = UIImage.animatedImage(
                with: decoded.frames,
                duration: decoded.totalDuration
            )
            imageView.startAnimating()
        } else {
            imageView.image = UIImage(data: gifData)
        }
    }

    @MainActor
    final class Coordinator {
        var loadedByteCount: Int = -1
        var loadedPrefix: Data = Data()
    }
}

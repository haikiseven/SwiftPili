import PhotosUI
import SwiftUI
import UIKit

struct ChatComposerView: View {
    private static let maxStagedPhotos = 9

    private struct StagedPhoto: Identifiable, Sendable {
        let id = UUID()
        let preview: UIImage
        let jpegData: Data
        let width: Int
        let height: Int
    }

    let sendMessage: @MainActor (String) async throws -> Void
    var sendImage: (@MainActor (Data, Int, Int) async throws -> Void)?
    @State private var draft = ""
    @State private var submission = CommentComposerSubmission()
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var stagedPhotos: [StagedPhoto] = []
    @State private var isPreparingPhotos = false
    @State private var sendError: String?
    @FocusState private var isFieldFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var remainingPhotoSlots: Int {
        max(0, Self.maxStagedPhotos - stagedPhotos.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !stagedPhotos.isEmpty {
                stagedPhotoStrip
            }

            HStack(alignment: .bottom, spacing: AppSpacing.xs) {
                HStack(spacing: AppSpacing.s) {
                    if sendImage != nil {
                        let preparing = isPreparingPhotos
                        let hasStaged = !stagedPhotos.isEmpty
                        let accentColor = Color.biliAccent
                        PhotosPicker(
                            selection: $pickedPhotos,
                            maxSelectionCount: max(1, remainingPhotoSlots),
                            matching: .images,
                            photoLibrary: .shared()
                        ) {
                            if preparing {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 24, height: 24)
                            } else {
                                Image(systemName: hasStaged ? "photo.fill" : "photo")
                                    .font(.callout)
                                    .foregroundStyle(hasStaged ? accentColor : Color.secondary)
                                    .frame(width: 24, height: 24)
                            }
                        }
                        .disabled(isPreparingPhotos || submission.isSending || remainingPhotoSlots == 0)
                        .accessibilityLabel(Text("Add Photo"))
                    } else {
                        Image(systemName: "bubble.left")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }

                    TextField("Message...", text: draftBinding, axis: .vertical)
                        .lineLimit(1 ... 4)
                        .appFont(.messageBody)
                        .focused($isFieldFocused)
                }
                .padding(.leading, UnifiedComposerMetrics.fieldHorizontalPadding)
                .padding(.vertical, UnifiedComposerMetrics.fieldVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)

                FloatingComposerSendButton(
                    canSend: canSend,
                    isBusy: submission.isSending,
                    isSendingWithoutCancel: true,
                    onSend: send
                )
                .padding(.trailing, 1)
                .padding(.vertical, 1)
            }
            .frame(minHeight: UnifiedComposerMetrics.barMinHeight)
            .floatingGlassInputSurface(
                in: Capsule(),
                interactive: true,
                reduceTransparency: reduceTransparency
            )
        }
        .padding(.horizontal, AppSpacing.l)
        .padding(.top, 6)
        .padding(.bottom, UnifiedComposerMetrics.restingBottomPadding)
        .frame(maxWidth: ReadableWidth.feed)
        .frame(maxWidth: .infinity)
        .onChange(of: pickedPhotos) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToLoad = newItems
            pickedPhotos = []
            Task { await stagePickedPhotos(itemsToLoad) }
        }
        .alert(
            "Send failed",
            isPresented: Binding(
                get: { sendError != nil },
                set: { if !$0 { sendError = nil } }
            ),
            presenting: sendError
        ) { _ in
            Button("OK", role: .cancel) { sendError = nil }
        } message: { message in
            Text(message)
        }
    }

    private var stagedPhotoStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(stagedPhotos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo.preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: AppStroke.hairlineWidth)
                            }

                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                stagedPhotos.removeAll { $0.id == photo.id }
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.68))
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .disabled(submission.isSending)
                        .accessibilityLabel(Text("Remove Photo"))
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.hidden)
    }

    private var canSend: Bool {
        !submission.isSending
            && !isPreparingPhotos
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !stagedPhotos.isEmpty)
    }

    private var draftBinding: Binding<String> {
        Binding(get: { draft }, set: { value in
            submission.draftDidChange()
            sendError = nil
            draft = value
        })
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let photosToSend = stagedPhotos
        guard !text.isEmpty || !photosToSend.isEmpty,
              let attempt = submission.begin() else { return }
        sendError = nil
        Task { await performSend(text: text, photos: photosToSend, attempt: attempt) }
    }

    private func performSend(
        text: String,
        photos: [StagedPhoto],
        attempt: CommentComposerSubmission.Attempt
    ) async {
        defer { submission.finish(attempt) }
        do {
            if !text.isEmpty {
                try await sendMessage(text)
                if submission.canApply(attempt) {
                    draftBinding.wrappedValue = ""
                }
            }
            if !photos.isEmpty, let sendImage {
                for photo in photos {
                    try await sendImage(photo.jpegData, photo.width, photo.height)
                    stagedPhotos.removeAll { $0.id == photo.id }
                }
            }
        } catch {
            let nsError = error as NSError
            guard !Task.isCancelled,
                  !(error is CancellationError),
                  (error as? BiliError)?.isCancellation != true,
                  !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
            sendError = error.localizedDescription
        }
    }

    private func stagePickedPhotos(_ items: [PhotosPickerItem]) async {
        guard sendImage != nil else { return }
        isPreparingPhotos = true
        defer { isPreparingPhotos = false }
        let slots = remainingPhotoSlots
        guard slots > 0 else { return }
        var loaded: [StagedPhoto] = []
        for item in items.prefix(slots) {
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self) else { continue }
                try Task.checkCancellation()
                let prepareTask = Task.detached(priority: .userInitiated) {
                    Self.prepareStagedPhoto(from: rawData)
                }
                let prepared = await withTaskCancellationHandler {
                    await prepareTask.value
                } onCancel: {
                    prepareTask.cancel()
                }
                try Task.checkCancellation()
                if let prepared {
                    loaded.append(prepared)
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                sendError = error.localizedDescription
            }
        }
        if !loaded.isEmpty {
            withAnimation(.snappy(duration: 0.2)) {
                stagedPhotos.append(contentsOf: loaded.prefix(remainingPhotoSlots))
            }
        }
    }

    private nonisolated static func prepareStagedPhoto(from rawData: Data) -> StagedPhoto? {
        autoreleasepool {
            guard !Task.isCancelled, let image = UIImage(data: rawData) else { return nil }
            let maxSide: CGFloat = 1600
            let pxW = image.size.width * image.scale
            let pxH = image.size.height * image.scale
            let longest = max(pxW, pxH)
            let output: UIImage
            if longest > maxSide, longest > 0 {
                let ratio = maxSide / longest
                let size = CGSize(
                    width: max(1, (pxW * ratio).rounded()),
                    height: max(1, (pxH * ratio).rounded())
                )
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                output = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
            } else {
                output = image
            }
            guard !Task.isCancelled, let jpeg = output.jpegData(compressionQuality: 0.85) else { return nil }
            let width = max(1, Int((output.size.width * output.scale).rounded()))
            let height = max(1, Int((output.size.height * output.scale).rounded()))

            let previewMaxSide: CGFloat = 136
            let outW = output.size.width * output.scale
            let outH = output.size.height * output.scale
            let outLongest = max(outW, outH)
            let preview: UIImage
            if outLongest > previewMaxSide, outLongest > 0 {
                let previewRatio = previewMaxSide / outLongest
                let previewSize = CGSize(
                    width: max(1, (outW * previewRatio).rounded()),
                    height: max(1, (outH * previewRatio).rounded())
                )
                let previewFormat = UIGraphicsImageRendererFormat()
                previewFormat.scale = 1
                preview = UIGraphicsImageRenderer(size: previewSize, format: previewFormat).image { _ in
                    output.draw(in: CGRect(origin: .zero, size: previewSize))
                }
            } else {
                preview = output
            }
            guard !Task.isCancelled else { return nil }
            return StagedPhoto(preview: preview, jpegData: jpeg, width: width, height: height)
        }
    }
}

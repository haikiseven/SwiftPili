import PhotosUI
import SwiftUI
import UIKit

struct ChatComposerView: View {
    let sendMessage: @MainActor (String) async throws -> Void
    var sendImage: (@MainActor (Data, Int, Int) async throws -> Void)?
    @State private var draft = ""
    @State private var submission = CommentComposerSubmission()
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var isUploadingPhoto = false
    @State private var sendError: String?
    @FocusState private var isFieldFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(alignment: .bottom, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.s) {
                if sendImage != nil {
                    PhotosPicker(selection: $pickedPhoto, matching: .images, photoLibrary: .shared()) {
                        if isUploadingPhoto {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "photo")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                        }
                    }
                    .disabled(isUploadingPhoto || submission.isSending)
                    .accessibilityLabel(Text("Send Image"))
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
        .padding(.horizontal, AppSpacing.l)
        .padding(.top, 6)
        .padding(.bottom, UnifiedComposerMetrics.restingBottomPadding)
        .frame(maxWidth: ReadableWidth.feed)
        .frame(maxWidth: .infinity)
        .onChange(of: pickedPhoto) { _, newItem in
            guard let newItem else { return }
            Task { await handlePickedPhoto(newItem) }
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

    private var canSend: Bool {
        !submission.isSending && !isUploadingPhoto && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        guard !text.isEmpty, let attempt = submission.begin() else { return }
        sendError = nil
        Task { await performSend(text, attempt: attempt) }
    }

    private func performSend(_ text: String, attempt: CommentComposerSubmission.Attempt) async {
        defer { submission.finish(attempt) }
        do {
            try await sendMessage(text)
            if submission.canApply(attempt) {
                draftBinding.wrappedValue = ""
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

    private func handlePickedPhoto(_ item: PhotosPickerItem) async {
        guard let sendImage else {
            pickedPhoto = nil
            return
        }
        isUploadingPhoto = true
        defer {
            pickedPhoto = nil
            isUploadingPhoto = false
        }
        do {
            guard let rawData = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: rawData) else { return }
            let maxSide: CGFloat = 1600
            let pxW = image.size.width * image.scale
            let pxH = image.size.height * image.scale
            let longest = max(pxW, pxH)
            let output: UIImage
            if longest > maxSide, longest > 0 {
                let ratio = maxSide / longest
                let size = CGSize(width: max(1, (pxW * ratio).rounded()), height: max(1, (pxH * ratio).rounded()))
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                output = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
            } else {
                output = image
            }
            guard let jpeg = output.jpegData(compressionQuality: 0.85) else { return }
            let width = max(1, Int((output.size.width * output.scale).rounded()))
            let height = max(1, Int((output.size.height * output.scale).rounded()))
            try await sendImage(jpeg, width, height)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  (error as? BiliError)?.isCancellation != true else { return }
            sendError = error.localizedDescription
        }
    }
}

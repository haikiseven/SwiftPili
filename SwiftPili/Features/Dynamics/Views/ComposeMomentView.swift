import PhotosUI
import SwiftUI
import UIKit

struct ComposeMomentView: View {
    static let maxImages = 9

    private struct LocalPhotoAttachment: Identifiable {
        let id = UUID()
        let image: UIImage
        let jpegData: Data
        let width: Double
        let height: Double
    }

    let onPost: (String, [ComposedPicture]) async -> DynamicsViewModel.MomentPostOutcome

    @State private var text = ""
    @State private var attachments: [LocalPhotoAttachment] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isLoadingPhotos = false
    @State private var isPosting = false
    @State private var uploadStatusText: String?
    @State private var errorMessage: String?
    @State private var draftScope = MomentDraftStore.accountScope()
    @State private var hasRestoredDraft = false
    @Environment(\.dismiss) private var dismiss

    private var charCount: Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var canSubmit: Bool {
        (charCount > 0 || !attachments.isEmpty) && !isPosting && !isLoadingPhotos
    }

    private var remainingPhotoSlots: Int {
        max(0, Self.maxImages - attachments.count)
    }

    private var draftBinding: Binding<String> {
        Binding(get: { text }, set: { value in
            errorMessage = nil
            text = value
            MomentDraftStore.save(value, accountScope: draftScope)
        })
    }

    var body: some View {
        accentedBody.accentContentBoundary()
    }

    @ViewBuilder private var accentedBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: draftBinding)
                                .appFont(.messageBody)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 150)
                                .padding(.horizontal, 12)
                                .padding(.top, 12)

                            if text.isEmpty {
                                Text("Share what's on your mind...")
                                    .appFont(.messageBody)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 17)
                                    .padding(.top, 20)
                                    .allowsHitTesting(false)
                            }
                        }

                        if !attachments.isEmpty {
                            photoGrid
                                .padding(.horizontal, 16)
                        }

                        if let uploadStatusText {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(uploadStatusText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.bottom, 16)
                }

                Divider()
                    .opacity(0.25)

                composerAccessoryBar
            }
            .appAmbientBrowseBackground()
            .navigationTitle("New Moment")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard !hasRestoredDraft else { return }
                hasRestoredDraft = true
                draftScope = MomentDraftStore.accountScope()
                let saved = MomentDraftStore.load(accountScope: draftScope)
                if !saved.isEmpty {
                    text = saved
                }
            }
            .onChange(of: pickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task { await loadPickedPhotos(newItems) }
            }
            .alert(
                "Operation Failed",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                ),
                presenting: errorMessage
            ) { _ in
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: { message in
                Text(message)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isPosting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submitMoment() }
                    } label: {
                        if isPosting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Post")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSubmit)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .appAdaptiveSheet(compactDetents: [.large], padSizing: .form)
    }

    private var photoGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(attachments) { item in
                ZStack(alignment: .topTrailing) {
                    Image(uiImage: item.image)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            attachments.removeAll { $0.id == item.id }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.65))
                            .padding(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(isPosting)
                    .accessibilityLabel(Text("Remove Photo"))
                }
            }
        }
    }

    private var composerAccessoryBar: some View {
        HStack(spacing: 14) {
            if remainingPhotoSlots > 0 {
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: remainingPhotoSlots,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.body)
                        Text("\(attachments.count)/\(Self.maxImages)")
                            .font(.caption.monospacedDigit())
                    }
                    .foregroundStyle(.biliAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.biliAccent.opacity(0.12), in: Capsule())
                }
                .disabled(isPosting || isLoadingPhotos)
            } else {
                Label("\(attachments.count)/\(Self.maxImages)", systemImage: "photo.fill")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if isLoadingPhotos {
                ProgressView()
                    .controlSize(.small)
            }

            Spacer()

            if charCount > 0 || !attachments.isEmpty {
                Button("Clear") {
                    text = ""
                    attachments = []
                    MomentDraftStore.clear(accountScope: draftScope)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(isPosting)
            }

            Text("\(charCount)")
                .appFont(.messageMeta)
                .foregroundStyle(charCount > 0 ? .secondary : .tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        isLoadingPhotos = true
        defer {
            pickerItems = []
            isLoadingPhotos = false
        }

        for item in items {
            guard attachments.count < Self.maxImages else { break }
            guard let rawData = try? await item.loadTransferable(type: Data.self),
                  let uiImage = UIImage(data: rawData) else { continue }
            let prepared = Self.prepareUploadImage(uiImage)
            attachments.append(prepared)
        }
    }

    private func submitMoment() async {
        guard canSubmit else { return }
        isPosting = true
        errorMessage = nil
        uploadStatusText = nil
        defer {
            isPosting = false
            uploadStatusText = nil
        }

        var uploadedPictures: [ComposedPicture] = []
        uploadedPictures.reserveCapacity(attachments.count)

        do {
            for (index, photo) in attachments.enumerated() {
                uploadStatusText = String(
                    format: String(localized: "Uploading photo %lld/%lld..."),
                    index + 1,
                    attachments.count
                )
                let uploaded = try await UploadAPI.uploadImage(
                    photo.jpegData,
                    filename: "moment_\(index + 1).jpg"
                )
                uploadedPictures.append(ComposedPicture(
                    imgSrc: uploaded.imageUrl,
                    width: uploaded.imageWidth ?? photo.width,
                    height: uploaded.imageHeight ?? photo.height
                ))
            }
        } catch {
            errorMessage = String(
                format: String(localized: "Photo upload failed: %@"),
                error.localizedDescription
            )
            return
        }

        uploadStatusText = String(localized: "Publishing...")
        let outcome = await onPost(text, uploadedPictures)
        switch outcome {
        case .posted:
            MomentDraftStore.clear(accountScope: draftScope)
            dismiss()
        case .failed(let message):
            errorMessage = message
        case .cancelled:
            break
        }
    }

    private static func prepareUploadImage(_ image: UIImage) -> LocalPhotoAttachment {
        let maxDimension: CGFloat = 2048
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)

        let rendered: UIImage
        if longest > maxDimension, longest > 0 {
            let scale = maxDimension / longest
            let targetSize = CGSize(
                width: max(1, (pixelWidth * scale).rounded()),
                height: max(1, (pixelHeight * scale).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            rendered = image
        }

        let data = rendered.jpegData(compressionQuality: 0.85) ?? Data()
        let finalWidth = Double(rendered.size.width * rendered.scale)
        let finalHeight = Double(rendered.size.height * rendered.scale)
        return LocalPhotoAttachment(
            image: rendered,
            jpegData: data,
            width: max(1, finalWidth),
            height: max(1, finalHeight)
        )
    }
}

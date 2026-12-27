import UIKit

struct ComposeMomentPhoto: Identifiable, Sendable {
	let id = UUID()
	let image: UIImage
	let jpegData: Data
	let width: Double
	let height: Double

	nonisolated init?(_ data: Data) {
		// Decode at upload resolution, then retain only the small grid preview alongside the JPEG.
		guard let upload = try? CommentUploadImage.thumbnail(data, maximumPixelDimension: 2048),
			  let jpeg = UIImage(cgImage: upload).jpegData(compressionQuality: 0.85) else { return nil }
		if max(upload.width, upload.height) > 512 {
			guard let preview = try? CommentUploadImage.thumbnail(jpeg, maximumPixelDimension: 512) else { return nil }
			image = UIImage(cgImage: preview)
		} else {
			image = UIImage(cgImage: upload)
		}
		jpegData = jpeg
		width = Double(upload.width)
		height = Double(upload.height)
	}
}

@MainActor
final class ComposeMomentSession {
	static let maxImages = 9
	typealias Post = @MainActor (String, [ComposedPicture]) async -> DynamicsViewModel.MomentPostOutcome
	typealias Upload = @MainActor (Data, String) async throws -> BFSUploadResult

	private let scope: String
	private let defaults: UserDefaults
	private let identityIsCurrent: () -> Bool
	private let upload: Upload
	private var loadID: UUID?
	private(set) var text: String
	private(set) var photos: [ComposeMomentPhoto] = []
	private(set) var mentions: [String: Int] = [:]
	private(set) var status: String? { didSet { onChange?() } }
	var onChange: (() -> Void)?

	var count: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).count }
	var remaining: Int { Self.maxImages - photos.count }
	var isLoading: Bool { loadID != nil }
	var isPosting: Bool { status != nil }
	var hasContent: Bool { count > 0 || !photos.isEmpty }
	var canSubmit: Bool { hasContent && !isLoading && !isPosting }

	convenience init() {
		let generation = AuthManager.shared.sessionGeneration
		let revision = AccountManager.shared.identityRevision
		self.init(scope: MomentDraftStore.accountScope(), defaults: .standard, identityIsCurrent: {
			AuthManager.shared.isLoggedIn && AuthManager.shared.sessionGeneration == generation
				&& AccountManager.shared.identityRevision == revision
		}, upload: { try await UploadAPI.uploadImage($0, filename: $1) })
	}

	init(scope: String, defaults: UserDefaults, identityIsCurrent: @escaping () -> Bool, upload: @escaping Upload) {
		self.scope = scope
		self.defaults = defaults
		self.identityIsCurrent = identityIsCurrent
		self.upload = upload
		let loaded = MomentDraftStore.load(accountScope: scope, defaults: defaults)
		text = loaded
		mentions = MomentDraftStore.loadMentions(for: loaded, accountScope: scope, defaults: defaults)
	}

	func edit(_ value: String) {
		guard text != value else { return }
		text = value
		mentions = MomentDraftStore.validatedMentions(mentions, in: value)
		MomentDraftStore.save(value, accountScope: scope, defaults: defaults)
		MomentDraftStore.saveMentions(mentions, for: value, accountScope: scope, defaults: defaults)
		onChange?()
	}

	func registerMention(name: String, mid: Int) {
		guard !name.isEmpty, mid > 0 else { return }
		mentions[name] = mid
		MomentDraftStore.saveMentions(mentions, for: text, accountScope: scope, defaults: defaults)
	}

	func clear() {
		guard !isPosting else { return }
		loadID = nil
		text = ""
		photos.removeAll()
		mentions.removeAll()
		MomentDraftStore.clear(accountScope: scope, defaults: defaults)
		onChange?()
	}

	func remove(_ id: UUID) {
		guard !isPosting else { return }
		photos.removeAll { $0.id == id }
		onChange?()
	}

	func loadPhotos(count: Int, read: @MainActor (Int) async -> Data?) async {
		guard !isPosting, !isLoading, remaining > 0, count > 0, !Task.isCancelled else { return }
		let id = UUID()
		loadID = id
		onChange?()
		defer {
			if loadID == id {
				loadID = nil
				onChange?()
			}
		}
		for index in 0..<count {
			guard loadID == id, remaining > 0, !Task.isCancelled else { return }
			guard let data = await read(index) else { continue }
			guard loadID == id, !Task.isCancelled else { return }
			let work = Task.detached(priority: .userInitiated) {
				autoreleasepool { ComposeMomentPhoto(data) }
			}
			let photo = await withTaskCancellationHandler {
				await work.value
			} onCancel: { work.cancel() }
			guard loadID == id, !Task.isCancelled else { return }
			if let photo {
				photos.append(photo)
				onChange?()
			}
		}
	}

	func submit(_ post: Post) async -> DynamicsViewModel.MomentPostOutcome {
		guard canSubmit, !Task.isCancelled else { return .cancelled }
		defer { status = nil }
		var pictures: [ComposedPicture] = []
		for (index, photo) in photos.enumerated() {
			guard identityIsCurrent() else { return .failed(BiliError.authRequired.localizedDescription) }
			status = String(format: String(localized: "Uploading photo %lld/%lld..."), index + 1, photos.count)
			do {
				let result = try await upload(photo.jpegData, "moment_\(index + 1).jpg")
				guard !Task.isCancelled else { return .cancelled }
				pictures.append(ComposedPicture(
					imgSrc: result.imageUrl,
					width: result.imageWidth ?? photo.width,
					height: result.imageHeight ?? photo.height
				))
			} catch {
				guard !Task.isCancelled, !(error is CancellationError),
					  (error as? URLError)?.code != .cancelled,
					  (error as? BiliError)?.isCancellation != true else { return .cancelled }
				return .failed(String(format: String(localized: "Photo upload failed: %@"), error.localizedDescription))
			}
		}

		// The caller also checks the identity captured when the sheet was requested.
		guard identityIsCurrent() else { return .failed(BiliError.authRequired.localizedDescription) }
		status = String(localized: "Publishing...")
		let submittedText = text
		let outcome = await post(submittedText, pictures)
		// A dismissed sheet may finish after a new composer has saved a different draft.
		if case .posted = outcome, submittedText == text,
		   MomentDraftStore.load(accountScope: scope, defaults: defaults) == submittedText {
			MomentDraftStore.clear(accountScope: scope, defaults: defaults)
		}
		return outcome
	}
}
